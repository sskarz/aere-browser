@testable import Aere_Browser
import AppKit
import CoreGraphics
import Foundation
import ObjectiveC
import WebKit
import XCTest

private var qaStationaryPhaseKey: UInt8 = 0

extension NSEvent {
    @objc fileprivate dynamic func qa_swizzledPhase() -> NSEvent.Phase {
        if objc_getAssociatedObject(self, &qaStationaryPhaseKey) != nil { return .stationary }
        return qa_swizzledPhase()
    }
}

@MainActor
extension SpaceSwipeE2ETests {
    private static func withStationaryPhaseSwizzle(_ body: () -> Void) {
        guard let orig = class_getInstanceMethod(NSEvent.self, #selector(getter: NSEvent.phase)),
              let swiz = class_getInstanceMethod(NSEvent.self, #selector(NSEvent.qa_swizzledPhase)) else {
            XCTFail("Could not swizzle NSEvent.phase")
            return
        }
        method_exchangeImplementations(orig, swiz)
        defer { method_exchangeImplementations(orig, swiz) }
        body()
    }

    private enum QACgScrollPhase: Int64 {
        case none = 0, began = 1, changed = 2, ended = 4, cancelled = 8, mayBegin = 128
    }

    private func qaSendScroll(at point: NSPoint, in window: NSWindow, dx: Double = 0, dy: Double = 0,
                              cgPhase: QACgScrollPhase = .none, cgMomentum: Int64 = 0,
                              stationary: Bool = false, continuous: Bool = true, natural: Bool = true,
                              flags: CGEventFlags = [], t: Double, base: UInt64) -> NSEvent? {
        guard let cg = CGEvent(scrollWheelEvent2Source: nil, units: continuous ? .pixel : .line,
                               wheelCount: 2, wheel1: Int32(dy.rounded()), wheel2: Int32(dx.rounded()),
                               wheel3: 0) else {
            XCTFail("Could not create CGEvent scroll wheel event")
            return nil
        }
        let screen = window.convertPoint(toScreen: point)
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        cg.location = CGPoint(x: screen.x, y: primaryHeight - screen.y)
        cg.timestamp = base + UInt64(t * 1_000_000_000)
        cg.flags = flags
        cg.setIntegerValueField(.scrollWheelEventIsContinuous, value: continuous ? 1 : 0)
        if continuous {
            cg.setIntegerValueField(.scrollWheelEventPointDeltaAxis1, value: Int64(dy.rounded()))
            cg.setIntegerValueField(.scrollWheelEventPointDeltaAxis2, value: Int64(dx.rounded()))
        }
        cg.setIntegerValueField(.scrollWheelEventScrollPhase, value: stationary ? QACgScrollPhase.changed.rawValue : cgPhase.rawValue)
        cg.setIntegerValueField(.scrollWheelEventMomentumPhase, value: cgMomentum)
        cg.setIntegerValueField(.mouseEventWindowUnderMousePointer, value: Int64(window.windowNumber))
        cg.setIntegerValueField(.mouseEventWindowUnderMousePointerThatCanHandleThisEvent, value: Int64(window.windowNumber))
        if let inverted = CGEventField(rawValue: 137) { cg.setIntegerValueField(inverted, value: natural ? 1 : 0) }
        guard let event = NSEvent(cgEvent: cg) else {
            XCTFail("Could not convert CGEvent to NSEvent")
            return nil
        }
        if stationary {
            objc_setAssociatedObject(event, &qaStationaryPhaseKey, true, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
            Self.withStationaryPhaseSwizzle {
                window.sendEvent(event)
            }
        } else {
            window.sendEvent(event)
        }
        return event
    }

    private func qaMakeWheelEvent(at point: NSPoint, in window: NSWindow, dx: Double = 0, dy: Double = 0,
                                  natural: Bool = true, flags: CGEventFlags = [], t: Double,
                                  base: UInt64) -> NSEvent? {
        guard let cg = CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 2,
                               wheel1: Int32(dy.rounded()), wheel2: Int32(dx.rounded()), wheel3: 0) else {
            return nil
        }
        let screen = window.convertPoint(toScreen: point)
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        cg.location = CGPoint(x: screen.x, y: primaryHeight - screen.y)
        cg.timestamp = base + UInt64(t * 1_000_000_000)
        cg.flags = flags
        cg.setIntegerValueField(.scrollWheelEventIsContinuous, value: 0)
        cg.setIntegerValueField(.scrollWheelEventScrollPhase, value: 0)
        cg.setIntegerValueField(.scrollWheelEventMomentumPhase, value: 0)
        cg.setIntegerValueField(.mouseEventWindowUnderMousePointer, value: Int64(window.windowNumber))
        cg.setIntegerValueField(.mouseEventWindowUnderMousePointerThatCanHandleThisEvent, value: Int64(window.windowNumber))
        if let inverted = CGEventField(rawValue: 137) { cg.setIntegerValueField(inverted, value: natural ? 1 : 0) }
        return NSEvent(cgEvent: cg)
    }

    private func qaSidebarPoint(_ browser: BrowserWindowController) -> NSPoint {
        let sidebar = browser.rootView.sidebar
        return sidebar.convert(NSPoint(x: sidebar.bounds.midX, y: sidebar.bounds.midY), to: nil)
    }

    private func qaPagePoint(_ browser: BrowserWindowController) -> NSPoint {
        let container = browser.rootView.container
        return container.convert(NSPoint(x: container.bounds.midX, y: container.bounds.midY), to: nil)
    }

    private func qaThreeSpaces() throws -> (BrowserWindowController, [Space]) {
        let browser = try browser
        let workspace = try workspace
        _ = try workspace.createSpace(name: "Work", theme: .blue)
        _ = try workspace.createSpace(name: "Play", theme: .green)
        let spaces = workspace.spaces
        XCTAssertGreaterThanOrEqual(spaces.count, 3)
        for (index, space) in spaces.prefix(3).enumerated() {
            workspace.openTab(url: URL(string: "https://example.com/qa-\(index)"), in: space, load: false)
        }
        browser.switchToSpace(spaces[0].id)
        return (browser, Array(spaces.prefix(3)))
    }

    // MARK: 1. Missing-.began page-originated gesture hijack

    /// When `.began` is lost and the first `.changed` (or `.stationary`) arrives over the page card, the gesture must
    /// be marked `.rejected` so later `.changed` events crossing onto the sidebar never hijack it.
    /// Runs with the swipe log on.
    func scenarioMissingBeganPageOriginatedGestureNeverHijacks() throws {
        SwipeLog.isEnabled = true
        defer { SwipeLog.isEnabled = false }
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let (browser, spaces) = try qaThreeSpaces()
        let pagePt = qaPagePoint(browser)
        let sidebarPt = qaSidebarPoint(browser)
        let base = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)

        // 1. Lost `.began`, first `.changed` over page card -> later `.changed` cross onto sidebar.
        let claimedBefore = browser.spaceSwipe.claimedEvents
        _ = qaSendScroll(at: pagePt, in: window, dx: -6, dy: 0, cgPhase: .changed, t: 0.00, base: base)
        XCTAssertFalse(browser.spaceSwipe.isIdle, "First .changed over page must reject the gesture instead of staying idle")
        for i in 1...8 {
            _ = qaSendScroll(at: sidebarPt, in: window, dx: -18, dy: 0, cgPhase: .changed, t: Double(i) * 0.008, base: base)
        }
        XCTAssertEqual(browser.spaceSwipe.claimedEvents, claimedBefore, "Page-originated gesture without .began must never be hijacked on sidebar")
        XCTAssertFalse(browser.spaceSwipe.isTracking)
        XCTAssertEqual(browser.spaceSlide.mode, .idle)
        XCTAssertEqual(browser.currentSpaceID, spaces[0].id)
        _ = qaSendScroll(at: sidebarPt, in: window, dx: 0, dy: 0, cgPhase: .ended, t: 0.08, base: base)
        XCTAssertTrue(browser.spaceSwipe.isIdle, ".ended resets rejected gesture back to .idle")

        // 2. Lost `.began`, `.stationary` over page card -> later `.changed` cross onto sidebar.
        _ = qaSendScroll(at: pagePt, in: window, dx: 0, dy: 0, stationary: true, t: 0.50, base: base)
        for i in 1...8 {
            _ = qaSendScroll(at: sidebarPt, in: window, dx: -18, dy: 0, cgPhase: .changed, t: 0.50 + Double(i) * 0.008, base: base)
        }
        XCTAssertEqual(browser.spaceSwipe.claimedEvents, claimedBefore, "Page-originated gesture starting with .stationary must not be hijacked")
        XCTAssertEqual(browser.currentSpaceID, spaces[0].id)
        _ = qaSendScroll(at: sidebarPt, in: window, dx: 0, dy: 0, cgPhase: .ended, t: 0.60, base: base)
        XCTAssertTrue(browser.spaceSwipe.isIdle)

        // 3. Lost `.began` while an overlay is open -> later `.changed` after dismiss must not hijack the same gesture,
        //    while a fresh gesture with lost `.began` over the sidebar recovers cleanly.
        browser.showProfileSwitcher()
        _ = qaSendScroll(at: sidebarPt, in: window, dx: -8, dy: 0, cgPhase: .changed, t: 1.00, base: base)
        browser.dismissOverlay()
        for i in 1...8 {
            _ = qaSendScroll(at: sidebarPt, in: window, dx: -18, dy: 0, cgPhase: .changed, t: 1.00 + Double(i) * 0.008, base: base)
        }
        XCTAssertEqual(browser.spaceSwipe.claimedEvents, claimedBefore, "Overlay-blocked gesture without .began stays rejected")
        XCTAssertEqual(browser.currentSpaceID, spaces[0].id)
        _ = qaSendScroll(at: sidebarPt, in: window, dx: 0, dy: 0, cgPhase: .ended, t: 1.10, base: base)

        // Fresh missing-`.began` gesture starting directly over sidebar recovers and switches.
        for i in 0..<8 {
            _ = qaSendScroll(at: sidebarPt, in: window, dx: -18, dy: 0, cgPhase: .changed, t: 1.50 + Double(i) * 0.008, base: base)
        }
        _ = qaSendScroll(at: sidebarPt, in: window, dx: 0, dy: 0, cgPhase: .ended, t: 1.58, base: base)
        browser.spaceSlide.advance(toFraction: 1)
        XCTAssertEqual(browser.currentSpaceID, spaces[1].id, "Fresh missing-.began over sidebar recovers")
        XCTAssertEqual(browser.spaceSlide.mode, .idle)
        XCTAssertNil(browser.spaceSlide.preview)
        XCTAssertEqual(browser.rootView.sidebar.swipeOffset, 0)
        XCTAssertNil(browser.rootView.sidebar.lookOverlay)
        XCTAssertFalse(browser.spaceSlide.hasClock)
        XCTAssertFalse(browser.spaceSwipe.isTracking)
    }

    // MARK: 2. Scrollable list boundary & clamping + non-scrollable regions

    /// Verifies overflowing list boundary scrollability (top/bottom/mid-scroll clamping, horizontalScrollElasticity)
    /// and diagonal / settle-drift claims across every non-scrollable region.
    func scenarioScrollableListBoundariesAndClamping() throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let (browser, spaces) = try qaThreeSpaces()
        let workspace = try workspace
        let root = browser.rootView
        let sidebar = root.sidebar

