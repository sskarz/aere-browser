@testable import Aere_Browser
import AereAgentKit
import AppKit
import XCTest

/// (Your Machines, simpler, 2026-12-23) Connecting two Macs without SSH. The app under test is one of them; `ConnectingMac` is the other, with
/// a key of its own, and says only what the real one could. Between them is a wire that can be cut, go silent or change a byte.
/// Everything above the wire is the real thing: the sealed line, both handshakes, the page, the list, the sidebar.
///
/// Bug class: a Mac that is let in after only one of the two said yes, a half-made connection that stays, a trouble without words or
/// with the wrong ones, a line that is dead and says it is on, a press that is lost or done twice when the line drops.
@MainActor
final class TestWire: RemoteDirectSocket {
    var onData: ((Data) -> Void)?
    var onEnd: (() -> Void)?
    weak var other: TestWire?
    private(set) var isClosed = false
    /// What is sent goes nowhere, and nobody is told: Wi-Fi that is gone, a Mac that fell asleep.
    var isSilent = false
    /// Changes one byte of what is sent from now on.
    var spoils = false

    static func pair() -> (TestWire, TestWire) {
        let (a, b) = (TestWire(), TestWire())
        (a.other, b.other) = (b, a)
        return (a, b)
    }

    func send(_ data: Data) {
        guard !isClosed, !isSilent else { return }
        var data = data
        if spoils, !data.isEmpty { data[data.index(before: data.endIndex)] ^= 1 }
        DispatchQueue.main.async { MainActor.assumeIsolated {
            // What was still on its way when the Wi-Fi went is lost too.
            if !self.isSilent, let other = self.other, !other.isClosed { other.onData?(data) }
        } }
    }

    func close() {
        guard !isClosed else { return }
        isClosed = true
        guard !isSilent else { return }
        DispatchQueue.main.async { MainActor.assumeIsolated { self.other?.lineEnded() } }
    }

    /// The line breaks for both.
    func cut() {
        let other = other
        lineEnded()
        other?.lineEnded()
    }

    private func lineEnded() {
        guard !isClosed else { return }
        isClosed = true
        onEnd?()
    }
}

@MainActor
final class ConnectingMac {
    /// How it answers a Mac that comes in.
    enum Answer { case knows, asks, refuses(RemoteRefusal) }
    let identity: RemoteIdentity
    var name = "Studio"
    /// What it says it is when it comes.
    var kind = RemoteDeviceKind.mac
    var answer = Answer.asks
    /// Every way to it ends like this. Nil: it is there.
    var trouble: RemoteTrouble?
    var projects: [RemoteProject] = [RemoteProject(id: UUID(), name: "Garden")]
    var chats: [RemoteThread]? = []
    var agents: [RemoteAgent]? = [.init(kind: "claude", name: "Claude Code")]
    /// "/Users/me/code" and what is in it. A path that isn't here is said not to be there.
    var tree: [String: [String]] = ["/Users/me": ["code", "Documents"], "/Users/me/code": ["aere", "garden"], "/Users/me/code/garden": []]
    var refusesProjects: String?
    /// It does what is asked, and the line drops before it can say so.
    var dropsBeforeAnswering = false
    /// It is slow to say that it is there.
    var isSlow = false

    /// What the app asked of it once it was let in.
    private(set) var requests: [RemoteRequest] = []
    /// What the app said when this Mac came to it.
    private(set) var events: [RemoteEvent] = []
    private(set) var code: String?
    private(set) var refusal: RemoteRefusal?
    private(set) var isWelcome = false
    /// It goes away as soon as it can work out the number, before anybody is asked.
    var leavesAtTheNumber = false
    private(set) var numbersSeen = 0
    /// It keeps the proof of its key to itself until `prove()`.
    var holdsItsProof = false
    private var proof: RemoteGreeting?
    func prove() { if let proof { deviceLine?.ask(RemoteWire.line(proof)) } }
    /// How often the app reached for it.
    private(set) var dials = 0
    private(set) var wires: [(here: TestWire, there: TestWire)] = []
    private var lines: [RemoteDirectLine] = []
    /// The app comes in here.
    private var host: RemoteHostHandshake?
    private var hostLine: RemoteDirectLine?
    private var isIn = false
    private var number = 0
    private var done: [String: String?] = [:]
    /// This Mac goes to the app.
    private var device: RemoteDeviceHandshake?
    private var deviceLine: RemoteDirectLine?

    init(_ identity: RemoteIdentity = RemoteIdentity()) { self.identity = identity }

    var sign: String { RemoteDirect.sign(of: identity.id) }
    var route: RemoteDirectRoute { RemoteDirectRoute(addresses: ["studio.local"], port: 47_370) }
    var found: RemoteNearbyFinder.Found { .init(name: name, kind: .macStudio, sign: sign, route: route) }
    var about: RemoteAbout { RemoteAbout(kind: .macStudio, route: route) }
    func has(_ request: RemoteRequest) -> Bool { requests.contains(request) }

    // MARK: The app comes here

    /// Instead of the network (`RemoteDialer.override`).
    func dialed() async -> Result<RemoteDirectLine, RemoteTrouble> {
        dials += 1
        if let trouble { return .failure(trouble) }
        let (here, there) = TestWire.pair()
        let line = listen(on: here)
        wires.append((here, there))
        let dialing = RemoteDirectLine(.dials, socket: there)
        line.start()
        dialing.start()
        for _ in 0..<200 where !(dialing.isOpen && line.isOpen) { try? await Task.sleep(for: .milliseconds(5)) }
        guard dialing.isOpen else { return .failure(.nothingAnswers) }
        return .success(dialing)
    }

    private func listen(on wire: TestWire) -> RemoteDirectLine {
        let line = RemoteDirectLine(.listens, socket: wire)
        lines.append(line)
        line.onTheirs = { [weak self, weak line] said in if let self, let line { self.hear(said, on: line) } }
        return line
    }

    private func hear(_ said: RemoteDirectLine.Said, on line: RemoteDirectLine) {
        guard case .line(let data) = said else {
            if hostLine === line { hostLine = nil; host = nil; isIn = false }
            return
        }
        if hostLine !== line || host == nil {
            hostLine = line
            host = RemoteHostHandshake(identity: identity, name: name, binding: line.binding)
            isIn = false
            number = 0
        }
        guard !isIn else {
            if let request = RemoteWire.read(RemoteRequest.self, from: data) { take(request) }
            return
        }
        guard let greeting = RemoteWire.read(RemoteGreeting.self, from: data), let step = host?.receive(greeting) else { return }
        switch step {
        case .send(let next): line.answer(RemoteWire.line(next))
        case .refuse(let why): refuse(why)
        case .proved(_, _, _, let code):
            self.code = code
            switch answer {
            case .knows: letIn()
            case .asks: line.answer(RemoteWire.line(RemoteGreeting.waiting(code: code)))
            case .refuses(let why): refuse(why)
            }
        }
    }

    /// Its person presses Allow.
    func letIn() {
        guard let hostLine else { return }
        isIn = true
        answer = .knows
        hostLine.peer = "the app"
        hostLine.answer(RemoteWire.line(RemoteGreeting.welcome(app: "1.0.0-beta.48")))
        // Anything it says is a sign of life.
        if !isSlow { sayProjects() }
    }

    /// Don't Allow, and every other no.
    func refuse(_ why: RemoteRefusal) {
        hostLine?.answer(RemoteWire.line(RemoteGreeting.refused(why)))
        hostLine?.endAnswering()
        (hostLine, host) = (nil, nil)
    }

    func say(_ event: RemoteEvent) {
        number += 1
        hostLine?.answer(RemoteWire.line(RemoteNumbered(n: number, event: event)))
    }

    func sayProjects() {
        say(.projects(RemoteProjects(projects, capabilities: [.opensPorts], agents: agents, about: about, chats: chats)))
    }

    private func take(_ request: RemoteRequest) {
        requests.append(request)
        switch request {
        case .ping: if !isSlow { say(.pong) }
        case .forgetMe, .askAgain:
            answer = .asks
            say(.ended(.removed))
            hostLine?.endAnswering()
            (hostLine, host, isIn) = (nil, nil, false)
        case .folders(let id, let path): say(.folders(id: id, look(path)))
        case .project(let id, let change):
            if let said = done[id] { return say(.done(id: id, problem: said)) }
            if let refusesProjects { return say(.done(id: id, problem: refusesProjects)) }
            switch change {
            case .add(_, let name, _, _, _): projects.append(RemoteProject(id: UUID(), name: name ?? "Unnamed"))
            case .rename(let project, let name): projects = projects.map { var one = $0; if one.id == project { one.name = name }; return one }
            case .remove(let project): projects.removeAll { $0.id == project }
            case .makeFolder(let path):
                let parent = (path as NSString).deletingLastPathComponent
                tree[parent, default: []].append((path as NSString).lastPathComponent)
                tree[path] = []
            case .lookForAgents, .mute, .archive, .unarchive, .icon, .newCoordinator, .folder, .part, .disallow, .instruct, .model, .modelEffort, .resetModels, .agentItem, .agentsMay, .agentChange: break
            }
            finish(id)
        case .newChat(let id, let chat, _, _, let text, _, _, _):
            if done[id] == nil {
                chats = [RemoteThread(id: chat, title: String(text.prefix(40)), agent: "claude", agentName: "Claude Code", group: "working")] + (chats ?? [])
            }
            finish(id)
        case .watch(let key, _, _):
            if let chat = chats?.first(where: { $0.id == key }) {
                say(.chat(RemoteChat(id: key, project: RemoteWire.noProject, revision: 1, state: RemoteChatState(title: chat.title, agent: "claude", agentName: "Claude Code"),
                                     entries: [RemoteEntry(id: 1, kind: "user", text: chat.title)])))
            } else {
                say(.gone(chat: key))
            }
        default: break
        }
    }

    private func finish(_ id: String) {
        done[id] = .some(nil)
        if dropsBeforeAnswering {
            dropsBeforeAnswering = false
            wires.last?.here.cut()
            return
        }
        say(.done(id: id, problem: nil))
        sayProjects()
    }

