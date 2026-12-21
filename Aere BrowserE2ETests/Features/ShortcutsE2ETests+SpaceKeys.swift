@testable import Aere_Browser
import AppKit
import Foundation
import WebKit
import XCTest

/// (2026-12-13) ⌃1–⌃9 switch the window to Space N (⌃9 the last Space), pressed as real key events from a focused page
/// field, through the same slide as a click on a Space dot; numbers past the last Space do nothing; the keys are
/// rebindable, mirrored in View ▸ Switch to Space, and Settings ▸ Shortcuts says when macOS's Mission Control takes them.
@MainActor
extension ShortcutsE2ETests {
    /// Real ⌃N key-downs from a focused page field switch Spaces (⌃9 = last), out of range and the current Space do
    /// nothing (no beep, nothing typed), the switch is the dot click's slide (held clock), a slide in flight lands
    /// before the next key, Reduce Motion switches at once, an incognito window ignores them quietly, and a rebinding
    /// moves the key.
    func testControlNumberSwitchesSpacesFromAFocusedPageAndOutOfRangeDoesNothing() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        defer { SwipeHooks.resetAll() }
        let browser = try browser
        let workspace = try workspace
        fixtureServer.registerRoute("/spacekeys/field") { _ in
            .html("""
            <!doctype html><html><head><meta charset="utf-8"><title>Space Keys</title></head>
            <body><input id="field" type="text" style="font-size: 20px; width: 300px; padding: 8px"></body></html>
            """)
        }
        _ = try workspace.createSpace(name: "Second", theme: .green)
        _ = try workspace.createSpace(name: "Third", theme: .blue)
        let spaces = workspace.visibleSpaces
        XCTAssertEqual(spaces.count, 3)
        browser.switchToSpace(spaces[0].id)
        let tab = try await openTabAndWait(fixtureURL("/spacekeys/field"))
        let web = try webView(of: tab)
        window.makeFirstResponder(web)
        let clicked = try await clickElement("#field", in: web)
        XCTAssertTrue(clicked)
        let focused = await waitUntilAsync(timeout: 3) {
            ((try? await self.evaluateJavaScript("document.activeElement && document.activeElement.id", in: web)) as? String) == "field"
        }
        XCTAssertTrue(focused, "The page's field has focus")
        let beepsBefore = AereSound.silencedBeeps

        func press(_ digit: Int, _ modifiers: NSEvent.ModifierFlags = .control) {
            let codes: [Int: UInt16] = [1: 18, 2: 19, 3: 20, 4: 21, 5: 23, 6: 22, 7: 26, 8: 28, 9: 25]
            driver.pressKey("\(digit)", keyCode: codes[digit]!, modifiers: modifiers, in: window)
        }

        press(2)
        XCTAssertEqual(browser.currentSpaceID, spaces[1].id, "⌃2 → the second Space")
        press(9)
        XCTAssertEqual(browser.currentSpaceID, spaces[2].id, "⌃9 → the last Space")
        press(1)
        XCTAssertEqual(browser.currentSpaceID, spaces[0].id, "⌃1 → the first Space")
        press(1)
        XCTAssertEqual(browser.currentSpaceID, spaces[0].id, "⌃1 on the first Space stays")
        for digit in [4, 5, 8] {
            press(digit)
            XCTAssertEqual(browser.currentSpaceID, spaces[0].id, "⌃\(digit) with 3 Spaces does nothing")
        }
        XCTAssertEqual(AereSound.silencedBeeps, beepsBefore, "No beep for a Space that isn't there")
        XCTAssertEqual(browser.selectedTabID, tab.id, "Back on the first Space, its tab is selected again")
        let typed = try await evaluateJavaScript("document.getElementById('field').value", in: web) as? String
        XCTAssertEqual(typed, "", "Nothing was typed into the page")

