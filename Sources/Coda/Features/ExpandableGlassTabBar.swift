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
/// demo. Glass follows the source's structure: one
/// `GlassEffectContainer` wrapping persistent segments (tab strip,
/// split circles, account capsule), each segment an interactive glass
/// piece behind its controls, merging into one bar at rest and
/// detaching liquidly when split. Older systems keep the previous
/// whole-bar legacy underlay in the same layout; the menu card uses
/// `FloatingGlassSurface` either way.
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
    /// Identity space for the bar's glass segments inside their
    /// `GlassEffectContainer`, so each segment morphs liquidly
    /// between its frames instead of crossfading underlays.
    @Namespace private var glassNamespace

    /// 0 = full tab bar, 1 = split into circles + account capsule.
    @State private var expansion: CGFloat = 0
    /// 0 = menu closed, 1 = menu open.
    @State private var menuProgress: CGFloat = 0
    /// 0 = full bar, 1 = scroll-shrunk (round tab button + wide player).
    @State private var minimize: CGFloat = 0
    @State private var isExpanded = false
    /// True while the menu is shrinking back, so its content can fade
    /// out earlier than it faded in (system menus clear their rows
    /// quickly on the way back instead of smearing them).
    @State private var menuClosing = false
    /// Account order for the open menu, snapshotted when it opens:
    /// the current account first, the rest in their saved order.
    /// Snapshotting keeps rows from reshuffling mid-close after a
    /// switch; the next open re-sorts around the new current account.
    @State private var menuAccountIDs: [String] = []
    /// 1 = mini player visible, 0 = hidden while the menu is open.
    @State private var playerVisibility: CGFloat = 1
    /// Selection pill edges in tab units (at rest the pill spans
    /// [index, index + 1]). The two edges spring at different speeds, so
    /// the pill stretches liquidly while travelling between tabs and
    /// rebounds as it settles, like the iOS 26 system tab bar.
    @State private var pillLeading: CGFloat
    @State private var pillTrailing: CGFloat
    /// Tab index the pill is currently travelling to (or resting on).
    /// A tap starts the pill before the page switches, so the
    /// selection change a tick later must not restart the springs.
    @State private var pillTargetIndex: CGFloat
    /// Pill centre in tab units while a drag is scrubbing the tab strip;
    /// nil when no drag is active. The pill edges chase this centre with
    /// asymmetric springs, so the capsule stretches liquidly behind the
    /// finger exactly as it does on a tap-travel.
    @State private var pillDragCenter: CGFloat?
    /// 0 at rest, 1 while scrubbing: the pill lifts and swells under
    /// the finger like the system tab bar's drag, then settles back.
    @State private var pillDragLift: CGFloat = 0
    /// 0 at rest, 1 while the selection travels as a clear glass
    /// lens over the icons (tap-travel or press-and-hold): the lens
    /// swells past the bar and magnifies/bends the labels under it,
    /// then shrinks and fades as the pill settles so the resting
    /// tab is crisp with no lensing tail. Drag-scrubbing drives the
    /// same lens through `pillDragLift`.
    @State private var pillTravelLens: CGFloat = 0
    @State private var pillPressLens: CGFloat = 0
    /// Invalidates a scheduled lens settle when a newer travel or
    /// press supersedes it.
    @State private var pillLensToken = 0

    private var pillLens: CGFloat {
        max(pillTravelLens, pillDragLift, pillPressLens)
    }
    /// A drag that started out vertical (scroll intent) never becomes a
    /// pill scrub for the rest of that touch.
    @State private var pillDragRejected = false
    /// The tab button under the finger can still fire its tap action when
    /// a drag ends back inside it; taps landing before this instant are
    /// the tail of a drag, not a real tap, and are swallowed so the drag
    /// does not also reselect (scroll-to-top) or double-fire selection.
    @State private var suppressTapUntil = Date.distantPast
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

    /// Height the page content must clear at the bottom so its last row
    /// rests fully above the mini player instead of sliding under the
    /// chrome: bottom margin + tab bar + gap + mini player + breathing
    /// room. The shell feeds this to the pages as a bottom safe-area
    /// inset (the chrome itself is an overlay and reserves no layout).
    static let contentBottomInset: CGFloat = 6 + 62 + 8 + 52 + 16

    // Bar spring converted from the source (damping 20 / mass 0.9 /
    // stiffness 260). The menu springs instead mimic the system menu:
    // a quick grow out of the button with a slight liquid overshoot on
    // open, and a faster, nearly critically damped shrink back on close.
    private var barSpring: Animation {
        reduceMotion ? .easeOut(duration: 0.15)
                     : .spring(response: 0.37, dampingFraction: 0.65)
    }
    private var menuOpenSpring: Animation {
        reduceMotion ? .easeOut(duration: 0.15)
                     : .spring(response: 0.36, dampingFraction: 0.86)
    }
    private var menuCloseSpring: Animation {
        reduceMotion ? .easeOut(duration: 0.12)
                     : .spring(response: 0.30, dampingFraction: 0.95)
    }
    /// Lens springs from the GlassTabs source (engine SPRINGS):
    /// slide omega 14 / zeta 0.75, press omega 16 / zeta 0.6,
    /// drag omega 40 / zeta 0.999. SwiftUI response = 2pi / omega.
    /// Centre and size share one spring in the source, so both pill
    /// edges use the same slide spring (no liquid stretch).
    private var pillSlideSpring: Animation {
        reduceMotion ? .easeOut(duration: 0.15)
                     : .spring(response: 0.449, dampingFraction: 0.75)
    }
    private var pillPressSpring: Animation {
        reduceMotion ? .easeOut(duration: 0.15)
                     : .spring(response: 0.393, dampingFraction: 0.6)
    }
    private var pillDragSpring: Animation {
        reduceMotion ? .easeOut(duration: 0.15)
                     : .spring(response: 0.157, dampingFraction: 0.999)
    }

    init(selection: Binding<IOSTab>,
         onReselect: @escaping (IOSTab) -> Void = { _ in },
         isLandscape: Bool,
         transitionNamespace: Namespace.ID) {
        _selection = selection
        self.onReselect = onReselect
        self.isLandscape = isLandscape
        self.transitionNamespace = transitionNamespace
        let index = CGFloat(IOSTab.barItems.firstIndex { $0.tab == selection.wrappedValue } ?? 0)
        _pillLeading = State(initialValue: index)
        _pillTrailing = State(initialValue: index + 1)
        _pillTargetIndex = State(initialValue: index)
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
                miniPlayer(width: width, in: geo.size)
                bar(width: width, in: geo.size)
                // Above the bar: the growing card covers the capsule it
                // morphs out of, like a system menu replacing its
                // button, instead of showing blurred content through
                // two layers of glass.
                menu(width: width)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                    .padding(.trailing, horizontalInset)
                    .padding(.bottom, bottomMargin + barHeight + chromeGap)
            }
        }
        .background {
            ScrollShrinkObserver(enabled: !isExpanded && !isLandscape && !player.showNowPlaying) { shrink in
                setMinimized(shrink)
            }
            .frame(width: 0, height: 0)
        }
        .onChange(of: selection) { tab in
            // Mid-scrub the selection switches live under the finger
            // and the pill is already following it; only tap-travel
            // needs the pill sprung home here.
            guard pillDragCenter == nil else { return }
            // A page switch lands on a fresh page top; a shrink
            // state earned scrolling the previous page must not
            // strand the bar folded there (pop-to-root and account
            // resets switch selection the same way).
            if minimize != 0 { setMinimized(false) }
            // A tap already started the pill toward this tab before
            // switching the page; restarting the springs here would
            // kill its velocity mid-slide.
            let index = CGFloat(IOSTab.barItems.firstIndex { $0.tab == tab } ?? 0)
            guard index != pillTargetIndex else { return }
            movePill(to: tab)
        }
        .onChange(of: isLandscape) { landscape in
            if landscape {
                isExpanded = false
                menuClosing = false
                expansion = 0
                menuProgress = 0
                minimize = 0
                playerVisibility = 1
                // A press/scrub interrupted by rotation never gets
                // its onEnded; clear the lens/drag state or the bar
                // comes back to portrait swollen, with external tab
                // switches no longer driving the pill.
                pillLensToken += 1
                pillTravelLens = 0
                pillPressLens = 0
                pillDragCenter = nil
                pillDragLift = 0
                pillDragRejected = false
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
        // While the account menu is open the player hides (sinks toward
        // the bar and fades), the way the system menu takes over the
        // bottom chrome; it comes back as the menu closes.
        let hidden = 1 - playerVisibility
        return IOSMiniPlayerBar(presentation: .legacyOverlay)
            .frame(width: miniWidth, height: lerp(miniHeight, barHeight, m))
            .nowPlayingTransitionSource(in: transitionNamespace)
            .position(x: centerX, y: centerY)
            .scaleEffect(lerp(1, 0.92, hidden))
            .offset(y: 16 * hidden)
            .opacity(playerVisibility)
            .allowsHitTesting(playerVisibility > 0.5)
            .accessibilityHidden(playerVisibility < 0.5)
    }

    // MARK: - Bar

    /// True where native liquid glass exists. There the bar is built
    /// the way the source builds it: one `GlassEffectContainer`
    /// (spacing 6, the source's BAR_GLASS_SPACING) wrapping
    /// persistent segments, each an interactive glass piece behind
    /// its controls (content renders above the glass, never inside
    /// it — glass over the icons lenses them). At
    /// rest the tab-strip segment and the avatar segment touch and
    /// merge into one seamless bar; splitting shrinks the strip to
    /// the 均衡器 circle while the 添加账户 circle grows out and
    /// the account capsule detaches, the container's liquid neck
    /// joining pieces that pass within spacing of each other.
    /// Scroll-shrinking folds the strip into the round tab button
    /// the same way. Only the glass layer changed: every frame,
    /// position, spring and fade is the previous bar's. The
    /// container wraps the same full-size coordinate space the
    /// pieces were always positioned in (explicit frame, so the
    /// container cannot collapse their layout — the failure that
    /// scattered the first container attempt). Below iOS 26 the
    /// previous whole-bar legacy underlay renders instead, in the
    /// identical layout.
    private var nativeGlass: Bool {
        #if compiler(>=6.2) && os(iOS)
        if #available(iOS 26.0, *) { return true }
        #endif
        return false
    }

    private func bar(width: CGFloat, in size: CGSize) -> some View {
        let p = expansion
        let m = minimize
        let centerY = barCenterY(in: size)
        let profileX = horizontalInset + lerp(width - barHeight, (barHeight + barGap) * 2, p)
        let profileWidth = lerp(barHeight, width - (barHeight + barGap) * 2, p)
        // Tab-strip segment: the tabs' span at rest, one circle when
        // split or scroll-shrunk. Its right edge touches the avatar
        // segment at rest, so the container merges them into the
        // whole bar.
        let stripWidth = lerp(width - barHeight, barHeight, max(p, m))
        return ZStack {
            if nativeGlass {
                // One shared shadow under the segments (per-segment
                // shadows would stack at the merged seam).
                segmentShadow(x: horizontalInset, width: stripWidth, centerY: centerY)
                segmentShadow(x: horizontalInset + barHeight + barGap,
                              width: barHeight, centerY: centerY)
                    .opacity(fade(p, 0.05, 0.45))
                segmentShadow(x: profileX, width: profileWidth, centerY: centerY)
                    .opacity(1 - m)
            } else {
                // Legacy whole-bar glass: one seamless capsule at
                // rest (and the scroll-shrunk circle), crossfading
                // with the split pieces under the mid-morph blur.
                glassPiece(Capsule())
                    .frame(width: lerp(width, barHeight, m), height: barHeight)
                    .position(x: horizontalInset + lerp(width, barHeight, m) / 2, y: centerY)
                    .opacity(1 - fade(p, 0.05, 0.45))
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
            }

            // Glass layer only: the three segment pieces in one
            // container, in the bar's own full-size coordinate
            // space. No content lives inside the glass — a clear
            // interactive piece over the icons acts as a lens and
            // magnified the selected tab vertically on device.
            // Icons, labels and the avatar render in the content
            // layer below, above every glass piece.
            ZStack {
                glassSegment("tabs", width: stripWidth)
                    .position(x: horizontalInset + stripWidth / 2, y: centerY)
                glassSegment("addAccount", width: barHeight)
                    .scaleEffect(nativeGlass ? lerp(0.01, 1, fade(p, 0, 0.5)) : 1)
                    .opacity(nativeGlass ? fade(p, 0, 0.3) : 0)
                    .position(x: horizontalInset + barHeight + barGap + barHeight / 2,
                              y: centerY)
                // Scroll-shrunk, the avatar segment must be gone —
                // the player stretches into its slot. Opacity alone
                // did not remove it on device (the container kept
                // rendering the piece over the player's next-track
                // button), so scale it away like the add-account
                // circle scales in.
                glassSegment("profile", width: profileWidth)
                    .scaleEffect(max(1 - m, 0.01))
                    .opacity(1 - m)
                    .position(x: profileX + profileWidth / 2, y: centerY)
            }
            .frame(width: size.width, height: size.height)
            .compatGlassContainer(spacing: 6)

            // Resting selection pill above the segment glass but
            // below the content, so at rest it never lenses the
            // selected icon. It fades out as the travelling lens
            // (above the content) takes over, and back in as the
            // lens settles.
            selectionPill(width: width, centerY: centerY, lensLayer: false)

            // Content layer: tabs, split circles and the account
            // button, at exactly their previous coordinates.
            barContent(width: width, profileX: profileX,
                       profileWidth: profileWidth, centerY: centerY)

            // Travelling lens: a clear glass capsule over the icons.
            // The magnification/bending of the labels under it is
            // the requested effect; it only exists while travelling,
            // pressed or scrubbing, and is gone once settled.
            // Native glass only — the legacy path keeps the resting
            // pill exactly as before.
            if nativeGlass {
                selectionPill(width: width, centerY: centerY, lensLayer: true)
            }
        }
        .coordinateSpace(name: Self.barCoordinateSpace)
    }

    private static let barCoordinateSpace = "expandableTabBar"

    /// One segment's glass piece: background only, no content
    /// inside it. Interactive, so presses on exposed glass deform
    /// and refract it; the controls render above it in
    /// `barContent`, outside the glass layer, at their original
    /// size. Legacy systems get no segment glass (the whole-bar
    /// underlay above carries them, unchanged).
    private func glassSegment(_ id: String, width: CGFloat) -> some View {
        Group {
            if nativeGlass {
                Color.clear
                    .frame(width: width, height: barHeight)
                    .modifier(FloatingGlassSurface(shape: Capsule(), interactive: true,
                                                   shadow: false))
                    .compatGlassID(id, in: glassNamespace)
            } else {
                Color.clear.frame(width: width, height: barHeight)
            }
        }
    }

    /// Every control in the bar, rendered above the glass layer.
    /// Coordinates are the bar's own, identical to the pre-container
    /// bar: tab centres offset by the horizontal inset, split
    /// circles in their slots, account button over its segment.
    private func barContent(width: CGFloat, profileX: CGFloat,
                            profileWidth: CGFloat, centerY: CGFloat) -> some View {
        ZStack {
            // Mid-morph blur only on the tab strip and circle
            // icons. Blurring the whole bar smeared the avatar
            // into a red halo ghost while it travelled; the
            // avatar and glass stay crisp throughout.
            tabs(width: width, centerY: centerY)
                .blur(radius: morphBlur * 0.35)
            circleButton(icon: "slider.vertical.3", label: "均衡器",
                         shown: fade(expansion, 0.4, 0.7)) {
                collapse()
                showEqualizer = true
            }
            .blur(radius: morphBlur * 0.35)
            .position(x: horizontalInset + barHeight / 2, y: centerY)
            circleButton(icon: "person.badge.plus", label: "添加账户",
                         shown: fade(expansion, 0.4, 0.7)) {
                collapse()
                showAddAccount = true
            }
            .blur(radius: morphBlur * 0.35)
            .position(x: horizontalInset + barHeight + barGap + barHeight / 2,
                      y: centerY)
            profileButton(width: profileWidth,
                          textShown: fade(expansion, 0.65, 0.9))
                .scaleEffect(max(1 - minimize, 0.01))
                .opacity(1 - minimize)
                .position(x: profileX + profileWidth / 2, y: centerY)
                .allowsHitTesting(minimize < 0.5)
        }
    }

    private func segmentShadow(x: CGFloat, width: CGFloat, centerY: CGFloat) -> some View {
        Capsule()
            .fill(Color.black.opacity(colorScheme == .dark ? 0.22 : 0.09))
            .frame(width: width, height: barHeight)
            .blur(radius: 12)
            .offset(y: 4)
            .position(x: x + width / 2, y: centerY)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }

    private func glassPiece<S: Shape>(_ shape: S) -> some View {
        // Legacy underlay only (see `bar`): interactive, like every
        // segment in the source.
        Color.clear
            .modifier(FloatingGlassSurface(shape: shape, interactive: true))
            .allowsHitTesting(false)
    }

    private func tabCellWidth(width: CGFloat) -> CGFloat {
        (width - barHeight) / 3
    }

    /// Tab centre in the bar's own coordinates.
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

    private func selectionPill(width: CGFloat, centerY: CGFloat,
                               lensLayer: Bool) -> some View {
        let baseOpacity = 1 - fade(expansion, 0, 0.35)
        let lens = nativeGlass ? pillLens : 0
        // The demo's morph, not a crossfade: the resting pill
        // gives way quickly as the lens opens, and the lens itself
        // is at full opacity almost immediately — animating a glass
        // view's opacity fades its refraction out with it, so the
        // lens grows/shrinks by frame instead and only fades across
        // the first sliver of opening/closing to avoid a pop.
        return SelectionPill(leading: pillLeading, trailing: pillTrailing,
                      cellWidth: tabCellWidth(width: width),
                      barHeight: barHeight, horizontalInset: horizontalInset,
                      minimize: minimize, centerY: centerY, lift: pillDragLift,
                      lens: lens,
                      lensLayer: lensLayer,
                      isDark: colorScheme == .dark,
                      opacity: baseOpacity * (lensLayer
                          ? fade(lens, 0, 0.18) * (1 - minimize)
                          : 1 - fade(lens, 0, 0.35)))
    }

    /// Schedules the travelling lens shrinking back into the resting
    /// pill once the slide has arrived. A newer travel bumps the
    /// token so a stale settle cannot shrink the lens mid-flight.
    /// The swell itself is NOT animated here: `SelectionPill`'s
    /// edges and lens share one animatable vector, so a separate
    /// lens-only transaction replaces the whole vector animation
    /// and snaps the edges to their target — that was the tap
    /// teleport (press-release shrinking the lens killed the
    /// slide). Swell and slide therefore ride one transaction in
    /// `movePill`, and this settle fires only after the slide
    /// spring (response 0.449, zeta 0.75) has overshot and
    /// essentially settled, so its lens-only transaction has no
    /// travel left to snap.
    private func scheduleLensSettle() {
        guard nativeGlass, !reduceMotion else { return }
        pillLensToken += 1
        let token = pillLensToken
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.42) {
            guard pillLensToken == token else { return }
            withAnimation(pillPressSpring) {
                pillTravelLens = 0
                // A tap's press gesture can be cancelled by the
                // button without ever delivering onEnded, leaving
                // pillPressLens stuck at 1 — the lens then stayed
                // swollen over the settled tab, deforming it. The
                // travel settle owns the lens from here, so it
                // releases the press state too.
                pillPressLens = 0
            }
        }
    }

    /// Slides the pill to `tab`: the edge in the direction of travel
    /// springs first, the other trails behind, stretching the capsule
    /// until both edges settle (with a slight overshoot rebound).
    private func movePill(to tab: IOSTab, lensTravel: Bool = true) {
        let index = CGFloat(IOSTab.barItems.firstIndex { $0.tab == tab } ?? 0)
        pillTargetIndex = index
        // Split or scroll-shrunk, the pill is hidden or folded into the
        // round button; snap it home so it is already in place when the
        // full bar comes back.
        guard expansion < 0.5, minimize < 0.5 else {
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) {
                pillLeading = index
                pillTrailing = index + 1
            }
            return
        }
        // One transaction for swell + slide (see
        // `scheduleLensSettle`): the lens opens as it travels,
        // like the demo's press-then-slide, overshoots with the
        // slide spring's bounce, then the scheduled settle
        // shrinks it back into the resting pill.
        if lensTravel { scheduleLensSettle() }
        withAnimation(pillSlideSpring) {
            if lensTravel, nativeGlass, !reduceMotion {
                pillTravelLens = 1
            }
            pillLeading = index
            pillTrailing = index + 1
        }
    }

    /// Drag-scrubbing the tab strip: the pill centre follows the finger
    /// (clamped to the first/last tab centres), its edges chasing with
    /// the front edge on a quicker spring than the back edge, so the
    /// capsule stretches liquidly while moving and relaxes when the
    /// finger pauses. Tab tints already follow pill coverage, so icons
    /// redden as the capsule passes over them. Release snaps to the
    /// nearest tab with the usual travel springs and one haptic tick
    /// when the tab actually changes; releasing back on the current tab
    /// just springs the pill home (no reselect, no scroll-to-top).
    /// Inert while split into the account capsule or scroll-shrunk.
    private func pillDragGesture(width: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 10,
                    coordinateSpace: .named(Self.barCoordinateSpace))
            .onChanged { value in
                guard expansion < 0.5, minimize < 0.5, !isExpanded,
                      !pillDragRejected else { return }
                if pillDragCenter == nil,
                   abs(value.translation.width) < abs(value.translation.height) {
                    // Vertical first: scroll intent, not a scrub.
                    pillDragRejected = true
                    return
                }
                let cell = tabCellWidth(width: width)
                let centre = min(max((value.location.x - horizontalInset) / cell,
                                     0.5), 2.5)
                if pillDragCenter == nil {
                    withAnimation(pillPressSpring) {
                        pillDragLift = 1
                    }
                }
                pillDragCenter = centre
                // Live switch, like the system tab bar: the page under
                // the finger changes as the capsule crosses into it,
                // with a tick per tab, not only on release.
                let index = min(max(Int((centre - 0.5).rounded()), 0),
                                IOSTab.barItems.count - 1)
                let tab = IOSTab.barItems[index].tab
                if tab != selection {
                    ButtonHaptics.tap()
                    selection = tab
                }
                // The scrub owns the pill now: retarget so a tap's
                // delayed page switch (next runloop) cannot override
                // the tab under the finger.
                pillTargetIndex = CGFloat(index)
                guard !reduceMotion else {
                    pillLeading = centre - 0.5
                    pillTrailing = centre + 0.5
                    return
                }
                // Source drag spring (omega 40, zeta 0.999) on the
                // whole lens: centre follows the finger, size fixed.
                withAnimation(pillDragSpring) {
                    pillLeading = centre - 0.5
                    pillTrailing = centre + 0.5
                }
            }
            .onEnded { _ in
                pillDragRejected = false
                guard pillDragCenter != nil else { return }
                pillDragCenter = nil
                // Swallow the button tap this touch may still deliver.
                suppressTapUntil = Date().addingTimeInterval(0.15)
                withAnimation(pillPressSpring) {
                    pillDragLift = 0
                }
                // Selection already switched live; just settle the
                // pill home from wherever the finger left it. The
                // lens is already up via pillDragLift and shrinks
                // with it, so no fresh lens travel here.
                movePill(to: selection, lensTravel: false)
            }
    }

    private func tabs(width: CGFloat, centerY: CGFloat) -> some View {
        ForEach(Array(IOSTab.barItems.enumerated()), id: \.element.id) { index, item in
            let isSelected = selection == item.tab
            let stripOut = fade(expansion, 0, 0.35)
            Button {
                // Tail of a pill drag ending inside this button: the
                // drag already decided the selection on release.
                guard Date() >= suppressTapUntil else { return }
                ButtonHaptics.tap()
                if minimize > 0.5 {
                    // Scroll-shrunk, the round button is the selected
                    // tab: tapping it restores the bar and re-selects,
                    // so one tap from the bottom of a page still goes
                    // back to the top.
                    setMinimized(false)
                    onReselect(item.tab)
                } else if selection == item.tab {
                    onReselect(item.tab)
                } else {
                    // Start the pill travelling FIRST, in this tap's
                    // own transaction, then switch the page on the
                    // next runloop tick. Switching first (the old
                    // way, pill sprung from onChange) let the page
                    // swap — worst case a first-visit page mounting
                    // synchronously — eat the pill's opening frames,
                    // so the capsule appeared to jump instead of
                    // sliding. One tick later is visually in sync
                    // with the capsule, like the system tab bar.
                    movePill(to: item.tab)
                    let tab = item.tab
                    DispatchQueue.main.async {
                        // A faster second tap may have retargeted
                        // the pill already; only the latest wins.
                        let index = CGFloat(IOSTab.barItems.firstIndex { $0.tab == tab } ?? 0)
                        if pillTargetIndex == index {
                            selection = tab
                        }
                    }
                }
            } label: {
                TabLabel(icon: item.icon, title: item.title, index: index,
                         pillLeading: pillLeading, pillTrailing: pillTrailing,
                         minimize: minimize, stripOut: stripOut,
                         isDark: colorScheme == .dark)
                    .frame(width: tabCellWidth(width: width), height: barHeight)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            // Press-and-drag scrubbing, like the system tab bar: the
            // pill follows the finger and release selects the tab it
            // rests on. Simultaneous with the button so a plain tap
            // (under the 10pt threshold) still taps and reselects.
            .simultaneousGesture(pillDragGesture(width: width))
            // Press-and-hold swells the lens in place (the demo's
            // press-to-open glass); release shrinks it, and a tap's
            // travel swell takes over from there. Simultaneous and
            // zero-distance, so it never eats the tap or the scrub.
            .simultaneousGesture(
                DragGesture(minimumDistance: 0,
                            coordinateSpace: .named(Self.barCoordinateSpace))
                    .onChanged { _ in
                        guard nativeGlass, !reduceMotion,
                              expansion < 0.5, minimize < 0.5, !isExpanded,
                              pillPressLens == 0,
                              // Mid-travel the lens is already up;
                              // a press transaction here would snap
                              // the sliding edges to target (shared
                              // animatable vector, see
                              // `scheduleLensSettle`).
                              pillTravelLens == 0 else { return }
                        pillLensToken += 1
                        withAnimation(pillPressSpring) {
                            pillPressLens = 1
                        }
                    }
                    .onEnded { _ in
                        // A tap's release lands right after the
                        // button started the travel: shrinking the
                        // lens here snapped the pill straight to
                        // the target tab with no slide at all.
                        // The travel's scheduled settle owns the
                        // lens (and clears the press state) once
                        // the slide arrives.
                        guard pillPressLens != 0,
                              pillTravelLens == 0 else { return }
                        withAnimation(pillPressSpring) {
                            pillPressLens = 0
                        }
                    }
            )
            .accessibilityAddTraits(isSelected ? .isSelected : [])
            .scaleEffect(lerp(1, 0.55, stripOut))
            .opacity((1 - stripOut) * (isSelected ? 1 : 1 - minimize))
            .position(x: tabCenterX(index: index, width: width), y: centerY)
            .allowsHitTesting(expansion < 0.5 && (minimize < 0.5 || isSelected))
        }
    }

    private func circleButton(icon: String, label: String, shown: CGFloat,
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
        .allowsHitTesting(expansion > 0.5)
    }

    private func profileButton(width: CGFloat, textShown: CGFloat) -> some View {
        let p = expansion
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
    }

    private func avatarView(url: URL?, name: String, size: CGFloat, guest: Bool) -> some View {
        // One consistent placeholder everywhere (capsule, menu rows):
        // the grey person. The old red first-letter placeholder showed
        // through mid-morph whenever a second avatar instance (menu
        // row) had not loaded yet, or under the loaded image during
        // the crossfade — the red "5" ghost. `animated: false` also
        // stops the placeholder being drawn under a loaded avatar.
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

    /// The account menu morphs like a system menu: it starts as a pill
    /// exactly over the account capsule (same width, height and centre)
    /// and grows up into the full card resting just above the capsule,
    /// its content resolving from a brief blur early in the grow;
    /// closing shrinks it back into the capsule. The card's bounds
    /// animate, not a scale transform, so the corner radius stays
    /// pill-like while small and settles to the card radius. The mini
    /// player hides while the menu is open and returns as it closes.
    private func menu(width: CGFloat) -> some View {
        let menuWidth = min(320, width * 0.82)
        // Row heights are fixed, so the card height is known exactly:
        // vertical padding + account rows (or the empty row) + divider
        // + the three action rows.
        let accountsHeight: CGFloat = manager.accounts.isEmpty
            ? 48 : CGFloat(manager.accounts.count) * 56
        let menuHeight = 12 + accountsHeight + 9 + 3 * 48
        let capsuleWidth = max(width - (barHeight + barGap) * 2, barHeight)
        let p = reduceMotion ? 1 : menuProgress
        let morphWidth = max(lerp(capsuleWidth, menuWidth, p), 44)
        let morphHeight = max(lerp(barHeight, menuHeight, p), 44)
        let cornerRadius = lerp(barHeight / 2, 26, min(max(p, 0), 1))
        // At p = 0 the pill's centre coincides with the capsule's: the
        // menu's resting bottom edge sits one gap above the bar, so
        // shift down by the bar height plus that gap. The right edge
        // needs no shift — the morphing frame is trailing-aligned, so
        // at capsule width its centre is already the capsule's centre.
        let capsuleDrop = barHeight + chromeGap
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
        // Content resolves out of a brief blur early in the grow, the
        // way the system menu's rows sharpen almost immediately while
        // it expands. The previous long window (transparent until the
        // card was mostly formed, blurred until 0.9) left text smeared
        // across most of the morph — the trailing ghost. The content
        // is clipped to the growing card, so showing it early cannot
        // spill over the capsule. On close it clears out sooner than
        // it arrived, before the card shrinks back into the capsule.
        .blur(radius: reduceMotion ? 0
            : (menuClosing ? 6 * (1 - fade(p, 0.3, 0.6))
                           : 10 * (1 - fade(p, 0.1, 0.5))))
        .opacity(reduceMotion ? 1
            : (menuClosing ? fade(p, 0.35, 0.65) : fade(p, 0.15, 0.45)))
        .scaleEffect(lerp(0.94, 1, fade(p, 0, 0.55)), anchor: .bottomTrailing)
        .frame(width: morphWidth, height: morphHeight, alignment: .bottom)
        .modifier(FloatingGlassSurface(shape: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous),
                                       interactive: true))
        .offset(y: (1 - p) * capsuleDrop)
        // The glass itself is present almost immediately; only the
        // content fades in. On close it stays solid while shrinking
        // back into the capsule and fades at the very end.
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
        // Full collapse like every other menu row: folding only the
        // menu left `isExpanded` set, so the full-screen tap catcher
        // stayed over the page and ate scroll touches until the
        // avatar was tapped again.
        collapse()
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
        menuClosing = false
        // Current account first, the rest keep their saved order.
        menuAccountIDs = manager.accounts
            .sorted { ($0.id == manager.currentID ? 0 : 1)
                    < ($1.id == manager.currentID ? 0 : 1) }
            .map(\.id)
        withAnimation(barSpring) {
            expansion = 1
            minimize = 0
        }
        withAnimation(menuOpenSpring.delay(reduceMotion ? 0 : 0.03)) {
            menuProgress = 1
        }
        withAnimation(.easeOut(duration: reduceMotion ? 0.12 : 0.18)) {
            playerVisibility = 0
        }
    }

    private func collapse() {
        isExpanded = false
        menuClosing = true
        withAnimation(menuCloseSpring) { menuProgress = 0 }
        withAnimation(barSpring) { expansion = 0 }
        showPlayer()
    }

    /// The player returns just behind the closing menu, so the two
    /// never cross visibly.
    private func showPlayer() {
        withAnimation(.easeOut(duration: reduceMotion ? 0.12 : 0.22)
            .delay(reduceMotion ? 0 : 0.08)) {
            playerVisibility = 1
        }
    }

    private func setMinimized(_ shrink: Bool) {
        guard !isExpanded, !isLandscape else { return }
        let target: CGFloat = shrink ? 1 : 0
        guard minimize != target else { return }
        withAnimation(barSpring) { minimize = target }
    }
}

