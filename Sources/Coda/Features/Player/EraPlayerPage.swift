// SPDX-License-Identifier: GPL-3.0-only
// Era ("music through the decades") player page. Layout and motion follow
// the reference clip the user supplied (kitesmotion "music player that
// time-travels through formats"): a large media object in the centre, the
// song title and artist, a progress bar with play/pause, a big year label
// and a horizontal tick-mark dial at the bottom. Dragging the dial scrubs
// through years and morphs the object between a spinning vinyl record with
// a tonearm (1970s), a cassette tape with a printed J-card (1985), a
// rainbow-reflective spinning CD (1991) and a classic iPod with a click
// wheel (2015). Each era cross-fades the background gradient to its
// palette, flips the object in with a 3D rotation and a spring, rolls the
// year label, and ticks haptically on each year. Playback itself is the
// real PlayerService; the dial only changes the object's era, never the
// song. Reduce Motion replaces the flip/spin with cross-fades.

#if os(iOS)
import SwiftUI

struct EraPlayerPage: View {
    @EnvironmentObject private var player: PlayerService
    @Environment(\.dismissNowPlayingAction) private var dismissNowPlayingAction
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// Dial position in years, fractional while dragging.
    @State private var dialYear: Double = 1970
    @State private var dragStartYear: Double?
    @State private var scrubProgress: Double?

    private static let yearRange = 1970.0...2015.0
    private var year: Int { Int(dialYear.rounded()) }
    private var era: Era { Era(year: year) }

    var body: some View {
        GeometryReader { geo in
            ZStack {
                background
                VStack(spacing: 0) {
                    header
                    Spacer(minLength: 8)
                    mediaObject(size: min(geo.size.width - 72, geo.size.height * 0.36))
                    Spacer(minLength: 16)
                    trackInfo
                    progressBar
                        .padding(.top, 18)
                    transport
                        .padding(.top, 10)
                    Spacer(minLength: 12)
                    yearLabel
                    dial
                        .padding(.top, 6)
                        .padding(.bottom, 18)
                }
                .padding(.horizontal, 28)
            }
            .frame(width: geo.size.width, height: geo.size.height)
        }
        .foregroundStyle(.white)
    }

    // MARK: - Background

    private var background: some View {
        LinearGradient(colors: era.palette, startPoint: .top, endPoint: .bottom)
            .ignoresSafeArea()
            .animation(reduceMotion ? .easeInOut(duration: 0.25)
                                    : .easeInOut(duration: 0.6), value: era)
    }

    // MARK: - Header / track info

