#if os(iOS)
import SwiftUI
import UIKit

/// The account avatar as its own glass circle beside the tab bar —
/// the way the system tab bar separates the search circle — instead
/// of a segment of a custom bar. The tab bar itself is the system
/// TabView again (native capsule drag / refraction / minimize), so
/// everything account-shaped lives here: tapping the avatar splits
/// the circle into the equalizer and add-account circles plus a
/// wide account capsule — three interactive glass pieces in one
/// GlassEffectContainer, merged into the single circle while
/// closed and separating liquidly as they spread, the way the old
/// split bar did — and grows the account menu out of the capsule
/// like a system menu (content resolving from a brief blur,
/// closing shrinks back into the capsule as the pieces merge).
/// The shell hides the mini-player accessory while the menu is
/// open, the way it did for the old split bar.
///
/// The caller positions the circle: `bottomInset` is measured from
/// the bottom of the chrome's own frame (the shell gives it the
/// full window on iOS 26, ignoring the safe area so the circle
/// sits level with the system tab bar; on legacy versions the
/// frame is the safe area and the inset lines it up with the
/// GlassTabBar row).
struct AccountAvatarChrome: View {
    /// Reported to the shell so it can hide the mini player while
    /// the menu is open. The shell may also reset it (rotation to
    /// landscape), which closes the menu.
    @Binding var isMenuOpen: Bool
    var trailingInset: CGFloat = 16
    var bottomInset: CGFloat = 20
    /// Diameter of the closed avatar circle (and of each split
    /// circle). 56 beside the legacy bar; 62 on iOS 26, matching
    /// the system tab bar's height so the cluster covers the
    /// separated search-role circle exactly.
    var buttonSize: CGFloat = 56
    /// The system tab bar is minimized (reported by the shell
    /// from the mini-player accessory's placement): the closed
    /// circle shrinks to `minimizedButtonSize`, the collapsed
    /// tab circle's diameter, so collapsed circle, inline player
    /// and avatar share one height. Opening the menu grows it
    /// back to `buttonSize` with the split. Nil size (legacy
    /// bar, which never minimizes) keeps the circle as-is.
    var isMinimized = false
    var minimizedButtonSize: CGFloat? = nil

    @EnvironmentObject private var account: AccountStore
    @Environment(\.openDestination) private var openDestination
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ObservedObject private var manager = MusicAccountManager.shared

    /// 0 = menu closed, 1 = menu open. The card's bounds morph
    /// between the avatar circle and the full card.
    @State private var menuProgress: CGFloat = 0
    /// True while the menu is shrinking back, so its content clears
    /// out earlier than it faded in (system menus clear their rows
    /// quickly on the way back instead of smearing them).
    @State private var menuClosing = false
    /// Account order for the open menu, snapshotted when it opens:
    /// the current account first, the rest in their saved order.
    /// Snapshotting keeps rows from reshuffling mid-close after a
    /// switch; the next open re-sorts around the new current account.
    @State private var menuAccountIDs: [String] = []
    /// The keyboard covers the tab bar row; the avatar goes with it.
    @State private var keyboardVisible = false
    @State private var showSettings = false
    @State private var showEqualizer = false
    @State private var showAddAccount = false
    @State private var addingProvider: MusicProvider?
    /// Identity for the cluster's glass pieces inside their
    /// GlassEffectContainer, so the system morphs them as they
    /// merge and separate instead of cross-fading.
    @Namespace private var glassNamespace

