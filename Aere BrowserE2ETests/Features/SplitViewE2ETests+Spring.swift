@testable import Aere_Browser
import AppKit
import QuartzCore
import WebKit
import XCTest

/// (Ink spring, docs/features/split-spring.md) Split View changes on their way: the frames are final at once, the layers
/// glide, pages keep their web views, and whatever interrupts a change leaves nothing behind.
extension SplitViewE2ETests {
    private typealias Run = SplitSpringRun

    private func withHeldSpring(_ body: () async throws -> Void) async throws {
        AereMotion.durationOverride = 0.4
        AereMotion.holdsClock = true
        defer {
            AereMotion.finishAll()
            AereMotion.durationOverride = nil
            AereMotion.holdsClock = false
        }
        try await body()
    }

    private func values(_ view: NSView, _ key: String) throws -> [NSValue] {
        try XCTUnwrap((view.layer?.animation(forKey: key) as? CAKeyframeAnimation)?.values as? [NSValue], "\(view) \(key)")
    }

    private func ghosts(in browser: BrowserWindowController) -> [SplitGhostView] {
        func all(_ view: NSView) -> [SplitGhostView] { view.subviews.flatMap { ($0 as? SplitGhostView).map { [$0] } ?? all($0) } }
        return all(browser.rootView.container)
    }

    /// At rest: nothing animated, held, bent or left over, and each page fills its pane.
    private func assertAtRest(_ split: SplitContainerView, _ browser: BrowserWindowController, _ what: String,
                              file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertNil(split.springRun, what, file: file, line: line)
        XCTAssertNil(browser.rootView.container.splitCollapse, what, file: file, line: line)
        XCTAssertTrue(ghosts(in: browser).isEmpty, what, file: file, line: line)
        for view in split.panes as [NSView] + split.dividers {
            for key in [Run.positionKey, Run.boundsKey, Run.stretchKey, Run.underKey] {
                XCTAssertNil(view.layer?.animation(forKey: key), "\(what) \(key)", file: file, line: line)
            }
            XCTAssertEqual(view.layer?.zPosition, 0, what, file: file, line: line)
        }
        for divider in split.dividers { XCTAssertNil(divider.inkLayer, what, file: file, line: line) }
        for pane in split.panes {
            XCTAssertNil(pane.heldSize, what, file: file, line: line)
            XCTAssertEqual(pane.content.frame.width, pane.bounds.width, accuracy: 0.5, what, file: file, line: line)
            XCTAssertEqual(pane.content.hostedWebView?.frame.size ?? .zero, pane.content.bounds.size, what, file: file, line: line)
        }
    }

