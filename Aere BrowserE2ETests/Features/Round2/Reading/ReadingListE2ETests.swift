@testable import Aere_Browser
import AppKit
import Foundation
import WebKit
import XCTest

/// (2026-12-10 round 2) Reading List. User story: I right-click three articles and choose "Add to Reading List"; the
/// Library's Reading List shows them newest first, unread, with their host, an excerpt and "Saved copy", and typing a
/// word filters them. Later the site is down: I click an item, the tab can't reach the page, and the saved copy opens
/// over it ("Saved copy · <date>", Try Again) without running the page's scripts; a link in it opens as a normal tab.
/// I mark items read / unread, delete one with two presses (its file goes too), and after a relaunch everything is as I
/// left it. A private window doesn't keep a list; another profile has its own (empty) list; deleting that profile
/// removes its saved copies; a page too big to copy says "No saved copy"; with "Remove items after reading" on, an item
/// I open and then leave disappears.
///
/// The articles live on their own fixture server (`itemServer`), so stopping it makes the live page fail with
/// "can't connect" exactly as a site that is down does; the main fixture server keeps counting the pages' beacon
/// requests, which only a running script sends.
@MainActor
final class ReadingListE2ETests: AereE2ETestCase {
    var itemServer: LocalHTTPFixtureServer?

    override func setUpWithError() throws {
        try super.setUpWithError()
        ReadingListFeature.install()
        ReadingList.resetForTests()
    }

    override func tearDownWithError() throws {
        ReadingList.resetForTests()
        itemServer?.stop()
        itemServer = nil
        AereMotion.durationOverride = nil
        AereMotion.finishAll()
        try super.tearDownWithError()
    }

    // MARK: Fixtures

    static let filler = "Reading later is the whole point of this list, so the excerpt has to show enough of "
        + "the article to remember why it was saved in the first place. "

    /// An article page: its scripts (if they ever run) send a beacon to the main fixture server.
    func article(_ title: String, words: String, beacon: String, extra: String = "") -> String {
        """
        <!doctype html><html><head><meta charset="utf-8"><title>\(title)</title></head><body>
        <article><h1>\(title)</h1>
        <p id="lead">\(words) \(Self.filler)\(Self.filler)</p>
        <p><a id="next" href="/rl/other">Another page on this site</a></p>
        <form><input id="secret" value="TYPED-SECRET"></form>
        \(extra)
        </article>
        <script>fetch('\(fixtureServer.primaryBaseURL.absoluteString)/rl-beacon?p=\(beacon)');</script>
        </body></html>
        """
    }

    /// Starts the articles' own server with three articles and an "other" page.
    @discardableResult
    func startItemServer() throws -> LocalHTTPFixtureServer {
        let server = LocalHTTPFixtureServer()
        try server.start()
        itemServer = server
        fixtureServer.registerRoute("/rl-beacon") { _ in .html("ok") }
        let pages: [(String, String, String, String)] = [
            ("/rl/one", "Quokka Field Notes", "quokka marsupial island", "one"),
            ("/rl/two", "Volcanic Glass Primer", "obsidian volcanic glass", "two"),
            ("/rl/three", "Sourdough Starter Diary", "sourdough wild yeast", "three"),
        ]
        for (path, title, words, beacon) in pages {
            let html = article(title, words: words, beacon: beacon)
            server.registerRoute(path) { _ in .html(html) }
        }
        server.registerRoute("/rl/other") { _ in
            .html("<!doctype html><html><head><meta charset=\"utf-8\"><title>Other Page</title></head><body><p>Other</p></body></html>")
        }
        return server
    }

    func itemURL(_ path: String) throws -> URL {
        let server = try XCTUnwrap(itemServer)
        return URL(string: server.primaryBaseURL.absoluteString + path)!
    }

    /// Adds the page `tab` shows through its real right-click menu and waits for the add to finish.
    @discardableResult
    func addByPageMenu(_ tab: BrowserTabHandle, in browser: BrowserWindowController) async throws -> ReadingListRecord {
        let before = ReadingList.addCount
        let menu = try pageMenu(for: tab, in: browser)
        XCTAssertNotNil(menu.item(withIdentifier: "aere.menu.addToReadingList"), "The page menu offers Add to Reading List")
        try choosePageMenuItem("aere.menu.addToReadingList", for: tab, in: browser)
        let done = await waitUntil(timeout: 15) { ReadingList.addCount > before && ReadingList.addsInFlight.isEmpty }
        XCTAssertTrue(done, "The add finished")
        return try XCTUnwrap(ReadingList.lastAdded)
    }

