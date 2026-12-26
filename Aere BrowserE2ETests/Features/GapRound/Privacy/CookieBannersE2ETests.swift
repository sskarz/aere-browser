@testable import Aere_Browser
import AppKit
import Foundation
import WebKit
import XCTest

/// (Privacy round 2026-12-10) Cookie-banner rejection: offline fixtures that imitate fourteen consent platforms prove
/// the handlers reject and never accept (traps included); the switches (Site Settings card, global, incognito,
/// relaunch) and the Content Blocking card line are driven the way a user does.
///
/// User story: a person opens a news site that shows a consent banner. The banner is gone a moment later, with the
/// choice "reject" recorded by the site itself; the Content Blocking card says "Cookie banner rejected (<platform>)".
/// On a site they trust to ask, they open Site Settings, switch "Reject cookie banners" off, reload, and the banner
/// stays. A look-alike banner on a page, or an unknown one, is left alone.
@MainActor
final class CookieBannersE2ETests: AereE2ETestCase {
    private var banners: CookieBannerManager { get throws { try XCTUnwrap(AereAppController.shared.contentServices).cookieBanners } }

    /// The cookie-banner script's schedule runs at a fifth of its real speed in the tests that wait it out (the
    /// hide fallback and the "nothing happened" checks); `waitForCookieSchedule` then waits for the script's own
    /// end-of-schedule message. A fifth, not less: the scaled hide grace (0.52 s) and slots must stay well above an
    /// unscaled page load on a loaded machine. The late banner is timed for real, in CookieBannersQAE2ETests.
    private static let timeScale = 0.2

    override func tearDownWithError() throws {
        AereSettings.shared.cookieBannerRejectionEnabled = true
        CookieBannerManager.setTestTimeScale(nil)
        try super.tearDownWithError()
    }

    // MARK: Fixture routes

    private func registerPages() {
        for entry in CookieBannerFixtures.direct {
            let html = CookieBannerFixtures.page(entry.name, entry.body)
            fixtureServer.registerRoute(entry.path) { _ in .html(html) }
        }
        let frame = fixtureServer.secondaryBaseURL.absoluteString
        let sp = CookieBannerFixtures.page("Sourcepoint",
                                           CookieBannerFixtures.sourcepoint(frameURL: "\(frame)/cb/sp-frame"))
        fixtureServer.registerRoute("/cb/sourcepoint") { _ in .html(sp) }
        let spNoReject = CookieBannerFixtures.page("Sourcepoint no reject",
                                                   CookieBannerFixtures.sourcepoint(frameURL: "\(frame)/cb/sp-frame-noreject"))
        fixtureServer.registerRoute("/cb/sourcepoint-noreject") { _ in .html(spNoReject) }
        let frameHTML = CookieBannerFixtures.sourcepointFrame(withReject: true)
        let frameNoReject = CookieBannerFixtures.sourcepointFrame(withReject: false)
        fixtureServer.registerRoute("/cb/sp-frame") { _ in .html(frameHTML) }
        fixtureServer.registerRoute("/cb/sp-frame-noreject") { _ in .html(frameNoReject) }
        for (name, html) in [
            ("pay", CookieBannerFixtures.sourcepointPayFrame),
            ("purposes", CookieBannerFixtures.sourcepointPurposesFrame(second: "Reject")),
            ("purposes-trap", CookieBannerFixtures.sourcepointPurposesFrame(second: "Reject: allow partners to profile you")),
            ("purposes-agree", CookieBannerFixtures.sourcepointPurposesFrame(second: "Reject", save: "Agree to the selected")),
            ("empty", CookieBannerFixtures.sourcepointEmptySettingsFrame),
        ] {
            let lock = name == "purposes-agree" ? CookieBannerFixtures.sourcepointScrollLock : ""
            let page = CookieBannerFixtures.page("Sourcepoint \(name)", lock + CookieBannerFixtures.sourcepoint(frameURL: "\(frame)/cb/sp-frame-\(name)"))
            fixtureServer.registerRoute("/cb/sourcepoint-\(name)") { _ in .html(page) }
            fixtureServer.registerRoute("/cb/sp-frame-\(name)") { _ in .html(html) }
        }
        let simple: [(String, String, String, String)] = [
            ("/cb/onetrust-settings", "OneTrust settings", CookieBannerFixtures.oneTrustSettings, ""),
            ("/cb/quantcast-settings", "Quantcast settings", CookieBannerFixtures.quantcastSettings, ""),
            ("/cb/cookiebot-settings", "Cookiebot settings", CookieBannerFixtures.cookiebotSettings, ""),
            ("/cb/trap-reject-says-accept", "Trap reject says accept", CookieBannerFixtures.rejectSlotSaysAccept, ""),
            ("/cb/trap-fake-id", "Trap fake id", CookieBannerFixtures.fakeId, ""),
            ("/cb/trap-fake-body", "Trap fake body", "", "id=\"onetrust-banner-sdk\""),
            ("/cb/unknown", "Unknown banner", CookieBannerFixtures.unknownBanner, ""),
            ("/cb/scroll-lock", "Scroll lock", CookieBannerFixtures.acceptOnlyWithScrollLock, "style=\"overflow:hidden\""),
            ("/cb/none", "No banner", "<button id=\"acc\" onclick=\"ACC()\">Accept all cookies</button>", ""),
        ]
        for (path, title, body, attributes) in simple {
            let html = CookieBannerFixtures.page(title, body, bodyAttributes: attributes)
            fixtureServer.registerRoute(path) { _ in .html(html) }
        }
    }

