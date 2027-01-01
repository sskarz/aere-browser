@testable import AereAgentKit
import Foundation
import XCTest

final class AgentTaskItemsUnitTests: XCTestCase {
    func testClaudeTodoWriteNormalization() {
        let input: [String: Any] = [
            "todos": [
                ["content": "Read rules", "status": "completed", "activeForm": "Reading rules"],
                ["content": "Wire button", "status": "in_progress", "activeForm": "Wiring button"],
                ["content": "Run tests", "status": "pending"],
            ],
        ]
        let items = AgentTaskItem.normalize(toolName: "TodoWrite", rawInput: input)
        XCTAssertEqual(items?.count, 3)
        XCTAssertEqual(items?[0].status, .completed)
        XCTAssertEqual(items?[1].title, "Wire button")
        XCTAssertEqual(items?[1].status, .inProgress)
        XCTAssertEqual(items?[1].detail, "Wiring button")
        XCTAssertEqual(items?[2].status, .pending)

        let progress = AgentTaskItem.progress(in: items ?? [])
        XCTAssertEqual(progress.done, 1)
        XCTAssertEqual(progress.total, 3)
        XCTAssertEqual(progress.countText, "1/3")
        XCTAssertEqual(progress.menuSubtitle, "1 of 3 tasks done")
        XCTAssertEqual(progress.current?.title, "Wire button")
        XCTAssertFalse(progress.isComplete)
    }

    func testClaudeTaskCreateAndTaskUpdateLifecycle() {
        let created = AgentTaskItem.normalize(
            toolName: "TaskCreate",
            rawInput: ["subject": "Audit privacy answers", "activeForm": "Auditing privacy"],
            output: "Task #3 created successfully.",
            existing: []
        )
        XCTAssertEqual(created, [AgentTaskItem(id: "3", title: "Audit privacy answers", status: .pending, detail: "Auditing privacy")])

        let createdJSON = AgentTaskItem.normalize(
            toolName: "TaskCreate",
            rawInput: ["title": "Ship release checklist"],
            output: #"{"id":"4","status":"pending"}"#,
            existing: created ?? []
        )
        XCTAssertEqual(createdJSON?.count, 2)
        XCTAssertEqual(createdJSON?[1].id, "4")

        let inProgress = AgentTaskItem.normalize(
            toolName: "TaskUpdate",
            rawInput: ["taskId": "3", "status": "in_progress"],
            existing: createdJSON ?? []
        )
        XCTAssertEqual(inProgress?[0].status, .inProgress)

        let completed = AgentTaskItem.normalize(
            toolName: "TaskUpdate",
            rawInput: ["taskId": "3", "status": "completed"],
            existing: inProgress ?? []
        )
        XCTAssertEqual(completed?[0].status, .completed)

        let deleted = AgentTaskItem.normalize(
            toolName: "TaskUpdate",
            rawInput: ["taskId": "4", "status": "deleted"],
            existing: completed ?? []
        )
        XCTAssertEqual(deleted?.count, 1)
        XCTAssertEqual(deleted?[0].id, "3")
    }

    func testCodexUpdatePlanNormalization() {
        let input: [String: Any] = [
            "plan": [
                ["step": "Inspect diff", "status": "completed"],
                ["step": "Patch parser", "status": "inProgress"],
                ["step": "Verify tests", "status": "pending"],
            ],
        ]
        let items = AgentTaskItem.normalize(toolName: "update_plan", rawInput: input)
        XCTAssertEqual(items?.map(\.title), ["Inspect diff", "Patch parser", "Verify tests"])
        XCTAssertEqual(items?.map(\.status), [.completed, .inProgress, .pending])
    }

    func testAntigravityUpdateStepsNormalization() {
        let input: [String: Any] = [
            "steps": [
                ["title": "Read mockup", "status": "done"],
                ["title": "Skip old step", "status": "skipped"],
                ["title": "Build hairline pill", "status": "in_progress"],
                ["title": "Add unit tests", "status": "pending"],
            ],
        ]
        let items = AgentTaskItem.normalize(toolName: "default_api:update_steps", rawInput: input)
        XCTAssertEqual(items?.count, 4)
        XCTAssertEqual(items?.map(\.status), [.completed, .completed, .inProgress, .pending])
        let progress = AgentTaskItem.progress(in: items ?? [])
        XCTAssertEqual(progress.countText, "2/4")
        XCTAssertEqual(progress.current?.title, "Build hairline pill")
    }

    func testOpenCodeTodoWriteDropsCancelled() {
        let input: [String: Any] = [
            "todos": [
                ["id": "a", "content": "Fetch spec", "status": "completed"],
                ["id": "b", "content": "Abandoned idea", "status": "cancelled"],
                ["id": "c", "content": "Write UI", "status": "completed"],
            ],
        ]
        let items = AgentTaskItem.normalize(toolName: "todowrite", rawInput: input)
        XCTAssertEqual(items?.map(\.id), ["a", "c"])
        let progress = AgentTaskItem.progress(in: items ?? [])
        XCTAssertTrue(progress.isComplete)
        XCTAssertEqual(progress.countText, "2/2")
    }

