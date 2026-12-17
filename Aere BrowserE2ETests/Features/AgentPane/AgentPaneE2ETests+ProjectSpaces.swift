@testable import Aere_Browser
import AereAgentKit
import AppKit
import Foundation
import XCTest

/// (Project Spaces, step 2, 2026-12-13) A Space with a folder is a project: chats started there are its threads (in the
/// folder, or their own copy of a git project), the sidebar's project section shows them with their state and the tabs
/// their agents opened, "Needs you" lists what waits for the person, "@agent" in the Command Bar starts one, a project
/// can be muted. Also step 1's follow-ups: a chat waiting on a permission frees its run slot, and copies left behind by
/// a quit are swept at launch.
extension AgentPaneE2ETests {
    // MARK: Making a project

    func testANewProjectListsItsThreadsOnTheAgentsSide() async throws {
        let rig = paneRig()
        addTeardownBlock { MainActor.assumeIsolated { ProjectSpaces.resetForTests() } }
        let folder = try makePlainFolder("notes-site")
        let (controller, window) = try paneWindow()
        let space = controller.currentSpace
        paneMakeProject(controller, space.id, folder: folder)
        window.layoutIfNeeded()
        let section = controller.rootView.sidebar.projectSection
        XCTAssertFalse(section.isHidden, "the Agents side shows the projects")
        XCTAssertEqual(section.model?.name, "notes-site")
        XCTAssertEqual(section.openProjectRow?.title, "notes-site")
        XCTAssertTrue(driver.findView(identifier: "aere.project.empty", in: window)?.isHiddenOrHasHiddenAncestor ?? true,
                      "(PR 97 review) the threads panel says how to start one")

        // A chat started here is a thread of the project, working right in the (plain) folder.
        controller.agentPaneController.threadBoxRequested = true  // (PR 4) the page is the coordinator; + asks for a thread
        let client = try await paneOpenChat(rig, in: controller, window: window)
        let chat = try XCTUnwrap(controller.agentPaneController.chat)
        XCTAssertEqual(chat.projectSpaceID, space.id)
        XCTAssertEqual(chat.workplace, .sameFolder(folder))
        XCTAssertEqual(rig.launcher.folders.last, .some(folder))
        try await paneSend("Fix the export button", controller: controller, window: window)
        _ = await paneWaitTurn(controller)
        // (PR 97 review) Threads live in the threads panel beside the project's chat, not in the sidebar.
        _ = await waitUntil(timeout: 2) { section.model?.threads.count == 1 }
        window.layoutIfNeeded()
        XCTAssertNil(driver.findView(identifier: "aere.project.thread.0", in: window), "no thread rows in the sidebar")
        let row = try XCTUnwrap(ProjectThreadsModel.build(for: space.id, shown: nil).rows.first)
        XCTAssertEqual(row.title, "t1 · Fix the export button")
        XCTAssertEqual(row.group, .idle)
        XCTAssertFalse(client.closed)
        await paneSnapshot(window, "project-space-sidebar-light")
        await paneSnapshot(window, "project-space-sidebar-dark")

        // Opening the thread shows it in the panel, beside the project's coordinator (after the pane was put away).
        controller.agentPaneController.putAway(animated: false)
        XCTAssertFalse(controller.agentPaneController.isOpen)
        controller.openThreadsPanelRow(row.id)
        _ = await waitUntil(timeout: 3) { controller.agentPaneController.isOpen }
        XCTAssertTrue(controller.agentPaneController.panelThread === chat)
        XCTAssertTrue(controller.agentPaneController.chat?.isCoordinator ?? false, "the chat side is the coordinator's")

        // The project is remembered (schema v31).
        let store = try XCTUnwrap(controller.workspace.store)
        let stored = await store.projects()
        XCTAssertEqual(stored.first { $0.id == space.id }?.name, "notes-site")

        // Archived: the project leaves the list; the thread goes on.
        controller.archiveProject(space.id)
        _ = await waitUntil(timeout: 2) { section.model?.projects.contains { $0.id == space.id } == false }
        // (2026-12-16) Its page is what is on screen here, so it stays to read, as archived.
        XCTAssertEqual(controller.openProject?.isArchived, true)
        XCTAssertTrue(controller.agentPaneController.chats.contains { $0 === chat })
    }

