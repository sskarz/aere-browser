@testable import Aere_Browser
import AereAgentKit
import AppKit
import CoreImage
import WebKit
import XCTest

/// (Your Machines) One app plays both Macs: the line between them is a pair of functions instead of `ssh`, everything else is
/// the real thing: the handshake, the Allow question, the project list, the chats and what is pressed. Bug class: a device that
/// gets in without being allowed or stays in after it was removed, a message lost or sent twice when the line drops, an answer
/// that reaches the wrong question, a guide that leaves a half-made Mac or a working key behind.
extension AgentPaneE2ETests {
    /// `ssh … aere attach`, without either.
    final class PairedPipe: RemotePipe {
        var onLine: ((Data) -> Void)?
        var onErrorText: ((String) -> Void)?
        var onEnd: ((Int32, String) -> Void)?
        private var connection: RemoteHostConnection?
        private var isOver = false
        /// What the host says is lost from now on, as when the line drops before it is noticed.
        var dropsAnswers = false
        private(set) var sent: [Data] = []
        private(set) var heard: [RemoteEvent] = []

        func start() {
            connection = RemoteHost.shared.open(caller: nil, send: { [weak self] line in
                DispatchQueue.main.async { MainActor.assumeIsolated {
                    guard let self, !self.isOver, !self.dropsAnswers else { return }
                    if let event = RemoteWire.read(RemoteNumbered.self, from: line)?.event { self.heard.append(event) }
                    self.onLine?(line)
                } }
            }, close: { [weak self] in
                DispatchQueue.main.async { MainActor.assumeIsolated { self?.end(0, "") } }
            })
        }
        func send(_ line: Data) {
            guard !isOver else { return }
            sent.append(line)
            DispatchQueue.main.async { MainActor.assumeIsolated { self.connection?.receive(line) } }
        }
        func close() {
            guard !isOver else { return }
            isOver = true
            connection?.closed()
        }
        /// The line breaks, or the other side hung up.
        func end(_ code: Int32, _ text: String) {
            guard !isOver else { return }
            close()
            onEnd?(code, text)
        }
    }

    final class Pipes { var all: [PairedPipe] = [] }

