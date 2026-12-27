@testable import Aere_Browser
import AppKit
import CoreFoundation
import CoreGraphics
import Foundation
import QuartzCore
import SwiftUI
import WebKit
import XCTest

/// PageEdgeAdversarial: scenarios and helpers of SidebarCollapseE2ETests, moved from AdversarialPageEdgeE2ETests.swift.
@MainActor
extension SidebarCollapseE2ETests {

    // MARK: 1. Backdrop save / restore races

    func scenarioOverlappingCollapsesKeepTheTrueOriginalBackground() async throws {
        let window = launch()
        let browser = try browser, root = browser.rootView
        let tab = try await colouredPage()
        let web = try webView(of: tab)
        web.setPrivateBackground(sentinel)
        let original = web.privateBackground
        XCTAssertTrue(same(original, sentinel), "the sentinel is readable back")
        for presses in [2, 3, 5] {
            for _ in 0..<presses {
                press(window)
                XCTAssertTrue(root.transitionIsRunning)
                run(root, to: [0.3, 0.6])
                // No await between the presses: the previous end's restore cannot have run yet.
            }
            run(root, to: [1])
            await assertBackdropGone([web], original: [original], "\(presses) presses")
            // Parity: an odd count of presses leaves it collapsed; put it back for the next round.
            if root.isSidebarCollapsed { press(window); run(root, to: [1]); _ = await waitUntil(timeout: 4) { !root.isTransitioning && root.container.backdropCount == 0 } }
            XCTAssertEqual(root.container.backdropCount, 0)
        }
        XCTAssertEqual(root.transitionsStarted, root.transitionsFinished)
    }

    func scenarioBeginDuringThePendingRestoreOfAnEndedCollapse() async throws {
        let window = launch()
        let browser = try browser, root = browser.rootView
        let tab = try await colouredPage()
        let web = try webView(of: tab)
        web.setPrivateBackground(sentinel)
        for _ in 0..<4 {
            press(window)
            run(root, to: [0.5, 1])           // end: restore scheduled, not run
            XCTAssertTrue(web.hasBackdrop, "restore still pending")
            await settle(0.01)                // maybe the callback runs now, maybe not
        }
        await assertBackdropGone([web], original: [sentinel], "pressed during pending restores")
    }

    func scenarioBackdropGoesBackAfterNavigationToAnotherSiteAndStaysOff() async throws {
        let window = launch()
        let browser = try browser, root = browser.rootView
        let tab = try await colouredPage("#102030")
        let web = try webView(of: tab)
        let original = web.privateBackground
        press(window)
        run(root, to: [0.4])
        XCTAssertTrue(web.backdropIsPageColour, "page colour set during the move")
        _ = try await js("location.href='/page-b'; 0", in: tab)
        _ = await waitUntil(timeout: 6) { tab.state.url?.path() == "/page-b" && !tab.state.isLoading }
        run(root, to: [0.8, 1])
        await assertBackdropGone([web], original: [original], "after a navigation mid-move")
        // A new page on the same web view: its own colour must not be the old site's.
        press(window)
        run(root, to: [0.5, 1])
        await assertBackdropGone([web], original: [original], "second collapse after navigating")
    }

    func scenarioTabSwitchedAndTabClosedMidMoveRestoreBothWebViews() async throws {
        let window = launch()
        let browser = try browser, root = browser.rootView
        let first = try await colouredPage("#aa3333")
        let second = try await colouredPage("#3333aa", path: "/page-b")
        browser.selectTab(id: first.id)
        let webFirst = try webView(of: first), webSecond = try webView(of: second)
        webFirst.setPrivateBackground(sentinel)
        webSecond.setPrivateBackground(sentinel)
        press(window)
        run(root, to: [0.3])
        XCTAssertGreaterThan(root.container.backdropCount, 0)
        browser.selectTab(id: second.id)          // the old web view leaves the card mid-move
        XCTAssertTrue(webSecond.backdropIsPageColour, "the page switched to mid-move gets the backdrop too")
        run(root, to: [0.7, 1])
        await assertBackdropGone([webFirst, webSecond], original: [sentinel, sentinel], "tab switched mid-move")
        XCTAssertNil(webFirst.window, "the old page is out of the window")

        press(window)
        run(root, to: [0.3])
        browser.closeTab(id: second.id)
        run(root, to: [0.7, 1])
        await assertBackdropGone([webSecond], original: [sentinel], "tab closed mid-move")
        let rest = await waitUntil(timeout: 4) { !root.isTransitioning && root.container.backdropCount == 0 }
        XCTAssertTrue(rest)
    }

