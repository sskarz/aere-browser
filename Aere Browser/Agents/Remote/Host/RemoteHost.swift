//
//  RemoteHost.swift
//  Aere Browser
//
//  (Your Machines, step 1, 2026-12-22) The side whose projects are opened (docs/features/your-machines.md). Other Macs come in
//  through `ssh … aere attach` and this Mac's own agent socket: Aere listens on no network port. This file decides who may:
//  the switch "Let my other devices open this Mac's projects" (off by default), the devices the person allowed, and the one
//  that is asking now. What an allowed device gets and does is in RemoteHostConnection.swift and RemoteHostActions.swift.
//
//  With the switch off, or nobody connected, nothing here runs.
//

import AereAgentKit
import AppKit
import Darwin

/// A device the person allowed. `id`: its public key.
nonisolated struct RemoteAllowedDevice: Codable, Equatable, Identifiable, Sendable {
    var id: String
    var name: String
    /// What it was called when it was let in, where it has another name now.
    var firstName: String?
    var allowedAt: Date
    var lastSeen: Date?
    /// `RemoteIdentity.voucher(for:)`. Without a right one the device is asked about again.
    var voucher: String?
    /// `RemoteDeviceKind`. Nil: a Mac.
    var kind: String?
    /// It is told when an agent needs the person (`RemoteHostAlerts`).
    var alerts: Bool?
    /// It connects directly, without SSH (`RemoteDirectCenter`).
    var isDirect: Bool?
    /// Allowed here, while its own person hasn't said yes yet (`RemoteHost.unconfirmed`). Aere may have ended in between: then it is as if
    /// nobody had asked.
    var isUnconfirmed: Bool?
    /// What it may do here besides the projects, and this Mac's word that its person said so (`RemoteHostGrants`). Nil: nothing.
    var grants: RemoteGrants?
    var grantVoucher: String?
    /// When it last had a terminal or the screen here.
    var lastUsed: Date?

    var oldName: String? { firstName == name ? nil : firstName }
    var isPhone: Bool { kind != nil && kind != RemoteDeviceKind.mac.rawValue }
}

@MainActor
final class RemoteHost {
    static let shared = RemoteHost()
    static let didChange = Notification.Name("aere.remoteHost.didChange")
    static let sharingKey = "aere.machines.shares"
    static let devicesKey = "aere.machines.allowedDevices"
    static let isNotLetIn = "That Mac doesn\u{2019}t let this one in any more."
    /// How long a new device's question waits for the person.
    static var answerTimeout: TimeInterval = 300
    /// After a Don't Allow, how long until anyone new may ask again; twice as long after each one more.
    static var coolDown: TimeInterval = 10

    /// How many handshakes that would end in a question may begin within `triesTime`: so many on direct lines, and so many over SSH.
    /// See `mayTry`.
    static let maxTries = 5
    static var triesTime: TimeInterval = 300

    /// The device that is asking to be allowed.
    struct Asking {
        let connection: RemoteHostConnection
        var device: String
        var name: String
        var code: String
        var isPhone: Bool
        /// It came in with a setup link this Mac made a moment ago.
        var usedSetupLink: Bool
        /// The page isn't open here, so the person may not expect it: what Tailscale calls the machine.
        var unaskedFrom: String?

        /// What an Allow lets it do.
        @MainActor var powers: String {
            isPhone ? "It can then read and start chats, look through its folders, send messages, stop agents, answer their questions, sign agents in, update Aere and its agents, and change or delete projects and what agents made. It can also allow agents things for good, choose how much they ask, and add or remove your API keys."
                : isDirect ? "Each Mac can then open the other\u{2019}s projects and chats, send files, change project settings, notes and artifacts, pick models and modes, look through its folders, start projects, answer agents and open sites that run there. Its agents can run commands there after a yes in their chat."
                : "It can then open this Mac\u{2019}s projects and chats, send files, change project settings, notes and artifacts, pick models and modes, look through its folders, start projects, answer agents and open sites that run here. Its agents can run commands here after a yes in their chat."
        }
        var itself: String { isPhone ? "iPhone" : "other Mac" }
        @MainActor var isDirect: Bool { connection.isDirect }
    }

