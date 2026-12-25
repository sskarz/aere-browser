@testable import Aere_Browser
import Foundation
import XCTest

/// Bug class (EX-5, #2414): a filter list is a stranger's file, and one pattern that backtracks froze Aere on a long address.
final class FilterRegexCacheUnitTests: AereUnitTestCase {
    override func tearDownWithError() throws {
        FilterRegexCache.reset()
        try super.tearDownWithError()
    }

    func testAnOrdinaryPatternIsFoundOrNot() throws {
        let regex = try XCTUnwrap(FilterRegexCache.regex(#"^https?://ads\d+\."#, options: [.caseInsensitive]))
        XCTAssertEqual(FilterRegexCache.matches(regex, "https://ADS12.example/x"), true)
        XCTAssertEqual(FilterRegexCache.matches(regex, "https://news.example/x"), false)
        XCTAssertEqual(FilterRegexCache.matches(regex, ""), false)
    }

    func testAPatternThatTakesTooLongIsGivenUpAndRefusedFromThenOn() throws {
        let pattern = "^(a+)+$", text = String(repeating: "a", count: 40) + "!"
        let regex = try XCTUnwrap(FilterRegexCache.regex(pattern)), start = ContinuousClock.now
        XCTAssertNil(FilterRegexCache.matches(regex, text))
        XCTAssertLessThan(ContinuousClock.now - start, .seconds(2), "it would take hours")
        XCTAssertNil(FilterRegexCache.regex(pattern), "the next page doesn't wait for it again")
        // A rule with such a pattern acts as one with a broken pattern.
        XCTAssertTrue(ScriptletCatalog.pathMatches(pattern, in: try XCTUnwrap(URL(string: "https://x.example/" + text))))
    }

    func testAListFullOfSlowPatternsDoesNotAddUp() throws {
        let text = String(repeating: "a", count: 40) + "!", start = ContinuousClock.now
        for number in 0..<200 {
            XCTAssertNil(FilterRegexCache.matches(try XCTUnwrap(FilterRegexCache.regex("^(a+)+\(number)$")), text))
        }
        XCTAssertLessThan(ContinuousClock.now - start, .seconds(3), "it was 20 ms each: 4 s")
    }

    func testAPatternThatIsTooLongIsRefused() {
        XCTAssertNotNil(FilterRegexCache.regex(String(repeating: "a", count: FilterRegexCache.maxPattern)))
        XCTAssertNil(FilterRegexCache.regex(String(repeating: "a", count: FilterRegexCache.maxPattern + 1)))
    }
}
