@testable import Aere_Browser
import AppKit
import Foundation
import os
import WebKit
import XCTest

/// (Privacy QA 2026-12-10) An adversarial user against HTTPS-First and link cleaning: pages opened without the main
/// tab's own decision (Peek, Little Arc, Split pane, script `window.open`), redirect chains and meta refresh,
/// parameters that must NOT be stripped, per-site rules, the switches and housekeeping, rapid repeats / close / stop
/// during an upgrade, Copy URL, and Back / Forward after an upgrade or a fallback.
///
/// Same seam as `HTTPSUpgradeE2ETests`: `http://127.0.0.1:<fixture port>` is made eligible and upgraded to a trusted
/// loopback TLS server.
@MainActor
final class HTTPSAndLinksQAE2ETests: AereE2ETestCase {
    private static var trustedIdentity: PrivacyTestCertificates.Identity?
    private var secure: TLSFixtureServer!
    private var others: [TLSFixtureServer] = []
    private var raws: [RawTCPFixture] = []

    private var fixturePort: Int { fixtureServer.primaryBaseURL.port ?? 0 }
    private var http: String { "http://127.0.0.1:\(fixturePort)" }
    private var https: String { "https://127.0.0.1:\(secure.port)" }

    override func setUpWithError() throws {
        try super.setUpWithError()
        let identity = try Self.trustedIdentity ?? PrivacyTestCertificates.makeIdentity()
        Self.trustedIdentity = identity
        secure = TLSFixtureServer(identity: identity)
        try secure.start()
        resetUpgradeState()
        registerRoutes()
    }

    override func tearDownWithError() throws {
        HTTPSUpgradePolicy.resetForTests()
        AereSettings.shared.httpsUpgradeEnabled = true
        AereSettings.shared.linkCleaningEnabled = true
        secure?.stop()
        others.forEach { $0.stop() }
        raws.forEach { $0.stop() }
        try super.tearDownWithError()
    }

    // MARK: 1. Pages opened without the main tab's decision

    func testPeekLittleArcSplitPaneAndScriptWindowsUpgradeAndCleanExactlyOnce() async throws {
        let browser = try browser
        upgrade(to: secure.port)
        let tab = try await openTabAndWait(URL(string: "\(https)/qa/list")!)
        let web = try webView(of: tab)
        func articleRequests() -> [String] { secure.requests.filter { $0.hasPrefix("/qa/article") } }
        XCTAssertEqual(fixtureServer.requestCount(matchingPath: "/qa/article"), 0)

        try await scenario("⇧-click Fold of a tracked http link: the Fold page is https and clean, asked for once") {
            let webView = try self.webView(of: tab)
            let center = try await evaluateJavaScript("""
                (() => { const r = document.querySelector('#peek').getBoundingClientRect();
                         return [r.left + r.width / 2, r.top + r.height / 2]; })()
                """, in: webView) as? [Double]
            let point = try XCTUnwrap(center)
            driver.clickDirectly(webView, at: webView.convert(NSPoint(x: point[0], y: point[1]), to: nil), modifiers: .shift)
            let opened = await waitUntil(timeout: 10) { browser.peek?.tab.state.url?.path() == "/qa/article" && browser.peek?.tab.state.isLoading == false }
            XCTAssertTrue(opened, "Fold at \(String(describing: browser.peek?.tab.state.url))")
            XCTAssertEqual(browser.peek?.tab.state.url?.absoluteString, "\(https)/qa/article?id=1")
            XCTAssertEqual(articleRequests(), ["/qa/article?id=1"])
            XCTAssertEqual(tab.state.url?.path(), "/qa/list", "The page behind Fold didn't navigate")
            XCTAssertEqual(browser.selectedTabID, tab.id)
            driver.sendKeyEquivalent(characters: "\u{1b}", modifierFlags: [], keyCode: 53, in: try XCTUnwrap(browser.window))
            XCTAssertNil(browser.peek)
        }
        try await scenario("window.open from a page script (after a click) opens a clean https tab") {
            let before = browser.selectedTabID
            let clicked = try await clickElement("#script", in: web)
            XCTAssertTrue(clicked)
            let found = await waitUntil(timeout: 10) {
                guard let opened = browser.selectedTab, opened.id != before else { return false }
                return opened.state.url?.path() == "/qa/article" && !opened.state.isLoading
            }
            XCTAssertTrue(found, "Opened: \(String(describing: browser.selectedTab?.state.url))")
            XCTAssertEqual(browser.selectedTab?.state.url?.absoluteString, "\(https)/qa/article?id=2")
            XCTAssertEqual(tab.state.url?.path(), "/qa/list", "The opener stayed")
            XCTAssertEqual(articleRequests().filter { $0 == "/qa/article?id=2" }.count, 1)
            browser.selectTab(id: tab.id)
        }
        try await scenario("Paper Plane (a link from another app): https, clean, once, nothing in the main window changes") {
            let tabsBefore = (try workspace).todayItems(in: browser.currentSpace).count
            driver.openExternalURL(URL(string: "\(http)/qa/article?id=3&utm_source=mail&fbclid=z")!)
            let littleArc = try XCTUnwrap(AereAppController.shared.littleArcControllers.last)
            let loaded = await waitUntil(timeout: 10) { littleArc.tab.state.url?.path() == "/qa/article" && !littleArc.tab.state.isLoading }
            XCTAssertTrue(loaded, "Paper Plane at \(String(describing: littleArc.tab.state.url))")
            XCTAssertEqual(littleArc.tab.state.url?.absoluteString, "\(https)/qa/article?id=3")
            XCTAssertEqual(articleRequests().filter { $0 == "/qa/article?id=3" }.count, 1)
            XCTAssertEqual(articleRequests().filter { $0.contains("utm_") || $0.contains("fbclid") }.count, 0)
            XCTAssertEqual((try workspace).todayItems(in: browser.currentSpace).count, tabsBefore)
            XCTAssertEqual(tab.state.url?.path(), "/qa/list")
            littleArc.window?.close()
        }
        try await scenario("A Split View pane's own link click navigates that pane only, clean and upgraded") {
            let other = try await openTabAndWait(URL(string: "\(https)/qa/list?pane=b")!)
            browser.selectTab(id: tab.id)
            try chooseMenuItem("aere.menu.addToSplit", for: .item(other.id), in: browser)
            try? await Task.sleep(for: .milliseconds(500))
            let paneWeb = try webView(of: other)
            let clicked = try await clickElement("#split", in: paneWeb)
            XCTAssertTrue(clicked)
            let navigated = await waitUntil(timeout: 10) { other.state.url?.path() == "/qa/article" && !other.state.isLoading }
            XCTAssertTrue(navigated, "Pane at \(String(describing: other.state.url))")
            XCTAssertEqual(other.state.url?.absoluteString, "\(https)/qa/article?id=4")
            XCTAssertEqual(tab.state.url?.path(), "/qa/list", "The other pane didn't move")
            XCTAssertEqual(articleRequests().filter { $0 == "/qa/article?id=4" }.count, 1)
        }
    }

