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
/// demo. Glass has two structures, swapped only at the split
/// animation's endpoints where their geometry coincides exactly:
/// at rest (and split-settled) independent clear interactive pieces
/// applied directly — one whole-bar capsule, or two circles plus
/// the account capsule — because on device segments merged in a
/// `GlassEffectContainer` read as a flat grey slab, the container's
/// merged rendering eating the edge refraction the un-merged pill
/// and music button have; during the split/collapse animation
/// only, the container's persistent segments, whose liquid neck
/// merging/detaching is the split morph. See `glassMorphActive`.
/// The menu card uses `FloatingGlassSurface` either way.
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
    /// Narrow chrome state, not the whole player: progress publishes
    /// every ~0.45s and rebuilt the glass bar mid-scroll.
    @ObservedObject private var playerChrome = PlayerChromeState.shared
    @Environment(\.openDestination) private var openDestination
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ObservedObject private var manager = MusicAccountManager.shared
    /// Identity space for the bar's glass segments inside their
    /// `GlassEffectContainer`, so each segment morphs liquidly
    /// between its frames during the split animation.
    @Namespace private var glassNamespace
    /// True only while the split/collapse animation runs: the
    /// glass layer is then the container's merging segments
    /// (liquid neck, flat face), swapped in/out at the
    /// animation's endpoints — where segment geometry coincides
    /// exactly with the resting pieces — so there is no jump
    /// and never two glass layers at once. At rest and
    /// split-settled the independent pieces carry the edge
    /// refraction the merged container eats on device.
    @State private var glassMorphActive = false
    /// Invalidates a pending morph-end swap when the split is
    /// reversed mid-animation; the morph layer then simply
    /// stays up through the reversal.
    @State private var glassMorphGeneration = 0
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
    /// The menu card exists only while open or animating: closed,
    /// it was a full glass surface (interactive, blurred content)
    /// sitting at opacity 0 over the bar, re-sampling the page
    /// behind it on every scroll frame. Mounted in `expand`
    /// before the delayed menu spring starts, unmounted after
    /// the close spring settles; the generation drops a stale
    /// unmount when the menu reopens first.
    @State private var menuMounted = false
    @State private var menuMountGeneration = 0
    /// Account order for the open menu, snapshotted when it opens:
    /// the current account first, the rest in their saved order.
    /// Snapshotting keeps rows from reshuffling mid-close after a
    /// switch; the next open re-sorts around the new current account.
    @State private var menuAccountIDs: [String] = []
    /// 1 = mini player visible, 0 = hidden while the menu is open.
    @State private var playerVisibility: CGFloat = 1
    /// The selection lens, ported from bilalgursen/liquid-glass
    /// GlassLens: ONE logical element that is the resting pill
    /// and the travelling clear lens, driven by the source's
    /// analytic springs stepped per frame — no SwiftUI
    /// animation transactions. It renders as two faces split
    /// by the labels (tinted clear glass below at rest, clear
    /// glass above while travelling, crossfaded by `press`; see
    /// `lensElement`) because native clear glass refracts
    /// whatever is under it even when fully settled.
    @StateObject private var lensModel: GlassLensModel
    /// Bar width from the last layout, for selection-change syncs
    /// that happen outside the geometry reader.
    @State private var barWidth: CGFloat = 0
    /// One touch drives the lens press/drag at a time.
    @State private var lensTouchActive = false
    /// A touch that started out vertical (scroll intent) never
    /// becomes a lens drag for the rest of that touch.
    @State private var lensTouchRejected = false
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
    init(selection: Binding<IOSTab>,
         onReselect: @escaping (IOSTab) -> Void = { _ in },
         isLandscape: Bool,
         transitionNamespace: Namespace.ID) {
        _selection = selection
        self.onReselect = onReselect
        self.isLandscape = isLandscape
        self.transitionNamespace = transitionNamespace
        let index = IOSTab.barItems.firstIndex { $0.tab == selection.wrappedValue } ?? 0
        _lensModel = StateObject(wrappedValue: GlassLensModel(selectedIndex: index))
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
                if menuMounted {
                    menu(width: width)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                        .padding(.trailing, horizontalInset)
                        .padding(.bottom, bottomMargin + barHeight + chromeGap)
                }
            }
            .onAppear {
                barWidth = width
                // The model's initial width is a full cell (it
                // cannot know the cell width at init); without
                // this first configure the resting pill stays
                // one full cell wide — 8pt too wide, spilling
                // past the track — until the first tab switch
                // syncs it. onChange(of: width) alone never
                // fires for the launch layout.
                lensModel.configure(cellWidth: tabCellWidth(width: width))
            }
            .onChange(of: width) { newWidth in
                barWidth = newWidth
                lensModel.configure(cellWidth: tabCellWidth(width: newWidth))
            }
        }
        .background {
            ScrollShrinkObserver(enabled: !isExpanded && !isLandscape && !playerChrome.showNowPlaying) { shrink in
                setMinimized(shrink)
            }
            .frame(width: 0, height: 0)
        }
        .onChange(of: selection) { tab in
            // A page switch lands on a fresh page top; a shrink
            // state earned scrolling the previous page must not
            // strand the bar folded there (pop-to-root and account
            // resets switch selection the same way).
            if minimize != 0 { setMinimized(false) }
            let index = IOSTab.barItems.firstIndex { $0.tab == tab } ?? 0
            lensModel.syncSelection(index,
                                    cellWidth: tabCellWidth(width: max(barWidth, 1)),
                                    slide: expansion < 0.5 && minimize < 0.5
                                        && !reduceMotion)
        }
        .onChange(of: isLandscape) { landscape in
            if landscape {
                isExpanded = false
                menuClosing = false
                glassMorphGeneration += 1
                glassMorphActive = false
                expansion = 0
                menuProgress = 0
                menuMountGeneration += 1
                menuMounted = false
                minimize = 0
                playerVisibility = 1
                // A press/drag interrupted by rotation never gets
                // its onEnded; reset the lens or the bar comes
                // back to portrait swollen.
                lensTouchActive = false
                lensTouchRejected = false
                lensModel.reset(cellWidth: tabCellWidth(width: max(barWidth, 1)))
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

    /// The bar's glass, in two structures swapped at the split
    /// animation's endpoints (see `glassMorphActive`): resting /
    /// split-settled independent pieces for edge refraction,
    /// container segments during the animation for the liquid
    /// neck. Content renders above the glass, never inside it —
    /// glass over the icons lenses them.
    private func bar(width: CGFloat, in size: CGSize) -> some View {
        let p = expansion
        let m = minimize
        let centerY = barCenterY(in: size)
        let profileX = horizontalInset + lerp(width - barHeight, (barHeight + barGap) * 2, p)
        let profileWidth = lerp(barHeight, width - (barHeight + barGap) * 2, p)
        // Tab-strip segment: the tabs' span at rest, one circle
        // when split. Its right edge touches the avatar segment
        // at rest, so the container merges them into the whole
        // bar — the same outline as the resting single capsule,
        // which is what makes the endpoint swap jump-free.
        let stripWidth = lerp(width - barHeight, barHeight, max(p, m))
        return ZStack {
            // Glass layer only, no content inside it — a clear
            // interactive piece over the icons acts as a lens and
            // magnified the selected tab vertically on device.
            // Icons, labels and the avatar render in the content
            // layer below, above every glass piece.
            if glassMorphActive {
                // Split/collapse animation only: persistent
                // segments in one container (spacing 6, the
                // source's BAR_GLASS_SPACING), merging into one
                // bar at rest and detaching liquidly when split —
                // the strip shrinks to the 均衡器 circle while
                // the 添加账户 circle grows out and the account
                // capsule detaches, the container's liquid neck
                // joining pieces within spacing of each other.
                // The merged face reads flat (no edge refraction)
                // on device, which is why this layer exists only
                // while the morph is moving. The container wraps
                // the same full-size coordinate space the pieces
                // are positioned in (explicit frame, so it cannot
                // collapse their layout).
                ZStack {
                    glassSegment("tabs", width: stripWidth)
                        .position(x: horizontalInset + stripWidth / 2, y: centerY)
                    glassSegment("addAccount", width: barHeight)
                        .scaleEffect(lerp(0.01, 1, fade(p, 0, 0.5)))
                        .opacity(fade(p, 0, 0.3))
                        .position(x: horizontalInset + barHeight + barGap + barHeight / 2,
                                  y: centerY)
                    // Scroll-shrunk, the avatar segment must be
                    // gone — the player stretches into its slot.
                    // Opacity alone did not remove it on device
                    // (the container kept rendering the piece
                    // over the player's next-track button), so
                    // scale it away like the add-account circle
                    // scales in. (Expand also zeroes `minimize`,
                    // so this only bites a morph reversed into
                    // a shrink.)
                    glassSegment("profile", width: profileWidth)
                        .scaleEffect(max(1 - m, 0.01))
                        .opacity(1 - m)
                        .position(x: profileX + profileWidth / 2, y: centerY)
                }
                .frame(width: size.width, height: size.height)
                .compatGlassContainer(spacing: 6)
            } else {
                // Resting / split-settled: ONE whole-bar capsule
                // at rest (avatar included, no separate avatar
                // circle), independent split pieces when split,
                // every piece clear interactive glass applied
                // directly (see `glassPiece`) — a single
                // un-merged piece refracts the page's text/covers
                // at its edge exactly like the selection pill and
                // the splash music button, which the container's
                // merged rendering ate on device even with
                // interactive on and no clip/shadow after the
                // glass. Scroll-shrinking folds the whole capsule
                // into the round tab button by width, same piece
                // throughout. The crossfades below only ever sit
                // at their endpoints (this layer is swapped out
                // for the whole animation), so no two glass
                // pieces ever show through each other.
                // Only the current endpoint's pieces are mounted.
                // This layer is swapped out for the whole split
                // animation, so it only ever renders at p = 0 or
                // p = 1; mounting the other endpoint's pieces at
                // opacity 0 kept three extra clear-glass surfaces
                // in the hierarchy, and glass does not reliably
                // honour opacity (the morph layer's profile
                // segment rendered through it on device) — every
                // mounted piece re-samples the scrolling page
                // behind the bar each frame, visible or not.
                if p < 0.5 {
                    glassPiece(Capsule(style: .continuous))
                        .frame(width: lerp(width, barHeight, m), height: barHeight)
                        .position(x: horizontalInset + lerp(width, barHeight, m) / 2, y: centerY)
                        .opacity(1 - fade(p, 0.05, 0.45))
                } else {
                    glassPiece(Circle())
                        .frame(width: barHeight, height: barHeight)
                        .position(x: horizontalInset + barHeight / 2, y: centerY)
                        .opacity(fade(p, 0.05, 0.45))
                    glassPiece(Circle())
                        .frame(width: barHeight, height: barHeight)
                        .position(x: horizontalInset + barHeight + barGap + barHeight / 2,
                                  y: centerY)
                        .opacity(fade(p, 0.05, 0.45))
                    glassPiece(Capsule(style: .continuous))
                        .frame(width: profileWidth, height: barHeight)
                        .position(x: profileX + profileWidth / 2, y: centerY)
                        .opacity(fade(p, 0.05, 0.45))
                }
            }

            // The selection element's resting face, BELOW the
            // content: the source's highlight sits behind the
            // labels and its front label layer is never refracted
            // at rest. A clear-glass element left above the labels
            // lenses them even at `press` 0 — on device the
            // selected icon stretched and its title smeared — so
            // the resting pill's glass sits under the labels,
            // refracting the page content behind the bar at its
            // edge (like the splash music button) while the
            // labels render crisp over it. Only the travelling
            // face (below) is glass over the labels.
            lensElement(width: width, centerY: centerY, aboveLabels: false)

            // Content layer: tabs, split circles and the account
            // button, at exactly their previous coordinates.
            barContent(width: width, profileX: profileX,
                       profileWidth: profileWidth, centerY: centerY)

            // The same element's travelling face, above the
            // content: pressed / travelling / dragged it is clear
            // glass refracting the labels under it. The two faces
            // share the model's geometry and crossfade by `press`
            // (resting face 1-press, glass face press), so the
            // morph is continuous and at rest no glass sits over
            // the labels at all.
            lensElement(width: width, centerY: centerY, aboveLabels: true)
        }
        .coordinateSpace(name: Self.barCoordinateSpace)
    }

    private static let barCoordinateSpace = "expandableTabBar"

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

    /// One bar glass piece: background only, no content inside
    /// it. The selection pill's exact recipe — clear interactive
    /// glass applied DIRECTLY, nothing after it. Routing through
    /// `FloatingGlassSurface` put clipShape and a black `.shadow`
    /// after the glassEffect; that shadow sits behind the clear
    /// glass and becomes part of the backdrop it samples, so the
    /// face read flat grey and its edge refracted its own shadow
    /// instead of the page's text and covers. No tint, unlike the
    /// pill: the pill needs the grey weight to stay visible over
    /// white, the whole bar tinted just reads thick.
    private func glassPiece<S: Shape>(_ shape: S) -> some View {
        // Non-interactive: refraction is clear glass's, press
        // deformation is interactive's — and interactive makes
        // this whole-bar surface re-sample its backdrop every
        // scroll frame on top of the player bar's clear glass
        // and the lens faces. The lens still deforms under the
        // finger; the bar itself never needed to.
        Color.clear
            .compatGlass(interactive: false, clear: true, in: shape)
            .allowsHitTesting(false)
    }

    /// One morph segment's glass piece: same direct clear
    /// interactive recipe as `glassPiece`, plus the stable
    /// container identity the system morphs between frames.
    /// Only rendered while `glassMorphActive`; below iOS 26 the
    /// container/ID are no-ops and the pieces simply move with
    /// their spring frames, still neck-free but jump-free.
    private func glassSegment(_ id: String, width: CGFloat) -> some View {
        Color.clear
            .frame(width: width, height: barHeight)
            .compatGlass(interactive: true, clear: true,
                         in: Capsule(style: .continuous))
            .compatGlassID(id, in: glassNamespace)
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

    /// The lens element's frame in bar coordinates, from the
    /// model's springs: centre/size swell by the source's
    /// TRAVEL_W +12 % / TRAVEL_H +35 % scaled by `press`, and
    /// the whole element scales by `bud` while glass that
    /// appeared under a held press grows/shrinks. Scroll-shrunk
    /// it folds into the round button.
    private func lensGeometry(width: CGFloat)
        -> (centerX: CGFloat, width: CGFloat, height: CGFloat,
            press: CGFloat, bud: CGFloat) {
        let cell = tabCellWidth(width: width)
        let p = min(max(lensModel.pressValue, -0.12), 1.15)
        let s = min(max(lensModel.budValue, 0), 1.15)
        let w = lensModel.widthUnits * cell * (1 + 0.12 * p) * s
        let h = lensModel.height * (1 + 0.35 * p) * s
        let centerX = horizontalInset + lensModel.centerUnits * cell
        return (lerp(centerX, horizontalInset + barHeight / 2, minimize),
                lerp(w, barHeight - 8, minimize),
                lerp(h, barHeight - 8, minimize),
                min(max(lensModel.pressValue, 0), 1), s)
    }

    /// The one selection element (source GlassLens), rendered
    /// as two faces of the same geometry split by the labels:
    /// `aboveLabels` false is the resting face — clear liquid
    /// glass under the labels, like the splash music button,
    /// so text and covers behind the bar bend at the pill's
    /// edge, with a light source-grey tint so the pill stays
    /// visible over bright/white content without reading as
    /// a thick slab. At rest (`press` 0) the selected icon
    /// and title render crisp and unrefracted over it, the
    /// way the source's highlight sits behind its front
    /// label layer.
    /// `aboveLabels` true is the travelling face — untinted
    /// clear glass over the labels, bending and magnifying
    /// them while pressed/travelling/dragged. The faces
    /// crossfade by `press` (resting 1-press, glass press):
    /// the resting face fades out as the glass opens, exactly the
    /// source's frost-to-clear morph, and no glass is over the
    /// labels once settled. Shadow follows the source's
    /// softness/offset (34/22 * OPTICS 0.9, unit =
    /// pillHeight / 80) but fades in with `press` only — a
    /// resting shadow thickened the pill's lower edge.
    private func lensElement(width: CGFloat, centerY: CGFloat,
                             aboveLabels: Bool) -> some View {
        let geo = lensGeometry(width: width)
        let pc = geo.press
        let unit = (barHeight - 8) / 80
        let faceOpacity = aboveLabels ? pc : 1 - pc
        return Group {
            // At rest the travelling face is opacity 0 and while
            // fully open the resting face is; an unmounted face
            // cannot re-sample the scrolling page behind the
            // bar. Insertion happens at faceOpacity ~0, so the
            // crossfade itself is unchanged.
            if faceOpacity > 0.001 {
            if aboveLabels {
                Color.clear
                    .compatGlass(interactive: true, clear: true,
                                 in: Capsule(style: .continuous))
            } else {
                // Resting face: clear interactive liquid glass
                // under the labels — the splash music button's
                // recipe — so the page behind the bar refracts
                // at the pill's edge. A light source-grey
                // (#404040) tint gives the face enough weight
                // to read over white/bright content (the
                // hairline-only pill vanished there) while
                // staying translucent; no stroke ring, the
                // glass rim is the edge. Shadow still fades in
                // with `press` only, so the resting pill does
                // not thicken at its lower edge.
                Color.clear
                    .compatGlass(
                        interactive: true,
                        tint: Color(white: 0.25).opacity(
                            colorScheme == .dark ? 0.10 : 0.12),
                        clear: true,
                        in: Capsule(style: .continuous))
            }
            }
        }
        // Shadow only while the glass is open: at rest it just
        // thickens the pill's lower edge.
        .shadow(color: .black.opacity(0.12 * pc),
                radius: 34 * 0.9 * lerp(0.6, 1, pc) * unit / 2,
                y: 22 * 0.9 * lerp(0.5, 1, pc) * unit)
        .frame(width: max(geo.width, 0), height: max(geo.height, 0))
        .position(x: geo.centerX, y: centerY)
        .opacity(faceOpacity
                 * (1 - fade(expansion, 0, 0.35))
                 * (geo.bud < 0.02 ? 0 : 1))
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    /// Press / drag / release, the source's pointer handling:
    /// press on the selected tab opens the lens in place at
    /// once; press on another tab held 100 ms (or dragged past
    /// 4pt) grows glass under the finger (`appear`), a quicker
    /// tap travels on release via the button's selection
    /// change; dragging follows the finger clamped to the
    /// first/last tab centres; release selects the nearest tab
    /// (selection changes only then, as in the source), or the
    /// held glass shrinks away if nothing was chosen. No
    /// haptics anywhere in the tab bar.
    private func lensGesture(index: Int, width: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 0,
                    coordinateSpace: .named(Self.barCoordinateSpace))
            .onChanged { value in
                guard expansion < 0.5, minimize < 0.5, !isExpanded,
                      !reduceMotion else { return }
                let cell = tabCellWidth(width: width)
                let xUnits = (value.location.x - horizontalInset) / cell
                if !lensTouchActive {
                    lensTouchActive = true
                    lensTouchRejected = false
                    let selected = IOSTab.barItems.firstIndex {
                        $0.tab == selection
                    } ?? 0
                    lensModel.pressDown(index: index, xUnits: xUnits,
                                        cellWidth: cell,
                                        selectedIndex: selected)
                } else if !lensTouchRejected {
                    if !lensModel.moved,
                       abs(value.translation.height) > 10,
                       abs(value.translation.height)
                           > abs(value.translation.width) {
                        // Vertical first: scroll intent. The
                        // source's pan-y cancels the pointer.
                        lensTouchRejected = true
                        _ = lensModel.pressUp(cancelled: true)
                    } else {
                        lensModel.pressMove(xUnits: xUnits, cellWidth: cell)
                    }
                }
            }
            .onEnded { _ in
                guard lensTouchActive else { return }
                lensTouchActive = false
                if lensTouchRejected {
                    lensTouchRejected = false
                    return
                }
                if lensModel.moved {
                    // Swallow the button tap this touch may
                    // still deliver; the drag decides.
                    suppressTapUntil = Date().addingTimeInterval(0.15)
                }
                if let index = lensModel.pressUp(cancelled: false) {
                    let tab = IOSTab.barItems[index].tab
                    if tab != selection { selection = tab }
                }
            }
    }

    private func tabs(width: CGFloat, centerY: CGFloat) -> some View {
        let geo = lensGeometry(width: width)
        return ForEach(Array(IOSTab.barItems.enumerated()), id: \.element.id) { index, item in
            let isSelected = selection == item.tab
            let stripOut = fade(expansion, 0, 0.35)
            Button {
                // Tail of a lens drag ending inside this button:
                // the drag already decided the selection.
                guard Date() >= suppressTapUntil else { return }
                if minimize > 0.5 {
                    // Scroll-shrunk, the round button is the
                    // selected tab: tapping it restores the bar
                    // and re-selects, so one tap from the bottom
                    // of a page still goes back to the top.
                    setMinimized(false)
                    onReselect(item.tab)
                } else if selection == item.tab {
                    onReselect(item.tab)
                } else {
                    // The source's click: selection changes on
                    // release and the lens slides from the old
                    // tab (onChange syncs the model). Its springs
                    // are stepped by display link with clamped
                    // dt, so a page mounting cannot eat the
                    // travel the way a SwiftUI transaction could.
                    selection = item.tab
                }
            } label: {
                TabLabel(icon: item.icon, title: item.title,
                         minimize: minimize, stripOut: stripOut,
                         isDark: colorScheme == .dark,
                         lensOffsetX: geo.centerX
                             - tabCenterX(index: index, width: width),
                         lensWidth: geo.width, lensHeight: geo.height,
                         lensVisible: geo.bud >= 0.02,
                         lensOpacity: 1 - fade(expansion, 0, 0.35))
                    .frame(width: tabCellWidth(width: width), height: barHeight)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .simultaneousGesture(lensGesture(index: index, width: width))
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
            ButtonHaptics.alwaysTap()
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
        menuMountGeneration += 1
        menuMounted = true
        // Current account first, the rest keep their saved order.
        menuAccountIDs = manager.accounts
            .sorted { ($0.id == manager.currentID ? 0 : 1)
                    < ($1.id == manager.currentID ? 0 : 1) }
            .map(\.id)
        beginGlassMorph {
            withAnimation(barSpring) {
                expansion = 1
                minimize = 0
            }
        }
        withAnimation(menuOpenSpring.delay(reduceMotion ? 0 : 0.03)) {
            menuProgress = 1
        }
        withAnimation(.easeOut(duration: reduceMotion ? 0.12 : 0.18)) {
            playerVisibility = 0
        }
    }

    private func collapse() {
        let wasExpanded = isExpanded
        isExpanded = false
        menuClosing = true
        withAnimation(menuCloseSpring) { menuProgress = 0 }
        menuMountGeneration += 1
        let mountGeneration = menuMountGeneration
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) {
            if mountGeneration == menuMountGeneration {
                menuMounted = false
            }
        }
        if wasExpanded || glassMorphActive {
            beginGlassMorph {
                withAnimation(barSpring) { expansion = 0 }
            }
        } else {
            withAnimation(barSpring) { expansion = 0 }
        }
        showPlayer()
    }

    /// Runs a split/collapse `expansion` animation on the
    /// container-morph glass layer, then swaps back to the
    /// refracting independent pieces once it settles. The
    /// morph layer goes up FIRST, at the current endpoint
    /// where its geometry coincides exactly with the resting
    /// pieces (merged segments = whole-bar outline at
    /// `expansion` 0; strip/add-account/profile pieces = the
    /// split pieces at 1), and the animation starts a runloop
    /// later so the freshly inserted segments render at that
    /// endpoint instead of snapping to the target. The swap
    /// back is timed past the bar spring's settle (response
    /// 0.37 / damping 0.65 is sub-pixel by ~0.6 s; no
    /// animation-completion API at the iOS 16 target), again
    /// at coincident geometry, so neither swap jumps and the
    /// two glass structures never coexist — no double image.
    /// Reversing mid-animation bumps the generation: the
    /// pending swap is dropped and the morph layer rides
    /// through the reversal to the other endpoint.
    private func beginGlassMorph(_ animate: @escaping () -> Void) {
        glassMorphGeneration += 1
        let generation = glassMorphGeneration
        let settle: TimeInterval = reduceMotion ? 0.25 : 0.7
        let finish = {
            DispatchQueue.main.asyncAfter(deadline: .now() + settle) {
                guard generation == glassMorphGeneration else { return }
                glassMorphActive = false
            }
        }
        if glassMorphActive {
            animate()
            finish()
        } else {
            glassMorphActive = true
            DispatchQueue.main.async {
                guard generation == glassMorphGeneration else { return }
                animate()
                finish()
            }
        }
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

// MARK: - Glass lens model (bilalgursen/liquid-glass GlassLens port)

/// Direct port of the demo source's lens state machine
/// (glass-lens.tsx + engine.ts SPRINGS/stepSpring, MIT): one
/// element whose centre/size (`mx`/`mw`/`mh`), openness
/// (`press`) and appear-scale (`bud`) are analytic damped
/// springs stepped per display frame with dt clamped to 1/30,
/// exactly as the engine steps them. Coordinates are tab units
/// horizontally (option centres at index + 0.5, option width
/// one unit minus the 8pt pill inset) and points vertically.
/// Springs: slide omega 14 / zeta 0.75, press omega 16 /
/// zeta 0.6, drag omega 40 / zeta 0.999. `open` is
/// pressed || traveling || apart, traveling ends within 6 %
/// of the target width, and the element settles back into the
/// resting pill only when every spring has settled — the
/// source's `stop()`. The WebGL optics (frost/refraction/
/// magnification by `press`) are the native clear glass's;
/// everything structural is the source's.
private final class GlassLensModel: NSObject, ObservableObject {
    private struct Spring {
        var x: Double
        var v: Double = 0
    }
    private struct Params {
        var omega: Double
        var zeta: Double
    }
    private static let slide = Params(omega: 14, zeta: 0.75)
    private static let pressSpring = Params(omega: 16, zeta: 0.6)
    private static let drag = Params(omega: 40, zeta: 0.999)
    /// Source HOLD / GRACE (ms): a press on another tab held
    /// this long grows glass under it; after release, a click
    /// choosing it must land within the grace or it shrinks.
    private static let holdSeconds = 0.1
    private static let graceSeconds = 0.08
    private static let pillHeight: Double = 54

    private var mx: Spring
    private var mw: Spring
    private var mh = Spring(x: GlassLensModel.pillHeight)
    private var press = Spring(x: 0)
    private var bud = Spring(x: 1)
    private var selectedIndex: Int
    private var targetIndex: Int
    private var targetWidth: Double = 1
    private var active = false
    private var pressed = false
    private var apart = false
    private var leaving = false
    private var dragX: Double?
    private var downX: Double = 0
    private(set) var moved = false
    private var holdWork: DispatchWorkItem?
    private var graceWork: DispatchWorkItem?
    private var link: CADisplayLink?
    private var lastTime: CFTimeInterval = 0

    var centerUnits: CGFloat { CGFloat(mx.x) }
    var widthUnits: CGFloat { CGFloat(mw.x) }
    var height: CGFloat { CGFloat(mh.x) }
    var pressValue: CGFloat { CGFloat(press.x) }
    var budValue: CGFloat { CGFloat(bud.x) }

    init(selectedIndex: Int) {
        self.selectedIndex = selectedIndex
        targetIndex = selectedIndex
        mx = Spring(x: Double(selectedIndex) + 0.5)
        mw = Spring(x: 1)
        super.init()
    }

    deinit {
        link?.invalidate()
        holdWork?.cancel()
        graceWork?.cancel()
    }

    private func optionWidth(cellWidth: CGFloat) -> Double {
        max(Double(cellWidth) - 8, 1) / max(Double(cellWidth), 1)
    }

    private func place(index: Int, cellWidth: CGFloat) {
        mx = Spring(x: Double(index) + 0.5)
        mw = Spring(x: optionWidth(cellWidth: cellWidth))
        mh = Spring(x: Self.pillHeight)
        targetIndex = index
        targetWidth = mw.x
    }

    /// Layout arrived/changed: at rest the element sits exactly
    /// on the selected option.
    func configure(cellWidth: CGFloat) {
        guard !active else { return }
        place(index: selectedIndex, cellWidth: cellWidth)
        objectWillChange.send()
    }

    func reset(cellWidth: CGFloat) {
        holdWork?.cancel()
        graceWork?.cancel()
        pressed = false
        dragX = nil
        stop(cellWidth: cellWidth)
    }

    /// Source `stop()`: back to the flat resting pill.
    private func stop(cellWidth: CGFloat? = nil) {
        active = false
        press = Spring(x: 0)
        bud = Spring(x: 1)
        apart = false
        leaving = false
        if let cellWidth {
            place(index: selectedIndex, cellWidth: cellWidth)
        } else {
            mx = Spring(x: Double(targetIndex) + 0.5)
            mw = Spring(x: targetWidth)
            mh = Spring(x: Self.pillHeight)
        }
        link?.invalidate()
        link = nil
        objectWillChange.send()
    }

    private func start(cellWidth: CGFloat) {
        guard !active else { return }
        place(index: selectedIndex, cellWidth: cellWidth)
        active = true
    }

    /// Selection changed (tap click, drag release, external):
    /// source `sync(true)` — slide from wherever the element
    /// is; glass apart from the selection becomes its lens and
    /// settles on the new tab.
    func syncSelection(_ index: Int, cellWidth: CGFloat, slide: Bool) {
        let old = selectedIndex
        selectedIndex = index
        if apart || leaving {
            apart = false
            leaving = false
            graceWork?.cancel()
            graceWork = nil
        }
        guard slide else {
            targetIndex = index
            stop(cellWidth: cellWidth)
            return
        }
        if !active {
            place(index: old, cellWidth: cellWidth)
            active = true
        }
        targetIndex = index
        targetWidth = optionWidth(cellWidth: cellWidth)
        wake()
    }

    func pressDown(index: Int, xUnits: CGFloat, cellWidth: CGFloat,
                   selectedIndex: Int) {
        if leaving { stop(cellWidth: cellWidth) }
        graceWork?.cancel()
        graceWork = nil
        self.selectedIndex = selectedIndex
        pressed = true
        moved = false
        downX = Double(xUnits)
        // On another tab, a quick click travels on release;
        // held or dragged, glass appears under the press. On
        // the selected tab the lens opens in place at once.
        if index != selectedIndex && !active {
            let work = DispatchWorkItem { [weak self] in
                self?.appear(cellWidth: cellWidth)
            }
            holdWork = work
            DispatchQueue.main.asyncAfter(
                deadline: .now() + Self.holdSeconds, execute: work)
        } else {
            start(cellWidth: cellWidth)
        }
        wake()
    }

    /// Glass grows out of the press, whole and already clear:
    /// bud 0 -> 1, press pinned open, apart from the selection.
    private func appear(cellWidth: CGFloat) {
        holdWork = nil
        guard pressed, !active else { return }
        let x = dragX ?? downX
        let near = nearestIndex(x)
        mx = Spring(x: min(max(x, 0.5), 2.5))
        mw = Spring(x: optionWidth(cellWidth: cellWidth))
        mh = Spring(x: Self.pillHeight)
        targetIndex = near
        targetWidth = mw.x
        bud = Spring(x: 0)
        press = Spring(x: 1)
        apart = true
        active = true
        dragX = x
        wake()
    }

    func pressMove(xUnits: CGFloat, cellWidth: CGFloat) {
        guard pressed else { return }
        let x = Double(xUnits)
        if !moved && abs(x - downX) * Double(cellWidth) < 4 { return }
        moved = true
        dragX = x
        if holdWork != nil {
            holdWork?.cancel()
            holdWork = nil
            appear(cellWidth: cellWidth)
        }
        wake()
    }

    /// Release. Returns the tab index to select when a drag
    /// ends over another tab (the source clicks it then);
    /// held glass that chose nothing shrinks after the grace.
    func pressUp(cancelled: Bool) -> Int? {
        holdWork?.cancel()
        holdWork = nil
        pressed = false
        var select: Int?
        if moved, let dragX, !cancelled {
            let near = nearestIndex(dragX)
            if near != selectedIndex {
                select = near
            } else {
                apart = false
            }
        }
        if apart {
            if cancelled {
                leave()
            } else {
                let work = DispatchWorkItem { [weak self] in
                    self?.leave()
                }
                graceWork = work
                DispatchQueue.main.asyncAfter(
                    deadline: .now() + Self.graceSeconds, execute: work)
            }
        }
        dragX = nil
        wake()
        return select
    }

    private func leave() {
        graceWork = nil
        guard apart, !pressed else { return }
        leaving = true
        wake()
    }

    private func nearestIndex(_ x: Double) -> Int {
        min(max(Int((x - 0.5).rounded()), 0), 2)
    }

    // MARK: Spring stepping (engine stepSpring, verbatim maths)

    private func stepSpring(_ s: inout Spring, target: Double,
                            _ p: Params, dt: Double) -> Bool {
        let d = s.x - target
        if p.zeta > 0.9995 {
            let b = s.v + p.omega * d
            let e = exp(-p.omega * dt)
            s.x = target + (d + b * dt) * e
            s.v = (s.v - p.omega * b * dt) * e
        } else {
            let wd = p.omega * sqrt(1 - p.zeta * p.zeta)
            let b = (s.v + p.zeta * p.omega * d) / wd
            let e = exp(-p.zeta * p.omega * dt)
            let cos = cos(wd * dt)
            let sin = sin(wd * dt)
            let x = (d * cos + b * sin) * e
            s.x = target + x
            s.v = e * wd * (b * cos - d * sin) - p.zeta * p.omega * x
        }
        let scale = max(1, abs(target))
        let settled = abs(s.x - target) < 5e-4 * scale
            && abs(s.v) < 0.005 * scale
        if settled {
            s.x = target
            s.v = 0
        }
        return !settled
    }

    private func wake() {
        guard active, link == nil else {
            if active { objectWillChange.send() }
            return
        }
        lastTime = 0
        let link = CADisplayLink(target: self, selector: #selector(tick(_:)))
        link.add(to: .main, forMode: .common)
        self.link = link
        objectWillChange.send()
    }

    @objc private func tick(_ link: CADisplayLink) {
        let dt = lastTime == 0 ? 1.0 / 60
            : min(link.timestamp - lastTime, 1.0 / 30)
        lastTime = link.timestamp
        guard active else {
            link.invalidate()
            self.link = nil
            return
        }
        let dragging = dragX != nil
        let goalX: Double
        if dragging {
            goalX = min(max(dragX ?? mx.x, 0.5), 2.5)
        } else if apart {
            goalX = mx.x
        } else {
            goalX = Double(targetIndex) + 0.5
        }
        let spring = dragging ? Self.drag : Self.slide
        let a = stepSpring(&mx, target: goalX, spring, dt: dt)
        let c = stepSpring(&mw, target: targetWidth, spring, dt: dt)
        let d = stepSpring(&mh, target: Self.pillHeight, spring, dt: dt)
        let traveling = !dragging
            && abs(mx.x - goalX) > targetWidth * 0.06
        let open = pressed || traveling || apart
        let e = stepSpring(&press, target: open ? 1 : 0,
                           Self.pressSpring, dt: dt)
        let g = stepSpring(&bud, target: leaving ? 0 : 1,
                           Self.pressSpring, dt: dt)
        if leaving && bud.x < 0.02 {
            stop()
            return
        }
        let moving = a || c || d || e || g
        if !moving && !apart {
            if pressed {
                // Held open and settled: pause the link until
                // the release/move wakes it again.
                link.invalidate()
                self.link = nil
                objectWillChange.send()
            } else {
                stop()
            }
            return
        }
        objectWillChange.send()
    }
}

/// One tab's icon + title. The source cuts the selected
/// colour to the lens's shape — it does not fade: the base
/// label is always the unselected colour (pure black on
/// light, pure white on dark) and a red copy is masked by
/// the lens element's exact capsule, so the red edge travels
/// with the glass. No self-scaling: magnification while
/// travelling is the clear-glass face above refracting this
/// label; at rest that face is fully faded out and the grey
/// resting face sits below, so the label stays crisp.
private struct TabLabel: View {
    var icon: String
    var title: LocalizedStringKey
    var minimize: CGFloat
    var stripOut: CGFloat
    var isDark: Bool
    /// Lens capsule centre relative to this tab's centre, and
    /// its size, in bar points.
    var lensOffsetX: CGFloat
    var lensWidth: CGFloat
    var lensHeight: CGFloat
    var lensVisible: Bool
    var lensOpacity: CGFloat

    var body: some View {
        ZStack {
            label(color: isDark ? .white : .black)
            if lensVisible {
                label(color: .red)
                    .mask {
                        Capsule(style: .continuous)
                            .frame(width: max(lensWidth, 0),
                                   height: max(lensHeight, 0))
                            .offset(x: lensOffsetX)
                    }
                    .opacity(lensOpacity)
                    .accessibilityHidden(true)
            }
        }
    }

    private func label(color: Color) -> some View {
        // The layout height collapses with `minimize`, not just
        // opacity — otherwise the invisible label keeps pushing
        // the icon above the shrunk circle's centre.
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
        .foregroundStyle(color)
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
        /// `isOnScreenForChrome` walks the ancestor and view
        /// controller chains; doing that on every contentOffset
        /// frame of a scroll is main-thread work per frame for a
        /// verdict that only changes on navigation. Cache it
        /// briefly per scroll view.
        private var onScreenCache: [ObjectIdentifier: (verdict: Bool, at: Date)] = [:]
        private var accumulated: CGFloat = 0
        /// Last offset change seen; `scan` defers while a scroll
        /// is moving so discovery never lands mid-fling.
        private var lastOffsetChangeAt = Date.distantPast

        func attach(to view: UIView) {
            host = view
            // 0.4s full-window scans hitched scrolling; new scroll
            // views only appear on navigation, 3s discovery is
            // plenty and the pruned walk below is cheap. The
            // scan itself also skips while a scroll is moving
            // (see `scan`), so it never lands mid-fling.
            timer = Timer.scheduledTimer(withTimeInterval: 3.0, repeats: true) { [weak self] _ in
                self?.scan()
            }
            scan()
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
            // Mid-scroll discovery is a periodic hitch; the next
            // timer tick picks new scroll views up once still.
            guard Date().timeIntervalSince(lastOffsetChangeAt) > 0.4 else { return }
            // Prune entries whose scroll view is gone (popped page,
            // rotation branch swap) so a reused ObjectIdentifier
            // cannot block observing the new scroll view.
            for (id, entry) in observations where entry.scrollView == nil {
                entry.observation?.invalidate()
                observations[id] = nil
                lastOffset[id] = nil
                onScreenCache[id] = nil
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
                if let scrollView = subview as? UIScrollView, !(scrollView is UITextView) {
                    if scrollView.bounds.height > 400,
                       scrollView.contentSize.height > scrollView.bounds.height + 40,
                       scrollView.contentSize.width <= scrollView.bounds.width + 40 {
                        found.append(scrollView)
                    }
                    // Never walk a scroll view's content: retained tab
                    // pages hold thousands of cell subviews, and
                    // recursing through them on every scan was a
                    // periodic main-thread hitch while scrolling.
                    // Qualifying page scroll views sit in the
                    // navigation hierarchy above their content.
                    continue
                }
                // Page containers are near-full-height; small leaf
                // subtrees cannot contain a >400pt scroll view.
                guard subview.bounds.height > 400 else { continue }
                collect(in: subview, into: &found)
            }
        }

        private func isOnScreen(_ scrollView: UIScrollView, id: ObjectIdentifier) -> Bool {
            if let cached = onScreenCache[id],
               Date().timeIntervalSince(cached.at) < 0.5 {
                return cached.verdict
            }
            let verdict = scrollView.isOnScreenForChrome
            onScreenCache[id] = (verdict, Date())
            return verdict
        }

        private func offset(of scrollView: UIScrollView) -> CGFloat {
            scrollView.contentOffset.y + scrollView.adjustedContentInset.top
        }

        private func handle(_ scrollView: UIScrollView) {
            let id = ObjectIdentifier(scrollView)
            let current = offset(of: scrollView)
            let delta = current - (lastOffset[id] ?? current)
            lastOffset[id] = current
            if delta != 0 { lastOffsetChangeAt = Date() }
            // Only the visible page drives the shrink. Retained
            // off-screen tabs, pages covered by a push, and sheets
            // still fire offset changes (layout, rotation, data
            // loads); counting them cancels the visible page's
            // deltas in the shared accumulator.
            guard enabled, isOnScreen(scrollView, id: id) else { return }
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
