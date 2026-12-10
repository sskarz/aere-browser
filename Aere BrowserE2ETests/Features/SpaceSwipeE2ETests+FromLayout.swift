@testable import Aere_Browser
import AppKit
import CoreFoundation
import CoreGraphics
import Foundation
import QuartzCore
import SwiftUI
import WebKit
import XCTest

/// Moved from SpaceSwipeFromLayoutE2ETests (Features/Pending/SpaceSwipeFromLayoutE2ETests.swift); its tests are scenarios of SpaceSwipeE2ETests.
@MainActor
extension SpaceSwipeE2ETests {


    /// What must not switch Spaces: a gesture that starts over the page and moves over the sidebar, a diagonal,
    /// a swipe during a sidebar drag or with the Command Bar open; a Space switch in the middle of a swipe ends the
    /// swipe (no second jump); a gesture whose end never came doesn't leave its offset, hint or bezel colour behind;
    /// rapid swipes land where they should; a page gesture's momentum after a claimed swipe is the page's.
    func scenarioSwipeRefusalsMidSwipeSwitchLostEndAndRapidSwipes() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let (browser, spaces) = try threeSpaces()
        let a = try await openTabAndWait(fixtureURL("/page-a"))
        let b = try await openTabAndWait(fixtureURL("/page-b"))
        let root = browser.rootView
        let point = sidebarCenter(browser)
        let pagePoint = root.container.convert(NSPoint(x: root.container.bounds.midX, y: root.container.bounds.midY), to: nil)
        var claimed = browser.spaceSwipe.claimedEvents

        // Starts over the page, carries on over the sidebar: never ours.
        scroll(at: pagePoint, in: window, dx: -4, phase: .began)
        for _ in 0..<10 { scroll(at: point, in: window, dx: -20, phase: .changed) }
        scroll(at: point, in: window, phase: .ended)
        XCTAssertEqual(browser.spaceSwipe.claimedEvents, claimed)
        XCTAssertEqual(browser.currentSpaceID, spaces[0].id)

        // Updated for scroll-aware recognition: over a genuinely scrollable tab list (overflowing scrollView), a 45°
        // diagonal is a scroll, not a swipe; a mostly sideways one (3:1) is a swipe.
        let workspace = try workspace
        let extras = (0..<25).map { workspace.openTab(url: URL(string: "https://example.com/scroll-\($0)"), in: spaces[0], load: false) }
        browser.reloadSidebar()
        window.layoutIfNeeded()
        swipe(at: point, in: window, dx: -12, dy: -12, steps: 10)
        XCTAssertEqual(browser.spaceSwipe.claimedEvents, claimed, "A 45° diagonal over a scrollable list isn't claimed")
        XCTAssertEqual(browser.currentSpaceID, spaces[0].id)
        for extra in extras { workspace.closeItem(extra.id) }
        browser.reloadSidebar()
        window.layoutIfNeeded()
        swipe(at: point, in: window, dx: -15, dy: -5, steps: 8)
        XCTAssertEqual(browser.currentSpaceID, spaces[1].id, "Mostly sideways switches")
        swipe(at: point, in: window, dx: 15, dy: 5, steps: 8)
        XCTAssertEqual(browser.currentSpaceID, spaces[0].id)

        // During a drag in the sidebar.
        browser.switchToSpace(spaces[0].id)
        let rowA = try row(a.id, in: window), rowB = try row(b.id, in: window)
        _ = rowB
        let start = rowA.convert(NSPoint(x: rowA.bounds.midX, y: rowA.bounds.midY), to: nil)
        driver.pressAndDrag(from: start, through: [NSPoint(x: start.x, y: start.y - 30)], in: window)
        XCTAssertNotNil(root.sidebar.press)
        claimed = browser.spaceSwipe.claimedEvents
        swipe(at: point, in: window, dx: -20, steps: 8)
        XCTAssertEqual(browser.spaceSwipe.claimedEvents, claimed, "Not while a row is being dragged")
        XCTAssertEqual(browser.currentSpaceID, spaces[0].id)
        driver.release(at: start, in: window)

        // With the Command Bar open.
        browser.showCommandBar(.newTab)
        XCTAssertTrue(browser.commandBar.isVisible)
        swipe(at: point, in: window, dx: -20, steps: 8)
        XCTAssertEqual(browser.spaceSwipe.claimedEvents, claimed, "Not while the Command Bar is open")
        XCTAssertEqual(browser.currentSpaceID, spaces[0].id)
        XCTAssertTrue(browser.commandBar.isVisible, "The Command Bar stays")
        browser.commandBar.dismiss()

