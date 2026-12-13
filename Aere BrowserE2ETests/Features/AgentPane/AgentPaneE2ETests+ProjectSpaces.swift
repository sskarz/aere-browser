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

    func testASpaceBecomesAProjectAndItsThreadsShowInTheSidebar() async throws {
        let rig = paneRig()
        addTeardownBlock { MainActor.assumeIsolated { ProjectSpaces.resetForTests() } }
        let folder = try makePlainFolder("notes-site")
        let (controller, window) = try paneWindow()
        let space = controller.currentSpace
        addTeardownBlock { MainActor.assumeIsolated { controller.workspace.setProjectFolder(space.id, folder: nil) } }

        // The Space's menu makes it a project (the folder panel answers with `folder` under tests).
        BrowserWindowController.testProjectFolderPanelResult = folder
        addTeardownBlock { MainActor.assumeIsolated { BrowserWindowController.testProjectFolderPanelResult = nil } }
        let menu = try XCTUnwrap(controller.menu(for: .space(space.id)))
        let make = try XCTUnwrap(menu.item(withIdentifier: "aere.menu.makeProject"))
        menu.performActionForItem(at: menu.index(of: make))
        XCTAssertEqual(space.projectFolder, folder)
        ProjectSides.set(.agents, for: space.id)  // (a Space with tabs keeps its Tabs side when it becomes a project)
        window.layoutIfNeeded()
        let section = controller.rootView.sidebar.projectSection
        XCTAssertFalse(section.isHidden, "a project Space shows its project section")
        XCTAssertEqual(section.model?.name, "notes-site")
        XCTAssertNotNil(driver.findView(identifier: "aere.project.empty", in: window), "no threads yet: a plain line says how to start one")

        // A chat started here is a thread of the project, working right in the (plain) folder.
        let client = try await paneOpenChat(rig, in: controller, window: window)
        let chat = try XCTUnwrap(controller.agentPaneController.chat)
        XCTAssertEqual(chat.projectSpaceID, space.id)
        XCTAssertEqual(chat.workplace, .sameFolder(folder))
        XCTAssertEqual(rig.launcher.folders.last, .some(folder))
        try await paneSend("Fix the export button", controller: controller, window: window)
        _ = await paneWaitTurn(controller)
        _ = await waitUntil(timeout: 2) { section.threadRows.count == 1 }
        window.layoutIfNeeded()
        let row = try XCTUnwrap(driver.findView(identifier: "aere.project.thread.0", in: window))
        XCTAssertEqual(row.accessibilityLabel(), "Fix the export button")
        XCTAssertEqual(row.accessibilityValue() as? String, "ready")
        XCTAssertFalse(client.closed)
        await paneSnapshot(window, "project-space-sidebar-light")
        await paneSnapshot(window, "project-space-sidebar-dark")

        // A click on the thread shows it (after the pane was put away).
        controller.agentPaneController.putAway(animated: false)
        XCTAssertFalse(controller.agentPaneController.isOpen)
        paneClick(row, in: window)
        _ = await waitUntil(timeout: 3) { controller.agentPaneController.isOpen }
        XCTAssertTrue(controller.agentPaneController.chat === chat)

        // The project is remembered (schema v30).
        let store = try XCTUnwrap(controller.workspace.store)
        let stored = await store.spaceProjectFolders()
        XCTAssertEqual(stored[space.id], folder.path)

        // "Stop Being a Project": the section goes; the thread stays a chat of the window.
        let again = try XCTUnwrap(controller.menu(for: .space(space.id)))
        let stop = try XCTUnwrap(again.item(withIdentifier: "aere.menu.stopProject"))
        again.performActionForItem(at: again.index(of: stop))
        _ = await waitUntil(timeout: 2) { section.isHidden }
        XCTAssertTrue(section.isHidden)
        XCTAssertEqual(controller.agentPaneController.chats.count, 1)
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
                controller.workspace.setProjectFolder(projectSpace.id, folder: nil)
                controller.switchToSpace(projectSpace.id)
                try? controller.workspace.deleteSpace(plain.id)
            }
        }
        let panes = controller.agentPaneController
        XCTAssertTrue(panePressShortcut(in: window))
        _ = try paneView(controller)

        controller.makeProject(projectSpace.id, folder: first)
        ProjectSides.set(.agents, for: projectSpace.id)  // (a Space with tabs keeps its Tabs side when it becomes a project)
        _ = await waitUntil(timeout: 3) { panes.nextWorkplace.folder == first }
        XCTAssertEqual(panes.nextWorkplace.folder, first, "the open picker shows the new project's folder")

        controller.switchToSpace(plain.id)
        _ = await waitUntil(timeout: 3) { panes.nextWorkplace.folder != first }
        XCTAssertNotEqual(panes.nextWorkplace.folder, first, "an ordinary Space doesn't show the project's folder")

        controller.switchToSpace(projectSpace.id)
        _ = await waitUntil(timeout: 3) { panes.nextWorkplace.folder == first }
        XCTAssertEqual(panes.nextWorkplace.folder, first, "back in the project Space")

        controller.makeProject(projectSpace.id, folder: second)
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
        controller.makeProject(space.id, folder: project)
        ProjectSides.set(.agents, for: space.id)  // (a Space with tabs keeps its Tabs side when it becomes a project)
        addTeardownBlock { MainActor.assumeIsolated { controller.workspace.setProjectFolder(space.id, folder: nil) } }
        XCTAssertTrue(panePressShortcut(in: window))
        let panes = controller.agentPaneController
        let pane = try paneView(controller)
        _ = await waitUntil(timeout: 10) { !panes.workplacePickerIsChecking && panes.nextWorkplace.folder != nil }
        XCTAssertEqual(panes.nextWorkplace.folder?.lastPathComponent, "shop", "the picker shows the project's folder")
        _ = await waitUntil(timeout: 3) { pane.chooserButtons.contains { $0.choice.kind == .claude } }
        paneClick(try paneFind("aere.agentPane.agent.claude", in: window), in: window)
        let ready = await waitUntil(timeout: 20) { panes.chat?.phase == .ready }
        XCTAssertTrue(ready)
        let chat = try XCTUnwrap(panes.chat)
        XCTAssertEqual(chat.projectSpaceID, space.id)
        XCTAssertEqual(chat.workplace.mode, .ownCopy)
        let copy = try XCTUnwrap(chat.workplace.copy)
        XCTAssertTrue(copy.path.hasPrefix(copies.path))
        _ = await waitUntil(timeout: 2) { controller.rootView.sidebar.projectSection.threadRows.count == 1 }
        let line = controller.rootView.sidebar.projectSection.threadRows.first?.thread.line ?? ""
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
        controller.makeProject(space.id, folder: folder)
        ProjectSides.set(.agents, for: space.id)  // (a Space with tabs keeps its Tabs side when it becomes a project)
        addTeardownBlock { MainActor.assumeIsolated { controller.workspace.setProjectFolder(space.id, folder: nil) } }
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
        let button = try XCTUnwrap(driver.findView(identifier: "aere.project.inbox", in: window))
        XCTAssertEqual(button.accessibilityValue() as? String, "1")
        let menu = controller.projectInboxMenu(for: space.id)
        XCTAssertTrue(menu.items.contains { $0.title.hasPrefix("Needs you: may I") || $0.title.hasPrefix("Needs you:") })
        await paneSnapshot(window, "project-space-needs-you-light")
        asking.answerPermission(requestID: asking.pendingPermission?.id, optionID: "allow")
        _ = await paneWaitTurn(controller)

        // Work that finished while the person looked at another chat: "Ready to review" until they open it.
        paneClick(try paneFind("aere.agentPane.newChat", in: window), in: window)
        let pane = try paneView(controller)
        _ = await waitUntil(timeout: 3) { pane.chooserButtons.contains { $0.choice.kind == .claude } }
        paneClick(try paneFind("aere.agentPane.agent.claude", in: window), in: window)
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
        XCTAssertEqual(muteItem?.title, "Unmute This Project")
    }

    /// (#1960, beta 25) A new project (with a Lead, no threads) showed a grey "Needs you" pill whose menu only said
    /// nothing needed you. The pill now shows only while something waits ("Needs you · N", red), comes and goes live
    /// with a short fade that moves nothing else, and Mute stays in the Space's menu.
    func testTheNeedsYouPillShowsOnlyWhileSomethingWaits() async throws {
        let rig = paneRig()
        addTeardownBlock { MainActor.assumeIsolated { ProjectSpaces.resetForTests() } }
        let folder = try makePlainFolder("pill-site")
        let (controller, window) = try paneWindow()
        let space = controller.currentSpace
        addTeardownBlock { MainActor.assumeIsolated { controller.workspace.setProjectFolder(space.id, folder: nil) } }
        BrowserWindowController.testProjectFolderPanelResult = folder
        addTeardownBlock { MainActor.assumeIsolated { BrowserWindowController.testProjectFolderPanelResult = nil } }
        let make = try XCTUnwrap(controller.menu(for: .space(space.id)))
        make.performActionForItem(at: make.index(of: try XCTUnwrap(make.item(withIdentifier: "aere.menu.makeProject"))))
        window.layoutIfNeeded()
        let section = controller.rootView.sidebar.projectSection
        let pill = section.inboxButton
        XCTAssertFalse(section.isHidden)
        XCTAssertEqual(section.model?.inboxCount, 0)
        XCTAssertTrue(pill.isHiddenOrHasHiddenAncestor, "a new project: nothing needs you, no pill")
        let nameWidth = try XCTUnwrap(driver.findView(identifier: "aere.project.name", in: window)).frame.width
        await paneSnapshot(window, "project-space-no-pill-light")

        // A Lead with no threads, idle, doesn't need you.
        _ = rig
        let found = await ProjectSpaces.availableChoice(.claude)
        let choice = try XCTUnwrap(found)
        let lead = try XCTUnwrap(controller.addLead(choice, to: space.id))
        _ = await waitUntil(timeout: 5) { lead.phase == .ready && section.leadRow != nil }
        window.layoutIfNeeded()
        XCTAssertEqual(ProjectSpaces.inboxCount(in: space.id), 0)
        XCTAssertTrue(pill.isHiddenOrHasHiddenAncestor, "a Lead with no threads isn't something that needs you")
        let quietHeight = section.preferredHeight

        // Mute is in the Space's menu while there's no pill.
        let spaceMenu = try XCTUnwrap(controller.menu(for: .space(space.id)))
        let mute = try XCTUnwrap(spaceMenu.item(withIdentifier: "aere.menu.muteProject"))
        XCTAssertEqual(mute.title, "Mute This Project")
        spaceMenu.performActionForItem(at: spaceMenu.index(of: mute))
        XCTAssertTrue(ProjectSpaces.isMuted(space.id))
        let unmute = try XCTUnwrap(controller.menu(for: .space(space.id))?.item(withIdentifier: "aere.menu.muteProject"))
        XCTAssertEqual(unmute.title, "Unmute This Project")
        ProjectSpaces.setMuted(space.id, false)

        // A permission question (here the Lead's own): "Needs you · 1" appears, red.
        XCTAssertTrue(controller.agentPaneController.chat === lead)
        try await paneSend("[ask] may I", controller: controller, window: window)
        let asking = lead
        _ = await waitUntil(timeout: 3) { asking.pendingPermission != nil }
        _ = await waitUntil(timeout: 3) { section.model?.inboxCount == 1 && !pill.isHidden }
        window.layoutIfNeeded()
        let shown = try XCTUnwrap(driver.findView(identifier: "aere.project.inbox", in: window))
        XCTAssertFalse(shown.isHiddenOrHasHiddenAncestor, "something waits: the pill shows")
        XCTAssertEqual(pill.title, "Needs you · 1")
        XCTAssertEqual(pill.faceSwatch, .accent)
        XCTAssertEqual(shown.accessibilityValue() as? String, "1")
        XCTAssertEqual(section.preferredHeight, quietHeight, "the pill sits in the header: nothing below moves")
        XCTAssertLessThan(try XCTUnwrap(driver.findView(identifier: "aere.project.name", in: window)).frame.width, nameWidth)
        await paneSnapshot(window, "project-space-needs-you-pill-light")
        await paneSnapshot(window, "project-space-needs-you-pill-dark")

        // Answering it (a real click on the card): the pill goes again.
        let allow = try paneFind("aere.agentPane.permission.allow_once", in: window)
        try await Task.sleep(nanoseconds: 600_000_000) // the card ignores presses in its first half second
        paneClick(allow, in: window)
        _ = await paneWaitTurn(controller)
        _ = await waitUntil(timeout: 3) { section.model?.inboxCount == 0 && pill.isHidden }
        XCTAssertEqual(ProjectSpaces.inboxCount(in: space.id), 0)
        XCTAssertTrue(pill.isHiddenOrHasHiddenAncestor, "answered: nothing waits, no pill")
        XCTAssertEqual(section.preferredHeight, quietHeight)
        await paneSnapshot(window, "project-space-no-pill-dark")

        // With motion on, the pill fades in and out (AereMotion) instead of popping; it stays put until the fade ends.
        XCTAssertTrue(window.isVisible)
        AereMotion.durationOverride = 0.2
        AereMotion.holdsClock = true
        addTeardownBlock { MainActor.assumeIsolated {
            AereMotion.finishAll()
            AereMotion.durationOverride = nil
            AereMotion.holdsClock = false
        } }
        try await paneSend("[ask] again", controller: controller, window: window)
        _ = await waitUntil(timeout: 3) { section.showsInbox }
        XCTAssertFalse(pill.isHidden)
        XCTAssertEqual(pill.layer?.animation(forKey: "aere.motion.opacity") != nil, true, "it fades in")
        AereMotion.finishAll()
        asking.answerPermission(requestID: asking.pendingPermission?.id, optionID: "allow")
        _ = await paneWaitTurn(controller)
        _ = await waitUntil(timeout: 3) { !section.showsInbox }
        XCTAssertFalse(pill.isHidden, "fading out")
        XCTAssertFalse(pill.isEnabled, "not pressable while it fades out")
        AereMotion.advanceAll(toFraction: 1)
        XCTAssertTrue(pill.isHidden, "gone once the fade ends")
        XCTAssertEqual(pill.layer?.opacity ?? 1, 1, "ready to show again")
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

    /// (Play-test, beta 25) Two chats in a narrow pane both show (titles cut shorter) instead of "+1 more"; with many,
    /// "+N more" still takes the rest.
    func testTwoChatsInANarrowPaneBothShow() {
        let strip = AgentPaneChatStrip(frame: NSRect(x: 0, y: 0, width: 300, height: AgentPaneChatStrip.height))
        let ready = AgentPaneChatStatus(kind: .ready, line: "Ready")
        func model(_ title: String, selected: Bool) -> AgentPaneChatChipModel {
            AgentPaneChatChipModel(kind: .claude, title: title, status: ready, isSelected: selected, detail: nil)
        }
        strip.show([model("Fix the Safari export button for real this time", selected: true),
                    model("Rewrite the Settings copy so people get it", selected: false)])
        strip.layoutSubtreeIfNeeded()
        XCTAssertEqual(strip.visibleCount, 2)
        XCTAssertTrue(strip.moreButton.isHidden)
        XCTAssertTrue(strip.chips.allSatisfy { !$0.isHidden && $0.frame.maxX <= 300.5 })
        strip.show((0..<6).map { model("A long chat name number \($0)", selected: $0 == 0) })
        strip.layoutSubtreeIfNeeded()
        XCTAssertLessThan(strip.visibleCount, 6)
        XCTAssertFalse(strip.moreButton.isHidden)
    }

    func testAtAgentRowsInTheCommandBar() {
        XCTAssertNil(AgentThreadCommand.rows(for: "github.com", inProject: true))
        XCTAssertNil(AgentThreadCommand.rows(for: "@media queries", inProject: true), "no agent is called that")
        let all = AgentThreadCommand.rows(for: "@", inProject: true) ?? []
        XCTAssertEqual(all.count, 6, "the five agents Aere chats with, then Cursor saying it can't")
        XCTAssertEqual(all.last?.title, "Cursor: Aere can't run its chats yet")
        XCTAssertEqual(all.last?.action, .agentCantChat("Cursor can browse with Aere, but Aere can't run its chats yet."))
        XCTAssertEqual(all.first?.title, "New thread with Claude Code")
        let codex = AgentThreadCommand.rows(for: "@codex fix the flaky test", inProject: true) ?? []
        XCTAssertEqual(codex.count, 1)
        XCTAssertEqual(codex.first?.title, "fix the flaky test")
        XCTAssertEqual(codex.first?.subtitle, "New thread · Codex")
        XCTAssertEqual(codex.first?.action, .startThread(.codex, task: "fix the flaky test"))
        let chat = AgentThreadCommand.rows(for: "@cl tidy up", inProject: false) ?? []
        XCTAssertEqual(chat.first?.subtitle, "New chat · Claude Code")
        // The Command Bar's own list returns only these rows for "@…".
        let rows = CommandBarSuggestion.suggestions(for: "@agy research ACP", entries: [], spaces: [], history: [],
                                                    searchTemplate: "https://duckduckgo.com/?q=%s")
        // (Front door) Outside a project, the second row starts a project for the task.
        XCTAssertEqual(rows.map(\.kind), [.agentThread, .agentThread])
        XCTAssertEqual(rows.last?.action, .startThreadInNewProject(.antigravity, task: "research ACP"))
    }

    func testAtAgentStartsAThreadWithItsTask() async throws {
        let rig = paneRig()
        addTeardownBlock { MainActor.assumeIsolated { ProjectSpaces.resetForTests() } }
        let folder = try makePlainFolder("cli-tool")
        let (controller, _) = try paneWindow()
        let space = controller.currentSpace
        controller.makeProject(space.id, folder: folder)
        ProjectSides.set(.agents, for: space.id)  // (a Space with tabs keeps its Tabs side when it becomes a project)
        addTeardownBlock { MainActor.assumeIsolated { controller.workspace.setProjectFolder(space.id, folder: nil) } }
        controller.startAgentThread(.claude, task: "add a --version flag")
        let panes = controller.agentPaneController
        let started = await waitUntil(timeout: 8) { rig.launcher.clients.last?.prompts.count == 1 }
        XCTAssertTrue(started, "the task went to the agent as its first message")
        let chat = try XCTUnwrap(panes.chats.last)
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
        controller.makeProject(space.id, folder: folder)
        ProjectSides.set(.agents, for: space.id)
        addTeardownBlock { MainActor.assumeIsolated { controller.workspace.setProjectFolder(space.id, folder: nil) } }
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
        _ = await waitUntil(timeout: 3) { pane.chooserButtons.contains { $0.choice.kind == .claude } }
        paneClick(try paneFind("aere.agentPane.agent.claude", in: window), in: window)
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