    func scenarioCrashedWebProcessAndWindowCloseMidMoveLeaveNoBackdrop() async throws {
        let window = launch()
        let browser = try browser, root = browser.rootView
        let tab = try await openTabAndWait(fixtureURL("/crash-oom", secondary: true))
        let web = try webView(of: tab)
        web.setPrivateBackground(sentinel)
        press(window)
        run(root, to: [0.4])
        let pid = try XCTUnwrap((web.value(forKey: "_webProcessIdentifier") as? NSNumber)?.int32Value)
        kill(pid, SIGKILL)
        let crashed = await waitUntil(timeout: 10) { tab.state.isCrashed }
        XCTAssertTrue(crashed)
        run(root, to: [0.8, 1])
        await assertBackdropGone([web], original: [sentinel], "crash mid-move")
        XCTAssertEqual(root.transitionsStarted, root.transitionsFinished)

        // The window closes mid-move: the display link and the backdrop go with it.
        let other = try await colouredPage("#445566")
        let webOther = try webView(of: other)
        webOther.setPrivateBackground(sentinel)
        press(window)
        run(root, to: [0.5])
        window.close()
        await assertBackdropGone([webOther], original: [sentinel], "window closed mid-move")
        XCTAssertFalse(root.hasTransitionClock)
        XCTAssertEqual(root.transitionsStarted, root.transitionsFinished)
    }

    func scenarioSplitPaneRemovedMidMoveAndWebViewOutsideAnyWindow() async throws {
        let window = launch()
        let browser = try browser, root = browser.rootView
        let a = try await colouredPage("#cc5522")
        let b = try await openTabAndWait(fixtureURL("/split/pane-b"))
        browser.selectTab(id: a.id)
        XCTAssertTrue(browser.addToSplit(b.id))
        await settle(0.1)
        let webA = try webView(of: a), webB = try webView(of: b)
        webA.setPrivateBackground(sentinel)
        webB.setPrivateBackground(sentinel)
        press(window)
        run(root, to: [0.3])
        XCTAssertEqual(root.container.backdropCount, 2)
        browser.unsplitCurrent()
        run(root, to: [0.7, 1])
        await assertBackdropGone([webA, webB], original: [sentinel, sentinel], "pane removed mid-move")

        // A web view that is in no window never gets a presentation callback: the fallback restores it.
        let loose = WKWebView(frame: NSRect(x: 0, y: 0, width: 300, height: 200), configuration: WKWebViewConfiguration())
        loose.setPrivateBackground(sentinel)
        loose.beginBackdrop()
        XCTAssertTrue(loose.hasBackdrop)
        loose.beginBackdrop()                    // overlapping begin
        loose.endBackdrop()
        loose.endBackdrop()
        await assertBackdropGone([loose], original: [sentinel], "loose web view")
    }

    // MARK: 3. Page colours: nil, transparent, dark, incognito-like (non-persistent store)

