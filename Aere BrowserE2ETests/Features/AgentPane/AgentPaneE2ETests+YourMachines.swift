@testable import Aere_Browser
import AereAgentKit
import AppKit
import CoreImage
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
    private func machinesRig() async throws -> (PaneRig, BrowserWindowController, NSWindow, UUID, AgentPaneChat, Pipes) {
        let rig = paneRig()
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
    private func addMachine() async throws -> (RemoteMachine, RemoteMachineLink) {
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

    /// Both halves, from "Set Up This Mac" to the projects in the sidebar.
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
        saveSnapshot(window: guideWindow, "machines-guide-join-ask")
        XCTAssertTrue(driver.pressElement(identifier: "aere.guide.join.home", in: guideWindow))
        XCTAssertEqual(guide.page, .other)
        guide.take("hello")
        XCTAssertNotNil(driver.findView(identifier: "aere.guide.join.problem", in: guideWindow), "it says what is wrong and stays")
        saveSnapshot(window: guideWindow, "machines-guide-join-other")
        guide.take("Here it is:\n" + link.text)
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
        XCTAssertEqual(RemoteTroubleText(.removed, name: "Mac mini", usesOwnKey: machine.ownKey != nil).help, .guide)

        // The same link once more: that Mac has thrown its key away.
        RemoteMachines.pipeOverride = { _ in RefusingPipe(code: 255, text: "me@mini: Permission denied (publickey).") }
        RemoteJoinGuide.show(in: window)
        let again = try XCTUnwrap(RemoteJoinGuide.shown), againWindow = try XCTUnwrap(again.view.window)
        again.pick(.home)
        again.take(link.text)
        _ = await waitUntil(timeout: 5) { again.page == .trouble(.keyRefused) }
        XCTAssertEqual(again.page, .trouble(.keyRefused))
        XCTAssertEqual((driver.findView(identifier: "aere.guide.join.problem", in: againWindow) as? NSTextField)?.stringValue, "This link doesn\u{2019}t work any more")
        saveSnapshot(window: againWindow, "machines-guide-join-used")
        XCTAssertTrue(driver.pressElement(identifier: "aere.guide.join.other", in: againWindow))
        XCTAssertEqual(again.page, .other, "ready for the new one")
    }

    func testLeavingTheGuideLeavesNothingBehind() async throws {
        let (_, _, window, _, _, _) = try await machinesRig()
        guard case .success(let link) = await RemoteSetupHost.shared.makeLink(tailscale: []) else { return XCTFail("no link") }
        RemoteJoinGuide.show(in: window)
        let guide = try XCTUnwrap(RemoteJoinGuide.shown)
        // For anywhere, a link that only works at home is said before it is used.
        RemoteChecks.override = RemoteChecks(login: .on, staysAwake: true, agent: nil, tailscale: .on(["book.tail1.ts.net"]))
        guide.pick(.away)
        _ = await waitUntil(timeout: 5) { guide.page == .other }
        guide.take(link.text)
        let guideWindow = try XCTUnwrap(guide.view.window)
        XCTAssertNotNil(driver.findView(identifier: "aere.guide.join.homeOnly", in: guideWindow))
        XCTAssertNil(guide.link)
        XCTAssertTrue(driver.pressElement(identifier: "aere.guide.join.homeOnly", in: guideWindow))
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
        guide.pick(.home)
        guide.take(link.text)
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
        XCTAssertEqual(page.machineRows.first?.notes.first?.stringValue, "Connected. mini")
        XCTAssertEqual(page.deviceRows.count, 1)
        page.rowSet.toggles["aere.settings.machines.keepWorking"]?.performClick(nil)
        XCTAssertTrue(KeepWorking.shared.isOn)
        page.rowSet.toggles["aere.settings.machines.keepWorking"]?.performClick(nil)
        XCTAssertFalse(KeepWorking.shared.isOn)
        XCTAssertTrue(RemotePages.shared.isOn, "on until it is switched off")
        page.rowSet.toggles["aere.settings.machines.pages"]?.performClick(nil)
        XCTAssertFalse(RemotePages.shared.isOn)
        page.rowSet.toggles["aere.settings.machines.pages"]?.performClick(nil)
        XCTAssertTrue(RemotePages.shared.isOn)
        page.rowSet.toggles["aere.settings.machines.shares"]?.performClick(nil)
        XCTAssertFalse(RemoteHost.shared.isSharing)
        _ = await waitUntil(timeout: 5) { link.state == .trouble(.sharingOff) }
        XCTAssertTrue(page.machineRows.first?.notes.first?.stringValue.contains("doesn\u{2019}t open its projects") ?? false)
        RemoteSettings.testName = "Studio"
        RemoteSettings.rename(machine, in: nil)
        RemoteSettings.testName = nil
        XCTAssertEqual(page.machineRows.map(\.name), ["Studio"])
        RemoteMachines.shared.remove(machine.id)
        XCTAssertEqual(page.machineRows.count, 0)
        XCTAssertNil(RemoteMachines.shared.link(machine.id))
        // Greyed out with agents off, and it says why.
        XCTAssertEqual(page.addRow.notes.first?.stringValue, "A guide shows what you need. No Aere account.")
        AereSettings.shared.setAgentsEnabled(false)
        page.refresh()
        XCTAssertEqual(page.rowSet.buttons["aere.settings.machines.add"]?.isEnabled, false)
        XCTAssertEqual(page.addRow.notes.first?.stringValue, "Turn on agents first, in the AI Agents section.")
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
        // A port that was free a moment ago.
        let gone = LocalHTTPFixtureServer()
        try gone.start()
        let port = try XCTUnwrap(gone.primaryBaseURL.port)
        gone.stop()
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
            _ = await waitUntil(timeout: 5) { if case .trouble = link.state { true } else { false } }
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
    private final class Phone {
        let identity = RemoteIdentity()
        private(set) var events: [RemoteEvent] = []
        private(set) var code: String?
        private(set) var isIn = false
        private var handshake: RemoteDeviceHandshake?
        private var connection: RemoteHostConnection?

        func connect(as kind: RemoteDeviceKind = .phone) {
            connection?.closed()
            isIn = false
            code = nil
            events = []
            handshake = RemoteDeviceHandshake(identity: identity, name: "Sam\u{2019}s iPhone", kind: kind, knownHost: nil)
            connection = RemoteHost.shared.open(caller: nil, send: { [weak self] line in
                DispatchQueue.main.async { MainActor.assumeIsolated { self?.hear(line) } }
            }, close: {})
            handshake.map { connection?.receive(RemoteWire.line($0.hello)) }
        }
        private func hear(_ line: Data) {
            if isIn { return RemoteWire.read(RemoteNumbered.self, from: line)?.event.map { events.append($0) } ?? () }
            switch RemoteWire.read(RemoteGreeting.self, from: line).flatMap({ handshake?.receive($0) }) {
            case .send(let greeting): connection?.receive(RemoteWire.line(greeting))
            case .showCode(let code): self.code = code
            case .welcome: isIn = true
            default: break
            }
        }
        func ask(_ request: RemoteRequest) { connection?.receive(RemoteWire.line(request)) }
        func answer(to id: String) -> String?? { events.lazy.compactMap { if case .done(id, let problem) = $0 { problem as String?? } else { nil } }.first }
        var chat: RemoteChat? { events.lazy.compactMap { if case .chat(let chat) = $0 { chat } else { nil } }.last }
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
        XCTAssertNil(phone.projects.first?.opensPorts, "sites of this Mac aren't for phones")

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
        // Nor does a rule for the whole project come from a phone.
        phone.ask(.card(id: "always", chat: key, card: UUID(), action: "allowAlways", words: nil))
        _ = await waitUntil(timeout: 5) { phone.answer(to: "always") != nil }
        XCTAssertEqual(phone.answer(to: "always"), .some(RemotePhoneLimits.onlyOnTheMac))
        // Nor the agent's own "always".
        phone.ask(.answer(id: "agents", chat: key, request: question.id, option: "always", words: nil))
        _ = await waitUntil(timeout: 5) { phone.answer(to: "agents") != nil }
        XCTAssertEqual(phone.answer(to: "agents"), .some(RemotePhoneLimits.onlyOnTheMac))
        XCTAssertNotNil(coordinator.pendingPermission)

        phone.ask(.answer(id: "once", chat: key, request: question.id, option: "allow", words: nil))
        _ = await waitUntil(timeout: 5) { phone.answer(to: "once") != nil && coordinator.pendingPermission == nil }
        XCTAssertEqual(phone.answer(to: "once"), .some(nil))
        XCTAssertNil(coordinator.pendingPermission)

        // Its key says "a Mac" the next time: it stays the phone that was allowed.
        phone.connect(as: .mac)
        _ = await waitUntil(timeout: 5) { phone.isIn }
        XCTAssertTrue(phone.isIn, "no second question")
        phone.ask(.card(id: "again", chat: key, card: UUID(), action: "allowAlways", words: nil))
        _ = await waitUntil(timeout: 5) { phone.answer(to: "again") != nil }
        XCTAssertEqual(phone.answer(to: "again"), .some(RemotePhoneLimits.onlyOnTheMac))
        XCTAssertEqual(RemoteHost.shared.devices.map(\.isPhone), [true])
    }

    /// Instead of iCloud.
    final class AlertCarrier: RemoteAlertCarrier {
        var sent: [String: (sealed: Data, address: String)] = [:]
        var fails = false
        var taken: [String] = []
        var cleaned: [String] = []
        func account() async -> Result<String, RemoteAlertProblem> { .success("me") }
        func send(_ sealed: Data, to address: String, id: String) async -> Bool {
            if !fails { sent[id] = (sealed, address) }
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
        XCTAssertEqual(sent.address, key.name)
        let alert = try XCTUnwrap(key.open(sent.sealed, id: id))
        XCTAssertEqual(alert.project, space)
        XCTAssertEqual(alert.chat, coordinator.projectKey)
        XCTAssertEqual(alert.ask, coordinator.pendingPermission?.id)
        XCTAssertTrue(alert.line.hasPrefix("Wants to "), alert.line)

        phone.ask(.answer(id: "no", chat: coordinator.projectKey, request: try XCTUnwrap(alert.ask), option: try XCTUnwrap(alert.deny), words: nil))
        _ = await waitUntil(timeout: 5) { coordinator.pendingPermission == nil && !carrier.taken.isEmpty }
        XCTAssertEqual(carrier.taken, [id])

        // Removed here: nothing more goes to it.
        RemoteHost.shared.remove(try XCTUnwrap(RemoteHost.shared.devices.first).id)
        XCTAssertTrue(coordinator.send("[ask]", context: [], contextNames: nil))
        _ = await waitUntil(timeout: 5) { coordinator.pendingPermission != nil }
        alerts.look(now: Date().addingTimeInterval(1000))
        await alerts.settled()
        XCTAssertEqual(carrier.sent.count, 1)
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
}
