@testable import Aere_Browser
import AppKit
import Foundation
import MediaPlayer
import ObjectiveC
import WebKit
import XCTest

/// (M10) Real-site QA: the browser used like a person uses it, on public websites. **Opt-in and read-only.**
///
///     TEST_RUNNER_AERE_REAL_SITES=1 xcodebuild test … -only-testing:"Aere BrowserE2ETests/RealSitesE2ETests"
///
/// Without `AERE_REAL_SITES=1` every test skips, so the default suite never touches the internet.
///
/// Rules these tests keep: no sign-ins or accounts, no forms other than a site's own search box (generic queries
/// such as "WebKit"), no cookie-banner consent (pages are read as they come), no purchases or downloads, one or
/// two page loads per site per test, and only the test host's isolated profile (nothing of the owner's is read).
/// A site that can't be reached or puts up a bot check is skipped with the reason — that is not an app failure.
/// Snapshots go to /tmp/aere-e2e-snapshots/m10-*.png; timings are printed as `M10-METRIC` lines.
@MainActor
final class RealSitesE2ETests: AereE2ETestCase {
    // (Test speed) Fixed sleeps kept: opt-in real-site runs wait for real pages' late loads (docs/features/test-sleeps.md).
    override func setUpWithError() throws {
        try super.setUpWithError()
        try XCTSkipUnless(ProcessInfo.processInfo.environment["AERE_REAL_SITES"] == "1",
                          "Real-site QA is opt-in: set TEST_RUNNER_AERE_REAL_SITES=1 (loads public websites)")
    }

    // MARK: Loading real pages

    private struct Loaded {
        let tab: BrowserTabHandle
        let seconds: Double
    }

    /// Network trouble on this Mac (not the app's fault): the test skips.
    private static func isNetworkProblem(_ failure: NavigationFailure) -> Bool {
        guard failure.domain == NSURLErrorDomain else { return false }
        return [NSURLErrorNotConnectedToInternet, NSURLErrorNetworkConnectionLost, NSURLErrorCannotFindHost,
                NSURLErrorCannotConnectToHost, NSURLErrorDNSLookupFailed, NSURLErrorTimedOut,
                NSURLErrorInternationalRoamingOff, NSURLErrorDataNotAllowed].contains(failure.code)
    }

    /// A bot check or block page instead of the site.
    private static func looksLikeBotWall(_ title: String) -> Bool {
        let lower = title.lowercased()
        return ["just a moment", "attention required", "access denied", "are you a robot", "verify you are human",
                "unusual traffic", "request blocked", "403 forbidden", "too many requests"].contains { lower.contains($0) }
    }

    /// Waits until the tab settles (loaded with a title, failed or crashed). Skips on network trouble, bot
    /// checks and sites that never finish; fails on crashes and other errors.
    private func waitForRealLoad(of tab: BrowserTabHandle, url: URL, timeout: TimeInterval = 45) async throws {
        let host = url.host() ?? url.absoluteString
        // Settled = loaded (after the load was seen running, or with a title), failed or crashed. Some pages
        // have no <title> at all (get.webgl.org), so a title can't be required.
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
        // Bot checks such as "Just a moment…" solve themselves in a real browser after a few seconds.
        if Self.looksLikeBotWall(tab.state.title) {
            _ = await waitUntil(timeout: 20, pollIntervalMilliseconds: 200) {
                !Self.looksLikeBotWall(tab.state.title) && !tab.state.isLoading
            }
        }
        if let failure = tab.state.navigationFailure, Self.isNetworkProblem(failure) {
            throw XCTSkip("\(host) is unreachable from this Mac: \(failure.title) (\(failure.domain) \(failure.code))")
        }
        if Self.looksLikeBotWall(tab.state.title) {
            throw XCTSkip("\(host) answered with a bot check (\"\(tab.state.title)\"), not the site")
        }
        if !settled {
            throw XCTSkip("\(host) didn't finish loading within \(Int(timeout)) s")
        }
        XCTAssertFalse(tab.state.isCrashed, "\(host): the web content process crashed")
        XCTAssertNil(tab.state.navigationFailure, "\(host): \(tab.state.navigationFailure?.title ?? "")")
    }

    private func openRealSite(_ address: String, timeout: TimeInterval = 45) async throws -> Loaded {
        let url = try XCTUnwrap(URL(string: address))
        let start = Date()
        let tab = try browser.openTab(url: url)
        try await waitForRealLoad(of: tab, url: url, timeout: timeout)
        return Loaded(tab: tab, seconds: Date().timeIntervalSince(start))
    }

    private func metric(_ text: String) { print("M10-METRIC \(text)") }

    private func lightSession(_ arguments: [String] = [], environment: [String: String] = [:],
                              storageID: UUID? = nil) -> NSWindow {
        relaunchSession(storageID: storageID, arguments: ["-AppleInterfaceStyle", "Light"] + arguments,
                        environment: environment)
    }

