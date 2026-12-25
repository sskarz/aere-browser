@testable import Aere_Browser
import AppKit
import Foundation
import WebKit
import XCTest

///
/// ---- (consolidated: the former adversarial / QA class) ----
@MainActor
final class HistoryE2ETests: AereE2ETestCase {
    // MARK: Fixtures

    /// `/m12/site?t=<title>&set=<value>`: with `set`, the response sets the cookie `aere_m12=<value>` and the
    /// page stores `localStorage.aere_m12`; every visit reports the cookie the server received, the page's
    /// `document.cookie` and its localStorage value. A text field for focus tests.
    func registerSitePage() {
        fixtureServer.registerRoute("/m12/site") { request in
            let items = URLComponents(string: "http://x/?\(request.query)")?.queryItems ?? []
            func value(_ name: String) -> String? {
                items.first { $0.name == name }?.value.map { String($0.filter { $0.isLetter || $0.isNumber || $0 == " " }) }
            }
            let set = value("set")
            let title = value("t") ?? "Site"
            let server = (request.headers["cookie"] ?? "").filter { $0.isLetter || $0.isNumber || "=_;. ".contains($0) }
            let script = set.map { "localStorage.setItem('aere_m12', '\($0)');" } ?? ""
            return .html("""
            <!doctype html><html><head><meta charset="utf-8"><title>\(title)</title></head>
            <body style="font: 16px sans-serif">
              <div id="load-token">\(UUID().uuidString)</div>
              <input id="field" type="text" style="font-size: 20px; width: 300px; padding: 8px">
              <div id="server-cookie">\(server)</div>
              <div id="doc-cookie"></div>
              <div id="local-storage"></div>
              <script>
                \(script)
                document.getElementById('doc-cookie').textContent = document.cookie;
                document.getElementById('local-storage').textContent = localStorage.getItem('aere_m12') || '';
              </script>
            </body></html>
            """, headers: set.map { ["Set-Cookie": "aere_m12=\($0); Path=/; Max-Age=3600"] } ?? [:])
        }
    }

    func siteURL(title: String, set: String? = nil, secondary: Bool = false) -> URL {
        var path = "/m12/site?t=\(title.replacingOccurrences(of: " ", with: "%20"))"
        if let set { path += "&set=\(set)" }
        return fixtureURL(path, secondary: secondary)
    }

    func pageURL(_ title: String) -> URL {
        fixtureURL("/page-a?title=\(title.replacingOccurrences(of: " ", with: "%20"))")
    }

    // MARK: Helpers

    var profileID: UUID {
        get throws { try browser.currentSpace.profileID }
    }

    var store: AereStore {
        get throws { try XCTUnwrap(workspace.store, "Expected the persistent store") }
    }

    func storedEntries() async throws -> [HistoryHit] {
        let store = try store
        return await store.historyEntries(profileID: try profileID, limit: 10_000)
    }

    func waitForHistoryCount(_ count: Int, timeout: TimeInterval = 5) async throws -> Bool {
        let store = try store
        let profileID = try profileID
        return await waitUntilAsync(timeout: timeout) { await store.historyCount(profileID: profileID) == count }
    }

    func historyCard(in window: NSWindow) -> HistoryCard? {
        driver.findView(identifier: "aere.historyCard", in: window) as? HistoryCard
    }

    func clearCard(in window: NSWindow) -> ClearBrowsingDataCard? {
        driver.findView(identifier: "aere.clearDataCard", in: window) as? ClearBrowsingDataCard
    }

    /// The History card once it shows the answer for `query`.
    func loadedHistoryCard(in window: NSWindow, query: String = "",
                                   file: StaticString = #filePath, line: UInt = #line) async throws -> HistoryCard {
        let loaded = await waitUntil { self.historyCard(in: window)?.loadedQuery == query }
        XCTAssertTrue(loaded, "The History card answers \"\(query)\" (shows \(String(describing: historyCard(in: window)?.loadedQuery)))",
                      file: file, line: line)
        return try XCTUnwrap(historyCard(in: window), file: file, line: line)
    }

    func titles(_ card: HistoryCard) -> [String] { card.entries.map(\.title) }

    /// Types into the focused search field key by key (real key events through the window).
    func typeSearch(_ text: String, in window: NSWindow) throws {
        let field = try textField("aere.historySearchField", in: window)
        if field.currentEditor() == nil { window.makeFirstResponder(field) }
        driver.typeKeys(text, in: window)
    }

    /// Replaces the search text (characters the key-code table doesn't cover: quotes, stars, brackets).
    func setSearch(_ text: String, in window: NSWindow) throws {
        let field = try textField("aere.historySearchField", in: window)
        if field.currentEditor() == nil { window.makeFirstResponder(field) }
        driver.typeText(text, into: field)
    }

    func cookieNames(host: String, in browser: BrowserWindowController) async throws -> [String] {
        let engine = try XCTUnwrap(browser.engine as? WebKitTabEngine)
        let profile = try XCTUnwrap(browser.currentProfile).tabProfile
        let cookies = await engine.dataStore(for: profile).httpCookieStore.allCookies()
        return cookies.filter { $0.domain.trimmingCharacters(in: CharacterSet(charactersIn: ".")) == host }
            .map(\.name).sorted()
    }

    func dataRecordNames(in browser: BrowserWindowController) async throws -> [String] {
        let engine = try XCTUnwrap(browser.engine as? WebKitTabEngine)
        let profile = try XCTUnwrap(browser.currentProfile).tabProfile
        let records = await engine.dataStore(for: profile).dataRecords(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes())
        return records.map(\.displayName).sorted()
    }

    /// Opens a report page (no `set`) and returns what the server received, `document.cookie` and localStorage.
    func report(secondary: Bool = false) async throws -> (server: String, cookie: String, storage: String) {
        let tab = try await openTabAndWait(siteURL(title: "Report", secondary: secondary))
        return (try await text("#server-cookie", in: tab) ?? "?", try await text("#doc-cookie", in: tab) ?? "?",
                try await text("#local-storage", in: tab) ?? "?")
    }

    func clickRow(_ index: Int, of card: HistoryCard, in window: NSWindow) throws {
        let row = try XCTUnwrap(driver.findView(identifier: "aere.historyRow.\(index)", in: window) as? HistoryRowView)
        XCTAssertIdentical(row.superview?.superview?.superview?.superview, card, "The row sits in the card's list")
        let point = windowCenter(of: row)
        window.layoutIfNeeded()
        let root = try XCTUnwrap(window.contentView)
        let hit = root.hitTest(root.superview?.convert(point, from: nil) ?? point)
        XCTAssertIdentical(hit, row, "The click lands on the row (hit \(String(describing: hit)) at \(point), row \(row.convert(row.bounds, to: nil)), key \(window.isKeyWindow))")
        driver.clickInWindow(at: point, in: window)
    }

    /// Presses Clear on the open clear card and waits until the data is gone.
    func confirmClear(in window: NSWindow, browser: BrowserWindowController) async throws {
        let card = try XCTUnwrap(clearCard(in: window))
        XCTAssertTrue(card.clearButton.isEnabled)
        card.clearButton.performClick(nil)
        let done = await waitUntil(timeout: 10) { !browser.isClearingBrowsingData && self.clearCard(in: window) == nil }
        XCTAssertTrue(done, "Clearing finishes and the card goes away")
    }

    func noon(daysAgo: Int) -> Date {
        let calendar = Calendar.current
        let day = calendar.date(byAdding: .day, value: -daysAgo, to: calendar.startOfDay(for: Date()))!
        return day.addingTimeInterval(12 * 3600)
    }

    /// The card's face is paper-light in Light and ink-dark in Dark (sampled below the last control).
    func assertFace(of card: OverlayCardView, dark: Bool, file: StaticString = #filePath, line: UInt = #line) throws {
        card.layoutSubtreeIfNeeded()
        card.displayIfNeeded()
        let bitmap = try XCTUnwrap(driver.captureBitmap(for: card), file: file, line: line)
        let scale = CGFloat(bitmap.pixelsWide) / card.bounds.width
        let face = card.faceRect
        let colour = try XCTUnwrap(driver.srgbColor(in: bitmap, x: Int(face.midX * scale),
                                                     y: Int((face.maxY - 8) * scale)), file: file, line: line)
        let luminance = 0.2126 * colour.redComponent + 0.7152 * colour.greenComponent + 0.0722 * colour.blueComponent
        if dark {
            XCTAssertLessThan(luminance, 0.4, "Dark card face \(colour)", file: file, line: line)
        } else {
            XCTAssertGreaterThan(luminance, 0.7, "Light card face \(colour)", file: file, line: line)
        }
    }

    // MARK: Fixtures

    /// `/m12/site?t=<title>&set=<value>`: as in `HistorySmokeE2ETests` (cookie `aere_m12` + localStorage, and a
    /// report of what the server and the page see).
    func registerQASitePage() {
        fixtureServer.registerRoute("/m12/site") { request in
            let items = URLComponents(string: "http://x/?\(request.query)")?.queryItems ?? []
            func value(_ name: String) -> String? {
                items.first { $0.name == name }?.value.map { String($0.filter { $0.isLetter || $0.isNumber || $0 == " " }) }
            }
            let set = value("set")
            let title = value("t") ?? "Site"
            let server = (request.headers["cookie"] ?? "").filter { $0.isLetter || $0.isNumber || "=_;. ".contains($0) }
            let script = set.map { "localStorage.setItem('aere_m12', '\($0)');" } ?? ""
            return .html("""
            <!doctype html><html><head><meta charset="utf-8"><title>\(title)</title></head>
            <body style="font: 16px sans-serif">
              <div id="load-token">\(UUID().uuidString)</div>
              <div id="server-cookie">\(server)</div>
              <div id="doc-cookie"></div>
              <div id="local-storage"></div>
              <script>
                \(script)
                document.getElementById('doc-cookie').textContent = document.cookie;
                document.getElementById('local-storage').textContent = localStorage.getItem('aere_m12') || '';
              </script>
            </body></html>
            """, headers: set.map { ["Set-Cookie": "aere_m12=\($0); Path=/; Max-Age=3600"] } ?? [:])
        }
    }

    /// Titles a page can set, the way a page sets them (`document.title = …` from script).
    static let hostileTitles: [String] = [
        String(repeating: "Long ", count: 2_000) + "Tail",
        "\u{202E}gpj.exe Kangaroo 🦘",
        "Zero\u{200B}Width Quoll",
        "\"Quoted\" * NEAR(AND OR) -minus : colon",
        "Robert'); DROP TABLE history;--",
        "Line1\nLine2\tTabbed",
        "مرحبا Hebrew שלום",
    ]

    /// `/m12qa/title?n=<i>`: a page whose script sets `hostileTitles[i]` as its title.
    func registerHostileTitlePages() {
        let titles = Self.hostileTitles
        fixtureServer.registerRoute("/m12qa/title") { request in
            let n = URLComponents(string: "http://x/?\(request.query)")?.queryItems?.first { $0.name == "n" }?.value
                .flatMap(Int.init) ?? 0
            let json = (try? JSONEncoder().encode([titles[min(max(n, 0), titles.count - 1)]]))
                .flatMap { String(data: $0, encoding: .utf8) } ?? "[\"?\"]"
            return .html("""
            <!doctype html><html><head><meta charset="utf-8"><title>placeholder</title></head>
            <body><div id="load-token">\(UUID().uuidString)</div>
            <script>document.title = \(json)[0];</script></body></html>
            """)
        }
    }

    /// The same page on the IPv6 loopback literal (the secondary listener is IPv6).
    func ipv6SiteURL(title: String, set: String? = nil) throws -> URL {
        let port = try XCTUnwrap(fixtureServer.secondaryBaseURL.port)
        var path = "/m12/site?t=\(title.replacingOccurrences(of: " ", with: "%20"))"
        if let set { path += "&set=\(set)" }
        return try XCTUnwrap(URL(string: "http://[::1]:\(port)\(path)"))
    }

    func storedTitles(_ profileID: UUID? = nil) async throws -> [String] {
        let store = try store
        let id = try profileID ?? self.profileID
        return await store.historyEntries(profileID: id, limit: 10_000).map(\.title)
    }

    func waitForHistoryCount(_ count: Int, profileID: UUID? = nil, timeout: TimeInterval = 5) async throws -> Bool {
        let store = try store
        let id = try profileID ?? self.profileID
        return await waitUntilAsync(timeout: timeout) { await store.historyCount(profileID: id) == count }
    }

    func escape(_ window: NSWindow) { driver.pressKey("\u{1b}", keyCode: 53, in: window) }

    func cookieNames(host: String, profile: Profile, in browser: BrowserWindowController) async throws -> [String] {
        let engine = try XCTUnwrap(browser.engine as? WebKitTabEngine)
        let cookies = await engine.dataStore(for: profile.tabProfile).httpCookieStore.allCookies()
        return cookies.filter { $0.domain.trimmingCharacters(in: CharacterSet(charactersIn: ".[]")) == host }
            .map(\.name).sorted()
    }

    func dataRecordNames(profile: Profile, in browser: BrowserWindowController) async throws -> [String] {
        let engine = try XCTUnwrap(browser.engine as? WebKitTabEngine)
        let records = await engine.dataStore(for: profile.tabProfile)
            .dataRecords(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes())
        return records.map(\.displayName).sorted()
    }

    func report(_ url: URL) async throws -> (server: String, storage: String) {
        let tab = try await openTabAndWait(url)
        return (try await text("#server-cookie", in: tab) ?? "?", try await text("#local-storage", in: tab) ?? "?")
    }

    /// Opens the clear card (from code), picks `range` and the toggles, presses Clear and waits for the end.
    func clear(_ range: Workspace.ClearRange, history: Bool = true, siteData: Bool = false, cache: Bool = false,
                       in window: NSWindow, browser: BrowserWindowController,
                       file: StaticString = #filePath, line: UInt = #line) async throws {
        browser.showClearBrowsingData()
        let card = try XCTUnwrap(clearCard(in: window), file: file, line: line)
        try choose("aere.clearDataRange.\(range.rawValue)", inPicker: "aere.clearDataRange", in: window)
        for (id, wanted) in [("aere.clearDataHistory", history), ("aere.clearDataSiteData", siteData),
                             ("aere.clearDataCache", cache)] {
            let toggle = try toggle(id, in: window)
            if toggle.isOn != wanted { toggle.performClick(nil) }
        }
        card.clearButton.performClick(nil)
        let done = await waitUntil(timeout: 10) { !browser.isClearingBrowsingData && self.clearCard(in: window) == nil }
        XCTAssertTrue(done, "Clearing finishes and the card goes away", file: file, line: line)
    }