    /// Typed without a scheme, with a tracking parameter, to a host whose https never answers: the typed load is cleaned
    /// (the first navigation is cancelled and reloaded) and the fallback timer must still run for the replacement.
    func testTypedSchemelessAddressWithTrackingParameterStillFallsBackWhenHTTPSHangs() async throws {
        let hang = RawTCPFixture(mode: .hang)
        try hang.start()
        raws.append(hang)
        HTTPSUpgradePolicy.setTestFallbackTimeout(1.0)
        HTTPSUpgradePolicy.setTestOverride(host: "shop.localhost", port: hang.port, to: (host: "shop.localhost", port: hang.port))
        let tab = try await typeAddress("shop.localhost:\(hang.port)/qa/article?id=5&utm_source=typed", newTab: true, in: try browser)
        let fellBack = await waitUntil(timeout: 8) { self.navigation(of: tab).fallbacks.count == 1 }
        XCTAssertTrue(fellBack, "The fallback timer fired: " + navigation(of: tab).events.joined(separator: " | "))
        XCTAssertEqual(navigation(of: tab).fallbacks.last?.reason, .timedOut)
        XCTAssertEqual(navigation(of: tab).upgradeAttempts, 1)
    }

    // MARK: 2. Redirect chains

    func testRedirectChainsMetaRefreshAndCrossHostRedirects() async throws {
        let browser = try browser
        upgrade(to: secure.port)
        try await scenario("A 3-hop redirect chain over http that ends with a tracking parameter: https, clean, no rewrite loop") {
            let tab = try await typeAddress("\(http)/qa/hop1", newTab: true, in: browser)
            let loaded = await waitUntil(timeout: 10) { tab.state.url?.path() == "/qa/article" && !tab.state.isLoading }
            XCTAssertTrue(loaded, "At \(String(describing: tab.state.url)) " + navigation(of: tab).events.joined(separator: " | "))
            XCTAssertEqual(tab.state.url?.absoluteString, "\(https)/qa/article?id=6")
            XCTAssertEqual(navigation(of: tab).rewriteLoopsBroken, 0)
            XCTAssertEqual(navigation(of: tab).fallbacks.count, 0)
            XCTAssertFalse(secure.requests.contains { $0.contains("utm_") })
            XCTAssertNil((try webView(of: tab)).backForwardList.backItem, "No cancelled entries behind the page")
        }
        try await scenario("https redirects to another host's http page: that page loads over http, no fallback recorded") {
            resetUpgradeState()
            upgrade(to: secure.port)
            let tab = try await typeAddress("\(http)/qa/cross", newTab: true, in: browser)
            let loaded = await waitUntil(timeout: 10) { tab.state.title == "Other host" && !tab.state.isLoading }
            XCTAssertTrue(loaded, "At \(String(describing: tab.state.url)) " + navigation(of: tab).events.joined(separator: " | "))
            XCTAssertEqual(tab.state.url?.host(), "localhost")
            XCTAssertEqual(tab.state.url?.scheme, "http")
            XCTAssertEqual(navigation(of: tab).fallbacks.count, 0)
            XCTAssertEqual(HTTPSUpgradePolicy.fallbackHosts(profileID: tab.profile.id), [])
            XCTAssertNil(tab.state.navigationFailure)
        }
        try await scenario("A meta refresh from the https page to a tracked http address: upgraded and cleaned, once") {
            resetUpgradeState()
            upgrade(to: secure.port)
            let tab = try await openTabAndWait(URL(string: "\(https)/qa/meta")!)
            let landed = await waitUntil(timeout: 10) { tab.state.url?.path() == "/qa/article" && !tab.state.isLoading }
            XCTAssertTrue(landed, "At \(String(describing: tab.state.url)) " + navigation(of: tab).events.joined(separator: " | "))
            XCTAssertEqual(tab.state.url?.absoluteString, "\(https)/qa/article?id=7")
            XCTAssertEqual(fixtureServer.requestCount(matchingPath: "/qa/article"), 0, "http was never asked")
            XCTAssertEqual(secure.requests.filter { $0 == "/qa/article?id=7" }.count, 1)
        }
        try await scenario("JS location to a tracked http address: upgraded and cleaned") {
            let tab = try XCTUnwrap(browser.selectedTab)
            try await evaluateJavaScript("setTimeout(() => { location.href = '\(http)/qa/article?id=8&gclid=js'; }, 0); 0", in: webView(of: tab))
            let landed = await waitUntil(timeout: 10) { tab.state.url?.query() == "id=8" && !tab.state.isLoading }
            XCTAssertTrue(landed, "At \(String(describing: tab.state.url))")
            XCTAssertEqual(tab.state.url?.scheme, "https")
        }
    }