    /// (Play-test, 2026-12-13) The picker on screen follows the window's Space and its project: it used to keep the last
    /// Space's folder until the pane was reopened (the chat still started in the right place, under the wrong label).
    func testWorkInFollowsTheSpaceAndItsProject() async throws {
        _ = paneRig()
        addTeardownBlock { MainActor.assumeIsolated { ProjectSpaces.resetForTests() } }
        let first = try makePlainFolder("first-site")
        let second = try makePlainFolder("second-site")
        let (controller, window) = try paneWindow()
        let projectSpace = controller.currentSpace
        let plain = try controller.workspace.createSpace(name: "Plain", theme: .blue)
        addTeardownBlock {
            MainActor.assumeIsolated {
                paneRemoveProject(controller, projectSpace.id)
                controller.switchToSpace(projectSpace.id)
                try? controller.workspace.deleteSpace(plain.id)
            }
        }
        let panes = controller.agentPaneController
        XCTAssertTrue(panePressShortcut(in: window))
        _ = try paneView(controller)

        paneMakeProject(controller, projectSpace.id, folder: first)
        ProjectSides.set(.agents, for: projectSpace.id)  // (a Space with tabs keeps its Tabs side when it becomes a project)
        _ = await waitUntil(timeout: 3) { panes.nextWorkplace.folder == first }
        XCTAssertEqual(panes.nextWorkplace.folder, first, "the open picker shows the new project's folder")

        controller.switchToSpace(plain.id)
        _ = await waitUntil(timeout: 3) { panes.nextWorkplace.folder != first }
        XCTAssertNotEqual(panes.nextWorkplace.folder, first, "an ordinary Space doesn't show the project's folder")

        controller.switchToSpace(projectSpace.id)
        _ = await waitUntil(timeout: 3) { panes.nextWorkplace.folder == first }
        XCTAssertEqual(panes.nextWorkplace.folder, first, "back in the project Space")

        paneMakeProject(controller, projectSpace.id, folder: second)
        ProjectSides.set(.agents, for: projectSpace.id)  // (a Space with tabs keeps its Tabs side when it becomes a project)
        _ = await waitUntil(timeout: 3) { panes.nextWorkplace.folder == second }
        XCTAssertEqual(panes.nextWorkplace.folder, second, "a changed project folder shows at once")
    }

