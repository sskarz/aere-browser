@testable import Aere_Browser
import AppKit
import CoreGraphics
import Foundation
import QuartzCore
import WebKit
import XCTest

/// Real phased scroll events (a `CGEvent` with the trackpad's fields, through `window.sendEvent`) over real fixture
/// pages: back and forward commit, a short swipe cancels and a flick commits, the page keeps every gesture it can
/// scroll itself (an `overflow-x` carousel, a wide page, a cross-origin frame, a page that doesn't answer in time),
/// Split View panes, the Space swipe over the sidebar, and the gates (setting off, no history, find bar).
@MainActor
extension HistorySwipeE2ETests {
    enum CGPhase: Int64 { case none = 0, began = 1, changed = 2, ended = 4, cancelled = 8, mayBegin = 128 }

    // MARK: Fixtures

    func registerHistoryFixtures() {
        let counter = "<script>window.__wheels = 0; addEventListener('wheel', () => { window.__wheels++ }, {passive: true});</script>"
        for (name, colour) in [("a", "#e8f0ff"), ("b", "#fff0d8"), ("c", "#e0f7e8")] {
            fixtureServer.registerRoute("/hs/\(name)") { _ in
                .html("""
                <!doctype html><html><head><meta charset="utf-8"><title>HS \(name)</title><style>html,body{margin:0;height:100%;background:\(colour);font:40px -apple-system}</style></head>
                <body><h1 style="margin:80px">Page \(name.uppercased())</h1>\(counter)</body></html>
                """)
            }
        }
        // A carousel across the middle of the page that scrolls sideways (the page itself does not).
        fixtureServer.registerRoute("/hs/carousel") { _ in
            .html("""
            <!doctype html><html><head><meta charset="utf-8"><title>HS carousel</title><style>
            html,body{margin:0;height:100%;background:#f7f5ef}
            #rail{position:absolute;left:5%;right:5%;top:30%;height:40%;overflow-x:auto;white-space:nowrap}
            #rail div{display:inline-block;width:300px;height:100%;margin-right:10px;background:#c9d6ff}
            </style></head><body><div id="rail">\((0..<12).map { "<div>\($0)</div>" }.joined())</div>\(counter)</body></html>
            """)
        }
        // A page wider than the window (the main frame scrolls sideways).
        fixtureServer.registerRoute("/hs/wide") { _ in
            .html("""
            <!doctype html><html><head><meta charset="utf-8"><title>HS wide</title></head>
            <body style="margin:0"><div style="width:6000px;height:1200px;background:linear-gradient(90deg,#fde,#def)"></div>\(counter)</body></html>
            """)
        }
        // A map-like canvas that pans itself on the wheel (`preventDefault()`), the page pinned at both edges.
        fixtureServer.registerRoute("/hs/map") { _ in
            .html("""
            <!doctype html><html><head><meta charset="utf-8"><title>HS map</title><style>html,body{margin:0;height:100%;overflow:hidden}</style></head>
            <body><canvas id="c" width="800" height="600" style="position:fixed;left:0;top:0;width:100%;height:100%"></canvas><script>
            window.__panX = 0; window.__wheels = 0;
            const c = document.getElementById('c'), g = c.getContext('2d');
            const draw = () => { g.fillStyle = '#dfe9d8'; g.fillRect(0, 0, 800, 600); g.fillStyle = '#4a7';
              for (let i = 0; i < 20; i++) { g.fillRect(((i * 60 + window.__panX) % 1200 + 1200) % 1200 - 200, 200, 40, 200); } };
            draw();
            c.addEventListener('wheel', (e) => { e.preventDefault(); window.__wheels++; window.__panX -= e.deltaX; draw(); }, { passive: false });
            </script></body></html>
            """)
        }
        // A page with a wheel listener that can cancel but doesn't (analytics, a smooth-scroll library).
        fixtureServer.registerRoute("/hs/listener") { _ in
            .html("""
            <!doctype html><html><head><meta charset="utf-8"><title>HS listener</title></head><body style="margin:0;height:100%;background:#eef">
            <script>window.__wheels = 0; addEventListener('wheel', () => { window.__wheels++; }, { passive: false });</script></body></html>
            """)
        }
        // A cross-origin frame filling the middle (the script can't look into it).
        let inner = fixtureURL("/hs/inner", secondary: true)
        fixtureServer.registerRoute("/hs/inner") { _ in
            .html("<!doctype html><html><head><title>inner</title></head><body style='margin:0;background:#ffe3e3'>frame</body></html>")
        }
        fixtureServer.registerRoute("/hs/frame") { _ in
            .html("""
            <!doctype html><html><head><meta charset="utf-8"><title>HS frame</title></head><body style="margin:0;height:100%">
            <iframe src="\(inner.absoluteString)" style="position:absolute;left:10%;top:10%;width:80%;height:80%;border:0"></iframe>\(counter)</body></html>
            """)
        }
    }