    private var header: some View {
        HStack {
            Button {
                if let dismissNowPlayingAction {
                    dismissNowPlayingAction()
                } else {
                    withAnimation(NowPlayingPresentationMetrics.presentationAnimation) {
                        player.showNowPlaying = false
                    }
                }
            } label: {
                Image(systemName: "chevron.down")
                    .font(.system(size: 17, weight: .semibold))
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel(String(localized: "关闭播放器"))
            Spacer()
            Text(era.formatName)
                .font(.system(size: 13, weight: .semibold))
                .tracking(2)
                .foregroundStyle(.white.opacity(0.65))
            Spacer()
            Color.clear.frame(width: 44, height: 44)
        }
        .padding(.top, 8)
    }

    private var trackInfo: some View {
        VStack(spacing: 5) {
            Text(player.currentTrack?.name ?? String(localized: "未在播放"))
                .font(.system(size: 24, weight: .bold))
                .lineLimit(1)
            Text(player.currentTrack?.artistNames ?? " ")
                .font(.system(size: 16))
                .foregroundStyle(.white.opacity(0.65))
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity)
    }

    // MARK: - Progress / transport (real playback)

    private var progressBar: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: !player.isPlaying && scrubProgress == nil)) { _ in
            let duration = max(player.duration, 0)
            let position = scrubProgress ?? player.progress
            let fraction = duration > 0 ? min(max(position / duration, 0), 1) : 0
            VStack(spacing: 7) {
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule().fill(.white.opacity(0.28))
                        Capsule().fill(.white)
                            .frame(width: max(5, geo.size.width * fraction))
                    }
                    .frame(height: 5)
                    .contentShape(Rectangle().inset(by: -14))
                    .gesture(
                        DragGesture(minimumDistance: 0)
                            .onChanged { value in
                                guard duration > 0 else { return }
                                let f = min(max(value.location.x / geo.size.width, 0), 1)
                                scrubProgress = f * duration
                            }
                            .onEnded { _ in
                                if let scrubProgress { player.seek(to: scrubProgress) }
                                scrubProgress = nil
                            }
                    )
                }
                .frame(height: 5)
                HStack {
                    Text(Self.timeText(position))
                    Spacer()
                    Text("-" + Self.timeText(max(duration - position, 0)))
                }
                .font(.system(size: 12, weight: .medium).monospacedDigit())
                .foregroundStyle(.white.opacity(0.65))
            }
        }
    }

    private var transport: some View {
        HStack(spacing: 44) {
            transportButton("backward.fill", size: 30) { player.previous() }
            transportButton(player.isPlaying ? "pause.fill" : "play.fill", size: 46) {
                player.togglePlayPause()
            }
            transportButton("forward.fill", size: 30) { player.next() }
        }
    }

    private func transportButton(_ symbol: String, size: CGFloat,
                                 action: @escaping () -> Void) -> some View {
        Button {
            IMusicHaptics.alwaysImpact()
            action()
        } label: {
            Image(systemName: symbol)
                .font(.system(size: size, weight: .semibold))
                .frame(width: 64, height: 64)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private static func timeText(_ seconds: TimeInterval) -> String {
        let total = Int(seconds.rounded())
        return String(format: "%d:%02d", total / 60, total % 60)
    }

    // MARK: - Year + dial

    private var yearLabel: some View {
        Text(verbatim: "\(year)")
            .font(.system(size: 54, weight: .bold, design: .rounded).monospacedDigit())
            .contentTransition(reduceMotion ? .opacity : .numericText())
            .animation(reduceMotion ? nil : .spring(response: 0.35, dampingFraction: 0.85),
                       value: year)
    }

    /// Horizontal tick-mark dial: one tick per year, the centre tick is the
    /// current year. Dragging scrubs; each year crossed ticks haptically.
    private var dial: some View {
        let tickSpacing: CGFloat = 14
        return Canvas { context, size in
            let centreX = size.width / 2
            for tickYear in Int(Self.yearRange.lowerBound)...Int(Self.yearRange.upperBound) {
                let x = centreX + CGFloat(Double(tickYear) - dialYear) * tickSpacing
                guard x > -4, x < size.width + 4 else { continue }
                let isDecade = tickYear % 10 == 0
                let height: CGFloat = isDecade ? 26 : 15
                let rect = CGRect(x: x - 1, y: (size.height - height) / 2,
                                  width: 2, height: height)
                context.fill(Path(roundedRect: rect, cornerRadius: 1),
                             with: .color(.white.opacity(isDecade ? 0.85 : 0.4)))
            }
            let marker = CGRect(x: centreX - 1.5, y: 0, width: 3, height: size.height)
            context.fill(Path(roundedRect: marker, cornerRadius: 1.5),
                         with: .color(era.accent))
        }
        .frame(height: 44)
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { value in
                    if dragStartYear == nil { dragStartYear = dialYear }
                    let start = dragStartYear ?? dialYear
                    let proposed = start - Double(value.translation.width / tickSpacing)
                    let clamped = min(max(proposed, Self.yearRange.lowerBound),
                                      Self.yearRange.upperBound)
                    if Int(clamped.rounded()) != year {
                        IMusicHaptics.alwaysImpact()
                    }
                    dialYear = clamped
                }
                .onEnded { _ in
                    dragStartYear = nil
                    // Settle onto the nearest year; a new drag mid-settle
                    // simply retargets from the live value.
                    withAnimation(reduceMotion ? nil
                                  : .spring(response: 0.4, dampingFraction: 0.85)) {
                        dialYear = Double(year)
                    }
                }
        )
        .accessibilityElement()
        .accessibilityLabel(String(localized: "年代拨盘"))
        .accessibilityValue("\(year)")
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment:
                dialYear = min(dialYear + 1, Self.yearRange.upperBound)
            case .decrement:
                dialYear = max(dialYear - 1, Self.yearRange.lowerBound)
            @unknown default:
                break
            }
            IMusicHaptics.alwaysImpact()
        }
    }

    // MARK: - Media object

    private var artworkURL: URL? {
        player.currentTrack?.album.picUrl.flatMap(URL.init(string:))
    }

    private func mediaObject(size: CGFloat) -> some View {
        ZStack {
            switch era {
            case .vinyl: vinyl(size: size)
            case .cassette: cassette(size: size)
            case .cd: cd(size: size)
            case .ipod: ipod(size: size)
            }
        }
        .frame(width: size, height: size)
        .id(era)
        .transition(reduceMotion
            ? .opacity
            : .asymmetric(
                insertion: .modifier(active: FlipModifier(angle: -70, scale: 0.85),
                                     identity: FlipModifier(angle: 0, scale: 1)),
                removal: .modifier(active: FlipModifier(angle: 70, scale: 0.85),
                                   identity: FlipModifier(angle: 0, scale: 1))))
        .animation(reduceMotion ? .easeInOut(duration: 0.25)
                                : .spring(response: 0.55, dampingFraction: 0.78),
                   value: era)
    }

    /// Spinning while playing; a still frame under Reduce Motion.
    private func spinAngle(at date: Date, period: Double) -> Double {
        guard player.isPlaying, !reduceMotion else { return 0 }
        return date.timeIntervalSinceReferenceDate
            .truncatingRemainder(dividingBy: period) / period * 360
    }

    private func vinyl(size: CGFloat) -> some View {
        ZStack {
            TimelineView(.animation(paused: !player.isPlaying || reduceMotion)) { timeline in
                ZStack {
                    Circle().fill(Color.black)
                    ForEach(0..<7, id: \.self) { ring in
                        Circle()
                            .stroke(.white.opacity(0.09), lineWidth: 1)
                            .padding(CGFloat(ring) * size * 0.045 + size * 0.06)
                    }
                    CachedAsyncImage(url: artworkURL)
                        .frame(width: size * 0.38, height: size * 0.38)
                        .clipShape(Circle())
                    Circle().fill(.black).frame(width: 9, height: 9)
                }
                .rotationEffect(.degrees(spinAngle(at: timeline.date, period: 3.6)))
            }
            .shadow(color: .black.opacity(0.45), radius: 24, y: 14)
            // Tonearm resting on the record while playing, parked when paused.
            tonearm(size: size)
        }
    }

    private func tonearm(size: CGFloat) -> some View {
        let pivot = CGPoint(x: size * 0.94, y: size * 0.06)
        return ZStack {
            Capsule()
                .fill(LinearGradient(colors: [.white.opacity(0.9), .gray],
                                     startPoint: .top, endPoint: .bottom))
                .frame(width: 7, height: size * 0.52)
                .offset(y: size * 0.26)
                .rotationEffect(.degrees(player.isPlaying ? 24 : 6),
                                anchor: .top)
                .position(pivot)
            Circle()
                .fill(RadialGradient(colors: [.white, .gray],
                                     center: .center, startRadius: 2, endRadius: 16))
                .frame(width: 30, height: 30)
                .position(pivot)
        }
        .frame(width: size, height: size)
        .animation(reduceMotion ? nil : .spring(response: 0.7, dampingFraction: 0.8),
                   value: player.isPlaying)
    }

    private func cassette(size: CGFloat) -> some View {
        let width = size * 1.04
        let height = size * 0.74
        return VStack(spacing: height * 0.07) {
            // Printed J-card label carrying the cover.
            HStack(spacing: 10) {
                CachedAsyncImage(url: artworkURL)
                    .frame(width: height * 0.34, height: height * 0.34)
                    .clipShape(RoundedRectangle(cornerRadius: 4))
                VStack(alignment: .leading, spacing: 3) {
                    Text(player.currentTrack?.name ?? " ")
                        .font(.system(size: 15, weight: .bold))
                        .foregroundStyle(.black.opacity(0.85))
                        .lineLimit(1)
                    Text(player.currentTrack?.artistNames ?? " ")
                        .font(.system(size: 12))
                        .foregroundStyle(.black.opacity(0.55))
                        .lineLimit(1)
                    Text(verbatim: "\(year) · SIDE A")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(era.accent)
                }
                Spacer(minLength: 0)
            }
            .padding(10)
            .background(Color(red: 0.96, green: 0.93, blue: 0.86))
            .clipShape(RoundedRectangle(cornerRadius: 6))
            // Tape window with two reels.
            TimelineView(.animation(paused: !player.isPlaying || reduceMotion)) { timeline in
                HStack(spacing: width * 0.24) {
                    reel(diameter: height * 0.3,
                         angle: spinAngle(at: timeline.date, period: 2.4))
                    reel(diameter: height * 0.3,
                         angle: spinAngle(at: timeline.date, period: 2.4))
                }
                .padding(.vertical, height * 0.05)
                .frame(maxWidth: .infinity)
                .background(Color.black.opacity(0.75))
                .clipShape(RoundedRectangle(cornerRadius: 8))
            }
        }
        .padding(14)
        .frame(width: width, height: height)
        .background(LinearGradient(colors: [Color(white: 0.32), Color(white: 0.16)],
                                   startPoint: .top, endPoint: .bottom))
        .clipShape(RoundedRectangle(cornerRadius: 14))
        .shadow(color: .black.opacity(0.45), radius: 24, y: 14)
    }

    private func reel(diameter: CGFloat, angle: Double) -> some View {
        ZStack {
            Circle().fill(Color(white: 0.92))
            ForEach(0..<6, id: \.self) { tooth in
                Capsule()
                    .fill(Color(white: 0.25))
                    .frame(width: diameter * 0.13, height: diameter * 0.34)
                    .offset(y: -diameter * 0.24)
                    .rotationEffect(.degrees(Double(tooth) * 60))
            }
            Circle().fill(Color(white: 0.25)).frame(width: diameter * 0.2,
                                                    height: diameter * 0.2)
        }
        .frame(width: diameter, height: diameter)
        .rotationEffect(.degrees(angle))
    }

    private func cd(size: CGFloat) -> some View {
        TimelineView(.animation(paused: !player.isPlaying || reduceMotion)) { timeline in
            ZStack {
                Circle()
                    .fill(AngularGradient(
                        colors: [.red, .orange, .yellow, .green, .cyan, .blue,
                                 .purple, .pink, .red],
                        center: .center))
                    .opacity(0.85)
                Circle()
                    .fill(RadialGradient(colors: [.white.opacity(0.95),
                                                  .white.opacity(0.55),
                                                  .clear],
                                         center: .center,
                                         startRadius: size * 0.1,
                                         endRadius: size * 0.5))
                CachedAsyncImage(url: artworkURL)
                    .frame(width: size * 0.34, height: size * 0.34)
                    .clipShape(Circle())
                    .overlay(Circle().stroke(.white.opacity(0.7), lineWidth: 1))
                Circle().fill(.white.opacity(0.9)).frame(width: size * 0.09,
                                                          height: size * 0.09)
                Circle().stroke(.black.opacity(0.18), lineWidth: 1)
                    .frame(width: size * 0.09, height: size * 0.09)
            }
            .rotationEffect(.degrees(spinAngle(at: timeline.date, period: 5)))
        }
        .shadow(color: .black.opacity(0.4), radius: 24, y: 14)
    }

    private func ipod(size: CGFloat) -> some View {
        let width = size * 0.62
        let height = size * 1.02
        return VStack(spacing: height * 0.05) {
            // Screen with the cover and track.
            VStack(spacing: 6) {
                CachedAsyncImage(url: artworkURL)
                    .frame(width: width * 0.52, height: width * 0.52)
                    .clipShape(RoundedRectangle(cornerRadius: 4))
                Text(player.currentTrack?.name ?? " ")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.black.opacity(0.85))
                    .lineLimit(1)
                Text(player.currentTrack?.artistNames ?? " ")
                    .font(.system(size: 10))
                    .foregroundStyle(.black.opacity(0.5))
                    .lineLimit(1)
            }
            .padding(10)
            .frame(maxWidth: .infinity)
            .background(LinearGradient(colors: [.white, Color(white: 0.88)],
                                       startPoint: .top, endPoint: .bottom))
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8)
                .stroke(.black.opacity(0.15), lineWidth: 1))
            clickWheel(diameter: width * 0.78)
        }
        .padding(width * 0.09)
        .frame(width: width, height: height)
        .background(LinearGradient(colors: [.white, Color(white: 0.82)],
                                   startPoint: .topLeading, endPoint: .bottomTrailing))
        .clipShape(RoundedRectangle(cornerRadius: width * 0.14))
        .shadow(color: .black.opacity(0.45), radius: 24, y: 14)
    }

    private func clickWheel(diameter: CGFloat) -> some View {
        ZStack {
            Circle().fill(Color(white: 0.94))
                .overlay(Circle().stroke(.black.opacity(0.08), lineWidth: 1))
            Circle().fill(.white)
                .frame(width: diameter * 0.42, height: diameter * 0.42)
                .overlay(Circle().stroke(.black.opacity(0.08), lineWidth: 1))
            wheelLabel("MENU", x: 0, y: -diameter * 0.36)
            wheelLabel("⏮", x: -diameter * 0.36, y: 0)
            wheelLabel("⏭", x: diameter * 0.36, y: 0)
            wheelLabel("⏯", x: 0, y: diameter * 0.36)
        }
        .frame(width: diameter, height: diameter)
        .foregroundStyle(.gray)
    }

    private func wheelLabel(_ text: String, x: CGFloat, y: CGFloat) -> some View {
        Text(verbatim: text)
            .font(.system(size: 11, weight: .semibold))
            .offset(x: x, y: y)
    }

    // MARK: - Era model

    private enum Era: Hashable {
        case vinyl, cassette, cd, ipod

        init(year: Int) {
            switch year {
            case ..<1980: self = .vinyl
            case ..<1990: self = .cassette
            case ..<2005: self = .cd
            default: self = .ipod
            }
        }

        var formatName: String {
            switch self {
            case .vinyl: "VINYL"
            case .cassette: "CASSETTE"
            case .cd: "COMPACT DISC"
            case .ipod: "iPod"
            }
        }

        var accent: Color {
            switch self {
            case .vinyl: Color(red: 0.95, green: 0.55, blue: 0.25)
            case .cassette: Color(red: 0.85, green: 0.3, blue: 0.25)
            case .cd: Color(red: 0.3, green: 0.9, blue: 0.85)
            case .ipod: Color(red: 1, green: 0.35, blue: 0.75)
            }
        }

        /// Sepia, grey, teal, magenta — the reference palettes.
        var palette: [Color] {
            switch self {
            case .vinyl:
                [Color(red: 0.23, green: 0.14, blue: 0.08),
                 Color(red: 0.45, green: 0.28, blue: 0.14),
                 Color(red: 0.12, green: 0.07, blue: 0.04)]
            case .cassette:
                [Color(red: 0.16, green: 0.16, blue: 0.18),
                 Color(red: 0.38, green: 0.38, blue: 0.42),
                 Color(red: 0.08, green: 0.08, blue: 0.1)]
            case .cd:
                [Color(red: 0.02, green: 0.2, blue: 0.22),
                 Color(red: 0.05, green: 0.45, blue: 0.48),
                 Color(red: 0.01, green: 0.1, blue: 0.12)]
            case .ipod:
                [Color(red: 0.25, green: 0.04, blue: 0.2),
                 Color(red: 0.55, green: 0.1, blue: 0.42),
                 Color(red: 0.12, green: 0.02, blue: 0.1)]
            }
        }
    }

    private struct FlipModifier: ViewModifier {
        let angle: Double
        let scale: CGFloat

        func body(content: Content) -> some View {
            content
                .scaleEffect(scale)
                .rotation3DEffect(.degrees(angle), axis: (x: 0, y: 1, z: 0),
                                  perspective: 0.55)
                .opacity(angle == 0 ? 1 : 0.25)
        }
    }
}
#endif
