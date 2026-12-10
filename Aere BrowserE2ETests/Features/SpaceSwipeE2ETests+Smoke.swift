@testable import Aere_Browser
import AppKit
import CoreGraphics
import Foundation
import XCTest

/// Moved from SpaceSwipeSmokeE2ETests (Smoke/SpaceSwipeSmokeE2ETests.swift); its tests are scenarios of SpaceSwipeE2ETests.
/// (original class comment)
/// (M13a) Two-finger swipes over the sidebar move between Spaces. The gestures are real scroll-wheel events: a
/// `CGEvent` scroll event with the trackpad's fields (continuous, scroll phase, momentum phase, the window under
/// the pointer), turned into an `NSEvent` and sent through `window.sendEvent`, the way AppKit delivers a trackpad
/// swipe. What can't be driven in-process: the real trackpad's gesture recognition and macOS's own "swipe between
/// pages" setting (WebKit's back/forward swipe over the page is only checked as "not claimed here").
@MainActor
extension SpaceSwipeE2ETests {
    // CGScrollPhase / CGMomentumScrollPhase raw values.
    private enum Phase: Int64 {
        case none = 0, began = 1, changed = 2, ended = 4, cancelled = 8, mayBegin = 128
    }

    private enum Momentum: Int64 {
        case none = 0, begin = 1, `continue` = 2, end = 3
    }

