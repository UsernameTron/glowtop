import Foundation
import Testing
@testable import GlowTopCore

extension GlowTopTests {
    /// 4.2's timeboxed investigation took outcome B (see `LoginItemsReader.swift`'s own record):
    /// `.unavailable` on every call, never a partial list.
    final class LoginItemsReaderTests {
        @Test
        func testReadIsAlwaysUnavailable() throws {
            guard case .unavailable(let reason) = LoginItemsReader.read() else {
                Issue.record(Comment(rawValue: "expected .unavailable")); return
            }
            #expect(reason == "unsupported on this Mac")
        }
    }
}