    private(set) var asking: Asking? {
        didSet {
            windowObservers.forEach(NotificationCenter.default.removeObserver)
            windowObservers = asking == nil ? [] : RemoteHostGrants.followWindows { RemoteHost.shared.showCard() }
        }
    }
    private var windowObservers: [NSObjectProtocol] = []
    private(set) var connections: [RemoteHostConnection] = []
    private(set) var shownCard: RemoteAllowCardView?
    private var timeout: DispatchWorkItem?
    /// A Mac that was allowed here a moment ago, on a direct line: its own person hasn't said yes yet. If they don't, it is as if
    /// nobody had asked (`isMutual`).
    private(set) var unconfirmed: Unconfirmed?
    struct Unconfirmed {
        var device: String, name: String
        var connection: RemoteHostConnection
        /// It could open this Mac before, one way: that stays if nothing comes of this.
        var wasKnown: Bool
    }
    /// Known here, and to be asked about when its person presses Connect again (`RemoteRequest.askAgain`). When it comes by itself it is let in as before.
    private var toAskAgain: Set<String> = []
    private var refusals = 0
    private var quietUntil = Date.distantPast
    /// When they began (`ProcessInfo.systemUptime`), and which way they came.
    private var tries: [(began: TimeInterval, isDirect: Bool)] = []
    /// Presses done, by device: one sent again after the connection dropped is done once.
    var presses: [String: RemotePresses] = [:]
    /// One request at a time for each device, in the order they came, also when it connects again meanwhile: a press sent
    /// again waits for the first to be done.
    var work: [String: Task<Void, Never>] = [:]
    /// The same for each chat's model, mode and thinking. An agent may take its time with these: only a message to that chat waits for it.
    var picks: [UUID: Task<Void, Never>] = [:]
    /// And for what each agent has for all of its chats: an update takes as long as its files do.
    var plugins: [String: Task<Void, Never>] = [:]
    /// Devices that came in with a setup link: each may still say its lasting key after the link ran out.
    var mayRegister: Set<String> = []
    private var observers: [NSObjectProtocol] = []

    private init() {}

    private var defaults: UserDefaults { AereSettings.shared.defaults }

    // MARK: The switch and the devices

    var isSharing: Bool { defaults.bool(forKey: Self.sharingKey) }

    func setSharing(_ on: Bool) {
        guard on != isSharing else { return }
        defaults.set(on, forKey: Self.sharingKey)
        if !on {
            endAll(.sharingOff)
            RemoteSetupHost.shared.withdrawLink()
        }
        RemoteAwake.shared.follow()
        RemoteHostAlerts.shared.follow()
        changed()
    }

    var devices: [RemoteAllowedDevice] {
        guard let data = defaults.data(forKey: Self.devicesKey) else { return [] }
        // (Asked for at every piece of what a terminal writes.)
        if let readDevices, readDevices.data == data { return readDevices.list }
        let list = (try? JSONDecoder().decode([RemoteAllowedDevice].self, from: data)) ?? []
        readDevices = (data, list)
        return list
    }
    private var readDevices: (data: Data, list: [RemoteAllowedDevice])?

    func setDevices(_ devices: [RemoteAllowedDevice]) {
        defaults.set(try? JSONEncoder().encode(devices), forKey: Self.devicesKey)
        RemoteHostAlerts.shared.follow()
        RemoteDirectCenter.shared.follow()
        connections.forEach { $0.followGrants() }
        changed()
    }

    /// A terminal opened, ended, or another program runs in it.
    func terminalsChanged() { connections.forEach { $0.sayTerminals() } }

    /// It used a terminal or the screen here until now.
    func isUsed(by device: String) {
        var list = devices
        guard let index = list.firstIndex(where: { $0.id == device }) else { return }
        list[index].lastUsed = Date()
        setDevices(list)
    }

    func isConnected(_ device: String) -> Bool { connections.contains { $0.device == device } }

    /// It has a terminal or the screen open here now.
    func isUsing(_ device: String) -> Bool { connections.contains { $0.device == device && $0.ownStreams > 0 } }

    /// Whether the person here allowed that Mac: the list alone can be written by any program of this user.
    func isVouched(_ device: String, by identity: RemoteIdentity) -> Bool {
        devices.contains { $0.id == device && !$0.isPhone && $0.isUnconfirmed != true && identity.vouched(for: device, $0.voucher) }
    }

    /// Once a phone, always one, until it is removed here.
    func isPhone(_ device: String) -> Bool { devices.contains { $0.id == device && $0.isPhone } }

    /// Aere ended before the other Mac's person had said yes.
    func forgetUnconfirmed() {
        let left = devices.filter { $0.isUnconfirmed == true && $0.id != unconfirmed?.device }
        if !left.isEmpty { setDevices(devices.filter { !left.contains($0) }) }
    }

    /// The person here doesn't wait for the other Mac's yes any longer.
    func cancelUnconfirmed() {
        guard let connection = unconfirmed?.connection else { return }
        leaves(connection, isSaid: false)
    }