    // MARK: Events

    /// One trackpad scroll event at `point` (window coordinates). `fingers` is the fingers' horizontal travel
    /// (positive = right); with natural scrolling off the event's delta runs against them, as macOS sends it.
    @discardableResult
    func send(_ window: NSWindow, at point: NSPoint, fingers: Double = 0, dy: Double = 0, _ phase: CGPhase,
              momentum: Int64 = 0, dt: Double = 1.0 / 120, natural: Bool = true) -> Bool {
        clockTime += dt
        let dx = natural ? fingers : -fingers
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
        if let inverted = CGEventField(rawValue: 137) { cg.setIntegerValueField(inverted, value: natural ? 1 : 0) }
        guard let event = NSEvent(cgEvent: cg) else { XCTFail("NSEvent"); return false }
        window.sendEvent(event)
        return true
    }

    /// Fingers down (`mayBegin`) and `began`; waits (real time) for the page's answer, as a real trackpad's ~8 ms
    /// between events would let it in.
    func touchDown(_ browser: BrowserWindowController, at point: NSPoint, natural: Bool = true) async throws {
        let window = try XCTUnwrap(browser.window)
        clockBase = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
        clockTime = 0
        send(window, at: point, .mayBegin, natural: natural)
        _ = await waitUntil(timeout: 2) { browser.historySwipe.hasPageAnswer }
        send(window, at: point, .began, natural: natural)
    }

    /// A whole swipe: touch down, `steps` moves of `step` (fingers, points) `dt` apart, and (unless `end` is false) the
    /// lift, with `momentum` the decaying tail.
    func swipe(_ browser: BrowserWindowController, at point: NSPoint, step: Double, steps: Int, dt: Double = 1.0 / 120,
               end: Bool = true, momentum: Bool = false, natural: Bool = true) async throws {
        let window = try XCTUnwrap(browser.window)
        try await touchDown(browser, at: point, natural: natural)
        for index in 0..<steps {
            let reports = browser.historySwipe.wheelReports
            send(window, at: point, fingers: step, .changed, dt: dt, natural: natural)
            // After the first move: the page's report of it (a real trackpad's next events come ~8 ms later, by when
            // it is in). Nothing comes for a gesture the page never sees sideways.
            if index == 0, step != 0 { _ = await waitUntil(timeout: 0.5) { browser.historySwipe.wheelReports > reports } }
        }
        guard end else { return }
        send(window, at: point, .ended, natural: natural)
        if momentum {
            send(window, at: point, fingers: step, .none, momentum: 1, natural: natural)
            send(window, at: point, fingers: step / 2, .none, momentum: 2, natural: natural)
            send(window, at: point, .none, momentum: 3, natural: natural)
        }
    }

    /// A point of the page card (root-view fractions) in window coordinates.
    func cardWindowPoint(_ browser: BrowserWindowController, x: CGFloat = 0.5, y: CGFloat = 0.5) -> NSPoint {
        let card = browser.rootView.settledCardRect
        return browser.rootView.convert(NSPoint(x: card.minX + card.width * x, y: card.minY + card.height * y), to: nil)
    }

    /// The centre of a view in window coordinates.
    func center(of view: NSView) -> NSPoint { view.convert(NSPoint(x: view.bounds.midX, y: view.bounds.midY), to: nil) }

    /// A tab on page a, then b (so it can go back), drawn.
    func tabWithHistory(_ last: String = "b") async throws -> BrowserTabHandle {
        let tab = try await openTabAndWait(fixtureURL("/hs/a"))
        try browser.selectTab(id: tab.id)
        try await go(tab, to: "/hs/\(last)", title: "HS \(last)")
        XCTAssertTrue(tab.state.canGoBack)
        return tab
    }

    func go(_ tab: BrowserTabHandle, to path: String, title: String) async throws {
        _ = try await evaluateJavaScript("location.href = '\(path)'; 0", in: try webView(of: tab))
        let loaded = await waitForLoad(of: tab, title: title)
        XCTAssertTrue(loaded, "loaded \(title)")
        _ = try await waitForTwoFrames(tab)
    }

