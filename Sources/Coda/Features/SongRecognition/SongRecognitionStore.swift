// SPDX-License-Identifier: GPL-3.0-only
// Adapted from Upstream 4934cc9 (GPL-3.0-only). See ThirdPartyNotices/MeloX.md.
// The upstream store is @Observable and takes its NeteaseAPI as an environment
// object; this version is ObservableObject for the iOS 16 target and calls
// Heartbeat's static NeteaseAPI directly. The enrichment step is different
// too: instead of songDetails call (which would look the NetEase
// song IDs up in the *current* platform's catalog when another tab is
// active), each result is mapped to the current platform via
// NeteaseAPI.resolveToCurrentPlatform.

#if os(iOS)
import Foundation
import UIKit
import UserNotifications

enum SongRecognitionPhase: Equatable {
    case ready
    case requestingPermission
    case listening
    case matching
    case results
    case noMatch
    case failed(SongRecognitionFailure)

    var isWorking: Bool {
        switch self {
        case .requestingPermission, .listening, .matching:
            true
        case .ready, .results, .noMatch, .failed:
            false
        }
    }
}

struct SongRecognitionFailure: Equatable {
    let message: String
    let opensSystemSettings: Bool
}

@MainActor
final class SongRecognitionStore: ObservableObject {
    private static let queryInterval = 3
    private static let maximumStoredResults = 100

    /// A continuous session gives up on the match step (fingerprint +
    /// server lookup) after this many consecutive transient failures
    /// instead of retrying forever: a logged-out or revoked session, a
    /// persistent server error, or a dead network never recovers by
    /// waiting, and an "always listening" session stuck in another app
    /// would otherwise burn data and battery invisibly. Five failures
    /// with the backoff below spans roughly a minute of retries, so a
    /// short blip (backgrounded WebKit, network drop) still recovers.
    private static let maximumConsecutiveMatchFailures = 5
    /// Cap for the exponential retry backoff below (3s, 6s, 12s, 24s…).
    private static let maximumMatchRetryDelay = 30

    @Published private(set) var phase: SongRecognitionPhase = .ready
    @Published private(set) var results: [SongRecognitionResult] = []
    @Published private(set) var isContinuous = false
    @Published private(set) var audioSource: SongRecognitionAudioSource = .microphone

    private let recorder = SongRecognitionAudioRecorder()

    private let fingerprintGenerator =
        NeteaseAudioFingerprintGenerator()

    private var recognitionTask: Task<Void, Never>?

    private var generation = 0

    func start(
        duration: SongRecognitionDuration,
        source: SongRecognitionAudioSource
    ) {
        guard !phase.isWorking else { return }

        let previousTask = recognitionTask
        previousTask?.cancel()
        recorder.cancel()
        generation &+= 1
        let currentGeneration = generation
        results = []
        isContinuous = duration.isContinuous
        audioSource = source
        phase = .requestingPermission
        // Banner permission, so a recognized song can pop a banner while
        // the user is in another app. iOS only prompts once; without it
        // only the haptic in notifyRecognized fires.
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }

        recognitionTask = Task { @MainActor [weak self] in
            // Let an earlier asynchronous capture startup finish its cleanup.
            await previousTask?.value
            guard let self else { return }
            guard !Task.isCancelled, generation == currentGeneration else { return }
            await recognize(
                duration: duration,
                source: source,
                generation: currentGeneration
            )
        }
    }

    func stopContinuousRecognition() {
        guard isContinuous, phase.isWorking else { return }

        generation &+= 1
        recognitionTask?.cancel()
        recorder.cancel()
        phase = results.isEmpty ? .noMatch : .results
    }

    func cancel() {
        let wasWorking = phase.isWorking
        generation &+= 1
        recognitionTask?.cancel()
        recorder.cancel()
        if wasWorking {
            phase = .ready
        }
    }

    private func recognize(
        duration: SongRecognitionDuration,
        source: SongRecognitionAudioSource,
        generation currentGeneration: Int
    ) async {
        defer {
            if generation == currentGeneration {
                recognitionTask = nil
            }
        }

        do {
            try await recorder.start(
                maximumDuration: duration.maximumDuration,
                source: source
            )
            defer {
                if generation == currentGeneration { recorder.stop() }
            }
            try Task.checkCancellation()
            guard generation == currentGeneration else { return }

            phase = .listening
            // Consecutive transient match failures in this session.
            // Reset by every successful fingerprint + lookup; hitting
            // the cap ends the session with an error instead of
            // looping silently (see the match catch below).
            var consecutiveMatchFailures = 0
            var nextQueryDuration = min(
                Self.queryInterval,
                duration.maximumDuration ?? Self.queryInterval
            )

            while true {
                // Phase 1: wait for enough audio.
                let snapshot: SongRecognitionAudioSnapshot
                do {
                    var fresh = try await waitForSnapshot(
                        minimumTotalDuration: nextQueryDuration
                    )

                    try Task.checkCancellation()
                    guard generation == currentGeneration else { return }

                    if source != .microphone {
                        // No foreground wait here: recognition has to
                        // complete while the user is in another app (e.g.
                        // Douyin). Fingerprint generation has its own
                        // timeout, so a suspended WebKit process surfaces
                        // an error instead of hanging this loop where
                        // Cancel can't be reached.
                        try Task.checkCancellation()
                        if let latest = try recorder.snapshot() { fresh = latest }
                    }

                    snapshot = fresh
                } catch let error as CancellationError {
                    throw error
                } catch {
                    guard generation == currentGeneration else { return }
                    // A continuous session keeps listening through a
                    // transient gap (silence, paused playback) instead
                    // of ending where the user can't see it; a dead
                    // capture or unconvertible audio still ends it.
                    if duration.isContinuous,
                       isTransientSnapshotError(error) {
                        phase = .listening
                        try await Task.sleep(for: .seconds(Self.queryInterval))
                        continue
                    }
                    throw error
                }

                if snapshot.reachedLimit {
                    recorder.stop()
                    phase = .matching
                }

                // Phase 2: fingerprint the clip and look it up.
                do {
                    let fingerprint =
                        try await fingerprintGenerator.generate(
                            from: snapshot.samples
                        )
                    let candidates = try await NeteaseAPI.audioMatches(
                        fingerprint: fingerprint,
                        duration: snapshot.duration
                    )

                    // The fingerprint and the lookup both succeeded:
                    // this match cycle counts as healthy even when it
                    // found no song, so a later failure starts a fresh
                    // retry budget instead of inheriting old ones.
                    consecutiveMatchFailures = 0

                    try Task.checkCancellation()
                    guard generation == currentGeneration else { return }

                    let immediateResults = candidateResults(
                        from: candidates
                    )
                    if !immediateResults.isEmpty {
                        if duration.isContinuous {
                            mergeContinuousResults(immediateResults)
                            phase = .listening
                        } else {
                            recorder.stop()
                            results = immediateResults
                            if let first = immediateResults.first { notifyRecognized(first) }
                            phase = .results
                        }

                        let detailedResults = await resolvedResults(
                            from: immediateResults
                        )
                        guard generation == currentGeneration else {
                            return
                        }
                        if duration.isContinuous {
                            mergeContinuousResults(detailedResults)
                        } else {
                            results = detailedResults
                            return
                        }
                    }
                } catch let error as CancellationError {
                    throw error
                } catch {
                    guard generation == currentGeneration else { return }
                    // A continuous session keeps listening through a
                    // transient failure (fingerprint timeout while
                    // backgrounded, network blip) instead of ending
                    // where the user can't see it — but only up to
                    // maximumConsecutiveMatchFailures times, with
                    // exponential backoff. Past the cap, or on a
                    // non-transient error (logged out, revoked
                    // session, persistent server error), the error is
                    // rethrown so the session ends visibly in .failed
                    // instead of looping silently in another app.
                    if duration.isContinuous,
                       isTransientMatchError(error) {
                        consecutiveMatchFailures += 1
                        guard consecutiveMatchFailures <= Self.maximumConsecutiveMatchFailures else {
                            throw error
                        }
                        phase = .listening
                        try await Task.sleep(
                            for: .seconds(
                                Self.matchRetryDelay(
                                    for: consecutiveMatchFailures
                                )
                            )
                        )
                        continue
                    }
                    throw error
                }

                if snapshot.reachedLimit {
                    phase = .noMatch
                    return
                }

                phase = .listening
                let nextDuration =
                    snapshot.totalDuration + Self.queryInterval
                nextQueryDuration = min(
                    duration.maximumDuration ?? nextDuration,
                    nextDuration
                )
            }
        } catch is CancellationError {
            guard generation == currentGeneration else { return }
            phase = .ready
        } catch {
            guard generation == currentGeneration else { return }
            let recordingError =
                error as? SongRecognitionRecordingError
            phase = .failed(
                SongRecognitionFailure(
                    message: error.localizedDescription,
                    opensSystemSettings:
                        recordingError?.opensSystemSettings ?? false
                )
            )
        }
    }

    private func waitForSnapshot(
        minimumTotalDuration: Int
    ) async throws -> SongRecognitionAudioSnapshot {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(
            by: .seconds(Self.queryInterval + 4)
        )

        while true {
            try Task.checkCancellation()
            if let snapshot = try recorder.snapshot(),
               snapshot.totalDuration >= minimumTotalDuration
                    || snapshot.reachedLimit {
                return snapshot
            }
            guard clock.now < deadline else {
                throw audioSource != .microphone
                    ? SongRecognitionRecordingError.captureTimedOut
                    : SongRecognitionRecordingError.recordingTimedOut
            }
            try await Task.sleep(for: .milliseconds(100))
        }
    }

    /// Transient snapshot errors a continuous session rides out
    /// instead of ending: nothing heard yet (silence, paused
    /// playback). Any other snapshot error means the capture itself
    /// died or the audio could not be converted, and the session
    /// ends as before.
    private func isTransientSnapshotError(_ error: Error) -> Bool {
        guard let recordingError = error as? SongRecognitionRecordingError else {
            return false
        }
        switch recordingError {
        case .captureTimedOut, .recordingTimedOut:
            return true
        default:
            return false
        }
    }

    /// Delay before the Nth consecutive transient match retry:
    /// 3s, 6s, 12s, 24s, capped at maximumMatchRetryDelay.
    private static func matchRetryDelay(for consecutiveFailures: Int) -> Int {
        min(
            Self.queryInterval * (1 << max(consecutiveFailures - 1, 0)),
            Self.maximumMatchRetryDelay
        )
    }

    /// Whether a fingerprint/lookup error is worth retrying in a
    /// continuous session. Only genuinely transient failures qualify:
    /// fingerprint timeouts and runtime hiccups, and transport-level
    /// network blips. Everything else ends the session visibly — a
    /// logged-out/revoked session (.needLogin) never recovers by
    /// waiting, a business error is the server refusing the request,
    /// a decoding error means the reply (or the request) is malformed,
    /// and a missing fingerprint runtime cannot recover by retrying.
    /// The retry cap in the match catch is the backstop for any
    /// transient-looking error that turns out to be persistent.
    private func isTransientMatchError(_ error: Error) -> Bool {
        if let fingerprintError = error as? NeteaseAudioFingerprintError {
            switch fingerprintError {
            case .resourcesMissing:
                return false
            case .timedOut, .runtimeFailed, .invalidResult:
                return true
            }
        }
        if let apiError = error as? NeteaseAPIError {
            switch apiError {
            case .needLogin:
                return false
            case .http(let status):
                // 5xx and 429 may clear on their own; any other
                // status is a persistent rejection of the request.
                return status == 429 || (500..<600).contains(status)
            case .business, .decoding:
                return false
            }
        }
        if let urlError = error as? URLError {
            switch urlError.code {
            case .timedOut, .notConnectedToInternet,
                 .networkConnectionLost, .cannotFindHost,
                 .cannotConnectToHost, .dnsLookupFailed,
                 .secureConnectionFailed, .dataNotAllowed:
                return true
            default:
                return false
            }
        }
        // Unknown error type: fail visibly instead of assuming it
        // is a blip and retrying it silently.
        return false
    }

    private func candidateResults(
        from candidates: [AudioMatchCandidate]
    ) -> [SongRecognitionResult] {
        var results: [SongRecognitionResult] = []
        var seenIDs = Set<Int>()

        for candidate in candidates {
            guard let song = candidate.song,
                  song.id > 0,
                  seenIDs.insert(song.id).inserted else { continue }
            results.append(
                SongRecognitionResult(
                    song: song,
                    startTimeMilliseconds: candidate.startTime
                )
            )
        }
        // The matcher ranks by acoustic confidence, which often puts a
        // cover / live / remix first. Rank the list so the original (and
        // most popular) version is on top instead: originals first, then
        // higher NetEase popularity, keeping the matcher's order on ties.
        return results.sorted { a, b in
            let aVersion = Self.isNonOriginalVersion(a.song.name)
            let bVersion = Self.isNonOriginalVersion(b.song.name)
            if aVersion != bVersion { return !aVersion }
            if a.song.popularity != b.song.popularity {
                return a.song.popularity > b.song.popularity
            }
            return false
        }
    }

    /// True when the title marks a non-original version: live, cover,
    /// remix, DJ, backing track, acoustic, demo, or a speed/pitch edit.
    private static func isNonOriginalVersion(_ name: String) -> Bool {
        let lower = name.lowercased()
        let markers = [
            "live", "现场", "翻唱", "cover", "remix",
            "dj", "伴奏", "instrumental", "karaoke",
            "acoustic", "unplugged", "不插电",
            "demo", "小样", "sped up", "slowed", "reverb",
        ]
        return markers.contains { lower.contains($0) }
    }

    /// Maps each matched NetEase song to the current platform's catalog,
    /// so the played track comes from the platform the user is on.
    /// Upstream instead enriches via songDetails; that call looks the NetEase
    /// IDs up in the current platform's catalog when another tab is
    /// active, so it is not used here — the matched song JSON already
    /// carries everything needed to display and play it.
    private func resolvedResults(
        from results: [SongRecognitionResult]
    ) async -> [SongRecognitionResult] {
        var resolved: [SongRecognitionResult] = []
        resolved.reserveCapacity(results.count)
        for result in results {
            let (track, provider) = await NeteaseAPI.resolveToCurrentPlatform(result.song)
            var resolvedResult = result
            resolvedResult.resolvedTrack = track
            resolvedResult.resolvedProvider = provider
            resolved.append(resolvedResult)
        }
        return resolved
    }

    /// Tells the user a song was recognized, even with Heartbeat in the
    /// background (e.g. listening in another app): a haptic, plus a banner
    /// with the song name when notifications are allowed.
    private func notifyRecognized(_ result: SongRecognitionResult) {
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        let content = UNMutableNotificationContent()
        content.title = result.resolvedTrack.name
        content.body = result.resolvedTrack.artistNames
        content.sound = .default
        let request = UNNotificationRequest(
            identifier: "song-recognition-\(result.id)",
            content: content,
            trigger: UNTimeIntervalNotificationTrigger(timeInterval: 0.1, repeats: false)
        )
        UNUserNotificationCenter.current().add(request)
    }

    private func mergeContinuousResults(
        _ newResults: [SongRecognitionResult]
    ) {
        for newResult in newResults.reversed() {
            if let index = results.firstIndex(
                where: { $0.id == newResult.id }
            ) {
                results[index] = newResult
            } else {
                results.insert(newResult, at: 0)
                // New song (not a re-resolve of one already listed):
                // the detailed pass re-merges the same id and lands in
                // the update branch above, so this fires once per song.
                notifyRecognized(newResult)
            }
        }

        if results.count > Self.maximumStoredResults {
            results.removeLast(
                results.count - Self.maximumStoredResults
            )
        }
    }
}
#endif
