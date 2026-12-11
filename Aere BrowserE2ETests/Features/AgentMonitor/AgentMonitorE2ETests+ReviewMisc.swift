@testable import Aere_Browser
import AppKit
import Foundation
import WebKit
import XCTest

/// (Review round 2026-12-11) Watch mode accepts the monitor's lens only while it shows the tab live and unfolded
/// (#1686); the attention caret stops blinking once its panel is ordered out (#1690).
extension AgentMonitorE2ETests {
    /// The agent's tab in the agent window behind: not in front. The monitor lends its live web view to the lens: in
    /// front (a person sees it), and an act on a watch-mode site passes. Folded: given back, not in front, refused.
    func testReviewWatchModeAcceptsTheLiveLensOnly() async throws {
        attentionRig()
        AgentMonitorController.enabledUnderTests = true
        AgentWatchMode.isOnScreen = { $0.isVisible }
        AgentHardBlocks.testWatchHosts = ["127.0.0.1"]
        addTeardownBlock { @MainActor in
            AgentMonitorController.enabledUnderTests = false
            AgentWatchMode.resetForTests()
            AgentHardBlocks.testWatchHosts = []
        }
        let session = try await openAttentionSession("Claude Code")
        let tab = try await attentionTab(session)
        let panel = try await monitorViewPanel()
        let lent = await waitUntil(timeout: 5) {
            guard let web = tab.webView else { return false }
            return self.monitor.lentWebView === web && web.superview === self.monitor.lensView && web.window === panel
        }
        XCTAssertTrue(lent, "the lens shows the agent's live page")
        XCTAssertTrue(AgentWatchMode.isInFront(tab), "the live, unfolded lens on screen counts as in front")
        let safety = try XCTUnwrap(AgentSafety.shared)
        var key = AgentStep(tool: .key)
        key.key = "Enter"
        _ = try await safety.authorize(key, on: tab, session: session)
        XCTAssertEqual(tab.state.agentControl?.watchMode, true)

        // The panel not on screen: not in front.
        AgentWatchMode.isOnScreen = { $0.isVisible && !($0 is AgentMonitorPanel) }
        XCTAssertFalse(AgentWatchMode.isInFront(tab))
        AgentWatchMode.isOnScreen = { $0.isVisible }

        // Folded: the web view goes back to the agent window behind.
        monitor.setFolded(true)
        _ = await waitUntil(timeout: 3) { self.monitor.lentWebView == nil || tab.webView?.window !== panel }
        XCTAssertFalse(AgentWatchMode.isInFront(tab), "a folded monitor shows no page")
        do {
            _ = try await safety.authorize(key, on: tab, session: session)
            XCTFail("watch mode must refuse while nobody sees the tab")
        } catch let error as AgentError {
            XCTAssertEqual(error.code, .blocked)
            XCTAssertTrue(error.description.localizedCaseInsensitiveContains("watch mode"), "\(error)")
        }
        monitor.setFolded(false)
    }

    /// The caret blinks with a tolerance; once the window it is in was shown and is ordered out, the blink stops; back
    /// on screen it blinks again.
    func testReviewCaretStopsBlinkingWhenOrderedOut() throws {
        AgentAttentionMarksView.animatesUnderTests = true
        addTeardownBlock { @MainActor in AgentAttentionMarksView.animatesUnderTests = false }
        let (marks, window) = hostMarks()
        let need = AgentNeedsYou(kind: .handoff, note: "Needs you: log in")
        marks.apply(marksEntry(.needsYou(need)), folded: false, cardRect: cardRect, reduceMotion: false)
        XCTAssertTrue(marks.isBlinking)
        XCTAssertEqual(marks.blinkTolerance ?? 0, 0.1, accuracy: 0.001, "wakeups may coalesce")
        window.orderOut(nil)
        marks.apply(marksEntry(.needsYou(need)), folded: false, cardRect: cardRect, reduceMotion: false)
        XCTAssertFalse(marks.isBlinking, "an ordered-out window is off screen once it was shown")
        window.orderBack(nil)
        marks.apply(marksEntry(.needsYou(need)), folded: false, cardRect: cardRect, reduceMotion: false)
        XCTAssertTrue(marks.isBlinking, "back on screen: blinking again")
    }
}
