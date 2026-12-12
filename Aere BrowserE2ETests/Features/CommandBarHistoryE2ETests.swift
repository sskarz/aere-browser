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

    func testTheMessengerListIsOneSiteRowThenSearchThenTheConversation() {
        let list = rows("messenger.com", history: messengerHistory)
        XCTAssertEqual(list.map(\.kind), [.address, .search, .history], describe(list))
        XCTAssertEqual(list[0].title, "https://www.messenger.com", "The site the user visits, with its www.")
        XCTAssertEqual(list[0].action, .open(URL(string: "https://www.messenger.com/")!))
        XCTAssertEqual(list[0].pageURL, URL(string: "https://www.messenger.com/"), "…with its site icon")
        XCTAssertEqual(list[2].title, "Abhigya Ghimire | Messenger")
        XCTAssertFalse(list.contains { $0.title.lowercased().hasPrefix("redirecting") }, describe(list))
    }

    func testTextThatStartsAVisitedSiteOpensThatSiteFirst() {
        for typed in ["me", "mess", "messenger", "messenger.c", "www.messenger.com", "https://www.mess", "MESSENGER.COM/"] {
            let list = rows(typed, history: messengerHistory)
            XCTAssertEqual(list.first?.action, .open(URL(string: "https://www.messenger.com/")!), "\(typed)\n\(describe(list))")
            XCTAssertEqual(list.dropFirst().first?.kind, .search, "Search stays second for \(typed)")
        }
        // Not the start of the site's name, a path, words, or nothing visited: the old first row.
        XCTAssertEqual(rows("enger", history: messengerHistory).first?.kind, .search)
        XCTAssertEqual(rows("messenger.com/t", history: messengerHistory).first?.action,
                       .open(URL(string: "https://messenger.com/t")!))
        XCTAssertEqual(rows("messenger chat", history: messengerHistory).first?.kind, .search)
        XCTAssertEqual(rows("m", history: messengerHistory).first?.kind, .search, "One letter is too little")
        XCTAssertEqual(rows("example.com", history: messengerHistory).first?.action,
                       .open(URL(string: "https://example.com")!))
        // localhost, IPs and ports never become a top site.
        let local = [hit("http://127.0.0.1:8080/a", "Fixture", frecency: 5), hit("http://localhost/b", "Local", frecency: 4)]
        XCTAssertNotEqual(rows("12", history: local).first?.kind, .address)
        XCTAssertEqual(rows("localhost", history: local).first?.action, .open(URL(string: "http://localhost")!))
    }

    /// (Review) Typed text that names a site never opens a look-alike host the user also visited, even a more visited one.
    func testLookAlikeHostsNeverBecomeTheTopSite() {
        let lookAlikes = [
            hit("https://messenger.com-login.xyz/", "Log in", visits: 20, frecency: 90),
            hit("https://messenger.com.evil.net/", "Messenger", visits: 20, frecency: 80),
            hit("https://www.messenger.com/", "Messenger", visits: 2, frecency: 5),
        ]
        for typed in ["messenger.com", "www.messenger.com", "https://messenger.com/", "messenger.c", "messenger.co"] {
            XCTAssertEqual(HistorySuggestions.topSite(for: typed, in: lookAlikes)?.url,
                           URL(string: "https://www.messenger.com/"), typed)
        }
        // Only look-alikes visited: text with a dot opens nothing from History (the typed address is the first row).
        let onlyLookAlikes = Array(lookAlikes.prefix(2))
        XCTAssertNil(HistorySuggestions.topSite(for: "messenger.com", in: onlyLookAlikes))
        XCTAssertNil(HistorySuggestions.topSite(for: "messenger.c", in: onlyLookAlikes))
        XCTAssertEqual(rows("messenger.com", history: onlyLookAlikes).first?.action, .open(URL(string: "https://messenger.com")!))
        // (Review) A single word too: it must start the site's registrable domain, so the look-alikes are never offered.
        for typed in ["messenger", "mess", "me"] {
            XCTAssertEqual(HistorySuggestions.topSite(for: typed, in: lookAlikes)?.url,
                           URL(string: "https://www.messenger.com/"), typed)
            XCTAssertNil(HistorySuggestions.topSite(for: typed, in: onlyLookAlikes), typed)
        }
        let paypal = [hit("https://paypal.com.secure-login.net/", "PayPal", visits: 9, frecency: 50)]
        XCTAssertNil(HistorySuggestions.topSite(for: "paypal", in: paypal))
        XCTAssertEqual(rows("paypal", history: paypal).first?.kind, .search, "Search stays first")
        // An explicitly typed https:// is kept even when the site was visited over http.
        let http = [hit("http://example.com/a", "Example", frecency: 5)]
        XCTAssertEqual(HistorySuggestions.topSite(for: "https://exa", in: http)?.url, URL(string: "https://example.com/"))
        XCTAssertEqual(HistorySuggestions.topSite(for: "exa", in: http)?.url, URL(string: "http://example.com/"))
        // A site named exactly what was typed beats a more visited longer one.
        let exact = [hit("https://github.community/", "Forum", visits: 9, frecency: 50),
                     hit("https://github.com/", "GitHub", frecency: 2)]
        XCTAssertEqual(HistorySuggestions.topSite(for: "github.com", in: exact)?.url, URL(string: "https://github.com/"))
        XCTAssertEqual(HistorySuggestions.topSite(for: "github.c", in: exact)?.url, URL(string: "https://github.community/"))
    }

    func testDuplicatesCollapseAcrossSchemeWwwSlashFragmentAndTitle() {
        let history = [
            hit("https://www.example.com/docs/", "Docs", frecency: 9),
            hit("http://example.com/docs#intro", "Docs intro", frecency: 8),
            hit("https://example.com/docs?", "Docs", frecency: 7),
            hit("https://example.com/guide", "Docs", frecency: 6),
            hit("https://example.com/guide/2", "Guide two", frecency: 5),
            hit("https://other.com/docs", "Docs", frecency: 4),
            hit("https://example.com/blank", "", frecency: 3),
            hit("https://example.com/blank2", "", frecency: 2),
        ]
        let cleaned = HistorySuggestions.clean(history)
        XCTAssertEqual(cleaned.map(\.url.absoluteString), [
            "https://www.example.com/docs/", "https://example.com/guide/2", "https://other.com/docs",
            "https://example.com/blank", "https://example.com/blank2",
        ], "Same page or same (site, title): the most visited stays; untitled pages are never merged by title")
    }

    /// (Review) Paths and queries keep their case: two videos whose ids differ only by case are two rows.
    func testPathsAndQueriesKeepTheirCase() {
        let cleaned = HistorySuggestions.clean([
            hit("https://www.youtube.com/watch?v=AbC", "Video one", frecency: 2),
            hit("https://youtube.com/watch?v=abc", "Video two", frecency: 1),
            hit("https://YouTube.com/watch?v=AbC", "Video one again", frecency: 0.5),
        ])
        XCTAssertEqual(cleaned.map(\.title), ["Video one", "Video two"])
    }

    func testPassThroughPagesAreNeverOffered() {
        let passThrough = [
            hit("https://www.facebook.com/l.php?u=https%3A%2F%2Fexample.com", "Facebook", frecency: 1),
            hit("https://www.google.com/url?q=https://example.com&sa=D", "", frecency: 1),
            hit("https://t.co/abc", "t.co", frecency: 1),
            hit("https://out.reddit.com/t3_x?url=https%3A%2F%2Fexample.com", "", frecency: 1),
            hit("https://accounts.example.com/signin?continue=https://mail.example.com", "Sign in", frecency: 1),
            hit("https://example.com/anything", "Redirecting...", frecency: 1),
            hit("https://example.com/x", "  Just a moment…  ", frecency: 1),
            hit("https://example.com/y", "Redirecting to example.org", frecency: 1),
        ]
        for page in passThrough { XCTAssertTrue(HistorySuggestions.isPassThrough(page), page.url.absoluteString) }
        let kept = [
            hit("https://www.google.com/search?q=https+example", "https example - Google Search", frecency: 1),
            hit("https://example.com/article?ref=https://news.test", "Article", frecency: 1),
            hit("https://example.com/redirects-explained", "How redirects work", frecency: 1),
            hit("https://www.facebook.com/", "Facebook", frecency: 1),
        ]
        for page in kept { XCTAssertFalse(HistorySuggestions.isPassThrough(page), page.url.absoluteString) }
    }

    func testSearchSuggestionsComeBeforeHistoryAndShareTheCard() {
        let history = (1...8).map { hit("https://site\($0).com/page", "webkit page \($0)", frecency: Double(20 - $0)) }
        let tab = CommandBarSuggestion.Entry(id: UUID(), kind: .tab, title: "WebKit tab", url: URL(string: "https://tab.test/"))
        let web = ["webkit one", "webkit two", "webkit three", "webkit four", "webkit five", "webkit six"]
        let list = rows("webkit", history: history, web: web, entries: [tab])
        XCTAssertEqual(list.count, CommandBarSuggestion.maxRows)
        XCTAssertEqual(list.map(\.kind), [.search, .tab, .searchSuggestion, .searchSuggestion, .searchSuggestion,
                                          .searchSuggestion, .history, .history, .history], describe(list))
        // No History: the suggestions take what is left.
        let only = rows("webkit", history: [], web: web)
        XCTAssertEqual(only.map(\.kind), [.search] + Array(repeating: .searchSuggestion, count: 6), describe(only))
        // (Review) One History hit: the suggestions fill the rest of the card instead of stopping at four.
        let one = rows("webkit", history: Array(history.prefix(1)), web: web, entries: [tab])
        XCTAssertEqual(one.map(\.kind), [.search, .tab] + Array(repeating: .searchSuggestion, count: 6) + [.history],
                       describe(one))
        // Two History hits and more suggestions than fit: History keeps its rows, suggestions take the rest.
        let two = rows("webkit", history: Array(history.prefix(2)), web: web + ["webkit seven", "webkit eight"], entries: [tab])
        XCTAssertEqual(two.count, CommandBarSuggestion.maxRows, describe(two))
        XCTAssertEqual(two.filter { $0.kind == .history }.count, 2, describe(two))
        // (Review) A card nearly full of tabs still keeps one History row under the suggestions.
        let tabs = (1...6).map { CommandBarSuggestion.Entry(id: UUID(), kind: .tab, title: "WebKit tab \($0)",
                                                             url: URL(string: "https://tab\($0).test/")) }
        let pinned = CommandBarSuggestion.Entry(id: UUID(), kind: .pinned, title: "WebKit pinned", url: URL(string: "https://p.test/"))
        let crowded = rows("webkit", history: history, web: web, entries: tabs + [pinned])
        XCTAssertEqual(crowded.count, CommandBarSuggestion.maxRows, describe(crowded))
        XCTAssertEqual(crowded.last?.kind, .history, describe(crowded))
        // No suggestions: History fills the card as before.
        let noWeb = rows("webkit", history: history)
        XCTAssertEqual(noWeb.filter { $0.kind == .history }.count, CommandBarSuggestion.maxRows - 1)
    }

    func testAnOpenTabHidesTheSamePageInHistoryWhateverItsScheme() {
        let tab = CommandBarSuggestion.Entry(id: UUID(), kind: .tab, title: "Docs", url: URL(string: "https://www.example.com/docs"))
        let list = rows("docs", history: [hit("http://example.com/docs/", "Docs", frecency: 5)], entries: [tab])
        XCTAssertEqual(list.filter { $0.kind == .history }.count, 0, describe(list))
    }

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
