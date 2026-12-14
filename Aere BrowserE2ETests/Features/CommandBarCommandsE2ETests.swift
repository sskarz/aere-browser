@testable import Aere_Browser
import AppKit
import Foundation
import XCTest

/// (Play-test 2026-12-12) Which row the Command Bar puts first for a command's name, and when ordinary searches stay
/// searches: a command's exact title runs that command, commands never push the search row off the card, and "@word"
/// with Agents off searches (Features/CommandBar/CommandBarController.swift).
@MainActor
final class CommandBarCommandsE2ETests: AereE2ETestCase {
    static let template = "https://search.test/?q=%s"

    func rows(_ text: String, history: [HistoryHit] = []) -> [CommandBarSuggestion] {
        CommandBarSuggestion.suggestions(for: text, entries: [], spaces: [], history: history,
                                         searchTemplate: Self.template, commands: AppCommand.allCases)
    }

    func commandIn(_ row: CommandBarSuggestion?) -> AppCommand? {
        if case .command(let command) = row?.action { return command }
        return nil
    }

    func describe(_ rows: [CommandBarSuggestion]) -> String {
        rows.map { "\($0.kind.rawValue): \($0.title)" }.joined(separator: " | ")
    }

    // MARK: Typed for real

    func searchedFor(_ tab: BrowserTabHandle) -> String? {
        guard let url = tab.state.url, url.path == "/search" else { return nil }
        // Form encoding: "+" is a space.
        return URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "q" }?.value?
            .replacingOccurrences(of: "+", with: " ")
    }

    /// Types `typed` into the real bar (a new tab) and presses Return: the web search loads and no Sketchbook is made.
    func assertSearches(_ typed: String) async throws {
        let browser = try browser
        let easels = browser.workspace.easels.count
        let tab = try await typeAddress(typed, newTab: true, in: browser)
        let loaded = await waitUntil(timeout: 10) { self.searchedFor(tab) == typed && !tab.state.isLoading }
        XCTAssertTrue(loaded, "\(typed) loaded \(String(describing: tab.state.url))")
        XCTAssertEqual(browser.workspace.easels.count, easels, "No Sketchbook was made")
    }

    /// Before: "Agents are switched off…" (Agents are off by default).
    func testAtGithubSearchesWhileAgentsAreOff() async throws {
        XCTAssertFalse(AereSettings.shared.agentsEnabled, "Agents are off by default")
        try await assertSearches("@github")
    }
}