    func testAThreadOfAGitProjectGetsItsOwnCopy() async throws {
        _ = paneRig()
        addTeardownBlock { MainActor.assumeIsolated { ProjectSpaces.resetForTests() } }
        let project = try makeGitProject("shop")
        let copies = FileManager.default.temporaryDirectory.appendingPathComponent("aere-test-copies-\(UUID().uuidString)", isDirectory: true)
        AgentWorktrees.rootOverride = copies
        addTeardownBlock {
            AgentWorktrees.rootOverride = nil
            try? FileManager.default.removeItem(at: copies)
        }
        let (controller, window) = try paneWindow()
        let space = controller.currentSpace
        paneMakeProject(controller, space.id, folder: project)
        ProjectSides.set(.agents, for: space.id)  // (a Space with tabs keeps its Tabs side when it becomes a project)
        addTeardownBlock { MainActor.assumeIsolated { paneRemoveProject(controller, space.id) } }
        controller.agentPaneController.threadBoxRequested = true  // (PR 4) the page is the coordinator; + asks for a thread
        XCTAssertTrue(panePressShortcut(in: window))
        let panes = controller.agentPaneController
        let pane = try paneView(controller)
        _ = await waitUntil(timeout: 10) { !panes.workplacePickerIsChecking && panes.nextWorkplace.folder != nil }
        XCTAssertEqual(panes.nextWorkplace.folder?.lastPathComponent, "shop", "the picker shows the project's folder")
        try await panePickAgent(.claude, window: window)
        let ready = await waitUntil(timeout: 20) { panes.chat?.phase == .ready }
        XCTAssertTrue(ready)
        let chat = try XCTUnwrap(panes.chat)
        XCTAssertEqual(chat.projectSpaceID, space.id)
        XCTAssertEqual(chat.workplace.mode, .ownCopy)
        let copy = try XCTUnwrap(chat.workplace.copy)
        XCTAssertTrue(copy.path.hasPrefix(copies.path))
        // (PR 2 review) A thread once its first message goes.
        XCTAssertTrue(ProjectSpaces.threads(in: space.id).filter { $0.projectThreadNumber != nil }.isEmpty, "the empty box isn't a thread")
        try await paneSend("hello", controller: controller, window: window)
        _ = await paneWaitTurn(controller)
        _ = await waitUntil(timeout: 2) { controller.rootView.sidebar.projectSection.model?.threads.count == 1 }
        let line = controller.rootView.sidebar.projectSection.model?.threads.first?.line ?? ""
        XCTAssertTrue(line.hasPrefix("own copy · aere/"), line)
        // The thread doesn't change the folder ordinary Spaces remember.
        XCTAssertNil(AgentWorkplaceMemory.folder)
        AgentPaneController.testCopyAnswer = true
        panes.closeChat(chat, ask: true)
        _ = await waitUntil(timeout: 10) { !FileManager.default.fileExists(atPath: copy.path) }
    }

    // MARK: Inbox

    func testTheInboxListsWhatNeedsYouAndFinishedWork() async throws {
        let rig = paneRig()
        addTeardownBlock { MainActor.assumeIsolated { ProjectSpaces.resetForTests() } }
        let folder = try makePlainFolder("inbox-site")
        let (controller, window) = try paneWindow()
        let space = controller.currentSpace
        paneMakeProject(controller, space.id, folder: folder)
        ProjectSides.set(.agents, for: space.id)  // (a Space with tabs keeps its Tabs side when it becomes a project)
        addTeardownBlock { MainActor.assumeIsolated { paneRemoveProject(controller, space.id) } }
        let panes = controller.agentPaneController
        _ = try await paneOpenChat(rig, in: controller, window: window)
        let asking = try XCTUnwrap(panes.chat)

        // A question: "Needs you".
        try await paneSend("[ask] may I", controller: controller, window: window)
        _ = await waitUntil(timeout: 3) { asking.pendingPermission != nil }
        var inbox = ProjectSpaces.inbox(in: space.id)
        XCTAssertEqual(inbox.first?.kind, .needsYou)
        _ = await waitUntil(timeout: 2) { controller.rootView.sidebar.projectSection.model?.inboxCount == 1 }
        window.layoutIfNeeded()
        let projectRow = try XCTUnwrap(driver.findView(identifier: "aere.agents.project.0", in: window))
        XCTAssertEqual(projectRow.accessibilityValue() as? String, "1 need you", "(PR 97 review) the project row counts it")
        let menu = controller.projectInboxMenu(for: space.id)
        XCTAssertTrue(menu.items.contains { $0.title.hasPrefix("Needs you: may I") || $0.title.hasPrefix("Needs you:") })
        await paneSnapshot(window, "project-space-needs-you-light")
        asking.answerPermission(requestID: asking.pendingPermission?.id, optionID: "allow")
        _ = await paneWaitTurn(controller)

        // Work that finished while the person looked at another chat: "Ready to review" until they open it.
        // (2026-12-16) On the project's page the pane's own header, with its New chat, isn't there: the page's next thread.
        controller.newProjectThread()
        let pane = try paneView(controller)
        try await panePickAgent(.claude, window: window)
        _ = await waitUntil(timeout: 5) { panes.chats.count == 2 && panes.chat?.phase == .ready }
        XCTAssertTrue(asking.deliver("[slow] keep at it", from: nil))
        _ = await waitUntil(timeout: 2) { asking.isRunning }
        asking.cancel()
        _ = await waitUntil(timeout: 3) { asking.phase == .ready }
        XCTAssertTrue(asking.hasUnseenFinish, "it finished while another chat was on screen")
        inbox = ProjectSpaces.inbox(in: space.id)
        XCTAssertEqual(inbox.map(\.kind), [.review])
        XCTAssertEqual(asking.projectSpaceID, space.id)
        let inboxMenu = controller.projectInboxMenu(for: space.id)
        let item = try XCTUnwrap(inboxMenu.item(withIdentifier: "aere.menu.inbox.0"))
        inboxMenu.performActionForItem(at: inboxMenu.index(of: item))
        _ = await waitUntil(timeout: 2) { panes.chat === asking }
        XCTAssertFalse(asking.hasUnseenFinish, "opened: no longer waiting to be looked at")
        XCTAssertTrue(ProjectSpaces.inbox(in: space.id).isEmpty)

        // Muting: no system notification from its threads (the inbox still lists them).
        ProjectSpaces.setMuted(space.id, true)
        if let session = asking.openSessionID { XCTAssertTrue(AgentAttentionSignals.isMuted(session)) }
        let muteItem = controller.projectInboxMenu(for: space.id).item(withIdentifier: "aere.menu.muteProject")
        XCTAssertEqual(muteItem?.title, "Unmute this project")
    }