    /// One trackpad scroll event at `point` (window coordinates). `dx` < 0 = fingers moving left.
    private func scrollEvent(at point: NSPoint, in window: NSWindow, dx: Int32, dy: Int32, phase: Phase,
                             momentum: Momentum = .none, continuous: Bool = true) -> NSEvent? {
        guard let cg = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: dy, wheel2: dx,
                               wheel3: 0) else { return nil }
        let screen = window.convertPoint(toScreen: point)
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        cg.location = CGPoint(x: screen.x, y: primaryHeight - screen.y)
        // A CGEvent-made scroll event has no time (0); NSEvent reads the field as nanoseconds since boot.
        cg.timestamp = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
        cg.setIntegerValueField(.scrollWheelEventIsContinuous, value: continuous ? 1 : 0)
        cg.setIntegerValueField(.scrollWheelEventPointDeltaAxis1, value: Int64(dy))
        cg.setIntegerValueField(.scrollWheelEventPointDeltaAxis2, value: Int64(dx))
        cg.setIntegerValueField(.scrollWheelEventScrollPhase, value: phase.rawValue)
        cg.setIntegerValueField(.scrollWheelEventMomentumPhase, value: momentum.rawValue)
        cg.setIntegerValueField(.mouseEventWindowUnderMousePointer, value: Int64(window.windowNumber))
        cg.setIntegerValueField(.mouseEventWindowUnderMousePointerThatCanHandleThisEvent, value: Int64(window.windowNumber))
        // (M13a QA, #203) Natural scrolling, as macOS ships: the deltas follow the fingers
        // (`isDirectionInvertedFromDevice`, CGEvent field 137, which has no public name).
        if let inverted = CGEventField(rawValue: 137) { cg.setIntegerValueField(inverted, value: 1) }
        return NSEvent(cgEvent: cg)
    }

    private func send(at point: NSPoint, in window: NSWindow, dx: Int32 = 0, dy: Int32 = 0, phase: Phase,
                      momentum: Momentum = .none, continuous: Bool = true) {
        guard let event = scrollEvent(at: point, in: window, dx: dx, dy: dy, phase: phase, momentum: momentum,
                                      continuous: continuous) else {
            XCTFail("Could not make a scroll event")
            return
        }
        window.sendEvent(event)
    }

    /// A whole gesture: began, `steps` changes of `step` each, then ended (unless `end` is false).
    private func swipe(at point: NSPoint, in window: NSWindow, step: Int32, steps: Int, vertical: Bool = false,
                       end: Bool = true) {
        let (dx, dy) = vertical ? (Int32(0), step) : (step, Int32(0))
        send(at: point, in: window, dx: dx / 2, dy: dy / 2, phase: .began)
        for _ in 0..<steps { send(at: point, in: window, dx: dx, dy: dy, phase: .changed) }
        if end { send(at: point, in: window, phase: .ended) }
    }

    private func sidebarPoint(_ browser: BrowserWindowController) -> NSPoint {
        let sidebar = browser.rootView.sidebar
        return sidebar.convert(NSPoint(x: sidebar.bounds.midX, y: sidebar.bounds.midY), to: nil)
    }

    private func hint(_ browser: BrowserWindowController) -> String? {
        browser.spaceSlide.preview?.accessibilityValue() as? String ?? ""
    }

    /// Three Spaces, the first one current.
    private func threeSpaces() throws -> (BrowserWindowController, [Space]) {
        let browser = try browser
        let workspace = try workspace
        _ = try workspace.createSpace(name: "Work", theme: .blue)
        _ = try workspace.createSpace(name: "Play", theme: .green)
        let spaces = workspace.spaces
        XCTAssertGreaterThanOrEqual(spaces.count, 3)
        browser.switchToSpace(spaces[0].id)
        return (browser, spaces)
    }

    // MARK: Tests

    /// The synthesized events are what AppKit makes of a trackpad swipe: phases, continuous deltas, and the
    /// location in our window.
    func scenarioSynthesizedTrackpadEventsCarryPhasesDeltasAndLocation() throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        let point = sidebarPoint(browser)
        let began = try XCTUnwrap(scrollEvent(at: point, in: window, dx: -8, dy: 0, phase: .began))
        XCTAssertEqual(began.type, .scrollWheel)
        XCTAssertTrue(began.hasPreciseScrollingDeltas)
        XCTAssertEqual(began.phase, .began)
        XCTAssertTrue(began.momentumPhase.isEmpty)
        XCTAssertEqual(began.scrollingDeltaX, -8, accuracy: 0.5)
        XCTAssertTrue(began.isDirectionInvertedFromDevice, "Natural scrolling: the deltas follow the fingers")
        XCTAssertEqual(began.timestamp, ProcessInfo.processInfo.systemUptime, accuracy: 0.5, "Stamped with the time it happened")
        // Made in-process, the event has no window yet (the window server sets it on real delivery), so its
        // location is on the screen; the window converts it (BrowserWindowController.handlePointerEvent).
        if began.window == nil {
            let inWindow = window.convertPoint(fromScreen: began.locationInWindow)
            XCTAssertEqual(inWindow.x, point.x, accuracy: 1)
            XCTAssertEqual(inWindow.y, point.y, accuracy: 1)
        } else {
            XCTAssertIdentical(began.window, window)
            XCTAssertEqual(began.locationInWindow.x, point.x, accuracy: 1)
            XCTAssertEqual(began.locationInWindow.y, point.y, accuracy: 1)
        }
        let momentum = try XCTUnwrap(scrollEvent(at: point, in: window, dx: -3, dy: 0, phase: .none, momentum: .continue))
        XCTAssertTrue(momentum.phase.isEmpty)
        XCTAssertEqual(momentum.momentumPhase, .changed)
        let wheel = try XCTUnwrap(scrollEvent(at: point, in: window, dx: 0, dy: -3, phase: .none, continuous: false))
        XCTAssertFalse(wheel.hasPreciseScrollingDeltas)
        XCTAssertTrue(wheel.phase.isEmpty)
    }

    /// A horizontal swipe over the sidebar: the sidebar's contents follow the fingers, the next Space's name comes
    /// in from that edge and the bezel fills with its colour; letting go past 30 % switches. Its momentum is
    /// swallowed (it doesn't carry on to the Space after). The other way goes back; at the first Space it wraps
    /// to the last.
    func scenarioSwipeOverTheSidebarMovesBetweenSpacesWithTheBezelFollowing() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let (browser, spaces) = try threeSpaces()
        let root = browser.rootView
        let point = sidebarPoint(browser)
        let width = root.sidebar.bounds.width

        // Fingers left, held mid-way.
        swipe(at: point, in: window, step: -12, steps: 8, end: false)
        XCTAssertTrue(browser.spaceSwipe.isTracking, "Claimed as a Space swipe")
        let travelled = CGFloat(6 + 12 * 8)
        let expectedProgress = SpaceSwipeModel.dampedPreviewProgress(travel: travelled, width: width)
        let expectedShift = expectedProgress * width
        XCTAssertEqual(root.sidebar.swipeOffset, -expectedShift, accuracy: 1, "The contents follow Zen's damped ~1:3 curve")
        XCTAssertLessThan(expectedShift, travelled)
        XCTAssertEqual(hint(browser), "Work", "The next Space comes in")
        // (#470) The next Space's look is laid over the ring at the progress' opacity; its sidebar comes in from the
        // trailing edge.
        let overlay = try XCTUnwrap(root.bezel.lookOverlay)
        XCTAssertEqual(overlay.look.theme, .blue)
        XCTAssertEqual(overlay.alphaValue, expectedProgress, accuracy: 0.01)
        let preview = try XCTUnwrap(browser.spaceSlide.preview)
        XCTAssertEqual(preview.frame.minX, width - expectedShift, accuracy: 1)
        XCTAssertEqual(browser.currentSpaceID, spaces[0].id, "Nothing switched yet")
        saveSnapshot(window: window, "m13a-swipe-mid")

        // Letting go switches, and everything springs back.
        send(at: point, in: window, phase: .ended)
        XCTAssertEqual(browser.currentSpaceID, spaces[1].id, "Swiped to the next Space")
        XCTAssertEqual(browser.spaceSwipe.lastOutcome, .next)
        XCTAssertEqual(root.sidebar.swipeOffset, 0)
        XCTAssertEqual(hint(browser), "")
        XCTAssertNil(root.bezel.lookOverlay)
        XCTAssertEqual(driver.findView(identifier: "aere.spaceBezel", in: window)?.accessibilityValue() as? String,
                       SpaceTheme.blue.rawValue, "The bezel shows the new Space")

        // The momentum after it is swallowed and switches nothing.
        let claimed = browser.spaceSwipe.claimedEvents
        send(at: point, in: window, dx: -20, phase: .none, momentum: .begin)
        send(at: point, in: window, dx: -10, phase: .none, momentum: .continue)
        send(at: point, in: window, dx: 0, phase: .none, momentum: .end)
        XCTAssertEqual(browser.spaceSwipe.claimedEvents, claimed + 3, "Momentum belongs to the swipe")
        XCTAssertEqual(browser.currentSpaceID, spaces[1].id)

        // Fingers right: back to the first Space.
        swipe(at: point, in: window, step: 14, steps: 8)
        XCTAssertEqual(browser.currentSpaceID, spaces[0].id, "Swiped back")
        XCTAssertEqual(browser.spaceSwipe.lastOutcome, .previous)

        // Round 3: nothing is "before the first Space" any more: fingers right at the first Space wrap to the last
        // (the rubber band is for a window with one Space, see InteractiveSpaceSwipeSmokeE2ETests).
        swipe(at: point, in: window, step: 14, steps: 8)
        XCTAssertEqual(browser.currentSpaceID, spaces[2].id, "Wrapped to the last Space")
        XCTAssertEqual(browser.spaceSwipe.lastOutcome, .previous)
        XCTAssertEqual(root.sidebar.swipeOffset, 0)
        XCTAssertNil(root.bezel.lookOverlay)
        XCTAssertFalse(NSApp.isActive)
    }

    /// What isn't a Space swipe: a vertical scroll over the sidebar, any swipe over the page (that stays WebKit's
    /// back/forward), a mouse wheel, a short slow swipe, a swipe with an overlay up, and an incognito window's
    /// single Space. A quick short flick does switch.
    func scenarioGesturesThatAreNotSpaceSwipes() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let (browser, spaces) = try threeSpaces()
        _ = try await openTabAndWait(fixtureURL("/page-a"))
        let root = browser.rootView
        let point = sidebarPoint(browser)
        let width = root.sidebar.bounds.width
        var claimed = browser.spaceSwipe.claimedEvents

        // Vertical over the sidebar: left to the list.
        swipe(at: point, in: window, step: -14, steps: 8, vertical: true)
        XCTAssertEqual(browser.spaceSwipe.claimedEvents, claimed, "Vertical scrolls aren't claimed")
        XCTAssertEqual(browser.currentSpaceID, spaces[0].id)

        // Updated for Zen scroll-aware recognition: 14 pt early vertical drift followed by horizontal swipe recovers and
        // switches Spaces (no hair-trigger 10 pt permanent rejection).
        send(at: point, in: window, dy: -4, phase: .began)
        send(at: point, in: window, dy: -10, phase: .changed)
        for _ in 0..<8 { send(at: point, in: window, dx: -20, phase: .changed) }
        send(at: point, in: window, phase: .ended)
        XCTAssertGreaterThan(browser.spaceSwipe.claimedEvents, claimed)
        XCTAssertEqual(browser.currentSpaceID, spaces[1].id)
        browser.switchToSpace(spaces[0].id)
        claimed = browser.spaceSwipe.claimedEvents

        // Over the page: not ours.
        let pagePoint = root.container.convert(NSPoint(x: root.container.bounds.midX, y: root.container.bounds.midY), to: nil)
        swipe(at: pagePoint, in: window, step: -20, steps: 10)
        XCTAssertEqual(browser.spaceSwipe.claimedEvents, claimed, "Over the page the gesture stays back/forward")
        XCTAssertEqual(browser.currentSpaceID, spaces[0].id)

        // Plain vertical mouse wheel (no phases, no Control modifier): scrolls without switching Spaces.
        for _ in 0..<6 { send(at: point, in: window, dy: -10, phase: .none, continuous: false) }
        XCTAssertEqual(browser.spaceSwipe.claimedEvents, claimed)
        XCTAssertEqual(browser.currentSpaceID, spaces[0].id)

        // MayBegin (fingers resting) does nothing.
        send(at: point, in: window, phase: .mayBegin)
        XCTAssertFalse(browser.spaceSwipe.isTracking)

        // A short swipe, held, then let go slowly: springs back.
        let short = Int32(width * 0.2 / 6)
        swipe(at: point, in: window, step: -short, steps: 6, end: false)
        XCTAssertTrue(browser.spaceSwipe.isTracking)
        try await Task.sleep(for: .milliseconds(250))
        send(at: point, in: window, phase: .ended)
        XCTAssertEqual(browser.spaceSwipe.lastOutcome, .cancelled, "Under 30 %, slowly: no switch")
        XCTAssertEqual(browser.currentSpaceID, spaces[0].id)
        XCTAssertEqual(root.sidebar.swipeOffset, 0)

        // The same distance in one quick flick switches.
        swipe(at: point, in: window, step: -short, steps: 6)
        XCTAssertEqual(browser.spaceSwipe.lastOutcome, .next, "A quick flick past 12 % switches")
        XCTAssertEqual(browser.currentSpaceID, spaces[1].id)

        // Cancelled by the system: no switch.
        swipe(at: point, in: window, step: -20, steps: 8, end: false)
        send(at: point, in: window, phase: .cancelled)
        XCTAssertEqual(browser.spaceSwipe.lastOutcome, .cancelled)
        XCTAssertEqual(browser.currentSpaceID, spaces[1].id)

        // An overlay up: not claimed.
        claimed = browser.spaceSwipe.claimedEvents
        browser.showProfileSwitcher()
        XCTAssertNotNil(root.overlay)
        swipe(at: point, in: window, step: -20, steps: 8)
        XCTAssertEqual(browser.spaceSwipe.claimedEvents, claimed, "Not while an overlay is open")
        XCTAssertEqual(browser.currentSpaceID, spaces[1].id)
        browser.dismissOverlay()

        // Incognito has one Space: nothing to swipe to.
        let incognito = AereAppController.shared.openIncognitoWindow()
        let privateWindow = try XCTUnwrap(incognito.window)
        let privatePoint = sidebarPoint(incognito)
        swipe(at: privatePoint, in: privateWindow, step: -20, steps: 8)
        XCTAssertEqual(incognito.spaceSwipe.claimedEvents, 0, "Incognito's single Space doesn't swipe")
        privateWindow.close()
        XCTAssertFalse(NSApp.isActive)
    }

    /// Mid-swipe in Light and Dark (with a custom Space colour on the target), for review.
    func scenarioMidSwipeLookInLightAndDark() async throws {
        for dark in [false, true] {
            let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", dark ? "Dark" : "Light"])
            let (browser, spaces) = try threeSpaces()
            _ = try await openTabAndWait(fixtureURL("/page-a"))
            let point = sidebarPoint(browser)
            swipe(at: point, in: window, step: -14, steps: 7, end: false)
            XCTAssertEqual(hint(browser), spaces[1].name)
            saveSnapshot(window: window, "m13a-swipe-mid-\(dark ? "dark" : "light")")
            send(at: point, in: window, phase: .cancelled)
            XCTAssertEqual(browser.currentSpaceID, spaces[0].id)
        }
    }
}
