@testable import Aere_Browser
import AppKit
import XCTest

/// (Decisions 2026-12-13) ⌘Q while a tab's "Leave this page?" is already on screen (from ⌘W or ⌘R): the quit is no
/// longer cancelled silently. The question comes forward (its tab is selected); Leave lets the quit go on (asking the
/// other pages that need it), Stay cancels it. The test host never quits: `AereAppDelegate.quitAnswersForTests` gets
/// the answer AppKit would have. docs/features/pages-2026-12-13.md.
extension PageSafetyE2ETests {
    func testQuitWhileLeavePageQuestionIsShowing() async throws {
        try await scenario("⌘W asking, ⌘Q, Stay cancels the quit") { try await caseQuitJoinsCloseQuestionStay() }
        try await scenario("⌘W asking, ⌘Q, Leave goes on to the next page") { try await caseQuitJoinsCloseQuestionLeave() }
        try await scenario("⌘R asking, ⌘Q, Stay then Leave") { try await caseQuitJoinsReloadQuestion() }
    }

    // MARK: Cases

    private func caseQuitJoinsCloseQuestionStay() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        registerUnloadRoutes()
        let browser = try browser
        let other = try await openTabAndWait(fixtureURL("/page-b"))
        let tabOpened = try await openTabAndWait(fixtureURL("/unload"))
        let tab = try XCTUnwrap(tabOpened as? WebKitTab)
        try await touch(tab, in: window)
        let answers = installQuitHook()

        driver.sendKeyEquivalent(characters: "w", modifierFlags: .command, keyCode: 13, in: window)
        let asked = await waitUntil(timeout: 5) { self.promptShown(in: window) }
        XCTAssertTrue(asked, "⌘W asks")
        // The person looks at another tab; the question waits on its own tab.
        browser.selectTab(id: other.id)
        let away = await waitUntil(timeout: 3) { !self.promptShown(in: window) }
        XCTAssertTrue(away, "The question belongs to its tab")

        try pressQuit(in: window)
        let forward = await waitUntil(timeout: 5) { browser.selectedItemID == tab.id && self.promptShown(in: window) }
        XCTAssertTrue(forward, "⌘Q brings the asking tab and its question forward (selected \(String(describing: browser.selectedItemID)))")
        try await Task.sleep(for: .milliseconds(WebKitTab.closeAnswerTimeout * 1000 + 300))
        XCTAssertEqual(answers.values, [], "The quit waits for the person (not cancelled silently, no timeout)")

