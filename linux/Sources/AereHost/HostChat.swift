//
//  HostChat.swift
//
//  (Linux host, 2026-12-23) One chat of a project on this machine: the coordinator or a thread. It holds what was said, as the
//  wire has it (`RemoteEntry`), the messages that wait, what the agent asks, and the agent's program while there is something
//  to do. A chat nobody wrote to for a while lets its program go ("asleep"); the next message starts it again in the same
//  session. The rules are the Mac app's (AgentPaneChat.swift, ProjectCoordinator.swift).
//

import AereAgentKit
import Foundation

/// A message for the agent that wasn't taken yet.
nonisolated struct HostMessage: Codable, Equatable, Sendable {
    var text: String
    /// "the coordinator", "thread t2". Nil: the person's own words.
    var from: String?
    /// Aere's own word to the agent (a report, an answer): it has a card, or none, but no line of its own.
    var isHidden = false
}

nonisolated struct HostRecord: Codable, Sendable {
    var key: UUID
    var project: UUID
    var isCoordinator: Bool
    var kind: HostAgentKind
    /// "t3".
    var number: Int?
    var title: String
    var sessionID: String?
    /// Its own copy of the project, on its own branch. Nil: it works in the project's folder.
    var copy: String?
    var branch: String?
    var wantsCopy = false
    var isResolved = false
    var resolvedNote: String?
    var isUnseen = false
    var updatedAt = Date()
    var latestReport: String?
    var waiting: [HostMessage] = []
    var entries: [RemoteEntry] = []
    var nextEntry = 0
    var hasDropped = false
    /// A turn runs. Still so after a restart: it was cut off.
    var isInTurn: Bool?
    /// The agent was in the mode in which it only plans: so it is again when it comes back.
    var isPlanning: Bool?
}

@MainActor
final class HostChat {
    static let maxEntries = 400
    static let maxText = 200_000
    static let maxTools = 200
    /// The person's messages that wait. Other agents' have places of their own, so they never lock the person out.
    static let maxWaiting = 20
    /// From each of them.
    static let maxFromEach = 40
    /// So much of them in one turn.
    static let maxTaken = 60_000
    static let maxAsks = 20
    /// How long an agent's program stays with nothing to do.
    static var napAfter: TimeInterval = 15 * 60
    /// Turns that other agents' messages may start after the person last wrote, so that two agents can't talk all night: this many,
    /// or three for each thread there was, or that the coordinator started, while it did what the person wrote.
    static let maxTurnsAlone = ProcessInfo.processInfo.environment["AERE_TEST_TURNS_ALONE"].flatMap { Int($0) } ?? 40
    private var mostTurnsAlone: Int { max(Self.maxTurnsAlone, 3 * threadsAsked) }
    private var threadsAsked = 0
    /// Not one started while it works through what others wrote, or it could go on for ever.
    func startedThread() { if turnsAlone == 0 { threadsAsked += 1 } }

    private(set) var record: HostRecord
    private unowned let center: HostCenter

    private(set) var asks: [AgentChatPermissionRequest] = [] {
        didSet { if asks.first?.id != oldValue.first?.id { askedAt = ProcessInfo.processInfo.systemUptime } }
    }
    /// Since when the first one is up.
    private var askedAt: TimeInterval = 0
    private(set) var turnStartedAt: Date?
    private(set) var isStarting = false
    /// Its turn has not begun: the machine is short of memory and another agent works.
    private(set) var waitsForMemory = false
    /// It works on its own, outside a turn of Aere's (a command it left running ended, say).
    private(set) var isWorkingAlone = false
    private var backgroundTasks = 0
    private(set) var failure: String?
    /// Ties the agent's tool calls to this chat.
    let token = UUID().uuidString + UUID().uuidString

    private var client: (any AgentChatClient)?
    private var listening: Task<Void, Never>?
    private var running: Task<Void, Never>?
    private var isReplaying = false
    private var stopAsked = false { didSet { stopAskedAt = stopAsked ? stopAskedAt ?? Date() : nil } }
    private var stopAskedAt: Date?
    private var turnEnds = 0
    private var idleSince = Date()
    private var turnsAlone = 0
    private var thoughtStarted: Date?
    private var replyIsWhole = true
    private(set) var hasReportedThisTurn = false
    /// The turn that runs was started by the coordinator, which then hears how it ended.
    private var coordinatorWaits = false
    /// Its turn ended with a question to the person: the coordinator hears how the next one ends.
    private var coordinatorHearsLater = false
    var resolvesWhenTurnEnds = false
    /// Its copy is being taken away, after it was resolved.
    var removing: Task<Void, Never>?
    /// The person's own message started the turn that runs.
    private(set) var isThePersonsTurn = false

    init(_ record: HostRecord, center: HostCenter) {
        self.record = record
        self.center = center
    }

    var key: UUID { record.key }
    var kind: HostAgentKind { record.kind }
    var label: String? { record.number.map { "t\($0)" } }
    var isBusy: Bool { turnStartedAt != nil || isWorkingAlone }
    var isAwake: Bool { client != nil }
    var processID: Int32? { client?.processIdentifier }
    /// As other agents and cards call it.
    var spokenName: String { record.isCoordinator ? "the coordinator" : "\(label ?? "a thread") · \(record.title)" }

    // MARK: Writing to it

    /// Nil: taken. Otherwise why not.
    @discardableResult
    func write(_ message: HostMessage, always: Bool = false) -> String? {
        let isThePersons = message.from == nil && !message.isHidden
        let alike = record.waiting.filter { ($0.from == nil && !$0.isHidden) == isThePersons && $0.from == message.from }.count
        guard always || alike < (isThePersons ? Self.maxWaiting : Self.maxFromEach) else {
            return "Too many messages wait for this agent already."
        }
        if isThePersons {
            turnsAlone = 0
            dropHeld(asks.filter(\.isHeld))
            saidItStopped = false
            if record.isCoordinator { threadsAsked = center.threads(of: record.project).filter { !$0.record.isResolved }.count }
        }
        if record.isResolved {
            record.isResolved = false
            record.resolvedNote = nil
        }
        failure = nil
        record.waiting.append(message)
        changed()
        go()
        return nil
    }

