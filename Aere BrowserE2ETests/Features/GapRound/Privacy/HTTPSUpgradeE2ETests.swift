@testable import Aere_Browser
import AppKit
import Foundation
import os
import WebKit
import XCTest

/// (Privacy round 2026-12-10) HTTPS-First, as a user meets it: an http address typed into the Command Bar or clicked
/// loads over https when the site offers it, and quietly over http (no error card) when https is broken, hangs or
/// redirects back — once per session per profile, never in a loop. Exempt hosts, the global and per-site switches
/// (the real Site Settings card), relaunch and incognito.
///
/// The fixture server is loopback, which is never upgraded, so `HTTPSUpgradePolicy.setTestOverride` (XCTest host
/// only) makes `127.0.0.1:<fixture port>` eligible and names the https port: a real TLS server whose self-signed
/// certificate is trusted for the test (`TLSFixtureServer`), one with an untrusted certificate, a port that answers
/// without TLS, one that never answers, and a closed one (`PrivacyNetworkFixtures.swift`).
@MainActor
final class HTTPSUpgradeE2ETests: AereE2ETestCase {
    private static var trustedIdentity: PrivacyTestCertificates.Identity?
    private var secure: TLSFixtureServer!
    private var others: [TLSFixtureServer] = []
    private var raws: [RawTCPFixture] = []
    /// Where /hs/to-own-https redirects (read on the fixture server's queue).
    private nonisolated let ownHTTPSPort = OSAllocatedUnfairLock(initialState: 0)

