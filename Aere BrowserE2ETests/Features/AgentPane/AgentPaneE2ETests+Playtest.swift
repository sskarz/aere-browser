@testable import Aere_Browser
import AereAgentKit
import AppKit
import Darwin
import Foundation
import XCTest

/// (Playtest, 2026-12-12) Bugs a code-reading pass found in the agent pane, each proven first against the real launcher
/// with the fake agents as real child processes (`AgentPaneFakeACPAgent.py`, `AgentPaneHostileAgent.py`) and real git:
///   - a chat whose own copy was removed when it closed reopens ("Keep going", or from the history) in its copy again,
///     not in an empty temporary folder (`--strict-cwd` models Claude Code keeping a session under its folder);
///   - quitting Aere ends every agent program and what it runs (its process group);
///   - a timeout or an internal state reads in plain language, with no method names;
///   - closing a chat waits for its agent to end before its copy is checked and removed;
///   - messages from the Lead waiting for a chat that fails are dropped with a notice.
extension AgentPaneE2ETests {
    // MARK: Helpers

    /// Agents on, the real launcher and keys, Claude Code as the only choice, every chat started as `script` with `extra`
    /// arguments (pid in `agent-<n>.pid`, a new file per launch).
    private func playtestSetup(scratch: AgentPaneScratch, hostile: Bool = false, _ extra: [String]) async throws {
        try await startAgentsForPane(scratch: scratch)
        AgentPaneLauncher.install()
        AgentPaneServices.testChoicesOverride = [
            AgentPaneAgentChoice(kind: .claude, displayName: "Claude Code", isAvailable: true, unavailableReason: nil, models: []),
        ]
        var launches = 0
        AgentPaneServices.testLaunchOverride = { [weak self] _ in
            launches += 1
            let arguments = ["--pidfile", scratch.path("agent-\(launches).pid")] + extra
            if hostile { return try? self?.hostileLaunch(arguments, scratch: scratch) }
            return try? self?.fakeLaunch(arguments, scratch: scratch)
        }
        AgentPaneLastChat.clear()
        addTeardownBlock {
            MainActor.assumeIsolated {
                AgentPaneLastChat.clear()
                AgentPaneFeature.resetForTests()
                AgentPaneServices.resetForTests()
                AgentPaneController.testCopyAnswer = nil
                AgentPaneController.testFolderPanelResult = nil
                AgentWorkplaceMemory.resetForTests()
            }
        }
    }

    /// Aere's copies go to a temporary folder for this test.
    private func playtestCopiesFolder() -> URL {
        let copies = FileManager.default.temporaryDirectory.appendingPathComponent("aere-test-copies-\(UUID().uuidString)", isDirectory: true)
        AgentWorktrees.rootOverride = copies
        addTeardownBlock {
            AgentWorktrees.rootOverride = nil
            try? FileManager.default.removeItem(at: copies)
        }
        return copies
    }

    /// ⇧⌘A, "Work in" `project` (its own copy), then a real click on Claude Code; returns the ready chat.
    private func playtestOpenCopyChat(project: URL, controller: BrowserWindowController, window: NSWindow) async throws -> AgentPaneChat {
        let panes = controller.agentPaneController
        AgentPaneController.testFolderPanelResult = project
        if !controller.isAgentPaneOpen { XCTAssertTrue(panePressShortcut(in: window)) }
        let pane = try paneView(controller)
        _ = await waitUntil(timeout: 3) { pane.chooserButtons.contains { $0.choice.kind == .claude } }
        if panes.nextWorkplace.folder != project {
            panes.chooseFolder()
            _ = await waitUntil(timeout: 10) { !panes.workplacePickerIsChecking && panes.nextWorkplace.folder != nil }
        }
        XCTAssertEqual(panes.nextWorkplace.mode, .ownCopy)
        paneClick(try paneFind("aere.agentPane.agent.claude", in: window), in: window)
        let ready = await waitUntil(timeout: 20) { panes.chat?.phase == .ready }
        XCTAssertTrue(ready, "\(String(describing: panes.chat?.phase)): \(paneTranscriptText(controller))")
        return try XCTUnwrap(panes.chat)
    }

    private func playtestRows(_ chat: AgentPaneChat) -> [String] {
        chat.entries.map { entry -> String in
            switch entry.kind {
            case .user(let text, _): return "user: \(text)"
            case .agent(let text): return "agent: \(text)"
            case .activity: return "activity"
            case .notice(let text, _): return "notice: \(text)"
            }
        }
    }

    // MARK: 1. A chat whose own copy was removed

