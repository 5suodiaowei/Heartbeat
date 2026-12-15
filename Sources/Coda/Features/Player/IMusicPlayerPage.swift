#if os(iOS)
import AVFoundation
import AVKit
import MediaPlayer
import SwiftUI
import UIKit

// MARK: - player page, ported 1:1 (layout, controls, animations)
//
// (appleMusicCompactLayout and its dependencies). Wired to Coda's PlayerService.
// The quality picker is a system Menu on the scrubber pill, like Coda's
// NowPlayingQualityControl (the old full-screen sheet is gone).
// iOS 16 compatible: haptics use UIImpactFeedbackGenerator, symbol effects use
// Coda's PlayerSymbolTransition / PlayerSymbolBounce modifiers.

/// Motion vocabulary for the player. Springs, not eases: the system player
/// moves with a soft settle, and one shared set keeps every part in step.
enum IMusicMotion {
    /// Song ↔ lyrics page change, deck show/hide, artwork move.
    static let page = Animation.spring(response: 0.5, dampingFraction: 0.86)
    /// Sung lyric line swelling in while the previous one relaxes.
    static let lyricEmphasis = Animation.spring(response: 0.55, dampingFraction: 0.78)
    /// Artwork growing back when playback resumes (slight overshoot).
    static let artworkPlay = Animation.spring(response: 0.55, dampingFraction: 0.66)
    /// Artwork receding when paused (no overshoot).
    static let artworkPause = Animation.spring(response: 0.5, dampingFraction: 0.9)
    /// Lyric auto-scroll to the sung line.
    static let lyricScroll = Animation.spring(response: 0.6, dampingFraction: 0.9)
}

/// Shared press timing: a fast, damped press and a softer release with a
/// little overshoot, the feel of system controls.
enum IMusicPressMotion {
    static let down = Animation.spring(response: 0.18, dampingFraction: 0.86)
    static let release = Animation.spring(response: 0.42, dampingFraction: 0.62)
}

/// Haptics at the strength chosen in 设置 → 播放与音频 → 触感反馈.
/// `.sensoryFeedback` is iOS 17+; Coda targets iOS 16, so the generators
/// are used directly. `.off` silences `lightImpact()` call sites; the
/// transport (上一首/下一首/播放暂停) and player-page favourite buttons
/// call `alwaysImpact()` instead and tick regardless of the setting.
enum IMusicHaptics {
    /// Ticks closer together than this are one tap seen twice (the button
    /// itself plus the song/page/favourite it triggers), so only the
    /// first lands. Deliberate repeat taps are slower than this.
    private static let coalesceInterval: TimeInterval = 0.15
    private static let impactLock = NSLock()
    private static var lastImpactAt: TimeInterval = 0

    /// Button/menu-item tap (every tappable control routes through here).
    static func lightImpact() {
        let strength = HapticStrength.current
        guard strength != .off else { return }
        impact(strength)
    }

    /// Transport / player-page favourite tap: always ticks, even when
    /// 触感反馈 is off (at light strength then; a chosen medium/heavy
    /// strength still applies). Never coalesced away: a fixed-feedback
    /// button must tick on every tap, even one landing inside the
    /// 150 ms window of a previous tick.
    static func alwaysImpact() {
        let strength = HapticStrength.current
        impact(strength == .off ? .light : strength, bypassCoalesce: true)
    }

    /// Generators kept alive and prepared between ticks: a fresh,
    /// unprepared generator's first impact can land late or not at
    /// all, which read as the favourite star not ticking.
    private static let lightGenerator = UIImpactFeedbackGenerator(style: .light)
    private static let mediumGenerator = UIImpactFeedbackGenerator(style: .medium)
    private static let heavyGenerator = UIImpactFeedbackGenerator(style: .heavy)

    private static func impact(_ strength: HapticStrength, bypassCoalesce: Bool = false) {
        let now = ProcessInfo.processInfo.systemUptime
        impactLock.lock()
        let coalesced = !bypassCoalesce && now - lastImpactAt < coalesceInterval
        if !coalesced { lastImpactAt = now }
        impactLock.unlock()
        guard !coalesced else { return }
        let generator: UIImpactFeedbackGenerator
        switch strength {
        case .off: return
        case .light: generator = lightGenerator
        case .medium: generator = mediumGenerator
        case .heavy: generator = heavyGenerator
        }
        generator.prepare()
        generator.impactOccurred()
        generator.prepare()
    }

    /// Kept warm between cover-flow ticks so each click lands on time.
    private static let selectionGenerator = UISelectionFeedbackGenerator()

    static func prepareSelection() {
        guard HapticStrength.current != .off else { return }
        selectionGenerator.prepare()
    }

    /// One cover passing the center of the 3D flow: a selection click at
    /// light strength, stepping up to impacts above that.
    static func selectionTick() {
        switch HapticStrength.current {
        case .off: return
        case .light:
            selectionGenerator.selectionChanged()
            selectionGenerator.prepare()
        case .medium: UIImpactFeedbackGenerator(style: .light).impactOccurred()
        case .heavy: UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        }
    }

    /// Song-recognition success. The notification pattern is fixed by the
    /// system, so only `.off` changes it (silence).
    static func notificationSuccess() {
        guard HapticStrength.current != .off else { return }
        UINotificationFeedbackGenerator().notificationOccurred(.success)
    }
}

/// Transport buttons in the player: a translucent circle swells behind the
/// glyph while pressed and the glyph dips, like the system player.
struct IMusicTransportButtonStyle: ButtonStyle {
    var highlightDiameter: CGFloat = 76

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.86 : 1)
            .background {
                Circle()
                    .fill(.white.opacity(configuration.isPressed ? 0.16 : 0))
                    .frame(width: highlightDiameter, height: highlightDiameter)
                    .scaleEffect(configuration.isPressed ? 1 : 0.6)
            }
            .animation(
                configuration.isPressed ? IMusicPressMotion.down : IMusicPressMotion.release,
                value: configuration.isPressed
            )
    }
}

extension ButtonStyle where Self == IMusicTransportButtonStyle {
    static var imusicPlayerTransport: IMusicTransportButtonStyle { IMusicTransportButtonStyle() }
}

// MARK: - PlayerService adapters (API surface, backed by Coda)

extension PlayerService {
    /// Currently requested quality tier (the `currentQuality`).
    var imusicCurrentQuality: AudioQuality { SettingsManager.shared.audioQuality }

    /// LX-style identifier of the requested tier (the `requestedQuality`).
    var imusicRequestedQuality: String? { SettingsManager.shared.audioQuality.lxType }

    /// Coda has no separate resolving flag; buffering is the equivalent state
    /// for the quality badge ("检测中").
    var imusicIsResolvingSource: Bool { isBuffering }

    /// Switch the current track to the given quality (the `selectQuality`).
    func imusicSelectQuality(_ quality: AudioQuality) {
        Task { await switchAudioQuality(to: quality, alwaysHighest: false) }
    }

    /// Tiers the current source advertises for the current track
    /// (the `availableQualitiesForCurrentTrack`). Same sources as
    /// NowPlayingQualityControl: the serving unblock source, else NetEase.
    /// Returns the options with their unified titles (measured bitrate,
    /// e.g. "无损 · 约 792 kbps") so the portrait menu shows exactly the
    /// same rows as the landscape menu instead of the platform's own
    /// labels ("无损 FLAC" / "极高 · 320 kbps"). Both sources already
    /// return unified options (ascending, deduplicated), so the portrait
    /// menu's row order is unchanged.
    func imusicAvailableQualities() async -> [AudioQualityOption] {
        guard let track = currentTrack else { return [] }
        let id = track.id
        if let source = currentUnblockSourceID {
            let options = await UnblockResolver.qualityOptions(for: track, source: source)
            guard !Task.isCancelled, currentTrack?.id == id,
                  currentUnblockSourceID == source else { return [] }
            return options
        }
        do {
            let options = try await NeteaseAPI.songAudioQualityOptions(id: id)
            guard !Task.isCancelled, currentTrack?.id == id else { return [] }
            return options
        } catch {
            return []
        }
    }
}

// MARK: - Track swipe

/// Horizontal intent belongs to track navigation, never to the lyrics toggle.
enum IMusicTrackSwipePolicy {
    static func direction(translation: CGSize, predicted: CGSize) -> Int? {
        guard translation.width.isFinite, translation.height.isFinite,
              predicted.width.isFinite, predicted.height.isFinite, abs(translation.width) >= 24,
              abs(translation.width) > abs(translation.height) * 1.5 else { return nil }
        let x = translation.width
        guard abs(x) >= 64 || (abs(predicted.width) >= 180 && x * predicted.width > 0) else { return nil }
        return x < 0 ? 1 : -1
    }
}

/// Horizontal layout for a two-lane title carousel. Keeping the track names in
/// separate viewport-width cells makes their gutter invariant under dragging.
struct IMusicTrackTitleSwipeLayout {
    let width: CGFloat
    let gap: CGFloat
    let direction: Int
    let translation: CGFloat

    var stripOffset: CGFloat {
        direction > 0 ? translation : -(width + gap) + translation
    }
}

struct IMusicTrackSwipeSession {
    let revision: UInt
    var isInvalidated = false
    private(set) var isHorizontal: Bool?

    mutating func update(translation: CGSize) {
        if isHorizontal == nil {
            isHorizontal = abs(translation.width) > abs(translation.height) * 1.5
        }
    }

    func direction(translation: CGSize, predicted: CGSize, currentRevision: UInt) -> Int? {
        guard !isInvalidated, revision == currentRevision, isHorizontal == true else { return nil }
        return IMusicTrackSwipePolicy.direction(translation: translation, predicted: predicted)
    }
}

/// One upper-surface carousel. Vertical drags remain available to the native
/// collapse recognizer; a cancelled drag springs back without changing tracks.
struct IMusicTrackSwipe: ViewModifier {
    let revision: UInt
    let enabled: Bool
    let canGoBack: Bool
    let canGoForward: Bool
    /// Keep artwork stationary while the track-title row previews the queue.
    var movesContent = true
    let onCommit: (Int) -> Void
    var onDragChange: (CGFloat) -> Void = { _ in }
    var onDragEnd: () -> Void = {}
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @GestureState private var isDragging = false
    @State private var session: IMusicTrackSwipeSession?
    @State private var drag: CGFloat = 0
    @State private var settling: CGFloat = 0
    @State private var commitTask: Task<Void, Never>?

    func body(content: Content) -> some View {
        GeometryReader { geometry in
            content
                .frame(width: geometry.size.width, height: geometry.size.height)
                .offset(x: reduceMotion || !movesContent ? 0 : settling + drag)
                .opacity(reduceMotion || !movesContent
                         ? 1
                         : 1 - min(abs(settling + drag) / max(1, geometry.size.width), 1) * 0.3)
                .simultaneousGesture(
                    DragGesture(minimumDistance: 18, coordinateSpace: .global)
                        .updating($isDragging) { _, state, _ in state = true }
                        .onChanged { value in
                            guard enabled, commitTask == nil else { return }
                            if session == nil { session = IMusicTrackSwipeSession(revision: revision) }
                            session?.update(translation: value.translation)
                            guard session?.isHorizontal == true, session?.isInvalidated == false else { return }
                            onDragChange(value.translation.width)
                            let available = value.translation.width < 0 ? canGoForward : canGoBack
                            withTransaction(Transaction(animation: nil)) {
                                drag = value.translation.width * (available ? 0.75 : 0.12)
                            }
                        }
                        .onEnded { value in
                            let direction = session?.direction(translation: value.translation,
                                                               predicted: value.predictedEndTranslation,
                                                               currentRevision: revision)
                            session = nil
                            guard enabled, commitTask == nil, let direction,
                                  (direction > 0 ? canGoForward : canGoBack) else {
                                onDragEnd()
                                withAnimation(reduceMotion ? nil : IMusicMotion.page) { drag = 0 }
                                return
                            }
                            withTransaction(Transaction(animation: nil)) { settling = drag; drag = 0 }
                            withAnimation(reduceMotion ? nil : .easeIn(duration: 0.16)) {
                                settling = reduceMotion ? 0 : (direction > 0 ? -1 : 1) * geometry.size.width
                            }
                            commitTask = Task { @MainActor in
                                do { try await Task.sleep(for: .milliseconds(reduceMotion ? 0 : 160)) }
                                catch { return }
                                guard !Task.isCancelled else { return }
                                commitTask = nil
                                withTransaction(Transaction(animation: nil)) {
                                    settling = reduceMotion ? 0 : (direction > 0 ? 1 : -1) * geometry.size.width * 0.3
                                }
                                onCommit(direction)
                                onDragEnd()
                                withAnimation(reduceMotion ? nil : .spring(response: 0.38, dampingFraction: 0.9)) { settling = 0 }
                            }
                        }
                )
        }
        .clipped()
        .onChange(of: revision) { _ in
            session?.isInvalidated = true
            onDragEnd()
            commitTask?.cancel()
            commitTask = nil
            withAnimation(reduceMotion ? nil : IMusicMotion.page) { drag = 0; settling = 0 }
        }
        .onChange(of: enabled) { enabled in
            guard !enabled else { return }
            session?.isInvalidated = true
            onDragEnd()
            commitTask?.cancel()
            commitTask = nil
            withAnimation(reduceMotion ? nil : IMusicMotion.page) { drag = 0; settling = 0 }
        }
        .onChange(of: isDragging) { active in
            if !active {
                // onEnded gets first refusal. A cancelled recognizer has no
                // onEnded; clear its session on the following main-loop turn.
                DispatchQueue.main.async {
                    guard !isDragging else { return }
                    session = nil
                    onDragEnd()
                    withAnimation(reduceMotion ? nil : IMusicMotion.page) { drag = 0 }
                }
            }
        }
        .onDisappear {
            commitTask?.cancel()
            commitTask = nil
            session = nil
            drag = 0
            settling = 0
            onDragEnd()
        }
    }
}