    private func look(_ path: String?) -> RemoteFolders {
        let at = path ?? "/Users/me"
        guard let names = tree[at] else { return RemoteFolders(path: at, folders: [], problem: "There is no folder \(at) on this Mac.") }
        return RemoteFolders(path: at, parent: at == "/Users/me" ? nil : (at as NSString).deletingLastPathComponent,
                             recent: path == nil ? [.init(path: "/Users/me/code/aere", name: "aere", isGit: true)] : nil,
                             folders: names.map { .init(path: at + "/" + $0, name: $0) })
    }

    // MARK: This Mac goes to the app

    /// It connects as its own person wanted it to. The line stays its own until the app was told more.
    /// `isPressed`: false: by itself, as a Mac that was connected before does.
    /// `isOwn`: over Tailscale, which says that it is the same person's.
    func come(isPressed: Bool = true, isOwn: Bool = false) async {
        let (here, there) = TestWire.pair()
        wires.append((here, there))
        let line = RemoteDirectLine(.dials, socket: here)
        lines.append(line)
        line.onTheirs = { [weak self, weak line] said in if let self, let line { self.hear(said, on: line) } }
        let theirs = RemoteDirectCenter.shared.take(there)
        theirs.ownMachine = isOwn ? "sams-studio" : nil
        theirs.start()
        line.start()
        for _ in 0..<200 where !line.isOpen { try? await Task.sleep(for: .milliseconds(5)) }
        if isPressed { line.say(.connects) }
        use(line)
    }

    /// The other way on a line that is there: the app came on it.
    func comeOnTheSameLine() { if let line = lines.last { use(line) } }

    private func use(_ line: RemoteDirectLine) {
        (code, refusal, isWelcome, events) = (nil, nil, false, [])
        deviceLine = line
        let handshake = RemoteDeviceHandshake(identity: identity, name: name, kind: kind, knownHost: nil, binding: line.binding)
        device = handshake
        _ = line.use { [weak self] said in
            guard let self, case .line(let data) = said else { return }
            if self.isWelcome {
                if let event = RemoteWire.read(RemoteNumbered.self, from: data)?.event { self.events.append(event) }
                return
            }
            guard let greeting = RemoteWire.read(RemoteGreeting.self, from: data), let step = self.device?.receive(greeting) else { return }
            switch step {
            case .send(let next):
                self.numbersSeen += 1
                self.proof = next
                if self.leavesAtTheNumber { self.deviceLine?.endUse() } else if !self.holdsItsProof { self.prove() }
            case .showCode(let code): self.code = code
            case .welcome: self.isWelcome = true
            case .refused(let why): self.refusal = why
            case .otherHost: self.refusal = .wrongProof
            }
        }
        line.ask(RemoteWire.line(handshake.hello))
    }

    func ask(_ request: RemoteRequest) { deviceLine?.ask(RemoteWire.line(request)) }
    var hasEnded: RemoteEnding? { events.lazy.compactMap { if case .ended(let why) = $0 { why } else { nil } }.first }
    var isInTheApp: Bool { isWelcome && hasEnded == nil }
}

extension AgentPaneE2ETests {
    /// The app with its Your Machines page on screen, and another Mac it can see.
    private func connectRig(_ given: ConnectingMac? = nil) async throws -> (BrowserWindowController, NSWindow, RemoteSettingsView, ConnectingMac) {
        let other = given ?? ConnectingMac()
        let (_, controller, window, _, _, _) = try await machinesRig()
        RemoteMachines.pipeOverride = nil
        RemoteHost.shared.setSharing(false)
        RemoteDialer.override = { _, _ in await other.dialed() }
        RemoteNearbyFinder.override = [other.found]
        let page = RemoteSettingsView(frame: NSRect(x: 0, y: 0, width: AereSettingsTabsView.pageWidth, height: 900))
        let settings = NSWindow(contentRect: page.frame, styleMask: [.titled], backing: .buffered, defer: false)
        settings.isReleasedWhenClosed = false
        settings.appearance = NSAppearance(named: .aqua)
        settings.contentView = page
        settings.orderFront(nil)
        addTeardownBlock { MainActor.assumeIsolated {
            settings.contentView = nil
            settings.close()
            RemoteSettings.testName = nil
            KeepWorking.shared.set(false)
            RemoteAwake.shared.set(false)
            AereSettings.shared.defaults.removeObject(forKey: RemoteReach.chosenKey)
        } }
        _ = await waitUntil(timeout: 5) { page.isLooking && !page.foundRows.isEmpty }
        XCTAssertTrue(page.isLooking, "the page on screen looks for other Macs")
        return (controller, settings, page, other)
    }

    private func press(_ button: NSButton?, _ name: String = "") throws { try XCTUnwrap(button, name).performClick(nil) }
    /// The one that didn't connect stands above the list, with a button that does the same.
    private func pressConnect(_ page: RemoteSettingsView) throws { try press((page.foundRows.first ?? page.problemRow)?.controls.first as? NSButton, "Connect") }
    private var pairingCode: String? { if case .asks(_, let code, _) = RemotePairing.shared.state { code } else { nil } }

    /// Both people press Allow, this one's first or last.
    private func connected(_ page: RemoteSettingsView, _ other: ConnectingMac) async throws -> (RemoteMachine, RemoteMachineLink) {
        // One that was removed there is still in the list until this one takes its place.
        let before = Set(RemoteMachines.shared.list.map(\.id))
        try pressConnect(page)
        _ = await waitUntil(timeout: 5) { self.pairingCode != nil }
        XCTAssertEqual(pairingCode, other.code, "both show the same number")
        try press(page.pairingView.allowButton)
        other.letIn()
        _ = await waitUntil(timeout: 5) { RemoteMachines.shared.list.contains { !before.contains($0.id) } }
        let machine = try XCTUnwrap(RemoteMachines.shared.list.first { !before.contains($0.id) }), link = try XCTUnwrap(RemoteMachines.shared.link(machine.id))
        _ = await waitUntil(timeout: 5) { link.isOn && link.projects != nil }
        XCTAssertTrue(link.isOn)
        return (machine, link)
    }

    // MARK: Two Macs

    /// Connect here, Allow on both: each opens the other's projects, with nothing else to do.
    func testConnectAndTwoAllowsConnectBothWays() async throws {
        let (controller, window, page, other) = try await connectRig()
        XCTAssertEqual(page.foundRows.map(\.name), ["Studio"])
        saveSnapshot(window: window, "connect-found-light")
        try pressConnect(page)
        _ = await waitUntil(timeout: 5) { self.pairingCode != nil }
        XCTAssertEqual(page.pairingView.shown, .asks(name: "Studio", code: try XCTUnwrap(other.code), isPhone: false))
        saveSnapshot(window: window, "connect-digits-light")
        XCTAssertEqual(RemoteMachines.shared.list, [])
        XCTAssertEqual(RemoteHost.shared.devices, [], "nothing is kept before both said yes")

        try press(page.pairingView.allowButton)
        XCTAssertEqual(page.pairingView.shown, .waits(name: "Studio", code: other.code), "now it is the other one's turn")
        XCTAssertEqual(RemoteMachines.shared.list, [])
        XCTAssertEqual(RemoteHost.shared.devices, [])
        other.letIn()
        _ = await waitUntil(timeout: 5) { page.machineRows.count == 1 && RemoteMachines.shared.links.values.first?.projects != nil }
        XCTAssertEqual(RemoteMachines.shared.list.map(\.name), ["Studio"])
        XCTAssertEqual(RemoteMachines.shared.list.first?.shownKind, .macStudio)
        XCTAssertEqual(RemoteHost.shared.devices.map(\.id), [other.identity.id])
        XCTAssertTrue(RemoteHost.shared.isSharing, "that needs no switch")
        XCTAssertTrue(RemoteReach.isOn)
        XCTAssertTrue(other.requests.contains { if case .mutual = $0 { true } else { false } }, "the other Mac is told, so it opens this one too")
        XCTAssertEqual(page.foundRows.count, 0, "it isn't offered a second time")
        XCTAssertEqual(page.deviceRows.count, 0, "and it is in one list, not two")
        XCTAssertEqual(page.machineRows.first?.notes.first?.stringValue, "Connected. 1 project")
        saveSnapshot(window: window, "connect-done-light")
        window.appearance = NSAppearance(named: .darkAqua)
        saveSnapshot(window: window, "connect-done-dark")

        // The other way, on the line that is there, and without a question.
        other.comeOnTheSameLine()
        _ = await waitUntil(timeout: 5) { other.isInTheApp && !other.events.isEmpty }
        XCTAssertTrue(other.isInTheApp)
        XCTAssertNil(RemoteHost.shared.asking)
        guard case .projects(let mine)? = other.events.first else { return XCTFail("no projects") }
        XCTAssertEqual(mine.projects.map(\.name), ["Field Notes"])
        XCTAssertNotNil(mine.agents, "it can make projects here")
        XCTAssertEqual(other.wires.count, 1, "one line for both")
        XCTAssertEqual(controller.rootView.sidebar.projectSection.machineViews.count, 1)
    }

    /// The other person was faster, and this one has the last word.
    func testTheOtherMacsAllowAloneConnectsNothing() async throws {
        let (_, _, page, other) = try await connectRig(ConnectingMac(try await key(lowerThanThisMacs: false)))
        try pressConnect(page)
        _ = await waitUntil(timeout: 5) { self.pairingCode != nil }
        other.letIn()
        _ = await waitUntil(timeout: 1) { !RemoteMachines.shared.list.isEmpty }
        XCTAssertEqual(RemoteMachines.shared.list, [])
        XCTAssertEqual(RemoteHost.shared.devices, [])
        other.comeOnTheSameLine()
        _ = await waitUntil(timeout: 5) { other.refusal != nil }
        XCTAssertNotNil(other.refusal, "it can't come in either")
        XCTAssertNotNil(pairingCode, "the question here stays")
        try press(page.pairingView.denyButton)
        _ = await waitUntil(timeout: 5) { other.has(.forgetMe) }
        XCTAssertTrue(other.has(.forgetMe), "and the other Mac forgets this one again")
        XCTAssertEqual(RemoteMachines.shared.list, [])
        XCTAssertEqual(RemotePairing.shared.state, .idle)
    }