    /// Nothing came of a connection that this Mac's person had allowed. `isSaid`: the other one stopped it, and the page says so.
    func leaves(_ connection: RemoteHostConnection, isSaid: Bool) {
        guard let left = unconfirmed, left.connection === connection else { return }
        unconfirmed = nil
        if left.wasKnown { connection.end(.removed) } else { remove(left.device) }
        if isSaid { RemotePairing.shared.wasLeft(by: left.name) }
        changed()
    }

    /// The other Mac doesn't know this one, so its person has to see digits.
    func askAgain(_ device: String, on connection: RemoteHostConnection) {
        toAskAgain.insert(device)
        // That press is over; the one that raises the question comes on a line of its own.
        connection.line?.isToConnect = false
        connection.end(.removed)
    }

    /// It is disconnected at once, has to ask again, and the SSH key made for it stops working.
    func remove(_ device: String) {
        for connection in connections where connection.device == device { connection.end(.removed) }
        presses[device] = nil
        mayRegister.remove(device)
        toAskAgain.remove(device)
        setDevices(devices.filter { $0.id != device })
        RemoteSetupHost.shared.forget(device: device)
        RemoteHostFiles.shared.forget(device: device)
        RemoteHostSignIns.shared.stopAll(of: device)
        RemoteHostUpdates.shared.forget(device)
        RemoteHostGrants.shared.forget(device)
    }

    func changed() {
        OpensAtLogin.follow()
        NotificationCenter.default.post(name: Self.didChange, object: self)
        NotificationCenter.default.post(name: AereSettings.didChangeNotification, object: AereSettings.shared)
    }

    // MARK: Connections

    /// A helper said `attach`. Nil: `refuse` was sent, nothing stays.
    func open(caller: AgentBridgeCaller?, send: @escaping (Data) -> Void, close: @escaping () -> Void) -> RemoteHostConnection? {
        func refuse(_ why: RemoteRefusal) -> RemoteHostConnection? {
            send(RemoteWire.line(RemoteGreeting.refused(why)))
            return nil
        }
        guard AereSettings.shared.agentsEnabled else { return refuse(.notOpen) }
        guard isSharing else { return refuse(.sharingOff) }
        // An agent on this Mac could otherwise open a door to the whole project's chats for itself.
        guard !Self.isUnderAChat(caller) else { return refuse(.notForAgents) }
        observe()
        let connection = RemoteHostConnection(host: self, send: send, close: close)
        connections.append(connection)
        return connection
    }

    /// Another Mac came in on a direct line, which its own page or a pairing before let it do. Nil: `refuse` was sent.
    func open(on line: RemoteDirectLine, close: @escaping () -> Void) -> RemoteHostConnection? {
        func refuse(_ why: RemoteRefusal) -> RemoteHostConnection? {
            line.answer(RemoteWire.line(RemoteGreeting.refused(why)))
            return nil
        }
        guard AereSettings.shared.agentsEnabled else { return refuse(.notOpen) }
        guard isSharing || RemoteDirectCenter.shared.isLooking || line.ownMachine != nil else { return refuse(.notLooking) }
        observe()
        let connection = RemoteHostConnection(host: self, line: line, send: { [weak line] in line?.answer($0) }, close: close)
        connections.append(connection)
        return connection
    }

    /// On a direct line: it is known here, or it may be new.
    func mayAsk(_ device: String, as kind: RemoteDeviceKind, on connection: RemoteHostConnection) -> Bool {
        mayBeNew(connection.line) || known(device, as: kind, on: connection) != nil
    }

    /// Its person pressed Connect there, and the person here has the page open, or it is another machine of their own.
    private func mayBeNew(_ line: RemoteDirectLine?) -> Bool {
        guard let line, line.isToConnect else { return false }
        return RemoteDirectCenter.shared.isLooking || line.ownMachine != nil && unaskedNos < Self.maxUnaskedNos
    }

    /// Questions that came up without the page and got no yes: Don't Allow, no answer, or it hung up. After these the page has to be open,
    /// so that nothing on another machine can go on asking.
    private var unaskedNos = 0
    static let maxUnaskedNos = 3

    func pageOpened() { unaskedNos = 0 }

    /// It is allowed here and needn't be asked about: its place in `devices`.
    /// With the switch off it is as if nobody had ever been allowed: the person is asked, and their yes turns it on.
    /// The yes was to a Mac or to a phone: another kind is asked about like a new device. A phone stays one, whatever it says.
    private func known(_ device: String, as kind: RemoteDeviceKind, on connection: RemoteHostConnection) -> Int? {
        guard isSharing, !(connection.line?.isToConnect == true && toAskAgain.contains(device)) else { return nil }
        let list = devices
        guard let index = list.firstIndex(where: { $0.id == device && $0.isUnconfirmed != true }),
              connection.identity?.vouched(for: device, kind: list[index].isPhone ? .phone : .mac, list[index].voucher) == true,
              list[index].isPhone || kind == .mac else { return nil }
        return index
    }

