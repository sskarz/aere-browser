//
//  BrowserShellE2ETests+BasicsMore.swift
//  Aere BrowserE2ETests
//
//  (Basics 2, 2026-12-29) ⌘D, a link's address in the corner of the page, and the last pages in the History menu.
//

@testable import Aere_Browser
import AppKit
import Foundation
import WebKit
import XCTest

@MainActor
extension BrowserShellE2ETests {
    // MARK: ⌘D

    func testCommandDPinsAndUnpinsTheTabInFront() async throws {
        let window = relaunchSession(storageID: nil)
        registerBasicsPages()
        let browser = try browser, workspace = try workspace
        let tab = try await openBasics(1)
        let item = try XCTUnwrap(workspace.items[tab.id])
        func press() { driver.sendKeyEquivalent(characters: "d", modifierFlags: .command, keyCode: 2, in: window) }

        // From the page: it has no use for the key.
        window.makeFirstResponder(try webView(of: tab))
        press()
        let pinned = await waitUntil { item.section == .pinned }
        XCTAssertTrue(pinned)
        XCTAssertEqual(item.url?.query(), "n=1")
        XCTAssertEqual(browser.selectedTabID, tab.id)

        // Once too often: it comes back to its folder and place, with its own page.
        let folder = browser.newFolder(containing: tab.id)
        let other = try await openBasics(2)
        workspace.move(other.id, to: .pinned, parentID: folder.id, index: nil, in: browser.currentSpace)
        browser.selectTab(id: tab.id)
        window.makeFirstResponder(try webView(of: tab))
        tab.load(fixtureURL("/basics/page?n=3"))
        let away = await waitForLoad(of: tab, title: "Basics 3")
        XCTAssertTrue(away)
        press()
        let unpinned = await waitUntil { item.section == .today }
        XCTAssertTrue(unpinned)
        press()
        let again = await waitUntil { item.section == .pinned }
        XCTAssertTrue(again)
        XCTAssertEqual(item.parentID, folder.id)
        XCTAssertEqual(item.url?.query(), "n=1", "The page it was pinned at")
        let hasWayBack = await waitUntil {
            (self.driver.findView(identifier: "aere.tabRow.\(tab.id.uuidString)", in: window) as? TabRowView)?.isAwayFromHome == true
        }
        XCTAssertTrue(hasWayBack, "The row shows the way back to it")
        let row = workspace.children(section: .pinned, parentID: folder.id, spaceID: browser.currentSpace.id, profileID: browser.currentSpace.profileID)
        XCTAssertEqual(row.map(\.id), [tab.id, other.id], "Before the other one, as it was")

        // The View menu has it, and a Favorite stays one.
        workspace.move(tab.id, to: .favorite, parentID: nil, index: nil, in: browser.currentSpace)
        XCTAssertEqual(item.section, .favorite)
        let menuItem = try XCTUnwrap(NSApp.mainMenu.flatMap { self.menuItem(titled: "Pin or Unpin Tab", in: $0) })
        XCTAssertEqual(menuItem.keyEquivalent, "d")
        XCTAssertEqual(menuItem.menu?.title, "View")
        browser.togglePin()
        XCTAssertEqual(item.section, .favorite)
    }

