//  A Mac for the tests: the app's real host side of the handshake and the real wire, without a network.

import AereAgentKit
import AereAlertKit
@testable import AerePhoneKit
import Foundation

final class FakeMac: @unchecked Sendable {
    /// What the test wants of it. Read and written under the lock.
    struct Rules {
        var reachable = true
        /// Public halves of the SSH keys it takes.
        var keys: Set<String> = []
        /// The devices the person allowed.
        var allowed: Set<String> = []
        /// What the person does when asked. Nil: nothing yet.
        var answer: Bool? = true
        /// It does what it is asked but says nothing back.
        var isMute = false
        var projects: [RemoteProject] = []
        /// Outside projects. Nil: an Aere that says none to a phone.
        var plain: [RemoteThread]? = nil
        var agents: [RemoteAgent]? = nil
        /// What can be picked for a new chat, by agent. Nil: an Aere that lets a phone pick nothing.
        var options: [String: [RemoteOption]]? = nil
        var chatOptions: [UUID: [RemoteOption]] = [:]
        var folders: RemoteFolders? = nil
        /// What its agents say about their limits when it is asked. Nil: an Aere that doesn't say it.
        var usage: [RemoteUsage]? = nil
        var takesEdits: Bool? = nil
        var takesPins: Bool? = nil
        /// What its agents remember, and the text of each note. Nil: an Aere that doesn't say it to a phone.
        var notes: RemoteNotes? = nil
        var noteTexts: [String: String] = [:]
        var switchesAgents: Bool? = nil
        var switchesProjectAgents: Bool? = nil
        var makesFolders: Bool? = nil
        var takesFreeModes: Bool? = nil
        var takesFolders: Bool? = nil
        /// How its agents work. Nil: an Aere that doesn't say it.
        var agentSettings: RemoteAgentSettings? = nil
        var keyAnswer = RemoteKeyAnswer()
        var takesFiles: Bool? = nil
        var startsThreads: Bool? = nil
        var makesProjects: Bool? = nil
        var changesProjects: Bool? = nil
        var showsArtifacts: Bool? = nil
        var listsArtifacts: Bool? = nil
        var changesDesigns: Bool? = nil
        /// `RemoteArtifact.stamp` of the parts.
        var artifactStamp: String?
        /// What a change to a design comes to there.
        var onDesign: (@Sendable (RemoteDesignEdit, RemoteArtifact) -> RemoteArtifact)? = nil
        /// Agents that can be signed in from a phone. Nil: an Aere that lets no phone do it.
        var signIns: [RemoteSignInOffer]? = nil
        /// What it says of an artifact, and the files of each version ("3/index.html").
        var artifacts: [UUID: RemoteArtifact] = [:]
        var artifactFiles: [String: (type: String, data: Data)] = [:]
        var settings: RemoteProjectSettings? = nil
        /// What each of its agents has. Nil: an Aere that shows it to no phone.
        var plugins: [String: RemotePlugins]? = nil
        /// What came of each file.
        var files: [UUID: Data] = [:]
        /// It says nothing about a file any more once it has so much of it.
        var stopsAt = Int.max
        /// What it says to the next press instead of doing it.
        var refusal: String? = nil
        /// False: its answers to presses are lost.
        var answersPresses = true
        var chats: [UUID: RemoteChat] = [:]
        /// By target. Of what is `here`, `data` has the bytes.
        var media: [String: RemoteMedia] = [:]
        var data: [String: Data] = [:]
        /// What a press makes of one that waits.
        var pressed: [String: RemoteMedia] = [:]
        var partBytes = 1_000
        /// Sends this many artifact part answers, then leaves later ones waiting.
        var artifactPartLimit = Int.max
        var mark = "1"
        /// Nil: an Aere that says nothing about updates.
        var update: RemoteUpdate? = nil
        /// Nil: an Aere from before alerts.
        var offer: RemoteAlertOffer? = nil
    }

    let identity = RemoteIdentity()
    let hostKey = RemoteSSHKey()
    let setupKey = RemoteSSHKey()
    let alertKeys = InMemoryPhoneKeys()
    let files = FileManager.default.temporaryDirectory.appendingPathComponent("files-" + UUID().uuidString, isDirectory: true)
    private let lock = NSRecursiveLock()
    private var kept = Rules()
    private var heard: [RemoteRequest] = []
    private var done: [String: String?] = [:]
    private var lines: [Line] = []
    private var tries = 0

    deinit { try? FileManager.default.removeItem(at: files) }

    subscript<T>(_ path: WritableKeyPath<Rules, T>) -> T {
        get { lock.withLock { kept[keyPath: path] } }
        set { lock.withLock { kept[keyPath: path] = newValue } }
    }
    var requests: [RemoteRequest] { lock.withLock { heard } }
    /// How many times each press was carried out.
    var acted: [String] { lock.withLock { actions } }
    private var actions: [String] = []
    var connections: Int { lock.withLock { tries } }
    var code: String? { lock.withLock { lines.last?.code } }

