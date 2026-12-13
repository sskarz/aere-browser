@testable import Aere_Browser
import AppKit
import Foundation
import XCTest

/// (Bundle fixes 2026-12-13) A task for an agent typed in the Command Bar ("@claude fix the auth bug…") is never sent
/// to the search engine's suggestion address, with Agents on or off, nor an "@" text that names no agent. A plain search
/// in the same session still is (the negatives aren't vacuous). The other non-search modes (Search <site> after Tab,
/// incognito, setting off) are covered by `testNothingIsSentForAddressesEmailsNumbersShortTextIncognitoSiteSearchOrWhenOff`.
extension SearchSuggestionsE2ETests {
    func testAgentTasksAreNeverSentToTheSuggestionProvider() async throws {
        XCTAssertEqual(SearchSuggestionPolicy.verdict(for: "@claude fix the auth bug in login"), .agentTask)
        XCTAssertEqual(SearchSuggestionPolicy.verdict(for: "  @media query  "), .agentTask)
        XCTAssertEqual(SearchSuggestionPolicy.verdict(for: "email me at work"), .send, "An @ only counts at the start")

        _ = relaunchSession(storageID: nil)
        prepare()
        let wasOn = AereSettings.shared.agentsEnabled
        addTeardownBlock { @MainActor in AereSettings.shared.setAgentsEnabled(wasOn) }
        let bar = try browser
        fixtureServer.clearRequests()

        for agentsOn in [true, false] {
            AereSettings.shared.setAgentsEnabled(agentsOn)
            for text in ["@claude fix the auth bug in login", "@codex refactor the billing page", "@media query examples"] {
                let panel = try openBar(in: bar)
                driver.typeKeys(text, in: panel)
                XCTAssertEqual(bar.commandBar.input.stringValue, text, "Typed for real: \(text)")
                let decided = await waitUntil(timeout: 1.5) { bar.commandBar.webSuggestions.lastVerdict == .agentTask }
                XCTAssertTrue(decided, "\(text) (agents \(agentsOn)) → agentTask, got "
                              + String(describing: bar.commandBar.webSuggestions.lastVerdict))
                XCTAssertEqual(suggestRequests.count, 0, "Nothing sent for \(text) (agents \(agentsOn))")
                XCTAssertTrue(suggestionTitles(bar).isEmpty)
                closeBar(panel)
            }
        }

        // The positive control: the same session still asks for a plain search.
        let panel = try openBar(in: bar)
        driver.typeKeys("auth bug", in: panel)
        let sent = await fixtureServer.waitForRequest(matchingPath: "/suggest", timeout: 3)
        XCTAssertTrue(sent, "A plain search is sent")
        XCTAssertEqual(suggestRequests.map { Self.query(of: $0) }, ["auth bug"])
        closeBar(panel)
    }
}