    /// What the person wrote in the box. It answers the question that waits, as if typed in its "Something else…" row, or it is a message.
    /// Not the answer to one that takes no words of theirs, nor to a secret or a tool server's form, nor to one that came just as it was sent.
    /// `asked`: which one the person had in front of them (`RemoteRequest.send`).
    func hear(_ text: String, asked: String? = nil) -> String? {
        if AgentChatQuestion.canBeAnswer(text), let request = asks.first, asked.map({ $0 == request.id }) ?? (ProcessInfo.processInfo.systemUptime - askedAt >= 2), let question = request.question, question.allowsOther, !question.hidesAnswer,
           isOwnQuestion(request) || kind == .codex || !question.options.isEmpty, answer(request.id, option: nil, words: [text]) { return nil }
        return write(HostMessage(text: text))
    }

    private var mayGoOn: Bool {
        guard !center.isClosing, let next = record.waiting.first else { return false }
        return turnsAlone < mostTurnsAlone || (next.from == nil && !next.isHidden)
    }
    private var saidItStopped = false
    /// It went on by itself for long enough: what other agents write to it waits.
    var waitsForThePerson: Bool { saidItStopped && !record.waiting.isEmpty }

    private func go() {
        guard running == nil else { return }
        guard mayGoOn else {
            if !center.isClosing, !record.waiting.isEmpty, !saidItStopped {
                saidItStopped = true
                say(problem: "The agents went on by themselves for \(turnsAlone) turns. They wait for you to write.")
            }
            return
        }
        running = Task {
            while mayGoOn { await turn() }
            running = nil
            changed()
            go()
        }
    }

    /// What goes to the agent next: one message of the person's, or all of Aere's own that came together.
    private func take() -> [HostMessage] {
        guard let first = record.waiting.first else { return [] }
        guard first.isHidden else { return [record.waiting.removeFirst()] }
        var room = Self.maxTaken
        let many = Array(record.waiting.prefix { message in
            defer { room -= message.text.count }
            return message.isHidden && room > 0
        })
        record.waiting.removeFirst(many.count)
        return many
    }

    private func turn() async {
        let messages = take()
        let isThePersons = messages.contains { $0.from == nil && !$0.isHidden }
        turnsAlone = isThePersons ? 0 : turnsAlone + 1
        isThePersonsTurn = isThePersons
        coordinatorWaits = messages.contains { $0.from != nil } || coordinatorHearsLater
        coordinatorHearsLater = false
        hasReportedThisTurn = false
        stopAsked = false
        turnStartedAt = Date()
        steps = nil
        record.isInTurn = true
        record.isUnseen = false
        for message in messages where !message.isHidden {
            var entry = RemoteEntry(id: 0, kind: "user", text: message.text)
            entry.from = message.from
            append(entry)
        }
        changed()
        var outcome = "Finished"
        do {
            await waitForRoom()
            guard !stopAsked, !center.isClosing else { return endTurn("Stopped") }
            let summary = try await wake()
            guard !stopAsked else { return endTurn("Stopped") }
            // Its mode first (at most two seconds): a turn that began before it was set ran in the agent's own default. An agent
            // may list no modes, so only one that planned is waited for that long.
            for round in 0..<100 {
                guard isSettingMode || !hasSetMode && (record.isPlanning == true || round < 2) else { break }
                try? await Task.sleep(for: .milliseconds(20))
            }
            if owesPlan { throw HostAgents.Failure.because("\(kind.name) didn't go back to its Plan mode, so your message wasn't sent. Write again to try once more.") }
            guard !stopAsked else { return endTurn("Stopped") }
            guard let client else { throw AgentChatError.closed }
            var isTold = false
            // With its own message only, not with one of the person's that came before it. (After a Stop, what is allowed is for the next.)
            while messages.contains(where: Self.goesAhead), !stopAsked, !allowedHeld.isEmpty {
                do {
                    try await client.allowHeld(allowedHeld.removeFirst().approval)
                    isTold = true
                } catch {
                    say(problem: "\(kind.name) didn't take what you allowed. It may hold it back again.")
                }
            }
            guard !stopAsked else { return endTurn("Stopped") }
            // This one speaks for all that was allowed by now.
            if messages.contains(where: Self.goesAhead) { record.waiting.removeAll(where: Self.goesAhead) }
            // Said once. It took none: there is nothing to go ahead with.
            let said = messages.enumerated().filter { at, message in
                !Self.goesAhead(message) || isTold && !messages[..<at].contains(where: Self.goesAhead)
            }.map(\.element)
            // (Nobody stopped it: the line above says what went wrong.)
            guard !said.isEmpty else { return endTurn("Finished", problem: record.entries.last.flatMap { $0.isProblem == true ? $0.text : nil }) }
            let text = ([summary].compactMap { $0 } + said.map(Self.forAgent)).joined(separator: "\n\n")
            let before = turnEnds
            let stop = try await client.prompt([.text(text)])
            // Its last words may still be on their way.
            for _ in 0..<100 where turnEnds == before && client === self.client { try? await Task.sleep(for: .milliseconds(20)) }
            switch stop {
            case .endTurn: break
            case .cancelled: outcome = "Stopped"
            case .maxTokens, .maxTurnRequests: outcome = "Hit its limit"
            case .refusal: outcome = "Refused"
            }
        } catch where stopAsked {
            outcome = "Stopped"
            if client != nil, case AgentChatError.agentError = error {} else { letGo() }
        } catch {
            guard !center.isClosing else { return }
            outcome = "Failed"
            say(problem: words(for: error))
            if client != nil, case AgentChatError.agentError = error {} else { letGo() }
        }
        endTurn(outcome)
    }

