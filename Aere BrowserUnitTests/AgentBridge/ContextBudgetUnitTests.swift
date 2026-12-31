@testable import Aere_Browser
import Foundation
import XCTest

/// (Context budget, 2026-12-15) What Aere's project layer adds to a harness's prompt, checked without a harness:
///
/// - **Cache-stable bytes.** Everything Aere's MCP server sends is serialized with sorted keys, so the tool list a harness
///   puts at the front of its prompt is the same bytes on every launch (a Swift dictionary's order is seeded per
///   process), and one connection is offered one list for its whole life (`listChanged` is false).
/// - **Budgets.** Tool definitions, the server's instructions, the skill's always-loaded description and the
///   coordinator's thread notes stay under fixed token budgets (compact JSON bytes / 3.5, as `AgentMCPTools`).
/// - **Fixtures.** The exact `initialize` instructions and `tools/list` Aere sends to a plain chat, a coordinator and a
///   thread are kept in tools/context-budget/fixtures/. tools/context-budget/measure.mjs replays them to a real
///   harness to measure cache reads with and without Aere (docs/features/context-budget.md). When the text changes,
///   this test rewrites the fixture and fails once: review the diff and commit it.
@MainActor
final class ContextBudgetUnitTests: AereUnitTestCase {
    /// Token budgets (estimated: compact JSON bytes / 3.5). Raise one only on purpose, with the reason in the commit.
    enum Budget {
        // Measured on the Mac mini 2026-12-15 (after this change's trims), plus a little headroom. (2026-12-18) Raised from
        // 1,350 for `resolve_thread` (≈ 185): Sanskar asked for the coordinator to resolve threads, as in Claude Projects.
        // (2026-12-24) Raised from 1,550 for `message_thread`'s `project` (≈ 40): coordinators write to each other, as in
        // Claude Projects, without a tool of its own. (2026-12-29) Threads write to them too, within the same budget: theirs no
        // longer says what only a coordinator can do (`pass_on`).
        // Both raised by 125 for `project_setup` (≈ 123): Sanskar asked for agents to set up their own project. One tool for
        // tools, skills, instructions and models; what each takes is in its answers, not in every request.
        // Raised for `notify_person` (≈ 147) and `list_threads(models)` / `start_thread(model, effort)` (≈ 47 coord, ≈ 22 thread).
        static let coordinatorTools = 1_950
        static let threadTools = 1_175
        static let askTool = 300
        /// (Project memory, 2026-12-17) Raised from 250: the role now has one fixed sentence asking for `view /memories`
        /// (the index comes as a tool result instead of being put into a prompt). Raised to 310 after the Claude Code
        /// play-test: the sentence now names the tool against the harness's own memory files (tool search had hidden it).
        static let roleInstructions = 310
        /// (Play-test 2026-12-24) And for a coordinator one sentence (≈ 40) that names `message_thread` against the harness's own
        /// tools for other sessions: Claude Code took those for "ask the Website project's coordinator".
        static let coordinatorRole = 340
        /// (Project memory) The one `memory` tool both roles have.
        static let memoryTool = 300
        static let skillDescriptionCharacters = ProjectSkill.maxDescriptionCharacters
        /// A batch of six thread notes with the longest outcomes.
        static let noteBatch = 800
        /// (2026-12-29) What a batch says on top while many other threads work.
        static let noteWhileOthersWork = 90
        /// (2026-12-17, lean agent tools PR 2) The two listed browser tools plus the base instructions (was ≈ 1,800 for
        /// the 21 tools alone).
        static let browserTools = 650
        static let otherMac = 70
        static let chatShows = 65
        /// (Chat memory, 2026-12-25) One line for every chat outside projects while "Remember across chats" is on, and one for
        /// a chat that carries on from another, with its tool.
        static let chatMemoryRole = 65
        static let earlierChatRole = 65
        static let earlierChatTool = 200
        /// (2026-12-29) `message_thread` for a chat outside projects, in a profile that has projects.
        static let outsideMessage = 150
        /// (Play-test 2026-12-29) And its line in the instructions, for agents that load tools only when they think of them. A
        /// thread's role has one like it, within `roleInstructions`.
        static let outsideRole = 65
    }