    func testPlaytestAChatWhoseCopyWasRemovedReopensInItsCopy() async throws {
        let scratch = try makeScratch()
        let store = scratch.path("sessions.json")
        try Data(#"{"sessions": []}"#.utf8).write(to: URL(fileURLWithPath: store))
        try await playtestSetup(scratch: scratch, ["--sessions", store, "--lazy-sessions", "--strict-cwd"])
        let copies = playtestCopiesFolder()
        let project = try makeGitProject("shop")
        let (controller, window) = try paneWindow()
        let panes = controller.agentPaneController

        // A chat in its own copy, one message, then closed by its ×: nothing changed, so the copy goes.
        let first = try await playtestOpenCopyChat(project: project, controller: controller, window: window)
        let copy = try XCTUnwrap(first.workplace.copy)
        XCTAssertTrue(copy.path.hasPrefix(copies.path), copy.path)
        try await paneSend("stream please", controller: controller, window: window)
        _ = await paneWaitTurn(controller, timeout: 10)
        let sessionID = try XCTUnwrap(first.agentSessionID)
        XCTAssertEqual(AgentPaneLastChat.load()?.sessionID, sessionID)
        XCTAssertEqual(AgentPaneLastChat.load()?.cwd, copy.path, "the session ran in the copy")
        paneClick(try paneFind("aere.agentPane.chatClose", in: window), in: window)
        let gone = await waitUntil(timeout: 10) { !FileManager.default.fileExists(atPath: copy.path) }
        XCTAssertTrue(gone, "the unused copy went")

        // "Keep going" reopens the chat with its transcript, in its copy again (not an empty temporary folder).
        let pane = try paneView(controller)
        _ = await waitUntil(timeout: 5) { pane.mode == .chooser && !pane.resumeLastButton.isHiddenOrHasHiddenAncestor }
        paneClick(try paneFind("aere.agentPane.resumeLast", in: window), in: window)
        let resumed = await waitUntil(timeout: 20) { panes.chat.map { $0 !== first && $0.phase == .ready } ?? false }
        XCTAssertTrue(resumed, "\(String(describing: panes.chat?.phase))")
        let second = try XCTUnwrap(panes.chat)
        XCTAssertEqual(second.agentSessionID, sessionID, "the same session: \(playtestRows(second))")
        XCTAssertEqual(playtestRows(second), ["user: stream please", "agent: Hello, world"])
        XCTAssertEqual(second.workplace.mode, .ownCopy)
        XCTAssertEqual(second.workplace.copy?.path, copy.path, "its copy is made again where it was")
        XCTAssertTrue(FileManager.default.fileExists(atPath: copy.appendingPathComponent("README.md").path))
        XCTAssertEqual(pane.workplaceLine, "shop · own copy · \(second.workplace.branch ?? "-")")
        XCTAssertEqual(AgentPaneLastChat.load()?.sessionID, sessionID, "still the last chat")
        try await paneSend("stream again", controller: controller, window: window)
        let answered = await paneWaitTurn(controller, timeout: 10)
        XCTAssertTrue(answered)

        // Closed again (copy removed again), then reopened from the history (the same start as the history menu's).
        paneClick(try paneFind("aere.agentPane.chatClose", in: window), in: window)
        let goneAgain = await waitUntil(timeout: 10) { !FileManager.default.fileExists(atPath: copy.path) }
        XCTAssertTrue(goneAgain)
        let choice = try XCTUnwrap(pane.chooserButtons.first { $0.choice.kind == .claude }?.choice)
        let third = try XCTUnwrap(panes.startChat(choice, resume: AgentPaneResume(id: sessionID, cwd: copy.path, title: "stream please")))
        let reopened = await waitUntil(timeout: 20) { third.phase == .ready }
        XCTAssertTrue(reopened, "\(third.phase)")
        XCTAssertEqual(third.agentSessionID, sessionID, "\(playtestRows(third))")
        XCTAssertFalse(playtestRows(third).contains { $0.hasPrefix("notice:") }, "\(playtestRows(third))")
        XCTAssertEqual(third.workplace.copy?.path, copy.path)
        paneClick(try paneFind("aere.agentPane.chatClose", in: window), in: window)
        _ = await waitUntil(timeout: 10) { !FileManager.default.fileExists(atPath: copy.path) }
    }

    // MARK: 1b. (Beta 26 review) A copy that can't be made again says so in one plain sentence

    func testPlaytestACopyThatCantBeMadeAgainSaysSoPlainly() async throws {
        let scratch = try makeScratch()
        let store = scratch.path("sessions.json")
        try Data(#"{"sessions": []}"#.utf8).write(to: URL(fileURLWithPath: store))
        try await playtestSetup(scratch: scratch, ["--sessions", store, "--lazy-sessions"])
        let project = try makeGitProject("cafe")
        let (controller, window) = try paneWindow()
        let panes = controller.agentPaneController

        let first = try await playtestOpenCopyChat(project: project, controller: controller, window: window)
        let copy = try XCTUnwrap(first.workplace.copy)
        let branch = try XCTUnwrap(first.workplace.branch)
        try await paneSend("stream please", controller: controller, window: window)
        _ = await paneWaitTurn(controller, timeout: 10)
        let sessionID = try XCTUnwrap(first.agentSessionID)
        paneClick(try paneFind("aere.agentPane.chatClose", in: window), in: window)
        let gone = await waitUntil(timeout: 10) { !FileManager.default.fileExists(atPath: copy.path) }
        XCTAssertTrue(gone)

        // The chat's branch is now checked out somewhere else, so git refuses to make the copy again.
        let elsewhere = URL(fileURLWithPath: scratch.path("elsewhere"))
        // Closing removes the unused branch after the folder; wait for it, so this branch isn't deleted under us.
        let branchGone = await waitUntil(timeout: 10) {
            !((try? self.git(["branch", "--list", branch], in: project))?.contains(branch) ?? true)
        }
        XCTAssertTrue(branchGone)
        _ = try git(["branch", branch], in: project)
        _ = try git(["worktree", "add", elsewhere.path, branch], in: project)
        defer { _ = try? git(["worktree", "remove", "--force", elsewhere.path], in: project) }

        let pane = try paneView(controller)
        _ = await waitUntil(timeout: 5) { pane.mode == .chooser }
        let choice = try XCTUnwrap(pane.chooserButtons.first { $0.choice.kind == .claude }?.choice)
        let reopened = try XCTUnwrap(panes.startChat(choice, resume: AgentPaneResume(id: sessionID, cwd: copy.path,
                                                                                      title: "stream please")))
        let ready = await waitUntil(timeout: 20) { reopened.phase == .ready }
        XCTAssertTrue(ready, "\(reopened.phase)")
        let notices = playtestRows(reopened).filter { $0.hasPrefix("notice:") }
        XCTAssertEqual(notices, ["notice: Aere couldn't make this chat's own copy again, so the chat starts without it."],
                       "one plain sentence, no git output: \(playtestRows(reopened))")
        XCTAssertNil(reopened.workplace.copy)

        // Every other cause has its own sentence; none blames git or says "couldn't" twice.
        let messages: [AgentWorktrees.Failure] = [.needsDeveloperTools, .noCommits, .cannotRemakeHere, .remakeInProgress,
                                                  .git("fatal: 'aere/x' is already used by worktree at '/tmp/y'")]
        let texts = messages.map { AgentWorktrees.remakeFailureMessage($0) }
        XCTAssertEqual(Set(texts).count, texts.count)
        for text in texts {
            XCTAssertFalse(text.lowercased().contains("git"), text)
            XCTAssertFalse(text.contains("fatal"), text)
            XCTAssertLessThanOrEqual(text.components(separatedBy: "couldn't").count - 1, 1, text)
            XCTAssertEqual(text.filter { $0 == "." }.count, 1, "one sentence: \(text)")
        }
        paneClick(try paneFind("aere.agentPane.chatClose", in: window), in: window)
    }

    // MARK: 2. Quitting ends the agents

    func testPlaytestQuittingEndsEveryAgentProgramAndWhatItRuns() async throws {
        let scratch = try makeScratch()
        try await playtestSetup(scratch: scratch, hostile: true, ["--childpidfile", scratch.path("child.pid")])
        let (controller, window) = try paneWindow()
        XCTAssertTrue(panePressShortcut(in: window))
        let pane = try paneView(controller)
        _ = await waitUntil(timeout: 3) { pane.chooserButtons.contains { $0.choice.kind == .claude } }
        paneClick(try paneFind("aere.agentPane.agent.claude", in: window), in: window)
        let ready = await waitUntil(timeout: 15) { controller.agentPaneController.chat?.phase == .ready }
        XCTAssertTrue(ready, paneTranscriptText(controller))
        let agentPid = await scratch.awaitPid("agent-1.pid")
        let agent = try XCTUnwrap(agentPid)
        try await paneSend("child", controller: controller, window: window)
        let childPid = await scratch.awaitPid("child.pid")
        let child = try XCTUnwrap(childPid, "the agent started a tool")
        addTeardownBlock { kill(child, SIGKILL) }
        _ = await paneWaitTurn(controller, timeout: 10)
        XCTAssertEqual(kill(child, 0), 0)

        // What `applicationWillTerminate` runs for agents: synchronous and quick.
        let began = Date()
        AereAppController.shared.endAgentsForTermination()
        XCTAssertLessThan(Date().timeIntervalSince(began), 1.5, "quitting isn't held up")
        let agentGone = await processIsGone(agent, timeout: 3)
        let childGone = await processIsGone(child, timeout: 3)
        XCTAssertTrue(agentGone, "the agent program ended")
        XCTAssertTrue(childGone, "its tool (same process group) ended too")
    }

    // MARK: 3. Plain language

    func testPlaytestATimeoutAndInternalStatesReadInPlainLanguage() async throws {
        let scratch = try makeScratch()
        try await playtestSetup(scratch: scratch, hostile: true, ["--initialize", "never"])
        let choice = AgentPaneAgentChoice(kind: .claude, displayName: "Claude Code", isAvailable: true, unavailableReason: nil, models: [])
        let chat = AgentPaneChat(choice: choice)
        addTeardownBlock { MainActor.assumeIsolated { chat.close() } }
        await chat.start()  // initialize never answers: Aere gives up after its limit
        guard case .failed(let reason) = chat.phase else { return XCTFail("\(chat.phase)") }
        XCTAssertEqual(reason, "Claude Code didn't answer in time. Try again, or check it's signed in.")
        for word in ["doesn't understand", "initialize", "took longer"] { XCTAssertFalse(reason.contains(word), reason) }
        if let pid = scratch.pid("agent-1.pid", timeout: 0) {
            let gone = await processIsGone(pid)
            XCTAssertTrue(gone, "the agent that never answered was ended")
        }

        // A reopen that times out says so in the same words.
        XCTAssertEqual(AgentPaneChat.reopenReason(AgentChatError.timedOut("session/load"), agent: "Claude Code"),
                       "Claude Code didn't answer in time")

        // Internal states never show their code words.
        let client = ACPClient(launch: try fakeLaunch(scratch: scratch))
        do { _ = try await client.prompt([.text("x")]); XCTFail("no prompt before start") } catch {
            let text = AgentPaneChat.describe(error, agent: "Claude Code")
            for word in ["start()", "doesn't understand", "No session"] { XCTAssertFalse(text.contains(word), text) }
        }
        await client.close()
    }

    // MARK: 4. Closing waits for the agent; the Lead's waiting messages

    func testPlaytestClosingAChatWaitsForItsAgentBeforeTidyingTheCopy() async throws {
        let scratch = try makeScratch()
        try await playtestSetup(scratch: scratch, ["--slow-exit-write", "late.txt"])
        _ = playtestCopiesFolder()
        let project = try makeGitProject("notes")
        let (controller, window) = try paneWindow()
        let chat = try await playtestOpenCopyChat(project: project, controller: controller, window: window)
        let copy = try XCTUnwrap(chat.workplace.copy)
        try await paneSend("stream please", controller: controller, window: window)
        _ = await paneWaitTurn(controller, timeout: 10)
        let agent = try XCTUnwrap(scratch.pid("agent-1.pid", timeout: 0))

        // The agent writes a file as it closes: the copy has a change by the time it is checked, so it is kept (asked).
        AgentPaneController.testCopyAnswer = false
        paneClick(try paneFind("aere.agentPane.chatClose", in: window), in: window)
        let ended = await processIsGone(agent, timeout: 5)
        XCTAssertTrue(ended)
        let settled = await waitUntil(timeout: 10) {
            controller.agentPaneController.keptCopies.contains(copy) || !FileManager.default.fileExists(atPath: copy.path)
        }
        XCTAssertTrue(settled)
        XCTAssertTrue(controller.agentPaneController.keptCopies.contains(copy), "the copy with the agent's last write is kept")
        XCTAssertTrue(FileManager.default.fileExists(atPath: copy.appendingPathComponent("late.txt").path), "nothing it wrote was lost")
        try? await AgentWorktrees.removeCopy(chat.workplace, discardChanges: true)
    }

    func testPlaytestLeadMessagesWaitingForAChatThatFailsAreDroppedWithANotice() async throws {
        let rig = paneRig()
        rig.launcher.signedOut = [.claude]
        let choice = AgentPaneAgentChoice(kind: .claude, displayName: "Claude Code", isAvailable: true, unavailableReason: nil, models: [])
        let chat = AgentPaneChat(choice: choice)
        addTeardownBlock { MainActor.assumeIsolated { chat.close() } }
        XCTAssertTrue(chat.deliver("Fix the cart", from: "the Lead"), "kept until the chat is ready")
        XCTAssertEqual(chat.queuedMessages.count, 1)
        await chat.start()
        guard case .failed = chat.phase else { return XCTFail("\(chat.phase)") }
        XCTAssertTrue(chat.queuedMessages.isEmpty, "nothing waits on a chat that can't take it")
        XCTAssertTrue(playtestRows(chat).contains { $0.hasPrefix("notice:") && $0.contains("the Lead") }, "\(playtestRows(chat))")
    }
}
