@testable import Aere_Browser
import AppKit
import CoreGraphics
import WebKit
import XCTest

/// (Ink Nudge) A user-style play-test of the back / forward swipe on real sites, in a fresh test profile: trackpad
/// gestures paced like a real trackpad (an event every 8 ms, live timestamps, a short momentum tail), sent through the
/// window the way macOS delivers them. Each scenario prints a `PLAYTEST` line; the PR's checklist is made from them.
///
///     TEST_RUNNER_AERE_REAL_SITES=1 tools/e2e.sh -only-testing:"Aere BrowserE2ETests/HistorySwipeRealSitesE2ETests"
///
/// Without `AERE_REAL_SITES=1` every test skips, so the default suite never touches the internet.
@MainActor
final class HistorySwipeRealSitesE2ETests: AereE2ETestCase {
    // (Test speed) Fixed sleeps kept: opt-in real-site runs wait for real pages' late loads (docs/features/test-sleeps.md).
    override func setUpWithError() throws {
        try super.setUpWithError()
        try XCTSkipUnless(ProcessInfo.processInfo.environment["AERE_REAL_SITES"] == "1",
                          "Real-site QA is opt-in: set TEST_RUNNER_AERE_REAL_SITES=1 (loads public websites)")
        MainActor.assumeIsolated { HistorySwipeController.trackingEnabledOverride = true }
    }

    override func tearDownWithError() throws {
        MainActor.assumeIsolated {
            HistorySwipeController.trackingEnabledOverride = nil
            AereMotion.durationOverride = nil
        }
        try super.tearDownWithError()
    }

    // MARK: Driving

    private func log(_ name: String, _ ok: Bool, _ detail: String = "") {
        print("PLAYTEST \(name): \(ok ? "PASS" : "FAIL")\(detail.isEmpty ? "" : " — \(detail)")")
    }

