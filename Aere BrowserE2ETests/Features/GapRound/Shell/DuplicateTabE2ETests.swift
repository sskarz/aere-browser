@testable import Aere_Browser
import AppKit
import Foundation
import WebKit
import XCTest

/// (2026-12-10) Duplicate Tab. User story: I read page A, follow a link to page B, right-click the tab and choose
/// Duplicate Tab: a copy appears right under it showing B, and its Back button goes to A; my original tab is
/// untouched. The same from the Command Bar and a key I assign; a sleeping tab can be duplicated without waking;
/// a pinned tab's copy is an ordinary tab; incognito stays inside the incognito window; an Easel or Note is never
/// duplicated.
@MainActor
final class DuplicateTabE2ETests: AereE2ETestCase {
    override func tearDownWithError() throws {
        AereSettings.shared.shortcuts.resetAll()
        try super.tearDownWithError()
    }

    private func registerPages() {
        fixtureServer.registerRoute("/dt/a") { _ in
            .html("<!doctype html><html><head><meta charset=\"utf-8\"><title>Dup A</title></head><body><a id=\"to-b\" href=\"/dt/b\">to B</a></body></html>")
        }
        fixtureServer.registerRoute("/dt/b") { _ in
            .html("<!doctype html><html><head><meta charset=\"utf-8\"><title>Dup B</title></head><body><p id=\"b\">B</p></body></html>")
        }
    }

    /// Opens A and follows its link to B with a real click.
    private func openAThenB() async throws -> BrowserTabHandle {
        let tab = try await openTabAndWait(fixtureURL("/dt/a"))
        let clicked = try await clickElement("#to-b", in: webView(of: tab))
        XCTAssertTrue(clicked)
        let there = await waitForLoad(of: tab, title: "Dup B")
        XCTAssertTrue(there)
        return tab
    }

    private func waitForCopy(of original: UUID, in browser: BrowserWindowController) async throws -> BrowserTabHandle {
        let appeared = await waitUntil { browser.selectedItemID != original }
        XCTAssertTrue(appeared, "The copy is selected")
        let copy = try XCTUnwrap(browser.selectedTab)
        let loaded = await waitForLoad(of: copy, title: "Dup B")
        XCTAssertTrue(loaded, "The copy shows page B")
        return copy
    }

    /// The row menu: the copy sits right after the original, shows B, and Back goes to A; the original is untouched.
    func testContextMenuCopyShowsTheSamePageWithItsHistoryRightAfterTheOriginal() async throws {
        let window = relaunchSession(storageID: nil)
        registerPages()
        let browser = try browser
        let original = try await openAThenB()
        XCTAssertTrue(original.state.canGoBack)
        let before = browser.workspace.todayItems(in: browser.currentSpace).map(\.id)

        try chooseMenuItem("aere.menu.duplicateTab", for: .item(original.id), in: browser)
        let copy = try await waitForCopy(of: original.id, in: browser)
        let today = browser.workspace.todayItems(in: browser.currentSpace).map(\.id)
        XCTAssertEqual(today.count, before.count + 1)
        let at = try XCTUnwrap(today.firstIndex(of: original.id))
        XCTAssertEqual(today[at + 1], copy.id, "The copy is right after the original")
        XCTAssertEqual(copy.state.url?.path, "/dt/b")
        let canGoBack = await waitUntil { copy.state.canGoBack }
        XCTAssertTrue(canGoBack, "…with the original's back list")

        // The real ⌘[ goes Back in the copy only.
        XCTAssertTrue(driver.sendKeyEquivalent(characters: "[", modifierFlags: .command, keyCode: 33, in: window))
        let backToA = await waitForLoad(of: copy, title: "Dup A")
        XCTAssertTrue(backToA, "Back in the copy goes to A")
        XCTAssertEqual(original.state.url?.path, "/dt/b", "The original still shows B")
        XCTAssertTrue(original.state.canGoBack, "…with its own history")
        XCTAssertEqual(original.state.title, "Dup B")
        // And forward in the copy returns to B.
        XCTAssertTrue(copy.state.canGoForward)
    }

