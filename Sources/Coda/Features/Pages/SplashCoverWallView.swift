// SPDX-License-Identifier: GPL-3.0-only
// 开屏封面墙：倾斜漂移的封面墙 + 扫光，铺满整个屏幕、
// 延伸到标题和按钮后面；标题/胶囊按钮叠在墙上面。
// 动画页没有 App 图标（图标只在静态启动图上）。
//
// 动效改编自 Stringers 手机动效库的「弧光海报引导流」
// (living-posters-carousel, https://stringers.io/motion/,
//  komako-workshop/stringers, MIT License)。保留其参数：墙倾斜 -9.45°
// (-0.165 rad)、卡片 pitch 150pt、行间交错 57pt、相邻行反向漂移
// (600pt / 22s)、扫光周期 5.5s、拖拽惯性衰减 exp(-2.6t)、
// 入场弹簧 (response 0.8, damping 0.85) 与按钮按压弹簧
// (response 0.3, damping 0.45)。原版海报是 Metal 逐像素程序绘制，
// 这里换成真实歌曲封面（SwiftUI 视图 + 现有 ImageCache），背景改为
// 跟随系统深浅色（浅色白、深色黑），按钮改为霓虹呼吸黑白版。
// 详见 ThirdPartyNotices/StringersLivingPosters.md。

#if os(iOS)
import CryptoKit
import ImageIO
import SwiftUI

/// 冷启动开屏页。每次冷启动显示（由 IOSMainWindow 的 @State 控制，
/// 从后台切回不重播）；不自动跳转、不任意点跳转，只有按钮能走：
/// 未登录「登陆」进账号登录页，已登录「音乐」进主页。
@MainActor
struct SplashCoverWallView: View {
    @EnvironmentObject private var account: AccountStore
    @ObservedObject private var manager = MusicAccountManager.shared
    @Environment(\.colorScheme) private var colorScheme

    /// 点「音乐」后由根视图淡出开屏页。
    var onEnter: () -> Void

    /// 墙上只放图片已经就绪的封面（URL + 已解码图片成对保存）。
    /// 没加载完的封面绝不上墙，漂移进屏幕的格子不会先白着再出图。
    @State private var readyCovers: [SplashReadyCover]
    @State private var showLoginList = false
    @State private var loginProvider: MusicProvider?

    init(onEnter: @escaping () -> Void) {
        self.onEnter = onEnter
        // 同步种子：上次缓存的封面 URL + 已落盘的图片，第一帧直接显示。
        // 以前 coverURLs 从空数组起步、靠 .task 异步填充，图片又要等
        // ImageCache 异步读盘/网络，冷启动先白屏几秒。
        _readyCovers = State(initialValue: SplashCoverCache.seed)
    }

    /// 冷启动第一帧 profile 还没加载（bootstrap 异步），isLoggedIn 会误判；
    /// 用同步可读的 cookie / 已保存账号判断，和 FirstLaunchOnboarding 一致。
    private var isLoggedIn: Bool {
        account.hasAuthCookie || !manager.accounts.isEmpty
    }

    private var background: Color { colorScheme == .dark ? .black : .white }
    private var foreground: Color { colorScheme == .dark ? .white : Color(red: 0.08, green: 0.09, blue: 0.10) }

