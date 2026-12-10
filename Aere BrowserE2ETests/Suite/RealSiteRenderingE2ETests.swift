@testable import Aere_Browser
import AppKit
import CoreGraphics
import Foundation
import WebKit
import XCTest

/// (Real-site rendering) Real public websites rendered inside Aere's window, and checked after every layout change
/// the shell can make: an animated sidebar collapse and expand, a window resize smaller and larger, a dragged sidebar
/// width, collapse, a Space switch and Split View. **Opt-in and read-only**, same gate and rules as
/// `RealSitesE2ETests`:
///
///     tools/e2e.sh --slot 2 --real-sites -only-testing:"Aere BrowserE2ETests/RealSiteRenderingE2ETests"
///
/// Without `AERE_REAL_SITES=1` every test skips, so the default suite never touches the internet. No sign-ins, no
/// forms (a search URL for "WebKit" at most), cookie banners are never accepted, no downloads, one or two loads
/// per site per test; network trouble and bot checks are skips with the reason, never worked around.
///
/// What "renders correctly" means here, for each layout state: the web view fills its pane and the page card,
/// the page's own `innerWidth` / `innerHeight` equal the web view's size (the #380 bug: the page was laid out for a
/// stale width), a page that doesn't scroll sideways has `scrollWidth <= innerWidth + 1`, and the page's pixels are
/// not blank. Each check prints an `M10-RENDER` line with the measured numbers; snapshots go to
/// /tmp/aere-e2e-snapshots[-slotN]/render-<site>-<state>.png.
@MainActor
final class RealSiteRenderingE2ETests: AereE2ETestCase {
    override func setUpWithError() throws {
        try super.setUpWithError()
        try XCTSkipUnless(ProcessInfo.processInfo.environment["AERE_REAL_SITES"] == "1",
                          "Real-site rendering QA is opt-in: set TEST_RUNNER_AERE_REAL_SITES=1 (tools/e2e.sh --real-sites)")
        // Report every failing layout state of a site, not just the first.
        continueAfterFailure = true
    }

    // MARK: Sites

    private struct Site {
        let slug: String
        let address: String
        /// A page that is allowed to be wider than the window (maps, canvases).
        var scrollsSideways = false
        /// A page whose top bar spans the width and has something at its right end.
        var hasRightEdgeContent = true
        /// Needs at least this fraction of non-dominant pixels in the page's snapshot.
        var minimumInk = 0.01
    }

    private static let github = Site(slug: "github", address: "https://github.com/WebKit/WebKit")
    private static let google = Site(slug: "google-search", address: "https://www.google.com/search?q=WebKit")
    private static let wikipedia = Site(slug: "wikipedia", address: "https://en.wikipedia.org/wiki/WebKit")
    private static let apple = Site(slug: "apple", address: "https://www.apple.com/")
    private static let appleDocs = Site(slug: "apple-developer", address: "https://developer.apple.com/documentation/webkit")
    private static let bbc = Site(slug: "bbc-news", address: "https://www.bbc.com/news")
    private static let youtube = Site(slug: "youtube", address: "https://www.youtube.com/",
                                         hasRightEdgeContent: false, minimumInk: 0.002)
    private static let verge = Site(slug: "theverge", address: "https://www.theverge.com/")
    private static let reddit = Site(slug: "reddit", address: "https://www.reddit.com/")
    private static let stackOverflow = Site(slug: "stackoverflow", address: "https://stackoverflow.com/questions/tagged/swift")
    private static let openStreetMap = Site(slug: "openstreetmap", address: "https://www.openstreetmap.org/#map=13/51.5074/-0.1278",
                                            scrollsSideways: true, hasRightEdgeContent: true)
    private static let webgl = Site(slug: "webgl", address: "https://get.webgl.org/", scrollsSideways: true,
                                    hasRightEdgeContent: false, minimumInk: 0.005)

    // MARK: Output

    private func render(_ text: String) { print("M10-RENDER \(text)") }

    // MARK: Loading (same rules as RealSitesE2ETests)