        // A Space switch in the middle of a swipe (a dot clicked, a command): the swipe ends there.
        swipe(at: point, in: window, dx: -14, steps: 6, end: false)
        XCTAssertTrue(browser.spaceSwipe.isTracking)
        XCTAssertEqual(browser.spaceSlide.preview?.accessibilityValue() as? String, "Work")
        browser.switchToSpace(spaces[1].id)
        XCTAssertFalse(browser.spaceSwipe.isTracking, "The switch ends the swipe")
        assertSwipeVisualsClear(browser, "Nothing left of the swipe")
        for _ in 0..<6 { scroll(at: point, in: window, dx: -14, phase: .changed) }
        scroll(at: point, in: window, phase: .ended)
        XCTAssertEqual(browser.currentSpaceID, spaces[1].id, "No second jump to the Space after")
        assertSwipeVisualsClear(browser, "Still clear")

        // A claimed gesture whose end never came, then a new (vertical) one: nothing stays behind.
        swipe(at: point, in: window, dx: -14, steps: 6, end: false)
        XCTAssertTrue(browser.spaceSwipe.isTracking)
        XCTAssertNotEqual(root.sidebar.swipeOffset, 0)
        swipe(at: point, in: window, dx: 0, dy: -14, steps: 4)
        XCTAssertFalse(browser.spaceSwipe.isTracking)
        assertSwipeVisualsClear(browser, "A lost end doesn't leave the swipe on screen")
        XCTAssertEqual(browser.currentSpaceID, spaces[1].id)

        // Rapid swipes (round 3: the ends wrap): next, next (wraps to the first), previous (wraps to the last), previous ×2.
        let expected = [spaces[2].id, spaces[0].id, spaces[2].id, spaces[1].id, spaces[0].id]
        for (index, fingersLeft) in [true, true, false, false, false].enumerated() {
            swipe(at: point, in: window, dx: fingersLeft ? -40 : 40, steps: 4)
            XCTAssertEqual(browser.currentSpaceID, expected[index], "Rapid swipe \(index)")
            assertSwipeVisualsClear(browser, "After rapid swipe \(index)")
        }

