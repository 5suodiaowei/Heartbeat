#if os(macOS)
import AppKit
import SwiftUI
import Testing
@testable import CodaCore

@Suite("Shared content layout")
@MainActor
struct ContentLayoutTests {
    @Test func errorMessageWrapsWithinANarrowContentColumn() {
        let host = NSHostingView(rootView:
            ErrorStateView(message: String(repeating: "暂时无法连接音乐服务，请稍后重试。", count: 5), retry: {})
                .frame(width: 320))
        let size = host.fittingSize
        #expect(size.width == 320)
        #expect(size.height.isFinite)
        #expect(size.height > 160)
    }
}
#endif
