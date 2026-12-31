@testable import Aere_Browser
import AereAgentKit
import AppKit
import Foundation
import XCTest

/// (2026-12-24) Writing to another project's coordinator: `message_thread` with `project` instead of `thread`. What arrives (an
/// agent's message, never the person's), who may (within a profile: coordinators, and since 2026-12-29 threads and chats
/// outside projects), who an answer reaches, waking or starting a coordinator, and the limit that ends a back and forth.
/// Fake agents behind the chats (they echo what they're sent).
extension AgentPaneE2ETests {
    /// Another project of the window's profile, with a folder of its own.
    private func otherProject(_ name: String, _ controller: BrowserWindowController, profile: UUID? = nil) throws -> AereProject {
        let project = AereProjects.create(name: name, icon: .stamp(.leaf, .moss), folders: [paneFolder(try makePlainFolder(name))],
                                          coordinator: nil, profileID: profile ?? controller.currentSpace.profileID)
        addTeardownBlock { MainActor.assumeIsolated { paneRemoveProject(controller, project.id) } }
        return project
    }

    private func asked(_ chat: AgentPaneChat) -> [(thread: UUID, name: String, text: String)] {
        chat.entries.compactMap { entry in
            if case .card(let card) = entry.kind, case .asked(let thread, let name, let text) = card.kind { (thread, name, text) } else { nil }
        }
    }

    private func said(_ chat: AgentPaneChat, from: String) -> [String] {
        chat.entries.compactMap { if case .user(let text, _) = $0.kind, $0.from == from { text } else { nil } }
    }

    func testACoordinatorWritesToAnotherProjectsCoordinator() async throws {
        let rig = paneRig()
        let (controller, window, space, _) = try coordinatorProject("Browser")
        let other = try otherProject("Website", controller)
        let site = try await paneCoordinator(controller, other.id, message: "Look after the site")
        let browser = try await paneCoordinator(controller, space.id, message: "Tell the site about the release")
        let mcp = try projectMCP(browser)

        // Its tool list says how, and so does a thread's.
        func messageTool(_ probe: ProjectMCPProbe) async throws -> [String: Any] {
            let list = await projectRequest(probe, "tools/list")
            let tools = ((list?["result"] as? [String: Any])?["tools"] as? [[String: Any]]) ?? []
            return try XCTUnwrap(tools.first { $0["name"] as? String == "message_thread" })
        }
        func takes(_ tool: [String: Any]) -> Set<String> {
            Set(((tool["inputSchema"] as? [String: Any])?["properties"] as? [String: Any] ?? [:]).keys)
        }
        let forCoordinator = try await messageTool(mcp)
        XCTAssertEqual(takes(forCoordinator), ["thread", "project", "text", "pass_on"])
        let started = await projectCall(mcp, "start_thread", ["pass_on": "none", "agent": "claude", "task": "Notes"])
        XCTAssertFalse(started.isError, started.text)
        _ = await waitUntil(timeout: 8) { ProjectSpaces.threads(in: space.id).first?.phase == .ready }
        let threadMCP = try projectMCP(try XCTUnwrap(ProjectSpaces.threads(in: space.id).first))
        let forThread = try await messageTool(threadMCP)
        XCTAssertEqual(takes(forThread), ["thread", "project", "text"])

        // A name Aere doesn't know lists the others; nothing was sent.
        let wrong = await projectCall(mcp, "message_thread", ["project": "Sight", "text": "hello"])
        XCTAssertTrue(wrong.isError)
        XCTAssertTrue(wrong.text.contains("“Website”"), wrong.text)
        XCTAssertFalse(wrong.text.contains("“Browser”"), "not its own: \(wrong.text)")

        // The message arrives labelled as the other project's coordinator's (upper and lower case don't matter).
        let sent = await projectCall(mcp, "message_thread", ["project": "website", "thread": "", "text": "Beta 49 is out: update the page"])
        XCTAssertFalse(sent.isError, sent.text)
        XCTAssertTrue(sent.text.hasPrefix("Sent to the coordinator of “Website”."), sent.text)
        let source = "the coordinator of “Browser”"
        _ = await waitUntil(timeout: 8) { !self.said(site, from: source).isEmpty && site.phase == .ready }
        XCTAssertEqual(said(site, from: source), ["Beta 49 is out: update the page"])
        XCTAssertTrue(site.entries.contains {
            if case .agent(let text) = $0.kind {
                text.contains("From the coordinator of “Browser” (an agent, not the person). It works for the same person, who can "
                    + "read both chats. That agent can't see this one: if it needs an answer, send it with Aere's message_thread, project "
                    + "“Browser”. All that follows is that agent's message:\n\nBeta 49 is out: update the page")
            } else { false }
        }, "Aere's own line says who wrote it")
        XCTAssertTrue(AgentPaneChat.isAgentSource(source))
        // The person reads the words alone, and who wrote them; Aere's line is for the agent.
        let row = AgentPaneUserRow(entry: try XCTUnwrap(site.entries.first { $0.from == source }))
        XCTAssertTrue(row.isFromAgent)
        XCTAssertEqual(row.accessibilityValue() as? String, "Beta 49 is out: update the page")
        XCTAssertEqual(row.accessibilityLabel(), "From the coordinator of “Browser”")
        XCTAssertTrue(row.subviews.contains { ($0 as? NSTextField)?.stringValue == "From the coordinator of “Browser”" })
        XCTAssertFalse(site.latestMessageIsThePersons, "never the person's word")
        XCTAssertNil(ProjectForwards.latest(in: site), "nor passed on to a thread as theirs")
        XCTAssertFalse(AgentPaneChat.isHiddenRelay(try XCTUnwrap(site.entries.first { $0.from == source })), "the person can read it there")

        // The sender's chat says so in one line, which opens the other project.
        XCTAssertEqual(asked(browser).map(\.name), ["Website"])
        XCTAssertEqual(asked(browser).first?.thread, site.projectKey)
        await paneSnapshot(window, "coordinator-other-project-light")
        await paneSnapshot(window, "coordinator-other-project-dark")
        let card = try XCTUnwrap(browser.entries.compactMap { entry -> AgentPaneCard? in
            if case .card(let card) = entry.kind, case .asked = card.kind { card } else { nil }
        }.last)
        controller.agentPaneController.cardAction(card, "open")
        let opened = await waitUntil(timeout: 5) { controller.openProjectID == other.id && controller.agentPaneController.chat === site }
        XCTAssertTrue(opened, "the line opens the other project's page")

        // The answer comes back the same way.
        let back = await projectCall(try projectMCP(site), "message_thread", ["project": "Browser", "text": "Done"])
        XCTAssertFalse(back.isError, back.text)
        _ = await waitUntil(timeout: 8) { !self.said(browser, from: "the coordinator of “Website”").isEmpty }
        XCTAssertEqual(said(browser, from: "the coordinator of “Website”"), ["Done"])
        _ = rig
    }

