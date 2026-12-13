#if os(iOS)
import SwiftUI
import UIKit

/// Liquid-glass bottom chrome for portrait iPhone, modelled on
/// rit3zh/expandable-bottom-tabs (MIT): tapping the account avatar splits
/// the tab bar into two round buttons （均衡器 / 添加账户） plus a wide
/// account capsule, with an account menu springing open above it.
/// One progress value drives every frame, opacity, scale and the mid-morph
/// blur, and the avatar is a single element throughout — no duplicate
/// avatars or label ghosting mid-morph. No goo bubble, per the approved
/// demo. Glass is the app's existing `FloatingGlassSurface` recipe
/// (native `glassEffect` on iOS 26, the legacy material below it), the
/// same surface the old tab bar used; the menu card uses it too.
///
/// Scrolling down shrinks the bar to the selected tab's round button and
/// stretches the mini player into the row (the old iOS 26 system
/// tab-bar-minimize behaviour, reimplemented here since the bar is now
/// custom on every version); scrolling up restores it. The menu being
/// open suppresses shrinking.
struct ExpandableBottomChrome: View {
    @Binding var selection: IOSTab
    var onReselect: (IOSTab) -> Void = { _ in }
    /// Landscape owns the bottom of the screen with its own row; the shell
    /// hides this chrome there and the split never happens.
    var isLandscape: Bool
    let transitionNamespace: Namespace.ID

    @EnvironmentObject private var account: AccountStore
    @EnvironmentObject private var player: PlayerService
    @Environment(\.openDestination) private var openDestination
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ObservedObject private var manager = MusicAccountManager.shared

    /// 0 = full tab bar, 1 = split into circles + account capsule.
    @State private var expansion: CGFloat = 0
    /// 0 = menu closed, 1 = menu open.
    @State private var menuProgress: CGFloat = 0
    /// 0 = full bar, 1 = scroll-shrunk (round tab button + wide player).
    @State private var minimize: CGFloat = 0
    @State private var isExpanded = false
    @State private var showSettings = false
    @State private var showEqualizer = false
    @State private var showAddAccount = false
    @State private var addingProvider: MusicProvider?

    // Source geometry (expandable-bottom-tabs constants).
    private let barHeight: CGFloat = 62
    private let barGap: CGFloat = 10
    private let horizontalInset: CGFloat = 16
    private let avatarSize: CGFloat = 46
    private let miniHeight: CGFloat = 52
    private let chromeGap: CGFloat = 8
    private let bottomMargin: CGFloat = 6

    // Source springs, converted to SwiftUI response/dampingFraction:
    // bar damping 20 / mass 0.9 / stiffness 260,
    // menu open 15 / 0.6 / 140, menu close 22 / 0.6 / 150.
    private var barSpring: Animation {
        reduceMotion ? .easeOut(duration: 0.15)
                     : .spring(response: 0.37, dampingFraction: 0.65)
    }
    private var menuOpenSpring: Animation {
        reduceMotion ? .easeOut(duration: 0.15)
                     : .spring(response: 0.41, dampingFraction: 0.82)
    }
    private var menuCloseSpring: Animation {
        reduceMotion ? .easeOut(duration: 0.12)
                     : .spring(response: 0.40, dampingFraction: 1.0)
    }