    func storedItems(_ profileID: UUID) async -> [ReadingListRecord] {
        await ReadingList.items(profileID: profileID)
    }

    func openLibraryReadingList(_ browser: BrowserWindowController, in window: NSWindow) async throws -> LibraryCard {
        if browser.libraryCard != nil { browser.showLibrary() }
        let loads = browser.library.loadCount
        browser.showLibrary()
        let card = try XCTUnwrap(browser.libraryCard)
        _ = await waitUntil(timeout: 5) { browser.library.loadCount > loads }
        XCTAssertTrue(driver.pressElement(identifier: "aere.library.section.readingList", in: window))
        window.layoutIfNeeded()
        XCTAssertEqual(card.section, .readingList)
        return card
    }

    func rowView(_ id: UUID, in window: NSWindow) -> NSView? {
        driver.findView(identifier: "aere.libraryRow.readingList.\(id.uuidString)", in: window)
    }

    /// A real click in the middle of a view.
    func click(_ view: NSView, in window: NSWindow, at local: NSPoint? = nil) {
        let point = view.convert(local ?? NSPoint(x: view.bounds.midX, y: view.bounds.midY), to: nil)
        driver.clickInWindow(at: point, in: window)
    }

    func clickButton(_ identifier: String, in window: NSWindow) throws {
        let button = try XCTUnwrap(driver.findView(identifier: identifier, in: window), identifier)
        click(button, in: window)
        window.layoutIfNeeded()
    }

    private func waitForReload(_ browser: BrowserWindowController, after loads: Int) async {
        _ = await waitUntil(timeout: 5) { browser.library.loadCount > loads }
        browser.window?.layoutIfNeeded()
    }

    func archiveFile(_ record: ReadingListRecord) -> URL {
        ReadingList.archives.fileURL(profileID: record.profileID, id: record.id)
    }

    // MARK: Scenarios

    /// Add three pages by the real page menu → the Library lists them newest first, unread, with excerpt and "Saved
    /// copy"; real typing filters them; the site goes down → clicking an item shows the saved copy with its text and
    /// the notice, its scripts didn't run, a link in it opens as a normal tab, Try Again reloads the live page.
    func testAddThreeByPageMenuListSearchAndReadTheSavedCopyOffline() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        try startItemServer()
        let profileID = browser.currentSpace.profileID

        var added: [ReadingListRecord] = []
        for path in ["/rl/one", "/rl/two", "/rl/three"] {
            let tab = try await openTabAndWait(try itemURL(path))
            added.append(try await addByPageMenu(tab, in: browser))
            try await Task.sleep(for: .milliseconds(20))  // distinct added_at
        }
        XCTAssertEqual(browser.rootView.pageNotice.message, "Added to Reading List")
        let liveBeacons = fixtureServer.requestCount(matchingPath: "/rl-beacon")
        XCTAssertEqual(liveBeacons, 3, "Each live page ran its script once")

        let stored = await storedItems(profileID)
        XCTAssertEqual(stored.map(\.title), ["Sourdough Starter Diary", "Volcanic Glass Primer", "Quokka Field Notes"],
                       "Newest first")
        for record in stored {
            XCTAssertTrue(record.isUnread)
            XCTAssertNotNil(record.archivePath)
            XCTAssertTrue(FileManager.default.fileExists(atPath: archiveFile(record).path), "Saved copy on disk")
            XCTAssertFalse(record.excerpt.contains("TYPED-SECRET"), "Form values never reach the excerpt")
            XCTAssertLessThanOrEqual(record.excerpt.count, ReadingListText.excerptLength + 1)
            XCTAssertTrue(record.excerpt.hasSuffix("…"), record.excerpt)
        }
        XCTAssertTrue(stored[0].excerpt.hasPrefix("sourdough wild yeast"), stored[0].excerpt)
        let attributes = try FileManager.default.attributesOfItem(atPath: archiveFile(stored[0]).path)
        XCTAssertEqual((attributes[.posixPermissions] as? NSNumber)?.intValue, 0o600, "The copy is private to the user")