    func scenarioBackdropColourForTransparentDarkAndNonPersistentPages() async throws {
        _ = launch()
        let configurations: [(String, WKWebViewConfiguration)] = [
            ("default", WKWebViewConfiguration()),
            ("non-persistent", { let c = WKWebViewConfiguration(); c.websiteDataStore = .nonPersistent(); return c }()),
        ]
        let pages = [
            "<html><body style='background:transparent'>transparent</body></html>",
            "<html><head><meta name='color-scheme' content='dark'></head><body>dark</body></html>",
            "<html><body style='background:rgba(0,0,0,0)'></body></html>",
            "",
        ]
        for (name, configuration) in configurations {
            for (index, html) in pages.enumerated() {
                let web = WKWebView(frame: NSRect(x: 0, y: 0, width: 400, height: 300), configuration: configuration)
                web.setPrivateBackground(sentinel)
                web.loadHTMLString(html, baseURL: nil)
                await settle(0.05); _ = await waitUntil(timeout: 4) { !web.isLoading }   // loaded (the page colour is known)
                web.beginBackdrop()
                XCTAssertTrue(web.hasBackdrop, "\(name) page \(index)")
                // Whatever the page colour is (clear, dark, nil), it is what the view shows, and it comes off again.
                XCTAssertTrue(same(web.privateBackground, web.underPageBackgroundColor), "\(name) page \(index): shows the under-page colour")
                web.endBackdrop()
                await assertBackdropGone([web], original: [sentinel], "\(name) page \(index)")
            }
        }
        // Setting nil as the original works too.
        let web = WKWebView(frame: .zero, configuration: WKWebViewConfiguration())
        web.setPrivateBackground(nil)
        let before = web.privateBackground
        web.beginBackdrop(); web.endBackdrop()
        await assertBackdropGone([web], original: [before], "nil original")
    }

    func scenarioEveryLayoutFollowsTheCardInBothDirectionsAndOnBothSides() async throws {
        for onRight in [false, true] {
            let window = launch()
            if onRight { AereSettings.shared.setSidebarOnRight(true) }
            let browser = try browser, root = browser.rootView
            var tabs: [BrowserTabHandle] = [try await colouredPage()]
            for _ in 0..<3 { tabs.append(try await openTabAndWait(fixtureURL("/split/pane-b"))) }
            browser.selectTab(id: tabs[0].id)
            await settle(0.03)
            for collapsing in [true, false] {
                if !collapsing { root.setSidebarCollapsed(true, animated: false) }
                press(window)
                XCTAssertTrue(root.transitionIsRunning)
                sweep(browser, label: "full card right=\(onRight) collapsing=\(collapsing)", onRight: onRight, collapsing: collapsing)
                run(root, to: [1])
                assertFillsCard(browser, "settled")
                if !collapsing { /* expanded */ } else { root.setSidebarCollapsed(false, animated: false) }
            }
            // Split View with 2, 3 and 4 panes in all three layouts.
            for count in 2...4 {
                if count > 2 { XCTAssertTrue(browser.addToSplit(tabs[count - 1].id)) } else { XCTAssertTrue(browser.addToSplit(tabs[1].id)) }
                await settle(0.05)
                for layout in [SplitLayout.horizontal, .vertical, .grid] {
                    browser.setSplitLayout(layout)
                    await settle(0.03)
                    for collapsing in [true, false] {
                        if !collapsing { root.setSidebarCollapsed(true, animated: false) }
                        press(window)
                        XCTAssertTrue(root.transitionIsRunning, "\(count) panes \(layout)")
                        sweep(browser, label: "\(count) panes \(layout) right=\(onRight) collapsing=\(collapsing)", onRight: onRight, collapsing: collapsing)
                        run(root, to: [1])
                        assertFillsCard(browser, "\(count) panes \(layout) settled")
                        if collapsing { root.setSidebarCollapsed(false, animated: false) }
                    }
                }
            }
            XCTAssertEqual(root.transitionsStarted, root.transitionsFinished)
        }
    }

