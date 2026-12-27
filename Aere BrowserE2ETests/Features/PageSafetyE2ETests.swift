@testable import Aere_Browser
import AppKit
import Foundation
import Network
import Security
import WebKit
import XCTest
import os

/// (Pages 2026-12-13) What a page can ask or run into on the way: HTTP sign-in (Basic), "Leave this page?"
/// (`beforeunload`), the certificate card's details and "Visit anyway (not safe)", and the offline / connection-lost
/// messages. docs/features/pages-2026-12-13.md.
@MainActor
final class PageSafetyE2ETests: AereE2ETestCase {
    override func tearDownWithError() throws {
        CertificateExceptions.removeAll()
        try super.tearDownWithError()
    }

    // MARK: HTTP sign-in

    /// Wrong password → "That didn't work" → right password with "Remember in Passwords" → page; saved only once the
    /// site took it; next time the saved login is typed in; Cancel shows the server's own 401 page; three failures stop
    /// asking; two frames of the same site share one sheet; closing the tab cancels; an agent's tab never asks.
    func testHTTPSignInSheet() async throws {
        try await scenario("log in, wrong then right, remember") { try await caseWrongThenRightAndRemember() }
        try await scenario("saved login typed in") { try await caseSavedLoginIsTypedIn() }
        try await scenario("cancel shows the 401 page") { try await caseCancelShowsServerPage() }
        try await scenario("three failures stop asking") { try await caseStopsAfterThreeFailures() }
        try await scenario("one sheet for two frames") { try await caseOneSheetForTwoFrames() }
        try await scenario("closing the tab cancels") { try await caseClosingTheTabCancels() }
        try await scenario("agent tab never asks") { try await caseAgentTabNeverAsks() }
    }

    private func caseWrongThenRightAndRemember() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        registerAuthRoutes()
        let tab = try XCTUnwrap(try browser.openTab(url: fixtureURL("/auth")) as? WebKitTab)
        let sheet = await waitUntil(timeout: 8) { self.driver.findView(identifier: "aere.httpAuthSheet", in: window) != nil }
        XCTAssertTrue(sheet, "The site's sign-in sheet shows on the tab")
        let host = "127.0.0.1:\(fixtureServer.primaryBaseURL.port ?? 0)"
        XCTAssertEqual(driver.findView(identifier: "aere.httpAuthSheet", in: window)?.accessibilityLabel(), "Log in to \(host)")
        XCTAssertNotNil(driver.findView(identifier: "aere.httpAuthWarning", in: window), "Plain http: the warning line")
        XCTAssertNil(driver.findView(identifier: "aere.httpAuthFailedNote", in: window))
        XCTAssertNotNil(driver.findView(identifier: "aere.httpAuthRemember", in: window), "Loopback http may remember")
        await saveComposedSnapshot(window: window, "pages-auth-sheet-light")

        try typeInto("aere.httpAuthUsername", "alice", in: window)
        driver.pressKey("\t", keyCode: 48, in: window)
        let passwordField = try XCTUnwrap(driver.findView(identifier: "aere.httpAuthPassword", in: window) as? NSTextField)
        XCTAssertTrue(window.firstResponder === passwordField.currentEditor(), "Tab goes to the password")
        XCTAssertNotNil(tab.state.httpAuthPrompt, "Tab sends nothing")
        try typeInto("aere.httpAuthPassword", "wrong", in: window)
        try realPress("aere.httpAuthLogInButton", in: window)
        let retried = await waitUntil(timeout: 8) { self.driver.findView(identifier: "aere.httpAuthFailedNote", in: window) != nil }
        XCTAssertTrue(retried, "A wrong password asks again, with \"That didn't work\"")
        XCTAssertEqual((driver.findView(identifier: "aere.httpAuthUsername", in: window) as? NSTextField)?.stringValue, "alice",
                       "The user name typed stays")
        XCTAssertEqual(tab.httpAuthSheetsShown, 2)

