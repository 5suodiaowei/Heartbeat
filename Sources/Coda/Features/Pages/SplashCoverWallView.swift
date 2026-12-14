// SPDX-License-Identifier: GPL-3.0-only
// 开屏封面墙：倾斜漂移的封面墙，铺满整个屏幕、
// 延伸到标题和按钮后面；标题/胶囊按钮叠在墙上面。
// 动画页没有 App 图标（图标只在静态启动图上）。
//
// 动效改编自 Stringers 手机动效库的「弧光海报引导流」
// (living-posters-carousel, https://stringers.io/motion/,
//  komako-workshop/stringers, MIT License)。保留其参数：墙倾斜 -9.45°
// (-0.165 rad)、卡片 pitch 150pt、行间交错 57pt、相邻行反向漂移
// (600pt / 22s)、拖拽惯性衰减 exp(-2.6t)、
// 入场弹簧 (response 0.8, damping 0.85) 与按钮按压弹簧
// (response 0.3, damping 0.45)。原版海报是 Metal 逐像素程序绘制，
// 这里换成真实歌曲封面（单个 Canvas 绘制 + 现有 ImageCache），背景跟随
// 设置里的主题模式（默认深色；跟随系统时才看系统外观，由
// IOSMainWindow 给开屏单独挂 .preferredColorScheme），按钮改为霓虹呼吸黑白版。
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
        .task(id: isLoggedIn) { scheduleCoverRefresh() }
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
                    ButtonHaptics.tap()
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
                    Button("取消") { ButtonHaptics.tap(); showLoginList = false }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    // MARK: - 封面数据

    /// 刷新只跑一次、且故意晚 1.5 秒再开始：它纯粹是给下次
    /// 冷启动备缓存，赶在开屏动画头一秒里拉网络+预热解码，
    /// 只会和动画抢 CPU 把首帧拖卡。脱离视图生命周期跑，
    /// 用户提前点「音乐」进主页也不会把这次刷新取消掉。
    private static var coverRefreshScheduled = false
    private func scheduleCoverRefresh() {
        guard !Self.coverRefreshScheduled else { return }
        Self.coverRefreshScheduled = true
        let loggedIn = isLoggedIn
        Task.detached(priority: .utility) {
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            await Self.loadCovers(loggedIn: loggedIn)
        }
    }

    /// 第一帧已用同步种子（缓存里图片就绪的封面）显示；这里异步刷新
    /// 只为下次冷启动备好缓存：新 URL 存本地、图片预热进 ImageCache，
    /// 本次开屏绝不换墙。第一帧是什么排版，这次全程就是什么排版。
    private static func loadCovers(loggedIn: Bool) async {
        let key = loggedIn ? SplashCoverCache.recentKey : SplashCoverCache.hotKey
        var fetched = loggedIn ? await recentCoverURLs() : await hotCoverURLs()
        // 封面池 44 张：最近播放去重后常常只剩十几张，
        // 一屏二十几格必然同一张重复；不够就混入热门歌单
        // 封面补足（最近播放优先排前面），保证可见范围不重复。
        if fetched.count < poolTarget {
            let supplement = loggedIn ? await hotCoverURLs()
                                      : await recentCoverURLs()
            var seen = Set(fetched.map(\.absoluteString))
            fetched += supplement.filter { seen.insert($0.absoluteString).inserted }
        }
        if fetched.isEmpty {
            // 网络拉不到就退回上次缓存的 URL，同样整批预加载后再上墙。
            fetched = SplashCoverCache.urls(forKey: key)
        }
        guard !fetched.isEmpty else { return }
        SplashCoverCache.store(fetched, forKey: key)
        // 本次开屏不换墙，无条件：以前种子少于 45 张时异步整批
        // 加载完就整墙替换，封面集合变了、排列步长又随池子大小
        // 变化，墙闪一下变成另外的排版（种子够 45 张时才不换，
        // 所以是「有时候」闪）。现在新封面只预热进图片缓存，
        // 下次冷启动种子直接用新的；种子为空时本次全程占位墙，
        // 同样不中途换成真封面。
        await ImageCache.shared.prefetch(urls: Array(fetched.prefix(poolTarget)))
    }

    /// 封面池目标张数（五排后一屏墙格 iPhone 约 25 个、iPad 约
    /// 30 个，44 张足够不重复；池子小一截，冷启动同步解码也少一截）。
    private static let poolTarget = 44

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
    /// 预先建好的 SwiftUI Image：Canvas 每帧每格新建
    /// Image(platformImage:) 是白花的分配，种子时建一次。
    let swiftUIImage: Image
    /// scaledToFill 绘制尺寸与卡片边长的比例，种子时算一次，
    /// 每帧只乘 cardSize，不再读图片尺寸做除法。
    let fillWidthFactor: CGFloat
    let fillHeightFactor: CGFloat

    init(url: URL, image: PlatformImage) {
        self.url = url
        self.image = image
        self.swiftUIImage = Image(platformImage: image)
        let w = max(image.size.width, 1)
        let h = max(image.size.height, 1)
        let fill = max(1 / w, 1 / h)
        self.fillWidthFactor = w * fill
        self.fillHeightFactor = h * fill
    }
}