// MARK: - Liquid selection pill

/// The selected tab's glass capsule. `leading`/`trailing` are the pill's
/// edges in tab units and are the animatable data, so the body re-runs
/// every frame of the travel: stretched wide mid-flight the capsule also
/// squeezes a little flatter, and the settle overshoot makes it briefly
/// taller — the liquid deform of the system tab bar. Scroll-shrunk, it
/// folds into the round button exactly as before.
private struct SelectionPill: View, Animatable {
    var leading: CGFloat
    var trailing: CGFloat
    var cellWidth: CGFloat
    var barHeight: CGFloat
    var horizontalInset: CGFloat
    var minimize: CGFloat
    var centerY: CGFloat
    var lift: CGFloat
    /// 0 = resting pill, 1 = fully swollen travelling lens.
    var lens: CGFloat
    /// True for the clear-glass lens copy above the content; false
    /// for the resting pill below it.
    var lensLayer: Bool
    var isDark: Bool
    var opacity: CGFloat

    var animatableData: AnimatablePair<AnimatablePair<CGFloat, CGFloat>,
                                       AnimatablePair<CGFloat, CGFloat>> {
        get { AnimatablePair(AnimatablePair(leading, trailing),
                             AnimatablePair(lift, lens)) }
        set {
            leading = newValue.first.first
            trailing = newValue.first.second
            lift = newValue.second.first
            lens = newValue.second.second
        }
    }

