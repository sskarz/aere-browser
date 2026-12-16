@testable import Aere_Browser
import AppKit
import Foundation
import WebKit
import XCTest

/// (Privacy round 2026-12-10, opt-in) HTTPS-First and link cleaning on real public sites. Without `AERE_REAL_SITES=1`
/// (`tools/e2e.sh --real-sites`) every test skips. Read-only: one load per site, no sign-in, no forms, no cookie
/// banners touched; network trouble is a skip with the reason. Each run prints `REAL-HTTPS` lines (doc table).
@MainActor
final class RealHTTPSAndLinksE2ETests: AereE2ETestCase {
    override func setUpWithError() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["AERE_REAL_SITES"] == "1",
                          "Real-site QA is opt-in: set TEST_RUNNER_AERE_REAL_SITES=1 (loads public websites)")
        try super.setUpWithError()
        HTTPSUpgradePolicy.resetForTests()
    }

    override func tearDownWithError() throws {
        HTTPSUpgradePolicy.resetForTests()
        try super.tearDownWithError()
    }

    /// http://example.com ends on https; http://neverssl.com stays http (exempt: captive-portal helper);
    /// http.badssl.com (https redirects back to http) falls back; expired.badssl.com (expired certificate) falls back
    /// once and is never shown as an upgraded page; a real utm-tagged Wikipedia link loads without the parameters.
    func testRealSitesUpgradeFallBackAndLoseTrackingParameters() async throws {
        try await scenario("http://example.com → https") {
            guard let tab = try await load("http://example.com/") else { return }
            log("example.com", tab)
            XCTAssertEqual(tab.state.url?.scheme, "https")
            XCTAssertEqual(tab.state.httpsUpgradeStatus, .upgraded)
        }
        try await scenario("http://neverssl.com stays http") {
            guard let tab = try await load("http://neverssl.com/") else { return }
            log("neverssl.com", tab)
            XCTAssertEqual(tab.state.url?.scheme, "http")
            XCTAssertEqual(navigation(of: tab).upgradeAttempts, 0, "Exempt: never tried over https")
        }
        try await scenario("http://http.badssl.com (meant for http only)") {
            guard let tab = try await load("http://http.badssl.com/") else { return }
            log("http.badssl.com", tab)
            XCTAssertFalse(tab.state.isLoading)
            XCTAssertNil(tab.state.navigationFailure, "Ends on a page, not an error card")
        }
        try await scenario("http://expired.badssl.com (https with an expired certificate)") {
            guard let tab = try await load("http://expired.badssl.com/") else { return }
            log("expired.badssl.com", tab)
            XCTAssertFalse(tab.state.isLoading)
            // Aere's own attempt fails (-1202) and falls back once; the site's http page then redirects to its own
            // https itself, which ends on WebKit's certificate error (as in Safari / Chrome), never on a page.
            XCTAssertNotEqual(tab.state.httpsUpgradeStatus, .upgraded)
            XCTAssertEqual(navigation(of: tab).fallbacks.count, 1)
            if tab.state.url?.scheme == "https" {
                XCTAssertNotNil(tab.state.navigationFailure, "https here is only ever the certificate error, not a page")
            }
        }
        try await scenario("A utm-tagged Wikipedia link") {
            guard let tab = try await load("https://www.wikipedia.org/?utm_source=aere&utm_medium=test") else { return }
            log("wikipedia.org", tab)
            XCTAssertFalse(tab.state.url?.absoluteString.contains("utm_") ?? true, "At \(String(describing: tab.state.url))")
            XCTAssertEqual(tab.state.url?.host(), "www.wikipedia.org")
        }
        if !unreached.isEmpty { throw XCTSkip("No answer from \(unreached.joined(separator: ", ")); the other sites were checked") }
    }

    /// The sites the network let down: the test ends as skipped, naming them, never as passed.
    private var unreached: [String] = []

    /// The tab, or nil (after printing why) when the network let this one site down twice: that site is skipped,
    /// the others still run.
    private func load(_ address: String) async throws -> BrowserTabHandle? {
        for attempt in 1...2 {
            HTTPSUpgradePolicy.resetForTests()
            let tab = try browser.openTab(url: URL(string: address)!)
            let done = await waitUntil(timeout: 30) { !tab.state.isLoading && tab.state.url != nil }
            try? await Task.sleep(for: .milliseconds(500))
            _ = await waitUntil(timeout: 15) { !tab.state.isLoading }
            let offline = tab.state.navigationFailure.map {
                [NSURLErrorNotConnectedToInternet, NSURLErrorTimedOut, NSURLErrorNetworkConnectionLost].contains($0.code)
            } ?? false
            if done, !offline { return tab }
            print("REAL-HTTPS site=\(address) network-trouble attempt=\(attempt) failure=\(tab.state.navigationFailure?.title ?? "timed out")")
        }
        unreached.append(address)
        return nil
    }

    private func log(_ site: String, _ tab: BrowserTabHandle) {
        let nav = navigation(of: tab)
        print("REAL-HTTPS site=\(site) final=\(tab.state.url?.absoluteString ?? "nil") status=\(tab.state.httpsUpgradeStatus.rawValue) "
              + "attempts=\(nav.upgradeAttempts) fallbacks=\(nav.fallbacks.map { "\($0.authority):\($0.reason)" }) "
              + "failure=\(tab.state.navigationFailure.map { "\($0.domain) \($0.code)" } ?? "none") title=\(tab.state.title.prefix(40))")
    }
}
