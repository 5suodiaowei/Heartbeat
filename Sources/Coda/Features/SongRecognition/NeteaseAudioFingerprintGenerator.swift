// SPDX-License-Identifier: GPL-3.0-only
// Adapted from Upstream 4934cc9 (GPL-3.0-only). See ThirdPartyNotices/MeloX.md.
// The afp.js / afp.wasm.js runtime is copied verbatim from upstream (itself
// from NeteaseCloudMusicApi). The only change is resource lookup: the
// CodaCore SPM bundle is tried first (same pattern as
// QishuiPassportSession), then Bundle.main candidates.

import Foundation
@preconcurrency import WebKit

enum NeteaseAudioFingerprintError: LocalizedError {
    case resourcesMissing
    case runtimeFailed(String)
    case invalidResult
    case timedOut

    var errorDescription: String? {
        switch self {
        case .resourcesMissing:
            String(localized: "指纹资源缺失，无法识别")
        case .runtimeFailed(let message):
            String(localized: "指纹生成失败：\(message)")
        case .invalidResult:
            String(localized: "指纹无效")
        case .timedOut:
            String(localized: "指纹生成超时")
        }
    }
}

@MainActor
final class NeteaseAudioFingerprintGenerator:
    NSObject,
    WKNavigationDelegate {
    private var webView: WKWebView?
    private var preparationContinuation:
        CheckedContinuation<Void, Error>?
    private var isPrepared = false

    // In-flight generation state. All of it is MainActor-isolated and
    // every access runs on the MainActor — the work/timeout tasks are
    // created as `@MainActor` tasks and cancellation hops back via a
    // `@MainActor` task — so no lock is needed and no local `finished`
    // flag is shared between tasks (the old shape). Each generation
    // carries its own id, so a previous attempt's work or timeout
    // firing late can never resume a newer generation.
    private var generationID = 0
    private var generationContinuation:
        CheckedContinuation<String, Error>?
    private var generationWorkTask: Task<Void, Never>?
    private var generationFinished = false

    // Same bound as the NetEase client's network requests
    // (timeoutIntervalForRequest = 15). Generating a fingerprint
    // from a clip of at most 15s normally takes well under a second;
    // the timeout only fires when the WKWebView process is suspended,
    // e.g. while the app is backgrounded in another app.
    private static let generationTimeout = Duration.seconds(15)

    func generate(from samples: [Float]) async throws -> String {
        guard !samples.isEmpty else {
            throw NeteaseAudioFingerprintError.invalidResult
        }

        // Race the whole generation — one-off runtime preparation
        // plus the JS call — against the timeout. Both awaits can
        // hang forever when the WebKit process is suspended while
        // the app is backgrounded, and a TaskGroup would not help:
        // it waits for its children, and a child suspended in the
        // JS call never returns even when cancelled. The loser of
        // this race is discarded by generation id, so the timeout
        // actually unblocks the recognition loop.
        //
        // Cancelling the awaiting task is responsive too: it cancels
        // the work task and tears the preparation down instead of
        // waiting out the 15s timeout. Either way the preparation is
        // reset (`isPrepared = false`, webView discarded), so the next
        // recognition re-prepares cleanly instead of taking the
        // `isPrepared` shortcut into a nil webView and failing with
        // "指纹无效" on every retry until the app restarts.
        generationID &+= 1
        let currentGeneration = generationID
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                generationContinuation = continuation
                generationFinished = false
                generationWorkTask = Task { @MainActor [weak self] in
                    guard let self else { return }
                    do {
                        let fingerprint = try await generateUntimed(
                            from: samples
                        )
                        finishGeneration(
                            .success(fingerprint),
                            generation: currentGeneration
                        )
                    } catch {
                        finishGeneration(
                            .failure(error),
                            generation: currentGeneration
                        )
                    }
                }
                Task { @MainActor [weak self] in
                    try? await Task.sleep(for: Self.generationTimeout)
                    guard let self else { return }
                    guard currentGeneration == generationID,
                          !generationFinished else { return }
                    generationWorkTask?.cancel()
                    cancelPreparation()
                    finishGeneration(
                        .failure(NeteaseAudioFingerprintError.timedOut),
                        generation: currentGeneration
                    )
                }
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                self?.cancelGeneration(currentGeneration)
            }
        }
    }

    /// Resumes the awaiting `generate` exactly once. A stale
    /// generation (a previous attempt's work or timeout firing after
    /// a newer generation started) is ignored by id.
    private func finishGeneration(
        _ result: Result<String, Error>,
        generation: Int
    ) {
        guard generation == generationID,
              !generationFinished,
              let continuation = generationContinuation else {
            return
        }
        generationFinished = true
        generationContinuation = nil
        generationWorkTask = nil
        switch result {
        case .success(let fingerprint):
            continuation.resume(returning: fingerprint)
        case .failure(let error):
            continuation.resume(throwing: error)
        }
    }

    /// Tears an in-flight generation down: the work task is cancelled
    /// and the preparation is reset, so the next recognition starts
    /// from a clean preparation instead of failing with "指纹无效".
    /// No-op for a stale or already finished generation.
    private func cancelGeneration(_ generation: Int) {
        guard generation == generationID,
              !generationFinished else {
            return
        }
        generationWorkTask?.cancel()
        cancelPreparation()
        finishGeneration(
            .failure(CancellationError()),
            generation: generation
        )
    }

    private func generateUntimed(from samples: [Float]) async throws -> String {
        try await prepare()
        try Task.checkCancellation()
        guard let webView else {
            throw NeteaseAudioFingerprintError.invalidResult
        }

        let pcmData = samples.withUnsafeBufferPointer { buffer in
            guard let baseAddress = buffer.baseAddress else {
                return Data()
            }
            return Data(
                bytes: baseAddress,
                count: buffer.count * MemoryLayout<Float>.size
            )
        }

        let script = """
        const bytes = Uint8Array.from(
            atob(pcm),
            character => character.charCodeAt(0)
        );
        const sampleCount = Math.floor(bytes.byteLength / 4);
        const floatSamples = new Float32Array(
            bytes.buffer,
            bytes.byteOffset,
            sampleCount
        );
        return await GenerateFP(floatSamples);
        """

        let result: Any?
        do {
            result = try await webView.callAsyncJavaScript(
                script,
                arguments: ["pcm": pcmData.base64EncodedString()],
                in: nil,
                contentWorld: .page
            )
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw NeteaseAudioFingerprintError.runtimeFailed(
                error.localizedDescription
            )
        }

        try Task.checkCancellation()
        guard let fingerprint = result as? String,
              let decoded = Data(base64Encoded: fingerprint),
              !decoded.isEmpty else {
            throw NeteaseAudioFingerprintError.invalidResult
        }
        return fingerprint
    }

    private func prepare() async throws {
        if isPrepared {
            return
        }
        guard preparationContinuation == nil else {
            throw NeteaseAudioFingerprintError.runtimeFailed(
                String(localized: "指纹引擎正在初始化")
            )
        }

        guard let wasmSource = bundledText(
            named: "afp.wasm",
            extension: "js"
        ),
        let fingerprintSource = bundledText(
            named: "afp",
            extension: "js"
        ) else {
            throw NeteaseAudioFingerprintError.resourcesMissing
        }

        let prelude = """
        globalThis.require = function(path) {
            if (path.includes('logger')) {
                return {
                    info: function() {},
                    warn: function() {},
                    error: function() {}
                };
            }
            if (path.includes('afp.wasm')) {
                return { WASM_BINARY: WASM_BINARY };
            }
            throw new Error('Unsupported local module: ' + path);
        };
        """

        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.defaultWebpagePreferences
            .allowsContentJavaScript = true
        configuration.userContentController.addUserScript(
            WKUserScript(
                source: [prelude, wasmSource, fingerprintSource]
                    .joined(separator: "\n"),
                injectionTime: .atDocumentStart,
                forMainFrameOnly: true
            )
        )

        let runtimeWebView = WKWebView(
            frame: .zero,
            configuration: configuration
        )
        runtimeWebView.navigationDelegate = self
        webView = runtimeWebView

        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                preparationContinuation = continuation
                runtimeWebView.loadHTMLString(
                    "<!doctype html><html><body></body></html>",
                    baseURL: nil
                )
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                self?.cancelPreparation()
            }
        }
    }

    private func bundledText(
        named name: String,
        extension fileExtension: String
    ) -> String? {
        // CodaCore is an SPM package: its resources live in
        // Coda_CodaCore.bundle (same lookup as QishuiPassportSession).
        let moduleBundle = Bundle.main.url(
            forResource: "Coda_CodaCore",
            withExtension: "bundle"
        ).flatMap(Bundle.init(url:)) ?? .module
        let candidateURLs = [
            moduleBundle.url(
                forResource: name,
                withExtension: fileExtension,
                subdirectory: "AudioFingerprint"
            ),
            Bundle.main.url(
                forResource: name,
                withExtension: fileExtension,
                subdirectory: "AudioFingerprint"
            ),
            Bundle.main.url(
                forResource: name,
                withExtension: fileExtension,
                subdirectory: "Resources/AudioFingerprint"
            ),
            Bundle.main.url(
                forResource: name,
                withExtension: fileExtension
            ),
        ]
        guard let url = candidateURLs.compactMap({ $0 }).first else {
            return nil
        }
        return try? String(
            contentsOf: url,
            encoding: .utf8
        )
    }

    private func cancelPreparation() {
        // The preparation is gone with the webView, so the prepared
        // flag goes with it: otherwise the next generate() takes the
        // `isPrepared` shortcut, finds a nil webView and fails with
        // "指纹无效" on every retry until the app restarts. This is
        // what the timeout and cancel paths both go through.
        isPrepared = false
        webView?.stopLoading()
        webView = nil
        finishPreparation(.failure(CancellationError()))
    }

    private func finishPreparation(
        _ result: Result<Void, Error>
    ) {
        guard let continuation = preparationContinuation else {
            return
        }
        preparationContinuation = nil

        switch result {
        case .success:
            isPrepared = true
            continuation.resume()
        case .failure(let error):
            isPrepared = false
            webView = nil
            continuation.resume(throwing: error)
        }
    }

    func webView(
        _ webView: WKWebView,
        didFinish navigation: WKNavigation!
    ) {
        finishPreparation(.success(()))
    }

    func webView(
        _ webView: WKWebView,
        didFail navigation: WKNavigation!,
        withError error: Error
    ) {
        finishPreparation(
            .failure(
                NeteaseAudioFingerprintError.runtimeFailed(
                    error.localizedDescription
                )
            )
        )
    }

    func webView(
        _ webView: WKWebView,
        didFailProvisionalNavigation navigation: WKNavigation!,
        withError error: Error
    ) {
        finishPreparation(
            .failure(
                NeteaseAudioFingerprintError.runtimeFailed(
                    error.localizedDescription
                )
            )
        )
    }
}