    /// (#1960, beta 25; PR 97 review) What needs the person shows as a count on the project's row, only while something
    /// waits. The sidebar has no pill, folder line or thread rows under the project any more: those are in the threads
    /// panel beside the coordinator chat. Mute stays in the project's ··· menu.
    func testTheProjectRowCountsWhatNeedsYouOnlyWhileSomethingWaits() async throws {
        let rig = paneRig()
        addTeardownBlock { MainActor.assumeIsolated { ProjectSpaces.resetForTests() } }
        let folder = try makePlainFolder("pill-site")
        let (controller, window) = try paneWindow()
        let space = controller.currentSpace
        paneMakeProject(controller, space.id, folder: folder)
        window.layoutIfNeeded()
        let section = controller.rootView.sidebar.projectSection
        XCTAssertFalse(section.isHidden)
        XCTAssertEqual(section.model?.inboxCount, 0)
        for gone in ["aere.project.inbox", "aere.project.folder", "aere.project.newThread", "aere.project.empty"] {
            XCTAssertTrue(driver.findView(identifier: gone, in: window)?.isHiddenOrHasHiddenAncestor ?? true, "\(gone) isn't in the sidebar")
        }
        let projectRow = { self.driver.findView(identifier: "aere.agents.project.0", in: window) }
        XCTAssertEqual(projectRow()?.accessibilityValue() as? String, "open")
        await paneSnapshot(window, "project-space-no-pill-light")

        // (PR 4) A coordinator with no threads, idle, doesn't need you.
        _ = rig
        let coordinator = try await paneCoordinator(controller, space.id, message: "hello")
        window.layoutIfNeeded()
        XCTAssertEqual(ProjectSpaces.inboxCount(in: space.id), 0)
        let quietHeight = section.preferredHeight

        // (PR 3) Mute is in the project's ··· menu.
        let spaceMenu = try XCTUnwrap(controller.projectMenu(space.id))
        let mute = try XCTUnwrap(spaceMenu.item(withIdentifier: "aere.menu.muteProject"))
        XCTAssertEqual(mute.title, "Mute Notifications")
        spaceMenu.performActionForItem(at: spaceMenu.index(of: mute))
        XCTAssertTrue(ProjectSpaces.isMuted(space.id))
        ProjectSpaces.setMuted(space.id, false)

        // A permission question (here the coordinator's own): the project row counts it.
        try await paneSend("[ask] may I", controller: controller, window: window)
        _ = await waitUntil(timeout: 3) { coordinator.pendingPermission != nil }
        _ = await waitUntil(timeout: 3) { section.model?.inboxCount == 1 && projectRow()?.accessibilityValue() as? String == "1 need you" }
        window.layoutIfNeeded()
        XCTAssertEqual(projectRow()?.accessibilityValue() as? String, "1 need you")
        XCTAssertEqual(section.preferredHeight, quietHeight, "the count sits in the row: nothing below moves")
        await paneSnapshot(window, "project-space-needs-you-pill-light")
        await paneSnapshot(window, "project-space-needs-you-pill-dark")

        // Answering it (a real click on the card, once it takes presses): the count goes again.
        let allow = try paneFind("aere.agentPane.permission.allow_once", in: window)
        paneClick(allow, in: window)
        if !(await waitUntil(timeout: 2) { coordinator.pendingPermission == nil }) { paneClick(allow, in: window) }
        _ = await paneWaitTurn(controller)
        _ = await waitUntil(timeout: 3) { section.model?.inboxCount == 0 }
        XCTAssertEqual(ProjectSpaces.inboxCount(in: space.id), 0)
        XCTAssertEqual(projectRow()?.accessibilityValue() as? String, "open")
        await paneSnapshot(window, "project-space-no-pill-dark")
    }

