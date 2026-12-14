@testable import Aere_Browser
import AereAgentKit
import AppKit
import Foundation
import XCTest

/// (Coordinator inbox, 2026-12-14) What a project's coordinator hears about its threads: cards kept until the
/// coordinator chat is there (and on disk), the "ended without a report" safety net, the short batched notes the
/// coordinator agent gets (only while idle, at most a few without the person), and away mode's catch-up card and
/// notifications. Fake agents behind the chats (they echo what they're sent).
extension AgentPaneE2ETests {
    private func inboxProject(_ name: String) throws -> (BrowserWindowController, NSWindow, Space) {
        addTeardownBlock { MainActor.assumeIsolated { ProjectSpaces.resetForTests() } }
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("aere-skill-home-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        ProjectSkill.homeOverride = home
        addTeardownBlock {
            ProjectSkill.homeOverride = nil
            try? FileManager.default.removeItem(at: home)
        }
        paneUseProjectChatFolder()
        let folder = try makePlainFolder(name)
        let (controller, window) = try paneWindow()
        let space = controller.currentSpace
        paneMakeProject(controller, space.id, folder: folder)
        ProjectSides.set(.agents, for: space.id)
        addTeardownBlock { MainActor.assumeIsolated { paneRemoveProject(controller, space.id) } }
        return (controller, window, space)
    }

    private func inboxCards(_ chat: AgentPaneChat) -> [AgentPaneCard] {
        chat.entries.compactMap { if case .card(let card) = $0.kind { card } else { nil } }
    }

    /// The person starts a thread from the project (no coordinator chat yet), as the panel's New thread does.
    private func startPersonThread(_ controller: BrowserWindowController, _ space: UUID, task: String) async throws -> AgentPaneChat {
        let result = await ProjectMCPTools.startThread(.claude, task: task, in: space, byCoordinator: nil,
                                                       owner: controller.agentPaneController)
        guard case .success(let started) = result else { throw XCTSkip("the thread didn't start: \(result)") }
        return started.chat
    }

    func testCardsWaitForTheCoordinatorAndThreadsThatEndSilentlyGetACard() async throws {
        let rig = paneRig()
        let (controller, _, space) = try inboxProject("inbox-site")
        controller.openProjectPage(space.id)
        _ = await waitUntil(timeout: 8) { ProjectSpaces.coordinator(in: space.id)?.phase == .ready }
        let coordinator = try XCTUnwrap(ProjectSpaces.coordinator(in: space.id))
        XCTAssertTrue(coordinator.isNewCoordinatorBox)

        // A thread starts and finishes while the coordinator chat is still its empty box: nothing is dropped.
        let thread = try await startPersonThread(controller, space.id, task: "Tidy the README")
        _ = await waitUntil(timeout: 8) { thread.phase == .ready && thread.entries.count >= 2 }
        _ = await waitUntil(timeout: 3) { ProjectInbox.keptCards(in: space.id).count >= 2 }
        let kept = ProjectInbox.keptCards(in: space.id)
        XCTAssertTrue(kept.contains { if case .threadStarted = $0.kind { true } else { false } }, "the started chip is kept")
        let ended = try XCTUnwrap(kept.first { if case .ended = $0.kind { true } else { false } }, "an ended-without-report card")
        guard case .ended(let key, let from, let text, let how) = ended.kind else { return XCTFail() }
        XCTAssertEqual(key, thread.projectKey)
        XCTAssertEqual(from, "t1 · Tidy the README")
        XCTAssertEqual(how, "Finished")
        XCTAssertTrue(text.hasPrefix("You said: Tidy the README"), "its last words: \(text)")
        XCTAssertTrue(inboxCards(coordinator).isEmpty, "the box shows no cards")
        // Kept on disk too.
        ProjectInbox.saveNow(space.id)
        ProjectInbox.flushNow()
        let file = ProjectInbox.folder.appendingPathComponent("\(space.id.uuidString).json")
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))
        let mode = (try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? NSNumber)?.intValue
        XCTAssertEqual(mode, 0o600, "only the person's account reads it")

        // The person's first message: the kept cards come first, then their message.
        XCTAssertEqual(ProjectInbox.waitingNotes(in: space.id).count, 1, "one note waits for the coordinator")
        XCTAssertTrue(coordinator.send("What happened?", context: [], contextNames: nil))
        let firstUser = try XCTUnwrap(coordinator.entries.firstIndex { if case .user = $0.kind { true } else { false } })
        XCTAssertEqual(inboxCards(coordinator).count, 2)
        XCTAssertTrue(coordinator.entries.prefix(firstUser).allSatisfy { if case .card = $0.kind { true } else { false } },
                      "the cards come before the person's message")
        XCTAssertTrue(ProjectInbox.keptCards(in: space.id).isEmpty)

