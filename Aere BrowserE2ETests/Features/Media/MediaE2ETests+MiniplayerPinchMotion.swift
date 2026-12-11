//
//  MediaE2ETests+MiniplayerPinchMotion.swift
//  Aere BrowserE2ETests
//
//  (#1608, owner 2026-12-11) The miniplayer pinch's motion: a rubber band past the smallest / largest size that
//  settles back when the pinch ends, a coast when the touches stop mid-move (macOS takes a background pinch away
//  0.1–0.3 s in), a short pan just before a pinch given back without a size jump, and raw touches ignored while
//  Aere is active. Driven through the real entry points (`.magnify` events sent to the panel, `touchPinchUpdate` =
//  the raw-touch handler's input, the gap timer's `touchesStopped`), with the motion on a held clock
//  (`MiniplayerPanel.pinchMotionUnderTests` + `advancePinchMotion(by:)`).
//

@testable import Aere_Browser
import AppKit
import Foundation
import XCTest

@MainActor
extension MediaE2ETests {
    func testMiniplayerPinchRubberBandCoastPanGiveBackAndActiveApp() async throws {
        @MainActor func width(_ panel: MiniplayerPanel) -> CGFloat { panel.cardView.viewportContainer.bounds.width }
        let minWidth = MiniplayerResizeMath.minViewportWidth

        try await scenario("Past the minimum the card rubber-bands, turns back at once, and settles to the limit when the pinch ends (#1608)") {
            let env = try await self.firstContactStart()
            MiniplayerPanel.pinchMotionUnderTests = true
            defer { MiniplayerPanel.pinchMotionUnderTests = false; self.firstContactFinish(); MiniplayerPointer.resetForTests() }
            let panel = env.auto.miniplayer.panel
            panel.resizeViewport(width: 300)
            panel.layoutIfNeeded()
            let card = try XCTUnwrap(panel.cardRectOnScreen)
            let over = NSPoint(x: card.midX, y: card.midY)
            MiniplayerPointer.locationProvider = { over }
            @MainActor func send(_ amount: Double, _ phase: MiniplayerTestEvents.Phase) {
                guard let e = MiniplayerTestEvents.magnify(amount, phase: phase, at: over, to: panel) else { XCTFail("magnify"); return }
                panel.sendEvent(e)
            }
            send(0, .began)
            var widths = [width(panel)]
            for _ in 0..<20 { send(-0.05, .changed); widths.append(width(panel)) }
            let deepest = widths.last!
            XCTAssertLessThan(deepest, minWidth - 5, "The card goes a little past its smallest size")
            XCTAssertGreaterThan(deepest, minWidth - minWidth * MiniplayerResizeMath.bandBelowFraction, "…but never a band length past it")
            for (a, b) in zip(widths, widths.dropFirst()) { XCTAssertLessThanOrEqual(b, a + 0.01, "Shrinking never grows back (\(a) → \(b))") }
            // Further pinching in moves the card less and less (the band stiffens).
            let stepNearLimit = widths[widths.firstIndex { $0 < minWidth }! + 1] - widths[widths.firstIndex { $0 < minWidth }!]
            XCTAssertLessThan(abs(deepest - widths[widths.count - 2]), abs(stepNearLimit) + 0.01)
            // Turning back inside the band grows it on the next event.
            send(0.01, .changed)
            XCTAssertGreaterThan(width(panel), deepest + 0.4, "Turning back moves the card at once")
            send(-0.03, .changed)
            let released = width(panel)
            XCTAssertLessThan(released, minWidth - 1)
            send(0, .ended)
            XCTAssertFalse(panel.isPinching)
            XCTAssertTrue(panel.isPinchMotionRunning, "The pinch ended past the limit: the card settles")
            XCTAssertEqual(panel.pinchMotion?.isSettle, true)
            XCTAssertEqual(width(panel), released, accuracy: 0.5, "The settle starts where the fingers left it (no jump)")
            panel.advancePinchMotion(by: AereMotion.Timing.miniplayerPinchSettle / 3)
            let mid = width(panel)
            XCTAssertGreaterThan(mid, released, "Settling moves toward the limit…")
            XCTAssertLessThanOrEqual(mid, minWidth + 0.5, "…without passing it")
            panel.advancePinchMotion(by: AereMotion.Timing.miniplayerPinchSettle)
            XCTAssertFalse(panel.isPinchMotionRunning)
            XCTAssertEqual(width(panel), minWidth, accuracy: 0.5, "It comes to rest at the smallest size")
            print("MINIPLAYER-PINCH-BAND deepest \(deepest) released \(released) mid \(mid) rest \(width(panel))")

            // Past the largest size with raw touches: the same, at the top.
            let maxWidth = MiniplayerResizeMath.maxViewportWidth(aspectRatio: panel.videoAspectRatio, visibleFrame: panel.activeScreenVisibleFrame(),
                                                                 padding: MiniplayerPanel.defaultMargin, panelExtra: MiniplayerCardView.panelExtra)
            let anchor = NSPoint(x: card.midX, y: card.midY)
            var t: TimeInterval = 5000
            for d in stride(from: 40.0, through: 400.0, by: 4.0) {
                panel.touchPinchUpdate(distance: d, at: t, anchorInScreen: anchor); t += 0.2 // slow: no coast
            }
            let top = width(panel)
            XCTAssertGreaterThan(top, maxWidth + 5, "The card goes a little past its largest size")
            XCTAssertLessThan(top, maxWidth * (1 + MiniplayerResizeMath.bandAboveFraction))
            panel.touchPinchUpdate(distance: nil, at: t, anchorInScreen: anchor)
            XCTAssertEqual(panel.pinchMotion?.isSettle, true)
            panel.advancePinchMotion(by: 1)
            XCTAssertEqual(width(panel), maxWidth, accuracy: 0.5, "It comes to rest at the largest size")
        }

        try await scenario("Touches stopping mid-pinch: the card coasts on at the fingers' speed, slows, and comes to rest (#1608)") {
            let env = try await self.firstContactStart()
            MiniplayerPanel.pinchMotionUnderTests = true
            defer { MiniplayerPanel.pinchMotionUnderTests = false; self.firstContactFinish() }
            let panel = env.auto.miniplayer.panel
            panel.resizeViewport(width: 300)
            panel.layoutIfNeeded()
            let card = try XCTUnwrap(panel.cardRectOnScreen)
            let anchor = NSPoint(x: card.midX, y: card.midY)

            // A quick spread: 2 pt every 10 ms (2.5 of log width per second), then nothing (macOS took the pinch).
            var t: TimeInterval = 1000
            for i in 0..<16 { panel.touchPinchUpdate(distance: 40 + Double(i) * 2, at: t, anchorInScreen: anchor); t += 0.01 }
            XCTAssertTrue(panel.isTouchPinching)
            let v = panel.touchPinchVelocity
            XCTAssertEqual(v, 2 / MiniplayerPanel.touchPinchPointsPerE / 0.01, accuracy: 0.2, "The fingers' speed")
            let stopped = width(panel)
            panel.touchesStopped()
            XCTAssertFalse(panel.isPinching, "The pinch ended…")
            XCTAssertTrue(panel.isPinchMotionRunning, "…and coasts")
            XCTAssertEqual(panel.pinchMotion?.isSettle, false)
            XCTAssertEqual(width(panel), stopped, accuracy: 0.01, "No jump when the coast starts")
            panel.advancePinchMotion(by: 0.004)
            let first = width(panel)
            XCTAssertEqual(first, stopped * exp(v * 0.004), accuracy: 1.5, "It starts at the fingers' speed")
            panel.advancePinchMotion(by: 0.056)
            let w1 = width(panel)
            panel.advancePinchMotion(by: 0.06)
            let w2 = width(panel)
            XCTAssertGreaterThan(w1, stopped + 5, "The card keeps growing after the touches stopped")
            XCTAssertGreaterThan(w2, w1)
            XCTAssertLessThan(w2 - w1, w1 - stopped, "…and slows down")
            panel.advancePinchMotion(by: AereMotion.Timing.miniplayerPinchCoast)
            XCTAssertFalse(panel.isPinchMotionRunning, "The coast ends")
            let rest = width(panel)
            let duration = CGFloat(AereMotion.Timing.miniplayerPinchCoast)
            XCTAssertEqual(rest, stopped * exp(v * duration * (1 - exp(-3)) / 3), accuracy: 1.5, "It went as far as its speed carried it")
            try await Task.sleep(for: .milliseconds(150))
            XCTAssertEqual(width(panel), rest, accuracy: 0.01, "At rest it stays put")
            print("MINIPLAYER-PINCH-COAST v \(v) stopped \(stopped) → \(w1) → \(w2) → rest \(rest)")

            // A pinch that ends slowly doesn't coast.
            t += 1
            for i in 0..<10 { panel.touchPinchUpdate(distance: 100 - Double(i) * 1, at: t, anchorInScreen: anchor); t += 0.2 }
            panel.touchesStopped()
            XCTAssertTrue(panel.isTouchPinching, "A slow pinch that pauses is still on (the silence ends it)")
            panel.touchPinchUpdate(distance: nil, at: t, anchorInScreen: anchor)
            XCTAssertFalse(panel.isPinchMotionRunning, "Lifting slow fingers: no coast")

            // (Review) Fast fingers that stop, hold still, then lift: the lift comes late, the speed is stale, no coast.
            t += 1
            for i in 0..<10 { panel.touchPinchUpdate(distance: 100 + Double(i) * 2, at: t, anchorInScreen: anchor); t += 0.01 }
            XCTAssertTrue(panel.isTouchPinching)
            panel.touchPinchUpdate(distance: nil, at: t + 0.3, anchorInScreen: anchor)
            XCTAssertFalse(panel.isPinchMotionRunning, "A lift after the fingers held still doesn't coast")

            // The real gap timer: fast touches with live timestamps, then none: it coasts by itself.
            for i in 0..<12 {
                panel.touchPinchUpdate(distance: 150 - Double(i) * 3, at: ProcessInfo.processInfo.systemUptime, anchorInScreen: anchor)
                try await Task.sleep(for: .milliseconds(8))
            }
            XCTAssertTrue(panel.isTouchPinching)
            let coasted = await self.waitUntil(timeout: 2) { panel.isPinchMotionRunning }
            XCTAssertTrue(coasted, "No touches for \(AereMotion.Timing.miniplayerTouchGap) s while moving: the card coasts")
            XCTAssertFalse(panel.isPinching)
            panel.advancePinchMotion(by: 1)
            XCTAssertFalse(panel.isPinchMotionRunning)

            // (Pinch-in fix) A quick pinch in whose touches stop the moment it starts (macOS took it away, another app
            // in front): the speed read on the way to the threshold carries it, and the card shrinks.
            panel.resizeViewport(width: 420)
            panel.layoutIfNeeded()
            let before = width(panel)
            t += 1
            for d in [200.0, 198.5, 197.0, 195.5] { panel.touchPinchUpdate(distance: d, at: t, anchorInScreen: anchor); t += 0.01 }
            XCTAssertTrue(panel.isTouchPinching, "The pinch in started on its last touch")
            XCTAssertLessThan(panel.touchPinchVelocity, -MiniplayerPanel.pinchCoastMinVelocity, "Its speed is known at once")
            panel.touchesStopped()
            XCTAssertTrue(panel.isPinchMotionRunning, "No more touches: it coasts")
            panel.advancePinchMotion(by: 1)
            XCTAssertLessThan(width(panel), before - 5, "The card got smaller")
            print("MINIPLAYER-PINCH-IN-COAST \(before) → \(width(panel))")
        }

        try await scenario("A short pan just before a pinch is given back: no size jump, the dock comes back (#1608)") {
            let env = try await self.firstContactStart()
            defer { self.firstContactFinish(); MiniplayerPointer.resetForTests() }
            let panel = env.auto.miniplayer.panel
            panel.resizeViewport(width: 360)
            panel.snapToNearestCorner()
            panel.layoutIfNeeded()
            let docked = try XCTUnwrap(panel.dockedCorner)
            let card = try XCTUnwrap(panel.cardRectOnScreen)
            let over = NSPoint(x: card.midX, y: card.midY)
            MiniplayerPointer.locationProvider = { over }
            let before = panel.frame
            let w0 = width(panel)
            @MainActor func scroll(_ dx: Int32, _ dy: Int32, _ phase: MiniplayerTestEvents.Phase) {
                guard let e = MiniplayerTestEvents.scroll(at: over, to: panel, dx: dx, dy: dy, phase: phase) else { XCTFail("scroll"); return }
                panel.sendEvent(e)
            }
            @MainActor func magnify(_ amount: Double, _ phase: MiniplayerTestEvents.Phase) {
                guard let e = MiniplayerTestEvents.magnify(amount, phase: phase, at: over, to: panel) else { XCTFail("magnify"); return }
                panel.sendEvent(e)
            }
            // The fingers land and slide a little (a pan begins), then spread.
            scroll(6, 4, .began)
            scroll(4, 3, .changed)
            XCTAssertTrue(panel.isDragging)
            XCTAssertNotEqual(panel.frame.origin, before.origin, "The pan moved the card")
            XCTAssertNil(panel.dockedCorner)
            magnify(0, .began)
            XCTAssertFalse(panel.isDragging)
            XCTAssertEqual(panel.frame, before, "The pan's movement is given back, the size untouched")
            XCTAssertEqual(panel.dockedCorner, docked, "…and the card is docked again")
            magnify(0.02, .changed)
            XCTAssertEqual(width(panel), w0 * 1.02, accuracy: 1, "The pinch goes on from there in a small step")
            magnify(0, .ended)
            XCTAssertEqual(panel.dockedCorner, docked)

            // A long pan is a real move: a pinch after it keeps it.
            panel.resizeViewport(width: 360)
            let before2 = panel.frame
            scroll(-30, 0, .began)
            for _ in 0..<5 { scroll(-20, 0, .changed) }
            let moved = panel.frame
            XCTAssertGreaterThan(abs(moved.minX - before2.minX), MiniplayerPanel.pinchPanGiveBackDistance)
            magnify(0, .began)
            // (It may be pulled back inside the screen if the pan rubber-banded past its edge, never to where it began.)
            XCTAssertGreaterThan(hypot(panel.frame.minX - before2.minX, panel.frame.minY - before2.minY),
                                 MiniplayerPanel.pinchPanGiveBackDistance, "A long pan is not given back (\(moved.origin) → \(panel.frame.origin))")
            magnify(0, .ended)
            panel.snapToNearestCorner()

            // Raw touches: the same give-back when the touch pinch starts during a short pan.
            panel.resizeViewport(width: 360)
            panel.layoutIfNeeded()
            let before3 = panel.frame
            scroll(5, 5, .began)
            XCTAssertNotEqual(panel.frame.origin, before3.origin)
            for d in [60.0, 62.0, 64.0] { panel.touchPinchUpdate(distance: d, anchorInScreen: over) }
            XCTAssertTrue(panel.isTouchPinching)
            XCTAssertEqual(panel.frame, before3, "The touch pinch starts from where the card was before the pan")
            panel.touchPinchUpdate(distance: 68, anchorInScreen: over)
            XCTAssertEqual(width(panel), 360 * exp(4 / MiniplayerPanel.touchPinchPointsPerE), accuracy: 1)
            panel.touchPinchUpdate(distance: nil, anchorInScreen: over)
        }

        try await scenario("While Aere is active raw touches never resize; the magnify pinch does (#1608)") {
            let env = try await self.firstContactStart()
            defer { env.auto.miniplayer.panel.isAppActive = { false }; self.firstContactFinish(); MiniplayerPointer.resetForTests() }
            let panel = env.auto.miniplayer.panel
            panel.resizeViewport(width: 360)
            panel.layoutIfNeeded()
            let card = try XCTUnwrap(panel.cardRectOnScreen)
            let over = NSPoint(x: card.midX, y: card.midY)
            MiniplayerPointer.locationProvider = { over }
            panel.isAppActive = { true }
            let w0 = width(panel)
            for d in stride(from: 35.0, through: 95.0, by: 3.0) { panel.touchPinchUpdate(distance: d, anchorInScreen: over) }
            XCTAssertFalse(panel.hasTouchPinch, "No touch reading while Aere is active")
            XCTAssertFalse(panel.isPinching)
            XCTAssertEqual(width(panel), w0, accuracy: 0.01, "Raw touches don't resize")
            for (amount, phase) in [(0.0, MiniplayerTestEvents.Phase.began), (0.1, .changed), (0.1, .changed), (0.0, .ended)] {
                guard let e = MiniplayerTestEvents.magnify(amount, phase: phase, at: over, to: panel) else { continue }
                panel.sendEvent(e)
                // Touches in the same gesture change nothing.
                panel.touchPinchUpdate(distance: 120, anchorInScreen: over)
            }
            XCTAssertEqual(width(panel), w0 * 1.21, accuracy: 1, "The magnify pinch alone drives the size")
            // Back in the background: touches resize again.
            panel.isAppActive = { false }
            for d in [35.0, 40.0, 45.0] { panel.touchPinchUpdate(distance: d, anchorInScreen: over) }
            XCTAssertTrue(panel.isTouchPinching)
            panel.touchPinchUpdate(distance: nil, anchorInScreen: over)
        }
    }
}