    func scenarioEaselAndStartPageFollowTheCard() async throws {
        let window = launch()
        let browser = try browser, root = browser.rootView
        _ = try await colouredPage()
        let easel = try XCTUnwrap(browser.newEasel())
        _ = await waitUntil(timeout: 4) { root.container.hostedEasel != nil }
        XCTAssertNotNil(root.container.hostedEasel)
        for collapsing in [true, false] {
            if !collapsing { root.setSidebarCollapsed(true, animated: false) }
            press(window)
            sweep(browser, label: "easel collapsing=\(collapsing)", onRight: false, collapsing: collapsing, easel: true)
            run(root, to: [1])
            if collapsing { root.setSidebarCollapsed(false, animated: false) }
        }
        _ = easel
        // Start page: close every tab.
        for id in Array(browser.workspace.items.keys) { browser.closeTab(id: id) }
        await settle(0.05)
        press(window)
        if root.transitionIsRunning {
            for f in stride(from: 0.0, through: 0.9, by: 0.3) {
                root.advanceTransition(toFraction: CGFloat(f))
                root.layoutSubtreeIfNeeded()
                let start = root.container.primaryPane.placeholder
                if let start, start.window != nil {
                    XCTAssertEqual(start.convert(start.bounds, to: nil).minX, cardRect(browser).minX, accuracy: 0.6, "start page @\(f)")
                }
            }
            run(root, to: [1])
        }
        XCTAssertEqual(root.transitionsStarted, root.transitionsFinished)
    }

    func scenarioWindowResizeFindBarNoticeAndFoldAwayMidMoveLeaveNoStalePaneSize() async throws {
        let window = launch()
        let browser = try browser, root = browser.rootView
        let tab = try await colouredPage()
        let web = try webView(of: tab)
        // Find bar open + collapse.
        browser.showFind()
        press(window)
        sweep(browser, label: "find bar open", onRight: false, collapsing: true)
        run(root, to: [1])
        browser.closeFind()
        // Window resize mid-move: lands the move, the page has the new card.
        press(window)
        run(root, to: [0.3, 0.5])
        window.setContentSize(NSSize(width: 980, height: 640))
        XCTAssertFalse(root.isTransitioning)
        root.layoutSubtreeIfNeeded()
        assertFillsCard(browser, "after a resize")
        XCTAssertEqual(web.frame, web.superview?.bounds)
        // A resize several times with the move running.
        press(window)
        for size in [1100, 900, 1000] {
            run(root, to: [0.4])
            window.setContentSize(NSSize(width: CGFloat(size), height: 700))
            if !root.isTransitioning { press(window) }
        }
        run(root, to: [1])
        root.layoutSubtreeIfNeeded()
        assertFillsCard(browser, "after several resizes")
        // A notice (JS alert prompt state is heavy; the crash notice is enough) shown mid-move keeps the fill.
        press(window)
        run(root, to: [0.4])
        _ = try? await js("setTimeout(() => alert('x'), 0); 0", in: tab)
        _ = await waitUntil(timeout: 4) { tab.state.pendingPrompt != nil }
        run(root, to: [0.7])
        assertFillsCard(browser, "with a prompt shown")
        run(root, to: [1])
        tab.state.pendingPrompt?.resolve(accepted: false)
        let rested = await waitUntil(timeout: 4) { !root.isTransitioning && root.container.backdropCount == 0 }
        XCTAssertTrue(rested)
    }

    func scenarioSpaceSwitchAndFloatingRevealMidMove() async throws {
        let window = launch()
        let browser = try browser, root = browser.rootView
        _ = try await colouredPage()
        let (_, work) = try makeWorkSpace(in: browser)
        let workTab = browser.openTab(url: fixtureURL("/page-b"))
        _ = workTab
        browser.switchToSpace(browser.workspace.spaces.first { $0.id != work.id }!.id)
        await settle(0.05)
        press(window)
        run(root, to: [0.3])
        browser.switchToSpace(work.id)
        run(root, to: [0.6])
        root.layoutSubtreeIfNeeded()
        assertFillsCard(browser, "Space switched mid-move")
        run(root, to: [1])
        let rested = await waitUntil(timeout: 4) { !root.isTransitioning && root.container.backdropCount == 0 && root.slidesInFlight == 0 }
        XCTAssertTrue(rested)
        assertFillsCard(browser, "settled after the Space switch")
        // Floating reveal while collapsed, then expand while it slides.
        root.setSidebarRevealed(true)
        press(window)
        run(root, to: [0.5, 1])
        let again = await waitUntil(timeout: 4) { !root.isTransitioning && root.container.backdropCount == 0 }
        XCTAssertTrue(again)
        assertFillsCard(browser, "expanded over a reveal")
    }

