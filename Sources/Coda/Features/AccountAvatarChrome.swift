#if os(iOS)
import SwiftUI
import UIKit

/// The account avatar as its own glass circle beside the tab bar —
/// the way the system tab bar separates the search circle — instead
/// of a segment of a custom bar. The tab bar itself is the system
/// TabView again (native capsule drag / refraction / minimize), so
/// everything account-shaped lives here: tapping the avatar grows
/// the account menu out of the circle like a system menu (content
/// resolving from a brief blur, closing shrinks back into the
/// circle), and the shell hides the mini-player accessory while
/// the menu is open, the way it did for the old split bar.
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

    private let buttonSize: CGFloat = 56
    private let avatarSize: CGFloat = 46
    private let menuGap: CGFloat = 10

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
                    .padding(.trailing, trailingInset)
                    .padding(.bottom, bottomInset + buttonSize + menuGap)
                avatarButton
                    .padding(.trailing, trailingInset)
                    .padding(.bottom, bottomInset)
                    .opacity(keyboardVisible ? 0 : 1)
                    .allowsHitTesting(!keyboardVisible)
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
            // External reset (rotation to landscape): fold the menu
            // away. Internal opens/closes drive the progress
            // themselves and only report through the binding.
            if !open, menuProgress > 0 {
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

    // MARK: - Avatar button

    private var avatarButton: some View {
        Button {
            ButtonHaptics.tap()
            if menuProgress > 0.5 { closeMenu() } else { openMenu() }
        } label: {
            avatarView(url: currentDisplay.avatarURL, size: avatarSize)
                .frame(width: buttonSize, height: buttonSize)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .modifier(FloatingGlassSurface(shape: Circle(), interactive: true))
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
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
    }

    // MARK: - Menu

    /// The account menu morphs like a system menu: it starts as a
    /// circle exactly over the avatar button (same size and centre)
    /// and grows up into the full card resting just above it, its
    /// content resolving from a brief blur early in the grow;
    /// closing shrinks it back into the circle. The card's bounds
    /// animate, not a scale transform, so the corner radius stays
    /// circular while small and settles to the card radius.
    private func menu(width: CGFloat) -> some View {
        let menuWidth = min(320, width * 0.82)
        // Row heights are fixed, so the card height is known exactly:
        // vertical padding + account rows (or the empty row) + divider
        // + the five action rows (设置 / 识曲 / 一起听 / 均衡器 /
        // 添加账户 — the old split circles' two functions live here
        // now that the bar no longer splits).
        let accountsHeight: CGFloat = manager.accounts.isEmpty
            ? 48 : CGFloat(manager.accounts.count) * 56
        let menuHeight = 12 + accountsHeight + 9 + 5 * 48
        let p = reduceMotion ? 1 : menuProgress
        let morphWidth = max(lerp(buttonSize, menuWidth, p), 44)
        let morphHeight = max(lerp(buttonSize, menuHeight, p), 44)
        let cornerRadius = lerp(buttonSize / 2, 26, min(max(p, 0), 1))
        // At p = 0 the circle's centre coincides with the avatar
        // button's: the menu's resting bottom edge sits one gap
        // above the button, so shift down by the button height plus
        // that gap. The right edge needs no shift — the morphing
        // frame is trailing-aligned, so at button width its centre
        // is already the button's centre.
        let buttonDrop = buttonSize + menuGap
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
            actionRow(title: "均衡器", icon: "slider.vertical.3") {
                closeMenu()
                showEqualizer = true
            }
            actionRow(title: "添加账户", icon: "person.badge.plus") {
                closeMenu()
                showAddAccount = true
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
    }

    /// The button shows the active account's avatar; signed out it
    /// shows the grey placeholder and the menu still lists every
    /// saved (signed-in) account for switching.
    private var currentDisplay: DisplayAccount {
        if let currentID = manager.currentID,
           let item = manager.accounts.first(where: { $0.id == currentID }) {
            return DisplayAccount(
                avatarURL: item.avatarURL.flatMap(URL.init(string:)))
        }
        if account.isLoggedIn, let profile = account.profile {
            return DisplayAccount(
                avatarURL: profile.avatarUrl.flatMap(URL.init(string:)))
        }
        return DisplayAccount(avatarURL: nil)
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
#endif
