@testable import Aere_Browser
import AppKit
import XCTest

/// (docs/features/zoom.md) ⌘+, ⌘− and ⌘0 in an agent chat. Bug class: in a chat they zoomed the page behind it, or beeped.
extension AgentPaneE2ETests {
    private func zoomKey(_ characters: String, in window: NSWindow) {
        XCTAssertTrue(driver.sendKeyEquivalent(characters: characters, modifierFlags: .command, in: window), "⌘\(characters) is taken")
        window.layoutIfNeeded()
    }

    func testAChatIsZoomedWhereTheKeyboardIsAndInATab() async throws {
        defer { AereSettings.shared.defaults.removeObject(forKey: AgentChatZoom.key) }
        AereSettings.shared.defaults.removeObject(forKey: AgentChatZoom.key)
        let rig = paneRig()
        let (controller, window) = try paneWindow()
        let page = try await openTabAndWait(fixtureURL("/pane/page"))
        _ = try await paneOpenChat(rig, in: controller, window: window)
        try await paneSend("A question that is long enough to go over more than one line of this narrow pane", controller: controller, window: window)
        let hasAnswered = await paneWaitTurn(controller)
        XCTAssertTrue(hasAnswered)
        let pane = try paneView(controller), beeps = AereSound.silencedBeeps
        let row = try XCTUnwrap(pane.transcript.rows.first { $0 is AgentPaneUserRow })
        window.layoutIfNeeded()
        let usual = row.frame.height, box = try XCTUnwrap(pane.composer.font?.pointSize)

        // Beside a page, with the keyboard in the message box: the chat, not the page.
        window.makeFirstResponder(pane.composer)
        zoomKey("=", in: window)
        zoomKey("=", in: window)
        zoomKey("=", in: window)
        XCTAssertEqual(AgentChatZoom.value, 1.5, accuracy: 0.001)
        XCTAssertEqual(pane.transcript.style.scale, 1.5, accuracy: 0.001)
        XCTAssertGreaterThan(row.frame.height, usual * 1.2)
        XCTAssertEqual(try XCTUnwrap(pane.composer.font?.pointSize), box * 1.5, accuracy: 0.01)
        XCTAssertEqual(page.pageZoom, 1, accuracy: 0.001)
        let said = controller.rootView.zoomIndicator
        XCTAssertEqual(said.accessibilityValue() as? String, "150 %")
        let place = pane.convert(pane.bounds, to: controller.rootView)
        XCTAssertEqual(said.frame.midX, place.midX, accuracy: 4, "said over the chat")
        XCTAssertGreaterThanOrEqual(said.frame.minY, controller.rootView.convert(pane.nameView.bounds, from: pane.nameView).maxY, "under its name")
        await paneSnapshot(window, "agent-pane-zoomed")

        // With the keyboard in the page: the page.
        XCTAssertTrue(window.makeFirstResponder(try webView(of: page)))
        zoomKey("-", in: window)
        XCTAssertEqual(page.pageZoom, 0.9, accuracy: 0.001)
        XCTAssertEqual(AgentChatZoom.value, 1.5, accuracy: 0.001)
        XCTAssertNotEqual(said.frame.midX, place.midX, accuracy: 20, "said over the page")

        // As a tab the chat is all there is: wherever the keyboard is.
        paneClick(try paneFind("aere.agentPane.placement", in: window), in: window)
        _ = await waitUntil(timeout: 3) { controller.isShowingAgentChat }
        XCTAssertTrue(controller.canZoom)
        window.makeFirstResponder(nil)
        zoomKey("-", in: window)
        XCTAssertEqual(AgentChatZoom.value, 1.25, accuracy: 0.001)
        XCTAssertEqual(page.pageZoom, 0.9, accuracy: 0.001)
        await paneSnapshot(window, "agent-pane-zoomed-tab")
        zoomKey("0", in: window)
        XCTAssertEqual(try paneView(controller).transcript.style.scale, 1, accuracy: 0.001)
        XCTAssertEqual(AereSound.silencedBeeps, beeps)
    }
}