    // MARK: 5. Starts within a frame; hung page

    func scenarioFirstTickAlreadyMovesTheCardAndAHungPageDoesNotStretchAnything() async throws {
        let window = launch()
        let browser = try browser, root = browser.rootView
        let tab = try await colouredPage()
        let web = try webView(of: tab)
        let pid = try XCTUnwrap((web.value(forKey: "_webProcessIdentifier") as? NSNumber)?.int32Value)
        let before = cardRect(browser)
        let widthBefore = web.frame.width
        web.evaluateJavaScript("while (true) {}") { _, _ in }
        await settle(0.1)
        let start = CACurrentMediaTime()
        press(window)
        XCTAssertTrue(root.transitionIsRunning, "moving in the turn of the key press")
        var quickest = [CACurrentMediaTime() - start, .infinity]  // hiding, showing
        root.advanceTransition(toFraction: 0.02)
        root.layoutSubtreeIfNeeded()
        XCTAssertNotEqual(cardRect(browser).minX, before.minX, "the card moved by the first tick")
        XCTAssertNotEqual(web.frame.width, widthBefore, "so did the web view")
        assertFillsCard(browser, "first tick")
        run(root, to: [0.5])
        assertFillsCard(browser, "hung page, half way")
        run(root, to: [1])
        assertFillsCard(browser, "hung page, landed")
        // A wait for the hung page is in every press; a busy Mac is late for one of them.
        func pressAgain(_ times: Int) {
            for _ in 0..<times {
                let way = root.isSidebarCollapsed ? 1 : 0
                let start = CACurrentMediaTime()
                press(window)
                quickest[way] = min(quickest[way], CACurrentMediaTime() - start)
                run(root, to: [1])
            }
        }
        pressAgain(5)
        XCTAssertLessThan(quickest[0], 0.05, "no wait when it hides")
        XCTAssertLessThan(quickest[1], 0.05, "no wait when it shows")
        AereSettings.shared.setSidebarOnRight(true)
        defer { AereSettings.shared.setSidebarOnRight(false) }
        root.layoutSubtreeIfNeeded()
        quickest = [.infinity, .infinity]
        pressAgain(6)
        XCTAssertLessThan(quickest[0], 0.05, "on the right: no wait when it hides")
        XCTAssertLessThan(quickest[1], 0.05, "on the right: no wait when it shows")
        kill(pid, SIGKILL)
        _ = await waitUntil(timeout: 10) { tab.state.isCrashed }
    }

    // MARK: 6 + 7. No reload; idle afterwards

