// SPDX-License-Identifier: GPL-3.0-only
#if os(iOS)
import SwiftUI

/// 3D Cover Flow carousel for the player page (portrait song page and the
/// landscape artwork column), built on Coda 0.1.5's Cover Flow
/// (`Sources/Coda/Features/Shared/CoverFlowView.swift` and
/// `CoverFlowFlip.swift`, AGPL-3.0, github.com/Wow-CaiCai/Coda).
///
/// Copied from Coda, with only the player adaptations noted inline:
/// - `CoverFlowGeometry`: Coda's slot layout, Y-axis turn, dimming and
///   visible window. The player fixes the cover side to the flow size
///   (`bigSize * 0.86`), centres the row in the frame (no caption below),
///   uses an 82pt drag step (the demo's sensitivity) instead of
///   `side * 0.42`, and shortens the reflection so it fits the fixed height.
/// - `CoverFlowMotion` / `CoverFlowTicker`: the haptic tick as covers pass
///   the centre, verbatim.
/// - `CoverFlowReflection`: the floor shading, verbatim.
/// - The stage: Coda's `CoverFlowStage` rendering (projectionEffect +
///   offset + zIndex + dimming overlay), without the caption and the corner
///   play button, which the player page already has elsewhere.
/// Not used: `CoverFlowFlip` (turns between library rows),
/// `PhoneCoverFlow` (the landscape library host) and `CoverFlowPlayback`
/// (album/playlist play) — the player plays queue tracks, not cards.
///
/// Player behaviour (unchanged from the demo the user approved):
/// - Dragging flips through covers and only *selects* — it never starts
///   playback. A normal drag moves about 82pt per cover; a light flick
///   carries ~4-5 covers and a hard flick ~10.
/// - Tapping the centre cover (or the transport play button, wired by the
///   host) plays the selected song; the carousel then morphs into the flat
///   big cover (no tilt, no reflection).
/// - Tapping the big cover, or swiping left/right on it, pauses and morphs
///   back to the carousel.
/// The morph is a single view whose properties animate with `isBig`: the
/// centre cover scales up to the big size while the side covers and the
/// reflection fade out, so there is no view swap and no jump.

// MARK: - CoverFlowGeometry (Coda 0.1.5, player-adapted)

/// Where each cover stands, in multiples of the cover's side.
/// After the classic Cover Flow: the centered cover faces the viewer, the rest
/// turn towards it and overlap. Interpolating one slot in between keeps every
/// position continuous while the row is dragged.
/// (Coda's comment and code; the player init below is the only addition.)
private struct CoverFlowGeometry: Equatable {
    private static let sideAngle: Double = 66
    private static let sideScale: CGFloat = 0.9
    private static let firstGap: CGFloat = 0.62
    private static let step: CGFloat = 0.25
    private static let perspective: CGFloat = 0.24

    let side: CGFloat
    let center: CGPoint
    /// Covers that can be seen on each side of the centered one.
    let reach: Int
    /// The finger's travel that moves the row by one cover.
    /// Coda: `side * 0.42`. Player: 82pt, the demo's sensitivity.
    let dragStep: CGFloat
    /// Height of the reflection below a cover, as a fraction of `side`.
    /// Coda: 0.42. Player: 0.12, so it fits the player's fixed height.
    let reflectionRatio: CGFloat

    /// Coda's sizing: the side from the view, the centre leaving room for
    /// the caption below the row.
    init(size: CGSize) {
        let side = max(60, min(size.height * 0.66, size.width * 0.46))
        self.init(size: size, side: side,
                  center: CGPoint(x: size.width / 2, y: max(side / 2 + 8, size.height * 0.46)),
                  dragStep: side * 0.42, reflectionRatio: 0.42)
    }

    /// Player sizing: the flow cover size and the frame centre, so the flow
    /// and the flat big cover share one frame and no caption is reserved.
    init(size: CGSize, side: CGFloat, center: CGPoint, dragStep: CGFloat, reflectionRatio: CGFloat) {
        self.side = side
        self.center = center
        self.dragStep = dragStep
        self.reflectionRatio = reflectionRatio
        let slots = (size.width / 2 / side - Self.firstGap) / Self.step
        self.reach = max(2, Int(slots.rounded(.up)) + 2)
    }

    func x(_ distance: CGFloat) -> CGFloat {
        let near = min(1, max(-1, distance))
        return (near * Self.firstGap + (distance - near) * Self.step) * side
    }

    func dimming(_ distance: CGFloat) -> Double {
        let distance = abs(distance)
        return Double(min(0.6, min(1, distance) * 0.16 + max(0, distance - 1) * 0.05))
    }

    /// The turn about the cover's own center; the reflection below it follows.
    /// `flip` turns the centered cover further: ±1 is edge-on, ±2 its back.
    /// (The player never flips; kept verbatim from Coda.)
    func pose(_ distance: CGFloat, flip: CGFloat = 0) -> CATransform3D {
        let near = min(1, max(-1, distance))
        let centered = 1 - abs(near)
        // Like the iPod's, the turning cover comes a little closer.
        let lift = 1 + 0.12 * abs(sin(flip * .pi / 2)) * centered
        let scale = (1 - abs(near) * (1 - Self.sideScale)) * lift
        let angle = Double(flip * centered) * 90 - Double(near) * Self.sideAngle
        var turn = CATransform3DIdentity
        turn.m34 = -Self.perspective / side
        turn = CATransform3DRotate(turn, angle * .pi / 180, 0, 1, 0)
        return CATransform3DScale(turn, scale, scale, 1)
    }