    var body: some View {
        let span = max(trailing - leading, 0.2)
        let restCenterX = horizontalInset + cellWidth * (leading + trailing) / 2
        let centerX = lerp(restCenterX, horizontalInset + barHeight / 2, minimize)
        if lensLayer {
            // The demo's lens (GlassTabs): a clear interactive glass
            // capsule ABOVE the labels. The labels never scale —
            // the bending/magnifying is the glass refracting the
            // non-glass content behind it, strongest at the rim.
            // Clear + interactive + no tint is the most refractive
            // combination (regular frosts, tint colours the face);
            // it sits outside the segments' GlassEffectContainer,
            // since glass in a container merges with the track
            // instead of refracting what's between them. Pressed /
            // Source swell (glass-lens TRAVEL_W / TRAVEL_H): width
            // +12 %, height +35 % of the resting pill — the lens
            // pokes only slightly past the track (54pt pill in a
            // 62pt bar opens to ~73pt), never the old 1.5x bar.
            // Settling, it shrinks back to pill size and hands over
            // to the resting pill, so at rest nothing refracts.
            let width = max((cellWidth * span - 8) * (1 + 0.12 * lens), 0)
            let height = (barHeight - 8) * (1 + 0.35 * lens)
            Color.clear
                .compatGlass(interactive: true,
                             tint: Color.white.opacity(0.06), clear: true,
                             in: Capsule(style: .continuous))
                .overlay {
                    // Rim highlight so the travelling lens reads
                    // as glass over the dark track even where its
                    // refraction is subtle: bright top edge fading
                    // to a faint bottom edge, gone at rest.
                    Capsule(style: .continuous)
                        .strokeBorder(
                            LinearGradient(
                                colors: [.white.opacity(0.45 * lens),
                                         .white.opacity(0.08 * lens)],
                                startPoint: .top, endPoint: .bottom),
                            lineWidth: 1)
                }
                .frame(width: width, height: height)
                // Source shadow 0.12, softness/offset scaled from
                // its 80-unit option to this 54pt pill.
                .shadow(color: .black.opacity(0.12 * lens),
                        radius: 21 * lens, y: 13 * lens)
                .position(x: centerX, y: centerY)
                .opacity(opacity)
                .allowsHitTesting(false)
        } else {
            // Resting selection under the label: glass, not a
            // solid block — regular glass (frosted, content
            // behind still shows through, native edge highlight)
            // with a grey tint to mark the selection: the
            // source's neutral-700 direction in dark mode, light
            // grey in light mode, both translucent so it never
            // reads as a flat white/black slab. The selected
            // label stays red on top of it. Scroll-shrunk, it
            // folds into the round button.
            let width = max(cellWidth * span - 8 + 10 * lift, 0)
            let heightScale = min(max(CGFloat(pow(Double(1 / span), 0.35)), 0.86), 1.08)
            let pillWidth = lerp(width, barHeight - 8, minimize)
            let pillHeight = lerp((barHeight - 8) * heightScale
                                      * (1 + 0.22 * lift),
                                  barHeight - 8, minimize)
            Color.clear
                .compatGlass(tint: isDark
                                 ? Color(red: 0x40 / 255, green: 0x40 / 255,
                                         blue: 0x40 / 255).opacity(0.55)
                                 : Color(white: 0.85).opacity(0.45),
                             in: Capsule(style: .continuous))
                .overlay {
                    // Rim highlight, same language as the
                    // travelling lens but quieter at rest:
                    // bright top edge fading down, so the pill
                    // reads as a glass rim over the track.
                    Capsule(style: .continuous)
                        .strokeBorder(
                            LinearGradient(
                                colors: [.white.opacity(isDark ? 0.35 : 0.6),
                                         .white.opacity(isDark ? 0.08 : 0.15)],
                                startPoint: .top, endPoint: .bottom),
                            lineWidth: 1)
                }
                .shadow(color: .black.opacity(isDark ? 0.18 : 0.08),
                        radius: 6, y: 2)
            .frame(width: pillWidth, height: pillHeight)
            .position(x: centerX, y: centerY)
            .opacity(opacity)
            .allowsHitTesting(false)
        }
    }