/// Only the active portrait page supplies an anchor. No cached screen-space
/// rectangles can survive a rotation, safe-area change or controls reveal.
private struct IMusicPlayerArtworkAnchorKey: PreferenceKey {
    static var defaultValue: Anchor<CGRect>? { nil }

    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) {
        if let next = nextValue() { value = next }
    }
}

/// Lyric line frames used only for tap hit-testing. Mutating it does not
/// invalidate any view.
private final class IMusicLyricLineFrameStore {
    var frames: [Int: CGRect] = [:]
}

/// While playing, read the live clock for smooth rendering. While paused,
/// prefer the published value so an asynchronous seek completion can
/// invalidate the scrubber and leave it on the settled position.
enum IMusicPlaybackPositionPolicy {
    static func displayPosition(
        isPlaying: Bool,
        isSeeking: Bool = false,
        livePosition: TimeInterval,
        publishedPosition: TimeInterval
    ) -> TimeInterval {
        let candidate = isPlaying && !isSeeking ? livePosition : publishedPosition
        guard candidate.isFinite else {
            return publishedPosition.isFinite ? max(0, publishedPosition) : 0
        }
        return max(0, candidate)
    }
}

// MARK: - Main layout (appleMusicCompactLayout, portrait iPhone)

/// The Apple Music-style player page, wired to Coda's PlayerService.
/// Portrait iPhone only; iPad/macOS keep Coda's own layouts.
/// The "…" menu is Coda's `NowPlayingTrackMoreMenu` (kept as-is per the
/// user's instruction), not the menu. The quality picker sheet is
/// The `QualityPickerSheet` (kept as-is).
/// Favourite star, observing AccountStore on its own: `likedTrackIDs`
/// changing used to re-render the whole player page (artwork, blurred
/// background, lyrics deck) in the same frame the symbol replace+bounce
/// started, which is what made the animation stutter. Isolated here, a
/// like toggle only re-renders this button. Animation unchanged.
private struct IMusicLikeStarButton: View {
    @EnvironmentObject private var account: AccountStore
    let trackID: Int
    let compact: Bool

    var body: some View {
        let liked = account.likedTrackIDs.contains(trackID)
        Button {
            ButtonHaptics.alwaysTap()
            Task { await account.toggleLike(trackID: trackID) }
        } label: {
            Image(systemName: liked ? "star.fill" : "star")
                .font(.system(size: compact ? 15 : 20, weight: .semibold))
                .foregroundStyle(.white.opacity(liked ? 1 : 0.9))
                .modifier(PlayerSymbolTransition(symbol: liked ? "star.fill" : "star"))
                .modifier(PlayerSymbolBounce(trigger: liked ? 1 : 0))
                .frame(width: compact ? 30 : 34, height: compact ? 30 : 34)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.pressable)
        .accessibilityLabel(liked ? "取消收藏" : "收藏")
    }
}

struct IMusicPlayerPage: View {
    @EnvironmentObject private var player: PlayerService
    @ObservedObject private var lyricsCursor = PlayerService.shared.lyricsCursor
    @EnvironmentObject private var settings: SettingsManager
    @StateObject private var motionFrameRate = IMusicFrameRateLease()

    let onOpenDestination: (Destination) -> Void
    var onAddToPlaylist: (() -> Void)? = nil
    var onShowComments: (() -> Void)? = nil

    @State private var artworkImage: PlatformImage?
    @State private var artworkSourceKey: String?
    /// Track id the current artworkImage was loaded for. loadArtwork only
    /// sets the image/key for the track it loaded, so this — not the
    /// image's mere presence — proves the cover on screen belongs to the
    /// current song (the search-fallback cover's URL differs from the
    /// track's own picUrl, so the URL alone can't prove it).
    @State private var artworkTrackID: Int?
    /// Track ids whose cover search already came back empty (no
    /// artist-matching hit, or the hit had no cover). A coverless song
    /// used to re-search on every play, so a miss is remembered for
    /// the life of this page instead of hitting the network again.
    @State private var artworkNotFoundTrackIDs: Set<Int> = []
    /// In-flight automatic ripple cover transition (eujinco ripple):
    /// from the cover on screen to the new song's cover, origin at the
    /// cover centre. While one runs, a newer cover is remembered in
    /// ripplePendingCover and transitions after it finishes — the running
    /// transition is never restarted or cut short, like the original
    /// model's registerTap guard.
    @State private var rippleTransition: RippleCoverTransition?
    @State private var ripplePendingCover: RipplePendingCover?
    /// MeloX-style cover pop: 1.0 → 1.055 → 1.0 when a song starts playing.
    /// Multiplies the paused/playing base scale (0.74 / 1.0); reset to 1
    /// only when a pop is actually about to run (inside
    /// animateArtworkBounce, after its guard) so a new pop never starts
    /// mid-overshoot — never on pause, where the pause spring owns the
    /// settle back to 1.
    @State private var artworkBounceScale: CGFloat = 1
    /// `.task(id:)` needs an Equatable id and tuples don't conform, so
    /// the bounce trigger is a named struct (same pattern as
    /// AccountIdentity in ListenTogetherAppCoordination.swift).
    /// artworkTrackID is in the key on purpose: same-album consecutive
    /// songs share the cover URL, so when loadArtwork's early return
    /// records the new track id, the key change re-fires the task and
    /// the pop fires — before this, whether it popped depended on
    /// whether loadArtwork or the bounce task ran first.
    private struct ArtworkBounceTrigger: Equatable {
        let trackID: Int?
        let artworkTrackID: Int?
        let isPlaying: Bool
        let isArtworkPage: Bool
        let artworkSourceKey: String?
    }
    /// A cover that arrived while a ripple transition was running.
    /// The newest one wins; it transitions after the running one ends.
    private struct RipplePendingCover {
        let image: PlatformImage
        let sourceKey: String?
        let trackID: Int
    }
    @State private var activeIndex: Int?
    @State private var lyricLineFrames = IMusicLyricLineFrameStore()
    @State private var lyricViewportFrame: CGRect = .zero
    // The bottom deck height, fixed at layout time. The translate row sits
    // above the deck by this amount.
    @State private var lyricsDeckHeight: CGFloat = 0
    @State private var isUserScrolling = false
    @State private var isLyricsDragActive = false
    @State private var resumeTask: Task<Void, Never>?
    @State private var showLyricsOnMobile = false
    @State private var pageRevision: UInt = 0
    @State private var trackSwipeOffsetX: CGFloat = 0
    @State private var trackSwipeDirection: Int?
    @State private var portraitArtworkRect: CGRect = .zero
    @State private var lyricsControlsVisible = true
    @State private var lyricsControlsTask: Task<Void, Never>?
    /// A Menu opened from the player page (quality picker, "…" menu) is
    /// currently up. While true, the lyrics-page bottom controls must not
    /// auto-hide: the user is mid-action and hasn't chosen anything yet.
    @State private var isPlayerMenuOpen = false
    /// When the current Menu opened. The Menu close signal is not
    /// reliable (Menu content has no teardown lifecycle — see
    /// MenuLifetimeObserver), so the flag can latch true after a
    /// tap-outside dismissal. A stale flag is cleared two ways: by a
    /// real page interaction (clearStaleMenuFlagOnInteraction), which
    /// can only happen once the menu is actually closed — an open menu
    /// intercepts every touch to the page — and by the 15s backstop in
    /// scheduleLyricsControlsAutoHide, which presumes a flag that old
    /// belongs to a menu dismissed without a signal. The backstop can
    /// clear a menu genuinely open past 15s (controls may then hide
    /// underneath it); that trade-off beats the controls never hiding
    /// after a tap-outside dismissal.
    @State private var playerMenuOpenedAt: Date?
    /// Last movement of a drag on the bottom deck. The deck drag
    /// cancels the auto-hide task in onChanged and only re-schedules
    /// it in onEnded, so a cancelled/interrupted drag leaves the
    /// timer dead. The auto-hide instead treats a recent stamp as
    /// "drag in progress" and re-arms itself; a cancelled drag stamps
    /// nothing more, so the stamp goes stale and the hide proceeds.
    @State private var deckDragUpdatedAt: Date?
    @State private var showAddToPlaylist = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ScaledMetric(relativeTo: .largeTitle) private var lyricFontSize: CGFloat = 34
    @State private var skipForwardTrigger = 0
    @State private var skipBackTrigger = 0
    @State private var playPauseTrigger = 0
    @State private var showQueueOnMobile = false

    init(onOpenDestination: @escaping (Destination) -> Void,
         onAddToPlaylist: (() -> Void)? = nil,
         onShowComments: (() -> Void)? = nil) {
        self.onOpenDestination = onOpenDestination
        self.onAddToPlaylist = onAddToPlaylist
        self.onShowComments = onShowComments
        let player = PlayerService.shared
        var seededImage: PlatformImage?
        if let picURL = player.currentTrack?.album.picUrl,
           let url = picURL.resizedImageURL(768),
           let image = ImageCache.shared.cachedImage(for: url) {
            seededImage = image
        }
        _artworkImage = State(initialValue: seededImage)
        _artworkSourceKey = State(initialValue: seededImage == nil ? nil : player.currentTrack?.album.picUrl)
        _artworkTrackID = State(initialValue: seededImage == nil ? nil : player.currentTrack?.id)
    }

    var body: some View {
        ZStack {
            backdrop
            GeometryReader { geo in
                appleMusicCompactLayout(size: geo.size)
                    .frame(width: geo.size.width, height: geo.size.height)
            }
        }
        .preferredColorScheme(settings.appearance.preferredColorScheme)
        .background(IMusicFrameRateAnchor(lease: motionFrameRate).frame(width: 0, height: 0))
        .keepsScreenAwake(keepsScreenAwake, id: "imusicPlayer")
        .task(id: player.currentTrack.map { "\($0.id)|\($0.album.picUrl ?? "")" }) {
            await loadArtwork()
        }
        // Warm the ripple pipeline once, so the first song change after
        // the page appears doesn't pay the Metal compile time mid-transition.
        // Skipped while the ripple setting is off.
        .task(id: settings.coverTransitionStyle) {
            guard settings.coverTransitionStyle != .normal else { return }
            _ = await RippleCoverTransitionRenderer.prepared()
        }
        // Ripple cover transition lifecycle (eujinco ripple semantics):
        // commit the new cover after the reveal, remove the overlay
        // after the full ripple. Keyed on the transition id, so a new
        // transition cancels this one — like the original's
        // .task(id: model.transitionTrigger).
        .task(id: rippleTransition?.id) {
            guard let transition = rippleTransition else { return }
            try? await Task.sleep(nanoseconds: UInt64(transition.tuning.revealDuration * 1_000_000_000))
            guard !Task.isCancelled, rippleTransition?.id == transition.id else { return }
            // The new song may already have moved on while the reveal
            // ran: only commit when this transition's target is still
            // the current track.
            if player.currentTrack?.id == transition.toTrackID {
                setArtwork(transition.toImage)
                artworkSourceKey = transition.sourceKey
                artworkTrackID = transition.toTrackID
            }
            // The ripple itself runs the full 2s; the overlay is removed
            // only then, so the wave never cuts off mid-frame.
            let remaining = transition.tuning.rippleDuration - transition.tuning.revealDuration
            if remaining > 0 {
                try? await Task.sleep(nanoseconds: UInt64(remaining * 1_000_000_000))
                guard !Task.isCancelled, rippleTransition?.id == transition.id else { return }
            }
            rippleTransition = nil
            if let pending = ripplePendingCover {
                ripplePendingCover = nil
                guard player.currentTrack?.id == pending.trackID else { return }
                await adoptRippleArtwork(pending.image, sourceKey: pending.sourceKey, trackID: pending.trackID)
            }
        }
        // Two-arg onChange is iOS 17+; this file builds for iOS 16, so the
        // one-arg form (new value) is used here, like the rest of the file.
        .onChange(of: isPlayerMenuOpen) { isOpen in
            if isOpen {
                // A menu opened from the player page: hold the bottom
                // controls so the 3s auto-hide can't slide them away while
                // the user is still choosing. The in-flight hide task is
                // deliberately NOT cancelled here: cancelling it left the
                // re-arm entirely to the menu-close signal, and that
                // signal never arrives for a tap-outside dismissal (Menu
                // content has no teardown lifecycle — the lifetime
                // observer's deinit doesn't fire), so the controls stayed
                // up forever after one menu open. The task keeps its
                // countdown and re-arms itself at wake-up while a menu
                // is up; a latched flag is cleared by the next real page
                // interaction (clearStaleMenuFlagOnInteraction) or by
                // the 15s backstop in scheduleLyricsControlsAutoHide,
                // which presumes a flag that old belongs to a menu
                // dismissed without a signal.
                playerMenuOpenedAt = Date()
                // And hold the display at full refresh for the menu's
                // entrance animation, like the page switch and tap-to-show
                // already do: without it the panel can sit at the low rate
                // paced by the 30 Hz background link when the menu opens,
                // and the animation starts on a starved frame budget.
                motionFrameRate.request()
            } else {
                playerMenuOpenedAt = nil
                if showLyricsOnMobile, lyricsControlsVisible, !showAddToPlaylist {
                    // Menu closed: resume the normal 3s auto-hide from now, so
                    // the controls neither hide instantly nor stay up forever.
                    scheduleLyricsControlsAutoHide()
                }
            }
        }
        .onChange(of: showAddToPlaylist) { isPresented in
            // The hide task is deliberately not cancelled while the sheet
            // is up either (same reason as the menu above): the wake-up
            // check re-arms it while the sheet is up.
            if !isPresented, showLyricsOnMobile, lyricsControlsVisible, !isPlayerMenuOpen {
                scheduleLyricsControlsAutoHide()
            }
        }
        .onChange(of: player.isPlaying) { isPlaying in
            // Coda: the deck only auto-hides while playing (see the
            // isPlaying guard in scheduleLyricsControlsAutoHide). Resume
            // restarts the 3s countdown so the controls hide again after
            // playback resumes.
            guard isPlaying, showLyricsOnMobile, lyricsControlsVisible,
                  !isPlayerMenuOpen, !showAddToPlaylist else { return }
            scheduleLyricsControlsAutoHide()
        }
    }

