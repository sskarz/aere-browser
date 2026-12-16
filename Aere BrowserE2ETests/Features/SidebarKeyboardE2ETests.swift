//
//  SidebarKeyboardE2ETests.swift
//  Aere BrowserE2ETests
//
//  (Managing things) The keyboard in the sidebar, with real key events: the arrows, Return, ⌫, ⌘↓, Space and Esc act on the
//  marked row, and only while the sidebar has the keyboard. ⌫ in a page, a form field, a note, the address field or a name
//  being typed never deletes a tab, a folder or a note.
//

import AppKit
import XCTest
@testable import Aere_Browser

@MainActor
final class SidebarKeyboardE2ETests: AereE2ETestCase {
    private let up: UInt16 = 126, down: UInt16 = 125, left: UInt16 = 123, right: UInt16 = 124
    private let backspace: UInt16 = 51, returnKey: UInt16 = 36, escape: UInt16 = 53, space: UInt16 = 49

    /// A key press sent to the window, as the app gets it.
    private func press(_ keyCode: UInt16, _ modifiers: NSEvent.ModifierFlags = [], in window: NSWindow) throws {
        let characters: [UInt16: String] = [backspace: "\u{7F}", returnKey: "\r", escape: "\u{1B}", space: " ",
                                            up: "\u{F700}", down: "\u{F701}", left: "\u{F702}", right: "\u{F703}"]
        for type in [NSEvent.EventType.keyDown, .keyUp] {
            let event = try XCTUnwrap(NSEvent.keyEvent(
                with: type, location: .zero, modifierFlags: modifiers, timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, characters: characters[keyCode] ?? "",
                charactersIgnoringModifiers: characters[keyCode] ?? "", isARepeat: false, keyCode: keyCode))
            window.sendEvent(event)
        }
    }

    private func goToSidebar(_ window: NSWindow) {
        XCTAssertTrue(driver.sendKeyEquivalent(characters: "s", modifierFlags: [.control, .command], keyCode: 1, in: window))
    }

    func testTheKeysActOnTheMarkedRow() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser, workspace = browser.workspace, sidebar = browser.rootView.sidebar
        let keyboard = sidebar.keyboard
        let favorite = try await openTabAndWait(fixtureURL("/page-a"))
        workspace.addToFavorites(favorite.id)
        let folder = workspace.newFolder(in: browser.currentSpace, name: "Trips")
        let first = try await openTabAndWait(fixtureURL("/page-b"))
        let second = try await openTabAndWait(fixtureURL("/page-c"))
        XCTAssertFalse(keyboard.isFocused)
        XCTAssertNil(driver.findView(identifier: "aere.sidebarFocusMark", in: window))

        // ⌃⌘S: the mark is on the selected tab. The arrows walk through everything, from the tiles to the dots.
        goToSidebar(window)
        XCTAssertTrue(keyboard.isFocused)
        XCTAssertEqual(keyboard.target, .item(second.id))
        let mark = try XCTUnwrap(driver.findView(identifier: "aere.sidebarFocusMark", in: window))
        XCTAssertTrue(mark.superview === sidebar.row(for: second.id))
        saveSnapshot(window: window, "sidebar-keyboard")
        var walked: [SidebarMenuTarget] = []
        for _ in 0..<3 { try press(up, in: window); walked.append(try XCTUnwrap(keyboard.target)) }
        XCTAssertEqual(walked, [.item(folder.id), .item(favorite.id), .item(favorite.id)], "up from the last row opened, at the top of Today")
        try press(down, in: window)
        XCTAssertEqual(keyboard.target, .item(folder.id))
        XCTAssertEqual(browser.selectedItemID, second.id, "Moving the mark opens nothing")

        // ← and → fold and unfold, Space too.
        XCTAssertTrue(folder.isExpanded)
        try press(left, in: window)
        XCTAssertFalse(folder.isExpanded)
        try press(left, in: window)
        XCTAssertFalse(folder.isExpanded)
        try press(right, in: window)
        XCTAssertTrue(folder.isExpanded)