        // The dot click's path: a slide on the held clock, the switch when it lands.
        SwipeHooks.apply(.slide)
        let started = browser.spaceSlide.startedCount
        press(3)
        XCTAssertEqual(browser.spaceSlide.startedCount, started + 1, "⌃3 starts the Space slide")
        XCTAssertEqual(browser.spaceSlide.mode, .settling)
        XCTAssertEqual(browser.currentSpaceID, spaces[0].id, "Still on the first Space mid-slide")
        browser.spaceSlide.advance(toFraction: 0.5)
        XCTAssertEqual(browser.currentSpaceID, spaces[0].id)
        // A second key mid-slide lands the first slide, then slides on from there.
        press(2)
        XCTAssertEqual(browser.spaceSlide.startedCount, started + 2)
        browser.spaceSlide.advance(toFraction: 1)
        let landed = await waitUntil { browser.spaceSlide.mode == .idle }
        XCTAssertTrue(landed)
        XCTAssertEqual(browser.currentSpaceID, spaces[1].id, "⌃3 then ⌃2 ends on the second Space")

        // Reduce Motion: at once, no slide.
        AereSettings.shared.setAlwaysReduceMotion(true)
        defer { AereSettings.shared.setAlwaysReduceMotion(false) }
        let startedBefore = browser.spaceSlide.startedCount
        press(1)
        XCTAssertEqual(browser.currentSpaceID, spaces[0].id, "Reduce Motion switches at once")
        XCTAssertEqual(browser.spaceSlide.startedCount, startedBefore, "…without a slide")
        AereSettings.shared.setAlwaysReduceMotion(false)
        SwipeHooks.resetAll()

        // Modifiers that aren't ⌃ alone leave the key alone (⌃⌥2 is unbound).
        press(2, [.control, .option])
        XCTAssertEqual(browser.currentSpaceID, spaces[0].id, "⌃⌥2 is not a Space key")

        // Rebound: ⌃⌥2 moves to Space 2, ⌃2 then does nothing; Reset gives ⌃2 back.
        let bindings = AereSettings.shared.shortcuts
        XCTAssertNil(bindings.bind(KeyCombo("2", [.control, .option]), to: .selectSpace(2)))
        defer { bindings.resetAll() }
        press(2)
        XCTAssertEqual(browser.currentSpaceID, spaces[0].id, "⌃2 no longer switches once moved")
        press(2, [.control, .option])
        XCTAssertEqual(browser.currentSpaceID, spaces[1].id, "⌃⌥2 now switches")
        bindings.reset(.selectSpace(2))
        press(1)
        press(2)
        XCTAssertEqual(browser.currentSpaceID, spaces[1].id, "⌃2 again after Reset")

