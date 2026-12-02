// SPDX-License-Identifier: GPL-3.0-only
// Copied from upstream 4934cc9 (GPL-3.0-only), with only the capture queue
// label renamed to Heartbeat's bundle id. See ThirdPartyNotices/MeloX.md.

#if os(iOS)
#if canImport(ScreenCaptureKit)
// Weak-linked: ScreenCaptureKit does not exist below iOS 27, and the
// deployment target is iOS 16, so a plain import would strong-link it
// and the app would fail to launch on older systems. System-audio
// capture itself is gated behind the runtime iOS 27 check in
// SongRecognitionAudioSource.isSystemAudioSupported, so none of these
// symbols is ever touched where the framework is absent.
@_weakLinked @preconcurrency import ScreenCaptureKit
import CoreMedia
import Foundation

// iOS 27 only, and iOS only: the whole framework is new on iOS 27,
// but macOS has had ScreenCaptureKit since 12.3, so the canImport
// guard alone would also compile this class into the macOS target —
// where it has no caller (the recorder's makeAudioCapture is inside
// its own #if os(iOS) block) and the SCContentSharingPicker flow is
// iOS-shaped. The annotation is what lets this file compile under
// the iOS 27 SDK with the iOS 16 deployment target; without it the
// iOS-27-only protocols and APIs below are errors.
@available(iOS 27, *)
@MainActor
final class SongRecognitionSystemAudioCapture: NSObject, SongRecognitionAudioCapture,
    SCStreamOutput, SCStreamDelegate, SCContentSharingPickerObserver {
    nonisolated private let buffer: SongRecognitionCapturedAudioBuffer
    private let queue = DispatchQueue(label: "com.5suodiaowei.heartbeat.recognition.capture")
    private var stream: SCStream?
    private var selection: CheckedContinuation<SCContentFilter, Error>?
    private(set) var failure: (any Error)?

    init(buffer: SongRecognitionCapturedAudioBuffer) {
        self.buffer = buffer
    }

    func start() async throws {
        // No `isAvailable` pre-check here: that property only exists in
        // the macOS 27 / iOS 27 SDK, and `#available` does not help — it
        // is a runtime check, the compiler still has to resolve the
        // symbol against the SDK being built with (26.5 here). The picker
        // is simply presented; if capture is unavailable the failure
        // surfaces through `contentSharingPickerStartDidFailWithError`
        // and `start()` throws it.
        do {
            let filter = try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { continuation in
                    selection = continuation
                    let picker = SCContentSharingPicker.shared
                    picker.defaultConfiguration = SCContentSharingPickerConfiguration()
                    picker.add(self)
                    picker.isActive = true
                    // System audio is the only non-microphone source
                    // (app audio was deleted), so the full picker is
                    // always presented here.
                    picker.present()
                }
            } onCancel: {
                Task { @MainActor [weak self] in self?.stop() }
            }
            try Task.checkCancellation()

            let configuration = SCStreamConfiguration()
            configuration.capturesAudio = true
            configuration.excludesCurrentProcessAudio = false
            configuration.sampleRate = Int(SongRecognitionCapturedAudioBuffer.sampleRate)
            configuration.channelCount = 1
            configuration.width = 2
            configuration.height = 2
            let stream = SCStream(filter: filter, configuration: configuration, delegate: self)
            self.stream = stream
            try stream.addStreamOutput(self, type: .audio, sampleHandlerQueue: queue)
            do {
                try await stream.startCapture()
                try Task.checkCancellation()
            } catch {
                try? await stream.stopCapture()
                throw error
            }
        } catch {
            stop()
            throw error
        }
    }

    func stop() {
        let pendingSelection = selection
        selection = nil
        pendingSelection?.resume(throwing: CancellationError())
        let picker = SCContentSharingPicker.shared
        picker.remove(self)
        picker.isActive = false
        guard let stream else { return }
        self.stream = nil
        try? stream.removeStreamOutput(self, type: .audio)
        stream.stopCapture { _ in }
    }

    nonisolated func contentSharingPicker(
        _ picker: SCContentSharingPicker, didUpdateWith filter: SCContentFilter, for stream: SCStream?
    ) {
        Task { @MainActor [weak self] in
            guard let self, let selection else { return }
            self.selection = nil
            selection.resume(returning: filter)
        }
    }

    nonisolated func contentSharingPicker(_ picker: SCContentSharingPicker, didCancelFor stream: SCStream?) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            if selection == nil { failure = CancellationError() }
            stop()
        }
    }

    nonisolated func contentSharingPickerStartDidFailWithError(_ error: any Error) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            let pendingSelection = selection
            selection = nil
            pendingSelection?.resume(throwing: error)
            stop()
        }
    }

    nonisolated func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .audio else { return }
        do {
            if try buffer.append(sample) {
                Task { @MainActor [weak self] in
                    guard let self, self.stream === stream else { return }
                    stop()
                }
            }
        } catch {
            report(error, from: stream)
        }
    }

    nonisolated func stream(_ stream: SCStream, didStopWithError error: any Error) {
        report(error, from: stream)
    }

    nonisolated private func report(_ error: any Error, from stream: SCStream) {
        Task { @MainActor [weak self] in
            guard let self, self.stream === stream else { return }
            failure = error
            stop()
        }
    }
}
#else
// ScreenCaptureKit is not in this SDK for iOS (it arrived with the
// iOS 27 SDK — Xcode 27), so the whole system-audio path compiles
// out and the source never appears, even on iOS 27. This warning
// makes that silent loss visible: build the iOS app with Xcode 27
// to get it back. The runtime gate stays in
// SongRecognitionAudioSource.isSystemAudioSupported.
#warning("ScreenCaptureKit is not in this SDK — system-audio recognition is compiled out; build the iOS app with Xcode 27 (iOS 27 SDK)")
#endif
#endif
