// SPDX-License-Identifier: GPL-3.0-only
#if os(iOS)
import SwiftUI

/// Landscape 3D Cover Flow host for the player page.
///
/// Built on Coda 0.1.5's Cover Flow (`Sources/Coda/Features/Shared/CoverFlowView.swift`
/// and `CoverFlowFlip.swift`, AGPL-3.0, github.com/Wow-CaiCai/Coda):
/// - `LandscapeCoverFlowGeometry`: Coda's slot layout, Y-axis turn, dimming and
///   visible window, with Coda's own landscape sizing (the side from the view,
///   the centre leaving room for the caption below the row, `side * 0.42`
///   drag step, 0.42 reflection).
/// - `LandscapeCoverFlowMotion` / `LandscapeCoverFlowTicker`: the haptic tick
///   as covers pass the centre, verbatim.
/// - `LandscapeCoverFlowReflection`: the floor shading, verbatim.
/// - The stage: Coda's `CoverFlowStage` rendering (projectionEffect +
///   offset + zIndex + dimming overlay), without the caption and the corner
///   play button (the player page has both elsewhere).
///
/// This host is NEW — Coda's landscape library host (`PhoneCoverFlow`) was
/// not in the code this was copied from, and it is not recovered here.
/// This host is written fresh around Coda's carousel core.
///
/// NOT the 1.1.2 portrait Cover Flow: that version is not restored here.
/// Its portrait adaptations are deliberately left out: no big-cover morph,
/// no `bigSize * 0.86` flow size, no 82pt drag step, no 0.12 reflection,
/// no edge fade, no play-next / playing-track-missing handling. The flow
/// only appears in landscape, and only in playlist mode (the queue came
/// from a playlist and holds more than one track); otherwise the page
/// shows its normal flat artwork.
///
/// Behaviour:
/// - Dragging flips through covers and only *selects* — it never starts
///   playback. A normal drag moves one cover per `side * 0.42` of travel;
///   a flick coasts a couple of covers (Coda's 0.22 s coast).
/// - Tapping the centre cover plays it; tapping any other cover moves it
///   to the centre.
/// - The centred track is published to the host through
///   `onSelectedTrackChange`, resolved by id against the carousel's own
///   `tracks` snapshot — never by index (an index is only valid against
///   one snapshot, and the host reads a fresh `player.activeQueue` at
///   every render).
///
/// Selection is by track, never by index. The carousel owns its own
/// `tracks` snapshot and resolves everything — the centred track, the
/// playing track — against that snapshot by id. The host never pushes an
/// index in: it only passes the playing track's id (which the carousel
/// follows on its own).

// MARK: - LandscapeCoverFlowGeometry (Coda 0.1.5, verbatim)

/// Where each cover stands, in multiples of the cover's side.
/// After the classic Cover Flow: the centered cover faces the viewer, the rest
/// turn towards it and overlap. Interpolating one slot in between keeps every
/// position continuous while the row is dragged.
/// Internal (not private) so the playlist page can size its caption and
/// bottom row from the same geometry the flow uses.
struct LandscapeCoverFlowGeometry: Equatable {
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
    /// Coda: `side * 0.42`.
    let dragStep: CGFloat
    /// Height of the reflection below a cover, as a fraction of `side`.
    /// Coda: 0.42.
    let reflectionRatio: CGFloat