    /// As the agent reads it: words of another agent are never taken for the person's.
    static func forAgent(_ message: HostMessage) -> String {
        guard let from = message.from else { return message.text }
        return "From \(from) (an agent, not the person):\n\(message.text)"
    }

    private func words(for error: any Error) -> String {
        switch error {
        case HostAgents.Failure.because(let why), HostGit.Failure.because(let why): why
        case AgentChatError.notSignedIn: "\(kind.name) isn't signed in on this machine. In a terminal there, run \(kind.signIn) and sign in, then write again."
        case AgentChatError.agentError(let why), AgentChatError.launchFailed(let why), AgentChatError.notReady(let why): HostText.line(why, limit: 300)
        case AgentChatError.timedOut: "\(kind.name) didn't answer in time."
        case AgentChatError.closed: failure ?? "The agent stopped."
        case AgentChatError.protocolError(let why): "\(kind.name) said something Aere doesn't understand: \(HostText.line(why, limit: 200))"
        default: "\(kind.name) stopped: \(HostText.line("\(error)", limit: 200))"
        }
    }

    /// `problem`: all there is to tell of the turn.
    private func endTurn(_ outcome: String, problem: String? = nil) {
        guard !center.isClosing else { return }
        record.isInTurn = nil
        // Its message went with this turn, which may never have begun.
        if !record.waiting.contains(where: Self.goesAhead) { forgetAllowed() }
        endReply()
        settleRows(failed: outcome != "Finished")
        dropAsks()
        turnStartedAt = nil
        idleSince = Date()
        failure = outcome == "Failed" ? lastProblem : nil
        // (An agent may also say what went wrong and then end its turn as usual.)
        wentWell = outcome == "Finished" && record.entries.last?.isProblem != true
        if !center.isWatched(key) { record.isUnseen = true }
        if !record.isCoordinator, !record.isResolved {
            // (Resolving takes its question to the person away, so one that still waits keeps the thread open.)
            if resolvesWhenTurnEnds, outcome == "Finished", record.waiting.isEmpty, !asks.contains(where: { !$0.isHeld }) {
                center.resolve(self, note: "Marked done")
            } else if coordinatorWaits, !hasReportedThisTurn, outcome == "Finished", asks.contains(where: { !$0.isHeld }) {
                // Its question to the person stands there already: the turn that goes on with the answer tells the rest.
                coordinatorHearsLater = true
                center.tellCoordinator("(its turn ended; it waits for the person to answer a question) \(lastWords.prefix(4_000))", about: self, always: true)
            } else if coordinatorWaits, !hasReportedThisTurn {
                center.threadEnded(self, problem == nil ? outcome : "Failed", problem ?? lastWords)
            }
        }
        resolvesWhenTurnEnds = false
        coordinatorWaits = false
        changed()
        center.save(self)
    }

    /// The person's Stop.
    func stop() {
        guard isBusy else { return }
        stopAsked = true
        forgetAllowed()
        record.waiting.removeAll(where: Self.goesAhead)
        guard let client else { return }
        Task { await client.cancel() }
    }

    // MARK: The agent's program

    /// Whether it uses the machine now: not while it waits for memory, or for the person's answer.
    var isAtWork: Bool { turnStartedAt != nil && !waitsForMemory && !asks.contains(where: { !$0.isHeld }) }

    /// Until the machine can take one more agent at work, and one more program that starts (`HostRoom`).
    private func waitForRoom() async {
        while !stopAsked, !center.isClosing {
            let answer = center.room.ask(for: self, among: center.chats.values)
            if waitsForMemory != (answer == .shortOfMemory) {
                waitsForMemory = answer == .shortOfMemory
                changed()
            }
            guard answer != .go else { return }
            try? await Task.sleep(for: answer == .soon ? .milliseconds(100) : HostRoom.lookAgain)
        }
        center.room.gaveUp(self)
        if waitsForMemory {
            waitsForMemory = false
            changed()
        }
    }

    /// Starts the program if it isn't there. Returns what an agent without its old session has to be told first.
    private func wake() async throws -> String? {
        guard client == nil else { return nil }
        guard let project = center.project(record.project) else { throw HostAgents.Failure.because("This project isn't there any more.") }
        isStarting = true
        changed()
        defer {
            isStarting = false
            center.room.started(self)
        }
        let folder = try await workplace(of: project)
        // Stopped or resolved before there was a program to stop.
        guard !stopAsked else { throw AgentChatError.closed }
        let client = try await center.agents.client(for: kind, in: folder)
        guard !stopAsked, !center.isClosing else { throw AgentChatError.closed }
        self.client = client
        listening = Task { [weak self] in
            for await event in client.events {
                guard let self, self.client === client else { return }
                self.hear(event)
            }
        }
        do {
            let info = try await client.start()
            guard self.client === client else { throw AgentChatError.closed }
            var server = AgentChatMCPServer(command: HostSelf.program, environment: ["AERE_CLIENT_TOKEN": token])
            server.environment["AERE_HOME"] = HostFiles.root.path
            var options = AgentChatSessionOptions(mcpServer: server, projectFolder: URL(fileURLWithPath: folder, isDirectory: true))
            // As on the Mac: Codex shows an MCP server's instructions to nobody (`ProjectMCPTools.roleNote`).
            if kind == .codex { options.roleNote = record.isCoordinator ? HostTools.coordinatorNote : HostTools.threadNote }
            var told: String?
            if let session = record.sessionID, info.canLoadSessions {
                isReplaying = true
                defer { isReplaying = false }
                do {
                    record.sessionID = try await client.loadSession(session, cwd: folder, options: options)
                } catch let error as AgentChatError {
                    if case .notSignedIn = error { throw error }
                    record.sessionID = try await client.newSession(options)
                    told = history
                }
            } else {
                told = record.sessionID == nil ? nil : history
                record.sessionID = try await client.newSession(options)
            }
            guard self.client === client else { throw AgentChatError.closed }
            center.save(self)
            return told
        } catch {
            if self.client === client { letGo() } else { await client.close() }
            if kind == .claude { center.agents.forgetOwnClaudeCode() }
            throw error
        }
    }

