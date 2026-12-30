//
//  AgentMachineWork.swift
//  Aere Browser
//
//  (Agents on other machines, 2026-12-29) The Mac whose chats' agents work on the person's other Macs with `ssh`
//  (docs/features/agents-on-other-machines.md). `~/.aere/ssh` is the system's `ssh` with a file of Aere's that knows them; nothing of the
//  person's own `ssh`, of an agent's settings or of its environment is changed. Each `ssh` comes here through `aere machine <id>`: Aere sees
//  by itself under which chat's agent it runs, asks the person once in that chat, and passes its bytes on.
//

import AereAgentKit
import AppKit
import Foundation

@MainActor
final class AgentMachineWork {
    static let shared = AgentMachineWork()
    /// Which machines a chat works on changed.
    static let didChange = Notification.Name("aere.agentMachineWork.didChange")
    /// How long an `ssh` waits for the person before it says that they haven't answered. Agents give a command about two minutes.
    static var patience: TimeInterval = 90
    /// How long that Mac may take to answer.
    static var answerTimeout: TimeInterval = 20

    /// The machines a chat was let on. Only until Aere quits: a file any program could write is no yes.
    private var allowed: [UUID: Set<UUID>] = [:]
    /// Those it went to without being asked, by "Always".
    private var used: [UUID: Set<UUID>] = [:]
    /// "Stop working there": "Always" there doesn't let this chat on again by itself.
    private var stopped: [UUID: Set<UUID>] = [:]
    /// A no stands until the person has written again (the newest message then).
    private var refused: [UUID: [UUID: Int?]] = [:]
    /// Questions in front of the person.
    private var asked: [Asked] = []
    private var running: [Running] = []
    private var observer: NSObjectProtocol?
    /// `ssh` signs in with it. It lets nobody in by itself: that Mac's `sshd` for it can only be reached through Aere.
    private let key = RemoteSSHKey()
    private var written: String?
    private var hasLooked = false

    private struct Asked {
        var chat: UUID, machine: UUID
        var request: String
        weak var card: AgentPaneChat?
        var waiting: [UUID: (Result<Void, Problem>) -> Void] = [:]
        /// An `ssh` was told that there is no answer yet, so the agent hears it when there is one.
        var owesWord = false
    }
    private struct Running {
        var id: UUID, chat: UUID, machine: UUID
        var stop: () -> Void
    }

    struct Problem: Error, Equatable {
        var text: String
    }

    private init() {}

    /// The line to a Mac, and what that Mac lets agents do there. Nil: it isn't connected now.
    struct Way {
        var there: RemoteWorkHere?
        var bytes: RemoteBytesDesk
    }
    private func way(_ machine: UUID) -> Way? {
        if let wayForTests { return wayForTests(machine) }
        guard let link = RemoteMachines.shared.link(machine), link.hasLine, let grants = link.grants else { return nil }
        return Way(there: grants.work, bytes: link.bytes)
    }
    var wayForTests: ((UUID) -> Way?)?

    // MARK: Which machines

    struct Place: Equatable {
        var id: UUID
        var name: String
        var alias: String
        var user: String
        var rule: RemoteWorkRule
    }

    /// The other Macs, however they are now. Linux machines are reached by the person's own `ssh`.
    private var machines: [RemoteMachine] { RemoteMachines.shared.list.filter { $0.isLinux != true } }
    private var aliases: [UUID: String] {
        RemoteWork.aliases(for: machines.map { .init(id: $0.id, name: $0.name, owner: $0.host ?? $0.id.uuidString, kept: $0.agentAlias) }, given: given)
    }
    /// Whose each alias is or was since Aere started. A chat that has a yes for one Mac must not reach another one by the name it knows.
    private var given: [String: String] = [:]

    /// Its name, and what tells it from another one of that name.
    private func name(of machine: RemoteMachine) -> String {
        let isAlone = machines.count { $0.name.caseInsensitiveCompare(machine.name) == .orderedSame } < 2
        return isAlone ? machine.name : aliases[machine.id].map { "\(machine.name) (\($0))" } ?? machine.name
    }

    func rule(for machine: RemoteMachine) -> RemoteWorkRule {
        guard let kept = machine.agentWork else { return .ask }
        guard let rule = RemoteWorkRule(rawValue: kept) else { return .never }
        guard rule == .always else { return rule }
        return machine.host.map(RemoteWorkWord.isAlways) == true ? .always : .ask
    }