    func scenarioTenRapidTogglesDoNotReloadAndLeaveEverythingIdle() async throws {
        let window = launch()
        let browser = try browser, root = browser.rootView
        let tab = try await colouredPage()
        let web = try webView(of: tab)
        web.setPrivateBackground(sentinel)
        let token = try await loadToken(of: tab)
        let requests = fixtureServer.requestCount(matchingPath: "/page-a")
        let motion = AereMotion.activeCount
        for i in 0..<10 {
            press(window)
            run(root, to: [CGFloat(i % 3) * 0.3 + 0.1])
            XCTAssertTrue(try webView(of: tab) === web, "same web view object")
        }
        run(root, to: [1])
        await assertBackdropGone([web], original: [sentinel], "ten toggles")
        let sameToken = try await loadToken(of: tab)
        XCTAssertEqual(sameToken, token, "no reload")
        XCTAssertEqual(fixtureServer.requestCount(matchingPath: "/page-a"), requests)
        XCTAssertEqual(root.transitionsStarted, root.transitionsFinished)
        XCTAssertFalse(root.hasTransitionClock)
        XCTAssertFalse(root.container.isTransitioning)
        XCTAssertEqual(root.container.backdropCount, 0)
        XCTAssertEqual(AereMotion.activeCount, motion)
        XCTAssertNil(web.layer?.animationKeys())
        // The real clock too: ten presses 20 ms apart.
        BrowserRootView.holdsTransitionClock = false
        BrowserRootView.sidebarAnimationOverride = 0.12
        for _ in 0..<10 { press(window); await settle(0.02) }
        let idle = await waitUntil(timeout: 6) { !root.isTransitioning && !root.hasTransitionClock && root.container.backdropCount == 0 }
        XCTAssertTrue(idle)
        await assertBackdropGone([web], original: [sentinel], "ten real-clock toggles")
        XCTAssertEqual(root.transitionsStarted, root.transitionsFinished)
        XCTAssertEqual(AereMotion.activeCount, motion)
    }

    // MARK: 8. Instant paths apply no backdrop

    func scenarioReduceMotionAndMiniaturizedWindowApplyNoBackdrop() async throws {
        for args in [["--reduce-motion"], []] {
            let window = launch(args)
            let browser = try browser, root = browser.rootView
            let tab = try await colouredPage()
            let web = try webView(of: tab)
            web.setPrivateBackground(sentinel)
            if args.isEmpty {
                window.miniaturize(nil)
                let mini = await waitUntil(timeout: 3) { window.isMiniaturized }
                XCTAssertTrue(mini, "the window is miniaturized")
            }
            press(window)
            XCTAssertFalse(root.isTransitioning, "instant \(args)")
            XCTAssertEqual(root.container.backdropCount, 0)
            XCTAssertFalse(web.hasBackdrop)
            XCTAssertTrue(same(web.privateBackground, sentinel))
            if args.isEmpty { window.deminiaturize(nil) }
            root.layoutSubtreeIfNeeded()
            assertFillsCard(browser, "instant \(args)")
            if !args.isEmpty { assertSame(webRect(web), cardRect(browser), "instant \(args)") }
        }
        // The XCTest host without an override is instant, too.
        BrowserRootView.sidebarAnimationOverride = nil
        let window = launch()
        let browser = try browser, root = browser.rootView
        let tab = try await colouredPage()
        let web = try webView(of: tab)
        press(window)
        XCTAssertFalse(root.isTransitioning)
        XCTAssertFalse(web.hasBackdrop)
        assertFillsCard(browser, "no override")
    }

    // MARK: 9. Cost of one tick on a heavy page