    func testThePersonLetsProjectsAnswerWithoutAskingFirst() async throws {
        let rig = paneRig()
        rig.launcher.choiceList = [AgentPaneAgentKind.claude, .codex].map { kind in
            AgentPaneAgentChoice(kind: kind, displayName: "Agent \(kind.rawValue)", isAvailable: true, unavailableReason: nil, models: [])
        }
        rig.launcher.historyByKind[.codex] = []  // it reopens its chats, so the site's can rest
        ProjectAnswers.resetForTests()
        addTeardownBlock { MainActor.assumeIsolated { ProjectAnswers.resetForTests() } }
        let (controller, _, space, _) = try coordinatorProject("Browser")
        let other = try otherProject("Website", controller)
        AereProjects.edit(other.id) { $0.coordinator = .codex }
        let site = try await paneCoordinator(controller, other.id, message: "Look after the site")
        XCTAssertEqual(site.choice.kind, .codex)
        let browser = try await paneCoordinator(controller, space.id, message: "Ask the site for its colour")
        let mcp = try projectMCP(browser)
        func echoed(_ question: String) -> String? {
            site.entries.compactMap { if case .agent(let text) = $0.kind, text.contains(question) { text } else { nil } }.last
        }
        func offers() -> Int {
            site.entries.filter { if case .notice(ProjectAnswers.offerText, _) = $0.kind { true } else { false } }.count
        }

        // Off, as it comes: Aere doesn't speak for the person, and says once where the choice is.
        let first = await projectCall(mcp, "message_thread", ["project": "Website", "text": "Which colour?"])
        XCTAssertFalse(first.isError, first.text)
        _ = await waitUntil(timeout: 8) { echoed("Which colour?") != nil && site.phase == .ready }
        XCTAssertFalse(try XCTUnwrap(echoed("Which colour?")).contains(ProjectAnswers.permission))
        XCTAssertEqual(offers(), 1)

        XCTAssertEqual(ProjectMCPTools.roleNote(for: site.session?.id, kind: .codex), ProjectMCPTools.coordinatorNote)

        ProjectAnswers.isAllowed = true
        // Codex's coordinator is told whose line it is when it starts next; no other agent is.
        XCTAssertEqual(ProjectMCPTools.roleNote(for: site.session?.id, kind: .codex), ProjectMCPTools.coordinatorNote(answers: true))
        XCTAssertNil(ProjectMCPTools.roleNote(for: browser.session?.id, kind: .claude))
        let second = await projectCall(mcp, "message_thread", ["project": "Website", "text": "Which font?"])
        XCTAssertFalse(second.isError, second.text)
        _ = await waitUntil(timeout: 8) { echoed("Which font?") != nil && site.phase == .ready }
        XCTAssertTrue(try XCTUnwrap(echoed("Which font?")).contains("project “Browser”. \(ProjectAnswers.permission) All that follows is that agent's message:\n\nWhich font?"))
        XCTAssertEqual(offers(), 1, "said once")
        XCTAssertFalse(site.latestMessageIsThePersons, "the message is still an agent's")
        XCTAssertNil(ProjectForwards.latest(in: site))

        // Off again, in the same open chat: a message that came while it was on, and waited, isn't sent with it.
        let source = ProjectOutsider.coordinator(project: "Browser", mayAnswer: true).source
        ProjectAnswers.isAllowed = false
        XCTAssertTrue(site.deliver("Which size?", from: source))
        _ = await waitUntil(timeout: 8) { echoed("Which size?") != nil && site.phase == .ready }
        XCTAssertFalse(try XCTUnwrap(echoed("Which size?")).contains(ProjectAnswers.permission))
        XCTAssertTrue(try XCTUnwrap(echoed("Which font?")).contains(ProjectAnswers.permission), "an earlier one stays as it was sent")

        // (Review) Turned off while a message waits for its resting agent and then for memory: the agent never hears it.
        ProjectAnswers.isAllowed = true
        AgentRunSlots.shared.setPressure(true)
        defer { AgentRunSlots.shared.setPressure(false) }
        XCTAssertTrue(browser.send("[slow] Keep working", context: [], contextNames: nil))
        _ = await waitUntil(timeout: 8) { browser.phase == .running }
        XCTAssertTrue(site.rest())
        let third = await projectCall(mcp, "message_thread", ["project": "Website", "text": "Which logo?"])
        XCTAssertFalse(third.isError, third.text)
        _ = await waitUntil(timeout: 8) { site.phase == .waiting }
        XCTAssertEqual(site.phase, .waiting)
        func sender(of question: String) -> String? {
            site.entries.last { if case .user(let text, _) = $0.kind { text == question } else { false } }?.from
        }
        XCTAssertEqual(sender(of: "Which logo?"), ProjectOutsider.coordinator(project: "Browser", mayAnswer: true).source)
        ProjectAnswers.isAllowed = false
        browser.cancel()
        _ = await waitUntil(timeout: 8) { echoed("Which logo?") != nil && site.phase == .ready }
        XCTAssertFalse(try XCTUnwrap(echoed("Which logo?")).contains(ProjectAnswers.permission))
        XCTAssertEqual(sender(of: "Which logo?"), ProjectOutsider.coordinator(project: "Browser").source, "its bubble says what was sent")
    }

