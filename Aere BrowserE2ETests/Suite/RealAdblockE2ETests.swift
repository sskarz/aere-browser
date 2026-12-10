@testable import Aere_Browser
import AppKit
import Foundation
import WebKit
import XCTest

/// (fix round 2026-12-08, "real and visible") Does the ad blocker work on real, ad-heavy pages with the REAL default
/// filter lists? **Opt-in and read-only.**
///
///     TEST_RUNNER_AERE_REAL_ADBLOCK=1 tools/e2e.sh --slot 3 --wait -only-testing:"Aere BrowserE2ETests/RealAdblockE2ETests"
///
/// Without `AERE_REAL_ADBLOCK=1` every test skips, so the default suite never touches the internet. The test
/// downloads the default lists (`FilterListManager.defaultSources` that are on by default) into the test host's
/// isolated storage (never the owner's), then loads each public page twice, blocking OFF and blocking ON, and
/// prints one `REAL-ADBLOCK` line per load with: resource entries, distinct third-party hosts, requests to known
/// ad / tracker hosts, visible ad-slot elements, and the blocked-load count the card shows.
///
/// Rules (owner-approved with the real-site tests): no sign-ins, accounts or forms, never accept cookie banners,
/// no purchases or downloads, two loads per site, network trouble or bot checks skip that site with a reason.
@MainActor
final class RealAdblockE2ETests: AereE2ETestCase {
    override func setUpWithError() throws {
        try super.setUpWithError()
        try XCTSkipUnless(ProcessInfo.processInfo.environment["AERE_REAL_ADBLOCK"] == "1",
                          "Real adblock check is opt-in: set TEST_RUNNER_AERE_REAL_ADBLOCK=1 (downloads the real lists, loads public sites)")
    }

    private struct Measure {
        var resources = 0
        var thirdPartyHosts = 0
        var adHostRequests = 0
        var adHosts: [String] = []
        var visibleAdSlots = 0
        var blocked = 0
        var title = ""
    }

    private static let sites = [
        "https://www.cnn.com/",
        "https://www.dailymail.co.uk/",
        "https://www.weather.com/",
        "https://www.cnet.com/",
    ]

    /// Known ad / tracker hosts (substring match on the request host).
    private static let adHostPatterns = [
        "doubleclick.net", "googlesyndication.com", "googletagservices.com", "google-analytics.com",
        "googletagmanager.com", "amazon-adsystem.com", "adsystem.", "taboola.com", "outbrain.com", "criteo.",
        "scorecardresearch.com", "adnxs.com", "rubiconproject.com", "pubmatic.com", "casalemedia.com",
        "quantserve.com", "moatads.com", "chartbeat.", "facebook.net", "krxd.net", "demdex.net", "openx.net",
    ]

    private static let measureScript = """
    (() => {
      const pats = \(String(data: try! JSONSerialization.data(withJSONObject: adHostPatterns), encoding: .utf8)!);
      const page = location.hostname.split('.').slice(-2).join('.');
      const hosts = new Set(), ads = new Set();
      let adRequests = 0;
      const entries = performance.getEntriesByType('resource');
      for (const e of entries) {
        let h = '';
        try { h = new URL(e.name).hostname; } catch (_) { continue; }
        if (!h.endsWith(page)) hosts.add(h);
        if (pats.some(p => h.includes(p))) { adRequests++; ads.add(h); }
      }
      const sel = ['ins.adsbygoogle', '[id^="google_ads"]', '[id^="div-gpt-ad"]', '[data-ad-slot]', '[data-ad-unit]',
        'iframe[src*="doubleclick"]', 'iframe[src*="googlesyndication"]', '[class*="ad-slot"]', '[class*="ad-container"]',
        '[class*="advert"]', '[id*="advert"]', '[class~="ad"]', '[class~="ads"]', '[aria-label="Advertisement"]'].join(',');
      let visible = 0;
      for (const el of document.querySelectorAll(sel)) {
        const r = el.getBoundingClientRect(), cs = getComputedStyle(el);
        if (r.width >= 20 && r.height >= 20 && cs.display !== 'none' && cs.visibility !== 'hidden' && cs.opacity !== '0') visible++;
      }
      return JSON.stringify({ resources: entries.length, third: hosts.size, adRequests, adHosts: [...ads].slice(0, 12), visible });
    })()
    """

    private func isNetworkProblem(_ failure: NavigationFailure) -> Bool {
        guard failure.domain == NSURLErrorDomain else { return false }
        return [NSURLErrorNotConnectedToInternet, NSURLErrorNetworkConnectionLost, NSURLErrorCannotFindHost,
                NSURLErrorCannotConnectToHost, NSURLErrorDNSLookupFailed, NSURLErrorTimedOut,
                NSURLErrorInternationalRoamingOff, NSURLErrorDataNotAllowed].contains(failure.code)
    }

    private func looksLikeBotWall(_ title: String) -> Bool {
        let lower = title.lowercased()
        return ["just a moment", "attention required", "access denied", "are you a robot", "verify you are human",
                "unusual traffic", "request blocked", "403 forbidden", "too many requests", "pardon our interruption"]
            .contains { lower.contains($0) }
    }