    // MARK: - Backdrop

    private var backdrop: some View {
        artworkBackdrop
            .background(.black)
            .modifier(IMusicPlayerCardClip())
            .ignoresSafeArea()
    }

    private var artworkBackdrop: some View {
        // The background style comes from the player-appearance
        // setting: flowing light (Coda's fluid background) or blurred
        // artwork. The page chrome is
        // white-on-dark by design, so the background is forced dark
        // like the rest of the page instead of following the system
        // theme. While a menu is open the background freezes on its
        // last frame: the menu is a live-blur card, and an animated
        // layer under it forces the blur to be recomputed for the
        // whole card on every animation frame — that's the stutter.
        // A frozen backdrop (a still frame of the fluid background)
        // lets the blur be computed once and the animation become a
        // cheap transform. The flow resumes exactly where it stopped
        // when the menu closes.
        NowPlayingBackground(
            artworkURL: player.currentTrack?.album.picUrl.flatMap(URL.init(string:)),
            isPlaying: player.isPlaying,
            frozen: isPlayerMenuOpen
        )
        .environment(\.colorScheme, .dark)
    }

    /// Whether the screen stays awake on this page, from the
    /// player-appearance setting. The lyrics mode keeps the screen
    /// awake only while the lyrics page is up; the hidden-UI mode
    /// also requires the lyrics controls to be hidden.
    private var keepsScreenAwake: Bool {
        switch settings.playerScreenAwakeMode {
        case .disabled:
            return false
        case .player:
            return true
        case .lyrics:
            return showLyricsOnMobile
        case .hiddenLyricsInterface:
            return showLyricsOnMobile && !lyricsControlsVisible
        }
    }

    /// A search hit is the same song only when the name matches AND at
    /// least one artist matches (trimmed, case-insensitive). Name alone
    /// collides across artists — a different artist's same-named song
    /// used to supply this song's cover. When the track itself carries
    /// no artist, there is nothing to check against, so the name alone
    /// decides.
    private func isSameSong(_ candidate: Track, as track: Track) -> Bool {
        guard candidate.name == track.name else { return false }
        let wanted = Set(track.artists.map { $0.name.trimmingCharacters(in: .whitespaces).lowercased() }.filter { !$0.isEmpty })
        guard !wanted.isEmpty else { return true }
        let found = Set(candidate.artists.map { $0.name.trimmingCharacters(in: .whitespaces).lowercased() }.filter { !$0.isEmpty })
        return !wanted.isDisjoint(with: found)
    }

    private func loadArtwork() async {
        guard !Task.isCancelled else { return }
        if artworkImage != nil,
           artworkSourceKey == player.currentTrack?.album.picUrl,
           artworkSourceKey != nil {
            // Cover already on screen for this track (same-album
            // consecutive songs share the URL): record the track so the
            // bounce guard knows this cover is current, not stale.
            artworkTrackID = player.currentTrack?.id
            return
        }
        guard let track = player.currentTrack else {
            setArtwork(nil)
            return
        }
        let trackID = track.id
        // An empty picUrl is no cover, same as a missing one: don't hand
        // "" to the image loader, search for the cover instead.
        var urlString = track.album.picUrl.flatMap { $0.isEmpty ? nil : $0 }
        if urlString == nil {
            if artworkNotFoundTrackIDs.contains(trackID) {
                // Already searched for this song and found nothing: don't
                // hit the network again, just clear the previous song's
                // cover so it isn't left on screen for this song.
                guard !Task.isCancelled, player.currentTrack?.id == trackID else { return }
                setArtwork(nil)
                return
            }
            let query = [track.name, track.artistNames].filter { !$0.isEmpty }.joined(separator: " ")
            let result = try? await NeteaseAPI.search(query, type: .songs, limit: 6)
            guard !Task.isCancelled, player.currentTrack?.id == trackID else { return }
            if let result {
                if let match = result.songs?.first(where: { isSameSong($0, as: track) }),
                   let cover = match.album.picUrl, !cover.isEmpty {
                    urlString = cover
                } else {
                    // The search answered but no hit is this song (or the
                    // hit has no cover): remember the miss so the next
                    // play doesn't search again. A failed search
                    // (result == nil) is NOT cached — that may be a
                    // transient network error, so it retries next play.
                    artworkNotFoundTrackIDs.insert(trackID)
                }
            }
        }
        guard let urlString, let url = urlString.resizedImageURL(768) else {
            guard !Task.isCancelled, player.currentTrack?.id == trackID else { return }
            setArtwork(nil)
            return
        }
        let cachedImage = await ImageCache.shared.image(for: url)
        guard !Task.isCancelled, player.currentTrack?.id == trackID else { return }
        if let image = cachedImage {
            let prepared = await image.byPreparingForDisplay() ?? image
            guard !Task.isCancelled, player.currentTrack?.id == trackID else { return }
            await adoptRippleArtwork(prepared, sourceKey: urlString, trackID: trackID)
        } else {
            guard player.currentTrack?.id == trackID else { return }
            setArtwork(nil)
        }
    }

    private func setArtwork(_ image: PlatformImage?) {
        if image == nil { artworkSourceKey = nil; artworkTrackID = nil }
        guard image !== artworkImage else { return }
        if reduceMotion {
            artworkImage = image
        } else {
            withAnimation(.easeInOut(duration: 0.35)) { artworkImage = image }
        }
    }

    /// Ripple parameters for the chosen cover-transition style:
    /// 水波纹 is the fixed original tuning; 水波纹2.0 reads the
    /// settings sliders at transition start, so slider changes apply
    /// from the next song change.
    private var currentRippleTuning: RippleCoverTransitionTuning {
        guard settings.coverTransitionStyle == .ripple2 else { return .standard }
        return RippleCoverTransitionTuning(
            rippleDuration: settings.ripple2Duration,
            rippleAmplitude: settings.ripple2Strength,
            rippleFrequency: settings.ripple2Density,
            revealFeather: CGFloat(settings.ripple2Softness))
    }

    /// Adopts a newly loaded cover. When the ripple setting is on, a
    /// previous cover is on screen and Metal is available, the new cover
    /// arrives through a ripple transition instead of the plain
    /// crossfade: the transition starts from the cover currently on
    /// screen and commits the new one after the reveal. The transition
    /// follows the real image, never the track id — this is only called
    /// once the new cover is actually in hand, so the wave never runs
    /// ahead of the download (the old cover stays put until then). The
    /// setting being off (the default), Reduce Motion, a missing
    /// previous cover, or unavailable Metal all fall back to the direct
    /// set — the pre-ripple crossfade. The background transition is
    /// separate and unaffected.
    private func adoptRippleArtwork(_ image: PlatformImage, sourceKey: String?, trackID: Int) async {
        guard settings.coverTransitionStyle != .normal else {
            setArtwork(image)
            artworkSourceKey = sourceKey
            artworkTrackID = trackID
            return
        }
        let rendererAvailable = await RippleCoverTransitionRenderer.prepared().isAvailable
        guard !Task.isCancelled else { return }
        guard !reduceMotion,
              let current = artworkImage,
              current !== image,
              rendererAvailable else {
            setArtwork(image)
            artworkSourceKey = sourceKey
            artworkTrackID = trackID
            return
        }
        if rippleTransition != nil {
            // A transition is running: the new trigger is ignored and
            // the newest cover is remembered for after it finishes.
            ripplePendingCover = RipplePendingCover(image: image, sourceKey: sourceKey, trackID: trackID)
            return
        }
        rippleTransition = RippleCoverTransition(
            fromImage: current, toImage: image, sourceKey: sourceKey, toTrackID: trackID,
            tuning: currentRippleTuning)
    }