    /// One trackpad event now (live timestamp).
    private func event(_ window: NSWindow, at point: NSPoint, dx: Double = 0, dy: Double = 0, phase: Int64, momentum: Int64 = 0) {
        guard let cg = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: Int32(dy.rounded()),
                               wheel2: Int32(dx.rounded()), wheel3: 0) else { return }
        let screen = window.convertPoint(toScreen: point)
        cg.location = CGPoint(x: screen.x, y: (NSScreen.screens.first?.frame.height ?? 0) - screen.y)
        cg.timestamp = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
        cg.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
        cg.setIntegerValueField(.scrollWheelEventPointDeltaAxis1, value: Int64(dy.rounded()))
        cg.setIntegerValueField(.scrollWheelEventPointDeltaAxis2, value: Int64(dx.rounded()))
        cg.setIntegerValueField(.scrollWheelEventScrollPhase, value: phase)
        cg.setIntegerValueField(.scrollWheelEventMomentumPhase, value: momentum)
        cg.setIntegerValueField(.mouseEventWindowUnderMousePointer, value: Int64(window.windowNumber))
        cg.setIntegerValueField(.mouseEventWindowUnderMousePointerThatCanHandleThisEvent, value: Int64(window.windowNumber))
        if let inverted = CGEventField(rawValue: 137) { cg.setIntegerValueField(inverted, value: 1) }
        if let ns = NSEvent(cgEvent: cg) { window.sendEvent(ns) }
    }

    /// A swipe as a trackpad sends it: fingers down, `distance` points of finger travel (positive = right) over
    /// `seconds`, an event every 8 ms, then the lift and (if `momentum`) a decaying tail. `release: false` keeps the
    /// fingers down at the end.
    private func swipe(_ window: NSWindow, at point: NSPoint, distance: Double, seconds: Double, dy: Double = 0,
                       momentum: Bool = true, release: Bool = true, midway: (() -> Void)? = nil) async throws {
        event(window, at: point, phase: 128)
        try await Task.sleep(for: .milliseconds(8))
        event(window, at: point, phase: 1)
        let steps = max(2, Int(seconds / 0.008))
        for index in 0..<steps {
            try await Task.sleep(for: .milliseconds(8))
            event(window, at: point, dx: distance / Double(steps), dy: dy / Double(steps), phase: 2)
            if index == steps / 2 { midway?() }
        }
        guard release else { return }
        try await Task.sleep(for: .milliseconds(8))
        event(window, at: point, phase: 4)
        if momentum {
            var v = distance / Double(steps)
            for _ in 0..<12 {
                try await Task.sleep(for: .milliseconds(8))
                event(window, at: point, dx: v, phase: 0, momentum: 2)
                v *= 0.8
            }
            event(window, at: point, phase: 0, momentum: 3)
        }
    }

    private func cardPoint(_ browser: BrowserWindowController, x: CGFloat = 0.5, y: CGFloat = 0.5) -> NSPoint {
        let card = browser.rootView.settledCardRect
        return browser.rootView.convert(NSPoint(x: card.minX + card.width * x, y: card.minY + card.height * y), to: nil)
    }

    private func go(_ tab: BrowserTabHandle, _ address: String) async throws -> Bool {
        _ = try await evaluateJavaScript("location.href = \(String(reflecting: address)); 0", in: try webView(of: tab))
        try await Task.sleep(for: .milliseconds(300))
        return await waitUntil(timeout: 30) { !tab.state.isLoading && tab.state.url?.absoluteString.hasPrefix(address.prefix(30).description) == true }
    }

    private func settle() async throws { try await Task.sleep(for: .milliseconds(700)) }

    /// The window point of the centre of the first element matching `script` (a JS expression giving an element).
    private func point(of script: String, in tab: BrowserTabHandle, browser: BrowserWindowController) async throws -> NSPoint? {
        let web = try webView(of: tab)
        guard let rect = try await evaluateJavaScript("""
            (() => { const el = \(script); if (!el) return null; el.scrollIntoView({block: 'center'});
              const r = el.getBoundingClientRect(); return [r.left + r.width / 2, r.top + r.height / 2]; })()
            """, in: web) as? [NSNumber], rect.count == 2 else { return nil }
        try await Task.sleep(for: .milliseconds(400))
        guard let again = try await evaluateJavaScript("""
            (() => { const el = \(script); if (!el) return null; const r = el.getBoundingClientRect();
              return [r.left + r.width / 2, r.top + r.height / 2]; })()
            """, in: web) as? [NSNumber], again.count == 2 else { return nil }
        let zoom = web.pageZoom
        let local = NSPoint(x: CGFloat(again[0].doubleValue) * zoom,
                            y: web.isFlipped ? CGFloat(again[1].doubleValue) * zoom : web.bounds.height - CGFloat(again[1].doubleValue) * zoom)
        return web.convert(local, to: nil)
    }

    // MARK: Scenarios

    /// Wikipedia article chain: back, forward, a cancelled short swipe, a quick flick, a swipe right after a load,
    /// Esc and a tab switch mid-swipe.
    func testWikipediaChainCommitsCancelsFlicksAndInterruptions() async throws {
        let browser = try browser
        let window = try XCTUnwrap(browser.window)
        let hs = browser.historySwipe
        let tab = try await openTabAndWait(URL(string: "https://en.wikipedia.org/wiki/Paper")!, timeout: 30)
        let toPen = try await go(tab, "https://en.wikipedia.org/wiki/Pen")
        XCTAssertTrue(toPen)
        let toInk = try await go(tab, "https://en.wikipedia.org/wiki/Ink")
        XCTAssertTrue(toInk)
        try await settle()
        let point = cardPoint(browser)

        // Back: a normal swipe.
        var started = Date()
        try await swipe(window, at: point, distance: 420, seconds: 0.25)
        let back = await waitUntil(timeout: 10) { tab.state.url?.lastPathComponent == "Pen" }
        log("wikipedia back", back, String(format: "on Pen %.2f s after release", Date().timeIntervalSince(started) - 0.25))
        XCTAssertTrue(back)
        try await settle()

        // Forward.
        started = Date()
        try await swipe(window, at: point, distance: -420, seconds: 0.25)
        let forward = await waitUntil(timeout: 10) { tab.state.url?.lastPathComponent == "Ink" }
        log("wikipedia forward", forward, String(format: "on Ink %.2f s after release", Date().timeIntervalSince(started) - 0.25))
        XCTAssertTrue(forward)
        try await settle()

        // A short slow swipe let go: stays.
        let commits = hs.commits
        try await swipe(window, at: point, distance: 90, seconds: 0.35, momentum: false)
        try await Task.sleep(for: .milliseconds(500))
        let stayed = hs.commits == commits && tab.state.url?.lastPathComponent == "Ink" && hs.session == nil
        log("wikipedia cancel", stayed, "lastOutcome \(String(describing: hs.lastOutcome))")
        XCTAssertTrue(stayed)

        // A quick flick: 60 pt in 40 ms.
        try await swipe(window, at: point, distance: 60, seconds: 0.04)
        let flicked = await waitUntil(timeout: 10) { tab.state.url?.lastPathComponent == "Pen" }
        log("wikipedia flick", flicked, "lastOutcome \(String(describing: hs.lastOutcome))")
        XCTAssertTrue(flicked)

        // Right after the page loads: swipe at once (no settle).
        _ = await waitUntil(timeout: 20) { !tab.state.isLoading }
        try await swipe(window, at: point, distance: 420, seconds: 0.2)
        let afterLoad = await waitUntil(timeout: 10) { tab.state.url?.lastPathComponent == "Paper" }
        log("wikipedia swipe right after load", afterLoad, "claims \(hs.claims), refused \(hs.refusedGestures)")
        XCTAssertTrue(afterLoad)
        try await settle()

        // Esc mid-swipe.
        let commitsBeforeEsc = hs.commits
        try await swipe(window, at: point, distance: -400, seconds: 0.2, release: false) {}
        let escTaken = (window as? BrowserWindow)?.escapeHandler?() == true
        event(window, at: point, phase: 4)
        try await Task.sleep(for: .milliseconds(400))
        let escOK = escTaken && hs.commits == commitsBeforeEsc && hs.session == nil && tab.state.url?.lastPathComponent == "Paper"
        log("wikipedia Esc mid-swipe", escOK, "esc taken \(escTaken)")
        XCTAssertTrue(escOK)

        // Tab switch mid-swipe.
        let other = try await openTabAndWait(URL(string: "https://en.wikipedia.org/wiki/Quill")!, timeout: 30)
        browser.selectTab(id: tab.id)
        try await settle()
        try await swipe(window, at: point, distance: -400, seconds: 0.2, release: false)
        browser.selectTab(id: other.id)
        event(window, at: point, phase: 4)
        try await Task.sleep(for: .milliseconds(400))
        let switchOK = hs.session == nil && tab.state.url?.lastPathComponent == "Paper"
            && (try? webView(of: tab).layer?.transform).map(CATransform3DIsIdentity) ?? true
        log("wikipedia tab switch mid-swipe", switchOK)
        XCTAssertTrue(switchOK)
    }

    /// Google Maps: the sideways swipe follows the page's own answer (cancelled = the map's, not = back, as in Safari).
    func testGoogleMapsSidewaysSwipeFollowsThePage() async throws {
        let browser = try browser
        let window = try XCTUnwrap(browser.window)
        let hs = browser.historySwipe
        let tab = try await openTabAndWait(URL(string: "https://en.wikipedia.org/wiki/Map")!, timeout: 30)
        let loaded = try await go(tab, "https://www.google.com/maps/@37.7749,-122.4194,13z")
        try await Task.sleep(for: .seconds(5))
        // Over the map itself (its largest canvas), not the side panel.
        // A spot on the map canvas that nothing covers (not the search panel, not a sign-in callout).
        let mapWeb0 = try webView(of: tab)
        var point = cardPoint(browser, x: 0.75, y: 0.5)
        if let spot = try await evaluateJavaScript("""
            (() => { const c = [...document.querySelectorAll('canvas')].sort((a, b) => b.clientWidth * b.clientHeight - a.clientWidth * a.clientHeight)[0];
              if (!c) return null; const r = c.getBoundingClientRect();
              for (const fy of [0.6, 0.5, 0.7, 0.4, 0.8]) for (const fx of [0.6, 0.7, 0.5, 0.8, 0.4]) {
                const x = r.left + r.width * fx, y = r.top + r.height * fy; const e = document.elementFromPoint(x, y);
                if (e === c || (e && e.tagName !== 'IFRAME' && e.contains(c) === false && c.parentElement && c.parentElement.parentElement && c.parentElement.parentElement.contains(e))) return [x, y]; }
              return null; })()
            """, in: mapWeb0) as? [NSNumber], spot.count == 2 {
            let zoom = mapWeb0.pageZoom
            let local = NSPoint(x: CGFloat(spot[0].doubleValue) * zoom,
                                y: mapWeb0.isFlipped ? CGFloat(spot[1].doubleValue) * zoom : mapWeb0.bounds.height - CGFloat(spot[1].doubleValue) * zoom)
            point = mapWeb0.convert(local, to: nil)
        } else {
            print("PLAYTEST-DIAG maps: no uncovered spot on the canvas")
        }
        let commits = hs.commits
        let mapWeb = try webView(of: tab)
        _ = try? await evaluateJavaScript("""
            window.__diag = []; addEventListener('wheel', e => { const t = e.target; setTimeout(() => window.__diag.push(
              [Math.round(e.deltaX), Math.round(e.deltaY), e.defaultPrevented, e.cancelable, t.tagName + '.' + String(t.className).slice(0, 30)]), 0) },
              { capture: true, passive: true }); 0
            """, in: mapWeb)
        let reports = hs.wheelReports
        try await swipe(window, at: point, distance: 400, seconds: 0.3, release: false)
        let diag = try? await evaluateJavaScript("""
            JSON.stringify({ d: window.__diag.slice(0, 12), title: document.title, url: location.href,
              frames: [...document.querySelectorAll('iframe')].map(f => [f.src.slice(0, 50), JSON.stringify(f.getBoundingClientRect()), getComputedStyle(f).pointerEvents, getComputedStyle(f).visibility]),
              at: (() => { const r = []; let e = document.elementFromPoint(innerWidth * 0.6, innerHeight * 0.5); while (e && r.length < 6) { r.push(e.tagName + '.' + String(e.className).slice(0, 25)); e = e.parentElement; } return r; })(),
              canvases: [...document.querySelectorAll('canvas')].map(c => [c.clientWidth, c.clientHeight]),
              text: document.body.innerText.slice(0, 200) })
            """, in: mapWeb)
        print("PLAYTEST-DIAG maps point \(point) reports \(hs.wheelReports - reports) verdict \(hs.wheelVerdict) events \(diag ?? "nil")")
        event(window, at: point, phase: 4)
        try await Task.sleep(for: .seconds(1))
        // Google Maps (2026-12) zooms on the vertical wheel and leaves the sideways wheel alone (never cancels it, the
        // map doesn't pan): the same signal Safari's own swipe reads, so the swipe goes back here as it does there.
        // What must hold: it follows the page's answer.
        let cancelledAny = (diag as? String)?.contains(",true,true,") == true
        let stayed = hs.commits == commits && tab.state.url?.host?.contains("google") == true
        let followed = cancelledAny ? stayed : (hs.wheelVerdict == .kept && !stayed)
        log("google maps sideways swipe", followed, "page cancelled the wheel: \(cancelledAny), went back: \(!stayed) (loaded \(loaded), verdict \(hs.wheelVerdict))")
        XCTAssertTrue(followed)
    }

    /// Carousels and wide content: over something that scrolls sideways the page keeps the gesture; a cross-origin
    /// embed never swipes.
    func testCarouselsWideCodeAndEmbeds() async throws {
        let browser = try browser
        let window = try XCTUnwrap(browser.window)
        let hs = browser.historySwipe
        let scroller = """
            [...document.querySelectorAll('*')].find(el => { const s = getComputedStyle(el);
              return /(auto|scroll)/.test(s.overflowX) && el.scrollWidth > el.clientWidth + 40 && el.clientWidth > 200
                && el.getBoundingClientRect().height > 40; })
            """
        let sites: [(String, String, String)] = [
            ("github code view (wide lines)", "https://github.com/WebKit/WebKit/blob/main/Source/WebKit/UIProcess/API/Cocoa/WKWebView.mm", scroller),
            ("MDN code example (overflow-x)", "https://developer.mozilla.org/en-US/docs/Web/CSS/overflow-x", scroller),
            ("wikipedia wide table", "https://en.wikipedia.org/wiki/Comparison_of_web_browsers", scroller),
        ]
        for (name, address, finder) in sites {
            let tab = try await openTabAndWait(URL(string: "https://en.wikipedia.org/wiki/Carousel")!, timeout: 30)
            _ = try await go(tab, address)
            try await Task.sleep(for: .seconds(3))
            guard let target = try await point(of: finder, in: tab, browser: browser) else {
                print("PLAYTEST \(name): SKIP — no sideways scroller found on the page")
                continue
            }
            let web = try webView(of: tab)
            // Scroll it to the middle so it can go either way.
            _ = try? await evaluateJavaScript("(() => { const el = \(finder); if (el) el.scrollLeft = (el.scrollWidth - el.clientWidth) / 2; return 0 })()", in: web)
            try await Task.sleep(for: .milliseconds(300))
            let before = try await evaluateJavaScript("(() => { const el = \(finder); return el ? el.scrollLeft : -1 })()", in: web) as? NSNumber
            let commits = hs.commits
            try await swipe(window, at: target, distance: 300, seconds: 0.3)
            try await Task.sleep(for: .milliseconds(800))
            let after = try await evaluateJavaScript("(() => { const el = \(finder); return el ? el.scrollLeft : -1 })()", in: web) as? NSNumber
            let kept = hs.commits == commits && tab.state.url?.absoluteString.hasPrefix(address.prefix(25).description) == true
            log(name, kept, "scrollLeft \(before ?? -1) → \(after ?? -1), answer \(String(describing: hs.pageAnswer))")
            XCTAssertTrue(kept, name)
            browser.closeTab(id: tab.id)
        }

        // A cross-origin embed (MDN's interactive example frame).
        let tab = try await openTabAndWait(URL(string: "https://en.wikipedia.org/wiki/Embed")!, timeout: 30)
        _ = try await go(tab, "https://developer.mozilla.org/en-US/docs/Web/HTML/Reference/Elements/iframe")
        try await Task.sleep(for: .seconds(4))
        let crossOrigin = "[...document.querySelectorAll('iframe')].find(f => { try { return !f.contentDocument } catch (e) { return true } })"
        if let target = try await point(of: crossOrigin, in: tab, browser: browser) {
            let commits = hs.commits
            try await swipe(window, at: target, distance: 400, seconds: 0.3)
            try await Task.sleep(for: .milliseconds(800))
            let kept = hs.commits == commits
            log("cross-origin embed", kept, "opaque \(hs.pageAnswer?.opaque ?? false)")
            XCTAssertTrue(kept)
        } else {
            print("PLAYTEST cross-origin embed: SKIP — no cross-origin frame found")
        }
    }

    /// Split View panes, the sidebar (Space swipe), pinch zoom, Paper Plane / Peek keeping WebKit's slide.
    func testSplitViewSidebarZoomAndOtherHosts() async throws {
        let browser = try browser
        let window = try XCTUnwrap(browser.window)
        let hs = browser.historySwipe
        let left = try await openTabAndWait(URL(string: "https://en.wikipedia.org/wiki/Lighthouse")!, timeout: 30)
        _ = try await go(left, "https://en.wikipedia.org/wiki/Fresnel_lens")
        let right = try await openTabAndWait(URL(string: "https://en.wikipedia.org/wiki/Harbour")!, timeout: 30)
        _ = try await go(right, "https://en.wikipedia.org/wiki/Pier")
        browser.selectTab(id: left.id)
        try chooseMenuItem("aere.menu.addToSplit", for: .item(right.id), in: browser)
        try await settle()
        let split = try XCTUnwrap(driver.findView(identifier: "aere.splitContainer", in: window) as? SplitContainerView)
        for (name, tab, expected) in [("split right pane", right, "Harb"), ("split left pane", left, "Lighthouse")] {
            let web = try webView(of: tab)
            guard let pane = split.panes.first(where: { $0.content.hostedWebView === web }) else {
                log(name, false, "pane not found"); continue
            }
            let p = pane.content.convert(NSPoint(x: pane.content.bounds.midX, y: pane.content.bounds.midY), to: nil)
            try await swipe(window, at: p, distance: 360, seconds: 0.25)
            let ok = await waitUntil(timeout: 10) { tab.state.url?.lastPathComponent.hasPrefix(expected) == true }
            log(name, ok, "badge in that pane, url \(tab.state.url?.lastPathComponent ?? "nil")")
            XCTAssertTrue(ok, name)
            try await settle()
        }
        try workspace.removeFromSplit(right.id)
        browser.selectTab(id: left.id)
        try await settle()

        // The sidebar: the Space swipe.
        let workspace = try workspace
        _ = try workspace.createSpace(name: "Work", theme: .blue)
        let startSpace = browser.currentSpaceID
        let sidebar = browser.rootView.sidebar
        let sp = sidebar.convert(NSPoint(x: sidebar.bounds.midX, y: sidebar.bounds.midY), to: nil)
        let claims = hs.claims
        try await swipe(window, at: sp, distance: -300, seconds: 0.25)
        try await settle()
        let spaceOK = browser.currentSpaceID != startSpace && hs.claims == claims
        log("sidebar: Space swipe wins", spaceOK)
        XCTAssertTrue(spaceOK)
        browser.switchToSpace(startSpace)
        try await settle()

        // Pinch zoom: no swipe.
        browser.selectTab(id: left.id)
        let web = try webView(of: left)
        web.magnification = 1.6
        try await settle()
        let commits = hs.commits
        try await swipe(window, at: cardPoint(browser), distance: 400, seconds: 0.25)
        try await settle()
        let zoomOK = hs.commits == commits
        log("pinch-zoomed page never swipes", zoomOK)
        XCTAssertTrue(zoomOK)
        web.magnification = 1

        // Paper Plane and Peek keep WebKit's own slide.
        let plane = AereAppController.shared.openLittleArc(url: URL(string: "https://en.wikipedia.org/wiki/Paper_plane")!)
        try await Task.sleep(for: .seconds(2))
        let planeWeb = plane.flatMap { try? webView(of: $0.tab) }
        let planeOK = planeWeb?.allowsBackForwardNavigationGestures == true
        log("Paper Plane keeps WebKit's slide", planeOK)
        XCTAssertTrue(planeOK)
        plane?.window?.close()
        browser.showPeek(URL(string: "https://en.wikipedia.org/wiki/Peek")!)
        _ = await waitUntil(timeout: 10) { browser.peek != nil }
        try await Task.sleep(for: .seconds(1))
        let peekOK = browser.peek.flatMap { try? webView(of: $0.tab) }?.allowsBackForwardNavigationGestures == true
        log("Peek keeps WebKit's slide", peekOK)
        XCTAssertTrue(peekOK)
        browser.dismissOverlay()
    }

    /// Dark mode and Reduce Motion: the swipe works and (Reduce Motion) nothing moves.
    func testDarkModeAndReduceMotion() async throws {
        for (name, args) in [("dark mode", ["-AppleInterfaceStyle", "Dark"]),
                             ("reduce motion", ["-AppleInterfaceStyle", "Light", "--reduce-motion"])] {
            let window = relaunchSession(storageID: nil, arguments: args)
            MainActor.assumeIsolated { HistorySwipeController.trackingEnabledOverride = true }
            let browser = try browser
            let hs = browser.historySwipe
            let tab = try await openTabAndWait(URL(string: "https://en.wikipedia.org/wiki/Night")!, timeout: 30)
            _ = try await go(tab, "https://en.wikipedia.org/wiki/Day")
            try await settle()
            var maxNudge: CGFloat = 0
            try await swipe(window, at: cardPoint(browser), distance: 420, seconds: 0.3) {
                maxNudge = max(maxNudge, abs((try? self.webView(of: tab))?.layer?.transform.m41 ?? 0))
            }
            let back = await waitUntil(timeout: 10) { tab.state.url?.lastPathComponent == "Night" }
            let ok = back && (name != "reduce motion" || maxNudge == 0)
            log(name, ok, "went back \(back), page moved \(maxNudge) pt mid-swipe, reduced \(AereTheme.reduceMotion)")
            XCTAssertTrue(ok, name)
            _ = hs
        }
    }
}