        try typeInto("aere.httpAuthPassword", "Fake-pass-1", in: window)
        try realPress("aere.httpAuthRemember", in: window)
        driver.pressReturn(in: window)
        let welcome = await waitForLoad(of: tab, title: "Welcome")
        XCTAssertTrue(welcome, "The right password opens the page")
        XCTAssertNil(driver.findView(identifier: "aere.httpAuthSheet", in: window))
        let origin = try XCTUnwrap(PasswordPolicy.origin(of: fixtureURL("/")))
        let manager = try passwordManager
        let saved = await waitUntilAsync(timeout: 5) {
            await manager.backend.password(profileID: tab.profile.id, origin: origin, username: "alice") == "Fake-pass-1"
        }
        XCTAssertTrue(saved, "Remember in Passwords saved the login the site took (never the wrong one)")
    }

    private func caseSavedLoginIsTypedIn() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Dark"])
        registerAuthRoutes()
        let origin = try XCTUnwrap(PasswordPolicy.origin(of: fixtureURL("/")))
        let profileID = try browser.currentSpace.profileID
        _ = try await passwordManager.backend.save(profileID: profileID, origin: origin, username: "alice", password: "Fake-pass-1")
        let tab = try XCTUnwrap(try browser.openTab(url: fixtureURL("/auth")) as? WebKitTab)
        let sheet = await waitUntil(timeout: 8) { self.driver.findView(identifier: "aere.httpAuthSheet", in: window) != nil }
        XCTAssertTrue(sheet, "Still asks: the saved login is offered, not sent behind the person's back")
        XCTAssertEqual((driver.findView(identifier: "aere.httpAuthUsername", in: window) as? NSTextField)?.stringValue, "alice")
        XCTAssertEqual((driver.findView(identifier: "aere.httpAuthPassword", in: window) as? NSTextField)?.stringValue, "Fake-pass-1")
        XCTAssertEqual(driver.findView(identifier: "aere.httpAuthRemember", in: window)?.accessibilityValue() as? String, "on")
        await saveComposedSnapshot(window: window, "pages-auth-sheet-dark")
        try realPress("aere.httpAuthLogInButton", in: window)
        let welcome = await waitForLoad(of: tab, title: "Welcome")
        XCTAssertTrue(welcome)
    }

    private func caseCancelShowsServerPage() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        registerAuthRoutes()
        let tab = try XCTUnwrap(try browser.openTab(url: fixtureURL("/auth")) as? WebKitTab)
        let sheet = await waitUntil(timeout: 8) { self.driver.findView(identifier: "aere.httpAuthSheet", in: window) != nil }
        XCTAssertTrue(sheet)
        try realPress("aere.httpAuthCancelButton", in: window)
        let page = await waitForLoad(of: tab, title: "Need login")
        XCTAssertTrue(page, "Cancel shows the server's own 401 page (title \(tab.state.title), loading \(tab.state.isLoading), "
                      + "failure \(String(describing: tab.state.navigationFailure)), sheets \(tab.httpAuthSheetsShown), "
                      + "sheet \(tab.state.httpAuthPrompt != nil), requests \(fixtureServer.requestCount(matchingPath: "/auth")))")
        let text = try await js("document.getElementById('denied')?.textContent", in: tab) as? String
        XCTAssertEqual(text, "Server says no")
        XCTAssertNil(tab.state.navigationFailure, "Not an Aere error card")
    }

    private func caseStopsAfterThreeFailures() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        registerAuthRoutes()
        let tab = try XCTUnwrap(try browser.openTab(url: fixtureURL("/auth")) as? WebKitTab)
        for attempt in 1...HTTPAuthPrompt.maxAttempts {
            let shown = await waitUntil(timeout: 8) { tab.httpAuthSheetsShown == attempt && tab.state.httpAuthPrompt != nil }
            XCTAssertTrue(shown, "Sheet \(attempt)")
            try typeInto("aere.httpAuthUsername", attempt == 1 ? "bob" : "", in: window)
            try typeInto("aere.httpAuthPassword", "nope\(attempt)", in: window)
            driver.pressReturn(in: window)
        }
        let page = await waitForLoad(of: tab, title: "Need login")
        XCTAssertTrue(page, "After three wrong passwords the page gets the server's 401")
        XCTAssertEqual(tab.httpAuthSheetsShown, HTTPAuthPrompt.maxAttempts)
        XCTAssertEqual(tab.httpAuthGaveUp, 1)
        XCTAssertNil(driver.findView(identifier: "aere.httpAuthSheet", in: window))
    }

    private func caseOneSheetForTwoFrames() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        registerAuthRoutes()
        let tab = try XCTUnwrap(try browser.openTab(url: fixtureURL("/auth-frames")) as? WebKitTab)
        let sheet = await waitUntil(timeout: 8) { self.driver.findView(identifier: "aere.httpAuthSheet", in: window) != nil }
        XCTAssertTrue(sheet)
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertEqual(tab.httpAuthSheetsShown, 1, "Both frames wait for one sheet")
        try typeInto("aere.httpAuthUsername", "alice", in: window)
        try typeInto("aere.httpAuthPassword", "Fake-pass-1", in: window)
        driver.pressReturn(in: window)
        let both = await waitUntilAsync(timeout: 8) {
            let count = try? await self.js("""
                [...document.querySelectorAll('iframe')].filter(f => {
                  try { return f.contentDocument && f.contentDocument.title === 'Welcome'; } catch (e) { return false; }
                }).length
                """, in: tab) as? Int
            return count == 2
        }
        XCTAssertTrue(both, "One login signs both frames in")
        XCTAssertEqual(tab.httpAuthSheetsShown, 1)
    }

    private func caseClosingTheTabCancels() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        registerAuthRoutes()
        let tab = try XCTUnwrap(try browser.openTab(url: fixtureURL("/auth")) as? WebKitTab)
        let sheet = await waitUntil(timeout: 8) { self.driver.findView(identifier: "aere.httpAuthSheet", in: window) != nil }
        XCTAssertTrue(sheet)
        driver.sendKeyEquivalent(characters: "w", modifierFlags: .command, keyCode: 13, in: window)
        let closed = await waitUntil(timeout: 5) { tab.isClosed }
        XCTAssertTrue(closed, "⌘W closes the tab under its sign-in sheet")
        XCTAssertNil(tab.state.httpAuthPrompt)
        XCTAssertNil(driver.findView(identifier: "aere.httpAuthSheet", in: window))
    }

    private func caseAgentTabNeverAsks() async throws {
        relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        registerAuthRoutes()
        let opened = try await openTabAndWait(fixtureURL("/page-a?title=Agent"))
        let tab = try XCTUnwrap(opened as? WebKitTab)
        tab.state.agentControl = AgentControlState(sessionID: .make(), agentName: "Claude Code", colorHex: "#C0392B")
        defer { tab.state.agentControl = nil }
        _ = try await js("window.__status = 0; fetch('/auth').then(r => { window.__status = r.status; }); 0", in: tab)
        let got401 = await waitUntilAsync(timeout: 8) {
            ((try? await self.js("window.__status", in: tab)) as? Int) == 401
        }
        XCTAssertTrue(got401, "The agent's page gets the 401, exactly as before the sheet existed")
        XCTAssertEqual(tab.httpAuthSheetsShown, 0)
        XCTAssertNil(tab.state.httpAuthPrompt)
    }

    // MARK: Leave this page?

    /// A page with a `beforeunload` handler that the person typed in asks on ⌘W, reload, navigating away and quitting;
    /// Stay keeps everything, Leave goes on. Untouched pages and agents' tabs never ask.
    func testLeavePagePrompt() async throws {
        try await scenario("untouched page never asks") { try await caseUntouchedPageClosesAtOnce() }
        try await scenario("close tab: stay, then leave") { try await caseCloseTabStayThenLeave() }
        try await scenario("delete: stay, then leave") { try await caseDeleteAsks() }
        try await scenario("changed while a delete asks") { try await caseChangedWhileDeleteAsks() }
        try await scenario("folder: leave, then stay") { try await caseFolderLeaveThenStay() }
        try await scenario("folder: put in, asked again") { try await caseFolderChangesWhileDeleteAsks() }
        try await scenario("folder: two slow pages nobody touched") { try await caseSlowUntouchedPagesGo() }
        try await scenario("window closed while a delete asks") { try await caseWindowClosesWhileDeleteAsks() }
        try await scenario("delete from the keyboard, with ⌘W, archive") { try await caseOtherWaysToDeleteAsk() }
        try await scenario("reload and navigation ask") { try await caseReloadAndNavigationAsk() }
        try await scenario("quit and window close ask") { try await caseQuitAndWindowCloseAsk() }
        try await scenario("agent tab leaves") { try await caseAgentTabLeaves() }
    }

    private func caseUntouchedPageClosesAtOnce() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        registerUnloadRoutes()
        let opened = try await openTabAndWait(fixtureURL("/unload"))
        let tab = try XCTUnwrap(opened as? WebKitTab)
        driver.sendKeyEquivalent(characters: "w", modifierFlags: .command, keyCode: 13, in: window)
        let closed = await waitUntil(timeout: 5) { tab.isClosed }
        XCTAssertTrue(closed, "Nobody touched the page: WebKit lets it go without asking (asked \(tab.closeRequestsAsked), "
                      + "prompts \(tab.beforeUnloadAsks), awaiting \(tab.awaitingTryClose))")
        XCTAssertEqual(tab.beforeUnloadSkippedWithoutInput, tab.beforeUnloadAsks, "Never shown")
        XCTAssertNil(driver.findView(identifier: "aere.leavePagePrompt", in: window))
    }

    private func caseCloseTabStayThenLeave() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        registerUnloadRoutes()
        let opened = try await openTabAndWait(fixtureURL("/unload"))
        let tab = try XCTUnwrap(opened as? WebKitTab)
        try await touch(tab, in: window)
        driver.sendKeyEquivalent(characters: "w", modifierFlags: .command, keyCode: 13, in: window)
        let asked = await waitUntil(timeout: 5) { self.driver.findView(identifier: "aere.leavePagePrompt", in: window) != nil }
        XCTAssertTrue(asked, "⌘W on a page with unsaved typing asks first")
        XCTAssertEqual(driver.findView(identifier: "aere.leavePagePrompt", in: window)?.accessibilityLabel(), "Leave this page?")
        XCTAssertEqual((driver.findView(identifier: "aere.leavePageMessage", in: window) as? NSTextField)?.stringValue,
                       "Changes you made may not be saved.")
        await saveComposedSnapshot(window: window, "pages-leave-prompt")
        try realPress("aere.leavePageStayButton", in: window)
        let stayed = await waitUntil(timeout: 3) { self.driver.findView(identifier: "aere.leavePagePrompt", in: window) == nil }
        XCTAssertTrue(stayed)
        try await Task.sleep(for: .milliseconds(WebKitTab.closeAnswerTimeout * 1000 + 300))
        XCTAssertFalse(tab.isClosed, "Stay keeps the tab (and no timeout closes it later)")
        let kept = try await js("document.getElementById('f').value", in: tab) as? String
        XCTAssertEqual(kept, "x")

        driver.sendKeyEquivalent(characters: "w", modifierFlags: .command, keyCode: 13, in: window)
        let again = await waitUntil(timeout: 5) { self.driver.findView(identifier: "aere.leavePagePrompt", in: window) != nil }
        XCTAssertTrue(again)
        try realPress("aere.leavePageLeaveButton", in: window)
        let closed = await waitUntil(timeout: 5) { tab.isClosed }
        XCTAssertTrue(closed, "Leave closes the tab")
        XCTAssertEqual(tab.beforeUnloadAsks, 2)
    }

    /// Delete Tab (pinned) and Delete Folder ask the page as ⌘W does.
    private func caseDeleteAsks() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        registerUnloadRoutes()
        let browser = try browser, workspace = browser.workspace
        for (item, folderID) in [("tab", nil), ("folder", workspace.newFolder(in: browser.currentSpace, containing: nil, name: "Trips").id)] as [(String, UUID?)] {
            let opened = try await openTabAndWait(fixtureURL("/unload"))
            let tab = try XCTUnwrap(opened as? WebKitTab)
            workspace.pin(tab.id)
            if let folderID { workspace.move(tab.id, to: .pinned, parentID: folderID, index: nil, in: browser.currentSpace) }
            try await touch(tab, in: window)
            let target = folderID ?? tab.id, menuItem = folderID == nil ? "aere.menu.deleteTab" : "aere.menu.deleteFolder"
            try chooseMenuItem(menuItem, for: .item(target), in: browser)
            let asked = await waitUntil(timeout: 5) { self.driver.findView(identifier: "aere.leavePagePrompt", in: window) != nil }
            XCTAssertTrue(asked, item)
            XCTAssertNotNil(workspace.items[target], item)
            try realPress("aere.leavePageStayButton", in: window)
            let stayed = await waitUntil(timeout: 3) { self.driver.findView(identifier: "aere.leavePagePrompt", in: window) == nil }
            XCTAssertTrue(stayed, item)
            XCTAssertNotNil(workspace.items[target], "\(item): Stay keeps it")
            XCTAssertFalse(tab.isClosed, item)

            try chooseMenuItem(menuItem, for: .item(target), in: browser)
            let again = await waitUntil(timeout: 5) { self.driver.findView(identifier: "aere.leavePagePrompt", in: window) != nil }
            XCTAssertTrue(again, item)
            try realPress("aere.leavePageLeaveButton", in: window)
            let gone = await waitUntil(timeout: 5) { workspace.items[target] == nil }
            XCTAssertTrue(gone, "\(item): Leave deletes it")
            XCTAssertNotNil(browser.undoToasts.last, item)
        }
    }

    /// A pinned tab of the page that asks, typed in.
    private func askingPinnedTab(in window: NSWindow) async throws -> WebKitTab {
        let opened = try await openTabAndWait(fixtureURL("/unload"))
        let tab = try XCTUnwrap(opened as? WebKitTab)
        try browser.workspace.pin(tab.id)
        try await touch(tab, in: window)
        return tab
    }

    private func waitForLeaveQuestion(_ isUp: Bool = true, in window: NSWindow, _ what: String) async {
        let done = await waitUntil(timeout: 5) { (self.driver.findView(identifier: "aere.leavePagePrompt", in: window) != nil) == isUp }
        XCTAssertTrue(done, what)
    }

    /// Moved to another profile (its page closes) or unpinned while Delete asks: nothing is deleted.
    private func caseChangedWhileDeleteAsks() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        registerUnloadRoutes()
        let browser = try browser, workspace = browser.workspace
        let (profile, work) = try workspace.createProfileWithSpace(name: "Work")
        let moved = try await askingPinnedTab(in: window)
        try chooseMenuItem("aere.menu.deleteTab", for: .item(moved.id), in: browser)
        await waitForLeaveQuestion(in: window, "moved")
        workspace.moveToSpace(moved.id, spaceID: work.id)
        XCTAssertTrue(moved.isClosed, "It is another profile's page now")
        await waitForLeaveQuestion(false, in: window, "moved")
        XCTAssertEqual(workspace.items[moved.id]?.spaceID, work.id)
        XCTAssertEqual(workspace.items[moved.id]?.profileID, profile.id)
        XCTAssertEqual(workspace.items[moved.id]?.section, .pinned)
        XCTAssertTrue(browser.undoToasts.isEmpty)

        let unpinned = try await askingPinnedTab(in: window)
        try chooseMenuItem("aere.menu.deleteTab", for: .item(unpinned.id), in: browser)
        await waitForLeaveQuestion(in: window, "unpinned")
        workspace.unpin(unpinned.id)
        try realPress("aere.leavePageLeaveButton", in: window)
        await waitForLeaveQuestion(false, in: window, "unpinned")
        XCTAssertEqual(workspace.items[unpinned.id]?.section, .today)
        XCTAssertFalse(unpinned.isClosed)
        XCTAssertEqual(browser.selectedItemID, unpinned.id)
        XCTAssertTrue(browser.undoToasts.isEmpty)

        // Its page crashes under the question: nobody said Leave, nor Stay.
        let crashed = try await askingPinnedTab(in: window)
        try chooseMenuItem("aere.menu.deleteTab", for: .item(crashed.id), in: browser)
        await waitForLeaveQuestion(in: window, "crashed")
        try await crash(crashed)
        let told = await waitUntil(timeout: 5) { browser.rootView.pageNotice.message?.hasSuffix("changed, so it was kept.") == true }
        XCTAssertTrue(told)
        XCTAssertEqual(workspace.items[crashed.id]?.section, .pinned)
    }

    /// Two pages with typing in one folder: both are asked, and one Stay keeps all of it.
    private func caseFolderLeaveThenStay() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        registerUnloadRoutes()
        let browser = try browser, workspace = browser.workspace
        let folder = workspace.newFolder(in: browser.currentSpace, containing: nil, name: "Trips")
        var tabs: [WebKitTab] = []
        for _ in 0..<2 {
            let tab = try await askingPinnedTab(in: window)
            workspace.move(tab.id, to: .pinned, parentID: folder.id, index: nil, in: browser.currentSpace)
            tabs.append(tab)
        }
        func asks() -> Int { tabs.reduce(0) { $0 + $1.beforeUnloadAsks } }
        for answer in ["aere.leavePageStayButton", "aere.leavePageLeaveButton"] {
            let before = asks()
            try chooseMenuItem("aere.menu.deleteFolder", for: .item(folder.id), in: browser)
            await waitForLeaveQuestion(in: window, "first")
            XCTAssertEqual(asks(), before + 1, "One after the other")
            try realPress("aere.leavePageLeaveButton", in: window)
            let second = await waitUntil(timeout: 5) {
                asks() == before + 2 && self.driver.findView(identifier: "aere.leavePagePrompt", in: window) != nil
            }
            XCTAssertTrue(second)
            XCTAssertNotNil(workspace.items[folder.id])
            try realPress(answer, in: window)
            await waitForLeaveQuestion(false, in: window, "second")
            if answer == "aere.leavePageStayButton" {
                XCTAssertNotNil(workspace.items[folder.id])
                XCTAssertEqual(tabs.map { workspace.items[$0.id]?.parentID }, [folder.id, folder.id])
                XCTAssertEqual(tabs.map(\.isClosed), [false, false])
            } else {
                let gone = await waitUntil(timeout: 5) { workspace.items[folder.id] == nil }
                XCTAssertTrue(gone)
            }
        }
    }

    /// Something put in the folder while it asks keeps all of it, and says so. A page that asks once more after its Leave is
    /// asked again before anything goes.
    private func caseFolderChangesWhileDeleteAsks() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        registerUnloadRoutes()
        let browser = try browser, workspace = browser.workspace
        let folder = workspace.newFolder(in: browser.currentSpace, containing: nil, name: "Trips")
        func putIn(_ tab: WebKitTab) {
            workspace.move(tab.id, to: .pinned, parentID: folder.id, index: nil, in: browser.currentSpace)
        }
        let first = try await askingPinnedTab(in: window), second = try await askingPinnedTab(in: window)
        putIn(first)
        try chooseMenuItem("aere.menu.deleteFolder", for: .item(folder.id), in: browser)
        await waitForLeaveQuestion(in: window, "put in")
        putIn(second)
        try realPress("aere.leavePageLeaveButton", in: window)
        let told = await waitUntil(timeout: 5) { browser.rootView.pageNotice.message == "“Trips” changed, so it was kept." }
        XCTAssertTrue(told)
        XCTAssertEqual(workspace.itemsInside(folder: folder.id).count, 2)
        XCTAssertTrue(browser.undoToasts.isEmpty)

        try chooseMenuItem("aere.menu.deleteFolder", for: .item(folder.id), in: browser)
        await waitForLeaveQuestion(in: window, "first")
        let inOrder = workspace.itemsInside(folder: folder.id).compactMap { $0.tab as? WebKitTab }
        let early = try XCTUnwrap(inOrder.first), late = try XCTUnwrap(inOrder.last)
        let earlyAsks = early.beforeUnloadAsks, lateAsks = late.beforeUnloadAsks
        try realPress("aere.leavePageLeaveButton", in: window)
        let lateIsUp = await waitUntil(timeout: 5) { late.beforeUnloadAsks == lateAsks + 1 }
        XCTAssertTrue(lateIsUp)
        early.reload()
        let earlyIsUp = await waitUntil(timeout: 5) { early.beforeUnloadAsks == earlyAsks + 1 }
        XCTAssertTrue(earlyIsUp)
        await waitForLeaveQuestion(in: window, "second")
        try realPress("aere.leavePageLeaveButton", in: window)
        let backToEarly = await waitUntil(timeout: 5) { browser.selectedItemID == early.id }
        XCTAssertTrue(backToEarly, "The first page's question is open: it is answered before anything goes")
        await waitForLeaveQuestion(in: window, "first again")
        XCTAssertNotNil(workspace.items[folder.id])
        try realPress("aere.leavePageStayButton", in: window)
        await waitForLeaveQuestion(false, in: window, "first again")
        XCTAssertEqual(workspace.itemsInside(folder: folder.id).count, 2)
        XCTAssertFalse(early.isClosed || late.isClosed)
    }

    /// Two pages that answer just after WebKit stopped waiting for them, in which nobody typed: both answers come late and
    /// unseen. The folder goes after one round, however late they are.
    private func caseSlowUntouchedPagesGo() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        fixtureServer.registerRoute("/slow-unload") { _ in
            .html("""
            <!doctype html><title>Slow</title><script>
            addEventListener('beforeunload', e => {
                const end = performance.now() + Number(new URLSearchParams(location.search).get('ms'));
                while (performance.now() < end) {}
                e.preventDefault(); e.returnValue = 'x';
            });
            </script>
            """)
        }
        let browser = try browser, workspace = browser.workspace
        for late in [40, 60, 75, 90, 120, 200] {
            let folder = workspace.newFolder(in: browser.currentSpace, containing: nil, name: "Trips")
            var tabs: [WebKitTab] = []
            for _ in 0..<2 {
                let opened = try await openTabAndWait(fixtureURL("/slow-unload?ms=\(late)"))
                let tab = try XCTUnwrap(opened as? WebKitTab)
                workspace.pin(tab.id)
                workspace.move(tab.id, to: .pinned, parentID: folder.id, index: nil, in: browser.currentSpace)
                tabs.append(tab)
            }
            try chooseMenuItem("aere.menu.deleteFolder", for: .item(folder.id), in: browser)
            let gone = await waitUntil(timeout: 8) { workspace.items[folder.id] == nil }
            XCTAssertTrue(gone, "\(late) ms")
            XCTAssertEqual(tabs.map(\.closeRequestsAsked), [1, 1], "\(late) ms")
            XCTAssertEqual(tabs.map(\.leaveQuestionsShown), [0, 0], "\(late) ms")
            XCTAssertNil(driver.findView(identifier: "aere.leavePagePrompt", in: window))
        }
    }

    /// The window that asks is closed, another one shows the same tabs: the question comes down and nothing is deleted.
    private func caseWindowClosesWhileDeleteAsks() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        registerUnloadRoutes()
        let browser = try browser, workspace = browser.workspace
        let tab = try await askingPinnedTab(in: window)
        let other = try XCTUnwrap(AereAppController.shared.openBrowserWindow())
        addTeardownBlock { MainActor.assumeIsolated { other.window?.close() } }
        XCTAssertTrue(other.workspace === workspace)
        try chooseMenuItem("aere.menu.deleteTab", for: .item(tab.id), in: browser)
        let asks = await waitUntil(timeout: 5) { tab.state.pendingPrompt?.kind == .beforeUnload }
        XCTAssertTrue(asks)
        window.performClose(nil)
        let closed = await waitUntil(timeout: 5) { !window.isVisible }
        XCTAssertTrue(closed)
        XCTAssertNil(tab.state.pendingPrompt)
        XCTAssertNotNil(workspace.items[tab.id])
        XCTAssertFalse(tab.isClosed)
        XCTAssertTrue(other.undoToasts.isEmpty)
    }

    private func caseOtherWaysToDeleteAsk() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        registerUnloadRoutes()
        let browser = try browser, workspace = browser.workspace
        // ⌫ on its row: the keys are the question's while it is up, not the sidebar's.
        let marked = try await askingPinnedTab(in: window)
        XCTAssertTrue(driver.sendKeyEquivalent(characters: "s", modifierFlags: [.control, .command], keyCode: 1, in: window))
        let keyboard = browser.rootView.sidebar.keyboard
        XCTAssertEqual(keyboard.target, .item(marked.id))
        let backspace = try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber, context: nil, characters: "\u{7F}", charactersIgnoringModifiers: "\u{7F}",
            isARepeat: false, keyCode: 51))
        window.sendEvent(backspace)
        await waitForLeaveQuestion(in: window, "⌫")
        XCTAssertFalse(keyboard.isFocused)
        XCTAssertNotNil(workspace.items[marked.id])
        driver.pressReturn(in: window)
        let gone = await waitUntil(timeout: 5) { workspace.items[marked.id] == nil }
        XCTAssertTrue(gone, "Return = Leave")

        // ⌘W asks, and Delete joins its question: Leave is the answer to both, though ⌘W closes the page first.
        let joined = try await askingPinnedTab(in: window)
        driver.sendKeyEquivalent(characters: "w", modifierFlags: .command, keyCode: 13, in: window)
        await waitForLeaveQuestion(in: window, "⌘W")
        try chooseMenuItem("aere.menu.deleteTab", for: .item(joined.id), in: browser)
        XCTAssertEqual(joined.beforeUnloadAsks, 1)
        try realPress("aere.leavePageLeaveButton", in: window)
        let bothDone = await waitUntil(timeout: 5) { workspace.items[joined.id] == nil }
        XCTAssertTrue(bothDone)

        // Archive Tab asks too.
        let archived = try await askingPinnedTab(in: window)
        workspace.unpin(archived.id)
        for answer in ["aere.leavePageStayButton", "aere.leavePageLeaveButton"] {
            try chooseMenuItem("aere.menu.archive", for: .item(archived.id), in: browser)
            await waitForLeaveQuestion(in: window, "Archive Tab")
            try realPress(answer, in: window)
            await waitForLeaveQuestion(false, in: window, "Archive Tab")
            let done = await waitUntil(timeout: 5) { (workspace.items[archived.id] == nil) == (answer == "aere.leavePageLeaveButton") }
            XCTAssertTrue(done, answer)
        }
    }

    private func caseReloadAndNavigationAsk() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        registerUnloadRoutes()
        let opened = try await openTabAndWait(fixtureURL("/unload"))
        let tab = try XCTUnwrap(opened as? WebKitTab)
        try await touch(tab, in: window)
        let loadedAt = try await js("window.loadedAt", in: tab) as? Double
        driver.sendKeyEquivalent(characters: "r", modifierFlags: .command, keyCode: 15, in: window)
        let asked = await waitUntil(timeout: 5) { self.driver.findView(identifier: "aere.leavePagePrompt", in: window) != nil }
        XCTAssertTrue(asked, "⌘R asks")
        try realPress("aere.leavePageStayButton", in: window)
        try await Task.sleep(for: .milliseconds(500))
        let stillLoadedAt = try await js("window.loadedAt", in: tab) as? Double
        XCTAssertEqual(stillLoadedAt, loadedAt, "Stay: no reload")

        tab.load(fixtureURL("/page-a?title=Elsewhere"))
        let askedAgain = await waitUntil(timeout: 5) { self.driver.findView(identifier: "aere.leavePagePrompt", in: window) != nil }
        XCTAssertTrue(askedAgain, "Going to another address asks")
        driver.pressReturn(in: window)
        let left = await waitForLoad(of: tab, title: "Elsewhere")
        XCTAssertTrue(left, "Return = Leave: the new page loads")
    }

    private func caseQuitAndWindowCloseAsk() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        registerUnloadRoutes()
        let browser = try browser
        let other = try await openTabAndWait(fixtureURL("/page-b"))
        let opened = try await openTabAndWait(fixtureURL("/unload"))
        let tab = try XCTUnwrap(opened as? WebKitTab)
        try await touch(tab, in: window)
        browser.selectTab(id: other.id)

        // Quitting: the asking tab is brought forward; Stay cancels the quit.
        var replies: [Bool] = []
        let reply = AereAppController.shared.askPagesBeforeQuitting { replies.append($0) }
        XCTAssertEqual(reply, .terminateLater)
        let asked = await waitUntil(timeout: 5) { self.driver.findView(identifier: "aere.leavePagePrompt", in: window) != nil }
        XCTAssertTrue(asked, "Quitting asks, on the tab that asks")
        XCTAssertEqual(browser.selectedItemID, tab.id, "That tab is shown")
        try realPress("aere.leavePageStayButton", in: window)
        let stayed = await waitUntil(timeout: 5) { replies == [false] }
        XCTAssertTrue(stayed, "Stay cancels the quit")
        XCTAssertFalse(tab.isClosed)
        let cardGone = await waitUntil(timeout: 3) { self.driver.findView(identifier: "aere.leavePagePrompt", in: window) == nil }
        XCTAssertTrue(cardGone, "The question goes after Stay (prompt \(tab.state.pendingPrompt != nil), shown \(browser.selectedItemID == tab.id))")

        // Closing the window: Stay keeps it open.
        XCTAssertFalse(browser.windowShouldClose(window), "The window waits for the page")
        let windowAsked = await waitUntil(timeout: 5) { self.driver.findView(identifier: "aere.leavePagePrompt", in: window) != nil }
        XCTAssertTrue(windowAsked, "asks \(tab.beforeUnloadAsks), requests \(tab.closeRequestsAsked), skipped \(tab.beforeUnloadSkippedWithoutInput), "
                      + "asking \(browser.isAskingToLeavePages), pending \(tab.pendingCloseRequest != nil), awaiting \(tab.awaitingTryClose), "
                      + "other \(String(describing: (other as? WebKitTab)?.pendingCloseRequest != nil))")
        try realPress("aere.leavePageStayButton", in: window)
        let notAsking = await waitUntil(timeout: 5) { !browser.isAskingToLeavePages }
        XCTAssertTrue(notAsking, "asks \(tab.beforeUnloadAsks), requests \(tab.closeRequestsAsked), prompt \(tab.state.pendingPrompt != nil), "
                      + "pending \(tab.pendingCloseRequest != nil), awaiting \(tab.awaitingTryClose), other pending "
                      + "\(String(describing: (other as? WebKitTab)?.pendingCloseRequest != nil)), other requests "
                      + "\(String(describing: (other as? WebKitTab)?.closeRequestsAsked)), card \(self.driver.findView(identifier: "aere.leavePagePrompt", in: window) != nil)")
        XCTAssertFalse(tab.isClosed)

        let windowCardGone = await waitUntil(timeout: 3) { self.driver.findView(identifier: "aere.leavePagePrompt", in: window) == nil }
        XCTAssertTrue(windowCardGone, "The question goes after Stay")

        // Aere restarts for an update with nobody there: no question, and the page stays.
        replies.removeAll()
        LeavePageGate.answersForPerson = { .stay }
        defer { LeavePageGate.answersForPerson = nil }
        _ = AereAppController.shared.askPagesBeforeQuitting { replies.append($0) }
        let keptOpen = await waitUntil(timeout: 5) { replies == [false] }
        XCTAssertTrue(keptOpen, "Never Leave without the person")
        XCTAssertNil(driver.findView(identifier: "aere.leavePagePrompt", in: window))
        XCTAssertFalse(tab.isClosed)
        LeavePageGate.answersForPerson = nil
        _ = await waitUntil(timeout: 3) { !tab.awaitingTryClose }

        // Quitting again: Leave lets it go.
        replies.removeAll()
        _ = AereAppController.shared.askPagesBeforeQuitting { replies.append($0) }
        let askedAgain = await waitUntil(timeout: 5) { self.driver.findView(identifier: "aere.leavePagePrompt", in: window) != nil }
        XCTAssertTrue(askedAgain)
        try realPress("aere.leavePageLeaveButton", in: window)
        let left = await waitUntil(timeout: 5) { replies == [true] }
        XCTAssertTrue(left, "Leave lets the quit go on")
    }

    private func caseAgentTabLeaves() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        registerUnloadRoutes()
        let opened = try await openTabAndWait(fixtureURL("/unload"))
        let tab = try XCTUnwrap(opened as? WebKitTab)
        try await touch(tab, in: window)
        tab.state.agentControl = AgentControlState(sessionID: .make(), agentName: "Claude Code", colorHex: "#C0392B")
        try browser.requestCloseTab(id: tab.id)
        let closed = await waitUntil(timeout: 3) { tab.isClosed }
        XCTAssertTrue(closed, "An agent's tab never holds a close (as before)")
        XCTAssertNil(driver.findView(identifier: "aere.leavePagePrompt", in: window))
    }

    // MARK: Certificates

    /// A self-signed certificate: the card's "Show details" names the problem, the issuer and the expiry; "Visit anyway
    /// (not safe)" opens the page for this run, with "Not secure" in the address bar; another certificate on the same
    /// host asks again; a certificate for another site reads "made for a different website"; the date reasons.
    func testCertificateCardDetailsAndVisitAnyway() async throws {
        try await scenario("self-signed: details, visit anyway") { try await caseSelfSignedDetailsAndVisitAnyway() }
        try await scenario("wrong host") { try await caseWrongHostReason() }
        try scenario("date reasons") { try caseDateReasons() }
    }

    private func caseSelfSignedDetailsAndVisitAnyway() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let server = try TLSFixtureServer(identity: PrivacyTestCertificates.makeIdentity())
        server.route("/") { _ in .html("TLS Page", "<p>behind a bad certificate</p>") }
        try server.start()
        defer { server.stop() }
        let url = try XCTUnwrap(URL(string: "https://127.0.0.1:\(server.port)/"))
        let tab = try XCTUnwrap(try browser.openTab(url: url) as? WebKitTab)
        let card = await waitUntil(timeout: 8) { self.driver.findView(identifier: "aere.certificateDetailsButton", in: window) != nil }
        XCTAssertTrue(card, "The certificate card offers Show details")
        XCTAssertEqual(tab.state.navigationFailure?.title, "This connection isn't private")
        let hiddenAtFirst = driver.findView(identifier: "aere.certificateVisitAnywayButton", in: window)?.isHidden ?? true
        XCTAssertTrue(hiddenAtFirst, "Visit anyway is hidden until the details are open")
        try realPress("aere.certificateDetailsButton", in: window)
        let details = try XCTUnwrap(driver.findView(identifier: "aere.certificateDetails", in: window) as? NSTextField)
        XCTAssertFalse(details.isHidden)
        XCTAssertTrue(details.stringValue.contains("signed its own certificate"), details.stringValue)
        XCTAssertTrue(details.stringValue.contains("Issued by: 127.0.0.1"), details.stringValue)
        XCTAssertTrue(details.stringValue.contains("Valid until: "), details.stringValue)
        await saveComposedSnapshot(window: window, "pages-certificate-details")
        try realPress("aere.certificateVisitAnywayButton", in: window)
        let loaded = await waitForLoad(of: tab, title: "TLS Page")
        XCTAssertTrue(loaded, "Visit anyway opens the page")
        XCTAssertTrue(tab.state.usesCertificateException)
        XCTAssertEqual(tab.state.security, .notSecure, "The address bar says it isn't secure")
        let glyph = try XCTUnwrap(driver.findView(identifier: "aere.securityIndicator", in: window))
        let certificateLabel = "Not secure — you chose to visit despite a certificate problem"
        let marked = await waitUntil(timeout: 3) {
            glyph.accessibilityValue() as? String == "not-secure" && glyph.accessibilityLabel() == certificateLabel
        }
        XCTAssertTrue(marked, "The address bar's lock reads not secure, and says why (\(glyph.accessibilityLabel() ?? "-"))")

        // Another certificate on the same host is a different site as far as the exception goes: it asks again.
        let other = try TLSFixtureServer(identity: PrivacyTestCertificates.makeIdentity())
        other.route("/") { _ in .html("Other TLS", "") }
        try other.start()
        defer { other.stop() }
        tab.load(try XCTUnwrap(URL(string: "https://127.0.0.1:\(other.port)/")))
        let askedAgain = await waitUntil(timeout: 8) { tab.state.navigationFailure?.certificate != nil }
        XCTAssertTrue(askedAgain, "A different certificate isn't covered by the first one's exception")
        XCTAssertEqual(server.requestCount(path: "/"), 1)
        await assertTabsMatchWebKit()
        await assertClosedTabsAreFreed()
    }

    private func caseWrongHostReason() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Dark"])
        let server = try TLSFixtureServer(identity: Self.makeIdentity(commonName: "example.com", san: "DNS:example.com"))
        server.route("/") { _ in .html("Wrong Host", "") }
        try server.start()
        defer { server.stop() }
        let tab = try XCTUnwrap(try browser.openTab(url: try XCTUnwrap(URL(string: "https://127.0.0.1:\(server.port)/"))) as? WebKitTab)
        let read = await waitUntil(timeout: 8) { tab.state.navigationFailure?.certificate != nil }
        XCTAssertTrue(read)
        XCTAssertEqual(tab.state.navigationFailure?.certificate?.reason, .wrongHost)
        // The card is drawn a moment after the state says why the page failed.
        let card = await waitUntil(timeout: 8) { self.driver.findView(identifier: "aere.certificateDetailsButton", in: window) != nil }
        XCTAssertTrue(card, "The certificate card offers Show details")
        try realPress("aere.certificateDetailsButton", in: window)
        let details = (driver.findView(identifier: "aere.certificateDetails", in: window) as? NSTextField)?.stringValue ?? ""
        XCTAssertTrue(details.contains("made for a different website"), details)
        await saveComposedSnapshot(window: window, "pages-certificate-details-dark")
    }

    private func caseDateReasons() throws {
        let identity = try PrivacyTestCertificates.makeIdentity()
        let certificate = try XCTUnwrap(SecCertificateCreateWithData(nil, identity.certificateDER as CFData))
        func check(now: Date) throws -> CertificateProblem? {
            var trust: SecTrust?
            SecTrustCreateWithCertificates(certificate, SecPolicyCreateSSL(true, "127.0.0.1" as CFString), &trust)
            return CertificateInspector.inspectNow(try XCTUnwrap(trust), host: "127.0.0.1", now: now)
        }
        XCTAssertEqual(try check(now: Date())?.reason, .selfSigned)
        XCTAssertEqual(try check(now: Date().addingTimeInterval(5 * 86_400))?.reason, .expired)
        XCTAssertEqual(try check(now: Date().addingTimeInterval(-5 * 86_400))?.reason, .notYetValid)
        let expired = try XCTUnwrap(try check(now: Date().addingTimeInterval(5 * 86_400)))
        XCTAssertTrue(expired.detailText.contains("Expired on: "), expired.detailText)
        XCTAssertEqual(CertificateProblem.Reason.revoked.plainText, "The certificate was withdrawn by its issuer.")
    }

    // MARK: Offline and connection lost

    /// A connection that drops part-way says "The connection was lost" (not "You're offline") with Try Again; offline
    /// keeps its own message; the other failures keep theirs.
    func testOfflineAndConnectionLostMessages() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let dropper = DroppingFixture()
        try dropper.start()
        defer { dropper.stop() }
        let tab = try XCTUnwrap(try browser.openTab(url: try XCTUnwrap(URL(string: "http://127.0.0.1:\(dropper.port)/"))) as? WebKitTab)
        let failed = await waitUntil(timeout: 10) { tab.state.navigationFailure != nil }
        XCTAssertTrue(failed)
        XCTAssertEqual(tab.state.navigationFailure?.code, NSURLErrorNetworkConnectionLost)
        XCTAssertEqual(tab.state.navigationFailure?.title, "The connection was lost")
        // The card is drawn after the state is set.
        let hasRetry = await waitUntil(timeout: 3) { self.driver.findView(identifier: "aere.navigationErrorRetryButton", in: window) != nil }
        XCTAssertTrue(hasRetry, "Try Again")
        await saveComposedSnapshot(window: window, "pages-connection-lost")

        func failure(_ code: Int) -> NavigationFailure? {
            NavigationFailure.from(NSError(domain: NSURLErrorDomain, code: code,
                                           userInfo: [NSURLErrorFailingURLErrorKey: URL(string: "https://example.com/")!]),
                                   url: nil)
        }
        XCTAssertEqual(failure(NSURLErrorNotConnectedToInternet)?.title, "You're offline")
        XCTAssertEqual(failure(NSURLErrorNetworkConnectionLost)?.title, "The connection was lost")
        XCTAssertEqual(failure(NSURLErrorCannotConnectToHost)?.title, "Can't reach example.com")
        XCTAssertEqual(failure(NSURLErrorCannotFindHost)?.title, "Can't find example.com")
        XCTAssertEqual(failure(NSURLErrorTimedOut)?.title, "example.com took too long")
        XCTAssertEqual(failure(NSURLErrorServerCertificateUntrusted)?.title, "This connection isn't private")
        XCTAssertNil(failure(NSURLErrorCancelled))

        // Offline on screen: the card and Try Again.
        tab.state.navigationFailure = failure(NSURLErrorNotConnectedToInternet)
        let offline = await waitUntil(timeout: 3) {
            self.driver.findView(identifier: "aere.navigationErrorBanner", in: window)?.accessibilityLabel() == "You're offline"
        }
        XCTAssertTrue(offline)
        XCTAssertNil(driver.findView(identifier: "aere.certificateDetailsButton", in: window), "No details for offline")

        // Try Again reloads: a working page replaces the card.
        tab.load(fixtureURL("/page-a?title=Back"))
        let back = await waitForLoad(of: tab, title: "Back")
        XCTAssertTrue(back)
        XCTAssertNil(tab.state.navigationFailure)
        await assertTabsMatchWebKit()
        await assertClosedTabsAreFreed()
    }

    // MARK: Helpers

    var passwordManager: PasswordManager {
        get throws { try XCTUnwrap(AereAppController.shared.passwords, "Expected the password manager") }
    }

    /// A real click (mouse down / up through the window) in the middle of the view with `identifier`.
    func realPress(_ identifier: String, in window: NSWindow, file: StaticString = #filePath, line: UInt = #line) throws {
        // A card that just appeared may not be laid out yet (its buttons still at zero size).
        window.contentView?.layoutSubtreeIfNeeded()
        let view = try XCTUnwrap(driver.findView(identifier: identifier, in: window), "No \(identifier)", file: file, line: line)
        XCTAssertFalse(view.frame.isEmpty, "\(identifier) is laid out", file: file, line: line)
        XCTAssertFalse(view.isHiddenOrHasHiddenAncestor, "\(identifier) is shown", file: file, line: line)
        let point = view.convert(NSPoint(x: view.bounds.midX, y: view.bounds.midY), to: nil)
        XCTAssertEqual(driver.findViews(identifier: identifier, in: window).count, 1, "One \(identifier)", file: file, line: line)
        if let frameView = window.contentView?.superview, let hit = frameView.hitTest(point) {
            XCTAssertTrue(hit === view || hit.isDescendant(of: view),
                          "\(identifier) is what the click hits (got \(hit), \(hit.identifier?.rawValue ?? "-"))", file: file, line: line)
        }
        driver.click(at: point, in: window)
    }

    /// Clicks the field with `identifier`, selects what it holds and types `text` key by key (empty: clears it).
    func typeInto(_ identifier: String, _ text: String, in window: NSWindow) throws {
        try realPress(identifier, in: window)
        let field = try XCTUnwrap(driver.findView(identifier: identifier, in: window) as? NSTextField)
        if window.firstResponder !== field.currentEditor() { window.makeFirstResponder(field) }
        field.currentEditor()?.selectAll(nil)
        if text.isEmpty {
            field.currentEditor()?.delete(nil)
        } else {
            driver.typeKeys(text, in: window)
        }
    }

    /// The person types in the page (WebKit lets only such a page ask before it goes).
    func touch(_ tab: WebKitTab, in window: NSWindow) async throws {
        let web = try webView(of: tab)
        window.makeFirstResponder(web)
        let clicked = try await clickElement("#f", in: web)
        XCTAssertTrue(clicked)
        let focused = await waitUntilAsync(timeout: 3) {
            ((try? await self.js("document.activeElement && document.activeElement.id", in: tab)) as? String) == "f"
        }
        XCTAssertTrue(focused)
        driver.typeKeys("x", in: window)
        let typed = await waitUntilAsync(timeout: 3) {
            ((try? await self.js("document.getElementById('f').value", in: tab)) as? String) == "x"
        }
        XCTAssertTrue(typed)
    }

    func registerAuthRoutes() {
        let expected = "Basic " + Data("alice:Fake-pass-1".utf8).base64EncodedString()
        fixtureServer.registerRoute("/auth") { request in
            if request.headers["authorization"] == expected {
                return .html("<!doctype html><title>Welcome</title><p id=ok>Signed in</p>")
            }
            return .html("<!doctype html><title>Need login</title><p id=denied>Server says no</p>", statusCode: 401,
                         statusText: "Unauthorized", headers: ["WWW-Authenticate": "Basic realm=\"Fixture\""])
        }
        fixtureServer.registerRoute("/auth-frames") { _ in
            .html("<!doctype html><title>Frames</title><iframe src=\"/auth?f=1\"></iframe><iframe src=\"/auth?f=2\"></iframe>")
        }
    }

    func registerUnloadRoutes() {
        fixtureServer.registerRoute("/unload") { _ in
            .html("""
            <!doctype html><title>Draft</title><input id=f autocomplete=off>
            <script>
            window.loadedAt = performance.timeOrigin + Math.random();
            addEventListener('beforeunload', e => { e.preventDefault(); e.returnValue = 'Your draft will be lost!'; });
            </script>
            """)
        }
    }

    /// A self-signed identity for `commonName` / `san` (e.g. a certificate made for another site).
    static func makeIdentity(commonName: String, san: String) throws -> PrivacyTestCertificates.Identity {
        let dir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("aere-pages-tls-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        func openssl(_ args: [String]) throws {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/openssl")
            process.arguments = args
            process.currentDirectoryURL = dir
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            try process.run()
            process.waitUntilExit()
            guard process.terminationStatus == 0 else { throw NSError(domain: "PageSafety", code: Int(process.terminationStatus)) }
        }
        try openssl(["req", "-x509", "-newkey", "rsa:2048", "-nodes", "-keyout", "key.pem", "-out", "cert.pem", "-days", "1",
                     "-subj", "/CN=\(commonName)", "-addext", "subjectAltName=\(san)"])
        try openssl(["pkcs12", "-export", "-out", "id.p12", "-inkey", "key.pem", "-in", "cert.pem", "-passout", "pass:aere"])
        let p12 = try Data(contentsOf: dir.appendingPathComponent("id.p12"))
        var items: CFArray?
        let options = [kSecImportExportPassphrase as String: "aere", kSecImportToMemoryOnly as String: true] as CFDictionary
        let status = SecPKCS12Import(p12 as CFData, options, &items)
        guard status == errSecSuccess, let first = (items as? [[String: Any]])?.first,
              let anyIdentity = first[kSecImportItemIdentity as String] else { throw NSError(domain: "PageSafety", code: Int(status)) }
        let identity = anyIdentity as! SecIdentity  // swiftlint:disable:this force_cast
        var certificate: SecCertificate?
        SecIdentityCopyCertificate(identity, &certificate)
        return PrivacyTestCertificates.Identity(identity: identity,
                                                certificateDER: certificate.map { SecCertificateCopyData($0) as Data } ?? Data())
    }
}

/// A plain http listener on 127.0.0.1 that reads the request and closes the connection without answering: the browser
/// sees the connection drop part-way (NSURLErrorNetworkConnectionLost).
nonisolated final class DroppingFixture: @unchecked Sendable {
    private let queue = DispatchQueue(label: "aere.pages.dropping-fixture")
    private var listener: NWListener?
    private(set) var port: Int = 0

    func start() throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        let listener = try NWListener(using: parameters)
        let ready = DispatchSemaphore(value: 0)
        listener.stateUpdateHandler = { state in
            if case .ready = state { ready.signal() }
            if case .failed = state { ready.signal() }
        }
        listener.newConnectionHandler = { [queue] connection in
            connection.start(queue: queue)
            connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { _, _, _, _ in
                connection.forceCancel()
            }
        }
        listener.start(queue: queue)
        _ = ready.wait(timeout: .now() + 5)
        guard let port = listener.port?.rawValue, port > 0 else { throw NSError(domain: "DroppingFixture", code: 1) }
        self.port = Int(port)
        self.listener = listener
    }

    func stop() {
        listener?.cancel()
        listener = nil
    }
}
