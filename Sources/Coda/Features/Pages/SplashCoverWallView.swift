// SPDX-License-Identifier: GPL-3.0-only
// 开屏封面墙：经典斜飘封面墙铺满全屏，标题和「音乐」按钮
// 叠在墙上面。
//
// 动效改编自 Stringers 手机动效库的「弧光海报引导流」
// (living-posters-carousel, https://stringers.io/motion/,
//  komako-workshop/stringers, MIT License)。保留其参数：墙倾斜 -9.45°
// (-0.165 rad)、卡片 pitch 150pt、行间交错 57pt、相邻行反向漂移
// (600pt / 22s)、拖拽惯性衰减 exp(-2.6t)、
// 入场弹簧 (response 0.8, damping 0.85) 与按钮按压弹簧
// (response 0.3, damping 0.45)。原版海报是 Metal 逐像素程序绘制，
// 这里换成真实歌曲封面（整排预合成贴图平移 + 现有 ImageCache），背景跟随
// 设置里的主题模式（默认深色；跟随系统时才看系统外观，由
// IOSMainWindow 给开屏单独挂 .preferredColorScheme），按钮改为液态玻璃 GlassButton（见文末）。
// 详见 ThirdPartyNotices/StringersLivingPosters.md。

#if os(iOS)
import CryptoKit
import ImageIO
import SwiftUI

/// 冷启动开屏页。每次冷启动显示（由 IOSMainWindow 的 @State 控制，
/// 从后台切回不重播）；不自动跳转、不任意点跳转，只有按钮能走：
/// 登录与否界面一样，按钮都是「音乐」，点一下进主页（未登录
/// 不用先登录，登录入口在主页里）。封面仍分登录态：已登录
/// 最近播放，未登录热门封面。
@MainActor
struct SplashCoverWallView: View, Equatable {
    @Environment(\.colorScheme) private var colorScheme

    /// 只决定封面数据源（已登录最近播放 / 未登录热门），界面和
    /// 按钮不分登录态。由根视图在挂载时同步算好传入（cookie /
    /// 已保存账号，bootstrap 还没跑也不会误判）。
    /// 本视图不观察 AccountStore / MusicAccountManager：以前
    /// @EnvironmentObject + @ObservedObject 挂着，账号任何一次
    /// @Published（bootstrap、资料库刷新）都把开屏整页重绘
    /// 一遍，和漂移动画抢同一帧。Equatable 同理：根视图因
    /// 播放进度等发布重算 body 时，开屏 body 不跟着重跑，
    /// 只有 TimelineView 的漂移在动。
    let isLoggedIn: Bool

    /// 点「音乐」后由根视图淡出开屏页。
    var onEnter: () -> Void

    static func == (lhs: SplashCoverWallView, rhs: SplashCoverWallView) -> Bool {
        lhs.isLoggedIn == rhs.isLoggedIn
    }

    /// 墙上只放图片已经就绪的封面（URL + 已解码图片成对保存）。
    /// 没加载完的封面绝不上墙，漂移进屏幕的格子不会先白着再出图。
    @State private var readyCovers: [SplashReadyCover]

    init(isLoggedIn: Bool, onEnter: @escaping () -> Void) {
        self.isLoggedIn = isLoggedIn
        self.onEnter = onEnter
        // 同步种子：上次缓存的封面 URL + 已落盘的图片，第一帧直接显示。
        // 以前 coverURLs 从空数组起步、靠 .task 异步填充，图片又要等
        // ImageCache 异步读盘/网络，冷启动先白屏几秒。
        _readyCovers = State(initialValue: SplashCoverCache.seed)
    }

    private var background: Color { colorScheme == .dark ? .black : .white }
    private var foreground: Color { colorScheme == .dark ? .white : Color(red: 0.08, green: 0.09, blue: 0.10) }

    var body: some View {
        GeometryReader { geo in
            classicBody(geo: geo)
        }
    }