    // MARK: 3. What is not stripped

    func testParametersThatMustSurviveAndThePerSiteRules() async throws {
        func clean(_ text: String) -> String? { LinkCleaner.clean(URL(string: text)!)?.absoluteString }
        scenario("Not touched") {
            XCTAssertNil(clean("https://a.test/p#utm_source=x"), "A fragment is not the query")
            XCTAssertNil(clean("https://a.test/utm_source=x/page"), "A path segment is not a parameter")
            XCTAssertNil(clean("https://a.test/p?q=utm_source%3Dx"), "A value is not a name")
            XCTAssertNil(clean("https://a.test/p?my_utm_source=1&xutm_=2"), "Only names that start with utm_")
            XCTAssertNil(clean("ftp://a.test/p?utm_source=x"))
            XCTAssertNil(clean("https://a.test/p?"))
            XCTAssertNil(clean("https://www.amazon.com/dp/B000?psc=1&th=1"), "psc / th choose the variant")
            XCTAssertNil(clean("https://www.amazon.com/s?k=cats&tag=x&ref=nb"), "Per-site rules only on product pages")
            XCTAssertNil(clean("https://www.amazon.evil.com/dp/B000?tag=x"), "Not an Amazon store")
            XCTAssertNil(clean("https://notamazon.com/dp/B000?tag=x"))
            XCTAssertNil(clean("https://www.youtube.com/watch?v=abc&t=42s"), "The start time stays")
        }
        scenario("Removed (case and encoding)") {
            XCTAssertEqual(clean("https://a.test/p?id=1&UTM_SOURCE=x"), "https://a.test/p?id=1", "Case-insensitive")
            XCTAssertEqual(clean("https://a.test/p?utm%5Fsource=x&id=1"), "https://a.test/p?id=1", "Encoded name")
            XCTAssertEqual(clean("https://a.test/p?utm_source&id=1#utm_source=frag"), "https://a.test/p?id=1#utm_source=frag")
            XCTAssertEqual(clean("https://a.test/p?utm_source=1&utm_medium=2"), "https://a.test/p", "Empty query drops the ?")
            XCTAssertEqual(clean("https://a.test/p?a=1&&b=2&gclid=g"), "https://a.test/p?a=1&&b=2", "Other segments exactly as they were")
            XCTAssertEqual(clean("https://a.test/p?q=a%20b+c&fbclid=1"), "https://a.test/p?q=a%20b+c", "Encoding of kept values")
            XCTAssertNil(clean(clean("https://a.test/p?utm_source=1&id=2")!), "Idempotent")
        }
        scenario("Per-site rules") {
            XCTAssertEqual(clean("https://www.amazon.com/Some-Title/dp/B000XYZ/ref=sr_1_1?tag=aff-20&psc=1&th=1&qid=1&sr=8-1&pd_rd_w=abc&keywords=cats&linkCode=ll1"),
                           "https://www.amazon.com/Some-Title/dp/B000XYZ/ref=sr_1_1?psc=1&th=1")
            XCTAssertEqual(clean("https://smile.amazon.co.uk/gp/product/B000?ref_=x&_encoding=UTF8&psc=1"), "https://smile.amazon.co.uk/gp/product/B000?psc=1")
            XCTAssertEqual(clean("https://youtu.be/abc?si=trk&t=42"), "https://youtu.be/abc?t=42")
            XCTAssertEqual(clean("https://www.youtube.com/watch?v=abc&si=trk&t=42s"), "https://www.youtube.com/watch?v=abc&t=42s")
            XCTAssertEqual(clean("https://open.spotify.com/track/1?si=trk"), "https://open.spotify.com/track/1")
            XCTAssertEqual(clean("https://x.com/user/status/1?s=20&t=abc"), "https://x.com/user/status/1")
            XCTAssertEqual(clean("https://www.linkedin.com/in/me?trk=public&lipi=x&keep=1"), "https://www.linkedin.com/in/me?keep=1")
            XCTAssertEqual(clean("https://www.tiktok.com/@a/video/1?_r=1&_t=x&lang=en"), "https://www.tiktok.com/@a/video/1?lang=en")
        }
        try await scenario("Copy URL cleans through the per-site rule, drops credentials, and obeys the switches") {
            let tab = try await openTabAndWait(fixtureURL("/qa/article?id=1"))
            let amazon = URL(string: "https://user:pw@www.amazon.de/dp/B000?tag=x&psc=1")!
            XCTAssertEqual(URLCopier.shareable(amazon, profile: tab.profile).absoluteString, "https://www.amazon.de/dp/B000?psc=1")
            XCTAssertEqual(URLCopier.shareable(amazon).absoluteString, "https://www.amazon.de/dp/B000?tag=x&psc=1", "No profile: credentials only")
            let settings = try XCTUnwrap(PrivacySiteSettings.current)
            settings.setFlag(false, .linkCleaning, profile: tab.profile, url: amazon)
            XCTAssertEqual(URLCopier.shareable(amazon, profile: tab.profile).absoluteString, "https://www.amazon.de/dp/B000?tag=x&psc=1",
                           "Site off: parameters kept, credentials still stripped")
            XCTAssertEqual(URLCopier.shareable(URL(string: "https://www.amazon.com/dp/B000?tag=x")!, profile: tab.profile).absoluteString,
                           "https://www.amazon.com/dp/B000", "Another Amazon site is unaffected")
            settings.setFlag(true, .linkCleaning, profile: tab.profile, url: amazon)
        }
        try await scenario("Real navigation: pushState and a fragment move on a tracked page are not rewritten") {
            AereSettings.shared.linkCleaningEnabled = false
            let tab = try await openTabAndWait(fixtureURL("/qa/article?id=9&utm_source=kept#start"))
            AereSettings.shared.linkCleaningEnabled = true
            let requests = fixtureServer.requestCount(matchingPath: "/qa/article")
            try await evaluateJavaScript("history.pushState(null, '', '?id=9&utm_source=pushed'); location.hash = 'utm_source=h'; 0", in: webView(of: tab))
            let moved = await waitUntil(timeout: 5) { tab.state.url?.fragment() == "utm_source=h" }
            XCTAssertTrue(moved, "At \(String(describing: tab.state.url))")
            XCTAssertEqual(tab.state.url?.query(), "id=9&utm_source=pushed")
            try? await Task.sleep(for: .milliseconds(300))
            XCTAssertEqual(fixtureServer.requestCount(matchingPath: "/qa/article"), requests, "No reload")
        }
        try await scenario("A POST form and a GET form's utm_source field are the site's own data") {
            let tab = try await openTabAndWait(fixtureURL("/qa/forms"))
            let clickedPost = try await clickElement("#post", in: webView(of: tab))
            XCTAssertTrue(clickedPost)
            let posted = await waitUntil(timeout: 10) { tab.state.title == "Posted" && !tab.state.isLoading }
            XCTAssertTrue(posted)
            XCTAssertEqual(tab.state.url?.query(), "utm_source=post-query", "The action's own query is kept on a POST")
            tab.goBack()
            _ = await waitForLoad(of: tab, title: "Forms")
            let clickedGet = try await clickElement("#get", in: webView(of: tab))
            XCTAssertTrue(clickedGet)
            let got = await waitUntil(timeout: 10) { tab.state.title == "Posted" && tab.state.url?.query() != "utm_source=post-query" && !tab.state.isLoading }
            XCTAssertTrue(got)
            XCTAssertEqual(tab.state.url?.query(), "utm_source=field&q=1")
        }
    }