    /// MeloX's next-song cover pop, ported 1:1 in shape: when a song starts
    /// playing the cover springs to 1.055 (easeOut 0.17s) and settles back
    /// to 1.0 (spring 0.42s, bounce 0.24).
    ///
    /// Trigger (MeloX ground truth, NowPlayingPortraitArtwork.swift):
    /// MeloX fires on `shouldBounce = isArtworkPage && isPlaying`, and its
    /// isPlaying goes false while loading (PlayerStore.bindEngine: .loading
    /// → isPlaying = false, .playing → true), so a song change flips the
    /// trigger false → true and the pop fires when the new song actually
    /// starts playing. Heartbeat's isPlaying does NOT dip — loading counts
    /// as playing (PlayerServiceIOS: isPlaying = .playing || .loading) —
    /// so the same trigger would never fire on next/previous/auto-advance
    /// here. The task is therefore keyed on the track id AND on the cover
    /// actually arriving (artworkSourceKey): a track change alone fires
    /// too early, while the old cover is still on screen, so the guard
    /// below refuses until the new cover is set, and the key change on
    /// arrival re-fires the pop onto the new cover. Same-album
    /// consecutive songs share the cover URL, so the key also carries
    /// artworkTrackID: loadArtwork's early return records the new track
    /// id on the (same, already current) cover, and that key change
    /// re-fires the pop no matter which of the two tasks ran first.
    /// Respects reduce motion and never pops the
    /// placeholder: the guard requires a real cover loaded for the
    /// current track (artworkTrackID), so a first song with an uncached
    /// cover pops when its cover lands, and a coverless song never pops.
    private func animateArtworkBounce() async {
        guard player.isPlaying,
              isArtworkPage,
              artworkImage != nil,
              artworkTrackID == player.currentTrack?.id,
              !reduceMotion else {
            // No pop, no reset. The key includes isPlaying, so pausing
            // re-fires this task — and the old task's cancel path plus
            // the isPlaying onChange below already settle the scale to 1
            // on the pause spring. Resetting here, unanimated, would
            // snap the cover ~5.5% against that spring. A cancelled
            // in-flight pop is settled by settleArtworkBounceAfterCancel,
            // so the pop path below can safely reset from 1.
            return
        }
        // The pop is actually going to run: start it from 1, never
        // mid-overshoot of the previous pop.
        artworkBounceScale = 1

        await Task.yield()
        guard !Task.isCancelled else {
            settleArtworkBounceAfterCancel()
            return
        }
        withAnimation(.easeOut(duration: 0.17)) {
            artworkBounceScale = 1.055
        }

        do {
            try await Task.sleep(for: .milliseconds(170))
        } catch {
            settleArtworkBounceAfterCancel()
            return
        }

        guard !Task.isCancelled else {
            settleArtworkBounceAfterCancel()
            return
        }
        if #available(iOS 17, *) {
            // .spring(duration:bounce:) is iOS 17-only; the file builds
            // for iOS 16, so this needs the availability gate. (MeloX
            // uses the iOS 17 spring unguarded — there is no guard
            // pattern to copy from it.)
            withAnimation(.spring(duration: 0.42, bounce: 0.24)) {
                artworkBounceScale = 1
            }
        } else {
            // iOS 16 fallback: the response/dampingFraction form is
            // iOS 13+ (same form as artworkPlay/artworkPause above).
            // dampingFraction 0.76 matches the existing iOS 16 fallback
            // in NowPlayingPortraitArtwork.swift.
            withAnimation(.spring(response: 0.42, dampingFraction: 0.76)) {
                artworkBounceScale = 1
            }
        }
    }

    /// Settles a cancelled bounce back to 1 without a jump. A pause
    /// cancels the bounce task mid-flight; snapping to 1 would jump the
    /// cover against the 0.74 pause scale animating at the same time, so
    /// a paused cancel rides the same pause spring down with it. A
    /// track-change cancel needs no animation — the new task resets to 1
    /// and re-fires the pop itself.
    private func settleArtworkBounceAfterCancel() {
        if player.isPlaying {
            artworkBounceScale = 1
        } else {
            withAnimation(reduceMotion ? nil : IMusicMotion.artworkPause) {
                artworkBounceScale = 1
            }
        }
    }

    /// True while the main (large) cover page is up, MeloX's isArtworkPage:
    /// the song page, not the lyrics or queue page (whose 56pt header
    /// artwork never bounces).
    private var isArtworkPage: Bool {
        !showLyricsOnMobile && !queuePageVisible
    }

    // MARK: - Compact layout

    private func appleMusicCompactLayout(size: CGSize) -> some View {
        let isShortScreen = size.height < 680
        let controlsHeight: CGFloat = isShortScreen ? 242 : 292
        let deckVisible = queuePageVisible || !showLyricsOnMobile || lyricsControlsVisible
        let songPageChrome: CGFloat = isShortScreen ? 112 : 120
        let artworkSize = max(0, min(
            size.width - 64,
            size.height - controlsHeight - songPageChrome,
            400
        ))

        return ZStack(alignment: .bottom) {
            VStack(spacing: 0) {
                Group {
                    if queuePageVisible {
                        appleMusicQueuePage
                            .accessibilityElement(children: .contain)
                            .accessibilityIdentifier("appleMusicQueuePage")
                    } else if showLyricsOnMobile {
                        appleMusicLyricsPage(revealRegionHeight: controlsHeight, usesSharedArtwork: true)
                            .transition(.identity)
                            .accessibilityElement(children: .contain)
                            .accessibilityIdentifier("appleMusicLyricsPage")
                    } else {
                        VStack(spacing: 0) {
                            Spacer(minLength: isShortScreen ? 8 : 14)

                            artworkPlaceholder(size: artworkSize)
                                .padding(.bottom, isShortScreen ? 22 : 40)

                            trackMetaView
                                .modifier(IMusicNowPlayingDismissExclusion())

                            Spacer(minLength: isShortScreen ? 8 : 16)
                        }
                        .padding(.horizontal, 32)
                        .padding(.top, isShortScreen ? 18 : 22)
                        .contentShape(Rectangle())
                        .modifier(IMusicNowPlayingDismissRequest())
                        .accessibilityElement(children: .contain)
                        .accessibilityIdentifier("appleMusicSongPage")
                        .transition(.identity)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                // Coda: the lyrics page is full-height and the controls
                // float over it, so this spacer must not change height
                // when the deck hides — a height change re-layouts the
                // lyrics (headroom + scroll anchor both move) and the
                // active line jumps. Reserve the deck height only off
                // the lyrics page (song/queue), where the deck is always
                // visible; on the lyrics page it is always 0.
                Color.clear
                    .frame(height: (showLyricsOnMobile && !queuePageVisible) ? 0 : controlsHeight)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .overlayPreferenceValue(IMusicPlayerArtworkAnchorKey.self) { anchor in
                GeometryReader { proxy in
                    let resolvedRect = anchor.map { proxy[$0] }
                    let rect = resolvedRect ?? portraitArtworkRect
                    artworkView(
                        size: rect.width,
                        identifier: (showLyricsOnMobile || queuePageVisible) ? "lyricsHeaderArtwork" : "nowPlayingArtworkImage",
                        anchorsCollapse: true
                    )
                    .scaleEffect(rect.width > 120 && !player.isPlaying && settings.shrinksPausedArtwork ? 0.74 : 1)
                    // Only the main cover bounces: the 56pt lyrics/queue
                    // header uses this same overlay view at a small size,
                    // and a pop there would look like a glitch.
                    .scaleEffect(rect.width > 120 ? artworkBounceScale : 1)
                    .animation(reduceMotion ? nil : (player.isPlaying ? IMusicMotion.artworkPlay : IMusicMotion.artworkPause), value: player.isPlaying)
                    .position(x: rect.midX, y: rect.midY)
                    .animation(portraitArtworkRect == .zero ? nil : pageAnimation, value: rect)
                    .onAppear {
                        // Seed the cached rect when the anchor is already
                        // resolved: onChange below only fires on *changes*,
                        // so if the anchor was delivered before this view
                        // mounted, portraitArtworkRect stayed .zero and the
                        // first cover<->lyrics toggle had no artwork flight
                        // animation (the second one did, because the first
                        // toggle's anchor change had seeded it by then).
                        // Seeding only flips the guard; rect itself is
                        // unchanged here, so nothing animates from it.
                        if let next = resolvedRect { portraitArtworkRect = next }
                    }
                    .onChange(of: resolvedRect) { next in
                        guard let next else { return }
                        portraitArtworkRect = next
                    }
                    .task(id: ArtworkBounceTrigger(
                        trackID: player.currentTrack?.id,
                        artworkTrackID: artworkTrackID,
                        isPlaying: player.isPlaying,
                        isArtworkPage: isArtworkPage,
                        artworkSourceKey: artworkSourceKey
                    )) {
                        await animateArtworkBounce()
                    }
                    .onChange(of: player.isPlaying) { isPlaying in
                        // Pausing mid-bounce: settle the pop to 1 on the
                        // same pause spring as the 0.74 base scale, so the
                        // cover doesn't jump when the bounce task is
                        // cancelled (its own cancel path settles the same
                        // way; both target 1, so whichever runs second is
                        // a no-op).
                        guard !isPlaying else { return }
                        withAnimation(reduceMotion ? nil : IMusicMotion.artworkPause) {
                            artworkBounceScale = 1
                        }
                    }
                }
            }
            .modifier(trackSwipe)

            ZStack {
                // Coda: the deck stays mounted and glides down + shrinks
                // + fades when the controls hide, instead of being
                // removed. It is an overlay, so it never moves the lyrics.
                if deckVisible || lyricsDeckHidden {
                    appleMusicPlaybackControls(height: controlsHeight)
                        .modifier(IMusicNowPlayingDismissExclusion())
                        .offset(y: lyricsDeckHidden ? 64 : 0)
                        .scaleEffect(lyricsDeckHidden ? 0.82 : 1)
                        .opacity(lyricsDeckHidden ? 0 : 1)
                        .allowsHitTesting(!lyricsDeckHidden)
                        .transition(.opacity)
                }
            }
            .animation(pageAnimation, value: deckVisible)
            .animation(pageAnimation, value: lyricsControlsVisible)
        }
    }

    private func artworkPlaceholder(size: CGFloat) -> some View {
        Color.clear
            .frame(width: size, height: size)
            .anchorPreference(key: IMusicPlayerArtworkAnchorKey.self, value: .bounds) { $0 }
            .accessibilityHidden(true)
            .allowsHitTesting(false)
    }

    private var pageAnimation: Animation? {
        reduceMotion ? nil : .spring(response: 0.48, dampingFraction: 0.9)
    }

    private func setLyricsPage(_ showLyrics: Bool) {
        guard showLyricsOnMobile != showLyrics || queuePageVisible else { return }
        showQueueOnMobile = false
        motionFrameRate.request()
        resumeTask?.cancel()
        resumeTask = nil
        isUserScrolling = false
        isLyricsDragActive = false
        lyricsControlsTask?.cancel()
        withTransaction(Transaction(animation: nil)) {
            pageRevision &+= 1
            lyricsControlsVisible = true
            showLyricsOnMobile = showLyrics
        }
        // Entering the lyrics page must start the 3s auto-hide timer:
        // previously nothing scheduled it here, so the bottom controls
        // stayed visible forever unless the user tapped or sought.
        if showLyrics {
            scheduleLyricsControlsAutoHide()
        }
    }

    private var trackSwipe: IMusicTrackSwipe {
        IMusicTrackSwipe(
            revision: pageRevision,
            enabled: !showLyricsOnMobile && !queuePageVisible,
            canGoBack: !player.isFMMode && (player.currentIndex > 0 || (player.repeatMode == .all && !player.activeQueue.isEmpty)),
            canGoForward: !player.upcomingTracks.isEmpty || player.repeatMode == .all || player.isFMMode,
            movesContent: false,
            onCommit: { direction in
                if direction > 0 { player.next() }
                else { player.previous() }
            },
            onDragChange: { offset in
                trackSwipeOffsetX = offset
                trackSwipeDirection = offset < 0 ? 1 : -1
            },
            onDragEnd: {
                trackSwipeOffsetX = 0
                trackSwipeDirection = nil
            }
        )
    }

    private var swipePreviewTrack: Track? {
        guard let direction = trackSwipeDirection else { return nil }
        if direction > 0 { return player.upcomingTracks.first }
        let index = player.currentIndex
        if index > 0, player.activeQueue.indices.contains(index - 1) {
            return player.activeQueue[index - 1]
        }
        return player.repeatMode == .all ? player.activeQueue.last : nil
    }

    private var queuePageVisible: Bool { showQueueOnMobile }

    /// True while the lyrics-page deck is hidden by auto-hide (Coda's
    /// collapsed state). The deck stays mounted and glides away instead
    /// of being removed, so hiding it never re-layouts the lyrics.
    private var lyricsDeckHidden: Bool {
        showLyricsOnMobile && !queuePageVisible && !lyricsControlsVisible
    }

    private var appleMusicQueuePage: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 12) {
                artworkPlaceholder(size: 56)
                trackMeta(compact: true)
            }

            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("待播清单").font(.title2.weight(.semibold))
                    Text(player.upcomingTracks.isEmpty ? "没有待播歌曲" : "接下来播放 \(player.upcomingTracks.count) 首")
                        .font(.subheadline)
                        .foregroundStyle(.white.opacity(0.6))
                }
                Spacer(minLength: 0)
                if !player.isFMMode {
                    Button { ButtonHaptics.tap(); player.toggleShuffle() } label: {
                        accessoryGlyph("shuffle", isActive: player.shuffleEnabled)
                    }
                    .frame(width: 44)
                    .accessibilityLabel(player.shuffleEnabled ? "关闭随机播放" : "开启随机播放")
                    .accessibilityIdentifier("queueShuffle")
                    Button { ButtonHaptics.tap(); player.cycleRepeatMode() } label: {
                        accessoryGlyph(player.repeatMode == .one ? "repeat.1" : "repeat", isActive: player.repeatMode != .off)
                    }
                    .frame(width: 44)
                    .accessibilityLabel(player.repeatMode == .off ? "开启循环播放" : "切换循环模式")
                    .accessibilityIdentifier("queueRepeat")
                }
            }
            .buttonStyle(.pressable)

            ScrollView(showsIndicators: false) {
                LazyVStack(spacing: 2) {
                    ForEach(Array(player.upcomingTracks.enumerated()), id: \.offset) { index, track in
                        IMusicMinimalQueueRow(track: track, upcomingIndex: index, isCurrent: false, darkBackground: true)
                    }
                    if player.upcomingTracks.isEmpty {
                        Text("在资料库或搜索中选择歌曲，或使用“下一首播放”添加歌曲。")
                            .font(.body)
                            .foregroundStyle(.white.opacity(0.6))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.top, 16)
                    }
                }
            }
            // Same full-refresh lease as the lyrics drag: the queue scrolls
            // over the same 30 Hz background, and nothing else asks for
            // full rate while it moves. Simultaneous so row taps still work.
            .simultaneousGesture(
                DragGesture(minimumDistance: 8)
                    .onChanged { _ in motionFrameRate.request() }
                    .onEnded { _ in motionFrameRate.request(duration: 2) }
            )
            .accessibilityIdentifier("nowPlayingQueueScrollView")
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 32)
        .padding(.top, 22)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private static let deckAccessoryHeight: CGFloat = 44
    private static let deckVerticalPadding: CGFloat = 8
    private static let deckRowSpacing: CGFloat = 4

    private func appleMusicPlaybackControls(height: CGFloat) -> some View {
        let spacious = height > 260
        let playbackControlsHeight: CGFloat = spacious ? 220 : 170

        return ZStack(alignment: .bottom) {
            VStack(spacing: Self.deckRowSpacing) {
                VStack(spacing: 0) {
                    IMusicScrubber(
                        showsRemainingTime: true,
                        isMenuOpen: $isPlayerMenuOpen,
                        onSeek: {
                            guard showLyricsOnMobile else { return }
                            isUserScrolling = false
                            resumeTask?.cancel()
                            resumeTask = nil
                        }
                    )
                    .frame(height: 64)

                    Spacer(minLength: spacious ? 10 : 0)

                    primaryTransportControls
                        .frame(height: spacious ? 80 : 64)
                        .accessibilityElement(children: .contain)
                        .accessibilityIdentifier(
                            showLyricsOnMobile ? "lyricsTransportControls" : "nowPlayingTransportControls"
                        )

                    Spacer(minLength: spacious ? 24 : 0)

                    if settings.volumeControlMode != .hidden {
                        IMusicVolumeControl()
                            .frame(height: 28)
                            .accessibilityElement(children: .contain)
                            .accessibilityIdentifier(
                                showLyricsOnMobile ? "lyricsVolumeControl" : "nowPlayingVolumeControl"
                            )
                    }
                }
                .frame(height: playbackControlsHeight)
                .simultaneousGesture(TapGesture().onEnded {
                    clearStaleMenuFlagOnInteraction()
                    if showLyricsOnMobile { scheduleLyricsControlsAutoHide() }
                })
                .simultaneousGesture(DragGesture(minimumDistance: 8)
                    .onChanged { _ in
                        guard showLyricsOnMobile else { return }
                        clearStaleMenuFlagOnInteraction()
                        // Stamp the drag: the auto-hide treats a recent
                        // stamp as "drag in progress" and re-arms itself,
                        // so a drag cancelled without onEnded can't leave
                        // the timer dead (see scheduleLyricsControlsAutoHide).
                        // Re-schedule instead of bare-cancelling: a bare
                        // cancel leaves no task alive to notice the stamp
                        // going stale, which is exactly how the timer died.
                        deckDragUpdatedAt = Date()
                        scheduleLyricsControlsAutoHide()
                        if isUserScrolling {
                            isUserScrolling = false
                            resumeTask?.cancel()
                        }
                    }
                    .onEnded { _ in
                        if showLyricsOnMobile { scheduleLyricsControlsAutoHide() }
                    })

                songPageAccessoryControls
                    .frame(height: Self.deckAccessoryHeight)
                    .accessibilityElement(children: .contain)
                    .accessibilityIdentifier("nowPlayingAccessoryControls")
            }
            .padding(.vertical, Self.deckVerticalPadding)
            .frame(maxWidth: 460)
            .padding(.horizontal, 32)
            .frame(maxWidth: .infinity)
            .frame(height: height, alignment: .bottom)
        }
        .frame(height: height, alignment: .bottom)
        .contentShape(Rectangle())
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("nowPlayingBottomControls")
    }

    // MARK: - Lyrics page

    private func appleMusicLyricsPage(
        revealRegionHeight: CGFloat? = nil,
        usesSharedArtwork: Bool = false
    ) -> some View {
        GeometryReader { geometry in
            VStack(spacing: 0) {
                // The whole header row is a dismiss region (drag only, no
                // tap): together with the drag indicator above it, a downward
                // swipe starting anywhere near the grabber closes the page.
                // The star / "…" buttons stay usable — the host refuses the
                // dismiss pan for touches starting on a UIControl.
                HStack(spacing: 12) {
                    if usesSharedArtwork {
                        artworkPlaceholder(size: 56)
                    } else {
                        artworkView(size: 56, identifier: "lyricsHeaderArtwork", anchorsCollapse: true)
                    }
                    trackMeta(compact: true)
                }
                .padding(.bottom, 14)
                .modifier(IMusicNowPlayingDismissRequest())

                ZStack(alignment: .trailing) {
                    lyricsColumn
                        .frame(maxWidth: .infinity, maxHeight: .infinity)

                    // Right-side empty strip: the lyrics ScrollView spans the
                    // full width, so a downward swipe here would otherwise
                    // land on the scroll view and never reach the dismiss pan
                    // (the host refuses touches starting on a UIScrollView).
                    // This transparent overlay sits above the scroll view and
                    // makes the strip a dismiss region instead. Taps still
                    // reach the page's tap-to-seek / reveal handling, and the
                    // left side (where the lines are) keeps scrolling.
                    Color.clear
                        .frame(width: (geometry.size.width - 64) * 0.25)
                        .frame(maxHeight: .infinity)
                        .contentShape(Rectangle())
                        .modifier(IMusicNowPlayingDismissRequest())
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                // The translate button floats above the deck as an overlay,
                // not a layout row: as a row it consumed the deck height
                // (292pt) and shortened the lyrics ScrollView, so songs
                // with a translation never showed lyrics under the deck
                // while songs without one did.
                .overlay(alignment: .bottomTrailing) {
                    if hasLyricTranslation, lyricsControlsVisible {
                        Button { ButtonHaptics.tap(); settings.showLyricsTranslation.toggle() } label: {
                            Image(systemName: "character.bubble.fill")
                                .font(.system(size: 20, weight: .medium))
                                .frame(width: 44, height: 44)
                                .background(.white.opacity(0.2), in: Circle())
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(.white)
                        .accessibilityLabel(settings.showLyricsTranslation ? "隐藏歌词翻译" : "显示歌词翻译")
                        .padding(.bottom, lyricsDeckHeight + 8)
                    }
                }
            }
            .padding(.horizontal, 32)
            .padding(.top, 22)
            .frame(width: geometry.size.width, height: geometry.size.height)
            .contentShape(Rectangle())
            .coordinateSpace(name: "lyricsPage")
            .onAppear {
                lyricsDeckHeight = revealRegionHeight ?? 0
            }
            .onChange(of: revealRegionHeight) {
                lyricsDeckHeight = $0 ?? 0
            }
            .accessibilityElement(children: .contain)
            .accessibilityAction(named: Text("显示播放控制")) { revealLyricsControls() }
            .simultaneousGesture(SpatialTapGesture(coordinateSpace: .named("lyricsPage"))
                .onEnded { value in
                    clearStaleMenuFlagOnInteraction()
                    if let revealRegionHeight,
                       IMusicPresentationMetrics.isLyricsControlsRevealTap(
                           locationY: value.location.y,
                           pageHeight: geometry.size.height,
                           revealRegionHeight: revealRegionHeight,
                           controlsVisible: lyricsControlsVisible
                       ) {
                        revealLyricsControls()
                        return
                    }
                    // Otherwise a tapped line seeks to its timestamp. Only taps
                    // inside the lyric viewport count; the header never seeks.
                    guard lyricViewportFrame.contains(value.location),
                          let id = lyricLineFrames.frames.first(where: { $0.value.contains(value.location) })?.key,
                          let line = player.lyrics?.lines.first(where: { $0.id == id }),
                          line.time.isFinite else { return }
                    resumeTask?.cancel()
                    isUserScrolling = false
                    // The displayed lines are shifted by the lyric fine-tune
                    // offset, so seeking to the raw line time lands
                    // late/early by that offset.
                    player.seek(to: line.time - player.lyricsTimeOffset)
                    if lyricsControlsVisible { scheduleLyricsControlsAutoHide() }
                })
        }
    }

    private func revealLyricsControls() {
        guard showLyricsOnMobile else { return }
        motionFrameRate.request()
        withAnimation(pageAnimation) {
            lyricsControlsVisible = true
        }
        scheduleLyricsControlsAutoHide()
    }

    /// Clears a latched menu flag, but only on a real page interaction:
    /// an open menu intercepts every touch, so a tap or drag reaching
    /// the page proves the menu is actually closed. Called from the
    /// lyrics-page tap/drag and the deck tap/drag handlers. Clearing
    /// the flag fires the isPlayerMenuOpen onChange below, which
    /// resumes the normal 3s auto-hide. A flag younger than the stale
    /// bound is left alone — the menu may genuinely still be open and
    /// its own close signal will clear it.
    private func clearStaleMenuFlagOnInteraction() {
        guard isPlayerMenuOpen,
              let openedAt = playerMenuOpenedAt,
              Date().timeIntervalSince(openedAt) > 15 else { return }
        isPlayerMenuOpen = false
        playerMenuOpenedAt = nil
    }

    private func scheduleLyricsControlsAutoHide() {
        lyricsControlsTask?.cancel()
        lyricsControlsTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled else { return }
            // Off the lyrics page: nothing to hide, and setLyricsPage
            // re-arms the timer when the user comes back.
            guard showLyricsOnMobile else { return }
            // Coda: the deck only auto-hides while playing. Paused, the
            // controls stay up so the user can resume without tapping.
            guard player.isPlaying else { return }
            // Transient blocks — the queue is open, or a lyrics drag is
            // in progress. Try again in 3s instead of dying: the block
            // can clear without any event that would re-arm us (an
            // interrupted drag never fires onEnded, so its flag can stay
            // up after the drag is long over), and a dead timer leaves
            // the controls up until the next tap or track change.
            guard !queuePageVisible, !isLyricsDragActive else {
                scheduleLyricsControlsAutoHide()
                return
            }
            // A deck drag is in progress: its onChanged keeps stamping
            // deckDragUpdatedAt, so a wake-up within 3s of the last
            // movement re-arms instead of hiding. A cancelled drag
            // never fires onEnded, but it also stamps nothing more, so
            // the stamp goes stale and the hide proceeds — the timer
            // can't die with the drag.
            if let updatedAt = deckDragUpdatedAt,
               Date().timeIntervalSince(updatedAt) < 3 {
                scheduleLyricsControlsAutoHide()
                return
            }
            if isPlayerMenuOpen || showAddToPlaylist {
                // A menu/sheet is still up: try again in 3s instead of
                // giving up. But the menu flag can latch: its close
                // signal is the Menu content's @StateObject deinit, and
                // that never fires on a tap-outside dismissal (Menu
                // content has no teardown lifecycle — onDisappear and
                // didMoveToWindow already proved this in 1.0.2/1.0.3).
                // Without any backstop the task re-arms forever and the
                // controls never hide after one tap-outside dismissal.
                // So a flag older than 15s is presumed closed here and
                // cleared: clearing fires the isPlayerMenuOpen onChange,
                // which re-arms the normal 3s hide. Trade-off, kept
                // deliberately: a long "…" menu genuinely open past 15s
                // has its flag cleared and the controls may hide
                // underneath it — recoverable with one tap to reveal,
                // and far better than the controls never hiding at all.
                // The 15s bound matches clearStaleMenuFlagOnInteraction,
                // so the two paths agree on what "stale" means. The
                // sheet flag is a plain binding whose close signal is
                // reliable, so it gets no backstop: if the sheet is
                // still up, its own close handler re-arms the hide when
                // it dismisses.
                if isPlayerMenuOpen,
                   let openedAt = playerMenuOpenedAt,
                   Date().timeIntervalSince(openedAt) > 15 {
                    isPlayerMenuOpen = false
                    playerMenuOpenedAt = nil
                    return
                }
                scheduleLyricsControlsAutoHide()
                return
            }
            guard !UIAccessibility.isVoiceOverRunning else { return }
            motionFrameRate.request()
            withAnimation(pageAnimation) {
                lyricsControlsVisible = false
            }
        }
    }

    // MARK: - Accessory + transport

    private var songPageAccessoryControls: some View {
        HStack(spacing: 0) {
            Button {
                ButtonHaptics.tap()
                setLyricsPage(queuePageVisible || !showLyricsOnMobile)
            } label: {
                accessoryGlyph(showLyricsOnMobile && !queuePageVisible ? "quote.bubble.fill" : "quote.bubble",
                               isActive: showLyricsOnMobile && !queuePageVisible)
            }
            .buttonStyle(.pressable)
            .accessibilityLabel(showLyricsOnMobile && !queuePageVisible ? "返回歌曲页" : "显示同步歌词")
            .accessibilityAddTraits(showLyricsOnMobile && !queuePageVisible ? .isSelected : [])
            .accessibilityIdentifier("showSynchronizedLyrics")

            IMusicRoutePickerButton(diameter: 44, glyphSize: 20, background: .clear)
                .frame(maxWidth: .infinity)

            Button {
                ButtonHaptics.tap()
                pageRevision &+= 1
                lyricsControlsTask?.cancel()
                lyricsControlsVisible = true
                motionFrameRate.request()
                withAnimation(pageAnimation) { showQueueOnMobile.toggle() }
                if !showQueueOnMobile, showLyricsOnMobile { scheduleLyricsControlsAutoHide() }
            } label: {
                accessoryGlyph("list.bullet", isActive: showQueueOnMobile)
            }
            .buttonStyle(.pressable)
            .accessibilityLabel("播放队列")
            .accessibilityIdentifier("showPlaybackQueue")
        }
        .frame(maxWidth: 360)
    }

    private func accessoryGlyph(_ systemName: String, isActive: Bool) -> some View {
        Image(systemName: systemName)
            .font(.system(size: 20, weight: .medium))
            .foregroundStyle(.white.opacity(isActive ? 1 : 0.78))
            .frame(width: 44, height: 44)
            .background {
                if isActive {
                    Circle().fill(.white.opacity(0.28))
                }
            }
            .frame(maxWidth: .infinity, minHeight: 44)
            .contentShape(Rectangle())
    }

    private var hasLyricTranslation: Bool {
        player.lyrics?.lines.contains { line in
            guard let translation = line.translation else { return false }
            return !translation.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        } == true
    }

    private var primaryTransportControls: some View {
        HStack(spacing: 0) {
            Button {
                ButtonHaptics.tap()
                skipBackTrigger += 1
                IMusicHaptics.alwaysImpact()
                if player.isFMMode { player.fmTrash() } else { player.previous() }
            } label: {
                Image(systemName: player.isFMMode ? "hand.thumbsdown.fill" : "backward.fill")
                    .font(.system(size: player.isFMMode ? 26 : 32, weight: .regular))
                    .modifier(PlayerSymbolBounce(trigger: reduceMotion ? 0 : skipBackTrigger))
                    .frame(width: 72, height: 64)
                    .frame(maxWidth: .infinity)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel(player.isFMMode ? "不喜欢" : "上一首")

            playPauseButton
                .frame(maxWidth: .infinity)

            Button {
                ButtonHaptics.tap()
                skipForwardTrigger += 1
                IMusicHaptics.alwaysImpact()
                player.next()
            } label: {
                Image(systemName: "forward.fill")
                    .font(.system(size: 32, weight: .regular))
                    .modifier(PlayerSymbolBounce(trigger: reduceMotion ? 0 : skipForwardTrigger))
                    .frame(width: 72, height: 64)
                    .frame(maxWidth: .infinity)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("下一首")
        }
        .foregroundStyle(.white)
        .buttonStyle(.imusicPlayerTransport)
        .frame(maxWidth: 360)
        .frame(maxWidth: .infinity)
    }

    private var playPauseButton: some View {
        Button {
            ButtonHaptics.tap()
            playPauseTrigger += 1
            IMusicHaptics.alwaysImpact()
            // Hold full refresh for the cover scale spring: without it the
            // panel can sit at the low rate paced by the 30 Hz background
            // link when paused, and the 0.74 <-> 1 scale animates on a
            // starved frame budget (choppy / dropped frames vs Coda).
            motionFrameRate.request()
            player.togglePlayPause()
        } label: {
            Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                .font(.system(size: 44, weight: .regular))
                .foregroundStyle(.white)
                .modifier(PlayerSymbolTransition(symbol: player.isPlaying ? "pause.fill" : "play.fill"))
                .animation(reduceMotion ? nil : IMusicPressMotion.release, value: player.isPlaying)
                .frame(width: 72, height: 72)
                .contentShape(Rectangle())
        }
        .buttonStyle(IMusicTransportButtonStyle(highlightDiameter: 84))
        .accessibilityLabel(player.isPlaying ? "暂停" : "播放")
        .accessibilityIdentifier("nowPlayingPlayPause")
    }

    // MARK: - Track meta

    private var trackMetaView: some View { trackMeta(compact: false) }

    /// Title row shared by the song page, the lyric header and the queue page.
    /// The "…" menu is Coda's own `NowPlayingTrackMoreMenu` (kept as-is);
    /// artist/album navigation lives inside that menu.
    private func trackMeta(compact: Bool) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: compact ? 1 : 2) {
                    GeometryReader { geometry in
                        let width = geometry.size.width
                        let currentTitle = player.currentTrack?.name ?? ""
                        let gap: CGFloat = 36
                        Group {
                            if !reduceMotion, let preview = swipePreviewTrack,
                               let direction = trackSwipeDirection {
                                let layout = IMusicTrackTitleSwipeLayout(
                                    width: width,
                                    gap: gap,
                                    direction: direction,
                                    translation: trackSwipeOffsetX
                                )
                                HStack(spacing: gap) {
                                    if direction > 0 {
                                        trackTitleCell(currentTitle, compact: compact, width: width)
                                        trackTitleCell(preview.name, compact: compact, width: width, hidden: true)
                                    } else {
                                        trackTitleCell(preview.name, compact: compact, width: width, hidden: true)
                                        trackTitleCell(currentTitle, compact: compact, width: width)
                                    }
                                }
                                .frame(width: width * 2 + gap, alignment: .leading)
                                .offset(x: layout.stripOffset)
                            } else {
                                trackTitleCell(currentTitle, compact: compact, width: width)
                            }
                        }
                        .frame(width: width, height: geometry.size.height, alignment: .leading)
                        .clipped()
                    }
                    .frame(height: compact ? 22 : 28)
                    if let track = player.currentTrack {
                        NowPlayingTrackDestinationLinks(
                            track: track,
                            font: compact ? Font.subheadline : Font.title3,
                            color: .white.opacity(0.62),
                            onOpenDestination: onOpenDestination
                        )
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .accessibilityLabel("歌手：\(track.artistNames)")
                    } else {
                        Text("")
                            .font(compact ? Font.subheadline : Font.title3)
                            .foregroundStyle(.white.opacity(0.62))
                            .lineLimit(1)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                if let track = player.currentTrack {
                    // In a Listen Together room, show the room badge next to
                    // the title row (same spot as the landscape layout).
                    ListenTogetherNowPlayingBadge()
                    // Add to playlist lives in the "…" menu now: the menu
                    // item calls back here and opens the existing
                    // AddToPlaylistSheet (same picker as the panel and track
                    // lists). The onAddToPlaylist callback is NOT used here:
                    // it toggles NowPlayingView's playlist panel, which is
                    // only rendered in Coda's own layouts, not this page.
                    IMusicLikeStarButton(trackID: track.id, compact: compact)

                    NowPlayingTrackMoreMenu(track: track,
                                            onAddToPlaylist: onAddToPlaylist,
                                            onShowAddToPlaylistSheet: { showAddToPlaylist = true },
                                            onShowComments: onShowComments,
                                            onOpenDestination: onOpenDestination,
                                            onMenuOpenChange: { isPlayerMenuOpen = $0 })
                    .sheet(isPresented: $showAddToPlaylist) {
                        AddToPlaylistSheet(track: track)
                    }
                }
            }
            .frame(maxWidth: 460)
        }
    }

    private func trackTitleCell(
        _ title: String,
        compact: Bool,
        width: CGFloat,
        hidden: Bool = false
    ) -> some View {
        Text(title)
            .font(compact ? Font.headline : Font.title3.weight(.semibold))
            .foregroundStyle(.white)
            .lineLimit(1)
            .truncationMode(.tail)
            .frame(width: width, alignment: .leading)
            .accessibilityHidden(hidden)
            .accessibilityAddTraits(hidden ? [] : .isHeader)
    }

    // MARK: - Artwork

    private func artworkView(
        size: CGFloat,
        identifier: String = "nowPlayingArtworkImage",
        anchorsCollapse: Bool = false
    ) -> some View {
        let cornerRadius = min(14, max(6, size * 0.045))
        let artwork = Color.clear
            .overlay {
                if let artworkImage {
                    Image(platformImage: artworkImage)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                        .id(ObjectIdentifier(artworkImage))
                        .transition(.asymmetric(insertion: .opacity, removal: .identity))
                } else {
                    Rectangle()
                        .fill(.white.opacity(0.06))
                        .overlay(
                            Image(systemName: "music.note")
                                .font(.system(size: min(48, size * 0.42), weight: .light))
                                .foregroundStyle(.white.opacity(0.3))
                        )
                }
            }
            .overlay {
                // Automatic song-change ripple, main cover only: the
                // 56pt lyrics/queue header reuses this view at a small
                // size, and a wave there would read as a glitch (same
                // 120pt threshold as the bounce and the shadow).
                if let rippleTransition, size > 120 {
                    RippleCoverTransitionView(transition: rippleTransition)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            .clipped()
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .shadow(color: .black.opacity(size > 120 ? 0.32 : 0.2), radius: size > 120 ? 22 : 6, y: size > 120 ? 12 : 3)
            .frame(width: size, height: size)
            .accessibilityLabel("专辑封面")
            .accessibilityIdentifier(identifier)
        if anchorsCollapse {
            return AnyView(artwork
                .modifier(IMusicNowPlayingArtwork(image: artworkImage, cornerRadius: cornerRadius))
                .modifier(IMusicNowPlayingDismissRequest()))
        } else {
            return AnyView(artwork.modifier(IMusicNowPlayingDismissRequest()))
        }
    }

    // MARK: - Lyrics column

    @ViewBuilder
    private var lyricsColumn: some View {
        if let lyrics = player.lyrics, !lyrics.isEmpty {
            GeometryReader { geometry in
                ScrollViewReader { proxy in
                    ScrollView(showsIndicators: false) {
                        LazyVStack(alignment: .leading, spacing: 24) {
                            Color.clear.frame(height: geometry.size.height * 0.36)
                            ForEach(lyrics.lines) { line in
                                bigLyricLine(line, isActive: line.id == activeIndex)
                                    .id(line.id)
                            }
                            Color.clear.frame(height: geometry.size.height * 0.78)
                        }
                        .padding(.trailing, 24)
                    }
                    .coordinateSpace(name: "synchronizedLyrics")
                    .accessibilityIdentifier("synchronizedLyricsScrollView")
                    .onGeometryChange(for: CGRect.self) {
                        $0.frame(in: .named("lyricsPage"))
                    } action: { lyricViewportFrame = $0 }
                    .mask(
                        LinearGradient(
                            stops: [
                                .init(color: .clear, location: 0),
                                .init(color: .black, location: 0.08),
                                .init(color: .black, location: 0.86),
                                .init(color: .clear, location: 1),
                            ],
                            startPoint: .top, endPoint: .bottom
                        )
                    )
                    .onChange(of: lyricsCursor.activeIndex) { index in
                        guard index != activeIndex else { return }
                        activeIndex = index
                        guard !isUserScrolling, let index else { return }
                        scrollToLyric(index, proxy: proxy)
                    }
                    .onAppear {
                        adoptCursor(proxy: proxy)
                    }
                    .onChange(of: player.currentTrack?.id) { _ in
                        activeIndex = nil
                        lyricLineFrames.frames.removeAll()
                        // A new song always brings the controls back
                        // first (then the 3s auto-hide countdown
                        // restarts), so the new song's active line
                        // lands at 46% even if the controls were
                        // hidden on the old song.
                        if showLyricsOnMobile {
                            revealLyricsControls()
                        }
                    }
                    .simultaneousGesture(
                        DragGesture()
                            .onChanged { value in
                                // Keep the panel at full refresh for the whole drag:
                                // without it the 30 Hz background link paces the
                                // lyrics scroll down to ~30 fps. Re-arming on every
                                // move extends the lease past the 0.85 s default.
                                motionFrameRate.request()
                                clearStaleMenuFlagOnInteraction()
                                guard abs(value.translation.height) > abs(value.translation.width),
                                      !isLyricsDragActive else { return }
                                isLyricsDragActive = true
                                // Re-schedule instead of bare-cancelling:
                                // the task re-arms itself while the drag
                                // flag is up, so a drag cancelled without
                                // onEnded leaves a live timer behind rather
                                // than a dead one (same hole as the deck drag).
                                scheduleLyricsControlsAutoHide()
                                isUserScrolling = true
                                resumeTask?.cancel()
                            }
                            .onEnded { _ in
                                guard isLyricsDragActive else { return }
                                isLyricsDragActive = false
                                // Cover the momentum scroll after the finger lifts.
                                motionFrameRate.request(duration: 2)
                                resumeTask?.cancel()
                                resumeTask = Task { @MainActor in
                                    try? await Task.sleep(for: .milliseconds(2500))
                                    guard !Task.isCancelled, !isLyricsDragActive else { return }
                                    isUserScrolling = false
                                    if let index = lyricsCursor.activeIndex {
                                        activeIndex = index
                                        scrollToLyric(index, proxy: proxy)
                                    }
                                }
                                if showLyricsOnMobile, lyricsControlsVisible {
                                    scheduleLyricsControlsAutoHide()
                                }
                            }
                    )
                }
            }
        } else if player.lyrics != nil, player.lyrics?.isInstrumental != true {
            VStack(spacing: 10) {
                Image(systemName: "quote.bubble")
                    .font(.system(size: 32, weight: .light))
                    .foregroundStyle(.white.opacity(0.45))
                Text("暂无歌词")
                    .font(.system(size: 15))
                    .foregroundStyle(.white.opacity(0.65))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if player.lyrics?.isInstrumental == true {
            VStack(spacing: 10) {
                Image(systemName: "music.quarternote.3")
                    .font(.system(size: 36, weight: .light))
                    .foregroundStyle(.white.opacity(0.4))
                Text("纯音乐，请欣赏")
                    .font(.system(size: 15))
                    .foregroundStyle(.white.opacity(0.6))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            // No lyrics yet. While the load is still in flight this is
            // just the spinner — but a failed load used to spin forever
            // here, because fetchLyrics never produces an empty
            // ParsedLyrics on failure. Surface the failure with the
            // same "歌词加载失败" + retry the Coda page shows, instead.
            VStack(spacing: 10) {
                if player.lyricsLoadFailed {
                    Image(systemName: "quote.bubble")
                        .font(.system(size: 32, weight: .light))
                        .foregroundStyle(.white.opacity(0.45))
                    Text("歌词加载失败")
                        .font(.system(size: 15))
                        .foregroundStyle(.white.opacity(0.65))
                    Button("重新加载") {
                        ButtonHaptics.tap()
                        Task { await player.loadCurrentLyricsIfNeeded() }
                    }
                    .buttonStyle(.bordered)
                    .tint(.white)
                } else {
                    ProgressView()
                        .controlSize(.small)
                        .tint(.white)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func lyricBlurRadius(for lineID: Int, isActive: Bool) -> CGFloat {
        guard !isActive, !isUserScrolling, !reduceMotion else { return 0 }
        guard let activeIndex else { return 1.6 }
        let distance = CGFloat(abs(lineID - activeIndex))
        return min(1.0 + (distance - 1) * 0.8, 3.4)
    }

    private func bigLyricLine(_ line: LyricLine, isActive: Bool) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            if settings.lyricsAnnotation == .romaji, let romaji = line.romaji {
                Text(romaji)
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(.white.opacity(isActive ? 0.9 : 0.34))
            }
            LyricMainText(
                line: line, isActive: isActive,
                size: lyricFontSize, weight: .bold,
                verbatim: settings.verbatimLyrics,
                inactiveOpacity: isUserScrolling ? 0.5 : 0.32
            )
            if settings.showLyricsTranslation, let translation = line.translation {
                Text(translation)
                    .font(.system(size: lyricFontSize * 0.62, weight: .semibold))
                    .foregroundStyle(.white.opacity(isActive ? 0.9 : 0.3))
            }
        }
        .multilineTextAlignment(.leading)
        .scaleEffect(isActive ? Self.activeLyricScale : 1, anchor: .leading)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .onGeometryChange(for: CGRect.self) {
            $0.frame(in: .named("lyricsPage"))
        } action: { frame in
            lyricLineFrames.frames[line.id] = frame
        }
        .onDisappear { lyricLineFrames.frames[line.id] = nil }
        .blur(radius: lyricBlurRadius(for: line.id, isActive: isActive))
        .animation(reduceMotion ? .easeOut(duration: 0.2) : IMusicMotion.lyricEmphasis, value: isActive)
        .animation(.easeOut(duration: 0.25), value: isUserScrolling)
    }

    /// The sung line rests a little above the middle of the lyric viewport.
    private static let lyricReadingAnchor = UnitPoint(x: 0.5, y: 0.36)

    private static let activeLyricScale: CGFloat = 1.06

    /// Glide in with the same spring as a lyric advance instead of snapping
    /// the list to the active line on appear. Scrolling is deferred a turn:
    /// the list has not laid out yet while `onAppear` runs, and `scrollTo`
    /// on an unlaid list does nothing.
    private func adoptCursor(proxy: ScrollViewProxy) {
        let index = lyricsCursor.activeIndex
        activeIndex = index
        guard let index else { return }
        DispatchQueue.main.async {
            // Re-read at execution time: a line change may have fired in
            // the deferred turn, and scrolling to the stale line would
            // leave the list one line behind until the next line change.
            guard let current = self.lyricsCursor.activeIndex else { return }
            self.scrollToLyric(current, proxy: proxy)
        }
    }

    /// Move the sung line into reading position. The short spring settles in
    /// well under a line's length, so the view never trails the audio; the
    /// previous 0.8s response could still be moving when the next line began.
    private func scrollToLyric(_ index: Int, proxy: ScrollViewProxy) {
        if reduceMotion {
            proxy.scrollTo(index, anchor: Self.lyricReadingAnchor)
        } else {
            withAnimation(IMusicMotion.lyricScroll) {
                proxy.scrollTo(index, anchor: Self.lyricReadingAnchor)
            }
        }
    }
}

// MARK: - Scrubber (NowPlayingScrubber, white-on-dark variant)

struct IMusicScrubber: View {
    @EnvironmentObject private var player: PlayerService
    @ObservedObject private var settings = SettingsManager.shared
    let showsRemainingTime: Bool
    let onSeek: (() -> Void)?

    @State private var isHovering = false
    @State private var isDragging = false
    @State private var dragProgress: Double = 0
    @State private var dragTrackID: Int?
    @State private var availableQualities: [AudioQualityOption] = []
    @State private var isLoadingQualities = true
    /// In-flight quality probe, so a track or serving-source change can
    /// cancel it and start a fresh one instead of leaving the old tiers up.
    @State private var qualityProbeTask: Task<Void, Never>?
    /// Reports whether the quality Menu is open, so the player page can
    /// hold its bottom controls while the user is choosing. Defaults to a
    /// constant false for call sites that don't observe it.
    @Binding var isMenuOpen: Bool

    init(
        showsRemainingTime: Bool = false,
        isMenuOpen: Binding<Bool> = .constant(false),
        onSeek: (() -> Void)? = nil
    ) {
        self.showsRemainingTime = showsRemainingTime
        self._isMenuOpen = isMenuOpen
        self.onSeek = onSeek
    }

    /// Mirrors Coda's `NowPlayingProgressView.cancelScrubbing`: the service
    /// flag must be cleared whenever a drag ends, is cancelled, or the track
    /// changes mid-drag. Without this, `isScrubbing` latches `true` after the
    /// first touch of the bar and `samplePlaybackClock()` early-returns
    /// forever, freezing the progress bar while the song keeps playing.
    private func cancelScrubbing() {
        guard isDragging else { return }
        isDragging = false
        dragTrackID = nil
        player.isScrubbing = false
    }

    /// Track + serving source the tiers were probed for. The tiers depend
    /// on the serving source as well as the track: the same song can be
    /// served by NetEase or by a custom source, and the tiers differ.
    private var qualityProbeKey: String {
        "\(player.currentTrack?.id ?? 0)|\(player.currentUnblockSourceID?.rawValue ?? "")"
    }

    /// Probe the current track's tiers fresh. Driven explicitly from appear
    /// and from `qualityProbeKey` changes — the previous `.task(id:)` on
    /// the TimelineView did not re-fire on track change, so the Menu kept
    /// showing the previous song's tiers and the next song never probed.
    private func startQualityProbe() {
        qualityProbeTask?.cancel()
        let key = player.currentTrack?.id
        let source = player.currentUnblockSourceID
        isLoadingQualities = true
        availableQualities = []
        qualityProbeTask = Task { @MainActor in
            let result = await player.imusicAvailableQualities()
            guard !Task.isCancelled, key == player.currentTrack?.id,
                  source == player.currentUnblockSourceID else {
                // A superseding probe already reset the loading state; only
                // clear it here when nothing replaced this probe, so the
                // "正在获取音质…" row cannot get stuck on.
                if key == player.currentTrack?.id, source == player.currentUnblockSourceID {
                    isLoadingQualities = false
                }
                return
            }
            availableQualities = result
            isLoadingQualities = false
        }
    }

    private func fraction(at playbackPosition: TimeInterval) -> Double {
        guard player.duration > 0 else { return 0 }
        let value = isDragging ? dragProgress : playbackPosition
        return min(max(value / player.duration, 0), 1)
    }

    var body: some View {
        // 30 Hz, like Coda's own progress view: the fill moves under a point
        // per step, so it reads as smooth, without re-rendering the player
        // at display rate (which the NowPlaying progress comment notes
        // stalls window and presentation animations). The previous 0.25 s
        // tick stepped the fill ~0.4pt four times a second — visible judder.
        TimelineView(.animation(
            minimumInterval: 1.0 / 30,
            paused: !player.isPlaying
        )) { _ in
            scrubberContent(position: IMusicPlaybackPositionPolicy.displayPosition(
                isPlaying: player.isPlaying,
                isSeeking: player.isScrubbing,
                livePosition: player.livePlaybackTime,
                publishedPosition: player.progress
            ))
        }
        .onChange(of: player.currentTrack?.id) { _ in cancelScrubbing() }
        .onChange(of: qualityProbeKey) { _ in startQualityProbe() }
        .onDisappear {
            cancelScrubbing()
            qualityProbeTask?.cancel()
        }
        .task {
            startQualityProbe()
        }
    }

    private func scrubberContent(position: TimeInterval) -> some View {
        VStack(spacing: 5) {
            GeometryReader { geo in
                let width = geo.size.width
                let progress = fraction(at: position)
                let trackHeight: CGFloat = isDragging ? 11 : 7
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(.white.opacity(0.22))
                        .frame(height: trackHeight)
                    Capsule()
                        .fill(.white.opacity(isDragging ? 1 : 0.72))
                        .frame(width: max(trackHeight, width * progress), height: trackHeight)
                }
                .animation(.spring(response: 0.26, dampingFraction: 0.82), value: isDragging)
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { value in
                            guard player.duration > 0, width > 0 else { return }
                            if !isDragging {
                                dragTrackID = player.currentTrack?.id
                                isDragging = true
                                player.isScrubbing = true
                            }
                            guard dragTrackID == player.currentTrack?.id else {
                                cancelScrubbing()
                                return
                            }
                            dragProgress = min(max(value.location.x / width, 0), 1) * player.duration
                        }
                        .onEnded { _ in
                            if isDragging, dragTrackID == player.currentTrack?.id {
                                onSeek?()
                                player.seek(to: dragProgress) {
                                    player.refreshPlaybackPresentation()
                                }
                            }
                            cancelScrubbing()
                        }
                )
            }
            .frame(height: 24)
            .onHover { hovering in
                withAnimation(AppAnimation.quick) { isHovering = hovering }
            }

            HStack(alignment: .center, spacing: 8) {
                Text(Formatters.duration(isDragging ? dragProgress : position))
                Spacer()
                Menu {
                    #if os(iOS)
                    MenuOpenHapticView()
                    #endif
                    ForEach(availableQualities) { option in
                        // Button, not Toggle: a Toggle in a Menu neither
                        // dismisses the Menu nor live-updates its
                        // checkmark, so a tap showed nothing for 1-3s
                        // (until the probe rebuilt the rows) and the
                        // repeats were dropped by the switching guard —
                        // the "tap many times" bug. A Button dismisses
                        // the Menu at once, so one tap switches and
                        // closes; the checkmark is correct on reopen.
                        let isSelected = player.servedQuality.flatMap(AudioQuality.init(rawValue:)) == option.quality
                        Button {
                            ButtonHaptics.tap()
                            // Any tap dismisses the Menu, so report it
                            // closed first — including tapping the tier
                            // already playing, which returns early below
                            // without switching. The lifetime observer's
                            // deinit does not fire on Menu dismissal, so
                            // without this the menu-open flag would latch
                            // and the lyrics auto-hide would never re-arm.
                            isMenuOpen = false
                            // Tapping the tier already playing does
                            // nothing (the Toggle's guard did the same).
                            guard !isSelected else { return }
                            player.imusicSelectQuality(option.quality)
                        } label: {
                            Label {
                                HStack(spacing: 5) {
                                    Image(systemName: "waveform")
                                        .font(.system(size: 9, weight: .semibold))
                                    Text(option.title)
                                }
                            } icon: {
                                // Menu ignores .opacity() on a Label's
                                // icon, so an opacity-0 checkmark still
                                // shows — only draw it when selected.
                                if isSelected { Image(systemName: "checkmark") }
                            }
                        }
                    }
                    if isLoadingQualities {
                        Text("正在获取音质…")
                    } else if availableQualities.isEmpty {
                        Text("当前音源暂无可切换音质")
                    }
                    // Zero-size lifetime observer: SwiftUI Menu exposes no
                    // isPresented binding, and the earlier UIKit-based detector
                    // (didMoveToWindow) never fired — Menu content is not
                    // hosted in a UIWindow, so the flag never became true
                    // and the 3s timer hid the controls UNDER the open Menu.
                    // onAppear fires when the Menu is presented; the
                    // @StateObject's deinit fires when its content is torn
                    // down on dismissal. It sits as a direct child so probe
                    // re-renders of the tier rows cannot recreate it.
                    MenuLifetimeView(
                        onAppear: { isMenuOpen = true },
                        onDismiss: { isMenuOpen = false }
                    )
                        .frame(width: 0, height: 0)
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "waveform")
                            .font(.system(size: 9, weight: .semibold))
                        Text(qualityBadgeText)
                    }
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.white.opacity(0.78))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(.white.opacity(0.14), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                        .frame(minHeight: 32)
                        .padding(.horizontal, 8)
                        .contentShape(Rectangle())
                }
                .menuOpenHaptic()
                .buttonStyle(.plain)
                .accessibilityLabel("选择播放音质，当前为\(qualityDisplayName)")
                Spacer()
                Text(showsRemainingTime
                     ? "−\(Formatters.duration(max(player.duration - (isDragging ? dragProgress : position), 0)))"
                     : Formatters.duration(player.duration))
            }
            .font(.caption.weight(.medium).monospacedDigit())
            .foregroundStyle(.white.opacity(0.56))
        }
    }

    private var qualityBadgeText: String {
        if let served = player.servedQuality {
            return AudioQuality(lxType: served)?.displayName ?? served.uppercased()
        }
        if let requested = player.imusicRequestedQuality, player.currentTrack != nil, !player.imusicIsResolvingSource {
            return AudioQuality(lxType: requested)?.displayName ?? requested.uppercased()
        }
        return qualityDisplayName
    }

    private var qualityDisplayName: String {
        if let served = player.servedQuality {
            return AudioQuality(lxType: served)?.sourceDisplayName ?? served.uppercased()
        }
        if player.imusicIsResolvingSource { return "检测中" }
        guard player.currentTrack != nil else { return "未播放" }
        if let requested = player.imusicRequestedQuality {
            return "请求 " + (AudioQuality(lxType: requested)?.sourceDisplayName ?? requested.uppercased())
        }
        return "待播放"
    }
}

// MARK: - Volume (CompactVolumeControl, iOS)

private struct IMusicVolumeControl: View {
    @EnvironmentObject private var settings: SettingsManager
    @ObservedObject private var player = PlayerService.shared
    @StateObject private var volume = IMusicSystemVolume()
    @GestureState private var isTouching = false
    @State private var dragStartLevel: Float?
    @State private var dragLevel: Float = 0

    private var isDragging: Bool { isTouching && dragStartLevel != nil }
    private var displayLevel: Float { isDragging ? dragLevel : level }
    private var accessibilityPercent: Int { Int((displayLevel * 100).rounded()) }

    /// The level the bar shows and the sink a drag writes to, by volume mode:
    /// system mode drives the device output volume (today's behaviour),
    /// independent mode drives the app's own gain (`player.volume`).
    private var level: Float {
        settings.volumeControlMode == .independent ? player.volume : volume.level
    }

    private func set(_ value: Float) {
        if settings.volumeControlMode == .independent {
            player.volume = value
        } else {
            volume.set(value)
        }
    }

    /// Live update while dragging: independent mode moves only the audio
    /// gain (no publish, no UserDefaults write), so the drag doesn't
    /// re-evaluate the whole player page on every tick; system mode is
    /// already cheap — its StateObject is owned by this control alone.
    private func setLive(_ value: Float) {
        if settings.volumeControlMode == .independent {
            player.setVolumeLive(value)
        } else {
            set(value)
        }
    }

    var body: some View {
        HStack(spacing: 11) {
            Image(systemName: "speaker.fill")
                .font(.caption2)
            GeometryReader { geo in
                let width = geo.size.width
                let level = CGFloat(isDragging ? dragLevel : self.level)
                let trackHeight: CGFloat = isDragging ? 11 : 7
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(.white.opacity(0.22))
                        .frame(height: trackHeight)
                    Capsule()
                        .fill(.white.opacity(isDragging ? 1 : 0.72))
                        .frame(width: max(trackHeight, width * min(max(level, 0), 1)), height: trackHeight)
                        // 只禁 level 变化的动画（拖动时填充跟手不滞后），
                        // 不禁整条控制栏的隐藏/出现动画：之前用 .transaction
                        // 把填充的动画全关了，出现时填充不跟着轨道走，
                        // 会飘在轨道上面单独出现。
                        .animation(nil, value: level)
                }
                .frame(height: trackHeight)
                .animation(.spring(response: 0.26, dampingFraction: 0.82), value: isDragging)
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
                .gesture(volumeDragGesture(width: width, level: level))
            }
            .frame(height: 28)
            .onAppear { volume.startTracking() }
            .onDisappear { volume.stopTracking() }
            .onChange(of: isTouching) { touching in
                if !touching, dragStartLevel != nil {
                    // Cancelled drag (onEnded never ran): put the live gain
                    // back to the committed volume so the engine and the
                    // published value agree again.
                    if settings.volumeControlMode == .independent {
                        player.setVolumeLive(level)
                    }
                    dragStartLevel = nil
                }
            }
            .accessibilityElement()
            .accessibilityLabel("音量")
            .accessibilityValue("\(accessibilityPercent)%")
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment: set(min(level + 0.0625, 1))
                case .decrement: set(max(level - 0.0625, 0))
                @unknown default: break
                }
            }
            Image(systemName: "speaker.wave.3.fill")
                .font(.caption)
        }
        .foregroundStyle(.white.opacity(0.7))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(settings.volumeControlMode == .independent ? "独立音量" : "系统音量")
    }

    private func volumeDragGesture(width: CGFloat, level: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 2)
            .updating($isTouching) { _, touching, _ in
                touching = true
            }
            .onChanged { value in
                handleVolumeDragChanged(value, width: width, level: level)
            }
            .onEnded { value in
                handleVolumeDragEnded(value, width: width)
            }
    }

    private func handleVolumeDragChanged(_ value: DragGesture.Value, width: CGFloat, level: CGFloat) {
        guard width > 0 else { return }
        if dragStartLevel == nil {
            guard abs(value.translation.width) >= abs(value.translation.height) else { return }
            dragStartLevel = Float(level)
        }
        dragLevel = draggedLevel(for: value.translation.width, width: width)
        setLive(dragLevel)
    }

    private func handleVolumeDragEnded(_ value: DragGesture.Value, width: CGFloat) {
        if dragStartLevel != nil, width > 0 {
            set(draggedLevel(for: value.translation.width, width: width))
        }
        dragStartLevel = nil
    }

    private func draggedLevel(for translation: CGFloat, width: CGFloat) -> Float {
        let start = dragStartLevel ?? level
        return min(max(start + Float(translation / width), 0), 1)
    }
}