    // MARK: Helpers

    /// The documented id is camelCase; until the card's fix merges the card still uses the column's raw value.
    private var privacyToggleID: String {
        driver.findView(identifier: "aere.sitePrivacy.cookieBanners", in: driver.mainWindow()!) != nil
            ? "aere.sitePrivacy.cookieBanners" : "aere.sitePrivacy.cookie_banners"
    }

    private func open(_ path: String, secondary: Bool = false) async throws -> (tab: WebKitTab, web: WKWebView) {
        let tab = try await openTabAndWait(fixtureURL(path, secondary: secondary))
        let webKitTab = try XCTUnwrap(tab as? WebKitTab)
        return (webKitTab, try webView(of: tab))
    }

    private func clicks(_ web: WKWebView) async throws -> [String] {
        try await evaluateJavaScript("window.__clicks", in: web) as? [String] ?? []
    }

    private func result(_ web: WKWebView) async throws -> String? {
        try await evaluateJavaScript("window.__result || null", in: web) as? String
    }

    private func handled(_ tab: WebKitTab, timeout: TimeInterval = 8) async throws -> CookieBannerManager.Result? {
        let manager = try banners
        _ = await waitUntil(timeout: timeout) { !manager.results(for: tab.id).isEmpty }
        return manager.results(for: tab.id).first
    }

    private func gone(_ web: WKWebView, selector: String) async throws -> Bool {
        try await evaluateJavaScript("""
            (() => { const e = document.querySelector('\(selector)'); return !e || getComputedStyle(e).display === 'none'; })()
            """, in: web) as? Bool ?? false
    }

    // MARK: Tests

    /// Every platform: its banner goes, the site recorded "rejected", only the reject button was pressed, the manager
    /// and the card name the platform. Includes the shadow-DOM (Usercentrics) and cross-origin iframe (Sourcepoint) cases.
    func testEveryPlatformIsRejectedAndNeverAccepted() async throws {
        registerPages()
        var cases = CookieBannerFixtures.direct.map { ($0.name, $0.path) }
        cases.append(("Sourcepoint", "/cb/sourcepoint"))
        for (name, path) in cases {
            try await scenario("\(name) is rejected") {
                let (tab, web) = try await open(path)
                let outcome = try await handled(tab)
                XCTAssertEqual(outcome, CookieBannerManager.Result(cmp: name, outcome: .rejected), "\(name): \(String(describing: outcome))")
                let seen = try await result(web)
                XCTAssertEqual(seen, "rejected", "\(name): the site recorded a reject, got \(String(describing: seen))")
                let log = try await clicks(web)
                XCTAssertEqual(log.count, 1, "\(name): exactly one click: \(log)")
                XCTAssertFalse(log.contains("acc"), "\(name): the accept button was pressed")
                let kept = try await text("#content", in: tab)
                XCTAssertEqual(kept, "Article text that must stay visible.")
            }
        }
        // The card names it.
        let browser = try browser
        let tab = try XCTUnwrap(browser.selectedTab as? WebKitTab)
        XCTAssertEqual(try banners.summary(for: tab.id), "Cookie banner rejected (Sourcepoint)")
    }

