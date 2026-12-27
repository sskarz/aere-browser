@testable import Aere_Browser
import AppKit
import CoreGraphics
import Foundation
import WebKit
import XCTest

/// Moved from SpaceSwipeStartRegionsE2ETests (Suite/SpaceSwipeStartRegionsE2ETests.swift); its tests are scenarios of SpaceSwipeE2ETests.
/// (original class comment)
/// (Round 3 follow-up, #690-#694) Where a two-finger Space swipe may start: the sidebar (docked, or the floating one
/// while revealed), the header, the window's outer edge round the page card on every side and, with the sidebar
/// collapsed, the edge strip on its side before it shows. Never over the page card (a web page, a Split View pane, an
/// Easel, a Note): there the gesture is WebKit's back / forward swipe and the page's own scrolling. Real phased scroll
/// events through `window.sendEvent`; `SWIPE-CLAIM-METRIC` lines carry the claim cost from the edge strip.
@MainActor
extension SpaceSwipeE2ETests {
    private enum CGPhase: Int64 { case none = 0, began = 1, changed = 2, ended = 4, cancelled = 8, mayBegin = 128 }



    // MARK: Helpers


    private func launch() -> NSWindow { relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"]) }

    @discardableResult
    private func send(_ window: NSWindow, at point: NSPoint, dx: Double = 0, dy: Double = 0, _ phase: CGPhase,
                      momentum: Int64 = 0) -> Bool {
        clockTime += 1.0 / 120
        guard let cg = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: Int32(dy.rounded()),
                               wheel2: Int32(dx.rounded()), wheel3: 0) else { XCTFail("event"); return false }
        let screen = window.convertPoint(toScreen: point)
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        cg.location = CGPoint(x: screen.x, y: primaryHeight - screen.y)
        cg.timestamp = clockBase + UInt64(clockTime * 1_000_000_000)
        cg.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
        cg.setIntegerValueField(.scrollWheelEventPointDeltaAxis1, value: Int64(dy.rounded()))
        cg.setIntegerValueField(.scrollWheelEventPointDeltaAxis2, value: Int64(dx.rounded()))
        cg.setIntegerValueField(.scrollWheelEventScrollPhase, value: phase.rawValue)
        cg.setIntegerValueField(.scrollWheelEventMomentumPhase, value: momentum)
        cg.setIntegerValueField(.mouseEventWindowUnderMousePointer, value: Int64(window.windowNumber))
        cg.setIntegerValueField(.mouseEventWindowUnderMousePointerThatCanHandleThisEvent, value: Int64(window.windowNumber))
        if let inverted = CGEventField(rawValue: 137) { cg.setIntegerValueField(inverted, value: 1) }
        guard let event = NSEvent(cgEvent: cg) else { XCTFail("NSEvent"); return false }
        window.sendEvent(event)
        return true
    }

    /// A whole gesture: `mayBegin`, `began` at `start`, `steps` `changed` events (at `via` when given: the fingers
    /// wander), `ended`, and with `momentum` the decaying tail. Fingers left (negative `step`) = the next Space.
    private func gesture(_ window: NSWindow, from start: NSPoint, via: NSPoint? = nil, step: Double = -6, steps: Int = 12,
                         momentum: Bool = false) {
        clockBase = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
        clockTime = 0
        send(window, at: start, .mayBegin)
        send(window, at: start, dx: step / 2, .began)
        for _ in 0..<steps { send(window, at: via ?? start, dx: step, .changed) }
        send(window, at: via ?? start, .ended)
        if momentum {
            send(window, at: via ?? start, dx: step, .none, momentum: 1)
            send(window, at: via ?? start, dx: step / 2, .none, momentum: 2)
            send(window, at: via ?? start, .none, momentum: 3)
        }
    }

    /// A root-view point as the window sees it.
    private func windowPoint(_ browser: BrowserWindowController, _ point: NSPoint) -> NSPoint {
        browser.rootView.convert(point, to: nil)
    }

    private func spaces(count: Int = 3, pinned: Int = 0, today: Int = 0) throws -> (BrowserWindowController, [Space]) {
        let browser = try browser
        let workspace = try workspace
        let names = ["Work", "Play", "Read", "Mail"]
        for i in 1..<count { _ = try workspace.createSpace(name: names[i - 1], theme: [.blue, .green, .paper, .blue][i - 1]) }
        for (index, space) in workspace.spaces.prefix(count).enumerated() {
            let first = workspace.openTab(url: URL(string: "https://example.com/\(space.name.lowercased())-\(index)"), in: space, load: false)
            workspace.setSelectedItem(first.id, in: space)
            for k in 0..<pinned {
                let item = workspace.openTab(url: URL(string: "https://example.com/p\(index)-\(k)"), in: space, load: false)
                workspace.pin(item.id)
            }
            for k in 0..<today { _ = workspace.openTab(url: URL(string: "https://example.com/t\(index)-\(k)"), in: space, load: false) }
        }
        browser.switchToSpace(workspace.spaces[0].id)
        browser.reloadSidebar()
        return (browser, Array(workspace.spaces.prefix(count)))
    }

