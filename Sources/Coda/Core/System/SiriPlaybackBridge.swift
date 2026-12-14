// SiriPlaybackBridge.swift — public bridge for the app target's App Intents.
//
// App Shortcuts (AppShortcutsProvider) must live in the app target for
// Xcode's build-time metadata extraction, but PlayerService/AccountStore are
// internal to CodaCore. Like CarPlayConnector, this is the narrow public
// surface the app target forwards to; all playback goes through the existing
// PlayerService entry points, nothing here reimplements playback.
//
// Every method returns the sentence Siri should speak (success or the
// reason it could not play), so the intents stay one-liners.

#if os(iOS)
import Combine
import Foundation

/// A user playlist as the Siri entity layer sees it (id + spoken name).
public struct SiriPlaylistRef: Sendable, Equatable {
    public let id: Int
    public let name: String

    public init(id: Int, name: String) {
        self.id = id
        self.name = name
    }
}

@MainActor
public final class SiriPlaybackBridge {
    public static let shared = SiriPlaybackBridge()

    private var playlistObserver: AnyCancellable?
    private var bootstrapTask: Task<Void, Never>?

    private init() {}

    // MARK: - Playlist-change observation

    /// Calls `onChange` whenever the signed-in account's playlist list
    /// changes (create / rename / delete / library refresh / account
    /// switch all funnel through `userPlaylists`), so the app target can
    /// refresh the App Shortcut parameters Siri matches against.
    /// Debounced: a library refresh assigns the list in bursts.
    public func observePlaylistChanges(_ onChange: @escaping @MainActor () -> Void) {
        // Register once at launch as well: if the system-side
        // parameter cache was cleared (upgrade/reinstall) and the
        // refreshed list equals the snapshot, no change ever fires
        // and "播放歌单《歌单名》" stays unmatchable.
        onChange()
        playlistObserver = AccountStore.shared.$userPlaylists
            .dropFirst()
            .map { $0.map { SiriPlaylistRef(id: $0.id, name: $0.name) } }
            .removeDuplicates()
            .debounce(for: .seconds(1), scheduler: DispatchQueue.main)
            .sink { _ in Task { @MainActor in onChange() } }
    }

    // MARK: - Library

    /// The current account's created + subscribed playlists, in library
    /// order. The liked-songs list is excluded: it has its own phrases
    /// （随机/顺序播放我喜欢的音乐） and its stored name is not what people say.
    public func playlists() async -> [SiriPlaylistRef] {
        await ensureReady()
        guard AccountStore.shared.provider == .netease, AccountStore.shared.isLoggedIn else { return [] }
        return AccountStore.shared.userPlaylists
            .filter { !$0.isLikedSongsList && !$0.name.isEmpty }
            .map { SiriPlaylistRef(id: $0.id, name: $0.name) }
    }

    // MARK: - Transport

    public func resume() async -> String {
        // openAppWhenRun brings the app forward for this intent;
        // make sure it lands past the splash cover wall.
        NotificationCenter.default.post(name: .openMainInterface, object: nil)
        let player = PlayerService.shared
        // 「打开 Heartbeat 播放音乐」 with nothing queued yet should
        // still play something: fall back to daily recommendations.
        guard let track = player.currentTrack else {
            return await playDailyRecommendations()
        }
        if player.isPlaying { return "已经在播放《\(track.name)》" }
        player.togglePlayPause()
        return "继续播放《\(track.name)》"
    }

    public func pause() -> String {
        let player = PlayerService.shared
        guard player.currentTrack != nil else { return "还没有在播放的歌曲" }
        guard player.isPlaying else { return "已经暂停了" }
        player.pause()
        return "已暂停"
    }

    public func next() -> String {
        let player = PlayerService.shared
        guard player.currentTrack != nil else { return "还没有在播放的歌曲" }
        player.next()
        if let track = player.currentTrack { return "下一首，《\(track.name)》" }
        return "已经是最后一首了"
    }