        // Add favorites so favoritesGrid is populated and visible, plus 32 tabs in Space 0 to overflow scrollView.
        for f in 0..<2 {
            let fav = workspace.openTab(url: URL(string: "https://example.com/fav-\(f)"), in: spaces[0], load: false)
            workspace.addToFavorites(fav.id)
        }
        for i in 0..<32 {
            _ = workspace.openTab(url: URL(string: "https://example.com/overflow-\(i)"), in: spaces[0], load: false)
        }
        browser.reloadSidebar()
        window.layoutIfNeeded()

        let scrollView = sidebar.scrollView
        let clip = scrollView.contentView
        let docHeight = scrollView.documentView?.frame.height ?? 0
        let maxY = max(0, docHeight - clip.bounds.height)
        XCTAssertGreaterThan(maxY, 100, "32 tabs must significantly overflow sidebar scrollView")
        XCTAssertEqual(scrollView.horizontalScrollElasticity, .none)

        let scrollPt = scrollView.convert(NSPoint(x: scrollView.bounds.midX, y: scrollView.bounds.midY), to: nil)
        let base = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
        var t = 0.0

        func runDiagonal(at pt: NSPoint, dx: Double, dy: Double, steps: Int = 10) {
            for i in 0..<steps {
                _ = qaSendScroll(at: pt, in: window, dx: dx, dy: dy, cgPhase: i == 0 ? .began : .changed, t: t, base: base)
                t += 0.008
            }
            _ = qaSendScroll(at: pt, in: window, dx: 0, dy: 0, cgPhase: .ended, t: t + 0.008, base: base)
            t += 0.05
        }

        // 1. Pinned at TOP: scrolling UP (dy > 0) + diagonal swipe claims & switches; scrolling DOWN (dy < 0) scrolls list.
        clip.scroll(to: .zero)
        scrollView.reflectScrolledClipView(clip)
        runDiagonal(at: scrollPt, dx: -10, dy: 10) // 45° UP at top
        browser.spaceSlide.advance(toFraction: 1)
        XCTAssertEqual(browser.currentSpaceID, spaces[1].id, "At TOP, dy > 0 diagonal must claim and switch")

        browser.switchToSpace(spaces[0].id)
        clip.scroll(to: .zero)
        scrollView.reflectScrolledClipView(clip)
        let claimedAtTop = browser.spaceSwipe.claimedEvents
        runDiagonal(at: scrollPt, dx: -8, dy: -12) // DOWN at top -> list can scroll down
        XCTAssertEqual(browser.spaceSwipe.claimedEvents, claimedAtTop, "At TOP, dy < 0 must scroll list without claiming")
        XCTAssertEqual(browser.currentSpaceID, spaces[0].id)
        let downWheel = try XCTUnwrap(qaMakeWheelEvent(at: scrollPt, in: window, dx: 0, dy: -5, t: t, base: base))
        XCTAssertFalse(browser.handlePointerEvent(downWheel), "Plain vertical wheel down at top must not be consumed")
        scrollView.scrollWheel(with: downWheel)
        XCTAssertGreaterThan(clip.bounds.origin.y, 0, "List scrolled down from top")
        t += 0.3

        // 2. Scrolled to BOTTOM: scrolling DOWN (dy < 0) + diagonal swipe claims; scrolling UP (dy > 0) scrolls list.
        clip.scroll(to: NSPoint(x: 0, y: maxY))
        scrollView.reflectScrolledClipView(clip)
        runDiagonal(at: scrollPt, dx: -10, dy: -10) // 45° DOWN at bottom
        browser.spaceSlide.advance(toFraction: 1)
        XCTAssertEqual(browser.currentSpaceID, spaces[1].id, "At BOTTOM, dy < 0 diagonal must claim and switch")

        browser.switchToSpace(spaces[0].id)
        clip.scroll(to: NSPoint(x: 0, y: maxY))
        scrollView.reflectScrolledClipView(clip)
        let claimedAtBottom = browser.spaceSwipe.claimedEvents
        runDiagonal(at: scrollPt, dx: -8, dy: 12) // UP at bottom -> list can scroll up
        XCTAssertEqual(browser.spaceSwipe.claimedEvents, claimedAtBottom, "At BOTTOM, dy > 0 must scroll list without claiming")
        XCTAssertEqual(browser.currentSpaceID, spaces[0].id)
        let upWheel = try XCTUnwrap(qaMakeWheelEvent(at: scrollPt, in: window, dx: 0, dy: 5, t: t, base: base))
        XCTAssertFalse(browser.handlePointerEvent(upWheel), "Plain vertical wheel up at bottom must not be consumed")
        scrollView.scrollWheel(with: upWheel)
        XCTAssertLessThan(clip.bounds.origin.y, maxY, "List scrolled up from bottom")
        t += 0.3

        // 3. MID-SCROLL: 18 pt vertical drift then horizontal swipe recovers, switches, and keeps scrollView clamped.
        let midY = (maxY / 2).rounded()
        clip.scroll(to: NSPoint(x: 0, y: midY))
        scrollView.reflectScrolledClipView(clip)
        for i in 0..<3 {
            _ = qaSendScroll(at: scrollPt, in: window, dx: -1, dy: -6, cgPhase: i == 0 ? .began : .changed, t: t, base: base)
            t += 0.008
        }
        for _ in 0..<8 {
            _ = qaSendScroll(at: scrollPt, in: window, dx: -14, dy: 0, cgPhase: .changed, t: t, base: base)
            t += 0.008
        }
        _ = qaSendScroll(at: scrollPt, in: window, dx: 0, dy: 0, cgPhase: .ended, t: t + 0.008, base: base)
        t += 0.05
        browser.spaceSlide.advance(toFraction: 1)
        XCTAssertEqual(browser.currentSpaceID, spaces[1].id, "Mid-scroll early vertical drift recovers and switches")
        XCTAssertGreaterThanOrEqual(clip.bounds.origin.y, 0)
        XCTAssertLessThanOrEqual(clip.bounds.origin.y, maxY)
        XCTAssertEqual(clip.bounds.origin.x, 0, accuracy: 0.001)
        XCTAssertEqual(scrollView.horizontalScrollElasticity, .none)

        // Sub-0.5 pt overscroll clamping regression check.
        browser.switchToSpace(spaces[0].id)
        clip.setBoundsOrigin(NSPoint(x: 0, y: -0.3))
        sidebar.clampScrollPositionIfNeeded()
        XCTAssertEqual(clip.bounds.origin.y, 0, accuracy: 0.001, "Sub-0.5pt negative overscroll must clamp to 0")
        clip.setBoundsOrigin(NSPoint(x: 0, y: maxY + 0.3))
        sidebar.clampScrollPositionIfNeeded()
        XCTAssertEqual(clip.bounds.origin.y, maxY, accuracy: 0.001, "Sub-0.5pt bottom overscroll must clamp to maxY")

        // 4. Non-scrollable regions: header, favoritesGrid, footer, outerEdge, short tab list, edgeStrip.
        let headerPt = root.convert(NSPoint(x: root.header.frame.midX, y: root.header.frame.midY), to: nil)
        let favPt = sidebar.favoritesGrid.convert(NSPoint(x: sidebar.favoritesGrid.bounds.midX, y: sidebar.favoritesGrid.bounds.midY), to: nil)
        let footerPt = sidebar.convert(NSPoint(x: sidebar.bounds.midX, y: sidebar.bounds.maxY - 24), to: nil)
        let outerEdgePt = root.convert(NSPoint(x: root.bounds.midX, y: 3), to: nil)

        for (label, pt) in [("header", headerPt), ("favoritesGrid", favPt), ("footer", footerPt), ("outerEdge", outerEdgePt)] {
            browser.switchToSpace(spaces[0].id)
            // 60° diagonal wrist-arc (dx=-6, dy=-10)
            runDiagonal(at: pt, dx: -6, dy: -10, steps: 10)
            browser.spaceSlide.advance(toFraction: 1)
            XCTAssertEqual(browser.currentSpaceID, spaces[1].id, "\(label) 60° diagonal must claim and switch")

            // 18 pt vertical settle drift followed by horizontal motion
            browser.switchToSpace(spaces[0].id)
            for i in 0..<3 {
                _ = qaSendScroll(at: pt, in: window, dx: 0, dy: -6, cgPhase: i == 0 ? .began : .changed, t: t, base: base)
                t += 0.008
            }
            for _ in 0..<8 {
                _ = qaSendScroll(at: pt, in: window, dx: -14, dy: 0, cgPhase: .changed, t: t, base: base)
                t += 0.008
            }
            _ = qaSendScroll(at: pt, in: window, dx: 0, dy: 0, cgPhase: .ended, t: t + 0.008, base: base)
            t += 0.05
            browser.spaceSlide.advance(toFraction: 1)
            XCTAssertEqual(browser.currentSpaceID, spaces[1].id, "\(label) settle drift + horizontal must claim and switch")
        }

        // Short tab list (Space 1 has only 1 tab) -> 60° diagonal claims.
        browser.switchToSpace(spaces[1].id)
        window.layoutIfNeeded()
        runDiagonal(at: scrollPt, dx: -6, dy: -10, steps: 10)
        browser.spaceSlide.advance(toFraction: 1)
        XCTAssertEqual(browser.currentSpaceID, spaces[2].id, "Short non-overflowing tab list claims 60° diagonal")