    // MARK: 2. Typing like a user

    /// Settings → DuckDuckGo, then ⌘T, real key presses "WebKit", Return: the search runs on DuckDuckGo.
    func testCommandBarSearchUsesTheEngineChosenInSettings() async throws {
        // No test override: the chosen engine decides (the override would keep searches on the fixture server).
        let window = lightSession(environment: ["AERE_SEARCH_URL_TEMPLATE": "none"])
        let browser = try browser
        let pane = AereSettingsPaneView(frame: NSRect(x: 0, y: 0, width: 480, height: AereSettingsPaneView.height))
        let settingsWindow = NSWindow(contentRect: pane.frame, styleMask: [.titled], backing: .buffered, defer: false)
        settingsWindow.isReleasedWhenClosed = false
        settingsWindow.animationBehavior = .none
        settingsWindow.contentView = pane
        settingsWindow.orderBack(nil)
        defer { settingsWindow.orderOut(nil) }
        try choose("aere.settings.searchEngine.duckDuckGo", inPicker: "aere.settings.searchEngine", in: settingsWindow)
        XCTAssertEqual(AereSettings.shared.searchEngine, .duckDuckGo)

        XCTAssertTrue(driver.sendKeyEquivalent(characters: "t", modifierFlags: .command, in: window))
        let panel = try XCTUnwrap(commandBarPanel())
        driver.typeKeys("WebKit", in: panel)
        let input = try XCTUnwrap(driver.findView(identifier: "aere.commandBarInput", in: panel) as? NSTextField)
        XCTAssertEqual(input.stringValue, "WebKit", "Key presses reach the Command Bar field")
        let first = try XCTUnwrap(browser.commandBar.suggestions.first)
        XCTAssertEqual(first.kind, .search)
        XCTAssertEqual(first.subtitle, "Search duckduckgo.com")
        let start = Date()
        driver.pressReturn(in: panel)
        let tab = try XCTUnwrap(browser.selectedTab)
        let url = try XCTUnwrap(tab.state.url ?? URL(string: "about:blank"))
        try await waitForRealLoad(of: tab, url: url)
        let landed = try XCTUnwrap(tab.state.url)
        XCTAssertEqual(landed.host(), "duckduckgo.com")
        XCTAssertEqual(URLComponents(url: landed, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "q" }?.value,
                       "WebKit")
        XCTAssertTrue(tab.state.title.localizedCaseInsensitiveContains("WebKit"), "Result page title: \(tab.state.title)")
        try await Task.sleep(for: .seconds(1))
        await saveComposedSnapshot(window: window, "m10-commandbar-ddg-search")
        metric(String(format: "commandbar_search_ddg_s=%.2f", Date().timeIntervalSince(start)))
    }

    /// Typos and near-misses typed with real keys into ⌘L: each resolves to something sensible.
    func testTypedAddressesWithTyposResolveSensibly() async throws {
        let window = lightSession()
        let browser = try browser

        func type(_ text: String, newTab: Bool = false) throws -> BrowserTabHandle? {
            driver.sendKeyEquivalent(characters: newTab ? "t" : "l", modifierFlags: .command, in: window)
            let panel = try XCTUnwrap(commandBarPanel(), "The Command Bar opens")
            let input = try XCTUnwrap(driver.findView(identifier: "aere.commandBarInput", in: panel) as? NSTextField)
            input.currentEditor()?.selectAll(nil)
            driver.typeKeys(text, in: panel)
            XCTAssertEqual(input.stringValue, text)
            driver.pressReturn(in: panel)
            return browser.selectedTab
        }

        // A comma instead of a dot: searched (the test search engine is the local fixture).
        let tab = try XCTUnwrap(try type("wikipedia,org", newTab: true))
        let searched = await waitUntil(timeout: 10) { tab.state.title == "Search: wikipedia,org" && !tab.state.isLoading }
        XCTAssertTrue(searched, "A typo that isn't an address is searched")
        XCTAssertEqual(tab.state.url?.query()?.removingPercentEncoding, "q=wikipedia,org")

        // A missing colon in the scheme: searched, never sent somewhere odd.
        _ = try type("https//en.wikipedia.org")
        let searchedScheme = await waitUntil(timeout: 10) { tab.state.url?.path() == "/search" && !tab.state.isLoading &&
            tab.state.url?.query()?.contains("en.wikipedia.org") == true }
        XCTAssertTrue(searchedScheme, "\(tab.state.url?.absoluteString ?? "nil")")

        // A misspelt scheme: the tab explains it can't open it (no crash, no external app).
        _ = try type("htps://en.wikipedia.org")
        let explained = await waitUntil(timeout: 10) { tab.state.navigationFailure != nil }
        XCTAssertTrue(explained, "A misspelt scheme shows the error card")
        XCTAssertEqual(tab.state.navigationFailure?.title, "Can't open this link")
        XCTAssertNotNil(driver.findView(identifier: "aere.navigationErrorBanner", in: window))

        // A host that doesn't exist (the reserved .invalid TLD, so nothing real is contacted): "Can't find".
        _ = try type("wikipedia.invalid")
        let notFound = await waitUntil(timeout: 20) {
            tab.state.navigationFailure?.title.hasPrefix("Can't find") == true
                || tab.state.navigationFailure?.title.hasPrefix("Can't reach") == true
        }
        XCTAssertTrue(notFound, "Unknown host: \(tab.state.navigationFailure?.title ?? "nil")")
        await saveComposedSnapshot(window: window, "m10-typo-unknown-host")
        XCTAssertNotNil(driver.findView(identifier: "aere.navigationErrorRetryButton", in: window))

        // Upper case and a trailing space: still the address.
        let start = Date()
        _ = try type("EN.WIKIPEDIA.ORG/wiki/WebKit ")
        try await waitForRealLoad(of: tab, url: URL(string: "https://en.wikipedia.org/wiki/WebKit")!)
        XCTAssertEqual(tab.state.url?.host(), "en.wikipedia.org")
        XCTAssertTrue(tab.state.title.contains("WebKit"), tab.state.title)
        XCTAssertNil(driver.findView(identifier: "aere.navigationErrorBanner", in: window), "The error card goes away")
        metric(String(format: "typed_upper_case_wikipedia_s=%.2f", Date().timeIntervalSince(start)))
    }

