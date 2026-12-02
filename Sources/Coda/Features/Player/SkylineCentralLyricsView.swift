// SPDX-License-Identifier: GPL-3.0-only
// Adapted from Upstream 4934cc9 (GPL-3.0-only). See ThirdPartyNotices/MeloX.md.
// Upstream renders its central lyrics with `SynchronizedLyricText` and
// `LyricGlowTextRenderer`, which Heartbeat does not have. This version
// keeps structure — the custom layout, previous/current/next
// roles, entrance timing — but renders each line with Heartbeat's own
// `LyricText`, the native `KaraokeLyricLine` wipe replacing it on the
// current line (the portrait page's pattern: the base is hidden while
// the wipe is up, `.padding(-8)` for glow).
// The current line's focus is the playback progress inside the line,
// read from the lyric cursor at 30 Hz (engine clock + fine-tune offset
// + the 0.2s line lead, the same basis as the karaoke wipe): it drives
// the scale-up (1 → maximumPlaybackScale); the line colour is the cover accent
// for current and previous lines, white only for the next line.
// Lines without word timings get evenly-split pseudo timings while
// the word-jump setting is on; with it off, the whole line lights up
// at once. Heartbeat lines carry no duration, so a line lasts until
// the next line starts; the last line lasts until its last word ends,
// or 5s.

import SwiftUI

struct SkylineCentralLyricsView: View {
    @Environment(\.accessibilityReduceMotion) private var accessibilityReduceMotion
    @ObservedObject private var settings = SettingsManager.shared

    let lyrics: [LyricLine]
    let activeIndex: Int
    let currentLyricFontSize: CGFloat
    let nextLyricFontSize: CGFloat
    let nextLyricOpacity: Double
    let spacing: CGFloat
    let size: CGSize
    let accentRGB: SIMD3<Double>
    let maximumPlaybackScale: CGFloat

    private struct Entry: Identifiable {
        let line: LyricLine
        let index: Int
        var id: LyricLine.ID { line.id }
    }

    private var accentColor: Color {
        Color(red: accentRGB.x, green: accentRGB.y, blue: accentRGB.z)
    }

    var body: some View {
        SkylineLyricsLayout(
            size: size,
            previewScale: previewScale,
            maximumPlaybackScale: maximumPlaybackScale,
            spacing: spacing
        ) {
            ForEach(visibleLines) { entry in
                let role = role(at: entry.index)

                SkylineCentralLyricRow(
                    line: entry.line,
                    role: role,
                    fontSize: currentLyricFontSize,
                    width: size.width,
                    accentColor: accentColor,
                    maximumPlaybackScale: maximumPlaybackScale,
                    lineDuration: lineDuration(at: entry.index),
                    usesPseudoTiming: settings.lyricsWordJumpEnabled,
                    wordTimed: lyricsWordTimed,
                    previewScale: previewScale,
                    nextOpacity: nextLyricOpacity,
                    outgoingTravel: outgoingTravel,
                    entranceDuration: entranceDuration(at: activeIndex)
                )
                .layoutValue(key: SkylineLyricRoleKey.self, value: role)
                .transition(
                    .asymmetric(
                        insertion: .opacity.combined(
                            with: .offset(y: max(nextLyricFontSize * 3.4, 72))
                        ),
                        removal: .opacity
                    )
                )
            }
        }
        .animation(
            accessibilityReduceMotion
                ? nil
                : skylineSmoothAnimation(duration: entranceDuration(at: activeIndex)),
            value: lyrics[activeIndex].id
        )
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityLabel)
        .accessibilityValue("当前歌词")
    }

    private var visibleLines: [Entry] {
        let firstIndex = max(activeIndex - 1, lyrics.startIndex)
        let lastIndex = min(activeIndex + 1, lyrics.endIndex - 1)
        return (firstIndex...lastIndex).map { Entry(line: lyrics[$0], index: $0) }
    }

    private var previewScale: CGFloat {
        nextLyricFontSize / currentLyricFontSize
    }

    /// Mirrors PlayerService's updateLyricsCursor: line-only lyrics lead
    /// by 0.2s, authored word timings use their original timestamps.
    /// The scale-up focus below must use the same lead as the line
    /// selection and the karaoke wipe, or it lags both.
    private var lyricsWordTimed: Bool {
        settings.verbatimLyrics && lyrics.contains { $0.words?.isEmpty == false }
    }

    private var outgoingTravel: CGFloat {
        max(currentLyricFontSize * 0.55, 28)
    }

    private var accessibilityLabel: String {
        let line = lyrics[activeIndex]
        guard lyrics.indices.contains(activeIndex + 1) else { return line.text }
        return "\(line.text)；下一句：\(lyrics[activeIndex + 1].text)"
    }

    private func role(at index: Int) -> SkylineLyricRole {
        if index < activeIndex { return .previous }
        return index == activeIndex ? .current : .next
    }

    /// How long a line lasts: until the next line starts; the last line
    /// lasts until its last word ends, or 5s when there are no words.
    private func lineDuration(at index: Int) -> TimeInterval {
        if lyrics.indices.contains(index + 1) {
            return max(lyrics[index + 1].time - lyrics[index].time, 0.5)
        }
        if let lastWordEnd = lyrics[index].words?.last?.end {
            return max(lastWordEnd - lyrics[index].time, 1)
        }
        return 5
    }

    private func entranceDuration(at index: Int) -> TimeInterval {
        let duration = lineDuration(at: index)
        guard duration.isFinite, duration > 0 else { return 0.46 }
        return min(max(duration * 0.72, 0.06), 0.46)
    }
}