    func testAPageThatUsesCommandDKeepsIt() async throws {
        let window = relaunchSession(storageID: nil)
        fixtureServer.registerRoute("/basics/fills") { _ in
            .html("""
            <!doctype html><title>Fills</title><p>cells</p><script>
              window.filled = 0;
              addEventListener("keydown", (event) => { if (event.metaKey && event.key === "d") { event.preventDefault(); window.filled += 1; } });
            </script>
            """)
        }
        let tab = try await openTabAndWait(fixtureURL("/basics/fills"))
        let web = try webView(of: tab), item = try XCTUnwrap(try workspace.items[tab.id])
        window.makeFirstResponder(web)
        for count in 1...2 {
            driver.sendKeyEquivalent(characters: "d", modifierFlags: .command, keyCode: 2, in: window)
            let filled = await waitUntilAsync { (try? await self.evaluateJavaScript("window.filled", in: web)) as? Int == count }
            XCTAssertTrue(filled, "The page has the key")
        }
        // (WebKit has answered both by the time the page has counted them.)
        XCTAssertEqual(item.section, .today)

        // With the keyboard elsewhere it is Aere's.
        window.makeFirstResponder(nil)
        driver.sendKeyEquivalent(characters: "d", modifierFlags: .command, keyCode: 2, in: window)
        XCTAssertEqual(item.section, .pinned)
    }

    func testCommandDMakesAFoldAPinnedTabAndSaysSoWithoutASidebar() async throws {
        let window = relaunchSession(storageID: nil)
        registerBasicsPages()
        let browser = try browser, workspace = try workspace
        let below = try await openBasics(1)
        XCTAssertTrue(browser.showPeek(fixtureURL("/basics/page?n=4"), from: below.id))
        let fold = try XCTUnwrap(browser.peek?.tab)
        let loaded = await waitForLoad(of: fold, title: "Basics 4")
        XCTAssertTrue(loaded)
        browser.togglePin()
        XCTAssertNil(browser.peek)
        let item = try XCTUnwrap(browser.selectedItemID.flatMap { workspace.items[$0] })
        XCTAssertEqual(item.section, .pinned)
        XCTAssertEqual(item.url?.query(), "n=4")
        XCTAssertEqual(workspace.items[below.id]?.section, .today)
        XCTAssertTrue(browser.copiedToast?.isHidden ?? true, "The row is seen to move")

        browser.toggleSidebar()
        let away = await waitUntil { browser.isSidebarCollapsed }
        XCTAssertTrue(away)
        browser.togglePin()
        XCTAssertEqual(item.section, .today)
        XCTAssertFalse(browser.copiedToast?.isHidden ?? true)
        XCTAssertTrue(window.isVisible)
    }

    // MARK: A link's address

    func testTheAddressOfALinkStandsInTheCorner() async throws {
        let window = relaunchSession(storageID: nil)
        registerBasicsPages()
        let opened = try await openBasics(1)
        let tab = try XCTUnwrap(opened as? WebKitTab)
        XCTAssertNil(tab.linkPane?.linkAddress, "Nothing is made before the first link")
        let link = fixtureURL("/basics/page?n=7")
        tab.handleLinkHover(url: link, flags: [])
        let shown = await waitUntil { tab.linkPane?.linkAddress?.isShowing == true }
        XCTAssertTrue(shown)
        let layer = try XCTUnwrap(tab.linkPane?.linkAddress), pane = try XCTUnwrap(tab.linkPane)
        XCTAssertEqual(layer.text, link.absoluteString)
        XCTAssertEqual(layer.bounds.size, pane.bounds.size)
        XCTAssertTrue(layer.bounds.contains(layer.cardFrame))
        XCTAssertGreaterThan(layer.cardFrame.minY, layer.bounds.midY, "At the bottom")
        XCTAssertNil(layer.hitTest(NSPoint(x: layer.cardFrame.midX, y: layer.cardFrame.midY)), "The page gets the click")

        // From link to link it only changes what it says; the longest one stays within the page.
        let long = fixtureURL("/basics/" + String(repeating: "long", count: 200))
        tab.handleLinkHover(url: long, flags: [])
        XCTAssertTrue(layer.isShowing)
        XCTAssertTrue(layer.text.hasPrefix(fixtureURL("/basics/long").absoluteString))
        XCTAssertLessThan(layer.cardFrame.width, layer.bounds.width * 0.7)

        tab.handleLinkHover(url: nil, flags: [])
        let left = await waitUntil { !layer.isShowing }
        XCTAssertTrue(left)

        // A script has no address to go to, and another page takes the link with it.
        tab.handleLinkHover(url: URL(string: "javascript:void(0)"), flags: [])
        tab.handleLinkHover(url: link, flags: [])
        let back = await waitUntil { layer.isShowing }
        XCTAssertTrue(back)
        tab.load(fixtureURL("/basics/page?n=2"))
        let gone = await waitUntil(timeout: 10) { tab.state.title == "Basics 2" && !layer.isShowing }
        XCTAssertTrue(gone)
        XCTAssertTrue(window.isVisible)
    }

