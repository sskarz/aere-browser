@testable import Aere_Browser
import AppKit
import Foundation
import XCTest

/// Space icons (2026-12-10). User story: I make a Space, give it an emoji; later I change it to a symbol from the
/// editor's grid; I see it in the dots under the sidebar, in the Command Bar's "Switch to Space" row and in the
/// next Space's swipe preview; I quit and reopen and it is still there; I clear it and the dot is back. A typed
/// "icon" that is not one emoji is refused.
@MainActor
final class SpaceIconsE2ETests: AereE2ETestCase {
    private func dot(_ name: String, in window: NSWindow) throws -> SpaceDotButton {
        try XCTUnwrap(driver.findView(identifier: "aere.spaceButton.\(name)", in: window) as? SpaceDotButton, "dot \(name)")
    }

    private func bitmap(of view: NSView) throws -> Data {
        let rep = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: rep)
        return try XCTUnwrap(rep.representation(using: .png, properties: [:]))
    }

    /// The Command Bar's row for a Space, after typing its name.
    private func spaceRow(named name: String, in browser: BrowserWindowController) async throws -> CommandBarRowView {
        browser.showCommandBar(.newTab)
        try typeInCommandBar(name)
        let panel = try XCTUnwrap(commandBarPanel())
        var found: CommandBarRowView?
        let ok = await waitUntil(timeout: 5) {
            found = (0..<8).compactMap { self.driver.findView(identifier: "aere.commandBarResult.\($0)", in: panel) as? CommandBarRowView }
                .first { $0.suggestion?.kind == .space && $0.suggestion?.title == name }
            return found != nil
        }
        XCTAssertTrue(ok, "Switch to Space row for \(name)")
        return try XCTUnwrap(found)
    }

    /// The whole user story with real presses, including a relaunch.
    func testPickEmojiThenSymbolSeeItEverywhereAndKeepItAfterRelaunch() async throws {
        let storageID = UUID()
        var window = relaunchSession(storageID: storageID, arguments: ["-AppleInterfaceStyle", "Light"])
        var browser = try browser
        var workspace = try workspace
        let home = workspace.spaces[0]
        XCTAssertNil(home.icon)

        // + ▸ New Space, a name and one emoji typed into the field (the Character Viewer types it in real use).
        XCTAssertTrue(driver.pressElement(identifier: "aere.newSpaceButton", in: window))
        XCTAssertTrue(driver.pressElement(identifier: "aere.menu.newSpace", in: window))
        driver.typeText("Garden", into: try textField("aere.spaceNameInput", in: window))
        driver.typeText("🌱", into: try textField("aere.spaceIconEmojiField", in: window))
        XCTAssertTrue(driver.pressElement(identifier: "aere.spaceSaveButton", in: window))
        let garden = try XCTUnwrap(workspace.space(named: "Garden"))
        XCTAssertEqual(garden.icon, "🌱")
        XCTAssertEqual(try dot("Garden", in: window).entry.icon, "🌱", "the dot shows the emoji")
        XCTAssertNil(try dot("Home", in: window).entry.icon, "other Spaces keep their dot")

        // The dot draws something other than the coloured disc.
        browser.switchToSpace(home.id)
        let withEmoji = try bitmap(of: try dot("Garden", in: window))
        XCTAssertTrue(driver.pressElement(identifier: "aere.spaceButton.Home", in: window))

        // Command Bar row (from Home) and the swipe preview (Garden is the next Space).
        let row = try await spaceRow(named: "Garden", in: browser)
        XCTAssertEqual(row.spaceIcon, "🌱", "the Command Bar row shows it")
        browser.commandBar.dismiss()
        browser.spaceSlide.prepareNeighbours()
        let before = try XCTUnwrap(browser.spaceSlide.previewInputs(for: garden)).key
        let inputs = try XCTUnwrap(browser.spaceSlide.previewInputs(for: garden))
        let ghost = browser.spaceSlide.makePreview(for: garden, inputs: inputs).ghost
        XCTAssertEqual(ghost.spaceDots.first { $0.entry.id == garden.id }?.entry.icon, "🌱", "the swipe preview shows it")

        // Edit Space… on the dot's menu opens the unified editor on this Space; a symbol replaces the emoji.
        try chooseMenuItem("aere.menu.editSpace", for: .space(garden.id), in: browser)
        XCTAssertEqual(try textField("aere.spaceIconEmojiField", in: window).stringValue, "🌱")
        XCTAssertTrue(driver.pressElement(identifier: "aere.spaceIcon.sf.leaf", in: window))
        XCTAssertEqual(try textField("aere.spaceIconEmojiField", in: window).stringValue, "", "choosing a symbol empties the field")
        XCTAssertEqual(driver.findView(identifier: "aere.spaceIcon.sf.leaf", in: window)?.accessibilityValue() as? String, "selected")
        saveSnapshot(of: try XCTUnwrap(driver.findView(identifier: "aere.spaceEditorPopover", in: window)), "shell-space-icon-editor")
        XCTAssertTrue(driver.pressElement(identifier: "aere.spaceSaveButton", in: window))
        XCTAssertEqual(garden.icon, "sf:leaf")
        XCTAssertEqual(try dot("Garden", in: window).entry.icon, "sf:leaf")
        saveSnapshot(window: window, "shell-space-icon-dots")
        XCTAssertNotEqual(try bitmap(of: try dot("Garden", in: window)), withEmoji, "a symbol draws differently from the emoji")
        let after = try XCTUnwrap(browser.spaceSlide.previewInputs(for: garden)).key
        XCTAssertNotEqual(before, after, "a prepared preview built before the icon changed is stale")

        // Relaunch with the same storage: the icon is read back.
        window = relaunchSession(storageID: storageID, arguments: ["-AppleInterfaceStyle", "Light"])
        browser = try self.browser
        workspace = try self.workspace
        let loaded = await waitUntil(timeout: 5) { workspace.space(named: "Garden")?.icon == "sf:leaf" }
        XCTAssertTrue(loaded, "icon survives a relaunch")
        XCTAssertEqual(try dot("Garden", in: window).entry.icon, "sf:leaf")
        XCTAssertNil(workspace.space(named: "Home")?.icon)

        // Dot clears it, and that is saved too.
        try chooseMenuItem("aere.menu.editSpace", for: .space(workspace.space(named: "Garden")!.id), in: browser)
        XCTAssertTrue(driver.pressElement(identifier: "aere.spaceIconClear", in: window))
        XCTAssertTrue(driver.pressElement(identifier: "aere.spaceSaveButton", in: window))
        XCTAssertNil(workspace.space(named: "Garden")?.icon)
        XCTAssertNil(try dot("Garden", in: window).entry.icon)
        window = relaunchSession(storageID: storageID, arguments: ["-AppleInterfaceStyle", "Light"])
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertNil(try self.workspace.space(named: "Garden")?.icon, "cleared icon stays cleared")
        _ = browser
    }

    /// Anything that is not one emoji or a known symbol is refused, in the editor and in the model, and a bad stored
    /// value reads as no icon.
    func testHostileIconsAreRefusedAndBadStoredValuesReadAsNone() async throws {
        let storageID = UUID()
        let window = relaunchSession(storageID: storageID, arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        let workspace = try workspace
        let space = workspace.spaces[0]

        // Pure cleaning rules.
        for good in ["😀", "🌱", "❤️", "👨‍👩‍👧", "🇺🇸", "1️⃣", "👍🏽", "sf:house", "  😀  ", "\u{202E}😀"] {
            XCTAssertNotNil(SpaceIcon.clean(good), "accepts \(good.unicodeScalars.map(\.value))")
        }
        XCTAssertEqual(SpaceIcon.clean("\u{202E}😀"), "😀", "direction override dropped, like a name")
        for bad in ["", " ", "a", "ab", "7", "©", "✓", "😀😀", "😀a", "a😀", "\u{200D}", "\u{FE0F}", "sf:nope", "sf:../../x", "sf:",
                    "SF:house", String(repeating: "😀", count: 200), "😀\n😀", "<b>", "\u{0}", "🏳️‍🌈🏳️‍🌈"] {
            XCTAssertNil(SpaceIcon.clean(bad), "refuses \(bad.unicodeScalars.map(\.value).prefix(6))")
        }
        for name in SpaceIcon.symbols {
            XCTAssertNotNil(SpaceIcon.inkPath(for: name), "Ink SVG path for \(name) exists")
            XCTAssertNotNil(SpaceIcon.cgPath(for: name), "CGPath for \(name) builds")
            XCTAssertEqual(SpaceIcon.clean(SpaceIcon.symbolValue(name)), SpaceIcon.symbolValue(name))
        }
        // Legacy SF Symbol names remain accepted for backwards compatibility.
        for legacy in ["hammer", "gamecontroller", "music.note", "cart", "graduationcap"] {
            XCTAssertEqual(SpaceIcon.clean(SpaceIcon.symbolValue(legacy)), SpaceIcon.symbolValue(legacy))
            XCTAssertNotNil(SpaceIcon.inkPath(for: legacy))
        }

        // The editor: two emoji, text, and a huge string all show the error and change nothing.
        for typed in ["😀😀", "hello", String(repeating: "🌱", count: 5000), "<script>"] {
            try chooseMenuItem("aere.menu.editSpace", for: .space(space.id), in: browser)
            driver.typeText(typed, into: try textField("aere.spaceIconEmojiField", in: window))
            XCTAssertTrue(driver.pressElement(identifier: "aere.spaceSaveButton", in: window))
            let error = try XCTUnwrap(driver.findView(identifier: "aere.spaceEditorError", in: window) as? NSTextField)
            XCTAssertFalse(error.isHidden, "\(typed.prefix(8)) refused with a message")
            XCTAssertNotNil(driver.findView(identifier: "aere.spaceEditorPopover", in: window), "the editor stays open")
            XCTAssertNil(space.icon)
            XCTAssertTrue(driver.pressElement(identifier: "aere.spaceCancelButton", in: window))
        }
        XCTAssertFalse(workspace.updateSpaceIcon(space.id, icon: "oops"))
        XCTAssertNil(space.icon)

        // A stored value that is not valid (hand-edited database) is no icon after a relaunch; a valid one stays.
        workspace.store?.setSpaceIcon(spaceID: space.id, icon: "<img src=x>")
        let other = try workspace.createSpace(name: "Other", theme: .green)
        XCTAssertTrue(workspace.updateSpaceIcon(other.id, icon: "sf:book"))
        try await Task.sleep(for: .milliseconds(200))
        _ = relaunchSession(storageID: storageID, arguments: ["-AppleInterfaceStyle", "Light"])
        let restored = try self.workspace
        let ready = await waitUntil(timeout: 5) { restored.space(named: "Other")?.icon == "sf:book" }
        XCTAssertTrue(ready)
        XCTAssertNil(restored.spaces[0].icon, "bad stored value reads as none")
    }

    /// Deleting a Space drops its icon row; moving it to another profile keeps the icon; a private window has no
    /// editor and no menu for it; setting the same icon twice and rapid changes end on the last one.
    func testIconFollowsTheSpaceAndPrivateWindowsHaveNoEditor() async throws {
        let storageID = UUID()
        _ = relaunchSession(storageID: storageID, arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        let workspace = try workspace
        let store = try XCTUnwrap(workspace.store)
        let a = try workspace.createSpace(name: "Alpha", theme: .blue)
        let b = try workspace.createSpace(name: "Bravo", theme: .red)
        XCTAssertTrue(workspace.updateSpaceIcon(a.id, icon: "🚀"))
        XCTAssertTrue(workspace.updateSpaceIcon(b.id, icon: "sf:star"))
        // Rapid changes: the last wins in memory and in the store.
        for symbol in ["house", "book", "leaf", "heart"] { workspace.updateSpaceIcon(b.id, icon: "sf:\(symbol)") }
        workspace.updateSpaceIcon(b.id, icon: "sf:heart")
        var stored = await store.spaceIcons()
        XCTAssertEqual(stored[a.id], "🚀")
        XCTAssertEqual(stored[b.id], "sf:heart")

        // Moving to another profile (same row) keeps it.
        let second = try workspace.createProfile(name: "Work")
        try workspace.updateSpace(a.id, name: "Alpha", theme: .blue, profileID: second.id)
        stored = await store.spaceIcons()
        XCTAssertEqual(workspace.space(a.id)?.icon, "🚀")
        XCTAssertEqual(stored[a.id], "🚀")

        // Deleting drops it.
        try workspace.deleteSpace(b.id)
        stored = await store.spaceIcons()
        XCTAssertNil(stored[b.id])
        XCTAssertNotNil(workspace.space(a.id))

        // A private window: no Space menu, no editor, nothing stored.
        let incognito = AereAppController.shared.openIncognitoWindow()
        XCTAssertNil(incognito.menu(for: .space(incognito.workspace.spaces[0].id)))
        incognito.showSpaceEditor(editing: nil)
        XCTAssertNil(driver.findView(identifier: "aere.spaceEditorPopover", in: try XCTUnwrap(incognito.window)))
        incognito.window?.close()
        _ = browser
    }
}