    /// The page has run two animation frames (laid out and drawn, so WebKit routes wheel events to it).
    @discardableResult
    func waitForTwoFrames(_ tab: BrowserTabHandle) async throws -> Bool {
        let result = try await webView(of: tab).callAsyncJavaScript(
            "return await Promise.race([new Promise(r => requestAnimationFrame(() => requestAnimationFrame(() => r(1)))), new Promise(r => setTimeout(() => r(0), 2000))]);",
            arguments: [:], in: nil, contentWorld: .page)
        return (result as? NSNumber)?.intValue == 1
    }

    func wheels(_ tab: BrowserTabHandle) async throws -> Int {
        (try await evaluateJavaScript("window.__wheels || 0", in: try webView(of: tab)) as? NSNumber)?.intValue ?? -1
    }

    /// Nothing of a swipe is left: no session, no overlay in any pane, every page at rest, no run going.
    func assertNothingLeft(_ browser: BrowserWindowController, _ label: String, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertNil(browser.historySwipe.session, "\(label): no swipe look left", file: file, line: line)
        if let window = browser.window {
            XCTAssertNil(driver.findView(identifier: "aere.historySwipe.overlay", in: window), "\(label): no overlay", file: file, line: line)
            XCTAssertNil(driver.findView(identifier: "aere.historySwipe.badge", in: window), "\(label): no badge", file: file, line: line)
        }
        for case let tab as WebKitTab in browser.visibleTabs {
            if let layer = tab.webView?.layer {
                XCTAssertTrue(CATransform3DIsIdentity(layer.transform), "\(label): \(tab.state.title) at rest", file: file, line: line)
            }
            if let webView = tab.webView, (webView.superview as? TabPaneView)?.drawsOwnHistorySwipe == true {
                XCTAssertFalse(webView.allowsBackForwardNavigationGestures, "\(label): WebKit's swipe stays off in the card",
                               file: file, line: line)
            }
        }
    }

    // MARK: Commit

    /// Fingers right go back, fingers left go forward; the page follows 8 % of the fingers, the badge rides in and arms
    /// past 30 %; the page sees only the gesture's first moves (until it says it doesn't handle the wheel itself), then
    /// a zero-length end, and none of the rest or the momentum; the card's web view has WebKit's swipe off.
    func testBackAndForwardSwipesNavigateAndThePageSeesOnlyTheFirstMoves() async throws {
        registerHistoryFixtures()
        let browser = try browser
        let tab = try await tabWithHistory()
        let webView = try webView(of: tab)
        XCTAssertFalse(webView.allowsBackForwardNavigationGestures, "In the card Aere draws the swipe, not WebKit")
        let window = try XCTUnwrap(browser.window)
        let point = cardWindowPoint(browser)
        let width = webView.bounds.width
        let hs = browser.historySwipe
        let wheelsBefore = try await wheels(tab)

        // Mid-swipe: 8 % nudge, the badge on its way in, arrow drawn to the progress.
        try await touchDown(browser, at: point)
        XCTAssertEqual(hs.pageAnswer, HistorySwipeController.PageAnswer(), "nothing on page b scrolls sideways")
        send(window, at: point, fingers: 20, .changed, dt: 0.05)
        XCTAssertTrue(hs.isTracking, "claimed on the first move")
        XCTAssertEqual(hs.wheelVerdict, .unknown, "the page hasn't answered yet")
        XCTAssertEqual(hs.replayedEvents, 2, "began and the first move went on to the page")
        let answered = await waitUntil(timeout: 1) { hs.wheelVerdict == .kept }
        XCTAssertTrue(answered, "the page left the wheel alone")
        XCTAssertEqual(hs.endsSentToPage, 1, "then WebKit got a zero-length end")
        for _ in 0..<5 { send(window, at: point, fingers: 20, .changed, dt: 0.05) }
        XCTAssertEqual(hs.replayedEvents, 2, "nothing more went to the page")
        XCTAssertEqual(hs.claims, 1)
        XCTAssertEqual(hs.nudge, 0.08 * 120, accuracy: 0.01)
        XCTAssertEqual(webView.layer?.transform.m41 ?? 0, 0.08 * 120, accuracy: 0.01, "the page moved 8 % of the fingers")
        let badge = try XCTUnwrap(hs.badge)
        XCTAssertIdentical(badge.window, window)
        XCTAssertEqual(badge.direction, .back)
        let progress = 120 / (0.3 * width)
        XCTAssertEqual(badge.progress, progress, accuracy: 0.001)
        XCTAssertEqual(badge.contentOffset, -(1 - progress) * 50, accuracy: 0.01, "the badge rides in from the left edge")
        XCTAssertEqual(badge.arrow.strokeEnd, progress, accuracy: 0.001, "the arrow draws with the progress")
        XCTAssertLessThan(badge.convert(badge.bounds, to: nil).midX, point.x, "the back badge is on the left")
        XCTAssertFalse(badge.isArmed)
        let haptics = hs.armHaptics
        // Past 30 % of the width: armed (ink fill, paper arrow, red loop).
        let more = Int((0.3 * width - 120) / 20) + 2
        for _ in 0..<more { send(window, at: point, fingers: 20, .changed, dt: 0.05) }
        XCTAssertTrue(badge.isArmed, "armed past the commit point")
        XCTAssertEqual(badge.fill.opacity, 1)
        XCTAssertEqual(badge.loop.strokeEnd, 1)
        XCTAssertEqual(hs.armHaptics, haptics + 1, "one alignment haptic")
        XCTAssertEqual(badge.contentOffset, 0, accuracy: 0.01, "at its resting spot")
        send(window, at: point, .ended)
        send(window, at: point, fingers: 30, .none, momentum: 1)
        send(window, at: point, fingers: 10, .none, momentum: 2)
        send(window, at: point, .none, momentum: 3)
        XCTAssertEqual(hs.lastOutcome, .committed(.back))
        XCTAssertEqual(hs.commits, 1)
        let back = await waitForLoad(of: tab, title: "HS a")
        XCTAssertTrue(back, "went back to page a")
        assertNothingLeft(browser, "after back")
        XCTAssertEqual(hs.replayedEvents, 2, "the rest and the momentum never reached the page")

        // Forward: fingers left.
        try await waitForTwoFrames(tab)
        XCTAssertTrue(tab.state.canGoForward)
        try await swipe(browser, at: point, step: -30, steps: Int(0.3 * width / 30) + 2, dt: 0.05, momentum: true)
        XCTAssertEqual(hs.lastOutcome, .committed(.forward))
        let forward = await waitForLoad(of: tab, title: "HS b")
        XCTAssertTrue(forward, "went forward to page b")
        XCTAssertEqual(hs.claims, 2)
        assertNothingLeft(browser, "after forward")
        let wheelsOnB = try await wheels(tab)
        XCTAssertLessThanOrEqual(wheelsOnB - wheelsBefore, 3, "page b saw only the first moves of the back swipe")
    }