    /// The same turn for a view drawn from its top left corner.
    func transform(_ distance: CGFloat) -> CATransform3D {
        let toOrigin = CATransform3DMakeTranslation(-side / 2, -side / 2, 0)
        let back = CATransform3DMakeTranslation(side / 2, side / 2, 0)
        return CATransform3DConcat(CATransform3DConcat(toOrigin, pose(distance)), back)
    }

    /// The covers worth drawing around `position`.
    func visible(around position: CGFloat, count: Int) -> Range<Int> {
        guard count > 0 else { return 0..<0 }
        let middle = min(count - 1, max(0, Int(position.rounded())))
        return max(0, middle - reach)..<min(count, middle + reach + 1)
    }
}

// MARK: - CoverFlowMotion / CoverFlowTicker (Coda 0.1.5, verbatim)

/// What the row shows this frame; a new touch takes over from here.
private final class CoverFlowMotion {
    var presented: CGFloat = 0
    var target: CGFloat = 0
    private var ticker = CoverFlowTicker()
    /// Made on first use; SwiftUI builds and drops many of these.
    private lazy var feedback = UISelectionFeedbackGenerator()
    private var lastTick: CFTimeInterval = 0

    func jump(to position: CGFloat) {
        presented = position
        target = position
    }

    /// Nothing is felt when the row is merely laid out.
    func rest(at position: CGFloat) {
        jump(to: position)
        ticker.index = Int(position.rounded())
    }

    /// The row as drawn this frame, under the finger or coasting.
    func show(_ position: CGFloat, count: Int) {
        presented = position
        tick(count: count)
    }

    func tick(count: Int) {
        guard ticker.passes(presented, count: count) else { return }
        // A fast coast keeps single clicks apart instead of one long buzz.
        let now = CACurrentMediaTime()
        guard now - lastTick > 0.035 else { return }
        lastTick = now
        DispatchQueue.main.async { [self] in
            feedback.selectionChanged()
            feedback.prepare()
        }
    }

    @MainActor func prepareFeedback() {
        feedback.prepare()
    }
}

/// Tells when a cover passes the center. A finger resting between two covers does not repeat it.
private struct CoverFlowTicker {
    var index = 0

    mutating func passes(_ position: CGFloat, count: Int) -> Bool {
        guard count > 0, abs(position - CGFloat(index)) > 0.55 else { return false }
        let next = min(count - 1, max(0, Int(position.rounded())))
        guard next != index else { return false }
        index = next
        return true
    }
}

// MARK: - CoverFlowReflection (Coda 0.1.5, verbatim)

/// The floor's shading, shared by the live row and its turning picture.
/// Internal (not private) so the player pages can reuse the same floor
/// colour behind the Cover Flow.
enum CoverFlowReflection {
    static let stops: [(opacity: Double, location: Double)] = [(0.55, 0), (0.9, 0.55), (1, 1)]

    /// Black in dark mode, white in light.
    static func floor(_ scheme: ColorScheme) -> CGFloat { scheme == .dark ? 0 : 1 }

    /// A cover still loading, a step off the floor.
    static func placeholder(floor: CGFloat) -> CGFloat { floor < 0.5 ? 0.14 : 0.88 }
}

// MARK: - CoverFlowCarousel (player host API, Coda-based internals)

struct CoverFlowCarousel: View {
    let tracks: [Track]
    @Binding var selectedIndex: Int
    let currentTrackID: Int?
    /// The track actually playing, if any. The flow only shows the
    /// main queue — a play-next song that isn't in the queue has no
    /// slot in it — but the flat big cover must still show the song
    /// that's actually playing, so the carousel needs the track
    /// itself (not just its id) to draw and publish it.
    let currentTrack: Track?
    /// The track the flow lands on when it (re)mounts: the cover the
    /// user browsed to before leaving, or nil to fall back to the
    /// playing track. Resolved by id against this snapshot, so a queue
    /// reorder between the host's last render and the mount cannot
    /// land on another song. The host only passes a browsed cover
    /// while the playing song is still the one that was playing when
    /// it was picked; if the song changed meanwhile, the host passes
    /// the playing track instead.
    let restoreTrackID: Int?
    let currentArtworkImage: PlatformImage?
    /// Track id the currentArtworkImage was actually loaded for. The
    /// parent loads artwork asynchronously, so currentArtworkImage can
    /// still be the previous song's cover when currentTrackID changes;
    /// a cover only uses it when the ids match, otherwise it falls
    /// through to its own cached image.
    let currentArtworkTrackID: Int?
    /// Size of the flat big cover; the carousel is this tall.
    let bigSize: CGFloat
    /// True while the selected song is playing (flat big cover).
    let isBig: Bool
    /// Tap on the centre cover while in flow mode (play that cover).
    /// Carries the tapped cover itself: the carousel verified it is the
    /// centred one, so the host plays exactly this track instead of
    /// re-deriving it from an index. An index is only meaningful
    /// against the carousel's own `tracks` snapshot, and the host reads
    /// a fresh `player.activeQueue` at tap time — after any reorder,
    /// shuffle toggle or queue edit between the carousel's last render
    /// and the tap, the same number points at a different song in the
    /// two arrays, so tapping cover A played song B (and vice versa).
    /// Passing the Track object removes the mapping entirely.
    var onCenterTap: (Track) -> Void = { _ in }
    /// The carousel's centred track, published to the host whenever the
    /// selection resolves — by drag, settle, tap, track change or queue
    /// change. Carries the Track itself, resolved against the carousel's
    /// own `tracks` snapshot: the host must never re-derive the selected
    /// track from `selectedIndex` against a fresh `player.activeQueue`,
    /// because after any reorder, shuffle toggle or queue edit between
    /// the carousel's last render and the lookup, the same number points
    /// at a different song in the two arrays — the song played right,
    /// but the centre cover (and title, backdrop, mini bar) showed
    /// another. The host guards on id, so repeated publishes are free.
    var onSelectedTrackChange: (Track) -> Void = { _ in }
    /// Tap on the big cover, or a horizontal swipe on it (pause + return).
    var onDismissBigCover: () -> Void = {}

