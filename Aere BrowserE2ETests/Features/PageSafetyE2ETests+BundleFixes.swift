@testable import Aere_Browser
import AppKit
import Foundation
import Security
import WebKit
import XCTest

/// (Bundle fixes 2026-12-13) The beta 26 review's safety fixes on the page cards:
/// • A host that asked to always be visited securely (HSTS), or whose top-level domain is preloaded, gets no "Visit
///   anyway" on the certificate card, a plain line saying why, and `visitDespiteCertificate` refuses. The list is kept
///   per profile, saved with its expiry, never saved for a private window, and goes with Forget This Site / Clear
///   Browsing Data. "Visit anyway" holds for one host AND port.
/// • A wrong HTTP sign-in password is never saved: a background request's sheet doesn't offer "Remember in
///   Passwords"; a page's 403 drops the waiting save, so the next page of the site can't save it.
extension PageSafetyE2ETests {
    // MARK: HSTS

    func testStrictTransportHostsGetNoVisitAnyway() async throws {
        try scenario("header parsing, preload list, subdomains, expiry") { try caseStrictTransportRules() }
        try await scenario("a site that sent HSTS: no visit anyway, saved, forgotten") { try await caseStrictHostCard() }
        try await scenario("private window: kept in memory only") { try await casePrivateWindowNeverSaved() }
        try await scenario("visit anyway holds for one port") { try await caseExceptionIsPerPort() }
    }

    private func caseStrictTransportRules() throws {
        XCTAssertEqual(StrictTransportHeader.parse("max-age=31536000; includeSubDomains"),
                       StrictTransportHeader(maxAge: 31_536_000, includeSubdomains: true))
        XCTAssertEqual(StrictTransportHeader.parse("MAX-AGE=\"600\""), StrictTransportHeader(maxAge: 600, includeSubdomains: false))
        XCTAssertEqual(StrictTransportHeader.parse("max-age=600; preload; foo=bar")?.maxAge, 600, "Unknown directives ignored")
        XCTAssertNil(StrictTransportHeader.parse("includeSubDomains"), "max-age is required")
        XCTAssertNil(StrictTransportHeader.parse("max-age=abc"))
        XCTAssertNil(StrictTransportHeader.parse("max-age=-1"))
        XCTAssertNil(StrictTransportHeader.parse("max-age=1; max-age=2"), "A directive twice makes it invalid")
        XCTAssertEqual(StrictTransportHeader.parse("max-age=600; includeSubDomains, max-age=31536000"),
                       StrictTransportHeader(maxAge: 600, includeSubdomains: true), "A header sent twice: the first counts")

        for host in ["my.app", "WWW.Example.DEV", "bank.bank", "x.page.", "notes.zip", "a.b.foo"] {
            XCTAssertTrue(StrictTransportPreload.covers(host), host)
        }
        for host in ["example.com", "app", "apple.com", "dev.example.com", "localhost", "127.0.0.1"] {
            XCTAssertFalse(StrictTransportPreload.covers(host), host)
        }

        let list = StrictTransportHosts(root: nil)
        let profile = UUID(), other = UUID()
        let now = Date()
        list.record(header: "max-age=600; includeSubDomains", for: URL(string: "https://Secure.Example.com/a"),
                    profileID: profile, persistent: true, now: now)
        list.record(header: "max-age=600", for: URL(string: "https://plain.example.org/"), profileID: profile,
                    persistent: true, now: now)
        list.record(header: "max-age=600", for: URL(string: "http://cleartext.example.net/"), profileID: profile,
                    persistent: true, now: now)
        list.record(header: "max-age=600", for: URL(string: "https://10.0.0.1/"), profileID: profile, persistent: true, now: now)
        XCTAssertTrue(list.isStrict(host: "secure.example.com", profileID: profile))
        XCTAssertTrue(list.isStrict(host: "deep.a.secure.example.com", profileID: profile), "includeSubDomains")
        XCTAssertTrue(list.isStrict(host: "plain.example.org", profileID: profile))
        XCTAssertFalse(list.isStrict(host: "sub.plain.example.org", profileID: profile), "No includeSubDomains")
        XCTAssertFalse(list.isStrict(host: "example.com", profileID: profile), "A parent isn't covered by its child")
        XCTAssertFalse(list.isStrict(host: "cleartext.example.net", profileID: profile), "Never from plain http")
        XCTAssertFalse(list.isStrict(host: "10.0.0.1", profileID: profile), "Never for an IP address")
        // (Nightly 2026-12-15, old SEC-W4) It only refuses "Visit anyway": what any profile learned counts, so a private
        // window, a private sign-in or a new profile (no entries of its own) gets no way past a known HSTS host either.
        XCTAssertTrue(list.isStrict(host: "secure.example.com", profileID: other), "Any profile's entries count")
        XCTAssertTrue(list.isStrict(host: "deep.secure.example.com", profileID: UUID()), "includeSubDomains, a new profile")
        XCTAssertFalse(list.isStrict(host: "sub.plain.example.org", profileID: other), "No includeSubDomains, another profile")
        XCTAssertFalse(list.isStrict(host: "secure.example.com", profileID: profile, now: now.addingTimeInterval(601)),
                       "Expires after max-age")
        list.record(header: "max-age=0", for: URL(string: "https://plain.example.org/"), profileID: profile, persistent: true)
        XCTAssertFalse(list.isStrict(host: "plain.example.org", profileID: profile), "max-age=0 removes it")
        XCTAssertTrue(list.isStrict(host: "anything.dev", profileID: other), "A preloaded top-level domain, any profile")
    }

