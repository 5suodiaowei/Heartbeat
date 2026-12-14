// HeartbeatAppIntents.swift — Siri App Shortcuts (App Intents).
//
// These types live in the app target on purpose: Xcode's build-time App
// Intents metadata extraction scans the app binary, so an
// AppShortcutsProvider inside CodaCore would never be found by Siri.
// Playback itself is forwarded to SiriPlaybackBridge in CodaCore, the same
// thin-bridge pattern CarPlaySceneDelegate uses. No Siri entitlement is
// involved; App Shortcuts work with any signing certificate.
//
// Phrase budget: App Shortcuts allow at most 10 phrases. This file declares
// 8 (one per shortcut below) — count again before adding any.

import AppIntents
import CodaCore
import Foundation

// MARK: - Playlist entity

/// One of the signed-in account's playlists, matched by spoken name.
struct PlaylistEntity: AppEntity {
    static var typeDisplayRepresentation: TypeDisplayRepresentation { "歌单" }
    static var defaultQuery = PlaylistEntityQuery()

    let id: Int
    let name: String

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(name)")
    }
}

struct PlaylistEntityQuery: EntityStringQuery {
    func entities(for identifiers: [Int]) async throws -> [PlaylistEntity] {
        let playlists = await SiriPlaybackBridge.shared.playlists()
        return identifiers.compactMap { id in
            playlists.first(where: { $0.id == id })
                .map { PlaylistEntity(id: $0.id, name: $0.name) }
        }
    }

    func entities(matching string: String) async throws -> [PlaylistEntity] {
        let playlists = await SiriPlaybackBridge.shared.playlists()
        let spoken = string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !spoken.isEmpty else { return playlists.map(entity) }
        // Exact name first, then containment either way, so a shortened
        // spoken name still resolves to the playlist Siri heard.
        let exact = playlists.filter { $0.name == spoken }
        if !exact.isEmpty { return exact.map(entity) }
        return playlists
            .filter { $0.name.contains(spoken) || spoken.contains($0.name) }
            .map(entity)
    }

    func suggestedEntities() async throws -> [PlaylistEntity] {
        await SiriPlaybackBridge.shared.playlists().map(entity)
    }

    private func entity(_ ref: SiriPlaylistRef) -> PlaylistEntity {
        PlaylistEntity(id: ref.id, name: ref.name)
    }
}

// MARK: - Intents

struct ResumePlaybackIntent: AppIntent {
    static var title: LocalizedStringResource { "继续播放" }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        .result(dialog: "\(SiriPlaybackBridge.shared.resume())")
    }
}

struct PausePlaybackIntent: AppIntent {
    static var title: LocalizedStringResource { "暂停播放" }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        .result(dialog: "\(SiriPlaybackBridge.shared.pause())")
    }
}

struct NextTrackIntent: AppIntent {
    static var title: LocalizedStringResource { "下一首" }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        .result(dialog: "\(SiriPlaybackBridge.shared.next())")
    }
}

struct PreviousTrackIntent: AppIntent {
    static var title: LocalizedStringResource { "上一首" }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        .result(dialog: "\(SiriPlaybackBridge.shared.previous())")
    }
}

struct PlayDailyRecommendationsIntent: AppIntent {
    static var title: LocalizedStringResource { "播放每日推荐" }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        .result(dialog: "\(await SiriPlaybackBridge.shared.playDailyRecommendations())")
    }
}

struct PlayLikedSongsShuffledIntent: AppIntent {
    static var title: LocalizedStringResource { "随机播放我喜欢的音乐" }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        .result(dialog: "\(await SiriPlaybackBridge.shared.playLikedSongs(shuffle: true))")
    }
}

struct PlayLikedSongsInOrderIntent: AppIntent {
    static var title: LocalizedStringResource { "顺序播放我喜欢的音乐" }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        .result(dialog: "\(await SiriPlaybackBridge.shared.playLikedSongs(shuffle: false))")
    }
}

struct PlayPlaylistIntent: AppIntent {
    static var title: LocalizedStringResource { "播放歌单" }

    @Parameter(title: "歌单")
    var playlist: PlaylistEntity

    static var parameterSummary: some ParameterSummary {
        Summary("播放歌单 \(\.$playlist)")
    }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        .result(dialog: "\(await SiriPlaybackBridge.shared.playPlaylist(id: playlist.id, name: playlist.name))")
    }
}

// MARK: - Shortcuts

struct HeartbeatShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: ResumePlaybackIntent(),
            phrases: ["在 \(.applicationName) 里继续播放"],
            shortTitle: "继续播放",
            systemImageName: "play.fill")
        AppShortcut(
            intent: PausePlaybackIntent(),
            phrases: ["在 \(.applicationName) 里暂停"],
            shortTitle: "暂停",
            systemImageName: "pause.fill")
        AppShortcut(
            intent: NextTrackIntent(),
            phrases: ["在 \(.applicationName) 里播放下一首"],
            shortTitle: "下一首",
            systemImageName: "forward.fill")
        AppShortcut(
            intent: PreviousTrackIntent(),
            phrases: ["在 \(.applicationName) 里播放上一首"],
            shortTitle: "上一首",
            systemImageName: "backward.fill")
        AppShortcut(
            intent: PlayDailyRecommendationsIntent(),
            phrases: ["在 \(.applicationName) 里播放每日推荐"],
            shortTitle: "每日推荐",
            systemImageName: "calendar")
        AppShortcut(
            intent: PlayLikedSongsShuffledIntent(),
            phrases: ["在 \(.applicationName) 里随机播放我喜欢的音乐"],
            shortTitle: "随机播放我喜欢的音乐",
            systemImageName: "shuffle")
        AppShortcut(
            intent: PlayLikedSongsInOrderIntent(),
            phrases: ["在 \(.applicationName) 里顺序播放我喜欢的音乐"],
            shortTitle: "顺序播放我喜欢的音乐",
            systemImageName: "list.number")
        AppShortcut(
            intent: PlayPlaylistIntent(),
            phrases: ["在 \(.applicationName) 里播放歌单 \(\.$playlist)"],
            shortTitle: "播放歌单",
            systemImageName: "music.note.list")
    }
}
