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

    func testTasksPopoverViewHasAccessibilityID() {
        let view = ProjectThreadTasksPopoverView(
            tasks: [
                AgentTaskItem(id: "1", title: "Step 1", status: .completed),
                AgentTaskItem(id: "2", title: "Step 2", status: .inProgress),
            ],
            threadTitle: "Join Aere Keyboard changes"
        )
        XCTAssertEqual(view.accessibilityIdentifier(), "aere.thread.tasks.popover")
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