        // Collapsed edgeStrip -> 60° diagonal claims.
        root.setSidebarCollapsed(true, animated: false)
        window.layoutIfNeeded()
        let edgeStripPt = root.convert(NSPoint(x: 3, y: root.bounds.midY), to: nil)
        runDiagonal(at: edgeStripPt, dx: -6, dy: -10, steps: 10)
        browser.spaceSlide.advance(toFraction: 1)
        XCTAssertEqual(browser.currentSpaceID, spaces[0].id, "Collapsed edgeStrip claims 60° diagonal")
    }

    // MARK: 3. Physics adversarial edge cases (real window.sendEvent)

    /// Tests `.stationary` events interspersed mid-flick and before `.ended`, 40 ms lift-off lag vs 150 ms rest,
    /// lift-off roll-back above vs below threshold. (The haptic's crossings are in the haptic scenario below.)
    func scenarioPhysicsStationaryGapRollbackAndHaptic() throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let (browser, spaces) = try qaThreeSpaces()
        let pt = qaSidebarPoint(browser)
        let base = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
        var t = 0.0

        // 1. Quick 14 pt flick with `.stationary` events interspersed mid-flick & right before `.ended` (40 ms lag) -> commits!
        let claimedStart = browser.spaceSwipe.claimedEvents
        _ = qaSendScroll(at: pt, in: window, dx: -5, dy: 0, cgPhase: .began, t: t, base: base)
        _ = qaSendScroll(at: pt, in: window, dx: 0, dy: 0, stationary: true, t: t + 0.005, base: base)
        _ = qaSendScroll(at: pt, in: window, dx: -5, dy: 0, cgPhase: .changed, t: t + 0.012, base: base)
        _ = qaSendScroll(at: pt, in: window, dx: -4, dy: 0, cgPhase: .changed, t: t + 0.024, base: base)
        _ = qaSendScroll(at: pt, in: window, dx: 0, dy: 0, stationary: true, t: t + 0.044, base: base)
        _ = qaSendScroll(at: pt, in: window, dx: 0, dy: 0, cgPhase: .ended, t: t + 0.064, base: base) // 40 ms after last move
        // began(-5 claims immediately: 1) + changed(2) + ended(1) = 4 consumed, NOT the 2 stationary events.
        XCTAssertEqual(browser.spaceSwipe.claimedEvents, claimedStart + 4, ".stationary events must never be counted/consumed as samples")
        XCTAssertEqual(browser.spaceSwipe.lastOutcome, .next, "14 pt flick with 40 ms lift-off lag + stationary events must commit")
        browser.spaceSlide.advance(toFraction: 1)
        XCTAssertEqual(browser.currentSpaceID, spaces[1].id)

        // 1b. Zero-dx `.changed` event right before `.ended` (40 ms lag after last horizontal move) must not dilute velocity either.
        t = 0.5
        _ = qaSendScroll(at: pt, in: window, dx: -4, dy: 0, cgPhase: .began, t: t, base: base)
        _ = qaSendScroll(at: pt, in: window, dx: -4, dy: 0, cgPhase: .changed, t: t + 0.012, base: base)
        _ = qaSendScroll(at: pt, in: window, dx: -4, dy: 0, cgPhase: .changed, t: t + 0.024, base: base)
        _ = qaSendScroll(at: pt, in: window, dx: 0, dy: 0, cgPhase: .changed, t: t + 0.060, base: base)
        _ = qaSendScroll(at: pt, in: window, dx: 0, dy: 0, cgPhase: .ended, t: t + 0.064, base: base)
        XCTAssertEqual(browser.spaceSwipe.lastOutcome, .next, "Zero-dx .changed during 40 ms lift-off lag must not dilute velocity")
        browser.spaceSlide.advance(toFraction: 1)
        XCTAssertEqual(browser.currentSpaceID, spaces[2].id)
        browser.switchToSpace(spaces[1].id)

        // 2. 40 pt pull + 150 ms genuine stationary rest before `.ended` -> cancels!
        t = 1.0
        _ = qaSendScroll(at: pt, in: window, dx: -10, dy: 0, cgPhase: .began, t: t, base: base)
        for i in 1...3 {
            _ = qaSendScroll(at: pt, in: window, dx: -10, dy: 0, cgPhase: .changed, t: t + Double(i) * 0.015, base: base)
        }
        _ = qaSendScroll(at: pt, in: window, dx: 0, dy: 0, cgPhase: .ended, t: t + 0.195, base: base) // 150 ms rest
        XCTAssertEqual(browser.spaceSwipe.lastOutcome, .cancelled, "40 pt pull with 150 ms stationary rest cancels")
        XCTAssertEqual(browser.spaceSwipe.releaseVelocity, 0, accuracy: 0.001)
        browser.spaceSlide.advance(toFraction: 1)
        XCTAssertEqual(browser.currentSpaceID, spaces[1].id)

        // 3. Slight lift-off roll-back while still above threshold -> commits (no retreatSpeed abort).
        t = 2.0
        _ = qaSendScroll(at: pt, in: window, dx: -20, dy: 0, cgPhase: .began, t: t, base: base)
        for i in 1...5 {
            _ = qaSendScroll(at: pt, in: window, dx: -20, dy: 0, cgPhase: .changed, t: t + Double(i) * 0.015, base: base)
        }
        // Pull back 15 pt fast in 15 ms -> net travel 105 pt (still well above 70.56 pt commit threshold).
        _ = qaSendScroll(at: pt, in: window, dx: 15, dy: 0, cgPhase: .changed, t: t + 0.090, base: base)
        _ = qaSendScroll(at: pt, in: window, dx: 0, dy: 0, cgPhase: .ended, t: t + 0.098, base: base)
        XCTAssertEqual(browser.spaceSwipe.lastOutcome, .next, "Slight roll-back while still above threshold must commit")
        browser.spaceSlide.advance(toFraction: 1)
        XCTAssertEqual(browser.currentSpaceID, spaces[2].id)

        // 4. Dragging back below threshold -> cancels.
        t = 3.0
        _ = qaSendScroll(at: pt, in: window, dx: -12, dy: 0, cgPhase: .began, t: t, base: base)
        for i in 1...9 { // 120 pt over 180 ms
            _ = qaSendScroll(at: pt, in: window, dx: -12, dy: 0, cgPhase: .changed, t: t + Double(i) * 0.020, base: base)
        }
        // Drag back +70 pt over 60 ms -> net 50 pt < 70.56 and backward release velocity.
        _ = qaSendScroll(at: pt, in: window, dx: 24, dy: 0, cgPhase: .changed, t: t + 0.200, base: base)
        _ = qaSendScroll(at: pt, in: window, dx: 23, dy: 0, cgPhase: .changed, t: t + 0.220, base: base)
        _ = qaSendScroll(at: pt, in: window, dx: 23, dy: 0, cgPhase: .changed, t: t + 0.240, base: base)
        _ = qaSendScroll(at: pt, in: window, dx: 0, dy: 0, cgPhase: .ended, t: t + 0.250, base: base)
        XCTAssertEqual(browser.spaceSwipe.lastOutcome, .cancelled, "Dragging back below threshold cancels")
        browser.spaceSlide.advance(toFraction: 1)
        XCTAssertEqual(browser.currentSpaceID, spaces[2].id)
    }

    // MARK: 4. Non-phased mouse wheel adversarial cases

    /// Covers all start regions, page refusal (not consumed), Ctrl+vertical vs plain vertical scrolling, 200 ms cooldown
    /// consumption & settling-slide stepping at +250 ms, and every lockout gate.
    func scenarioNonPhasedMouseWheelAdversarial() throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let (browser, spaces) = try qaThreeSpaces()
        let workspace = try workspace
        let root = browser.rootView
        let sidebar = root.sidebar
        let base = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
        var t = 1.0

        // Add tabs so plain vertical wheel can genuinely scroll the sidebar list.
        for i in 0..<25 {
            _ = workspace.openTab(url: URL(string: "https://example.com/wheel-\(i)"), in: spaces[0], load: false)
        }
        browser.reloadSidebar()
        window.layoutIfNeeded()
        let clip = sidebar.scrollView.contentView
        clip.scroll(to: .zero)
        sidebar.scrollView.reflectScrolledClipView(clip)

        // 1. Horizontal wheel over header, outerEdge, and collapsed edgeStrip switches; wrap-around both directions.
        let headerPt = root.convert(NSPoint(x: root.header.frame.midX, y: root.header.frame.midY), to: nil)
        let outerEdgePt = root.convert(NSPoint(x: root.bounds.midX, y: 3), to: nil)
        let sidebarPt = qaSidebarPoint(browser)
        let pagePt = qaPagePoint(browser)

        // Rightward wheel at Space 0 wraps backwards to Space 2 (from header).
        _ = qaSendScroll(at: headerPt, in: window, dx: 3, dy: 0, continuous: false, t: t, base: base)
        browser.spaceSlide.advance(toFraction: 1)
        XCTAssertEqual(browser.currentSpaceID, spaces[2].id, "Rightward horizontal wheel over header wraps to last Space")
        t += 0.3

        // Leftward wheel at Space 2 wraps forwards to Space 0 (from outerEdge).
        _ = qaSendScroll(at: outerEdgePt, in: window, dx: -3, dy: 0, continuous: false, t: t, base: base)
        browser.spaceSlide.advance(toFraction: 1)
        XCTAssertEqual(browser.currentSpaceID, spaces[0].id, "Leftward horizontal wheel over outerEdge wraps to first Space")
        t += 0.3

        // Over collapsed edgeStrip -> switches; over page card -> ignored AND not consumed.
        root.setSidebarCollapsed(true, animated: false)
        window.layoutIfNeeded()
        let edgeStripPt = root.convert(NSPoint(x: 3, y: root.bounds.midY), to: nil)
        _ = qaSendScroll(at: edgeStripPt, in: window, dx: -3, dy: 0, continuous: false, t: t, base: base)
        browser.spaceSlide.advance(toFraction: 1)
        XCTAssertEqual(browser.currentSpaceID, spaces[1].id, "Horizontal wheel over edgeStrip switches Spaces")
        t += 0.3

        let pageWheel = try XCTUnwrap(qaMakeWheelEvent(at: pagePt, in: window, dx: -3, dy: 0, t: t, base: base))
        XCTAssertFalse(browser.handlePointerEvent(pageWheel), "Wheel over page card must not be consumed")
        XCTAssertEqual(browser.currentSpaceID, spaces[1].id)
        root.setSidebarCollapsed(false, animated: false)
        window.layoutIfNeeded()
        browser.switchToSpace(spaces[0].id)
        t += 0.3

        // 2. Plain vertical wheel (no Control) scrolls overflowing sidebar without switching.
        clip.scroll(to: .zero)
        sidebar.scrollView.reflectScrolledClipView(clip)
        let scrollPt = sidebar.scrollView.convert(NSPoint(x: sidebar.scrollView.bounds.midX, y: sidebar.scrollView.bounds.midY), to: nil)
        let plainWheel = try XCTUnwrap(qaMakeWheelEvent(at: scrollPt, in: window, dx: 0, dy: -5, t: t, base: base))
        XCTAssertFalse(browser.handlePointerEvent(plainWheel), "Plain vertical wheel must not be consumed by SpaceSwipe")
        sidebar.scrollView.scrollWheel(with: plainWheel)
        XCTAssertEqual(browser.currentSpaceID, spaces[0].id, "Plain vertical wheel does not switch Spaces")
        XCTAssertGreaterThan(clip.bounds.origin.y, 0, "Plain vertical wheel scrolls sidebar list")
        t += 0.3

        // 3. Ctrl+vertical wheel both directions + wrap-around.
        _ = qaSendScroll(at: sidebarPt, in: window, dx: 0, dy: 3, continuous: false, flags: .maskControl, t: t, base: base)
        browser.spaceSlide.advance(toFraction: 1)
        XCTAssertEqual(browser.currentSpaceID, spaces[2].id, "Ctrl+vertical up wraps from Space 0 to Space 2")
        t += 0.3
        _ = qaSendScroll(at: sidebarPt, in: window, dx: 0, dy: -3, continuous: false, flags: .maskControl, t: t, base: base)
        browser.spaceSlide.advance(toFraction: 1)
        XCTAssertEqual(browser.currentSpaceID, spaces[0].id, "Ctrl+vertical down wraps from Space 2 to Space 0")
        t += 0.3

        // 4. 200 ms cooldown while first slide is STILL settling: +100 ms is consumed & suppressed; +250 ms advances to Space 2!
        _ = qaSendScroll(at: sidebarPt, in: window, dx: -3, dy: 0, continuous: false, t: t, base: base)
        XCTAssertEqual(browser.spaceSlide.mode, .settling)
        XCTAssertEqual(browser.spaceSlide.targetSpaceID, spaces[1].id)

        let suppressed = try XCTUnwrap(qaMakeWheelEvent(at: sidebarPt, in: window, dx: -3, dy: 0, t: t + 0.10, base: base))
        XCTAssertTrue(browser.handlePointerEvent(suppressed), "Wheel at +100 ms must be consumed/suppressed during cooldown")
        XCTAssertEqual(browser.spaceSlide.targetSpaceID, spaces[1].id, "Cooldown must prevent double switch")

        // Event at +250 ms while slide 1 is still settling lands slide 1 on Space 1 and slides to Space 2!
        _ = qaSendScroll(at: sidebarPt, in: window, dx: -3, dy: 0, continuous: false, t: t + 0.25, base: base)
        XCTAssertEqual(browser.spaceSlide.mode, .settling)
        XCTAssertEqual(browser.spaceSlide.targetSpaceID, spaces[2].id, "Wheel at +250 ms must step from Space 1 to Space 2")
        browser.spaceSlide.advance(toFraction: 1)
        XCTAssertEqual(browser.currentSpaceID, spaces[2].id)
        t += 0.6

        // 5. Blocked by overlay, Command Bar, sidebar.press, sidebar.dragState, single-Space & incognito single-Space.
        browser.showProfileSwitcher()
        let overlayWheel = try XCTUnwrap(qaMakeWheelEvent(at: sidebarPt, in: window, dx: -3, dy: 0, t: t, base: base))
        XCTAssertFalse(browser.handlePointerEvent(overlayWheel))
        XCTAssertEqual(browser.currentSpaceID, spaces[2].id)
        browser.dismissOverlay()
        t += 0.3

        browser.showCommandBar(.newTab)
        let cmdWheel = try XCTUnwrap(qaMakeWheelEvent(at: sidebarPt, in: window, dx: -3, dy: 0, t: t, base: base))
        XCTAssertFalse(browser.handlePointerEvent(cmdWheel))
        XCTAssertEqual(browser.currentSpaceID, spaces[2].id)
        browser.commandBar.dismiss()
        t += 0.3

        let row = try XCTUnwrap(sidebar.rows.first)
        let down = try XCTUnwrap(NSEvent.mouseEvent(with: .leftMouseDown, location: sidebarPt, modifierFlags: [],
                                                    timestamp: 0, windowNumber: window.windowNumber,
                                                    context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        sidebar.beginPress(row, event: down)
        let pressWheel = try XCTUnwrap(qaMakeWheelEvent(at: sidebarPt, in: window, dx: -3, dy: 0, t: t, base: base))
        XCTAssertFalse(browser.handlePointerEvent(pressWheel))
        XCTAssertEqual(browser.currentSpaceID, spaces[2].id)

        // Move enough to enter dragState != nil -> still blocked.
        let dragEvent = try XCTUnwrap(NSEvent.mouseEvent(with: .leftMouseDragged,
                                                         location: NSPoint(x: sidebarPt.x, y: sidebarPt.y + 10),
                                                         modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                                                         context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        sidebar.continuePress(dragEvent)
        XCTAssertNotNil(sidebar.dragState)
        t += 0.3
        let dragWheel = try XCTUnwrap(qaMakeWheelEvent(at: sidebarPt, in: window, dx: -3, dy: 0, t: t, base: base))
        XCTAssertFalse(browser.handlePointerEvent(dragWheel))
        XCTAssertEqual(browser.currentSpaceID, spaces[2].id)
        sidebar.clearPress()

        // Incognito single-Space window -> wheel ignored.
        let incognito = AereAppController.shared.openIncognitoWindow()
        let incWin = try XCTUnwrap(incognito.window)
        let incPt = qaSidebarPoint(incognito)
        let incWheel = try XCTUnwrap(qaMakeWheelEvent(at: incPt, in: incWin, dx: -3, dy: 0, t: t + 0.5, base: base))
        XCTAssertFalse(incognito.handlePointerEvent(incWheel))
        incWin.close()

        // Normal single-Space window -> wheel ignored.
        let singleWindow = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let singleBrowser = try self.browser
        XCTAssertEqual(try self.workspace.spaces.count, 1)
        let singleWheel = try XCTUnwrap(qaMakeWheelEvent(at: qaSidebarPoint(singleBrowser), in: singleWindow, dx: -3, dy: 0, t: t + 1.0, base: base))
        XCTAssertFalse(singleBrowser.handlePointerEvent(singleWheel))
    }

    // MARK: 5. Lockouts & floating sidebar `.undecided` hold

    /// Verifies stale `press` / `dragState` clearing on resignKey / reloadSidebar / performSwitch allows immediate swipe,
    /// and a collapsed floating sidebar stays revealed past `hideDelay` (0.35 s) while tracker is `.undecided`.
    /// Runs with the swipe log on.
    func scenarioLockoutsAndFloatingUndecidedHold() async throws {
        SwipeLog.isEnabled = true
        defer { SwipeLog.isEnabled = false }
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let (browser, spaces) = try qaThreeSpaces()
        let root = browser.rootView
        let sidebar = root.sidebar
        let pt = qaSidebarPoint(browser)
        let base = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
        var t = 0.0

        func swipeNow() {
            for i in 0..<8 {
                _ = qaSendScroll(at: pt, in: window, dx: -16, dy: 0, cgPhase: i == 0 ? .began : .changed, t: t, base: base)
                t += 0.008
            }
            _ = qaSendScroll(at: pt, in: window, dx: 0, dy: 0, cgPhase: .ended, t: t + 0.008, base: base)
            t += 0.05
            browser.spaceSlide.advance(toFraction: 1)
        }

        let down = try XCTUnwrap(NSEvent.mouseEvent(with: .leftMouseDown, location: pt, modifierFlags: [],
                                                    timestamp: 0, windowNumber: window.windowNumber,
                                                    context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        let dragged = try XCTUnwrap(NSEvent.mouseEvent(with: .leftMouseDragged,
                                                       location: NSPoint(x: pt.x, y: pt.y + 10),
                                                       modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                                                       context: nil, eventNumber: 0, clickCount: 1, pressure: 1))

        // 0. A press that never became a drag is cleared as well.
        let pressed = try XCTUnwrap(sidebar.rows.first)
        sidebar.beginPress(pressed, event: down)
        XCTAssertNotNil(sidebar.press)
        browser.windowDidResignKey(Notification(name: NSWindow.didResignKeyNotification, object: window))
        XCTAssertNil(sidebar.press, "windowDidResignKey clears a press without a drag")
        sidebar.beginPress(pressed, event: down)
        browser.performSwitch(to: spaces[1].id)
        XCTAssertNil(sidebar.press, "performSwitch clears a press without a drag")
        browser.switchToSpace(spaces[0].id)

        // 1. Stale dragState/press cleared on windowDidResignKey -> immediate swipe succeeds.
        let row1 = try XCTUnwrap(sidebar.rows.first)
        sidebar.beginPress(row1, event: down)
        sidebar.continuePress(dragged)
        XCTAssertNotNil(sidebar.dragState)
        browser.windowDidResignKey(Notification(name: NSWindow.didResignKeyNotification, object: window))
        XCTAssertNil(sidebar.press)
        XCTAssertNil(sidebar.dragState)
        swipeNow()
        XCTAssertEqual(browser.currentSpaceID, spaces[1].id, "Immediate swipe succeeds after windowDidResignKey clears stale press/drag")

        // 2. Stale press cleared on reloadSidebar -> immediate swipe succeeds.
        let row2 = try XCTUnwrap(sidebar.rows.first)
        sidebar.beginPress(row2, event: down)
        browser.reloadSidebar()
        XCTAssertNil(sidebar.press)
        swipeNow()
        XCTAssertEqual(browser.currentSpaceID, spaces[2].id, "Immediate swipe succeeds after reloadSidebar clears stale press")

        // 3. Stale press/drag cleared on performSwitch -> immediate swipe succeeds.
        let row3 = try XCTUnwrap(sidebar.rows.first)
        sidebar.beginPress(row3, event: down)
        sidebar.continuePress(dragged)
        browser.performSwitch(to: spaces[0].id)
        XCTAssertNil(sidebar.press)
        XCTAssertNil(sidebar.dragState)
        swipeNow()
        XCTAssertEqual(browser.currentSpaceID, spaces[1].id, "Immediate swipe succeeds after performSwitch clears stale press/drag")

        // 4. Collapsed floating sidebar revealed -> `.began` + tiny `.changed` leaving `.undecided` -> pointer leaves ->
        //    wait past 0.35 s hideDelay -> stays revealed -> finish swipe -> Space switches cleanly!
        browser.switchToSpace(spaces[0].id)
        root.setSidebarCollapsed(true, animated: false)
        window.layoutIfNeeded()
        // Reveal via real pointer move to the edge strip.
        let edgePt = root.convert(NSPoint(x: 2, y: root.bounds.midY), to: nil)
        if let moveEdge = NSEvent.mouseEvent(with: .mouseMoved, location: edgePt, modifierFlags: [],
                                             timestamp: 0, windowNumber: window.windowNumber,
                                             context: nil, eventNumber: 0, clickCount: 0, pressure: 0) {
            window.sendEvent(moveEdge)
        }
        window.layoutIfNeeded()
        XCTAssertTrue(root.isSidebarRevealed, "Pointer at edge reveals collapsed floating sidebar")

        let floatPt = qaSidebarPoint(browser)
        _ = qaSendScroll(at: floatPt, in: window, dx: -1, dy: 0, cgPhase: .began, t: t, base: base)
        _ = qaSendScroll(at: floatPt, in: window, dx: -1, dy: 0, cgPhase: .changed, t: t + 0.008, base: base)
        XCTAssertTrue(browser.spaceSwipe.isUndecided)
        XCTAssertFalse(browser.spaceSwipe.isTracking)
        XCTAssertTrue(root.isSpaceSwipeActive(), "isSpaceSwipeActive includes .undecided")

        if let moveOut = NSEvent.mouseEvent(with: .mouseMoved, location: qaPagePoint(browser), modifierFlags: [],
                                            timestamp: 0, windowNumber: window.windowNumber,
                                            context: nil, eventNumber: 0, clickCount: 0, pressure: 0) {
            window.sendEvent(moveOut)
        }
        try await Task.sleep(for: .milliseconds(450))
        XCTAssertTrue(root.isSidebarRevealed, "Floating sidebar must stay revealed past 0.35 s hideDelay while .undecided")

        for i in 1...6 {
            _ = qaSendScroll(at: floatPt, in: window, dx: -20, dy: 0, cgPhase: .changed, t: t + 0.46 + Double(i) * 0.008, base: base)
        }
        _ = qaSendScroll(at: floatPt, in: window, dx: 0, dy: 0, cgPhase: .ended, t: t + 0.52, base: base)
        browser.spaceSlide.advance(toFraction: 1)
        XCTAssertEqual(browser.currentSpaceID, spaces[1].id, "Completing swipe after .undecided hold switches Space cleanly")
        XCTAssertTrue(browser.spaceSwipe.isIdle)
    }

    // MARK: 6. Zen Parity Stream 2 Adversarial QA

    private func qaAssertSlideAndPushClean(_ browser: BrowserWindowController, _ label: String,
                                           file: StaticString = #filePath, line: UInt = #line) {
        let slide = browser.spaceSlide
        let root = browser.rootView
        let container = root.container
        XCTAssertFalse(browser.spaceSwipe.isTracking, "\(label): no gesture tracked", file: file, line: line)
        XCTAssertEqual(slide.mode, .idle, "\(label): slide idle", file: file, line: line)
        XCTAssertEqual(slide.progress, 0, "\(label): progress == 0", file: file, line: line)
        XCTAssertNil(slide.preview, "\(label): preview == nil", file: file, line: line)
        XCTAssertNil(slide.targetSpaceID, "\(label): targetSpaceID == nil", file: file, line: line)
        XCTAssertEqual(slide.blendAlpha, 0, "\(label): blendAlpha == 0", file: file, line: line)
        XCTAssertFalse(slide.hasClock, "\(label): no display link", file: file, line: line)
        XCTAssertEqual(root.sidebar.swipeOffset, 0, "\(label): sidebar swipeOffset == 0", file: file, line: line)
        XCTAssertNil(root.sidebar.lookOverlay, "\(label): sidebar overlay nil", file: file, line: line)
        XCTAssertNil(root.bezel.lookOverlay, "\(label): bezel overlay nil", file: file, line: line)
        XCTAssertFalse(container.hasSpacePush, "\(label): hasSpacePush == false", file: file, line: line)
        XCTAssertTrue(container.previewPane.isHidden, "\(label): previewPane hidden", file: file, line: line)
        XCTAssertEqual(container.spacePushProgress, 0, "\(label): spacePushProgress == 0", file: file, line: line)
        XCTAssertEqual(container.spaceOutgoingOffset, 0, "\(label): spaceOutgoingOffset == 0", file: file, line: line)
        XCTAssertEqual(container.spacePreviewOffset, 0, "\(label): spacePreviewOffset == 0", file: file, line: line)
        XCTAssertEqual(container.spacePreviewsBegun, container.spacePreviewsEnded, "\(label): page previews balanced", file: file, line: line)
    }

    /// 1. Damped ~1:3 preview curve numeric & sidebar-width boundaries, multi-reversal drag through zero,
    ///    zero root layout passes across 30-event drag + 250 ms commit + cancel spring-back, and non-zero `.ended` flip.
    func scenarioDampedPreviewBoundariesMultiReversalAndLayoutPasses() async throws {
        // 1a. Pure boundary & numeric edge cases across degenerate, narrow, default, and wide widths.
        for badTravel in [CGFloat.nan, .infinity, -.infinity, 0] {
            for width in [CGFloat(0), -100, 200, 252, 420, .nan, .infinity] {
                let p = SpaceSwipeModel.dampedPreviewProgress(travel: badTravel, width: width)
                XCTAssertTrue(p.isFinite, "Expected finite progress for travel=\(badTravel) width=\(width)")
                XCTAssertEqual(p, 0, "Non-finite or zero travel must map to 0")
            }
        }

        for width in [CGFloat(0), -50, 200, 252, 420] {
            let effectiveW = max(1, width)
            var prev: CGFloat = 0
            for travel in [CGFloat(1), 10, 30, 90, 250, 550, 1_000, 5_000, 10_000] {
                let pos = SpaceSwipeModel.dampedPreviewProgress(travel: travel, width: width)
                let neg = SpaceSwipeModel.dampedPreviewProgress(travel: -travel, width: width)
                XCTAssertTrue(pos.isFinite && neg.isFinite, "Finite at travel=\(travel) width=\(width)")
                XCTAssertEqual(neg, -pos, accuracy: 1e-12, "Odd symmetry at travel=\(travel) width=\(width)")
                XCTAssertGreaterThan(pos, prev, "Strictly monotonic at travel=\(travel) width=\(width)")
                XCTAssertLessThan(pos, SpaceSwipeModel.previewMaxFraction, "Strictly < 0.65 at travel=\(travel) width=\(width)")
                XCTAssertLessThan(pos, travel / effectiveW, "Never raw 1:1 at travel=\(travel) width=\(width)")
                prev = pos
            }
            let huge = SpaceSwipeModel.dampedPreviewProgress(travel: .greatestFiniteMagnitude, width: width)
            XCTAssertTrue(huge.isFinite && huge > 0 && huge <= SpaceSwipeModel.previewMaxFraction,
                          "Greatest finite magnitude stays finite and bounded for width=\(width)")
        }

        // The curve's own numbers at the default width: about a third of the travel at first, then less and less.
        let w: CGFloat = 252
        XCTAssertEqual(SpaceSwipeModel.dampedPreviewProgress(travel: 30, width: w) * w, 9.42, accuracy: 0.2, "30 pt -> ~9.4 pt (~1:3.2)")
        XCTAssertEqual(SpaceSwipeModel.dampedPreviewProgress(travel: 90, width: w) * w, 25.36, accuracy: 0.2, "90 pt -> ~25.4 pt (~1:3.5)")
        let at550 = SpaceSwipeModel.dampedPreviewProgress(travel: 550, width: w) * w
        XCTAssertGreaterThan(at550, 80, "550 pt matches Zen's ~87-100 pt damped strip shift")
        XCTAssertLessThan(at550, 105)
        var last: CGFloat = 0
        for travel in stride(from: CGFloat(10), through: 2000, by: 25) {
            let p = SpaceSwipeModel.dampedPreviewProgress(travel: travel, width: w)
            XCTAssertGreaterThan(p, last, "Strictly monotonic at \(travel)")
            XCTAssertLessThan(p, travel / w, "Strictly less than raw 1:1 at \(travel)")
            XCTAssertEqual(SpaceSwipeModel.dampedPreviewProgress(travel: -travel, width: w), -p, accuracy: 1e-9, "Odd symmetry")
            last = p
        }

        // 1b. Real window drag with loaded pages: narrow (200 pt) and wide (420 pt) sidebars, multi-reversal through 0,
        //     and 0 root layout passes across 30-event drag + 250 ms commit + cancel spring-back.
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let (browser, spaces) = try qaThreeSpaces()
        let root = browser.rootView
        let sidebar = root.sidebar
        let container = root.container
        let slide = browser.spaceSlide

        // Load real pages in all 3 spaces so container.hasSpacePush & live page preview run.
        let ws = try workspace
        for (idx, space) in spaces.enumerated() {
            let item = ws.openTab(url: fixtureURL("/page-a"), in: space, load: true)
            ws.setSelectedItem(item.id, in: space)
            if idx == 0 { browser.switchToSpace(space.id) }
        }
        let loaded = await waitUntil(timeout: 15) {
            spaces.compactMap { space in space.selectedItemID.flatMap { ws.items[$0] }?.tab as? WebKitTab }
                .allSatisfy { !$0.state.isLoading }
        }
        XCTAssertTrue(loaded)

        SpaceSlideController.animationOverride = nil
        SpaceSlideController.animatesUnderTests = true
        SpaceSlideController.holdsClock = true
        defer {
            SpaceSlideController.animatesUnderTests = false
            SpaceSlideController.holdsClock = false
            AereSettings.shared.setSidebarWidth(SidebarWidth.default)
        }

        let base = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
        var t = 0.0

        for targetWidth in [CGFloat(200), SidebarWidth.default, CGFloat(420)] {
            AereSettings.shared.setSidebarWidth(targetWidth)
            window.layoutIfNeeded()
            XCTAssertEqual(sidebar.bounds.width, targetWidth, accuracy: 1.0, "Sidebar resized to \(targetWidth)")
            browser.switchToSpace(spaces[0].id)
            let pt = qaSidebarPoint(browser)
            let width = sidebar.bounds.width

            // Claim left drag.
            _ = qaSendScroll(at: pt, in: window, dx: -12, dy: 0, cgPhase: .began, t: t, base: base)
            t += 0.008
            _ = qaSendScroll(at: pt, in: window, dx: -12, dy: 0, cgPhase: .changed, t: t, base: base)
            XCTAssertTrue(browser.spaceSwipe.isTracking)
            XCTAssertEqual(slide.targetSpaceID, spaces[1].id)

            var layoutPasses = 0
            let prevHook = root.onLayoutPass
            root.onLayoutPass = { layoutPasses += 1; prevHook?() }

            // Leg 1: continue left across 10 events (total ~144 pt left).
            for _ in 0..<10 {
                t += 0.008
                _ = qaSendScroll(at: pt, in: window, dx: -12, dy: 0, cgPhase: .changed, t: t, base: base)
            }
            let p1 = SpaceSwipeModel.dampedPreviewProgress(travel: browser.spaceSwipe.travel, width: width)
            XCTAssertEqual(-sidebar.swipeOffset, p1 * width, accuracy: 0.5)
            XCTAssertEqual(-container.spaceOutgoingOffset, p1 * width, accuracy: 1.0, "Card matches damped sidebar shift")
            XCTAssertLessThan(p1 * width, browser.spaceSwipe.travel * 0.35)
            XCTAssertEqual(slide.blendAlpha, p1, accuracy: 0.01)
            XCTAssertEqual(container.spacePushProgress, min(1, p1 * width / max(1, container.spacePushWidth)), accuracy: 0.01)

            // Leg 2: reverse back past 0 to right (+240 pt -> ~+96 pt right) across 10 events.
            for _ in 0..<10 {
                t += 0.008
                _ = qaSendScroll(at: pt, in: window, dx: 24, dy: 0, cgPhase: .changed, t: t, base: base)
            }
            XCTAssertEqual(slide.targetSpaceID, spaces[2].id, "Width \(targetWidth): retargeted through 0 to Space 2")
            XCTAssertEqual(slide.preview?.accessibilityValue() as? String, spaces[2].name)
            let p2 = abs(SpaceSwipeModel.dampedPreviewProgress(travel: browser.spaceSwipe.travel, width: width))
            XCTAssertEqual(sidebar.swipeOffset, p2 * width, accuracy: 0.5)
            XCTAssertEqual(container.spaceOutgoingOffset, p2 * width, accuracy: 1.0)
            XCTAssertEqual(slide.blendAlpha, p2, accuracy: 0.01)
            XCTAssertEqual(container.spacePushProgress, min(1, p2 * width / max(1, container.spacePushWidth)), accuracy: 0.01)

            // Leg 3: reverse back past 0 to left again (-240 pt -> ~-144 pt left) across 10 events (total 30 events).
            for _ in 0..<10 {
                t += 0.008
                _ = qaSendScroll(at: pt, in: window, dx: -24, dy: 0, cgPhase: .changed, t: t, base: base)
            }
            XCTAssertEqual(slide.targetSpaceID, spaces[1].id, "Width \(targetWidth): retargeted back through 0 to Space 1")
            XCTAssertEqual(slide.preview?.accessibilityValue() as? String, spaces[1].name)
            let p3 = SpaceSwipeModel.dampedPreviewProgress(travel: browser.spaceSwipe.travel, width: width)
            XCTAssertEqual(-sidebar.swipeOffset, p3 * width, accuracy: 0.5)
            XCTAssertEqual(-container.spaceOutgoingOffset, p3 * width, accuracy: 1.0)
            XCTAssertEqual(slide.blendAlpha, p3, accuracy: 0.01)
            XCTAssertEqual(container.spacePushProgress, min(1, p3 * width / max(1, container.spacePushWidth)), accuracy: 0.01)
            XCTAssertEqual(layoutPasses, 0, "Width \(targetWidth): zero root layout passes across 30-event multi-reversal drag")

            // Commit (250 ms settle) -> 0 layout passes across midpoint frames -> clean landing.
            _ = qaSendScroll(at: pt, in: window, dx: 0, dy: 0, cgPhase: .ended, t: t + 0.008, base: base)
            t += 0.05
            XCTAssertEqual(slide.lastAnimationDuration, 0.25, accuracy: 0.001)
            for f in [0.25, 0.5, 0.75] as [CGFloat] { slide.advance(toFraction: f) }
            XCTAssertEqual(layoutPasses, 0, "Width \(targetWidth): zero root layout passes during 250 ms settle")
            slide.advance(toFraction: 1)
            XCTAssertEqual(browser.currentSpaceID, spaces[1].id)
            qaAssertSlideAndPushClean(browser, "width \(targetWidth) multi-reversal commit")

            // Now 30-event slow drag + cancel spring-back -> 0 layout passes, zero leaks.
            browser.switchToSpace(spaces[0].id)
            _ = qaSendScroll(at: pt, in: window, dx: -8, dy: 0, cgPhase: .began, t: t, base: base)
            t += 0.05
            _ = qaSendScroll(at: pt, in: window, dx: -4, dy: 0, cgPhase: .changed, t: t, base: base)
            var cancelPasses = 0
            let prevCancelHook = root.onLayoutPass
            root.onLayoutPass = { cancelPasses += 1; prevCancelHook?() }
            for i in 0..<30 {
                t += 0.05
                _ = qaSendScroll(at: pt, in: window, dx: i % 2 == 0 ? -1 : 0, dy: 0, cgPhase: .changed, t: t, base: base)
            }
            _ = qaSendScroll(at: pt, in: window, dx: 0, dy: 0, cgPhase: .ended, t: t + 0.20, base: base)
            t += 0.25
            XCTAssertEqual(browser.spaceSwipe.lastOutcome, .cancelled)
            XCTAssertEqual(slide.mode, .settling)
            for f in [0.25, 0.5, 0.75] as [CGFloat] { slide.advance(toFraction: f) }
            XCTAssertEqual(cancelPasses, 0, "Width \(targetWidth): zero root layout passes during 30-event drag + cancel spring-back")
            slide.advance(toFraction: 1)
            XCTAssertEqual(browser.currentSpaceID, spaces[0].id)
            qaAssertSlideAndPushClean(browser, "width \(targetWidth) cancel spring-back")
        }

        // 1c. Regression: non-zero `.ended` dx flipping across zero must keep progress & card direction aligned during settle.
        AereSettings.shared.setSidebarWidth(SidebarWidth.default)
        window.layoutIfNeeded()
        browser.switchToSpace(spaces[0].id)
        let pt = qaSidebarPoint(browser)
        _ = qaSendScroll(at: pt, in: window, dx: 10, dy: 0, cgPhase: .began, t: t, base: base)
        t += 0.008
        _ = qaSendScroll(at: pt, in: window, dx: 5, dy: 0, cgPhase: .changed, t: t, base: base)
        XCTAssertLessThan(slide.progress, 0)
        t += 0.008
        // Ended carries dx=-45 (fast flick left across zero into .next).
        _ = qaSendScroll(at: pt, in: window, dx: -45, dy: 0, cgPhase: .ended, t: t, base: base)
        XCTAssertEqual(browser.spaceSwipe.lastOutcome, .next)
        XCTAssertEqual(slide.targetSpaceID, spaces[1].id)
        XCTAssertGreaterThanOrEqual(slide.progress, 0, "Progress must not stay opposite to target direction")
        slide.advance(toFraction: 0.25)
        XCTAssertLessThan(sidebar.swipeOffset, 0, "Sidebar moves left toward Space 1")
        XCTAssertLessThan(container.spaceOutgoingOffset, 0, "Card moves left toward Space 1 in lockstep")
        slide.advance(toFraction: 1)
        XCTAssertEqual(browser.currentSpaceID, spaces[1].id)
        qaAssertSlideAndPushClean(browser, "non-zero ended flip")
    }

    /// 2. Fixed 250 ms commit (both fast flick and deep drag) in lockstep, smooth cancel spring-back, and all 5
    ///    mid-flight interruptions at fraction == 0.4 of a 250 ms commit settle.
    func scenarioFixed250msCommitCancelAndMidFlightInterruptions() async throws {
        XCTAssertEqual(SpaceSlideController.commitSwitchSeconds, 0.25, accuracy: 1e-9)
        XCTAssertEqual(SpaceSlideController.commitDuration(), 0.25, accuracy: 1e-9)

        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let (browser, spaces) = try qaThreeSpaces()
        let root = browser.rootView
        let sidebar = root.sidebar
        let container = root.container
        let slide = browser.spaceSlide

        let ws = try workspace
        for space in spaces {
            let item = ws.openTab(url: fixtureURL("/page-a"), in: space, load: true)
            ws.setSelectedItem(item.id, in: space)
        }
        browser.switchToSpace(spaces[0].id)
        let loaded = await waitUntil(timeout: 15) {
            spaces.compactMap { s in s.selectedItemID.flatMap { ws.items[$0] }?.tab as? WebKitTab }
                .allSatisfy { !$0.state.isLoading }
        }
        XCTAssertTrue(loaded)

        SpaceSlideController.animationOverride = nil
        SpaceSlideController.animatesUnderTests = true
        SpaceSlideController.holdsClock = true
        defer {
            SpaceSlideController.animatesUnderTests = false
            SpaceSlideController.holdsClock = false
        }

        let pt = qaSidebarPoint(browser)
        let base = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
        var t = 0.0

        func assertMonotonicCommit(_ label: String, expectSpace: Space) {
            XCTAssertEqual(slide.mode, .settling, label)
            XCTAssertEqual(slide.lastAnimationDuration, 0.25, accuracy: 1e-6, "\(label): fixed 250 ms")
            let startCard = -container.spaceOutgoingOffset
            var prevSidebar = abs(sidebar.swipeOffset)
            var prevCard = container.spacePushProgress
            for frac in [0.25, 0.5, 0.75] as [CGFloat] {
                slide.advance(toFraction: frac)
                let curSidebar = abs(sidebar.swipeOffset)
                let curCard = container.spacePushProgress
                XCTAssertGreaterThan(curSidebar, prevSidebar, "\(label): sidebar monotonic at \(frac)")
                XCTAssertGreaterThan(curCard, prevCard, "\(label): card monotonic at \(frac)")
                XCTAssertLessThan(curSidebar, sidebar.bounds.width, "\(label): not yet landed at \(frac)")
                XCTAssertLessThan(curCard, 1.0, "\(label): card not yet landed at \(frac)")
                if frac == 0.5 { XCTAssertGreaterThan(-container.spaceOutgoingOffset, startCard, "\(label): the page moves on") }
                prevSidebar = curSidebar
                prevCard = curCard
            }
            // Landing frame: both arrive simultaneously.
            slide.advance(toFraction: 1)
            XCTAssertEqual(browser.currentSpaceID, expectSpace.id, "\(label): switched on fraction == 1")
            qaAssertSlideAndPushClean(browser, label)
        }

        // 2a. Fast flick commit (~30 pt travel) -> 0.25 s.
        _ = qaSendScroll(at: pt, in: window, dx: -15, dy: 0, cgPhase: .began, t: t, base: base)
        _ = qaSendScroll(at: pt, in: window, dx: -15, dy: 0, cgPhase: .changed, t: t + 0.015, base: base)
        _ = qaSendScroll(at: pt, in: window, dx: 0, dy: 0, cgPhase: .ended, t: t + 0.025, base: base)
        t += 0.1
        XCTAssertEqual(browser.spaceSwipe.lastOutcome, .next)
        assertMonotonicCommit("fast flick 30pt", expectSpace: spaces[1])

        // 2b. Deep drag commit (200 pt travel) -> 0.25 s.
        _ = qaSendScroll(at: pt, in: window, dx: -20, dy: 0, cgPhase: .began, t: t, base: base)
        for i in 1...9 {
            _ = qaSendScroll(at: pt, in: window, dx: -20, dy: 0, cgPhase: .changed, t: t + Double(i) * 0.015, base: base)
        }
        _ = qaSendScroll(at: pt, in: window, dx: 0, dy: 0, cgPhase: .ended, t: t + 0.15, base: base)
        t += 0.3
        XCTAssertEqual(browser.spaceSwipe.lastOutcome, .next)
        assertMonotonicCommit("deep drag 200pt", expectSpace: spaces[2])

        // 2c. Cancel spring-back: 0.10 <= duration <= 0.25, monotonic return to 0, zero leaks.
        browser.switchToSpace(spaces[0].id)
        _ = qaSendScroll(at: pt, in: window, dx: -10, dy: 0, cgPhase: .began, t: t, base: base)
        for _ in 1...3 {
            t += 0.05
            _ = qaSendScroll(at: pt, in: window, dx: -10, dy: 0, cgPhase: .changed, t: t, base: base)
        }
        _ = qaSendScroll(at: pt, in: window, dx: 0, dy: 0, cgPhase: .ended, t: t + 0.20, base: base)
        t += 0.3
        XCTAssertEqual(browser.spaceSwipe.lastOutcome, .cancelled)
        XCTAssertEqual(slide.mode, .settling)
        XCTAssertGreaterThanOrEqual(slide.lastAnimationDuration, 0.10 - 1e-6)
        XCTAssertGreaterThanOrEqual(slide.lastAnimationDuration, AereMotion.Timing.spaceSettleFloor - 1e-6)
        XCTAssertLessThanOrEqual(slide.lastAnimationDuration, 0.25 + 1e-6)
        // (The slide's progress: the sidebar itself moves on whole pixels, and is home once less than half of one is left.)
        let cancelStart = abs(sidebar.swipeOffset)
        var prevCancelSide = abs(slide.progress)
        var prevCancelCard = container.spacePushProgress
        for frac in [0.25, 0.5, 0.75] as [CGFloat] {
            slide.advance(toFraction: frac)
            let curSide = abs(slide.progress)
            XCTAssertEqual(abs(sidebar.swipeOffset), curSide * sidebar.bounds.width, accuracy: 0.5)
            let curCard = container.spacePushProgress
            XCTAssertLessThan(curSide, prevCancelSide, "Cancel sidebar decreasing at \(frac)")
            XCTAssertGreaterThan(curSide, 0)
            XCTAssertLessThan(curCard, prevCancelCard, "Cancel card decreasing at \(frac)")
            if frac == 0.5 {
                XCTAssertLessThan(abs(sidebar.swipeOffset), cancelStart)
                XCTAssertGreaterThan(abs(sidebar.swipeOffset), 0)
            }
            prevCancelSide = curSide
            prevCancelCard = curCard
        }
        slide.advance(toFraction: 1)
        XCTAssertEqual(browser.currentSpaceID, spaces[0].id)
        qaAssertSlideAndPushClean(browser, "cancel spring-back")

        // Helper to start a 250 ms commit settle and pause at fraction == 0.4.
        func startCommitAndPauseAt04() {
            _ = qaSendScroll(at: pt, in: window, dx: -20, dy: 0, cgPhase: .began, t: t, base: base)
            for i in 1...5 {
                _ = qaSendScroll(at: pt, in: window, dx: -20, dy: 0, cgPhase: .changed, t: t + Double(i) * 0.015, base: base)
            }
            _ = qaSendScroll(at: pt, in: window, dx: 0, dy: 0, cgPhase: .ended, t: t + 0.085, base: base)
            t += 0.3
            XCTAssertEqual(slide.mode, .settling)
            XCTAssertEqual(slide.lastAnimationDuration, 0.25, accuracy: 0.001)
            slide.advance(toFraction: 0.4)
            XCTAssertEqual(slide.mode, .settling)
        }

        // 2d(a). Interruption: new swipe starts at fraction == 0.4 -> previous commit lands first, new starts cleanly from rest.
        startCommitAndPauseAt04() // Space 0 -> Space 1
        _ = qaSendScroll(at: pt, in: window, dx: -2, dy: 0, cgPhase: .began, t: t, base: base)
        XCTAssertEqual(browser.currentSpaceID, spaces[1].id, "New swipe .began landed in-flight commit first")
        XCTAssertEqual(slide.mode, .idle, "New swipe starts from rest before claim")
        XCTAssertEqual(sidebar.swipeOffset, 0)
        for i in 1...6 {
            _ = qaSendScroll(at: pt, in: window, dx: -15, dy: 0, cgPhase: .changed, t: t + Double(i) * 0.012, base: base)
        }
        XCTAssertEqual(slide.mode, .dragging)
        XCTAssertEqual(slide.targetSpaceID, spaces[2].id)
        _ = qaSendScroll(at: pt, in: window, dx: 0, dy: 0, cgPhase: .ended, t: t + 0.09, base: base)
        t += 0.3
        slide.advance(toFraction: 1)
        XCTAssertEqual(browser.currentSpaceID, spaces[2].id)
        qaAssertSlideAndPushClean(browser, "interruption (a) new swipe")

        // 2d(b). Interruption: overlay opens at fraction == 0.4 -> lands cleanly.
        browser.switchToSpace(spaces[0].id)
        startCommitAndPauseAt04() // Space 0 -> Space 1
        browser.showProfileSwitcher()
        XCTAssertNotNil(root.overlay)
        XCTAssertEqual(browser.currentSpaceID, spaces[1].id, "Opening overlay landed commit cleanly")
        qaAssertSlideAndPushClean(browser, "interruption (b) overlay")
        browser.dismissOverlay()

        // 2d(c). Interruption: non-phased mouse wheel fires at fraction == 0.4 -> lands commit and switches to next Space.
        browser.switchToSpace(spaces[0].id)
        startCommitAndPauseAt04() // Space 0 -> Space 1
        _ = qaSendScroll(at: pt, in: window, dx: -3, dy: 0, continuous: false, t: t + 0.5, base: base)
        t += 1.0
        XCTAssertEqual(browser.currentSpaceID, spaces[1].id, "Wheel landed Space 0->1 first")
        XCTAssertEqual(slide.mode, .settling, "Wheel started slide to Space 2")
        XCTAssertEqual(slide.targetSpaceID, spaces[2].id)
        slide.advance(toFraction: 1)
        XCTAssertEqual(browser.currentSpaceID, spaces[2].id, "Wheel switched cleanly to next Space")
        qaAssertSlideAndPushClean(browser, "interruption (c) mouse wheel")

        // 2d(d). Interruption: window resizes at fraction == 0.4 -> lands cleanly with zero dangling overlays/previews.
        let originalFrame = window.frame
        defer { window.setFrame(originalFrame, display: true) }
        browser.switchToSpace(spaces[0].id)
        startCommitAndPauseAt04() // Space 0 -> Space 1
        var resized = originalFrame
        resized.size.width += 120
        resized.size.height -= 60
        window.setFrame(resized, display: true)
        window.layoutIfNeeded()
        XCTAssertEqual(browser.currentSpaceID, spaces[1].id, "Window resize landed commit cleanly")
        qaAssertSlideAndPushClean(browser, "interruption (d) window resize")

        // 2d(e). Interruption: target Space is deleted mid-settle at fraction == 0.4 -> aborts cleanly without crash/stale preview.
        window.setFrame(originalFrame, display: true)
        window.layoutIfNeeded()
        browser.switchToSpace(spaces[0].id)
        startCommitAndPauseAt04() // Space 0 -> Space 1
        try ws.deleteSpace(spaces[1].id)
        XCTAssertEqual(browser.currentSpaceID, spaces[0].id, "Deleting target Space mid-settle aborts and stays on origin Space")
        qaAssertSlideAndPushClean(browser, "interruption (e) delete target Space")
    }

    /// 3. Reduce Motion: both commit and cancel land instantaneously (`lastAnimationDuration == 0`, `instantCount` increments)
    ///    under `--reduce-motion` and under runtime `alwaysReduceMotion`, even with `animatesUnderTests = true`.
    func scenarioReduceMotionCommitAndCancelAreInstant() throws {
        SpaceSlideController.animationOverride = nil
        SpaceSlideController.animatesUnderTests = true
        SpaceSlideController.holdsClock = true
        defer {
            SpaceSlideController.animatesUnderTests = false
            SpaceSlideController.holdsClock = false
            AereSettings.shared.setAlwaysReduceMotion(false)
        }

        let base = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)

        // 3a. Launch argument `--reduce-motion`.
        let rmWindow = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light", "--reduce-motion"])
        let (rmBrowser, rmSpaces) = try qaThreeSpaces()
        XCTAssertTrue(AereTheme.reduceMotion)
        let rmPt = qaSidebarPoint(rmBrowser)
        let rmSlide = rmBrowser.spaceSlide

        var beforeInstant = rmSlide.instantCount
        _ = qaSendScroll(at: rmPt, in: rmWindow, dx: -15, dy: 0, cgPhase: .began, t: 0.0, base: base)
        for i in 1...6 {
            _ = qaSendScroll(at: rmPt, in: rmWindow, dx: -15, dy: 0, cgPhase: .changed, t: Double(i) * 0.01, base: base)
        }
        _ = qaSendScroll(at: rmPt, in: rmWindow, dx: 0, dy: 0, cgPhase: .ended, t: 0.07, base: base)
        XCTAssertEqual(rmSlide.lastAnimationDuration, 0)
        XCTAssertEqual(rmSlide.instantCount, beforeInstant + 1)
        XCTAssertEqual(rmSlide.instantCount, 1, "the first of this session")
        XCTAssertEqual(rmBrowser.currentSpaceID, rmSpaces[1].id)
        qaAssertSlideAndPushClean(rmBrowser, "--reduce-motion instant commit")

        beforeInstant = rmSlide.instantCount
        _ = qaSendScroll(at: rmPt, in: rmWindow, dx: -10, dy: 0, cgPhase: .began, t: 1.0, base: base)
        for i in 1...3 {
            _ = qaSendScroll(at: rmPt, in: rmWindow, dx: -10, dy: 0, cgPhase: .changed, t: 1.0 + Double(i) * 0.05, base: base)
        }
        _ = qaSendScroll(at: rmPt, in: rmWindow, dx: 0, dy: 0, cgPhase: .ended, t: 1.35, base: base)
        XCTAssertEqual(rmBrowser.spaceSwipe.lastOutcome, .cancelled)
        XCTAssertEqual(rmSlide.lastAnimationDuration, 0)
        XCTAssertEqual(rmSlide.instantCount, beforeInstant + 1)
        XCTAssertEqual(rmBrowser.currentSpaceID, rmSpaces[1].id)
        qaAssertSlideAndPushClean(rmBrowser, "--reduce-motion instant cancel")

        // 3b. Runtime setting `alwaysReduceMotion = true`.
        let setWindow = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let (setBrowser, setSpaces) = try qaThreeSpaces()
        AereSettings.shared.setAlwaysReduceMotion(true)
        XCTAssertTrue(AereTheme.reduceMotion)
        let setPt = qaSidebarPoint(setBrowser)
        let setSlide = setBrowser.spaceSlide

        beforeInstant = setSlide.instantCount
        _ = qaSendScroll(at: setPt, in: setWindow, dx: -15, dy: 0, cgPhase: .began, t: 2.0, base: base)
        for i in 1...6 {
            _ = qaSendScroll(at: setPt, in: setWindow, dx: -15, dy: 0, cgPhase: .changed, t: 2.0 + Double(i) * 0.01, base: base)
        }
        _ = qaSendScroll(at: setPt, in: setWindow, dx: 0, dy: 0, cgPhase: .ended, t: 2.07, base: base)
        XCTAssertEqual(setSlide.lastAnimationDuration, 0)
        XCTAssertEqual(setSlide.instantCount, beforeInstant + 1)
        XCTAssertEqual(setBrowser.currentSpaceID, setSpaces[1].id)
        qaAssertSlideAndPushClean(setBrowser, "alwaysReduceMotion instant commit")

        beforeInstant = setSlide.instantCount
        _ = qaSendScroll(at: setPt, in: setWindow, dx: -10, dy: 0, cgPhase: .began, t: 3.0, base: base)
        for i in 1...3 {
            _ = qaSendScroll(at: setPt, in: setWindow, dx: -10, dy: 0, cgPhase: .changed, t: 3.0 + Double(i) * 0.05, base: base)
        }
        _ = qaSendScroll(at: setPt, in: setWindow, dx: 0, dy: 0, cgPhase: .ended, t: 3.35, base: base)
        XCTAssertEqual(setBrowser.spaceSwipe.lastOutcome, .cancelled)
        XCTAssertEqual(setSlide.lastAnimationDuration, 0)
        XCTAssertEqual(setSlide.instantCount, beforeInstant + 1)
        XCTAssertEqual(setBrowser.currentSpaceID, setSpaces[1].id)
        qaAssertSlideAndPushClean(setBrowser, "alwaysReduceMotion instant cancel")
    }

    /// 4. Adversarial trackpad haptic cases: cross -> reverse below -> cross above -> reverse across zero into opposite
    ///    threshold (exact flip counts, zero spam), quick flick claiming+crossing on the claiming event, and huge 500 pt
    ///    single-Space rubber-band drag (zero haptics).
    func scenarioHapticThresholdCrossingsOppositeAndSingleSpace() throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let (browser, spaces) = try qaThreeSpaces()
        let pt = qaSidebarPoint(browser)
        let base = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
        var t = 0.0

        var haptics = 0
        browser.spaceSwipe.onThresholdCrossed = { haptics += 1 }
        defer { browser.spaceSwipe.onThresholdCrossed = nil }

        // 4a. Multi-crossing + reversal across zero into opposite direction's commit threshold.
        _ = qaSendScroll(at: pt, in: window, dx: -8, dy: 0, cgPhase: .began, t: t, base: base)
        for _ in 0..<15 { // 68 pt left at 80 pt/s -> below 70.56 pt
            t += 0.05
            _ = qaSendScroll(at: pt, in: window, dx: -4, dy: 0, cgPhase: .changed, t: t, base: base)
        }
        XCTAssertEqual(haptics, 0)
        XCTAssertEqual(browser.spaceSwipe.thresholdCrossedCount, 0)
        // Cross above (+1 direction) -> 1.
        t += 0.05
        _ = qaSendScroll(at: pt, in: window, dx: -4, dy: 0, cgPhase: .changed, t: t, base: base) // 72 pt left
        XCTAssertEqual(haptics, 1, "1st crossing into +1 commit")
        XCTAssertEqual(browser.spaceSwipe.thresholdCrossedCount, 1)
        XCTAssertLessThan(-browser.rootView.sidebar.swipeOffset, 30, "Damped preview stays ~1:3 even past commit threshold")
        // Continue past threshold -> zero spam.
        for _ in 0..<5 {
            t += 0.05
            _ = qaSendScroll(at: pt, in: window, dx: -10, dy: 0, cgPhase: .changed, t: t, base: base) // 122 pt left
        }
        XCTAssertEqual(haptics, 1, "Zero spam while continuing above +1 threshold")
        // Reverse below threshold -> 2.
        t += 0.05
        _ = qaSendScroll(at: pt, in: window, dx: 72, dy: 0, cgPhase: .changed, t: t, base: base) // 50 pt left
        XCTAssertEqual(haptics, 2, "2nd flip dropping below +1 threshold")
        // Cross above again -> 3.
        t += 0.05
        _ = qaSendScroll(at: pt, in: window, dx: -30, dy: 0, cgPhase: .changed, t: t, base: base) // 80 pt left
        XCTAssertEqual(haptics, 3, "3rd flip crossing back above +1 threshold")
        // Reverse below again -> 4.
        t += 0.05
        _ = qaSendScroll(at: pt, in: window, dx: 40, dy: 0, cgPhase: .changed, t: t, base: base) // 40 pt left
        XCTAssertEqual(haptics, 4, "4th flip dropping below +1 threshold")
        // Cross zero slowly into opposite direction (-1), staying below 70.56 pt and below speed threshold:
        // 3 pt / 0.05 s -> 3 samples in 0.12 s window = 9 pt / 0.10 s = 90 pt/s;
        // after 34 steps (+102 pt), net = 62 pt right -> 62 + 0.5*90 = 107 < 137.5 -> still 4.
        for _ in 0..<34 {
            t += 0.05
            _ = qaSendScroll(at: pt, in: window, dx: 3, dy: 0, cgPhase: .changed, t: t, base: base)
        }
        XCTAssertEqual(haptics, 4, "Crossing zero below opposite commit threshold does not fire yet")
        // Cross opposite (-1) commit threshold (72 pt right >= 70.56 pt) -> 5.
        t += 0.05
        _ = qaSendScroll(at: pt, in: window, dx: 10, dy: 0, cgPhase: .changed, t: t, base: base) // 72 pt right
        XCTAssertEqual(haptics, 5, "5th flip crossing into opposite (-1) commit threshold")
        // Continue further right -> zero spam.
        for _ in 0..<4 {
            t += 0.05
            _ = qaSendScroll(at: pt, in: window, dx: 12, dy: 0, cgPhase: .changed, t: t, base: base)
        }
        XCTAssertEqual(haptics, 5, "Zero spam while continuing above -1 threshold")
        _ = qaSendScroll(at: pt, in: window, dx: 0, dy: 0, cgPhase: .ended, t: t + 0.01, base: base)
        XCTAssertEqual(haptics, 5, "No extra haptic on .ended")
        browser.spaceSlide.advance(toFraction: 1)
        XCTAssertEqual(browser.currentSpaceID, spaces[2].id, "Committed in opposite direction (-1)")

        // 4b. Quick flick that claims AND crosses threshold on the claiming event -> fires once, not again on .ended.
        browser.switchToSpace(spaces[0].id)
        haptics = 0
        let countBeforeQuick = browser.spaceSwipe.thresholdCrossedCount
        t += 0.5
        // Single .began with 0 delta (undecided), then single .changed with dx=-35 in 10 ms -> claims AND crosses (35 + 0.5*875 = 472.5 >= 137.5).
        _ = qaSendScroll(at: pt, in: window, dx: 0, dy: 0, cgPhase: .began, t: t, base: base)
        t += 0.01
        _ = qaSendScroll(at: pt, in: window, dx: -35, dy: 0, cgPhase: .changed, t: t, base: base)
        XCTAssertTrue(browser.spaceSwipe.isTracking)
        XCTAssertEqual(haptics, 1, "Claiming event crossing threshold fires haptic once")
        XCTAssertEqual(browser.spaceSwipe.thresholdCrossedCount, countBeforeQuick + 1)
        _ = qaSendScroll(at: pt, in: window, dx: 0, dy: 0, cgPhase: .ended, t: t + 0.01, base: base)
        XCTAssertEqual(haptics, 1, "No duplicate haptic on .ended")
        browser.spaceSlide.advance(toFraction: 1)
        XCTAssertEqual(browser.currentSpaceID, spaces[1].id)

        // 4c. Single-Space rubber-band drag (even huge 500 pt pull) -> thresholdCrossedCount == 0.
        let singleWindow = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let singleBrowser = try self.browser
        XCTAssertEqual(try self.workspace.spaces.count, 1)
        var singleHaptics = 0
        singleBrowser.spaceSwipe.onThresholdCrossed = { singleHaptics += 1 }
        defer { singleBrowser.spaceSwipe.onThresholdCrossed = nil }
        let singlePt = qaSidebarPoint(singleBrowser)
        _ = qaSendScroll(at: singlePt, in: singleWindow, dx: -25, dy: 0, cgPhase: .began, t: 0.0, base: base)
        for i in 1...19 { // 500 pt total pull
            _ = qaSendScroll(at: singlePt, in: singleWindow, dx: -25, dy: 0, cgPhase: .changed, t: Double(i) * 0.01, base: base)
            if i == 5 { // 150 pt
                let sidebar = singleBrowser.rootView.sidebar
                let withANeighbour = SpaceSwipeModel.dampedPreviewProgress(travel: 150, width: sidebar.bounds.width) * sidebar.bounds.width
                XCTAssertLessThan(abs(sidebar.swipeOffset), withANeighbour * 0.3, "One Space alone resists more than a drag towards another")
            }
        }
        _ = qaSendScroll(at: singlePt, in: singleWindow, dx: 0, dy: 0, cgPhase: .ended, t: 0.21, base: base)
        singleBrowser.spaceSlide.advance(toFraction: 1)
        XCTAssertEqual(singleHaptics, 0, "500 pt single-Space rubber-band drag must never fire haptic callback")
        XCTAssertEqual(singleBrowser.spaceSwipe.thresholdCrossedCount, 0, "500 pt single-Space rubber-band thresholdCrossedCount == 0")
        qaAssertSlideAndPushClean(singleBrowser, "500pt single-Space rubber band")
    }

    /// Real MacBook Pro trackpad trace regression:
    /// 1) `began` with small horizontal delta (`dx = -6, dy = 0`) claims on Frame 1 (`consumed = true`) so NSScrollView never enters its scroll loop.
    /// 2) Repeated `began` without intervening `.mayBegin` (`dx = -2, -2, -2`) continues `.undecided` instead of wiping to zero, claims, and switches.
    /// 3) Non-overflowing sidebar disables `verticalScrollElasticity` (`.none`); overflowing sidebar enables `.allowed`.
    /// 4) Buffered `.undecided` vertical scroll over a scrollable list replays `began` + `changed` cleanly to NSScrollView on rejection.
    func testRealTrackpadSmallBeganAndUndecidedBuffering() throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let (browser, spaces) = try qaThreeSpaces()
        let sidebar = browser.rootView.sidebar
        let pt = qaSidebarPoint(browser)
        let base = UInt64(ProcessInfo.processInfo.systemUptime * 1_000_000_000)
        var t = 0.0

        // Short list: vertical elasticity must be .none (no vertical rubber-band bounce).
        window.layoutIfNeeded()
        XCTAssertEqual(sidebar.scrollView.verticalScrollElasticity, NSScrollView.Elasticity.none, "Non-overflowing tab list disables vertical elasticity")

        // 1. Small clean-horizontal began (`dx = -6, dy = 0`) claims immediately on Frame 1.
        _ = qaSendScroll(at: pt, in: window, dx: 0, dy: 0, cgPhase: .mayBegin, t: t, base: base)
        t += 0.008
        _ = qaSendScroll(at: pt, in: window, dx: -6, dy: 0, cgPhase: .began, t: t, base: base)
        XCTAssertTrue(browser.spaceSwipe.isTracking, "dx=-6, dy=0 on .began must claim on Frame 1 (like Zen)")
        for i in 1...6 {
            _ = qaSendScroll(at: pt, in: window, dx: -25, dy: 1, cgPhase: .changed, t: t + Double(i) * 0.008, base: base)
        }
        _ = qaSendScroll(at: pt, in: window, dx: 0, dy: 0, cgPhase: .ended, t: t + 0.06, base: base)
        browser.spaceSlide.advance(toFraction: 1)
        XCTAssertEqual(browser.currentSpaceID, spaces[1].id, "Small horizontal .began swipe switches to Space 1")

        // 2. Repeated .began without intervening .mayBegin (`dx = -2, -2`) accumulates instead of wiping to zero.
        t += 0.3
        _ = qaSendScroll(at: pt, in: window, dx: 0, dy: 0, cgPhase: .mayBegin, t: t, base: base)
        t += 0.008
        _ = qaSendScroll(at: pt, in: window, dx: -2, dy: 0, cgPhase: .began, t: t, base: base)
        XCTAssertTrue(browser.spaceSwipe.isUndecided, "dx=-2 stays undecided (buffered, hidden from NSScrollView)")
        t += 0.008
        _ = qaSendScroll(at: pt, in: window, dx: -2, dy: 0, cgPhase: .began, t: t, base: base)
        XCTAssertTrue(browser.spaceSwipe.isTracking, "Repeated .began accumulates (-2 + -2 = -4 >= 3) and claims instead of wiping")
        for i in 1...6 {
            _ = qaSendScroll(at: pt, in: window, dx: -25, dy: 0, cgPhase: .changed, t: t + Double(i) * 0.008, base: base)
        }
        _ = qaSendScroll(at: pt, in: window, dx: 0, dy: 0, cgPhase: .ended, t: t + 0.06, base: base)
        browser.spaceSlide.advance(toFraction: 1)
        XCTAssertEqual(browser.currentSpaceID, spaces[2].id, "Repeated-.began swipe switches cleanly to Space 2")

        // 3. Overflowing list re-enables verticalScrollElasticity = .allowed and replays buffered vertical start.
        browser.switchToSpace(spaces[0].id)
        let workspace = try self.workspace
        for i in 0..<30 {
            _ = workspace.openTab(url: URL(string: "https://example.com/rt\(i)"), in: spaces[0], load: false)
        }
        browser.reloadSidebar()
        window.layoutIfNeeded()
        XCTAssertEqual(sidebar.scrollView.verticalScrollElasticity, NSScrollView.Elasticity.allowed, "Overflowing tab list enables vertical elasticity")
        sidebar.scrollView.contentView.scroll(to: .zero)
        sidebar.scrollView.reflectScrolledClipView(sidebar.scrollView.contentView)
        let scrollPt = browser.rootView.convert(
            NSPoint(x: sidebar.scrollView.bounds.midX, y: sidebar.scrollView.bounds.midY),
            from: sidebar.scrollView
        )
        let browserWindow = try XCTUnwrap(window as? BrowserWindow)
        let replayedBefore = browserWindow.replayedScrollEventCount
        t += 0.3
        _ = qaSendScroll(at: scrollPt, in: window, dx: 0, dy: 0, cgPhase: .mayBegin, t: t, base: base)
        t += 0.008
        _ = qaSendScroll(at: scrollPt, in: window, dx: 0, dy: -6, cgPhase: .began, t: t, base: base)
        XCTAssertTrue(browser.spaceSwipe.isUndecided, "Small vertical start buffered briefly")
        XCTAssertEqual(browserWindow.replayedScrollEventCount, replayedBefore, "Buffered event not replayed while undecided")
        t += 0.008
        _ = qaSendScroll(at: scrollPt, in: window, dx: 0, dy: -30, cgPhase: .changed, t: t, base: base)
        XCTAssertTrue(browser.spaceSwipe.isRejected, "Clearly vertical scroll rejects and replays buffered .began to NSScrollView")
        XCTAssertEqual(browserWindow.replayedScrollEventCount, replayedBefore + 1, "Buffered .began event replayed cleanly on vertical rejection")
        _ = qaSendScroll(at: scrollPt, in: window, dx: 0, dy: -30, cgPhase: .changed, t: t + 0.008, base: base)
        _ = qaSendScroll(at: scrollPt, in: window, dx: 0, dy: 0, cgPhase: .ended, t: t + 0.016, base: base)
        XCTAssertEqual(browser.currentSpaceID, spaces[0].id)
    }
}
