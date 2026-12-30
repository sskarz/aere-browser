@testable import Aere_Browser
import AppKit
import XCTest

/// (Your Machines, step 3) Agents that go on while Aere is closed. Bug class: a turn that ends with the window although the
/// person asked for it to go on, pages or sound left running unseen, windows that don't come back or come back twice, an Aere
/// that can't be quit any more, and one that stays though nobody asked.
extension AgentPaneE2ETests {
    private func turnOnKeepWorking() {
        KeepWorking.shared.set(true)
        addTeardownBlock {
            MainActor.assumeIsolated {
                KeepWorking.shared.resetForTests()
                AereSettings.shared.defaults.removeObject(forKey: KeepWorking.key)
            }
        }
    }

    /// A chat whose agent works until `endSlowTurn()`.
    private func startWork(_ rig: PaneRig, _ controller: BrowserWindowController, _ window: NSWindow) async throws -> (FakePaneChatClient, AgentPaneChat) {
        let client = try await paneOpenChat(rig, in: controller, window: window)
        try await paneSend("[slow]", controller: controller, window: window)
        let chat = try XCTUnwrap(controller.agentPaneController.chat)
        _ = await waitUntil(timeout: 5) { chat.phase == .running }
        XCTAssertEqual(chat.phase, .running)
        // The chat counts as running a moment before the agent has the message, and an end asked for before that is lost.
        _ = await waitUntil(timeout: 5) { !client.prompts.isEmpty }
        XCTAssertEqual(client.prompts.count, 1)
        return (client, chat)
    }

    private func said(_ chat: AgentPaneChat) -> Int { chat.entries.map { String(describing: $0).count }.reduce(0, +) }

    private func press(_ identifier: String) throws {
        let menu = NSMenu()
        KeepWorkingMark.fill(menu, KeepWorking.shared.work())
        let row = try XCTUnwrap(menu.items.first { $0.identifier?.rawValue == identifier }, "\(menu.items.map(\.title))")
        _ = row.target?.perform(row.action, with: row)
    }

