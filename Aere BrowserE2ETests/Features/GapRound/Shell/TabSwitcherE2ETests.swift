@testable import Aere_Browser
import AppKit
import Foundation
import WebKit
import XCTest

/// (2026-12-10) ⌃Tab recently-used switcher. User story: I have a few tabs open and jump between two of them with
/// ⌃Tab (a quick tap); holding ⌃ shows the recent tabs, Tab / ⇧Tab move the highlight, letting go opens it, Esc or a
/// click elsewhere cancels, a click on a row opens that tab; it works while I'm typing in a page field; Easels and
/// Notes are in the list; tabs of another Space are too; an incognito window has a list of its own.
@MainActor
final class TabSwitcherE2ETests: AereE2ETestCase {
    override func tearDownWithError() throws {
        TabSwitcherController.showDelay = 0.2
        AereSettings.shared.shortcuts.resetAll()
        try super.tearDownWithError()
    }

    // MARK: Helpers

    private func registerPages() {
        fixtureServer.registerRoute("/ts/page") { request in
            let n = URLComponents(string: "http://x/?\(request.query)")?.queryItems?.first { $0.name == "n" }?.value ?? "1"
            return .html("""
            <!doctype html><html><head><meta charset="utf-8"><title>Tab \(n)</title></head>
            <body style="font: 16px sans-serif"><input id="field" type="text" style="font-size: 20px; width: 300px; padding: 8px">
            <p>Page \(n)</p></body></html>
            """)
        }
    }

    private func url(_ n: Int) -> URL { fixtureURL("/ts/page?n=\(n)") }

    private func flags(_ flags: NSEvent.ModifierFlags, in window: NSWindow) {
        let event = NSEvent.keyEvent(with: .flagsChanged, location: .zero, modifierFlags: flags,
                                     timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                     context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false,
                                     keyCode: 59)
        window.sendEvent(try! XCTUnwrap(event))
    }

    private func controlDown(in window: NSWindow) { flags(.control, in: window) }
    private func controlUp(in window: NSWindow) { flags([], in: window) }

    private func tabKey(shift: Bool = false, in window: NSWindow) {
        driver.pressKey("\t", keyCode: 48, modifiers: shift ? [.control, .shift] : .control, in: window)
    }

    private func card(in window: NSWindow) -> TabSwitcherCard? {
        driver.findView(identifier: "aere.tabSwitcherCard", in: window) as? TabSwitcherCard
    }

    private func rowTitles(_ card: TabSwitcherCard) -> [String] {
        (0..<20).compactMap { driver.findView(identifier: "aere.tabSwitcher.row.\($0)", in: card.window!)?.accessibilityLabel() }
    }

    /// Opens tabs 1…count (the last one shows) and selects them in `visits` order.
    private func openTabs(_ count: Int, visiting visits: [Int]) async throws -> [UUID] {
        var ids: [UUID] = []
        for n in 1...count { ids.append(try await openTabAndWait(url(n)).id) }
        let browser = try browser
        for visit in visits { browser.selectTab(id: ids[visit - 1]) }
        return ids
    }

    // MARK: Tests

    /// Hold ⌃: the card lists tabs most recent first; Tab / ⇧Tab / arrows move (with wrap); letting go opens the highlight.
    func testHoldShowsRecentTabsCycleAndReleaseOpensTheHighlighted() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        registerPages()
        let browser = try browser
        let ids = try await openTabs(4, visiting: [1, 2, 3, 4])  // recent order: 4, 3, 2, 1
        XCTAssertEqual(Array(browser.recentTabs.order.prefix(4)), [ids[3], ids[2], ids[1], ids[0]])

        controlDown(in: window)
        tabKey(in: window)
        let shown = await waitUntil { self.card(in: window) != nil }
        XCTAssertTrue(shown, "Holding ⌃ shows the card")
        let card = try XCTUnwrap(card(in: window))
        XCTAssertEqual(rowTitles(card), ["Tab 4", "Tab 3", "Tab 2", "Tab 1"])
        XCTAssertEqual(card.accessibilityValue() as? String, "1", "The first ⌃Tab highlights the previous tab")
        XCTAssertEqual(browser.selectedItemID, ids[3], "Nothing is opened until ⌃ is released")
        saveSnapshot(window: window, "tab-switcher-card")