    /// Coda's sizing: the side from the view, the centre leaving room for
    /// the caption below the row.
    init(size: CGSize) {
        let side = max(60, min(size.height * 0.66, size.width * 0.46))
        self.side = side
        self.center = CGPoint(x: size.width / 2, y: max(side / 2 + 8, size.height * 0.46))
        self.dragStep = side * 0.42
        self.reflectionRatio = 0.42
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
    /// (The landscape host never flips; kept verbatim from Coda.)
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

// MARK: - LandscapeCoverFlowMotion / LandscapeCoverFlowTicker (Coda 0.1.5, verbatim)

/// What the row shows this frame; a new touch takes over from here.
private final class LandscapeCoverFlowMotion {
    var presented: CGFloat = 0
    var target: CGFloat = 0
    private var ticker = LandscapeCoverFlowTicker()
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
private struct LandscapeCoverFlowTicker {
    var index = 0

    mutating func passes(_ position: CGFloat, count: Int) -> Bool {
        guard count > 0, abs(position - CGFloat(index)) > 0.55 else { return false }
        let next = min(count - 1, max(0, Int(position.rounded())))
        guard next != index else { return false }
        index = next
        return true
    }
}

// MARK: - LandscapeCoverFlowReflection (Coda 0.1.5, verbatim)

/// The floor's shading, shared by the live row and its turning picture.
private enum LandscapeCoverFlowReflection {
    static let stops: [(opacity: Double, location: Double)] = [(0.55, 0), (0.9, 0.55), (1, 1)]

    /// Black in dark mode, white in light.
    static func floor(_ scheme: ColorScheme) -> CGFloat { scheme == .dark ? 0 : 1 }

    /// A cover still loading, a step off the floor.
    static func placeholder(floor: CGFloat) -> CGFloat { floor < 0.5 ? 0.14 : 0.88 }
}

// MARK: - LandscapeCoverFlowHost

struct LandscapeCoverFlowHost: View {
    /// The main queue, this carousel's own snapshot. Only these tracks
    /// have slots in the flow.
    let tracks: [Track]
    /// Id of the track actually playing, if any. The carousel follows
    /// it on its own (see `syncSelectionToCurrentTrack`): the host
    /// never tells it where to go, it only reports what is playing.
    let currentTrackID: Int?
    let currentArtworkImage: PlatformImage?
    /// Track id the currentArtworkImage was actually loaded for. The
    /// parent loads artwork asynchronously, so currentArtworkImage can
    /// still be the previous song's cover when currentTrackID changes;
    /// a cover only uses it when the ids match, otherwise it falls
    /// through to its own cached image.
    let currentArtworkTrackID: Int?
    /// The app's resolved appearance (user setting, else the system
    /// scheme), passed down from the host. NOT the environment
    /// colorScheme: the player page forces that to dark, so it would
    /// always read dark and the light floor would never show.
    let floorScheme: ColorScheme
    /// Tap on the centre cover (play that cover). Carries the tapped
    /// cover itself: the carousel verified it is the centred one, so
    /// the host plays exactly this track instead of re-deriving it
    /// from an index.
    var onCenterTap: (Track) -> Void = { _ in }
    /// The carousel's centred track, published to the host whenever the
    /// selection resolves — by drag, settle, tap, track change or queue
    /// change. Carries the Track itself, resolved against the carousel's
    /// own `tracks` snapshot. The host must never re-derive the selected
    /// track from an index against a fresh `player.activeQueue`.
    var onSelectedTrackChange: (Track) -> Void = { _ in }

    /// Continuous carousel position in cover units. During a drag this
    /// follows the finger; on release it springs to the snapped cover.
    /// (Coda's `position`.) The selection is derived from this, never
    /// the other way round.
    @State private var position: CGFloat
    @State private var motion = LandscapeCoverFlowMotion()
    @GestureState private var isTouching = false
    @State private var isDragging = false
    @State private var dragOrigin: CGFloat?
    /// The track the flow last centred on, by id (see
    /// syncSelectionToQueueChange). The only selection memory: queue
    /// changes re-resolve the browse by this id, never by number.
    @State private var lastSelectedTrackID: Int?
    /// Set when the playing song changes while the user's finger is
    /// down on the row: the drag's own publishes are for a cover
    /// picked under the old song, so they must not overwrite the
    /// playing song. The row re-syncs to the new song when the drag
    /// ends instead.
    @State private var songChangedWhileDragging = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(
        tracks: [Track],
        currentTrackID: Int?,
        currentArtworkImage: PlatformImage?,
        currentArtworkTrackID: Int?,
        floorScheme: ColorScheme,
        onCenterTap: @escaping (Track) -> Void = { _ in },
        onSelectedTrackChange: @escaping (Track) -> Void = { _ in }
    ) {
        self.tracks = tracks
        self.currentTrackID = currentTrackID
        self.currentArtworkImage = currentArtworkImage
        self.currentArtworkTrackID = currentArtworkTrackID
        self.floorScheme = floorScheme
        self.onCenterTap = onCenterTap
        self.onSelectedTrackChange = onSelectedTrackChange
        // Start centred on the playing track, resolved by id against
        // this snapshot — never on a number handed in from outside,
        // which is only valid against the host's own array.
        let clamped: Int
        if let id = currentTrackID, let index = tracks.firstIndex(where: { $0.id == id }) {
            clamped = index
        } else {
            clamped = 0
        }
        self._position = State(initialValue: CGFloat(clamped))
    }

    /// Coda's geometry, sized from the view: the side, the centre, the
    /// `side * 0.42` drag step and the 0.42 reflection.
    private func geometry(for size: CGSize) -> LandscapeCoverFlowGeometry {
        LandscapeCoverFlowGeometry(size: size)
    }

    /// Black in dark mode, white in light. (Coda's floor; the host draws
    /// no solid background, it only shades the side covers.) Read from the
    /// host-passed scheme, never from the environment — see `floorScheme`.
    private var floor: CGFloat { LandscapeCoverFlowReflection.floor(floorScheme) }

    private var lastIndex: CGFloat { CGFloat(max(0, tracks.count - 1)) }

    var body: some View {
        GeometryReader { proxy in
            let geometry = geometry(for: proxy.size)
            ZStack(alignment: .topLeading) {
                if tracks.isEmpty {
                    Color.clear
                } else {
                    LandscapeCoverFlowStage(position: position, tracks: tracks, geometry: geometry,
                                           motion: motion, floor: floor,
                                           currentTrackID: currentTrackID,
                                           currentArtworkImage: currentArtworkImage,
                                           currentArtworkTrackID: currentArtworkTrackID,
                                           onTap: tap)
                }
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
            .contentShape(Rectangle())
            .gesture(dragGesture(geometry))
            .onAppear { place() }
            .onChange(of: isTouching) { touching in
                // A cancelled touch never reports its end. Settle on the
                // nearest cover (Coda), and clear the whole drag state
                // here too: a cancelled recognizer has no onEnded, so
                // anything left latched would leak into the next drag.
                guard !touching, dragOrigin != nil else { return }
                DispatchQueue.main.async {
                    guard dragOrigin != nil else { return }
                    dragOrigin = nil
                    // onEnded never ran, so clear the dragging flag
                    // here too — otherwise the track-change sync below
                    // keeps refusing host-driven moves.
                    isDragging = false
                    if songChangedWhileDragging {
                        songChangedWhileDragging = false
                        syncSelectionToCurrentTrack()
                    } else {
                        move(to: motion.presented.rounded())
                    }
                }
            }
            // The selection is derived from the visual centre, not the
            // other way round: whatever moved `position` (drag, settle,
            // place, clamp), the publish follows it. `publish` no-ops when
            // the centred track is unchanged, so this cannot loop.
            .onChange(of: position) { newPosition in publish(at: newPosition) }
            .onChange(of: currentTrackID) { _ in
                // A song change mid-drag is the one case the move below
                // cannot fix while the finger is down: the drag's own
                // publishes would then put the stale browsed cover back.
                // Remember it: the drag's publishes are gated in
                // publishTrack until the drag ends, when the row re-syncs
                // to the new song (see onEnded and the isTouching cancel
                // path above).
                if isDragging { songChangedWhileDragging = true }
                syncSelectionToCurrentTrack()
            }
            // A queue change must re-resolve the selection by id, not
            // just clamp the old number: after a reorder / shuffle
            // toggle / song add-remove, the old numeric index points
            // at a different song, so clamping alone leaves `position`
            // (the visual centre) and the published selection pointing
            // at a song that is neither the one on screen before nor
            // the one playing.
            .onChange(of: tracks) { _ in syncSelectionToQueueChange() }
        }
    }

    // MARK: - Drag (Coda's follow/settle/move; horizontal only)

    private func dragGesture(_ geometry: LandscapeCoverFlowGeometry) -> some Gesture {
        DragGesture(minimumDistance: 8, coordinateSpace: .local)
            .updating($isTouching) { _, touching, _ in touching = true }
            .onChanged { value in
                guard !tracks.isEmpty else { return }
                if dragOrigin == nil {
                    motion.prepareFeedback()
                }
                if !isDragging {
                    isDragging = true
                }
                // Coda: the row follows the finger from where the
                // touch began, at `dragStep` per cover.
                let origin = dragOrigin ?? motion.presented
                dragOrigin = origin
                follow(origin - value.translation.width / geometry.dragStep)
            }
            .onEnded { value in
                isDragging = false
                guard !tracks.isEmpty else { dragOrigin = nil; return }
                dragOrigin = nil
                // The song changed while the finger was down: the
                // drag's publishes were gated (see publishTrack)
                // and the move was refused by the isDragging guard,
                // so the row is still on the stale browsed cover.
                // Snap back to the playing song instead of settling
                // on it — the browse was picked under the old song
                // and is no longer valid.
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
        publish(at: target)
    }

    /// Coasts to the cover the release speed reaches. The coast is the
    /// release speed (covers/second) times 0.22 s (Coda): a light flick
    /// coasts ~2 covers, a hard flick ~5.
    private func settle(velocity: CGFloat) {
        let from = motion.presented
        let target = (from + velocity * 0.22).rounded()
        move(to: target, velocity: velocity)
    }

    private func move(to target: CGFloat, velocity: CGFloat = 0) {
        let target = min(lastIndex, max(0, target))
        let from = motion.presented
        motion.target = target
        publish(at: target)
        if reduceMotion {
            follow(target)
            return
        }
        let distance = target - from
        guard distance != 0 else { position = target; return }
        // A spring interrupted mid-flight strands the row: `position`
        // already holds the target (it is set at once), but the covers
        // never arrived there (`motion.presented` is still on a
        // neighbour). Assigning the target again changes nothing, so
        // no animation runs and the row stays stranded forever — the
        // selection (the target) and the cover on screen (the
        // neighbour) keep disagreeing, so tapping one song plays the
        // other. Snap the state back to the actual spot first (no
        // animation — it is already where the eye is), so the spring
        // below has somewhere to go from and the row really arrives.
        if position == target {
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) { position = from }
        }
        // Critically damped, so the row never swings past its cover. (Coda)
        let frequency: Double = abs(distance) > 4 ? 7 : 10
        let initial = max(-frequency, min(frequency, Double(velocity / distance)))
        withAnimation(.interpolatingSpring(mass: 1, stiffness: frequency * frequency, damping: 2 * frequency, initialVelocity: initial)) {
            position = target
        }
    }

    /// Move the row to an index, skipping only when the row is truly
    /// already there. "Already there" means both the spring's target
    /// and the row's actual spot agree on it: checking the target
    /// alone strands the row when the target already points at the
    /// new cover while the covers never arrived there (an interrupted
    /// spring, a tap mid-flight), and checking the actual spot alone
    /// skips the correction while the row is merely passing near the
    /// new index mid-flight to a different cover. The actual spot is
    /// `motion.presented` — the covers as drawn this frame — not
    /// `position`, which is only the spring's target: `move(to:)`
    /// sets `position` to the target at once, so reading it here
    /// would say "already there" while the row is still on a
    /// neighbour, and every later sync would skip the move.
    private func moveToIndex(_ index: Int) {
        guard Int(motion.presented.rounded()) != index || Int(motion.target.rounded()) != index else { return }
        move(to: CGFloat(index))
    }

    /// Publish the centred track to the host, resolved against this
    /// snapshot (see `onSelectedTrackChange`). Called everywhere the
    /// selection is (re)computed, so the host's display always follows
    /// the cover on screen.
    private func publish(at position: CGFloat) {
        guard !tracks.isEmpty else { return }
        let index = min(tracks.count - 1, max(0, Int(position.rounded())))
        publishTrack(tracks[index])
    }

    /// The single choke point for selection publishes. Dedups by id,
    /// so repeated publishes of the same cover are free, and gates
    /// the drag's stale publishes while a song change is pending
    /// (see `songChangedWhileDragging`): the playing song itself may
    /// still be published — that is what syncSelectionToCurrentTrack
    /// just did — but publishing the stale browsed cover would
    /// overwrite it and re-anchor the old cover to the new song.
    private func publishTrack(_ track: Track) {
        guard track.id != lastSelectedTrackID else { return }
        if songChangedWhileDragging, track.id != currentTrackID {
            return
        }
        lastSelectedTrackID = track.id
        onSelectedTrackChange(track)
    }

    /// Tap on a cover: the centred cover plays; any other cover moves
    /// to the centre. (Coda's `tap`, player actions.)
    /// The tap carries the rendered cover's own track, not just its
    /// index: the stage draws `entry.track`, so the finger's cover is
    /// that track — re-deriving it as `tracks[index]` at tap time
    /// reads the carousel's current snapshot, which can already be a
    /// different queue than the one the stage rendered, and then the
    /// tap plays another song's track while the finger is on this
    /// cover. The index is still used for the side-cover move.
    private func tap(_ index: Int, _ track: Track) {
        guard tracks.indices.contains(index) else { return }
        if abs(motion.presented - CGFloat(index)) < 0.5 {
            // Play the cover under the finger itself: the carousel
            // verified it is the centred one, so the host plays
            // exactly this track instead of re-deriving it from an
            // index.
            onCenterTap(track)
        } else {
            move(to: CGFloat(index))
        }
    }

    // MARK: - Selection sync (host-driven, by id)

    /// Lay the row out on the playing track, without animation.
    /// (Coda's `place`.)
    private func place() {
        let index: Int
        if let id = currentTrackID, let found = tracks.firstIndex(where: { $0.id == id }) {
            index = found
        } else {
            index = 0
        }
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) { position = CGFloat(index) }
        motion.rest(at: CGFloat(index))
        publish(at: CGFloat(index))
    }

    /// The playing track changed — from a list tap, the queue, search,
    /// auto-advance, or the transport buttons. Move the row to it
    /// directly, here, instead of only changing the selection and
    /// leaving the move to a chain reaction: a chain can swallow the
    /// correction (its target guard, or no change event at all when
    /// the value already held this track), and then the selection
    /// points at the new song while the centre cover stays on the old
    /// one. Guarded while dragging (the drag re-syncs on release instead).
    private func syncSelectionToCurrentTrack() {
        guard let id = currentTrackID,
              let index = tracks.firstIndex(where: { $0.id == id }) else {
            clampSelection()
            return
        }
        publishTrack(tracks[index])
        if !isDragging {
            moveToIndex(index)
        }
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
            publishTrack(tracks[index])
            if !isDragging {
                moveToIndex(index)
            }
            return
        }
        syncSelectionToCurrentTrack()
    }

    private func clampSelection() {
        guard !tracks.isEmpty else { return }
        // Keep the visual row on the selection: `position` is the
        // visual centre, and it can lag the published selection when
        // the queue changes. Without this, the row can show one song
        // while the selection — what the transport play button plays
        // — points at another. Skipped while dragging so a clamp
        // never fights the finger; the drag's own follow/publish
        // re-syncs on release.
        let index = max(0, min(Int(position.rounded()), tracks.count - 1))
        publishTrack(tracks[index])
        if !isDragging {
            moveToIndex(index)
        }
    }
}

// MARK: - LandscapeCoverFlowStage (Coda's CoverFlowStage)

/// What the row shows this frame. Coda's `CoverFlowStage`, without the
/// caption and the corner play button (the player page has both elsewhere):
/// each visible cover is turned by the geometry, dimmed by distance and
/// stacked by it.
private struct LandscapeCoverFlowStage: View, Animatable {
    var position: CGFloat
    let tracks: [Track]
    let geometry: LandscapeCoverFlowGeometry
    let motion: LandscapeCoverFlowMotion
    let floor: CGFloat
    let currentTrackID: Int?
    let currentArtworkImage: PlatformImage?
    let currentArtworkTrackID: Int?
    /// Tap on a cover, carrying the rendered cover's own track
    /// alongside its index: the track is the cover under the finger
    /// (see `tap`), the index is where that cover sits in `tracks`.
    let onTap: (Int, Track) -> Void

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
                LandscapeCoverFlowCover(track: entry.track, side: geometry.side, floor: floor,
                                       reflectionRatio: geometry.reflectionRatio,
                                       currentTrackID: currentTrackID,
                                       currentArtworkImage: currentArtworkImage,
                                       currentArtworkTrackID: currentArtworkTrackID)
                    .overlay(Color(white: floor).opacity(geometry.dimming(distance)).allowsHitTesting(false))
                    // Coda's corner play button: only on the centred cover,
                    // top-right of its face. Tapping it plays that song
                    // (the same as tapping the centre cover itself).
                    .overlay(alignment: .topTrailing) {
                        if abs(distance) < 0.5 {
                            Button { onTap(entry.index, entry.track) } label: {
                                Image(systemName: "play.fill")
                                    .font(.system(size: 20, weight: .semibold))
                                    .foregroundStyle(.white)
                                    .frame(width: 44, height: 44)
                                    .background(.black.opacity(0.45), in: Circle())
                            }
                            .buttonStyle(.plain)
                            .padding(10)
                        }
                    }
                    // Touches go through the turn as well, so overlapping covers take their own. (Coda)
                    .contentShape(Rectangle())
                    .onTapGesture { onTap(entry.index, entry.track) }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(Text(verbatim: entry.track.name))
                    .accessibilityAddTraits(.isButton)
                    .accessibilityAction { onTap(entry.index, entry.track) }
                    .projectionEffect(ProjectionTransform(geometry.transform(distance)))
                    .offset(x: geometry.center.x - geometry.side / 2 + geometry.x(distance),
                            y: geometry.center.y - geometry.side / 2)
                    .zIndex(-Double(abs(distance)))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var entries: [(index: Int, track: Track)] {
        geometry.visible(around: position, count: tracks.count).map { (index: $0, track: tracks[$0]) }
    }
}

// MARK: - LandscapeCoverFlowCover (Coda's CoverFlowCover)

/// A cover standing on a polished floor, after Coda's `CoverFlowCover`:
/// the face, with its reflection below it (the face flipped vertically and
/// faded). The face is rounded like the player's artwork.
private struct LandscapeCoverFlowCover: View {
    let track: Track
    let side: CGFloat
    let floor: CGFloat
    let reflectionRatio: CGFloat
    let currentTrackID: Int?
    let currentArtworkImage: PlatformImage?
    let currentArtworkTrackID: Int?

    var body: some View {
        VStack(spacing: 1) {
            face
            reflection
        }
        .frame(width: side)
    }

    private var face: some View {
        faceImage
            .frame(width: side, height: side)
            .clipShape(RoundedRectangle(cornerRadius: min(14, max(6, side * 0.045)), style: .continuous))
            .shadow(color: .black.opacity(0.32), radius: 22, y: 12)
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
                .fill(Color(white: LandscapeCoverFlowReflection.placeholder(floor: floor)))
                .overlay(
                    Image(systemName: "music.note")
                        .font(.system(size: side * 0.2, weight: .medium))
                        .foregroundStyle(Color(white: Double(1 - floor)).opacity(0.25))
                )
        }
    }
}

// MARK: - LandscapePlaylistCoverFlowHost (playlists, same Coda core)

/// Landscape 3D Cover Flow host for the Library page: the same Coda
/// carousel core as the track host (`LandscapeCoverFlowGeometry` for the
/// slot layout / 66° turn / dimming / 0.42 reflection, `LandscapeCoverFlowMotion`
/// for the haptic tick, the same drag follow / 0.22 s coast / critically
/// damped settle), but the cards are whole playlists instead of tracks.
///
/// Differences from the track host, and why:
/// - No playing-track sync: browsing playlists never starts playback, so
///   there is no `currentTrackID` to follow and no song-changed-while-
///   dragging case. Selection is browse-only, resolved by playlist id.
/// - Two tap actions instead of one: tapping the centre card OPENS the
///   playlist, tapping its corner play button PLAYS it. The play button
///   is therefore NOT an overlay on the tappable cover (a Button inside
///   a view with `.onTapGesture` can fire both handlers, which would
///   open the playlist and play it at once): it is a sibling in the
///   stage, pinned to the centre slot's top-right corner, above the
///   covers, so a tap on it never reaches the cover underneath.
/// - Every card carries a small platform badge at its top-left (a
///   music note in a dark disc — Coda's frames show a circular note
///   badge there; Heartbeat has no per-platform logo asset, so the
///   note stands in for it).
///
/// Selection is by playlist id, never by index — same rule as the
/// track host (the list can reorder while the row is on screen).
struct LandscapePlaylistCoverFlowHost: View {
    /// The library's playlists in page order: created first (liked
    /// songs first), then subscribed. Only these playlists have slots.
    let playlists: [PlaylistSummary]
    /// Playlist to centre on first (the last browsed one, if it is
    /// still in the list); nil centres on the first playlist.
    let initialPlaylistID: Int?
    /// Tap on the centre card (open that playlist). Carries the
    /// playlist itself: the carousel verified it is the centred one.
    var onCenterTap: (PlaylistSummary) -> Void = { _ in }
    /// Tap on the centre card's corner play button (play that
    /// playlist). Carries the playlist under the button at tap time.
    var onPlayTap: (PlaylistSummary) -> Void = { _ in }
    /// The carousel's centred playlist, published whenever the
    /// selection resolves — by drag, settle, tap or list change.
    /// Resolved against the carousel's own `playlists` snapshot.
    var onSelectedPlaylistChange: (PlaylistSummary) -> Void = { _ in }

