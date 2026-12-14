@testable import Aere_Browser
import AppKit
import CoreGraphics
import Foundation
import WebKit
import XCTest

/// (PiP QA 2026-12-08, docs/features/pip-zen-2026-12-08.md "QA") Adversarial tests for the video-only miniplayer, its
/// pointer hiding and its gesture router: every interleaving the build's own tests don't walk.
///
/// Safety as in the build's tests: the test cursor sink only counts, no window other than the panel may appear for
/// this process, nothing opens a system PiP window, and every static hook is reset in `tearDownWithError`.
extension MediaE2ETests {
    // MARK: - Pointer balance

    private func recordingSink() throws -> RecordingCursorSink {
        try XCTUnwrap(MiniplayerCursorAutoHide.recording, "Under the test host the cursor sink only counts")
    }

    /// The pretend pointer sits at the middle of the panel's card wherever the panel is.
    private func pointerFollowsPanelCard(_ panel: MiniplayerPanel) {
        MiniplayerPointer.locationProvider = { [weak panel] in
            panel?.cardRectOnScreen.map { NSPoint(x: $0.midX, y: $0.midY) }
        }
    }

    private func settleCursor(_ env: FirstContactEnv, _ label: String, sinceHides hides0: Int, sinceShows shows0: Int) async throws {
        let sink = try recordingSink()
        // Idle timers armed anywhere get their chance to (wrongly) hide the pointer.
        try await Task.sleep(for: .milliseconds(700))
        let panel = env.auto.miniplayer.panel
        if panel.isVisible { env.auto.tearDownAll() }
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertFalse(panel.cursorAutoHide.hidesCursor, "\(label): the panel never keeps the pointer")
        XCTAssertFalse(panel.cursorAutoHide.isIdleTimerArmed, "\(label): no idle timer left armed")
        XCTAssertEqual(sink.hides - hides0, sink.shows - shows0, "\(label): hides \(sink.hides - hides0) vs shows \(sink.shows - shows0)")
        XCTAssertFalse(panel.eventRouter.isInstalled, "\(label): the event monitor is gone")
    }

    /// The pointer is given back whichever way the panel ends while the pointer is hidden, armed to hide, or the
    /// pointer's panel changes under it.
    func testMiniplayerQAPointerIsNeverLeftHiddenUnderEveryInterleaving() async throws {
        let sink = try recordingSink()
        MiniplayerCursorPolicy.enterGrace = 0
        MiniplayerCursorPolicy.idleDwell = 0.25
        XCTAssertEqual(sink.hides, sink.shows, "Nothing left the pointer hidden before this test")

        try await scenario("QA pointer: close while the idle timer is armed") {
            let hides0 = sink.hides, shows0 = sink.shows
            let env = try await self.firstContactStart()
            defer { self.firstContactFinish() }
            let panel = env.auto.miniplayer.panel
            let hud = panel.hudContainer
            hud.mouseMoved(with: try self.pointerEvent(.mouseMoved, in: hud, panel: panel)) // enters: hides
            hud.mouseMoved(with: try self.pointerEvent(.mouseMoved, in: hud, panel: panel)) // moves: shows + arms
            XCTAssertTrue(panel.cursorAutoHide.isIdleTimerArmed)
            XCTAssertTrue(self.driver.pressElement(identifier: "aere.miniplayerCloseButton", in: panel))
            XCTAssertFalse(panel.cursorAutoHide.isIdleTimerArmed, "Closing cancels the idle timer")
            try await self.settleCursor(env, "close while armed", sinceHides: hides0, sinceShows: shows0)
        }

        try await scenario("QA pointer: resign active while hidden, and while armed") {
            let hides0 = sink.hides, shows0 = sink.shows
            let env = try await self.firstContactStart()
            defer { self.firstContactFinish() }
            let panel = env.auto.miniplayer.panel
            let cursor = panel.cursorAutoHide
            panel.noteGestureContact()
            XCTAssertTrue(cursor.hidesCursor)
            NotificationCenter.default.post(name: NSApplication.didResignActiveNotification, object: NSApp)
            XCTAssertFalse(cursor.hidesCursor)
            let hud = panel.hudContainer
            hud.mouseMoved(with: try self.pointerEvent(.mouseMoved, in: hud, panel: panel))
            hud.mouseMoved(with: try self.pointerEvent(.mouseMoved, in: hud, panel: panel))
            XCTAssertTrue(cursor.isIdleTimerArmed)
            NotificationCenter.default.post(name: NSApplication.didResignActiveNotification, object: NSApp)
            XCTAssertFalse(cursor.isIdleTimerArmed, "Resigning active cancels the idle timer")
            try await Task.sleep(for: .milliseconds(500))
            XCTAssertFalse(cursor.hidesCursor, "…and nothing hides the pointer afterwards")
            try await self.settleCursor(env, "resign active", sinceHides: hides0, sinceShows: shows0)
        }

        try await scenario("QA pointer: panel replaced by another tab's session while hidden") {
            let hides0 = sink.hides, shows0 = sink.shows
            let env = try await self.firstContactStart()
            defer { self.firstContactFinish() }
            let panel = env.auto.miniplayer.panel
            panel.noteGestureContact()
            XCTAssertTrue(panel.cursorAutoHide.hidesCursor)
            let second = try await self.openTabAndWait(self.fixtureURL("/media/spike/overlay?silent=1"))
            let secondWV = try self.webView(of: second)
            try await self.startSpikePlayback(second, secondWV)
            env.browser.selectTab(id: env.page.id)
            let replaced = await self.waitUntil(timeout: 8) { env.auto.miniplayer.hostedItemID == second.id && env.auto.miniplayer.isPresented }
            XCTAssertTrue(replaced, "The second video replaces the first")
            XCTAssertTrue(panel.eventRouter.isInstalled, "The replacement panel is routed")
            try await self.settleCursor(env, "replacement", sinceHides: hides0, sinceShows: shows0)
        }

        try await scenario("QA pointer: pop out and Back to Tab ten times under a still pointer") {
            let hides0 = sink.hides, shows0 = sink.shows
            let env = try await self.firstContactStart()
            defer { self.firstContactFinish() }
            let panel = env.auto.miniplayer.panel
            self.pointerFollowsPanelCard(panel)
            for round in 0..<10 {
                env.browser.selectTab(id: env.video.id) // Back to Tab: the panel goes
                let gone = await self.waitUntil(timeout: 6) { !env.auto.miniplayer.isPresented }
                XCTAssertTrue(gone, "round \(round): the panel goes")
                env.browser.selectTab(id: env.page.id) // away again: pop out under the pointer
                let again = await self.waitUntil(timeout: 8) { env.auto.miniplayer.isPresented }
                if !again {
                    let auto = env.auto, mp = auto.miniplayer, id = env.video.id
                    print("QA-POINTER-ROUND \(round) no pop-out: displayed=\(auto.displayed.contains(id)) " +
                          "poppedOut=\(auto.poppedOut.contains(id)) " +
                          "retryAfterOwnClose=\(auto.retryAfterOwnCloseIDs.contains(id)) " +
                          "watched=\(auto.watchedPagePictureInPictureIDs.contains(id)) " +
                          "media=\(String(describing: env.video.state.media)) presentation=\(mp.presentation) " +
                          "hosted=\(String(describing: mp.hostedItemID)) pending=\(String(describing: mp.pendingItemID)) " +
                          "events=\(auto.events.suffix(4).map { "\($0.kind.rawValue):\($0.result ?? "nil")" })")
                }
                XCTAssertTrue(again, "round \(round): pops out again")
            }
            try await self.settleCursor(env, "ten round trips", sinceHides: hides0, sinceShows: shows0)
        }

        try await scenario("QA pointer: browser window closed while hidden") {
            let hides0 = sink.hides, shows0 = sink.shows
            let env = try await self.firstContactStart()
            defer { self.firstContactFinish() }
            let panel = env.auto.miniplayer.panel
            panel.noteGestureContact()
            XCTAssertTrue(panel.cursorAutoHide.hidesCursor)
            env.window.close()
            XCTAssertFalse(panel.cursorAutoHide.hidesCursor, "Closing the window gives the pointer back at once")
            XCTAssertFalse(panel.eventRouter.isInstalled)
            try await self.settleCursor(env, "window closed", sinceHides: hides0, sinceShows: shows0)
        }

        try await scenario("QA pointer: the hosted tab closed while hidden") {
            let hides0 = sink.hides, shows0 = sink.shows
            let env = try await self.firstContactStart()
            defer { self.firstContactFinish() }
            let panel = env.auto.miniplayer.panel
            panel.noteGestureContact()
            XCTAssertTrue(panel.cursorAutoHide.hidesCursor)
            env.browser.closeTab(id: env.video.id)
            XCTAssertFalse(panel.isVisible, "Closing the tab takes the panel down")
            XCTAssertFalse(panel.cursorAutoHide.hidesCursor, "…and the pointer comes back at once")
            try await self.settleCursor(env, "tab closed", sinceHides: hides0, sinceShows: shows0)
        }

        try await scenario("QA pointer: ordered out by something else while hidden") {
            let hides0 = sink.hides, shows0 = sink.shows
            let env = try await self.firstContactStart()
            defer { self.firstContactFinish() }
            let panel = env.auto.miniplayer.panel
            panel.noteGestureContact()
            XCTAssertTrue(panel.cursorAutoHide.hidesCursor)
            panel.orderOut(nil)
            XCTAssertFalse(panel.cursorAutoHide.hidesCursor)
            XCTAssertFalse(panel.eventRouter.isInstalled)
            try await self.settleCursor(env, "orderOut", sinceHides: hides0, sinceShows: shows0)
        }

        try await scenario("QA pointer: a gesture hides it, then the panel moves from under the still pointer") {
            let hides0 = sink.hides, shows0 = sink.shows
            let env = try await self.firstContactStart()
            defer { self.firstContactFinish() }
            let panel = env.auto.miniplayer.panel
            let point = try self.placePageUnderPanel(env)
            MiniplayerPointer.locationProvider = { point }
            let visible = panel.activeScreenVisibleFrame()
            let stepX = -Int32(max(80, visible.width / 8)), stepY = -Int32(max(80, visible.height / 6))
            var t = ProcessInfo.processInfo.systemUptime
            @MainActor func send(_ dx: Int32, _ dy: Int32, _ phase: MiniplayerTestEvents.Phase) {
                t += 0.012
                if let e = MiniplayerTestEvents.scroll(at: point, to: env.window, dx: dx, dy: dy, phase: phase, timestamp: t) {
                    NSApp.sendEvent(e)
                }
            }
            send(0, 0, .began)
            XCTAssertTrue(panel.cursorAutoHide.hidesCursor, "The gesture over the panel hides the pointer")
            for _ in 0..<6 { send(stepX, stepY, .changed) }
            send(0, 0, .ended)
            XCTAssertNotEqual(panel.dockedCorner, .bottomRight, "The panel moved to another corner")
            XCTAssertFalse(panel.cardRectOnScreen?.contains(point) ?? false, "…out from under the pointer")
            try await Task.sleep(for: .milliseconds(150))
            XCTAssertFalse(panel.cursorAutoHide.hidesCursor, "The pointer is no longer over the card, so it is shown")
            try await self.settleCursor(env, "snap away", sinceHides: hides0, sinceShows: shows0)
        }
    }