    // MARK: 4. Switches and housekeeping

    func testSiteKeyIncognitoSecondProfileAndHousekeeping() async throws {
        let browser = try browser
        let tab = try await openTabAndWait(fixtureURL("/qa/article?id=1"))
        let settings = try XCTUnwrap(PrivacySiteSettings.current)
        let httpPage = URL(string: "http://example.com/a")!, httpsPage = URL(string: "https://example.com/b")!
        let profile = tab.profile

        scenario("The site key is scheme-less: off for the http page is off for the https page") {
            settings.setFlag(false, .httpsUpgrade, profile: profile, url: httpPage)
            XCTAssertFalse(settings.effectiveFlag(.httpsUpgrade, profile: profile, url: httpsPage))
            XCTAssertTrue(settings.effectiveFlag(.linkCleaning, profile: profile, url: httpPage), "Another switch is unaffected")
            XCTAssertTrue(settings.effectiveFlag(.httpsUpgrade, profile: profile, url: URL(string: "https://example.com:8443/")!),
                          "Another port is another site")
            settings.setFlag(true, .httpsUpgrade, profile: profile, url: httpsPage)
            XCTAssertTrue(settings.effectiveFlag(.httpsUpgrade, profile: profile, url: httpPage), "Back on: follows the global switch again")
        }
        try await scenario("Incognito answers are memory-only, a second profile and the normal profile don't see them") {
            let incognito = AereAppController.shared.openIncognitoWindow()
            let privateTab = incognito.openTab(url: fixtureURL("/qa/article?id=2"))
            defer { incognito.window?.close() }
            settings.setFlag(false, .linkCleaning, profile: privateTab.profile, url: httpPage)
            XCTAssertFalse(settings.effectiveFlag(.linkCleaning, profile: privateTab.profile, url: httpsPage))
            XCTAssertTrue(settings.effectiveFlag(.linkCleaning, profile: profile, url: httpsPage), "The normal profile is unaffected")
            let other = TabProfile(id: UUID(), dataStoreID: UUID(), isIncognito: false)
            XCTAssertTrue(settings.effectiveFlag(.linkCleaning, profile: other, url: httpsPage), "A second profile is unaffected")
            await settings.reload()
            XCTAssertFalse(settings.effectiveFlag(.linkCleaning, profile: privateTab.profile, url: httpsPage),
                           "A reload from the store keeps the in-memory answer")
            let stored = await (try workspace).store?.storedPrivacySiteSettings() ?? []
            XCTAssertFalse(stored.contains { $0.profileID == privateTab.profile.id }, "Nothing reached the store")
            PrivacyHousekeeping.profileRemoved(privateTab.profile.id)
            XCTAssertTrue(settings.effectiveFlag(.linkCleaning, profile: privateTab.profile, url: httpsPage), "Gone with the profile")
        }
        scenario("Housekeeping drops the fallback memory: one site (and subdomains), one profile, everything") {
            let other = UUID()
            HTTPSUpgradePolicy.rememberFallback("shop.example.com", profileID: profile.id)
            HTTPSUpgradePolicy.rememberFallback("example.com", profileID: profile.id)
            HTTPSUpgradePolicy.rememberFallback("other.org", profileID: profile.id)
            HTTPSUpgradePolicy.rememberFallback("example.com", profileID: other)
            PrivacyHousekeeping.siteForgotten(host: "example.com", profileID: profile.id)
            XCTAssertEqual(HTTPSUpgradePolicy.fallbackHosts(profileID: profile.id), ["other.org"], "Host and subdomains, not look-alikes")
            XCTAssertEqual(HTTPSUpgradePolicy.fallbackHosts(profileID: other), ["example.com"], "Another profile keeps it")
            HTTPSUpgradePolicy.rememberFallback("notexample.com", profileID: profile.id)
            PrivacyHousekeeping.siteForgotten(host: "example.com", profileID: profile.id)
            XCTAssertTrue(HTTPSUpgradePolicy.fallbackHosts(profileID: profile.id).contains("notexample.com"))
            PrivacyHousekeeping.browsingDataCleared(profileID: profile.id)
            XCTAssertEqual(HTTPSUpgradePolicy.fallbackHosts(profileID: profile.id), [])
            XCTAssertEqual(HTTPSUpgradePolicy.fallbackHosts(profileID: other), ["example.com"])
            PrivacyHousekeeping.browsingDataCleared(profileID: nil)
            XCTAssertEqual(HTTPSUpgradePolicy.fallbackHosts(profileID: other), [])
            HTTPSUpgradePolicy.rememberFallback("a.org", profileID: other)
            PrivacyHousekeeping.profileRemoved(other)
            XCTAssertEqual(HTTPSUpgradePolicy.fallbackHosts(profileID: other), [])
        }
        try await scenario("A forgotten host is upgraded again (the real path)") {
            upgrade(to: secure.port)
            let key = "127.0.0.1:\(fixturePort)"
            HTTPSUpgradePolicy.rememberFallback(key, profileID: profile.id)
            let skipped = try await typeAddress("\(http)/qa/article?id=20", newTab: true, in: browser)
            let loadedHTTP = await waitUntil(timeout: 10) { skipped.state.url?.path() == "/qa/article" && !skipped.state.isLoading }
            XCTAssertTrue(loadedHTTP)
            XCTAssertEqual(skipped.state.url?.scheme, "http", "Remembered: not tried")
            PrivacyHousekeeping.siteForgotten(host: "127.0.0.1", profileID: profile.id)
            let again = try await typeAddress("\(http)/qa/article?id=21", newTab: true, in: browser)
            let loadedHTTPS = await waitUntil(timeout: 10) { again.state.url?.path() == "/qa/article" && !again.state.isLoading }
            XCTAssertTrue(loadedHTTPS)
            XCTAssertEqual(again.state.url?.scheme, "https", "Forgotten: tried again")
        }
    }