    /// A trusted https page on `localhost` that sends HSTS; then the same host (another port) with a bad certificate.
    private func caseStrictHostCard() async throws {
        let storageID = UUID()
        let window = relaunchSession(storageID: storageID, arguments: ["-AppleInterfaceStyle", "Light"])
        let good = try TLSFixtureServer(identity: PrivacyTestCertificates.makeIdentity())
        good.route("/") { _ in
            var response = TLSFixtureServer.Response.html("Strict Page", "<p>always https</p>")
            response.headers["Strict-Transport-Security"] = "max-age=300; includeSubDomains"
            return response
        }
        try good.start()
        defer { good.stop() }
        HTTPSUpgradePolicy.setTestTrustedCertificate(good.identity.certificateDER)
        defer { HTTPSUpgradePolicy.setTestTrustedCertificate(nil) }
        let tab = try XCTUnwrap(try browser.openTab(url: try XCTUnwrap(URL(string: "https://localhost:\(good.port)/"))) as? WebKitTab)
        let loaded = await waitForLoad(of: tab, title: "Strict Page")
        XCTAssertTrue(loaded, "The trusted page loads (\(String(describing: tab.state.navigationFailure)))")
        let profileID = tab.profile.id
        let list = StrictTransportHosts.current
        XCTAssertEqual(list.hosts(profileID: profileID)["localhost"]?.includeSubdomains, true, "The page's header is recorded")
        XCTAssertTrue(list.isStrict(host: "localhost", profileID: profileID))

        // Saved with its expiry: a fresh read of the storage folder has it.
        StrictTransportHosts.waitForSaves()
        let reread = StrictTransportHosts(root: list.root)
        XCTAssertTrue(reread.isStrict(host: "localhost", profileID: profileID), "Saved for the next launch")

        // The same host on another port with a certificate nobody vouches for.
        HTTPSUpgradePolicy.setTestTrustedCertificate(nil)
        let bad = try TLSFixtureServer(identity: PrivacyTestCertificates.makeIdentity())
        bad.route("/") { _ in .html("Bad Page", "") }
        try bad.start()
        defer { bad.stop() }
        tab.load(try XCTUnwrap(URL(string: "https://localhost:\(bad.port)/")))
        let read = await waitUntil(timeout: 8) { tab.state.navigationFailure?.certificate != nil }
        XCTAssertTrue(read, "The certificate card shows")
        XCTAssertEqual(tab.state.navigationFailure?.certificate?.isStrictTransport, true)
        let drawn = await waitUntil(timeout: 8) { self.driver.findView(identifier: "aere.certificateDetailsButton", in: window) != nil }
        XCTAssertTrue(drawn, "The certificate card offers Show details")
        try realPress("aere.certificateDetailsButton", in: window)
        let details = try XCTUnwrap(driver.findView(identifier: "aere.certificateDetails", in: window) as? NSTextField)
        XCTAssertFalse(details.isHidden)
        XCTAssertTrue(details.stringValue.contains("signed its own certificate"), "The problem is still shown: \(details.stringValue)")
        XCTAssertTrue(details.stringValue.contains(CertificateProblem.strictTransportNote), details.stringValue)
        XCTAssertNil(driver.findView(identifier: "aere.certificateVisitAnywayButton", in: window), "No Visit anyway")
        await saveComposedSnapshot(window: window, "bundle-fixes-hsts-card")
        XCTAssertFalse(tab.visitDespiteCertificate(), "Refused for an HSTS host")
        XCTAssertFalse(CertificateExceptions.hasException(profileID: profileID, host: "localhost", port: bad.port))
        XCTAssertEqual(bad.requestCount(path: "/"), 0, "Nothing was loaded past the warning")

        // Forget This Site and Clear Browsing Data forget it.
        try await workspace.forgetSite(host: "localhost", profileID: profileID)
        XCTAssertFalse(list.isStrict(host: "localhost", profileID: profileID), "Forget This Site")
        list.record(header: "max-age=300", for: URL(string: "https://localhost/"), profileID: profileID, persistent: true)
        XCTAssertTrue(list.isStrict(host: "localhost", profileID: profileID))
        try await workspace.clearBrowsingData(profileID: profileID, since: Date().addingTimeInterval(-3600), history: false,
                                              siteData: true, cache: false)
        XCTAssertFalse(list.isStrict(host: "localhost", profileID: profileID), "Clear Browsing Data (last hour)")
        StrictTransportHosts.waitForSaves()
        XCTAssertFalse(StrictTransportHosts(root: list.root).isStrict(host: "localhost", profileID: profileID),
                       "Gone from the saved file too")
    }

