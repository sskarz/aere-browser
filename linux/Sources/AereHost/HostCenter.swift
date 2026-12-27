//
//  HostCenter.swift
//
//  (Linux host, 2026-12-23) Everything this machine keeps: its projects, their chats and who looks at them. A project is a folder
//  here with a coordinator and threads, as on the Mac.
//

import AereAgentKit
import Foundation

nonisolated struct HostProject: Codable, Equatable, Identifiable, Sendable {
    var id = UUID()
    var name: String
    var folder: String
    /// Nil: the first agent that is ready.
    var agent: HostAgentKind?
    var threadsMade = 0
}
extension HostProject {
    nonisolated init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(UUID.self, forKey: .id)
        name = try values.decode(String.self, forKey: .name)
        folder = try values.decode(String.self, forKey: .folder)
        // One that another version knows and this one doesn't.
        agent = try? values.decodeIfPresent(HostAgentKind.self, forKey: .agent)
        threadsMade = try values.decodeIfPresent(Int.self, forKey: .threadsMade) ?? 0
    }
}

@MainActor
public final class HostCenter {
    /// Threads of a project that aren't resolved, as on the Mac.
    static let maxThreads = 6
    static let maxResolved = 50

    let agents = HostAgents()
    let devices = HostDevices()
    private(set) var projects: [HostProject] = []
    private(set) var chats: [UUID: HostChat] = [:]
    /// Threads in copies that git can make (asked once for each folder).
    private var isGit: [String: Bool] = [:]
    private var naps: Task<Void, Never>?

    public init() {}

    // MARK: Kept on disk

