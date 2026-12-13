import Combine
import Foundation
import MediaPlayer
#if os(iOS)
import os.log
import UIKit
#endif

/// System Now Playing integration: media keys, Control Center, lock-screen metadata.
@MainActor
final class NowPlayingManager {
    static let shared = NowPlayingManager()

    private weak var player: PlayerService?
    private var artworkTask: Task<Void, Never>?
    private var playbackStateCancellables: Set<AnyCancellable> = []
    private var info: [String: Any] = [:]
    private var representedTrackID: Int?
    private var representedTrack: Track?
    /// The lyric line currently published as the lock-screen title, if
    /// any: a mid-song metadata refresh keeps showing it instead of
    /// dropping back to the song name until the next line arrives.
    private var publishedLyric: String?
    /// Raw cover bytes of the current track, kept for the iOS 26 Lock Screen
    /// fullscreen artwork (the encoder needs the original data, not a
    /// decoded image).
    private var artworkData: Data?
#if os(iOS)
    private var lockScreenArtworkTask: Task<Void, Never>?
    /// The new track's square cover, held out of `info` until its
    /// fullscreen artwork is ready to publish in the same write.
    /// Putting it in `info` early lets the next elapsed-time update
    /// publish new-square + old-animated, which drops the lock
    /// screen to the square before jumping fullscreen.
    private var pendingSquareArtwork: MPMediaItemArtwork?
    private var pendingSquareTrackID: Int?
    /// Background pre-warm of the NEXT track's Lock Screen video, so the
    /// fullscreen artwork is already cached when the song switches.
    private var prewarmTask: Task<Void, Never>?
    private var lockScreenArtworkRequestID: UUID?
    private var lockScreenArtworkRequest: LockScreenArtworkRequest?
    private var preparedLockScreenArtwork: Any?
    /// The track the prepared artwork above belongs to: the pause/resume
    /// path only re-publishes it when it still matches the current song.
    private var preparedLockScreenArtworkTrackID: Int?
    /// Cover bytes + decoded preview for tracks whose Lock Screen video
    /// was pre-warmed, keyed by cover URL. A switch to one of these
    /// publishes square + fullscreen artwork in the very first
    /// nowPlayingInfo write instead of holding the old cover (or
    /// dropping to the square) while the cover re-downloads.
    private var prewarmedArtwork: [String: (data: Data, preview: UIImage)] = [:]
    private var prewarmedArtworkOrder: [String] = []
    private var lockScreenArtworkStopped = false
    private static let lockScreenArtworkLogger = Logger(
        subsystem: "com.5suodiaowei.heartbeat",
        category: "LockScreenArtwork"
    )
#endif

    private init() {}

