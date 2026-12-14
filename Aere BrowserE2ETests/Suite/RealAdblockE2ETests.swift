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
    // (Test speed) Fixed sleeps kept: opt-in real-site runs wait for real pages' late loads (docs/features/test-sleeps.md).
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

        try await checkRedirectorOnRealLists(plan: plan, services: services, browser: browser)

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
    /// (#1761) The owner's report: a t.co link on X showed "blocked by a content blocker". With the real lists t.co
    /// stays blocked as a subresource of another site, but the short link itself opens; and the cost of the
    /// top-level allowance in compile time (every network shard compiled with and without it, in a throwaway store).
    private func checkRedirectorOnRealLists(plan: FilterListConverter.ShardPlan, services: WebContentServices,
                                            browser: BrowserWindowController) async throws {
        // Where the t.co rule comes from and where it sits.
        let tcoRules = plan.shards.flatMap { $0 }.filter { $0.contains(")?t\\\\.co[/:]") }
        print("REAL-ADBLOCK tco rules=\(tcoRules.count) rules=\(tcoRules.joined(separator: " | "))")
        let loopbackExceptions = Set(plan.shards.flatMap { $0 }.filter { $0.contains("ignore-previous-rules") && ($0.contains("127") || $0.contains("localhost")) })
        print("REAL-ADBLOCK loopback exceptions=\(loopbackExceptions.sorted().joined(separator: " | "))")
        let siteWide = Set(plan.shards.flatMap { $0 }.filter { $0.contains("ignore-previous-rules") && $0.contains("\"url-filter\":\".*\"") && !$0.contains("resource-type") })
        print("REAL-ADBLOCK sitewide exceptions count=\(siteWide.count) sample=\(siteWide.sorted().prefix(5).joined(separator: " | "))")

        // t.co as an image on a loopback page: blocked.
        fixtureServer.registerRoute("/tco/real-post") { _ in
            .html("""
            <!doctype html><html><head><meta charset="utf-8"><title>Real Post</title></head><body>
            <div id="pixel">PENDING</div>
            <script>
              const img = new Image();
              img.onload = () => { document.getElementById('pixel').textContent = 'loaded'; document.title = 'Real Post Done'; };
              img.onerror = () => { document.getElementById('pixel').textContent = 'error'; document.title = 'Real Post Done'; };
              img.src = 'https://t.co/i/adsct?aere_test=' + Date.now();
            </script></body></html>
            """)
        }
        let post = browser.openTab(url: fixtureURL("/tco/real-post"))
        let posted = await waitUntil(timeout: 30) { post.state.title == "Real Post Done" }
        XCTAssertTrue(posted)
        let blockedHosts = services.filterLists.blockedCounter.recentBlockedURLs(for: post.id).compactMap(\.host)
        let pixelText = try await text("#pixel", in: post) ?? "nil"
        print("REAL-ADBLOCK tco subresource pixel=\(pixelText) blocked=\(services.filterLists.blockedCounter.count(for: post.id)) "
              + "blockedHosts=\(blockedHosts) requests=\(services.filterLists.blockedCounter.recentBlockedURLs(for: post.id))")

        // The owner's short link as a top-level page: never refused by a content blocker.
        let short = try XCTUnwrap(URL(string: "https://t.co/wrnaE2hxK3"))
        let tab = browser.openTab(url: short)
        let settled = await waitUntil(timeout: 30) {
            tab.state.navigationFailure != nil || (!tab.state.isLoading && tab.state.url?.host != nil
                && tab.state.url?.host != "t.co")
        }
        let failure = tab.state.navigationFailure
        print("REAL-ADBLOCK tco topLevel settled=\(settled) url=\(tab.state.url?.absoluteString ?? "nil") "
              + "title=\(tab.state.title) failure=\(failure.map { "\($0.domain) \($0.code) \($0.message)" } ?? "none")")
        if let failure {
            XCTAssertFalse(failure.domain == "WebKitErrorDomain" && failure.code == 104,
                           "The t.co link is refused by a content blocker: \(failure.message)")
        }

        // Compile cost: each network shard with and without the allowance (the old layout).
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("aere-tco-perf-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = try XCTUnwrap(WKContentRuleListStore(url: folder))
        var withTime = 0.0, withoutTime = 0.0, shardsMeasured = 0
        for (index, shard) in plan.shards.enumerated() where shard.contains(FilterListConverter.topLevelDocumentAllowance) {
            let old = shard.filter { $0 != FilterListConverter.topLevelDocumentAllowance }
            for (label, rules) in [("old", old), ("new", shard)] {
                let source = FilterListConverter.source(rules, trailer: nil)
                let start = Date()
                _ = try await store.compileContentRuleList(forIdentifier: "perf-\(label)-\(index)", encodedContentRuleList: source)
                let elapsed = Date().timeIntervalSince(start)
                if label == "old" { withoutTime += elapsed } else { withTime += elapsed }
                print("REAL-ADBLOCK tco compile shard=\(index) layout=\(label) rules=\(rules.count) seconds=\(String(format: "%.2f", elapsed))")
                try? await store.removeContentRuleList(forIdentifier: "perf-\(label)-\(index)")
            }
            shardsMeasured += 1
        }
        print("REAL-ADBLOCK tco compile total shards=\(shardsMeasured) old=\(String(format: "%.2f", withoutTime)) s "
              + "new=\(String(format: "%.2f", withTime)) s")
        XCTAssertTrue(blockedHosts.contains("t.co"), "t.co stays blocked as a subresource with the real lists")
    }
}