    // MARK: "@agent" in the Command Bar

    /// (Play-test 2026-12-13) The near row's note was cut to "New chat · Claude Code · d" (150 pt cap, no ellipsis):
    /// the hint, the row's whole point, never showed. In a 600-pt bar the note fits beside a short task.
    func testMisspelledAtAgentHintIsNotClipped() {
        let rows = CommandBarSuggestion.suggestions(for: "@cluade write a haiku", entries: [], spaces: [], history: [],
                                                    searchTemplate: "https://duckduckgo.com/?q=%s")
        guard let near = rows.first(where: { $0.kind == .agentThread }) else { return XCTFail("No agent row: \(rows.map(\.title))") }
        let row = CommandBarRowView(index: 1)
        row.frame = NSRect(x: 0, y: 0, width: 584, height: 44)
        row.configure(near, selected: false)
        row.layoutSubtreeIfNeeded()
        row.layout()
        let note = row.subtitleLabel
        XCTAssertGreaterThanOrEqual(note.frame.width + 0.5, note.fittingSize.width, "\(note.stringValue) is clipped")
        XCTAssertEqual(note.lineBreakMode, .byTruncatingTail, "A note that still doesn't fit ends in an ellipsis")
        XCTAssertGreaterThan(note.frame.minX, 40 + 10, "The note leaves the title its room")

        // A long title keeps its room: the note goes back to its usual share and truncates.
        let long = CommandBarSuggestion(kind: .agentThread, title: String(repeating: "write a very long task ", count: 6),
                                        subtitle: near.subtitle, action: near.action)
        row.configure(long, selected: false)
        row.layout()
        XCTAssertLessThanOrEqual(note.frame.width, 584 * 0.55 + 0.5)
        XCTAssertGreaterThanOrEqual(note.frame.width, min(150, note.fittingSize.width) - 0.5)
    }