        // The Library: Reading List right after Downloads, three rows, newest first, unread, saved copy.
        let card = try await openLibraryReadingList(browser, in: window)
        let tabs = card.sections
        XCTAssertEqual(tabs.prefix(2), [.downloads, .readingList])
        XCTAssertEqual((driver.findView(identifier: "aere.library.section.readingList", in: window) as? LibraryTabButton)?.count, 3)
        XCTAssertEqual(card.shown.readingList.map(\.record.title), stored.map(\.title))
        let rows = stored.map { rowView($0.id, in: window) }
        XCTAssertTrue(rows.allSatisfy { $0 != nil }, "Every item has a row")
        let ys = rows.compactMap { $0.map { $0.convert($0.bounds, to: nil).midY } }
        XCTAssertEqual(ys, ys.sorted(by: >), "Rows run newest first, top to bottom")
        XCTAssertEqual(rows[0]?.accessibilityValue() as? String, "unread, saved copy")
        XCTAssertTrue((rows[0] as? LibraryRowView)?.detailLabel.stringValue.contains("127.0.0.1") ?? false)

        // Real typing filters (title, host or excerpt words).
        let field = try textField("aere.librarySearchField", in: window)
        if field.currentEditor() == nil { window.makeFirstResponder(field) }
        driver.typeKeys("obsidian", in: window)
        window.layoutIfNeeded()
        XCTAssertEqual(card.shown.readingList.map(\.record.title), ["Volcanic Glass Primer"], "An excerpt word matches")
        XCTAssertNil(rowView(stored[0].id, in: window))
        for _ in 0..<8 { driver.pressKey("\u{7f}", keyCode: 51, in: window) }
        window.layoutIfNeeded()
        XCTAssertEqual(card.shown.readingList.count, 3)

        // The site goes down. Clicking the first row opens a tab that fails, and the saved copy shows over it.
        itemServer?.stop()
        let target = stored[1]
        let tabsBefore = browser.workspace.todayItems(in: browser.currentSpace).count
        // Close the tab already showing it, so a new tab has to reach the site.
        if let open = browser.workspace.visibleTabItems(in: browser.currentSpace).first(where: { $0.url?.path == "/rl/two" }) {
            browser.dismissOverlay()
            browser.closeTab(id: open.id)
            _ = try await openLibraryReadingList(browser, in: window)
        }
        let row = try XCTUnwrap(rowView(target.id, in: window))
        click(row, in: window, at: NSPoint(x: 90, y: row.bounds.midY))
        let shown = await waitUntil(timeout: 15) { ReadingList.viewer(in: browser)?.didFinishLoading == true }
        XCTAssertTrue(shown, "The saved copy replaced the unreachable page")
        XCTAssertEqual(browser.workspace.todayItems(in: browser.currentSpace).count, tabsBefore, "One tab closed, one opened")
        let opened = try XCTUnwrap(browser.selectedTab)
        XCTAssertEqual(opened.state.navigationFailure.map { ReadingList.isNetworkFailure($0) }, true)
        let viewer = try XCTUnwrap(ReadingList.viewer(in: browser))
        XCTAssertNotNil(driver.findView(identifier: "aere.readingListViewer", in: window))
        let notice = try XCTUnwrap(driver.findView(identifier: "aere.readingListViewerNotice", in: window))
        XCTAssertTrue((notice.accessibilityValue() as? String)?.hasPrefix("Saved copy · ") ?? false)
        XCTAssertNotNil(driver.findView(identifier: "aere.readingListTryAgain", in: window))
        let text = try await evaluateJavaScript("document.body.innerText", in: viewer.webView) as? String
        XCTAssertTrue(text?.contains("obsidian volcanic glass") ?? false, "The copy shows the article: \(text ?? "nil")")
        print("READING-LIST viewer main loads: \(viewer.allowedMainLoads.map(\.absoluteString))")
        XCTAssertFalse(viewer.allowedMainLoads.isEmpty)
        XCTAssertFalse(viewer.webView.configuration.defaultWebpagePreferences.allowsContentJavaScript)
        XCTAssertFalse(viewer.webView.configuration.websiteDataStore.isPersistent, "No site cookies or storage")
        try await Task.sleep(for: .milliseconds(600))
        XCTAssertEqual(fixtureServer.requestCount(matchingPath: "/rl-beacon"), liveBeacons, "The copy's script never ran")

        // The item is read now.
        let afterOpen = await ReadingList.store?.readingListItem(id: target.id)
        XCTAssertNotNil(afterOpen?.readAt, "Opening marks it read")