    var link: RemoteSetupLink {
        RemoteSetupLink(name: "Mac mini", host: identity.id, user: "me", addresses: ["mini.local"], hostKey: hostKey.publicLine,
                        secret: setupKey.secret, expires: Date().addingTimeInterval(600))
    }

    func world(_ keys: any PhoneKeys = InMemoryPhoneKeys(), second: Double = 0.02) -> PhoneWorld {
        PhoneWorld(keys: keys, alertKeys: alertKeys, name: "iPhone", second: second, files: files) { [self] _, key in open(key) }
    }

    private func open(_ key: Data) -> Line {
        lock.withLock {
            tries += 1
            let line = Line(self)
            lines.append(line)
            if !kept.reachable { line.end(.unreachable) }
            else if !kept.keys.contains(RemoteSSHKey(secret: key)!.publicLine) { line.end(.keyRefused) }
            else { line.say(.opened(binding: nil)) }
            return line
        }
    }

    func drop(_ why: PhoneSSHEnd = .lost) { lock.withLock { lines.last?.end(why) } }
    func send(_ event: RemoteEvent) { lock.withLock { lines.last?.send(event) } }
    func skipANumber() { lock.withLock { lines.last?.number += 1 } }

    fileprivate func take(_ request: RemoteRequest, on line: Line) {
        lock.withLock {
            heard.append(request)
            switch request {
            case .ping: if !kept.isMute { line.send(.pong) }
            case .watch(let id, let have, let most): if let chat = kept.chats[id] {
                // Nothing was missed.
                if let have, have == chat.mark { return }
                line.send(.chat(most.map { chat.ending($0) } ?? chat))
                kept.chatOptions[id].map { line.send(.options(RemoteOptions(agent: chat.state.agent, chat: id, options: $0))) }
            } else { line.send(.gone(chat: id)) }
            case .media(let id, _, let ask):
                if ask.press != nil, let new = kept.pressed[ask.target] { kept.media[ask.target] = new }
                var one = kept.media[ask.target] ?? RemoteMedia(.missing)
                if one.state == .here { one.mark = kept.mark }
                if let part = ask.part, let all = kept.data[ask.target], one.state == .here {
                    one.part = .init(from: part.from, total: all.count, mark: kept.mark + (part.of == .small ? "s" : ""), type: one.mediaType ?? .jpeg, data: Data(all.dropFirst(part.from).prefix(kept.partBytes)))
                }
                if !kept.isMute { line.send(.media(id: id, one)) }
            case .artifact(let id, _, let ask):
                if ask.part != nil {
                    guard kept.artifactPartLimit > 0 else { return }
                    kept.artifactPartLimit -= 1
                }
                var one = kept.artifacts[ask.artifact] ?? RemoteArtifact(.missing)
                if let part = ask.part {
                    one = RemoteArtifact(.missing)
                    if let file = kept.artifactFiles["\(part.version)/\(part.file)"] {
                        one = RemoteArtifact(.here)
                        one.stamp = kept.artifactStamp
                        one.part = .init(from: part.from, total: file.data.count, type: file.type, data: Data(file.data.dropFirst(part.from).prefix(kept.partBytes)))
                    }
                }
                if !kept.isMute { line.send(.artifact(id: id, one)) }
            case .file(let id, let part):
                var one = kept.files[part.file] ?? Data()
                if part.from == one.count { one.append(part.data) }
                kept.files[part.file] = one
                if one.count < kept.stopsAt { line.send(.file(id: id, RemoteFileState(have: one.count))) }
            case .folders(let id, _): if let folders = kept.folders { line.send(.folders(id: id, folders)) }
            case .notes(let follows): if follows, let notes = kept.notes { line.send(.notes(notes)) }
            case .settings(let follows): if follows, let settings = kept.agentSettings { line.send(.settings(settings)) }
            case .changeKey(let id, _): if !kept.isMute { line.send(.keyChanged(id: id, kept.keyAnswer)) }
            case .note(let id, _, let file): if !kept.isMute { line.send(.note(id: id, text: kept.noteTexts[file])) }
            case .projectSettings(let id, _): if !kept.isMute { line.send(.projectSettings(id: id, kept.settings)) }
            case .plugins(let agent): if let agent, let look = kept.plugins?[agent] { line.send(.plugins(look)) }
            case .usage: for usage in kept.usage ?? [] { line.send(.usage(usage)) }
            default:
                guard let id = request.pressID, kept.answersPresses else { return }
                if let refusal = kept.refusal {
                    kept.refusal = nil
                    line.send(.done(id: id, problem: refusal))
                    return
                }
                if done[id] == nil {
                    actions.append(id)
                    if case .artifactEdit(_, _, let artifact, .design(let edit)) = request, let next = kept.onDesign?(edit, kept.artifacts[artifact] ?? RemoteArtifact(.here)) { kept.artifacts[artifact] = next }
                    if case .register(_, let key) = request { kept.keys = [key] }
                    if case .alerts(_, let on, _) = request {
                        kept.offer?.key = on ? identity.alertKey(for: "phone") : nil
                        kept.offer.map { line.send(.alerts($0)) }
                    }
                    if case .option(_, let chat, let option, let value, _) = request, let index = kept.chatOptions[chat]?.firstIndex(where: { $0.id == option }) {
                        kept.chatOptions[chat]?[index].value = value
                        kept.chatOptions[chat].map { line.send(.options(RemoteOptions(agent: "claude", chat: chat, options: $0))) }
                    }
                    if case .changeSetting(_, let change) = request, let new = kept.agentSettings?.with(change) {
                        kept.agentSettings = new
                        line.send(.settings(new))
                    }
                    done[id] = .some(nil)
                }
                if !kept.isMute { line.send(.done(id: id, problem: done[id] ?? nil)) }
            }
        }
    }

