@testable import Aere_Browser
import AppKit
import Foundation
import WebKit
import XCTest

/// (Round 2, 2026-12-10, security area) The Privacy Report on real news sites with the REAL default filter lists.
/// **Opt-in and read-only.** Needs both switches (it downloads the real lists and loads public sites):
///
///     TEST_RUNNER_AERE_REAL_ADBLOCK=1 tools/e2e.sh --slot 1 --real-sites \
///         -only-testing:"Aere BrowserE2ETests/RealPrivacyReportE2ETests"
///
/// Loads each site once with the lists on, then opens the Privacy Report and prints one `REAL-PRIVACY-REPORT` line per
/// site (blocked loads on the page, report rows, distinct trackers, the top ones) plus the report's totals. Rules
/// (as the other real-site tests): no sign-ins, accounts or forms, never accept cookie banners, one load per site,
/// network trouble or bot checks skip that site with a reason. Pop-up blocking needs no real site (fixture tests).
@MainActor
final class RealPrivacyReportE2ETests: AereE2ETestCase {
    // (Test speed) Fixed sleeps kept: opt-in real-site runs wait for real pages' late loads (docs/features/test-sleeps.md).
    override func setUpWithError() throws {
        try super.setUpWithError()
        let environment = ProcessInfo.processInfo.environment
        try XCTSkipUnless(environment["AERE_REAL_ADBLOCK"] == "1" && environment["AERE_REAL_SITES"] == "1",
                          "Opt-in: set TEST_RUNNER_AERE_REAL_ADBLOCK=1 and pass --real-sites (real lists, public sites)")
    }

    private static let sites = [
        "https://www.cnn.com/",
        "https://www.theguardian.com/international",
        "https://www.dailymail.co.uk/",
        "https://www.independent.co.uk/",
    ]

    private func isNetworkProblem(_ failure: NavigationFailure) -> Bool {
        guard failure.domain == NSURLErrorDomain else { return false }
        return [NSURLErrorNotConnectedToInternet, NSURLErrorNetworkConnectionLost, NSURLErrorCannotFindHost,
                NSURLErrorCannotConnectToHost, NSURLErrorDNSLookupFailed, NSURLErrorTimedOut].contains(failure.code)
    }

    private func looksLikeBotWall(_ title: String) -> Bool {
        let lower = title.lowercased()
        return ["just a moment", "attention required", "access denied", "are you a robot", "verify you are human",
                "unusual traffic", "request blocked", "403 forbidden", "too many requests"].contains { lower.contains($0) }
    }

    /// Loads `address` once and waits for its late ad / tracker loads; returns the tab. Throws XCTSkip on trouble.
    private func load(_ address: String) async throws -> BrowserTabHandle {
        let url = try XCTUnwrap(URL(string: address))
        let tab = try browser.openTab(url: url)
        let settled = await waitUntil(timeout: 60, pollIntervalMilliseconds: 200) {
            tab.state.isCrashed || tab.state.navigationFailure != nil
                || (!tab.state.isLoading && tab.state.url != nil && !tab.state.title.isEmpty)
        }
        if let failure = tab.state.navigationFailure, isNetworkProblem(failure) {
            throw XCTSkip("\(address) unreachable: \(failure.title)")
        }
        guard settled else { throw XCTSkip("\(address) didn't finish loading within 60 s") }
        if looksLikeBotWall(tab.state.title) { throw XCTSkip("\(address) answered with a bot check") }
        try await Task.sleep(for: .seconds(10))
        return tab
    }

    func testRealNewsSitesFillThePrivacyReport() async throws {
        let sources = FilterListManager.defaultSources.filter(\.enabledByDefault)
        _ = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light",
                                                        "--blocklist-urls=" + sources.map(\.url.absoluteString).joined(separator: ",")])
        let services = try XCTUnwrap(AereAppController.shared.contentServices)
        let workspace = try workspace
        let browser = try browser
        let profileID = browser.currentSpace.profileID
        workspace.contentBlocking.setFilterListsEnabled(true)
        let manager = services.filterLists
        let ready = await waitUntil(timeout: 420, pollIntervalMilliseconds: 500) {
            (manager.plan != nil && services.activeFilterPlanVersion == manager.planVersion && manager.phase == .ready
                && services.isBlockingReady) || manager.phase == .failed
        }
        if !ready || manager.phase == .failed || manager.plan == nil {
            throw XCTSkip("The real filter lists weren't downloaded / compiled (phase \(manager.phase.rawValue))")
        }
        let recorder = PrivacyReportRecorder.shared
        var usable = 0
        var skips: [String] = []
        for site in Self.sites {
            do {
                let before = recorder.recordedCount
                let skippedBefore = recorder.skippedCount
                let tab = try await load(site)
                let blocked = manager.blockedCounter.count(for: tab.id)
                recorder.flush()
                let pageSite = Workspace.site(ofHost: tab.state.url?.host() ?? "")
                let rows = await (try XCTUnwrap(workspace.store)).privacyReportRows(profileID: profileID, sinceDay: "0000-00-00")
                    .filter { $0.site == pageSite }
                let trackers = rows.sorted { $0.count > $1.count }
                let firstPartyHosts = Set(manager.blockedCounter.recentBlockedURLs(for: tab.id).compactMap { $0.host() }
                    .filter { Workspace.site(ofHost: $0) == pageSite }).sorted()
                print("REAL-PRIVACY-REPORT site=\(pageSite) blockedOnPage=\(blocked) recorded=\(recorder.recordedCount - before) "
                      + "firstPartySkipped=\(recorder.skippedCount - skippedBefore) trackers=\(trackers.count) "
                      + "top=\(trackers.prefix(5).map { "\($0.tracker):\($0.count)" }.joined(separator: "|")) "
                      + "firstPartyHosts=\(firstPartyHosts.prefix(8).joined(separator: "|"))")
                usable += 1
                XCTAssertEqual(recorder.recordedCount - before + recorder.skippedCount - skippedBefore, blocked,
                               "\(site): every blocked load is either recorded or skipped as first-party")
                XCTAssertEqual(rows.reduce(0) { $0 + $1.count }, recorder.recordedCount - before, "\(site): the store has them")
                tab.close()
            } catch let skip as XCTSkip {
                skips.append("\(site): \(skip.message ?? "skipped")")
            }
        }
        for line in skips { print("REAL-PRIVACY-REPORT skipped \(line)") }
        if usable == 0 { throw XCTSkip("No site could be measured: \(skips.joined(separator: "; "))") }

        PrivacyReport.perform(in: browser)
        let window = try XCTUnwrap(browser.window)
        let shown = await waitUntil(timeout: 10) {
            (self.driver.findView(identifier: "aere.privacyReportCard", in: window)?.accessibilityValue() as? String) == "ready"
        }
        XCTAssertTrue(shown, "The report shows the real trackers")
        let summary = await PrivacyReport.summary(profileID: profileID)
        print("REAL-PRIVACY-REPORT total=\(summary.total) trackers=\(summary.trackers.count) sites=\(summary.sites.count) "
              + "top=\(summary.trackers.prefix(5).map { "\($0.name):\($0.count):\($0.sites.count)" }.joined(separator: "|"))")
        saveSnapshot(window: window, "round2-real-privacy-report")
        browser.dismissOverlay()
    }
}