    var body: some View {
        GeometryReader { geo in
            ZStack {
                background.ignoresSafeArea()
                // 封面墙铺满整个屏幕、延伸到标题和按钮后面，
                // 不做底部模糊渐变淡出带；动画页没有 App 图标
                // （图标只在系统静态启动图上）。
                SplashCoverWall(covers: readyCovers, colorScheme: colorScheme)
                    // 高度留 15% 余量盖住安全区，封面一直铺到屏幕上下边缘。
                    .frame(width: geo.size.width, height: geo.size.height * 1.15)
                    .ignoresSafeArea()
                // 不罩雾层：之前 background 28% 均匀罩在墙上，
                // 浅色模式就是一层白雾，封面泛白不清晰。标题靠
                // 自身阴影保证可读，封面恢复原图清晰度/饱和度。
                VStack(spacing: 0) {
                    Spacer()
                    Text("Heartbeat")
                        .font(.system(size: 42, weight: .bold))
                        .foregroundStyle(foreground)
                        .shadow(color: background.opacity(0.55), radius: 12)
                    SplashNeonButton(title: isLoggedIn ? "音乐" : "登陆", colorScheme: colorScheme) {
                        if isLoggedIn { onEnter() } else { showLoginList = true }
                    }
                    .padding(.top, 20)
                }
                // 标题/按钮第一帧就是正常颜色，不做淡入（以前先灰后黑）。
                // 先 padding 再套定高 frame 并底对齐：封面墙高 1.15 倍
                // 会把 ZStack 撑大，只给 VStack 加 padding 会被居中
                // 挤到屏幕底部；定高 frame 把标题组钉回演示位置
                // （标题约屏高 78%、按钮紧贴其下、底部留白约 13%）。
                .padding(.bottom, geo.size.height * 0.13)
                .frame(width: geo.size.width, height: geo.size.height,
                       alignment: .bottom)
            }
        }
        .task(id: isLoggedIn) { await loadCovers() }
        .sheet(isPresented: $showLoginList) {
            loginList
        }
        .sheet(item: $loginProvider) { provider in
            LoginSheet(addingProvider: provider)
                .environmentObject(account)
        }
    }

    /// 现有账号登录入口：选平台后进该平台的 LoginSheet（与首次引导一致）。
    private var loginList: some View {
        NavigationStack {
            List(MusicProvider.allCases) { provider in
                Button {
                    showLoginList = false
                    // 等列表 sheet 关完再开登录 sheet，避免两个 sheet 打架。
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                        loginProvider = provider
                    }
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: "person.crop.circle.badge.plus")
                            .font(.system(size: 20))
                            .foregroundStyle(Theme.accent)
                        Text("登录\(provider.name)")
                            .foregroundStyle(.primary)
                        Spacer()
                        Image(systemName: "chevron.right")
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(.tertiary)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(manager.isSwitching)
            }
            .navigationTitle("账号登录")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { showLoginList = false }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    // MARK: - 封面数据

    /// 第一帧已用同步种子（缓存里图片就绪的封面）显示；这里异步刷新：
    /// 新封面整批预加载完、只保留加载成功的，再整墙替换。没加载到的
    /// 封面不上墙，所以漂移过程中不会出现白格再加载出来。
    private func loadCovers() async {
        let key = isLoggedIn ? SplashCoverCache.recentKey : SplashCoverCache.hotKey
        var fetched = isLoggedIn ? await Self.recentCoverURLs() : await Self.hotCoverURLs()
        // 封面池扩到 60 张：最近播放去重后常常只剩十几张，
        // 一屏几十格必然同一张重复三四次；不够就混入热门歌单
        // 封面补足（最近播放优先排前面），保证可见范围不重复。
        if fetched.count < Self.poolTarget {
            let supplement = isLoggedIn ? await Self.hotCoverURLs()
                                        : await Self.recentCoverURLs()
            var seen = Set(fetched.map(\.absoluteString))
            fetched += supplement.filter { seen.insert($0.absoluteString).inserted }
        }
        if fetched.isEmpty {
            // 网络拉不到就退回上次缓存的 URL，同样整批预加载后再上墙。
            fetched = SplashCoverCache.urls(forKey: key)
        }
        guard !Task.isCancelled, !fetched.isEmpty else { return }
        SplashCoverCache.store(fetched, forKey: key)
        // 种子封面已经够铺满一屏不重复时，本次开屏不再换墙：
        // 漂移中途整墙替换（哪怕不淡入）格子里的图会突然变，
        // 交叉淡入更会透出白底、整墙白闪。新 URL 已存缓存，
        // 下次冷启动种子直接用新的。
        guard readyCovers.count < 45 else { return }
        // 墙上最多用 60 张，整批加载完才替换。
        let wanted = Array(fetched.prefix(Self.poolTarget))
        guard wanted != readyCovers.map(\.url) else { return }
        let loaded = await Self.preload(wanted)
        guard !Task.isCancelled, !loaded.isEmpty else { return }
        // 瞬时替换，不做交叉淡入：淡入过程中新旧封面都半透明，
        // 透出白色背景，屏幕内的格子会先白一会才显示封面。
        readyCovers = loaded
    }

    /// 封面池目标张数（iPhone 一屏墙格约 45 个，60 张足够不重复）。
    private static let poolTarget = 60

    /// 并发预加载整批封面，只返回加载成功的（保持原顺序）。
    private static func preload(_ urls: [URL]) async -> [SplashReadyCover] {
        await withTaskGroup(of: (Int, SplashReadyCover?).self) { group in
            for (offset, url) in urls.enumerated() {
                group.addTask {
                    guard let image = await ImageCache.shared.image(for: url) else {
                        return (offset, nil)
                    }
                    return (offset, SplashReadyCover(url: url, image: image))
                }
            }
            var results: [(Int, SplashReadyCover)] = []
            for await (offset, cover) in group {
                if let cover { results.append((offset, cover)) }
            }
            return results.sorted { $0.0 < $1.0 }.map(\.1)
        }
    }

    /// 已登录：最近播放封面（与主页最近播放同一接口）。
    private static func recentCoverURLs() async -> [URL] {
        guard let records = try? await NeteaseAPI.recentSongs(limit: 60) else { return [] }
        var seen = Set<String>()
        return records.compactMap { record in
            guard let url = record.song.album.picUrl?.resizedImageURL(400),
                  seen.insert(url.absoluteString).inserted else { return nil }
            return url
        }
    }

    /// 热门/推荐歌单封面（无需登录）+ 排行榜封面合并去重，
    /// 凑够封面池（单是推荐歌单只有 30 张，不够一屏不重复）。
    private static func hotCoverURLs() async -> [URL] {
        var urls: [URL] = []
        if let playlists = try? await NeteaseAPI.personalizedPlaylists(limit: 30) {
            urls += playlists.compactMap { $0.coverURL?.resizedImageURL(400) }
        }
        if let toplists = try? await NeteaseAPI.toplists() {
            urls += toplists.compactMap { $0.coverImgUrl?.resizedImageURL(400) }
        }
        var seen = Set<String>()
        return urls.filter { seen.insert($0.absoluteString).inserted }
    }
}

/// 图片已经就绪的开屏封面：URL 与已解码图片成对保存，
/// 墙上每一格渲染时直接用现成图片，不做逐格异步加载。
private struct SplashReadyCover {
    let url: URL
    let image: PlatformImage
}

/// 开屏封面 URL 的本地缓存（只存 URL 字符串，图片本身走 ImageCache 磁盘缓存）。
private enum SplashCoverCache {
    static let recentKey = "splash.recentCoverURLs"
    static let hotKey = "splash.hotCoverURLs"

