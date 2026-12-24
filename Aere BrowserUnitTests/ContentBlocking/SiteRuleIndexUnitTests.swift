@testable import Aere_Browser
import Foundation
import XCTest

/// (Unit tier) Filing the filter lists' page rules by site never changes which rules a page gets.
@MainActor
final class SiteRuleIndexUnitTests: AereUnitTestCase {
    func testFiledRulesAreTheRulesThatMatched() throws {
        let hosts = ["example.com", "www.example.com", "notexample.com", "example.co.uk", "sub.shop.example.org",
                     "example.com.", "localhost", "127.0.0.1", "a.b.c.d.example.com", "shop.example.net"]
        let named: [([String], [String])] = [
            (["example.com"], []), (["www.example.com", "example.com"], []), (["example.*"], []), (["shop.example.*"], []),
            ([], []), ([], ["example.com"]), (["example.com"], ["www.example.com"]), (["/^shop\\./"], []),
            ([""], []), (["localhost", "127.0.0.1"], []), (["com"], []), (["other.site"], [])]
        let rules = named.enumerated().map { index, domains in
            ScriptletRule(name: "rule-\(index)", args: [], isException: false, permittedDomains: domains.0,
                          restrictedDomains: domains.1, pathRegex: nil)
        }
        let index = SiteRuleIndex(rules) { $0.permittedDomains }
        for host in hosts {
            let url = try XCTUnwrap(URL(string: "https://\(host)/page"))
            XCTAssertEqual(ScriptletCatalog.matchingRules(from: index.candidates(for: host), for: url),
                           ScriptletCatalog.matchingRules(from: rules, for: url), host)
        }
        XCTAssertFalse(index.candidates(for: "example.org").contains(rules[11]), "another site's rule is left out")
    }

    func testExceptionPatternsAreFiledOnlyUnderAWholeHost() {
        let head = #"^[^:]+://+([^:/]+\.)?"#
        XCTAssertEqual(SiteRules.host(inPattern: head + #"Example\.com[/:]"#), "example.com")
        XCTAssertEqual(SiteRules.host(inPattern: head + #"my-shop\.example\.com\/basket"#), "my-shop.example.com")
        for open in [head + #"example\..*[/:&?]?"#, head + #"example\.com"#, head + #"example\.com[/:]?"#, head + #"example\.com\/?"#, head + #"example\.com[/:]{0,1}"#,
                     head + #"example[/:]"#,
                     #"example\.com[/:]"#, head + #"example\.com[/:]|other"#, #"^https?://example\.com[/:]"#] {
            XCTAssertNil(SiteRules.host(inPattern: open), open)
        }
    }
}
