//
//  BrowserShellE2ETests+Basics.swift
//  Aere BrowserE2ETests
//
//  (Basics, 2026-12-29) What people expect of any browser, on a real page: keys and mouse buttons that go back, ⌘-click on a
//  link in a frame, the right-click menu's search and picture address, a file opened or dropped, the Save button on a PDF and a
//  site's question for the location. The rules without a page are in `BrowserBasicsUnitTests`.
//

@testable import Aere_Browser
import AppKit
import Foundation
import WebKit
import XCTest

@MainActor
extension BrowserShellE2ETests {
    private func registerBasicsPages() {
        registerDownloadTypeRoutes()
        fixtureServer.registerRoute("/basics/page") { request in
            let n = URLComponents(string: "http://x/?\(request.query)")?.queryItems?.first { $0.name == "n" }?.value ?? "1"
            return .html("""
            <!doctype html><html><head><meta charset="utf-8"><title>Basics \(n)</title></head>
            <body style="font: 16px sans-serif; margin: 16px">
              <input id="field" type="text" style="font-size: 20px; width: 300px">
              <a id="link" href="/basics/page?n=7">a link</a>
              <p><span id="words">red
                 pandas</span></p>
              <img id="picture" src="/dl/photo.png" width="80" height="80" alt="">
              <input id="upload" type="file" style="width: 300px">
              <iframe id="frame" src="/basics/frame" width="300" height="80" style="border: 0; display: block"></iframe>
            </body></html>
            """)
        }
        fixtureServer.registerRoute("/basics/slow") { _ in
            .init(contentType: "text/html", body: Data(("<title>Slow</title>" + String(repeating: "<p>slow</p>", count: 4000)).utf8), trickle: 60, chunks: 60)
        }
        fixtureServer.registerRoute("/basics/paper.pdf") { [pdf = Self.pdf(saying: "red pandas")] _ in
            .init(contentType: "application/pdf", body: pdf)
        }
        fixtureServer.registerRoute("/basics/frame") { _ in
            .html("""
            <!doctype html><html><head><meta charset="utf-8"><title>Frame</title></head><body style="margin: 0">
              <a href="/basics/page?n=9" style="display: block; width: 300px; height: 80px; background: #eee">link in a frame</a>
            </body></html>
            """)
        }
    }