    /// (Play-test, beta 25) A misspelled @agent offers the agent it was meant for, right under the search row (Return
    /// keeps searching); ordinary "@words" get no agent row.
    func testMisspelledAtAgentOffersTheAgentUnderTheSearch() {
        let template = "https://duckduckgo.com/?q=%s"
        let rows = CommandBarSuggestion.suggestions(for: "@cluade write a haiku", entries: [], spaces: [], history: [],
                                                    searchTemplate: template)
        XCTAssertEqual(rows.first?.kind, .search, "Return still searches")
        XCTAssertEqual(rows.dropFirst().first?.kind, .agentThread)
        XCTAssertEqual(rows.dropFirst().first?.action, .startThread(.claude, task: "write a haiku"))
        XCTAssertTrue(rows.dropFirst().first?.subtitle.contains("did you mean @claude?") == true, rows.map(\.subtitle).description)
        XCTAssertEqual(AgentThreadCommand.nearRows(for: "@codx", inProject: true).first?.action, .startThread(.codex, task: ""))
        XCTAssertEqual(AgentThreadCommand.nearRows(for: "@copliot fix it", inProject: false).first?.action, .startThread(.copilot, task: "fix it"))
        // "@cc" is Claude Code's own short name (an exact row, not a near one).
        XCTAssertTrue(AgentThreadCommand.nearRows(for: "@cc", inProject: true).isEmpty)
        for text in ["@media query", "@claudia hello", "@xyz", "github.com", "@antigravityyyy"] {
            XCTAssertTrue(AgentThreadCommand.nearRows(for: text, inProject: true).isEmpty, text)
            let plain = CommandBarSuggestion.suggestions(for: text, entries: [], spaces: [], history: [], searchTemplate: template)
            XCTAssertFalse(plain.contains { $0.kind == .agentThread }, text)
        }
        XCTAssertEqual(AgentThreadCommand.editDistance("cluade", "claude"), 1)
        XCTAssertEqual(AgentThreadCommand.editDistance("claudia", "claude"), 2)
    }

    /// (2026-12-16, simpler chat header) No chat strip: the chat's name has the header's line to itself up to the
    /// buttons, and the line under it is the folder (icon and name), "·", then the state. Without a folder (a project's
    /// chats), only the state.
    func testTheHeaderGivesTheChatsNameItsOwnLineAndTheFolderGoesUnderIt() {
        let pane = AgentPaneView(frame: NSRect(x: 0, y: 0, width: 340, height: 600))
        pane.mode = .chat
        pane.offersHistory = true
        pane.titleLabel.stringValue = "Fix the Safari export button for real this time"
        pane.workplaceLine = "aere-site · own copy · aere/claude-3f2a"
        pane.workplaceName = "aere-site"
        pane.status = "working · 1:24"
        pane.layoutSubtreeIfNeeded()
        XCTAssertNil(pane.subviews.first { $0.identifier?.rawValue == "aere.agentPane.chats" }, "no chat strip")
        let title = pane.titleLabel.frame, history = pane.historyButton.frame
        XCTAssertLessThanOrEqual(title.maxX, history.minX, "the name stops before the buttons")
        XCTAssertGreaterThan(title.width, 140, "a side pane leaves the name more than two words")
        let folder = pane.workplaceButton
        let folderX = folder.frame.minX
        XCTAssertFalse(folder.isHidden)
        XCTAssertEqual(folder.title, "aere-site", "the folder's name only")
        XCTAssertEqual(folder.glyph, .folder)
        XCTAssertTrue(folder.toolTip?.contains("own copy · aere/claude-3f2a") == true, folder.toolTip ?? "")
        XCTAssertEqual(folder.accessibilityValue() as? String, "aere-site · own copy · aere/claude-3f2a")
        XCTAssertGreaterThan(folder.frame.minY, title.maxY, "under the name")
        XCTAssertFalse(pane.statusDot.isHidden)
        XCTAssertGreaterThan(pane.statusLabel.frame.minX, folder.frame.maxX, "the state follows the folder")
        XCTAssertEqual(pane.statusLabel.frame.midY, folder.frame.midY, accuracy: 2, "on the same line")
        XCTAssertLessThanOrEqual(pane.statusLabel.frame.maxX, pane.bounds.width)
        XCTAssertGreaterThanOrEqual(pane.transcript.frame.minY, folder.frame.maxY, "the chat starts under the line")

        // No folder: only the state, where the folder would start.
        pane.workplaceLine = nil
        pane.workplaceName = nil
        pane.layoutSubtreeIfNeeded()
        XCTAssertTrue(pane.workplaceButton.isHidden)
        XCTAssertTrue(pane.statusDot.isHidden)
        XCTAssertEqual(pane.statusLabel.frame.minX, folderX, accuracy: 0.5)
    }

