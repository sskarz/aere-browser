//
//  FolderNamingE2ETests.swift
//  Aere BrowserE2ETests
//
//  (2026-12-14, owner's ask) A folder the person makes opens straight into naming it: the default name is selected in
//  a box over the row, typing replaces it, Return or a click elsewhere keeps what was typed, nothing typed (or
//  Escape) keeps the default. Folders Aere makes itself (Tidy Tabs, Live Folders, the workspace API) don't ask.
//

import AppKit
import XCTest
@testable import Aere_Browser

@MainActor
final class FolderNamingE2ETests: AereE2ETestCase {
    private var light: [String] { ["-AppleInterfaceStyle", "Light"] }

    private func renameField(in window: NSWindow) -> NSTextField? {
        driver.findView(identifier: SidebarRowRename.fieldIdentifier, in: window) as? NSTextField
    }

    private func folders(in browser: BrowserWindowController) -> [SidebarItem] {
        browser.workspace.items.values.filter { $0.kind == .folder && $0.spaceID == browser.currentSpace.id }
    }

    func testNewFolderButtonOpensIntoNamingIt() async throws {
        let window = relaunchSession(storageID: nil, arguments: light)
        let browser = try browser
        let before = Set(folders(in: browser).map(\.id))

        // The button: a folder, its name in an editable box with all of it selected.
        XCTAssertTrue(driver.pressElement(identifier: "aere.newFolderButton", in: window))
        let made = try XCTUnwrap(folders(in: browser).first { !before.contains($0.id) })
        let field = try XCTUnwrap(renameField(in: window), "The new folder's name is ready to type")
        XCTAssertEqual(field.stringValue, made.title)
        let editor = try XCTUnwrap(field.currentEditor() as? NSTextView, "The field has keyboard focus")
        XCTAssertEqual(editor.selectedRange(), NSRange(location: 0, length: (made.title as NSString).length),
                       "The default name is selected, so typing replaces it")
        XCTAssertTrue(window.firstResponder === editor)

        // Typing then Return names it.
        driver.typeText("Trips", into: field)
        XCTAssertTrue(driver.performTextCommand(#selector(NSResponder.insertNewline(_:)), in: field))
        XCTAssertEqual(made.title, "Trips")
        XCTAssertNil(renameField(in: window), "The box goes once the name is taken")
        XCTAssertNotNil(driver.findView(identifier: "aere.folderRow.Trips", in: window))

        // Nothing typed, Return: the default stays.
        XCTAssertTrue(driver.pressElement(identifier: "aere.newFolderButton", in: window))
        let second = try XCTUnwrap(folders(in: browser).first { !before.contains($0.id) && $0.id != made.id })
        let defaultName = second.title
        let field2 = try XCTUnwrap(renameField(in: window))
        XCTAssertTrue(driver.performTextCommand(#selector(NSResponder.insertNewline(_:)), in: field2))
        XCTAssertEqual(second.title, defaultName)
        XCTAssertNil(renameField(in: window))

        // Escape after typing: the default stays.
        XCTAssertTrue(driver.pressElement(identifier: "aere.newFolderButton", in: window))
        let third = try XCTUnwrap(folders(in: browser).first { !before.contains($0.id) && ![made.id, second.id].contains($0.id) })
        let thirdDefault = third.title
        let field3 = try XCTUnwrap(renameField(in: window))
        driver.typeText("Never mind", into: field3)
        XCTAssertTrue(driver.performTextCommand(#selector(NSResponder.cancelOperation(_:)), in: field3))
        XCTAssertEqual(third.title, thirdDefault)
        XCTAssertNil(renameField(in: window))

        // Blank or invisible text keeps the default too (never an empty name).
        XCTAssertTrue(driver.pressElement(identifier: "aere.newFolderButton", in: window))
        let fourth = try XCTUnwrap(folders(in: browser).first {
            !before.contains($0.id) && ![made.id, second.id, third.id].contains($0.id)
        })
        let fourthDefault = fourth.title
        let field4 = try XCTUnwrap(renameField(in: window))
        driver.typeText("   \u{200B}", into: field4)
        XCTAssertTrue(driver.performTextCommand(#selector(NSResponder.insertNewline(_:)), in: field4))
        XCTAssertEqual(fourth.title, fourthDefault)
    }

    func testClickingElsewhereKeepsWhatWasTyped() async throws {
        let window = relaunchSession(storageID: nil, arguments: light)
        let browser = try browser
        let tab = try await openTabAndWait(fixtureURL("/page-a"))
        browser.workspace.pin(tab.id)

        try chooseMenuItem("aere.menu.newFolder", for: .item(tab.id), in: browser)
        let folder = try XCTUnwrap(folders(in: browser).first)
        XCTAssertEqual(browser.workspace.items[tab.id]?.parentID, folder.id, "New Folder with Tab still holds the tab")
        let field = try XCTUnwrap(renameField(in: window), "New Folder with Tab opens into naming it too")
        driver.typeText("Reading", into: field)
        // The field loses focus (a click on the page, the toolbar, another row): what was typed is kept.
        window.makeFirstResponder(nil)
        XCTAssertEqual(folder.title, "Reading")
        // The box goes a turn later (it isn't torn down inside its own end-of-editing callback).
        let gone = await waitUntil { self.renameField(in: window) == nil }
        XCTAssertTrue(gone)
    }

    func testNewFolderInsideACollapsedFolderShowsTheRowToName() async throws {
        let window = relaunchSession(storageID: nil, arguments: light)
        let browser = try browser
        let outer = browser.workspace.newFolder(in: browser.currentSpace, name: "Outer")
        XCTAssertNil(renameField(in: window), "Folders made through the workspace (imports, Live Folders) don't ask")
        browser.workspace.setFolderExpanded(outer.id, false)

        try chooseMenuItem("aere.menu.newSubfolder", for: .item(outer.id), in: browser)
        let inner = try XCTUnwrap(folders(in: browser).first { $0.parentID == outer.id })
        XCTAssertTrue(outer.isExpanded, "The parent opens so the new row can be named")
        let field = try XCTUnwrap(renameField(in: window))
        driver.typeText("Inner", into: field)
        XCTAssertTrue(driver.performTextCommand(#selector(NSResponder.insertNewline(_:)), in: field))
        XCTAssertEqual(inner.title, "Inner")

        // A name over the limit is refused and the folder keeps the one it had.
        try chooseMenuItem("aere.menu.newSubfolder", for: .item(outer.id), in: browser)
        let another = try XCTUnwrap(folders(in: browser).first { $0.parentID == outer.id && $0.id != inner.id })
        let defaultName = another.title
        let field2 = try XCTUnwrap(renameField(in: window))
        driver.typeText(String(repeating: "x", count: Workspace.maxNameLength + 1), into: field2)
        XCTAssertTrue(driver.performTextCommand(#selector(NSResponder.insertNewline(_:)), in: field2))
        XCTAssertEqual(another.title, defaultName)
    }

    func testNewFolderWhileTheSidebarIsHiddenSlidesItIn() async throws {
        let window = relaunchSession(storageID: nil, arguments: light)
        let browser = try browser
        let tab = try await openTabAndWait(fixtureURL("/page-a"))
        browser.rootView.setSidebarCollapsed(true, animated: false)
        XCTAssertTrue(browser.isSidebarCollapsed)
        try chooseMenuItem("aere.menu.newFolder", for: .item(tab.id), in: browser)
        XCTAssertTrue(browser.isSidebarCollapsed, "The sidebar stays hidden as the person set it…")
        XCTAssertTrue(browser.rootView.isSidebarRevealed, "…but slides in so the row to name is seen")
        let field = try XCTUnwrap(renameField(in: window))
        driver.typeText("Later", into: field)
        XCTAssertTrue(driver.performTextCommand(#selector(NSResponder.insertNewline(_:)), in: field))
        XCTAssertEqual(browser.workspace.items[tab.id].flatMap { $0.parentID }.flatMap { browser.workspace.items[$0]?.title },
                       "Later")
        XCTAssertTrue(browser.rootView.floating.isHidePending, "Once named, it slides away as usual")
    }

    /// (Review) A rename made some other way while the box sat untouched is kept when the box later loses focus.
    func testAnUntouchedBoxDoesNotUndoAnotherRename() async throws {
        let window = relaunchSession(storageID: nil, arguments: light)
        let browser = try browser
        XCTAssertTrue(driver.pressElement(identifier: "aere.newFolderButton", in: window))
        let folder = try XCTUnwrap(folders(in: browser).first)
        XCTAssertNotNil(renameField(in: window))
        try browser.workspace.renameFolder(folder.id, to: "Elsewhere")
        window.makeFirstResponder(nil)
        XCTAssertEqual(folder.title, "Elsewhere")
    }

    /// A double-click on the row of `id`, over its name: two real clicks.
    private func doubleClick(_ row: NSView, in window: NSWindow) {
        let point = row.convert(NSPoint(x: 70, y: row.bounds.midY), to: nil)
        driver.clickInWindow(at: point, in: window, clickCount: 1)
        driver.clickInWindow(at: point, in: window, clickCount: 2)
    }

    /// (Managing things) One way to rename, for a pinned folder, a folder in Today and a Sketchbook: the menu, or a
    /// double-click on the name. The single click still folds at once.
    func testADoubleClickRenamesInPlace() async throws {
        let window = relaunchSession(storageID: nil, arguments: light)
        let browser = try browser, workspace = browser.workspace, sidebar = browser.rootView.sidebar
        let tab = try await openTabAndWait(fixtureURL("/page-a"))
        let pinned = workspace.newFolder(in: browser.currentSpace, name: "Trips")
        let today = workspace.newTodayFolder(in: browser.currentSpace, containing: tab.id)
        let easel = workspace.newEasel(in: browser.currentSpace)
        window.layoutIfNeeded()
        for (id, name) in [(pinned.id, "Journeys"), (today.id, "Reading"), (easel.id, "Plans")] {
            let row = try XCTUnwrap(sidebar.row(for: id))
            let item = try XCTUnwrap(workspace.items[id])
            let wasExpanded = item.isExpanded
            if item.kind == .folder {
                driver.clickInWindow(at: row.convert(NSPoint(x: 70, y: row.bounds.midY), to: nil), in: window, clickCount: 1)
                XCTAssertNotEqual(item.isExpanded, wasExpanded, "One click folds, without waiting for a second")
                driver.clickInWindow(at: row.convert(NSPoint(x: 70, y: row.bounds.midY), to: nil), in: window, clickCount: 1)
                XCTAssertNil(renameField(in: window))
            }
            doubleClick(row, in: window)
            let field = try XCTUnwrap(renameField(in: window), name)
            XCTAssertTrue(field.isDescendant(of: row), "In its own row")
            XCTAssertEqual(item.isExpanded, wasExpanded, "A double-click leaves it folded or open as it was")
            driver.typeText(name, into: field)
            XCTAssertTrue(driver.performTextCommand(#selector(NSResponder.insertNewline(_:)), in: field))
            XCTAssertEqual(item.title, name)
            XCTAssertNil(renameField(in: window))
            try chooseMenuItem(item.kind == .folder ? "aere.menu.renameFolder" : "aere.menu.renameEasel", for: .item(id), in: browser)
            let again = try XCTUnwrap(renameField(in: window))
            XCTAssertTrue(again.isDescendant(of: try XCTUnwrap(sidebar.row(for: id))), "The menu opens the same box")
            XCTAssertTrue(driver.performTextCommand(#selector(NSResponder.cancelOperation(_:)), in: again))
        }
        XCTAssertNil(driver.findView(identifier: "aere.renameCard", in: window))

        // A note's name is its first line: a double-click only opens it.
        let note = try XCTUnwrap(workspace.newNote(in: browser.currentSpace))
        window.layoutIfNeeded()
        doubleClick(try XCTUnwrap(sidebar.row(for: note.id)), in: window)
        XCTAssertNil(renameField(in: window))
        XCTAssertEqual(browser.selectedItemID, note.id)
    }
}