    /// Continuous carousel position in cover units; `selectedIndex` is the
    /// snapped integer. During a drag this follows the finger; on release
    /// it springs to the snapped index. (Coda's `position`.)
    @State private var position: CGFloat
    /// Horizontal drag offset of the big cover (dismiss swipe); damped.
    @State private var bigCoverDragOffset: CGFloat = 0
    @State private var motion = CoverFlowMotion()
    @GestureState private var isTouching = false
    @State private var isDragging = false
    @State private var dragOrigin: CGFloat?
    /// The drag's direction, decided once from its overall travel
    /// (see dragGesture): a downward swipe dismisses the player
    /// page and must never flip covers; only a predominantly
    /// horizontal drag flips. Nil until one direction clearly wins.
    @State private var dragAxis: DragAxis?
    /// The finger's horizontal position when the drag latched
    /// horizontal: the row follows movement after this point, so a
    /// drag that starts down and curves sideways never jumps.
    @State private var dragHorizontalBaseline: CGFloat = 0
    /// The track the flow last centred on, by id (see
    /// syncSelectionToQueueChange).
    @State private var lastSelectedTrackID: Int?
    /// Where the drag started, so a flick never carries further than
    /// `maxFlingCovers` from there.
    @State private var dragStartPosition: CGFloat = 0
    /// Set when the playing song changes while the user's finger is
    /// down on the row: the drag's own publishes are for a cover
    /// picked under the old song, so they must not overwrite the
    /// playing song (and must not re-anchor the stale cover to the
    /// new song — the restore would then land on it forever). The
    /// row re-syncs to the new song when the drag ends instead.
    @State private var songChangedWhileDragging = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme

    /// Flow cover size (Coda's `side`): the big cover shrunk, so the flow
    /// and the big cover share one frame.
    private let flowScale: CGFloat = 0.86
    /// Player drag sensitivity (see geometry): 82pt per cover.
    private let dragPointsPerCover: CGFloat = 82
    /// A flick never carries further than this many covers from where the
    /// drag started.
    private let maxFlingCovers: CGFloat = 10

    /// Which way a drag is going, decided once per drag from its
    /// overall travel (see dragGesture).
    private enum DragAxis { case horizontal, vertical }

    init(
        tracks: [Track],
        selectedIndex: Binding<Int>,
        currentTrackID: Int?,
        currentTrack: Track? = nil,
        restoreTrackID: Int? = nil,
        currentArtworkImage: PlatformImage?,
        currentArtworkTrackID: Int? = nil,
        bigSize: CGFloat,
        isBig: Bool,
        onCenterTap: @escaping (Track) -> Void = { _ in },
        onSelectedTrackChange: @escaping (Track) -> Void = { _ in },
        onDismissBigCover: @escaping () -> Void = {}
    ) {
        self.tracks = tracks
        self._selectedIndex = selectedIndex
        self.currentTrackID = currentTrackID
        self.currentTrack = currentTrack
        self.restoreTrackID = restoreTrackID
        self.currentArtworkImage = currentArtworkImage
        self.currentArtworkTrackID = currentArtworkTrackID
        self.bigSize = bigSize
        self.isBig = isBig
        self.onCenterTap = onCenterTap
        self.onSelectedTrackChange = onSelectedTrackChange
        self.onDismissBigCover = onDismissBigCover
        let clamped: Int
        if let restoreID = restoreTrackID, let index = tracks.firstIndex(where: { $0.id == restoreID }) {
            // Start centred on the cover the user browsed to before
            // leaving, not on the playing track.
            clamped = index
        } else if let id = currentTrackID, let index = tracks.firstIndex(where: { $0.id == id }) {
            // No restore target (or it left the queue): start centred
            // on the playing track, not on the binding's initial value.
            clamped = index
        } else {
            clamped = tracks.isEmpty ? 0 : max(0, min(selectedIndex.wrappedValue, tracks.count - 1))
        }
        self._position = State(initialValue: CGFloat(clamped))
    }

