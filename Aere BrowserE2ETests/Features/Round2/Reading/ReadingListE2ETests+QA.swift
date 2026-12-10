@testable import Aere_Browser
import AppKit
import Foundation
import WebKit
import XCTest

/// (2026-12-10 round 2, QA) An adversarial reader of the Reading List: a hostile saved copy, adds and deletes racing
/// each other, stray and missing files, huge addresses, two windows and a private window open at once.
extension ReadingListE2ETests {
    private func copiesOnDisk(_ profileID: UUID) -> Set<String> {
        ReadingList.archives.drain()
        let folder = ReadingList.archives.folder(profileID: profileID)
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        return Set(names.filter { $0.hasSuffix(".webarchive") })
    }

    private func netQueries() -> [String] {
        fixtureServer.recordedRequests.filter { $0.path == "/rl-net" }.map(\.query)
    }

    /// A saved copy whose page tries everything: a meta refresh to a file and the network, `javascript:` / `file:` /
    /// `data:` links, a form post, an iframe and an image on the network, a `target=_blank` link to a file and to the
    /// web. Nothing may run, nothing may navigate the card, nothing may reach the network or the disk; only the
    /// plain web link opens, and as a tab.
    func testHostileSavedCopyStaysInsideTheCard() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Dark"])
        let browser = try browser
        try startItemServer()
        let main = fixtureServer.primaryBaseURL.absoluteString
        fixtureServer.registerRoute("/rl-net") { _ in .html("net") }
        let other = try itemURL("/rl/other").absoluteString
        let extra = """
        <meta http-equiv="refresh" content="2;url=file:///etc/hosts">
        <a id="js" href="javascript:fetch('\(main)/rl-net?p=js')">js</a>
        <a id="file" href="file:///etc/hosts">file</a>
        <a id="data" href="data:text/html,%3Cp%3Ex%3C/p%3E">data</a>
        <a id="blankfile" target="_blank" href="file:///etc/hosts">blankfile</a>
        <a id="blank" target="_blank" href="\(other)">blank</a>
        <form action="\(main)/rl-net?p=form" method="post"><button id="sub" type="submit">go</button></form>
        <iframe src="\(main)/rl-net?p=iframe" width="50" height="50"></iframe>
        <img src="\(main)/rl-net?p=img" width="10" height="10">
        <link rel="stylesheet" href="\(main)/rl-style.css">
        <img id="pic" src="\(main)/rl-pic.png">
        """
        fixtureServer.registerRoute("/rl-style.css") { _ in
            .init(contentType: "text/css", body: Data("h1 { color: rgb(1, 2, 3); }".utf8))
        }
        let png = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==")!
        fixtureServer.registerRoute("/rl-pic.png") { _ in .init(contentType: "image/png", body: png) }
        let html = article("Hostile Copy", words: "hostile copy words", beacon: "hostile", extra: extra)
        itemServer?.registerRoute("/rl/hostilecopy") { _ in .html(html) }
        let tab = try await openTabAndWait(try itemURL("/rl/hostilecopy"))
        let record = try await addByPageMenu(tab, in: browser)
        XCTAssertNotNil(record.archivePath)
        try await Task.sleep(for: .milliseconds(300))
        let baseline = netQueries()
        let beacons = fixtureServer.requestCount(matchingPath: "/rl-beacon")
        browser.closeTab(id: tab.id)

        ReadingList.showSavedCopy(record, in: browser)
        let shown = await waitUntil(timeout: 10) { ReadingList.viewer(in: browser)?.didFinishLoading == true }
        XCTAssertTrue(shown)
        let viewer = try XCTUnwrap(ReadingList.viewer(in: browser))
        let pagePath = viewer.webView.url?.path
        XCTAssertEqual(viewer.allowedMainLoads.count, 1, "Only the archive's own load")
        saveSnapshot(window: window, "reading-list-hostile-copy-dark")