        // An incognito window has one Space: every number is quiet there.
        let incognito = AereAppController.shared.openIncognitoWindow()
        let privateWindow = try XCTUnwrap(incognito.window)
        let privateSpace = incognito.currentSpaceID
        let privateBeeps = AereSound.silencedBeeps
        for (digit, code) in [(1, UInt16(18)), (2, 19), (9, 25)] {
            driver.pressKey("\(digit)", keyCode: code, modifiers: .control, in: privateWindow)
        }
        XCTAssertEqual(incognito.currentSpaceID, privateSpace)
        XCTAssertEqual(AereSound.silencedBeeps, privateBeeps)
        privateWindow.close()
        XCTAssertFalse(NSApp.isActive)
    }

    /// The menu items (View ▸ Switch to Space ▸ Space 1 … Last Space) run the switch and show ⌃1 … ⌃9; with only two
    /// Spaces, Space 5 does nothing; Last Space follows a new Space.
    func testSwitchToSpaceMenuItemsRunAndMirrorTheKeys() async throws {
        relaunchSession(storageID: nil)
        let browser = try browser
        let workspace = try workspace
        _ = try workspace.createSpace(name: "Second", theme: .green)
        let mainMenu = try XCTUnwrap(NSApp.mainMenu, "The test host has a menu bar")
        let submenuItem = try XCTUnwrap(menuItem(titled: "Switch to Space", in: mainMenu), "View ▸ Switch to Space")
        let submenu = try XCTUnwrap(submenuItem.submenu)
        XCTAssertEqual(submenu.items.map(\.title), (1...8).map { "Space \($0)" } + ["Last Space"])
        for (index, item) in submenu.items.enumerated() {
            XCTAssertEqual(item.keyEquivalent, "\(index + 1)")
            XCTAssertEqual(item.keyEquivalentModifierMask.intersection([.command, .shift, .option, .control]), .control)
        }
        func run(_ title: String) {
            guard let item = submenu.items.first(where: { $0.title == title }), let index = submenu.items.firstIndex(of: item) else {
                return XCTFail("No \(title)")
            }
            submenu.performActionForItem(at: index)
        }
        let spaces = workspace.visibleSpaces
        browser.switchToSpace(spaces[0].id)
        run("Space 2")
        let second = await waitUntil { browser.currentSpaceID == spaces[1].id }
        XCTAssertTrue(second, "Space 2 runs the switch")
        run("Space 5")
        XCTAssertEqual(browser.currentSpaceID, spaces[1].id, "Space 5 with two Spaces does nothing")
        run("Space 1")
        let first = await waitUntil { browser.currentSpaceID == spaces[0].id }
        XCTAssertTrue(first)
        let third = try workspace.createSpace(name: "Third", theme: .blue)
        run("Last Space")
        let last = await waitUntil { browser.currentSpaceID == third.id }
        XCTAssertTrue(last, "Last Space follows a new Space")

        // A rebinding is mirrored in the menu at once.
        let bindings = AereSettings.shared.shortcuts
        XCTAssertNil(bindings.bind(KeyCombo("1", [.control, .option]), to: .selectSpace(1)))
        defer { bindings.resetAll() }
        let mirrored = await waitUntil {
            guard let menu = NSApp.mainMenu, let item = self.menuItem(titled: "Space 1", in: menu, leavesOnly: true) else { return false }
            return item.keyEquivalentModifierMask.intersection([.command, .shift, .option, .control]) == [.control, .option]
        }
        XCTAssertTrue(mirrored, "Space 1 shows ⌃⌥1 after the rebinding")
    }

    /// macOS's "Switch to Desktop N" table is read the way macOS stores it, and Settings ▸ Shortcuts says so next to each
    /// Space shortcut macOS takes; another key or a disabled entry shows nothing; rebinding clears the note; any other
    /// shortcut given a key macOS takes gets the note too.
    func testShortcutEditorSaysWhenMissionControlTakesTheSpaceKeys() async throws {
        relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        defer { MacSystemShortcuts.desktopSwitchOverride = nil }

        // The preference's own shape: id → { enabled, value = { parameters = (character, key code, modifiers) } }.
        let control = Int(NSEvent.ModifierFlags.control.rawValue)
        let table: [String: Any] = [
            "118": ["enabled": NSNumber(value: true), "value": ["parameters": [49, 18, control], "type": "standard"]],
            "119": ["enabled": NSNumber(value: false), "value": ["parameters": [50, 19, control], "type": "standard"]],
            "120": ["enabled": NSNumber(value: 1), "value": ["parameters": [65535, 20, control], "type": "standard"]],
            "126": ["enabled": NSNumber(value: true), "value": ["parameters": [57, 25, control | Int(NSEvent.ModifierFlags.option.rawValue)]]],
            "127": ["enabled": NSNumber(value: true), "value": ["parameters": [48, 29, control]]],  // Desktop 10: not 1–9
            "121": "garbage",
            "122": ["enabled": NSNumber(value: true), "value": ["parameters": [52]]],
        ]
        let parsed = MacSystemShortcuts.parse(table)
        XCTAssertEqual(parsed, [KeyCombo("1", .control): 1, KeyCombo("3", .control): 3, KeyCombo("9", [.control, .option]): 9])
        XCTAssertEqual(MacSystemShortcuts.parse([:]), [:], "No entries: macOS's default, off")

        MacSystemShortcuts.desktopSwitchOverride = [KeyCombo("1", .control): 1, KeyCombo("2", .control): 2]
        let view = AereSettingsTabsView(frame: NSRect(origin: .zero, size: AereSettingsTabsView.defaultSize))
        let settingsWindow = NSWindow(contentRect: view.frame, styleMask: [.titled], backing: .buffered, defer: false)
        settingsWindow.isReleasedWhenClosed = false
        settingsWindow.animationBehavior = .none
        settingsWindow.contentView = view
        settingsWindow.orderBack(nil)
        defer { settingsWindow.orderOut(nil) }
        XCTAssertTrue(driver.pressElement(identifier: "aere.settings.tab.shortcuts", in: settingsWindow))
        view.layoutSubtreeIfNeeded()
        let editor = try XCTUnwrap(view.currentPage as? ShortcutsEditorView)
        editor.refresh()
        editor.layoutSubtreeIfNeeded()
        func note(_ shortcut: BrowserShortcut) -> String? { editor.row(for: shortcut)?.systemNoteText }

        XCTAssertEqual(note(.selectSpace(1)),
                       "macOS uses ⌃1 to switch desktops. Turn it off in System Settings ▸ Keyboard ▸ Keyboard Shortcuts ▸ "
                           + "Mission Control, or pick another shortcut.")
        XCTAssertEqual(note(.selectSpace(2))?.hasPrefix("macOS uses ⌃2 to switch desktops."), true)
        XCTAssertNil(note(.selectSpace(3)), "⌃3 isn't taken by macOS here")
        XCTAssertNil(note(.newTab))
        let label = try XCTUnwrap(driver.findView(identifier: "aere.shortcutsEditor.systemNote.selectSpace1", in: settingsWindow) as? NSTextField)
        XCTAssertFalse(label.isHidden)
        XCTAssertGreaterThan(label.frame.height, 0)
        let row1 = try XCTUnwrap(editor.row(for: .selectSpace(1)))
        let row3 = try XCTUnwrap(editor.row(for: .selectSpace(3)))
        XCTAssertGreaterThan(row1.frame.height, row3.frame.height, "The note makes its row taller")
        XCTAssertLessThanOrEqual(label.frame.maxY, row1.bounds.maxY + 0.5, "The note fits inside its row")
        let row2 = try XCTUnwrap(editor.row(for: .selectSpace(2)))
        XCTAssertGreaterThanOrEqual(row2.frame.minY, row1.frame.maxY - 0.5, "Rows don't overlap")

        // Moving the shortcut off the taken key clears the note; giving that key to another shortcut puts it there.
        let bindings = AereSettings.shared.shortcuts
        defer { bindings.resetAll() }
        XCTAssertNil(bindings.bind(KeyCombo("1", [.control, .option]), to: .selectSpace(1)))
        XCTAssertNil(note(.selectSpace(1)), "⌃⌥1 isn't taken: no note")
        XCTAssertNil(bindings.bind(KeyCombo("1", .control), to: .duplicateTab))
        XCTAssertEqual(note(.duplicateTab)?.hasPrefix("macOS uses ⌃1 to switch desktops."), true)

        // macOS turned it off (back from System Settings): the notes go.
        MacSystemShortcuts.desktopSwitchOverride = [:]
        NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: NSApp)
        XCTAssertNil(note(.selectSpace(2)))
        XCTAssertNil(note(.duplicateTab))

        // Dark: the note still shows (snapshot for a look).
        MacSystemShortcuts.desktopSwitchOverride = [KeyCombo("2", .control): 2]
        settingsWindow.appearance = NSAppearance(named: .darkAqua)
        editor.refresh()
        editor.layoutSubtreeIfNeeded()
        XCTAssertNotNil(note(.selectSpace(2)))
        saveSnapshot(window: settingsWindow, "space-keys-mission-control-note-dark")
    }
}