/// 开屏封面 URL 的本地缓存（只存 URL 字符串，图片本身走 ImageCache 磁盘缓存）。
private enum SplashCoverCache {
    static let recentKey = "splash.recentCoverURLs"
    static let hotKey = "splash.hotCoverURLs"

    static func urls(forKey key: String) -> [URL] {
        (UserDefaults.standard.stringArray(forKey: key) ?? []).compactMap(URL.init(string:))
    }

    static func store(_ urls: [URL], forKey key: String) {
        UserDefaults.standard.set(urls.prefix(44).map(\.absoluteString), forKey: key)
    }

    /// 冷启动同步种子：进程内只算一次（视图 struct 会被反复重建，
    /// 不能每次 init 都读盘）。优先当前登录态对应的缓存，空了用另一份，
    /// 保证只要以前拉到过封面，第一帧墙上就有真封面。
    @MainActor
    static let seed: [SplashReadyCover] = {
        let loggedIn = AccountStore.shared.hasAuthCookie
            || !MusicAccountManager.shared.accounts.isEmpty
        // 两份缓存合并去重（当前登录态的排前面），种子池 44 张，
        // 第一帧就尽量不重复。
        var seen = Set<String>()
        let urls = (SplashCoverCache.urls(forKey: loggedIn ? recentKey : hotKey)
            + SplashCoverCache.urls(forKey: loggedIn ? hotKey : recentKey))
            .filter { seen.insert($0.absoluteString).inserted }
        // 只保留图片同步可用的封面；读不到图片的 URL 不上墙，
        // 免得格子先空着、异步加载回来才出图。
        // 44 张读盘+解码必须并行：以前在主线程一张张串行解，
        // 冷启动第一帧被堵几百毫秒，开屏动画一上来就卡一下。
        // 并行解完仍是同步种子，第一帧整墙齐全、不白格、
        // 之后也不换排版，只是把等待压到几分之一。
        let candidates = Array(urls.prefix(44))
        final class DecodedBox {
            var covers: [SplashReadyCover?]
            let lock = NSLock()
            init(count: Int) { covers = Array(repeating: nil, count: count) }
        }
        let box = DecodedBox(count: candidates.count)
        DispatchQueue.concurrentPerform(iterations: candidates.count) { index in
            let url = candidates[index]
            guard let image = ImageCache.shared.cachedImage(for: url) ?? diskImage(for: url)
            else { return }
            box.lock.lock()
            box.covers[index] = SplashReadyCover(url: url, image: image)
            box.lock.unlock()
        }
        let seed = box.covers.compactMap { $0 }
        // 种子图登记进 ImageCache 内存缓存：不登记的话，随后的
        // 预热会以为这 44 张都没缓存、再从磁盘重解一遍，
        // 和开屏动画抢 CPU，又卡一下。
        for cover in seed {
            ImageCache.shared.registerDecodedImage(cover.image, for: cover.url)
        }
        return seed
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
        guard let data = try? Data(contentsOf: CodaPaths.imageCache.appendingPathComponent(key),
                                   options: .mappedIfSafe),
              let source = CGImageSourceCreateWithData(data as CFData, [
                  kCGImageSourceShouldCache: false,
              ] as CFDictionary) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            // 五排后卡片实际显示约 157pt（@3x 约 470px），源图
            // 本身 400px，解满 400px 只放大 1.18 倍不发虚；再大
            // 源图也没有更多像素，只多解码和纹理上传开销。
            kCGImageSourceThumbnailMaxPixelSize: 400,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
        else { return nil }
        return PlatformImage(cgImage: image)
    }
}

