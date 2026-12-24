@testable import Aere_Browser
import AereAgentKit
import AppKit
import Foundation
import XCTest

/// (2026-12-24) Coordinators writing to each other: `message_thread` with `project` instead of `thread`. What arrives (an
/// agent's message, never the person's), who may (coordinators, within a profile), waking a coordinator that is asleep,
/// and the limit that ends a back and forth. Fake agents behind the chats (they echo what they're sent).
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

        // Its tool list says how; a thread's doesn't.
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
        XCTAssertEqual(takes(forThread), ["thread", "text", "pass_on"])
        XCTAssertFalse((forThread["description"] as? String ?? "").contains("project's name"))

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
        let source = AgentPaneChat.otherCoordinatorSource("Browser", mayAnswer: true)
        ProjectAnswers.isAllowed = false
        XCTAssertTrue(site.deliver("Which size?", from: source))
        _ = await waitUntil(timeout: 8) { echoed("Which size?") != nil && site.phase == .ready }
        XCTAssertFalse(try XCTUnwrap(echoed("Which size?")).contains(ProjectAnswers.permission))
        XCTAssertTrue(try XCTUnwrap(echoed("Which font?")).contains(ProjectAnswers.permission), "an earlier one stays as it was sent")

        // (Review) Turned off while a message waits for its resting agent and then for a slot: the agent never hears it.
        ProjectAnswers.isAllowed = true
        let slots = AgentRunSlots.shared.chosenLimit
        AgentRunSlots.shared.chosenLimit = 1
        defer { AgentRunSlots.shared.chosenLimit = slots }
        XCTAssertTrue(browser.send("[slow] Hold the slot", context: [], contextNames: nil))
        _ = await waitUntil(timeout: 8) { browser.phase == .running }
        XCTAssertTrue(site.rest())
        let third = await projectCall(mcp, "message_thread", ["project": "Website", "text": "Which logo?"])
        XCTAssertFalse(third.isError, third.text)
        _ = await waitUntil(timeout: 8) { site.phase == .waiting }
        XCTAssertEqual(site.phase, .waiting)
        func sender(of question: String) -> String? {
            site.entries.last { if case .user(let text, _) = $0.kind { text == question } else { false } }?.from
        }
        XCTAssertEqual(sender(of: "Which logo?"), AgentPaneChat.otherCoordinatorSource("Browser", mayAnswer: true))
        ProjectAnswers.isAllowed = false
        browser.cancel()
        _ = await waitUntil(timeout: 8) { echoed("Which logo?") != nil && site.phase == .ready }
        XCTAssertFalse(try XCTUnwrap(echoed("Which logo?")).contains(ProjectAnswers.permission))
        XCTAssertEqual(sender(of: "Which logo?"), AgentPaneChat.otherCoordinatorSource("Browser"), "its bubble says what was sent")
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
        await refused(["project": "Website", "text": "hello"], "has no coordinator chat yet")
        XCTAssertNil(ProjectSpaces.coordinator(in: site.id), "another agent doesn't start one")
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
        AereProjects.edit(site.id) { $0.isArchived = true }
        await refused(["project": "Website", "text": "hello"], "has no coordinator chat yet")  // (the other "website")
        // Nor does an archived one write to others.
        AereProjects.edit(space.id) { $0.isArchived = true }
        await refused(["project": "Website", "text": "hello"], "Your project is archived")
        AereProjects.edit(space.id) { $0.isArchived = false }

        // A thread can't, even when it tries.
        let started = await projectCall(mcp, "start_thread", ["pass_on": "none", "agent": "claude", "task": "Notes"])
        XCTAssertFalse(started.isError, started.text)
        _ = await waitUntil(timeout: 8) { ProjectSpaces.threads(in: space.id).first?.phase == .ready }
        let thread = try projectMCP(try XCTUnwrap(ProjectSpaces.threads(in: space.id).first))
        let tried = await projectCall(thread, "message_thread", ["project": "Website", "text": "hello"])
        XCTAssertTrue(tried.isError)
        XCTAssertTrue(tried.text.contains("Only the coordinator"), tried.text)
    }

    func testTwoCoordinatorsCantGoOnForEver() async throws {
        _ = paneRig()
        let (controller, _, space, _) = try coordinatorProject("Browser")
        let other = try otherProject("Website", controller)
        let site = try await paneCoordinator(controller, other.id, message: "Look after the site")
        let browser = try await paneCoordinator(controller, space.id, message: "Go")
        let mine = try projectMCP(browser), theirs = try projectMCP(site)
        ProjectMessageGuard.perMinute = 100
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
