import AereAgentKit
@testable import Aere_Browser
import AppKit
import XCTest

@MainActor
final class ProjectThreadTasksAndMenuUnitTests: AereUnitTestCase {
    func testTasksPillHidesWhenEmptyAndShowsProgress() {
        let pill = ProjectThreadTasksPill(frame: .zero)
        XCTAssertEqual(pill.accessibilityIdentifier(), "aere.thread.tasks.pill")
        XCTAssertTrue(pill.isHidden)

        let working = [
            AgentTaskItem(id: "1", title: "Audit rules", status: .completed),
            AgentTaskItem(id: "2", title: "Wire button", status: .inProgress),
            AgentTaskItem(id: "3", title: "Ship checklist", status: .pending),
        ]
        pill.update(tasks: working)
        XCTAssertFalse(pill.isHidden)
        XCTAssertEqual(pill.accessibilityValue() as? String, "Wire button, 1 of 3 tasks done")
        XCTAssertGreaterThan(pill.preferredWidth, ProjectThreadTasksPill.minWidth)

        let done = working.map { AgentTaskItem(id: $0.id, title: $0.title, status: .completed) }
        pill.update(tasks: done)
        XCTAssertEqual(pill.accessibilityValue() as? String, "All tasks done, 3 of 3 tasks done")

        pill.update(tasks: [])
        XCTAssertTrue(pill.isHidden)
    }

    func testTasksPopoverViewUpdatesInPlaceAndExposesAccessibleRowChildren() {
        let view = ProjectThreadTasksPopoverView(
            tasks: [
                AgentTaskItem(id: "1", title: "Step 1", status: .pending),
                AgentTaskItem(id: "2", title: "Step 2", status: .pending),
            ],
            threadTitle: "Join Aere Keyboard changes"
        )
        XCTAssertEqual(view.accessibilityIdentifier(), "aere.thread.tasks.popover")
        view.layoutSubtreeIfNeeded()
        let initialRows = (view.listView.accessibilityChildren() as? [NSAccessibilityElement]) ?? []
        XCTAssertEqual(initialRows.count, 2)
        XCTAssertEqual(initialRows[0].accessibilityIdentifier(), "aere.thread.tasks.row.0")
        XCTAssertEqual(initialRows[0].accessibilityLabel(), "Step 1")
        XCTAssertEqual(initialRows[0].accessibilityValue() as? String, "To do")

        // Live update while popover stays open
        view.update(tasks: [
            AgentTaskItem(id: "1", title: "Step 1", status: .completed),
            AgentTaskItem(id: "2", title: "Step 2", status: .inProgress),
        ], threadTitle: "Updated title")
        view.layoutSubtreeIfNeeded()
        XCTAssertEqual(view.threadTitle, "Updated title")
        let updatedRows = (view.listView.accessibilityChildren() as? [NSAccessibilityElement]) ?? []
        XCTAssertEqual(updatedRows.count, 2)
        XCTAssertEqual(updatedRows[0].accessibilityValue() as? String, "Done")
        XCTAssertEqual(updatedRows[1].accessibilityValue() as? String, "In progress")
    }

    func testRemoteInRowPreservesIsPinned() {
        var pinned = RemoteThread(id: UUID(), label: "t1", title: "Pinned", agent: "claude", agentName: "Claude Code")
        pinned.isPinned = true
        let row = RemoteIn.row(pinned, isSelected: false)
        XCTAssertTrue(row.isPinned)

        let unpinned = RemoteThread(id: UUID(), label: "t2", title: "Normal", agent: "codex", agentName: "Codex")
        XCTAssertFalse(RemoteIn.row(unpinned, isSelected: false).isPinned)
    }

    func testThreadBarWithNilKeyClearsExtrasWithoutGlobalFallback() {
        let bar = ProjectThreadBar(frame: NSRect(x: 0, y: 0, width: 480, height: ProjectThreadBar.height))
        bar.apply(.init(kind: .claude, title: "Old thread", threadID: "t1"))
        bar.setThreadKey(nil)
        XCTAssertTrue(bar.pinBadge.isHidden)
        XCTAssertTrue(bar.tasksPill.isHidden)
    }