    /// Nobody else is being asked about, and no Don't Allow was just pressed.
    private var canAsk: Bool { asking == nil && unconfirmed == nil && Date() >= quietUntil }

    /// Before a new device is told this Mac's random bytes. From then on it can work out the six digits, before it
    /// goes on and before the person sees anything. A machine in between could begin over and over, until they are the ones the other Mac
    /// shows, or begin with both Macs until two of its numbers are the same. So each beginning counts, whatever comes of it. Five in five
    /// minutes on each Mac are 25 pairs: one chance in 40,000. Only an Allow clears them. Those over SSH are counted by themselves: nobody
    /// on the network can use up the tries of one who has a login here. A Mac tries again by itself over SSH: while nobody could be asked
    /// anyway it is told nothing, and that doesn't count.
    func mayTry(_ device: String, as kind: RemoteDeviceKind, on connection: RemoteHostConnection) -> Bool {
        guard known(device, as: kind, on: connection) == nil else { return true }
        guard connection.isDirect || canAsk else { return false }
        let now = ProcessInfo.processInfo.systemUptime
        tries.removeAll { now - $0.began >= Self.triesTime }
        guard tries.filter({ $0.isDirect == connection.isDirect }).count < Self.maxTries else { return false }
        tries.append((now, connection.isDirect))
        connection.isCounted = true
        return true
    }

    /// The person there allowed this Mac too: now each opens the other's projects.
    func isMutual(_ device: String, about: RemoteAbout) {
        var list = devices
        guard let index = list.firstIndex(where: { $0.id == device }) else { return }
        let known = list[index]
        if unconfirmed?.device == device {
            unconfirmed = nil
            list[index].isUnconfirmed = nil
            list[index].isDirect = true
            RemoteReach.wasConnected()
            setDevices(list)
            // What an earlier try ended with is over.
            RemotePairing.shared.dismiss()
        }
        RemoteMachines.shared.isMutual(device, name: known.name, about: about)
        changed()
    }

    static func isUnderAChat(_ caller: AgentBridgeCaller?) -> Bool {
        guard let caller else { return false }
        return AgentSessionCallers.chatIndex(callerChain: AgentSessionCallers.chain(from: caller.parentPID),
                                             agentPIDs: ProjectSpaces.allChats.map(\.agentProcessIdentifier)) != nil
    }

    /// `aere devices allow` is for a person at a terminal who logged in over SSH from another machine, as the one who set this
    /// up can. Not for a chat's agent, nor for a program on this Mac, which could log in to it with `ssh localhost`: the card
    /// on its screen is the only way for those. A login whose other end can't be read doesn't count either.
    static func mayAnswerInTerminal(_ caller: AgentBridgeCaller?) -> Bool {
        guard let caller, !isUnderAChat(caller) else { return false }
        let logins = AgentSessionCallers.chain(from: caller.parentPID).filter { pid in
            ["sshd", "sshd-session"].contains(AgentBridgeCaller.executableName(pid) ?? "")
        }
        return RemoteLoginOrigin.isElsewhere(logins.flatMap(RemoteLoginOrigin.connections))
    }

    func closed(_ connection: RemoteHostConnection) {
        connections.removeAll { $0 === connection }
        // "Last here" is when it was last heard, not when it came, nor when a line that was long dead is given up.
        var list = devices
        if let index = list.firstIndex(where: { $0.id == connection.device }) {
            list[index].lastSeen = max(list[index].lastSeen ?? .distantPast, connection.lastHeard)
            setDevices(list)
        }
        followStreams()
        followPullStates()
        // It gave up while the person was asked about it: the page takes its number away too.
        let wasAsking = asking?.connection === connection
        if wasAsking {
            if asking?.unaskedFrom != nil { unaskedNos += 1 }
            settle()
        }
        leaves(connection, isSaid: true)
        if wasAsking || connection.device != nil { changed() }
    }

    func endAll(_ why: RemoteEnding) {
        RemoteHostSignIns.shared.stopAll()
        RemoteHostGrants.shared.endAll(isOver: why == .quitting || why == .agentsOff)
        for connection in connections { connection.end(why) }
        // (Quitting may be the restart they asked for.)
        if why != .quitting { RemoteHostUpdates.shared.forget() }
    }

