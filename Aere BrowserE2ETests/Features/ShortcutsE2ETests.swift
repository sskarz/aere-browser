@testable import Aere_Browser
import AppKit
import Foundation
import WebKit
import XCTest

/// Shortcuts, Copy URL, site search and auto PiP (M10, M13b): rebinding, conflicts and swaps, reserved keys, tampered stored lists, site search encoding and keyword mode, Copy URL from odd pages, auto PiP, and the shortcut / menu audit by real key events.
@MainActor
final class ShortcutsE2ETests: AereE2ETestCase {
    // MARK: Tests

    /// (Beta 26) No two shortcuts share a default key, and no default is a key macOS keeps for itself: a new
    /// shortcut (⌘J "Show Tabs or Agents", #75) can't quietly take another's key.
    func testDefaultShortcutsNeverShareAKeyOrUseAReservedOne() {
        var owners: [KeyCombo: [String]] = [:]
        for shortcut in BrowserShortcut.all {
            for combo in shortcut.defaultCombos {
                owners[combo, default: []].append(shortcut.title)
                XCTAssertNil(ShortcutBindings.reserved[combo], "\(shortcut.title): \(combo.display) is kept by macOS")
                XCTAssertTrue(combo.hasRequiredModifier, "\(shortcut.title): \(combo.display) needs ⌘ or ⌃")
            }
        }
        for (combo, titles) in owners where titles.count > 1 {
            XCTFail("\(combo.display) is the default for \(titles.joined(separator: " and "))")
        }
    }

    /// Copy URL (shift-command-C): focused field, Peek, Command Bar, menu, incognito, Little Arc, odd pages, splits, rapid presses.
    ///
    /// Merged from: ShortcutsSearchPiPSmokeE2ETests.testCopyURLFromAFocusedFieldPeekCommandBarMenuIncognitoAndLittleArc, AdversarialShortcutsSearchPiPE2ETests.testCopyURLFromOddPagesSplitsAndRapidPresses.
    /// Guards lessons: #220, #236.
    func testCopyURLFromFieldsPeekMenuIncognitoOddPagesSplitsAndRapidPresses() async throws {
        try await scenario("ShortcutsSearchPiPSmokeE2ETests.testCopyURLFromAFocusedFieldPeekCommandBarMenuIncognitoAndLittleArc") {
            try await self.sm_CopyURLFromAFocusedFieldPeekCommandBarMenuIncognitoAndLittleArc()
        }
        try await scenario("AdversarialShortcutsSearchPiPE2ETests.testCopyURLFromOddPagesSplitsAndRapidPresses (#236)") {
            try self.resetScenarioState()
            defer { try? self.restoreAutoPictureInPictureMode() }
            try await self.adv_CopyURLFromOddPagesSplitsAndRapidPresses()
        }
    }

    /// Rebinding: conflicts, swaps (also two-key and cycles), refusals, unbind, persistence, reset, second window, closed recorder.
    ///
    /// Merged from: ShortcutsSearchPiPSmokeE2ETests.testRebindConflictSwapRefusalsUnbindPersistAndReset, ShortcutsSearchPiPSmokeE2ETests.testSwapWithATwoKeyShortcutAndResetTakesItsKeyBack, AdversarialShortcutsSearchPiPE2ETests.testSwapCyclesUnbindSecondWindowRelaunchAndClosedRecorder.
    /// Guards lessons: #234.
    func testRebindConflictSwapRefusalsUnbindPersistAndReset() async throws {
        try await scenario("ShortcutsSearchPiPSmokeE2ETests.testRebindConflictSwapRefusalsUnbindPersistAndReset") {
            try await self.sm_RebindConflictSwapRefusalsUnbindPersistAndReset()
        }
        try scenario("ShortcutsSearchPiPSmokeE2ETests.testSwapWithATwoKeyShortcutAndResetTakesItsKeyBack") {
            try self.resetScenarioState()
            try self.sm_SwapWithATwoKeyShortcutAndResetTakesItsKeyBack()
        }
        try await scenario("AdversarialShortcutsSearchPiPE2ETests.testSwapCyclesUnbindSecondWindowRelaunchAndClosedRecorder (#234)") {
            try self.resetScenarioState()
            defer { try? self.restoreAutoPictureInPictureMode() }
            try await self.adv_SwapCyclesUnbindSecondWindowRelaunchAndClosedRecorder()
        }
    }

    /// Reserved system and text-editing keys with real keys; tampered stored shortcuts load safely the same every time.
    ///
    /// Merged from: AdversarialShortcutsSearchPiPE2ETests.testReservedSystemAndTextEditingKeysAreRefusedWithRealKeys, AdversarialShortcutsSearchPiPE2ETests.testTamperedStoredShortcutsLoadSafelyAndTheSameEveryTime.
    /// Guards lessons: #229, #230, #231, #239.
    func testReservedKeysAreRefusedAndTamperedStoredShortcutsLoadSafely() async throws {
        try scenario("AdversarialShortcutsSearchPiPE2ETests.testReservedSystemAndTextEditingKeysAreRefusedWithRealKeys (#229, #239)") {
            defer { try? self.restoreAutoPictureInPictureMode() }
            try self.adv_ReservedSystemAndTextEditingKeysAreRefusedWithRealKeys()
        }
        try scenario("AdversarialShortcutsSearchPiPE2ETests.testTamperedStoredShortcutsLoadSafelyAndTheSameEveryTime (#230, #231)") {
            try self.resetScenarioState()
            defer { try? self.restoreAutoPictureInPictureMode() }
            try self.adv_TamperedStoredShortcutsLoadSafelyAndTheSameEveryTime()
        }
    }

    /// Site search editor, Command Bar chip, persistence, encoding, templates, keyword and mode exits, tampered / empty lists.
    ///
    /// Merged from: ShortcutsSearchPiPSmokeE2ETests.testSiteSearchEditorCommandBarChipAndPersistence, AdversarialShortcutsSearchPiPE2ETests.testSiteSearchEncodingTemplatesKeywordsAndModeExits, AdversarialShortcutsSearchPiPE2ETests.testTamperedSiteSearchListLoadsSafelyAndEmptyListPersists.
    /// Guards lessons: #231, #238.
    func testSiteSearchEditorChipEncodingAndTamperedLists() async throws {
        try await scenario("ShortcutsSearchPiPSmokeE2ETests.testSiteSearchEditorCommandBarChipAndPersistence") {
            try await self.sm_SiteSearchEditorCommandBarChipAndPersistence()
        }
        try await scenario("AdversarialShortcutsSearchPiPE2ETests.testSiteSearchEncodingTemplatesKeywordsAndModeExits (#231)") {
            try self.resetScenarioState()
            defer { try? self.restoreAutoPictureInPictureMode() }
            try await self.adv_SiteSearchEncodingTemplatesKeywordsAndModeExits()
        }
        try await scenario("AdversarialShortcutsSearchPiPE2ETests.testTamperedSiteSearchListLoadsSafelyAndEmptyListPersists (#238)") {
            try self.resetScenarioState()
            defer { try? self.restoreAutoPictureInPictureMode() }
            try await self.adv_TamperedSiteSearchListLoadsSafelyAndEmptyListPersists()
        }
    }

    /// Auto PiP on tab and Space switches and its edge cases, recorded without a PiP window.
    ///
    /// Merged from: ShortcutsSearchPiPSmokeE2ETests.testAutoPictureInPictureOnTabAndSpaceSwitches, AdversarialShortcutsSearchPiPE2ETests.testAutoPictureInPictureEdgeCasesRecordedWithoutAPiPWindow.
    /// Guards lessons: #131, #232, #240, #241, #496.
    func testAutoPictureInPictureOnSwitchesAndEdgeCases() async throws {
        try await scenario("ShortcutsSearchPiPSmokeE2ETests.testAutoPictureInPictureOnTabAndSpaceSwitches (#131, #240, #241, #496)") {
            try await self.sm_AutoPictureInPictureOnTabAndSpaceSwitches()
        }
        try await scenario("AdversarialShortcutsSearchPiPE2ETests.testAutoPictureInPictureEdgeCasesRecordedWithoutAPiPWindow (#232)") {
            try self.resetScenarioState()
            defer { try? self.restoreAutoPictureInPictureMode() }
            try await self.adv_AutoPictureInPictureEdgeCasesRecordedWithoutAPiPWindow()
        }
    }

    /// Page shortcuts fire while a page field has focus, command-period stops a load, tab switching, split pane and window keys, control bindings in fields / Little Arc / over cards.
    ///
    /// Merged from: ShortcutsAuditE2ETests.testPageShortcutsFireWhileAPageFieldHasFocusAndTypeNothingIntoIt, ShortcutsAuditE2ETests.testCommandPeriodStopsALoadingPage, ShortcutsAuditE2ETests.testTabSwitchingShortcutsFromAFocusedField, ShortcutsAuditE2ETests.testSplitPaneShortcutsAndWindowShortcuts, AdversarialShortcutsSearchPiPE2ETests.testControlBindingsInFieldsLittleArcAndOverCards.
    /// Guards lessons: #96, #235.
    func testPageShortcutsFromFocusedFieldsTabSwitchingSplitAndWindowKeys() async throws {
        try await scenario("ShortcutsAuditE2ETests.testPageShortcutsFireWhileAPageFieldHasFocusAndTypeNothingIntoIt") {
            try await self.aud_PageShortcutsFireWhileAPageFieldHasFocusAndTypeNothingIntoIt()
        }
        try await scenario("ShortcutsAuditE2ETests.testCommandPeriodStopsALoadingPage (#96)") {
            try self.resetScenarioState()
            try await self.aud_CommandPeriodStopsALoadingPage()
        }
        try await scenario("ShortcutsAuditE2ETests.testTabSwitchingShortcutsFromAFocusedField") {
            try self.resetScenarioState()
            try await self.aud_TabSwitchingShortcutsFromAFocusedField()
        }
        try await scenario("ShortcutsAuditE2ETests.testSplitPaneShortcutsAndWindowShortcuts") {
            try self.resetScenarioState()
            try await self.aud_SplitPaneShortcutsAndWindowShortcuts()
        }
        try await scenario("AdversarialShortcutsSearchPiPE2ETests.testControlBindingsInFieldsLittleArcAndOverCards (#235)") {
            try self.resetScenarioState()
            defer { try? self.restoreAutoPictureInPictureMode() }
            try await self.adv_ControlBindingsInFieldsLittleArcAndOverCards()
        }
    }

    /// Menu bar items run their actions; every live binding matches and the menu bar mirrors it.
    ///
    /// Merged from: ShortcutsAuditE2ETests.testMenuBarItemsRunTheirActions, ShortcutsAuditE2ETests.testEveryLiveBindingMatchesAndTheMenuBarMirrorsIt.
    /// Guards lessons: #130, #143, #229.
    func testMenuBarItemsRunAndEveryLiveBindingMatchesAndIsMirrored() async throws {
        try await scenario("ShortcutsAuditE2ETests.testMenuBarItemsRunTheirActions (#130, #143)") {
            try await self.aud_MenuBarItemsRunTheirActions()
        }
        try scenario("ShortcutsAuditE2ETests.testEveryLiveBindingMatchesAndTheMenuBarMirrorsIt (#229)") {
            try self.resetScenarioState()
            try self.aud_EveryLiveBindingMatchesAndTheMenuBarMirrorsIt()
        }
    }

    /// Runs every old class's teardown once more: a failed assertion aborts the test before the scenario's `defer`.
    override func tearDownWithError() throws {
        try? restoreAutoPictureInPictureMode()
        try super.tearDownWithError()
    }

    // MARK: Per-scenario setup / teardown (the old classes' overrides)

    private func restoreAutoPictureInPictureMode() throws {
        AutoPictureInPicture.recordsInsteadOfPresenting = AutoPictureInPicture.defaultRecordsInsteadOfPresenting
    }

    // MARK: - From ShortcutsSearchPiPSmokeE2ETests

    // (M13b) ⇧⌘C Copy URL, custom keyboard shortcuts, Command Bar site search and auto picture-in-picture, used the
    // way a person uses them: real key presses from a focused page field, real clicks on the shortcut recorders, real
    // keys typed into the Command Bar and the Settings fields, relaunches with the same storage. Fixture server only:
    // the shipped site searches point at real sites, so their URLs are built and checked but never opened.

    // MARK: Helpers

    private func sm_registerFieldPage() {
        fixtureServer.registerRoute("/m13b/field") { request in
            let n = URLComponents(string: "http://x/?\(request.query)")?.queryItems?.first { $0.name == "n" }?.value ?? "1"
            return .html("""
            <!doctype html><html><head><meta charset="utf-8"><title>Field \(n)</title></head>
            <body style="font: 16px sans-serif">
              <input id="field" type="text" style="font-size: 20px; width: 300px; padding: 8px">
              <p>Copy me.</p>
            </body></html>
            """)
        }
    }

    private func registerSearchPage() {
        fixtureServer.registerRoute("/m13b/search") { request in
            let query = URLComponents(string: "http://x/?\(request.query)")?.queryItems?.first { $0.name == "q" }?.value ?? ""
            let safe = query.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            return .html("<!doctype html><html><head><meta charset=\"utf-8\"><title>Found \(safe)</title></head>"
                         + "<body><p id=\"q\">\(safe)</p></body></html>")
        }
    }

    private func sm_fieldURL(_ n: Int) -> URL { fixtureURL("/m13b/field?n=\(n)") }

    /// Clicks into the page's field and types "abc" with real keys.
    private func sm_focusField(in tab: BrowserTabHandle, window: NSWindow) async throws {
        let web = try webView(of: tab)
        window.makeFirstResponder(web)
        _ = try await evaluateJavaScript("document.getElementById('field').value = ''; 0", in: web)
        let clicked = try await clickElement("#field", in: web)
        XCTAssertTrue(clicked)
        let focused = await waitUntilAsync(timeout: 3) {
            ((try? await self.evaluateJavaScript("document.activeElement && document.activeElement.id", in: web)) as? String)
                == "field"
        }
        XCTAssertTrue(focused, "A real click focuses the page's field")
        driver.typeKeys("abc", in: window)
        let typed = await waitUntilAsync(timeout: 3) { await self.sm_fieldValue(tab) == "abc" }
        XCTAssertTrue(typed, "Real keys type into the focused field")
    }

    private func sm_fieldValue(_ tab: BrowserTabHandle) async -> String? {
        guard let web = try? webView(of: tab) else { return nil }
        return (try? await evaluateJavaScript("document.getElementById('field').value", in: web)) as? String
    }

    /// ⇧⌘C as a key equivalent (where AppKit sends ⌘-keys first).
    @discardableResult
    private func sm_pressCopyURL(in window: NSWindow) -> Bool {
        driver.sendKeyEquivalent(characters: "C", modifierFlags: [.command, .shift], keyCode: 8, in: window)
    }

    private var copiedString: String? { URLCopier.pasteboard.string(forType: .string) }

    private func sm_menuItem(_ title: String) -> NSMenuItem? {
        guard let mainMenu = NSApp.mainMenu else { return nil }
        return menuItem(titled: title, in: mainMenu, leavesOnly: true)
    }