    /// Focus a site's own search box with a real click, type with real key presses, press Return.
    private func searchOnSite(_ address: String, boxes: String, query: String, slug: String,
                              expectHost: String) async throws {
        let window = lightSession()
        let loaded = try await openRealSite(address)
        let tab = loaded.tab
        let web = try webView(of: tab)
        try await Task.sleep(for: .seconds(1))
        window.makeFirstResponder(web)
        var clicked = try await clickElement(boxes, in: web)
        if !clicked {
            // Narrow layouts fold the box behind a search button.
            _ = try await clickElement("a.search-toggle, button.search-toggle, #p-search a, [aria-label='Search']", in: web)
            try await Task.sleep(for: .milliseconds(600))
            clicked = try await clickElement(boxes, in: web)
        }
        guard clicked else { throw XCTSkip("\(slug): no visible search box to click (layout changed?)") }
        let focused = await waitUntilAsync(timeout: 3) {
            ((try? await self.js("document.activeElement && document.activeElement.matches('\(boxes)')", in: tab)) as? Bool) == true
        }
        XCTAssertTrue(focused, "\(slug): the click focuses the search box")
        driver.typeKeys(query, in: window)
        let typed = await waitUntilAsync(timeout: 3) {
            ((try? await self.js("document.activeElement.value", in: tab)) as? String) == query
        }
        let value = (try? await js("document.activeElement.value", in: tab)) as? String
        XCTAssertTrue(typed, "\(slug): key presses reach the page's field (value: \(value ?? "nil"))")
        await saveComposedSnapshot(window: window, "m10-\(slug)-typed")
        let before = tab.state.url
        let start = Date()
        driver.pressReturn(in: window)
        let navigated = await waitUntil(timeout: 30) { tab.state.url != before && !tab.state.isLoading }
        XCTAssertTrue(navigated, "\(slug): Return submits the search")
        try await waitForRealLoad(of: tab, url: tab.state.url ?? before!)
        XCTAssertEqual(tab.state.url?.host(), expectHost)
        XCTAssertTrue((tab.state.title + " " + (tab.state.url?.absoluteString ?? "")).localizedCaseInsensitiveContains(query),
                      "\(slug): the results are for \(query): \(tab.state.title)")
        try await Task.sleep(for: .seconds(1))
        await saveComposedSnapshot(window: window, "m10-\(slug)-results")
        metric(String(format: "%@_search_s=%.2f url=%@", slug, Date().timeIntervalSince(start), tab.state.url?.absoluteString ?? ""))
    }

    func testTypingIntoDuckDuckGoSearchBox() async throws {
        try await searchOnSite("https://duckduckgo.com/",
                               boxes: "input[name=q], textarea[name=q]",
                               query: "macOS", slug: "duckduckgo-search", expectHost: "duckduckgo.com")
    }

    // MARK: 3. Navigation