    static func urls(forKey key: String) -> [URL] {
        (UserDefaults.standard.stringArray(forKey: key) ?? []).compactMap(URL.init(string:))
    }

    static func store(_ urls: [URL], forKey key: String) {
        UserDefaults.standard.set(urls.prefix(60).map(\.absoluteString), forKey: key)
    }

    /// 冷启动同步种子：进程内只算一次（视图 struct 会被反复重建，
    /// 不能每次 init 都读盘）。优先当前登录态对应的缓存，空了用另一份，
    /// 保证只要以前拉到过封面，第一帧墙上就有真封面。
    @MainActor
    static let seed: [SplashReadyCover] = {
        let loggedIn = AccountStore.shared.hasAuthCookie
            || !MusicAccountManager.shared.accounts.isEmpty
        // 两份缓存合并去重（当前登录态的排前面），种子池同样
        // 扩到 60 张，第一帧就尽量不重复。
        var seen = Set<String>()
        let urls = (SplashCoverCache.urls(forKey: loggedIn ? recentKey : hotKey)
            + SplashCoverCache.urls(forKey: loggedIn ? hotKey : recentKey))
            .filter { seen.insert($0.absoluteString).inserted }
        // 只保留图片同步可用的封面；读不到图片的 URL 不上墙，
        // 免得格子先空着、异步加载回来才出图。
        return urls.prefix(60).compactMap { url in
            guard let image = ImageCache.shared.cachedImage(for: url) ?? diskImage(for: url)
            else { return nil }
            return SplashReadyCover(url: url, image: image)
        }
    }()

