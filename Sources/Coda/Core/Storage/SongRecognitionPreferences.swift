import Foundation

/// How long one recognition run listens (durations, verbatim).
enum SongRecognitionDuration: Int, CaseIterable, Identifiable {
    case quick = 3
    case balanced = 6
    case extended = 9
    case continuous = 0

    var id: Int { rawValue }

    var maximumDuration: Int? {
        isContinuous ? nil : rawValue
    }

    var isContinuous: Bool {
        self == .continuous
    }

    var title: String {
        switch self {
        case .quick: String(localized: "3 秒")
        case .balanced: String(localized: "6 秒")
        case .extended: String(localized: "9 秒")
        case .continuous: String(localized: "持续")
        }
    }

    var detail: String {
        switch self {
        case .quick: String(localized: "快")
        case .balanced: String(localized: "推荐")
        case .extended: String(localized: "更稳")
        case .continuous: String(localized: "一直听")
        }
    }
}

/// Where the audio to identify comes from (two sources, verbatim).
enum SongRecognitionAudioSource: String, CaseIterable, Identifiable {
    case microphone
    case systemAudio

    var id: String { rawValue }

    static var availableCases: [Self] {
        // The runtime check below is not the only gate: with the
        // iOS 26.5 SDK `canImport(ScreenCaptureKit)` is false for iOS
        // (the framework arrived with the iOS 27 SDK), so this
        // collapses to microphone-only until the iOS build moves to
        // Xcode 27 — see the #warning in
        // SongRecognitionSystemAudioCapture.swift. The os(iOS) gate
        // keeps macOS on microphone-only: the capture class is
        // iOS-only, so a future macOS with ScreenCaptureKit must
        // not be offered the mode.
        #if os(iOS) && canImport(ScreenCaptureKit)
        if isSystemAudioSupported { return allCases }
        #endif
        return [.microphone]
    }

    /// iOS 27+ at runtime. A plain runtime version check, not `#available`:
    /// the release is built with the iOS 26.5 SDK, which does not know
    /// iOS 27, so `#available(iOS 27, *)` stays false even on iOS 27 devices
    /// and the system-audio mode never shows up.
    static var isSystemAudioSupported: Bool {
        ProcessInfo.processInfo.operatingSystemVersion.majorVersion >= 27
    }

    var title: String {
        switch self {
        case .microphone: String(localized: "麦克风")
        case .systemAudio: String(localized: "系统音频")
        }
    }

    var detail: String {
        switch self {
        case .microphone: String(localized: "用麦克风收听周围正在放的音乐")
        case .systemAudio: String(localized: "识别系统正在播放的音频，可选任意 App 或整个系统")
        }
    }

    var systemImage: String {
        switch self {
        case .microphone: "mic.fill"
        case .systemAudio: "speaker.wave.2.fill"
        }
    }

    var preparationTitle: String {
        self == .microphone
            ? String(localized: "正在准备麦克风…")
            : String(localized: "正在准备音频采集…")
    }

    var permissionMessage: String {
        self == .microphone
            ? String(localized: "需要麦克风权限才能收听周围的音乐")
            : String(localized: "请在弹出的选择器里选取要识别的音频")
    }
}

/// Persisted song-recognition settings. preferences, rewritten as
/// ObservableObject for iOS 16 (same pattern as SkylineLyricsPreferences).
/// Owned by SettingsManager as `songRecognition`.
final class SongRecognitionPreferences: ObservableObject {
    private enum Key {
        static let duration = "songRecognition.duration"
        static let audioSource = "songRecognition.audioSource"
    }

    @Published var duration: SongRecognitionDuration {
        didSet {
            defaults.set(duration.rawValue, forKey: Key.duration)
        }
    }

    @Published var audioSource: SongRecognitionAudioSource {
        didSet { defaults.set(audioSource.rawValue, forKey: Key.audioSource) }
    }

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let savedSource = defaults.string(forKey: Key.audioSource)
            .flatMap(SongRecognitionAudioSource.init(rawValue:)) ?? .microphone
        audioSource = SongRecognitionAudioSource.availableCases.contains(savedSource)
            ? savedSource : .microphone
        if defaults.object(forKey: Key.duration) != nil {
            duration =
                SongRecognitionDuration(
                    rawValue: defaults.integer(
                        forKey: Key.duration
                    )
                )
                ?? .balanced
        } else {
            duration = .balanced
        }
    }
}
