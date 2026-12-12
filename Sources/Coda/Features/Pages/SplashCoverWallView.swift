// SPDX-License-Identifier: GPL-3.0-only
// 开屏封面墙：倾斜漂移的封面墙 + 扫光，图标/标题/胶囊按钮在上。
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
import SwiftUI

/// 冷启动开屏页。每次冷启动显示（由 IOSMainWindow 的 @State 控制，
/// 从后台切回不重播）；不自动跳转、不任意点跳转，只有按钮能走：
/// 未登录「登陆」进账号登录页，已登录「音乐」进主页。
struct SplashCoverWallView: View {
    @EnvironmentObject private var account: AccountStore
    @ObservedObject private var manager = MusicAccountManager.shared
    @Environment(\.colorScheme) private var colorScheme

    /// 点「音乐」后由根视图淡出开屏页。
    var onEnter: () -> Void

    @State private var coverURLs: [URL] = []
    @State private var showLoginList = false
    @State private var loginProvider: MusicProvider?
    @State private var appeared = false

    /// 冷启动第一帧 profile 还没加载（bootstrap 异步），isLoggedIn 会误判；
    /// 用同步可读的 cookie / 已保存账号判断，和 FirstLaunchOnboarding 一致。
    private var isLoggedIn: Bool {
        account.hasAuthCookie || !manager.accounts.isEmpty
    }

    private var background: Color { colorScheme == .dark ? .black : .white }
    private var foreground: Color { colorScheme == .dark ? .white : Color(red: 0.08, green: 0.09, blue: 0.10) }

