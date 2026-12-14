import SwiftUI

struct PlaybackLifecycle: ViewModifier {
    /// 开屏显示期间传 false：SyncService 的启动（订阅注册、
    /// 同步连接）等进主页再跑，不和开屏漂移抢主线程。
    var enabled = true
    @Environment(\.scenePhase) private var scenePhase

    func body(content: Content) -> some View {
        content
            .task(id: enabled) {
                guard enabled else { return }
                await SyncService.shared.start()
            }
            #if os(macOS)
            .onChange(of: scenePhase) { _, phase in
                if phase == .active { PlayerService.shared.refreshPlaybackPresentation() }
                PlayerService.shared.checkpointPlayback()
                Task { await SyncService.shared.setForeground(phase == .active) }
            }
            #else
            .onChange(of: scenePhase) { phase in
                if phase == .active { PlayerService.shared.refreshPlaybackPresentation() }
                PlayerService.shared.checkpointPlayback()
                Task { await SyncService.shared.setForeground(phase == .active) }
            }
            #endif
    }
}
