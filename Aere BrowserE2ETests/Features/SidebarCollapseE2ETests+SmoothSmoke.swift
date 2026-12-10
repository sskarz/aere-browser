@testable import Aere_Browser
import AppKit
import CoreFoundation
import CoreGraphics
import Foundation
import QuartzCore
import SwiftUI
import WebKit
import XCTest

/// SmoothSmoke: scenarios and helpers of SidebarCollapseE2ETests, moved from SmoothSidebarSmokeE2ETests.swift.
@MainActor
extension SidebarCollapseE2ETests {

    func scenarioShortcutCollapseAndExpandKeepThePageVisibleAndFillingTheCardEveryStep() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        let root = browser.rootView
        window.setContentSize(NSSize(width: 1200, height: 800))
        let tab = try await greenPage()
        let web = try webView(of: tab)
        let token = try await loadToken(of: tab)
        let requests = fixtureServer.requestCount(matchingPath: "/page-a")
        let baseline = try await composedBitmap(window, name: "smooth-before")
        XCTAssertGreaterThan(share(of: green, in: try XCTUnwrap(baseline), card: cardRect(browser), window: window), 0.8, "the probe page is green")

        for (index, collapsing) in [true, false].enumerated() {
            await startWithShortcut(window, root)
            XCTAssertTrue(root.isTransitioning)
            XCTAssertEqual(root.isSidebarCollapsed, collapsing)
            XCTAssertTrue(root.container.isTransitioning)
            for fraction in [0.0, 0.25, 0.6, 0.9] {
                root.advanceTransition(toFraction: fraction)
                assertFills(web, browser, "step \(fraction)")
                let bitmap = try await composedBitmap(window, name: "smooth-\(collapsing ? "collapse" : "expand")-\(Int(fraction * 100))")
                let greenShare = share(of: green, in: try XCTUnwrap(bitmap), card: cardRect(browser), window: window)
                XCTAssertGreaterThan(greenShare, 0.8, "the page is on screen at \(fraction) (\(greenShare))")
                // The picture reads top-down: the red bar is at the card's top, not its bottom.
                let card = cardRect(browser)
                let top = NSRect(x: card.minX, y: card.maxY - 60, width: card.width, height: 40)
                let bottom = NSRect(x: card.minX, y: card.minY + 20, width: card.width, height: 40)
                let red = NSColor(srgbRed: 0.8, green: 0.2, blue: 0.2, alpha: 1)
                XCTAssertGreaterThan(share(of: red, in: try XCTUnwrap(bitmap), card: top.insetBy(dx: -24, dy: -24), window: window), 0.8, "red bar on top at \(fraction)")
                XCTAssertLessThan(share(of: red, in: try XCTUnwrap(bitmap), card: bottom.insetBy(dx: -24, dy: -24), window: window), 0.1, "no red at the bottom at \(fraction)")
            }
            root.advanceTransition(toFraction: 1)
            XCTAssertFalse(root.isTransitioning)
            XCTAssertFalse(root.container.isTransitioning)
            let restored = await waitUntil(timeout: 3) { root.container.backdropCount == 0 }
            XCTAssertTrue(restored, "the page colour behind the view is back to normal (\(index))")
            assertFills(web, browser, collapsing ? "collapsed" : "expanded")
            let after = try await composedBitmap(window, name: "smooth-after-\(index)")
            XCTAssertGreaterThan(share(of: green, in: try XCTUnwrap(after), card: cardRect(browser), window: window), 0.8)
        }
        let sameToken = try await loadToken(of: tab)
        XCTAssertEqual(sameToken, token, "no reload")
        XCTAssertEqual(fixtureServer.requestCount(matchingPath: "/page-a"), requests, "no new request")
        XCTAssertEqual(root.transitionsStarted, root.transitionsFinished)
    }

    func scenarioPressingTheShortcutAgainMidwayLandsAndReverses() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        let root = browser.rootView
        window.setContentSize(NSSize(width: 1200, height: 800))
        let tab = try await greenPage()
        let web = try webView(of: tab)
        await startWithShortcut(window, root)
        root.advanceTransition(toFraction: 0.4)
        // Again: the first change lands (collapsed), the second starts back toward docked.
        XCTAssertTrue(driver.sendKeyEquivalent(characters: "s", modifierFlags: .command, keyCode: 1, in: window))
        let running = await waitUntil(timeout: 5) { root.transitionIsRunning && !root.isSidebarCollapsed }
        XCTAssertTrue(running)
        root.advanceTransition(toFraction: 1)
        let done = await waitUntil(timeout: 3) { root.container.backdropCount == 0 }
        XCTAssertTrue(done)
        XCTAssertFalse(root.isTransitioning)
        XCTAssertFalse(root.isSidebarCollapsed)
        XCTAssertFalse(root.sidebar.isHidden)
        XCTAssertEqual(root.transitionsStarted, root.transitionsFinished)
        assertFills(web, browser, "docked after reversing")
    }

    func scenarioResizingTheWindowMidwayLandsTheChange() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        let root = browser.rootView
        window.setContentSize(NSSize(width: 1200, height: 800))
        let tab = try await greenPage()
        let web = try webView(of: tab)
        await startWithShortcut(window, root)
        root.advanceTransition(toFraction: 0.5)
        window.setContentSize(NSSize(width: 1000, height: 700))
        XCTAssertFalse(root.isTransitioning, "a resize lands the change")
        XCTAssertTrue(root.isSidebarCollapsed)
        let gone = await waitUntil(timeout: 3) { root.container.backdropCount == 0 }
        XCTAssertTrue(gone)
        assertFills(web, browser, "collapsed after a resize mid-change")
    }

    func scenarioSplitViewPanesFollowTheCardEveryStep() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        let root = browser.rootView
        window.setContentSize(NSSize(width: 1200, height: 800))
        let tab = try await greenPage()
        let other = try await openTabAndWait(fixtureURL("/split/pane-b"))
        browser.selectTab(id: tab.id)
        XCTAssertTrue(browser.addToSplit(other.id))
        await settle(0.1)
        let webA = try webView(of: tab), webB = try webView(of: other)
        browser.toggleSidebar()
        let running = await waitUntil(timeout: 5) { root.transitionIsRunning }
        XCTAssertTrue(running)
        XCTAssertEqual(root.container.backdropCount, 2, "both panes get their page colour behind them")
        var lastEdge = CGFloat.infinity
        for fraction in [0.2, 0.5, 0.8] {
            root.advanceTransition(toFraction: fraction)
            root.layoutSubtreeIfNeeded()
            let card = cardRect(browser)
            let a = webA.convert(webA.bounds, to: nil), b = webB.convert(webB.bounds, to: nil)
            XCTAssertEqual(a.minX, card.minX, accuracy: 0.6, "the left pane's edge is the card's at \(fraction)")
            XCTAssertEqual(b.maxX, card.maxX, accuracy: 0.6, "the right pane's edge is the card's at \(fraction)")
            XCTAssertLessThan(a.minX, lastEdge, "the edge keeps moving")
            lastEdge = a.minX
        }
        await saveComposedSnapshot(window: window, "smooth-split-midway")
        root.advanceTransition(toFraction: 1)
        let done = await waitUntil(timeout: 3) { root.container.backdropCount == 0 }
        XCTAssertTrue(done)
        for web in [webA, webB] { XCTAssertEqual(web.frame, web.superview?.bounds) }
        XCTAssertEqual(webA.superview?.convert(webA.superview!.bounds, to: root).minX ?? 0, BrowserRootView.outerEdge + 1, accuracy: 1.5)
    }

    func scenarioStartPageAndEaselFollowTheCard() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        let root = browser.rootView
        window.setContentSize(NSSize(width: 1200, height: 800))
        // The start page (no tab selected).
        browser.toggleSidebar()
        var running = await waitUntil(timeout: 5) { root.transitionIsRunning }
        XCTAssertTrue(running)
        XCTAssertEqual(root.container.backdropCount, 0)
        root.advanceTransition(toFraction: 0.5)
        root.advanceTransition(toFraction: 1)
        XCTAssertTrue(root.isSidebarCollapsed)
        browser.toggleSidebar()
        running = await waitUntil(timeout: 5) { root.transitionIsRunning }
        root.advanceTransition(toFraction: 1)
        XCTAssertFalse(root.isSidebarCollapsed)

        // An Easel.
        XCTAssertTrue(driver.pressElement(identifier: "aere.newEaselButton", in: window))
        let canvasShown = await waitUntil(timeout: 4) { self.driver.findView(identifier: "aere.easelCanvas", in: window) != nil }
        XCTAssertTrue(canvasShown)
        browser.toggleSidebar()
        running = await waitUntil(timeout: 5) { root.transitionIsRunning }
        XCTAssertTrue(running)
        XCTAssertEqual(root.container.backdropCount, 0)
        root.advanceTransition(toFraction: 0.5)
        let canvasMid = try XCTUnwrap(driver.findView(identifier: "aere.easelCanvas", in: window))
        root.layoutSubtreeIfNeeded()
        XCTAssertEqual(canvasMid.convert(canvasMid.bounds, to: nil), cardRect(browser), "the canvas follows the card at 50 %")
        root.advanceTransition(toFraction: 1)
        let canvas = try XCTUnwrap(driver.findView(identifier: "aere.easelCanvas", in: window))
        root.layoutSubtreeIfNeeded()
        XCTAssertEqual(canvas.frame, canvas.superview?.bounds)
        XCTAssertEqual(canvas.convert(canvas.bounds, to: nil), cardRect(browser))
    }

    func scenarioFloatingSidebarSlidesWithTheRealAnimation() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        let root = browser.rootView
        window.setContentSize(NSSize(width: 1200, height: 800))
        BrowserRootView.holdsTransitionClock = false
        BrowserRootView.sidebarAnimationOverride = 0.25
        root.setSidebarCollapsed(true, animated: false)
        root.layoutSubtreeIfNeeded()
        root.setSidebarRevealed(true)
        XCTAssertEqual(root.slidesInFlight, 1, "the reveal animates")
        XCTAssertEqual(root.lastSlideAnimated, true)
        XCTAssertFalse(root.sidebar.isHidden)
        // (#880) The slide moves the real frames from a display link (no layer transform to drift from the layout).
        XCTAssertTrue(root.hasFloatingSlideClock, "the reveal runs on a display link")
        XCTAssertNil(root.sidebar.layer?.animation(forKey: "aere.floatingSlide"), "no layer-transform slide any more")
        let settled = await waitUntil(timeout: 3) { root.slidesInFlight == 0 }
        XCTAssertTrue(settled)
        XCTAssertFalse(root.hasFloatingSlideClock, "the clock goes with the slide")
        XCTAssertEqual(root.sidebar.frame, root.floatingSidebarFrame)
        root.setSidebarRevealed(false)
        XCTAssertEqual(root.slidesInFlight, 1, "the hide animates")
        XCTAssertEqual(root.floatingSlideDuration, 0.25, "the hide takes the whole duration (no reversal)")
        XCTAssertFalse(root.sidebar.isHidden, "sidebar stays visible while sliding back to the edge")
        XCTAssertFalse(root.header.isHidden, "header stays visible while sliding back to the edge")
        XCTAssertFalse(root.floatingShadow.isHidden, "shadow stays visible while sliding back to the edge")
        XCTAssertEqual(root.sidebar.frame, root.floatingSidebarFrame, "the hide starts from the shown place")
        // Mid-hide hover reversal: re-revealing cancels the hide without hiding the sidebar (once it has moved; a reversal
        // before the first tick is already in place and does not slide).
        let moved = await waitUntil(timeout: 2) { root.sidebar.frame.minX < root.floatingSidebarFrame.minX - 2 }
        XCTAssertTrue(moved, "the hide moves the real frame")
        root.setSidebarRevealed(true)
        XCTAssertEqual(root.slidesInFlight, 1)
        XCTAssertFalse(root.sidebar.isHidden)
        let reRevealed = await waitUntil(timeout: 3) { root.slidesInFlight == 0 }
        XCTAssertTrue(reRevealed)
        XCTAssertFalse(root.sidebar.isHidden)
        root.setSidebarRevealed(false)
        XCTAssertEqual(root.slidesInFlight, 1, "the second hide animates")
        XCTAssertFalse(root.sidebar.isHidden, "sidebar remains visible during hide slide")
        let gone = await waitUntil(timeout: 3) { root.slidesInFlight == 0 && root.sidebar.isHidden }
        XCTAssertTrue(gone)
        XCTAssertTrue(root.header.isHidden)
        XCTAssertTrue(root.floatingShadow.isHidden)
        XCTAssertFalse(root.hasFloatingSlideClock)
    }

    func scenarioReduceMotionChangesAtOnce() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light", "--reduce-motion"])
        let browser = try browser
        let root = browser.rootView
        window.setContentSize(NSSize(width: 1200, height: 800))
        XCTAssertTrue(AereTheme.reduceMotion)
        browser.toggleSidebar()
        XCTAssertTrue(root.isSidebarCollapsed)
        XCTAssertFalse(root.isTransitioning)
        XCTAssertEqual(root.transitionsStarted, 0)
        root.setSidebarRevealed(true)
        XCTAssertEqual(root.slidesInFlight, 0, "no slide under Reduce Motion")
    }

    /// Share of the card's pixels (the page area, window coordinates) near `color`.
    func share(of color: NSColor, in bitmap: NSBitmapImageRep, card: NSRect, window: NSWindow) -> Double {
        let scale = CGFloat(bitmap.pixelsWide) / (window.contentView?.bounds.width ?? 1)
        let height = window.contentView?.bounds.height ?? 1
        guard let target = color.usingColorSpace(.sRGB) else { return 0 }
        var hit = 0, total = 0
        let inset = card.insetBy(dx: 24, dy: 24)
        for y in stride(from: inset.minY, to: inset.maxY, by: 6) {
            for x in stride(from: inset.minX, to: inset.maxX, by: 6) {
                // The card's rect is in window coordinates (y up); the bitmap's rows run top-down.
                guard let c = driver.srgbColor(in: bitmap, x: Int(x * scale), y: Int((height - y) * scale)) else { continue }
                total += 1
                if abs(c.redComponent - target.redComponent) < 0.06, abs(c.greenComponent - target.greenComponent) < 0.06,
                   abs(c.blueComponent - target.blueComponent) < 0.06 { hit += 1 }
            }
        }
        return total == 0 ? 0 : Double(hit) / Double(total)
    }

    func assertFills(_ web: WKWebView, _ browser: BrowserWindowController, _ label: String) {
        browser.rootView.layoutSubtreeIfNeeded()
        XCTAssertEqual(web.frame, web.superview?.bounds, "\(label): the web view fills its pane")
        XCTAssertEqual(web.convert(web.bounds, to: nil), cardRect(browser), "\(label): the page fills the card")
    }

    /// Starts a change with ⌘S; it moves at once (no picture is waited for).
    func startWithShortcut(_ window: NSWindow, _ root: BrowserRootView) async {
        XCTAssertTrue(driver.sendKeyEquivalent(characters: "s", modifierFlags: .command, keyCode: 1, in: window))
        let running = await waitUntil(timeout: 5) { root.transitionIsRunning }
        XCTAssertTrue(running, "The change starts moving at once")
    }
}