    func set(_ rule: RemoteWorkRule, for machine: UUID) {
        let host = RemoteMachines.shared.machine(machine)?.host
        wanted[machine] = rule
        guard rule == .always else {
            host.map(RemoteWorkWord.takeBack)
            RemoteMachines.shared.update(machine) { $0.agentWork = rule == .ask ? nil : rule.rawValue }
            return follow()
        }
        guard let host else { return }
        RemoteWorkWord.give(host) {
            // (Something else may have been picked while the Keychain was at it.)
            guard AgentMachineWork.shared.wanted[machine] == rule else { return }
            RemoteMachines.shared.update(machine) { $0.agentWork = rule.rawValue }
            AgentMachineWork.shared.follow()
        }
    }

    /// What the person picked last.
    private var wanted: [UUID: RemoteWorkRule] = [:]

    /// Those agents can work on now.
    var places: [Place] {
        guard AereSettings.shared.agentsEnabled else { return [] }
        let aliases = aliases
        return machines.compactMap { machine in
            guard let there = way(machine.id)?.there, let alias = aliases[machine.id] else { return nil }
            let rule = RemoteWorkRule.both(there.rule, rule(for: machine))
            return rule == .never ? nil : Place(id: machine.id, name: name(of: machine), alias: alias, user: there.user, rule: rule)
        }
    }

    /// Those `~/.aere/ssh` knows and agents hear of. Also while one is away, so that neither changes with every lost connection.
    private var known: [RemoteWork.Machine] {
        guard AereSettings.shared.agentsEnabled else { return [] }
        let aliases = aliases
        return machines.compactMap { machine in
            guard let user = machine.agentUser, let alias = aliases[machine.id], rule(for: machine) != .never else { return nil }
            return .init(id: machine.id, alias: alias, user: user)
        }
    }

    /// For the steps of a chat: "On Mac mini".
    func name(ofAlias alias: String) -> String? {
        let aliases = aliases
        return machines.first { aliases[$0.id] == alias }.map(name(of:))
    }

    // MARK: What an agent is told

    /// One line, and only where there is such a machine: what is so, and nothing to do about it.
    static func line(_ aliases: [String], program: String) -> String? {
        guard let first = aliases.first else { return nil }
        return "The person's other Macs, by ssh: \(aliases.prefix(5).joined(separator: ", ")). For example `\(program) \(first) \"command\"`; scp -S and rsync -e take \(program) too. A command sandbox keeps it from reaching Aere: it works outside of one."
    }

    /// (2026-12-30) Codex shows its model Aere's words only once that has looked for tools, so it has the line in its own instructions
    /// (`ProjectMCPTools.roleNote`), with where its commands run and its own words for a run outside its sandbox. Tried on 28 chats: with a skill
    /// instead its small model answered with this Mac's numbers in 3 of 8, with this both models went to the right Mac (8 of 8). Should Codex
    /// call the two parameters something else, the last sentence does nothing.
    var codexLine: String? {
        line.map { "This chat's commands run on \(RemoteMac.name). \($0) \(Self.codexSandbox)" }
    }
    static let codexSandbox = "In Codex that takes sandbox_permissions require_escalated and a justification."

    /// Which those are (`AgentChatMacs`).
    var codexMark: String { AgentChatMacs.mark(known.map(\.alias)) }

    var line: String? { written == nil ? nil : Self.line(known.map(\.alias), program: Self.shownProgram) }

    // MARK: The program