        tabKey(in: window)
        XCTAssertEqual(card.accessibilityValue() as? String, "2")
        tabKey(shift: true, in: window)
        tabKey(shift: true, in: window)
        XCTAssertEqual(card.accessibilityValue() as? String, "0", "⇧Tab moves back")
        tabKey(shift: true, in: window)
        XCTAssertEqual(card.accessibilityValue() as? String, "3", "…and wraps")
        driver.pressKey("\u{F700}", keyCode: 126, modifiers: .control, in: window)  // ⌃↑
        XCTAssertEqual(card.accessibilityValue() as? String, "2")
        driver.pressKey("\u{F701}", keyCode: 125, modifiers: .control, in: window)  // ⌃↓
        XCTAssertEqual(card.accessibilityValue() as? String, "3")
        let selectedRow = try XCTUnwrap(driver.findView(identifier: "aere.tabSwitcher.row.3", in: window))
        XCTAssertEqual(selectedRow.accessibilityValue() as? String, "selected")

        controlUp(in: window)
        XCTAssertEqual(browser.selectedItemID, ids[0], "Letting go opens Tab 1")
        let gone = await waitUntil { self.card(in: window) == nil }
        XCTAssertTrue(gone, "The card goes")
        XCTAssertFalse(browser.tabSwitcher.isActive)
        XCTAssertEqual(browser.recentTabs.order.first, ids[0], "…and it is now the most recent")
    }

    /// A quick tap swaps to the previous tab with no card, and tapping fast (A→B→A→B) always lands where a person expects.
    func testQuickTapSwapsWithoutCardAndRapidTapsAlternate() async throws {
        let window = relaunchSession(storageID: nil)
        registerPages()
        let browser = try browser
        let ids = try await openTabs(3, visiting: [1, 3])  // 3 now, 1 before
        for expected in [ids[0], ids[2], ids[0], ids[2], ids[0]] {
            controlDown(in: window)
            tabKey(in: window)
            controlUp(in: window)
            XCTAssertEqual(browser.selectedItemID, expected)
            XCTAssertNil(card(in: window))
        }
        XCTAssertEqual(browser.tabSwitcher.cardsShown, 0, "No card ever opened")
        XCTAssertEqual(browser.tabSwitcher.quickSwaps, 5)
        // A ⌃ press with no Tab does nothing; ⌃⇧Tab goes the other way round the list (to the least recent tab).
        controlDown(in: window)
        controlUp(in: window)
        XCTAssertEqual(browser.selectedItemID, ids[0])
        controlDown(in: window)
        tabKey(shift: true, in: window)
        controlUp(in: window)
        XCTAssertEqual(browser.selectedItemID, ids[1], "⌃⇧Tab starts from the least recent tab")
    }

    /// Esc cancels; ⌃ released afterwards does nothing; a click outside cancels; a click on a row opens that row.
    func testEscapeAndClickOutsideCancelAndRowClickOpens() async throws {
        TabSwitcherController.showDelay = 0.02
        let window = relaunchSession(storageID: nil)
        registerPages()
        let browser = try browser
        let ids = try await openTabs(3, visiting: [1, 2, 3])  // 3, 2, 1

        controlDown(in: window)
        tabKey(in: window)
        var shown = await waitUntil { self.card(in: window) != nil }
        XCTAssertTrue(shown)
        driver.pressKey("\u{1b}", keyCode: 53, modifiers: .control, in: window)
        var gone = await waitUntil { self.card(in: window) == nil }
        XCTAssertTrue(gone, "Esc closes the card")
        controlUp(in: window)
        XCTAssertEqual(browser.selectedItemID, ids[2], "Esc cancels: nothing opened, not even on release")
        XCTAssertEqual(browser.tabSwitcher.cancelled, 1)

        // A click outside the card.
        controlDown(in: window)
        tabKey(in: window)
        shown = await waitUntil { self.card(in: window) != nil }
        XCTAssertTrue(shown)
        // With ⌃ held, as a real click is while the card shows.
        driver.clickInWindow(at: NSPoint(x: window.contentLayoutRect.maxX - 40, y: window.contentLayoutRect.midY), in: window,
                             modifiers: .control)
        gone = await waitUntil { self.card(in: window) == nil }
        XCTAssertTrue(gone, "A click outside closes it")
        controlUp(in: window)
        XCTAssertEqual(browser.selectedItemID, ids[2])
        XCTAssertFalse(browser.tabSwitcher.isActive)

        // A click on a row opens that tab even while ⌃ is still down.
        controlDown(in: window)
        tabKey(in: window)
        shown = await waitUntil { self.card(in: window) != nil }
        XCTAssertTrue(shown)
        let row = try XCTUnwrap(driver.findView(identifier: "aere.tabSwitcher.row.2", in: window))
        driver.clickInWindow(at: windowCenter(of: row), in: window)
        XCTAssertEqual(browser.selectedItemID, ids[0], "The clicked row (Tab 1) is opened")
        controlUp(in: window)
        XCTAssertFalse(browser.tabSwitcher.isActive)
        XCTAssertEqual(browser.selectedItemID, ids[0])
    }

    /// Typing in a page field: ⌃Tab still switches (the page never sees it), and the field keeps what was typed.
    func testWorksWhileAPageFieldHasFocus() async throws {
        let window = relaunchSession(storageID: nil)
        registerPages()
        let browser = try browser
        let first = try await openTabAndWait(url(1))
        let second = try await openTabAndWait(url(2))
        let web = try webView(of: second)
        window.makeFirstResponder(web)
        let clicked = try await clickElement("#field", in: web)
        XCTAssertTrue(clicked)
        driver.typeKeys("abc", in: window)
        let typed = await waitUntilAsync(timeout: 3) { (try? await self.inputValue("#field", in: second)) == "abc" }
        XCTAssertTrue(typed)

        controlDown(in: window)
        tabKey(in: window)
        controlUp(in: window)
        XCTAssertEqual(browser.selectedItemID, first.id)
        let value = try await inputValue("#field", in: second)
        XCTAssertEqual(value, "abc", "The page's field got no Tab")
        controlDown(in: window)
        tabKey(in: window)
        controlUp(in: window)
        XCTAssertEqual(browser.selectedItemID, second.id, "…and back")
        let refocused = await waitUntilAsync(timeout: 3) {
            ((try? await self.evaluateJavaScript("document.activeElement && document.activeElement.id", in: web)) as? String) == "field"
        }
        XCTAssertTrue(refocused, "The field is still the page's focused element")
    }

    /// Easels, Notes, other Spaces; the list drops what closes; one row left ends the session.
    func testEaselsNotesOtherSpacesAndClosingMidCycle() async throws {
        TabSwitcherController.showDelay = 0.02
        let window = relaunchSession(storageID: nil)
        registerPages()
        let browser = try browser
        let workspace = try workspace
        let tab = try await openTabAndWait(url(1))
        let easel = try XCTUnwrap(browser.newEasel())
        let note = try XCTUnwrap(browser.newNote())
        XCTAssertEqual(browser.selectedItemID, note)

        // From the Note ⌃Tab (a page-less item) still works; the Easel is next in recent order.
        controlDown(in: window)
        tabKey(in: window)
        controlUp(in: window)
        XCTAssertEqual(browser.selectedItemID, easel)
        controlDown(in: window)
        tabKey(in: window)
        tabKey(in: window)  // highlight the oldest: the tab
        let shown = await waitUntil { self.card(in: window) != nil }
        XCTAssertTrue(shown)
        let card = try XCTUnwrap(card(in: window))
        XCTAssertEqual(card.accessibilityValue() as? String, "2")
        XCTAssertEqual(rowTitles(card).count, 3)
        // Closing the highlighted tab mid-cycle: the row goes, the highlight moves to a neighbour that exists.
        browser.closeTab(id: tab.id)
        XCTAssertEqual(rowTitles(card).count, 2)
        XCTAssertTrue(browser.tabSwitcher.isActive)
        // Closing another leaves one: the session ends cleanly and ⌃ released does nothing.
        browser.closeTab(id: note)
        XCTAssertFalse(browser.tabSwitcher.isActive)
        let gone = await waitUntil { self.card(in: window) == nil }
        XCTAssertTrue(gone)
        controlUp(in: window)
        XCTAssertEqual(browser.selectedItemID, easel)

        // Another Space of the same profile.
        let space = try workspace.createSpace(name: "Reading", theme: .blue, profileID: browser.currentSpace.profileID)
        let home = browser.currentSpaceID
        browser.switchToSpace(space.id)
        let there = try await openTabAndWait(url(2))
        browser.switchToSpace(home)
        XCTAssertEqual(browser.currentSpaceID, home)
        let selectedHere = try XCTUnwrap(browser.selectedItemID)
        controlDown(in: window)
        tabKey(in: window)
        let showing = await waitUntil { self.card(in: window) != nil }
        XCTAssertTrue(showing)
        let list = try XCTUnwrap(self.card(in: window))
        XCTAssertTrue(rowTitles(list).contains("Tab 2"), "A tab of another Space is listed")
        controlUp(in: window)
        XCTAssertEqual(browser.selectedItemID, there.id, "Releasing on it switches to its Space")
        XCTAssertEqual(browser.currentSpaceID, space.id)
        controlDown(in: window)
        tabKey(in: window)
        controlUp(in: window)
        XCTAssertEqual(browser.currentSpaceID, home, "…and ⌃Tab comes back")
        XCTAssertEqual(browser.selectedItemID, selectedHere)
    }

    /// An incognito window has its own list; the window losing key, a Space swipe starting and a rebound key end / move the session.
    func testIncognitoOwnListCancelOnResignKeyAndSwipeAndRebinding() async throws {
        TabSwitcherController.showDelay = 0.02
        let window = relaunchSession(storageID: nil)
        registerPages()
        let browser = try browser
        let ids = try await openTabs(3, visiting: [1, 2, 3])

        // Incognito: its tabs only, nothing of the normal window.
        let incognito = AereAppController.shared.openIncognitoWindow()
        defer { incognito.window?.close() }
        let privateWindow = try XCTUnwrap(incognito.window)
        let a = incognito.openTab(url: url(7))
        let b = incognito.openTab(url: url(8))
        _ = await waitForLoad(of: a)
        _ = await waitForLoad(of: b)
        controlDown(in: privateWindow)
        tabKey(in: privateWindow)
        let shown = await waitUntil { self.card(in: privateWindow) != nil }
        XCTAssertTrue(shown)
        let privateCard = try XCTUnwrap(card(in: privateWindow))
        XCTAssertEqual(rowTitles(privateCard).sorted(), ["Tab 7", "Tab 8"], "Only the window's own tabs")
        controlUp(in: privateWindow)
        XCTAssertEqual(incognito.selectedItemID, a.id)
        XCTAssertEqual(browser.selectedItemID, ids[2], "The normal window is untouched")

        // Resign key ends a session.
        controlDown(in: window)
        tabKey(in: window)
        var open = await waitUntil { self.card(in: window) != nil }
        XCTAssertTrue(open)
        browser.windowDidResignKey(Notification(name: NSWindow.didResignKeyNotification))
        var gone = await waitUntil { self.card(in: window) == nil }
        XCTAssertTrue(gone)
        controlUp(in: window)
        XCTAssertEqual(browser.selectedItemID, ids[2])

        // A Space swipe starting ends it too.
        controlDown(in: window)
        tabKey(in: window)
        open = await waitUntil { self.card(in: window) != nil }
        XCTAssertTrue(open)
        browser.spaceSwipe.onClaim?(1)
        gone = await waitUntil { self.card(in: window) == nil }
        XCTAssertTrue(gone)
        XCTAssertFalse(browser.tabSwitcher.isActive)
        controlUp(in: window)

        // Rebinding: the old key does nothing, the new one starts a session.
        let bindings = AereSettings.shared.shortcuts
        XCTAssertNil(bindings.bind(KeyCombo("j", [.control, .option]), to: .recentTabs))
        controlDown(in: window)
        tabKey(in: window)
        XCTAssertFalse(browser.tabSwitcher.isActive, "⌃Tab is free now")
        controlUp(in: window)
        driver.pressKey("j", keyCode: 38, modifiers: [.control, .option], in: window)
        XCTAssertTrue(browser.tabSwitcher.isActive)
        controlUp(in: window)
        XCTAssertEqual(browser.selectedItemID, ids[1])
        XCTAssertEqual(bindings.display(for: .nextTab), "⌥⌘↓", "⌃Tab no longer belongs to Next Tab")
    }
}