    public func previous() -> String {
        let player = PlayerService.shared
        guard player.currentTrack != nil else { return "还没有在播放的歌曲" }
        player.previous()
        if let track = player.currentTrack { return "上一首，《\(track.name)》" }
        return "已经是第一首了"
    }

    // MARK: - Library playback

    public func playDailyRecommendations() async -> String {
        if let problem = await libraryProblem() { return problem }
        return await play(context: .daily, spokenName: "每日推荐")
    }

    /// Plays 我喜欢的音乐 with the player's shuffle mode actually switched
    /// to match the phrase before the queue starts.
    public func playLikedSongs(shuffle: Bool) async -> String {
        if let problem = await libraryProblem() { return problem }
        guard let liked = AccountStore.shared.likedSongsPlaylist else {
            return "还没有找到我喜欢的音乐"
        }
        setShuffle(shuffle)
        clearRepeatOne()
        let dialog = await play(
            context: .playlist(id: liked.id, name: liked.name),
            spokenName: "我喜欢的音乐")
        // play() clears FM mode, which is the one state toggleShuffle()
        // refuses to touch; if the pre-set was refused, fix the mode now
        // that the new queue is running.
        setShuffle(shuffle)
        clearRepeatOne()
        return dialog
    }

    public func playPlaylist(id: Int, name: String) async -> String {
        if let problem = await libraryProblem() { return problem }
        return await play(context: .playlist(id: id, name: name), spokenName: "歌单《\(name)》")
    }

    // MARK: - Internals

    /// Siri can cold-launch the app in the background with no scene, so the
    /// library bootstrap the main window normally runs may not have happened.
    private func ensureReady() async {
        // Retry when a previous bootstrap failed or was superseded
        // mid-flight: cookie present but no profile means the
        // library is not actually ready, whatever the latch says.
        let account = AccountStore.shared
        let needsRetry = account.provider == .netease
            && account.hasAuthCookie && !account.isLoggedIn
        guard !account.isBootstrapped || needsRetry else { return }
        if bootstrapTask == nil {
            bootstrapTask = Task { @MainActor in
                await AccountStore.shared.bootstrap()
            }
        }
        await bootstrapTask?.value
        bootstrapTask = nil
    }

    /// Why library playback cannot run right now, or nil if it can.
    /// Daily/liked/playlist resolution is NetEase-only (PlayerService.resolve
    /// goes through NeteaseAPI), so other platforms say so instead of
    /// failing silently behind a toast nobody sees.
    private func libraryProblem() async -> String? {
        await ensureReady()
        guard AccountStore.shared.provider == .netease else {
            return "Siri 播放目前只支持网易云账号"
        }
        guard AccountStore.shared.isLoggedIn else {
            return "请先在 Heartbeat 里登录网易云账号"
        }
        return nil
    }

    private func setShuffle(_ enabled: Bool) {
        let player = PlayerService.shared
        if player.shuffleEnabled != enabled {
            player.toggleShuffle()
        }
    }

    /// "随机/顺序播放我喜欢的音乐" must actually move through the list:
    /// repeat-one would pin playback to the first track. Drop it to
    /// repeat-all so the playlist still loops as a whole.
    private func clearRepeatOne() {
        let player = PlayerService.shared
        if player.repeatMode == .one {
            player.repeatMode = .all
        }
    }

    /// Resolves a place through the same path CarPlay and the recents list
    /// use, then starts it. `haptic: false`: nobody tapped anything.
    private func play(context: PlayContext, spokenName: String) async -> String {
        do {
            guard let resolved = try await PlayerService.shared.resolve(context),
                  !resolved.tracks.isEmpty else {
                return "\(spokenName)里还没有歌曲"
            }
            PlayerService.shared.play(
                tracks: resolved.tracks, source: resolved.source,
                context: context, haptic: false)
            return "正在播放\(spokenName)"
        } catch {
            return "\(spokenName)加载失败，请稍后再试"
        }
    }
}
#endif