    private func setLayout(_ browser: BrowserWindowController, collapsed: Bool, right: Bool) {
        let root = browser.rootView
        AereSettings.shared.setSidebarOnRight(right)
        root.setSidebarCollapsed(collapsed, animated: false)
        root.layoutSubtreeIfNeeded()
        browser.spaceSlide.finishNow()
    }

    private func goHome(_ browser: BrowserWindowController, _ all: [Space]) {
        browser.spaceSlide.finishNow()
        browser.switchToSpace(all[0].id)
        browser.spaceSlide.finishNow()
    }

    /// A gesture from `start` (root-view coordinates): did it switch to `all[1]`?
    private func swipeSwitches(_ window: NSWindow, _ browser: BrowserWindowController, _ all: [Space], from start: NSPoint,
                               momentum: Bool = false) -> Bool {
        goHome(browser, all)
        gesture(window, from: windowPoint(browser, start), momentum: momentum)
        browser.spaceSlide.advance(toFraction: 1)
        browser.spaceSlide.finishNow()
        return browser.currentSpaceID == all[1].id
    }

    /// Nothing a gesture could leave is left.
    private func assertIdle(_ browser: BrowserWindowController, _ what: String, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(browser.spaceSlide.mode, .idle, "\(what): slide idle", file: file, line: line)
        XCTAssertFalse(browser.spaceSwipe.isTracking, "\(what): not tracking", file: file, line: line)
        XCTAssertFalse(browser.spaceSlide.hasClock, "\(what): no display link", file: file, line: line)
        XCTAssertEqual(browser.rootView.container.spaceOutgoingOffset, 0, "\(what): page at rest", file: file, line: line)
        XCTAssertFalse(browser.rootView.container.hasSpacePush, "\(what): no push", file: file, line: line)
    }

    // MARK: 1. Every region of every layout

    private struct Layout {
        let name: String
        let collapsed: Bool
        let right: Bool
    }

    private var layouts: [Layout] { [Layout(name: "docked left", collapsed: false, right: false),
                           Layout(name: "docked right", collapsed: false, right: true),
                           Layout(name: "collapsed left", collapsed: true, right: false),
                           Layout(name: "collapsed right", collapsed: true, right: true)] }

    /// The outer edge on all four sides of the card, in every layout; with the sidebar collapsed the edge on its own
    /// side is the edge strip, and the floating sidebar has not shown (nothing moved the pointer).
    func scenarioASwipeStartsOnTheOuterEdgeOnAllFourSidesInEveryLayout() throws {
        let window = launch()
        let (browser, all) = try spaces()
        let root = browser.rootView
        for layout in layouts {
            setLayout(browser, collapsed: layout.collapsed, right: layout.right)
            let b = root.bounds
            XCTAssertEqual(root.isSidebarRevealed, false, layout.name)
            let sides: [(String, NSPoint, Bool)] = [
                ("left edge", NSPoint(x: 3, y: b.midY), !layout.right),
                ("right edge", NSPoint(x: b.width - 3, y: b.midY), layout.right),
                ("top edge", NSPoint(x: b.midX, y: 3), false),
                ("bottom edge", NSPoint(x: b.midX, y: b.height - 3), false)]
            for (name, point, isSidebarSide) in sides {
                let expected: SpaceSwipeRegionExpectation = layout.collapsed && isSidebarSide ? .edgeStrip : .outerEdge
                // A strip in the card's shadow corner counts as edge as well; a point inside the card never does.
                XCTAssertFalse(root.settledCardRect.contains(point), "\(layout.name) \(name) is outside the card")
                XCTAssertEqual(browser.swipeStartRegion(at: point)?.rawValue, expected.rawValue, "\(layout.name) \(name)")
                XCTAssertTrue(swipeSwitches(window, browser, all, from: point), "\(layout.name): a swipe from the \(name) switches")
                XCTAssertEqual(browser.spaceSwipe.lastOutcome, .next, "\(layout.name) \(name)")
                assertIdle(browser, "\(layout.name) \(name)")
                if layout.collapsed { XCTAssertFalse(root.isSidebarRevealed, "\(layout.name): the swipe did not reveal the sidebar") }
            }
        }
    }