    private func lerp(_ a: CGFloat, _ b: CGFloat, _ t: CGFloat) -> CGFloat {
        a + (b - a) * t
    }
}

/// One tab's icon + title. Tint follows how much of this tab's cell the
/// travelling pill currently covers, so icons redden as the capsule
/// passes over them instead of switching the instant a tab is tapped.
private struct TabLabel: View, Animatable {
    var icon: String
    var title: LocalizedStringKey
    var index: Int
    var pillLeading: CGFloat
    var pillTrailing: CGFloat
    var minimize: CGFloat
    var stripOut: CGFloat
    var isDark: Bool

    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { AnimatablePair(pillLeading, pillTrailing) }
        set {
            pillLeading = newValue.first
            pillTrailing = newValue.second
        }
    }

    private var coverage: CGFloat {
        let cellStart = CGFloat(index)
        return min(max(min(pillTrailing, cellStart + 1)
                       - max(pillLeading, cellStart), 0), 1)
    }

    var body: some View {
        // The label's layout height collapses with `minimize`, not just
        // its opacity — otherwise the invisible label keeps pushing the
        // icon above the shrunk circle's centre.
        VStack(spacing: 3 * (1 - minimize)) {
            Image(systemName: icon)
                .font(.system(size: 20, weight: .semibold))
                .symbolVariant(.fill)
            Text(title)
                .font(.system(size: 11, weight: .semibold))
                .frame(height: 13 * (1 - minimize))
                .clipped()
                .opacity((1 - minimize) * (1 - stripOut))
        }
        .foregroundStyle(tint)
        // No self-scaling, ever: the demo's magnification is the
        // clear lens above refracting this label, not the label
        // growing. Scaling it as well read as a plain zoom and
        // doubled against the refraction.
    }

    private var tint: Color {
        let overlap = coverage
        let t = overlap * overlap * (3 - 2 * overlap)
        // Unselected is pure white on dark (pure black on light) at
        // full opacity — the old 0.8 alpha read grey on the glass.
        // Selected is pure red; Theme.accent (#EC4949) read dark
        // against the pill.
        let base: CGFloat = isDark ? 1 : 0
        func mix(_ accent: CGFloat) -> CGFloat { base + (accent - base) * t }
        return Color(red: mix(1), green: mix(0), blue: mix(0))
    }
}

