//
//  TouchUpsE2ETests.swift
//  Aere BrowserE2ETests
//
//  (Managing things) Manage Touch-ups: every site's Touch-up in one card, turned on and off, edited, deleted with Undo, by
//  mouse, right-click and keys. What a page looks like is read from the page, what is kept from the store.
//

import AppKit
import XCTest
@testable import Aere_Browser

@MainActor
final class TouchUpsE2ETests: AereE2ETestCase {
    private func press(_ characters: String, _ keyCode: UInt16, in window: NSWindow) throws {
        let event = try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber, context: nil, characters: characters, charactersIgnoringModifiers: characters,
            isARepeat: false, keyCode: keyCode))
        window.sendEvent(event)
    }

    func testTheListEditsTurnsOffAndDeletesWithUndo() async throws {
        let browser = try browser, window = try XCTUnwrap(browser.window)
        let workspace = browser.workspace, library = try XCTUnwrap(workspace.boosts)
        let profileID = browser.currentSpace.profileID
        let tab = try await openTabAndWait(fixtureURL("/page-a"))
        let origin = try XCTUnwrap(Workspace.origin(of: tab.state.url))
        let here = library.save(origin: origin, profileID: profileID, css: "body { opacity: 0.5; }", js: "")
        let other = library.save(origin: "https://github.com", profileID: profileID, css: "h1 {}", js: "")
        func opacity() async throws -> String? {
            try await evaluateJavaScript("getComputedStyle(document.body).opacity", in: webView(of: tab)) as? String
        }
        let dimmed = await waitUntilAsync { (try? await opacity()) == "0.5" }
        XCTAssertTrue(dimmed)

        // The Command Bar opens it, with the keyboard on the first row.
        try await runCommand("Manage Touch-ups", in: browser)
        let card = try XCTUnwrap(browser.rootView.overlay?.card as? TouchUpsCard)
        XCTAssertEqual(card.rows.map { TouchUpRowView.name(of: $0.record.origin) }, ["github.com", origin])
        let focused = await waitUntil { window.firstResponder === card.rows[0] }
        XCTAssertTrue(focused)
        XCTAssertNotNil(driver.findView(identifier: "aere.touchUps.focusMark", in: window))
        saveSnapshot(window: window, "touch-ups")

        // The right-click menu follows the rule.
        let menu = try rightClickMenu(on: card.rows[1])
        XCTAssertEqual(ItemMenuRule.problems(in: menu, needs: [.open, .delete]), [], "\(menu.items.map(\.title))")

        // ↓ and Space: off, and the page shows it at once.
        try press("\u{F701}", 125, in: window)
        XCTAssertTrue(window.firstResponder === card.rows[1])
        try press(" ", 49, in: window)
        XCTAssertEqual(library.boosts.first { $0.id == here.id }?.isEnabled, false)
        let plain = await waitUntilAsync { (try? await opacity()) == "1" }
        XCTAssertTrue(plain)
        let kept = await waitUntil { window.firstResponder === card.rows[1] }
        XCTAssertTrue(kept, "The mark stays on its row")
        try press(" ", 49, in: window)
        XCTAssertEqual(library.boosts.first { $0.id == here.id }?.isEnabled, true)
        let again = await waitUntil { window.firstResponder === card.rows[1] }
        XCTAssertTrue(again)

        // ⌫ deletes it, on the page and in the store; Undo brings the same one back.
        try press("\u{7F}", 51, in: window)
        XCTAssertNil(library.boost(origin: origin, profileID: profileID))
        XCTAssertEqual(card.rows.count, 1)
        let gone = await waitUntilAsync { (try? await opacity()) == "1" }
        XCTAssertTrue(gone)
        let toast = try XCTUnwrap(browser.undoToasts.last)
        XCTAssertEqual(toast.message, "Deleted the Touch-up for \(origin)")
        XCTAssertTrue(driver.pressElement(identifier: "aere.undoToast.undo", in: window))
        XCTAssertEqual(library.boost(origin: origin, profileID: profileID)?.id, here.id)
        XCTAssertEqual(library.boost(origin: origin, profileID: profileID)?.css, "body { opacity: 0.5; }")
        XCTAssertEqual(card.rows.count, 2)
        let back = await waitUntilAsync { (try? await opacity()) == "0.5" }
        XCTAssertTrue(back)

        // Return edits; Save goes back to the list.
        let onRow = await waitUntil { (window.firstResponder as? TouchUpRowView)?.record.id == here.id }
        XCTAssertTrue(onRow)
        try press("\r", 36, in: window)
        let editor = try XCTUnwrap(browser.rootView.overlay?.card as? BoostsCard)
        XCTAssertFalse(editor.zapButton.isHidden, "Its site is in front")
        editor.cssBox.text = "body { opacity: 0.25; }"
        XCTAssertTrue(driver.pressElement(identifier: "aere.boostsSaveButton", in: window))
        XCTAssertEqual(library.boost(origin: origin, profileID: profileID)?.css, "body { opacity: 0.25; }")
        let list = try XCTUnwrap(browser.rootView.overlay?.card as? TouchUpsCard)

        // One whose site isn't open is edited and deleted as well.
        XCTAssertTrue(driver.pressElement(identifier: "aere.touchUps.edit.\(other.id.uuidString)", in: window))
        XCTAssertTrue((browser.rootView.overlay?.card as? BoostsCard)?.zapButton.isHidden == true)
        XCTAssertTrue(driver.pressElement(identifier: "aere.boostsDeleteButton", in: window))
        XCTAssertFalse(browser.rootView.overlay?.card === list)
        XCTAssertEqual((browser.rootView.overlay?.card as? TouchUpsCard)?.rows.map(\.record.id), [here.id])
        XCTAssertEqual(browser.undoToasts.last?.message, "Deleted the Touch-up for github.com")
        // A new one for the same site stays when the old one's Undo is pressed.
        let newer = library.save(origin: "https://github.com", profileID: profileID, css: "h2 {}", js: "")
        browser.undoToasts.last?.onUndo?()
        XCTAssertEqual(library.boost(origin: "https://github.com", profileID: profileID), newer)
    }

    func testTheSitesOwnCardOpensTheList() async throws {
        let browser = try browser, window = try XCTUnwrap(browser.window)
        _ = try await openTabAndWait(fixtureURL("/page-a"))
        browser.run(.boosts)
        XCTAssertTrue(driver.pressElement(identifier: "aere.boostsAllButton", in: window))
        let card = try XCTUnwrap(browser.rootView.overlay?.card as? TouchUpsCard)
        XCTAssertTrue(card.rows.isEmpty, "Nothing typed: nothing made")
        XCTAssertEqual(driver.findView(identifier: "aere.touchUps.empty", in: window)?.isHidden, false)
        XCTAssertTrue(driver.pressElement(identifier: "aere.touchUps.done", in: window))
        XCTAssertNil(browser.rootView.overlay)

        // What was typed and not saved yet is kept on the way to the list.
        browser.run(.boosts)
        let editor = try XCTUnwrap(browser.rootView.overlay?.card as? BoostsCard)
        editor.cssBox.text = "h1 { color: red; }"
        XCTAssertTrue(driver.pressElement(identifier: "aere.boostsAllButton", in: window))
        XCTAssertEqual((browser.rootView.overlay?.card as? TouchUpsCard)?.rows.map(\.record.css), ["h1 { color: red; }"])
        browser.dismissOverlay()

        // Only what was typed in the card: one deleted elsewhere while it was open, untouched here, stays deleted.
        browser.run(.boosts)
        let library: BoostLibrary = browser.workspace.boosts
        let record = try XCTUnwrap(library.boosts.first { $0.css == "h1 { color: red; }" })
        library.delete(record.id)
        XCTAssertTrue(driver.pressElement(identifier: "aere.boostsAllButton", in: window))
        XCTAssertEqual((browser.rootView.overlay?.card as? TouchUpsCard)?.rows.isEmpty, true)
        XCTAssertNil(library.boost(origin: record.origin, profileID: record.profileID))

        // Typed in one box, deleted elsewhere: the other box's old text doesn't come back with it.
        library.save(origin: record.origin, profileID: record.profileID, css: "h1 { color: red; }", js: "let old = 1")
        browser.dismissOverlay()
        browser.run(.boosts)
        let open = try XCTUnwrap(browser.rootView.overlay?.card as? BoostsCard)
        open.cssBox.text = "h1 { color: blue; }"
        library.delete(try XCTUnwrap(library.boost(origin: record.origin, profileID: record.profileID)).id)
        XCTAssertTrue(driver.pressElement(identifier: "aere.boostsAllButton", in: window))
        let saved = library.boost(origin: record.origin, profileID: record.profileID)
        XCTAssertEqual(saved?.css, "h1 { color: blue; }")
        XCTAssertEqual(saved?.js, "")

        // Save merges the same way: switched off elsewhere stays off, unless the switch was pressed in this card.
        for flips in [false, true] {
            library.save(origin: record.origin, profileID: record.profileID, css: "h1 { color: red; }", js: "")
            browser.dismissOverlay()
            browser.run(.boosts)
            let card = try XCTUnwrap(browser.rootView.overlay?.card as? BoostsCard)
            card.cssBox.text = "h1 { color: green; }"
            // The switch is stored as it is pressed; then it is switched on elsewhere, so the two differ when Save comes.
            if flips { XCTAssertTrue(driver.pressElement(identifier: "aere.boostsToggle", in: window)) }
            library.save(origin: record.origin, profileID: record.profileID, css: "h1 { color: red; }", js: "let new = 1", isEnabled: flips)
            XCTAssertTrue(driver.pressElement(identifier: "aere.boostsSaveButton", in: window))
            let merged = library.boost(origin: record.origin, profileID: record.profileID)
            XCTAssertEqual(merged?.css, "h1 { color: green; }")
            XCTAssertEqual(merged?.js, "let new = 1")
            XCTAssertEqual(merged?.isEnabled, false, flips ? "Pressed here: the card's" : "Not pressed here: the stored one")
        }

        // Zap leaves a Touch-up that is off, off.
        library.save(origin: record.origin, profileID: record.profileID, css: "h1 { color: red; }", js: "", isEnabled: false)
        XCTAssertFalse(library.addZapRule("#ad", origin: record.origin, profileID: record.profileID).isEnabled)
    }

    /// Deleted and not undone: gone from the store, also after a relaunch.
    func testADeletedTouchUpStaysDeleted() async throws {
        let storageID = UUID()
        relaunchSession(storageID: storageID)
        var browser = try self.browser
        let profileID = browser.currentSpace.profileID
        let gone = browser.workspace.boosts.save(origin: "https://example.com", profileID: profileID, css: "a {}", js: "")
        let kept = browser.workspace.boosts.save(origin: "https://example.org", profileID: profileID, css: "b {}", js: "")
        browser.run(.touchUps)
        let window = try XCTUnwrap(browser.window)
        XCTAssertTrue(driver.pressElement(identifier: "aere.touchUps.delete.\(gone.id.uuidString)", in: window))
        relaunchSession(storageID: storageID)
        browser = try self.browser
        XCTAssertEqual(browser.workspace.boosts.boosts.map(\.id), [kept.id])
    }
}