    nonisolated private static func pdf(saying text: String) -> Data {
        let data = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: 400, height: 400)
        guard let consumer = CGDataConsumer(data: data), let page = CGContext(consumer: consumer, mediaBox: &box, nil) else { return Data() }
        page.beginPDFPage(nil)
        page.textPosition = CGPoint(x: 40, y: 300)
        CTLineDraw(CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [.font: NSFont.systemFont(ofSize: 24)])), page)
        page.endPDFPage()
        page.closePDF()
        return data as Data
    }

    private func openBasics(_ n: Int = 1) async throws -> BrowserTabHandle {
        let tab = try await openTabAndWait(fixtureURL("/basics/page?n=\(n)"))
        let loaded = await waitForLoad(of: tab, title: "Basics \(n)")
        XCTAssertTrue(loaded)
        return tab
    }

    // MARK: Back and forward, reload

    func testCommandArrowsAndSideButtonsGoBackUnlessTheCaretIsInAField() async throws {
        let window = relaunchSession(storageID: nil)
        registerBasicsPages()
        let tab = try await openBasics(1)
        let web = try webView(of: tab)
        tab.load(fixtureURL("/basics/page?n=2"))
        let second = await waitForLoad(of: tab, title: "Basics 2")
        XCTAssertTrue(second)
        window.makeFirstResponder(web)

        let arrow: NSEvent.ModifierFlags = [.command, .function, .numericPad]
        driver.pressKey("\u{F702}", keyCode: 123, modifiers: arrow, in: window)
        let back = await waitForLoad(of: tab, title: "Basics 1")
        XCTAssertTrue(back, "⌘← goes back")
        driver.pressKey("\u{F703}", keyCode: 124, modifiers: arrow, in: window)
        let forward = await waitForLoad(of: tab, title: "Basics 2")
        XCTAssertTrue(forward, "⌘→ goes forward")

        // In a field they are the caret's.
        try await focus("#field", in: tab, window: window)
        driver.typeKeys("bc", in: window)
        driver.pressKey("\u{F702}", keyCode: 123, modifiers: arrow, in: window)
        driver.typeKeys("a", in: window)
        let typed = await waitUntilAsync {
            (try? await self.evaluateJavaScript("document.getElementById('field').value", in: web)) as? String == "abc"
        }
        XCTAssertTrue(typed, "⌘← moved the caret to the start of the line")
        XCTAssertEqual(tab.state.title, "Basics 2")

        for (button, title) in [(3, "Basics 1"), (4, "Basics 2")] {
            for type in [CGEventType.otherMouseDown, .otherMouseUp] {
                let event = try XCTUnwrap(CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: .zero,
                                                  mouseButton: CGMouseButton(rawValue: UInt32(button)) ?? .center))
                event.setIntegerValueField(.mouseEventButtonNumber, value: Int64(button))
                window.sendEvent(try XCTUnwrap(NSEvent(cgEvent: event)))
            }
            let moved = await waitForLoad(of: tab, title: title)
            XCTAssertTrue(moved, "Side button \(button)")
        }

        // ⌥⌘R asks the server again.
        let page = "/basics/page", before = fixtureServer.requestCount(matchingPath: page)
        XCTAssertTrue(driver.sendKeyEquivalent(characters: "r", modifierFlags: [.command, .option], keyCode: 15, in: window))
        let asked = await waitUntil { self.fixtureServer.requestCount(matchingPath: page) > before }
        XCTAssertTrue(asked)
        XCTAssertEqual(try browser.devMode.hardReloads, 1)
    }

    func testEscStopsAPageThatIsLoadingAndBackHasItsList() async throws {
        let window = relaunchSession(storageID: nil)
        registerBasicsPages()
        let browser = try browser
        let tab = try await openBasics(1)
        for n in [2, 3] {
            tab.load(fixtureURL("/basics/page?n=\(n)"))
            let loaded = await waitForLoad(of: tab, title: "Basics \(n)")
            XCTAssertTrue(loaded)
        }
        XCTAssertNil(browser.historyMenu(back: false))
        let menu = try rightClickMenu(on: browser.rootView.header.backButton)
        XCTAssertEqual(menu.items.map(\.title), ["Basics 2", "Basics 1"], "The nearest first")
        menu.performActionForItem(at: 1)
        let back = await waitForLoad(of: tab, title: "Basics 1")
        XCTAssertTrue(back)
        XCTAssertEqual(browser.historyMenu(back: true)?.items.count ?? 0, 0)
        XCTAssertEqual(browser.historyMenu(back: false)?.items.map(\.title), ["Basics 2", "Basics 3"])

        tab.load(fixtureURL("/basics/slow"))
        let begun = await waitUntil { tab.state.title == "Slow" && tab.state.isLoading }
        XCTAssertTrue(begun)
        window.makeFirstResponder(try webView(of: tab))
        driver.pressKey("\u{1B}", keyCode: 53, in: window)
        let stopped = await waitUntil(timeout: 10) { !tab.state.isLoading }
        XCTAssertTrue(stopped, "Esc stops it, long before its minute is over")
        XCTAssertEqual(tab.state.title, "Slow", "and what came stays")
    }

    // MARK: The address bar and the sidebar

    func testCommandReturnKeepsThePageAndALinkDroppedOnTheSidebarOpens() async throws {
        let window = relaunchSession(storageID: nil)
        registerBasicsPages()
        let browser = try browser
        let tab = try await openBasics(1)
        for (n, isOption) in [(2, false), (3, true)] {
            browser.selectTab(id: tab.id)
            let count = browser.tabs.count
            browser.showCommandBar(.currentTab)
            try typeInCommandBar(fixtureURL("/basics/page?n=\(n)").absoluteString)
            if isOption {
                try commandBarCommand(#selector(NSResponder.insertNewlineIgnoringFieldEditor(_:)))
            } else {
                let panel = try XCTUnwrap(commandBarPanel())
                XCTAssertTrue(driver.sendKeyEquivalent(characters: "\r", modifierFlags: .command, keyCode: 36, in: panel))
            }
            let opened = await waitUntil { browser.tabs.count == count + 1 && browser.selectedTab?.state.title == "Basics \(n)" }
            XCTAssertTrue(opened, isOption ? "⌥Return" : "⌘Return")
            XCTAssertEqual(tab.state.title, "Basics 1", "The page stays")
        }

        // ⌘F with the address bar open looks on the page.
        browser.showCommandBar(.currentTab)
        XCTAssertTrue(browser.perform(.find))
        XCTAssertNil(commandBarPanel())
        XCTAssertTrue(browser.isFindBarVisible)
        browser.closeFind()

        let count = browser.tabs.count, sidebar = browser.rootView.sidebar
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        board.writeObjects([fixtureURL("/basics/page?n=4") as NSURL])
        let drag = HeldFiles(board: board, window: window, at: sidebar.convert(NSPoint(x: sidebar.bounds.midX, y: sidebar.bounds.midY), to: nil))
        XCTAssertTrue(sidebar.registeredDraggedTypes.contains(.URL))
        XCTAssertEqual(sidebar.draggingEntered(drag), .copy)
        XCTAssertTrue(sidebar.performDragOperation(drag))
        let dropped = await waitUntil { browser.tabs.count == count + 1 && browser.selectedTab?.state.title == "Basics 4" }
        XCTAssertTrue(dropped)
        board.clearContents()
        board.writeObjects([try XCTUnwrap(URL(string: "mailto:a@example.com")) as NSURL])
        XCTAssertEqual(sidebar.draggingEntered(drag), [], "Only web pages")
    }

    // MARK: Links in a frame

    func testCommandAndShiftClickOpenALinkOfAFrame() async throws {
        relaunchSession(storageID: nil)
        registerBasicsPages()
        let browser = try browser
        let tab = try await openBasics()
        let web = try webView(of: tab)
        let count = browser.tabs.count
        let clicked = try await clickElement("#frame", in: web, modifiers: .command)
        XCTAssertTrue(clicked)
        let opened = await waitUntil { browser.tabs.count == count + 1 && browser.tabs.contains { $0.state.title == "Basics 9" } }
        XCTAssertTrue(opened, "⌘-click opens a tab")
        XCTAssertEqual(browser.selectedTab?.id, tab.id, "behind the page")
        let inFrame = try await evaluateJavaScript("document.getElementById('frame').contentWindow.location.pathname", in: web) as? String
        XCTAssertEqual(inFrame, "/basics/frame", "the frame stays")

        let shifted = try await clickElement("#frame", in: web, modifiers: .shift)
        XCTAssertTrue(shifted)
        let peeked = await waitUntil { browser.peek?.tab.state.title == "Basics 9" }
        XCTAssertTrue(peeked, "⇧-click opens it over the page")
        browser.dismissOverlay()

        // A plain click stays in the frame.
        let plain = try await clickElement("#frame", in: web)
        XCTAssertTrue(plain)
        let followed = await waitUntilAsync {
            (try? await self.evaluateJavaScript("document.getElementById('frame').contentWindow.location.search", in: web)) as? String == "?n=9"
        }
        XCTAssertTrue(followed)
        XCTAssertEqual(browser.tabs.count, count + 1)
    }

    // MARK: The right-click menu

    func testRightClickSearchesInAereAndCopiesAPicturesAddress() async throws {
        relaunchSession(storageID: nil, environment: ["AERE_SEARCH_URL_TEMPLATE": fixtureURL("/basics/page").absoluteString + "?n=%s"])
        registerBasicsPages()
        let browser = try browser
        let tab = try await openBasics()
        let web = try webView(of: tab)
        let general = NSPasteboard.general.changeCount
        let count = browser.tabs.count

        let onPicture = try await chooseWebKitMenuItem("aere.menu.copyImageAddress", on: "#picture", in: web)
        XCTAssertTrue(onPicture.contains("Copy Image Address"), "\(onPicture)")
        XCTAssertTrue(onPicture.contains("Open Image in New Tab"), "\(onPicture)")
        XCTAssertFalse(onPicture.contains { $0.contains("New Window") }, "\(onPicture)")
        XCTAssertEqual(URLCopier.copied.last?.path(), "/dl/photo.png")

        _ = try await evaluateJavaScript("getSelection().selectAllChildren(document.getElementById('words')); 0", in: web)
        let onWords = try await chooseWebKitMenuItem("aere.menu.searchSelection", on: "#words", in: web)
        XCTAssertEqual(onWords.filter { $0.hasPrefix("Search with") }, ["Search with \(AereSettings.shared.searchEngine.displayName)"], "\(onWords)")
        XCTAssertFalse(onWords.contains("Copy Image Address"))
        let searched = await waitUntil { browser.tabs.count == count + 1 && browser.selectedTab?.state.title == "Basics red+pandas" }
        XCTAssertTrue(searched, "\(browser.selectedTab?.state.title ?? "no tab")")
        XCTAssertEqual(NSPasteboard.general.changeCount, general, "The person's clipboard isn't used")
    }

    /// WebKit asks for the window as if the page had opened it, and a page that opens windows by itself is held back.
    func testOpenInNewTabFromTheRightClickMenuIsNoPopUp() async throws {
        relaunchSession(storageID: nil)
        registerBasicsPages()
        let browser = try browser
        let tab = try await openBasics()
        let web = try webView(of: tab)
        for (item, selector, path) in [("WKMenuItemIdentifierOpenLinkInNewWindow", "#link", "/basics/page"),
                                       ("WKMenuItemIdentifierOpenImageInNewWindow", "#picture", "/dl/photo.png")] {
            browser.selectTab(id: tab.id)
            (web as? AereWebView)?.forgetUserInput()
            let count = browser.tabs.count
            let titles = try await chooseWebKitMenuItem(item, on: selector, in: web)
            let opened = await waitUntil { browser.tabs.count == count + 1 && browser.selectedTab?.state.url?.path() == path }
            XCTAssertTrue(opened, "\(item): \(titles), \(String(describing: browser.selectedTab?.state.url))")
        }
        XCTAssertEqual((tab as? WebKitTab)?.popupsBlockedWithoutGesture, 0)
        // Once: what the page opens by itself afterwards is a pop-up as before.
        browser.selectTab(id: tab.id)
        (web as? AereWebView)?.forgetUserInput()
        let count = browser.tabs.count
        // (A script the test runs counts as the person's press for a second.)
        _ = try await evaluateJavaScript("setTimeout(() => window.open('/basics/page?n=8'), 1500); 0", in: web)
        let blocked = await waitUntil { (tab as? WebKitTab)?.popupsBlockedWithoutGesture == 1 }
        XCTAssertTrue(blocked)
        XCTAssertEqual(browser.tabs.count, count)
    }

    // MARK: Files

    func testFilesOpenInTabsFromTheMenuKeyAndFromADrop() async throws {
        let window = relaunchSession(storageID: nil)
        registerBasicsPages()
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("aere-basics-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        func file(_ name: String, _ text: String) throws -> URL {
            let url = folder.appendingPathComponent(name)
            try Data(text.utf8).write(to: url)
            return url
        }
        let page = try file("one.html", "<title>From a file</title>one"), notes = try file("notes.txt", "two"), zip = try file("three.zip", "x")
        let browser = try browser
        let tab = try await openBasics()
        let count = browser.tabs.count

        BrowserWindowController.openFileResponder = { [page, notes, zip] }
        defer { BrowserWindowController.openFileResponder = nil }
        XCTAssertTrue(driver.sendKeyEquivalent(characters: "o", modifierFlags: .command, keyCode: 31, in: window))
        XCTAssertEqual(browser.tabs.count, count + 2, "A file no page can show opens nothing")
        let loaded = await waitUntil { browser.tabs.contains { $0.state.title == "From a file" } && browser.selectedTab?.state.url?.lastPathComponent == "notes.txt" }
        XCTAssertTrue(loaded)

        // Dropped where the page has no use for files: tabs of their own, and the page stays.
        browser.selectTab(id: tab.id)
        let web = try XCTUnwrap(try webView(of: tab) as? AereWebView)
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        board.writeObjects([page as NSURL, zip as NSURL])
        let words = try await visibleCenter(of: "#words", in: web), upload = try await visibleCenter(of: "#upload", in: web)
        let drag = HeldFiles(board: board, window: window, at: web.convert(try XCTUnwrap(words), to: nil))
        XCTAssertEqual(web.draggingEntered(drag), .copy)
        // (WebKit asks the page in between, and then says "not here".)
        try await hold(drag, over: "words", in: web)
        XCTAssertEqual(web.draggingUpdated(drag), .copy)
        XCTAssertTrue(web.performDragOperation(drag))
        let dropped = await waitUntil { browser.tabs.count == count + 3 && browser.selectedTab?.state.title == "From a file" }
        XCTAssertTrue(dropped, "The page opens, the zip doesn't")
        XCTAssertEqual(tab.state.title, "Basics 1", "The page stays")

        // On an upload box they are the page's.
        browser.selectTab(id: tab.id)
        board.clearContents()
        board.writeObjects([page as NSURL])  // (WebKit takes no two files in a box for one.)
        drag.draggingLocation = web.convert(try XCTUnwrap(upload), to: nil)
        _ = web.draggingEntered(drag)
        try await hold(drag, over: "upload", in: web)
        XCTAssertEqual(web.draggingUpdated(drag), .copy)
        _ = web.performDragOperation(drag)
        let uploaded = await waitUntilAsync {
            (try? await self.evaluateJavaScript("document.getElementById('upload').files.length", in: web)) as? Int == 1
        }
        XCTAssertTrue(uploaded)
        XCTAssertEqual(browser.tabs.count, count + 3)

        // Files no page can show, and a page an agent drives: as before, nothing.
        board.clearContents()
        board.writeObjects([zip as NSURL])
        XCTAssertEqual((tab as? WebKitTab)?.openableFiles(on: board), [])
    }

    /// Holds the files there until the page has heard of them twice: WebKit's answer is the one it got from the page before.
    private func hold(_ drag: HeldFiles, over id: String, in web: AereWebView) async throws {
        _ = try await evaluateJavaScript("""
        window.heard = 0; document.getElementById('\(id)').addEventListener('dragover', () => { window.heard++ }); 0
        """, in: web)
        let heard = await waitUntilAsync {
            _ = web.draggingUpdated(drag)
            return ((try? await self.evaluateJavaScript("window.heard", in: web)) as? Int ?? 0) >= 2
        }
        XCTAssertTrue(heard)
    }

    // MARK: What WebKit leaves to the app

    /// WebKit's own Save button lies in a layer over the PDF that no test can press: this is what it calls.
    func testSaveOnAnOpenPDFSavesTheFile() async throws {
        relaunchSession(storageID: nil)
        registerBasicsPages()
        let downloads = try browser.engine.downloads
        let tab = try await openBasics()
        let web = try webView(of: tab)
        let selector = NSSelectorFromString("_webView:saveDataToFile:suggestedFilename:mimeType:originatingURL:")
        XCTAssertTrue(try XCTUnwrap(web.uiDelegate).responds(to: selector), "WebKit asks for exactly this name")
        let bytes = Data("%PDF-1.4 the open file".utf8), count = downloads.items.count
        (tab as? WebKitTab)?.aereWebView(web, saveDataToFile: bytes, suggestedFilename: "invoice.pdf", mimeType: "application/pdf",
                                         originatingURL: fixtureURL("/dl/report.pdf"))
        try assertDownloaded(await finishedDownload(after: count, in: downloads, "saved PDF"), named: "invoice.pdf", bytes: bytes, "saved PDF")
    }

    func testAPDFIsSavedAsItselfAndSearched() async throws {
        relaunchSession(storageID: nil)
        registerBasicsPages()
        let browser = try browser
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("aere-basics-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let engine = try XCTUnwrap(browser.engine as? WebKitTabEngine)
        engine.savePanelResponder = { folder.appendingPathComponent($0.suggestedFilename) }
        let tab = try XCTUnwrap(browser.openTab(url: fixtureURL("/basics/paper.pdf")) as? WebKitTab)
        let shown = await waitUntil(timeout: 20) { tab.isShowingPDF && !tab.state.isLoading }
        XCTAssertTrue(shown)
        XCTAssertEqual(tab.state.displayTitle, "paper.pdf", "It has no title of its own")

        let bytes = Self.pdf(saying: "red pandas").count, downloads = browser.engine.downloads
        browser.savePageAs()
        let saved = await waitUntil(timeout: 15) { downloads.items.last?.status == .finished }
        XCTAssertTrue(saved, "\(String(describing: downloads.items.last?.status))")
        XCTAssertEqual(engine.savePanelRequests.map(\.suggestedFilename), ["paper.pdf"], "It asks where, whatever the setting says")
        let file = try Data(contentsOf: folder.appendingPathComponent("paper.pdf"))
        XCTAssertEqual(file.prefix(5), Data("%PDF-".utf8))
        XCTAssertEqual(Double(file.count), Double(bytes), accuracy: 64)

        browser.showFind()
        for (text, answer) in [("pandas", "Found"), ("zebra", "No matches")] {
            browser.findSession.setText(text)
            let said = await waitUntil { browser.findSession.bar.matchLabel.stringValue == answer }
            XCTAssertTrue(said, "\(text): \(browser.findSession.bar.matchLabel.stringValue)")
            XCTAssertEqual(browser.findSession.bar.nextButton.isEnabled, answer == "Found")
        }
        browser.closeFind()

        // A page that isn't one is a web archive as before.
        tab.load(fixtureURL("/basics/page?n=6"))
        let left = await waitForLoad(of: tab, title: "Basics 6")
        XCTAssertTrue(left)
        XCTAssertFalse(tab.isShowingPDF)
    }

    func testAnAddressThatDoesNotOpenCanBeCorrected() async throws {
        relaunchSession(storageID: nil)
        registerBasicsPages()
        let browser = try browser
        let tab = try await openTabAndWait(fixtureURL("/basics/page?n=1"))
        let page = try XCTUnwrap(tab.state.url)
        // (.invalid is kept for names that don't exist.)
        tab.load(try XCTUnwrap(URL(string: "http://exampel.invalid/there")))
        let failed = await waitUntil(timeout: 20) { tab.state.navigationFailure != nil && !tab.state.isLoading }
        XCTAssertTrue(failed)
        XCTAssertEqual(tab.state.shownURL?.host(), "exampel.invalid", "The address bar has the typo, not the page before")
        XCTAssertEqual(tab.state.displayTitle, "exampel.invalid")
        XCTAssertEqual(tab.state.security, .none)
        XCTAssertEqual(browser.urlToCopy?.host(), "exampel.invalid")

        // A dialog of the page before takes the card's place: then that page is on screen, and named.
        let prompt = TabPrompt(kind: .alert, title: "127.0.0.1 says", message: "Hello") { _, _ in }
        (tab as? WebKitTab)?.present(prompt)
        XCTAssertEqual(tab.state.shownURL, page)
        XCTAssertEqual(tab.state.displayTitle, "Basics 1")
        (tab as? WebKitTab)?.cancelPendingPrompt()
        XCTAssertEqual(tab.state.shownURL?.host(), "exampel.invalid")
        XCTAssertEqual(tab.state.pageHost, URLDisplay.host(of: page), "What the page under the card asks is asked in its own name")

        // Back is the way to the page under the card, though it is the tab's first one.
        XCTAssertFalse(tab.state.canGoBack)
        let window = try XCTUnwrap(browser.window)
        let offered = await waitUntil { (self.driver.findView(identifier: "aere.navBackButton", in: window) as? ScribbleIconButton)?.isEnabled == true }
        XCTAssertTrue(offered)
        XCTAssertEqual(browser.historyMenu(back: true)?.items.map(\.title), ["Basics 1"])
        let atCard = await waitUntil { window.firstResponder is NSButton }
        XCTAssertTrue(atCard, "Try Again has the keyboard")
        driver.pressKey("\u{F702}", keyCode: 123, modifiers: [.command, .function, .numericPad], in: window)
        XCTAssertNil(tab.state.navigationFailure)
        let web = try webView(of: tab)
        let atPage = await waitUntil { window.firstResponder === web }
        XCTAssertTrue(atPage, "The page has the keyboard again")
        XCTAssertEqual(tab.state.shownURL, page)
        XCTAssertFalse(tab.state.offersBack)
        let text = try await evaluateJavaScript("document.title", in: webView(of: tab)) as? String
        XCTAssertEqual(text, "Basics 1", "It was there all along")
        XCTAssertEqual(tab.state.displayTitle, "Basics 1")
    }

    /// Back, forward and reload are about the page on top, also when that one didn't open; and a step within the page under a
    /// failed address takes the card away.
    func testKeysAreAboutThePageInFront() async throws {
        relaunchSession(storageID: nil)
        registerBasicsPages()
        let browser = try browser, window = try XCTUnwrap(browser.window)
        let arrow: NSEvent.ModifierFlags = [.command, .function, .numericPad]
        let tab = try await openTabAndWait(fixtureURL("/basics/page?n=1"))
        tab.load(fixtureURL("/basics/page?n=2"))
        let second = await waitForLoad(of: tab, title: "Basics 2")
        XCTAssertTrue(second)

        XCTAssertTrue(browser.showPeek(fixtureURL("/basics/page?n=5")))
        let card = try XCTUnwrap(browser.peek?.tab)
        let shown = await waitForLoad(of: card, title: "Basics 5")
        XCTAssertTrue(shown)
        card.load(fixtureURL("/basics/page?n=6"))
        let next = await waitForLoad(of: card, title: "Basics 6")
        XCTAssertTrue(next)
        card.load(try XCTUnwrap(URL(string: "http://exampel.invalid/there")))
        let failed = await waitUntil(timeout: 20) { card.state.navigationFailure != nil && window.firstResponder is NSButton }
        XCTAssertTrue(failed)
        driver.pressKey("\u{F702}", keyCode: 123, modifiers: arrow, in: window)
        XCTAssertNil(card.state.navigationFailure)
        XCTAssertEqual(card.state.shownURL?.query(), "n=6", "To the page under the card")
        _ = browser.perform(.back)
        let back = await waitForLoad(of: card, title: "Basics 5")
        XCTAssertTrue(back)
        _ = browser.perform(.forward)
        let forward = await waitForLoad(of: card, title: "Basics 6")
        XCTAssertTrue(forward)
        XCTAssertEqual(tab.state.title, "Basics 2", "The page behind stays where it is")
        browser.dismissOverlay()

        // A step within the page.
        let web = try webView(of: tab)
        _ = try await evaluateJavaScript("history.pushState({}, '', '#there'); 0", in: web)
        let stepped = await waitUntil { web.backForwardList.currentItem?.url.fragment() == "there" }
        XCTAssertTrue(stepped)
        tab.load(try XCTUnwrap(URL(string: "http://exampel.invalid/there")))
        let failedAgain = await waitUntil(timeout: 20) { tab.state.navigationFailure != nil && !tab.state.isLoading }
        XCTAssertTrue(failedAgain)
        let item = try XCTUnwrap(web.backForwardList.backItem)
        (tab as? WebKitTab)?.go(to: item)
        let left = await waitUntil { tab.state.navigationFailure == nil && web.url?.fragment() == nil && web.url?.query() == "n=2" }
        XCTAssertTrue(left, "The card doesn't stay over the page")
    }

    func testATabWithoutAPageIsTriedAgainOrGoes() async throws {
        relaunchSession(storageID: nil)
        registerBasicsPages()
        let browser = try browser, workspace = try workspace
        let first = try await openTabAndWait(fixtureURL("/basics/page?n=1"))

        // A tab that was only opened for a file goes when the file is among the downloads, and ⇧⌘T doesn't fetch it again.
        let file = browser.openTab(url: fixtureURL("/download/sample.txt"))
        let gone = await waitUntil(timeout: 15) { workspace.items[file.id] == nil }
        XCTAssertTrue(gone, "No empty tab stays behind")
        let saved = await waitUntil(timeout: 15) { browser.engine.downloads.items.last?.status == .finished }
        XCTAssertTrue(saved, "The file still comes")
        XCTAssertEqual(browser.selectedTabID, first.id)
        let count = workspace.items.count
        _ = browser.perform(.reopenClosedTab)
        await browser.waitForReopens()
        XCTAssertEqual(workspace.items.count, count, "Nothing to bring back")
        XCTAssertEqual(browser.selectedTabID, first.id)
        XCTAssertEqual(fixtureServer.requestCount(matchingPath: "/download/sample.txt"), 1)

        // From a page, the page stays.
        first.load(fixtureURL("/download/sample.txt"))
        let second = await waitUntil(timeout: 15) { browser.engine.downloads.items.filter { $0.status == .finished }.count == 2 }
        XCTAssertTrue(second)
        XCTAssertNotNil(workspace.items[first.id])

        // An address that didn't open is asked for again when its tab comes back, and doesn't stand there white.
        let typo = try XCTUnwrap(browser.openTab(url: try XCTUnwrap(URL(string: "http://exampel.invalid/"))) as? WebKitTab)
        let failed = await waitUntil(timeout: 20) { typo.state.navigationFailure != nil }
        XCTAssertTrue(failed)
        typo.hibernate()
        typo.state.navigationFailure = nil
        typo.wake()
        let again = await waitUntil(timeout: 20) { typo.state.navigationFailure != nil && !typo.state.isLoading }
        XCTAssertTrue(again, "The card is back")
        XCTAssertEqual(typo.state.shownURL?.host(), "exampel.invalid")

        // A file that didn't come the first time isn't lost with its tab: it is asked about, then downloaded.
        let late = try XCTUnwrap(browser.openTab(url: try XCTUnwrap(URL(string: "http://exampel.invalid/late"))) as? WebKitTab)
        let missed = await waitUntil(timeout: 20) { late.state.navigationFailure != nil && !late.state.isLoading }
        XCTAssertTrue(missed)
        late.hibernate()
        late.state.navigationFailure = nil
        late.state.url = fixtureURL("/download/sample.txt")
        late.wake()
        let asked = await waitUntil(timeout: 15) { late.state.pendingPrompt != nil }
        XCTAssertTrue(asked, "Nobody asked for it just now")
        late.state.pendingPrompt?.resolve(accepted: true, answered: true)
        let came = await waitUntil(timeout: 15) { browser.engine.downloads.items.filter { $0.status == .finished }.count == 3 }
        XCTAssertTrue(came)
        let left = await waitUntil(timeout: 15) { workspace.items[late.id] == nil }
        XCTAssertTrue(left)
    }

    func testCommandKeysWorkWithNoPageBehindTheView() async throws {
        relaunchSession(storageID: nil)
        registerBasicsPages()
        let browser = try browser
        let tab = try await openTabAndWait(fixtureURL("/basics/page?n=1"))
        let window = try XCTUnwrap(browser.window)
        func hide() throws -> NSEvent {
            try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0,
                                           windowNumber: window.windowNumber, context: nil, characters: "h",
                                           charactersIgnoringModifiers: "h", isARepeat: false, keyCode: 4))
        }
        // (WebKit's answer for a page: taken, and it hands the key back later.)
        let web = try webView(of: tab)
        XCTAssertTrue(window.makeFirstResponder(web))
        tab.state.isCrashed = true
        XCTAssertFalse(web.performKeyEquivalent(with: try hide()), "A crashed page leaves ⌘H to the menu bar")
        tab.state.isCrashed = false

        // A view that never got a page, as a tab has whose address became a download, after the next start.
        let empty = AereWebView(frame: web.frame, configuration: WKWebViewConfiguration())
        window.contentView?.addSubview(empty)
        defer { empty.removeFromSuperview() }
        XCTAssertTrue(window.makeFirstResponder(empty))
        XCTAssertFalse(empty.performKeyEquivalent(with: try hide()), "WebKit would take it and tell nobody")
        window.makeFirstResponder(web)
    }

    func testASiteMayAskForTheLocation() async throws {
        relaunchSession(storageID: nil)
        let tab = try await openTabAndWait(fixtureURL("/permissions-geo"))
        let web = try webView(of: tab)
        let selector = NSSelectorFromString("_webView:requestGeolocationPermissionForOrigin:initiatedByFrame:decisionHandler:")
        XCTAssertTrue(try XCTUnwrap(web.uiDelegate).responds(to: selector), "macOS 26 asks for exactly this name")
        let clicked = try await clickElement("#request-geo", in: web)
        XCTAssertTrue(clicked)
        let asked = await waitUntil { tab.state.pendingPrompt?.title == "Allow location?" }
        XCTAssertTrue(asked, "The person is asked, on every macOS")
        tab.state.pendingPrompt?.resolve(accepted: false, answered: true)
        let answered = await waitUntilAsync {
            ((try? await self.evaluateJavaScript("document.getElementById('perm-status').textContent", in: web)) as? String).map { $0 != "PERM-IDLE" } == true
        }
        XCTAssertTrue(answered, "and the site gets the answer")
    }
}