    /// The sidebar column and the header while they are shown: docked, and revealed while collapsed (the pointer
    /// went to the edge first, as in the real app).
    func scenarioASwipeStartsInTheSidebarAndTheHeaderInEveryLayout() throws {
        let window = launch()
        let (browser, all) = try spaces()
        let root = browser.rootView
        for layout in layouts {
            setLayout(browser, collapsed: layout.collapsed, right: layout.right)
            if layout.collapsed {
                movePointer(to: NSPoint(x: layout.right ? root.bounds.width - 2 : 2, y: root.bounds.midY), in: browser)
                XCTAssertTrue(root.isSidebarRevealed, "\(layout.name): revealed by the pointer at the edge")
                // (#886) The reveal slides the real frame under these hooks; the fingers come once it has landed.
                root.finishFloatingSlide()
                XCTAssertEqual(root.sidebar.frame, root.floatingSidebarFrame, "\(layout.name): revealed in place")
            }
            let headerPoint = NSPoint(x: root.header.frame.midX, y: root.header.frame.midY)
            let sidebarPoint = NSPoint(x: root.sidebar.frame.midX, y: root.sidebar.frame.midY + 80)
            XCTAssertEqual(browser.swipeStartRegion(at: headerPoint), .header, layout.name)
            XCTAssertEqual(browser.swipeStartRegion(at: sidebarPoint), .sidebar, layout.name)
            XCTAssertTrue(swipeSwitches(window, browser, all, from: headerPoint), "\(layout.name): from the header")
            XCTAssertTrue(swipeSwitches(window, browser, all, from: sidebarPoint), "\(layout.name): from the sidebar")
            // The edge on the sidebar's side while it shows (the strip is under it: part of the reveal).
            let edge = NSPoint(x: layout.right ? root.bounds.width - 2 : 2, y: root.bounds.midY)
            XCTAssertTrue(swipeSwitches(window, browser, all, from: edge), "\(layout.name): from the edge with the sidebar shown")
            assertIdle(browser, layout.name)
            if layout.collapsed { root.setSidebarRevealed(false) }
        }
    }

    /// Momentum after the lift-off belongs to the swipe wherever it started (edge included).
    func scenarioAnEdgeSwipeSwallowsItsMomentumAndSwitchesOnce() throws {
        let window = launch()
        let (browser, all) = try spaces()
        setLayout(browser, collapsed: true, right: false)
        let before = browser.spaceSwipe.claimedEvents
        XCTAssertTrue(swipeSwitches(window, browser, all, from: NSPoint(x: 3, y: browser.rootView.bounds.midY), momentum: true))
        XCTAssertGreaterThan(browser.spaceSwipe.claimedEvents - before, 12, "began, changes, ended and the momentum were all used")
        XCTAssertEqual(browser.currentSpaceID, all[1].id, "one Space, not two")
        assertIdle(browser, "momentum")
    }

    // MARK: 2. The page card keeps its gestures

    private func registerFixtures() {
        fixtureServer.registerRoute("/swipe/wide") { _ in
            .html("""
            <!doctype html><html><head><meta charset="utf-8"><title>Wide</title></head>
            <body style="margin:0"><div style="width:6000px;height:1200px;background:linear-gradient(90deg,#fde,#def)"></div>
            <script>window.__wheel = []; window.addEventListener('wheel', e => { window.__wheel.push(e.deltaX) }, {passive: true});</script>
            </body></html>
            """)
        }
    }