    func attach(to player: PlayerService) {
        self.player = player
        playbackStateCancellables.removeAll()
        let center = MPRemoteCommandCenter.shared()

        center.playCommand.addTarget { [weak player] _ in
            guard let player, player.hasCurrentTrack else { return .noActionableNowPlayingItem }
            if !player.isPlaying { player.togglePlayPause() }
            return .success
        }
        center.pauseCommand.addTarget { [weak player] _ in
            guard let player, player.hasCurrentTrack else { return .noActionableNowPlayingItem }
            if player.isPlaying { player.togglePlayPause() }
            return .success
        }
        center.togglePlayPauseCommand.addTarget { [weak player] _ in
            guard let player, player.hasCurrentTrack else { return .noActionableNowPlayingItem }
            player.togglePlayPause()
            return .success
        }
        center.nextTrackCommand.addTarget { [weak player] _ in
            player?.next()
            return .success
        }
        center.previousTrackCommand.addTarget { [weak player] _ in
            player?.previous()
            return .success
        }
        center.changePlaybackPositionCommand.addTarget { [weak player] event in
            guard let event = event as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
            player?.seek(to: event.positionTime)
            return .success
        }

        // Like feedback (Control Center long-press / CarPlay; isActive = hearted)
        center.likeCommand.isEnabled = true
        center.likeCommand.localizedTitle = String(localized: "喜欢")
        center.likeCommand.localizedShortTitle = String(localized: "喜欢")
        center.likeCommand.addTarget { [weak player] _ in
            guard let track = player?.currentTrack else { return .noActionableNowPlayingItem }
            Task { @MainActor in
                await AccountStore.shared.toggleLike(trackID: track.id, haptic: false)
                NowPlayingManager.shared.refreshLikeState()
            }
            return .success
        }

        // NB: we deliberately do NOT register skipForward/skipBackward (±15s).
        // Enabling those commands makes iOS show "back 15s / forward 15s" on the
        // lock screen and Dynamic Island *instead of* previous/next track — a
        // podcast-style layout that's wrong for a music player and hid the
        // skip-track buttons (#83, #87). Previous/next above stay the system
        // media buttons everywhere, including CarPlay.

        // Shuffle / Repeat — backs the shuffle and repeat buttons on the CarPlay Now Playing screen.
        center.changeShuffleModeCommand.addTarget { [weak player] event in
            guard let player,
                  let event = event as? MPChangeShuffleModeCommandEvent else { return .commandFailed }
            let wantOn = event.shuffleType != .off
            if player.shuffleEnabled != wantOn { player.toggleShuffle() }
            return .success
        }
        center.changeRepeatModeCommand.addTarget { [weak player] event in
            guard let player,
                  let event = event as? MPChangeRepeatModeCommandEvent else { return .commandFailed }
            // MPRepeatType: .off / .one / .all → RepeatMode: .off / .one / .all
            let target: RepeatMode? = switch event.repeatType {
                case .off:  .off
                case .one:  .one
                case .all:  .all
                default:    nil
            }
            if let target, player.repeatMode != target { player.repeatMode = target }
            return .success
        }

        #if os(macOS)
        // Shuffle is one of the queue orders on macOS (`shuffleEnabled` is
        // derived), so observe the order and map it back to on/off.
        player.$queueOrder
            .map { $0 == .shuffled }
            .removeDuplicates()
            .sink { enabled in
                center.changeShuffleModeCommand.currentShuffleType = enabled ? .items : .off
            }
            .store(in: &playbackStateCancellables)
        #else
        player.$shuffleEnabled
            .removeDuplicates()
            .sink { enabled in
                center.changeShuffleModeCommand.currentShuffleType = enabled ? .items : .off
            }
            .store(in: &playbackStateCancellables)
        #endif

        player.$repeatMode
            .removeDuplicates()
            .sink { mode in
                center.changeRepeatModeCommand.currentRepeatType = switch mode {
                case .off: .off
                case .one: .one
                case .all: .all
                }
            }
            .store(in: &playbackStateCancellables)
    }

    /// Reflects the current track's hearted state on the like command.
    func refreshLikeState() {
        guard let track = player?.currentTrack else {
            MPRemoteCommandCenter.shared().likeCommand.isActive = false
            return
        }
        MPRemoteCommandCenter.shared().likeCommand.isActive =
            AccountStore.shared.isLiked(track.id)
    }