    /// Coda's geometry, sized for the player: the flow side, the frame
    /// centre, the 82pt drag step and the short reflection.
    private func geometry(for size: CGSize) -> CoverFlowGeometry {
        CoverFlowGeometry(size: size, side: bigSize * flowScale,
                          center: CGPoint(x: size.width / 2, y: size.height / 2),
                          dragStep: dragPointsPerCover, reflectionRatio: 0.12)
    }

    /// Black in dark mode, white in light. (Coda's floor; the player draws
    /// no solid background, it only shades the side covers.)
    private var floor: CGFloat { CoverFlowReflection.floor(colorScheme) }

    /// True while a song is playing that has no slot in the flow: a
    /// play-next song that isn't in the main queue. The flow row still
    /// shows only the queue, but the flat big cover, the title, the
    /// backdrop and the mini bar must follow the song that's actually
    /// playing, not the queue cover underneath it.
    private var playingTrackMissing: Bool {
        guard let id = currentTrackID else { return false }
        return !tracks.contains(where: { $0.id == id })
    }

    private var morphAnimation: Animation? {
        reduceMotion ? nil : .spring(response: 0.55, dampingFraction: 0.8)
    }

    private var lastIndex: CGFloat { CGFloat(max(0, tracks.count - 1)) }

    var body: some View {
        GeometryReader { proxy in
            let geometry = geometry(for: proxy.size)
            ZStack(alignment: .topLeading) {
                if tracks.isEmpty {
                    coverPlaceholder
                } else {
                    CoverFlowPlayerStage(position: position, tracks: tracks, geometry: geometry,
                                        motion: motion, floor: floor, bigSize: bigSize, isBig: isBig,
                                        currentTrackID: currentTrackID,
                                        currentTrack: currentTrack,
                                        playingTrackMissing: playingTrackMissing,
                                        currentArtworkImage: currentArtworkImage,
                                        currentArtworkTrackID: currentArtworkTrackID,
                                        onTap: tap)
                }
            }
            .frame(width: proxy.size.width, height: bigSize)
            .offset(x: isBig ? bigCoverDragOffset * 0.35 : 0)
            .scaleEffect(isBig && bigCoverDragOffset != 0 ? 0.98 : 1)
            .contentShape(Rectangle())
            .gesture(dragGesture(geometry))
            .animation(morphAnimation, value: isBig)
            .onAppear { place() }
            .onChange(of: isTouching) { touching in
                // A cancelled touch never reports its end. Settle on the
                // nearest cover (Coda), without the flick's ±10 cap — a
                // long slow drag must not snap back when it is cut off.
                guard !touching, dragOrigin != nil else { return }
                DispatchQueue.main.async {
                    guard dragOrigin != nil else { return }
                    dragOrigin = nil
                    dragAxis = nil
                    dragHorizontalBaseline = 0
                    // onEnded never ran, so clear the dragging flag
                    // here too — otherwise the selectedIndex onChange
                    // below keeps refusing host-driven moves.
                    isDragging = false
                    if songChangedWhileDragging {
                        songChangedWhileDragging = false
                        syncSelectionToCurrentTrack()
                    } else {
                        move(to: motion.presented.rounded())
                    }
                }
            }
            .onChange(of: selectedIndex) { newIndex in
                // Publish the centred track first (belt and braces:
                // the setters below already emit, but an outside write
                // to the binding must not leave the host showing a
                // track resolved from a stale number either).
                emitSelectedTrack()
                // The host moved the selection (track change, queue jump);
                // spring the row there. Guarded while dragging, so a drag
                // never fights itself through the binding.
                guard !isDragging, tracks.indices.contains(newIndex) else { return }
                // Compare against the spring's target, not the row's
                // current spot: mid-flight the row can pass near the
                // new index on its way to a different cover, and the
                // old check read that as "already there" and skipped
                // the correction — the row then landed on the wrong
                // cover while the selection pointed at another song.
                guard newIndex != Int(motion.target.rounded()) else { return }
                move(to: CGFloat(newIndex))
            }
            // The selection is derived from the visual centre, not the
            // other way round: whatever moved `position` (drag, settle,
            // place, clamp), the binding follows it, so the transport
            // play button — which reads the binding — always plays the
            // cover on screen. `publish` no-ops when already equal, and
            // the selectedIndex onChange above returns early in that
            // case, so this cannot loop.
            .onChange(of: position) { newPosition in publish(newPosition) }
            .onChange(of: currentTrackID) { _ in
                // A song change mid-drag is the one case the
                // selectedIndex onChange below cannot fix: its
                // `guard !isDragging` swallows the correction, and
                // the drag's own publishes then put the stale
                // browsed cover back — with the new song as its
                // anchor, so the restore would land on it forever.
                // Remember it: the drag's publishes are gated in
                // emitSelectedTrack until the drag ends, when the
                // row re-syncs to the new song (see onEnded and
                // the isTouching cancel path below).
                if isDragging { songChangedWhileDragging = true }
                syncSelectionToCurrentTrack()
            }
            // A queue change must re-resolve the selection by id, not
            // just clamp the old number: after a reorder / shuffle
            // toggle / song add-remove, the old numeric index points
            // at a different song, so clamping alone leaves `position`
            // (the visual centre) and `selectedIndex` (what the
            // transport play button plays) pointing at a song that is
            // neither the one on screen before nor the one playing.
            .onChange(of: tracks) { _ in syncSelectionToQueueChange() }
            // Big cover on/off changes which cover is on screen when
            // the playing track isn't in the flow: re-publish so the
            // title, backdrop and mini bar follow the big cover while
            // big and the browsed queue cover once it shrinks back
            // to the flow.
            .onChange(of: isBig) { _ in
                guard playingTrackMissing else { return }
                emitSelectedTrack()
            }
        }
        .frame(height: bigSize)
    }