    private func casePrivateWindowNeverSaved() async throws {
        relaunchSession(storageID: UUID(), arguments: ["-AppleInterfaceStyle", "Light"])
        let server = try TLSFixtureServer(identity: PrivacyTestCertificates.makeIdentity())
        server.route("/") { _ in
            var response = TLSFixtureServer.Response.html("Private Strict", "")
            response.headers["Strict-Transport-Security"] = "max-age=300"
            return response
        }
        try server.start()
        defer { server.stop() }
        HTTPSUpgradePolicy.setTestTrustedCertificate(server.identity.certificateDER)
        defer { HTTPSUpgradePolicy.setTestTrustedCertificate(nil) }
        let incognito = AereAppController.shared.openIncognitoWindow()
        let tab = try XCTUnwrap(try incognito.openTab(url: try XCTUnwrap(URL(string: "https://localhost:\(server.port)/"))) as? WebKitTab)
        let loaded = await waitForLoad(of: tab, title: "Private Strict")
        XCTAssertTrue(loaded)
        let profileID = tab.profile.id
        XCTAssertTrue(tab.profile.isIncognito)
        let list = StrictTransportHosts.current
        XCTAssertTrue(list.isStrict(host: "localhost", profileID: profileID), "Used while the window is open")
        StrictTransportHosts.waitForSaves()
        XCTAssertFalse(StrictTransportHosts(root: list.root).isStrict(host: "localhost", profileID: profileID),
                       "Never written to disk")
        let file = try XCTUnwrap(list.root).appendingPathComponent(StrictTransportHosts.fileName)
        let saved = (try? String(contentsOf: file, encoding: .utf8)) ?? ""
        XCTAssertFalse(saved.contains(profileID.uuidString), "The private profile isn't in the file")
        incognito.window?.close()
        XCTAssertFalse(list.isStrict(host: "localhost", profileID: profileID), "Gone with the window")
    }