    /// A short slow swipe goes back to rest and stays on the page; a quick short flick goes back.
    func testAShortSwipeCancelsAndAQuickFlickCommits() async throws {
        registerHistoryFixtures()
        let browser = try browser
        let tab = try await tabWithHistory()
        let point = cardWindowPoint(browser)
        let hs = browser.historySwipe

        try await swipe(browser, at: point, step: 10, steps: 8, dt: 0.05)   // 80 pt at 200 pt/s
        XCTAssertEqual(hs.lastOutcome, .cancelled)
        XCTAssertEqual(hs.cancels, 1)
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(tab.state.title, "HS b", "stayed")
        XCTAssertFalse(tab.state.isLoading)
        assertNothingLeft(browser, "cancel")

        try await swipe(browser, at: point, step: 12, steps: 5, dt: 0.008)  // 60 pt in 40 ms
        XCTAssertEqual(hs.lastOutcome, .committed(.back), "a flick commits")
        let back = await waitForLoad(of: tab, title: "HS a")
        XCTAssertTrue(back)
        assertNothingLeft(browser, "flick")

        // Natural scrolling off: fingers right still go back… there is nothing behind page a now, so a page-only gesture.
        try await go(tab, to: "/hs/c", title: "HS c")
        try await swipe(browser, at: point, step: 40, steps: 10, dt: 0.02, natural: false)
        XCTAssertEqual(hs.lastOutcome, .committed(.back), "non-natural scrolling: fingers right = back")
        let backToA = await waitForLoad(of: tab, title: "HS a")
        XCTAssertTrue(backToA)
    }

    // MARK: The page keeps its gestures