    /// Diameter of the cluster pieces right now: the minimized
    /// size while the tab bar is collapsed and the menu is
    /// closed, growing back to `buttonSize` as the menu opens
    /// (the split pieces and capsule keep their full size).
    private var clusterSize: CGFloat {
        let resting = isMinimized ? (minimizedButtonSize ?? buttonSize)
                                  : buttonSize
        return lerp(resting, buttonSize, min(max(menuProgress, 0), 1))
    }
    /// Bottom inset for the cluster's current size, raised by
    /// half the shrink so the circle stays centred on the
    /// minimized row (the collapsed tab circle and the inline
    /// player are centred on the expanded bar's centreline,
    /// not bottom-aligned with it).
    private var clusterBottomInset: CGFloat {
        bottomInset + (buttonSize - clusterSize) / 2
    }
    /// Same centring horizontally: the system circle shrinks
    /// around its own centre, so a trailing-anchored shrink
    /// would drift the avatar 7pt right of concentric (the
    /// offset half of the double-circle ghost on device).
    private var clusterTrailingInset: CGFloat {
        trailingInset + (buttonSize - clusterSize) / 2
    }
    private var avatarSize: CGFloat { clusterSize - 10 }
    private let menuGap: CGFloat = 10
    /// Gap between the split pieces once separated, and the width
    /// the avatar circle stretches to as the account capsule.
    private let splitGap: CGFloat = 10
    private let capsuleWidth: CGFloat = 176