    func scenarioPerTickMainThreadCostOnAHeavyPageWithTheRealClock() async throws {
        BrowserRootView.holdsTransitionClock = false
        BrowserRootView.sidebarAnimationOverride = 0.19
        let window = launch()
        let browser = try browser, root = browser.rootView
        let tab = try await openTabAndWait(fixtureURL("/page-a"))
        _ = try await js("""
        document.body.innerHTML = '<table style="width:100%">' + Array.from({length: 250}, (_, r) => '<tr>' + Array.from({length: 20}, (_, c) => '<td style="border:1px solid #888;padding:2px">cell ' + r + '-' + c + ' some words</td>').join('') + '</tr>').join('') + '</table>' + Array.from({length: 600}, (_, i) => '<div style="float:left;width:60px;height:20px;background:#ccd">' + i + '</div>').join(''); 0
        """, in: tab)
        await settle(0.2)
        let web = try webView(of: tab)
        _ = web
        var costs: [Double] = []
        var layoutDuringLoop = false
        root.onLayoutPass = { layoutDuringLoop = true }
        var started: CFAbsoluteTime = 0
        var armed = false
        let observer = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.afterWaiting.rawValue | CFRunLoopActivity.beforeWaiting.rawValue, true, 0) { _, activity in
            if activity == .afterWaiting { started = CFAbsoluteTimeGetCurrent(); layoutDuringLoop = false; armed = true }
            else if layoutDuringLoop, armed { MainActor.assumeIsolated { costs.append((CFAbsoluteTimeGetCurrent() - started) * 1000) } }
        }
        CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
        defer { CFRunLoopRemoveObserver(CFRunLoopGetMain(), observer, .commonModes); root.onLayoutPass = nil }
        for _ in 0..<4 {
            press(window)
            let done = await waitUntil(timeout: 5) { !root.isTransitioning }
            XCTAssertTrue(done)
            await settle(0.1)
        }
        XCTAssertGreaterThan(costs.count, 20, "enough ticks measured")
        let sorted = costs.sorted()
        let mean = costs.reduce(0, +) / Double(max(1, costs.count))
        // Whole run-loop turns that contained a layout pass: the tick plus whatever else the main thread did in that
        // turn (WebKit applying the page's new layer tree, the test's own polling). Informational: the tail is WebKit's.
        print(String(format: "M-METRIC page-edge run-loop turn with a tick (real clock, heavy page): %d turns, mean %.2f ms, median %.2f ms, p90 %.2f ms, max %.2f ms", costs.count, mean, sorted[sorted.count / 2], sorted[sorted.count * 9 / 10], sorted.last ?? 0))
        XCTAssertLessThan(sorted[sorted.count / 2], 16, "a typical turn with a tick fits one 60 Hz frame")