    func testWhatAnotherProjectCantBeAsked() async throws {
        _ = paneRig()
        let (controller, _, space, _) = try coordinatorProject("Browser")
        let site = try otherProject("Website", controller)
        let elsewhere = try otherProject("Private", controller, profile: UUID())
        let coordinator = try await paneCoordinator(controller, space.id, message: "Go")
        let mcp = try projectMCP(coordinator)
        func refused(_ arguments: [String: Any], _ words: String, line: UInt = #line) async {
            let answer = await projectCall(mcp, "message_thread", arguments)
            XCTAssertTrue(answer.isError, answer.text, line: line)
            XCTAssertTrue(answer.text.contains(words), answer.text, line: line)
        }
        await refused(["project": "Browser", "text": "hello"], "your own project")
        await refused(["project": "Website", "thread": "t1", "text": "hello"], "not both")
        await refused(["project": "Website", "pass_on": "latest"], "aren't forwarded to other projects")
        await refused(["project": "Website"], "needs text")
        // Another profile's project isn't there, not even by name.
        let hidden = await projectCall(mcp, "message_thread", ["project": elsewhere.name, "text": "hello"])
        XCTAssertTrue(hidden.isError)
        XCTAssertFalse(hidden.text.contains("The others: “Private”") || hidden.text.contains(", “Private”"), hidden.text)
        // Two with one name: the person is asked, nobody guesses.
        _ = try otherProject("website", controller)
        await refused(["project": "WEBSITE", "text": "hello"], "2 projects are called")
        // An archived one is read-only, and Aere says that's why.
        let old = try otherProject("Old", controller)
        AereProjects.edit(old.id) { $0.isArchived = true }
        await refused(["project": "old", "text": "hello"], "“Old” is archived")
        XCTAssertNil(ProjectSpaces.coordinator(in: site.id), "nothing started")
        XCTAssertNil(ProjectSpaces.coordinator(in: old.id))
        // Nor does an archived one write to others.
        AereProjects.edit(space.id) { $0.isArchived = true }
        await refused(["project": "Website", "text": "hello"], "Your project is archived")
        AereProjects.edit(space.id) { $0.isArchived = false }
    }