/// System output volume for the custom bar. Writes go through the
/// `MPVolumeView` slider; reads come from `AVAudioSession.outputVolume` KVO
/// and a light poll while the bar is on screen.
///
/// The `MPVolumeView` is **not** kept in the view hierarchy: a slider-bearing
/// `MPVolumeView` in the hierarchy tells iOS to suppress the system volume
/// HUD, so dragging the bar never showed it. Instead the view is only added
/// to the key window long enough for its slider to be created, then taken
/// back out — the slider is held alive and keeps working for writes, and
/// with nothing suppressing it iOS shows the system HUD on volume changes
/// (the flutter_volume_controller `showSystemUI` pattern).
@MainActor
private final class IMusicSystemVolume: ObservableObject {
    @Published private(set) var level: Float = AVAudioSession.sharedInstance().outputVolume
    private var observation: NSKeyValueObservation?
    private var pollTask: Task<Void, Never>?
    private var lastLocalSet: TimeInterval = 0
    /// Held strongly: the view is out of the hierarchy (so the HUD is not
    /// suppressed) but its slider must stay alive for writes.
    private var volumeView: MPVolumeView?
    private var slider: UISlider?

    init() {
        observation = AVAudioSession.sharedInstance().observe(\.outputVolume) { [weak self] session, _ in
            let value = session.outputVolume
            Task { @MainActor in self?.receive(value) }
        }
    }