extension UIView {
    /// Whether this view is on the page the user is actually looking
    /// at: in a window, no hidden/transparent ancestor (the shell
    /// keeps unselected tabs mounted at opacity 0), not covered by a
    /// pushed page (the stack root stays mounted under the push), and
    /// not inside a presented sheet/cover. Scroll-shrink observation
    /// and the landscape chrome owner both key off this — without it,
    /// retained off-screen pages fire offset changes that cancel the
    /// visible page's scroll deltas (shrink "sometimes" never
    /// triggers, e.g. on the artist page or after rotating back to
    /// portrait) and claim chrome they are not showing.
    var isOnScreenForChrome: Bool {
        guard window != nil else { return false }
        var ancestor: UIView? = self
        while let view = ancestor {
            if view.isHidden || view.alpha < 0.01 { return false }
            ancestor = view.superview
        }
        var controller: UIViewController?
        var responder: UIResponder? = self
        while let current = responder {
            if let viewController = current as? UIViewController {
                controller = viewController
                break
            }
            responder = current.next
        }
        guard var page = controller else { return true }
        // Walk to the controller the navigation stack directly owns;
        // only the stack's top page is on screen.
        while let parent = page.parent {
            if let navigation = parent as? UINavigationController {
                guard navigation.topViewController === page else { return false }
                page = navigation
                break
            }
            page = parent
        }
        // Sheets and covers sit over the chrome; their scrolling must
        // not drive (or claim) it.
        var topmost = page
        while let parent = topmost.parent { topmost = parent }
        return topmost.presentingViewController == nil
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
        var enabled = true {
            didSet {
                // Rotation / menu / player transitions flip this; a
                // half-accumulated delta from before the flip must not
                // cancel the first scroll after it.
                if enabled != oldValue { accumulated = 0 }
            }
        }
        var onMinimize: (Bool) -> Void = { _ in }
        private weak var host: UIView?
        private var timer: Timer?
        /// Weak scroll-view reference per entry: a deallocated page's
        /// scroll view must leave the table, or a NEW scroll view
        /// allocated at the same address reuses its ObjectIdentifier,
        /// matches the stale entry, and is never observed — the
        /// shrink then silently never triggers on that page.
        private final class Entry {
            weak var scrollView: UIScrollView?
            var observation: NSKeyValueObservation?
            init(scrollView: UIScrollView) { self.scrollView = scrollView }
        }
        private var observations: [ObjectIdentifier: Entry] = [:]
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
            for entry in observations.values { entry.observation?.invalidate() }
            observations.removeAll()
            lastOffset.removeAll()
        }