    /// Continuous carousel position in cover units. During a drag this
    /// follows the finger; on release it springs to the snapped cover.
    @State private var position: CGFloat
    @State private var motion = LandscapeCoverFlowMotion()
    @GestureState private var isTouching = false
    @State private var isDragging = false
    @State private var dragOrigin: CGFloat?
    /// The playlist the flow last centred on, by id. The only
    /// selection memory: list changes re-resolve the browse by this
    /// id, never by number.
    @State private var lastSelectedPlaylistID: Int?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(
        playlists: [PlaylistSummary],
        initialPlaylistID: Int? = nil,
        onCenterTap: @escaping (PlaylistSummary) -> Void = { _ in },
        onPlayTap: @escaping (PlaylistSummary) -> Void = { _ in },
        onSelectedPlaylistChange: @escaping (PlaylistSummary) -> Void = { _ in }
    ) {
        self.playlists = playlists
        self.initialPlaylistID = initialPlaylistID
        self.onCenterTap = onCenterTap
        self.onPlayTap = onPlayTap
        self.onSelectedPlaylistChange = onSelectedPlaylistChange
        let clamped: Int
        if let id = initialPlaylistID, let index = playlists.firstIndex(where: { $0.id == id }) {
            clamped = index
        } else {
            clamped = 0
        }
        self._position = State(initialValue: CGFloat(clamped))
    }