    /// Loads `address` in a new tab and measures it; throws XCTSkip for network trouble / bot walls.
    private func load(_ address: String, services: WebContentServices) async throws -> Measure {
        let url = try XCTUnwrap(URL(string: address))
        let tab = try browser.openTab(url: url)
        let deadline = Date().addingTimeInterval(60)
        var sawLoading = false
        var settled = false
        while Date() < deadline {
            if tab.state.isLoading { sawLoading = true }
            if tab.state.isCrashed || tab.state.navigationFailure != nil
                || (!tab.state.isLoading && tab.state.url != nil && (sawLoading || !tab.state.title.isEmpty)) {
                settled = true
                break
            }
            try? await Task.sleep(for: .milliseconds(100))
        }
        if let failure = tab.state.navigationFailure, isNetworkProblem(failure) {
            throw XCTSkip("\(address) unreachable: \(failure.title) (\(failure.domain) \(failure.code))")
        }
        guard settled else { throw XCTSkip("\(address) didn't finish loading within 60 s") }
        if looksLikeBotWall(tab.state.title) {
            throw XCTSkip("\(address) answered with a bot check (\"\(tab.state.title)\")")
        }
        XCTAssertFalse(tab.state.isCrashed, "\(address): the web content process crashed")
        // Ads and trackers load after the page's own load event.
        try await Task.sleep(for: .seconds(10))
        let raw = try await js(Self.measureScript, in: tab) as? String
        let data = try XCTUnwrap(raw?.data(using: .utf8), "\(address): the measuring script answered")
        let json = try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        var measure = Measure()
        measure.resources = json["resources"] as? Int ?? 0
        measure.thirdPartyHosts = json["third"] as? Int ?? 0
        measure.adHostRequests = json["adRequests"] as? Int ?? 0
        measure.adHosts = json["adHosts"] as? [String] ?? []
        measure.visibleAdSlots = json["visible"] as? Int ?? 0
        measure.blocked = services.filterLists.blockedCounter.count(for: tab.id)
        measure.title = tab.state.title
        return measure
    }

    private func report(_ site: String, _ mode: String, _ m: Measure) {
        print("REAL-ADBLOCK site=\(site) blocking=\(mode) resources=\(m.resources) thirdPartyHosts=\(m.thirdPartyHosts) "
              + "adHostRequests=\(m.adHostRequests) visibleAdSlots=\(m.visibleAdSlots) blockedCount=\(m.blocked) "
              + "adHosts=\(m.adHosts.joined(separator: "|"))")
    }

    func testRealListsBlockOnRealAdHeavyPages() async throws {
        // The default lists that are on by default, as the real app would fetch them.
        let sources = FilterListManager.defaultSources.filter(\.enabledByDefault)
        let urls = sources.map(\.url.absoluteString).joined(separator: ",")
        _ = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light", "--blocklist-urls=" + urls])
        let services = try XCTUnwrap(AereAppController.shared.contentServices)
        let workspace = try workspace
        let browser = try browser
        workspace.contentBlocking.setFilterListsEnabled(true)

        let manager = services.filterLists
        let ready = await waitUntil(timeout: 420, pollIntervalMilliseconds: 500) {
            (manager.plan != nil && services.activeFilterPlanVersion == manager.planVersion && manager.phase == .ready
                && services.isBlockingReady) || manager.phase == .failed
        }
        if !ready || manager.phase == .failed || manager.plan == nil {
            throw XCTSkip("The real filter lists weren't downloaded / compiled (phase \(manager.phase.rawValue), "
                          + "errors \(manager.errors)): offline or a list host is down")
        }
        let plan = try XCTUnwrap(manager.plan)
        print("REAL-ADBLOCK lists date=\(Date().formatted(.iso8601.year().month().day())) rules=\(plan.ruleCount) "
              + "filters=\(plan.filters) skipped=\(plan.skipped) shards=\(services.activeFilterShardCount) "
              + "scriptlets=\(plan.scriptlets.count) extendedCss=\(plan.extendedCss.count) "
              + "removeParam=\(plan.removeParamRules.count)")
        for source in sources {
            let state = manager.states[source.url.absoluteString]
            print("REAL-ADBLOCK list id=\(source.id) filters=\(state?.filters ?? -1) skipped=\(state?.skipped ?? -1) "
                  + "error=\(state?.error ?? "none")")
        }

        var usable = 0
        var skips: [String] = []
        var problems: [String] = []
        for site in Self.sites {
            do {
                // OFF first: the Space switch drops every rule list from the live web views.
                workspace.contentBlocking.setEnabled(false, inSpace: browser.currentSpace.id)
                let offReady = await waitUntil(timeout: 30) { services.isBlockingReady }
                XCTAssertTrue(offReady)
                let off = try await load(site, services: services)
                report(site, "off", off)

                workspace.contentBlocking.setEnabled(true, inSpace: browser.currentSpace.id)
                let onReady = await waitUntil(timeout: 120) { services.isBlockingReady }
                XCTAssertTrue(onReady)
                let on = try await load(site, services: services)
                report(site, "on", on)
                usable += 1

                XCTAssertEqual(off.blocked, 0, "\(site): nothing is blocked with blocking off")
                if off.adHostRequests == 0 && off.visibleAdSlots == 0 {
                    skips.append("\(site): no ads served to this Mac even with blocking off")
                    continue
                }
                if on.blocked == 0 { problems.append("\(site): blocking ON but WebKit blocked 0 loads") }
                if on.adHostRequests > off.adHostRequests {
                    problems.append("\(site): more ad-host requests with blocking on (\(on.adHostRequests) vs \(off.adHostRequests))")
                }
            } catch let skip as XCTSkip {
                skips.append("\(site): \(skip.message ?? "skipped")")
            }
        }
        for line in skips { print("REAL-ADBLOCK skipped \(line)") }
        if usable == 0 { throw XCTSkip("No site could be measured: \(skips.joined(separator: "; "))") }
        XCTAssertTrue(problems.isEmpty, "Blocking did not visibly work: \(problems.joined(separator: "; "))")
    }
}