    private func readPage(_ tab: BrowserTabHandle) async throws -> (scrollX: Double, wheels: Int, sum: Double) {
        let json = try await evaluateJavaScript(
            "JSON.stringify({sx: window.scrollX, n: window.__wheel.length, sum: window.__wheel.reduce((a, b) => a + b, 0)})",
            in: try webView(of: tab)) as? String
        let object = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(try XCTUnwrap(json).utf8)) as? [String: Double])
        return (object["sx"] ?? 0, Int(object["n"] ?? 0), object["sum"] ?? 0)
    }

    /// Resolves once the page has run two animation frames (it has been laid out and drawn since this was asked).
    /// (Review) A throttled page may never run a frame: after 2 s it answers 0 (false) instead of hanging the test.
    private func waitForTwoFrames(_ tab: BrowserTabHandle) async throws -> Bool {
        let result = try await webView(of: tab).callAsyncJavaScript(
            """
            return await Promise.race([
                new Promise(r => requestAnimationFrame(() => requestAnimationFrame(() => r(1)))),
                new Promise(r => setTimeout(() => r(0), 2000)),
            ]);
            """,
            arguments: [:], in: nil, contentWorld: .page)
        return (result as? NSNumber)?.intValue == 1
    }

    private func cardPoint(_ browser: BrowserWindowController, x: CGFloat = 0.5, y: CGFloat = 0.5) -> NSPoint {
        let card = browser.rootView.settledCardRect
        return NSPoint(x: card.minX + card.width * x, y: card.minY + card.height * y)
    }

    /// Over a web page, docked and collapsed: no swipe, and the page gets the events (a horizontal scroll moves it, a
    /// `wheel` listener sees the deltas, in both directions).
    func scenarioOverAWebPageTheGestureIsTheWebViewsNotTheSwipes() async throws {
        registerFixtures()
        let window = launch()
        let (browser, all) = try spaces()
        let tab = try await openTabAndWait(fixtureURL("/swipe/wide"))
        browser.selectTab(id: tab.id)
        for layout in [layouts[0], layouts[3]] {
            setLayout(browser, collapsed: layout.collapsed, right: layout.right)
            let point = cardPoint(browser)
            XCTAssertNil(browser.swipeStartRegion(at: point), "\(layout.name): the page card is not a start region")
            XCTAssertNil(browser.swipeStartRegion(at: cardPoint(browser, x: 0.02, y: 0.5)), "\(layout.name): not its left margin either")
            XCTAssertNil(browser.swipeStartRegion(at: cardPoint(browser, x: 0.98, y: 0.98)), "\(layout.name): nor its corner")
            let claimed = browser.spaceSwipe.claimedEvents
            let now = browser.currentSpaceID
            // The page must have drawn at this layout before WebKit can route wheel events to it: `openTabAndWait`
            // returns at the load's end, and the first frame (with the page's scrollable area and its wheel
            // listener region) can come later on a busy machine; a gesture sent before that reached nobody.
            let painted = try await waitForTwoFrames(tab)
            XCTAssertTrue(painted, "\(layout.name): the page drew a frame")
            let before = try await readPage(tab)
            gesture(window, from: windowPoint(browser, point), step: -30, steps: 8, momentum: true)
            XCTAssertEqual(browser.spaceSwipe.claimedEvents, claimed, "\(layout.name): the swipe used none of the events")
            XCTAssertEqual(browser.currentSpaceID, now, "\(layout.name): no Space switch")
            assertIdle(browser, "\(layout.name) page")
            let moved = await waitUntilAsync(timeout: 5) { ((try? await self.readPage(tab).wheels) ?? 0) > before.wheels }
            let after = try await readPage(tab)
            // Fingers left (natural scrolling): the page's content moves left, the page scrolls toward larger x.
            XCTAssertTrue(moved, "\(layout.name): the web view received the wheel events (JS saw \(after.wheels) more)")
            XCTAssertGreaterThan(after.sum, before.sum, "\(layout.name): deltaX toward the right")
            XCTAssertGreaterThan(after.scrollX, before.scrollX, "\(layout.name): the page scrolled sideways")
            // Fingers right: back toward the start (and, on a page with history, WebKit's back swipe gets the same events).
            let wheels = after.wheels
            gesture(window, from: windowPoint(browser, point), step: 30, steps: 8)
            let back = await waitUntilAsync(timeout: 5) { ((try? await self.readPage(tab).wheels) ?? 0) > wheels }
            XCTAssertTrue(back, "\(layout.name): the page saw the rightward gesture too")
            XCTAssertEqual(browser.currentSpaceID, now)
            XCTAssertEqual(browser.spaceSwipe.claimedEvents, claimed)
            _ = all
        }
    }

    /// Over a page with history the Space swipe takes none of the gesture. (Ink Nudge, 2026-12-13) That gesture used to
    /// go on to WebKit's own back swipe; in the card the back / forward swipe is Aere's now (HistorySwipeController):
    /// with nothing on the page scrolling left, a rightward swipe goes back, and WebKit's gesture is off in the card.
    func scenarioOverAPageWithHistoryTheSwipeDoesNotTakeTheBackGesture() async throws {
        registerFixtures()
        let window = launch()
        let (browser, _) = try spaces()
        HistorySwipeController.trackingEnabledOverride = true
        defer { HistorySwipeController.trackingEnabledOverride = nil }
        let first = try await openTabAndWait(fixtureURL("/swipe/wide"))
        browser.selectTab(id: first.id)
        let webView = try webView(of: first)
        XCTAssertFalse(webView.allowsBackForwardNavigationGestures, "WebKit's swipe is off in the card (Aere draws it)")
        _ = try await evaluateJavaScript("location.href = '/swipe/wide?second=1'; 0", in: webView)
        _ = await waitUntil(timeout: 8) { first.state.url?.query == "second=1" && !first.state.isLoading }
        XCTAssertTrue(first.state.canGoBack, "the page has a page behind it")
        _ = try await waitForTwoFrames(first)
        let claimed = browser.spaceSwipe.claimedEvents
        let point = cardPoint(browser)
        _ = window
        try await historySwipe(browser, at: windowPoint(browser, point), step: 40, steps: 10)
        XCTAssertEqual(browser.spaceSwipe.claimedEvents, claimed, "Aere's Space swipe used none of a rightward swipe over the page")
        XCTAssertEqual(browser.historySwipe.lastOutcome, .committed(.back), "the history swipe went back")
        let back = await waitUntil(timeout: 8) { first.state.url?.query == nil && !first.state.isLoading }
        XCTAssertTrue(back, "back on the first page")
        assertIdle(browser, "history")
    }

    /// Split View panes, an Easel's canvas and a Note's editor: no swipe; the Easel keeps its own panning.
    func scenarioSplitPanesEaselsAndNotesKeepTheirGestures() async throws {
        registerFixtures()
        let window = launch()
        let (browser, all) = try spaces()
        let workspace = browser.workspace
        let space = all[0]

        // A Split View: both panes.
        let a = workspace.openTab(url: fixtureURL("/swipe/wide"), in: space, load: true)
        let b = workspace.openTab(url: fixtureURL("/swipe/wide"), in: space, load: true)
        _ = try workspace.addToSplit(b.id, joining: a.id, in: space)
        workspace.setSelectedItem(a.id, in: space)
        browser.selectTab(id: a.id)
        window.layoutIfNeeded()
        XCTAssertTrue(browser.rootView.container.isShowingSplit)
        for x in [0.25, 0.75] as [CGFloat] {
            let point = cardPoint(browser, x: x)
            XCTAssertNil(browser.swipeStartRegion(at: point), "split pane at \(x)")
            let claimed = browser.spaceSwipe.claimedEvents
            gesture(window, from: windowPoint(browser, point), step: -20, steps: 8)
            XCTAssertEqual(browser.spaceSwipe.claimedEvents, claimed, "split pane at \(x): no events used")
            XCTAssertEqual(browser.currentSpaceID, space.id)
        }

        // An Easel: no swipe; the canvas pans.
        let easel = workspace.newEasel(in: space)
        workspace.setSelectedItem(easel.id, in: space)
        browser.selectTab(id: easel.id)
        window.layoutIfNeeded()
        let canvas = try XCTUnwrap(driver.findView(identifier: "aere.easelCanvas", in: window) as? EaselCanvasView)
        canvas.addText("far")
        canvas.moveElement(canvas.document.texts[0].id, to: CGPoint(x: 3_000, y: 900))
        window.layoutIfNeeded()
        let panBefore = canvas.scroll
        let easelPoint = cardPoint(browser)
        XCTAssertNil(browser.swipeStartRegion(at: easelPoint))
        var claimed = browser.spaceSwipe.claimedEvents
        gesture(window, from: windowPoint(browser, easelPoint), step: -20, steps: 8)
        XCTAssertEqual(browser.spaceSwipe.claimedEvents, claimed, "Sketchbook: no events used")
        XCTAssertEqual(browser.currentSpaceID, space.id)
        XCTAssertNotEqual(canvas.scroll, panBefore, "the Sketchbook panned with the gesture")

        // A Note.
        let noteID = try XCTUnwrap(browser.newNote())
        _ = noteID
        window.layoutIfNeeded()
        claimed = browser.spaceSwipe.claimedEvents
        XCTAssertNil(browser.swipeStartRegion(at: cardPoint(browser)))
        gesture(window, from: windowPoint(browser, cardPoint(browser)), step: -20, steps: 8)
        XCTAssertEqual(browser.spaceSwipe.claimedEvents, claimed, "Note: no events used")
        XCTAssertEqual(browser.currentSpaceID, space.id)
        assertIdle(browser, "split / easel / note")
    }

    /// A Peek (an overlay card laid over the page) and the other overlay cards: no swipe, as before.
    func scenarioNoSwipeUnderAPeekOrAnOverlayCard() async throws {
        let window = launch()
        let (browser, all) = try spaces()
        _ = try await openTabAndWait(fixtureURL("/peek-source"))
        browser.showPeek(fixtureURL("/peek-target"))
        window.layoutIfNeeded()
        let claimed = browser.spaceSwipe.claimedEvents
        for point in [cardPoint(browser), NSPoint(x: 3, y: browser.rootView.bounds.midY),
                      NSPoint(x: browser.rootView.sidebar.frame.midX, y: browser.rootView.sidebar.frame.midY)] {
            gesture(window, from: windowPoint(browser, point), step: -20, steps: 8)
            XCTAssertEqual(browser.currentSpaceID, all[0].id)
        }
        XCTAssertEqual(browser.spaceSwipe.claimedEvents, claimed, "Fold: no events used from the card, the edge or the sidebar")
        browser.dismissOverlay()
        browser.showProfileSwitcher()
        gesture(window, from: windowPoint(browser, NSPoint(x: 3, y: browser.rootView.bounds.midY)), step: -20, steps: 8)
        XCTAssertEqual(browser.spaceSwipe.claimedEvents, claimed, "an overlay card: no swipe from the edge")
        browser.dismissOverlay()
    }

    // MARK: 3. A gesture belongs to where it began

    /// Began over the page, fingers wander over the sidebar and the edge: never a swipe, no events used.
    /// Began over the sidebar or the edge, fingers wander over the page: still a swipe to its end.
    func scenarioAGestureKeepsTheOwnerItBeganWith() async throws {
        SwipeLog.isEnabled = true
        defer { SwipeLog.isEnabled = false }
        registerFixtures()
        let window = launch()
        let (browser, all) = try spaces()
        let root = browser.rootView
        for layout in [layouts[0], layouts[2]] {
            setLayout(browser, collapsed: layout.collapsed, right: layout.right)
            goHome(browser, all)
            let page = windowPoint(browser, cardPoint(browser))
            let sidebarSide = windowPoint(browser, NSPoint(x: 3, y: root.bounds.midY))
            let claimed = browser.spaceSwipe.claimedEvents
            gesture(window, from: page, via: sidebarSide, step: -10, steps: 20)
            browser.spaceSlide.finishNow()
            XCTAssertEqual(browser.currentSpaceID, all[0].id, "\(layout.name): began on the page, ended on the edge: no switch")
            XCTAssertEqual(browser.spaceSwipe.claimedEvents, claimed, "\(layout.name): none of its events were the swipe's")
            if !layout.collapsed {
                let sidebar = windowPoint(browser, NSPoint(x: root.sidebar.frame.midX, y: root.sidebar.frame.midY))
                gesture(window, from: page, via: sidebar, step: -10, steps: 20)
                XCTAssertEqual(browser.currentSpaceID, all[0].id, "docked: began on the page, ended over the sidebar: no switch")
                XCTAssertEqual(browser.spaceSwipe.claimedEvents, claimed)
            }
            // The other way round.
            goHome(browser, all)
            gesture(window, from: sidebarSide, via: page, step: -10, steps: 14)
            browser.spaceSlide.advance(toFraction: 1)
            browser.spaceSlide.finishNow()
            XCTAssertEqual(browser.currentSpaceID, all[1].id, "\(layout.name): began on the edge, wandered over the page: still the swipe's")
            assertIdle(browser, layout.name)
        }
    }

    // MARK: 4. The floating sidebar

    /// A swipe from the revealed floating sidebar keeps it up while it lasts, whatever the pointer does; it goes
    /// 0.35 s after the swipe has settled. A swipe from the edge strip is not a reveal, and a pointer move into the
    /// strip mid-swipe does not reveal (it would land the swipe).
    func scenarioTheFloatingSidebarNeitherFightsNorOutlastsASwipe() async throws {
        let window = launch()
        let (browser, all) = try spaces()
        let root = browser.rootView
        setLayout(browser, collapsed: true, right: false)

        // From the edge strip, sidebar not shown: mid-swipe the pointer reaches the strip; nothing is revealed.
        goHome(browser, all)
        let edge = windowPoint(browser, NSPoint(x: 3, y: root.bounds.midY))
        clockBase = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
        clockTime = 0
        send(window, at: edge, dx: -3, .began)
        for _ in 0..<6 { send(window, at: edge, dx: -6, .changed) }
        XCTAssertTrue(browser.spaceSwipe.isTracking)
        movePointer(to: NSPoint(x: 2, y: root.bounds.midY), in: browser)
        XCTAssertFalse(root.isSidebarRevealed, "no reveal under a swipe")
        XCTAssertTrue(browser.spaceSwipe.isTracking, "the swipe was not landed by a reveal")
        send(window, at: edge, .ended)
        browser.spaceSlide.advance(toFraction: 1)
        XCTAssertEqual(browser.currentSpaceID, all[1].id)
        XCTAssertFalse(root.isSidebarRevealed, "after: still hidden (nothing revealed it)")
        assertIdle(browser, "edge")

        // From the revealed sidebar: the pointer leaves mid-swipe, the hide is due, yet the sidebar stays until the end.
        goHome(browser, all)
        movePointer(to: NSPoint(x: 2, y: root.bounds.midY), in: browser)
        XCTAssertTrue(root.isSidebarRevealed)
        try await landReveal(root)
        let inside = windowPoint(browser, NSPoint(x: root.sidebar.frame.midX, y: root.sidebar.frame.midY + 60))
        clockBase = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
        clockTime = 0
        send(window, at: inside, dx: -3, .began)
        for _ in 0..<6 { send(window, at: inside, dx: -6, .changed) }
        XCTAssertTrue(browser.spaceSwipe.isTracking)
        movePointer(to: NSPoint(x: root.bounds.width - 40, y: root.bounds.midY), in: browser)
        XCTAssertTrue(root.floating.isHidePending, "the pointer left: a hide is scheduled")
        try await Task.sleep(nanoseconds: 900_000_000)
        XCTAssertTrue(root.isSidebarRevealed, "held while the swipe is down")
        XCTAssertTrue(browser.spaceSwipe.isTracking)
        send(window, at: inside, .ended)
        browser.spaceSlide.advance(toFraction: 1)
        XCTAssertEqual(browser.currentSpaceID, all[1].id)
        let gone = await waitUntil(timeout: 4) { !root.isSidebarRevealed }
        XCTAssertTrue(gone, "the floating sidebar slides out after the swipe")
        assertIdle(browser, "revealed")
    }

    // MARK: 5. Claim cost from the edge

    /// A swipe from the edge strip with the sidebar collapsed (hidden), and from the revealed floating sidebar, uses
    /// the stock built ahead (60 rows per Space): the claim is a lookup, not a rebuild.
    func scenarioAnEdgeSwipeUsesThePreparedStockWhetherTheSidebarIsHiddenOrRevealed() async throws {
        SpaceWarming.preparesPreviewsUnderTests = true
        let window = launch()
        let (browser, all) = try spaces(pinned: 30, today: 30)
        let root = browser.rootView
        let slide = browser.spaceSlide

        func claim(from point: NSPoint) -> (ms: Double, usedStock: Bool, built: Int) {
            goHome(browser, all)
            slide.prepareNeighbours()
            let builtBefore = slide.previewsBuilt
            clockBase = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
            clockTime = 0
            let start = DispatchTime.now().uptimeNanoseconds
            send(window, at: point, dx: -4, .began)
            var ms = -1.0
            for _ in 0..<6 {
                let wasTracking = browser.spaceSwipe.isTracking
                let t0 = DispatchTime.now().uptimeNanoseconds
                send(window, at: point, dx: -4, .changed)
                if !wasTracking, browser.spaceSwipe.isTracking { ms = Double(DispatchTime.now().uptimeNanoseconds - t0) / 1_000_000 }
            }
            _ = start
            let used = slide.lastBuild.usedPrepared
            let built = slide.previewsBuilt - builtBefore
            send(window, at: point, .cancelled)
            slide.advance(toFraction: 1)
            slide.finishNow()
            return (ms, used, built)
        }

        setLayout(browser, collapsed: true, right: false)
        let edge = windowPoint(browser, NSPoint(x: 3, y: root.bounds.midY))
        // Stock built while the sidebar is hidden; claimed from the strip.
        var hidden = claim(from: edge)
        if !hidden.usedStock { hidden = claim(from: edge) }
        XCTAssertTrue(hidden.usedStock, "edge strip, sidebar hidden: the stock was used")
        XCTAssertEqual(hidden.built, 0, "nothing built at the claim")
        print("SWIPE-CLAIM-METRIC edge-strip hidden claim=\(String(format: "%.2f", hidden.ms)) ms stock=\(hidden.usedStock) built=\(hidden.built)")

        // Stock built hidden, then the sidebar is revealed (the pointer at the edge), then claimed from the sidebar.
        goHome(browser, all)
        slide.prepareNeighbours()
        movePointer(to: NSPoint(x: 2, y: root.bounds.midY), in: browser)
        XCTAssertTrue(root.isSidebarRevealed)
        try await landReveal(root)
        let inside = windowPoint(browser, NSPoint(x: root.sidebar.frame.midX, y: root.sidebar.frame.midY))
        let builtBefore = slide.previewsBuilt
        let t0 = DispatchTime.now().uptimeNanoseconds
        clockBase = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
        clockTime = 0
        send(window, at: inside, dx: -4, .began)
        var revealedMs = -1.0
        for _ in 0..<6 {
            let wasTracking = browser.spaceSwipe.isTracking
            let t = DispatchTime.now().uptimeNanoseconds
            send(window, at: inside, dx: -4, .changed)
            if !wasTracking, browser.spaceSwipe.isTracking { revealedMs = Double(DispatchTime.now().uptimeNanoseconds - t) / 1_000_000 }
        }
        _ = t0
        print("SWIPE-CLAIM-METRIC edge-revealed claim=\(String(format: "%.2f", revealedMs)) ms stock=\(slide.lastBuild.usedPrepared) built=\(slide.previewsBuilt - builtBefore)")
        XCTAssertTrue(slide.lastBuild.usedPrepared, "revealed right after: the stock built while hidden is used")
        XCTAssertEqual(slide.previewsBuilt, builtBefore, "nothing rebuilt")
        send(window, at: inside, .cancelled)
        slide.advance(toFraction: 1)
        slide.finishNow()
        assertIdle(browser, "claim cost")
    }

    /// The realigned overlay of a stock equals the one a fresh build makes at the same moment.
    func scenarioAStockBuiltForTheHiddenSidebarIsRealignedToTheRevealedOne() throws {
        SpaceWarming.preparesPreviewsUnderTests = true
        _ = launch()
        let (browser, all) = try spaces(pinned: 4, today: 4)
        let root = browser.rootView
        let slide = browser.spaceSlide
        setLayout(browser, collapsed: true, right: false)
        slide.prepareNeighbours()
        let stock = try XCTUnwrap(slide.prepared[1])
        let hiddenCanvas = stock.sidebarOverlay.canvas
        movePointer(to: NSPoint(x: 2, y: root.bounds.midY), in: browser)
        XCTAssertTrue(root.isSidebarRevealed)
        // (#886) Under `.slideSidebar` the reveal slides the real frame (0.4 s); a swipe's start lands it before it
        // realigns the stock (`finishTransition()` in the claim), which is the moment this compares.
        root.finishTransition()
        XCTAssertFalse(root.isFloatingSlideActive, "the swipe's landing ends the reveal slide")
        XCTAssertEqual(root.sidebar.frame, root.floatingSidebarFrame, "revealed in place")
        let target = try XCTUnwrap(browser.swipeTarget(1))
        let inputs = try XCTUnwrap(slide.previewInputs(for: target))
        XCTAssertEqual(stock.key, inputs.key, "the key holds no position: the stock is still the one a fresh build would give")
        let fresh = slide.makePreview(for: target, inputs: inputs)
        XCTAssertNotEqual(hiddenCanvas, fresh.sidebarOverlay.canvas, "the two positions differ")
        stock.sidebarOverlay.realign(canvas: root.sidebar.convert(root.bounds, from: root), phase: root.sidebar.frame.origin)
        XCTAssertEqual(stock.sidebarOverlay.canvas, fresh.sidebarOverlay.canvas)
        XCTAssertEqual(stock.sidebarOverlay.phase, fresh.sidebarOverlay.phase)
        fresh.discard()
        _ = all
    }
}