    func set(_ value: Float) {
        ensureSlider()
        guard let slider else { return }
        let clamped = min(max(value, 0), 1)
        lastLocalSet = ProcessInfo.processInfo.systemUptime
        level = clamped
        slider.setValue(clamped, animated: false)
        slider.sendActions(for: .valueChanged)
    }

    /// Build the slider once. The `MPVolumeView` only creates its slider
    /// after joining a window, so add it to the key window, lay it out, grab
    /// the slider, then remove the view again so iOS shows the system HUD.
    /// If the slider is not there yet, the view stays in the window and a
    /// later call retries the capture — writes then fall back to the old
    /// in-hierarchy path (HUD suppressed, same as before).
    ///
    /// The view is added off-screen: the slider is created asynchronously,
    /// so a zero frame at the window origin would leave its white thumb
    /// painting at the top-left corner until the capture succeeds (the
    /// white dot seen on the player page).
    private func ensureSlider() {
        if slider != nil { return }
        if let view = volumeView {
            if view.window == nil {
                // Detached (removed by stopTracking, or never added); drop it
                // and build a fresh one below.
                volumeView = nil
            } else {
                captureSlider(from: view)
                if slider != nil {
                    view.removeFromSuperview()
                    return
                }
                return
            }
        }
        guard let window = Self.keyWindow else { return }
        let view = MPVolumeView(frame: CGRect(x: -200, y: -200, width: 1, height: 1))
        view.showsRouteButton = false
        view.showsVolumeSlider = true
        volumeView = view
        window.addSubview(view)
        view.layoutIfNeeded()
        captureSlider(from: view)
        if slider != nil {
            view.removeFromSuperview()
        }
    }

