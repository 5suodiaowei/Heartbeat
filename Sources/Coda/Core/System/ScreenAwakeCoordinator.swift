// SPDX-License-Identifier: GPL-3.0-only
// Adapted from Upstream 4934cc9 (GPL-3.0-only). See ThirdPartyNotices/MeloX.md.
// The upstream version is an `@Observable` environment object; this one is a
// shared singleton so it works on the iOS 16 deployment target. The
// mechanics are the same: each view registers a UUID request, and the
// idle timer is disabled while any request is active.

#if os(iOS)
import SwiftUI
import UIKit

/// Refcounted screen-awake requests: the idle timer stays disabled
/// while any visible view asks for it.
/// Requests are keyed by a stable per-call-site id (not a random UUID):
/// a modifier recreated by SwiftUI reuses the same id, so its old
/// request is removed instead of leaking and keeping the screen awake
/// forever after a setting change.
@MainActor
final class ScreenAwakeCoordinator {
    static let shared = ScreenAwakeCoordinator()

    private var activeRequests: Set<String> = []

    private init() {}

    func setKeepsScreenAwake(_ keepsScreenAwake: Bool, for requestID: String) {
        let requestChanged: Bool

        if keepsScreenAwake {
            requestChanged = activeRequests.insert(requestID).inserted
        } else {
            requestChanged = activeRequests.remove(requestID) != nil
        }

        guard requestChanged else { return }
        UIApplication.shared.isIdleTimerDisabled = !activeRequests.isEmpty
    }
}

extension View {
    func keepsScreenAwake(_ isEnabled: Bool, id: String) -> some View {
        modifier(KeepsScreenAwakeModifier(isEnabled: isEnabled, id: id))
    }
}

private struct KeepsScreenAwakeModifier: ViewModifier {
    @Environment(\.scenePhase) private var scenePhase

    let isEnabled: Bool
    let id: String

    @State private var isVisible = false

    func body(content: Content) -> some View {
        content
            .onAppear {
                isVisible = true
                updateRequest()
            }
            .onDisappear {
                isVisible = false
                ScreenAwakeCoordinator.shared.setKeepsScreenAwake(false, for: id)
            }
            .onChange(of: isEnabled) { _ in
                updateRequest()
            }
            .onChange(of: scenePhase) { _ in
                updateRequest()
            }
    }

    private func updateRequest() {
        ScreenAwakeCoordinator.shared.setKeepsScreenAwake(
            isEnabled && isVisible && scenePhase == .active,
            for: id
        )
    }
}
#endif