    private var lastIndex: CGFloat { CGFloat(max(0, playlists.count - 1)) }

    var body: some View {
        GeometryReader { proxy in
            let geometry = LandscapeCoverFlowGeometry(size: proxy.size)
            ZStack(alignment: .topLeading) {
                if playlists.isEmpty {
                    Color.clear
                } else {
                    LandscapePlaylistCoverFlowStage(position: position, playlists: playlists,
                                                   geometry: geometry, motion: motion, floor: 0,
                                                   onTap: tap, onPlayTap: onPlayTap)
                }
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
            .contentShape(Rectangle())
            .gesture(dragGesture(geometry))
            .onAppear { place() }
            .onChange(of: isTouching) { touching in
                // A cancelled touch never reports its end. Settle on the
                // nearest cover (Coda), and clear the whole drag state
                // here too: a cancelled recognizer has no onEnded, so
                // anything left latched would leak into the next drag.
                guard !touching, dragOrigin != nil else { return }
                DispatchQueue.main.async {
                    guard dragOrigin != nil else { return }
                    dragOrigin = nil
                    isDragging = false
                    move(to: motion.presented.rounded())
                }
            }
            .onChange(of: position) { newPosition in publish(at: newPosition) }
            .onChange(of: playlists) { _ in syncSelectionToPlaylistsChange() }
        }
    }

    // MARK: - Drag (Coda's follow/settle/move; horizontal only)

    private func dragGesture(_ geometry: LandscapeCoverFlowGeometry) -> some Gesture {
        DragGesture(minimumDistance: 8, coordinateSpace: .local)
            .updating($isTouching) { _, touching, _ in touching = true }
            .onChanged { value in
                guard !playlists.isEmpty else { return }
                if dragOrigin == nil {
                    motion.prepareFeedback()
                }
                if !isDragging {
                    isDragging = true
                }
                let origin = dragOrigin ?? motion.presented
                dragOrigin = origin
                follow(origin - value.translation.width / geometry.dragStep)
            }
            .onEnded { value in
                isDragging = false
                guard !playlists.isEmpty else { dragOrigin = nil; return }
                dragOrigin = nil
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
        motion.tick(count: playlists.count)
        publish(at: target)
    }

    /// Coasts to the cover the release speed reaches. The coast is the
    /// release speed (covers/second) times 0.22 s (Coda).
    private func settle(velocity: CGFloat) {
        let from = motion.presented
        let target = (from + velocity * 0.22).rounded()
        move(to: target, velocity: velocity)
    }

    private func move(to target: CGFloat, velocity: CGFloat = 0) {
        let target = min(lastIndex, max(0, target))
        let from = motion.presented
        motion.target = target
        publish(at: target)
        if reduceMotion {
            follow(target)
            return
        }
        let distance = target - from
        guard distance != 0 else { position = target; return }
        // A spring interrupted mid-flight strands the row: `position`
        // already holds the target, but the covers never arrived there.
        // Snap the state back to the actual spot first (no animation),
        // so the spring below has somewhere to go from (same fix as
        // the track host).
        if position == target {
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) { position = from }
        }
        // Critically damped, so the row never swings past its cover. (Coda)
        let frequency: Double = abs(distance) > 4 ? 7 : 10
        let initial = max(-frequency, min(frequency, Double(velocity / distance)))
        withAnimation(.interpolatingSpring(mass: 1, stiffness: frequency * frequency, damping: 2 * frequency, initialVelocity: initial)) {
            position = target
        }
    }

    private func moveToIndex(_ index: Int) {
        guard Int(motion.presented.rounded()) != index || Int(motion.target.rounded()) != index else { return }
        move(to: CGFloat(index))
    }

    /// Publish the centred playlist to the host, resolved against this
    /// snapshot. Called everywhere the selection is (re)computed.
    private func publish(at position: CGFloat) {
        guard !playlists.isEmpty else { return }
        let index = min(playlists.count - 1, max(0, Int(position.rounded())))
        publishPlaylist(playlists[index])
    }

    /// The single choke point for selection publishes. Dedups by id.
    private func publishPlaylist(_ playlist: PlaylistSummary) {
        guard playlist.id != lastSelectedPlaylistID else { return }
        lastSelectedPlaylistID = playlist.id
        onSelectedPlaylistChange(playlist)
    }

    /// Tap on a cover: the centred cover opens; any other cover moves
    /// to the centre. (Coda's `tap`.) The tap carries the rendered
    /// cover's own playlist, not just its index (see the track host).
    private func tap(_ index: Int, _ playlist: PlaylistSummary) {
        guard playlists.indices.contains(index) else { return }
        if abs(motion.presented - CGFloat(index)) < 0.5 {
            onCenterTap(playlist)
        } else {
            move(to: CGFloat(index))
        }
    }

    // MARK: - Selection sync (by id)

    /// Lay the row out on the initial playlist, without animation.
    private func place() {
        let index: Int
        if let id = initialPlaylistID, let found = playlists.firstIndex(where: { $0.id == id }) {
            index = found
        } else {
            index = 0
        }
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) { position = CGFloat(index) }
        motion.rest(at: CGFloat(index))
        publish(at: CGFloat(index))
    }

