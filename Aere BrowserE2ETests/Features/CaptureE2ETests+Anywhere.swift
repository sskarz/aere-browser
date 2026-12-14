@testable import Aere_Browser
import AppKit
import Foundation
import WebKit
import XCTest

/// (2026-12-14) ⇧⌘2 works everywhere in the window: with no page in front (the agent chat as a tab, a Sketchbook, a
/// note, the start page) the picker covers the window and everything under it is a part of the window.
@MainActor
extension CaptureE2ETests {
    func partTheAgentChatTabIsCapturedAsTheWindow() async throws {
        let window = start()
        let browser = try browser
        let (tab, _) = try await openCapturePage("/capture/blocks?t=Under+The+Chat")
        browser.showAgentChatTab()
        let shown = await waitUntil(timeout: 3) { browser.isShowingAgentChat }
        XCTAssertTrue(shown, "The agent chat is in front")
        window.layoutIfNeeded()
        XCTAssertTrue(browser.hasNoPageSelected)

        // ⇧⌘2 from the chat (its composer has the keyboard): the picker comes up over the window, not the page under it.
        let ignored = browser.ignoredPageRequests
        XCTAssertTrue(pressCaptureShortcut(in: window))
        let up = await waitForPicker(in: browser)
        XCTAssertTrue(up, "⇧⌘2 opens the picker over the agent chat")
        XCTAssertEqual(browser.ignoredPageRequests, ignored, "Not ignored")
        let overlay = try XCTUnwrap(browser.capture.overlay)
        XCTAssertTrue(overlay.pageless)
        XCTAssertNil(browser.capture.tab, "The page hidden under the chat isn't the target")

        // Over the chat: parts of the window only (never the hidden page), and ↑ reaches the whole window.
        let root = browser.rootView
        let content = root.container.convert(root.container.bounds, to: root)
        overlay.hover(at: overlay.convert(NSPoint(x: content.midX, y: content.midY), from: root))
        let part = try XCTUnwrap(overlay.snapped, "Something of the chat is outlined")
        XCTAssertTrue(part.isWindow)
        XCTAssertNotEqual(part.label, "page", "Not the page under the chat")
        while overlay.changeLevel(by: 1) {}
        XCTAssertEqual(overlay.snapped?.label, "window")
        window.layoutIfNeeded()
        saveSnapshot(window: window, "capture-anywhere-agent-chat")
        _ = overlay.changeLevel(by: -100)

        // A drag over the chat captures it as it is on screen.
        var finished = browser.capture.finishedCount
        let from = root.convert(NSPoint(x: content.midX - 100, y: content.midY - 50), to: nil)
        let to = root.convert(NSPoint(x: content.midX + 100, y: content.midY + 50), to: nil)
        driver.dragPath(from: from, to: to, steps: 6, in: window)
        let outcome = await waitForCaptureOutcome(after: finished, in: browser)
        guard case .captured(let width, let height, .region)? = outcome else { return XCTFail("Outcome \(String(describing: outcome))") }
        XCTAssertEqual(Double(width), 200 * window.backingScaleFactor, accuracy: 3)
        XCTAssertEqual(Double(height), 100 * window.backingScaleFactor, accuracy: 3)
        XCTAssertEqual(browser.capture.picture?.title, "Aere window")
        XCTAssertNil(browser.capture.picture?.sourceURL)
        XCTAssertTrue(browser.isShowingAgentChat, "The chat stays in front")
        browser.dismissCaptureCard()

        // Straight to the clipboard works from the chat too.
        finished = browser.capture.finishedCount
        browser.run(.captureToClipboard)
        let clipUp = await waitForPicker(in: browser)
        XCTAssertTrue(clipUp)
        driver.dragPath(from: from, to: to, steps: 6, in: window)
        // Straight to the clipboard: made, then copied (the copy is the last outcome).
        _ = await waitUntil(timeout: 20) { browser.capture.lastOutcome == .copied }
        XCTAssertEqual(browser.capture.lastOutcome, .copied, "Clipboard: \(String(describing: browser.capture.lastOutcome))")
        XCTAssertGreaterThan(browser.capture.finishedCount, finished)
        XCTAssertFalse(browser.capture.isRunning)

        // Leaving the chat while picking: the page comes back and the picker over the window goes.
        pressCaptureShortcut(in: window)
        let again = await waitForPicker(in: browser)
        XCTAssertTrue(again)
        browser.leaveAgentChatTab()
        let gone = await waitUntil(timeout: 3) { browser.capture.overlay == nil }
        XCTAssertTrue(gone, "The picker goes when the page comes to the front")
        XCTAssertFalse(browser.capture.isRunning)
        XCTAssertTrue(browser.selectedTab === tab)

        // Back on the page, ⇧⌘2 is over the page as before.
        pressCaptureShortcut(in: window)
        let pageUp = await waitForPicker(in: browser)
        XCTAssertTrue(pageUp)
        XCTAssertEqual(browser.capture.overlay?.pageless, false, "Over the page")
        XCTAssertTrue(browser.cancelCapture())
    }
}
