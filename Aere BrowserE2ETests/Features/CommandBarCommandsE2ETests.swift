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

    // MARK: Pure ranking

    /// Every command's title, typed exactly (in any case), runs that command; every keyword typed exactly runs a command
    /// that owns it. Before: "Import Passwords" ran Import from Another Browser, "Capture Whole Page" ran Capture Region.
    func testEveryTitleAndKeywordRunsItsOwnCommand() {
        var wrong: [String] = []
        for command in AppCommand.allCases {
            for typed in [command.title, command.title.lowercased(), command.title.uppercased()] {
                let first = commandIn(rows(typed).first)
                if first != command { wrong.append("title \"\(typed)\" → \(first?.rawValue ?? "none")") }
            }
            for keyword in command.keywords {
                let first = commandIn(rows(keyword).first)
                if first.map({ !$0.keywords.contains(keyword) }) ?? true {
                    wrong.append("keyword \"\(keyword)\" (\(command.rawValue)) → \(first?.rawValue ?? "none")")
                }
            }
        }
        XCTAssertTrue(wrong.isEmpty, "First row is another command:\n" + wrong.joined(separator: "\n"))
        // The ones the play-test found.
        for (typed, expected) in [("Import Passwords", AppCommand.importPasswords), ("Capture Whole Page", .captureWholePage),
                                  ("Capture Region to Clipboard", .captureToClipboard),
                                  ("Capture Region to Sketchbook", .captureToEasel),
                                  ("New Feed Folder from GitHub", .newGitHubLiveFolder), ("capture whole", .captureWholePage)] {
            XCTAssertEqual(commandIn(rows(typed).first), expected, "\(typed): \(describe(rows(typed)))")
        }
    }

    /// "Keyword + more words" still runs the command (deliberate: "air traffic control rules"), but the web search is
    /// right under it, never pushed off; a prefix, plural or whole keyword still runs its command.
    func testKeywordPlusWordsKeepsTheSearchRowSecond() {
        for (typed, expected) in [("canvas login", AppCommand.newEasel), ("history of rome", .showHistory),
                                  ("air traffic control rules", .airTraffic)] {
            let list = rows(typed)
            XCTAssertEqual(commandIn(list.first), expected, "\(typed): \(describe(list))")
            XCTAssertEqual(list.dropFirst().first?.kind, .search, "\(typed): \(describe(list))")
        }
        XCTAssertEqual(commandIn(rows("canvas").first), .newEasel)
        XCTAssertEqual(commandIn(rows("hist").first), .showHistory, "A prefix still runs it")
        XCTAssertEqual(commandIn(rows("easels").first), .newEasel, "A plural still runs it")
    }

    /// However many commands the text finds, the web search row (and a visited site's row) stays on the card.
    func testCommandsNeverPushTheSearchRowOff() {
        var cut: [String] = []
        for typed in "abcdefghijklmnopqrstuvwxyz".map(String.init) + ["ca", "se", "sh", "ne", "new", "cap", "split", "re"] {
            let list = rows(typed)
            XCTAssertLessThanOrEqual(list.count, CommandBarSuggestion.maxRows)
            if !list.contains(where: { $0.kind == .search }) { cut.append("\(typed): \(describe(list))") }
        }
        XCTAssertTrue(cut.isEmpty, "No search row:\n" + cut.joined(separator: "\n"))
        // A visited github.com is offered alongside the GitHub feed-folder command.
        let visited = [HistoryHit(url: URL(string: "https://github.com/")!, title: "GitHub", visitCount: 12,
                                  lastVisitAt: Date(), frecency: 40)]
        let list = rows("github", history: visited)
        XCTAssertTrue(list.contains { $0.kind == .address && $0.action == .open(URL(string: "https://github.com/")!) }, describe(list))
        XCTAssertTrue(list.contains { $0.kind == .search }, describe(list))
    }

    /// (Review) With an Ask provider set, the Ask row sits between the commands and the open tabs; it still never
    /// costs a matching open tab (or the search row) its place: one more command gives way instead.
    func testCommandsNeverPushMatchingTabsOffWithTheAskRow() {
        for typed in ["re", "s", "ca", "ne"] {
            let tabs = (1...3).map { CommandBarSuggestion.Entry(id: UUID(), kind: .tab, title: "\(typed) page \($0)",
                                                               url: URL(string: "https://tab\($0).test/")) }
            let ask = AskAIDestination(providerName: "Fixture AI", url: URL(string: "https://ask.test/")!,
                                       question: typed, needsPaste: true)
            let list = CommandBarSuggestion.suggestions(for: typed, entries: tabs, spaces: [], history: [],
                                                        searchTemplate: Self.template, commands: AppCommand.allCases,
                                                        askDestination: ask)
            XCTAssertLessThanOrEqual(list.count, CommandBarSuggestion.maxRows, describe(list))
            XCTAssertTrue(list.contains { $0.kind == .search }, "\(typed): \(describe(list))")
            XCTAssertEqual(list.filter { $0.kind == .tab }.count, 3, "\(typed): \(describe(list))")
        }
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