        // What the archive holds still shows: its stylesheet applies and its picture is there.
        let color = try await evaluateJavaScript("getComputedStyle(document.querySelector('h1')).color", in: viewer.webView) as? String
        XCTAssertEqual(color, "rgb(1, 2, 3)", "The archived stylesheet applies")
        let width = try await evaluateJavaScript("document.getElementById('pic').naturalWidth", in: viewer.webView) as? Int
        XCTAssertEqual(width, 1, "The archived picture shows")

        // The meta refresh (2 s) has fired by now: the card is still the copy, nothing was fetched, no script ran.
        try await Task.sleep(for: .milliseconds(3_000))
        XCTAssertEqual(viewer.webView.url?.path, pagePath, "The refresh did not navigate the card")
        XCTAssertEqual(viewer.allowedMainLoads.count, 1, "The refresh was not taken for the archive's load")
        // A resource the archive lacks (the image here is not a picture, so it was not archived) is still asked for, with
        // no cookies; a refresh, a form, a link or a script never reaches the network.
        XCTAssertEqual(Set(netQueries()).subtracting(["p=img", "p=iframe"]), [], "refresh / form / js: no network: \(netQueries())")
        XCTAssertLessThanOrEqual(netQueries().count, baseline.count + 1)
        XCTAssertEqual(fixtureServer.requestCount(matchingPath: "/rl-beacon"), beacons, "No script ran")

        // Real clicks on every hostile link and the form: the card stays, no tab opens.
        let tabsBefore = browser.workspace.todayItems(in: browser.currentSpace).count
        for selector in ["#js", "#file", "#data", "#blankfile", "#sub"] {
            let clicked = try await clickElement(selector, in: viewer.webView)
            XCTAssertTrue(clicked, selector)
            try await Task.sleep(for: .milliseconds(150))
            XCTAssertNotNil(ReadingList.viewer(in: browser), "\(selector) left the card open")
            XCTAssertEqual(viewer.webView.url?.path, pagePath, "\(selector) did not navigate the card")
        }
        XCTAssertEqual(browser.workspace.todayItems(in: browser.currentSpace).count, tabsBefore, "No tab for a non-web link")
        XCTAssertFalse(netQueries().contains("p=form") || netQueries().contains("p=js"), "The form post went nowhere")
        XCTAssertFalse(viewer.allowedMainLoads.contains { $0.scheme == "file" || $0.scheme == "data" })

        // Esc closes the card (a real key press).
        driver.pressKey("\u{1b}", keyCode: 53, in: window)
        XCTAssertNil(ReadingList.viewer(in: browser), "Esc closes the saved copy")