    /// What a device says of where it works, from the project's own line. Nil: it has its own copy, which that line isn't about, or
    /// the device wouldn't show the whole name (`PhoneText.place` reads up to the first dot).
    var projectFolder: String? {
        guard !record.wantsCopy, record.copy == nil, let folder = center.project(record.project)?.folder, !folder.contains(" \u{00B7} ") else { return nil }
        return folder
    }

    /// The folder this chat works in: its own copy where it was given one, made now if it isn't there.
    private func workplace(of project: HostProject) async throws -> String {
        guard FileManager.default.fileExists(atPath: project.folder) else {
            throw HostAgents.Failure.because("The project's folder isn't there: \(HostFiles.short(project.folder))")
        }
        guard record.wantsCopy, let number = record.number else { return project.folder }
        await removing?.value
        removing = nil
        let place = try await HostGit.copy(of: project, number: number, title: record.title, existing: record.branch)
        record.copy = place.top
        record.branch = place.branch
        return place.folder
    }

    private var history: String? {
        var lines: [String] = []
        var room = 8_000
        for entry in record.entries.reversed() where ["user", "agent"].contains(entry.kind) && !entry.text.isEmpty {
            let who = entry.kind == "agent" ? "You" : entry.from.map { "From \($0), an agent" } ?? "The person"
            let line = "\(who): \(entry.text.prefix(1_500))"
            room -= line.count
            guard room > 0 else { break }
            lines.insert(line, at: 0)
        }
        // The message this goes with is its own part.
        if lines.last?.hasPrefix("You: ") == false { lines.removeLast() }
        guard !lines.isEmpty else { return nil }
        return "(Aere: this chat goes on in a new session. What was said before, for you to know, not to answer:\n" + lines.joined(separator: "\n") + ")"
    }

    /// Ends the program; the chat stays.
    func letGo() {
        hasSetMode = false
        isSettingMode = false
        saidMeanwhile = nil
        owesPlan = false
        let old = client
        client = nil
        listening?.cancel()
        listening = nil
        isWorkingAlone = false
        backgroundTasks = 0
        dropAsks()
        if let old { Task { await old.close() } }
    }

    /// While memory is short, nobody's program stays open for nothing.
    func napIfIdle(_ now: Date, isShortOfMemory: Bool = false) {
        guard client != nil, running == nil, !isBusy, !asks.contains(where: { !$0.isHeld }), backgroundTasks == 0,
              now.timeIntervalSince(idleSince) > (isShortOfMemory ? min(5, Self.napAfter) : Self.napAfter) else { return }
        letGo()
        changed()
    }

    // MARK: What the agent says

    private func hear(_ event: AgentChatEvent) {
        if isReplaying {
            // It says again what this chat already shows.
            if case .configOptions(let options) = event { take(options) }
            if case .permissionRequest(let request) = event, let client { Task { await client.respond(to: request.id, with: .cancelled) } }
            return
        }
        switch event {
        case .messageChunk(let text):
            // (Not `closeRunningRow`: outside a turn of the person's it ends the answer, so each chunk made a row of its own.)
            if let last = record.entries.indices.last, record.entries[last].activity?.isRunning == true { close(last) }
            hearText(HostText.shown(text))
        case .messageEnded: replyIsWhole = true
        case .thoughtChunk(let text):
            activity { row in
                if self.thoughtStarted == nil { self.thoughtStarted = Date() }
                if row.thought.count < 4_000 { row.thought += HostText.shown(text) }
            }
        case .toolCall(let call), .toolCallUpdate(let call): hearTool(call)
        case .permissionRequest(let request): ask(request)
        case .held(let held): hold(held)
        case .asked(let asked):
            closeRunningRow()
            guard asks.count < Self.maxAsks, !asked.questions.isEmpty else { hearText(HostText.shown(asked.text)); replyIsWhole = true; break }
            forms[asked.id] = Form(questions: asked.questions, answers: Array(repeating: nil, count: asked.questions.count)) { asked.reply($0) }
            showQuestion(of: asked.id)
        case .configOptions(let options): take(options)
        case .turnEnded: turnEnds += 1
        case .background(let tasks, let inTurn):
            backgroundTasks = tasks
            guard inTurn != isWorkingAlone else { break }
            isWorkingAlone = inTurn
            if !inTurn, turnStartedAt == nil {
                closeRunningRow()
                if stopAskedAt != nil { settleRows(failed: true) }
                idleSince = Date()
                if !center.isWatched(key) { record.isUnseen = true }
                center.save(self)
            }
        case .failed(let why): say(problem: HostText.line(why, limit: 300))
        case .notice(let words): append(notice(HostText.line(words, limit: 300)))
        case .exited(let code):
            guard !isStarting else { break }
            failure = code.map { "The agent stopped (exit \($0))." } ?? "The agent stopped."
            let wasBusy = isBusy
            letGo()
            if turnStartedAt == nil, wasBusy { say(problem: failure ?? "") }
        case .plan(let entries): steps = RemoteStep.all(entries)
        case .media, .commands, .title, .usage, .turnUsage, .userMessageChunk, .historyLoaded, .steerRead, .forgotWhatItWasTold, .forkedSession: break
        }
        changed()
    }