    /// No reject button: settings, untick every non-essential switch (the essential one stays), save; "Allow All" untouched.
    func testSettingsPathUntickesNonEssentialThenSaves() async throws {
        registerPages()
        try await scenario("OneTrust: Cookies Settings → untick → Confirm My Choices") {
            let (tab, web) = try await open("/cb/onetrust-settings")
            let outcome = try await handled(tab)
            XCTAssertEqual(outcome?.outcome, .rejected, "\(String(describing: outcome))")
            let seen = try await result(web)
            XCTAssertEqual(seen, "saved:t-analytics=false,t-ads=false,t-essential=true")
            let log = try await clicks(web)
            XCTAssertEqual(log, ["onetrust-pc-btn-handler", "t-analytics", "t-ads", "save"], "\(log)")
        }
        try await scenario("Quantcast: MORE OPTIONS → switches off → SAVE & EXIT") {
            let (tab, web) = try await open("/cb/quantcast-settings")
            let outcome = try await handled(tab)
            XCTAssertEqual(outcome, CookieBannerManager.Result(cmp: "Quantcast", outcome: .rejected))
            let seen = try await result(web)
            XCTAssertEqual(seen, "saved:t-purposes=false,t-vendors=false")
            let log = try await clicks(web)
            XCTAssertFalse(log.contains("acc"), "\(log)")
        }
        try await scenario("Cookiebot: Customize → untick → Allow selection (not Allow all)") {
            let (tab, web) = try await open("/cb/cookiebot-settings")
            let outcome = try await handled(tab)
            XCTAssertEqual(outcome, CookieBannerManager.Result(cmp: "Cookiebot", outcome: .rejected))
            let seen = try await result(web)
            XCTAssertEqual(seen, "saved:t-prefs=false,t-stats=false,t-marketing=false")
            let log = try await clicks(web)
            XCTAssertFalse(log.contains("acc"), "\(log)")
        }
    }