    /// 同步直读 ImageCache 的磁盘文件（文件名是 URL 的 MD5，与
    /// ImageCache.cacheKey 一致）。必须在这里就把像素解码完：
    /// PlatformImage(data:) 是懒解码，第一次画到屏幕上才解，
    /// 格子漂移进屏幕的那一帧就是白的、下一帧才出图。
    /// 用 ImageIO 缩略图接口立即解码并压到 400px 内（与
    /// ImageCache.decode 同一做法）。
    private static func diskImage(for url: URL) -> PlatformImage? {
        let digest = Insecure.MD5.hash(data: Data(url.imageSourceURL.absoluteString.utf8))
        let key = digest.map { String(format: "%02x", $0) }.joined()
        guard let data = try? Data(contentsOf: CodaPaths.imageCache.appendingPathComponent(key)),
              let source = CGImageSourceCreateWithData(data as CFData, [
                  kCGImageSourceShouldCache: false,
              ] as CFDictionary) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: 400,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
        else { return nil }
        return PlatformImage(cgImage: image)
    }
}

// MARK: - 封面墙

/// 倾斜漂移的封面墙：相邻行反向缓慢漂移，扫光每 5.5s 扫过，
/// 拖动整墙跟随、松手带惯性（衰减 exp(-2.6t)，同参考实现）。
@MainActor
private struct SplashCoverWall: View {
    /// 图片全部就绪的封面；为空时整墙显示彩色渐变占位（不白屏）。
    let covers: [SplashReadyCover]
    let colorScheme: ColorScheme

    // 参考实现参数按演示画布等比缩放：演示 pitchX 150、行交错 57、
    // 倾斜 -0.165 rad、漂移 600pt/22s、扫光周期 5.5s。真机按屏宽
    // 算 pitch，一排约 3 张出头可见，封面明显放大。
    private struct Metrics {
        let pitchX: CGFloat
        let pitchY: CGFloat
        let cardSize: CGFloat
        let stagger: CGFloat
        let rowCount: Int
        let cardsPerRow: Int
        let scale: CGFloat
        /// 四边额外铺的行/列数：墙倾斜 -9.45° 后，屏幕四角在墙
        /// 坐标里会探出未倾斜时的范围，不补余量左上/右下就是
        /// 空的背景三角；漂移时覆盖区间左右滑动，余量还要盖住
        /// 滑动到极端位置时的四角。
        let overscanRows: Int
        let overscanCols: Int
    }

    private func metrics(for size: CGSize) -> Metrics {
        let scale: CGFloat = 1.16
        let pitchX = min(132, max(92, size.width / 3.7))
        // 纵向 pitch 与横向一致：之前 pitchY = pitchX × 1.15，
        // 纵向缝隙比横向大一截，墙稀稀拉拉全是白色空隙。
        // 现在横纵缝隙都是 pitch 的约 9%（封面边长的约 10%），
        // 整墙密实，背景只剩细线。
        let pitchY = pitchX
        let visibleWidth = size.width / scale
        let visibleHeight = size.height / scale
        let rowCount = max(6, Int(ceil(visibleHeight / pitchY)) + 1)
        // 倾斜后屏幕角点在墙坐标里的最远探出量（逆旋转 + 除以
        // scale）：横向 (W/2·cosθ + H/2·sinθ)/scale，纵向同理
        // 交换 sin/cos。覆盖区间随漂移滑动一个 cycle，右端最退
        // 时只到 cycle 处，所以每侧补的列数要让
        // overscanCols × pitch ≥ 横向探出量 + 缝隙；
        // iPhone 约 3 列、iPad 约 5 列。纵向行数本身已按屏高
        // 铺满，再补至少 2 行盖住倾斜探出。
        let sinT = CGFloat(sin(0.165))
        let cosT = CGFloat(cos(0.165))
        let reachX = (size.width / 2 * cosT + size.height / 2 * sinT) / scale
        let reachY = (size.width / 2 * sinT + size.height / 2 * cosT) / scale
        let overscanCols = max(3, Int(ceil((reachX + 10) / pitchX)))
        let overscanRows = max(2, Int(ceil((reachY + 10) / pitchY
                                           - CGFloat(rowCount) / 2)))
        return Metrics(
            pitchX: pitchX,
            pitchY: pitchY,
            cardSize: pitchX - 10,
            stagger: pitchX * 57 / 150,
            rowCount: rowCount,
            cardsPerRow: max(5, Int(ceil(visibleWidth / pitchX)) + 1),
            scale: scale,
            overscanRows: overscanRows,
            overscanCols: overscanCols)
    }