@MainActor
extension SpaceSwipeE2ETests {
    /// (#886) Since the floating slide moves real frames, a reveal under `.slideSidebar` (0.4 s) is still on its way when
    /// `movePointer` returns: the fingers come once it has landed, as a person's would.
    fileprivate func landReveal(_ root: BrowserRootView) async throws {
        let landed = await waitUntil(timeout: 3) { !root.isFloatingSlideActive }
        XCTAssertTrue(landed, "the reveal lands")
        XCTAssertEqual(root.sidebar.frame, root.floatingSidebarFrame, "revealed in place")
    }

    /// (#886) A swipe that starts while the floating sidebar is still sliding in lands the slide first (as it lands a
    /// collapse, #480): the claim realigns the prepared preview to `sidebar.frame`, and a slide still moving afterwards
    /// would leave the preview where the sidebar was and keep moving the sidebar under the fingers. Fails before the fix:
    /// `finishTransition()` landed only the collapse transition.
    func testASwipeStartedMidRevealLandsTheFloatingSlide() async throws {
        try await scenario("FixRound.swipeStartedMidRevealLandsTheFloatingSlide (#886)", .slideSidebar, startsSession: true) {
            try scenarioASwipeStartedMidRevealLandsTheFloatingSlide()
        }
    }

    func scenarioASwipeStartedMidRevealLandsTheFloatingSlide() throws {
        SpaceWarming.preparesPreviewsUnderTests = true
        let window = launch()
        let (browser, all) = try spaces(pinned: 2, today: 2)
        let root = browser.rootView
        setLayout(browser, collapsed: true, right: false)
        browser.spaceSlide.prepareNeighbours()

        // The pointer reveals: the real frame starts sliding (0.4 s override, real display link).
        movePointer(to: NSPoint(x: 2, y: root.bounds.midY), in: browser)
        XCTAssertTrue(root.isSidebarRevealed)
        XCTAssertTrue(root.isFloatingSlideActive, "the reveal is sliding")
        XCTAssertNotEqual(root.sidebar.frame, root.floatingSidebarFrame, "not in place yet")

        // Fingers down on the outer edge while it slides: the claim lands the slide first.
        let edge = root.convert(NSPoint(x: 3, y: root.bounds.midY), to: nil)
        clockBase = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
        clockTime = 0
        send(window, at: edge, .mayBegin)
        send(window, at: edge, dx: -3, .began)
        for _ in 0..<6 { send(window, at: edge, dx: -6, .changed) }
        XCTAssertTrue(browser.spaceSwipe.isTracking, "the swipe was claimed")
        XCTAssertFalse(root.isFloatingSlideActive, "the swipe's start landed the reveal slide")
        XCTAssertFalse(root.hasFloatingSlideClock, "no slide display link left under the fingers")
        XCTAssertTrue(root.isSidebarRevealed)
        XCTAssertEqual(root.sidebar.frame, root.floatingSidebarFrame, "the sidebar is in place at the claim")
        XCTAssertFalse(root.sidebar.isHidden)
        send(window, at: edge, .cancelled)
        browser.spaceSlide.advance(toFraction: 1)
        browser.spaceSlide.finishNow()
        assertIdle(browser, "mid-reveal claim")
        _ = all
    }
}

/// What `swipeStartRegion(at:)` reports, spelled for the assertions (the raw values of `SwipeStartRegion`).
private enum SpaceSwipeRegionExpectation: String {
    case sidebar, header, edgeStrip, outerEdge
}