    /// The list changed: keep showing the same cover — re-resolve the
    /// last centred playlist by id in the new list and move the row to
    /// its new index. Only when that playlist left the list does the
    /// flow fall back to the first one.
    private func syncSelectionToPlaylistsChange() {
        if let id = lastSelectedPlaylistID,
           let index = playlists.firstIndex(where: { $0.id == id }) {
            publishPlaylist(playlists[index])
            if !isDragging {
                moveToIndex(index)
            }
            return
        }
        guard !playlists.isEmpty else { return }
        let index = max(0, min(Int(position.rounded()), playlists.count - 1))
        publishPlaylist(playlists[index])
        if !isDragging {
            moveToIndex(index)
        }
    }
}

// MARK: - LandscapePlaylistCoverFlowStage (Coda's CoverFlowStage, playlists)

/// What the row shows this frame. Coda's `CoverFlowStage`: each visible
/// cover is turned by the geometry, dimmed by distance and stacked by
/// it. The centre play button is a sibling pinned to the centre slot
/// (see `LandscapePlaylistCoverFlowHost`): a Button inside a tappable
/// cover can fire both handlers, so it lives outside the covers.
private struct LandscapePlaylistCoverFlowStage: View, Animatable {
    var position: CGFloat
    let playlists: [PlaylistSummary]
    let geometry: LandscapeCoverFlowGeometry
    let motion: LandscapeCoverFlowMotion
    let floor: CGFloat
    /// Tap on a cover, carrying the rendered cover's own playlist
    /// alongside its index.
    let onTap: (Int, PlaylistSummary) -> Void
    /// Tap on the centre slot's play button, carrying the playlist
    /// centred at tap time.
    let onPlayTap: (PlaylistSummary) -> Void