    private static var suffix: String {
        let identity = AereBuildIdentity.current
        return identity.isDev ? "-dev" + (identity.slot.map { "-" + $0 } ?? "") : ""
    }
    private static var isOwnCopy: Bool { AereBuildIdentity.isTestProcess || AereLaunchOptions.current.isUITesting }
    private static var storage: URL { AereAppController.shared.launchOptions.isolatedStorageRoot }
    /// In the home folder, because agents write its name in every command.
    static var program: URL {
        isOwnCopy ? storage.appendingPathComponent("aere-ssh/ssh") : FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".aere\(suffix)/ssh")
    }
    static var shownProgram: String { isOwnCopy ? program.path : "~/.aere\(suffix)/ssh" }
    /// The one the person uses, not a copy for development or a test: only it writes the skill (`OtherMacsSkill`).
    static var isUsual: Bool { shownProgram == "~/.aere/ssh" }
    private static var files: (config: URL, key: URL) {
        let folder = storage.appendingPathComponent("Agents", isDirectory: true)
        return (folder.appendingPathComponent("ssh.conf"), folder.appendingPathComponent("ssh.key"))
    }

    /// The files are there while a Mac lets agents in, and gone with the last one.
    func follow() {
        if observer == nil {
            observer = NotificationCenter.default.addObserver(forName: RemoteMachines.didChange, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { AgentMachineWork.shared.follow() }
            }
        }
        for machine in machines {
            if machine.agentWork == RemoteWorkRule.always.rawValue, let host = machine.host { RemoteWorkWord.read(host) { AgentMachineWork.shared.follow() } }
            guard let way = way(machine.id) else { continue }
            let user = way.there.flatMap { $0.rule == .never ? nil : $0.user }
            if user != machine.agentUser { RemoteMachines.shared.update(machine.id) { $0.agentUser = user } }
        }
        let aliases = aliases
        // (One whose key isn't known yet had no yes, and has another owner once it is.)
        for machine in machines { if let host = machine.host, let alias = aliases[machine.id] { given[alias] = host } }
        for machine in machines where machine.agentAlias != aliases[machine.id] { RemoteMachines.shared.update(machine.id) { $0.agentAlias = aliases[machine.id] } }
        let places = places
        takeBack(places)
        settle(places)
        write()
        if places != said {
            said = places
            changed()
        }
    }
    private var said: [Place] = []

    /// "Always", said in another chat or in Settings, answers what other chats ask about that Mac.
    private func settle(_ places: [Place]) {
        for one in asked {
            guard let place = places.first(where: { $0.id == one.machine }), place.rule == .always, stopped[one.chat]?.contains(one.machine) != true,
                  let index = asked.firstIndex(where: { $0.request == one.request }) else { continue }
            let done = asked.remove(at: index)
            used[one.chat, default: []].insert(one.machine)
            done.card?.withdrawMachineAsk(done.request)
            for answer in done.waiting.values { answer(.success(())) }
            if done.owesWord, done.waiting.isEmpty { done.card?.hearAboutMachine(Self.saidYes(place.name)) }
        }
    }

    private func isNever(_ id: UUID) -> Bool {
        guard let machine = machines.first(where: { $0.id == id }) else { return true }
        return rule(for: machine) == .never || way(id)?.there?.rule == .never
    }

    /// "Never", here or there, ends what runs and every yes from before, also one that is only being asked for. (That a line is gone ends a
    /// stream by itself, and takes no yes back.)
    private func takeBack(_ places: [Place]) {
        let now = Set(places.map(\.id)), isOn = AereSettings.shared.agentsEnabled
        func isOver(_ id: UUID) -> Bool {
            guard !now.contains(id) else { return false }
            guard isOn, let machine = machines.first(where: { $0.id == id }) else { return true }
            return way(id) != nil || rule(for: machine) == .never
        }
        for chat in allowed.keys { allowed[chat] = allowed[chat]?.filter { !isOver($0) } }
        // What went by "Always" goes with it.
        let always = Set(places.filter { $0.rule == .always }.map(\.id))
        for chat in used.keys { used[chat] = used[chat]?.filter { !isOver($0) && (always.contains($0) || !now.contains($0)) } }
        func ends(_ one: Running) -> Bool {
            isOver(one.machine) || now.contains(one.machine) && !always.contains(one.machine) && allowed[one.chat]?.contains(one.machine) != true
        }
        for one in running where ends(one) { one.stop() }
        running.removeAll(where: ends)
        for one in asked where isOver(one.machine) {
            asked.removeAll { $0.request == one.request }
            one.card?.withdrawMachineAsk(one.request)
            for answer in one.waiting.values { answer(.failure(Self.notLet(RemoteMachines.shared.machine(one.machine).map(name(of:))))) }
        }
    }

    private static func notLet(_ name: String?) -> Problem { .init(text: "The person doesn\u{2019}t let agents work on \(name ?? "that Mac").") }

    private func write() {
        let known = known, files = Self.files, manager = FileManager.default
        guard !known.isEmpty,
              let config = RemoteWork.clientConfig(known,
                                                   helper: Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/aere").path,
                                                   socket: AereAppController.shared.launchOptions.agentSocketPath, keyFile: files.key.path),
              let program = RemoteWork.clientProgram(config: files.config.path) else {
            // (What an Aere from before left there, too.)
            guard written != nil || !hasLooked else { return }
            hasLooked = true
            written = nil
            for file in [Self.program, files.config, files.key] { try? manager.removeItem(at: file) }
            if Self.isUsual { Task.detached(priority: .utility) { OtherMacsSkill.remove() } }
            return
        }
        hasLooked = true
        if config == written, [Self.program, files.config, files.key].allSatisfy({ manager.fileExists(atPath: $0.path) }) { return }
        do {
            for folder in [Self.program.deletingLastPathComponent(), files.config.deletingLastPathComponent()] {
                try manager.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            }
            // (Never through a link somebody put there.)
            for (file, text, mode) in [(files.key, key.privateFile, 0o600), (files.config, config, 0o600), (Self.program, program, 0o700)] {
                let new = file.deletingLastPathComponent().appendingPathComponent(".\(file.lastPathComponent).\(UUID().uuidString.prefix(8))")
                guard manager.createFile(atPath: new.path, contents: Data(text.utf8), attributes: [.posixPermissions: mode]) else { throw CocoaError(.fileWriteUnknown) }
                guard rename(new.path, file.path) == 0 else {
                    try? manager.removeItem(at: new)
                    throw CocoaError(.fileWriteUnknown)
                }
            }
            written = config
        } catch {
            written = nil
            AgentPaneLog.notice("ssh for agents couldn't be set up: \(error.localizedDescription)")
        }
    }

    // MARK: One `ssh`

    /// What `aere machine <id>` waits for. `done`: the open stream with the first bytes from there, or why not.
    func open(_ id: String, for chat: AgentPaneChat, run: UUID, command: String?, done: @escaping (Result<Opened, Problem>) -> Void) {
        guard let machine = UUID(uuidString: id).flatMap(RemoteMachines.shared.machine) else { return done(.failure(.init(text: "That machine isn\u{2019}t one of the person\u{2019}s any more."))) }
        guard let place = places.first(where: { $0.id == machine.id }) else {
            return done(.failure(notOpen(machine)))
        }
        ask(place, in: chat, run: run, command: command) { [weak self, weak chat] answer in
            guard let self, let chat, chat.phase != .closed else { return done(.failure(.init(text: "This chat has ended."))) }
            switch answer {
            case .failure(let problem): done(.failure(problem))
            case .success:
                // The question may have stood there for long.
                guard places.contains(where: { $0.id == place.id }) else { return done(.failure(notOpen(machine))) }
                start(place, for: chat.projectKey, run: run, done: done)
            }
        }
    }

    private func notOpen(_ machine: RemoteMachine) -> Problem {
        way(machine.id) != nil || rule(for: machine) == .never ? Self.notLet(name(of: machine)) : .init(text: "\(name(of: machine)) isn\u{2019}t connected to this Mac right now.")
    }

    struct Opened {
        var end: RemoteBytesEnd
        /// Carries the stream from now on, with all that came until now.
        var carry: (RemoteBytesPump) -> Void
    }
    private final class Early {
        var pieces: [(data: Data, through: () -> Void)] = []
        var isFinished = false
    }

    private func start(_ place: Place, for chat: UUID, run: UUID, done: @escaping (Result<Opened, Problem>) -> Void) {
        guard let way = way(place.id) else { return done(.failure(.init(text: "\(place.name) isn\u{2019}t connected to this Mac right now."))) }
        let end = way.bytes.open(.ssh, RemoteWorkOpening(key: key.publicLine))
        var isDone = false
        let finish: (Result<Opened, Problem>) -> Void = { [weak self] result in
            guard !isDone else { return }
            isDone = true
            if case .failure = result { self?.ended(run) }
            done(result)
        }
        running.append(Running(id: run, chat: chat, machine: place.id) {
            end.end()
            finish(.failure(.init(text: "The person stopped this chat\u{2019}s work on \(place.name).")))
        })
        changed()
        end.onEnd = { problem in
            finish(.failure(problem == .notAllowed ? Self.notLet(place.name) : .init(text: "\(place.name) didn\u{2019}t open a connection.")))
        }
        // Until the helper has its bytes nothing of them is lost, nor that they are all.
        let early = Early()
        end.onFinish = {
            early.isFinished = true
            if !isDone { end.end() }
            finish(.failure(.init(text: "\(place.name) didn\u{2019}t open a connection.")))
        }
        // `sshd` speaks first.
        end.onBytes = { [weak self] data, through in
            early.pieces.append((data, through))
            finish(.success(Opened(end: end) { pump in
                guard let self, let index = self.running.firstIndex(where: { $0.id == run }) else { return pump.stop() }
                self.running[index].stop = { pump.stop() }
                pump.onEnd = { _ in self.ended(run) }
                pump.start(first: early.pieces)
                early.pieces = []
                if early.isFinished { end.onFinish?() }
            }))
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.answerTimeout) {
            MainActor.assumeIsolated {
                guard !isDone else { return }
                end.end()
                finish(.failure(.init(text: "\(place.name) didn\u{2019}t answer in time.")))
            }
        }
    }

    private func ended(_ run: UUID) {
        guard running.contains(where: { $0.id == run }) else { return }
        running.removeAll { $0.id == run }
        changed()
    }

    // MARK: The person's yes

    private func ask(_ place: Place, in chat: AgentPaneChat, run: UUID, command: String?, answer: @escaping (Result<Void, Problem>) -> Void) {
        let key = chat.projectKey
        if allowed[key]?.contains(place.id) == true { return answer(.success(())) }
        if place.rule == .always, stopped[key]?.contains(place.id) != true {
            used[key, default: []].insert(place.id)
            return answer(.success(()))
        }
        if let since = refused[key]?[place.id] {
            guard since != chat.newestMessage?.id, chat.latestMessageIsThePersons else { return answer(.failure(Self.saidNo(place.name))) }
            refused[key]?[place.id] = nil
        }
        if let index = asked.firstIndex(where: { $0.chat == key && $0.machine == place.id }) {
            asked[index].waiting[run] = answer
        } else {
            guard let request = chat.askAboutMachine(place.name, command: command, done: { [weak self, weak chat] kind in self?.answered(place, chat, key, kind) }) else {
                return answer(.failure(.init(text: "The person has other questions of this chat to answer first.")))
            }
            asked.append(Asked(chat: key, machine: place.id, request: request, card: chat, waiting: [run: answer]))
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.patience) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, let index = self.asked.firstIndex(where: { $0.waiting[run] != nil }), let answer = self.asked[index].waiting.removeValue(forKey: run) else { return }
                self.asked[index].owesWord = true
                answer(.failure(.init(text: "The person hasn\u{2019}t answered yet whether this chat may work on \(place.name). Their answer will come as a message.")))
            }
        }
    }

    private static func saidYes(_ name: String) -> String { "The person said yes: this chat may work on \(name)." }
    static func saidNo(_ name: String) -> Problem { .init(text: "The person said no to this chat working on \(name).") }

    /// `kind`: of the option they picked. Nil: nobody will answer any more (the chat ended).
    private func answered(_ place: Place, _ chat: AgentPaneChat?, _ key: UUID, _ kind: String?) {
        guard let index = asked.firstIndex(where: { $0.chat == key && $0.machine == place.id }) else { return }
        // ("Never" may have been said while the question stood there.)
        let done = asked.remove(at: index), isNever = isNever(place.id), isYes = kind?.hasPrefix("allow") == true && !isNever
        let no = isNever ? Self.notLet(place.name) : Self.saidNo(place.name)
        if isYes {
            allowed[key, default: []].insert(place.id)
            stopped[key]?.remove(place.id)
            if kind == "allow_always" { set(.always, for: place.id) }
        } else if kind != nil {
            refused[key, default: [:]][place.id] = .some(chat?.newestMessage?.id)
            // An "Always" doesn't let this chat on after its no.
            stopped[key, default: []].insert(place.id)
            end(key, on: place.id)
        }
        changed()
        for answer in done.waiting.values { answer(isYes ? .success(()) : .failure(kind == nil ? .init(text: "This chat has ended.") : no)) }
        // One that still waits has just heard it.
        guard done.owesWord, done.waiting.isEmpty, kind != nil, let chat else { return }
        chat.hearAboutMachine(isYes ? Self.saidYes(place.name) : no.text)
    }

    /// The `ssh` is gone. The question stays: the agent may have given the command too little time.
    func left(_ run: UUID) {
        if let index = asked.firstIndex(where: { $0.waiting[run] != nil }) {
            asked[index].waiting[run] = nil
            asked[index].owesWord = true
        }
        running.first { $0.id == run }?.stop()
        ended(run)
    }

    // MARK: What a chat works on

    /// By name, for the mark in its header.
    func machines(of chat: UUID) -> [RemoteMachine] {
        let ids = (allowed[chat] ?? []).union(used[chat] ?? []).union(running.filter { $0.chat == chat }.map(\.machine))
        return ids.isEmpty ? [] : machines.filter { ids.contains($0.id) }
    }

    func shown(for chat: UUID) -> [RemoteChatMachine] { machines(of: chat).map { RemoteChatMachine(id: $0.id, name: name(of: $0), kind: $0.shownKind.rawValue) } }

    /// The person's "Stop working there": what runs there ends, and the chat asks again.
    func stop(_ chat: UUID, on machine: UUID) {
        guard machines(of: chat).contains(where: { $0.id == machine }) else { return }
        stopped[chat, default: []].insert(machine)
        end(chat, on: machine)
        changed()
    }

    private func end(_ chat: UUID, on machine: UUID) {
        allowed[chat]?.remove(machine)
        used[chat]?.remove(machine)
        for one in running where one.chat == chat && one.machine == machine { one.stop() }
        running.removeAll { $0.chat == chat && $0.machine == machine }
    }

    /// It is closed or deleted.
    func chatEnded(_ chat: UUID) {
        for one in running where one.chat == chat { one.stop() }
        running.removeAll { $0.chat == chat }
        (allowed[chat], used[chat], stopped[chat], refused[chat]) = (nil, nil, nil, nil)
        changed()
    }

    /// Agents are off, or Aere quits.
    func endAll() {
        running.forEach { $0.stop() }
        running = []
        (allowed, used, stopped, refused) = ([:], [:], [:], [:])
        follow()
        changed()
    }

    private func changed() {
        NotificationCenter.default.post(name: Self.didChange, object: self)
        ProjectSpaces.changed()
    }

    // MARK: The command, for the card

    /// What `ssh` was called with, after the machine: its arguments as they stand in the process (`aere machine` is its child).
    static func command(of ssh: pid_t, alias: String?) -> String? {
        var name = [CTL_KERN, KERN_PROCARGS2, ssh], size = 0
        guard ssh > 1, sysctl(&name, 3, nil, &size, nil, 0) == 0, size > 4 else { return nil }
        var bytes = [UInt8](repeating: 0, count: size)
        guard sysctl(&name, 3, &bytes, &size, nil, 0) == 0, size > 4 else { return nil }
        let count = bytes.withUnsafeBytes { Int($0.loadUnaligned(as: Int32.self)) }
        // The program's path, some zeros, then the arguments, each ending in one. The environment behind them isn't looked at.
        var at = 4
        while at < size, bytes[at] != 0 { at += 1 }
        while at < size, bytes[at] == 0 { at += 1 }
        var words: [String] = []
        while words.count < count, at < size, let end = bytes[at..<size].firstIndex(of: 0) {
            words.append(String(decoding: bytes[at..<end], as: UTF8.self))
            at = end + 1
        }
        guard let alias, let place = words.firstIndex(where: { $0 == alias || $0.hasSuffix("@" + alias) }) else { return nil }
        let command = words[(place + 1)...].joined(separator: " ")
        return command.isEmpty ? nil : String(command.prefix(4_000))
    }

    func command(under caller: AgentBridgeCaller?, for id: String) -> String? {
        caller.flatMap { Self.command(of: $0.parentPID, alias: UUID(uuidString: id).flatMap { aliases[$0] }) }
    }

    func resetForTests() {
        endAll()
        asked = []
        (given, wanted) = ([:], [:])
        wayForTests = nil
        RemoteWorkWord.resetForTests()
        Self.patience = 90
        Self.answerTimeout = 20
    }
}