// MARK: - 封面墙

/// 倾斜漂移的封面墙：相邻行反向缓慢漂移，
/// 拖动整墙跟随、松手带惯性（衰减 exp(-2.6t)，同参考实现）。
@MainActor
private struct SplashCoverWall: View {
    /// 图片全部就绪的封面；为空时整墙显示彩色渐变占位（不白屏）。
    let covers: [SplashReadyCover]
    let colorScheme: ColorScheme

    // 参考实现参数按演示画布等比缩放：演示 pitchX 150、行交错 57、
    // 倾斜 -0.165 rad、漂移 600pt/22s。真机按屏宽
    // 算 pitch：iPhone 五排（原七排 pitch 放大约 1.4 倍，封面跟着
    // 放大填满，每帧少画约三成卡片减掉帧），iPad 封顶同比例放大、
    // 排数同样减少。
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
        /// 屏幕四角在墙坐标里的探出量：卡片中心超出这个范围
        /// 再加一张卡的余量，就完全在屏幕外，不用渲染。
        let reachX: CGFloat
        let reachY: CGFloat
    }

    private func metrics(for size: CGSize) -> Metrics {
        let scale: CGFloat = 1.16
        let pitchX = min(185, max(129, size.width / 2.64))
        // 纵向 pitch 与横向一致：之前 pitchY = pitchX × 1.15，
        // 纵向缝隙比横向大一截，墙稀稀拉拉全是白色空隙。
        // 现在横纵缝隙都是 pitch 的约 9%（封面边长的约 10%），
        // 整墙密实，背景只剩细线。
        let pitchY = pitchX
        let visibleWidth = size.width / scale
        let visibleHeight = size.height / scale
        // 行数取与屏高最接近的整数行：整墙居中后上下只裁掉
        // 几 pt，第一排从顶部完整开始、最后一排完整收尾。
        // 旧公式 ceil+1 多出一整行，上下各露半排。倾斜探出
        // 的四角由 overscan 行补，不露空。
        let rowCount = max(3, Int((visibleHeight / pitchY).rounded()))
        // 倾斜后屏幕角点在墙坐标里的最远探出量（逆旋转 + 除以
        // scale）：横向 (W/2·cosθ + H/2·sinθ)/scale，纵向同理
        // 交换 sin/cos。覆盖区间随漂移滑动一个 cycle，右端最退
        // 时只到 cycle 处，所以每侧补的列数要让
        // overscanCols × pitch ≥ 横向探出量 + 缝隙；
        // iPhone 约 2 列、iPad 约 3 列。纵向行数本身已按屏高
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
            cardSize: pitchX * 0.906,
            stagger: pitchX * 57 / 150,
            rowCount: rowCount,
            cardsPerRow: max(5, Int(ceil(visibleWidth / pitchX)) + 1),
            scale: scale,
            overscanRows: overscanRows,
            overscanCols: overscanCols,
            reachX: reachX,
            reachY: reachY)
    }

    /// 漂移相位：driftBase 是 driftAnchor 时刻已累计的漂移距离。
    /// 拖动时冻结相位（手指下封面不再自己走，拖到哪停在哪），
    /// 松手后从冻结处继续漂移，不再回到原来的运行轨迹。
    @State private var driftBase: CGFloat = 0
    @State private var driftAnchor = Date()
    @State private var dragBase: CGFloat = 0
    @State private var dragVelocity: CGFloat = 0
    @State private var releaseTime: Date?
    @State private var dragTranslation: CGFloat = 0
    @State private var isDragging = false

    /// 漂移速度同参考（600pt/22s）。
    private static let driftSpeed: CGFloat = 600 / 22

    private func driftDistance(now: Date) -> CGFloat {
        if isDragging { return driftBase }
        return driftBase + CGFloat(now.timeIntervalSince(driftAnchor)) * Self.driftSpeed
    }

    /// 手指位移投影到墙的横轴（墙倾斜 -0.165 rad）：沿行方向
    /// 1:1 跟随，斜着滑也不会和封面错位。
    private static let tiltCos = CGFloat(cos(0.165))
    private static let tiltSin = CGFloat(sin(0.165))
    private func wallTranslation(_ translation: CGSize) -> CGFloat {
        translation.width * Self.tiltCos - translation.height * Self.tiltSin
    }

    var body: some View {
        GeometryReader { geo in
            // 漂移只有 27pt/s，60fps 足够顺；
            // 不限帧时 ProMotion 按 120Hz 每帧重建整墙视图，
            // 冷启动头几帧还要叠加纹理上传，就是那一下掉帧。
            // 拖动时暂停定时刷新：漂移已冻结，画面只随手指动，
            // 触摸事件本身驱动重绘；不暂停就是定时 60fps 加
            // 触摸刷新双重重绘整墙，拖动时反而更容易掉帧。
            // 松手恢复，惯性和漂移靠定时刷新推进。
            TimelineView(.animation(minimumInterval: 1.0 / 60.0,
                                    paused: isDragging)) { timeline in
                wall(size: geo.size, drift: driftDistance(now: timeline.date),
                     now: timeline.date)
            }
        }
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 4)
                .onChanged { value in
                    if !isDragging {
                        // 抓取瞬间定格：漂移相位冻结，上一次惯性
                        // 已经滑出的距离并入 dragBase。以前惯性
                        // 位移只挂在 releaseTime 上，一抓就被清掉，
                        // 墙跳回惯性前的旧位置。
                        let now = Date()
                        driftBase = driftDistance(now: now)
                        dragBase = dragOffset(now: now)
                        releaseTime = nil
                        dragVelocity = 0
                        isDragging = true
                    }
                    dragTranslation = wallTranslation(value.translation)
                }
                .onEnded { value in
                    // 惯性：松手速度按 exp(-2.6t) 衰减，解析积分见 dragOffset。
                    // DragGesture.Value.velocity 是 iOS 17+，用预测落点估算
                    // （与 LandscapeCoverFlowHost 同一做法）：预测多滑的
                    // 距离就是惯性总距离，速度 = 距离 × 衰减系数，
                    // 落点和系统预测一致，不多滑也不回弹。
                    let now = Date()
                    dragBase += wallTranslation(value.translation)
                    let projected = wallTranslation(value.predictedEndTranslation)
                        - wallTranslation(value.translation)
                    dragVelocity = max(-1600, min(1600, projected * 2.6))
                    releaseTime = now
                    dragTranslation = 0
                    isDragging = false
                    // 漂移从拖到的新位置继续，不回原轨迹。
                    driftAnchor = now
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

    // 整墙单个 Canvas 绘制，不再是几十个卡片视图：以前
    // TimelineView 每帧重建约 70 张卡的视图树（每张 ZStack+
    // Image+clip+描边），冷启动头几帧还要叠加主界面构建和
    // 纹理上传，就是那一下卡顿掉帧。原版 Stringers 是 Metal
    // 逐像素绘制，整墙一个绘制面；Canvas 同理一个图层，
    // 每帧只是把已解码封面按原坐标画一遍。布局数学与旧版
    // 完全一致：metrics/cardX/排列步长/剔除条件/倾斜/缩放
    // 都没动，封面大小、间隙、排版、标题按钮位置不变。
    private func wall(size: CGSize, drift: CGFloat, now: Date) -> some View {
        let m = metrics(for: size)
        // 漂移距离由 driftDistance 给出（拖动时冻结），
        // 连续累计后按行周期取模，无缝循环。
        let drag = dragOffset(now: now)
        let cycle = m.pitchX * CGFloat(m.cardsPerRow)
        let steps = Self.arrangementSteps(count: covers.count, cardsPerRow: m.cardsPerRow,
                                          rowCount: m.rowCount)
        let innerWidth = cycle * 2 + CGFloat(m.overscanCols * 2) * m.pitchX
        let innerHeight = m.pitchY * CGFloat(m.rowCount + m.overscanRows * 2)
        return Canvas(opaque: true) { context, canvasSize in
            // 不透明画布先填背景色（墙后本来就是纯色背景），
            // 省掉整屏 alpha 合成；间隙露出的还是这个颜色。
            context.fill(Path(CGRect(origin: .zero, size: canvasSize)),
                         with: .color(colorScheme == .dark ? .black : .white))
            // 与旧版坐标系等价：内层墙在外层居中，绕中心
            // 旋转 -0.165 rad 再缩放 scale。
            context.translateBy(x: canvasSize.width / 2, y: canvasSize.height / 2)
            context.rotate(by: .radians(-0.165))
            context.scaleBy(x: m.scale, y: m.scale)
            context.translateBy(x: -innerWidth / 2, y: -innerHeight / 2)
            for row in -m.overscanRows..<(m.rowCount + m.overscanRows) {
                for col in -m.overscanCols..<(m.cardsPerRow * 2 + m.overscanCols) {
                    let x = cardX(row: row, col: col, metrics: m,
                                  drift: drift, drag: drag, cycle: cycle)
                        + CGFloat(m.overscanCols) * m.pitchX
                        + m.cardSize / 2
                    let y = CGFloat(row + m.overscanRows) * m.pitchY
                        + m.cardSize / 2
                    // 屏外剔除：卡片中心超出探出量再加半对角线
                    // （0.72×边长）就整张在屏幕外，跳过不画；
                    // 余量比旧版一整张卡紧，四角覆盖不变，
                    // 边缘少画几张。
                    guard abs(x - innerWidth / 2) <= m.reachX + m.cardSize * 0.72,
                          abs(y - innerHeight / 2) <= m.reachY + m.cardSize * 0.72
                    else { continue }
                    drawCard(context: context, row: row, col: col,
                             center: CGPoint(x: x, y: y),
                             metrics: m, steps: steps)
                }
            }
        } symbols: {
            // 占位墙的音符（无封面时用），尺寸在绘制时缩放。
            Image(systemName: "music.note")
                .font(.system(size: 32, weight: .semibold))
                .foregroundStyle(.white.opacity(0.85))
                .tag(1)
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
        // 这段搜索在冷启动第一帧的主线程上跑（结果有缓存，
        // 只跑一次），以前每组步长都新建字典+数组，59×59 组
        // 分配下来就是一记掉帧。现在用定长数组+轮次戳复用，
        // 零分配；找到「一屏不重复且相邻间隔够大」的步长
        // 直接收工，不再把所有组合跑完。
        var seenStamp = [Int](repeating: 0, count: count)
        var seenRow = [Int](repeating: 0, count: count)
        var seenCol = [Int](repeating: 0, count: count)
        var round = 0
        search: for stepX in 1..<count {
            for stepY in 1..<count {
                round += 1
                // 网格内同序号格子的最小切比雪夫距离（无重复记大数）。
                // 同序号只记最近一次出现位置：有没有重复判断
                // 仍然准确（重复必被抓到），重复间隔是近似值，
                // 只影响池子不够大时选哪组步长。
                var repeatGap = Int.max
                for row in 0..<rowCount {
                    for col in 0..<cardsPerRow {
                        let index = (col * stepX + row * stepY) % count
                        if seenStamp[index] == round {
                            repeatGap = min(repeatGap,
                                            max(abs(row - seenRow[index]),
                                                abs(col - seenCol[index])))
                            if repeatGap < bestRepeatGap { break }
                        }
                        seenStamp[index] = round
                        seenRow[index] = row
                        seenCol[index] = col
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
                    // 一屏不重复已经达成、相邻间隔又达到池子的
                    // 三分之一，再找下去只是边际优化，不值得
                    // 占着第一帧。
                    if bestRepeatGap == Int.max && bestNeighborGap >= count / 3 {
                        break search
                    }
                }
            }
        }
        stepCache[cacheKey] = best
        return best
    }

    /// 在 Canvas 里画一张卡，样子与旧 coverCard 完全一致：
    /// 深灰垫底、封面 scaledToFill、圆角裁剪、0.5pt 描边；
    /// 无封面时彩色渐变+音符占位。
    private func drawCard(context: GraphicsContext, row: Int, col: Int,
                          center: CGPoint, metrics m: Metrics, steps: (Int, Int)) {
        let size = m.cardSize
        // overscan 行/列的 row/col 可为负，序号取模要归一到正数。
        let colIndex = ((col % m.cardsPerRow) + m.cardsPerRow) % m.cardsPerRow
        let rawIndex = colIndex * steps.0 + row * steps.1
        let index = covers.isEmpty ? 0
            : ((rawIndex % covers.count) + covers.count) % covers.count
        let radius = max(10, size * 0.15)
        let rect = CGRect(x: center.x - size / 2, y: center.y - size / 2,
                          width: size, height: size)
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        let path = shape.path(in: rect)
        var clipped = context
        clipped.clip(to: path)
        if covers.isEmpty {
            // 渐变不透明全盖卡片，不白格。真封面同样不垫底——
            // 图片不透明、scaledToFill 全盖，垫底每帧每格白填一遍。
            // 一张就绪封面都没有（首次安装/缓存被清）：彩色渐变
            // 占位，第一帧就显示，绝不白屏。
            let colors = Self.placeholderColors[index % Self.placeholderColors.count]
            clipped.fill(path, with: .linearGradient(
                Gradient(colors: colors),
                startPoint: rect.origin,
                endPoint: CGPoint(x: rect.maxX, y: rect.maxY)))
            if let note = clipped.resolveSymbol(id: 1) {
                let noteHeight = size * 0.32
                clipped.draw(note, in: CGRect(
                    x: center.x - noteHeight * 0.4, y: center.y - noteHeight / 2,
                    width: noteHeight * 0.8, height: noteHeight))
            }
        } else {
            // 图片已就绪直接画，不逐格异步加载，漂移进屏幕的
            // 格子不会先白着再出图。scaledToFill 等价裁剪，
            // Image 与比例种子时预存，每帧只乘边长。
            let cover = covers[index]
            let drawSize = CGSize(width: size * cover.fillWidthFactor,
                                  height: size * cover.fillHeightFactor)
            clipped.draw(cover.swiftUIImage, in: CGRect(
                x: center.x - drawSize.width / 2,
                y: center.y - drawSize.height / 2,
                width: drawSize.width, height: drawSize.height))
        }
        // 描边与旧版 strokeBorder 一致（内侧 0.5pt）。
        context.stroke(shape.path(in: rect.insetBy(dx: 0.25, dy: 0.25)),
                       with: .color(.white.opacity(colorScheme == .dark ? 0.12 : 0.18)),
                       lineWidth: 0.5)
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
        // 呼吸周期 2.6s，30fps 足够；每帧都有 blur+双 shadow
        // 离屏渲染，不限帧就是白白和封面墙抢 GPU。
        TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { timeline in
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
                            // blur 半径固定、只呼吸透明度：半径每帧
                            // 变会让离屏模糊每帧重算，和封面墙抢
                            // GPU；固定半径系统可缓存模糊结果。
                            Capsule()
                                .stroke(glow.opacity(0.35 + 0.35 * breathe), lineWidth: 2)
                                .blur(radius: 8)
                            // Solid fill matching the background (demo:
                            // clean interior, colour only around the edge).
                            Capsule().fill(colorScheme == .dark ? Color.black : Color.white)
                        }
                    )
                    .overlay(
                        Capsule().strokeBorder(glow.opacity(0.65 + 0.35 * breathe), lineWidth: 1.4)
                    )
                    .shadow(color: glow.opacity(0.45 + 0.35 * breathe),
                            radius: 15, y: 0)
                    .shadow(color: glow.opacity(0.35 + 0.30 * breathe),
                            radius: 7, y: 0)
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
