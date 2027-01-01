@testable import Aere_Browser
import AereAgentKit
import AppKit
import Foundation
import XCTest

/// (Project page like Claude Projects, 2026-12-16) The connected page (the chat scrolls in its margins too), and threads
/// opening inside the panel: the coordinator's chat stays as it is, replies go to the thread, ⤢ fills the page, ‹ goes back.
extension AgentPaneE2ETests {
    /// A project's page with its coordinator and one thread (started by it, its turn over).
    private func pageWithThread(_ name: String, width: CGFloat = 1_440, agent: AgentPaneAgentKind = .claude) async throws
        -> (controller: BrowserWindowController, window: NSWindow, space: Space, coordinator: AgentPaneChat, thread: AgentPaneChat) {
        let defaults = AereSettings.shared.defaults
        defaults.removeObject(forKey: BrowserWindowController.panelWidthKey)
        defaults.removeObject(forKey: BrowserWindowController.panelShownKey)
        let (controller, window, space, _) = try coordinatorProject(name)
        var frame = window.frame
        frame.size = NSSize(width: width, height: 900)
        window.setFrame(frame, display: true)
        AereProjects.edit(space.id) { $0.coordinator = agent }
        let coordinator = try await paneCoordinator(controller, space.id, message: "Plan it")
        let started = await projectCall(try projectMCP(coordinator), "start_thread", ["pass_on": "none", "agent": agent.rawValue, "task": "Fix the footer"])
        XCTAssertFalse(started.isError, started.text)
        let ready = await waitUntil(timeout: 15) {
            ProjectSpaces.threads(in: space.id).first?.phase == .ready && coordinator.phase == .ready
        }
        XCTAssertTrue(ready, "The thread and its coordinator finished their turns")
        let thread = try XCTUnwrap(ProjectSpaces.threads(in: space.id).first)
        controller.refreshProjectDesk()
        window.layoutIfNeeded()
        return (controller, window, space, coordinator, thread)
    }

