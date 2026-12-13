@testable import Aere_Browser
import AppKit
import Foundation
import XCTest

/// (Play-test sweep 2026-12-13) A capture of the window (sidebar included) added to a Sketchbook has no page behind
/// it: its card shows no "about:blank" address and clicking it opens no blank tab.
extension EaselsE2ETests {
    func testAPagelessCaptureClipOpensNoBlankTab() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        let workspace = try workspace
        let id = try XCTUnwrap(browser.newEasel())
        var document = workspace.easelDocument(id)
        document.clips.append(.init(x: 40, y: 40, url: "about:blank", title: "Capture · Window", width: 320, height: 220))
        workspace.updateEasel(id, document: document)
        browser.selectTab(id: id)
        let card = try XCTUnwrap(driver.findView(identifier: "aere.easelClipCard.0", in: window) as? EaselClipCardView)
        XCTAssertNil(card.toolTip, "No about:blank tooltip on a capture with no page")
        let labels = card.subviews.compactMap { ($0 as? NSTextField)?.stringValue }
        XCTAssertFalse(labels.contains { $0.contains("about:blank") }, "No about:blank address line: \(labels)")

        let tabsBefore = workspace.todayItems(in: browser.currentSpace).count
        driver.clickInWindow(at: card.convert(NSPoint(x: card.bounds.midX, y: card.bounds.midY), to: nil), in: window)
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertEqual(workspace.todayItems(in: browser.currentSpace).count, tabsBefore, "No blank tab opened")
        XCTAssertEqual(browser.selectedTabID, id, "The Sketchbook stays in front")
    }
}