    func splitSpring_openLayoutSwapAndCloseGlide() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser, workspace = try workspace
        let a = try await openTabAndWait(fixtureURL("/split/pane-a"))
        let b = try await openTabAndWait(fixtureURL("/split/pane-b"))
        browser.selectTab(id: a.id)
        let webA = try webView(of: a), tokenA = try await loadToken(of: a)
        let card = webA.frame.size
        try await withHeldSpring {
            // Open: the frames are final, A's page keeps its size behind its moving edge, B comes in from the right.
            XCTAssertTrue(browser.addToSplit(b.id))
            let split = try splitView(in: window)
            XCTAssertNotNil(split.springRun)
            let paneA = split.panes[0], paneB = split.panes[1]
            XCTAssertLessThan(paneA.frame.width, card.width * 0.6)
            XCTAssertEqual(webA.frame.size, card, "laid out as it was until its edge is at its mark")
            let widths = try values(paneA, Run.boundsKey).map(\.rectValue.width)
            XCTAssertEqual(widths.first ?? 0, card.width, accuracy: 1)
            XCTAssertEqual(widths.last ?? 0, paneA.frame.width, accuracy: 0.5)
            XCTAssertLessThan(widths.min() ?? 0, paneA.frame.width - 10, "it goes past its mark")
            let xs = try values(paneB, Run.positionKey).map(\.pointValue.x)
            XCTAssertGreaterThanOrEqual(xs.first ?? 0, card.width)
            XCTAssertEqual(xs.last ?? 0, paneB.frame.minX, accuracy: 0.5)
            XCTAssertNotNil(paneA.header.layer?.animation(forKey: Run.headerKey))
            XCTAssertNotNil(split.dividers[0].inkLayer, "the line draws itself")
            XCTAssertNil(split.dividers[0].layer?.animation(forKey: Run.underKey), "no page crosses the line")
            // The same split again (any refresh) leaves it alone.
            let run = split.springRun
            browser.refreshSelection()
            XCTAssertTrue(split.springRun === run)
            AereMotion.advanceAll(toFraction: 1)
            assertAtRest(split, browser, "opened")

            // Another layout, and a swap in the middle of it: the panes go on from where they are.
            browser.setSplitLayout(.vertical)
            // (y runs down in the split's layers, as in its views.)
            XCTAssertEqual(paneB.layer?.frame.minY ?? -1, paneB.frame.minY, accuracy: 0.5)
            XCTAssertNotNil(split.springRun)
            let first = split.springRun
            browser.swapFocusedPane()
            XCTAssertFalse(split.springRun === first)
            XCTAssertEqual(first?.isFinished, true)
            XCTAssertTrue(webA.isDescendant(of: split.panes[1]))
            XCTAssertNotNil(split.dividers[0].layer?.animation(forKey: Run.underKey), "the pages cross over the line")
            AereMotion.advanceAll(toFraction: 1)
            assertAtRest(split, browser, "stacked and swapped")
            browser.swapFocusedPane()
            let under = try XCTUnwrap(split.dividers[0].layer?.animation(forKey: Run.underKey) as? CAKeyframeAnimation, "a swap alone too")
            XCTAssertGreaterThan(under.keyTimes?[1].doubleValue ?? 0, 0.05)
            XCTAssertLessThan(under.keyTimes?[1].doubleValue ?? 1, 0.6, "over them again before it is at rest")
            AereMotion.advanceAll(toFraction: 1)
            assertAtRest(split, browser, "swapped back")
            browser.setSplitLayout(.horizontal)

            // Close in the middle of that: A grows from its pane, the split is gone at once, its ghost leaves.
            browser.closePane(try XCTUnwrap(split.panes.firstIndex { $0.tab === b }))
            XCTAssertNil(workspace.splitGroup(containing: a.id))
            XCTAssertTrue(split.isHidden)
            XCTAssertTrue(webA.superview === browser.rootView.container.primaryPane)
            XCTAssertEqual(webA.frame.size, card)
            XCTAssertNotNil(browser.rootView.container.splitCollapse)
            XCTAssertEqual(ghosts(in: browser).count, 1)
            AereMotion.advanceAll(toFraction: 1)
            assertAtRest(split, browser, "closed")
        }
        let token = try await loadToken(of: a)
        XCTAssertEqual(token, tokenA, "nothing reloaded")
        XCTAssertEqual(AereMotion.activeCount, 0)
    }

    func splitSpring_interruptionsLeaveNothingBehind() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser, workspace = try workspace
        let a = try await openTabAndWait(fixtureURL("/split/pane-a"))
        let b = try await openTabAndWait(fixtureURL("/split/pane-b"))
        let c = try await openTabAndWait(fixtureURL("/split/pane-c"))
        browser.selectTab(id: a.id)
        try await withHeldSpring {
            // Unsplit: B's live page rides out on the ghost; B selected at once takes it back.
            XCTAssertTrue(browser.addToSplit(b.id))
            let split = try splitView(in: window)
            browser.selectTab(id: a.id)
            browser.unsplitCurrent()
            let webB = try webView(of: b)
            XCTAssertTrue(webB.superview is SplitGhostView)
            browser.selectTab(id: b.id)
            AereMotion.finishAll()
            XCTAssertTrue(webB.superview === browser.rootView.container.primaryPane)
            assertAtRest(split, browser, "B taken back")

            // The window changes size in the middle: everything is where it belongs.
            XCTAssertTrue(browser.addToSplit(a.id))
            window.setFrame(window.frame.insetBy(dx: 40, dy: 30), display: true)
            window.layoutIfNeeded()
            assertAtRest(split, browser, "resized")

            // A third pane, then a tab outside the split.
            XCTAssertTrue(browser.addToSplit(c.id))
            XCTAssertEqual(split.panes.count, 3)
            browser.selectTab(id: a.id)
            workspace.removeFromSplit(c.id)
            browser.selectTab(id: a.id)
            AereMotion.finishAll()
            XCTAssertEqual(split.panes.count, 2, "A and B are on screen, C is not")
            browser.selectTab(id: c.id)
            XCTAssertNil(browser.rootView.container.splitCollapse, "a tab from elsewhere: no glide")
            AereMotion.finishAll()
            assertAtRest(split, browser, "another tab")

            // A grid of four, then a Space slide and the sidebar in the middle of a change.
            let d = try await openTabAndWait(fixtureURL("/split/pane-d"))
            browser.selectTab(id: a.id)
            XCTAssertTrue(browser.addToSplit(c.id))
            browser.setSplitLayout(.grid)
            XCTAssertTrue(browser.addToSplit(d.id))
            XCTAssertEqual(split.panes.count, 4)
            XCTAssertNotNil(split.springRun)
            browser.rootView.container.beginTransition()
            assertAtRest(split, browser, "the sidebar moves")
            browser.rootView.container.endTransition()
            browser.setSplitLayout(.horizontal)
            browser.rootView.container.beginSpacePush(tab: nil, direction: 1)
            assertAtRest(split, browser, "a Space slides in")
            browser.rootView.container.endSpacePreview()
            AereMotion.finishAll()  // the sidebar's own card
            XCTAssertEqual(AereMotion.activeCount, 0)
        }
    }

    /// On the real clock: the pages take their new sizes when the edges first reach their marks, and all is over in a second.
    func splitSpring_landsByItself() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        let a = try await openTabAndWait(fixtureURL("/split/pane-a"))
        let b = try await openTabAndWait(fixtureURL("/split/pane-b"))
        browser.selectTab(id: a.id)
        AereMotion.durationOverride = 0.4
        defer { AereMotion.finishAll(); AereMotion.durationOverride = nil }
        XCTAssertTrue(browser.addToSplit(b.id))
        let split = try splitView(in: window), webA = try webView(of: a)
        let run = try XCTUnwrap(split.springRun)
        XCTAssertEqual(run.crossing, 0.164, accuracy: 0.03)
        XCTAssertGreaterThan(webA.frame.width, split.panes[0].frame.width + 50)
        let landed = await waitUntil { split.springRun == nil }
        XCTAssertTrue(landed)
        assertAtRest(split, browser, "by itself")
        browser.unsplitCurrent()
        let closed = await waitUntil { browser.rootView.container.splitCollapse == nil }
        XCTAssertTrue(closed)
        assertAtRest(split, browser, "closed by itself")
    }

    func splitSpring_dividerGivesPastItsLimitAndSpringsBack() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser, workspace = try workspace
        let a = try await openTabAndWait(fixtureURL("/split/pane-a"))
        let b = try await openTabAndWait(fixtureURL("/split/pane-b"))
        browser.selectTab(id: a.id)
        XCTAssertTrue(browser.addToSplit(b.id))
        let split = try splitView(in: window), divider = split.dividers[0]
        try await withHeldSpring {
            let start = split.panes[0].frame.width
            divider.onDrag?(-50)
            XCTAssertEqual(split.panes[0].frame.width, start - 50, accuracy: 1, "1:1 within its limits")
            XCTAssertEqual(split.rubber, 0)
            divider.onDrag?(-(start - 50 - SplitContainerView.minPaneWidth) - 100)
            XCTAssertEqual(split.panes[0].frame.width, SplitContainerView.minPaneWidth, accuracy: 1)
            XCTAssertLessThan(split.rubber, -10)
            XCTAssertGreaterThan(split.rubber, -AereMotion.Timing.SplitSpring.rubberMaximum)
            let held = try values(divider, Run.positionKey).map(\.pointValue.x)
            XCTAssertEqual(held.first ?? 0, divider.frame.minX + split.rubber, accuracy: 0.5)
            // The pointer comes back to the limit, and past it: the divider is under it again.
            divider.onDrag?(100)
            XCTAssertEqual(split.rubber, 0, accuracy: 0.5)
            divider.onDrag?(60)
            XCTAssertEqual(split.panes[0].frame.width, SplitContainerView.minPaneWidth + 60, accuracy: 2)
            // Let go past the limit: what is saved is the limit, and it springs back to it.
            divider.onDrag?(-300)
            divider.onDragEnded?()
            XCTAssertNotNil(split.springRun)
            XCTAssertEqual(split.rubber, 0)
            XCTAssertEqual(split.panes[0].frame.width, SplitContainerView.minPaneWidth, accuracy: 1)
            let saved = try XCTUnwrap(workspace.splitGroup(containing: a.id)?.fractions)
            XCTAssertEqual(saved, split.fractions)
            AereMotion.advanceAll(toFraction: 1)
            assertAtRest(split, browser, "let go")
        }
    }

    func splitSpring_reduceMotionOnlyFades() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light", "--reduce-motion"])
        let browser = try browser
        let a = try await openTabAndWait(fixtureURL("/split/pane-a"))
        let b = try await openTabAndWait(fixtureURL("/split/pane-b"))
        browser.selectTab(id: a.id)
        try await withHeldSpring {
            XCTAssertTrue(browser.addToSplit(b.id))
            let split = try splitView(in: window)
            assertAtRest(split, browser, "Reduce Motion")
            XCTAssertNotNil(split.panes[1].layer?.animation(forKey: Run.fadeKey))
            split.dividers[0].onDrag?(-5000)
            XCTAssertEqual(split.rubber, 0)
            split.dividers[0].onDragEnded?()
            browser.unsplitCurrent()
            assertAtRest(split, browser, "Reduce Motion, unsplit")
        }
    }
}