        // A link in the copy opens as a normal tab, never inside the card.
        let clicked = try await clickElement("#next", in: viewer.webView)
        XCTAssertTrue(clicked)
        let linkOpened = await waitUntil(timeout: 5) { browser.selectedTab?.state.url?.path == "/rl/other" }
        XCTAssertTrue(linkOpened, "The link opened as a tab")
        XCTAssertNil(ReadingList.viewer(in: browser), "The card closed for it")
        XCTAssertEqual(viewer.refusedNavigations.last?.path, "/rl/other")

        // Try Again: back on the failed tab, the server is up again, the live page loads.
        browser.selectTab(id: opened.id)
        ReadingList.showSavedCopy(target, in: browser, tab: opened)
        let again = await waitUntil(timeout: 5) { ReadingList.viewer(in: browser) != nil }
        XCTAssertTrue(again)
        // The site is still down: Try Again reloads, fails again, and the copy comes back.
        try clickButton("aere.readingListTryAgain", in: window)
        XCTAssertNil(ReadingList.viewer(in: browser))
        let back = await waitUntil(timeout: 15) { ReadingList.viewer(in: browser)?.didFinishLoading == true }
        XCTAssertTrue(back, "Still down: the saved copy shows again")
        saveSnapshot(window: window, "reading-list-saved-copy-light")