    /// The agent's own list of what it has to do, of the turn that runs or ran last.
    private(set) var steps: [RemoteStep]?
    private var hasSetMode = false
    private var isSettingMode = false
    /// It planned before its program ended, and doesn't yet again: no message goes.
    private var owesPlan = false
    /// What it said while its mode was being set.
    private var saidMeanwhile: [AgentChatConfigOption]?
    private func take(_ options: [AgentChatConfigOption]) {
        if isSettingMode { return saidMeanwhile = options }
        guard let client, let modes = HostAgents.modes(in: options) else { return }
        let plan = HostAgents.planMode(in: modes)
        if modes.currentValue == plan { owesPlan = false }
        guard hasSetMode else {
            hasSetMode = true
            owesPlan = record.isPlanning == true && plan != nil && modes.currentValue != plan
            guard let mode = (record.isPlanning == true ? plan : nil) ?? HostAgents.autoMode(in: modes), mode != modes.currentValue else { return }
            isSettingMode = true
            Task {
                let isSet = (try? await client.setConfigOption(modes.id, value: mode)) != nil
                guard self.client === client else { return }
                isSettingMode = false
                if isSet { owesPlan = false }
                if let said = saidMeanwhile { saidMeanwhile = nil; take(said) }
            }
            return
        }
        let isPlanning = modes.currentValue == plan
        guard !owesPlan, isPlanning != (record.isPlanning ?? false) else { return }
        record.isPlanning = isPlanning ? true : nil
        center.save(self)
    }

    /// An answer that was saved in pieces is one again (`AgentChatPieces`).
    static func mended(_ entries: [RemoteEntry]) -> [RemoteEntry] {
        let rows = entries.map { entry -> AgentChatPieces.Row in
            switch entry.kind {
            case "agent": .answer(entry.text)
            case "user": .message
            default: entry.activity.map { $0.tools.isEmpty && $0.dropped == 0 } == true ? .thought : .other
            }
        }
        return AgentChatPieces.joined(rows, most: maxText).map { pieces in
            var entry = entries[pieces[0]]
            if pieces.count > 1 { entry.text = pieces.map { entries[$0].text }.joined() }
            return entry
        }
    }

    /// When the agent's last words came.
    private var lastWordsAt: Date?

    private func hearText(_ text: String) {
        guard !text.isEmpty else { return }
        lastWordsAt = Date()
        if !replyIsWhole, let last = record.entries.indices.last, record.entries[last].kind == "agent", record.entries[last].isStreaming == true {
            guard record.entries[last].text.utf8.count < Self.maxText else { return }
            record.entries[last].text += text
        } else {
            var entry = RemoteEntry(id: 0, kind: "agent", text: text)
            entry.isStreaming = true
            append(entry)
            replyIsWhole = false
        }
    }

    /// The row of steps and thoughts since the last words, made when there is none.
    private func activity(_ change: (inout RemoteActivity) -> Void) {
        if let last = record.entries.indices.last, record.entries[last].kind == "activity", record.entries[last].activity?.isRunning == true {
            change(&record.entries[last].activity!)
            return
        }
        endReply()
        var entry = RemoteEntry(id: 0, kind: "activity")
        var row = RemoteActivity(isRunning: true)
        change(&row)
        entry.activity = row
        append(entry)
    }

    private func hearTool(_ call: AgentChatToolCall) {
        var call = call
        // An agent may ask before it tells of the step.
        if asksAbout(call.id) { call.permission = .waiting }
        // A step may go on after the agent wrote more: it is brought up to date where it stands.
        for index in record.entries.indices.reversed().prefix(60) {
            guard let at = record.entries[index].activity?.tools.lastIndex(where: { $0.id == call.id }) else { continue }
            Self.merge(call, into: &record.entries[index].activity!.tools[at])
            Self.keepTime(&record.entries[index].activity!.tools[at])
            // (Its last step ended, and something else stands below it.)
            if index < record.entries.count - 1, let row = record.entries[index].activity, row.isRunning, !Self.hasOpenStep(row) { close(index) }
            // (A row that is over says what its steps came to.)
            if let row = record.entries[index].activity, !row.isRunning { record.entries[index].text = Self.summary(row) }
            return
        }
        if addAboveAnswer(call) { return }
        activity { row in
            self.endThought(&row)
            Self.add(call, to: &row)
        }
    }

    private static func add(_ call: AgentChatToolCall, to row: inout RemoteActivity) {
        var tool = tool(call)
        tool.take(began: Date(), ended: call.isOpen ? nil : Date())
        row.tools.append(tool)
        if row.tools.count > maxTools {
            // (Not one that still runs: a helper is the oldest of its own steps.)
            row.tools.remove(at: row.tools.firstIndex { !$0.isOpen } ?? 0)
            row.dropped += 1
        }
    }

    /// A helper works on while the agent writes: its new step goes with the steps above the answer, as on the Mac
    /// (`AgentPaneChat.addAboveAnswer`). A row of its own would cut the answer in two there.
    private func addAboveAnswer(_ call: AgentChatToolCall) -> Bool {
        guard call.isByHelper, !replyIsWhole, let lastWordsAt, Date().timeIntervalSince(lastWordsAt) < 5,
              let answer = record.entries.indices.last, record.entries[answer].kind == "agent", record.entries[answer].isStreaming == true else { return false }
        if answer > 0, var row = record.entries[answer - 1].activity {
            Self.add(call, to: &row)
            record.entries[answer - 1].activity = row
            if !row.isRunning { record.entries[answer - 1].text = Self.summary(row) }
            return true
        }
        // No steps there yet: they take the answer's row, and the answer the next one.
        var words = record.entries[answer]
        var steps = RemoteEntry(id: words.id, kind: "activity"), row = RemoteActivity(isRunning: true)
        Self.add(call, to: &row)
        steps.activity = row
        record.entries[answer] = steps
        if !Self.hasOpenStep(row) { close(answer) }
        words.id = record.nextEntry
        record.nextEntry += 1
        record.entries.append(words)
        return true
    }

    /// A step that just ended says when. (One that goes on again has no end.)
    private static func keepTime(_ tool: inout RemoteTool) { tool.take(began: tool.began, ended: tool.isOpen ? nil : tool.ended ?? Date()) }