    /// 经典斜飘墙：封面墙铺满整个屏幕、延伸到标题和按钮
    /// 后面；标题/胶囊按钮叠在墙上面，没有 logo。
    @ViewBuilder
    private func classicBody(geo: GeometryProxy) -> some View {
            ZStack {
                background.ignoresSafeArea()
                ClassicSplashCoverWall(covers: readyCovers, colorScheme: colorScheme)
                    // 高度留 15% 余量盖住安全区，封面一直铺到屏幕上下边缘。
                    .frame(width: geo.size.width, height: geo.size.height * 1.15)
                    .ignoresSafeArea()
                VStack(spacing: 0) {
                    Spacer()
                    Text("Heartbeat")
                        .font(.system(size: 42, weight: .bold))
                        .foregroundStyle(foreground)
                        .shadow(color: background.opacity(0.55), radius: 12)
                    SplashGlassButton(title: "音乐", colorScheme: colorScheme) {
                        onEnter()
                    }
                    .padding(.top, 20)
                }
                .padding(.bottom, geo.size.height * 0.13)
                .frame(width: geo.size.width, height: geo.size.height,
                       alignment: .bottom)
            }
    }

    // MARK: - 封面数据

    /// 刷新只跑一次，由根视图在开屏退出、进主页后触发，再晚
    /// 6 秒开始：它纯粹是给下次冷启动备缓存。以前开屏一出现
    /// 就倒计时 6 秒，用户在开屏停超过 6 秒时，拉网络+预热
    /// 44 张封面解码正好砸在漂移动画上（视频里 6.7 秒那记
    /// 冻帧就是它）。现在开屏停留期间什么后台活都不跑；
    /// 进主页 6 秒后主界面早加载完了，这路 utility 活在后台
    /// 慢慢跑不碍事。脱离视图生命周期跑，不会被取消。
    private static var coverRefreshScheduled = false
    static func scheduleCoverRefresh(loggedIn: Bool) {
        guard !coverRefreshScheduled else { return }
        coverRefreshScheduled = true
        Task.detached(priority: .utility) {
            try? await Task.sleep(nanoseconds: 6_000_000_000)
            await loadCovers(loggedIn: loggedIn)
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
    /// 预先裁成正方形+圆角的位图：种子时在并行解码里一次
    /// 渲染好，整排预合成时直接贴进排图。样子不变：正方
    /// 居中裁剪等价 scaledToFill，圆角半径同为边长 15%。
    let roundedImage: UIImage

    init(url: URL, image: PlatformImage) {
        self.url = url
        self.image = image
        self.roundedImage = Self.roundedCardImage(image)
    }

    private static func roundedCardImage(_ image: PlatformImage) -> UIImage {
        guard let cg = image.cgImage else { return image }
        let side = min(cg.width, cg.height)
        let crop = CGRect(x: (cg.width - side) / 2, y: (cg.height - side) / 2,
                          width: side, height: side)
        guard let cropped = cg.cropping(to: crop) else { return image }
        let target = min(side, 400)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = false
        return UIGraphicsImageRenderer(
            size: CGSize(width: target, height: target), format: format
        ).image { _ in
            let rect = CGRect(x: 0, y: 0, width: target, height: target)
            UIBezierPath(roundedRect: rect,
                         cornerRadius: CGFloat(target) * 0.14).addClip()
            UIImage(cgImage: cropped).draw(in: rect)
        }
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

// MARK: - 经典封面墙（以前的斜飘墙，git 历史原样恢复）

/// 倾斜漂移的封面墙：相邻行反向缓慢漂移，
/// 拖动整墙跟随、松手带惯性（衰减 exp(-2.6t)，同参考实现）。
@MainActor
private struct ClassicSplashCoverWall: View {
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
            // metrics/排列步长只跟尺寸和封面数有关，在
            // TimelineView 外算一次；以前每帧重算 metrics、
            // 拼步长缓存的字符串键查字典，纯属白花。
            let m = metrics(for: geo.size)
            let steps = Self.arrangementSteps(count: covers.count,
                                              cardsPerRow: m.cardsPerRow,
                                              rowCount: m.rowCount)
            // 漂移只有 27pt/s，60fps 足够顺；每帧只是更新
            // 每排贴图的平移量，不重绘。拖动时暂停定时刷新：
            // 漂移已冻结，画面只随手指动，触摸事件本身驱动
            // 更新；松手恢复，惯性和漂移靠定时刷新推进。
            TimelineView(.animation(minimumInterval: 1.0 / 60.0,
                                    paused: isDragging)) { timeline in
                wall(size: geo.size, drift: driftDistance(now: timeline.date),
                     now: timeline.date, metrics: m, steps: steps)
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

    // 整排预合成贴图平移，不再每帧整屏重绘：以前单个
    // Canvas 每帧把四十几张封面+描边在整屏图层上重画一遍
    // （旋转采样、约三倍过绘），帧时贴着 16.7ms 上限，
    // 后台稍有动静就掉一帧，视频里漂移全程偶发冻帧就是
    // 没有余量。现在每一排先预合成一张周期宽的位图
    // （封面/圆角/描边/间隙背景全烘进去，只渲一次），
    // 每帧只是把每排的贴图横向平移，系统合成器搬纹理，
    // 主线程和 GPU 都只剩平移。布局数学与旧版完全一致：
    // metrics/排列步长/倾斜/缩放/剔除都没动，封面大小、
    // 间隙、排版、标题按钮位置不变。
    private func wall(size: CGSize, drift: CGFloat, now: Date,
                      metrics m: Metrics, steps: (Int, Int)) -> some View {
        // 漂移距离由 driftDistance 给出（拖动时冻结），
        // 连续累计后按行周期取模，无缝循环。
        let drag = dragOffset(now: now)
        let cycle = m.pitchX * CGFloat(m.cardsPerRow)
        let innerWidth = cycle * 2 + CGFloat(m.overscanCols * 2) * m.pitchX
        let innerHeight = m.pitchY * CGFloat(m.rowCount + m.overscanRows * 2)
        // 屏外剔除同旧版：整排中心超出探出量再加半对角线
        // 就整排在屏幕外，不挂贴图也不预合成；四角覆盖不变。
        let visibleRows = (-m.overscanRows..<(m.rowCount + m.overscanRows))
            .filter { row in
                let y = CGFloat(row + m.overscanRows) * m.pitchY + m.cardSize / 2
                return abs(y - innerHeight / 2) <= m.reachY + m.cardSize * 0.72
            }
        let strips = rowStrips(rows: visibleRows, metrics: m,
                               steps: steps, cycle: cycle)
        return ZStack(alignment: .topLeading) {
            // 墙后纯色背景（间隙和四角露出的都是这个颜色，
            // 与旧版 Canvas 先填的背景一致）。
            Rectangle()
                .fill(colorScheme == .dark ? Color.black : Color.white)
                .frame(width: innerWidth, height: innerHeight)
            ForEach(visibleRows, id: \.self) { row in
                // 本排贴图原点：与旧版 cardX 同式（方向漂移+
                // 拖动+行交错，按周期取模到 (-cycle, 0]），
                // 再加 overscan 列宽。贴图按周期平铺三张，
                // 盖住横向探出范围；平铺相位随取模连续，
                // 接缝处封面序号周期重复，无缝。
                let base = CGFloat(m.overscanCols) * m.pitchX
                    + rowOffset(row: row, metrics: m, drift: drift,
                                drag: drag, cycle: cycle)
                let minX = innerWidth / 2 - m.reachX - m.cardSize
                let firstTile = Int(floor((minX - base) / cycle))
                ForEach(0..<3, id: \.self) { tile in
                    Image(uiImage: strips[row]!)
                        .frame(width: cycle, height: m.pitchY)
                        .offset(x: base + CGFloat(firstTile + tile) * cycle,
                                y: CGFloat(row + m.overscanRows) * m.pitchY)
                }
            }
        }
        .frame(width: innerWidth, height: innerHeight, alignment: .topLeading)
        // 与旧版坐标系等价：内层墙居中，绕中心缩放 scale
        // 再旋转 -0.165 rad（均匀缩放与旋转可交换）。
        .scaleEffect(m.scale)
        .rotationEffect(.radians(-0.165))
        .frame(width: size.width, height: size.height)
        .clipped()
        .onDisappear { Self.stripCache.removeAll() }
    }

    private func rowOffset(row: Int, metrics m: Metrics,
                           drift: CGFloat, drag: CGFloat, cycle: CGFloat) -> CGFloat {
        let direction: CGFloat = row % 2 == 0 ? 1 : -1
        var offset = direction * drift + drag + CGFloat(row) * m.stagger
        offset = offset.truncatingRemainder(dividingBy: cycle)
        if offset > 0 { offset -= cycle }
        return offset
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

    /// 每排预合成一张周期宽的贴图（键为 row），只渲可见排、
    /// 只渲一次并缓存；开屏退出时清掉，不常驻内存。
    /// 贴图内坐标与旧版逐卡绘制一致：卡片矩形
    /// (col*pitchX, 0, cardSize, cardSize)，间隙在右/下，
    /// 描边内侧 0.5pt；无封面时彩色渐变+音符占位。
    private static var stripCache: [String: [Int: UIImage]] = [:]
    private func rowStrips(rows: [Int], metrics m: Metrics, steps: (Int, Int),
                           cycle: CGFloat) -> [Int: UIImage] {
        let key = "\(covers.count)-\(covers.first?.url.absoluteString ?? "empty")"
            + "-\(m.pitchX)-\(m.cardsPerRow)-\(m.rowCount)-\(m.overscanRows)"
            + "-\(colorScheme == .dark ? "dark" : "light")"
        var strips = Self.stripCache[key] ?? [:]
        let missing = rows.filter { strips[$0] == nil }
        if !missing.isEmpty {
            // 首帧并行渲染各排（与种子解码同理），不让整排
            // 预合成串行堵住第一帧。
            final class StripBox {
                var images: [Int: UIImage] = [:]
                let lock = NSLock()
            }
            let box = StripBox()
            DispatchQueue.concurrentPerform(iterations: missing.count) { index in
                let row = missing[index]
                let image = Self.renderRowStrip(
                    row: row, covers: covers, colorScheme: colorScheme,
                    metrics: m, steps: steps, cycle: cycle)
                box.lock.lock()
                box.images[row] = image
                box.lock.unlock()
            }
            strips.merge(box.images) { _, new in new }
            Self.stripCache[key] = strips
        }
        return strips
    }

    private nonisolated static func renderRowStrip(
        row: Int, covers: [SplashReadyCover], colorScheme: ColorScheme,
        metrics m: Metrics, steps: (Int, Int), cycle: CGFloat) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = UIScreen.main.scale
        format.opaque = true
        return UIGraphicsImageRenderer(
            size: CGSize(width: cycle, height: m.pitchY), format: format
        ).image { renderer in
            let context = renderer.cgContext
            // 间隙背景与墙后纯色一致，贴图不透明，合成时
            // 不走 alpha 混合。
            context.setFillColor(colorScheme == .dark
                ? UIColor.black.cgColor : UIColor.white.cgColor)
            context.fill(CGRect(x: 0, y: 0, width: cycle, height: m.pitchY))
            let radius = max(10, m.cardSize * 0.15)
            for col in 0..<m.cardsPerRow {
                // overscan 行的 row 可为负，序号取模归一到正数，
                // 与旧版逐卡公式一致。
                let rawIndex = col * steps.0 + row * steps.1
                let index = covers.isEmpty ? 0
                    : ((rawIndex % covers.count) + covers.count) % covers.count
                let rect = CGRect(x: CGFloat(col) * m.pitchX, y: 0,
                                  width: m.cardSize, height: m.cardSize)
                if covers.isEmpty {
                    // 一张就绪封面都没有（首次安装/缓存被清）：
                    // 彩色渐变占位，第一帧就显示，绝不白屏。
                    let colors = placeholderColors[
                        index % placeholderColors.count]
                    context.saveGState()
                    UIBezierPath(roundedRect: rect, cornerRadius: radius).addClip()
                    if let gradient = CGGradient(
                        colorsSpace: CGColorSpaceCreateDeviceRGB(),
                        colors: colors.map(\.cgColor) as CFArray,
                        locations: [0, 1]) {
                        context.drawLinearGradient(
                            gradient, start: rect.origin,
                            end: CGPoint(x: rect.maxX, y: rect.maxY), options: [])
                    }
                    if let note = UIImage(
                        systemName: "music.note",
                        withConfiguration: UIImage.SymbolConfiguration(
                            font: .systemFont(ofSize: 32, weight: .semibold)))?
                        .withTintColor(.white.withAlphaComponent(0.85),
                                       renderingMode: .alwaysOriginal) {
                        let noteHeight = m.cardSize * 0.32
                        note.draw(in: CGRect(
                            x: rect.midX - noteHeight * 0.4,
                            y: rect.midY - noteHeight / 2,
                            width: noteHeight * 0.8, height: noteHeight))
                    }
                    context.restoreGState()
                } else {
                    // 种子时已裁成正方形圆角位图，整张贴进卡片
                    // 矩形；漂移进屏幕的格子不会先白着再出图。
                    covers[index].roundedImage.draw(in: rect)
                }
                // 描边与旧版 strokeBorder 一致（内侧 0.5pt）。
                let strokePath = UIBezierPath(
                    roundedRect: rect.insetBy(dx: 0.25, dy: 0.25),
                    cornerRadius: radius)
                UIColor.white.withAlphaComponent(
                    colorScheme == .dark ? 0.12 : 0.18).setStroke()
                strokePath.lineWidth = 0.5
                strokePath.stroke()
            }
        }
    }

    private nonisolated static let placeholderColors: [[UIColor]] = [
        [.systemIndigo, .systemPurple], [.systemPink, .systemOrange],
        [.systemTeal, .systemBlue], [.systemGreen, .systemMint],
        [.systemOrange, .systemRed], [.systemBlue, .systemCyan],
        [.systemPurple, .systemPink], [.systemBrown, .systemOrange],
    ]
}

// MARK: - 液态玻璃按钮（GlassButton）

/// 开屏「音乐」按钮，照 bilalgursen/liquid-glass 的 GlassButton
/// （glass-button.tsx / glass-layer.tsx / engine.ts，MIT）移植：
/// clear 液态玻璃盖在封面墙上折弯身后封面；按下撑大到 1.08
/// （PRESS_SCALE），弹簧 ω16/ζ0.6（SPRINGS.press，换算 response
/// 2π/16≈0.39）；按住拖动走 PULL：手指探出按钮边缘的部分经
/// 橡皮筋（resistance 0.55、上限 reach 3+0.04×长边、封顶 10）
/// 拉着按钮跟随，沿拉力方向拉伸（stretch 0.5、封顶 0.12）、
/// 横向按平方根变薄；松手弹簧 ω2π/0.5、ζ0.58 果冻弹回
/// （PULL.release/releaseBounce）并进主页。网页版折射由
/// WebGL 画，原生用系统 clear interactive 玻璃，折弯强度
/// 由系统决定。触感恒震，不跟触感开关。详见
/// ThirdPartyNotices/LiquidGlassButton.md。
private struct SplashGlassButton: View {
    let title: String
    let colorScheme: ColorScheme
    var action: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var pressed = false
    @State private var pull = CGSize.zero
    @State private var fired = false

    /// 按钮静止尺寸（与旧霓虹按钮一致）。
    private static let size = CGSize(width: 96, height: 44)

    private var foreground: Color {
        colorScheme == .dark ? .white : Color(red: 0.08, green: 0.09, blue: 0.10)
    }

    /// PULL 拉伸：沿轴 stretch×|pull|/边长，封顶 0.12，
    /// 横向除以另一轴拉伸的平方根变薄（engine stepPull 同式）。
    private var stretch: CGSize {
        guard !reduceMotion else { return CGSize(width: 1, height: 1) }
        let kx = min(0.12, 0.5 * abs(pull.width) / Self.size.width)
        let ky = min(0.12, 0.5 * abs(pull.height) / Self.size.height)
        return CGSize(width: (1 + kx) / sqrt(1 + ky),
                      height: (1 + ky) / sqrt(1 + kx))
    }

    /// 橡皮筋：sign×limit×(1−1/(|offset|×0.55/limit+1))。
    private func rubberBand(_ offset: CGFloat, limit: CGFloat) -> CGFloat {
        guard limit > 0 else { return 0 }
        let sign: CGFloat = offset < 0 ? -1 : 1
        return sign * limit * (1 - 1 / (abs(offset) * 0.55 / limit + 1))
    }

    /// PULL 跟随量：按钮长边 96>72 属大玻璃，手指探出边缘
    /// 的部分才拉得动，上限 min(10, 3+0.04×96)=6.84。
    private func pullOffset(_ translation: CGSize) -> CGSize {
        let limit = min(10, 3 + 0.04 * Self.size.width)
        let pastX = max(0, abs(translation.width) - Self.size.width / 2)
            * (translation.width < 0 ? -1 : 1)
        let pastY = max(0, abs(translation.height) - Self.size.height / 2)
            * (translation.height < 0 ? -1 : 1)
        return CGSize(width: rubberBand(pastX, limit: limit),
                      height: rubberBand(pastY, limit: limit))
    }

    var body: some View {
        Text(title)
            .font(.system(size: 16, weight: .semibold))
            .foregroundStyle(foreground)
            .shadow(color: (colorScheme == .dark ? Color.black : .white).opacity(0.45),
                    radius: 6)
            .frame(width: Self.size.width, height: Self.size.height)
            .compatGlass(interactive: true, clear: true, in: Capsule())
            .contentShape(Capsule())
            .scaleEffect(x: (pressed && !reduceMotion ? 1.08 : 1) * stretch.width,
                         y: (pressed && !reduceMotion ? 1.08 : 1) * stretch.height)
            .offset(pull)
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        if !pressed {
                            withAnimation(.spring(response: 0.39, dampingFraction: 0.6)) {
                                pressed = true
                            }
                        }
                        if !reduceMotion {
                            // 跟随弹簧无回弹（PULL.follow 0.18+5e-4×长边）。
                            withAnimation(.spring(response: 0.23, dampingFraction: 1)) {
                                pull = pullOffset(value.translation)
                            }
                        }
                    }
                    .onEnded { _ in
                        // 松手果冻弹回（release 0.5s、bounce 0.42）
                        // 并进主页；只触发一次，连点不排队。
                        withAnimation(.spring(response: 0.5, dampingFraction: 0.58)) {
                            pressed = false
                            pull = .zero
                        }
                        guard !fired else { return }
                        fired = true
                        IMusicHaptics.alwaysImpact()
                        action()
                    }
            )
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(title)
            .accessibilityAddTraits(.isButton)
            .accessibilityAction {
                guard !fired else { return }
                fired = true
                IMusicHaptics.alwaysImpact()
                action()
            }
    }
}
#endif