    @State private var start = Date()
    @State private var dragBase: CGFloat = 0
    @State private var dragVelocity: CGFloat = 0
    @State private var releaseTime: Date?
    @State private var dragTranslation: CGFloat = 0
    @State private var isDragging = false

    var body: some View {
        GeometryReader { geo in
            TimelineView(.animation) { timeline in
                let t = timeline.date.timeIntervalSince(start)
                wall(size: geo.size, time: t, now: timeline.date)
            }
        }
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 4)
                .onChanged { value in
                    isDragging = true
                    releaseTime = nil
                    dragTranslation = value.translation.width
                }
                .onEnded { value in
                    // 惯性：松手速度按 exp(-2.6t) 衰减，解析积分见 dragOffset。
                    // DragGesture.Value.velocity 是 iOS 17+，用预测落点估算
                    // （与 LandscapeCoverFlowHost 同一做法）。
                    dragBase += value.translation.width
                    let projected = value.predictedEndTranslation.width - value.translation.width
                    dragVelocity = max(-1600, min(1600, projected / 0.25))
                    releaseTime = Date()
                    dragTranslation = 0
                    isDragging = false
                }
        )
        .accessibilityHidden(true)
    }

    private func dragOffset(now: Date) -> CGFloat {
        var offset = dragBase + dragTranslation
        if let releaseTime {
            let dt = now.timeIntervalSince(releaseTime)
            offset += dragVelocity / 2.6 * CGFloat(1 - exp(-2.6 * dt))
        }
        return offset
    }

    @ViewBuilder
    private func wall(size: CGSize, time t: TimeInterval, now: Date) -> some View {
        let m = metrics(for: size)
        // 漂移速度同参考（600pt/22s），连续累计后按行周期取模，无缝循环。
        let drift = CGFloat(t) * 600 / 22
        let drag = dragOffset(now: now)
        let cycle = m.pitchX * CGFloat(m.cardsPerRow)
        let steps = Self.arrangementSteps(count: covers.count, cardsPerRow: m.cardsPerRow,
                                          rowCount: m.rowCount)
        ZStack {
            // 绝对定位逐张摆放，不用 VStack/HStack：墙的理想尺寸比容器大，
            // 栈布局会把封面纵向压缩成横长方形（真机上脸被拉扁就是这个），
            // 甚至压成细条露出大片空白。绝对定位下每张恒为正方形。
            ZStack {
                // 四边各多铺 overscan 行/列，倾斜后四角也被封面
                // 盖住；位置整体平移同样的量，墙中心不变，
                // 封面大小/间距/标题按钮位置都不受影响。
                ForEach(-m.overscanRows..<(m.rowCount + m.overscanRows), id: \.self) { row in
                    ForEach(-m.overscanCols..<(m.cardsPerRow * 2 + m.overscanCols), id: \.self) { col in
                        coverCard(row: row, col: col, metrics: m, steps: steps)
                            .position(x: cardX(row: row, col: col, metrics: m,
                                               drift: drift, drag: drag, cycle: cycle)
                                        + CGFloat(m.overscanCols) * m.pitchX
                                        + m.cardSize / 2,
                                      y: CGFloat(row + m.overscanRows) * m.pitchY
                                        + m.cardSize / 2)
                    }
                }
            }
            .frame(width: cycle * 2 + CGFloat(m.overscanCols * 2) * m.pitchX,
                   height: m.pitchY * CGFloat(m.rowCount + m.overscanRows * 2),
                   alignment: .topLeading)
            .rotationEffect(.radians(-0.165))
            .scaleEffect(m.scale)
            sweep(size: size, time: t)
        }
        .frame(width: size.width, height: size.height)
        .clipped()
    }

    private func cardX(row: Int, col: Int, metrics m: Metrics,
                       drift: CGFloat, drag: CGFloat, cycle: CGFloat) -> CGFloat {
        let direction: CGFloat = row % 2 == 0 ? 1 : -1
        var offset = direction * drift + drag + CGFloat(row) * m.stagger
        offset = offset.truncatingRemainder(dividingBy: cycle)
        if offset > 0 { offset -= cycle }
        return offset + CGFloat(col) * m.pitchX
    }

    /// 打散排列步长：封面序号 = (列×stepX + 行×stepY) mod 总数。
    /// 评分第一优先：一屏网格（cardsPerRow × rowCount）内同一张
    /// 封面重复的最小间隔——池子够大时选到完全不重复的步长；
    /// 池子不够时让重复间隔拉到最远、不相邻。第二优先：横/竖/斜
    /// 相邻及行周期接缝处序号距离尽量大，避免同歌手封面挨着。
    private static var stepCache: [String: (Int, Int)] = [:]
    private static func arrangementSteps(count: Int, cardsPerRow: Int,
                                         rowCount: Int) -> (Int, Int) {
        guard count > 2 else { return (1, 1) }
        let cacheKey = "\(count)-\(cardsPerRow)-\(rowCount)"
        if let cached = stepCache[cacheKey] { return cached }
        func circularDistance(_ value: Int) -> Int {
            let r = ((value % count) + count) % count
            return min(r, count - r)
        }
        var best = (1, cardsPerRow)
        var bestRepeatGap = -1
        var bestNeighborGap = -1
        for stepX in 1..<count {
            for stepY in 1..<count {
                // 网格内同序号格子的最小切比雪夫距离（无重复记大数）。
                var seen: [Int: [(Int, Int)]] = [:]
                var repeatGap = Int.max
                for row in 0..<rowCount {
                    for col in 0..<cardsPerRow {
                        let index = (col * stepX + row * stepY) % count
                        for (seenRow, seenCol) in seen[index] ?? [] {
                            repeatGap = min(repeatGap,
                                            max(abs(row - seenRow), abs(col - seenCol)))
                        }
                        seen[index, default: []].append((row, col))
                        if repeatGap < bestRepeatGap { break }
                    }
                    if repeatGap < bestRepeatGap { break }
                }
                if repeatGap < bestRepeatGap { continue }
                let neighborGap = min(circularDistance(stepX), circularDistance(stepY),
                                      circularDistance(stepX + stepY),
                                      circularDistance(stepX - stepY),
                                      circularDistance((cardsPerRow - 1) * stepX))
                if repeatGap > bestRepeatGap || neighborGap > bestNeighborGap {
                    bestRepeatGap = repeatGap
                    bestNeighborGap = neighborGap
                    best = (stepX, stepY)
                }
            }
        }
        stepCache[cacheKey] = best
        return best
    }

    @ViewBuilder
    private func coverCard(row: Int, col: Int, metrics m: Metrics, steps: (Int, Int)) -> some View {
        let size = m.cardSize
        // overscan 行/列的 row/col 可为负，序号取模要归一到正数。
        let colIndex = ((col % m.cardsPerRow) + m.cardsPerRow) % m.cardsPerRow
        let rawIndex = colIndex * steps.0 + row * steps.1
        let index = covers.isEmpty ? 0
            : ((rawIndex % covers.count) + covers.count) % covers.count
        let radius = max(10, size * 0.15)
        ZStack {
            // 不透明白底绝不能当卡片底色：图片光栅化慢一帧时
            // 露出的就是白格子。垫一层深灰，正常被封面完全盖住，
            // 万一慢一帧也不是白闪。
            Color(white: 0.12)
            if covers.isEmpty {
                // 一张就绪封面都没有（首次安装/缓存被清）：彩色渐变占位，
                // 第一帧就显示，绝不白屏；新封面整批加载完再整墙替换。
                LinearGradient(colors: Self.placeholderColors[index % Self.placeholderColors.count],
                               startPoint: .topLeading, endPoint: .bottomTrailing)
                Image(systemName: "music.note")
                    .font(.system(size: size * 0.32, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.85))
            } else {
                // 图片已就绪，渲染时直接用，不逐格异步加载，
                // 漂移进屏幕的格子不会先白着再出图。
                Image(platformImage: covers[index].image)
                    .resizable()
                    .scaledToFill()
            }
        }
        .frame(width: size, height: size)
        .fixedSize()
        .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .strokeBorder(.white.opacity(colorScheme == .dark ? 0.12 : 0.18), lineWidth: 0.5)
        )
        // 不给每张卡加 shadow：整墙约 90 张卡随 TimelineView 逐帧
        // 移动，clip+shadow 每帧都要离屏渲染，掉帧时刚漂移进
        // 屏幕的格子来不及光栅化、先白一帧才出图。描边足够分层。
    }

    /// 扫光：5.5s 一周期，斜向光带扫过整墙（参考实现的 sweep）。
    private func sweep(size: CGSize, time t: TimeInterval) -> some View {
        let phase = (t / 5.5).truncatingRemainder(dividingBy: 1)
        let span = size.width + size.height
        let x = -span * 0.6 + CGFloat(phase) * span * 1.2
        return Rectangle()
            // 扫光保留但要弱：之前浅色 35% 白光带把整墙洗白。
            .fill(LinearGradient(colors: [.clear, .white.opacity(colorScheme == .dark ? 0.10 : 0.12), .clear],
                                 startPoint: .leading, endPoint: .trailing))
            .frame(width: 150, height: size.height * 1.6)
            .rotationEffect(.degrees(24))
            .offset(x: x)
            .blendMode(colorScheme == .dark ? .plusLighter : .overlay)
            .allowsHitTesting(false)
    }

    private static let placeholderColors: [[Color]] = [
        [.indigo, .purple], [.pink, .orange], [.teal, .blue], [.green, .mint],
        [.orange, .red], [.blue, .cyan], [.purple, .pink], [.brown, .orange],
    ]
}