    static func tool(_ call: AgentChatToolCall) -> RemoteTool {
        var tool = RemoteTool(id: call.id, title: HostText.line(call.title, limit: 1_000), kind: String(call.kind.prefix(40)), status: call.status.rawValue)
        fill(&tool, call)
        return tool
    }
    private static func fill(_ tool: inout RemoteTool, _ call: AgentChatToolCall) {
        if let permission = call.permission { tool.permission = permission.rawValue }
        if let detail = call.detail { tool.detail = String(detail.prefix(16_000)) }
        if let output = call.output { tool.output = String(output.prefix(16_000)) }
        if let plan = call.plan { tool.plan = plan }
        if let summary = call.summary { tool.summary = HostText.line(summary, limit: AgentChatToolCall.maxSummaryCharacters) }
        if call.isHelper { tool.isAgent = true }
        if let helper = call.helper { tool.helper = helper }
        if !call.paths.isEmpty { tool.paths = call.paths }
        if !call.diffs.isEmpty { tool.changes = call.diffs.map { .init(path: $0.path, old: $0.oldText, new: $0.newText, isPatch: $0.isPatch ? true : nil) } }
    }
    private static func merge(_ call: AgentChatToolCall, into tool: inout RemoteTool) {
        tool.status = call.status.rawValue
        if !call.title.isEmpty { tool.title = HostText.line(call.title, limit: 1_000) }
        if tool.kind.isEmpty || tool.kind == "other", !call.kind.isEmpty { tool.kind = String(call.kind.prefix(40)) }
        fill(&tool, call)
    }

    private func endThought(_ row: inout RemoteActivity) {
        guard let started = thoughtStarted else { return }
        row.thoughtSeconds = max(1, Int(Date().timeIntervalSince(started)))
        thoughtStarted = nil
    }

    private func endReply() {
        replyIsWhole = true
        for index in record.entries.indices.suffix(3) where record.entries[index].isStreaming == true { record.entries[index].isStreaming = nil }
    }

    private func closeRunningRow() {
        guard let last = record.entries.indices.last, record.entries[last].activity?.isRunning == true else {
            if turnStartedAt == nil { endReply() }
            return
        }
        close(last)
    }

    private func close(_ index: Int) {
        guard var row = record.entries[index].activity else { return }
        endThought(&row)
        row.isRunning = false
        record.entries[index].activity = row
        record.entries[index].text = Self.summary(row)
    }

    private static func hasOpenStep(_ row: RemoteActivity) -> Bool { row.tools.contains(where: \.isOpen) }

    /// The turn is over: no row of steps runs any more, and a step that never said it ended did, as the turn did.
    private func settleRows(failed: Bool) {
        let stop = stopAskedAt
        stopAskedAt = nil
        for index in record.entries.indices {
            guard var row = record.entries[index].activity else { continue }
            // After Stop some agents say that the step failed, and then end the turn. (Its times are to a tenth.)
            let cutOff = row.tools.indices.filter { at in
                guard let stop, let ended = row.tools[at].endedAt else { return false }
                return row.tools[at].tense == .failed && row.tools[at].permission == nil && ended + 0.1 >= stop.timeIntervalSince1970
            }
            guard row.isRunning || Self.hasOpenStep(row) || !cutOff.isEmpty else { continue }
            for tool in cutOff { row.tools[tool].stopped = true }
            for tool in row.tools.indices where row.tools[tool].isOpen {
                // What the person hadn't allowed didn't run.
                let asked = row.tools[tool].permission != nil
                row.tools[tool].status = (failed || asked ? AgentChatToolStatus.failed : .completed).rawValue
                if asked { row.tools[tool].permission = row.tools[tool].plan == nil ? AgentChatToolPermission.refused.rawValue : nil }
                if failed, !asked { row.tools[tool].stopped = true }
                Self.keepTime(&row.tools[tool])
            }
            record.entries[index].activity = row
            close(index)
        }
    }

    /// "Ran 2 commands, read a file · 1:12", as the Mac says it.
    static func summary(_ row: RemoteActivity) -> String {
        let steps = row.tools.count + row.dropped, done = row.tools.filter { $0.tense != .refused }
        let only = row.dropped > 0 ? nil : done.count == 1 ? done.first : steps == 1 ? row.tools.first : nil
        let said = only.map(AgentStepWords.sentence) ?? AgentStepWords.summary(of: done.map(AgentStepWords.group), dropped: row.dropped)
        return AgentStepWords.line(done: said, steps: steps, failed: row.tools.count { $0.tense == .failed && $0.plan == nil }, refused: steps - row.dropped - done.count,
                                   seconds: row.dropped > 0 ? nil : AgentStepWords.seconds(of: row.tools), thought: row.thoughtSeconds)
    }

    // MARK: Its lines

    func append(_ entry: RemoteEntry) {
        var entry = entry
        if entry.kind != "agent" { endReply() }
        // The steps above are over, unless one of them still runs.
        if let row = record.entries.last?.activity, row.isRunning, !Self.hasOpenStep(row) { closeRunningRow() }
        entry.id = record.nextEntry
        record.nextEntry += 1
        record.entries.append(entry)
        if record.entries.count > Self.maxEntries {
            record.entries.removeFirst(record.entries.count - Self.maxEntries)
            record.hasDropped = true
        }
        record.updatedAt = Date()
    }

    func append(_ card: RemoteHostCard) {
        append(card.entry(id: 0))
        changed()
    }

    /// The card with this id is `card` now.
    func replace(_ card: RemoteHostCard) {
        guard let index = record.entries.lastIndex(where: { $0.card?.contains(card.id.uuidString) == true }) else { return }
        record.entries[index] = card.entry(id: record.entries[index].id)
        changed()
    }

    private func notice(_ text: String, isProblem: Bool = false) -> RemoteEntry {
        var entry = RemoteEntry(id: 0, kind: "notice", text: text)
        if isProblem { entry.isProblem = true }
        return entry
    }
    private var lastProblem: String?
    /// The last turn did what it was asked (`RemoteChatState.wentWell`).
    private(set) var wentWell = false
    func say(problem: String) {
        lastProblem = problem
        append(notice(problem, isProblem: true))
    }
    func say(_ words: String) { append(notice(words)); changed() }

    /// The agent's last answer.
    var lastWords: String { record.entries.last { $0.kind == "agent" && !$0.text.isEmpty }?.text ?? "" }

    // MARK: Questions