    /// Follow a link with a real click, then ⌘[ ⌘] ⌘R.
    func testWikipediaLinkBackForwardAndReload() async throws {
        let window = lightSession()
        let loaded = try await openRealSite("https://en.wikipedia.org/wiki/WebKit")
        let tab = loaded.tab
        let web = try webView(of: tab)
        let firstTitle = tab.state.title
        // The first link in the article's prose to another article (Wikipedia writes absolute or ./ hrefs).
        let link = "[data-aere-target]"
        let target = try await js("""
            (() => { for (const a of document.querySelectorAll('#mw-content-text p a[href]')) {
                       const u = new URL(a.href, location.href);
                       if (u.host === location.host && u.pathname.startsWith('/wiki/') && !u.pathname.slice(6).includes(':')
                           && u.pathname !== location.pathname) { a.setAttribute('data-aere-target', '1'); return u.pathname; } }
                     return null; })()
            """, in: tab) as? String
        XCTAssertNotNil(target, "An article link")
        // Wikipedia's donation banner comes in late and pushes the article down by 600 pt: click once the link stays put.
        var place = "", since = Date()
        let settled = await waitUntilAsync(timeout: 15) {
            let now = ((try? await self.js("String(document.querySelector('\(link)').getBoundingClientRect().top + scrollY)", in: tab)) as? String) ?? ""
            if now != place || now.isEmpty { (place, since) = (now, Date()) }
            return Date().timeIntervalSince(since) > 1.5
        }
        XCTAssertTrue(settled, "The article stops moving")
        let clickedLink = try await clickElement(link, in: web)
        XCTAssertTrue(clickedLink, "Clicked an article link")
        let followed = await waitUntil(timeout: 30) { tab.state.url?.path() != "/wiki/WebKit" && !tab.state.isLoading &&
            tab.state.title != firstTitle }
        XCTAssertTrue(followed, "A real click follows the link (now \(tab.state.url?.absoluteString ?? "nil"))")
        let secondTitle = tab.state.title
        XCTAssertEqual(tab.state.url?.path().removingPercentEncoding, target?.removingPercentEncoding)
        XCTAssertTrue(tab.state.canGoBack)

        XCTAssertTrue(driver.sendKeyEquivalent(characters: "[", modifierFlags: .command, in: window))
        let back = await waitUntil(timeout: 20) { tab.state.title == firstTitle && !tab.state.isLoading }
        XCTAssertTrue(back, "⌘[ goes back")
        XCTAssertTrue(tab.state.canGoForward)
        XCTAssertTrue(driver.sendKeyEquivalent(characters: "]", modifierFlags: .command, in: window))
        let forward = await waitUntil(timeout: 20) { tab.state.title == secondTitle && !tab.state.isLoading }
        XCTAssertTrue(forward, "⌘] goes forward")

        _ = try await js("window.__aereMarker = 1; 0", in: tab)
        XCTAssertTrue(driver.sendKeyEquivalent(characters: "r", modifierFlags: .command, in: window))
        let reloaded = await waitUntilAsync(timeout: 30) {
            guard !tab.state.isLoading else { return false }
            return ((try? await self.js("window.__aereMarker === undefined", in: tab)) as? Bool) == true
        }
        XCTAssertTrue(reloaded, "⌘R reloads the page")
        XCTAssertEqual(tab.state.title, secondTitle)
        XCTAssertNil(driver.findView(identifier: "aere.navigationErrorBanner", in: window))
    }

    /// ⇧-click a link: Peek opens on the real page; Expand keeps the live page (no reload).
    func testPeekARealLinkAndExpandIt() async throws {
        let window = lightSession()
        let browser = try browser
        let loaded = try await openRealSite("https://developer.mozilla.org/en-US/docs/Web/HTML")
        let web = try webView(of: loaded.tab)
        let link = "main a[href^='/en-US/docs/Web/HTML/']"
        let shiftClicked = try await clickElement(link, in: web, modifiers: .shift)
        XCTAssertTrue(shiftClicked, "⇧-clicked a link")
        let opened = await waitUntil(timeout: 5) { browser.peek != nil }
        XCTAssertTrue(opened, "⇧-click opens Fold")
        let peek = try XCTUnwrap(browser.peek)
        try await waitForRealLoad(of: peek.tab, url: peek.tab.state.url ?? URL(string: "https://developer.mozilla.org")!)
        XCTAssertEqual(peek.tab.state.url?.host(), "developer.mozilla.org")
        XCTAssertEqual(loaded.tab.state.url?.path(), "/en-US/docs/Web/HTML", "The page behind stays")
        try await Task.sleep(for: .seconds(1))
        await saveComposedSnapshot(window: window, "m10-peek-mdn")
        _ = try await js("window.__aerePeekMarker = 'kept'; 0", in: peek.tab)
        let peekTab = peek.tab
        XCTAssertTrue(driver.pressElement(identifier: "aere.peekExpandButton", in: window))
        let expanded = await waitUntil { browser.peek == nil && browser.selectedTabID == peekTab.id }
        XCTAssertTrue(expanded, "Expand makes the peeked page a tab")
        let marker = try await js("window.__aerePeekMarker", in: peekTab) as? String
        XCTAssertEqual(marker, "kept", "Expanding doesn't reload the page")
    }