    /// Traps: nothing is accepted; an identified platform with no reject path gets only its container hidden (and the
    /// scroll lock lifted); anything unknown or fake is left alone.
    func testTrapsNothingIsAcceptedAndOnlyKnownContainersAreHidden() async throws {
        useCookieTestSchedule(Self.timeScale)
        registerPages()
        try await scenario("The reject slot says Accept: not pressed, container hidden") {
            let (tab, web) = try await open("/cb/trap-reject-says-accept")
            let outcome = try await handled(tab)
            XCTAssertEqual(outcome, CookieBannerManager.Result(cmp: "OneTrust", outcome: .hidden))
            let log = try await clicks(web)
            XCTAssertEqual(log, [], "Nothing pressed: \(log)")
            let resultText = try await result(web)
            XCTAssertNil(resultText)
            let hidden = try await gone(web, selector: "#onetrust-consent-sdk")
            XCTAssertTrue(hidden)
            XCTAssertEqual(try banners.summary(for: tab.id), "Cookie banner hidden (OneTrust)")
        }
        try await scenario("Accept-only platform with a scroll lock: hidden and the page scrolls again") {
            let (tab, web) = try await open("/cb/scroll-lock")
            let outcome = try await handled(tab)
            XCTAssertEqual(outcome, CookieBannerManager.Result(cmp: "Cookiebot", outcome: .hidden))
            let log = try await clicks(web)
            XCTAssertEqual(log, [])
            let overflow = try await evaluateJavaScript("getComputedStyle(document.body).overflow", in: web) as? String
            XCTAssertNotEqual(overflow, "hidden", "The lock the banner left is lifted")
        }
        try await scenario("Sourcepoint frame without a reject path: container hidden, accept not pressed") {
            let (tab, web) = try await open("/cb/sourcepoint-noreject")
            let outcome = try await handled(tab)
            XCTAssertEqual(outcome, CookieBannerManager.Result(cmp: "Sourcepoint", outcome: .hidden))
            // The frame's own run loop can still press after the main frame hid the container: wait until it ended
            // too, so "nothing pressed" is final.
            try await waitForCookieSchedule(of: tab)
            let log = try await clicks(web)
            XCTAssertEqual(log, [])
            let hidden = try await gone(web, selector: "#sp_message_container_9")
            XCTAssertTrue(hidden)
        }
        for (name, title, pressed) in [("pay", "Yes or pay, settings that can't be saved without a yes", ["settings", "a", "b"]),
                                       ("purposes-trap", "One of the Rejects says something else: nothing is saved", ["a"]),
                                       ("purposes-agree", "Saving would say yes (zeit.de): nothing is pressed, and the page scrolls again", []),
                                       ("empty", "Nothing to refuse has loaded: nothing is saved", [])] {
            try await scenario(title) {
                let (tab, web) = try await open("/cb/sourcepoint-\(name)")
                let outcome = try await handled(tab)
                XCTAssertEqual(outcome, CookieBannerManager.Result(cmp: "Sourcepoint", outcome: .hidden))
                try await waitForCookieSchedule(of: tab)
                let log = try await clicks(web)
                XCTAssertEqual(log, pressed)
                let hidden = try await gone(web, selector: "#sp_message_container_9")
                XCTAssertTrue(hidden)
                let position = try await evaluateJavaScript("getComputedStyle(document.body).position", in: web) as? String
                XCTAssertEqual(position, "static")
            }
        }
        try await scenario("A Reject for every purpose: all of them, what is switched on beside them, then saved") {
            let (tab, web) = try await open("/cb/sourcepoint-purposes")
            let outcome = try await handled(tab)
            XCTAssertEqual(outcome, CookieBannerManager.Result(cmp: "Sourcepoint", outcome: .rejected))
            let log = try await clicks(web)
            XCTAssertEqual(log, ["a", "b", "save false"])
        }
        try await scenario("Hostile: a page element with a platform id and an accept-only button") {
            let (tab, web) = try await open("/cb/trap-fake-id")
            try await waitForCookieSchedule(of: tab)
            XCTAssertTrue(try banners.results(for: tab.id).isEmpty || (try banners.results(for: tab.id).first?.outcome == .hidden))
            let log = try await clicks(web)
            XCTAssertEqual(log, [], "The accept button is never pressed")
        }
        try await scenario("Hostile: the body claims a platform id: the page is not hidden") {
            let (tab, web) = try await open("/cb/trap-fake-body")
            try await waitForCookieSchedule(of: tab)
            let visible = try await evaluateJavaScript("getComputedStyle(document.body).display", in: web) as? String
            XCTAssertNotEqual(visible, "none")
            XCTAssertTrue(try banners.results(for: tab.id).isEmpty)
        }
        try await scenario("An unknown banner with its own Reject button is left alone") {
            let (tab, web) = try await open("/cb/unknown")
            try await waitForCookieSchedule(of: tab)
            let log = try await clicks(web)
            XCTAssertEqual(log, [])
            let still = try await gone(web, selector: "#our-own-cookie-notice")
            XCTAssertFalse(still, "Not hidden either")
            XCTAssertTrue(try banners.results(for: tab.id).isEmpty)
        }
        try await scenario("A page with no banner: nothing happens") {
            let (tab, web) = try await open("/cb/none")
            try await waitForCookieSchedule(of: tab)
            let log = try await clicks(web)
            XCTAssertEqual(log, [])
            XCTAssertTrue(try banners.results(for: tab.id).isEmpty)
        }
    }