    var body: some View {
        ZStack {
            background.ignoresSafeArea()
            SplashCoverWall(coverURLs: coverURLs, colorScheme: colorScheme)
                .ignoresSafeArea()
            // 中心柔光垫底，保证图标/标题/按钮在封面上可读。
            RadialGradient(colors: [background.opacity(0.88), background.opacity(0)],
                           center: .center, startRadius: 40, endRadius: 340)
                .ignoresSafeArea()
                .allowsHitTesting(false)
            VStack(spacing: 0) {
                Image("HeartbeatLogo")
                    .resizable()
                    .scaledToFit()
                    .frame(width: 88, height: 88)
                    .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 20, style: .continuous)
                            .strokeBorder(foreground.opacity(0.12), lineWidth: 0.5)
                    )
                    .shadow(color: .black.opacity(colorScheme == .dark ? 0.4 : 0.15), radius: 10, y: 4)
                    .accessibilityHidden(true)
                Text("Heartbeat")
                    .font(.system(size: 42, weight: .bold))
                    .foregroundStyle(foreground)
                    .padding(.top, 18)
                SplashNeonButton(title: isLoggedIn ? "音乐" : "登陆", colorScheme: colorScheme) {
                    if isLoggedIn { onEnter() } else { showLoginList = true }
                }
                .padding(.top, 22)
            }
            .opacity(appeared ? 1 : 0)
            .offset(y: appeared ? 0 : 14)
        }
        .onAppear {
            withAnimation(.spring(response: 0.8, dampingFraction: 0.85)) { appeared = true }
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

    /// 先用上次缓存的封面 URL 立刻显示，再异步刷新并回写缓存；
    /// 拉不到就保持缓存/占位，绝不白屏卡住。
    private func loadCovers() async {
        let key = isLoggedIn ? SplashCoverCache.recentKey : SplashCoverCache.hotKey
        let cached = SplashCoverCache.urls(forKey: key)
        if !cached.isEmpty { coverURLs = cached }

        let fetched: [URL]
        if isLoggedIn {
            fetched = await Self.recentCoverURLs()
        } else {
            fetched = await Self.hotCoverURLs()
        }
        guard !Task.isCancelled, !fetched.isEmpty else { return }
        coverURLs = fetched
        SplashCoverCache.store(fetched, forKey: key)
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

    /// 未登录：热门/推荐歌单封面（无需登录）；拉不到退到排行榜封面。
    private static func hotCoverURLs() async -> [URL] {
        if let playlists = try? await NeteaseAPI.personalizedPlaylists(limit: 30) {
            let urls = playlists.compactMap { $0.coverURL?.resizedImageURL(400) }
            if !urls.isEmpty { return urls }
        }
        if let toplists = try? await NeteaseAPI.toplists() {
            return toplists.compactMap { $0.coverImgUrl?.resizedImageURL(400) }
        }
        return []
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
        UserDefaults.standard.set(urls.prefix(60).map(\.absoluteString), forKey: key)
    }
}

// MARK: - 封面墙

/// 倾斜漂移的封面墙：相邻行反向缓慢漂移，扫光每 5.5s 扫过，
/// 拖动整墙跟随、松手带惯性（衰减 exp(-2.6t)，同参考实现）。
private struct SplashCoverWall: View {
    let coverURLs: [URL]
    let colorScheme: ColorScheme

    // 参考实现参数：pitchX 150、行交错 57、倾斜 -0.165 rad、
    // 漂移 600pt/22s、扫光周期 5.5s。封面是方图，pitchY 相应收紧。
    private let pitchX: CGFloat = 150
    private let pitchY: CGFloat = 172
    private let cardSize: CGFloat = 138
    private let rowCount = 6
    private let cardsPerRow = 8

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
        let drift = CGFloat(t.truncatingRemainder(dividingBy: 22) / 22) * 600
        let drag = dragOffset(now: now)
        let cycle = pitchX * CGFloat(cardsPerRow)
        ZStack {
            VStack(spacing: pitchY - cardSize) {
                ForEach(0..<rowCount, id: \.self) { row in
                    rowView(row: row, drift: drift, drag: drag, cycle: cycle)
                }
            }
            .rotationEffect(.radians(-0.165))
            .scaleEffect(1.3)
            sweep(size: size, time: t)
        }
        .frame(width: size.width, height: size.height)
        .mask(
            LinearGradient(colors: [.clear, .black, .black, .clear],
                           startPoint: .top, endPoint: .bottom)
        )
    }

    private func rowView(row: Int, drift: CGFloat, drag: CGFloat, cycle: CGFloat) -> some View {
        let direction: CGFloat = row % 2 == 0 ? 1 : -1
        var offset = direction * drift + drag + CGFloat(row) * 57
        offset = offset.truncatingRemainder(dividingBy: cycle)
        if offset > 0 { offset -= cycle }
        return HStack(spacing: pitchX - cardSize) {
            ForEach(0..<(cardsPerRow * 2), id: \.self) { col in
                coverCard(index: row * cardsPerRow + (col % cardsPerRow))
            }
        }
        .offset(x: offset)
        .frame(height: cardSize)
    }

    @ViewBuilder
    private func coverCard(index: Int) -> some View {
        let url = coverURLs.isEmpty ? nil : coverURLs[index % coverURLs.count]
        CachedAsyncImage(url: url, animated: false) {
            // 内置兜底：渐变 + 音符，封面没拉到时也不白屏。
            ZStack {
                LinearGradient(colors: Self.placeholderColors[index % Self.placeholderColors.count],
                               startPoint: .topLeading, endPoint: .bottomTrailing)
                Image(systemName: "music.note")
                    .font(.system(size: 40, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.85))
            }
        }
        .frame(width: cardSize, height: cardSize)
        .clipShape(RoundedRectangle(cornerRadius: 21, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 21, style: .continuous)
                .strokeBorder(.white.opacity(colorScheme == .dark ? 0.14 : 0.35), lineWidth: 0.5)
        )
        .shadow(color: .black.opacity(colorScheme == .dark ? 0.45 : 0.18), radius: 12, y: 6)
    }

    /// 扫光：5.5s 一周期，斜向光带扫过整墙（参考实现的 sweep）。
    private func sweep(size: CGSize, time t: TimeInterval) -> some View {
        let phase = (t / 5.5).truncatingRemainder(dividingBy: 1)
        let span = size.width + size.height
        let x = -span * 0.6 + CGFloat(phase) * span * 1.2
        return Rectangle()
            .fill(LinearGradient(colors: [.clear, .white.opacity(colorScheme == .dark ? 0.16 : 0.35), .clear],
                                 startPoint: .leading, endPoint: .trailing))
            .frame(width: 180, height: size.height * 1.6)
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
            Button(action: action) {
                Text(title)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(foreground)
                    .padding(.horizontal, 34)
                    .padding(.vertical, 13)
                    .background(
                        Capsule().fill((colorScheme == .dark ? Color.white : Color.black).opacity(0.06))
                    )
                    .overlay(
                        Capsule().strokeBorder(glow.opacity(0.35 + 0.45 * breathe), lineWidth: 1.2)
                    )
                    .shadow(color: glow.opacity(0.18 + 0.30 * breathe),
                            radius: CGFloat(6 + 12 * breathe), y: 0)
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
