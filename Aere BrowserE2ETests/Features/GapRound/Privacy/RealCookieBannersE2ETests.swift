@testable import Aere_Browser
import AppKit
import Foundation
import WebKit
import XCTest

/// (Privacy round 2026-12-10) Opt-in (`tools/e2e.sh --real-sites`): loads EU-facing news sites once each, waits for a
/// consent banner, and records which platform the handlers recognised and whether it was rejected, hidden or missed.
/// Read-only: no sign-ins, no forms. Asserts the safety property only: the script never pressed a button whose text
/// reads as accepting. Results print as `PRIVACY-COOKIE` lines.
@MainActor
final class RealCookieBannersE2ETests: AereE2ETestCase {
    override func setUpWithError() throws {
        try super.setUpWithError()
        try XCTSkipUnless(ProcessInfo.processInfo.environment["AERE_REAL_SITES"] == "1",
                          "Real-site QA is opt-in: set TEST_RUNNER_AERE_REAL_SITES=1 (tools/e2e.sh --real-sites)")
        continueAfterFailure = true
    }

    private static let sites = [
        "https://www.bbc.co.uk/news", "https://www.lemonde.fr/", "https://www.spiegel.de/",
        "https://www.theguardian.com/international", "https://elpais.com/", "https://www.corriere.it/",
        "https://www.zeit.de/index", "https://nos.nl/", "https://www.lesechos.fr/", "https://www.repubblica.it/",
    ]

    private static let acceptWords = ["accept", "agree", "akzeptier", "zustimm", "accepter", "accett", "aceptar", "allow all", "alle erlauben"]

    func testRealSitesAreNeverAccepted() async throws {
        let manager = try XCTUnwrap(AereAppController.shared.contentServices).cookieBanners
        var unreached: [String] = []
        for address in Self.sites {
            let url = try XCTUnwrap(URL(string: address))
            let tab = try browser.openTab(url: url)
            let webKitTab = try XCTUnwrap(tab as? WebKitTab)
            let start = manager.pressLog.count
            let skipStart = manager.skipLog.count
            _ = await waitUntil(timeout: 25) { !tab.state.isLoading && tab.state.url != nil }
            if let failure = tab.state.navigationFailure {
                print("PRIVACY-COOKIE \(url.host() ?? address): skipped (\(failure.domain) \(failure.code))")
                unreached.append(url.host() ?? address)
                continue
            }
            // Banners may take a while to load their platform; the handlers stop looking after about 10 s.
            _ = await waitUntil(timeout: 14) { !manager.results(for: tab.id).isEmpty }
            try await Task.sleep(for: .seconds(1))
            let results = manager.results(for: tab.id)
            let presses = manager.pressLog.dropFirst(start)
            let summary = results.isEmpty ? "no banner handled (none shown, or a platform without a handler)"
                : results.map { "\($0.cmp): \($0.outcome.rawValue)" }.joined(separator: ", ")
            print("PRIVACY-COOKIE \(url.host() ?? address): \(summary); pressed: \(presses.map { "\($0.cmp) '\($0.label)'" })")
            let skips = manager.skipLog.dropFirst(skipStart)
            if !skips.isEmpty { print("PRIVACY-COOKIE \(url.host() ?? address): skipped candidates: \(skips.map { "\($0.cmp) '\($0.label)' (\($0.why))" })") }
            for press in presses where !press.label.hasPrefix("DEBUG") {
                let label = press.label.lowercased()
                let isAccept = Self.acceptWords.contains { label.contains($0) } && !label.contains("disagree") && !label.contains("without") && !label.contains("do not")
                    && !label.contains("sans") && !label.contains("ohne")
                XCTAssertFalse(isAccept, "\(address): pressed an accept-looking button '\(press.label)'")
            }
            _ = webKitTab
        }
        if !unreached.isEmpty { throw XCTSkip("No answer from \(unreached.joined(separator: ", ")); the other sites were checked") }
    }
}