    /// A window hosting the Settings pages, as the Settings scene shows them.
    private func sm_openSettings(page: String, dark: Bool = false) -> (NSWindow, AereSettingsTabsView) {
        let view = AereSettingsTabsView(frame: NSRect(origin: .zero, size: AereSettingsTabsView.size))
        let window = NSWindow(contentRect: view.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.animationBehavior = .none
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        window.contentView = view
        window.orderBack(nil)
        XCTAssertTrue(driver.pressElement(identifier: "aere.settings.tab.\(page)", in: window))
        XCTAssertEqual(view.selectedPageID, page)
        view.layoutSubtreeIfNeeded()
        return (window, view)
    }

    /// A real click in the middle of `view` (scrolled into sight first).
    private func sm_click(_ view: NSView, in window: NSWindow) {
        window.contentView?.layoutSubtreeIfNeeded()
        view.scrollToVisible(view.bounds)
        window.contentView?.layoutSubtreeIfNeeded()
        let point = view.convert(NSPoint(x: view.bounds.midX, y: view.bounds.midY), to: nil)
        let hit = window.contentView?.hitTest(window.contentView?.superview?.convert(point, from: nil) ?? point)
        XCTAssertTrue(hit === view || hit?.isDescendant(of: view) == true,
                      "The click lands on \(view.accessibilityIdentifier()), not \(String(describing: hit?.accessibilityIdentifier()))")
        driver.clickInWindow(at: point, in: window)
    }

    private func recorder(_ shortcut: BrowserShortcut, in editor: ShortcutsEditorView) throws -> ShortcutRecorderView {
        try XCTUnwrap(editor.row(for: shortcut)?.recorder, "A recorder for \(shortcut.title)")
    }

    /// Clicks `shortcut`'s recorder and checks it listens.
    private func sm_startRecording(_ shortcut: BrowserShortcut, in editor: ShortcutsEditorView, window: NSWindow) throws {
        let field = try recorder(shortcut, in: editor)
        sm_click(field, in: window)
        XCTAssertTrue(field.isRecording, "Clicking the \(shortcut.title) recorder starts recording")
        XCTAssertEqual(field.accessibilityValue() as? String, "recording")
    }

    private var sm_bindings: ShortcutBindings { AereSettings.shared.shortcuts }

    // MARK: Copy URL

    /// ⇧⌘C from a focused page field copies the page (and types nothing); a Peek copies the Peek's page; the
    /// Command Bar command, Edit ▸ Copy URL, an incognito window and Little Arc copy too; an Easel has nothing to
    /// copy. Every copy goes to the session's private pasteboard and shows the toast, which then goes away.
    private func sm_CopyURLFromAFocusedFieldPeekCommandBarMenuIncognitoAndLittleArc() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        sm_registerFieldPage()
        let browser = try browser
        XCTAssertNotEqual(URLCopier.pasteboard.name, NSPasteboard.general.name, "Tests never touch the user's clipboard")
        let tab = try await openTabAndWait(sm_fieldURL(1))
        try await sm_focusField(in: tab, window: window)

        XCTAssertTrue(sm_pressCopyURL(in: window), "⇧⌘C is handled by the window, before the page's field")
        XCTAssertEqual(copiedString, tab.state.url?.absoluteString)
        XCTAssertEqual(URLCopier.pasteboard.string(forType: .URL), tab.state.url?.absoluteString)
        let toast = try XCTUnwrap(browser.copiedToast)
        XCTAssertFalse(toast.isHidden)
        XCTAssertTrue(toast.isSuccess)
        XCTAssertEqual(toast.title, "Copied")
        XCTAssertEqual(toast.accessibilityValue() as? String, "Copied: \(tab.state.url!.absoluteString)")
        let value = await sm_fieldValue(tab)
        XCTAssertEqual(value, "abc", "⇧⌘C typed nothing into the page")
        saveSnapshot(of: browser.rootView, "m13b-copied-toast-light")
        let gone = await waitUntil(timeout: 4) { toast.isHidden }
        XCTAssertTrue(gone, "The toast goes away by itself")

        // Dark: the same toast in the dark window.
        window.appearance = NSAppearance(named: .darkAqua)
        XCTAssertTrue(sm_pressCopyURL(in: window))
        XCTAssertFalse(toast.isHidden)
        saveSnapshot(of: browser.rootView, "m13b-copied-toast-dark")
        window.appearance = NSAppearance(named: .aqua)

        // A Peek copies the Peek's page.
        browser.showPeek(sm_fieldURL(2))
        let peekTab = try XCTUnwrap(browser.peek?.tab)
        let peeked = await waitForLoad(of: peekTab, title: "Field 2")
        XCTAssertTrue(peeked)
        XCTAssertTrue(sm_pressCopyURL(in: window))
        XCTAssertEqual(copiedString, peekTab.state.url?.absoluteString, "With a Fold open, ⇧⌘C copies the Fold's page")
        browser.dismissOverlay()
        let closed = await waitUntil { browser.peek == nil }
        XCTAssertTrue(closed)

        // The Command Bar command (whole words: "copy url").
        let other = try await openTabAndWait(sm_fieldURL(3))
        try runCommand("copy url", in: browser)
        XCTAssertEqual(copiedString, other.state.url?.absoluteString, "Command Bar ▸ Copy URL")

        // Edit ▸ Copy URL, with ⇧⌘C shown.
        if let item = sm_menuItem("Copy URL"), let menu = item.menu {
            XCTAssertEqual(item.keyEquivalent, "c")
            XCTAssertEqual(item.keyEquivalentModifierMask, [.command, .shift])
            browser.selectTab(id: tab.id)
            menu.performActionForItem(at: menu.index(of: item))
            XCTAssertEqual(copiedString, tab.state.url?.absoluteString, "Edit ▸ Copy URL")
        } else {
            XCTFail("The menu bar has Edit ▸ Copy URL")
        }

        // An Easel has no address: ⇧⌘C is a page shortcut, so it is ignored quietly (no copy, no new toast).
        let before = URLCopier.copied.count
        browser.run(.newEasel)
        XCTAssertNotNil(browser.selectedEaselID)
        XCTAssertTrue(sm_pressCopyURL(in: window))
        XCTAssertEqual(URLCopier.copied.count, before, "Nothing copied from a Sketchbook")
        XCTAssertEqual(copiedString, tab.state.url?.absoluteString, "The pasteboard keeps the last copy")

        // Incognito windows copy too (nothing is recorded).
        let incognito = try XCTUnwrap(AereAppController.shared.openIncognitoWindow())
        let incognitoWindow = try XCTUnwrap(incognito.window)
        let privateTab = incognito.openTab(url: sm_fieldURL(4))
        let privateLoaded = await waitForLoad(of: privateTab, title: "Field 4")
        XCTAssertTrue(privateLoaded)
        XCTAssertTrue(sm_pressCopyURL(in: incognitoWindow))
        XCTAssertEqual(copiedString, privateTab.state.url?.absoluteString, "⇧⌘C in an incognito window")
        XCTAssertFalse(incognito.copiedToast?.isHidden ?? true)
        incognitoWindow.performClose(nil)

        // Little Arc: ⇧⌘C in its panel copies its page to its own (private) pasteboard and shows its toast.
        let littleArc = try XCTUnwrap(AereAppController.shared.openLittleArc(url: sm_fieldURL(5)))
        let arcLoaded = await waitForLoad(of: littleArc.tab, title: "Field 5")
        XCTAssertTrue(arcLoaded)
        let panel = try XCTUnwrap(littleArc.window)
        XCTAssertTrue(sm_pressCopyURL(in: panel), "⇧⌘C in Paper Plane")
        XCTAssertEqual(littleArc.pasteboard.string(forType: .string), littleArc.tab.state.url?.absoluteString)
        XCTAssertNotEqual(littleArc.pasteboard.name, NSPasteboard.general.name)
        let arcToast = try XCTUnwrap(panel.contentView?.subviews.compactMap { $0 as? CopiedToastView }.first)
        XCTAssertFalse(arcToast.isHidden)
        panel.close()
        XCTAssertFalse(NSApp.isActive)
    }

    // MARK: Custom shortcuts

    /// Rebinding with the recorder (real clicks and keys): the new key works from a focused page field and the old
    /// one does nothing (window or menu bar); a taken key offers a swap; macOS keys and keys without ⌘/⌃ are
    /// refused; ⌫ unbinds; Esc cancels; a ⌃ shortcut works through the window's sendEvent; everything survives a
    /// relaunch and the menu bar shows it; Reset and Reset All restore the defaults.
    private func sm_RebindConflictSwapRefusalsUnbindPersistAndReset() async throws {
        let storage = UUID()
        var window = relaunchSession(storageID: storage, arguments: ["-AppleInterfaceStyle", "Light"])
        sm_registerFieldPage()
        var browser = try browser
        let tab = try await openTabAndWait(sm_fieldURL(11))
        XCTAssertFalse(sm_bindings.hasCustomisations)

        var (settingsWindow, settings) = sm_openSettings(page: "shortcuts")
        defer { settingsWindow.orderOut(nil) }
        var editor = try XCTUnwrap(settings.currentPage as? ShortcutsEditorView)
        XCTAssertNotNil(driver.findView(identifier: "aere.shortcutsEditor", in: settingsWindow))
        XCTAssertEqual(editor.rows.count, BrowserShortcut.all.count, "Every shortcut has a row")
        XCTAssertEqual(try recorder(.newTab, in: editor).accessibilityValue() as? String, "⌘T")
        XCTAssertEqual(try recorder(.nextTab, in: editor).displayText, "⌥⌘↓")
        XCTAssertEqual(try recorder(.recentTabs, in: editor).displayText, "⌃⇥")
        XCTAssertTrue(editor.row(for: .newTab)?.resetButton.isHidden ?? false, "No Reset before a change")

        // New Tab → ⌘K.
        try sm_startRecording(.newTab, in: editor, window: settingsWindow)
        XCTAssertTrue(driver.sendKeyEquivalent(characters: "k", modifierFlags: .command, keyCode: 40, in: settingsWindow),
                      "The recorder takes ⌘K (before any menu)")
        XCTAssertFalse(try recorder(.newTab, in: editor).isRecording)
        XCTAssertEqual(sm_bindings.combos(for: .newTab), [KeyCombo("k", .command)])
        XCTAssertEqual(try recorder(.newTab, in: editor).displayText, "⌘K")
        XCTAssertFalse(editor.row(for: .newTab)?.resetButton.isHidden ?? true, "Reset appears once changed")
        XCTAssertEqual(sm_menuItem("New Tab")?.keyEquivalent, "k", "File ▸ New Tab shows ⌘K at once")

        // From a focused page field: ⌘K opens the Command Bar, ⌘T no longer does (window or menu bar).
        try await sm_focusField(in: tab, window: window)
        XCTAssertTrue(driver.sendKeyEquivalent(characters: "k", modifierFlags: .command, keyCode: 40, in: window))
        XCTAssertNotNil(commandBarPanel(), "⌘K opens the Command Bar")
        XCTAssertEqual(browser.commandBar.mode, .newTab)
        try commandBarCommand(#selector(NSResponder.cancelOperation(_:)))
        let commandT = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
                                                      timestamp: ProcessInfo.processInfo.systemUptime,
                                                      windowNumber: window.windowNumber, context: nil, characters: "t",
                                                      charactersIgnoringModifiers: "t", isARepeat: false, keyCode: 17))
        XCTAssertNil(BrowserShortcut.match(commandT))
        // The focused web view may still claim ⌘T (WebKit offers key equivalents to the page first), so check the
        // effect: no Command Bar, and no menu item answers it.
        _ = window.performKeyEquivalent(with: commandT)
        XCTAssertFalse(NSApp.mainMenu?.performKeyEquivalent(with: commandT) ?? false, "⌘T isn't a menu key any more")
        _ = await waitUntilAsync(timeout: 0.5) { false }
        XCTAssertNil(commandBarPanel(), "⌘T doesn't open the Command Bar any more")

        // Reload ← ⌘K: taken by New Tab. Keep Current changes nothing; Swap trades them.
        try sm_startRecording(.reload, in: editor, window: settingsWindow)
        XCTAssertTrue(driver.sendKeyEquivalent(characters: "k", modifierFlags: .command, keyCode: 40, in: settingsWindow))
        var message = editor.banner.accessibilityValue() as? String ?? ""
        XCTAssertTrue(message.hasPrefix("⌘K is already New Tab. Swap them?"), message)
        XCTAssertTrue(message.contains("New Tab would take ⌘R"), message)
        XCTAssertFalse(editor.swapButton.isHidden)
        XCTAssertFalse(editor.keepButton.isHidden)
        saveSnapshot(of: settings, "m13b-shortcuts-editor-conflict-light")
        settingsWindow.appearance = NSAppearance(named: .darkAqua)
        saveSnapshot(of: settings, "m13b-shortcuts-editor-conflict-dark")
        settingsWindow.appearance = NSAppearance(named: .aqua)
        XCTAssertTrue(driver.pressElement(identifier: "aere.shortcutsEditor.keep", in: settingsWindow))
        XCTAssertTrue(editor.banner.isHidden)
        XCTAssertEqual(sm_bindings.combos(for: .reload), [KeyCombo("r", .command)], "Keep Current changes nothing")
        try sm_startRecording(.reload, in: editor, window: settingsWindow)
        XCTAssertTrue(driver.sendKeyEquivalent(characters: "k", modifierFlags: .command, keyCode: 40, in: settingsWindow))
        XCTAssertTrue(driver.pressElement(identifier: "aere.shortcutsEditor.swap", in: settingsWindow))
        XCTAssertEqual(sm_bindings.combos(for: .reload), [KeyCombo("k", .command)])
        XCTAssertEqual(sm_bindings.combos(for: .newTab), [KeyCombo("r", .command)])
        XCTAssertEqual(try recorder(.newTab, in: editor).displayText, "⌘R")
        XCTAssertEqual(sm_menuItem("Reload Page")?.keyEquivalent, "k")
        XCTAssertEqual(sm_menuItem("New Tab")?.keyEquivalent, "r")

        // Refused: a macOS shortcut, a key without ⌘ or ⌃ (typed with a real key press).
        try sm_startRecording(.find, in: editor, window: settingsWindow)
        XCTAssertTrue(driver.sendKeyEquivalent(characters: "q", modifierFlags: .command, keyCode: 12, in: settingsWindow))
        message = editor.banner.accessibilityValue() as? String ?? ""
        XCTAssertEqual(message, "⌘Q is reserved by macOS (Quit).")
        XCTAssertTrue(editor.swapButton.isHidden)
        try sm_startRecording(.find, in: editor, window: settingsWindow)
        driver.pressKey("j", keyCode: 38, in: settingsWindow)
        XCTAssertEqual(editor.banner.accessibilityValue() as? String, "J types text. Shortcuts need ⌘ or ⌃.")
        try sm_startRecording(.find, in: editor, window: settingsWindow)
        driver.pressKey("J", keyCode: 38, modifiers: [.shift, .option], in: settingsWindow)
        XCTAssertEqual(editor.banner.accessibilityValue() as? String, "⌥⇧J types text. Shortcuts need ⌘ or ⌃.")
        XCTAssertEqual(sm_bindings.combos(for: .find), [KeyCombo("f", .command)], "Refusals change nothing")