        // Opened without a failing tab (the tab was closed): Try Again opens the live page in a new tab, which fails
        // again and brings the copy back over that tab.
        browser.dismissOverlay()
        browser.closeTab(id: opened.id)
        ReadingList.showSavedCopy(target, in: browser)
        _ = await waitUntil(timeout: 5) { ReadingList.viewer(in: browser) != nil }
        let shownBefore = ReadingList.viewerShownCount
        try clickButton("aere.readingListTryAgain", in: window)
        let reopened = await waitUntil(timeout: 15) { ReadingList.viewerShownCount > shownBefore }
        XCTAssertTrue(reopened, "Try Again with no tab opens the page and the copy follows its failure")
        XCTAssertEqual(browser.selectedTab?.state.url?.path, "/rl/two")
    }

    /// Mark Read / Mark Unread and a two-press Delete (row and file go) from the Library with real clicks; a relaunch
    /// keeps the list and read states; Dark appearance draws the rows.
    func testMarkReadUnreadDeleteAndRelaunchKeepsTheList() async throws {
        let storage = UUID()
        var window = relaunchSession(storageID: storage, arguments: ["-AppleInterfaceStyle", "Light"])
        var browser = try browser
        try startItemServer()
        var records: [ReadingListRecord] = []
        for path in ["/rl/one", "/rl/two"] {
            let tab = try await openTabAndWait(try itemURL(path))
            records.append(try await addByPageMenu(tab, in: browser))
        }
        let (one, two) = (records[0], records[1])

        let card = try await openLibraryReadingList(browser, in: window)
        // Mark Read with a real click: the dot goes, the button turns into Mark Unread, the store follows.
        var loads = browser.library.loadCount
        try clickButton("aere.libraryReadButton.readingList.\(one.id.uuidString)", in: window)
        XCTAssertEqual(rowView(one.id, in: window)?.accessibilityValue() as? String, "read, saved copy")
        await waitForReload(browser, after: loads)
        XCTAssertEqual(rowView(one.id, in: window)?.accessibilityValue() as? String, "read, saved copy")
        XCTAssertEqual((driver.findView(identifier: "aere.libraryReadButton.readingList.\(one.id.uuidString)", in: window) as? ScribbleIconButton)?.accessibilityLabel(),
                       "Mark Unread")
        var stored = await ReadingList.store?.readingListItem(id: one.id)
        XCTAssertNotNil(stored?.readAt)
        // …and back.
        loads = browser.library.loadCount
        try clickButton("aere.libraryReadButton.readingList.\(one.id.uuidString)", in: window)
        await waitForReload(browser, after: loads)
        stored = await ReadingList.store?.readingListItem(id: one.id)
        XCTAssertNil(stored?.readAt)
        XCTAssertEqual(rowView(one.id, in: window)?.accessibilityValue() as? String, "unread, saved copy")
        // Read again for the relaunch check.
        loads = browser.library.loadCount
        try clickButton("aere.libraryReadButton.readingList.\(one.id.uuidString)", in: window)
        await waitForReload(browser, after: loads)

        // Delete takes two presses; the first only arms it.
        let deleteID = "aere.libraryDeleteButton.readingList.\(two.id.uuidString)"
        try clickButton(deleteID, in: window)
        XCTAssertEqual(rowView(two.id, in: window)?.accessibilityValue() as? String, "armed")
        XCTAssertTrue(FileManager.default.fileExists(atPath: archiveFile(two).path))
        try clickButton(deleteID, in: window)
        XCTAssertNil(rowView(two.id, in: window), "Second press deletes")
        XCTAssertEqual(card.noticeText, "Deleted “Volcanic Glass Primer” from the Reading List")
        ReadingList.archives.drain()
        XCTAssertFalse(FileManager.default.fileExists(atPath: archiveFile(two).path), "Its saved copy is gone")
        let gone = await ReadingList.store?.readingListItem(id: two.id)
        XCTAssertNil(gone)

        // Relaunch (Dark): the list and its read state are kept.
        window = relaunchSession(storageID: storage, arguments: ["-AppleInterfaceStyle", "Dark"])
        browser = try self.browser
        let relaunched = try await openLibraryReadingList(browser, in: window)
        XCTAssertEqual(relaunched.shown.readingList.map(\.id), [one.id])
        XCTAssertEqual(rowView(one.id, in: window)?.accessibilityValue() as? String, "read, saved copy")
        XCTAssertTrue(FileManager.default.fileExists(atPath: archiveFile(one).path))
        if let face = driver.findView(identifier: "aere.libraryCard", in: window) {
            XCTAssertTrue(AereTheme.Swatch.isDark(face.effectiveAppearance), "Dark appearance")
        }
        saveSnapshot(window: window, "reading-list-library-dark")
    }

    /// A private window doesn't offer it and refuses it quietly (nothing stored); another profile has its own empty
    /// list and its own items; deleting that profile removes its saved copies; an Easel selected refuses; a Peek's page
    /// is what gets added.
    func testPrivateWindowsProfilesEaselAndPeek() async throws {
        let window = relaunchSession(storageID: nil)
        let browser = try browser
        let workspace = try workspace
        try startItemServer()
        let personal = browser.currentSpace.profileID
        let first = try await addByPageMenu(try await openTabAndWait(try itemURL("/rl/one")), in: browser)

        // Incognito: no menu item; asking anyway is refused with a quiet notice; nothing is written.
        let incognito = AereAppController.shared.openIncognitoWindow()
        let privateTab = incognito.openTab(url: try itemURL("/rl/two"))
        let loaded = await waitUntil(timeout: 10) { !privateTab.state.isLoading && !privateTab.state.title.isEmpty }
        XCTAssertTrue(loaded)
        let privateMenu = try pageMenu(for: privateTab, in: incognito)
        XCTAssertNil(privateMenu.item(withIdentifier: "aere.menu.addToReadingList"), "Not offered in a private window")
        let refused = ReadingList.refusedCount
        ReadingList.perform(in: incognito)
        XCTAssertEqual(ReadingList.refusedCount, refused + 1)
        XCTAssertEqual(incognito.rootView.pageNotice.message, "Private windows don't keep a Reading List.")
        let direct = await ReadingList.add(tab: try XCTUnwrap(privateTab as? WebKitTab), in: incognito)
        XCTAssertNil(direct)
        incognito.showLibrary()
        XCTAssertNil(driver.findView(identifier: "aere.library.section.readingList", in: try XCTUnwrap(incognito.window)))
        incognito.window?.close()
        let personalItems = await storedItems(personal)
        XCTAssertEqual(personalItems.map(\.id), [first.id], "Nothing from the private window")

        // A second profile: its Library list is empty, its own add stays its own.
        let (work, workSpace) = try makeWorkSpace(in: browser)
        browser.switchToSpace(workSpace.id)
        XCTAssertEqual(browser.currentSpace.profileID, work.id)
        let workCard = try await openLibraryReadingList(browser, in: window)
        XCTAssertEqual(workCard.shown.readingList.count, 0, "Another profile sees none of Personal's items")
        XCTAssertNotNil(driver.findView(identifier: "aere.libraryEmptyLabel", in: window))
        browser.dismissOverlay()
        let workRecord = try await addByPageMenu(try await openTabAndWait(try itemURL("/rl/three")), in: browser)
        XCTAssertEqual(workRecord.profileID, work.id)
        let workFolder = ReadingList.archives.folder(profileID: work.id)
        XCTAssertTrue(FileManager.default.fileExists(atPath: archiveFile(workRecord).path))
        let personalAgain = await storedItems(personal)
        XCTAssertEqual(personalAgain.map(\.id), [first.id])

        // An Easel selected: nothing to add.
        _ = try XCTUnwrap(browser.newEasel())
        let refusedBefore = ReadingList.refusedCount
        ReadingList.perform(in: browser)
        XCTAssertEqual(ReadingList.refusedCount, refusedBefore + 1)
        XCTAssertEqual(browser.rootView.pageNotice.message, "Add to Reading List works on web pages.")

        // A Peek in front: its page is the one added.
        browser.showPeek(try itemURL("/rl/other"))
        let peekTab = try XCTUnwrap(browser.peek?.tab)
        let peekLoaded = await waitForLoad(of: peekTab, title: "Other Page")
        XCTAssertTrue(peekLoaded)
        let addsBefore = ReadingList.addCount
        ReadingList.perform(in: browser)
        let peekAdded = await waitUntil(timeout: 10) { ReadingList.addCount > addsBefore && ReadingList.addsInFlight.isEmpty }
        XCTAssertTrue(peekAdded)
        XCTAssertEqual(ReadingList.lastAdded?.title, "Other Page")
        XCTAssertEqual(ReadingList.lastAdded?.profileID, work.id)
        browser.dismissOverlay()

        // Deleting the Work profile removes its saved copies (rows go by cascade).
        browser.switchToSpace(try XCTUnwrap(workspace.spaces.first { $0.profileID == personal }).id)
        try workspace.deleteProfile(work.id)
        ReadingList.archives.drain()
        let folderGone = await waitUntil(timeout: 5) {
            ReadingList.archives.drain()
            return !FileManager.default.fileExists(atPath: workFolder.path)
        }
        XCTAssertTrue(folderGone, "The deleted profile's saved copies are removed")
        let workRows = await storedItems(work.id)
        XCTAssertTrue(workRows.isEmpty)
        XCTAssertTrue(FileManager.default.fileExists(atPath: archiveFile(first).path), "Personal's copy is untouched")
    }

    /// Caps: a page over the per-item cap is kept without a copy ("No saved copy"); over the total cap the oldest
    /// copy goes first. Rapid repeated adds of one page make one item; adding it again later moves it to the top as
    /// unread. A hostile title is one short line; credentials leave the address, its fragment stays.
    func testCapsRapidRepeatsAndHostilePages() async throws {
        let window = relaunchSession(storageID: nil)
        let browser = try browser
        let server = try startItemServer()
        let profileID = browser.currentSpace.profileID
        let big = String(repeating: "Big page paragraph with plenty of words to make the archive heavy. ", count: 2_000)
        let bigHTML = article("Huge Page", words: "enormous", beacon: "big", extra: "<p>\(big)</p>")
        server.registerRoute("/rl/huge") { _ in .html(bigHTML) }
        let hostileTitle = "\u{202E}gpj.exe\u{202C} " + String(repeating: "Long title ", count: 300) + "\nsecond line"
        let hostileHTML = article(hostileTitle.replacingOccurrences(of: "<", with: ""), words: "hostile", beacon: "hostile")
        server.registerRoute("/rl/hostile") { _ in .html(hostileHTML) }

        // Per-item cap: the 130 KB page is stored without a copy.
        ReadingList.maxItemBytes = 40_000
        let huge = try await addByPageMenu(try await openTabAndWait(try itemURL("/rl/huge")), in: browser)
        XCTAssertNil(huge.archivePath)
        XCTAssertEqual(browser.rootView.pageNotice.message, "Added to Reading List (too big to save a copy)")
        XCTAssertFalse(FileManager.default.fileExists(atPath: archiveFile(huge).path))
        ReadingList.maxItemBytes = ReadingList.defaultMaxItemBytes

        // A 200 KB article: how long the add takes and the longest main-thread gap while it runs.
        let longText = String(repeating: "A long article sentence about reading later and keeping copies. ", count: 3_200)
        let longHTML = article("Long Article", words: "lengthy", beacon: "long", extra: "<p>\(longText)</p>")
        XCTAssertGreaterThan(longHTML.utf8.count, 200_000)
        server.registerRoute("/rl/long") { _ in .html(longHTML) }
        let longTab = try await openTabAndWait(try itemURL("/rl/long"))
        var maxGap = 0.0
        var probing = true
        let probe = Task { @MainActor in
            var last = Date()
            while probing {
                try? await Task.sleep(for: .milliseconds(2))
                let now = Date()
                maxGap = max(maxGap, now.timeIntervalSince(last))
                last = now
            }
        }
        let started = Date()
        let long = try await addByPageMenu(longTab, in: browser)
        let elapsed = Date().timeIntervalSince(started)
        probing = false
        await probe.value
        let longSize = (try? FileManager.default.attributesOfItem(atPath: archiveFile(long).path)[.size] as? NSNumber)?.intValue ?? 0
        print(String(format: "READING-LIST-METRIC add200KB=%.0fms longestMainGap=%.1fms archive=%d bytes",
                     elapsed * 1000, maxGap * 1000, longSize))
        XCTAssertNotNil(long.archivePath)
        XCTAssertLessThan(maxGap, 0.25, "Adding never holds the main thread for long")

        // Rapid repeats: three quick menu choices, one item.
        let tab = try await openTabAndWait(try itemURL("/rl/one#part-two"))
        let before = ReadingList.addCount
        for _ in 0..<3 { try choosePageMenuItem("aere.menu.addToReadingList", for: tab, in: browser) }
        let settled = await waitUntil(timeout: 15) { ReadingList.addCount > before && ReadingList.addsInFlight.isEmpty }
        XCTAssertTrue(settled)
        try await Task.sleep(for: .milliseconds(300))
        var items = await storedItems(profileID)
        XCTAssertEqual(items.filter { $0.title == "Quokka Field Notes" }.count, 1, "One item however fast I ask")
        let quokka = try XCTUnwrap(items.first { $0.title == "Quokka Field Notes" })
        XCTAssertTrue(quokka.url.hasSuffix("/rl/one#part-two"), "The fragment is kept: \(quokka.url)")
        let quokkaSize = try XCTUnwrap((try FileManager.default.attributesOfItem(atPath: archiveFile(quokka).path))[.size] as? NSNumber).intValue

        // Total cap: room for about two copies; adding two more pages drops the oldest copy (Quokka's) first.
        ReadingList.maxTotalBytes = quokkaSize * 2 + quokkaSize / 2
        _ = try await addByPageMenu(try await openTabAndWait(try itemURL("/rl/two")), in: browser)
        let three = try await addByPageMenu(try await openTabAndWait(try itemURL("/rl/three")), in: browser)
        ReadingList.archives.drain()
        XCTAssertFalse(FileManager.default.fileExists(atPath: archiveFile(quokka).path), "The oldest copy went first")
        XCTAssertTrue(FileManager.default.fileExists(atPath: archiveFile(three).path), "The newest copy is kept")
        items = await storedItems(profileID)
        XCTAssertNil(items.first { $0.id == quokka.id }?.archivePath, "Its row says no saved copy")
        let card = try await openLibraryReadingList(browser, in: window)
        XCTAssertEqual(rowView(quokka.id, in: window)?.accessibilityValue() as? String, "unread, no saved copy")
        XCTAssertEqual(rowView(huge.id, in: window)?.accessibilityValue() as? String, "unread, no saved copy")
        browser.dismissOverlay()
        _ = card
        ReadingList.maxTotalBytes = ReadingList.defaultMaxTotalBytes

        // Adding Quokka again (read meanwhile): same item, back on top, unread, with a fresh copy.
        ReadingList.setRead(true, id: quokka.id)
        browser.selectTab(id: tab.id)
        let readded = try await addByPageMenu(tab, in: browser)
        XCTAssertEqual(readded.id, quokka.id)
        XCTAssertEqual(browser.rootView.pageNotice.message, "Moved to the top of your Reading List")
        items = await storedItems(profileID)
        XCTAssertEqual(items.first?.id, quokka.id)
        XCTAssertTrue(items.first?.isUnread ?? false)
        XCTAssertNotNil(items.first?.archivePath)

        // A hostile title: bidi controls dropped, one line, ≤ 300 characters.
        let hostile = try await addByPageMenu(try await openTabAndWait(try itemURL("/rl/hostile")), in: browser)
        XCTAssertFalse(hostile.title.unicodeScalars.contains { $0.value == 0x202E })
        XCTAssertFalse(hostile.title.contains("\n"))
        XCTAssertLessThanOrEqual(hostile.title.count, PageText.maxTitleLength)

        // Addresses: credentials never kept, non-web pages never added.
        let withCredentials = URL(string: "https://alice:pw@example.com/a?q=1#frag")!
        XCTAssertEqual(ReadingListText.storableURL(withCredentials)?.absoluteString, "https://example.com/a?q=1#frag")
        XCTAssertNil(ReadingListText.storableURL(URL(string: "file:///etc/passwd")))
        XCTAssertNil(ReadingListText.storableURL(URL(string: "about:blank")))
        XCTAssertNil(ReadingList.archives.fileURL(forRelativePath: "ReadingList/../../etc/passwd.webarchive"),
                     "A stored path can't leave the folder")
    }

    /// "Remove items after reading": an item opened from the Library goes when its tab leaves the page (a real link
    /// click) or closes (a real ⌘W); off (the default), it stays. Opening an item already shown in a tab selects that
    /// tab instead of opening another.
    func testRemoveAfterReadingAndOpeningFocusesAnOpenTab() async throws {
        let window = relaunchSession(storageID: nil)
        let browser = try browser
        try startItemServer()
        let profileID = browser.currentSpace.profileID
        XCTAssertFalse(AereSettings.shared.readingListRemovesAfterReading, "Off by default")

        let oneTab = try await openTabAndWait(try itemURL("/rl/one"))
        let one = try await addByPageMenu(oneTab, in: browser)
        let two = try await addByPageMenu(try await openTabAndWait(try itemURL("/rl/two")), in: browser)
        let three = try await addByPageMenu(try await openTabAndWait(try itemURL("/rl/three")), in: browser)

        // Already open: opening selects that tab, no new tab.
        let count = browser.workspace.todayItems(in: browser.currentSpace).count
        _ = try await openLibraryReadingList(browser, in: window)
        let row = try XCTUnwrap(rowView(one.id, in: window))
        click(row, in: window, at: NSPoint(x: 90, y: row.bounds.midY))
        XCTAssertEqual(browser.selectedItemID, oneTab.id, "The tab showing it is selected")
        XCTAssertEqual(browser.workspace.todayItems(in: browser.currentSpace).count, count)
        // Off: leaving the page keeps the item.
        let leftOne = try await clickElement("#next", in: try webView(of: oneTab))
        XCTAssertTrue(leftOne)
        _ = await waitForLoad(of: oneTab, title: "Other Page")
        try await Task.sleep(for: .milliseconds(200))
        var items = await storedItems(profileID)
        XCTAssertTrue(items.contains { $0.id == one.id }, "Kept while the setting is off")

        // On: leaving the page removes it (row and copy).
        AereSettings.shared.setReadingListRemovesAfterReading(true)
        for tab in browser.workspace.todayItems(in: browser.currentSpace) where tab.url?.path == "/rl/two" { browser.closeTab(id: tab.id) }
        _ = try await openLibraryReadingList(browser, in: window)
        let twoRow = try XCTUnwrap(rowView(two.id, in: window))
        click(twoRow, in: window, at: NSPoint(x: 90, y: twoRow.bounds.midY))
        let twoTab = try XCTUnwrap(browser.selectedTab)
        let twoLoaded = await waitForLoad(of: twoTab, title: "Volcanic Glass Primer")
        XCTAssertTrue(twoLoaded)
        let left = try await clickElement("#next", in: try webView(of: twoTab))
        XCTAssertTrue(left)
        let removed = await waitUntil(timeout: 10) { ReadingList.removedAfterReading.contains(two.id) }
        XCTAssertTrue(removed, "Leaving the page removes the read item")
        ReadingList.archives.drain()
        XCTAssertFalse(FileManager.default.fileExists(atPath: archiveFile(two).path))

        // On: closing the tab (a real ⌘W) removes it too.
        for tab in browser.workspace.todayItems(in: browser.currentSpace) where tab.url?.path == "/rl/three" { browser.closeTab(id: tab.id) }
        _ = try await openLibraryReadingList(browser, in: window)
        let threeRow = try XCTUnwrap(rowView(three.id, in: window))
        click(threeRow, in: window, at: NSPoint(x: 90, y: threeRow.bounds.midY))
        let threeTab = try XCTUnwrap(browser.selectedTab)
        _ = await waitForLoad(of: threeTab, title: "Sourdough Starter Diary")
        XCTAssertTrue(driver.sendKeyEquivalent(characters: "w", modifierFlags: .command, keyCode: 13, in: window))
        let closed = await waitUntil(timeout: 10) { ReadingList.removedAfterReading.contains(three.id) }
        XCTAssertTrue(closed, "Closing the tab removes the read item")
        items = await storedItems(profileID)
        XCTAssertEqual(items.map(\.id), [one.id])
        AereSettings.shared.setReadingListRemovesAfterReading(false)
    }
}