        try realPress("aere.leavePageStayButton", in: window)
        let stayed = await waitUntil(timeout: 5) { answers.values == [false] }
        XCTAssertTrue(stayed, "Stay cancels the quit (\(answers.values))")
        XCTAssertFalse(tab.isClosed, "Stay keeps the tab")
        XCTAssertFalse(AereAppController.shared.isAskingPagesBeforeQuitting)
        let gone = await waitUntil(timeout: 3) { !self.promptShown(in: window) }
        XCTAssertTrue(gone)
    }

    private func caseQuitJoinsCloseQuestionLeave() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        registerUnloadRoutes()
        let browser = try browser
        let secondOpened = try await openTabAndWait(fixtureURL("/unload?n=2"))
        let second = try XCTUnwrap(secondOpened as? WebKitTab)
        try await touch(second, in: window)
        let firstOpened = try await openTabAndWait(fixtureURL("/unload?n=1"))
        let first = try XCTUnwrap(firstOpened as? WebKitTab)
        try await touch(first, in: window)
        let answers = installQuitHook()

        driver.sendKeyEquivalent(characters: "w", modifierFlags: .command, keyCode: 13, in: window)
        let asked = await waitUntil(timeout: 5) { self.promptShown(in: window) }
        XCTAssertTrue(asked, "⌘W asks")
        try pressQuit(in: window)
        XCTAssertEqual(answers.values, [], "Not cancelled silently")
        XCTAssertEqual(browser.selectedItemID, first.id)

        try realPress("aere.leavePageLeaveButton", in: window)
        let closed = await waitUntil(timeout: 5) { first.isClosed }
        XCTAssertTrue(closed, "Leave closes the tab (the ⌘W it answered)")
        // The quit goes on: the other page with typing asks next, on its own tab.
        let next = await waitUntil(timeout: 5) { browser.selectedItemID == second.id && self.promptShown(in: window) }
        XCTAssertTrue(next, "The next page that needs it is asked (asks \(second.beforeUnloadAsks), answers \(answers.values))")
        XCTAssertEqual(answers.values, [])
        try realPress("aere.leavePageLeaveButton", in: window)
        let quit = await waitUntil(timeout: 5) { answers.values == [true] }
        XCTAssertTrue(quit, "Leave on every page: Aere quits (\(answers.values))")
    }

    private func caseQuitJoinsReloadQuestion() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        registerUnloadRoutes()
        let tabOpened = try await openTabAndWait(fixtureURL("/unload"))
        let tab = try XCTUnwrap(tabOpened as? WebKitTab)
        try await touch(tab, in: window)
        let answers = installQuitHook()

        driver.sendKeyEquivalent(characters: "r", modifierFlags: .command, keyCode: 15, in: window)
        let asked = await waitUntil(timeout: 5) { self.promptShown(in: window) }
        XCTAssertTrue(asked, "⌘R asks")
        try pressQuit(in: window)
        try await Task.sleep(for: .milliseconds(WebKitTab.closeAnswerTimeout * 1000 + 300))
        XCTAssertEqual(answers.values, [], "The quit waits on the reload's question (no timeout lets it through)")
        XCTAssertEqual(tab.closeRequestsAsked, 0, "The page isn't asked a second time")
        try realPress("aere.leavePageStayButton", in: window)
        let stayed = await waitUntil(timeout: 5) { answers.values == [false] }
        XCTAssertTrue(stayed, "Stay cancels the quit (\(answers.values))")

        // The first question's card fades out; the next one must be the page's new question, not that card.
        let cleared = await waitUntil(timeout: 3) { !self.promptShown(in: window) && tab.state.pendingPrompt == nil }
        XCTAssertTrue(cleared)
        answers.values.removeAll()
        driver.sendKeyEquivalent(characters: "r", modifierFlags: .command, keyCode: 15, in: window)
        let again = await waitUntil(timeout: 5) { tab.state.pendingPrompt?.kind == .beforeUnload && self.promptShown(in: window) }
        XCTAssertTrue(again)
        try pressQuit(in: window)
        XCTAssertTrue(AereAppController.shared.isAskingPagesBeforeQuitting, "The quit waits (answers \(answers.values), "
                      + "prompt \(String(describing: tab.state.pendingPrompt?.kind)), waiters \(tab.leaveAnswerWaiters.count), "
                      + "request \(tab.pendingCloseRequest != nil))")
        try realPress("aere.leavePageLeaveButton", in: window)
        let quit = await waitUntil(timeout: 5) { answers.values == [true] }
        let tabs = AereAppController.shared.browserControllers.flatMap { browser in
            browser.workspace.items.values.compactMap { $0.tab as? WebKitTab }.map { other in
                (other.state.url?.path ?? "-") + " prompt=\(other.state.pendingPrompt != nil) req=\(other.pendingCloseRequest != nil)"
            }
        }
        XCTAssertTrue(quit, "Leave lets the quit go on (\(answers.values), asking \(AereAppController.shared.isAskingPagesBeforeQuitting), "
                      + "prompt \(String(describing: tab.state.pendingPrompt?.kind)), waiters \(tab.leaveAnswerWaiters.count), "
                      + "request \(tab.pendingCloseRequest != nil), asks \(tab.beforeUnloadAsks), closeAsks \(tab.closeRequestsAsked), "
                      + "awaiting \(tab.awaitingTryClose), tabs \(tabs))")
    }

    // MARK: Helpers

    final class QuitAnswers { var values: [Bool] = [] }

    private func installQuitHook() -> QuitAnswers {
        let answers = QuitAnswers()
        AereAppDelegate.quitAnswersForTests = { answers.values.append($0) }
        addTeardownBlock { @MainActor in AereAppDelegate.quitAnswersForTests = nil }
        return answers
    }

    private func promptShown(in window: NSWindow) -> Bool {
        driver.findView(identifier: "aere.leavePagePrompt", in: window) != nil
    }

    /// A real ⌘Q key event through the menu bar (the app's Quit item, as the person's key press reaches it).
    private func pressQuit(in window: NSWindow) throws {
        XCTAssertNotNil(AereAppDelegate.quitAnswersForTests, "Never quit the test host")
        guard AereAppDelegate.quitAnswersForTests != nil else { return }
        let mainMenu = try XCTUnwrap(NSApp.mainMenu, "The test host has a menu bar")
        func quitItem(in menu: NSMenu) -> NSMenuItem? {
            for item in menu.items {
                if item.keyEquivalent == "q", item.keyEquivalentModifierMask == .command { return item }
                if let found = item.submenu.flatMap(quitItem) { return found }
            }
            return nil
        }
        let item = try XCTUnwrap(quitItem(in: mainMenu), "⌘Q is in the menu bar")
        XCTAssertEqual(item.action, #selector(NSApplication.terminate(_:)), "⌘Q is Quit (\(item.title))")
        guard item.action == #selector(NSApplication.terminate(_:)) else { return }
        let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
                                                   timestamp: ProcessInfo.processInfo.systemUptime,
                                                   windowNumber: window.windowNumber, context: nil, characters: "q",
                                                   charactersIgnoringModifiers: "q", isARepeat: false, keyCode: 12))
        XCTAssertTrue(mainMenu.performKeyEquivalent(with: event), "The menu bar takes ⌘Q")
    }
}