    /// While a mouse button is held on the panel (dragging it, scrubbing the video) the pointer is never hidden by the
    /// idle dwell: the dwell starts when the button goes up.
    func testMiniplayerQAPointerStaysShownWhileAMouseButtonIsHeldOnThePanel() async throws {
        let sink = try recordingSink()
        MiniplayerCursorPolicy.enterGrace = 0
        MiniplayerCursorPolicy.idleDwell = 0.25
        let hides0 = sink.hides, shows0 = sink.shows
        let env = try await firstContactStart()
        defer { firstContactFinish() }
        let panel = env.auto.miniplayer.panel
        let cursor = panel.cursorAutoHide
        let card = panel.cardView
        let centre = card.convert(NSPoint(x: card.bounds.midX, y: card.bounds.maxY - 6), to: nil)
        func mouse(_ type: NSEvent.EventType, at point: NSPoint, number: Int = 1) throws -> NSEvent {
            try XCTUnwrap(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                                             timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber,
                                             context: nil, eventNumber: number, clickCount: 1,
                                             pressure: type == .leftMouseUp ? 0 : 1))
        }
        panel.sendEvent(try mouse(.leftMouseDown, at: centre))
        XCTAssertFalse(cursor.hidesCursor, "A press shows the pointer")
        // A held button with the pointer still, or dragging the panel: more than the dwell passes.
        for step in 1...8 {
            try await Task.sleep(for: .milliseconds(100))
            panel.sendEvent(try mouse(.leftMouseDragged, at: NSPoint(x: centre.x + CGFloat(step), y: centre.y)))
        }
        XCTAssertFalse(cursor.hidesCursor, "The pointer is not hidden while the button is held (\(cursor.hideCount) hides)")
        panel.sendEvent(try mouse(.leftMouseUp, at: NSPoint(x: centre.x + 8, y: centre.y)))
        XCTAssertFalse(cursor.hidesCursor)
        // After the release the dwell applies as before.
        let hidden = await waitUntil(timeout: 2) { cursor.hidesCursor }
        XCTAssertTrue(hidden, "After the release a still pointer over the panel hides again")
        env.auto.tearDownAll()
        XCTAssertEqual(sink.hides - hides0, sink.shows - shows0)
    }

    // MARK: - Router

    /// The monitor follows the panel on every way it can leave the screen, and gestures follow their owner.
    func testMiniplayerQARouterIsRemovedOnEveryEndPathAndNeverTakesAnEventAfterwards() async throws {
        enum End: String, CaseIterable { case closeButton, backToTab, tabClosed, windowClosed, teardown, orderedOut, replaced }
        for end in End.allCases {
            try await scenario("QA router: \(end.rawValue)") {
                let env = try await self.firstContactStart()
                defer { self.firstContactFinish() }
                let panel = env.auto.miniplayer.panel
                let router = panel.eventRouter
                XCTAssertTrue(router.isInstalled)
                let point = try self.placePageUnderPanel(env)
                let ready = await self.primePageWheel(env, outside: NSPoint(x: try XCTUnwrap(panel.cardRectOnScreen).minX - 30, y: point.y))
                XCTAssertTrue(ready, "The page takes wheels before the scenario starts")
                switch end {
                case .closeButton:
                    XCTAssertTrue(self.driver.pressElement(identifier: "aere.miniplayerCloseButton", in: panel))
                case .backToTab:
                    XCTAssertTrue(self.driver.pressElement(identifier: "aere.miniplayerBackToTabButton", in: panel))
                case .tabClosed: env.browser.closeTab(id: env.video.id)
                case .windowClosed: env.window.close()
                case .teardown: env.auto.tearDownAll()
                case .orderedOut: panel.orderOut(nil)
                case .replaced:
                    let second = try await self.openTabAndWait(self.fixtureURL("/media/spike/overlay?silent=1"))
                    try await self.startSpikePlayback(second, try self.webView(of: second))
                    env.browser.selectTab(id: env.page.id)
                    let ok = await self.waitUntil(timeout: 8) { env.auto.miniplayer.hostedItemID == second.id && env.auto.miniplayer.isPresented }
                    XCTAssertTrue(ok)
                }
                if end == .replaced {
                    XCTAssertTrue(router.isInstalled, "A replaced session keeps the panel routed")
                    return
                }
                let gone = await self.waitUntil(timeout: MiniplayerController.closeCap + 2) { !panel.isVisible }
                XCTAssertTrue(gone, "The panel goes (\(end))")
                XCTAssertFalse(router.isInstalled, "No monitor left behind (\(end))")
                XCTAssertNil(router.scrollOwner)
                XCTAssertNil(router.magnifyOwner)
                // Events at the old spot are the page's again (when the page tab is still there to take them).
                if end == .closeButton || end == .teardown || end == .orderedOut {
                    let before = try await self.routingPageState(env.pageWV)
                    let consumed = router.consumedEvents
                    let hitView = env.window.contentView?.hitTest(env.window.convertPoint(fromScreen: point))
                    print("QA-ROUTER after \(end): pageWV.window=\(String(describing: env.pageWV.window)) videoWV.window=\(String(describing: env.videoWV.window)) videoWV.superview=\(String(describing: env.videoWV.superview)) hit=\(String(describing: hitView)) selected=\(String(describing: env.browser.selectedTabID)) page=\(env.page.id) video=\(env.video.id)")
                    var t = ProcessInfo.processInfo.systemUptime
                    for (dy, phase) in [(Int32(0), MiniplayerTestEvents.Phase.began), (-40, .changed), (-40, .changed), (0, .ended)] {
                        t += 0.012
                        if let e = MiniplayerTestEvents.scroll(at: point, to: env.window, dx: 0, dy: dy, phase: phase, timestamp: t) {
                            NSApp.sendEvent(e)
                        }
                    }
                    let reached = await self.waitUntilAsync(timeout: 3) {
                        ((try? await self.routingPageState(env.pageWV))?.wheel ?? 0) > before.wheel
                    }
                    XCTAssertTrue(reached, "After \(end) the page gets its scroll")
                    XCTAssertEqual(router.consumedEvents, consumed, "…and the router took nothing")
                }
            }
        }
    }

    /// A gesture that began over the panel and goes on after the panel closed: the rest reaches the page and nothing
    /// is left dragging or latched; a momentum tail after a throw stays with the panel and leaves nothing latched; a
    /// wheel over the panel never scrolls the page.
    func testMiniplayerQAGesturesAcrossPanelCloseMomentumAndWheel() async throws {
        try await scenario("QA router: began over the panel, panel closes mid-gesture") {
            let env = try await self.firstContactStart()
            defer { self.firstContactFinish() }
            let panel = env.auto.miniplayer.panel
            let router = panel.eventRouter
            let point = try self.placePageUnderPanel(env)
            let primed = try await self.routingPageState(env.pageWV)
            var t = ProcessInfo.processInfo.systemUptime
            @MainActor func send(_ dy: Int32, _ phase: MiniplayerTestEvents.Phase, _ momentum: MiniplayerTestEvents.Momentum = .none) {
                t += 0.012
                if let e = MiniplayerTestEvents.scroll(at: point, to: env.window, dx: 0, dy: dy, phase: phase, momentum: momentum, timestamp: t) {
                    NSApp.sendEvent(e)
                }
            }
            send(0, .began)
            send(-5, .changed)
            XCTAssertTrue(panel.isDragging)
            let takenBeforeClose = router.consumedEvents
            env.auto.miniplayer.closeKeepingAudio()
            let gone = await self.waitUntil(timeout: 4) { !panel.isVisible }
            XCTAssertTrue(gone)
            XCTAssertFalse(panel.isDragging, "Closing ends the drag")
            send(-40, .changed)
            send(-40, .changed)
            send(0, .ended)
            send(-20, .none, .begin)
            send(-20, .none, .continue)
            send(0, .none, .end)
            XCTAssertNil(router.scrollOwner)
            XCTAssertEqual(router.consumedEvents, takenBeforeClose, "Nothing was taken from the page once the panel was closed")
            // (WebKit ignores the orphaned tail of a gesture it never saw begin; what matters is that nothing is
            // taken or left latched and that the next gesture is the page's.)
            var reached = false
            for _ in 0..<4 where !reached { // a loaded machine can need a few turns before the page answers
                let base = try await self.routingPageState(env.pageWV).wheel
                send(0, .began)
                send(-40, .changed)
                send(0, .ended)
                reached = await self.waitUntilAsync(timeout: 2.5) {
                    ((try? await self.routingPageState(env.pageWV))?.wheel ?? 0) > base
                }
            }
            _ = primed
            XCTAssertTrue(reached, "The next gesture at the old spot reaches the page")
            XCTAssertFalse(panel.isVisible)
        }

        try await scenario("QA router: momentum after a throw stays with the panel and unlatches") {
            let env = try await self.firstContactStart()
            defer { self.firstContactFinish() }
            let panel = env.auto.miniplayer.panel
            let router = panel.eventRouter
            let point = try self.placePageUnderPanel(env)
            let outside = NSPoint(x: try XCTUnwrap(panel.cardRectOnScreen).minX - 30, y: point.y)
            // (#971) The page must already take wheel events, or "the next gesture is the page's" measures readiness.
            let ready = await self.primePageWheel(env, outside: outside)
            XCTAssertTrue(ready, "The page takes wheel events outside the panel before the throw")
            var t = ProcessInfo.processInfo.systemUptime
            @MainActor func send(_ at: NSPoint, _ dy: Int32, _ phase: MiniplayerTestEvents.Phase, _ momentum: MiniplayerTestEvents.Momentum = .none) {
                t += 0.012
                if let e = MiniplayerTestEvents.scroll(at: at, to: env.window, dx: 0, dy: dy, phase: phase, momentum: momentum, timestamp: t) {
                    NSApp.sendEvent(e)
                }
            }
            send(point, 0, .began)
            for _ in 0..<5 { send(point, -60, .changed) }
            send(point, 0, .ended)
            XCTAssertEqual(router.scrollOwner, .panel, "Owned by the panel until its momentum ends")
            let before = try await self.routingPageState(env.pageWV)
            send(outside, -30, .none, .begin) // the tail arrives where the panel no longer is
            send(outside, -30, .none, .continue)
            send(outside, 0, .none, .end)
            XCTAssertNil(router.scrollOwner, "Unlatched when the momentum ends")
            try await Task.sleep(for: .milliseconds(300))
            let after = try await self.routingPageState(env.pageWV)
            XCTAssertEqual(after.wheel, before.wheel, "The momentum tail never reached the page")
            // The next gesture, over the page, is the page's.
            send(outside, 0, .began)
            send(outside, -40, .changed)
            send(outside, 0, .ended)
            let reached = await self.waitUntilAsync(timeout: 3) {
                ((try? await self.routingPageState(env.pageWV))?.wheel ?? 0) > before.wheel
            }
            XCTAssertTrue(reached, "The next gesture over the page is the page's")
            XCTAssertEqual(router.scrollOwner, .elsewhere)
        }

        try await scenario("QA router: a wheel over the panel adjusts volume, never scrolls the page, never moves the panel") {
            let env = try await self.firstContactStart()
            defer { self.firstContactFinish() }
            let panel = env.auto.miniplayer.panel
            let point = try self.placePageUnderPanel(env)
            let frame = panel.frame
            let before = try await self.routingPageState(env.pageWV)
            for _ in 0..<5 {
                if let e = MiniplayerTestEvents.scroll(at: point, to: env.window, dx: 0, dy: -3, phase: .none, continuous: false) {
                    NSApp.sendEvent(e)
                }
            }
            try await Task.sleep(for: .milliseconds(400))
            let after = try await self.routingPageState(env.pageWV)
            XCTAssertEqual(after.wheel, before.wheel, "The page saw no wheel")
            XCTAssertEqual(after.scrollY, before.scrollY)
            XCTAssertEqual(panel.frame, frame)
        }
    }

    /// Events addressed to another browser window, over the first window's panel, are the panel's.
    func testMiniplayerQAEventsAddressedToASecondWindowOverThePanelBelongToThePanel() async throws {
        let env = try await firstContactStart()
        defer { firstContactFinish() }
        let panel = env.auto.miniplayer.panel
        let other = try XCTUnwrap(AereAppController.shared.openBrowserWindow())
        defer { other.window?.close() }
        let otherWindow = try XCTUnwrap(other.window)
        let point = miniplayerCardCenter(panel)
        otherWindow.setFrame(NSRect(x: point.x - otherWindow.frame.width / 2, y: point.y - otherWindow.frame.height / 2,
                                    width: otherWindow.frame.width, height: otherWindow.frame.height), display: true)
        otherWindow.contentView?.layoutSubtreeIfNeeded()
        XCTAssertTrue(otherWindow.frame.contains(point), "The second window lies under the panel")
        let router = panel.eventRouter
        let frame = panel.frame
        var t = ProcessInfo.processInfo.systemUptime
        @MainActor func send(_ dy: Int32, _ phase: MiniplayerTestEvents.Phase) {
            t += 0.012
            if let e = MiniplayerTestEvents.scroll(at: point, to: otherWindow, dx: 0, dy: dy, phase: phase, timestamp: t) {
                XCTAssertTrue(MiniplayerTestEvents.isAddressed(e, to: otherWindow, at: point))
                NSApp.sendEvent(e)
            }
        }
        send(0, .began)
        for _ in 0..<4 { send(-100, .changed) }
        send(0, .ended)
        XCTAssertGreaterThan(router.consumedEvents, 0, "The panel took events addressed to the other window")
        XCTAssertNotEqual(panel.frame.origin, frame.origin, "…and moved")
        let width = panel.frame.width
        let consumedBeforePinch = router.consumedEvents
        for (amount, phase) in [(0.0, MiniplayerTestEvents.Phase.began), (0.1, .changed), (0.0, .ended)] {
            if let e = MiniplayerTestEvents.magnify(amount, phase: phase, at: miniplayerCardCenter(panel), to: otherWindow) { NSApp.sendEvent(e) }
        }
        // (2026-12-12) Pinch-to-resize was removed: the panel still takes the pinch (the window behind never zooms)
        // and does nothing with it.
        XCTAssertGreaterThan(router.consumedEvents, consumedBeforePinch, "A pinch over the panel is taken from the other window")
        XCTAssertEqual(panel.frame.width, width, "…and doesn't resize the panel")
        XCTAssertEqual(otherWindow.contentView?.subviews.isEmpty, false)
    }

    /// A window of ours that lies ABOVE the panel (Little Arc at the same level, a menu, a card) and over its card
    /// keeps its own scroll and pinch; only windows below the panel (the browser window the panel floats over) give
    /// their events to it.
    func testMiniplayerQAAWindowAboveThePanelKeepsItsOwnGestures() async throws {
        let env = try await firstContactStart()
        defer { firstContactFinish() }
        let panel = env.auto.miniplayer.panel
        let router = panel.eventRouter
        let point = miniplayerCardCenter(panel)
        let above = NSPanel(contentRect: NSRect(x: point.x - 40, y: point.y - 40, width: 80, height: 80),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        above.alphaValue = 0
        above.isReleasedWhenClosed = false
        above.level = panel.level
        defer { above.close() }
        // Deterministic: order it in front (alpha 0, non-activating), then wait until the window list shows it above.
        func isAbove() -> Bool {
            let order = NSWindow.windowNumbers(options: [])?.map(\.intValue) ?? []
            guard let a = order.firstIndex(of: above.windowNumber), let p = order.firstIndex(of: panel.windowNumber) else { return false }
            return a < p
        }
        for _ in 0..<20 where !isAbove() {
            above.orderFrontRegardless()
            try await Task.sleep(for: .milliseconds(50))
        }
        let order = NSWindow.windowNumbers(options: [])?.map(\.intValue) ?? []
        print("QA-ORDER front-to-back=\(order) above=\(above.windowNumber) panel=\(panel.windowNumber)")
        XCTAssertTrue(order.firstIndex(of: above.windowNumber).map { $0 < (order.firstIndex(of: panel.windowNumber) ?? 0) } ?? false,
                      "The stand-in window is above the panel")
        let frame = panel.frame, width = panel.frame.width
        let consumed = router.consumedEvents
        var t = ProcessInfo.processInfo.systemUptime
        for (dy, phase) in [(Int32(0), MiniplayerTestEvents.Phase.began), (-120, .changed), (-120, .changed), (0, .ended)] {
            t += 0.012
            if let e = MiniplayerTestEvents.scroll(at: point, to: above, dx: 0, dy: dy, phase: phase, timestamp: t) { NSApp.sendEvent(e) }
        }
        for (amount, phase) in [(0.0, MiniplayerTestEvents.Phase.began), (0.2, .changed), (0.0, .ended)] {
            if let e = MiniplayerTestEvents.magnify(amount, phase: phase, at: point, to: above) { NSApp.sendEvent(e) }
        }
        XCTAssertEqual(router.consumedEvents, consumed, "Nothing addressed to a window above the panel is taken")
        XCTAssertEqual(panel.frame, frame, "The panel didn't move")
        XCTAssertEqual(panel.frame.width, width, "…or resize")
        XCTAssertFalse(panel.cursorAutoHide.hidesCursor, "…or hide the pointer")
        // The browser window below it still gives its events to the panel.
        for (dy, phase) in [(Int32(0), MiniplayerTestEvents.Phase.began), (-120, .changed), (0, .ended)] {
            t += 0.012
            if let e = MiniplayerTestEvents.scroll(at: point, to: env.window, dx: 0, dy: dy, phase: phase, timestamp: t) { NSApp.sendEvent(e) }
        }
        XCTAssertGreaterThan(router.consumedEvents, consumed, "A window below the panel gives its events to it")
    }

    // MARK: - Technique A: the page itself asks for picture in picture

    /// A page that calls `requestPictureInPicture()` / `webkitSetPresentationMode` itself, with nothing popped out
    /// (the interception swallows it under the test host: no window) and while popped out.
    func testMiniplayerQAThePageAsksForPictureInPictureItself() async throws {
        let windowsKey = { Self.ownWindowNumbers() }
        for call in ["document.getElementById('sp-video').requestPictureInPicture().then(() => 'ok', e => e.name)",
                     "document.getElementById('sp-video').webkitSetPresentationMode('picture-in-picture')"] {
            try await scenario("QA A: page asks itself, nothing popped out: \(call.prefix(60))") {
                _ = self.relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
                self.registerVideoOnlySpikeRoutes()
                AutoPictureInPicture.useNativePiP = false
                AereSettings.shared.setAutoPictureInPicture(false)
                let browser = try self.browser
                XCTAssertTrue(VideoOnlyPresentation.install().isAvailable)
                let before = windowsKey()
                let swallowed0 = VideoOnlyPresentation.shared.swallowedPresentations
                let tab = try await self.openTabAndWait(self.fixtureURL("/media/spike/overlay"))
                let wv = try self.webView(of: tab)
                try await self.startSpikePlayback(tab, wv)
                _ = try? await self.evaluateJavaScript("(async () => { try { await (\(call)); } catch (e) {} return 0; })()", in: wv)
                try await Task.sleep(for: .milliseconds(1500))
                let extra = windowsKey().subtracting(before)
                XCTAssertEqual(Self.onScreen(extra), [], "No window appeared for the page's own request")
                XCTAssertFalse(NSApp.windows.contains { NSStringFromClass(type(of: $0)).contains("PIP") })
                print("QA-A page-initiated swallowed=\(VideoOnlyPresentation.shared.swallowedPresentations - swallowed0) " +
                      "mode=\((try? await self.spikePlayback(wv))?.mode ?? "?")")
                // The swallowed presentation (test host only: the app lets the page's own request through to Apple's
                // window) ends like any other when the page leaves picture in picture.
                _ = try? await self.evaluateJavaScript("document.getElementById('sp-video').webkitSetPresentationMode('inline'); 0", in: wv)
                let inline = await self.waitUntilAsync(timeout: 5) { (try? await self.spikePlayback(wv))?.mode == "inline" }
                XCTAssertTrue(inline, "The swallowed presentation can be ended by the page")
                try await Task.sleep(for: .milliseconds(300))
                let now = ProcessInfo.processInfo.systemUptime
                let live = VideoOnlyPresentation.shared.sessions.filter { !$0.isEnded }.map {
                    "webView=\($0.webView != nil) host=\($0.host.map { "\(type(of: $0)) inWindow=\($0.window != nil)" } ?? "nil") age=\(String(format: "%.1f", now - $0.requestedAt))"
                }
                XCTAssertTrue(live.isEmpty, "No session left behind: \(live)")
                // Whatever WebKit did, a later pop-out through the miniplayer must still work.
                AereSettings.shared.setAutoPictureInPicture(true)
                defer { AereSettings.shared.setAutoPictureInPicture(false) }
                let mediaBeforeLeave = tab.state.media
                let pageBeforeLeave = (try? await self.evaluateJavaScript("String(!!document.pictureInPictureElement) + ' ' + document.getElementById('sp-video').webkitPresentationMode + ' paused=' + document.getElementById('sp-video').paused", in: wv)) as? String ?? "?"
                print("QA-A-LEAVE pip=\(mediaBeforeLeave?.isInPictureInPicture ?? false) playing=\(mediaBeforeLeave?.isPlaying ?? false) auto=\(mediaBeforeLeave?.canAutoPictureInPicture ?? false) page=\(pageBeforeLeave)")
                _ = try await self.openTabAndWait(self.fixtureURL("/page-a"))
                let auto = browser.autoPictureInPicture
                let presented = await self.waitUntil(timeout: 10) { auto.miniplayer.isPresented }
                if !presented {
                    let pageNow = try? await self.spikePlayback(wv)
                    let pipEl = try? await self.evaluateJavaScript("String(!!document.pictureInPictureElement)", in: wv)
                    let shared = VideoOnlyPresentation.shared
                    print("QA-A-DIAG beforeLeave=\(String(describing: mediaBeforeLeave)) pageBeforeLeave=\(pageBeforeLeave) now=\(String(describing: tab.state.media)) page=\(String(describing: pageNow)) pipEl=\(String(describing: pipEl)) events=\(auto.events) popped=\(auto.poppedOut) pres=\(auto.miniplayer.presentation) fb=\(auto.miniplayer.lastFallbackReason ?? "-") endings=\(auto.miniplayer.videoOnlyEndings) claimed=\(shared.claimedPresentations) late=\(shared.lateSwallowedPresentations) swallowed=\(shared.swallowedPresentations) pending=\(shared.hasPendingClaim)")
                }
                XCTAssertTrue(presented, "The miniplayer still works after a page-initiated request")
                XCTAssertEqual(Self.onScreen(windowsKey().subtracting(before).subtracting([auto.miniplayer.panel.windowNumber])), [])
                // The session's teardown only orders the panel out (#968): end this scenario's presentation here, so
                // the next scenario's "no session left behind" counts only its own.
                auto.tearDownAll()
            }
        }

        // (#979) The page leaves its own picture in picture and the tab is left before its "left picture in picture"
        // report has reached the app: the tab still reads "in picture in picture" at the switch (#232 keeps it), so
        // the pop-out must follow once the report comes in.
        try await scenario("QA A: page leaves its own PiP and the tab is left at once") {
            _ = self.relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
            self.registerVideoOnlySpikeRoutes()
            AutoPictureInPicture.useNativePiP = false
            AereSettings.shared.setAutoPictureInPicture(true)
            defer { AereSettings.shared.setAutoPictureInPicture(false) }
            let browser = try self.browser
            let auto = browser.autoPictureInPicture
            let before = windowsKey()
            let other = try await self.openTabAndWait(self.fixtureURL("/page-a"))
            let tab = try await self.openTabAndWait(self.fixtureURL("/media/spike/overlay"))
            let wv = try self.webView(of: tab)
            try await self.startSpikePlayback(tab, wv)
            _ = try? await self.evaluateJavaScript("(async () => { try { await document.getElementById('sp-video').requestPictureInPicture(); } catch (e) {} return 0; })()", in: wv)
            let inPiP = await self.waitUntil(timeout: 5) { tab.state.media?.isInPictureInPicture == true }
            XCTAssertTrue(inPiP, "The page's own picture in picture is reported")
            // WebKit drops an exit asked for while it is still entering: let the entry finish first.
            let entered = await self.waitUntilAsync(timeout: 5) { (try? await self.spikePlayback(wv))?.mode == "picture-in-picture" }
            XCTAssertTrue(entered)
            try await Task.sleep(for: .milliseconds(600))
            _ = try? await self.evaluateJavaScript("document.getElementById('sp-video').webkitSetPresentationMode('inline'); 0", in: wv)
            let staleAtLeave = tab.state.media?.isInPictureInPicture == true
            browser.selectTab(id: other.id)
            print("QA-A own-PiP left at once: tab still read picture in picture at the switch = \(staleAtLeave)")
            if staleAtLeave {
                XCTAssertTrue(auto.watchedPagePictureInPictureIDs.contains(tab.id), "The tab is followed for the page's report")
            }
            let left = await self.waitUntilAsync(timeout: 5) { (try? await self.spikePlayback(wv))?.mode != "picture-in-picture" }
            XCTAssertTrue(left, "The page left its own picture in picture (test setup)")
            let presented = await self.waitUntil(timeout: 10) { auto.miniplayer.isPresented }
            XCTAssertTrue(presented, "The miniplayer follows once the page reports it left picture in picture (stale at switch: \(staleAtLeave), media \(String(describing: tab.state.media)), events \(auto.events))")
            XCTAssertEqual(auto.miniplayer.hostedItemID ?? auto.miniplayer.activeOrPendingItemID, tab.id)
            XCTAssertEqual(Self.onScreen(windowsKey().subtracting(before).subtracting([auto.miniplayer.panel.windowNumber])), [])
            auto.tearDownAll()
        }

        // (#981) Back to Tab, then away again while the page's "in picture in picture" report is stale for longer
        // than any fixed grace (a loaded machine: main-thread stalls of 0.5 s and more). The stale report is played
        // in after the miniplayer's own presentation has ended and the page has reported inline, so it no longer
        // counts as ours; the tab must be followed until the page reports again, however late.
        try await scenario("QA A: Back to Tab, away again, the page's leave report arrives late") {
            let env = try await self.firstContactStart()
            defer { self.firstContactFinish() }
            let auto = env.auto, miniplayer = auto.miniplayer
            let video = try XCTUnwrap(env.video as? WebKitTab)
            env.browser.selectTab(id: env.video.id) // Back to Tab
            let ended = await self.waitUntil(timeout: 8) {
                !miniplayer.isPresented && !miniplayer.ownsPictureInPicture(of: video)
                    && video.state.media?.isInPictureInPicture == false && !miniplayer.pictureInPictureIsOurs(of: video)
            }
            XCTAssertTrue(ended, "The miniplayer's presentation ended and the page reported inline (\(String(describing: video.state.media)))")
            try await Task.sleep(for: .milliseconds(300))
            video.didReceivePageMessage(["kind": "media", "present": true, "playing": true, "video": true,
                                         "pipAllowed": true, "autoPiP": true, "pip": true], isMainFrame: true)
            XCTAssertEqual(video.state.media?.isInPictureInPicture, true)
            env.browser.selectTab(id: env.page.id)
            XCTAssertTrue(auto.watchedPagePictureInPictureIDs.contains(video.id), "The tab is followed for the page's report")
            // Past the old fixed grace (1.5 s, the bug this guards against) with 1 s of slack: the scenario is a
            // loaded machine (main-thread stalls of 0.5 s and more), so a regressed timer may fire late.
            try await Task.sleep(for: .milliseconds(2500))
            XCTAssertFalse(miniplayer.isPresented, "Nothing pops out while the page reads picture in picture (#232)")
            XCTAssertTrue(auto.watchedPagePictureInPictureIDs.contains(video.id), "Still followed: no timer ends the watch")
            _ = await video.evaluateInAereWorld("return window.__aereMedia.report();")
            let presented = await self.waitUntil(timeout: 8) { miniplayer.isPresented }
            XCTAssertTrue(presented, "The late report pops the tab out (\(String(describing: video.state.media)), events \(auto.events.suffix(3)))")
            XCTAssertEqual(miniplayer.hostedItemID, video.id)
            XCTAssertFalse(auto.watchedPagePictureInPictureIDs.contains(video.id))
            auto.tearDownAll()
        }

        try await scenario("QA A: page asks again / exits / asks for a second video while popped out") {
            let env = try await self.firstContactStart()
            defer { self.firstContactFinish() }
            let miniplayer = env.auto.miniplayer
            let panel = miniplayer.panel
            let before = Self.ownWindowNumbers().subtracting([panel.windowNumber])
            // Asking again for the same video is a no-op for WebKit; the panel stays.
            _ = try? await self.evaluateJavaScript("(async () => { try { await document.getElementById('sp-video').requestPictureInPicture(); } catch (e) {} return 0; })()", in: env.videoWV)
            try await Task.sleep(for: .milliseconds(600))
            XCTAssertTrue(miniplayer.isPresented, "Asking again keeps the panel")
            // exitPictureInPicture from the page: the panel closes, the video is inline, playing.
            _ = try? await self.evaluateJavaScript("(async () => { try { await document.exitPictureInPicture(); } catch (e) {} return 0; })()", in: env.videoWV)
            let gone = await self.waitUntil(timeout: 6) { !panel.isVisible }
            XCTAssertTrue(gone, "document.exitPictureInPicture() closes the panel")
            XCTAssertNil(miniplayer.videoOnlySession)
            let inline = await self.waitUntilAsync(timeout: 5) { (try? await self.spikePlayback(env.videoWV))?.mode == "inline" }
            XCTAssertTrue(inline)
            XCTAssertEqual(Self.onScreen(Self.ownWindowNumbers().subtracting(before).subtracting([panel.windowNumber])), [])
            XCTAssertFalse(panel.cursorAutoHide.hidesCursor)
            XCTAssertFalse(panel.eventRouter.isInstalled)
        }
    }

    // MARK: - Technique A: interruption mid-enter, at the timeout, element changes

    /// The video tab navigated, reloaded or closed right as the pop-out starts, and timeouts around WebKit's own
    /// presentation time: the end state is consistent every time and no window ever appears.
    func testMiniplayerQAInterruptedAndTimedOutEnters() async throws {
        enum Interrupt: String, CaseIterable { case navigate, reload, closeTab, selectBack }
        for interrupt in Interrupt.allCases {
            try await scenario("QA A: \(interrupt.rawValue) mid-enter") {
                let env = try await self.videoOnlyStart(popOut: false)
                defer { AereSettings.shared.setAutoPictureInPicture(false) }
                let miniplayer = env.auto.miniplayer
                let panel = miniplayer.panel
                let swallowed0 = VideoOnlyPresentation.shared.swallowedPresentations
                env.browser.selectTab(id: env.other.id) // starts the pop-out
                switch interrupt {
                case .navigate:
                    _ = try? await self.evaluateJavaScript("location.href = '\(self.fixtureURL("/page-b").absoluteString)'; 0", in: env.wv)
                case .reload:
                    _ = try? await self.evaluateJavaScript("location.reload(); 0", in: env.wv)
                case .closeTab: env.browser.closeTab(id: env.tab.id)
                case .selectBack: env.browser.selectTab(id: env.tab.id)
                }
                try await Task.sleep(for: .milliseconds(2500))
                XCTAssertEqual(VideoOnlyPresentation.shared.swallowedPresentations, swallowed0, "Nothing unclaimed was presented")
                XCTAssertFalse(VideoOnlyPresentation.shared.hasPendingClaim, "No claim left pending")
                // Consistent: either shown (session or lens, video not in a system window) or not shown at all.
                if miniplayer.isPresented {
                    XCTAssertTrue(miniplayer.videoOnlySession != nil || miniplayer.presentation == .lens, "A shown miniplayer holds the video")
                } else {
                    XCTAssertFalse(panel.isVisible, "Not presented means the panel is gone (\(interrupt))")
                    XCTAssertNil(miniplayer.videoOnlySession)
                    XCTAssertNil(miniplayer.styleSheet)
                }
                XCTAssertEqual(Self.onScreen(Self.ownWindowNumbers().subtracting(env.windowsBefore).subtracting([panel.windowNumber])), [])
                XCTAssertFalse(NSApp.windows.contains { NSStringFromClass(type(of: $0)).contains("PIP") })
                XCTAssertFalse(panel.cursorAutoHide.hidesCursor)
                if interrupt != .closeTab, interrupt != .navigate {
                    let mode = (try? await self.spikePlayback(env.wv))?.mode ?? "gone"
                    XCTAssertTrue(["inline", "picture-in-picture"].contains(mode), "mode \(mode)")
                    if !miniplayer.isPresented { XCTAssertEqual(mode, "inline") }
                }
                env.auto.tearDownAll()
            }
        }

        // Timeouts around the time WebKit needs to present (typically tens of ms).
        for timeout in [0.02, 0.06, 0.12, 0.25, 0.5] {
            try await scenario("QA A: timeout \(timeout)") {
                MiniplayerController.videoOnlyTimeout = timeout
                let env = try await self.videoOnlyStart(popOut: false)
                defer { AereSettings.shared.setAutoPictureInPicture(false) }
                let miniplayer = env.auto.miniplayer
                let panel = miniplayer.panel
                let swallowed0 = VideoOnlyPresentation.shared.swallowedPresentations
                env.browser.selectTab(id: env.other.id)
                let shown = await self.waitUntil(timeout: 10) { miniplayer.isPresented }
                XCTAssertTrue(shown, "Shown either way (A or the fallback) at timeout \(timeout)")
                try await Task.sleep(for: .milliseconds(1800))
                let shared = VideoOnlyPresentation.shared
                print("MINIPLAYER-TIMEOUT \(timeout): presentation=\(miniplayer.presentation) fallback=\(miniplayer.lastFallbackReason ?? "-") claimed=\(shared.claimedPresentations) afterDeadline=\(shared.claimsPresentedAfterDeadline) late=\(shared.lateSwallowedPresentations) swallowed=\(shared.swallowedPresentations - swallowed0)")
                XCTAssertEqual(shared.swallowedPresentations, swallowed0, "Nothing unclaimed was presented")
                XCTAssertFalse(VideoOnlyPresentation.shared.hasPendingClaim)
                let wholes = [miniplayer.presentation == .videoOnly && miniplayer.videoOnlySession != nil,
                              miniplayer.presentation == .lens]
                XCTAssertEqual(wholes.filter { $0 }.count, 1, "Exactly one way of showing: \(miniplayer.presentation) fallback=\(miniplayer.lastFallbackReason ?? "-")")
                let mode = (try? await self.spikePlayback(env.wv))?.mode ?? "?"
                if miniplayer.presentation == .lens {
                    XCTAssertNotEqual(mode, "picture-in-picture", "The fallback leaves the video out of PiP (timeout \(timeout))")
                    XCTAssertNotNil(miniplayer.styleSheet)
                } else {
                    XCTAssertEqual(mode, "picture-in-picture")
                    XCTAssertNil(miniplayer.styleSheet)
                }
                XCTAssertEqual(Self.onScreen(Self.ownWindowNumbers().subtracting(env.windowsBefore).subtracting([panel.windowNumber])), [])
                miniplayer.returnToTab()
                let gone = await self.waitUntil(timeout: 6) { !panel.isVisible }
                XCTAssertTrue(gone)
                let inline = await self.waitUntilAsync(timeout: 5) { (try? await self.spikePlayback(env.wv))?.mode == "inline" }
                XCTAssertTrue(inline, "Inline after the return (timeout \(timeout))")
                XCTAssertNil(miniplayer.styleSheet, "No sheet left")
            }
        }
    }

    /// The video element is removed, its source changed or it is paused / ended while presented.
    func testMiniplayerQAVideoElementChangesWhilePresented() async throws {
        let changes: [(String, String)] = [
            ("removed", "document.getElementById('sp-video').remove(); 0"),
            ("src changed", "(() => { const v = document.getElementById('sp-video'); v.src = '/media/lens/clip-silent.mp4'; v.play().catch(() => {}); return 0; })()"),
            ("emptied", "(() => { const v = document.getElementById('sp-video'); v.removeAttribute('src'); v.load(); return 0; })()"),
            ("moved in the DOM", "(() => { document.body.appendChild(document.getElementById('sp-video')); return 0; })()"),
        ]
        for (name, script) in changes {
            try await scenario("QA A: video \(name) while presented") {
                let env = try await self.videoOnlyStart()
                defer { AereSettings.shared.setAutoPictureInPicture(false) }
                let miniplayer = env.auto.miniplayer
                let panel = miniplayer.panel
                _ = try? await self.evaluateJavaScript(script, in: env.wv)
                try await Task.sleep(for: .milliseconds(2500))
                if miniplayer.isPresented {
                    XCTAssertNotNil(miniplayer.videoOnlySession, "Still presented means a live session (\(name))")
                } else {
                    XCTAssertFalse(panel.isVisible, "The panel closed with the video (\(name))")
                    XCTAssertNil(miniplayer.videoOnlySession)
                }
                XCTAssertEqual(Self.onScreen(Self.ownWindowNumbers().subtracting(env.windowsBefore).subtracting([panel.windowNumber])), [])
                XCTAssertFalse(panel.cursorAutoHide.hidesCursor)
                // The miniplayer is usable again afterwards: leaving and coming back makes a new, consistent state.
                env.auto.tearDownAll()
                XCTAssertFalse(panel.isVisible)
                XCTAssertFalse(VideoOnlyPresentation.shared.hasPendingClaim)
            }
        }
    }

    /// Two videos on a page: the playing one is chosen; two windows pop their videos out in turn; an incognito window.
    func testMiniplayerQATwoVideosTwoWindowsAndIncognito() async throws {
        try await scenario("QA A: two videos on the page") {
            _ = self.relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
            self.registerVideoOnlySpikeRoutes()
            self.registerTwoVideoRoute()
            AutoPictureInPicture.useNativePiP = false
            AereSettings.shared.setAutoPictureInPicture(true)
            defer { AereSettings.shared.setAutoPictureInPicture(false) }
            let browser = try self.browser
            let auto = browser.autoPictureInPicture
            let before = Self.ownWindowNumbers()
            let tab = try await self.openTabAndWait(self.fixtureURL("/media/qa/two"))
            let wv = try self.webView(of: tab)
            _ = try await self.evaluateJavaScript("(() => { document.getElementById('v2').play().catch(() => {}); return 0; })()", in: wv)
            _ = await self.waitUntilAsync(timeout: 5) {
                ((try? await self.evaluateJavaScript("!document.getElementById('v2').paused", in: wv)) as? Bool) == true
            }
            _ = try await self.openTabAndWait(self.fixtureURL("/page-a"))
            let presented = await self.waitUntil(timeout: 10) { auto.miniplayer.isPresented }
            XCTAssertTrue(presented)
            let modes = try await self.evaluateJavaScript("[document.getElementById('v1').webkitPresentationMode, document.getElementById('v2').webkitPresentationMode].join()", in: wv) as? String
            print("QA-A two videos: presentation=\(auto.miniplayer.presentation) modes=\(modes ?? "?")")
            if auto.miniplayer.presentation == .videoOnly {
                XCTAssertEqual(modes, "inline,picture-in-picture", "The playing video is the one shown")
            }
            XCTAssertEqual(Self.onScreen(Self.ownWindowNumbers().subtracting(before).subtracting([auto.miniplayer.panel.windowNumber])), [])
            auto.miniplayer.returnToTab()
            _ = await self.waitUntil(timeout: 6) { !auto.miniplayer.panel.isVisible }
            let after = try await self.evaluateJavaScript("[document.getElementById('v1').webkitPresentationMode, document.getElementById('v2').webkitPresentationMode].join()", in: wv) as? String
            XCTAssertEqual(after, "inline,inline")
        }

        try await scenario("QA A: two windows pop out in turn") {
            let env = try await self.videoOnlyStart()
            defer { AereSettings.shared.setAutoPictureInPicture(false) }
            let other = try XCTUnwrap(AereAppController.shared.openBrowserWindow())
            defer { other.window?.close() }
            let secondTab = try await self.openTabIn(other, self.fixtureURL("/media/spike/overlay?silent=1"))
            let secondWV = try self.webView(of: secondTab)
            try await self.startSpikePlayback(secondTab, secondWV)
            _ = try await self.openTabIn(other, self.fixtureURL("/page-b"))
            let secondPresented = await self.waitUntil(timeout: 10) { other.autoPictureInPicture.miniplayer.isPresented }
            let firstStill = env.auto.miniplayer.isPresented
            print("QA-A two windows: first presented=\(firstStill) second presented=\(secondPresented)")
            XCTAssertTrue(secondPresented || other.autoPictureInPicture.miniplayer.presentation == .lens)
            let panels = [env.auto.miniplayer.panel.windowNumber, other.autoPictureInPicture.miniplayer.panel.windowNumber]
            XCTAssertEqual(Self.onScreen(Self.ownWindowNumbers().subtracting(env.windowsBefore).subtracting(panels)
                .subtracting(other.window.map { [$0.windowNumber] } ?? [])), [], "Only the two panels and the second browser window")
            XCTAssertFalse(NSApp.windows.contains { NSStringFromClass(type(of: $0)).contains("PIP") })
            env.auto.tearDownAll()
            other.autoPictureInPicture.tearDownAll()
            XCTAssertFalse(env.auto.miniplayer.panel.cursorAutoHide.hidesCursor)
            XCTAssertFalse(other.autoPictureInPicture.miniplayer.panel.cursorAutoHide.hidesCursor)
            let sink = try self.recordingSink()
            XCTAssertEqual(sink.hides, sink.shows)
        }

        try await scenario("QA A: incognito window") {
            _ = self.relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
            self.registerVideoOnlySpikeRoutes()
            AutoPictureInPicture.useNativePiP = false
            AereSettings.shared.setAutoPictureInPicture(true)
            defer { AereSettings.shared.setAutoPictureInPicture(false) }
            let incognito = AereAppController.shared.openIncognitoWindow()
            defer { incognito.window?.close() }
            let before = Self.ownWindowNumbers()
            let tab = try await self.openTabIn(incognito, self.fixtureURL("/media/spike/overlay"))
            let wv = try self.webView(of: tab)
            try await self.startSpikePlayback(tab, wv)
            _ = try await self.openTabIn(incognito, self.fixtureURL("/page-a"))
            let auto = incognito.autoPictureInPicture
            let presented = await self.waitUntil(timeout: 10) { auto.miniplayer.isPresented }
            XCTAssertTrue(presented, "Incognito pops out too")
            print("QA-A incognito presentation=\(auto.miniplayer.presentation) fallback=\(auto.miniplayer.lastFallbackReason ?? "-")")
            XCTAssertEqual(Self.onScreen(Self.ownWindowNumbers().subtracting(before).subtracting([auto.miniplayer.panel.windowNumber])), [])
            auto.miniplayer.returnToTab()
            let gone = await self.waitUntil(timeout: 6) { !auto.miniplayer.panel.isVisible }
            XCTAssertTrue(gone)
            let inline = await self.waitUntilAsync(timeout: 5) { (try? await self.spikePlayback(wv))?.mode == "inline" }
            XCTAssertTrue(inline)
        }
    }

    // MARK: - Fallback B exactness

    /// With A unavailable the style sheet comes off exactly on every way out, and every element's computed
    /// visibility is the original.
    func testMiniplayerQAFallbackStyleSheetLeavesNothingOnEveryExit() async throws {
        enum Exit: String, CaseIterable { case backToTab, close, navigated, tabClosed, windowClosed, teardown, replaced, popRepeatedly }
        for exit in Exit.allCases {
            try await scenario("QA B: \(exit.rawValue)") {
                let window = self.relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
                self.registerVideoOnlySpikeRoutes()
                self.forceMiniplayerFallback()
                AutoPictureInPicture.useNativePiP = false
                AereSettings.shared.setAutoPictureInPicture(true)
                defer { AereSettings.shared.setAutoPictureInPicture(false) }
                let browser = try self.browser
                let auto = browser.autoPictureInPicture
                let tab = try await self.openTabAndWait(self.fixtureURL("/media/spike/overlay"))
                let wv = try self.webView(of: tab)
                try await self.startSpikePlayback(tab, wv)
                try await self.openSuggestions(wv)
                let visibilities = try await self.evaluateJavaScript("__sp.visibilities()", in: wv) as? String ?? ""
                let other = try await self.openTabAndWait(self.fixtureURL("/page-a"))
                let presented = await self.waitUntil(timeout: 10) { auto.miniplayer.isPresented && auto.miniplayer.panel.cropRect != nil }
                XCTAssertTrue(presented)
                XCTAssertEqual(auto.miniplayer.presentation, .lens)
                let sheeted = await self.waitUntilAsync(timeout: 3) {
                    ((try? await self.evaluateJavaScript("getComputedStyle(document.getElementById('overlay')).visibility", in: wv)) as? String) == "hidden"
                }
                XCTAssertTrue(sheeted, "The sheet is on")
                switch exit {
                case .backToTab: auto.miniplayer.returnToTab()
                case .close: auto.miniplayer.closeKeepingAudio()
                case .navigated:
                    _ = try? await self.evaluateJavaScript("location.reload(); 0", in: wv)
                case .tabClosed: browser.closeTab(id: tab.id)
                case .windowClosed: window.close()
                case .teardown: auto.tearDownAll()
                case .replaced:
                    let second = try await self.openTabAndWait(self.fixtureURL("/media/spike/overlay?silent=1"))
                    try await self.startSpikePlayback(second, try self.webView(of: second))
                    browser.selectTab(id: other.id)
                    _ = await self.waitUntil(timeout: 8) { auto.miniplayer.hostedItemID == second.id }
                case .popRepeatedly:
                    for _ in 0..<6 {
                        browser.selectTab(id: tab.id)
                        _ = await self.waitUntil(timeout: 5) { !auto.miniplayer.isPresented }
                        browser.selectTab(id: other.id)
                        _ = await self.waitUntil(timeout: 8) { auto.miniplayer.isPresented }
                    }
                    auto.miniplayer.returnToTab()
                }
                try await Task.sleep(for: .milliseconds(800))
                if exit == .replaced {
                    XCTAssertNotNil(auto.miniplayer.styleSheet, "The replacement video has its own sheet")
                    // The first page is out of the sheet now (hidden: its own visibility transition can't finish, QA-c).
                    let controller = wv.configuration.userContentController
                    if controller.responds(to: NSSelectorFromString("_userStyleSheets")) {
                        let sheets = controller.value(forKey: "_userStyleSheets") as? [Any] ?? []
                        XCTAssertEqual(sheets.count, 0, "The replaced page has no user style sheet left")
                    }
                    auto.tearDownAll()
                    return
                }
                XCTAssertNil(auto.miniplayer.styleSheet, "No style sheet held (\(exit))")
                if exit != .tabClosed, exit != .windowClosed {
                    if exit == .close || exit == .teardown {
                        // The page is hidden (no window, no frames): its own `transition: visibility` can't finish
                        // until it is shown again (QA-b). Showing it must bring every element back.
                        browser.selectTab(id: tab.id)
                    }
                    let restored = await self.waitUntilAsync(timeout: 4) {
                        let now = try? await self.evaluateJavaScript("__sp.visibilities()", in: wv) as? String
                        return now == visibilities || (exit == .navigated && now?.contains("h") == false)
                    }
                    if !restored {
                        let now = try await self.evaluateJavaScript("__sp.visibilities()", in: wv) as? String ?? ""
                        let diff = try await self.evaluateJavaScript("Array.from(document.querySelectorAll('*')).map((el, i) => [i, el.id || el.nodeName, getComputedStyle(el).visibility]).filter(x => x[2] !== 'visible').map(x => x.join(':')).join(',')", in: wv) as? String ?? ""
                        print("QA-B mismatch (\(exit)): before=\(visibilities) now=\(now) hidden-now=\(diff) window=\(String(describing: wv.window)) loading=\(wv.isLoading)")
                    }
                    XCTAssertTrue(restored, "Every element's computed visibility is back (\(exit))")
                    // No user style sheet anywhere on the web view.
                    let controller = wv.configuration.userContentController
                    if controller.responds(to: NSSelectorFromString("_userStyleSheets")) {
                        let sheets = controller.value(forKey: "_userStyleSheets") as? [Any] ?? []
                        XCTAssertEqual(sheets.count, 0, "No user style sheet left on the web view (\(exit))")
                    }
                }
            }
        }
    }

    // MARK: - Helpers

    /// The page's web process has caught up with a window move once it answers a scroll outside the panel; retried
    /// (a loaded machine can take a few turns).
    func primePageWheel(_ env: FirstContactEnv, outside: NSPoint) async -> Bool {
        for attempt in 0..<4 {
            if attempt > 0 {
                print("MINIPLAYER-PRIME retry \(attempt): consumed=\(env.auto.miniplayer.panel.eventRouter.consumedEvents) window=\(env.window.frame) key=\(env.window.isKeyWindow)")
            }
            guard let primed = try? await routingPageState(env.pageWV) else { return false }
            var t = ProcessInfo.processInfo.systemUptime
            for (dy, phase) in [(Int32(0), MiniplayerTestEvents.Phase.began), (-10, .changed), (0, .ended)] {
                t += 0.012
                if let e = MiniplayerTestEvents.scroll(at: outside, to: env.window, dx: 0, dy: dy, phase: phase, timestamp: t) { NSApp.sendEvent(e) }
            }
            if await waitUntilAsync(timeout: 2.5, condition: { ((try? await self.routingPageState(env.pageWV))?.wheel ?? 0) > primed.wheel }) {
                return true
            }
        }
        return false
    }

    func registerTwoVideoRoute() {
        fixtureServer.registerRoute("/media/qa/two") { _ in
            .html("""
            <!doctype html><html><head><meta charset="utf-8"><title>Two Videos</title>
            <style>body{margin:0} video{display:block;width:320px;height:180px;background:#000}</style></head><body>
            <video id="v1" src="/media/lens/clip-silent.mp4" playsinline loop muted></video>
            <video id="v2" src="/media/lens/clip.mp4" playsinline loop></video>
            </body></html>
            """)
        }
    }

    /// Opens a tab in `window` and waits for its title.
    func openTabIn(_ window: BrowserWindowController, _ url: URL) async throws -> BrowserTabHandle {
        let tab = window.openTab(url: url)
        let loaded = await waitUntil(timeout: 10) { !tab.state.isLoading && tab.state.url != nil && !tab.state.title.isEmpty }
        XCTAssertTrue(loaded, "Loaded \(url)")
        return tab
    }

    /// `videoOnlyStart`, optionally stopping before the pop-out (the caller leaves the tab).
    func videoOnlyStart(popOut: Bool) async throws -> VideoOnlyEnv {
        if popOut { return try await videoOnlyStart() }
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        registerVideoOnlySpikeRoutes()
        AutoPictureInPicture.useNativePiP = false
        AereSettings.shared.setAutoPictureInPicture(true)
        let browser = try browser
        let auto = browser.autoPictureInPicture
        let windowsBefore = Self.ownWindowNumbers()
        let other = try await openTabAndWait(fixtureURL("/page-a"))
        let tab = try await openTabAndWait(fixtureURL("/media/spike/overlay"))
        let wv = try webView(of: tab)
        try await startSpikePlayback(tab, wv)
        try await openSuggestions(wv)
        let geometry = try await spikeGeometry(wv)
        XCTAssertEqual(browser.selectedTabID, tab.id)
        return VideoOnlyEnv(window: window, browser: browser, auto: auto, tab: tab, wv: wv, other: other, geometry: geometry,
                            windowsBefore: windowsBefore)
    }
}