    func testAtAgentStartsAThreadWithItsTask() async throws {
        let rig = paneRig()
        addTeardownBlock { MainActor.assumeIsolated { ProjectSpaces.resetForTests() } }
        let folder = try makePlainFolder("cli-tool")
        let (controller, _) = try paneWindow()
        let space = controller.currentSpace
        paneMakeProject(controller, space.id, folder: folder)
        ProjectSides.set(.agents, for: space.id)  // (a Space with tabs keeps its Tabs side when it becomes a project)
        addTeardownBlock { MainActor.assumeIsolated { paneRemoveProject(controller, space.id) } }
        controller.startAgentThread(.claude, task: "add a --version flag")
        let panes = controller.agentPaneController
        let started = await waitUntil(timeout: 8) { rig.launcher.clients.contains { $0.prompts.count == 1 } }
        XCTAssertTrue(started, "the task went to the agent as its first message")
        let chat = try XCTUnwrap(panes.panelThread, "it opens in the project's panel")
        XCTAssertEqual(chat.projectSpaceID, space.id)
        XCTAssertTrue(panes.isOpen)
        _ = await waitUntil(timeout: 5) { chat.phase == .ready }
        XCTAssertTrue(chat.entries.contains { if case .user(let text, _) = $0.kind { text == "add a --version flag" } else { false } })
    }

    /// (Beta 26 review) A thread started in a git folder with no commits works right in it, and a plain notice (not a
    /// "saved" tick) says so in its window.
    func testAThreadInAFolderWithNoCommitsSaysItWorksRightThere() async throws {
        let rig = paneRig()
        addTeardownBlock { MainActor.assumeIsolated { ProjectSpaces.resetForTests() } }
        let folder = try makePlainFolder("fresh-tool")
        try git(["init", "-q", "-b", "main"], in: folder)
        let (controller, _) = try paneWindow()
        let space = controller.currentSpace
        paneMakeProject(controller, space.id, folder: folder)
        ProjectSides.set(.agents, for: space.id)
        addTeardownBlock { MainActor.assumeIsolated { paneRemoveProject(controller, space.id) } }
        controller.startAgentThread(.claude, task: "add a readme")
        let started = await waitUntil(timeout: 8) { rig.launcher.clients.last?.prompts.count == 1 }
        XCTAssertTrue(started)
        let chat = try XCTUnwrap(controller.agentPaneController.chats.last)
        XCTAssertEqual(chat.workplace.mode, .sameFolder, "nothing to copy: it works right in the folder")
        let notice = controller.rootView.pageNotice
        XCTAssertEqual(notice.message, ProjectSpaces.worksInPlaceNotice)
        XCTAssertEqual(notice.kind, .info)
    }

    // MARK: Step 1 follow-ups

    func testAChatWaitingForAnAnswerFreesItsRunSlot() async throws {
        let rig = paneRig()
        let slots = AgentRunSlots.shared
        slots.chosenLimit = 1
        let (controller, window) = try paneWindow()
        let panes = controller.agentPaneController
        _ = try await paneOpenChat(rig, in: controller, window: window)
        let asking = try XCTUnwrap(panes.chat)
        try await paneSend("[ask] may I", controller: controller, window: window)
        _ = await waitUntil(timeout: 3) { asking.pendingPermission != nil }
        XCTAssertEqual(slots.working, 0, "waiting for the person doesn't hold the slot")

        // Another chat's message starts at once.
        paneClick(try paneFind("aere.agentPane.newChat", in: window), in: window)
        let pane = try paneView(controller)
        try await panePickAgent(.claude, window: window)
        _ = await waitUntil(timeout: 5) { panes.chats.count == 2 && panes.chat?.phase == .ready }
        let other = try XCTUnwrap(rig.launcher.clients.last)
        try await paneSend("[slow] go ahead", controller: controller, window: window)
        let ran = await waitUntil(timeout: 3) { other.prompts.count == 1 }
        XCTAssertTrue(ran, "the slot was free")
        XCTAssertEqual(slots.working, 1)

        // The answer lets the first one go on (over the limit for a while; nothing new starts meanwhile).
        asking.answerPermission(requestID: asking.pendingPermission?.id, optionID: "allow")
        _ = await waitUntil(timeout: 3) { asking.phase == .ready }
        panes.chat?.cancel()
        _ = await waitUntil(timeout: 3) { slots.running.isEmpty }
        XCTAssertTrue(slots.waiting.isEmpty)
    }

