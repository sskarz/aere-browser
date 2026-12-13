@testable import Aere_Browser
import AppKit
import Foundation
import XCTest

/// (2026-12-13) What typed text means in the Command Bar: words like `node.js` or `readme.md` search (the address is one
/// row down, and a visited site of that name opens), "keyword words" searches a site straight away, and Reader, Find,
/// Zoom and Web Inspector are commands (Engine/AddressResolver.swift, Features/CommandBar/CommandBarController.swift).
extension CommandBarCommandsE2ETests {
    // MARK: Pure rules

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
        // Without that site keyword, loose "keyword + words" still runs the command (unchanged).
        XCTAssertEqual(commandIn(list("print cats").first), .printPage)
    }

    // MARK: Typed for real

    /// Real keys: `node.js` + Return searches; `readme.md` + ↓ + Return is the address row; a visited `readme.md` is the
    /// first row once History arrives.
    func testTypedWordsSearchAndTheAddressIsOneArrowAway() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        XCTAssertTrue(driver.sendKeyEquivalent(characters: "t", modifierFlags: .command, keyCode: 17, in: window))
        var panel = try XCTUnwrap(commandBarPanel())
        driver.typeKeys("node.js", in: panel)
        XCTAssertEqual(browser.commandBar.input.stringValue, "node.js")
        XCTAssertEqual(browser.commandBar.suggestions.first?.kind, .search, describe(browser.commandBar.suggestions))
        driver.pressReturn(in: panel)
        XCTAssertNil(commandBarPanel())
        let tab = try XCTUnwrap(browser.selectedTab)
        let searched = await waitUntil(timeout: 10) { self.searchedFor(tab) == "node.js" && !tab.state.isLoading }
        XCTAssertTrue(searched, "node.js was searched (\(String(describing: tab.state.url)))")

        // ↓ moves to "Open https://readme.md" (Escape here: the test never reaches the internet).
        XCTAssertTrue(driver.sendKeyEquivalent(characters: "t", modifierFlags: .command, keyCode: 17, in: window))
        panel = try XCTUnwrap(commandBarPanel())
        driver.typeKeys("readme.md", in: panel)
        driver.pressKey(String(UnicodeScalar(UInt16(NSDownArrowFunctionKey))!), keyCode: 125, modifiers: [.function, .numericPad],
                        in: panel)
        XCTAssertEqual(browser.commandBar.selectedIndex, 1)
        let chosen = browser.commandBar.suggestions[browser.commandBar.selectedIndex]
        XCTAssertEqual(chosen.action, .open(URL(string: "https://readme.md")!), describe(browser.commandBar.suggestions))
        if let card = panel.contentView { saveSnapshot(of: card, "addressbar-readme-md-search-first") }
        driver.pressKey("\u{1b}", keyCode: 53, in: panel)
        XCTAssertNil(commandBarPanel())

        // Visited before: History makes it the first row, so Return opens it.
        let store = try XCTUnwrap(try workspace.store)
        let profileID = browser.currentSpace.profileID
        store.recordVisit(profileID: profileID, url: URL(string: "https://readme.md/")!, title: "Readme", at: Date())
        let written = await waitUntilAsync(timeout: 5) {
            await store.searchHistory(profileID: profileID, text: "readme.md").contains { $0.url.host() == "readme.md" }
        }
        XCTAssertTrue(written)
        XCTAssertTrue(driver.sendKeyEquivalent(characters: "t", modifierFlags: .command, keyCode: 17, in: window))
        panel = try XCTUnwrap(commandBarPanel())
        driver.typeKeys("readme.md", in: panel)
        let arrived = await waitUntil(timeout: 5) {
            !browser.commandBar.isQueryingHistory && browser.commandBar.suggestions.first?.kind == .address
        }
        XCTAssertTrue(arrived, describe(browser.commandBar.suggestions))
        XCTAssertEqual(browser.commandBar.suggestions.first?.action, .open(URL(string: "https://readme.md/")!))
        XCTAssertEqual(browser.commandBar.selectedIndex, 0)
        driver.pressKey("\u{1b}", keyCode: 53, in: panel)
    }

    /// Real keys: "fx cats" + Return opens the fixture site's search for "cats" (no Tab); "yt cats" offers YouTube first.
    func testSiteSearchKeywordAndWordsSearchesThatSiteOnReturn() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        defer { AereSettings.shared.siteSearch.restoreDefaults() }
        fixtureServer.registerRoute("/m13b/search") { request in
            let query = URLComponents(string: "http://x/?\(request.query)")?.queryItems?.first { $0.name == "q" }?.value ?? ""
            return .html("<!doctype html><html><head><meta charset=\"utf-8\"><title>Found \(query)</title></head><body></body></html>")
        }
        let template = fixtureURL("/m13b/search").absoluteString + "?q=%s"
        XCTAssertNil(AereSettings.shared.siteSearch.save(keyword: "fx", name: "Fixture", template: template))

        XCTAssertTrue(driver.sendKeyEquivalent(characters: "t", modifierFlags: .command, keyCode: 17, in: window))
        var panel = try XCTUnwrap(commandBarPanel())
        driver.typeKeys("yt cats", in: panel)
        XCTAssertEqual(browser.commandBar.suggestions.first?.title, "Search YouTube for cats")
        XCTAssertEqual(browser.commandBar.suggestions.first?.subtitle, "YouTube")
        panel.contentView?.layoutSubtreeIfNeeded()
        if let card = panel.contentView {
            saveSnapshot(of: card, "addressbar-site-search-words-light")
            panel.appearance = NSAppearance(named: .darkAqua)
            saveSnapshot(of: card, "addressbar-site-search-words-dark")
            panel.appearance = nil
        }
        driver.pressKey("\u{1b}", keyCode: 53, in: panel)

        XCTAssertTrue(driver.sendKeyEquivalent(characters: "t", modifierFlags: .command, keyCode: 17, in: window))
        panel = try XCTUnwrap(commandBarPanel())
        driver.typeKeys("fx cats", in: panel)
        XCTAssertNil(browser.commandBar.siteSearch, "No Tab, no chip")
        XCTAssertEqual(browser.commandBar.suggestions.first?.title, "Search Fixture for cats")
        driver.pressReturn(in: panel)
        XCTAssertNil(commandBarPanel())
        let opened = try XCTUnwrap(browser.selectedTab)
        let loaded = await waitForLoad(of: opened, title: "Found cats")
        XCTAssertTrue(loaded, "Return opened the site's search (\(opened.state.title))")
        XCTAssertEqual(fixtureServer.requestCount(matchingPath: "/m13b/search"), 1)
    }

    /// Real keys: Zoom In / Zoom Out / Actual Size, Find on Page, Web Inspector and Reader run from the bar on a page, and
    /// aren't offered with no page in front.
    func testPageToolsRunFromTheBarAndNeedAPage() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        XCTAssertFalse(browser.availableCommands.contains(.zoomIn), "The start page has no page to zoom")
        XCTAssertFalse(browser.availableCommands.contains(.webInspector))
        XCTAssertTrue(AppCommand.pageToolCommands.allSatisfy { !AppCommand.toolsMenuCommands.contains($0) })

        func run(_ typed: String, expecting command: AppCommand) throws {
            XCTAssertTrue(driver.sendKeyEquivalent(characters: "t", modifierFlags: .command, keyCode: 17, in: window))
            let panel = try XCTUnwrap(commandBarPanel())
            driver.typeKeys(typed, in: panel)
            XCTAssertEqual(commandIn(browser.commandBar.suggestions.first), command,
                           "\(typed): \(describe(browser.commandBar.suggestions))")
            driver.pressReturn(in: panel)
            XCTAssertNil(commandBarPanel())
        }

        let tab = try await openTabAndWait(fixtureURL("/article"))
        let readable = await waitUntil { tab.state.isReaderAvailable }
        XCTAssertTrue(readable)
        try run("zoom in", expecting: .zoomIn)
        XCTAssertEqual(tab.pageZoom, 1.1, accuracy: 0.001)
        try run("zoom out", expecting: .zoomOut)
        XCTAssertEqual(tab.pageZoom, 1.0, accuracy: 0.001)
        try run("zoom out", expecting: .zoomOut)
        XCTAssertLessThan(tab.pageZoom, 1.0)
        try run("actual size", expecting: .actualSize)
        XCTAssertEqual(tab.pageZoom, 1.0, accuracy: 0.001)

        try run("find on page", expecting: .findOnPage)
        XCTAssertTrue(browser.isFindBarVisible)
        driver.typeKeys("Reparenting", in: window)
        XCTAssertEqual(browser.findSession.bar.inputBox.field.stringValue, "Reparenting", "Typing goes to the find field")
        browser.closeFind()

        let engine = try XCTUnwrap(browser.engine as? WebKitTabEngine)
        let before = engine.inspectorRequests.count
        try run("web inspector", expecting: .webInspector)
        XCTAssertEqual(engine.inspectorRequests.count, before + 1)
        XCTAssertEqual(engine.inspectorRequests.last, tab.id)

        try run("reader", expecting: .reader)
        let shown = await waitUntil { self.driver.findView(identifier: "aere.readerOverlay", in: window) != nil }
        XCTAssertTrue(shown, "Reader opened")
        driver.sendKeyEquivalent(characters: "\u{1b}", modifierFlags: [], keyCode: 53, in: window)

        // Ordinary searches that start with these words stay searches.
        for typed in ["find flights", "zoom login", "reader digest", "zoom", "find", "actual", "inspector gadget",
                      "100% cotton shirts", "magnify glass", "distraction free writing"] {
            XCTAssertEqual(rows(typed).first?.kind, .search, "\(typed): \(describe(rows(typed)))")
        }
        // "web" already found Save Page As ("web archive") before; it never finds Web Inspector.
        XCTAssertFalse(rows("web").contains { commandIn($0) == .webInspector }, describe(rows("web")))
        XCTAssertEqual(commandIn(rows("zoom i").first), .zoomIn, "Past the first word, the title is found while typing")
        XCTAssertEqual(commandIn(rows("find o").first), .findOnPage)

        // A page without an article: no Reader; the rest are there.
        let plain = try await openTabAndWait(fixtureURL("/page-a"))
        _ = plain
        XCTAssertFalse(browser.availableCommands.contains(.reader))
        XCTAssertTrue(browser.availableCommands.contains(.findOnPage))
    }
}