    /// Over a carousel that can scroll that way the gesture is the page's (its events go on to it as they come, the carousel
    /// scrolls); at the carousel's start, a back swipe over it is the swipe's.
    func testACarouselThatCanScrollKeepsTheGesture() async throws {
        registerHistoryFixtures()
        let browser = try browser
        let tab = try await tabWithHistory("carousel")
        let webView = try webView(of: tab)
        let hs = browser.historySwipe
        _ = try await evaluateJavaScript("document.getElementById('rail').scrollLeft = 600; 0", in: webView)
        try await waitForTwoFrames(tab)
        let point = cardWindowPoint(browser)   // the middle of the card: over the rail
        let before = try await wheels(tab)
        let claims = hs.claims
        try await swipe(browser, at: point, step: 20, steps: 10, dt: 0.02)
        XCTAssertEqual(hs.pageAnswer?.canScrollLeft, true, "the script saw the rail can scroll left")
        XCTAssertEqual(hs.claims, claims, "not a swipe")
        XCTAssertGreaterThan(hs.replayedEvents, 0, "the events went on to the page")
        let seen = await waitUntilAsync { ((try? await self.wheels(tab)) ?? 0) > before }
        XCTAssertTrue(seen, "the page got the wheel events")
        let scrolled = await waitUntilAsync {
            ((try? await self.evaluateJavaScript("document.getElementById('rail').scrollLeft", in: webView)) as? NSNumber)?.doubleValue ?? 600 < 600
        }
        XCTAssertTrue(scrolled, "the carousel scrolled toward its start")
        XCTAssertEqual(tab.state.title, "HS carousel")
        assertNothingLeft(browser, "carousel")

        // Back at its start: nothing scrolls left there, the back swipe has it.
        _ = try await evaluateJavaScript("document.getElementById('rail').scrollLeft = 0; 0", in: webView)
        try await waitForTwoFrames(tab)
        try await swipe(browser, at: point, step: 40, steps: 10, dt: 0.02)
        XCTAssertEqual(hs.pageAnswer?.canScrollLeft, false)
        XCTAssertEqual(hs.pageAnswer?.canScrollRight, true)
        XCTAssertEqual(hs.claims, claims + 1)
        let back = await waitForLoad(of: tab, title: "HS a")
        XCTAssertTrue(back)
    }

    /// A page wider than the window: scrolled into the middle, the gesture scrolls it (WebKit's pinned state and the
    /// script agree); at its left edge the back swipe has it.
    func testAWidePageScrolledSidewaysKeepsTheGesture() async throws {
        registerHistoryFixtures()
        let browser = try browser
        let tab = try await tabWithHistory("wide")
        let webView = try webView(of: tab)
        let hs = browser.historySwipe
        _ = try await evaluateJavaScript("window.scrollTo(1000, 0); 0", in: webView)
        try await waitForTwoFrames(tab)
        let pinnedInMiddle = await waitUntil(timeout: 2) { HistorySwipeController.pinnedEdges(of: webView).map { !$0.left } ?? true }
        XCTAssertTrue(pinnedInMiddle, "WebKit: not pinned left in the middle")
        if let pinned = HistorySwipeController.pinnedEdges(of: webView) {
            XCTAssertFalse(pinned.left)
            XCTAssertFalse(pinned.right)
        }
        let point = cardWindowPoint(browser)
        let claims = hs.claims
        try await swipe(browser, at: point, step: 20, steps: 10, dt: 0.02)
        XCTAssertEqual(hs.claims, claims, "the page scrolls back toward its start instead")
        let scrolled = await waitUntilAsync {
            ((try? await self.evaluateJavaScript("window.scrollX", in: webView)) as? NSNumber)?.doubleValue ?? 1000 < 1000
        }
        XCTAssertTrue(scrolled, "the page scrolled")

        _ = try await evaluateJavaScript("window.scrollTo(0, 0); 0", in: webView)
        try await waitForTwoFrames(tab)
        let pinnedLeft = await waitUntil(timeout: 2) { HistorySwipeController.pinnedEdges(of: webView)?.left ?? true }
        XCTAssertTrue(pinnedLeft, "WebKit: pinned left at the start")
        try await swipe(browser, at: point, step: 40, steps: 10, dt: 0.02)
        XCTAssertEqual(hs.claims, claims + 1, "at the left edge the back swipe has it")
        let back = await waitForLoad(of: tab, title: "HS a")
        XCTAssertTrue(back)
    }