    var body: some View {
        GeometryReader { geo in
            let width = max(geo.size.width - horizontalInset * 2, 1)
            ZStack {
                if isExpanded {
                    // Tap anywhere outside the chrome to fold back.
                    Color.black.opacity(0.001)
                        .contentShape(Rectangle())
                        .onTapGesture { collapse() }
                }
                menu(width: width)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                    .padding(.trailing, horizontalInset)
                    .padding(.bottom, bottomMargin + barHeight + chromeGap + miniHeight + 10)
                miniPlayer(width: width, in: geo.size)
                bar(width: width, in: geo.size)
            }
        }
        .background {
            ScrollShrinkObserver(enabled: !isExpanded && !isLandscape && !player.showNowPlaying) { shrink in
                setMinimized(shrink)
            }
            .frame(width: 0, height: 0)
        }
        .onChange(of: isLandscape) { landscape in
            if landscape {
                isExpanded = false
                expansion = 0
                menuProgress = 0
                minimize = 0
            }
        }
        .sheet(isPresented: $showSettings) {
            NavigationStack {
                SettingsView()
                    .navigationTitle("设置")
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("完成") {
                                ButtonHaptics.tap()
                                showSettings = false
                            }
                        }
                    }
            }
            .environment(\.openDestination, { destination in
                showSettings = false
                openDestination(destination)
            })
        }
        .sheet(isPresented: $showEqualizer) {
            NavigationStack {
                EqualizerSettingsView()
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("完成") {
                                ButtonHaptics.tap()
                                showEqualizer = false
                            }
                        }
                    }
            }
        }
        .confirmationDialog("添加账户", isPresented: $showAddAccount, titleVisibility: .visible) {
            ForEach(MusicProvider.allCases) { provider in
                Button(provider.name) {
                    ButtonHaptics.tap()
                    addingProvider = provider
                }
            }
            Button("取消", role: .cancel) { ButtonHaptics.tap() }
        }
        .sheet(item: $addingProvider) { provider in
            LoginSheet(addingProvider: provider)
        }
    }

    // MARK: - Geometry helpers

    private func lerp(_ a: CGFloat, _ b: CGFloat, _ t: CGFloat) -> CGFloat {
        a + (b - a) * t
    }

    /// Smoothstep of `t` between `from` and `to`, clamped to 0...1.
    private func fade(_ t: CGFloat, _ from: CGFloat, _ to: CGFloat) -> CGFloat {
        let x = min(max((t - from) / max(to - from, 0.0001), 0), 1)
        return x * x * (3 - 2 * x)
    }

    /// Mid-morph blur, peaking halfway (source BAR_MORPH_BLUR_RADIUS 18).
    private var morphBlur: CGFloat {
        18 * 4 * expansion * (1 - expansion)
    }

    private func barCenterY(in size: CGSize) -> CGFloat {
        size.height - bottomMargin - barHeight / 2
    }

    // MARK: - Mini player

    private func miniPlayer(width: CGFloat, in size: CGSize) -> some View {
        let m = minimize
        let miniWidth = lerp(width, width - barHeight - barGap, m)
        let centerX = horizontalInset + lerp(0, barHeight + barGap, m) + miniWidth / 2
        let centerY = lerp(barCenterY(in: size) - barHeight / 2 - chromeGap - miniHeight / 2,
                           barCenterY(in: size), m)
        return IOSMiniPlayerBar(presentation: .legacyOverlay)
            .frame(width: miniWidth, height: lerp(miniHeight, barHeight, m))
            .nowPlayingTransitionSource(in: transitionNamespace)
            .position(x: centerX, y: centerY)
    }

    // MARK: - Bar

    private func bar(width: CGFloat, in size: CGSize) -> some View {
        let p = expansion
        let m = minimize
        let centerY = barCenterY(in: size)
        let profileX = horizontalInset + lerp(width - barHeight, (barHeight + barGap) * 2, p)
        let profileWidth = lerp(barHeight, width - (barHeight + barGap) * 2, p)
        return ZStack {
            // Whole-bar glass: one seamless capsule at rest (and the
            // scroll-shrunk circle). It crossfades with the split pieces
            // under the mid-morph blur, so no seam ever shows.
            glassPiece(Capsule())
                .frame(width: lerp(width, barHeight, m), height: barHeight)
                .position(x: horizontalInset + lerp(width, barHeight, m) / 2, y: centerY)
                .opacity(1 - fade(p, 0.05, 0.45))
            // Split pieces: two circles + the account capsule.
            glassPiece(Circle())
                .frame(width: barHeight, height: barHeight)
                .position(x: horizontalInset + barHeight / 2, y: centerY)
                .opacity(fade(p, 0.05, 0.45))
            glassPiece(Circle())
                .frame(width: barHeight, height: barHeight)
                .position(x: horizontalInset + barHeight + barGap + barHeight / 2, y: centerY)
                .opacity(fade(p, 0.05, 0.45))
            glassPiece(Capsule())
                .frame(width: profileWidth, height: barHeight)
                .position(x: profileX + profileWidth / 2, y: centerY)
                .opacity(fade(p, 0.05, 0.45))

            selectionPill(width: width, centerY: centerY)
            tabs(width: width, centerY: centerY)
            circleButtons(centerY: centerY)
            profileSegment(x: profileX, width: profileWidth, centerY: centerY)
        }
        .blur(radius: morphBlur * 0.35)
    }

    private func glassPiece<S: Shape>(_ shape: S) -> some View {
        Color.clear
            .modifier(FloatingGlassSurface(shape: shape))
            .allowsHitTesting(false)
    }

    private func tabCellWidth(width: CGFloat) -> CGFloat {
        (width - barHeight) / 3
    }

    private func tabCenterX(index: Int, width: CGFloat) -> CGFloat {
        let cell = tabCellWidth(width: width)
        let rest = horizontalInset + cell * (CGFloat(index) + 0.5)
        let item = IOSTab.barItems[index]
        // Shrunk: the selected tab slides into the round button; the
        // others fade out where they are.
        return item.tab == selection
            ? lerp(rest, horizontalInset + barHeight / 2, minimize)
            : rest
    }

    private func selectionPill(width: CGFloat, centerY: CGFloat) -> some View {
        let index = IOSTab.barItems.firstIndex { $0.tab == selection } ?? 0
        return Capsule(style: .continuous)
            .fill(colorScheme == .dark ? Color.white.opacity(0.10) : Color.black.opacity(0.075))
            .frame(width: lerp(tabCellWidth(width: width) - 8, barHeight - 8, minimize),
                   height: barHeight - 8)
            .position(x: tabCenterX(index: index, width: width), y: centerY)
            .opacity(1 - fade(expansion, 0, 0.35))
            .allowsHitTesting(false)
    }

    private func tabs(width: CGFloat, centerY: CGFloat) -> some View {
        ForEach(Array(IOSTab.barItems.enumerated()), id: \.element.id) { index, item in
            let isSelected = selection == item.tab
            let stripOut = fade(expansion, 0, 0.35)
            Button {
                ButtonHaptics.tap()
                if minimize > 0.5 {
                    setMinimized(false)
                } else if selection == item.tab {
                    onReselect(item.tab)
                } else {
                    withAnimation(barSpring) { selection = item.tab }
                }
            } label: {
                // The label's layout height collapses with `minimize`,
                // not just its opacity — otherwise the invisible label
                // keeps pushing the icon above the shrunk circle's centre.
                VStack(spacing: 3 * (1 - minimize)) {
                    if item.tab == .library {
                        LibraryTabIcon()
                    } else {
                        Image(systemName: item.icon)
                            .font(.system(size: 20, weight: .semibold))
                            .symbolVariant(.fill)
                    }
                    Text(item.title)
                        .font(.system(size: 11, weight: .semibold))
                        .frame(height: 13 * (1 - minimize))
                        .clipped()
                        .opacity((1 - minimize) * (1 - stripOut))
                }
                .foregroundStyle(isSelected
                                 ? AnyShapeStyle(Theme.accent)
                                 : AnyShapeStyle(Color.primary.opacity(0.8)))
                .frame(width: tabCellWidth(width: width), height: barHeight)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(isSelected ? .isSelected : [])
            .scaleEffect(lerp(1, 0.55, stripOut))
            .opacity((1 - stripOut) * (isSelected ? 1 : 1 - minimize))
            .position(x: tabCenterX(index: index, width: width), y: centerY)
            .allowsHitTesting(expansion < 0.5 && (minimize < 0.5 || isSelected))
        }
    }

    private func circleButtons(centerY: CGFloat) -> some View {
        let shown = fade(expansion, 0.4, 0.7)
        return Group {
            circleButton(icon: "slider.vertical.3", label: "均衡器",
                         centerX: horizontalInset + barHeight / 2, centerY: centerY,
                         shown: shown) {
                collapse()
                showEqualizer = true
            }
            circleButton(icon: "person.badge.plus", label: "添加账户",
                         centerX: horizontalInset + barHeight + barGap + barHeight / 2,
                         centerY: centerY, shown: shown) {
                collapse()
                showAddAccount = true
            }
        }
    }

    private func circleButton(icon: String, label: String, centerX: CGFloat,
                              centerY: CGFloat, shown: CGFloat,
                              action: @escaping () -> Void) -> some View {
        Button {
            ButtonHaptics.tap()
            action()
        } label: {
            Image(systemName: icon)
                .font(.system(size: 22, weight: .semibold))
                .foregroundStyle(Theme.accent)
                .frame(width: barHeight, height: barHeight)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .scaleEffect(lerp(0.5, 1, shown))
        .opacity(shown)
        .position(x: centerX, y: centerY)
        .allowsHitTesting(expansion > 0.5)
    }

    /// The account segment: one element whose frame widens from the avatar
    /// slot to the capsule; the avatar itself never duplicates.
    private func profileSegment(x: CGFloat, width: CGFloat, centerY: CGFloat) -> some View {
        let p = expansion
        let textShown = fade(p, 0.65, 0.9)
        return Button {
            ButtonHaptics.tap()
            if isExpanded { collapse() } else { expand() }
        } label: {
            ZStack(alignment: .leading) {
                avatarView(url: currentDisplay.avatarURL, name: currentDisplay.name,
                           size: avatarSize, guest: currentDisplay.isGuest)
                    .position(x: lerp(barHeight / 2, 8 + avatarSize / 2, p), y: barHeight / 2)
                VStack(alignment: .leading, spacing: 1) {
                    Text(currentDisplay.name)
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Text(currentDisplay.subtitle)
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                .offset(x: 8 + avatarSize + 10)
                .opacity(textShown)
            }
            .frame(width: width, height: barHeight)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(isExpanded ? "收起账户菜单" : "账户菜单")
        .opacity(1 - minimize)
        .position(x: x + width / 2, y: centerY)
        .allowsHitTesting(minimize < 0.5)
    }

    private func avatarView(url: URL?, name: String, size: CGFloat, guest: Bool) -> some View {
        CachedAsyncImage(url: url) {
            ZStack {
                Circle().fill(guest ? AnyShapeStyle(Color.secondary.opacity(0.35))
                                    : AnyShapeStyle(Theme.accentGradient))
                if guest {
                    Image(systemName: "person.fill")
                        .font(.system(size: size * 0.45, weight: .semibold))
                        .foregroundStyle(.white)
                } else {
                    Text(String(name.prefix(1)))
                        .font(.system(size: size * 0.42, weight: .semibold))
                        .foregroundStyle(.white)
                }
            }
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
    }

    // MARK: - Menu

    private func menu(width: CGFloat) -> some View {
        let menuWidth = min(320, width * 0.82)
        return VStack(alignment: .leading, spacing: 0) {
            if manager.accounts.isEmpty {
                Text("暂无已登录账户")
                    .font(.system(size: 15))
                    .foregroundStyle(.secondary)
                    .frame(height: 48)
                    .padding(.horizontal, 16)
            } else {
                ForEach(manager.accounts) { item in
                    accountRow(item)
                }
            }
            Divider()
                .padding(.horizontal, 16)
                .padding(.vertical, 4)
            actionRow(title: "设置", icon: "gearshape") {
                collapse()
                showSettings = true
            }
            actionRow(title: "识曲", icon: "waveform") {
                openNetEaseDestination(.songRecognition)
            }
            actionRow(title: "一起听", icon: "person.2") {
                openNetEaseDestination(.listenTogether)
            }
        }
        .padding(.vertical, 6)
        .frame(width: menuWidth)
        .modifier(FloatingGlassSurface(shape: RoundedRectangle(cornerRadius: 26, style: .continuous)))
        .scaleEffect(lerp(0.9, 1, menuProgress), anchor: .bottomTrailing)
        .offset(y: (1 - menuProgress) * 12)
        .opacity(menuProgress)
        .allowsHitTesting(menuProgress > 0.5)
        .accessibilityHidden(menuProgress < 0.5)
    }

    private func accountRow(_ item: MusicAccount) -> some View {
        let isCurrent = manager.currentID == item.id
        return Button {
            ButtonHaptics.tap()
            selectAccount(item)
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "checkmark")
                    .font(.system(size: 13, weight: .bold))
                    .frame(width: 18)
                    .opacity(isCurrent ? 1 : 0)
                avatarView(url: item.avatarURL.flatMap(URL.init(string:)),
                           name: item.nickname, size: 34, guest: false)
                VStack(alignment: .leading, spacing: 1) {
                    Text(item.nickname)
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Text("\(item.provider.name) · \(manager.membershipTitle(for: item))")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 16)
            .frame(height: 56)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isCurrent ? .isSelected : [])
    }

    private func actionRow(title: String, icon: String, action: @escaping () -> Void) -> some View {
        Button {
            ButtonHaptics.tap()
            action()
        } label: {
            HStack(spacing: 12) {
                Color.clear.frame(width: 18, height: 1)
                Image(systemName: icon)
                    .font(.system(size: 19, weight: .semibold))
                    .foregroundStyle(Theme.accent)
                .frame(width: 34)
                Text(title)
                    .font(.system(size: 16))
                    .foregroundStyle(.primary)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 16)
            .frame(height: 48)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: - Account display

    private struct DisplayAccount {
        var name: String
        var subtitle: String
        var avatarURL: URL?
        var isGuest: Bool
    }

    /// The capsule shows the active account; signed out it shows a guest
    /// placeholder （未登录 + current platform) and the menu still lists
    /// every saved (signed-in) account for switching.
    private var currentDisplay: DisplayAccount {
        if let currentID = manager.currentID,
           let item = manager.accounts.first(where: { $0.id == currentID }) {
            return DisplayAccount(
                name: item.nickname,
                subtitle: "\(item.provider.name) · \(manager.membershipTitle(for: item))",
                avatarURL: item.avatarURL.flatMap(URL.init(string:)),
                isGuest: false)
        }
        if account.isLoggedIn, let profile = account.profile {
            return DisplayAccount(
                name: profile.nickname,
                subtitle: account.provider.name,
                avatarURL: profile.avatarUrl.flatMap(URL.init(string:)),
                isGuest: false)
        }
        return DisplayAccount(name: "未登录", subtitle: account.provider.name,
                              avatarURL: nil, isGuest: true)
    }

    private func selectAccount(_ item: MusicAccount) {
        // Menu folds, the capsule stays split and follows the new account.
        withAnimation(menuCloseSpring) { menuProgress = 0 }
        guard item.id != manager.currentID else { return }
        Task {
            do {
                try await manager.select(item)
            } catch {
                ToastCenter.shared.show(error.localizedDescription)
            }
        }
    }

    private func openNetEaseDestination(_ destination: Destination) {
        collapse()
        guard account.provider == .netease else {
            ToastCenter.shared.show(String(localized: "当前平台不支持此功能"))
            return
        }
        openDestination(destination)
    }

    // MARK: - State changes

    private func expand() {
        isExpanded = true
        withAnimation(barSpring) {
            expansion = 1
            minimize = 0
        }
        withAnimation(menuOpenSpring.delay(reduceMotion ? 0 : 0.08)) {
            menuProgress = 1
        }
    }

    private func collapse() {
        isExpanded = false
        withAnimation(menuCloseSpring) { menuProgress = 0 }
        withAnimation(barSpring) { expansion = 0 }
    }

    private func setMinimized(_ shrink: Bool) {
        guard !isExpanded, !isLandscape else { return }
        let target: CGFloat = shrink ? 1 : 0
        guard minimize != target else { return }
        withAnimation(barSpring) { minimize = target }
    }
}

/// 资料库 tab icon, drawn to match Apple Music's note-in-a-stacked-square
/// (the closest SF Symbol needs a newer OS than the iOS 16 target):
/// a rounded square holding a music note, with stack lines on its right.
private struct LibraryTabIcon: View {
    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 5, style: .continuous)
                .stroke(lineWidth: 1.8)
                .frame(width: 19, height: 19)
                .offset(x: -2)
            Image(systemName: "music.note")
                .font(.system(size: 11, weight: .bold))
                .offset(x: -2.5)
            VStack(spacing: 3.5) {
                Capsule().frame(width: 3.5, height: 1.8)
                Capsule().frame(width: 3.5, height: 1.8)
                Capsule().frame(width: 3.5, height: 1.8)
            }
            .offset(x: 9.5)
        }
        .frame(width: 24, height: 22)
    }
}

// MARK: - Scroll shrink observation

/// Watches the window's vertical scroll views and reports scroll
/// direction, replacing the iOS 26 system tab-bar-minimize behaviour the
/// custom bar no longer gets. Horizontal shelves and short scroll views
/// are ignored; retained off-screen tabs never move, so they never fire.
private struct ScrollShrinkObserver: UIViewRepresentable {
    var enabled: Bool
    var onMinimize: (Bool) -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.backgroundColor = .clear
        view.isUserInteractionEnabled = false
        view.isAccessibilityElement = false
        context.coordinator.attach(to: view)
        return view
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        context.coordinator.enabled = enabled
        context.coordinator.onMinimize = onMinimize
    }

    static func dismantleUIView(_ uiView: UIView, coordinator: Coordinator) {
        coordinator.stop()
    }

    final class Coordinator {
        var enabled = true
        var onMinimize: (Bool) -> Void = { _ in }
        private weak var host: UIView?
        private var timer: Timer?
        private var observations: [ObjectIdentifier: NSKeyValueObservation] = [:]
        private var lastOffset: [ObjectIdentifier: CGFloat] = [:]
        private var accumulated: CGFloat = 0

        func attach(to view: UIView) {
            host = view
            timer = Timer.scheduledTimer(withTimeInterval: 0.4, repeats: true) { [weak self] _ in
                self?.scan()
            }
        }

        func stop() {
            timer?.invalidate()
            timer = nil
            observations.removeAll()
        }

        private func scan() {
            guard let window = host?.window else { return }
            var found: [UIScrollView] = []
            collect(in: window, into: &found)
            for scrollView in found {
                let id = ObjectIdentifier(scrollView)
                guard observations[id] == nil else { continue }
                lastOffset[id] = offset(of: scrollView)
                observations[id] = scrollView.observe(\.contentOffset, options: [.new]) { [weak self, weak scrollView] _, _ in
                    guard let self, let scrollView else { return }
                    self.handle(scrollView)
                }
            }
        }

        private func collect(in view: UIView, into found: inout [UIScrollView]) {
            for subview in view.subviews {
                if let scrollView = subview as? UIScrollView,
                   !(scrollView is UITextView),
                   scrollView.bounds.height > 400,
                   scrollView.contentSize.height > scrollView.bounds.height + 40,
                   scrollView.contentSize.width <= scrollView.bounds.width + 40 {
                    found.append(scrollView)
                }
                collect(in: subview, into: &found)
            }
        }

        private func offset(of scrollView: UIScrollView) -> CGFloat {
            scrollView.contentOffset.y + scrollView.adjustedContentInset.top
        }

        private func handle(_ scrollView: UIScrollView) {
            let id = ObjectIdentifier(scrollView)
            let current = offset(of: scrollView)
            let delta = current - (lastOffset[id] ?? current)
            lastOffset[id] = current
            guard enabled, scrollView.window != nil else { return }
            if current < 10 {
                accumulated = 0
                onMinimize(false)
                return
            }
            accumulated += delta
            if accumulated > 28 {
                accumulated = 0
                onMinimize(true)
            } else if accumulated < -28 {
                accumulated = 0
                onMinimize(false)
            }
        }
    }
}
#endif
