@testable import Aere_Browser
import AppKit
import Foundation
import XCTest

/// (Consolidation of the AI tests) Helpers shared by the merged AI feature classes.
extension AereE2ETestCase {
    /// `commandBarRows(for:window:)` for text that must produce NO rows (blank text). The Harness helper waits the
    /// full 5 s for a first row to appear, which for an expected-empty answer is only the wait running out; here the
    /// wait is 0.5 s (the Command Bar fills its rows synchronously on typing; only the history lookup is async, and
    /// it is not run for blank text), then the same 150 ms settle as the original.
    func commandBarRowsExpectingNone(for text: String, window: NSWindow) async throws -> [(kind: String, title: String, id: String)] {
        XCTAssertTrue(driver.sendKeyEquivalent(characters: "t", modifierFlags: .command, in: window))
        _ = await waitUntil { self.commandBarPanel() != nil }
        let panel = try XCTUnwrap(commandBarPanel())
        try typeInCommandBar(text)
        _ = await waitUntil(timeout: 0.5) { !self.readRows(panel).isEmpty }
        try? await Task.sleep(for: .milliseconds(150))
        return readRows(panel)
    }
}