    func testTheChatScrollsInItsMarginsAndKeepsAReadingColumn() async throws {
        _ = paneRig()
        let (controller, window, _, coordinator, _) = try await pageWithThread("margins-site", width: 1_700)
        let pane = try XCTUnwrap(controller.agentPaneController.view)
        let desk = controller.projectDesk
        // The scroll view is the whole chat side, its scroller at the panel's edge.
        XCTAssertEqual(pane.transcript.frame.minX, 0)
        XCTAssertEqual(pane.transcript.frame.width, pane.bounds.width, accuracy: 0.5)
        XCTAssertEqual(pane.convert(pane.bounds, to: desk).maxX, desk.threadsPanel.frame.minX, accuracy: 1, "nothing between chat and panel")
        // The text keeps one column, at most 880 pt, centred, with the composer on its edges.
        let row = try XCTUnwrap(pane.transcript.rows.first)
        let column = row.convert(row.bounds, to: pane)
        XCTAssertLessThanOrEqual(column.width, 880)
        XCTAssertGreaterThanOrEqual(column.minX, 48)
        XCTAssertEqual(column.midX, pane.bounds.midX, accuracy: 1)
        XCTAssertEqual(column.width, pane.composerCard.frame.width, accuracy: 1)
        // The wheel over the margin is the transcript's.
        let margin = pane.convert(NSPoint(x: column.maxX + 12, y: pane.transcript.frame.midY), to: nil)
        let hit = try XCTUnwrap(window.contentView?.hitTest(try XCTUnwrap(window.contentView?.superview).convert(margin, from: nil)))
        XCTAssertTrue(hit.isDescendant(of: pane.transcript), "\(type(of: hit))")
        // And it scrolls there.
        for _ in 0..<12 {
            _ = coordinator.send(String(repeating: "A long message to fill the page. ", count: 12), context: [], contextNames: nil)
            _ = await waitUntil(timeout: 5) { coordinator.phase == .ready }
        }
        window.layoutIfNeeded()
        let before = pane.transcript.contentView.bounds.minY
        XCTAssertGreaterThan(before, 200, "the end is in view")
        let wheel = try XCTUnwrap(CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: 150, wheel2: 0, wheel3: 0))
        hit.scrollWheel(with: try XCTUnwrap(NSEvent(cgEvent: wheel)))
        _ = await waitUntil(timeout: 2) { pane.transcript.contentView.bounds.minY < before - 20 }
        XCTAssertLessThan(pane.transcript.contentView.bounds.minY, before - 20)
    }

    func testAThreadOpensInThePanelAndTheCoordinatorStays() async throws {
        let rig = paneRig()
        let (controller, window, _, coordinator, thread) = try await pageWithThread("panel-site")
        let panes = controller.agentPaneController, desk = controller.projectDesk, panel = desk.threadsPanel
        let pane = try XCTUnwrap(panes.view)
        pane.composer.string = "half a thought"
        let entries = coordinator.entries.count, prompts = rig.launcher.clients.flatMap(\.prompts).count
        let offset = pane.transcript.contentView.bounds.minY

        let row = try XCTUnwrap(panel.rows.first)
        XCTAssertTrue(row.accessibilityPerformPress())
        let opened = await waitUntil(timeout: 5) {
            panes.panelThread === thread && panes.threadPane?.view?.transcript.rows.count == thread.entries.count
        }
        XCTAssertTrue(opened, "The thread opens in the panel with its rows")
        window.layoutIfNeeded()
        XCTAssertTrue(panes.panelThread === thread)
        XCTAssertTrue(panes.chat === coordinator)
        XCTAssertFalse(pane.isHidden, "the coordinator is still on screen")
        XCTAssertEqual(pane.composer.string, "half a thought")
        XCTAssertEqual(pane.transcript.contentView.bounds.minY, offset)
        XCTAssertEqual(coordinator.entries.count, entries)
        XCTAssertEqual(rig.launcher.clients.flatMap(\.prompts).count, prompts, "looking starts nothing")
        XCTAssertFalse(thread.isRunning)
        XCTAssertTrue(thread.isOnScreen())
        XCTAssertTrue(coordinator.isOnScreen(), "both are")
        let threadPane = try XCTUnwrap(panes.threadPane), view = try XCTUnwrap(threadPane.view)
        XCTAssertTrue(view.isDescendant(of: panel))
        XCTAssertEqual(view.composer.placeholder, "Reply in thread…")
        XCTAssertNotNil(driver.findView(identifier: "aere.threadPane.composer", in: window), "a composer of its own")
        XCTAssertEqual(view.transcript.rows.count, thread.entries.count)
        await paneSnapshot(window, "thread-in-panel-light")
        await paneSnapshot(window, "thread-in-panel-dark")

        // A reply goes to the thread, never to the coordinator.
        view.composer.string = "Make it blue"
        threadPane.sendFromComposer()
        let answered = await waitUntil(timeout: 15) {
            thread.phase == .ready
                && thread.entries.contains { if case .user("Make it blue", _) = $0.kind { true } else { false } }
                && view.transcript.rows.count == thread.entries.count && view.composer.string.isEmpty
        }
        XCTAssertTrue(answered, "The thread answered in place (phase \(thread.phase), rows \(view.transcript.rows.count) of \(thread.entries.count))")
        XCTAssertTrue(thread.entries.contains { if case .user("Make it blue", _) = $0.kind { true } else { false } })
        XCTAssertFalse(coordinator.entries.contains { if case .user("Make it blue", _) = $0.kind { true } else { false } })
        XCTAssertEqual(view.composer.string, "")
        XCTAssertEqual(view.transcript.rows.count, thread.entries.count, "its answer shows there")
        XCTAssertEqual(pane.composer.string, "half a thought")

        // What was typed and not sent is kept with its thread.
        view.composer.string = "and then"
        XCTAssertTrue(controller.projectPageBack(), "⌘[ goes back to the list")
        XCTAssertNil(panes.panelThread)
        XCTAssertTrue(controller.projectPageThread == nil)
        XCTAssertFalse(controller.projectPageBack(), "nothing more to go back from")
        controller.openProjectThread(ObjectIdentifier(thread))
        XCTAssertEqual(view.composer.string, "and then")
        XCTAssertTrue(panes.chat === coordinator)

        // Threads over an open thread: the list.
        panel.threadsTab.onPress?()
        XCTAssertNil(panes.panelThread)
        XCTAssertFalse(panel.searchBox.isHidden)

        // Ended: the list comes back, the coordinator stays.
        controller.openProjectThread(ObjectIdentifier(thread))
        panes.closeChat(thread, ask: false)
        XCTAssertNil(panes.panelThread)
        XCTAssertFalse(panel.showsThread)
        XCTAssertTrue(panes.chat === coordinator)
    }

    /// A thread that marks itself done while it is open in the panel stays there to be read, its program ended. A reply
    /// opens it again in place. Left for the list it ends: it doesn't keep one of the window's places.
    func testAThreadResolvedInThePanelStaysToBeReadAndEndsWhenLeft() async throws {
        let rig = paneRig()
        rig.launcher.historyByKind[.claude] = []
        let (controller, _, space, coordinator, thread) = try await pageWithThread("panel-done-site")
        let panes = controller.agentPaneController, key = thread.projectKey
        controller.openProjectThread(ObjectIdentifier(thread))
        let threadPane = try XCTUnwrap(panes.threadPane), view = try XCTUnwrap(threadPane.view)
        let programs = rig.launcher.clients.filter(\.isAlive).count

        func finishDone(_ message: String) async throws {
            view.composer.string = message
            threadPane.sendFromComposer()
            let running = await waitUntil(timeout: 8) { thread.phase == .running }
            XCTAssertTrue(running)
            XCTAssertFalse(ProjectCoordinator.isResolved(thread), "a message opens it")
            let done = await projectCall(try projectMCP(thread), "report", ["text": "It is blue.", "done": true])
            XCTAssertFalse(done.isError, done.text)
            rig.launcher.clients.filter(\.isAlive).forEach { $0.endSlowTurn() }
            let resolved = await waitUntil(timeout: 8) { thread.phase == .resting && ProjectCoordinator.isResolved(thread) }
            XCTAssertTrue(resolved)
        }
        try await finishDone("[slow] Make it blue")
        XCTAssertTrue(panes.panelThread === thread, "still there to read")
        XCTAssertTrue(panes.chat === coordinator)
        XCTAssertEqual(view.transcript.rows.count, thread.entries.count)
        let ended = await waitUntil(timeout: 5) { rig.launcher.clients.filter(\.isAlive).count == programs - 1 }
        XCTAssertTrue(ended, "its program ended")
        XCTAssertTrue(ProjectSpaces.activeThreads(in: space.id).isEmpty)

        // A reply there opens it again, in place.
        try await finishDone("[slow] And the header")
        XCTAssertTrue(panes.panelThread === thread)

        XCTAssertTrue(controller.projectPageBack())
        XCTAssertNil(panes.panelThread)
        XCTAssertFalse(panes.chats.contains { $0 === thread }, "it keeps no place in the window")
        XCTAssertEqual(ProjectChatStore.record(key)?.resolved, true)
        controller.refreshProjectDesk()
        XCTAssertEqual(controller.projectDesk.threadsPanel.model.rows.first { $0.id.key == key }?.line, "Resolved · Marked done")
        // Opened again it is read, not started, and stays resolved.
        controller.openThreadsPanelRow(.saved(key))
        XCTAssertEqual(panes.panelThread?.projectKey, key)
        XCTAssertEqual(panes.panelThread?.phase, .resting)
        XCTAssertEqual(ProjectChatStore.record(key)?.resolved, true)
    }

    /// (2026-12-18) The coordinator resolves a finished thread on request (as the person's Resolve), and reopens it. One
    /// still at work is left alone unless the person asked to stop it (`stop`).
    func testTheCoordinatorResolvesAndReopensThreads() async throws {
        let rig = paneRig()
        rig.launcher.historyByKind[.claude] = []
        let (controller, _, space, coordinator, thread) = try await pageWithThread("coordinator-resolves-site")
        let mcp = try projectMCP(coordinator), key = thread.projectKey
        let programs = rig.launcher.clients.filter(\.isAlive).count
        let coordinatorNames = await projectToolNames(mcp)
        let threadNames = await projectToolNames(try projectMCP(thread))
        XCTAssertTrue(coordinatorNames.contains("resolve_thread"))
        XCTAssertFalse(threadNames.contains("resolve_thread"), "threads don't resolve others")

        let missing = await projectCall(mcp, "resolve_thread", ["thread": "t9"])
        XCTAssertTrue(missing.isError, missing.text)
        let resolved = await projectCall(mcp, "resolve_thread", ["thread": "t1"])
        XCTAssertFalse(resolved.isError, resolved.text)
        XCTAssertTrue(resolved.text.hasPrefix("Resolved t1"), resolved.text)
        XCTAssertEqual(ProjectChatStore.record(key)?.resolved, true)
        XCTAssertTrue(ProjectSpaces.activeThreads(in: space.id).isEmpty, "it no longer counts")
        let ended = await waitUntil(timeout: 5) { rig.launcher.clients.filter(\.isAlive).count == programs - 1 }
        XCTAssertTrue(ended, "its program ended")
        controller.refreshProjectDesk()
        XCTAssertEqual(controller.projectDesk.threadsPanel.model.rows.first { $0.id.key == key }?.line, "Resolved · By the coordinator")
        let again = await projectCall(mcp, "resolve_thread", ["thread": "t1"])
        XCTAssertTrue(again.text.contains("already resolved"), again.text)

        let reopened = await projectCall(mcp, "resolve_thread", ["thread": "t1", "reopen": true])
        XCTAssertFalse(reopened.isError, reopened.text)
        XCTAssertNotEqual(ProjectChatStore.record(key)?.resolved, true)
        XCTAssertEqual(rig.launcher.clients.filter(\.isAlive).count, programs - 1, "reopening starts nothing until it's written to")

        // A thread at work: only with stop, and only after a refusal (which asks the coordinator to ask the person).
        let sent = await projectCall(mcp, "message_thread", ["thread": "t1", "text": "[slow] And the header"])
        XCTAssertFalse(sent.isError, sent.text)
        let busy = await waitUntil(timeout: 8) {
            ProjectSpaces.threads(in: space.id).first { $0.projectKey == key }?.phase == .running
        }
        XCTAssertTrue(busy)
        let early = await projectCall(mcp, "resolve_thread", ["thread": "t1", "stop": true])
        XCTAssertTrue(early.isError, "stop right away is refused: \(early.text)")
        XCTAssertNotEqual(ProjectChatStore.record(key)?.resolved, true)
        let refused = await projectCall(mcp, "resolve_thread", ["thread": "t1"])
        XCTAssertTrue(refused.isError, refused.text)
        XCTAssertTrue(refused.text.contains("still working"), refused.text)
        XCTAssertNotEqual(ProjectChatStore.record(key)?.resolved, true)
        let retried = await projectCall(mcp, "resolve_thread", ["thread": "t1", "stop": true])
        XCTAssertTrue(retried.isError, "a retry isn't the person's answer: \(retried.text)")
        XCTAssertNotEqual(ProjectChatStore.record(key)?.resolved, true)
        // The person answers in the coordinator chat: now stop counts.
        _ = coordinator.send("Yes, stop it", context: [], contextNames: nil)
        let wrote = await waitUntil(timeout: 8) { coordinator.personWroteAt != nil }
        XCTAssertTrue(wrote)
        let stillBusy = ProjectSpaces.threads(in: space.id).first { $0.projectKey == key }?.phase == .running
        XCTAssertTrue(stillBusy, "the thread is still at work")
        let stopped = await projectCall(mcp, "resolve_thread", ["thread": "t1", "stop": true])
        XCTAssertFalse(stopped.isError, stopped.text)
        XCTAssertEqual(ProjectChatStore.record(key)?.resolved, true)
        XCTAssertTrue(ProjectSpaces.activeThreads(in: space.id).isEmpty)
    }

    func testAThreadFillsThePageAndGoesBack() async throws {
        _ = paneRig()
        let (controller, window, space, coordinator, thread) = try await pageWithThread("expand-site")
        let panes = controller.agentPaneController, desk = controller.projectDesk, panel = desk.threadsPanel
        controller.openProjectThread(ObjectIdentifier(thread))
        window.layoutIfNeeded()
        let pane = try XCTUnwrap(panes.view), view = try XCTUnwrap(panes.threadPane?.view)
        let width = panel.frame.width
        panel.expandButton.performClick(nil)
        window.layoutIfNeeded()
        XCTAssertTrue(desk.showsOnlyPanel)
        XCTAssertEqual(panel.frame, desk.bounds)
        XCTAssertTrue(pane.isHidden)
        XCTAssertFalse(coordinator.isOnScreen())
        XCTAssertTrue(thread.isOnScreen())
        let column = try XCTUnwrap(view.transcript.rows.first)
        XCTAssertLessThanOrEqual(column.frame.width, 760)
        XCTAssertEqual(column.convert(column.bounds, to: panel).midX, panel.bounds.midX, accuracy: 1)
        XCTAssertEqual(panel.expandButton.accessibilityLabel(), "Put it back beside the chat")
        await paneSnapshot(window, "thread-fills-page-light")

        panel.expandButton.performClick(nil)
        window.layoutIfNeeded()
        XCTAssertFalse(desk.showsOnlyPanel)
        XCTAssertFalse(pane.isHidden)
        XCTAssertEqual(panel.frame.width, width, accuracy: 0.5)
        XCTAssertTrue(panes.panelThread === thread, "the thread stays open")

        // Esc from a thread that fills the page: the list beside the coordinator.
        panel.expandButton.performClick(nil)
        XCTAssertTrue(controller.projectPageEscape())
        XCTAssertNil(panes.panelThread)
        XCTAssertFalse(desk.showsOnlyPanel)
        // The list fills it too; Esc puts it back.
        panel.expandButton.performClick(nil)
        XCTAssertTrue(desk.showsOnlyPanel)
        XCTAssertTrue(controller.projectPageEscape())
        XCTAssertFalse(desk.showsOnlyPanel)
        // Opening the project again shows its coordinator.
        panel.expandButton.performClick(nil)
        controller.openProjectPage(space.id)
        XCTAssertFalse(desk.showsOnlyPanel)
    }

    /// Esc in a thread's composer stops that thread's turn, never the coordinator's.
    func testEscStopsOnlyTheChatTheKeyboardIsIn() async throws {
        _ = paneRig()
        let (controller, window, _, coordinator, thread) = try await pageWithThread("esc-site")
        let panes = controller.agentPaneController
        XCTAssertTrue(coordinator.send("[slow] think", context: [], contextNames: nil))
        _ = await waitUntil(timeout: 3) { coordinator.isRunning }
        controller.openProjectThread(ObjectIdentifier(thread))
        window.layoutIfNeeded()
        panes.threadPane?.focusComposer()
        XCTAssertTrue(panes.threadPane?.hasFocus ?? false)
        XCTAssertFalse(panes.escapePressed(), "the thread isn't running: Esc goes on to close it")
        XCTAssertTrue(coordinator.isRunning)
        XCTAssertTrue(thread.send("[slow] too", context: [], contextNames: nil))
        _ = await waitUntil(timeout: 3) { thread.isRunning }
        XCTAssertTrue(panes.escapePressed())
        _ = await waitUntil(timeout: 5) { !thread.isBusy }
        XCTAssertFalse(thread.isBusy)
        XCTAssertTrue(coordinator.isRunning)
    }

    /// (#2496) Back in the Space, words meant for the thread go on in it, or nowhere: never into the coordinator's chat.
    func testTypingGoesOnInTheThreadNotInTheCoordinator() async throws {
        _ = paneRig()
        let (controller, window, _, _, thread) = try await pageWithThread("typing-site")
        let home = controller.currentSpaceID, panes = controller.agentPaneController
        let other = try controller.workspace.createSpace(name: controller.workspace.uniqueSpaceName("Typing"), theme: .blue,
                                                         profileID: controller.currentSpace.profileID)
        addTeardownBlock {
            MainActor.assumeIsolated {
                controller.switchToSpace(home)
                try? controller.workspace.deleteSpace(other.id)
            }
        }
        for side in [ProjectSide.tabs, .agents] {
            ProjectSides.set(side, for: other.id)
            controller.openProjectThread(ObjectIdentifier(thread))
            window.layoutIfNeeded()
            panes.threadPane?.focusComposer()
            XCTAssertTrue(panes.threadPane?.hasFocus ?? false)
            controller.switchToSpace(other.id)
            _ = await waitUntil(timeout: 3) { side == .tabs || controller.isShowingAgentChat }
            controller.switchToSpace(home)
            let isBack = await waitUntil(timeout: 3) { controller.showsProjectPage && controller.chatsTypedIn[home] == nil }
            XCTAssertTrue(isBack)
            XCTAssertFalse(panes.hasFocus, "\(side): not in the coordinator's chat")
            if panes.panelThread === thread {
                XCTAssertTrue(window.firstResponder === panes.threadPane?.view?.composer, "\(side): it goes on in the thread")
            } else {
                XCTAssertEqual(side, .agents, "the thread is still open after a Space on its Tabs side")
            }
        }
    }

    /// (Review) The Command Bar or Find closing puts the keyboard back in the thread it was in, and Esc over a panel that
    /// fills the page never stops the coordinator behind it.
    func testTheKeyboardGoesBackToTheThreadItWasIn() async throws {
        _ = paneRig()
        let (controller, window, _, coordinator, thread) = try await pageWithThread("focus-site")
        let panes = controller.agentPaneController
        controller.openProjectThread(ObjectIdentifier(thread))
        window.layoutIfNeeded()
        let composer = try XCTUnwrap(panes.threadPane?.view?.composer)
        panes.threadPane?.focusComposer()
        XCTAssertTrue(window.firstResponder === composer)
        window.makeFirstResponder(nil)  // (the Command Bar takes it)
        controller.focusSelectedContent()
        XCTAssertTrue(window.firstResponder === composer, "words meant for the thread don't land in the coordinator's chat")
        panes.focusComposer()
        window.makeFirstResponder(nil)
        controller.focusSelectedContent()
        XCTAssertTrue(window.firstResponder === panes.view?.composer, "the coordinator's when it was there")
        XCTAssertTrue(controller.projectPageEscape())
        controller.focusSelectedContent()
        XCTAssertTrue(window.firstResponder === panes.view?.composer)

        // The coordinator waits for an answer while the list fills the page. (Words in its box: the question leaves it there.)
        panes.view?.composer.string = "half a thought"
        XCTAssertTrue(coordinator.send("[question] which?", context: [], contextNames: nil))
        _ = await waitUntil(timeout: 5) { coordinator.pendingPermission != nil && panes.view?.permissionCard != nil }
        XCTAssertNotNil(panes.view?.permissionCard)
        controller.setProjectPanelExpanded(true)
        XCTAssertFalse(panes.escapePressed(), "Esc is the page's: it puts the panel back")
        XCTAssertNotNil(coordinator.pendingPermission, "its turn goes on")
        // A menu open in the coordinator's pane closes first; the turn goes on.
        controller.setProjectPanelExpanded(false)
        controller.openProjectThread(ObjectIdentifier(thread))
        panes.threadPane?.focusComposer()
        panes.view?.composerCard.agentButton.performClick(nil)
        XCTAssertNotNil(panes.view?.popUpMenu)
        XCTAssertTrue(panes.escapePressed())
        XCTAssertNil(panes.view?.popUpMenu)
        XCTAssertNotNil(coordinator.pendingPermission)
        XCTAssertTrue(controller.projectPageBack())
        controller.setProjectPanelExpanded(true)
        // Hidden while it fills the page (⌥⌘P): it comes back beside the chat.
        controller.toggleProjectPanel()
        XCTAssertFalse(controller.projectDesk.panelVisible)
        controller.toggleProjectPanel()
        XCTAssertTrue(controller.projectDesk.panelVisible)
        XCTAssertFalse(controller.projectDesk.showsOnlyPanel)
        coordinator.cancel()
    }

    /// (Review) A thread nobody wrote in has no row: it ends when it leaves the panel, and picking another agent starts it
    /// again without a hand-over note.
    func testAnEmptyThreadDoesNotLingerWhenItLeavesThePanel() async throws {
        _ = paneRig()
        let (controller, _, space, coordinator, thread) = try await pageWithThread("empty-thread")
        let panes = controller.agentPaneController
        controller.startAgentThread(.claude, task: "")
        _ = await waitUntil(timeout: 8) { panes.panelThread?.isNewChat ?? false }
        let empty = try XCTUnwrap(panes.panelThread)
        XCTAssertTrue(empty.isNewChat)
        XCTAssertTrue(panes.chat === coordinator)
        XCTAssertEqual(panes.chats.count, 3)
        panes.threadPane?.view?.composer.string = "Write the "
        XCTAssertTrue(controller.projectPageEscape())
        XCTAssertEqual(empty.phase, .closed)
        XCTAssertEqual(panes.chats.count, 2, "its agent doesn't run on out of reach")
        controller.openProjectThread(ObjectIdentifier(thread))
        XCTAssertEqual(panes.threadPane?.view?.composer.string, "", "its words never go to another thread")
        panes.threadPane?.view?.composer.string = "and then"

        controller.startAgentThread(.claude, task: "")
        _ = await waitUntil(timeout: 8) { panes.panelThread?.isNewChat ?? false }
        XCTAssertEqual(panes.threadPane?.view?.composer.string, "Write the ", "the project's next empty thread has them")
        controller.openProjectThread(ObjectIdentifier(thread))
        XCTAssertTrue(panes.panelThread === thread)
        XCTAssertEqual(panes.threadPane?.view?.composer.string, "and then", "its own draft")
        XCTAssertEqual(panes.chats.count, 2)
        XCTAssertEqual(ProjectSpaces.threads(in: space.id).count, 1)
    }

    /// (Review) An agent's `open: true` never puts an artifact over a thread the person has open: the card has Open.
    func testAnArtifactNeverOpensOverAnOpenThread() async throws {
        _ = paneRig()
        let (controller, _, _, coordinator, thread) = try await pageWithThread("artifact-over-thread")
        let panes = controller.agentPaneController, wasFront = ArtifactCards.isWindowInFront
        ArtifactCards.isWindowInFront = { _ in true }
        defer { ArtifactCards.isWindowInFront = wasFront }
        controller.openProjectThread(ObjectIdentifier(thread))
        for chat in [coordinator, thread] {
            XCTAssertFalse(ArtifactCards.open(UUID(), from: chat))
            XCTAssertTrue(panes.panelThread === thread)
            XCTAssertTrue(controller.projectDesk.panelVisible)
        }
        XCTAssertTrue(controller.projectPageBack())
        XCTAssertTrue(ArtifactCards.open(UUID(), from: coordinator), "with the list it may")
    }

    /// (Review) Reading saved threads one after another never fills the window's places, and starts nothing.
    func testReadingSavedThreadsKeepsNoPlaces() async throws {
        _ = paneRig()
        let (controller, _, space, _, thread) = try await pageWithThread("read-saved")
        let panes = controller.agentPaneController, key = thread.projectKey
        panes.closeChat(thread, ask: false)
        XCTAssertEqual(panes.chats.count, 1)
        for _ in 0..<2 {
            controller.openThreadsPanelRow(.saved(key))
            let read = try XCTUnwrap(panes.panelThread)
            XCTAssertEqual(read.projectKey, key)
            XCTAssertEqual(read.phase, .resting)
            XCTAssertTrue(controller.projectPageBack())
            XCTAssertEqual(panes.chats.count, 1)
        }
        XCTAssertNotNil(ProjectChatStore.record(key), "it is still saved")
        XCTAssertEqual(ProjectSpaces.threads(in: space.id).count, 0)
        // Written to, it stays.
        controller.openThreadsPanelRow(.saved(key))
        panes.threadPane?.view?.composer.string = "Go on"
        panes.threadPane?.sendFromComposer()
        let woken = try XCTUnwrap(panes.panelThread)
        _ = await waitUntil(timeout: 8) { woken.phase == .ready }
        XCTAssertTrue(controller.projectPageBack())
        XCTAssertTrue(panes.chats.contains { $0 === woken })
    }

    /// (Review) "Open in a Tab" on a saved thread that was only read: that thread shows in the tab, with what was typed.
    func testASavedThreadOpensInATab() async throws {
        _ = paneRig()
        let (controller, _, _, _, thread) = try await pageWithThread("saved-in-tab")
        let panes = controller.agentPaneController, key = thread.projectKey
        panes.closeChat(thread, ask: false)
        controller.openThreadsPanelRow(.saved(key))
        let read = try XCTUnwrap(panes.panelThread)
        panes.threadPane?.view?.composer.string = "and then"
        controller.openThreadInTab(ObjectIdentifier(read))
        XCTAssertTrue(panes.chat === read, "the thread itself, never an empty chat")
        XCTAssertNil(panes.panelThread)
        XCTAssertNotEqual(read.phase, .closed)
        XCTAssertTrue(panes.isInTab)
        XCTAssertEqual(panes.view?.composer.string, "and then")
        XCTAssertFalse(read.entries.isEmpty)
    }

    // MARK: Every agent

    /// The page is the same with each agent Aere runs, as the coordinator and as the thread: quiet lines, a thread in the
    /// panel, a reply, its question answered there, ⤢ and ‹.
    private func checkThePage(with kind: AgentPaneAgentKind, named name: String) async throws {
        let rig = paneRig()
        rig.launcher.choiceList = [AgentPaneAgentChoice(kind: kind, displayName: name, isAvailable: true, unavailableReason: nil, models: [])]
        let (controller, window, _, coordinator, thread) = try await pageWithThread("every-agent-\(kind.rawValue)", agent: kind)
        XCTAssertEqual(coordinator.choice.kind, kind)
        XCTAssertEqual(thread.choice.kind, kind)
        let panes = controller.agentPaneController
        let pane = try XCTUnwrap(panes.view)
        let reported = await projectCall(try projectMCP(thread), "report", ["text": "Done."])
        XCTAssertFalse(reported.isError, reported.text)
        coordinator.flush()
        window.layoutIfNeeded()
        XCTAssertEqual(pane.transcript.noteRows.last?.line?.text, "t1 · Fix the footer reported back")
        XCTAssertTrue(pane.transcript.cardRows.isEmpty, "no boxes")

        XCTAssertTrue(try XCTUnwrap(pane.transcript.noteRows.last?.links.first).accessibilityPerformPress())
        XCTAssertTrue(panes.panelThread === thread)
        XCTAssertTrue(panes.chat === coordinator)
        let threadPane = try XCTUnwrap(panes.threadPane), view = try XCTUnwrap(threadPane.view)
        view.composer.string = "Make it blue"
        threadPane.sendFromComposer()
        _ = await waitUntil(timeout: 5) { thread.phase == .ready && thread.entries.contains { if case .user("Make it blue", _) = $0.kind { true } else { false } } }
        XCTAssertEqual(view.transcript.rows.count, thread.entries.count, "its answer shows there")

        view.composer.string = "[question] which?"
        threadPane.sendFromComposer()
        _ = await waitUntil(timeout: 5) { thread.pendingPermission != nil && view.permissionCard != nil }
        XCTAssertNotNil(view.permissionCard, "its question is the panel's")
        XCTAssertNil(pane.permissionCard, "never the coordinator's")
        controller.setProjectPanelExpanded(true)
        XCTAssertTrue(controller.projectDesk.showsOnlyPanel)
        controller.setProjectPanelExpanded(false)
        XCTAssertNotNil(view.permissionCard)
        thread.cancel()
        _ = await waitUntil(timeout: 5) { thread.pendingPermission == nil }
        XCTAssertTrue(controller.projectPageBack())
        XCTAssertNil(panes.panelThread)
        XCTAssertTrue(panes.chat === coordinator)
    }

    func testThePageWithClaudeCode() async throws { try await checkThePage(with: .claude, named: "Claude Code") }
    func testThePageWithCodex() async throws { try await checkThePage(with: .codex, named: "Codex") }
    func testThePageWithAntigravity() async throws { try await checkThePage(with: .antigravity, named: "Antigravity") }
    func testThePageWithCopilot() async throws { try await checkThePage(with: .copilot, named: "GitHub Copilot") }
    func testThePageWithOpenCode() async throws { try await checkThePage(with: .opencode, named: "OpenCode") }

    // MARK: Passing notes

    /// Reports and "ended" cards are one line each, with the agent's text untouched; the name opens the thread in the
    /// panel; a note flies between the line and the thread's row.
    func testReportsAreOneQuietLineAndTheAgentStillGetsThem() async throws {
        let rig = paneRig()
        let (controller, window, space, coordinator, thread) = try await pageWithThread("notes-line")
        let panes = controller.agentPaneController
        let pane = try XCTUnwrap(panes.view)
        func said() -> [String] { pane.transcript.noteRows.compactMap { $0.line?.text } }
        coordinator.flush()
        XCTAssertEqual(said(), ["Started t1 · Fix the footer", "t1 · Fix the footer finished without a report"])
        XCTAssertTrue(pane.transcript.cardRows.isEmpty, "no boxes")

        // The coordinator writes to it: a line of its own, and the thread gets the words as before.
        let sent = await projectCall(try projectMCP(coordinator), "message_thread", ["thread": "t1", "text": "Make it blue"])
        XCTAssertFalse(sent.isError, sent.text)
        _ = await waitUntil(timeout: 5) { thread.phase == .ready && thread.entries.filter { $0.from == "the coordinator" }.count == 2 }
        coordinator.flush()
        XCTAssertTrue(said().contains("Asked t1: Make it blue"), "\(said())")
        XCTAssertTrue(rig.launcher.clients.flatMap(\.prompts).contains { if case .text("From the coordinator (an agent, not the person):\nMake it blue")? = $0.first { true } else { false } })

        // It reports: one line for the report and for Aere's message about it, which the agent gets whole.
        let reported = await projectCall(try projectMCP(thread), "report", ["text": "The footer is blue on every page."])
        XCTAssertFalse(reported.isError, reported.text)
        coordinator.flush()
        XCTAssertEqual(said().last, "t1 · Fix the footer reported back")
        let before = said()
        XCTAssertTrue(ProjectInbox.deliverNotes(space.id))
        _ = await waitUntil(timeout: 5) { coordinator.phase == .ready && coordinator.entries.contains { $0.from == AgentPaneChat.aereNoteSource } }
        coordinator.flush()
        window.layoutIfNeeded()
        XCTAssertEqual(said(), before, "Aere's message adds nothing to look at")
        let prompt = rig.launcher.clients.flatMap(\.prompts).compactMap { if case .text(let text)? = $0.first { text } else { nil } }
            .last { $0.contains("thread update") } ?? ""
        XCTAssertTrue(prompt.hasPrefix("From Aere (an update about this project's threads, not the person):\n"), prompt)
        XCTAssertTrue(prompt.contains("t1 · Fix the footer (Claude Code) reported. Outcome: The footer is blue on every page."), prompt)
        XCTAssertTrue(coordinator.entries.contains { if case .card(let card) = $0.kind, case .report(_, _, let text) = card.kind { text == "The footer is blue on every page." } else { false } })
        await paneSnapshot(window, "passing-notes-light")
        await paneSnapshot(window, "passing-notes-dark")

        // Its name opens the thread in the panel.
        let link = try XCTUnwrap(pane.transcript.noteRows.last?.links.first)
        XCTAssertTrue(link.accessibilityPerformPress())
        XCTAssertTrue(panes.panelThread === thread)
        XCTAssertTrue(panes.chat === coordinator)
        XCTAssertTrue(panes.threadPane?.view?.transcript.noteRows.first?.line?.text.hasPrefix("Reported back to the coordinator · ") ?? false)
        XCTAssertTrue(controller.projectPageEscape())

        // The flight: from the row to the line, over the page, gone by itself. None while the list is away.
        window.layoutIfNeeded()
        let desk = controller.projectDesk
        XCTAssertNotNil(desk.threadsPanel.glyphCenter(of: thread.projectKey, in: desk))
        XCTAssertNil(desk.threadsPanel.glyphCenter(of: UUID(), in: desk))
        controller.openProjectThread(ObjectIdentifier(thread))
        XCTAssertNil(desk.threadsPanel.glyphCenter(of: thread.projectKey, in: desk), "the thread is in the list's place")
        ProjectNoteFlightView.fly(in: desk, from: CGPoint(x: 900, y: 200), to: CGPoint(x: 200, y: 300))
        let flying = try XCTUnwrap(desk.subviews.last as? ProjectNoteFlightView)
        XCTAssertNil(flying.hitTest(NSPoint(x: 500, y: 300)), "it takes no clicks")
        _ = await waitUntil(timeout: 4) { flying.superview == nil }
        XCTAssertNil(flying.superview)
    }
}
