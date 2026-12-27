@testable import Aere_Browser
import AppKit
import Foundation
import XCTest

/// (2026-12-27, docs/features/library-push.md) The Library pushes the sidebar and the page aside: together, without a new
/// size for the page, with the window's buttons left where they are; it turns round halfway, and goes on for a hidden sidebar
/// and one on the right. The sidebar beside it works on. The clock is held: every step is asked for.
@MainActor
extension LibraryE2ETests {
    private func holdMotion() {
        AereMotion.durationOverride = 0.4
        AereMotion.holdsClock = true
    }

    private func light(_ window: NSWindow) throws -> CGFloat {
        let light = try XCTUnwrap(driver.findView(identifier: "aere.trafficLights", in: window))
        return light.convert(light.bounds, to: nil).minX
    }

    func testTheLibraryPushesTheSidebarAndThePageAsideTogether() async throws {
        let window = relaunchSession(storageID: UUID(), arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        _ = try await openTabAndWait(fixtureURL("/page-a"))
        holdMotion()
        let root = browser.rootView, push = root.libraryPush
        window.layoutIfNeeded()
        let sidebar = root.sidebar.frame, page = root.container.frame
        let lights = try light(window)

        browser.showLibrary()
        let card = try XCTUnwrap(browser.libraryCard)
        XCTAssertTrue(push.isMoving)
        XCTAssertFalse(push.hasClock, "Held")
        XCTAssertEqual(root.sidebar.frame.minX, sidebar.minX, accuracy: 0.5, "It starts from where everything is")
        for _ in 0..<4 { push.advance(by: 1.0 / 60) }
        let pushed = root.sidebar.frame.minX - sidebar.minX
        XCTAssertGreaterThan(pushed, 20)
        XCTAssertLessThan(pushed, root.libraryWidth)
        XCTAssertEqual(root.container.frame.minX - page.minX, pushed, accuracy: 0.01, "The page goes with the sidebar")
        XCTAssertEqual(root.container.frame.size, page.size, "…as big as it was")
        XCTAssertEqual(card.convert(card.bounds, to: root).maxX, pushed, accuracy: 0.5, "The Library is right behind them")
        XCTAssertEqual(root.sidebar.alphaValue, 1)
        XCTAssertEqual(try light(window), lights, accuracy: 0.5, "The window's buttons stay in their corner")

        AereMotion.finishAll()
        XCTAssertEqual(push.place, 1)
        XCTAssertFalse(push.isMoving)
        XCTAssertEqual(root.sidebar.frame.minX - sidebar.minX, root.libraryWidth, accuracy: 0.5)
        XCTAssertEqual(root.container.frame.size, page.size)
        XCTAssertEqual(try light(window), lights, accuracy: 0.5)
        saveSnapshot(window: window, "library-push-open")

        // Closing, asked for again halfway: it goes on from there, and never jumps.
        browser.dismissOverlay()
        for _ in 0..<4 { push.advance(by: 1.0 / 60) }
        let halfway = push.place
        XCTAssertGreaterThan(halfway, 0.05)
        XCTAssertLessThan(halfway, 0.95)
        browser.showLibrary()
        XCTAssertEqual(push.place, halfway, accuracy: 0.001, "From where it was")
        XCTAssertNotNil(browser.libraryCard)
        AereMotion.finishAll()
        XCTAssertEqual(push.place, 1)
        XCTAssertEqual(root.subviews.filter { $0 is OverlayView }.count, 1, "One Library")

        browser.dismissOverlay()
        AereMotion.finishAll()
        XCTAssertEqual(root.sidebar.frame, sidebar)
        XCTAssertEqual(root.container.frame, page)
        XCTAssertEqual(AereMotion.activeCount, 0, "Nothing goes on")
    }

    func testTheSidebarBesideTheLibraryWorksOnAndATabPutsTheLibraryAway() async throws {
        let window = relaunchSession(storageID: UUID(), arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        let first = try await openTabAndWait(fixtureURL("/page-a"))
        let second = try await openTabAndWait(fixtureURL("/page-b"))
        XCTAssertEqual(browser.selectedTabID, second.id)
        browser.showLibrary()
        window.layoutIfNeeded()
        let row = try XCTUnwrap(driver.findView(identifier: "aere.tabRow.\(first.id.uuidString)", in: window))
        let place = row.convert(NSPoint(x: 60, y: row.bounds.midY), to: nil)
        XCTAssertTrue(try XCTUnwrap(window.contentView).bounds.contains(place), "In sight beside the Library")
        driver.clickInWindow(at: place, in: window)
        XCTAssertEqual(browser.selectedTabID, first.id, "A click on a tab picks it")
        XCTAssertNil(browser.libraryCard, "…and the Library goes")
        XCTAssertEqual(browser.rootView.libraryPush.place, 0)

        // ⌘S while it is open: the sidebar goes, the Library stays.
        browser.showLibrary()
        let root = browser.rootView
        root.setSidebarCollapsed(true, animated: false)
        window.layoutIfNeeded()
        XCTAssertNotNil(browser.libraryCard)
        XCTAssertTrue(root.sidebar.isHidden)
        XCTAssertEqual(root.libraryPush.place, 1)
        browser.dismissOverlay()
        root.setSidebarCollapsed(false, animated: false)
    }

    func testAHiddenSidebarOneOnTheRightAndReduceMotion() async throws {
        let window = relaunchSession(storageID: UUID(), arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        _ = try await openTabAndWait(fixtureURL("/page-a"))
        let root = browser.rootView

        // Hidden: the Library alone pushes the page.
        root.setSidebarCollapsed(true, animated: false)
        window.layoutIfNeeded()
        let page = root.container.frame
        browser.showLibrary()
        window.layoutIfNeeded()
        XCTAssertTrue(root.sidebar.isHidden)
        XCTAssertEqual(root.container.frame.minX - page.minX, root.libraryWidth, accuracy: 0.5)
        XCTAssertEqual(root.container.frame.size, page.size)
        XCTAssertFalse(root.header.isHidden, "The window's buttons come with it")
        browser.dismissOverlay()
        XCTAssertEqual(root.container.frame, page)
        XCTAssertTrue(root.header.isHidden)
        root.setSidebarCollapsed(false, animated: false)

        // On the right: the other way.
        AereSettings.shared.setSidebarOnRight(true)
        defer { AereSettings.shared.setSidebarOnRight(false) }
        window.layoutIfNeeded()
        let right = root.sidebar.frame
        browser.showLibrary()
        window.layoutIfNeeded()
        let card = try XCTUnwrap(browser.libraryCard)
        XCTAssertEqual(card.convert(card.bounds, to: root).maxX, root.bounds.maxX, accuracy: 0.5, "At the window's right edge")
        XCTAssertEqual(right.minX - root.sidebar.frame.minX, root.libraryWidth, accuracy: 0.5)
        saveSnapshot(window: window, "library-push-right")
        AereSettings.shared.setSidebarOnRight(false)
        XCTAssertNil(browser.libraryCard, "It doesn't change sides while it is open")
        XCTAssertEqual(root.libraryPush.place, 0)

        // Reduce Motion: there at once, and it only fades.
        holdMotion()
        AereSettings.shared.setAlwaysReduceMotion(true)
        defer { AereSettings.shared.setAlwaysReduceMotion(false) }
        let moves = root.libraryPush.movesStarted
        browser.showLibrary()
        XCTAssertEqual(root.libraryPush.place, 1)
        AereMotion.finishAll()
        browser.dismissOverlay()
        AereMotion.finishAll()
        XCTAssertEqual(root.libraryPush.place, 0)
        XCTAssertEqual(root.libraryPush.movesStarted, moves)
    }

    /// (Review) What opens at the page's far edge puts the Library away first, and a small window keeps its buttons in sight.
    func testFindAndTheAgentPanePutTheLibraryAwayAndASmallWindowKeepsItsButtons() async throws {
        let window = relaunchSession(storageID: UUID(), arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        _ = try await openTabAndWait(fixtureURL("/page-a"))
        let root = browser.rootView
        browser.showLibrary()
        browser.showFind()
        XCTAssertNil(browser.libraryCard)
        window.layoutIfNeeded()
        XCTAssertTrue(root.bounds.contains(try XCTUnwrap(driver.findView(identifier: "aere.findBar", in: window)).frame))
        browser.closeFind()

        window.setContentSize(NSSize(width: 560, height: 420))
        defer { AereSettings.shared.setSidebarOnRight(false) }
        for isRight in [false, true] {
            AereSettings.shared.setSidebarOnRight(isRight)
            browser.showLibrary()
            window.layoutIfNeeded()
            let lights = try XCTUnwrap(driver.findView(identifier: "aere.trafficLights", in: window))
            XCTAssertTrue(root.bounds.contains(lights.convert(lights.bounds, to: root)), "In the window (right: \(isRight))")
            let card = try XCTUnwrap(browser.libraryCard)
            XCTAssertTrue(root.bounds.contains(card.convert(card.bounds, to: root)))
            browser.dismissOverlay()
        }
    }
}