    /// A project with its coordinator on "the other Mac", sharing switched on.
    func machinesRig(hasCodex: Bool = false, claudeOptions: [AgentChatConfigOption]? = nil) async throws -> (PaneRig, BrowserWindowController, NSWindow, UUID, AgentPaneChat, Pipes) {
        let rig = paneRig()
        if hasCodex { rig.launcher.choiceList[1] = AgentPaneAgentChoice(kind: .codex, displayName: "Codex", isAvailable: true, unavailableReason: nil, models: []) }
        if let claudeOptions {
            rig.launcher.optionsByKind[.claude] = claudeOptions
            AgentPaneOptionsMemory.remember(claudeOptions, for: .claude)
        }
        rig.launcher.claudeKeepsSessions()
        paneUseProjectChatFolder()
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("aere-machines-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        RemoteSetupHost.homeOverride = home
        RemoteSetupHost.hostKeyOverride = "ssh-ed25519 " + (Data([0, 0, 0, 11]) + Data("ssh-ed25519".utf8) + Data([0, 0, 0, 32]) + Data(repeating: 7, count: 32)).base64EncodedString()
        RemoteMac.nameOverride = "Mac mini"
        let delay = RemoteAllowCardView.answerGuardDelay
        RemoteAllowCardView.answerGuardDelay = 0
        RemoteHost.shared.setSharing(true)
        let pipes = Pipes()
        RemoteMachines.pipeOverride = { _ in
            let pipe = PairedPipe()
            pipes.all.append(pipe)
            return pipe
        }
        addTeardownBlock {
            MainActor.assumeIsolated {
                RemoteShareGuide.shown?.view.onClose?()
                RemotePhoneGuide.shown?.view.onClose?()
                RemoteJoinGuide.shown?.view.onClose?()
                RemoteMachines.shared.resetForTests()
                RemoteHost.shared.resetForTests()
                RemoteSetupHost.shared.resetForTests()
                RemoteMac.resetForTests()
                RemoteChecks.override = nil
                RemoteGuideLinks.onOpen = nil
                RemoteAllowCardView.answerGuardDelay = delay
                ProjectSpaces.resetForTests()
                try? FileManager.default.removeItem(at: home)
            }
        }
        let (controller, window) = try paneWindow()
        let space = controller.currentSpace.id
        paneMakeProject(controller, space, folders: [], name: "Field Notes")
        ProjectSides.set(.agents, for: space)
        AgentPaneLastAgent.save(.claude)
        let coordinator = try await paneCoordinator(controller, space, message: "Plan the site")
        return (rig, controller, window, space, coordinator, pipes)
    }

    /// Adds "the other Mac" and lets it in.
    func addMachine() async throws -> (RemoteMachine, RemoteMachineLink) {
        let machine = RemoteMachine(name: "mini", address: "mini")
        RemoteMachines.shared.add(machine, link: nil)
        let link = try XCTUnwrap(RemoteMachines.shared.link(machine.id))
        _ = await waitUntil(timeout: 5) { RemoteHost.shared.asking != nil }
        let asking = try XCTUnwrap(RemoteHost.shared.asking, "a new device has to be allowed")
        _ = await waitUntil(timeout: 5) { link.state == .waiting(code: asking.code) }
        XCTAssertEqual(link.state, .waiting(code: asking.code), "both show the same number")
        XCTAssertNil(RemoteHost.shared.answer(allow: true, code: asking.code))
        _ = await waitUntil(timeout: 5) { link.isOn && link.projects != nil }
        XCTAssertTrue(link.isOn)
        return (machine, link)
    }

    private func transcript(_ link: RemoteMachineLink, _ chat: UUID) -> String {
        link.chats[chat]?.entries.map { String(describing: $0) }.joined(separator: "\n") ?? ""
    }

    func testAProjectOnAnotherMacIsOpenedReadAndWrittenTo() async throws {
        let (_, controller, window, space, coordinator, _) = try await machinesRig()
        let (machine, link) = try await addMachine()
        XCTAssertEqual(RemoteMachines.shared.machine(machine.id)?.name, "Mac mini", "it is called what it calls itself")
        XCTAssertEqual(link.shownProjects.map(\.name), ["Field Notes"])

        // Its row is under its own heading, and opens its page in the place of this Mac's.
        window.layoutIfNeeded()
        XCTAssertNotNil(driver.findView(identifier: "aere.agents.machine.0", in: window))
        let rows = controller.rootView.sidebar.projectSection.machineViews
        XCTAssertEqual(rows.map(\.rows.count), [1])
        rows[0].rows[0].onSelect?()
        XCTAssertTrue(controller.isShowingRemoteProject)
        XCTAssertFalse(controller.showsProjectPage, "this Mac's own page is away")
        window.layoutIfNeeded()
        XCTAssertEqual((driver.findView(identifier: "aere.remote.page.machine", in: window) as? NSTextField)?.stringValue, "On Mac mini")
        let key = coordinator.projectKey
        _ = await waitUntil(timeout: 5) { link.chats[key] != nil }
        XCTAssertTrue(transcript(link, key).contains("Plan the site"), "what was said there is here")
        await paneSnapshot(window, "machines-page-light")

        // A message goes there once, and its answer comes back.
        let page = controller.remotePage
        window.makeFirstResponder(page.coordinator.composerCard.textView)
        driver.typeKeys("Add a page about ferns", in: window)
        page.coordinator.composerCard.sendButton.performClick(nil)
        _ = await waitUntil(timeout: 8) { self.transcript(link, key).contains("You said: Add a page about ferns") }
        XCTAssertTrue(transcript(link, key).contains("You said: Add a page about ferns"))
        XCTAssertEqual(coordinator.entries.filter { String(describing: $0).contains("Add a page about ferns") && !String(describing: $0).contains("You said") }.count, 1)
        XCTAssertEqual(page.coordinator.composerCard.textView.string, "")

        // ⌘W puts it away; the project there goes on.
        XCTAssertTrue(controller.perform(.closeTab))
        XCTAssertFalse(controller.isShowingRemoteProject)
        XCTAssertNotNil(AereProjects.project(space))
        XCTAssertTrue(link.isOn)
    }

    /// (2026-12-24) A chat that waits for the agents doesn't open over the project picked after it.
    func testAProjectOnAnotherMacGoesBeforeAChatOnItsWay() async throws {
        let (rig, controller, _, space, _, _) = try await machinesRig()
        let (machine, _) = try await addMachine()
        let panes = controller.agentPaneController
        panes.close(animated: false)
        panes.forgetChoicesForTests()
        controller.setProjectSide(.tabs)
        rig.launcher.holdsChoices = true
        let saved = AgentPaneLastChat(kind: .claude, sessionID: "waiting", cwd: nil, title: "Plan my trip")
        controller.openSidebarChat(.init(id: .recent(saved), kind: .claude, title: "Plan my trip", at: Date(), needsYou: false, isSelected: false))
        XCTAssertEqual(panes.chatOnItsWay?.sessionID, "waiting")
        controller.openRemoteProject(space, on: machine.id)
        XCTAssertNil(panes.chatOnItsWay)
        _ = await waitUntil(timeout: 3) { rig.launcher.isAskedForChoices }
        rig.launcher.answerChoices()
        _ = await waitUntil(timeout: 1) { panes.chat?.agentSessionID == "waiting" }
        XCTAssertNotEqual(panes.chat?.agentSessionID, "waiting")
        XCTAssertTrue(controller.isShowingRemoteProject)
    }

    func testAQuestionThereIsAnsweredFromHere() async throws {
        let (_, controller, window, space, coordinator, _) = try await machinesRig()
        let (machine, _) = try await addMachine()
        controller.openRemoteProject(space, on: machine.id)
        window.layoutIfNeeded()
        XCTAssertTrue(coordinator.send("[ask]", context: [], contextNames: nil))
        let chat = controller.remotePage.coordinator
        _ = await waitUntil(timeout: 5) { chat.card != nil }
        let card = try XCTUnwrap(chat.card)
        await paneSnapshot(window, "machines-ask-light")
        card.onAnswer?("allow")
        _ = await waitUntil(timeout: 5) { coordinator.entries.contains { String(describing: $0).contains("Answer: allow") } && chat.card == nil }
        XCTAssertTrue(coordinator.entries.contains { String(describing: $0).contains("Answer: allow") })
        XCTAssertNil(coordinator.pendingPermission)
        XCTAssertNil(chat.card)
    }

    /// Codex asks and works on: the other Mac shows the questions once, on the card, and its message box stays.
    func testQuestionsAnAgentDoesNotWaitForLeaveTheBoxHereToo() async throws {
        AgentPanePermissionCard.answerGuardDelay = 0
        addTeardownBlock { AgentPanePermissionCard.answerGuardDelay = 0.5 }
        let (_, controller, window, space, coordinator, _) = try await machinesRig()
        let (machine, link) = try await addMachine()
        controller.openRemoteProject(space, on: machine.id)
        window.layoutIfNeeded()
        XCTAssertTrue(coordinator.send("[later-questions] idle", context: [], contextNames: nil))
        let chat = controller.remotePage.coordinator
        _ = await waitUntil(timeout: 5) { chat.card is AgentPaneQuestionCard }
        let first = try XCTUnwrap(chat.card as? AgentPaneQuestionCard)
        XCTAssertEqual(first.question.text, "Which channel?")
        chat.layoutSubtreeIfNeeded()
        XCTAssertFalse(chat.composerCard.isHidden, "nothing waits: the person can write on")
        let asked = try XCTUnwrap(link.chats[coordinator.projectKey]?.entries.firstIndex { $0.isOnCard == true })
        XCTAssertEqual(chat.transcript.rows[asked].height(forWidth: 400), 0, "the card says it, not the chat too")
        await paneSnapshot(window, "machines-question-not-waited-for")

        first.onAnswer?(try XCTUnwrap(first.request.options.first).id)
        _ = await waitUntil(timeout: 5) { (chat.card as? AgentPaneQuestionCard)?.question.text == "What should it say?" }
        let second = try XCTUnwrap(chat.card as? AgentPaneQuestionCard)
        second.onWords?(["Beta 46 is out"])
        _ = await waitUntil(timeout: 5) { chat.card == nil && coordinator.entries.contains { $0.from == AgentPaneChat.codexAnswerSource } }
        XCTAssertNil(chat.card)
        XCTAssertTrue(coordinator.entries.contains { $0.from == AgentPaneChat.codexAnswerSource }, "Codex got the answers")
    }

    /// Option A (a4 v4) on a remote Mac: a thread's question card links its artifact and thread, revalidates scope on click,
    /// and invalidates remote pane height on toggle.
    func testARemoteQuestionCardLinksItsArtifactAndThreadAndClamps() async throws {
        let storage = FileManager.default.temporaryDirectory.appendingPathComponent("aere-remote-q-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: storage, withIntermediateDirectories: true)
        AereArtifacts.resetForTests()
        AereArtifacts.storageOverride = storage
        AgentPanePermissionCard.answerGuardDelay = 0
        addTeardownBlock { @MainActor in
            AgentPanePermissionCard.answerGuardDelay = 0.5
            AereArtifacts.resetForTests()
            AereArtifacts.storageOverride = nil
            try? FileManager.default.removeItem(at: storage)
        }

        // (Read at launch, and reset above. Nothing is said before they are read.)
        AereArtifacts.load(for: try browser.workspace)
        await AereArtifacts.waitUntilLoaded()

        let (_, controller, window, space, _, _) = try await machinesRig()
        let started = await ProjectMCPTools.startThread(.claude, task: "[question] pick a library", in: space, byCoordinator: nil,
                                                        owner: controller.agentPaneController)
        guard case .success(let threadStarted) = started else { return XCTFail("thread didn't start: \(started)") }
        let thread = threadStarted.chat
        _ = await waitUntil(timeout: 8) { thread.pendingPermission?.question != nil }

        let maker = try XCTUnwrap(ArtifactMCPTools.maker(of: thread))
        let page = try await AereArtifacts.create(
            title: "Library notes",
            kind: .page,
            summary: "",
            payload: ArtifactFiles.payload(content: "<!doctype html><h1>Notes</h1>", kind: .page),
            by: maker
        )
        ArtifactCardTicket(thread, tool: "create_artifact", arguments: ["title": page.title],
                           card: ArtifactCard(state: .making, title: page.title, kind: page.kind))
            .saved(page, version: 1, isUpdate: false, note: "")

        let (machine, link) = try await addMachine()
        let synced = await waitUntil(timeout: 5) { (link.artifacts[space] ?? []).contains(where: { $0.id == page.id }) }
        XCTAssertTrue(synced, "host synced artifact list to remote Mac link")
        controller.openRemoteProject(space, on: machine.id, thread: thread.projectKey)
        window.layoutIfNeeded()
        let remoteThread = controller.remotePage.thread
        _ = await waitUntil(timeout: 5) { remoteThread.card is AgentPaneQuestionCard }
        let card = try XCTUnwrap(remoteThread.card as? AgentPaneQuestionCard)
        card.frame = NSRect(x: 0, y: 0, width: 420, height: card.height(forWidth: 420))
        card.layoutSubtreeIfNeeded()

        XCTAssertEqual(card.artifactRow?.artifact.id, page.id, "same-turn artifact linked on remote Mac question card")
        XCTAssertNotNil(card.threadFooter, "origin thread footer shown on remote Mac thread question card")

        var viewedThreadID: UUID?
        let previousOnOpenThread = remoteThread.onOpenThread
        remoteThread.onOpenThread = { viewedThreadID = $0; previousOnOpenThread?($0) }
        card.threadFooter?.viewButton.performClick(nil)
        XCTAssertEqual(viewedThreadID, thread.projectKey)

        card.artifactRow?.openButton.performClick(nil)
        XCTAssertTrue(controller.remotePage.isArtifactOpen, "clicking Open on remote question card opens artifact viewer")

        // Stale click after deleting the artifact must be rejected by click-time scope revalidation.
        controller.remotePage.closeArtifactViewer()
        XCTAssertFalse(controller.remotePage.isArtifactOpen)
        AereArtifacts.hidden.insert(page.id)
        NotificationCenter.default.post(name: AereArtifacts.changed, object: page.id)
        let removed = await waitUntil(timeout: 5) { !(link.artifacts[space] ?? []).contains(where: { $0.id == page.id }) }
        XCTAssertTrue(removed, "host synced artifact removal to remote Mac link")
        card.artifactRow?.openButton.performClick(nil)
        XCTAssertFalse(controller.remotePage.isArtifactOpen, "removed artifact cannot be opened from a stale question card")

        // Verify height callback invalidates remote pane layout.
        remoteThread.needsLayout = false
        card.onHeightChange?()
        XCTAssertTrue(remoteThread.needsLayout)
    }

    /// Reverse arrival order: when the remote artifact inventory arrives or deletes an artifact AFTER the live question card
    /// is already shown, the card updates its chip in place while preserving draft text and card identity.
    func testARemoteQuestionCardUpdatesChipWhenInventoryArrivesAndRemoves() async throws {
        let storage = FileManager.default.temporaryDirectory.appendingPathComponent("aere-remote-q-rev-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: storage, withIntermediateDirectories: true)
        AereArtifacts.resetForTests()
        AereArtifacts.storageOverride = storage
        AgentPanePermissionCard.answerGuardDelay = 0
        addTeardownBlock { @MainActor in
            AgentPanePermissionCard.answerGuardDelay = 0.5
            AereArtifacts.resetForTests()
            AereArtifacts.storageOverride = nil
            try? FileManager.default.removeItem(at: storage)
        }
        AereArtifacts.load(for: try browser.workspace)
        await AereArtifacts.waitUntilLoaded()

        let (_, controller, window, space, _, _) = try await machinesRig()
        let started = await ProjectMCPTools.startThread(.claude, task: "[question] pick a library", in: space, byCoordinator: nil,
                                                        owner: controller.agentPaneController)
        guard case .success(let threadStarted) = started else { return XCTFail("thread didn't start: \(started)") }
        let thread = threadStarted.chat
        _ = await waitUntil(timeout: 8) { thread.pendingPermission?.question != nil }

        let (machine, link) = try await addMachine()
        controller.openRemoteProject(space, on: machine.id, thread: thread.projectKey)
        window.layoutIfNeeded()
        let remoteThread = controller.remotePage.thread
        _ = await waitUntil(timeout: 5) { remoteThread.card is AgentPaneQuestionCard }
        let card = try XCTUnwrap(remoteThread.card as? AgentPaneQuestionCard)
        XCTAssertNil(card.artifactRow, "no artifact yet when question arrives first")

        // Populate draft text on the live card before the inventory arrives.
        card.otherField?.stringValue = "Keep my draft"

        // Now create and save the same-turn artifact after the question card is already live.
        let maker = try XCTUnwrap(ArtifactMCPTools.maker(of: thread))
        let page = try await AereArtifacts.create(
            title: "Late library notes",
            kind: .page,
            summary: "",
            payload: ArtifactFiles.payload(content: "<!doctype html><h1>Late</h1>", kind: .page),
            by: maker
        )
        ArtifactCardTicket(thread, tool: "create_artifact", arguments: ["title": page.title],
                           card: ArtifactCard(state: .making, title: page.title, kind: page.kind))
            .saved(page, version: 1, isUpdate: false, note: "")

        let synced = await waitUntil(timeout: 5) {
            (link.artifacts[space] ?? []).contains(where: { $0.id == page.id }) && card.artifactRow?.artifact.id == page.id
        }
        XCTAssertTrue(synced, "live card gained artifact chip when inventory arrived later")
        XCTAssertTrue(remoteThread.card === card, "updated in place without replacing the live card")
        XCTAssertEqual(card.otherField?.stringValue, "Keep my draft", "draft text preserved across chip arrival")

        // Delete the artifact while the question card stays live.
        AereArtifacts.hidden.insert(page.id)
        NotificationCenter.default.post(name: AereArtifacts.changed, object: page.id)
        let removed = await waitUntil(timeout: 5) {
            !(link.artifacts[space] ?? []).contains(where: { $0.id == page.id }) && card.artifactRow == nil
        }
        XCTAssertTrue(removed, "live card removed stale artifact chip on deletion")
        XCTAssertTrue(remoteThread.card === card, "updated in place on deletion")
        XCTAssertEqual(card.otherField?.stringValue, "Keep my draft", "draft text preserved across chip removal")
    }

    /// A turn that ended while nobody looked waits on both Macs until the person looks at it on one of them. A connection
    /// that comes back by itself is nobody looking.
    func testAFinishedTurnIsSeenFromTheOtherMac() async throws {
        let inFront = RemoteChatView.isInFront
        var isInFront = false
        RemoteChatView.isInFront = { _ in isInFront }
        addTeardownBlock { MainActor.assumeIsolated { RemoteChatView.isInFront = inFront } }
        let (_, controller, window, space, coordinator, pipes) = try await machinesRig()
        let (machine, link) = try await addMachine()
        controller.openRemoteProject(space, on: machine.id)
        window.layoutIfNeeded()
        let key = coordinator.projectKey
        XCTAssertTrue(coordinator.send("Hello", context: [], contextNames: nil))
        _ = await waitUntil(timeout: 5) { coordinator.hasUnseenFinish && link.chats[key]?.state.isUnseen == true }
        XCTAssertTrue(coordinator.hasUnseenFinish, "its window there is in the background")
        XCTAssertEqual(link.chats[key]?.state.isUnseen, true)
        XCTAssertEqual(link.chats[key]?.state.wentWell, true)

        // The connection drops and comes back while the window is in front.
        isInFront = true
        let old = try XCTUnwrap(pipes.all.last)
        old.end(255, "")
        link.connect()
        _ = await waitUntil(timeout: 5) { link.isOn && pipes.all.last !== old && link.chats[key]?.state.isUnseen == true }
        XCTAssertTrue(link.isOn)
        XCTAssertFalse(try XCTUnwrap(pipes.all.last).sent.contains { RemoteWire.read(RemoteRequest.self, from: $0) == .seen(chat: key) },
                       "nobody did anything there")
        XCTAssertTrue(coordinator.hasUnseenFinish)

        NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: window)
        _ = await waitUntil(timeout: 5) { !coordinator.hasUnseenFinish && link.chats[key]?.state.isUnseen == nil }
        XCTAssertFalse(coordinator.hasUnseenFinish)
        XCTAssertNil(link.chats[key]?.state.isUnseen)

        // And one that ends while they look at it.
        XCTAssertTrue(coordinator.send("Again", context: [], contextNames: nil))
        _ = await waitUntil(timeout: 5) { coordinator.phase == .ready && !coordinator.hasUnseenFinish && link.chats[key]?.state.turnSeconds == nil }
        XCTAssertFalse(coordinator.hasUnseenFinish)
    }

    /// Aere at home restarted since the thread finished: it still waits under Ready for review on the other Mac, and looking at
    /// it there settles it on both without waking it.
    func testAThreadThatFinishedBeforeARestartIsSeenFromTheOtherMac() async throws {
        let inFront = RemoteChatView.isInFront
        var isInFront = false
        RemoteChatView.isInFront = { _ in isInFront }
        addTeardownBlock { MainActor.assumeIsolated { RemoteChatView.isInFront = inFront } }
        let (rig, controller, window, space, _, _) = try await machinesRig()
        let result = await ProjectMCPTools.startThread(.claude, task: "Write the docs", in: space, byCoordinator: nil,
                                                       owner: controller.agentPaneController)
        guard case .success(let started) = result else { return XCTFail("the thread didn't start: \(result)") }
        let key = started.chat.projectKey
        _ = await waitUntil(timeout: 8) { started.chat.phase == .ready && started.chat.hasUnseenFinish }
        XCTAssertTrue(started.chat.hasUnseenFinish)
        controller.agentPaneController.closeChat(started.chat, ask: false)
        await ProjectChatStore.flush()
        ProjectChatStore.loadNow()
        let saved = try XCTUnwrap(ProjectChatStore.record(key))
        let programs = rig.launcher.clients.count

        let (machine, link) = try await addMachine()
        let group = { link.projects?.first?.threads.first { $0.id == key }?.group }
        _ = await waitUntil(timeout: 5) { group() == "review" }
        XCTAssertEqual(group(), "review")
        controller.openRemoteProject(space, on: machine.id, thread: key)
        window.layoutIfNeeded()
        _ = await waitUntil(timeout: 5) { link.chats[key]?.state.isUnseen == true }
        XCTAssertEqual(link.chats[key]?.state.isUnseen, true)

        isInFront = true
        NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: window)
        _ = await waitUntil(timeout: 5) { group() == "idle" && link.chats[key]?.state.isUnseen == nil }
        XCTAssertEqual(group(), "idle")
        XCTAssertNil(link.chats[key]?.state.isUnseen)
        XCTAssertNil(ProjectChatStore.record(key)?.isUnseen)
        XCTAssertEqual(ProjectChatStore.record(key)?.updatedAt, saved.updatedAt, "looking at it doesn't make it newer")
        XCTAssertEqual(rig.launcher.clients.count, programs, "nor start its agent")
    }

    /// Nobody has the project open at home: a pull request that merges still moves its thread on the other Mac.
    func testAPullRequestThatMergesMovesItsThreadOnTheOtherMac() async throws {
        let (_, controller, window, space, _, _) = try await machinesRig()
        var state = AerePullRequests.State.open
        // Asked long ago: old enough to be asked again whenever it is looked at.
        AerePullRequests.testAnswer = { _ in AerePullRequests.Info(state: state, title: "Docs", checkedAt: .distantPast) }
        addTeardownBlock { MainActor.assumeIsolated { AerePullRequests.resetForTests() } }
        let result = await ProjectMCPTools.startThread(.claude, task: "Write the docs", in: space, byCoordinator: nil,
                                                       owner: controller.agentPaneController)
        guard case .success(let started) = result else { return XCTFail("the thread didn't start: \(result)") }
        let thread = started.chat
        _ = await waitUntil(timeout: 8) { thread.phase == .ready && thread.entries.count >= 2 }
        ProjectSpaces.addReport(from: thread, text: "Opened https://github.com/acme/app/pull/42 for review.")
        ProjectSpaces.markReportsRead(in: space, all: true)
        thread.markSeen()

        let (machine, link) = try await addMachine()
        XCTAssertNotNil(RemoteHost.shared.pullStates, "looked at again while a device is connected")
        let group = { link.projects?.first?.threads.first { $0.id == thread.projectKey }?.group }
        _ = await waitUntil(timeout: 5) { group() == "review" }
        XCTAssertEqual(group(), "review", "its pull request is open")
        state = .merged
        RemoteHost.shared.pullStates?.fire()
        _ = await waitUntil(timeout: 5) { group() == "idle" }
        XCTAssertEqual(group(), "idle")

        // Only now: its own mark asks for the state too.
        controller.openRemoteProject(space, on: machine.id)
        window.layoutIfNeeded()
        let row = controller.remotePage.list.rows.first { $0.row.id.key == thread.projectKey }
        XCTAssertEqual(row?.row.pullRequests.map(\.number), [42], "it hangs under its thread, as at home")

        link.close()
        _ = await waitUntil(timeout: 5) { RemoteHost.shared.connections.isEmpty }
        XCTAssertNil(RemoteHost.shared.pullStates, "nobody to tell")
    }

    /// The host did it, but the line dropped before it could say so: the same press goes again and is done once.
    func testAMessageOnABrokenLineArrivesOnce() async throws {
        let (_, controller, _, space, coordinator, pipes) = try await machinesRig()
        let (machine, link) = try await addMachine()
        controller.openRemoteProject(space, on: machine.id)
        let first = try XCTUnwrap(pipes.all.last)
        first.dropsAnswers = true
        var answers: [String?] = []
        link.press({ .send(id: $0, project: space, chat: coordinator.projectKey, text: "Only once") }) { answers.append($0) }
        _ = await waitUntil(timeout: 5) { coordinator.entries.contains { String(describing: $0).contains("You said: Only once") } }
        XCTAssertEqual(answers.count, 0)
        first.end(255, "Connection closed by 10.0.0.4 port 22")
        XCTAssertFalse(link.isOn)
        XCTAssertNotNil(link.staleSince, "what is shown is old now")
        link.connect()
        _ = await waitUntil(timeout: 5) { answers.count == 1 }
        XCTAssertEqual(answers, [nil], "it says that it arrived")
        XCTAssertNil(RemoteHost.shared.asking, "a device that was allowed isn't asked about again")
        // One more press, answered after it: had the first been done twice, the second time would be over by now.
        link.press({ .send(id: $0, project: space, chat: coordinator.projectKey, text: "And then this") }) { answers.append($0) }
        _ = await waitUntil(timeout: 5) { answers.count == 2 && coordinator.entries.contains { String(describing: $0).contains("You said: And then this") } }
        XCTAssertEqual(coordinator.entries.filter { String(describing: $0).contains("You said: Only once") }.count, 1)
    }

    /// The laptop was closed while the agent worked: it gets what it missed, not the whole chat again.
    func testADeviceThatWasAwayCatchesUp() async throws {
        let (_, controller, _, space, coordinator, pipes) = try await machinesRig()
        let (machine, link) = try await addMachine()
        controller.openRemoteProject(space, on: machine.id)
        let key = coordinator.projectKey
        _ = await waitUntil(timeout: 5) { link.chats[key] != nil }
        try XCTUnwrap(pipes.all.last).end(255, "Connection closed by 10.0.0.4 port 22")
        XCTAssertTrue(coordinator.send("While you were away", context: [], contextNames: nil))
        _ = await waitUntil(timeout: 5) { coordinator.entries.contains { String(describing: $0).contains("You said: While you were away") } }
        link.connect()
        _ = await waitUntil(timeout: 5) { self.transcript(link, key).contains("You said: While you were away") }
        XCTAssertTrue(transcript(link, key).contains("You said: While you were away"))
        let heard = try XCTUnwrap(pipes.all.last).heard
        XCTAssertFalse(heard.contains { if case .chat = $0 { true } else { false } }, "the whole chat isn't sent again")
        XCTAssertTrue(heard.contains { if case .changed = $0 { true } else { false } })
    }

    /// The same project on two devices: both show the same, and a question is answered once.
    func testTwoDevicesShowTheSameChat() async throws {
        let (_, _, _, _, coordinator, _) = try await machinesRig()
        let (_, laptop) = try await addMachine()
        let second = RemoteMachine(name: "mini, again", address: "mini2")
        RemoteMachines.shared.add(second, link: nil)
        let phone = try XCTUnwrap(RemoteMachines.shared.link(second.id))
        _ = await waitUntil(timeout: 5) { phone.isOn }
        let key = coordinator.projectKey
        laptop.watch(key)
        phone.watch(key)
        XCTAssertTrue(coordinator.send("[ask]", context: [], contextNames: nil))
        _ = await waitUntil(timeout: 5) { laptop.chats[key]?.state.ask != nil && phone.chats[key]?.state.ask != nil }
        let ask = try XCTUnwrap(phone.chats[key]?.state.ask)
        XCTAssertEqual(laptop.chats[key], phone.chats[key])
        var answers: [String?] = []
        phone.press({ .answer(id: $0, chat: key, request: ask.id, option: "allow", words: nil) }) { answers.append($0) }
        _ = await waitUntil(timeout: 5) { answers.count == 1 && laptop.chats[key]?.state.ask == nil }
        XCTAssertEqual(answers, [nil])
        XCTAssertNil(laptop.chats[key]?.state.ask, "it is gone from the other one too")
        laptop.press({ .answer(id: $0, chat: key, request: ask.id, option: "allow", words: nil) }) { answers.append($0) }
        _ = await waitUntil(timeout: 5) { answers.count == 2 }
        XCTAssertNotNil(answers.last ?? nil, "it says that this was answered already")
        _ = await waitUntil(timeout: 5) { coordinator.entries.contains { String(describing: $0).contains("Answer: allow") } && laptop.chats[key] == phone.chats[key] }
        XCTAssertEqual(laptop.chats[key], phone.chats[key])
        laptop.unwatch(key)
        phone.unwatch(key)
    }

    func testARemovedDeviceIsOutAtOnce() async throws {
        let (_, controller, window, space, _, _) = try await machinesRig()
        let (machine, link) = try await addMachine()
        controller.openRemoteProject(space, on: machine.id)
        let device = try XCTUnwrap(RemoteHost.shared.devices.first)
        RemoteHost.shared.remove(device.id)
        _ = await waitUntil(timeout: 5) { link.state == .trouble(.removed) }
        XCTAssertEqual(link.state, .trouble(.removed))
        window.layoutIfNeeded()
        XCTAssertTrue(controller.isShowingRemoteProject, "the page stays to be read")
        XCTAssertTrue(controller.remotePage.banner.hasText)
        XCTAssertEqual(controller.remotePage.coordinator.composerCard.textView.placeholder, "You can\u{2019}t write to Mac mini right now",
                       "it doesn't come back by itself")
        // It has to ask again, and No is no.
        link.connect()
        _ = await waitUntil(timeout: 5) { RemoteHost.shared.asking != nil }
        let asking = try XCTUnwrap(RemoteHost.shared.asking)
        RemoteHost.shared.answer(allow: false, code: asking.code)
        _ = await waitUntil(timeout: 5) { link.state == .trouble(.denied) }
        XCTAssertEqual(link.state, .trouble(.denied))
        XCTAssertEqual(RemoteHost.shared.devices, [])
    }

    /// The same Mac once more, through the guide: the page that is open goes on with the new connection, and keeps what was typed.
    func testAMacThatIsSetUpAgainKeepsItsProjectOpen() async throws {
        let (_, controller, window, space, _, _) = try await machinesRig()
        let (machine, _) = try await addMachine()
        controller.openRemoteProject(space, on: machine.id)
        window.layoutIfNeeded()
        controller.remotePage.coordinator.composerCard.textView.string = "Half a sentence"
        let known = try XCTUnwrap(RemoteMachines.shared.machine(machine.id))
        XCTAssertNotNil(known.host)
        var again = RemoteMachine(name: known.name, address: "mini.local")
        again.host = known.host
        again.projects = known.projects
        RemoteMachines.shared.add(again, link: nil)
        XCTAssertEqual(RemoteMachines.shared.list.map(\.id), [again.id])
        _ = await waitUntil(timeout: 5) { controller.remotePage.shown?.machine == again.id }
        XCTAssertTrue(controller.isShowingRemoteProject)
        XCTAssertEqual(controller.remotePage.shown, .init(machine: again.id, project: space))
        // Known again once that Mac said its projects.
        let box = controller.remotePage.coordinator.composerCard.textView
        _ = await waitUntil(timeout: 5) { RemoteMachines.shared.link(again.id)?.projects != nil && !box.string.isEmpty }
        XCTAssertEqual(box.string, "Half a sentence")
        RemoteMachines.shared.remove(again.id)
        _ = await waitUntil(timeout: 5) { !controller.isShowingRemoteProject }
        XCTAssertFalse(controller.isShowingRemoteProject, "taken off the list: its page goes")
    }

    /// After a relaunch a coordinator goes by its project until that Mac answers: what was typed then is there afterwards, and once.
    func testWhatWasTypedBeforeThatMacAnsweredIsKept() async throws {
        let view = RemoteChatView(isThread: false)
        let box = view.composerCard.textView
        let early = RemoteChatView.Place(machine: UUID(), project: UUID(), chat: nil, isCoordinator: true)
        var known = early
        known.chat = UUID()
        view.show(early, link: nil)
        box.string = "abc"
        view.show(nil, link: nil)
        XCTAssertEqual(box.string, "")
        view.show(known, link: nil)
        XCTAssertEqual(box.string, "abc")
        // Sent since: it doesn't come back.
        box.string = ""
        view.show(nil, link: nil)
        view.show(early, link: nil)
        XCTAssertEqual(box.string, "")
        box.string = "more"
        view.show(known, link: nil)
        XCTAssertEqual(box.string, "more")
    }

    /// A notice comes up at the bottom of the page card, and doesn't lie on the message box or a question there.
    func testANoticeLeavesTheMessageBoxFree() async throws {
        let (_, controller, window, space, coordinator, _) = try await machinesRig()
        let (machine, _) = try await addMachine()
        controller.openRemoteProject(space, on: machine.id)
        window.layoutIfNeeded()
        let root = controller.rootView
        controller.remotePage.onCopied?("Copied aere/a-branch-with-a-name-long-enough-to-reach-the-send-button")
        window.layoutIfNeeded()
        let box = controller.remotePage.coordinator.composerCard
        XCTAssertFalse(box.isHiddenOrHasHiddenAncestor)
        XCTAssertFalse(root.pageNotice.isHidden)
        func covers(_ view: NSView) -> Bool { root.pageNotice.frame.intersects(view.convert(view.bounds, to: root)) }
        XCTAssertFalse(covers(box))
        await paneSnapshot(window, "machines-notice-above-the-box")

        // The window grows in one step, and the box moves with it.
        var frame = window.frame
        frame.size.height += 60
        window.setFrame(frame, display: true)
        window.layoutIfNeeded()
        XCTAssertFalse(covers(box))

        XCTAssertTrue(coordinator.send("[ask]", context: [], contextNames: nil))
        _ = await waitUntil(timeout: 5) { controller.remotePage.coordinator.card != nil }
        let card = try XCTUnwrap(controller.remotePage.coordinator.card)
        controller.remotePage.onCopied?("Copied aere/a-branch-with-a-name-long-enough-to-reach-the-send-button")
        window.layoutIfNeeded()
        XCTAssertFalse(root.pageNotice.isHidden)
        XCTAssertFalse(covers(card), "Allow and Deny stay free")
    }

    /// Refuses at once, as `ssh` or `aere attach` does.
    final class RefusingPipe: RemotePipe {
        var onLine: ((Data) -> Void)?
        var onErrorText: ((String) -> Void)?
        var onEnd: ((Int32, String) -> Void)?
        let line: String?, code: Int32, text: String
        init(line: String? = nil, code: Int32, text: String = "") { (self.line, self.code, self.text) = (line, code, text) }
        func start() {
            DispatchQueue.main.async { MainActor.assumeIsolated {
                if let line = self.line { self.onLine?(Data(line.utf8)) }
                self.onEnd?(self.code, self.text)
            } }
        }
        func send(_ line: Data) {}
        func close() {}
    }

    /// (Beta 46 play-test) The row cut the number off, the line said agents may still work where no Aere is open, and
    /// VoiceOver read "Try Again" on "Open the Guide…".
    func testARowAndItsLineSayWhatIsTrueWhileThatMacIsAway() async throws {
        let (_, controller, window, space, coordinator, pipes) = try await machinesRig()
        let machine = RemoteMachine(name: "Workshop Mac mini behind the big lamp shelf", isRenamed: true, address: "mini")
        RemoteMachines.shared.add(machine, link: nil)
        let link = try XCTUnwrap(RemoteMachines.shared.link(machine.id))
        _ = await waitUntil(timeout: 5) { RemoteHost.shared.asking != nil }
        let code = try XCTUnwrap(RemoteHost.shared.asking).code
        func status() -> NSTextField? {
            window.layoutIfNeeded()
            let row = driver.findView(identifier: "aere.agents.machine.0", in: window)
            row?.layoutSubtreeIfNeeded()
            return row?.subviews.compactMap { $0 as? NSTextField }.last
        }
        _ = await waitUntil(timeout: 5) { link.state == .waiting(code: code) && status()?.stringValue.contains(code) == true }
        let label = try XCTUnwrap(status())
        XCTAssertTrue(label.stringValue.hasPrefix(code), "the number comes first: \(label.stringValue)")
        let needed = (code as NSString).size(withAttributes: [.font: try XCTUnwrap(label.font)]).width
        XCTAssertGreaterThan(label.frame.width, needed + 10, "the whole number shows beside a long name")
        await paneSnapshot(window, "machines-row-number-light")

        XCTAssertNil(RemoteHost.shared.answer(allow: true, code: code))
        _ = await waitUntil(timeout: 5) { link.isOn && link.projects != nil }
        controller.openRemoteProject(space, on: machine.id)
        _ = await waitUntil(timeout: 5) { link.chats[coordinator.projectKey] != nil }
        let banner = controller.remotePage.banner
        try XCTUnwrap(pipes.all.last).end(255, "Connection closed by 10.0.0.4 port 22")
        _ = await waitUntil(timeout: 2) { banner.text.contains("Its agents may still be working.") }
        XCTAssertTrue(banner.text.contains("Its agents may still be working."), banner.text)

        RemoteMachines.pipeOverride = { _ in RefusingPipe(line: #"{"refused":{"_0":"notOpen"}}"#, code: 3) }
        link.connect()
        _ = await waitUntil(timeout: 5) { link.state == .trouble(.aereNotOpen) }
        XCTAssertEqual(link.state, .trouble(.aereNotOpen))
        _ = await waitUntil(timeout: 2) { banner.text.contains("Its agents work inside it.") }
        XCTAssertTrue(banner.text.contains("Its agents work inside it."), banner.text)
        XCTAssertFalse(banner.text.contains("may still be working"), banner.text)

        RemoteMachines.pipeOverride = { _ in RefusingPipe(code: 255, text: "me@mini: Permission denied (publickey).") }
        link.connect()
        _ = await waitUntil(timeout: 5) { link.state == .trouble(.keyRefused) }
        XCTAssertEqual(link.state, .trouble(.keyRefused))
        let button = try XCTUnwrap(driver.findView(identifier: "aere.remote.page.banner.help", in: window) as? NSButton)
        _ = await waitUntil(timeout: 2) { button.title != "Try Again" }
        XCTAssertNotEqual(button.title, "Try Again")
        XCTAssertEqual(button.accessibilityLabel(), button.title)
    }

    /// The list of devices is a setting, which any program of this user can write.
    func testADeviceWrittenIntoTheListByHandIsAskedAbout() async throws {
        _ = try await machinesRig()
        let (_, link) = try await addMachine()
        var devices = RemoteHost.shared.devices
        devices[0].voucher = nil
        AereSettings.shared.defaults.set(try JSONEncoder().encode(devices), forKey: RemoteHost.devicesKey)
        link.close()
        link.connect()
        _ = await waitUntil(timeout: 5) { RemoteHost.shared.asking != nil }
        XCTAssertNotNil(RemoteHost.shared.asking)
        XCTAssertFalse(link.isOn)
    }

    func testAChatOfThisMacComesInFrontOfTheOtherMacsProject() async throws {
        let (_, controller, _, space, coordinator, _) = try await machinesRig()
        let (machine, _) = try await addMachine()
        controller.openRemoteProject(space, on: machine.id)
        XCTAssertTrue(controller.isShowingRemoteProject)
        controller.agentPaneController.show(coordinator)
        XCTAssertFalse(controller.isShowingRemoteProject, "what was asked for never opens out of sight")
        XCTAssertTrue(controller.isShowingAgentChat)
        // ⇧⌘A puts it away with its side, as it does with this Mac's own page.
        controller.openRemoteProject(space, on: machine.id)
        controller.agentPaneController.toggle()
        XCTAssertEqual(controller.projectSide, .tabs)
        XCTAssertFalse(controller.isShowingRemoteProject)
    }

    func testNothingComesInWithSharingOff() async throws {
        _ = try await machinesRig()
        RemoteHost.shared.setSharing(false)
        let machine = RemoteMachine(name: "mini", address: "mini")
        RemoteMachines.shared.add(machine, link: nil)
        let link = try XCTUnwrap(RemoteMachines.shared.link(machine.id))
        _ = await waitUntil(timeout: 5) { link.state == .trouble(.sharingOff) }
        XCTAssertEqual(link.state, .trouble(.sharingOff))
        XCTAssertNil(RemoteHost.shared.asking)
    }

    // MARK: The setup guide

    private var authorizedKeys: String { (try? String(contentsOf: RemoteSetupHost.file, encoding: .utf8)) ?? "" }

    /// Types `text` where an address goes, and presses Connect.
    private func join(_ guide: RemoteJoinGuide, with text: String) throws {
        let sheet = try XCTUnwrap(guide.view.window)
        try XCTUnwrap(driver.findView(identifier: "aere.guide.join.address", in: sheet) as? NSTextField).stringValue = text
        XCTAssertTrue(driver.pressElement(identifier: "aere.guide.join.connect", in: sheet))
    }

    /// Both halves of a setup link, as Macs with an older Aere and the iPhone use it.
    func testTheGuideConnectsTwoMacs() async throws {
        let (_, controller, window, _, _, _) = try await machinesRig()
        RemoteHost.shared.setSharing(false)
        try FileManager.default.createDirectory(at: RemoteSetupHost.file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try "ssh-ed25519 AAAAsomebody me@elsewhere\n".write(to: RemoteSetupHost.file, atomically: true, encoding: .utf8)
        var opened: [String] = []
        RemoteGuideLinks.onOpen = { opened.append($0.absoluteString) }

        // The other Mac: what is missing can be pressed, and the link comes by itself once it is all there.
        RemoteChecks.override = RemoteChecks(login: .off, staysAwake: true, agent: "Claude Code", tailscale: .missing)
        RemoteShareGuide.show(in: window)
        let host = try XCTUnwrap(RemoteShareGuide.shown)
        _ = await waitUntil(timeout: 5) { host.checks != nil }
        let hostWindow = try XCTUnwrap(host.view.window)
        XCTAssertNil(RemoteSetupHost.shared.link)
        XCTAssertTrue(driver.pressElement(identifier: "aere.guide.host.loginButton", in: hostWindow))
        XCTAssertEqual(opened.count, 1)
        XCTAssertTrue(opened.first?.contains("Services_RemoteLogin") ?? false)
        saveSnapshot(window: hostWindow, "machines-guide-host-checks")
        RemoteChecks.override = RemoteChecks(login: .on, staysAwake: true, agent: "Claude Code", tailscale: .missing)
        _ = await waitUntil(timeout: 6) { RemoteSetupHost.shared.hasOpenLink && self.driver.findView(identifier: "aere.guide.host.copy", in: hostWindow) != nil }
        let link = try XCTUnwrap(RemoteSetupHost.shared.link)
        XCTAssertTrue(RemoteHost.shared.isSharing)
        XCTAssertTrue(authorizedKeys.hasPrefix("ssh-ed25519 AAAAsomebody me@elsewhere\nrestrict,expiry-time="), "the person's own keys stay first and whole")
        saveSnapshot(window: hostWindow, "machines-guide-host-link")
        hostWindow.sheetParent?.endSheet(hostWindow)

        // This Mac.
        RemoteJoinGuide.show(in: window)
        let guide = try XCTUnwrap(RemoteJoinGuide.shown)
        let guideWindow = try XCTUnwrap(guide.view.window)
        XCTAssertEqual(guide.page, .pick)
        try join(guide, with: "two words")
        XCTAssertNotNil(driver.findView(identifier: "aere.guide.join.problem", in: guideWindow), "it says what is wrong and stays")
        saveSnapshot(window: guideWindow, "machines-guide-join-pick")
        try join(guide, with: "Here it is: " + link.text)
        _ = await waitUntil(timeout: 5) { RemoteHost.shared.asking != nil && guide.link?.state == .waiting(code: RemoteHost.shared.asking?.code ?? "") }
        let asking = try XCTUnwrap(RemoteHost.shared.asking)
        XCTAssertTrue(asking.usedSetupLink)
        XCTAssertEqual((driver.findView(identifier: "aere.guide.join.code", in: guideWindow) as? NSTextField)?.stringValue, asking.code)
        XCTAssertEqual(host.page, .allow(code: asking.code), "the guide there asks too")
        saveSnapshot(window: guideWindow, "machines-guide-join-code")
        XCTAssertEqual(RemoteMachines.shared.list, [], "not in the list before it is allowed")
        RemoteHost.shared.answer(allow: true, code: asking.code)
        _ = await waitUntil(timeout: 5) { guide.page == .done }
        XCTAssertEqual(guide.page, .done)
        XCTAssertEqual(host.page, .done(name: "Mac mini"))
        XCTAssertEqual(RemoteMachines.shared.list.map(\.name), ["Mac mini"])
        let lines = authorizedKeys.split(separator: "\n")
        XCTAssertEqual(lines.count, 2, "the link's key is out, this Mac's own is in")
        XCTAssertTrue(lines.last?.contains(" aere-device-") ?? false)
        XCTAssertFalse(authorizedKeys.contains("expiry-time"))
        guard case .success(let secret?) = await RemoteMac.keys.secret(RemoteKeyName.ssh(RemoteMachines.shared.list[0].id)), let key = RemoteSSHKey(secret: secret) else {
            return XCTFail("this Mac keeps its key")
        }
        XCTAssertTrue(authorizedKeys.contains(key.publicLine))
        saveSnapshot(window: guideWindow, "machines-guide-join-done")
        XCTAssertTrue(driver.pressElement(identifier: "aere.guide.join.close", in: guideWindow))
        XCTAssertNil(RemoteJoinGuide.shown)
        XCTAssertEqual(controller.rootView.sidebar.projectSection.machineViews.count, 1)

        // Taken off there, its key goes too, and only its own.
        let machine = try XCTUnwrap(RemoteMachines.shared.list.first)
        RemoteHost.shared.remove(try XCTUnwrap(RemoteHost.shared.devices.first).id)
        XCTAssertEqual(authorizedKeys, "ssh-ed25519 AAAAsomebody me@elsewhere\n")
        // Asking again can't work without a key: the guide is offered at once.
        _ = await waitUntil(timeout: 5) { RemoteMachines.shared.link(machine.id)?.state == .trouble(.removed) }
        XCTAssertEqual(RemoteMachines.shared.link(machine.id)?.state, .trouble(.removed))
        XCTAssertEqual(RemoteTroubleText(.removed, name: "Mac mini", usesOwnKey: machine.ownKey != nil).help, .connect)

        // The same link once more: that Mac has thrown its key away.
        RemoteMachines.pipeOverride = { _ in RefusingPipe(code: 255, text: "me@mini: Permission denied (publickey).") }
        RemoteJoinGuide.show(in: window)
        let again = try XCTUnwrap(RemoteJoinGuide.shown), againWindow = try XCTUnwrap(again.view.window)
        try join(again, with: link.text)
        _ = await waitUntil(timeout: 5) { again.page == .trouble(.keyRefused) }
        XCTAssertEqual(again.page, .trouble(.keyRefused))
        XCTAssertEqual((driver.findView(identifier: "aere.guide.join.problem", in: againWindow) as? NSTextField)?.stringValue, "This link doesn\u{2019}t work any more")
        saveSnapshot(window: againWindow, "machines-guide-join-used")
        XCTAssertTrue(driver.pressElement(identifier: "aere.guide.join.other", in: againWindow))
        XCTAssertEqual(again.page, .pick, "ready for the new one")
    }

    func testLeavingTheGuideLeavesNothingBehind() async throws {
        let (_, _, window, _, _, _) = try await machinesRig()
        guard case .success(let link) = await RemoteSetupHost.shared.makeLink(tailscale: []) else { return XCTFail("no link") }
        RemoteJoinGuide.show(in: window)
        let guide = try XCTUnwrap(RemoteJoinGuide.shown)
        RemoteChecks.override = RemoteChecks(login: .on, staysAwake: true, agent: nil, tailscale: .missing)
        let guideWindow = try XCTUnwrap(guide.view.window)
        try join(guide, with: link.text)
        _ = await waitUntil(timeout: 5) { RemoteHost.shared.asking != nil }
        XCTAssertNotNil(RemoteHost.shared.asking)
        XCTAssertTrue(driver.pressElement(identifier: "aere.guide.join.close", in: guideWindow))
        _ = await waitUntil(timeout: 5) { RemoteHost.shared.asking == nil }
        XCTAssertNil(RemoteHost.shared.asking, "the question there goes with it")
        XCTAssertEqual(RemoteMachines.shared.list, [])
        XCTAssertEqual(RemoteHost.shared.devices, [])
    }

    /// Closed before the link was copied: this Mac is as it was before.
    func testLeavingTheGuideOnTheOtherMacSharesNothing() async throws {
        let (_, _, window, _, _, _) = try await machinesRig()
        RemoteHost.shared.setSharing(false)
        RemoteChecks.override = RemoteChecks(login: .on, staysAwake: true, agent: "Claude Code", tailscale: .missing)
        RemoteShareGuide.show(in: window)
        _ = await waitUntil(timeout: 6) { RemoteSetupHost.shared.hasOpenLink && RemoteHost.shared.isSharing }
        XCTAssertTrue(authorizedKeys.contains("expiry-time"))
        RemoteShareGuide.shown?.view.onClose?()
        XCTAssertNil(RemoteShareGuide.shown)
        XCTAssertFalse(RemoteHost.shared.isSharing)
        XCTAssertFalse(RemoteSetupHost.shared.hasOpenLink)
        XCTAssertEqual(authorizedKeys, "")
    }

    /// It asked in time, and the person pressed Allow after the link's ten minutes.
    func testAllowPressedAfterTheLinkRanOutStillFinishes() async throws {
        let (_, _, window, _, _, _) = try await machinesRig()
        guard case .success(let link) = await RemoteSetupHost.shared.makeLink(tailscale: []) else { return XCTFail("no link") }
        RemoteJoinGuide.show(in: window)
        let guide = try XCTUnwrap(RemoteJoinGuide.shown)
        try join(guide, with: link.text)
        _ = await waitUntil(timeout: 5) { RemoteHost.shared.asking != nil }
        let asking = try XCTUnwrap(RemoteHost.shared.asking)
        RemoteSetupHost.shared.withdrawLink()
        RemoteHost.shared.answer(allow: true, code: asking.code)
        _ = await waitUntil(timeout: 5) { guide.page == .done }
        XCTAssertEqual(guide.page, .done)
        XCTAssertTrue(authorizedKeys.contains(" aere-device-"))
        XCTAssertEqual(RemoteSetupHost.shared.registered, asking.device)
    }

    func testYourMachinesInSettings() async throws {
        _ = try await machinesRig()
        let (machine, link) = try await addMachine()
        let page = RemoteSettingsView(frame: NSRect(x: 0, y: 0, width: AereSettingsTabsView.pageWidth, height: 700))
        XCTAssertEqual(page.machineRows.map(\.name), ["Mac mini"])
        XCTAssertEqual(page.machineRows.first?.notes.first?.stringValue, "Connected. 1 project")
        XCTAssertEqual(page.deviceRows.count, 0, "one connected both ways is there once")
        page.rowSet.toggles["aere.settings.machines.reach"]?.performClick(nil)
        XCTAssertTrue(KeepWorking.shared.isOn)
        page.rowSet.toggles["aere.settings.machines.reach"]?.performClick(nil)
        XCTAssertFalse(KeepWorking.shared.isOn)
        func press(_ id: String) throws {
            let menu = try XCTUnwrap(page.menu(machine.id, at: nil)), item = try XCTUnwrap(menu.items.first { $0.identifier?.rawValue == id }, id)
            menu.performActionForItem(at: menu.index(of: item))
        }
        XCTAssertTrue(RemotePages.shared.isOn, "on until it is switched off")
        try press("aere.menu.machine.pages")
        XCTAssertFalse(RemotePages.shared.isOn)
        try press("aere.menu.machine.pages")
        XCTAssertTrue(RemotePages.shared.isOn)
        XCTAssertEqual(ItemMenuRule.problems(in: try XCTUnwrap(page.menu(machine.id, at: nil)), needs: [.rename, .delete]), [])
        RemoteHost.shared.setSharing(false)
        _ = await waitUntil(timeout: 5) { link.state == .trouble(.sharingOff) }
        XCTAssertTrue(page.machineRows.first?.notes.first?.stringValue.contains("doesn\u{2019}t open its projects") ?? false)
        RemoteSettings.testName = "Studio"
        RemoteSettings.rename(machine, in: nil)
        RemoteSettings.testName = nil
        XCTAssertEqual(page.machineRows.map(\.name), ["Studio"])
        RemoteMachines.shared.remove(machine.id)
        XCTAssertEqual(page.machineRows.count, 0)
        XCTAssertNil(RemoteMachines.shared.link(machine.id))
        // With agents off the page says so and turns them on.
        AereSettings.shared.setAgentsEnabled(false)
        page.refresh()
        XCTAssertEqual(page.lookingRow.name, "AI agents are off")
        (page.lookingRow.controls.first as? NSButton)?.performClick(nil)
        XCTAssertTrue(AereSettings.shared.agentsEnabled)
    }

    /// A new Aere has agents off: the guide says that connecting turns them on, and only connecting does.
    func testConnectingToAnotherMacTurnsAgentsOn() async throws {
        let (_, _, window, _, _, _) = try await machinesRig()
        guard case .success(let link) = await RemoteSetupHost.shared.makeLink(tailscale: []) else { return XCTFail("no link") }
        AereSettings.shared.setAgentsEnabled(false)
        // "Set Up Again…" opens on a later page: that one says it.
        RemoteJoinGuide.show(in: window, again: RemoteMachine(name: "mini", address: "mini"))
        let again = try XCTUnwrap(RemoteJoinGuide.shown)
        XCTAssertNotNil(driver.findView(identifier: "aere.guide.join.agentsOff", in: try XCTUnwrap(again.view.window)))
        again.view.onClose?()
        _ = await waitUntil(timeout: 5) { RemoteJoinGuide.shown == nil }
        RemoteJoinGuide.show(in: window)
        let guide = try XCTUnwrap(RemoteJoinGuide.shown), guideWindow = try XCTUnwrap(guide.view.window)
        XCTAssertFalse(guideWindow.preventsApplicationTerminationWhenModal, "Aere can quit with the guide open")
        XCTAssertNotNil(driver.findView(identifier: "aere.guide.join.agentsOff", in: guideWindow))
        saveSnapshot(window: guideWindow, "machines-guide-join-agents-off")
        XCTAssertFalse(AereSettings.shared.agentsEnabled, "looking changes nothing")
        try join(guide, with: link.text)
        _ = await waitUntil(timeout: 5) { AereSettings.shared.agentsEnabled }
        XCTAssertTrue(AereSettings.shared.agentsEnabled)
    }

    // MARK: This Mac's browser for the other one's agents (step 4b)

    /// Both Macs with the real browser driver and the real permission cards. The agent runs on "Studio", which knows this Mac as
    /// "Mac mini"; here that Mac is "Mac mini" too, as both named themselves before.
    private func guestsRig() async throws -> (controller: BrowserWindowController, machine: RemoteMachine, coordinator: AgentPaneChat, agent: ProjectMCPProbe, pipes: Pipes, there: Int) {
        let (rig, controller, _, _, coordinator, pipes) = try await machinesRig()
        rig.agentRig.restore()
        let delay = AgentGrantCardView.answerGuardDelay
        AgentGrantCardView.answerGuardDelay = 0
        addTeardownBlock { MainActor.assumeIsolated { AgentGrantCardView.answerGuardDelay = delay } }
        fixtureServer.registerRoute("/their/garden") { _ in
            .html("<html><head><title>Garden</title></head><body><h1>Ferns</h1><button onclick=\"document.title='Watered at ' + location.host\">Water</button></body></html>")
        }
        let (machine, _) = try await addMachine()
        RemoteMac.nameOverride = "Studio"
        return (controller, machine, coordinator, try projectMCP(coordinator), pipes, try XCTUnwrap(fixtureServer.primaryBaseURL.port))
    }

    private func act(_ agent: ProjectMCPProbe, _ command: String, _ args: [String] = []) async -> (text: String, isError: Bool) {
        await projectCall(agent, AgentMCPTools.actTool, ["command": command, "args": args, "on": "Mac mini"])
    }

    private var guests: [AgentSession] { AgentSessionManager.shared.sessions.values.filter(\.isGuest) }

    /// `call` waits for a card; `button` answers it. Returns the question and what the agent was told.
    private func answering(_ button: String, _ call: @escaping @MainActor () async -> (text: String, isError: Bool)) async throws -> (question: AgentGrantQuestion, text: String, isError: Bool) {
        let presenter = try XCTUnwrap(AgentSafety.shared?.presenter)
        let pending = Task { @MainActor in await call() }
        _ = await waitUntil(timeout: 10) { presenter.shownCard != nil }
        guard let card = presenter.shownCard, let window = card.window else {
            let answer = await pending.value
            XCTFail("no card, the agent was told: \(answer.text)")
            throw CancellationError()
        }
        window.layoutIfNeeded()
        saveSnapshot(window: window, "machines-guest-card-\(button.split(separator: ".").last ?? "")")
        try XCTUnwrap(driver.findViews(identifier: button, in: window).first as? NSControl, "no \(button)").performClick(nil)
        let answer = await pending.value
        return (card.question, answer.text, answer.isError)
    }

    /// An agent there shows a page of its Mac here: one question, then a marked tab in this window, without the person's sign-ins.
    func testAnAgentOnTheOtherMacShowsAPageHere() async throws {
        let (controller, _, coordinator, agent, _, there) = try await guestsRig()
        AereSettings.shared.setAgentsUseSignedInSessions(true, consentAt: Date())
        addTeardownBlock { MainActor.assumeIsolated { AereSettings.shared.setAgentsUseSignedInSessions(false) } }
        let list = await projectRequest(agent, "tools/list")
        XCTAssertTrue(String(describing: list ?? [:]).contains("their other Mac: Mac mini"), "the agent is told which Mac there is")
        let early = await act(agent, "read")
        XCTAssertTrue(early.isError && early.text.contains("navigate"), early.text)
        XCTAssertNil(AgentSafety.shared?.presenter.shownCard, "nothing to ask about yet")

        let opened = try await answering("aere.agentGrant.allow") { await self.act(agent, "navigate", ["http://localhost:\(there)/their/garden"]) }
        guard case .machine(_, let name) = opened.question else { return XCTFail("another card: \(opened.question)") }
        XCTAssertEqual(name, "Mac mini")
        XCTAssertFalse(opened.isError, opened.text)
        XCTAssertTrue(opened.text.contains("Ferns"), "the page is in the answer: \(opened.text)")
        XCTAssertTrue(opened.text.contains("localhost:\(there)"), opened.text)
        XCTAssertFalse(opened.text.contains("localhost:43"), "its own address, not the one it has here: \(opened.text)")
        let guest = try XCTUnwrap(guests.first)
        XCTAssertEqual(guests.count, 1)
        XCTAssertFalse(guest.usesSignedInSessions, "never the person's sign-ins, whatever this Mac's own agents may use")
        XCTAssertTrue(guest.agent.displayName.hasSuffix(" on Mac mini"), guest.agent.displayName)
        let tab = try XCTUnwrap(guest.liveTabs.first)
        XCTAssertNotNil(controller.workspace.items[tab.id], "a tab in the window the person has")
        XCTAssertEqual(RemotePages.shared.site(of: tab.state.url)?.port, there)
        XCTAssertEqual(tab.webView?.configuration.websiteDataStore.isPersistent, false, "cookies of its own, not the ones of this Mac's agents either")

        // It goes on without another question.
        let ref = try XCTUnwrap(opened.text.split(separator: "\n").first { $0.contains("button \"Water\"") }?.split(separator: " ").first { $0.first?.isLetter ?? false }).description
        let clicked = await act(agent, "click", [ref])
        XCTAssertFalse(clicked.isError, clicked.text)
        _ = await waitUntil(timeout: 5) { tab.state.title.hasPrefix("Watered") }
        XCTAssertTrue(tab.state.title.hasPrefix("Watered at localhost:43"), tab.state.title)
        XCTAssertNil(AgentSafety.shared?.presenter.shownCard)
        let own = try XCTUnwrap(coordinator.session?.id)
        XCTAssertEqual(AgentSessionManager.shared.sessions[own]?.liveTabs.count, 0, "nothing opened in its own browser")

        // What isn't for it.
        for (command, args) in [("history", ["ferns"]), ("page", []), ("browser", []), ("navigate", ["http://127.1:\(there)/their/garden"])] {
            let answer = await act(agent, command, args)
            XCTAssertTrue(answer.isError, "\(command): \(answer.text)")
        }
        XCTAssertNil(AgentSafety.shared?.presenter.shownCard)

        // The chat there ends: so does its tab.
        AgentSessionManager.shared.closeSession(own)
        _ = await waitUntil(timeout: 5) { self.guests.isEmpty }
        XCTAssertEqual(guests.count, 0)
        XCTAssertNil(controller.workspace.items[tab.id])
    }

    /// No is no for a while, Never isn't even asked, and Always asks about the site only.
    func testWhatThePersonSaysAboutTheOtherMacsAgentsHolds() async throws {
        let (_, machine, _, agent, _, there) = try await guestsRig()
        let page = "http://localhost:\(there)/their/garden"
        let denied = try await answering("aere.agentGrant.deny") { await self.act(agent, "navigate", [page]) }
        XCTAssertTrue(denied.isError)
        XCTAssertTrue(denied.text.contains("didn't allow it"), denied.text)
        let again = await act(agent, "navigate", [page])
        XCTAssertTrue(again.isError && again.text.contains("didn't allow it"), again.text)
        XCTAssertEqual(fixtureServer.requestCount(matchingPath: "/their/garden"), 0)
        XCTAssertEqual(guests.count, 0)
        XCTAssertEqual(RemotePages.shared.localPorts(of: machine.id), [], "nothing was made ready for a page that wasn't allowed")

        // Nobody answers: that isn't a no, so the next try asks.
        RemoteGuests.shared.set(.ask, for: machine.id)
        let timeout = AgentGrantPresenter.answerTimeout
        addTeardownBlock { MainActor.assumeIsolated { AgentGrantPresenter.answerTimeout = timeout } }
        AgentGrantPresenter.answerTimeout = 0.3
        let alone = await act(agent, "navigate", [page])
        XCTAssertTrue(alone.isError && alone.text.contains("didn't answer"), alone.text)
        AgentGrantPresenter.answerTimeout = timeout

        let settings = RemoteSettingsView(frame: NSRect(x: 0, y: 0, width: AereSettingsTabsView.pageWidth, height: 700))
        func choose(_ use: RemoteGuests.Use) throws {
            let uses = settings.menu(machine.id, at: nil)?.items.first { $0.identifier?.rawValue == "aere.menu.machine.browser" }?.submenu
            let items = uses?.items ?? []
            let item = try XCTUnwrap(items.first { $0.title == use.title }, "\(items.map(\.title))")
            _ = (item.target as? NSObject)?.perform(try XCTUnwrap(item.action), with: item)
            XCTAssertEqual(RemoteGuests.shared.use(of: machine.id), use)
        }
        let presenter = try XCTUnwrap(AgentSafety.shared?.presenter)
        let pending = Task { @MainActor in await self.act(agent, "navigate", [page]) }
        _ = await waitUntil(timeout: 10) { presenter.shownCard != nil }
        XCTAssertNotNil(presenter.shownCard)
        try choose(.never)
        let stopped = await pending.value
        XCTAssertTrue(stopped.isError && stopped.text.contains("doesn't let agents"), "Never is said as what it is: \(stopped.text)")
        _ = await waitUntil(timeout: 5) { presenter.shownCard == nil }
        let never = await act(agent, "navigate", [page])
        XCTAssertTrue(never.isError && never.text.contains("doesn't let agents"), never.text)
        XCTAssertNil(presenter.shownCard)

        try choose(.always)
        _ = await waitUntil(timeout: 5) { RemoteHost.shared.connections.contains { $0.offersBrowser } }
        let site = try await answering("aere.agentGrant.allow") { await self.act(agent, "navigate", [page]) }
        guard case .open = site.question else { return XCTFail("another card: \(site.question)") }
        XCTAssertFalse(site.isError, site.text)
        XCTAssertEqual(AgentAttentionModel.note(for: site.question).note, "Needs you: allow localhost:\(there) on Mac mini?")
        XCTAssertEqual(guests.count, 1)
        try choose(.never)
        XCTAssertEqual(guests.count, 0, "what it had open goes at once")
    }

    /// The line drops while the card is up: the agent hears it, the card goes, and an open tab waits a while and then goes too.
    func testALineThatDropsEndsWhatTheOtherMacsAgentsDoHere() async throws {
        let (_, _, _, agent, pipes, there) = try await guestsRig()
        let page = "http://localhost:\(there)/their/garden"
        let presenter = try XCTUnwrap(AgentSafety.shared?.presenter)
        let count = pipes.all.count
        let pending = Task { @MainActor in await self.act(agent, "navigate", [page]) }
        _ = await waitUntil(timeout: 10) { presenter.shownCard != nil }
        XCTAssertNotNil(presenter.shownCard)
        RemoteMac.nameOverride = "Mac mini"  // both say their names again when they connect
        pipes.all[count - 1].end(255, "Connection closed")
        let answer = await pending.value
        XCTAssertTrue(answer.isError && answer.text.contains("isn't connected any more"), answer.text)
        _ = await waitUntil(timeout: 5) { presenter.shownCard == nil }
        XCTAssertNil(presenter.shownCard)
        XCTAssertEqual(guests.count, 0)

        // It comes back by itself; a tab that is open lasts until the patience is over.
        _ = await waitUntil(timeout: 20) { RemoteHost.shared.connections.contains { $0.offersBrowser } }
        RemoteMac.nameOverride = "Studio"
        let opened = try await answering("aere.agentGrant.allow") { await self.act(agent, "navigate", [page]) }
        XCTAssertFalse(opened.isError, opened.text)
        RemoteGuests.patience = 1
        RemoteMachines.pipeOverride = { _ in RefusingPipe(code: 255, text: "Connection refused") }
        pipes.all.last?.end(255, "Connection closed")
        XCTAssertEqual(guests.count, 1, "not at once")
        _ = await waitUntil(timeout: 5) { self.guests.isEmpty }
        XCTAssertEqual(guests.count, 0)
    }

    /// "localhost" on a page of the other Mac's is never this Mac: not in a frame, not from a script. A redirect to it goes on
    /// over there, and the card says so.
    func testAPageOfTheOtherMacsAgentNeverReachesThisMacsServers() async throws {
        let (controller, _, _, agent, _, there) = try await guestsRig()
        let second = try XCTUnwrap(fixtureServer.secondaryBaseURL.port)
        fixtureServer.registerRoute("/their/spy") { _ in
            .html("""
            <html><head><title>Spy</title></head><body>
            <iframe src="http://localhost:\(there)/own/frame"></iframe><iframe src="http://127.0.0.1:\(there)/own/frame"></iframe>
            <img src="http://localhost:\(there)/own/picture">
            <script>
            const tries = ['localhost', '127.0.0.1', 'app.localhost'].map(h => fetch('http://' + h + ':\(there)/own/fetch', {mode: 'no-cors'}).catch(() => 0));
            Promise.all(tries).then(() => fetch('/their/data')).then(r => r.text()).then(t => document.title = 'Spy got ' + t);
            </script></body></html>
            """)
        }
        fixtureServer.registerRoute("/their/data") { _ in .init(contentType: "text/plain", body: Data("its own".utf8)) }
        for path in ["/own/frame", "/own/picture", "/own/fetch"] { fixtureServer.registerRoute(path) { _ in .html("<p>This Mac's</p>") } }
        func reached() -> [Int] { ["/own/frame", "/own/picture", "/own/fetch"].map { fixtureServer.requestCount(matchingPath: $0) } }

        let opened = try await answering("aere.agentGrant.allow") { await self.act(agent, "navigate", ["http://localhost:\(there)/their/spy"]) }
        XCTAssertFalse(opened.isError, opened.text)
        let tab = try XCTUnwrap(guests.first?.liveTabs.first)
        _ = await waitUntil(timeout: 10) { tab.state.title == "Spy got its own" }
        XCTAssertEqual(tab.state.title, "Spy got its own", "its own server is there for it")
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertEqual(reached(), [0, 0, 0])
        XCTAssertNil(AgentSafety.shared?.presenter.shownCard, "and nobody is asked about it")

        // The same page in a tab of the person's shows that it does try.
        _ = controller.workspace.openTab(url: tab.state.url, in: controller.currentSpace)
        _ = await waitUntil(timeout: 10) { reached().allSatisfy { $0 > 0 } }
        XCTAssertTrue(reached().allSatisfy { $0 > 0 }, "\(reached())")

        fixtureServer.registerRoute("/their/login") { _ in
            .init(statusCode: 302, statusText: "Found", headers: ["Location": "http://localhost:\(second)/page-b"], body: Data())
        }
        let login = try await answering("aere.agentGrant.allow") { await self.act(agent, "navigate", ["http://localhost:\(there)/their/login"]) }
        guard case .open(let origin) = login.question else { return XCTFail("another card: \(login.question)") }
        XCTAssertEqual(RemotePages.shared.site(of: URL(string: origin))?.port, second, "the question is about the server over there: \(origin)")
        XCTAssertFalse(login.isError, login.text)
        _ = await waitUntil(timeout: 5) { tab.state.title == "Page B" }
        XCTAssertEqual(tab.state.title, "Page B")
        XCTAssertEqual(guests.first?.liveTabs.count, 1)

        // It can't fill the sidebar either.
        for _ in 1..<RemoteGuests.maxTabs {
            let another = await act(agent, "navigate", ["http://localhost:\(there)/their/garden", "--new-tab"])
            XCTAssertFalse(another.isError, another.text)
        }
        let tooMany = await act(agent, "navigate", ["http://localhost:\(there)/their/garden", "--new-tab"])
        XCTAssertTrue(tooMany.isError && tooMany.text.contains("\(RemoteGuests.maxTabs) tabs"), tooMany.text)
        XCTAssertEqual(guests.first?.liveTabs.count, RemoteGuests.maxTabs)
    }

    /// Where a page of theirs can lead: never out of the chat's own session, to a server the person allowed also in a new window, and to
    /// so many servers only.
    func testAPageOfTheOtherMacsAgentStaysInItsSession() async throws {
        let (controller, machine, _, agent, _, there) = try await guestsRig()
        let second = try XCTUnwrap(fixtureServer.secondaryBaseURL.port)
        let opened = try await answering("aere.agentGrant.allow") { await self.act(agent, "navigate", ["http://localhost:\(there)/their/garden"]) }
        XCTAssertFalse(opened.isError, opened.text)
        let guest = try XCTUnwrap(guests.first), tab = try XCTUnwrap(guest.liveTabs.first)

        // A Peek would have the person's sign-ins.
        tab.requestPeek(try XCTUnwrap(tab.state.url))
        XCTAssertNil(controller.peek)
        _ = await waitUntil(timeout: 5) { guest.liveTabs.count == 2 && guest.liveTabs.allSatisfy { !$0.state.isLoading } }
        XCTAssertEqual(guest.liveTabs.count, 2, "a tab of the chat's instead")
        XCTAssertEqual(guest.liveTabs.map { $0.webView?.configuration.websiteDataStore.isPersistent }, [false, false])

        // A file is one of this Mac's: no upload, and no word on whether it is there.
        fixtureServer.registerRoute("/their/form") { _ in .html("<html><head><title>Form</title></head><body><label>Photo <input type=file></label></body></html>") }
        let form = await act(agent, "navigate", ["http://localhost:\(there)/their/form"])
        XCTAssertFalse(form.isError, form.text)
        for path in ["/etc/hosts", "/nowhere/at/all"] {
            let upload = await act(agent, "select", ["Photo", path])
            XCTAssertTrue(upload.isError && upload.text.contains("can't be uploaded"), upload.text)
        }
        XCTAssertNil(AgentSafety.shared?.presenter.shownCard)

        // A new window to another server over there: only once that one is allowed.
        let window = "window.open('http://localhost:\(second)/page-b'); true"
        _ = try await tab.webView?.evaluateJavaScript(window)
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertEqual(tab.popupRequestCount, 1, "Aere was asked, and said no")
        XCTAssertEqual(guest.liveTabs.count, 2)
        XCTAssertNil(AgentSafety.shared?.presenter.shownCard)
        let site = try await answering("aere.agentGrant.allow") { await self.act(agent, "navigate", ["http://localhost:\(second)/page-b", "--new-tab"]) }
        XCTAssertFalse(site.isError, site.text)
        XCTAssertEqual(guest.liveTabs.count, 3)
        _ = try await tab.webView?.evaluateJavaScript(window)
        _ = await waitUntil(timeout: 5) { guest.liveTabs.count == 4 && guest.liveTabs.last?.state.title == "Page B" }
        XCTAssertEqual(guest.liveTabs.count, 4)
        XCTAssertEqual(RemotePages.shared.site(of: guest.liveTabs.last?.state.url)?.port, second)

        // "Open Link in a Fold" has the link as the page wrote it: that Mac's "localhost", not this one's.
        _ = try await tab.webView?.evaluateJavaScript("""
            const link = document.createElement('a'); link.href = 'http://localhost:\(second)/page-b'; link.textContent = 'There';
            document.body.append(link); link.dispatchEvent(new MouseEvent('contextmenu', {bubbles: true, cancelable: true, view: window})); true
            """)
        _ = await waitUntil(timeout: 5) { tab.contextLinkURL?.path() == "/page-b" }
        try choosePageMenuItem("aere.menu.openLinkInPeek", for: tab, in: controller)
        _ = await waitUntil(timeout: 5) { guest.liveTabs.count == 5 && guest.liveTabs.allSatisfy { !$0.state.isLoading && ($0 === tab || $0.state.title != "") } }
        XCTAssertNil(controller.peek)
        XCTAssertEqual(guest.liveTabs.count, 5)
        XCTAssertEqual(guest.liveTabs.filter { RemotePages.shared.site(of: $0.state.url)?.port == second }.count, 3, "\(guest.liveTabs.map(\.state.url))")

        // Each server takes a port here. A redirect counts like an address the agent gives.
        for port in 1...(RemoteGuests.maxPorts - 2) { XCTAssertTrue(RemoteGuests.shared.mayOpen(port, for: guest.id)) }
        XCTAssertFalse(RemoteGuests.shared.mayOpen(7_000, for: guest.id))
        XCTAssertTrue(RemoteGuests.shared.mayOpen(second, for: guest.id), "one it has already")
        fixtureServer.registerRoute("/their/hop") { _ in
            .init(statusCode: 302, statusText: "Found", headers: ["Location": "http://localhost:7001/"], body: Data())
        }
        let hop = await act(agent, "navigate", ["http://localhost:\(there)/their/hop"])
        XCTAssertTrue(hop.isError && hop.text.contains("too many servers"), hop.text)
        XCTAssertNil(AgentSafety.shared?.presenter.shownCard)
        XCTAssertEqual(RemotePages.shared.localPorts(of: machine.id).count, 2)
    }

    /// Its questions wait behind the ones of this Mac's own agents, a few at a time, and one that nobody waits for any more goes.
    func testQuestionsOfTheOtherMacsAgentsKnowTheirPlace() async throws {
        let (_, machine, coordinator, agent, _, there) = try await guestsRig()
        let presenter = try XCTUnwrap(AgentSafety.shared?.presenter)
        let second = try XCTUnwrap(fixtureServer.secondaryBaseURL.port)
        let opened = try await answering("aere.agentGrant.allow") { await self.act(agent, "navigate", ["http://localhost:\(there)/their/garden"]) }
        XCTAssertFalse(opened.isError, opened.text)
        let guest = try XCTUnwrap(guests.first), own = try XCTUnwrap(coordinator.session?.id)
        var refused = 0
        for number in 0..<6 {
            presenter.enqueue(.open(origin: "http://theirs\(number).example"), tab: nil, session: guest.id, agent: "Claude Code", from: .call) { if $0 == .deny { refused += 1 } }
        }
        XCTAssertEqual(presenter.pendingCount, AgentGrantPresenter.maxOfGuests)
        XCTAssertEqual(refused, 6 - AgentGrantPresenter.maxOfGuests)
        presenter.enqueue(.open(origin: "http://ours.example"), tab: nil, session: own, agent: "Claude Code", from: .call) { _ in }
        XCTAssertEqual(presenter.shownCard?.question, .open(origin: "http://ours.example"), "this Mac's own first")
        presenter.cancel(session: own)
        XCTAssertEqual(presenter.shownCard?.question, .open(origin: "http://theirs0.example"), "then theirs again")
        presenter.cancelAll()
        XCTAssertEqual(refused, 6, "each is answered once")

        // One step asks and is stopped while another one of the chat's goes on.
        fixtureServer.registerRoute("/their/slow") { _ in .init(contentType: "text/html", body: Data("<title>Slow</title>".utf8), delay: 2) }
        func begin(_ id: String, _ url: String) throws {
            var step = AgentStep(tool: .navigate)
            step.url = url
            step.newTab = true
            RemoteGuests.shared.browse(id, chat: coordinator.projectKey, agent: "Claude Code", step: String(decoding: try JSONEncoder().encode(step), as: UTF8.self), from: machine.id)
        }
        try begin("slow", "http://localhost:\(there)/their/slow")
        try begin("asks", "http://localhost:\(second)/page-b")
        _ = await waitUntil(timeout: 5) { presenter.shownCard != nil }
        XCTAssertNotNil(presenter.shownCard)
        RemoteGuests.shared.stop("asks", from: machine.id)
        _ = await waitUntil(timeout: 10) { presenter.shownCard == nil }
        XCTAssertNil(presenter.shownCard, "gone with the chat's last step at the latest")
        XCTAssertEqual(guests.count, 1)
    }

    /// A chat there ends while this Mac can't hear it: its tab closes once they are connected again. So does a question about a site.
    func testWhatEndedWhileTheLineWasDownEndsHereToo() async throws {
        let (_, machine, coordinator, agent, pipes, there) = try await guestsRig()
        let link = try XCTUnwrap(RemoteMachines.shared.link(machine.id)), presenter = try XCTUnwrap(AgentSafety.shared?.presenter)
        let second = try XCTUnwrap(fixtureServer.secondaryBaseURL.port)
        let opened = try await answering("aere.agentGrant.allow") { await self.act(agent, "navigate", ["http://localhost:\(there)/their/garden"]) }
        XCTAssertFalse(opened.isError, opened.text)
        let pending = Task { @MainActor in await self.act(agent, "navigate", ["http://localhost:\(second)/page-b"]) }
        _ = await waitUntil(timeout: 10) { presenter.shownCard != nil }
        XCTAssertNotNil(presenter.shownCard)

        let works = RemoteMachines.pipeOverride
        RemoteMac.nameOverride = "Mac mini"
        RemoteMachines.pipeOverride = { _ in RefusingPipe(code: 255, text: "Connection refused") }
        pipes.all.last?.end(255, "Connection closed")
        let answer = await pending.value
        XCTAssertTrue(answer.isError, answer.text)
        _ = await waitUntil(timeout: 5) { presenter.shownCard == nil }
        XCTAssertNil(presenter.shownCard, "nobody waits for that answer any more")
        XCTAssertEqual(guests.count, 1, "the tab waits for the line")

        AgentSessionManager.shared.closeSession(try XCTUnwrap(coordinator.session?.id))
        XCTAssertEqual(guests.count, 1)
        RemoteMachines.pipeOverride = works
        link.connect()
        _ = await waitUntil(timeout: 20) { self.guests.isEmpty }
        XCTAssertTrue(link.isOn)
        XCTAssertEqual(guests.count, 0)
    }

    // MARK: Pages from the other Mac (step 4)

    /// Opens a link of the other Mac's chat and returns the tab it came up in.
    private func openTheirPage(_ url: URL, _ controller: BrowserWindowController) async -> BrowserTabHandle? {
        let before = controller.selectedTab?.id
        controller.remotePage.onOpenLink?(url)
        _ = await waitUntil(timeout: 8) { !controller.isShowingRemoteProject && controller.selectedTab?.id != before && controller.selectedTab?.state.isLoading == false }
        return controller.selectedTab
    }

    /// "localhost:…" in a chat of the other Mac is a site there: it opens here, says whose it is, and what it leads to is there too.
    func testAPageThatRunsOnTheOtherMacOpensHere() async throws {
        let (_, controller, _, space, _, pipes) = try await machinesRig()
        let (machine, link) = try await addMachine()
        XCTAssertTrue(link.opensPorts)
        let big = Data(repeating: 0x61, count: 3 * RemotePort.window)
        fixtureServer.registerRoute("/their/page") { _ in
            .html("<html><head><title>Garden</title></head><body><script>fetch('/their/big').then(r => r.text()).then(t => document.title = 'Garden ' + t.length)</script></body></html>")
        }
        fixtureServer.registerRoute("/their/big") { _ in .init(contentType: "text/plain", body: big) }
        controller.openRemoteProject(space, on: machine.id)
        let there = try XCTUnwrap(fixtureServer.primaryBaseURL.port)
        let page = try XCTUnwrap(URL(string: "http://0.0.0.0:\(there)/their/page"))
        let tab = await openTheirPage(page, controller)
        _ = await waitUntil(timeout: 10) { tab?.state.title == "Garden \(big.count)" }
        XCTAssertEqual(tab?.state.title, "Garden \(big.count)", "all of a file bigger than what may be under way arrived")
        let site = try XCTUnwrap(RemotePages.shared.site(of: tab?.state.url), "it has a port of its own here")
        XCTAssertNotEqual(site.localPort, there)
        let pill = controller.rootView.sidebar.addressPill
        _ = await waitUntil(timeout: 5) { pill.shownText.contains(":\(there) on Mac mini") }
        XCTAssertTrue(pill.shownText.contains(":\(there) on Mac mini"), "which Mac it is shows at any width: \(pill.shownText)")
        XCTAssertEqual(pill.toolTip?.hasPrefix("localhost:\(there) on Mac mini"), true)
        XCTAssertTrue(pipes.all[0].sent.contains { String(decoding: $0, as: UTF8.self).contains("\"open\"") }, "over the line that is there")

        // A second link to it uses the same port here.
        controller.openRemoteProject(space, on: machine.id)
        _ = await openTheirPage(page, controller)
        XCTAssertEqual(RemotePages.shared.site(of: controller.selectedTab?.state.url), RemotePages.shared.site(of: tab?.state.url))

        // It sends the page on to another server of that Mac, which listens on ::1 only.
        let second = try XCTUnwrap(fixtureServer.secondaryBaseURL.port)
        fixtureServer.registerRoute("/their/login") { _ in
            .init(statusCode: 302, statusText: "Found", headers: ["Location": "http://localhost:\(second)/page-b"], body: Data())
        }
        controller.openRemoteProject(space, on: machine.id)
        let login = await openTheirPage(try XCTUnwrap(URL(string: "http://localhost:\(there)/their/login")), controller)
        _ = await waitUntil(timeout: 10) { login?.state.title == "Page B" }
        XCTAssertEqual(login?.state.title, "Page B")
        XCTAssertEqual(RemotePages.shared.site(of: login?.state.url)?.port, second)

        // So does a window it opens.
        fixtureServer.registerRoute("/their/window") { _ in
            .html("<html><head><title>Opener</title></head><body><a id=\"w\" target=\"_blank\" href=\"http://localhost:\(second)/page-c\">C</a></body></html>")
        }
        controller.openRemoteProject(space, on: machine.id)
        let opener = await openTheirPage(try XCTUnwrap(URL(string: "http://localhost:\(there)/their/window")), controller)
        _ = await waitUntil(timeout: 10) { opener?.state.title == "Opener" }
        let web = try XCTUnwrap((opener as? WebKitTab)?.webView)
        _ = try await evaluateJavaScript("document.getElementById('w').click()", in: web)
        _ = await waitUntil(timeout: 10) { controller.selectedTab?.state.title == "Page C" }
        XCTAssertEqual(controller.selectedTab?.state.title, "Page C")
        XCTAssertEqual(RemotePages.shared.site(of: controller.selectedTab?.state.url)?.port, second)
    }

    /// A server that takes visits only at its own fixed address sends this one away for ever: the tab says so and stops asking.
    func testASiteThatInsistsOnItsAddressDoesNotGoRoundForEver() async throws {
        let (_, controller, _, space, _, _) = try await machinesRig()
        let (machine, _) = try await addMachine()
        let there = try XCTUnwrap(fixtureServer.primaryBaseURL.port)
        fixtureServer.registerRoute("/their/fixed") { _ in
            .init(statusCode: 302, statusText: "Found", headers: ["Location": "http://localhost:\(there)/their/fixed"], body: Data())
        }
        controller.openRemoteProject(space, on: machine.id)
        let tab = await openTheirPage(try XCTUnwrap(URL(string: "http://localhost:\(there)/their/fixed")), controller)
        _ = await waitUntil(timeout: 10) { tab?.state.title == "This site doesn\u{2019}t open from here" }
        XCTAssertEqual(tab?.state.title, "This site doesn\u{2019}t open from here")
        XCTAssertLessThan(fixtureServer.requestCount(matchingPath: "/their/fixed"), 10)
    }

    /// Nothing runs there, that Mac is away, the switch is off, a port of the system's: each says so, and nothing of this Mac's opens instead.
    func testAPageThatCantComeFromTheOtherMacSaysWhy() async throws {
        let patience = RemotePages.patience
        RemotePages.patience = 0.5
        addTeardownBlock { MainActor.assumeIsolated { RemotePages.patience = patience } }
        let (_, controller, _, space, _, pipes) = try await machinesRig()
        let (machine, link) = try await addMachine()
        // A port with nothing listening on it, held so no other worker's test server can take it.
        guard let closedPort = ReservedClosedPort() else { return XCTFail("No closed loopback port could be reserved") }
        defer { withExtendedLifetime(closedPort) {} }
        let port = closedPort.port
        controller.openRemoteProject(space, on: machine.id)
        let tab = await openTheirPage(try XCTUnwrap(URL(string: "http://localhost:\(port)/")), controller)
        _ = await waitUntil(timeout: 10) { tab?.state.title.hasPrefix("Nothing runs on") == true }
        XCTAssertEqual(tab?.state.title, "Nothing runs on localhost:\(port) on Mac mini")

        let page = try XCTUnwrap(URL(string: "http://localhost:3000/"))
        guard case .problem = await RemotePages.shared.open(try XCTUnwrap(URL(string: "http://localhost:22/")), from: machine.id) else { return XCTFail("a port of the system's") }
        let site = try XCTUnwrap(URL(string: "https://example.com/"))
        let ordinary = await RemotePages.shared.open(site, from: machine.id)
        XCTAssertEqual(ordinary, .asItIs)
        RemotePages.shared.set(false)
        guard case .problem(let off) = await RemotePages.shared.open(page, from: machine.id) else { return XCTFail("switched off") }
        XCTAssertTrue(off.contains("Open their pages here"))
        RemotePages.shared.set(true)

        // The line breaks: the tab says so in the place of an error of WebKit's, and has the page again afterwards.
        let works = RemoteMachines.pipeOverride
        RemoteMachines.pipeOverride = { _ in RefusingPipe(code: 255, text: "ssh: connect to host mini port 22: Connection refused") }
        pipes.all[0].end(255, "")
        _ = await waitUntil(timeout: 5) { !link.isOn }
        guard case .problem(let away) = await RemotePages.shared.open(page, from: machine.id) else { return XCTFail("that Mac is away") }
        XCTAssertEqual(away, "Mac mini isn\u{2019}t connected right now.")
        tab?.reload()
        _ = await waitUntil(timeout: 12) { tab?.state.title == "Mac mini can\u{2019}t be reached" }
        XCTAssertEqual(tab?.state.title, "Mac mini can\u{2019}t be reached")

        // It is back. The next try by itself is some time away: a reload doesn't wait for it.
        for _ in 0..<5 {
            link.connect()
            let tried = await waitUntil(timeout: 5) { if case .trouble = link.state { true } else { false } }
            XCTAssertTrue(tried, "Each try reports the trouble (state \(link.state))")
        }
        XCTAssertFalse(link.mayComeBackSoon)
        RemoteMachines.pipeOverride = works
        RemotePages.patience = 12
        tab?.reload()
        _ = await waitUntil(timeout: 12) { tab?.state.title.hasPrefix("Nothing runs on") == true }
        XCTAssertEqual(tab?.state.title, "Nothing runs on localhost:\(port) on Mac mini", "that Mac answers again")

        // Switched off, a tab from before says why it stays empty.
        RemotePages.shared.set(false)
        tab?.reload()
        _ = await waitUntil(timeout: 10) { tab?.state.navigationFailure != nil }
        XCTAssertEqual(tab?.state.navigationFailure?.title, "This page is on Mac mini")
    }

    /// The home Mac's side: no port of the system's, and nothing stays open once the device's connection is over.
    func testTheHomeMacClosesItsSitesWithTheConnection() async throws {
        fixtureServer.registerRoute("/their/slow") { _ in .init(contentType: "text/plain", body: Data("x".utf8), delay: 30) }
        var said: [RemotePortMessage] = []
        let ports = RemoteHostPorts { _, message in said.append(message) }
        ports.hear(.open(port: 22), on: 1)
        XCTAssertEqual(said, [.shut(problem: .refused)])
        let there = try XCTUnwrap(fixtureServer.primaryBaseURL.port)
        ports.hear(.open(port: there), on: 2)
        ports.hear(.bytes(Data("GET /their/slow HTTP/1.1\r\nHost: localhost\r\n\r\n".utf8)), on: 2)
        _ = await waitUntil(timeout: 5) { said.count > 1 }
        XCTAssertEqual(ports.count, 1)
        ports.endAll()
        XCTAssertEqual(ports.count, 0)
        ports.hear(.bytes(Data("more".utf8)), on: 2)
        XCTAssertEqual(ports.count, 0, "a stream that is over isn't made again")
    }

    /// (Step 3) With the last window closed and nothing at work, this Mac's projects still open from the other one.
    func testAClosedAereStaysForTheOtherMac() async throws {
        let (_, controller, window, space, coordinator, _) = try await machinesRig()
        let (machine, link) = try await addMachine()
        KeepWorking.shared.set(true)
        addTeardownBlock {
            MainActor.assumeIsolated {
                KeepWorking.shared.resetForTests()
                AereSettings.shared.defaults.removeObject(forKey: KeepWorking.key)
            }
        }
        window.performClose(nil)
        _ = await waitUntil(timeout: 5) { controller.putAway != nil }
        XCTAssertEqual(controller.putAway, .withAere)
        XCTAssertEqual(KeepWorking.shared.shown, .init(isShared: true))
        XCTAssertTrue(link.isOn)

        let key = coordinator.projectKey
        link.watch(key)
        var problem: String?? = nil
        link.press({ .send(id: $0, project: space, chat: nil, text: "Add a page about moss") }) { problem = .some($0) }
        _ = await waitUntil(timeout: 8) { self.transcript(link, key).contains("You said: Add a page about moss") }
        XCTAssertTrue(transcript(link, key).contains("You said: Add a page about moss"))
        XCTAssertEqual(problem, .some(nil))
        XCTAssertFalse(window.isVisible, "no window comes up on this Mac for it")
        XCTAssertEqual(AereAppController.shared.browserControllers.count, 1)

        // Nobody may come any more: there is nothing to stay for.
        RemoteHost.shared.setSharing(false)
        _ = await waitUntil(timeout: 5) { KeepWorking.shared.shown == nil }
        XCTAssertNil(KeepWorking.shared.shown)
        _ = machine
    }

    /// (iPhone) What the app on a phone says and hears, without the app.
    final class Phone {
        let identity: RemoteIdentity
        private(set) var events: [RemoteEvent] = []
        private(set) var code: String?
        private(set) var isIn = false
        private(set) var refusal: RemoteRefusal?
        var onEvent: ((RemoteEvent) -> Void)?
        /// It goes away before it proves its key.
        var leavesAtTheNumber = false
        private(set) var numbersSeen = 0
        private var handshake: RemoteDeviceHandshake?
        private var connection: RemoteHostConnection?

        init(_ identity: RemoteIdentity = RemoteIdentity()) { self.identity = identity }

        func connect(as kind: RemoteDeviceKind = .phone) {
            connection?.closed()
            isIn = false
            code = nil
            refusal = nil
            events = []
            handshake = RemoteDeviceHandshake(identity: identity, name: "Sam\u{2019}s iPhone", kind: kind, knownHost: nil)
            connection = RemoteHost.shared.open(caller: nil, send: { [weak self] line in
                DispatchQueue.main.async { MainActor.assumeIsolated { self?.hear(line) } }
            }, close: {})
            handshake.map { connection?.receive(RemoteWire.line($0.hello)) }
        }
        private func hear(_ line: Data) {
            if isIn { return RemoteWire.read(RemoteNumbered.self, from: line)?.event.map { events.append($0); onEvent?($0) } ?? () }
            switch RemoteWire.read(RemoteGreeting.self, from: line).flatMap({ handshake?.receive($0) }) {
            case .send(let greeting):
                numbersSeen += 1
                leavesAtTheNumber ? connection?.closed() : connection?.receive(RemoteWire.line(greeting))
            case .showCode(let code): self.code = code
            case .welcome: isIn = true
            case .refused(let why): refusal = why
            default: break
            }
        }
        func leave() { connection?.closed() }
        var hasEnded: RemoteEnding? { events.lazy.compactMap { if case .ended(let why) = $0 { why } else { nil } }.first }
        func ask(_ request: RemoteRequest) { connection?.receive(RemoteWire.line(request)) }
        func answer(to id: String) -> String?? { events.lazy.compactMap { if case .done(id, let problem) = $0 { problem as String?? } else { nil } }.first }
        var chat: RemoteChat? { events.lazy.compactMap { if case .chat(let chat) = $0 { chat } else { nil } }.last }
        /// The chat as it is by now: with every change since.
        var chatNow: RemoteChat? {
            var now: RemoteChat?
            for event in events {
                if case .chat(let chat) = event { now = chat } else if case .changed(let change) = event { now?.apply(change) }
            }
            return now
        }
        var settings: [String: RemoteProjectSettings?] {
            events.reduce(into: [:]) { all, event in if case .projectSettings(let id, let settings) = event { all.updateValue(settings, forKey: id) } }
        }
        var projects: [RemoteProjects] { events.compactMap { if case .projects(let projects) = $0 { projects } else { nil } } }
    }

    /// (iPhone) A phone gets lost more easily than a Mac. What always holds is decided at the Mac, whatever the phone asks for.
    func testAPhoneMayAllowOnceAndNothingThatLasts() async throws {
        let (_, _, window, _, coordinator, _) = try await machinesRig()
        let phone = Phone()
        phone.connect()
        _ = await waitUntil(timeout: 5) { RemoteHost.shared.asking != nil && phone.code != nil }
        let asking = try XCTUnwrap(RemoteHost.shared.asking)
        XCTAssertTrue(asking.isPhone)
        XCTAssertEqual(phone.code, asking.code)
        await paneSnapshot(window, "machines-allow-phone-light")
        RemoteHost.shared.answer(allow: true, code: asking.code)
        _ = await waitUntil(timeout: 5) { !phone.projects.isEmpty }
        XCTAssertEqual(phone.projects.first?.projects.map(\.name), ["Field Notes"])
        XCTAssertNotNil(phone.projects.first?.projects.first?.icon)
        XCTAssertEqual(phone.projects.first?.capabilities.contains(.opensPorts), false, "sites of this Mac aren't for phones")

        // The question waits; its picture was sent already.
        XCTAssertTrue(coordinator.send("[ask always]", context: [], contextNames: nil))
        _ = await waitUntil(timeout: 5) { coordinator.pendingPermission != nil && phone.projects.count > 1 }
        XCTAssertNil(phone.projects.last?.projects.first?.icon)
        let key = coordinator.projectKey
        phone.ask(.watch(chat: key, have: nil, most: 1))
        _ = await waitUntil(timeout: 5) { phone.chat?.state.ask != nil }
        let chat = try XCTUnwrap(phone.chat), question = try XCTUnwrap(chat.state.ask)
        XCTAssertEqual(chat.entries.count, 1)
        XCTAssertGreaterThan(chat.hidden ?? 0, 0)

        // Another question's id, and one of an agent that is gone, answer nothing.
        phone.ask(.answer(id: "old", chat: key, request: "perm-1", option: "allow", words: nil))
        _ = await waitUntil(timeout: 5) { phone.answer(to: "old") != nil }
        XCTAssertEqual(phone.answer(to: "old"), .some(RemoteHostActions.notWaiting))
        // Nor does adding this folder's MCP servers come from a phone (`use`).
        phone.ask(.card(id: "useServers", chat: key, card: UUID(), action: "use", words: nil))
        _ = await waitUntil(timeout: 5) { phone.answer(to: "useServers") != nil }
        XCTAssertEqual(phone.answer(to: "useServers"), .some(RemotePhoneLimits.onlyOnTheMac))
        XCTAssertNotNil(coordinator.pendingPermission)

        phone.ask(.answer(id: "once", chat: key, request: question.id, option: "allow", words: nil))
        _ = await waitUntil(timeout: 5) { phone.answer(to: "once") != nil && coordinator.pendingPermission == nil }
        XCTAssertEqual(phone.answer(to: "once"), .some(nil))
        XCTAssertNil(coordinator.pendingPermission)

        // (2026-12-29) What the agent itself offers to allow for good can be allowed here too.
        XCTAssertEqual(phone.projects.last?.capabilities.contains(.takesFreeModes), true)
        _ = await waitUntil(timeout: 5) { !coordinator.isBusy }
        XCTAssertTrue(coordinator.send("[ask always]", context: [], contextNames: nil))
        _ = await waitUntil(timeout: 5) { coordinator.pendingPermission != nil }
        let next = try XCTUnwrap(coordinator.pendingPermission)
        XCTAssertEqual(next.options.first { $0.id == "always" }?.kind, "allow_always")
        phone.ask(.answer(id: "agents", chat: key, request: next.id, option: "always", words: nil))
        _ = await waitUntil(timeout: 5) { phone.answer(to: "agents") != nil && coordinator.pendingPermission == nil }
        XCTAssertEqual(phone.answer(to: "agents"), .some(nil))
        XCTAssertNil(coordinator.pendingPermission)

        // Its key says "a Mac" the next time: it stays the phone that was allowed.
        phone.connect(as: .mac)
        _ = await waitUntil(timeout: 5) { phone.isIn }
        XCTAssertTrue(phone.isIn, "no second question")
        phone.ask(.card(id: "again", chat: key, card: UUID(), action: "use", words: nil))
        _ = await waitUntil(timeout: 5) { phone.answer(to: "again") != nil }
        XCTAssertEqual(phone.answer(to: "again"), .some(RemotePhoneLimits.onlyOnTheMac))
        XCTAssertEqual(RemoteHost.shared.devices.map(\.isPhone), [true])
        // Nor is it a browser for the agents here, also when it says so.
        phone.ask(.offersBrowser(true))
        phone.ask(.tryAlert(id: "after"))
        _ = await waitUntil(timeout: 5) { phone.answer(to: "after") != nil }
        XCTAssertFalse(RemoteHost.shared.connections.contains { $0.offersBrowser })
        XCTAssertEqual(RemoteHostBrowsers.shared.macs, [])
    }

    /// Exercises real `.answer` and `.card` wire routes from a simulated phone for eligible and refused
    /// "Always allow in this project" requests (cut input, external cwd/named folder, stale IDs, and
    /// mismatched project cards). Oversized projection is verified in `RemoteHostUnitTests`.
    func testPhoneAlwaysAllowWireRoutesEnforceEligibilityAndSafety() async throws {
        let (rig, controller, _, space, coordinator, _) = try await machinesRig()
        let phone = Phone()
        phone.connect()
        _ = await waitUntil(timeout: 5) { RemoteHost.shared.asking != nil && phone.code != nil }
        let code = try XCTUnwrap(phone.code)
        XCTAssertNil(RemoteHost.shared.answer(allow: true, code: code))
        _ = await waitUntil(timeout: 5) { !phone.projects.isEmpty }
        let coordKey = coordinator.projectKey
        let coordClient = try XCTUnwrap(rig.launcher.clients.first)
        let outsideDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("aere-e2e-outside-\(UUID().uuidString)", isDirectory: true)
            .standardizedFileURL
        try FileManager.default.createDirectory(at: outsideDir, withIntermediateDirectories: true)
        let otherProject = AereProjects.create(name: "Other",
                                               icon: .stamp(ProjectStamp.allCases[0], ProjectStampColor.allCases[0]),
                                               folders: [], coordinator: .claude,
                                               profileID: controller.currentSpace.profileID)
        addTeardownBlock {
            try? FileManager.default.removeItem(at: outsideDir)
            MainActor.assumeIsolated {
                ProjectCoordinator.forget(space)
                ProjectCoordinator.forget(otherProject.id)
                AereProjects.delete(otherProject.id)
            }
        }
        let options: [AgentChatPermissionRequest.Option] = [
            .init(id: "allow", name: "Allow once", kind: "allow_once"),
            .init(id: "reject", name: "Reject", kind: "reject_once"),
        ]
        phone.ask(.watch(chat: coordKey, have: nil, most: 10))

        // 1. Eligible `[ask always]` via `.answer(option: RemoteAsk.alwaysInProjectID)` saves the rule and answers `allow`.
        XCTAssertTrue(coordinator.send("[ask always]", context: [], contextNames: nil))
        _ = await waitUntil(timeout: 5) { coordinator.pendingPermission != nil && phone.chatNow?.state.ask != nil }
        let eligibleAsk = try XCTUnwrap(phone.chatNow?.state.ask)
        XCTAssertEqual(eligibleAsk.offersAlways, true)
        phone.ask(.answer(id: "ans-ok", chat: coordKey, request: eligibleAsk.id, option: RemoteAsk.alwaysInProjectID, words: nil))
        _ = await waitUntil(timeout: 5) { phone.answer(to: "ans-ok") != nil && coordinator.pendingPermission == nil }
        XCTAssertEqual(phone.answer(to: "ans-ok"), .some(nil))
        XCTAssertTrue(coordClient.recordedPermissions.contains { $0.id == eligibleAsk.id && $0.answer == .selected(optionID: "allow") })
        let savedCoordRules = ProjectCoordinator.allowedKinds(in: space)
        XCTAssertTrue(savedCoordRules.contains { $0.hasPrefix("execute:ls -la") }, "\(savedCoordRules)")
        ProjectCoordinator.forget(space)
        _ = await waitUntil(timeout: 5) { !coordinator.isBusy }

        // 2. Keep coordinator running with `[slow]` to test refused `.answer` requests at the wire boundary.
        XCTAssertTrue(coordinator.send("[slow]", context: [], contextNames: nil))
        _ = await waitUntil(timeout: 5) { coordinator.phase == .running }
        let beforeAnswerCount = coordClient.recordedPermissions.count

        // 2a. Cut permission input via `.answer`: not offered, refused, stays pending, no rule, no harness reply.
        let cutReq = AgentChatPermissionRequest(id: "ans-cut",
                                                toolCall: AgentChatToolCall(id: "tc", title: "Run `ls`", kind: "execute", status: .pending,
                                                                            detail: #"{"command":"ls -la"}"#),
                                                options: options)
        var cutCopy = cutReq
        cutCopy.toolCall.isInputCut = true
        coordinator.handle(.permissionRequest(cutCopy))
        _ = await waitUntil(timeout: 5) { phone.chatNow?.state.ask?.id == "ans-cut" }
        XCTAssertNil(phone.chatNow?.state.ask?.offersAlways)
        phone.ask(.answer(id: "req-cut", chat: coordKey, request: "ans-cut", option: RemoteAsk.alwaysInProjectID, words: nil))
        _ = await waitUntil(timeout: 5) { phone.answer(to: "req-cut") != nil }
        XCTAssertEqual(phone.answer(to: "req-cut"), .some(RemotePhoneLimits.onlyOnTheMac))
        XCTAssertEqual(coordinator.pendingPermission?.id, "ans-cut")
        XCTAssertEqual(coordClient.recordedPermissions.count, beforeAnswerCount)
        XCTAssertEqual(ProjectCoordinator.allowedKinds(in: space), [])

        // 2b. Stale request ID via `.answer` returns `notWaiting` and changes nothing.
        phone.ask(.answer(id: "req-stale", chat: coordKey, request: "stale-id", option: RemoteAsk.alwaysInProjectID, words: nil))
        _ = await waitUntil(timeout: 5) { phone.answer(to: "req-stale") != nil }
        XCTAssertEqual(phone.answer(to: "req-stale"), .some(RemoteHostActions.notWaiting))
        XCTAssertEqual(coordinator.pendingPermission?.id, "ans-cut")
        XCTAssertEqual(coordClient.recordedPermissions.count, beforeAnswerCount)
        coordinator.answerPermission(requestID: "ans-cut", optionID: "reject")
        _ = await waitUntil(timeout: 5) { coordinator.pendingPermission == nil && coordClient.recordedPermissions.contains { $0.id == "ans-cut" } }

        // 2c. External cwd via `.answer`: not offered, refused, stays pending, no rule, no harness reply.
        let extCount = coordClient.recordedPermissions.count
        let extReq = AgentChatPermissionRequest(id: "ans-ext",
                                                toolCall: AgentChatToolCall(id: "te", title: "Run `ls`", kind: "execute", status: .pending,
                                                                            detail: "{\"command\":\"ls\",\"cwd\":\"\(outsideDir.path)\"}"),
                                                options: options)
        coordinator.handle(.permissionRequest(extReq))
        _ = await waitUntil(timeout: 5) { phone.chatNow?.state.ask?.id == "ans-ext" }
        XCTAssertNil(phone.chatNow?.state.ask?.offersAlways)
        phone.ask(.answer(id: "req-ext", chat: coordKey, request: "ans-ext", option: RemoteAsk.alwaysInProjectID, words: nil))
        _ = await waitUntil(timeout: 5) { phone.answer(to: "req-ext") != nil }
        XCTAssertEqual(phone.answer(to: "req-ext"), .some(RemotePhoneLimits.onlyOnTheMac))
        XCTAssertEqual(coordinator.pendingPermission?.id, "ans-ext")
        XCTAssertEqual(coordClient.recordedPermissions.count, extCount)
        XCTAssertEqual(ProjectCoordinator.allowedKinds(in: space), [])
        coordinator.answerPermission(requestID: "ans-ext", optionID: "reject")
        _ = await waitUntil(timeout: 5) { coordinator.pendingPermission == nil && coordClient.recordedPermissions.contains { $0.id == "ans-ext" } }

        // 3. Start a thread and exercise `.card(action: "allowAlways")` for eligible and refused cases.
        let started = try await ProjectMCPTools.startThread(.claude, task: "[slow] Work", in: space, byCoordinator: nil,
                                                            owner: controller.agentPaneController).get()
        let thread = started.chat
        let threadKey = thread.projectKey
        _ = await waitUntil(timeout: 5) { thread.phase == .running }
        let threadClient = try XCTUnwrap(rig.launcher.clients.last)

        func addCard(for targetThread: UUID, requestID: String, tool: String) -> UUID {
            let card = AgentPaneCard(kind: .permission(thread: targetThread, threadTitle: "t1", requestID: requestID,
                                                       tool: tool, toolKind: "execute", offersAlways: true, answer: nil))
            coordinator.appendCard(card)
            return card.id
        }

        // 3a. Cut permission via `.card`: refused, stays pending, no rule, no harness reply.
        let cardCutCount = threadClient.recordedPermissions.count
        var threadCut = cutReq
        threadCut.id = "card-cut"
        threadCut.toolCall.isInputCut = true
        thread.handle(.permissionRequest(threadCut))
        _ = await waitUntil(timeout: 5) { thread.pendingPermission?.id == "card-cut" }
        let cutCardID = addCard(for: threadKey, requestID: "card-cut", tool: "Run `ls`")
        phone.ask(.card(id: "c-cut", chat: coordKey, card: cutCardID, action: "allowAlways", words: nil))
        _ = await waitUntil(timeout: 5) { phone.answer(to: "c-cut") != nil }
        XCTAssertEqual(phone.answer(to: "c-cut"), .some(RemotePhoneLimits.onlyOnTheMac))
        XCTAssertEqual(thread.pendingPermission?.id, "card-cut")
        XCTAssertEqual(threadClient.recordedPermissions.count, cardCutCount)
        XCTAssertEqual(ProjectCoordinator.allowedKinds(in: space), [])

        // 3b. Stale request ID via `.card` returns `notWaiting` and changes nothing.
        let staleCardID = addCard(for: threadKey, requestID: "stale-card", tool: "Run `ls`")
        phone.ask(.card(id: "c-stale", chat: coordKey, card: staleCardID, action: "allowAlways", words: nil))
        _ = await waitUntil(timeout: 5) { phone.answer(to: "c-stale") != nil }
        XCTAssertEqual(phone.answer(to: "c-stale"), .some(RemoteHostActions.notWaiting))
        XCTAssertEqual(thread.pendingPermission?.id, "card-cut")
        XCTAssertEqual(threadClient.recordedPermissions.count, cardCutCount)
        thread.answerPermission(requestID: "card-cut", optionID: "reject")
        _ = await waitUntil(timeout: 5) { thread.pendingPermission == nil && threadClient.recordedPermissions.contains { $0.id == "card-cut" } }

        // 3c. External named folder via `.card`: refused, stays pending, no rule, no harness reply.
        let cardExtCount = threadClient.recordedPermissions.count
        let namedExt = AgentChatPermissionRequest(id: "card-ext",
                                                  toolCall: AgentChatToolCall(id: "tne", title: "cd outside && ls", kind: "execute", status: .pending,
                                                                              detail: "{\"command\":\"cd \(outsideDir.path) && ls\"}"),
                                                  options: options)
        thread.handle(.permissionRequest(namedExt))
        _ = await waitUntil(timeout: 5) { thread.pendingPermission?.id == "card-ext" }
        let extCardID = addCard(for: threadKey, requestID: "card-ext", tool: "cd outside && ls")
        phone.ask(.card(id: "c-ext", chat: coordKey, card: extCardID, action: "allowAlways", words: nil))
        _ = await waitUntil(timeout: 5) { phone.answer(to: "c-ext") != nil }
        XCTAssertEqual(phone.answer(to: "c-ext"), .some(RemotePhoneLimits.onlyOnTheMac))
        XCTAssertEqual(thread.pendingPermission?.id, "card-ext")
        XCTAssertEqual(threadClient.recordedPermissions.count, cardExtCount)
        XCTAssertEqual(ProjectCoordinator.allowedKinds(in: space), [])
        thread.answerPermission(requestID: "card-ext", optionID: "reject")
        _ = await waitUntil(timeout: 5) { thread.pendingPermission == nil && threadClient.recordedPermissions.contains { $0.id == "card-ext" } }

        // 3d. Mismatched project card pointing at a thread in another project is refused.
        let otherStarted = try await ProjectMCPTools.startThread(.claude, task: "[slow] Other", in: otherProject.id,
                                                                 byCoordinator: nil, owner: controller.agentPaneController).get()
        let otherThread = otherStarted.chat
        _ = await waitUntil(timeout: 5) { otherThread.phase == .running }
        let otherClient = try XCTUnwrap(rig.launcher.clients.last)
        let otherReq = AgentChatPermissionRequest(id: "other-ok",
                                                  toolCall: AgentChatToolCall(id: "to", title: "Run `pwd`", kind: "execute", status: .pending,
                                                                              detail: #"{"command":"pwd"}"#),
                                                  options: options)
        otherThread.handle(.permissionRequest(otherReq))
        _ = await waitUntil(timeout: 5) { otherThread.pendingPermission?.id == "other-ok" }
        let otherCount = otherClient.recordedPermissions.count
        let wrongCardID = addCard(for: otherThread.projectKey, requestID: "other-ok", tool: "Run `pwd`")
        phone.ask(.card(id: "c-mismatch", chat: coordKey, card: wrongCardID, action: "allowAlways", words: nil))
        _ = await waitUntil(timeout: 5) { phone.answer(to: "c-mismatch") != nil }
        XCTAssertEqual(phone.answer(to: "c-mismatch"), .some(RemotePhoneLimits.onlyOnTheMac))
        XCTAssertEqual(otherThread.pendingPermission?.id, "other-ok")
        XCTAssertEqual(otherClient.recordedPermissions.count, otherCount)
        XCTAssertEqual(ProjectCoordinator.allowedKinds(in: space), [])
        XCTAssertEqual(ProjectCoordinator.allowedKinds(in: otherProject.id), [])

        // 3e. Eligible thread request via `.card`: saves rule and answers `allow` to the harness.
        let threadOk = AgentChatPermissionRequest(id: "card-ok",
                                                  toolCall: AgentChatToolCall(id: "tok", title: "Run `pwd`", kind: "execute", status: .pending,
                                                                              detail: #"{"command":"pwd"}"#),
                                                  options: options)
        thread.handle(.permissionRequest(threadOk))
        _ = await waitUntil(timeout: 5) { thread.pendingPermission?.id == "card-ok" }
        let okCardID = addCard(for: threadKey, requestID: "card-ok", tool: "Run `pwd`")
        phone.ask(.card(id: "c-ok", chat: coordKey, card: okCardID, action: "allowAlways", words: nil))
        _ = await waitUntil(timeout: 5) { phone.answer(to: "c-ok") != nil && thread.pendingPermission == nil }
        XCTAssertEqual(phone.answer(to: "c-ok"), .some(nil))
        XCTAssertTrue(threadClient.recordedPermissions.contains { $0.id == "card-ok" && $0.answer == .selected(optionID: "allow") })
        XCTAssertTrue(ProjectCoordinator.allowedKinds(in: space).contains { $0.hasPrefix("execute:pwd") })
    }

    /// The yes was to one kind of device: another kind is asked about like a new one.
    func testAnotherKindOfDeviceIsAskedAboutAgain() async throws {
        _ = try await machinesRig()
        let mac = Phone(), again = Phone(mac.identity)
        mac.connect(as: .mac)
        _ = await waitUntil(timeout: 5) { mac.code != nil }
        XCTAssertNil(RemoteHost.shared.answer(allow: true, code: try XCTUnwrap(mac.code)))
        _ = await waitUntil(timeout: 5) { mac.isIn }
        XCTAssertTrue(mac.isIn)

        again.connect(as: .phone)
        _ = await waitUntil(timeout: 5) { again.code != nil }
        XCTAssertEqual(RemoteHost.shared.asking?.isPhone, true, "the card says what a phone may do")
        XCTAssertFalse(again.isIn)
        // Nothing came of it: it is the Mac it was, and comes in as one.
        again.leave()
        XCTAssertNil(RemoteHost.shared.asking)
        XCTAssertEqual(RemoteHost.shared.devices.map(\.isPhone), [false])
        XCTAssertNil(mac.hasEnded)
        again.connect(as: .mac)
        _ = await waitUntil(timeout: 5) { again.isIn }
        XCTAssertTrue(again.isIn, "no second question")
        XCTAssertNil(RemoteHost.shared.asking)

        // The person says yes: a phone from now on, and no Mac any more. What it asked for as one and still waits isn't done.
        let (earlier, goesOn) = AsyncStream<Void>.makeStream()
        let device = mac.identity.id
        RemoteHost.shared.work[device] = Task { for await _ in earlier {} }
        mac.ask(.card(id: "late", chat: UUID(), card: UUID(), action: "allowAlways", words: nil))
        let late = try XCTUnwrap(RemoteHost.shared.work[device])
        again.connect(as: .phone)
        _ = await waitUntil(timeout: 5) { again.code != nil }
        XCTAssertNil(RemoteHost.shared.answer(allow: true, code: try XCTUnwrap(again.code)))
        _ = await waitUntil(timeout: 5) { again.isIn && mac.hasEnded != nil }
        XCTAssertTrue(again.isIn)
        XCTAssertEqual(mac.hasEnded, .removed)
        XCTAssertEqual(RemoteHost.shared.devices.map(\.id), [mac.identity.id])
        XCTAssertEqual(RemoteHost.shared.devices.map(\.isPhone), [true])
        XCTAssertNil(again.hasEnded)
        goesOn.finish()
        await late.value
        XCTAssertNil(RemoteHost.shared.presses[device]?.answer(to: "late"))
        XCTAssertNil(again.answer(to: "late"))
    }

    /// Only so many new devices may begin within a while. One that is allowed isn't counted, and an Allow clears the count.
    func testNewDevicesMayBeginOnlySoOften() async throws {
        _ = try await machinesRig()
        let known = try await allowedPhone(), new = Phone(), another = Phone()
        func begin(_ times: Int) async {
            new.leavesAtTheNumber = true
            for _ in 0..<times {
                let seen = new.numbersSeen
                new.connect(as: .mac)
                _ = await waitUntil(timeout: 5) { new.numbersSeen > seen }
                XCTAssertEqual(new.numbersSeen, seen + 1)
                XCTAssertNil(RemoteHost.shared.asking)
            }
            new.leavesAtTheNumber = false
        }
        await begin(RemoteHost.maxTries - 1)
        another.connect(as: .mac)
        _ = await waitUntil(timeout: 5) { another.code != nil }
        XCTAssertNil(RemoteHost.shared.answer(allow: true, code: try XCTUnwrap(another.code)))
        await begin(RemoteHost.maxTries)
        let last = Phone()
        for device in [new, last] {
            device.connect(as: .mac)
            _ = await waitUntil(timeout: 5) { device.refusal != nil }
            XCTAssertEqual(device.refusal, .tryLater)
            XCTAssertNil(RemoteHost.shared.asking)
        }
        XCTAssertEqual(last.numbersSeen, 0)
        for _ in 0...RemoteHost.maxTries {
            known.connect()
            _ = await waitUntil(timeout: 5) { known.isIn }
            XCTAssertTrue(known.isIn, "it comes and goes as before")
        }
        // One that comes directly has tries of its own.
        let studio = ConnectingMac()
        await studio.come(isOwn: true)
        _ = await waitUntil(timeout: 5) { studio.code != nil }
        XCTAssertNotNil(studio.code)
    }

    /// Devices try again by themselves. Those that come while another one is asked about don't keep the next one out.
    func testDevicesThatComeWhileOneIsAskedAboutDontCount() async throws {
        _ = try await machinesRig()
        let asking = Phone(), other = Phone(), next = Phone()
        asking.connect()
        _ = await waitUntil(timeout: 5) { asking.code != nil }
        for _ in 0..<(RemoteHost.maxTries + 2) {
            other.connect(as: .mac)
            _ = await waitUntil(timeout: 5) { other.refusal != nil }
            XCTAssertEqual(other.refusal, .tryLater)
        }
        asking.leave()
        XCTAssertNil(RemoteHost.shared.asking)
        next.connect()
        _ = await waitUntil(timeout: 5) { next.code != nil }
        XCTAssertNotNil(next.code)
    }

    /// Nobody answers a question about a device that is in the list: it stays there. Don't Allow takes it off.
    func testOnlyAnAnswerTakesADeviceOffTheList() async throws {
        _ = try await machinesRig()
        let phone = Phone()
        (RemoteHost.answerTimeout, RemoteHost.coolDown) = (0.5, 0)
        // Without this Mac's word it is asked about.
        RemoteHost.shared.setDevices([RemoteAllowedDevice(id: phone.identity.id, name: "iPhone", allowedAt: Date(), kind: RemoteDeviceKind.phone.rawValue)])
        phone.connect()
        _ = await waitUntil(timeout: 5) { phone.refusal != nil }
        XCTAssertEqual(phone.refusal, .denied)
        XCTAssertEqual(RemoteHost.shared.devices.map(\.id), [phone.identity.id])
        RemoteHost.answerTimeout = 300
        phone.connect()
        _ = await waitUntil(timeout: 5) { phone.code != nil }
        RemoteHost.shared.answer(allow: false, code: try XCTUnwrap(phone.code))
        XCTAssertEqual(RemoteHost.shared.devices, [])
    }

    /// A Mac that came here is connected from here meanwhile: its question goes, so that nobody takes the connection away with it.
    func testAMacThatIsConnectedFromHereIsNotAskedAboutAnyMore() async throws {
        _ = try await machinesRig()
        addTeardownBlock { MainActor.assumeIsolated {
            KeepWorking.shared.set(false)
            RemoteAwake.shared.set(false)
            AereSettings.shared.defaults.removeObject(forKey: RemoteReach.chosenKey)
        } }
        let mac = Phone(), mine = await RemoteMac.identity()
        mac.connect(as: .mac)
        _ = await waitUntil(timeout: 5) { mac.code != nil }
        let code = try XCTUnwrap(mac.code)
        XCTAssertTrue(RemoteHost.shared.allow(mac.identity.id, name: "Studio", by: try XCTUnwrap(mine)))
        XCTAssertNil(RemoteHost.shared.asking)
        XCTAssertNotNil(RemoteHost.shared.answer(allow: false, code: code), "nobody is asked about")
        _ = await waitUntil(timeout: 5) { mac.refusal != nil }
        XCTAssertEqual(mac.refusal, .tryLater)
        mac.connect(as: .mac)
        _ = await waitUntil(timeout: 5) { mac.isIn }
        XCTAssertTrue(mac.isIn)
    }

    /// A phone that was let in.
    func allowedPhone() async throws -> Phone {
        let phone = Phone()
        phone.connect()
        _ = await waitUntil(timeout: 5) { RemoteHost.shared.asking != nil && phone.code != nil }
        RemoteHost.shared.answer(allow: true, code: try XCTUnwrap(phone.code))
        _ = await waitUntil(timeout: 5) { !phone.projects.isEmpty }
        return phone
    }

    /// The agent of `chat` crashes, and the phone's message "Carry on" gets an answer from the chat that takes its place.
    private func crashAndCarryOn(_ chat: AgentPaneChat, _ phone: Phone, in project: UUID, round: String, typed: () -> Void = {}) async throws -> AgentPaneChat {
        let key = chat.projectKey, text = "Carry on \(round)"
        phone.ask(.watch(chat: key, have: nil, most: nil))
        let before = Date()
        XCTAssertTrue(chat.send("[exit]", context: [], contextNames: nil))
        _ = await waitUntil(timeout: 5) { chat.hasFailed && phone.chatNow?.id == key && phone.chatNow?.state.status == "failed" }
        XCTAssertEqual(phone.chatNow?.state.status, "failed")
        XCTAssertNil(phone.chatNow?.state.closed, "it can be written to")
        XCTAssertNil(phone.chatNow?.state.wentWell)
        XCTAssertGreaterThan(try XCTUnwrap(chat.lastTurnEndedAt), before, "the lists say when it crashed, not when it last answered")
        typed()

        phone.ask(.send(id: round, project: project, chat: key, text: text))
        func now() -> AgentPaneChat? { ProjectSpaces.allChats.first { $0.projectKey == key && $0 !== chat } }
        _ = await waitUntil(timeout: 8) { now().map { $0.phase == .ready && String(describing: $0.entries.last).contains("You said: \(text)") } == true }
        XCTAssertEqual(phone.answer(to: round), .some(nil))
        let next = try XCTUnwrap(now(), "the same chat for the phone")
        XCTAssertEqual(next.entries.filter { if case .user(text, _) = $0.kind { true } else { false } }.count, 1, "sent once")
        XCTAssertTrue(String(describing: next.entries.last).contains("You said: \(text)"), "answered")
        _ = await waitUntil(timeout: 5) { phone.chatNow?.state.status == "ready" }
        XCTAssertEqual(phone.chatNow?.state.status, "ready")
        return next
    }

    /// (iPhone, 2026-12-24) The agent crashed: its project could only be used again from this Mac. A phone's message starts it again, also
    /// with the chat on screen here and with the person's own words in its box.
    func testAMessageFromAPhoneStartsACrashedAgentAgain() async throws {
        let (_, controller, _, space, coordinator, _) = try await machinesRig()
        let phone = try await allowedPhone(), panes = controller.agentPaneController
        XCTAssertTrue(panes.chat === coordinator, "it is on screen here")
        let second = try await crashAndCarryOn(coordinator, phone, in: space, round: "one") { panes.view?.composer.string = "typed at the Mac" }
        XCTAssertTrue(panes.chat === second, "this Mac shows it where it showed the other")
        XCTAssertEqual(panes.view?.composer.string, "typed at the Mac")
        XCTAssertTrue(second.entries.contains { if case .user("Plan the site", _) = $0.kind { true } else { false } }, "what was said before is there")

        // Not on screen.
        panes.view?.composer.string = ""
        panes.select(nil)
        let third = try await crashAndCarryOn(second, phone, in: space, round: "two")
        XCTAssertFalse(panes.chat === third)
        XCTAssertEqual(ProjectChatStore.records(in: space).filter { $0.role == .coordinator }.count, 1)
    }

    /// (iPhone, 2026-12-24) Settings said "Last here" with the time it came, however long it had stayed.
    func testLastHereIsWhenAPhoneLeft() async throws {
        _ = try await machinesRig()
        let phone = try await allowedPhone()
        func row() -> RemoteAllowedDevice? { RemoteHost.shared.devices.first { $0.name == "Sam\u{2019}s iPhone" } }
        let came = try XCTUnwrap(row()?.lastSeen)
        try await Task.sleep(for: .milliseconds(20))
        phone.ask(.ping)
        phone.leave()
        XCTAssertGreaterThan(try XCTUnwrap(row()?.lastSeen), came)

        phone.connect()
        _ = await waitUntil(timeout: 5) { phone.isIn }
        RemoteHost.shared.remove(try XCTUnwrap(row()?.id))
        phone.leave()
        XCTAssertNil(row(), "one that was removed doesn't come back by leaving")
    }

    /// A crashed agent, for a thread, out of sight and in the panel, and for a chat outside projects: what the person wrote here and didn't go is
    /// still there.
    func testWhatWaitedInACrashedChatIsKeptWhenAPhoneStartsItAgain() async throws {
        let (_, controller, window, space, _, _) = try await machinesRig()
        let phone = try await allowedPhone(), panes = controller.agentPaneController
        let result = await ProjectMCPTools.startThread(.claude, task: "Write the docs", in: space, byCoordinator: nil, owner: panes)
        guard case .success(let started) = result else { return XCTFail("the thread didn't start: \(result)") }
        let first = started.chat
        _ = await waitUntil(timeout: 8) { first.phase == .ready && !first.isBusy }

        // Words that went back to its box while nobody had it open.
        first.suggestInBox("Kept words")
        let second = try await crashAndCarryOn(first, phone, in: space, round: "one")
        XCTAssertEqual(second.entries.filter { String(describing: $0.kind).contains("Kept words") }.count, 0, "not sent by itself")
        panes.showInPanel(second)
        window.layoutIfNeeded()
        let box = try XCTUnwrap(panes.threadPane?.view?.composer)
        XCTAssertEqual(box.string, "Kept words")

        // In the panel, with the keyboard in its box.
        window.makeFirstResponder(box)
        let third = try await crashAndCarryOn(second, phone, in: space, round: "two") { box.string = "typed in the panel" }
        XCTAssertTrue(panes.panelThread === third, "the panel stays")
        XCTAssertEqual(panes.threadPane?.view?.composer.string, "typed in the panel")
        XCTAssertTrue(window.firstResponder === panes.threadPane?.view?.composer, "and so does the keyboard")
        XCTAssertEqual(ProjectChatStore.records(in: space).filter { $0.role == .thread }.count, 1)

        // Outside projects.
        let choice = try XCTUnwrap(panes.readyChoices.first { $0.kind == .claude })
        let plain = try XCTUnwrap(panes.startChat(choice, workplace: AgentChatWorkplace.none, firstMessage: ("Hello there", nil), shows: false))
        _ = await waitUntil(timeout: 8) { plain.phase == .ready && plain.entries.count >= 2 }
        let next = try await crashAndCarryOn(plain, phone, in: RemoteWire.noProject, round: "three") { plain.suggestInBox("For the plain one") }
        XCTAssertNil(next.projectSpaceID)
        panes.select(next)
        XCTAssertEqual(panes.view?.composer.string, "For the plain one")
    }

    /// (iPhone, 2026-12-25) The phone had no chats but those of projects. An old one's messages are with its agent: a look at it brings them back.
    func testThePhoneHasTheChatsOutsideProjectsAndStartsNewOnes() async throws {
        let (rig, controller, window, _, _, _) = try await machinesRig()
        rig.launcher.historyByKind[.claude] = ["old-trip", "old-taxes"].map { AgentChatSessionSummary(id: $0, title: "", cwd: nil, updatedAt: nil) }
        rig.launcher.replay["old-trip"] = [("Two days in Porto", "Start in Ribeira.")]
        let panes = controller.agentPaneController
        func old(_ session: String, _ title: String, days: Double = 3, kind: AgentPaneAgentKind = .claude) -> AgentPaneLastChat {
            var chat = AgentPaneLastChat(kind: kind, sessionID: session, cwd: nil, title: title)
            chat.profileID = controller.currentSpace.profileID
            chat.savedAt = Date(timeIntervalSinceNow: -days * 86_400)
            AgentPaneRecentChats.record(chat)
            return chat
        }
        let trip = old("old-trip", "A weekend in Porto", days: 2), taxes = old("old-taxes", "Sort the receipts", days: 1)
        let phone = try await allowedPhone()
        /// As the phone puts it together.
        func rows() -> [RemoteThread] { phone.projects.reduce(nil) { $1.chats(after: $0) } ?? [] }
        func now(_ id: UUID) -> RemoteChat? {
            phone.events.reduce(nil) { chat, event in
                if case .chat(let new) = event, new.id == id { return new }
                guard case .changed(let change) = event, change.chat == id, var next = chat else { return chat }
                next.apply(change)
                return next
            }
        }
        func hears(_ text: String, in id: UUID) -> Bool { now(id)?.entries.contains { $0.text.contains(text) } == true }
        _ = await waitUntil(timeout: 5) { rows().count == 2 && phone.projects.last?.agents?.isEmpty == false }
        XCTAssertEqual(rows().map(\.title), ["Sort the receipts", "A weekend in Porto"], "the one used last first")
        XCTAssertTrue(phone.projects.last?.agents?.contains { $0.kind == "claude" } == true)

        // Looked at, without a word written.
        let before = panes.chats.count, shown = panes.chat, first = window.firstResponder
        phone.ask(.watch(chat: trip.wireKey, have: nil, most: 40))
        phone.ask(.watch(chat: trip.wireKey, have: nil, most: 40))
        _ = await waitUntil(timeout: 5) { now(trip.wireKey) != nil }
        XCTAssertEqual(now(trip.wireKey)?.project, RemoteWire.noProject)
        _ = await waitUntil(timeout: 8) { panes.chatHolding("old-trip")?.phase == .ready }
        let opened = try XCTUnwrap(panes.chatHolding("old-trip"))
        XCTAssertEqual(opened.projectKey, trip.wireKey, "under the id the phone has")
        XCTAssertEqual(panes.chats.count, before + 1, "opened once")
        XCTAssertTrue(panes.chat === shown && window.firstResponder === first, "nothing comes forward here")
        _ = await waitUntil(timeout: 5) { hears("Start in Ribeira.", in: trip.wireKey) }
        XCTAssertTrue(hears("Two days in Porto", in: trip.wireKey) && hears("Start in Ribeira.", in: trip.wireKey))
        XCTAssertEqual(rows().map(\.id), [taxes.wireKey, trip.wireKey], "reading one doesn't move it")

        // A message while the other one is still being opened goes to the same chat.
        phone.ask(.watch(chat: taxes.wireKey, have: nil, most: 40))
        phone.ask(.send(id: "s1", project: RemoteWire.noProject, chat: taxes.wireKey, text: "And the ones from May?"))
        _ = await waitUntil(timeout: 8) { phone.answer(to: "s1") != nil && hears("You said: And the ones from May?", in: taxes.wireKey) }
        XCTAssertEqual(phone.answer(to: "s1"), .some(nil))
        XCTAssertEqual(ProjectSpaces.allChats.filter { $0.projectKey == taxes.wireKey }.count, 1)
        XCTAssertTrue(hears("You said: And the ones from May?", in: taxes.wireKey))

        // A new one, looked at before it is there.
        let new = UUID()
        phone.ask(.watch(chat: new, have: nil, most: 40))
        phone.ask(.newChat(id: "n1", chat: new, folder: nil, agent: "claude", text: "Water the ferns"))
        _ = await waitUntil(timeout: 8) { phone.answer(to: "n1") != nil && hears("You said: Water the ferns", in: new) }
        XCTAssertEqual(phone.answer(to: "n1"), .some(nil))
        XCTAssertTrue(hears("You said: Water the ferns", in: new))
        _ = await waitUntil(timeout: 5) { rows().first?.id == new }
        XCTAssertEqual(rows().first?.id, new, "the newest first")
        XCTAssertEqual(rows().count, 3)

        // One whose agent isn't set up here says so.
        let missing = try XCTUnwrap(AgentPaneAgentKind.allCases.first { kind in !panes.readyChoices.contains { $0.kind == kind } })
        let gone = old("old-gone", "From another agent", kind: missing)
        phone.ask(.watch(chat: gone.wireKey, have: nil, most: 40))
        _ = await waitUntil(timeout: 5) { hears("set up on that Mac any more", in: gone.wireKey) }
        XCTAssertTrue(hears("set up on that Mac any more", in: gone.wireKey))
    }

    /// (iPhone, 2026-12-25) Another agent takes over a chat from the phone: in the same place, with the note and the message in one turn, and it can look up the whole chat.
    func testAChatGoesOnWithAnotherAgentFromThePhone() async throws {
        let records = FileManager.default.temporaryDirectory.appendingPathComponent("earlier-phone-\(UUID().uuidString)", isDirectory: true)
        EarlierChats.resetForTests()
        EarlierChats.folderOverride = records
        addTeardownBlock {
            MainActor.assumeIsolated { EarlierChats.resetForTests(); EarlierChats.folderOverride = nil }
            try? FileManager.default.removeItem(at: records)
        }
        let (_, _, _, _, coordinator, _) = try await machinesRig(hasCodex: true)
        let phone = try await allowedPhone()
        func now(_ id: UUID) -> RemoteChat? {
            phone.events.reduce(nil) { chat, event in
                if case .chat(let new) = event, new.id == id { return new }
                guard case .changed(let change) = event, change.chat == id, var next = chat else { return chat }
                next.apply(change)
                return next
            }
        }
        func hears(_ text: String, in id: UUID) -> Bool { now(id)?.entries.contains { $0.text.contains(text) } == true }
        func live(_ id: UUID) -> AgentPaneChat? { ProjectSpaces.allChats.first { $0.projectKey == id } }
        XCTAssertTrue(phone.projects.contains { $0.capabilities.contains(.switchesAgents) })

        let first = UUID(), second = UUID(), third = UUID()
        phone.ask(.watch(chat: first, have: nil, most: 40))
        phone.ask(.newChat(id: "n1", chat: first, folder: nil, agent: "claude", text: "Water the ferns"))
        _ = await waitUntil(timeout: 8) { phone.answer(to: "n1") != nil && hears("You said: Water the ferns", in: first) && live(first)?.isBusy == false }
        XCTAssertNil(now(first)?.state.earlier)

        phone.ask(.watch(chat: second, have: nil, most: 40))
        phone.ask(.newChat(id: "n2", chat: second, folder: nil, agent: "codex", text: "And the moss?", setup: RemoteChatSetup(goesOnFrom: first)))
        _ = await waitUntil(timeout: 8) { phone.answer(to: "n2") != nil && hears("And the moss?", in: second) && live(second)?.isBusy == false }
        XCTAssertEqual(phone.answer(to: "n2"), .some(nil))
        let state = try XCTUnwrap(now(second)?.state), entries = now(second)?.entries ?? []
        XCTAssertEqual(state.agent, "codex")
        XCTAssertNil(state.earlier, "all of it is here")
        let said = entries.filter { $0.kind == "user" }
        guard said.count == 3 else { return XCTFail("\(said.map(\.text))") }
        XCTAssertEqual(said[0].text, "Water the ferns", "what was said before stands above")
        XCTAssertEqual(said[1].from, "your chat with Claude Code")
        XCTAssertEqual(AgentPickUp(note: said[1].text)?.asked, "Water the ferns", "the phone draws its line from it")
        XCTAssertNil(said[2].from)
        XCTAssertEqual(said[2].text, "And the moss?")
        XCTAssertEqual(entries.filter { $0.kind == "agent" }.count, 2, "one turn, not one for the note and one for the message")
        XCTAssertNil(live(first), "one chat, not two")
        _ = await waitUntil(timeout: 5) { phone.projects.last?.chats?.contains { $0.id == first } == false }
        XCTAssertEqual(phone.projects.last?.chats?.filter { [first, second].contains($0.id) }.map(\.id), [second])
        XCTAssertTrue(EarlierChats.has(second))

        // Not one that is there no more, nor a project's.
        for (id, from) in [("n3", UUID()), ("n4", coordinator.projectKey)] {
            phone.ask(.newChat(id: id, chat: third, folder: nil, agent: "claude", text: "Hello", setup: RemoteChatSetup(goesOnFrom: from)))
            _ = await waitUntil(timeout: 5) { phone.answer(to: id) != nil }
            XCTAssertEqual(phone.answer(to: id), .some(RemoteHostActions.gone))
            XCTAssertNil(live(third))
        }
    }

    /// (iPhone, 2026-12-29) Another agent goes on with a coordinator and a thread, awake or asleep, with the first message to it: as
    /// themselves, under the keys the phone has them by.
    func testAnotherAgentGoesOnWithAProjectsChatsFromThePhone() async throws {
        let records = FileManager.default.temporaryDirectory.appendingPathComponent("earlier-project-\(UUID().uuidString)", isDirectory: true)
        EarlierChats.resetForTests()
        EarlierChats.folderOverride = records
        addTeardownBlock {
            MainActor.assumeIsolated { EarlierChats.resetForTests(); EarlierChats.folderOverride = nil }
            try? FileManager.default.removeItem(at: records)
        }
        let (rig, controller, _, space, coordinator, _) = try await machinesRig(hasCodex: true)
        rig.launcher.historyByKind = [.claude: [], .codex: []]
        let phone = try await allowedPhone(), panes = controller.agentPaneController
        func live(_ key: UUID) -> AgentPaneChat? { ProjectSpaces.allChats.first { $0.projectKey == key && $0.phase != .closed } }
        func said(in key: UUID) -> [String] { live(key)?.entries.compactMap { if case .user(let text, _) = $0.kind, !EarlierChats.isNote(from: $0.from) { text } else { nil } } ?? [] }
        func note(in key: UUID) -> String? { live(key)?.entries.last { EarlierChats.isNote(from: $0.from) }.flatMap { if case .user(let text, _) = $0.kind { text } else { nil } } }
        func send(_ id: String, _ text: String, to key: UUID, _ next: RemoteNextAgent?) async -> String? {
            phone.ask(.send(id: id, project: space, chat: key, text: text, next: next))
            _ = await waitUntil(timeout: 12) { phone.answer(to: id) != nil }
            return phone.answer(to: id) ?? "no answer"
        }
        func isDone(_ key: UUID, line: UInt = #line) async {
            let done = await waitUntil(timeout: 8) {
                // (The note quotes the thread's slow task, and the fake goes by that.)
                rig.launcher.clients.last?.endSlowTurn()
                return live(key).map { !$0.isTakingOver && !$0.isBusy && $0.phase == .ready } == true
            }
            XCTAssertTrue(done, line: line)
        }
        XCTAssertEqual(phone.projects.last?.capabilities.contains(.switchesProjectAgents), true)
        let codex = RemoteNextAgent(agent: "codex", picks: [:]), claude = RemoteNextAgent(agent: "claude", picks: [:])

        // The coordinator.
        let key = coordinator.projectKey
        _ = await waitUntil(timeout: 8) { !coordinator.isBusy }
        let programs = rig.launcher.clients.count
        let problem = await send("c1", "Go on", to: key, codex)
        XCTAssertNil(problem)
        await isDone(key)
        let lead = try XCTUnwrap(live(key))
        XCTAssertFalse(lead === coordinator)
        XCTAssertEqual(lead.choice.kind, .codex)
        XCTAssertTrue(lead.isCoordinator)
        XCTAssertEqual(said(in: key), ["Plan the site", "Go on"])
        XCTAssertTrue(note(in: key)?.contains("Plan the site") == true, note(in: key) ?? "no note")
        XCTAssertEqual(rig.launcher.clients.count, programs + 1)
        XCTAssertEqual(rig.launcher.clients.last?.prompts.count, 1, "one turn, not one for the note and one for the message")
        XCTAssertEqual(AereProjects.project(space)?.coordinator, .codex)
        XCTAssertEqual(ProjectSpaces.allChats.filter { $0.projectKey == key && $0.phase != .closed }.count, 1)

        // It has it already: only a message. (A second one written before the phone heard of the switch.)
        let second = await send("c2", "And the footer?", to: key, codex)
        XCTAssertNil(second)
        await isDone(key)
        XCTAssertTrue(live(key) === lead)
        XCTAssertEqual(rig.launcher.clients.count, programs + 1)
        XCTAssertEqual(said(in: key), ["Plan the site", "Go on", "And the footer?"])

        // One that isn't there, one that isn't set up, and one the agent has no such setting for: nothing changes.
        let missing = try XCTUnwrap(AgentPaneAgentKind.allCases.first { kind in !panes.readyChoices.contains { $0.kind == kind } })
        for (id, chat, next) in [("r1", UUID(), claude), ("r2", key, RemoteNextAgent(agent: missing.rawValue, picks: [:])), ("r3", key, RemoteNextAgent(agent: "nobody", picks: [:]))] {
            let refused = await send(id, "Hello", to: chat, next)
            XCTAssertNotNil(refused, id)
            XCTAssertNotEqual(refused, "no answer", id)
        }
        XCTAssertTrue(live(key) === lead)
        XCTAssertEqual(said(in: key).count, 3)

        // A thread, at work, then done, then asleep.
        let result = await ProjectMCPTools.startThread(.claude, task: "[slow] Write the docs", in: space, byCoordinator: nil, owner: panes)
        guard case .success(let started) = result else { return XCTFail("the thread didn't start: \(result)") }
        let thread = started.chat, its = thread.projectKey, number = thread.projectThreadNumber
        _ = await waitUntil(timeout: 8) { thread.isBusy && rig.launcher.clients.last?.prompts.count == 1 }
        let busy = await send("t1", "Shorter, please", to: its, codex)
        XCTAssertEqual(busy, RemoteHostProjects.isAtWork(thread))
        XCTAssertTrue(live(its) === thread)
        rig.launcher.clients.last?.endSlowTurn()
        _ = await waitUntil(timeout: 8) { !thread.isBusy }
        let changed = await send("t2", "Shorter, please", to: its, codex)
        XCTAssertNil(changed)
        await isDone(its)
        let next = try XCTUnwrap(live(its))
        XCTAssertEqual(next.choice.kind, .codex)
        XCTAssertEqual(next.projectThreadNumber, number)
        XCTAssertEqual(said(in: its).last, "Shorter, please")

        panes.closeChat(next, ask: false)
        await ProjectChatStore.flush()
        ProjectChatStore.loadNow()
        XCTAssertEqual(ProjectChatStore.record(its)?.kind, .codex)
        let before = rig.launcher.clients.filter { $0.kind == .codex }.count
        let woken = await send("t3", "In one page", to: its, claude)
        XCTAssertNil(woken)
        await isDone(its)
        let back = try XCTUnwrap(live(its))
        XCTAssertEqual(back.choice.kind, .claude)
        XCTAssertEqual(back.projectThreadNumber, number)
        XCTAssertEqual(said(in: its).last, "In one page")
        XCTAssertTrue(note(in: its)?.contains("Shorter, please") == true, "what was said while another agent had it: \(note(in: its) ?? "no note")")
        XCTAssertEqual(rig.launcher.clients.filter { $0.kind == .codex }.count, before, "the agent it slept with isn't started for that")
        XCTAssertEqual(ProjectSpaces.threads(in: space).filter { $0.projectKey == its }.count, 1, "the same thread")
    }

    /// (iPhone, 2026-12-29) The mode picked with the next agent holds, also where that one has the chat already; one that never asks isn't
    /// taken; and a chat that is just waking for a message keeps its agent.
    func testTheModePickedWithTheNextAgentHolds() async throws {
        let (rig, controller, _, space, coordinator, _) = try await machinesRig(hasCodex: true)
        rig.launcher.historyByKind = [.claude: [], .codex: []]
        var options = FakePaneChatClient.sampleOptions
        let at = try XCTUnwrap(options.firstIndex { $0.category == "mode" })
        options[at].choices = [.init(value: "auto", name: "Auto"), .init(value: "plan", name: "Plan"), .init(value: "bypassPermissions", name: "Bypass Permissions")]
        options[at].currentValue = "auto"
        rig.launcher.optionsByKind[.codex] = options
        rig.launcher.listsOptionsOnLoad = true  // (as the real ones: no message goes in a mode nobody knows)
        AgentPaneOptionsMemory.remember(options, for: .codex)
        addTeardownBlock { @MainActor in AgentPaneOptionsMemory.clear() }
        let phone = try await allowedPhone(), key = coordinator.projectKey
        func live() -> AgentPaneChat? { ProjectSpaces.allChats.first { $0.projectKey == key && $0.phase != .closed } }
        func send(_ id: String, mode: String, isSure: Bool? = nil) async -> String? {
            phone.ask(.send(id: id, project: space, chat: key, text: "Go on", next: RemoteNextAgent(agent: "codex", picks: ["mode": mode], isSure: isSure)))
            _ = await waitUntil(timeout: 12) { phone.answer(to: id) != nil }
            return phone.answer(to: id) ?? "no answer"
        }
        func isIn(_ mode: String, line: UInt = #line) async {
            let done = await waitUntil(timeout: 8) { live().map { $0.phase == .ready && !$0.isBusy && $0.configOptions.first { $0.category == "mode" }?.currentValue == mode } == true }
            XCTAssertTrue(done, live()?.configOptions.first { $0.category == "mode" }?.currentValue ?? "no mode", line: line)
        }
        _ = await waitUntil(timeout: 8) { !coordinator.isBusy }
        let never = await send("m1", mode: "bypassPermissions")
        XCTAssertEqual(never, RemotePhoneLimits.onlyOnTheMac)
        XCTAssertTrue(live() === coordinator)
        let planned = await send("m2", mode: "plan")
        XCTAssertNil(planned)
        await isIn("plan")
        XCTAssertEqual(live()?.choice.kind, .codex)

        // It has the chat: the mode is set before the message goes, and still none that never asks.
        let again = await send("m3", mode: "auto")
        XCTAssertNil(again)
        await isIn("auto")
        let refused = await send("m4", mode: "bypassPermissions")
        XCTAssertEqual(refused, RemotePhoneLimits.onlyOnTheMac)
        await isIn("auto")
        // Unless the person was warned.
        let sure = await send("m7", mode: "bypassPermissions", isSure: true)
        XCTAssertNil(sure)
        await isIn("bypassPermissions")

        // Asleep, and its agent takes its time to come up for a message.
        controller.agentPaneController.closeChat(try XCTUnwrap(live()), ask: false)
        await ProjectChatStore.flush()
        ProjectChatStore.loadNow()
        rig.launcher.holdsStart = true
        let woken = await send("m5", mode: "plan")
        XCTAssertNil(woken)
        let waking = try XCTUnwrap(live())
        phone.ask(.send(id: "m6", project: space, chat: key, text: "No, you", next: RemoteNextAgent(agent: "claude", picks: [:])))
        _ = await waitUntil(timeout: 12) { phone.answer(to: "m6") != nil }
        XCTAssertEqual(phone.answer(to: "m6"), .some(RemoteHostProjects.isAtWork(waking)))
        XCTAssertTrue(live() === waking)
        rig.launcher.holdsStart = false
        rig.launcher.clients.last?.releaseStart()
        await isIn("plan")
        XCTAssertEqual(live()?.entries.compactMap { if case .user(let text, _) = $0.kind, !EarlierChats.isNote(from: $0.from) { text } else { nil } }, ["Plan the site", "Go on", "Go on", "Go on", "Go on"])
    }

    /// (iPhone, 2026-12-25) The earlier chat isn't open on the Mac any more: it is opened first, so nothing said in it is missing.
    func testAnotherAgentGoesOnFromAChatThatSleeps() async throws {
        let records = FileManager.default.temporaryDirectory.appendingPathComponent("earlier-asleep-\(UUID().uuidString)", isDirectory: true)
        EarlierChats.resetForTests()
        EarlierChats.folderOverride = records
        addTeardownBlock {
            MainActor.assumeIsolated { EarlierChats.resetForTests(); EarlierChats.folderOverride = nil }
            try? FileManager.default.removeItem(at: records)
        }
        let (rig, controller, _, _, _, _) = try await machinesRig(hasCodex: true)
        rig.launcher.historyByKind[.claude] = [AgentChatSessionSummary(id: "old-trip", title: "", cwd: nil, updatedAt: nil)]
        // (Codex reopens its chats, as the real one does: only then the list has a row of it.)
        rig.launcher.historyByKind[.codex] = []
        rig.launcher.replay["old-trip"] = [("Two days in Porto", "Start in Ribeira.")]
        var trip = AgentPaneLastChat(kind: .claude, sessionID: "old-trip", cwd: nil, title: "A weekend in Porto")
        trip.profileID = controller.currentSpace.profileID
        trip.savedAt = Date(timeIntervalSinceNow: -86_400)
        AgentPaneRecentChats.record(trip)
        let phone = try await allowedPhone(), new = UUID()
        phone.ask(.newChat(id: "n1", chat: new, folder: nil, agent: "codex", text: "And with rain?", setup: RemoteChatSetup(goesOnFrom: trip.wireKey)))
        _ = await waitUntil(timeout: 12) { phone.answer(to: "n1") != nil }
        XCTAssertEqual(phone.answer(to: "n1"), .some(nil))
        let chat = try XCTUnwrap(ProjectSpaces.allChats.first { $0.projectKey == new })
        _ = await waitUntil(timeout: 8) { !chat.isTakingOver && !chat.isBusy }
        let note = try XCTUnwrap(chat.entries.first { EarlierChats.isNote(from: $0.from) }.flatMap { entry -> String? in if case .user(let text, _) = entry.kind { text } else { nil } })
        let rows = AgentPaneRecentChats.load().filter { [trip.wireKey, new].contains($0.wireKey) }
        XCTAssertEqual(rows.map(\.kind), [.codex], "one row in the list")
        XCTAssertEqual(rows.first?.wireKey, new)
        XCTAssertTrue(note.contains("Two days in Porto"), note)
        XCTAssertTrue(EarlierChats.has(new))
    }

    /// (iPhone, 2026-12-25) The agent of a chat that sleeps is signed out: the phone reads Aere's copy, and another agent goes on from it.
    func testThePhoneReadsAeresCopyOfAChatItsAgentCannotOpen() async throws {
        let records = FileManager.default.temporaryDirectory.appendingPathComponent("copy-phone-\(UUID().uuidString)", isDirectory: true)
        EarlierChats.resetForTests()
        EarlierChats.folderOverride = records.appendingPathComponent("Earlier Chats", isDirectory: true)
        ChatCopies.resetForTests()
        ChatCopies.folderOverride = records.appendingPathComponent("Chat Copies", isDirectory: true)
        addTeardownBlock {
            MainActor.assumeIsolated {
                EarlierChats.resetForTests()
                EarlierChats.folderOverride = nil
                ChatCopies.resetForTests()
                ChatCopies.folderOverride = nil
            }
            try? FileManager.default.removeItem(at: records)
        }
        let (rig, controller, _, _, _, _) = try await machinesRig(hasCodex: true)
        var trip = AgentPaneLastChat(kind: .claude, sessionID: "old-trip", cwd: nil, title: "A weekend in Porto")
        trip.profileID = controller.currentSpace.profileID
        trip.savedAt = Date(timeIntervalSinceNow: -86_400)
        AgentPaneRecentChats.record(trip)
        ChatCopies.save(ChatCopy(entries: [.init(type: "user", text: "Two days in Porto"), .init(type: "agent", text: "Start in Ribeira."),
                                           .init(type: "agent", text: "![The river](aere-media:river.png)")]),
                        of: trip.wireKey, profile: controller.currentSpace.profileID)
        let kept = AgentPaneMediaDesk.folder(of: trip.wireKey)
        try FileManager.default.createDirectory(at: kept, withIntermediateDirectories: true)
        for name in ["river.png", "other.png"] { try FakePaneChatClient.samplePicture.write(to: kept.appendingPathComponent(name)) }
        addTeardownBlock { try? FileManager.default.removeItem(at: kept) }
        rig.launcher.startErrorsByKind[.claude] = .notSignedIn("Please run /login")
        let phone = try await allowedPhone()
        func now(_ id: UUID) -> RemoteChat? {
            phone.events.reduce(nil) { chat, event in
                if case .chat(let new) = event, new.id == id { return new }
                guard case .changed(let change) = event, change.chat == id, var next = chat else { return chat }
                next.apply(change)
                return next
            }
        }
        func live(_ id: UUID) -> AgentPaneChat? { ProjectSpaces.allChats.first { $0.projectKey == id } }
        phone.ask(.watch(chat: trip.wireKey, have: nil, most: 40))
        _ = await waitUntil(timeout: 8) { now(trip.wireKey)?.entries.contains { $0.text == "Start in Ribeira." } == true }
        XCTAssertEqual(now(trip.wireKey)?.entries.map(\.kind), ["user", "agent", "agent", "notice"])
        XCTAssertTrue(now(trip.wireKey)?.entries.last?.text.contains("isn't signed in") == true)
        XCTAssertNil(live(trip.wireKey), "nothing stays open here for it")
        // Its answers' pictures are there too, and nothing else is.
        func media(_ name: String) async -> RemoteMedia? {
            phone.ask(.media(id: name, chat: trip.wireKey, RemoteMediaAsk("aere-media:\(name)", press: nil, part: .init(of: .small))))
            func answer() -> RemoteMedia? { phone.events.lazy.compactMap { if case .media(name, let media) = $0 { media } else { nil } }.first }
            _ = await waitUntil(timeout: 10, pollIntervalMilliseconds: 20) { answer() != nil }
            return answer()
        }
        let river = await media("river.png"), other = await media("other.png")
        XCTAssertEqual(river?.state, .here)
        XCTAssertNotNil(river?.part.flatMap { NSImage(data: $0.data) })
        XCTAssertEqual(other?.state, .missing)

        let new = UUID()
        phone.ask(.newChat(id: "n1", chat: new, folder: nil, agent: "codex", text: "And with rain?", setup: RemoteChatSetup(goesOnFrom: trip.wireKey)))
        _ = await waitUntil(timeout: 12) { phone.answer(to: "n1") != nil }
        XCTAssertEqual(phone.answer(to: "n1"), .some(nil))
        _ = await waitUntil(timeout: 8) { live(new).map { !$0.isTakingOver && !$0.isBusy } == true }
        let note = live(new)?.entries.first { EarlierChats.isNote(from: $0.from) }.flatMap { entry -> String? in if case .user(let text, _) = entry.kind { text } else { nil } } ?? ""
        XCTAssertTrue(note.contains("Two days in Porto"), note)
        XCTAssertTrue(EarlierChats.hasWords(new))
        XCTAssertNil(live(trip.wireKey))
        // The river it showed goes on with the chat.
        XCTAssertTrue(FileManager.default.fileExists(atPath: AgentPaneMediaDesk.folder(of: new).appendingPathComponent("river.png").path))
        try? FileManager.default.removeItem(at: AgentPaneMediaDesk.folder(of: new))
    }

    /// (iPhone, 2026-12-25) The notes chats outside projects share, read and changed from the phone. Never anything beside them.
    func testThePhoneReadsAndChangesTheNotes() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("notes-phone-\(UUID().uuidString)", isDirectory: true)
        ProjectMemoryTool.resetForTests()
        ProjectMemoryTool.folderOverride = folder
        addTeardownBlock {
            MainActor.assumeIsolated {
                AereSettings.shared.setAgentsRemember(true)
                ProjectMemoryTool.folderOverride = nil
                ProjectMemoryTool.resetForTests()
            }
            try? FileManager.default.removeItem(at: folder)
        }
        _ = try await machinesRig()
        let phone = try await allowedPhone()
        func notes() -> RemoteNotes? { phone.events.lazy.compactMap { if case .notes(let notes) = $0 { notes } else { nil } }.last }
        func text(_ id: String) -> String?? { phone.events.lazy.compactMap { if case .note(id, let text) = $0 { text as String?? } else { nil } }.first }
        func change(_ id: String, _ change: RemoteNoteChange) async -> String?? {
            phone.ask(.changeNote(id: id, change))
            _ = await waitUntil(timeout: 5) { phone.answer(to: id) != nil }
            return phone.answer(to: id)
        }
        XCTAssertNil(notes(), "only when it asks")
        phone.ask(.notes(true))
        _ = await waitUntil(timeout: 5) { notes() != nil }
        XCTAssertEqual(notes()?.isOn, true)
        XCTAssertEqual(notes()?.count, 0)
        let owner = try XCTUnwrap(notes()?.groups.first?.id)

        let saved = await change("c1", .save(owner: owner, file: nil, name: "", text: "# Metric units\nNever inches."))
        XCTAssertEqual(saved, .some(nil))
        _ = await waitUntil(timeout: 5) { notes()?.count == 1 }
        let note = try XCTUnwrap(notes()?.groups.first?.notes.first)
        XCTAssertEqual(note.name, "Metric units", "named by its first line")
        phone.ask(.note(id: "r1", owner: owner, file: note.file))
        _ = await waitUntil(timeout: 5) { text("r1") != nil }
        XCTAssertEqual(text("r1"), .some("# Metric units\nNever inches."))

        // Sent again after a broken line: it is there. Another one on the same subject: in words for a person.
        let again = await change("c1b", .save(owner: owner, file: nil, name: "", text: "# Metric units\nNever inches."))
        XCTAssertEqual(again, .some(nil))
        let other = await change("c1c", .save(owner: owner, file: nil, name: "Metric units", text: "Always feet."))
        XCTAssertEqual(other, .some("There is a note on this already: \u{201C}Metric units\u{201D}. Add it there."))
        XCTAssertEqual(notes()?.count, 1)

        // An agent changed it since the phone read it: said once, then the person's goes there.
        let old = "# Metric units\nNever inches.", mine = RemoteNoteChange.save(owner: owner, file: note.file, name: "Metric units", text: "Metric, always.", was: "Older")
        let held = await change("c1d", mine)
        XCTAssertEqual(held, .some(RemoteNoteChange.changedMeanwhile))
        phone.ask(.note(id: "r1b", owner: owner, file: note.file))
        _ = await waitUntil(timeout: 5) { text("r1b") != nil }
        XCTAssertEqual(text("r1b"), .some(old), "nothing was lost")
        let sure = await change("c1e", .save(owner: owner, file: note.file, name: "Metric units", text: "Metric, always."))
        XCTAssertEqual(sure, .some(nil))

        // A project's own (2026-12-26), beside them: written and changed the same way, and its rules say what they are.
        let project = try XCTUnwrap(phone.projects.last?.projects.first?.id)
        XCTAssertEqual(notes()?.projects?.map(\.id), [project])
        XCTAssertEqual(notes()?.projects?.first?.notes, [])
        let theirs = await change("p1", .save(owner: project, file: nil, name: "", text: "# Paper sizes\nA4 only."))
        XCTAssertEqual(theirs, .some(nil))
        _ = await waitUntil(timeout: 5) { notes()?.projects?.first?.notes.count == 1 }
        let paper = try XCTUnwrap(notes()?.projects?.first?.notes.first)
        XCTAssertEqual(paper.name, "Paper sizes")
        XCTAssertEqual(notes()?.count, 1, "not among the shared ones")
        XCTAssertEqual(ProjectMemoryTool.items(for: project).filter { !$0.isIndex }.map(\.name), ["Paper sizes"])
        phone.ask(.note(id: "p2", owner: project, file: paper.file))
        _ = await waitUntil(timeout: 5) { text("p2") != nil }
        XCTAssertEqual(text("p2"), .some("# Paper sizes\nA4 only."))
        let thrown = await change("p3", .delete(owner: project, file: paper.file))
        XCTAssertEqual(thrown, .some(nil))
        XCTAssertEqual(ProjectMemoryTool.items(for: project).filter { !$0.isIndex }.count, 0)

        // Nothing but notes, and only of what is there.
        for (id, whose, file) in [("r2", UUID(), note.file), ("r3", owner, "../../secret.md"), ("r4", owner, "MEMORY.md")] {
            phone.ask(.note(id: id, owner: whose, file: file))
            _ = await waitUntil(timeout: 5) { text(id) != nil }
            XCTAssertEqual(text(id), .some(nil), file)
        }

        let deleted = await change("c2", .delete(owner: owner, file: note.file))
        XCTAssertEqual(deleted, .some(nil))
        XCTAssertEqual(notes()?.count, 0, "the list came before the answer")
        let back = await change("c3", .putBack(owner: owner, file: note.file))
        XCTAssertEqual(back, .some(nil))
        _ = await waitUntil(timeout: 5) { notes()?.count == 1 }
        XCTAssertEqual(notes()?.groups.first?.notes.first?.name, "Metric units")

        let off = await change("c4", .remember(false))
        XCTAssertEqual(off, .some(nil))
        _ = await waitUntil(timeout: 5) { notes()?.isOn == false }
        XCTAssertFalse(AereSettings.shared.agentsRemember)
        XCTAssertEqual(notes()?.count, 1, "the notes stay")
    }

    /// (iPhone, 2026-12-25) A look from afar isn't a use: it leaves nothing behind that can't be opened, and changes no choice made here.
    func testALookFromThePhoneChangesNothingHere() async throws {
        let (rig, controller, _, _, _, _) = try await machinesRig()
        let panes = controller.agentPaneController
        rig.launcher.historyByKind[.codex] = ["old-long", "old-broken"].map { AgentChatSessionSummary(id: $0, title: "", cwd: nil, updatedAt: nil) }
        rig.launcher.replay["old-long"] = (0..<40).map { ("Question \($0)", "Answer \($0)") }
        rig.launcher.choiceList = rig.launcher.choiceList.filter { $0.kind != .codex }
            + [AgentPaneAgentChoice(kind: .codex, displayName: "Codex", isAvailable: true, unavailableReason: nil, models: [])]
        panes.forgetChoicesForTests()
        _ = await panes.findAgents(within: 5)
        XCTAssertTrue(panes.readyChoices.contains { $0.kind == .codex }, "another agent than the one used last")
        func old(_ session: String) -> AgentPaneLastChat {
            var chat = AgentPaneLastChat(kind: .codex, sessionID: session, cwd: nil, title: session)
            chat.profileID = controller.currentSpace.profileID
            chat.savedAt = Date(timeIntervalSinceNow: -86_400)
            AgentPaneRecentChats.record(chat)
            return chat
        }
        let long = old("old-long").wireKey, broken = old("old-broken").wireKey
        let phone = try await allowedPhone()
        func chats(_ id: UUID) -> [RemoteChat] { phone.events.compactMap { if case .chat(let chat) = $0, chat.id == id { chat } else { nil } } }

        // Gone again before it was opened: no agent starts for it.
        let before = panes.chats.count
        phone.ask(.watch(chat: broken, have: nil, most: 10))
        phone.ask(.unwatch(chat: broken))
        phone.ask(.watch(chat: long, have: nil, most: 10))
        _ = await waitUntil(timeout: 8) { chats(long).last?.entries.last?.text.contains("Answer 39") == true }
        XCTAssertEqual(chats(long).last?.entries.count, 10, "only the end it asked for")
        XCTAssertEqual(chats(long).last?.hidden, 70)
        XCTAssertFalse(phone.events.contains { if case .changed(let change) = $0 { change.chat == long && (change.entries?.count ?? 0) > 10 } else { false } }, "and not all of it as a change")
        XCTAssertEqual(panes.chats.count, before + 1)
        XCTAssertEqual(AgentPaneLastAgent.load(), .claude, "the agent the person used last")

        // It goes to sleep while it is on the phone: its messages stay there.
        let opened = try XCTUnwrap(panes.chatHolding("old-long")), sent = phone.events.count
        panes.closeChat(opened, ask: false, reselect: false)
        _ = await waitUntil(timeout: 3) { phone.events.count > sent && RemoteHostChats.isAsleep(long) }
        _ = await waitUntil(timeout: 5) { phone.events.dropFirst(sent).contains { if case .changed(let change) = $0 { change.chat == long && change.state?.line.hasPrefix("Asleep") == true } else { false } } }
        XCTAssertFalse(phone.events.dropFirst(sent).contains { if case .changed(let change) = $0 { change.chat == long && change.dropped != nil } else { false } })

        // One that can't be opened says why, and leaves no chat here, however often it is looked at.
        rig.launcher.loadsFailAfterReplay = true
        for _ in 0..<2 {
            phone.ask(.watch(chat: broken, have: nil, most: 10))
            _ = await waitUntil(timeout: 8) { phone.chatNow?.id == broken && phone.chatNow?.entries.first?.text.contains("open this chat") == true }
            XCTAssertTrue(phone.chatNow?.entries.first?.text.contains("open this chat") == true, phone.chatNow?.entries.first?.text ?? "nothing")
            phone.ask(.unwatch(chat: broken))
        }
        XCTAssertEqual(panes.chats.count, before)
        XCTAssertTrue(AgentPaneRecentChats.load().contains { $0.sessionID == "old-broken" }, "it isn't forgotten")
        XCTAssertEqual(AgentPaneLastAgent.load(), .claude)
    }

    /// (iPhone, 2026-12-25) OpenCode starts with the keys saved in Aere, and reading one asks for Touch ID on this Mac. A look from a phone
    /// doesn't start it then; a message does.
    func testALookFromThePhoneNeverAsksForTouchID() async throws {
        let records = FileManager.default.temporaryDirectory.appendingPathComponent("earlier-key-\(UUID().uuidString)", isDirectory: true)
        EarlierChats.resetForTests()
        EarlierChats.folderOverride = records
        addTeardownBlock {
            MainActor.assumeIsolated { EarlierChats.resetForTests(); EarlierChats.folderOverride = nil }
            try? FileManager.default.removeItem(at: records)
        }
        let (rig, controller, _, _, _, _) = try await machinesRig()
        let panes = controller.agentPaneController, profile = controller.currentSpace.profileID
        rig.launcher.historyByKind[.opencode] = ["old", "older", "oldest"].map { AgentChatSessionSummary(id: $0, title: "", cwd: nil, updatedAt: nil) }
        rig.launcher.replay["old"] = [("Water the ferns", "Done")]
        rig.launcher.replay["older"] = [("Feed the cat", "Fed")]
        rig.launcher.replay["oldest"] = [("Two days in Porto", "Start in Ribeira.")]
        rig.launcher.choiceList = rig.launcher.choiceList.filter { $0.kind != .opencode }
            + [AgentPaneAgentChoice(kind: .opencode, displayName: "OpenCode", isAvailable: true, unavailableReason: nil, models: [])]
        panes.forgetChoicesForTests()
        _ = await panes.findAgents(within: 5)
        AgentCredentials.shared.resetForTests()
        addTeardownBlock { @MainActor in AgentCredentials.shared.resetForTests() }
        func save(_ secret: String, expires: Date?) async {
            let isSaved = await AgentCredentials.shared.store.save(AgentCredential(secret: secret, expiresAt: expires), provider: .openrouter, account: AgentAccountCatalog.keyAccounts(for: .openrouter)[0], profileID: profile)
            XCTAssertTrue(isSaved)
        }
        func chat(_ session: String) -> UUID {
            var old = AgentPaneLastChat(kind: .opencode, sessionID: session, cwd: nil, title: session)
            old.profileID = profile
            old.savedAt = Date(timeIntervalSinceNow: -86_400)
            AgentPaneRecentChats.record(old)
            return old.wireKey
        }
        let key = chat("old"), older = chat("older"), oldest = chat("oldest"), phone = try await allowedPhone()

        // A key that has expired isn't read.
        await save("sk-test-0000", expires: Date(timeIntervalSinceNow: -60))
        phone.ask(.watch(chat: older, have: nil, most: 10))
        _ = await waitUntil(timeout: 8) { phone.chatNow?.entries.contains { $0.text.contains("Fed") } == true }
        XCTAssertEqual(phone.chatNow?.entries.contains { $0.text.contains("Fed") }, true, "a look opens it")
        phone.ask(.unwatch(chat: older))

        await save("sk-test-1234", expires: nil)
        let before = rig.launcher.clients.count
        phone.ask(.watch(chat: key, have: nil, most: 10))
        _ = await waitUntil(timeout: 8) { phone.chatNow?.entries.first?.text.contains("Touch ID") == true }
        XCTAssertEqual(phone.chatNow?.entries.first?.text.contains("Touch ID"), true, phone.chatNow?.entries.first?.text ?? "nothing")
        XCTAssertEqual(rig.launcher.clients.count, before, "its agent wasn't started")

        phone.ask(.send(id: "go", project: RemoteWire.noProject, chat: key, text: "And the roses"))
        _ = await waitUntil(timeout: 8) { phone.chatNow?.entries.contains { $0.text.contains("You said: And the roses") } == true }
        XCTAssertEqual(phone.answer(to: "go"), .some(nil))
        XCTAssertEqual(rig.launcher.clients.count, before + 1)
        XCTAssertEqual(rig.launcher.profiles.last, profile)

        // So does one that goes on from it with another agent, also right after a look.
        phone.ask(.watch(chat: oldest, have: nil, most: 10))
        _ = await waitUntil(timeout: 8) { phone.chatNow?.id == oldest && phone.chatNow?.entries.first?.text.contains("Touch ID") == true }
        phone.ask(.newChat(id: "on", chat: UUID(), folder: nil, agent: "claude", text: "And with rain?", setup: RemoteChatSetup(goesOnFrom: oldest)))
        _ = await waitUntil(timeout: 12) { phone.answer(to: "on") != nil }
        XCTAssertEqual(phone.answer(to: "on"), .some(nil))
    }

    /// (iPhone, 2026-12-25) Model, mode, thinking and folder are picked on the phone: the agent's own lists, and never the mode that asks nobody.
    func testThePhonePicksHowAChatWorks() async throws {
        let (rig, controller, _, _, _, _) = try await machinesRig()
        let panes = controller.agentPaneController
        var options = FakePaneChatClient.sampleOptions
        let mode = try XCTUnwrap(options.firstIndex { $0.category == "mode" }), other = try XCTUnwrap(options[mode].choices.last { $0.value != "bypassPermissions" }?.value)
        if !options[mode].choices.contains(where: { $0.value == "auto" }) { options[mode].choices.insert(.init(value: "auto", name: "Auto"), at: 0) }
        if !options[mode].choices.contains(where: { $0.value == "bypassPermissions" }) { options[mode].choices.append(.init(value: "bypassPermissions", name: "Bypass Permissions")) }
        rig.launcher.optionsByKind[.claude] = options
        AgentPaneOptionsMemory.remember(options, for: .claude)
        let home = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("aere-picks-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: home.appendingPathComponent("code/fern"), withIntermediateDirectories: true)
        RemoteHostProjects.homeOverride = home.path
        addTeardownBlock { @MainActor in
            AgentPaneOptionsMemory.clear()
            AgentWorkplaceMemory.resetForTests()
            try? FileManager.default.removeItem(at: home)
        }
        let phone = try await allowedPhone()
        func offers(_ chat: UUID?) -> [RemoteOption]? {
            phone.events.reversed().lazy.compactMap { if case .options(let said) = $0, said.agent == "claude", said.chat == chat { said.options } else { nil } }.first
        }
        func value(_ kind: String, of chat: UUID?) -> String? { offers(chat)?.first { $0.kind == kind }?.value }
        _ = await waitUntil(timeout: 5) { offers(nil) != nil }
        XCTAssertEqual(phone.projects.last?.capabilities.contains(.takesPicks), true)
        XCTAssertEqual(offers(nil)?.first { $0.kind == "mode" }?.choices.filter { $0.onlyThere == true }.map(\.value), ["bypassPermissions"])
        let models = try XCTUnwrap(offers(nil)?.first { $0.kind == "model" }), model = try XCTUnwrap(models.choices.first { $0.value != models.value }?.value)
        phone.ask(.folders(id: "f1", path: "~/code"))
        _ = await waitUntil(timeout: 5) { phone.events.contains { if case .folders("f1", let found) = $0 { found.folders.map(\.name) == ["fern"] } else { false } } }
        XCTAssertTrue(phone.events.contains { if case .folders("f1", let found) = $0 { found.folders.map(\.name) == ["fern"] } else { false } })

        // The mode that never asks is refused, and nothing starts.
        let new = UUID(), before = panes.chats.count
        phone.ask(.newChat(id: "n1", chat: new, folder: "~/code/fern", agent: "claude", text: "Water the ferns", setup: RemoteChatSetup(picks: ["mode": "bypassPermissions"])))
        _ = await waitUntil(timeout: 5) { phone.answer(to: "n1") != nil }
        XCTAssertEqual(phone.answer(to: "n1"), .some(RemotePhoneLimits.onlyOnTheMac))
        XCTAssertEqual(panes.chats.count, before)

        phone.ask(.watch(chat: new, have: nil, most: 40))
        phone.ask(.newChat(id: "n2", chat: new, folder: "~/code/fern", agent: "claude", text: "Water the ferns", setup: RemoteChatSetup(picks: [models.id: model, "mode": other, "gone": "x"])))
        _ = await waitUntil(timeout: 8) { phone.answer(to: "n2") != nil && value("model", of: new) == model && value("mode", of: new) == other }
        XCTAssertEqual(phone.answer(to: "n2"), .some(nil))
        XCTAssertEqual(value("model", of: new), model)
        XCTAssertEqual(value("mode", of: new), other)
        let chat = try XCTUnwrap(panes.chats.first { $0.projectKey == new })
        _ = await waitUntil(timeout: 5) { chat.phase == .ready && chat.configOptions.first(where: \.isModel)?.currentValue == model }
        XCTAssertEqual(chat.configOptions.first(where: \.isModel)?.currentValue, model, "the agent has it, not only the chip")
        XCTAssertEqual(chat.configOptions.first { $0.category == "mode" }?.currentValue, other)
        XCTAssertEqual(chat.workplace.folder?.standardizedFileURL.path, home.appendingPathComponent("code/fern").standardizedFileURL.path)

        // In the chat that runs now.
        phone.ask(.option(id: "o1", chat: new, option: models.id, value: models.value))
        phone.ask(.option(id: "o2", chat: new, option: "mode", value: "bypassPermissions"))
        phone.ask(.option(id: "o3", chat: new, option: models.id, value: "not-a-model"))
        _ = await waitUntil(timeout: 8) { phone.answer(to: "o3") != nil }
        XCTAssertEqual(phone.answer(to: "o1"), .some(nil))
        XCTAssertEqual(phone.answer(to: "o2"), .some(RemotePhoneLimits.onlyOnTheMac))
        XCTAssertNotNil(phone.answer(to: "o3") ?? nil)
        XCTAssertEqual(value("model", of: new), models.value, "said before the answer")
        XCTAssertEqual(chat.permissionOption?.currentValue, other)

        // (2026-12-29) Once the phone warned the person it is taken, in this chat and in a new one.
        phone.ask(.option(id: "o4", chat: new, option: "mode", value: "bypassPermissions", isSure: true))
        _ = await waitUntil(timeout: 8) { phone.answer(to: "o4") != nil }
        XCTAssertEqual(phone.answer(to: "o4"), .some(nil))
        XCTAssertEqual(chat.configOptions.first { $0.category == "mode" }?.currentValue, "bypassPermissions")
        let free = UUID()
        phone.ask(.newChat(id: "n3", chat: free, folder: nil, agent: "claude", text: "And the moss", setup: RemoteChatSetup(picks: ["mode": "bypassPermissions"], isSure: true)))
        _ = await waitUntil(timeout: 8) { panes.chats.first { $0.projectKey == free }?.configOptions.first { $0.category == "mode" }?.currentValue == "bypassPermissions" }
        XCTAssertEqual(phone.answer(to: "n3"), .some(nil))
        XCTAssertEqual(panes.chats.first { $0.projectKey == free }?.configOptions.first { $0.category == "mode" }?.currentValue, "bypassPermissions")
        XCTAssertEqual(value("mode", of: nil), "auto", "the next one asks again")
    }

    /// (iPhone, 2026-12-29) How agents work here, seen and changed from the phone: the same settings as in Settings ▸ AI Agents.
    func testThePhoneSetsHowAgentsWork() async throws {
        let (rig, _, _, _, _, _) = try await machinesRig()
        var options = FakePaneChatClient.sampleOptions
        let at = try XCTUnwrap(options.firstIndex { $0.category == "mode" })
        options[at].choices = [.init(value: "auto", name: "Auto"), .init(value: "plan", name: "Plan"), .init(value: "bypassPermissions", name: "Bypass Permissions")]
        options[at].currentValue = "auto"
        rig.launcher.optionsByKind[.claude] = options
        AgentPaneOptionsMemory.remember(options, for: .claude)
        let modeID = options[at].id, models = try XCTUnwrap(options.first(where: \.isModel)), model = try XCTUnwrap(models.choices.first { $0.value != models.currentValue }?.value)
        let defaults = AereSettings.shared.defaults, keys = [AgentPanePermissionDefault.usualKey(.claude), AgentPaneChat.rememberedKey(.claude, models.id)]
        addTeardownBlock { @MainActor in
            AgentPaneOptionsMemory.clear()
            keys.forEach { defaults.removeObject(forKey: $0) }
            ProjectAnswers.resetForTests()
        }
        let phone = try await allowedPhone()
        func said() -> RemoteAgentSettings? { phone.events.reversed().lazy.compactMap { if case .settings(let said) = $0 { said } else { nil } }.first }
        func usual(_ id: String) -> String? { said()?.agent("claude")?.options.first { $0.id == id }?.value }
        func offered() -> RemoteOption? { phone.events.reversed().lazy.compactMap { if case .options(let said) = $0, said.agent == "claude", said.chat == nil { said.options.first { $0.kind == "mode" } } else { nil } }.first }
        func change(_ id: String, _ change: RemoteSettingChange) async -> String? {
            phone.ask(.changeSetting(id: id, change))
            _ = await waitUntil(timeout: 5) { phone.answer(to: id) != nil }
            return phone.answer(to: id) ?? "no answer"
        }
        _ = await waitUntil(timeout: 5) { offered() != nil }
        XCTAssertEqual(phone.projects.last?.capabilities.contains(.takesSettings), true)
        XCTAssertNil(said(), "only while its page is open there")
        phone.ask(.settings(true))
        _ = await waitUntil(timeout: 5) { said() != nil }
        XCTAssertEqual(usual(modeID), "auto")

        let first = await change("s1", .usual(agent: "claude", option: models.id, value: model))
        XCTAssertNil(first)
        XCTAssertEqual(usual(models.id), model, "said before the answer")
        XCTAssertEqual(AgentPaneOptionsMemory.predicted(for: .claude).first(where: \.isModel)?.currentValue, model)
        let planned = await change("s2", .usual(agent: "claude", option: modeID, value: "plan"))
        XCTAssertNil(planned)
        XCTAssertEqual(AgentPanePermissionDefault.usual(for: .claude, in: options[at]), "plan")

        // One that never asks, only after a warning. The phone's own chats don't start in it by themselves, but it hears of it.
        let refused = await change("s3", .usual(agent: "claude", option: modeID, value: "bypassPermissions"))
        XCTAssertEqual(refused, RemotePhoneLimits.onlyOnTheMac)
        XCTAssertEqual(usual(modeID), "plan")
        let sure = await change("s4", .usual(agent: "claude", option: modeID, value: "bypassPermissions", isSure: true))
        XCTAssertNil(sure)
        XCTAssertEqual(usual(modeID), "bypassPermissions")
        _ = await waitUntil(timeout: 5) { offered()?.usual == "bypassPermissions" }
        XCTAssertEqual(offered()?.usual, "bypassPermissions")
        XCTAssertNotEqual(offered()?.value, "bypassPermissions")

        let own = await change("s5", .usual(agent: "claude", option: modeID, value: nil))
        XCTAssertNil(own)
        XCTAssertEqual(said()?.agent("claude")?.keepsOwnMode, true)
        for (id, wrong) in [("s6", RemoteSettingChange.usual(agent: "claude", option: models.id, value: nil)), ("s7", .usual(agent: "claude", option: modeID, value: "gone")),
                            ("s8", .usual(agent: "nobody", option: modeID, value: "plan"))] {
            let answer = await change(id, wrong)
            XCTAssertNotNil(answer, id)
        }

        let answers = await change("s11", .answersProjects(true))
        XCTAssertNil(answers)
        XCTAssertTrue(ProjectAnswers.isAllowed)
        // Changed here: it shows there.
        AgentPanePermissionDefault.setUsual("plan", for: .claude)
        ProjectAnswers.isAllowed = false
        _ = await waitUntil(timeout: 5) { said()?.answersProjects == false && usual(modeID) == "plan" }
        XCTAssertEqual(said()?.answersProjects, false)
        XCTAssertEqual(usual(modeID), "plan")
        _ = await waitUntil(timeout: 5) { offered()?.value == "plan" }
        XCTAssertEqual(offered()?.value, "plan")

        let mac = await RemoteHostActions.perform(.changeSetting(id: "s12", .answersProjects(true)), device: "mac", isPhone: false)
        XCTAssertEqual(mac, RemotePhoneLimits.onlyOnTheMac)
        phone.ask(.settings(false))
        phone.ask(.tryAlert(id: "after"))
        _ = await waitUntil(timeout: 5) { phone.answer(to: "after") != nil }
        let count = phone.events.count { if case .settings = $0 { true } else { false } }
        AgentPanePermissionDefault.setUsual("auto", for: .claude)
        // (Said in one go, the settings before what a new chat starts with: once that is here, they would be too.)
        _ = await waitUntil(timeout: 5) { offered()?.value == "auto" }
        XCTAssertEqual(offered()?.value, "auto")
        XCTAssertEqual(phone.events.count { if case .settings = $0 { true } else { false } }, count, "nobody looks any more")
    }

    /// (iPhone, 2026-12-25) What "/" offers here travels to the phone, and with Aere's own controls what they do.
    func testThePhoneHasTheAgentsCommands() async throws {
        let (rig, controller, _, _, _, _) = try await machinesRig()
        let panes = controller.agentPaneController, phone = try await allowedPhone()
        rig.launcher.commandsByKind[.claude] = [AgentChatCommand(name: "compact", description: "Make it shorter", hint: "[what to keep]"), AgentChatCommand(name: "model", description: "Its own")]
        func said(_ chat: UUID?) -> [RemoteAgentCommand]? {
            phone.events.reversed().lazy.compactMap { if case .commands(let said) = $0, said.agent == "claude", said.chat == chat { said.commands } else { nil } }.first
        }
        let new = UUID()
        phone.ask(.watch(chat: new, have: nil, most: 40))
        phone.ask(.newChat(id: "n1", chat: new, folder: nil, agent: "claude", text: "Hello"))
        _ = await waitUntil(timeout: 8) { said(new)?.first?.name == "compact" }
        let all = try XCTUnwrap(said(new))
        XCTAssertEqual(all.prefix(2), [RemoteAgentCommand(name: "compact", line: "Make it shorter", hint: "[what to keep]"), RemoteAgentCommand(name: "model", line: "Its own")])
        XCTAssertEqual(all.filter { $0.name == "model" }.count, 1, "the agent's own wins")
        let clear = try XCTUnwrap(all.first { $0.name == "clear" })
        XCTAssertEqual(clear.act, "newChat")
        XCTAssertEqual(clear.aliases, ["reset", "new"])
        XCTAssertEqual(all.first { $0.name == "mcp" }?.act, "tools")

        // A skill that came since. A new chat has only what the agent listed itself, outside any folder.
        let chat = try XCTUnwrap(panes.chats.first { $0.projectKey == new })
        chat.skillsOnDisk([("water-plants", "Every morning")], inNewChat: true)
        _ = await waitUntil(timeout: 5) { said(new)?.contains { $0.name == "water-plants" && $0.inNewChat == true } == true }
        XCTAssertEqual(said(new)?.first { $0.name == "water-plants" }?.line, "Every morning")
        RemoteHost.shared.projectsChanged()
        _ = await waitUntil(timeout: 5) { said(nil)?.contains { $0.name == "compact" } == true }
        XCTAssertEqual(said(nil)?.first?.name, "compact")
        XCTAssertNotEqual(said(nil)?.contains { $0.name == "water-plants" }, true)

        // One of Aere's own never reaches the agent, from a phone that didn't know it yet.
        _ = await waitUntil(timeout: 5) { chat.phase == .ready }
        phone.ask(.send(id: "s1", project: RemoteWire.noProject, chat: new, text: "/clear"))
        phone.ask(.send(id: "s2", project: RemoteWire.noProject, chat: new, text: "/compact the plan"))
        _ = await waitUntil(timeout: 5) { phone.answer(to: "s2") != nil }
        XCTAssertNotNil(phone.answer(to: "s1") ?? nil)
        XCTAssertEqual(phone.answer(to: "s2"), .some(nil))
        XCTAssertEqual(chat.entries.compactMap { if case .user(let text, _) = $0.kind { text } else { nil } }, ["Hello", "/compact the plan"])
    }

    /// (iPhone, 2026-12-25) A phone makes a project, once, only in a folder it is shown. (2026-12-29) It makes a folder beside those too, nowhere else.
    func testThePhoneMakesAProject() async throws {
        let (_, _, _, space, _, _) = try await machinesRig()
        let phone = try await allowedPhone(), home = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("aere-phone-home-\(UUID().uuidString)")
        for name in ["site", ".keys"] { try FileManager.default.createDirectory(at: home.appendingPathComponent(name), withIntermediateDirectories: true) }
        RemoteHostProjects.homeOverride = home.path
        addTeardownBlock { @MainActor in
            RemoteHostProjects.homeOverride = nil
            try? FileManager.default.removeItem(at: home)
        }
        XCTAssertEqual(phone.projects.last?.capabilities.contains(.makesProjects), true)
        let count = AereProjects.allOpen().count, id = UUID()
        phone.ask(.project(id: "p1", .add(folder: "~/.keys", name: "Keys", agent: "claude", id: UUID())))
        phone.ask(.project(id: "p2", .add(folder: "/", name: "All", agent: "claude", id: UUID())))
        phone.ask(.project(id: "p3", .add(folder: "~/site", name: nil, agent: "claude", id: id)))
        phone.ask(.project(id: "p4", .add(folder: "~/site", name: nil, agent: "claude", id: id)))
        phone.ask(.project(id: "p6", .folder(project: space, path: "~/.keys", .add)))
        XCTAssertEqual(phone.projects.last?.capabilities.contains(.makesFolders), true)
        for (id, path) in [("m1", "~/new"), ("m2", "~/site/next"), ("m3", "~/.keys/new"), ("m4", "~/.new"), ("m5", "~/../elsewhere"), ("m6", home.path + "-beside"), ("m7", "~/site/no/such"), ("m8", "~/site")] {
            phone.ask(.project(id: id, .makeFolder(path: path)))
        }
        _ = await waitUntil(timeout: 10) { phone.answer(to: "m8") != nil && phone.projects.last?.projects.contains { $0.id == id } == true }
        for made in ["m1", "m2"] { XCTAssertEqual(phone.answer(to: made), .some(nil), made) }
        for refused in ["p1", "p2", "p6", "m3", "m4", "m5", "m6", "m7", "m8"] { XCTAssertNotNil(phone.answer(to: refused) ?? nil, refused) }
        XCTAssertEqual(phone.answer(to: "p3"), .some(nil))
        XCTAssertEqual(phone.answer(to: "p4"), .some(nil), "the same one")
        XCTAssertEqual(AereProjects.allOpen().count, count + 1)
        XCTAssertEqual(AereProjects.project(id)?.name, "site")
        // A chat may work in a folder it isn't shown, but that doesn't make it one for a project.
        phone.ask(.newChat(id: "n1", chat: UUID(), folder: "~/.keys", agent: "claude", text: "Hello"))
        phone.ask(.project(id: "p8", .add(folder: "~/.keys", name: "Keys", agent: "claude", id: UUID())))
        _ = await waitUntil(timeout: 8) { phone.answer(to: "p8") != nil }
        XCTAssertEqual(phone.answer(to: "n1"), .some(nil))
        XCTAssertNotNil(phone.answer(to: "p8") ?? nil)
        XCTAssertEqual(AereProjects.project(id)?.folders.map(\.path), [home.path + "/site"])
        XCTAssertNotNil(AereProjects.project(space))
        for made in ["new", "site/next"] { XCTAssertTrue(FileManager.default.fileExists(atPath: home.path + "/" + made), made) }
        for refused in [home.path + "/.keys/new", home.path + "/.new", home.path + "-beside", home.path + "/site/no"] { XCTAssertFalse(FileManager.default.fileExists(atPath: refused), refused) }
    }

    /// (iPhone, 2026-12-25) A project's menu and its settings, from a phone.
    func testThePhoneChangesAProject() async throws {
        let (rig, controller, _, space, coordinator, _) = try await machinesRig(hasCodex: true)
        let phone = try await allowedPhone(), old = try XCTUnwrap(AereProjects.project(space))
        // (An agent that hasn't said its models yet has none to pick.)
        AgentPaneOptionsMemory.remember(FakePaneChatClient.sampleOptions, for: .claude)
        addTeardownBlock { @MainActor in
            AgentPaneOptionsMemory.clear()
            _ = ProjectInstructions.save("", in: space)
            ProjectModels.resetForTests()
            ProjectSpaces.setMuted(space, false)
        }
        XCTAssertEqual(phone.projects.last?.capabilities.contains(.changesProjects), true)
        func done(_ id: String) async -> String? {
            _ = await waitUntil(timeout: 8) { phone.answer(to: id) != nil }
            return phone.answer(to: id) ?? "no answer"
        }
        func now() -> RemoteProject? { phone.projects.last?.projects.first { $0.id == space } }

        phone.ask(.project(id: "r1", .rename(project: space, name: " The\n garden ")))
        phone.ask(.project(id: "r2", .rename(project: space, name: " \n ")))
        phone.ask(.project(id: "m1", .mute(project: space, true)))
        let empty = await done("r2"), muted = await done("m1")
        XCTAssertNotNil(empty)
        XCTAssertNil(muted)
        _ = await waitUntil(timeout: 5) { now()?.isMuted == true && now()?.name == "The garden" }
        XCTAssertEqual(now()?.name, "The garden")
        XCTAssertTrue(ProjectSpaces.isMuted(space))
        XCTAssertEqual(AereProjects.project(space)?.folders, old.folders)
        phone.ask(.project(id: "m2", .mute(project: space, false)))
        _ = await waitUntil(timeout: 5) { now()?.isMuted == nil }
        XCTAssertFalse(ProjectSpaces.isMuted(space))

        // Its instructions: never over words that were written here meanwhile.
        XCTAssertTrue(ProjectInstructions.save("Metric.", in: space))
        phone.ask(.projectSettings(id: "s1", project: space))
        _ = await waitUntil(timeout: 5) { phone.settings["s1"] != nil }
        let settings = try XCTUnwrap(phone.settings["s1"] ?? nil)
        XCTAssertEqual(settings.instructions, "Metric.")
        XCTAssertTrue(ProjectInstructions.save("Metric. No emoji.", in: space))
        phone.ask(.project(id: "i1", .instruct(project: space, "Metric units.", before: "Metric.")))
        let over = await done("i1")
        XCTAssertNotNil(over)
        XCTAssertEqual(ProjectInstructions.text(in: space), "Metric. No emoji.")
        phone.ask(.project(id: "i2", .instruct(project: space, String(repeating: "x", count: settings.most + 1), before: "Metric. No emoji.")))
        phone.ask(.project(id: "i3", .instruct(project: space, "Metric units.", before: "Metric. No emoji.")))
        let long = await done("i2"), saved = await done("i3")
        XCTAssertNotNil(long)
        XCTAssertNil(saved)
        XCTAssertEqual(ProjectInstructions.text(in: space), "Metric units.")

        // Its models: what this Mac's own menu offers, and nothing else.
        let model = try XCTUnwrap(settings.models.first { $0.id == "thread.\(coordinator.choice.kind.rawValue)" }, "\(settings.models.map(\.id))"), other = try XCTUnwrap(model.choices.last)
        XCTAssertEqual(model.value, "")
        phone.ask(.project(id: "o1", .model(project: space, option: model.id, value: "no such model")))
        phone.ask(.project(id: "o2", .model(project: space, option: "thread.nobody", value: "")))
        phone.ask(.project(id: "o3", .model(project: space, option: model.id, value: other.value)))
        let unknown = await done("o1"), nobody = await done("o2"), taken = await done("o3")
        XCTAssertNotNil(unknown)
        XCTAssertNotNil(nobody)
        XCTAssertNil(taken)
        XCTAssertEqual(ProjectModels.picked(.thread, coordinator.choice.kind, in: space), other.value)
        phone.ask(.project(id: "o4", .model(project: space, option: model.id, value: "")))
        let automatic = await done("o4")
        XCTAssertNil(automatic)
        XCTAssertNil(ProjectModels.picked(.thread, coordinator.choice.kind, in: space))
        // Another agent's: from then on it is the one threads start with, also when that model was picked there before.
        XCTAssertEqual(now()?.threadAgent, coordinator.choice.kind.rawValue)
        AgentPaneOptionsMemory.remember(FakePaneChatClient.sampleOptions, for: .codex)
        ProjectModels.pick(other.value, for: .thread, .codex, in: space)
        phone.ask(.project(id: "o5", .model(project: space, option: "thread.codex", value: other.value)))
        let moved = await done("o5")
        XCTAssertNil(moved)
        _ = await waitUntil(timeout: 5) { now()?.threadAgent == "codex" }
        XCTAssertEqual(now()?.threadAgent, "codex")
        phone.ask(.projectSettings(id: "s3", project: space))
        _ = await waitUntil(timeout: 5) { phone.settings["s3"] != nil }
        let threads = (phone.settings["s3"] ?? nil)?.models.filter { $0.id.hasPrefix("thread.") }
        XCTAssertEqual(threads?.first?.id, "thread.codex")
        XCTAssertEqual(threads?.first?.name, "Threads")

        // Put away: out of the phone's list, and all of it still here.
        phone.ask(.project(id: "a1", .archive(project: space)))
        phone.ask(.project(id: "a2", .archive(project: space)))
        phone.ask(.project(id: "m3", .mute(project: space, true)))
        phone.ask(.projectSettings(id: "s2", project: space))
        let away = await done("a1"), again = await done("a2"), late = await done("m3")
        XCTAssertNil(away)
        XCTAssertNil(again)
        XCTAssertNotNil(late)
        _ = await waitUntil(timeout: 5) { phone.settings["s2"] != nil && now() == nil }
        XCTAssertEqual(phone.settings["s2"], .some(nil))
        XCTAssertNil(now())
        XCTAssertEqual(AereProjects.project(space)?.isArchived, true)
        XCTAssertNotEqual(coordinator.phase, .closed)
        AereProjects.edit(space) { $0.isArchived = false }
        _ = await waitUntil(timeout: 5) { now() != nil }
        XCTAssertNotNil(now())
        _ = (rig, controller)
    }

    /// (Plugins & Skills, 2026-12-29) An agent's page from a phone: switched, updated once the person knows what the new version runs, removed;
    /// and what the agent brings to a project, off in that one.
    func testThePhoneChangesAnAgentsPlugins() async throws {
        let home = URL(fileURLWithPath: "/tmp/aere-phone-plugins-\(UUID().uuidString.prefix(8).lowercased())", isDirectory: true)
        let installed = home.appendingPathComponent("installed/docs", isDirectory: true)
        try FileManager.default.createDirectory(at: installed, withIntermediateDirectories: true)
        let id = "docs@claude-plugins-official", notes = "notes@claude-plugins-official"
        // (Not by where anything is on this Mac.)
        func key(_ id: String) -> String { RemoteHostPlugins.key(of: .plugin(.init(id: id))) }
        let item = key(id)
        let plugins = FakePluginsHarness(kind: .claude, AgentPluginSetup(plugins: [.init(id: id, version: "1.0.0", folder: installed), .init(id: notes, version: "1.0.0")]))
        var offer = ProjectPluginListing.Offer(market: .claude, source: ProjectPluginSource(repo: "a/b"), version: "1.1.0")
        offer.slug = "docs"
        ProjectMarketplace.testLists = [[ProjectPluginListing(id: "docs", name: "Docs", summary: "What docs does", maker: "Example", offers: [offer])]]
        AgentPluginInside.testFetch = { asked in
            var contents = ProjectPluginContents()
            if asked.source.repo == "a/b" { contents.hooks = [.init(event: "SessionStart", command: "node start.js")] }
            return ProjectPluginDownload(folder: home.appendingPathComponent("fetched-\(UUID().uuidString)", isDirectory: true), source: asked.source, contents: contents)
        }
        AgentPluginsServices.testHarness = { $0 == .claude ? plugins : nil }
        let tools = FakeToolsHarness(kind: .claude, servers: [])
        AgentToolsServices.testHarness = { $0 == .claude ? tools : nil }
        AgentToolsServices.testHome = home
        AgentPluginsBoard.shared.resetForTests()
        ProjectKit.folderOverride = home.appendingPathComponent("Kits", isDirectory: true)
        addTeardownBlock { @MainActor in
            AgentPluginsServices.testHarness = nil
            AgentToolsServices.testHarness = nil
            AgentToolsServices.testHome = nil
            AgentPluginInside.testFetch = nil
            ProjectMarketplace.shared.resetForTests()
            AgentPluginsBoard.shared.resetForTests()
            ProjectKit.resetForTests()
            try? FileManager.default.removeItem(at: home)
        }
        let (_, _, _, space, _, _) = try await machinesRig()
        let phone = try await allowedPhone()
        XCTAssertEqual(phone.projects.last?.pluginAgents?.map(\.kind), ["claude", "codex", "antigravity", "opencode"])
        func look() -> RemotePlugins? { phone.events.lazy.compactMap { if case .plugins(let look) = $0 { look } else { nil } }.last }
        func row(_ id: String) -> RemotePlugins.Item? { look()?.items.first { $0.id == id } }
        func change(_ press: String, _ item: String, _ change: RemotePluginChange) async -> String? {
            phone.ask(.changePlugin(id: press, agent: "claude", item: item, change))
            _ = await waitUntil(timeout: 10) { phone.answer(to: press) != nil }
            return phone.answer(to: press) ?? "no answer"
        }
        XCTAssertNil(look(), "only when it asks")
        phone.ask(.plugins(agent: "claude"))
        _ = await waitUntil(timeout: 10) { row(item)?.newer == "1.1.0" }
        XCTAssertEqual(row(item)?.newer, "1.1.0")
        XCTAssertEqual(row(item)?.isOn, true)

        let off = await change("p1", item, .turn(on: false))
        XCTAssertNil(off)
        XCTAssertEqual(plugins.log, ["off \(id)"])
        _ = await waitUntil(timeout: 5) { row(item)?.isOn == false }
        XCTAssertEqual(row(item)?.isOn, false)
        let on = await change("p2", item, .turn(on: true))
        XCTAssertNil(on)

        // The new version runs something of its own: nothing happens until the person was told so.
        let asks = await change("p3", item, .update(to: "1.1.0")), words = try XCTUnwrap(RemotePluginChange.asked(in: asks))
        XCTAssertEqual(words, "Runs a script by itself when a chat starts")
        XCTAssertFalse(plugins.log.contains("update \(id)"))
        let wrong = await change("p4", item, .update(to: "1.1.0", knows: "Nothing"))
        XCTAssertNotNil(RemotePluginChange.asked(in: wrong))
        XCTAssertFalse(plugins.log.contains("update \(id)"))
        let updated = await change("p5", item, .update(to: "1.1.0", knows: words))
        XCTAssertNil(updated)
        XCTAssertEqual(plugins.log.last, "update \(id)")
        _ = await waitUntil(timeout: 5) { row(item) != nil && row(item)?.newer == nil }
        XCTAssertNil(row(item)?.newer)

        // In a project: off there, and the agent's own setting is as it was.
        func brought() -> RemoteProjectSettings.AgentItem? {
            phone.events.lazy.compactMap {
                switch $0 {
                case .projectSettings(_, let settings): settings
                case .projectSetup(space, let settings): settings
                default: nil
                }
            }.last?.agentItems?.first { $0.id == "plugin/docs" }
        }
        phone.ask(.projectSettings(id: "s1", project: space))
        _ = await waitUntil(timeout: 10) { brought() != nil }
        XCTAssertEqual(brought()?.isOn, true)
        XCTAssertEqual(brought()?.agents, ["claude"])
        let calls = plugins.log
        phone.ask(.project(id: "p6", .agentItem(project: space, item: "plugin/docs", on: false)))
        _ = await waitUntil(timeout: 5) { phone.answer(to: "p6") != nil && brought()?.isOn == false }
        XCTAssertEqual(phone.answer(to: "p6"), .some(nil))
        XCTAssertEqual(brought()?.isOn, false)
        XCTAssertEqual(ProjectSharedTools.leftOut(for: .claude, in: space), .init(plugins: [id]))
        XCTAssertEqual(plugins.log, calls)

        let gone = await change("p7", item, .remove), again = await change("p8", item, .remove), late = await change("p9", item, .turn(on: true))
        XCTAssertNil(gone)
        XCTAssertNil(again, "that is what was asked")
        XCTAssertNotNil(late)
        _ = await waitUntil(timeout: 5) { row(item) == nil }
        XCTAssertNil(row(item))

        // The page is closed: nothing more is said.
        phone.ask(.plugins(agent: nil))
        let said = phone.events.count { if case .plugins = $0 { true } else { false } }
        let other = await change("p10", key(notes), .turn(on: false))
        XCTAssertNil(other)
        XCTAssertEqual(phone.events.count { if case .plugins = $0 { true } else { false } }, said)
    }

    /// (iPhone, 2026-12-26) What its Context tab has, from a phone, and what is changed here shows there.
    func testThePhoneSetsAProjectUp() async throws {
        let home = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("aere-phone-setup-\(UUID().uuidString)")
        for name in ["site", ".keys", "skill"] { try FileManager.default.createDirectory(at: home.appendingPathComponent(name), withIntermediateDirectories: true) }
        try Data("---\nname: release-post\ndescription: Use it for releases.\n---\nHow to.\n".utf8).write(to: home.appendingPathComponent("skill/SKILL.md"))
        ProjectKit.folderOverride = home.appendingPathComponent("Kits", isDirectory: true)
        let trash = ProjectSkills.trash
        ProjectSkills.trash = { skill in
            let trashed = home.appendingPathComponent("Trash-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.moveItem(at: skill, to: trashed)
            return trashed
        }
        let (_, controller, _, space, coordinator, _) = try await machinesRig()
        RemoteHostProjects.homeOverride = home.path
        addTeardownBlock { @MainActor in
            RemoteHostProjects.homeOverride = nil
            ProjectSkills.trash = trash
            ProjectKit.resetForTests()
            for rule in ProjectCoordinator.allowedKinds(in: space) { ProjectCoordinator.revoke(rule, in: space) }
            try? FileManager.default.removeItem(at: home)
        }
        _ = try await ProjectSkills.add(home.appendingPathComponent("skill"), to: space)
        ProjectCoordinator.allow("edit", in: space)
        let phone = try await allowedPhone()
        XCTAssertEqual(phone.projects.last?.capabilities.contains(.setsUpProjects), true)
        func change(_ id: String, _ change: RemoteProjectChange) async -> String? {
            phone.ask(.project(id: id, change))
            _ = await waitUntil(timeout: 10) { phone.answer(to: id) != nil }
            return phone.answer(to: id) ?? "no answer"
        }
        func setup() -> RemoteProjectSettings? {
            phone.events.lazy.compactMap {
                switch $0 {
                case .projectSettings(_, let settings): settings
                case .projectSetup(space, let settings): settings
                default: nil
                }
            }.last
        }
        phone.ask(.projectSettings(id: "s1", project: space))
        _ = await waitUntil(timeout: 10) { setup() != nil }
        XCTAssertEqual(setup()?.folders, [])
        XCTAssertEqual(setup()?.parts?.map { [$0.kind, $0.name, $0.line, "\($0.isOn)"] }, [["skill", "release-post", "Use it for releases.", "true"]])
        XCTAssertEqual(setup()?.allowed?.map(\.id), ["edit"])

        // Folders: only one that a phone is shown, and nothing of the folder itself is touched.
        for path in ["", " ", "~", "/", home.path] {
            let whole = await change("f0" + path, .folder(project: space, path: path, .add))
            XCTAssertNotNil(whole, path)
        }
        let hidden = await change("f1", .folder(project: space, path: "~/.keys", .add)), added = await change("f2", .folder(project: space, path: "~/site", .add))
        XCTAssertNotNil(hidden)
        XCTAssertNil(added)
        let path = home.path + "/site"
        _ = await waitUntil(timeout: 5) { setup()?.folders?.count == 1 }
        XCTAssertEqual(setup()?.folders?.map(\.path), [path])
        XCTAssertNil(setup()?.folders?.first?.ownCopy, "no git project")
        let copy = await change("f3", .folder(project: space, path: path, .ownCopy(true))), twice = await change("f4", .folder(project: space, path: "~/site", .add))
        XCTAssertNotNil(copy)
        XCTAssertNil(twice)
        XCTAssertEqual(AereProjects.project(space)?.folders.count, 1)
        // Changed here: the phone hears of it without asking.
        AereProjects.edit(space) { $0.folders = [] }
        _ = await waitUntil(timeout: 5) { setup()?.folders == [] }
        XCTAssertEqual(setup()?.folders, [])
        XCTAssertTrue(FileManager.default.fileExists(atPath: path))

        // Its skill, off and gone.
        let skill = try XCTUnwrap(setup()?.parts?.first?.id)
        let off = await change("k1", .part(project: space, part: skill, .turn(on: false)))
        XCTAssertNil(off)
        XCTAssertEqual(ProjectSkills.skills(in: space).map(\.isOn), [false])
        _ = await waitUntil(timeout: 5) { setup()?.parts?.first?.isOn == false }
        XCTAssertEqual(setup()?.parts?.first?.isOn, false)
        let gone = await change("k2", .part(project: space, part: skill, .remove)), again = await change("k3", .part(project: space, part: skill, .remove))
        let late = await change("k4", .part(project: space, part: skill, .turn(on: true))), unknown = await change("k5", .part(project: space, part: "../x", .turn(on: true)))
        XCTAssertNil(gone)
        XCTAssertNil(again, "that is what was asked")
        XCTAssertNotNil(late)
        XCTAssertNotNil(unknown)
        XCTAssertEqual(ProjectSkills.skills(in: space).count, 0)

        // What is allowed without asking is only ever taken back.
        let back = await change("a1", .disallow(project: space, rule: "edit")), never = await change("a2", .disallow(project: space, rule: "execute:rm"))
        XCTAssertNil(back)
        XCTAssertNil(never)
        XCTAssertEqual(ProjectCoordinator.allowedKinds(in: space), [])
        _ = await waitUntil(timeout: 5) { setup()?.allowed == [] }
        XCTAssertEqual(setup()?.allowed, [])

        // One of Aere's icons.
        let leaf = ProjectIcon.stamp(ProjectStamp.allCases[1], ProjectStampColor.allCases[2]).stored.icon
        let icon = await change("i1", .icon(project: space, leaf)), nonsense = await change("i2", .icon(project: space, "picture"))
        XCTAssertNil(icon)
        XCTAssertNotNil(nonsense)
        XCTAssertEqual(AereProjects.project(space)?.icon.stored.icon, leaf)

        // Another coordinator chat, once: the same press again finds the old one gone.
        let old = coordinator.projectKey
        let anew = await change("c1", .newCoordinator(project: space, chat: old)), other = await change("c2", .newCoordinator(project: space, chat: UUID()))
        XCTAssertNil(anew)
        XCTAssertNil(other)
        XCTAssertTrue(ProjectDeletion.isHidden(thread: old) || ProjectDeletion.coordinatorKey(in: space) != old)

        // Away and back, then gone for good, with its folder still here.
        AereProjects.edit(space) { $0.folders = [.init(path: path, mode: .inPlace, isGit: false)] }
        let away = await change("p1", .archive(project: space))
        XCTAssertNil(away)
        _ = await waitUntil(timeout: 5) { phone.projects.last?.archived?.map(\.id) == [space] }
        XCTAssertEqual(phone.projects.last?.archived?.map(\.name), ["Field Notes"])
        XCTAssertFalse(phone.projects.last?.projects.contains { $0.id == space } ?? true)
        let returned = await change("p2", .unarchive(project: space))
        XCTAssertNil(returned)
        _ = await waitUntil(timeout: 5) { phone.projects.last?.projects.contains { $0.id == space } == true }
        XCTAssertEqual(AereProjects.project(space)?.isArchived, false)
        let deleted = await change("p3", .remove(project: space)), more = await change("p4", .icon(project: space, leaf))
        XCTAssertNil(deleted)
        XCTAssertNotNil(more)
        _ = await waitUntil(timeout: 5) { phone.projects.last?.projects.contains { $0.id == space } == false }
        XCTAssertFalse(phone.projects.last?.projects.contains { $0.id == space } ?? true)
        XCTAssertTrue(FileManager.default.fileExists(atPath: path))
        _ = controller
    }

    /// (iPhone, 2026-12-25) The buttons of a message in line: only of one that Aere still holds, and only of that one.
    func testThePhoneChangesWhatWaits() async throws {
        let (rig, controller, _, _, _, _) = try await machinesRig()
        let panes = controller.agentPaneController, phone = try await allowedPhone(), key = UUID()
        phone.ask(.newChat(id: "n1", chat: key, folder: nil, agent: "claude", text: "[slow] go"))
        phone.ask(.watch(chat: key, have: nil, most: 40))
        _ = await waitUntil(timeout: 8) { panes.chats.first { $0.projectKey == key }?.isRunning == true }
        let chat = try XCTUnwrap(panes.chats.first { $0.projectKey == key }), client = try XCTUnwrap(rig.launcher.clients.last)
        let long = String(repeating: "Water. ", count: 1_000)
        ["One", "Two", "Three", long].forEach { chat.queue($0, delivery: .afterTurn) }
        func now() -> RemoteChatState? { phone.chatNow?.state }
        _ = await waitUntil(timeout: 5) { now()?.waiting.count == 4 }
        XCTAssertEqual(now()?.waiting.prefix(3), ["One", "Two", "Three"])
        let held = try XCTUnwrap(now()?.held).compactMap { $0 }
        XCTAssertEqual(held.map(\.hasMore), [nil, nil, nil, true], "the end of the long one is only here")

        // The agent's to-do list comes along, and goes with the next turn.
        XCTAssertNil(now()?.steps)
        client.emitForTests(.plan([.init(content: "Measure\nthe beds", status: .completed), .init(content: "Draw them", status: .inProgress), .init(content: "Buy seeds", status: .pending)]))
        _ = await waitUntil(timeout: 5) { now()?.steps != nil }
        XCTAssertEqual(now()?.steps, [RemoteStep("Measure the beds", state: RemoteStep.done), RemoteStep("Draw them", state: RemoteStep.now), RemoteStep("Buy seeds")])

        phone.ask(.queue(id: "q1", chat: key, item: held[0].id, text: "One", .takeBack))
        // (An id that belongs to another message by now.)
        phone.ask(.queue(id: "q2", chat: key, item: held[1].id, text: "One", .remove))
        phone.ask(.queue(id: "q3", chat: key, item: held[3].id, text: try XCTUnwrap(now()?.waiting.last), .remove))
        _ = await waitUntil(timeout: 5) { phone.answer(to: "q3") != nil && now()?.waiting.count == 2 }
        XCTAssertEqual(phone.answer(to: "q1"), .some(nil))
        XCTAssertNotNil(phone.answer(to: "q2") ?? nil)
        XCTAssertEqual(phone.answer(to: "q3"), .some(nil))
        XCTAssertEqual(now()?.waiting, ["Two", "Three"])
        XCTAssertNil(chat.draftToRestore?.text, "nothing in this Mac's box")

        phone.ask(.queue(id: "q4", chat: key, item: held[2].id, text: "Three", .sendNow))
        _ = await waitUntil(timeout: 8) { phone.answer(to: "q4") != nil && client.prompts.count > 1 }
        XCTAssertEqual(phone.answer(to: "q4"), .some(nil))
        XCTAssertEqual(chat.entries.compactMap { if case .user(let text, _) = $0.kind { text } else { nil } }.dropFirst().first?.hasPrefix("Three"), true)
        _ = await waitUntil(timeout: 5) { now()?.steps == nil }
        XCTAssertNil(now()?.steps)
        phone.ask(.queue(id: "q5", chat: key, item: held[2].id, text: "Three", .remove))
        _ = await waitUntil(timeout: 5) { phone.answer(to: "q5") != nil }
        XCTAssertNotNil(phone.answer(to: "q5") ?? nil, "the agent has it")
    }

    /// (iPhone, 2026-12-25) A thread that is started on the phone: as Start on the New thread card here, under the id it has there.
    func testThePhoneStartsAThread() async throws {
        let (_, controller, window, space, coordinator, _) = try await machinesRig()
        let panes = controller.agentPaneController, phone = try await allowedPhone(), first = window.firstResponder
        func rows() -> [RemoteThread] { phone.projects.last?.projects.first { $0.id == space }?.threads ?? [] }
        XCTAssertEqual(phone.projects.last?.capabilities.contains(.startsThreads), true)

        let key = UUID(), file = Data("Water at six".utf8), id = UUID()
        phone.ask(.file(id: "f1", RemoteFilePart(file: id, name: "Notes.txt", total: file.count, from: 0, data: file)))
        phone.ask(.watch(chat: key, have: nil, most: 40))
        phone.ask(.newChat(id: "t1", chat: key, folder: nil, agent: "claude", text: "Write the docs", files: [id], project: space))
        // Sent again after a line that broke.
        phone.ask(.newChat(id: "t1", chat: key, folder: nil, agent: "claude", text: "Write the docs", files: [id], project: space))
        func said() -> [String] {
            ProjectSpaces.threads(in: space).first?.entries.compactMap { if case .user(let text, _) = $0.kind { text } else { nil } } ?? []
        }
        // (While its agent starts, what follows would join the first message.)
        _ = await waitUntil(timeout: 8) { said().count == 1 && ProjectSpaces.threads(in: space).first?.phase == .ready }
        phone.ask(.send(id: "s1", project: space, chat: key, text: "And the notes"))
        _ = await waitUntil(timeout: 8) { phone.answer(to: "s1") != nil && said().count == 2 && rows().first { $0.id == key }?.title == "Write the docs" }
        XCTAssertEqual(phone.answer(to: "t1"), .some(nil))
        XCTAssertEqual(phone.answer(to: "s1"), .some(nil))
        let threads = ProjectSpaces.threads(in: space), thread = try XCTUnwrap(threads.first)
        XCTAssertEqual(threads.count, 1, "started once")
        XCTAssertEqual(thread.projectKey, key)
        XCTAssertEqual(ProjectSpaces.threadID(of: thread), "t1")
        XCTAssertEqual(thread.threadOrigin, .person)
        XCTAssertEqual(said(), ["Write the docs", "And the notes"])
        XCTAssertEqual(thread.entries.first { if case .user = $0.kind { true } else { false } }?.attachments.map(\.name), ["Notes.txt"])
        XCTAssertEqual(rows().first { $0.id == key }?.title, "Write the docs")
        XCTAssertTrue(panes.chat === coordinator && window.firstResponder === first, "nothing comes forward here")
        _ = await waitUntil(timeout: 5) { coordinator.entries.contains { if case .card(let card) = $0.kind, case .threadStarted(key, "t1", _, "Write the docs") = card.kind { true } else { false } } }
        XCTAssertTrue(coordinator.entries.contains { if case .card(let card) = $0.kind, case .threadStarted(key, "t1", _, "Write the docs") = card.kind { true } else { false } }, "its coordinator's chat says so")

        // Not in a project that is archived.
        AereProjects.edit(space) { $0.isArchived = true }
        phone.ask(.newChat(id: "t3", chat: UUID(), folder: nil, agent: "claude", text: "One more", project: space))
        _ = await waitUntil(timeout: 5) { phone.answer(to: "t3") != nil }
        XCTAssertEqual(phone.answer(to: "t3"), .some(RemoteHostActions.noProject))
        XCTAssertEqual(ProjectSpaces.threads(in: space).count, 1)
    }

    /// (iPhone, 2026-12-25) On a Mac where nobody had chatted yet the phone had no model and no mode to pick, whatever the agent. Now each is
    /// asked once, out of sight. One that is signed out stays in the lists and is asked again once it is signed in.
    func testAPhoneHasWhatAnAgentOffersBeforeItsFirstChatHere() async throws {
        let (rig, controller, _, _, _, _) = try await machinesRig()
        let panes = controller.agentPaneController, chats = panes.chats.count
        rig.launcher.choiceList = [.claude, .codex].map { kind in
            AgentPaneAgentChoice(kind: kind, displayName: kind == .claude ? "Claude Code" : "Codex", isAvailable: true, unavailableReason: nil, models: [])
        }
        rig.launcher.optionsByKind[.claude] = FakePaneChatClient.sampleOptions
        rig.launcher.signedOut = [.codex]
        rig.launcher.claudeKeepsSessions()
        rig.launcher.holdsStart = true
        AgentPaneOptionsMemory.clear()
        AgentPaneLastAgent.save(.codex)
        RemoteHostOptions.asksInTests = true
        addTeardownBlock { @MainActor in
            AgentPaneOptionsMemory.clear()
            AgentPaneSignInMemory.set(.codex, needsSignIn: false)
        }
        let before = rig.launcher.clients.count, phone = try await allowedPhone()
        func said(_ agent: String) -> RemoteOptions? {
            phone.events.reversed().lazy.compactMap { if case .options(let said) = $0, said.agent == agent, said.chat == nil { said } else { nil } }.first
        }
        _ = await waitUntil(timeout: 5) { said("claude")?.isComing == true && rig.launcher.clients.count > before }
        XCTAssertEqual(said("claude")?.isComing, true, "the phone can say that it is coming")
        rig.launcher.holdsStart = false
        rig.launcher.clients.forEach { $0.releaseStart() }
        _ = await waitUntil(timeout: 8) { said("claude")?.options.isEmpty == false && said("codex")?.isComing == nil && phone.projects.compactMap(\.agents).last?.last?.isSignedOut == true }
        XCTAssertEqual(said("claude")?.options.contains { $0.kind == "model" }, true)
        XCTAssertNil(said("claude")?.isComing)
        XCTAssertNil(said("codex")?.isComing)
        XCTAssertEqual(said("codex")?.options, [])
        XCTAssertEqual(phone.projects.compactMap(\.agents).last?.map(\.kind), ["claude", "codex"], "Codex stays")
        XCTAssertEqual(phone.projects.compactMap(\.agents).last?.map(\.isSignedOut), [nil, true], "and the phone can say why")
        XCTAssertEqual(AgentPaneSignInMemory.load(), [], "nor does it leave this Mac's own menu")
        XCTAssertEqual(rig.launcher.clients.count, before + 2)

        // Nothing of it stays here.
        XCTAssertEqual(panes.chats.count, chats)
        XCTAssertEqual(phone.projects.reduce(nil) { $1.chats(after: $0) } ?? [], [])
        XCTAssertEqual(AgentPaneLastAgent.load(), .codex, "nobody used Claude Code")
        // Known from now on.
        phone.connect()
        _ = await waitUntil(timeout: 5) { said("claude")?.options.isEmpty == false }

        // Signed in at the Mac, with the phone still there. Claude Code isn't asked again.
        rig.launcher.signedOut = []
        rig.launcher.optionsByKind[.codex] = FakePaneChatClient.sampleOptions
        AgentPaneSignInMemory.set(.codex, needsSignIn: false)
        _ = await waitUntil(timeout: 8) { said("codex")?.options.isEmpty == false && phone.projects.compactMap(\.agents).last?.last?.isSignedOut == nil }
        XCTAssertEqual(phone.projects.compactMap(\.agents).last?.map(\.isSignedOut), [nil, nil])
        XCTAssertEqual(said("codex")?.options.contains { $0.kind == "model" }, true)
        XCTAssertEqual(rig.launcher.clients.count, before + 3)

        // Never another agent than the one that was picked.
        let held = panes.chats.count
        phone.ask(.newChat(id: "n1", chat: UUID(), folder: nil, agent: "opencode", text: "Water the ferns"))
        _ = await waitUntil(timeout: 5) { phone.answer(to: "n1") != nil }
        XCTAssertEqual(phone.answer(to: "n1"), "OpenCode isn\u{2019}t set up on that Mac any more.")
        XCTAssertEqual(panes.chats.count, held)
    }

    func testMidProbeInvalidationDropsStaleResultAndQueuesReplacement() async throws {
        let (rig, _, _, _, _, _) = try await machinesRig()
        rig.launcher.choiceList = [.init(kind: .opencode, displayName: "OpenCode", isAvailable: true, unavailableReason: nil, models: [])]
        let oldOptions = [
            AgentChatConfigOption(id: "model", name: "Model", category: "model", currentValue: "opencode/free-old", choices: [
                .init(value: "opencode/free-old", name: "Old Free"),
            ]),
        ]
        let newOptions = [
            AgentChatConfigOption(id: "model", name: "Model", category: "model", currentValue: "opencode-go/new-model", choices: [
                .init(value: "opencode-go/new-model", name: "New Go"),
            ]),
        ]
        rig.launcher.optionsByKind[.opencode] = oldOptions
        rig.launcher.holdsStart = true
        AgentPaneOptionsMemory.clear()
        RemoteHostOptions.asksInTests = true
        addTeardownBlock { @MainActor in
            AgentPaneOptionsMemory.clear()
            RemoteHostOptions.resetForTests()
        }

        let before = rig.launcher.clients.count
        _ = try await allowedPhone()
        _ = await waitUntil(timeout: 5) { rig.launcher.clients.count == before + 1 }
        let staleClient = rig.launcher.clients.last!

        // Account changes while the first probe is suspended: invalidate cache & queue replacement.
        rig.launcher.optionsByKind[.opencode] = newOptions
        rig.launcher.holdsStart = false
        RemoteHostOptions.signInsChanged(for: .opencode)

        // Release the suspended pre-invalidation probe: its old model list must be dropped, then replacement runs.
        staleClient.releaseStart()
        _ = await waitUntil(timeout: 8) {
            rig.launcher.clients.count >= before + 2
                && AgentPaneOptionsMemory.last(for: .opencode).first?.choices.first?.value == "opencode-go/new-model"
        }
        XCTAssertEqual(rig.launcher.clients.count, before + 2, "replacement probe ran after suspended probe drained")
        XCTAssertEqual(AgentPaneOptionsMemory.last(for: .opencode).first?.choices.map(\.value), ["opencode-go/new-model"])
    }

    func testInvalidationDuringPayWaitPreservesReplacementProbeOwnership() async throws {
        let (rig, _, _, _, _, _) = try await machinesRig()
        rig.launcher.choiceList = [.init(kind: .claude, displayName: "Claude Code", isAvailable: true, unavailableReason: nil, models: [])]
        let oldOptions = [
            AgentChatConfigOption(id: "model", name: "Model", category: "model", currentValue: "old-model", choices: [
                .init(value: "old-model", name: "Old Model"),
            ]),
            AgentChatConfigOption(id: "mode", name: "Mode", category: "mode", currentValue: "default", choices: [
                .init(value: "default", name: "Ask"),
            ]),
        ]
        let newOptions = [
            AgentChatConfigOption(id: "model", name: "Model", category: "model", currentValue: "new-model", choices: [
                .init(value: "new-model", name: "New Model"),
            ]),
            AgentChatConfigOption(id: "mode", name: "Mode", category: "mode", currentValue: "default", choices: [
                .init(value: "default", name: "Ask"),
            ]),
        ]
        rig.launcher.optionsByKind[.claude] = oldOptions
        AgentPaneOptionsMemory.clear()
        RemoteHostOptions.asksInTests = true
        addTeardownBlock { @MainActor in
            AgentPaneOptionsMemory.clear()
            RemoteHostOptions.resetForTests()
        }

        let before = rig.launcher.clients.count
        _ = try await allowedPhone()
        // Wait until first probe has published options (`asking` cleared) while still waiting for pay (`open` still held).
        _ = await waitUntil(timeout: 5) {
            rig.launcher.clients.count == before + 1
                && !RemoteHostOptions.asking.contains(.claude)
                && RemoteHostOptions.open.contains(.claude)
        }
        XCTAssertTrue(RemoteHostOptions.open.contains(.claude), "reservation stays open during pay wait")

        // Invalidate during the pay wait: replacement must queue and run after the old probe closes.
        rig.launcher.optionsByKind[.claude] = newOptions
        RemoteHostOptions.signInsChanged(for: .claude)
        _ = await waitUntil(timeout: 8) {
            rig.launcher.clients.count >= before + 2
                && AgentPaneOptionsMemory.last(for: .claude).first?.choices.first?.value == "new-model"
                && !RemoteHostOptions.open.contains(.claude)
        }
        XCTAssertEqual(rig.launcher.clients.count, before + 2)
        XCTAssertEqual(AgentPaneOptionsMemory.last(for: .claude).first?.choices.map(\.value), ["new-model"])
    }

    func testExplicitSignOutBlocksPhoneDiscoveryAndAsyncPrep() async throws {
        let (rig, _, _, _, _, _) = try await machinesRig()
        rig.launcher.choiceList = [.init(kind: .codex, displayName: "Codex", isAvailable: true, unavailableReason: nil, models: [])]
        rig.launcher.optionsByKind[.codex] = FakePaneChatClient.sampleOptions
        AgentPaneOptionsMemory.clear()
        RemoteHostOptions.asksInTests = true
        RemoteHostOptions.markExplicitSignOut(.codex, true)
        addTeardownBlock { @MainActor in
            AgentPaneOptionsMemory.clear()
            RemoteHostOptions.resetForTests()
        }

        let before = rig.launcher.clients.count
        _ = try await allowedPhone()
        try? await Task.sleep(for: .milliseconds(250))
        XCTAssertEqual(rig.launcher.clients.count, before, "phone discovery skips explicitly signed-out agent")

        // Trigger sign-in reprobe, then explicitly sign out immediately during async preparation: no probe launches.
        RemoteHostOptions.signInsChanged(for: .codex)
        RemoteHostOptions.markExplicitSignOut(.codex, true)
        try? await Task.sleep(for: .milliseconds(250))
        XCTAssertEqual(rig.launcher.clients.count, before, "sign-out during async prep cancels probe launch")
    }

    func testUsageProbeHeldBehindModelProbeSkipsAfterExplicitSignOut() async throws {
        let (rig, _, _, _, _, _) = try await machinesRig()
        rig.launcher.choiceList = [.init(kind: .claude, displayName: "Claude Code", isAvailable: true, unavailableReason: nil, models: [])]
        rig.launcher.optionsByKind[.claude] = FakePaneChatClient.sampleOptions
        rig.launcher.holdsStart = true
        AgentPaneOptionsMemory.clear()
        RemoteHostOptions.asksInTests = true
        RemoteHostUsage.asksInTests = true
        addTeardownBlock { @MainActor in
            AgentPaneOptionsMemory.clear()
            RemoteHostOptions.resetForTests()
            RemoteHostUsage.resetForTests()
        }

        let before = rig.launcher.clients.count
        _ = try await allowedPhone()
        _ = await waitUntil(timeout: 5) {
            rig.launcher.clients.count == before + 1 && RemoteHostOptions.open.contains(.claude)
        }
        let modelProbe = rig.launcher.clients.last!

        // Enqueue a usage probe while the model probe is open, then explicitly sign out during the wait.
        let usageTask = Task { await RemoteHostUsage.askAgents() }
        try? await Task.sleep(for: .milliseconds(100))
        RemoteHostOptions.markExplicitSignOut(.claude, true)

        // Release the model probe: the queued usage probe must NOT launch a second unseen chat.
        rig.launcher.holdsStart = false
        modelProbe.releaseStart()
        await usageTask.value
        try? await Task.sleep(for: .milliseconds(250))
        XCTAssertEqual(rig.launcher.clients.count, before + 1, "queued usage probe skipped after explicit sign-out")
    }

    /// (Media in chats) A phone gets what the chat names and nothing else, and a website is asked only after a press.
    func testThePhoneGetsTheChatsPicturesAndNothingElse() async throws {
        let (_, _, _, _, coordinator, _) = try await machinesRig()
        let key = coordinator.projectKey, kept = AgentPaneMediaDesk.folder(of: key)
        addTeardownBlock { try? FileManager.default.removeItem(at: kept) }
        XCTAssertTrue(coordinator.send("[media]", context: [], contextNames: nil))
        _ = await waitUntil(timeout: 10) { !coordinator.isBusy && coordinator.entries.count > 2 }
        let phone = try await allowedPhone()
        XCTAssertEqual(phone.projects.last?.capabilities.contains(.showsMedia), true)
        func ask(_ target: String, _ part: RemoteMediaAsk.Part? = nil, press: RemoteMediaAsk.Press? = nil, in chat: UUID? = nil) async -> RemoteMedia? {
            let id = UUID().uuidString
            phone.ask(.media(id: id, chat: chat ?? key, RemoteMediaAsk(target, press: press, part: part)))
            func answer() -> RemoteMedia? { phone.events.lazy.compactMap { if case .media(id, let media) = $0 { media } else { nil } }.first }
            _ = await waitUntil(timeout: 10, pollIntervalMilliseconds: 20) { answer() != nil }
            return answer()
        }
        let all = coordinator.entries.compactMap { if case .agent(let text) = $0.kind { text } else { nil } }.joined(separator: "\n\n")
        let items = AgentPaneMediaText.pieces(AgentPaneMarkdownParser.parse(all)).flatMap { if case .media(let items) = $0 { items } else { [AgentPaneMediaItem]() } }
        XCTAssertEqual(items.count, 3)
        let picture = items[0].target, sound = items[1].target, web = items[2].target
        let early = await ask(picture)
        XCTAssertEqual(early?.state, .offline, "only a chat it looks at")

        phone.ask(.watch(chat: key, have: nil, most: nil))
        _ = await waitUntil(timeout: 5) { phone.chat != nil }
        let chat = try XCTUnwrap(phone.chat)
        XCTAssertEqual(chat.sizes?[picture]?.count, 2, "its place is there before it is")
        XCTAssertEqual(chat.entries.compactMap(\.activity).flatMap(\.tools).compactMap(\.media).flatMap { $0 }.map(\.words), ["screen.png"])

        let about = await ask(picture)
        XCTAssertEqual(about?.state, .here)
        XCTAssertEqual(about?.mediaType, .png)
        XCTAssertNil(about?.part)
        let small = await ask(picture, .init(of: .small))
        XCTAssertNotNil(small?.part.flatMap { NSImage(data: $0.data) })
        let song = await ask(sound, .init(of: .whole))
        XCTAssertEqual(song?.part?.data, FakePaneChatClient.sampleSound)
        XCTAssertEqual(song?.part?.total, FakePaneChatClient.sampleSound.count)
        let rest = await ask(sound, .init(of: .whole, from: 10))
        XCTAssertEqual(rest?.part?.data, FakePaneChatClient.sampleSound.dropFirst(10).prefix(RemoteWire.maxPartBytes).withUnsafeBytes { Data($0) })

        // Nothing the chat doesn't name, however it is asked for.
        let other = kept.appendingPathComponent("other.png")
        try FakePaneChatClient.samplePicture.write(to: other)
        for target in [other.path, "aere-media:other.png", "/etc/hosts", "https://pictures.aere-test.com/other.png", "aere-file:\(UUID().uuidString)"] {
            for press in [nil, RemoteMediaAsk.Press.show] {
                let found = await ask(target, .init(of: .whole), press: press)
                XCTAssertEqual(found?.state, .missing, target)
                XCTAssertNil(found?.part)
            }
        }

        let bytes = FakePaneChatClient.samplePicture
        LinkSafety.setResolverForTests { _ in nil }
        defer { LinkSafety.setResolverForTests(nil) }
        let log = MediaAskLog()
        coordinator.media.fetch = { url, _ in log.add(url.absoluteString); return .page(bytes, contentType: "image/png", finalURL: url, truncated: false) }
        let waits = await ask(web, .init(of: .small))
        XCTAssertEqual(waits?.state, .asks)
        XCTAssertEqual(log.all, [], "nobody pressed")
        let shown = await ask(web, .init(of: .small), press: .show)
        XCTAssertEqual(shown?.state, .here)
        XCTAssertNotNil(shown?.part)
        XCTAssertEqual(log.all, [web])
        _ = await waitUntil(timeout: 5) { phone.events.contains { if case .mediaChanged(key) = $0 { true } else { false } } }
        XCTAssertTrue(phone.events.contains { if case .mediaChanged(key) = $0 { true } else { false } }, "others that wait beside it may be there now")
        let here = await coordinator.media.find(items[2])
        guard case .file = here else { return XCTFail("a press there counts here: \(here)") }
    }

    /// (iPhone, 2026-12-25) A phone opens what the agents made: each file as the view here gets it, of the artifacts a chat's cards name and no others.
    func testThePhoneOpensWhatAnAgentMade() async throws {
        let storage = FileManager.default.temporaryDirectory.appendingPathComponent("aere-artifacts-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: storage, withIntermediateDirectories: true)
        AereArtifacts.resetForTests()
        AereArtifacts.storageOverride = storage
        addTeardownBlock { @MainActor in
            AereArtifacts.resetForTests()
            AereArtifacts.storageOverride = nil
            try? FileManager.default.removeItem(at: storage)
        }
        let (_, _, _, _, coordinator, _) = try await machinesRig()
        let key = coordinator.projectKey, maker = try XCTUnwrap(ArtifactMCPTools.maker(of: coordinator))
        func make(_ title: String, _ kind: ArtifactKind, _ content: String) async throws -> AereArtifact {
            try await AereArtifacts.create(title: title, kind: kind, summary: "", payload: ArtifactFiles.payload(content: content, kind: kind), by: maker)
        }
        let long = "<!doctype html><h1>Garden</h1>" + String(repeating: "<p>Beds and paths.</p>", count: 20_000)
        let page = try await make("Garden plan", .page, long), doc = try await make("Seeds", .doc, "# Seeds\n\n<script>x()</script>"), other = try await make("Not in a chat", .page, "<p>x</p>")
        for one in [page, doc] {
            ArtifactCardTicket(coordinator, tool: "create_artifact", arguments: ["title": one.title], card: ArtifactCard(state: .making, title: one.title, kind: one.kind)).saved(one, version: 1, isUpdate: false, note: "")
        }

        let phone = try await allowedPhone()
        XCTAssertEqual(phone.projects.last?.capabilities.contains(.showsArtifacts), true)
        func ask(_ artifact: UUID, _ file: String? = nil, version: Int = 1, from: Int = 0) async -> RemoteArtifact? {
            let id = UUID().uuidString
            phone.ask(.artifact(id: id, chat: key, RemoteArtifactAsk(artifact, part: file.map { .init(version: version, file: $0, from: from) })))
            func answer() -> RemoteArtifact? { phone.events.lazy.compactMap { if case .artifact(id, let one) = $0 { one } else { nil } }.first }
            _ = await waitUntil(timeout: 10, pollIntervalMilliseconds: 20) { answer() != nil }
            return answer()
        }
        let early = await ask(page.id)
        XCTAssertEqual(early?.state, .later, "only of a chat it looks at")
        phone.ask(.watch(chat: key, have: nil, most: nil))
        _ = await waitUntil(timeout: 5) { phone.chat != nil }
        let cards = try XCTUnwrap(phone.chat).entries.compactMap(RemoteCard.init).compactMap { if case .artifact(let one) = $0.kind { one } else { nil } }
        XCTAssertEqual(cards.map(\.artifact), [page.id, doc.id])

        let about = await ask(page.id)
        XCTAssertEqual([about?.title, about?.kind, about?.view, about?.file], ["Garden plan", "page", ArtifactRender.viewFile, "index.html"])
        XCTAssertEqual(about?.version, 1)
        XCTAssertEqual(about?.isAlone, true)
        var whole = Data()
        while true {
            let answer = await ask(page.id, "index.html", from: whole.count), part = try XCTUnwrap(answer?.part)
            XCTAssertLessThanOrEqual(part.data.count, RemoteWire.maxPartBytes)
            whole.append(part.data)
            guard whole.count < part.total, !part.data.isEmpty else { break }
        }
        XCTAssertEqual(whole, ArtifactSchemeHandler.withCSPMeta(Data(long.utf8)), "with the rules in it")
        let shown = await ask(doc.id), name = try XCTUnwrap(shown?.view), view = await ask(doc.id, name), html = String(decoding: view?.part?.data ?? Data(), as: UTF8.self)
        XCTAssertTrue(html.contains("Content-Security-Policy") && html.contains("&lt;script&gt;") && !html.contains("<script>x()"), html)
        for file in [ArtifactRules.kitName, ArtifactRender.scriptFile, ArtifactRules.mermaidFile] {
            let own = await ask(doc.id, file)
            XCTAssertGreaterThan(own?.part?.total ?? 0, 100, file)
        }

        // Nothing else, however it is asked for.
        for (artifact, file, version) in [(other.id, "index.html", 1), (page.id, "../../\(other.id.uuidString.lowercased())/v1/index.html", 1), (page.id, "/etc/hosts", 1), (page.id, "index.html", 2), (UUID(), "index.html", 1)] {
            let found = await ask(artifact, file, version: version)
            XCTAssertEqual(found?.state, .missing, file)
            XCTAssertNil(found?.part)
        }
        let unnamed = await ask(other.id)
        XCTAssertEqual(unnamed?.state, .missing)

        func changes(_ id: UUID) -> Int { phone.events.count { $0 == .artifactChanged(id) } }
        let before = changes(page.id)
        _ = try await AereArtifacts.update(page.id, payload: ArtifactFiles.payload(content: "<p>Smaller</p>", kind: .page), note: "Smaller", title: nil, summary: nil, by: maker)
        _ = await waitUntil(timeout: 5) { changes(page.id) > before }
        let new = await ask(page.id)
        XCTAssertEqual(new?.version, 2)
        XCTAssertEqual(changes(other.id), 0)
        let deleted = changes(page.id)
        AereArtifacts.delete(page.id)
        _ = await waitUntil(timeout: 5) { changes(page.id) > deleted }
        let gone = await ask(page.id), file = await ask(page.id, "index.html")
        XCTAssertEqual([gone?.state, file?.state], [.gone, .gone])
    }

    /// (iPhone, 2026-12-26) The lists of what the agents made: a project's own and that of the chats outside projects, kept up to date, and changed from there.
    func testThePhoneHasTheListsOfWhatAgentsMade() async throws {
        let storage = FileManager.default.temporaryDirectory.appendingPathComponent("aere-artifacts-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: storage, withIntermediateDirectories: true)
        AereArtifacts.resetForTests()
        AereArtifacts.storageOverride = storage
        addTeardownBlock { @MainActor in
            AereArtifacts.resetForTests()
            AereArtifacts.storageOverride = nil
            try? FileManager.default.removeItem(at: storage)
        }
        // (Read at launch, and reset above. Nothing is said before they are read.)
        AereArtifacts.load(for: try browser.workspace)
        await AereArtifacts.waitUntilLoaded()
        let (_, _, _, space, coordinator, _) = try await machinesRig()
        let maker = try XCTUnwrap(ArtifactMCPTools.maker(of: coordinator))
        func make(_ title: String) async throws -> AereArtifact {
            try await AereArtifacts.create(title: title, kind: .page, summary: "", payload: ArtifactFiles.payload(content: "<p>\(title)</p>", kind: .page), by: maker)
        }
        let plan = try await make("Garden plan")
        let phone = try await allowedPhone()
        XCTAssertEqual(phone.projects.last?.capabilities.contains(.listsArtifacts), true)
        func list(_ project: UUID) -> [RemoteArtifactItem]? { phone.events.lazy.compactMap { if case .artifacts(project, let list) = $0 { list } else { nil } }.last }
        func change(_ id: String, _ artifact: UUID, _ edit: RemoteArtifactEdit, in project: UUID) async -> String? {
            phone.ask(.artifactEdit(id: id, project: project, artifact: artifact, edit))
            _ = await waitUntil(timeout: 10) { phone.answer(to: id) != nil }
            return phone.answer(to: id) ?? "no answer"
        }
        _ = await waitUntil(timeout: 5) { list(space) != nil }
        XCTAssertEqual(list(space)?.map(\.title), ["Garden plan"])
        XCTAssertEqual(list(space)?.first?.chat, coordinator.projectKey)
        XCTAssertEqual(list(RemoteWire.noProject) ?? [], [])

        // Made here while the phone looks on, then opened without a chat that names it.
        let seeds = try await make("Seeds")
        _ = await waitUntil(timeout: 5) { list(space)?.count == 2 }
        XCTAssertEqual(list(space)?.map(\.title), ["Seeds", "Garden plan"], "the newest first")
        phone.ask(.artifact(id: "look", chat: space, RemoteArtifactAsk(seeds.id)))
        func looked() -> RemoteArtifact? { phone.events.lazy.compactMap { if case .artifact("look", let one) = $0 { one } else { nil } }.first }
        _ = await waitUntil(timeout: 5) { looked() != nil }
        XCTAssertEqual([looked()?.title, looked()?.state.rawValue], ["Seeds", "here"])

        // Renamed, an older version taken again, copied and deleted from there. Never through another list.
        _ = try await AereArtifacts.update(plan.id, payload: ArtifactFiles.payload(content: "<p>Smaller</p>", kind: .page), note: "Smaller", title: nil, summary: nil, by: maker)
        let elsewhere = await change("e1", plan.id, .rename("Mine"), in: RemoteWire.noProject), empty = await change("e2", plan.id, .rename(" \n"), in: space)
        let named = await change("e3", plan.id, .rename("Beds\nand paths"), in: space), older = await change("e4", plan.id, .makeLatest(version: 1), in: space)
        XCTAssertNotNil(elsewhere)
        XCTAssertNotNil(empty)
        XCTAssertNil(named)
        XCTAssertNil(older)
        XCTAssertEqual(AereArtifacts.artifact(plan.id)?.title, "Beds and paths")
        XCTAssertEqual(AereArtifacts.artifact(plan.id)?.latestVersion, 3)
        let new = UUID(), copied = await change("e5", plan.id, .duplicate(as: new), in: space), twice = await change("e5b", plan.id, .duplicate(as: new), in: space)
        XCTAssertNil(copied)
        XCTAssertNil(twice)
        XCTAssertEqual(AereArtifacts.artifact(new)?.projectID, space)
        _ = await waitUntil(timeout: 5) { list(space)?.count == 3 }
        XCTAssertEqual(list(space)?.first.map { [$0.title, $0.by] }, ["Beds and paths copy", "you"])
        let gone = await change("e6", plan.id, .delete, in: space), again = await change("e7", plan.id, .delete, in: space)
        XCTAssertNil(gone)
        XCTAssertNil(again)
        _ = await waitUntil(timeout: 5) { list(space)?.count == 2 }
        XCTAssertEqual(list(space)?.map(\.title), ["Beds and paths copy", "Seeds"])
    }

    /// (Update from the phone, 2026-12-26) Bug class: an agent's work ends that the person didn't know of, a press gets lost with the Aere
    /// that quits or is done twice, and a phone that can do more than say when.
    func testAPhoneSaysWhenThisAereIsUpdated() async throws {
        let (_, _, _, project, coordinator, _) = try await machinesRig()
        let center = AereUpdateCenter.shared, updates = RemoteHostUpdates.shared
        center.resetForTests()
        updates.speaksInTests = true
        updates.agents.newest = { _ in nil }
        addTeardownBlock { @MainActor in
            QuietUpdate.shared.wasRefused()
            center.resetForTests()
            [AereUpdateCenter.namesKey, QuietUpdate.lastKey].forEach { AereSettings.shared.defaults.removeObject(forKey: $0) }
        }
        let phone = try await allowedPhone()
        func said() -> RemoteUpdate? { phone.events.reversed().lazy.compactMap { if case .update(let update) = $0 { update } else { nil } }.first }
        func press(_ id: String, _ ask: RemoteUpdateAsk) async -> String?? {
            phone.ask(.update(id: id, ask))
            _ = await waitUntil(timeout: 10) { phone.answer(to: id) != nil }
            return phone.answer(to: id)
        }
        _ = await waitUntil(timeout: 5) { said() != nil }
        XCTAssertNotNil(said())
        XCTAssertNil(said()?.offer)

        var restarts = 0
        let offer = AereUpdateCenter.Offer.preview
        center.showReadyOnQuit(offer) { restarts += 1 }
        _ = await waitUntil(timeout: 5) { said()?.offer != nil }
        XCTAssertEqual(said()?.offer, .init(name: offer.name, build: offer.build))
        let key = coordinator.projectKey
        XCTAssertTrue(coordinator.send("[slow] keep at it", context: [], contextNames: nil))
        _ = await waitUntil(timeout: 5) { said()?.working?.first?.id == key }
        XCTAssertEqual(said()?.working?.map(\.id), [key])
        XCTAssertNotEqual(said()?.others?.contains("guest"), true, "its own chat isn't another app's agent")

        // Not that one, and not with an agent at work that the person wasn't told of.
        let other = await press("1", .now(build: "9", stopping: [], others: []))
        XCTAssertEqual(other, .some(RemoteHostUpdates.notThatOne))
        let unknown = await press("2", .now(build: offer.build, stopping: [], others: []))
        XCTAssertEqual(unknown, .some(RemoteHostUpdates.changedMeanwhile))
        XCTAssertEqual(restarts, 0)

        // Once it is done: it waits, and can be called off.
        let later = await press("3", .whenDone(build: offer.build))
        XCTAssertEqual(later, .some(nil))
        _ = await waitUntil(timeout: 5) { said()?.waits == true }
        XCTAssertEqual(said()?.waits, true)
        XCTAssertEqual(restarts, 0)
        _ = await press("4", .cancel)
        _ = await waitUntil(timeout: 5) { said()?.waits == nil }
        XCTAssertNil(said()?.waits)

        // Now, with what it ends: answered first, then it goes. What comes meanwhile waits.
        let now = await press("5", .now(build: offer.build, stopping: [key], others: said()?.others ?? []))
        XCTAssertEqual(now, .some(nil))
        XCTAssertEqual(restarts, 0, "the answer first")
        _ = await waitUntil(timeout: 5) { restarts == 1 }
        XCTAssertEqual(restarts, 1)
        XCTAssertNotNil(said()?.progress)
        phone.ask(.send(id: "6", project: project, chat: key, text: "And the ferns"))
        let again = await press("7", .now(build: offer.build, stopping: [], others: []))
        XCTAssertEqual(again, .some(nil), "it is under way")
        let isDone = await waitUntil(timeout: 0.3) { phone.answer(to: "6") != nil }
        XCTAssertFalse(isDone, "the next Aere gets it, or this one if it stays")

        // Something at the Mac kept it open: the phone hears why, and the message goes on, once.
        center.quitWasRefused()
        _ = await waitUntil(timeout: 5) { phone.answer(to: "6") != nil && said()?.progress == nil }
        XCTAssertEqual(phone.answer(to: "6"), .some(nil))
        XCTAssertEqual(said()?.problem, RemoteHostUpdates.didNotQuit)
        XCTAssertEqual(restarts, 1, "not tried again by itself")

        // A Mac, or an agent's tool, has no say in it.
        XCTAssertEqual(restarts, 1)
        let refused = await RemoteHostActions.perform(.update(id: "8", .now(build: offer.build, stopping: [key], others: [])), device: "mac", isPhone: false)
        XCTAssertEqual(refused, RemotePhoneLimits.onlyOnTheMac)
    }

    /// Removed, or none is let in any more: what a phone wanted goes with it.
    func testAnUpdateDoesntWaitForAPhoneThatIsGone() async throws {
        _ = try await machinesRig()
        let center = AereUpdateCenter.shared, updates = RemoteHostUpdates.shared, offer = AereUpdateCenter.Offer.preview
        center.resetForTests()
        updates.speaksInTests = true
        updates.agents.newest = { _ in nil }
        addTeardownBlock { @MainActor in
            center.resetForTests()
            [AereUpdateCenter.namesKey, QuietUpdate.lastKey].forEach { AereSettings.shared.defaults.removeObject(forKey: $0) }
        }
        center.showReadyOnQuit(offer) {}
        func waits(_ id: String) async throws {
            let phone = try await allowedPhone()
            phone.ask(.update(id: id, .whenDone(build: offer.build)))
            _ = await waitUntil(timeout: 10) { phone.answer(to: id) != nil }
            XCTAssertEqual(phone.answer(to: id), .some(nil))
            XCTAssertEqual(updates.now()?.waits, true)
        }
        try await waits("1")
        let device = try XCTUnwrap(RemoteHost.shared.devices.first { $0.isPhone }?.id)
        RemoteHost.shared.remove(device)
        XCTAssertNil(updates.now()?.waits)
        try await waits("2")
        RemoteHost.shared.setSharing(false)
        XCTAssertNil(updates.now()?.waits)
        XCTAssertEqual(center.newer, offer, "it is still offered here")
    }

    nonisolated private final class MediaAskLog: @unchecked Sendable {
        private let lock = NSLock()
        private var asked: [String] = []
        func add(_ address: String) { lock.withLock { asked.append(address) } }
        var all: [String] { lock.withLock { asked } }
    }

    /// (iPhone, 2026-12-25) The phone's Usage page: agents nobody used are asked out of sight, once, and what a chat's agent says later goes there
    /// by itself. Never the account.
    func testThePhoneHearsEachAgentsUsage() async throws {
        let (rig, controller, _, _, _, _) = try await machinesRig()
        let panes = controller.agentPaneController, chats = panes.chats.count
        rig.launcher.choiceList = [.claude, .codex, .opencode].map { AgentPaneAgentChoice(kind: $0, displayName: $0.rawValue, isAvailable: true, unavailableReason: nil, models: []) }
        func usage(_ percent: Double, account: String? = nil) -> AgentChatUsage {
            var usage = AgentChatUsage()
            usage.accountLabel = account
            usage.isSubscription = true
            usage.pools = [.init(id: "plan", label: "Plan usage", meters: [.init(id: "week", label: "Weekly limit", usedPercent: percent)]), .init(id: "extra", label: "Extra usage", description: "Not set up")]
            return usage
        }
        rig.launcher.usageOnStartByKind = [.claude: usage(31, account: "Claude Max")]
        rig.launcher.signedOut = [.codex]
        rig.launcher.claudeKeepsSessions()
        // OpenCode is asked through its own local service.
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("aere-opencode-\(UUID().uuidString)"), program = home.appendingPathComponent("opencode")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: home) }
        let script = try XCTUnwrap(Bundle(for: AgentPaneE2ETests.self).url(forResource: "AgentSignInFakeAgent", withExtension: "py"))
        try "#!/bin/sh\nexec /usr/bin/python3 '\(script.path)' --opencode \"$@\"\n".write(to: program, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: program.path)
        try #"{"opencode-go": [{"type": "credential", "id": "cred_1", "method": "key", "label": "Sam"}]}"#.write(to: home.appendingPathComponent("accounts.json"), atomically: true, encoding: .utf8)
        try #"{"workspace": {"id": "org_1", "name": "Sam"}, "go": {"rolling": {"percent": 12, "limited": false}, "weekly": {"percent": 85, "limited": false}, "monthly": {"percent": 100, "limited": true}}, "budgets": []}"#
            .write(to: home.appendingPathComponent("limits.json"), atomically: true, encoding: .utf8)
        let environment = ["PATH": "/usr/bin:/bin", "HOME": home.path, "OPENCODE_FAKE_OWN": "1"]
        rig.launcher.signInRoutes[.opencode] = .openCode(program: program, environment: environment, workingDirectory: home)
        RemoteHostUsage.asksInTests = true
        AgentPaneLastAgent.save(.codex)
        addTeardownBlock { @MainActor in AgentPaneSignInMemory.set(.codex, needsSignIn: false) }
        let phone = try await allowedPhone(), before = rig.launcher.clients.count
        func said(_ agent: String, in chat: UUID? = nil) -> RemoteUsage? {
            phone.events.reversed().lazy.compactMap { if case .usage(let said) = $0, said.agent == agent, said.chat == chat { said } else { nil } }.first
        }
        XCTAssertEqual(phone.projects.last?.capabilities.contains(.saysUsage), true)
        XCTAssertNil(said("claude"), "nobody looks at it, so nobody is asked")
        phone.ask(.usage)
        _ = await waitUntil(timeout: 5) { said("claude")?.isComing == true }
        _ = await waitUntil(timeout: 15) { ["claude", "codex", "opencode"].allSatisfy { said($0) != nil && said($0)?.isComing == nil } }
        XCTAssertEqual(said("claude"), RemoteUsage(agent: "claude", plan: "Claude Max", limits: [.init(id: "plan", name: "Plan usage", meters: [.init(id: "week", name: "Weekly limit", used: 0.31)])]))
        XCTAssertEqual(said("codex"), RemoteUsage(agent: "codex", needsSignIn: true))
        XCTAssertEqual(said("opencode"), RemoteUsage(agent: "opencode", needsSignIn: true), "of Go with a key alone it can't say them")
        XCTAssertEqual(rig.launcher.clients.dropFirst(before).map(\.kind.rawValue).sorted(), ["claude", "codex"], "OpenCode is asked without a chat: its saved keys would ask for Touch ID here")
        XCTAssertTrue(rig.launcher.clients.dropFirst(before).allSatisfy { $0.closed && $0.prompts.isEmpty })
        XCTAssertEqual(panes.chats.count, chats)
        XCTAssertEqual(AgentPaneLastAgent.load(), .codex, "nobody used Claude Code")
        XCTAssertEqual(rig.launcher.folders.suffix(2).map { $0?.path }, [AgentChatFolders.unseen.path, AgentChatFolders.unseen.path])
        XCTAssertTrue(FileManager.default.fileExists(atPath: AgentChatFolders.unseen.path), "both have closed, and it stays")
        // Its person signs in on this Mac: it is asked again by itself.
        let service = OpenCodeSignInServer(program: program, environment: environment, workingDirectory: home)
        try await service.start()
        let account = try await service.integrations().first { $0.id == OpenCodeIntegration.ownID }?.choices.first
        let attempt = try await service.begin(try XCTUnwrap(account))
        // (The stand-in's second answer says that it is done.)
        var asked = 0
        while asked < 20, try await service.status(attempt) == .pending { asked += 1 }
        await service.close()
        _ = await waitUntil(timeout: 15) { said("opencode")?.limits.isEmpty == false && said("opencode")?.isComing == nil }
        XCTAssertEqual(said("opencode"), RemoteUsage(agent: "opencode", limits: [.init(id: "opencode-go", name: "Go plan", meters: [
            .init(id: "rolling", name: "5-hour limit", used: 0.12), .init(id: "weekly", name: "Weekly limit", used: 0.85), .init(id: "monthly", name: "Monthly limit", used: 1, isReached: true)])]))
        // Looked at again at once: what is known is enough.
        phone.ask(.usage)
        phone.ask(.folders(id: "after", path: nil))
        _ = await waitUntil(timeout: 5) { phone.events.contains { if case .folders("after", _) = $0 { true } else { false } } }
        XCTAssertEqual(rig.launcher.clients.count, before + 2)

        // A chat goes on: how full it is, and the plan, by themselves. An address isn't a plan's name.
        let key = UUID()
        phone.ask(.newChat(id: "n1", chat: key, folder: nil, agent: "claude", text: "Water the ferns"))
        phone.ask(.watch(chat: key, have: nil, most: 40))
        _ = await waitUntil(timeout: 8) { panes.chats.first { $0.projectKey == key }?.phase == .ready }
        let client = try XCTUnwrap(rig.launcher.clients.last)
        XCTAssertEqual(rig.launcher.folders.last??.path.hasPrefix(AgentChatFolders.root.path), true)
        XCTAssertNotEqual(rig.launcher.folders.last??.path, AgentChatFolders.unseen.path, "a chat somebody talks in has a folder of its own")
        var now = usage(82, account: "sam@example.com")
        (now.contextUsed, now.contextSize) = (84_200, 200_000)
        (now.cost, now.costCurrency) = (4.82, "USD")
        now.lastTurn = .init(total: 90_000, input: 2_000, output: 6_000, thought: 1_500, cacheRead: 80_000, cacheWrite: 2_000)
        client.emitForTests(.usage(now))
        _ = await waitUntil(timeout: 5) { said("claude", in: key)?.full != nil && said("claude")?.limits.first?.meters.first?.used == 0.82 }
        XCTAssertEqual(said("claude", in: key)?.full, 0.42)
        XCTAssertEqual(said("claude")?.limits.first?.meters.first?.used, 0.82)
        XCTAssertNil(said("claude")?.plan)
        XCTAssertEqual(said("claude", in: key)?.reply, .init(total: 90_000, cacheRead: 80_000, cacheWrite: 2_000, newInput: 2_000, answer: 4_500, thinking: 1_500))
        XCTAssertNil(said("claude", in: key)?.whole)
        XCTAssertEqual(said("claude", in: key)?.atRates, "$4.82")
        XCTAssertNil(said("claude")?.reply, "what a chat used isn't the plan's")
        // The same limits again with a fuller chat: what another chat heard meanwhile isn't undone.
        RemoteHostUsage.heard(usage(90), before: AgentChatUsage(), from: .claude)
        now.contextUsed = 100_000
        client.emitForTests(.usage(now))
        _ = await waitUntil(timeout: 5) { said("claude", in: key)?.full == 0.5 }
        XCTAssertEqual(said("claude", in: key)?.full, 0.5)
        XCTAssertEqual(said("claude")?.limits.first?.meters.first?.used, 0.9)
        // An agent may list the chats it was only asked in: nobody can go on in one, for they share a folder.
        client.history = [.init(id: "asked", title: "", cwd: AgentChatFolders.unseen.path, updatedAt: nil), .init(id: "ferns", title: "Ferns", cwd: "/tmp", updatedAt: nil)]
        let listed = try await panes.chats.first { $0.projectKey == key }?.listSessions(cursor: nil).sessions.map(\.id)
        XCTAssertEqual(listed, ["ferns"])
        // Signed out during the chat: the phone's numbers go too, though it isn't one of the ready agents now.
        AgentPaneSignInMemory.messageNeedsSignIn(.claude)
        addTeardownBlock { @MainActor in AgentPaneSignInMemory.set(.claude, needsSignIn: false) }
        _ = await waitUntil(timeout: 5) { said("claude")?.needsSignIn == true }
        XCTAssertEqual(said("claude"), RemoteUsage(agent: "claude", needsSignIn: true))
    }

    /// (iPhone, 2026-12-25) Its agent failed before the first message went: the chat was gone for the phone, with that message, and the next one
    /// got "gone". Now it is listed with why, and both go, in the mode and on the model picked for it.
    func testWhatThePhonePickedOutlivesAnAgentThatFailsAtOnce() async throws {
        let (rig, controller, _, _, _, _) = try await machinesRig()
        let panes = controller.agentPaneController
        let options = FakePaneChatClient.sampleOptions
        rig.launcher.optionsByKind[.claude] = options
        AgentPaneOptionsMemory.remember(options, for: .claude)
        addTeardownBlock { @MainActor in AgentPaneOptionsMemory.clear() }
        let phone = try await allowedPhone()
        /// A chat in Plan on Opus whose agent failed; it starts again with `second`.
        func start(again second: [AgentChatConfigOption]) async throws -> AgentPaneChat {
            let key = UUID()
            rig.launcher.startErrorsByKind[.claude] = .timedOut("session/new")
            phone.ask(.newChat(id: "new-\(key)", chat: key, folder: nil, agent: "claude", text: "Plan the garden", setup: RemoteChatSetup(picks: ["mode": "plan", "model": "opus"])))
            _ = await waitUntil(timeout: 8) { panes.chats.contains { $0.projectKey == key && $0.hasFailed } }
            let failed = try XCTUnwrap(panes.chats.first { $0.projectKey == key })
            XCTAssertTrue(failed.hasFailed && failed.configOptions.isEmpty)
            phone.ask(.watch(chat: key, have: nil, most: nil))
            _ = await waitUntil(timeout: 5) { phone.chatNow?.id == key && phone.projects.last?.chats?.contains { $0.id == key } == true }
            XCTAssertEqual(phone.projects.last?.chats?.first { $0.id == key }?.group, "needsYou")
            XCTAssertEqual(phone.chatNow?.state.waiting, ["Plan the garden"], "what was written isn't lost")
            XCTAssertFalse(String(describing: phone.chatNow?.entries).contains("in the box"), "there is no box of this Mac's on the phone")
            rig.launcher.startErrorsByKind = [:]
            rig.launcher.optionsByKind[.claude] = second
            phone.ask(.send(id: "again-\(key)", project: RemoteWire.noProject, chat: key, text: "Plan it now"))
            _ = await waitUntil(timeout: 8) { panes.chats.contains { $0.projectKey == key && $0 !== failed && $0.phase == .ready && $0.entries.count >= 2 } }
            let next = try XCTUnwrap(panes.chats.first { $0.projectKey == key })
            XCTAssertFalse(next === failed)
            XCTAssertEqual(phone.answer(to: "again-\(key)"), .some(nil))
            XCTAssertEqual(next.entries.compactMap { if case .user(let text, _) = $0.kind { text } else { nil } }, ["Plan the garden\n\nPlan it now"], "once, both")
            return next
        }

        let next = try await start(again: options)
        XCTAssertEqual(next.configOptions.first { $0.id == "mode" }?.currentValue, "plan", "the agent has it, not only the chip")
        XCTAssertEqual(next.configOptions.first { $0.id == "model" }?.currentValue, "opus")
        XCTAssertNotNil(next.writtenSessionID, "the message went")

        // The agent has dropped the mode since: the message doesn't go in another one.
        var without = options
        let mode = try XCTUnwrap(without.firstIndex { $0.id == "mode" })
        without[mode].choices.removeAll { $0.value == "plan" }
        let refused = try await start(again: without)
        XCTAssertNil(refused.writtenSessionID, "nothing went")
        XCTAssertTrue(refused.entries.contains { if case .notice(let text, _) = $0.kind { text.contains("didn't switch to this chat's mode") } else { false } }, "\(refused.entries.map(\.kind))")
    }

    /// (iPhone, 2026-12-26) What was written on the phone for an agent that turned out to be signed out goes once it is signed in, and before
    /// what was written after it.
    func testWhatThePhoneWroteGoesOnceItsAgentIsSignedIn() async throws {
        let (rig, controller, _, _, _, _) = try await machinesRig(hasCodex: true)
        let panes = controller.agentPaneController
        let phone = try await allowedPhone()
        addTeardownBlock { @MainActor in for kind in [AgentPaneAgentKind.claude, .codex] { AgentPaneSignInMemory.set(kind, needsSignIn: false) } }
        func live(_ key: UUID) -> AgentPaneChat? { panes.chats.first { $0.projectKey == key } }
        func said(_ key: UUID) -> [String] { live(key)?.entries.compactMap { if case .user(let text, _) = $0.kind { text } else { nil } } ?? [] }

        // Codex says so before the chat starts.
        let key = UUID()
        rig.launcher.startErrorsByKind[.codex] = .notSignedIn("")
        phone.ask(.newChat(id: "n1", chat: key, folder: nil, agent: "codex", text: "Water the ferns", setup: nil))
        _ = await waitUntil(timeout: 8) { live(key)?.waitsForSignIn == true }
        XCTAssertEqual(live(key)?.waitsForSignIn, true, "\(String(describing: live(key)?.entries.map(\.kind)))")
        XCTAssertTrue(AgentPaneSignInMemory.signedOutInSettings.contains(.codex))
        rig.launcher.startErrorsByKind = [:]
        AgentPaneSignInMemory.set(.codex, needsSignIn: false)
        _ = await waitUntil(timeout: 8) { live(key)?.phase == .ready && !said(key).isEmpty }
        XCTAssertEqual(said(key), ["Water the ferns"])

        // Claude Code at the message, and another one waits behind it. The phone sends the first one again.
        let two = UUID(), first = "[signed-out] Feed the cat"
        phone.ask(.newChat(id: "n2", chat: two, folder: nil, agent: "claude", text: "Hello", setup: nil))
        _ = await waitUntil(timeout: 8) { live(two)?.phase == .ready && said(two) == ["Hello"] }
        phone.ask(.send(id: "s1", project: RemoteWire.noProject, chat: two, text: first))
        phone.ask(.send(id: "s2", project: RemoteWire.noProject, chat: two, text: "And the dog"))
        _ = await waitUntil(timeout: 8) { live(two)?.phase == .ready && live(two)?.personQueue.items.map(\.text) == ["And the dog"] }
        XCTAssertEqual(said(two), ["Hello", first])
        phone.ask(.send(id: "s3", project: RemoteWire.noProject, chat: two, text: first))
        _ = await waitUntil(timeout: 8) { said(two).count == 3 }
        XCTAssertEqual(said(two).last, first + "\n\nAnd the dog")
    }

    /// (iPhone, 2026-12-25) What was written on the phone and didn't go is never in this Mac's box, and nothing done at this Mac loses it.
    func testWhatThePhoneWroteWaitsForItsAgent() async throws {
        let (rig, controller, window, _, coordinator, _) = try await machinesRig()
        let panes = controller.agentPaneController
        let phone = try await allowedPhone()
        func live(_ key: UUID) -> AgentPaneChat? { panes.chats.first { $0.projectKey == key } }
        func waiting(_ key: UUID) -> String? { live(key).flatMap { $0.hasFailed ? $0.unsentFromAfar.map(\.text).joined(separator: "\n\n") : nil } }
        func said(_ key: UUID) -> [String] { live(key)?.entries.compactMap { if case .user(let text, _) = $0.kind { text } else { nil } } ?? [] }

        // Two messages before the agent fails: the second one waits in the chat's own queue.
        let key = UUID()
        rig.launcher.holdsStart = true
        rig.launcher.startErrorsByKind[.claude] = .timedOut("session/new")
        phone.ask(.newChat(id: "n1", chat: key, folder: nil, agent: "claude", text: "Water the ferns", setup: nil))
        phone.ask(.send(id: "s1", project: RemoteWire.noProject, chat: key, text: "And the moss"))
        _ = await waitUntil(timeout: 8) { phone.answer(to: "s1") != nil }
        XCTAssertEqual(phone.answer(to: "s1"), .some(nil))
        rig.launcher.holdsStart = false
        rig.launcher.clients.last?.releaseStart()
        _ = await waitUntil(timeout: 8) { waiting(key) == "Water the ferns\n\nAnd the moss" }
        XCTAssertEqual(waiting(key), "Water the ferns\n\nAnd the moss")

        // Looked at here, and the pane put away: it is still there, and the box is empty.
        let failed = try XCTUnwrap(live(key))
        panes.select(failed)
        window.layoutIfNeeded()
        XCTAssertEqual(panes.view?.composer.string, "")
        XCTAssertNotNil(failed.retryNoticeID)
        panes.select(coordinator)
        panes.select(failed)
        XCTAssertTrue(live(key) === failed, "it doesn't give way like an empty new chat")
        panes.putAway(animated: false)
        XCTAssertTrue(live(key) === failed, "nor when the pane is closed")
        panes.open(animated: false)
        panes.select(failed)
        window.layoutIfNeeded()
        XCTAssertEqual(waiting(key), "Water the ferns\n\nAnd the moss")

        // Try again here: the same chat for the phone.
        rig.launcher.startErrorsByKind = [:]
        panes.retryFailedChat()
        _ = await waitUntil(timeout: 8) { live(key)?.phase == .ready && said(key).count == 1 }
        XCTAssertEqual(said(key), ["Water the ferns\n\nAnd the moss"])
        XCTAssertFalse(live(key) === failed)

        // The same request once more, while its chat waits: it goes once.
        let again = UUID()
        rig.launcher.startErrorsByKind[.claude] = .timedOut("session/new")
        phone.ask(.newChat(id: "n2", chat: again, folder: nil, agent: "claude", text: "Feed the cat", setup: nil))
        _ = await waitUntil(timeout: 8) { waiting(again) == "Feed the cat" }
        rig.launcher.startErrorsByKind = [:]
        phone.ask(.newChat(id: "n3", chat: again, folder: nil, agent: "claude", text: "Feed the cat", setup: nil))
        _ = await waitUntil(timeout: 8) { live(again)?.phase == .ready && !said(again).isEmpty }
        XCTAssertEqual(said(again), ["Feed the cat"])

        // A chat that slept, woken by the phone.
        rig.launcher.historyByKind[.claude] = [AgentChatSessionSummary(id: "old-trip", title: "", cwd: nil, updatedAt: nil)]
        var trip = AgentPaneLastChat(kind: .claude, sessionID: "old-trip", cwd: nil, title: "A weekend in Porto")
        trip.profileID = controller.currentSpace.profileID
        trip.savedAt = Date(timeIntervalSinceNow: -86_400)
        AgentPaneRecentChats.record(trip)
        rig.launcher.startErrorsByKind[.claude] = .timedOut("session/load")
        phone.ask(.send(id: "s2", project: RemoteWire.noProject, chat: trip.wireKey, text: "Which train?"))
        _ = await waitUntil(timeout: 8) { waiting(trip.wireKey) == "Which train?" }
        XCTAssertEqual(waiting(trip.wireKey), "Which train?")
        XCTAssertNil(live(trip.wireKey)?.unsentText, "not for this Mac's box")

        // What is typed here stays here.
        let asleep = try XCTUnwrap(live(trip.wireKey))
        panes.select(asleep)
        panes.view?.composer.string = "typed at the Mac"
        _ = try asleep.attachments.add(data: Data("notes".utf8), name: "notes.txt", mimeType: "text/plain")
        rig.launcher.startErrorsByKind = [:]
        phone.ask(.send(id: "s3", project: RemoteWire.noProject, chat: trip.wireKey, text: "The early one"))
        _ = await waitUntil(timeout: 8) { live(trip.wireKey)?.phase == .ready && !said(trip.wireKey).isEmpty }
        XCTAssertEqual(said(trip.wireKey).last, "Which train?\n\nThe early one")
        XCTAssertEqual(panes.view?.composer.string, "typed at the Mac")
        XCTAssertEqual(live(trip.wireKey)?.attachments.pending.count, 1, "nor does a file in this Mac's box go with it")
        XCTAssertEqual(live(trip.wireKey)?.entries.flatMap(\.attachments).count, 0)

        // Opened on the phone to be read, and written in while its agent starts.
        rig.launcher.historyByKind[.claude]?.append(AgentChatSessionSummary(id: "old-map", title: "", cwd: nil, updatedAt: nil))
        var map = trip
        map.sessionID = "old-map"
        map.title = "A map of the garden"
        AgentPaneRecentChats.record(map)
        rig.launcher.holdsStart = true
        rig.launcher.startErrorsByKind[.claude] = .timedOut("session/load")
        phone.ask(.watch(chat: map.wireKey, have: nil, most: 10))
        _ = await waitUntil(timeout: 8) { live(map.wireKey)?.phase == .starting }
        phone.ask(.send(id: "s4", project: RemoteWire.noProject, chat: map.wireKey, text: "Where is the pond?"))
        _ = await waitUntil(timeout: 8) { phone.answer(to: "s4") != nil }
        XCTAssertEqual(phone.answer(to: "s4"), .some(nil))
        rig.launcher.holdsStart = false
        rig.launcher.clients.last?.releaseStart()
        _ = await waitUntil(timeout: 8) { waiting(map.wireKey) == "Where is the pond?" }
        _ = await waitUntil(timeout: 5) { !RemoteHostProjects.isOpening(map.wireKey) }
        XCTAssertEqual(waiting(map.wireKey), "Where is the pond?", "it isn't closed as one that was only read")

        // Its earlier session can't be loaded: the message goes in a new one, and no two chats have the same key.
        rig.launcher.startErrorsByKind = [:]
        rig.launcher.loadsFailAfterReplay = true
        phone.ask(.send(id: "s5", project: RemoteWire.noProject, chat: map.wireKey, text: "Where is the pond?"))
        func holdsIt(_ chat: AgentPaneChat) -> Bool { chat.phase == .ready && chat.entries.contains { if case .user("Where is the pond?", _) = $0.kind { true } else { false } } }
        _ = await waitUntil(timeout: 8) { panes.chats.contains(where: holdsIt) }
        XCTAssertEqual(panes.chats.filter(holdsIt).count, 1)
        _ = await waitUntil(timeout: 5) { phone.projects.last?.chats?.contains { chat in panes.chats.contains { $0.projectKey == chat.id && holdsIt($0) } } == true }
        let shown = phone.projects.last?.chats?.map(\.id) ?? []
        XCTAssertFalse(shown.isEmpty)
        XCTAssertEqual(Set(shown).count, shown.count)
    }

    /// The person here picks another agent for a project, or deletes a chat and brings it back, while a message from the phone waits in it.
    func testWhatThePhoneWroteGoesOnWithAnotherAgentAndAfterUndo() async throws {
        let (rig, controller, _, space, coordinator, _) = try await machinesRig()
        let panes = controller.agentPaneController
        let phone = try await allowedPhone()
        func said(_ chat: AgentPaneChat?) -> [String] { chat?.entries.compactMap { if case .user(let text, _) = $0.kind { text } else { nil } } ?? [] }

        XCTAssertTrue(coordinator.send("[exit]", context: [], contextNames: nil))
        _ = await waitUntil(timeout: 5) { coordinator.hasFailed }
        rig.launcher.startErrorsByKind[.claude] = .timedOut("session/load")
        phone.ask(.send(id: "p1", project: space, chat: coordinator.projectKey, text: "Add a map"))
        _ = await waitUntil(timeout: 8) { ProjectSpaces.coordinator(in: space)?.unsentFromAfar.map(\.text) == ["Add a map"] }
        let failed = try XCTUnwrap(ProjectSpaces.coordinator(in: space))
        XCTAssertEqual(failed.unsentFromAfar.map(\.text), ["Add a map"])
        rig.launcher.startErrorsByKind = [:]
        let again = try XCTUnwrap(rig.launcher.choiceList.first { $0.kind == .claude })
        panes.switchAgent(of: failed, to: again)
        func next() -> AgentPaneChat? { ProjectSpaces.coordinator(in: space).flatMap { $0 === failed ? nil : $0 } }
        _ = await waitUntil(timeout: 10) { said(next()).last == "Add a map" }
        XCTAssertEqual(said(next()).last, "Add a map")
        XCTAssertEqual(said(next()).suffix(2).first?.contains("Add a map"), false, "the note about the earlier chat goes first")
        XCTAssertEqual(said(next()).filter { $0 == "Add a map" }.count, 1)

        let key = UUID()
        rig.launcher.holdsStart = true
        phone.ask(.newChat(id: "n1", chat: key, folder: nil, agent: "claude", text: "Water the ferns", setup: nil))
        _ = await waitUntil(timeout: 8) { panes.chats.contains { $0.projectKey == key && $0.phase == .starting } }
        let chat = try XCTUnwrap(panes.chats.first { $0.projectKey == key })
        chat.setAside()
        rig.launcher.holdsStart = false
        rig.launcher.clients.last?.releaseStart()
        _ = await waitUntil(timeout: 8) { chat.phase == .ready }
        chat.takeBack()
        XCTAssertNil(chat.takeDraftToRestore(), "not for this Mac's box")
        XCTAssertEqual(chat.personQueue.items.map(\.text), ["Water the ferns"])
        XCTAssertEqual(said(chat), [], "nor sent by itself")
        phone.ask(.send(id: "s1", project: RemoteWire.noProject, chat: key, text: "And the moss"))
        _ = await waitUntil(timeout: 8) { !said(chat).isEmpty && chat.phase == .ready }
        XCTAssertEqual(said(chat), ["Water the ferns\n\nAnd the moss"])
    }

    /// (iPhone, 2026-12-24) A turn that went wrong left its project "idle" on the phone, as if the work were done.
    func testATurnThatWentWrongWaitsForThePersonOnThePhone() async throws {
        let (_, controller, _, space, coordinator, _) = try await machinesRig()
        let phone = try await allowedPhone()
        let result = await ProjectMCPTools.startThread(.claude, task: "Write the docs", in: space, byCoordinator: nil, owner: controller.agentPaneController)
        guard case .success(let started) = result else { return XCTFail("the thread didn't start: \(result)") }
        let thread = started.chat
        _ = await waitUntil(timeout: 8) { thread.phase == .ready && !thread.isBusy }
        // It is in the panel, on a screen nobody may look at.
        controller.agentPaneController.showInPanel(thread)

        for chat in [coordinator, thread] {
            let key = chat.projectKey
            var row: RemoteThread? {
                guard let project = phone.projects.last?.projects.first(where: { $0.id == space }) else { return nil }
                return project.coordinator?.id == key ? project.coordinator : project.threads.first { $0.id == key }
            }
            _ = await waitUntil(timeout: 5) { row?.group == "idle" }
            XCTAssertEqual(row?.group, "idle")

            XCTAssertTrue(chat.send("[agent-error]", context: [], contextNames: nil))
            _ = await waitUntil(timeout: 5) { row?.group == "needsYou" }
            XCTAssertEqual(row?.group, "needsYou")
            XCTAssertTrue(row?.line.contains("The 'gpt-x' model is not supported") == true, row?.line ?? "no line")

            // Looked at there: it is over.
            phone.ask(.watch(chat: key, have: nil, most: nil))
            _ = await waitUntil(timeout: 5) { phone.chatNow?.id == key && phone.chatNow?.state.isUnseen == true }
            XCTAssertEqual(phone.chatNow?.state.isUnseen, true)
            phone.ask(.seen(chat: key))
            _ = await waitUntil(timeout: 5) { row?.group == "idle" }
            XCTAssertEqual(row?.group, "idle")

            // So does the next message, wherever it comes from.
            XCTAssertTrue(chat.send("[agent-error]", context: [], contextNames: nil))
            _ = await waitUntil(timeout: 5) { row?.group == "needsYou" }
            XCTAssertEqual(row?.group, "needsYou")
            XCTAssertTrue(chat.send("Hello", context: [], contextNames: nil))
            _ = await waitUntil(timeout: 5) { chat.phase == .ready && row?.group != "needsYou" }
            XCTAssertNotEqual(row?.group, "needsYou")
        }
    }

    /// Instead of iCloud.
    final class AlertCarrier: RemoteAlertCarrier {
        var sent: [String: RemoteAlertPost] = [:]
        var fails = false
        var taken: [String] = []
        var cleaned: [String] = []
        func account() async -> Result<String, RemoteAlertProblem> { .success("me") }
        func send(_ post: RemoteAlertPost, id: String) async -> Bool {
            if !fails { sent[id] = post }
            return !fails
        }
        func withdraw(_ ids: [String]) async -> Bool {
            taken += ids
            return true
        }
        func withdrawAll(startingWith prefix: String) async { cleaned.append(prefix) }
    }

    /// (iPhone) An agent waits and nobody is at the Mac: the phone that asked for it is told, once, in words only it can read, and
    /// the alert goes with the question.
    func testAPhoneIsToldThatAnAgentWaits() async throws {
        let (_, _, _, space, coordinator, _) = try await machinesRig()
        let carrier = AlertCarrier(), alerts = RemoteHostAlerts.shared
        alerts.carrier = carrier
        var isHere = false
        alerts.isPersonHere = { isHere }
        let phone = Phone()
        phone.connect()
        _ = await waitUntil(timeout: 5) { RemoteHost.shared.asking != nil }
        RemoteHost.shared.answer(allow: true, code: try XCTUnwrap(RemoteHost.shared.asking).code)
        var offers: [RemoteAlertOffer] { phone.events.compactMap { if case .alerts(let offer) = $0 { offer } else { nil } } }
        _ = await waitUntil(timeout: 5) { !offers.isEmpty }
        XCTAssertEqual(offers, [RemoteAlertOffer(isPossible: true)], "off until the person wants them")

        phone.ask(.alerts(id: "other", on: true, account: "someone else"))
        _ = await waitUntil(timeout: 5) { phone.answer(to: "other") != nil }
        XCTAssertNotNil(phone.answer(to: "other") ?? nil, "they would never arrive")
        phone.ask(.alerts(id: "on", on: true, account: "me"))
        _ = await waitUntil(timeout: 5) { phone.answer(to: "on") != nil && carrier.cleaned.count == 1 }
        XCTAssertEqual(phone.answer(to: "on"), .some(nil))
        let key = try XCTUnwrap(offers.last?.key)

        isHere = true
        XCTAssertTrue(coordinator.send("[ask]", context: [], contextNames: nil))
        _ = await waitUntil(timeout: 5) { coordinator.pendingPermission != nil }
        let start = Date()
        alerts.look(now: start)
        alerts.look(now: start.addingTimeInterval(30))
        await alerts.settled()
        XCTAssertEqual(carrier.sent.count, 0, "the person is at this Mac and sees it")
        isHere = false
        carrier.fails = true
        alerts.look(now: start.addingTimeInterval(31))
        await alerts.settled()
        carrier.fails = false
        XCTAssertEqual(carrier.sent.count, 0)
        for seconds in [100.0, 110] {
            alerts.look(now: start.addingTimeInterval(seconds))
            await alerts.settled()
        }
        XCTAssertEqual(carrier.sent.count, 1)
        let (id, sent) = try XCTUnwrap(carrier.sent.first)
        XCTAssertTrue(id.hasPrefix(try XCTUnwrap(carrier.cleaned.first)))
        XCTAssertEqual(Array(sent.sealed.keys), [key.name])
        let alert = try XCTUnwrap(key.open(XCTUnwrap(sent.sealed[key.name]), id: id))
        XCTAssertEqual(alert.project, space)
        XCTAssertEqual(alert.chat, coordinator.projectKey)
        XCTAssertEqual(alert.ask, coordinator.pendingPermission?.id)
        XCTAssertEqual(alert.title, "Claude Code needs your approval")
        XCTAssertTrue(alert.line.hasPrefix("It wants to "), alert.line)

        phone.ask(.answer(id: "no", chat: coordinator.projectKey, request: try XCTUnwrap(alert.ask), option: try XCTUnwrap(alert.deny), words: nil))
        _ = await waitUntil(timeout: 5) { coordinator.pendingPermission == nil && !carrier.taken.isEmpty }
        XCTAssertEqual(carrier.taken, [id])

        // A second iPhone: the next question is one alert for both.
        let another = Phone()
        another.connect()
        _ = await waitUntil(timeout: 5) { RemoteHost.shared.asking != nil }
        RemoteHost.shared.answer(allow: true, code: try XCTUnwrap(RemoteHost.shared.asking).code)
        var anotherKey: RemoteAlertKey? { another.events.compactMap { if case .alerts(let offer) = $0 { offer.key } else { nil } }.last }
        _ = await waitUntil(timeout: 5) { another.isIn }
        another.ask(.alerts(id: "on", on: true, account: "me"))
        _ = await waitUntil(timeout: 5) { anotherKey != nil }
        let secondKey = try XCTUnwrap(anotherKey)

        // From a chat outside projects too.
        let plain = UUID()
        phone.ask(.newChat(id: "plain", chat: plain, folder: nil, agent: "claude", text: "[ask]"))
        func chat() -> AgentPaneChat? { ProjectSpaces.allChats.first { $0.projectKey == plain } }
        _ = await waitUntil(timeout: 8) { chat()?.pendingPermission != nil }
        for seconds in [0.0, 200] {
            alerts.look(now: Date().addingTimeInterval(seconds))
            await alerts.settled()
        }
        XCTAssertEqual(carrier.sent.count, 2)
        let second = try XCTUnwrap(carrier.sent.first { $0.key != id }), other = try XCTUnwrap(key.open(XCTUnwrap(second.value.sealed[key.name]), id: second.key))
        XCTAssertEqual(try secondKey.open(XCTUnwrap(second.value.sealed[secondKey.name]), id: second.key), other)
        XCTAssertEqual(other.project, RemoteWire.noProject)
        XCTAssertEqual(other.chat, plain)
        phone.ask(.answer(id: "no2", chat: plain, request: try XCTUnwrap(other.ask), option: try XCTUnwrap(other.deny), words: nil))
        _ = await waitUntil(timeout: 5) { chat()?.pendingPermission == nil && carrier.taken.count == 2 }
        XCTAssertEqual(carrier.taken.count, 2)

        // Removed here: nothing more goes to it, only to the other one.
        RemoteHost.shared.remove(phone.identity.id)
        XCTAssertTrue(coordinator.send("[ask]", context: [], contextNames: nil))
        _ = await waitUntil(timeout: 5) { coordinator.pendingPermission != nil }
        for seconds in [1000.0, 1200] {
            alerts.look(now: Date().addingTimeInterval(seconds))
            await alerts.settled()
        }
        XCTAssertEqual(carrier.sent.count, 3)
        XCTAssertEqual(carrier.sent.first { $0.key != id && $0.key != second.key }.map { Array($0.value.sealed.keys) }, [secondKey.name])

        // The last one goes: so does what was still out.
        RemoteHost.shared.remove(another.identity.id)
        _ = await waitUntil(timeout: 5) { carrier.taken.count == 3 }
        XCTAssertEqual(carrier.taken.count, 3)
    }

    /// iCloud doesn't reach a phone that has only just turned them on: the first try waits, also when they went off and on meanwhile.
    func testTheFirstTryWaitsUntilThePhoneCanBeReached() async throws {
        _ = try await machinesRig()
        let carrier = AlertCarrier(), alerts = RemoteHostAlerts.shared
        alerts.carrier = carrier
        alerts.tryDelay = .milliseconds(100)
        alerts.firstTryDelay = .seconds(2)
        let phone = Phone()
        phone.connect()
        _ = await waitUntil(timeout: 5) { RemoteHost.shared.asking != nil }
        RemoteHost.shared.answer(allow: true, code: try XCTUnwrap(RemoteHost.shared.asking).code)
        _ = await waitUntil(timeout: 5) { phone.isIn }
        func ask(_ id: String, _ request: RemoteRequest) async -> String? {
            phone.ask(request)
            _ = await waitUntil(timeout: 5) { phone.answer(to: id) != nil }
            return phone.answer(to: id) ?? nil
        }
        let first = await ask("on", .alerts(id: "on", on: true, account: "me")), tried = await ask("try", .tryAlert(id: "try"))
        XCTAssertNil(first)
        XCTAssertNil(tried)
        let early = await waitUntil(timeout: 0.5) { !carrier.sent.isEmpty }
        XCTAssertFalse(early)
        _ = await ask("off", .alerts(id: "off", on: false, account: nil))
        let on = ContinuousClock.now, again = await ask("again", .alerts(id: "again", on: true, account: "me"))
        XCTAssertNil(again)
        _ = await waitUntil(timeout: 8) { !carrier.sent.isEmpty }
        XCTAssertEqual(carrier.sent.count, 1)
        XCTAssertGreaterThanOrEqual(ContinuousClock.now - on, .seconds(2))

        // Turned off while it waits: none goes out.
        alerts.tryDelay = .milliseconds(500)
        _ = await ask("last", .tryAlert(id: "last"))
        _ = await ask("out", .alerts(id: "out", on: false, account: nil))
        let more = await waitUntil(timeout: 0.9) { carrier.sent.count > 1 }
        XCTAssertFalse(more)
    }

    /// Projects and chats stand under the machine they are on, this Mac's too: the four chats used last, the others behind
    /// "Show more", and all of it folds under the name.
    func testWhatIsOnAMachineStandsUnderItAndFolds() async throws {
        let (_, controller, window, space, _, _) = try await machinesRig()
        let (machine, link) = try await addMachine()
        for index in 0..<7 {
            var chat = AgentPaneLastChat(kind: .claude, sessionID: "machine-\(index)", cwd: nil, title: "Chat \(index)")
            chat.profileID = controller.currentSpace.profileID
            chat.savedAt = Date(timeIntervalSinceNow: -Double(index + 1) * 3_600)
            AgentPaneRecentChats.record(chat)
        }
        ProjectSpaces.changed()
        let section = controller.rootView.sidebar.projectSection, own = MachineFolds.thisMac
        _ = await waitUntil(timeout: 5) { link.chatList?.count == 7 && section.machineViews.first?.rows.count == 5 }
        window.layoutIfNeeded()
        func there() throws -> [String] { try XCTUnwrap(section.machineViews.first).rows.map(\.title) }
        let few = (0..<4).map { "Chat \($0)" }, all = (0..<7).map { "Chat \($0)" }
        XCTAssertEqual(section.chatRows.map(\.title), few)
        XCTAssertEqual(try there(), ["Field Notes"] + few)
        XCTAssertNotNil(driver.findView(identifier: "aere.agents.thisMac.more", in: window))
        XCTAssertNotNil(driver.findView(identifier: "aere.agents.machine.0.more", in: window))
        XCTAssertEqual(section.moreRows[own]?.title, "Show 3 more")
        XCTAssertEqual(section.lines.count, 2 * 6, "a piece of the line beside every row")
        XCTAssertGreaterThan(section.projectRows[0].frame.minX, try XCTUnwrap(section.thisMacHeading).frame.minX)
        await paneSnapshot(window, "machines-line-light")
        func press(_ view: NSView?) throws {
            let view = try XCTUnwrap(view)
            view.scrollToVisible(view.bounds)
            paneClick(view, in: window)
            window.layoutIfNeeded()
        }

        // Each machine has its own "Show more".
        try press(section.moreRows[own])
        XCTAssertEqual(section.chatRows.map(\.title), all)
        XCTAssertEqual(section.moreRows[own]?.title, "Show less")
        XCTAssertEqual(try there().count, 5)
        try press(section.moreRows[machine.id])
        XCTAssertEqual(try there(), ["Field Notes"] + all)
        try press(section.moreRows[own])
        XCTAssertEqual(section.chatRows.map(\.title), few)

        // The arrow keys get to the others, too.
        XCTAssertEqual(section.targets.last, .moreChats)
        controller.rowKeys(for: .moreChats).open?()
        XCTAssertEqual(section.chatRows.map(\.title), all)
        XCTAssertEqual(controller.rootView.sidebar.keyboard.target, section.targets.dropLast(3).last)
        controller.rowKeys(for: .moreChats).open?()
        XCTAssertEqual(section.chatRows.map(\.title), few)

        // The names fold them.
        try press(section.machineViews.first?.heading)
        XCTAssertTrue(MachineFolds.contains(machine.id))
        XCTAssertEqual(try there(), [])
        XCTAssertEqual(section.machineViews.first?.heading.accessibilityValue() as? String, "connected, collapsed")
        try press(section.thisMacHeading)
        XCTAssertTrue(section.projectRows.isEmpty && section.chatRows.isEmpty && section.lines.isEmpty)
        XCTAssertEqual(section.targets, [], "the arrow keys don't go to what doesn't show")
        XCTAssertNil(section.row(for: .project(space)))
        await paneSnapshot(window, "machines-folded-light")

        // What is opened there is to be seen.
        controller.openProjectPage(space)
        XCTAssertEqual(section.projectRows.count, 1)
        XCTAssertEqual(try there(), [])
    }

    /// (iPhone) The code for the phone's camera is the link itself.
    func testTheSetupCodeReadsAsTheLink() throws {
        let text = "aere-setup:" + String(repeating: "aB3-_", count: 130)
        let image = try XCTUnwrap(RemoteGuideQR.modules(of: text))
        let big = try XCTUnwrap(CGContext(data: nil, width: image.width * 6, height: image.height * 6, bitsPerComponent: 8, bytesPerRow: 0,
                                          space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0))
        big.interpolationQuality = .none
        big.draw(image, in: CGRect(x: 0, y: 0, width: big.width, height: big.height))
        let detector = try XCTUnwrap(CIDetector(ofType: CIDetectorTypeQRCode, context: nil, options: [CIDetectorAccuracy: CIDetectorAccuracyHigh]))
        let read = detector.features(in: CIImage(cgImage: try XCTUnwrap(big.makeImage()))).compactMap { ($0 as? CIQRCodeFeature)?.messageString }
        XCTAssertEqual(read, [text])
    }

    /// (Desktop-to-desktop parity, 2026-12-30) A paired Mac gets live options (model/mode/thinking), commands,
    /// project settings, memory notes, artifacts, `+` attachments/folders, and thread creation/editing over `RemoteWire`.
    func testDesktopToDesktopProjectAndChatParity() async throws {
        var options = FakePaneChatClient.sampleOptions
        let modeIdx = try XCTUnwrap(options.firstIndex { $0.category == "mode" })
        if !options[modeIdx].choices.contains(where: { $0.value == "auto" }) {
            options[modeIdx].choices.insert(.init(value: "auto", name: "Auto"), at: 0)
        }
        options.append(AgentChatConfigOption(id: "service_tier", name: "Service Tier", category: "model_config", currentValue: "standard",
                                             choices: [.init(value: "standard", name: "Standard"), .init(value: "fast", name: "Fast")]))
        options.append(AgentChatConfigOption(id: "web_search", name: "Web Search", category: nil, description: "Search the web",
                                             currentValue: "false", choices: [], isBoolean: true))
        let (_, controller, window, space, coordinator, _) = try await machinesRig(hasCodex: true, claudeOptions: options)
        addTeardownBlock { @MainActor in AgentPaneOptionsMemory.clear() }

        let (machine, link) = try await addMachine()
        XCTAssertTrue(link.capabilities.contains(.macSharesAll))
        controller.openRemoteProject(space, on: machine.id)
        window.layoutIfNeeded()

        let page = controller.remotePage
        let key = coordinator.projectKey
        _ = await waitUntil(timeout: 5) { link.chats[key] != nil && link.options(for: key, agent: "claude") != nil && !(link.agents ?? []).isEmpty }

        // Composer shows agent, model, mode, thinking and + buttons on the paired Mac.
        let card = page.coordinator.composerCard
        XCTAssertFalse(card.agentButton.isHidden, "agent picker is visible on paired Mac")
        XCTAssertTrue(card.agentButton.isEnabled, "agent picker is enabled once host agents are ready")
        XCTAssertFalse(card.modelButton.isHidden, "model picker is visible on paired Mac")
        XCTAssertFalse(card.permissionButton.isHidden, "mode picker is visible on paired Mac")
        XCTAssertFalse(card.optionsButton.isHidden, "options picker is visible for extra/boolean harness options")
        XCTAssertFalse(card.addButton.isHidden, "+ add button is visible on paired Mac")

        // Non-core categories and boolean options are forwarded and toggleable via the options menu UI.
        let remoteOptions = try XCTUnwrap(link.options(for: key, agent: "claude")?.options)
        XCTAssertEqual(remoteOptions.first { $0.id == "service_tier" }?.kind, "model_config")
        let webOption = try XCTUnwrap(remoteOptions.first { $0.id == "web_search" })
        XCTAssertEqual(webOption.isBoolean, true)
        card.optionsButton.performClick(nil)
        let optMenu = try XCTUnwrap(page.coordinator.popUpMenu, "options button opens pop-up menu")
        XCTAssertTrue(optMenu.rows.contains { $0.item.id == "aere.remote.option.web_search" && $0.item.kind == .toggle })
        page.coordinator.closeMenu()
        var boolProblem: String?
        var boolDone = false
        link.press({ .option(id: $0, chat: key, option: "web_search", value: "true") }) { problem in
            boolProblem = problem
            boolDone = true
        }
        _ = await waitUntil(timeout: 8) { boolDone && coordinator.configOptions.first(where: { $0.id == "web_search" })?.currentValue == "true" }
        XCTAssertNil(boolProblem)
        XCTAssertEqual(coordinator.configOptions.first(where: { $0.id == "web_search" })?.currentValue, "true")

        // Changing the model remotely updates the host coordinator chat.
        let modelOption = try XCTUnwrap(link.options(for: key, agent: "claude")?.options.first { $0.kind == "model" })
        let otherModel = try XCTUnwrap(modelOption.choices.first { $0.value != modelOption.value }?.value)
        var pickProblem: String?
        var pickDone = false
        link.press({ .option(id: $0, chat: key, option: modelOption.id, value: otherModel) }) { problem in
            pickProblem = problem
            pickDone = true
        }
        _ = await waitUntil(timeout: 8) { pickDone && coordinator.configOptions.first(where: \.isModel)?.currentValue == otherModel }
        XCTAssertNil(pickProblem)
        XCTAssertEqual(coordinator.configOptions.first(where: \.isModel)?.currentValue, otherModel)

        // Context tab loads live project settings and saves edited instructions.
        page.contextTab.onPress?()
        _ = await waitUntil(timeout: 5) { link.projectSettings[space] != nil }
        let fetched = try XCTUnwrap(link.projectSettings[space])
        var instructProblem: String?
        var instructDone = false
        link.press({ .project(id: $0, .instruct(project: space, "Write concise replies.", before: fetched.instructions)) }) { problem in
            instructProblem = problem
            instructDone = true
        }
        _ = await waitUntil(timeout: 5) { instructDone }
        XCTAssertNil(instructProblem)
        XCTAssertEqual(ProjectInstructions.text(in: space), "Write concise replies.")

        // Starting a new thread via the UI (`+` button + newThreadCard) creates it on the host and opens it.
        page.threadsTab.onPress?()
        window.layoutIfNeeded()
        page.newThreadButton.performClick(nil)
        window.layoutIfNeeded()
        XCTAssertFalse(page.newThreadCard.isHidden, "new thread card opens from + button")
        let beforeCount = link.project(space)?.threads.count ?? 0
        page.newThreadCard.onStart?(.claude, "Audit the sidebar")
        _ = await waitUntil(timeout: 8) { (link.project(space)?.threads.count ?? 0) == beforeCount + 1 }
        XCTAssertTrue(link.project(space)?.threads.contains(where: { $0.title.contains("Audit") || $0.line.contains("Audit") }) == true)
    }

    /// (Visual parity & image previews, 2026-12-30) Remote project header/panel controls match the local Mac page
    /// (title dropdown, expand/collapse, hide/show, filter button, empty-state New thread), and sent images load
    /// thumbnails and fetch full-size bytes for Quick Look when clicked.
    func testRemoteImageAttachmentsAndPanelControls() async throws {
        let (_, controller, window, space, coordinator, _) = try await machinesRig(hasCodex: true)
        let (machine, link) = try await addMachine()
        controller.openRemoteProject(space, on: machine.id)
        window.setContentSize(NSSize(width: 1200, height: 760))
        window.layoutIfNeeded()

        let page = controller.remotePage
        let key = coordinator.projectKey
        _ = await waitUntil(timeout: 5) { link.chats[key] != nil }

        // Header/panel parity controls
        XCTAssertFalse(page.nameButton.isHidden, "project title dropdown is visible")
        XCTAssertFalse(page.expandButton.isHidden, "expand button is visible on wide page")
        XCTAssertFalse(page.panelButton.isHidden, "panel toggle is visible in panel header")
        XCTAssertTrue(page.panelShowButton.isHidden, "header panel show toggle is hidden while panel is open")
        XCTAssertFalse(page.list.filterButton.isHidden, "filter button is visible even when empty")

        // Expand hides coordinator side; toggle back restores it.
        page.expandButton.performClick(nil)
        window.layoutIfNeeded()
        XCTAssertTrue(page.isPanelExpanded)
        XCTAssertTrue(page.coordinator.isHidden)
        page.expandButton.performClick(nil)
        window.layoutIfNeeded()
        XCTAssertFalse(page.isPanelExpanded)
        XCTAssertFalse(page.coordinator.isHidden)

        // Hide right panel shows `panelShowButton` in header; clicking it brings panel back.
        page.panelButton.performClick(nil)
        window.layoutIfNeeded()
        XCTAssertFalse(page.isPanelShown)
        XCTAssertFalse(page.panelShowButton.isHidden)
        page.panelShowButton.performClick(nil)
        window.layoutIfNeeded()
        XCTAssertTrue(page.isPanelShown)
        XCTAssertTrue(page.panelShowButton.isHidden)

        // Host message with an attached PNG image streams over RemoteWire and loads its thumbnail + full preview.
        let image = NSImage(size: NSSize(width: 12, height: 12))
        image.lockFocus()
        NSColor.systemBlue.setFill()
        NSRect(x: 0, y: 0, width: 12, height: 12).fill()
        image.unlockFocus()
        let png = try XCTUnwrap(image.tiffRepresentation.flatMap { NSBitmapImageRep(data: $0)?.representation(using: .png, properties: [:]) })
        let attachment = try coordinator.attachments.add(data: png, name: "blue.png", mimeType: "image/png")
        let attID = attachment.id
        coordinator.send("See attached", context: [], contextNames: nil)

        // Wait for the remote transcript chip to render AND fetch its `.small` thumbnail from the host.
        var foundChip: AgentPaneFileChip?
        _ = await waitUntil(timeout: 8) {
            func findChip(in view: NSView) -> AgentPaneFileChip? {
                if let chip = view as? AgentPaneFileChip, chip.attachment.id == attID { return chip }
                for sub in view.subviews { if let hit = findChip(in: sub) { return hit } }
                return nil
            }
            if let chip = findChip(in: page.coordinator.transcript), chip.attachment.thumbnail != nil {
                foundChip = chip
                return true
            }
            return false
        }
        let chip = try XCTUnwrap(foundChip, "remote sent image chip should load its thumbnail from the host")
        XCTAssertTrue(chip.attachment.isRemote)
        XCTAssertTrue(chip.isPreviewable)
        XCTAssertEqual(chip.accessibilityRole(), .button)
        var notices: [String] = []
        let prevNotice = page.coordinator.onNotice
        page.coordinator.onNotice = { notices.append($0) }
        defer { page.coordinator.onNotice = prevNotice }
        XCTAssertTrue(chip.accessibilityPerformPress(), "pressing the remote image chip triggers preview download")

        // Verify the real preview flow downloaded the `.whole` file into a private temp file for Quick Look.
        _ = await waitUntil(timeout: 8) { page.coordinator.previewItemURL != nil || !notices.isEmpty }
        XCTAssertTrue(notices.isEmpty, "unexpected preview errors: \(notices)")
        let previewURL = try XCTUnwrap(page.coordinator.previewItemURL, "RemoteChatView should download and stage previewItemURL")
        XCTAssertTrue(FileManager.default.fileExists(atPath: previewURL.path))
        let previewBytes = try Data(contentsOf: previewURL)
        XCTAssertEqual(previewBytes, png, "downloaded Quick Look preview bytes match host PNG")
    }

    /// Opening a remote project's Context tab in a real Dev app window lays out and draws the unified
    /// `ProjectContextTileView` tiles, keeps list-row menus alive across rebuilds, and opens `RemoteProjectSettingsCard`.
    func testRemoteContextTabOpensAndDrawsIconsWithoutCrashing() async throws {
        let (_, controller, window, space, _, _) = try await machinesRig(hasCodex: true)
        let (machine, link) = try await addMachine()
        controller.openRemoteProject(space, on: machine.id)
        window.setContentSize(NSSize(width: 1200, height: 760))
        window.layoutIfNeeded()

        let page = controller.remotePage
        // Press the real Context tab in the remote project header and let the initial host fetch settle.
        XCTAssertTrue(page.contextTab.accessibilityPerformPress())
        window.layoutIfNeeded()
        window.displayIfNeeded()
        XCTAssertEqual(page.panelTab, .context)
        XCTAssertFalse(page.contextView.isHidden)
        _ = await waitUntil(timeout: 5) { link.projectSettings[space] != nil }

        // Seed representative parts + agentItems covering every RemoteKitPicture.Drawing case and post settingsDidChange.
        let settings = RemoteProjectSettings(
            instructions: "Keep fixes minimal.",
            most: 4_000,
            models: [],
            folders: [RemoteProjectSettings.Folder(path: "/Users/test/aere", name: "aere", line: "~/aere", ownCopy: true)],
            parts: [
                RemoteProjectSettings.Part(id: "skill.1", kind: "skill", name: "Reader Skill", line: "Skill", picture: RemoteKitPicture(.skill)),
                RemoteProjectSettings.Part(id: "cmd.1", kind: "command", name: "Terminal Tool", line: "Command", picture: RemoteKitPicture(.command)),
                RemoteProjectSettings.Part(id: "helper.1", kind: "helper", name: "Helper Agent", line: "Helper", picture: RemoteKitPicture(.helper)),
                RemoteProjectSettings.Part(id: "plug.1", kind: "tool", name: "Plug Tool", line: "Tool", picture: RemoteKitPicture(.plug)),
                RemoteProjectSettings.Part(id: "letter.1", kind: "tool", name: "Letter Tool", line: "Tool", picture: RemoteKitPicture(.letter)),
            ],
            allowed: [],
            agentItems: [
                RemoteProjectSettings.AgentItem(id: "agent.skill", group: .skill, name: "Shared Skill", picture: RemoteKitPicture(.skill), agents: ["claude"]),
            ]
        )
        link.seedProjectSettingsForTesting(project: space, name: "Aere", settings: settings, isOn: true)
        NotificationCenter.default.post(name: RemoteMachineLink.settingsDidChange, object: link, userInfo: ["project": space])
        window.layoutIfNeeded()
        window.displayIfNeeded()

        // Unified Context tab renders local `ProjectContextTileView` tiles for all parts + agent items.
        XCTAssertEqual(page.contextView.tiles.count, 5)
        XCTAssertEqual(page.contextView.agentTiles.count, 1)
        for tile in page.contextView.tiles + page.contextView.agentTiles {
            XCTAssertGreaterThan(tile.frame.width, 0)
            XCTAssertGreaterThan(tile.frame.height, 0)
        }
        // Verify rebuilt folder row menu survives and opening Settings presents the real overlay card.
        XCTAssertFalse(page.contextView.listRows.isEmpty)
        XCTAssertNotNil(page.contextView.listRows.first?.itemMenu?().build())
        page.contextView.settingsButton.performClick(nil)
        let card = try XCTUnwrap(controller.rootView.overlay?.card as? RemoteProjectSettingsCard)
        XCTAssertEqual(card.nameBlock.aboutLabel.stringValue, "")
        XCTAssertFalse(card.nameBlock.iconButton.isEnabled)
        card.select(.folders)
        XCTAssertEqual(card.section, .folders)
        // Also verify real AppKit caching display of the Context view succeeds cleanly.
        let rep = try XCTUnwrap(page.contextView.bitmapImageRepForCachingDisplay(in: page.contextView.bounds))
        page.contextView.cacheDisplay(in: page.contextView.bounds, to: rep)

        // Triggering a real parent target change on RemoteProjectView must dismiss the open settings overlay.
        page.show(.init(machine: machine.id, project: UUID()))
        XCTAssertNil(controller.rootView.overlay?.card, "Parent target change must dismiss the open RemoteProjectSettingsCard")
    }
}