    public func load() {
        projects = HostFiles.readList(HostProject.self, HostFiles.projects)
        for file in (try? FileManager.default.contentsOfDirectory(at: HostFiles.chats, includingPropertiesForKeys: nil)) ?? [] where file.pathExtension == "json" {
            guard let record = HostFiles.read(HostRecord.self, file) else { continue }
            chats[record.key] = HostChat(record, center: self)
        }
        // Once all are there: a thread whose work was cut off tells its coordinator.
        for chat in Array(chats.values) { chat.settleAfterRestart() }
        naps = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(60))
                guard let self else { return }
                for chat in self.chats.values { chat.napIfIdle(Date()) }
            }
        }
    }

    func save(_ chat: HostChat, lasts: Bool = true) {
        unsaved.remove(chat.key)
        guard chats[chat.key] != nil, !isClosing else { return }
        write(chat, lasts: lasts)
    }
    private func write(_ chat: HostChat, lasts: Bool) {
        if !HostFiles.save(chat.record, HostFiles.chats.appendingPathComponent(chat.key.uuidString + ".json"), lasts: lasts) { HostFiles.note("a chat couldn't be saved") }
    }
    private var unsaved: Set<UUID> = []

    private func saveProjects() {
        if !HostFiles.save(projects, HostFiles.projects) { HostFiles.note("the projects couldn't be saved") }
        projectsChanged()
    }

    /// The program ends: what is on its way is written down, and no agent stays behind.
    func close() {
        guard !isClosing else { return }
        // First as they are: a turn that is cut off now is one that was cut off, not one that failed.
        for chat in chats.values { write(chat, lasts: true) }
        isClosing = true
        for connection in connections { connection.end(.quitting) }
        for chat in chats.values { chat.letGo() }
    }
    /// Nothing is started or written down any more.
    private(set) var isClosing = false
    func endAgents() { AgentChatProcess.endAllNow() }

    func lookForAgents() async {
        await agents.look(now: true)
        let projects = HostOut.projects(self)
        for connection in connections where connection.device != nil { connection.show(projects) }
    }

    var isWorking: Bool { chats.values.contains { $0.isBusy } }

    // MARK: Projects

    func project(_ id: UUID) -> HostProject? { projects.first { $0.id == id } }

    /// Nil and a reason, or the project.
    func addProject(folder typed: String, name: String?, agent: HostAgentKind?) -> Result<HostProject, HostRefusal> {
        let path = Self.path(typed)
        var isFolder: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isFolder), isFolder.boolValue else {
            return .failure(.init("There is no folder \(HostFiles.short(path)) on this machine."))
        }
        guard FileManager.default.isReadableFile(atPath: path), path != "/" else { return .failure(.init("That folder can't be used for a project.")) }
        if let known = projects.first(where: { $0.folder == path }) { return .failure(.init("\(HostFiles.short(path)) is a project already: \(known.name).")) }
        let project = HostProject(name: Self.name(name) ?? URL(fileURLWithPath: path).lastPathComponent, folder: path, agent: agent)
        projects.append(project)
        saveProjects()
        return .success(project)
    }

    /// "~/code/app" and "code/app" mean the person's home folder: SSH starts there too.
    static func path(_ typed: String) -> String {
        var text = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        if text == "~" { text = HostFiles.home.path } else if text.hasPrefix("~/") { text = HostFiles.home.path + text.dropFirst(1) }
        if !text.hasPrefix("/") { text = HostFiles.home.path + "/" + text }
        return URL(fileURLWithPath: text).standardizedFileURL.resolvingSymlinksInPath().path
    }
    private static func name(_ text: String?) -> String? {
        let line = HostText.line(text ?? "", limit: 60)
        return line.isEmpty ? nil : line
    }

    func rename(_ id: UUID, to name: String) -> HostRefusal? {
        guard let index = projects.firstIndex(where: { $0.id == id }) else { return .goneProject }
        guard let name = Self.name(name) else { return .init("A project needs a name.") }
        projects[index].name = name
        saveProjects()
        return nil
    }

    /// The project and its chats go; its folder, and copies with work that isn't committed, stay.
    func remove(_ id: UUID) async -> HostRefusal? {
        guard let project = project(id) else { return .goneProject }
        let own = chats.values.filter { $0.record.project == id }
        guard !own.contains(where: \.isBusy) else { return .init("An agent of \(project.name) is working. Stop it first.") }
        projects.removeAll { $0.id == id }
        for chat in own {
            chat.letGo()
            chats[chat.key] = nil
            try? FileManager.default.removeItem(at: HostFiles.chats.appendingPathComponent(chat.key.uuidString + ".json"))
            refresh(chat.key)
        }
        saveProjects()
        for chat in own { if let copy = chat.record.copy { _ = await HostGit.remove(copy, branch: chat.record.branch, of: project.folder) } }
        return nil
    }

    // MARK: Chats

    func coordinator(of project: UUID) -> HostChat? { chats.values.first { $0.record.project == project && $0.record.isCoordinator } }
    func threads(of project: UUID) -> [HostChat] {
        chats.values.filter { $0.record.project == project && !$0.record.isCoordinator }.sorted { ($0.record.number ?? 0) < ($1.record.number ?? 0) }
    }
    func openThreads(of project: UUID) -> [HostChat] { threads(of: project).filter { !$0.record.isResolved } }
    func thread(_ label: String, of project: UUID) -> HostChat? {
        let label = label.trimmingCharacters(in: .whitespaces).lowercased()
        return threads(of: project).first { $0.label == label || $0.record.number.map(String.init) == label }
    }
    func chat(withToken token: String) -> HostChat? { chats.values.first { $0.token == token } }

    /// The person wrote. `chat` nil: to the coordinator, made now if the project has none.
    func send(_ text: String, to key: UUID?, in projectID: UUID) async -> HostRefusal? {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        guard text.count <= RemoteWire.maxMessageCharacters else { return .init("That message is too long.") }
        guard let project = project(projectID) else { return .goneProject }
        if let key {
            guard let chat = chats[key], chat.record.project == projectID else { return .goneChat }
            if chat.record.isResolved, let full = threadsAreFull(projectID) { return full }
            return chat.write(HostMessage(text: text)).map { .init($0) }
        }
        if let chat = coordinator(of: projectID) { return chat.write(HostMessage(text: text)).map { .init($0) } }
        await agents.look()
        // Someone wrote first meanwhile.
        if let chat = coordinator(of: projectID) { return chat.write(HostMessage(text: text)).map { .init($0) } }
        guard let kind = pick(project.agent) else {
            return .init("No agent is installed on this machine. Install Claude Code, Codex, Antigravity, OpenCode or GitHub Copilot there first.")
        }
        let chat = HostChat(HostRecord(key: UUID(), project: projectID, isCoordinator: true, kind: kind, title: project.name), center: self)
        chats[chat.key] = chat
        return chat.write(HostMessage(text: text)).map { .init($0) }
    }

    func pick(_ wanted: HostAgentKind?) -> HostAgentKind? {
        if let wanted, agents.ready.contains(where: { $0.kind == wanted }) { return wanted }
        return agents.ready.first?.kind
    }

    func threadsAreFull(_ project: UUID) -> HostRefusal? {
        openThreads(of: project).count < Self.maxThreads ? nil
            : .init("This project already has \(Self.maxThreads) threads. Resolve one that is done first.")
    }

    func startThread(_ kind: HostAgentKind, title: String, messages: [HostMessage], ownCopy: Bool?, by coordinator: HostChat) async -> Result<HostChat, HostRefusal> {
        let id = coordinator.record.project
        guard let folder = project(id)?.folder else { return .failure(.goneProject) }
        await agents.look()
        guard agents.ready.contains(where: { $0.kind == kind }) else {
            return .failure(.init("\(kind.name) isn't installed on this machine. Ready here: \(agents.ready.map(\.kind.rawValue).joined(separator: ", "))."))
        }
        let canCopy: Bool
        if let known = isGit[folder] { canCopy = known } else {
            canCopy = await HostGit.isRepository(folder)
            if canCopy { isGit[folder] = true }
        }
        // Counted after the last wait: several may be started together.
        if let full = threadsAreFull(id) { return .failure(full) }
        guard let index = projects.firstIndex(where: { $0.id == id }) else { return .failure(.goneProject) }
        projects[index].threadsMade += 1
        var record = HostRecord(key: UUID(), project: id, isCoordinator: false, kind: kind, number: projects[index].threadsMade, title: title)
        record.wantsCopy = canCopy && ownCopy != false
        let chat = HostChat(record, center: self)
        chats[chat.key] = chat
        saveProjects()
        coordinator.append(RemoteHostCard(.threadStarted(thread: chat.key, label: chat.label ?? "", agent: kind.rawValue, title: title)))
        for message in messages { chat.write(message) }
        return .success(chat)
    }

    func resolve(_ chat: HostChat, note: String?) {
        chat.resolved(note)
        save(chat)
        guard let copy = chat.record.copy, let folder = project(chat.record.project)?.folder else { return }
        chat.removing = Task {
            // Written to again meanwhile: it needs its copy (and waits until this is through, `HostChat.workplace`).
            guard await HostGit.remove(copy, branch: nil, of: folder, unless: { !chat.record.isResolved }) else { return }
            chat.copyIsGone()
            save(chat)
        }
    }

    // MARK: What the coordinator hears

    /// Nil: it will hear it. Otherwise why not.
    @discardableResult
    func tellCoordinator(_ text: String, about thread: HostChat, always: Bool = false) -> String? {
        coordinator(of: thread.record.project)?.write(aboutThread(text, thread), always: always)
    }
    func aboutThread(_ text: String, _ thread: HostChat) -> HostMessage { HostMessage(text: text, from: "thread \(thread.label ?? "")", isHidden: true) }

    func report(_ text: String, from thread: HostChat, isDone: Bool) -> String? {
        if let problem = tellCoordinator((isDone ? "(report, done) " : "(report) ") + text, about: thread) { return problem }
        thread.reported(text)
        coordinator(of: thread.record.project)?.append(RemoteHostCard(.report(thread: thread.key, from: thread.spokenName, text: text)))
        return nil
    }

    /// A turn the coordinator started ended without a report.
    func threadEnded(_ thread: HostChat, _ how: String, _ words: String) {
        let text = words.isEmpty ? thread.failure ?? "It said nothing." : String(words.prefix(4_000))
        coordinator(of: thread.record.project)?.append(RemoteHostCard(.ended(thread: thread.key, from: thread.spokenName, text: HostText.line(text, limit: 600), how: how)))
        tellCoordinator("(its turn ended without a report: \(how)) \(text)", about: thread, always: true)
    }

    /// A thread's question shows in the coordinator's chat too, and can be answered there.
    private var cards: [String: RemoteHostCard] = [:]
    private static func cardKey(_ thread: HostChat, _ request: String) -> String { thread.key.uuidString + "|" + request }

    func asksChanged(_ chat: HostChat) {
        defer { projectsChanged() }
        guard !chat.record.isCoordinator, let ask = chat.asks.first, let coordinator = coordinator(of: chat.record.project) else { return }
        let key = Self.cardKey(chat, ask.id)
        guard cards[key] == nil else { return }
        let card = if let question = ask.question {
            RemoteHostCard(.question(thread: chat.key, threadTitle: chat.spokenName, requestID: ask.id, question: question, answer: nil))
        } else {
            RemoteHostCard(.permission(thread: chat.key, threadTitle: chat.spokenName, requestID: ask.id,
                                       tool: ask.toolCall.plan == nil ? HostText.line(ask.toolCall.title, limit: 300) : "Wants to show you its plan",
                                       toolKind: ask.isHeld ? RemoteHostCard.heldKind : ask.toolCall.plan == nil ? ask.toolCall.kind : RemoteHostCard.planKind, offersAlways: false, answer: nil))
        }
        cards[key] = card
        coordinator.append(card)
    }

    func answered(_ chat: HostChat, _ request: AgentChatPermissionRequest, _ how: String) {
        guard var card = cards.removeValue(forKey: Self.cardKey(chat, request.id)) else { return }
        switch card.kind {
        case .permission(let thread, let title, let id, let tool, let kind, let always, _):
            card.kind = .permission(thread: thread, threadTitle: title, requestID: id, tool: tool, toolKind: kind, offersAlways: always, answer: how)
        case .question(let thread, let title, let id, let question, _):
            card.kind = .question(thread: thread, threadTitle: title, requestID: id, question: question, answer: how)
        default: return
        }
        coordinator(of: chat.record.project)?.replace(card)
    }

    /// A button on one of those cards. Nil: done.
    func press(card id: UUID, action: String?, words: [String]?) -> HostRefusal? {
        guard let card = cards.values.first(where: { $0.id == id }) else { return .notWaiting }
        switch card.kind {
        case .permission(let thread, _, let request, _, _, _, _):
            guard let chat = chats[thread], let ask = chat.asks.first, ask.id == request else { return .notWaiting }
            // A plan is approved where all of it can be read.
            let wanted = action == "allowOnce" && ask.toolCall.plan == nil ? ["allow_once"] : action == "deny" ? ["reject_once", "reject_always"] : []
            guard let option = wanted.lazy.compactMap({ kind in ask.options.first { $0.kind == kind } }).first else {
                return .init("That question can't be answered that way from here. Open its thread and answer it there.")
            }
            return chat.answer(request, option: option.id, words: nil) ? nil : .notWaiting
        case .question(let thread, _, let request, let question, _):
            guard let chat = chats[thread] else { return .notWaiting }
            if action == nil, !question.allowsOther && !question.multiSelect || question.isSecret { return .init("Open its thread and answer it there.") }
            return chat.answer(request, option: action, words: words) ? nil : .notWaiting
        default: return .notWaiting
        }
    }

    // MARK: Who looks

    private(set) var connections: [HostConnection] = []
    private var streams: [UUID: RemoteStream] = [:]
    private var unwatchedSince: [UUID: Date] = [:]
    private static let streamLifetime: TimeInterval = 600
    private var dirty: Set<UUID> = []
    private var flushScheduled = false
    private var listScheduled = false

    func opened(_ connection: HostConnection) { connections.append(connection) }
    func closed(_ connection: HostConnection) {
        connections.removeAll { $0 === connection }
        devices.connectionClosed(connection)
        followStreams()
    }
    func isWatched(_ key: UUID) -> Bool { connections.contains { $0.watched.contains(key) } }

    func changed(_ chat: HostChat) {
        dirty.insert(chat.key)
        unsaved.insert(chat.key)
        projectsChanged()
        guard !flushScheduled else { return }
        flushScheduled = true
        Task {
            try? await Task.sleep(for: .milliseconds(100))
            flushScheduled = false
            let keys = dirty
            dirty = []
            for key in keys { refresh(key) }
        }
        guard !saveScheduled else { return }
        saveScheduled = true
        Task {
            // An answer that is being written changes many times a second.
            try? await Task.sleep(for: .seconds(3))
            saveScheduled = false
            for key in unsaved { if let chat = chats[key] { save(chat, lasts: false) } }
            unsaved = []
        }
    }
    private var saveScheduled = false

    private func refresh(_ key: UUID) {
        let watching = connections.filter { $0.watched.contains(key) }
        guard let chat = chats[key].map(HostOut.chat) else {
            guard streams.removeValue(forKey: key) != nil else { return }
            return watching.forEach { $0.send(.gone(chat: key)) }
        }
        guard !watching.isEmpty || streams[key] != nil else { return }
        guard var stream = streams[key] else {
            let stream = RemoteStream(chat)
            streams[key] = stream
            return watching.forEach { $0.send(.chat(stream.chat)) }
        }
        let change = stream.update(to: chat)
        streams[key] = stream
        guard let change else { return }
        watching.forEach { $0.send(.changed(change)) }
    }

    func watch(_ key: UUID, from mark: RemoteMark?, on connection: HostConnection) {
        unwatchedSince[key] = nil
        guard let chat = chats[key] else { return connection.send(.gone(chat: key)) }
        // First everyone is brought up to now; `connection` isn't among them yet.
        if streams[key] == nil { streams[key] = RemoteStream(HostOut.chat(chat)) } else { refresh(key) }
        connection.startWatching(key)
        guard let stream = streams[key] else { return }
        guard let missed = mark.flatMap({ stream.missed(since: $0) }) else { return connection.send(.chat(stream.chat)) }
        missed.forEach { connection.send(.changed($0)) }
    }

    /// Lets go of what nobody looks at any more, after a while: a device that lost its connection asks for what it missed.
    func followStreams() {
        let now = Date()
        for key in streams.keys where !isWatched(key) {
            guard let since = unwatchedSince[key] else {
                unwatchedSince[key] = now
                Task {
                    try? await Task.sleep(for: .seconds(Self.streamLifetime + 1))
                    followStreams()
                }
                continue
            }
            if now.timeIntervalSince(since) >= Self.streamLifetime {
                streams[key] = nil
                unwatchedSince[key] = nil
            }
        }
    }

    private func projectsChanged() {
        guard !listScheduled else { return }
        listScheduled = true
        Task {
            try? await Task.sleep(for: .milliseconds(300))
            listScheduled = false
            guard connections.contains(where: { $0.device != nil }) else { return }
            let projects = HostOut.projects(self)
            for connection in connections where connection.device != nil { connection.show(projects) }
        }
    }
}

