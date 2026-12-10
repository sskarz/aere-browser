@testable import Aere_Browser
import AppKit
import CoreFoundation
import CoreGraphics
import Foundation
import QuartzCore
import SwiftUI
import WebKit
import XCTest

/// PageEdgeSmoke: scenarios and helpers of SidebarCollapseE2ETests, moved from PageEdgeCollapseSmokeE2ETests.swift.
@MainActor
extension SidebarCollapseE2ETests {

    func scenarioCollapseSidebarOnTheLeft() async throws { try await run(onRight: false) }
    func scenarioExpandSidebarOnTheLeft() async throws { try await run(onRight: false, collapsing: false) }
    func scenarioCollapseSidebarOnTheRight() async throws { try await run(onRight: true) }
    func scenarioExpandSidebarOnTheRight() async throws { try await run(onRight: true, collapsing: false) }

    func scenarioRealClockMovesFromTheFirstFrameAndTheWebViewGrowsEveryFrame() async throws {
        BrowserRootView.holdsTransitionClock = false
        BrowserRootView.sidebarAnimationOverride = 0.3
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        let root = browser.rootView
        window.setContentSize(NSSize(width: 1200, height: 800))
        let tab = try await openGutterPage()
        let web = try webView(of: tab)
        var widths: [CGFloat] = []
        root.onLayoutPass = { widths.append(web.frame.width) }
        defer { root.onLayoutPass = nil }
        browser.toggleSidebar()
        let done = await waitUntil(timeout: 5) { !root.isTransitioning }
        XCTAssertTrue(done)
        XCTAssertGreaterThan(Set(widths.map { Int($0) }).count, 4, "the web view had many different widths while it moved: \(widths)")
        for (a, b) in zip(widths, widths.dropFirst()) { XCTAssertGreaterThanOrEqual(b, a - 1, "growing only (to within a point of rounding)") }
        assertSame(webRect(web), cardRect(browser))
        XCTAssertFalse(root.hasTransitionClock)
    }

