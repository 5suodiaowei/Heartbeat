// SPDX-License-Identifier: GPL-3.0-only
#if os(iOS)
import Combine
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
    /// the caption below the row. The centre sits 16pt lower than Coda's:
    /// the song page's back button now matches the system navigation
    /// back button's place (46pt circle, 41pt from the left, 23pt from
    /// the top, so its bottom edge is at 69pt), and the side covers —
    /// the ones that pass under that corner while swiping — must clear
    /// it. On this phone (932×430) a side cover's top moves from ~60pt
    /// to ~76pt, ~7pt below the button; the caption follows via
    /// `coverBottom` and still ends ~12pt above the bottom row. Both
    /// flows (song and playlist) share this geometry, so the covers
    /// stay in the same place across the push/pop between them.
    init(size: CGSize) {
        let side = max(60, min(size.height * 0.66, size.width * 0.46))
        self.side = side
        self.center = CGPoint(x: size.width / 2, y: max(side / 2 + 8, size.height * 0.46) + 16)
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
        DispatchQueue.main.async {
            IMusicHaptics.selectionTick()
        }
    }

    @MainActor func prepareFeedback() {
        IMusicHaptics.prepareSelection()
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
    /// Whether playback is running, for the centred cover's corner
    /// button: on the playing song it mirrors the bottom row
    /// (pause while playing, play while paused) instead of always
    /// showing play.
    let isPlaying: Bool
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
    /// Pause/resume, for the centred cover's corner button when the
    /// centred cover is the playing song. Tapping the cover itself
    /// still goes through `onCenterTap`; only the corner button
    /// toggles, like the bottom row's play/pause.
    var onTogglePlayPause: () -> Void = {}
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
        isPlaying: Bool = false,
        currentArtworkImage: PlatformImage?,
        currentArtworkTrackID: Int?,
        floorScheme: ColorScheme,
        onCenterTap: @escaping (Track) -> Void = { _ in },
        onTogglePlayPause: @escaping () -> Void = {},
        onSelectedTrackChange: @escaping (Track) -> Void = { _ in }
    ) {
        self.tracks = tracks
        self.currentTrackID = currentTrackID
        self.isPlaying = isPlaying
        self.currentArtworkImage = currentArtworkImage
        self.currentArtworkTrackID = currentArtworkTrackID
        self.floorScheme = floorScheme
        self.onCenterTap = onCenterTap
        self.onTogglePlayPause = onTogglePlayPause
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
                                           isPlaying: isPlaying,
                                           currentArtworkImage: currentArtworkImage,
                                           currentArtworkTrackID: currentArtworkTrackID,
                                           onTap: tap,
                                           onTogglePlayPause: onTogglePlayPause)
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
                        syncSelectionToCurrentTrack(id: currentTrackID)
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
            .onChange(of: currentTrackID) { newID in
                // A song change mid-drag is the one case the move below
                // cannot fix while the finger is down: the drag's own
                // publishes would then put the stale browsed cover back.
                // Remember it: the drag's publishes are gated in
                // publishTrack until the drag ends, when the row re-syncs
                // to the new song (see onEnded and the isTouching cancel
                // path above).
                // Sync to the new id handed in here, not to
                // `currentTrackID` re-read from self: the closure can
                // capture a stale host (the page does not re-evaluate
                // the host with the fresh id the instant the song
                // changes), and re-reading it would spring the row back
                // to the song that was playing before the tap instead
                // of the one just started.
                if isDragging { songChangedWhileDragging = true }
                syncSelectionToCurrentTrack(id: newID)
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
                    syncSelectionToCurrentTrack(id: currentTrackID)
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
    private func syncSelectionToCurrentTrack(id: Int?) {
        guard let id,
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
        syncSelectionToCurrentTrack(id: currentTrackID)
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
/// caption (the page has it elsewhere): each visible cover is turned by
/// the geometry, dimmed by distance and stacked by it. The centred
/// cover carries Coda's corner play button, which mirrors the bottom
/// row when the centred cover is the playing song.
private struct LandscapeCoverFlowStage: View, Animatable {
    var position: CGFloat
    let tracks: [Track]
    let geometry: LandscapeCoverFlowGeometry
    let motion: LandscapeCoverFlowMotion
    let floor: CGFloat
    let currentTrackID: Int?
    let isPlaying: Bool
    let currentArtworkImage: PlatformImage?
    let currentArtworkTrackID: Int?
    /// Tap on a cover, carrying the rendered cover's own track
    /// alongside its index: the track is the cover under the finger
    /// (see `tap`), the index is where that cover sits in `tracks`.
    let onTap: (Int, Track) -> Void
    /// Pause/resume from the centred cover's corner button when that
    /// cover is the playing song.
    let onTogglePlayPause: () -> Void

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
                    // top-right of its face. On any other song it plays
                    // that song (the same as tapping the centre cover
                    // itself); on the playing song it mirrors the bottom
                    // row — pause while playing, play while paused — so
                    // it never reads as "not playing" on the song that
                    // is.
                    .overlay(alignment: .topTrailing) {
                        if abs(distance) < 0.5 {
                            let isCurrentTrack = entry.track.id == currentTrackID
                            let showsPause = isCurrentTrack && isPlaying
                            Button {
                                ButtonHaptics.tap()
                                if isCurrentTrack {
                                    onTogglePlayPause()
                                } else {
                                    onTap(entry.index, entry.track)
                                }
                            } label: {
                                Image(systemName: showsPause ? "pause.fill" : "play.fill")
                                    .font(.system(size: 20, weight: .semibold))
                                    .foregroundStyle(.white)
                                    .frame(width: 44, height: 44)
                                    .background(.black.opacity(0.45), in: Circle())
                            }
                            .buttonStyle(.plain)
                            .padding(10)
                            .accessibilityLabel(showsPause ? "暂停" : "播放")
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
/// - One tap action only: tapping the centre card OPENS the playlist.
///   There is no play button on the cards (the song flow keeps its
///   corner play button; the playlist cards do not).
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
    @Environment(\.colorScheme) private var colorScheme

    init(
        playlists: [PlaylistSummary],
        initialPlaylistID: Int? = nil,
        onCenterTap: @escaping (PlaylistSummary) -> Void = { _ in },
        onSelectedPlaylistChange: @escaping (PlaylistSummary) -> Void = { _ in }
    ) {
        self.playlists = playlists
        self.initialPlaylistID = initialPlaylistID
        self.onCenterTap = onCenterTap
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
                                                   geometry: geometry, motion: motion, floor: LandscapeCoverFlowReflection.floor(colorScheme),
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
/// it. No play button on the cards: tapping the centre card opens the
/// playlist, and that is the only thing a tap on it does.
private struct LandscapePlaylistCoverFlowStage: View, Animatable {
    var position: CGFloat
    let playlists: [PlaylistSummary]
    let geometry: LandscapeCoverFlowGeometry
    let motion: LandscapeCoverFlowMotion
    let floor: CGFloat
    /// Tap on a cover, carrying the rendered cover's own playlist
    /// alongside its index.
    let onTap: (Int, PlaylistSummary) -> Void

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
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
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

// MARK: - Shared landscape 3D page chrome

/// A landscape 3D page is on screen. Read by the window (IOSMainWindow /
/// MainWindow) to hide the shell's own bottom chrome — the TabView
/// bottom-accessory mini-player on iOS 26+, the legacy bottom bar before
/// it, the compact chrome on iPad/Mac — so the 3D page's own bottom row
/// is the only mini-player on screen. Set by every 3D page root; the
/// value is OR-ed up the tree, so a pushed 3D page over another 3D page
/// still counts as active.
///
/// NOTE — this key is only read by `MainWindow` (iPad / Mac). The iPhone
/// shell (`IOSMainWindow`) does NOT read it: it hides its own chrome
/// from its own orientation reading instead (see there). Two things the
/// screenshots proved about this preference on iPhone — a preference set
/// inside a pushed `NavigationStack` destination never reaches the shell
/// (preferences do not cross the hosting-controller boundary a push
/// creates — the codebase says so itself at `MainWindow`'s
/// `CompactChromeHost`), so the 3D playlist detail page kept the shell
/// mini-player on top of its own row; and a preference read from a
/// hidden tab's `GeometryReader` goes stale, because a tab that is not
/// selected is not laid out again on rotation, so after rotating to
/// portrait the hidden landscape tab kept reporting true and the shell
/// kept the mini-player hidden (empty pill, portrait My page). The
/// 3D-page chrome below still sets this key, for MainWindow.
struct LandscapeCoverFlowActiveKey: PreferenceKey {
    static var defaultValue = false
    static func reduce(value: inout Bool, nextValue: () -> Bool) { value = value || nextValue() }
}

/// NOTE — there used to be a counted, app-wide "a landscape 3D page is
/// on screen" flag here (`LandscapeCoverFlowState`, with a
/// `landscapeCoverFlowActive(_:)` modifier pages called to hold a count),
/// read by the iPhone shell to hide its bottom chrome. It was deleted:
/// the shell now hides its chrome from its own orientation reading (see
/// `IOSMainWindow`), and the per-page counting kept going stale across
/// rotations — a pushed page's signal never arrived, a hidden tab's never
/// left — so the shell leaked its mini-player over the landscape row on
/// Home and lost it behind the tab bar on the way back to portrait.
/// Pages no longer report anything to the shell; they only draw their
/// own row. (`LandscapeNavigationBarHider` below still counts, but only
/// for the navigation bar, which the shell does not own.)

/// Hides the enclosing navigation bar while a landscape 3D page is on
/// screen, and restores it when the page leaves. SwiftUI's
/// `.toolbar(.hidden, for: .navigationBar)` cannot do this here:
/// `AppNavigationBarBackground` — applied to every destination by
/// `DestinationsModifier` and to the stack root by `appDestinations` —
/// forces `.toolbar(.visible, for: .navigationBar)` from OUTSIDE the
/// page, and the outer modifier wins. The screenshots prove it: the bar
/// still reserves ~77pt at the top and, on the My page, still shows the
/// "我的" title and the toolbar pill (一起听 / 听歌识曲 / 设置) over the
/// 3D page. Setting the UIKit property directly has no modifier to
/// fight with, and it also reclaims the bar's safe area — which is what
/// starved the covers (the page was laid out in the inset area, so the
/// centre cover came out ~37% of the screen height instead of Coda's
/// ~56%, with the title landing on top of the covers).
///
/// Counted, so a 3D page pushed over another 3D page cannot restore the
/// bar out from under the new page: each mounted page holds one count,
/// and the bar only comes back when the count reaches zero.
private struct LandscapeNavigationBarHider: UIViewControllerRepresentable {
    func makeUIViewController(context: Context) -> Controller { Controller() }

    func updateUIViewController(_ controller: Controller, context: Context) {
        controller.syncHidden()
        // Tab switches flip opacity in the same transaction that
        // updates representables; re-check after it commits, like
        // the chrome probe below.
        DispatchQueue.main.async { [weak controller] in
            controller?.syncHidden()
        }
    }

    static func dismantleUIViewController(_ controller: Controller, coordinator: ()) {
        controller.releaseHidden()
    }

    final class Controller: UIViewController {
        /// Pages currently holding each stack's bar hidden, counted
        /// per navigation controller: the three tab stacks each own
        /// a bar, and a single global count let a retained page in a
        /// hidden stack keep another stack's bar from ever being
        /// restored when its own 3D page popped.
        private static var activePagesByStack: [ObjectIdentifier: Int] = [:]
        private var hasRetained = false
        private weak var navigation: UINavigationController?

        private var stackCount: Int {
            guard let navigation else { return 0 }
            return Self.activePagesByStack[ObjectIdentifier(navigation)] ?? 0
        }
        /// Watches the bar while this page holds it hidden. SwiftUI
        /// re-applies its own toolbar visibility (`.visible`, forced
        /// from outside the page) during a push/pop transition, after
        /// `viewWillAppear`/`viewDidAppear` have already re-hidden the
        /// bar — so popping back to the My-page flow left the system
        /// bar (title + toolbar pill) drawn over the 3D page. Any
        /// un-hide while a 3D page still holds the bar is undone at
        /// once.
        private var barObservation: NSKeyValueObservation?

        override func loadView() {
            view = UIView()
            view.backgroundColor = .clear
            view.isUserInteractionEnabled = false
            view.isAccessibilityElement = false
            view.accessibilityElementsHidden = true
        }

        override func viewWillAppear(_ animated: Bool) {
            super.viewWillAppear(animated)
            syncHidden()
        }

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            syncHidden()
        }

        override func viewDidLayoutSubviews() {
            super.viewDidLayoutSubviews()
            syncHidden()
        }

        /// Hold the bar hidden only while this page is the one on
        /// screen. A covered or hidden-tab 3D page used to retain
        /// unconditionally — rotating to landscape mounts the
        /// library flow under whatever page is pushed over it, and
        /// its hider (plus the KVO re-hide) stripped the navigation
        /// bar, back button included, off the visible page.
        fileprivate func syncHidden() {
            if view.isOnScreenForChrome {
                retainHidden()
            } else {
                releaseHidden()
            }
        }

        /// Hold one count and hide the bar. Safe to call repeatedly and
        /// before the controller has joined the navigation hierarchy
        /// (the hide is retried on appear); the navigation controller
        /// is cached weakly so the release can still reach it after
        /// the controller has been detached.
        fileprivate func retainHidden() {
            if let navigationController { navigation = navigationController }
            guard let navigation else { return }
            if !hasRetained {
                hasRetained = true
                Self.activePagesByStack[ObjectIdentifier(navigation), default: 0] += 1
            }
            reassertHidden()
            observeBar()
            // SwiftUI applies its toolbar visibility as the transition
            // runs and again as it completes; re-hide at the end too,
            // so the bar cannot be left showing over the page that
            // was popped back to.
            navigation?.transitionCoordinator?.animate(alongsideTransition: nil) { [weak self] _ in
                self?.reassertHidden()
            }
        }

        private func reassertHidden() {
            guard hasRetained, stackCount > 0 else { return }
            navigation?.setNavigationBarHidden(true, animated: false)
        }

        private func observeBar() {
            guard barObservation == nil, let bar = navigation?.navigationBar else { return }
            barObservation = bar.observe(\.isHidden, options: [.new]) { [weak self] bar, _ in
                guard let self, self.hasRetained, self.stackCount > 0, !bar.isHidden else { return }
                self.navigation?.setNavigationBarHidden(true, animated: false)
            }
        }

        /// Drop this page's count. The bar only comes back when no 3D
        /// page is holding it hidden any more.
        fileprivate func releaseHidden() {
            guard hasRetained else { return }
            hasRetained = false
            barObservation?.invalidate()
            barObservation = nil
            if let navigation {
                let key = ObjectIdentifier(navigation)
                Self.activePagesByStack[key] = max(0, (Self.activePagesByStack[key] ?? 0) - 1)
            }
            if stackCount == 0 {
                navigation?.setNavigationBarHidden(false, animated: false)
            }
        }
    }
}

/// Whether this page's own top bar / bottom row may draw. Every 3D
/// page draws its chrome at the same screen position, so during a
/// push/pop slide both pages' titles and bottom rows were on screen
/// at once, offset by the slide — doubled titles, doubled bottom
/// row. Only the page that most recently appeared owns the chrome;
/// the covered page's chrome is invisible (and untappable) until it
/// appears again. Defaults to true so the landscape tab roots, which
/// draw the bottom row without this chrome, are unaffected.
private struct LandscapeCoverFlowChromeVisibleKey: EnvironmentKey {
    static let defaultValue = true
}

extension EnvironmentValues {
    var landscapeCoverFlowChromeVisible: Bool {
        get { self[LandscapeCoverFlowChromeVisibleKey.self] }
        set { self[LandscapeCoverFlowChromeVisibleKey.self] = newValue }
    }
}

/// The 3D page currently owning the shared chrome positions (see
/// `LandscapeCoverFlowChromeVisibleKey`).
private final class LandscapeCoverFlowChromeOwner: ObservableObject {
    static let shared = LandscapeCoverFlowChromeOwner()
    @Published var owner: UUID?
}

private struct LandscapeCoverFlowPageChrome: ViewModifier {
    @State private var pageID = UUID()
    @ObservedObject private var chromeOwner = LandscapeCoverFlowChromeOwner.shared
    /// Read only to subscribe: the shell switches tabs by opacity
    /// alone, which fires no appear/layout in the covered stack, so
    /// a page that claimed the chrome kept owning it while hidden
    /// and the newly selected tab's 3D root (the library flow) drew
    /// no bottom row. The changing environment value makes SwiftUI
    /// update this modifier — and re-ask the probe — on every
    /// switch, in both the covered and the revealed stack.
    @Environment(\.selectedTab) private var selectedTab

    func body(content: Content) -> some View {
        content
            .environment(\.landscapeCoverFlowChromeVisible,
                         chromeOwner.owner == nil || chromeOwner.owner == pageID)
            .preference(key: LandscapeCoverFlowActiveKey.self, value: true)
            .background(LandscapeNavigationBarHider())
            // Claim the chrome only while this page is actually on
            // screen. Plain `onAppear` also fires for pages the user
            // cannot see — rotating to landscape swaps every retained
            // tab root (and the root covered by this push) into its
            // landscape branch, and whichever of those claimed last
            // hid THIS page's bottom row (the title/back button read
            // the environment from outside the modifier, so they
            // stayed visible and only the row vanished).
            .background(LandscapeChromeVisibilityProbe(selectedTab: selectedTab) { visible in
                if visible {
                    if chromeOwner.owner != pageID { chromeOwner.owner = pageID }
                } else if chromeOwner.owner == pageID {
                    chromeOwner.owner = nil
                }
            })
            .navigationBarBackButtonHidden(true)
            .toolbar(.hidden, for: .navigationBar)
            .toolbar(.hidden, for: .tabBar)
            .onDisappear {
                if chromeOwner.owner == pageID { chromeOwner.owner = nil }
            }
    }
}

/// Reports whether its page is the one on screen (see
/// `UIView.isOnScreenForChrome`), re-checked on appear, layout and
/// window changes — rotation and push/pop all pass through those.
private struct LandscapeChromeVisibilityProbe: UIViewControllerRepresentable {
    /// Carried only so a tab switch changes this view's inputs and
    /// SwiftUI calls `updateUIViewController` in every retained
    /// stack, covered or revealed (see the modifier above).
    var selectedTab: IOSTab?
    /// False while the owning page is not in its landscape branch:
    /// flipping it must re-report even if visibility itself did not
    /// change, or a page that was already on screen in portrait
    /// would never claim the chrome on rotating to landscape.
    var isActive: Bool = true
    var onVisibility: (Bool) -> Void

    func makeUIViewController(context: Context) -> Controller {
        let controller = Controller()
        controller.onVisibility = onVisibility
        return controller
    }

    func updateUIViewController(_ controller: Controller, context: Context) {
        controller.onVisibility = onVisibility
        if controller.isActive != isActive {
            controller.isActive = isActive
            controller.resetReport()
        }
        controller.report()
        // The opacity flip that reveals/covers this stack lands in
        // the same transaction but may not be on the UIView yet
        // while SwiftUI is still updating representables; re-check
        // once the transaction has committed.
        DispatchQueue.main.async { [weak controller] in
            controller?.report()
        }
    }

    static func dismantleUIViewController(_ controller: Controller, coordinator: ()) {
        controller.onVisibility = nil
    }

    final class Controller: UIViewController {
        var onVisibility: ((Bool) -> Void)?
        var isActive = true
        private var lastReported: Bool?

        func resetReport() { lastReported = nil }

        override func loadView() {
            view = UIView()
            view.backgroundColor = .clear
            view.isUserInteractionEnabled = false
            view.isAccessibilityElement = false
            view.accessibilityElementsHidden = true
        }

        override func viewWillAppear(_ animated: Bool) {
            super.viewWillAppear(animated)
            report()
        }

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            report()
        }

        override func viewDidLayoutSubviews() {
            super.viewDidLayoutSubviews()
            report()
        }

        func report() {
            let visible = view.isOnScreenForChrome
            guard visible != lastReported else { return }
            lastReported = visible
            // Never mutate the shared owner mid-layout; the claim
            // lands next runloop, before the next frame draws.
            DispatchQueue.main.async { [weak self] in
                guard let self, self.lastReported == visible else { return }
                self.onVisibility?(visible)
            }
        }
    }
}


/// Bottom row for a page that stays in its portrait layout in phone
/// landscape because its data is empty or still loading (playlist /
/// album / recents / cloud / downloads before their songs arrive,
/// the Qishui home, collections): the shell hides its chrome in
/// landscape, and the 3D branch that normally draws the row needs
/// songs, so without this the page had no tab bar or mini-player
/// until data landed. Unlike `LandscapeCoverFlowPageChrome` this
/// does NOT hide the navigation bar — the portrait layout keeps its
/// system back button and title. It claims the shared chrome the
/// same way, though: a covered 3D page (the library flow this page
/// was pushed from) still owns it, and a row that never claims
/// reads `landscapeCoverFlowChromeVisible == false` and stays
/// invisible. Only claims while `isActive` (phone landscape);
/// rotating back to portrait releases it.
private struct LandscapeBottomRowChrome: ViewModifier {
    let selected: LandscapeCoverFlowBottomRow.Item?
    let isActive: Bool
    let safeAreaInsets: EdgeInsets

    @State private var pageID = UUID()
    @ObservedObject private var chromeOwner = LandscapeCoverFlowChromeOwner.shared
    @Environment(\.selectedTab) private var selectedTab

    func body(content: Content) -> some View {
        content
            .environment(\.landscapeCoverFlowChromeVisible,
                         !isActive || chromeOwner.owner == nil || chromeOwner.owner == pageID)
            .preference(key: LandscapeCoverFlowActiveKey.self, value: isActive)
            .safeAreaInset(edge: .bottom) {
                if isActive {
                    LandscapeCoverFlowBottomRow(
                        selected: selected,
                        container: .safeArea(leading: safeAreaInsets.leading,
                                              bottom: safeAreaInsets.bottom)
                    )
                }
            }
            .background(LandscapeChromeVisibilityProbe(selectedTab: selectedTab, isActive: isActive) { visible in
                if visible && isActive {
                    if chromeOwner.owner != pageID { chromeOwner.owner = pageID }
                } else if chromeOwner.owner == pageID {
                    chromeOwner.owner = nil
                }
            })
            .onChange(of: isActive) { active in
                if !active && chromeOwner.owner == pageID { chromeOwner.owner = nil }
            }
            .onDisappear {
                if chromeOwner.owner == pageID { chromeOwner.owner = nil }
            }
    }
}

extension View {
    /// Chrome every landscape 3D page root applies: hide the navigation
    /// bar for real (see `LandscapeNavigationBarHider`), hide the tab
    /// bar, and hide the system bars. The navigation bar's own back
    /// button is hidden too — each 3D page draws its own circular back
    /// button. The tab-bar hide is a stateless modifier on the page
    /// (it already worked; it goes away with the page when popped).
    /// The shell's mini-player accessory is NOT hidden here: the iPhone
    /// shell hides it from its own orientation reading. The preference
    /// below stays, for MainWindow on iPad / Mac.
    func landscapeCoverFlowPageChrome() -> some View {
        modifier(LandscapeCoverFlowPageChrome())
    }

    /// Shared landscape bottom row for the portrait-layout branch
    /// (empty / loading data); see `LandscapeBottomRowChrome`.
    func landscapeBottomRowChrome(selected: LandscapeCoverFlowBottomRow.Item?,
                                  isActive: Bool,
                                  safeAreaInsets: EdgeInsets) -> some View {
        modifier(LandscapeBottomRowChrome(selected: selected,
                                          isActive: isActive,
                                          safeAreaInsets: safeAreaInsets))
    }
}

// MARK: - LandscapeMiniPlayerPill (compact centre pill)

/// The 3D pages' (and the landscape tab roots') mini-player pill:
/// Coda's compact capsule — cover, title + artist, and the prev /
/// play-pause / next controls built in. The pill FILLS the row's middle
/// slot (its width is the row's, not its content's): the title column
/// stretches to take whatever room is left, so the pill is the same
/// width on every page no matter how long the playing song's title is.
/// That is what made the row uneven before — the pill used to cap at
/// ~360pt and centre in the slot, so a short title left ~95pt gaps on
/// both sides while Coda's pill nearly fills the middle (412pt on a
/// 932pt screen).
///
/// Do NOT reuse `IOSMiniPlayerBar` here: it is a full-width bar whose
/// title expands to `.infinity`, so in the middle of the row it
/// ballooned to ~434pt with a huge empty gap between the title and the
/// transport buttons, and the whole row read as one garbled bar. This
/// pill keeps the same controls Coda's pill has (prev / play-pause /
/// next built in) in a capsule that fills its slot.
private struct LandscapeMiniPlayerPill: View {
    @EnvironmentObject private var player: PlayerService
    @Environment(\.colorScheme) private var colorScheme

    /// Black on light pages, white on dark (the 3D pages follow the
    /// scheme too, so the row stays readable on both).
    private var foreground: Color { colorScheme == .dark ? .white : .black }

    var body: some View {
        HStack(spacing: 10) {
            Button(action: { ButtonHaptics.tap(); showNowPlaying() }) {
                CachedAsyncImage(url: player.currentTrack?.album.picUrl?.resizedImageURL(128))
                    .frame(width: 36, height: 36)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("打开正在播放")

            Button(action: { ButtonHaptics.tap(); showNowPlaying() }) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(player.currentTrack?.name ?? String(localized: "未在播放"))
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(foreground)
                        .lineLimit(1)
                    Text(player.currentTrack?.artistNames ?? "Heartbeat")
                        .font(.caption)
                        .foregroundStyle(foreground.opacity(0.7))
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(.plain)

            PlayerTransportButton(icon: "backward.fill", label: "上一首", size: 20,
                                  width: 36, tint: foreground, height: 36, disabled: player.isFMMode,
                                  haptics: true, action: player.previous)
            PlayerPlayPauseButton(isPlaying: player.isPlaying, isLoading: player.showsPlaybackLoading,
                                  size: 20, width: 36, tint: foreground, height: 36,
                                  haptics: true, action: player.togglePlayPause)
            PlayerTransportButton(icon: "forward.fill", label: "下一首", size: 20,
                                  width: 36, tint: foreground, height: 36, haptics: true, action: player.next)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .modifier(FloatingGlassSurface(shape: Capsule()))
    }

    private func showNowPlaying() {
        guard player.hasCurrentTrack else { return }
        #if os(iOS)
        if #available(iOS 18.0, *) {
            player.showNowPlaying = true
        } else {
            withAnimation(NowPlayingPresentationMetrics.presentationAnimation) {
                player.showNowPlaying = true
            }
        }
        #else
        withAnimation(AppAnimation.smooth) { player.showNowPlaying = true }
        #endif
    }
}

// MARK: - LandscapeCoverFlowBottomRow (shared bottom row)

/// Coda's single bottom row, shared by every landscape 3D page — the
/// playlist-detail song flow, the My-page playlist flow, and the Cloud /
/// Recents / Downloads / Album song flows. Three tab icons on the left,
/// the mini-player pill in the centre, four section icons on the right.
/// The tab icons are Heartbeat's own (house / magnifyingglass /
/// person.crop.circle); the section icons are Heartbeat's sidebar icons
/// (cloud / clock.fill for recent / arrow.down.circle.fill for downloads
/// / star for collections) — not Coda's compass / music-note set.
///
/// Behaviour (Coda's, per the videos):
/// - The three tab icons SWITCH tabs: the tapped tab replaces the
///   current page with that tab's root — no push, no back step. They go
///   through `\.switchTab`, not `openDestination` (which APPENDS to the
///   current tab's path and is why the pages used to stack up). Tapping
///   the tab you are already on pops that tab to its root (the real tab
///   bar's `popToRoot` on re-select); on a tab root that is a visible
///   no-op.
/// - The four section icons open their pages as before (a push onto the
///   current tab), except the one for the page already on screen, whose
///   tap does nothing.
/// - The icon for the page on screen is RED (`Theme.accent`, the app's
///   own red) on a dark pill; the other icons stay white. Which icon
///   that is comes from `selected`: the My page passes `.account`, the
///   Cloud / Recents / Downloads pages pass their own section, and the
///   playlist / album detail pages pass nil — no tab or section item
///   represents them, so the row falls back to the tab they were
///   opened from (`\.currentTab`): inside a playlist opened from the
///   My page the account icon stays red, exactly as on the My page
///   outside, instead of losing its colour.
struct LandscapeCoverFlowBottomRow: View {
    /// The row item for the page showing this row, if one represents it.
    enum Item: Hashable {
        case home, search, account
        case cloud, recents, downloaded, collections
    }

    /// One set of numbers for the row on every page, measured from
    /// Coda's reference shots (home and 3D playlist, same row in
    /// both): 44pt icons, 8pt gaps inside a group, 10pt between a
    /// group and the pill, 10pt below the row, and an outer margin
    /// equal to the landscape side safe area (~59pt on this phone).
    /// The pill fills the middle slot, so the gaps never change with
    /// the playing song's title length.
    static let iconSize: CGFloat = 44
    static let iconSpacing: CGFloat = 8
    static let groupSpacing: CGFloat = 10
    static let bottomPadding: CGFloat = 10
    /// Smallest allowed outer margin, for phones with no side safe
    /// area.
    static let minimumHorizontalPadding: CGFloat = 16

    /// Where the row is being laid out. The row must land in exactly
    /// the same place on every page, but its containers differ: the
    /// tab roots (home / search / library) lay it out inside the
    /// system safe area, while the 3D pages lay it out full-screen
    /// (`.ignoresSafeArea()`). Handing both the same padding is what
    /// made the row differ per page — the tab roots counted the side
    /// safe area twice (59pt container inset + 59pt padding, icons
    /// ~118pt from the edge, pill squeezed) and the 3D song pages
    /// counted it not at all (their GeometryReader ignores the safe
    /// area, so its `safeAreaInsets.leading` reads 0 and the padding
    /// fell back to the 16pt minimum, icons hard against the edges).
    /// So the caller says which container it is, with the safe-area
    /// insets read from a GeometryReader that does NOT ignore the
    /// safe area, and the row works out the rest itself.
    enum Container {
        /// Inside the safe area (a `safeAreaInset` strip on a tab
        /// root): the container is already inset by `leading` on the
        /// sides and `bottom` below, so the row only tops the side
        /// margin up to the minimum and drops back down by the bottom
        /// inset, ending where the full-screen row ends.
        case safeArea(leading: CGFloat, bottom: CGFloat)
        /// Full-screen (a 3D page): nothing is inset yet, so the row
        /// applies the whole side margin itself.
        case fullScreen(leading: CGFloat)
    }

    let selected: Item?
    var container: Container = .fullScreen(leading: 0)

    /// Padding to add on each side so the outer margin — container
    /// inset plus this — is the same on every page: the side safe
    /// area, or the minimum where there is none.
    private var horizontalPadding: CGFloat {
        switch container {
        case .safeArea(let leading, _):
            return max(0, Self.minimumHorizontalPadding - leading)
        case .fullScreen(let leading):
            return max(Self.minimumHorizontalPadding, leading)
        }
    }

    /// How far to drop the row back down inside a safe-area
    /// container, so its distance from the screen's bottom edge
    /// matches the full-screen row's instead of sitting a home-
    /// indicator height higher. Capped so a keyboard-sized bottom
    /// inset (search) cannot drag the row down with it.
    private var bottomOffset: CGFloat {
        switch container {
        case .safeArea(_, let bottom):
            return min(bottom, 34)
        case .fullScreen:
            return 0
        }
    }

    @Environment(\.openDestination) private var openDestination
    @Environment(\.switchTab) private var switchTab
    /// The tab this page was opened from, for pages that pass no
    /// `selected` of their own (playlist / album details).
    @Environment(\.currentTab) private var currentTab
    @Environment(\.colorScheme) private var colorScheme
    /// False while another 3D page owns the chrome positions (push/pop
    /// transition): this row must not draw a second copy.
    @Environment(\.landscapeCoverFlowChromeVisible) private var chromeVisible

    /// Unselected icons: black in light mode, white in dark. The
    /// selected icon keeps the accent red either way.
    private var iconColor: Color { colorScheme == .dark ? .white : .black }

    /// The item lit red: the page's own `selected` when it passes one,
    /// otherwise the tab it was opened from, so entering a playlist
    /// from the My page keeps the account icon red inside.
    private var effectiveSelected: Item? {
        if let selected { return selected }
        switch currentTab {
        case .home: return .home
        case .search: return .search
        case .library: return .account
        case nil: return nil
        }
    }

    var body: some View {
        HStack(spacing: Self.groupSpacing) {
            HStack(spacing: Self.iconSpacing) {
                tabIcon("house", item: .home) { switchTab(.home) }
                tabIcon("magnifyingglass", item: .search) { switchTab(.search) }
                tabIcon("person.crop.circle", item: .account) { switchTab(.library) }
            }
            LandscapeMiniPlayerPill()
                .frame(maxWidth: .infinity)
            HStack(spacing: Self.iconSpacing) {
                sectionIcon("cloud", item: .cloud) { openDestination(.cloud) }
                sectionIcon("clock.fill", item: .recents) { openDestination(.recents) }
                sectionIcon("arrow.down.circle.fill", item: .downloaded) { openDestination(.downloaded) }
                sectionIcon("star", item: .collections) { openDestination(.collections) }
            }
        }
        .padding(.horizontal, horizontalPadding)
        .padding(.bottom, Self.bottomPadding)
        .offset(y: bottomOffset)
        .opacity(chromeVisible ? 1 : 0)
        .allowsHitTesting(chromeVisible)
    }

    /// A tab icon: always switches (the switch itself pops the current
    /// tab to its root when it is tapped again).
    private func tabIcon(_ systemName: String, item: Item, action: @escaping () -> Void) -> some View {
        rowIcon(systemName, item: item, action: action)
    }

    /// A section icon: opening the page already on screen does nothing
    /// instead of pushing the same page on top of itself.
    private func sectionIcon(_ systemName: String, item: Item, action: @escaping () -> Void) -> some View {
        rowIcon(systemName, item: item) {
            guard effectiveSelected != item else { return }
            action()
        }
    }

    /// A circular bottom-row button, Coda's shape, surfaced with the
    /// same floating Liquid Glass as the portrait tab bar (and the
    /// centre pill) instead of a flat translucent disc. The selected
    /// icon — the page on screen — is the app's accent red on a
    /// darker-tinted glass disc; the rest follow the scheme
    /// (black in light mode, white in dark).
    private func rowIcon(_ systemName: String, item: Item, action: @escaping () -> Void) -> some View {
        let isSelected = effectiveSelected == item
        return Button(action: { ButtonHaptics.tap(); action() }) {
            Image(systemName: systemName)
                .font(.system(size: 20, weight: .semibold))
                .foregroundStyle(isSelected ? Theme.accent : iconColor)
                .frame(width: Self.iconSize, height: Self.iconSize)
                .background(
                    isSelected ? Color.black.opacity(colorScheme == .dark ? 0.28 : 0.08) : Color.clear,
                    in: Circle()
                )
                .modifier(FloatingGlassSurface(shape: Circle()))
                .overlay {
                    if isSelected {
                        Circle().stroke(iconColor.opacity(0.15), lineWidth: 1)
                    }
                }
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

// MARK: - LandscapeSongCoverFlowPage (shared song flow page)

/// A landscape 3D song-flow page, shared by the playlist detail, Cloud
/// Drive, Recent Plays, Downloads and Album pages: the list's songs in
/// the same Coda cover flow (`LandscapeCoverFlowHost`), the playlist
/// title up top, the browsed song below the flow, and the shared bottom
/// row. Tapping the centre cover (or its corner play button) plays the
/// list from that song; the caller supplies the playback call, so the
/// source/context stays each list's own (playlist / cloud / recents /
/// none for downloads / album).
///
/// Layout (Coda's, measured from the reference): the flow is sized from
/// the FULL screen — the page reads its size from an inner GeometryReader
/// that ignores the safe area, never from the NavigationStack's inset
/// content size. That is the whole cover-size fix: sized from the inset
/// area the centre cover came out ~37% of the screen height; sized from
/// the full screen it is ~56%, the title sits fully clear above the
/// covers, and the caption sits below them clear of the bottom row.
/// The navigation bar and the shell's bottom chrome are hidden by the
/// page chrome (see `landscapeCoverFlowPageChrome`), so the page owns
/// the whole screen and the only mini-player is the bottom row's pill.
struct LandscapeSongCoverFlowPage: View {
    /// The page title (playlist / album name, or the list's own name).
    let title: String
    /// The list's songs, in list order.
    let tracks: [Track]
    /// Play the list from this song (centre-cover tap calls it; the
    /// corner button calls it too unless the centred cover is the
    /// playing song, where it pauses/resumes instead).
    var onPlayTrack: (Track) -> Void = { _ in }
    /// The bottom-row item for this page, if one represents it (nil for
    /// playlist / album detail: no tab or section owns them).
    var selectedRowItem: LandscapeCoverFlowBottomRow.Item? = nil

    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    /// False while another 3D page owns the chrome positions (push/pop
    /// transition): this page's title/back button must not draw a
    /// second copy over the current page's.
    @Environment(\.landscapeCoverFlowChromeVisible) private var chromeVisible

    /// Page background / foreground follow the scheme: black page
    /// with white text in dark mode, white page with black text in
    /// light.
    private var pageBackground: Color { colorScheme == .dark ? .black : .white }
    private var pageForeground: Color { colorScheme == .dark ? .white : .black }
    /// The cover the flow is centred on (browsed, not necessarily
    /// playing). Shown under the flow; nil falls back to the playing song.
    @State private var browsedTrack: Track?
    /// The playing song's id, kept in `@State` so the host's input
    /// updates the moment the song changes. The page deliberately does
    /// NOT observe the whole player (`@ObservedObject` would re-render
    /// this 3D page on every progress tick); it only subscribes to the
    /// track id, deduplicated, so the flow re-syncs exactly when the
    /// song changes. Without this the host keeps the id of the song
    /// that was playing when the page was laid out, and a later sync
    /// springs the row back to that old song after the user tapped a
    /// new one.
    @State private var currentTrackID: Int? = PlayerService.shared.currentTrack?.id
    /// Play/pause state for the centred cover's corner button, kept
    /// the same deduplicated way as `currentTrackID` above: it only
    /// changes on play/pause, never on progress ticks.
    @State private var isPlaying: Bool = PlayerService.shared.isPlaying
    private let player = PlayerService.shared

    var body: some View {
        // The outer reader reads the real side safe area for the
        // bottom row; the inner one ignores it for the full-screen
        // flow size. Reading `safeAreaInsets` from the ignoring
        // reader gives 0, which is what left the row's icons hard
        // against the screen edges on these pages.
        GeometryReader { safeAreaProxy in
            GeometryReader { proxy in
                content(size: proxy.size, safeAreaLeading: safeAreaProxy.safeAreaInsets.leading)
            }
            .ignoresSafeArea()
        }
        .landscapeCoverFlowPageChrome()
        .onReceive(player.$currentTrack.map { $0?.id }.removeDuplicates()) { id in
            currentTrackID = id
        }
        .onReceive(player.$isPlaying.removeDuplicates()) { playing in
            isPlaying = playing
        }
    }

    private func content(size: CGSize, safeAreaLeading: CGFloat) -> some View {
        // Coda's geometry on the flow area (top 85% of the screen):
        // side ~56% of screen height, centre cover large like Coda's.
        // `size` is the FULL screen here (the outer GeometryReader
        // ignores the safe area), not the NavigationStack's inset size.
        let flowSize = CGSize(width: size.width, height: size.height * 0.85)
        let geometry = LandscapeCoverFlowGeometry(size: flowSize)
        let coverBottom = geometry.center.y + geometry.side / 2
        return ZStack {
            pageBackground.ignoresSafeArea()
            // The 3D flow, top 85% of the screen.
            LandscapeCoverFlowHost(
                tracks: tracks,
                currentTrackID: currentTrackID,
                isPlaying: isPlaying,
                currentArtworkImage: nil,
                currentArtworkTrackID: nil,
                // Floor shading follows the page background.
                floorScheme: colorScheme,
                onCenterTap: onPlayTrack,
                onTogglePlayPause: player.togglePlayPause,
                onSelectedTrackChange: { track in browsedTrack = track }
            )
            .frame(width: flowSize.width, height: flowSize.height)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            // Top bar: centred title at the very top (unchanged), plus
            // one circular back button matched to the system navigation
            // back button on the search tab's subpages (measured from
            // the 排行榜 page: 46pt circle, 41pt from the left edge,
            // 23pt from the top). The button is overlaid separately so
            // matching that lower position does not drag the title down
            // with it. It carries the same floating Liquid Glass as the
            // portrait tab bar and the bottom row, and the flow's
            // centre is lowered (see `LandscapeCoverFlowGeometry`) so
            // swiping covers clear the button's bottom edge.
            HStack {
                Color.clear.frame(width: 44, height: 44)
                Spacer()
                Text(title)
                    .font(.system(size: 20, weight: .bold))
                    .foregroundStyle(pageForeground)
                    .lineLimit(1)
                Spacer()
                // Balance the title row so the title stays centred.
                Color.clear.frame(width: 44, height: 44)
            }
            .padding(.leading, 44)
            .padding(.trailing, 44)
            .padding(.top, 4)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .overlay(alignment: .topLeading) {
                Button { ButtonHaptics.tap(); dismiss() } label: {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 20, weight: .semibold))
                        .foregroundStyle(pageForeground)
                        .frame(width: 46, height: 46)
                        .modifier(FloatingGlassSurface(shape: Circle()))
                        .contentShape(Circle())
                }
                .padding(.leading, 41)
                .padding(.top, 23)
            }
            .opacity(chromeVisible ? 1 : 0)
            .allowsHitTesting(chromeVisible)
            // Caption: the browsed song, just below the centre cover.
            VStack(spacing: 4) {
                Text(browsedTrack?.name ?? player.currentTrack?.name ?? "")
                    .font(.system(size: 20, weight: .bold))
                    .foregroundStyle(pageForeground)
                    .lineLimit(1)
                Text(browsedTrack?.artistNames ?? player.currentTrack?.artistNames ?? "")
                    .font(.system(size: 15))
                    .foregroundStyle(pageForeground.opacity(0.7))
                    .lineLimit(1)
            }
            .position(x: size.width / 2, y: coverBottom + 12 + 24)
            // Single bottom row (shared), laid out full-screen here;
            // the row turns that into the same outer margin every
            // other page gets (see `Container`). The page only pins
            // it to the bottom.
            LandscapeCoverFlowBottomRow(
                selected: selectedRowItem,
                container: .fullScreen(leading: safeAreaLeading)
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        }
    }
}

#endif