    private var coverPlaceholder: some View {
        Rectangle()
            .fill(.white.opacity(0.06))
            .overlay(
                Image(systemName: "music.note")
                    .font(.system(size: min(48, bigSize * 0.42), weight: .light))
                    .foregroundStyle(.white.opacity(0.3))
            )
            .frame(width: bigSize, height: bigSize)
            .clipShape(RoundedRectangle(cornerRadius: min(14, max(6, bigSize * 0.045)), style: .continuous))
    }

    // MARK: - Drag (Coda's follow/settle/move, plus the big-cover dismiss)

    private func dragGesture(_ geometry: CoverFlowGeometry) -> some Gesture {
        DragGesture(minimumDistance: 8, coordinateSpace: .local)
            .updating($isTouching) { _, touching, _ in touching = true }
            .onChanged { value in
                guard !tracks.isEmpty else { return }
                // Decide the drag's direction once, from its overall
                // travel: a downward swipe dismisses the player page,
                // and the dismiss pan reads the same gesture — if the
                // flow also followed the swipe's sideways drift, the
                // covers flipped under the finger while the page slid
                // away (and the title jumped to another song). The
                // 1.25 ratio is IMusicDismissPolicy's: a drag the
                // dismiss claims as "downward" is exactly what the
                // flow ignores, and a horizontal flip never fights
                // the dismiss. Until one direction clearly wins, the
                // row stays put.
                if dragAxis == nil {
                    let width = abs(value.translation.width)
                    let height = abs(value.translation.height)
                    if height > width * 1.25 {
                        dragAxis = .vertical
                    } else if width > height * 1.25 {
                        dragAxis = .horizontal
                        dragHorizontalBaseline = value.translation.width
                    } else {
                        return
                    }
                }
                guard dragAxis == .horizontal else { return }
                if !isDragging {
                    isDragging = true
                }
                if isBig {
                    // Dismiss swipe: the big cover follows the finger
                    // from where the drag committed to horizontal, so
                    // a downward dismiss drag never shoves it sideways
                    // (it would separate from the collapse flight's
                    // cover and show two copies of the same artwork).
                    bigCoverDragOffset = value.translation.width - dragHorizontalBaseline
                } else {
                    // Coda: the row follows the finger from where the
                    // touch began, at `dragStep` per cover.
                    let origin = dragOrigin ?? motion.presented
                    if dragOrigin == nil {
                        motion.prepareFeedback()
                        dragStartPosition = motion.presented
                    }
                    dragOrigin = origin
                    follow(origin - (value.translation.width - dragHorizontalBaseline) / geometry.dragStep)
                }
            }
            .onEnded { value in
                let wasBig = isBig
                let axis = dragAxis
                dragAxis = nil
                dragHorizontalBaseline = 0
                isDragging = false
                if wasBig {
                    // A horizontal swipe on the big cover dismisses it
                    // (pauses and returns to the flow); a tap is handled
                    // by the cover's own tap gesture, so it is not also
                    // dismissed here. Otherwise the cover springs back.
                    // A vertical (dismiss-page) drag never reaches here.
                    withAnimation(.spring(response: 0.55, dampingFraction: 0.82)) { bigCoverDragOffset = 0 }
                    if axis == .horizontal,
                       abs(value.translation.width) > 40 && abs(value.translation.width) > abs(value.translation.height) {
                        onDismissBigCover()
                    }
                    if songChangedWhileDragging {
                        songChangedWhileDragging = false
                        syncSelectionToCurrentTrack()
                    }
                    return
                }
                guard !tracks.isEmpty else { return }
                // A vertical or undecided drag never moved the row,
                // so there is nothing to settle.
                guard axis == .horizontal else { dragOrigin = nil; return }
                dragOrigin = nil
                // The song changed while the finger was down: the
                // drag's publishes were gated (see emitSelectedTrack)
                // and the selectedIndex move was refused by the
                // isDragging guard, so the row is still on the stale
                // browsed cover. Snap back to the playing song
                // instead of settling on it — the browse was picked
                // under the old song and is no longer valid.
                if songChangedWhileDragging {
                    songChangedWhileDragging = false
                    syncSelectionToCurrentTrack()
                    return
                }
                // SwiftUI predicts a quarter second ahead of the release. (Coda)
                settle(velocity: -(value.predictedEndTranslation.width - value.translation.width) / geometry.dragStep / 0.25)
            }
    }

