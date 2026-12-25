@testable import Aere_Browser
import AppKit
import Foundation
import XCTest

/// (M14 integration) Notes in the one shared closed-items stack: ⌘W closes a note like a tab or an Easel and pushes
/// exactly one entry; ⇧⌘T brings back the most recently closed item of ANY kind in close order (a Today note comes
/// back from the archive with its text, a Pinned note is selected again); an entry that can't come back is skipped;
/// and the page-only keys, menu items and commands stay quiet on a note through the same rule as on an Easel
/// (`BrowserWindowController.hasNoPageSelected`, `PageMenuModel`).
@MainActor
extension NotesE2ETests {
    private func key(_ characters: String, _ flags: NSEvent.ModifierFlags = .command, in window: NSWindow) {
        XCTAssertTrue(driver.sendKeyEquivalent(characters: characters, modifierFlags: flags, in: window),
                      "\(flags) \(characters) was handled")
    }

    private func newNote(typing text: String, in browser: BrowserWindowController, window: NSWindow) throws -> UUID {
        let id = try XCTUnwrap(browser.newNote())
        driver.typeKeys(text, in: window)
        browser.flushNoteEdits()
        XCTAssertEqual(browser.workspace.noteDocument(id).plainText, text)
        return id
    }

    private func newEasel(in window: NSWindow, browser: BrowserWindowController) throws -> (id: UUID, canvas: EaselCanvasView) {
        XCTAssertTrue(driver.pressElement(identifier: "aere.newEaselButton", in: window))
        window.layoutIfNeeded()
        let id = try XCTUnwrap(browser.selectedEaselID)
        return (id, try XCTUnwrap(driver.findView(identifier: "aere.easelCanvas", in: window) as? EaselCanvasView))
    }