    func testLeftoverCopiesAreSweptAtLaunch() async throws {
        let project = try makeGitProject("leftovers")
        let copies = FileManager.default.temporaryDirectory.appendingPathComponent("aere-test-copies-\(UUID().uuidString)", isDirectory: true)
        AgentWorktrees.rootOverride = copies
        addTeardownBlock {
            AgentWorktrees.rootOverride = nil
            try? FileManager.default.removeItem(at: copies)
        }
        let clean = try await AgentWorktrees.makeCopy(of: project, agent: "Claude Code")
        let dirty = try await AgentWorktrees.makeCopy(of: project, agent: "Codex")
        let committed = try await AgentWorktrees.makeCopy(of: project, agent: "Antigravity")
        let kept = try await AgentWorktrees.makeCopy(of: project, agent: "Copilot")
        try "draft\n".write(to: try XCTUnwrap(dirty.copy).appendingPathComponent("draft.txt"), atomically: true, encoding: .utf8)
        let committedCopy = try XCTUnwrap(committed.copy)
        try "work\n".write(to: committedCopy.appendingPathComponent("work.txt"), atomically: true, encoding: .utf8)
        _ = try git(["add", "-A"], in: committedCopy)
        _ = try git(["-c", "user.name=Test", "-c", "user.email=test@example.com", "commit", "-qm", "Work"], in: committedCopy)

        // (Review) A detached HEAD (its commits would go with the copy) is kept.
        let detached = try await AgentWorktrees.makeCopy(of: project, agent: "Detached")
        _ = try git(["checkout", "-q", "--detach"], in: try XCTUnwrap(detached.copy))
        // (Review) Copies made after launch belong to chats still starting: all kept.
        let early = await AgentWorktrees.sweepLeftoverCopies(keeping: [], madeBefore: Date.distantPast)
        XCTAssertTrue(early.removed.isEmpty, "nothing made before launch: nothing removed")

        let result = await AgentWorktrees.sweepLeftoverCopies(keeping: [try XCTUnwrap(kept.copy).path])
        // The sweep may report /private/var/... for a copy made under /var/... (a symlink); the removed ones no longer
        // exist, so resolving can't help: drop the prefix instead.
        func plain(_ url: URL) -> String {
            let path = url.standardizedFileURL.path
            return path.hasPrefix("/private/") ? String(path.dropFirst("/private".count)) : path
        }
        XCTAssertEqual(Set(result.removed.map(plain)), Set([clean.copy, committed.copy].compactMap { $0.map(plain) }))
        XCTAssertFalse(FileManager.default.fileExists(atPath: try XCTUnwrap(clean.copy).path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: try XCTUnwrap(dirty.copy).path), "uncommitted changes: kept")
        XCTAssertTrue(FileManager.default.fileExists(atPath: try XCTUnwrap(kept.copy).path), "the last chat's folder: kept")
        XCTAssertTrue(FileManager.default.fileExists(atPath: try XCTUnwrap(detached.copy).path), "a detached HEAD: kept")
        let branches = try git(["branch", "--list", "aere/*"], in: project)
        XCTAssertFalse(branches.contains(try XCTUnwrap(clean.branch)), "an empty branch goes")
        XCTAssertTrue(branches.contains(try XCTUnwrap(committed.branch)), "a branch with commits stays")
    }
}