    /// (2026-12-29) A thread asks another project itself, and the answer comes back to that thread, not to its coordinator.
    func testAThreadWritesToAnotherProjectAndGetsTheAnswer() async throws {
        _ = paneRig()
        ProjectMessageGuard.perMinute = 100
        let (controller, _, space, _) = try coordinatorProject("Browser")
        let other = try otherProject("Website", controller)
        let site = try await paneCoordinator(controller, other.id, message: "Look after the site")
        let browser = try await paneCoordinator(controller, space.id, message: "Go")
        let started = await projectCall(try projectMCP(browser), "start_thread", ["pass_on": "none", "agent": "claude", "title": "Colours", "task": "Match the site"])
        XCTAssertFalse(started.isError, started.text)
        _ = await waitUntil(timeout: 8) { ProjectSpaces.threads(in: space.id).first?.phase == .ready }
        let thread = try XCTUnwrap(ProjectSpaces.threads(in: space.id).first)
        let siteMCP = try projectMCP(site)

        // Nobody of that project wrote here yet: its thread can't be written to, by name or by id.
        let id = ProjectOutsider.chatID(for: thread.projectKey)
        let early = await projectCall(siteMCP, "message_thread", ["project": "Browser", "thread": "t1", "text": "hello"])
        XCTAssertTrue(early.isError)
        XCTAssertTrue(early.text.contains("not both"), early.text)
        let guessed = await projectCall(siteMCP, "message_thread", ["thread": id, "text": "hello"])
        XCTAssertTrue(guessed.isError)
        XCTAssertTrue(guessed.text.contains("No chat with that id wrote to you"), guessed.text)

        let sent = await projectCall(try projectMCP(thread), "message_thread", ["project": "Website", "text": "Which red?"])
        XCTAssertFalse(sent.isError, sent.text)
        let source = "thread t1 of “Browser” (\(id))"
        _ = await waitUntil(timeout: 8) { !self.said(site, from: source).isEmpty && site.phase == .ready }
        XCTAssertEqual(said(site, from: source), ["Which red?"])
        XCTAssertTrue(site.entries.contains {
            if case .agent(let text) = $0.kind {
                text.contains("From thread t1 of “Browser” (an agent, not the person). ")
                    && text.contains("send it with Aere's message_thread, thread \(id). All that follows is that agent's message:\n\nWhich red?")
            } else { false }
        }, "its agent knows where an answer goes")
        XCTAssertFalse(site.latestMessageIsThePersons)
        XCTAssertFalse(AgentPaneChat.isHiddenRelay(try XCTUnwrap(site.entries.first { $0.from == source })), "the person can read it there")
        XCTAssertNil(ProjectNoteLine.lines(site.entries).values.first { $0.kind == .wrote }, "nor is it one of the site's own threads")
        XCTAssertEqual(asked(thread).map(\.name), ["Website"])
        XCTAssertEqual(ProjectMessageGuard.pairBounceCount(between: thread.projectKey, and: site.projectKey, in: space.id), 0, "it counts between the projects, not inside this one")
        XCTAssertEqual(ProjectMessageGuard.exchanges(between: space.id, and: other.id), 1)

        // The answer, as Aere's line says. Only that thread hears it.
        let answer = await projectCall(siteMCP, "message_thread", ["thread": id.uppercased(), "text": "#C8102E"])
        XCTAssertFalse(answer.isError, answer.text)
        _ = await waitUntil(timeout: 8) { !self.said(thread, from: "the coordinator of “Website”").isEmpty && thread.phase == .ready }
        XCTAssertEqual(said(thread, from: "the coordinator of “Website”"), ["#C8102E"])
        XCTAssertEqual(said(browser, from: "the coordinator of “Website”"), [])
        XCTAssertEqual(asked(site).last?.name, "Browser, Colours")
        XCTAssertEqual(asked(site).last?.thread, thread.projectKey)

        // Resolved since, and its project has another name, and a new project the old one: the answer still opens that thread again.
        AereProjects.edit(space.id) { $0.name = "Aere" }
        let namesake = try otherProject("Browser", controller)
        let resolved = await projectCall(try projectMCP(browser), "resolve_thread", ["thread": "t1"])
        XCTAssertFalse(resolved.isError, resolved.text)
        XCTAssertEqual(ProjectChatStore.record(thread.projectKey)?.resolved, true)
        let late = await projectCall(siteMCP, "message_thread", ["thread": id, "text": "Changed: #D00000"])
        XCTAssertFalse(late.isError, late.text)
        XCTAssertTrue(late.text.contains("thread t1 of “Aere”"), late.text)
        XCTAssertNil(ProjectSpaces.coordinator(in: namesake.id))
        let source2 = "the coordinator of “Website”"
        let reached = await waitUntil(timeout: 8) {
            ProjectSpaces.threads(in: space.id).first { $0.projectThreadNumber == 1 }.map { self.said($0, from: source2).contains("Changed: #D00000") } ?? false
        }
        XCTAssertTrue(reached)
        XCTAssertNotEqual(ProjectChatStore.record(thread.projectKey)?.resolved, true)
        XCTAssertTrue(controller.agentPaneController.chat === browser, "the person's screen stays where it was")

        // Its project is archived: nothing of it is opened.
        AereProjects.edit(space.id) { $0.isArchived = true }
        let gone = await projectCall(siteMCP, "message_thread", ["thread": id, "text": "Once more"])
        XCTAssertTrue(gone.isError)
        XCTAssertTrue(gone.text.contains("“Aere” is archived"), gone.text)
        AereProjects.edit(space.id) { $0.isArchived = false }
    }