    /// Clicks the view's centre with real mouse events, after checking the click would land on it.
    func click(_ view: NSView, in window: NSWindow, file: StaticString = #filePath, line: UInt = #line) throws {
        window.layoutIfNeeded()
        let point = windowCenter(of: view)
        let root = try XCTUnwrap(window.contentView, file: file, line: line)
        let hit = root.hitTest(root.superview?.convert(point, from: nil) ?? point)
        XCTAssertTrue(hit === view || hit?.isDescendant(of: view) == true,
                      "The click lands on \(view.identifier?.rawValue ?? "\(view)") (hit \(String(describing: hit)))",
                      file: file, line: line)
        driver.clickInWindow(at: point, in: window)
    }

    /// Whether a stored (cleaned) title came from `original`.
    static func matches(storedTitle: String, original: String) -> Bool {
        let words = original.split { !($0.isLetter || $0.isNumber) }.prefix(2).map(String.init)
        return words.allSatisfy { storedTitle.contains($0) }
    }

    /// Labels and buttons that don't fit: a non-row label narrower than its text, a button narrower than its
    /// title, or a control outside its parent. Row titles truncate by design.
    func layoutProblems(in root: NSView) -> [String] {
        var problems: [String] = []
        func name(_ view: NSView, _ text: String) -> String {
            "\(view.identifier?.rawValue ?? String(describing: type(of: view))) \"\(text.prefix(40))\""
        }
        func visit(_ view: NSView, inRow: Bool) {
            guard !view.isHidden, view.alphaValue > 0.01 else { return }
            let inRow = inRow || view is HistoryRowView
            if let label = view as? NSTextField, !label.isEditable, !label.stringValue.isEmpty, label.frame.width > 0,
               !inRow, label.fittingSize.width > label.frame.width + 1.5 {
                problems.append("truncated (\(Int(label.fittingSize.width)) > \(Int(label.frame.width))): " + name(label, label.stringValue))
            }
            if let button = view as? NSButton, !button.title.isEmpty, button.frame.width > 0 {
                let font = AereTheme.nsBodyFont(size: 13, weight: .semibold)
                let text = (button.title as NSString).size(withAttributes: [.font: font]).width
                if text + 8 > button.frame.width { problems.append("button narrower than its title: " + name(button, button.title)) }
            }
            if (view is NSTextField || view is NSButton), let parent = view.superview, !(parent is NSClipView),
               !parent.bounds.insetBy(dx: -1, dy: -1).contains(view.frame), view.frame.width > 0 {
                problems.append("outside its parent: " + name(view, (view as? NSTextField)?.stringValue ?? (view as? NSButton)?.title ?? ""))
            }
            view.subviews.forEach { visit($0, inRow: inRow) }
        }
        visit(root, inRow: false)
        return problems
    }

    // MARK: Tests

    /// Visits Are Grouped Searched And Hostile Titles Never Break The Card. Merged cases, run in order (each starts its own session):
    ///  - HistorySmokeE2ETests.testVisitsAreGroupedByDayNewestFirstAndSearchNarrows (caseVisitsAreGroupedByDayNewestFirstAndSearchNarrows)
    ///  - AdversarialHistoryE2ETests.testHostileTitlesAndSearchTextNeverBreakTheCard (caseHostileTitlesAndSearchTextNeverBreakTheCard)
    /// Guards lessons: #111 #113. (class-wide ones included)
    func testVisitsAreGroupedSearchedAndHostileTitlesNeverBreakTheCard() async throws {
        try await scenario("HistorySmokeE2ETests.testVisitsAreGroupedByDayNewestFirstAndSearchNarrows") { try await caseVisitsAreGroupedByDayNewestFirstAndSearchNarrows() }
        try await scenario("AdversarialHistoryE2ETests.testHostileTitlesAndSearchTextNeverBreakTheCard") { try await caseHostileTitlesAndSearchTextNeverBreakTheCard() }
    }

    // MARK: Card: grouping, order, search

    func caseVisitsAreGroupedByDayNewestFirstAndSearchNarrows() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        let store = try store
        let profileID = try profileID
        let empty = await store.historyCount(profileID: profileID)
        XCTAssertEqual(empty, 0)

        // An empty history says so.
        browser.showHistory()
        var card = try await loadedHistoryCard(in: window)
        XCTAssertTrue(card.entries.isEmpty)
        let emptyLabel = try XCTUnwrap(driver.findView(identifier: "aere.historyEmptyLabel", in: window) as? NSTextField)
        XCTAssertFalse(emptyLabel.isHidden)
        XCTAssertTrue(emptyLabel.stringValue.hasPrefix("No history yet"), emptyLabel.stringValue)
        browser.dismissOverlay()

        // Two pages visited by real navigation today, two older ones written to the store.
        _ = try await openTabAndWait(pageURL("Wombat Facts"))
        _ = try await openTabAndWait(pageURL("Quokka Notes"))
        store.recordVisit(profileID: profileID, url: pageURL("Numbat Yesterday"), title: "Numbat Yesterday",
                          at: noon(daysAgo: 1))
        store.recordVisit(profileID: profileID, url: pageURL("Bilby Archive"), title: "Bilby Archive", at: noon(daysAgo: 3))
        let recorded = try await waitForHistoryCount(4)
        XCTAssertTrue(recorded, "Real visits and stored visits are in history")

        browser.showHistory()
        card = try await loadedHistoryCard(in: window)
        XCTAssertNotNil(driver.findView(identifier: "aere.historyOverlay", in: window))
        XCTAssertEqual(titles(card), ["Quokka Notes", "Wombat Facts", "Numbat Yesterday", "Bilby Archive"], "Newest first")
        XCTAssertEqual(driver.findView(identifier: "aere.historyEmptyLabel", in: window)?.isHidden, true)
        let headers = (0..<3).compactMap { driver.findView(identifier: "aere.historyDayHeader.\($0)", in: window) as? NSTextField }
        XCTAssertEqual(headers.map(\.stringValue),
                       ["Today", "Yesterday", HistoryCard.dayTitle(for: noon(daysAgo: 3), now: Date())])
        XCTAssertNil(driver.findView(identifier: "aere.historyDayHeader.3", in: window))
        XCTAssertFalse(headers[2].stringValue.isEmpty)
        // Headers sit above their rows, in order.
        card.layoutSubtreeIfNeeded()
        let rows = card.rows
        XCTAssertEqual(rows.count, 4)
        let list = try XCTUnwrap(rows[0].superview)
        func top(_ view: NSView) -> CGFloat { view.convert(view.bounds, to: list).minY }
        let tops = [headers[0], rows[0], rows[1], headers[1], rows[2], headers[2], rows[3]].map(top)
        XCTAssertEqual(tops, tops.sorted(), "Each day above its rows")
        XCTAssertEqual(Set(tops).count, tops.count)
        XCTAssertTrue(rows[0].detailLabel.stringValue.hasPrefix("127.0.0.1 · "), rows[0].detailLabel.stringValue)
        XCTAssertEqual(rows[0].accessibilityValue() as? String, pageURL("Quokka Notes").absoluteString)

        // Search: FTS, prefix, case-insensitive, typed with real keys.
        try typeSearch("WOM", in: window)
        card = try await loadedHistoryCard(in: window, query: "WOM")
        XCTAssertEqual(titles(card), ["Wombat Facts"])
        try setSearch("numbat yest", in: window)
        card = try await loadedHistoryCard(in: window, query: "numbat yest")
        XCTAssertEqual(titles(card), ["Numbat Yesterday"], "Every term must match, as a prefix")
        try setSearch("page-a", in: window)
        card = try await loadedHistoryCard(in: window, query: "page-a")
        XCTAssertEqual(card.entries.count, 4, "The URL is searched too, still newest first")
        XCTAssertEqual(titles(card).first, "Quokka Notes")

        // Injection-looking text is harmless: quotes and stars are separators, NEAR( is a word.
        for (query, expected) in [("\"wombat*", ["Wombat Facts"]), ("NEAR(", []), ("*", []), ("\") OR 1=1 --", []),
                                  ("bilby -", ["Bilby Archive"]),
                                  ("title:quokka", ["Quokka Notes"])] {
            try setSearch(query, in: window)
            card = try await loadedHistoryCard(in: window, query: query)
            XCTAssertEqual(titles(card), expected, "Search for \(query)")
        }
        try setSearch("near(", in: window)
        card = try await loadedHistoryCard(in: window, query: "near(")
        let noMatch = try XCTUnwrap(driver.findView(identifier: "aere.historyEmptyLabel", in: window) as? NSTextField)
        XCTAssertFalse(noMatch.isHidden)
        XCTAssertTrue(noMatch.stringValue.contains("matches"), noMatch.stringValue)
        let stillThere = try await waitForHistoryCount(4)
        XCTAssertTrue(stillThere, "Searching never changes history")
        saveSnapshot(window: window, "m12a-history-search-empty-light")