    /// The other Mac pressed Connect.
    func testAMacThatAsksIsConnectedAfterBothAllowed() async throws {
        let (_, window, page, other) = try await connectRig()
        await other.come()
        _ = await waitUntil(timeout: 5) { RemoteHost.shared.asking != nil && other.code != nil }
        let asking = try XCTUnwrap(RemoteHost.shared.asking)
        XCTAssertEqual(asking.code, other.code)
        XCTAssertEqual(page.pairingView.shown, .asks(name: "Studio", code: asking.code, isPhone: false))
        XCTAssertNil(RemoteHost.shared.shownCard, "the page asks, so no window does")
        saveSnapshot(window: window, "connect-asked-light")
        try press(page.pairingView.allowButton)
        _ = await waitUntil(timeout: 5) { other.isWelcome }
        XCTAssertTrue(other.isWelcome)
        XCTAssertEqual(page.pairingView.shown, .waits(name: "Studio", code: nil))
        XCTAssertEqual(RemoteMachines.shared.list, [], "its person hasn't said yes")
        other.answer = .knows
        other.ask(.mutual(other.about))
        _ = await waitUntil(timeout: 5) { RemoteMachines.shared.links.values.first?.isOn == true }
        XCTAssertEqual(RemoteMachines.shared.list.map(\.name), ["Studio"])
        XCTAssertTrue(RemoteMachines.shared.links.values.first?.isOn == true)
        XCTAssertEqual(other.dials, 0, "it goes back on the same line")
        XCTAssertNil(RemoteHost.shared.unconfirmed)
    }

    /// Allowed here, and then the other Mac's person thought better of it, or its lid closed.
    func testAMacThatLeavesHalfwayIsForgotten() async throws {
        let (_, _, page, other) = try await connectRig()
        await other.come()
        _ = await waitUntil(timeout: 5) { RemoteHost.shared.asking != nil }
        try press(page.pairingView.allowButton)
        _ = await waitUntil(timeout: 5) { RemoteHost.shared.unconfirmed != nil && other.isWelcome }
        other.wires.last?.here.cut()
        _ = await waitUntil(timeout: 5) { RemoteHost.shared.unconfirmed == nil }
        XCTAssertEqual(RemoteHost.shared.devices, [])
        XCTAssertEqual(RemoteMachines.shared.list, [])
        XCTAssertEqual(page.problemRow?.name, "Studio stopped connecting")
        // Leaving before anyone answered takes the question away.
        await other.come()
        _ = await waitUntil(timeout: 5) { RemoteHost.shared.asking != nil }
        other.wires.last?.here.cut()
        _ = await waitUntil(timeout: 5) { RemoteHost.shared.asking == nil && page.pairingView.isHiddenOrHasHiddenAncestor }
        XCTAssertNil(RemoteHost.shared.asking)
        XCTAssertTrue(page.pairingView.isHiddenOrHasHiddenAncestor, "no number, and no buttons that do nothing")
    }

    /// The person here said yes, the other one hasn't: nothing here is switched on yet, and if Aere ends now it is as if nobody had asked.
    func testAnAllowThatIsNotAnsweredThereIsNotKept() async throws {
        let (_, _, page, other) = try await connectRig()
        await other.come()
        _ = await waitUntil(timeout: 5) { RemoteHost.shared.asking != nil }
        try press(page.pairingView.allowButton)
        _ = await waitUntil(timeout: 5) { RemoteHost.shared.unconfirmed != nil && other.isWelcome }
        let saved = RemoteHost.shared.devices
        XCTAssertEqual(saved.map(\.isUnconfirmed), [true])
        XCTAssertFalse(RemoteHost.shared.isSharing)
        XCTAssertFalse(RemoteReach.isOn)
        // Cancel here while the other one still thinks about it.
        try press(page.pairingView.cancelButton)
        _ = await waitUntil(timeout: 5) { other.hasEnded != nil }
        XCTAssertEqual(other.hasEnded, .removed)
        XCTAssertEqual(RemoteHost.shared.devices, [])
        XCTAssertNil(page.problemRow, "whoever pressed it knows")
        // What a crash would have left in the settings.
        RemoteHost.shared.setDevices(saved)
        XCTAssertEqual(RemoteHost.shared.devices, [])
    }

    /// The other person said yes and then Cancel, while this one still looked at the number.
    func testTheOtherMacStopsWhileThisOneIsAsked() async throws {
        let (_, _, page, other) = try await connectRig()
        try pressConnect(page)
        _ = await waitUntil(timeout: 5) { self.pairingCode != nil }
        other.letIn()
        other.say(.ended(.removed))
        _ = await waitUntil(timeout: 5) { page.problemRow != nil }
        XCTAssertEqual(page.problemRow?.name, "Studio stopped connecting")
        XCTAssertEqual(RemoteHost.shared.devices, [])
        XCTAssertEqual(RemoteMachines.shared.list, [])
    }

    /// It said yes and fell asleep before this one did: nothing is kept here that isn't kept there.
    func testAMacThatIsGoneWhenThisOneSaysYesIsNotKept() async throws {
        let (_, _, page, other) = try await connectRig()
        try pressConnect(page)
        _ = await waitUntil(timeout: 5) { self.pairingCode != nil }
        other.letIn()
        // Its welcome is here.
        _ = await waitUntil(timeout: 5) { RemoteDirectCenter.shared.lines.contains { $0.peer == other.identity.id } }
        let wire = try XCTUnwrap(other.wires.last)
        (wire.here.isSilent, wire.there.isSilent) = (true, true)
        try press(page.pairingView.allowButton)
        _ = await waitUntil(timeout: 12) { page.problemRow != nil }
        XCTAssertEqual(page.problemRow?.name, "The connection to Studio dropped")
        XCTAssertEqual(RemoteHost.shared.devices, [])
        XCTAssertEqual(RemoteMachines.shared.list, [])
    }

    /// Which of two requests goes on depends on the keys.
    private func key(lowerThanThisMacs isLower: Bool) async throws -> RemoteIdentity {
        let mine = await RemoteMac.identity()
        let own = try XCTUnwrap(mine).id
        var key = RemoteIdentity()
        while (key.id < own) != isLower { key = RemoteIdentity() }
        return key
    }

    /// Both people press Connect at the same moment: one request goes on. The other Mac's, here, so this one shows its question.
    func testBothPressConnectAndTheOtherMacsGoesOn() async throws {
        let (_, _, page, other) = try await connectRig(ConnectingMac(try await key(lowerThanThisMacs: true)))
        try pressConnect(page)
        _ = await waitUntil(timeout: 5) { self.pairingCode != nil }
        await other.come()
        _ = await waitUntil(timeout: 5) { RemoteHost.shared.asking != nil }
        XCTAssertNotNil(RemoteHost.shared.asking)
        XCTAssertEqual(RemotePairing.shared.state, .idle)
        XCTAssertNil(page.problemRow)
    }

    func testBothPressConnectAndThisMacsGoesOn() async throws {
        let (_, _, page, other) = try await connectRig(ConnectingMac(try await key(lowerThanThisMacs: false)))
        try pressConnect(page)
        _ = await waitUntil(timeout: 5) { self.pairingCode != nil }
        await other.come()
        _ = await waitUntil(timeout: 5) { other.refusal != nil }
        XCTAssertEqual(other.refusal, .tryLater)
        XCTAssertNotNil(pairingCode)
        XCTAssertNil(RemoteHost.shared.asking)
    }

    /// A Mac that was connected one way until now (a setup link of beta 47) needs one press and no number.
    func testAMacThatIsKnownAlreadyNeedsOnlyConnect() async throws {
        let (_, _, page, other) = try await connectRig()
        let mine = await RemoteMac.identity()
        RemoteHost.shared.allow(other.identity.id, name: "Studio", by: try XCTUnwrap(mine))
        page.refresh()
        XCTAssertEqual(page.foundRows.first?.notes.first?.stringValue, "Opens only one way. Connect opens both.")
        other.answer = .knows
        try pressConnect(page)
        _ = await waitUntil(timeout: 5) { RemoteMachines.shared.list.count == 1 }
        XCTAssertEqual(RemoteMachines.shared.list.map(\.name), ["Studio"])
        XCTAssertNil(pairingCode)
    }

    /// Cancel, just then: both know each other as before.
    func testCancelLeavesAKnownMacAsItWas() async throws {
        let (_, _, page, other) = try await connectRig()
        let mine = await RemoteMac.identity()
        RemoteHost.shared.allow(other.identity.id, name: "Studio", by: try XCTUnwrap(mine))
        (other.answer, other.isSlow) = (.knows, true)
        page.refresh()
        try pressConnect(page)
        _ = await waitUntil(timeout: 5) { other.has(.ping) }
        XCTAssertTrue(other.has(.ping), "it is being reached")
        RemotePairing.shared.cancel()
        _ = await waitUntil(timeout: 1) { other.has(.forgetMe) }
        XCTAssertFalse(other.has(.forgetMe))
        XCTAssertEqual(RemotePairing.shared.state, .idle)
        XCTAssertEqual(RemoteHost.shared.devices.map(\.id), [other.identity.id])
        other.isSlow = false
        try pressConnect(page)
        _ = await waitUntil(timeout: 5) { RemoteMachines.shared.list.count == 1 }
        XCTAssertEqual(RemoteMachines.shared.list.map(\.name), ["Studio"], "and it connects without a number")
    }