        // Reopened, a tab switch leaves nothing stuck; then the plain web link (target=_blank) opens as a tab.
        ReadingList.showSavedCopy(record, in: browser)
        let again = await waitUntil(timeout: 10) { ReadingList.viewer(in: browser)?.didFinishLoading == true }
        XCTAssertTrue(again)
        let second = try XCTUnwrap(ReadingList.viewer(in: browser))
        let linked = try await clickElement("#blank", in: second.webView)
        XCTAssertTrue(linked)
        let opened = await waitUntil(timeout: 5) { browser.selectedTab?.state.url?.path == "/rl/other" }
        XCTAssertTrue(opened, "A target=_blank web link opens as a tab")
        XCTAssertNil(ReadingList.viewer(in: browser))
        XCTAssertEqual(second.webView.url?.path, pagePath)
    }

    /// Adds and deletes racing, copies with no row, rows with no copy, giant addresses: the folder and the rows always
    /// agree, a stray old file is swept at first use (a fresh one is not), and a missing copy says so.
    func testRacesStrayFilesMissingCopiesAndHugeAddresses() async throws {
        let window = relaunchSession(storageID: nil)
        let browser = try browser
        try startItemServer()
        let profileID = browser.currentSpace.profileID
        let tab = try await openTabAndWait(try itemURL("/rl/one"))

        // add → delete → add, then add / delete without waiting in between.
        let first = try await addByPageMenu(tab, in: browser)
        ReadingList.delete(first)
        let second = try await addByPageMenu(tab, in: browser)
        XCTAssertNotEqual(second.id, first.id)
        for _ in 0..<3 {
            let before = ReadingList.addCount
            let add = Task { await ReadingList.add(tab: tab as! WebKitTab, in: browser) }
            _ = await waitUntil(timeout: 5) { !ReadingList.addsInFlight.isEmpty || ReadingList.addCount > before }
            if let current = await storedItems(profileID).first { ReadingList.delete(current) }
            _ = await add.value
        }
        _ = await waitUntil(timeout: 10) { ReadingList.addsInFlight.isEmpty }
        let rows = await storedItems(profileID)
        XCTAssertLessThanOrEqual(rows.count, 1, "One page is one item: \(rows.count)")
        let expected = Set(rows.compactMap { $0.archivePath.map { ($0 as NSString).lastPathComponent } })
        XCTAssertEqual(copiesOnDisk(profileID), expected, "Files on disk are exactly the rows' copies")

        // A stray old copy no row names goes at first use in a launch; a fresh one (maybe an add under way) stays.
        let folder = ReadingList.archives.folder(profileID: profileID)
        let old = folder.appendingPathComponent("\(UUID().uuidString).webarchive")
        let fresh = folder.appendingPathComponent("\(UUID().uuidString).webarchive")
        try Data("stray".utf8).write(to: old)
        try Data("stray".utf8).write(to: fresh)
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-3_600)], ofItemAtPath: old.path)
        ReadingList.resetForTests()  // a new launch as far as the sweep is concerned
        let other = try await addByPageMenu(try await openTabAndWait(try itemURL("/rl/two")), in: browser)
        let swept = await waitUntil(timeout: 5) {
            ReadingList.archives.drain()
            return !FileManager.default.fileExists(atPath: old.path)
        }
        XCTAssertTrue(swept, "The old stray copy was removed")
        XCTAssertTrue(FileManager.default.fileExists(atPath: fresh.path), "A copy written moments ago is left alone")
        XCTAssertTrue(FileManager.default.fileExists(atPath: archiveFile(other).path), "Real copies stay")
        try? FileManager.default.removeItem(at: fresh)

        // A row whose file vanished: the Library says "no saved copy", opening the copy says it is gone, the row stays.
        try FileManager.default.removeItem(at: archiveFile(other))
        let card = try await openLibraryReadingList(browser, in: window)
        XCTAssertEqual(rowView(other.id, in: window)?.accessibilityValue() as? String, "unread, no saved copy")
        XCTAssertEqual(card.shown.readingList.first { $0.id == other.id }?.hasCopy, false)
        browser.dismissOverlay()
        ReadingList.showSavedCopy(other, in: browser)
        let gone = await waitUntil(timeout: 5) { browser.rootView.pageNotice.message == "The saved copy is gone." }
        XCTAssertTrue(gone)
        let stillThere = await ReadingList.store?.readingListItem(id: other.id)
        XCTAssertNotNil(stillThere)
        XCTAssertNil(stillThere?.archivePath, "The dead path is forgotten")

        // Addresses: 3,000 characters of query are kept whole; 9,000 are refused with a notice; an IDN host is stored.
        let longQuery = String(repeating: "q", count: 3_000)
        let kept = try await addByPageMenu(try await openTabAndWait(URL(string: "\(try itemURL("/rl/three").absoluteString)?\(longQuery)")!), in: browser)
        XCTAssertTrue(kept.url.hasSuffix(longQuery), "A long query is kept as it is")
        let refusedBefore = ReadingList.refusedCount
        let huge = URL(string: "\(try itemURL("/rl/three").absoluteString)?\(String(repeating: "q", count: 9_000))")!
        let hugeAdd = await ReadingList.add(url: huge, title: "Huge", profileID: profileID, tab: nil, in: browser)
        XCTAssertNil(hugeAdd)
        XCTAssertEqual(ReadingList.refusedCount, refusedBefore + 1)
        let idn = URL(string: "https://bücher.example/straße?x=1#teil")!
        let idnAdd = await ReadingList.add(url: idn, title: "Bücher  \u{202E}x\n", profileID: profileID, tab: nil, in: browser)
        XCTAssertTrue(idnAdd?.host.contains("bcher") ?? false, "An IDN host is stored: \(idnAdd?.host ?? "nil")")
        XCTAssertFalse(idnAdd?.title.unicodeScalars.contains { $0.value == 0x202E || $0.value == 10 } ?? true)
        XCTAssertTrue(idnAdd?.title.hasPrefix("Bücher") ?? false)
        XCTAssertNil(idnAdd?.archivePath, "A page nobody loaded has no copy")
    }

    /// Two windows with the Library open follow each other's adds and deletes; a private window open at the same
    /// time shows no Reading List and gets nothing.
    func testTwoWindowsFollowEachOtherAndAPrivateWindowSeesNothing() async throws {
        let windowA = relaunchSession(storageID: nil)
        let a = try browser
        try startItemServer()
        let b = try XCTUnwrap(AereAppController.shared.openBrowserWindow())
        let windowB = try XCTUnwrap(b.window)
        let privateWindow = AereAppController.shared.openIncognitoWindow()
        let privateTab = privateWindow.openTab(url: try itemURL("/rl/two"))
        _ = await waitForLoad(of: privateTab, title: "Volcanic Glass Primer")
        defer { privateWindow.window?.close(); b.window?.close() }

        func openList(_ controller: BrowserWindowController, _ window: NSWindow) async throws -> LibraryCard {
            let loads = controller.library.loadCount
            controller.showLibrary()
            let card = try XCTUnwrap(controller.libraryCard)
            _ = await waitUntil(timeout: 5) { controller.library.loadCount > loads }
            XCTAssertTrue(driver.pressElement(identifier: "aere.library.section.readingList", in: window))
            return card
        }
        let tab = try await openTabAndWait(try itemURL("/rl/one"))
        let cardB = try await openList(b, windowB)
        privateWindow.showLibrary()
        let privateCard = try XCTUnwrap(privateWindow.libraryCard)
        XCTAssertEqual(privateCard.sections, [.downloads], "A private Library has no Reading List")

        let added = try await addByPageMenu(tab, in: a)
        let followedAdd = await waitUntil(timeout: 5) { cardB.shown.readingList.map(\.id) == [added.id] }
        XCTAssertTrue(followedAdd, "The other window's open Library shows the new item")
        XCTAssertNil(driver.findView(identifier: "aere.libraryRow.readingList.\(added.id.uuidString)", in: privateWindow.window!))

        // Reading it in B: A (Library opened after) sees it read; deleting in B removes it from A's open card.
        let cardA = try await openList(a, windowA)
        XCTAssertEqual(cardA.shown.readingList.map(\.id), [added.id])
        ReadingList.setRead(true, id: added.id)
        let followedRead = await waitUntil(timeout: 5) { cardA.shown.readingList.first?.record.isUnread == false }
        XCTAssertTrue(followedRead, "A read mark reaches every open Library")
        ReadingList.delete(added)
        let followedDelete = await waitUntil(timeout: 5) { cardA.shown.readingList.isEmpty && cardB.shown.readingList.isEmpty }
        XCTAssertTrue(followedDelete, "A delete reaches every open Library")
        let rows = await storedItems(a.currentSpace.profileID)
        XCTAssertTrue(rows.isEmpty)
        XCTAssertEqual(ReadingList.refusedCount, 0)
    }
}
