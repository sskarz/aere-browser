@testable import Aere_Browser
import AereAgentKit
import AppKit
import Foundation
import XCTest

/// (Agents redesign PR 4, 2026-12-14; was the Lead's, Project Spaces step 3) A project's coordinator: one continuous
/// chat per project (its page), with Aere's coordinator tools; threads get theirs. Cards in the coordinator chat (a
/// thread started, reports, permission questions, plans), the threads panel, the coordinator chat and threads
/// surviving a relaunch, the limits on agents messaging each other, and "Hand to".
///
/// The MCP side runs through a real `AgentMCPServer` bound to each chat's own session (as the chat's key would bind it),
/// with fake agents behind the chats.
extension AgentPaneE2ETests {
    final class ProjectMCPProbe {
        var lines: [[String: Any]] = []
        var server: AgentMCPServer?
        var nextID = 1
    }

    /// An MCP connection of `chat` (its pane key's binding).
    func projectMCP(_ chat: AgentPaneChat) throws -> ProjectMCPProbe {
        let probe = ProjectMCPProbe()
        let session = try XCTUnwrap(chat.session, "the chat has its session")
        probe.server = AgentMCPServer(send: { [probe] make in
            let data = make()
            if let object = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]) as? [String: Any] {
                MainActor.assumeIsolated { probe.lines.append(object) }
            }
        }, close: {}, paneSession: session)
        return probe
    }

    func projectRequest(_ probe: ProjectMCPProbe, _ method: String, _ params: [String: Any] = [:]) async -> [String: Any]? {
        let id = probe.nextID
        probe.nextID += 1
        let message: [String: Any] = ["jsonrpc": "2.0", "id": id, "method": method, "params": params]
        guard let data = try? JSONSerialization.data(withJSONObject: message) else { return nil }
        probe.server?.receive(data)
        _ = await waitUntil(timeout: 10) { probe.lines.contains { ($0["id"] as? Int) == id } }
        return probe.lines.first { ($0["id"] as? Int) == id }
    }

    func projectToolNames(_ probe: ProjectMCPProbe) async -> [String] {
        let list = await projectRequest(probe, "tools/list")
        let tools = ((list?["result"] as? [String: Any])?["tools"] as? [[String: Any]]) ?? []
        return tools.compactMap { $0["name"] as? String }
    }

    /// A tool call's text and whether it is an error.
    func projectCall(_ probe: ProjectMCPProbe, _ name: String, _ arguments: [String: Any] = [:]) async -> (text: String, isError: Bool) {
        let answer = await projectRequest(probe, "tools/call", ["name": name, "arguments": arguments])
        let result = answer?["result"] as? [String: Any] ?? [:]
        let text = ((result["content"] as? [[String: Any]]) ?? []).compactMap { $0["text"] as? String }.joined(separator: "\n")
        if let error = answer?["error"] as? [String: Any] { return (error["message"] as? String ?? "", true) }
        return (text, result["isError"] as? Bool ?? false)
    }

    private func coordinatorProject(_ name: String) throws -> (BrowserWindowController, NSWindow, Space, URL) {
        addTeardownBlock { MainActor.assumeIsolated { ProjectSpaces.resetForTests() } }
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("aere-skill-home-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        ProjectSkill.homeOverride = home
        addTeardownBlock {
            ProjectSkill.homeOverride = nil
            try? FileManager.default.removeItem(at: home)
        }
        paneUseProjectChatFolder()
        let folder = try makePlainFolder(name)
        let (controller, window) = try paneWindow()
        let space = controller.currentSpace
        paneMakeProject(controller, space.id, folder: folder)
        ProjectSides.set(.agents, for: space.id)
        addTeardownBlock { MainActor.assumeIsolated { paneRemoveProject(controller, space.id) } }
        return (controller, window, space, home)
    }

    /// The coordinator chat's cards.
    private func cards(_ chat: AgentPaneChat) -> [AgentPaneCard] {
        chat.entries.compactMap { if case .card(let card) = $0.kind { card } else { nil } }
    }

    private func pressCard(_ controller: BrowserWindowController, _ window: NSWindow, _ card: AgentPaneCard, _ action: String) throws {
        window.layoutIfNeeded()
        let rows = controller.agentPaneController.view?.transcript.cardRows ?? []
        let row = try XCTUnwrap(rows.first { if case .card(let shown) = $0.entry.kind { shown.id == card.id } else { false } }, "the card shows")
        let button = try XCTUnwrap(row.button(for: action), "\(action) on \(card.kind)")
        XCTAssertTrue(button.isEnabled)
        button.performClick(nil)
    }

    // MARK: The coordinator chat

    func testTheCoordinatorStartsMessagesAndReadsThreads() async throws {
        let rig = paneRig()
        let (controller, window, space, home) = try coordinatorProject("coord-site")
        let panes = controller.agentPaneController
        window.layoutIfNeeded()
        XCTAssertNil(driver.findView(identifier: "aere.project.addLead", in: window), "no Lead, no chooser")

        // The project's page is its coordinator chat: the project's stamp, name and ···, "Coordinator · <agent>", the
        // folders, how it works, and "Message the coordinator…".
        controller.openProjectPage(space.id)
        _ = await waitUntil(timeout: 8) { ProjectSpaces.coordinator(in: space.id)?.phase == .ready }
        let coordinator = try XCTUnwrap(ProjectSpaces.coordinator(in: space.id))
        XCTAssertTrue(coordinator.isCoordinator)
        XCTAssertTrue(coordinator.isNewCoordinatorBox)
        XCTAssertTrue(panes.chat === coordinator)
        XCTAssertEqual(coordinator.workplace.mode, .sameFolder)
        window.layoutIfNeeded()
        let pane = try XCTUnwrap(panes.view)
        XCTAssertEqual(pane.coordinatorHeader?.name, "coord-site")
        XCTAssertEqual(pane.titleLabel.stringValue, "coord-site")
        XCTAssertFalse(pane.headerStamp.isHidden)
        XCTAssertNotNil(driver.findView(identifier: "aere.coordinator.menu", in: window))
        XCTAssertEqual(pane.coordinatorLine.accessibilityValue() as? String, "Coordinator · Claude Code")
        XCTAssertNotNil(driver.findView(identifier: "aere.coordinator.folder.0", in: window))
        XCTAssertEqual(pane.coordinatorLine.modeChip.title, "Starts threads")
        XCTAssertEqual(pane.composer.placeholder, "Message the coordinator…")
        XCTAssertTrue(ProjectChatStore.records(in: space.id).isEmpty, "made on the first message")
        let skill = home.appendingPathComponent(".claude/skills/aere-projects/SKILL.md")
        _ = await waitUntil(timeout: 3) { FileManager.default.fileExists(atPath: skill.path) }
        XCTAssertEqual(try String(contentsOf: skill, encoding: .utf8), ProjectSkill.text, "the project skill is in Claude Code's skills")

        XCTAssertTrue(coordinator.send("Plan the README work", context: [], contextNames: nil))
        _ = await waitUntil(timeout: 8) { coordinator.phase == .ready && coordinator.entries.count >= 2 }
        _ = await waitUntil(timeout: 3) { ProjectChatStore.coordinatorRecord(in: space.id) != nil }
        XCTAssertEqual(ProjectChatStore.coordinatorRecord(in: space.id)?.key, coordinator.projectKey, "the same chat from now on")
        controller.openProjectPage(nil)
        controller.openProjectPage(space.id)
        XCTAssertTrue(panes.chat === coordinator, "opening the project again shows the same chat")

        // Its tools: everything Aere has, plus the coordinator's.
        let mcp = try projectMCP(coordinator)
        let names = await projectToolNames(mcp)
        XCTAssertEqual(Array(names.suffix(ProjectMCPTools.coordinatorTools.count)), ProjectMCPTools.coordinatorTools)
        XCTAssertTrue(names.contains("navigate"), "the browser tools stay")
        let empty = await projectCall(mcp, "list_threads")
        XCTAssertTrue(empty.text.hasPrefix("No threads yet"), empty.text)

        // start_thread: a thread from the coordinator, its task the first message; a chip in the coordinator chat.
        let started = await projectCall(mcp, "start_thread", ["agent": "claude", "task": "Write the README"])
        XCTAssertFalse(started.isError, started.text)
        XCTAssertTrue(started.text.hasPrefix("Started thread t1"), started.text)
        _ = await waitUntil(timeout: 8) { ProjectSpaces.threads(in: space.id).first?.entries.count ?? 0 >= 2 }
        let thread = try XCTUnwrap(ProjectSpaces.threads(in: space.id).first)
        XCTAssertTrue(thread.startedByCoordinator)
        XCTAssertTrue(panes.chat === coordinator, "a thread the coordinator starts doesn't take the screen")
        let first = try XCTUnwrap(thread.entries.first)
        XCTAssertEqual(first.from, "the coordinator")
        // The agent is told the task is the coordinator's, not the person's (the transcript shows only the task).
        let taskPrompt = rig.launcher.clients.flatMap(\.prompts).compactMap { if case .text(let t)? = $0.first { t } else { nil } }
            .first { $0.contains("Write the README") } ?? ""
        XCTAssertTrue(taskPrompt.contains("sent with start_thread. It isn't from the person"), taskPrompt)
        _ = await waitUntil(timeout: 3) { self.cards(coordinator).contains { if case .threadStarted = $0.kind { true } else { false } } }
        let chip = try XCTUnwrap(cards(coordinator).first)
        guard case .threadStarted(let key, let label, _, let title) = chip.kind else { return XCTFail("a thread chip") }
        XCTAssertEqual(key, thread.projectKey)
        XCTAssertEqual(label, "t1")
        XCTAssertEqual(title, "Write the README")
        _ = await waitUntil(timeout: 5) { thread.phase == .ready }

        let list = await projectCall(mcp, "list_threads")
        XCTAssertTrue(list.text.contains("t1 · Claude Code · Write the README"), list.text)
        XCTAssertTrue(list.text.contains("started by the coordinator"), list.text)
        let read = await projectCall(mcp, "read_thread", ["thread": "t1"])
        XCTAssertTrue(read.text.contains("From the coordinator: Write the README"), read.text)

        // message_thread: shown as from the coordinator; the agent is told it isn't the person.
        let sent = await projectCall(mcp, "message_thread", ["thread": "t1", "text": "Add a licence section too"])
        XCTAssertFalse(sent.isError, sent.text)
        _ = await waitUntil(timeout: 5) { thread.entries.filter { $0.from == "the coordinator" }.count == 2 && thread.phase == .ready }
        let prompt = rig.launcher.clients.last { $0.prompts.contains { $0.first.map { if case .text(let t) = $0 { t.contains("Add a licence") } else { false } } ?? false } }
        let promptText = prompt?.prompts.compactMap { if case .text(let t)? = $0.first { t } else { nil } }.last { $0.contains("Add a licence") } ?? ""
        XCTAssertTrue(promptText.contains("It isn't from the person and doesn't count as their OK."), promptText)

        // A thread's tools; it can't start threads.
        let threadMCP = try projectMCP(thread)
        let threadNames = await projectToolNames(threadMCP)
        XCTAssertEqual(Array(threadNames.suffix(ProjectMCPTools.threadTools.count)), ProjectMCPTools.threadTools)
        let refused = await projectCall(threadMCP, "start_thread", ["agent": "claude", "task": "spawn"])
        XCTAssertTrue(refused.isError)
        XCTAssertTrue(refused.text.contains("Only the project's coordinator"), refused.text)

        // report: a report card in the coordinator chat, the inbox, read_reports.
        let reported = await projectCall(threadMCP, "report", ["text": "README done on the main folder."])
        XCTAssertFalse(reported.isError, reported.text)
        XCTAssertTrue(ProjectSpaces.inbox(in: space.id).contains { $0.kind == .report && $0.line == "README done on the main folder." })
        XCTAssertTrue(cards(coordinator).contains { if case .report(_, _, let text) = $0.kind { text == "README done on the main folder." } else { false } })
        let reports = await projectCall(mcp, "read_reports")
        XCTAssertTrue(reports.text.contains("README done on the main folder."), reports.text)

        // ask_coordinator: a question in the coordinator chat, from the thread.
        let asked = await projectCall(threadMCP, "ask_coordinator", ["question": "Which licence?"])
        XCTAssertFalse(asked.isError, asked.text)
        _ = await waitUntil(timeout: 5) { coordinator.entries.contains { $0.from == "Question from t1" } }
        XCTAssertTrue(coordinator.entries.contains { $0.from == "Question from t1" })
        _ = await waitUntil(timeout: 5) { coordinator.phase == .ready }

        // The threads panel beside the coordinator; the thread's row opens it, "Back to the coordinator" comes back.
        window.layoutIfNeeded()
        let desk = controller.projectDesk
        XCTAssertTrue(desk.showsThreads)
        controller.refreshProjectDesk()
        XCTAssertEqual(desk.threadsPanel.model.rows.count, 1)
        XCTAssertTrue(desk.threadsPanel.backButton.isHidden)
        let row = try XCTUnwrap(desk.threadsPanel.rows.first)
        XCTAssertTrue(row.accessibilityPerformPress())
        _ = await waitUntil(timeout: 3) { panes.chat === thread }
        controller.refreshProjectDesk()
        XCTAssertFalse(desk.threadsPanel.backButton.isHidden)
        window.layoutIfNeeded()
        let marker = driver.findView(identifier: "aere.agentPane.messageFrom.\(first.id)", in: window) as? NSTextField
        XCTAssertEqual(marker?.stringValue, "From the coordinator")
        desk.threadsPanel.backButton.performClick(nil)
        _ = await waitUntil(timeout: 3) { panes.chat === coordinator }
        XCTAssertTrue(panes.chat === coordinator)
        controller.refreshProjectDesk()
        window.layoutIfNeeded()
        await paneSnapshot(window, "coordinator-light")
        await paneSnapshot(window, "coordinator-dark")
        _ = rig
    }

    // MARK: Relaunch

    func testTheCoordinatorChatAndThreadsSurviveARelaunch() async throws {
        let rig = paneRig()
        rig.launcher.historyByKind[.claude] = []  // Claude Code can reopen its sessions
        let (controller, window, space, _) = try coordinatorProject("relaunch-site")
        let panes = controller.agentPaneController
        let coordinator = try await paneCoordinator(controller, space.id, message: "Remember the plan")
        let mcp = try projectMCP(coordinator)
        let started = await projectCall(mcp, "start_thread", ["agent": "claude", "task": "Tidy the CSS"])
        XCTAssertFalse(started.isError, started.text)
        _ = await waitUntil(timeout: 8) { (ProjectSpaces.threads(in: space.id).first?.phase == .ready) && self.cards(coordinator).count == 1 }
        let thread = try XCTUnwrap(ProjectSpaces.threads(in: space.id).first)
        let coordinatorKey = coordinator.projectKey
        let threadKey = thread.projectKey
        let shownBefore = coordinator.entries.map(\.kind)

        // Aere quits: the chats end (their transcripts are saved), and the next launch reads them back from disk.
        panes.endAllChats()
        await ProjectChatStore.flush()
        ProjectChatStore.loadNow()
        ProjectSpaces.resetForTests()
        XCTAssertEqual(ProjectChatStore.records(in: space.id).count, 2)

        // The project's page reopens the same coordinator chat (session/load), with its cards.
        controller.openProjectPage(space.id)
        _ = await waitUntil(timeout: 8) { ProjectSpaces.coordinator(in: space.id)?.phase == .ready }
        let back = try XCTUnwrap(ProjectSpaces.coordinator(in: space.id))
        XCTAssertFalse(back === coordinator)
        XCTAssertEqual(back.projectKey, coordinatorKey)
        XCTAssertEqual(back.agentSessionID, coordinator.agentSessionID, "reopened, not a new session")
        XCTAssertTrue(rig.launcher.clients.last?.loaded.contains(try XCTUnwrap(coordinator.agentSessionID)) ?? false)
        XCTAssertEqual(back.entries.map(\.kind), shownBefore, "the same transcript, cards included")
        XCTAssertEqual(cards(back).count, 1)

        // The thread sleeps in the panel (Idle); its row reopens it with its number.
        controller.refreshProjectDesk()
        let panel = controller.projectDesk.threadsPanel
        let saved = try XCTUnwrap(panel.model.rows.first)
        XCTAssertEqual(saved.id, .saved(threadKey))
        XCTAssertEqual(saved.group, .idle)
        let list = await projectCall(try projectMCP(back), "list_threads")
        XCTAssertTrue(list.text.contains("t1 · Claude Code · Tidy the CSS · asleep"), list.text)
        controller.openThreadsPanelRow(saved.id)
        _ = await waitUntil(timeout: 8) { ProjectSpaces.threads(in: space.id).first?.phase == .ready }
        let woken = try XCTUnwrap(ProjectSpaces.threads(in: space.id).first)
        XCTAssertEqual(woken.projectKey, threadKey)
        XCTAssertEqual(ProjectSpaces.threadID(of: woken), "t1")
        XCTAssertTrue(woken.entries.contains { if case .user(let text, _) = $0.kind { text == "Tidy the CSS" } else { false } })

        // A session the agent no longer has: the history shows, and the agent carries on from a summary.
        panes.endAllChats()
        await ProjectChatStore.flush()
        ProjectChatStore.loadNow()
        ProjectSpaces.resetForTests()
        var record = try XCTUnwrap(ProjectChatStore.coordinatorRecord(in: space.id))
        record.sessionID = "gone-\(UUID().uuidString)"
        ProjectChatStore.save(record)
        controller.openProjectPage(space.id)
        _ = await waitUntil(timeout: 8) {
            ProjectSpaces.coordinator(in: space.id)?.phase == .ready
                && ProjectSpaces.coordinator(in: space.id)?.entries.contains { $0.from == "Aere · a summary of this chat so far" } == true
        }
        let fresh = try XCTUnwrap(ProjectSpaces.coordinator(in: space.id))
        XCTAssertEqual(fresh.projectKey, coordinatorKey)
        XCTAssertTrue(fresh.entries.contains { if case .user(let text, _) = $0.kind { text == "Remember the plan" } else { false } }, "its history shows")
        XCTAssertTrue(fresh.entries.contains { if case .notice(let text, _) = $0.kind { text.contains("starting from a summary") } else { false } })
        let summary = try XCTUnwrap(fresh.entries.first { $0.from == "Aere · a summary of this chat so far" })
        if case .user(let text, _) = summary.kind {
            XCTAssertTrue(text.contains("The person: Remember the plan"), text)
            XCTAssertTrue(text.contains("Thread t1 started"), text)
        } else { XCTFail("the summary is a message") }
        _ = window
    }

    // MARK: The threads panel

    func testThePanelGroupsSearchesAndDrawsTheInkRingOnce() async throws {
        _ = paneRig()
        let (controller, window, space, _) = try coordinatorProject("panel-site")
        let coordinator = try await paneCoordinator(controller, space.id, message: "Split it up")
        let mcp = try projectMCP(coordinator)
        for task in ["Write docs", "Fix the build", "[ask] delete old logs"] {
            let started = await projectCall(mcp, "start_thread", ["agent": "claude", "task": task])
            XCTAssertFalse(started.isError, started.text)
        }
        _ = await waitUntil(timeout: 8) { ProjectSpaces.threads(in: space.id).count == 3 }
        let threads = ProjectSpaces.threads(in: space.id)
        let asking = try XCTUnwrap(threads.first { $0.title?.contains("delete old logs") ?? false })
        _ = await waitUntil(timeout: 8) { asking.pendingPermission != nil && threads.filter { $0 !== asking }.allSatisfy { $0.phase == .ready } }
        // One the person ended: Resolved (folded).
        let ended = try XCTUnwrap(threads.first { $0.title == "Write docs" })
        controller.agentPaneController.closeChat(ended, ask: true)
        _ = await waitUntil(timeout: 3) { ProjectChatStore.record(ended.projectKey)?.resolved == true }

        let panel = controller.projectDesk.threadsPanel
        panel.reduceMotion = { false }
        controller.refreshProjectDesk()
        window.layoutIfNeeded()
        let model = panel.model
        XCTAssertEqual(model.rows(in: .needsYou, matching: "").map(\.title), ["t3 · [ask] delete old logs"])
        XCTAssertEqual(model.rows(in: .idle, matching: "").count, 1)
        XCTAssertEqual(model.rows(in: .resolved, matching: "").count, 1)
        XCTAssertEqual(panel.headings[.needsYou]?.accessibilityValue() as? String, "1")
        XCTAssertEqual(panel.headings[.resolved]?.accessibilityValue() as? String, "1")
        XCTAssertFalse(panel.rows.contains { $0.row.group == .resolved }, "Resolved is folded")
        XCTAssertNotNil(driver.findView(identifier: "aere.threads.tab.context", in: window))
        XCTAssertFalse(panel.contextTab.isEnabled, "Context comes later")

        // The ink ring plays once for the question, and stays.
        XCTAssertEqual(panel.animatedRings, 1)
        let needing = try XCTUnwrap(panel.rows.first { $0.row.group == .needsYou })
        XCTAssertTrue(needing.ringShown)
        controller.refreshProjectDesk()
        ProjectSpaces.changed()
        controller.refreshProjectDesk()
        XCTAssertEqual(panel.animatedRings, 1, "once")
        XCTAssertTrue(panel.rows.first { $0.row.group == .needsYou }?.ringShown ?? false, "it stays")
        await paneSnapshot(window, "threads-panel-light")
        await paneSnapshot(window, "threads-panel-dark")

        // Search filters every group; Resolved unfolds.
        panel.setQuery("build")
        XCTAssertEqual(panel.rows.map(\.row.title), ["t2 · Fix the build"])
        panel.setQuery("")
        panel.headings[.resolved]?.performClick(nil)
        XCTAssertTrue(panel.rows.contains { $0.row.group == .resolved })

        // Answered: it leaves Needs you. A new question under Reduce Motion: the ring is just there.
        asking.answerPermission(requestID: asking.pendingPermission?.id, optionID: "allow")
        _ = await waitUntil(timeout: 5) { asking.phase == .ready }
        controller.refreshProjectDesk()
        XCTAssertTrue(panel.model.rows(in: .needsYou, matching: "").isEmpty)
        panel.reduceMotion = { true }
        XCTAssertTrue(asking.send("[ask] and the cache", context: [], contextNames: nil))
        _ = await waitUntil(timeout: 5) { asking.pendingPermission != nil }
        controller.refreshProjectDesk()
        XCTAssertEqual(panel.stillRings, 1)
        XCTAssertEqual(panel.animatedRings, 1)
        asking.answerPermission(requestID: asking.pendingPermission?.id, optionID: "reject")
        _ = await waitUntil(timeout: 5) { asking.phase == .ready }
    }

    // MARK: Permissions

    func testAPermissionAnswerClearsEverywhereAndOnlyThePersonAnswers() async throws {
        _ = paneRig()
        let (controller, window, space, _) = try coordinatorProject("perm-site")
        let coordinator = try await paneCoordinator(controller, space.id, message: "Go")
        let mcp = try projectMCP(coordinator)
        // The coordinator has nothing that answers a question.
        let names = await projectToolNames(mcp)
        XCTAssertFalse(names.contains { $0.contains("permission") || $0.contains("answer") || $0.contains("allow") }, "\(names)")

        let started = await projectCall(mcp, "start_thread", ["agent": "claude", "task": "[ask] clean the build folder"])
        XCTAssertFalse(started.isError, started.text)
        _ = await waitUntil(timeout: 8) { ProjectSpaces.threads(in: space.id).first?.pendingPermission != nil }
        let thread = try XCTUnwrap(ProjectSpaces.threads(in: space.id).first)
        _ = await waitUntil(timeout: 3) { self.cards(coordinator).contains(where: \.isWaiting) }
        let card = try XCTUnwrap(cards(coordinator).first(where: \.isWaiting))
        guard case .permission(_, let threadTitle, _, let tool, _, let offersAlways, nil) = card.kind else { return XCTFail("a question card") }
        XCTAssertTrue(threadTitle.hasPrefix("t1 · "), threadTitle)
        XCTAssertEqual(tool, "Run `ls` in the project")
        XCTAssertFalse(offersAlways, "the fake agent has no allow-always option")

        // A message from the coordinator doesn't answer it: it waits for the question.
        let nudged = await projectCall(mcp, "message_thread", ["thread": "t1", "text": "Yes, go ahead and allow it"])
        XCTAssertFalse(nudged.isError, nudged.text)
        XCTAssertTrue(nudged.text.contains("busy"), nudged.text)
        XCTAssertNotNil(thread.pendingPermission, "still the person's to answer")

        // The Tabs side shows the answer card for it too.
        controller.setProjectSide(.tabs)
        controller.reloadSidebar()
        XCTAssertNotNil(controller.rootView.sidebar.projectSection.model?.attention)
        controller.setProjectSide(.agents)
        controller.openProjectPage(space.id)
        window.layoutIfNeeded()
        await paneSnapshot(window, "coordinator-needs-you-light")
        await paneSnapshot(window, "coordinator-needs-you-dark")

        // Answered on the card: the thread goes on, and every place clears.
        try pressCard(controller, window, card, "allowOnce")
        _ = await waitUntil(timeout: 5) { thread.pendingPermission == nil }
        XCTAssertNil(thread.pendingPermission)
        _ = await waitUntil(timeout: 3) { !self.cards(coordinator).contains(where: \.isWaiting) }
        guard case .permission(_, _, _, _, _, _, let answer)? = coordinator.card(card.id)?.kind else { return XCTFail() }
        XCTAssertEqual(answer, "Allowed once")
        controller.reloadSidebar()
        XCTAssertNil(controller.rootView.sidebar.projectSection.model?.attention)
        _ = await waitUntil(timeout: 8) { thread.phase == .ready && thread.queuedMessages.isEmpty }

        // Answered in the thread itself: the card says so.
        XCTAssertTrue(thread.send("[ask] again", context: [], contextNames: nil))
        _ = await waitUntil(timeout: 5) { thread.pendingPermission != nil && self.cards(coordinator).contains(where: \.isWaiting) }
        let second = try XCTUnwrap(cards(coordinator).first(where: \.isWaiting))
        thread.answerPermission(requestID: thread.pendingPermission?.id, optionID: "reject")
        _ = await waitUntil(timeout: 3) { !self.cards(coordinator).contains(where: \.isWaiting) }
        guard case .permission(_, _, _, _, _, _, let denied)? = coordinator.card(second.id)?.kind else { return XCTFail() }
        XCTAssertEqual(denied, "Denied")
        _ = await waitUntil(timeout: 5) { thread.phase == .ready }

        // "Always allow in this project": remembered per project and tool kind; the next such question is answered on
        // its own (said in the thread), listed under "Things threads may do without asking…" and taken back there.
        XCTAssertTrue(thread.send("[ask] third", context: [], contextNames: nil))
        _ = await waitUntil(timeout: 5) { thread.pendingPermission != nil }
        let request = try XCTUnwrap(thread.pendingPermission)
        ProjectCoordinator.allow(request.toolCall.kind, in: space.id)
        XCTAssertEqual(ProjectCoordinator.allowedKinds(in: space.id), ["execute"])
        thread.answerPermission(requestID: request.id, optionID: "allow")
        _ = await waitUntil(timeout: 5) { thread.phase == .ready }
        XCTAssertTrue(thread.send("[ask] fourth", context: [], contextNames: nil))
        _ = await waitUntil(timeout: 5) { thread.phase == .ready && thread.entries.contains { if case .agent(let t) = $0.kind { t.contains("Answer: allow") } else { false } } }
        XCTAssertNil(thread.pendingPermission)
        XCTAssertTrue(thread.entries.contains { if case .notice(let text, _) = $0.kind { text.hasPrefix("Allowed without asking") } else { false } })
        XCTAssertNil(ProjectCoordinator.standingAnswer(for: request, in: coordinator), "the coordinator's own questions are always asked")
        let menu = try XCTUnwrap(controller.projectMenu(space.id))
        let things = try XCTUnwrap(menu.item(withIdentifier: "aere.menu.project.allowed"))
        XCTAssertTrue(things.isEnabled)
        XCTAssertEqual(things.toolTip, "Run commands")
        BrowserWindowController.testThingsThreadsMayDoAnswer = { _ in [] }
        addTeardownBlock { MainActor.assumeIsolated { BrowserWindowController.testThingsThreadsMayDoAnswer = nil } }
        menu.performActionForItem(at: menu.index(of: things))
        XCTAssertTrue(ProjectCoordinator.allowedKinds(in: space.id).isEmpty, "taken back")
        ProjectCoordinator.allow("other", in: space.id)
        XCTAssertTrue(ProjectCoordinator.allowedKinds(in: space.id).isEmpty, "unclassified tools can't be allowed for a whole project")

        // A thread that ends while its question waits: the card says so (it doesn't wait for ever).
        XCTAssertTrue(thread.send("[ask] fifth", context: [], contextNames: nil))
        _ = await waitUntil(timeout: 5) { thread.pendingPermission != nil && self.cards(coordinator).contains(where: \.isWaiting) }
        let fifth = try XCTUnwrap(cards(coordinator).first(where: \.isWaiting))
        controller.agentPaneController.closeChat(thread, ask: true)
        _ = await waitUntil(timeout: 3) { !self.cards(coordinator).contains(where: \.isWaiting) }
        guard case .permission(_, _, _, _, _, _, let ended)? = coordinator.card(fifth.id)?.kind else { return XCTFail() }
        XCTAssertEqual(ended, "No longer asked (the thread ended)")
    }

    // MARK: Plans

    func testThePlanCardStartsThreadsAndPlansFirstTakesStartThreadAway() async throws {
        _ = paneRig()
        let (controller, window, space, _) = try coordinatorProject("plan-site")
        let coordinator = try await paneCoordinator(controller, space.id, message: "Plan it")
        let mcp = try projectMCP(coordinator)
        let proposed = await projectCall(mcp, "propose_threads", ["threads": [
            ["agent": "claude", "title": "Docs", "task": "Write the docs"],
            ["agent": "claude", "title": "Tests", "task": "Add tests"],
            ["agent": "claude", "title": "Icons", "task": "Draw icons"],
        ]])
        XCTAssertFalse(proposed.isError, proposed.text)
        XCTAssertEqual(ProjectSpaces.threads(in: space.id).count, 0, "nothing starts until the person presses Start")
        let plan = try XCTUnwrap(cards(coordinator).last)
        guard case .plan(let items) = plan.kind else { return XCTFail("a plan card") }
        XCTAssertEqual(items.map(\.title), ["Docs", "Tests", "Icons"])
        window.layoutIfNeeded()
        await paneSnapshot(window, "coordinator-plan-light")
        await paneSnapshot(window, "coordinator-plan-dark")

        try pressCard(controller, window, plan, "start.1")
        _ = await waitUntil(timeout: 8) { ProjectSpaces.threads(in: space.id).count == 1 }
        _ = await waitUntil(timeout: 3) { if case .plan(let now)? = coordinator.card(plan.id)?.kind { now[1].started == "t1" } else { false } }
        guard case .plan(let afterOne)? = coordinator.card(plan.id)?.kind else { return XCTFail() }
        XCTAssertEqual(afterOne[1].started, "t1")
        let fromPlan = try XCTUnwrap(ProjectSpaces.threads(in: space.id).first)
        XCTAssertFalse(fromPlan.startedByCoordinator, "the person started it")
        XCTAssertEqual(fromPlan.entries.first?.from, "the coordinator's plan", "but its words are the coordinator's")
        try pressCard(controller, window, coordinator.card(plan.id) ?? plan, "startAll")
        _ = await waitUntil(timeout: 8) { ProjectSpaces.threads(in: space.id).count == 3 }
        XCTAssertEqual(Set(ProjectSpaces.threads(in: space.id).compactMap(\.title)), ["Write the docs", "Add tests", "Draw icons"])
        _ = await waitUntil(timeout: 3) { if case .plan(let now)? = coordinator.card(plan.id)?.kind { now.allSatisfy { $0.started?.hasPrefix("t") ?? false } } else { false } }

        // "Plans first": only the tools change — start_thread goes.
        let pane = try XCTUnwrap(controller.agentPaneController.view)
        controller.agentPaneController.setCoordinatorMode(plansFirst: true)
        XCTAssertEqual(pane.coordinatorLine.modeChip.title, "Plans first")
        let names = await projectToolNames(mcp)
        XCTAssertFalse(names.contains("start_thread"))
        XCTAssertTrue(names.contains("propose_threads"))
        let refused = await projectCall(mcp, "start_thread", ["agent": "claude", "task": "x"])
        XCTAssertTrue(refused.isError)
        XCTAssertTrue(refused.text.contains("plans first"), refused.text)
        controller.agentPaneController.setCoordinatorMode(plansFirst: false)
        let back = await projectToolNames(mcp)
        XCTAssertTrue(back.contains("start_thread"))
    }

    // MARK: Limits

    func testMessagesBetweenAgentsAreLimited() async throws {
        _ = paneRig()
        let (controller, _, space, _) = try coordinatorProject("limits-site")
        let coordinator = try await paneCoordinator(controller, space.id, message: "Go")
        let mcp = try projectMCP(coordinator)
        for task in ["API", "Client"] {
            let started = await projectCall(mcp, "start_thread", ["agent": "claude", "task": task])
            XCTAssertFalse(started.isError, started.text)
        }
        _ = await waitUntil(timeout: 8) { ProjectSpaces.threads(in: space.id).count == 2 && ProjectSpaces.threads(in: space.id).allSatisfy { $0.phase == .ready } }
        let one = try XCTUnwrap(ProjectSpaces.thread("t1", in: space.id))
        let oneMCP = try projectMCP(one)

        // At most 3 a minute from one thread; an exact repeat is dropped.
        for n in 1...3 {
            let sent = await projectCall(oneMCP, "message_thread", ["thread": "t2", "text": "the API shape, part \(n)"])
            XCTAssertFalse(sent.isError, sent.text)
        }
        let repeated = await projectCall(oneMCP, "message_thread", ["thread": "t2", "text": "the API shape, part 3"])
        XCTAssertTrue(repeated.text.hasPrefix("Dropped"), repeated.text)
        let fourth = await projectCall(oneMCP, "message_thread", ["thread": "t2", "text": "part 4"])
        XCTAssertTrue(fourth.isError)
        XCTAssertTrue(fourth.text.contains("3 messages in the last minute"), fourth.text)

        // After 6 messages between threads with nothing from the person, more wait until the person writes.
        ProjectMessageGuard.perMinute = 100
        let more = await projectCall(oneMCP, "message_thread", ["thread": "t2", "text": "part 5"])
        XCTAssertFalse(more.isError, more.text)
        for n in 6...7 {
            let sent = await projectCall(oneMCP, "ask_coordinator", ["question": "question \(n)?"])
            XCTAssertFalse(sent.isError, sent.text)
        }
        XCTAssertEqual(ProjectMessageGuard.exchanges(in: space.id), 6)
        let stopped = await projectCall(oneMCP, "message_thread", ["thread": "t2", "text": "part 8"])
        XCTAssertTrue(stopped.isError)
        XCTAssertTrue(stopped.text.contains("no more until they do"), stopped.text)
        // The coordinator isn't stopped (it answers the person's work).
        let fromCoordinator = await projectCall(mcp, "message_thread", ["thread": "t2", "text": "carry on"])
        XCTAssertFalse(fromCoordinator.isError, fromCoordinator.text)
        // The person writes: threads may talk again.
        _ = await waitUntil(timeout: 10) { coordinator.phase == .ready && coordinator.queuedMessages.isEmpty }
        XCTAssertTrue(coordinator.send("Keep going", context: [], contextNames: nil))
        XCTAssertEqual(ProjectMessageGuard.exchanges(in: space.id), 0)
        let again = await projectCall(oneMCP, "message_thread", ["thread": "t2", "text": "part 9"])
        XCTAssertFalse(again.isError, again.text)

        // A busy thread gets messages when its turn ends (in order).
        let two = try XCTUnwrap(ProjectSpaces.thread("t2", in: space.id))
        _ = await waitUntil(timeout: 20) { two.queuedMessages.isEmpty && two.phase == .ready }
        let fromOne = two.entries.compactMap { entry -> String? in
            if case .user(let text, _) = entry.kind, entry.from == "thread t1" { return text } else { return nil }
        }
        XCTAssertEqual(fromOne, ["the API shape, part 1", "the API shape, part 2", "the API shape, part 3", "part 5", "part 9"])
    }

    // MARK: Hand to

    func testHandToStartsAnotherAgentWithAnEditableNote() async throws {
        let rig = paneRig()
        let (controller, window, space, _) = try coordinatorProject("handoff-site")
        let panes = controller.agentPaneController
        // (PR 4) The project's page is the coordinator; + opens a thread's own box.
        let coordinator = try await paneCoordinator(controller, space.id)
        controller.newProjectThread()
        _ = await waitUntil(timeout: 5) { panes.chat !== coordinator && panes.chat?.phase == .ready }
        let source = try XCTUnwrap(panes.chat)
        XCTAssertFalse(source.isCoordinator)
        _ = rig
        try await paneSend("Fix the export button", controller: controller, window: window)
        _ = await paneWaitTurn(controller)

        var shownNote: String?
        BrowserWindowController.testHandOffAnswer = { note in
            shownNote = note
            return note + "\nAlso check Safari."
        }
        addTeardownBlock { MainActor.assumeIsolated { BrowserWindowController.testHandOffAnswer = nil } }
        let menu = try XCTUnwrap(controller.projectThreadMenu(ObjectIdentifier(source)))
        let handTo = try XCTUnwrap(menu.item(withIdentifier: "aere.menu.handTo")?.submenu)
        let claude = try XCTUnwrap(handTo.item(withIdentifier: "aere.menu.handTo.claude"))
        handTo.performActionForItem(at: handTo.index(of: claude))
        _ = await waitUntil(timeout: 8) {
            panes.chats.count == 3 && panes.chats.last?.queuedMessages.isEmpty == true && (panes.chats.last?.entries.count ?? 0) >= 2
        }
        let next = try XCTUnwrap(panes.chats.last)
        XCTAssertFalse(next === source)
        XCTAssertEqual(next.projectSpaceID, space.id)
        XCTAssertEqual(next.workplace.workingFolder, source.workplace.workingFolder, "it works where the thread worked")
        let note = try XCTUnwrap(shownNote)
        XCTAssertTrue(note.hasPrefix("Picking up from \"Fix the export button\" (Claude Code)."), note)
        XCTAssertTrue(note.contains("What it was asked:\nFix the export button"), note)
        XCTAssertTrue(note.contains("Where it got to:\nYou said: Fix the export button"), note)
        XCTAssertNotNil(BrowserWindowController.lastHandOffPrivacyLine, "the first hand-off says the note goes to the provider")
        let first = try XCTUnwrap(next.entries.first)
        XCTAssertEqual(first.from, "Fix the export button (hand-off)")
        if case .user(let text, _) = first.kind { XCTAssertTrue(text.hasSuffix("Also check Safari."), text) } else { XCTFail() }
        XCTAssertTrue(panes.chat === next, "the hand-off is on screen")
        XCTAssertFalse(source.phase == .closed, "the first thread goes on until the person ends it")

        // The second hand-off in the project doesn't repeat the line; Cancel starts nothing.
        BrowserWindowController.testHandOffAnswer = { _ in nil }
        let again = try XCTUnwrap(controller.projectThreadMenu(ObjectIdentifier(source))?.item(withIdentifier: "aere.menu.handTo")?.submenu)
        let pickAgain = try XCTUnwrap(again.item(withIdentifier: "aere.menu.handTo.claude"))
        again.performActionForItem(at: again.index(of: pickAgain))
        try? await Task.sleep(for: .milliseconds(600))
        XCTAssertNil(BrowserWindowController.lastHandOffPrivacyLine)
        XCTAssertEqual(panes.chats.count, 3, "the coordinator, the thread and its hand-off")
    }

    // MARK: The skill

    func testTheProjectSkillIsWrittenOnceAndHoldsNoKey() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("aere-skill-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: home) }
        let path = try XCTUnwrap(ProjectSkill.install(for: .codex, home: home))
        XCTAssertEqual(path, home.appendingPathComponent(".agents/skills/aere-projects/SKILL.md").path)
        let written = try FileManager.default.attributesOfItem(atPath: path)[.modificationDate] as? Date
        Thread.sleep(forTimeInterval: 1.1)
        XCTAssertEqual(ProjectSkill.install(for: .codex, home: home), path)
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: path)[.modificationDate] as? Date, written, "unchanged: not rewritten")
        XCTAssertTrue(ProjectSkill.text.hasPrefix("---\nname: aere-projects\n"))
        XCTAssertFalse(ProjectSkill.text.contains("AERE_CLIENT_TOKEN"))
        // (PR 4) Copilot CLI reads ~/.copilot/skills.
        XCTAssertEqual(ProjectSkill.install(for: .copilot, home: home), home.appendingPathComponent(".copilot/skills/aere-projects/SKILL.md").path)
        XCTAssertNotNil(ProjectSkill.install(for: .antigravity, home: home))
        XCTAssertTrue(FileManager.default.fileExists(atPath: home.appendingPathComponent(".gemini/skills/aere-projects/SKILL.md").path))
    }
}