    /// Menu springs mimic the system menu: a quick grow out of the
    /// button with a slight liquid overshoot on open, and a faster,
    /// nearly critically damped shrink back on close.
    private var menuOpenSpring: Animation {
        reduceMotion ? .easeOut(duration: 0.15)
                     : .spring(response: 0.36, dampingFraction: 0.86)
    }
    private var menuCloseSpring: Animation {
        reduceMotion ? .easeOut(duration: 0.12)
                     : .spring(response: 0.30, dampingFraction: 0.95)
    }

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .bottomTrailing) {
                if menuProgress > 0 {
                    // Tap anywhere outside the menu to close it.
                    Color.black.opacity(0.001)
                        .contentShape(Rectangle())
                        .onTapGesture { closeMenu() }
                }
                menu(width: geo.size.width)
                    .padding(.trailing, clusterTrailingInset)
                    .padding(.bottom, clusterBottomInset + clusterSize + menuGap)
                avatarCluster
                    .padding(.trailing, clusterTrailingInset)
                    .padding(.bottom, clusterBottomInset)
                    .opacity(keyboardVisible ? 0 : 1)
                    .allowsHitTesting(!keyboardVisible)
                    // Shrink/grow with the system tab bar's own
                    // minimize spring, so the circle tracks the
                    // collapsed tab circle instead of snapping.
                    .animation(reduceMotion ? .easeOut(duration: 0.15)
                                            : .spring(response: 0.35,
                                                      dampingFraction: 0.85),
                               value: isMinimized)
            }
            // GeometryReader pins its child to the top-leading
            // corner and the ZStack shrink-wraps its content, so
            // without this the bottom-trailing alignment only
            // applies inside a content-sized box in the top-left
            // of the screen. Stretching to the full frame makes
            // the alignment mean the screen's bottom-trailing
            // corner, level with the tab bar.
            .frame(maxWidth: .infinity, maxHeight: .infinity,
                   alignment: .bottomTrailing)
        }
        .onChange(of: isMenuOpen) { open in
            // Internal opens/closes drive the progress themselves
            // and only report through the binding. External changes
            // are the shell's: rotation to landscape resets it
            // (fold away), and a tap that landed on the system
            // search-role circle under the cluster sets it (open
            // the split menu the same way the avatar tap does).
            if open, menuProgress == 0 {
                openMenu()
            } else if !open, menuProgress > 0 {
                menuClosing = true
                withAnimation(menuCloseSpring) { menuProgress = 0 }
            }
        }
        .onReceive(NotificationCenter.default.publisher(
            for: UIResponder.keyboardWillShowNotification)) { _ in
            keyboardVisible = true
            if menuProgress > 0 { closeMenu() }
        }
        .onReceive(NotificationCenter.default.publisher(
            for: UIResponder.keyboardWillHideNotification)) { _ in
            keyboardVisible = false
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

    // MARK: - Avatar cluster

    /// The split cluster: equalizer circle, add-account circle and
    /// the avatar capsule, in one GlassEffectContainer so the
    /// native liquid glass merges them while closed and separates
    /// them as they spread. Closed, the two circles sit exactly
    /// under the avatar circle (offset onto its centre, icons
    /// hidden) and the capsule is just the circle; opening slides
    /// them out to the left and stretches the circle into the
    /// capsule with the account name, all on the menu's spring, so
    /// the split and the menu grow together. The row is anchored
    /// by its trailing edge, so the avatar's right edge never
    /// moves and the tab bar underneath is untouched.
    @ViewBuilder
    private var avatarCluster: some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            GlassEffectContainer(spacing: 6) { clusterRow }
        } else {
            clusterRow
        }
        #else
        clusterRow
        #endif
    }

    private var clusterRow: some View {
        // Centre-to-centre distance from each circle to the closed
        // avatar circle in the laid-out row; offsetting by the
        // remainder of it stacks the pieces into one circle.
        let step = clusterSize + splitGap
        return HStack(spacing: splitGap) {
            splitCircle(icon: "slider.vertical.3", label: "均衡器",
                        id: "equalizer") {
                closeMenu()
                showEqualizer = true
            }
            .offset(x: 2 * step * (1 - menuProgress))
            splitCircle(icon: "person.badge.plus", label: "添加账户",
                        id: "addAccount") {
                closeMenu()
                showAddAccount = true
            }
            .offset(x: step * (1 - menuProgress))
            avatarCapsule
        }
    }

    private func splitCircle(icon: String, label: String, id: String,
                             action: @escaping () -> Void) -> some View {
        Button {
            ButtonHaptics.tap()
            action()
        } label: {
            Image(systemName: icon)
                .font(.system(size: 20, weight: .semibold))
                .foregroundStyle(.primary)
                .scaleEffect(lerp(0.6, 1, fade(menuProgress, 0.35, 0.75)))
                .opacity(fade(menuProgress, 0.35, 0.75))
                .frame(width: clusterSize, height: clusterSize)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .modifier(ClusterGlassPiece(shape: Circle(), id: id,
                                    namespace: glassNamespace,
                                    legacyOpacity: fade(menuProgress, 0, 0.3)))
        .allowsHitTesting(menuProgress > 0.5)
        .accessibilityHidden(menuProgress < 0.5)
        .accessibilityLabel(label)
    }

    /// The avatar piece: a circle while closed, stretching left
    /// into the account capsule (avatar, name, platform) as the
    /// cluster splits. Tapping it toggles the whole split + menu.
    private var avatarCapsule: some View {
        let width = max(lerp(clusterSize, capsuleWidth, menuProgress),
                        clusterSize)
        let textFade = fade(menuProgress, 0.45, 0.85)
        return Button {
            ButtonHaptics.tap()
            if menuProgress > 0.5 { closeMenu() } else { openMenu() }
        } label: {
            // Avatar pinned at the leading inset, text overlaid
            // beside it: in an HStack the (invisible) text still
            // takes layout width, overflowing the closed circle's
            // frame and shoving the avatar off-centre. Pinned,
            // the avatar's centre is the circle's centre while
            // closed — concentric with the system circle under it.
            ZStack(alignment: .leading) {
                avatarView(url: currentDisplay.avatarURL, size: avatarSize)
                    .padding(.leading, (clusterSize - avatarSize) / 2)
                VStack(alignment: .leading, spacing: 1) {
                    Text(currentDisplay.name)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Text(currentDisplay.subtitle)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                .opacity(textFade)
                .offset(x: (clusterSize - avatarSize) / 2 + avatarSize + 10)
            }
            .frame(width: width, height: clusterSize, alignment: .leading)
            .clipped()
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .modifier(ClusterGlassPiece(shape: Capsule(), id: "avatar",
                                    namespace: glassNamespace,
                                    legacyOpacity: 1))
        .accessibilityLabel(menuProgress > 0.5 ? "收起账户菜单" : "账户菜单")
    }

    private func avatarView(url: URL?, size: CGFloat) -> some View {
        // One consistent placeholder everywhere (button, menu rows):
        // the grey person. `animated: false` stops the placeholder
        // being drawn under a loaded avatar.
        CachedAsyncImage(url: url, animated: false) {
            ZStack {
                Circle().fill(Color.secondary.opacity(0.35))
                Image(systemName: "person.fill")
                    .font(.system(size: size * 0.45, weight: .semibold))
                    .foregroundStyle(.white)
            }
            .frame(width: size, height: size)
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
    }

    // MARK: - Menu

    /// The account menu morphs like a system menu: it starts as
    /// the account capsule exactly over the split cluster and
    /// grows up into the full card resting just above it, its
    /// content resolving from a brief blur early in the grow;
    /// closing shrinks it back into the capsule. The card's bounds
    /// animate, not a scale transform, so the corner radius stays
    /// capsule-round while small and settles to the card radius.
    private func menu(width: CGFloat) -> some View {
        let menuWidth = min(320, width * 0.82)
        // Row heights are fixed, so the card height is known exactly:
        // vertical padding + account rows (or the empty row) + divider
        // + the three action rows (设置 / 识曲 / 一起听; 均衡器 and
        // 添加账户 are the split circles, not menu rows).
        let accountsHeight: CGFloat = manager.accounts.isEmpty
            ? 48 : CGFloat(manager.accounts.count) * 56
        let menuHeight = 12 + accountsHeight + 9 + 3 * 48
        let p = reduceMotion ? 1 : menuProgress
        // The card grows out of the account capsule: at p = 0 its
        // bounds are the capsule's (same width, height and corner
        // radius), shifted down over the cluster row.
        let morphWidth = max(lerp(capsuleWidth, menuWidth, p), 44)
        let morphHeight = max(lerp(clusterSize, menuHeight, p), 44)
        let cornerRadius = lerp(clusterSize / 2, 26, min(max(p, 0), 1))
        // At p = 0 the capsule-shaped card coincides with the
        // avatar capsule: the menu's resting bottom edge sits one
        // gap above the cluster, so shift down by the cluster
        // height plus that gap. The right edge needs no shift —
        // the morphing frame is trailing-aligned, like the capsule.
        let buttonDrop = clusterSize + menuGap
        return VStack(alignment: .leading, spacing: 0) {
            if manager.accounts.isEmpty {
                Text("暂无已登录账户")
                    .font(.system(size: 15))
                    .foregroundStyle(.secondary)
                    .frame(height: 48)
                    .padding(.horizontal, 16)
            } else {
                ForEach(menuAccounts) { item in
                    accountRow(item)
                }
            }
            Divider()
                .padding(.horizontal, 16)
                .padding(.vertical, 4)
            actionRow(title: "设置", icon: "gearshape") {
                closeMenu()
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
        // Content resolves out of a brief blur early in the grow, the
        // way the system menu's rows sharpen almost immediately while
        // it expands; on close it clears out sooner than it arrived,
        // before the card shrinks back into the circle. The content
        // is clipped to the growing card, so showing it early cannot
        // spill over the button.
        .blur(radius: reduceMotion ? 0
            : (menuClosing ? 6 * (1 - fade(p, 0.3, 0.6))
                           : 10 * (1 - fade(p, 0.1, 0.5))))
        .opacity(reduceMotion ? 1
            : (menuClosing ? fade(p, 0.35, 0.65) : fade(p, 0.15, 0.45)))
        .scaleEffect(lerp(0.94, 1, fade(p, 0, 0.55)), anchor: .bottomTrailing)
        .frame(width: morphWidth, height: morphHeight, alignment: .bottom)
        .modifier(FloatingGlassSurface(
            shape: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous),
            interactive: true))
        .offset(y: (1 - p) * buttonDrop)
        // The glass itself is present almost immediately; only the
        // content fades in. On close it stays solid while shrinking
        // back into the circle and fades at the very end.
        .opacity(reduceMotion ? menuProgress : fade(menuProgress, 0, 0.22))
        .allowsHitTesting(menuProgress > 0.5)
        .accessibilityHidden(menuProgress < 0.5)
    }

    /// Menu rows in the order snapshotted at open (current account
    /// first). Accounts added since the snapshot append in saved
    /// order; removed ones drop out.
    private var menuAccounts: [MusicAccount] {
        let byID = Dictionary(uniqueKeysWithValues: manager.accounts.map { ($0.id, $0) })
        let ordered = menuAccountIDs.compactMap { byID[$0] }
        let rest = manager.accounts.filter { !menuAccountIDs.contains($0.id) }
        return ordered + rest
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
                avatarView(url: item.avatarURL.flatMap(URL.init(string:)), size: 34)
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
        var avatarURL: URL?
        var name: String
        var subtitle: String
    }

    /// The capsule shows the active account; signed out it shows
    /// the grey placeholder and 未登录， and the menu still lists
    /// every saved (signed-in) account for switching.
    private var currentDisplay: DisplayAccount {
        if let currentID = manager.currentID,
           let item = manager.accounts.first(where: { $0.id == currentID }) {
            return DisplayAccount(
                avatarURL: item.avatarURL.flatMap(URL.init(string:)),
                name: item.nickname,
                subtitle: "\(item.provider.name) · \(manager.membershipTitle(for: item))")
        }
        if account.isLoggedIn, let profile = account.profile {
            return DisplayAccount(
                avatarURL: profile.avatarUrl.flatMap(URL.init(string:)),
                name: profile.nickname,
                subtitle: account.provider.name)
        }
        return DisplayAccount(avatarURL: nil, name: "未登录",
                              subtitle: account.provider.name)
    }

    private func selectAccount(_ item: MusicAccount) {
        closeMenu()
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
        closeMenu()
        guard account.provider == .netease else {
            ToastCenter.shared.show(String(localized: "当前平台不支持此功能"))
            return
        }
        openDestination(destination)
    }

    // MARK: - State changes

    private func openMenu() {
        menuClosing = false
        // Current account first, the rest keep their saved order.
        menuAccountIDs = manager.accounts
            .sorted { ($0.id == manager.currentID ? 0 : 1)
                    < ($1.id == manager.currentID ? 0 : 1) }
            .map(\.id)
        // Report first so the shell hides the mini player as the
        // menu grows over where it sits.
        isMenuOpen = true
        withAnimation(menuOpenSpring) { menuProgress = 1 }
    }

    private func closeMenu() {
        menuClosing = true
        withAnimation(menuCloseSpring) { menuProgress = 0 }
        // The mini player returns just behind the closing menu, so
        // the two never cross visibly.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
            if menuProgress < 0.5 { isMenuOpen = false }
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
}

/// One piece of the avatar cluster's glass. On iOS 26 it is native
/// interactive liquid glass with a container identity, so pieces
/// merge and separate liquidly inside the GlassEffectContainer and
/// deform under the finger; no extra shadow — the native glass
/// carries its own, and stacking per-piece shadows greys the
/// overlap. Below iOS 26 it falls back to the app's legacy glass
/// surface, faded in while splitting so three stacked shadows
/// never darken the closed circle.
private struct ClusterGlassPiece<S: Shape>: ViewModifier {
    let shape: S
    let id: String
    let namespace: Namespace.ID
    var legacyOpacity: CGFloat = 1

    @ViewBuilder
    func body(content: Content) -> some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            content
                .glassEffect(.regular.interactive(), in: shape)
                .glassEffectID(id, in: namespace)
        } else {
            legacy(content)
        }
        #else
        legacy(content)
        #endif
    }

    private func legacy(_ content: Content) -> some View {
        content
            .modifier(FloatingGlassSurface(shape: shape, interactive: true))
            .opacity(legacyOpacity)
    }
}
#endif