    func testACPTaskTrackerPreservesIdentityIgnoresFailuresAndPreservesNativePlanFields() {
        var tracker = ACPTaskTracker()

        // 1. Native ACP plan preserves id and activeForm
        let planEntries = tracker.applyPlanUpdate([
            ["id": "native-1", "content": "Inspect code", "status": "in_progress", "activeForm": "Inspecting code"],
        ])
        XCTAssertEqual(planEntries.first?.id, "native-1")
        XCTAssertEqual(planEntries.first?.activeForm, "Inspecting code")
        XCTAssertEqual(tracker.tasks.first?.id, "native-1")
        XCTAssertEqual(tracker.tasks.first?.detail, "Inspecting code")

        // 2. TaskCreate starts with Claude metadata + friendly display title, completes without metadata
        let startCreate = AgentChatToolCall(id: "tc-1", title: "Create task", kind: "other", status: .inProgress,
                                            detail: #"{"subject":"Wire button","activeForm":"Wiring button"}"#)
        XCTAssertNil(tracker.applyToolUpdate(["_meta": ["claudeCode": ["toolName": "TaskCreate"]]], call: startCreate))
        XCTAssertEqual(tracker.tasks.count, 1, "incomplete TaskCreate must not add provisional row")

        let finishCreate = AgentChatToolCall(id: "tc-1", title: "Create task", kind: "other", status: .completed,
                                             detail: #"{"subject":"Wire button","activeForm":"Wiring button"}"#,
                                             output: "Task #7 created.")
        let afterCreate = tracker.applyToolUpdate([:], call: finishCreate)
        XCTAssertEqual(afterCreate?.last?.id, "7")
        XCTAssertEqual(afterCreate?.last?.detail, "Wiring button")

        // 3. Failed TaskUpdate never modifies existing checklist
        let startUpdate = AgentChatToolCall(id: "tc-2", title: "Update task", kind: "other", status: .inProgress,
                                            detail: #"{"taskId":"7","status":"completed"}"#)
        XCTAssertNil(tracker.applyToolUpdate(["_meta": ["claudeCode": ["toolName": "TaskUpdate"]]], call: startUpdate))
        let failUpdate = AgentChatToolCall(id: "tc-2", title: "Update task", kind: "other", status: .failed,
                                           detail: #"{"taskId":"7","status":"completed"}"#)
        XCTAssertNil(tracker.applyToolUpdate([:], call: failUpdate))
        XCTAssertEqual(tracker.tasks.last?.status, .pending)

        // 4. Subsequent ID-only completed TaskUpdate succeeds using preserved id "7"
        let okStart = AgentChatToolCall(id: "tc-3", title: "Update task", kind: "other", status: .inProgress,
                                        detail: #"{"taskId":"7","status":"completed"}"#)
        XCTAssertNil(tracker.applyToolUpdate(["_meta": ["claudeCode": ["toolName": "TaskUpdate"]]], call: okStart))
        let okFinish = AgentChatToolCall(id: "tc-3", title: "Update task", kind: "other", status: .completed,
                                         detail: #"{"taskId":"7","status":"completed"}"#)
        let afterComplete = tracker.applyToolUpdate([:], call: okFinish)
        XCTAssertEqual(afterComplete?.last?.status, .completed)

        // 5. Sticky helper call never mutates parent checklist
        var helperCall = AgentChatToolCall(id: "tc-h", title: "TodoWrite", kind: "other", status: .completed,
                                           detail: #"{"todos":[{"content":"Subagent only","status":"pending"}]}"#)
        helperCall.isByHelper = true
        XCTAssertNil(tracker.applyToolUpdate([:], call: helperCall))
        XCTAssertEqual(tracker.tasks.count, 2)
    }

    func testTasksPillHiddenStateTogglesCleanly() {
        let pill = ProjectThreadTasksPill(frame: NSRect(x: 0, y: 0, width: 160, height: ProjectThreadTasksPill.height))
        pill.update(tasks: [
            AgentTaskItem(id: "1", title: "Working task", status: .inProgress),
            AgentTaskItem(id: "2", title: "Next task", status: .pending),
        ])
        XCTAssertFalse(pill.isHidden)
        pill.isHidden = true
        XCTAssertTrue(pill.isHidden)
        pill.isHidden = false
        XCTAssertFalse(pill.isHidden)
    }

    func testACPTaskTrackerCachesBoundedLargeRawInputAcrossStatusOnlyCompletion() {
        var tracker = ACPTaskTracker()
        // 50 items × ~1,500 chars > 75 KiB, exceeding AgentChatToolCall's 64 KiB JSON limit.
        let longText = String(repeating: "x", count: 1_500)
        let todos: [[String: Any]] = (1...50).map { i in
            ["id": "t-\(i)", "content": "Item \(i) \(longText)", "status": i <= 10 ? "completed" : (i == 11 ? "in_progress" : "pending")]
        }
        let rawInput: [String: Any] = ["todos": todos]
        // Simulate merged tool card holding only a truncated 4 KiB invalid JSON prefix and nil `input`.
        let truncatedPrefix = #"{"todos":[{"id":"t-1","content":"Item 1 "# + String(repeating: "x", count: 4_050)
        let startCall = AgentChatToolCall(id: "big-1", title: "Update to-do list", kind: "other", status: .inProgress, detail: truncatedPrefix)
        XCTAssertNil(tracker.applyToolUpdate(["_meta": ["claudeCode": ["toolName": "TodoWrite"]], "rawInput": rawInput], call: startCall))
        XCTAssertTrue(tracker.tasks.isEmpty, "incomplete large TodoWrite must wait for completion")

        let finishCall = AgentChatToolCall(id: "big-1", title: "Update to-do list", kind: "other", status: .completed, detail: truncatedPrefix)
        let result = tracker.applyToolUpdate([:], call: finishCall)
        XCTAssertEqual(result?.count, 50, "must apply all 50 items from bounded cached rawInput despite truncated card JSON")
        XCTAssertEqual(result?.first?.title.count, AgentTaskItem.maxTitleCharacters)
        let progress = AgentTaskItem.progress(in: result ?? [])
        XCTAssertEqual(progress.done, 10)
        XCTAssertEqual(progress.total, 50)
        XCTAssertEqual(progress.current?.id, "t-11")
    }

    func testACPTaskTrackerCachePreservesTitleAliasesAndBoundsIDsAndStatus() {
        var tracker = ACPTaskTracker()
        // 1. Blank preferred field ("content": " ") must fall through to nonblank alias ("title": "Keep me")
        let aliasInput: [String: Any] = [
            "todos": [
                ["id": "1", "content": "   ", "title": "Keep me", "status": "pending"],
                // 2. Non-scalar object in id and oversized status string must be dropped/bounded
                ["id": ["nested": String(repeating: "z", count: 5_000)], "title": "Short title", "status": String(repeating: "s", count: 500)],
                // 3. Oversized scalar id must be deterministically bounded
                ["id": String(repeating: "a", count: 500), "title": "Long ID row", "status": "COMPLETED"],
            ],
        ]
        let start = AgentChatToolCall(id: "edge-1", title: "TodoWrite", kind: "other", status: .inProgress)
        XCTAssertNil(tracker.applyToolUpdate(["rawInput": aliasInput], call: start))
        let finish = AgentChatToolCall(id: "edge-1", title: "TodoWrite", kind: "other", status: .completed)
        let result = tracker.applyToolUpdate([:], call: finish)
        XCTAssertEqual(result?.count, 3)
        XCTAssertEqual(result?[0].title, "Keep me")
        XCTAssertEqual(result?[1].id, "todo-2", "non-scalar id object must not be cached")
        XCTAssertEqual(result?[1].status, .pending)
        XCTAssertLessThanOrEqual(result?[2].id.count ?? 999, AgentTaskItem.maxIDCharacters)
        XCTAssertEqual(result?[2].status, .completed)
    }

    func testACPTaskTrackerCachedAndDirectTaskUpdateNeverDiverge() {
        func seed() -> ACPTaskTracker {
            var t = ACPTaskTracker()
            _ = t.applyPlanUpdate([["id": "7", "content": "Ship it", "status": "completed"]])
            return t
        }

        // Repro 1: {"taskId":"7","status":" "} sets task 7 to pending in BOTH cached and direct completion paths.
        let blankStatus: [String: Any] = ["taskId": "7", "status": " "]
        var cached1 = seed()
        XCTAssertNil(cached1.applyToolUpdate(["_meta": ["claudeCode": ["toolName": "TaskUpdate"]], "rawInput": blankStatus],
                                             call: AgentChatToolCall(id: "u1", title: "Update task", kind: "other", status: .inProgress)))
        let res1Cached = cached1.applyToolUpdate([:], call: AgentChatToolCall(id: "u1", title: "Update task", kind: "other", status: .completed))

        var direct1 = seed()
        let res1Direct = direct1.applyToolUpdate(["_meta": ["claudeCode": ["toolName": "TaskUpdate"]], "rawInput": blankStatus],
                                                 call: AgentChatToolCall(id: "u1", title: "Update task", kind: "other", status: .completed))
        XCTAssertEqual(res1Cached?.first?.status, .pending)
        XCTAssertEqual(res1Cached, res1Direct)

        // Repro 2: {"taskId":" ","id":"7","status":"deleted"} must be ignored in BOTH cached and direct completion paths (no fallthrough delete!).
        let blankPriorityID: [String: Any] = ["taskId": " ", "id": "7", "status": "deleted"]
        var cached2 = seed()
        XCTAssertNil(cached2.applyToolUpdate(["_meta": ["claudeCode": ["toolName": "TaskUpdate"]], "rawInput": blankPriorityID],
                                             call: AgentChatToolCall(id: "u2", title: "Update task", kind: "other", status: .inProgress)))
        XCTAssertNil(cached2.applyToolUpdate([:], call: AgentChatToolCall(id: "u2", title: "Update task", kind: "other", status: .completed)))
        XCTAssertEqual(cached2.tasks.map(\.id), ["7"], "cached blank taskId must never fall through to id and delete task 7")

        var direct2 = seed()
        XCTAssertNil(direct2.applyToolUpdate(["_meta": ["claudeCode": ["toolName": "TaskUpdate"]], "rawInput": blankPriorityID],
                                             call: AgentChatToolCall(id: "u2", title: "Update task", kind: "other", status: .completed)))
        XCTAssertEqual(cached2.tasks, direct2.tasks)

        // Repro 3: A newer rejected rawInput must clear an older cached delete so status-only completion cannot execute it.
        var stale = seed()
        let validDelete: [String: Any] = ["taskId": "7", "status": "deleted"]
        XCTAssertNil(stale.applyToolUpdate(["_meta": ["claudeCode": ["toolName": "TaskUpdate"]], "rawInput": validDelete],
                                           call: AgentChatToolCall(id: "u3", title: "Update task", kind: "other", status: .inProgress)))
        XCTAssertNil(stale.applyToolUpdate(["rawInput": blankPriorityID],
                                           call: AgentChatToolCall(id: "u3", title: "Update task", kind: "other", status: .inProgress)))
        XCTAssertNil(stale.applyToolUpdate([:], call: AgentChatToolCall(id: "u3", title: "Update task", kind: "other", status: .completed)))
        XCTAssertEqual(stale.tasks.map(\.id), ["7"], "newer rejected rawInput must clear stale cached delete")

        // Repro 4: Unnamed task-shaped completed update falls back to shared canonicalToolName resolver.
        var unnamed = ACPTaskTracker()
        _ = unnamed.applyPlanUpdate([["id": "7", "content": "Ship it", "status": "pending"]])
        let unnamedDone = unnamed.applyToolUpdate(["rawInput": ["taskId": "7", "status": "completed"]],
                                                  call: AgentChatToolCall(id: "u4", title: "", kind: "other", status: .completed))
        XCTAssertEqual(unnamedDone?.first?.status, .completed)
    }

    func testFocusedHeaderMenuContainsOnlyApprovedItems() {
        let key = UUID()
        let tasks = [
            AgentTaskItem(id: "1", title: "One", status: .completed),
            AgentTaskItem(id: "2", title: "Two", status: .inProgress),
        ]
        let menu = ProjectThreadHeaderMenuBuilder.build(
            threadKey: key,
            title: "Join Aere Keyboard changes",
            threadID: "t78",
            tasks: tasks,
            onOpenTasks: {},
            onRename: {}
        )
        let ids = menu.items.compactMap { $0.identifier?.rawValue }
        XCTAssertTrue(ids.contains("aere.thread.menu.header"))
        XCTAssertTrue(ids.contains("aere.thread.menu.tasks"))
        XCTAssertTrue(ids.contains("aere.thread.menu.pin"))
        XCTAssertTrue(ids.contains("aere.thread.menu.copyID"))
        XCTAssertTrue(ids.contains("aere.thread.menu.rename"))
        XCTAssertTrue(ids.contains("aere.thread.menu.resolve"))

        let titles = menu.items.map { $0.title.lowercased() }
        XCTAssertFalse(titles.contains { $0.contains("reminder") }, "Add a reminder was declined by Sanskar")
        XCTAssertFalse(titles.contains { $0.contains("share") }, "Share link was declined by Sanskar")
    }

    func testFocusedHeaderMenuOmitsTasksWhenEmpty() {
        let menu = ProjectThreadHeaderMenuBuilder.build(
            threadKey: UUID(),
            title: "Quick fix",
            threadID: "t12",
            tasks: [],
            onOpenTasks: {},
            onRename: {}
        )
        let ids = menu.items.compactMap { $0.identifier?.rawValue }
        XCTAssertFalse(ids.contains("aere.thread.menu.tasks"))
        XCTAssertTrue(ids.contains("aere.thread.menu.pin"))
        XCTAssertTrue(ids.contains("aere.thread.menu.copyID"))
    }

    func testPinnedThreadsSortFirst() {
        let older = Date(timeIntervalSince1970: 1_000)
        let newer = Date(timeIntervalSince1970: 2_000)
        var pinned = ProjectThreadsModel.Row(
            id: .saved(UUID()), kind: .claude, threadID: "t1", name: "Pinned",
            agentName: "Claude Code", line: "", since: older, group: .idle, isSelected: false
        )
        pinned.isPinned = true
        let unpinned = ProjectThreadsModel.Row(
            id: .saved(UUID()), kind: .codex, threadID: "t2", name: "Newer",
            agentName: "Codex", line: "", since: newer, group: .idle, isSelected: false
        )
        XCTAssertTrue(ProjectThreadsModel.newestFirst(pinned, unpinned))
        XCTAssertFalse(ProjectThreadsModel.newestFirst(unpinned, pinned))
    }
}