    /// "Visit anyway" on one port doesn't cover the same host and certificate on another port.
    private func caseExceptionIsPerPort() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let identity = try PrivacyTestCertificates.makeIdentity()
        let first = try TLSFixtureServer(identity: identity)
        first.route("/") { _ in .html("Port One", "") }
        try first.start()
        defer { first.stop() }
        let second = try TLSFixtureServer(identity: identity)
        second.route("/") { _ in .html("Port Two", "") }
        try second.start()
        defer { second.stop() }
        let tab = try XCTUnwrap(try browser.openTab(url: try XCTUnwrap(URL(string: "https://127.0.0.1:\(first.port)/"))) as? WebKitTab)
        let card = await waitUntil(timeout: 8) { tab.state.navigationFailure?.certificate != nil }
        XCTAssertTrue(card)
        XCTAssertEqual(tab.state.navigationFailure?.certificate?.isStrictTransport, false, "An IP address is never HSTS")
        let drawn = await waitUntil(timeout: 8) { self.driver.findView(identifier: "aere.certificateDetailsButton", in: window) != nil }
        XCTAssertTrue(drawn, "The certificate card offers Show details")
        try realPress("aere.certificateDetailsButton", in: window)
        try realPress("aere.certificateVisitAnywayButton", in: window)
        let loaded = await waitForLoad(of: tab, title: "Port One")
        XCTAssertTrue(loaded, "Visit anyway opens port one")
        XCTAssertTrue(CertificateExceptions.hasException(profileID: tab.profile.id, host: "127.0.0.1", port: first.port))
        XCTAssertFalse(CertificateExceptions.hasException(profileID: tab.profile.id, host: "127.0.0.1", port: second.port))
        tab.load(try XCTUnwrap(URL(string: "https://127.0.0.1:\(second.port)/")))
        let askedAgain = await waitUntil(timeout: 8) { tab.state.navigationFailure?.certificate != nil }
        XCTAssertTrue(askedAgain, "Same host and certificate, another port: asks again")
        XCTAssertEqual(second.requestCount(path: "/"), 0)
    }

    // MARK: HTTP sign-in: a wrong password is never saved

    func testWrongHTTPPasswordIsNeverSaved() async throws {
        try await scenario("page: wrong password answered 403 drops the save") { try await casePage403DropsSave() }
        try await scenario("background request: no Remember, nothing saved") { try await caseBackgroundRequestOffersNoRemember() }
    }

    /// `/auth403`: no login → 401 asking; the right one → "Welcome"; any other → 403 (no new question).
    private func registerForbiddenRoute() {
        let expected = "Basic " + Data("alice:Fake-pass-1".utf8).base64EncodedString()
        fixtureServer.registerRoute("/auth403") { request in
            if request.headers["authorization"] == expected {
                return .html("<!doctype html><title>Welcome</title><p id=ok>Signed in</p>")
            }
            if request.headers["authorization"] != nil {
                return .html("<!doctype html><title>Forbidden</title><p>No</p>", statusCode: 403, statusText: "Forbidden")
            }
            return .html("<!doctype html><title>Need login</title>", statusCode: 401, statusText: "Unauthorized",
                         headers: ["WWW-Authenticate": "Basic realm=\"Forbidden fixture\""])
        }
    }

    private func savedLogins(_ profileID: UUID) async throws -> [SavedLogin] {
        let origin = try XCTUnwrap(PasswordPolicy.origin(of: fixtureURL("/")))
        return try await passwordManager.logins(profileID: profileID).filter { $0.origin == origin }
    }

    private func casePage403DropsSave() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        registerForbiddenRoute()
        let tab = try XCTUnwrap(try browser.openTab(url: fixtureURL("/auth403")) as? WebKitTab)
        let sheet = await waitUntil(timeout: 8) { self.driver.findView(identifier: "aere.httpAuthSheet", in: window) != nil }
        XCTAssertTrue(sheet)
        XCTAssertNotNil(driver.findView(identifier: "aere.httpAuthRemember", in: window), "A page load may remember")
        try typeInto("aere.httpAuthUsername", "alice", in: window)
        try typeInto("aere.httpAuthPassword", "wrong-pass", in: window)
        try realPress("aere.httpAuthRemember", in: window)
        driver.pressReturn(in: window)
        let forbidden = await waitForLoad(of: tab, title: "Forbidden")
        XCTAssertTrue(forbidden, "The site answers the wrong password with 403")
        XCTAssertNil(tab.pendingHTTPLoginSave, "The 403 dropped the waiting save")
        tab.load(fixtureURL("/page-a?title=Next"))
        let next = await waitForLoad(of: tab, title: "Next")
        XCTAssertTrue(next)
        try await Task.sleep(for: .milliseconds(400))
        let saved = try await savedLogins(tab.profile.id)
        XCTAssertTrue(saved.isEmpty, "The wrong password was never saved: \(saved.map(\.username))")
    }

    private func caseBackgroundRequestOffersNoRemember() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        registerForbiddenRoute()
        let opened = try await openTabAndWait(fixtureURL("/page-a?title=Start"))
        let tab = try XCTUnwrap(opened as? WebKitTab)
        _ = try await js("window.__status = 0; fetch('/auth403').then(r => { window.__status = r.status; }); 0", in: tab)
        let sheet = await waitUntil(timeout: 8) { self.driver.findView(identifier: "aere.httpAuthSheet", in: window) != nil }
        XCTAssertTrue(sheet, "The page's own request may still ask")
        XCTAssertNil(driver.findView(identifier: "aere.httpAuthRemember", in: window),
                     "No Remember: the answer to a background request isn't seen by Aere")
        try typeInto("aere.httpAuthUsername", "alice", in: window)
        try typeInto("aere.httpAuthPassword", "wrong-pass", in: window)
        driver.pressReturn(in: window)
        let got403 = await waitUntilAsync(timeout: 8) { ((try? await self.js("window.__status", in: tab)) as? Int) == 403 }
        XCTAssertTrue(got403, "The request got the site's 403")
        XCTAssertNil(tab.pendingHTTPLoginSave)
        tab.load(fixtureURL("/page-a?title=Next"))
        let next = await waitForLoad(of: tab, title: "Next")
        XCTAssertTrue(next)
        try await Task.sleep(for: .milliseconds(400))
        let saved = try await savedLogins(tab.profile.id)
        XCTAssertTrue(saved.isEmpty, "Nothing saved: \(saved.map(\.username))")
    }
}