    /// ⌘F on a long article, ⌘= / ⌘− / ⌘0, then ⇧⌘R Reader. Guards lessons: #94.
    func testFindZoomAndReaderOnALongArticle() async throws {
        let window = lightSession()
        let browser = try browser
        let loaded = try await openRealSite("https://en.wikipedia.org/wiki/World_Wide_Web")
        let tab = loaded.tab

        XCTAssertTrue(driver.sendKeyEquivalent(characters: "f", modifierFlags: .command, in: window))
        XCTAssertTrue(browser.isFindBarVisible)
        driver.typeKeys("browser", in: window)
        let input = try textField("aere.findInput", in: window)
        XCTAssertEqual(input.stringValue, "browser", "Key presses reach the find field")
        let counted = await waitUntil(timeout: 10) {
            let label = (self.driver.findView(identifier: "aere.findMatchLabel", in: window) as? NSTextField)?.stringValue ?? ""
            return label.hasPrefix("1 of ")
        }
        let label = (driver.findView(identifier: "aere.findMatchLabel", in: window) as? NSTextField)?.stringValue ?? ""
        XCTAssertTrue(counted, "Matches counted: \(label)")
        let total = Int(label.components(separatedBy: " of ").last ?? "") ?? 0
        XCTAssertGreaterThan(total, 10, "A long article has many matches")
        XCTAssertTrue(driver.pressElement(identifier: "aere.findNextButton", in: window))
        let stepped = await waitUntil(timeout: 5) {
            (self.driver.findView(identifier: "aere.findMatchLabel", in: window) as? NSTextField)?.stringValue.hasPrefix("2 of ") == true
        }
        XCTAssertTrue(stepped)
        await saveComposedSnapshot(window: window, "m10-find-wikipedia")
        driver.pressKey("\u{1b}", keyCode: 53, in: window)
        XCTAssertFalse(browser.isFindBarVisible, "Esc closes the find bar")
        metric("find_matches_world_wide_web=\(total)")

        let baseWidth = try await js("document.documentElement.clientWidth", in: tab) as? Int ?? 0
        XCTAssertTrue(driver.sendKeyEquivalent(characters: "=", modifierFlags: .command, in: window))
        XCTAssertEqual(tab.pageZoom, 1.1, accuracy: 0.001)
        let narrower = await waitUntilAsync(timeout: 5) {
            ((try? await self.js("document.documentElement.clientWidth", in: tab)) as? Int ?? baseWidth) < baseWidth
        }
        XCTAssertTrue(narrower, "Zooming in reflows the page")
        XCTAssertTrue(driver.sendKeyEquivalent(characters: "-", modifierFlags: .command, in: window))
        XCTAssertTrue(driver.sendKeyEquivalent(characters: "-", modifierFlags: .command, in: window))
        XCTAssertEqual(tab.pageZoom, 0.9, accuracy: 0.001)
        XCTAssertTrue(driver.sendKeyEquivalent(characters: "0", modifierFlags: .command, in: window))
        XCTAssertEqual(tab.pageZoom, 1, accuracy: 0.001)

        let available = await waitUntil(timeout: 10) { tab.state.isReaderAvailable }
        XCTAssertTrue(available, "A Wikipedia article offers Reader")
        XCTAssertTrue(driver.sendKeyEquivalent(characters: "R", modifierFlags: [.command, .shift], in: window))
        let reader = await waitUntil(timeout: 10) { self.driver.findView(identifier: "aere.readerOverlay", in: window) != nil }
        XCTAssertTrue(reader, "⇧⌘R shows Reader")
        let readerText = driver.findView(identifier: "aere.readerText", in: window)
        let body = (readerText as? NSTextView)?.string ?? (readerText?.accessibilityValue() as? String) ?? ""
        XCTAssertTrue(body.contains("World Wide Web") || body.contains("web"), "Reader shows the article (\(body.prefix(80)))")
        XCTAssertGreaterThan(body.count, 2000, "Reader keeps the article body")
        await saveComposedSnapshot(window: window, "m10-reader-wikipedia")
        metric("reader_characters_world_wide_web=\(body.count)")
        driver.pressKey("\u{1b}", keyCode: 53, in: window)
        XCTAssertNil(driver.findView(identifier: "aere.readerOverlay", in: window))
    }

    // MARK: 4. Media

    /// Mutes the page's audio at the WebKit level before anything plays, so a real video is never heard on this
    /// Mac's speakers (private `_setPageMuted:`; if it isn't there the DOM `muted` fallback below still applies).
    @discardableResult
    private static func mutePage(_ web: WKWebView) -> Bool {
        let selector = NSSelectorFromString("_setPageMuted:")
        guard web.responds(to: selector), let method = class_getInstanceMethod(type(of: web), selector) else { return false }
        typealias Setter = @convention(c) (AnyObject, Selector, UInt) -> Void
        unsafeBitCast(method_getImplementation(method), to: Setter.self)(web, selector, 1)  // _WKMediaAudioMuted
        return true
    }