    /// JSON's estimate; text by its UTF-8 bytes / 3.5 (JSONSerialization refuses a bare string).
    private func tokens(_ object: Any) -> Int {
        if let text = object as? String { return Int((Double(text.utf8.count) / 3.5).rounded(.up)) }
        return AgentMCPTools.estimatedTokens(object).tokens
    }

    private func projectTools(_ names: [String], coordinator: Bool = false) -> [[String: Any]] {
        names.map { ProjectMCPTools.definition($0, forCoordinator: coordinator) }
    }

    /// What a project chat is offered (`ProjectMCPTools.names(for:)`): its role's tools, then memory, then ask_person
    /// for agents without their own question tool.
    private var coordinatorNames: [String] { ProjectMCPTools.coordinatorTools + [ProjectMemoryTool.name] }
    private func threadNames(ask: Bool) -> [String] {
        ProjectMCPTools.threadTools + [ProjectMemoryTool.name] + (ask ? [ProjectMCPTools.askTool] : [])
    }

    /// The artifact tools every Agent pane chat gets; a thread also has its status line.
    private func artifactTools(thread: Bool = false) -> [[String: Any]] {
        (ArtifactMCPTools.artifactTools + (thread ? [ArtifactMCPTools.statusTool] : [])).map(ArtifactMCPTools.definition)
    }

    /// What a chat outside projects is offered, as Aere is set up at first (memory on, plus `notify_person`).
    private var plainTools: [[String: Any]] {
        AgentMCPTools.definitions() + [ChatMemory.definition(), ProjectMCPTools.definition(ProjectMCPTools.notifyTool)] + artifactTools()
    }

    /// The JSON a line carries, written again with sorted keys and no other change.
    private func canonical(_ data: Data) throws -> Data {
        let object = try JSONSerialization.jsonObject(with: data)
        return try JSONSerialization.data(withJSONObject: object, options: [.withoutEscapingSlashes, .sortedKeys])
    }

    func testWireBytesAreSortedAndTheSameEveryTime() throws {
        let roles: [(String, [[String: Any]])] = [
            ("plain", plainTools),
            ("coordinator", AgentMCPTools.definitions() + projectTools(coordinatorNames, coordinator: true) + artifactTools()),
            ("thread", AgentMCPTools.definitions() + projectTools(threadNames(ask: true)) + artifactTools(thread: true)),
        ]
        for (role, tools) in roles {
            let message: [String: Any] = ["jsonrpc": "2.0", "id": 1, "result": ["tools": tools]]
            var line = AgentBridgeWire.line(message)
            if line.last == 0x0A { line.removeLast() }
            XCTAssertEqual(line, try canonical(line), "\(role): keys go out sorted, so every launch sends the same bytes")
            // Built again from scratch (new dictionaries): the same bytes.
            let again: [String: Any] = ["jsonrpc": "2.0", "id": 1, "result": ["tools": role == "plain" ? plainTools : AgentMCPTools.definitions()
                + (projectTools(role == "coordinator" ? coordinatorNames : threadNames(ask: true),
                                                     coordinator: role == "coordinator"))
                + artifactTools(thread: role == "thread")]]
            var second = AgentBridgeWire.line(again)
            if second.last == 0x0A { second.removeLast() }
            XCTAssertEqual(line, second, role)
        }
    }

