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

    /// Another card in the question's place is nobody's answer: the typing is still there, so nothing closes.
    func testAReplacedLeaveQuestionKeepsThePage() async throws {
        try await scenario("⌘Q, ⌘W or ⌘R asking") { try await caseReplacedQuestionCancelsTheQuit() }
        try await scenario("window closing") { try await caseReplacedQuestionKeepsTheWindow() }
        try await scenario("Delete") { try await caseReplacedQuestionKeepsWhatIsDeleted() }
    }

    /// Delete asks about each page once, however late the page or whoever else asked.
    func testDeleteAsksEachPageOnce() async throws {
        try await scenario("a slow page is waited for") { try await caseSlowPageIsWaitedFor() }
        try await scenario("WebKit's late yes after Stay") { try await caseLateYesAfterStayClosesNothing() }
        try await scenario("⌘R asking, ⌘W") { try await caseCloseWhileReloadAsks() }
        try await scenario("the page's alert is up, ⌘W") { try await caseCloseUnderAnAlertAsks() }
        try await scenario("a hung page wakes up") { try await caseHungPageIsAskedOnce() }
        try await scenario("⌘Q while a folder's Delete asks") { try await caseQuitWhileAFolderDeleteAsks() }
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

    /// What an extension's "Open App?" or an iframe's permission question does: it takes the card's place.
    private func replaceQuestion(of tab: WebKitTab) {
        XCTAssertEqual(tab.state.pendingPrompt?.kind, .beforeUnload)
        tab.present(TabPrompt(kind: .permission, title: "Open “Notes”?", message: "An extension wants to open a link.") { _, _ in })
        XCTAssertEqual(tab.state.pendingPrompt?.kind, .permission)
    }

    private func askingTab(_ query: String = "", in window: NSWindow) async throws -> WebKitTab {
        let opened = try await openTabAndWait(fixtureURL("/unload" + query))
        let tab = try XCTUnwrap(opened as? WebKitTab)
        try await touch(tab, in: window)
        return tab
    }

    private func caseReplacedQuestionCancelsTheQuit() async throws {
        for (key, code) in [(nil, 0), ("w", 13), ("r", 15)] as [(String?, UInt16)] {
            let name = key ?? "⌘Q alone"
            let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
            registerUnloadRoutes()
            let tab = try await askingTab(in: window)
            let answers = installQuitHook()
            if let key {
                driver.sendKeyEquivalent(characters: key, modifierFlags: .command, keyCode: code, in: window)
                let asked = await waitUntil(timeout: 5) { tab.state.pendingPrompt?.kind == .beforeUnload }
                XCTAssertTrue(asked, name)
            }
            try pressQuit(in: window)
            let asked = await waitUntil(timeout: 5) { tab.state.pendingPrompt?.kind == .beforeUnload }
            XCTAssertTrue(asked, name)
            XCTAssertEqual(answers.values, [], name)
            replaceQuestion(of: tab)
            XCTAssertEqual(answers.values, [false], "\(name): the quit is off")
            XCTAssertFalse(tab.isClosed, name)
            XCTAssertNil(tab.pendingCloseRequest, name)
            XCTAssertTrue(tab.leaveAnswerWaiters.isEmpty, name)
            let typed = try await js("document.getElementById('f').value", in: tab) as? String
            XCTAssertEqual(typed, "x", name)
        }
    }

    private func caseReplacedQuestionKeepsTheWindow() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        registerUnloadRoutes()
        let tab = try await askingTab(in: window)
        window.performClose(nil)
        let asked = await waitUntil(timeout: 5) { tab.state.pendingPrompt?.kind == .beforeUnload }
        XCTAssertTrue(asked)
        replaceQuestion(of: tab)
        XCTAssertTrue(window.isVisible)
        XCTAssertFalse(tab.isClosed)
        // It isn't stuck: closing asks again, and Leave closes.
        tab.cancelPendingPrompt()
        window.performClose(nil)
        let again = await waitUntil(timeout: 5) { tab.state.pendingPrompt?.kind == .beforeUnload && self.promptShown(in: window) }
        XCTAssertTrue(again)
        try realPress("aere.leavePageLeaveButton", in: window)
        let closed = await waitUntil(timeout: 5) { !window.isVisible }
        XCTAssertTrue(closed)
    }

    private func caseReplacedQuestionKeepsWhatIsDeleted() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        registerUnloadRoutes()
        let browser = try browser, workspace = browser.workspace
        let tab = try await askingTab(in: window)
        workspace.pin(tab.id)
        // A quit waits on the same question: neither goes on.
        let answers = installQuitHook()
        try chooseMenuItem("aere.menu.deleteTab", for: .item(tab.id), in: browser)
        let asked = await waitUntil(timeout: 5) { tab.state.pendingPrompt?.kind == .beforeUnload }
        XCTAssertTrue(asked)
        try pressQuit(in: window)
        replaceQuestion(of: tab)
        XCTAssertEqual(answers.values, [false])
        XCTAssertNotNil(workspace.items[tab.id])
        XCTAssertFalse(tab.isClosed)
        XCTAssertTrue(browser.undoToasts.isEmpty)
    }

    /// WebKit gives the page 50 ms to hear about Stay and then says it may go. That isn't the page closing itself.
    private func caseLateYesAfterStayClosesNothing() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        registerUnloadRoutes()
        let opened = try await openTabAndWait(fixtureURL("/unload"))
        let tab = try XCTUnwrap(opened as? WebKitTab)
        try await touch(tab, in: window)
        driver.sendKeyEquivalent(characters: "w", modifierFlags: .command, keyCode: 13, in: window)
        let asked = await waitUntil(timeout: 5) { tab.state.pendingPrompt?.kind == .beforeUnload }
        XCTAssertTrue(asked)
        // In one go, before the page can have heard of it.
        let page = try webView(of: tab)
        tab.state.pendingPrompt?.resolve(accepted: false, answered: true)
        tab.webViewDidClose(page)
        XCTAssertFalse(tab.isClosed)
        // Later on, a page that closes itself does close.
        let heard = await waitUntilAsync(timeout: 5) { (try? await self.js("0", in: tab)) != nil }
        XCTAssertTrue(heard)
        XCTAssertFalse(tab.isClosed)
        tab.webViewDidClose(page)
        let closed = await waitUntil(timeout: 5) { tab.isClosed }
        XCTAssertTrue(closed)
    }

    /// The page waits for the answer about the reload and can't answer ⌘W as well: one question, one answer for both.
    private func caseCloseWhileReloadAsks() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        registerUnloadRoutes()
        let opened = try await openTabAndWait(fixtureURL("/unload"))
        let tab = try XCTUnwrap(opened as? WebKitTab)
        try await touch(tab, in: window)
        driver.sendKeyEquivalent(characters: "r", modifierFlags: .command, keyCode: 15, in: window)
        let asked = await waitUntil(timeout: 5) { self.promptShown(in: window) }
        XCTAssertTrue(asked)
        driver.sendKeyEquivalent(characters: "w", modifierFlags: .command, keyCode: 13, in: window)
        try await Task.sleep(for: .milliseconds(WebKitTab.closeAnswerTimeout * 1000 + 300))
        XCTAssertFalse(tab.isClosed, "Nobody has answered")
        XCTAssertTrue(promptShown(in: window))
        try realPress("aere.leavePageLeaveButton", in: window)
        let closed = await waitUntil(timeout: 5) { tab.isClosed }
        XCTAssertTrue(closed)
        XCTAssertEqual(tab.leaveQuestionsShown, 1)
    }

    /// A page behind its own alert can't be asked, so the alert goes first.
    private func caseCloseUnderAnAlertAsks() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        registerUnloadRoutes()
        let opened = try await openTabAndWait(fixtureURL("/unload"))
        let tab = try XCTUnwrap(opened as? WebKitTab)
        try await touch(tab, in: window)
        _ = try await js("setTimeout(() => alert('Saved!'), 0); 0", in: tab)
        let alerted = await waitUntil(timeout: 5) { tab.state.pendingPrompt?.kind == .alert }
        XCTAssertTrue(alerted)
        driver.sendKeyEquivalent(characters: "w", modifierFlags: .command, keyCode: 13, in: window)
        let asked = await waitUntil(timeout: 5) { tab.state.pendingPrompt?.kind == .beforeUnload }
        XCTAssertTrue(asked)
        XCTAssertFalse(tab.isClosed)
    }

    /// WebKit gives a page 50 ms and then says it may go. A page that needs longer still asks, and one that has nothing
    /// to ask goes as soon as it has answered.
    private func caseSlowPageIsWaitedFor() async throws {
        let limit = WebKitTab.closeAnswerTimeout
        WebKitTab.closeAnswerTimeout = 60
        defer { WebKitTab.closeAnswerTimeout = limit }
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let (folder, slow, other) = try await askingFolder(hang: 1_500, in: window)
        let browser = try browser, workspace = browser.workspace
        try chooseMenuItem("aere.menu.deleteFolder", for: .item(folder), in: browser)
        let asks = await waitUntil(timeout: 10) { slow.state.pendingPrompt?.kind == .beforeUnload && self.promptShown(in: window) }
        XCTAssertTrue(asks)
        XCTAssertEqual(other.closeRequestsAsked, 0, "The first page hasn't answered")
        try realPress("aere.leavePageStayButton", in: window)
        let stayed = await waitUntil(timeout: 5) { slow.pendingCloseRequest == nil && !self.promptShown(in: window) }
        XCTAssertTrue(stayed)
        XCTAssertNotNil(workspace.items[folder])
        XCTAssertFalse(slow.isClosed)

        fixtureServer.registerRoute("/unload-slow-yes") { _ in
            .html("""
            <!doctype html><title>Slow</title><input id=f autocomplete=off>
            <script>
            addEventListener('beforeunload', () => { const end = performance.now() + 1500; while (performance.now() < end) {} });
            </script>
            """)
        }
        let opened = try await openTabAndWait(fixtureURL("/unload-slow-yes"))
        let agrees = try XCTUnwrap(opened as? WebKitTab)
        try await touch(agrees, in: window)
        driver.sendKeyEquivalent(characters: "w", modifierFlags: .command, keyCode: 13, in: window)
        let closed = await waitUntil(timeout: 10) { agrees.isClosed }
        XCTAssertTrue(closed)
        XCTAssertEqual(agrees.leaveQuestionsShown, 0)
    }

    /// A folder with two pages, both typed in; the first one hangs for `hang` ms when it is first asked.
    private func askingFolder(hang: Int = 0, in window: NSWindow) async throws -> (folder: UUID, first: WebKitTab, second: WebKitTab) {
        fixtureServer.registerRoute("/unload-late") { _ in
            .html("""
            <!doctype html><title>Late</title><input id=f autocomplete=off>
            <script>
            let asked = 0;
            addEventListener('beforeunload', e => {
                if (asked++) { e.preventDefault(); e.returnValue = 'x'; return; }
                const end = performance.now() + Number(new URLSearchParams(location.search).get('ms'));
                while (performance.now() < end) {}
                e.preventDefault(); e.returnValue = 'x';
            });
            </script>
            """)
        }
        registerUnloadRoutes()
        let browser = try browser, workspace = browser.workspace
        let folder = workspace.newFolder(in: browser.currentSpace, containing: nil, name: "Trips").id
        for path in ["/unload-late?ms=\(hang)", "/unload"] {
            let opened = try await openTabAndWait(fixtureURL(path))
            let tab = try XCTUnwrap(opened as? WebKitTab)
            workspace.pin(tab.id)
            workspace.move(tab.id, to: .pinned, parentID: folder, index: nil, in: browser.currentSpace)
            try await touch(tab, in: window)
        }
        let tabs = workspace.itemsInside(folder: folder).compactMap { $0.tab as? WebKitTab }
        let first = try XCTUnwrap(tabs.first { $0.state.url?.path == "/unload-late" })
        let second = try XCTUnwrap(tabs.first { $0.state.url?.path == "/unload" })
        XCTAssertTrue(tabs.first === first, "It is asked first")
        return (folder, first, second)
    }

    /// The first page doesn't answer in time (it may go), then wakes up and asks after all, while the second one's question is
    /// up. The person's Leave is the answer, unless they typed in it since.
    private func caseHungPageIsAskedOnce() async throws {
        for typesAgain in [false, true] {
            let name = typesAgain ? "typed again" : "left alone"
            let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
            let (folder, hung, other) = try await askingFolder(hang: Int(WebKitTab.closeAnswerTimeout * 1000) + 1_500, in: window)
            let browser = try browser, workspace = browser.workspace
            try chooseMenuItem("aere.menu.deleteFolder", for: .item(folder), in: browser)
            let otherAsks = await waitUntil(timeout: WebKitTab.closeAnswerTimeout + 5) { other.state.pendingPrompt?.kind == .beforeUnload }
            XCTAssertTrue(otherAsks, name)
            XCTAssertEqual(hung.leaveQuestionsShown, 0, "\(name): the first one timed out")
            let wokeUp = await waitUntil(timeout: 5) { hung.state.pendingPrompt?.kind == .beforeUnload }
            XCTAssertTrue(wokeUp, name)
            XCTAssertNotNil(workspace.items[folder], name)

            browser.selectTab(id: hung.id)
            let hungIsUp = await waitUntil(timeout: 5) { self.promptShown(in: window) }
            XCTAssertTrue(hungIsUp, name)
            try realPress("aere.leavePageLeaveButton", in: window)
            let hungAnswered = await waitUntil(timeout: 5) { hung.state.pendingPrompt == nil && !self.promptShown(in: window) }
            XCTAssertTrue(hungAnswered, name)
            XCTAssertNotNil(workspace.items[folder], "\(name): the other page hasn't answered")
            if typesAgain {
                window.makeFirstResponder(try webView(of: hung))
                driver.typeKeys("y", in: window)
            }

            browser.selectTab(id: other.id)
            let otherIsUp = await waitUntil(timeout: 5) { self.promptShown(in: window) }
            XCTAssertTrue(otherIsUp, name)
            try realPress("aere.leavePageLeaveButton", in: window)
            if typesAgain {
                let asksAgain = await waitUntil(timeout: 8) { hung.state.pendingPrompt?.kind == .beforeUnload }
                XCTAssertTrue(asksAgain, name)
                XCTAssertNotNil(workspace.items[folder], name)
                continue
            }
            let gone = await waitUntil(timeout: 5) { workspace.items[folder] == nil }
            XCTAssertTrue(gone, name)
            XCTAssertEqual([hung, other].map(\.leaveQuestionsShown), [1, 1], name)
            XCTAssertEqual([hung, other].map(\.closeRequestsAsked), [1, 1], name)
        }
    }

    /// The first page said Leave, the second is asking, and the person quits. The quit asks in its own order (the first page
    /// may be asked for it); once every page said Leave, the folder is gone before the quit goes on.
    private func caseQuitWhileAFolderDeleteAsks() async throws {
        for round in 1...4 {
            let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
            let (folder, first, second) = try await askingFolder(in: window)
            let browser = try browser, workspace = browser.workspace
            let answers = installQuitHook()
            try chooseMenuItem("aere.menu.deleteFolder", for: .item(folder), in: browser)
            let firstAsks = await waitUntil(timeout: 5) { first.state.pendingPrompt != nil && self.promptShown(in: window) }
            XCTAssertTrue(firstAsks, "\(round)")
            try realPress("aere.leavePageLeaveButton", in: window)
            let secondAsks = await waitUntil(timeout: 5) { second.state.pendingPrompt != nil }
            XCTAssertTrue(secondAsks, "\(round)")

            var isGoneAtQuit: Bool?
            AereAppDelegate.quitAnswersForTests = { allowed in
                answers.values.append(allowed)
                isGoneAtQuit = workspace.items[folder] == nil
            }
            try pressQuit(in: window)
            // Whichever it asks first, its question comes forward.
            for tab in first.pendingCloseRequest == nil ? [second] : [first, second] {
                let asks = await waitUntil(timeout: 5) {
                    browser.selectedItemID == tab.id && tab.state.pendingPrompt != nil && self.promptShown(in: window)
                }
                XCTAssertTrue(asks, "\(round)")
                XCTAssertNotNil(workspace.items[folder], "\(round)")
                XCTAssertEqual(answers.values, [], "\(round)")
                try realPress("aere.leavePageLeaveButton", in: window)
                let answered = await waitUntil(timeout: 5) { tab.state.pendingPrompt == nil }
                XCTAssertTrue(answered, "\(round)")
            }
            let quits = await waitUntil(timeout: 5) { answers.values == [true] }
            XCTAssertTrue(quits, "\(round): \(answers.values)")
            XCTAssertEqual(isGoneAtQuit, true, "\(round): asked \([first, second].map(\.leaveQuestionsShown))")
        }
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