    private func captureSlider(from view: MPVolumeView) {
        guard slider == nil else { return }
        guard let captured = view.subviews.compactMap({ $0 as? UISlider }).first else { return }
        slider = captured
        // Blank the slider's own rendering: while hatching, the
        // MPVolumeView sits in the key window, and its white thumb would
        // otherwise paint at the window's top-left corner (the white dot).
        // Blank images keep it invisible even if the view lingers; writes
        // are programmatic (setValue + sendActions) so they are unaffected.
        let blank = UIGraphicsImageRenderer(size: CGSize(width: 1, height: 1)).image { _ in }
        captured.setMinimumTrackImage(blank, for: .normal)
        captured.setMaximumTrackImage(blank, for: .normal)
        captured.setThumbImage(blank, for: .normal)
    }

    private static var keyWindow: UIWindow? {
        UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap { $0.windows }
            .first { $0.isKeyWindow }
    }

    func startTracking() {
        ensureSlider()
        receive(AVAudioSession.sharedInstance().outputVolume)
        guard pollTask == nil else { return }
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(500))
                guard let self else { return }
                // Retry the hatch: the slider is created asynchronously, so
                // the first attempt often misses it and the view lingers in
                // the key window — grab it (and take the view back out) as
                // soon as the slider appears. No-op once captured.
                self.ensureSlider()
                // Read the true system value, not the hidden slider's lagging
                // mirror: the two disagreed and the bar jumped back and
                // forth after hardware-button presses.
                self.receive(AVAudioSession.sharedInstance().outputVolume)
            }
        }
    }

    func stopTracking() {
        pollTask?.cancel()
        pollTask = nil
        // If the slider never materialised, the fallback view is still in
        // the window doing nothing but suppressing the HUD — take it out.
        // The next startTracking builds a fresh one.
        if slider == nil {
            volumeView?.removeFromSuperview()
        }
    }

    private func receive(_ value: Float) {
        guard ProcessInfo.processInfo.systemUptime - lastLocalSet > 0.35,
              abs(value - level) > 0.001 else { return }
        level = value
    }
}