    /// What is a phone in the list here stays one, whichever side connects.
    func testAPhoneInTheListStaysAPhone() async throws {
        let (_, _, page, other) = try await connectRig()
        let mine = await RemoteMac.identity()
        let phone = RemoteAllowedDevice(id: other.identity.id, name: "iPhone", allowedAt: Date(), voucher: try XCTUnwrap(mine).voucher(for: other.identity.id, kind: .phone),
                                        kind: RemoteDeviceKind.phone.rawValue)
        RemoteHost.shared.setDevices([phone])
        for answer in [ConnectingMac.Answer.knows, .asks] {
            other.answer = answer
            try pressConnect(page)
            if case .asks = answer {
                _ = await waitUntil(timeout: 5) { self.pairingCode != nil }
                try press(page.pairingView.allowButton)
                other.letIn()
            }
            _ = await waitUntil(timeout: 5) { page.problemRow != nil }
            XCTAssertEqual(page.problemRow?.notes.first?.stringValue, "It is in the list on this Mac as an iPhone. Remove it from the list, then connect again.")
            XCTAssertEqual(RemoteHost.shared.devices, [phone])
            XCTAssertEqual(RemoteMachines.shared.list, [])
            RemotePairing.shared.dismiss()
        }
        XCTAssertFalse(RemoteHost.shared.allow(other.identity.id, name: "Studio", by: try XCTUnwrap(mine)))
        // It is asked about as what it is.
        await other.come()
        _ = await waitUntil(timeout: 5) { RemoteHost.shared.asking != nil }
        XCTAssertEqual(RemoteHost.shared.asking?.isPhone, true)
    }

    /// The other way round it is told to connect again, and asked about once its person does.
    func testAnotherKindOfDeviceHasToConnectAgain() async throws {
        let (_, _, _, other) = try await connectRig()
        let mine = await RemoteMac.identity()
        RemoteHost.shared.allow(other.identity.id, name: "Studio", by: try XCTUnwrap(mine))
        other.kind = .phone
        await other.come(isPressed: false)
        _ = await waitUntil(timeout: 5) { other.refusal != nil }
        XCTAssertEqual(other.refusal, .notLooking)
        XCTAssertNil(RemoteHost.shared.asking)
        XCTAssertEqual(RemoteHost.shared.devices.map(\.isPhone), [false])
        await other.come()
        _ = await waitUntil(timeout: 5) { RemoteHost.shared.asking != nil }
        XCTAssertEqual(RemoteHost.shared.asking?.isPhone, true)
        XCTAssertFalse(other.isWelcome)
        RemoteHost.shared.answer(allow: false, code: try XCTUnwrap(RemoteHost.shared.asking?.code))
        XCTAssertEqual(RemoteHost.shared.devices, [])
    }

    /// It lets this Mac in at once, but this one has never seen it: that could be anyone under a known name. Both are asked.
    func testAMacOnlyTheOtherSideKnowsIsAskedAboutAgain() async throws {
        let (_, _, page, other) = try await connectRig()
        other.answer = .knows
        try pressConnect(page)
        _ = await waitUntil(timeout: 5) { self.pairingCode != nil }
        XCTAssertTrue(other.has(.askAgain))
        XCTAssertNotNil(pairingCode)
        XCTAssertEqual(RemoteMachines.shared.list, [])
    }

    /// The other way round: the Mac that comes could open this one until now, and asks for digits. If nothing comes of it, it still can.
    func testAMacThatIsAskedAboutAgainKeepsWhatItHad() async throws {
        let (_, _, page, other) = try await connectRig()
        let mine = await RemoteMac.identity()
        RemoteHost.shared.allow(other.identity.id, name: "Studio", by: try XCTUnwrap(mine))
        await other.come()
        _ = await waitUntil(timeout: 5) { other.isWelcome }
        XCTAssertNil(RemoteHost.shared.asking, "it is known")
        for isConfirmed in [false, true] {
            other.ask(.askAgain)
            _ = await waitUntil(timeout: 5) { other.hasEnded != nil }
            XCTAssertEqual(RemoteHost.shared.devices.map(\.id), [other.identity.id])
            await other.come()
            _ = await waitUntil(timeout: 5) { RemoteHost.shared.asking != nil }
            XCTAssertEqual(RemoteHost.shared.asking?.code, other.code)
            try press(page.pairingView.allowButton)
            _ = await waitUntil(timeout: 5) { RemoteHost.shared.unconfirmed != nil && other.isWelcome }
            XCTAssertEqual(page.pairingView.shown, .waits(name: "Studio", code: nil))
            if isConfirmed {
                other.answer = .knows
                other.ask(.mutual(other.about))
                _ = await waitUntil(timeout: 5) { RemoteMachines.shared.list.count == 1 }
                XCTAssertEqual(RemoteMachines.shared.list.map(\.name), ["Studio"])
            } else {
                other.ask(.forgetMe)
                _ = await waitUntil(timeout: 5) { RemoteHost.shared.unconfirmed == nil }
                XCTAssertEqual(page.problemRow?.name, "Studio stopped connecting")
                XCTAssertEqual(RemoteMachines.shared.list, [])
                await other.come()
                _ = await waitUntil(timeout: 5) { other.isWelcome }
                XCTAssertTrue(other.isWelcome, "as before, without a question")
            }
            XCTAssertNil(RemoteHost.shared.unconfirmed)
            XCTAssertEqual(RemoteHost.shared.devices.map(\.id), [other.identity.id])
        }
    }

    // MARK: Everything that goes wrong while connecting

    /// Each one says what it is and what to do, leaves nothing behind, and can be tried again.
    func testEveryTroubleWhileConnectingHasItsOwnWords() async throws {
        let (_, window, page, other) = try await connectRig()
        let dialing: [(RemoteTrouble, String, String?)] = [
            (.unreachable, "Can\u{2019}t get through to Studio", "Try Again"),
            (.nothingAnswers, "Aere isn\u{2019}t open on Studio", "Try Again"),
            (.hostNeedsUpdate, "Studio needs a newer Aere", "Try Again"),
            (.thisMacNeedsUpdate, "This Mac needs a newer Aere", "Update Aere\u{2026}"),
            (.localNetworkOff, "macOS doesn\u{2019}t let Aere look for your Macs", "Open System Settings"),
            (.offline, "This Mac is offline", "Try Again"),
        ]
        func expect(_ title: String, _ button: String?, _ what: String) async {
            _ = await waitUntil(timeout: 5) { page.problemRow?.name == title }
            XCTAssertEqual(page.problemRow?.name, title, what)
            XCTAssertEqual((page.problemRow?.controls.first as? NSButton)?.title, button, what)
            XCTAssertFalse(page.problemRow?.notes.first?.stringValue.isEmpty ?? true, what)
            XCTAssertEqual(RemoteMachines.shared.list, [], what)
            XCTAssertEqual(RemoteHost.shared.devices, [], what)
            XCTAssertEqual(page.foundRows.count, ["Try Again", "Ask Again"].contains(button) ? 0 : 1, "\(what): one row for it")
            XCTAssertEqual(((page.foundRows.first ?? page.problemRow)?.controls.first as? NSButton)?.isEnabled, true, "\(what): it can be tried again")
        }
        for (trouble, title, button) in dialing {
            other.trouble = trouble
            try pressConnect(page)
            await expect(title, button, "\(trouble)")
        }
        saveSnapshot(window: window, "connect-problem-light")
        other.trouble = nil
        let refusals: [(RemoteRefusal, String, String?)] = [
            (.notLooking, "Your Machines isn\u{2019}t open on Studio", "Try Again"),
            (.denied, "Studio said no", "Ask Again"),
            (.unanswered, "Nobody pressed Allow in time", "Ask Again"),
            (.tryLater, "Studio can\u{2019}t be asked right now", "Try Again"),
            (.hostIsOlder, "Studio needs a newer Aere", "Try Again"),
            (.deviceIsOlder, "This Mac needs a newer Aere", "Update Aere\u{2026}"),
        ]
        for (refusal, title, button) in refusals {
            other.answer = .refuses(refusal)
            try pressConnect(page)
            await expect(title, button, "\(refusal)")
        }
        // The line drops while both look at the number.
        other.answer = .asks
        try pressConnect(page)
        _ = await waitUntil(timeout: 5) { self.pairingCode != nil }
        other.wires.last?.here.cut()
        await expect("The connection to Studio dropped", "Try Again", "cut while asking")
        // And the button under the words does it all once more.
        try press(page.problemRow?.controls.first as? NSButton)
        _ = await waitUntil(timeout: 5) { self.pairingCode != nil }
        XCTAssertNotNil(pairingCode)
        XCTAssertNil(page.problemRow, "the old trouble is gone")
    }

    /// An iPhone that can't see this Mac scans its code: where this Mac is, and nothing that lets anybody in. The question is on the page.
    func testTheCodeForAnIPhone() async throws {
        func ids(in view: NSView) -> [String] { [view.accessibilityIdentifier()] + view.subviews.flatMap { ids(in: $0) } }
        let usual = ids(in: RemoteSettingsView(frame: NSRect(x: 0, y: 0, width: AereSettingsTabsView.pageWidth, height: 900)))
        XCTAssertTrue(usual.contains("aere.settings.machines.address"))
        XCTAssertFalse(usual.contains("aere.settings.machines.phone"), "not offered until the app is out")
        AereSettings.shared.defaults.set(true, forKey: RemoteShareGuide.phoneKey)
        addTeardownBlock { MainActor.assumeIsolated { AereSettings.shared.defaults.removeObject(forKey: RemoteShareGuide.phoneKey) } }
        let (_, window, page, other) = try await connectRig()
        RemoteDirectCenter.portOverride = 47_371
        RemoteMac.tailscaleOverride = false
        try press(driver.findView(identifier: "aere.settings.machines.phone", in: window) as? NSButton, "Connect an iPhone")
        let guide = try XCTUnwrap(RemotePhoneGuide.shown), sheet = try XCTUnwrap(guide.view.window)
        _ = await waitUntil(timeout: 5) { guide.invite != nil }
        XCTAssertNotNil(driver.findView(identifier: "aere.guide.phone.tailscale", in: sheet), "it says that Tailscale is off here")
        saveSnapshot(window: sheet, "connect-iphone-light")
        RemoteMac.tailscaleOverride = true
        _ = await waitUntil(timeout: 6) { guide.invite?.route.addresses.contains("100.64.0.1") == true }
        XCTAssertNil(driver.findView(identifier: "aere.guide.phone.tailscale", in: sheet))
        let qr = try XCTUnwrap(driver.findView(identifier: "aere.guide.phone.qr", in: sheet) as? RemoteGuideQR)
        let invite = try XCTUnwrap(RemoteDirectInvite.read(try XCTUnwrap(qr.link))).get(), identity = await RemoteMac.identity()
        XCTAssertEqual(invite.sign, identity.map { RemoteDirect.sign(of: $0.id) })
        XCTAssertEqual(invite.route.port, 47_371)
        XCTAssertTrue(invite.route.addresses.contains("100.64.0.1"))
        XCTAssertEqual(RemoteHost.shared.devices, [], "showing it lets nobody in")
        await other.come()
        _ = await waitUntil(timeout: 5) { RemoteHost.shared.asking != nil && RemotePhoneGuide.shown == nil }
        XCTAssertNotNil(RemoteHost.shared.asking)
        XCTAssertNil(RemotePhoneGuide.shown, "the number is on the page underneath")
        _ = page
    }