    /// A public YouTube video (page audio muted): Now Playing and the sidebar mini-player pick it up, Picture in
    /// Picture is offered, and the mini-player's pause reaches the real player. Ads are not judged. Guards lessons: #432.
    func testPublicVideoReachesNowPlayingAndTheMiniPlayer() async throws {
        let window = lightSession()
        let browser = try browser
        let app = AereAppController.shared
        let url = URL(string: "https://www.youtube.com/watch?v=aqz-KE-bpKQ")!
        let start = Date()
        let tab = browser.openTab(url: url)
        let woke = await waitUntil(timeout: 5) { tab.isLoaded }
        XCTAssertTrue(woke)
        let pageMuted = Self.mutePage(try webView(of: tab))
        try await waitForRealLoad(of: tab, url: url)
        let loadSeconds = Date().timeIntervalSince(start)
        let web = try webView(of: tab)
        let muteAll = "document.querySelectorAll('video').forEach(v => { v.muted = true; v.volume = 0 }); 0"
        // Only without the page mute: a video muted in the DOM is silent, and WebKit pauses a silent video as soon as
        // its page is hidden (here: when the next tab opens), so the mini-player's button would then *start* it
        // (the cause of this test's flakiness; the page mute keeps the element audible to WebKit).
        if !pageMuted { _ = try? await js(muteAll, in: tab) }
        var playing = await waitUntil(timeout: 12) { tab.state.media?.isPlaying == true }
        var clicked = false
        if !playing {
            // Autoplay held back: a real click on the player's play button, as a person would.
            clicked = try await clickElement(".ytp-large-play-button, .ytp-play-button, #movie_player video", in: web)
            playing = await waitUntil(timeout: 15) { tab.state.media?.isPlaying == true }
        }
        if !pageMuted { _ = try? await js(muteAll, in: tab) }
        await saveComposedSnapshot(window: window, "m10-youtube-watch")
        guard playing else {
            throw XCTSkip("The video didn't start (site autoplay/consent behaviour; clicked: \(clicked)): " +
                          "media=\(String(describing: tab.state.media)) title=\(tab.state.title)")
        }
        XCTAssertEqual(tab.state.media?.hasVideo, true)
        let nowPlaying = await waitUntil(timeout: 10) { app.nowPlaying.activeTab?.id == tab.id }
        XCTAssertTrue(nowPlaying, "Now Playing follows the video tab")
        let sink = try XCTUnwrap(app.nowPlaying.sink as? RecordingNowPlayingSink)
        let titled = await waitUntil(timeout: 10) { !((sink.nowPlayingInfo?[MPMediaItemPropertyTitle] as? String) ?? "").isEmpty }
        let info = sink.nowPlayingInfo ?? [:]
        let title = info[MPMediaItemPropertyTitle] as? String ?? ""
        XCTAssertTrue(titled, "Now Playing has a title: \(info)")

        // Another tab in front: the sidebar mini-player takes over, with PiP offered.
        _ = try await openTabAndWait(fixtureURL("/page-a"))
        let bar = try XCTUnwrap(driver.findView(identifier: "aere.mediaControlsBar", in: window) as? MediaControlsView)
        let shown = await waitUntil(timeout: 10) { !bar.isHidden }
        XCTAssertTrue(shown, "The mini-player shows the background video")
        XCTAssertEqual(browser.mediaItemID, tab.id)
        let pip = driver.findView(identifier: "aere.mediaPiPButton", in: window)
        XCTAssertEqual(pip?.isHidden, false,
                       "Picture in Picture is offered (allowsPictureInPicture: \(tab.state.media?.allowsPictureInPicture ?? false))")
        saveSnapshot(window: window, "m10-youtube-miniplayer")
        XCTAssertTrue(driver.pressElement(identifier: "aere.mediaPlayPauseButton", in: window))
        let paused = await waitUntil(timeout: 10) { tab.state.media?.isPlaying == false }
        XCTAssertTrue(paused, "The mini-player pauses the real video")
        metric(String(format: "youtube_watch_load_s=%.2f clicked_play=%@ now_playing_title=\"%@\"", loadSeconds,
                      clicked ? "yes" : "no", String(title.prefix(60))))
        browser.closeTab(id: tab.id)
    }

    // MARK: 5. Content blocking

    /// Tracker hosts a news page commonly loads (blocked by custom rules typed into the Content Blocking card).
    private static let trackerHosts = ["doubleclick.net", "googlesyndication.com", "googletagmanager.com",
                                       "google-analytics.com", "scorecardresearch.com", "chartbeat.net",
                                       "adnxs.com", "amazon-adsystem.com", "permutive.com", "optimizely.com"]

