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

    /// ⌫ again and again empties the Space and stops there: the mark never goes on to the Space's dot by itself.
    func testBackspaceUntilEmptyKeepsTheSpace() async throws {
        let browser = try browser, window = try XCTUnwrap(browser.window)
        let workspace = browser.workspace, keyboard = browser.rootView.sidebar.keyboard
        let space = try workspace.createSpace(name: "Work", theme: .blue)
        browser.switchToSpace(space.id)
        workspace.newFolder(in: space, containing: nil, name: "Trips")
        for page in ["/page-a", "/page-b"] { _ = try await openTabAndWait(fixtureURL(page)) }
        goToSidebar(window)
        XCTAssertTrue(keyboard.isFocused)
        for left in [2, 1, 0] {
            try press(backspace, in: window)
            XCTAssertEqual(workspace.items.values.filter { $0.spaceID == space.id }.count, left)
        }
        XCTAssertNil(keyboard.target)
        XCTAssertNil(driver.findView(identifier: "aere.sidebarFocusMark", in: window))
        for _ in 0..<2 { try press(backspace, in: window) }
        XCTAssertNotNil(workspace.space(space.id), "The Space is still there")
        XCTAssertNil(browser.rootView.overlay, "Nor is it asked about")

        // An arrow key goes to the dot; ⌫ there asks, for an empty Space too.
        try press(down, in: window)
        XCTAssertEqual(keyboard.target, .space(space.id))
        try press(backspace, in: window)
        XCTAssertNotNil(workspace.space(space.id))
        XCTAssertTrue(browser.rootView.overlay?.card is SpaceDeleteCard)
        browser.dismissOverlay()
        XCTAssertFalse(keyboard.isFocused, "Nothing is in front; the sidebar doesn't keep the keyboard")
    }

    /// Esc, ⌃⌘S again and a click on its row give a Sketchbook the keyboard; with nothing in front nobody has it.
    func testLeavingTheSidebarForASketchbookOrNothing() async throws {
        let browser = try browser, window = try XCTUnwrap(browser.window)
        let workspace = browser.workspace, sidebar = browser.rootView.sidebar, keyboard = sidebar.keyboard
        let easel = workspace.newEasel(in: browser.currentSpace)
        browser.selectTab(id: easel.id)
        let canvas = browser.easelCanvas(for: easel.id)
        let leave: [(String, () throws -> Void)] = [
            ("Esc", { try self.press(self.escape, in: window) }),
            ("⌃⌘S", { self.goToSidebar(window) }),
            ("a click on its row", {
                let row = try XCTUnwrap(sidebar.row(for: easel.id))
                self.driver.clickInWindow(at: row.convert(NSPoint(x: 70, y: row.bounds.midY), to: nil), in: window, clickCount: 1)
            }),
        ]
        for (how, go) in leave {
            goToSidebar(window)
            XCTAssertEqual(keyboard.target, .item(easel.id), how)
            try go()
            XCTAssertFalse(keyboard.isFocused, how)
            XCTAssertTrue(window.firstResponder === canvas, how)
            try press(backspace, in: window)
            XCTAssertNotNil(workspace.items[easel.id], "⌫ after \(how) is for the drawing")
        }

        let empty = try workspace.createSpace(name: "Empty", theme: .blue)
        browser.switchToSpace(empty.id)
        for (how, go) in leave.prefix(2) {
            goToSidebar(window)
            XCTAssertTrue(keyboard.isFocused, how)
            XCTAssertEqual(keyboard.target, .space(empty.id), "\(how): the person came here, so something is marked")
            try go()
            XCTAssertFalse(keyboard.isFocused, how)
            try press(backspace, in: window)
            XCTAssertNotNil(workspace.space(empty.id))
            XCTAssertNil(browser.rootView.overlay, how)
        }
    }

    /// The agent chat in front without a box to type in (Agents are off): nobody has the keyboard.
    func testLeavingTheSidebarForAChatThatTakesNoKeys() async throws {
        let browser = try browser, window = try XCTUnwrap(browser.window), keyboard = browser.rootView.sidebar.keyboard
        let tab = try await openTabAndWait(fixtureURL("/page-a"))
        let agentsWereOn = AereSettings.shared.agentsEnabled
        AereSettings.shared.setAgentsEnabled(false)
        defer { AereSettings.shared.setAgentsEnabled(agentsWereOn) }
        browser.openAgentPane(animated: false)
        browser.showAgentChatTab()
        XCTAssertTrue(browser.isShowingAgentChat)
        XCTAssertNotNil(driver.findView(identifier: "aere.agentPane.unavailable", in: window))
        for leave in [{ try self.press(self.escape, in: window) }, { self.goToSidebar(window) }] as [() throws -> Void] {
            goToSidebar(window)
            XCTAssertTrue(keyboard.isFocused)
            try leave()
            XCTAssertFalse(keyboard.isFocused)
            try press(backspace, in: window)
            XCTAssertNotNil(browser.workspace.items[tab.id])
        }
    }

    /// Go to Sidebar starts at the selected tab, also when the mark was elsewhere the last time.
    func testTheMarkStartsAtTheSelectedTab() async throws {
        let browser = try browser, window = try XCTUnwrap(browser.window), keyboard = browser.rootView.sidebar.keyboard
        let first = try await openTabAndWait(fixtureURL("/page-a")), second = try await openTabAndWait(fixtureURL("/page-b"))
        goToSidebar(window)
        try press(down, in: window)
        XCTAssertEqual(keyboard.target, .item(first.id))
        try press(escape, in: window)
        goToSidebar(window)
        XCTAssertEqual(keyboard.target, .item(second.id), "The tab in front, not the row marked before")
        try press(down, in: window)
        try press(escape, in: window)
        browser.selectTab(id: first.id)
        browser.selectTab(id: second.id)
        goToSidebar(window)
        XCTAssertEqual(keyboard.target, .item(second.id), "Away and back again")
        try press(escape, in: window)
        let third = try await openTabAndWait(fixtureURL("/page-c"))
        goToSidebar(window)
        XCTAssertEqual(keyboard.target, .item(third.id))
    }

    /// Only Go to Sidebar lets the keyboard in. AppKit picks the next view of the Tab order by itself when a window opens or the
    /// focused view goes (Keyboard navigation on): never this one.
    func testAppKitNeverPicksTheSidebar() async throws {
        let browser = try browser, window = try XCTUnwrap(browser.window)
        _ = try await openTabAndWait(fixtureURL("/page-a"))
        let keyboard = browser.rootView.sidebar.keyboard
        XCTAssertFalse(keyboard.canBecomeKeyView)
        XCTAssertFalse(keyboard.acceptsFirstResponder)
        window.makeFirstResponder(keyboard)
        XCTAssertFalse(keyboard.isFocused)
        goToSidebar(window)
        XCTAssertTrue(keyboard.isFocused)
    }
}