    func updateMetadata(for track: Track, duration: TimeInterval) {
        // Same song, same cover and artwork already published: keep the
        // current (possibly animated) artwork instead of refetching it.
        // No artwork yet means the earlier fetch failed, so retry.
        let artworkChanged = representedTrackID != track.id
            || representedTrack?.album.picUrl != track.album.picUrl
            || info[MPMediaItemPropertyArtwork] == nil
        let previousArtwork = artworkChanged ? nil : info[MPMediaItemPropertyArtwork]
        let previousInfo = info
        let isSameTrack = representedTrackID == track.id
        representedTrackID = track.id
        representedTrack = track
        if artworkChanged {
            artworkTask?.cancel()
            artworkData = nil
            #if os(iOS)
            if #available(iOS 26.0, *) {
                // Stop warming the old "next" song, then cancel the old
                // song's in-flight preparation — but keep its fullscreen
                // artwork on screen until the new one is ready.
                prewarmTask?.cancel()
                prewarmTask = nil
                if track.album.picUrl == nil {
                    // No cover to hold or warm: drop the artwork.
                    removeLockScreenArtwork()
                } else {
                    cancelLockScreenArtworkRequest()
                }
                lockScreenArtworkStopped = false
            }
            #endif
        }
        info = [
            MPMediaItemPropertyTitle: track.name,
            MPMediaItemPropertyArtist: track.artistNames,
            MPMediaItemPropertyAlbumTitle: track.album.name,
            MPMediaItemPropertyPlaybackDuration: duration,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: 0.0,
            MPNowPlayingInfoPropertyPlaybackRate: 1.0,
            // Declare the session as audio so system surfaces treat it as a
            // complete now-playing app (best-effort hardening for #36/#40).
            MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.audio.rawValue,
        ]
        info[MPMediaItemPropertyArtwork] = previousArtwork
        var publishedPrewarmedArtwork = false
        #if os(iOS)
        if #available(iOS 26.0, *),
           SettingsManager.shared.lockScreenFullScreenArtworkEnabled,
           let picUrl = track.album.picUrl {
            if artworkChanged, let prewarmed = prewarmedArtwork[picUrl],
               let cover = UIImage(data: prewarmed.data) {
                // This cover was pre-warmed while the previous song
                // played: square + fullscreen artwork go out in this
                // first write, so the lock screen swaps straight from
                // the old fullscreen cover to the new one — no square
                // in between, no re-download.
                artworkData = prewarmed.data
                info[MPMediaItemPropertyArtwork] =
                    MPMediaItemArtwork(boundsSize: cover.size) { _ in cover }
                info[MPNowPlayingInfoProperty3x4AnimatedArtwork] =
                    makeLockScreenArtwork(
                        trackID: track.id,
                        data: prewarmed.data,
                        previewImage: prewarmed.preview,
                        fallbackImage: cover
                    )
                publishedPrewarmedArtwork = true
            } else {
                // Hold the previous song's fullscreen artwork across the
                // switch instead of dropping to the square cover: the new
                // video replaces it the moment it is ready.
                info[MPNowPlayingInfoProperty3x4AnimatedArtwork] =
                    previousInfo[MPNowPlayingInfoProperty3x4AnimatedArtwork]
            }
        }
        #endif
        if isSameTrack, let lyric = publishedLyric {
            // A mid-song metadata refresh (e.g. a quality-switch restore)
            // must not drop the lyric title back to the song name until
            // the next line arrives.
            let metadata = NowPlayingLyricsFormatter.metadata(
                songTitle: track.name,
                songArtist: track.artistNames,
                currentLyric: lyric,
                isEnabled: SettingsManager.shared.lockScreenLyricsEnabled
            )
            info[MPMediaItemPropertyTitle] = metadata.title
            info[MPMediaItemPropertyArtist] = metadata.subtitle
        } else if !isSameTrack {
            publishedLyric = nil
        }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
        MPNowPlayingInfoCenter.default().playbackState = .playing
        refreshLikeState()

