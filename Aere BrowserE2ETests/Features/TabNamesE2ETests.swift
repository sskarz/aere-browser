//
//  TabNamesE2ETests.swift
//  Aere BrowserE2ETests
//
//  (Managing things) Rename Tab…: a tab is called what the person typed, over navigation, a relaunch and Tabs put away;
//  and Delete Tab on a pinned tab or a favorite, with Undo.
//

import AppKit
import XCTest
@testable import Aere_Browser

@MainActor
final class TabNamesE2ETests: AereE2ETestCase {
    private var light: [String] { ["-AppleInterfaceStyle", "Light"] }
    private func field(in window: NSWindow) throws -> NSTextField { try textField(SidebarRowRename.fieldIdentifier, in: window) }
    private func label(_ id: UUID, in browser: BrowserWindowController) -> String? {
        browser.rootView.sidebar.view(for: .item(id))?.accessibilityLabel()
    }

    private func type(_ name: String, in window: NSWindow) throws {
        let box = try field(in: window)
        driver.typeText(name, into: box)
        XCTAssertTrue(driver.performTextCommand(#selector(NSResponder.insertNewline(_:)), in: box))
    }

    func testANamedTabKeepsItsName() async throws {
        let storage = UUID()
        var window = relaunchSession(storageID: storage, arguments: light)
        var browser = try browser
        let tab = try await openTabAndWait(fixtureURL("/page-a"))
        let pageTitle = tab.state.title
        XCTAssertFalse(pageTitle.isEmpty)

        // A double-click on the name; the first click selects at once.
        let other = try await openTabAndWait(fixtureURL("/page-b"))
        window.layoutIfNeeded()
        let row = try XCTUnwrap(browser.rootView.sidebar.row(for: tab.id))
        let point = row.convert(NSPoint(x: 70, y: row.bounds.midY), to: nil)
        XCTAssertEqual(browser.selectedItemID, other.id)
        driver.clickInWindow(at: point, in: window, clickCount: 1)
        XCTAssertEqual(browser.selectedItemID, tab.id, "One click selects, without waiting for a second")
        XCTAssertNil(driver.findView(identifier: SidebarRowRename.fieldIdentifier, in: window))
        driver.clickInWindow(at: point, in: window, clickCount: 2)
        XCTAssertEqual(try field(in: window).stringValue, pageTitle)
        saveSnapshot(window: window, "rename-tab")
        try type("Recipes", in: window)
        XCTAssertEqual(label(tab.id, in: browser), "Recipes")
        let page = try XCTUnwrap(tab.contentView)
        let pageHasKeys = await waitUntil { (window.firstResponder as? NSView)?.isDescendant(of: page) == true }
        XCTAssertTrue(pageHasKeys, "The keyboard is back in the page")

        // Another page, another title: the name stays. The Command Bar finds it.
        tab.load(fixtureURL("/page-c"))
        let loaded = await waitUntil { !tab.state.isLoading && tab.state.title != pageTitle && !tab.state.title.isEmpty }
        XCTAssertTrue(loaded)
        XCTAssertEqual(label(tab.id, in: browser), "Recipes")
        XCTAssertNotEqual(tab.state.title, "Recipes", "History and the page keep the real title")

        // Put away and back, over a relaunch.
        try chooseMenuItem("aere.menu.archive", for: .item(tab.id), in: browser)
        let profile = browser.currentSpace.profileID
        browser.titleCenter.flush()
        window = relaunchSession(storageID: storage, arguments: light)
        browser = try self.browser
        let read = await waitUntil(timeout: 8) { browser.titleCenter.loadedProfiles.contains(profile) }
        XCTAssertTrue(read)
        browser.showLibrary()
        let card = try XCTUnwrap(browser.libraryCard)
        let listed = await waitUntil { card.content.archived.contains { $0.id == tab.id && $0.title == "Recipes" } }
        XCTAssertTrue(listed, "Tabs put away lists it by its name: \(card.content.archived.map(\.title))")
        browser.dismissOverlay()
        browser.restoreArchived(tab.id)
        let back = await waitUntil { self.label(tab.id, in: browser) == "Recipes" }
        XCTAssertTrue(back)

        // An empty name gives the page's title back.
        try chooseMenuItem("aere.menu.renameTab", for: .item(tab.id), in: browser)
        try type("", in: window)
        XCTAssertNotEqual(label(tab.id, in: browser), "Recipes")
        XCTAssertNil(browser.titleCenter.name(of: tab.id))
    }

    func testAFavoriteIsRenamedInACardAndDeletedWithUndo() async throws {
        let browser = try browser, window = try XCTUnwrap(browser.window)
        let workspace = browser.workspace
        let favorite = try await openTabAndWait(fixtureURL("/page-a"))
        workspace.addToFavorites(favorite.id)
        let pinned = try await openTabAndWait(fixtureURL("/page-b"))
        workspace.pin(pinned.id)
        try chooseMenuItem("aere.menu.renameTab", for: .item(favorite.id), in: browser)
        driver.typeText("Mail", into: try textField("aere.renameInput", in: window))
        XCTAssertTrue(driver.pressElement(identifier: "aere.renameSaveButton", in: window))
        let renamed = await waitUntil { self.label(favorite.id, in: browser) == "Mail" }
        XCTAssertTrue(renamed)

        for (id, section, name) in [(favorite.id, SidebarSection.favorite, "Mail"), (pinned.id, .pinned, pinned.state.title)] {
            try chooseMenuItem("aere.menu.deleteTab", for: .item(id), in: browser)
            XCTAssertNil(workspace.items[id])
            let toast = try XCTUnwrap(browser.undoToasts.last)
            XCTAssertEqual(toast.message, "Deleted “\(name)”")
            let archived = await workspace.archivedTabs(for: browser.currentSpace.profileID)
            XCTAssertTrue(archived.contains { $0.id == id }, "It is with Tabs put away")
            toast.onUndo?()
            let back = await waitUntil { workspace.items[id] != nil }
            XCTAssertTrue(back)
            XCTAssertEqual(workspace.items[id]?.section, section)
            let named = await waitUntil { self.label(id, in: browser) == name }
            XCTAssertTrue(named)
        }
    }

    func testPrivateNamesAreNeverWritten() async throws {
        let controller = AereAppController.shared.openIncognitoWindow()
        let item = try XCTUnwrap(controller.workspace.items.values.first { $0.kind == .tab } ?? {
            controller.workspace.openTab(url: fixtureURL("/page-a"), in: controller.currentSpace)
        }())
        controller.titleCenter.setName("Surprise party", of: item.id)
        XCTAssertEqual(item.displayTitle, "Surprise party")
        controller.titleCenter.flush()
        XCTAssertEqual(controller.titleCenter.filesWritten, 0)
        controller.window?.close()
    }
}