    /// ⌘Q through the menu bar, as the person's key press reaches it. The test host never quits: `quitAnswersForTests` hears it.
    private func pressQuitKey(in window: NSWindow) throws {
        XCTAssertNotNil(AereAppDelegate.quitAnswersForTests, "Never quit the test host")
        guard AereAppDelegate.quitAnswersForTests != nil else { return }
        let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
                                                   timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                                   context: nil, characters: "q", charactersIgnoringModifiers: "q", isARepeat: false, keyCode: 12))
        XCTAssertTrue(try XCTUnwrap(NSApp.mainMenu).performKeyEquivalent(with: event), "The menu bar takes ⌘Q")
    }

    private final class Answers { var all: [Bool] = [] }

    private func hearQuits() -> Answers {
        let answers = Answers()
        AereAppDelegate.quitAnswersForTests = { answers.all.append($0) }
        addTeardownBlock { @MainActor in AereAppDelegate.quitAnswersForTests = nil }
        return answers
    }

    // MARK: Closing

    func testClosingTheLastWindowKeepsItsAgentAtWork() async throws {
        let rig = paneRig()
        turnOnKeepWorking()
        let (controller, window) = try paneWindow()
        let page = try await openTabAndWait(fixtureURL("/pane/page"))
        let (client, chat) = try await startWork(rig, controller, window)

        window.performClose(nil)
        _ = await waitUntil(timeout: 5) { controller.putAway != nil }
        XCTAssertEqual(controller.putAway, .withAere)
        XCTAssertFalse(window.isVisible)
        XCTAssertNil(app.currentBrowser, "nothing counts as open")
        XCTAssertEqual(KeepWorking.shared.shown, .init(working: 1))
        XCTAssertFalse(page.isLoaded, "no page goes on unseen")

        // The agent goes on.
        XCTAssertEqual(chat.phase, .running)
        let before = said(chat)
        _ = await waitUntil(timeout: 5) { self.said(chat) > before }
        XCTAssertGreaterThan(said(chat), before)

        // The same window comes back, with its chat and its page.
        try press("aere.menuBar.open")
        XCTAssertNil(controller.putAway)
        XCTAssertTrue(window.isVisible)
        XCTAssertEqual(app.browserControllers.count, 1)
        XCTAssertTrue(controller.agentPaneController.chat === chat)
        XCTAssertNil(KeepWorking.shared.shown)
        _ = await waitUntil(timeout: 8) { page.isLoaded && page.contentView?.window === window }
        XCTAssertTrue(page.isLoaded)
        XCTAssertTrue(page.contentView?.window === window, "the card shows its page again")
        await paneSnapshot(window, "keep-working-back")

        client.endSlowTurn()
        _ = await waitUntil(timeout: 5) { chat.phase == .ready }
        XCTAssertEqual(chat.phase, .ready)
        // Nothing at work: closing closes.
        window.performClose(nil)
        _ = await waitUntil(timeout: 5) { self.app.browserControllers.isEmpty }
        XCTAssertEqual(app.browserControllers.count, 0)
        XCTAssertNil(KeepWorking.shared.shown)
    }

    func testWithoutTheSettingClosingAndQuittingAreAsBefore() async throws {
        let rig = paneRig()
        let answers = hearQuits()
        let (controller, window) = try paneWindow()
        let (_, chat) = try await startWork(rig, controller, window)
        XCTAssertFalse(KeepWorking.shared.isOn, "off until the person turns it on")
        try pressQuitKey(in: window)
        _ = await waitUntil(timeout: 5) { !answers.all.isEmpty }
        XCTAssertEqual(answers.all, [true])
        XCTAssertNil(controller.putAway)
        window.performClose(nil)
        _ = await waitUntil(timeout: 5) { self.app.browserControllers.isEmpty }
        XCTAssertEqual(app.browserControllers.count, 0)
        XCTAssertNotEqual(chat.phase, .running)
        XCTAssertNil(KeepWorking.shared.shown)
    }

    /// One of two windows: it goes for good once its agent is done, without the person's other window noticing.
    func testAClosedWindowGoesForGoodOnceItsAgentIsDone() async throws {
        let rig = paneRig()
        turnOnKeepWorking()
        let (controller, window) = try paneWindow()
        let other = try XCTUnwrap(app.openBrowserWindow())
        let (client, chat) = try await startWork(rig, controller, window)
        window.performClose(nil)
        _ = await waitUntil(timeout: 5) { controller.putAway != nil }
        XCTAssertEqual(controller.putAway, .closed)
        XCTAssertTrue(app.currentBrowser === other)
        XCTAssertNil(KeepWorking.shared.comeBack(), "a window is open: nothing comes back by itself")

        KeepWorking.idleTime = 0.6
        client.endSlowTurn()
        _ = await waitUntil(timeout: 5) { chat.phase == .ready }
        XCTAssertEqual(chat.phase, .ready)
        XCTAssertTrue(app.browserControllers.contains { $0 === controller }, "not in the same moment: more may come")
        _ = await waitUntil(timeout: 5) { self.app.browserControllers.count == 1 }
        XCTAssertTrue(app.browserControllers.first === other)
        XCTAssertNil(other.putAway)
        XCTAssertNil(KeepWorking.shared.shown)
    }

    /// Its agent is done and it hasn't gone yet: the last open window closes as ever, with its pages, and the closed one doesn't
    /// come back in its place.
    func testTheLastWindowClosesBesideOneThatIsAboutToGo() async throws {
        let rig = paneRig()
        turnOnKeepWorking()
        let (controller, window) = try paneWindow()
        let page = try await openTabAndWait(fixtureURL("/pane/page"))
        let (client, chat) = try await startWork(rig, controller, window)
        let other = try XCTUnwrap(app.openBrowserWindow())
        window.performClose(nil)
        _ = await waitUntil(timeout: 5) { controller.putAway != nil }
        client.endSlowTurn()
        _ = await waitUntil(timeout: 5) { chat.phase == .ready }
        XCTAssertEqual(chat.phase, .ready)
        other.selectTab(id: page.id)
        _ = await waitUntil(timeout: 5) { page.isLoaded }
        XCTAssertTrue(page.isLoaded)
        other.window?.performClose(nil)
        _ = await waitUntil(timeout: 5) { self.app.openBrowserControllers.isEmpty }
        XCTAssertNil(other.putAway)
        XCTAssertFalse(page.isLoaded, "nothing plays on without a window")
        XCTAssertNil(KeepWorking.shared.comeBack(), "the person closed it")
        XCTAssertEqual(controller.putAway, .closed)
    }

    /// A private window is open: a new window is asked for, and the one that was put away comes instead of a second one.
    func testAPrivateWindowDoesNotStandInForTheOneThatWasPutAway() async throws {
        let rig = paneRig()
        turnOnKeepWorking()
        let (controller, window) = try paneWindow()
        _ = app.openIncognitoWindow()
        _ = try await startWork(rig, controller, window)
        window.performClose(nil)
        _ = await waitUntil(timeout: 5) { controller.putAway != nil }
        XCTAssertEqual(controller.putAway, .withAere)
        XCTAssertTrue(app.openBrowserWindow() === controller)
        XCTAssertEqual(app.browserControllers.count, 2)
    }

    // MARK: Quitting

    func testQuittingStaysForTheAgentsAndThenQuits() async throws {
        let rig = paneRig()
        turnOnKeepWorking()
        let answers = hearQuits()
        let (controller, window) = try paneWindow()
        let other = try XCTUnwrap(app.openBrowserWindow())
        let secret = app.openIncognitoWindow()
        let (client, chat) = try await startWork(rig, controller, window)

        try pressQuitKey(in: window)
        _ = await waitUntil(timeout: 5) { KeepWorking.shared.isAway }
        XCTAssertTrue(KeepWorking.shared.isAway)
        XCTAssertEqual(answers.all, [false], "Aere stays")
        XCTAssertEqual([controller, other].map(\.putAway), [.withAere, .withAere])
        XCTAssertFalse([window, other.window, secret.window].contains { $0?.isVisible == true })
        XCTAssertFalse(app.browserControllers.contains { $0.isIncognito }, "a private session ends as with any quit")
        XCTAssertEqual(chat.phase, .running)
        XCTAssertEqual(KeepWorking.shared.shown, .init(working: 1))

        // Nothing left to stay for: it says so once and quits for real.
        let system = try XCTUnwrap(AgentAttentionSignals.system as? RecordingAgentAttentionSystem)
        KeepWorking.idleTime = 0.6
        client.endSlowTurn()
        _ = await waitUntil(timeout: 5) { answers.all.count == 2 }
        XCTAssertEqual(answers.all, [false, true])
        XCTAssertEqual(system.notes.filter { $0.identifier == "aere.keepWorking.done" }.count, 1)
        XCTAssertTrue(system.currentNotes.contains("aere.keepWorking.done"))
        // Aere is open again: what the notification says is over.
        XCTAssertNotNil(KeepWorking.shared.comeBack())
        XCTAssertFalse(system.currentNotes.contains("aere.keepWorking.done"))
    }

    func testEveryWindowComesBackAfterAQuit() async throws {
        let rig = paneRig()
        turnOnKeepWorking()
        let answers = hearQuits()
        let (controller, window) = try paneWindow()
        _ = try await openTabAndWait(fixtureURL("/pane/page"))
        let other = try XCTUnwrap(app.openBrowserWindow())
        _ = try await startWork(rig, controller, window)
        try pressQuitKey(in: window)
        _ = await waitUntil(timeout: 5) { KeepWorking.shared.isAway }
        // A link or ⌘N asks for a window: the ones there were, and no third.
        XCTAssertNotNil(app.openBrowserWindow())
        XCTAssertFalse(KeepWorking.shared.isAway)
        XCTAssertEqual(app.openBrowserControllers.count, 2)
        XCTAssertTrue(window.isVisible)
        XCTAssertTrue(other.window?.isVisible ?? false)

        // One window is asked for (a website's notification): the other comes with it, and is in the saved session.
        try pressQuitKey(in: window)
        _ = await waitUntil(timeout: 5) { KeepWorking.shared.isAway }
        let tab = try XCTUnwrap(other.workspace.items.values.first { $0.kind == .tab }, "a tab to show")
        XCTAssertTrue(app.revealTab(tab.id))
        XCTAssertFalse(KeepWorking.shared.isAway)
        XCTAssertEqual([controller, other].map(\.putAway), [nil, nil])

        // Its own way out, whatever is at work.
        try pressQuitKey(in: window)
        _ = await waitUntil(timeout: 5) { KeepWorking.shared.isAway }
        try press("aere.menuBar.quit")
        _ = await waitUntil(timeout: 5) { answers.all.count == 4 }
        XCTAssertEqual(answers.all, [false, false, false, true])
    }

    // MARK: Questions

    func testAQuestionAskedWhileClosedIsFoundFromTheMark() async throws {
        let rig = paneRig()
        turnOnKeepWorking()
        let (controller, window) = try paneWindow()
        _ = try await paneOpenChat(rig, in: controller, window: window)
        try await paneSend("[ask]", controller: controller, window: window)
        let chat = try XCTUnwrap(controller.agentPaneController.chat)
        _ = await waitUntil(timeout: 5) { chat.pendingPermission != nil }
        window.performClose(nil)
        _ = await waitUntil(timeout: 5) { controller.putAway != nil }
        XCTAssertEqual(KeepWorking.shared.shown, .init(needsYou: 1), "a question isn't dropped with the window")
        XCTAssertNotNil(chat.pendingPermission)

        try press("aere.menuBar.needsYou")
        XCTAssertNil(controller.putAway)
        XCTAssertTrue(window.isVisible)
        XCTAssertTrue(controller.agentPaneController.chat === chat)
        XCTAssertNotNil(chat.pendingPermission, "looking isn't answering")
        let system = try XCTUnwrap(AgentAttentionSignals.system as? RecordingAgentAttentionSystem)
        XCTAssertFalse(system.notes.contains { $0.identifier.hasPrefix("aere.keepWorking.question") }, "the person had seen it")
    }

    /// A page's own question stays with its tab, but not in a window that is put away: the open one shows it.
    func testAPagesQuestionLeavesAWindowThatIsPutAway() async throws {
        let rig = paneRig()
        turnOnKeepWorking()
        let (controller, window) = try paneWindow()
        let page = try await openTabAndWait(fixtureURL("/pane/page"))
        _ = try await startWork(rig, controller, window)
        let other = try XCTUnwrap(app.openBrowserWindow())
        controller.selectTab(id: page.id)
        let presenter = try XCTUnwrap(AgentSafety.shared?.presenter)
        addTeardownBlock { @MainActor in presenter.cancelAll() }
        presenter.enqueue(.open(origin: "http://page.example"), tab: page as? WebKitTab, session: AgentSessionID(rawValue: "page-asks"), agent: "Claude Code",
                          holdsCall: false, from: .page) { _ in }
        XCTAssertTrue(presenter.shownCard?.window === window)
        window.performClose(nil)
        _ = await waitUntil(timeout: 5) { controller.putAway != nil }
        XCTAssertEqual(controller.putAway, .closed)
        XCTAssertTrue(presenter.shownCard?.window === other.window, "the person sees it")
    }

    /// The mark's dot alone is easy to miss.
    func testAQuestionAskedWhileClosedNotifiesOnce() async throws {
        let rig = paneRig()
        turnOnKeepWorking()
        let (controller, window) = try paneWindow()
        let (client, chat) = try await startWork(rig, controller, window)
        window.performClose(nil)
        _ = await waitUntil(timeout: 5) { controller.putAway != nil }
        XCTAssertNotNil(controller.putAway)
        client.endSlowTurn()
        _ = await waitUntil(timeout: 5) { chat.phase == .ready }
        XCTAssertTrue(chat.send("[ask]", context: [], contextNames: nil))
        let system = try XCTUnwrap(AgentAttentionSignals.system as? RecordingAgentAttentionSystem)
        let notes = { system.notes.filter { $0.identifier.hasPrefix("aere.keepWorking.question") } }
        _ = await waitUntil(timeout: 5) { !notes().isEmpty }
        XCTAssertNotNil(chat.pendingPermission)
        KeepWorking.shared.look()
        XCTAssertEqual(notes().count, 1, "\(notes())")
        XCTAssertEqual(notes().first?.title, "Claude Code needs your approval")

        // A click on it goes to the chat that asks.
        XCTAssertFalse(KeepWorkingActions.shared.follow(note: "aere.keepWorking.done"))
        XCTAssertTrue(KeepWorkingActions.shared.follow(note: notes().first?.identifier))
        XCTAssertNil(controller.putAway)
        XCTAssertTrue(controller.agentPaneController.chat === chat)
        XCTAssertFalse(system.currentNotes.contains { $0.hasPrefix("aere.keepWorking.question") }, "the person is there now")
        XCTAssertNotNil(chat.pendingPermission)
    }

    func testTheMarkSaysWhatGoesOn() {
        XCTAssertEqual(KeepWorkingMark.line(.init(working: 1)), "1 agent is working")
        XCTAssertEqual(KeepWorkingMark.line(.init(working: 2, needsYou: 1)), "2 agents are working, 1 needs you")
        XCTAssertEqual(KeepWorkingMark.line(.init(needsYou: 2)), "2 agents need you")
        XCTAssertEqual(KeepWorkingMark.line(.init(isShared: true)), "Ready for your other devices")
        XCTAssertTrue(KeepWorkingMark.image(needsYou: true).isTemplate, "macOS colours it for the menu bar")
    }
}