    /// A cross-origin frame under the pointer: never claimed (the script can't see what scrolls in it). Beside the frame
    /// the page is the swipe's.
    func testACrossOriginFrameUnderThePointerKeepsTheGesture() async throws {
        registerHistoryFixtures()
        let browser = try browser
        let tab = try await tabWithHistory("frame")
        let hs = browser.historySwipe
        try await Task.sleep(for: .milliseconds(300))   // the frame loads
        let claims = hs.claims
        try await swipe(browser, at: cardWindowPoint(browser), step: 40, steps: 10, dt: 0.02)
        XCTAssertEqual(hs.pageAnswer?.opaque, true, "the frame is opaque to the script")
        XCTAssertEqual(hs.claims, claims)
        XCTAssertEqual(tab.state.title, "HS frame")
        try await swipe(browser, at: cardWindowPoint(browser, x: 0.5, y: 0.03), step: 40, steps: 10, dt: 0.02)
        XCTAssertEqual(hs.pageAnswer?.opaque, false, "above the frame")
        XCTAssertEqual(hs.claims, claims + 1)
        let back = await waitForLoad(of: tab, title: "HS a")
        XCTAssertTrue(back)
    }

    /// A page that pans something itself on the wheel (a map, a canvas app) cancels the events: the gesture is the
    /// page's from its first move, the swipe's look goes at once, nothing navigates, and the page keeps panning. A quick
    /// flick released before the page's answer waits for it and doesn't navigate either. A page whose wheel listener
    /// could cancel but doesn't still swipes.
    func testAPageThatPansOnTheWheelKeepsTheGesture() async throws {
        registerHistoryFixtures()
        let browser = try browser
        let tab = try await tabWithHistory("map")
        let webView = try webView(of: tab)
        let window = try XCTUnwrap(browser.window)
        let hs = browser.historySwipe
        let point = cardWindowPoint(browser)
        let commits = hs.commits

        try await swipe(browser, at: point, step: 40, steps: 12, dt: 0.02, momentum: true)
        XCTAssertEqual(hs.wheelVerdict, .cancelled, "the page cancelled the wheel")
        XCTAssertEqual(hs.pageKeptGestures, 1)
        XCTAssertEqual(hs.commits, commits, "nothing navigated")
        // A second stroke straight after (the first one's momentum just ended): the page's too.
        try await swipe(browser, at: point, step: 40, steps: 12, dt: 0.02)
        XCTAssertEqual(hs.wheelVerdict, .cancelled, "the second stroke is the page's too")
        XCTAssertEqual(hs.pageKeptGestures, 2)
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(hs.commits, commits, "nothing navigated")
        XCTAssertEqual(tab.state.title, "HS map")
        let panned = await waitUntilAsync {
            abs(((try? await self.evaluateJavaScript("window.__panX", in: webView)) as? NSNumber)?.doubleValue ?? 0) > 200
        }
        XCTAssertTrue(panned, "the page got the whole gesture and panned with it")
        assertNothingLeft(browser, "map")

        // A quick flick, let go before the page's answer can be in: the release waits for it.
        try await touchDown(browser, at: point)
        for _ in 0..<3 { send(window, at: point, fingers: 30, .changed, dt: 0.01) }
        send(window, at: point, .ended)
        let answered = await waitUntil(timeout: 1) { hs.wheelVerdict != .unknown }
        XCTAssertTrue(answered)
        XCTAssertEqual(hs.wheelVerdict, .cancelled)
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(hs.commits, commits, "the flick didn't navigate")
        XCTAssertEqual(tab.state.title, "HS map")
        assertNothingLeft(browser, "map flick")

        // A listener that could cancel but doesn't: the swipe goes back.
        let other = try await tabWithHistory("listener")
        try await swipe(browser, at: point, step: 40, steps: 14, dt: 0.02)
        XCTAssertEqual(hs.wheelVerdict, .kept)
        let back = await waitForLoad(of: other, title: "HS a")
        XCTAssertTrue(back, "a listener that leaves the wheel alone still swipes")
        assertNothingLeft(browser, "listener")
    }

    /// Esc in the first milliseconds of a claim, before the page's report: WebKit gets a zero-length end at once and
    /// the rest of the gesture is swallowed (not left half-delivered to the page).
    func testEscBeforeThePagesAnswerEndsTheGestureForThePageToo() async throws {
        registerHistoryFixtures()
        let browser = try browser
        let tab = try await tabWithHistory()
        let window = try XCTUnwrap(browser.window as? BrowserWindow)
        let hs = browser.historySwipe
        let point = cardWindowPoint(browser)
        try await touchDown(browser, at: point)
        send(window, at: point, fingers: 20, .changed, dt: 0.02)
        XCTAssertTrue(hs.isTracking)
        XCTAssertEqual(hs.wheelVerdict, .unknown)
        let ends = hs.endsSentToPage
        XCTAssertEqual(window.escapeHandler?(), true)
        XCTAssertEqual(hs.endsSentToPage, ends + 1, "WebKit's gesture ended with it")
        let forwarded = hs.replayedEvents
        for _ in 0..<5 { send(window, at: point, fingers: 20, .changed, dt: 0.02) }
        send(window, at: point, .ended)
        XCTAssertEqual(hs.replayedEvents, forwarded, "the rest was swallowed")
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(tab.state.title, "HS b")
        assertNothingLeft(browser, "esc before answer")
    }