    private var fixturePort: Int { fixtureServer.primaryBaseURL.port ?? 0 }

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
        secure?.stop()
        others.forEach { $0.stop() }
        raws.forEach { $0.stop() }
        try super.tearDownWithError()
    }

    // MARK: Tests

    /// Story: I type `http://<site>/hs/page` and press Return. The site offers https, so the page loads over https
    /// (the plain http page is never even asked for, and Back has no http entry). Then three broken sites: a bad
    /// certificate, a port that answers without TLS, a refused connection — each loads over http with no error card,
    /// and a link on that page goes straight to http (the host is remembered; https isn't tried again).
    func testTypedHTTPAddressLoadsOverHTTPSAndBrokenHTTPSFallsBackOnce() async throws {
        let browser = try browser
        try await scenario("A site with working https: typed http → https, the http page is never requested") {
            upgrade(to: secure.port)
            let tab = try await typeAddress("http://127.0.0.1:\(fixturePort)/hs/page", newTab: true, in: browser)
            let url = "https://127.0.0.1:\(secure.port)/hs/page"
            let loaded = await waitUntil(timeout: 10) { tab.state.url?.absoluteString == url && !tab.state.isLoading }
            XCTAssertTrue(loaded, "Loaded over https (at \(String(describing: tab.state.url)))")
            XCTAssertEqual(tab.state.title, "Secure page")
            XCTAssertEqual(tab.state.httpsUpgradeStatus, .upgraded)
            XCTAssertEqual(tab.state.security, .secure, "The pill shows a closed lock")
            XCTAssertEqual(fixtureServer.requestCount(matchingPath: "/hs/page"), 0, "http was never asked for")
            let history = try webView(of: tab).backForwardList
            XCTAssertNil(history.backItem, "No http entry behind the https page")
            XCTAssertEqual(navigation(of: tab).upgradeAttempts, 1)
        }

        let broken: [(String, () throws -> Int, (PrivacyNavigation.FallbackReason) -> Bool)] = [
            ("bad certificate", {
                let bad = TLSFixtureServer(identity: try PrivacyTestCertificates.makeIdentity())
                try bad.start()
                self.others.append(bad)
                return bad.port
            }, { if case .failed(let domain, let code) = $0 { domain == NSURLErrorDomain && (-1206 ... -1200).contains(code) } else { false } }),
            ("answers without TLS", {
                let garbage = RawTCPFixture(mode: .garbage)
                try garbage.start()
                self.raws.append(garbage)
                return garbage.port
            }, { if case .failed = $0 { true } else { false } }),
            ("connection refused", { try closedLoopbackPort() },
             { if case .failed(let domain, let code) = $0 { domain == NSURLErrorDomain && code == NSURLErrorCannotConnectToHost } else { false } }),
        ]
        for (index, (name, makePort, expectedReason)) in broken.enumerated() {
            try await scenario("Broken https (\(name)): http page, no error card, the host isn't tried again") {
                resetUpgradeState()
                upgrade(to: try makePort())
                let path = "/hs/page?case=\(index)"
                let tab = try await typeAddress("http://127.0.0.1:\(fixturePort)\(path)", newTab: true, in: browser)
                let loaded = await waitUntil(timeout: 10) {
                    tab.state.url?.absoluteString == "http://127.0.0.1:\(self.fixturePort)\(path)" && !tab.state.isLoading
                        && tab.state.title == "Plain page"
                }
                XCTAssertTrue(loaded, "Fell back to http (at \(String(describing: tab.state.url)), \(tab.state.title))")
                XCTAssertNil(tab.state.navigationFailure, "No error card")
                XCTAssertEqual(tab.state.httpsUpgradeStatus, .fellBack)
                XCTAssertEqual(tab.state.security, .notSecure)
                let fallbacks = navigation(of: tab).fallbacks
                XCTAssertEqual(fallbacks.count, 1, navigation(of: tab).events.joined(separator: " | "))
                XCTAssertTrue(fallbacks.last.map { expectedReason($0.reason) } ?? false, "Reason: \(String(describing: fallbacks.last))")

                // A link on the page to the same host: straight to http.
                let attempts = navigation(of: tab).upgradeAttempts
                let clicked = try await clickElement("#again", in: webView(of: tab))
                XCTAssertTrue(clicked)
                let followed = await waitUntil(timeout: 10) {
                    tab.state.url?.query()?.contains("again=1") == true && !tab.state.isLoading
                }
                XCTAssertTrue(followed)
                XCTAssertEqual(tab.state.url?.scheme, "http")
                XCTAssertEqual(navigation(of: tab).upgradeAttempts, attempts, "A remembered host isn't tried again")
                XCTAssertEqual(tab.state.httpsUpgradeStatus, .fellBack)
            }
        }
    }

    /// Story: a site whose https never answers (I wait ~3 s, then get the http page), a site whose https redirects me
    /// back to http (I land on the http page, one https request), and a site that bounces https ↔ http forever (the
    /// tab stops on its own with an error; Aere tried https exactly once).
    func testHangingHTTPSRedirectBackAndRedirectLoopsNeverTrapTheTab() async throws {
        let browser = try browser
        try await scenario("https hangs: http after the fallback timer") {
            HTTPSUpgradePolicy.setTestFallbackTimeout(1.0)
            let hang = RawTCPFixture(mode: .hang)
            try hang.start()
            raws.append(hang)
            upgrade(to: hang.port)
            let started = Date()
            let tab = try await typeAddress("http://127.0.0.1:\(fixturePort)/hs/page", newTab: true, in: browser)
            let loaded = await waitUntil(timeout: 10) { tab.state.url?.scheme == "http" && tab.state.title == "Plain page" }
            XCTAssertTrue(loaded, "Fell back to http after the timer")
            XCTAssertGreaterThanOrEqual(Date().timeIntervalSince(started), 0.9, "Waited for the timer")
            XCTAssertGreaterThanOrEqual(hang.acceptedConnections, 1, "https was really tried")
            XCTAssertEqual(navigation(of: tab).fallbacks.last?.reason, .timedOut)
            XCTAssertNil(tab.state.navigationFailure)
        }
        try await scenario("https redirects back to http on the same host: the http page, no second try") {
            resetUpgradeState()
            upgrade(to: secure.port)
            let tab = try await typeAddress("http://127.0.0.1:\(fixturePort)/hs/back", newTab: true, in: browser)
            let loaded = await waitUntil(timeout: 10) { tab.state.title == "Plain landing" && !tab.state.isLoading }
            XCTAssertTrue(loaded)
            XCTAssertEqual(tab.state.url?.absoluteString, "http://127.0.0.1:\(fixturePort)/hs/landing")
            XCTAssertEqual(navigation(of: tab).fallbacks.last?.reason, .redirectedToHTTP)
            XCTAssertEqual(secure.requestCount(path: "/hs/back"), 1)
            XCTAssertEqual(fixtureServer.requestCount(matchingPath: "/hs/landing"), 1)
            XCTAssertEqual(tab.state.httpsUpgradeStatus, .fellBack)
        }
        try await scenario("A site that bounces https ↔ http: the tab stops by itself, https tried once") {
            resetUpgradeState()
            upgrade(to: secure.port)
            let tab = try await typeAddress("http://127.0.0.1:\(fixturePort)/hs/loop", newTab: true, in: browser)
            try? await Task.sleep(for: .milliseconds(300))
            let settled = await waitUntil(timeout: 20) { !tab.state.isLoading }
            XCTAssertTrue(settled, "The redirect loop ended (WebKit's redirect limit)")
            XCTAssertEqual(navigation(of: tab).upgradeAttempts, 1, "Aere upgraded once: " + navigation(of: tab).events.joined(separator: " | "))
            XCTAssertEqual(navigation(of: tab).fallbacks.count, 1, "and fell back once")
            XCTAssertLessThan(secure.requestCount(path: "/hs/loop") + fixtureServer.requestCount(matchingPath: "/hs/loop"), 45,
                              "Bounded by WebKit's redirect limit")
        }
        // Real-site regression (expired.badssl.com, 2026-12-10): Aere's https attempt fails and falls back; the http
        // page then redirects to the site's own (broken) https. That is the site's choice: one error card, no second
        // fallback, no loop, never shown as upgraded.
        try await scenario("Fallback, then the http page redirects to its own broken https: one error card, no loop") {
            resetUpgradeState()
            let garbage = RawTCPFixture(mode: .garbage)
            try garbage.start()
            raws.append(garbage)
            upgrade(to: garbage.port)
            ownHTTPSPort.withLock { $0 = garbage.port }
            let tab = try await typeAddress("http://127.0.0.1:\(fixturePort)/hs/to-own-https", newTab: true, in: browser)
            let settled = await waitUntil(timeout: 15) { tab.state.navigationFailure != nil && !tab.state.isLoading }
            XCTAssertTrue(settled, "Ends on the error card: " + navigation(of: tab).events.joined(separator: " | "))
            XCTAssertEqual(navigation(of: tab).upgradeAttempts, 1)
            XCTAssertEqual(navigation(of: tab).fallbacks.count, 1)
            XCTAssertNotEqual(tab.state.httpsUpgradeStatus, .upgraded)
            XCTAssertEqual(fixtureServer.requestCount(matchingPath: "/hs/to-own-https"), 1, "The http page was asked for once")
        }
    }

    /// Story: hosts that must never be upgraded (loopback, IP literals, local names, ports, captive portals); the
    /// global switch off; I switch "Upgrade to HTTPS" off for one site in Site Settings (real click) and it stays off
    /// after a relaunch; an incognito window doesn't share the normal profile's memory.
    func testExemptHostsSwitchesRelaunchAndIncognito() async throws {
        try scenario("Never upgraded") {
            for address in ["http://localhost/", "http://app.localhost/", "http://127.0.0.1/", "http://127.1/", "http://[::1]/",
                            "http://10.0.0.1/", "http://192.168.1.1/admin", "http://router/", "http://printer.local/",
                            "http://site.test/", "http://db.internal/", "http://nas.home.arpa/", "http://example.com:8080/",
                            "http://captive.apple.com/hotspot-detect.html", "http://neverssl.com/", "http://www.neverssl.com/",
                            "https://example.com/", "ftp://example.com/"] {
                XCTAssertNil(HTTPSUpgradePolicy.upgradeTarget(for: URL(string: address)!), "\(address) is never upgraded")
            }
            XCTAssertEqual(HTTPSUpgradePolicy.upgradeTarget(for: URL(string: "http://example.com/a?b=1#c")!)?.absoluteString,
                           "https://example.com/a?b=1#c")
            XCTAssertEqual(HTTPSUpgradePolicy.upgradeTarget(for: URL(string: "http://Example.COM:80/")!)?.absoluteString,
                           "https://Example.COM/")
        }
        try await scenario("A loopback page without the test override stays http, nothing tried") {
            let tab = try await openTabAndWait(fixtureURL("/hs/page"))
            XCTAssertEqual(tab.state.url?.scheme, "http")
            XCTAssertEqual(navigation(of: tab).upgradeAttempts, 0)
            XCTAssertEqual(tab.state.httpsUpgradeStatus, .none)
        }
        try await scenario("Global switch off: typed http stays http") {
            upgrade(to: secure.port)
            AereSettings.shared.httpsUpgradeEnabled = false
            defer { AereSettings.shared.httpsUpgradeEnabled = true }
            let tab = try await typeAddress("http://127.0.0.1:\(fixturePort)/hs/page?global=off", newTab: true, in: try browser)
            let loaded = await waitUntil(timeout: 10) { tab.state.title == "Plain page" && !tab.state.isLoading }
            XCTAssertTrue(loaded)
            XCTAssertEqual(tab.state.url?.scheme, "http")
            XCTAssertEqual(secure.requestCount(path: "/hs/page"), 0)
        }

        let storage = UUID()
        try await scenario("Site Settings: switched off for the site (real click), kept after a relaunch") {
            relaunchSession(storageID: storage)
            resetUpgradeState()
            upgrade(to: secure.port)
            let browser = try browser
            let window = try XCTUnwrap(browser.window)
            // The http page on screen (as it would be after a fallback): the card's switch is for this site.
            AereSettings.shared.httpsUpgradeEnabled = false
            let tab = try await openTabAndWait(fixtureURL("/hs/page?site=1"))
            AereSettings.shared.httpsUpgradeEnabled = true
            browser.showSiteSettings()
            let toggle = try XCTUnwrap(driver.findView(identifier: "aere.sitePrivacy.httpsUpgrade", in: window) as? ScribbleToggle,
                                       siteSettingsDiagnosis(browser, window))
            XCTAssertTrue(toggle.isOn, "On (the global default) before")
            try clickView(toggle, in: window)
            XCTAssertFalse(toggle.isOn)
            XCTAssertEqual(PrivacySiteSettings.current?.value(.httpsUpgrade, profile: tab.profile, url: tab.state.url), .flag(false))
            browser.dismissOverlay()

            let again = try await typeAddress("http://127.0.0.1:\(fixturePort)/hs/page?site=2", newTab: false, in: browser)
            let loaded = await waitUntil(timeout: 10) { again.state.url?.query() == "site=2" && !again.state.isLoading }
            XCTAssertTrue(loaded)
            XCTAssertEqual(again.state.url?.scheme, "http", "Not upgraded: switched off for this site")
            XCTAssertEqual(secure.requestCount(path: "/hs/page"), 0)

            relaunchSession(storageID: storage)
            upgrade(to: secure.port)
            let settings = try XCTUnwrap(PrivacySiteSettings.current)
            await settings.whenLoaded()
            let relaunched = try await typeAddress("http://127.0.0.1:\(fixturePort)/hs/page?site=3", newTab: true, in: try self.browser)
            let reloaded = await waitUntil(timeout: 10) { relaunched.state.url?.query() == "site=3" && !relaunched.state.isLoading }
            XCTAssertTrue(reloaded)
            XCTAssertEqual(relaunched.state.url?.scheme, "http", "Still off after a relaunch")
            XCTAssertEqual(secure.requestCount(path: "/hs/page"), 0)
            relaunchSession(storageID: nil)
        }
        try await scenario("Incognito has its own memory: a host that fell back in the normal profile is tried again") {
            resetUpgradeState()
            let bad = TLSFixtureServer(identity: try PrivacyTestCertificates.makeIdentity())
            try bad.start()
            others.append(bad)
            upgrade(to: bad.port)
            let normal = try await typeAddress("http://127.0.0.1:\(fixturePort)/hs/page?who=normal", newTab: true, in: try browser)
            let fellBack = await waitUntil(timeout: 10) { normal.state.title == "Plain page" && normal.state.url?.scheme == "http" }
            XCTAssertTrue(fellBack)
            let incognito = AereAppController.shared.openIncognitoWindow()
            defer { incognito.window?.close() }
            let privateTab = incognito.openTab(url: fixtureURL("/hs/page?who=incognito"))
            let loaded = await waitUntil(timeout: 10) { privateTab.state.title == "Plain page" && !privateTab.state.isLoading }
            XCTAssertTrue(loaded)
            XCTAssertEqual(navigation(of: privateTab).upgradeAttempts, 1, "Incognito tries https itself")
            XCTAssertEqual(navigation(of: privateTab).fallbacks.count, 1)
            XCTAssertNotEqual(privateTab.profile.id, normal.profile.id)
        }
    }

    /// Story: I type `shop.localhost:<port>/hs/page` (no scheme). Aere tries https first; it doesn't answer, so the
    /// http page loads. Typing it again goes straight to http.
    func testTypedAddressWithoutSchemeTriesHTTPSThenHTTP() async throws {
        let browser = try browser
        HTTPSUpgradePolicy.setTestFallbackTimeout(1.0)
        // Make `shop.localhost:<port>` count as an eligible host (the typed https address uses the same port).
        HTTPSUpgradePolicy.setTestOverride(host: "shop.localhost", port: fixturePort, to: (host: "shop.localhost", port: fixturePort))
        let typed = "shop.localhost:\(fixturePort)/hs/page"
        XCTAssertEqual(AddressResolver.url(from: typed)?.scheme, "https", "No scheme typed: https first")
        let tab = try await typeAddress(typed, newTab: true, in: browser)
        let loaded = await waitUntil(timeout: 12) { tab.state.title == "Plain page" && !tab.state.isLoading }
        XCTAssertTrue(loaded, "Fell back to http (at \(String(describing: tab.state.url)))")
        XCTAssertEqual(tab.state.url?.absoluteString, "http://shop.localhost:\(fixturePort)/hs/page")
        XCTAssertEqual(navigation(of: tab).fallbacks.count, 1)
        XCTAssertNil(tab.state.navigationFailure)

        let attempts = navigation(of: tab).upgradeAttempts
        let requests = fixtureServer.requestCount(matchingPath: "/hs/page")
        let again = try await typeAddress(typed, newTab: false, in: browser)
        let second = await waitUntil(timeout: 10) {
            self.fixtureServer.requestCount(matchingPath: "/hs/page") > requests && !again.state.isLoading
        }
        XCTAssertTrue(second)
        XCTAssertEqual(again.state.url?.scheme, "http", "Straight to http the second time")
        XCTAssertEqual(navigation(of: again).upgradeAttempts, attempts)
    }

    // MARK: Helpers

    private func resetUpgradeState() {
        HTTPSUpgradePolicy.resetForTests()
        HTTPSUpgradePolicy.setTestTrustedCertificate(Self.trustedIdentity?.certificateDER)
    }

    /// `http://127.0.0.1:<fixture port>` is upgraded to `https://127.0.0.1:<port>`.
    private func upgrade(to port: Int) {
        HTTPSUpgradePolicy.setTestOverride(host: "127.0.0.1", port: fixturePort, to: (host: "127.0.0.1", port: port))
    }

    private func navigation(of tab: BrowserTabHandle) -> PrivacyNavigation {
        (tab as! WebKitTab).privacyNavigation  // swiftlint:disable:this force_cast
    }

    /// Opens the Command Bar (a new tab, or this tab), types `text` and presses Return; returns the tab it loads in.
    private func typeAddress(_ text: String, newTab: Bool, in browser: BrowserWindowController) async throws -> BrowserTabHandle {
        browser.showCommandBar(newTab ? .newTab : .currentTab)
        try typeInCommandBar(text)
        try commandBarCommand(#selector(NSResponder.insertNewline(_:)))
        return try XCTUnwrap(browser.selectedTab)
    }

    private func siteSettingsDiagnosis(_ browser: BrowserWindowController, _ window: NSWindow) -> String {
        let card = driver.findView(identifier: "aere.sitePermissionsCard", in: window)
        return "card=\(card != nil) controller=\(String(describing: card?.window?.windowController)) "
            + "sub=\(card?.subviews.map { $0.identifier?.rawValue ?? "\(type(of: $0))" } ?? []) "
            + "settings=\(PrivacySiteSettings.current != nil) url=\(String(describing: browser.selectedTab?.state.url))"
    }

    private func clickView(_ view: NSView, in window: NSWindow) throws {
        window.layoutIfNeeded()
        let point = view.convert(NSPoint(x: view.bounds.midX, y: view.bounds.midY), to: nil)
        let root = try XCTUnwrap(window.contentView)
        let hit = root.hitTest(root.superview?.convert(point, from: nil) ?? point)
        XCTAssertTrue(hit === view || hit?.isDescendant(of: view) == true, "The click lands on \(view.identifier?.rawValue ?? "")")
        driver.clickInWindow(at: point, in: window)
    }

    private func registerRoutes() {
        let port = fixturePort
        let securePort = secure.port
        fixtureServer.registerRoute("/hs/page") { _ in
            .html("<!doctype html><title>Plain page</title><p>http</p><a id=\"again\" href=\"/hs/page?again=1\">again</a>")
        }
        let ownHTTPSPort = ownHTTPSPort
        fixtureServer.registerRoute("/hs/to-own-https") { _ in
            LocalHTTPFixtureServer.HTTPResponse(statusCode: 301, statusText: "Moved Permanently",
                                                headers: ["Location": "https://127.0.0.1:\(ownHTTPSPort.withLock { $0 })/hs/page"],
                                                body: Data())
        }
        fixtureServer.registerRoute("/hs/landing") { _ in .html("<!doctype html><title>Plain landing</title><p>landed</p>") }
        fixtureServer.registerRoute("/hs/loop") { _ in
            LocalHTTPFixtureServer.HTTPResponse(statusCode: 301, statusText: "Moved Permanently",
                                                headers: ["Location": "https://127.0.0.1:\(securePort)/hs/loop"], body: Data())
        }
        secure.route("/hs/page") { _ in .html("Secure page", "<p>https</p>") }
        secure.route("/hs/back") { _ in .redirect("http://127.0.0.1:\(port)/hs/landing") }
        secure.route("/hs/loop") { _ in .redirect("http://127.0.0.1:\(port)/hs/loop") }
    }
}