    /// The device proved its key. A known one comes in; a new one has to be allowed by the person here.
    func proved(_ connection: RemoteHostConnection, device: String, name: String, kind: RemoteDeviceKind, code: String) {
        guard isSharing || connection.isDirect else { return connection.refuse(.sharingOff) }
        // On a line that is somebody's already, nobody else comes in.
        if let peer = connection.line?.peer, peer != device { return connection.refuse(.wrongProof) }
        if connection.isDirect, !mayAsk(device, as: kind, on: connection) { return connection.refuse(.notLooking) }
        var list = devices
        if let index = known(device, as: kind, on: connection) {
            list[index].lastSeen = Date()
            if name != list[index].name {
                // It says its name itself, and could take another device's: the one the person said yes to stays known (`oldName`).
                let first = list[index].firstName ?? list[index].name
                list[index].firstName = name == first ? nil : first
                list[index].name = name
            }
            if connection.isDirect { list[index].isDirect = true }
            if RemoteSetupHost.shared.hasOpenLink { mayRegister.insert(device) }
            // As what it was allowed.
            connection.welcome(device, isPhone: list[index].isPhone)
            return setDevices(list)
        }
        // The page may have closed, or the device been removed, while the handshake went on.
        guard connection.isCounted, !connection.isDirect || mayBeNew(connection.line) else { return connection.refuse(connection.isDirect ? .notLooking : .tryLater) }
        guard canAsk else { return connection.refuse(.tryLater) }
        // Both people pressed Connect: one of the two is enough.
        guard !connection.isDirect || RemotePairing.shared.yields(to: device, own: connection.identity?.id ?? "") else { return connection.refuse(.tryLater) }
        toAskAgain.remove(device)
        // What the last try ended with is over.
        RemotePairing.shared.dismiss()
        asking = Asking(connection: connection, device: device, name: name, code: code, isPhone: kind == .phone || isPhone(device),
                        usedSetupLink: RemoteSetupHost.shared.hasOpenLink,
                        unaskedFrom: RemoteDirectCenter.shared.isLooking ? nil : connection.line?.ownMachine)
        connection.wait(code)
        showCard()
        let work = DispatchWorkItem { [weak self, weak connection] in
            MainActor.assumeIsolated {
                guard let self, let connection, self.asking?.connection === connection else { return }
                guard connection.isDirect else { self.answer(allow: false, code: code, isFromPerson: false); return }
                if self.asking?.unaskedFrom != nil { self.unaskedNos += 1 }
                self.settle()
                connection.refuse(.unanswered)
                self.changed()
            }
        }
        timeout = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.answerTimeout, execute: work)
        changed()
    }

    /// The person's answer, from the card or `aere devices allow`. `code`: the digits they saw. `isFromPerson`: false: nobody answered.
    /// Returns why it did nothing.
    @discardableResult
    func answer(allow: Bool, code: String, isFromPerson: Bool = true) -> String? {
        guard let asking, asking.code == code else { return "That Mac isn't asking any more." }
        settle()
        guard allow else {
            quietUntil = Date().addingTimeInterval(min(Self.coolDown * pow(2, Double(min(refusals, 5))), 300))
            refusals += 1
            if asking.unaskedFrom != nil { unaskedNos += 1 }
            // One that was allowed before isn't any more.
            if isFromPerson, devices.contains(where: { $0.id == asking.device }) { remove(asking.device) }
            asking.connection.refuse(.denied)
            changed()
            return nil
        }
        refusals = 0
        tries = []
        unaskedNos = 0
        if asking.isDirect, !asking.isPhone {
            // One that could open this Mac before still can if the other person says no.
            let wasKnown = isSharing && asking.connection.identity.map { isVouched(asking.device, by: $0) } == true
            unconfirmed = Unconfirmed(device: asking.device, name: asking.name, connection: asking.connection, wasKnown: wasKnown)
            if wasKnown {
                asking.connection.welcome(asking.device, isPhone: false)
                changed()
                return nil
            }
        }
        // It was a Mac here until now: what it had as one ends.
        if asking.isPhone, devices.contains(where: { $0.id == asking.device && !$0.isPhone }) { remove(asking.device) }
        let wasHere = devices.contains { $0.id == asking.device }
        var list = devices.filter { $0.id != asking.device }
        list.append(RemoteAllowedDevice(id: asking.device, name: asking.name, allowedAt: Date(), lastSeen: Date(),
                                        voucher: asking.connection.identity?.voucher(for: asking.device, kind: asking.isPhone ? .phone : .mac),
                                        kind: asking.isPhone ? RemoteDeviceKind.phone.rawValue : nil, isDirect: asking.isDirect ? true : nil,
                                        // A Mac is asked back by its own person; a phone only opens this one.
                                        isUnconfirmed: asking.isDirect && !asking.isPhone ? true : nil))
        if asking.isDirect, asking.isPhone { RemoteReach.wasConnected() }
        if asking.usedSetupLink { mayRegister.insert(asking.device) }
        asking.connection.welcome(asking.device, isPhone: asking.isPhone)
        setDevices(list)
        // It begins anew: a terminal it had goes with the yes to it.
        if wasHere { RemoteHostGrants.shared.forget(asking.device) }
        return nil
    }

    /// The person here said yes to a Mac this one connected to (`RemotePairing`), so that one may come in as well. False: it is a phone here.
    @discardableResult
    func allow(_ device: String, name: String, by identity: RemoteIdentity) -> Bool {
        guard !isPhone(device) else { return false }
        toAskAgain.remove(device)
        // It may have come here too, another way: that question is answered.
        if let asking, asking.device == device {
            settle()
            asking.connection.refuse(.tryLater)
        }
        let wasHere = devices.contains { $0.id == device }
        var list = devices.filter { $0.id != device }
        list.append(RemoteAllowedDevice(id: device, name: name, allowedAt: Date(), lastSeen: Date(), voucher: identity.voucher(for: device), isDirect: true))
        RemoteReach.wasConnected()
        setDevices(list)
        if wasHere { RemoteHostGrants.shared.forget(device) }
        return true
    }

    private func settle() {
        timeout?.cancel()
        timeout = nil
        asking = nil
        shownCard?.onAnswer = nil
        shownCard?.removeFromSuperview()
        shownCard = nil
    }

    // MARK: The card

    /// A window opened or closed: the question shows in one of those that are left.
    func windowsChanged() {
        DispatchQueue.main.async { MainActor.assumeIsolated { RemoteHostGrants.shared.windowsChanged() } }
        DispatchQueue.main.async { MainActor.assumeIsolated { self.showCard() } }
    }

    /// The question is in the window in front, Settings too: behind it nobody sees one.
    private func showCard() {
        // One that came in directly is on the Your Machines page while that is open, and here otherwise.
        guard let asking, !(asking.isDirect && RemoteDirectCenter.shared.isLooking) else { return }
        // Without a window the question waits in Settings and for `aere devices allow`; a window isn't opened for it.
        guard let place = RemoteHostGrants.frontPlace else {
            shownCard?.removeFromSuperview()
            return
        }
        guard shownCard?.superview !== place else { return }
        let card = shownCard ?? RemoteAllowCardView(asking)
        card.onAnswer = { [weak self] allow in self?.answer(allow: allow, code: asking.code) }
        card.restartGuard()
        card.frame = place.bounds
        place.addSubview(card, positioned: .above, relativeTo: nil)
        card.needsLayout = true
        card.layoutSubtreeIfNeeded()
        shownCard = card
    }

    /// The window in front, else any that is on the screen.
    static var browserForCard: BrowserWindowController? {
        let app = AereAppController.shared
        return [app.currentBrowser].compactMap { $0 }.first { canShow($0) } ?? app.browserControllers.first { canShow($0) }
    }

    static func canShow(_ browser: BrowserWindowController) -> Bool {
        !browser.isIncognito && !browser.isClosingWindow && browser.putAway == nil && browser.window != nil
    }

    // MARK: Changes of this Mac's chats and projects

    /// Told by every chat of the app on every change: nothing to do unless another Mac watches it.
    func chatChanged(_ chat: AgentPaneChat) {
        guard !connections.isEmpty else { return }
        let key = chat.projectKey
        guard connections.contains(where: { $0.watches(key) }) else { return }
        dirty.insert(key)
        guard !flushScheduled else { return }
        flushScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { MainActor.assumeIsolated { self.flush() } }
    }

    private var dirty: Set<UUID> = []
    private var flushScheduled = false
    private var listScheduled = false

    /// The chats devices look at, and those they looked at a moment ago: one that lost its connection asks for what it missed.
    private var streams: [UUID: RemoteStream] = [:]
    /// Since when nobody looks at a chat of `streams`.
    private var unwatchedSince: [UUID: Date] = [:]
    /// How long what was said is kept for a device that lost its connection.
    static let streamLifetime: TimeInterval = 600

    private func flush() {
        flushScheduled = false
        let keys = dirty
        dirty = []
        for key in keys { refresh(key) }
    }

    /// Looks at the chat as it is now and tells every device on it what changed.
    private func refresh(_ key: UUID) {
        let watching = connections.filter { $0.watches(key) }
        defer { watching.forEach { $0.sayOptions(of: key); $0.sayUsage(of: key) } }
        let had = streams[key]?.chat
        guard var chat = RemoteHostChats.chat(key) else {
            streams[key] = nil
            guard had != nil else { return }
            return watching.forEach { $0.send(.gone(chat: key)) }
        }
        let starting = RemoteOut.status(.starting)
        var isBack = false
        if let had, had.project == RemoteWire.noProject {
            // It went to sleep while they read it, or is opened again: what was said stays there until it is back.
            if !chat.entries.contains(where: Self.wasSaid), had.entries.contains(where: Self.wasSaid), chat.state.status == starting || RemoteHostChats.isAsleep(key) {
                (chat.entries, chat.isCut) = (had.entries, had.isCut)
            }
            // Its messages came back all at once: sent whole, so that a phone gets only the end it asked for.
            isBack = chat.entries.count > 1 && chat.entries.first?.id != had.entries.first?.id && (had.state.status == starting || !had.entries.contains(where: Self.wasSaid))
        }
        guard had?.project == chat.project, !isBack, var stream = streams[key] else {
            let stream = RemoteStream(chat)
            streams[key] = stream
            return watching.forEach { $0.send(chat: stream.chat) }
        }
        let change = stream.update(to: chat)
        streams[key] = stream
        guard let change else { return }
        watching.forEach { $0.send(.changed(change)) }
    }

    /// A picture of a chat was pressed, or a step made a file: what a device shows of it as waiting may be there now.
    private func mediaChanged(on desk: ObjectIdentifier) {
        for connection in connections {
            for key in connection.watched where RemoteHostMedia.shared.desk(of: key).map(ObjectIdentifier.init) == desk { connection.send(.mediaChanged(chat: key)) }
        }
    }

    /// Somebody looks at a chat on another device, or at a site or a terminal of this Mac.
    var isLookedAt: Bool { connections.contains { !$0.watched.isEmpty || $0.showsSites || $0.streams > 0 } }
    /// When a device last asked for something to be done here (`ProcessInfo.systemUptime`).
    var lastPressAt: TimeInterval?

    var watchedChats: Set<UUID> { connections.reduce(into: []) { $0.formUnion($1.watched) } }

    private static func wasSaid(_ entry: RemoteEntry) -> Bool { entry.kind != "notice" }

    /// `connection` looks at `key` from now on. `mark`: what it has of it already.
    func watch(_ key: UUID, from mark: RemoteMark?, on connection: RemoteHostConnection) {
        unwatchedSince[key] = nil
        if case .asleep(let saved) = RemoteHostChats.find(key) { RemoteHostProjects.open(saved) }
        // First everyone is brought up to now; `connection` isn't among them yet.
        refresh(key)
        connection.startWatching(key)
        guard let stream = streams[key] else { return connection.send(.gone(chat: key)) }
        guard let missed = mark.flatMap({ stream.missed(since: $0) }) else { return connection.send(chat: stream.chat) }
        missed.forEach { connection.send(.changed($0)) }
    }

    /// Lets go of what nobody looks at any more, after a while.
    func followStreams() {
        let now = Date()
        for key in streams.keys where !connections.contains(where: { $0.watches(key) }) {
            guard let since = unwatchedSince[key] else {
                unwatchedSince[key] = now
                DispatchQueue.main.asyncAfter(deadline: .now() + Self.streamLifetime + 1) { MainActor.assumeIsolated { self.followStreams() } }
                continue
            }
            if now.timeIntervalSince(since) >= Self.streamLifetime {
                streams[key] = nil
                unwatchedSince[key] = nil
            }
        }
    }

    /// At once.
    func sayProjects() {
        let open = connections.filter { $0.device != nil }
        guard !open.isEmpty else { return }
        let projects = RemoteHostChats.projects()
        open.forEach { $0.show(projects) }
    }

    func projectsChanged() {
        guard !listScheduled, connections.contains(where: { $0.device != nil }) else { return }
        listScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
            MainActor.assumeIsolated {
                self.listScheduled = false
                let open = self.connections.filter { $0.device != nil }
                guard !open.isEmpty else { return }
                let projects = RemoteHostChats.projects()
                for connection in open {
                    connection.show(projects)
                    // A chat that woke, went to sleep or was deleted is found here.
                    self.dirty.formUnion(connection.watched)
                }
                self.flush()
            }
        }
    }

    /// While a device is connected, pull requests are looked at again now and then: whether a thread is ready for review
    /// depends on them, and nobody may have the project open here. How old a state may get is `askForPullStates`'s own.
    func followPullStates() {
        guard connections.contains(where: { $0.device != nil }) else {
            pullStates?.invalidate()
            pullStates = nil
            return
        }
        guard pullStates == nil else { return }
        let timer = Timer.scheduledTimer(withTimeInterval: ProjectThreadsModel.askAgainAfter / 2, repeats: true) { _ in
            MainActor.assumeIsolated { RemoteHost.shared.projectsChanged() }
        }
        timer.tolerance = 30
        pullStates = timer
    }
    private(set) var pullStates: Timer?

    private func observe() {
        guard observers.isEmpty else { return }
        AgentPaneOptionsMemory.startFollowingSignIns()
        RemoteHostSignIns.shared.recall()
        let center = NotificationCenter.default
        observers = [
            center.addObserver(forName: ProjectSpaces.didChangeNotification, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { RemoteHost.shared.projectsChanged() }
            },
            // A pull request that opened or merged moves its thread between Ready for review and Idle.
            center.addObserver(forName: AgentPaneInlineLinks.didChangeNotification, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { RemoteHost.shared.projectsChanged() }
            },
            center.addObserver(forName: AereSettings.agentsEnabledDidChange, object: nil, queue: .main) { note in
                let on = note.userInfo?["enabled"] as? Bool ?? false
                MainActor.assumeIsolated { if !on { RemoteHost.shared.endAll(.agentsOff) } }
            },
            center.addObserver(forName: AgentPaneMediaDesk.didAllowNotification, object: nil, queue: .main) { note in
                guard let desk = (note.object as? AgentPaneMediaDesk).map(ObjectIdentifier.init) else { return }
                MainActor.assumeIsolated { RemoteHost.shared.mediaChanged(on: desk) }
            },
            // Whether chats remember, and how agents work.
            center.addObserver(forName: AereSettings.didChangeNotification, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { RemoteHost.shared.connections.forEach { $0.sayNotes(); $0.saySettings(); $0.sayOptionsOfNewChats() } }
            },
            center.addObserver(forName: OpenCodePayLook.signInsDidChange, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated {
                    RemoteHostUsage.openCodeAccountsChanged()
                    RemoteHostOptions.signInsChanged(for: .opencode)
                }
            },
            center.addObserver(forName: ProjectPluginIcons.didLoad, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { RemoteHost.shared.connections.forEach { $0.sayKitPictures() } }
            },
            center.addObserver(forName: AereArtifacts.changed, object: nil, queue: .main) { note in
                let id = note.object as? UUID
                MainActor.assumeIsolated { RemoteHost.shared.artifactChanged(id) }
            },
            // (A design's or page's stand on it, also on a phone.)
            center.addObserver(forName: ArtifactComments.changed, object: nil, queue: .main) { note in
                guard let id = note.object as? UUID else { return }
                MainActor.assumeIsolated { if AereArtifacts.artifact(id)?.kind.usesCanvas == true { RemoteHost.shared.artifactChanged(id) } }
            },
        ] + [AgentPaneSignInMemory.didChange, AgentPaneSignInMemory.didOfferAgain].map { name in
            center.addObserver(forName: name, object: nil, queue: .main) { _ in MainActor.assumeIsolated { RemoteHostSignIns.shared.remember(); RemoteHostUsage.signInsChanged(); RemoteHostOptions.signInsChanged() } }
        }
    }

    /// Nil: any of them.
    func artifactChanged(_ id: UUID?) { connections.forEach { $0.artifactChanged(id) } }

    func resetForTests() {
        settle()
        RemoteHostGrants.shared.resetForTests()
        RemoteHostAlerts.shared.resetForTests()
        for connection in connections { connection.end(.quitting) }
        connections = []
        RemoteHostBrowsers.shared.resetForTests()
        followPullStates()
        presses = [:]
        work = [:]
        picks = [:]
        plugins = [:]
        mayRegister = []
        RemoteHostProjects.resetForTests()
        RemoteHostOptions.resetForTests()
        RemoteHostMedia.shared.resetForTests()
        RemoteHostArtifacts.resetForTests()
        RemoteHostUsage.resetForTests()
        RemoteHostUpdates.shared.resetForTests()
        RemoteHostSignIns.shared.resetForTests()
        refusals = 0
        tries = []
        unaskedNos = 0
        Self.triesTime = 300
        unconfirmed = nil
        toAskAgain = []
        quietUntil = .distantPast
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        dirty = []
        streams = [:]
        unwatchedSince = [:]
        Self.answerTimeout = 300
        Self.coolDown = 10
        for key in [Self.sharingKey, Self.devicesKey] { defaults.removeObject(forKey: key) }
    }
}