    /// A page that hasn't answered within 50 ms of the gesture's start keeps it, and gets every event in order.
    func testAPageThatAnswersLateKeepsTheGestureAndGetsEveryEvent() async throws {
        registerHistoryFixtures()
        let browser = try browser
        let tab = try await tabWithHistory()
        let window = try XCTUnwrap(browser.window)
        let hs = browser.historySwipe
        let point = cardWindowPoint(browser)
        let before = try await wheels(tab)
        // No pause after `began`: the script's answer can't arrive between these events, and they are 20 ms apart.
        clockBase = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
        clockTime = 0
        let replayed = hs.replayedEvents
        send(window, at: point, .mayBegin)
        send(window, at: point, .began)
        for _ in 0..<5 { send(window, at: point, fingers: 15, .changed, dt: 0.02) }
        send(window, at: point, .ended)
        XCTAssertEqual(hs.claims, 0)
        // began, +20, +40 ms go on to the page as they come while the swipe waits; +60 ms is past the 50 ms wait (the
        // page's), then the rest pass untouched.
        XCTAssertEqual(hs.replayedEvents - replayed, 4, "the events went on to the page in order")
        // WebKit coalesces wheel events that arrive together, so the page counts at least one, not one per event.
        let seen = await waitUntilAsync { ((try? await self.wheels(tab)) ?? 0) > before }
        XCTAssertTrue(seen, "the page saw the gesture")
        XCTAssertEqual(tab.state.title, "HS b")
        assertNothingLeft(browser, "late")
    }

