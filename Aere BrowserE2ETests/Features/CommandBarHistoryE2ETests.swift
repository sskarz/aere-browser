@testable import Aere_Browser
import AppKit
import Foundation
import XCTest

/// (2026-12-12) The Command Bar's History rows: one row per page and per (site, title), no "Redirecting…" pages or link
/// wrappers, the visited site first for text that starts it, and search suggestions before History
/// (Features/CommandBar/HistorySuggestions.swift).
@MainActor
final class CommandBarHistoryE2ETests: AereE2ETestCase {
    static let template = "https://search.test/?q=%s"

    func hit(_ url: String, _ title: String, visits: Int = 1, frecency: Double) -> HistoryHit {
        HistoryHit(url: URL(string: url)!, title: title, visitCount: visits, lastVisitAt: Date(), frecency: frecency)
    }

    /// What the screenshot in the bug showed: three "Messenger" pages, a conversation and three Facebook redirect pages.
    var messengerHistory: [HistoryHit] {
        [
            hit("https://www.facebook.com/login/?next=https%3A%2F%2Fwww.messenger.com%2F", "Redirecting...", frecency: 30),
            hit("https://www.messenger.com/", "Messenger", visits: 9, frecency: 29),
            hit("https://www.messenger.com/t/1234567890/", "Messenger", visits: 4, frecency: 28),
            hit("https://www.messenger.com/e2ee/t/42", "Abhigya Ghimire | Messenger", visits: 3, frecency: 27),
            hit("https://www.facebook.com/l.php?u=https%3A%2F%2Fwww.messenger.com%2Ft%2F9", "Redirecting…", frecency: 26),
            hit("https://www.messenger.com/?ref=bookmarks", "Messenger", frecency: 25),
            hit("http://messenger.com/", "Messenger", frecency: 24),
            hit("https://www.facebook.com/messenger_redirect", "Redirecting", frecency: 23),
        ]
    }

    func rows(_ text: String, history: [HistoryHit], web: [String] = [],
              entries: [CommandBarSuggestion.Entry] = []) -> [CommandBarSuggestion] {
        CommandBarSuggestion.suggestions(for: text, entries: entries, spaces: [], history: history,
                                         searchTemplate: Self.template, webSuggestions: web)
    }

    func describe(_ rows: [CommandBarSuggestion]) -> String {
        rows.map { "\($0.kind.rawValue): \($0.title) [\($0.pageURL?.absoluteString ?? "")]" }.joined(separator: "\n")
    }

    // MARK: Pure ranking

    /// (Review) The top site arrives with History, after the user typed, above the Search row: an unmoved cursor stays on
    /// the first row so Return opens the site; a cursor the user moved stays on the row they chose.
    func testTheCursorStaysOnTheFirstRowWhenTheTopSiteArrives() async throws {
        func bar(_ text: String, entries: [CommandBarSuggestion.Entry] = []) -> CommandBarController {
            let bar = CommandBarController()
            bar.entriesProvider = { entries }
            bar.isTesting = true
            bar.webSuggestionsAllowed = { false }
            bar.answersEnabled = { false }
            bar.askProvider = { _ in nil }
            bar.siteSearchProvider = { [] }
            let history = messengerHistory
            bar.historyProvider = { _ in history }
            bar.historyDelayForTesting = 0.1
            bar.input.stringValue = text
            bar.updateSuggestions()
            return bar
        }
        let still = bar("mess")
        XCTAssertEqual(still.suggestions.first?.kind, .search, "Before History: only the search")
        XCTAssertEqual(still.selectedIndex, 0)
        let arrived = await waitUntil(timeout: 5) { !still.isQueryingHistory }
        XCTAssertTrue(arrived)
        XCTAssertEqual(still.suggestions.first?.action, .open(URL(string: "https://www.messenger.com/")!), describe(still.suggestions))
        XCTAssertEqual(still.selectedIndex, 0, "The cursor stays on the top site")

        let tab = CommandBarSuggestion.Entry(id: UUID(), kind: .tab, title: "Messenger notes", url: URL(string: "https://notes.test/"))
        let moved = bar("messenger", entries: [tab])
        let movedRows = moved.suggestions
        moved.moveSelection(1)
        let chosen = moved.suggestions[moved.selectedIndex]
        XCTAssertGreaterThan(moved.selectedIndex, 0, describe(movedRows))
        let movedArrived = await waitUntil(timeout: 5) { !moved.isQueryingHistory }
        XCTAssertTrue(movedArrived)
        XCTAssertEqual(moved.suggestions[moved.selectedIndex], chosen, "A moved cursor follows its row")
    }

    // MARK: The real bar

    /// History written by real visits, read back by the real bar: the bug's list is one site row, the search, and the
    /// conversation. Saves `commandbar-history-messenger.png` for the pull request.
    func testRealBarShowsTheCleanMessengerList() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        let store = try XCTUnwrap(try workspace.store)
        let profileID = browser.currentSpace.profileID
        let start = Date().addingTimeInterval(-3_600)
        // Oldest first, so the most visited pages end up with the highest frecency.
        for (index, page) in messengerHistory.reversed().enumerated() {
            for visit in 0..<page.visitCount {
                store.recordVisit(profileID: profileID, url: page.url, title: page.title,
                                  at: start.addingTimeInterval(Double(index * 10 + visit)))
            }
        }
        let written = await waitUntilAsync(timeout: 5) { await store.historyCount(profileID: profileID) == self.messengerHistory.count }
        XCTAssertTrue(written)

        XCTAssertTrue(driver.sendKeyEquivalent(characters: "t", modifierFlags: .command, in: window))
        let panel = try XCTUnwrap(commandBarPanel())
        try typeInCommandBar("messenger.com")
        let arrived = await waitUntil(timeout: 5) { !browser.commandBar.isQueryingHistory && browser.commandBar.suggestions.count > 2 }
        try? await Task.sleep(for: .milliseconds(400))
        if let card = panel.contentView { saveSnapshot(of: card, "commandbar-history-messenger") }
        XCTAssertTrue(arrived)
        let list = browser.commandBar.suggestions
        XCTAssertEqual(list.map(\.kind), [.address, .search, .history], describe(list))
        XCTAssertEqual(list.first?.action, .open(URL(string: "https://www.messenger.com/")!))
        XCTAssertEqual(list.last?.title, "Abhigya Ghimire | Messenger")
        driver.pressKey("\u{1b}", keyCode: 53, in: panel)
    }
}