        if artworkChanged, !publishedPrewarmedArtwork {
            loadArtwork(for: track)
        }
        #if os(iOS)
        if #available(iOS 26.0, *), publishedPrewarmedArtwork {
            if let artworkData {
                Task { await LockScreenArtworkStore.shared.noteArtworkPublished(data: artworkData) }
            }
            maybePrewarmNextLockScreenArtwork()
        }
        #endif
    }

    /// Publishes the current lyric line as the lock-screen title
    /// ("song · artist" as the subtitle). Only writes to the center when
    /// the text actually changed, and only for the track the center is
    /// currently representing — a late line from the previous song is
    /// dropped instead of mislabelling the new one.
    func updateCurrentLyric(_ lyric: String?, for trackID: Int) {
        guard representedTrackID == trackID, let track = representedTrack else { return }
        publishedLyric = lyric
        let metadata = NowPlayingLyricsFormatter.metadata(
            songTitle: track.name,
            songArtist: track.artistNames,
            currentLyric: lyric,
            isEnabled: SettingsManager.shared.lockScreenLyricsEnabled
        )
        guard info[MPMediaItemPropertyTitle] as? String != metadata.title
            || info[MPMediaItemPropertyArtist] as? String != metadata.subtitle else { return }
        info[MPMediaItemPropertyTitle] = metadata.title
        info[MPMediaItemPropertyArtist] = metadata.subtitle
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }

    /// The plain cover fetch the lock screen has always used: 1024px through
    /// the shared image cache. Used whenever the fullscreen-artwork setting
    /// is off, below iOS 26, and as the fallback when the high-resolution
    /// fetch for the fullscreen artwork fails.
    private func loadCachedArtwork(for track: Track) {
        guard let url = track.album.picUrl?.resizedImageURL(1024) else { return }
        artworkTask = Task { [weak self] in
            let apply: ImageCache.CachedImageHandler = { [weak self] image in
                guard let self, !Task.isCancelled else { return }
                // The cached preview and the full image both land here;
                // once this track's fullscreen artwork is published, a
                // second write with a swapped square cover only makes
                // the lock screen re-render (and flash) for nothing.
                #if os(iOS)
                if #available(iOS 26.0, *),
                   self.preparedLockScreenArtworkTrackID == track.id,
                   self.info[MPMediaItemPropertyArtwork] != nil {
                    return
                }
                #endif
                let artwork = MPMediaItemArtwork(boundsSize: image.size) { _ in image }
                #if os(iOS)
                // The high-resolution fetch failed, so this cached image is
                // all we have: still build the fullscreen video from it
                // instead of leaving this song square forever. Square and
                // fullscreen go out in the same write (inside
                // `prepareLockScreenArtwork`) so the lock screen never
                // shows the square on its own first.
                if #available(iOS 26.0, *),
                   SettingsManager.shared.lockScreenFullScreenArtworkEnabled,
                   !self.lockScreenArtworkStopped,
                   self.artworkData == nil,
                   self.representedTrackID == track.id,
                   let jpegData = image.jpegData(compressionQuality: 0.92) {
                    self.artworkData = jpegData
                    self.pendingSquareArtwork = artwork
                    self.pendingSquareTrackID = track.id
                    if self.prepareLockScreenArtwork(fallbackImage: image) {
                        return
                    }
                    self.pendingSquareArtwork = nil
                    self.pendingSquareTrackID = nil
                }
                #endif
                self.info[MPMediaItemPropertyArtwork] = artwork
                MPNowPlayingInfoCenter.default().nowPlayingInfo = self.info
            }
            if let image = await ImageCache.shared.image(for: url, onCachedImage: apply) {
                apply(image)
            } else {
                // Both fetches failed, so there is no new cover: drop
                // the previous song's fullscreen artwork instead of
                // holding it for the whole song.
                #if os(iOS)
                if #available(iOS 26.0, *),
                   SettingsManager.shared.lockScreenFullScreenArtworkEnabled,
                   let self, !Task.isCancelled,
                   self.representedTrackID == track.id {
                    self.removeLockScreenArtwork()
                }
                #endif
            }
        }
    }

    private func loadArtwork(for track: Track) {
        guard track.album.picUrl != nil else { return }
        #if os(iOS)
        if #available(iOS 26.0, *), SettingsManager.shared.lockScreenFullScreenArtworkEnabled {
            loadArtworkData(for: track)
            return
        }
        #endif
        loadCachedArtwork(for: track)
    }

    #if os(iOS)
    /// Fetches the cover as raw data (2048px for NetEase covers, 1024px
    /// otherwise) so the same bytes can feed both the ordinary artwork and
    /// the fullscreen-artwork video encoder. The 2048px fetch waits for the
    /// player page's cover (768px) first, but only when that cover is
    /// already cached or being fetched: it is the biggest download, and
    /// starting it at the same time starves the small cover the player is
    /// waiting to show, so the song title changes but the cover lags.
    /// When nothing is showing the player page, no 768px fetch is in
    /// flight and waiting would only delay the fullscreen artwork.
    @available(iOS 26.0, *)
    private func loadArtworkData(for track: Track) {
        guard let picUrl = track.album.picUrl else { return }
        let isNeteaseCover = URLComponents(string: picUrl)?.host?.lowercased()
            .hasSuffix(".music.126.net") == true
        guard let requestURL = isNeteaseCover
            ? picUrl.resizedImageURL(2048) : picUrl.resizedImageURL(1024) else { return }
        artworkTask = Task { [weak self, requestURL] in
            // Player cover first, but only when the player page is
            // actually waiting on it: ImageCache dedupes, so if the
            // player page is already fetching the 768px cover this
            // just waits for it instead of downloading twice — and
            // the lock-screen fetch only starts once the small cover
            // is in hand. When the player page is not open, no 768px
            // fetch is cached or in flight, and starting one just to
            // wait for it would only delay the fullscreen artwork.
            if let playerCoverURL = picUrl.resizedImageURL(768),
               await ImageCache.shared.isCachedOrInflight(playerCoverURL) {
                _ = await ImageCache.shared.image(for: playerCoverURL)
            }
            guard !Task.isCancelled else { return }
            do {
                // The pre-warm may already have downloaded these exact
                // bytes; a cache-first request then returns instantly
                // instead of re-downloading the biggest cover at switch
                // time while the lock screen waits.
                var request = URLRequest(url: requestURL)
                request.cachePolicy = .returnCacheDataElseLoad
                let (data, _) = try await URLSession.shared.data(for: request)
                try Task.checkCancellation()
                guard let self,
                      self.representedTrackID == track.id,
                      self.representedTrack?.album.picUrl == picUrl else { return }
                guard let image = UIImage(data: data) else {
                    // The bytes are not a usable cover: fall back to the
                    // cached path, which clears the stale fullscreen
                    // artwork if that fails too.
                    self.loadCachedArtwork(for: track)
                    return
                }
                self.artworkData = data
                let artwork = MPMediaItemArtwork(boundsSize: image.size) { _ in image }
                // Square + fullscreen in ONE write: publishing the new
                // square cover while the previous song's animated
                // artwork is still attached makes the system drop to
                // the square first, then jump fullscreen when the
                // animated artwork lands a moment later. The square
                // waits in `pendingSquareArtwork` until then.
                self.pendingSquareArtwork = artwork
                self.pendingSquareTrackID = track.id
                if !self.prepareLockScreenArtwork(fallbackImage: image) {
                    self.pendingSquareArtwork = nil
                    self.pendingSquareTrackID = nil
                    self.info[MPMediaItemPropertyArtwork] = artwork
                    MPNowPlayingInfoCenter.default().nowPlayingInfo = self.info
                }
            } catch {
                // No cover at all is worse than a low-resolution one: fall
                // back to the cached path instead of leaving the lock
                // screen without artwork.
                guard !Task.isCancelled, let self,
                      self.representedTrackID == track.id else { return }
                self.loadCachedArtwork(for: track)
            }
        }
    }

    /// Re-applies the fullscreen-artwork setting to the current song, e.g.
    /// when the toggle flips. Enabling reloads the cover at full resolution;
    /// disabling drops the animated artwork and leaves the ordinary cover.
    @available(iOS 26.0, *)
    func applyLockScreenArtworkPreference() {
        prewarmTask?.cancel()
        prewarmTask = nil
        removeLockScreenArtwork()
        // The old `else` called `prepareLockScreenArtwork()` here, but
        // that returns immediately when the feature is off or there is
        // no track — disabling needs nothing beyond the removal above.
        if !lockScreenArtworkStopped,
           SettingsManager.shared.lockScreenFullScreenArtworkEnabled,
           let track = representedTrack {
            artworkTask?.cancel()
            loadArtwork(for: track)
        }
    }

    /// Marks the animated artwork as paused so no new preparation starts
    /// while playback is stopped. The published fullscreen artwork is
    /// deliberately KEPT: a pause — and the rate-0 report a lock-screen
    /// scrub sends — must not drop the lock screen to the square cover
    /// and re-serve the video on resume. The video file is already cached
    /// on disk and the prepared artwork is held in memory, so seeking no
    /// longer changes the fullscreen state at all. The artwork is dropped
    /// only when the track actually changes (see `updateMetadata`) or the
    /// feature is turned off. The request is left running too, so the
    /// system can still fetch the cached file while paused.
    @available(iOS 26.0, *)
    private func stopLockScreenArtwork() {
        lockScreenArtworkStopped = true
        lockScreenArtworkTask?.cancel()
        lockScreenArtworkTask = nil
    }

    /// Cancels the in-flight preparation without touching what is already
    /// on screen: the previous song's fullscreen artwork stays published
    /// until the new one replaces it (see `updateMetadata`). Unlike
    /// `removeLockScreenArtwork`, this keeps `preparedLockScreenArtwork` —
    /// it is the artwork currently on screen, and the pause/resume path
    /// reuses it.
    @available(iOS 26.0, *)
    private func cancelLockScreenArtworkRequest() {
        lockScreenArtworkTask?.cancel()
        lockScreenArtworkTask = nil
        pendingSquareArtwork = nil
        pendingSquareTrackID = nil
        lockScreenArtworkRequest?.cancel()
        lockScreenArtworkRequest = nil
        lockScreenArtworkRequestID = nil
    }

    @available(iOS 26.0, *)
    private func removeLockScreenArtwork() {
        lockScreenArtworkTask?.cancel()
        lockScreenArtworkTask = nil
        pendingSquareArtwork = nil
        pendingSquareTrackID = nil
        lockScreenArtworkRequest?.cancel()
        lockScreenArtworkRequest = nil
        preparedLockScreenArtwork = nil
        preparedLockScreenArtworkTrackID = nil
        // Nothing is on screen anymore, so the store may evict or clear
        // the file that was showing.
        Task { await LockScreenArtworkStore.shared.noteArtworkRemoved() }
        info.removeValue(forKey: MPNowPlayingInfoProperty3x4AnimatedArtwork)
        lockScreenArtworkRequestID = nil
        if representedTrackID != nil {
            MPNowPlayingInfoCenter.default().nowPlayingInfo = info
        }
    }

    /// Builds the animated artwork for a cover and records it as the
    /// prepared (on-screen) one. The preview handler computes the 3:4
    /// crop on demand instead of the publish path awaiting it first:
    /// the system can then request the preview and the video in
    /// parallel, rather than serially after our own preview pass.
    /// `artworkID` is the cover hash alone — the same cover on another
    /// track reuses the system's already-fetched video instead of
    /// re-requesting it and flashing.
    @available(iOS 26.0, *)
    private func makeLockScreenArtwork(
        trackID: Int,
        data: Data,
        previewImage: UIImage?,
        fallbackImage: UIImage
    ) -> MPMediaItemAnimatedArtwork {
        let requestID = UUID()
        lockScreenArtworkRequestID = requestID
        Self.lockScreenArtworkLogger.notice("Publishing Lock Screen artwork for song \(trackID, privacy: .public), request \(requestID, privacy: .public)")
        let request = LockScreenArtworkRequest(id: requestID, data: data)
        // 只用静态封面：不再取网易云的动态封面视频，锁屏全屏只放
        // 静态封面生成的视频（带人脸取景），不会再被动态视频裁掉半张脸。
        // The handlers match the Swift convenience initializer
        // (`(CGSize) async -> UIImage?` / `(CGSize) async -> URL?`),
        // not the Objective-C designated initializer's
        // completion-handler form: the single-parameter async
        // closures are the documented shape (Apple's "Providing
        // animated artwork for media items" uses this exact form).
        let artwork = MPMediaItemAnimatedArtwork(
            artworkID: LockScreenArtworkStore.identifier(data: data),
            previewImageRequestHandler: { _ in
                if let previewImage { return previewImage }
                // Same framing as the video's first frame (the store
                // caches the preview, so the encode reuses it). If the
                // crop fails, the plain cover still beats a blank.
                guard let preview = try? await LockScreenArtworkStore.shared.previewData(from: data),
                      let image = UIImage(data: preview) else {
                    return fallbackImage
                }
                return image
            },
            videoAssetFileURLRequestHandler: { _ in await request.fileURL() }
        )
        lockScreenArtworkRequest = request
        preparedLockScreenArtwork = artwork
        preparedLockScreenArtworkTrackID = trackID
        return artwork
    }

    /// Publishes the current track's fullscreen artwork once its 3:4
    /// preview is in hand, merging the pending square cover into the
    /// same write. Publishing before the preview exists would let the
    /// system fall back to the square cover while it waits; holding
    /// the previous song's fullscreen artwork for the (usually
    /// cache-hit) preview pass, then swapping both at once, does not.
    /// Returns false when fullscreen artwork cannot be published and
    /// the caller must write `info` itself.
    @available(iOS 26.0, *)
    @discardableResult
    private func prepareLockScreenArtwork(fallbackImage: UIImage? = nil) -> Bool {
        guard SettingsManager.shared.lockScreenFullScreenArtworkEnabled,
              !lockScreenArtworkStopped,
              MPNowPlayingInfoCenter.supportedAnimatedArtworkKeys.contains(
                MPNowPlayingInfoProperty3x4AnimatedArtwork
              ),
              let track = representedTrack,
              let data = artworkData,
              let fallbackImage = fallbackImage ?? UIImage(data: data) else { return false }
        if let preview = track.album.picUrl.flatMap({ prewarmedArtwork[$0]?.preview }) {
            publishLockScreenArtwork(track: track, data: data, previewImage: preview, fallbackImage: fallbackImage)
            return true
        }
        let requestID = UUID()
        lockScreenArtworkRequestID = requestID
        lockScreenArtworkTask = Task { [weak self] in
            do {
                let previewData = try await LockScreenArtworkStore.shared.previewData(from: data)
                try Task.checkCancellation()
                guard let self,
                      self.lockScreenArtworkRequestID == requestID,
                      self.representedTrackID == track.id,
                      SettingsManager.shared.lockScreenFullScreenArtworkEnabled,
                      !self.lockScreenArtworkStopped else { return }
                guard let preview = UIImage(data: previewData) else {
                    // The preview could not be decoded: publish the
                    // square cover alone instead of holding the
                    // previous song's fullscreen artwork all song.
                    self.mergePendingSquareArtwork(for: track.id)
                    self.removeLockScreenArtwork()
                    self.maybePrewarmNextLockScreenArtwork()
                    return
                }
                self.publishLockScreenArtwork(track: track, data: data, previewImage: preview, fallbackImage: fallbackImage)
            } catch is CancellationError {
                // Track change or toggle-off cancels the preparation.
            } catch {
                Self.lockScreenArtworkLogger.error("Failed to prepare Lock Screen artwork: \(error.localizedDescription, privacy: .public)")
                guard let self, self.lockScreenArtworkRequestID == requestID else { return }
                self.mergePendingSquareArtwork(for: track.id)
                self.removeLockScreenArtwork()
                self.maybePrewarmNextLockScreenArtwork()
            }
        }
        return true
    }

    @available(iOS 26.0, *)
    private func mergePendingSquareArtwork(for trackID: Int) {
        if pendingSquareTrackID == trackID, let pendingSquareArtwork {
            info[MPMediaItemPropertyArtwork] = pendingSquareArtwork
        }
        pendingSquareArtwork = nil
        pendingSquareTrackID = nil
    }

    @available(iOS 26.0, *)
    private func publishLockScreenArtwork(
        track: Track,
        data: Data,
        previewImage: UIImage,
        fallbackImage: UIImage
    ) {
        mergePendingSquareArtwork(for: track.id)
        info[MPNowPlayingInfoProperty3x4AnimatedArtwork] = makeLockScreenArtwork(
            trackID: track.id,
            data: data,
            previewImage: previewImage,
            fallbackImage: fallbackImage
        )
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
        // The artwork is on screen from here on: protect its
        // file now, instead of only when the system gets around
        // to requesting the video (see `noteArtworkPublished`).
        Task { await LockScreenArtworkStore.shared.noteArtworkPublished(data: data) }
        lockScreenArtworkTask = nil
        maybePrewarmNextLockScreenArtwork()
    }

    /// Starts a background pre-warm of the next track's Lock Screen video
    /// once the current song's artwork is settled, so the file is already
    /// cached when the song switches. Runs only while the feature is on,
    /// nothing else is preparing, and the connection is a free, unmetered
    /// one: pre-warming is speculative work for a song that may never
    /// play, so on cellular, in Low Data Mode, or before the network
    /// state is known, the song just prepares at switch time instead.
    /// Never touches `nowPlayingInfo`.
    @available(iOS 26.0, *)
    private func maybePrewarmNextLockScreenArtwork() {
        guard SettingsManager.shared.lockScreenFullScreenArtworkEnabled,
              !lockScreenArtworkStopped,
              lockScreenArtworkTask == nil,
              let next = player?.upcomingTracks.first,
              next.id != representedTrackID else { return }
        let network = DownloadManager.shared.network
        guard network.isKnown, network.connected,
              !network.expensive, !network.constrained else { return }
        prewarmTask?.cancel()
        prewarmTask = Task(priority: .utility) { [weak self] in
            await self?.prewarmLockScreenArtwork(for: next)
        }
    }

    /// Fetches the next track's cover, forces the video file into the
    /// store cache, and keeps the cover bytes + decoded preview in
    /// memory so the switch can publish fullscreen artwork in its
    /// first write. Starts a few seconds late: the encoder is shared,
    /// and pre-warming must not queue ahead of the current song's own
    /// preview/video requests. Errors just mean this song falls back
    /// to preparing at switch time.
    @available(iOS 26.0, *)
    private func prewarmLockScreenArtwork(for track: Track) async {
        guard let picUrl = track.album.picUrl,
              prewarmedArtwork[picUrl] == nil else { return }
        let isNeteaseCover = URLComponents(string: picUrl)?.host?.lowercased()
            .hasSuffix(".music.126.net") == true
        guard let requestURL = isNeteaseCover
            ? picUrl.resizedImageURL(2048) : picUrl.resizedImageURL(1024) else { return }
        do {
            try await Task.sleep(for: .seconds(3))
            var request = URLRequest(url: requestURL)
            request.cachePolicy = .returnCacheDataElseLoad
            let (data, _) = try await URLSession.shared.data(for: request)
            try Task.checkCancellation()
            let previewData = try await LockScreenArtworkStore.shared.previewData(from: data)
            try Task.checkCancellation()
            _ = try await LockScreenArtworkStore.shared.prepare(
                data: data, requestID: UUID()
            )
            try Task.checkCancellation()
            guard let preview = UIImage(data: previewData) else { return }
            prewarmedArtwork[picUrl] = (data: data, preview: preview)
            prewarmedArtworkOrder.removeAll { $0 == picUrl }
            prewarmedArtworkOrder.append(picUrl)
            // Two decoded 1440×1920 previews are plenty (the song
            // playing and the one after it); older ones go.
            while prewarmedArtworkOrder.count > 2 {
                prewarmedArtwork.removeValue(forKey: prewarmedArtworkOrder.removeFirst())
            }
        } catch is CancellationError {
            // Superseded by a track change: the new song warms its own next.
        } catch {
            Self.lockScreenArtworkLogger.error("Failed to pre-warm Lock Screen artwork for song \(track.id, privacy: .public): \(String(describing: error), privacy: .public)")
        }
    }

    #endif

    func updateElapsed(_ elapsed: TimeInterval, rate: Double) {
        #if os(iOS)
        if #available(iOS 26.0, *), rate > 0, lockScreenArtworkStopped {
            lockScreenArtworkStopped = false
            if let prepared = preparedLockScreenArtwork,
               preparedLockScreenArtworkTrackID == representedTrackID {
                info[MPNowPlayingInfoProperty3x4AnimatedArtwork] = prepared
            } else if lockScreenArtworkTask == nil, representedTrack != nil {
                // Skipped tracks while paused: nothing was ever prepared
                // for this song, so build it now instead of staying square.
                prepareLockScreenArtwork()
            }
        }
        #endif
        info[MPNowPlayingInfoPropertyElapsedPlaybackTime] = elapsed
        info[MPNowPlayingInfoPropertyPlaybackRate] = rate
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
        MPNowPlayingInfoCenter.default().playbackState = rate > 0 ? .playing : .paused
        #if os(iOS)
        if #available(iOS 26.0, *), rate == 0 {
            stopLockScreenArtwork()
        }
        #endif
    }

    func clear() {
        artworkTask?.cancel()
        artworkTask = nil
        #if os(iOS)
        if #available(iOS 26.0, *) {
            prewarmTask?.cancel()
            prewarmTask = nil
            prewarmedArtwork = [:]
            prewarmedArtworkOrder = []
            removeLockScreenArtwork()
        }
        #endif
        representedTrackID = nil
        representedTrack = nil
        publishedLyric = nil
        artworkData = nil
        info = [:]
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        MPNowPlayingInfoCenter.default().playbackState = .stopped
        MPRemoteCommandCenter.shared().likeCommand.isActive = false
    }
}