    final class Line: PhonePipe, @unchecked Sendable {
        let events: AsyncStream<PhonePipeEvent>
        private let out: AsyncStream<PhonePipeEvent>.Continuation
        private let mac: FakeMac
        private var shake: RemoteHostHandshake
        private var device: String?
        var code: String?
        var number = 0
        var isOver = false

        init(_ mac: FakeMac) {
            self.mac = mac
            (events, out) = AsyncStream.makeStream(of: PhonePipeEvent.self)
            shake = RemoteHostHandshake(identity: mac.identity, name: "Mac mini")
        }

        func say(_ event: PhonePipeEvent) { if !isOver { out.yield(event) } }
        func send(_ event: RemoteEvent) { number += 1; say(.line(RemoteWire.line(RemoteNumbered(n: number, event: event)))) }
        func end(_ why: PhoneSSHEnd) { say(.ended(why)); isOver = true; out.finish() }
        func close() { mac.lock.withLock { isOver = true; out.finish() } }

        func send(_ line: Data) {
            mac.lock.withLock {
                guard !isOver else { return }
                if device != nil { return RemoteWire.read(RemoteRequest.self, from: line).map { mac.take($0, on: self) } ?? () }
                guard let greeting = RemoteWire.read(RemoteGreeting.self, from: line) else { return }
                switch shake.receive(greeting) {
                case .send(let next): say(.line(Data("Last login: today".utf8))); say(.line(RemoteWire.line(next)))
                case .refuse(let why): say(.line(RemoteWire.line(RemoteGreeting.refused(why))))
                case .proved(let id, _, let kind, let digits):
                    precondition(kind == .phone)
                    if !mac.kept.allowed.contains(id) {
                        code = digits
                        say(.line(RemoteWire.line(RemoteGreeting.waiting(code: digits))))
                        guard let answer = mac.kept.answer else { return }
                        guard answer else { return say(.line(RemoteWire.line(RemoteGreeting.refused(.denied)))) }
                        mac.kept.allowed.insert(id)
                    }
                    device = id
                    say(.line(RemoteWire.line(RemoteGreeting.welcome(app: "1"))))
                    var caps: RemoteCapabilities = [.showsMedia]
                    if mac.kept.options != nil { caps.insert(.takesPicks) }
                    if mac.kept.usage != nil { caps.insert(.saysUsage) }
                    if mac.kept.notes != nil { caps.insert(.keepsNotes) }
                    if mac.kept.agentSettings != nil { caps.insert(.takesSettings) }
                    if mac.kept.switchesAgents == true { caps.insert(.switchesAgents) }
                    if mac.kept.takesEdits == true { caps.insert(.takesEdits) }
                    if mac.kept.takesPins == true { caps.insert(.takesPins) }
                    if mac.kept.takesFiles == true { caps.insert(.takesFiles) }
                    if mac.kept.startsThreads == true { caps.insert(.startsThreads) }
                    if mac.kept.makesProjects == true { caps.insert(.makesProjects) }
                    if mac.kept.changesProjects == true { caps.insert(.changesProjects) }
                    if mac.kept.showsArtifacts == true { caps.insert(.showsArtifacts) }
                    if mac.kept.listsArtifacts == true { caps.insert(.listsArtifacts) }
                    if mac.kept.switchesProjectAgents == true { caps.insert(.switchesProjectAgents) }
                    if mac.kept.makesFolders == true { caps.insert(.makesFolders) }
                    if mac.kept.takesFreeModes == true { caps.insert(.takesFreeModes) }
                    if mac.kept.takesFolders == true { caps.insert(.takesFolders) }
                    if mac.kept.changesDesigns == true { caps.insert(.changesDesigns) }
                    send(.projects(RemoteProjects(mac.kept.projects, capabilities: caps, agents: mac.kept.agents, chats: mac.kept.plain,
                                                   signIns: mac.kept.signIns, pluginAgents: mac.kept.plugins == nil ? nil : mac.kept.agents ?? [])))
                    for (agent, options) in mac.kept.options ?? [:] { send(.options(RemoteOptions(agent: agent, options: options))) }
                    mac.kept.offer.map { send(.alerts($0)) }
                    mac.kept.update.map { send(.update($0)) }
                }
            }
        }
    }
}