    /// Past either end the row follows reluctantly. (Coda)
    private func follow(_ next: CGFloat) {
        let bounded = min(lastIndex, max(0, next))
        let target = bounded + (next - bounded) * 0.25
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) { position = target }
        motion.jump(to: target)
        motion.tick(count: tracks.count)
        publish(target)
    }

    /// Coasts to the cover the release speed reaches. The coast is the
    /// release speed (covers/second) times 0.45 s: a light flick
    /// (~9 covers/s at release) coasts ~4 covers, a hard flick
    /// (~23 covers/s) coasts ~10, and the ±10-cover cap from where the
    /// drag started keeps a harder flick from running away down a long
    /// queue. (Coda used 0.22 s, which only coasted ~2 / ~5 covers.)
    private func settle(velocity: CGFloat) {
        let from = motion.presented
        var target = (from + velocity * 0.45).rounded()
        target = min(max(target, dragStartPosition - maxFlingCovers), dragStartPosition + maxFlingCovers)
        move(to: target, velocity: velocity)
    }

    private func move(to target: CGFloat, velocity: CGFloat = 0) {
        let target = min(lastIndex, max(0, target))
        let from = motion.presented
        motion.target = target
        publish(target)
        if reduceMotion {
            follow(target)
            return
        }
        let distance = target - from
        guard distance != 0 else { position = target; return }
        // Critically damped, so the row never swings past its cover. (Coda)
        let frequency: Double = abs(distance) > 4 ? 7 : 10
        let initial = max(-frequency, min(frequency, Double(velocity / distance)))
        withAnimation(.interpolatingSpring(mass: 1, stiffness: frequency * frequency, damping: 2 * frequency, initialVelocity: initial)) {
            position = target
        }
    }

    private func publish(_ position: CGFloat) {
        guard !tracks.isEmpty else { return }
        let index = min(tracks.count - 1, max(0, Int(position.rounded())))
        if selectedIndex != index {
            selectedIndex = index
            emitSelectedTrack()
        }
    }

    /// Publish the centred track to the host, resolved against this
    /// snapshot (see `onSelectedTrackChange`). Called everywhere the
    /// selection is (re)computed, so the host's title, backdrop and
    /// mini bar always follow the cover on screen.
    private func emitSelectedTrack() {
        // The flat big cover shows the playing track even when it
        // isn't in the flow (a play-next song): the title, backdrop
        // and mini bar follow the cover on screen, which is the
        // playing track while big. In flow mode the centre cover is
        // a queue song, so the display follows that instead.
        let track: Track?
        if isBig, let current = currentTrack, playingTrackMissing {
            track = current
        } else if tracks.indices.contains(selectedIndex) {
            track = tracks[selectedIndex]
        } else {
            track = nil
        }
        guard let track else { return }
        // The song changed while the user was dragging: the drag's
        // publishes are for a cover picked under the old song. The
        // playing song itself may still be published (that is what
        // syncSelectionToCurrentTrack just did), but publishing the
        // stale browsed cover would overwrite it and re-anchor the
        // old cover to the new song — the restore would then keep
        // landing on it, so the cover never catches up with the
        // song. The gate lifts when the drag ends and the row
        // re-syncs to the playing song.
        if songChangedWhileDragging, track.id != currentTrackID {
            return
        }
        lastSelectedTrackID = track.id
        onSelectedTrackChange(track)
    }

    /// Tap on a cover: the big cover dismisses; the centred cover plays;
    /// any other cover moves to the centre. (Coda's `tap`, player actions.)
    private func tap(_ index: Int) {
        guard tracks.indices.contains(index) else { return }
        if isBig {
            onDismissBigCover()
        } else if abs(motion.presented - CGFloat(index)) < 0.5 {
            // Pass the track itself, not the index: the host must play
            // the cover under the finger, and an index is only valid
            // against this snapshot of `tracks`.
            onCenterTap(tracks[index])
        } else {
            move(to: CGFloat(index))
        }
    }

    // MARK: - Selection sync (host-driven)

    /// Lay the row out on the restore target (the browsed cover, when
    /// the playing song is still the one it was picked under), falling
    /// back to the playing track, without animation. (Coda's `place`.)
    private func place() {
        let index: Int
        if let restoreID = restoreTrackID, let found = tracks.firstIndex(where: { $0.id == restoreID }) {
            index = found
        } else if let id = currentTrackID, let found = tracks.firstIndex(where: { $0.id == id }) {
            index = found
        } else {
            index = tracks.isEmpty ? 0 : max(0, min(selectedIndex, tracks.count - 1))
        }
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) { position = CGFloat(index) }
        motion.rest(at: CGFloat(index))
        selectedIndex = index
        emitSelectedTrack()
    }

    /// The queue changed: keep showing the same cover — re-resolve
    /// the last centred track by id in the new queue and move the row
    /// to its new index. A shuffle toggle or an append used to snap
    /// the row back to the playing song and throw away a deliberate
    /// browse. Only when that track left the queue does the flow fall
    /// back to the playing track, and only when that is gone too
    /// does it clamp.
    private func syncSelectionToQueueChange() {
        if let id = lastSelectedTrackID,
           let index = tracks.firstIndex(where: { $0.id == id }) {
            selectedIndex = index
            emitSelectedTrack()
            if !isDragging, Int(position.rounded()) != selectedIndex {
                move(to: CGFloat(selectedIndex))
            }
            return
        }
        syncSelectionToCurrentTrack()
    }

    private func syncSelectionToCurrentTrack() {
        guard let id = currentTrackID,
              let index = tracks.firstIndex(where: { $0.id == id }) else {
            clampSelection()
            return
        }
        selectedIndex = index
        emitSelectedTrack()
    }

    private func clampSelection() {
        guard !tracks.isEmpty else {
            selectedIndex = 0
            return
        }
        selectedIndex = max(0, min(selectedIndex, tracks.count - 1))
        emitSelectedTrack()
        // Keep the visual row on the selection: `position` is the
        // visual centre, and it can lag the binding when the queue
        // changes (clamping only touched the index). Without this,
        // the row can show one song while the selection — what the
        // transport play button plays — points at another. Skipped
        // while dragging so a clamp never fights the finger; the
        // drag's own follow/publish re-syncs on release.
        if !isDragging, Int(position.rounded()) != selectedIndex {
            move(to: CGFloat(selectedIndex))
        }
    }
}

