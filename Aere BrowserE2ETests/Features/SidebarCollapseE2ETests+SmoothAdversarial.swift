@testable import Aere_Browser
import AppKit
import CoreFoundation
import CoreGraphics
import Foundation
import QuartzCore
import SwiftUI
import WebKit
import XCTest

/// SmoothAdversarial: scenarios and helpers of SidebarCollapseE2ETests, moved from AdversarialSmoothSidebarE2ETests.swift.
@MainActor
extension SidebarCollapseE2ETests {

    // MARK: Concerns 1 and 2: cost of a step, latency of the picture

    func scenarioCostOfOneAnimationStepAndLatencyOfThePicture() async throws {
        let window = launch()
        let browser = try browser
        let root = browser.rootView
        var tabs: [BrowserTabHandle] = []
        for _ in 0..<10 { tabs.append(try await openTabAndWait(fixtureURL("/page-a"))) }
        browser.selectTab(id: tabs[0].id)
        XCTAssertTrue(browser.addToSplit(tabs[1].id))
        await settle(0.1)
        XCTAssertTrue(root.container.isShowingSplit)

        var latencies: [Double] = []
        var layoutOnly: [Double] = [], withDisplay: [Double] = []
        for round in 0..<4 {
            let start = CACurrentMediaTime()
            browser.toggleSidebar()
            let running = await startRunning(root)
            latencies.append((CACurrentMediaTime() - start) * 1000)
            XCTAssertTrue(running)
            XCTAssertTrue(root.container.isTransitioning, "round \(round): moving at once")
            for step in 1...20 {
                let fraction = CGFloat(step) / 21
                if round % 2 == 0 {
                    layoutOnly.append(milliseconds { root.advanceTransition(toFraction: fraction) })
                } else {
                    withDisplay.append(milliseconds { root.advanceTransition(toFraction: fraction); window.displayIfNeeded() })
                }
            }
            root.advanceTransition(toFraction: 1)
            _ = await waitUntil(timeout: 3) { root.container.backdropCount == 0 }
        }
        // The card's edge strips (checker shadow + face, rough outline) are redrawn on every size change: draw them
        // into bitmaps the way AppKit would, for one step.
        browser.toggleSidebar()
        await expectRunning(root)
        func stripViews(_ view: NSView, into found: inout [EdgeStripsView]) {
            if let strips = view as? EdgeStripsView { found.append(strips) }
            view.subviews.forEach { stripViews($0, into: &found) }
        }
        var edges: [EdgeStripsView] = []
        stripViews(root.container, into: &edges)
        let before = edges.map(\.redrawRequests)
        var perGroup = [[Double]](repeating: [], count: edges.count)
        var requested = [Int](repeating: 0, count: edges.count)
        for step in 1...10 {
            root.advanceTransition(toFraction: CGFloat(step) / 11)
            for (index, strips) in edges.enumerated() {
                requested[index] = strips.redrawRequests - before[index]
                perGroup[index].append(milliseconds {
                    for strip in strips.subviews where strip.bounds.width > 0 && strip.bounds.height > 0 {
                        if let rep = strip.bitmapImageRepForCachingDisplay(in: strip.bounds) {
                            rep.size = strip.bounds.size
                            strip.cacheDisplay(in: strip.bounds, to: rep)
                        }
                    }
                })
            }
        }
        var pathTimes: [Double] = []
        for step in 0..<10 {
            let card = NSRect(x: 0, y: 0, width: 900.37 + CGFloat(step) * 13.31, height: 780.2)
            pathTimes.append(milliseconds { _ = ScribblePen.roughRoundedRect(card, radius: AereTheme.cornerRadius, seed: AereTheme.seed(for: "page"), wobble: 0.6, outline: true) })
        }
        print("M17-METRIC smooth-sidebar outline path build (cache miss) mean \(String(format: "%.2f", pathTimes.reduce(0, +) / 10)) ms")
        // The same strokes into plain bitmap contexts (one per outline strip at 2x), to separate drawing from AppKit's overhead.
        var strokeTimes: [Double] = []
        for step in 0..<10 {
            let width = 900.37 + CGFloat(step) * 13.31
            let card = NSRect(x: 0, y: 0, width: width, height: 780.2)
            strokeTimes.append(milliseconds {
                let path = ScribblePen.roughRoundedRect(card, radius: AereTheme.cornerRadius, seed: AereTheme.seed(for: "page"), wobble: 0.6, outline: true).cgPath
                for strip in [CGSize(width: width, height: 40), CGSize(width: width, height: 40), CGSize(width: 40, height: 700), CGSize(width: 40, height: 700)] {
                    guard let ctx = CGContext(data: nil, width: Int(strip.width * 2), height: Int(strip.height * 2), bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { continue }
                    ctx.scaleBy(x: 2, y: 2)
                    ctx.clip(to: CGRect(origin: .zero, size: strip))
                    ctx.addPath(path)
                    ctx.setLineWidth(AereTheme.line)
                    ctx.strokePath()
                }
            })
        }
        print("M17-METRIC smooth-sidebar raw outline strokes into 4 strip bitmaps mean \(String(format: "%.2f", strokeTimes.reduce(0, +) / 10)) ms")
        let summary = perGroup.map { values in String(format: "first %.1f / mean of the rest %.2f ms", values[0], values.dropFirst().reduce(0, +) / Double(values.count - 1)) }
        print("M17-METRIC smooth-sidebar page-card edge strips: \(edges.count) groups, redraw requests over 10 steps \(requested) (frozen), drawing a group's strips once (what each frame would cost unfrozen): \(summary)")
        XCTAssertEqual(edges.count, 2)
        // (#641) The checker shadow + card face (first group) is redrawn at every size on purpose: a nine-slice would
        // stretch its 1.5 pt squares. The rough outline (second group) is sliced and not redrawn while the card moves.
        XCTAssertEqual(requested[1], 0, "the card's outline is not redrawn on every frame of the change (#466)")
        XCTAssertGreaterThan(requested[0], 0, "the checker shadow follows the card's size (#641)")
        root.advanceTransition(toFraction: 1)
        _ = await waitUntil(timeout: 3) { root.container.backdropCount == 0 }
        let finalRequests = zip(edges, before).map { $0.redrawRequests - $1 }
        XCTAssertEqual(finalRequests[1], 1, "and the outline once at the final size")
        XCTAssertGreaterThanOrEqual(finalRequests[0], requested[0], "the shadow's last redraw is at the final size")
        func stats(_ values: [Double]) -> (mean: Double, max: Double) { (values.reduce(0, +) / Double(max(1, values.count)), values.max() ?? 0) }
        let l = stats(layoutOnly), d = stats(withDisplay), lat = stats(latencies)
        print(String(format: "M17-METRIC smooth-sidebar step layout mean %.2f ms max %.2f ms (10 tabs, split, Debug); layout+display mean %.2f ms max %.2f ms; picture latency mean %.0f ms max %.0f ms", l.mean, l.max, d.mean, d.max, lat.mean, lat.max))
        XCTAssertLessThan(l.mean, 8, "one step's layout is well under a 120 Hz frame")
        XCTAssertLessThan(d.mean, 8, "layout + drawing of one step is under a 120 Hz frame")
        XCTAssertLessThan(lat.max, 50, "the move starts in the same turn as the key press (no picture is waited for)")
        XCTAssertEqual(root.transitionsStarted, root.transitionsFinished)
    }

    // MARK: Rapid toggles

    func scenarioTenRapidShortcutPressesLandInTheParityStateWithHeldClock() async throws {
        let window = launch()
        let browser = try browser
        let root = browser.rootView
        let tab = try await greenPage()
        let web = try webView(of: tab)
        let token = try await loadToken(of: tab)
        let requests = fixtureServer.requestCount(matchingPath: "/page-a")
        for gap in [0, 40] {
            for _ in 0..<10 {
                press(window)
                if gap > 0 { await settle(Double(gap) / 1000) }
            }
            // Even number of presses: back where it was.
            XCTAssertFalse(root.isSidebarCollapsed)
            let running = await startRunning(root)
            if running { root.advanceTransition(toFraction: 1) }
            await assertSettled(web, browser, "after 10 presses (gap \(gap) ms)", collapsed: false)
            press(window) // an odd press: collapsed
            if await startRunning(root) { root.advanceTransition(toFraction: 0.5); root.advanceTransition(toFraction: 1) }
            await assertSettled(web, browser, "one more press", collapsed: true)
            press(window)
            if await startRunning(root) { root.advanceTransition(toFraction: 1) }
            await assertSettled(web, browser, "back", collapsed: false)
        }
        let after = try await loadToken(of: tab)
        XCTAssertEqual(after, token, "no reload")
        XCTAssertEqual(fixtureServer.requestCount(matchingPath: "/page-a"), requests)
    }

    func scenarioTenRapidPressesWithTheRunningClockEndAtParity() async throws {
        BrowserRootView.holdsTransitionClock = false
        BrowserRootView.sidebarAnimationOverride = 0.25
        let window = launch()
        let browser = try browser
        let root = browser.rootView
        let tab = try await greenPage()
        let web = try webView(of: tab)
        let token = try await loadToken(of: tab)
        for gap in [0, 30, 90] {
            for _ in 0..<10 {
                press(window)
                if gap > 0 { await settle(Double(gap) / 1000) }
            }
            XCTAssertFalse(root.isSidebarCollapsed)
            await assertSettled(web, browser, "running clock, gap \(gap) ms", collapsed: false)
        }
        let after = try await loadToken(of: tab)
        XCTAssertEqual(after, token)
        XCTAssertGreaterThan(root.transitionsStarted, 0)
    }

    // MARK: Gestures, overlays and other UI during a change

    func scenarioCollapsingDuringAndSwipingDuringAChange() async throws {
        let window = launch()
        let browser = try browser
        let root = browser.rootView
        let workspace = try workspace
        _ = try workspace.createSpace(name: "Work", theme: .blue)
        _ = try workspace.createSpace(name: "Play", theme: .green)
        let spaces = workspace.spaces
        browser.switchToSpace(spaces[0].id)
        let tab = try await greenPage()
        let web = try webView(of: tab)

        // Collapse while a two-finger swipe is held over the sidebar.
        let point = sidebarPoint(root)
        scroll(at: point, in: window, dx: 6, phase: 1)
        for _ in 0..<6 { scroll(at: point, in: window, dx: -12, phase: 2) }
        XCTAssertTrue(browser.spaceSwipe.isTracking)
        press(window)
        if await startRunning(root) { root.advanceTransition(toFraction: 0.5) }
        scroll(at: point, in: window, dx: 0, phase: 4)
        if root.isTransitioning { root.advanceTransition(toFraction: 1) }
        XCTAssertFalse(browser.spaceSwipe.isTracking, "the gesture ended")
        XCTAssertEqual(root.sidebar.swipeOffset, 0, "the sidebar contents spring back")
        await assertSettled(browser.selectedTab.flatMap { try? self.webView(of: $0) } ?? web, browser, "collapse during a swipe", collapsed: true)

        // Swipe while a change runs (sidebar docking again).
        browser.switchToSpace(spaces[0].id)
        press(window)
        _ = await startRunning(root)
        root.advanceTransition(toFraction: 0.3)
        let movingPoint = sidebarPoint(root)
        scroll(at: movingPoint, in: window, dx: 6, phase: 1)
        for _ in 0..<5 { scroll(at: movingPoint, in: window, dx: -12, phase: 2) }
        root.advanceTransition(toFraction: 0.6)
        scroll(at: movingPoint, in: window, dx: 0, phase: 4)
        root.advanceTransition(toFraction: 1)
        XCTAssertFalse(browser.spaceSwipe.isTracking)
        XCTAssertEqual(root.sidebar.swipeOffset, 0)
        XCTAssertTrue(workspace.spaces.contains { $0.id == browser.currentSpaceID })
        await assertSettled(browser.selectedTab.flatMap { try? self.webView(of: $0) }, browser, "swipe during a change", collapsed: false)
    }

    func scenarioCollapsingWithAnOverlayCommandBarFindBarOrPeekOpen() async throws {
        _ = launch()
        let browser = try browser
        let root = browser.rootView
        let tab = try await greenPage()
        let web = try webView(of: tab)

        // History card (an in-window overlay).
        browser.showHistory()
        XCTAssertNotNil(root.overlay)
        browser.toggleSidebar()
        await expectRunning(root)
        root.advanceTransition(toFraction: 0.5)
        XCTAssertEqual(root.overlay?.frame, root.bounds, "the overlay keeps the whole window mid-change")
        root.advanceTransition(toFraction: 1)
        await assertSettled(web, browser, "overlay open", collapsed: true)
        XCTAssertNotNil(root.overlay, "the card is still up")
        XCTAssertEqual(root.overlay?.frame, root.bounds)
        root.dismissOverlay()

        // Space editor, expanding again.
        browser.showSpaceEditor(editing: nil)
        XCTAssertNotNil(root.overlay)
        browser.toggleSidebar()
        _ = await startRunning(root)
        root.advanceTransition(toFraction: 0.5)
        root.advanceTransition(toFraction: 1)
        await assertSettled(web, browser, "space editor open", collapsed: false)
        root.dismissOverlay()

        // Command Bar (its own panel).
        browser.showCommandBar(.newTab)
        browser.toggleSidebar()
        _ = await startRunning(root)
        root.advanceTransition(toFraction: 0.5)
        root.advanceTransition(toFraction: 1)
        await assertSettled(web, browser, "command bar open", collapsed: true)
        browser.commandBar.dismiss()

        // Find bar: follows the card, stays inside it.
        browser.showFind()
        XCTAssertTrue(browser.isFindBarVisible)
        browser.toggleSidebar()
        _ = await startRunning(root)
        for fraction in [0.2, 0.5, 0.8] {
            root.advanceTransition(toFraction: CGFloat(fraction))
            let card = root.container.convert(root.container.cardRect, to: root)
            let bar = try XCTUnwrap(root.findBar).frame
            XCTAssertTrue(card.insetBy(dx: -1, dy: -1).contains(bar), "find bar inside the card at \(fraction): \(bar) in \(card)")
        }
        root.advanceTransition(toFraction: 1)
        await assertSettled(web, browser, "find bar open", collapsed: false)
        let card = root.container.convert(root.container.cardRect, to: root)
        XCTAssertEqual(try XCTUnwrap(root.findBar).frame.maxX, card.maxX - 14, accuracy: 1)
        browser.closeFind()

        // Peek.
        let workspaceValue = try workspace
        browser.workspace(workspaceValue, peek: fixtureURL("/page-b"), from: tab.id)
        let peeked = await waitUntil(timeout: 5) { browser.peek != nil }
        XCTAssertTrue(peeked)
        browser.toggleSidebar()
        _ = await startRunning(root)
        root.advanceTransition(toFraction: 0.5)
        root.advanceTransition(toFraction: 1)
        await assertSettled(web, browser, "peek open", collapsed: true)
        XCTAssertNotNil(browser.peek)
        if let peekWeb = browser.peek.flatMap({ try? self.webView(of: $0.tab) }) {
            XCTAssertEqual(peekWeb.frame, peekWeb.superview?.bounds, "the peeked web view was not pinned")
        }
        XCTAssertEqual(root.container.contentFrameChangeCount > 0, true)
    }

    // MARK: Window changes mid-change

    func scenarioWindowResizedSeveralTimesMidChange() async throws {
        let window = launch()
        let browser = try browser
        let root = browser.rootView
        let tab = try await greenPage()
        let web = try webView(of: tab)
        for (index, size) in [NSSize(width: 1000, height: 700), NSSize(width: 1400, height: 900), NSSize(width: 700, height: 500)].enumerated() {
            browser.toggleSidebar()
            await expectRunning(root)
            root.advanceTransition(toFraction: 0.4)
            window.setContentSize(size)
            window.setContentSize(NSSize(width: size.width + 37, height: size.height + 21))
            XCTAssertFalse(root.isTransitioning, "a resize lands the change (\(index))")
            await assertSettled(web, browser, "resize \(index)", collapsed: index == 0 ? true : nil)
        }
        // A resize while the picture is still being taken.
        browser.toggleSidebar()
        window.setContentSize(NSSize(width: 1100, height: 760))
        await assertSettled(web, browser, "resize before the picture")
        await settle(0.05)
        XCTAssertFalse(root.container.isTransitioning)
    }

    func scenarioWindowClosedMidChangeLeavesNothingBehind() async throws {
        let window = launch()
        _ = window
        let app = AereAppController.shared
        let second = try XCTUnwrap(app.openBrowserWindow())
        let root = second.rootView
        weak let weakRoot: BrowserRootView? = root
        weak let weakWindow: NSWindow? = second.window
        second.window?.setContentSize(NSSize(width: 1000, height: 700))
        _ = second.openTab(url: fixtureURL("/page-a"))
        _ = await waitUntil(timeout: 8) { second.selectedTab?.state.isLoading == false && second.selectedTab?.state.url != nil }
        second.toggleSidebar()
        await expectRunning(root)
        root.advanceTransition(toFraction: 0.4)
        second.window?.close()
        await settle(0.1)
        XCTAssertFalse(root.hasTransitionClock, "no display link after the window closed")
        XCTAssertEqual(root.transitionsStarted, root.transitionsFinished, "the change ended with the window")

        // Closed while still waiting for the picture, and with the real clock.
        BrowserRootView.holdsTransitionClock = false
        let third = try XCTUnwrap(app.openBrowserWindow())
        let thirdRoot = third.rootView
        third.window?.setContentSize(NSSize(width: 1000, height: 700))
        _ = third.openTab(url: fixtureURL("/page-a"))
        _ = await waitUntil(timeout: 8) { third.selectedTab?.state.isLoading == false && third.selectedTab?.state.url != nil }
        third.toggleSidebar()
        third.window?.close()
        await settle(0.1)
        XCTAssertFalse(thirdRoot.hasTransitionClock)
        XCTAssertEqual(thirdRoot.transitionsStarted, thirdRoot.transitionsFinished)

        let fourth = try XCTUnwrap(app.openBrowserWindow())
        let fourthRoot = fourth.rootView
        fourth.window?.setContentSize(NSSize(width: 1000, height: 700))
        _ = fourth.openTab(url: fixtureURL("/page-a"))
        _ = await waitUntil(timeout: 8) { fourth.selectedTab?.state.isLoading == false && fourth.selectedTab?.state.url != nil }
        fourth.toggleSidebar()
        await expectRunning(fourthRoot)
        await settle(0.1)
        fourth.window?.close()
        await settle(0.1)
        XCTAssertFalse(fourthRoot.hasTransitionClock, "the running display link is gone")
        XCTAssertEqual(fourthRoot.transitionsStarted, fourthRoot.transitionsFinished)
        _ = weakRoot
        _ = weakWindow
    }

    func scenarioWindowMiniaturizedMidChangeStillEnds() async throws {
        BrowserRootView.holdsTransitionClock = false
        BrowserRootView.sidebarAnimationOverride = 0.3
        let window = launch()
        let browser = try browser
        let root = browser.rootView
        let tab = try await greenPage()
        let web = try webView(of: tab)
        browser.toggleSidebar()
        await expectRunning(root)
        window.miniaturize(nil)
        let ended = await waitUntil(timeout: 4) { !root.isTransitioning }
        XCTAssertTrue(ended, "a minimised window's change still ends")
        window.deminiaturize(nil)
        _ = await waitUntil(timeout: 4) { !window.isMiniaturized }
        await assertSettled(web, browser, "after miniaturize", collapsed: true)
        // Miniaturized before a toggle: instant.
        window.miniaturize(nil)
        _ = await waitUntil(timeout: 4) { window.isMiniaturized }
        let before = root.transitionsStarted
        browser.toggleSidebar()
        XCTAssertEqual(root.transitionsStarted, before, "no animation for a minimised window")
        XCTAssertFalse(root.isTransitioning)
        XCTAssertFalse(root.isSidebarCollapsed)
        window.deminiaturize(nil)
        _ = await waitUntil(timeout: 4) { !window.isMiniaturized }
        await assertSettled(web, browser, "toggled while minimised", collapsed: false)
    }

    // MARK: Tab and page changes mid-change

    func scenarioTabSwitchNavigationAndCloseMidChange() async throws {
        let window = launch()
        _ = window
        let browser = try browser
        let root = browser.rootView
        let first = try await greenPage()
        let second = try await openTabAndWait(fixtureURL("/page-b"))
        browser.selectTab(id: first.id)
        let webFirst = try webView(of: first), webSecond = try webView(of: second)

        // Select another tab mid-change.
        browser.toggleSidebar()
        await expectRunning(root)
        root.advanceTransition(toFraction: 0.5)
        browser.selectTab(id: second.id)
        root.advanceTransition(toFraction: 0.7)
        root.layoutSubtreeIfNeeded()
        assertSame(webRect(webSecond), cardRect(browser), "the page switched to mid-change follows the card")
        root.advanceTransition(toFraction: 1)
        await assertSettled(webSecond, browser, "tab switched mid-change", collapsed: true)
        XCTAssertEqual(webFirst.superview == nil || webFirst.window == nil, true, "the old page is not left in the window")

        // And before the picture arrives.
        browser.toggleSidebar()
        browser.selectTab(id: first.id)
        if await startRunning(root) { root.advanceTransition(toFraction: 0.5) }
        browser.selectTab(id: second.id)
        if root.isTransitioning { root.advanceTransition(toFraction: 1) }
        await assertSettled(webSecond, browser, "tab switched while taking the picture", collapsed: false)

        // Navigation mid-change.
        browser.toggleSidebar()
        await expectRunning(root)
        root.advanceTransition(toFraction: 0.3)
        _ = try await js("location.href = '/page-a'; 0", in: second)
        _ = await waitUntil(timeout: 6) { second.state.url?.path() == "/page-a" && !second.state.isLoading }
        root.advanceTransition(toFraction: 0.8)
        root.advanceTransition(toFraction: 1)
        await assertSettled(webSecond, browser, "navigation mid-change", collapsed: true)
        XCTAssertEqual(second.state.url?.path(), "/page-a")

        // Closing the shown tab mid-change.
        browser.toggleSidebar()
        await expectRunning(root)
        root.advanceTransition(toFraction: 0.5)
        browser.closeTab(id: second.id)
        root.advanceTransition(toFraction: 0.8)
        root.advanceTransition(toFraction: 1)
        await assertSettled(browser.selectedTab.flatMap { try? self.webView(of: $0) }, browser, "tab closed mid-change", collapsed: false)
    }

    func scenarioTabCrashingMidChangeLeavesNoStuckCover() async throws {
        let window = launch()
        _ = window
        let browser = try browser
        let root = browser.rootView
        let tab = try await openTabAndWait(fixtureURL("/crash-oom", secondary: true))
        let web = try webView(of: tab)
        browser.toggleSidebar()
        await expectRunning(root)
        root.advanceTransition(toFraction: 0.4)
        kill(try webPID(web), SIGKILL)
        let crashed = await waitUntil(timeout: 10) { tab.state.isCrashed }
        XCTAssertTrue(crashed)
        root.advanceTransition(toFraction: 0.7)
        root.advanceTransition(toFraction: 1)
        await assertSettled(nil, browser, "crash mid-change", collapsed: true)
        // The crashed tab still lays out in the card (its banner), and the next change works.
        browser.toggleSidebar()
        if await startRunning(root) { root.advanceTransition(toFraction: 1) }
        await assertSettled(nil, browser, "after the crash", collapsed: false)
    }

    func scenarioSplitPaneAddedAndRemovedMidChange() async throws {
        let window = launch()
        _ = window
        let browser = try browser
        let root = browser.rootView
        let first = try await greenPage()
        let other = try await openTabAndWait(fixtureURL("/split/pane-b"))
        browser.selectTab(id: first.id)
        let webFirst = try webView(of: first), webOther = try webView(of: other)

        browser.toggleSidebar()
        await expectRunning(root)
        root.advanceTransition(toFraction: 0.4)
        XCTAssertTrue(browser.addToSplit(other.id))
        root.advanceTransition(toFraction: 0.7)
        root.advanceTransition(toFraction: 1)
        await assertSettled(webFirst, browser, "pane added mid-change", collapsed: true)
        XCTAssertEqual(webOther.frame, webOther.superview?.bounds)

        browser.toggleSidebar()
        await expectRunning(root)
        root.advanceTransition(toFraction: 0.4)
        browser.unsplitCurrent()
        root.advanceTransition(toFraction: 0.7)
        root.advanceTransition(toFraction: 1)
        await assertSettled(webFirst, browser, "unsplit mid-change", collapsed: false)
    }

    func scenarioEaselAndStartPageSelectedMidChange() async throws {
        let window = launch()
        _ = window
        let browser = try browser
        let root = browser.rootView
        let tab = try await greenPage()
        let web = try webView(of: tab)
        let easel = try XCTUnwrap(browser.newEasel())
        _ = await waitUntil(timeout: 4) { self.driver.findView(identifier: "aere.easelCanvas", in: window) != nil }
        browser.selectTab(id: tab.id)
        browser.toggleSidebar()
        await expectRunning(root)
        root.advanceTransition(toFraction: 0.4)
        browser.selectTab(id: easel)
        root.advanceTransition(toFraction: 0.7)
        root.advanceTransition(toFraction: 1)
        await assertSettled(nil, browser, "easel selected mid-change", collapsed: true)
        let canvas = try XCTUnwrap(driver.findView(identifier: "aere.easelCanvas", in: window))
        XCTAssertEqual(canvas.frame, canvas.superview?.bounds)
        XCTAssertEqual(canvas.convert(canvas.bounds, to: nil), cardRect(browser), "the Sketchbook fills the card")

        // From the Easel back to the page, mid-change.
        browser.toggleSidebar()
        await expectRunning(root)
        root.advanceTransition(toFraction: 0.4)
        browser.selectTab(id: tab.id)
        root.advanceTransition(toFraction: 1)
        await assertSettled(web, browser, "page selected mid-change", collapsed: false)

        // Close the page tab (no tab selected: the start page) mid-change.
        browser.selectTab(id: tab.id)
        browser.toggleSidebar()
        await expectRunning(root)
        root.advanceTransition(toFraction: 0.4)
        browser.closeTab(id: tab.id)
        browser.closeTab(id: easel)
        root.advanceTransition(toFraction: 1)
        await assertSettled(nil, browser, "start page mid-change", collapsed: true)
    }

    // MARK: Reduce Motion, appearances, sidebar side

    func scenarioReduceMotionIsInstantEvenWithTheOverride() async throws {
        let window = launch(["--reduce-motion"])
        let browser = try browser
        let root = browser.rootView
        let tab = try await greenPage()
        let web = try webView(of: tab)
        XCTAssertTrue(AereTheme.reduceMotion)
        for index in 0..<4 {
            press(window)
            XCTAssertEqual(root.isSidebarCollapsed, index % 2 == 0, "each press changes it at once")
            XCTAssertFalse(root.isTransitioning)
            XCTAssertFalse(root.container.isTransitioning)
        }
        XCTAssertEqual(root.transitionsStarted, 0)
        root.setSidebarCollapsed(true, animated: false)
        root.setSidebarRevealed(true)
        XCTAssertEqual(root.slidesInFlight, 0)
        root.setSidebarRevealed(false)
        XCTAssertEqual(root.slidesInFlight, 0)
        await assertSettled(web, browser, "reduce motion", collapsed: true)
    }

    func scenarioMidChangeLookLightLeft() async throws { try await midChangeLook(dark: false, onRight: false, name: "light-left") }
    func scenarioMidChangeLookDarkLeft() async throws { try await midChangeLook(dark: true, onRight: false, name: "dark-left") }
    func scenarioMidChangeLookLightRight() async throws { try await midChangeLook(dark: false, onRight: true, name: "light-right") }
    func scenarioMidChangeLookDarkRight() async throws { try await midChangeLook(dark: true, onRight: true, name: "dark-right") }

    // MARK: Floating sidebar

    func scenarioFloatingSlideToggledMidSlideAndHoverRevealDuringAChange() async throws {
        BrowserRootView.holdsTransitionClock = false
        BrowserRootView.sidebarAnimationOverride = 0.4
        let window = launch()
        _ = window
        let browser = try browser
        let root = browser.rootView
        let tab = try await greenPage()
        let web = try webView(of: tab)
        root.setSidebarCollapsed(true, animated: false)
        root.layoutSubtreeIfNeeded()

        // Reveal, then expand mid-slide.
        root.setSidebarRevealed(true)
        XCTAssertEqual(root.slidesInFlight, 1)
        await settle(0.12)
        browser.toggleSidebar()
        await assertSettled(web, browser, "expanded mid-slide", collapsed: false)

        // Collapse, reveal, hide, collapse/expand while the hide slides.
        browser.toggleSidebar()
        await assertSettled(web, browser, "collapsed", collapsed: true)
        root.setSidebarRevealed(true)
        _ = await waitUntil(timeout: 3) { root.slidesInFlight == 0 }
        root.setSidebarRevealed(false)
        await settle(0.1)
        browser.toggleSidebar()
        await assertSettled(web, browser, "expanded mid-hide", collapsed: false)
        browser.toggleSidebar()
        await settle(0.05)
        browser.toggleSidebar()
        await assertSettled(web, browser, "double toggle", collapsed: false)

        // Hover reveal during a collapse transition: the change lands, then the sidebar reveals.
        BrowserRootView.holdsTransitionClock = true
        browser.toggleSidebar()
        await expectRunning(root)
        root.advanceTransition(toFraction: 0.3)
        movePointer(to: NSPoint(x: 3, y: root.bounds.midY), in: root)
        XCTAssertFalse(root.isTransitioning, "the reveal lands the change")
        XCTAssertTrue(root.isSidebarRevealed)
        _ = await waitUntil(timeout: 3) { root.slidesInFlight == 0 }
        XCTAssertEqual(root.sidebar.frame, root.floatingSidebarFrame)
        // Hover reveal during an expand transition is ignored (docking).
        browser.toggleSidebar()
        await expectRunning(root)
        root.advanceTransition(toFraction: 0.3)
        movePointer(to: NSPoint(x: 3, y: root.bounds.midY), in: root)
        XCTAssertTrue(root.isTransitioning, "no reveal while docking")
        root.advanceTransition(toFraction: 1)
        await assertSettled(web, browser, "hover while docking", collapsed: false)
    }

    // MARK: Resize handle through the fold-away

    func scenarioDraggingTheHandleBackAndForthThroughTheFoldAwayWithAnimation() async throws {
        for held in [true, false] {
            BrowserRootView.holdsTransitionClock = held
            BrowserRootView.sidebarAnimationOverride = held ? 0.4 : 0.2
            let window = launch()
            let browser = try browser
            let root = browser.rootView
            let tab = try await greenPage()
            let web = try webView(of: tab)
            let token = try await loadToken(of: tab)
            root.layoutSubtreeIfNeeded()
            let centre = NSPoint(x: root.resizeHandle.frame.midX, y: root.resizeHandle.frame.midY)
            mouse(.leftMouseDown, at: centre, in: root)
            for round in 0..<6 {
                mouse(.leftMouseDragged, at: NSPoint(x: centre.x - 230, y: centre.y), in: root)
                XCTAssertTrue(root.isSidebarCollapsed, "folded (round \(round), held \(held))")
                if held, await startRunning(root) { root.advanceTransition(toFraction: 0.5) }
                else if !held { await settle(0.03) }
                mouse(.leftMouseDragged, at: NSPoint(x: centre.x - 60, y: centre.y), in: root)
                XCTAssertFalse(root.isSidebarCollapsed, "docked again (round \(round))")
                if held, await startRunning(root) { root.advanceTransition(toFraction: 0.5) }
                else if !held { await settle(0.03) }
            }
            // End folded away, button released while the change runs.
            mouse(.leftMouseDragged, at: NSPoint(x: centre.x - 230, y: centre.y), in: root)
            mouse(.leftMouseUp, at: NSPoint(x: centre.x - 230, y: centre.y), in: root)
            if held, root.isTransitioning, await startRunning(root) { root.advanceTransition(toFraction: 1) }
            await assertSettled(web, browser, "after the drag (held \(held))", collapsed: true)
            XCTAssertTrue(root.resizeHandle.isHidden, "no handle on the hidden sidebar")
            XCTAssertEqual(AereSettings.shared.sidebarWidth, SidebarWidth.default, accuracy: 0.5, "the old width is kept")
            let after = try await loadToken(of: tab)
            XCTAssertEqual(after, token, "no reload")
            press(window)
            if held, await startRunning(root) { root.advanceTransition(toFraction: 1) }
            await assertSettled(web, browser, "docked after the drag", collapsed: false)
            XCTAssertEqual(root.sidebar.frame.width, SidebarWidth.default, accuracy: 0.5)
        }
    }

    // MARK: Pages that never paint

    func scenarioBusyPageDoesNotHoldTheMoveBack() async throws {
        let window = launch()
        _ = window
        let browser = try browser
        let root = browser.rootView
        let tab = try await openTabAndWait(fixtureURL("/page-a"))
        let web = try webView(of: tab)
        let pid = try webPID(web)
        // The page's script never returns: no snapshot can be taken.
        web.evaluateJavaScript("while (true) {}") { _, _ in }
        await settle(0.1)
        let started = root.transitionsStarted
        browser.toggleSidebar()
        XCTAssertTrue(root.isSidebarCollapsed)
        XCTAssertEqual(root.transitionsStarted, started + 1)
        XCTAssertTrue(root.transitionIsRunning, "a page that never answers does not hold the move back")
        root.advanceTransition(toFraction: 0.5)
        root.advanceTransition(toFraction: 1)
        let landed = await waitUntil(timeout: 3) { !root.isTransitioning }
        XCTAssertTrue(landed, "the change lands")
        XCTAssertFalse(root.container.isTransitioning)
        XCTAssertFalse(root.hasTransitionClock)
        browser.toggleSidebar()
        if root.transitionIsRunning { root.advanceTransition(toFraction: 1) }
        _ = await waitUntil(timeout: 3) { !root.isTransitioning }
        XCTAssertFalse(root.isSidebarCollapsed)
        kill(pid, SIGKILL)
        _ = await waitUntil(timeout: 10) { tab.state.isCrashed }
        await assertSettled(nil, browser, "busy page", collapsed: false)
    }

    func scenarioPageThatNeverFinishedLoadingStillAnimatesOrChangesAtOnce() async throws {
        let window = launch()
        _ = window
        let browser = try browser
        let root = browser.rootView
        let tab = browser.openTab(url: fixtureURL("/hang"))
        await settle(0.15)
        let web = try webView(of: tab)
        browser.toggleSidebar()
        let done = await waitUntil(timeout: 3) { root.transitionIsRunning || !root.isTransitioning }
        XCTAssertTrue(done)
        if root.isTransitioning { root.advanceTransition(toFraction: 0.5); root.advanceTransition(toFraction: 1) }
        await assertSettled(web, browser, "hung load", collapsed: true)
        browser.toggleSidebar()
        if await waitUntil(timeout: 3, condition: { root.transitionIsRunning || !root.isTransitioning }), root.isTransitioning {
            root.advanceTransition(toFraction: 1)
        }
        await assertSettled(web, browser, "hung load back", collapsed: false)
    }

    // MARK: Helpers

    func launch(dark: Bool = false, _ extra: [String] = []) -> NSWindow {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", dark ? "Dark" : "Light"] + extra)
        window.setContentSize(NSSize(width: 1200, height: 800))
        return window
    }

    func greenPage() async throws -> BrowserTabHandle {
        let tab = try await openTabAndWait(fixtureURL("/page-a"))
        _ = try await js("document.documentElement.style.background='#2a9d3f'; document.body.innerHTML='<div style=\\'position:fixed;left:0;right:0;top:0;height:90px;background:#c33\\'></div>'; document.body.style.background='#2a9d3f'; 0", in: tab)
        await settle(0.05)
        return tab
    }

    func cardRect(_ browser: BrowserWindowController) -> NSRect {
        let container = browser.rootView.container
        return container.convert(container.cardRect.insetBy(dx: 1, dy: 1), to: nil)
    }

    func isAtRest(_ root: BrowserRootView) -> Bool {
        !root.isTransitioning && !root.container.isTransitioning && root.container.backdropCount == 0
            && !root.hasTransitionClock && root.slidesInFlight == 0
    }

    /// Waits until nothing is moving, then checks the invariants of a settled window: counters balanced, the web view
    /// fills its pane (and the page the card), nothing pinned, no display link, layers at their model positions.
    func assertSettled(_ web: WKWebView?, _ browser: BrowserWindowController, _ label: String,
                               collapsed: Bool? = nil) async {
        let root = browser.rootView
        let rested = await waitUntil(timeout: 5) { self.isAtRest(root) }
        XCTAssertTrue(rested, "\(label): nothing moves any more (transitioning \(root.isTransitioning), container moving \(root.container.isTransitioning), backdrops \(root.container.backdropCount), link \(root.hasTransitionClock), slides \(root.slidesInFlight))")
        XCTAssertEqual(root.transitionsStarted, root.transitionsFinished, "\(label): started == finished")
        if let collapsed { XCTAssertEqual(root.isSidebarCollapsed, collapsed, "\(label): collapsed flag") }
        root.layoutSubtreeIfNeeded()
        if let web, web.window != nil {
            XCTAssertEqual(web.frame, web.superview?.bounds, "\(label): the web view fills its pane")
            if !root.container.isShowingSplit {
                XCTAssertEqual(web.convert(web.bounds, to: nil), cardRect(browser), "\(label): the page fills the card")
            }
        }
        if !root.isSidebarCollapsed {
            XCTAssertFalse(root.sidebar.isHidden, "\(label): docked sidebar is shown")
            let dockedEdge = root.isSidebarOnRight ? BrowserRootView.outerEdge - AereTheme.shadowOffset : BrowserRootView.bezelThickness + root.effectiveSidebarWidth
            XCTAssertEqual(root.container.frame.minX, dockedEdge, accuracy: 0.5, "\(label): card docked")
        } else if !root.isSidebarRevealed {
            XCTAssertEqual(root.container.frame.minX, BrowserRootView.outerEdge, accuracy: 0.5, "\(label): card full width")
        }
        // No leftover implicit animation: the presentation layers sit where the model says.
        // (#889) Flush first: in a long run the ordered-back window's last commit can be older than the final layout, and
        // `presentation()` then still shows the previous frame (260 vs 8) although nothing animates.
        CATransaction.flush()
        await settle(0.06)
        for view in [root.sidebar, root.container, root.header] as [NSView] where !view.isHidden {
            guard let layer = view.layer, let presentation = layer.presentation() else { continue }
            XCTAssertEqual(presentation.position.x, layer.position.x, accuracy: 0.6, "\(label): \(type(of: view)) layer is where the model says")
            XCTAssertEqual(presentation.position.y, layer.position.y, accuracy: 0.6, "\(label): \(type(of: view)) layer y")
            XCTAssertEqual(presentation.bounds.width, layer.bounds.width, accuracy: 0.6, "\(label): \(type(of: view)) layer width")
        }
    }

    func expectRunning(_ root: BrowserRootView) async {
        let running = await startRunning(root)
        XCTAssertTrue(running, "the change starts moving")
    }

    func startRunning(_ root: BrowserRootView) async -> Bool {
        await waitUntil(timeout: 5) { root.transitionIsRunning }
    }

    func press(_ window: NSWindow, _ key: String = "s", flags: NSEvent.ModifierFlags = .command, code: UInt16 = 1) {
        XCTAssertTrue(driver.sendKeyEquivalent(characters: key, modifierFlags: flags, keyCode: code, in: window))
    }

    func composedBitmap(_ window: NSWindow, name: String) async -> NSBitmapImageRep? {
        await saveComposedSnapshot(window: window, name)
        guard let data = try? Data(contentsOf: Self.snapshotDirectory.appendingPathComponent("\(name).png")) else { return nil }
        return NSBitmapImageRep(data: data)
    }

    func share(of color: NSColor, in bitmap: NSBitmapImageRep, rect: NSRect, window: NSWindow) -> Double {
        let scale = CGFloat(bitmap.pixelsWide) / (window.contentView?.bounds.width ?? 1)
        let height = window.contentView?.bounds.height ?? 1
        guard let target = color.usingColorSpace(.sRGB) else { return 0 }
        var hit = 0, total = 0
        let inset = rect.insetBy(dx: 12, dy: 12)
        guard inset.width > 0, inset.height > 0 else { return 0 }
        for y in stride(from: inset.minY, to: inset.maxY, by: 6) {
            for x in stride(from: inset.minX, to: inset.maxX, by: 6) {
                guard let c = driver.srgbColor(in: bitmap, x: Int(x * scale), y: Int((height - y) * scale)) else { continue }
                total += 1
                if abs(c.redComponent - target.redComponent) < 0.06, abs(c.greenComponent - target.greenComponent) < 0.06,
                   abs(c.blueComponent - target.blueComponent) < 0.06 { hit += 1 }
            }
        }
        return total == 0 ? 0 : Double(hit) / Double(total)
    }

    func milliseconds(_ body: () -> Void) -> Double {
        let start = CACurrentMediaTime()
        body()
        return (CACurrentMediaTime() - start) * 1000
    }

    func webPID(_ web: WKWebView) throws -> Int32 {
        try XCTUnwrap((web.value(forKey: "_webProcessIdentifier") as? NSNumber)?.int32Value)
    }

    // Trackpad scroll events (as SpaceSwipeSmokeE2ETests).
    func scroll(at point: NSPoint, in window: NSWindow, dx: Int32, phase: Int64) {
        guard let cg = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: 0, wheel2: dx, wheel3: 0) else { return XCTFail("no scroll event") }
        let screen = window.convertPoint(toScreen: point)
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        cg.location = CGPoint(x: screen.x, y: primaryHeight - screen.y)
        cg.timestamp = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
        cg.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
        cg.setIntegerValueField(.scrollWheelEventPointDeltaAxis2, value: Int64(dx))
        cg.setIntegerValueField(.scrollWheelEventScrollPhase, value: phase)
        cg.setIntegerValueField(.mouseEventWindowUnderMousePointer, value: Int64(window.windowNumber))
        cg.setIntegerValueField(.mouseEventWindowUnderMousePointerThatCanHandleThisEvent, value: Int64(window.windowNumber))
        if let inverted = CGEventField(rawValue: 137) { cg.setIntegerValueField(inverted, value: 1) }
        if let event = NSEvent(cgEvent: cg) { window.sendEvent(event) }
    }