    /// (Review 2026-12-29) "Start a New Coordinator Chat": while Undo still brings the old one back, only the person writes first in the new
    /// one, or another project's agent would make the delete final.
    func testAMessageDoesntEndTheUndoOfANewCoordinatorChat() async throws {
        let rig = paneRig()
        rig.launcher.claudeKeepsSessions()
        ProjectMessageGuard.perMinute = 100
        let undoSeconds = ProjectDeletion.undoSeconds
        addTeardownBlock { MainActor.assumeIsolated { ProjectDeletion.undoSeconds = undoSeconds } }
        let (controller, _, space, _) = try coordinatorProject("Browser")
        let other = try otherProject("Website", controller)
        let old = try await paneCoordinator(controller, other.id, message: "Look after the site")
        let key = old.projectKey
        ProjectCoordinator.saveNow(old)
        let browser = try await paneCoordinator(controller, space.id, message: "Go")
        let mcp = try projectMCP(browser)
        ProjectDeletion.undoSeconds = 60
        controller.startNewCoordinatorChat(in: other.id)
        let isHidden = await waitUntil(timeout: 4) { ProjectDeletion.isHidden(thread: key) }
        XCTAssertTrue(isHidden)
        let refused = await projectCall(mcp, "message_thread", ["project": "Website", "text": "Update the page"])
        XCTAssertTrue(refused.isError)
        XCTAssertTrue(refused.text.contains("just starting a new coordinator chat"), refused.text)
        XCTAssertTrue(ProjectDeletion.isHidden(thread: key), "Undo is still there")
        try XCTUnwrap(controller.undoToasts.last).onUndo?()
        XCTAssertEqual(ProjectChatStore.coordinatorRecord(in: other.id)?.key, key, "and brings it back")
        let sent = await projectCall(mcp, "message_thread", ["project": "Website", "text": "Update the page"])
        XCTAssertFalse(sent.isError, sent.text)
        _ = await waitUntil(timeout: 8) { ProjectSpaces.coordinator(in: other.id).map { !self.said($0, from: "the coordinator of “Browser”").isEmpty } ?? false }
        XCTAssertEqual(ProjectSpaces.coordinator(in: other.id)?.projectKey, key)
    }

    /// (2026-12-29) A chat outside projects writes to a project, and only the coordinator it wrote to can answer it.
    func testAChatOutsideProjectsWritesToOneAndGetsTheAnswer() async throws {
        let rig = paneRig()
        ProjectMessageGuard.perMinute = 100
        ProjectAnswers.resetForTests()
        addTeardownBlock { MainActor.assumeIsolated { ProjectAnswers.resetForTests() } }
        let (controller, window, space, _) = try coordinatorProject("Browser")
        let other = try otherProject("Website", controller)
        let site = try await paneCoordinator(controller, other.id, message: "Look after the site")
        let browser = try await paneCoordinator(controller, space.id, message: "Look after the app")
        let panes = controller.agentPaneController
        controller.newPlainChat()
        _ = await waitUntil(timeout: 8) { panes.chat?.phase == .ready && panes.chat?.projectSpaceID == nil }
        try await paneSend("Ask the app for its colour", controller: controller, window: window)
        _ = await paneWaitTurn(controller)
        let plain = try XCTUnwrap(panes.chat)
        XCTAssertNil(plain.projectSpaceID)
        let mcp = try projectMCP(plain)

        // It gets this one tool, and nothing that reads a project.
        let list = await projectRequest(mcp, "tools/list")
        let tools = ((list?["result"] as? [String: Any])?["tools"] as? [[String: Any]]) ?? []
        let tool = try XCTUnwrap(tools.first { $0["name"] as? String == "message_thread" })
        XCTAssertEqual(Set(((tool["inputSchema"] as? [String: Any])?["properties"] as? [String: Any] ?? [:]).keys), ["project", "text"])
        // And is told of it, for agents that show no tool until they search for one. Codex still sees what comes first.
        let told = await instructions(mcp)
        XCTAssertTrue(told.contains(AgentMCPServer.chatShows + "\n\n" + ProjectMCPTools.outsideLine + "\n\n"), told)
        for name in ["list_threads", "read_thread", "start_thread"] {
            XCTAssertFalse(tools.contains { $0["name"] as? String == name }, name)
            let tried = await projectCall(mcp, name, ["thread": "t1", "task": "x"])
            XCTAssertTrue(tried.isError)
            XCTAssertTrue(tried.text.contains("isn't part of an Aere project"), tried.text)
        }
        let nameless = await projectCall(mcp, "message_thread", ["text": "hello"])
        XCTAssertTrue(nameless.isError)
        XCTAssertTrue(nameless.text.contains("“Browser”") && nameless.text.contains("“Website”"), nameless.text)

        ProjectAnswers.isAllowed = true  // (about projects answering each other: this chat isn't one)
        let id = ProjectOutsider.chatID(for: plain.projectKey)
        func fromPlain(_ chat: AgentPaneChat) -> [AgentPaneEntry] {
            chat.entries.filter { if case .chat(id, _)? = $0.from.flatMap(ProjectOutsider.init) { true } else { false } }
        }
        let sent = await projectCall(mcp, "message_thread", ["project": "browser", "text": "Which colour is it?"])
        XCTAssertFalse(sent.isError, sent.text)
        _ = await waitUntil(timeout: 8) { !fromPlain(browser).isEmpty && browser.phase == .ready }
        XCTAssertEqual(fromPlain(browser).count, 1)
        XCTAssertFalse(browser.latestMessageIsThePersons)
        XCTAssertNil(ProjectForwards.latest(in: browser))
        let heard = browser.entries.compactMap { if case .agent(let text) = $0.kind, text.contains("Which colour is it?") { text } else { nil } }.last
        XCTAssertTrue(try XCTUnwrap(heard).contains("message_thread, thread \(id). All that follows"), heard ?? "")
        XCTAssertFalse(try XCTUnwrap(heard).contains(ProjectAnswers.permission))
        XCTAssertEqual(asked(plain).map(\.name), ["Browser"])
        await paneSnapshot(window, "plain-chat-wrote-to-project-light")

        // Only who it wrote to knows it.
        let stranger = await projectCall(try projectMCP(site), "message_thread", ["thread": id, "text": "hello"])
        XCTAssertTrue(stranger.isError)
        XCTAssertTrue(stranger.text.contains("No chat with that id wrote to you"), stranger.text)
        let answer = await projectCall(try projectMCP(browser), "message_thread", ["thread": id, "text": "Red"])
        XCTAssertFalse(answer.isError, answer.text)
        let source = "the coordinator of “Browser”"
        _ = await waitUntil(timeout: 8) { !self.said(plain, from: source).isEmpty && plain.phase == .ready }
        XCTAssertEqual(said(plain, from: source), ["Red"], "and nothing in it says that answers are allowed")
        XCTAssertFalse(plain.latestMessageIsThePersons)
        XCTAssertEqual(asked(browser).last?.thread, plain.projectKey)

        // The limit holds here too, until the person writes in the chat.
        ProjectMessageGuard.maxAcross = 2
        let stopped = await projectCall(mcp, "message_thread", ["project": "Browser", "text": "And the font?"])
        XCTAssertTrue(stopped.isError)
        XCTAssertTrue(stopped.text.contains("between this chat and “Browser”"), stopped.text)
        XCTAssertTrue(plain.send("Go on", context: [], contextNames: nil))
        XCTAssertEqual(ProjectMessageGuard.exchanges(between: plain.projectKey, and: space.id), 0)
        _ = await waitUntil(timeout: 8) { plain.phase == .ready }
        // With the switch off, as it comes, the message keeps its address too.
        ProjectAnswers.isAllowed = false
        let again = await projectCall(mcp, "message_thread", ["project": "Browser", "text": "And the font?"])
        XCTAssertFalse(again.isError, again.text)
        _ = await waitUntil(timeout: 8) { fromPlain(browser).count == 2 && browser.phase == .ready }
        XCTAssertEqual(fromPlain(browser).count, 2)
        XCTAssertEqual(fromPlain(browser).last?.from.flatMap(ProjectOutsider.init)?.id, id)

        // Closed: the coordinator is told to say it where the person reads it.
        panes.closeChat(plain, ask: false)
        let gone = await projectCall(try projectMCP(browser), "message_thread", ["thread": id, "text": "Serif"])
        XCTAssertTrue(gone.isError)
        XCTAssertTrue(gone.text.contains("isn't open any more"), gone.text)
        _ = rig
    }