    func testDontAllowHereTellsTheOtherMac() async throws {
        let (_, _, page, other) = try await connectRig()
        await other.come()
        _ = await waitUntil(timeout: 5) { RemoteHost.shared.asking != nil }
        try press(page.pairingView.denyButton)
        _ = await waitUntil(timeout: 5) { other.refusal != nil }
        XCTAssertEqual(other.refusal, .denied)
        XCTAssertEqual(RemoteHost.shared.devices, [])
        XCTAssertNil(page.problemRow, "whoever pressed it knows")
        // Asking again at once is put off, so that nobody is asked over and over.
        await other.come()
        _ = await waitUntil(timeout: 5) { other.refusal != nil }
        XCTAssertEqual(other.refusal, .tryLater)
    }

    /// Don't Allow counts for one that was allowed before too. No answer changes nothing.
    func testDontAllowEndsWhatWasAllowedBefore() async throws {
        let (_, _, page, other) = try await connectRig()
        let mine = await RemoteMac.identity()
        RemoteHost.shared.allow(other.identity.id, name: "Studio", by: try XCTUnwrap(mine))
        await other.come()
        _ = await waitUntil(timeout: 5) { other.isWelcome }
        for isAnswered in [false, true] {
            RemoteHost.answerTimeout = isAnswered ? 300 : 0.5
            other.ask(.askAgain)
            _ = await waitUntil(timeout: 5) { other.hasEnded != nil }
            await other.come()
            _ = await waitUntil(timeout: 5) { RemoteHost.shared.asking != nil }
            if isAnswered { try press(page.pairingView.denyButton) }
            _ = await waitUntil(timeout: 5) { other.refusal != nil }
            XCTAssertEqual(other.refusal, isAnswered ? .denied : .unanswered)
            XCTAssertEqual(RemoteHost.shared.devices.map(\.id), isAnswered ? [] : [other.identity.id])
            guard !isAnswered else { break }
            await other.come(isPressed: false)
            _ = await waitUntil(timeout: 5) { other.isWelcome }
            XCTAssertTrue(other.isWelcome, "as before")
        }
    }

    /// This Mac opens it, and it isn't allowed here: its row says so, and one Connect makes it both ways again.
    func testAMacThatCantOpenThisOneIsShownAsOneWay() async throws {
        let (_, window, page, other) = try await connectRig()
        let (machine, link) = try await connected(page, other)
        XCTAssertFalse(RemoteSettingsView.isOneWay(machine))
        RemoteHost.shared.remove(other.identity.id)
        _ = await waitUntil(timeout: 5) { page.foundRows.count == 1 }
        XCTAssertTrue(link.isOn, "this Mac opens it as before")
        XCTAssertEqual(page.machineRows.map { $0.notes.first?.stringValue }, ["Connected one way. It can\u{2019}t open this Mac. 1 project"])
        XCTAssertEqual(page.foundRows.map { $0.notes.first?.stringValue }, ["Opens only one way. Connect opens both."])
        saveSnapshot(window: window, "connect-one-way-light")
        var changed = machine
        changed.direct = nil
        XCTAssertTrue(RemoteSettingsView.isOneWay(changed), "one that was added by its SSH address too")
        changed.isLinux = true
        XCTAssertFalse(RemoteSettingsView.isOneWay(changed), "Linux never opens a Mac")

        _ = try await connected(page, other)
        _ = await waitUntil(timeout: 5) { page.foundRows.isEmpty }
        XCTAssertEqual(page.machineRows.map { $0.notes.first?.stringValue }, ["Connected. 1 project"])
        XCTAssertEqual(page.foundRows.count, 0)
        XCTAssertEqual(RemoteHost.shared.devices.map(\.id), [other.identity.id])
    }

    /// Its person pressed Connect, and it ended before the question was up here. By itself it comes in as before; the next press asks.
    func testAConnectThatEndsEarlyLeavesAKnownMacAsItWas() async throws {
        let (_, _, _, other) = try await connectRig()
        let mine = await RemoteMac.identity()
        RemoteHost.shared.allow(other.identity.id, name: "Studio", by: try XCTUnwrap(mine))
        await other.come()
        _ = await waitUntil(timeout: 5) { other.isWelcome }
        other.ask(.askAgain)
        _ = await waitUntil(timeout: 5) { other.hasEnded != nil }
        // On a line of its own, and on the one of the press, which is still open.
        for isNew in [false, true] {
            if isNew { await other.come(isPressed: false) } else { other.comeOnTheSameLine() }
            _ = await waitUntil(timeout: 5) { other.isWelcome || other.refusal != nil }
            XCTAssertTrue(other.isWelcome, isNew ? "a new line" : "the same line")
            XCTAssertNil(RemoteHost.shared.asking)
        }
        await other.come()
        _ = await waitUntil(timeout: 5) { RemoteHost.shared.asking != nil }
        XCTAssertEqual(RemoteHost.shared.asking?.code, other.code)
    }

    /// Nobody is at the other Mac, or at this one.
    func testAnUnansweredQuestionEndsByItself() async throws {
        let (_, _, page, other) = try await connectRig()
        RemoteHost.answerTimeout = 0.5
        await other.come()
        _ = await waitUntil(timeout: 5) { other.refusal != nil }
        XCTAssertEqual(other.refusal, .unanswered)
        XCTAssertNil(RemoteHost.shared.asking)
        _ = page
    }

    /// It was removed here while it was away, and comes back by itself: that is no reason to ask the person who just removed it.
    func testAMacThatWasRemovedDoesntAskByItself() async throws {
        let (_, _, page, other) = try await connectRig()
        XCTAssertTrue(page.isLooking)
        await other.come(isPressed: false)
        _ = await waitUntil(timeout: 5) { other.refusal != nil }
        XCTAssertEqual(other.refusal, .notLooking)
        XCTAssertNil(RemoteHost.shared.asking)
        await other.come()
        _ = await waitUntil(timeout: 5) { RemoteHost.shared.asking != nil }
        XCTAssertNotNil(RemoteHost.shared.asking, "but its person can ask")
    }

    /// Without the page open nobody is asked, and a stranger learns nothing.
    func testNobodyIsAskedWhileThePageIsClosed() async throws {
        autoreleasepool { _ = RemoteSettingsView(frame: .zero) }  // one that never came on screen counts for nothing
        let (_, window, page, other) = try await connectRig()
        XCTAssertTrue(RemoteNearbyFinder.shared.isOn)
        window.contentView = nil
        XCTAssertFalse(page.isLooking)
        XCTAssertFalse(RemoteNearbyFinder.shared.isOn, "nor does this Mac go on looking")
        XCTAssertFalse(RemoteDirectCenter.shared.isLooking)
        await other.come()
        _ = await waitUntil(timeout: 5) { other.refusal != nil }
        XCTAssertEqual(other.refusal, .notLooking)
        XCTAssertNil(RemoteHost.shared.asking)
        window.contentView = page
        _ = await waitUntil(timeout: 5) { RemoteDirectCenter.shared.isLooking }
        // It is closed while the question is on it: the question moves to the window.
        await other.come()
        _ = await waitUntil(timeout: 5) { RemoteHost.shared.asking != nil }
        XCTAssertNil(RemoteHost.shared.shownCard)
        window.contentView = nil
        _ = await waitUntil(timeout: 5) { RemoteHost.shared.shownCard != nil }
        XCTAssertNotNil(RemoteHost.shared.shownCard)
    }

    /// Over Tailscale, from another Mac of the same person: the question comes up in the window, without the page.
    func testAnOwnMacOnTailscaleIsAskedAboutWithoutThePage() async throws {
        let (controller, window, page, other) = try await connectRig()
        window.contentView = nil
        XCTAssertFalse(RemoteDirectCenter.shared.isLooking)
        // One that was removed here comes back by itself: still nobody is asked.
        await other.come(isPressed: false, isOwn: true)
        _ = await waitUntil(timeout: 5) { other.refusal != nil }
        XCTAssertEqual(other.refusal, .notLooking)
        XCTAssertNil(RemoteHost.shared.asking)

        await other.come(isOwn: true)
        _ = await waitUntil(timeout: 5) { RemoteHost.shared.shownCard != nil && other.code != nil }
        let card = try XCTUnwrap(RemoteHost.shared.shownCard)
        XCTAssertEqual(card.code, other.code, "both show the same number")
        XCTAssertTrue(card.window === controller.window)
        XCTAssertEqual(RemoteHost.shared.asking?.unaskedFrom, "sams-studio", "it says where it comes from, as Tailscale knows it")
        XCTAssertEqual(RemoteHost.shared.devices, [], "nothing is open before Allow")
        saveSnapshot(window: try XCTUnwrap(controller.window), "connect-card-without-page")
        card.onAnswer?(true)
        _ = await waitUntil(timeout: 5) { other.isWelcome }
        XCTAssertTrue(other.isWelcome)
        XCTAssertEqual(RemoteHost.shared.devices.map(\.isUnconfirmed), [true], "the other person has to say yes too")
        XCTAssertEqual(RemoteMachines.shared.list, [])
        other.answer = .knows
        other.ask(.mutual(other.about))
        _ = await waitUntil(timeout: 5) { RemoteMachines.shared.list.count == 1 }
        XCTAssertEqual(RemoteMachines.shared.list.map(\.name), ["Studio"])
        _ = page
    }