    func testOneConnectionIsOfferedOneToolList() async throws {
        var lines: [Data] = []
        let server = AgentMCPServer(send: { make in lines.append(make()) }, close: {})
        for id in 1...3 { server.receive(Data(#"{"jsonrpc":"2.0","id":\#(id),"method":"tools/list"}"#.utf8)) }
        _ = await waitUntil(timeout: 2) { lines.count == 3 }
        XCTAssertEqual(lines.count, 3)
        XCTAssertEqual(server.toolListCount, 3)
        let results = try lines.map { line -> Data in
            let object = try XCTUnwrap(JSONSerialization.jsonObject(with: line) as? [String: Any])
            return try JSONSerialization.data(withJSONObject: try XCTUnwrap(object["result"]), options: [.sortedKeys])
        }
        XCTAssertEqual(Set(results).count, 1, "the same tools, byte for byte, every time")
    }

    func testProjectLayerStaysWithinBudget() {
        let coordinator = tokens(projectTools(ProjectMCPTools.coordinatorTools, coordinator: true))
        let thread = tokens(projectTools(ProjectMCPTools.threadTools))
        let ask = tokens(projectTools([ProjectMCPTools.askTool]))
        let memory = tokens(projectTools([ProjectMemoryTool.name]))
        print("AGENT-METRIC context.tools memory=\(memory)")
        XCTAssertLessThanOrEqual(memory, Budget.memoryTool)
        let browser = tokens(AgentMCPTools.definitions())
        print("AGENT-METRIC context.tools artifacts=\(tokens(artifactTools())) threadArtifacts=\(tokens(artifactTools(thread: true)))")
        let coordinatorRole = tokens(ProjectMCPTools.coordinatorRole)
        let threadRole = tokens(ProjectMCPTools.threadRole)
        print("AGENT-METRIC context.tools browser=\(browser) coordinator=\(coordinator) thread=\(thread) ask=\(ask)")
        print("AGENT-METRIC context.role coordinator=\(coordinatorRole) thread=\(threadRole) base=\(tokens(AgentMCPServer.instructions))")
        XCTAssertLessThanOrEqual(browser + tokens(AgentMCPServer.instructions), Budget.browserTools)
        // (Media in chats, 2026-12-25) One line for every chat of Aere's own.
        XCTAssertLessThanOrEqual(tokens(AgentMCPServer.chatShows), Budget.chatShows)
        // (2026-12-25) The memory of chats outside projects, and what a chat after a switch of agent has on top.
        let chatMemory = tokens([ChatMemory.definition()]), memoryRole = tokens(ChatMemory.role)
        let earlier = tokens([EarlierChatTool.definition()]), earlierRole = tokens(EarlierChatTool.role)
        print("AGENT-METRIC context.tools chatMemory=\(chatMemory) role=\(memoryRole) earlierChat=\(earlier) role=\(earlierRole)")
        XCTAssertLessThanOrEqual(chatMemory, Budget.memoryTool)
        XCTAssertLessThanOrEqual(memoryRole, Budget.chatMemoryRole)
        XCTAssertLessThanOrEqual(earlier, Budget.earlierChatTool)
        XCTAssertLessThanOrEqual(earlierRole, Budget.earlierChatRole)
        let outside = tokens([ProjectMCPTools.outsideDefinition])
        let outsideRole = tokens(ProjectMCPTools.outsideLine)
        print("AGENT-METRIC context.tools outsideMessage=\(outside) role=\(outsideRole)")
        XCTAssertLessThanOrEqual(outside, Budget.outsideMessage)
        XCTAssertLessThanOrEqual(outsideRole, Budget.outsideRole)
        // Each of the three says once that message_thread reaches the person's other projects.
        XCTAssertTrue(ProjectMCPTools.threadRole.contains(ProjectMCPTools.otherProjectsRole))
        XCTAssertTrue(ProjectMCPTools.coordinatorRole.contains("write to it with message_thread's project"))
        // (Your Machines) A project's chat where another Mac was let in.
        let withOtherMac = tokens(AgentMCPTools.definitions(otherMacs: ["MacBook Pro"])) - browser
        print("AGENT-METRIC context.tools otherMac=\(withOtherMac)")
        XCTAssertGreaterThan(withOtherMac, 0)
        XCTAssertLessThanOrEqual(withOtherMac, Budget.otherMac)
        XCTAssertLessThanOrEqual(coordinator, Budget.coordinatorTools)
        XCTAssertLessThanOrEqual(thread, Budget.threadTools)
        XCTAssertLessThanOrEqual(ask, Budget.askTool)
        XCTAssertLessThanOrEqual(coordinatorRole, Budget.coordinatorRole)
        XCTAssertLessThanOrEqual(threadRole, Budget.roleInstructions)

        // The routing rule is said once per tool list (message_thread, which both roles have), not in every description.
        for (names, isCoordinator) in [(ProjectMCPTools.coordinatorTools, true), (ProjectMCPTools.threadTools, false)] {
            let descriptions = projectTools(names, coordinator: isCoordinator).compactMap { $0["description"] as? String }
            XCTAssertEqual(descriptions.filter { $0.contains(ProjectMCPTools.routing) }.count, 1, "\(names)")
            // How to write to another project, once. What only a coordinator can do isn't in a thread's list.
            XCTAssertEqual(descriptions.filter { $0.contains(ProjectMCPTools.otherProjects) }.count, 1, "\(names)")
            XCTAssertEqual(descriptions.contains { $0.contains("pass_on") }, isCoordinator, "\(names)")
        }

        // The skill's description is loaded in every session of that agent, in Aere or not.
        let frontmatter = ProjectSkill.text.components(separatedBy: "\n---\n").first ?? ""
        let description = frontmatter.components(separatedBy: "\n").first { $0.hasPrefix("description: ") } ?? ""
        print("AGENT-METRIC context.skill description=\(description.count) body=\(ProjectSkill.text.count)")
        XCTAssertFalse(description.isEmpty)
        XCTAssertLessThanOrEqual(description.count - "description: ".count, Budget.skillDescriptionCharacters)
        // (2026-12-26) And its body in every coordinator and thread: it had doubled in ten days with nothing to stop it.
        XCTAssertLessThanOrEqual(ProjectSkill.text.count, ProjectSkill.maxCharacters)

        // A full batch of thread notes (the coordinator's extra turn) stays small: details come from read_thread.
        let long = String(repeating: "word ", count: 400)
        let lines = (1...ProjectInbox.maxNotesWithoutPerson).map {
            ProjectInbox.noteLine(thread: "t\($0) · A thread with a fairly long title for its work", agent: "Claude Code",
                                  what: "reported", waits: $0 == 1, outcome: long)
        }
        let batch = tokens(ProjectInbox.noteMessage(lines))
        print("AGENT-METRIC context.notes six=\(batch)")
        XCTAssertLessThanOrEqual(batch, Budget.noteBatch)
        let words = ProjectInbox.tellNow(atWork: (10...59).map { "t\($0)" }, owes: false, isUrgent: false, hasProblem: false, isDue: false).words
        let more = tokens(ProjectInbox.noteMessage(lines, now: words)) - batch
        print("AGENT-METRIC context.notes whileOthersWork=\(more)")
        XCTAssertLessThanOrEqual(more, Budget.noteWhileOthersWork)
    }

    /// The fixtures tools/context-budget/measure.mjs replays: exactly what Aere sends, so the live measurement can't
    /// drift from the app.
    func testFixturesMatchWhatAereSends() throws {
        let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("tools/context-budget/fixtures", isDirectory: true)
        let base = AgentMCPServer.instructions
        let fixtures: [(String, String, [[String: Any]])] = [
            ("plain", ChatMemory.role + "\n\n" + AgentMCPServer.chatShows + "\n\n" + base, plainTools),
            // Claude Code has its own question tool, so no ask_person (`ProjectMCPTools.hasOwnQuestionTool`).
            ("coordinator", ProjectMCPTools.coordinatorRole + "\n\n" + base + "\n\n" + AgentMCPServer.chatShows,
             AgentMCPTools.definitions() + projectTools(coordinatorNames, coordinator: true) + artifactTools()),
            ("thread", ProjectMCPTools.threadRole + "\n\n" + base + "\n\n" + AgentMCPServer.chatShows,
             AgentMCPTools.definitions() + projectTools(threadNames(ask: false)) + artifactTools(thread: true)),
        ]
        let note = ProjectInbox.noteMessage([
            ProjectInbox.noteLine(thread: "t1 · Check store A", agent: "Claude Code", what: "reported", waits: false,
                                  outcome: "Store A has a board game night on Friday at 7 PM; details in the thread."),
            ProjectInbox.noteLine(thread: "t2 · Check store B", agent: "Claude Code", what: "finished its turn without a report",
                                  waits: false, outcome: "Store B lists no events this week."),
        ]).replacingOccurrences(of: #"nonce="[0-9a-f]+""#, with: #"nonce="0000000000000000""#, options: .regularExpression)
        var stale: [String] = []
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for (name, instructions, tools) in fixtures {
            let object: [String: Any] = ["instructions": instructions, "tools": tools, "note": note]
            var data = try JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
            data.append(0x0A)
            let file = folder.appendingPathComponent("\(name).json")
            if (try? Data(contentsOf: file)) != data {
                try data.write(to: file)
                stale.append(name)
            }
        }
        XCTAssertTrue(stale.isEmpty, "Rewrote tools/context-budget/fixtures/\(stale.joined(separator: ", ")).json: what Aere "
                      + "sends changed. Review the diff, commit it, and re-run tools/context-budget/measure.mjs.")
    }
}