/// Files the pointer holds over a window, as Finder's are.
@MainActor
private final class HeldFiles: NSObject, NSDraggingInfo {
    let draggingPasteboard: NSPasteboard
    let draggingDestinationWindow: NSWindow?
    var draggingLocation: NSPoint
    let draggingSourceOperationMask: NSDragOperation = [.copy, .link, .generic]
    var draggedImageLocation: NSPoint { draggingLocation }
    let draggedImage: NSImage? = nil
    let draggingSource: Any? = nil
    let draggingSequenceNumber = 1
    var draggingFormation: NSDraggingFormation = .default
    var animatesToDestination = false
    var numberOfValidItemsForDrop = 1
    let springLoadingHighlight: NSSpringLoadingHighlight = .none

    init(board: NSPasteboard, window: NSWindow, at point: NSPoint) {
        (draggingPasteboard, draggingDestinationWindow, draggingLocation) = (board, window, point)
    }

    func slideDraggedImage(to screenPoint: NSPoint) {}
    func resetSpringLoading() {}
    func enumerateDraggingItems(options: NSDraggingItemEnumerationOptions = [], for view: NSView?, classes: [AnyClass],
                                searchOptions: [NSPasteboard.ReadingOptionKey: Any] = [:],
                                using block: (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void) {}
}