        private func scan() {
            guard let window = host?.window else { return }
            // Prune entries whose scroll view is gone (popped page,
            // rotation branch swap) so a reused ObjectIdentifier
            // cannot block observing the new scroll view.
            for (id, entry) in observations where entry.scrollView == nil {
                entry.observation?.invalidate()
                observations[id] = nil
                lastOffset[id] = nil
            }
            var found: [UIScrollView] = []
            collect(in: window, into: &found)
            for scrollView in found {
                let id = ObjectIdentifier(scrollView)
                if let entry = observations[id] {
                    guard entry.scrollView !== scrollView else { continue }
                    entry.observation?.invalidate()
                    observations[id] = nil
                }
                lastOffset[id] = offset(of: scrollView)
                let entry = Entry(scrollView: scrollView)
                entry.observation = scrollView.observe(\.contentOffset, options: [.new]) { [weak self, weak scrollView] _, _ in
                    guard let self, let scrollView else { return }
                    self.handle(scrollView)
                }
                observations[id] = entry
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
            // Only the visible page drives the shrink. Retained
            // off-screen tabs, pages covered by a push, and sheets
            // still fire offset changes (layout, rotation, data
            // loads); counting them cancels the visible page's
            // deltas in the shared accumulator.
            guard enabled, scrollView.isOnScreenForChrome else { return }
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