// MARK: - CoverFlowPlayerStage (Coda's CoverFlowStage, player-adapted)

/// What the row shows this frame. Coda's `CoverFlowStage`, without the
/// caption and the corner play button (the player page has both elsewhere):
/// each visible cover is turned by the geometry, dimmed by distance and
/// stacked by it. When `isBig` the centred cover scales up to the flat big
/// cover and everything else fades out.
private struct CoverFlowPlayerStage: View, Animatable {
    var position: CGFloat
    let tracks: [Track]
    let geometry: CoverFlowGeometry
    let motion: CoverFlowMotion
    let floor: CGFloat
    let bigSize: CGFloat
    let isBig: Bool
    let currentTrackID: Int?
    /// The track actually playing (see the carousel): when it has no
    /// slot in the flow, the flat big cover still shows it.
    let currentTrack: Track?
    /// True while the playing track isn't in `tracks` (a play-next
    /// song that isn't in the main queue).
    let playingTrackMissing: Bool
    let currentArtworkImage: PlatformImage?
    let currentArtworkTrackID: Int?
    let onTap: (Int) -> Void

    var animatableData: CGFloat {
        get { position }
        set {
            position = newValue
            motion.show(newValue, count: tracks.count)
        }
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            ForEach(entries, id: \.index) { entry in
                let distance = CGFloat(entry.index) - position
                let isCenter = abs(distance) < 0.5
                CoverFlowPlayerCover(track: entry.track, side: geometry.side, floor: floor,
                                    reflectionRatio: geometry.reflectionRatio,
                                    isCenter: isCenter, isBig: isBig, bigSize: bigSize,
                                    distance: distance,
                                    currentTrackID: currentTrackID,
                                    currentArtworkImage: currentArtworkImage,
                                    currentArtworkTrackID: currentArtworkTrackID)
                    .overlay(Color(white: floor).opacity(geometry.dimming(distance)).allowsHitTesting(false))
                    // Touches go through the turn as well, so overlapping covers take their own. (Coda)
                    .contentShape(Rectangle())
                    .onTapGesture { onTap(entry.index) }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(Text(verbatim: entry.track.name))
                    .accessibilityAddTraits(.isButton)
                    .accessibilityAction { onTap(entry.index) }
                    .projectionEffect(ProjectionTransform(geometry.transform(distance)))
                    .offset(x: geometry.center.x - geometry.side / 2 + geometry.x(distance),
                            y: geometry.center.y - geometry.side / 2)
                    .opacity(isBig && !isCenter ? 0 : 1)
                    .allowsHitTesting(!isBig || isCenter)
                    .zIndex(-Double(abs(distance)))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var entries: [(index: Int, track: Track)] {
        var result = geometry.visible(around: position, count: tracks.count).map { (index: $0, track: tracks[$0]) }
        // The playing track isn't in the flow (a play-next song that
        // isn't in the queue): the flat big cover must still show the
        // song that's actually playing, not the queue cover underneath
        // it. Only the centre entry is swapped — the row itself still
        // shows the main queue, and in flow mode the centre shows its
        // own track again.
        if isBig, let current = currentTrack, playingTrackMissing,
           let centre = result.firstIndex(where: { abs(CGFloat($0.0) - position) < 0.5 }) {
            result[centre] = (index: result[centre].index, track: current)
        }
        return result
    }
}

// MARK: - CoverFlowPlayerCover (Coda's CoverFlowCover, player-adapted)

/// A cover standing on a polished floor, after Coda's `CoverFlowCover`:
/// the face, with its reflection below it (the face flipped vertically and
/// faded). The player fades the reflection to transparent instead of into
/// the floor colour — the player has no solid floor, the blurred artwork
/// background shows through — and rounds the face like the player's
/// artwork. The reflection fades out entirely when the cover grows into
/// the flat big cover.
private struct CoverFlowPlayerCover: View {
    let track: Track
    let side: CGFloat
    let floor: CGFloat
    let reflectionRatio: CGFloat
    let isCenter: Bool
    let isBig: Bool
    let bigSize: CGFloat
    /// Signed distance from the centre cover, in cover units (0 = centre).
    /// Drives the side-cover edge fade: the further a cover tilts away,
    /// the more its edges melt into the background.
    let distance: CGFloat
    let currentTrackID: Int?
    let currentArtworkImage: PlatformImage?
    let currentArtworkTrackID: Int?

    /// Width of the edge fade, as a fraction of the cover side. 0 at the
    /// centre cover (it stays crisp) and ramping up with distance, capped
    /// so the middle of even the farthest cover always stays solid.
    private var edgeFade: CGFloat {
        guard !isBig else { return 0 }
        return min(0.22, 0.09 * max(0, abs(distance) - 0.5))
    }

    /// Morph factor shared by face and reflection: 1 in the flow, and
    /// bigSize/side for the centred cover while it grows into the flat
    /// big cover. Both read the same value, so the reflection scales in
    /// lockstep with the face on the same isBig spring.
    private var morphScale: CGFloat { isBig && isCenter ? bigSize / side : 1 }

    var body: some View {
        VStack(spacing: 1) {
            face
            reflection
        }
        .frame(width: side)
        // No .drawingGroup() here: the face scales up to the big cover
        // (morphScale = bigSize/side) and its radius-22 shadow spills
        // past the frame, and a drawingGroup raster is exactly the
        // frame — it would clip the grown face back to the flow size
        // (the big cover never gets big, its edges cut off) and slice
        // the shadow at the raster edge. The background settle delay
        // stays the frame-rate fix; the covers render per frame as
        // before.
    }

    private var face: some View {
        faceImage
            .frame(width: side, height: side)
            .clipShape(RoundedRectangle(cornerRadius: min(14, max(6, side * 0.045)), style: .continuous))
            // Side covers only: soften all four edges so they melt into
            // the background instead of cutting a hard straight line.
            // The mask is in the cover's own (untilted) space, so the
            // fade follows the cover's edges through the 3D turn. The
            // centre cover and the flat big cover keep fade 0 (crisp).
            .modifier(CoverEdgeFade(fade: edgeFade))
            .shadow(color: .black.opacity(0.32), radius: 22, y: 12)
            // Big mode: the centred face scales up to the flat big cover
            // around its own centre, which sits at the frame centre.
            .scaleEffect(morphScale)
    }

    private var reflection: some View {
        faceImage
            .frame(width: side, height: side)
            .scaleEffect(x: 1, y: -1)
            .frame(width: side, height: side * reflectionRatio)
            // Same rounded corners as the face above: the reflection is
            // the cover flipped vertically, so its corners must match
            // the cover's exactly (a plain .clipped() left them square).
            .clipShape(RoundedRectangle(cornerRadius: min(14, max(6, side * 0.045)), style: .continuous))
            .opacity(0.28)
            .mask(
                LinearGradient(
                    gradient: Gradient(colors: [.black, .clear]),
                    startPoint: .top, endPoint: .bottom
                )
            )
            .allowsHitTesting(false)
            .opacity(isBig ? 0 : 1)
            // Morph with the face (it used to sit fixed and only fade):
            // scale around the top edge — the edge glued to the face's
            // bottom — and slide down by the same distance the face's
            // bottom edge travels when the face scales around its own
            // centre, so the reflection stays attached and grows/shrinks
            // in sync with the face on the same isBig spring. The
            // fade-out to transparent in big mode is untouched.
            .scaleEffect(morphScale, anchor: .top)
            .offset(y: (morphScale - 1) * side / 2)
    }

    /// The current track uses the page's loaded artwork (it carries the
    /// cover-search fallback for songs without an album picture) — but
    /// only when that image was actually loaded for this track. The
    /// parent loads artwork asynchronously, so right after a song
    /// change currentArtworkImage can still be the previous song's
    /// cover; using it then would show the wrong cover (one song
    /// behind). When the ids don't match, fall through to the track's
    /// own cached image, which is keyed by URL and always correct.
    @ViewBuilder
    private var faceImage: some View {
        if track.id == currentTrackID, track.id == currentArtworkTrackID, let image = currentArtworkImage {
            Image(platformImage: image)
                .resizable()
                .aspectRatio(contentMode: .fill)
        } else if let url = track.album.picUrl?.resizedImageURL(768) {
            CachedAsyncImage(url: url, animated: false)
        } else {
            Rectangle()
                .fill(Color(white: CoverFlowReflection.placeholder(floor: floor)))
                .overlay(
                    Image(systemName: "music.note")
                        .font(.system(size: side * 0.2, weight: .medium))
                        .foregroundStyle(Color(white: Double(1 - floor)).opacity(0.25))
                )
        }
    }
}

/// Fades all four edges of a side cover to transparent, so the cover
/// melts into the background instead of ending in a hard straight line.
/// Two sequential linear-gradient masks (horizontal, then vertical)
/// multiply, giving a four-edge fade; the corners fade most, which reads
/// naturally. `fade` is the fade zone as a fraction of the cover side;
/// 0 leaves the content untouched. No blur is involved, so the cover art
/// itself stays sharp.
private struct CoverEdgeFade: ViewModifier {
    let fade: CGFloat

    func body(content: Content) -> some View {
        if fade <= 0 {
            content
        } else {
            content
                .mask(
                    LinearGradient(
                        gradient: Gradient(stops: [
                            .init(color: .clear, location: 0),
                            .init(color: .black, location: fade),
                            .init(color: .black, location: 1 - fade),
                            .init(color: .clear, location: 1),
                        ]),
                        startPoint: .leading, endPoint: .trailing
                    )
                )
                .mask(
                    LinearGradient(
                        gradient: Gradient(stops: [
                            .init(color: .clear, location: 0),
                            .init(color: .black, location: fade),
                            .init(color: .black, location: 1 - fade),
                            .init(color: .clear, location: 1),
                        ]),
                        startPoint: .top, endPoint: .bottom
                    )
                )
        }
    }
}

#endif