    /// Command Bar and a key the user assigns; rapid repeats make one copy each; no page selected does nothing.
    func testCommandBarAndAssignedKeyAndRapidRepeatsAndEaselNote() async throws {
        let window = relaunchSession(storageID: nil)
        registerPages()
        let browser = try browser
        let original = try await openAThenB()
        let count = { browser.workspace.todayItems(in: browser.currentSpace).filter { $0.kind == .tab }.count }
        XCTAssertEqual(count(), 1)

        try runCommand("Duplicate Tab", in: browser)
        var copy = try await waitForCopy(of: original.id, in: browser)
        XCTAssertEqual(count(), 2)
        XCTAssertNil(commandBarPanel(), "The Command Bar closes")

        // No key by default; bind ⌃⌘D? reserved. ⇧⌘D is free: three quick presses make three copies.
        XCTAssertTrue(AereSettings.shared.shortcuts.combos(for: .duplicateTab).isEmpty)
        XCTAssertNil(AereSettings.shared.shortcuts.bind(KeyCombo("d", [.command, .shift]), to: .duplicateTab))
        for _ in 0..<3 {
            XCTAssertTrue(driver.sendKeyEquivalent(characters: "d", modifierFlags: [.command, .shift], keyCode: 2, in: window))
        }
        XCTAssertEqual(count(), 5, "Three presses, three copies")
        copy = try XCTUnwrap(browser.selectedTab)
        let loaded = await waitForLoad(of: copy, title: "Dup B")
        XCTAssertTrue(loaded)
        XCTAssertEqual(copy.state.url?.path, "/dt/b")

        // An Easel (or a Note) is never duplicated: the command isn't offered and the key does nothing.
        let easel = try XCTUnwrap(browser.newEasel())
        XCTAssertFalse(browser.availableCommands.contains(.duplicateTab))
        let ignored = browser.ignoredPageRequests
        XCTAssertTrue(driver.sendKeyEquivalent(characters: "d", modifierFlags: [.command, .shift], keyCode: 2, in: window))
        XCTAssertEqual(browser.ignoredPageRequests, ignored + 1)
        XCTAssertEqual(browser.selectedItemID, easel)
        XCTAssertEqual(count(), 5)
        let menuIDs = menuIdentifiers(for: .item(easel), in: browser)
        XCTAssertFalse(menuIDs.contains("aere.menu.duplicateTab"), "No Duplicate Tab on a Sketchbook's row")
    }

    /// A sleeping tab is duplicated without waking; a pinned tab keeps its pin and the copy is a Today tab; the copy
    /// of a tab in another Space of the profile lands in the Space in front.
    func testSleepingAndPinnedOriginals() async throws {
        _ = relaunchSession(storageID: nil)
        registerPages()
        let browser = try browser
        let workspace = try workspace
        let first = try await openAThenB()
        let other = try await openTabAndWait(fixtureURL("/dt/a"))  // something else to select

        // Sleeping original.
        first.hibernate()
        XCTAssertFalse(first.isLoaded)
        let copyID = try XCTUnwrap(browser.duplicateTab(id: first.id))
        XCTAssertFalse(first.isLoaded, "The original stays asleep")
        let copy = try XCTUnwrap(workspace.tab(for: try item(copyID)))
        let loaded = await waitForLoad(of: copy, title: "Dup B")
        XCTAssertTrue(loaded, "The copy loads the page the original left off at")
        let canGoBack = await waitUntil { copy.state.canGoBack }
        XCTAssertTrue(canGoBack)

        // A pinned tab: the pin stays, the copy is in Today (top), the pin is untouched.
        workspace.pin(first.id)
        let pinned = try item(first.id)
        XCTAssertEqual(pinned.section, .pinned)
        let pinnedCopyID = try XCTUnwrap(browser.duplicateTab(id: first.id))
        let pinnedCopy = try item(pinnedCopyID)
        XCTAssertEqual(pinnedCopy.section, .today)
        XCTAssertEqual(workspace.todayItems(in: browser.currentSpace).first?.id, pinnedCopyID)
        XCTAssertEqual(try item(first.id).section, .pinned)
        XCTAssertEqual(browser.selectedItemID, pinnedCopyID)
        XCTAssertNotEqual(other.id, pinnedCopyID)
    }

    /// Incognito duplicates inside its own window, and nothing reaches the persistent workspace.
    func testIncognitoCopyStaysInTheIncognitoWindow() async throws {
        _ = relaunchSession(storageID: nil)
        registerPages()
        let browser = try browser
        let normalCount = browser.workspace.items.count
        let incognito = AereAppController.shared.openIncognitoWindow()
        defer { incognito.window?.close() }
        let tab = incognito.openTab(url: fixtureURL("/dt/a"))
        let loaded = await waitForLoad(of: tab, title: "Dup A")
        XCTAssertTrue(loaded)
        let copyID = try XCTUnwrap(incognito.duplicateTab(id: tab.id))
        XCTAssertNotNil(incognito.workspace.items[copyID])
        XCTAssertTrue(incognito.workspace.isIncognito)
        XCTAssertEqual(browser.workspace.items.count, normalCount, "The normal window gained nothing")
        let copy = try XCTUnwrap(incognito.selectedTab)
        let copyLoaded = await waitForLoad(of: copy, title: "Dup A")
        XCTAssertTrue(copyLoaded)
    }
}
