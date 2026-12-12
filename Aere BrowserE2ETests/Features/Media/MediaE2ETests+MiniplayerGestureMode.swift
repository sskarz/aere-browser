@testable import Aere_Browser
import AppKit
import Foundation
import WebKit
import XCTest

/// (2026-12-09, docs/features/miniplayer-extensions-pill-2026-12-09.md) Arc's gesture mode: while the pointer is hidden
/// over the panel, two-finger moves keep driving the panel wherever it goes (the hidden pointer is carried
/// with it), a normal mouse move ends the mode; (2026-12-12) a pinch over the panel does nothing; Minimize keeps the
/// video playing, × pauses it; the three top buttons are a natural size and never overlap.
///
/// The pointer is pretend (`MiniplayerPointer.locationProvider`) and the warp only moves that pretend pointer
/// (`warpHandler`): the real pointer is never moved or hidden under the test host.
extension MediaE2ETests {
    func testMiniplayerGestureModeMinimizeAndButtons() async throws {
        try await scenario("Gesture mode: the hidden pointer travels with the panel, a mouse move ends it") {
            let env = try await self.firstContactStart()
            defer { self.firstContactFinish(); MiniplayerPointer.resetForTests() }
            let panel = env.auto.miniplayer.panel
            let start = try self.placePageUnderPanel(env)
            var pointer = start
            MiniplayerPointer.locationProvider = { pointer }
            MiniplayerPointer.warpHandler = { pointer = $0 }
            let warps0 = MiniplayerPointer.warpCount
            let corner0 = panel.dockedCorner
            let visible = panel.activeScreenVisibleFrame()
            let stepX = -Int32(max(80, visible.width / 8)), stepY = -Int32(max(80, visible.height / 6))
            var t = ProcessInfo.processInfo.systemUptime
            // The window server sends the gesture to the window under the pointer; after the first move that is no
            // longer the page window, but the test keeps addressing the page window to prove the router still claims
            // a gesture that doesn't start over the card's old place.
            @MainActor func send(_ dx: Int32, _ dy: Int32, _ phase: MiniplayerTestEvents.Phase) {
                t += 0.012
                if let e = MiniplayerTestEvents.scroll(at: pointer, to: env.window, dx: dx, dy: dy, phase: phase, timestamp: t) {
                    NSApp.sendEvent(e)
                }
            }
            send(0, 0, .began)
            XCTAssertTrue(panel.cursorAutoHide.isInGestureMode, "A two-finger touch over the panel enters gesture mode")
            for _ in 0..<6 { send(stepX, stepY, .changed) }
            XCTAssertGreaterThan(MiniplayerPointer.warpCount, warps0, "The hidden pointer is carried with the panel")
            XCTAssertTrue(panel.cardRectOnScreen?.contains(pointer) ?? false, "…and stays inside the card: \(pointer)")
            XCTAssertTrue(panel.cursorAutoHide.hidesCursor, "The pointer stays hidden while the panel moves")
            send(0, 0, .ended)
            let snapped = await self.waitUntil(timeout: 3) { panel.dockedCorner != corner0 }
            XCTAssertTrue(snapped, "The panel moved to another corner")
            try await Task.sleep(for: .milliseconds(500))
            XCTAssertTrue(panel.cardRectOnScreen?.contains(pointer) ?? false, "After the snap the pointer is still on the card")
            XCTAssertTrue(panel.cursorAutoHide.isInGestureMode, "Still in gesture mode after the snap")

            // A second gesture at the panel's new place moves it again (it reaches the panel, not the page).
            let corner1 = panel.dockedCorner
            send(0, 0, .began)
            for _ in 0..<6 { send(-stepX, -stepY, .changed) }
            send(0, 0, .ended)
            let back = await self.waitUntil(timeout: 3) { panel.dockedCorner != corner1 }
            XCTAssertTrue(back, "A second flick from the new place moves the panel again")

            // A normal mouse move (after the enter grace) brings the pointer back and ends gesture mode.
            MiniplayerCursorPolicy.enterGrace = 0
            panel.cursorAutoHide.pointerMoved()
            XCTAssertFalse(panel.cursorAutoHide.hidesCursor, "A mouse move shows the pointer")
            XCTAssertFalse(panel.cursorAutoHide.isInGestureMode, "…and leaves gesture mode")
            let warps1 = MiniplayerPointer.warpCount
            panel.setFrameOrigin(NSPoint(x: panel.frame.minX - 10, y: panel.frame.minY))
            XCTAssertEqual(MiniplayerPointer.warpCount, warps1, "Outside gesture mode the pointer is never moved")
            MiniplayerCursorPolicy.resetForTests()
        }

        try await scenario("(2026-12-12) A pinch over the panel does nothing: no resize, and the page behind never zooms") {
            let env = try await self.firstContactStart()
            defer { self.firstContactFinish(); MiniplayerPointer.resetForTests() }
            let panel = env.auto.miniplayer.panel
            let point = try self.placePageUnderPanel(env)
            MiniplayerPointer.locationProvider = { point }
            let width0 = panel.frame.width
            if let e = MiniplayerTestEvents.scroll(at: point, to: env.window, dx: 0, dy: 0, phase: .mayBegin) {
                NSApp.sendEvent(e)
            }
            for (amount, phase) in [(0.0, MiniplayerTestEvents.Phase.began), (0.12, .changed), (0.12, .changed),
                                    (0.12, .changed), (0.0, .ended)] {
                if let e = MiniplayerTestEvents.magnify(amount, phase: phase, at: point, to: env.window) { NSApp.sendEvent(e) }
            }
            try await Task.sleep(for: .milliseconds(400))
            XCTAssertEqual(panel.frame.width, width0, accuracy: 0.5, "A pinch after a scroll mayBegin doesn't resize")
            XCTAssertEqual(env.pageWV.magnification, 1, accuracy: 0.001, "The page is never magnified")
            XCTAssertFalse(panel.isDragging, "…and nothing is left moving")

            // A pinch the window server addresses to the panel itself (pointer over the video) does nothing either.
            let width1 = panel.frame.width
            let card = try XCTUnwrap(panel.cardRectOnScreen)
            let over = NSPoint(x: card.midX, y: card.midY)
            MiniplayerPointer.locationProvider = { over }
            for (amount, phase) in [(0.0, MiniplayerTestEvents.Phase.began), (-0.1, .changed), (-0.1, .changed),
                                    (0.0, .ended)] {
                // What AppKit does once the window server addressed the pinch to the panel (synthetic gestures to an
                // inactive panel aren't dispatched by NSApp under the test host).
                guard let e = MiniplayerTestEvents.magnify(amount, phase: phase, at: over, to: panel) else { continue }
                XCTAssertTrue(e.window === panel)
                panel.sendEvent(e)
            }
            try await Task.sleep(for: .milliseconds(400))
            XCTAssertEqual(panel.frame.width, width1, accuracy: 0.5, "A pinch addressed to the panel doesn't resize it")
        }

        try await scenario("Minimize keeps the video playing; × pauses it") {
            let env = try await self.firstContactStart()
            defer { self.firstContactFinish() }
            let miniplayer = env.auto.miniplayer
            let panel = miniplayer.panel
            let resumes0 = miniplayer.minimizeResumeCalls
            XCTAssertTrue(self.driver.pressElement(identifier: "aere.miniplayerMinimizeButton", in: panel))
            let gone = await self.waitUntil(timeout: 5) { !miniplayer.isPresented }
            XCTAssertTrue(gone, "Minimize hides the panel")
            XCTAssertEqual(env.browser.selectedTabID, env.page.id, "Minimize doesn't jump to the video's tab")
            try await Task.sleep(for: .milliseconds(2000))
            XCTAssertGreaterThan(miniplayer.minimizeResumeCalls, resumes0, "Minimize checks the video is still playing")
            let after = try await self.spikePlayback(env.videoWV)
            XCTAssertFalse(after.paused, "The video keeps playing after Minimize: \(after)")
            XCTAssertFalse(panel.isVisible)
        }

        try await scenario("× closes the panel and pauses the video") {
            let env = try await self.firstContactStart()
            defer { self.firstContactFinish() }
            let miniplayer = env.auto.miniplayer
            XCTAssertTrue(self.driver.pressElement(identifier: "aere.miniplayerCloseButton", in: miniplayer.panel))
            let gone = await self.waitUntil(timeout: 5) { !miniplayer.isPresented }
            XCTAssertTrue(gone)
            let paused = await self.waitUntilAsync(timeout: 5) { (try? await self.spikePlayback(env.videoWV))?.paused == true }
            XCTAssertTrue(paused, "× pauses the video")
        }

        try await scenario("Top buttons: minimize, back to tab, close — natural size, no overlap, tooltips") {
            let env = try await self.firstContactStart()
            defer { self.firstContactFinish() }
            let panel = env.auto.miniplayer.panel
            panel.layoutIfNeeded()
            let hud = panel.minimizeButton.superview
            let buttons = [panel.minimizeButton, panel.cardView.hudContainer.backToTabButton, panel.closeButton]
            for button in buttons {
                XCTAssertGreaterThanOrEqual(button.frame.width, 24, "\(button.identifier?.rawValue ?? "?") is big enough")
                XCTAssertGreaterThanOrEqual(button.frame.height, 24)
                XCTAssertTrue(button.superview === hud, "Top buttons share one row")
            }
            for i in 0..<buttons.count {
                for j in (i + 1)..<buttons.count {
                    XCTAssertFalse(buttons[i].frame.intersects(buttons[j].frame), "Top buttons never overlap")
                }
            }
            let xs = buttons.map(\.frame.minX)
            XCTAssertEqual(xs, xs.sorted(), "Order: minimize, back to tab, close")
            XCTAssertEqual(panel.minimizeButton.toolTip, "Minimize (keeps playing)")
            XCTAssertEqual(panel.closeButton.toolTip, "Close (pauses)")
        }
    }
}
