@testable import Aere_Browser
import AppKit
import CoreGraphics
import Foundation
import XCTest

/// (2026-12-22, "scrolling works but it's super inconsistent… misinterprets my movement as going sideways and switching
/// Spaces") The docked Agent pane counted as the window's outer edge, where a Space swipe may start and vertical drift
/// never rejects one: a trackpad scroll over a chat was held back until it drifted 3 pt sideways (then it switched
/// Space) or ended (then only its momentum scrolled). The pane's gestures are now its own: they scroll the chat.
@MainActor
extension AgentPaneE2ETests {
    private enum PaneCGPhase: Int64 { case none = 0, began = 1, changed = 2, ended = 4, mayBegin = 128 }

    /// One real phased trackpad event at `point` (window coordinates). `dy` < 0 scrolls down the chat, `dx` < 0 = fingers left.
    private func paneTrackpad(_ window: NSWindow, at point: NSPoint, dx: Double = 0, dy: Double = 0, _ phase: PaneCGPhase,
                              momentum: Int64 = 0, time: inout Double, base: UInt64) {
        time += 1.0 / 120
        guard let cg = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: Int32(dy.rounded()),
                               wheel2: Int32(dx.rounded()), wheel3: 0) else { return XCTFail("event") }
        let screen = window.convertPoint(toScreen: point)
        cg.location = CGPoint(x: screen.x, y: (NSScreen.screens.first?.frame.height ?? 0) - screen.y)
        cg.timestamp = base + UInt64(time * 1_000_000_000)
        cg.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
        cg.setIntegerValueField(.scrollWheelEventPointDeltaAxis1, value: Int64(dy.rounded()))
        cg.setIntegerValueField(.scrollWheelEventPointDeltaAxis2, value: Int64(dx.rounded()))
        cg.setIntegerValueField(.scrollWheelEventScrollPhase, value: phase.rawValue)
        cg.setIntegerValueField(.scrollWheelEventMomentumPhase, value: momentum)
        cg.setIntegerValueField(.mouseEventWindowUnderMousePointer, value: Int64(window.windowNumber))
        cg.setIntegerValueField(.mouseEventWindowUnderMousePointerThatCanHandleThisEvent, value: Int64(window.windowNumber))
        if let inverted = CGEventField(rawValue: 137) { cg.setIntegerValueField(inverted, value: 1) }
        guard let event = NSEvent(cgEvent: cg) else { return XCTFail("NSEvent") }
        window.sendEvent(event)
    }

    /// A whole two-finger gesture at `point`: fingers down, `steps` moves of (`dx`, `dy`), lift, and a momentum tail.
    private func paneSwipe(_ window: NSWindow, at point: NSPoint, dx: Double, dy: Double, steps: Int = 14) {
        let base = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
        var time = 0.0
        paneTrackpad(window, at: point, .mayBegin, time: &time, base: base)
        paneTrackpad(window, at: point, dx: dx, dy: dy, .began, time: &time, base: base)
        for _ in 0..<steps { paneTrackpad(window, at: point, dx: dx, dy: dy, .changed, time: &time, base: base) }
        paneTrackpad(window, at: point, .ended, time: &time, base: base)
        paneTrackpad(window, at: point, dx: dx, dy: dy, .none, momentum: 1, time: &time, base: base)
        paneTrackpad(window, at: point, dx: dx / 2, dy: dy / 2, .none, momentum: 2, time: &time, base: base)
        paneTrackpad(window, at: point, .none, momentum: 3, time: &time, base: base)
    }

    func testASlantedTrackpadScrollOverTheChatScrollsItAndNeverSwitchesSpace() async throws {
        let rig = paneRig()
        let (controller, window) = try paneWindow()
        _ = try await paneOpenChat(rig, in: controller, window: window)
        // A second Space, so a swipe would have somewhere to go.
        let home = controller.currentSpaceID
        _ = try controller.workspace.createSpace(name: controller.workspace.uniqueSpaceName("Other"), theme: .blue)
        controller.reloadSidebar()
        // A long answer with a table (the report's chat), long enough to scroll.
        for _ in 0..<3 {
            try await paneSend("[markdown]", controller: controller, window: window)
            _ = await paneWaitTurn(controller)
        }
        window.layoutIfNeeded()
        let pane = try paneView(controller)
        let transcript = pane.transcript
        let document = try XCTUnwrap(transcript.documentView)
        _ = await waitUntil(timeout: 3) { document.frame.height > transcript.contentView.bounds.height + 200 }
        XCTAssertGreaterThan(document.frame.height, transcript.contentView.bounds.height + 200, "the chat overflows")

        let root = controller.rootView
        let middle = transcript.convert(NSPoint(x: transcript.bounds.midX, y: transcript.bounds.midY), to: nil)
        XCTAssertEqual(controller.swipeStartRegion(at: root.convert(middle, from: nil)), .agentPane,
                       "the pane is its own region, not the outer edge")
        XCTAssertFalse(BrowserWindowController.SwipeStartRegion.agentPane.startsSwipe)

        // From the top, fingers up and a little sideways (about 27° off vertical, which the outer edge took as a swipe).
        transcript.contentView.scroll(to: .zero)
        transcript.reflectScrolledClipView(transcript.contentView)
        let claimed = controller.spaceSwipe.claimedEvents
        paneSwipe(window, at: middle, dx: -3, dy: -6)
        XCTAssertEqual(controller.currentSpaceID, home, "the Space stays")
        XCTAssertFalse(controller.spaceSwipe.isTracking, "no swipe")
        XCTAssertEqual(controller.spaceSwipe.claimedEvents, claimed, "the swipe took none of the scroll")
        let moved = await waitUntil(timeout: 2) { transcript.contentView.bounds.minY > 20 }
        XCTAssertTrue(moved, "the chat scrolled with the fingers: \(transcript.contentView.bounds.minY)")

        // Over the chat's table too.
        let row = pane.transcript.rows.last { $0 is AgentPaneAgentRow } as? AgentPaneAgentRow
        if let table = row?.markdown.blockViews.first(where: { $0 is AgentPaneTableBlockView }) {
            transcript.contentView.scroll(to: NSPoint(x: 0, y: max(0, table.convert(table.bounds, to: document).minY - 40)))
            transcript.reflectScrolledClipView(transcript.contentView)
            window.layoutIfNeeded()
            let before = transcript.contentView.bounds.minY
            let over = table.convert(NSPoint(x: table.bounds.midX, y: table.bounds.midY), to: nil)
            paneSwipe(window, at: over, dx: -2, dy: 6)
            XCTAssertEqual(controller.currentSpaceID, home)
            let back = await waitUntil(timeout: 2) { transcript.contentView.bounds.minY < before - 10 }
            XCTAssertTrue(back, "a scroll over the table moves the chat: \(before) → \(transcript.contentView.bounds.minY)")
        }

        // A plainly sideways swipe over the pane doesn't switch Space either (the sidebar and the window's edges do).
        paneSwipe(window, at: middle, dx: -8, dy: 0)
        XCTAssertEqual(controller.currentSpaceID, home, "the pane's gestures are its own")
        XCTAssertFalse(controller.spaceSwipe.isTracking)
    }
}
