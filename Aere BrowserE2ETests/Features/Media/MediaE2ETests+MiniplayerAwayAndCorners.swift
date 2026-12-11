//
//  MediaE2ETests+MiniplayerAwayAndCorners.swift
//  Aere BrowserE2ETests
//
//  (2026-12-11, owner's report) (#1600) A playing video pops into the miniplayer when its window leaves the screen
//  (another macOS Space or minimized), not only on a tab switch, and goes back into the page when the window
//  returns. (#1601) The miniplayer resizes by dragging any of its corners (real mouse events through the panel).
//  The real Space switch is simulated with `BrowserWindowController.awayFromScreenOverride`: tests never move windows
//  between the owner's Spaces.
//

@testable import Aere_Browser
import AppKit
import Foundation
import WebKit
import XCTest

@MainActor
extension MediaE2ETests {
    func testMiniplayerOpensWhenTheWindowLeavesTheScreenAndResizesFromItsCorners() async throws {
        try await scenario("Window leaves the screen with its video tab selected: the video pops out, and back in on return (#1600)") {
            let env = try await self.firstContactStart()
            defer {
                BrowserWindowController.awayFromScreenOverride = [:]
                self.firstContactFinish()
            }
            let browser = env.browser
            let miniplayer = env.auto.miniplayer
            // Back to the video's tab: the miniplayer goes away and the page shows the video again.
            browser.jumpToTab(id: env.video.id)
            let back = await self.waitUntil(timeout: 8) { !miniplayer.isPresented && env.videoWV.window === env.window }
            XCTAssertTrue(back, "Selecting the video's tab puts the video back in the page")
            XCTAssertFalse(browser.isAwayFromScreen)

            // The window moves to another desktop (as macOS reports it): the selected tab's video pops out.
            BrowserWindowController.awayFromScreenOverride[ObjectIdentifier(browser)] = true
            browser.screenPresenceMayHaveChanged()
            XCTAssertTrue(browser.isAwayFromScreen)
            let popped = await self.waitUntil(timeout: 8) { miniplayer.isPresented && miniplayer.hostedItemID == env.video.id }
            XCTAssertTrue(popped, "Leaving the screen with a playing video opens the miniplayer")
            XCTAssertFalse(env.videoWV.superview is TabPaneView && env.videoWV.window === env.window,
                           "The card let go of the page so the miniplayer could take its video")
            XCTAssertEqual(browser.selectedTabID, env.video.id, "The selection doesn't change")
            let playing = try await self.spikePlayback(env.videoWV)
            XCTAssertFalse(playing.paused, "The video keeps playing: \(playing)")

            // Back on screen: the miniplayer closes and the page shows the video again, still playing.
            BrowserWindowController.awayFromScreenOverride[ObjectIdentifier(browser)] = false
            browser.screenPresenceMayHaveChanged()
            let returned = await self.waitUntil(timeout: 8) { !miniplayer.isPresented && env.videoWV.window === env.window }
            print("MINIPLAYER-AWAY return presented=\(miniplayer.isPresented) hosted=\(String(describing: miniplayer.hostedItemID)) window=\(String(describing: env.videoWV.window)) superview=\(String(describing: env.videoWV.superview)) popped=\(env.auto.poppedOut)")
            XCTAssertTrue(returned, "Coming back puts the video back in the page")
            let after = try await self.spikePlayback(env.videoWV)
            XCTAssertFalse(after.paused, "Still playing after the return: \(after)")

            // A paused video stays in the page when the window leaves.
            _ = try await self.evaluateJavaScript("document.getElementById('sp-video').pause(); 0", in: env.videoWV)
            _ = await self.waitUntil(timeout: 4) { (env.video as? WebKitTab)?.state.media?.isPlaying == false }
            env.window.makeFirstResponder(env.videoWV)
            let paneBefore = env.videoWV.superview
            BrowserWindowController.awayFromScreenOverride[ObjectIdentifier(browser)] = true
            browser.screenPresenceMayHaveChanged()
            try await Task.sleep(for: .milliseconds(600))
            XCTAssertFalse(miniplayer.isPresented, "Nothing pops out for a paused video")
            XCTAssertTrue(env.videoWV.window === env.window, "…and the page stays in the card")
            BrowserWindowController.awayFromScreenOverride[ObjectIdentifier(browser)] = false
            browser.screenPresenceMayHaveChanged()
            // (Review) Coming back after nothing popped out leaves the page alone: not reparented, keeps the focus.
            XCTAssertTrue(env.videoWV.superview === paneBefore, "The page isn't reparented on return")
            XCTAssertTrue(env.window.firstResponder === env.videoWV, "The page keeps the keyboard focus on return")
        }

        try await scenario("Dragging a corner resizes the miniplayer; the opposite corner stays put (#1601)") {
            let env = try await self.firstContactStart()
            defer { self.firstContactFinish() }
            let panel = env.auto.miniplayer.panel
            let hud = panel.hudContainer
            panel.layoutIfNeeded()
            let card0 = try XCTUnwrap(panel.cardRectOnScreen)
            let aspect0 = card0.width / card0.height
            let grab = MiniplayerHUDView.cornerGrabSize

            // Top-left corner (the panel is docked bottom-right): drag up-left grows it, bottom-right stays put.
            let topLeft = NSPoint(x: card0.minX + grab / 2, y: card0.maxY - grab / 2)
            XCTAssertEqual(hud.resizeCorner(at: hud.convert(panel.convertPoint(fromScreen: topLeft), from: nil)), .topLeft)
            self.screenDrag(from: topLeft, to: NSPoint(x: topLeft.x - 80, y: topLeft.y + 45), in: panel)
            try await Task.sleep(for: .milliseconds(300))
            let card1 = try XCTUnwrap(panel.cardRectOnScreen)
            print("MINIPLAYER-CORNER top-left drag \(Int(card0.width))×\(Int(card0.height)) → \(Int(card1.width))×\(Int(card1.height))")
            XCTAssertGreaterThan(card1.width, card0.width + 60, "Dragging the top-left corner outwards grows the card")
            XCTAssertEqual(card1.maxX, card0.maxX, accuracy: 1, "The right edge stays put")
            XCTAssertEqual(card1.minY, card0.minY, accuracy: 1, "The bottom edge stays put")
            XCTAssertEqual(card1.width / card1.height, aspect0, accuracy: 0.02, "The video keeps its aspect ratio")
            XCTAssertFalse(panel.isCornerResizing)
            XCTAssertEqual(panel.dockedCorner, .bottomRight, "Still docked in its corner")

            // Bottom-left corner inwards shrinks it, never below the minimum.
            let bottomLeft = NSPoint(x: card1.minX + grab / 2, y: card1.minY + grab / 2)
            XCTAssertEqual(hud.resizeCorner(at: hud.convert(panel.convertPoint(fromScreen: bottomLeft), from: nil)), .bottomLeft)
            // Toward the fixed (top-right) corner: as small as it goes.
            self.screenDrag(from: bottomLeft, to: NSPoint(x: card1.maxX - 20, y: card1.maxY - 20), in: panel)
            try await Task.sleep(for: .milliseconds(500))
            let card2 = try XCTUnwrap(panel.cardRectOnScreen)
            XCTAssertEqual(card2.width, MiniplayerResizeMath.minViewportWidth, accuracy: 1, "Shrinks to the minimum, no further")

            // A press in the middle still moves (drags) the panel; it doesn't resize.
            let mid = panel.convertPoint(fromScreen: NSPoint(x: card2.midX, y: card2.midY))
            XCTAssertNil(hud.resizeCorner(at: hud.convert(mid, from: nil)))
            // The corner wins over the close button's neighbourhood but never over the button itself.
            let close = panel.closeButton
            let closeCenter = close.convert(NSPoint(x: close.bounds.midX, y: close.bounds.midY), to: nil)
            XCTAssertNil(hud.resizeCorner(at: hud.convert(closeCenter, from: nil)), "The close button stays pressable")
        }

        try await scenario("A pinch read from raw trackpad touches resizes the miniplayer while another app is in front (#1603)") {
            let env = try await self.firstContactStart()
            defer { self.firstContactFinish() }
            let panel = env.auto.miniplayer.panel
            panel.layoutIfNeeded()
            let card0 = try XCTUnwrap(panel.cardRectOnScreen)
            let anchor = NSPoint(x: card0.midX, y: card0.midY)
            var width0 = panel.cardView.viewportContainer.bounds.width

            // A two-finger pan: the distance stays within the threshold, nothing resizes.
            for d in [40.0, 41.0, 39.5, 40.5, 41.5] { panel.touchPinchUpdate(distance: d, anchorInScreen: anchor) }
            XCTAssertFalse(panel.isTouchPinching, "A pan with steady finger spacing is not a pinch")
            XCTAssertEqual(panel.cardView.viewportContainer.bounds.width, width0, accuracy: 0.5)
            panel.touchPinchUpdate(distance: nil, anchorInScreen: anchor)

            // (Review) A pan whose fingers drift 12 % apart while their midpoint travels further is still a pan.
            for (d, x) in [(30.0, 100.0), (31.0, 110.0), (32.5, 120.0), (33.6, 130.0)] {
                panel.touchPinchUpdate(distance: d, centre: CGPoint(x: x, y: 80), anchorInScreen: anchor)
            }
            XCTAssertFalse(panel.isTouchPinching, "Spacing drift during a pan doesn't start a resize")
            XCTAssertEqual(panel.cardView.viewportContainer.bounds.width, width0, accuracy: 0.5)
            panel.touchPinchUpdate(distance: nil, anchorInScreen: anchor)

            // (Review) A pinch whose last touches never arrive ends by itself.
            for d in [35.0, 40.0, 45.0] { panel.touchPinchUpdate(distance: d, anchorInScreen: anchor) }
            XCTAssertTrue(panel.isTouchPinching)
            let ended = await self.waitUntil(timeout: 3) { !panel.hasTouchPinch && !panel.isPinching }
            XCTAssertTrue(ended, "A pinch with no more touches ends after \(MiniplayerPanel.touchPinchSilence) s")
            let widthAfterSilence = panel.cardView.viewportContainer.bounds.width

            width0 = widthAfterSilence
            // Spreading the fingers (the distances a real trackpad reported over the probe panel): the card grows by the same factor.
            for d in [35.0, 35.0, 37.0, 39.5, 42.9, 47.1, 55.5, 61.8] { panel.touchPinchUpdate(distance: d, anchorInScreen: anchor) }
            XCTAssertTrue(panel.isTouchPinching)
            let width1 = panel.cardView.viewportContainer.bounds.width
            // The pinch starts at 39.5 (first reading past 3 pt); (#1607) width × e^((61.8 − 39.5) / 80) ≈ 1.32.
            XCTAssertEqual(width1 / width0, exp((61.8 - 39.5) / Double(MiniplayerPanel.touchPinchPointsPerE)), accuracy: 0.03,
                           "The card follows the fingers' spread")
            panel.touchPinchUpdate(distance: nil, anchorInScreen: anchor)
            XCTAssertFalse(panel.isTouchPinching)
            XCTAssertFalse(panel.isPinching, "Lifting the fingers ends the pinch")

            // Pinching in shrinks it, never below the minimum.
            for d in [200.0, 180.0, 120.0, 60.0, 20.0] { panel.touchPinchUpdate(distance: d, anchorInScreen: anchor) }
            panel.touchPinchUpdate(distance: nil, anchorInScreen: anchor)
            XCTAssertEqual(panel.cardView.viewportContainer.bounds.width, MiniplayerResizeMath.minViewportWidth, accuracy: 1)
            print("MINIPLAYER-TOUCH-PINCH \(Int(width0)) → \(Int(width1)) → \(Int(panel.cardView.viewportContainer.bounds.width))")

        }
    }

