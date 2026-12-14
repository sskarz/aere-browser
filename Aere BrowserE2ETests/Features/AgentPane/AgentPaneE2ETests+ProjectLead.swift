@testable import Aere_Browser
import AereAgentKit
import AppKit
import Foundation
import XCTest

/// (Project Spaces, step 3, 2026-12-13) A project's Lead: an ordinary agent chat that also gets Aere's project MCP
/// tools (list / start / message / read threads, report) and the "Aere projects" skill; threads get only `report`. The
/// Lead can't start more than the project's limit, can't reach another chat's or project's threads, and can't answer a
/// thread's questions. "Hand to" starts another agent on a thread's work with an editable note.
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

    private func leadProject(_ name: String) throws -> (BrowserWindowController, NSWindow, Space, URL) {
        addTeardownBlock { MainActor.assumeIsolated { ProjectSpaces.resetForTests() } }
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("aere-skill-home-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        ProjectSkill.homeOverride = home
        addTeardownBlock {
            ProjectSkill.homeOverride = nil
            try? FileManager.default.removeItem(at: home)
        }
        let folder = try makePlainFolder(name)
        let (controller, window) = try paneWindow()
        let space = controller.currentSpace
        paneMakeProject(controller, space.id, folder: folder)
        ProjectSides.set(.agents, for: space.id)  // (a Space with tabs keeps its Tabs side when it becomes a project)
        addTeardownBlock { MainActor.assumeIsolated { paneRemoveProject(controller, space.id) } }
        return (controller, window, space, home)
    }

    // MARK: The Lead

    func testTheLeadStartsMessagesAndReadsThreads() async throws {
        let rig = paneRig()
        let (controller, window, space, home) = try leadProject("lead-site")
        let panes = controller.agentPaneController
        window.layoutIfNeeded()
        XCTAssertNotNil(driver.findView(identifier: "aere.project.addLead", in: window), "a project offers a Lead")

        // "Add a Lead…" lists the agents set up here; picking one starts it in the project folder.
        controller.showLeadMenu(from: controller.rootView.sidebar.projectSection.addLeadButton)
        _ = await waitUntil(timeout: 5) { BrowserWindowController.lastProjectMenu?.item(withIdentifier: "aere.menu.lead.claude") != nil }
        let leadMenu = try XCTUnwrap(BrowserWindowController.lastProjectMenu)
        let pick = try XCTUnwrap(leadMenu.item(withIdentifier: "aere.menu.lead.claude"))
        leadMenu.performActionForItem(at: leadMenu.index(of: pick))
        _ = await waitUntil(timeout: 8) { ProjectSpaces.lead(in: space.id)?.phase == .ready }
        let lead = try XCTUnwrap(ProjectSpaces.lead(in: space.id))
        XCTAssertTrue(lead.isLead)
        XCTAssertEqual(lead.workplace.mode, .sameFolder)
        XCTAssertTrue(panes.chat === lead, "the Lead is on screen")
        let skill = home.appendingPathComponent(".claude/skills/aere-projects/SKILL.md")
        XCTAssertEqual(try String(contentsOf: skill, encoding: .utf8), ProjectSkill.text, "the Aere projects skill is in Claude Code's skills")
        _ = await waitUntil(timeout: 2) { controller.rootView.sidebar.projectSection.leadRow != nil }
        window.layoutIfNeeded()
        XCTAssertNotNil(driver.findView(identifier: "aere.project.lead", in: window))
        XCTAssertTrue(driver.findView(identifier: "aere.project.addLead", in: window)?.isHiddenOrHasHiddenAncestor ?? true,
                      "one Lead per project")

        // Its tools: everything Aere has, plus the project's.
        let leadMCP = try projectMCP(lead)
        let names = await projectToolNames(leadMCP)
        XCTAssertEqual(Array(names.suffix(ProjectMCPTools.leadTools.count)), ProjectMCPTools.leadTools)
        XCTAssertTrue(names.contains("navigate"), "the browser tools stay")
        let empty = await projectCall(leadMCP, "list_threads")
        XCTAssertTrue(empty.text.hasPrefix("No threads yet"), empty.text)

        // start_thread: a thread from the Lead, its task the first message, the Lead stays on screen.
        let started = await projectCall(leadMCP, "start_thread", ["agent": "claude", "task": "Write the README"])
        XCTAssertFalse(started.isError, started.text)
        XCTAssertTrue(started.text.hasPrefix("Started thread t1"), started.text)
        _ = await waitUntil(timeout: 8) { ProjectSpaces.threads(in: space.id).first?.entries.count ?? 0 >= 2 }
        let thread = try XCTUnwrap(ProjectSpaces.threads(in: space.id).first)
        XCTAssertTrue(thread.startedByLead)
        XCTAssertEqual(ProjectSpaces.threadID(of: thread), "t1")
        XCTAssertTrue(panes.chat === lead, "a thread the Lead starts doesn't take the screen")
        let first = try XCTUnwrap(thread.entries.first)
        XCTAssertEqual(first.from, "the Lead")
        if case .user(let text, _) = first.kind { XCTAssertEqual(text, "Write the README") } else { XCTFail("the task is the first message") }
        _ = await waitUntil(timeout: 5) { thread.phase == .ready }

        let list = await projectCall(leadMCP, "list_threads")
        XCTAssertTrue(list.text.contains("t1 · Claude Code · Write the README"), list.text)
        XCTAssertTrue(list.text.contains("started by you"), list.text)
        let read = await projectCall(leadMCP, "read_thread", ["thread": "t1"])
        XCTAssertTrue(read.text.contains("From the Lead: Write the README"), read.text)
        XCTAssertTrue(read.text.contains("Claude Code: You said: (Message from another agent, not typed by me. Sender: the Lead.)"),
                      read.text)
        // (Nightly review SEC-A3) The Lead's words reach the thread's agent fenced as another agent's, not the person's.
        let threadClient = try XCTUnwrap(rig.launcher.clients.last { $0.allSentText.contains("Write the README") })
        guard case .text(let sentTask)? = threadClient.prompts.first?.first else { return XCTFail("no prompt") }
        XCTAssertTrue(sentTask.hasPrefix("(Message from another agent, not typed by me. Sender: the Lead.)\n<untrusted nonce=\""), sentTask)
        XCTAssertTrue(sentTask.contains("\nWrite the README\n</untrusted nonce=\""), sentTask)

        // message_thread: shown as from the Lead.
        let sent = await projectCall(leadMCP, "message_thread", ["thread": "t1", "text": "Add a licence section too"])
        XCTAssertFalse(sent.isError, sent.text)
        _ = await waitUntil(timeout: 5) { thread.entries.filter { $0.from == "the Lead" }.count == 2 }
        XCTAssertEqual(thread.entries.filter { $0.from == "the Lead" }.count, 2)
        _ = await waitUntil(timeout: 5) { thread.phase == .ready }

        // A thread's tools: only report; it can't start or message threads.
        let threadMCP = try projectMCP(thread)
        let threadNames = await projectToolNames(threadMCP)
        XCTAssertEqual(threadNames.filter { ProjectMCPTools.leadTools.contains($0) }, ["report"])
        let refused = await projectCall(threadMCP, "start_thread", ["agent": "claude", "task": "spawn"])
        XCTAssertTrue(refused.isError)
        XCTAssertTrue(refused.text.contains("Only the project's Lead"), refused.text)
        XCTAssertEqual(ProjectSpaces.threads(in: space.id).count, 1)

        // report: to the inbox and the Lead's list.
        let reported = await projectCall(threadMCP, "report", ["text": "README done on the main folder."])
        XCTAssertFalse(reported.isError, reported.text)
        let inbox = ProjectSpaces.inbox(in: space.id)
        XCTAssertTrue(inbox.contains { $0.kind == .report && $0.line == "README done on the main folder." })
        let listed = await projectCall(leadMCP, "list_threads")
        XCTAssertTrue(listed.text.contains("latest report: README done"), listed.text)

        // The sidebar: the Lead's row, then the thread "from the Lead"; the thread shows the marker under its message.
        _ = await waitUntil(timeout: 2) { controller.rootView.sidebar.projectSection.threadRows.count == 1 }
        let line = controller.rootView.sidebar.projectSection.threadRows.first?.thread.line ?? ""
        XCTAssertTrue(line.hasPrefix("from the Lead") || line == "Ready to review", line)
        controller.openProjectThread(ObjectIdentifier(thread))
        _ = await waitUntil(timeout: 3) { panes.chat === thread }
        window.layoutIfNeeded()
        let marker = driver.findView(identifier: "aere.agentPane.messageFrom.\(first.id)", in: window) as? NSTextField
        XCTAssertEqual(marker?.stringValue, "From the Lead")
        await paneSnapshot(window, "project-lead-light")
        await paneSnapshot(window, "project-lead-dark")
        _ = rig
    }

    func testTheLeadsLimits() async throws {
        let rig = paneRig()
        let (controller, window, space, _) = try leadProject("limits-site")
        let panes = controller.agentPaneController

        // An ordinary chat (outside any project) has no project tools, and they refuse it.
        _ = try await paneOpenChat(rig, in: controller, window: window)
        let plain = try XCTUnwrap(panes.chat)
        try await paneSend("hello", controller: controller, window: window)
        _ = await paneWaitTurn(controller)
        plain.projectSpaceID = nil
        let plainMCP = try projectMCP(plain)
        let plainNames = await projectToolNames(plainMCP)
        XCTAssertTrue(plainNames.allSatisfy { !ProjectMCPTools.leadTools.contains($0) }, "\(plainNames)")
        let outside = await projectCall(plainMCP, "list_threads")
        XCTAssertTrue(outside.isError)
        // Talked in, so it stays when the Lead starts (an untouched empty chat gives way to a new one).
        try await paneSend("hello", controller: controller, window: window)
        _ = await paneWaitTurn(controller)

        let found = await ProjectSpaces.availableChoice(.claude)
        let choice = try XCTUnwrap(found)
        let lead = try XCTUnwrap(controller.addLead(choice, to: space.id))
        _ = await waitUntil(timeout: 8) { lead.phase == .ready }
        XCTAssertTrue(controller.addLead(choice, to: space.id) === lead, "a second Lead isn't started")
        let leadMCP = try projectMCP(lead)

        // At most `maxThreadsForLead` threads.
        ProjectSpaces.maxThreadsForLead = 1
        let asking = await projectCall(leadMCP, "start_thread", ["agent": "claude", "task": "[ask] may I delete the build folder"])
        XCTAssertFalse(asking.isError, asking.text)
        let tooMany = await projectCall(leadMCP, "start_thread", ["agent": "claude", "task": "Another one"])
        XCTAssertTrue(tooMany.isError)
        XCTAssertTrue(tooMany.text.contains("already has 1 threads"), tooMany.text)
        XCTAssertEqual(ProjectSpaces.threads(in: space.id).count, 1)

        // Bad arguments.
        let noAgent = await projectCall(leadMCP, "start_thread", ["agent": "hal9000", "task": "x"])
        XCTAssertTrue(noAgent.isError)
        let noTask = await projectCall(leadMCP, "start_thread", ["agent": "claude", "task": "  "])
        XCTAssertTrue(noTask.isError)
        let noThread = await projectCall(leadMCP, "message_thread", ["thread": "t9", "text": "hi"])
        XCTAssertTrue(noThread.isError)
        let selfRead = await projectCall(leadMCP, "read_thread", ["thread": "lead"])
        XCTAssertTrue(selfRead.isError, "the Lead isn't one of its threads")

        // The Lead can't answer a thread's question: read_thread says it waits for the person; nothing answers it.
        let thread = try XCTUnwrap(ProjectSpaces.threads(in: space.id).first)
        // (The plain chat above took number 1 before it left the project: numbers aren't reused.)
        let tid = try XCTUnwrap(ProjectSpaces.threadID(of: thread))
        XCTAssertEqual(tid, "t2")
        _ = await waitUntil(timeout: 8) { thread.pendingPermission != nil }
        XCTAssertNotNil(thread.pendingPermission)
        let read = await projectCall(leadMCP, "read_thread", ["thread": tid, "last": 500])
        XCTAssertTrue(read.text.contains("waiting for the person to answer"), read.text)
        XCTAssertFalse(ProjectMCPTools.leadTools.contains { $0.contains("permission") || $0.contains("answer") })
        // A message to a thread that waits on the person queues (at most 5).
        for n in 1...AgentPaneChat.maxQueuedMessages {
            let queued = await projectCall(leadMCP, "message_thread", ["thread": tid, "text": "follow-up \(n)"])
            XCTAssertFalse(queued.isError, queued.text)
        }
        let full = await projectCall(leadMCP, "message_thread", ["thread": tid, "text": "one too many"])
        XCTAssertTrue(full.isError)
        XCTAssertTrue(full.text.contains("messages waiting"), full.text)
        XCTAssertNotNil(thread.pendingPermission, "still the person's to answer")

        // The person answers; the queued messages go in order.
        thread.answerPermission(requestID: thread.pendingPermission?.id, optionID: "allow")
        _ = await waitUntil(timeout: 20) { thread.queuedMessages.isEmpty && thread.phase == .ready }
        let fromLead = thread.entries.compactMap { entry -> String? in
            if case .user(let text, _) = entry.kind, entry.from == "the Lead" { return text } else { return nil }
        }
        XCTAssertEqual(fromLead.suffix(AgentPaneChat.maxQueuedMessages), (1...AgentPaneChat.maxQueuedMessages).map { "follow-up \($0)" })

        // Another project's Lead can't see these threads.
        ProjectSpaces.maxThreadsForLead = 6
        let otherSpaceID = UUID()
        let stranger = try XCTUnwrap(panes.chats.first { $0 === plain })
        stranger.projectSpaceID = otherSpaceID
        stranger.isLead = true
        let strangerMCP = try projectMCP(stranger)
        let strangerRead = await projectCall(strangerMCP, "read_thread", ["thread": tid])
        XCTAssertTrue(strangerRead.isError, "that thread is another project's")
        stranger.isLead = false
        stranger.projectSpaceID = nil
    }

    // MARK: Hand to

    func testHandToStartsAnotherAgentWithAnEditableNote() async throws {
        let rig = paneRig()
        let (controller, window, space, _) = try leadProject("handoff-site")
        let panes = controller.agentPaneController
        _ = try await paneOpenChat(rig, in: controller, window: window)
        let source = try XCTUnwrap(panes.chat)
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
            panes.chats.count == 2 && panes.chats.last?.queuedMessages.isEmpty == true && (panes.chats.last?.entries.count ?? 0) >= 2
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
        XCTAssertEqual(panes.chats.count, 2)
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
        XCTAssertNil(ProjectSkill.install(for: .copilot, home: home), "no known skills folder")
        XCTAssertNotNil(ProjectSkill.install(for: .antigravity, home: home))
        XCTAssertTrue(FileManager.default.fileExists(atPath: home.appendingPathComponent(".gemini/skills/aere-projects/SKILL.md").path))
    }
}