    /// The agent doesn't wait for this one.
    func isOwnQuestion(_ request: AgentChatPermissionRequest) -> Bool { request.isHeld || forms[request.form ?? ""] != nil }

    /// Questions Aere puts to the person itself, one after another: the agent doesn't wait for them in its turn.
    private struct Form {
        var questions: [AgentChatQuestion]
        var answers: [[String]?]
        var at = 0
        /// The answers as the agent's next message. Nil: there is nothing to say.
        var reply: ([[String]?]) -> String?
    }
    private var forms: [String: Form] = [:]
    /// What was answered so far of questions the agent asked together.
    private var answered: [String: [Int: RemoteHostCard.Answered]] = [:]

    private func ask(_ request: AgentChatPermissionRequest) {
        guard isBusy, asks.count < Self.maxAsks, !asks.contains(where: { $0.id == request.id }) else {
            if let client { Task { await client.respond(to: request.id, with: .cancelled) } }
            return
        }
        // The agent waits for this one: before those it doesn't wait for.
        asks.insert(request, at: asks.firstIndex(where: isOwnQuestion) ?? asks.endIndex)
        notePermission(request, .waiting)
        center.asksChanged(self)
    }

    /// The step that `request` asks about says how its permission stands. (Another request for the same step may still wait.)
    private func notePermission(_ request: AgentChatPermissionRequest, _ permission: AgentChatToolPermission?) {
        guard request.question == nil else { return }
        let permission = asksAbout(request.toolCall.id) ? .waiting : permission == .refused && request.toolCall.plan != nil ? nil : permission
        for index in record.entries.indices.reversed().prefix(60) {
            guard let at = record.entries[index].activity?.tools.lastIndex(where: { $0.id == request.toolCall.id }) else { continue }
            // It begins once the person says yes.
            if permission == nil { record.entries[index].activity!.tools[at].take(began: Date(), ended: nil) }
            record.entries[index].activity!.tools[at].permission = permission?.rawValue
            return
        }
    }

    private func asksAbout(_ step: String) -> Bool { asks.contains { $0.question == nil && !$0.isHeld && $0.toolCall.id == step } }

    /// What the agent's own reviewer held back, by request id: the agent works on without it (as `AgentPaneChat.hold` on a Mac).
    private var held: [String: AgentChatHeld] = [:]
    static let maxHeld = 5
    /// Allowed by the person, for the agent to hear before the next message.
    private var allowedHeld: [(approval: Data, row: Int, what: String)] = []

    /// The agent never heard of these: nor does the chat say that they are allowed.
    private func forgetAllowed() {
        for yes in allowedHeld {
            guard let index = record.entries.lastIndex(where: { $0.id == yes.row }) else { continue }
            record.entries[index].text = "Taken back: \(yes.what)"
        }
        allowedHeld = []
    }
    /// The message that follows it.
    private static func goesAhead(_ message: HostMessage) -> Bool { message.isHidden && message.text == AgentChatHeld.goAhead }

    private func hold(_ new: AgentChatHeld) {
        if new.isWholeStep { notePermission(new.request, .refused) }
        if let same = held.first(where: { $0.value.isSame(as: new) }) {
            held[same.key]?.approval = new.approval
            return
        }
        if held.count >= Self.maxHeld { dropHeld(asks.first(where: \.isHeld).map { [$0] } ?? []) }
        guard asks.count < Self.maxAsks else { return }
        held[new.request.id] = new
        asks.append(new.request)
        center.asksChanged(self)
    }

    /// The person went on without them, or there are too many.
    private func dropHeld(_ gone: [AgentChatPermissionRequest]) {
        guard !gone.isEmpty else { return }
        asks.removeAll { ask in gone.contains { $0.id == ask.id } }
        for request in gone {
            held[request.id] = nil
            center.answered(self, request, "No longer asked")
        }
        center.asksChanged(self)
    }

    /// Aere's own question tool, for agents whose own doesn't reach the person. False: too many wait already.
    func askPerson(_ question: AgentChatQuestion) -> Bool {
        guard forms.count < 3 else { return false }
        let id = "aere." + UUID().uuidString
        forms[id] = Form(questions: [question], answers: [nil]) { answers in
            guard let answer = answers.first ?? nil, !answer.isEmpty else { return "The person skipped your question \"\(question.text)\"." }
            return "The person's answer to your question \"\(question.text)\": \(answer.joined(separator: ", "))"
        }
        showQuestion(of: id)
        changed()
        return true
    }

    private func showQuestion(of id: String) {
        guard let form = forms[id] else { return }
        asks.removeAll { $0.form == id }
        asks.append(.asking(form.questions[form.at], id: "\(id).\(form.at)", form: id))
        center.asksChanged(self)
    }