        // Return in the search field opens the first match.
        try setSearch("", in: window)
        card = try await loadedHistoryCard(in: window, query: "")
        XCTAssertEqual(card.entries.count, 4)
        try typeSearch("bilby", in: window)
        card = try await loadedHistoryCard(in: window, query: "bilby")
        driver.pressReturn(in: window)
        let opened = await waitUntil { browser.selectedTab?.state.url == self.pageURL("Bilby Archive") }
        XCTAssertTrue(opened, "Return opens the first row in a new tab")
        XCTAssertNil(historyCard(in: window), "Opening a page closes the card")
    }

    // MARK: 1. Hostile titles and search text

    func caseHostileTitlesAndSearchTextNeverBreakTheCard() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        registerHostileTitlePages()
        let browser = try browser
        let store = try store
        let profileID = try profileID
        for n in Self.hostileTitles.indices {
            let tab = browser.openTab(url: fixtureURL("/m12qa/title?n=\(n)"))
            let loaded = await waitUntil(timeout: 10) { !tab.state.isLoading && tab.state.title != "placeholder" && !tab.state.title.isEmpty }
            XCTAssertTrue(loaded, "Hostile title page \(n) loads")
        }
        let recorded = try await waitForHistoryCount(Self.hostileTitles.count)
        XCTAssertTrue(recorded)
        let stored = try await storedTitles()
        print("M12A-QA stored hostile titles: \(stored.map { String($0.prefix(60)) })")
        XCTAssertTrue(stored.allSatisfy { $0.count <= PageText.maxTitleLength }, "Titles are bounded")
        XCTAssertFalse(stored.contains { $0.contains("\u{202E}") }, "Bidi overrides never reach history")
        XCTAssertFalse(stored.contains { $0.contains("\n") || $0.contains("\t") }, "Titles are single-line")

        browser.showHistory()
        var card = try await loadedHistoryCard(in: window)
        XCTAssertEqual(card.rows.count, Self.hostileTitles.count)
        card.layoutSubtreeIfNeeded()
        for row in card.rows {
            XCTAssertEqual(row.titleLabel.cell?.wraps, false, "One line per title")
            XCTAssertEqual(row.titleLabel.lineBreakMode, .byTruncatingTail)
            XCTAssertLessThanOrEqual(row.titleLabel.frame.maxX, row.openButton.frame.minX)
            XCTAssertLessThanOrEqual(row.titleLabel.frame.maxY, row.detailLabel.frame.minY + 0.5)
        }
        saveSnapshot(of: card, "m12a-qa-hostile-titles")

        func expect(_ query: String, _ indices: [Int], file: StaticString = #filePath, line: UInt = #line) async throws {
            try setSearch(query, in: window)
            card = try await loadedHistoryCard(in: window, query: query, file: file, line: line)
            let want = Set(indices.map { n in stored.first { Self.matches(storedTitle: $0, original: Self.hostileTitles[n]) } ?? "?" })
            XCTAssertEqual(Set(titles(card)), want, "Search for \(query.debugDescription)", file: file, line: line)
            XCTAssertEqual(card.rows.count, card.entries.count, file: file, line: line)
        }
        try await expect("kangaroo", [1])
        try await expect("quoll", [2])
        try await expect("width", [2])
        try await expect("\"quoted\"", [3])
        try await expect("NEAR", [3])
        try await expect("AND OR", [3])
        try await expect("-minus", [3])
        try await expect("colon :", [3])
        try await expect("NEAR(AND", [3])
        try await expect("DROP TABLE", [4])
        try await expect("robert');", [4])
        try await expect("line2", [5])
        try await expect("tabbed", [5])
        try await expect("مرحبا", [6])
        try await expect("שלום", [6])
        try await expect("long", [0])
        // Punctuation, symbols and invisible characters alone match nothing (never everything).
        for query in ["()", "--", "\"\"", "*:*", "'", "🦘", "\u{202E}", "%", "_", "\\", ")"] {
            try await expect(query, [])
            let empty = try XCTUnwrap(driver.findView(identifier: "aere.historyEmptyLabel", in: window) as? NSTextField)
            XCTAssertFalse(empty.isHidden, "No-match label for \(query.debugDescription)")
        }
        // Whitespace only (a zero-width space counts: Foundation trims it) is the whole list, as for an empty field.
        for blank in ["   ", "\u{200B}", " \t "] {
            try setSearch(blank, in: window)
            card = try await loadedHistoryCard(in: window, query: blank)
            XCTAssertEqual(card.entries.count, Self.hostileTitles.count, "Search for \(blank.debugDescription)")
        }
        // A huge query (100 KB, many terms) answers without stalling and matches nothing it shouldn't.
        let huge = String(repeating: "zz ", count: 35_000)
        let started = Date()
        try setSearch(huge, in: window)
        card = try await loadedHistoryCard(in: window, query: huge)
        XCTAssertTrue(card.entries.isEmpty)
        XCTAssertLessThan(Date().timeIntervalSince(started), 3, "A huge query answers quickly")
        let intact = await store.historyCount(profileID: profileID)
        XCTAssertEqual(intact, Self.hostileTitles.count, "Searching never changes history (the table is still there)")
        browser.dismissOverlay()
    }

    /// Opening And Deleting Rows Stay Consistent Under Rapid Input. Merged cases, run in order (each starts its own session):
    ///  - HistorySmokeE2ETests.testOpeningAndDeletingRowsAndTheListCap (caseOpeningAndDeletingRowsAndTheListCap)
    ///  - AdversarialHistoryE2ETests.testDeletedRowsNeverComeBackAndRapidDeletesAllLand (caseDeletedRowsNeverComeBackAndRapidDeletesAllLand)
    ///  - AdversarialHistoryE2ETests.testReturnRightAfterTypingOpensTheMatchNotTheNewestPage (caseReturnRightAfterTypingOpensTheMatchNotTheNewestPage)
    /// Guards lessons: #114.
    func testOpeningAndDeletingRowsStayConsistentUnderRapidInput() async throws {
        try await scenario("HistorySmokeE2ETests.testOpeningAndDeletingRowsAndTheListCap") { try await caseOpeningAndDeletingRowsAndTheListCap() }
        try await scenario("AdversarialHistoryE2ETests.testDeletedRowsNeverComeBackAndRapidDeletesAllLand") { try await caseDeletedRowsNeverComeBackAndRapidDeletesAllLand() }
        try await scenario("AdversarialHistoryE2ETests.testReturnRightAfterTypingOpensTheMatchNotTheNewestPage") { try await caseReturnRightAfterTypingOpensTheMatchNotTheNewestPage() }
    }

    /// (Managing things) The History card: ⌫ on the marked row with Undo that brings it back whole, the menu with the whole
    /// site, and an answer under way that doesn't bring a deleted page back.
    func testDeletingAPageOrItsSiteWithUndo() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        ItemUndo.seconds = 1000
        defer { ItemUndo.seconds = ItemUndo.standardSeconds }
        let browser = try browser, store = try store, profileID = try profileID
        let pages = ["https://a.example/1", "https://www.a.example/2", "https://b.example/3", "https://a.example/4"]
        for (index, address) in pages.enumerated() {
            for visit in 0...index {
                store.recordVisit(profileID: profileID, url: URL(string: address)!, title: "Page \(index + 1)",
                                  at: Date().addingTimeInterval(-Double(600 + index * 60 + visit)))
            }
        }
        let recorded = try await waitForHistoryCount(4)
        XCTAssertTrue(recorded)
        let before = try await storedEntries()

        browser.showHistory()
        let card = try await loadedHistoryCard(in: window)
        XCTAssertEqual(titles(card), ["Page 1", "Page 2", "Page 3", "Page 4"])
        let rowMenu = try XCTUnwrap(card.rows[0].contextMenu?())
        XCTAssertEqual(ItemMenuRule.problems(in: rowMenu, needs: [.delete]), [], "\(rowMenu.items.map(\.title))")

        // ↓ ↓ ⌫: the second one.
        driver.pressKey("\u{F701}", keyCode: 125, in: window)
        driver.pressKey("\u{F701}", keyCode: 125, in: window)
        driver.pressKey("\u{7F}", keyCode: 51, in: window)
        XCTAssertEqual(titles(card), ["Page 1", "Page 3", "Page 4"])
        let one = try await waitForHistoryCount(3)
        XCTAssertTrue(one)
        XCTAssertEqual(card.list.keyboard?.entryID, "https://b.example/3", "The mark is on the one that took its place")
        XCTAssertEqual(browser.undoToasts.last?.message, "Deleted “Page 2” from History")
        try XCTUnwrap(browser.undoToasts.last).onUndo?()
        let isBack = await waitUntil { self.titles(card) == ["Page 1", "Page 2", "Page 3", "Page 4"] }
        XCTAssertTrue(isBack, "\(titles(card))")
        let after = try await storedEntries()
        XCTAssertEqual(after, before, "Title, visits, time and rank")

        // The whole site, from the menu; Undo with the card closed.
        let menu = try XCTUnwrap(card.rows[0].contextMenu?())
        try press("aere.history.menu.deleteSite", in: menu)
        XCTAssertEqual(titles(card), ["Page 3"], "a.example and its subdomains")
        let site = try await waitForHistoryCount(1)
        XCTAssertTrue(site)
        browser.dismissOverlay()
        try XCTUnwrap(browser.undoToasts.last).onUndo?()
        let all = try await waitForHistoryCount(4)
        XCTAssertTrue(all)
        let found = await store.searchHistory(profileID: profileID, text: "page")
        XCTAssertEqual(found.count, 4, "Search finds them again")

        // Clearing beats Undo: the site is forgotten while the Undo is still offered.
        browser.showHistory()
        let again = try await loadedHistoryCard(in: window)
        try press("aere.history.menu.delete", in: try XCTUnwrap(again.rows[0].contextMenu?()))
        XCTAssertEqual(titles(again), ["Page 2", "Page 3", "Page 4"])
        await browser.workspace.forgetSite(host: "www.a.example", profileID: profileID)
        try XCTUnwrap(browser.undoToasts.last).onUndo?()
        let isSaid = await waitUntil { browser.rootView.pageNotice.message == "Already deleted" }
        XCTAssertTrue(isSaid)
        let left = try await storedEntries()
        XCTAssertEqual(left.map(\.title), ["Page 3"])
    }

    /// A delete is about the History on screen, not that of the Space the window went to meanwhile.
    func testADeleteIsAboutTheProfileTheCardShows() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser, store = try store, mine = try profileID
        let work = try browser.workspace.createProfileWithSpace(name: "Work")
        let url = try XCTUnwrap(URL(string: "https://a.example/1"))
        for id in [mine, work.profile.id] { store.recordVisit(profileID: id, url: url, title: "Page", at: Date()) }
        browser.showHistory()
        let card = try await loadedHistoryCard(in: window)
        let hit = try XCTUnwrap(card.rows.first?.hit)
        browser.switchToSpace(work.space.id)
        XCTAssertEqual(browser.currentSpace.profileID, work.profile.id)
        card.onDelete?(hit)
        let isGone = await waitUntilAsync { await store.historyCount(profileID: mine) == 0 }
        XCTAssertTrue(isGone)
        let others = await store.historyCount(profileID: work.profile.id)
        XCTAssertEqual(others, 1)
    }

    /// Pages agents visited are in a hidden profile with no History card: they go with the person's. Other profiles keep theirs.
    func testClearingHistoryTakesThePagesAgentsVisited() async throws {
        _ = relaunchSession(storageID: nil, arguments: [])
        let workspace = try browser.workspace, store = try store, mine = try profileID
        let work = try workspace.createProfileWithSpace(name: "Work").profile.id
        let agent = try workspace.createProfileWithSpace(name: "Agent").profile.id
        workspace.setAgentProfile(agent)
        let old = try XCTUnwrap(URL(string: "https://old.example/1")), new = try XCTUnwrap(URL(string: "https://www.new.example/1"))
        for id in [mine, work, agent] {
            store.recordVisit(profileID: id, url: old, title: "Old", at: Date().addingTimeInterval(-86_400 * 3))
            store.recordVisit(profileID: id, url: new, title: "New", at: Date())
        }
        func counts() async -> [Int] {
            var counts: [Int] = []
            for id in [mine, work, agent] { counts.append(await store.historyCount(profileID: id)) }
            return counts
        }
        let before = await counts()
        XCTAssertEqual(before, [2, 2, 2])

        await workspace.clearBrowsingData(profileID: mine, since: nil, history: false, siteData: true, cache: false)
        let kept = await counts()
        XCTAssertEqual(kept, [2, 2, 2], "Only cookies and site data")
        await workspace.clearBrowsingData(profileID: mine, since: Workspace.ClearRange.lastHour.since(), history: true, siteData: false, cache: false)
        let lastHour = await counts()
        XCTAssertEqual(lastHour, [1, 2, 1])
        await workspace.forgetSite(host: "old.example", profileID: mine)
        let forgotten = await counts()
        XCTAssertEqual(forgotten, [0, 2, 0])
    }

    // MARK: Card: open, delete, cap, Esc

    func caseOpeningAndDeletingRowsAndTheListCap() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        let store = try store
        let profileID = try profileID
        for title in ["Alpha Page", "Beta Page", "Gamma Page"] { _ = try await openTabAndWait(pageURL(title)) }
        let recorded = try await waitForHistoryCount(3)
        XCTAssertTrue(recorded)
        let tabsBefore = browser.tabs.count

        // A real click on a row opens its page in a new tab of this Space and closes the card.
        browser.showHistory()
        var card = try await loadedHistoryCard(in: window)
        XCTAssertEqual(titles(card), ["Gamma Page", "Beta Page", "Alpha Page"])
        try clickRow(1, of: card, in: window)
        let opened = await waitUntil {
            browser.selectedTab?.state.url == self.pageURL("Beta Page") && browser.tabs.count == tabsBefore + 1
        }
        XCTAssertTrue(opened, "Clicking a row opens it in a new tab")
        XCTAssertNil(historyCard(in: window))
        let loaded = await waitForLoad(of: try XCTUnwrap(browser.selectedTab), title: "Beta Page")
        XCTAssertTrue(loaded)

        // The open button does the same.
        browser.showHistory()
        card = try await loadedHistoryCard(in: window)
        let open = try XCTUnwrap(driver.findView(identifier: "aere.historyOpenButton.2", in: window) as? NSButton)
        open.performClick(nil)
        let openedByButton = await waitUntil { browser.selectedTab?.state.url == self.pageURL("Alpha Page") }
        XCTAssertTrue(openedByButton)
        XCTAssertNil(historyCard(in: window))
        // The new visit is recorded when the page finishes loading.
        let revisited = await waitUntilAsync {
            await store.historyEntries(profileID: profileID, limit: 1).first?.title == "Alpha Page"
        }
        XCTAssertTrue(revisited)

        // × deletes one page: from the card at once, from the store (and its FTS index).
        browser.showHistory()
        card = try await loadedHistoryCard(in: window)
        XCTAssertEqual(card.entries.count, 3)
        let doomed = card.entries[0]
        XCTAssertEqual(doomed.title, "Alpha Page", "Reopening Alpha made it the newest visit")
        let delete = try XCTUnwrap(driver.findView(identifier: "aere.historyDeleteButton.0", in: window) as? NSButton)
        delete.performClick(nil)
        XCTAssertEqual(card.entries.count, 2)
        XCTAssertFalse(card.entries.contains { $0.url == doomed.url })
        XCTAssertNil(driver.findView(identifier: "aere.historyDeleteButton.2", in: window), "Its row is gone")
        let deleted = try await waitForHistoryCount(2)
        XCTAssertTrue(deleted, "The store lost the page")
        let ftsHits = await store.searchHistory(profileID: profileID, text: "alpha")
        XCTAssertTrue(ftsHits.isEmpty, "The FTS index forgot it too")
        let commandBarHits = await store.searchHistory(profileID: profileID, text: "beta")
        XCTAssertEqual(commandBarHits.map(\.title), ["Beta Page"])

        // Esc (a real key press, the search field focused) closes the card.
        try typeSearch("g", in: window)
        _ = try await loadedHistoryCard(in: window, query: "g")
        driver.pressKey("\u{1b}", keyCode: 53, in: window)
        XCTAssertNil(historyCard(in: window), "Esc closes the History card")

        // At most 200 rows, inside a list that scrolls.
        let many = (0..<230).map { i in
            ImportedHistoryEntry(url: fixtureURL("/page-b?n=\(i)"), title: i == 0 ? "Oldest Wallaby" : "Bulk \(i)",
                                 visitCount: 1,
                                 lastVisit: noon(daysAgo: 2).addingTimeInterval(Double(i)))
        }
        let written = await store.importHistory(profileID: profileID, entries: many)
        XCTAssertEqual(written, 230)
        browser.showHistory()
        card = try await loadedHistoryCard(in: window)
        XCTAssertEqual(card.rows.count, HistoryCard.maxRows)
        XCTAssertEqual(card.entries.first?.title, "Beta Page")
        let list = try XCTUnwrap(driver.findView(identifier: "aere.historyList", in: window) as? NSScrollView)
        card.layoutSubtreeIfNeeded()
        XCTAssertLessThanOrEqual(list.frame.height, HistoryCard.maxListHeight + 1)
        let last = try XCTUnwrap(driver.findView(identifier: "aere.historyRow.199", in: window))
        XCTAssertGreaterThan(list.frame.height, HistoryCard.maxListHeight / 2, "The list grew to show its rows")
        XCTAssertFalse(list.documentVisibleRect.intersects(last.frame), "The last row starts out of view")
        XCTAssertTrue(list.documentVisibleRect.intersects(card.rows[0].frame), "The first row is in view")
        // Real scroll-wheel events (pixel deltas) down to the end of the list.
        func lastRowShown() -> Bool { list.documentVisibleRect.intersection(last.frame).height >= last.frame.height - 1 }
        for _ in 0..<40 where !lastRowShown() {
            let wheel = try XCTUnwrap(CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: -400,
                                              wheel2: 0, wheel3: 0))
            list.scrollWheel(with: try XCTUnwrap(NSEvent(cgEvent: wheel)))
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertTrue(lastRowShown(), "The list scrolls to the last row (visible \(list.documentVisibleRect), row \(last.frame))")
        XCTAssertFalse(card.entries.contains { $0.title == "Oldest Wallaby" }, "The oldest entries are past the cap")
        try setSearch("walla", in: window)
        card = try await loadedHistoryCard(in: window, query: "walla")
        XCTAssertEqual(titles(card), ["Oldest Wallaby"], "Search reaches entries beyond the first 200")
        browser.dismissOverlay()
    }

    // MARK: 3. Deleting while a search is in flight, and rapid deletes

    func caseDeletedRowsNeverComeBackAndRapidDeletesAllLand() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        let store = try store
        let profileID = try profileID
        let names = ["Aardvark", "Albatross", "Alpaca", "Anteater", "Armadillo", "Axolotl"]
        for (i, name) in names.enumerated() {
            store.recordVisit(profileID: profileID, url: pageURL(name), title: name,
                              at: Date().addingTimeInterval(-Double(600 + i * 60)))
        }
        let recorded = try await waitForHistoryCount(names.count)
        XCTAssertTrue(recorded)

        browser.showHistory()
        var card = try await loadedHistoryCard(in: window)
        XCTAssertEqual(titles(card), names)
        // Start a search, then press × before it answers: the answer must not bring the page back.
        try setSearch("a", in: window)
        let doomed = card.entries[0]
        (try XCTUnwrap(driver.findView(identifier: "aere.historyDeleteButton.0", in: window) as? NSButton)).performClick(nil)
        XCTAssertFalse(card.entries.contains { $0.url == doomed.url })
        card = try await loadedHistoryCard(in: window, query: "a")
        XCTAssertFalse(titles(card).contains(doomed.title), "A search that was in flight doesn't resurrect a deleted row: \(titles(card))")
        let afterOne = try await waitForHistoryCount(names.count - 1)
        XCTAssertTrue(afterOne)

        // Five real clicks on the first ×, back to back (each lands on whatever row is first by then).
        for _ in 0..<3 {
            let delete = try XCTUnwrap(driver.findView(identifier: "aere.historyDeleteButton.0", in: window))
            try click(delete, in: window)
        }
        XCTAssertEqual(card.entries.count, names.count - 4)
        let afterFour = try await waitForHistoryCount(names.count - 4)
        XCTAssertTrue(afterFour, "Every × landed in the store")
        let left = try await storedTitles()
        XCTAssertEqual(left, titles(card), "The card and the store agree")
        // Deleting the last rows shows the empty state for the current query.
        while let delete = driver.findView(identifier: "aere.historyDeleteButton.0", in: window) as? NSButton {
            delete.performClick(nil)
        }
        let empty = try XCTUnwrap(driver.findView(identifier: "aere.historyEmptyLabel", in: window) as? NSTextField)
        XCTAssertFalse(empty.isHidden)
        XCTAssertTrue(empty.stringValue.contains("matches"), empty.stringValue)
        let none = try await waitForHistoryCount(0)
        XCTAssertTrue(none)
        browser.dismissOverlay()
    }

    // MARK: 2. Return before the search has answered

    func caseReturnRightAfterTypingOpensTheMatchNotTheNewestPage() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        let store = try store
        let profileID = try profileID
        store.recordVisit(profileID: profileID, url: pageURL("Bilby Burrow"), title: "Bilby Burrow", at: noon(daysAgo: 2))
        _ = try await openTabAndWait(pageURL("Newest Page"))
        let recorded = try await waitForHistoryCount(2)
        XCTAssertTrue(recorded)
        let tabsBefore = browser.tabs.count

        browser.showHistory()
        var card = try await loadedHistoryCard(in: window)
        XCTAssertEqual(titles(card), ["Newest Page", "Bilby Burrow"])
        // Type and press Return in the same breath: the answer for "bilby" isn't in yet.
        try setSearch("bilby", in: window)
        XCTAssertNotEqual(card.loadedQuery, "bilby", "The search has not answered yet")
        driver.pressReturn(in: window)
        let opened = await waitUntil { browser.tabs.count == tabsBefore + 1 }
        XCTAssertTrue(opened, "Return opens a page once the answer is in")
        XCTAssertEqual(browser.selectedTab?.state.url, pageURL("Bilby Burrow"),
                       "Return opens the first match for what was typed, not the newest page in history")
        XCTAssertNil(historyCard(in: window))

        // Return with a query that matches nothing (answered or not) does nothing and keeps the card.
        browser.showHistory()
        card = try await loadedHistoryCard(in: window)
        try setSearch("zzqx", in: window)
        driver.pressReturn(in: window)
        card = try await loadedHistoryCard(in: window, query: "zzqx")
        driver.pressReturn(in: window)
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(browser.tabs.count, tabsBefore + 1, "Return with no match opens nothing")
        XCTAssertNotNil(historyCard(in: window), "and leaves the card open")
        // A Return pressed for an older text never fires for a newer one.
        try setSearch("newest", in: window)
        driver.pressReturn(in: window)
        try setSearch("zzqy", in: window)
        card = try await loadedHistoryCard(in: window, query: "zzqy")
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(browser.tabs.count, tabsBefore + 1, "Return for \"newest\" was superseded by more typing")
        XCTAssertNotNil(historyCard(in: window))
        escape(window)
        XCTAssertNil(historyCard(in: window))
    }

    /// Command YMenu Items Command Bar And Fast Typing. Merged cases, run in order (each starts its own session):
    ///  - HistorySmokeE2ETests.testCommandYMenuItemsAndCommandBarOpenTheCards (caseCommandYMenuItemsAndCommandBarOpenTheCards)
    ///  - AdversarialHistoryE2ETests.testFastTypingAndCommandYSpamKeepOneConsistentCard (caseFastTypingAndCommandYSpamKeepOneConsistentCard)
    /// Guards lessons: #113.
    func testCommandYMenuItemsCommandBarAndFastTyping() async throws {
        try await scenario("HistorySmokeE2ETests.testCommandYMenuItemsAndCommandBarOpenTheCards") { try await caseCommandYMenuItemsAndCommandBarOpenTheCards() }
        try await scenario("AdversarialHistoryE2ETests.testFastTypingAndCommandYSpamKeepOneConsistentCard (#113)") { try await caseFastTypingAndCommandYSpamKeepOneConsistentCard() }
    }

    // MARK: Entry points

    func caseCommandYMenuItemsAndCommandBarOpenTheCards() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        registerSitePage()
        let browser = try browser
        let tab = try await openTabAndWait(siteURL(title: "Field Page"))
        let recorded = try await waitForHistoryCount(1)
        XCTAssertTrue(recorded)

        // ⌘Y as a real key event while a field inside the page has keyboard focus.
        let web = try webView(of: tab)
        window.makeFirstResponder(web)
        let clicked = try await clickElement("#field", in: web)
        XCTAssertTrue(clicked)
        let focused = await waitUntilAsync(timeout: 3) {
            ((try? await self.js("document.activeElement && document.activeElement.id", in: tab)) as? String) == "field"
        }
        XCTAssertTrue(focused)
        driver.typeKeys("abc", in: window)
        let typed = await waitUntilAsync(timeout: 3) { ((try? await self.inputValue("#field", in: tab)) ?? nil) == "abc" }
        XCTAssertTrue(typed)
        XCTAssertTrue(driver.sendKeyEquivalent(characters: "y", modifierFlags: .command, keyCode: 16, in: window),
                      "⌘Y is handled")
        var card = try await loadedHistoryCard(in: window)
        XCTAssertEqual(titles(card), ["Field Page"])
        let fieldValue = try await inputValue("#field", in: tab)
        XCTAssertEqual(fieldValue, "abc", "⌘Y typed nothing into the page")
        driver.pressKey("\u{1b}", keyCode: 53, in: window)
        XCTAssertNil(historyCard(in: window), "Esc closes it")

        // The History menu: Show All History (⌘Y) and Clear History….
        if let mainMenu = NSApp.mainMenu, !mainMenu.items.isEmpty {
            func item(_ title: String) -> NSMenuItem? { self.menuItem(titled: title, in: mainMenu) }
            let show = try XCTUnwrap(item("Show All History"))
            XCTAssertEqual(show.keyEquivalent, "y")
            XCTAssertEqual(show.keyEquivalentModifierMask, .command)
            XCTAssertEqual(show.menu?.title, "History")
            let showMenu = try XCTUnwrap(show.menu)
            showMenu.update()
            showMenu.performActionForItem(at: showMenu.index(of: show))
            card = try await loadedHistoryCard(in: window)
            XCTAssertEqual(card.entries.count, 1, "History ▸ Show All History")
            browser.dismissOverlay()
            let clear = try XCTUnwrap(item("Clear History…"))
            XCTAssertEqual(clear.menu?.title, "History")
            let clearMenu = try XCTUnwrap(clear.menu)
            clearMenu.performActionForItem(at: clearMenu.index(of: clear))
            XCTAssertNotNil(clearCard(in: window), "History ▸ Clear History…")
            browser.dismissOverlay()
            XCTAssertNil(item("Show History…"), "History commands aren't repeated in Tools")
        } else {
            XCTFail("The test host has a main menu")
        }

        // Command Bar commands.
        XCTAssertTrue(browser.availableCommands.contains(.showHistory))
        XCTAssertTrue(browser.availableCommands.contains(.clearBrowsingData))
        try runCommand("show history", in: browser)
        card = try await loadedHistoryCard(in: window)
        XCTAssertEqual(card.entries.count, 1, "\"Show History\" from the Command Bar")
        try runCommand("clear browsing data", in: browser)
        XCTAssertNotNil(clearCard(in: window), "\"Clear Browsing Data\" from the Command Bar")
        XCTAssertNil(historyCard(in: window))
        driver.pressKey("\u{1b}", keyCode: 53, in: window)
        XCTAssertNil(clearCard(in: window), "Esc closes the clear card")
        browser.showCommandBar(.newTab)
        try typeInCommandBar("clear hist")
        let offered = await waitUntil { browser.commandBar.suggestions.first?.action == .command(.clearBrowsingData) }
        XCTAssertTrue(offered, "\"clear hist\" offers Clear Browsing Data first")
        try commandBarCommand(#selector(NSResponder.cancelOperation(_:)))

        // The History card's "Clear History…" opens the clear card; Cancel goes back to History.
        browser.showHistory()
        _ = try await loadedHistoryCard(in: window)
        let clearButton = try XCTUnwrap(driver.findView(identifier: "aere.historyClearButton", in: window) as? NSButton)
        clearButton.performClick(nil)
        let clearData = try XCTUnwrap(clearCard(in: window))
        XCTAssertEqual(clearData.range, .lastHour, "Last Hour is the default range")
        XCTAssertEqual(pickerItems("aere.clearDataRange", in: window),
                       ["aere.clearDataRange.lastHour", "aere.clearDataRange.today", "aere.clearDataRange.todayAndYesterday",
                        "aere.clearDataRange.all"])
        for id in ["aere.clearDataHistory", "aere.clearDataSiteData", "aere.clearDataCache"] {
            XCTAssertTrue(try toggle(id, in: window).isOn, "\(id) starts on")
        }
        let cancel = try XCTUnwrap(driver.findView(identifier: "aere.clearDataCancelButton", in: window) as? NSButton)
        cancel.performClick(nil)
        _ = try await loadedHistoryCard(in: window)
        XCTAssertNil(clearCard(in: window), "Cancel returns to History")
        let unchanged = try await waitForHistoryCount(1)
        XCTAssertTrue(unchanged, "Cancel clears nothing")
        browser.dismissOverlay()
    }

    // MARK: 4. Fast typing, ⌘Y spam

    func caseFastTypingAndCommandYSpamKeepOneConsistentCard() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        _ = try browser
        let store = try store
        let profileID = try profileID
        let many = (0..<150).map { i in
            ImportedHistoryEntry(url: fixtureURL("/page-b?n=\(i)"), title: ["Wombat Alpha", "Wombat Beta", "Quokka Gamma"][i % 3] + " \(i)",
                                 visitCount: 1, lastVisit: noon(daysAgo: 1).addingTimeInterval(Double(i)))
        }
        let written = await store.importHistory(profileID: profileID, entries: many)
        XCTAssertEqual(written, 150)

        // ⌘Y five times as real key equivalents: one card, one overlay.
        for _ in 0..<5 {
            XCTAssertTrue(driver.sendKeyEquivalent(characters: "y", modifierFlags: .command, keyCode: 16, in: window))
        }
        var card = try await loadedHistoryCard(in: window)
        XCTAssertEqual(driver.findViews(identifier: "aere.historyCard", in: window).count, 1)
        XCTAssertEqual(driver.findViews(identifier: "aere.historyOverlay", in: window).count, 1)
        XCTAssertEqual(card.rows.count, 150)

        // Real keys, no waiting between them.
        let field = try textField("aere.historySearchField", in: window)
        let focused = await waitUntil { field.currentEditor() != nil }
        if !focused { window.makeFirstResponder(field) }
        // (Letters only: digits would also match the fixture port in every URL, lesson 113.)
        driver.typeKeys("wombat al", in: window)
        XCTAssertEqual(field.stringValue, "wombat al")
        card = try await loadedHistoryCard(in: window, query: "wombat al")
        XCTAssertEqual(card.entries.count, 50)
        XCTAssertTrue(card.entries.allSatisfy { $0.title.hasPrefix("Wombat Alpha") }, "\(titles(card).prefix(5))")
        // Backspace back to "wombat ", then retype a different word: the final text wins.
        for _ in 0..<2 { driver.pressKey("\u{7f}", keyCode: 51, in: window) }
        driver.typeKeys("bx", in: window)
        driver.pressKey("\u{7f}", keyCode: 51, in: window)
        driver.typeKeys("e", in: window)
        XCTAssertEqual(field.stringValue, "wombat be")
        card = try await loadedHistoryCard(in: window, query: "wombat be")
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertEqual(card.loadedQuery, field.stringValue, "No older answer replaced the newest one")
        XCTAssertEqual(card.entries.count, 50)
        XCTAssertTrue(card.entries.allSatisfy { $0.title.hasPrefix("Wombat Beta") }, "\(titles(card).prefix(5))")

        // ⌘Y while the card is open with a query: a fresh card with an empty search.
        XCTAssertTrue(driver.sendKeyEquivalent(characters: "y", modifierFlags: .command, keyCode: 16, in: window))
        card = try await loadedHistoryCard(in: window)
        XCTAssertEqual(card.searchText, "")
        XCTAssertEqual(driver.findViews(identifier: "aere.historyCard", in: window).count, 1)
        escape(window)
        XCTAssertNil(historyCard(in: window))
        XCTAssertNil(driver.findView(identifier: "aere.historyOverlay", in: window))
    }

    /// Clearing Ranges And Profiles Remove Exactly What They Should. Merged cases, run in order (each starts its own session):
    ///  - HistorySmokeE2ETests.testClearLastHourRemovesHistoryCookiesAndStorage (caseClearLastHourRemovesHistoryCookiesAndStorage)
    ///  - HistorySmokeE2ETests.testClearingOnlyHistoryKeepsCookiesAndRangesKeepOlderVisits (caseClearingOnlyHistoryKeepsCookiesAndRangesKeepOlderVisits)
    ///  - AdversarialHistoryE2ETests.testRangeBoundariesAreExactAndOtherProfilesAreUntouched (caseRangeBoundariesAreExactAndOtherProfilesAreUntouched)
    ///  - AdversarialHistoryE2ETests.testForgetAndClearNeverTouchAnotherProfilesHistoryOrCookies (caseForgetAndClearNeverTouchAnotherProfilesHistoryOrCookies)
    func testClearingRangesAndProfilesRemoveExactlyWhatTheyShould() async throws {
        try await scenario("HistorySmokeE2ETests.testClearLastHourRemovesHistoryCookiesAndStorage") { try await caseClearLastHourRemovesHistoryCookiesAndStorage() }
        try await scenario("HistorySmokeE2ETests.testClearingOnlyHistoryKeepsCookiesAndRangesKeepOlderVisits") { try await caseClearingOnlyHistoryKeepsCookiesAndRangesKeepOlderVisits() }
        try await scenario("AdversarialHistoryE2ETests.testRangeBoundariesAreExactAndOtherProfilesAreUntouched") { try await caseRangeBoundariesAreExactAndOtherProfilesAreUntouched() }
        try await scenario("AdversarialHistoryE2ETests.testForgetAndClearNeverTouchAnotherProfilesHistoryOrCookies") { try await caseForgetAndClearNeverTouchAnotherProfilesHistoryOrCookies() }
    }

    // MARK: Clearing

    func caseClearLastHourRemovesHistoryCookiesAndStorage() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        registerSitePage()
        let browser = try browser
        let store = try store
        let profileID = try profileID
        let site = try await openTabAndWait(siteURL(title: "Alpha Site", set: "alpha"))
        let storage = try await text("#local-storage", in: site)
        XCTAssertEqual(storage, "alpha")
        let before = try await report()
        XCTAssertTrue(before.server.contains("aere_m12=alpha"), "The server got the cookie: \(before.server)")
        XCTAssertTrue(before.cookie.contains("aere_m12=alpha"), before.cookie)
        XCTAssertEqual(before.storage, "alpha", "localStorage was written")
        let cookiesBefore = try await cookieNames(host: "127.0.0.1", in: browser)
        XCTAssertEqual(cookiesBefore, ["aere_m12"])
        let recordsBefore = try await dataRecordNames(in: browser)
        print("M12A-RECORDS before clear: \(recordsBefore)")
        XCTAssertTrue(recordsBefore.contains("127.0.0.1"), "WebKit names the site's record after its host: \(recordsBefore)")
        store.recordVisit(profileID: profileID, url: pageURL("Old Page"), title: "Old Page", at: noon(daysAgo: 3))
        let recorded = try await waitForHistoryCount(3)
        XCTAssertTrue(recorded, "Alpha, the report page and the old page")

        // History card → Clear History… → Last Hour, everything ticked → Clear → back to History.
        browser.showHistory()
        _ = try await loadedHistoryCard(in: window)
        (try XCTUnwrap(driver.findView(identifier: "aere.historyClearButton", in: window) as? NSButton)).performClick(nil)
        saveSnapshot(window: window, "m12a-clear-data-card-in-window-light")
        try await confirmClear(in: window, browser: browser)
        let card = try await loadedHistoryCard(in: window)
        XCTAssertEqual(titles(card), ["Old Page"], "Only the visit from three days ago is left")
        browser.dismissOverlay()
        let stored = try await storedEntries()
        XCTAssertEqual(stored.map(\.title), ["Old Page"])

        let cookiesAfter = try await cookieNames(host: "127.0.0.1", in: browser)
        XCTAssertEqual(cookiesAfter, [], "The cookie is gone")
        let after = try await report()
        XCTAssertFalse(after.server.contains("aere_m12"), "The server no longer gets it: \(after.server)")
        XCTAssertFalse(after.cookie.contains("aere_m12"), after.cookie)
        XCTAssertEqual(after.storage, "", "localStorage is gone")
    }

    func caseClearingOnlyHistoryKeepsCookiesAndRangesKeepOlderVisits() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        registerSitePage()
        let browser = try browser
        let store = try store
        let profileID = try profileID
        _ = try await openTabAndWait(siteURL(title: "Beta Site", set: "beta"))
        let yesterdayEarly = Calendar.current.date(byAdding: .day, value: -1,
                                                   to: Calendar.current.startOfDay(for: Date()))!.addingTimeInterval(60)
        // Half an hour ago, but never before midnight (always "today").
        let halfHourAgo = max(Date().addingTimeInterval(-1800), Calendar.current.startOfDay(for: Date()))
        store.recordVisit(profileID: profileID, url: pageURL("Half Hour Ago"), title: "Half Hour Ago", at: halfHourAgo)
        store.recordVisit(profileID: profileID, url: pageURL("Early Yesterday"), title: "Early Yesterday", at: yesterdayEarly)
        store.recordVisit(profileID: profileID, url: pageURL("Three Days Ago"), title: "Three Days Ago", at: noon(daysAgo: 3))
        let recorded = try await waitForHistoryCount(4)
        XCTAssertTrue(recorded)

        // Today, history only.
        browser.showClearBrowsingData()
        let card = try XCTUnwrap(clearCard(in: window))
        try choose("aere.clearDataRange.today", inPicker: "aere.clearDataRange", in: window)
        XCTAssertEqual(card.range, .today)
        XCTAssertEqual(card.rangePicker.button.accessibilityValue() as? String, "today")
        XCTAssertEqual(card.rangePicker.title, "Today ▾")
        try toggle("aere.clearDataSiteData", in: window).performClick(nil)
        try toggle("aere.clearDataCache", in: window).performClick(nil)
        XCTAssertFalse(try toggle("aere.clearDataSiteData", in: window).isOn)
        XCTAssertEqual(try toggle("aere.clearDataCache", in: window).accessibilityValue() as? String, "off")
        try await confirmClear(in: window, browser: browser)
        var titles = try await storedEntries().map(\.title)
        XCTAssertEqual(titles, ["Early Yesterday", "Three Days Ago"], "Today's visits went, older ones stayed")
        let cookies = try await cookieNames(host: "127.0.0.1", in: browser)
        XCTAssertEqual(cookies, ["aere_m12"], "History only: the cookie stays")
        let kept = try await report()
        XCTAssertTrue(kept.server.contains("aere_m12=beta"), kept.server)
        XCTAssertEqual(kept.storage, "beta", "History only: localStorage stays")

        // Nothing ticked: Clear is off and does nothing.
        browser.showClearBrowsingData()
        for id in ["aere.clearDataHistory", "aere.clearDataSiteData", "aere.clearDataCache"] {
            try toggle(id, in: window).performClick(nil)
        }
        let idle = try XCTUnwrap(clearCard(in: window))
        XCTAssertFalse(idle.clearButton.isEnabled, "Clear is off with nothing ticked")
        idle.clearButton.performClick(nil)
        XCTAssertFalse(browser.isClearingBrowsingData)
        XCTAssertNotNil(clearCard(in: window))
        browser.dismissOverlay()

        // Today and Yesterday, history only: the visit from three days ago stays.
        browser.showClearBrowsingData()
        try choose("aere.clearDataRange.todayAndYesterday", inPicker: "aere.clearDataRange", in: window)
        try toggle("aere.clearDataSiteData", in: window).performClick(nil)
        try toggle("aere.clearDataCache", in: window).performClick(nil)
        try await confirmClear(in: window, browser: browser)
        titles = try await storedEntries().map(\.title)
        XCTAssertEqual(titles, ["Three Days Ago"])

        // All History, history only: empty, the cookie still there.
        browser.showClearBrowsingData()
        try choose("aere.clearDataRange.all", inPicker: "aere.clearDataRange", in: window)
        XCTAssertEqual(try XCTUnwrap(clearCard(in: window)).range, .all)
        try toggle("aere.clearDataSiteData", in: window).performClick(nil)
        try toggle("aere.clearDataCache", in: window).performClick(nil)
        try await confirmClear(in: window, browser: browser)
        let count = await store.historyCount(profileID: profileID)
        XCTAssertEqual(count, 0)
        let stillThere = try await cookieNames(host: "127.0.0.1", in: browser)
        XCTAssertEqual(stillThere, ["aere_m12"])

        // The range boundaries.
        let now = Date()
        XCTAssertEqual(Workspace.ClearRange.lastHour.since(now: now), now.addingTimeInterval(-3600))
        XCTAssertEqual(Workspace.ClearRange.today.since(now: now), Calendar.current.startOfDay(for: now))
        XCTAssertEqual(Workspace.ClearRange.todayAndYesterday.since(now: now),
                       Calendar.current.date(byAdding: .day, value: -1, to: Calendar.current.startOfDay(for: now)))
        XCTAssertNil(Workspace.ClearRange.all.since(now: now))
    }

    // MARK: 6. Range boundaries, other profiles

    func caseRangeBoundariesAreExactAndOtherProfilesAreUntouched() async throws {
        let calendar = Calendar.current
        let now = Date()
        let startOfToday = calendar.startOfDay(for: now)
        if now.timeIntervalSince(startOfToday) < 15 * 60 || calendar.date(byAdding: .day, value: 1, to: startOfToday)!
            .timeIntervalSince(now) < 5 * 60 {
            throw XCTSkip("Too close to midnight for day-boundary seeds")
        }
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        let workspace = try workspace
        let store = try store
        let home = try profileID
        let (work, _) = try makeWorkSpace(in: browser)
        let startOfYesterday = calendar.date(byAdding: .day, value: -1, to: startOfToday)!
        let hourAgo = now.addingTimeInterval(-3600)
        // Seeds 30 s either side of each boundary (well clear of the seconds the test takes).
        var seeds: [(String, Date)] = [
            ("Hour Inside", hourAgo.addingTimeInterval(30)), ("Hour Outside", hourAgo.addingTimeInterval(-30)),
            ("Today Inside", startOfToday.addingTimeInterval(30)), ("Today Outside", startOfToday.addingTimeInterval(-30)),
            ("Yesterday Inside", startOfYesterday.addingTimeInterval(30)),
            ("Yesterday Outside", startOfYesterday.addingTimeInterval(-30)),
        ]
        seeds.sort { $0.1 > $1.1 }
        for (title, date) in seeds {
            store.recordVisit(profileID: home, url: pageURL(title), title: title, at: date)
            store.recordVisit(profileID: work.id, url: pageURL(title), title: "Work " + title, at: date)
        }
        let recorded = try await waitForHistoryCount(seeds.count)
        XCTAssertTrue(recorded)
        let workRecorded = try await waitForHistoryCount(seeds.count, profileID: work.id)
        XCTAssertTrue(workRecorded)

        // Each clear removes from what the previous ones left: in the first hour after midnight "Last Hour" already
        // takes the visits just before midnight, so the expectation is cumulative, not per range from the full seeds.
        var remaining = seeds
        for range in [Workspace.ClearRange.lastHour, .today, .todayAndYesterday, .all] {
            try await clear(range, in: window, browser: browser)
            let since = range.since()
            remaining = remaining.filter { seed in since.map { seed.1 < $0 } ?? false }
            let expected = remaining.map(\.0)
            let left = try await storedTitles()
            XCTAssertEqual(left, expected, "\(range.title) deletes exactly the visits at or after \(String(describing: since))")
            let workLeft = try await storedTitles(work.id)
            XCTAssertEqual(workLeft.count, seeds.count, "\(range.title) never touches the other profile's history")
        }
        // Store-level: a visit exactly at `since` is inside (>=).
        let exact = Date(timeIntervalSince1970: (Date().timeIntervalSince1970 - 100).rounded())
        store.recordVisit(profileID: home, url: pageURL("Exact"), title: "Exact", at: exact)
        store.recordVisit(profileID: home, url: pageURL("Just Before"), title: "Just Before", at: exact.addingTimeInterval(-0.001))
        _ = try await waitForHistoryCount(2)
        let removed = await workspace.deleteHistory(profileID: home, since: exact)
        XCTAssertEqual(removed, 1)
        let exactLeft = try await storedTitles()
        XCTAssertEqual(exactLeft, ["Just Before"])
    }

    func caseForgetAndClearNeverTouchAnotherProfilesHistoryOrCookies() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        registerQASitePage()
        let browser = try browser
        let home = try XCTUnwrap(browser.currentProfile)
        let homeSpace = browser.currentSpace
        let (work, workSpace) = try makeWorkSpace(in: browser)
        browser.switchToSpace(workSpace.id)
        _ = try await openTabAndWait(siteURL(title: "Work Site", set: "work"))
        browser.switchToSpace(homeSpace.id)
        _ = try await openTabAndWait(siteURL(title: "Home Site", set: "home"))
        let homeRecorded = try await waitForHistoryCount(1, profileID: home.id)
        let workRecorded = try await waitForHistoryCount(1, profileID: work.id)
        XCTAssertTrue(homeRecorded && workRecorded)
        let homeCookies = try await cookieNames(host: "127.0.0.1", profile: home, in: browser)
        let workCookies = try await cookieNames(host: "127.0.0.1", profile: work, in: browser)
        XCTAssertEqual(homeCookies, ["aere_m12"])
        XCTAssertEqual(workCookies, ["aere_m12"])

        // Forget This Site on 127.0.0.1 in Home (real presses on the button).
        XCTAssertEqual(browser.selectedTab?.state.url?.host(), "127.0.0.1")
        browser.showSiteSettings()
        let forget = try XCTUnwrap(driver.findView(identifier: "aere.siteForgetButton", in: window) as? NSButton)
        try click(forget, in: window)
        XCTAssertNotNil(driver.findView(identifier: "aere.sitePermissionsCard", in: window), "It asks first")
        ItemDeleteConfirm.last?.confirm()
        let forgot = await waitUntil(timeout: 10) { !browser.isForgettingSite && self.driver.findView(identifier: "aere.sitePermissionsCard", in: window) == nil }
        XCTAssertTrue(forgot)
        let homeAfter = try await cookieNames(host: "127.0.0.1", profile: home, in: browser)
        let workAfter = try await cookieNames(host: "127.0.0.1", profile: work, in: browser)
        XCTAssertEqual(homeAfter, [])
        XCTAssertEqual(workAfter, ["aere_m12"], "The other profile's cookie for the same site stays")
        let homeTitles = try await storedTitles(home.id)
        let workTitles = try await storedTitles(work.id)
        XCTAssertEqual(homeTitles, [])
        XCTAssertEqual(workTitles, ["Work Site"], "The other profile's history for the same site stays")

        // Clear All History with everything ticked in Home: Work keeps its history, cookie and storage.
        _ = try await openTabAndWait(pageURL("Home Again"))
        try await clear(.all, history: true, siteData: true, cache: true, in: window, browser: browser)
        let homeEmpty = try await waitForHistoryCount(0, profileID: home.id)
        XCTAssertTrue(homeEmpty)
        let workStill = try await storedTitles(work.id)
        XCTAssertEqual(workStill, ["Work Site"])
        let workCookie = try await cookieNames(host: "127.0.0.1", profile: work, in: browser)
        XCTAssertEqual(workCookie, ["aere_m12"])
        browser.switchToSpace(workSpace.id)
        let workReport = try await report(siteURL(title: "Report"))
        XCTAssertEqual(workReport.storage, "work", "The other profile's localStorage stays")
        XCTAssertTrue(workReport.server.contains("aere_m12=work"), workReport.server)
        browser.switchToSpace(homeSpace.id)
    }

    /// Forget This Site Site Heuristic And IPv6Loopback. Merged cases, run in order (each starts its own session):
    ///  - HistorySmokeE2ETests.testForgetThisSiteRemovesOnlyThatSitesHistoryAndData (caseForgetThisSiteRemovesOnlyThatSitesHistoryAndData)
    ///  - AdversarialHistoryE2ETests.testForgetThisSiteOnTheIPv6LoopbackKeepsTheOtherLoopbackSites (caseForgetThisSiteOnTheIPv6LoopbackKeepsTheOtherLoopbackSites)
    ///  - AdversarialHistoryE2ETests.testSiteOfHostOnTrickyInputs (caseSiteOfHostOnTrickyInputs)
    /// Guards lessons: #117.
    func testForgetThisSiteSiteHeuristicAndIPv6Loopback() async throws {
        try await scenario("HistorySmokeE2ETests.testForgetThisSiteRemovesOnlyThatSitesHistoryAndData") { try await caseForgetThisSiteRemovesOnlyThatSitesHistoryAndData() }
        try await scenario("AdversarialHistoryE2ETests.testForgetThisSiteOnTheIPv6LoopbackKeepsTheOtherLoopbackSites (#117)") { try await caseForgetThisSiteOnTheIPv6LoopbackKeepsTheOtherLoopbackSites() }
        scenario("AdversarialHistoryE2ETests.testSiteOfHostOnTrickyInputs") { caseSiteOfHostOnTrickyInputs() }
    }

    // MARK: Forget This Site

    func caseForgetThisSiteRemovesOnlyThatSitesHistoryAndData() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        registerSitePage()
        let browser = try browser
        let store = try store
        let profileID = try profileID
        _ = try await openTabAndWait(siteURL(title: "Keep Site", set: "keep", secondary: true))
        // A URL that mentions the forgotten host only in its query: not that site, so it stays.
        _ = try await openTabAndWait(fixtureURL("/page-a?title=Mentions&ref=127.0.0.1", secondary: true))
        _ = try await openTabAndWait(siteURL(title: "Gone Site", set: "gone"))
        store.recordVisit(profileID: profileID, url: pageURL("Gone Older"), title: "Gone Older", at: noon(daysAgo: 2))
        let recorded = try await waitForHistoryCount(4)
        XCTAssertTrue(recorded)
        let primaryCookies = try await cookieNames(host: "127.0.0.1", in: browser)
        let secondaryCookies = try await cookieNames(host: "localhost", in: browser)
        XCTAssertEqual(primaryCookies, ["aere_m12"])
        XCTAssertEqual(secondaryCookies, ["aere_m12"])
        let recordsBefore = try await dataRecordNames(in: browser)
        XCTAssertTrue(recordsBefore.contains("127.0.0.1") && recordsBefore.contains("localhost"), "\(recordsBefore)")

        // Site settings of the selected 127.0.0.1 page: Forget This Site… asks, then forgets.
        XCTAssertEqual(browser.selectedTab?.state.url?.host(), "127.0.0.1")
        browser.showSiteSettings()
        let forget = try XCTUnwrap(driver.findView(identifier: "aere.siteForgetButton", in: window) as? ScribbleNSButton)
        XCTAssertFalse(forget.isHidden)
        saveSnapshot(window: window, "m12a-site-settings-forget-light")
        forget.performClick(nil)
        let ask = try XCTUnwrap(ItemDeleteConfirm.last)
        XCTAssertTrue(ask.questionLabel.stringValue.hasPrefix("Forget 127.0.0.1? Its history, cookies"), ask.questionLabel.stringValue)
        XCTAssertTrue(ask.questionLabel.stringValue.contains("like notifications, camera, pop-ups"), ask.questionLabel.stringValue)
        XCTAssertNotNil(driver.findView(identifier: "aere.sitePermissionsCard", in: window))
        let unchanged = await store.historyCount(profileID: profileID)
        XCTAssertEqual(unchanged, 4, "Nothing is forgotten before Forget is pressed")
        ask.confirm()
        XCTAssertNil(driver.findView(identifier: "aere.sitePermissionsCard", in: window), "The card closes")
        let done = await waitUntil(timeout: 10) { !browser.isForgettingSite }
        XCTAssertTrue(done)

        let hosts = try await storedEntries().compactMap { $0.url.host() }
        XCTAssertEqual(hosts, ["localhost", "localhost"], "Only 127.0.0.1's pages were forgotten")
        let mentions = try await storedEntries().map(\.title)
        XCTAssertTrue(mentions.contains("Mentions"), "A query that names the host doesn't make a page that site's")
        let primaryAfter = try await cookieNames(host: "127.0.0.1", in: browser)
        let secondaryAfter = try await cookieNames(host: "localhost", in: browser)
        XCTAssertEqual(primaryAfter, [], "127.0.0.1's cookie is gone")
        XCTAssertEqual(secondaryAfter, ["aere_m12"], "localhost's cookie stays")
        let recordsAfter = try await dataRecordNames(in: browser)
        XCTAssertFalse(recordsAfter.contains("127.0.0.1"), "\(recordsAfter)")
        XCTAssertTrue(recordsAfter.contains("localhost"), "\(recordsAfter)")
        let gone = try await report()
        XCTAssertEqual(gone.storage, "", "127.0.0.1's localStorage is gone")
        XCTAssertFalse(gone.server.contains("aere_m12"), gone.server)
        let keep = try await report(secondary: true)
        XCTAssertEqual(keep.storage, "keep", "localhost's localStorage stays")
        XCTAssertTrue(keep.server.contains("aere_m12=keep"), keep.server)

        // The site a host belongs to.
        XCTAssertEqual(Workspace.site(ofHost: "news.bbc.co.uk"), "bbc.co.uk")
        XCTAssertEqual(Workspace.site(ofHost: "developer.mozilla.org"), "mozilla.org")
        XCTAssertEqual(Workspace.site(ofHost: "127.0.0.1"), "127.0.0.1")
        XCTAssertEqual(Workspace.site(ofHost: "LOCALHOST"), "localhost")
        XCTAssertEqual(Workspace.site(ofHost: "[::1]"), "::1")
        XCTAssertTrue(AereStore.host(of: URL(string: "https://www.example.com/a")!, isWithin: "example.com"))
        XCTAssertFalse(AereStore.host(of: URL(string: "https://notexample.com/")!, isWithin: "example.com"))
        XCTAssertFalse(AereStore.host(of: URL(string: "https://evil.com/?example.com")!, isWithin: "example.com"))
    }

    // MARK: 7. Forget This Site: the IPv6 literal, site(ofHost:)

    func caseForgetThisSiteOnTheIPv6LoopbackKeepsTheOtherLoopbackSites() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        registerQASitePage()
        let browser = try browser
        let profile = try XCTUnwrap(browser.currentProfile)
        _ = try await openTabAndWait(siteURL(title: "Four Site", set: "four"))
        _ = try await openTabAndWait(siteURL(title: "Name Site", set: "name", secondary: true))
        let v6 = try await openTabAndWait(try ipv6SiteURL(title: "Six Site", set: "six"))
        let storage = try await text("#local-storage", in: v6)
        XCTAssertEqual(storage, "six")
        let recorded = try await waitForHistoryCount(3)
        XCTAssertTrue(recorded)
        let records = try await dataRecordNames(profile: profile, in: browser)
        let cookies = await (try XCTUnwrap(browser.engine as? WebKitTabEngine)).dataStore(for: profile.tabProfile)
            .httpCookieStore.allCookies().map { "\($0.domain)=\($0.value)" }
        let host = v6.state.url?.host()
        let typed = await (try XCTUnwrap(browser.engine as? WebKitTabEngine)).dataStore(for: profile.tabProfile)
            .dataRecords(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes()).map { "\($0.displayName): \($0.dataTypes.sorted())" }
        print("M12A-QA ipv6 typed records: \(typed)")
        print("M12A-QA ipv6 host \(String(describing: host)), site \(Workspace.site(ofHost: host ?? "")), records \(records), cookies \(cookies)")

        browser.showSiteSettings()
        let forget = try XCTUnwrap(driver.findView(identifier: "aere.siteForgetButton", in: window) as? NSButton)
        XCTAssertFalse(forget.isHidden, "Forget This Site is offered for an IP-literal host")
        forget.performClick(nil)
        ItemDeleteConfirm.last?.confirm()
        let done = await waitUntil(timeout: 10) { !browser.isForgettingSite }
        XCTAssertTrue(done)

        let left = try await storedTitles()
        XCTAssertEqual(Set(left), ["Four Site", "Name Site"], "Only [::1]'s history went")
        let after = await (try XCTUnwrap(browser.engine as? WebKitTabEngine)).dataStore(for: profile.tabProfile)
            .httpCookieStore.allCookies().map { "\($0.domain)=\($0.value)" }
        print("M12A-QA ipv6 cookies after: \(after), records \(try await dataRecordNames(profile: profile, in: browser))")
        XCTAssertFalse(after.contains { $0.hasSuffix("=six") }, "[::1]'s cookie is gone: \(after)")
        XCTAssertTrue(after.contains { $0.hasSuffix("=four") }, "127.0.0.1's cookie stays: \(after)")
        XCTAssertTrue(after.contains { $0.hasSuffix("=name") }, "localhost's cookie stays: \(after)")
        let six = try await report(try ipv6SiteURL(title: "Report"))
        XCTAssertFalse(six.server.contains("aere_m12"), six.server)
        // WebKit lists no storage record for an IPv6-literal origin (only its cookies), so record-based
        // forgetting can't reach [::1]'s localStorage. Documented (lesson 117); recorded here so a WebKit
        // change shows up.
        print("M12A-QA [::1] localStorage after Forget This Site: \(six.storage.debugDescription)")
        let four = try await report(siteURL(title: "Report"))
        XCTAssertEqual(four.storage, "four")
        let name = try await report(siteURL(title: "Report", secondary: true))
        XCTAssertEqual(name.storage, "name")
        // A time-based clear (Last Hour, cookies and site data) does reach it.
        try await clear(.lastHour, history: false, siteData: true, in: window, browser: browser)
        let cleared = try await report(try ipv6SiteURL(title: "Report"))
        print("M12A-QA [::1] localStorage after Clear Last Hour: \(cleared.storage.debugDescription)")
        XCTAssertEqual(cleared.storage, "", "Clear Browsing Data removes [::1]'s localStorage")
    }

    func caseSiteOfHostOnTrickyInputs() {
        let cases: [(String, String)] = [
            ("example.com.", "example.com"), ("WWW.Example.COM", "example.com"), ("a.b.c.example.com", "example.com"),
            ("news.bbc.co.uk", "bbc.co.uk"), ("bbc.co.uk", "bbc.co.uk"), ("co.uk", "co.uk"), ("a.b.com.au", "b.com.au"),
            ("", ""), (".", ""), ("..", ""), ("localhost.", "localhost"), ("LOCALHOST", "localhost"),
            ("192.168.0.1", "192.168.0.1"), ("[fe80::1]", "fe80::1"), ("::1", "::1"), ("[::FFFF:127.0.0.1]", "::ffff:127.0.0.1"),
            ("a..example.com", "example.com"), ("alice.github.io", "alice.github.io"), ("www.alice.github.io", "alice.github.io"),
        ]
        for (host, site) in cases {
            XCTAssertEqual(Workspace.site(ofHost: host), site, "site(ofHost: \(host.debugDescription))")
        }
        // History matching for those sites: subdomains in, look-alikes and mentions out.
        let within: [(String, String, Bool)] = [
            ("http://EXAMPLE.com./a", "example.com", true), ("http://sub.example.com:8080/", "example.com", true),
            ("http://example.com.evil.net/", "example.com", false), ("http://notexample.com/", "example.com", false),
            ("http://evil.net/example.com", "example.com", false), ("http://user:example.com@evil.net/", "example.com", false),
            ("http://[::1]:80/", "::1", true), ("http://127.0.0.1/", "127.0.0.1", true),
            ("http://27.0.0.1/", "127.0.0.1", false), ("file:///example.com", "example.com", false),
            ("https://bob.github.io/", "alice.github.io", false), ("https://bob.github.io/", "github.io", false),
        ]
        for (url, site, expected) in within {
            XCTAssertEqual(AereStore.host(of: URL(string: url)!, isWithin: site), expected, "\(url) within \(site)")
        }
    }

    /// Incognito Records Nothing And Clearing In One Window Leaves Others Alone. Merged cases, run in order (each starts its own session):
    ///  - HistorySmokeE2ETests.testIncognitoRecordsNothingAndHasNoHistory (caseIncognitoRecordsNothingAndHasNoHistory)
    ///  - AdversarialHistoryE2ETests.testClearingInOneWindowWhileAnotherShowsHistoryAndIncognitoStaysOut (caseClearingInOneWindowWhileAnotherShowsHistoryAndIncognitoStaysOut)
    func testIncognitoRecordsNothingAndClearingInOneWindowLeavesOthersAlone() async throws {
        try await scenario("HistorySmokeE2ETests.testIncognitoRecordsNothingAndHasNoHistory") { try await caseIncognitoRecordsNothingAndHasNoHistory() }
        try await scenario("AdversarialHistoryE2ETests.testClearingInOneWindowWhileAnotherShowsHistoryAndIncognitoStaysOut") { try await caseClearingInOneWindowWhileAnotherShowsHistoryAndIncognitoStaysOut() }
    }

    // MARK: Incognito

    func caseIncognitoRecordsNothingAndHasNoHistory() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        registerSitePage()
        let browser = try browser
        let store = try store
        let incognito = AereAppController.shared.openIncognitoWindow()
        defer { incognito.window?.close() }
        let incognitoWindow = try XCTUnwrap(incognito.window)
        XCTAssertTrue(incognito.isIncognito)
        let tab = incognito.openTab(url: siteURL(title: "Secret Page", set: "secret"))
        let loaded = await waitForLoad(of: tab, title: "Secret Page")
        XCTAssertTrue(loaded)

        // ⌘Y in the incognito window: handled, nothing opens, nothing is shown.
        XCTAssertTrue(driver.sendKeyEquivalent(characters: "y", modifierFlags: .command, keyCode: 16, in: incognitoWindow))
        XCTAssertNil(historyCard(in: incognitoWindow))
        XCTAssertNil(driver.findView(identifier: "aere.historyOverlay", in: incognitoWindow))
        incognito.showClearBrowsingData()
        XCTAssertNil(clearCard(in: incognitoWindow))
        XCTAssertEqual(incognito.refusedHistoryRequests, 2)
        XCTAssertFalse(incognito.availableCommands.contains(.showHistory))
        XCTAssertFalse(incognito.availableCommands.contains(.clearBrowsingData))
        let none = await incognito.workspace.historyEntries(profileID: incognito.currentSpace.profileID)
        XCTAssertTrue(none.isEmpty)
        incognito.showSiteSettings()
        let forget = driver.findView(identifier: "aere.siteForgetButton", in: incognitoWindow)
        XCTAssertEqual(forget?.isHidden, true, "No Forget This Site in incognito")
        incognito.dismissOverlay()

        // A normal visit afterwards is the only thing in history (the store is a serial queue: an incognito
        // write, had there been one, would be in before it).
        _ = try await openTabAndWait(pageURL("Normal Page"))
        let recorded = try await waitForHistoryCount(1)
        XCTAssertTrue(recorded, "Only the normal visit is recorded")
        let all = await store.historyCount()
        XCTAssertEqual(all, 1, "No profile got the incognito visit")
        browser.showHistory()
        let card = try await loadedHistoryCard(in: window)
        XCTAssertEqual(titles(card), ["Normal Page"])
        browser.dismissOverlay()
    }

    // MARK: 8. Two windows and incognito

    func caseClearingInOneWindowWhileAnotherShowsHistoryAndIncognitoStaysOut() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        registerQASitePage()
        let app = AereAppController.shared
        let browser = try browser
        let profile = try XCTUnwrap(browser.currentProfile)
        for title in ["Red Page", "Green Page", "Blue Page"] { _ = try await openTabAndWait(pageURL(title)) }
        _ = try await openTabAndWait(siteURL(title: "Cookie Page", set: "kept"))
        let recorded = try await waitForHistoryCount(4)
        XCTAssertTrue(recorded)

        let second = try XCTUnwrap(app.openBrowserWindow())
        let secondWindow = try XCTUnwrap(second.window)
        defer { secondWindow.close() }
        second.showHistory()
        var secondCard = try await loadedHistoryCard(in: secondWindow)
        XCTAssertEqual(secondCard.entries.count, 4)

        // Window 1 clears all history (history only) while window 2's card is open.
        try await clear(.all, in: window, browser: browser)
        let cleared = try await waitForHistoryCount(0)
        XCTAssertTrue(cleared)
        print("M12A-QA second window's open card after a clear elsewhere: \(titles(secondCard))")
        // Its stale rows are harmless: × on one deletes nothing and nothing crashes; opening one just opens a URL.
        (try XCTUnwrap(driver.findView(identifier: "aere.historyDeleteButton.0", in: secondWindow) as? NSButton)).performClick(nil)
        let stillEmpty = try await waitForHistoryCount(0)
        XCTAssertTrue(stillEmpty)
        // Searching in it reflects the clear.
        try setSearch("page", in: secondWindow)
        secondCard = try await loadedHistoryCard(in: secondWindow, query: "page")
        XCTAssertTrue(secondCard.entries.isEmpty)
        second.dismissOverlay()

        // Incognito: ⌘Y, the Command Bar and the clear card do nothing; its own "clear" can't reach the profile.
        let incognito = app.openIncognitoWindow()
        let incognitoWindow = try XCTUnwrap(incognito.window)
        defer { incognitoWindow.close() }
        let tab = incognito.openTab(url: siteURL(title: "Secret Page", set: "secret"))
        let loaded = await waitForLoad(of: tab, title: "Secret Page")
        XCTAssertTrue(loaded)
        for _ in 0..<3 {
            XCTAssertTrue(driver.sendKeyEquivalent(characters: "y", modifierFlags: .command, keyCode: 16, in: incognitoWindow))
        }
        XCTAssertNil(historyCard(in: incognitoWindow))
        incognito.run(.showHistory)
        incognito.run(.clearBrowsingData)
        XCTAssertNil(historyCard(in: incognitoWindow))
        XCTAssertNil(clearCard(in: incognitoWindow))
        XCTAssertEqual(incognito.refusedHistoryRequests, 5)
        await incognito.workspace.clearBrowsingData(profileID: profile.id, since: nil, history: true, siteData: true, cache: true)
        let removed = await incognito.workspace.deleteHistory(profileID: profile.id, since: nil)
        XCTAssertEqual(removed, 0)
        _ = try await openTabAndWait(pageURL("After Incognito"))
        let one = try await waitForHistoryCount(1)
        XCTAssertTrue(one, "Only the normal visit is recorded")
        let cookie = try await cookieNames(host: "127.0.0.1", profile: profile, in: browser)
        XCTAssertEqual(cookie, ["aere_m12"], "Incognito's clear never reaches the persistent profile's data")
        let all = await (try store).historyCount()
        XCTAssertEqual(all, 1, "Nothing from incognito in any profile")
    }

    /// Deletions And Clears Survive Relaunches And New History Is Searchable. Merged cases, run in order (each starts its own session):
    ///  - HistorySmokeE2ETests.testDeletionsAndClearsSurviveARelaunch (caseDeletionsAndClearsSurviveARelaunch)
    ///  - AdversarialHistoryE2ETests.testAfterAClearNewHistoryIsSearchableAndDeletionsHoldAcrossRelaunches (caseAfterAClearNewHistoryIsSearchableAndDeletionsHoldAcrossRelaunches)
    func testDeletionsAndClearsSurviveRelaunchesAndNewHistoryIsSearchable() async throws {
        try await scenario("HistorySmokeE2ETests.testDeletionsAndClearsSurviveARelaunch") { try await caseDeletionsAndClearsSurviveARelaunch() }
        try await scenario("AdversarialHistoryE2ETests.testAfterAClearNewHistoryIsSearchableAndDeletionsHoldAcrossRelaunches") { try await caseAfterAClearNewHistoryIsSearchableAndDeletionsHoldAcrossRelaunches() }
    }

    // MARK: Persistence

    func caseDeletionsAndClearsSurviveARelaunch() async throws {
        let storage = UUID()
        var window = relaunchSession(storageID: storage, arguments: ["-AppleInterfaceStyle", "Light"])
        var browser = try browser
        for title in ["One Page", "Two Page", "Three Page"] { _ = try await openTabAndWait(pageURL(title)) }
        try store.recordVisit(profileID: try profileID, url: pageURL("Old Page"), title: "Old Page", at: noon(daysAgo: 4))
        var recorded = try await waitForHistoryCount(4)
        XCTAssertTrue(recorded)
        browser.showHistory()
        var card = try await loadedHistoryCard(in: window)
        let index = try XCTUnwrap(card.entries.firstIndex { $0.title == "Two Page" })
        (try XCTUnwrap(driver.findView(identifier: "aere.historyDeleteButton.\(index)", in: window) as? NSButton))
            .performClick(nil)
        recorded = try await waitForHistoryCount(3)
        XCTAssertTrue(recorded)
        browser.dismissOverlay()

        window = relaunchSession(storageID: storage, arguments: ["-AppleInterfaceStyle", "Light"])
        browser = try self.browser
        browser.showHistory()
        card = try await loadedHistoryCard(in: window)
        XCTAssertEqual(Set(titles(card)), ["One Page", "Three Page", "Old Page"], "The deleted page stays deleted")
        XCTAssertEqual(titles(card).last, "Old Page")

        // Clear today's history (history only), relaunch: only the old page is left.
        (try XCTUnwrap(driver.findView(identifier: "aere.historyClearButton", in: window) as? NSButton)).performClick(nil)
        try choose("aere.clearDataRange.today", inPicker: "aere.clearDataRange", in: window)
        try toggle("aere.clearDataSiteData", in: window).performClick(nil)
        try toggle("aere.clearDataCache", in: window).performClick(nil)
        try await confirmClear(in: window, browser: browser)
        browser.dismissOverlay()

        window = relaunchSession(storageID: storage, arguments: ["-AppleInterfaceStyle", "Light"])
        browser = try self.browser
        browser.showHistory()
        card = try await loadedHistoryCard(in: window)
        XCTAssertEqual(titles(card), ["Old Page"], "The clear survives a relaunch")
        let headers = (0..<2).compactMap { driver.findView(identifier: "aere.historyDayHeader.\($0)", in: window) as? NSTextField }
        XCTAssertEqual(headers.count, 1)
        browser.dismissOverlay()
    }

    // MARK: 9. Persistence and the FTS index after clearing

    func caseAfterAClearNewHistoryIsSearchableAndDeletionsHoldAcrossRelaunches() async throws {
        let storage = UUID()
        var window = relaunchSession(storageID: storage, arguments: ["-AppleInterfaceStyle", "Light"])
        var browser = try browser
        for title in ["Phoenix Old", "Griffin Old", "Kraken Old"] { _ = try await openTabAndWait(pageURL(title)) }
        var ok = try await waitForHistoryCount(3)
        XCTAssertTrue(ok)
        try await clear(.all, in: window, browser: browser)

        window = relaunchSession(storageID: storage, arguments: ["-AppleInterfaceStyle", "Light"])
        browser = try self.browser
        let store = try store
        let profileID = try profileID
        ok = try await waitForHistoryCount(0)
        XCTAssertTrue(ok, "The clear held across a relaunch")
        // New visits after the clear: the index has them and only them.
        _ = try await openTabAndWait(pageURL("Phoenix New"))
        _ = try await openTabAndWait(pageURL("Basilisk New"))
        ok = try await waitForHistoryCount(2)
        XCTAssertTrue(ok)
        let phoenix = await store.searchHistory(profileID: profileID, text: "phoenix")
        XCTAssertEqual(phoenix.map(\.title), ["Phoenix New"], "The Command Bar's search finds the new page only")
        let griffin = await store.searchHistory(profileID: profileID, text: "griffin")
        XCTAssertTrue(griffin.isEmpty, "…and not a cleared one")
        browser.showHistory()
        _ = try await loadedHistoryCard(in: window)
        try setSearch("phoenix", in: window)
        var card = try await loadedHistoryCard(in: window, query: "phoenix")
        XCTAssertEqual(titles(card), ["Phoenix New"])
        try setSearch("old", in: window)
        card = try await loadedHistoryCard(in: window, query: "old")
        XCTAssertTrue(card.entries.isEmpty)

        // × on Phoenix, relaunch: gone; a fresh visit starts a fresh row (visit count 1), found by search again.
        try setSearch("phoenix", in: window)
        card = try await loadedHistoryCard(in: window, query: "phoenix")
        (try XCTUnwrap(driver.findView(identifier: "aere.historyDeleteButton.0", in: window) as? NSButton)).performClick(nil)
        ok = try await waitForHistoryCount(1)
        XCTAssertTrue(ok)
        browser.dismissOverlay()
        window = relaunchSession(storageID: storage, arguments: ["-AppleInterfaceStyle", "Light"])
        browser = try self.browser
        let store2 = try self.store
        let titles = try await storedTitles()
        XCTAssertEqual(titles, ["Basilisk New"])
        _ = try await openTabAndWait(pageURL("Phoenix New"))
        ok = try await waitForHistoryCount(2)
        XCTAssertTrue(ok)
        let fresh = await store2.historyEntries(profileID: try self.profileID, text: "phoenix", limit: 5)
        XCTAssertEqual(fresh.map(\.title), ["Phoenix New"])
        XCTAssertEqual(fresh.first?.visitCount, 1, "The deleted row was really deleted, not hidden")
    }

    /// Controls While Clearing And Keyboard Esc Focus And The Forget Button Resets. Merged cases, run in order (each starts its own session):
    ///  - AdversarialHistoryE2ETests.testControlsWhileClearingNeverStartASecondClearOrStrandTheFlag (caseControlsWhileClearingNeverStartASecondClearOrStrandTheFlag)
    ///  - AdversarialHistoryE2ETests.testKeyboardEscFocusAndTheForgetButtonResets (caseKeyboardEscFocusAndTheForgetButtonResets)
    func testControlsWhileClearingAndKeyboardEscFocusAndTheForgetButtonResets() async throws {
        try await scenario("AdversarialHistoryE2ETests.testControlsWhileClearingNeverStartASecondClearOrStrandTheFlag") { try await caseControlsWhileClearingNeverStartASecondClearOrStrandTheFlag() }
        try await scenario("AdversarialHistoryE2ETests.testKeyboardEscFocusAndTheForgetButtonResets") { try await caseKeyboardEscFocusAndTheForgetButtonResets() }
    }

    // MARK: 5. Pressing things while a clear runs

    func caseControlsWhileClearingNeverStartASecondClearOrStrandTheFlag() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        registerQASitePage()
        let browser = try browser
        let store = try store
        let profileID = try profileID
        let profile = try XCTUnwrap(browser.currentProfile)
        _ = try await openTabAndWait(siteURL(title: "Cookie Page", set: "busy"))
        store.recordVisit(profileID: profileID, url: pageURL("Old Page"), title: "Old Page", at: noon(daysAgo: 5))
        let recorded = try await waitForHistoryCount(2)
        XCTAssertTrue(recorded)

        // Clear pressed: while it runs, the toggles, the range and Clear itself are at rest.
        browser.showClearBrowsingData()
        var card = try XCTUnwrap(clearCard(in: window))
        try choose("aere.clearDataRange.lastHour", inPicker: "aere.clearDataRange", in: window)
        try toggle("aere.clearDataSiteData", in: window).performClick(nil)
        try toggle("aere.clearDataCache", in: window).performClick(nil)
        card.clearButton.performClick(nil)
        XCTAssertTrue(browser.isClearingBrowsingData)
        XCTAssertFalse(card.clearButton.isEnabled, "Clear rests while clearing")
        let siteToggle = try toggle("aere.clearDataSiteData", in: window)
        siteToggle.performClick(nil)
        XCTAssertFalse(card.clearButton.isEnabled, "Ticking a box while clearing doesn't wake Clear up")
        XCTAssertFalse(siteToggle.isOn, "The boxes don't change mid-clear")
        card.clearButton.performClick(nil)
        // A click outside is ignored while clearing.
        let overlay = try XCTUnwrap(driver.findView(identifier: "aere.clearDataOverlay", in: window))
        driver.clickInWindow(at: overlay.convert(NSPoint(x: 8, y: 8), to: nil), in: window)
        XCTAssertNotNil(clearCard(in: window), "An outside click doesn't close the card mid-clear")
        var done = await waitUntil(timeout: 10) { !browser.isClearingBrowsingData && self.clearCard(in: window) == nil }
        XCTAssertTrue(done)
        var titles = try await storedTitles()
        XCTAssertEqual(titles, ["Old Page"], "History only, last hour")
        let cookies = try await cookieNames(host: "127.0.0.1", profile: profile, in: browser)
        XCTAssertEqual(cookies, ["aere_m12"], "The cookie box stayed off")

        // Two real clicks on Clear in a row: one clear, the card closes, the flag drops.
        _ = try await openTabAndWait(pageURL("Second Page"))
        let again = try await waitForHistoryCount(2)
        XCTAssertTrue(again)
        browser.showClearBrowsingData()
        card = try XCTUnwrap(clearCard(in: window))
        try toggle("aere.clearDataSiteData", in: window).performClick(nil)
        try toggle("aere.clearDataCache", in: window).performClick(nil)
        try click(card.clearButton, in: window)
        driver.clickInWindow(at: windowCenter(of: card.clearButton), in: window)
        done = await waitUntil(timeout: 10) { !browser.isClearingBrowsingData && self.clearCard(in: window) == nil }
        XCTAssertTrue(done)
        titles = try await storedTitles()
        XCTAssertEqual(titles, ["Old Page"])

        // Esc mid-clear: the card closes, the clear still finishes, the flag drops.
        _ = try await openTabAndWait(pageURL("Third Page"))
        _ = try await waitForHistoryCount(2)
        browser.showClearBrowsingData()
        card = try XCTUnwrap(clearCard(in: window))
        try choose("aere.clearDataRange.all", inPicker: "aere.clearDataRange", in: window)
        try toggle("aere.clearDataSiteData", in: window).performClick(nil)
        try toggle("aere.clearDataCache", in: window).performClick(nil)
        card.clearButton.performClick(nil)
        escape(window)
        XCTAssertNil(clearCard(in: window), "Esc closes the card even mid-clear")
        done = await waitUntil(timeout: 10) { !browser.isClearingBrowsingData }
        XCTAssertTrue(done, "isClearingBrowsingData returns to false")
        let emptied = try await waitForHistoryCount(0)
        XCTAssertTrue(emptied, "The clear still ran to the end")
        XCTAssertNil(driver.findView(identifier: "aere.clearDataOverlay", in: window), "Nothing pops back up")

        // ⌘Y mid-clear (from the History card's Clear History…): History replaces the clear card and stays up
        // after the clear; it never shows a page the clear removed once that clear is done.
        _ = try await openTabAndWait(pageURL("Fourth Page"))
        _ = try await waitForHistoryCount(1)
        browser.showHistory()
        _ = try await loadedHistoryCard(in: window)
        (try XCTUnwrap(driver.findView(identifier: "aere.historyClearButton", in: window) as? NSButton)).performClick(nil)
        card = try XCTUnwrap(clearCard(in: window))
        try toggle("aere.clearDataSiteData", in: window).performClick(nil)
        try toggle("aere.clearDataCache", in: window).performClick(nil)
        card.clearButton.performClick(nil)
        XCTAssertTrue(driver.sendKeyEquivalent(characters: "y", modifierFlags: .command, keyCode: 16, in: window))
        let history = try await loadedHistoryCard(in: window)
        done = await waitUntil(timeout: 10) { !browser.isClearingBrowsingData }
        XCTAssertTrue(done)
        print("M12A-QA history shown while clearing: \(history.entries.map(\.title))")
        XCTAssertTrue(history.entries.isEmpty, "The History card opened mid-clear answers after the clear's delete")
        XCTAssertEqual(driver.findViews(identifier: "aere.historyCard", in: window).count, 1)
        XCTAssertNil(clearCard(in: window))
        escape(window)
    }

    // MARK: 10. Keyboard

    func caseKeyboardEscFocusAndTheForgetButtonResets() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        registerQASitePage()
        let browser = try browser
        let tab = try await openTabAndWait(siteURL(title: "Focus Page"))
        let web = try webView(of: tab)
        _ = try await waitForHistoryCount(1)

        // Empty history + empty search: Return does nothing.
        let tabsBefore = browser.tabs.count
        browser.showHistory()
        _ = try await loadedHistoryCard(in: window)
        let field = try textField("aere.historySearchField", in: window)
        let focused = await waitUntil { field.currentEditor() != nil }
        XCTAssertTrue(focused, "The search field has focus when the card opens")
        // Tab from the search field never sends focus into the page behind the card.
        driver.pressKey("\t", keyCode: 48, in: window)
        let responder = window.firstResponder as? NSView
        print("M12A-QA first responder after Tab: \(String(describing: window.firstResponder))")
        XCTAssertFalse(responder?.isDescendant(of: web) ?? false, "Tab doesn't move focus into the page under the card")
        // Esc closes the card and gives the page its focus back.
        escape(window)
        XCTAssertNil(historyCard(in: window))
        let pageFocused = await waitUntil { (window.firstResponder as? NSView)?.isDescendant(of: web) == true }
        XCTAssertTrue(pageFocused, "Focus returns to the page: \(String(describing: window.firstResponder))")
        XCTAssertEqual(browser.tabs.count, tabsBefore)

        // The clear card: Esc closes it (also when opened from the History card).
        browser.showClearBrowsingData()
        XCTAssertNotNil(clearCard(in: window))
        escape(window)
        XCTAssertNil(clearCard(in: window))
        browser.showHistory()
        _ = try await loadedHistoryCard(in: window)
        (try XCTUnwrap(driver.findView(identifier: "aere.historyClearButton", in: window) as? NSButton)).performClick(nil)
        XCTAssertNotNil(clearCard(in: window))
        escape(window)
        XCTAssertNil(clearCard(in: window))
        print("M12A-QA Esc on the clear card opened from History leaves: history card \(historyCard(in: window) != nil)")
        browser.dismissOverlay()
        let unchanged = try await waitForHistoryCount(1)
        XCTAssertTrue(unchanged, "Esc clears nothing")

        // Forget This Site…: Esc closes the question and leaves the card; Cancel and closing the card forget nothing.
        browser.showSiteSettings()
        let forget = try XCTUnwrap(driver.findView(identifier: "aere.siteForgetButton", in: window) as? ScribbleNSButton)
        XCTAssertEqual(forget.title, "Forget This Site…")
        let card = try XCTUnwrap(driver.findView(identifier: "aere.sitePermissionsCard", in: window))
        card.layoutSubtreeIfNeeded()
        XCTAssertLessThanOrEqual(forget.frame.maxX, card.bounds.maxX, "The title fits in the card")
        XCTAssertGreaterThanOrEqual(forget.frame.width, forget.intrinsicContentSize.width - 1, "\(forget.title) isn't clipped")
        forget.performClick(nil)
        let escaped = try XCTUnwrap(ItemDeleteConfirm.last)
        escape(window)
        XCTAssertNotNil(driver.findView(identifier: "aere.sitePermissionsCard", in: window), "Esc closed only the question")
        escaped.confirm()
        forget.performClick(nil)
        let beside = try XCTUnwrap(ItemDeleteConfirm.last)
        try click(forget, in: window)
        XCTAssertTrue(ItemDeleteConfirm.last === beside, "A click beside the question only answers no: it presses nothing")
        XCTAssertNotNil(driver.findView(identifier: "aere.sitePermissionsCard", in: window), "and leaves the card")
        beside.confirm()
        forget.performClick(nil)
        let cancelled = try XCTUnwrap(ItemDeleteConfirm.last)
        XCTAssertFalse(cancelled === escaped)
        cancelled.cancel()
        forget.performClick(nil)
        let left = try XCTUnwrap(ItemDeleteConfirm.last)
        browser.dismissOverlay()
        left.confirm()
        XCTAssertNil(driver.findView(identifier: "aere.sitePermissionsCard", in: window))
        let kept = try await waitForHistoryCount(1)
        XCTAssertTrue(kept, "Asking alone forgets nothing")
        XCTAssertFalse(browser.isForgettingSite)
    }

    /// Cards In Light And Dark And In ASmall Window. Merged cases, run in order (each starts its own session):
    ///  - HistorySmokeE2ETests.testCardsInLightAndDark (caseCardsInLightAndDark)
    ///  - AdversarialHistoryE2ETests.testCardsFitASmallWindowAndTheLastRowIsReachableInLightAndDark (caseCardsFitASmallWindowAndTheLastRowIsReachableInLightAndDark)
    func testCardsInLightAndDarkAndInASmallWindow() async throws {
        try await scenario("HistorySmokeE2ETests.testCardsInLightAndDark") { try await caseCardsInLightAndDark() }
        try await scenario("AdversarialHistoryE2ETests.testCardsFitASmallWindowAndTheLastRowIsReachableInLightAndDark") { try await caseCardsFitASmallWindowAndTheLastRowIsReachableInLightAndDark() }
    }

    // MARK: Light and Dark

    func caseCardsInLightAndDark() async throws {
        for style in ["Light", "Dark"] {
            let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", style])
            let browser = try browser
            let store = try store
            let profileID = try profileID
            _ = try await openTabAndWait(pageURL("Field Guide to Wombats"))
            store.recordVisit(profileID: profileID, url: fixtureURL("/page-b?a=1"), title: "Quokka Notes", at: noon(daysAgo: 0))
            store.recordVisit(profileID: profileID, url: fixtureURL("/page-c?b=2", secondary: true),
                              title: "A very long page title that has to truncate before the buttons at the end of the row",
                              at: noon(daysAgo: 1))
            store.recordVisit(profileID: profileID, url: fixtureURL("/page-b?c=3"), title: "", at: noon(daysAgo: 6))
            let recorded = try await waitForHistoryCount(4)
            XCTAssertTrue(recorded)

            browser.showHistory()
            let card = try await loadedHistoryCard(in: window)
            XCTAssertEqual(card.entries.count, 4)
            XCTAssertEqual(card.rows.last?.titleLabel.stringValue, "127.0.0.1", "An untitled page shows its host")
            let dark = AereTheme.Swatch.isDark(card.effectiveAppearance)
            XCTAssertEqual(dark, style == "Dark")
            try assertFace(of: card, dark: dark)
            // Nothing overlaps: rows inside the list's width, buttons right of the text.
            card.layoutSubtreeIfNeeded()
            for row in card.rows {
                XCTAssertLessThanOrEqual(row.titleLabel.frame.maxX, row.openButton.frame.minX)
                XCTAssertLessThanOrEqual(row.openButton.frame.maxX, row.deleteButton.frame.minX + 0.5)
                XCTAssertLessThanOrEqual(row.deleteButton.frame.maxX, row.bounds.maxX)
            }
            let search = try XCTUnwrap(driver.findView(identifier: "aere.historySearchField", in: window))
            let clearButton = try XCTUnwrap(driver.findView(identifier: "aere.historyClearButton", in: window))
            XCTAssertLessThan(search.convert(search.bounds, to: card).maxX, clearButton.frame.minX)
            saveSnapshot(of: card, "m12a-history-card-\(style.lowercased())")
            saveSnapshot(window: window, "m12a-history-window-\(style.lowercased())")

            browser.showClearBrowsingData()
            let clear = try XCTUnwrap(clearCard(in: window))
            try assertFace(of: clear, dark: dark)
            clear.layoutSubtreeIfNeeded()
            XCTAssertLessThanOrEqual(clear.cancelButton.frame.maxX, clear.clearButton.frame.minX)
            XCTAssertLessThanOrEqual(clear.clearButton.frame.maxX, clear.faceRect.maxX)
            saveSnapshot(of: clear, "m12a-clear-data-card-\(style.lowercased())")
            browser.dismissOverlay()
        }
    }

    // MARK: 11. Layout: many rows, a small window, Light and Dark

    func caseCardsFitASmallWindowAndTheLastRowIsReachableInLightAndDark() async throws {
        for style in ["Light", "Dark"] {
            let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", style])
            let browser = try browser
            let store = try store
            let profileID = try profileID
            let many = (0..<240).map { i in
                ImportedHistoryEntry(url: fixtureURL("/page-b?n=\(i)"),
                                     title: i == 40 ? "Platypus Last Row" : "Row \(i) " + String(repeating: "wide ", count: i % 20),
                                     visitCount: 1, lastVisit: noon(daysAgo: i / 60).addingTimeInterval(-Double(i)))
            }
            let written = await store.importHistory(profileID: profileID, entries: many)
            XCTAssertEqual(written, 240)
            // The smallest window the browser allows.
            window.setContentSize(NSSize(width: 560, height: 420))
            window.layoutIfNeeded()
            let root = try XCTUnwrap(window.contentView)

            browser.showHistory()
            let card = try await loadedHistoryCard(in: window)
            XCTAssertEqual(card.rows.count, HistoryCard.maxRows)
            card.layoutSubtreeIfNeeded()
            let cardInRoot = card.convert(card.bounds, to: root)
            XCTAssertTrue(root.bounds.insetBy(dx: -0.5, dy: -0.5).contains(cardInRoot), "History card \(cardInRoot) fits \(root.bounds) (\(style))")
            XCTAssertEqual(layoutProblems(in: card), [], "History card (\(style))")
            let list = try XCTUnwrap(driver.findView(identifier: "aere.historyList", in: window) as? NSScrollView)
            XCTAssertGreaterThan(list.frame.height, HistoryCard.rowHeight * 2, "The list keeps room for rows in a small window")
            XCTAssertLessThanOrEqual(list.frame.maxY, card.faceRect.maxY, "The list ends inside the card's face")
            saveSnapshot(window: window, "m12a-qa-history-small-\(style.lowercased())")

            // Scroll to the end with real wheel events and click the last row for real.
            let last = try XCTUnwrap(card.rows.last)
            func lastRowShown() -> Bool { list.documentVisibleRect.intersection(last.frame).height >= last.frame.height - 1 }
            for _ in 0..<80 where !lastRowShown() {
                let wheel = try XCTUnwrap(CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: -600,
                                                  wheel2: 0, wheel3: 0))
                list.scrollWheel(with: try XCTUnwrap(NSEvent(cgEvent: wheel)))
                try await Task.sleep(for: .milliseconds(15))
            }
            XCTAssertTrue(lastRowShown(), "The last row scrolls into view")
            saveSnapshot(window: window, "m12a-qa-history-small-scrolled-\(style.lowercased())")
            let lastURL = last.hit.url
            let tabsBefore = browser.tabs.count
            try click(last, in: window)
            let opened = await waitUntil { browser.tabs.count == tabsBefore + 1 && browser.selectedTab?.state.url == lastURL }
            XCTAssertTrue(opened, "A real click on the last row opens it (\(style))")

            browser.showClearBrowsingData()
            let clear = try XCTUnwrap(clearCard(in: window))
            clear.layoutSubtreeIfNeeded()
            let clearInRoot = clear.convert(clear.bounds, to: root)
            XCTAssertTrue(root.bounds.insetBy(dx: -0.5, dy: -0.5).contains(clearInRoot), "Clear card fits (\(style))")
            XCTAssertEqual(layoutProblems(in: clear), [], "Clear card (\(style))")
            XCTAssertLessThanOrEqual(clear.clearButton.frame.maxY, clear.faceRect.maxY, "Clear sits on the card's face")
            saveSnapshot(window: window, "m12a-qa-clear-small-\(style.lowercased())")
            // Long range title chosen: still fits.
            try choose("aere.clearDataRange.todayAndYesterday", inPicker: "aere.clearDataRange", in: window)
            clear.layoutSubtreeIfNeeded()
            XCTAssertEqual(layoutProblems(in: clear), [], "Clear card with Today and Yesterday (\(style))")
            browser.dismissOverlay()

            // Site settings with the Forget button.
            browser.showSiteSettings()
            let site = try XCTUnwrap(driver.findView(identifier: "aere.sitePermissionsCard", in: window))
            site.layoutSubtreeIfNeeded()
            XCTAssertTrue(root.bounds.contains(site.convert(site.bounds, to: root)), "Site card fits (\(style))")
            XCTAssertEqual(layoutProblems(in: site), [], "Site settings (\(style))")
            saveSnapshot(window: window, "m12a-qa-forget-\(style.lowercased())")
            browser.dismissOverlay()
        }
    }
}