        // The tick itself: what Aere's own code (card frame, panes, layout) costs per step, paced like a display link
        // so the web process answers in between.
        BrowserRootView.holdsTransitionClock = true
        BrowserRootView.sidebarAnimationOverride = 0.4
        var ticks: [Double] = []
        for _ in 0..<3 {
            press(window)
            XCTAssertTrue(root.transitionIsRunning)
            for step in 1...30 {
                let start = CACurrentMediaTime()
                root.advanceTransition(toFraction: CGFloat(step) / 32)
                ticks.append((CACurrentMediaTime() - start) * 1000)
                await settle(0.008)
            }
            root.advanceTransition(toFraction: 1)
            await settle(0.05)
        }
        let tickMean = ticks.reduce(0, +) / Double(ticks.count), tickMax = ticks.max() ?? 0
        print(String(format: "M-METRIC page-edge tick body (held clock, heavy page, 8 ms pacing): %d ticks, mean %.2f ms, max %.2f ms", ticks.count, tickMean, tickMax))
        XCTAssertLessThan(tickMean, 4, "mean main-thread time per tick")
        XCTAssertLessThan(tickMax, 16, "worst tick")
    }

    func colouredPage(_ hex: String = "#2a9d3f", path: String = "/page-a") async throws -> BrowserTabHandle {
        let tab = try await openTabAndWait(fixtureURL(path))
        _ = try await js("document.documentElement.style.background='\(hex)'; document.body.style.background='\(hex)'; 0", in: tab)
        await settle(0.05)
        return tab
    }

    func webRect(_ web: WKWebView) -> NSRect { web.convert(web.bounds, to: nil) }

    func same(_ a: NSColor?, _ b: NSColor?) -> Bool {
        switch (a, b) {
        case (nil, nil): return true
        case let (x?, y?):
            guard let x = x.usingColorSpace(.sRGB), let y = y.usingColorSpace(.sRGB) else { return x == y }
            return abs(x.redComponent - y.redComponent) < 0.004 && abs(x.greenComponent - y.greenComponent) < 0.004
                && abs(x.blueComponent - y.blueComponent) < 0.004 && abs(x.alphaComponent - y.alphaComponent) < 0.004
        default: return false
        }
    }

    func run(_ root: BrowserRootView, to fractions: [CGFloat]) {
        for f in fractions { root.advanceTransition(toFraction: f) }
    }

    func assertBackdropGone(_ webs: [WKWebView], original: [NSColor?], _ label: String) async {
        let gone = await waitUntil(timeout: 4) { webs.allSatisfy { !$0.hasBackdrop } }
        XCTAssertTrue(gone, "\(label): no web view still holds a backdrop record")
        for (web, colour) in zip(webs, original) {
            XCTAssertTrue(same(web.privateBackground, colour), "\(label): background is back to what it was before (\(String(describing: web.privateBackground)) vs \(String(describing: colour)))")
        }
    }

    // MARK: 4. Continuity

    func assertFillsCard(_ browser: BrowserWindowController, _ label: String, easel: Bool = false) {
        let container = browser.rootView.container
        let card = cardRect(browser)
        if container.isShowingSplit {
            // The split container is the card; its outer panes' pages touch the card's left / right edges, and a pane's
            // web view is its pane's content (panes may carry a header strip, so heights are compared on the container).
            let split = container.splitView.convert(container.splitView.bounds, to: nil)
            for (x, y) in [(split.minX, card.minX), (split.maxX, card.maxX), (split.minY, card.minY), (split.maxY, card.maxY)] {
                XCTAssertEqual(x, y, accuracy: 0.6, "\(label) split container")
            }
            let rects = container.splitView.panes.compactMap { $0.content.hostedWebView }.map(webRect)
            XCTAssertFalse(rects.isEmpty, label)
            XCTAssertEqual(rects.map(\.minX).min() ?? -1, card.minX, accuracy: 0.6, "\(label) minX")
            XCTAssertEqual(rects.map(\.maxX).max() ?? -1, card.maxX, accuracy: 0.6, "\(label) maxX")
        } else if easel, let view = container.hostedEasel {
            let r = view.convert(view.bounds, to: nil)
            XCTAssertEqual(r.minX, card.minX, accuracy: 0.6, "\(label) easel minX")
            XCTAssertEqual(r.maxX, card.maxX, accuracy: 0.6, "\(label) easel maxX")
        } else if let web = container.primaryPane.hostedWebView {
            let r = webRect(web)
            for (x, y) in [(r.minX, card.minX), (r.maxX, card.maxX), (r.minY, card.minY), (r.maxY, card.maxY)] {
                XCTAssertEqual(x, y, accuracy: 0.6, label)
            }
        }
    }

    func sweep(_ browser: BrowserWindowController, label: String, onRight: Bool, collapsing: Bool, easel: Bool = false) {
        let root = browser.rootView
        var edges: [CGFloat] = []
        for fraction in stride(from: 0.0, through: 0.96, by: 0.12) {
            root.advanceTransition(toFraction: CGFloat(fraction))
            root.layoutSubtreeIfNeeded()
            assertFillsCard(browser, "\(label) @\(fraction)", easel: easel)
            let card = cardRect(browser)
            edges.append(onRight ? card.maxX : card.minX)
        }
        // The card's moving edge is monotone and moved.
        let outward = collapsing == !onRight
        for (a, b) in zip(edges, edges.dropFirst()) {
            if outward { XCTAssertLessThanOrEqual(b, a + 0.01, "\(label) monotone") } else { XCTAssertGreaterThanOrEqual(b, a - 0.01, "\(label) monotone") }
        }
        XCTAssertNotEqual(edges.first, edges.last, "\(label) moved")
    }
}

private extension WKWebView {
    /// Whether the view currently shows the page's own colour behind it.
    var backdropIsPageColour: Bool {
        guard let a = privateBackground?.usingColorSpace(.sRGB), let b = underPageBackgroundColor.usingColorSpace(.sRGB) else { return false }
        return abs(a.redComponent - b.redComponent) < 0.004 && abs(a.greenComponent - b.greenComponent) < 0.004
            && abs(a.blueComponent - b.blueComponent) < 0.004 && abs(a.alphaComponent - b.alphaComponent) < 0.004
    }
}