    var animatableData: CGFloat {
        get { position }
        set {
            position = newValue
            motion.show(newValue, count: playlists.count)
        }
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            ForEach(entries, id: \.index) { entry in
                let distance = CGFloat(entry.index) - position
                LandscapePlaylistCoverFlowCover(playlist: entry.playlist, side: geometry.side,
                                               floor: floor,
                                               reflectionRatio: geometry.reflectionRatio)
                    .overlay(Color(white: floor).opacity(geometry.dimming(distance)).allowsHitTesting(false))
                    // Platform badge on every card, top-left (Coda's
                    // frames show a circular note badge there).
                    .overlay(alignment: .topLeading) {
                        Image(systemName: "music.note")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(.white)
                            .frame(width: 28, height: 28)
                            .background(.black.opacity(0.45), in: Circle())
                            .overlay(Circle().stroke(.white.opacity(0.6), lineWidth: 1))
                            .padding(8)
                    }
                    // Touches go through the turn as well, so overlapping covers take their own. (Coda)
                    .contentShape(Rectangle())
                    .onTapGesture { onTap(entry.index, entry.playlist) }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(Text(verbatim: entry.playlist.name))
                    .accessibilityAddTraits(.isButton)
                    .accessibilityAction { onTap(entry.index, entry.playlist) }
                    .projectionEffect(ProjectionTransform(geometry.transform(distance)))
                    .offset(x: geometry.center.x - geometry.side / 2 + geometry.x(distance),
                            y: geometry.center.y - geometry.side / 2)
                    .zIndex(-Double(abs(distance)))
            }
            // Play button for the centred playlist, pinned to the
            // centre slot's top-right corner. Above the covers, so its
            // tap never reaches the cover underneath (and never opens
            // the playlist as well as playing it).
            if !playlists.isEmpty {
                Button { onPlayTap(centredPlaylist) } label: {
                    Image(systemName: "play.fill")
                        .font(.system(size: 20, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 44, height: 44)
                        .background(.black.opacity(0.45), in: Circle())
                }
                .buttonStyle(.plain)
                .padding(10)
                .accessibilityLabel("播放歌单")
                .position(x: geometry.center.x + geometry.side / 2 - 32,
                          y: geometry.center.y - geometry.side / 2 + 32)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    /// The playlist nearest the centre slot — the one the play button
    /// plays. Resolved at tap time, never cached: the row moves.
    private var centredPlaylist: PlaylistSummary {
        playlists[min(playlists.count - 1, max(0, Int(position.rounded())))]
    }

    private var entries: [(index: Int, playlist: PlaylistSummary)] {
        geometry.visible(around: position, count: playlists.count).map { (index: $0, playlist: playlists[$0]) }
    }
}

// MARK: - LandscapePlaylistCoverFlowCover (Coda's CoverFlowCover, playlists)

/// A playlist cover standing on a polished floor, after Coda's
/// `CoverFlowCover`: the face, with its reflection below it (the face
/// flipped vertically and faded).
private struct LandscapePlaylistCoverFlowCover: View {
    let playlist: PlaylistSummary
    let side: CGFloat
    let floor: CGFloat
    let reflectionRatio: CGFloat

    var body: some View {
        VStack(spacing: 1) {
            face
            reflection
        }
        .frame(width: side)
    }

    private var face: some View {
        faceImage
            .frame(width: side, height: side)
            .clipShape(RoundedRectangle(cornerRadius: min(14, max(6, side * 0.045)), style: .continuous))
            .shadow(color: .black.opacity(0.32), radius: 22, y: 12)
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
    }

    @ViewBuilder
    private var faceImage: some View {
        if let url = playlist.coverURL?.resizedImageURL(768) {
            CachedAsyncImage(url: url, animated: false)
        } else {
            Rectangle()
                .fill(Color(white: LandscapeCoverFlowReflection.placeholder(floor: floor)))
                .overlay(
                    Image(systemName: "music.note")
                        .font(.system(size: side * 0.2, weight: .medium))
                        .foregroundStyle(Color(white: Double(1 - floor)).opacity(0.25))
                )
        }
    }
}

#endif