    /// The pause after Don't Allow holds without the page too, and so does the limit on tries.
    func testAnOwnMacCantAskOverAndOverWithoutThePage() async throws {
        let (_, window, page, other) = try await connectRig()
        window.contentView = nil
        await other.come(isOwn: true)
        _ = await waitUntil(timeout: 5) { RemoteHost.shared.shownCard != nil }
        try XCTUnwrap(RemoteHost.shared.shownCard).onAnswer?(false)
        _ = await waitUntil(timeout: 5) { other.refusal != nil }
        XCTAssertEqual(other.refusal, .denied)
        XCTAssertNil(RemoteHost.shared.shownCard)
        for _ in 0..<RemoteHost.maxTries {
            await other.come(isOwn: true)
            _ = await waitUntil(timeout: 5) { other.refusal != nil }
            XCTAssertEqual(other.refusal, .tryLater)
            XCTAssertNil(RemoteHost.shared.asking)
        }
        XCTAssertEqual(other.numbersSeen, RemoteHost.maxTries, "the last one wasn't even told the bytes")
        _ = page
    }

    /// Something on another machine that asks and hangs up, or that nobody answers, can't go on for ever: then the page has to be open.
    func testAfterThreeQuestionsWithoutAYesThePageIsNeeded() async throws {
        let (_, window, page, other) = try await connectRig()
        window.contentView = nil
        RemoteHost.coolDown = 0
        RemoteHost.triesTime = 0
        for n in 0..<RemoteHost.maxUnaskedNos {
            await other.come(isOwn: true)
            _ = await waitUntil(timeout: 5) { RemoteHost.shared.shownCard != nil && other.code != nil }
            XCTAssertNotNil(RemoteHost.shared.shownCard, "question \(n + 1)")
            if n == 0 { RemoteHost.shared.shownCard?.onAnswer?(false) } else { other.wires.last?.here.cut() }
            _ = await waitUntil(timeout: 5) { RemoteHost.shared.asking == nil }
            XCTAssertNil(RemoteHost.shared.shownCard)
        }
        await other.come(isOwn: true)
        _ = await waitUntil(timeout: 5) { other.refusal != nil }
        XCTAssertEqual(other.refusal, .notLooking)
        XCTAssertNil(RemoteHost.shared.asking)
        window.contentView = page
        _ = await waitUntil(timeout: 5) { RemoteDirectCenter.shared.isLooking }
        await other.come()
        _ = await waitUntil(timeout: 5) { RemoteHost.shared.asking != nil }
        XCTAssertNotNil(RemoteHost.shared.asking, "with the page open it can be connected")
        XCTAssertNil(RemoteHost.shared.asking?.unaskedFrom)
    }

    /// Who it is, is said to the person's own machines and to nobody else.
    func testOnlyAnOwnMacHearsTheNameWithoutThePage() async throws {
        let (_, window, page, _) = try await connectRig()
        window.contentView = nil
        for isOwn in [false, true] {
            let (there, here) = TestWire.pair()
            let line = RemoteDirectLine(.dials, socket: there)
            var said: [RemoteDirectWord] = []
            line.onWord = { said.append($0) }
            let theirs = RemoteDirectCenter.shared.take(here)
            theirs.ownMachine = isOwn ? "sams-studio" : nil
            theirs.start()
            line.start()
            _ = await waitUntil(timeout: 5) { line.isOpen }
            line.say(.whoAreYou)
            _ = await waitUntil(timeout: 5) { !said.isEmpty }
            guard case .me(let nearby)? = said.first else { return XCTFail("no answer") }
            XCTAssertEqual(nearby?.name, isOwn ? RemoteMac.name : nil)
            line.close()
        }
        _ = page
    }

    /// Tailscale knows the Mac and Aere doesn't answer there: it has its picture and a Connect all the same, which says what is missing and
    /// goes on by itself.
    func testConnectWaitsForAereToBeOpenedThere() async throws {
        let (_, window, page, other) = try await connectRig()
        func silent(_ name: String, _ number: String) -> RemoteNearbyFinder.Found {
            .init(name: name, kind: RemoteMachineKind(named: name), sign: nil, route: .init(addresses: [number], port: 47_370), isOverTailscale: true)
        }
        let mini = silent("Sam\u{2019}s Mac Mini", "100.64.0.7"), book = silent("Sam\u{2019}s MacBook Air", "100.64.0.8")
        RemoteNearbyFinder.shared.show([mini, book])
        XCTAssertEqual(page.foundRows.map(\.name), [mini.name, book.name])
        XCTAssertEqual(page.foundRows.map { $0.controls.count }, [1, 1], "each can be connected")
        XCTAssertEqual(mini.kind, .macMini)
        XCTAssertFalse(page.lookingRow.isHidden)
        XCTAssertEqual(page.lookingRow.notes.first?.stringValue, "", "what to do is said once")
        saveSnapshot(window: window, "connect-silent-light")

        try pressConnect(page)
        XCTAssertEqual(page.pairingView.shown, .opens(name: mini.name))
        XCTAssertEqual(other.dials, 0)
        XCTAssertEqual(page.foundRows.map { ($0.controls.first as? NSButton)?.isEnabled }, [false, true], "the other one can be connected instead")
        saveSnapshot(window: window, "connect-opens-light")
        window.appearance = NSAppearance(named: .darkAqua)
        saveSnapshot(window: window, "connect-opens-dark")
        try press(page.pairingView.cancelButton)
        XCTAssertEqual(RemotePairing.shared.state, .idle)

        // Another one that comes up is not the one that was pressed.
        try pressConnect(page)
        RemoteNearbyFinder.shared.show([other.found, mini, book])
        XCTAssertEqual(page.pairingView.shown, .opens(name: mini.name))
        var ready = other.found
        ready.name = mini.name
        ready.route = RemoteDirectRoute(addresses: mini.route.addresses, port: 47_371)
        RemoteNearbyFinder.shared.show([ready, book])
        _ = await waitUntil(timeout: 5) { self.pairingCode != nil }
        XCTAssertEqual(pairingCode, other.code, "it went on by itself")
        try press(page.pairingView.denyButton)

        // The other Mac's person was faster: its question goes first.
        RemoteNearbyFinder.shared.show([mini])
        try pressConnect(page)
        await other.come()
        _ = await waitUntil(timeout: 5) { RemoteHost.shared.asking != nil && other.code != nil }
        XCTAssertNotNil(RemoteHost.shared.asking)
        XCTAssertEqual(RemotePairing.shared.state, .idle)
        RemoteHost.shared.answer(allow: false, code: try XCTUnwrap(other.code))

        // Closing the page ends the waiting.
        try pressConnect(page)
        XCTAssertEqual(page.pairingView.shown, .opens(name: mini.name))
        window.contentView = nil
        XCTAssertEqual(RemotePairing.shared.state, .idle)
    }

    /// A port scanner, or something broken: lines that say nothing hold no place for long, and there is room for few.
    func testStrangersAreLetGo() async throws {
        _ = try await connectRig()
        RemoteDirectCenter.strangerTime = 0.3
        let wires = (0..<4).map { _ in TestWire.pair() }
        for wire in wires { RemoteDirectCenter.shared.take(wire.1).start() }
        XCTAssertEqual(RemoteDirectCenter.shared.lines.count, 4)
        wires[0].0.send(Data("GET / HTTP/1.1\r\n\r\n".utf8) + Data(repeating: 65, count: 200))
        _ = await waitUntil(timeout: 3) { RemoteDirectCenter.shared.lines.isEmpty }
        XCTAssertEqual(RemoteDirectCenter.shared.lines.count, 0)
    }

    /// Those that keep still are the ones that go when it gets full, never the Mac somebody is looking at.
    func testSilentLinesKeepNobodyOut() async throws {
        let (_, _, _, other) = try await connectRig()
        func silent() -> TestWire {
            let (there, here) = TestWire.pair()
            RemoteDirectCenter.shared.take(here).start()
            return there
        }
        let first = (0..<RemoteDirectCenter.maxStrangers).map { _ in silent() }
        XCTAssertEqual(RemoteDirectCenter.shared.lines.count, RemoteDirectCenter.maxStrangers)
        await other.come()
        _ = await waitUntil(timeout: 5) { RemoteHost.shared.asking != nil && first[0].isClosed }
        XCTAssertNotNil(RemoteHost.shared.asking, "there is room for one that says who it is")
        XCTAssertTrue(first[0].isClosed)
        XCTAssertFalse(first[1].isClosed)
        let more = (0..<RemoteDirectCenter.maxStrangers + 1).map { _ in silent() }
        _ = await waitUntil(timeout: 5) { more[0].isClosed }
        XCTAssertEqual(RemoteDirectCenter.shared.lines.count, RemoteDirectCenter.maxStrangers + 1)
        XCTAssertNotNil(RemoteHost.shared.asking)
        XCTAssertNil(other.refusal)
    }

    /// Each answer costs a signature.
    func testAStrangerMayAskOnlySoMuch() async throws {
        _ = try await connectRig()
        let (there, here) = TestWire.pair()
        let line = RemoteDirectLine(.dials, socket: there)
        var answers = 0
        line.onWord = { _ in answers += 1 }
        RemoteDirectCenter.shared.take(here).start()
        line.start()
        _ = await waitUntil(timeout: 5) { line.isOpen }
        for _ in 0..<RemoteDirectCenter.maxStrangerAsks { line.say(.areYou(sign: "x")) }
        _ = await waitUntil(timeout: 5) { answers == RemoteDirectCenter.maxStrangerAsks }
        XCTAssertEqual(answers, RemoteDirectCenter.maxStrangerAsks)
        XCTAssertEqual(RemoteDirectCenter.shared.lines.count, 1)
        line.say(.areYou(sign: "x"))
        _ = await waitUntil(timeout: 5) { there.isClosed }
        XCTAssertEqual(RemoteDirectCenter.shared.lines.count, 0)
        XCTAssertEqual(answers, RemoteDirectCenter.maxStrangerAsks)
    }