    // MARK: 5. Rapid repeats and interruption

    func testRapidRepeatsCloseAndStopDuringAnUpgrade() async throws {
        let browser = try browser
        try await scenario("The same http address typed 5 times in a row: one page, https, no fallback, no stuck tab") {
            upgrade(to: secure.port)
            var tab = try await typeAddress("\(http)/qa/article?id=30", newTab: true, in: browser)
            for _ in 0..<4 { tab = try await typeAddress("\(http)/qa/article?id=30&utm_source=again", newTab: false, in: browser) }
            let settled = await waitUntil(timeout: 12) { tab.state.url?.query() == "id=30" && !tab.state.isLoading }
            XCTAssertTrue(settled, "At \(String(describing: tab.state.url)) " + navigation(of: tab).events.suffix(12).joined(separator: " | "))
            XCTAssertEqual(tab.state.url?.scheme, "https", navigation(of: tab).events.joined(separator: " | "))
            XCTAssertEqual(navigation(of: tab).fallbacks.count, 0, navigation(of: tab).events.joined(separator: " | "))
            XCTAssertNil(tab.state.navigationFailure)
            XCTAssertEqual(fixtureServer.requestCount(matchingPath: "/qa/article"), 0)
        }
        try await scenario("Reload pressed 5 times while the https attempt hangs: ends on the http page or the https page, never stuck") {
            resetUpgradeState()
            HTTPSUpgradePolicy.setTestFallbackTimeout(1.0)
            let hang = RawTCPFixture(mode: .hang)
            try hang.start()
            raws.append(hang)
            upgrade(to: hang.port)
            let tab = try await typeAddress("\(http)/qa/article?id=31", newTab: true, in: browser)
            for _ in 0..<5 {
                try? await Task.sleep(for: .milliseconds(80))
                tab.reload()
            }
            let settled = await waitUntil(timeout: 10) { tab.state.url?.scheme == "http" && tab.state.title == "Article" && !tab.state.isLoading }
            XCTAssertTrue(settled, "At \(String(describing: tab.state.url)) loading=\(tab.state.isLoading) " + navigation(of: tab).events.suffix(14).joined(separator: " | "))
            XCTAssertLessThanOrEqual(navigation(of: tab).fallbacks.count, 1)
        }
        try await scenario("Closing the tab mid-upgrade: no crash, no fallback load, nothing opens") {
            resetUpgradeState()
            HTTPSUpgradePolicy.setTestFallbackTimeout(1.0)
            let hang = RawTCPFixture(mode: .hang)
            try hang.start()
            raws.append(hang)
            upgrade(to: hang.port)
            let tab = try await typeAddress("\(http)/qa/article?id=32", newTab: true, in: browser)
            let navigationObject = navigation(of: tab)
            let tabsBefore = (try workspace).todayItems(in: browser.currentSpace).count
            let httpRequestsBefore = fixtureServer.requestCount(matchingPath: "/qa/article")
            browser.closeTab(id: tab.id)
            try? await Task.sleep(for: .milliseconds(1800))
            XCTAssertEqual(navigationObject.fallbacks.count, 0, "The timer died with the tab")
            XCTAssertEqual((try workspace).todayItems(in: browser.currentSpace).count, tabsBefore - 1)
            XCTAssertEqual(fixtureServer.requestCount(matchingPath: "/qa/article"), httpRequestsBefore, "No http fallback load into a closed tab")
        }
        try await scenario("⌘. during the attempt: the tab stops, no fallback, no error card, the host isn't remembered") {
            resetUpgradeState()
            HTTPSUpgradePolicy.setTestFallbackTimeout(1.0)
            let httpRequestsBefore = fixtureServer.requestCount(matchingPath: "/qa/article")
            // When to stop: as soon as the https load is asked for, once the server has a connection (WebKit connects before
            // the load starts, so this is mostly in between, where it loses a stop), and once the load has started.
            enum Moment { case attempt, connection, start }
            var stopped: [(moment: String, tab: WebKitTab)] = []
            for (index, moment) in [Moment.connection, .attempt, .connection, .connection, .connection, .start].enumerated() {
                // A server for each: a stopped tab's connection may still open, and the next tab would use it.
                let hang = RawTCPFixture(mode: .hang)
                try hang.start()
                raws.append(hang)
                upgrade(to: hang.port)
                let tab = try await typeAddress("\(http)/qa/article?id=\(330 + index)\(index == 3 ? "#part" : "")", newTab: true, in: browser)
                let isThere = await waitUntil(timeout: 5, pollIntervalMilliseconds: 1) {
                    guard self.navigation(of: tab).upgradeAttempts == 1 else { return false }
                    return switch moment {
                    case .attempt: true
                    case .connection: hang.acceptedConnections > 0
                    case .start: self.navigation(of: tab).events.last == "start"
                    }
                }
                XCTAssertTrue(isThere, "\(index) \(moment): " + navigation(of: tab).events.joined(separator: " | "))
                tab.stopLoading()
                stopped.append(("\(index) \(moment)", try XCTUnwrap(tab as? WebKitTab)))
            }
            try? await Task.sleep(for: .milliseconds(1800))
            for (moment, tab) in stopped {
                let events = "\(moment): " + navigation(of: tab).events.joined(separator: " | ")
                XCTAssertFalse(tab.state.isLoading, events)
                XCTAssertEqual(navigation(of: tab).fallbacks.count, 0, events)
                XCTAssertNil(tab.state.navigationFailure, events)
                XCTAssertEqual(HTTPSUpgradePolicy.fallbackHosts(profileID: tab.profile.id), [])
            }
            XCTAssertEqual(fixtureServer.requestCount(matchingPath: "/qa/article"), httpRequestsBefore)

            // Reload in a tab whose first page was stopped asks for that page again.
            let again = stopped[0].tab
            again.reload()
            let reloads = await waitUntil(timeout: 5) { again.state.isLoading && self.navigation(of: again).events.last == "start" }
            XCTAssertTrue(reloads, navigation(of: again).events.joined(separator: " | "))
            again.stopLoading()
        }
    }

    // MARK: 6. Copy URL

    func testCopyURLOnACleanedPageAndWithCleaningOff() async throws {
        let browser = try browser
        let window = try XCTUnwrap(browser.window)
        AereSettings.shared.linkCleaningEnabled = false
        let tab = try await openTabAndWait(URL(string: "http://alice:secret@127.0.0.1:\(fixturePort)/qa/article?id=40&utm_source=a#frag")!)
        AereSettings.shared.linkCleaningEnabled = true
        try scenario("Cleaning on: ⇧⌘C copies the clean address without the password") {
            driver.sendKeyEquivalent(characters: "C", modifierFlags: [.command, .shift], keyCode: 8, in: window)
            let copied = try XCTUnwrap(URLCopier.copied.last)
            XCTAssertEqual(copied.query(), "id=40")
            XCTAssertEqual(copied.fragment(), "frag")
            XCTAssertNil(copied.user)
            XCTAssertNil(copied.password)
            XCTAssertFalse(browser.copiedToast?.detail.contains("secret") ?? false)
        }
        try scenario("Site off: parameters kept, credentials still stripped") {
            try XCTUnwrap(PrivacySiteSettings.current).setFlag(false, .linkCleaning, profile: tab.profile, url: tab.state.url)
            driver.sendKeyEquivalent(characters: "C", modifierFlags: [.command, .shift], keyCode: 8, in: window)
            let copied = try XCTUnwrap(URLCopier.copied.last)
            XCTAssertEqual(copied.query(), "id=40&utm_source=a")
            XCTAssertNil(copied.user)
            XCTAssertNil(copied.password)
            try XCTUnwrap(PrivacySiteSettings.current).setFlag(true, .linkCleaning, profile: tab.profile, url: tab.state.url)
        }
    }

    // MARK: 7. Back / Forward

    func testBackAndForwardAfterAnUpgradeAndAFallbackKeepFinalAddressesAndStartNoAttempts() async throws {
        let browser = try browser
        try await scenario("After an upgrade: Back / Forward hold the https addresses, no new attempt") {
            upgrade(to: secure.port)
            let tab = try await typeAddress("\(http)/qa/list", newTab: true, in: browser)
            let onList = await waitUntil(timeout: 10) { tab.state.url?.path() == "/qa/list" && !tab.state.isLoading }
            XCTAssertTrue(onList, "At \(String(describing: tab.state.url))")
            let clicked = try await clickElement("#peek", in: webView(of: tab))
            XCTAssertTrue(clicked)
            let article = await waitUntil(timeout: 10) { tab.state.url?.path() == "/qa/article" && !tab.state.isLoading }
            XCTAssertTrue(article)
            let history = try webView(of: tab).backForwardList
            let entries = history.backList + [history.currentItem].compactMap { $0 } + history.forwardList
            XCTAssertEqual(entries.map(\.url.absoluteString), ["\(https)/qa/list", "\(https)/qa/article?id=1"], "No http or cancelled entries")
            let attempts = navigation(of: tab).upgradeAttempts
            tab.goBack()
            let back = await waitUntil(timeout: 10) { tab.state.url?.path() == "/qa/list" && !tab.state.isLoading }
            XCTAssertTrue(back)
            tab.goForward()
            let forward = await waitUntil(timeout: 10) { tab.state.url?.path() == "/qa/article" && !tab.state.isLoading }
            XCTAssertTrue(forward)
            XCTAssertEqual(navigation(of: tab).upgradeAttempts, attempts)
            XCTAssertEqual(navigation(of: tab).fallbacks.count, 0)
        }
        try await scenario("After a fallback: one history entry for the http page, Back / Forward start no attempt and keep the status") {
            resetUpgradeState()
            HTTPSUpgradePolicy.setTestFallbackTimeout(1.0)
            let bad = TLSFixtureServer(identity: try PrivacyTestCertificates.makeIdentity())
            try bad.start()
            others.append(bad)
            upgrade(to: bad.port)
            let tab = try await typeAddress("\(http)/qa/list?fb=1", newTab: true, in: browser)
            let fellBack = await waitUntil(timeout: 10) { tab.state.url?.scheme == "http" && tab.state.title == "List" && !tab.state.isLoading }
            XCTAssertTrue(fellBack, "At \(String(describing: tab.state.url))")
            let clicked = try await clickElement("#plain", in: webView(of: tab))
            XCTAssertTrue(clicked)
            let second = await waitUntil(timeout: 10) { tab.state.url?.path() == "/qa/article" && !tab.state.isLoading }
            XCTAssertTrue(second)
            let history = try webView(of: tab).backForwardList
            XCTAssertEqual(history.backList.count, 1, "Exactly one earlier entry: " + history.backList.map(\.url.absoluteString).joined(separator: ","))
            XCTAssertEqual(history.backItem?.url.scheme, "http")
            let attempts = navigation(of: tab).upgradeAttempts, fallbacks = navigation(of: tab).fallbacks.count
            tab.goBack()
            let back = await waitUntil(timeout: 10) { tab.state.url?.path() == "/qa/list" && !tab.state.isLoading }
            XCTAssertTrue(back)
            XCTAssertEqual(tab.state.httpsUpgradeStatus, .fellBack)
            try? await Task.sleep(for: .milliseconds(1500))
            XCTAssertEqual(navigation(of: tab).upgradeAttempts, attempts, "Back never tries https again")
            XCTAssertEqual(navigation(of: tab).fallbacks.count, fallbacks, "and no late fallback fires")
            XCTAssertEqual(tab.state.url?.scheme, "http")
            tab.goForward()
            let forward = await waitUntil(timeout: 10) { tab.state.url?.path() == "/qa/article" && !tab.state.isLoading }
            XCTAssertTrue(forward)
            XCTAssertEqual(navigation(of: tab).upgradeAttempts, attempts)
        }
    }

    // MARK: Helpers

    private func resetUpgradeState() {
        HTTPSUpgradePolicy.resetForTests()
        HTTPSUpgradePolicy.setTestTrustedCertificate(Self.trustedIdentity?.certificateDER)
    }

    private func upgrade(to port: Int) {
        HTTPSUpgradePolicy.setTestOverride(host: "127.0.0.1", port: fixturePort, to: (host: "127.0.0.1", port: port))
    }

    private func registerRoutes() {
        let port = fixturePort
        let securePort = secure.port
        let listHTML: @Sendable (String) -> String = { host in
            """
            <!doctype html><title>List</title>
            <a id="peek" href="http://127.0.0.1:\(port)/qa/article?id=1&utm_source=s&fbclid=f">one</a>
            <a id="plain" href="/qa/article?id=1">plain</a>
            <button id="script" onclick="window.open('http://127.0.0.1:\(port)/qa/article?id=2&utm_medium=m&gclid=g')">open</button>
            <a id="split" href="http://127.0.0.1:\(port)/qa/article?id=4&utm_source=s">four</a>
            """
        }
        secure.route("/qa/list") { _ in .html("List", "<a id=\"peek\" href=\"http://127.0.0.1:\(port)/qa/article?id=1&utm_source=s&fbclid=f\">one</a>"
            + "<button id=\"script\" onclick=\"window.open('http://127.0.0.1:\(port)/qa/article?id=2&utm_medium=m&gclid=g')\">open</button>"
            + "<a id=\"split\" href=\"http://127.0.0.1:\(port)/qa/article?id=4&utm_source=s\">four</a>") }
        secure.route("/qa/hop1") { _ in .redirect("/qa/hop2") }
        secure.route("/qa/hop2") { _ in .redirect("/qa/article?id=6&utm_campaign=end") }
        secure.route("/qa/article") { _ in .html("Article", "<p>https article</p>") }
        secure.route("/qa/cross") { _ in .redirect("http://localhost:\(port)/qa/other") }
        secure.route("/qa/meta") { _ in
            LocalHTTPFixtureServer_metaPlaceholder.response(target: "http://127.0.0.1:\(port)/qa/article?id=7&utm_source=meta")
        }
        fixtureServer.registerRoute("/qa/list") { _ in .html(listHTML("")) }
        fixtureServer.registerRoute("/qa/article") { _ in .html("<!doctype html><title>Article</title><p>http article</p>") }
        fixtureServer.registerRoute("/qa/other") { _ in .html("<!doctype html><title>Other host</title>") }
        fixtureServer.registerRoute("/qa/hop1") { _ in
            LocalHTTPFixtureServer.HTTPResponse(statusCode: 302, statusText: "Found", headers: ["Location": "/qa/hop2"], body: Data())
        }
        fixtureServer.registerRoute("/qa/hop2") { _ in
            LocalHTTPFixtureServer.HTTPResponse(statusCode: 302, statusText: "Found",
                                                headers: ["Location": "/qa/article?id=6&utm_campaign=end"], body: Data())
        }
        fixtureServer.registerRoute("/qa/forms") { _ in
            .html("""
                <!doctype html><title>Forms</title>
                <form action="/qa/posted?utm_source=post-query" method="post"><input name="a" value="1"><button id="post">post</button></form>
                <form action="/qa/posted" method="get"><input type="hidden" name="utm_source" value="field"><input type="hidden" name="q" value="1"><button id="get">get</button></form>
                """)
        }
        fixtureServer.registerRoute("/qa/posted") { _ in .html("<!doctype html><title>Posted</title>") }
        _ = securePort
    }
}

/// The https fixture's meta-refresh page (`TLSFixtureServer.Response` has no helper for it).
private enum LocalHTTPFixtureServer_metaPlaceholder {
    static func response(target: String) -> TLSFixtureServer.Response {
        .html("Meta", "<meta http-equiv=\"refresh\" content=\"0;url=\(target)\"><p>refreshing</p>")
    }
}