        // After a claimed swipe, a page gesture's momentum belongs to the page.
        swipe(at: point, in: window, dx: -40, steps: 4)
        XCTAssertEqual(browser.currentSpaceID, spaces[1].id)
        claimed = browser.spaceSwipe.claimedEvents
        swipe(at: pagePoint, in: window, dx: 0, dy: -20, steps: 3)
        scroll(at: pagePoint, in: window, dy: -10, phase: .none, momentum: .begin)
        scroll(at: pagePoint, in: window, dy: -5, phase: .none, momentum: .continue)
        scroll(at: pagePoint, in: window, phase: .none, momentum: .end)
        XCTAssertEqual(browser.spaceSwipe.claimedEvents, claimed, "The page's momentum isn't swallowed")
        XCTAssertEqual(browser.currentSpaceID, spaces[1].id)
        XCTAssertFalse(NSApp.isActive)
    }

    /// Natural scrolling on and off: the swipe follows the fingers either way (fingers left = next Space, the
    /// sidebar's contents move left), with the sidebar on either side. One Space: a rubber band both ways.
    func scenarioSwipeFollowsTheFingersWithNaturalScrollingOnOrOffAndOneSpace() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        let root = browser.rootView
        _ = try await openTabAndWait(fixtureURL("/page-a"))

        // One Space: nothing to swipe to either way.
        XCTAssertEqual(try workspace.spaces.count, 1)
        let only = browser.currentSpaceID
        for fingersLeft in [true, false] {
            swipe(at: sidebarCenter(browser), in: window, dx: fingersLeft ? -14 : 14, steps: 8, end: false)
            XCTAssertTrue(browser.spaceSwipe.isTracking)
            let width = root.sidebar.bounds.width
            let expectedShift = SpaceSwipeModel.dampedPreviewProgress(travel: CGFloat(7 + 14 * 8), width: width) * SpaceSwipeModel.rubberBand * width
            XCTAssertEqual(abs(root.sidebar.swipeOffset), expectedShift, accuracy: 1, "Damped rubber band")
            XCTAssertNil(browser.spaceSlide.preview)
            scroll(at: sidebarCenter(browser), in: window, phase: .ended)
            XCTAssertEqual(browser.currentSpaceID, only)
            XCTAssertEqual(browser.spaceSwipe.lastOutcome, .cancelled)
            assertSwipeVisualsClear(browser, "Springs back")
        }

        let (_, spaces) = try threeSpaces()
        for right in [false, true] {
            AereSettings.shared.setSidebarOnRight(right)
            let point = sidebarCenter(browser)
            for natural in [true, false] {
                browser.switchToSpace(spaces[0].id)
                // Fingers moving left: a negative delta with natural scrolling, a positive one without.
                let fingersLeft: Int32 = natural ? -14 : 14
                swipe(at: point, in: window, dx: fingersLeft, steps: 8, end: false, natural: natural)
                XCTAssertTrue(browser.spaceSwipe.isTracking)
                XCTAssertLessThan(root.sidebar.swipeOffset, 0, "The contents follow the fingers left (natural \(natural), right \(right))")
                XCTAssertEqual(browser.spaceSlide.preview?.accessibilityValue() as? String, "Work", "The next Space comes in")
                scroll(at: point, in: window, phase: .ended, natural: natural)
                XCTAssertEqual(browser.currentSpaceID, spaces[1].id, "Fingers left = next Space (natural \(natural), right \(right))")
                // And back with the fingers moving right.
                swipe(at: point, in: window, dx: -fingersLeft, steps: 8, natural: natural)
                XCTAssertEqual(browser.currentSpaceID, spaces[0].id, "Fingers right = previous Space (natural \(natural))")
            }
        }
        AereSettings.shared.setSidebarOnRight(false)
        XCTAssertFalse(NSApp.isActive)
    }
    // MARK: Helpers

    private func row(_ id: UUID, in window: NSWindow) throws -> TabRowView {
        try XCTUnwrap(driver.findView(identifier: "aere.tabRow.\(id.uuidString)", in: window) as? TabRowView, "No row for \(id)")
    }

    // MARK: Swipes

    private enum ScrollPhase: Int64 { case none = 0, began = 1, changed = 2, ended = 4, cancelled = 8 }
    private enum Momentum: Int64 { case none = 0, begin = 1, `continue` = 2, end = 3 }

    /// One trackpad scroll event at `point` (window coordinates), as `SpaceSwipeSmokeE2ETests` makes them. `natural`
    /// sets `isDirectionInvertedFromDevice` (CGEvent field 137): with it, `dx` < 0 is the fingers moving left.
    private func scroll(at point: NSPoint, in window: NSWindow, dx: Int32 = 0, dy: Int32 = 0, phase: ScrollPhase,
                        momentum: Momentum = .none, natural: Bool = true) {
        guard let cg = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: dy, wheel2: dx,
                               wheel3: 0) else { return XCTFail("No scroll event") }
        let screen = window.convertPoint(toScreen: point)
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        cg.location = CGPoint(x: screen.x, y: primaryHeight - screen.y)
        cg.timestamp = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
        cg.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
        cg.setIntegerValueField(.scrollWheelEventPointDeltaAxis1, value: Int64(dy))
        cg.setIntegerValueField(.scrollWheelEventPointDeltaAxis2, value: Int64(dx))
        cg.setIntegerValueField(.scrollWheelEventScrollPhase, value: phase.rawValue)
        cg.setIntegerValueField(.scrollWheelEventMomentumPhase, value: momentum.rawValue)
        cg.setIntegerValueField(.mouseEventWindowUnderMousePointer, value: Int64(window.windowNumber))
        cg.setIntegerValueField(.mouseEventWindowUnderMousePointerThatCanHandleThisEvent, value: Int64(window.windowNumber))
        if natural, let inverted = CGEventField(rawValue: 137) { cg.setIntegerValueField(inverted, value: 1) }
        guard let event = NSEvent(cgEvent: cg) else { return XCTFail("No NSEvent") }
        XCTAssertEqual(event.isDirectionInvertedFromDevice, natural)
        window.sendEvent(event)
    }

    private func swipe(at point: NSPoint, in window: NSWindow, dx: Int32, dy: Int32 = 0, steps: Int, end: Bool = true,
                       natural: Bool = true) {
        scroll(at: point, in: window, dx: dx / 2, dy: dy / 2, phase: .began, natural: natural)
        for _ in 0..<steps { scroll(at: point, in: window, dx: dx, dy: dy, phase: .changed, natural: natural) }
        if end { scroll(at: point, in: window, phase: .ended, natural: natural) }
    }

    private func sidebarCenter(_ browser: BrowserWindowController) -> NSPoint {
        let sidebar = browser.rootView.sidebar
        return sidebar.convert(NSPoint(x: sidebar.bounds.midX, y: sidebar.bounds.midY), to: nil)
    }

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

    private func assertSwipeVisualsClear(_ browser: BrowserWindowController, _ message: String,
                                         file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(browser.rootView.sidebar.swipeOffset, 0, message, file: file, line: line)
        XCTAssertNil(browser.spaceSlide.preview, message, file: file, line: line)
        XCTAssertNil(browser.rootView.bezel.lookOverlay, message, file: file, line: line)
        XCTAssertNil(browser.rootView.sidebar.lookOverlay, message, file: file, line: line)
        XCTAssertFalse(browser.spaceSlide.hasClock, message, file: file, line: line)
    }
}