    /// Delete Note with an edit not saved yet: Undo, and then ⇧⌘T, give back the note with every word. Once the time is over
    /// nothing of it is left, and neither of them can bring it back.
    func testDeletedNoteComesBackWithUndoAndIsGoneAfterIt() async throws {
        let window = relaunchSession(storageID: UUID(), arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        let workspace = browser.workspace
        let tab = try await openTabAndWait(fixtureURL("/page-a"))
        let id = try newNote(typing: "Pack the charger", in: browser, window: window)
        driver.typeKeys(" and socks", in: window)
        try chooseMenuItem("aere.menu.deleteNote", for: .item(id), in: browser)
        XCTAssertNil(workspace.items[id])
        XCTAssertEqual(browser.selectedItemID, tab.id)
        XCTAssertEqual(browser.undoToasts.map(\.message), ["Deleted “Pack the charger and socks”"])
        let found = await browser.searchNotes("charger")
        XCTAssertTrue(found.isEmpty, "Search doesn't find what was deleted")

        XCTAssertTrue(driver.pressElement(identifier: "aere.undoToast.undo", in: window))
        let undone = await waitUntil { browser.selectedNoteID == id }
        XCTAssertTrue(undone, "It was in front, so it is again")
        XCTAssertEqual(workspace.noteDocument(id).plainText, "Pack the charger and socks")
        XCTAssertEqual(workspace.todayItems(in: browser.currentSpace).map(\.id), [id, tab.id], "in its old place")

        try chooseMenuItem("aere.menu.deleteNote", for: .item(id), in: browser)
        key("t", [.command, .shift], in: window)
        await browser.waitForReopens()
        XCTAssertEqual(browser.selectedNoteID, id)
        XCTAssertTrue(browser.undoToasts.isEmpty, "Its notice went")

        try chooseMenuItem("aere.menu.deleteNote", for: .item(id), in: browser)
        let toast = try XCTUnwrap(browser.undoToasts.last)
        workspace.deletions.finish(id)
        let store = try XCTUnwrap(app.store)
        let gone = await waitUntilAsync { await store.storedNotes().isEmpty }
        XCTAssertTrue(gone)
        toast.onUndo?()
        let told = await waitUntil { browser.rootView.pageNotice.message == "Already deleted" }
        XCTAssertTrue(told)
        key("t", [.command, .shift], in: window)
        await browser.waitForReopens()
        XCTAssertNil(workspace.items[id])
    }

    /// [testCommandWOnANotePushesExactlyOneEntry] 
    /// [testMixedSequenceComesBackInCloseOrder] 
    /// [testANoteDeletedFromTheArchiveIsSkipped] 
    func testClosedItemsStackPushesOrdersAndSkipsDeletedNotes() async throws {
        try scenario("NotesClosedItemsE2ETests.testCommandWOnANotePushesExactlyOneEntry") {
            let window = relaunchSession(storageID: UUID(), arguments: ["-AppleInterfaceStyle", "Light"])
            let browser = try browser
            let workspace = try XCTUnwrap(app.workspace)
            let today = try newNote(typing: "today", in: browser, window: window)
            key("w", in: window)
            XCTAssertNil(workspace.items[today], "A Today note is archived by ⌘W")
            XCTAssertEqual(browser.closedItems.items, [.archivedNote(id: today)])

            let pinned = try newNote(typing: "pinned", in: browser, window: window)
            workspace.pin(pinned)
            browser.selectTab(id: pinned)
            key("w", in: window)
            XCTAssertNotNil(workspace.items[pinned], "A pinned note's row stays")
            XCTAssertNil(browser.selectedNoteID)
            XCTAssertEqual(browser.closedItems.items, [.archivedNote(id: today), .pinnedNote(id: pinned)])
            // The row's × / Close routes through the same function, so a second close of the same note adds one more.
            browser.selectTab(id: pinned)
            browser.closeTab(id: pinned)
            XCTAssertEqual(browser.closedItems.count, 3)
        }

        try await scenario("NotesClosedItemsE2ETests.testMixedSequenceComesBackInCloseOrder") {
            let window = relaunchSession(storageID: UUID(), arguments: ["-AppleInterfaceStyle", "Light"])
            let browser = try browser
            let workspace = try XCTUnwrap(app.workspace)
            let a = try await openTabAndWait(fixtureURL("/page-a"))
            let b = try await openTabAndWait(fixtureURL("/page-b"))
            let note = try newNote(typing: "keep this text", in: browser, window: window)
            let (easel, canvas) = try newEasel(in: window, browser: browser)
            for n in 0..<3 {
                canvas.addStroke([CGPoint(x: 30, y: 60 + CGFloat(n) * 20), CGPoint(x: 120, y: 80), CGPoint(x: 200, y: 60)])
            }
            let drawn = canvas.document
            let pinned = try newNote(typing: "pinned text", in: browser, window: window)
            workspace.pin(pinned)

            // Close order: tab A, Today note N, Today Easel E, Pinned note P, tab B.
            browser.selectTab(id: a.id); key("w", in: window)
            browser.selectTab(id: note); key("w", in: window)
            browser.selectTab(id: easel); key("w", in: window)
            browser.selectTab(id: pinned); key("w", in: window)
            browser.selectTab(id: b.id); key("w", in: window)
            XCTAssertEqual(browser.closedItems.count, 5)
            XCTAssertNil(workspace.items[note])
            XCTAssertNil(workspace.items[easel])
            XCTAssertNotNil(workspace.items[pinned])

            // 1: B.
            key("t", [.command, .shift], in: window)
            await browser.waitForReopens()
            let gotB = await waitUntil(timeout: 5) { browser.selectedItemID.flatMap { workspace.items[$0]?.url?.path } == "/page-b" || browser.selectedTab?.state.url?.path == "/page-b" }
            XCTAssertTrue(gotB, "B first")
            // 2: the pinned note is selected again.
            key("t", [.command, .shift], in: window)
            await browser.waitForReopens()
            XCTAssertEqual(browser.selectedNoteID, pinned)
            // 3: the Easel with its drawing.
            key("t", [.command, .shift], in: window)
            await browser.waitForReopens()
            XCTAssertEqual(browser.selectedEaselID, easel)
            window.layoutIfNeeded()
            let restored = try XCTUnwrap(driver.findView(identifier: "aere.easelCanvas", in: window) as? EaselCanvasView)
            XCTAssertEqual(restored.document.strokes.map(\.points), drawn.strokes.map(\.points))
            // 4: the Today note with its text.
            key("t", [.command, .shift], in: window)
            await browser.waitForReopens()
            XCTAssertEqual(browser.selectedNoteID, note)
            XCTAssertEqual(workspace.noteDocument(note).plainText, "keep this text")
            // 5: tab A.
            key("t", [.command, .shift], in: window)
            await browser.waitForReopens()
            let gotA = await waitUntil(timeout: 5) { workspace.items.values.contains { $0.kind == .tab && ($0.url?.path == "/page-a" || $0.tab?.state.url?.path == "/page-a") } }
            XCTAssertTrue(gotA, "A last")
            XCTAssertTrue(browser.closedItems.isEmpty)
        }

        try await scenario("NotesClosedItemsE2ETests.testANoteDeletedFromTheArchiveIsSkipped") {
            let window = relaunchSession(storageID: UUID(), arguments: ["-AppleInterfaceStyle", "Light"])
            let browser = try browser
            let workspace = try XCTUnwrap(app.workspace)
            let first = try newNote(typing: "first", in: browser, window: window)
            let pinned = try newNote(typing: "second", in: browser, window: window)
            workspace.pin(pinned)
            let doomed = try newNote(typing: "doomed", in: browser, window: window)
            browser.selectTab(id: first); key("w", in: window)
            browser.selectTab(id: pinned); key("w", in: window)
            browser.selectTab(id: doomed); key("w", in: window)
            XCTAssertEqual(browser.closedItems.count, 3)
            // The drawer is cleared: both archived notes are gone for good.
            await workspace.deleteEverythingPutAway(in: browser.currentSpace.profileID)
            let cleared = await waitUntilAsync(timeout: 5) { await workspace.archivedTabs(for: browser.currentSpace.profileID).isEmpty }
            XCTAssertTrue(cleared)
            key("t", [.command, .shift], in: window)
            await browser.waitForReopens()
            XCTAssertEqual(browser.selectedNoteID, pinned, "The stale note was skipped; the pinned one before it came back")
            XCTAssertNil(workspace.items[doomed])
            XCTAssertNil(workspace.items[first])
            XCTAssertEqual(browser.closedItems.items, [.archivedNote(id: first)], "Only the older (also stale) entry is left")
        }

    }

    /// Every page-only key, menu item and command, and the zoom keys, leave a note as it is: no beep, card, notice, Find bar,
    /// new or lost item. (The one test of this for notes; it took in the same checks of the Smoke, Adversarial and QA files.)
    func testPageOnlyKeysMenuItemsAndCommandsAreQuietOnANoteLikeOnAnEasel() async throws {
        let window = relaunchSession(storageID: UUID(), arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        _ = try await openTabAndWait(fixtureURL("/page-a"))
        XCTAssertTrue(PageMenuModel.shared.pageActionsEnabled)
        let note = try newNote(typing: "x", in: browser, window: window)
        XCTAssertTrue(browser.hasNoPageSelected)
        XCTAssertFalse(PageMenuModel.shared.pageActionsEnabled, "The same model as for a Sketchbook")
        if let enabled = PageMenuModel.shared.menuItemIsEnabled("Reload Page") { XCTAssertFalse(enabled) }
        XCTAssertFalse(NotesMenuModel.shared.isIncognito)

        let beeps = AereSound.silencedBeeps
        let items = browser.workspace.items.count, today = browser.workspace.todayItems(in: browser.currentSpace).map(\.id)
        let bindings = AereSettings.shared.shortcuts
        var count = 0
        for shortcut in BrowserShortcut.all where shortcut.actsOnSelectedPage {
            for combo in bindings.combos(for: shortcut) where combo.key.count == 1 {
                let before = browser.ignoredPageRequests
                XCTAssertTrue(driver.sendKeyEquivalent(characters: combo.key, modifierFlags: combo.modifiers.eventFlags, in: window))
                XCTAssertEqual(browser.ignoredPageRequests, before + 1, "\(shortcut.title) did nothing on a note")
                count += 1
            }
        }
        XCTAssertGreaterThanOrEqual(count, 12)
        for command in AppCommand.selectedPageCommands {
            XCTAssertFalse(browser.availableCommands.contains(command), command.menuTitle)
            let before = browser.ignoredPageRequests
            browser.run(command)
            XCTAssertEqual(browser.ignoredPageRequests, before + 1)
        }
        // Asked for directly too (also those without a key), and zoom, which is about a page or an Easel.
        let zoom: [BrowserShortcut] = [.zoomIn, .zoomOut, .zoomReset]
        for shortcut in BrowserShortcut.all.filter({ $0.actsOnSelectedPage }) + zoom {
            XCTAssertTrue(browser.perform(shortcut), "\(shortcut.title) is swallowed")
            XCTAssertEqual(browser.selectedNoteID, note, "\(shortcut.title) leaves the note selected")
        }
        for combo in zoom.flatMap({ bindings.combos(for: $0) }) {
            driver.sendKeyEquivalent(characters: combo.key, modifierFlags: combo.modifiers.eventFlags, in: window)
        }
        XCTAssertEqual(AereSound.silencedBeeps, beeps, "No beep")
        XCTAssertNil(browser.rootView.overlay, "No card opened")
        XCTAssertNil(commandBarPanel())
        XCTAssertFalse(browser.commandBar.isVisible)
        XCTAssertTrue(driver.findView(identifier: "aere.pageNotice", in: window)?.isHidden ?? true, "A quiet no-op, no notice")
        XCTAssertNil(driver.findView(identifier: "aere.findBar", in: window), "Find (a page tool) doesn't open on a note")
        XCTAssertEqual(browser.refusedNoteRequests, 0)
        XCTAssertEqual(browser.workspace.items.count, items)
        XCTAssertEqual(browser.workspace.todayItems(in: browser.currentSpace).map(\.id), today, "No tab appeared or went")
        XCTAssertEqual(browser.noteEditor(for: note).textView.string, "x")
        XCTAssertFalse(PageMenuModel.shared.pageActionsEnabled)
        XCTAssertEqual(browser.selectedNoteID, note)
        // Back on a tab the page items are enabled again.
        let tab = try XCTUnwrap(browser.workspace.todayItems(in: browser.currentSpace).first { $0.kind == .tab })
        browser.selectTab(id: tab.id)
        XCTAssertTrue(PageMenuModel.shared.pageActionsEnabled)
    }
}