        // Return renames in place, and the keyboard comes back to the row.
        try press(returnKey, in: window)
        let field = try textField(SidebarRowRename.fieldIdentifier, in: window)
        driver.typeText("Journeys", into: field)
        XCTAssertTrue(driver.performTextCommand(#selector(NSResponder.insertNewline(_:)), in: field))
        XCTAssertEqual(folder.title, "Journeys")
        let back = await waitUntil { keyboard.isFocused }
        XCTAssertTrue(back)
        XCTAssertEqual(keyboard.target, .item(folder.id))

        // ⌫ deletes with Undo; the mark goes to the next row and the keyboard stays.
        try press(backspace, in: window)
        XCTAssertNil(workspace.items[folder.id])
        let toast = try XCTUnwrap(browser.undoToasts.last)
        XCTAssertEqual(toast.message, "Deleted “Journeys”")
        XCTAssertEqual(keyboard.target, .item(second.id))
        XCTAssertTrue(keyboard.isFocused)
        toast.onUndo?()
        let undone = await waitUntil { workspace.items[folder.id] != nil }
        XCTAssertTrue(undone)

        // ⌫ on the tab in front closes it: the next page shows, the keyboard is still here. ⇧⌘T brings it back.
        XCTAssertEqual(browser.selectedItemID, second.id)
        try press(backspace, in: window)
        XCTAssertNil(workspace.items[second.id])
        XCTAssertEqual(browser.selectedItemID, first.id)
        XCTAssertTrue(keyboard.isFocused)
        XCTAssertEqual(keyboard.target, .item(first.id))

        // Esc: back to the page.
        try press(escape, in: window)
        XCTAssertFalse(keyboard.isFocused)
        XCTAssertNil(driver.findView(identifier: "aere.sidebarFocusMark", in: window))
        XCTAssertTrue((window.firstResponder as? NSView)?.isDescendant(of: try XCTUnwrap(first.contentView)) == true)

        // ⌘↓ opens what is marked, and its page has the keyboard.
        goToSidebar(window)
        try press(up, in: window)
        try press(up, in: window)
        XCTAssertEqual(keyboard.target, .item(favorite.id))
        try press(down, .command, in: window)
        XCTAssertEqual(browser.selectedItemID, favorite.id)
        XCTAssertFalse(keyboard.isFocused)

        // A click on a folder with the keyboard here: the mark goes to it.
        goToSidebar(window)
        let row = try XCTUnwrap(sidebar.row(for: folder.id))
        driver.clickInWindow(at: row.convert(NSPoint(x: 70, y: row.bounds.midY), to: nil), in: window, clickCount: 1)
        XCTAssertEqual(keyboard.target, .item(folder.id))
        XCTAssertTrue(mark.superview === row)

        // The dots: ⌫ on the only Space does nothing.
        for _ in 0..<4 { try press(down, in: window) }
        XCTAssertEqual(keyboard.target, .space(browser.currentSpaceID))
        try press(backspace, in: window)
        XCTAssertEqual(workspace.visibleSpaces.count, 1)
    }

    func testAHiddenSidebarComesOutAndStaysWhileItHasTheKeyboard() async throws {
        let browser = try browser, window = try XCTUnwrap(browser.window)
        _ = try await openTabAndWait(fixtureURL("/page-a"))
        let root = browser.rootView
        root.setSidebarCollapsed(true, animated: false)
        goToSidebar(window)
        XCTAssertTrue(root.isSidebarRevealed)
        XCTAssertTrue(root.sidebar.keyboard.isFocused)
        XCTAssertFalse(root.floating.isHidePending)
        try press(escape, in: window)
        let leaves = await waitUntil { root.floating.isHidePending || !root.isSidebarRevealed }
        XCTAssertTrue(leaves)
    }

    /// The one that must never happen: ⌫ meant for text takes something out of the sidebar.
    func testBackspaceWhileTypingNeverDeletes() async throws {
        let browser = try browser, window = try XCTUnwrap(browser.window)
        let workspace = browser.workspace, sidebar = browser.rootView.sidebar
        let folder = workspace.newFolder(in: browser.currentSpace, name: "Trips")
        let pinned = try await openTabAndWait(fixtureURL("/page-b"))
        workspace.pin(pinned.id)
        let tab = try await openTabAndWait(fixtureURL("/page-a"))
        let note = try XCTUnwrap(workspace.newNote(in: browser.currentSpace))
        let easel = workspace.newEasel(in: browser.currentSpace)
        let all = Set(workspace.items.keys)

        func pressEverything(_ place: String) throws {
            XCTAssertFalse(sidebar.keyboard.isFocused, place)
            for _ in 0..<3 {
                try press(backspace, in: window)
                try press(backspace, .command, in: window)
            }
            XCTAssertEqual(Set(workspace.items.keys), all, "⌫ in \(place) took something away")
            XCTAssertTrue(browser.undoToasts.isEmpty, place)
            XCTAssertNil(driver.findView(identifier: "aere.sidebarFocusMark", in: window), place)
        }
        func click(_ id: UUID) throws {
            window.layoutIfNeeded()
            let row = try XCTUnwrap(sidebar.row(for: id))
            driver.clickInWindow(at: row.convert(NSPoint(x: 70, y: row.bounds.midY), to: nil), in: window, clickCount: 1)
        }

        // A click on a tab's row shows the page, and the page has the keys.
        try click(tab.id)
        XCTAssertEqual(browser.selectedItemID, tab.id)
        try pressEverything("a page after a click on its row")
        _ = try await evaluateJavaScript("""
            document.body.innerHTML = '<input id="f" value="hello">'; document.getElementById('f').focus(); 1
            """, in: webView(of: tab))
        try pressEverything("a form field")
        try click(folder.id)
        try pressEverything("a page after a click on a folder")
        try click(note.id)
        XCTAssertTrue(window.firstResponder is NSTextView, "The note's text has the keyboard")
        try pressEverything("a note")
        try click(easel.id)
        try pressEverything("a Sketchbook")
        browser.beginRenaming(folder.id)
        XCTAssertTrue(SidebarRowRename.isTyping(in: window))
        try pressEverything("a name being typed")
        let field = try textField(SidebarRowRename.fieldIdentifier, in: window)
        XCTAssertTrue(driver.performTextCommand(#selector(NSResponder.cancelOperation(_:)), in: field))
        XCTAssertEqual(folder.title, "Trips")
    }

    /// The right-click menu and ⌫ do the same; a Space asks first.
    func testBackspaceOnASpaceAsks() async throws {
        let browser = try browser, window = try XCTUnwrap(browser.window)
        let workspace = browser.workspace
        let work = try workspace.createSpace(name: "Work", theme: .blue)
        workspace.newFolder(in: work, containing: nil, name: "Trips")
        browser.rootView.sidebar.keyboard.focus(on: .space(work.id))
        XCTAssertEqual(browser.rootView.sidebar.keyboard.target, .space(work.id))
        try press(backspace, in: window)
        XCTAssertNotNil(workspace.space(work.id))
        XCTAssertTrue(browser.rootView.overlay?.card is SpaceDeleteCard)
        browser.dismissOverlay()
        XCTAssertNotNil(workspace.space(work.id))
    }
}