/// One central lyric row, owning its exit animation.
///
/// The exit (fade + rise) is driven by an explicit `exitAmount` state,
/// animated with `withAnimation` from `.onChange(of: role)` — NOT by a
/// `.animation(value: role)` modifier. That modifier's fast ease-out
/// never actually governed the fade: frame-by-frame measurement of a
/// real switch shows the outgoing line's brightness staying flat for
/// ~160ms (the blur snaps on within one frame while the line is still
/// bright), then collapsing — the fade and the rise resolve to the
/// container's entrance spring, which starts at zero velocity. So the
/// line turned into a bright blurred ghost and hung behind the new
/// one. The layout now leaves a `.previous` line at the centre, and
/// this row's own offset carries it up on the same fast ease-out as
/// the fade; the exit blur is gone entirely, so the line leaves as a
/// clean fading line instead of a smear. The entrance is untouched:
/// it still uses the entrance spring below, and the karaoke wipe,
/// the next-line preview, reduce motion and the word-jump toggle are
/// all unchanged.
private struct SkylineCentralLyricRow: View {
    @Environment(\.accessibilityReduceMotion) private var accessibilityReduceMotion

    let line: LyricLine
    let role: SkylineLyricRole
    let fontSize: CGFloat
    let width: CGFloat
    let accentColor: Color
    let maximumPlaybackScale: CGFloat
    let lineDuration: TimeInterval
    let usesPseudoTiming: Bool
    let wordTimed: Bool
    let previewScale: CGFloat
    let nextOpacity: Double
    let outgoingTravel: CGFloat
    let entranceDuration: TimeInterval

    @State private var exitAmount: CGFloat
    @State private var exitStartOpacity: Double
    @State private var previousRole: SkylineLyricRole

    init(
        line: LyricLine,
        role: SkylineLyricRole,
        fontSize: CGFloat,
        width: CGFloat,
        accentColor: Color,
        maximumPlaybackScale: CGFloat,
        lineDuration: TimeInterval,
        usesPseudoTiming: Bool,
        wordTimed: Bool,
        previewScale: CGFloat,
        nextOpacity: Double,
        outgoingTravel: CGFloat,
        entranceDuration: TimeInterval
    ) {
        self.line = line
        self.role = role
        self.fontSize = fontSize
        self.width = width
        self.accentColor = accentColor
        self.maximumPlaybackScale = maximumPlaybackScale
        self.lineDuration = lineDuration
        self.usesPseudoTiming = usesPseudoTiming
        self.wordTimed = wordTimed
        self.previewScale = previewScale
        self.nextOpacity = nextOpacity
        self.outgoingTravel = outgoingTravel
        self.entranceDuration = entranceDuration
        // A row first built as the outgoing line starts already gone;
        // otherwise it would flash at full brightness over the new line.
        _exitAmount = State(initialValue: role == .previous ? 1 : 0)
        _exitStartOpacity = State(initialValue: 1)
        _previousRole = State(initialValue: role)
    }

