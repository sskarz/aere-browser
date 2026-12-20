@testable import Aere_Browser
import AppKit
import Foundation
import XCTest

/// (Import test 2026-12-19) A user's Firefox import "didn't bring all their stuff". A real Firefox 162 profile on the Mac
/// mini showed what was dropped silently: history older than 90 days, open and pinned tabs, the search engine, keyword
/// search links (their "%s" became "%25s"), and the Full Disk Access card named Safari for a Firefox import. These
/// tests pin the fixes on fixture homes under /tmp: the tabs and search engine come over, history has no age limit, a
/// keyword link keeps its search page, the summary says what stayed in Firefox, and the permission card names Firefox
/// and a retry after the grant finds the profile it couldn't read before.
@MainActor
final class FirefoxImportE2ETests: AereE2ETestCase {
    private var homes: [FakeBrowserHome] = []
    private var lockedPaths: [String] = []

    override func tearDownWithError() throws {
        for path in lockedPaths { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: path) }
        lockedPaths = []
        homes.forEach { $0.remove() }
        homes = []
        try super.tearDownWithError()
    }

    private func makeHome(_ build: (FakeBrowserHome) throws -> Void) throws -> FakeBrowserHome {
        let home = try FakeBrowserHome.make()
        homes.append(home)
        try build(home)
        return home
    }

    private func detect(_ home: FakeBrowserHome) -> DetectedBrowser? {
        BrowserImporter.detect(ImportSources(home: home.root, appLocator: { _ in nil })).first { $0.kind == .firefox }
    }

    private func session(_ object: Any) throws -> Data {
        FakeBrowserHome.mozLz4(try JSONSerialization.data(withJSONObject: object))
    }

    /// Firefox's session file: a pinned tab, a tab that went back a page (index 1 of 2), a container tab, a hidden
    /// tab and a new-tab page (both skipped) and the pinned page again unpinned, in two windows.
    private var firefoxSession: [String: Any] {
        func tab(_ urls: [String], index: Int? = nil, pinned: Bool = false, hidden: Bool = false,
                 container: Int? = nil) -> [String: Any] {
            var tab: [String: Any] = ["entries": urls.map { ["url": $0, "title": "Title of \($0)"] }, "pinned": pinned,
                                      "hidden": hidden]
            tab["index"] = index ?? urls.count
            if let container { tab["userContextId"] = container }
            return tab
        }
        return ["version": ["sessionrestore", 1], "windows": [
            ["tabs": [
                tab(["https://wombat.example/"], pinned: true),
                tab(["https://kangaroo.example/a", "https://kangaroo.example/b"], index: 1),
                tab(["about:newtab"]),
            ]],
            ["tabs": [
                tab(["https://koala.example/"], container: 2),
                tab(["https://hidden.example/"], hidden: true),
                tab(["https://wombat.example/"]),
            ]],
        ], "_closedWindows": [["tabs": [tab(["https://closed.example/"])]]]]
    }

    /// The fixture Firefox plus what a long-time user has: a page last visited 400 days ago, a `place:` query, a
    /// bookmarklet and a keyword search bookmark, the session file above, and DuckDuckGo as the default engine.
    private func addLongTimeFirefox(to home: FakeBrowserHome) throws -> URL {
        let profile = try home.addFirefox()
        let micro = { (hours: Double) -> Int64 in Int64(home.now.addingTimeInterval(-hours * 3600).timeIntervalSince1970 * 1_000_000) }
        let db = try SQLiteConnection(url: profile.appendingPathComponent("places.sqlite"))
        defer { db.close() }
        try db.run("INSERT INTO moz_places(id, url, title, visit_count, last_visit_date) VALUES(5, ?, 'Old lyrebird', 3, ?)",
                   [.text("https://lyrebird.example/old"), .integer(micro(24 * 400))])
        try db.run("INSERT INTO moz_places(id, url, title, visit_count) VALUES(6, 'javascript:alert(1)', 'Bookmarklet', 0)")
        try db.run("INSERT INTO moz_places(id, url, title, visit_count) VALUES(8, 'https://duckduckgo.com/?q=%s', 'DDG', 0)")
        try db.execute("CREATE TABLE moz_keywords(id INTEGER PRIMARY KEY, keyword TEXT UNIQUE, place_id INTEGER, post_data TEXT)")
        try db.run("INSERT INTO moz_keywords(id, keyword, place_id) VALUES(1, 'd', 8)")
        // id, type, fk, parent, position, title, guid: toolbar = 3, menu = 2 (see FakeBrowserHome.addFirefox).
        for row: (Int, Int, Int, Int, String, String) in [(11, 4, 3, 3, "Recent tags", "b4"), (12, 6, 2, 1, "Bookmarklet", "b5"),
                                                         (13, 8, 3, 4, "Search DDG", "b6")] {
            try db.run("INSERT INTO moz_bookmarks(id, type, fk, parent, position, title, guid) VALUES(?, 1, ?, ?, ?, ?, ?)",
                       [.int(row.0), .int(row.1), .int(row.2), .int(row.3), .text(row.4), .text(row.5)])
        }
        try session(firefoxSession).write(to: profile.appendingPathComponent("sessionstore.jsonlz4"))
        try session(["version": 13, "engines": [["id": "google", "_name": "Google"], ["id": "ddg", "_name": "DuckDuckGo"]],
                     "metaData": ["defaultEngineId": "ddg"]]).write(to: profile.appendingPathComponent("search.json.mozlz4"))
        return profile
    }

    // MARK: Formats

    /// Pinned and open tabs from the session: the page each tab shows, web pages only, each window apart, closed
    /// windows not read.
    func testFirefoxSessionGivesPinnedAndOpenTabs() throws {
        let tabs = try BrowserImportFormats.firefoxTabs(try session(firefoxSession))
        XCTAssertEqual(tabs.pinned.compactMap(\.url?.absoluteString), ["https://wombat.example/"])
        XCTAssertEqual(tabs.windows.map { $0.compactMap(\.url?.absoluteString) },
                       [["https://kangaroo.example/a"], ["https://koala.example/", "https://wombat.example/"]],
                       "the shown entry (index 1), the container tab, the pinned page open again; hidden, new-tab and closed tabs are left out")
        XCTAssertEqual(tabs.pinned.first?.title, "Title of https://wombat.example/")
        XCTAssertThrowsError(try BrowserImportFormats.firefoxTabs(try session(["windows": "nope"])))
        XCTAssertThrowsError(try BrowserImportFormats.firefoxTabs(Data("not a session".utf8)))
        let empty = try BrowserImportFormats.firefoxTabs(try session(["windows": [["tabs": [["entries": []], "junk"]]]]))
        XCTAssertTrue(empty.pinned.isEmpty && empty.windows.allSatisfy(\.isEmpty) && empty.folders.isEmpty)
    }

    /// The default engine: by id (built-in engines are stored without addresses), by a custom engine's address, by the
    /// older `current` name; nothing when Firefox names no default or one Aere doesn't offer.
    func testFirefoxSearchEngineFromItsSearchFile() throws {
        func engine(_ object: [String: Any]) throws -> SearchEngine? {
            BrowserImportFormats.firefoxSearchEngine(try session(object))
        }
        XCTAssertEqual(try engine(["engines": [["id": "ddg", "_name": "DuckDuckGo"]], "metaData": ["defaultEngineId": "ddg"]]),
                       .duckDuckGo)
        XCTAssertEqual(try engine(["engines": [["id": "custom-1", "_name": "My search", "_urls": [
            ["template": "https://kagi.com/search?q={searchTerms}"]]]], "metaData": ["defaultEngineId": "custom-1"]]), .kagi)
        XCTAssertEqual(try engine(["engines": [["_name": "Bing"]], "metaData": ["current": "Bing"]]), .bing)
        XCTAssertEqual(try engine(["engines": [], "metaData": ["defaultEngineId": "google"]]), .google, "an id alone still matches")
        XCTAssertNil(try engine(["engines": [["id": "google", "_name": "Google"]], "metaData": [:]]), "no default chosen")
        XCTAssertNil(try engine(["engines": [["id": "wikipedia", "_name": "Wikipedia (en)"]],
                                 "metaData": ["defaultEngineId": "wikipedia"]]))
        XCTAssertNil(try engine(["engines": [["id": "sp", "_name": "Google via Startpage", "_urls": [
            ["template": "https://www.startpage.com/do/search?q={searchTerms}"]]]], "metaData": ["defaultEngineId": "sp"]]),
                     "a custom engine with its own address isn't matched by its name")
        XCTAssertNil(BrowserImportFormats.firefoxSearchEngine(Data("junk".utf8)))
    }

    /// A keyword search bookmark keeps its search page instead of a link that searches for "%s"; any other address is
    /// left as it is.
    func testKeywordSearchBookmarkKeepsItsSearchPage() {
        XCTAssertEqual(BrowserImportFormats.keywordSearchURL("https://duckduckgo.com/?q=%s")?.absoluteString, "https://duckduckgo.com/?q=")
        XCTAssertEqual(BrowserImportFormats.keywordSearchURL("https://example.com/?q=%S&a=%20")?.absoluteString,
                       "https://example.com/?q=&a=%20")
        let html = BrowserImportFormats.netscapeBookmarks(#"""
            <DL><p><DT><A HREF="https://search.example/?q=%s" SHORTCUTURL="s">S</A>
            <DT><A HREF="https://plain.example/100%sure">Plain</A></DL>
            """#)
        XCTAssertEqual(html.first?.url?.absoluteString, "https://search.example/?q=")
        XCTAssertNotEqual(html.last?.url?.absoluteString, "https://plain.example/100ure", "no keyword: the address isn't cut")
    }

    // MARK: The importer

    /// A long-time Firefox user: old history, tabs, engine and keyword links come over; what can't is counted.
    func testLongTimeFirefoxUserGetsEverythingAndHearsWhatStayed() throws {
        let home = try makeHome { _ = try addLongTimeFirefox(to: $0) }
        let firefox = try XCTUnwrap(detect(home))
        let payload = try BrowserImporter.load(firefox)
        XCTAssertEqual(payload.bookmarks.map(\.title), ["Pinned Tabs", "Open Tabs", "Echidna spines", "Outback", "Search DDG",
                                                         "Bookmarks Menu"])
        XCTAssertEqual(payload.bookmarks.first { $0.title == "Search DDG" }?.url?.absoluteString, "https://duckduckgo.com/?q=")
        XCTAssertEqual(payload.bookmarkCount, 8, "4 bookmarks + 1 pinned + 3 open tabs")
        XCTAssertEqual(payload.bookmarks[1].children.map(\.title), ["Window 1", "Window 2"])
        XCTAssertEqual(payload.nonWebBookmarksLeftOut, 1, "the bookmarklet; Firefox's own place: query isn't counted")
        XCTAssertEqual(payload.bookmarksPastLimit, 0)
        XCTAssertEqual(Set(payload.history.map(\.url.absoluteString)),
                       ["https://echidna.example/", "https://bilby.example/ears", "https://lyrebird.example/old"],
                       "a page visited 400 days ago comes over")
        XCTAssertEqual(payload.historyLeftOut, 0)
        XCTAssertEqual(payload.searchEngine, .duckDuckGo)
        XCTAssertTrue(payload.problems.isEmpty, "\(payload.problems)")

        // Past the history limit, the rest is counted (the newest come over).
        let places = home.root.appendingPathComponent("Library/Application Support/Firefox/Profiles/abcd1234.default-release/places.sqlite")
        let read = try BrowserImportFormats.firefoxHistoryCounting(places, since: BrowserImporter.historySince(Date()), limit: 1)
        XCTAssertEqual(read.entries.map(\.url.absoluteString), ["https://echidna.example/"])
        XCTAssertEqual(read.leftOut, 2)
        XCTAssertEqual(OnboardingWindowController.leftOut(BrowserImportPayload(source: "Firefox", historyLeftOut: 2,
                                                                                nonWebBookmarksLeftOut: 1, bookmarksPastLimit: 3)),
                       ["2 older history entries", "3 bookmarks past the first 5,000", "1 bookmark that isn't a web page"])
        // Open tabs past what one session file is read for are tabs, with their own limit, not bookmarks.
        XCTAssertEqual(OnboardingWindowController.leftOut(BrowserImportPayload(source: "Firefox", tabsLeftOut: 3)),
                       ["3 open tabs past the first 10,000"])

        // The newer session file wins: while Firefox runs it writes recovery.jsonlz4, not sessionstore.jsonlz4.
        let profile = places.deletingLastPathComponent()
        let backups = profile.appendingPathComponent("sessionstore-backups", isDirectory: true)
        try FileManager.default.createDirectory(at: backups, withIntermediateDirectories: true)
        try session(["windows": [["tabs": [["entries": [["url": "https://running.example/", "title": "Running"]], "index": 1]]]]])
            .write(to: backups.appendingPathComponent("recovery.jsonlz4"))
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-3600)],
                                              ofItemAtPath: profile.appendingPathComponent("sessionstore.jsonlz4").path)
        let running = try BrowserImporter.load(firefox)
        XCTAssertEqual(running.bookmarks.first?.title, "Open Tabs")
        XCTAssertEqual(running.bookmarks.first?.children.compactMap(\.url?.absoluteString), ["https://running.example/"])

        // A damaged session file is a note; bookmarks and history still come over.
        try Data("mozLz40\0junk".utf8).write(to: backups.appendingPathComponent("recovery.jsonlz4"))
        let damaged = try BrowserImporter.load(firefox)
        XCTAssertEqual(damaged.problems, ["Firefox's open tabs"])
        XCTAssertEqual(damaged.history.count, 3)
    }

    // MARK: The onboarding path, as a user does it

    /// User story: a long-time Firefox user imports in onboarding. The summary says what came over and what stayed in
    /// Firefox; the tabs sit in "From Firefox"; DuckDuckGo becomes Aere's engine.
    func testUserImportsALongTimeFirefoxAndReadsWhatStayed() async throws {
        let home = try makeHome { _ = try addLongTimeFirefox(to: $0) }
        let controller = try launchOnboarding(scene: "import", extraArguments: [home.launchArgument],
                                              environment: ["AERE_SEARCH_URL_TEMPLATE": ""])
        let window = try onboardingWindow(controller)
        _ = await waitForDetection(controller)
        settle(controller)
        press("aere.onboarding.importButton", in: window)
        let status = await waitForImport(controller)
        XCTAssertEqual(status, "Imported 8 bookmarks and 3 history entries from Firefox. Left in Firefox: 1 bookmark that isn't a web page.")
        saveSnapshot(window: window, "firefox-import-left-in-firefox")
        let space = controller.targetSpace
        let folder = try XCTUnwrap(pinnedFolder("From Firefox", in: space))
        XCTAssertEqual(pinnedTitles(in: space, parent: folder.id),
                       ["Pinned Tabs", "Open Tabs", "Echidna spines", "Outback", "Search DDG", "Bookmarks Menu"])
        let pinned = try XCTUnwrap(pinnedFolder("Pinned Tabs", in: space))
        XCTAssertEqual(pinnedTitles(in: space, parent: pinned.id), ["Title of https://wombat.example/"])
        XCTAssertEqual(AereSettings.shared.searchEngine, .duckDuckGo)

        // Again: nothing new, and it still says what stayed.
        press("aere.onboarding.importButton", in: window)
        let again = await waitForImport(controller)
        XCTAssertEqual(again, "Nothing new to import from Firefox. Already here: 8 bookmarks and 3 history entries. "
                       + "Left in Firefox: 1 bookmark that isn't a web page.")
    }

    /// macOS keeps Firefox's folder private: the card names Firefox (it said Safari), and after the grant Try Again
    /// finds the profile it couldn't read at detection and imports.
    func testPermissionCardNamesFirefoxAndTryAgainImportsAfterTheGrant() async throws {
        let home = try makeHome { try $0.addFirefox() }
        let data = home.root.appendingPathComponent("Library/Application Support/Firefox")
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: data.path)
        lockedPaths.append(data.path)
        let controller = try launchOnboarding(scene: "import", extraArguments: [home.launchArgument])
        let window = try onboardingWindow(controller)
        let found = await waitForDetection(controller)
        XCTAssertEqual(found.first { $0.kind == .firefox }?.profiles.count, 0, "profiles.ini can't be read yet")
        settle(controller)
        press("aere.onboarding.importButton", in: window)
        _ = await waitForImport(controller)
        let card = try XCTUnwrap(driver.findView(identifier: "aere.onboarding.fullDiskAccessCard", in: window) as? OnboardingNoticeCard)
        XCTAssertFalse(card.isHidden)
        XCTAssertEqual(card.title, "Firefox needs your permission")
        XCTAssertEqual(card.message, "macOS keeps Firefox's bookmarks, history and tabs private. Give Aere Full Disk Access "
                       + "in System Settings › Privacy & Security, then try again.")
        XCTAssertEqual(controller.lastImportFailure, "macOS keeps Firefox's data private until Aere has Full Disk Access.")
        saveSnapshot(window: window, "firefox-import-permission-card")

        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: data.path)
        press("aere.onboarding.retryImportButton", in: window)
        let status = await waitForImport(controller)
        XCTAssertEqual(status, "Imported 3 bookmarks and 2 history entries from Firefox.")
        XCTAssertTrue(card.isHidden)
        XCTAssertEqual(OnboardingImportPanel.permissionTitle(for: .safari), "Safari needs your permission")
    }
}