    private func trackerRequests(in tab: BrowserTabHandle) async throws -> (trackers: Int, total: Int) {
        let hosts = Self.trackerHosts.map { "'\($0)'" }.joined(separator: ",")
        let result = try await js("""
            (() => { const hosts = [\(hosts)];
                     const entries = performance.getEntriesByType('resource');
                     const hits = entries.filter(e => { try { const h = new URL(e.name).hostname;
                         return hosts.some(t => h === t || h.endsWith('.' + t)); } catch (_) { return false; } });
                     return [hits.length, entries.length]; })()
            """, in: tab) as? [Int]
        return (result?.first ?? 0, result?.last ?? 0)
    }

    func testBlockingOnAndOffOnANewsSite() async throws {
        let window = lightSession()
        let browser = try browser
        let services = try XCTUnwrap(AereAppController.shared.contentServices)
        let ready = await waitUntil(timeout: 15) { services.isBlockingReady }
        XCTAssertTrue(ready)

        // A person adds rules for the tracker hosts in the Content Blocking card.
        try runCommand("content blocking", in: browser)
        let rules: [[String: Any]] = Self.trackerHosts.map { host in
            ["trigger": ["url-filter": "^https?://[^/]*" + host.replacingOccurrences(of: ".", with: "\\.") + "[:/]"],
             "action": ["type": "block"]]
        }
        let json = String(decoding: try JSONSerialization.data(withJSONObject: rules, options: [.prettyPrinted]), as: UTF8.self)
        driver.typeText(json, into: try textField("aere.contentBlockerCustomInput", in: window))
        XCTAssertTrue(driver.pressElement(identifier: "aere.contentBlockerSaveButton", in: window))
        let compiled = await waitUntil(timeout: 20) { services.isBlockingReady && self.bannerMessage("aere.contentBlockerErrorBanner", in: window) == nil }
        XCTAssertTrue(compiled, "Custom rules compile: \(bannerMessage("aere.contentBlockerErrorBanner", in: window) ?? "")")
        browser.dismissOverlay()

        let address = "https://www.bbc.com/news"
        let blockedLoad = try await openRealSite(address)
        let tab = blockedLoad.tab
        try await Task.sleep(for: .seconds(6))
        let on = try await trackerRequests(in: tab)
        await saveComposedSnapshot(window: window, "m10-blocking-on-bbc")

        // The site switch in the site card turns blocking off for this site and reloads it.
        browser.showSiteSettings()
        let siteToggle = try toggle("aere.contentBlockerToggle", in: window)
        XCTAssertTrue(siteToggle.isOn)
        XCTAssertTrue(driver.pressElement(identifier: "aere.contentBlockerToggle", in: window))
        browser.dismissOverlay()
        _ = try await js("window.__aereBeforeReload = 1; 0", in: tab)
        let reloaded = await waitUntilAsync(timeout: 30) {
            guard !tab.state.isLoading else { return false }
            return ((try? await self.js("window.__aereBeforeReload === undefined", in: tab)) as? Bool) == true
        }
        XCTAssertTrue(reloaded, "Switching blocking off reloads the page")
        try await waitForRealLoad(of: tab, url: URL(string: address)!)
        try await Task.sleep(for: .seconds(6))
        let off = try await trackerRequests(in: tab)
        await saveComposedSnapshot(window: window, "m10-blocking-off-bbc")
        metric("blocking_bbc tracker_requests_on=\(on.trackers) total_on=\(on.total) tracker_requests_off=\(off.trackers) total_off=\(off.total)")
        XCTAssertEqual(on.trackers, 0, "With blocking on no request reaches the blocked tracker hosts")
        if off.trackers == 0 {
            print("M10-NOTE blocking_bbc: the page loaded no tracker hosts with blocking off either; not measurable here")
        } else {
            XCTAssertGreaterThan(off.trackers, on.trackers, "Blocking off lets the trackers load")
        }
    }

    // MARK: 6. Hibernation and restore