    /// (#1607, owner 2026-12-11: "only works to increase the size … very rigid, not fluid like Arc's") A pinch moves
    /// the size continuously both ways: many small steps give many small changes, no jump at the start, shrinking
    /// reaches the minimum, and turning back at a limit resizes on the very next event. Driven through the real entry
    /// points: `.magnify` events sent to the panel (what AppKit does once the window server addressed the pinch to
    /// it) and the raw-touch reading with the spacings a real trackpad reported (wide fingers pinching in).
    func testMiniplayerPinchFollowsTheFingersBothWays() async throws {
        @MainActor func widths(_ panel: MiniplayerPanel) -> CGFloat { panel.cardView.viewportContainer.bounds.width }
        /// Every step moved the width the expected way by a small amount (no stall, no jump).
        func checkSteps(_ ws: [CGFloat], shrinking: Bool, maxStepFraction: CGFloat, _ label: String,
                        file: StaticString = #filePath, line: UInt = #line) {
            for (a, b) in zip(ws, ws.dropFirst()) {
                if shrinking { XCTAssertLessThan(b, a, "\(label): every step shrinks (\(a) → \(b))", file: file, line: line) }
                else { XCTAssertGreaterThan(b, a, "\(label): every step grows (\(a) → \(b))", file: file, line: line) }
                XCTAssertLessThan(abs(b - a), a * maxStepFraction, "\(label): no jump (\(a) → \(b))", file: file, line: line)
            }
        }

        try await scenario("Magnify: a slow pinch in shrinks step by step to the minimum, turns back at once, and a slow spread adds up exactly (#1607)") {
            let env = try await self.firstContactStart()
            defer { self.firstContactFinish(); MiniplayerPointer.resetForTests() }
            let panel = env.auto.miniplayer.panel
            panel.resizeViewport(width: 400) // the panel outlives a scenario: start from a known size
            panel.layoutIfNeeded()
            let card = try XCTUnwrap(panel.cardRectOnScreen)
            let over = NSPoint(x: card.midX, y: card.midY)
            MiniplayerPointer.locationProvider = { over }
            @MainActor func send(_ amount: Double, _ phase: MiniplayerTestEvents.Phase) {
                guard let e = MiniplayerTestEvents.magnify(amount, phase: phase, at: over, to: panel) else {
                    XCTFail("magnify event"); return
                }
                panel.sendEvent(e)
            }
            let w0 = widths(panel)
            XCTAssertGreaterThan(w0, MiniplayerResizeMath.minViewportWidth + 60, "Room to shrink")

            // Pinch in: 1 % per event, as a slow real pinch reports it.
            send(0, .began)
            XCTAssertEqual(widths(panel), w0, accuracy: 0.01, "The pinch's first event doesn't move the size")
            var shrinking = [w0]
            for _ in 0..<20 { send(-0.01, .changed); shrinking.append(widths(panel)) }
            checkSteps(shrinking, shrinking: true, maxStepFraction: 0.02, "magnify in")
            XCTAssertEqual(shrinking.last!, w0 * pow(0.99, 20), accuracy: 1, "Width = start × the product of the magnifications")
            // Keep going past the minimum, then turn back: the first spread event grows it.
            for _ in 0..<80 { send(-0.01, .changed) }
            XCTAssertEqual(widths(panel), MiniplayerResizeMath.minViewportWidth, accuracy: 0.5, "Shrinks to the minimum")
            send(0.01, .changed)
            XCTAssertGreaterThan(widths(panel), MiniplayerResizeMath.minViewportWidth + 1, "Turning back at the minimum grows at once")
            send(0, .ended)
            XCTAssertFalse(panel.isPinching)

            // A very slow spread: 200 events of 0.1 % (≈ 0.3 pt each) still add up to the whole magnification.
            let w1 = widths(panel)
            send(0, .began)
            var growing = [w1]
            for _ in 0..<200 { send(0.001, .changed); growing.append(widths(panel)) }
            send(0, .ended)
            // AppKit keeps window frames on whole points, so a 0.3 pt step can leave the width where it was: the
            // width never goes back, never jumps, and moves on about every 4 events (≈ 48 pt in whole points).
            for (a, b) in zip(growing, growing.dropFirst()) {
                XCTAssertGreaterThanOrEqual(b, a, "slow magnify out never goes back (\(a) → \(b))")
                XCTAssertLessThanOrEqual(b - a, 1.5, "slow magnify out: no jump (\(a) → \(b))")
            }
            XCTAssertGreaterThan(Set(growing).count, 40, "The width moved on through the whole slow spread")
            XCTAssertEqual(widths(panel), w1 * pow(1.001, 200), accuracy: 1, "No small step is lost")
            print("MINIPLAYER-PINCH-MAGNIFY \(Int(w0)) → \(Int(shrinking.last!)) → min → \(Int(w1)) → \(Int(widths(panel)))")
        }

        try await scenario("Raw touches: wide fingers pinching in shrink at once and smoothly; spreading grows by the same travel (#1607)") {
            let env = try await self.firstContactStart()
            defer { self.firstContactFinish() }
            let panel = env.auto.miniplayer.panel
            panel.resizeViewport(width: 400) // the panel outlives a scenario: start from a known size
            panel.layoutIfNeeded()
            let card = try XCTUnwrap(panel.cardRectOnScreen)
            let anchor = NSPoint(x: card.midX, y: card.midY)
            let w0 = widths(panel)

            // The probe's real pinch in (201 → 193 pt in the 0.1–0.3 s macOS sends from the background): it must resize.
            for d in [201.0, 200.5, 199.0, 197.5] { panel.touchPinchUpdate(distance: d, anchorInScreen: anchor) }
            XCTAssertTrue(panel.isTouchPinching, "A 3.5 pt pinch in starts the pinch")
            XCTAssertEqual(widths(panel), w0, accuracy: 0.01, "No jump when it starts")
            var shrinking = [w0]
            for d in stride(from: 196.5, through: 160.5, by: -1.0) {
                panel.touchPinchUpdate(distance: d, anchorInScreen: anchor); shrinking.append(widths(panel))
            }
            checkSteps(shrinking, shrinking: true, maxStepFraction: 0.02, "touches in")
            XCTAssertEqual(shrinking.last!, w0 * exp((160.5 - 197.5) / Double(MiniplayerPanel.touchPinchPointsPerE)), accuracy: 1)
            // On to the minimum, past it, and back out: the first reading wider than the last one grows it.
            for d in stride(from: 159.5, through: 60.5, by: -1.0) { panel.touchPinchUpdate(distance: d, anchorInScreen: anchor) }
            XCTAssertEqual(widths(panel), MiniplayerResizeMath.minViewportWidth, accuracy: 0.5, "Shrinks to the minimum")
            var growing = [widths(panel)]
            for d in stride(from: 61.5, through: 101.5, by: 1.0) {
                panel.touchPinchUpdate(distance: d, anchorInScreen: anchor); growing.append(widths(panel))
            }
            checkSteps(growing, shrinking: false, maxStepFraction: 0.02, "touches out after the minimum")
            XCTAssertEqual(growing.last!, MiniplayerResizeMath.minViewportWidth * exp((101.5 - 60.5) / Double(MiniplayerPanel.touchPinchPointsPerE)),
                           accuracy: 1, "Growing starts from the minimum, no overshoot to unwind")
            panel.touchPinchUpdate(distance: nil, anchorInScreen: anchor)
            XCTAssertFalse(panel.isPinching)

            // A pinch whose lift never arrived, then two new fingers placed wide apart within the silence: a new
            // pinch measured from the new fingers, never from the old ones' spacing (that flung the card to its maximum).
            let w2 = widths(panel)
            let first: Set<AnyHashable> = [AnyHashable("a"), AnyHashable("b")]
            for d in [40.0, 45.0, 50.0] { panel.touchPinchUpdate(distance: d, touchIDs: first, anchorInScreen: anchor) }
            XCTAssertTrue(panel.isTouchPinching)
            let w3 = widths(panel)
            XCTAssertGreaterThan(w3, w2)
            let second: Set<AnyHashable> = [AnyHashable("c"), AnyHashable("d")]
            panel.touchPinchUpdate(distance: 200, touchIDs: second, anchorInScreen: anchor)
            XCTAssertFalse(panel.isTouchPinching, "New fingers start a new reading")
            XCTAssertEqual(widths(panel), w3, accuracy: 0.5, "…and the card doesn't jump")
            panel.touchPinchUpdate(distance: 190, touchIDs: second, anchorInScreen: anchor)
            panel.touchPinchUpdate(distance: 185, touchIDs: second, anchorInScreen: anchor)
            XCTAssertLessThan(widths(panel), w3, "The new fingers pinching in shrink it")
            panel.touchPinchUpdate(distance: nil, anchorInScreen: anchor)

            // A pan (midpoint travels, spacing drifts) and then, without lifting, a pinch: it resizes from there.
            let w4 = widths(panel)
            for (d, x) in [(60.0, 100.0), (61.0, 120.0), (62.0, 140.0), (62.5, 160.0)] {
                panel.touchPinchUpdate(distance: d, centre: CGPoint(x: x, y: 80), anchorInScreen: anchor)
            }
            XCTAssertFalse(panel.isTouchPinching, "The pan is not a pinch")
            XCTAssertEqual(widths(panel), w4, accuracy: 0.5)
            for d in [67.0, 72.0, 77.0] { panel.touchPinchUpdate(distance: d, centre: CGPoint(x: 160, y: 80), anchorInScreen: anchor) }
            XCTAssertTrue(panel.isTouchPinching, "A pinch after a pan still starts")
            XCTAssertGreaterThan(widths(panel), w4 + 5)
            panel.touchPinchUpdate(distance: nil, anchorInScreen: anchor)
            print("MINIPLAYER-PINCH-TOUCHES \(Int(w0)) → \(Int(shrinking.last!)) → min → \(Int(growing.last!))")
        }
    }

    /// A real mouse drag given in SCREEN points: each event's window location is computed from the panel's frame at
    /// that moment (the panel moves under a corner drag, as it does under a real pointer).
    func screenDrag(from start: NSPoint, to end: NSPoint, steps: Int = 10, in window: NSWindow) {
        window.layoutIfNeeded()
        let uptime = ProcessInfo.processInfo.systemUptime
        func send(_ type: NSEvent.EventType, _ screen: NSPoint, _ offset: Double) {
            if let event = NSEvent.mouseEvent(with: type, location: window.convertPoint(fromScreen: screen), modifierFlags: [],
                                              timestamp: uptime + offset, windowNumber: window.windowNumber, context: nil,
                                              eventNumber: 1, clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1) {
                window.sendEvent(event)
            }
        }
        send(.leftMouseDown, start, 0)
        for step in 1...steps {
            let t = CGFloat(step) / CGFloat(steps)
            send(.leftMouseDragged, NSPoint(x: start.x + (end.x - start.x) * t, y: start.y + (end.y - start.y) * t),
                 0.01 * Double(step))
        }
        send(.leftMouseUp, end, 0.01 * Double(steps + 1))
    }
}