    func sidebarPoint(_ root: BrowserRootView) -> NSPoint {
        root.sidebar.convert(NSPoint(x: root.sidebar.bounds.midX, y: root.sidebar.bounds.midY), to: nil)
    }

    func movePointer(to point: NSPoint, in root: BrowserRootView) {
        guard let window = root.window,
              let event = NSEvent.mouseEvent(with: .mouseMoved, location: root.convert(point, to: nil), modifierFlags: [],
                                             timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                             context: nil, eventNumber: 0, clickCount: 0, pressure: 0) else { return }
        window.sendEvent(event)
    }

    func mouse(_ type: NSEvent.EventType, at point: NSPoint, in root: BrowserRootView) {
        guard let window = root.window else { return }
        let location = root.convert(point, to: nil)
        if let event = NSEvent.mouseEvent(with: type, location: location, modifierFlags: [],
                                          timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                          context: nil, eventNumber: 1, clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1) {
            window.sendEvent(event)
        }
    }

    func midChangeLook(dark: Bool, onRight: Bool, name: String) async throws {
        let window = launch(dark: dark)
        let browser = try browser
        let root = browser.rootView
        let tab = try await greenPage()
        let web = try webView(of: tab)
        if onRight { AereSettings.shared.setSidebarOnRight(true) }
        root.layoutSubtreeIfNeeded()
        for collapsing in [true, false] {
            browser.toggleSidebar()
            await expectRunning(root)
            XCTAssertTrue(root.container.isTransitioning)
            for fraction in [0.0, 0.5, 0.95] {
                root.advanceTransition(toFraction: CGFloat(fraction))
                let shot = await composedBitmap(window, name: "smoothqa-\(name)-\(collapsing ? "collapse" : "expand")-\(Int(fraction * 100))")
                let bitmap = try XCTUnwrap(shot)
                let card = cardRect(browser)
                XCTAssertGreaterThan(share(of: green, in: bitmap, rect: card, window: window), 0.8, "\(name) \(collapsing) \(fraction): page colour fills the card")
                let top = NSRect(x: card.minX, y: card.maxY - 100, width: card.width, height: 90)
                let bottom = NSRect(x: card.minX, y: card.minY + 10, width: card.width, height: 90)
                XCTAssertGreaterThan(share(of: red, in: bitmap, rect: top, window: window), 0.7, "\(name) red bar on top at \(fraction)")
                XCTAssertLessThan(share(of: red, in: bitmap, rect: bottom, window: window), 0.1, "no red at the bottom at \(fraction)")
                // The pane sits on the stationary edge: trailing for a left sidebar, leading for a right one.
                let clip = root.container.cardRect.insetBy(dx: 1, dy: 1)
                let local = root.container.convert(web.bounds, from: web)
                if onRight { XCTAssertEqual(local.minX, clip.minX, accuracy: 1.5, "right sidebar: page pinned at the leading edge") }
                else { XCTAssertEqual(local.maxX, clip.maxX, accuracy: 1.5, "left sidebar: pinned at the trailing edge") }
            }
            root.advanceTransition(toFraction: 1)
            await assertSettled(web, browser, "\(name) \(collapsing)", collapsed: collapsing)
        }
    }
}