    /// A scrolled real article hibernates and wakes where it was.
    func testHibernatedRealPageWakesAtItsScrollPosition() async throws {
        let window = lightSession(["--hibernation-threshold-seconds=2"])
        let browser = try browser
        let loaded = try await openRealSite("https://en.wikipedia.org/wiki/Hypertext")
        let tab = loaded.tab
        _ = try await js("window.scrollTo(0, 2400); 0", in: tab)
        let scrolled = await waitUntilAsync(timeout: 5) {
            (((try? await self.js("Math.round(window.scrollY)", in: tab)) as? Int) ?? 0) >= 2300
        }
        XCTAssertTrue(scrolled)
        let before = (try await js("Math.round(window.scrollY)", in: tab) as? Int) ?? 0
        _ = try await openTabAndWait(fixtureURL("/page-a"))
        let slept = await waitUntil(timeout: 15) { !tab.isLoaded }
        XCTAssertTrue(slept, "The background real page hibernates")
        XCTAssertTrue(tab.state.isHibernated)
        XCTAssertFalse(tab.state.title.isEmpty, "Its row keeps the title")

        let start = Date()
        XCTAssertTrue(driver.pressElement(identifier: "aere.tabRow.\(tab.id.uuidString)", in: window))
        XCTAssertEqual(browser.selectedTabID, tab.id)
        try await waitForRealLoad(of: tab, url: URL(string: "https://en.wikipedia.org/wiki/Hypertext")!)
        let restored = await waitUntilAsync(timeout: 10) {
            abs((((try? await self.js("Math.round(window.scrollY)", in: tab)) as? Int) ?? 0) - before) < 150
        }
        let after = (try await js("Math.round(window.scrollY)", in: tab) as? Int) ?? 0
        XCTAssertTrue(restored, "The page comes back where it was (\(before) → \(after))")
        metric(String(format: "hibernate_wake_wikipedia_s=%.2f scroll_before=%d scroll_after=%d", Date().timeIntervalSince(start), before, after))
    }

    /// Pinned real sites come back after a relaunch with their titles and icons (icons from the disk cache: no
    /// page load needed).
    func testPinnedRealSitesSurviveARelaunchWithIcons() async throws {
        let storageID = UUID()
        _ = lightSession(storageID: storageID)
        let workspace = try workspace
        let first = try await openRealSite("https://en.wikipedia.org/wiki/Arc_(web_browser)")
        let second = try await openRealSite("https://github.com/WebKit/WebKit")
        for tab in [first.tab, second.tab] {
            let icon = await waitUntil(timeout: 15) { tab.state.favicon != nil }
            XCTAssertTrue(icon, "\(tab.state.url?.host() ?? "") has an icon")
            workspace.pin(tab.id)
        }
        let titles = [first.tab.state.title, second.tab.state.title]
        try await Task.sleep(for: .milliseconds(500))

        let window = lightSession(storageID: storageID)
        let restoredWorkspace = try self.workspace
        let browser = try browser
        let pinned = restoredWorkspace.pinnedTree(in: browser.currentSpace).map(\.item).filter { $0.kind == .tab }
        XCTAssertEqual(pinned.map(\.title).sorted(), titles.sorted(), "Both pinned sites come back")
        for item in pinned {
            let row = await waitUntil(timeout: 5) {
                (self.driver.findView(identifier: "aere.tabRow.\(item.id.uuidString)", in: window) as? TabRowView)?.favicon != nil
            }
            XCTAssertTrue(row, "\(item.title): the row shows the cached icon before the page is opened")
        }
        saveSnapshot(of: try XCTUnwrap(driver.findView(identifier: "aere.sidebar", in: window)), "m10-pinned-real-sites-after-relaunch")
        teardownSession(removeStorage: true)
        try? FileManager.default.removeItem(atPath: "/tmp/aere-uitest-\(storageID.uuidString)")
    }

    // MARK: 7. Incognito

    func testIncognitoRealSiteLeavesNoHistory() async throws {
        _ = lightSession()
        let app = AereAppController.shared
        let store = try XCTUnwrap(app.store)
        let historyBefore = await store.historyCount()
        let incognito = app.openIncognitoWindow()
        let incognitoWindow = try XCTUnwrap(incognito.window)
        let url = URL(string: "https://en.wikipedia.org/wiki/Private_browsing")!
        let tab = incognito.openTab(url: url)
        try await waitForRealLoad(of: tab, url: url)
        let icon = await waitUntil(timeout: 15) { tab.state.favicon != nil }
        XCTAssertTrue(icon, "Incognito tabs still show icons (kept in memory)")
        try await Task.sleep(for: .seconds(1))
        await saveComposedSnapshot(window: incognitoWindow, "m10-incognito-wikipedia")
        let historyAfter = await store.historyCount()
        XCTAssertEqual(historyAfter, historyBefore, "Incognito browsing records no history")
        let hits = await store.searchHistory(profileID: try browser.currentSpace.profileID, text: "Private browsing")
        XCTAssertTrue(hits.isEmpty, "Nothing to find in history")
        let faviconRoot = app.launchOptions.isolatedStorageRoot.appendingPathComponent("Favicons")
        let onDisk = (FileManager.default.enumerator(atPath: faviconRoot.path)?.allObjects as? [String] ?? [])
            .filter { $0.hasSuffix(".png") }
        XCTAssertTrue(onDisk.isEmpty, "Incognito icons never reach the disk: \(onDisk)")
        incognitoWindow.performClose(nil)
        let closed = await waitUntil { !incognitoWindow.isVisible }
        XCTAssertTrue(closed)
    }
}