nonisolated struct HostRefusal: Error, Equatable, Sendable {
    var words: String
    init(_ words: String) { self.words = words }
    static let goneProject = HostRefusal("That project isn't on this machine any more.")
    static let goneChat = HostRefusal("That chat isn't there any more.")
    static let notWaiting = HostRefusal("That question was already answered, or the agent moved on.")
}

// MARK: - As a device sees it

@MainActor
enum HostOut {
    static func projects(_ center: HostCenter) -> RemoteProjects {
        RemoteProjects(center.projects.map { project in
            let threads = center.threads(of: project.id)
            let shown = threads.filter { !$0.record.isResolved } + threads.filter(\.record.isResolved).suffix(HostCenter.maxResolved)
            let coordinator = center.coordinator(of: project.id)
            return RemoteProject(id: project.id, name: project.name, folderLine: HostFiles.short(project.folder),
                                 needsYou: (shown + [coordinator].compactMap { $0 }).filter { group($0) == "needsYou" }.count,
                                 coordinator: coordinator.map(thread), threads: shown.map(thread))
        }, opensPorts: true, agents: center.agents.ready.map { RemoteAgent(kind: $0.kind.rawValue, name: $0.kind.name) }, linuxProgram: HostFiles.version,
           looksForAgents: center.agents.hasLooked ? nil : true, about: RemoteAbout(kind: .linux, route: nil))
    }