    func scenarioSplitViewPanesKeepTheirOuterEdgesOnTheCard() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        let root = browser.rootView
        window.setContentSize(NSSize(width: 1200, height: 800))
        let tab = try await openGutterPage()
        let other = try await openTabAndWait(fixtureURL("/split/pane-b"))
        browser.selectTab(id: tab.id)
        XCTAssertTrue(browser.addToSplit(other.id))
        await settle(0.1)
        let webA = try webView(of: tab), webB = try webView(of: other)
        browser.toggleSidebar()
        XCTAssertTrue(root.transitionIsRunning)
        var minXs: [CGFloat] = []
        for fraction in [0.0, 0.3, 0.6, 0.9] {
            root.advanceTransition(toFraction: CGFloat(fraction))
            root.layoutSubtreeIfNeeded()
            let card = cardRect(browser)
            XCTAssertEqual(webRect(webA).minX, card.minX, accuracy: 0.6)
            XCTAssertEqual(webRect(webB).maxX, card.maxX, accuracy: 0.6)
            minXs.append(webRect(webA).minX)
        }
        XCTAssertEqual(minXs.sorted(by: >), minXs, "left pane's edge keeps moving left")
        root.advanceTransition(toFraction: 1)
        await settle(0.05)
        XCTAssertEqual(webRect(webA).minX, cardRect(browser).minX, accuracy: 0.6)
    }

    func scenarioTabSwitchDuringTheMoveGivesTheNewPageTheCardToo() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        let root = browser.rootView
        window.setContentSize(NSSize(width: 1200, height: 800))
        let first = try await openGutterPage()
        let second = try await openTabAndWait(fixtureURL("/page-b"))
        browser.selectTab(id: first.id)
        await settle(0.05)
        browser.toggleSidebar()
        XCTAssertTrue(root.transitionIsRunning)
        root.advanceTransition(toFraction: 0.4)
        browser.selectTab(id: second.id)
        root.advanceTransition(toFraction: 0.7)
        root.layoutSubtreeIfNeeded()
        let web = try webView(of: second)
        assertSame(webRect(web), cardRect(browser), "the page switched to mid-move follows the card")
        root.advanceTransition(toFraction: 1)
        assertSame(webRect(web), cardRect(browser))
        let done = await waitUntil(timeout: 3) { root.container.backdropCount == 0 }
        XCTAssertTrue(done)
    }

    func scenarioNavigationAndWindowResizeDuringTheMove() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        let root = browser.rootView
        window.setContentSize(NSSize(width: 1200, height: 800))
        let tab = try await openGutterPage()
        let web = try webView(of: tab)
        browser.toggleSidebar()
        XCTAssertTrue(root.transitionIsRunning)
        root.advanceTransition(toFraction: 0.3)
        web.load(URLRequest(url: fixtureURL("/page-b")))
        root.advanceTransition(toFraction: 0.6)
        window.setContentSize(NSSize(width: 1000, height: 700))
        XCTAssertFalse(root.isTransitioning, "a resize lands the change")
        root.layoutSubtreeIfNeeded()
        assertSame(webRect(web), cardRect(browser))
        let done = await waitUntil(timeout: 3) { root.container.backdropCount == 0 }
        XCTAssertTrue(done)
    }

    func scenarioReduceMotionStillChangesAtOnceWithoutBackdrop() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light", "--reduce-motion"])
        let browser = try browser
        let root = browser.rootView
        window.setContentSize(NSSize(width: 1200, height: 800))
        let tab = try await openGutterPage()
        let web = try webView(of: tab)
        browser.toggleSidebar()
        XCTAssertFalse(root.isTransitioning)
        XCTAssertEqual(root.container.backdropCount, 0)
        root.layoutSubtreeIfNeeded()
        assertSame(webRect(web), cardRect(browser))
    }

    /// A page with a coloured left gutter (a fixed bar at x = 0) and a coloured body.
    func openGutterPage() async throws -> BrowserTabHandle {
        let tab = try await openTabAndWait(fixtureURL("/page-a"))
        _ = try await js("document.documentElement.style.background='#e8e0c8'; document.body.style.margin='0'; document.body.style.background='#e8e0c8'; document.body.innerHTML='<div style=\\'position:fixed;left:0;top:0;bottom:0;width:30px;background:#2040c0\\'></div><p style=\\'margin:0 0 0 60px;font:20px serif\\'>Page text starting at the left margin.</p>'; 0", in: tab)
        await settle(0.05)
        return tab
    }

    func assertSame(_ a: NSRect, _ b: NSRect, _ message: String = "", file: StaticString = #filePath, line: UInt = #line) {
        for (x, y) in [(a.minX, b.minX), (a.minY, b.minY), (a.width, b.width), (a.height, b.height)] {
            XCTAssertEqual(x, y, accuracy: 0.01, message, file: file, line: line)
        }
    }

    func composed(_ window: NSWindow, _ name: String) async -> NSBitmapImageRep? {
        await saveComposedSnapshot(window: window, name)
        guard let data = try? Data(contentsOf: Self.snapshotDirectory.appendingPathComponent("\(name).png")) else { return nil }
        return NSBitmapImageRep(data: data)
    }

    /// The window x (points) where the blue gutter begins, scanning a row of the composed picture across the card.
    func gutterLeft(in bitmap: NSBitmapImageRep, window: NSWindow, card: NSRect) -> CGFloat? {
        let scale = CGFloat(bitmap.pixelsWide) / (window.contentView?.bounds.width ?? 1)
        let height = window.contentView?.bounds.height ?? 1
        let y = card.midY
        for x in stride(from: card.minX - 4, to: card.maxX, by: 1) {
            guard let c = driver.srgbColor(in: bitmap, x: Int(x * scale), y: Int((height - y) * scale)) else { continue }
            if c.blueComponent > 0.6, c.redComponent < 0.3, c.greenComponent < 0.4 { return x }
        }
        return nil
    }

    func run(onRight: Bool, collapsing: Bool = true) async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        let root = browser.rootView
        window.setContentSize(NSSize(width: 1200, height: 800))
        if onRight { AereSettings.shared.setSidebarOnRight(true) }
        XCTAssertEqual(root.isSidebarOnRight, onRight)
        let tab = try await openGutterPage()
        let web = try webView(of: tab)
        let token = try await loadToken(of: tab)
        let requests = fixtureServer.requestCount(matchingPath: "/page-a")
        if !collapsing { root.setSidebarCollapsed(true, animated: false) }
        root.layoutSubtreeIfNeeded()

        let pressed = CACurrentMediaTime()
        XCTAssertTrue(driver.sendKeyEquivalent(characters: "s", modifierFlags: .command, keyCode: 1, in: window))
        // No picture is waited for: the change is moving in the same turn as the key press.
        XCTAssertTrue(root.transitionIsRunning, "moving at once")
        XCTAssertLessThan(CACurrentMediaTime() - pressed, 0.1)
        XCTAssertEqual(root.isSidebarCollapsed, collapsing)

        var edges: [CGFloat] = []
        for fraction in stride(from: 0.0, through: 0.9, by: 0.15) {
            root.advanceTransition(toFraction: CGFloat(fraction))
            root.layoutSubtreeIfNeeded()
            let card = cardRect(browser)
            // The page is exactly the card, at every step (frame and window coordinates).
            XCTAssertEqual(web.frame, web.superview?.bounds, "fraction \(fraction): the web view fills its pane")
            assertSame(webRect(web), card, "fraction \(fraction): the page's rect is the card's")
            // Nothing is laid over the page: no stretched picture, no extra layers on the card.
            XCTAssertTrue(root.container.isTransitioning)
            edges.append(onRight ? card.maxX : card.minX)
            if !onRight {
                // The gutter (the page's own left edge) is on screen where the card's edge is.
                let shot = await composed(window, "pageedge-\(onRight ? "r" : "l")-\(collapsing ? "c" : "e")-\(Int(fraction * 100))")
                let bitmap = try XCTUnwrap(shot)
                let left = try XCTUnwrap(gutterLeft(in: bitmap, window: window, card: card), "the gutter is visible at \(fraction)")
                XCTAssertEqual(left, card.minX, accuracy: 3, "fraction \(fraction): the page's left edge travels with the card")
            }
        }
        // Monotone: the moving edge never goes back.
        for (a, b) in zip(edges, edges.dropFirst()) {
            if collapsing == !onRight { XCTAssertLessThan(b, a + 0.01) } else { XCTAssertGreaterThan(b, a - 0.01) }
        }
        XCTAssertNotEqual(edges.first, edges.last, "the edge moved")
        root.advanceTransition(toFraction: 1)
        XCTAssertFalse(root.container.isTransitioning)
        // Nothing fades or pops after the end: the page fills the final card, at once.
        root.layoutSubtreeIfNeeded()
        assertSame(webRect(web), cardRect(browser), "the page fills the card at the end (#380)")
        let restored = await waitUntil(timeout: 3) { root.container.backdropCount == 0 }
        XCTAssertTrue(restored, "the page colour behind the view is released")
        XCTAssertNil(web.layer?.animationKeys(), "no animation left on the web view")
        let sameToken = try await loadToken(of: tab)
        XCTAssertEqual(sameToken, token, "no reload")
        XCTAssertEqual(fixtureServer.requestCount(matchingPath: "/page-a"), requests)
        XCTAssertEqual(root.transitionsStarted, root.transitionsFinished)
        XCTAssertFalse(root.hasTransitionClock)
    }
}
