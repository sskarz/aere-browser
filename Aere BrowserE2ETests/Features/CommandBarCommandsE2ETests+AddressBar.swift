@testable import Aere_Browser
import AppKit
import Foundation
import XCTest

/// (2026-12-13) What typed text means in the Command Bar: words like `node.js` or `readme.md` search (the address is one
/// row down, and a visited site of that name opens), "keyword words" searches a site straight away, and Reader, Find,
/// Zoom and Web Inspector are commands (Engine/AddressResolver.swift, Features/CommandBar/CommandBarController.swift).
extension CommandBarCommandsE2ETests {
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