// MARK: - 霓虹呼吸按钮

/// 胶囊按钮，边框和光晕呼吸脉动（周期 2.6s）：
/// 浅色模式黑光晕、深色模式白光晕。
private struct SplashNeonButton: View {
    let title: String
    let colorScheme: ColorScheme
    var action: () -> Void

    @State private var pressed = false

    private var glow: Color { colorScheme == .dark ? .white : .black }
    private var foreground: Color { colorScheme == .dark ? .white : Color(red: 0.08, green: 0.09, blue: 0.10) }

    var body: some View {
        TimelineView(.animation) { timeline in
            let phase = timeline.date.timeIntervalSinceReferenceDate / 2.6 * 2 * .pi
            let breathe = 0.5 + 0.5 * cos(phase) // 0...1
            Button {
                // 触感走播放与音频里的档位设置（关=不震，大小按档位）。
                IMusicHaptics.lightImpact()
                action()
            } label: {
                Text(title)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(foreground)
                    .padding(.horizontal, 24)
                    .padding(.vertical, 10)
                    .frame(minWidth: 84, minHeight: 40)
                    .background(
                        ZStack {
                            // Outer glow only: blurred rim sits behind the
                            // solid fill, so it can only show outside.
                            Capsule()
                                .stroke(glow.opacity(0.35 + 0.35 * breathe), lineWidth: 2)
                                .blur(radius: CGFloat(6 + 5 * breathe))
                            // Solid fill matching the background (demo:
                            // clean interior, colour only around the edge).
                            Capsule().fill(colorScheme == .dark ? Color.black : Color.white)
                        }
                    )
                    .overlay(
                        Capsule().strokeBorder(glow.opacity(0.65 + 0.35 * breathe), lineWidth: 1.4)
                    )
                    .shadow(color: glow.opacity(0.45 + 0.35 * breathe),
                            radius: CGFloat(10 + 10 * breathe), y: 0)
                    .shadow(color: glow.opacity(0.35 + 0.30 * breathe),
                            radius: CGFloat(4 + 6 * breathe), y: 0)
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .scaleEffect(pressed ? 0.94 : 1)
            .simultaneousGesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { _ in
                        if !pressed {
                            withAnimation(.spring(response: 0.22, dampingFraction: 0.7)) { pressed = true }
                        }
                    }
                    .onEnded { _ in
                        withAnimation(.spring(response: 0.3, dampingFraction: 0.45)) { pressed = false }
                    }
            )
        }
    }
}
#endif