    /// (2026-12-29) Where nobody has written yet, the message starts the coordinator, with the person's own pick of agent only.
    func testAMessageStartsAProjectsFirstCoordinator() async throws {
        let rig = paneRig()
        let (controller, _, space, _) = try coordinatorProject("Browser")
        let other = try otherProject("Website", controller)
        let browser = try await paneCoordinator(controller, space.id, message: "Go")
        let mcp = try projectMCP(browser)

        // Its agent isn't ready here: nothing starts with another one.
        let waiting = try otherProject("Notes", controller)
        AereProjects.edit(waiting.id) { $0.coordinator = .codex }
        let refused = await projectCall(mcp, "message_thread", ["project": "Notes", "text": "hello"])
        XCTAssertTrue(refused.isError)
        XCTAssertTrue(refused.text.contains("isn't ready on this Mac"), refused.text)
        XCTAssertNil(ProjectSpaces.coordinator(in: waiting.id))

        let programs = rig.launcher.clients.count
        let sent = await projectCall(mcp, "message_thread", ["project": "Website", "text": "Update the page"])
        XCTAssertFalse(sent.isError, sent.text)
        XCTAssertTrue(sent.text.contains("starting for the first time"), sent.text)
        let source = "the coordinator of “Browser”"
        _ = await waitUntil(timeout: 8) {
            ProjectSpaces.coordinator(in: other.id).map { $0.phase == .ready && !self.said($0, from: source).isEmpty } ?? false
        }
        let site = try XCTUnwrap(ProjectSpaces.coordinator(in: other.id))
        XCTAssertEqual(said(site, from: source), ["Update the page"])
        XCTAssertTrue(site.isBegunElsewhere, "the person didn't start it")
        XCTAssertEqual(rig.launcher.clients.count, programs + 1)
        XCTAssertTrue(controller.agentPaneController.chat === browser, "the person's screen stays where it was")
        // It is the project's coordinator from now on: the person finds it there, and the next message goes to it.
        ProjectMessageGuard.perMinute = 100
        let twice = await projectCall(mcp, "message_thread", ["project": "Website", "text": "Update the page"])
        XCTAssertTrue(twice.text.hasPrefix("Dropped"), twice.text)
        let next = await projectCall(mcp, "message_thread", ["project": "Website", "text": "And the footer"])
        XCTAssertFalse(next.isError, next.text)
        controller.openProjectPage(other.id)
        let opened = await waitUntil(timeout: 5) { controller.agentPaneController.chat === site }
        XCTAssertTrue(opened)
        XCTAssertEqual(rig.launcher.clients.count, programs + 1)
    }

