@testable import Aere_Browser
import AppKit
import Foundation
import XCTest

/// (Apps 2026-12-10, opt-in) Search suggestions against the real engines. Without `AERE_REAL_SITES=1`
/// (`tools/e2e.sh --real-sites`) every test skips. Read-only: one suggestion request per engine for "webkit" through
/// the app's own fetcher (its ephemeral session, size cap, timeout and parser), then the same through the Command Bar
/// with real keys against DuckDuckGo. No cookies, no sign-in, no page loads. Prints `REAL-SUGGEST` lines (doc table).
@MainActor
final class SearchSuggestionsRealSitesE2ETests: AereE2ETestCase {
    override func setUpWithError() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["AERE_REAL_SITES"] == "1",
                          "Real-site QA is opt-in: set TEST_RUNNER_AERE_REAL_SITES=1 (asks public search engines)")
        try super.setUpWithError()
    }

    override func tearDownWithError() throws {
        SearchSuggestionsController.endpointOverride = nil
        try super.tearDownWithError()
    }

    /// Every engine with a suggestion address, once: Google and DuckDuckGo must answer (else the network is the
    /// problem: skip); the others are recorded as they are.
    func testEachEngineOnceForWebKit() async throws {
        var answered: [SearchEngine: [String]] = [:]
        for engine in SearchEngine.allCases {
            guard let template = engine.suggestionTemplate,
                  let url = AddressResolver.searchURL(for: "webkit", template: template) else {
                print("REAL-SUGGEST \(engine.rawValue): no endpoint")
                continue
            }
            let started = ContinuousClock.now
            let agent = SearchSuggestionsController.userAgent
            let outcome = await Task.detached { await SearchSuggestionFetcher.fetch(url, for: "webkit", userAgent: agent) }.value
            let ms = (ContinuousClock.now - started).components.attoseconds / 1_000_000_000_000_000
                + (ContinuousClock.now - started).components.seconds * 1000
            switch outcome {
            case .suggestions(let list):
                answered[engine] = list
                print("REAL-SUGGEST \(engine.rawValue): \(list.count) in \(ms) ms: \(list.prefix(4).joined(separator: " | "))")
                XCTAssertLessThanOrEqual(list.count, SearchSuggestionFetcher.maxResults)
                XCTAssertFalse(list.contains { $0.lowercased() == "webkit" }, "The typed text itself is dropped")
                XCTAssertTrue(list.allSatisfy { !$0.contains("\n") && $0.count <= SearchSuggestionFetcher.maxLength })
            case .failed(let reason):
                print("REAL-SUGGEST \(engine.rawValue): failed (\(reason)) in \(ms) ms")
            }
        }
        guard answered[.google] != nil || answered[.duckDuckGo] != nil else {
            throw XCTSkip("Neither Google nor DuckDuckGo answered: network trouble")
        }
        XCTAssertFalse((answered[.google] ?? answered[.duckDuckGo] ?? []).isEmpty, "A real engine suggests something for webkit")
    }

    /// The Command Bar with real keys, against DuckDuckGo's real suggestion address.
    func testCommandBarShowsRealDuckDuckGoSuggestions() async throws {
        _ = relaunchSession(storageID: nil)
        SearchSuggestionsController.endpointOverride = SearchEngine.duckDuckGo.suggestionTemplate
        AereSettings.shared.setSearchSuggestionsEnabled(true)
        let browser = try browser
        browser.showCommandBar(.newTab)
        let panel = try XCTUnwrap(commandBarPanel())
        driver.typeKeys("webkit", in: panel)
        let rows = await waitUntil(timeout: 5) { browser.commandBar.suggestions.contains { $0.kind == .searchSuggestion } }
        let titles = browser.commandBar.suggestions.filter { $0.kind == .searchSuggestion }.map(\.title)
        print("REAL-SUGGEST command bar (DuckDuckGo): \(titles.joined(separator: " | ")); last failure: \(browser.commandBar.webSuggestions.lastFailure ?? "none")")
        guard rows else { throw XCTSkip("DuckDuckGo didn't answer in 5 s: network trouble") }
        XCTAssertEqual(browser.commandBar.suggestions.first?.kind, .search, "The plain search stays first")
        XCTAssertEqual(browser.commandBar.webSuggestions.requestsStarted, 1, "One request for the burst of keys")
        driver.pressKey("\u{1b}", keyCode: 53, in: panel)
    }
}
