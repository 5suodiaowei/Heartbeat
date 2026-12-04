import Foundation

/// Lock-screen Now Playing title/subtitle: with lock-screen lyrics on,
/// the current lyric line is the big title and "song · artist" the
/// subtitle; otherwise — or with no lyric line — the song name and
/// artist, exactly as before.
struct NowPlayingLyricsMetadata: Equatable {
    let title: String
    let subtitle: String
}

enum NowPlayingLyricsFormatter {
    static func metadata(
        songTitle: String,
        songArtist: String,
        currentLyric: String?,
        isEnabled: Bool
    ) -> NowPlayingLyricsMetadata {
        guard isEnabled,
              let lyric = currentLyric?.trimmingCharacters(in: .whitespacesAndNewlines),
              !lyric.isEmpty else {
            return NowPlayingLyricsMetadata(title: songTitle, subtitle: songArtist)
        }
        return NowPlayingLyricsMetadata(
            title: lyric,
            subtitle: "\(songTitle) · \(songArtist)"
        )
    }
}
