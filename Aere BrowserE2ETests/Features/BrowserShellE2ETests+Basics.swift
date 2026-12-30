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
              <p><span id="words">red
                 pandas</span></p>
              <img id="picture" src="/dl/photo.png" width="80" height="80" alt="">
              <input id="upload" type="file" style="width: 300px">
              <iframe id="frame" src="/basics/frame" width="300" height="80" style="border: 0; display: block"></iframe>
            </body></html>
            """)
        }
        fixtureServer.registerRoute("/basics/frame") { _ in
            .html("""
            <!doctype html><html><head><meta charset="utf-8"><title>Frame</title></head><body style="margin: 0">
              <a href="/basics/page?n=9" style="display: block; width: 300px; height: 80px; background: #eee">link in a frame</a>
            </body></html>
            """)
        }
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
        let drag = HeldFiles(board: board, window: window, at: try XCTUnwrap(words))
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
        drag.draggingLocation = try XCTUnwrap(upload)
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
private final class HeldFiles: NSObject, @preconcurrency NSDraggingInfo {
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