    static func group(_ chat: HostChat) -> String {
        if chat.record.isResolved { return "resolved" }
        if !chat.asks.isEmpty || chat.failure != nil { return "needsYou" }
        if chat.isBusy { return "working" }
        return chat.record.isUnseen && !chat.record.isCoordinator ? "review" : "idle"
    }

    static func thread(_ chat: HostChat) -> RemoteThread {
        let record = chat.record
        var out = RemoteThread(id: record.key, label: chat.label, title: record.title, agent: record.kind.rawValue, agentName: record.kind.name,
                               group: group(chat), line: line(chat), since: chat.turnStartedAt ?? record.updatedAt,
                               question: chat.asks.first.map { "\(record.key.uuidString)|\($0.id)" })
        if record.isUnseen { out.isUnseen = true }
        out.branch = record.branch
        return out
    }

    /// In the Mac's own words (`ProjectThreadsModel`).
    static func line(_ chat: HostChat) -> String {
        if let ask = chat.asks.first { return "Needs you · " + HostText.line(ask.question?.text ?? ask.toolCall.title, limit: 160) }
        if let failure = chat.failure { return HostText.line(failure, limit: 160) }
        if chat.record.isResolved { return chat.record.resolvedNote ?? "Resolved" }
        if chat.isStarting { return "Starting…" }
        if chat.isBusy { return chat.turnStartedAt == nil ? "Working in the background…" : "Working…" }
        if let report = chat.record.latestReport { return HostText.line(report, limit: 160) }
        let words = HostText.line(chat.lastWords, limit: 160)
        return words.isEmpty ? "Asleep · a message wakes it" : words
    }