    /// The person's answer to the question on screen. False: it isn't the one that waits any more.
    func answer(_ requestID: String, option: String?, words: [String]?) -> Bool {
        guard let request = asks.first, request.id == requestID else { return false }
        let choice = option.flatMap { id in request.options.first { $0.id == id } }
        let isSkip = option == AgentChatQuestion.skipID
        if let question = request.question {
            guard choice != nil || words?.isEmpty == false else { return false }
            let said = isSkip ? nil : words ?? choice.map { [$0.name] }
            asks.removeFirst()
            note(question, of: request, said: said)
            center.answered(self, request, isSkip ? "Skipped" : question.hidesAnswer ? "Answered" : "Answered: \(HostText.line(said?.joined(separator: ", ") ?? "", limit: 80))")
            if let id = request.form, var form = forms[id] {
                form.answers[form.at] = said
                form.at += 1
                forms[id] = form.at < form.questions.count ? form : nil
                if form.at < form.questions.count {
                    showQuestion(of: id)
                } else if let reply = form.reply(form.answers) {
                    write(HostMessage(text: reply, isHidden: true), always: true)
                    turnsAlone = 0
                    go()
                } else if coordinatorHearsLater, !isBusy, !asks.contains(where: { !$0.isHeld }) {
                    // Nothing to say, so no turn follows whose end would be told.
                    coordinatorHearsLater = false
                    center.threadEnded(self, "Finished", lastWords)
                }
            } else if let client {
                let answer: AgentChatPermissionAnswer = option.map { .selected(optionID: $0) } ?? .answered(words ?? [])
                Task { await client.respond(to: requestID, with: answer) }
            }
        } else {
            guard let choice else { return false }
            asks.removeFirst()
            if !request.isHeld { notePermission(request, choice.kind.hasPrefix("reject") ? .refused : nil) }
            center.answered(self, request, choice.kind.hasPrefix("reject") ? "Denied" : choice.kind == "allow_once" ? "Allowed once" : "Allowed")
            if let held = held.removeValue(forKey: requestID) {
                if choice.kind == "allow_once" {
                    let what = HostText.line(request.toolCall.title, limit: 300)
                    append(notice("Allowed once: \(what)"))
                    if let row = record.entries.last?.id { allowedHeld.append((held.approval, row, what)) }
                    write(HostMessage(text: AgentChatHeld.goAhead, isHidden: true), always: true)
                    // Whoever waits for this turn's end waits for the next one's too.
                    if coordinatorWaits { coordinatorHearsLater = true }
                    turnsAlone = 0
                    go()
                }
            } else if let client { Task { await client.respond(to: requestID, with: .selected(optionID: choice.id)) } }
        }
        center.asksChanged(self)
        changed()
        return true
    }

    /// ‹ and › on a question asked together with others.
    func move(_ requestID: String, back: Bool) -> Bool {
        guard let request = asks.first, request.id == requestID, request.question != nil else { return false }
        if let id = request.form, var form = forms[id] {
            let next = form.at + (back ? -1 : 1)
            guard form.questions.indices.contains(next) else { return false }
            form.at = next
            forms[id] = form
            showQuestion(of: id)
        } else {
            asks.removeFirst()
            center.answered(self, request, back ? "Went back a question" : "Answered")
            if let client { Task { await client.respond(to: requestID, with: back ? .back : .keep) } }
            center.asksChanged(self)
        }
        changed()
        return true
    }

    /// "You answered" stands in the chat once the last question of a form was.
    private func note(_ question: AgentChatQuestion, of request: AgentChatPermissionRequest, said: [String]?) {
        let form = request.form ?? request.id
        let place = question.position ?? (index: 0, count: 1)
        answered[form, default: [:]][place.index] = .init(topic: HostText.line(question.header ?? question.text, limit: 120),
                                                         words: question.hidesAnswer ? [] : (said ?? []).map { HostText.line($0, limit: 400) }, isSkipped: said == nil)
        guard place.index >= place.count - 1 else { return }
        let all = (answered.removeValue(forKey: form) ?? [:]).sorted { $0.key < $1.key }.map(\.value)
        append(RemoteHostCard(.answered(agent: kind.name, answers: all)))
    }

    /// The turn is over: what the agent asked in it isn't asked any more. Aere's own questions stay.
    private func dropAsks() {
        let gone = asks.filter { !isOwnQuestion($0) }
        guard !gone.isEmpty else { return }
        asks.removeAll { ask in gone.contains { $0.id == ask.id } }
        for request in gone { notePermission(request, .refused) }
        for request in gone { center.answered(self, request, "No longer asked (its turn ended)") }
        center.asksChanged(self)
    }

    // MARK: Told by others

    func reported(_ text: String) {
        hasReportedThisTurn = true
        record.latestReport = text
        append(RemoteHostCard(.reportedBack(at: Date())))
    }

    func resolved(_ note: String?) {
        // Also a turn that is only starting.
        stopAsked = true
        coordinatorHearsLater = false
        let open = asks
        forms = [:]
        held = [:]
        forgetAllowed()
        asks = []
        for request in open { center.answered(self, request, "No longer asked (the thread was resolved)") }
        letGo()
        for message in record.waiting where message.from == nil && !message.isHidden {
            append(notice("Not sent, because the thread was resolved first: \(message.text.prefix(4_000))", isProblem: true))
        }
        record.isResolved = true
        record.resolvedNote = note
        record.waiting = []
        failure = nil
        changed()
    }
    func reopened() {
        record.isResolved = false
        record.resolvedNote = nil
        changed()
    }
    func copyIsGone() { record.copy = nil }
    func seen() {
        guard record.isUnseen else { return }
        record.isUnseen = false
        changed()
        center.save(self)
    }
    /// After a restart: nothing runs, and what was on its way didn't arrive.
    func settleAfterRestart() {
        settleRows(failed: true)
        endReply()
        for index in record.entries.indices {
            guard let card = record.entries[index].card, card.contains("\"requestID\""), !card.contains("\"answer\"") else { continue }
            // Its question went with the program that asked it.
            record.entries[index] = notice(record.entries[index].text + " · No longer asked").numbered(record.entries[index].id)
        }
        let persons = record.waiting.filter { $0.from == nil && !$0.isHidden }
        for message in persons { say("Not sent, because Aere on this machine stopped first: \(message.text.prefix(4_000))") }
        // What other agents said waits for the next message: nothing starts to work by itself after a restart.
        // (What the person allowed isn't kept, so its message says nothing.)
        record.waiting.removeAll { $0.from == nil && !$0.isHidden || Self.goesAhead($0) }
        guard record.isInTurn == true else { return }
        record.isInTurn = nil
        append(notice("Cut off here, because Aere on this machine stopped. Write to let it go on.", isProblem: true))
        if !record.isCoordinator, !record.isResolved {
            // (Not `write`: that would start the coordinator.)
            center.coordinator(of: record.project)?.record.waiting.append(center.aboutThread("(its turn was cut off: Aere on this machine stopped)", self))
        }
        changed()
    }

    private func changed() { center.changed(self) }
}

extension RemoteEntry {
    nonisolated fileprivate func numbered(_ id: Int) -> RemoteEntry {
        var entry = self
        entry.id = id
        return entry
    }
}