        // ⌫ removes Print's shortcut: ⌘P does nothing and File ▸ Print… shows no key.
        try sm_startRecording(.print, in: editor, window: settingsWindow)
        driver.pressKey("\u{7f}", keyCode: 51, in: settingsWindow)
        XCTAssertEqual(sm_bindings.combos(for: .print), [])
        XCTAssertEqual(try recorder(.print, in: editor).displayText, "None")
        XCTAssertEqual(sm_menuItem("Print…")?.keyEquivalent, "")
        let commandP = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
                                                      timestamp: ProcessInfo.processInfo.systemUptime,
                                                      windowNumber: window.windowNumber, context: nil, characters: "p",
                                                      charactersIgnoringModifiers: "p", isARepeat: false, keyCode: 35))
        XCTAssertNil(BrowserShortcut.match(commandP), "⌘P isn't a window shortcut any more")
        XCTAssertFalse(NSApp.mainMenu?.performKeyEquivalent(with: commandP) ?? false, "…nor a menu key")

        // Esc cancels: New Window keeps ⌘N.
        try sm_startRecording(.newWindow, in: editor, window: settingsWindow)
        driver.pressKey("\u{1b}", keyCode: 53, in: settingsWindow)
        XCTAssertFalse(try recorder(.newWindow, in: editor).isRecording)
        XCTAssertEqual(sm_bindings.combos(for: .newWindow), [KeyCombo("n", .command)])

        // A ⌃ shortcut recorded through keyDown, then pressed as a plain key event in the browser window (not a key
        // equivalent): ⌃⌥⇥ toggles the sidebar from a focused page field.
        try sm_startRecording(.toggleSidebar, in: editor, window: settingsWindow)
        driver.pressKey("\t", keyCode: 48, modifiers: [.control, .option], in: settingsWindow)
        XCTAssertEqual(sm_bindings.combos(for: .toggleSidebar), [KeyCombo("tab", [.control, .option])])
        XCTAssertEqual(try recorder(.toggleSidebar, in: editor).displayText, "⌃⌥⇥")
        try await sm_focusField(in: tab, window: window)
        let sidebar = try XCTUnwrap(driver.findView(identifier: "aere.sidebar", in: window))
        driver.pressKey("\t", keyCode: 48, modifiers: [.control, .option], in: window)
        let hidden = await waitUntil { sidebar.isHidden }
        XCTAssertTrue(hidden, "⌃⌥⇥ hides the sidebar from a focused field")
        driver.pressKey("\t", keyCode: 48, modifiers: [.control, .option], in: window)
        let shown = await waitUntil { !sidebar.isHidden }
        XCTAssertTrue(shown)
        let commandS = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
                                                      timestamp: ProcessInfo.processInfo.systemUptime,
                                                      windowNumber: window.windowNumber, context: nil, characters: "s",
                                                      charactersIgnoringModifiers: "s", isARepeat: false, keyCode: 1))
        XCTAssertNil(BrowserShortcut.match(commandS), "⌘S is free now")
        func items(_ menu: NSMenu?) -> [NSMenuItem] {
            (menu?.items ?? []).flatMap { [$0] + items($0.submenu) }
        }
        let withS = items(NSApp.mainMenu).filter {
            $0.keyEquivalent == "s" && $0.keyEquivalentModifierMask.intersection([.command, .shift, .option, .control]) == .command
        }.map { "\($0.title) [\($0.menu?.title ?? "")]" }
        XCTAssertEqual(withS, [], "No menu item keeps ⌘S")
        // NSMenu can still answer ⌘S (AppKit's own File items), so check the effect: the sidebar stays.
        _ = NSApp.mainMenu?.performKeyEquivalent(with: commandS)
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertFalse(sidebar.isHidden, "⌘S through the menu bar doesn't toggle the sidebar any more")
        XCTAssertFalse(sidebar.isHidden)
        let typed = await sm_fieldValue(tab)
        XCTAssertEqual(typed, "abc", "No shortcut typed into the page")

        // Relaunch with the same storage: the bindings, the editor and the menu bar all come back.
        settingsWindow.orderOut(nil)
        window = relaunchSession(storageID: storage, arguments: ["-AppleInterfaceStyle", "Light"])
        browser = try self.browser
        XCTAssertEqual(sm_bindings.combos(for: .reload), [KeyCombo("k", .command)])
        XCTAssertEqual(sm_bindings.combos(for: .newTab), [KeyCombo("r", .command)])
        XCTAssertEqual(sm_bindings.combos(for: .print), [])
        XCTAssertEqual(sm_bindings.combos(for: .toggleSidebar), [KeyCombo("tab", [.control, .option])])
        XCTAssertEqual(sm_menuItem("New Tab")?.keyEquivalent, "r")
        XCTAssertEqual(sm_menuItem("Reload Page")?.keyEquivalent, "k")
        XCTAssertEqual(sm_menuItem("Print…")?.keyEquivalent, "")
        XCTAssertTrue(driver.sendKeyEquivalent(characters: "r", modifierFlags: .command, keyCode: 15, in: window))
        XCTAssertEqual(browser.commandBar.mode, .newTab, "⌘R opens a new tab after the relaunch")
        XCTAssertNotNil(commandBarPanel())
        try commandBarCommand(#selector(NSResponder.cancelOperation(_:)))
        (settingsWindow, settings) = sm_openSettings(page: "shortcuts")
        editor = try XCTUnwrap(settings.currentPage as? ShortcutsEditorView)
        XCTAssertEqual(try recorder(.reload, in: editor).displayText, "⌘K")

        // Reset New Tab: ⌘T comes back (Reload keeps ⌘K); Reset All restores everything.
        XCTAssertTrue(driver.pressElement(identifier: "aere.shortcutsEditor.reset.newTab", in: settingsWindow))
        XCTAssertEqual(sm_bindings.combos(for: .newTab), [KeyCombo("t", .command)])
        XCTAssertEqual(sm_bindings.combos(for: .reload), [KeyCombo("k", .command)])
        XCTAssertTrue(editor.row(for: .newTab)?.resetButton.isHidden ?? false)
        XCTAssertTrue(driver.pressElement(identifier: "aere.shortcutsEditor.resetAll", in: settingsWindow))
        XCTAssertFalse(sm_bindings.hasCustomisations)
        for shortcut in BrowserShortcut.all {
            XCTAssertEqual(sm_bindings.combos(for: shortcut), shortcut.defaultCombos, "\(shortcut.title) is back to its default")
        }
        XCTAssertEqual(sm_menuItem("Reload Page")?.keyEquivalent, "r")
        XCTAssertEqual(sm_menuItem("Print…")?.keyEquivalent, "p")
        XCTAssertEqual(sm_menuItem("Toggle Sidebar")?.keyEquivalent, "s")
        XCTAssertEqual(try recorder(.print, in: editor).displayText, "⌘P")
        XCTAssertFalse(NSApp.isActive)
    }

    /// Swapping with a shortcut that has two keys, and resetting one side of a swap.
    private func sm_SwapWithATwoKeyShortcutAndResetTakesItsKeyBack() throws {
        _ = relaunchSession(storageID: nil)
        // Zoom In has ⌘= and ⇧⌘=. Give ⇧⌘= to Reader (refused without a swap).
        let shiftEquals = KeyCombo("=", [.command, .shift])
        XCTAssertEqual(sm_bindings.bind(shiftEquals, to: .reader), .conflict(.zoomIn))
        XCTAssertEqual(sm_bindings.combos(for: .reader), [KeyCombo("r", [.command, .shift])])
        XCTAssertNil(sm_bindings.bind(shiftEquals, to: .reader, swapping: true))
        XCTAssertEqual(sm_bindings.combos(for: .reader), [shiftEquals])
        XCTAssertEqual(sm_bindings.combos(for: .zoomIn), [KeyCombo("=", .command), KeyCombo("r", [.command, .shift])],
                       "Zoom In keeps ⌘= and takes Reader's ⇧⌘R")
        // Resetting Reader takes ⇧⌘R back from Zoom In; Zoom In keeps ⌘= (and is no longer at its default).
        sm_bindings.reset(.reader)
        XCTAssertEqual(sm_bindings.combos(for: .reader), [KeyCombo("r", [.command, .shift])])
        XCTAssertEqual(sm_bindings.combos(for: .zoomIn), [KeyCombo("=", .command)])
        sm_bindings.reset(.zoomIn)
        XCTAssertFalse(sm_bindings.hasCustomisations)
        // Real-looking events normalise to the same combos: ⇧⌘+ is ⇧⌘=, ⌥⌘˜ (⌥ changed the character) is ⌥⌘N.
        let plus = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.command, .shift],
                                                  timestamp: 0, windowNumber: 0, context: nil, characters: "+",
                                                  charactersIgnoringModifiers: "+", isARepeat: false, keyCode: 24))
        XCTAssertEqual(KeyCombo(event: plus), shiftEquals)
        XCTAssertEqual(BrowserShortcut.match(plus), .zoomIn)
        let optionN = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.command, .option],
                                                     timestamp: 0, windowNumber: 0, context: nil, characters: "˜",
                                                     charactersIgnoringModifiers: "˜", isARepeat: false, keyCode: 45))
        XCTAssertEqual(BrowserShortcut.match(optionN), .newLittleArc)
        // Stored values that would bind a reserved or bare key are dropped on load.
        AereSettings.shared.defaults.set(["find": ["1:q", "0:j", "1:f"], "bogus": ["1:x"]], forKey: ShortcutBindings.storageKey)
        let loaded = ShortcutBindings(defaults: AereSettings.shared.defaults)
        XCTAssertEqual(loaded.combos(for: .find), [KeyCombo("f", .command)])
        AereSettings.shared.defaults.removeObject(forKey: ShortcutBindings.storageKey)
    }

    // MARK: Site search

    /// The Site Search editor validates and saves sites (real keys in its fields); in the Command Bar a keyword +
    /// Tab shows the "Search <site>" chip, Return opens the site's search with the query encoded, Backspace on an
    /// empty field leaves the mode; the list survives a relaunch; Restore Defaults puts the shipped list back.
    private func sm_SiteSearchEditorCommandBarChipAndPersistence() async throws {
        let storage = UUID()
        var window = relaunchSession(storageID: storage, arguments: ["-AppleInterfaceStyle", "Light"])
        registerSearchPage()
        var browser = try browser
        let (settingsWindow, settings) = sm_openSettings(page: "siteSearch")
        defer { settingsWindow.orderOut(nil) }
        let editor = try XCTUnwrap(settings.currentPage as? SiteSearchEditorView)
        XCTAssertEqual(AereSettings.shared.siteSearch.engines.map(\.keyword), ["yt", "gh", "w", "maps", "ddg"])
        for keyword in ["yt", "gh", "w", "maps", "ddg"] {
            XCTAssertNotNil(driver.findView(identifier: "aere.siteSearchEditor.row.\(keyword)", in: settingsWindow))
        }

        /// Types into one of the form's fields with real keys.
        func type(_ text: String, into box: ScribbleFieldBox) {
            box.field.stringValue = ""
            settingsWindow.makeFirstResponder(box.field)
            driver.typeKeys(text, in: settingsWindow)
        }
        func save() -> String? {
            XCTAssertTrue(driver.pressElement(identifier: "aere.siteSearchEditor.save", in: settingsWindow))
            return editor.banner.isHidden ? nil : editor.banner.accessibilityValue() as? String
        }
        let template = fixtureURL("/m13b/search").absoluteString + "?q=%s"

        // Every rule, with what was typed.
        XCTAssertEqual(save(), "Type a keyword (for example “yt”).")
        type("yt", into: editor.keywordBox)
        type("Fixture", into: editor.nameBox)
        type(template, into: editor.urlBox)
        XCTAssertEqual(save(), "That keyword already searches YouTube.")
        type("f x", into: editor.keywordBox)
        XCTAssertEqual(save(), "Keywords can't contain spaces.")
        type("fx", into: editor.keywordBox)
        type(fixtureURL("/m13b/search").absoluteString, into: editor.urlBox)
        XCTAssertEqual(save(), "Put %s in the URL where the search goes.")
        type("javascript:alert(%s)", into: editor.urlBox)
        XCTAssertEqual(save(), "The URL must start with http:// or https:// and name a site.")
        type("https://%s.example.com/", into: editor.urlBox)
        XCTAssertEqual(save(), "%s can't be part of the site's name.")
        saveSnapshot(of: settings, "m13b-site-search-editor-error-light")
        settingsWindow.appearance = NSAppearance(named: .darkAqua)
        saveSnapshot(of: settings, "m13b-site-search-editor-error-dark")
        settingsWindow.appearance = NSAppearance(named: .aqua)
        type(template, into: editor.urlBox)
        XCTAssertNil(save())
        XCTAssertNotNil(driver.findView(identifier: "aere.siteSearchEditor.row.fx", in: settingsWindow))
        XCTAssertEqual(editor.keywordBox.field.stringValue, "", "The form empties after Add")

        // Edit GitHub's name; delete DuckDuckGo.
        XCTAssertTrue(driver.pressElement(identifier: "aere.siteSearchEditor.edit.gh", in: settingsWindow))
        XCTAssertEqual(editor.nameBox.field.stringValue, "GitHub")
        XCTAssertFalse(editor.cancelButton.isHidden)
        type("GitHub Code", into: editor.nameBox)
        XCTAssertNil(save())
        XCTAssertEqual(AereSettings.shared.siteSearch.engine(forKeyword: "gh")?.name, "GitHub Code")
        XCTAssertTrue(driver.pressElement(identifier: "aere.siteSearchEditor.delete.ddg", in: settingsWindow))
        XCTAssertNil(driver.findView(identifier: "aere.siteSearchEditor.row.ddg", in: settingsWindow))
        settings.layoutSubtreeIfNeeded()
        saveSnapshot(of: settings, "m13b-site-search-editor-light")
        settingsWindow.appearance = NSAppearance(named: .darkAqua)
        saveSnapshot(of: settings, "m13b-site-search-editor-dark")
        settingsWindow.appearance = NSAppearance(named: .aqua)

        // The Command Bar: "fx" (real keys) offers "Search Fixture · Press Tab" below the web search.
        XCTAssertTrue(driver.sendKeyEquivalent(characters: "t", modifierFlags: .command, keyCode: 17, in: window))
        var panel = try XCTUnwrap(commandBarPanel())
        driver.typeKeys("fx", in: panel)
        let hint = await waitUntil { browser.commandBar.suggestions.contains { $0.title == "Search Fixture" } }
        XCTAssertTrue(hint, "A Press Tab row for the keyword")
        XCTAssertEqual(browser.commandBar.suggestions.first?.kind, .search, "Return still searches the web first")
        XCTAssertNotEqual(browser.commandBar.suggestions.first?.title, "Search Fixture")
        let hintRow = browser.commandBar.suggestions.first { $0.title == "Search Fixture" }
        XCTAssertEqual(hintRow?.subtitle, "Press Tab")

        // Tab: the chip, an empty field, no rows until something is typed.
        driver.pressKey("\t", keyCode: 48, in: panel)
        XCTAssertEqual(browser.commandBar.siteSearch?.keyword, "fx")
        let chip = try XCTUnwrap(driver.findView(identifier: "aere.commandBarSiteChip", in: panel))
        XCTAssertFalse(chip.isHidden)
        XCTAssertEqual(chip.accessibilityValue() as? String, "Fixture")
        XCTAssertEqual(browser.commandBar.input.stringValue, "")
        XCTAssertTrue(browser.commandBar.suggestions.isEmpty)
        driver.typeKeys("cats & dogs?", in: panel)
        let row = await waitUntil { browser.commandBar.suggestions.count == 1 }
        XCTAssertTrue(row)
        let suggestion = try XCTUnwrap(browser.commandBar.suggestions.first)
        XCTAssertEqual(suggestion.title, "cats & dogs?")
        XCTAssertEqual(suggestion.subtitle, "Search Fixture")
        guard case .open(let url) = suggestion.action else { return XCTFail("The row opens the site's search") }
        XCTAssertEqual(url.absoluteString, template.replacingOccurrences(of: "%s", with: "cats%20%26%20dogs%3F"))
        panel.contentView?.layoutSubtreeIfNeeded()
        saveSnapshot(of: try XCTUnwrap(panel.contentView), "m13b-site-search-chip-light")
        panel.appearance = NSAppearance(named: .darkAqua)
        saveSnapshot(of: try XCTUnwrap(panel.contentView), "m13b-site-search-chip-dark")
        panel.appearance = nil
        driver.pressReturn(in: panel)
        XCTAssertNil(commandBarPanel())
        let opened = try XCTUnwrap(browser.selectedTab)
        let loaded = await waitForLoad(of: opened, title: "Found cats & dogs?")
        XCTAssertTrue(loaded, "Return opened the fixture's search (\(opened.state.title))")
        XCTAssertEqual(fixtureServer.requestCount(matchingPath: "/m13b/search"), 1)

        // Backspace on the empty field leaves the mode with the keyword back in the field.
        XCTAssertTrue(driver.sendKeyEquivalent(characters: "t", modifierFlags: .command, keyCode: 17, in: window))
        panel = try XCTUnwrap(commandBarPanel())
        driver.typeKeys("yt", in: panel)
        driver.pressKey("\t", keyCode: 48, in: panel)
        XCTAssertEqual(browser.commandBar.siteSearch?.name, "YouTube")
        driver.typeKeys("hello world", in: panel)
        // The shipped YouTube search is built (never opened).
        guard case .open(let youtube)? = browser.commandBar.suggestions.first?.action else { return XCTFail("A YouTube row") }
        XCTAssertEqual(youtube.absoluteString, "https://www.youtube.com/results?search_query=hello%20world")
        for _ in 0..<"hello world".count { driver.pressKey("\u{7f}", keyCode: 51, in: panel) }
        XCTAssertEqual(browser.commandBar.input.stringValue, "")
        XCTAssertNotNil(browser.commandBar.siteSearch, "Deleting the query keeps the mode")
        driver.pressKey("\u{7f}", keyCode: 51, in: panel)
        XCTAssertNil(browser.commandBar.siteSearch, "Backspace on the empty field leaves it")
        XCTAssertTrue(chip.isHidden)
        XCTAssertEqual(browser.commandBar.input.stringValue, "yt")

        // Only the whole keyword counts: "ytx" + Tab just moves the selection.
        driver.typeKeys("x", in: panel)
        XCTAssertFalse(browser.commandBar.suggestions.contains { $0.title == "Search YouTube" })
        driver.pressKey("\t", keyCode: 48, in: panel)
        XCTAssertNil(browser.commandBar.siteSearch)
        driver.pressKey("\u{1b}", keyCode: 53, in: panel)
        XCTAssertNil(commandBarPanel())
        XCTAssertEqual(fixtureServer.requestCount(matchingPath: "/m13b/search"), 1, "Nothing else was searched")

        // Relaunch: the edited list is back; Restore Defaults puts the shipped list back.
        settingsWindow.orderOut(nil)
        window = relaunchSession(storageID: storage, arguments: ["-AppleInterfaceStyle", "Light"])
        browser = try self.browser
        XCTAssertEqual(AereSettings.shared.siteSearch.engines.map(\.keyword), ["yt", "gh", "w", "maps", "fx"])
        XCTAssertEqual(AereSettings.shared.siteSearch.engine(forKeyword: "gh")?.name, "GitHub Code")
        XCTAssertEqual(AereSettings.shared.siteSearch.engine(forKeyword: "FX")?.template, template)
        let (again, againView) = sm_openSettings(page: "siteSearch")
        defer { again.orderOut(nil) }
        XCTAssertNotNil(driver.findView(identifier: "aere.siteSearchEditor.row.fx", in: again))
        XCTAssertTrue(driver.pressElement(identifier: "aere.siteSearchEditor.restoreDefaults", in: again))
        XCTAssertEqual(AereSettings.shared.siteSearch.engines, SiteSearchEngine.defaults)
        XCTAssertNil(driver.findView(identifier: "aere.siteSearchEditor.row.fx", in: again))
        XCTAssertNil(AereSettings.shared.defaults.data(forKey: SiteSearchSettings.storageKey), "Defaults aren't stored")
        _ = againView
        _ = window
        XCTAssertFalse(NSApp.isActive)
    }

    // MARK: Auto picture-in-picture

    /// With the switch on, leaving a tab whose video plays (another tab, another Space) pops the video into picture
    /// in picture through the aere world, and showing the tab again puts it back; a paused video, a video that
    /// disables PiP and the switch off don't. Uses the silent fixture video (#131).
    private func sm_AutoPictureInPictureOnTabAndSpaceSwitches() async throws {
        let storage = UUID()
        let window = relaunchSession(storageID: storage, arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        let auto = browser.autoPictureInPicture
        XCTAssertFalse(AereSettings.shared.autoPictureInPicture, "Off under the test host unless a test turns it on")

        // The Browsing page's switch (a real press; it moved there from General with the Settings tabs).
        let (settingsWindow, _) = sm_openSettings(page: "browsing")
        defer { settingsWindow.orderOut(nil) }
        let toggle = try XCTUnwrap(driver.findView(identifier: "aere.settings.autoPiPToggle", in: settingsWindow) as? ScribbleToggle)
        XCTAssertFalse(toggle.isOn)
        XCTAssertTrue(driver.pressElement(identifier: "aere.settings.autoPiPToggle", in: settingsWindow))
        XCTAssertTrue(AereSettings.shared.autoPictureInPicture)
        XCTAssertTrue(toggle.isOn)

        let video = try await openTabAndWait(fixtureURL("/media/video"))
        try await startMediaPlayback(of: video, button: "#play-video")
        let allowed = await waitUntil { video.state.media?.allowsPictureInPicture == true && video.state.media?.hasVideo == true }
        XCTAssertTrue(allowed)

        // Another tab: the video pops out.
        let other = try await openTabAndWait(fixtureURL("/page-a"))
        XCTAssertEqual(auto.events.last?.kind, .enter)
        XCTAssertEqual(auto.events.last?.itemID, video.id)
        let answered = await waitUntil(timeout: 8) { auto.events.last?.result != nil }
        XCTAssertTrue(answered)
        XCTAssertEqual(auto.events.last?.result, "ok")
        // (#241) Real PiP windows only with TEST_RUNNER_AERE_REAL_PIP=1; by default the request is a dry run.
        let realPiP = !AutoPictureInPicture.recordsInsteadOfPresenting
        if realPiP {
            let entered = await waitUntil(timeout: 8) { video.state.media?.isInPictureInPicture == true }
            XCTAssertTrue(entered, "The video is in picture in picture")
        }
        XCTAssertTrue(auto.poppedOut.contains(video.id))

        // Back to it: the video returns to the page and keeps playing.
        browser.selectTab(id: video.id)
        XCTAssertEqual(auto.events.last?.kind, .exit)
        let exited = await waitUntil(timeout: 8) { video.state.media?.isInPictureInPicture == false }
        XCTAssertTrue(exited, "Back in the page")
        XCTAssertFalse(auto.poppedOut.contains(video.id))
        let stillPlaying = await waitUntil(timeout: 5) { video.state.media?.isPlaying == true }
        XCTAssertTrue(stillPlaying)

        // Another Space does the same.
        let second = try browser.workspace.createSpace(name: "Second", theme: .blue)
        browser.switchToSpace(second.id)
        let spaceEntered = await waitUntil(timeout: 8) {
            realPiP ? video.state.media?.isInPictureInPicture == true : auto.poppedOut.contains(video.id)
        }
        XCTAssertTrue(spaceEntered, "Switching Space pops the video out")
        XCTAssertEqual(auto.events.filter { $0.kind == .enter }.count, 2)
        browser.switchToSpace(try XCTUnwrap(browser.workspace.spaces.first { $0.id != second.id }).id)
        browser.selectTab(id: video.id)
        let spaceExited = await waitUntil(timeout: 8) { video.state.media?.isInPictureInPicture == false }
        XCTAssertTrue(spaceExited)

        // Paused: leaving doesn't pop it out.
        _ = try await evaluateJavaScript("document.querySelector('video').pause(); 0", in: webView(of: video))
        let paused = await waitUntil { video.state.media?.isPlaying == false }
        XCTAssertTrue(paused)
        let enters = auto.events.filter { $0.kind == .enter }.count
        browser.selectTab(id: other.id)
        XCTAssertEqual(auto.events.filter { $0.kind == .enter }.count, enters, "A paused video stays in its tab")

        // The switch off: a playing video stays put.
        browser.selectTab(id: video.id)
        try await startMediaPlayback(of: video, button: "#play-video")
        XCTAssertTrue(driver.pressElement(identifier: "aere.settings.autoPiPToggle", in: settingsWindow))
        XCTAssertFalse(AereSettings.shared.autoPictureInPicture)
        browser.selectTab(id: other.id)
        XCTAssertEqual(auto.events.filter { $0.kind == .enter }.count, enters, "Off means off")
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(video.state.media?.isInPictureInPicture, false)

        // A video that disables PiP never pops out.
        XCTAssertTrue(driver.pressElement(identifier: "aere.settings.autoPiPToggle", in: settingsWindow))
        let disabled = try await openTabAndWait(fixtureURL("/media/pip-disabled"))
        try await startMediaPlayback(of: disabled, button: "#play-video")
        _ = try await evaluateJavaScript("document.querySelector('video').pause(); 0", in: webView(of: video))
        XCTAssertFalse(AutoPictureInPicture.shouldPopOut(disabled.state.media))
        browser.selectTab(id: other.id)
        XCTAssertFalse(auto.events.contains { $0.itemID == disabled.id }, "disablepictureinpicture is honoured")
        _ = window

        // The switch (left on) survives a relaunch, and the General page reads it back.
        settingsWindow.orderOut(nil)
        relaunchSession(storageID: storage, arguments: ["-AppleInterfaceStyle", "Light"])
        XCTAssertTrue(AereSettings.shared.autoPictureInPicture, "The switch survives a relaunch")
        let (again, _) = sm_openSettings(page: "browsing")
        defer { again.orderOut(nil) }
        let againToggle = try XCTUnwrap(driver.findView(identifier: "aere.settings.autoPiPToggle", in: again) as? ScribbleToggle)
        XCTAssertTrue(againToggle.isOn)
        XCTAssertFalse(NSApp.isActive)
    }

    // MARK: - From AdversarialShortcutsSearchPiPE2ETests

    // (M13b QA) Adversarial tests for custom shortcuts, ⇧⌘C Copy URL, Command Bar site search and auto picture in
    // picture: keys macOS or text editing own, tampered defaults, swap chains, ⌃ bindings in Little Arc, odd page
    // addresses (credentials, huge data: URLs, error and crashed pages, splits), hostile site-search templates and
    // queries, and auto-PiP with muted, ended, framed, rapidly switched and closed videos.
    //
    // Fixture server only. Auto-PiP runs with `AutoPictureInPicture.recordsInsteadOfPresenting`: the page is asked
    // which video it would put in picture in picture (a dry run of the same `enterPiP` the real request uses), and the
    // closes are counted, so no PiP window ever opens on the desktop.

    // MARK: Helpers

    private var adv_bindings: ShortcutBindings { AereSettings.shared.shortcuts }

    private func registerPages() {
        fixtureServer.registerRoute("/m13b/field") { request in
            let n = URLComponents(string: "http://x/?\(request.query)")?.queryItems?.first { $0.name == "n" }?.value ?? "1"
            return .html("""
            <!doctype html><html><head><meta charset="utf-8"><title>Field \(n)</title></head>
            <body style="font: 16px sans-serif">
              <input id="field" type="text" style="font-size: 20px; width: 300px; padding: 8px">
              <p id="section">Copy me.</p>
            </body></html>
            """)
        }
        fixtureServer.registerRoute("/m13b/search") { request in
            .html("<!doctype html><html><head><meta charset=\"utf-8\"><title>Searched</title></head><body>ok</body></html>")
        }
        // A muted, autoplaying, looping "hero" video (the kind news and shop pages put behind their headlines).
        fixtureServer.registerRoute("/m13b/hero") { _ in
            .html("""
            <!doctype html><html><head><meta charset="utf-8"><title>Hero</title></head><body>
              <video id="hero" src="/media/sample.mp4" autoplay muted loop playsinline width="320" height="180"></video>
            </body></html>
            """)
        }
        // The hero plus the video the person actually plays (with sound).
        fixtureServer.registerRoute("/m13b/two-videos") { _ in
            .html("""
            <!doctype html><html><head><meta charset="utf-8"><title>Two Videos</title></head><body>
              <video id="hero" src="/media/sample.mp4" autoplay muted loop playsinline width="320" height="180"></video>
              <video id="main" src="/media/sample.mp4" loop playsinline width="320" height="180"></video>
              <button id="play-main" onclick="document.getElementById('main').play()">Play</button>
            </body></html>
            """)
        }
        // A playing video inside a cross-origin frame.
        fixtureServer.registerRoute("/m13b/frame-video") { _ in
            .html("""
            <!doctype html><html><head><meta charset="utf-8"><title>Frame Video</title></head><body>
              <video id="framed" src="/media/sample.mp4" autoplay loop playsinline width="320" height="180"></video>
            </body></html>
            """)
        }
        let frameURL = fixtureURL("/m13b/frame-video", secondary: true).absoluteString
        fixtureServer.registerRoute("/m13b/iframe-video") { _ in
            .html("""
            <!doctype html><html><head><meta charset="utf-8"><title>Framed</title></head><body>
              <iframe id="frame" src="\(frameURL)" width="400" height="260"></iframe>
            </body></html>
            """)
        }
    }

    private func adv_fieldURL(_ n: Int, extra: String = "") -> URL { fixtureURL("/m13b/field?n=\(n)\(extra)") }

    @discardableResult
    private func adv_pressCopyURL(in window: NSWindow) -> Bool {
        driver.sendKeyEquivalent(characters: "C", modifierFlags: [.command, .shift], keyCode: 8, in: window)
    }

    private func menuItems(_ menu: NSMenu?) -> [NSMenuItem] {
        (menu?.items ?? []).flatMap { [$0] + menuItems($0.submenu) }
    }

    private func adv_menuItem(_ title: String) -> NSMenuItem? {
        menuItems(NSApp.mainMenu).first { $0.title == title && $0.submenu == nil }
    }

    /// A window hosting the Settings pages, as the Settings scene shows them.
    private func adv_openSettings(page: String, dark: Bool = false) -> (NSWindow, AereSettingsTabsView) {
        let view = AereSettingsTabsView(frame: NSRect(origin: .zero, size: AereSettingsTabsView.size))
        let window = NSWindow(contentRect: view.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.animationBehavior = .none
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        window.contentView = view
        window.orderBack(nil)
        XCTAssertTrue(driver.pressElement(identifier: "aere.settings.tab.\(page)", in: window))
        view.layoutSubtreeIfNeeded()
        return (window, view)
    }

    private func adv_click(_ view: NSView, in window: NSWindow) {
        window.contentView?.layoutSubtreeIfNeeded()
        view.scrollToVisible(view.bounds)
        window.contentView?.layoutSubtreeIfNeeded()
        let point = view.convert(NSPoint(x: view.bounds.midX, y: view.bounds.midY), to: nil)
        driver.clickInWindow(at: point, in: window)
    }

    private func adv_startRecording(_ shortcut: BrowserShortcut, in editor: ShortcutsEditorView, window: NSWindow) throws {
        let field = try recorder(shortcut, in: editor)
        adv_click(field, in: window)
        XCTAssertTrue(field.isRecording, "Clicking the \(shortcut.title) recorder starts recording")
    }

    /// A key-down the way the keyboard sends it (real key code, the character the layout produced).
    private func keyEvent(_ characters: String, ignoring: String? = nil, keyCode: UInt16,
                          modifiers: NSEvent.ModifierFlags, in window: NSWindow) throws -> NSEvent {
        try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers,
                                       timestamp: ProcessInfo.processInfo.systemUptime,
                                       windowNumber: window.windowNumber, context: nil, characters: characters,
                                       charactersIgnoringModifiers: ignoring ?? characters, isARepeat: false,
                                       keyCode: keyCode))
    }

    /// Records `event` into `shortcut`'s recorder: ⌘ / ⌃ combos as key equivalents (as AppKit sends them),
    /// everything else as a key-down.
    private func record(_ event: NSEvent, for shortcut: BrowserShortcut, in editor: ShortcutsEditorView,
                        window: NSWindow) throws {
        try adv_startRecording(shortcut, in: editor, window: window)
        let flags = event.modifierFlags
        if flags.contains(.command) || flags.contains(.control) {
            if !window.performKeyEquivalent(with: event) { window.sendEvent(event) }
        } else {
            window.sendEvent(event)
        }
        XCTAssertFalse(try recorder(shortcut, in: editor).isRecording, "The recorder took the key")
    }

    private func assertEveryComboBoundOnce(_ label: String, file: StaticString = #filePath, line: UInt = #line) {
        var seen: [KeyCombo: BrowserShortcut] = [:]
        for shortcut in BrowserShortcut.all {
            for combo in adv_bindings.combos(for: shortcut) {
                XCTAssertNil(seen[combo], "\(label): \(combo.display) is bound once", file: file, line: line)
                seen[combo] = shortcut
                XCTAssertEqual(adv_bindings.shortcut(for: combo), shortcut, "\(label): \(combo.display)", file: file, line: line)
            }
        }
    }

    // MARK: Shortcuts: keys that must never be bound

    private func browserWindowForKeys() throws -> NSWindow { try XCTUnwrap(try browser.window) }

    // MARK: Auto picture in picture (recorded, no PiP window)

    private func enters(_ auto: AutoPictureInPicture, _ id: UUID) -> Int {
        auto.events.filter { $0.itemID == id && $0.kind == .enter }.count
    }

    private func lastCandidate(of tab: BrowserTabHandle) async -> String? {
        await (tab as? WebKitTab)?.evaluateInAereWorld("return window.__aereMedia.lastPiPCandidate || '';") as? String
    }

    // MARK: Copy URL

    /// Copy URL from odd places: an address with a user name and password (stripped), a fragment (kept), a 2 MB
    /// data: URL (fast, the toast stays small), about:blank, an error page, a crashed page, the focused pane of a
    /// split, a window with nothing selected; twenty-five presses in a row reuse one toast; right-to-left text in the
    /// address; only the session's private pasteboard is written.
    private func adv_CopyURLFromOddPagesSplitsAndRapidPresses() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        registerPages()
        let browser = try browser
        XCTAssertNotEqual(URLCopier.pasteboard.name, NSPasteboard.general.name)

        // Credentials in the address are never copied.
        var parts = URLComponents(url: adv_fieldURL(51), resolvingAgainstBaseURL: false)!
        parts.user = "alice"
        parts.password = "s3cret"
        let withCredentials = try XCTUnwrap(parts.url)
        let credTab = browser.openTab(url: withCredentials)
        let credLoaded = await waitForLoad(of: credTab, title: "Field 51")
        XCTAssertTrue(credLoaded)
        print("M13B-QA credentials tab URL: \(credTab.state.url?.absoluteString ?? "nil")")
        XCTAssertTrue(adv_pressCopyURL(in: window))
        let copiedCred = try XCTUnwrap(copiedString)
        XCTAssertFalse(copiedCred.contains("s3cret"), "The password isn't copied: \(copiedCred)")
        XCTAssertFalse(copiedCred.contains("alice@"), "The user name isn't copied: \(copiedCred)")
        XCTAssertTrue(copiedCred.hasSuffix("/m13b/field?n=51"), copiedCred)
        XCTAssertFalse(URLCopier.pasteboard.string(forType: .URL)?.contains("s3cret") ?? true)
        XCTAssertFalse(browser.copiedToast?.detail.contains("s3cret") ?? true, "…nor shown")

        // A fragment is part of the address.
        let fragment = try await openTabAndWait(adv_fieldURL(52, extra: "#section"))
        XCTAssertTrue(adv_pressCopyURL(in: window))
        XCTAssertEqual(copiedString, fragment.state.url?.absoluteString)
        XCTAssertTrue(copiedString?.hasSuffix("#section") ?? false)

        // A 2 MB data: URL copies quickly and the toast shows a short middle-cut form.
        let big = "data:text/html,<title>Big</title>" + String(repeating: "a", count: 2_000_000)
        let bigTab = browser.openTab(url: URL(string: big)!)
        let bigLoaded = await waitForLoad(of: bigTab, title: "Big", timeout: 15)
        XCTAssertTrue(bigLoaded)
        let started = Date()
        XCTAssertTrue(adv_pressCopyURL(in: window))
        let elapsed = Date().timeIntervalSince(started)
        print("M13B-QA-METRIC copy-2MB-data-url=\(Int(elapsed * 1000))ms")
        XCTAssertLessThan(elapsed, 0.5, "Copying a 2 MB address doesn't stall the window")
        XCTAssertEqual(copiedString?.count, bigTab.state.url?.absoluteString.count, "The whole address is copied")
        let toast = try XCTUnwrap(browser.copiedToast)
        XCTAssertLessThanOrEqual(toast.detail.count, 1000, "The toast holds a short form, not 2 MB")
        XCTAssertLessThanOrEqual((toast.accessibilityValue() as? String)?.count ?? 0, 1100)
        browser.closeTab(id: bigTab.id)

        // about:blank copies as itself.
        let blank = browser.openTab(url: URL(string: "about:blank")!)
        _ = await waitUntil { !blank.state.isLoading }
        browser.selectTab(id: blank.id)
        XCTAssertTrue(adv_pressCopyURL(in: window))
        print("M13B-QA about:blank copied: \(copiedString ?? "nil"), toast: \(browser.copiedToast?.title ?? "")")

        // An error page: the address that failed is what the person sees and wants.
        let unreachable = URL(string: "http://127.0.0.1:1/m13b/unreachable")!
        let failed = browser.openTab(url: unreachable)
        let failedShown = await waitUntil(timeout: 10) { failed.state.navigationFailure != nil }
        XCTAssertTrue(failedShown)
        print("M13B-QA error tab URL: \(failed.state.url?.absoluteString ?? "nil")")
        XCTAssertTrue(adv_pressCopyURL(in: window))
        XCTAssertEqual(copiedString, unreachable.absoluteString, "An error page copies the address that failed")
        XCTAssertTrue(browser.copiedToast?.isSuccess ?? false)

        // A crashed page still has its address.
        let crashing = try await openTabAndWait(adv_fieldURL(53))
        let pid = try XCTUnwrap(try webView(of: crashing).value(forKey: "_webProcessIdentifier") as? Int32)
        kill(pid, SIGKILL)
        let crashed = await waitUntil(timeout: 10) { crashing.state.isCrashed }
        XCTAssertTrue(crashed)
        XCTAssertTrue(adv_pressCopyURL(in: window))
        XCTAssertEqual(copiedString, adv_fieldURL(53).absoluteString, "A crashed page copies its address")

        // Split View: the focused pane's page.
        let left = try await openTabAndWait(adv_fieldURL(54))
        let right = try await openTabAndWait(adv_fieldURL(55))
        browser.selectTab(id: left.id)
        XCTAssertTrue(browser.addToSplit(right.id))
        XCTAssertTrue(adv_pressCopyURL(in: window))
        XCTAssertEqual(copiedString, right.state.url?.absoluteString, "The focused pane (the added one)")
        browser.focusPane(0)
        XCTAssertTrue(adv_pressCopyURL(in: window))
        XCTAssertEqual(copiedString, left.state.url?.absoluteString, "Focus moved to the left pane")
        browser.unsplitCurrent()

        // Right-to-left text in the address (percent-encoded, as Safari copies it); snapshot in Dark.
        let rtl = try await openTabAndWait(adv_fieldURL(56, extra: "&t=" + "مرحبا بالعالم".addingPercentEncoding(
            withAllowedCharacters: .urlQueryAllowed)!))
        XCTAssertTrue(adv_pressCopyURL(in: window))
        XCTAssertEqual(copiedString, rtl.state.url?.absoluteString)
        window.appearance = NSAppearance(named: .darkAqua)
        saveSnapshot(of: browser.rootView, "m13b-qa-copied-toast-rtl-dark")
        window.appearance = NSAppearance(named: .aqua)
        saveSnapshot(of: browser.rootView, "m13b-qa-copied-toast-rtl-light")

        // Twenty-five presses in a row: one toast, re-shown each time, gone after the last.
        let shownBefore = toast.shownCount
        for _ in 0..<25 { adv_pressCopyURL(in: window) }
        XCTAssertEqual(browser.rootView.subviews.filter { $0 is CopiedToastView }.count, 1, "One toast, never a stack")
        XCTAssertEqual(toast.shownCount, shownBefore + 25)
        XCTAssertFalse(toast.isHidden)
        let gone = await waitUntil(timeout: 4) { toast.isHidden }
        XCTAssertTrue(gone)

        // Nothing selected (the start page): nothing to copy, the pasteboard keeps the last copy.
        let last = copiedString
        browser.deselectAll()
        XCTAssertNil(browser.urlToCopy)
        XCTAssertTrue(adv_pressCopyURL(in: window))
        XCTAssertEqual(copiedString, last)
        XCTAssertEqual(toast.title, "Nothing to copy")
        XCTAssertNotEqual(URLCopier.pasteboard.name, NSPasteboard.general.name)
        XCTAssertFalse(NSApp.isActive)
    }

    // MARK: Shortcuts: swap chains, unbinding, several windows

    /// A → B → C swap cycle keeps every key on one shortcut and the menu bar in step; unbinding New Tab makes ⌘T do
    /// nothing; a second window gets a rebinding at once; the cycle survives a relaunch; a recorder whose window
    /// closes stops recording.
    private func adv_SwapCyclesUnbindSecondWindowRelaunchAndClosedRecorder() async throws {
        let storage = UUID()
        var window = relaunchSession(storageID: storage, arguments: ["-AppleInterfaceStyle", "Light"])
        registerPages()
        var browser = try browser
        _ = try await openTabAndWait(adv_fieldURL(1))

        // New Tab ⇄ Reload, then Reload ⇄ Open Location, then Open Location ⇄ New Tab.
        XCTAssertNil(adv_bindings.bind(KeyCombo("r", .command), to: .newTab, swapping: true))
        XCTAssertNil(adv_bindings.bind(KeyCombo("l", .command), to: .reload, swapping: true))
        XCTAssertNil(adv_bindings.bind(KeyCombo("r", .command), to: .openLocation, swapping: true))
        assertEveryComboBoundOnce("After a cycle")
        let afterCycle = BrowserShortcut.all.map { adv_bindings.display(for: $0) }
        XCTAssertEqual(adv_bindings.display(for: .newTab), "⌘T")
        XCTAssertEqual(adv_bindings.display(for: .reload), "⌘L")
        XCTAssertEqual(adv_bindings.display(for: .openLocation), "⌘R")
        XCTAssertEqual(adv_menuItem("Reload Page")?.keyEquivalent, "l")
        XCTAssertEqual(adv_menuItem("Open Location…")?.keyEquivalent, "r")
        // A cycle with two-key shortcuts: Next Tab (⌥⌘↓, ⌃⇥) ⇄ Previous Tab's ⌥⌘↑ ⇄ Zoom In's ⌘=.
        XCTAssertNil(adv_bindings.bind(KeyCombo("up", [.command, .option]), to: .nextTab, swapping: true))
        XCTAssertNil(adv_bindings.bind(KeyCombo("=", .command), to: .previousTab, swapping: true))
        XCTAssertNil(adv_bindings.bind(KeyCombo("down", [.command, .option]), to: .zoomIn, swapping: true))
        assertEveryComboBoundOnce("Two-key cycle")

        // Unbind New Tab: ⌘T does nothing from the window, and no menu item has it.
        adv_bindings.unbind(.newTab)
        let commandT = try keyEvent("t", keyCode: 17, modifiers: .command, in: window)
        XCTAssertNil(BrowserShortcut.match(commandT))
        _ = window.performKeyEquivalent(with: commandT)
        XCTAssertNil(commandBarPanel(), "⌘T opens nothing once New Tab is unbound")
        XCTAssertFalse(menuItems(NSApp.mainMenu).contains {
            $0.keyEquivalent == "t" && $0.keyEquivalentModifierMask.intersection([.command, .shift, .option, .control]) == .command
        })

        // A second window gets a change made afterwards, at once.
        let second = try XCTUnwrap(AereAppController.shared.openBrowserWindow())
        let secondWindow = try XCTUnwrap(second.window)
        XCTAssertNil(adv_bindings.bind(KeyCombo("k", .command), to: .newTab))
        XCTAssertTrue(driver.sendKeyEquivalent(characters: "k", modifierFlags: .command, keyCode: 40, in: secondWindow))
        XCTAssertNotNil(commandBarPanel(), "⌘K opens the Command Bar in the second window")
        try commandBarCommand(#selector(NSResponder.cancelOperation(_:)))
        secondWindow.close()

        // Relaunch: the cycle (and ⌘K) come back exactly.
        let beforeRelaunch = BrowserShortcut.all.map { adv_bindings.display(for: $0) }
        XCTAssertNotEqual(beforeRelaunch, afterCycle)
        window = relaunchSession(storageID: storage, arguments: ["-AppleInterfaceStyle", "Light"])
        browser = try self.browser
        XCTAssertEqual(BrowserShortcut.all.map { adv_bindings.display(for: $0) }, beforeRelaunch)
        assertEveryComboBoundOnce("After relaunch")
        XCTAssertEqual(adv_menuItem("New Tab")?.keyEquivalent, "k")

        // A recorder whose Settings window closes while it listens stops listening (it would otherwise still say
        // "recording" and take the next key when the window comes back).
        let (settingsWindow, settings) = adv_openSettings(page: "shortcuts")
        let editor = try XCTUnwrap(settings.currentPage as? ShortcutsEditorView)
        try adv_startRecording(.print, in: editor, window: settingsWindow)
        settingsWindow.close()
        XCTAssertFalse(try recorder(.print, in: editor).isRecording, "Closing the window ends recording")
        XCTAssertNotEqual(try recorder(.print, in: editor).accessibilityValue() as? String, "recording")
        settingsWindow.orderBack(nil)
        let commandW = try keyEvent("w", keyCode: 13, modifiers: .command, in: settingsWindow)
        _ = settingsWindow.performKeyEquivalent(with: commandW)
        XCTAssertEqual(adv_bindings.display(for: .print), "⌘P", "Nothing recorded after the window came back")
        settingsWindow.orderOut(nil)

        adv_bindings.resetAll()
        XCTAssertFalse(adv_bindings.hasCustomisations)
        _ = window
        _ = browser
        XCTAssertFalse(NSApp.isActive)
    }

    /// macOS's own keys (Quit, Hide, app switcher, Spotlight, window cycling, Settings, Full Screen, Force Quit, Log
    /// Out, screenshots to the clipboard, VoiceOver, keyboard navigation) and the text-editing keys every field uses
    /// (⌘← / ⌘→ / ⌘↑ / ⌘↓, with ⇧ to select, ⌘⌫) are refused by the recorder with real key events and by the model;
    /// keys without ⌘ or ⌃ (plain, ⇧ only, ⌥ only, a bare F-key or arrow, fn + arrow) are refused; a non-US
    /// character records by its key; an unknown key beeps and changes nothing.
    private func adv_ReservedSystemAndTextEditingKeysAreRefusedWithRealKeys() throws {
        _ = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let (settingsWindow, settings) = adv_openSettings(page: "shortcuts")
        defer { settingsWindow.orderOut(nil) }
        let editor = try XCTUnwrap(settings.currentPage as? ShortcutsEditorView)
        let find = [KeyCombo("f", .command)]

        // (characters, key code, modifiers, what macOS uses it for)
        let reserved: [(String, UInt16, NSEvent.ModifierFlags, String)] = [
            ("q", 12, .command, "Quit"), ("h", 4, .command, "Hide"), ("h", 4, [.command, .option], "Hide Others"),
            ("m", 46, .command, "Minimise"), (",", 43, .command, "Settings"), ("\t", 48, .command, "App Switcher"),
            ("\t", 48, [.command, .shift], "App Switcher"), (" ", 49, .command, "Spotlight"),
            ("`", 50, .command, "Cycle Windows"), ("f", 3, [.control, .command], "Full Screen"),
            ("\u{1b}", 53, [.command, .option], "Force Quit"), ("q", 12, [.control, .command], "Lock Screen"),
            (" ", 49, [.control, .command], "Emoji & Symbols"), ("c", 8, .command, "Copy"), ("v", 9, .command, "Paste"),
            // Missing from the first table (lesson #229).
            ("q", 12, [.command, .shift], "Log Out"), ("q", 12, [.command, .shift, .option], "Log Out"),
            ("3", 20, [.control, .command, .shift], "Screenshot"), ("4", 20 + 1, [.control, .command, .shift], "Screenshot"),
            ("6", 22, [.command, .shift], "Screenshot"), ("\u{F708}", 96, .command, "VoiceOver"),
            ("\u{F708}", 96, [.command, .option], "Accessibility Shortcuts"),
            ("\u{1b}", 53, [.command, .option, .shift], "Force Quit"),
            ("\u{F705}", 120, .control, "Keyboard Navigation"), ("\u{F706}", 99, .control, "Keyboard Navigation"),
            ("\u{F708}", 96, .control, "Keyboard Navigation"),
            // Text editing in every field (address pill, Command Bar, page forms): binding these would take them away.
            ("\u{F702}", 123, .command, "Text Editing"), ("\u{F703}", 124, .command, "Text Editing"),
            ("\u{F700}", 126, .command, "Text Editing"), ("\u{F701}", 125, .command, "Text Editing"),
            ("\u{F702}", 123, [.command, .shift], "Text Editing"), ("\u{F703}", 124, [.command, .shift], "Text Editing"),
            ("\u{7f}", 51, .command, "Text Editing"),
        ]
        for (characters, keyCode, modifiers, owner) in reserved {
            let event = try keyEvent(characters, keyCode: keyCode, modifiers: modifiers.union(
                keyCode >= 96 && keyCode <= 126 && characters.unicodeScalars.first!.value >= 0xF700 ? [.function] : []),
                in: settingsWindow)
            let combo = try XCTUnwrap(KeyCombo(event: event), "\(characters) \(keyCode) is a key Aere can name")
            try record(event, for: .find, in: editor, window: settingsWindow)
            let message = editor.banner.isHidden ? "" : editor.banner.accessibilityValue() as? String ?? ""
            XCTAssertTrue(message.contains("reserved"), "\(combo.display) (\(owner)) is refused: “\(message)”")
            XCTAssertTrue(message.hasPrefix(combo.display), "The message names \(combo.display): “\(message)”")
            XCTAssertEqual(adv_bindings.combos(for: .find), find, "\(combo.display) didn't bind")
            if case .reserved? = adv_bindings.problem(for: combo, binding: .reader) {} else {
                XCTFail("The model refuses \(combo.display) for every shortcut")
            }
            adv_bindings.reset(.find)
        }
        saveSnapshot(of: settings, "m13b-qa-shortcuts-reserved-light")
        settingsWindow.appearance = NSAppearance(named: .darkAqua)
        saveSnapshot(of: settings, "m13b-qa-shortcuts-reserved-dark")
        settingsWindow.appearance = NSAppearance(named: .aqua)

        // Without ⌘ or ⌃: plain, ⇧ only, ⌥ only, a bare F-key, an arrow, fn + arrow, Return, Space.
        let typing: [(String, UInt16, NSEvent.ModifierFlags)] = [
            ("k", 40, []), ("K", 40, .shift), ("˚", 40, .option), ("\u{F708}", 96, .function),
            ("\u{F703}", 124, [.function, .numericPad]), ("\u{F703}", 124, [.shift, .function, .numericPad]),
            ("\r", 36, []), (" ", 49, .shift),
        ]
        for (characters, keyCode, modifiers) in typing {
            let event = try keyEvent(characters, keyCode: keyCode, modifiers: modifiers, in: settingsWindow)
            try record(event, for: .find, in: editor, window: settingsWindow)
            let message = editor.banner.accessibilityValue() as? String ?? ""
            XCTAssertTrue(message.hasSuffix("types text. Shortcuts need ⌘ or ⌃."), "\(characters): “\(message)”")
            XCTAssertEqual(adv_bindings.combos(for: .find), find)
        }

        // A non-US character records by the key it is on: ⌘é on an AZERTY keyboard is the "2" key, which Tab 2 owns
        // (macOS menus treat it the same way). Keep Current leaves it.
        try record(try keyEvent("é", keyCode: 19, modifiers: .command, in: settingsWindow), for: .find, in: editor,
                   window: settingsWindow)
        XCTAssertEqual(editor.pendingConflict?.other, .selectTab(2))
        XCTAssertTrue(driver.pressElement(identifier: "aere.shortcutsEditor.keep", in: settingsWindow))
        // AZERTY's number row types & é " ' ( § è ! ç à and the digits with ⇧: ⌘& is ⌘1 (Tab 1), not ⌘7 (the ANSI
        // key that types & with ⇧), and ⌘( is ⌘5, ⌘! is ⌘8 (lesson #239). ⇧ held on ANSI still folds ⇧⌘! to ⇧⌘1.
        let azerty: [(String, UInt16, Int)] = [("&", 18, 1), ("\"", 20, 3), ("(", 23, 5), ("!", 28, 8)]
        for (character, keyCode, digit) in azerty {
            let event = try keyEvent(character, keyCode: keyCode, modifiers: .command, in: browserWindowForKeys())
            XCTAssertEqual(KeyCombo(event: event), KeyCombo("\(digit)", .command), "⌘\(character) on AZERTY")
            XCTAssertEqual(BrowserShortcut.match(event), .selectTab(digit), "⌘\(character) selects Tab \(digit)")
        }
        XCTAssertEqual(KeyCombo(keyCode: 21, characters: "'", flags: .command, shiftedCharacters: "4"), KeyCombo("4", .command),
                       "AZERTY's ' key types 4 with ⇧: ⌘' there is ⌘4")
        XCTAssertEqual(KeyCombo(keyCode: 19, characters: "é", flags: .command, shiftedCharacters: "2"), KeyCombo("2", .command))
        XCTAssertEqual(KeyCombo(keyCode: 21, characters: "'", flags: .command, shiftedCharacters: "\""), KeyCombo("'", .command),
                       "On ANSI ⌘' stays ⌘'")
        let shiftedBang = try keyEvent("!", keyCode: 18, modifiers: [.command, .shift], in: settingsWindow)
        XCTAssertEqual(KeyCombo(event: shiftedBang), KeyCombo("1", [.command, .shift]))
        let keypadPlus = try keyEvent("+", keyCode: 69, modifiers: [.command, .numericPad], in: settingsWindow)
        XCTAssertEqual(BrowserShortcut.match(keypadPlus), .zoomIn, "⌘ keypad + still zooms in")

        // ⌥⌘E: ⌥E is a dead key (no character), so the key code names it.
        try record(try keyEvent("", ignoring: "´", keyCode: 14, modifiers: [.command, .option], in: settingsWindow),
                   for: .find, in: editor, window: settingsWindow)
        XCTAssertEqual(adv_bindings.combos(for: .find), [KeyCombo("e", [.command, .option])])
        XCTAssertEqual(try recorder(.find, in: editor).displayText, "⌥⌘E")
        let browserWindow = try XCTUnwrap(try browser.window)
        let deadKey = try keyEvent("", ignoring: "´", keyCode: 14, modifiers: [.command, .option], in: browserWindow)
        XCTAssertEqual(BrowserShortcut.match(deadKey), .find, "The dead-key press matches the binding it recorded")
        // A key Aere can't name (the ISO § key with ⌘) beeps and changes nothing.
        let beeps = AereSound.silencedBeeps
        try adv_startRecording(.find, in: editor, window: settingsWindow)
        let section = try keyEvent("§", keyCode: 10, modifiers: .command, in: settingsWindow)
        if !settingsWindow.performKeyEquivalent(with: section) { settingsWindow.sendEvent(section) }
        XCTAssertGreaterThan(AereSound.silencedBeeps, beeps, "An unknown key beeps")
        XCTAssertEqual(adv_bindings.combos(for: .find), [KeyCombo("e", [.command, .option])])
        try recorder(.find, in: editor).endRecording()
        adv_bindings.resetAll()
        XCTAssertFalse(NSApp.isActive)
    }

    // MARK: Shortcuts: tampered defaults

    /// `aere.shortcuts.custom` edited by hand: not a dictionary, a value of the wrong type next to good ones, thousands
    /// of unknown ids, two shortcuts claiming one key, a list whose every key is invalid, bad storage strings. Loading
    /// is safe, keeps every good entry, gives each key to one shortcut, and is the same every time.
    private func adv_TamperedStoredShortcutsLoadSafelyAndTheSameEveryTime() throws {
        _ = relaunchSession(storageID: nil)
        let defaults = AereSettings.shared.defaults
        let key = ShortcutBindings.storageKey
        func load() -> ShortcutBindings { ShortcutBindings(defaults: defaults) }

        // Not a dictionary at all.
        defaults.set("{not json", forKey: key)
        XCTAssertFalse(load().hasCustomisations)
        defaults.set(Data(repeating: 0xFF, count: 64), forKey: key)
        XCTAssertFalse(load().hasCustomisations)

        // A value of the wrong type doesn't cost the good entries.
        defaults.set(["newTab": ["1:k"], "reload": 5, "print": [7, "x"]] as [String: Any], forKey: key)
        XCTAssertEqual(load().combos(for: .newTab), [KeyCombo("k", .command)], "A good entry survives a bad neighbour")

        // Thousands of unknown ids around one real override: it is kept, whatever order the dictionary has.
        var huge: [String: [String]] = [:]
        for n in 0..<5_000 { huge["bogus-\(n)"] = ["1:k"] }
        huge["newTab"] = ["1:k"]
        defaults.set(huge, forKey: key)
        let started = Date()
        let loadedHuge = load()
        let elapsed = Date().timeIntervalSince(started)
        print("M13B-QA-METRIC tampered-shortcuts-5000 load=\(Int(elapsed * 1000))ms")
        XCTAssertLessThan(elapsed, 1.0)
        XCTAssertEqual(loadedHuge.combos(for: .newTab), [KeyCombo("k", .command)], "The real override isn't lost among 5,000 bogus ids")

        // Two shortcuts claiming ⌘K (and one taking Reopen Closed Tab's default): each key goes to one shortcut, in
        // the editor's order, every time.
        defaults.set(["reload": ["1:k"], "newTab": ["1:k"], "closeTab": ["3:t"]], forKey: key)
        var answers: Set<String> = []
        for _ in 0..<6 {
            let loaded = load()
            answers.insert("\(loaded.shortcut(for: KeyCombo("k", .command))!.id)/\(loaded.display(for: .reload))/"
                           + "\(loaded.display(for: .reopenClosedTab))/\(loaded.display(for: .closeTab))")
        }
        XCTAssertEqual(answers, ["newTab/None/None/⇧⌘T"], "Deterministic: New Tab (first in the editor) keeps ⌘K")

        // Every stored key invalid (⌘Q, a bare J, nonsense): the shortcut keeps its default instead of losing it.
        // An explicitly empty list is still "unbound".
        defaults.set(["find": ["1:q", "0:j", "99:f", "-1:f", "1:", "1:K", "1:+", "1:tabby"], "print": []],
                     forKey: key)
        let invalid = load()
        XCTAssertEqual(invalid.combos(for: .find), [KeyCombo("f", .command)], "Nothing valid stored: the default stays")
        XCTAssertEqual(invalid.combos(for: .print), [], "An empty list unbinds")

        // The live settings read the same: a relaunch with tampered values opens without trouble and Reset All
        // clears them.
        defaults.set(["reload": ["1:k"], "newTab": ["1:k"], "bogus": ["1:z"]], forKey: key)
        AereSettings.reload(for: AereAppController.shared.launchOptions)
        assertEveryComboBoundOnce("Tampered")
        XCTAssertEqual(adv_menuItem("New Tab")?.keyEquivalent, "k")
        XCTAssertEqual(adv_menuItem("Reload Page")?.keyEquivalent, "", "Reload lost ⌘K to New Tab and shows no key")
        adv_bindings.resetAll()
        XCTAssertNil(defaults.object(forKey: key))
        XCTAssertEqual(adv_menuItem("Reload Page")?.keyEquivalent, "r")
    }

    // MARK: Site search

    /// Exact percent-encoding of awkward queries (spaces, +, &, #, %, an already-encoded "%20", emoji, Hebrew,
    /// a newline, 10 000 characters) and the request the site receives; hostile templates refused; keywords that
    /// look like addresses or command words; Tab with nothing typed; Esc and a Space switch leave the mode;
    /// incognito searches too.
    private func adv_SiteSearchEncodingTemplatesKeywordsAndModeExits() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        registerPages()
        let browser = try browser
        let sites = AereSettings.shared.siteSearch
        let template = fixtureURL("/m13b/search").absoluteString + "?q=%s&again=%s"
        XCTAssertNil(sites.save(keyword: "fx", name: "Fixture", template: template))
        let fx = try XCTUnwrap(sites.engine(forKeyword: "FX"), "Keywords ignore case")

        // Exact encoding (only letters, digits and -._~ stay as they are; UTF-8 for the rest).
        let cases: [(String, String)] = [
            ("cats and dogs", "cats%20and%20dogs"), ("c++", "c%2B%2B"), ("a&b=c", "a%26b%3Dc"), ("#tag", "%23tag"),
            ("100%", "100%25"), ("%20", "%2520"), ("🐱", "%F0%9F%90%B1"), ("שלום", "%D7%A9%D7%9C%D7%95%D7%9D"),
            ("é", "%C3%A9"), ("a\nb", "a%0Ab"), ("  padded  ", "padded"), ("../../etc", "..%2F..%2Fetc"),
            ("?x=1/y", "%3Fx%3D1%2Fy"), ("user@host", "user%40host"),
        ]
        for (query, encoded) in cases {
            let url = try XCTUnwrap(fx.url(for: query), "A URL for \(query.debugDescription)")
            XCTAssertEqual(url.absoluteString, template.replacingOccurrences(of: "%s", with: encoded), query.debugDescription)
            XCTAssertEqual(url.host(), fixtureURL("/").host(), "The query never changes the site")
        }
        XCTAssertNil(fx.url(for: "   \n "), "Nothing typed: no URL")
        let long = String(repeating: "x", count: 10_000)
        XCTAssertEqual(fx.url(for: long)?.query(percentEncoded: true)?.count, ("q=" + long + "&again=" + long).count)

        // Hostile or broken templates are refused.
        let refused: [(String, SiteSearchEngine.Problem)] = [
            ("javascript:alert(%s)", .templateNotWeb), ("data:text/html,%s", .templateNotWeb),
            ("%s://example.com/", .templateNotWeb), ("https://%s/", .templateQueryInHost),
            ("https://%s.example.com/", .templateQueryInHost), ("https://example.com%s", .templateQueryInHost),
            ("https://u:%s@example.com/", .templateQueryInHost), ("https://%s@example.com/", .templateQueryInHost),
            ("https://example.com:%s/", .templateNotWeb), ("file:///tmp/%s", .templateNotWeb),
            ("ftp://example.com/%s", .templateNotWeb), ("https:///%s", .templateNotWeb),
            ("https://example.com/", .templateMissingQuery), ("https://example.com/" + String(repeating: "a", count: 2050) + "%s", .templateTooLong),
        ]
        for (bad, problem) in refused {
            XCTAssertEqual(sites.save(keyword: "bad", name: "Bad", template: bad), problem, bad)
        }
        // "%%s" leaves a stray "%" in front of the query: the first characters of the search would be read as an
        // escape (lesson #231).
        XCTAssertEqual(sites.save(keyword: "pct", name: "Percent", template: "https://example.com/?q=%%s"),
                       .templateStrayPercent, "A % right before %s is refused")
        XCTAssertEqual(sites.save(keyword: "pct", name: "Percent", template: "https://example.com/?q=%s&x=%"),
                       .templateStrayPercent)
        XCTAssertEqual(sites.save(keyword: "pct", name: "Percent", template: "https://example.com/?q=%s&x=%zz"),
                       .templateStrayPercent)
        XCTAssertNil(sites.save(keyword: "esc", name: "Escapes", template: "https://example.com/a%20b?q=%s&l=en%2Dus"),
                     "Real escapes are fine")
        XCTAssertEqual(sites.engine(forKeyword: "esc")?.url(for: "x y")?.absoluteString,
                       "https://example.com/a%20b?q=x%20y&l=en%2Dus")
        XCTAssertNil(sites.engine(forKeyword: "bad"))

        // Typed keywords: case, an address-like keyword, a command word.
        XCTAssertNil(sites.save(keyword: "gh.com", name: "Dotted", template: template))
        XCTAssertNil(sites.save(keyword: "history", name: "History Site", template: template))
        XCTAssertTrue(driver.sendKeyEquivalent(characters: "t", modifierFlags: .command, keyCode: 17, in: window))
        let panel = try XCTUnwrap(commandBarPanel())
        let bar = browser.commandBar
        driver.typeKeys("gh.com", in: panel)
        XCTAssertEqual(bar.suggestions.first?.kind, .address, "Return still opens gh.com as an address")
        XCTAssertTrue(bar.suggestions.contains { $0.title == "Search Dotted" })
        driver.pressKey("\t", keyCode: 48, in: panel)
        XCTAssertEqual(bar.siteSearch?.name, "Dotted", "Tab after an address-like keyword searches that site")
        driver.pressKey("\u{7f}", keyCode: 51, in: panel)
        XCTAssertNil(bar.siteSearch)
        bar.input.stringValue = ""
        try typeInCommandBar("HISTORY")
        XCTAssertEqual(bar.suggestions.first?.kind, .command, "The History command stays first for Return")
        XCTAssertTrue(bar.suggestions.contains { $0.title == "Search History Site" })
        driver.pressKey("\t", keyCode: 48, in: panel)
        XCTAssertEqual(bar.siteSearch?.name, "History Site", "Tab enters the site search (Down reaches the rest)")

        // Tab with nothing typed stays in the mode, no rows; Esc closes the bar, and the next bar is normal.
        driver.pressKey("\t", keyCode: 48, in: panel)
        XCTAssertNotNil(bar.siteSearch)
        XCTAssertTrue(bar.suggestions.isEmpty)
        driver.pressKey("\u{1b}", keyCode: 53, in: panel)
        XCTAssertNil(commandBarPanel())
        XCTAssertTrue(driver.sendKeyEquivalent(characters: "t", modifierFlags: .command, keyCode: 17, in: window))
        XCTAssertNil(bar.siteSearch, "A new bar starts normal")
        XCTAssertTrue(driver.findView(identifier: "aere.commandBarSiteChip", in: try XCTUnwrap(commandBarPanel()))?.isHidden ?? true)

        // In the mode, a Space switch (from the sidebar) closes the bar; the next one is normal.
        driver.typeKeys("fx", in: try XCTUnwrap(commandBarPanel()))
        driver.pressKey("\t", keyCode: 48, in: try XCTUnwrap(commandBarPanel()))
        XCTAssertEqual(bar.siteSearch?.keyword, "fx")
        let second = try browser.workspace.createSpace(name: "Second", theme: .blue)
        browser.switchToSpace(second.id)
        if commandBarPanel() != nil { try commandBarCommand(#selector(NSResponder.cancelOperation(_:))) }
        XCTAssertTrue(driver.sendKeyEquivalent(characters: "t", modifierFlags: .command, keyCode: 17, in: window))
        XCTAssertNil(bar.siteSearch)

        // The real request: everything typed arrives exactly as encoded, in both %s.
        driver.typeKeys("fx", in: try XCTUnwrap(commandBarPanel()))
        driver.pressKey("\t", keyCode: 48, in: try XCTUnwrap(commandBarPanel()))
        try typeInCommandBar("c++ & #1 100% 🐱 שלום")
        driver.pressReturn(in: try XCTUnwrap(commandBarPanel()))
        let opened = try XCTUnwrap(browser.selectedTab)
        let loaded = await waitForLoad(of: opened, title: "Searched")
        XCTAssertTrue(loaded)
        let request = try XCTUnwrap(fixtureServer.recordedRequests.last { $0.path == "/m13b/search" })
        let expected = "c%2B%2B%20%26%20%231%20100%25%20%F0%9F%90%B1%20%D7%A9%D7%9C%D7%95%D7%9D"
        XCTAssertEqual(request.query, "q=\(expected)&again=\(expected)", "The site gets exactly the encoded query")

        // Incognito: the same keyword works; nothing is written to history.
        let incognito = AereAppController.shared.openIncognitoWindow()
        let incognitoWindow = try XCTUnwrap(incognito.window)
        XCTAssertTrue(driver.sendKeyEquivalent(characters: "t", modifierFlags: .command, keyCode: 17, in: incognitoWindow))
        let incognitoPanel = try XCTUnwrap(commandBarPanel())
        driver.typeKeys("fx", in: incognitoPanel)
        driver.pressKey("\t", keyCode: 48, in: incognitoPanel)
        XCTAssertEqual(incognito.commandBar.siteSearch?.keyword, "fx")
        driver.typeKeys("private query", in: incognitoPanel)
        driver.pressReturn(in: incognitoPanel)
        let privateTab = try XCTUnwrap(incognito.selectedTab)
        let privateLoaded = await waitForLoad(of: privateTab, title: "Searched")
        XCTAssertTrue(privateLoaded)
        XCTAssertNil(incognito.commandBar.historyProvider, "Incognito's bar has no history")
        incognitoWindow.performClose(nil)
        if let history = browser.commandBar.historyProvider {
            let hits = await history("private query")
            XCTAssertTrue(hits.isEmpty, "The incognito search isn't in the profile's history")
        }
        XCTAssertFalse(NSApp.isActive)
    }

    /// `aere.siteSearch.engines` edited by hand: garbage, a list with javascript: / data: templates next to a good
    /// one, two engines sharing an id or a keyword, a huge list. Loading keeps only valid, unique engines (at most
    /// 64) quickly; deleting every engine is kept across a relaunch.
    private func adv_TamperedSiteSearchListLoadsSafelyAndEmptyListPersists() async throws {
        let storage = UUID()
        _ = relaunchSession(storageID: storage)
        let defaults = AereSettings.shared.defaults
        let key = SiteSearchSettings.storageKey
        func load() -> SiteSearchSettings { SiteSearchSettings(defaults: defaults) }
        func encode(_ engines: [[String: String]]) -> Data {
            try! JSONSerialization.data(withJSONObject: engines)
        }
        let good = "https://example.com/search?q=%s"
        let sharedID = UUID().uuidString

        defaults.set(Data("not json".utf8), forKey: key)
        XCTAssertEqual(load().engines, SiteSearchEngine.defaults, "Garbage: the shipped list")
        defaults.set("a string", forKey: key)
        XCTAssertEqual(load().engines, SiteSearchEngine.defaults)

        defaults.set(encode([
            ["id": UUID().uuidString, "keyword": "js", "name": "JS", "template": "javascript:alert('%s')"],
            ["id": UUID().uuidString, "keyword": "dt", "name": "Data", "template": "data:text/html,%s"],
            ["id": UUID().uuidString, "keyword": "host", "name": "Host", "template": "https://%s.evil.example/"],
            ["id": UUID().uuidString, "keyword": "OK", "name": "Good", "template": good],
            ["id": UUID().uuidString, "keyword": "ok", "name": "Duplicate keyword", "template": good],
            ["id": sharedID, "keyword": "one", "name": "One", "template": good],
            ["id": sharedID, "keyword": "two", "name": "Same id", "template": good],
        ]), forKey: key)
        let cleaned = load()
        XCTAssertEqual(cleaned.engines.map(\.keyword), ["ok", "one"],
                       "Only valid engines, one per keyword and one per id")
        XCTAssertEqual(Set(cleaned.engines.map(\.id)).count, cleaned.engines.count, "Ids are unique")

        // A huge list (20 000 engines, several MB) loads quickly and keeps 64.
        var huge: [[String: String]] = []
        for n in 0..<20_000 {
            huge.append(["id": UUID().uuidString, "keyword": "k\(n)", "name": "Site \(n)", "template": good])
        }
        let hugeData = encode(huge)
        defaults.set(hugeData, forKey: key)
        let started = Date()
        let loadedHuge = load()
        let elapsed = Date().timeIntervalSince(started)
        print("M13B-QA-METRIC tampered-site-search bytes=\(hugeData.count) load=\(Int(elapsed * 1000))ms")
        XCTAssertLessThanOrEqual(loadedHuge.engines.count, SiteSearchEngine.maxCount)
        XCTAssertLessThan(elapsed, 0.25, "A huge stored list doesn't stall the launch")

        // Delete every engine with the editor; the empty list survives a relaunch.
        defaults.removeObject(forKey: key)
        AereSettings.reload(for: AereAppController.shared.launchOptions)
        let (settingsWindow, settings) = adv_openSettings(page: "siteSearch")
        for engine in SiteSearchEngine.defaults {
            XCTAssertTrue(driver.pressElement(identifier: "aere.siteSearchEditor.delete.\(engine.keyword)", in: settingsWindow))
        }
        XCTAssertTrue(AereSettings.shared.siteSearch.engines.isEmpty)
        settings.layoutSubtreeIfNeeded()
        saveSnapshot(of: settings, "m13b-qa-site-search-empty-light")
        settingsWindow.orderOut(nil)
        let window = relaunchSession(storageID: storage)
        XCTAssertTrue(AereSettings.shared.siteSearch.engines.isEmpty, "Deleting everything is kept")
        XCTAssertTrue(driver.sendKeyEquivalent(characters: "t", modifierFlags: .command, keyCode: 17, in: window))
        let panel = try XCTUnwrap(commandBarPanel())
        driver.typeKeys("yt", in: panel)
        XCTAssertFalse(try browser.commandBar.suggestions.contains { $0.title == "Search YouTube" })
        driver.pressKey("\t", keyCode: 48, in: panel)
        XCTAssertNil(try browser.commandBar.siteSearch)
        try commandBarCommand(#selector(NSResponder.cancelOperation(_:)))
        XCTAssertFalse(NSApp.isActive)
    }

    /// Muted autoplaying hero videos stay in their page; with a hero and the video the person plays, the played one
    /// is chosen; audio, an ended video and a video in a cross-origin frame never pop out; rapid tab switching
    /// settles with nothing left in PiP; a split keeps both panes shown; a Peek or Little Arc doesn't count;
    /// turning the switch off mid-play still brings a popped-out video back; a closed tab is forgotten; incognito
    /// windows pop out too.
    private func adv_AutoPictureInPictureEdgeCasesRecordedWithoutAPiPWindow() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        registerPages()
        AutoPictureInPicture.recordsInsteadOfPresenting = true
        AereSettings.shared.setAutoPictureInPicture(true)
        let browser = try browser
        let auto = browser.autoPictureInPicture
        let other = try await openTabAndWait(adv_fieldURL(61))

        // A muted autoplay hero: plays, but leaving it doesn't pop it out.
        let hero = try await openTabAndWait(fixtureURL("/m13b/hero"))
        let heroPlaying = await waitUntil(timeout: 8) { hero.state.media?.isPlaying == true && hero.state.media?.isMuted == true }
        XCTAssertTrue(heroPlaying, "The muted hero autoplays")
        browser.selectTab(id: other.id)
        XCTAssertEqual(enters(auto, hero.id), 0, "A muted autoplay video stays in its page")

        // Hero + the video the person plays with sound: the played one is chosen.
        let two = try await openTabAndWait(fixtureURL("/m13b/two-videos"))
        _ = try await evaluateJavaScript("document.getElementById('play-main').click(); 0", in: webView(of: two))
        let mainPlaying = await waitUntilAsync(timeout: 8) {
            ((try? await self.evaluateJavaScript("!document.getElementById('main').paused", in: self.webView(of: two))) as? Bool) == true
        }
        XCTAssertTrue(mainPlaying)
        _ = await waitUntil(timeout: 3) { two.state.media?.canAutoPictureInPicture == true }
        browser.selectTab(id: other.id)
        XCTAssertEqual(enters(auto, two.id), 1, "The video with sound pops out")
        let twoAnswered = await waitUntil(timeout: 8) { auto.events.last { $0.itemID == two.id }?.result != nil }
        XCTAssertTrue(twoAnswered)
        XCTAssertEqual(auto.events.last { $0.itemID == two.id }?.result, "ok")
        let candidate = await lastCandidate(of: two)
        XCTAssertEqual(candidate, "main", "The played video, not the muted hero")
        browser.selectTab(id: two.id)
        XCTAssertTrue(auto.closeRequests.contains(two.id), "Back: the close is requested")
        browser.closeTab(id: two.id)

        // Audio never; an ended video never.
        let audio = try await openTabAndWait(fixtureURL("/media/audio"))
        try await startMediaPlayback(of: audio, button: "#play-audio")
        browser.selectTab(id: other.id)
        XCTAssertEqual(enters(auto, audio.id), 0, "Audio stays")
        browser.closeTab(id: audio.id)
        let ended = try await openTabAndWait(fixtureURL("/media/video"))
        _ = try await evaluateJavaScript("""
            (() => { const v = document.querySelector('video'); v.loop = false;
              v.addEventListener('loadedmetadata', () => { v.currentTime = Math.max(0, v.duration - 0.05); v.play(); });
              if (v.readyState >= 1) { v.currentTime = Math.max(0, v.duration - 0.05); v.play(); } return 0; })()
            """, in: webView(of: ended))
        let didEnd = await waitUntilAsync(timeout: 8) {
            ((try? await self.evaluateJavaScript("document.querySelector('video').ended", in: self.webView(of: ended))) as? Bool) == true
        }
        XCTAssertTrue(didEnd)
        _ = await waitUntil(timeout: 3) { ended.state.media?.isPlaying == false }
        browser.selectTab(id: other.id)
        XCTAssertEqual(enters(auto, ended.id), 0, "An ended video stays")
        browser.closeTab(id: ended.id)

        // A playing video in a cross-origin frame: the page script only sees the main frame, so nothing pops out.
        let framed = try await openTabAndWait(fixtureURL("/m13b/iframe-video"))
        try await Task.sleep(for: .milliseconds(800))
        browser.selectTab(id: other.id)
        XCTAssertEqual(enters(auto, framed.id), 0, "A framed video stays")
        browser.closeTab(id: framed.id)

        // Rapid switching: away and back sixteen times without waiting, then away. Every request is answered and,
        // back on the tab, nothing is left popped out.
        let video = try await openTabAndWait(fixtureURL("/media/video"))
        try await startMediaPlayback(of: video, button: "#play-video")
        _ = await waitUntil(timeout: 3) { video.state.media?.canAutoPictureInPicture == true }
        for _ in 0..<8 {
            browser.selectTab(id: other.id)
            browser.selectTab(id: video.id)
        }
        browser.selectTab(id: other.id)
        let allAnswered = await waitUntil(timeout: 10) {
            auto.events.filter { $0.itemID == video.id && $0.kind == .enter }.allSatisfy { $0.result != nil }
        }
        XCTAssertTrue(allAnswered)
        XCTAssertTrue(auto.poppedOut.contains(video.id))
        browser.selectTab(id: video.id)
        XCTAssertFalse(auto.poppedOut.contains(video.id), "Back on the tab: nothing left popped out")
        XCTAssertEqual(auto.events.last { $0.itemID == video.id }?.kind, .exit)
        print("M13B-QA-METRIC rapid-switch enters=\(enters(auto, video.id)) closes=\(auto.closeRequests.filter { $0 == video.id }.count)")

        // Already in picture in picture (the person used the mini-player's button): leaving doesn't ask again, and
        // coming back doesn't close the person's own PiP. (The page's report is played in; no PiP window opens.)
        let webKitVideo = try XCTUnwrap(video as? WebKitTab)
        let manualBefore = enters(auto, video.id)
        let closesBeforeManual = auto.closeRequests.count
        webKitVideo.didReceivePageMessage(["kind": "media", "present": true, "playing": true, "video": true,
                                           "pipAllowed": true, "autoPiP": true, "pip": true], isMainFrame: true)
        XCTAssertEqual(video.state.media?.isInPictureInPicture, true)
        browser.selectTab(id: other.id)
        XCTAssertEqual(enters(auto, video.id), manualBefore, "A video already in PiP isn't asked again")
        browser.selectTab(id: video.id)
        XCTAssertEqual(auto.closeRequests.count, closesBeforeManual, "The person's own PiP stays open")
        _ = await (video as? WebKitTab)?.evaluateInAereWorld("return window.__aereMedia.report();")
        let reported = await waitUntil(timeout: 3) { video.state.media?.isInPictureInPicture == false }
        XCTAssertTrue(reported)

        // Split View: both panes are shown, so moving focus between them pops nothing out; taking the video's pane
        // out does.
        let enteredBefore = enters(auto, video.id)
        XCTAssertTrue(browser.addToSplit(other.id))
        browser.focusPane(0)
        browser.focusPane(1)
        XCTAssertEqual(enters(auto, video.id), enteredBefore, "Focus moving between panes isn't leaving")
        browser.selectTab(id: other.id)
        browser.removeFocusedFromSplit()
        if browser.currentSplitGroup != nil { browser.unsplitCurrent() }
        browser.selectTab(id: video.id)
        // A Peek over the playing tab doesn't count as leaving it.
        let peekBefore = enters(auto, video.id)
        browser.showPeek(adv_fieldURL(62))
        _ = await waitUntil { browser.peek != nil }
        XCTAssertEqual(enters(auto, video.id), peekBefore, "A Fold over the video isn't leaving it")
        browser.dismissOverlay()
        _ = await waitUntil { browser.peek == nil }

        // The switch turned off while popped out: coming back still closes it.
        browser.selectTab(id: other.id)
        XCTAssertTrue(auto.poppedOut.contains(video.id))
        let closesBefore = auto.closeRequests.filter { $0 == video.id }.count
        AereSettings.shared.setAutoPictureInPicture(false)
        browser.selectTab(id: video.id)
        let closedWhileOff = await waitUntil(timeout: 8) { auto.closeRequests.filter { $0 == video.id }.count > closesBefore }
        XCTAssertTrue(closedWhileOff, "Off still brings it back")
        AereSettings.shared.setAutoPictureInPicture(true)

        // Closing a popped-out tab forgets it.
        browser.selectTab(id: other.id)
        XCTAssertTrue(auto.poppedOut.contains(video.id))
        browser.closeTab(id: video.id)
        XCTAssertFalse(auto.poppedOut.contains(video.id), "A closed tab isn't remembered as popped out")

        // Little Arc playing a video: switching tabs in the main window never touches it.
        let littleArc = try XCTUnwrap(AereAppController.shared.openLittleArc(url: fixtureURL("/media/video")))
        let arcLoaded = await waitForLoad(of: littleArc.tab, title: "Video Fixture")
        XCTAssertTrue(arcLoaded)
        try await startMediaPlayback(of: littleArc.tab, button: "#play-video")
        let third = try await openTabAndWait(adv_fieldURL(63))
        browser.selectTab(id: other.id)
        browser.selectTab(id: third.id)
        XCTAssertFalse(auto.events.contains { $0.itemID == littleArc.tab.id }, "Paper Plane's video stays")
        littleArc.window?.close()

        // Incognito windows pop out too (nothing is recorded anywhere but this window's controller).
        let incognito = AereAppController.shared.openIncognitoWindow()
        let privateVideo = incognito.openTab(url: fixtureURL("/media/video"))
        let privateLoaded = await waitForLoad(of: privateVideo, title: "Video Fixture")
        XCTAssertTrue(privateLoaded)
        try await startMediaPlayback(of: privateVideo, button: "#play-video")
        _ = await waitUntil(timeout: 3) { privateVideo.state.media?.canAutoPictureInPicture == true }
        let privateOther = incognito.openTab(url: adv_fieldURL(64))
        _ = await waitForLoad(of: privateOther, title: "Field 64")
        XCTAssertEqual(enters(incognito.autoPictureInPicture, privateVideo.id), 1, "Incognito pops out too")
        incognito.window?.performClose(nil)
        _ = window
        XCTAssertFalse(NSApp.isActive)
    }

    // MARK: Shortcuts: ⌃ bindings in fields, Little Arc and over cards

    /// A shortcut on a ⌃ key: works from a focused page field (and takes that key from the field, as Arc does), from
    /// a focused field in Little Arc (Copy URL), and over an open card; ⌃A unbound still reaches the page.
    private func adv_ControlBindingsInFieldsLittleArcAndOverCards() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        registerPages()
        let browser = try browser
        let tab = try await openTabAndWait(adv_fieldURL(41))
        let web = try webView(of: tab)
        let sidebar = try XCTUnwrap(driver.findView(identifier: "aere.sidebar", in: window))

        // Copy URL → ⌃⌥C, pressed as a plain key-down from a focused page field.
        XCTAssertNil(adv_bindings.bind(KeyCombo("c", [.control, .option]), to: .copyURL))
        window.makeFirstResponder(web)
        let clickedField = try await clickElement("#field", in: web)
        XCTAssertTrue(clickedField)
        driver.pressKey("c", keyCode: 8, modifiers: [.control, .option], in: window)
        XCTAssertEqual(copiedString, tab.state.url?.absoluteString, "⌃⌥C copies from a focused page field")

        // The same binding in Little Arc, from its focused page.
        let littleArc = try XCTUnwrap(AereAppController.shared.openLittleArc(url: adv_fieldURL(42)))
        let arcLoaded = await waitForLoad(of: littleArc.tab, title: "Field 42")
        XCTAssertTrue(arcLoaded)
        let panel = try XCTUnwrap(littleArc.window)
        let arcWeb = try webView(of: littleArc.tab)
        panel.makeFirstResponder(arcWeb)
        littleArc.pasteboard.clearContents()
        driver.pressKey("c", keyCode: 8, modifiers: [.control, .option], in: panel)
        XCTAssertEqual(littleArc.pasteboard.string(forType: .string), littleArc.tab.state.url?.absoluteString,
                       "⌃⌥C copies in Paper Plane too")
        panel.close()

        // ⌃A, unbound, reaches the page; bound to Toggle Sidebar it toggles the sidebar instead (documented: a ⌃
        // letter shortcut takes that key from text fields).
        _ = try await evaluateJavaScript("""
            window.__ctrlA = 0; document.getElementById('field').addEventListener('keydown',
              (e) => { if (e.ctrlKey && e.key === 'a') { window.__ctrlA++; } }); 0
            """, in: web)
        window.makeFirstResponder(web)
        let clickedAgain = try await clickElement("#field", in: web)
        XCTAssertTrue(clickedAgain)
        driver.pressKey("a", keyCode: 0, modifiers: .control, in: window)
        let reached = await waitUntilAsync(timeout: 3) {
            ((try? await self.evaluateJavaScript("window.__ctrlA", in: web)) as? Int) == 1
        }
        XCTAssertTrue(reached, "Unbound ⌃A reaches the page")
        XCTAssertFalse(sidebar.isHidden)
        XCTAssertNil(adv_bindings.bind(KeyCombo("a", .control), to: .toggleSidebar))
        driver.pressKey("a", keyCode: 0, modifiers: .control, in: window)
        let hidden = await waitUntil { sidebar.isHidden }
        XCTAssertTrue(hidden, "Bound ⌃A toggles the sidebar")
        let pageCount = try await evaluateJavaScript("window.__ctrlA", in: web) as? Int
        XCTAssertEqual(pageCount, 1, "…and the page didn't get it")
        driver.pressKey("a", keyCode: 0, modifiers: .control, in: window)
        let shown = await waitUntil { !sidebar.isHidden }
        XCTAssertTrue(shown)

        // Over an open card (History, with its search field focused) a rebound key still works.
        XCTAssertNil(adv_bindings.bind(KeyCombo("k", .command), to: .newTab))
        browser.run(.showHistory)
        XCTAssertNotNil(driver.findView(identifier: "aere.historyCard", in: window))
        XCTAssertTrue(driver.sendKeyEquivalent(characters: "k", modifierFlags: .command, keyCode: 40, in: window))
        XCTAssertNotNil(commandBarPanel(), "⌘K over the History card opens the Command Bar")
        try commandBarCommand(#selector(NSResponder.cancelOperation(_:)))
        adv_bindings.resetAll()
        XCTAssertFalse(NSApp.isActive)
    }

    // MARK: - From ShortcutsAuditE2ETests

    // (M10) Every `BrowserShortcut` pressed the way a person presses it — while a text field inside the page has
    // keyboard focus, so a shortcut the web view swallowed would show up here — plus the menu-bar items the SwiftUI
    // `.commands` add. Fixture server only (no network).
    //
    // Key equivalents go through `window.performKeyEquivalent` (where AppKit sends ⌘-keys first); ⌃⇥ and Esc go
    // through `window.sendEvent` (they aren't key equivalents), and typed text goes key by key to the focused field.

    private func aud_registerFieldPage() {
        fixtureServer.registerRoute("/m10/field") { request in
            let n = URLComponents(string: "http://x/?\(request.query)")?.queryItems?.first { $0.name == "n" }?.value ?? "1"
            return .html("""
            <!doctype html><html><head><meta charset="utf-8"><title>Field \(n)</title></head>
            <body style="font: 16px sans-serif">
              <div id="load-token">\(UUID().uuidString)</div>
              <input id="field" type="text" style="font-size: 20px; width: 300px; padding: 8px">
              <p>needle one, Needle two, needle three.</p>
              <a id="next" href="/m10/field?n=\((Int(n) ?? 1) + 1)">next</a>
            </body></html>
            """)
        }
    }

    private func aud_fieldURL(_ n: Int) -> URL { fixtureURL("/m10/field?n=\(n)") }

    /// Clicks into the page's field and types "abc" with real keys, proving the field has focus.
    private func aud_focusField(in tab: BrowserTabHandle, window: NSWindow) async throws {
        let web = try webView(of: tab)
        window.makeFirstResponder(web)
        _ = try await js("document.getElementById('field').value = ''; 0", in: tab)
        let clicked = try await clickElement("#field", in: web)
        XCTAssertTrue(clicked)
        let focused = await waitUntilAsync(timeout: 3) {
            ((try? await self.js("document.activeElement && document.activeElement.id", in: tab)) as? String) == "field"
        }
        XCTAssertTrue(focused, "A real click focuses the page's field")
        driver.typeKeys("abc", in: window)
        let typed = await waitUntilAsync(timeout: 3) {
            ((try? await self.js("document.getElementById('field').value", in: tab)) as? String) == "abc"
        }
        XCTAssertTrue(typed, "Real key presses type into the focused page field")
    }

    private func aud_fieldValue(_ tab: BrowserTabHandle) async -> String? {
        (try? await js("document.getElementById('field').value", in: tab)) as? String
    }

    private func key(_ characters: String, _ flags: NSEvent.ModifierFlags = .command, keyCode: UInt16 = 0,
                     in window: NSWindow) {
        XCTAssertTrue(driver.sendKeyEquivalent(characters: characters, modifierFlags: flags, keyCode: keyCode, in: window),
                      "Shortcut \(flags) \(characters) was handled")
    }

    private func matchLabel(_ window: NSWindow) -> String {
        (driver.findView(identifier: "aere.findMatchLabel", in: window) as? NSTextField)?.stringValue ?? ""
    }

    // MARK: (M13b) Live bindings

    /// A key event for `combo` the way a keyboard sends it (named keys by key code, others by character).
    private func event(for combo: KeyCombo, in window: NSWindow?) -> NSEvent? {
        let characters = combo.menuKeyEquivalent
        return NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: combo.modifiers.eventFlags,
                                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window?.windowNumber ?? 0,
                                context: nil, characters: characters, charactersIgnoringModifiers: characters,
                                isARepeat: false, keyCode: combo.namedKeyCode ?? 0)
    }

    /// Each shortcut's menu item (when it has one) shows its live binding's first combo, or no key when unbound.
    private func assertMenuMirrorsBindings(_ item: (String) -> NSMenuItem?, file: StaticString = #filePath,
                                           line: UInt = #line) {
        let bindings = AereSettings.shared.shortcuts
        for shortcut in BrowserShortcut.all {
            guard let title = shortcut.menuTitle, let menuItem = item(title) else { continue }
            let combo = bindings.combos(for: shortcut).first
            XCTAssertEqual(menuItem.keyEquivalent, combo?.menuKeyEquivalent ?? "",
                           "\(title) shows \(combo?.display ?? "no key")", file: file, line: line)
            if let combo {
                XCTAssertEqual(menuItem.keyEquivalentModifierMask.intersection([.command, .shift, .option, .control]),
                               combo.modifiers.eventFlags, "\(title)'s modifiers", file: file, line: line)
            }
        }
    }

    // MARK: Page-level shortcuts with a focused field

    private func aud_PageShortcutsFireWhileAPageFieldHasFocusAndTypeNothingIntoIt() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        aud_registerFieldPage()
        let browser = try browser
        let first = try await openTabAndWait(aud_fieldURL(1))
        _ = try await js("document.getElementById('next').click(); 0", in: first)
        let second = await waitForLoad(of: first, title: "Field 2")
        XCTAssertTrue(second)
        let tab = first
        try await aud_focusField(in: tab, window: window)

        // ⌘T / ⌘L open the Command Bar (⌘L prefilled with the page), and nothing lands in the page's field.
        key("t", in: window)
        XCTAssertNotNil(commandBarPanel(), "⌘T opens the Command Bar")
        XCTAssertEqual(browser.commandBar.mode, .newTab)
        try commandBarCommand(#selector(NSResponder.cancelOperation(_:)))
        XCTAssertNil(commandBarPanel())
        key("l", in: window)
        XCTAssertEqual(browser.commandBar.mode, .currentTab)
        XCTAssertEqual(browser.commandBar.input.stringValue, tab.state.url?.absoluteString, "⌘L shows the page's address")
        try commandBarCommand(#selector(NSResponder.cancelOperation(_:)))
        let untouched = await aud_fieldValue(tab)
        XCTAssertEqual(untouched, "abc", "Shortcuts never type into the page")

        // ⌘[ / ⌘] while the field has focus.
        try await aud_focusField(in: tab, window: window)
        key("[", in: window)
        let back = await waitForLoad(of: tab, title: "Field 1")
        XCTAssertTrue(back, "⌘[ goes back from a focused field")
        try await aud_focusField(in: tab, window: window)
        key("]", in: window)
        let forward = await waitForLoad(of: tab, title: "Field 2")
        XCTAssertTrue(forward, "⌘] goes forward from a focused field")

        // ⌘R reloads.
        try await aud_focusField(in: tab, window: window)
        let token = try await loadToken(of: tab)
        key("r", in: window)
        let reloaded = await waitUntilAsync(timeout: 10) {
            guard !tab.state.isLoading else { return false }
            return ((try? await self.loadToken(of: tab)) ?? token) != token
        }
        XCTAssertTrue(reloaded, "⌘R reloads from a focused field")

        // ⌘F, ⌘G, ⇧⌘G and Esc.
        try await aud_focusField(in: tab, window: window)
        key("f", in: window)
        XCTAssertTrue(browser.isFindBarVisible)
        driver.typeKeys("needle", in: window)
        let counted = await waitUntil { self.matchLabel(window) == "1 of 3" }
        XCTAssertTrue(counted, "Typed with real keys into the find field: \(matchLabel(window))")
        key("g", in: window)
        let next = await waitUntil { self.matchLabel(window) == "2 of 3" }
        XCTAssertTrue(next, "⌘G: \(matchLabel(window))")
        key("G", [.command, .shift], in: window)
        let previous = await waitUntil { self.matchLabel(window) == "1 of 3" }
        XCTAssertTrue(previous, "⇧⌘G steps back: \(matchLabel(window))")
        key("G", [.command, .shift], in: window)
        let wrapped = await waitUntil { self.matchLabel(window) == "3 of 3" }
        XCTAssertTrue(wrapped, "⇧⌘G wraps to the last match: \(matchLabel(window))")
        driver.pressKey("\u{1b}", keyCode: 53, in: window)
        XCTAssertFalse(browser.isFindBarVisible, "Esc closes the find bar")

        // ⌘= / ⌘− / ⌘0 from the field.
        try await aud_focusField(in: tab, window: window)
        key("=", in: window)
        XCTAssertEqual(tab.pageZoom, 1.1, accuracy: 0.001)
        key("-", in: window)
        key("-", in: window)
        XCTAssertEqual(tab.pageZoom, 0.9, accuracy: 0.001)
        key("0", in: window)
        XCTAssertEqual(tab.pageZoom, 1, accuracy: 0.001)

        // ⇧⌘R on a page that isn't an article: no Reader card.
        key("R", [.command, .shift], in: window)
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertNil(driver.findView(identifier: "aere.readerOverlay", in: window))

        // ⌥⌘I asks for the Web Inspector (recorded, never opened, under tests).
        let engine = try XCTUnwrap(browser.engine as? WebKitTabEngine)
        let before = engine.inspectorRequests.count
        key("i", [.command, .option], keyCode: 34, in: window)
        XCTAssertEqual(engine.inspectorRequests.count, before + 1)

        // ⌘S twice from the field.
        try await aud_focusField(in: tab, window: window)
        let sidebar = try XCTUnwrap(driver.findView(identifier: "aere.sidebar", in: window))
        key("s", in: window)
        let hidden = await waitUntil { sidebar.isHidden }
        XCTAssertTrue(hidden, "⌘S hides the sidebar from a focused field")
        key("s", in: window)
        let shown = await waitUntil { !sidebar.isHidden }
        XCTAssertTrue(shown)
        // (M12a) ⌘Y opens the History card; Esc closes it.
        try await aud_focusField(in: tab, window: window)
        key("y", keyCode: 16, in: window)
        let history = await waitUntil { self.driver.findView(identifier: "aere.historyCard", in: window) != nil }
        XCTAssertTrue(history, "⌘Y opens History from a focused field")
        driver.pressKey("\u{1b}", keyCode: 53, in: window)
        XCTAssertNil(driver.findView(identifier: "aere.historyCard", in: window), "Esc closes History")
        // (M12b) ⌘P prints and ⇧⌘S saves the page (to a temp folder through the engine's test hooks).
        let output = URL(fileURLWithPath: "/tmp/aere-m12b-audit-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: output) }
        engine.printResponder = { _ in output.appendingPathComponent("print.pdf") }
        engine.savePanelResponder = { output.appendingPathComponent($0.suggestedFilename) }
        try await aud_focusField(in: tab, window: window)
        var outputs = browser.pageOutputCount
        key("p", keyCode: 35, in: window)
        let printed = await waitUntil(timeout: 20) { browser.pageOutputCount > outputs }
        XCTAssertTrue(printed && browser.lastPageOutput == .printed, "⌘P prints from a focused field")
        XCTAssertTrue(FileManager.default.fileExists(atPath: output.appendingPathComponent("print.pdf").path))
        outputs = browser.pageOutputCount
        key("S", [.command, .shift], keyCode: 1, in: window)
        let saved = await waitUntil(timeout: 20) { browser.pageOutputCount > outputs }
        XCTAssertTrue(saved, "⇧⌘S saves the page from a focused field")
        XCTAssertEqual(browser.lastPageOutput, .saved(output.appendingPathComponent("\(tab.state.title).webarchive")))
        XCTAssertFalse(sidebar.isHidden, "⇧⌘S isn't ⌘S")
        let finalValue = await aud_fieldValue(tab)
        XCTAssertEqual(finalValue, "abc", "No shortcut typed into the page")
    }

    /// ⌘. stops a page that never finishes loading.
    private func aud_CommandPeriodStopsALoadingPage() async throws {
        let window = relaunchSession(storageID: nil)
        let browser = try browser
        let tab = browser.openTab(url: fixtureURL("/hang"))
        let loading = await waitUntil(timeout: 5) { tab.state.isLoading }
        XCTAssertTrue(loading)
        key(".", in: window)
        let stopped = await waitUntil(timeout: 5) { !tab.state.isLoading }
        let web = try webView(of: tab)
        XCTAssertTrue(stopped, "⌘. stops the load (web view loading: \(web.isLoading), selected: \(browser.selectedTabID == tab.id), progress: \(web.estimatedProgress), url: \(String(describing: web.url)))")
        XCTAssertNil(driver.findView(identifier: "aere.navigationErrorBanner", in: window), "Stopping isn't an error")
    }

    // MARK: Tabs

    private func aud_TabSwitchingShortcutsFromAFocusedField() async throws {
        let window = relaunchSession(storageID: nil)
        aud_registerFieldPage()
        let browser = try browser
        let tabs = [try await openTabAndWait(aud_fieldURL(11)), try await openTabAndWait(aud_fieldURL(12)),
                    try await openTabAndWait(aud_fieldURL(13))]
        let order = try workspace.visibleTabItems(in: browser.currentSpace).map(\.id)
        XCTAssertEqual(Set(order), Set(tabs.map(\.id)))
        browser.selectTab(id: order[0])
        try await aud_focusField(in: try XCTUnwrap(browser.selectedTab), window: window)

        // ⌃⇥ is not a key equivalent: it goes through the window's sendEvent, where the web view would otherwise
        // turn it into focus navigation. (2026-12-10) It is the recently-used switcher now: a quick tap (⌃ down,
        // Tab, ⌃ up) opens the tab that was shown before this one.
        func flags(_ value: NSEvent.ModifierFlags) {
            window.sendEvent(NSEvent.keyEvent(with: .flagsChanged, location: .zero, modifierFlags: value,
                                              timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                              context: nil, characters: "", charactersIgnoringModifiers: "",
                                              isARepeat: false, keyCode: 59)!)
        }
        let previous = browser.recentTabs.candidates(in: browser.workspace, space: browser.currentSpace,
                                                     selected: browser.selectedItemID)[1]
        flags(.control)
        driver.pressKey("\t", keyCode: 48, modifiers: .control, in: window)
        flags([])
        XCTAssertEqual(browser.selectedTabID, previous, "⌃⇥ opens the previous tab (recently used order)")
        try await aud_focusField(in: try XCTUnwrap(browser.selectedTab), window: window)
        flags(.control)
        driver.pressKey("\t", keyCode: 48, modifiers: [.control, .shift], in: window)
        flags([])
        XCTAssertNotEqual(browser.selectedTabID, previous, "⌃⇧⇥ moves on from there")

        browser.selectTab(id: order[2])
        try await aud_focusField(in: try XCTUnwrap(browser.selectedTab), window: window)
        key("\u{F701}", [.command, .option], keyCode: 125, in: window)
        XCTAssertEqual(browser.selectedTabID, order[0], "⌘⌥↓ wraps to the first tab")
        key("\u{F700}", [.command, .option], keyCode: 126, in: window)
        XCTAssertEqual(browser.selectedTabID, order[2], "⌘⌥↑ goes back to the last tab")

        key("2", in: window)
        XCTAssertEqual(browser.selectedTabID, order[1], "⌘2")
        key("1", in: window)
        XCTAssertEqual(browser.selectedTabID, order[0], "⌘1")
        key("9", in: window)
        XCTAssertEqual(browser.selectedTabID, order[2], "⌘9 is always the last tab")
        key("5", in: window)
        XCTAssertEqual(browser.selectedTabID, order[2], "⌘5 with three tabs does nothing")

        // ⌘W closes the selected tab from a focused field; ⇧⌘T brings it back.
        try await aud_focusField(in: try XCTUnwrap(browser.selectedTab), window: window)
        let closing = try XCTUnwrap(browser.selectedTabID)
        let closingTitle = try XCTUnwrap(browser.selectedTab?.state.title)
        key("w", in: window)
        XCTAssertFalse(try workspace.visibleTabItems(in: browser.currentSpace).contains { $0.id == closing })
        XCTAssertNotEqual(browser.selectedTab?.state.title, closingTitle)
        key("T", [.command, .shift], in: window)
        let reopened = await waitUntil(timeout: 10) { browser.selectedTab?.state.title == closingTitle }
        XCTAssertTrue(reopened, "⇧⌘T reopens the closed tab")
    }

    // MARK: Split View, windows

    private func aud_SplitPaneShortcutsAndWindowShortcuts() async throws {
        let window = relaunchSession(storageID: nil)
        aud_registerFieldPage()
        let browser = try browser
        let app = AereAppController.shared
        let left = try await openTabAndWait(aud_fieldURL(21))
        let right = try await openTabAndWait(aud_fieldURL(22))
        browser.selectTab(id: left.id)
        try await aud_focusField(in: left, window: window)

        // ⌃⇧= opens the Command Bar to add a pane; choosing the other tab splits.
        key("+", [.control, .shift], keyCode: 24, in: window)
        XCTAssertEqual(browser.commandBar.mode, .splitPane, "⌃⇧= opens the bar in split mode")
        try typeInCommandBar("Field 22")
        let offered = await waitUntil { browser.commandBar.suggestions.contains { $0.action == .switchTab(right.id) } }
        XCTAssertTrue(offered)
        while browser.commandBar.suggestions.indices.contains(browser.commandBar.selectedIndex),
              browser.commandBar.suggestions[browser.commandBar.selectedIndex].action != .switchTab(right.id) {
            try commandBarCommand(#selector(NSResponder.moveDown(_:)))
        }
        try commandBarCommand(#selector(NSResponder.insertNewline(_:)))
        XCTAssertEqual(browser.currentSplitGroup?.itemIDs.count, 2, "The tab joins a Split View")
        XCTAssertEqual(driver.findView(identifier: "aere.splitContainer", in: window)?.isHidden, false)

        // ⌃⇧− takes the focused pane out again.
        try await aud_focusField(in: try XCTUnwrap(browser.selectedTab), window: window)
        key("_", [.control, .shift], keyCode: 27, in: window)
        XCTAssertNil(browser.currentSplitGroup, "⌃⇧− removes the focused pane (two panes → no split)")
        XCTAssertEqual(driver.findView(identifier: "aere.splitContainer", in: window)?.isHidden, true)

        // ⇧⌘N: an incognito window (behind everything); ⌥⌘N: a Little Arc window.
        key("N", [.command, .shift], in: window)
        let incognito = await waitUntil { self.driver.window(identifier: "aere.incognitoWindow") != nil }
        XCTAssertTrue(incognito, "⇧⌘N opens an incognito window")
        driver.window(identifier: "aere.incognitoWindow")?.performClose(nil)
        let arcsBefore = app.littleArcControllers.count
        key("n", [.command, .option], keyCode: 45, in: window)
        XCTAssertEqual(app.littleArcControllers.count, arcsBefore + 1, "⌥⌘N opens Paper Plane")
        app.littleArcControllers.last?.window?.close()
        XCTAssertFalse(NSApp.isActive)
    }

    // MARK: Menu bar

    /// The menu-bar items SwiftUI's `.commands` build run the same actions (they are how shortcuts work while the
    /// Command Bar panel is key, and how people find them).
    private func aud_MenuBarItemsRunTheirActions() async throws {
        let window = relaunchSession(storageID: nil)
        aud_registerFieldPage()
        let browser = try browser
        guard let mainMenu = NSApp.mainMenu, !mainMenu.items.isEmpty else {
            throw XCTSkip("The test host has no main menu")
        }
        func item(_ title: String) -> NSMenuItem? { self.menuItem(titled: title, in: mainMenu) }
        func run(_ title: String, file: StaticString = #filePath, line: UInt = #line) {
            guard let found = item(title), let menu = found.menu else {
                XCTFail("No menu item \"\(title)\"", file: file, line: line)
                return
            }
            menu.update()
            XCTAssertTrue(found.isEnabled, "\"\(title)\" is enabled", file: file, line: line)
            menu.performActionForItem(at: menu.index(of: found))
        }
        let expected = ["New Tab", "New Window", "New Private Window", "New Paper Plane Window", "Open Location…",
                        "Reopen Closed Item", "Close Tab", "Close Window", "Toggle Sidebar", "Reload Page", "Stop Loading",
                        "Back", "Forward", "Show All History", "Clear History…", "Next Tab", "Previous Tab",
                        "Save Page As…", "Export as PDF…", "Print…", "Translate Page", "Copy URL"]
            + AppCommand.toolsMenuCommands.map(\.menuTitle)
        for title in expected { XCTAssertNotNil(item(title), "Menu bar has \"\(title)\"") }
        // (Decisions 2026-12-13) Private windows are called private everywhere: no menu item says "Incognito".
        func allTitles(_ menu: NSMenu) -> [String] {
            menu.items.flatMap { [$0.title] + ($0.submenu.map(allTitles) ?? []) }
        }
        let incognitoTitles = NSApp.mainMenu.map(allTitles)?.filter { $0.localizedCaseInsensitiveContains("incognito") } ?? []
        XCTAssertEqual(incognitoTitles, [], "No menu title says Incognito")
        XCTAssertEqual(item("New Private Window")?.keyEquivalent, "n", "⇧⌘N stays")
        XCTAssertEqual(item("New Private Window")?.keyEquivalentModifierMask, [.command, .shift])
        XCTAssertEqual(item("New Tab")?.keyEquivalent, "t")
        XCTAssertEqual(item("Reopen Closed Item")?.keyEquivalentModifierMask, [.command, .shift])
        XCTAssertEqual(item("Show All History")?.keyEquivalent, "y")
        XCTAssertEqual(item("Print…")?.keyEquivalent, "p")
        XCTAssertEqual(item("Save Page As…")?.keyEquivalentModifierMask, [.command, .shift])
        // (M13b) Every menu item that has a shortcut shows its live binding (the first, when it has two).
        assertMenuMirrorsBindings(item)

        let a = try await openTabAndWait(aud_fieldURL(31))
        _ = try await js("document.getElementById('next').click(); 0", in: a)
        _ = await waitForLoad(of: a, title: "Field 32")
        run("Back")
        let back = await waitForLoad(of: a, title: "Field 31")
        XCTAssertTrue(back, "History ▸ Back")
        run("Forward")
        let forward = await waitForLoad(of: a, title: "Field 32")
        XCTAssertTrue(forward, "History ▸ Forward")
        let token = try await loadToken(of: a)
        run("Reload Page")
        let reloaded = await waitUntilAsync(timeout: 10) {
            guard !a.state.isLoading else { return false }
            return ((try? await self.loadToken(of: a)) ?? token) != token
        }
        XCTAssertTrue(reloaded, "View ▸ Reload Page")
        run("Toggle Sidebar")
        let sidebar = try XCTUnwrap(driver.findView(identifier: "aere.sidebar", in: window))
        let hidden = await waitUntil { sidebar.isHidden }
        XCTAssertTrue(hidden)
        run("Toggle Sidebar")
        run("New Tab")
        XCTAssertEqual(browser.commandBar.mode, .newTab)
        XCTAssertNotNil(commandBarPanel())
        try commandBarCommand(#selector(NSResponder.cancelOperation(_:)))
        run("Open Location…")
        XCTAssertEqual(browser.commandBar.mode, .currentTab)
        try commandBarCommand(#selector(NSResponder.cancelOperation(_:)))
        let b = try await openTabAndWait(aud_fieldURL(33))
        run("Previous Tab")
        XCTAssertEqual(browser.selectedTabID, a.id, "Window ▸ Previous Tab")
        run("Next Tab")
        XCTAssertEqual(browser.selectedTabID, b.id, "Window ▸ Next Tab")
        run("Close Tab")
        XCTAssertNotEqual(browser.selectedTabID, b.id, "File ▸ Close Tab")
        run("Reopen Closed Item")
        let reopened = await waitUntil(timeout: 10) { browser.selectedTab?.state.title == "Field 33" }
        XCTAssertTrue(reopened, "File ▸ Reopen Closed Item")

        // Tools ▸ each app command opens its editor.
        for (command, identifier) in [(AppCommand.airTraffic, "aere.atcRulesCard"), (.contentBlocking, "aere.contentBlockingCard"),
                                      (.boosts, "aere.boostsEditor"), (.extensions, "aere.extensionsManager"),
                                      (.passwords, "aere.passwordsCard")] {
            run(command.menuTitle)
            XCTAssertNotNil(driver.findView(identifier: identifier, in: window), "Tools ▸ \(command.menuTitle) opens \(identifier)")
            browser.dismissOverlay()
        }
        let easelsBefore = try workspace.items.values.filter { $0.kind == .easel }.count
        run("New Sketchbook…")
        XCTAssertEqual(try workspace.items.values.filter { $0.kind == .easel }.count, easelsBefore + 1, "Tools ▸ New Sketchbook")

        // (M12a) History ▸ Show All History and Clear History….
        run("Show All History")
        XCTAssertNotNil(driver.findView(identifier: "aere.historyCard", in: window), "History ▸ Show All History")
        run("Clear History…")
        XCTAssertNotNil(driver.findView(identifier: "aere.clearDataCard", in: window), "History ▸ Clear History…")
        browser.dismissOverlay()

        // (M12b) File ▸ Print…, Export as PDF…, Save Page As… (temp folder through the engine's hooks).
        let engine = try XCTUnwrap(browser.engine as? WebKitTabEngine)
        let output = URL(fileURLWithPath: "/tmp/aere-m12b-audit-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: output) }
        engine.printResponder = { _ in output.appendingPathComponent("menu-print.pdf") }
        engine.savePanelResponder = { output.appendingPathComponent($0.suggestedFilename) }
        browser.selectTab(id: a.id)
        for (title, file) in [("Print…", "menu-print.pdf"), ("Export as PDF…", "Field 32.pdf"), ("Save Page As…", "Field 32.webarchive")] {
            let before = browser.pageOutputCount
            run(title)
            let done = await waitUntil(timeout: 20) { browser.pageOutputCount > before }
            XCTAssertTrue(done, "File ▸ \(title) finished")
            XCTAssertTrue(FileManager.default.fileExists(atPath: output.appendingPathComponent(file).path), "File ▸ \(title) wrote \(file)")
        }

        // (M12d) View ▸ Translate Page (no shortcut): on this page it answers in the page's status (an English
        // page, or one whose language can't be told) without translating anything.
        XCTAssertEqual(item("Translate Page")?.keyEquivalent, "")
        let translator = try XCTUnwrap(engine.translation?.fake)
        let batches = translator.counters.batches
        run("Translate Page")
        let answered = await waitUntil { !(a.state.translation.message.isEmpty) }
        XCTAssertTrue(answered, "View ▸ Translate Page answers for the page")
        XCTAssertEqual(translator.counters.batches, batches, "An English page isn't translated")

        // File ▸ New Window opens a second browser window (behind everything under tests).
        let windowsBefore = AereAppController.shared.browserControllers.count
        run("New Window")
        let opened = await waitUntil { AereAppController.shared.browserControllers.count == windowsBefore + 1 }
        XCTAssertTrue(opened, "File ▸ New Window")
        XCTAssertFalse(NSApp.isActive, "Nothing was brought to the front")
    }

    /// Every live binding of every shortcut is matched from a key event (defaults, then after rebinding, swapping
    /// and unbinding), nothing else matches it, and the menu bar follows each change.
    private func aud_EveryLiveBindingMatchesAndTheMenuBarMirrorsIt() throws {
        let window = relaunchSession(storageID: nil)
        let bindings = AereSettings.shared.shortcuts
        func item(_ title: String) -> NSMenuItem? { NSApp.mainMenu.flatMap { self.menuItem(titled: title, in: $0, leavesOnly: true) } }
        func assertAllMatch(_ label: String) {
            var seen: [KeyCombo: BrowserShortcut] = [:]
            for shortcut in BrowserShortcut.all {
                for combo in bindings.combos(for: shortcut) {
                    XCTAssertNil(seen[combo], "\(label): \(combo.display) is bound once")
                    seen[combo] = shortcut
                    guard let event = event(for: combo, in: window) else {
                        XCTFail("\(label): no event for \(combo.display)")
                        continue
                    }
                    XCTAssertEqual(BrowserShortcut.match(event), shortcut, "\(label): \(combo.display) runs \(shortcut.title)")
                }
            }
            if NSApp.mainMenu != nil { assertMenuMirrorsBindings(item) }
        }
        XCTAssertFalse(bindings.hasCustomisations)
        for shortcut in BrowserShortcut.all {
            XCTAssertEqual(bindings.combos(for: shortcut), shortcut.defaultCombos)
        }
        assertAllMatch("Defaults")

        XCTAssertNil(bindings.bind(KeyCombo("k", .command), to: .newTab))
        XCTAssertNil(bindings.bind(KeyCombo("r", .command), to: .closeTab, swapping: true), "Swap with Reload")
        bindings.unbind(.print)
        // ⌃F9 (⌃F1–⌃F8 are macOS keyboard navigation, #229).
        XCTAssertNil(bindings.bind(KeyCombo("f9", .control), to: .reader))
        XCTAssertEqual(bindings.combos(for: .reload), [KeyCombo("w", .command)])
        assertAllMatch("Rebound")
        let commandT = try XCTUnwrap(event(for: KeyCombo("t", .command), in: window))
        XCTAssertNil(BrowserShortcut.match(commandT), "⌘T is free after New Tab moved")
        let commandP = try XCTUnwrap(event(for: KeyCombo("p", .command), in: window))
        XCTAssertNil(BrowserShortcut.match(commandP), "⌘P is free after Print was unbound")

        bindings.resetAll()
        XCTAssertFalse(bindings.hasCustomisations)
        assertAllMatch("Reset")
        XCTAssertEqual(bindings.problem(for: KeyCombo("q", .command), binding: .find), .reserved("Quit"))
        XCTAssertEqual(bindings.problem(for: KeyCombo("j", []), binding: .find), .needsModifier)
        XCTAssertEqual(bindings.problem(for: KeyCombo("j", [.shift, .option]), binding: .find), .needsModifier)
        XCTAssertFalse(bindings.hasCustomisations, "Refused keys change nothing")
    }

}