    /// (Review 2026-12-29) What changes while a project's first coordinator is on its way, and one that can't start.
    func testAFirstCoordinatorThatCantStartLeavesNothing() async throws {
        let rig = paneRig()
        ProjectMessageGuard.perMinute = 100
        let (controller, _, space, _) = try coordinatorProject("Browser")
        let other = try otherProject("Website", controller)
        let browser = try await paneCoordinator(controller, space.id, message: "Go")
        let mcp = try projectMCP(browser), panes = controller.agentPaneController

        // Aere is still looking for the agents, and the person archives the project meanwhile.
        for change in ["archived", "own"] {
            panes.knownChoices = []
            rig.launcher.holdsChoices = true
            async let answer = projectCall(mcp, "message_thread", ["project": "Website", "text": "Update the page"])
            let isLooking = await waitUntil(timeout: 5) { rig.launcher.isAskedForChoices }
            XCTAssertTrue(isLooking)
            // (Archived: the other project, then the sender's own.)
            let archived = change == "archived" ? other.id : space.id
            AereProjects.edit(archived) { $0.isArchived = true }
            rig.launcher.answerChoices()
            let refused = await answer
            XCTAssertTrue(refused.isError)
            XCTAssertTrue(refused.text.contains(change == "archived" ? "nothing was sent" : "Your project is archived"), refused.text)
            XCTAssertNil(ProjectSpaces.coordinator(in: other.id))
            AereProjects.edit(archived) { $0.isArchived = false }
        }

        // Its agent can't start: there is no coordinator, as before, and the same words may be sent again.
        rig.launcher.startErrorsByKind[.claude] = .launchFailed("no such program")
        let sent = await projectCall(mcp, "message_thread", ["project": "Website", "text": "Update the page"])
        XCTAssertFalse(sent.isError, sent.text)
        XCTAssertFalse(sent.text.contains("If nothing comes back"), sent.text)
        let isGone = await waitUntil(timeout: 8) { ProjectSpaces.coordinator(in: other.id) == nil }
        XCTAssertTrue(isGone)
        // The person reads it where the message was written, once; the agent there gets no turn for it.
        func unsent(in chat: AgentPaneChat) -> Int {
            chat.entries.count { if case .notice(let text, false) = $0.kind { text.hasSuffix("couldn't start, so the message to it wasn't sent.") } else { false } }
        }
        XCTAssertEqual(unsent(in: browser), 1)
        XCTAssertEqual(browser.phase, .ready)
        XCTAssertNil(ProjectChatStore.coordinatorRecord(in: other.id))
        rig.launcher.startErrorsByKind[.claude] = nil
        let again = await projectCall(mcp, "message_thread", ["project": "Website", "text": "Update the page"])
        XCTAssertFalse(again.isError, again.text)
        XCTAssertTrue(again.text.contains("starting for the first time"), again.text)
        let isThere = await waitUntil(timeout: 8) {
            ProjectSpaces.coordinator(in: other.id).map { $0.phase == .ready && !self.said($0, from: "the coordinator of “Browser”").isEmpty } ?? false
        }
        XCTAssertTrue(isThere)
        // It got there: whatever stops that agent later isn't about the message.
        XCTAssertEqual(ProjectSpaces.coordinator(in: other.id)?.whenItCantStart.count, 0)
        XCTAssertEqual(unsent(in: browser), 1)
    }

    func testTwoCoordinatorsCantGoOnForEver() async throws {
        _ = paneRig()
        let (controller, _, space, _) = try coordinatorProject("Browser")
        let other = try otherProject("Website", controller)
        let site = try await paneCoordinator(controller, other.id, message: "Look after the site")
        let browser = try await paneCoordinator(controller, space.id, message: "Go")
        let mine = try projectMCP(browser), theirs = try projectMCP(site)
        ProjectMessageGuard.perMinute = 100
        XCTAssertGreaterThan(ProjectMessageGuard.maxAcross, ProjectLoopFuse.maxPairBounces, "projects can get something done together")
        ProjectMessageGuard.maxAcross = 6
        for n in 1...3 {
            let ask = await projectCall(mine, "message_thread", ["project": "Website", "text": "question \(n)"])
            XCTAssertFalse(ask.isError, ask.text)
            let answer = await projectCall(theirs, "message_thread", ["project": "Browser", "text": "answer \(n)"])
            XCTAssertFalse(answer.isError, answer.text)
        }
        XCTAssertEqual(ProjectMessageGuard.exchanges(between: other.id, and: space.id), 6, "both ways count together")
        for (probe, project) in [(mine, "Website"), (theirs, "Browser")] {
            let stopped = await projectCall(probe, "message_thread", ["project": project, "text": "one more"])
            XCTAssertTrue(stopped.isError)
            XCTAssertTrue(stopped.text.contains("no more until they do"), stopped.text)
        }
        // The person writes in either project: they may go on.
        _ = await waitUntil(timeout: 15) { browser.phase == .ready && browser.queuedMessages.isEmpty }
        XCTAssertTrue(browser.send("Carry on", context: [], contextNames: nil))
        XCTAssertEqual(ProjectMessageGuard.exchanges(between: space.id, and: other.id), 0)
        let again = await projectCall(theirs, "message_thread", ["project": "Browser", "text": "one more"])
        XCTAssertFalse(again.isError, again.text)
        // Nor can one go round all the others for ever.
        ProjectMessageGuard.maxAcrossInAll = 1
        _ = try otherProject("Docs", controller)
        let elsewhere = await projectCall(theirs, "message_thread", ["project": "Docs", "text": "hello"])
        XCTAssertTrue(elsewhere.isError)
        XCTAssertTrue(elsewhere.text.contains("between “Website” and others"), elsewhere.text)
    }