    /// A machine in between knows the number before anybody is asked. It can't begin over and over until it is the one the other Mac shows.
    func testTheNumberCantBeTriedOut() async throws {
        let (_, _, _, other) = try await connectRig()
        other.leavesAtTheNumber = true
        for n in 1...RemoteHost.maxTries {
            // On new lines and on the one that is there.
            if n % 2 == 1 { await other.come() } else { other.comeOnTheSameLine() }
            _ = await waitUntil(timeout: 5) { other.numbersSeen == n }
            XCTAssertEqual(other.numbersSeen, n)
            XCTAssertNil(RemoteHost.shared.asking)
        }
        // Not with another key either, nor by going on properly now.
        let another = ConnectingMac()
        for mac in [other, another] {
            mac.leavesAtTheNumber = false
            await mac.come()
            _ = await waitUntil(timeout: 5) { mac.refusal != nil }
            XCTAssertEqual(mac.refusal, .tryLater)
            XCTAssertNil(RemoteHost.shared.asking)
        }
        XCTAssertEqual(other.numbersSeen, RemoteHost.maxTries, "it isn't told the bytes any more")
        XCTAssertEqual(another.numbersSeen, 0)
        // A Mac that is allowed here comes in all the same.
        let known = ConnectingMac(), mine = await RemoteMac.identity()
        RemoteHost.shared.allow(known.identity.id, name: known.name, by: try XCTUnwrap(mine))
        await known.come(isPressed: false)
        _ = await waitUntil(timeout: 5) { known.isWelcome }
        XCTAssertTrue(known.isWelcome)
        // And after a while the person can be asked again.
        RemoteHost.triesTime = 0
        await another.come()
        _ = await waitUntil(timeout: 5) { RemoteHost.shared.asking != nil }
        XCTAssertNotNil(RemoteHost.shared.asking)
    }

    /// A Mac that is known isn't counted. So once it isn't any more, nobody is asked about the number it has.
    func testAMacThatIsRemovedWithTheNumberInHandIsNotAskedAbout() async throws {
        let (_, _, _, other) = try await connectRig()
        let mine = await RemoteMac.identity()
        RemoteHost.shared.allow(other.identity.id, name: other.name, by: try XCTUnwrap(mine))
        other.holdsItsProof = true
        await other.come()
        _ = await waitUntil(timeout: 5) { other.numbersSeen == 1 }
        XCTAssertEqual(other.numbersSeen, 1)
        RemoteHost.shared.remove(other.identity.id)
        other.prove()
        _ = await waitUntil(timeout: 5) { other.refusal != nil }
        XCTAssertEqual(other.refusal, .notLooking)
        XCTAssertNil(RemoteHost.shared.asking)
        // The next one is.
        other.holdsItsProof = false
        await other.come()
        _ = await waitUntil(timeout: 5) { RemoteHost.shared.asking != nil }
        XCTAssertNotNil(RemoteHost.shared.asking)
    }

    // MARK: Once they are connected

    /// The line drops with a press on its way: it is connected again, and the project is made once.
    func testALineThatDropsComesBackAndNothingIsDoneTwice() async throws {
        let (controller, _, page, other) = try await connectRig()
        let (machine, link) = try await connected(page, other)
        other.dropsBeforeAnswering = true
        var said: String??
        controller.makeRemoteProject(ProjectSheetResult(name: "Greenhouse", icon: .stamp(.leaf, .moss), folders: [], coordinator: .claude, machine: machine.id, remoteFolder: "/Users/me/code/garden")) { said = $0 }
        _ = await waitUntil(timeout: 5) { !link.isOn }
        XCTAssertEqual(link.state, .trouble(.lost))
        _ = await waitUntil(timeout: 10) { said != nil && link.isOn }
        XCTAssertEqual(said, .some(nil), "it worked, and says so")
        XCTAssertEqual(other.projects.filter { $0.name == "Greenhouse" }.count, 1)
        _ = await waitUntil(timeout: 5) { controller.isShowingRemoteProject }
        XCTAssertTrue(controller.isShowingRemoteProject, "the new project opens")
        XCTAssertEqual(other.dials, 2)
    }

    /// A byte that was changed on the way ends the line; it isn't taken for something that Mac said.
    func testASpoiledLineEndsAndComesBack() async throws {
        let (_, _, page, other) = try await connectRig()
        let (_, link) = try await connected(page, other)
        other.projects = []
        other.wires.last?.here.spoils = true
        other.sayProjects()
        _ = await waitUntil(timeout: 5) { !link.isOn }
        XCTAssertEqual(link.shownProjects.map(\.name), ["Garden"], "what was shown stays")
        _ = await waitUntil(timeout: 10) { link.isOn && link.projects?.isEmpty == true }
        XCTAssertTrue(link.isOn)
    }

    /// The other Mac falls asleep without a word, and wakes up.
    func testAMacThatFallsSilentIsNoticedOnAnotherNetworkAndComesBackByItself() async throws {
        let (_, _, page, other) = try await connectRig()
        let (machine, link) = try await connected(page, other)
        RemoteMachines.shared.networkChanged(to: .init(isThere: true, ways: ["en0"]))
        let wire = try XCTUnwrap(other.wires.last)
        (wire.here.isSilent, wire.there.isSilent) = (true, true)
        other.trouble = .unreachable
        RemoteMachines.shared.networkChanged(to: .init(isThere: true, ways: ["en1"]))
        _ = await waitUntil(timeout: 12) { !link.isOn }
        XCTAssertFalse(link.isOn, "known within seconds")
        _ = await waitUntil(timeout: 8) { link.state == .trouble(.unreachable) }
        XCTAssertEqual(link.state, .trouble(.unreachable))
        XCTAssertFalse(RemoteSettingsView.status(machine).hasPrefix("Connected"))
        // It wakes up and comes here: this Mac doesn't wait for its own next try.
        other.trouble = nil
        await other.come()
        _ = await waitUntil(timeout: 5) { link.isOn }
        XCTAssertTrue(link.isOn)
    }

    /// Taken off here, it is off there too, and can't come back in.
    func testRemovingAMacEndsBothWays() async throws {
        let (controller, _, page, other) = try await connectRig()
        let (machine, _) = try await connected(page, other)
        other.comeOnTheSameLine()
        _ = await waitUntil(timeout: 5) { other.isInTheApp }
        RemoteMachines.shared.remove(machine.id)
        _ = await waitUntil(timeout: 5) { other.has(.forgetMe) && other.hasEnded != nil }
        XCTAssertTrue(other.has(.forgetMe))
        XCTAssertEqual(other.hasEnded, .removed)
        XCTAssertEqual(RemoteHost.shared.devices, [])
        XCTAssertEqual(controller.rootView.sidebar.projectSection.machineViews.count, 0)
        XCTAssertEqual(page.foundRows.map(\.name), ["Studio"], "and can be connected again")
    }

    func testBeingRemovedOnTheOtherMacIsSaid() async throws {
        let (_, _, page, other) = try await connectRig()
        let (machine, link) = try await connected(page, other)
        other.say(.ended(.removed))
        _ = await waitUntil(timeout: 5) { link.state == .trouble(.removed) }
        XCTAssertEqual(link.state, .trouble(.removed))
        XCTAssertTrue(RemoteSettingsView.status(machine).contains("Studio removed this Mac"))
        let dials = other.dials
        _ = await waitUntil(timeout: 3) { other.dials != dials }
        XCTAssertEqual(other.dials, dials, "a no is a no: it isn't asked again and again")
        // Connect is there again, and what was made here for that Mac goes on, its name too.
        RemoteMachines.shared.update(machine.id) { $0.name = "Big one"; $0.isRenamed = true }
        XCTAssertEqual(page.foundRows.map(\.name), ["Studio"])
        other.answer = .asks
        let (again, _) = try await connected(page, other)
        XCTAssertNotEqual(again.id, machine.id)
        XCTAssertEqual(RemoteMachines.shared.successors[machine.id], again.id)
        XCTAssertEqual(RemoteMachines.shared.list.map(\.name), ["Big one"])
        XCTAssertEqual(page.foundRows.count, 0)
    }

    /// Another Mac got its address, or somebody poses as it.
    func testAnotherMacUnderItsAddressGetsNothing() async throws {
        let (_, _, page, other) = try await connectRig()
        let (machine, link) = try await connected(page, other)
        let stranger = ConnectingMac()
        stranger.name = "Neighbour"
        stranger.answer = .knows
        RemoteDialer.override = { _, _ in await stranger.dialed() }
        other.wires.last?.here.cut()
        _ = await waitUntil(timeout: 8) { link.state == .trouble(.otherMachine(name: "Neighbour")) }
        XCTAssertEqual(link.state, .trouble(.otherMachine(name: "Neighbour")))
        XCTAssertEqual(stranger.requests, [])
        XCTAssertTrue(RemoteSettingsView.status(machine).contains("Another Mac answers there"))
    }

    // MARK: Projects and chats there

