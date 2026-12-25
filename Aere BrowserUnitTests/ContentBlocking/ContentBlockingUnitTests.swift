@testable import Aere_Browser
import Foundation
import JavaScriptCore
import WebKit
import XCTest

/// (Unit tier) Filter-list rules without WebKit: the list detail text and site-hiding shards. From
/// `ContentBlockingE2ETests+BlockedCount` and `+SiteHidingShards`, whose tests on real pages stay in the E2E tier.
@MainActor
final class ContentBlockingUnitTests: AereUnitTestCase {
    /// The card's per-list rows and runtime line carry rule counts, skipped counts, dates and shards.
    func testListDetailTextCarriesCountsDatesAndShards() {
        let state = FilterListManager.ListState(url: "https://example.test/list.txt",
                                                fetchedAt: Date(timeIntervalSince1970: 1_800_000_000),
                                                filters: 81_792, skipped: 38)
        let source = FilterListManager.Source(name: "EasyList", url: URL(string: state.url)!)
        let text = ContentBlockingCard.detailText(for: source, state: state)
        XCTAssertTrue(text.contains("81,792 filters"), text)
        XCTAssertTrue(text.contains("38 skipped"), text)
        XCTAssertTrue(text.contains(state.fetchedAt!.formatted(.dateTime.month(.abbreviated).day())), text)
    }