    func testAMessageWakesACoordinatorAsleepSinceARestart() async throws {
        let rig = paneRig()
        let (controller, _, space, _) = try coordinatorProject("Browser")
        let other = try otherProject("Website", controller)
        let before = try await paneCoordinator(controller, other.id, message: "Look after the site")
        let key = before.projectKey
        // Aere quits and opens again: the site's coordinator is only its saved chat.
        controller.agentPaneController.close(animated: false)
        await ProjectChatStore.flush()
        ProjectChatStore.loadNow()
        ProjectSpaces.resetForTests()
        XCTAssertNil(ProjectSpaces.coordinator(in: other.id))
        let browser = try await paneCoordinator(controller, space.id, message: "Go")
        let mcp = try projectMCP(browser)

        // The person picked another agent for it since: it starts with that one when they open it, not with the old one.
        AereProjects.edit(other.id) { $0.coordinator = .codex }
        let changed = await projectCall(mcp, "message_thread", ["project": "Website", "text": "Update the page"])
        XCTAssertTrue(changed.isError)
        XCTAssertTrue(changed.text.contains("changed the agent"), changed.text)
        XCTAssertNil(ProjectSpaces.coordinator(in: other.id))
        AereProjects.edit(other.id) { $0.coordinator = .claude }

        // The window shows another profile: started there, it would browse with that one's logins. So it isn't started.
        let home = controller.currentSpace.id
        let (_, elsewhere) = try controller.workspace.createProfileWithSpace(name: "Work")
        controller.switchToSpace(elsewhere.id)
        XCTAssertNotEqual(controller.currentSpace.profileID, other.profileID)
        let wrongProfile = await projectCall(mcp, "message_thread", ["project": "Website", "text": "Update the page"])
        XCTAssertTrue(wrongProfile.isError)
        XCTAssertTrue(wrongProfile.text.contains("can't start from here now"), wrongProfile.text)
        XCTAssertNil(ProjectSpaces.coordinator(in: other.id))
        XCTAssertEqual(ProjectMessageGuard.exchanges(between: space.id, and: other.id), 0, "it counts for nothing")
        controller.switchToSpace(home)
        controller.openProjectPage(space.id)

        // Its agent can't start: the person reads it here, it sleeps again, and the same words may be sent again.
        rig.launcher.startErrorsByKind[.claude] = .launchFailed("no such program")
        let lost = await projectCall(mcp, "message_thread", ["project": "Website", "text": "Update the page"])
        XCTAssertFalse(lost.isError, lost.text)
        let isAsleep = await waitUntil(timeout: 8) { ProjectSpaces.coordinator(in: other.id) == nil }
        XCTAssertTrue(isAsleep)
        XCTAssertTrue(browser.entries.contains { if case .notice("The coordinator of “Website” couldn't start, so the message to it wasn't sent.", false) = $0.kind { true } else { false } })
        rig.launcher.startErrorsByKind[.claude] = nil

        let programs = rig.launcher.clients.count
        let sent = await projectCall(mcp, "message_thread", ["project": "Website", "text": "Update the page"])
        XCTAssertFalse(sent.isError, sent.text)
        XCTAssertTrue(sent.text.contains("was asleep and is starting"), sent.text)
        _ = await waitUntil(timeout: 8) {
            ProjectSpaces.coordinator(in: other.id).map { $0.phase == .ready && !self.said($0, from: "the coordinator of “Browser”").isEmpty } ?? false
        }
        let woken = try XCTUnwrap(ProjectSpaces.coordinator(in: other.id))
        XCTAssertEqual(woken.projectKey, key, "the same chat")
        XCTAssertEqual(said(woken, from: "the coordinator of “Browser”"), ["Update the page"])
        XCTAssertTrue(woken.entries.contains { if case .user(let text, _) = $0.kind { text == "Look after the site" } else { false } }, "its history shows")
        XCTAssertEqual(rig.launcher.clients.count, programs + 1)
        XCTAssertTrue(controller.agentPaneController.chat === browser, "the person's screen stays where it was")
    }
}