// MARK: - Queue row (MinimalQueueRow)

struct IMusicMinimalQueueRow: View {
    let track: Track
    let upcomingIndex: Int?
    let isCurrent: Bool
    var darkBackground = false

    @EnvironmentObject private var player: PlayerService

    var body: some View {
        Button {
            ButtonHaptics.tap()
            guard !isCurrent else { return }
            if let upcomingIndex {
                player.jumpToUpcoming(at: upcomingIndex, matching: track.id)
            } else {
                player.jumpTo(track)
            }
        } label: {
            HStack(spacing: 10) {
                CachedAsyncImage(url: track.album.picUrl?.resizedImageURL(96), animated: false)
                    .frame(width: 36, height: 36)
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))

                VStack(alignment: .leading, spacing: 2) {
                    Text(track.name)
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(isCurrent ? Theme.accent : (darkBackground ? Color.white : Color.primary))
                        .lineLimit(1)
                    Text(track.artistNames)
                        .font(.system(size: 11))
                        .foregroundStyle(darkBackground ? Color.white.opacity(0.65) : Color.secondary)
                        .lineLimit(1)
                }

                Spacer(minLength: 0)

                if isCurrent {
                    PlayingIndicator(animating: player.isPlaying)
                } else {
                    Text(Formatters.duration(track.duration))
                        .font(.system(size: 10.5).monospacedDigit())
                        .foregroundStyle(darkBackground ? Color.white.opacity(0.55) : Color.secondary.opacity(0.7))
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Route picker (RoutePickerButton)

struct IMusicRoutePickerButton: View {
    var diameter: CGFloat = 40
    var glyphSize: CGFloat = 15
    var request = 0
    var tint: Color = .white.opacity(0.8)
    var background: Color = .white.opacity(0.1)

    @State private var isAirPlayActive = false

    var body: some View {
        IMusicRoutePickerRepresentable(request: request)
            .frame(width: diameter, height: diameter)
            .background(background, in: Circle())
            .overlay {
                // AVRoutePickerView draws its AirPlay glyph at a fixed
                // regular weight and offers no weight API, so its glyph
                // stays hidden (clear tints — the same trick
                // AnchoredAirPlayPicker uses) and the same `airplayaudio`
                // symbol is drawn here instead. Size stays `glyphSize`
                // (20pt, matching the 20pt symbols on either side per the
                // 1.0.2 size fix); weight is bold, whose stroke is ~1.9x
                // regular — Apple Music's glyph measures ~1.8x the stock
                // picker's stroke in the user's screenshots.
                Image(systemName: "airplayaudio")
                    .font(.system(size: glyphSize, weight: .bold))
                    .foregroundStyle(isAirPlayActive ? Theme.accent : tint)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
            .help("AirPlay")
            .onAppear(perform: updateRouteState)
            .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.routeChangeNotification).receive(on: RunLoop.main)) { _ in
                updateRouteState()
            }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
                updateRouteState()
            }
    }

    /// Mirrors the picker's old activeTintColor: accent while an AirPlay
    /// route is the current output, plain tint otherwise.
    private func updateRouteState() {
        isAirPlayActive = AVAudioSession.sharedInstance().currentRoute.outputs
            .contains { $0.portType == .airPlay }
    }
}

private struct IMusicRoutePickerRepresentable: UIViewRepresentable {
    let request: Int

    final class Coordinator {
        var request: Int
        init(request: Int) { self.request = request }
    }

    func makeCoordinator() -> Coordinator { Coordinator(request: request) }

    /// The picker is kept only as the route-presentation mechanism: its own
    /// glyph is hidden (clear tints) and the visible glyph is the bold SF
    /// Symbol drawn in IMusicRoutePickerButton's overlay. Taps still land
    /// on the picker itself — the overlay does not intercept them — so the
    /// route sheet opens exactly as before.
    func makeUIView(context: Context) -> AVRoutePickerView {
        let view = AVRoutePickerView()
        view.backgroundColor = .clear
        view.tintColor = .clear
        view.activeTintColor = .clear
        view.prioritizesVideoDevices = false
        return view
    }

    func updateUIView(_ view: AVRoutePickerView, context: Context) {
        guard request != context.coordinator.request else { return }
        context.coordinator.request = request
        DispatchQueue.main.async {
            view.subviews.compactMap { $0 as? UIButton }.first?
                .sendActions(for: .touchUpInside)
        }
    }
}
#endif