    /// Backslashes, quotes and commas in uBlock Origin's scriptlets arrive as written there (all from real rules).
    func testScriptletArgumentsArriveAsTheListWritesThem() {
        func arguments(_ line: String) -> [String]? { FilterListConverter.convert(line).scriptlets.first?.args }
        XCTAssertEqual(arguments(#"a.example##+js(rmnt, script, /\\x|_blank/)"#), ["script", #"/\\x|_blank/"#])
        XCTAssertEqual(arguments(#"a.example##+js(rmnt, script, admiral, excludes, \,\")"#), ["script", "admiral", "excludes", #",\""#])
        XCTAssertEqual(arguments(#"a.example##+js(rmnt, script, admiral, excludes, '/,\\"|self\.__next/')"#), ["script", "admiral", "excludes", #"/,\\"|self\.__next/"#])
        XCTAssertEqual(arguments(#"a.example##+js(rmnt, script, '"Anzeige"')"#), ["script", #""Anzeige""#])
        XCTAssertEqual(arguments(#"a.example##+js(nostif, /a{1\,2}\(/, 10)"#), [#"/a{1,2}\(/"#, "10"])
        XCTAssertEqual(arguments(#"a.example##+js(trusted-replace-argument, JSON.parse, 0, repl:/"wall":true/"wall":false/, condition, wall)"#),
                       ["JSON.parse", "0", #"repl:/"wall":true/"wall":false/"#, "condition", "wall"])
        XCTAssertEqual(arguments(#"a.example##+js(trusted-replace-argument, parseInt, 0, json:"9", condition, 1)"#), ["parseInt", "0", #"json:"9""#, "condition", "1"])
        XCTAssertEqual(arguments("a.example##+js(json-prune-fetch-response, ads, , propsToMatch, url:/x)"), ["ads", "", "propsToMatch", "url:/x"])
        XCTAssertEqual(arguments("a.example##+js(nowoif)"), [])

        // An exception takes away the same rule.
        let both = FilterListConverter.convert(#"""
        a.example##+js(rmnt, script, a\,b)
        a.example#@#+js(rmnt, script, a\,b)
        """#).scriptlets
        XCTAssertEqual(both.map(\.isException).sorted { !$0 && $1 }, [false, true])
        XCTAssertEqual(ScriptletCatalog.matchingRules(from: both, for: URL(string: "https://a.example/")!), [])

        let sites = (0..<900).map { "site-number-\($0).example" }.joined(separator: ",")
        XCTAssertEqual(FilterListConverter.convert(sites + "##+js(rmnt, script, wall)").scriptlets.first?.permittedDomains.count, 900, "a long line")
    }

    /// Without the hiding rules for every site, those of a site in all countries stay: Google's ads are hidden by them.
    func testRulesOfASiteInAllCountriesAreNotGeneric() {
        let output = FilterListConverter.convert("www.google.*##.ad-of-google\n##.ad-anywhere\na.example##.ad-of-a")
        let kept = FilterListConverter.plan(output, genericHiding: false).shards.joined().joined()
        XCTAssertTrue(kept.contains("ad-of-google"), "\(output.cosmetic)")
        XCTAssertTrue(kept.contains("ad-of-a\""))
        XCTAssertFalse(kept.contains("ad-anywhere"))
    }

    func testSiteHidingRulesGetTheirOwnShardsAndStayOffOtherSites() {
        let list = """
        [Adblock Plus 2.0]
        ||ads.example^
        ##.generic-ad
        127.0.0.1##.scoped-ad
        a-site.com,b-site.org##.multi-ad
        ~excluded.com##.mostly-everywhere
        """
        let output = FilterListConverter.convert(list)
        let siteEntries = output.cosmetic.filter { FilterListConverter.siteHidingDomains(of: $0) != nil }
        XCTAssertEqual(siteEntries.count, 2, "Only the two if-domain rules are site-specific: \(output.cosmetic)")
        XCTAssertEqual(Set(siteEntries.flatMap { FilterListConverter.siteHidingDomains(of: $0) ?? [] }),
                       ["127.0.0.1", "a-site.com", "b-site.org"])
        for entry in output.cosmetic where !siteEntries.contains(entry) {
            XCTAssertNil(FilterListConverter.siteHidingDomains(of: entry), "Generic / unless-domain stay on every page: \(entry)")
        }

        let plan = FilterListConverter.plan(output)
        XCTAssertEqual(plan.siteHidingDomains.count, 1, "One site-hiding shard")
        for (index, hash) in plan.hashes.enumerated() {
            if let domains = plan.siteHidingDomains[hash] {
                XCTAssertEqual(domains, ["127.0.0.1", "a-site.com", "b-site.org"])
                XCTAssertTrue(plan.shards[index].allSatisfy { FilterListConverter.siteHidingDomains(of: $0) != nil })
            } else {
                XCTAssertFalse(plan.shards[index].contains { FilterListConverter.siteHidingDomains(of: $0) != nil },
                               "No site-specific rule in a shard every page gets")
            }
        }
        XCTAssertTrue(Set(plan.shards.flatMap { $0 }).isSuperset(of: output.cosmetic), "Every hiding rule is in a shard")

        // A shard is cut by its own size cap.
        var many = FilterListConverter.Output()
        many.cosmetic = (0..<25).map {
            "{\"trigger\":{\"url-filter\":\".*\",\"if-domain\":[\"*s\($0).example\"]},\"action\":{\"type\":\"css-display-none\",\"selector\":\".a\"}}"
        }
        let small = FilterListConverter.plan(many, maxRules: 11)
        XCTAssertEqual(small.shards.count, 3, "25 site rules in shards of ≤ 10")
        XCTAssertEqual(small.siteHidingDomains.count, 3)
        XCTAssertEqual(small.siteHidingDomains.values.reduce(0) { $0 + $1.count }, 25)

        // Addresses: a superset of what WebKit's unanchored `[a-z][a-z+.-]*://([^/]*\.)*name[:/]` can match.
        func keys(_ text: String) -> Set<String> { FilterListConverter.siteHidingKeys(in: URL(string: text)) ?? ["<nil>"] }
        XCTAssertTrue(keys("http://127.0.0.1:8080/bl/page").contains("127.0.0.1"))
        XCTAssertTrue(keys("https://www.News.Example.co.uk/a").isSuperset(of: ["www.news.example.co.uk", "news.example.co.uk",
                                                                                 "example.co.uk"]))
        XCTAssertTrue(keys("https://b-site.org").contains("b-site.org"))
        XCTAssertTrue(keys("https://x.org/?u=https://a-site.com/").contains("a-site.com"), "The pattern isn't anchored")
        XCTAssertTrue(keys("https://a-site.com:pw@evil.test/").contains("a-site.com"), "user info before the host")
        XCTAssertTrue(keys("https://x.test?q=.a-site.com:1").contains("a-site.com"), "no / before the query")
        let bench = keys("https://browserbench.org/Speedometer3.1/")
        XCTAssertTrue(bench.isDisjoint(with: ["127.0.0.1", "a-site.com", "b-site.org"]), "\(bench)")
        XCTAssertEqual(keys("about:blank"), [])
        XCTAssertNil(FilterListConverter.siteHidingKeys(in: nil), "Unknown address: every shard")
        XCTAssertNil(FilterListConverter.siteHidingKeys(in: URL(string: "https://b%C3%BCcher.example/")), "Encoded host: every shard")
    }

    /// After a relaunch the plan comes from the cache: without these domains every page got every site's hiding rules until
    /// all lists had been converted again.
    func testThePlanCacheKeepsWhichSitesAHidingShardIsFor() throws {
        let plan = FilterListConverter.plan(FilterListConverter.convert("""
        [Adblock Plus 2.0]
        ||ads.example^
        ##.generic-ad
        a-site.com,b-site.org##.multi-ad
        """))
        XCTAssertEqual(Array(plan.siteHidingDomains.values), [["a-site.com", "b-site.org"]])

        let data = try JSONEncoder().encode(FilterListManager.PlanCache(key: "k", plan: plan))
        var cache = try JSONDecoder().decode(FilterListManager.PlanCache.self, from: data)
        XCTAssertTrue(FilterListManager.isPlausible(cache))
        XCTAssertEqual(cache.placeholderPlan.siteHidingDomains, plan.siteHidingDomains)
        XCTAssertTrue(FilterListManager.sameRules(cache.placeholderPlan, plan))

        cache.siteHidingDomains["0123456789abcdef01234567"] = ["a-site.com"]
        XCTAssertFalse(FilterListManager.isPlausible(cache), "Domains for a shard the cache doesn't name")
    }

    func testARemovedListComesBackInItsPlaceSwitchedAsItWas() throws {
        let urls = ["a", "b", "c"].map { "https://lists.example/\($0).txt" }
        let json = String(decoding: try JSONEncoder().encode(urls), as: UTF8.self)
        let settings = ContentBlockingSettings(meta: [ContentBlockingSettings.customListURLsKey: json,
                                                      ContentBlockingSettings.listOverridesKey: "{\"\(urls[1])\":false}"], store: nil)
        XCTAssertEqual(settings.customFilterListURLs, urls)
        let second = try XCTUnwrap(settings.removeCustomFilterListURL(urls[1])), first = try XCTUnwrap(settings.removeCustomFilterListURL(urls[0]))
        XCTAssertNil(settings.removeCustomFilterListURL(urls[0]))
        XCTAssertNil(settings.listOverrides[urls[1]])
        XCTAssertTrue(settings.putBack(second))
        XCTAssertTrue(settings.putBack(first))
        XCTAssertTrue(settings.putBack(first), "Already back")
        XCTAssertEqual(settings.customFilterListURLs, urls)
        XCTAssertEqual(settings.listOverrides[urls[1]], false)
    }

    // MARK: Page speed 2026-12-18 (the page scripts' run schedules)

    /// A JavaScript syntax check without running the script (JavaScriptCore parses a function it never calls).
    private func syntaxError(in source: String) -> String? {
        let context = JSContext()!
        var message: String?
        context.exceptionHandler = { _, exception in message = exception?.toString() }
        context.evaluateScript("(function () {\n" + source + "\n})")
        return message
    }

    /// The procedural-selector script parses, runs at most once per animation frame with a cost-based spacing, and only
    /// watches text changes when a rule needs them; a page with style rules only gets the light observer.
    func testExtendedCssScriptIsThrottledAndParses() throws {
        let proc = ExtendedCssRule(rawContent: "example.test#?#div:has-text(Ad)", selector: "div:has-text(Ad)", style: nil,
                                   isException: false, isExtended: true, permittedDomains: ["example.test"],
                                   restrictedDomains: [], pathRegex: nil)
        let style = ExtendedCssRule(rawContent: "example.test##.x:style(color: red)", selector: ".x", style: "color: red",
                                    isException: false, isExtended: false, permittedDomains: ["example.test"],
                                    restrictedDomains: [], pathRegex: nil)
        let source = try XCTUnwrap(ExtendedCssEngine.userScript(for: [proc, style])?.source)
        XCTAssertNil(syntaxError(in: source))
        XCTAssertTrue(source.contains("requestAnimationFrame"))
        XCTAssertTrue(source.contains("lastCost * 8"))
        XCTAssertTrue(source.contains("characterData: watchesText"))
        XCTAssertFalse(source.contains("characterData: true"), "text changes are watched only for text rules")
        XCTAssertFalse(source.contains("}, 0);"), "no re-run after every mutation batch")
    }

    /// The cookie-banner script parses; ordinary sub-frames only probe (0, 1.2, 3.5, 6.5 s) and the test schedule
    /// scales those probes with everything else.
    func testCookieBannerScriptProbesSubFramesAndItsTestScheduleScalesTheProbes() throws {
        XCTAssertNil(syntaxError(in: CookieBannerScript.source))
        XCTAssertTrue(CookieBannerScript.source.contains("const FRAME_PROBES = [1200, 2300, 3000];"))
        let scaled = try XCTUnwrap(CookieBannerScript.testSource(timeScale: 0.2), "the test schedule's targets are all in the script")
        XCTAssertNil(syntaxError(in: scaled))
        XCTAssertTrue(scaled.contains("const FRAME_PROBES = [240, 460, 600];"))
    }
}