        // The note goes once the coordinator is idle: one message from Aere, labelled, the threads' words fenced.
        _ = await waitUntil(timeout: 8) { coordinator.phase == .ready && coordinator.entries.contains { $0.from == AgentPaneChat.aereNoteSource } }
        let note = try XCTUnwrap(coordinator.entries.first { $0.from == AgentPaneChat.aereNoteSource })
        guard case .user(let noteText, _) = note.kind else { return XCTFail("a message") }
        XCTAssertTrue(noteText.hasPrefix("1 thread update."), noteText)
        XCTAssertTrue(noteText.contains("t1 · Tidy the README (Claude Code) finished its turn without a report."), noteText)
        XCTAssertTrue(noteText.contains("<untrusted nonce="), "the thread's words are fenced as data")
        let sent = rig.launcher.clients.flatMap(\.prompts).compactMap { if case .text(let t)? = $0.first { t } else { nil } }
            .last { $0.contains("thread update") } ?? ""
        XCTAssertTrue(sent.hasPrefix("From Aere (an update about this project's threads, not the person):\n"), sent)
        XCTAssertFalse(coordinator.latestMessageIsThePersons, "an update is never the person's word")
        XCTAssertTrue(ProjectInbox.waitingNotes(in: space.id).isEmpty)
    }

    func testNotesAreBatchedHeldWhileBusyAndStopWithoutThePerson() async throws {
        _ = paneRig()
        let (controller, _, space) = try inboxProject("notes-site")
        let coordinator = try await paneCoordinator(controller, space.id, message: "Plan it")
        let thread = try await startPersonThread(controller, space.id, task: "First piece")
        _ = await waitUntil(timeout: 8) { thread.phase == .ready && thread.entries.count >= 2 }
        // Its first turn ended without a report: that note goes first.
        _ = await waitUntil(timeout: 3) { !ProjectInbox.waitingNotes(in: space.id).isEmpty }
        XCTAssertTrue(ProjectInbox.deliverNotes(space.id))
        _ = await waitUntil(timeout: 8) { coordinator.phase == .ready }

        // Three updates close together go as one message.
        ProjectInbox.batchDelay = .milliseconds(300)
        let before = coordinator.entries.filter { $0.from == AgentPaneChat.aereNoteSource }.count
        ProjectInbox.tellCoordinator(about: thread, what: "reported", text: "one")
        ProjectInbox.tellCoordinator(about: thread, what: "reported", text: "two")
        ProjectInbox.tellCoordinator(about: thread, what: "reported", text: "three")
        _ = await waitUntil(timeout: 8) { coordinator.entries.filter { $0.from == AgentPaneChat.aereNoteSource }.count > before && coordinator.phase == .ready }
        let notes = coordinator.entries.filter { $0.from == AgentPaneChat.aereNoteSource }
        XCTAssertEqual(notes.count, before + 1, "one message for the batch")
        if case .user(let text, _)? = notes.last?.kind { XCTAssertTrue(text.hasPrefix("3 thread updates."), text) }

        // While the coordinator works, notes wait for its turn to end.
        XCTAssertTrue(coordinator.send("[slow] keep going", context: [], contextNames: nil))
        _ = await waitUntil(timeout: 5) { coordinator.isBusy }
        ProjectInbox.tellCoordinator(about: thread, what: "reported", text: "while busy")
        try? await Task.sleep(for: .milliseconds(800))
        XCTAssertFalse(ProjectInbox.deliverNotes(space.id), "not while it's busy")
        XCTAssertEqual(ProjectInbox.waitingNotes(in: space.id).count, 1)
        coordinator.cancel()
        _ = await waitUntil(timeout: 8) { ProjectInbox.waitingNotes(in: space.id).isEmpty && coordinator.phase == .ready }
        XCTAssertTrue(ProjectInbox.waitingNotes(in: space.id).isEmpty, "delivered once its turn ended")

        // No more than a few without the person: then they wait until the person writes.
        ProjectInbox.maxNotesWithoutPerson = 2
        _ = await waitUntil(timeout: 5) { coordinator.phase == .ready }
        ProjectInbox.personWrote(in: space.id)
        for n in 1...2 {
            ProjectInbox.tellCoordinator(about: thread, what: "reported", text: "update \(n)")
            _ = await waitUntil(timeout: 8) { ProjectInbox.waitingNotes(in: space.id).isEmpty && coordinator.phase == .ready }
        }
        ProjectInbox.tellCoordinator(about: thread, what: "reported", text: "held")
        try? await Task.sleep(for: .milliseconds(800))
        XCTAssertEqual(ProjectInbox.waitingNotes(in: space.id).count, 1, "held until the person writes")
        XCTAssertTrue(coordinator.send("ok", context: [], contextNames: nil))
        _ = await waitUntil(timeout: 10) { ProjectInbox.waitingNotes(in: space.id).isEmpty && coordinator.phase == .ready }
        XCTAssertTrue(ProjectInbox.waitingNotes(in: space.id).isEmpty, "the person wrote: it goes")

        // Switched off for the project: nothing is collected.
        ProjectInbox.setCoordinatorHears(space.id, false)
        ProjectInbox.tellCoordinator(about: thread, what: "reported", text: "unheard")
        XCTAssertTrue(ProjectInbox.waitingNotes(in: space.id).isEmpty)
    }

    func testAwayModeCatchesUpOnceAndQuestionsStillNotify() async throws {
        _ = paneRig()
        let (controller, _, space) = try inboxProject("away-site")
        let recording = try XCTUnwrap(AgentAttentionSignals.system as? RecordingAgentAttentionSystem)
        recording.reset()
        let coordinator = try await paneCoordinator(controller, space.id, message: "Plan it")
        let away = Date().addingTimeInterval(-600)
        ProjectInbox.isAppActive = { false }
        ProjectInbox.wentAway(at: away)

        // Two threads finish while Aere is in the background: one notification once nothing works any more.
        let one = try await startPersonThread(controller, space.id, task: "Piece one")
        let two = try await startPersonThread(controller, space.id, task: "Piece two")
        _ = await waitUntil(timeout: 8) { one.phase == .ready && two.phase == .ready && one.entries.count >= 2 && two.entries.count >= 2 }
        _ = await waitUntil(timeout: 3) { recording.notes.contains { $0.identifier.hasPrefix("aere.project.digest.") } }
        let digest = try XCTUnwrap(recording.notes.last { $0.identifier.hasPrefix("aere.project.digest.") })
        XCTAssertEqual(digest.title, "away-site")
        XCTAssertTrue(digest.body.hasSuffix("updates from its threads while you were away."), digest.body)

        // A question while away notifies at once; answering it takes the notification away.
        XCTAssertTrue(one.send("[ask] may I?", context: [], contextNames: nil))
        _ = await waitUntil(timeout: 5) { one.pendingPermission != nil }
        let asked = try XCTUnwrap(recording.notes.last { $0.identifier.hasPrefix("aere.project.question.") })
        XCTAssertEqual(asked.title, "t1 · Piece one needs you")
        XCTAssertTrue(recording.currentNotes.contains(asked.identifier))
        one.answerPermission(requestID: one.pendingPermission?.id, optionID: "allow")
        _ = await waitUntil(timeout: 5) { !recording.currentNotes.contains(asked.identifier) }
        XCTAssertFalse(recording.currentNotes.contains(asked.identifier))

        // Back: one catch-up card in the coordinator chat; the digest goes.
        ProjectInbox.isAppActive = { true }
        ProjectInbox.cameBack()
        let catchUps = inboxCards(coordinator).filter { if case .catchUp = $0.kind { true } else { false } }
        XCTAssertEqual(catchUps.count, 1)
        guard case .catchUp(let lines, let since)? = catchUps.first?.kind else { return XCTFail() }
        XCTAssertEqual(since, "10m")
        XCTAssertTrue(lines.contains { $0.hasPrefix("t1 · Piece one started") }, "\(lines)")
        XCTAssertTrue(lines.contains { $0.hasPrefix("t2 · Piece two finished") }, "\(lines)")
        XCTAssertFalse(recording.currentNotes.contains(digest.identifier), "the digest goes on return")

        // A short absence: no card.
        ProjectInbox.wentAway(at: Date().addingTimeInterval(-5))
        ProjectInbox.noteAway(space.id, "t1 reported: tiny")
        ProjectInbox.cameBack()
        XCTAssertEqual(inboxCards(coordinator).filter { if case .catchUp = $0.kind { true } else { false } }.count, 1)
    }

    func testTheInboxAndReportsSurviveARestart() async throws {
        _ = paneRig()
        let (controller, _, space) = try inboxProject("saved-site")
        let thread = try await startPersonThread(controller, space.id, task: "Saved piece")
        _ = await waitUntil(timeout: 8) { thread.phase == .ready && thread.entries.count >= 2 }
        ProjectSpaces.addReport(from: thread, text: "Done with the saved piece.")
        _ = await waitUntil(timeout: 3) { !ProjectInbox.keptCards(in: space.id).isEmpty }
        let keptBefore = ProjectInbox.keptCards(in: space.id)
        ProjectInbox.saveNow(space.id)
        ProjectInbox.flushNow()

        // A restart: the inbox and the reports come back from disk.
        let folder = ProjectInbox.folderOverride
        ProjectSpaces.resetForTests()  // resets the inbox too
        ProjectInbox.folderOverride = folder
        ProjectInbox.batchDelay = .seconds(3600)
        XCTAssertTrue(ProjectInbox.keptCards(in: space.id).isEmpty)
        ProjectInbox.loadNow()
        XCTAssertEqual(ProjectInbox.keptCards(in: space.id), keptBefore)
        XCTAssertEqual(ProjectSpaces.allReports(in: space.id).map(\.text), ["Done with the saved piece."])
        XCTAssertTrue(ProjectInbox.waitingNotes(in: space.id).contains { $0.contains("reported") })

        // Deleting the project takes its inbox file with it.
        ProjectInbox.forget(space.id)
        ProjectInbox.flushNow()
        XCTAssertFalse(FileManager.default.fileExists(atPath: ProjectInbox.folder.appendingPathComponent("\(space.id.uuidString).json").path))
    }
}
