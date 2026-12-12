//
//  ContentBlockingE2ETests+SiteHidingShards.swift
//  Aere BrowserE2ETests
//
//  (Page speed) Site-specific hiding rules (`example.com##.ad`) get shards of their own, attached only to pages whose
//  address can match one of their sites. WebKit tests every such rule (`.*` + `if-domain`) on every resource load of
//  every page they are attached to; Speedometer 3.1 lost ~2.7 points to them on a site none of them names. The page-level
//  proof (scoped `##` still hides on its site, not elsewhere) is `testFilterListUpdatesAndAHugeListIsSharded`'s
//  `abp-scoped-ad` checks; this test pins the plan split and the address matching, which must never leave out a shard
//  WebKit would have applied.
//

@testable import Aere_Browser
import Foundation
import XCTest

extension ContentBlockingE2ETests {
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
}
