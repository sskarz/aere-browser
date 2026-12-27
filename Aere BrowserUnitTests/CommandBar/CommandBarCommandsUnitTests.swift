@testable import Aere_Browser
import Foundation
import XCTest

/// (Unit tier, play-test 2026-12-12 and 2026-12-13) Which row the Command Bar puts first, as a pure ranking: a command's
/// exact title runs it, commands never push the search row or matching tabs off, words that are not real addresses
/// search, site-search keywords, intranet names and "@word" with Agents off. From `CommandBarCommandsE2ETests` and its
/// `+AddressBar`, `+OpenedNames` and `+Agents` files, whose typed-for-real tests stay in the E2E tier.
@MainActor
final class CommandBarCommandsUnitTests: AereUnitTestCase {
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

    /// (Owner, 2026-12-21) "Keyword + more words" is a search: the web search is first and the command the text only
    /// mentions is right under it; a prefix, plural or whole keyword still runs its command.
    func testKeywordPlusWordsSearchesFirstWithTheCommandUnderIt() {
        for (typed, expected) in [("canvas login", AppCommand.newEasel), ("history of rome", .showHistory),
                                  ("air traffic control rules", .airTraffic)] {
            let list = rows(typed)
            XCTAssertEqual(list.first?.kind, .search, "\(typed): \(describe(list))")
            XCTAssertEqual(commandIn(list.dropFirst().first), expected, "\(typed): \(describe(list))")
        }
        XCTAssertEqual(commandIn(rows("capture whole").first), .captureWholePage, "The start of a name still runs it")
        XCTAssertEqual(commandIn(rows("clear hist").first), .clearBrowsingData, "…and the start of a longer alias")
        // One everyday word that only opens a longer alias ("theme colour", "something went wrong") is a search.
        for typed in ["the", "some", "weak", "get", "inst"] {
            XCTAssertEqual(rows(typed).first?.kind, .search, "\(typed): \(describe(rows(typed)))")
            XCTAssertTrue(rows(typed).contains { $0.kind == .command }, "Still offered under it: \(typed)")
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

    /// The public suffix list decides whether the last word is a real top-level domain; a short list of TLDs that are
    /// mostly file types (`.md`, `.py`, …) is searched too when the word is bare.
    func testWordsThatAreNotRealAddressesSearchAndEverythingElseStays() {
        for typed in ["node.js", "file.py", "readme.md", "README.MD", "notes.txt", "main.rs", "build.sh", "photos.zip",
                      "clip.mov", "Main.java", "socket.io.js", "config.yaml", "index.html", "foo.unknownword"] {
            XCTAssertNil(AddressResolver.url(from: typed), "\(typed) searches")
            XCTAssertNotNil(AddressResolver.searchFirstAddress(from: typed, remember: false), "\(typed) can still be opened")
        }
        XCTAssertEqual(AddressResolver.searchFirstAddress(from: "node.js", remember: false)?.absoluteString, "https://node.js")
        XCTAssertEqual(AddressResolver.searchFirstAddress(from: "README.MD", remember: false)?.absoluteString, "https://readme.md")
        XCTAssertNil(AddressResolver.url(from: "node.js."), "A trailing dot is still a search")
        let addresses: [(String, String)] = [
            ("example.com", "https://example.com"), ("foo.co.uk", "https://foo.co.uk"), ("site.dev", "https://site.dev"),
            ("x.ai", "https://x.ai"), ("allegro.pl", "https://allegro.pl"), ("notion.so", "https://notion.so"),
            ("foo.bar", "https://foo.bar"),  // .bar is a real top-level domain
            ("shop.mm", "https://shop.mm"),  // a wildcard rule (*.mm)
            ("www.readme.md", "https://www.readme.md"), ("readme.md/", "https://readme.md/"),
            ("readme.md:8080", "https://readme.md:8080"), ("node.js/docs", "https://node.js/docs"),
            ("example.com/x", "https://example.com/x"), ("readme.md?x=1", "https://readme.md?x=1"),
            ("localhost", "http://localhost"), ("localhost:3000/x", "http://localhost:3000/x"),
            ("127.0.0.1", "http://127.0.0.1"), ("[::1]:8080", "http://[::1]:8080"),
            ("printer.local", "https://printer.local"), ("wiki.corp", "https://wiki.corp"),
            ("app.localhost", "https://app.localhost"), ("site.test", "https://site.test"),
            ("http://node.js", "http://node.js"), ("https://readme.md", "https://readme.md"),
            ("file:///tmp/a.md", "file:///tmp/a.md"), ("about:blank", "about:blank"),
            ("data:text/plain,hi", "data:text/plain,hi"), ("aere://settings", "aere://settings"),
        ]
        for (typed, expected) in addresses {
            XCTAssertEqual(AddressResolver.url(from: typed)?.absoluteString, expected, typed)
            XCTAssertNil(AddressResolver.searchFirstAddress(from: typed, remember: false), typed)
        }
        // Unchanged: these were never addresses and have no "Open" row either.
        for typed in ["javascript:alert(1)", "user@example.com", "3.14", "webkit", "swift concurrency", "node .js"] {
            XCTAssertNil(AddressResolver.url(from: typed), typed)
            XCTAssertNil(AddressResolver.searchFirstAddress(from: typed, remember: false), typed)
        }
        XCTAssertTrue(AddressResolver.isRealTopLevelDomain("com"))
        XCTAssertTrue(AddressResolver.isRealTopLevelDomain("MD"), "Moldova is real; the file rule is separate")
        XCTAssertFalse(AddressResolver.isRealTopLevelDomain("js"))
        // Typing stays private: a word searched first is still never sent for suggestions while typing.
        XCTAssertEqual(SearchSuggestionPolicy.verdict(for: "readme.md"), .address)
        XCTAssertEqual(SearchSuggestionPolicy.verdict(for: "node.js"), .address)
    }

    /// The search row comes first and the address is one row down; a visited site of that exact name opens instead.
    func testSearchFirstThenTheAddressUnlessTheSiteWasVisited() {
        let list = rows("readme.md")
        XCTAssertEqual(list.prefix(2).map(\.kind), [.search, .address], describe(list))
        XCTAssertEqual(list.first?.action, .open(URL(string: "https://search.test/?q=readme.md")!))
        XCTAssertEqual(list.dropFirst().first?.action, .open(URL(string: "https://readme.md")!))
        XCTAssertEqual(list.dropFirst().first?.subtitle, "Open")

        let visited = [HistoryHit(url: URL(string: "https://readme.md/")!, title: "Readme", visitCount: 3,
                                  lastVisitAt: Date(), frecency: 9)]
        let known = rows("readme.md", history: visited)
        XCTAssertEqual(known.first?.action, .open(URL(string: "https://readme.md/")!), describe(known))
        XCTAssertEqual(known.dropFirst().first?.kind, .search, describe(known))
        XCTAssertEqual(known.filter { $0.kind == .address }.count, 1, "No second Open row: \(describe(known))")
        // A site the word only starts (deploy.shop for deploy.sh) never takes the first row or hides the Open row.
        let shop = [HistoryHit(url: URL(string: "https://deploy.shop/")!, title: "Shop", visitCount: 5, lastVisitAt: Date(),
                               frecency: 20)]
        let script = rows("deploy.sh", history: shop)
        XCTAssertEqual(script.prefix(2).map(\.kind), [.search, .address], describe(script))
        XCTAssertEqual(script.dropFirst().first?.action, .open(URL(string: "https://deploy.sh")!))
        // A real address keeps its order: open first, search second, no extra row.
        XCTAssertEqual(rows("example.com").prefix(2).map(\.kind), [.address, .search])
        XCTAssertEqual(rows("example.com").filter { $0.kind == .address }.count, 1)
    }

    /// "keyword words" is "Search <site> for <words>" first; the exact keyword alone keeps the Press Tab row; a command
    /// whose exact title or alias is the whole text still runs first; loose "command keyword + words" comes after.
    func testSiteSearchKeywordWithWordsSearchesThatSiteFirst() {
        func list(_ text: String, sites: [SiteSearchEngine] = SiteSearchEngine.defaults) -> [CommandBarSuggestion] {
            CommandBarSuggestion.suggestions(for: text, entries: [], spaces: [], history: [], searchTemplate: Self.template,
                                             commands: AppCommand.allCases, siteSearches: sites)
        }
        let cats = list("yt cats")
        XCTAssertEqual(cats.first?.title, "Search YouTube for cats", describe(cats))
        XCTAssertEqual(cats.first?.action, .open(URL(string: "https://www.youtube.com/results?search_query=cats")!))
        XCTAssertEqual(cats.dropFirst().first?.kind, .search, "The web search is one row down: \(describe(cats))")
        XCTAssertEqual(list("YT  funny cats ").first?.title, "Search YouTube for funny cats")
        XCTAssertEqual(list("w write").first?.title, "Search Wikipedia for write", "Not New Note (\"write\")")
        // The keyword alone: the web search first, then "Search YouTube · Press Tab", as before.
        let alone = list("yt")
        XCTAssertEqual(alone.first?.kind, .search)
        XCTAssertTrue(alone.contains { $0.title == "Search YouTube" && $0.subtitle == "Press Tab" }, describe(alone))
        XCTAssertNil(list("ytx cats").first { $0.title.hasPrefix("Search YouTube") }, "Only the whole keyword counts")
        XCTAssertNil(CommandBarSuggestion.siteSearchRow(for: "yt ", in: SiteSearchEngine.defaults))

        // A keyword that is also a command word: loose "print" + words searches the site; the exact alias runs Print.
        let print = SiteSearchEngine(id: UUID(), keyword: "print", name: "Printables", template: "https://printables.test/?q=%s")
        let sites = SiteSearchEngine.defaults + [print]
        let loose = list("print cats", sites: sites)
        XCTAssertEqual(loose.first?.title, "Search Printables for cats", describe(loose))
        XCTAssertTrue(loose.contains { commandIn($0) == .printPage }, "Print is still offered: \(describe(loose))")
        let exact = list("print page", sites: sites)
        XCTAssertEqual(commandIn(exact.first), .printPage, "An exact alias still runs: \(describe(exact))")
        XCTAssertEqual(exact.dropFirst().first?.title, "Search Printables for page", describe(exact))
        // Without that site keyword, loose "keyword + words" searches the web, with the command under it.
        let plain = list("print cats")
        XCTAssertEqual(plain.first?.kind, .search, describe(plain))
        XCTAssertEqual(commandIn(plain.dropFirst().first), .printPage, describe(plain))
    }

    /// (Owner, 2026-12-21) The question in the report: "do i need to pay …" has the shape of a question about the user's own
    /// tabs and shares a word with one, so its answers lead, but the search and the Ask row made from the typed text stay
    /// above them, whatever else matches. Before, Return switched to the open tab.
    func testAQuestionIsSearchedFirstAndItsAnswersComeUnderIt() {
        let question = "do i need to pay for chatgpt to use skydive"
        let tab = UUID()
        let page = URL(string: "https://code.test/skydive")!
        let entry = CommandBarSuggestion.Entry(id: tab, kind: .tab, title: "Control iPhone by voice with Skydive", url: page)
        let past = URL(string: "https://app.test/ask")!
        let answers = [CommandBarSuggestion(kind: .tabAnswer, title: entry.title, subtitle: "Open tab · Home",
                                            action: .switchTab(tab), pageURL: page),
                       CommandBarSuggestion(kind: .historyAnswer, title: "Ask", subtitle: "History · Thursday 12:49 · app.test",
                                            action: .open(past), pageURL: past)]
        let ask = AskAIDestination(providerName: "Fixture AI", url: URL(string: "https://ask.test/")!, question: question,
                                   needsPaste: true)
        func list(_ text: String, leads: Bool, ask: AskAIDestination?, web: [String] = []) -> [CommandBarSuggestion] {
            CommandBarSuggestion.suggestions(for: text, entries: [entry], spaces: [], history: [], searchTemplate: Self.template,
                                             commands: AppCommand.allCases, askDestination: ask,
                                             answers: TabsHistoryAnswers(rows: answers, leads: leads), webSuggestions: web)
        }
        for leads in [true, false] {
            let rows = list(question, leads: leads, ask: ask)
            XCTAssertEqual(rows.map(\.kind), [.search, .askAI, .tabAnswer, .historyAnswer], describe(rows))
        }
        XCTAssertEqual(list(question, leads: true, ask: nil).map(\.kind), [.search, .tabAnswer, .historyAnswer])
        // The search engine's suggestions go under leading answers, and the first row is the typed text's own search.
        let suggested = list(question, leads: true, ask: ask, web: ["skydive pricing"])
        XCTAssertEqual(suggested.map(\.kind), [.search, .askAI, .tabAnswer, .historyAnswer, .searchSuggestion], describe(suggested))
        // A leading answer replaces the plain row of the same tab ("voice skydive" matches its title).
        let plain = list("voice skydive", leads: true, ask: ask)
        XCTAssertEqual(plain.filter { $0.action == .switchTab(tab) }.map(\.kind), [.tabAnswer], describe(plain))
        // Commands the text mentions sit between Ask and the answers.
        let both = list("history skydive", leads: true, ask: ask)
        XCTAssertEqual(both.prefix(2).map(\.kind), [.search, .askAI], describe(both))
        XCTAssertEqual(both.lastIndex { $0.kind == .command }.map { $0 + 1 }, both.firstIndex { $0.kind == .tabAnswer }, describe(both))
    }

    func testIntranetNamesSearchFirstUntilOpenedThenOpenFirst() {
        for name in ["jira.acme", "grafana.k8s"] {
            let list = rows(name)
            XCTAssertEqual(list.prefix(2).map(\.kind), [.search, .address], "\(name): \(describe(list))")
            XCTAssertEqual(list.dropFirst().first?.action, .open(URL(string: "https://\(name)")!))
        }
        // A last word with digits is searched with an Open row only when bare; with more, or starting with a digit, it
        // stays a plain search (as before).
        for typed in ["grafana.k8s/d/abc", "1.5x", "v1.2b"] {
            XCTAssertNil(AddressResolver.url(from: typed), typed)
            XCTAssertNil(AddressResolver.searchFirstAddress(from: typed, remember: false), typed)
        }
        let opened = URL(string: "http://jira.acme")!
        let known = CommandBarSuggestion.suggestions(for: "jira.acme", entries: [], spaces: [], history: [],
                                                     searchTemplate: Self.template, commands: AppCommand.allCases,
                                                     openedName: opened)
        XCTAssertEqual(known.prefix(2).map(\.kind), [.address, .search], describe(known))
        XCTAssertEqual(known.first?.action, .open(opened))
        XCTAssertEqual(known.filter { $0.kind == .address }.count, 1, "No second Open row: \(describe(known))")

        // What is remembered: http(s) origins of names searched first, no port.
        XCTAssertEqual(OpenedNameAddresses.origin(of: URL(string: "https://jira.acme/browse/X-1")!), "https://jira.acme")
        XCTAssertEqual(OpenedNameAddresses.origin(of: URL(string: "http://Grafana.K8S/")!), "http://grafana.k8s")
        XCTAssertNil(OpenedNameAddresses.origin(of: URL(string: "https://jira.acme:8443/")!))
        XCTAssertNil(OpenedNameAddresses.origin(of: URL(string: "https://example.com/")!), "Real addresses open anyway")
        XCTAssertNil(OpenedNameAddresses.origin(of: URL(string: "http://127.0.0.1/")!))
        XCTAssertNil(OpenedNameAddresses.origin(of: URL(string: "file:///tmp/jira.acme")!))
    }

    func testIncognitoStillFindsNewPrivateWindow() {
        for typed in ["incognito", "new incognito window", "private window", "new private"] {
            XCTAssertEqual(commandIn(rows(typed).first), .newPrivateWindow, "\(typed): \(describe(rows(typed)))")
        }
        XCTAssertEqual(AppCommand.newPrivateWindow.title, "New Private Window")
        XCTAssertFalse(AppCommand.toolsMenuCommands.contains(.newPrivateWindow), "It is in the File menu already")
    }

    /// "@word" while Agents are off (or in a private window): the search row first, the agent rows under it. With Agents
    /// on, only the agent rows (as before).
    func testAtWordSearchesFirstWhileAgentsAreOff() {
        func list(_ text: String, on: Bool) -> [CommandBarSuggestion] {
            CommandBarSuggestion.suggestions(for: text, entries: [], spaces: [], history: [], searchTemplate: Self.template,
                                             commands: AppCommand.allCases, agentsAvailable: on)
        }
        for typed in ["@github", "@claude fix the tests", "@"] {
            let off = list(typed, on: false)
            XCTAssertEqual(off.first?.kind, .search, "\(typed): \(describe(off))")
            XCTAssertTrue(off.contains { $0.kind == .agentThread }, "The agent rows stay under it: \(typed)")
            XCTAssertEqual(Set(list(typed, on: true).map(\.kind)), [.agentThread], typed)
        }
    }

    // MARK: The window

    /// Another height for the window can cost a key 0.2 s, so it doesn't follow the rows.
    func testTheWindowIsAsHighAsTheFullestCard() {
        let heights = (0...CommandBarSuggestion.maxRows).map { CommandBarCardView.height(rows: $0) }
        let highest = CommandBarCardView.height(rows: CommandBarSuggestion.maxRows)
        for card in heights {
            XCTAssertEqual(CommandBarController.panelHeight(card: card, below: 2_000), highest)
            XCTAssertEqual(CommandBarController.panelHeight(card: card, below: nil), highest)
            // Near the lower end of the screen it goes that far, and further only for the card.
            XCTAssertEqual(CommandBarController.panelHeight(card: card, below: 200.5), max(card, 200))
            XCTAssertEqual(CommandBarController.panelHeight(card: card, below: -10), card)
        }
    }
}