    func testUnrelatedToolReturnsNil() {
        XCTAssertNil(AgentTaskItem.normalize(toolName: "read_file", rawInput: ["Path": "/tmp/a.swift"]))
        XCTAssertNil(AgentTaskItem.normalize(toolName: "run_command", rawInput: ["CommandLine": "ls"]))
        // Explicit unrelated tool name with task-shaped keys must never hijack the checklist.
        XCTAssertNil(AgentTaskItem.normalize(toolName: "describe_plan", rawInput: ["plan": [["step": "Fake", "status": "pending"]]]))
        XCTAssertNil(AgentTaskItem.normalize(toolName: "custom_steps", rawInput: ["steps": [["title": "Fake", "status": "done"]]]))
    }

    func testLongIDsDisambiguateDuplicateIDsUniquifyAndProvisionalNamespaceIsSeparate() {
        let prefix = String(repeating: "a", count: 70)
        let id1 = AgentTaskItem.boundedID(prefix + "1")
        let id2 = AgentTaskItem.boundedID(prefix + "2")
        XCTAssertLessThanOrEqual(id1.count, AgentTaskItem.maxIDCharacters)
        XCTAssertLessThanOrEqual(id2.count, AgentTaskItem.maxIDCharacters)
        XCTAssertNotEqual(id1, id2)

        let dupes = AgentTaskItem.normalize(toolName: "todowrite", rawInput: [
            "todos": [
                ["id": "same", "content": "First", "status": "pending"],
                ["id": "same", "content": "Second", "status": "completed"],
            ],
        ])
        XCTAssertEqual(dupes?.map(\.id), ["same", "same-2"])

        let createdNoID = AgentTaskItem.normalize(toolName: "TaskCreate", rawInput: ["subject": "Temp task"], output: nil, existing: [
            AgentTaskItem(id: "1", title: "Real task", status: .pending),
        ])
        XCTAssertEqual(createdNoID?.count, 2)
        XCTAssertEqual(createdNoID?[1].id, "tmp-1")
    }

    func testRemoteProjectsTakesPinsOptionalDecoding() throws {
        let oldJSON = #"{"projects":[]}"#
        let old = try JSONDecoder().decode(RemoteProjects.self, from: Data(oldJSON.utf8))
        XCTAssertFalse(old.capabilities.contains(.takesPins))

        let modern = RemoteProjects([], capabilities: [.takesEdits, .takesPins])
        let decoded = try JSONDecoder().decode(RemoteProjects.self, from: JSONEncoder().encode(modern))
        XCTAssertTrue(decoded.capabilities.contains(.takesPins))
    }

    func testRemoteStepsRoundTripAndProgress() {
        let original = [
            AgentTaskItem(id: "1", title: "Step one", status: .completed),
            AgentTaskItem(id: "2", title: "Step two", status: .inProgress),
            AgentTaskItem(id: "3", title: "Step three", status: .pending),
        ]
        let steps = AgentTaskItem.toRemoteSteps(original)
        XCTAssertEqual(steps?.count, 3)
        XCTAssertEqual(steps?[0].state, RemoteStep.done)
        XCTAssertEqual(steps?[1].state, RemoteStep.now)
        XCTAssertNil(steps?[2].state)

        let restored = AgentTaskItem.fromRemoteSteps(steps ?? [])
        XCTAssertEqual(restored.map(\.title), original.map(\.title))
        XCTAssertEqual(restored.map(\.status), original.map(\.status))
    }

    func testWireRoundTripAndOlderHostOptionalDecoding() throws {
        // Round-trip with tasks, isPinned, and RemoteChatEdit.pin
        var state = RemoteChatState(title: "Thread", agent: "claude", agentName: "Claude Code")
        state.tasks = [
            AgentTaskItem(id: "1", title: "Done task", status: .completed),
            AgentTaskItem(id: "2", title: "Active task", status: .inProgress),
        ]
        let encodedState = try JSONEncoder().encode(state)
        let decodedState = try JSONDecoder().decode(RemoteChatState.self, from: encodedState)
        XCTAssertEqual(decodedState.tasks, state.tasks)

        var thread = RemoteThread(id: UUID(), label: "t78", title: "Fix export", agent: "claude", agentName: "Claude Code")
        thread.isPinned = true
        let decodedThread = try JSONDecoder().decode(RemoteThread.self, from: JSONEncoder().encode(thread))
        XCTAssertEqual(decodedThread.isPinned, true)

        let edit = RemoteChatEdit.pin(true)
        let decodedEdit = try JSONDecoder().decode(RemoteChatEdit.self, from: JSONEncoder().encode(edit))
        XCTAssertEqual(decodedEdit, .pin(true))

        // Older host payload omitting `tasks` and `isPinned` decodes cleanly
        let legacyStateJSON = #"{"title":"Old","agent":"claude","agentName":"Claude","isCoordinator":false,"status":"ready","line":"","waiting":[],"asksMore":0}"#
        let legacyState = try JSONDecoder().decode(RemoteChatState.self, from: Data(legacyStateJSON.utf8))
        XCTAssertNil(legacyState.tasks)

        let legacyThreadJSON = #"{"id":"\#(UUID().uuidString)","label":"t5","title":"Legacy","agent":"claude","agentName":"Claude","group":"idle","line":""}"#
        let legacyThread = try JSONDecoder().decode(RemoteThread.self, from: Data(legacyThreadJSON.utf8))
        XCTAssertNil(legacyThread.isPinned)
    }
}