    var body: some View {
        SkylineCentralLyricText(
            line: line,
            role: role,
            fontSize: fontSize,
            width: width,
            accentColor: accentColor,
            maximumPlaybackScale: maximumPlaybackScale,
            lineDuration: lineDuration,
            usesPseudoTiming: usesPseudoTiming,
            wordTimed: wordTimed
        )
        .scaleEffect(role == .next ? previewScale : 1)
        .offset(y: role == .previous ? -outgoingTravel * exitAmount : 0)
        .opacity(displayedOpacity)
        .animation(
            accessibilityReduceMotion
                ? nil
                : skylineSmoothAnimation(duration: entranceDuration),
            value: role
        )
        .onChange(of: role) { newRole in
            if newRole == .previous {
                // Pin the fade's starting brightness without animation,
                // so a preview line fades from dim instead of flashing
                // to full brightness first.
                var transaction = Transaction()
                transaction.disablesAnimations = true
                withTransaction(transaction) {
                    exitStartOpacity = opacity(for: previousRole)
                    previousRole = newRole
                }
                withAnimation(exitAnimation) { exitAmount = 1 }
            } else {
                // The exit state is not read outside `.previous`, so
                // reset it without animation; the row itself fades and
                // slides back with the entrance spring above.
                var transaction = Transaction()
                transaction.disablesAnimations = true
                withTransaction(transaction) {
                    exitAmount = 0
                    previousRole = newRole
                }
            }
        }
    }

    private var displayedOpacity: Double {
        if role == .previous {
            return exitStartOpacity * Double(1 - exitAmount)
        }
        return opacity(for: role)
    }

    private var exitAnimation: Animation? {
        accessibilityReduceMotion ? nil : .easeOut(duration: 0.25)
    }

    private func opacity(for role: SkylineLyricRole) -> Double {
        switch role {
        case .previous: 0
        case .current: 1
        case .next: nextOpacity
        }
    }
}

private struct SkylineCentralLyricText: View {
    @EnvironmentObject private var player: PlayerService
    @ObservedObject private var cursor = PlayerService.shared.lyricsCursor

    let line: LyricLine
    let role: SkylineLyricRole
    let fontSize: CGFloat
    let width: CGFloat
    let accentColor: Color
    let maximumPlaybackScale: CGFloat
    let lineDuration: TimeInterval
    let usesPseudoTiming: Bool
    let wordTimed: Bool