    private static func isNetworkProblem(_ failure: NavigationFailure) -> Bool {
        guard failure.domain == NSURLErrorDomain else { return false }
        return [NSURLErrorNotConnectedToInternet, NSURLErrorNetworkConnectionLost, NSURLErrorCannotFindHost,
                NSURLErrorCannotConnectToHost, NSURLErrorDNSLookupFailed, NSURLErrorTimedOut,
                NSURLErrorInternationalRoamingOff, NSURLErrorDataNotAllowed].contains(failure.code)
    }

    private static func looksLikeBotWall(_ title: String) -> Bool {
        let lower = title.lowercased()
        return ["just a moment", "attention required", "access denied", "are you a robot", "verify you are human",
                "unusual traffic", "request blocked", "403 forbidden", "too many requests", "before you continue",
                "blocked", "captcha", "security check"].contains { lower.contains($0) }
    }

    private func waitForRealLoad(of tab: BrowserTabHandle, url: URL, timeout: TimeInterval = 45) async throws {
        let host = url.host() ?? url.absoluteString
        var sawLoading = false
        var settled = false
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if tab.state.isLoading { sawLoading = true }
            if tab.state.isCrashed || tab.state.navigationFailure != nil
                || (!tab.state.isLoading && tab.state.url != nil && (sawLoading || !tab.state.title.isEmpty)) {
                settled = true
                break
            }
            try? await Task.sleep(for: .milliseconds(100))
        }
        if settled, tab.state.title.isEmpty, tab.state.navigationFailure == nil {
            _ = await waitUntil(timeout: 3) { !tab.state.title.isEmpty }
        }
        if Self.looksLikeBotWall(tab.state.title) {
            _ = await waitUntil(timeout: 20, pollIntervalMilliseconds: 200) {
                !Self.looksLikeBotWall(tab.state.title) && !tab.state.isLoading
            }
        }
        if let failure = tab.state.navigationFailure, Self.isNetworkProblem(failure) {
            throw XCTSkip("\(host) is unreachable from this Mac: \(failure.title) (\(failure.domain) \(failure.code))")
        }
        if Self.looksLikeBotWall(tab.state.title) {
            throw XCTSkip("\(host) answered with a bot check or block page (\"\(tab.state.title)\"), not the site")
        }
        if !settled { throw XCTSkip("\(host) didn't finish loading within \(Int(timeout)) s") }
        XCTAssertFalse(tab.state.isCrashed, "\(host): the web content process crashed")
        XCTAssertNil(tab.state.navigationFailure, "\(host): \(tab.state.navigationFailure?.title ?? "")")
    }

    private func openSite(_ site: Site) async throws -> BrowserTabHandle {
        let url = try XCTUnwrap(URL(string: site.address))
        let tab = try browser.openTab(url: url)
        try await waitForRealLoad(of: tab, url: url)
        // Late fonts, images and layout.
        try await Task.sleep(for: .seconds(2))
        return tab
    }

    private func settle(_ seconds: Double = 0.7) async { try? await Task.sleep(for: .milliseconds(Int(seconds * 1000))) }

    // MARK: Measuring

    /// The page card's inner page rectangle in window coordinates.
    private func expectedPageRect(in window: NSWindow) -> NSRect {
        window.contentView?.layoutSubtreeIfNeeded()
        guard let card = driver.findView(identifier: "aere.webContentContainer", in: window) as? WebViewHostContainerView else { return .zero }
        return card.convert(card.cardRect.insetBy(dx: 1, dy: 1), to: nil)
    }

    private struct Viewport {
        var innerWidth = 0.0, innerHeight = 0.0, scrollWidth = 0.0, zoom = 1.0
        var viewWidth = 0.0, viewHeight = 0.0
        var frameOK = false
        var description: String {
            "inner=\(Int(innerWidth))x\(Int(innerHeight)) view=\(Int(viewWidth))x\(Int(viewHeight)) scrollWidth=\(Int(scrollWidth)) frameOK=\(frameOK)"
        }
    }

    private func viewport(of web: WKWebView) async -> Viewport? {
        guard web.window != nil else { return nil }
        web.window?.contentView?.layoutSubtreeIfNeeded()
        let script = "[innerWidth, innerHeight, document.documentElement.scrollWidth, window.visualViewport ? visualViewport.scale : 1]"
        guard let values = (try? await driver.evaluateJavaScript(script, in: web)) as? [Double], values.count == 4 else { return nil }
        var result = Viewport()
        result.innerWidth = values[0]; result.innerHeight = values[1]; result.scrollWidth = values[2]; result.zoom = values[3]
        result.viewWidth = Double(web.bounds.width); result.viewHeight = Double(web.bounds.height)
        if let pane = web.superview, let window = web.window {
            result.frameOK = web.frame == pane.bounds
                && web.convert(web.bounds, to: nil) == expectedPageRect(in: window)
        }
        return result
    }

    /// Waits until the page is laid out for exactly the view it is in, then asserts it (and prints the numbers).
    /// `pane` is true for a Split View pane (its frame is not the whole card).
    @discardableResult
    private func assertFits(_ web: WKWebView, site: Site, state: String, pane: Bool = false,
                            file: StaticString = #filePath, line: UInt = #line) async -> Viewport? {
        var last: Viewport?
        let ok = await waitUntilAsync(timeout: 10) {
            guard let v = await self.viewport(of: web) else { return false }
            last = v
            let widthOK = abs(v.innerWidth - v.viewWidth) <= 1 && abs(v.innerHeight - v.viewHeight) <= 1
            let frame = pane ? (web.frame == web.superview?.bounds) : v.frameOK
            return widthOK && frame
        }
        let v = last ?? Viewport()
        // Sideways overflow, measured after the viewport matched.
        let overflow = v.scrollWidth - v.innerWidth
        render("site=\(site.slug) state=\(state) \(v.description) overflow=\(Int(overflow)) fits=\(ok)")
        XCTAssertTrue(ok, "\(site.slug) [\(state)]: the page is not laid out for its view: \(v.description)", file: file, line: line)
        // A Split View pane can be narrower than a page's own minimum width (Wikipedia's is ~537 px): that sideways
        // scroll is the site's, so panes are judged by viewport and frame only.
        if !site.scrollsSideways, !pane {
            XCTAssertLessThanOrEqual(overflow, 1, "\(site.slug) [\(state)]: the page is wider than its view (\(v.description))", file: file, line: line)
        }
        return last
    }

    // Pixel checks.

    private func bitmap(_ image: NSImage) -> NSBitmapImageRep? {
        guard let tiff = image.tiffRepresentation else { return nil }
        return NSBitmapImageRep(data: tiff)
    }

    /// 24 x 24 luminance fingerprint.
    private func fingerprint(_ image: NSImage) -> [Double] {
        guard let rep = bitmap(image), rep.pixelsWide > 0, rep.pixelsHigh > 0 else { return [] }
        var out: [Double] = []
        for gy in 0..<24 {
            for gx in 0..<24 {
                let x = min(rep.pixelsWide - 1, gx * rep.pixelsWide / 24 + rep.pixelsWide / 48)
                let y = min(rep.pixelsHigh - 1, gy * rep.pixelsHigh / 24 + rep.pixelsHigh / 48)
                if let c = driver.srgbColor(in: rep, x: x, y: y) {
                    out.append(0.299 * Double(c.redComponent) + 0.587 * Double(c.greenComponent) + 0.114 * Double(c.blueComponent))
                }
            }
        }
        return out
    }

    private func difference(_ a: [Double], _ b: [Double]) -> Double {
        guard a.count == b.count, !a.isEmpty else { return 1 }
        return zip(a, b).reduce(0) { $0 + abs($1.0 - $1.1) } / Double(a.count)
    }

    /// Distinct quantised colours in a vertical strip at the image's right edge (`fraction` of its width).
    private func rightStripColours(_ image: NSImage, fraction: Double = 0.06) -> Int {
        guard let rep = bitmap(image), rep.pixelsWide > 8, rep.pixelsHigh > 8 else { return 0 }
        var seen = Set<Int>()
        let x0 = Int(Double(rep.pixelsWide) * (1 - fraction))
        for y in stride(from: 0, to: rep.pixelsHigh, by: max(1, rep.pixelsHigh / 64)) {
            for x in stride(from: x0, to: rep.pixelsWide, by: max(1, (rep.pixelsWide - x0) / 8)) {
                guard let c = driver.srgbColor(in: rep, x: x, y: y) else { continue }
                seen.insert((Int(c.redComponent * 15.99) << 8) | (Int(c.greenComponent * 15.99) << 4) | Int(c.blueComponent * 15.99))
            }
        }
        return seen.count
    }

    /// Fraction of the window's card region (from the composed window bitmap) that isn't the card's dominant colour.
    private func checkPixels(_ web: WKWebView, window: NSWindow, site: Site, state: String, checkRightEdge: Bool = true) async {
        await saveComposedSnapshot(window: window, "render-\(site.slug)-\(state)")
        guard let image = await snapshotImage(of: web, timeout: 8) else {
            XCTFail("\(site.slug) [\(state)]: WebKit produced no snapshot")
            return
        }
        let ink = inkCoverage(of: image)
        let strip = rightStripColours(image)
        render(String(format: "site=%@ state=%@ ink=%.3f colours=%d rightStripColours=%d", site.slug, state, ink.ratio, ink.colours, strip))
        XCTAssertGreaterThan(ink.ratio, site.minimumInk, "\(site.slug) [\(state)]: the page looks blank")
        XCTAssertGreaterThan(ink.colours, 3, "\(site.slug) [\(state)]: the page looks blank (one colour)")
        if checkRightEdge, site.hasRightEdgeContent {
            XCTAssertGreaterThan(strip, 1, "\(site.slug) [\(state)]: the right edge of the page is one flat colour (blank strip?)")
        }
    }

    // MARK: Scroll events

    private func scrollEvent(at point: NSPoint, in window: NSWindow, dy: Int32, phase: Int64) -> NSEvent? {
        guard let cg = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: dy, wheel2: 0, wheel3: 0) else { return nil }
        let screen = window.convertPoint(toScreen: point)
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        cg.location = CGPoint(x: screen.x, y: primaryHeight - screen.y)
        cg.timestamp = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
        cg.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
        cg.setIntegerValueField(.scrollWheelEventPointDeltaAxis1, value: Int64(dy))
        cg.setIntegerValueField(.scrollWheelEventScrollPhase, value: phase)
        cg.setIntegerValueField(.mouseEventWindowUnderMousePointer, value: Int64(window.windowNumber))
        cg.setIntegerValueField(.mouseEventWindowUnderMousePointerThatCanHandleThisEvent, value: Int64(window.windowNumber))
        return NSEvent(cgEvent: cg)
    }

    /// A trackpad-style scroll (fingers up = page moves down) over the web view's centre.
    private func scrollPage(_ web: WKWebView, in window: NSWindow, by delta: Int32, steps: Int = 12) {
        let point = web.convert(NSPoint(x: web.bounds.midX, y: web.bounds.midY), to: nil)
        for (index, phase) in ([1] + Array(repeating: 2, count: steps) + [4]).enumerated() {
            let amount: Int32 = index == 0 || phase == 4 ? 0 : delta
            if let event = scrollEvent(at: point, in: window, dy: amount, phase: Int64(phase)) { window.sendEvent(event) }
        }
    }

    // MARK: Sidebar width drag (real mouse events through the window)

    private func send(_ type: NSEvent.EventType, at point: NSPoint, in root: BrowserRootView) {
        guard let window = root.window else { return }
        window.layoutIfNeeded()
        let location = root.convert(point, to: nil)
        if let event = NSEvent.mouseEvent(with: type, location: location, modifierFlags: [],
                                          timestamp: ProcessInfo.processInfo.systemUptime,
                                          windowNumber: window.windowNumber, context: nil, eventNumber: 1,
                                          clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1) {
            window.sendEvent(event)
        }
    }

    private func dragSidebarHandle(by dx: CGFloat, in root: BrowserRootView) {
        root.layoutSubtreeIfNeeded()
        let frame = root.resizeHandle.frame
        let start = NSPoint(x: frame.midX, y: frame.midY)
        send(.leftMouseDown, at: start, in: root)
        for step in 1...6 { send(.leftMouseDragged, at: NSPoint(x: start.x + dx * CGFloat(step) / 6, y: start.y), in: root) }
        send(.leftMouseUp, at: NSPoint(x: start.x + dx, y: start.y), in: root)
        render("sidebarDrag dx=\(Int(dx)) handle=\(root.resizeHandle.frame) hidden=\(root.resizeHandle.isHiddenOrHasHiddenAncestor) sidebarWidth=\(Int(root.sidebar.frame.width)) saved=\(AereSettings.shared.sidebarWidth)")
    }

    // MARK: Per-site rendering

    private func lightSession() -> NSWindow {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        window.setContentSize(NSSize(width: 1280, height: 820))
        return window
    }

    /// Fonts, images, no error card: what "the page came up" means beyond a title.
    private func checkContent(_ tab: BrowserTabHandle, window: NSWindow, site: Site) async throws {
        XCTAssertNil(driver.findView(identifier: "aere.crashBanner", in: window), "\(site.slug): no crash card")
        XCTAssertNil(driver.findView(identifier: "aere.navigationErrorBanner", in: window), "\(site.slug): no error card")
        let script = """
            (() => {
              const imgs = [...document.images].filter(i => { const r = i.getBoundingClientRect();
                return r.width > 24 && r.height > 24 && r.bottom > 0 && r.top < innerHeight && r.right > 0 && r.left < innerWidth
                  && getComputedStyle(i).visibility !== 'hidden' && getComputedStyle(i).display !== 'none' && i.currentSrc; }).slice(0, 6);
              return { fonts: document.fonts.status, faces: document.fonts.size, images: imgs.length,
                       decoded: imgs.filter(i => i.complete && i.naturalWidth > 0).length,
                       dark: matchMedia('(prefers-color-scheme: dark)').matches };
            })()
            """
        let web = try webView(of: tab)
        _ = await waitUntilAsync(timeout: 6) {
            ((try? await self.driver.evaluateJavaScript("document.fonts.status", in: web)) as? String) == "loaded"
        }
        let result = try await driver.evaluateJavaScript(script, in: web) as? [String: Any]
        let fonts = result?["fonts"] as? String ?? "?"
        let images = (result?["images"] as? Int) ?? 0, decoded = (result?["decoded"] as? Int) ?? 0
        render("site=\(site.slug) state=content fonts=\(fonts) faces=\(result?["faces"] ?? "?") images=\(images) decoded=\(decoded)")
        XCTAssertEqual(fonts, "loaded", "\(site.slug): web fonts finished loading")
        if images > 0 { XCTAssertEqual(decoded, images, "\(site.slug): every visible image decoded") }
    }

    private func checkScroll(_ tab: BrowserTabHandle, window: NSWindow, site: Site) async throws {
        let web = try webView(of: tab)
        let canScroll = (try await driver.evaluateJavaScript("document.documentElement.scrollHeight - innerHeight", in: web) as? Double) ?? 0
        guard canScroll > 200 else {
            render("site=\(site.slug) state=scroll skipped=page-does-not-scroll(\(Int(canScroll)))")
            return
        }
        guard let before = await snapshotImage(of: web, timeout: 8) else { return XCTFail("\(site.slug): no snapshot before scrolling") }
        let top = (try await driver.evaluateJavaScript("scrollY", in: web) as? Double) ?? 0
        scrollPage(web, in: window, by: -40)
        let moved = await waitUntilAsync(timeout: 6) {
            ((try? await self.driver.evaluateJavaScript("scrollY", in: web) as? Double) ?? 0) > top + 20
        }
        let after = (try await driver.evaluateJavaScript("scrollY", in: web) as? Double) ?? 0
        try await Task.sleep(for: .milliseconds(500))
        let image = await snapshotImage(of: web, timeout: 8)
        let changed = image.map { difference(fingerprint(before), fingerprint($0)) } ?? 0
        render(String(format: "site=%@ state=scroll scrollY=%.0f->%.0f snapshotDiff=%.4f", site.slug, top, after, changed))
        XCTAssertTrue(moved, "\(site.slug): real scroll-wheel events moved the page (scrollY \(top) -> \(after))")
        XCTAssertGreaterThan(changed, 0.003, "\(site.slug): the page's pixels changed after scrolling")
        await saveComposedSnapshot(window: window, "render-\(site.slug)-scrolled")
        _ = try await driver.evaluateJavaScript("scrollTo(0, 0); 0", in: web)
    }

    /// The whole run for one site: normal, content, scroll, then every layout change.
    private func checkSite(_ site: Site) async throws {
        let window = lightSession()
        let browser = try browser
        let root = browser.rootView
        let tab = try await openSite(site)
        let web = try webView(of: tab)
        render("site=\(site.slug) title=\"\(tab.state.title.prefix(60))\" url=\(tab.state.url?.absoluteString.prefix(80) ?? "")")

        // 1. As loaded.
        await assertFits(web, site: site, state: "normal")
        await checkPixels(web, window: window, site: site, state: "normal")
        try await checkContent(tab, window: window, site: site)
        try await checkScroll(tab, window: window, site: site)

        // 2. The real animated collapse and expand (what the app does for ⌘S).
        root.setSidebarCollapsed(true, animated: true)
        await settle()
        await assertFits(web, site: site, state: "collapsed")
        await checkPixels(web, window: window, site: site, state: "collapsed")
        root.setSidebarCollapsed(false, animated: true)
        await settle()
        await assertFits(web, site: site, state: "expanded")
        await checkPixels(web, window: window, site: site, state: "expanded")

        // 3. Window resize smaller, larger, and a collapse in between.
        window.setContentSize(NSSize(width: 900, height: 640))
        await assertFits(web, site: site, state: "window-small")
        await checkPixels(web, window: window, site: site, state: "resized-small")
        root.setSidebarCollapsed(true, animated: true)
        await settle()
        window.setContentSize(NSSize(width: 1500, height: 900))
        await assertFits(web, site: site, state: "collapsed-then-large")
        await checkPixels(web, window: window, site: site, state: "resized-large")
        root.setSidebarCollapsed(false, animated: true)
        await settle()
        await assertFits(web, site: site, state: "expanded-after-resize")

        // 4. A dragged sidebar width (the real handle), wider then narrower.
        dragSidebarHandle(by: 120, in: root)
        await settle(0.4)
        await assertFits(web, site: site, state: "sidebar-wider")
        await checkPixels(web, window: window, site: site, state: "sidebar-wider")
        dragSidebarHandle(by: -200, in: root)
        await settle(0.4)
        await assertFits(web, site: site, state: "sidebar-narrower")

        // 5. Collapsed (not animated) and back.
        root.setSidebarCollapsed(true, animated: false)
        await settle()
        await assertFits(web, site: site, state: "collapsed-instant")
        await checkPixels(web, window: window, site: site, state: "collapsed-instant")
        root.setSidebarCollapsed(false, animated: false)
        await settle()
        await assertFits(web, site: site, state: "expanded-again")

        // 6. A Space switch away and back (the tab's web view leaves the card and returns).
        let home = browser.currentSpace
        let other = try workspace.createSpace(name: "Render QA", theme: .green)
        browser.switchToSpace(other.id)
        await settle(0.5)
        browser.switchToSpace(home.id)
        browser.selectTab(id: tab.id)
        await settle()
        let back = try webView(of: tab)
        await assertFits(back, site: site, state: "space-round-trip")
        await checkPixels(back, window: window, site: site, state: "space-back")
    }

    func testGitHubRendersInEveryLayoutState() async throws { try await checkSite(Self.github) }
    func testGoogleSearchRendersInEveryLayoutState() async throws { try await checkSite(Self.google) }
    func testWikipediaRendersInEveryLayoutState() async throws { try await checkSite(Self.wikipedia) }
    func testAppleRendersInEveryLayoutState() async throws { try await checkSite(Self.apple) }
    func testAppleDeveloperDocsRenderInEveryLayoutState() async throws { try await checkSite(Self.appleDocs) }
    func testBBCNewsRendersInEveryLayoutState() async throws { try await checkSite(Self.bbc) }
    func testYouTubeRendersInEveryLayoutState() async throws { try await checkSite(Self.youtube) }
    func testTheVergeRendersInEveryLayoutState() async throws { try await checkSite(Self.verge) }
    func testRedditRendersInEveryLayoutState() async throws { try await checkSite(Self.reddit) }
    func testStackOverflowRendersInEveryLayoutState() async throws { try await checkSite(Self.stackOverflow) }
    func testOpenStreetMapRendersInEveryLayoutState() async throws { try await checkSite(Self.openStreetMap) }
    func testWebGLRendersInEveryLayoutState() async throws { try await checkSite(Self.webgl) }

    // MARK: Split View with two real sites

    private func checkSplit(_ first: Site, _ second: Site) async throws {
        let window = lightSession()
        let browser = try browser
        let root = browser.rootView
        let tabA = try await openSite(first)
        let tabB = try await openSite(second)
        browser.selectTab(id: tabA.id)
        XCTAssertTrue(browser.addToSplit(tabB.id), "Split View takes the second site")
        await settle(1.0)
        let webA = try webView(of: tabA), webB = try webView(of: tabB)
        func panes(_ state: String) async {
            await assertFits(webA, site: first, state: "split-\(state)", pane: true)
            await assertFits(webB, site: second, state: "split-\(state)", pane: true)
            // The two panes together fill the card.
            let a = webA.convert(webA.bounds, to: nil), b = webB.convert(webB.bounds, to: nil)
            let union = a.union(b)
            let card = expectedPageRect(in: window)
            render(String(format: "site=%@+%@ state=split-%@ union=%.0fx%.0f card=%.0fx%.0f", first.slug, second.slug, state,
                          union.width, union.height, card.width, card.height))
            XCTAssertEqual(union.width, card.width, accuracy: 6, "split \(state): the panes span the card's width")
            // Each pane has a 28 pt header (SplitPaneView.headerHeight) above its page.
            XCTAssertEqual(union.height, card.height - 28, accuracy: 6, "split \(state): the panes span the card's height below the pane headers")
        }
        await panes("initial")
        await saveComposedSnapshot(window: window, "render-split-\(first.slug)-\(second.slug)-initial")
        for web in [webA, webB] {
            if let image = await snapshotImage(of: web, timeout: 8) {
                let ink = inkCoverage(of: image)
                XCTAssertGreaterThan(ink.ratio, 0.005, "a split pane looks blank")
                render(String(format: "state=split-pane ink=%.3f colours=%d", ink.ratio, ink.colours))
            }
        }
        root.setSidebarCollapsed(true, animated: true)
        await settle()
        await panes("collapsed")
        await saveComposedSnapshot(window: window, "render-split-\(first.slug)-\(second.slug)-collapsed")
        window.setContentSize(NSSize(width: 1000, height: 700))
        await panes("resized")
        await saveComposedSnapshot(window: window, "render-split-\(first.slug)-\(second.slug)-resized")
        root.setSidebarCollapsed(false, animated: true)
        await settle()
        await panes("expanded")
        browser.unsplitCurrent()
        await settle()
        browser.selectTab(id: tabA.id)
        await assertFits(try webView(of: tabA), site: first, state: "after-unsplit")
    }

    func testTwoRealSitesInSplitViewFillTheirPanes() async throws {
        try await checkSplit(Self.wikipedia, Self.github)
    }

    // MARK: Light and Dark

    private func checkAppearance(_ site: Site, dark: Bool) async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", dark ? "Dark" : "Light"])
        window.setContentSize(NSSize(width: 1200, height: 800))
        let tab = try await openSite(site)
        let web = try webView(of: tab)
        let reported = try await driver.evaluateJavaScript(
            "[matchMedia('(prefers-color-scheme: dark)').matches, matchMedia('(prefers-color-scheme: light)').matches]", in: web) as? [Bool]
        render("site=\(site.slug) state=appearance-\(dark ? "dark" : "light") prefersDark=\(reported?.first ?? false) prefersLight=\(reported?.last ?? false)")
        XCTAssertEqual(reported?.first, dark, "\(site.slug): prefers-color-scheme: dark is \(dark) in \(dark ? "Dark" : "Light") appearance")
        XCTAssertEqual(reported?.last, !dark)
        await assertFits(web, site: site, state: dark ? "dark" : "light")
        await checkPixels(web, window: window, site: site, state: dark ? "dark" : "light")
        let collapseRoot = try browser.rootView
        collapseRoot.setSidebarCollapsed(true, animated: true)
        await settle()
        await assertFits(web, site: site, state: dark ? "dark-collapsed" : "light-collapsed")
    }

    func testGitHubFollowsLightAppearance() async throws { try await checkAppearance(Self.github, dark: false) }
    func testGitHubFollowsDarkAppearance() async throws { try await checkAppearance(Self.github, dark: true) }
    func testWikipediaFollowsDarkAppearance() async throws { try await checkAppearance(Self.wikipedia, dark: true) }
    func testAppleDocsFollowDarkAppearance() async throws { try await checkAppearance(Self.appleDocs, dark: true) }
}