    // MARK: The last pages in the History menu

    func testTheHistoryMenuHasTheLastPages() async throws {
        relaunchSession(storageID: nil)
        registerBasicsPages()
        let browser = try browser, workspace = try workspace, menu = RecentPagesMenu.shared
        for n in 1...3 { _ = try await openBasics(n) }
        func titles() -> [String] { menu.pages.map { String($0.menuTitle.dropLast()) } }
        let known = await waitUntil { titles() == ["Basics 3", "Basics 2", "Basics 1"] }
        XCTAssertTrue(known, "\(titles())")

        // Opened as the person opens it: SwiftUI builds the items then.
        let history = try XCTUnwrap(NSApp.mainMenu?.items.lazy.compactMap(\.submenu).first { $0.title == "History" })
        func items() -> [NSMenuItem] {
            history.delegate?.menuNeedsUpdate?(history)
            history.update()
            return history.items.filter { $0.title.hasSuffix(RecentPagesMenu.mark) }
        }
        let built = await waitUntil { items().map { String($0.title.dropLast()) } == ["Basics 3", "Basics 2", "Basics 1"] }
        XCTAssertTrue(built, "\(history.items.map(\.title))")
        // macOS 27 hides the pictures of a menu whose items don't ask for them.
        for item in items() {
            XCTAssertNotNil(item.image, item.title)
            if #available(macOS 27, *) { XCTAssertEqual(item.preferredImageVisibility, .visible, item.title) }
        }
        let count = workspace.todayItems(in: browser.currentSpace).count
        menu.open(2)
        XCTAssertEqual(workspace.todayItems(in: browser.currentSpace).count, count + 1, "In a tab of its own")
        let opened = await waitUntil(timeout: 10) { browser.selectedTab?.state.title == "Basics 1" }
        XCTAssertTrue(opened)
        let first = await waitUntil { titles() == ["Basics 1", "Basics 3", "Basics 2"] }
        XCTAssertTrue(first, "No page twice")

        // What is deleted is gone from the menu bar at once, not when the menu opens next.
        _ = await workspace.deleteHistory(profileID: browser.currentSpace.profileID, urls: [fixtureURL("/basics/page?n=3")])
        let deleted = await waitUntil { titles() == ["Basics 1", "Basics 2"] }
        XCTAssertTrue(deleted)
        XCTAssertFalse(history.items.contains { $0.title.hasPrefix("Basics 3") })
        _ = await workspace.deleteHistory(profileID: browser.currentSpace.profileID, since: nil)
        let empty = await waitUntil { menu.pages.isEmpty }
        XCTAssertTrue(empty)
        XCTAssertFalse(history.items.contains { $0.title.hasPrefix("Basics") })

        // A private window has none, and its pages come into none.
        let hidden = app.openIncognitoWindow()
        menu.follow(hidden)
        _ = hidden.openTab(url: fixtureURL("/basics/page?n=5"))
        let there = await waitUntil(timeout: 10) { hidden.selectedTab?.state.title == "Basics 5" }
        XCTAssertTrue(there)
        XCTAssertTrue(menu.pages.isEmpty)
        menu.follow(browser)
        _ = try await openBasics(6)
        let own = await waitUntil { titles() == ["Basics 6"] }
        XCTAssertTrue(own, "\(titles())")
        hidden.window?.performClose(nil)
    }
}
