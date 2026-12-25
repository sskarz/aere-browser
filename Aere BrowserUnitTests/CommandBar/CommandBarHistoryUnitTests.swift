@testable import Aere_Browser
import Foundation
import XCTest

/// (Unit tier, 2026-12-12) The Command Bar's History rows as a pure ranking: one row per page and per (site, title), no
/// "Redirecting…" pages or link wrappers, the visited site first, search suggestions before History
/// (Features/CommandBar/HistorySuggestions.swift). From `CommandBarHistoryE2ETests`, whose controller and real-bar tests
/// stay in the E2E tier.
@MainActor
final class CommandBarHistoryUnitTests: AereUnitTestCase {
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

    /// (Sync) What is open on another device, once each, and not what is open here.
    func testPagesOpenOnAnotherDeviceAreOffered() throws {
        func tab(_ address: String, _ title: String) throws -> SyncTab { try XCTUnwrap(SyncTab(address: address, title: title, space: "")) }
        let elsewhere = try [("MacBook Pro", tab("https://bread.example/rye", "Rye Bread")), ("iPhone", tab("https://bread.example/rye", "Rye Bread")),
                             ("iPhone", tab("https://soup.example/", "Winter Soups")), ("iPhone", tab("https://bread.example/spelt", ""))]
        func far(_ text: String, _ entries: [CommandBarSuggestion.Entry] = []) -> [CommandBarSuggestion] {
            CommandBarSuggestion.suggestions(for: text, entries: entries, spaces: [], history: [], searchTemplate: Self.template, elsewhere: elsewhere)
                .filter { $0.kind == .elsewhere }
        }
        XCTAssertEqual(far("bread").map(\.title), ["Rye Bread", "bread.example"])
        XCTAssertEqual(far("bread").map(\.subtitle), ["On MacBook Pro", "On iPhone"])
        XCTAssertEqual(far("soups").map(\.action), [.open(URL(string: "https://soup.example/")!)])
        XCTAssertEqual(far("").count, 0)
    }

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

    /// (2026-12-21) The report's list: old searches and a sign-in page "by meaning" under a question about something else.
    /// Only pages that share a word of the subject are offered.
    func testPagesFoundByMeaningMustShareAWordOfTheSubject() {
        let question = "do i need to pay for chatgpt to use skydive"
        let found = [
            hit("https://www.google.com/search?q=1", "what does it mean to flummox someone - Google Search", frecency: 9),
            hit("https://www.google.com/search?q=2", "how much have i spent on league of legends - Google Search", frecency: 8),
            hit("https://iforgot.apple.com/", "iforgot.apple.com", frecency: 7),
            hit("https://code.test/skydive", "Control iPhone by voice with Skydive", frecency: 6),
            hit("https://plans.test/", "ChatGPT plans and pricing", frecency: 5),
        ]
        let list = CommandBarSuggestion.suggestions(for: question, entries: [], spaces: [], history: [],
                                                    searchTemplate: Self.template, meaning: found)
        XCTAssertEqual(list.map(\.title), [question, "Control iPhone by voice with Skydive", "ChatGPT plans and pricing"], describe(list))
        XCTAssertEqual(list.map(\.isMeaningMatch), [false, true, true])
        for (text, title, address, shares) in [
            ("flight booking", "Hotel booking confirmation", "https://a.test/", true),
            ("cheap flights", "Flight to Lisbon", "https://a.test/", true),
            ("how much does it cost", "how much have i spent - Google Search", "https://www.google.com/search", false),
            ("delete google account", "cookie dough - Google Search", "https://www.google.com/search", false),
            ("google account", "Help", "https://support.google.com/accounts", true),
            ("skydive pricing", "Plans", "https://skydive.dev/", true),
            ("skydive pricing", "", "https://a.test/skydive", true),
            ("skydive pricing", "Plans", "https://a.test/", false),
            ("東京 天気", "東京の天気予報", "https://a.test/", true),
            ("", "Anything", "https://a.test/", false), ("what is it", "What is it", "https://a.test/", false),
        ] {
            XCTAssertEqual(MeaningMatch.sharesSubject(text, title: title, url: URL(string: address)!), shares, "\(text) / \(title)")
        }
    }

    /// (2026-12-21) The start of a visited site beats a command it only starts an alias of, and a site of exactly that name
    /// beats an alias too ("github"); any other whole name still runs its command. Search is right after them.
    func testAVisitedSiteComesBeforeCommandsTheTextOnlyStarts() {
        func list(_ text: String, _ visited: [HistoryHit]) -> [CommandBarSuggestion] {
            CommandBarSuggestion.suggestions(for: text, entries: [], spaces: [], history: visited,
                                             searchTemplate: Self.template, commands: AppCommand.allCases)
        }
        let github = [hit("https://github.com/acme/app", "acme/app", frecency: 9)]
        for typed in ["git", "github", "github.com"] {
            XCTAssertEqual(list(typed, github).first?.action, .open(URL(string: "https://github.com/")!), describe(list(typed, github)))
        }
        XCTAssertEqual(list("github", []).first?.action, .command(.newGitHubLiveFolder), "Not visited: the alias runs")
        let printables = [hit("https://printables.com/", "Printables", frecency: 9)]
        XCTAssertEqual(list("print", printables).prefix(2).map(\.kind), [.command, .address], describe(list("print", printables)))
        XCTAssertEqual(list("printa", printables).prefix(2).map(\.kind), [.address, .search], describe(list("printa", printables)))
    }

    func testAnOpenTabHidesTheSamePageInHistoryWhateverItsScheme() {
        let tab = CommandBarSuggestion.Entry(id: UUID(), kind: .tab, title: "Docs", url: URL(string: "https://www.example.com/docs"))
        let list = rows("docs", history: [hit("http://example.com/docs/", "Docs", frecency: 5)], entries: [tab])
        XCTAssertEqual(list.filter { $0.kind == .history }.count, 0, describe(list))
    }
}
