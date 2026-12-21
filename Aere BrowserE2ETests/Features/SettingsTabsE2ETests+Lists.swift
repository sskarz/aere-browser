//
//  SettingsTabsE2ETests+Lists.swift
//  Aere BrowserE2ETests
//
//  (Managing things) The lists behind Settings: every one has a button there, and every row has the right-click menu, the
//  keys and Undo. Settings ▸ All Websites in the real Settings window.
//

import AppKit
import XCTest
@testable import Aere_Browser

@MainActor
extension SettingsTabsE2ETests {
    private enum Key {
        static let delete: (String, UInt16) = ("\u{7F}", 51), enter: (String, UInt16) = ("\r", 36), escape: (String, UInt16) = ("\u{1B}", 53)
        static let down: (String, UInt16) = ("\u{F701}", 125), space: (String, UInt16) = (" ", 49)
    }

    private func press(_ key: (String, UInt16), in window: NSWindow) throws {
        let event = try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber, context: nil, characters: key.0, charactersIgnoringModifiers: key.0,
            isARepeat: false, keyCode: key.1))
        window.sendEvent(event)
    }

    /// The row with `identifier`, its menu read against the rule, with the keyboard on it.
    @discardableResult
    private func pick(_ identifier: String, needs: Set<ItemMenuRule.Part> = [.delete], in window: NSWindow) throws -> KeyedItemView {
        let row = try XCTUnwrap(driver.findView(identifier: identifier, in: window) as? KeyedItemView, identifier)
        let menu = try rightClickMenu(on: row)
        XCTAssertEqual(ItemMenuRule.problems(in: menu, needs: needs), [], "\(identifier): \(menu.items.map(\.title))")
        XCTAssertTrue(window.makeFirstResponder(row), identifier)
        return row
    }

    private func focusedID(in window: NSWindow) -> String? { (window.firstResponder as? KeyedItemView)?.itemID }

    private func settings(_ tab: String) throws -> (NSWindow, AereSettingsTabsView) {
        let controller = AereAppController.shared.showSettings()
        let window = try XCTUnwrap(controller.window)
        controller.tabsView.select(tab, animated: false)
        controller.tabsView.layoutSubtreeIfNeeded()
        return (window, controller.tabsView)
    }

    func testEveryListHasAButtonInSettingsThatOpensIt() async throws {
        let browser = try browser, window = try XCTUnwrap(browser.window)
        let buttons = [("general", "profilesButton", "aere.profilesManagerSheet"), ("general", "restoreBackupButton", "aere.backupRestoreCard"),
                       ("websites", "manageExtensionsButton", "aere.extensionsManager"), ("websites", "manageWebAppsButton", "aere.webAppsCard"),
                       ("tabs", "flightPathsButton", "aere.atcRulesCard"), ("websites", "alwaysTranslateButton", "aere.alwaysTranslateCard"),
                       ("passwords", "passwordsButton", "aere.passwordsCard"), ("passwords", "neverSavedButton", "aere.passwordsCard"),
                       ("passwords", "addressesButton", "aere.addressesCard"), ("privacy", "filterListsButton", "aere.contentBlockingCard")]
        for (tab, button, card) in buttons {
            let (settingsWindow, _) = try settings(tab)
            let view = try XCTUnwrap(driver.findView(identifier: "aere.settings.\(button)", in: settingsWindow) as? NSButton, button)
            XCTAssertLessThanOrEqual(view.frame.maxX, try XCTUnwrap(view.superview).bounds.width, "\(button) fits")
            XCTAssertTrue(driver.pressElement(identifier: "aere.settings.\(button)", in: settingsWindow), button)
            let isOpen = await waitUntil { browser.rootView.overlay?.card.accessibilityIdentifier() == card }
            XCTAssertTrue(isOpen, "\(button) opens \(card), not \(browser.rootView.overlay?.card.accessibilityIdentifier() ?? "nothing")")
            browser.dismissOverlay()
        }
        XCTAssertNil(browser.rootView.overlay, "Each card closed again")
    }

    func testFlightPathsAreEditedMovedAndDeletedWithUndo() async throws {
        let browser = try browser, window = try XCTUnwrap(browser.window)
        let control = try XCTUnwrap(browser.workspace.airTraffic)
        try ["a.example", "b.example", "c.example"].forEach { _ = try control.addRule(kind: .host, pattern: $0, targetSpaceID: nil) }
        func patterns() -> [String] { control.rules.map(\.pattern) }
        browser.showAirTrafficControl()
        let pattern = try XCTUnwrap(driver.findView(identifier: "aere.atcPatternInput", in: window) as? NSTextField)
        pattern.stringValue = "half typed"

        // Return edits in the form; what was being typed for a new one comes back.
        try pick("aere.atcRuleRow.1", needs: [.delete], in: window)
        try press(Key.enter, in: window)
        XCTAssertEqual(pattern.stringValue, "b.example")
        // Esc gives the rule up, not the card.
        try press(Key.escape, in: window)
        XCTAssertEqual(pattern.stringValue, "half typed")
        XCTAssertNotNil(browser.rootView.overlay)
        XCTAssertEqual(focusedID(in: window), control.rules[1].id.uuidString)
        try press(Key.enter, in: window)
        pattern.stringValue = "b2.example"
        XCTAssertTrue(driver.pressElement(identifier: "aere.atcAddButton", in: window))
        XCTAssertEqual(patterns(), ["a.example", "b2.example", "c.example"])
        XCTAssertEqual(pattern.stringValue, "half typed")
        XCTAssertEqual(focusedID(in: window), control.rules[1].id.uuidString, "Back on the rule")

        // ⌫ twice, then both Undos, the older one first.
        try press(Key.delete, in: window)
        XCTAssertEqual(patterns(), ["a.example", "c.example"])
        XCTAssertEqual(focusedID(in: window), control.rules[1].id.uuidString, "On the one that took its place")
        try press(Key.delete, in: window)
        XCTAssertEqual(patterns(), ["a.example"])
        XCTAssertEqual(browser.undoToasts.count, 2)
        browser.undoToasts.forEach { $0.onUndo?() }
        XCTAssertEqual(patterns(), ["a.example", "b2.example", "c.example"])

        // ⌫ in the field is for the text.
        XCTAssertTrue(window.makeFirstResponder(pattern))
        try press(Key.delete, in: window)
        XCTAssertEqual(patterns().count, 3)
        saveSnapshot(window: window, "manage-flight-paths")
    }

    func testFilterListsLanguagesAndProfilesHaveTheKeys() async throws {
        let browser = try browser, window = try XCTUnwrap(browser.window)
        // Filter lists: ⌫ removes one of your own; Undo brings it back.
        let blocking = try XCTUnwrap(browser.workspace.contentBlocking)
        let url = "https://lists.example/mine.txt"
        guard case .success = blocking.addCustomFilterListURL(url) else { return XCTFail("not added") }
        browser.showContentBlocking()
        let card = try XCTUnwrap(browser.rootView.overlay?.card as? ContentBlockingCard)
        let mine = try XCTUnwrap(card.perListRows.last)
        try pick(mine.accessibilityIdentifier(), in: window)
        try press(Key.delete, in: window)
        XCTAssertEqual(blocking.customFilterListURLs, [])
        XCTAssertFalse(window.firstResponder is KeyedItemView, "Never on one of Aere's own lists by itself")
        browser.undoToasts.last?.onUndo?()
        XCTAssertEqual(blocking.customFilterListURLs, [url])
        XCTAssertEqual(card.perListRows.last?.itemID, mine.itemID)
        browser.dismissOverlay()

        // Always-translated languages.
        AereSettings.shared.setAlwaysTranslate("fr", true)
        AereSettings.shared.setAlwaysTranslate("de", true)
        let (settingsWindow, _) = try settings("websites")
        XCTAssertTrue(driver.pressElement(identifier: "aere.settings.alwaysTranslateButton", in: settingsWindow))
        try pick("aere.alwaysTranslate.fr", in: window)
        saveSnapshot(window: window, "manage-languages")
        try press(Key.delete, in: window)
        XCTAssertEqual(AereSettings.shared.alwaysTranslateLanguages, ["de"])
        XCTAssertEqual(focusedID(in: window), "de")
        browser.undoToasts.last?.onUndo?()
        XCTAssertEqual(AereSettings.shared.alwaysTranslateLanguages, ["de", "fr"])
        try press(Key.escape, in: window)
        XCTAssertNil(browser.rootView.overlay)

        // Profiles: Return renames and Esc leaves only that; ⌫ asks; a half-typed new name stays.
        let work = try browser.workspace.createProfile(name: "Work")
        browser.showProfilesManager()
        let field = try XCTUnwrap(driver.findView(identifier: "aere.profileNameInput", in: window) as? NSTextField)
        field.stringValue = "Trav"
        let row = try XCTUnwrap(driver.findView(identifier: "aere.profileRow.Work", in: window)?.superview as? KeyedItemView)
        XCTAssertEqual(ItemMenuRule.problems(in: try rightClickMenu(on: row), needs: [.rename, .delete]), [])
        XCTAssertTrue(window.makeFirstResponder(row))
        try press(Key.enter, in: window)
        XCTAssertEqual(field.stringValue, "Work")
        try press(Key.escape, in: window)
        XCTAssertEqual(field.stringValue, "Trav")
        XCTAssertNotNil(browser.rootView.overlay, "Esc left the rename, not the card")
        XCTAssertEqual(focusedID(in: window), work.id.uuidString)
        try press(Key.delete, in: window)
        XCTAssertNotNil(browser.workspace.profile(work.id))
        ItemDeleteConfirm.last?.confirm()
        XCTAssertNil(browser.workspace.profile(work.id))
        XCTAssertEqual(field.stringValue, "Trav")
    }

    func testKeywordsAndShortcutsHaveTheKeysAndUndo() async throws {
        let searches = AereSettings.shared.siteSearch, bindings = AereSettings.shared.shortcuts
        var (window, tabs) = try settings("search")
        defer { window.orderOut(nil) }
        let before = searches.engines, first = try XCTUnwrap(before.first)
        try pick("aere.siteSearchEditor.row.\(first.keyword)", in: window)
        try press(Key.delete, in: window)
        XCTAssertEqual(searches.engines, Array(before.dropFirst()))
        XCTAssertEqual(focusedID(in: window), before[1].id.uuidString)
        let toast = try XCTUnwrap(ItemUndoToast.toasts(in: window).last)
        XCTAssertTrue(toast.message.contains(first.keyword), toast.message)
        saveSnapshot(window: window, "manage-search-keywords")
        // Another page doesn't take the Undo away, or cover it.
        tabs.select("shortcuts", animated: false)
        tabs.layoutSubtreeIfNeeded()
        XCTAssertTrue(tabs.subviews.last is ItemUndoToast)
        XCTAssertTrue(tabs.bounds.contains(toast.frame), "\(toast.frame) in \(tabs.bounds)")
        XCTAssertTrue(driver.pressElement(identifier: "aere.undoToast.undo", in: window))
        XCTAssertEqual(searches.engines, before)

        // A shortcut: ⌫ takes its keys away, Undo gives them back.
        (window, tabs) = try settings("shortcuts")
        let shortcut = BrowserShortcut.newTab, keys = bindings.combos(for: shortcut)
        let editor = try XCTUnwrap(tabs.currentPage as? ShortcutsEditorView)
        let row = try XCTUnwrap(editor.rows.first { $0.shortcut == shortcut })
        let menu = try rightClickMenu(on: row)
        XCTAssertEqual(ItemMenuRule.problems(in: menu, needs: [.delete]), [], "\(menu.items.map(\.title))")
        XCTAssertTrue(window.makeFirstResponder(row))
        try press(Key.delete, in: window)
        XCTAssertEqual(bindings.combos(for: shortcut), [])
        ItemUndoToast.toasts(in: window).last?.onUndo?()
        XCTAssertEqual(bindings.combos(for: shortcut), keys)
        XCTAssertFalse(bindings.isCustomised(shortcut))
    }

    /// Settings ▸ Websites & Extensions ▸ All websites: found by search, opened, changed, removed with Undo, its data deleted, forgotten.
    func testWebsitesPageListsChangesRemovesAndForgets() async throws {
        let browser = try browser, workspace = browser.workspace
        let tab = try await openTabAndWait(fixtureURL("/page-a"))
        _ = try await evaluateJavaScript("localStorage.setItem('k', 'v'); document.cookie = 'a=b; max-age=9999'; 1", in: webView(of: tab))
        let profileID = browser.currentSpace.profileID
        let answers = WebsiteAnswers(workspace: workspace, profile: tab.profile)
        for origin in ["https://docs.example.com", "https://example.com"] { answers.set("on", for: .camera, origin: origin) }
        answers.set("off", for: .notifications, origin: "https://example.com")
        answers.set("off", for: .blocking, origin: "https://other.org")
        let countBefore = answers.all.count

        let (window, tabs) = try settings("websiteList")
        defer { window.orderOut(nil) }
        let page = try XCTUnwrap(tabs.currentPage as? WebsitesSettingsView)
        let host = try XCTUnwrap(fixtureURL("/page-a").host())
        let listed = await waitUntil(timeout: 10) { page.entries.contains { $0.hasData && $0.site == Workspace.site(ofHost: host) } }
        XCTAssertTrue(listed, "\(page.entries)")
        XCTAssertEqual(page.entries.prefix(2).map(\.site), ["example.com", "other.org"])
        XCTAssertEqual(answers.all.count, countBefore, "Looking stores nothing")
        saveSnapshot(window: window, "manage-websites")

        // Search by what a site may do.
        page.searchBox.field.stringValue = "camera"
        page.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: page.searchBox.field))
        XCTAssertEqual(page.siteRows.map(\.entry.site), ["example.com"])
        try pick("aere.websites.site.example.com", needs: [.open, .delete], in: window)
        try press(Key.enter, in: window)
        tabs.layoutSubtreeIfNeeded()
        XCTAssertEqual(page.openSite, "example.com")
        XCTAssertEqual(page.answerRows.compactMap(\.answer?.kind), [.notifications, .camera, .camera])
        saveSnapshot(window: window, "manage-website-open")

        // Change one by its menu, remove one with ⌫, undo.
        let camera = try pick("aere.websites.answer.camera.docs.example.com", in: window)
        try press("aere.websites.choice.off", in: rightClickMenu(on: camera))
        XCTAssertEqual(workspace.permissionDecision(.camera, origin: "https://docs.example.com", profileID: profileID), false)
        try press(Key.delete, in: window)
        XCTAssertNil(workspace.permissionDecision(.camera, origin: "https://docs.example.com", profileID: profileID))
        XCTAssertEqual(page.answerRows.count, 2)
        ItemUndoToast.toasts(in: window).last?.onUndo?()
        XCTAssertEqual(workspace.permissionDecision(.camera, origin: "https://docs.example.com", profileID: profileID), false)

        // Esc goes back to the list, on the same site; ⌫ there asks, and Cancel keeps everything.
        try pick("aere.websites.answer.notifications.example.com", in: window)
        try press(Key.escape, in: window)
        XCTAssertNil(page.openSite)
        XCTAssertEqual(focusedID(in: window), "example.com")
        try press(Key.delete, in: window)
        ItemDeleteConfirm.last?.cancel()
        XCTAssertEqual(answers.all.filter { $0.site == "example.com" }.count, 3)
        try press(Key.delete, in: window)
        ItemDeleteConfirm.last?.confirm()
        let forgotten = await waitUntil { answers.all.allSatisfy { $0.site != "example.com" } && page.siteRows.isEmpty }
        XCTAssertTrue(forgotten, "\(answers.all)")
        XCTAssertEqual(workspace.contentBlockingDisabledOrigins(profileID: profileID), ["https://other.org"], "No other site's")

        // Deleting only the data keeps the answers.
        page.searchBox.field.stringValue = ""
        let site = Workspace.site(ofHost: host)
        answers.set("on", for: .camera, origin: try XCTUnwrap(Workspace.origin(of: tab.state.url)))
        page.refresh()
        page.open(site)
        XCTAssertTrue(driver.pressElement(identifier: "aere.websites.data.delete", in: window))
        ItemDeleteConfirm.last?.confirm()
        let deleted = await waitUntilAsync(timeout: 10) { await workspace.engine.websiteDataSites(for: tab.profile).isEmpty }
        XCTAssertTrue(deleted)
        XCTAssertEqual(answers.all.filter { $0.site == site }.count, 1)
    }
}