    var body: some View {
        // One rendering path for every role. upstream renders a line with a
        // single SynchronizedLyricText from preview through playback and
        // departure — only drawing properties animate. The old if/else
        // swapped the whole branch on role change, and that swap is what
        // flashed at the switch: the outgoing line instantly lost its
        // playback scale (1.10 -> 1.0) and flipped accent -> white in a
        // single frame, on top of the blur + fade; and the entering line
        // swapped plain text for the karaoke view mid-animation, leaving
        // a stale dim copy behind at the entry position until the
        // animation finished.
        // The focus (0...1) is the playback progress inside the line,
        // sampled at 30 Hz: it grows the line from 1x to the maximum
        // scale. The colour is the cover accent throughout (upstream: the
        // current line is the accent colour, sung and unsung alike —
        // only the wipe dims the unsung part). The native karaoke wipe
        // draws over the base text and advances on its own display link.
        TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: !player.isPlaying)) { _ in
            let focus = roleFocus
            let scale = 1 + (max(maximumPlaybackScale, 1) - 1) * focus
            lyricRow(color: rowColor)
                .scaleEffect(scale, anchor: .center)
        }
    }

    /// Playback progress inside this line. Live for the current line; 1
    /// for a finished (outgoing) line, so it keeps its full scale while
    /// it exits instead of snapping back to 1x; 0 for the upcoming line.
    /// (upstream: focus is 1 for previous and current, 0 for next, and it
    /// animates as animatableData.)
    private var roleFocus: CGFloat {
        switch role {
        case .current: playbackFocus
        case .previous: 1
        case .next: 0
        }
    }

    /// The current line — and the outgoing line, which upstream keeps in the
    /// accent colour while it fades — use the cover accent throughout.
    /// The upcoming line stays white.
    private var rowColor: Color {
        role == .next ? .white : accentColor
    }

    @ViewBuilder
    private func lyricRow(color: Color) -> some View {
        // The karaoke wipe draws the current line on its own — and the
        // outgoing line too, so its glow fades with the row instead of
        // being swapped for the bright base text at the role change.
        // The base text stays only as the row's geometry, exactly like
        // the portrait page (.opacity(karaoke ? 0 : 1) there). Drawing the
        // base bright AND the wipe bright doubles every sung glyph —
        // the wipe lifts sung glyphs by size * 0.065 (~3.5pt at 54pt)
        // and keeps them lifted once sung, so the lifted bright copy
        // sits above the base bright copy. Unsung glyphs are not
        // lifted, which is why only the lit characters showed the
        // double. (An empty line keeps its base: the wipe draws
        // nothing for it, and the base is the "♪" placeholder.)
        let overlayWords = role == .current || role == .previous ? effectiveWords : nil
        let karaokeDrawsLine = overlayWords.map { !$0.isEmpty } ?? false
        LyricText(
            line: line,
            size: fontSize,
            weight: .bold,
            color: color,
            alignment: .center,
            coreTextLayout: true
        )
        .frame(width: width)
        .opacity(karaokeDrawsLine ? 0 : 1)
        .overlay(alignment: .center) {
            if let words = overlayWords {
                KaraokeLyricLine(
                    line: line, words: words, size: fontSize, weight: .bold,
                    color: color, alignment: .center,
                    revision: cursor.seekRevision,
                    playing: player.isPlaying
                )
                .padding(-8)
                .frame(width: width)
            }
        }
    }

    /// Playback progress inside this line, 0...1. Read from the same
    /// lyric clock the karaoke wipe reads (cursor.playbackTime is the
    /// engine clock plus the fine-tune offset), plus the 0.2s line lead
    /// the cursor applies to line-only lyrics — the raw engine time
    /// used to lag both, so the scale-up trailed the wipe and the line
    /// change whenever an offset was set or the lyrics were line-only.
    private var playbackFocus: CGFloat {
        guard lineDuration > 0 else { return 0 }
        let focusTime = cursor.playbackTime + (wordTimed ? 0 : 0.2)
        let progress = (focusTime - line.time) / lineDuration
        return CGFloat(min(max(progress, 0), 1))
    }

    /// Real word timings when the line has them; evenly-split pseudo
    /// timings while word-jump is on; nil otherwise, so the whole line
    /// lights up at once. Pseudo timings baked into the line still obey
    /// the toggle — only real timings wipe with it off.
    private var effectiveWords: [LyricWord]? {
        if let words = line.words, !words.isEmpty {
            if line.wordsArePseudo, !usesPseudoTiming { return nil }
            return words
        }
        guard usesPseudoTiming else { return nil }
        return pseudoWords
    }

    private var pseudoWords: [LyricWord] {
        var units: [String] = []
        for run in line.text.split(whereSeparator: \.isWhitespace) {
            let text = String(run)
            if text.contains(where: Self.isCJK) {
                units += text.map(String.init)
            } else {
                units.append(text)
            }
        }
        guard !units.isEmpty else { return [] }
        // Same clamp as TimedLyricLine.makePseudoSyllables: lineDuration
        // is only the gap until the next line, so spread the wipe across
        // the estimated sung content instead of crawling through the
        // silence after it; the line then stays fully lit until the next
        // line starts.
        let sungDuration = min(lineDuration, LyricVocalDurationEstimator.estimatedDuration(for: line.text))
        let step = sungDuration / Double(units.count)
        return units.enumerated().map { offset, text in
            LyricWord(text: text, start: line.time + Double(offset) * step, duration: step)
        }
    }

    private static func isCJK(_ character: Character) -> Bool {
        guard let scalar = character.unicodeScalars.first else { return false }
        let value = scalar.value
        return (0x4E00...0x9FFF).contains(value)
            || (0x3400...0x4DBF).contains(value)
            || (0x3040...0x30FF).contains(value)
            || (0xAC00...0xD7AF).contains(value)
    }
}