    static func chat(_ chat: HostChat) -> RemoteChat {
        let record = chat.record
        let started = chat.turnStartedAt
        let status = !chat.asks.isEmpty ? "needsYou" : chat.failure != nil ? "failed" : chat.isStarting ? "starting" : chat.isBusy ? "working"
            : chat.isAwake ? "ready" : "resting"
        var state = RemoteChatState(title: record.title, agent: record.kind.rawValue, agentName: record.kind.name, isCoordinator: record.isCoordinator,
                                    status: status, line: status == "resting" && !record.isResolved ? "Asleep · a message wakes it" : line(chat),
                                    turnSeconds: started.map { max(0, Date().timeIntervalSince($0)) },
                                    turn: started.map { Int($0.timeIntervalSinceReferenceDate * 1000) },
                                    waiting: record.waiting.filter { !$0.isHidden && $0.from == nil }.map(\.text),
                                    ask: chat.asks.first.map { ask(chat, $0) }, asksMore: max(0, chat.asks.count - 1))
        if record.isUnseen { state.isUnseen = true }
        if chat.wentWell { state.wentWell = true }
        state.steps = chat.steps
        return RemoteChat(id: record.key, project: record.project, revision: 1, state: state, entries: record.entries, isCut: record.hasDropped).fitted()
    }

    private static func ask(_ chat: HostChat, _ request: AgentChatPermissionRequest) -> RemoteAsk {
        var ask = RemoteAsk(id: request.id, tool: HostChat.tool(request.toolCall), options: request.options.map { .init(id: $0.id, name: $0.name, kind: $0.kind) },
                            question: request.question, form: request.form)
        if chat.isOwnQuestion(request) { ask.holdsTurn = false }
        if request.isHeld { ask.isHeld = true }
        // What is asked goes whole, or says that it isn't (as `RemoteOut.ask` on a Mac).
        let call = request.toolCall
        ask.tool.detail = call.detail
        ask.tool.input = call.input
        if call.isInputCut || call.areChangesCut { ask.tool.isCut = true }
        ask.tool.putPlanInDetail()
        return ask
    }
}