    /// Site Settings switch (real clicks on the card), global switch, second site unaffected, incognito, relaunch.
    func testSwitchesPerSiteGlobalIncognitoAndRelaunch() async throws {
        useCookieTestSchedule(Self.timeScale)
        let storage = UUID()
        var window = relaunchSession(storageID: storage, arguments: ["-AppleInterfaceStyle", "Light"])
        registerPages()
        var browser = try self.browser

        // Site A (127.0.0.1) has it switched off in Site Settings; site B (localhost) still rejects.
        let (tabA, webA) = try await open("/cb/onetrust")
        let first = try await handled(tabA)
        XCTAssertEqual(first?.outcome, .rejected, "On by default")
        XCTAssertNotNil(PrivacySiteSettings.current, "privacy settings exist")
        XCTAssertNotNil(browser.selectedTab, "selected tab")
        XCTAssertNotNil(browser.selectedTab.flatMap { Workspace.origin(of: $0.state.url) }, "origin \(String(describing: browser.selectedTab?.state.url))")
        browser.showSiteSettings()
        _ = await waitUntil { self.driver.findView(identifier: "aere.sitePermissionsCard", in: window) != nil || self.driver.findView(identifier: self.privacyToggleID, in: window) != nil }
        let switchA = try toggle(privacyToggleID, in: window)
        XCTAssertTrue(switchA.isOn)
        switchA.performClick(nil)
        XCTAssertFalse(try toggle(privacyToggleID, in: window).isOn)
        browser.dismissOverlay()
        _ = webA
        let (reloadedA, reloadedWebA) = try await open("/cb/onetrust")
        try await waitForCookieSchedule(of: reloadedA)
        let loggedA = try await clicks(reloadedWebA)
        XCTAssertEqual(loggedA, [], "Switched off for this site: the banner stays")
        XCTAssertTrue(try banners.results(for: reloadedA.id).isEmpty)
        let (tabB, _) = try await open("/cb/onetrust", secondary: true)
        let other = try await handled(tabB)
        XCTAssertEqual(other?.outcome, .rejected, "Another site is unaffected")

        // Global switch off: site B stays too.
        AereSettings.shared.cookieBannerRejectionEnabled = false
        let (tabC, webC) = try await open("/cb/cookieyes", secondary: true)
        try await waitForCookieSchedule(of: tabC)
        let loggedC = try await clicks(webC)
        XCTAssertEqual(loggedC, [])
        XCTAssertTrue(try banners.results(for: tabC.id).isEmpty)
        AereSettings.shared.cookieBannerRejectionEnabled = true

        // Incognito rejects too (protective).
        let incognito = AereAppController.shared.openIncognitoWindow()
        let incognitoTab = incognito.openTab(url: fixtureURL("/cb/iubenda", secondary: true))
        let manager = try banners
        let incognitoHandled = await waitUntil(timeout: 10) { !manager.results(for: incognitoTab.id).isEmpty }
        XCTAssertTrue(incognitoHandled, "Incognito rejects the banner too")
        incognito.window?.close()

        // The site's answer survives a relaunch.
        try XCTUnwrap(browser.workspace.store).flush()
        window = relaunchSession(storageID: storage, arguments: ["-AppleInterfaceStyle", "Light"])
        registerPages()
        browser = try self.browser
        let (tabD, webD) = try await open("/cb/onetrust")
        try await waitForCookieSchedule(of: tabD)
        let loggedD = try await clicks(webD)
        XCTAssertEqual(loggedD, [], "Still off for site A after a relaunch")
        XCTAssertTrue(try banners.results(for: tabD.id).isEmpty)
        // Back on again from the card: the next load rejects.
        browser.showSiteSettings()
        _ = await waitUntil { self.driver.findView(identifier: self.privacyToggleID, in: window) != nil }
        try toggle(privacyToggleID, in: window).performClick(nil)
        browser.dismissOverlay()
        let (tabE, _) = try await open("/cb/onetrust")
        let again = try await handled(tabE)
        XCTAssertEqual(again?.outcome, .rejected)
    }

    /// The Content Blocking card line: rejected / hidden names the platform, it resets on the next page.
    func testContentBlockingCardShowsAndResetsTheLine() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        registerPages()
        let browser = try self.browser
        let (tab, _) = try await open("/cb/didomi")
        _ = try await handled(tab)
        try runCommand("content blocking", in: browser)
        let label = try XCTUnwrap(driver.findView(identifier: "aere.cookieBannersHandled", in: window) as? NSTextField)
        XCTAssertEqual(label.stringValue, "Cookie banner rejected (Didomi)")
        saveSnapshot(window: window, "privacy-cookie-banners-card")
        browser.dismissOverlay()
        let (next, _) = try await open("/cb/none")
        try runCommand("content blocking", in: browser)
        let after = try XCTUnwrap(driver.findView(identifier: "aere.cookieBannersHandled", in: window) as? NSTextField)
        _ = next
        XCTAssertEqual(after.stringValue, "No cookie banner handled on this page.")
    }
}
