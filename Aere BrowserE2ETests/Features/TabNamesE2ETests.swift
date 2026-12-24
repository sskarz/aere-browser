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

    /// (2026-12-23) A page without a title (a JSON address) in a tab that showed another page doesn't keep that page's title;
    /// a reload, a `#` link and going back do keep the right one.
    func testAPageWithoutATitleDoesNotKeepTheLastOne() async throws {
        _ = relaunchSession(storageID: UUID(), arguments: light)
        fixtureServer.registerRoute("/names/data.json") { _ in .init(contentType: "application/json", body: Data(#"{"a":1}"#.utf8)) }
        let tab = try await openTabAndWait(fixtureURL("/page-a"))
        let pageTitle = tab.state.title
        XCTAssertFalse(pageTitle.isEmpty)
        tab.load(fixtureURL("/page-a#part"))
        let moved = await waitUntil { tab.state.url?.fragment() == "part" && !tab.state.isLoading }
        XCTAssertTrue(moved)
        XCTAssertEqual(tab.state.title, pageTitle)
        tab.reload()
        let reloaded = await waitUntil { !tab.state.isLoading && tab.state.title == pageTitle }
        XCTAssertTrue(reloaded)
        tab.load(fixtureURL("/names/data.json"))
        let untitled = await waitUntil { !tab.state.isLoading && tab.state.url?.path() == "/names/data.json" && tab.state.title.isEmpty }
        XCTAssertTrue(untitled, "still called \(tab.state.title)")
        XCTAssertEqual(label(tab.id, in: try browser)?.contains(pageTitle), false)
        XCTAssertEqual(try browser.workspace.items[tab.id]?.title, "", "nor after a relaunch")
        tab.goBack()
        let back = await waitUntil { !tab.state.isLoading && tab.state.title == pageTitle }
        XCTAssertTrue(back)
    }

    /// (2026-12-24) The same for the second page of a new tab. "Can go back" turns on there while WebKit still gives the first
    /// page's title for the new address, so the JSON address counted as the page with that title.
    func testTheSecondPageOfATabWithoutATitleDoesNotKeepTheFirstOnes() async throws {
        _ = relaunchSession(storageID: UUID(), arguments: light)
        fixtureServer.registerRoute("/names/data.json") { _ in .init(contentType: "application/json", body: Data(#"{"a":1}"#.utf8)) }
        let tab = try await openTabAndWait(fixtureURL("/page-a"))
        let pageTitle = tab.state.title
        XCTAssertFalse(pageTitle.isEmpty)
        XCTAssertFalse(tab.state.canGoBack)
        tab.load(fixtureURL("/names/data.json"))
        let untitled = await waitUntil { !tab.state.isLoading && tab.state.url?.path() == "/names/data.json" && tab.state.title.isEmpty }
        XCTAssertTrue(untitled, "still called \(tab.state.title)")
        XCTAssertEqual(label(tab.id, in: try browser)?.contains(pageTitle), false)
        XCTAssertEqual(try browser.workspace.items[tab.id]?.title, "", "nor after a relaunch")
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
        let renamed = await waitUntil { self.label(tab.id, in: browser) == "Recipes" }
        XCTAssertTrue(renamed)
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
        XCTAssertNil(browser.titleCenter.name(of: tab.id))
        let isPlain = await waitUntil { self.label(tab.id, in: browser) != "Recipes" }
        XCTAssertTrue(isPlain)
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

    /// ⌘Z and ⇧⌘Z in a text field of the browser window (#2349): the field's typing is in its own undo manager, not the
    /// window's.
    func testUndoAndRedoWhileTypingANewName() async throws {
        let browser = try browser, window = try XCTUnwrap(browser.window)
        let favorite = try await openTabAndWait(fixtureURL("/page-a"))
        browser.workspace.addToFavorites(favorite.id)
        try chooseMenuItem("aere.menu.renameTab", for: .item(favorite.id), in: browser)
        let field = try textField("aere.renameInput", in: window)
        XCTAssertTrue(window.makeFirstResponder(field))
        let editor = try XCTUnwrap(field.currentEditor() as? NSTextView)
        let before = editor.string
        editor.selectAll(nil)
        editor.insertText("Mail", replacementRange: editor.selectedRange())
        XCTAssertEqual(editor.string, "Mail")
        let undo = Selector(("undo:")), redo = Selector(("redo:"))
        XCTAssertTrue(window.validateMenuItem(NSMenuItem(title: "Undo", action: undo, keyEquivalent: "")), "Edit ▸ Undo is on")
        XCTAssertTrue(editor.tryToPerform(undo, with: nil))
        XCTAssertEqual(editor.string, before)
        XCTAssertTrue(window.validateMenuItem(NSMenuItem(title: "Redo", action: redo, keyEquivalent: "")), "Edit ▸ Redo is on")
        XCTAssertTrue(editor.tryToPerform(redo, with: nil))
        XCTAssertEqual(editor.string, "Mail")
    }

    func testPrivateNamesAreNeverWritten() async throws {
        let controller = AereAppController.shared.openIncognitoWindow()
        let item = try XCTUnwrap(controller.workspace.items.values.first { $0.kind == .tab } ?? {
            controller.workspace.openTab(url: fixtureURL("/page-a"), in: controller.currentSpace)
        }())
        controller.titleCenter.setName("Surprise party", of: item.id)
        XCTAssertEqual(item.displayTitle, "Surprise party")
        // Unloaded, a pinned one gets a new page object: it is still called that.
        controller.workspace.pin(item.id)
        controller.closeTab(id: item.id)
        XCTAssertEqual(item.displayTitle, "Surprise party")
        let isNamed = await waitUntil { self.label(item.id, in: controller) == "Surprise party" }
        XCTAssertTrue(isNamed)
        controller.titleCenter.flush()
        XCTAssertEqual(controller.titleCenter.filesWritten, 0)
        controller.window?.close()
    }

    /// A long page title, edited: all of it is kept. A deleted profile takes its names along at once.
    func testALongNameIsKeptAndGoesWithItsProfile() async throws {
        relaunchSession(storageID: UUID(), arguments: light)
        let browser = try browser, window = try XCTUnwrap(browser.window), workspace = browser.workspace
        let (profile, space) = try workspace.createProfileWithSpace(name: "Work")
        browser.switchToSpace(space.id)
        let tab = try await openTabAndWait(fixtureURL("/page-a"))
        let long = String(repeating: "Quarterly report ", count: 8) + "end"
        try chooseMenuItem("aere.menu.renameTab", for: .item(tab.id), in: browser)
        try type(long, in: window)
        XCTAssertEqual(browser.titleCenter.name(of: tab.id), long)
        browser.titleCenter.flush()
        let root = try XCTUnwrap(browser.titleCenter.storageRoot)
        XCTAssertEqual(TabTitleFile.read(root: root, profile: profile.id)[tab.id]?.title, long)

        browser.switchToSpace(workspace.defaultSpace.id)
        try workspace.deleteProfile(profile.id)
        browser.titleCenter.flush()
        XCTAssertFalse(FileManager.default.fileExists(atPath: TabTitleFile.url(root: root, profile: profile.id).path))
        XCTAssertNil(browser.titleCenter.name(of: tab.id))
    }
}