    func testANewProjectOnTheOtherMacWithOneOfItsFolders() async throws {
        let (controller, _, page, other) = try await connectRig()
        let (machine, link) = try await connected(page, other)
        let window = try XCTUnwrap(controller.window)
        controller.newProject()
        try XCTUnwrap(BrowserWindowController.lastProjectSheet).begin(in: window) { _ in }
        let sheet = try XCTUnwrap(window.attachedSheet), view = try XCTUnwrap(sheet.contentView as? ProjectSheetView)
        XCTAssertEqual(view.placeTiles.map(\.place.name), ["Mac mini", "Studio"])
        XCTAssertTrue(view.placeTiles[0].isChosen, "this Mac, until something else is picked")
        sheet.appearance = NSAppearance(named: .aqua)
        saveSnapshot(window: sheet, "connect-project-here-light")
        view.placeTiles[1].onPick?()
        let choice = try XCTUnwrap(view.remoteChoice)
        _ = await waitUntil(timeout: 5) { choice.rows.count == 1 }
        XCTAssertEqual(choice.rows.map(\.folder.name), ["aere"], "what was used there last")
        let fits = { abs(sheet.frame.height - view.fittingSize(width: view.bounds.width).height) < 1 }
        _ = await waitUntil(timeout: 2) { fits() }
        XCTAssertTrue(fits(), "no empty strip below the buttons, also when the folders come while it changes its height")

        // All its folders, one level at a time.
        try press(choice.otherButton)
        _ = await waitUntil(timeout: 5) { RemoteFolderSheet.shown?.rows.count == 2 }
        let folders = try XCTUnwrap(RemoteFolderSheet.shown)
        XCTAssertFalse(folders.useButton.isEnabled, "not the whole home folder by accident")
        folders.rows[0].onOpen?()
        _ = await waitUntil(timeout: 5) { folders.rows.map(\.folder.name) == ["aere", "garden"] }
        folders.rows[1].onPick?()
        XCTAssertEqual(folders.useButton.title, "Use \u{201C}garden\u{201D}")
        if let panel = folders.window {
            panel.appearance = NSAppearance(named: .aqua)
            saveSnapshot(window: panel, "connect-folders-light")
        }
        // The line drops under it: it says so, and goes on where it was.
        other.wires.last?.here.cut()
        _ = await waitUntil(timeout: 5) { !link.isOn }
        folders.open("/Users/me/code/garden")
        XCTAssertNotNil(folders.looker.problem)
        _ = await waitUntil(timeout: 10) { folders.looker.problem == nil && folders.looker.folders?.path == "/Users/me/code/garden" }
        XCTAssertNil(folders.looker.problem)
        XCTAssertEqual(folders.useButton.title, "Use \u{201C}garden\u{201D}", "the open one, without picking anything in it")
        try press(folders.useButton)
        _ = await waitUntil(timeout: 5) { view.value.remoteFolder != nil }
        XCTAssertEqual(view.value.remoteFolder, "/Users/me/code/garden")
        XCTAssertEqual(view.value.name, "garden")
        saveSnapshot(window: sheet, "connect-project-there-light")

        // That Mac says no: the sheet stays with its words.
        other.refusesProjects = "garden is a project already."
        try press(view.createButton)
        _ = await waitUntil(timeout: 5) { !view.isMaking }
        XCTAssertEqual((driver.findView(identifier: "aere.projectSheet.problem", in: sheet) as? NSTextField)?.stringValue, "garden is a project already.")
        XCTAssertNotNil(window.attachedSheet)
        other.refusesProjects = nil
        try press(view.createButton)
        _ = await waitUntil(timeout: 5) { window.attachedSheet == nil && controller.isShowingRemoteProject }
        XCTAssertTrue(controller.isShowingRemoteProject)
        XCTAssertEqual(controller.remote.open?.machine, machine.id)
        XCTAssertEqual(other.projects.map(\.name), ["Garden", "garden"])
        await paneSnapshot(window, "connect-remote-project-light")
    }

    /// The machine that was picked goes away while the sheet is open.
    func testTheNewProjectSheetFollowsTheOtherMac() async throws {
        let (controller, _, page, other) = try await connectRig()
        let (machine, link) = try await connected(page, other)
        let window = try XCTUnwrap(controller.window)
        controller.newProject(on: machine.id)
        try XCTUnwrap(BrowserWindowController.lastProjectSheet).begin(in: window) { _ in }
        let view = try XCTUnwrap(window.attachedSheet?.contentView as? ProjectSheetView)
        XCTAssertEqual(view.value.machine, machine.id)
        view.setName("Garden plan")
        XCTAssertTrue(view.createButton.isEnabled, "a folder is optional on a Mac")
        other.trouble = .unreachable
        other.wires.last?.here.cut()
        _ = await waitUntil(timeout: 5) { !view.createButton.isEnabled }
        XCTAssertFalse(view.createButton.isEnabled)
        XCTAssertFalse(link.isOn)
        other.trouble = nil
        await other.come()
        _ = await waitUntil(timeout: 8) { view.createButton.isEnabled }
        XCTAssertTrue(view.createButton.isEnabled, "and is back by itself")
        RemoteMachines.shared.remove(machine.id)
        _ = await waitUntil(timeout: 5) { view.value.machine == nil }
        XCTAssertNil(view.value.machine, "removed meanwhile: it would be made here")
        view.onCancel?()
    }

    func testANewChatOnTheOtherMac() async throws {
        let (controller, _, page, other) = try await connectRig()
        let (machine, _) = try await connected(page, other)
        let window = try XCTUnwrap(controller.window)
        XCTAssertEqual(controller.machinePlusMenu(machine.id).items.map(\.title), ["New Chat", "New Project\u{2026}"])
        MachineFolds.set(machine.id, folded: true)
        controller.newRemoteChat(on: machine.id)
        XCTAssertFalse(MachineFolds.contains(machine.id), "it is to be seen")
        XCTAssertTrue(controller.isShowingRemoteProject)
        window.layoutIfNeeded()
        await paneSnapshot(window, "connect-remote-chat-new-light")
        let chat = controller.remotePage.coordinator
        window.makeFirstResponder(chat.composerCard.textView)
        driver.typeKeys("Plan the beds", in: window)
        chat.composerCard.sendButton.performClick(nil)
        func news() -> [String] { other.requests.compactMap { if case .newChat(_, _, _, _, let text, _, _, _) = $0 { text } else { nil } } }
        _ = await waitUntil(timeout: 5) { !news().isEmpty }
        XCTAssertEqual(news(), ["Plan the beds"], "it starts with its first message, once")
        _ = await waitUntil(timeout: 5) { RemoteMachines.shared.link(machine.id)?.chatList?.count == 1 }
        window.layoutIfNeeded()
        XCTAssertNotNil(driver.findView(identifier: "aere.agents.machine.0.chat.0", in: window), "and is in the sidebar under that Mac")
        XCTAssertEqual(chat.composerCard.textView.string, "")
    }

    /// The other way round: that Mac looks through this one's folders, makes a project in one and starts a chat.
    func testTheOtherMacStartsProjectsAndChatsHere() async throws {
        let (controller, _, page, other) = try await connectRig()
        _ = try await connected(page, other)
        let home = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("aere-connect-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: home.appendingPathComponent("code/fern"), withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: home) }
        RemoteHostProjects.homeOverride = home.path
        other.comeOnTheSameLine()
        _ = await waitUntil(timeout: 5) { other.isInTheApp }
        func folders(_ id: String) -> RemoteFolders? { other.events.lazy.compactMap { if case .folders(id, let folders) = $0 { folders } else { nil } }.first }
        func done(_ id: String) -> String?? { other.events.lazy.compactMap { if case .done(id, let problem) = $0 { problem as String?? } else { nil } }.first }
        other.ask(.folders(id: "home", path: nil))
        other.ask(.folders(id: "code", path: "~/code"))
        other.ask(.folders(id: "gone", path: "~/nothing"))
        _ = await waitUntil(timeout: 5) { folders("home") != nil && folders("code") != nil && folders("gone") != nil }
        XCTAssertEqual(folders("home")?.folders.map(\.name), ["code"])
        XCTAssertEqual(folders("code")?.folders.map(\.path), [home.path + "/code/fern"])
        XCTAssertNotNil(folders("gone")?.problem)

        other.ask(.project(id: "p1", .add(folder: home.path + "/code/fern", name: "Ferns", agent: "claude", icon: nil)))
        // Sent again, as after a line that dropped.
        other.ask(.project(id: "p1", .add(folder: home.path + "/code/fern", name: "Ferns", agent: "claude", icon: nil)))
        other.ask(.project(id: "p2", .add(folder: home.path + "/code/fern", name: "Ferns too", agent: nil, icon: nil)))
        other.ask(.project(id: "p3", .add(folder: "", name: "No folder", agent: nil, icon: nil)))
        _ = await waitUntil(timeout: 10) { done("p1") != nil && done("p2") != nil && done("p3") != nil }
        XCTAssertEqual(done("p1"), .some(nil))
        XCTAssertEqual(done("p2"), .some("That folder is a project already: Ferns."))
        XCTAssertEqual(done("p3"), .some(nil), "a folder is optional")
        XCTAssertEqual(AereProjects.allOpen().filter { $0.name == "Ferns" }.count, 1)
        XCTAssertFalse(controller.showsProjectPage && AereProjects.project(controller.currentSpace.id)?.name == "Ferns", "nothing comes forward here")

        let chat = UUID()
        other.ask(.newChat(id: "c1", chat: chat, folder: "~/code/fern", agent: "claude", text: "Water the ferns"))
        other.ask(.newChat(id: "c2", chat: UUID(), folder: "~/nothing", agent: "claude", text: "Hello"))
        _ = await waitUntil(timeout: 10) { done("c1") != nil && done("c2") != nil }
        XCTAssertEqual(done("c1"), .some(nil))
        XCTAssertEqual(done("c2"), .some("There is no folder ~/nothing there."))
        func listed() -> [UUID] { other.events.reversed().lazy.compactMap { if case .projects(let list) = $0 { list.chats?.map(\.id) } else { nil } }.first ?? [] }
        _ = await waitUntil(timeout: 5) { listed().contains(chat) }
        XCTAssertTrue(listed().contains(chat), "under the key the other Mac gave it")
        other.ask(.watch(chat: chat, have: nil))
        func said() -> String { other.events.compactMap { event -> String? in
            switch event {
            case .chat(let one) where one.id == chat: one.entries.map(\.text).joined(separator: "\n")
            case .changed(let change) where change.chat == chat: (change.entries ?? []).map(\.text).joined(separator: "\n") + (change.grew ?? "")
            default: nil
            }
        }.joined(separator: "\n") }
        _ = await waitUntil(timeout: 10) { said().contains("You said: Water the ferns") }
        XCTAssertTrue(said().contains("Water the ferns"))
    }

    /// Beta 47 there: it opens as before, and says what it needs for more.
    func testAnOlderAereThereStillOpensAndSaysWhatItNeeds() async throws {
        let other = ConnectingMac()
        (other.agents, other.chats) = (nil, nil)
        let (controller, _, page, _) = try await connectRig(other)
        let (machine, link) = try await connected(page, other)
        XCTAssertEqual(link.shownProjects.map(\.name), ["Garden"])
        XCTAssertEqual(RemotePlaces.place(machine).problem, "Update Aere on Studio to start something there from here: Aere, Check for Updates.")
        controller.newRemoteChat(on: machine.id)
        XCTAssertFalse(controller.isShowingRemoteProject)
    }
}