    /// Vertical scrolling is never held up for long and never claimed; a plain mouse wheel is never looked at.
    func testVerticalScrollsAndAMouseWheelStayThePages() async throws {
        registerHistoryFixtures()
        let browser = try browser
        let tab = try await tabWithHistory()
        let window = try XCTUnwrap(browser.window)
        let hs = browser.historySwipe
        let point = cardWindowPoint(browser)
        let before = try await wheels(tab)
        try await touchDown(browser, at: point)
        send(window, at: point, dy: -8, .changed)
        XCTAssertFalse(hs.isActive, "decided on the first 8 pt down")
        for _ in 0..<5 { send(window, at: point, fingers: 30, .changed) }   // a later sideways turn stays the page's
        send(window, at: point, .ended)
        XCTAssertEqual(hs.claims, 0)
        let seen = await waitUntilAsync { ((try? await self.wheels(tab)) ?? 0) > before }
        XCTAssertTrue(seen)
        let plain = try XCTUnwrap(CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 2, wheel1: 0, wheel2: 5, wheel3: 0))
        let screen = window.convertPoint(toScreen: point)
        plain.location = CGPoint(x: screen.x, y: (NSScreen.screens.first?.frame.height ?? 0) - screen.y)
        window.sendEvent(try XCTUnwrap(NSEvent(cgEvent: plain)))
        XCTAssertEqual(hs.claims, 0, "a mouse wheel is not a swipe")
        XCTAssertFalse(hs.isActive)
    }

    // MARK: Gates

    /// The system's "Swipe between pages" off, no history that way, the find bar open: no swipe.
    func testNoSwipeWhenTheSettingIsOffWithoutHistoryOrWithTheFindBarOpen() async throws {
        registerHistoryFixtures()
        let browser = try browser
        let tab = try await tabWithHistory()
        let hs = browser.historySwipe
        let point = cardWindowPoint(browser)

        HistorySwipeController.trackingEnabledOverride = false
        try await swipe(browser, at: point, step: 40, steps: 10, dt: 0.02)
        XCTAssertEqual(hs.claims, 0, "setting off")
        HistorySwipeController.trackingEnabledOverride = true

        try await swipe(browser, at: point, step: -40, steps: 10, dt: 0.02)
        XCTAssertEqual(hs.claims, 0, "nothing ahead")

        browser.showFind()
        XCTAssertTrue(browser.isFindBarVisible)
        try await swipe(browser, at: point, step: 40, steps: 10, dt: 0.02)
        XCTAssertEqual(hs.claims, 0, "find bar open")
        browser.closeFind()
        XCTAssertEqual(tab.state.title, "HS b")

        try await swipe(browser, at: point, step: 40, steps: 10, dt: 0.02)
        XCTAssertEqual(hs.claims, 1, "and with nothing in the way it swipes")
    }

    /// In a Split View the swipe acts on the pane under the fingers, and its badge comes in from that pane's edge.
    func testInSplitViewTheSwipeActsOnThePaneUnderTheFingers() async throws {
        registerHistoryFixtures()
        let browser = try browser
        let left = try await tabWithHistory()
        let right = try await openTabAndWait(fixtureURL("/hs/a"))
        try await go(right, to: "/hs/c", title: "HS c")
        browser.selectTab(id: left.id)
        try chooseMenuItem("aere.menu.addToSplit", for: .item(right.id), in: browser)
        let window = try XCTUnwrap(browser.window)
        let split = try XCTUnwrap(driver.findView(identifier: "aere.splitContainer", in: window) as? SplitContainerView)
        XCTAssertEqual(split.panes.count, 2)
        split.layoutSubtreeIfNeeded()
        let rightView = try webView(of: right)
        try await waitForTwoFrames(right)
        let pane = try XCTUnwrap(split.panes.first { $0.content.hostedWebView === rightView })
        let point = center(of: pane.content)
        try await touchDown(browser, at: point)
        for _ in 0..<4 { send(window, at: point, fingers: 15, .changed, dt: 0.05) }
        let badge = try XCTUnwrap(browser.historySwipe.badge)
        XCTAssertTrue(badge.isDescendant(of: pane.content), "the badge is in the pane under the fingers")
        XCTAssertNotEqual(rightView.layer?.transform.m41 ?? 0, 0, "that pane's page nudges")
        XCTAssertTrue(CATransform3DIsIdentity(try webView(of: left).layer?.transform ?? CATransform3DIdentity), "the other doesn't")
        for _ in 0..<20 { send(window, at: point, fingers: 20, .changed, dt: 0.05) }
        send(window, at: point, .ended)
        let back = await waitForLoad(of: right, title: "HS a")
        XCTAssertTrue(back, "the right pane went back")
        XCTAssertEqual(left.state.title, "HS b", "the left pane stayed")
        assertNothingLeft(browser, "split")
    }

    /// Over the sidebar the same gesture is still the Space swipe; the history swipe takes none of it.
    func testTheSpaceSwipeOverTheSidebarStillWorks() async throws {
        registerHistoryFixtures()
        let browser = try browser
        _ = try await tabWithHistory()
        let workspace = try workspace
        _ = try workspace.createSpace(name: "Work", theme: .blue)
        let spaces = workspace.visibleSpaces
        browser.switchToSpace(spaces[0].id)
        let start = browser.currentSpaceID
        let point = windowCenter(of: browser.rootView.sidebar)
        try await swipe(browser, at: point, step: -12, steps: 14)
        XCTAssertNotEqual(browser.currentSpaceID, start, "the Space swipe switched")
        XCTAssertEqual(browser.historySwipe.claims, 0)
        XCTAssertEqual(browser.historySwipe.pageQuestions, 0, "the page was never even asked")
        assertNothingLeft(browser, "space swipe")
    }

    /// Only the page card's panes take WebKit's gesture away: Peek (and Paper Plane, Web App windows, the Agent pane)
    /// keep WebKit's own back / forward swipe, and a page moved from the card into Peek's pane and back is right both
    /// ways.
    func testOnlyCardPanesTurnWebKitsSwipeOff() async throws {
        registerHistoryFixtures()
        let browser = try browser
        let tab = try await tabWithHistory()
        XCTAssertEqual(try webView(of: tab).allowsBackForwardNavigationGestures, false, "in the card")
        browser.showPeek(fixtureURL("/hs/c"))
        let opened = await waitUntil { browser.peek != nil }
        XCTAssertTrue(opened)
        let peek = try XCTUnwrap(browser.peek)
        let loaded = await waitForLoad(of: peek.tab, title: "HS c")
        XCTAssertTrue(loaded)
        XCTAssertEqual(try webView(of: peek.tab).allowsBackForwardNavigationGestures, true, "Peek keeps WebKit's swipe")
        browser.dismissOverlay()
        _ = await waitUntil { browser.peek == nil }
        XCTAssertEqual(try webView(of: tab).allowsBackForwardNavigationGestures, false, "still off in the card")
        assertNothingLeft(browser, "peek")
    }
}
