//
//  AgentPaneChat.swift
//  Aere Browser
//
//  (M18 Phase 5, pane-ui) One chat in the Agent pane: an agent session (`AgentSessionManager`, kind `.pane`) plus the
//  agent's process (`AgentPaneServices.launcher.makeClient`), and the transcript the pane draws.
//
//  Nothing runs until the person opens the pane AND starts a chat (picks an agent or sends a first message); nothing
//  while Settings ▸ Agents is off. Closing the chat (New Chat, the pane's ×, the window, Agents off) closes the agent's
//  process, revokes the chat's MCP key and closes its session, once.
//
//  Streaming: message / thought chunks are appended to the model at once but the pane is told at most once per frame
//  (`flushDelay`), with the indexes of the entries that changed, so a fast agent never makes the transcript relayout per
//  chunk.
//
//  (2026-12-14, smooth reveal) Some agents send their answer a line at a time (Antigravity: ~70 characters every
//  ~150 ms; Claude Code: ~15 every ~50 ms). (2026-12-16) Every chunk, token-sized ones too, goes to `revealBacklog` and
//  is typed out over about the time between the agent's chunks (never more than `revealMaxDelay`), word by word, one
//  frame at a time. Only text that really arrived is shown: nothing is made up
//  and nothing is held back longer than that. Anything else that adds a row (a tool call, a thought, a notice, the
//  turn's end, closing) first shows everything still waiting, so rows keep the agent's order. Replays aren't paced.
//
//  (Session history) A chat can reopen one of the agent's OWN sessions (`resume`: any session the agent lists, also one
//  started in a terminal) when the agent says it can (`canLoadSessions`): the agent replays the transcript (the person's
//  messages become `.user` rows, the agent's answers and activity rows as usual, all finished), then the chat is ready.
//  When reopening fails, a new session starts and a notice says so. The last chat's session is kept
//  (`AgentPaneLastChat`) so the pane can reopen it where the person left off.
//

import AereAgentKit
import Foundation

/// One row of the transcript.
struct AgentPaneEntry: Equatable {
    enum Kind: Equatable {
        /// What the person sent; `context` names the chips that went with it ("This tab, Page text").
        case user(text: String, context: String?)
        /// The agent's answer text (streamed).
        case agent(text: String)
        /// The agent's thinking and tool calls between two pieces of answer text, condensed to one line.
        case activity(AgentPaneActivity)
        /// A line from Aere (stopped, failed, the agent exited).
        case notice(text: String, isProblem: Bool)
        /// (Agents redesign PR 4) One of Aere's cards in a coordinator chat (a thread started, a report, a thread's
        /// question, a plan). Never sent to the agent.
        case card(AgentPaneCard)
    }
    let id: Int
    var kind: Kind
    /// (Chat redesign) Files that went with a `.user` message.
    var attachments: [AgentPaneAttachment] = []
    /// (Project Spaces, step 3) Who sent a `.user` message when it wasn't the person ("From the coordinator").
    /// (2026-12-17) `AgentPaneChat.forwardedSource`: the person's own words, forwarded by the coordinator.
    var from: String? = nil
    /// (2026-12-17, forwarded messages) The coordinator's note that went with a forwarded message: the agent got it,
    /// the person's chat doesn't show it. Kept only while Aere runs (`read_thread`).
    var note: String? = nil
    /// (2026-12-17) Which forward of which message of the person's it is (`ProjectForwards`), and the other threads the
    /// same message went to ("also in t5, t6").
    var forwardKey: String? = nil
    var alsoIn: [String] = []
    /// (2026-12-16, smooth streaming) An `.agent` answer that is still coming: drawn through
    /// `AgentPaneStreamingMarkdown.settled` (no half-parsed Markdown) with new words fading in.
    var isStreaming = false
    /// (Nightly SEC-G3) What the person typed themselves in a `.user` message that also holds pasted text (PR 182's
    /// "Pasted text" chips join the message's text): only these count as their own words for a memory rule. nil: nothing
    /// was pasted (the whole text is theirs).
    var typed: String? = nil
    /// (Media in chats) A `.user` message as the agent told it when the chat was opened again: pages and files that went with it
    /// may stand in its text.
    var isReplayed = false
    /// (Codex's questions) An `.agent` message whose questions are on a card, or were answered on one: the transcript leaves
    /// it out (the card, then "You answered", says it). Only while Aere runs.
    var isOnCard = false
    /// (Codex's questions) A `.user` message that went into a running turn from a card: no turn began with it.
    var joinedTurn = false
    /// (2026-12-29) `RemoteEntry.foldsAnswer`: Aere's note to a coordinator while other threads still work.
    var foldsAnswer = false
    /// (Beta 60, a6 Option A) Optional reference to an earlier message in the same chat.
    var replyTo: AgentMessageReply? = nil
    /// True only for remote wire entries that may still carry a leading `Replying to …:\n> …` envelope.
    /// Plain locally typed Mac entries stay `false` so their body is always displayed verbatim.
    var hasWireEnvelope = false
}

/// (2026-12-17, forwarded messages) What goes with a message of the person's that the coordinator forwards to a thread:
/// the coordinator's note (to the agent only), the files the person sent with it, and which message it was.
struct AgentPaneForward: Equatable {
    var note: String?
    var files: [AgentPaneAttachment] = []
    /// `ProjectForwards.key`: the coordinator chat and the message's entry there.
    var key: String
    /// (Nightly SEC-G3) The message's `AgentPaneEntry.typed` (what the person typed, when it holds pasted text).
    var typed: String? = nil
}

/// (2026-12-27) The person's pick of another agent for a chat, while it goes on.
@MainActor
final class AgentPaneSwitch {
    let task: Task<Void, Never>
    /// The person picked the chat's own agent again: it stays with that one.
    private(set) var isCalledOff = false

    init(task: Task<Void, Never>) { self.task = task }

    func callOff() {
        isCalledOff = true
        task.cancel()
    }
}

/// (iPhone, 2026-12-25) A message the person wrote on another device, with its files. They are copied into the chat that takes it.
struct AgentPaneAfar: Equatable {
    var text: String
    var files: [AgentPaneAttachment]
    /// The question that was on that device's screen (`RemoteRequest.send`).
    var asked: String?
    /// Optional reference to an earlier message in the same chat (`a6` Option A).
    var replyTo: AgentMessageReply?
    init(_ text: String, files: [AgentPaneAttachment] = [], asked: String? = nil, replyTo: AgentMessageReply? = nil) {
        self.text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        self.files = files
        self.asked = asked
        self.replyTo = replyTo?.sanitized()
    }
}

/// A run of thoughts and tool calls ("Ran 2 commands, read a file · 1:12"), expandable to every tool's title, input and output.
struct AgentPaneActivity: Equatable {
    /// The newest `AgentPaneChat.maxToolsPerActivity` tool calls (older ones are only counted in `droppedTools`).
    var tools: [AgentChatToolCall] = []
    /// (#1738) Tool calls of this run no longer kept (a hostile or runaway agent can send thousands).
    var droppedTools = 0
    var thought = ""
    var thoughtStarted: Date?
    var thoughtEnded: Date?
    var isRunning = true
    /// True when the turn was cut off by Aere quitting/closing before it finished normally.
    var wasStopped = false

    /// A step that hasn't said it ended.
    var hasOpenStep: Bool { tools.contains(where: \.isOpen) }

    /// What it is at: a step that runs, before one that waits for the person's permission.
    var currentStep: AgentChatToolCall? {
        tools.last(where: \.runs) ?? tools.last(where: \.waitsForPermission)
    }

    mutating func stop(interrupted: Bool = false) {
        isRunning = false
        if interrupted { wasStopped = true }
        if thoughtStarted != nil, thoughtEnded == nil { thoughtEnded = Date() }
    }

    var thoughtSeconds: Int? {
        guard let start = thoughtStarted else { return nil }
        let end = thoughtEnded ?? Date()
        return max(1, Int(end.timeIntervalSince(start).rounded()))
    }

    /// The condensed line.
    /// (Friendly steps) What the tools did in plain words: "Ran 2 commands, read a file · 1 failed · 1:12".
    var summary: String {
        let line = AgentPaneToolText.summary(of: tools, dropped: droppedTools, thought: thoughtSeconds)
        if line.isEmpty {
            if wasStopped { return "Stopped" }
            return isRunning ? "Working…" : "Worked"
        }
        return wasStopped ? "\(line) · Stopped" : line
    }
}

/// (Session history) Which of the agent's own sessions a chat reopens (from `AgentChatClient.listSessions` or
/// `AgentPaneLastChat`).
nonisolated struct AgentPaneResume: Equatable, Sendable {
    /// The agent's session id.
    var id: String
    /// The folder the session ran in, as the agent reported it.
    var cwd: String?
    var title: String?
    /// `title` is only how its first message starts (`AgentChatSessionSummary`).
    var titleIsMessage = false

    init(id: String, cwd: String?, title: String?) {
        self.id = id
        self.cwd = cwd
        self.title = title
    }

    init(_ session: AgentChatSessionSummary) {
        self.init(id: session.id, cwd: session.cwd, title: session.title)
        titleIsMessage = session.titleIsMessage
    }
}

/// (Session history) The pane's last chat: the agent and its session, so closing the pane and opening it again goes
/// back to where the person left off. Saved in Aere's defaults (`aere.agentPane.lastChat`) whenever a chat gets its
/// agent session; only ids, a folder path and a one-line title, never the transcript (its agent has that, and `ChatCopies`).
nonisolated struct AgentPaneLastChat: Codable, Equatable, Sendable {
    var kind: AgentPaneAgentKind
    var sessionID: String
    var cwd: String?
    var title: String?
    /// (2026-12-13) When it was last used ("Yesterday" in the new chat's Recent list); nil in records from before. Only
    /// opening it to read doesn't change it.
    var savedAt: Date?
    /// (Agents redesign PR 2) The project Space the chat was a thread of (its Recent list is that project's).
    var spaceID: UUID?
    /// (PR 3 review) The profile it belongs to: the Agents side lists only its window profile's chats (records from
    /// before have none and are not listed there).
    var profileID: UUID?
    /// (Your Machines, 2026-12-23) What it is called on the person's other machines, which keep showing it when it is opened again.
    var key: UUID?
    /// The sessions it went on from because its agent couldn't open them: they are deleted with it.
    var earlierSessions: [String]?
    /// (2026-12-27) The same of other agents: it went on from them because the person picked this one.
    var otherSessions: [ProjectChatRecord.Session]?
    /// The folders added to it (`AgentPaneChat.addedFolders`).
    var folders: [AgentChatFolder]?

    /// Both.
    var sessionsBefore: [ProjectChatRecord.Session] {
        get { (otherSessions ?? []) + (earlierSessions ?? []).map { .init(kind: kind, id: $0) } }
        set {
            let own = newValue.filter { $0.kind == kind }.map(\.id), others = newValue.filter { $0.kind != kind }
            (earlierSessions, otherSessions) = (own.isEmpty ? nil : own, others.isEmpty ? nil : others)
        }
    }

    /// One from before has the key of its session, as its artifacts do.
    var wireKey: UUID { key ?? ArtifactCards.chatKey(kind, sessionID: sessionID) }

    init(kind: AgentPaneAgentKind, sessionID: String, cwd: String?, title: String?) {
        self.kind = kind
        self.sessionID = sessionID
        self.cwd = cwd
        self.title = title
    }

    static let defaultsKey = "aere.agentPane.lastChat"

    var resume: AgentPaneResume { AgentPaneResume(id: sessionID, cwd: cwd, title: title) }

    @MainActor
    static func load() -> AgentPaneLastChat? {
        guard let data = AereSettings.shared.defaults.data(forKey: defaultsKey), data.count <= 64 * 1024,
              let chat = try? JSONDecoder().decode(AgentPaneLastChat.self, from: data), !chat.sessionID.isEmpty else { return nil }
        return chat
    }

    @MainActor
    static func save(_ chat: AgentPaneLastChat, usedAt: Date = Date()) {
        var chat = chat
        chat.savedAt = usedAt
        guard let data = try? JSONEncoder().encode(chat) else { return }
        AereSettings.shared.defaults.set(data, forKey: defaultsKey)
        AgentPaneRecentChats.record(chat)
    }

    @MainActor
    static func clear() {
        AereSettings.shared.defaults.removeObject(forKey: defaultsKey)
    }
}

/// The chats that can be reopened (agents that reopen their sessions), the one used last first: the sidebar's Chats lists
/// all of those outside projects, the new chat's "Recent" the top few. Kept in Aere's defaults
/// (`aere.agentPane.recentChats`) like the last chat: ids, a folder path, a one-line title and when, never the transcript.
enum AgentPaneRecentChats {
    static let defaultsKey = "aere.agentPane.recentChats"
    /// (2026-12-24) It was 12: an older chat was gone from Aere for good.
    static let maxKept = 1_000
    /// A project's chats are kept by `ProjectChatStore`: here only the latest, so they never push a plain chat out.
    static let maxKeptOfProjects = 50

    @MainActor
    static func load() -> [AgentPaneLastChat] {
        guard let data = AereSettings.shared.defaults.data(forKey: defaultsKey), data.count <= 4 * 1024 * 1024 else { return [] }
        // (Perf) Every sidebar refresh of every window reads the list: the same bytes aren't decoded again.
        if let cached = decoded, cached.data == data { return cached.list }
        guard let list = try? JSONDecoder().decode([AgentPaneLastChat].self, from: data) else { return [] }
        let kept = trimmed(list.filter { !$0.sessionID.isEmpty })
        decoded = (data, kept)
        return kept
    }

    /// The last bytes read and what they decoded to.
    @MainActor private static var decoded: (data: Data, list: [AgentPaneLastChat])?

    private static func trimmed(_ list: [AgentPaneLastChat]) -> [AgentPaneLastChat] {
        var plain = 0, ofProjects = 0
        return list.filter { chat in
            if chat.spaceID == nil { plain += 1 } else { ofProjects += 1 }
            return chat.spaceID == nil ? plain <= maxKept : ofProjects <= maxKeptOfProjects
        }
    }

    /// Puts `chat` where its date belongs, first without one (an older record of the same session goes).
    @MainActor
    static func record(_ chat: AgentPaneLastChat) {
        var list = load().filter { $0.sessionID != chat.sessionID || $0.kind != chat.kind }
        list.insert(chat, at: chat.savedAt.map { place(of: $0, in: list) } ?? 0)
        save(trimmed(list))
    }

    private static func place(of date: Date, in list: [AgentPaneLastChat]) -> Int {
        list.firstIndex { ($0.savedAt ?? .distantPast) <= date } ?? list.count
    }

    /// A turn ended in the chat: it is the one used last now.
    @MainActor
    static func used(_ sessionID: String, kind: AgentPaneAgentKind) {
        guard var chat = load().first(where: { $0.sessionID == sessionID && $0.kind == kind }) else { return }
        chat.savedAt = Date()
        record(chat)
    }

    /// (Managing things) Undo of a deleted chat: newer chats may have pushed it out of the list meanwhile.
    @MainActor
    static func putBack(_ chat: AgentPaneLastChat) {
        let list = load()
        guard !list.contains(where: { $0.sessionID == chat.sessionID && $0.kind == chat.kind }) else { return }
        let place = place(of: chat.savedAt ?? .distantPast, in: list)
        save(Array(list[..<place] + [chat] + list[place...]))
    }

    /// (Beta 34 fix) A saved chat was renamed: its record (and the last chat, when it's that one) takes the name, in
    /// place (renaming doesn't move it up the list or change its "when").
    @MainActor
    static func retitle(_ sessionID: String, kind: AgentPaneAgentKind, to title: String) {
        let defaults = AereSettings.shared.defaults
        if var last = AgentPaneLastChat.load(), last.sessionID == sessionID, last.kind == kind, last.title != title {
            last.title = title
            if let data = try? JSONEncoder().encode(last) { defaults.set(data, forKey: AgentPaneLastChat.defaultsKey) }
        }
        var list = load()
        guard let index = list.firstIndex(where: { $0.sessionID == sessionID && $0.kind == kind }), list[index].title != title else { return }
        list[index].title = title
        save(list)
    }

    /// The chat goes on in another session of its agent.
    @MainActor
    static func move(_ sessionID: String, to newID: String, kind: AgentPaneAgentKind) {
        if var last = AgentPaneLastChat.load(), last.sessionID == sessionID, last.kind == kind {
            last.sessionID = newID
            if let data = try? JSONEncoder().encode(last) { AereSettings.shared.defaults.set(data, forKey: AgentPaneLastChat.defaultsKey) }
        }
        var list = load()
        guard let index = list.firstIndex(where: { $0.sessionID == sessionID && $0.kind == kind }) else { return }
        list[index].sessionID = newID
        save(list)
    }

    /// Folders were added to a saved chat, or taken out: in place, as a name is.
    @MainActor
    static func keepFolders(_ folders: [AgentChatFolder], of sessionID: String, kind: AgentPaneAgentKind) {
        let folders = folders.isEmpty ? nil : folders
        if var last = AgentPaneLastChat.load(), last.sessionID == sessionID, last.kind == kind, last.folders != folders {
            last.folders = folders
            if let data = try? JSONEncoder().encode(last) { AereSettings.shared.defaults.set(data, forKey: AgentPaneLastChat.defaultsKey) }
        }
        var list = load()
        guard let index = list.firstIndex(where: { $0.sessionID == sessionID && $0.kind == kind }), list[index].folders != folders else { return }
        list[index].folders = folders
        save(list)
    }

    /// The key of a session that isn't in the list: its own, unless the chat that went on from it has that one.
    @MainActor
    static func freeKey(of sessionID: String, kind: AgentPaneAgentKind) -> UUID {
        let key = ArtifactCards.chatKey(kind, sessionID: sessionID)
        return load().contains { $0.wireKey == key } ? UUID() : key
    }

    /// The person named a chat that isn't open, everywhere it is listed.
    @MainActor
    static func rename(_ saved: AgentPaneLastChat, to line: String) {
        retitle(saved.sessionID, kind: saved.kind, to: line)
        // (For Earlier chats, the agent's own list.)
        AgentChatNames.set(line, of: saved.sessionID, kind: saved.kind)
        // Opened meanwhile: its header follows.
        for chat in ProjectSpaces.allChats where chat.listedKind == saved.kind && chat.listedSessionID == saved.sessionID {
            chat.rename(line)
        }
    }

    /// Forgets one session (it couldn't be reopened).
    @MainActor
    static func remove(_ sessionID: String) {
        let list = load()
        let kept = list.filter { $0.sessionID != sessionID }
        if kept.count != list.count { save(kept) }
    }

    /// (Agent experience PR B) Forgets every saved chat that `matches`, the last chat included (its project or thread was
    /// deleted).
    @MainActor
    static func forget(where matches: (AgentPaneLastChat) -> Bool) {
        let list = load()
        let kept = list.filter { !matches($0) }
        if kept.count != list.count { save(kept) }
        if let last = AgentPaneLastChat.load(), matches(last) { AgentPaneLastChat.clear() }
    }

    @MainActor
    static func clear() { AereSettings.shared.defaults.removeObject(forKey: defaultsKey) }

    @MainActor
    private static func save(_ list: [AgentPaneLastChat]) {
        guard let data = try? JSONEncoder().encode(list) else { return }
        AereSettings.shared.defaults.set(data, forKey: defaultsKey)
        decoded = (data, list)
    }
}

@MainActor
final class AgentPaneChat {
    enum Phase: Equatable {
        /// Made, nothing started.
        case idle
        /// Opening the session / starting the agent.
        case starting
        /// Waiting for the person.
        case ready
        /// (Project Spaces, step 1) A message waits because memory is tight and another chat works (`AgentRunSlots`). It
        /// starts on its own; Stop takes it back.
        case waiting
        /// A turn runs.
        case running
        /// (Project Spaces, step 1) Idle for `restAfter`: the agent's program was closed, the transcript stays. Sending a
        /// message reopens the session from the agent's own history (`wake`). (2026-12-16) Opening the chat doesn't: it
        /// is only looked at. A saved chat opened to be read rests from the start (`startsWhenWoken`).
        case resting
        /// The agent can't be used (couldn't start, exited, Agents off); the transcript stays.
        case failed(String)
        case closed
    }

    enum Change {
        /// Entries at these indexes changed (or were appended).
        case entries(IndexSet)
        /// (#1738) Old entries were dropped from the front: every row must be rebuilt.
        case reloaded
        case phase
        case plan
        case permission
        /// (Chat redesign) The agent's settings (model, mode, thinking) or slash commands changed.
        case options
        /// The folders added to the chat, or which of them its agent has (`addedFolders`).
        case folders
        /// (Inkwell) What the agent reported about its usage changed (`usage`).
        case usage
        /// (Managing things) The person renamed it.
        case name
        /// (2026-12-17) The person's queue changed, or text and files wait to go back into the box (`draftToRestore`).
        case queue
    }

    /// How long the pane waits to gather chunks before redrawing (one 60 Hz frame).
    static var flushDelay: TimeInterval = 1.0 / 60

    // (Smooth reveal) See the header.
    /// Off: every chunk shows at once. Off under tests (most read an answer right after its chunks) unless one turns it on.
    static var smoothReveal = !AereBuildIdentity.isXCTestHostProcess
    /// (2026-12-16) The answer still streaming is drawn without half-parsed Markdown (`AgentPaneStreamingMarkdown`).
    static var settlesStreamingText = !AereBuildIdentity.isXCTestHostProcess
    /// Text that arrived is shown within about this long (the reveal speeds up to keep to it).
    static let revealMaxDelay: TimeInterval = 0.25
    /// How often waiting text is revealed (one 60 Hz frame).
    static let revealTick: TimeInterval = 1.0 / 60
    /// More than this many characters waiting (a flood): all of it shows at once.
    static let revealMaxBacklog = 4_000

    // (#1738) What one chat keeps, whatever the agent sends: the transcript stays responsive and its memory bounded.
    /// One answer's text (characters); the rest is dropped with one note.
    static let maxReplyCharacters = 60_000
    /// One run's thinking (characters).
    static let maxThoughtCharacters = 20_000
    /// A tool call's title / input / output (characters; the clients already cap input and output).
    static let maxToolTitleCharacters = 300
    static let maxToolPartCharacters = 4_000
    /// Tool calls kept per activity row (older ones are counted, not kept).
    static let maxToolsPerActivity = 200
    /// Transcript rows; past `maxEntries + entryTrimBatch` the oldest `entryTrimBatch + 1` go (one rebuild per batch).
    static var maxEntries = 400
    static var entryTrimBatch = 100
    /// Plan entries kept.
    static let maxPlanEntries = 50
    /// (#1739) Permission questions waiting behind the one on screen (the clients refuse more than 16 anyway).
    static let maxQueuedPermissions = 32
    /// The model the agent is asked to use (nil = its own default).
    let choice: AgentPaneAgentChoice
    let model: String?
    /// (Session history) The agent session this chat reopens (nil = a new one).
    let resume: AgentPaneResume?
    /// (Session history) `resume` is the saved last chat, reopened on its own when the pane opened (not one the person
    /// picked from the history). If it can't be reopened, the chat quietly starts a new one and forgets it.
    let resumeIsLastChat: Bool
    /// (Project Spaces, step 1) Where the agent works: no folder, the picked folder, or its own copy (made in `start`).
    private(set) var workplace: AgentChatWorkplace
    /// Saved original workbench layout restored from `ProjectChatRecord.workbenchLayout` so a relaunched thread never
    /// loses its copy modes or folder set across subsequent saves.
    var savedWorkbenchLayout: [AgentChatWorkplace.Part]?
    /// The folders the person added beside that, with those taken out again (`folders` are the chat's).
    private(set) var addedFolders: [AgentChatFolder] = []
    /// Those its agent has now, as it was last given them.
    private var givenFolders: [URL] = []
    /// The person was told that these are still open to it (`closeTakenOutFolders`).
    private var saidStillOpen: [URL] = []
    /// The very folder picked for it in the new chat box: an own copy's `workplace` has the top folder of its git project.
    var pickedFolder: URL?
    /// (Project Spaces, step 1) The chat's name (the pane's header, the sidebar's Chats), one line: the best there is (`AgentChatTitle`).
    private(set) var title: String?
    /// (2026-12-25) Where `title` comes from: a better source replaces it.
    private(set) var titleSource = AgentChatTitle.Source.words
    /// (2026-12-25) The first message went and a better name than its first words is on its way: the header and the sidebar show a
    /// small pen until it is there.
    private(set) var isNaming = false
    private var naming: Task<Void, Never>?
    /// How long the chat waits for the title of an agent that names its chats, before it asks the Mac's model.
    static var agentTitleWait: TimeInterval = 6
    /// (Project Spaces, step 1) What `.starting` is doing, for the status line ("making its own copy…").
    var startingNote: String? { startPlace.map(AgentRunSlots.shared.isHeldByMemory) == true ? "waiting for memory to free up" : startNote }
    private var startNote: String?
    /// (2026-12-29) A project thread's place among the programs that start (`AgentRunSlots`), while it is `.starting`.
    private var startPlace: AgentRunSlots.StartPlace?
    /// (Project Spaces, step 1) The turn that runs or waits (`AgentRunSlots`).
    private var ticket: AgentRunSlots.Ticket?
    /// A message sent while the chat rested: it goes once the agent is back.
    private var contentAfterWake: [AgentChatContent]?
    /// (2026-12-31) The coordinator inbox note that hasn't started yet: stopped before it runs, it goes back to its inbox.
    private var pendingNoteID: Int?
    /// (Agent experience PR D) `send`'s `onSettled` for the message on its way.
    private var onSettled: ((Bool) -> Void)?

    private func settleMessage(arrived: Bool) {
        let tell = onSettled
        onSettled = nil
        tell?(arrived)
    }
    /// (Project Spaces, step 1) How long a ready chat stays idle before it rests (10 minutes; tests shorten it). A
    /// play-test can shorten it with the launch argument `-AereAgentRestAfter <seconds>`.
    static var restAfter: TimeInterval = {
        let asked = UserDefaults.standard.double(forKey: "AereAgentRestAfter")
        return asked > 0 ? asked : 600
    }()
    /// How long a finished or reported project thread stays idle before it rests (45 s by default, freeing ~300 MB
    /// promptly while waking transparently from disk on the next message). Override in play-tests with
    /// `-AereThreadRestAfter <seconds>`.
    static var threadRestAfter: TimeInterval = {
        let asked = UserDefaults.standard.double(forKey: "AereThreadRestAfter")
        return asked > 0 ? asked : 45
    }()
    /// Source of a project's open threads for `hasActiveProjectThreads` (injectable in unit tests).
    static var projectThreadsProvider: (UUID) -> [AgentPaneChat] = { ProjectSpaces.activeThreads(in: $0) }
    private var restTimer: Timer?
    /// The interval currently armed on `restTimer`, or `nil` when no auto-rest timer is scheduled.
    private(set) var scheduledRestWait: TimeInterval?
    /// The agent has the session on disk (its first prompt went, or it was reopened): only then can it rest.
    private var sessionOnDisk = false
    /// The session's folder as last sent to the agent (where a wake reopens it).
    private var sessionCwd: String?
    /// (Review) A chat with no folder works in a temporary one. Resting must not delete it (the agent's files are
    /// there), so its removal is taken from the client when the chat rests and run only when the chat really ends.
    private var keptFolder: URL?
    private var keptFolderCleanup: (@Sendable () -> Void)?
    /// (2026-12-25) The folder of its own that a chat without a folder has (`AgentChatFolders`).
    private var ownFolder: URL?
    /// While waking, the agent replays the transcript the chat already shows: those rows are dropped.
    private var isWaking = false
    /// Bumped for every client, so events of a closed one (a rested chat's old program) are never handled.
    private var clientGeneration = 0
    /// (Session history) A new session, remembered as the last chat only once its first message is sent: Claude Code
    /// (and Codex) write a session to disk only with its first prompt, so an empty one could never be reopened.
    private var unsavedLastChat: AgentPaneLastChat?
    /// (Session history) The agent's own id for this chat's session (from `newSession` / `loadSession`).
    private(set) var agentSessionID: String?
    /// (Session history) The reopened session's transcript is being replayed (until `.historyLoaded`).
    private(set) var isReplayingHistory = false
    private var historyLoadedSeen = false

    private(set) var phase: Phase = .idle
    private(set) var sessionID: AgentSessionID?
    private(set) var session: (any AgentSessionHandle)?
    private var client: (any AgentChatClient)?
    private var eventsTask: Task<Void, Never>?
    private(set) var agentInfo: AgentChatAgentInfo?
    private(set) var entries: [AgentPaneEntry] = []
    /// (Chat redesign) The agent's settings for this session (model, mode, thinking…), as it last reported them.
    private(set) var configOptions: [AgentChatConfigOption] = [] {
        didSet {
            if owedMode != nil, AgentPanePermissionDefault.option(in: configOptions)?.currentValue == owedMode { owedMode = nil }
            keepMode()
        }
    }
    /// What paid last time (`AgentPaneOptionsMemory.paying`) isn't needed any more.
    private(set) var hasSaidWhoPays = false
    /// An agent that hasn't said it by then won't: no tag rather than an old one. (Its own questions about it end after 30 s.)
    static var paySaidWithin: Duration = .seconds(35)
    private var payWait: Task<Void, Never>?

    private func waitForWhoPays() {
        guard payWait == nil, !hasSaidWhoPays, AgentPaneOptionsMemory.saysPayLater(choice.kind) else { return }
        payWait = Task { @MainActor [weak self] in
            try? await Task.sleep(for: Self.paySaidWithin)
            guard let self, !Task.isCancelled, !self.hasSaidWhoPays else { return }
            self.hasSaidWhoPays = true
            AgentPaneOptionsMemory.forgetPay(of: self.choice.kind)
            self.onChange?(.options)
        }
    }
    /// (Chat redesign) The agent's slash commands.
    private(set) var commands: [AgentChatCommand] = []
    /// (PR 2, agent commands) Skills that appeared on disk while the chat runs and that the agent hasn't listed yet
    /// (`AgentPaneSkillWatch`); marked `inNewChat` for an agent that only picks them up in a new chat.
    private(set) var watchedSkills: [AgentChatCommand] = []
    /// The agent's commands and the skills seen on disk since (the "/" menu, before Aere's own controls).
    var listedCommands: [AgentChatCommand] {
        let sent = Set(commands.map { $0.name.lowercased() })
        return commands + watchedSkills.filter { !sent.contains($0.name.lowercased()) }
    }
    /// (PR 2) The skills on disk now (name → description): the ones the agent hasn't listed join the menu.
    func skillsOnDisk(_ found: [(name: String, description: String)], inNewChat: Bool) {
        let sent = Set(commands.map { $0.name.lowercased() })
        let next = found.filter { !sent.contains($0.name.lowercased()) }
            .map { AgentChatCommand(name: $0.name, description: $0.description, inNewChat: inNewChat) }
        guard next != watchedSkills else { return }
        watchedSkills = next
        onChange?(.options)
    }
    /// (PR 2) Watches the agent's skill folders while it runs (`AgentPaneSkillWatch`).
    private(set) var skillWatch: AgentPaneSkillWatch?
    /// Tests: no watch (a chat's folder is the test's own).
    static var watchesSkills = !AereBuildIdentity.isXCTestHostProcess

    private func startSkillWatch() {
        guard skillWatch == nil, Self.watchesSkills, phase != .closed else { return }
        let folder = sessionCwd.map { URL(fileURLWithPath: $0, isDirectory: true) } ?? workplace.workingFolder
        let inNewChat = !AgentPaneSkillWatch.runsNewSkillsAtOnce(choice.kind)
        skillWatch = AgentPaneSkillWatch(folders: AgentPaneSkillWatch.folders(for: choice.kind, in: folder)) { [weak self] found in
            self?.skillsOnDisk(found, inNewChat: inNewChat)
        }
    }

    /// (Tests) Watches these folders as the chat's skill folders.
    func watchSkillsForTests(_ folders: [URL]) {
        skillWatch?.stop()
        let inNewChat = !AgentPaneSkillWatch.runsNewSkillsAtOnce(choice.kind)
        skillWatch = AgentPaneSkillWatch(folders: folders) { [weak self] found in self?.skillsOnDisk(found, inNewChat: inNewChat) }
    }

    private func stopSkillWatch() {
        skillWatch?.stop()
        skillWatch = nil
        if !watchedSkills.isEmpty { watchedSkills = [] }
    }

    /// (PR 2) The agent copied the chat into a new session of its own (Codex `/fork`).
    var onForked: ((String) -> Void)?
    /// (Inkwell) What the agent last reported about its usage (context, cost, tokens, plan limits); empty until it does.
    private(set) var usage = AgentChatUsage()
    /// Monotonic cumulative token ledger across turns, resumes, and agent switches for this chat.
    private(set) var tokenLedger = AgentChatTokenLedger()
    private var cumulativeGrewThisTurn = false
    private var turnTokensReportedThisTurn: AgentChatUsage.Tokens?
    private var turnModelsReportedThisTurn: [AgentChatUsage.ModelTokens] = []
    /// Optional gate checked right before creating/starting the agent process (used by background usage probes).
    var beforeClientStart: (@MainActor () -> Bool)?

    /// Restores persisted token totals when reopening a saved project chat.
    func restoreTokenLedger(_ ledger: AgentChatTokenLedger) {
        tokenLedger = ledger
    }

    /// Best known human/ID model name for token rollups when a harness doesn't emit per-model breakdowns.
    private var tokenModelLabel: String? {
        if let option = modelOption {
            return option.currentName.isEmpty ? option.currentValue : option.currentName
        }
        return model ?? pickedModel
    }
    /// (2026-12-19) How an update of its agent started from this chat went ("Antigravity is up to date."): said in the menu it was
    /// started from instead of offering it again.
    var agentUpdateNote: String? { didSet { agentUpdateNotedAt = Date() } }
    /// It says how it went for a while; then the menu offers an update again.
    private(set) var agentUpdateNotedAt = Date.distantPast
    /// (Inkwell review) What the chat knew before its agent woke from rest, shown until the new process reports each part
    /// afresh (its first reports are partial: an account, a plan).
    private var usageBeforeWake = AgentChatUsage()
    private var totalBeforeWake: AgentChatUsage.Tokens?
    /// (Chat redesign) Files waiting to go with the next message, and the copies of sent ones (removed on close).
    let attachments = AgentPaneAttachmentStore()
    /// (Media in chats) The pictures, videos and sounds of its answers and steps.
    private(set) lazy var media = AgentPaneMediaDesk(chat: self)
    /// A setting change in flight (its menu row shows it; a second change waits for the answer).
    private(set) var changingOption: String?
    /// What it was asked to become.
    private var changingValue: String?
    /// Counts them, and those that go on when the chat wakes.
    private var changes = 0
    private var appliedRememberedOptions = false
    /// The same for the permission mode, which can come in a later list than the others.
    private var appliedMode = false
    /// The chat it was to reopen is gone and this is a new one.
    private var reopenFailed = false
    /// The mode this chat was in and the agent hasn't gone back to yet. No message goes in another one (`goBackToMode`), and
    /// the agent's own default isn't kept as the chat's.
    private var owedMode: String?
    /// The one picked last, for `joinFolders`: also while the agent opens its session anew.
    private var modePickedMeanwhile: String?
    /// Picked from afar before the agent said what it has (`mustStart`): the first message goes in this mode or not at all.
    private var modeToStartIn: String?
    /// (Instant agent switch) Picks not applied by the agent yet: made in the box before the agent listed its settings,
    /// or remembered picks on their way to it. The chips show them meanwhile, so nothing flips back and forth.
    private var pendingPicks: [String: String] = [:]
    /// Predicted effort option held across a model switch when the initial model omits or doesn't support it.
    private var deferredEffortDisplay: AgentChatConfigOption?
    /// (Review) The agent listed settings before but not this time (the wait for its list ran out): last time's list no
    /// longer shows, and messages don't wait for it again.
    private var listNeverCame = false
    /// Before the agent's first list is handled: picks are queued, the chips show last time's list.
    private var beforeFirstList: Bool {
        configOptions.isEmpty && !listNeverCame
            && (phase == .idle || phase == .starting || startsWhenWoken || (phase == .ready && !appliedRememberedOptions))
    }
    private(set) var plan: [AgentChatPlanEntry] = []
    /// Last normalized task checklist (persists across turns so `✓ 4/4` stays visible until replaced or explicitly cleared).
    private(set) var tasks: [AgentTaskItem] = []
    /// Posted when a thread's normalized task checklist changes.
    static let tasksDidChangeNotification = Notification.Name("aere.agentPane.tasks.didChange")
    /// The permission question on screen (the first one waiting).
    var pendingPermission: AgentChatPermissionRequest? { permissionQueue.first }
    /// Its work isn't done before the person answers. (It went on without what its reviewer held back.)
    var needsAnswer: Bool { permissionQueue.contains { !$0.isHeld } }
    /// (#1739) Every question the agent asked and nobody answered yet, oldest first. A second question used to replace
    /// the first on screen, which then waited unanswered forever (the agent stalled with no card showing).
    private(set) var permissionQueue: [AgentChatPermissionRequest] = [] {
        didSet { if permissionQueue.first?.id != oldValue.first?.id { pendingSince = ProcessInfo.processInfo.systemUptime } }
    }
    /// Since when the first one is up.
    private var pendingSince: TimeInterval = 0
    private var nextEntryID = 0
    private var dirty = IndexSet()
    private var needsReload = false
    private var flushScheduled = false
    /// (2026-12-16) An entry is `isStreaming` (cheap check for `endStreamingReply`).
    private var hasStreamingReply = false
    /// Entries dropped from the front so far (#1738).
    private(set) var droppedEntries = 0
    /// Agent entries that reached `maxReplyCharacters` (their later chunks are dropped).
    private var cappedReplies = Set<Int>()
    /// UTF-16 length of the last agent entry's text (kept so the cap check is O(1) per chunk).
    private var lastReplyLength = 0
    /// (Smooth reveal) Answer text that arrived and isn't shown yet, its length in characters, and how fast it is shown.
    private var revealBacklog = ""
    private var revealBacklogCount = 0
    private var revealRate: Double = 0
    /// (Smooth reveal) The usual time between two answer chunks this turn (smoothed), and when the last one came.
    private var revealGap: TimeInterval = 0.1
    private var lastChunkAt: Date?
    private var lastRevealAt: Date?
    private var revealScheduled = false
    /// The turn's start (the header's "working · 0:42").
    private(set) var turnStartedAt: Date?

    var onChange: ((Change) -> Void)?
    /// (2026-12-12) The pane's window: the agent's pages open as tabs in its sidebar.
    weak var homeWindow: BrowserWindowController?

    // MARK: Project Spaces (steps 2 and 3)

    /// (Project Spaces, step 2) The project Space this chat is a thread of (nil: an ordinary chat). Set before it starts.
    var projectSpaceID: UUID?
    /// (PR 3 review) The profile of the window that started it (saved with it, so recent chats stay in their profile).
    var profileID: UUID?
    /// The Space the person last picked it or wrote to it in: a plain chat is that Space's on its Agents side.
    var usedInSpace: UUID?
    /// (Agents redesign PR 4) This chat is its project's coordinator (one per project, the same chat from its first
    /// message on): it gets the coordinator's project tools. Set before it starts (the agent reads its tools once).
    var isCoordinator = false
    /// (Project models) The model the person picked in this project thread's own box (nil: the project's for threads).
    var pickedModel: String?
    /// Per-thread effort override (from `start_thread` or a manual change on an overridden thread; nil: project default).
    var pickedEffort: String?
    /// Exact model ID that `pickedEffort` is bound to (prevents applying across models sharing effort IDs).
    var pickedEffortModel: String?
    /// Explicit MCP startup overrides (`start_thread(model?, effort?)`), validated & confirmed before first task runs.
    var startupOverrides: ExplicitStartupOverrides?
    enum StartupOverrideOutcome: Equatable, Sendable {
        case confirmed(model: String?, effort: String?)
        case refused(String)
    }
    private(set) var startupOverrideOutcome: StartupOverrideOutcome?
    private var startupOverrideWaiters: [(StartupOverrideOutcome) -> Void] = []
    /// The thread was started by the coordinator (shown in the threads panel and the inbox).
    var startedByCoordinator = false
    /// (PR agent commands, review) Who started this thread (a project's thread only; see `ProjectThreadOrigin`).
    var threadOrigin: ProjectThreadOrigin = .person
    /// (Review) A stable id for the project's records (reports, the saved transcript) that outlive the chat object. A
    /// thread reopened after a quit takes its saved key back.
    var projectKey = UUID()
    /// Its record is written in a moment (`ProjectCoordinator.persist`). Kept here: a list by chat could take a new chat for one that is gone.
    var waitsToBeSaved = false
    /// (2026-12-22) What was typed for this chat and not sent, while its words aren't in the pane's box (`AgentPaneDrafts`).
    var unsentDraft: String?
    /// (PR 4) Rows to show instead of the agent's own replay (a saved project chat: its cards are Aere's, the agent
    /// doesn't know them); shown first in a chat that starts again.
    var restoredEntries: [(kind: AgentPaneEntry.Kind, from: String?, note: String?, typed: String?, folds: Bool, replyTo: AgentMessageReply?)]?
    /// (2026-12-16) The saved rows are in (`showSavedEntries`), before the agent started: nothing it replays is drawn.
    private var showsSavedEntries = false
    private var hadSavedEntries = false
    /// What the agent sends while its session is reopened is left out (the saved rows show instead). Its replay holds
    /// Aere's own notes to it ("<untrusted nonce=…"), which nobody wrote here.
    private var hidesReplay = false
    /// (PR 4) Sent as the first message when the saved session can't be reopened (what was said, shortened).
    var summaryIfFresh: String?
    /// (PR 97 review) Reopened from its record only to take a message (`message_thread`): if its agent can't start,
    /// it goes back to sleep. Cleared once it starts.
    var wokenForMessage = false
    /// What to do when its agent can't start and drops the messages it was started for. Forgotten once it is ready.
    var whenItCantStart: [@MainActor () -> Void] = []
    /// (Agent experience PR B) Closed because it or its project is being deleted: its copy stays through the Undo, and
    /// `ProjectDeletion` settles it when the delete is final.
    var isBeingDeleted = false
    /// Its delete asks the agent for the session itself once the Undo is over: closing it leaves even an unused one alone.
    var leavesSessionToDelete = false
    /// (Coordinator inbox) The thread called `report` during the turn that runs (or ran last): its end needs no card.
    var reportedThisTurn = false
    /// Set when this turn called `report(stuck: true)`: the thread waits at `restAfter` (600 s) instead of 45 s.
    var reportedStuckThisTurn = false
    /// Set when a project thread called `ask_coordinator` or `message_thread` and is awaiting a reply from specific
    /// agent chat key(s): unrelated messages, new turns, and interim non-stuck reports do not clear them. Keeps
    /// `restAfter` (600 s) instead of resting in 45 s mid-handoff.
    var awaitingReplyFrom: Set<UUID> = []
    /// Convenience view: true while this thread is still waiting on at least one awaited agent reply.
    var awaitingAgentReply: Bool { !awaitingReplyFrom.isEmpty }
    /// The last turn ended with a question to the person: how it ended is told once they answered or skipped it.
    var endWaitsForAnswer = false
    /// The person said no to the plan the agent asked about in this turn: the transcript's last row then, and how many steps it had.
    private var planDeclinedAt: (row: Int, steps: Int)?
    /// The turn is over (or as good as over) because the person declined its plan: nothing was done after that.
    var endedOnDeclinedPlan: Bool {
        guard let planDeclinedAt else { return false }
        return !entries.contains { entry in
            guard entry.id >= planDeclinedAt.row, case .activity(let activity) = entry.kind else { return false }
            return activity.tools.count + activity.droppedTools > (entry.id == planDeclinedAt.row ? planDeclinedAt.steps : 0)
        }
    }
    /// (PR agent commands) The turn that runs is one of the agent's own slash commands the person typed ("/compact"):
    /// the command's name, the transcript row it went in, the context in use before it, and whether it only looks after
    /// the chat itself (`isHousekeepingCommand`). Nil for any other message; cleared when the turn ends.
    private(set) var commandTurn: (name: String, entry: Int, contextBefore: Int?, housekeeping: Bool)?
    /// (PR agent commands, review) True only while the inbox hears of a turn that ran a housekeeping command, or a command
    /// that showed nothing, and ended well: that isn't news for the coordinator (no note, no card, no wake). A command
    /// with work in it ("/review the login page"), a failure, and anything later (background work, the agent's own
    /// next turn) are told as always.
    private(set) var endsQuietCommandTurn = false
    /// (Tests) The last turn that ended was a quiet command turn.
    private(set) var lastEndedTurnWasQuietCommand = false
    /// (Review) The person pressed Stop this turn (a cancel the agent reports on its own isn't theirs).
    private var stopAskedThisTurn = false { didSet { stopAskedAt = stopAskedThisTurn ? stopAskedAt ?? Date() : nil } }
    private var stopAskedAt: Date?
    // (2026-12-15) Background work: a thread that leaves a command running ends its turn at once, and Claude Code starts
    // a turn of its own when the command ends. Such a thread isn't finished: its project hears about it only then.

    /// Commands the agent left running in the background, as it last said (0 for agents that don't say).
    private(set) var backgroundTasks = 0
    /// The agent is in a turn, one it started by itself included (only agents that say so).
    private(set) var agentInTurn = false
    /// (PR 2) The next answer text starts a reply of its own (the agent began a turn by itself).
    private var startsNewReply = false
    /// (Review) This turn's `.turnEnded` came while the chat still reads as running (the answer is handled a moment later).
    private var turnEndedEarly = false
    /// How a project thread's finished turn waits for what it left in the background.
    private enum BackgroundHold {
        case none, waiting
        /// It took longer than `maxBackgroundWait`: its project was told that much, and hears again when it ends.
        case overdue
    }
    private var backgroundHold = BackgroundHold.none
    /// The person asked Stop while background work or an unsolicited goal turn ran: keep showing it until the client settles.
    private var backgroundStopPending = false
    /// The hold a message waiting for its slot took over: back if the message leaves the line, gone once its turn runs.
    private var holdBeforeMessage = BackgroundHold.none
    /// (Review) This turn's message came while background work was still to be told: its end tells that too, so a quiet
    /// command's turn isn't kept from the coordinator then.
    private var turnTookOverHold = false
    /// The hold began after a turn that reported, and the last words then: only what's new since is worth another note.
    private var wordsAtReportedHold: (reported: Bool, words: String?) = (false, nil)
    /// When the agent last sent anything, and the wait for it to go quiet (`watchAgentTurn`).
    private var lastEventAt = ContinuousClock.now
    private var agentTurnWatch: Task<Void, Never>?
    private var backgroundSettling: Task<Void, Never>?
    private var backgroundTimer: Task<Void, Never>?
    /// The turn ended, but the thread still works: something it started runs on, or the agent follows up on it.
    var isWorkingInBackground: Bool { backgroundHold == .waiting }
    /// After the last command ended: how long the agent has to start its follow-up turn before the thread counts as done.
    static var backgroundSettle: Duration = .seconds(8)
    /// "In a turn" is the agent's word, and its end could get lost (another version of its adapter): a turn the agent
    /// started by itself counts as over after this long without a sign of it, or `maxBackgroundWait` while a step runs.
    static var agentTurnStaleAfter: Duration = .seconds(60)
    /// A chat whose command never ends rests too, after this long without a word about it.
    static var restWithBackgroundAfter: TimeInterval = 2 * 60 * 60
    /// A command that never ends (a dev server) doesn't keep its thread "working" forever.
    static var maxBackgroundWait: Duration = .seconds(15 * 60)

    /// (Project Spaces, step 3) The thread's number in its project ("t3" to the project tools); nil for the coordinator
    /// and chats outside a project.
    var projectThreadNumber: Int?
    /// (Project Spaces, step 2) A turn ended while the person wasn't looking at this chat ("Ready to review" in the
    /// inbox) until they open it. (2026-12-22) Kept with a project's thread, so it still waits after a relaunch.
    private(set) var hasUnseenFinish = false {
        didSet {
            guard hasUnseenFinish != oldValue, projectSpaceID != nil else { return }
            ProjectCoordinator.keepUnseen(hasUnseenFinish, of: projectKey)
        }
    }
    /// (Project Spaces, step 2) When the last turn ended (the inbox sorts by it).
    private(set) var lastTurnEndedAt: Date?
    /// It ended because the agent was done, with nothing gone wrong.
    private(set) var lastTurnWentWell = false
    /// It ended because something went wrong. (`turnProblem` is only until somebody looks.)
    private(set) var lastTurnFailed = false
    /// When a reopened chat was last used, as its record says.
    var usedBefore: Date?
    private let madeAt = Date()
    /// When something last happened in it (the sidebar's order): opening a chat to read it isn't using it.
    var lastUsedAt: Date { [turnStartedAt, personWroteAt, lastTurnEndedAt].compactMap(\.self).max() ?? usedBefore ?? madeAt }
    /// (Project Spaces, step 2) Says whether the person is looking at this chat now (set by the pane).
    var isOnScreen: () -> Bool = { false }
    /// (Project Spaces, step 3) Messages from the coordinator (or a hand-off) waiting until the chat can take them, oldest first.
    /// `raw`: what the agent gets, where that isn't what the chat shows (`codexAnswerSource`).
    private(set) var queuedMessages: [(text: String, from: String?, forward: AgentPaneForward?, raw: String?)] = []
    /// (PR agent commands) The person's own words that never reached the agent because it couldn't start (or wake): the
    /// pane puts them back in the box (`takeUnsentText`), so a failed start never loses what they wrote.
    private(set) var unsentText: String?
    /// The person's words in `contentAfterWake` (nil when that message is someone else's).
    private var textAfterWake: String?
    /// `contentAfterWake` is the person's answer to a question (`codexAnswerSource`, `aereAnswerSource`).
    private var answerAfterWake = false
    /// (Review) The person's files that went with `contentAfterWake`: back in the box if it can't wake.
    private var filesAfterWake: [AgentPaneAttachment] = []
    /// (Review) The unsent notice that still has a Try again: the one this chat added last, while it has failed (never a
    /// saved row of a reopened project chat).
    var retryNoticeID: Int? { hasFailed ? unsentNoticeID : nil }
    private var unsentNoticeID: Int?
    /// (Review) The agent session this chat wrote (it took a message), or the one it reopened: Try again reopens only that.
    var writtenSessionID: String? { sessionOnDisk ? agentSessionID : nil }
    /// (Review) The chat's own settings as its chips show them (model, mode, thinking…): Try again carries them over.
    var shownPicks: [String: String] {
        // Its agent may have failed before it listed any: then what was picked is all there is.
        var picks = pendingPicks
        for option in shownOptions { picks[option.id] = option.currentValue }
        if let owedMode, let id = permissionOption?.id { picks[id] = owedMode }
        return picks
    }
    /// The mode its first message has to go in, when none went yet: the same goes for the chat that starts in its place. (One the agent
    /// wrote is reopened in its mode anyway.)
    var modeOfFirstMessage: String? { modeToStartIn ?? (writtenSessionID == nil ? owedMode : nil) }
    /// (Review) Settings to take over before the agent lists its own (Try again): applied as the person's picks.
    func carryPicks(_ picks: [String: String]) {
        guard beforeFirstList, !picks.isEmpty else { return }
        for (id, value) in picks where pendingPicks[id] == nil { pendingPicks[id] = value }
        onChange?(.options)
    }
    /// (Review) What a message with only files says (the person didn't write it: never put back in the box as theirs).
    static func filesOnlyText(_ count: Int) -> String { RemoteWire.filesOnly(count) }
    /// They wrote it: it isn't what Aere puts beside files sent without words.
    private static func isThePersonsText(_ text: String, files: [AgentPaneAttachment]) -> Bool {
        text != withAnswer && (files.isEmpty || text != filesOnlyText(files.count))
    }

    /// (iPhone, 2026-12-25) What was written on another device and didn't go: it waits here for the next message from there, or for Try
    /// again, and never lands in this Mac's box.
    /// Its files are in a folder of their own by now: this chat may be closed before another one goes on with it.
    private(set) var unsentFromAfar: [AgentPaneAfar] = []
    /// When the last of them came to wait.
    private var unsentFromAfarAt = Date.distantPast
    /// They don't hold an update up for good, on a Mac nobody visits say.
    var holdsUnsentFromAfar: Bool { !unsentFromAfar.isEmpty && -unsentFromAfarAt.timeIntervalSinceNow < 24 * 3600 }
    /// Those of them that are in `contentAfterWake`.
    private var afarAfterWake: [AgentPaneAfar] = []
    /// A message from another device: sent now, or queued. What waits in the box here stays there. False: this chat has nothing of it.
    /// `note`: what Aere tells the agent with it.
    func takeFromAfar(_ message: AgentPaneAfar, note: String? = nil, answers: AgentChatQuestion? = nil) -> Bool {
        let text = message.text, files = attachments.copies(of: message.files), context = note.map { [AgentChatContent.text($0)] } ?? []
        // (The disk is full, say.) Never without them.
        guard files.count == message.files.count else {
            attachments.discard(files)
            return false
        }
        let isTaken = if acceptsQueuedMessage {
            queue(text, context: context, delivery: text.hasPrefix("/") ? .afterTurn : (queueStyle.delivery(for: .returnKey) ?? .afterTurn), takesFiles: false, afar: files, answers: answers, replyTo: message.replyTo)
        } else { sendFromPerson(text, context: context, contextNames: nil, takesFiles: false, afar: files, replyTo: message.replyTo) }
        if isTaken { AgentPaneAttachmentStore.discardSetAside(message.files) } else { attachments.discard(files) }
        return isTaken
    }
    /// Those another chat had, which this one goes on for, in the order they were written. From the first that can't go on they wait here.
    func goOnFromAfar(_ messages: [AgentPaneAfar]) {
        var messages = messages
        // More than can wait: the oldest go as one.
        let over = messages.count - AgentPaneMessageQueue.maxItems
        if over > 0 { messages = [AgentPaneAfar(messages[...over].map(\.text).joined(separator: "\n\n"), files: messages[...over].flatMap(\.files))] + messages[(over + 1)...] }
        holdFromAfar(Array(messages.drop { takeFromAfar($0) }))
    }
    func takeUnsentFromAfar() -> [AgentPaneAfar] {
        defer { unsentFromAfar = [] }
        return unsentFromAfar
    }
    /// The same, and those that still wait here: another chat goes on in this one's place.
    func takeWaitingFromAfar() -> [AgentPaneAfar] { takeUnsentFromAfar() + setAside(personQueue.takeAll { $0.isFromAfar && $0.state == .held }.map { AgentPaneAfar($0.text, files: $0.files) }) }
    private func setAside(_ messages: [AgentPaneAfar]) -> [AgentPaneAfar] { messages.map { AgentPaneAfar($0.text, files: attachments.setAside($0.files)) } }
    /// (iPhone, 2026-12-25) This chat goes on from one with another agent, and the person's next message was written with it: the note about
    /// that chat goes in the same turn, right before it.
    var openingNote: (text: String, from: String)?
    /// It goes with the message that waits for its turn, until that is on its way to the agent. `noteRow`: where it shows.
    private var noteOnItsWay: (text: String, from: String)?
    private var noteRow: Int?
    /// The note its agent doesn't have yet.
    var owedNote: (text: String, from: String)? { openingNote ?? noteOnItsWay }
    static let unsentFromAfarNotice = "Your message from another device wasn't sent."

    /// The chat can't go on: what was written there and waits is kept apart from what goes back into the box here.
    private func keepUnsentFromAfar() {
        let messages = afarAfterWake + personQueue.takeAll { $0.isFromAfar }.map { AgentPaneAfar($0.text, files: $0.files) }
        afarAfterWake = []
        holdFromAfar(setAside(messages))
    }
    private func holdFromAfar(_ messages: [AgentPaneAfar]) {
        guard !messages.isEmpty else { return }
        unsentFromAfar += messages
        unsentFromAfarAt = Date()
        appendEntry(.notice(text: Self.unsentFromAfarNotice, isProblem: true))
        unsentNoticeID = entries.last?.id
        onChange?(.queue)
    }

    /// The person's words that weren't sent, once: the pane puts them back in its box.
    func takeUnsentText() -> String? {
        defer { unsentText = nil }
        return unsentText
    }

    /// (PR agent commands) A message the person wrote: theirs, or a hand-off note they read and sent ("your chat with …").
    static func isThePersons(_ from: String?) -> Bool { from == nil || from?.hasPrefix("your chat with ") == true }

    /// (PR agent commands) The line under a start that failed with the person's message: the pane shows Try again by it.
    nonisolated static let stoppedBeforeItStarted = "Stopped before it started."
    nonisolated static let stoppedLine = "Stopped."
    static let unsentNotice = "Your message wasn't sent. It's back in the box below."

    /// Keeps the person's words that didn't go (`unsentText`) and says so once.
    /// (Review) Empty `texts`: only files came back; the line still says so.
    private func keepUnsent(_ texts: [String]) {
        let texts = texts.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        guard !texts.isEmpty || !attachments.pending.isEmpty else { return }
        if !texts.isEmpty { unsentText = ([unsentText].compactMap { $0 } + texts).joined(separator: "\n\n") }
        if case .notice(Self.unsentNotice, _)? = entries.last?.kind, let last = entries.last, last.id == unsentNoticeID { return }
        appendEntry(.notice(text: Self.unsentNotice, isProblem: true))
        unsentNoticeID = entries.last?.id
    }
    /// From one sender: forty threads may each have something for their coordinator.
    static let maxQueuedMessages = 5

    /// (iPhone, 2026-12-24) What went wrong at the end of the last turn ("API Error: 529 the service is overloaded"), until the chat is
    /// looked at or written to: the agent is ready again, so nothing else says from afar that the work isn't done.
    private(set) var turnProblem: String?

    /// The person opened the chat: it no longer waits to be looked at. `isLook` false: it is on this Mac's screen, where nobody may be.
    func markSeen(isLook: Bool = true) {
        guard hasUnseenFinish || (isLook && turnProblem != nil) else { return }
        hasUnseenFinish = false
        if isLook { turnProblem = nil }
        onChange?(.phase)
    }

    /// (2026-12-22) A saved thread that finished unseen was opened again: seen if it is on screen, else it waits on.
    func stillUnseen() {
        hasUnseenFinish = true
        if isOnScreen() { markSeen() }
    }

    /// (Project Spaces, step 3) Sends `text` now when the chat can take a message, else keeps it (at most
    /// `maxQueuedMessages` of one sender's) until the chat is ready. `from` labels the message in the transcript ("From the coordinator").
    /// Returns false when the chat can't take it at all (ended, failed, or too many waiting).
    /// (2026-12-17) A message of the person's that the coordinator forwards comes with `forward` (`from` is then
    /// `forwardedSource`). `raw`: what the agent gets instead of `text` (`codexAnswerSource`).
    /// `senderKey`: the sending agent's `projectKey` when delivered via `message_thread`, so only a reply from an
    /// awaited sender clears that entry from `awaitingReplyFrom`.
    @discardableResult
    func deliver(_ text: String, from: String?, forward: AgentPaneForward? = nil, raw: String? = nil,
                 senderKey: UUID? = nil) -> Bool {
        guard !holdsMessages else { return false }
        switch phase {
        case .failed, .closed: break
        default: ProjectSpaces.numberIfNeeded(self)
        }
        // (2026-12-17, review) The person's files are copied into this chat's own folder once it takes the message: the
        // coordinator chat's folder goes when it closes, maybe before a queued forward is sent. (Nightly review) Not
        // before: a forward the chat refuses (too many waiting) left its copies behind.
        switch phase {
        case .failed, .closed: return false
        case .ready, .resting:
            // (Review) The message that woke the chat goes first: anything else waits behind it.
            if queuedMessages.isEmpty, contentAfterWake == nil {
                let sent = send(text, context: [], contextNames: nil, from: from, forward: copied(forward), raw: raw)
                if sent, let senderKey { awaitingReplyFrom.remove(senderKey) }
                return sent
            }
        case .idle, .starting, .waiting, .running: break
        }
        // (Codex's questions, `ask_person`) The person's answer isn't turned away for others' messages (few can be open at once).
        guard from == Self.codexAnswerSource || from == Self.aereAnswerSource || queuedMessages.count(where: { $0.from == from }) < Self.maxQueuedMessages else { return false }
        queuedMessages.append((text, from, copied(forward), raw))
        if let senderKey { awaitingReplyFrom.remove(senderKey) }
        return true
    }

    private func copied(_ forward: AgentPaneForward?) -> AgentPaneForward? {
        guard var forward, !forward.files.isEmpty else { return forward }
        forward.files = attachments.copies(of: forward.files)
        return forward
    }

    private func sendContentAfterWake() {
        guard !holdsMessages else { return settleHeldMessages() }
        guard phase == .ready, client != nil, let content = contentAfterWake else { return }
        // (A folder taken out while it woke.)
        if closeTakenOutFolders() { return wake() }
        contentAfterWake = nil
        textAfterWake = nil
        afarAfterWake = []
        answerAfterWake = false
        filesAfterWake = []
        takeSlot(for: content)
    }

    /// The chat is ready again: the oldest kept message goes.
    private func sendQueuedMessage() {
        guard !holdsMessages else { return settleHeldMessages() }
        guard phase == .ready, client != nil, !queuedMessages.isEmpty else { return }
        if wantsNewStart { return startAgainThenSend() }
        sendOldestQueued()
    }

    private func sendOldestQueued() {
        guard !queuedMessages.isEmpty else { return }
        let next = queuedMessages.removeFirst()
        send(next.text, context: [], contextNames: nil, from: next.from, forward: next.forward, raw: next.raw)
    }

    // MARK: What the agent asked to change is there (2026-12-29, `ProjectChanges`)

    /// The project has a tool, a skill or instructions for this chat's agent, which it reads only when it starts: it does so before the
    /// next message that waits for it.
    private var wantsNewStart = false

    /// Tells the agent how the change it asked for went. The chat's own line says it to the person, so this is no message in the
    /// transcript. `startsAgain`: the agent's program closes first, when nothing runs in it, and comes back with what is new.
    func hearAboutChange(_ said: String, startsAgain: Bool) {
        // (An agent that rests starts anew anyway.)
        if startsAgain, phase != .resting { wantsNewStart = true }
        // (Through the queue, so that a chat that is ready starts again first.)
        guard startsAgain, phase == .ready, !holdsMessages, queuedMessages.isEmpty, contentAfterWake == nil else {
            if !deliver(said, from: Self.codexAnswerSource, raw: Self.changeNote + said) { wantsNewStart = false }
            return
        }
        queuedMessages.append((said, Self.codexAnswerSource, nil, Self.changeNote + said))
        startAgainThenSend()
    }

    /// What Aere says before it. (Its words are Aere's: an agent's own are never repeated as the person's.)
    static let changeNote = "From Aere (about the change you asked for with project_setup, not a message the person typed):\n"

    private func startAgainThenSend() {
        wantsNewStart = false
        Task { [weak self] in
            guard let self else { return }
            // (A program left running would end with it: then what is new waits for the agent's next start.)
            let isBusy = await self.hasCommandsRunning()
            // (Meanwhile it may have been put to rest, which is as good, or the person may have written: the turn's end comes back here.)
            if self.phase == .resting, !self.holdsMessages, self.contentAfterWake == nil { return self.sendOldestQueued() }
            guard self.phase == .ready, self.client != nil, !self.holdsMessages, self.contentAfterWake == nil else {
                self.wantsNewStart = true
                return
            }
            if !isBusy, !self.worksInBackground, self.changingOption == nil, !self.isNaming, self.forkedTo == nil, !self.isSetAside { _ = self.rest() }
            self.sendOldestQueued()
        }
    }

    // MARK: The person's queue (2026-12-17, "Add message queueing and interrupt to agent chats")

    /// What the person wrote while the agent worked and the agent hasn't read yet (shown above the box). See
    /// `AgentPaneQueue.swift` for each harness's rules.
    private(set) var personQueue = AgentPaneMessageQueue()
    /// The rules of this chat's harness (read once per turn: Antigravity's setting can change between turns).
    private(set) var queueStyle: AgentPaneQueueStyle
    /// Text and files that go back into the box (Codex's Esc puts what was queued there, unsent); the pane takes them.
    private(set) var draftToRestore: (text: String, files: [AgentPaneAttachment])?
    /// The queued messages go right after this stop, whatever the harness does after a plain Esc (⌃Return / Send now).
    private var sendsQueueAfterStop = false
    /// A step ended (a tool call finished) after a message was handed over: the agent reads it with that step's results.
    private var stepEndedSinceHandOver = false
    /// Steers answered "no turn" while the turn still showed as running (its prompt not yet at the agent), this turn.
    private var steerRetries = 0
    /// Counts turns, so an answer to a steer is matched to the turn it was meant for.
    private var queueTurn = 0
    /// `.steerRead`s that came before their steer's answer, this turn.
    private var readsBeforeAnswer = 0
    // Counters (tests).
    private(set) var steersSent = 0
    private(set) var steersRefused = 0

    /// The agent can take a message into the running turn (its protocol has a way).
    var canSteer: Bool { (agentInfo?.steering ?? .none) != .none }

    /// A message written now is queued (the agent works, starts, or waits for memory), not sent.
    var acceptsQueuedMessage: Bool {
        guard !isSetAside, !holdsMessages else { return false }
        switch phase {
        case .idle, .starting, .waiting, .running: return true
        case .ready, .resting, .failed, .closed: return false
        }
    }

    /// (Thread safety PR 2) Words Aere suggests the person send (Ask tN to Fix Conflicts): put in the box, before what is
    /// typed, for the person to read, change and send. Never sent by Aere.
    func suggestInBox(_ text: String) {
        // (Review) Asked twice: in the box once.
        if draftToRestore?.text.contains(text) == true { return }
        draftToRestore = (draftToRestore.map { $0.text + "\n" + text } ?? text, draftToRestore?.files ?? [])
        onChange?(.queue)
    }

    /// The pane takes the text and files to put back into the box.
    func takeDraftToRestore() -> (text: String, files: [AgentPaneAttachment])? {
        defer { draftToRestore = nil }
        return draftToRestore
    }

    /// (Review) Files going back into the box (a restored draft): any past its 10 are named in the chat, never dropped
    /// unsaid.
    func putBackIntoBox(_ files: [AgentPaneAttachment]) {
        sayLeftOut(attachments.putBack(files))
    }

    private func sayLeftOut(_ files: [AgentPaneAttachment]) {
        guard let text = AgentPaneAttachmentStore.leftOutNotice(files) else { return }
        appendEntry(.notice(text: text, isProblem: true))
    }

    /// The person wrote `text` while the agent works (or starts): it waits in the queue and reaches the agent the way
    /// `delivery` says (into the turn, or after it). The files in the box go with it. False when the chat can't take it
    /// (ended, failed, set aside, or 20 already wait). (Your Machines) `takesFiles` false: written on another Mac, so what
    /// waits in the box here stays there. `afar`: written on another device, with these files. `answers`: the `ask_person` question it answers.
    @discardableResult
    func queue(_ text: String, context: [AgentChatContent] = [], contextNames: String? = nil,
               delivery: AgentPaneQueueDelivery, takesFiles: Bool = true, afar: [AgentPaneAttachment]? = nil, answers: AgentChatQuestion? = nil,
               replyTo: AgentMessageReply? = nil) -> Bool {
        guard !holdsMessages, !isSetAside else { return false }
        switch phase {
        case .failed, .closed, .ready, .resting: return false
        case .idle, .starting, .waiting, .running: break
        }
        guard personQueue.count < AgentPaneMessageQueue.maxItems else { return false }
        // (PR 182) Pasted text chips join the queued message's words now, so a steer carries them too.
        let inlined = AgentPastedText.inline(text, files: takesFiles ? attachments.takePending() : [])
        let text = inlined.text
        let files = inlined.files + (afar ?? [])
        let typed = inlined.typed
        // Before the agent started, or while the message waits for a slot, nothing runs to steer: after the turn.
        // (Review) Kept as `.intoTurn` it would sit under "Steering" until a step of the next turn ran.
        let way: AgentPaneQueueDelivery = phase == .running && canSteer ? delivery : .afterTurn
        personQueue.add(text, files: files, context: context, contextNames: contextNames, delivery: way, typed: typed, isFromAfar: afar != nil, answers: answers, replyTo: replyTo)
        hasUnseenFinish = false
        dropHeld(Array(heldBack.keys))
        ProjectMessageGuard.personWrote(to: self)
        // (It may be in line to load, for a coordinator's message.)
        if let startPlace { AgentRunSlots.shared.startNow(startPlace) }
        onChange?(.queue)
        handOverQueued()
        return true
    }

    /// Hands the messages waiting for this turn to the agent (steering), when the harness takes them now. Claude Code
    /// takes a message at its next step, after the tool calls that run: Aere holds it until a step runs (so it can
    /// still be taken back while the agent only writes), as Claude Code's own queue does.
    private func handOverQueued() {
        guard phase == .running, canSteer, !stopAskedThisTurn, !sendsQueueAfterStop, let client else { return }
        // (Review) One batch at a time, so the agent gets them in the order they were written.
        guard personQueue.steering.isEmpty else { return }
        let waiting = personQueue.heldForTheTurn
        guard !waiting.isEmpty else { return }
        if queueStyle.waitsForAStep, !hasOpenStep { return }
        personQueue.markSteering(waiting.map(\.id))
        stepEndedSinceHandOver = false
        onChange?(.queue)
        let turn = queueTurn
        Task { [weak self] in
            for message in waiting {
                guard let self else { return }
                guard self.personQueue.contains(message.id) else { continue }
                // The turn it was meant for ended or is stopping: it goes as the next message instead.
                guard self.queueTurn == turn, self.phase == .running, !self.stopAskedThisTurn else {
                    self.steerAnswered(message.id, .noTurnRunning, turn: turn)
                    continue
                }
                let deliveredText = message.replyTo?.formattedMessage(message.text) ?? message.text
                let content = [AgentChatContent.text(deliveredText)] + message.files.map { $0.content() } + message.context
                let outcome = await client.steer(content)
                self.steerAnswered(message.id, outcome, turn: turn)
            }
        }
    }

    /// The agent answered a steer. Only now does the message count as handed over (review: a steer still on its way
    /// when the turn ended was shown as read and lost when the agent then said no turn ran).
    private func steerAnswered(_ id: Int, _ outcome: AgentChatSteerOutcome, turn: Int) {
        // Taken away meanwhile (Codex's Esc put it back into the box, the chat ended).
        guard personQueue.contains(id) else { return }
        switch outcome {
        case .joinedTurn:
            steersSent += 1
            personQueue.markHandedOver([id])
            // The turn it joined is over already: the agent had it in that turn. Or it said it read it already.
            if queueTurn != turn || phase != .running {
                markHandedOverRead()
            } else if readsBeforeAnswer > 0 {
                readsBeforeAnswer -= 1
                markHandedOverRead(onlyOldest: true)
            }
        case .noTurnRunning:
            personQueue.markHeld([id])
            // The turn shows as running before its prompt reached the agent (the chat waits for its picks, up to a
            // few seconds): try again shortly. A turn that really ended sends it as the next message.
            if phase == .running, queueTurn == turn, steerRetries < 25 {
                steerRetries += 1
                Task { @MainActor [weak self] in
                    try? await Task.sleep(nanoseconds: 300_000_000)
                    self?.handOverQueued()
                }
            }
        case .refused:
            // This turn can't take it (or the agent can't steer): after the turn, said on its row.
            steersRefused += 1
            personQueue.markHeld([id])
            personQueue.setDelivery(.afterTurn, for: [id])
        }
        onChange?(.queue)
        guard personQueue.steering.isEmpty else { return }
        if phase == .ready, !holdQueueForNextMessage {
            sendPersonQueue()
        } else if outcome == .joinedTurn {
            handOverQueued()  // what was written while this batch was on its way
        }
    }

    /// The agent read the messages handed over to it (its next step came, it said so, or the turn ended): each shows as
    /// the person's message where the agent took it.
    private func markHandedOverRead(onlyOldest: Bool = false) {
        var read = personQueue.handedOver
        guard !read.isEmpty else { return }
        if onlyOldest { read = [read[0]] }
        personQueue.removeHandedOver(read.map(\.id))
        finishActivity()
        for message in read {
            // Only remote wire messages arrive already enveloped; keep locally typed text verbatim.
            let shownText = message.isFromAfar ? (message.replyTo?.displayText(from: message.text) ?? message.text) : message.text
            appendEntry(.user(text: shownText, context: message.contextNames))
            entries[entries.count - 1].attachments = message.files
            entries[entries.count - 1].typed = message.typed
            entries[entries.count - 1].replyTo = message.replyTo?.sanitized()
            personWroteAt = Date()
            personWroteEntry = entries.last?.id
        }
        stepEndedSinceHandOver = false
        onChange?(.queue)
        ProjectCoordinator.persist(self)
    }

    /// Takes queued messages back into the box (the harness's ↑ / ⌥↑ / ⌃U): every held one, or the last. Messages the
    /// agent already has stay. Returns how many came back.
    @discardableResult
    func takeBackQueued(all: Bool? = nil) -> Int {
        let takesAll = all ?? queueStyle.takeBackTakesAll
        // (Review) The box holds 10 files: a take back that would go over leaves them queued (said by a beep).
        guard fitsInTheBox(personQueue.peekTakeBack(all: takesAll)) else { return 0 }
        let taken = personQueue.takeBack(all: takesAll)
        guard !taken.isEmpty else { return 0 }
        restoreToBox(taken)
        onChange?(.queue)
        return taken.count
    }

    /// The files of `messages` fit in the box beside what waits there.
    private func fitsInTheBox(_ messages: [AgentPaneQueuedMessage]) -> Bool {
        let files = messages.reduce(0) { $0 + $1.files.count }
        return files == 0 || attachments.pending.count + (draftToRestore?.files.count ?? 0) + files <= AgentPaneAttachmentStore.maxFiles
    }

    /// `taken` goes back into the box (after what already waits to go there); the pane puts it before what is typed.
    private func restoreToBox(_ taken: [AgentPaneQueuedMessage]) {
        guard !taken.isEmpty else { return }
        let before = draftToRestore
        draftToRestore = (AgentPaneMessageQueue.draft(taken, before: before?.text ?? "", typedLast: false),
                          (before?.files ?? []) + taken.flatMap(\.files))
        askAgain(taken)
    }

    /// Takes one queued message back into the box (its row's Edit).
    @discardableResult
    func editQueued(_ id: Int) -> Bool {
        guard let message = personQueue.items.first(where: { $0.id == id }), fitsInTheBox([message]),
              personQueue.remove(id) != nil else { return false }
        restoreToBox([message])
        onChange?(.queue)
        return true
    }

    /// Removes one queued message before it went (its row's ×).
    func removeQueued(_ id: Int) {
        guard let message = personQueue.remove(id) else { return }
        attachments.discard(message.files)
        askAgain([message])
        onChange?(.queue)
    }

    /// The agent never got these: the questions they answered are up again.
    private func askAgain(_ messages: [AgentPaneQueuedMessage]) {
        for question in messages.compactMap(\.answers) { _ = askPerson(question) }
    }

    /// ⌃Return (Claude Code) / a row's Send now: what is queued goes now. A turn that runs stops first; the messages
    /// (and what the agent hadn't read) go right after, whatever the harness does after a plain Esc.
    func sendQueuedNow(_ id: Int? = nil) {
        guard !personQueue.isEmpty else { return }
        holdQueueForNextMessage = false
        // A row's Send now: that one goes first (Codex, OpenCode and Copilot send one per turn).
        if let id { personQueue.moveToFront(id) }
        switch phase {
        case .waiting:
            // (Review) The message before them waits for memory: stopping would drop it. They go right after it.
            personQueue.setDelivery(.afterTurn, for: personQueue.held.map(\.id))
            onChange?(.queue)
        case .running:
            sendsQueueAfterStop = true
            cancel()
        case .ready, .resting:
            sendPersonQueue()
        default:
            break
        }
    }

    /// Sends what is queued as the next message(s): all together (Claude Code, Antigravity) or the oldest (one per
    /// turn: Codex, OpenCode, Copilot). Messages the agent had but never read go too (a stop dropped them).
    private func sendPersonQueue() {
        guard !holdsMessages, !isSetAside, phase == .ready && client != nil || phase == .resting else { return }
        // (Review) A steer still on its way goes first once answered (`steerAnswered` sends what is held then).
        guard !personQueue.held.isEmpty, personQueue.steering.isEmpty else { return }
        holdQueueForNextMessage = false
        closeTakenOutFolders()
        let all = personQueue.takeHeldForSending()
        let going = AgentPaneMessageQueue.nextBatch(from: all, sendsTogether: queueStyle.sendsQueuedTogether, isResting: phase == .resting)
        for rest in all.dropFirst(going.count).reversed() { personQueue.putFront(rest) }
        let text = going.map(\.text).joined(separator: "\n\n")
        let files = going.flatMap(\.files)
        let context = going.flatMap(\.context)
        let names = going.compactMap(\.contextNames).joined(separator: ", ")
        // (Nightly SEC-G3) Pasted words in any of them: what was typed, in the same order (`AgentPaneEntry.typed`).
        let typed = going.contains { $0.typed != nil } ? going.map { $0.typed ?? $0.text }.joined(separator: "\n\n") : nil
        // `nextBatch` guarantees either zero replies in the batch or a single standalone quoted message.
        let replyTo = going.count == 1 ? going[0].replyTo?.sanitized() : nil
        let own = going.filter { !$0.isFromAfar }
        onChange?(.queue)
        if !send(text, context: context, contextNames: names.isEmpty ? nil : names, takesFiles: false, queuedFiles: files,
                 typed: typed, raw: replyTo?.formattedMessage(text), fromAfar: going.filter(\.isFromAfar).map { AgentPaneAfar($0.text, files: $0.files, replyTo: $0.replyTo) },
                 ownPart: own.isEmpty ? nil : (own.map(\.text).joined(separator: "\n\n"), own.flatMap(\.files)),
                 replyTo: replyTo) {
            // (Review) Couldn't go: back in the queue, nothing lost.
            for message in going.reversed() { personQueue.putFront(message) }
            onChange?(.queue)
        }
    }

    /// The turn ended: what was queued goes on the way the harness does it.
    private func settleQueueAfterTurn(_ outcome: TurnOutcome) {
        sendsQueueAfterStop = sendsQueueAfterStop && outcome == .stopped
        defer { sendsQueueAfterStop = false }
        switch outcome {
        case .finished:
            // The agent read what it had (its turn waits for a steered message's answer).
            markHandedOverRead()
        case .stopped:
            // A stop drops what the agent hadn't read yet: it is queued again, as typed.
            personQueue.markHeld(personQueue.handedOver.map(\.id))
            if !queueStyle.sendsQueuedAfterStop, !sendsQueueAfterStop {
                // Codex: back into the box, unsent ("restore them into the composer").
                // One from another device has no box here: it goes next.
                restoreToBox(personQueue.takeAll { !$0.isFromAfar })
            }
        case .failed:
            // Like Antigravity after an error: they wait for the person's next message (or Send now), so a failing turn
            // isn't run again and again.
            personQueue.markHeld(personQueue.handedOver.map(\.id))
        }
        personQueue.setDelivery(.afterTurn, for: personQueue.items.map(\.id))
        onChange?(.queue)
    }

    /// The chat can't go on (the agent exited or failed, Agents turned off): nothing queued is lost, it goes back into
    /// the box.
    private func returnQueueToBox(saying why: String?) {
        guard !personQueue.isEmpty else { return }
        var taken = personQueue.takeAll()
        // (Review) The chat's file copies are deleted with its agent: only the words go back.
        for index in taken.indices { taken[index].files = [] }
        restoreToBox(taken)
        let what = taken.count == 1 ? "Your queued message wasn't sent" : "Your \(taken.count) queued messages weren't sent"
        appendEntry(.notice(text: "\(what)\(why.map { ": \($0)" } ?? ""). \(taken.count == 1 ? "It's" : "They're") back in the box.", isProblem: false))
        onChange?(.queue)
    }

    /// A step started or changed: Claude Code's held messages go once a step runs; a message handed over (steering
    /// request) is read with the results of the step that ends after it.
    private func queueSawStep(_ call: AgentChatToolCall) {
        guard phase == .running, !personQueue.isEmpty else { return }
        if call.status == .completed || call.status == .failed {
            if agentInfo?.steering == .steeringRequest, !personQueue.handedOver.isEmpty || !personQueue.steering.isEmpty {
                stepEndedSinceHandOver = true
            }
        } else if stepEndedSinceHandOver {
            // The agent moved on to its next step: it read what it was handed with the last step's results.
            markHandedOverRead()
        }
        handOverQueued()
    }

    /// The agent wrote again after a step ended: it read what it was handed.
    private func queueSawAnswer() {
        guard stepEndedSinceHandOver, !personQueue.handedOver.isEmpty else { return }
        markHandedOverRead()
    }

    /// After a failed turn, queued messages wait for the person's next message (or Send now).
    private var holdQueueForNextMessage = false

    /// The person sends `text` from the box while the chat is ready. Messages still queued (after a failed turn) go
    /// first, the way the harness sends queued ones.
    @discardableResult
    func sendFromPerson(_ text: String, context: [AgentChatContent], contextNames: String?, takesFiles: Bool = true, afar: [AgentPaneAttachment]? = nil, replyTo: AgentMessageReply? = nil) -> Bool {
        holdQueueForNextMessage = false
        let refused = refusedSignedOut
        refusedSignedOut = nil
        dropHeld(Array(heldBack.keys))
        guard !personQueue.isEmpty else {
            return send(text, context: context, contextNames: contextNames, takesFiles: takesFiles, queuedFiles: afar ?? [],
                        raw: replyTo?.formattedMessage(text), fromAfar: afar.map { [AgentPaneAfar(text, files: $0, replyTo: replyTo)] } ?? [],
                        replyTo: replyTo)
        }
        let pending = takesFiles ? attachments.takePending() : []
        let inlined = AgentPastedText.inline(text, files: pending)
        guard personQueue.add(inlined.text, files: inlined.files + (afar ?? []), context: context, contextNames: contextNames, delivery: .afterTurn,
                              typed: inlined.typed, isFromAfar: afar != nil, replyTo: replyTo) != nil else {
            attachments.putBack(pending)
            return false
        }
        // It was refused, and those that wait were written after it.
        if afar != nil, text == refused, let id = personQueue.items.last?.id { personQueue.moveToFront(id) }
        sendPersonQueue()
        return true
    }

    // MARK: Set aside (managing things: deleted, while its Undo shows)

    /// The chat was deleted and its Undo still shows: its agent runs on (or goes on starting), but nothing is sent to it and
    /// nothing saves the chat.
    private(set) var isSetAside = false
    /// The messages on their way when it was set aside never go by themselves, also after Undo.
    private var holdsMessages = false

    func setAside() {
        isSetAside = true
        holdsMessages = true
        takeBackAllowed()
        cancel()
    }

    /// Undo. What had not been sent is said to be unsent once the chat can take a message.
    func takeBack() {
        guard isSetAside else { return }
        isSetAside = false
        if sessionOnDisk, let last = unsavedLastChat {
            unsavedLastChat = nil
            remember(last)
        }
        settleHeldMessages()
    }

    private func settleHeldMessages() {
        guard holdsMessages, !isSetAside else { return }
        guard hasMessageWaiting else {
            holdsMessages = false
            return
        }
        switch phase {
        case .idle, .starting, .waiting, .running: return  // `setPhase(.ready)` comes back here
        case .ready, .resting, .failed, .closed: break
        }
        holdsMessages = false
        // (iPhone) What was written on another device has no box here: it waits for the next message.
        if personQueue.items.contains(where: \.isFromAfar) { holdQueueForNextMessage = true }
        // (Review) What the person queued goes back into the box, said once.
        if personQueue.items.contains(where: { !$0.isFromAfar }) {
            let mine = personQueue.takeAll { !$0.isFromAfar }
            restoreToBox(mine)
            let what = mine.count == 1 ? "Your queued message wasn't sent" : "Your \(mine.count) queued messages weren't sent"
            appendEntry(.notice(text: "\(what): the chat was deleted and brought back. \(mine.count == 1 ? "It's" : "They're") back in the box.",
                                isProblem: false))
            onChange?(.queue)
        }
        // (Codex's questions) An answer has no row to point at ("You answered" says it): it is named.
        let queued = queuedMessages.filter { $0.from != Self.codexAnswerSource }
        let wokeWithAnswer = contentAfterWake != nil && answerAfterWake
        let losesAnswer = wokeWithAnswer || queued.count < queuedMessages.count
        let count = queued.count + (contentAfterWake == nil || wokeWithAnswer ? 0 : 1)
        queuedMessages = []
        contentAfterWake = nil
        afarAfterWake = []
        answerAfterWake = false
        if losesAnswer {
            appendEntry(.notice(text: "Your answer wasn't sent: the chat was deleted and brought back.", isProblem: false))
        }
        guard count > 0 else { return settleMessage(arrived: false) }
        // The one that woke the chat is in the transcript already.
        for message in queued {
            appendEntry(.user(text: message.text, context: nil))
            entries[entries.count - 1].from = message.from
            entries[entries.count - 1].typed = message.forward?.typed
        }
        let what = count == 1 ? "This message wasn't sent" : "These \(count) messages weren't sent"
        appendEntry(.notice(text: "\(what): the chat was deleted and brought back. Send \(count == 1 ? "it" : "them") again to go on.",
                            isProblem: false))
        settleMessage(arrived: false)
    }

    // Counters (tests).
    private(set) var flushCount = 0
    private(set) var chunkCount = 0
    /// (Smooth reveal) Reveal steps that showed waiting text.
    private(set) var revealStepCount = 0
    /// (Smooth reveal) Characters that arrived and aren't shown yet.
    var pendingRevealCharacters: Int { revealBacklogCount }
    private(set) var cancelCount = 0
    private(set) var closeCount = 0

    /// The name this chat was reopened with (`reopenedTitle`).
    private let reopenedName: String?

    /// The earlier session couldn't be reopened and a new one starts: a plain chat drops the earlier chat's name (its
    /// first message names it). One the person gave it meanwhile stays, and a project's chat is still the same chat.
    private func dropReopenedName() {
        // Unless the earlier chat is still in the list, under its key.
        if keepsSavedKey, let savedKey, !AgentPaneRecentChats.load().contains(where: { $0.wireKey == savedKey }) {
            keepGivenKey(savedKey)
            EarlierChats.drop(savedKey)
        } else if projectSpaceID == nil, !hasSessionKey {
            // The earlier chat keeps its key and what it carried on from: this one isn't told of either.
            projectKey = UUID()
        }
        reopenFailed = true
        if projectSpaceID == nil, title == reopenedName {
            title = nil
            titleSource = .words
        }
    }

    /// `isProjectChat`: a project's coordinator or thread (its name comes with `resume`, from its own record).
    init(choice: AgentPaneAgentChoice, model: String? = nil, resume: AgentPaneResume? = nil, resumeIsLastChat: Bool = false,
         workplace: AgentChatWorkplace = .none, isProjectChat: Bool = false) {
        self.choice = choice
        self.model = model
        self.resume = resume
        self.resumeIsLastChat = resume != nil && resumeIsLastChat
        self.workplace = workplace
        let reopenedName = Self.reopenedTitle(resume, kind: choice.kind, agentName: choice.displayName,
                                              isProjectChat: isProjectChat)
        self.reopenedName = reopenedName
        self.title = reopenedName
        if let resume, !isProjectChat, AgentChatNames.name(of: resume.id, kind: choice.kind) != nil { self.titleSource = .person }
        self.queueStyle = AgentPaneQueueStyle.of(choice.kind)
        AgentRunSlots.shared.chatOpened()
    }

    /// (Beta 34 fix) The name a reopened chat starts with (its header, the sidebar's Chats). For a plain chat, the name the
    /// person gave it (`AgentChatNames`), then Aere's own record of the session (its first message, or the name it was given) comes before the title the agent lists it
    /// under. A project's chats come with their own saved name (`ProjectChatRecord`) and use only that. Either way an
    /// own copy's name ("claude-code-7763", the title Claude Code lists a session that ran in one under) is no name.
    static func reopenedTitle(_ resume: AgentPaneResume?, kind: AgentPaneAgentKind, agentName: String,
                              isProjectChat: Bool = false, saved: [String: AgentPaneLastChat]? = nil) -> String? {
        guard let resume else { return nil }
        func usable(_ raw: String?) -> String? {
            guard let raw else { return nil }
            let line = AgentAttentionCaption.singleLine(raw, limit: 80)
            guard !line.isEmpty, !isCopyName(line, agentName: agentName) else { return nil }
            // Two agents can share a copy (switching agents with changes not committed): it has the first one's name.
            if let cwd = resume.cwd, line == URL(fileURLWithPath: cwd).lastPathComponent,
               AereAgent.allCases.contains(where: { isCopyName(line, agentName: $0.displayName) }) { return nil }
            return line
        }
        guard !isProjectChat else { return usable(resume.title) }
        // (Managing things) A name the person gave it comes first: one given in Earlier chats (the agent's own list) is only
        // in `AgentChatNames`.
        if let named = AgentChatNames.name(of: resume.id, kind: kind).map({ AgentAttentionCaption.singleLine($0, limit: 80) }),
           !named.isEmpty { return named }
        let record = saved.map { $0[resume.id] } ?? savedRecords(of: kind).first { $0.sessionID == resume.id }
        if let name = usable(record?.title) { return name }
        guard let listed = usable(resume.title), !AgentChatTitle.isPlaceholder(listed) else { return nil }
        return resume.titleIsMessage ? AgentChatTitle.words(of: listed) : listed
    }

    /// Aere's own records of an agent's plain chats, the last chat first.
    static func savedRecords(of kind: AgentPaneAgentKind) -> [AgentPaneLastChat] {
        ([AgentPaneLastChat.load()].compactMap { $0 } + AgentPaneRecentChats.load()).filter { $0.kind == kind && $0.spaceID == nil }
    }

    /// `title` is the name Aere gives an agent's own copy of a folder (`AgentWorktrees.makeCopy`: "claude-code-7763"),
    /// not words anyone wrote.
    static func isCopyName(_ title: String, agentName: String) -> Bool {
        let base = AgentWorktrees.slug(agentName, fallback: "agent")
        guard title.hasPrefix(base + "-") else { return false }
        let tail = title.dropFirst(base.count + 1)
        return tail.count == 4 && tail.allSatisfy { ("0"..."9").contains($0) || ("a"..."f").contains($0) }
    }

    /// (Project Spaces, step 1) Counters (tests).
    private(set) var restCount = 0
    private(set) var wakeCount = 0
    /// (2026-12-16) A saved chat opened only to be read: it shows as resting with no agent program, and its agent starts
    /// (`start`) with the first message sent to it. Opening an idle thread used to start its agent, which showed it
    /// "working" for a moment and kept a program running for nothing.
    private(set) var startsWhenWoken = false
    /// A saved chat that was opened and read, with nothing sent or added to it.
    var wasOnlyRead: Bool { startsWhenWoken && phase == .resting && queuedMessages.isEmpty && attachments.pending.isEmpty }
    /// `wake` asked a chat that never started to start: `start` may run from `.starting`.
    private var startFromWake = false
    /// (2026-12-16) The thread called `report` with `done`: it is resolved when this turn ends (if it ends well).
    var resolvesWhenTurnEnds = false
    /// Who a reopened chat's summary comes from (Aere; it never reopens a resolved thread by itself).
    static let summarySource = "Aere · a summary of this chat so far"
    /// (Review) A message is on its way to the agent (kept for after a wake, or queued behind a turn).
    /// (Those a failed one still has for Try again, or for the agent before, aren't.)
    var hasMessageWaiting: Bool { contentAfterWake != nil || !(queuedMessages.isEmpty || hasFailed && isTakingOver) || !personQueue.isEmpty }

    /// (2026-12-16) Instead of `start`: the chat rests until a message goes to it (the person's, the coordinator's, a
    /// comment). Only before it started.
    func restUntilWritten() {
        guard phase == .idle else { return }
        startsWhenWoken = true
        setPhase(.resting)
    }

    /// A turn runs or waits for its slot (Stop shows).
    var isBusy: Bool { phase == .running || phase == .waiting }

    /// When it last became ready.
    private(set) var idleSince = Date.distantPast
    /// Its agent's program runs, or is about to.
    var isAwake: Bool { [.starting, .ready, .waiting, .running].contains(phase) }

    /// (Managing things) Ending the chat now loses something that Undo can't bring back: a turn, a question that waits, a
    /// message on its way, or what it does in the background.
    var isAtWork: Bool { hasTurnAtStake || worksInBackground }
    /// A turn, a question that waits or a message on its way.
    var hasTurnAtStake: Bool { isBusy || !permissionQueue.isEmpty || hasMessageWaiting }
    /// A command runs on or the agent follows up by itself, whatever the chat is: a thread past `maxBackgroundWait`, a
    /// coordinator and a plain chat have no hold (`isWorkingInBackground`) for it.
    var worksInBackground: Bool { isWorkingInBackground || backgroundTasks > 0 || agentInTurn }

    /// (Managing things) The agent can reopen it after it was closed. A chat opened only to be read hasn't asked the agent:
    /// it was saved, so it was reopenable when it was last used.
    var canBeReopened: Bool {
        guard let info = agentInfo else { return resume != nil }
        return info.canLoadSessions && agentSessionID != nil && sessionOnDisk
    }

    /// It stopped working, and what was said shows: the next message opens it again.
    var takesMessageAgain: Bool { hasFailed && ((isTakingOver && (projectSpaceID == nil || isCoordinator)) || (resume != nil && projectSpaceID == nil && !isUnread)) }

    /// (Nightly review) An empty chat the pane may end by itself (×, New Chat): nothing said, nothing running, nothing
    /// waiting to be sent, not a coordinator and not a thread the coordinator started (it is still starting, its task queued).
    var isDisposableWhenEmpty: Bool {
        entries.isEmpty && !isBusy && queuedMessages.isEmpty && personQueue.isEmpty && !isCoordinator && !startedByCoordinator
    }

    /// (Agents redesign PR 2) Nothing was said yet (no message from the person or anyone, no answer): the pane shows the
    /// new chat box, and the agent chip swaps this chat's agent instead of starting another chat. A start that failed
    /// (its notice is the only row) counts as nothing said.
    /// The start failed (or the agent stopped for good).
    var hasFailed: Bool { if case .failed = phase { true } else { false } }

    /// An earlier chat outside projects whose agent still brings back what was said.
    var isBeingReopened: Bool { resume != nil && projectSpaceID == nil && [.idle, .starting].contains(phase) }

    /// Its agent couldn't bring back what was said, and Aere has no copy of it (`ChatCopies`).
    var isUnread: Bool { resume != nil && projectSpaceID == nil && !isBeingReopened && !hasWords }

    private var hasWords: Bool {
        entriesToSave.contains { entry in
            // (Not a card: the one that asks about the project's servers comes before its agent starts.)
            switch entry.kind {
            case .user, .agent: true
            case .activity, .card, .notice: false
            }
        }
    }

    // MARK: Another agent takes over (2026-12-27)

    /// The chat with the agent before, as it was: picking that one again brings it back until this one has got its first message.
    private(set) var before: AgentPaneChat?
    /// It goes on from `before`, and its agent has nothing of that yet: Aere still keeps the chat as that one's.
    var isTakingOver: Bool { before != nil && !hasTakenOver }
    private var hasTakenOver = false
    /// Another chat stands in its place: nothing is kept of this one.
    private(set) var isBehind = false
    /// The agent before was cut off: this one carries on by itself, once it is ready.
    private(set) var carriesOnByItself = false
    /// Whose session the chat is kept with.
    var keptAs: AgentPaneChat { isTakingOver ? before ?? self : self }

    /// The last thing said waits for an answer that its agent didn't finish: it was stopped, it failed, or it still works.
    var wasCutOff: Bool {
        // (Its message is back in the box: the person sends it.)
        guard !isUnread, retryNoticeID == nil, hasWords else { return false }
        if hasTurnAtStake { return true }
        if lastTurnEndedAt != nil { return !lastTurnWentWell && !lastEndedTurnWasQuietCommand }
        // One opened again: by how it ended, not by why its agent couldn't start now. (Or its agent stopped for good over the first message here.)
        let old = lastRestoredEntry ?? -1
        if hasFailed, entries.contains(where: { if case .user = $0.kind { $0.id > old && !$0.isReplayed && !EarlierChats.isNote(from: $0.from) } else { false } }) { return true }
        guard let last = entries.last(where: { entry in
            switch entry.kind {
            case .card: false
            case .notice: entry.id <= old
            case .user, .agent, .activity: true
            }
        }) else { return false }
        switch last.kind {
        case .notice(let text, let isProblem): return isProblem || text == Self.stoppedLine || text == Self.stoppedBeforeItStarted
        case .user(let text, _): return !EarlierChats.isNote(from: last.from) && !(Self.commandName(text, among: commands).map(Self.isHousekeepingCommand) ?? false)
        case .agent, .activity, .card: return false
        }
    }

    /// What was on its way to the agent, for the next one. The files with it are in folders of their own: the chat may close before.
    struct Unsent {
        fileprivate var messages: [(text: String, from: String?, forward: AgentPaneForward?, raw: String?)] = []
        var afar: [AgentPaneAfar] = []
        /// The next one carries on by itself.
        var carriesOn = false
        var isEmpty: Bool { messages.isEmpty && afar.isEmpty }
        static func + (first: Unsent, second: Unsent) -> Unsent {
            Unsent(messages: first.messages + second.messages, afar: first.afar + second.afar, carriesOn: first.carriesOn || second.carriesOn)
        }
    }

    /// The person's last pick of another agent for this chat, while it goes on. It goes along to the chat that takes over, and back.
    var agentSwitch: AgentPaneSwitch?
    /// What waits here while it isn't clear yet which agent gets it: one was picked, and then another.
    private(set) var held = Unsent()
    func hold(_ unsent: Unsent) {
        (isSetAside, holdsMessages) = (false, false)
        held = held + unsent
    }
    func takeHeld() -> Unsent {
        defer { held = Unsent() }
        return held
    }

    /// Another agent is about to take over: its turn stops, and what waits is taken out. What the person queued is in the box's draft
    /// (`takeDraftToRestore`). Undone by `giveBack`.
    func stopForNext() -> Unsent {
        takeBackAllowed()
        isSetAside = true
        holdsMessages = true
        var unsent = Unsent()
        restoreToBox(personQueue.takeAll { !$0.isFromAfar })
        unsent.afar = takeWaitingFromAfar()
        unsent.messages = queuedMessages
        for index in unsent.messages.indices {
            guard let files = unsent.messages[index].forward?.files, !files.isEmpty else { continue }
            unsent.messages[index].forward?.files = attachments.setAside(files)
        }
        queuedMessages = []
        // (Those that woke it are in the chat already.)
        (contentAfterWake, textAfterWake, afarAfterWake, answerAfterWake, filesAfterWake) = (nil, nil, [], false, [])
        cancel()
        return takeHeld() + unsent
    }

    /// No agent takes over after all: what waited goes to this one.
    func goOnAfterAll(with unsent: Unsent = Unsent()) {
        (isSetAside, holdsMessages) = (false, false)
        let unsent = takeHeld() + unsent
        for message in unsent.messages {
            if !deliver(message.text, from: message.from, forward: message.forward, raw: message.raw) {
                appendEntry(.notice(text: "\(message.from.map { "The message from \($0)" } ?? "A waiting message") wasn't sent.", isProblem: true))
            }
            AgentPaneAttachmentStore.discardSetAside(message.forward?.files ?? [])
        }
        goOnFromAfar(unsent.afar)
        onChange?(.queue)
    }

    /// The chat was deleted meanwhile: they wait in it as anything else that did, for Undo.
    func keep(_ unsent: Unsent) {
        queuedMessages += taken(unsent.messages)
        holdFromAfar(unsent.afar)
    }

    private func taken(_ messages: [(text: String, from: String?, forward: AgentPaneForward?, raw: String?)]) -> [(text: String, from: String?, forward: AgentPaneForward?, raw: String?)] {
        messages.map { message in
            defer { AgentPaneAttachmentStore.discardSetAside(message.forward?.files ?? []) }
            return (message.text, message.from, copied(message.forward), message.raw)
        }
    }

    /// A message that went to this agent while it takes over. `own`: the person's part of it that was written on this Mac.
    private struct SentMeanwhile {
        var text: String
        var from: String?
        var forward: AgentPaneForward?
        var raw: String?
        var own: (text: String, files: [AgentPaneAttachment])?
        var afar: [AgentPaneAfar]
        var isThePersons: Bool { AgentPaneChat.isThePersons(from) && forward == nil }
        /// It was refused, and is sent again.
        func isAgain(_ other: SentMeanwhile) -> Bool {
            text == other.text && from == other.from && forward?.key == other.forward?.key && own?.files.count == other.own?.files.count
                && afar.map(\.files.count) == other.afar.map(\.files.count)
        }
    }
    /// Until the agent has taken one they aren't said to anyone.
    private var sentMeanwhile: [SentMeanwhile] = []

    private func noteSentMeanwhile(_ message: SentMeanwhile) {
        sentMeanwhile.removeAll { message.isAgain($0) }
        sentMeanwhile.append(message)
    }

    /// It doesn't get them after all: they wait again, the person's in the box.
    private func takeBackSent() {
        let sent = sentMeanwhile
        sentMeanwhile = []
        queuedMessages.insert(contentsOf: sent.filter { !$0.isThePersons }.map { ($0.text, $0.from, $0.forward, $0.raw) }, at: 0)
        let mine = sent.filter(\.isThePersons).compactMap(\.own)
        sayLeftOut(attachments.giveBack(mine.flatMap(\.files)))
        if !mine.isEmpty { keepUnsent(mine.filter { Self.isThePersonsText($0.text, files: $0.files) }.map(\.text)) }
        holdFromAfar(setAside(sent.flatMap(\.afar)))
    }

    /// The same chat starts again (`handOnBefore`): what others said meanwhile.
    var unsentForAgain: Unsent {
        var unsent = Unsent()
        unsent.messages = queuedMessages
        return unsent
    }

    /// It goes on from `earlier` in its place, with all that was said there. Its agent gets a short note with the first message, or by
    /// itself when `carriesOn`: the one before was cut off. Before it starts.
    func takeOver(from earlier: AgentPaneChat, unsent: Unsent, carriesOn: Bool) {
        before = earlier
        carriesOnByItself = carriesOn
        // Copy and bank the outgoing session without mutating `earlier.tokenLedger`, so cancelling handover preserves it.
        var carried = earlier.tokenLedger
        carried.bankCurrent(newSessionID: nil)
        tokenLedger = carried
        entries = earlier.entries.map { entry in
            guard case .card(let card) = entry.kind, case .projectServers(_, _, nil) = card.kind else { return entry }
            var entry = entry
            entry.kind = Self.settled(entry.kind)
            return entry
        }
        (nextEntryID, droppedEntries, lastRestoredEntry, cardsAside) = (earlier.nextEntryID, earlier.droppedEntries, entries.last?.id, earlier.cardsAside)
        (title, titleSource, namingMessage) = (earlier.title, earlier.titleSource, earlier.namingMessage)
        (usedInSpace, usedBefore, pickedFolder) = (earlier.usedInSpace, earlier.lastUsedAt, earlier.pickedFolder)
        (personWroteAt, personWroteEntry, projectThreadNumber) = (earlier.personWroteAt, earlier.personWroteEntry, earlier.projectThreadNumber)
        ownFolder = earlier.ownFolder
        takeFolders(of: earlier)
        if projectSpaceID != nil {
            earlierSessions = earlier.earlierSessions
        } else {
            sessionsBefore = earlier.sessionsBefore
            if let id = earlier.listedSessionID {
                let session = ProjectChatRecord.Session(kind: earlier.listedKind, id: id)
                standsInFor = session
                if !sessionsBefore.contains(session) { sessionsBefore.append(session) }
            }
        }
        let ending = carriesOn ? AgentPickUp.carryOn : projectSpaceID == nil ? AgentPickUp.personFollows : AgentPickUp.messageFollows
        let note = (text: BrowserWindowController.handOffNote(for: earlier, ending: ending), from: EarlierChats.switchSource + earlier.choice.displayName)
        openingNote = note
        noteRow = nextEntryID
        appendEntry(.user(text: note.text, context: nil))
        entries[entries.count - 1].from = note.from
        queuedMessages = taken(unsent.messages)
        goOnFromAfar(unsent.afar)
        rowsWereReplaced()
    }

    /// The other one has its place now.
    func stepBehind() {
        isBehind = true
        endNaming()
        // (It wouldn't stop working in the same folder. One that only can't rest waits, and does nothing.)
        guard !rest(), isBusy || worksInBackground || [.idle, .starting].contains(phase) else { return }
        (wasEndedForNext, wokenForMessage) = (true, false)
        fail("Another agent took over.")
        shutDownAgent(keepsFiles: true)
    }
    /// It has to start again to go on.
    private(set) var wasEndedForNext = false

    /// Another agent was picked: the chat with the one before, as it was. `unsent`: what the others told this one meanwhile, for the one
    /// that has the chat in the end. What the person sent it is in the box's words and files.
    func giveBack() -> (chat: AgentPaneChat, unsent: Unsent)? {
        guard isTakingOver, let earlier = before else { return nil }
        before = nil
        isBehind = true
        takeBackSent()
        var unsent = stopForNext()
        unsent.carriesOn = carriesOnByItself
        (earlier.isBehind, earlier.isSetAside, earlier.holdsMessages) = (false, false, false)
        for entry in entries where entry.id > noteRow ?? .max { if case .card(let card) = entry.kind { earlier.appendCard(card) } }
        earlier.cardsAside = cardsAside
        if titleSource == .person, let title, title != earlier.title { earlier.rename(title) }
        return (earlier, unsent)
    }

    /// It failed before its agent got anything, and starts again: the chat before it is the new one's.
    func handOnBefore() {
        guard isTakingOver else { return }
        (before, isBehind, sentMeanwhile, queuedMessages) = (nil, true, [], [])
    }

    /// The line where it took over, and Aere's lines since.
    private func isOfTakeOver(_ entry: AgentPaneEntry) -> Bool {
        guard let noteRow, entry.id >= noteRow else { return false }
        if case .card = entry.kind { return false }
        return true
    }

    /// Its agent is ready: it carries on where the one before was cut off, unless a message waits that says how to go on.
    private func carryOn() {
        guard carriesOnByItself, isTakingOver, phase == .ready, client != nil, !holdsMessages, contentAfterWake == nil, personQueue.isEmpty,
              queuedMessages.isEmpty, let note = openingNote else { return }
        (noteOnItsWay, openingNote, commandTurn) = (note, nil, nil)
        if standsInFor == nil, let last = unsavedLastChat {
            unsavedLastChat = nil
            remember(last)
        }
        takeSlot(for: [.text(note.text)])
    }

    private struct TookOver {
        var coordinator: AgentPaneAgentKind?
    }

    /// Its agent gets its first message now: the chat is this one's.
    private func takesOver() -> TookOver? {
        guard isTakingOver else { return nil }
        hasTakenOver = true
        var took = TookOver()
        if isCoordinator, let projectSpaceID {
            took.coordinator = AereProjects.project(projectSpaceID)?.coordinator
            AereProjects.edit(projectSpaceID) { $0.coordinator = choice.kind }
        }
        // (A phone that picked the agent gave the chat another key.)
        if let old = before?.projectKey { AgentPaneMediaDesk.move(from: old, to: projectKey) }
        ProjectCoordinator.persist(self)
        ProjectSpaces.changed()
        return took
    }

    /// Nobody was signed in: its agent took nothing.
    private func takesBack(_ took: TookOver) {
        guard let earlier = before else { return }
        (hasTakenOver, sessionOnDisk) = (false, false)
        AgentPaneMediaDesk.move(from: projectKey, to: earlier.projectKey)
        if isCoordinator, let projectSpaceID { AereProjects.edit(projectSpaceID) { $0.coordinator = took.coordinator } }
        ProjectCoordinator.persist(self)
        ProjectSpaces.changed()
    }

    /// The chat is this agent's now: what the one before kept open goes. (Its copy of a project is this one's too.)
    private func letGoOfBefore() {
        guard hasTakenOver, let earlier = before else { return }
        (before, sentMeanwhile) = (nil, [])
        attachments.inherit(from: earlier.attachments)
        earlier.close()
        if earlier.projectKey != projectKey { EarlierChats.drop(earlier.projectKey) }
    }

    // MARK: Aere's own copy (outside projects)

    /// The session that couldn't be opened, or that of the agent before (`takeOver`), until this chat's new one has something in it: the
    /// lists still know the chat by it.
    private var standsInFor: ProjectChatRecord.Session?
    /// The agent's id of the chat as the lists have it: also of one that is still being opened, or couldn't be.
    var listedSessionID: String? { standsInFor?.id ?? agentSessionID ?? resume?.id }
    /// The agent whose id that is.
    var listedKind: AgentPaneAgentKind { standsInFor?.kind ?? choice.kind }
    /// The note that waits (`openingNote`) is about this chat itself: opened once more, it needs none.
    var notesItself: Bool { standsInFor != nil }
    /// See `AgentPaneLastChat.sessionsBefore`.
    var sessionsBefore: [ProjectChatRecord.Session] = []
    /// Its agent did bring back what was said.
    private var isBroughtBack = false
    /// The rows from here on came from a replay.
    private var replayStart: Int?

    /// Its agent can't bring back what was said: Aere's copy stands in for it. False: there is none, or it isn't needed.
    private func showCopy() async -> Bool {
        guard resume != nil, projectSpaceID == nil, !isBroughtBack else { return false }
        if hadSavedEntries { return true }
        guard let copy = await ChatCopies.copy(of: projectKey, profile: profileID), phase == .starting else { return false }
        show([.copy(0..<copy.entries.count)], of: copy, and: [])
        // The agent may go on telling the session it couldn't open.
        hidesReplay = true
        return true
    }

    /// The agent has told what it has of the chat. Where that isn't all of it, Aere's copy fills in the rest.
    private func fillFromCopy() async {
        guard let copy = await ChatCopies.copy(of: projectKey, profile: profileID), phase == .starting else { return }
        let isWhole = historyLoadedSeen
        // (More than a chat shows: it isn't filled in.)
        guard !isWhole || droppedEntries == 0 else { return }
        let told = droppedEntries == 0 ? Array(entries.dropFirst(replayStart ?? 0)) : []
        let wentOn = !sessionsBefore.isEmpty
        if let parts = copy.join(told, isWhole: isWhole, wentOn: wentOn) { show(parts, of: copy, and: told) }
        if !wentOn {
            // It couldn't be opened the last time, and nothing was written in the new session.
            await EarlierChats.dropOwnPart(of: projectKey)
        } else if isWhole, openingNote == nil, !told.contains(where: { if case .user(let text, _) = $0.kind { EarlierChats.isNote(text: text) } else { false } }) {
            // Only a command was sent since: its agent still doesn't know.
            openingNote = (BrowserWindowController.handOffNote(for: self, ending: AgentPickUp.personFollows), EarlierChats.switchSource + choice.displayName)
        }
    }

    /// `parts` of Aere's copy and of what the agent told take the place of all that was told. What Aere said before the agent was asked stays, below.
    private func show(_ parts: [ChatCopy.Part], of copy: ChatCopy, and told: [AgentPaneEntry]) {
        let own = droppedEntries == 0 ? Array(entries.prefix(replayStart ?? entries.count)) : []
        func add(_ rows: [AgentPaneEntry]) {
            for row in rows {
                appendEntry(row.kind)
                entries[entries.count - 1].from = row.from
                entries[entries.count - 1].isReplayed = row.isReplayed
                entries[entries.count - 1].foldsAnswer = row.foldsAnswer
            }
        }
        dropReplayedEntries()
        for part in parts {
            switch part {
            case .told(let rows): add(Array(told[rows]))
            case .copy(let rows):
                restoredEntries = ProjectChatStore.kinds(Array(copy.entries[rows]))
                installRestoredEntries()
                // What the person typed and what they pasted isn't told apart any more.
                for index in entries.indices { if case .user = entries[index].kind { entries[index].isReplayed = true } }
            }
        }
        add(own)
    }

    /// The chat shows Aere's copy and goes on in a new session. Nothing is sent by itself: the note goes with the person's next
    /// message, and the agent looks up the rest.
    private func goOnInNewSession() {
        guard let resume else { return }
        keepGivenKey(projectKey)
        standsInFor = .init(kind: choice.kind, id: resume.id)
        // The chat stays the one it was: the new session doesn't name it anew.
        if title?.isEmpty == false, !isNamedByWords {
            titleSource = .person
            endNaming()
        }
        sessionsBefore.append(.init(kind: choice.kind, id: resume.id))
        openingNote = (BrowserWindowController.handOffNote(for: self, ending: AgentPickUp.personFollows), EarlierChats.switchSource + choice.displayName)
        keepEarlierSession()
    }

    /// The agent has written the session: the chat can be opened again, in place of the one it went on from.
    private func remember(_ last: AgentPaneLastChat) {
        let earlier = standsInFor
        standsInFor = nil
        if let earlier { AgentPaneRecentChats.remove(earlier.id) }
        AgentPaneLastChat.save(last)
        if earlier != nil { keepName() }
    }

    /// The agent didn't take the message that `remember` was for: the lists know the chat by its old session again.
    private func forget(_ last: AgentPaneLastChat, for earlier: ProjectChatRecord.Session, _ record: AgentPaneLastChat?) {
        (standsInFor, unsavedLastChat, sessionOnDisk) = (earlier, last, false)
        forgetLastChat(last.sessionID)
        if let record { AgentPaneLastChat.save(record, usedAt: record.savedAt ?? Date()) }
    }

    /// (Managing things) The sessions of the coordinator this one took over from (another agent was picked): they go when
    /// its project is deleted (`ProjectChatRecord.earlierSessions`).
    var earlierSessions: [ProjectChatRecord.Session] = []

    /// (PR 4) Something was said in it (a message, an answer or tool use; notices don't count).
    var hasBeenTalkedIn: Bool {
        !queuedMessages.isEmpty || !unsentFromAfar.isEmpty || personQueue.items.contains(where: \.isFromAfar) || entries.contains { entry in
            switch entry.kind {
            case .user, .agent, .activity: true
            case .notice, .card: false
            }
        }
    }

    /// (PR 4) A project's coordinator before its first message (the box on the project's page).
    var isNewCoordinatorBox: Bool { isCoordinator && !hasBeenTalkedIn && !isBusy }
    /// Either box that nobody wrote in yet.
    var isNewBox: Bool { isNewChat || isNewCoordinatorBox }

    /// (PR 4) The session's folder as last sent to the agent.
    var sessionWorkingFolder: String? { sessionCwd }

    /// (2026-12-29) Whether the agent's shell is still in that folder.
    private(set) var shellPlace = ProjectShellPlace()

    /// (2026-12-29) In a mode that only reads or plans, on the way from one to another, or in a profile of the person's, which may.
    var onlyReads: Bool {
        let modes = [AgentPanePermissionDefault.option(in: configOptions), permissionOption].compactMap { $0 }
        return modes.contains { mode in
            mode.id == changingOption || mode.currentValue.hasPrefix(AgentModeLook.ownProfile) || AgentModeLook(value: mode.currentValue, name: mode.currentName) == .reads
                || mode.choices.contains { $0.value == mode.currentValue && $0.description == CodexAppServerClient.ownReadOnlyDetail }
        }
    }

    /// (PR 97 review) Whether the newest message in the chat is the person's own (not one from another agent).
    /// (2026-12-17) A message of the person's that the coordinator forwarded counts: their own words, sent on once
    /// (`ProjectMCPTools.forwardable`).
    /// (Review) Only a forward with no note from the coordinator: a note is the agent's words in the same prompt, which
    /// the person doesn't see, so it never runs under their trust (saved "allowed without asking" rules, Always allow).
    /// (Codex's questions) An answer the person gave on a card changes nothing about whose work the agent does.
    var latestMessageIsThePersons: Bool {
        guard let last = newestMessage else { return false }
        return last.from == nil || last.from == Self.forwardedSource && last.note == nil
    }

    /// The newest message to the agent that isn't an answer to its own questions.
    var newestMessage: AgentPaneEntry? {
        entries.last { if case .user = $0.kind { $0.from != Self.codexAnswerSource } else { false } }
    }

    /// A message a turn began with. (Codex's questions) Not an answer that went into the middle of one: the steps before it
    /// go on.
    static func startsTurn(_ entry: AgentPaneEntry) -> Bool {
        if case .user = entry.kind { !entry.joinedTurn } else { false }
    }

    /// (2026-12-17, forwarded messages) When the person last wrote in this chat themselves (not forwarded), while Aere
    /// runs: a message of theirs is forwarded to a thread only when it's newer than what they last wrote there.
    private(set) var personWroteAt: Date? {
        didSet {
            guard isOnlyRead else { return }
            isOnlyRead = false
            if hasBeenReady { AgentPaneLastAgent.save(choice.kind) }
        }
    }
    /// (2026-12-25) Opened because somebody looked at it from another device (`RemoteHostProjects.open`), and nobody wrote in it yet: it is
    /// that chat or none, never a new one in its place, and its agent isn't the one the person used last. Also one that is only started for
    /// what its agent offers (`RemoteHostOptions.askAgents`).
    var isOnlyRead = false
    /// Started out of sight for what its agent says (`RemoteHostOptions.startUnseen`), and closed again: it is in no list, and shares its folder.
    var isUnseen = false
    /// Cache generation captured when an unseen probe starts (`RemoteHostOptions`), preventing stale writes after invalidation.
    var optionsGeneration: Int?
    /// (Review) Which message that was (an Inkwell `/context` Aere sends for them comes after it and isn't it).
    private(set) var personWroteEntry: Int?

    /// (2026-12-17) The other threads a forwarded message went to, shown under its bubble ("also in t5, t6").
    func setAlsoIn(_ labels: [String], forEntry id: Int) {
        guard let index = entries.firstIndex(where: { $0.id == id }), entries[index].alsoIn != labels else { return }
        entries[index].alsoIn = labels
        markDirty(index)
        scheduleFlush()
    }

    /// (PR 4) Adds one of Aere's cards (never sent to the agent).
    func appendCard(_ card: AgentPaneCard) {
        appendEntry(.card(card))
        scheduleFlush()
        ProjectCoordinator.persist(self)
    }

    /// (#2346) "While you were away" in a coordinator's box nobody wrote in yet: one, the newest. Not saved with the
    /// chat, the inbox keeps it (`ProjectInbox.showAwayLine`).
    func showAwayLine(_ card: AgentPaneCard) {
        let shown = entries.compactMap { entry -> UUID? in
            guard case .card(let card) = entry.kind, case .away = card.kind else { return nil }
            return card.id
        }
        guard shown != [card.id] else { return }
        takeOut(cards: Set(shown))
        appendEntry(.card(card))
        scheduleFlush()
    }

    /// Takes these cards' rows out (they come again elsewhere in the chat).
    func takeOut(cards ids: Set<UUID>) {
        let isIts: (AgentPaneEntry) -> Bool = { if case .card(let card) = $0.kind { ids.contains(card.id) } else { false } }
        guard entries.contains(where: isIts) else { return }
        entries.removeAll(where: isIts)
        rowsWereReplaced()
    }

    /// (Project memory, part 3) One quiet line from Aere ("Aere tidied this project's memory…"), saved with the chat and
    /// never sent to the agent.
    func appendAereNotice(_ text: String) {
        appendEntry(.notice(text: text, isProblem: false))
        scheduleFlush()
        ProjectCoordinator.persist(self)
    }

    // MARK: Cards of a deleted thread (managing things)

    /// Its cards leave the coordinator's chat at once; until its Undo is over they are only set aside, and still saved.
    private var cardsAside: [UUID: [AgentPaneEntry]] = [:]

    func setCardsAside(of thread: UUID) {
        let isIts: (AgentPaneEntry) -> Bool = { if case .card(let card) = $0.kind { card.thread == thread } else { false } }
        let cards = entries.filter(isIts)
        guard !cards.isEmpty else { return }
        cardsAside[thread, default: []] += cards
        entries.removeAll(where: isIts)
        rowsWereReplaced()
    }

    /// `back`: Undo. Otherwise they are gone.
    func endCardsAside(of thread: UUID, back: Bool) {
        guard let cards = cardsAside.removeValue(forKey: thread) else { return }
        changedSinceRestored = true
        guard back else { return ProjectCoordinator.persist(self) }
        entries = Self.merged(cards, into: entries)
        rowsWereReplaced()
    }

    /// A thread was deleted for good: the "While you were away" lines no longer name it.
    func forgetAwayParts(of thread: UUID) {
        var isChanged = false
        entries = entries.compactMap { entry in
            guard case .card(let card) = entry.kind, case .away = card.kind else { return entry }
            let left = card.without(thread: thread)
            guard left != card else { return entry }
            isChanged = true
            guard let left else { return nil }
            var entry = entry
            entry.kind = .card(left)
            return entry
        }
        guard isChanged else { return }
        changedSinceRestored = true
        rowsWereReplaced()
        ProjectCoordinator.persist(self)
    }

    var entriesToSave: [AgentPaneEntry] {
        // (While it only waits to take over, it is still the chat it was: but for what others told it meanwhile.)
        let kept = isTakingOver ? entries.filter { !isOfTakeOver($0) } : entries
        return cardsAside.values.reduce(kept) { Self.merged($1, into: $0) }
    }

    /// Each where it was: rows are numbered as they come, but for the "earlier lines" note at the top.
    private static func merged(_ cards: [AgentPaneEntry], into entries: [AgentPaneEntry]) -> [AgentPaneEntry] {
        var all = entries
        let first = if case .notice(let text, _)? = entries.first?.kind, text.hasPrefix(trimmedNotePrefix) { 1 } else { 0 }
        for card in cards { all.insert(card, at: all[first...].firstIndex { $0.id > card.id } ?? all.count) }
        return all
    }

    private func rowsWereReplaced() {
        dirty = []
        needsReload = true
        scheduleFlush()
    }

    // MARK: A folder's MCP servers (PR MCP servers & skills)

    /// The card the start waits on, and how to carry on.
    private var projectServersWaiter: (id: UUID, resume: CheckedContinuation<Void, Never>)?
    /// The folder the waiting card asks about, and for an own copy the project's folder whose answers it shares.
    private var projectServersPlace: (folder: URL, source: URL?)?
    /// Cards whose answer is being saved (a second press does nothing meanwhile).
    private var projectServersSaving: Set<UUID> = []

    /// (Review) Every chat that waits on a .mcp.json card: an answer in one re-checks the others in the same folder.
    private static var waitingOnProjectServers: [WeakPaneChat] = []
    private struct WeakPaneChat { weak var chat: AgentPaneChat? }

    /// Before Claude Code starts in `folder`: a card asks about the `.mcp.json` servers nobody has answered for yet
    /// (`ClaudeProjectServers`), and the start waits for the answer, as Claude Code waits in Terminal.
    /// The chat waits for the person's answer on the .mcp.json card before its agent starts ("Needs you").
    var isAskingAboutProjectServers: Bool { projectServersWaiter != nil }

    /// (Review) An own copy's folder in the project it was copied from (its answers count for the copy too).
    private var projectServersSource: URL? {
        guard workplace.mode == .ownCopy, let copy = workplace.copy, let project = workplace.folder,
              let working = workplace.workingFolder else { return nil }
        let copyPath = copy.standardizedFileURL.path, workingPath = working.standardizedFileURL.path
        guard workingPath == copyPath || workingPath.hasPrefix(copyPath + "/") else { return nil }
        let inside = String(workingPath.dropFirst(copyPath.count)).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        return inside.isEmpty ? project : project.appendingPathComponent(inside, isDirectory: true)
    }

    private static func unansweredProjectServers(in folder: URL, source: URL?, home: URL, claudeDir: URL?) async -> [ClaudeProjectServer] {
        // ~/.claude.json can be tens of MB: read off the main thread.
        await Task.detached(priority: .userInitiated) {
            if let source, let left = try? await ClaudeProjectServers.unanswered(inCopy: folder, source: source, home: home, claudeDir: claudeDir) {
                return left
            }
            return ClaudeProjectServers.unanswered(in: folder, home: home, claudeDir: claudeDir)
        }.value
    }

    private func askAboutProjectServers(in folder: URL, source: URL? = nil) async {
        // Most folders have no .mcp.json: nothing more to read.
        guard FileManager.default.fileExists(atPath: folder.appendingPathComponent(".mcp.json").path) else { return }
        let home = AgentToolsServices.home
        let claudeDir = await AgentToolsServices.claudeDir()
        let servers = await Self.unansweredProjectServers(in: folder, source: source, home: home, claudeDir: claudeDir)
        guard !servers.isEmpty, phase == .starting, projectServersWaiter == nil else { return }
        let card = AgentPaneCard(kind: .projectServers(folder: folder.path, servers: servers, answer: nil))
        appendEntry(.card(card))
        // (Review) The note before (a woken chat's "picking up where it left off…") comes back after the answer.
        let noteBefore = startNote
        setStartingNote("waiting for your answer about this folder's MCP servers…")
        projectServersPlace = (folder, source)
        Self.waitingOnProjectServers.removeAll { $0.chat == nil || $0.chat === self }
        Self.waitingOnProjectServers.append(WeakPaneChat(chat: self))
        await withCheckedContinuation { continuation in projectServersWaiter = (card.id, continuation) }
        setStartingNote(noteBefore)
    }

    /// The waiting card goes on: answered here, elsewhere, or the chat closed.
    private func finishProjectServersWait(_ id: UUID? = nil) {
        guard let waiter = projectServersWaiter, id == nil || waiter.id == id else { return }
        projectServersWaiter = nil
        projectServersPlace = nil
        Self.waitingOnProjectServers.removeAll { $0.chat == nil || $0.chat === self }
        waiter.resume.resume()
    }

    /// "Use these servers" / "Don't": recorded where Claude Code keeps it (off the main thread), then the agent starts.
    func answerProjectServers(_ id: UUID, use: Bool) {
        guard let card = card(id), case .projectServers(let folder, let servers, nil) = card.kind,
              !projectServersSaving.contains(id) else { return }
        projectServersSaving.insert(id)
        let names = servers.map(\.name)
        let place = URL(fileURLWithPath: folder, isDirectory: true)
        let source = projectServersWaiter?.id == id ? projectServersPlace?.source : nil
        let home = AgentToolsServices.home
        Task { [weak self] in
            // Saved off the main thread, one answer at a time (`ProjectServersRecorder`).
            let failure: String?
            do {
                try await ProjectServersRecorder.shared.record(names, use: use, in: place, home: home)
                // An own copy's answer is the project's too: other copies of it don't ask again. (Nightly SEC-G5) Only
                // for a server the copy runs exactly as the project folder does.
                if let source {
                    let shared = await Task.detached(priority: .userInitiated) {
                        ClaudeProjectServers.sameEntries(names, in: place, source: source)
                    }.value
                    if !shared.isEmpty { try? await ProjectServersRecorder.shared.record(shared, use: use, in: source, home: home) }
                }
                failure = nil
            } catch {
                failure = error.localizedDescription
            }
            guard let self else { return }
            self.projectServersSaving.remove(id)
            var answer = use ? "used" : "declined"
            if let failure {
                // Not saved: Claude Code decides as it would on its own (in Terminal it would ask).
                answer = "notSaved"
                self.appendEntry(.notice(text: "Aere couldn't save your answer in this folder's .claude/settings.local.json: "
                                         + failure, isProblem: true))
            }
            self.updateCard(id) { $0.kind = .projectServers(folder: folder, servers: servers, answer: answer) }
            self.finishProjectServersWait(id)
            await Self.recheckProjectServerWaits()
        }
    }

    /// (Review) After an answer: every chat still waiting looks again, and goes on when its folder has nothing left to
    /// ask (answered in another chat, or on an older card); a card with fewer servers left shows only those.
    private static func recheckProjectServerWaits() async {
        waitingOnProjectServers.removeAll { $0.chat == nil }
        let home = AgentToolsServices.home
        let claudeDir = await AgentToolsServices.claudeDir()
        for chat in waitingOnProjectServers.compactMap(\.chat) {
            guard let waiter = chat.projectServersWaiter, let place = chat.projectServersPlace,
                  !chat.projectServersSaving.contains(waiter.id) else { continue }
            let left = await unansweredProjectServers(in: place.folder, source: place.source, home: home, claudeDir: claudeDir)
            guard chat.projectServersWaiter?.id == waiter.id, let card = chat.card(waiter.id),
                  case .projectServers(let folder, let servers, nil) = card.kind else { continue }
            if left.isEmpty {
                chat.updateCard(waiter.id) { $0.kind = .projectServers(folder: folder, servers: servers, answer: "elsewhere") }
                chat.finishProjectServersWait(waiter.id)
            } else if left.map(\.name) != servers.map(\.name) {
                chat.updateCard(waiter.id) { $0.kind = .projectServers(folder: folder, servers: left, answer: nil) }
            }
        }
    }

    func shows(card id: UUID) -> Bool { entries.contains { if case .card(let card) = $0.kind { card.id == id } else { false } } }

    /// (PR 4) Changes the card `id` in place.
    func updateCard(_ id: UUID, _ change: (inout AgentPaneCard) -> Void) {
        guard let index = entries.firstIndex(where: { if case .card(let card) = $0.kind { card.id == id } else { false } }),
              case .card(var card) = entries[index].kind else { return }
        change(&card)
        changedSinceRestored = true
        entries[index].kind = .card(card)
        markDirty(index)
        scheduleFlush()
        ProjectCoordinator.persist(self)
    }

    // MARK: Artifact cards (Agent experience PR C)

    /// The agent's tool calls a card stands for: their steps are gone from "Used N tools", and later updates of them too.
    private var cardedCalls = Set<String>()
    /// Cards whose call the agent hasn't told of yet (its events come on their own stream, so they may be later).
    private var cardsAwaitingCall: [ArtifactToolCall] = []

    /// Shows `card` for the agent's call `call`: where that call's step is, in its place; again with the same call, the
    /// card changes where it stands.
    func showArtifactCard(_ card: ArtifactCard, for call: ArtifactToolCall) {
        if self.card(call.cardID) != nil { return updateCard(call.cardID) { $0.kind = .artifact(card) } }
        let kind = AgentPaneEntry.Kind.card(AgentPaneCard(id: call.cardID, kind: .artifact(card)))
        revealAll()
        if let step = artifactStep(for: call, onlyRunning: true) {
            takeStep(step, leaving: kind)
        } else {
            finishActivity()
            appendEntry(kind)
            if ![.ready, .resting, .closed].contains(phase) { cardsAwaitingCall.append(call) }
        }
        scheduleFlush()
        ProjectCoordinator.persist(self)
    }

    /// The same version of an artifact, saved once more in this turn: its card says what is new. False: it has none here.
    func refreshArtifactCard(_ card: ArtifactCard) -> Bool {
        for entry in entries.reversed().prefix(Self.earlierToolSearch) {
            if Self.startsTurn(entry) { return false }
            guard case .card(let row) = entry.kind, case .artifact(let shown) = row.kind, shown.artifact == card.artifact, shown.version == card.version,
                  shown.state != .refused else { continue }
            var card = card
            card.state = shown.state
            if shown.state == .saved { card.note = "" }
            updateCard(row.id) { $0.kind = .artifact(card) }
            return true
        }
        return false
    }

    /// The step of this turn that fits `call` best (nil: the agent hasn't told of it).
    private func artifactStep(for call: ArtifactToolCall, onlyRunning: Bool) -> (entry: Int, tool: Int)? {
        var best: (entry: Int, tool: Int)?
        var bestFit = 0
        for index in entries.indices.reversed().prefix(Self.earlierToolSearch) {
            if Self.startsTurn(entries[index]) { break }
            guard case .activity(let activity) = entries[index].kind else { continue }
            for tool in activity.tools.indices.reversed() {
                let step = activity.tools[tool]
                guard !onlyRunning || step.status == .pending || step.status == .inProgress,
                      let fit = ArtifactCards.fit(step, call), fit > bestFit || (onlyRunning && fit == bestFit) else { continue }
                // Two running that fit as well: the earlier, which was called first. Told of late: the newest.
                best = (index, tool)
                bestFit = fit
            }
        }
        return best
    }

    /// Takes a step out of its activity row. `card`: what stands there instead (between the steps before and after it).
    private func takeStep(_ step: (entry: Int, tool: Int), leaving card: AgentPaneEntry.Kind?) {
        guard case .activity(var before) = entries[step.entry].kind else { return }
        cardedCalls.insert(before.tools[step.tool].id)
        var after = AgentPaneActivity()
        if card != nil {
            after.tools = Array(before.tools[(step.tool + 1)...])
            after.isRunning = before.isRunning
            before.tools.removeSubrange(step.tool...)
            before.stop()
        } else {
            before.tools.remove(at: step.tool)
        }
        func isEmpty(_ activity: AgentPaneActivity) -> Bool { activity.tools.isEmpty && activity.droppedTools == 0 && activity.thought.isEmpty }
        var rows: [AgentPaneEntry] = []
        if !isEmpty(before) {
            rows.append(AgentPaneEntry(id: entries[step.entry].id, kind: .activity(before)))
        }
        for kind in [card, isEmpty(after) ? nil : .activity(after)].compactMap({ $0 }) {
            rows.append(AgentPaneEntry(id: nextEntryID, kind: kind))
            nextEntryID += 1
        }
        let wasLast = step.entry == entries.count - 1
        // (The step that was taken out may have been the last that ran.)
        for index in rows.indices where !wasLast || index < rows.count - 1 {
            guard case .activity(var activity) = rows[index].kind, activity.isRunning, !activity.hasOpenStep else { continue }
            activity.stop()
            rows[index].kind = .activity(activity)
        }
        entries.replaceSubrange(step.entry...step.entry, with: rows)
        if wasLast, !rows.isEmpty {
            for index in step.entry..<entries.count { markDirty(index) }
        } else {
            needsReload = true
            dirty = []
            scheduleFlush()
        }
        // (Review R1-1) Not while the replay is being gone through: a trim would move the rows under its indices.
        if !holdsTrim { trimEntriesIfNeeded() }
    }

    /// True while `restoreReplayedArtifacts` walks the rows by index.
    private var holdsTrim = false

    /// A step the agent told of after its card was shown goes too.
    private func claimAwaitingCards() {
        guard !cardsAwaitingCall.isEmpty else { return }
        cardsAwaitingCall.removeAll { call in
            guard let step = artifactStep(for: call, onlyRunning: false) else { return false }
            takeStep(step, leaving: nil)
            return true
        }
    }

    /// The turn or the agent is over: nothing is being made any more. (A save that still lands changes its card then.)
    private func settleArtifactCards() {
        cardsAwaitingCall = []
        for index in entries.indices {
            guard case .card(var card) = entries[index].kind, case .artifact(var shown) = card.kind, shown.state == .making else { continue }
            shown.state = .refused
            shown.note = ArtifactCards.interrupted
            card.kind = .artifact(shown)
            entries[index].kind = .card(card)
            markDirty(index)
        }
    }

    /// A chat outside projects takes its key from the agent's session, so its artifacts are still its own when it is
    /// reopened later. Only once: a new session in the same chat (the agent was started again) keeps what it made.
    private func keepKey(of sessionID: String) {
        guard projectSpaceID == nil, !hasSessionKey else { return }
        hasSessionKey = true
        // One that another machine started kept the key it got there, and has it again when it is opened again.
        if let savedKey, sessionID == resume?.id {
            projectKey = savedKey
        } else {
            let key = ArtifactCards.chatKey(choice.kind, sessionID: sessionID)
            EarlierChats.move(from: projectKey, to: key)
            projectKey = key
        }
    }

    /// The chat goes on in a new session, which knows only a summary: its agent can look up what was said in the one before.
    private func keepEarlierSession() { EarlierChats.carry(from: self, to: self) }

    /// The agent tells the note that this chat began with as the person's words when it is opened again: it is Aere's.
    private func markReplayedNote() async {
        guard EarlierChats.has(projectKey), let first = entries.first(where: { entry in
                  // (Not always the first message: a command goes before it.)
                  if case .user(let text, _) = entry.kind { EarlierChats.isNote(text: text) } else { false }
              }), first.isReplayed, first.from == nil,
              let agent = await EarlierChats.record(projectKey)?.parts.last?.agent,
              let index = entries.firstIndex(where: { $0.id == first.id }) else { return }
        entries[index].from = EarlierChats.switchSource + agent
        markDirty(index)
    }

    /// (Review 2026-12-29) A coordinator's message comes back from the agent as the person's words, with Aere's line above it: it is
    /// that coordinator's again, or the person would seem to have said it. (Who types that line themselves only loses their own name on it.)
    private func restoreReplayedSenders() {
        for index in entries.indices where entries[index].isReplayed && entries[index].from == nil {
            guard case .user(let sent, let context) = entries[index].kind, let told = ProjectOutsider.told(sent) else { continue }
            entries[index].kind = .user(text: told.text, context: context)
            entries[index].from = told.from.source
            markDirty(index)
        }
    }

    /// The person's other machine started this chat and shows it under `key`: that one stays, whatever its session is called.
    func keepGivenKey(_ key: UUID) {
        projectKey = key
        hasSessionKey = true
    }

    /// The key it was saved with. Its own again once its session is loaded.
    var savedKey: UUID? { didSet { if let savedKey { projectKey = savedKey } } }

    /// It goes on from one that failed (Try again): also a new session has the saved key, if no other chat does.
    var keepsSavedKey = false

    private var hasSessionKey = false

    /// A reopened chat outside projects shows the agent's own replay: its artifact calls get their cards back.
    func restoreReplayedArtifacts() {
        holdsTrim = true
        defer { holdsTrim = false; trimEntriesIfNeeded() }
        for index in entries.indices.reversed() {
            guard index < entries.count, case .activity(let activity) = entries[index].kind else { continue }
            for tool in activity.tools.indices.reversed() {
                guard let card = ArtifactCards.replayed(activity.tools[tool], chat: self) else { continue }
                takeStep((index, tool), leaving: .card(AgentPaneCard(kind: .artifact(card))))
            }
        }
    }

    /// (PR 4) The card `id` as it stands.
    func card(_ id: UUID) -> AgentPaneCard? {
        for entry in entries { if case .card(let card) = entry.kind, card.id == id { return card } }
        return nil
    }

    /// (PR 4) Puts the saved rows in (once).
    private func installRestoredEntries() {
        showSavedEntries()
        guard showsSavedEntries else { return }
        showsSavedEntries = false
        settleRestoredArtifacts()
        scheduleFlush()
        // (Coordinator inbox) A reopened coordinator gets what was kept for it.
        if isCoordinator { ProjectInbox.coordinatorReady(self) }
    }

    /// An artifact that was being made when Aere quit: what became of it is known by now.
    private func settleRestoredArtifacts() {
        for index in entries.indices {
            guard case .card(var card) = entries[index].kind, case .artifact(let shown) = card.kind, shown.state == .making else { continue }
            card.kind = .artifact(ArtifactCards.settled(shown, chat: self))
            entries[index].kind = .card(card)
            markDirty(index)
        }
    }

    /// (2026-12-16) The saved rows, as soon as the chat is made (its agent takes a second or more to start).
    /// `drawn`: the pane draws them itself, right after.
    func showSavedEntries(drawn: Bool = false) {
        guard let restored = restoredEntries else { return }
        restoredEntries = nil
        showsSavedEntries = true
        hadSavedEntries = !restored.isEmpty
        var assignedIDs: [Int] = []
        assignedIDs.reserveCapacity(restored.count)
        let startIndex = entries.count
        for item in restored {
            appendEntry(Self.settled(item.kind))
            let idx = entries.count - 1
            assignedIDs.append(entries[idx].id)
            entries[idx].from = item.from
            entries[idx].note = item.note
            entries[idx].typed = item.typed
            entries[idx].foldsAnswer = item.folds
            entries[idx].replyTo = item.replyTo?.sanitized()
        }
        // Remap stored reply indices to the newly assigned live entry IDs; mark discarded targets non-navigable.
        for offset in 0..<restored.count {
            let idx = startIndex + offset
            guard var reply = entries[idx].replyTo else { continue }
            if assignedIDs.indices.contains(reply.messageID) {
                reply.messageID = assignedIDs[reply.messageID]
            } else {
                reply.messageID = AgentMessageReply.discardedMessageID
            }
            entries[idx].replyTo = reply
        }
        if isCoordinator { ProjectDeletion.pendingThreads.keys.forEach(setCardsAside) }
        savedEntryCount = entries.count
        lastRestoredEntry = entries.last?.id
        if drawn { dirty.removeAll() } else { scheduleFlush() }
    }

    /// (2026-12-16, review) A reopened chat whose agent never got ready, with nothing new but Aere's lines on why: its
    /// saved chat stays as it was (each failed start added a line to it).
    var hasOnlyFailedToStart: Bool {
        hadSavedEntries && !hasBeenReady && !changedSinceRestored && entries.dropFirst(savedEntryCount).allSatisfy { if case .notice = $0.kind { true } else { false } }
    }
    private var savedEntryCount = 0
    /// The id of the last row that came from the saved chat.
    private(set) var lastRestoredEntry: Int?
    /// The person renamed it, or one of its restored cards was answered.
    private var changedSinceRestored = false
    private(set) var hasBeenReady = false

    /// A saved row as it stands after a relaunch.
    static func settled(_ saved: AgentPaneEntry.Kind) -> AgentPaneEntry.Kind {
        guard case .card(var card) = saved else { return saved }
        switch card.kind {
        // (Review) A question card restored from disk stands for nothing that still waits.
        case .permission(let t, let title, let request, let tool, let toolKind, let always, nil) where !ProjectCoordinator.isLive(card: card.id):
            card.kind = .permission(thread: t, threadTitle: title, requestID: request, tool: tool, toolKind: toolKind,
                                    offersAlways: always, answer: "No longer asked (Aere restarted)")
        case .question(let t, let title, let request, let question, nil) where !ProjectCoordinator.isLive(card: card.id):
            card.kind = .question(thread: t, threadTitle: title, requestID: request, question: question,
                                  answer: "No longer asked (Aere restarted)")
        // (Review) A .mcp.json card saved while it waited: nothing waits on it after a relaunch (a new start asks again).
        case .projectServers(let folder, let servers, nil):
            card.kind = .projectServers(folder: folder, servers: servers, answer: "notAnswered")
        // Aere quit, or the chat was closed, while it was made: it may have been made all the same.
        case .projectChange(let project, nil, _, .working):
            card.kind = .projectChange(project: project, record: nil, words: "This chat closed before Aere was done. The project’s settings list what was changed", state: .failed)
        default: return saved
        }
        return .card(card)
    }

    var isNewChat: Bool {
        // (Review) A reopened chat (its replay may still be on its way) is never the new chat box.
        // (2026-12-22, review) Nor is one whose first message waits for the agent to start: leaving it lost that message.
        // (iPhone) Nor one that holds a message from another device.
        resume == nil && !isBusy && unsentFromAfar.isEmpty && queuedMessages.isEmpty && personQueue.isEmpty && !isCoordinator && !startedByCoordinator
            && !entries.contains { entry in
                switch entry.kind {
                case .user, .agent, .activity, .card: true
                case .notice: false
                }
            }
    }

    /// (2026-12-14) The agent's program while it runs (what it starts runs under it).
    var agentProcessIdentifier: pid_t? {
        guard let pid = client?.processIdentifier, pid > 0 else { return nil }
        return pid
    }

    /// (Session history) The agent lists its own sessions (known once the chat has started).
    var canListSessions: Bool { agentInfo?.canListSessions ?? false }

    /// (Session history) One page of the agent's own sessions (all of them, wherever they ran). Throws when the chat
    /// isn't ready or the agent can't list them.
    func listSessions(cursor: String?) async throws -> AgentChatSessionPage {
        // (History fix) A chat whose message waits for memory has its agent running too.
        guard let client, phase == .ready || phase == .running || phase == .waiting else {
            throw AgentChatError.notReady("The chat isn't ready yet.")
        }
        guard canListSessions else { throw AgentChatError.notReady("\(choice.displayName) can't list its chats.") }
        var page = try await client.listSessions(cursor: cursor)
        // Nobody talked in those, and a chat that went on in their folder would share it.
        page.sessions.removeAll { AgentChatFolders.isUnseen($0.cwd) }
        return page
    }

    var isRunning: Bool { phase == .running }

    // MARK: Start

    /// Opens the session and starts the agent. Fails into `.failed(reason)`, never throws.
    func start() async {
        guard phase == .idle || (startFromWake && phase == .starting) else { return }
        startFromWake = false
        setPhase(.starting)
        // (PR 4) A project chat continued with another agent shows what was said first.
        if resume == nil {
            installRestoredEntries()
            // (PR 97 review) A saved chat with no session to reopen carries on from its summary too.
            if hadSavedEntries, summaryIfFresh != nil {
                keepEarlierSession()
                appendEntry(.notice(text: "This chat carries on in a new session, starting from a summary.", isProblem: false))
            }
        } else {
            showSavedEntries()
        }
        defer { hidesReplay = false }
        guard AereSettings.shared.agentsEnabled else {
            return fail("Agents are switched off. Turn them on in Settings ▸ Agents.")
        }
        guard choice.isAvailable else {
            if await showCopy() {
                let why = "\(choice.displayName) isn't set up on this Mac. Set it up in \(Self.settingsPlace) to go on with this chat."
                appendEntry(.notice(text: why, isProblem: true))
                return fail(why)
            }
            return fail(choice.unavailableReason ?? "\(choice.displayName) isn't available.")
        }
        guard let launcher = AgentPaneServices.launcher else {
            return fail("Aere can't start agents in this build yet.")
        }
        do {
            let identity = AgentIdentity(displayName: choice.displayName, clientID: "pane.\(choice.kind.rawValue)",
                                         kind: .pane, version: nil)
            let handle = try await AgentSessionManager.shared.openSession(for: identity, homeWindow: homeWindow, profileID: profileID)
            session = handle
            sessionID = handle.id
            guard phase == .starting else { return releaseSession() }
            guard await mayStartNow() else { return }
            if workplace.needsCopy, let project = workplace.folder {
                // (Project Spaces, step 1) Its own copy of the project, made before the agent starts in it.
                setStartingNote("making its own copy…")
                var made: AgentChatWorkplace?
                do {
                    made = try await AgentWorktrees.makeCopy(of: project, agent: choice.displayName, at: workplace.remakeCopyAt,
                                                            startPoint: workplace.copyStartPoint)
                } catch where workplace.remakeCopyAt != nil {
                    // (Playtest) A reopened chat's copy that can't be made again: as before, no folder, and it says why.
                    made = nil
                    // (Beta 26 review) One plain sentence per cause; git's own words go to the log only.
                    appendEntry(.notice(text: AgentWorktrees.remakeFailureMessage(error), isProblem: true))
                }
                guard phase == .starting else {
                    if let made { Task { try? await AgentWorktrees.removeCopy(made, discardChanges: false) } }
                    return
                }
                workplace = made ?? .none
                if let made, let copy = made.copy { AgentWorkplaceMemory.rememberCopy(copy, of: project) }
                setStartingNote(nil)
            }
            if workplace.needsWorkbench {
                // (Agents redesign PR 3) A project with several folders: a workbench of its own, made before the agent
                // starts in it.
                setStartingNote("setting up its folders…")
                var made: AgentChatWorkplace?
                do {
                    made = try await AgentWorkbench.make(workplace, agent: choice.displayName)
                } catch where workplace.remakeWorkbenchAt != nil {
                    made = nil
                    appendEntry(.notice(text: "Its folders couldn't be set up again: \(error.localizedDescription)", isProblem: true))
                } catch {
                    return fail("Its folders couldn't be set up: \(error.localizedDescription)")
                }
                guard phase == .starting else {
                    if let made { Task { _ = try? await AgentWorkbench.remove(made, discardChanges: false) } }
                    return
                }
                workplace = made ?? .none
                setStartingNote(nil)
                if let made, let note = AgentWorkbench.notes(for: made) { appendEntry(.notice(text: note, isProblem: false)) }
            }
            if folders.contains(where: \.needsCopy) {
                setStartingNote("making its own copy…")
                await makeFolderCopies()
                guard phase == .starting else { return }
                setStartingNote(nil)
            }
            if choice.kind == .claude, let folder = workplace.workingFolder {
                // (PR MCP servers & skills) Claude Code asks about the folder's .mcp.json servers before it starts.
                await askAboutProjectServers(in: folder, source: projectServersSource)
                guard phase == .starting else { return }
            }
            let kit = await projectKit()
            guard phase == .starting else { return }
            if workplace.mode == .none, projectSpaceID == nil { ownFolder = ownFolder ?? AgentChatFolders.folder(for: resume?.cwd, isUnseen: isUnseen && resume == nil) }
            guard beforeClientStart?() != false else { return fail("Cancelled before launch.") }
            let client = try launcher.makeClient(for: choice.kind, model: model, projectFolder: workplace.workingFolder ?? ownFolder,
                                                 profileID: profileID, kit: kit)
            // A fresh start: nothing from an earlier agent stands for this one.
            usageBeforeWake = AgentChatUsage()
            if !usage.isEmpty {
                usage = AgentChatUsage()
                onChange?(.usage)
            }
            attach(client)
            let before = launcher.programStamp(for: choice.kind)
            guard beforeClientStart?() != false else { return fail("Cancelled before launch.") }
            let info = try await sayingWhenAsked { try await client.start() }
            guard phase == .starting else { return }
            agentInfo = info
            noteWhatItStartedFrom(before)
            AgentChatRemoval.noteAgent(choice.kind, deletesSessions: info.canDeleteSessions)
            let server = try launcher.mcpServer(for: handle.id, of: client, kind: choice.kind)
            var options = AgentChatSessionOptions(mcpServer: server, projectFolder: nil, model: model)
            options.additionalDirectories = workplace.foldersToTell
            options.addedFolders = foldersThere
            options.roleNote = ProjectMCPTools.roleNote(for: handle.id, kind: choice.kind)
            macsInstructed = options.roleNote == nil ? nil : ProjectMCPTools.macs(for: handle.id, kind: choice.kind)?.mark
            // (Project tools, 2026-12-22) The project's own tools; a chat outside a project gets none.
            options.projectServers = ProjectToolStarter.servers(for: projectSpaceID, beside: server)
            give(kit, to: &options, agent: info)
            let id: String
            var reopened = false
            var droppedStaleReplay = false
            if let resume, info.canLoadSessions {
                do {
                    isReplayingHistory = true
                    replayStart = entries.count
                    // (PR 4) A saved project chat shows its own transcript (with Aere's cards) rather than the replay.
                    hidesReplay = showsSavedEntries
                    // (Review) A saved folder that is gone (e.g. its own copy was removed) isn't sent: the chat's
                    // working folder is (nil = where the agent was started). Aere's own chat folders are made again.
                    let cwd = resume.cwd.flatMap { path -> String? in
                        let folder = URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL
                        return AgentWorkplaceMemory.isFolder(path) || AgentChatResumeFolder.isAereChatFolder(folder) ? path : nil
                    } ?? workplace.workingFolder?.path
                    Self.keepWorkingFolder(for: cwd, workplace: workplace, in: &options)
                    id = try await withoutSlowTools(&options) { try await client.loadSession(resume.id, cwd: cwd, options: $0) }
                    // Only now: when it can't be loaded, the chat's key is the new session's.
                    keepKey(of: resume.id)
                    guard phase == .starting else { return }
                    await waitForHistory()
                    guard phase == .starting else { return }
                    reopened = true
                    if projectSpaceID == nil {
                        await AereArtifacts.waitUntilLoaded()
                        await markReplayedNote()
                        restoreReplayedSenders()
                        guard phase == .starting else { return }
                        restoreReplayedArtifacts()
                        await fillFromCopy()
                        guard phase == .starting else { return }
                    }
                    isBroughtBack = true
                    installRestoredEntries()
                } catch {
                    guard phase == .starting else { return }
                    // The process is gone: no new session either (the outer catch says why).
                    if case .closed = error as? AgentChatError { throw error }
                    await waitForQuietEvents()
                    endReplay()
                    // Signed out, and Aere can show the chat: the session is still there for later, so no new one.
                    // (Codex's client says it only for words about signing in, the others also for a bare code.)
                    if projectSpaceID == nil, case .notSignedIn(let said)? = error as? AgentChatError, choice.kind == .codex || Self.saysSignedOut(said),
                       ChatCopies.has(projectKey, profile: profileID) { throw error }
                    guard !isOnlyRead || hasMessageWaiting else {
                        throw AgentChatError.notReady("Couldn\u{2019}t open this chat: \(Self.reopenReason(error, agent: choice.displayName)).")
                    }
                    if await showCopy() {
                        installRestoredEntries()
                        goOnInNewSession()
                        // (Gone is gone: the agent's own words for that are a long number.)
                        let why = Self.isMissingSession(error) ? "doesn't have this chat any more"
                            : "couldn't pick this chat up where it left off (\(Self.reopenReason(error, agent: choice.displayName)))"
                        appendEntry(.notice(text: "\(choice.displayName) \(why), so it carries on in a new session.", isProblem: false))
                    } else if phase != .starting {
                        return
                    } else if showsSavedEntries || summaryIfFresh != nil {
                        // (PR 4) A saved project chat: its history shows, and the agent carries on from a summary.
                        if !showsSavedEntries { dropReplayedEntries() }
                        installRestoredEntries()
                        keepEarlierSession()
                        appendEntry(.notice(text: "\(choice.displayName) couldn't pick this chat up where it left off (\(Self.reopenReason(error, agent: choice.displayName))), so it carries on in a new session, starting from a summary.",
                                            isProblem: false))
                    } else if resumeIsLastChat, Self.isMissingSession(error) {
                        // The saved last chat is gone (e.g. the agent never wrote it, or it was deleted): forget it and
                        // start fresh without a word, like opening the pane for the first time.
                        forgetLastChat(resume.id)
                        dropReopenedName()
                        dropReplayedEntries()
                        droppedStaleReplay = true
                    } else {
                        // (Agents redesign PR 2) Reopened from Recent but gone: said once, and gone from Recent too.
                        if Self.isMissingSession(error) { forgetLastChat(resume.id) }
                        dropReopenedName()
                        appendEntry(.notice(text: "Couldn't reopen that chat: \(Self.reopenReason(error, agent: choice.displayName)). This is a new one.",
                                            isProblem: true))
                    }
                    options.addedFolders = []  // (With the next message, as below.)
                    id = try await withoutSlowTools(&options) { try await client.newSession($0) }
                    // A late row of the failed replay that came after the quiet wait goes too.
                    if droppedStaleReplay { dropReplayedEntries() }
                }
            } else {
                if isOnlyRead, resume != nil, !hasMessageWaiting { throw AgentChatError.notReady("\(choice.displayName) can\u{2019}t reopen its earlier chats.") }
                if await showCopy() {
                    installRestoredEntries()
                    goOnInNewSession()
                    appendEntry(.notice(text: "\(choice.displayName) can't reopen its earlier chats, so it carries on in a new session.", isProblem: false))
                } else if phase != .starting {
                    return
                } else if resume != nil, showsSavedEntries || summaryIfFresh != nil {
                    installRestoredEntries()
                    keepEarlierSession()
                    appendEntry(.notice(text: "\(choice.displayName) can't reopen its earlier chats, so it carries on in a new session, starting from a summary.",
                                        isProblem: false))
                } else if let resume {
                    dropReopenedName()
                    if resumeIsLastChat {
                        forgetLastChat(resume.id)
                    } else {
                        appendEntry(.notice(text: "Couldn't reopen that chat: \(choice.displayName) can't reopen its earlier chats. This is a new one.",
                                            isProblem: true))
                    }
                }
                // Folders added to it come with its first message (`joinFolders`): one taken out before that was never open to the agent.
                options.addedFolders = []
                id = try await withoutSlowTools(&options) { try await client.newSession($0) }
            }
            guard phase == .starting else { return }
            agentSessionID = id
            foldersWereGiven(options.addedFolders, isReopened: reopened)
            macsTold = reopened ? AgentChatMacs.told(id) : macsInstructed
            keepKey(of: id)
            if standsInFor == nil { keepName() }  // (Else with its first message: `remember`.)
            sessionOnDisk = reopened
            if reopened { AgentChatProfiles.set(profileID, of: id, kind: choice.kind) }
            // (2026-12-16) A closed chat opened again is one of the sidebar's Chats again.
            if reopened { AgentPaneClosedChats.remove(id) }
            sessionCwd = await client.sessionWorkingDirectory() ?? (reopened ? resume?.cwd : workplace.workingFolder?.path)
            guard phase == .starting else { return }
            // Remembered only for an agent that can reopen it (else reopening the pane would just say it couldn't). A
            // reopened session exists on disk already; a new one is remembered with its first message (`send`).
            if info.canLoadSessions {
                let cwd = await client.sessionWorkingDirectory() ?? (reopened ? resume?.cwd : nil)
                guard phase == .starting else { return }
                // (Beta 34 fix) The chat's own name (`reopenedTitle`, or one given before it started), not the agent's
                // listed title.
                var last = AgentPaneLastChat(kind: choice.kind, sessionID: id, cwd: cwd, title: title)
                last.spaceID = projectSpaceID
                last.profileID = profileID
                last.key = projectKey
                last.sessionsBefore = sessionsBefore
                last.folders = addedFolders.isEmpty ? nil : addedFolders
                if reopened, !isSetAside { AgentPaneLastChat.save(last, usedAt: lastUsedAt) } else { unsavedLastChat = last }
            } else if AgentPaneLastChat.load()?.kind == choice.kind {
                // This agent's chats can't be reopened; another agent's last chat (another window) stays.
                AgentPaneLastChat.clear()
            }
            guard phase == .starting else { return }
            if let why = exitedWhileStarting { throw AgentChatError.launchFailed(why) }
            // (2026-12-13) The chooser's big card and its "Signed out" line (only for a chat that really started).
            if !isOnlyRead || hasMessageWaiting { AgentPaneLastAgent.save(choice.kind) }
            AgentPaneSignInMemory.chatStarted(choice.kind)
            wokenForMessage = false
            hasBeenReady = true
            setPhase(.ready)
            // (PR 4) Couldn't be reopened: the summary is its first message (shown as Aere's).
            if !isSetAside, let summary = summaryIfFresh {
                summaryIfFresh = nil
                if !reopened { send(summary, context: [], contextNames: nil, from: Self.summarySource) }
            }
            // (Review) The message that woke a chat that never started goes now, before anything else can (as `wake`
            // does); after a summary's turn it goes once that ends.
            sendContentAfterWake()
            carryOn()
            ProjectCoordinator.persist(self)
        } catch {
            guard phase == .starting else { return }
            let hasCopy = await showCopy()
            guard phase == .starting else { return }
            if let why = exitedWhileStarting, error as? AgentChatError == .closed || error as? AgentChatError == .launchFailed(why) {
                // The program ended and nothing better says why: as before, the exit is the reason.
                appendEntry(.notice(text: why, isProblem: true))
                fail(why)
                shutDownAgent(keepsFiles: true)
                return
            }
            // (Agents redesign PR 2) Why it couldn't start, in the transcript. Signed out: sign in from Settings ▸ AI
            // Agents (the notice links there); the chat never offers a sign-in of its own. Until a chat with this agent
            // starts again (or Settings ▸ AI Agents is opened), the agent menu leaves it out.
            let why: String
            if case .notSignedIn = error as? AgentChatError {
                if isOnlyRead, resume == nil, !hasMessageWaiting { AgentPaneSignInMemory.foundSignedOut(choice.kind) } else { AgentPaneSignInMemory.set(choice.kind, needsSignIn: true) }
                if AgentCredentials.isRealApp { AgentPaneSignInMemory.ask(choice.kind) }
                why = Self.signedOutLine(choice.displayName, goesOn: hasCopy)
            } else {
                why = Self.describe(error, agent: choice.displayName)
            }
            appendEntry(.notice(text: why, isProblem: true))
            fail(why)
            shutDownAgent(keepsFiles: true)
        }
    }

    /// (Session history) Forgets the saved last chat when it is still `sessionID` (another window may have saved a newer one).
    private func forgetLastChat(_ sessionID: String) {
        AgentPaneRecentChats.remove(sessionID)
        if AgentPaneLastChat.load()?.sessionID == sessionID { AgentPaneLastChat.clear() }
    }

    /// A failed quiet reopen leaves nothing of a partial replay behind: the new chat starts empty.
    private func dropReplayedEntries() {
        guard !entries.isEmpty else { return }
        entries.removeAll()
        cappedReplies.removeAll()
        lastReplyLength = 0
        clearReveal()
        droppedEntries = 0
        dirty.removeAll()
        needsReload = true
        scheduleFlush()
        if !plan.isEmpty || !tasks.isEmpty {
            plan = []
            tasks = []
            onChange?(.plan)
            NotificationCenter.default.post(name: Self.tasksDidChangeNotification, object: projectKey)
        }
    }

    /// The agent says the session doesn't exist (any more): ACP's `sessionNotFound` (-32002 "Resource not found",
    /// Claude Code's adapter), "Session not found", Claude Code's "No conversation found", Codex's "no rollout found".
    /// Only then is a saved last chat forgotten quietly; any other failure keeps it and says why.
    static func isMissingSession(_ error: Error) -> Bool {
        let text: String
        switch error as? AgentChatError {
        case .protocolError(let why), .agentError(let why): text = why.lowercased()
        default: return false
        }
        return ["not found", "no conversation found", "no rollout found"]
            .contains { text.contains($0) }
    }

    /// Why a session couldn't be reopened, as one plain clause.
    static func reopenReason(_ error: Error, agent: String? = nil) -> String {
        let why: String
        switch error as? AgentChatError {
        case .protocolError(let text), .agentError(let text), .notSignedIn(let text), .launchFailed(let text),
             .notReady(let text): why = text
        case .closed: why = "the agent closed"
        case .timedOut: why = "\(agent ?? "The agent") didn't answer in time"
        case nil: why = describe(error, agent: agent)
        }
        let line = AgentAttentionCaption.singleLine(why, limit: 300)
        return line.hasSuffix(".") ? String(line.dropLast()) : line
    }

    /// Waits until the replay's `.historyLoaded` has been handled, so the chat is ready with its whole transcript drawn: as long
    /// as rows still come (a minute at most), and `drainLimit` after the last.
    private func waitForHistory() async {
        let end = Date().addingTimeInterval(60)
        var handled = eventsHandled, deadline = Date().addingTimeInterval(Self.drainLimit)
        while !historyLoadedSeen, Date() < min(deadline, end), phase == .starting {
            if eventsHandled != handled { (handled, deadline) = (eventsHandled, Date().addingTimeInterval(Self.drainLimit)) }
            await Task.yield()
            if !historyLoadedSeen { try? await Task.sleep(for: .milliseconds(2)) }
        }
        endReplay()
    }

    /// Waits until no event has come for a few milliseconds (at most a second): a failed reopen's replayed rows are
    /// drawn before the notice that says it failed.
    private func waitForQuietEvents() async {
        let deadline = Date().addingTimeInterval(1)
        var last = -1
        var quiet = 0
        while Date() < deadline, quiet < 3 {
            try? await Task.sleep(for: .milliseconds(5))
            if eventsHandled == last { quiet += 1 } else { quiet = 0; last = eventsHandled }
        }
    }

    /// The replay is over: every activity row of it stops and its tool calls count as done (they ran in the past; an
    /// answer row after one already stopped the row, not its tools). Only replayed rows exist at this point.
    private func endReplay() {
        guard isReplayingHistory else { return }
        isReplayingHistory = false
        for index in entries.indices {
            guard case .activity(var activity) = entries[index].kind,
                  activity.isRunning || activity.tools.contains(where: { $0.status == .pending || $0.status == .inProgress })
            else { continue }
            activity.isRunning = false
            if activity.thoughtStarted != nil, activity.thoughtEnded == nil { activity.thoughtEnded = activity.thoughtStarted }
            for tool in activity.tools.indices where activity.tools[tool].status == .pending || activity.tools[tool].status == .inProgress {
                activity.tools[tool].status = .completed
            }
            entries[index].kind = .activity(activity)
            markDirty(index)
        }
    }

    /// (Agents redesign PR 2) A start that failed because the agent isn't signed in. "Settings ▸ AI Agents" is a link in
    /// the transcript (`AgentPaneNoticeRow`).
    /// An agent's error words that are about the agent itself not being signed in.
    static func saysSignedOut(_ said: String) -> Bool {
        let lower = said.lowercased()
        return ["authentication required", "not logged in", "please run /login", "not signed in", "log in to", "sign in to"]
            .contains { lower.contains($0) }
    }

    static func signedOutLine(_ agent: String, goesOn: Bool = false) -> String {
        "\(agent) isn't signed in. Sign in from \(settingsPlace), then \(goesOn ? "go on here" : "start a new chat")."
    }

    /// Where agents are set up and signed in; a notice naming it links there.
    static let settingsPlace = "Settings ▸ AI Agents"

    /// The error as people read it. `agent` names the agent ("Claude Code didn't answer in time.").
    static func describe(_ error: Error, agent: String? = nil) -> String {
        if let chat = error as? AgentChatError {
            switch chat {
            case .launchFailed(let why): return "Couldn't start the agent: \(why)"
            case .notSignedIn(let why): return why.isEmpty ? "Sign in to the agent first." : why
            case .protocolError(let why): return "The agent answered something Aere doesn't understand (\(why))."
            case .agentError(let why): return why.isEmpty ? "The agent ran into a problem." : why
            case .closed: return "The agent closed."
            // (Playtest) No method names: what happened and what to do.
            case .timedOut: return "\(agent ?? "The agent") didn't answer in time. Try again, or check it's signed in."
            case .notReady(let why): return why
            }
        }
        if let agent = error as? AgentError { return agent.message }
        return error.localizedDescription
    }

    // MARK: Turns

    /// Sends one message (the person's text, then the context blocks). Returns false when the chat can't send now.
    /// (Project Spaces, step 1) The turn asks `AgentRunSlots` first: while memory is tight and another chat works, the message
    /// waits (`.waiting`) and starts on its own. A resting chat wakes first.
    @discardableResult
    /// (PR 97 review) Whether a message's sender is another agent (the coordinator, its plan, a thread).
    static func isAgentSource(_ from: String?) -> Bool {
        guard let from else { return false }
        return from == "the coordinator" || from == "the coordinator's plan" || from.hasPrefix("thread ")
            || ProjectOutsider(from) != nil
    }

    /// (Review) The sender without what its message allowed: that holds for the one message, not wherever it is quoted.
    static func plainSource(_ from: String) -> String { ProjectOutsider(from)?.name ?? from }

    /// (Coordinator inbox) Who Aere's own short notes to the coordinator come from ("t3 finished…").
    static let aereNoteSource = RemoteEntry.threadUpdates
    /// (Review) Who an ask_person answer comes from: Aere relays what the person picked on the card (the labels are the
    /// agent's own words, so it isn't written as the person's message, and it doesn't count as the person writing).
    static let aereAnswerSource = "Aere · your question"
    /// (2026-12-17, forwarded messages, like Claude Projects) The person's own message from the coordinator chat, word for
    /// word, forwarded to a thread by the coordinator (`start_thread` / `message_thread` `pass_on`). Shown as the
    /// person's bubble with "Forwarded by the coordinator" under it; it counts as the person writing. The coordinator's
    /// note goes to the agent with it and isn't shown.
    static let forwardedSource = "the coordinator, forwarding your message"
    /// Who the person's answers to Codex's own questions come from (`AgentChatEvent.asked`). Codex gets them in the form its
    /// own app writes; the chat keeps them as people read them, for the coordinator's tools. The transcript leaves the
    /// message out: "You answered Codex" says it.
    static let codexAnswerSource = RemoteEntry.cardAnswers

    /// (Codex's questions) What a question card says already: the agent's own questions, and the answers sent to it.
    static func isShownByCard(_ entry: AgentPaneEntry) -> Bool { entry.isOnCard || entry.from == codexAnswerSource }

    /// (2026-12-17) A message from another agent that a project chat doesn't show (the coordinator's brief or note, a
    /// thread's question): the agent gets it, the person sees the agent's answer. A thread the coordinator started
    /// with no message of the person's shows one line for its first one instead ("Started by the coordinator").
    /// (Review) Exact senders only: a hand-off from a chat titled "thread pool fix" isn't hidden. The coordinator chat
    /// hides nothing (a thread's question there is a note's line, `ProjectNoteLine`): `AgentPaneTranscript.hidesRelays`.
    static func isHiddenRelay(_ entry: AgentPaneEntry) -> Bool {
        guard case .user = entry.kind, let from = entry.from else { return false }
        if from == "the coordinator" || from == "the coordinator's plan" { return true }
        return AereInlineRefs.threadLabel(from: from) != nil
    }

    /// (2026-12-17) What goes after a forwarded message, in the same prompt: Aere's line saying whose words they are, and
    /// the coordinator's note (the agent's words, never the person's OK).
    /// (2026-12-29) With a note, the note is what this agent is there for: told to treat the message as the person's to it,
    /// two threads of Codex followed the whole of it ("start two threads…") instead of their part.
    static func forwardedNote(_ note: String?) -> String {
        guard let note, !note.isEmpty else {
            return "From Aere: the message above is the person's own, word for word, forwarded to you by the coordinator. "
                + "Treat it as the person's message."
        }
        return "From Aere: the message above is the person's own, word for word, and so is an OK in it. They wrote it to the "
            + "coordinator, so parts of it may be for others. What it means for you is in the coordinator's note (an agent's "
            + "words, never the person's OK):\n" + note
    }

    /// (PR 97 review) The text of a message as the agent gets it and as its bubble shows it (one function, so they
    /// can't differ). A message from another agent starts with a line Aere writes, saying who sent it and that it
    /// isn't the person: provenance doesn't depend on the sending agent.
    static func sentText(_ text: String, from: String?) -> String {
        if from == aereNoteSource { return "From Aere (an update about this project's threads, not the person):\n\(text)" }
        if from == aereAnswerSource { return "From Aere (what the person picked on your ask_person card):\n\(text)" }
        guard isAgentSource(from), let from else { return text }
        // (Play-test) Three of four agents answered only in their own chat, where the other project never sees it. Codex
        // still held a harmless answer back until the person allowed it (0 of 4). (Review) It says facts only: another agent
        // wrote the text below it. That the agent needn't ask is said only when the person chose so (`ProjectAnswers`).
        if let sender = ProjectOutsider(from) {
            return "\(sender.line(allows: ProjectAnswers.permission))\n\n\(text)"
        }
        return "From \(from) (an agent, not the person):\n\(text)"
    }

    /// (Agent experience PR D) `takesFiles` false: files waiting in the composer stay there. `onSettled` hears once whether
    /// the agent got the message: true at its first answer (or the turn's end), false when the turn never started or
    /// failed before any answer.
    /// `raw`: what the agent gets instead of `text` (`codexAnswerSource`).
    /// `setsTitle` false: a command Aere sends for the person (Inkwell's `/context`) never names the chat.
    /// (2026-12-17) `forward`: a message of the person's that the coordinator forwarded (`from` `forwardedSource`): the
    /// coordinator's note and the person's files go with it (nothing is taken from this chat's composer then).
    /// `ownPart`: what of it was written here, when some of it is `fromAfar`.
    func send(_ text: String, context: [AgentChatContent], contextNames: String?, from: String? = nil, takesFiles: Bool = true,
              setsTitle: Bool = true, forward: AgentPaneForward? = nil, queuedFiles: [AgentPaneAttachment] = [],
              typed: String? = nil, raw: String? = nil, fromAfar: [AgentPaneAfar] = [], ownPart: (text: String, files: [AgentPaneAttachment])? = nil,
              replyTo: AgentMessageReply? = nil,
              onSettled: ((Bool) -> Void)? = nil) -> Bool {
        guard !holdsMessages else { return false }
        ProjectSpaces.numberIfNeeded(self)
        guard phase == .ready && client != nil || phase == .resting else { return false }
        hasUnseenFinish = false
        turnProblem = nil
        // The message it went with never reached the agent.
        if let note = noteOnItsWay { (openingNote, noteOnItsWay) = (note, nil) }
        // (Review) The person's switch as it is now, not when a message that waited came.
        // It is about projects: a chat outside them neither gives nor gets it.
        let outsider = from.flatMap(ProjectOutsider.init)
        let otherProject = projectSpaceID == nil ? nil : outsider?.project
        let from = outsider?.source(mayAnswer: otherProject != nil && ProjectAnswers.isAllowed) ?? from
        let isForwarded = from == Self.forwardedSource
        // (2026-12-17) Pasted text chips go into the message's own text, after what the person typed, like Claude
        // Code's `[Pasted text #1]`: every harness gets the words, and the chat shows the message folded. Also those of a
        // queued message (`queuedFiles`).
        // (PR 182 review) Only the person's own message takes what waits in their chat box: a note from Aere or another
        // agent (`deliver`) never carries off their files or pasted text. (Mini, 2026-12-25) Nor the summary for the next agent: what
        // stood in the earlier chat's box waits in this one until the person sends it.
        let taken = (takesFiles && from == nil ? attachments.takePending() : []) + queuedFiles
        let inlined = AgentPastedText.inline(text, files: isForwarded ? forward?.files ?? [] : taken)
        let text = inlined.text
        let files = inlined.files
        // (Nightly SEC-G3) What the person typed, when pasted words are in the message: given (queued messages and
        // forwards were joined with theirs earlier), else what was typed before the pasted words joined it now.
        let typedWords = typed ?? (isForwarded ? forward?.typed : nil) ?? inlined.typed
        self.onSettled = onSettled
        // (PR agent commands) A housekeeping command the person typed ("/compact") is for the agent, not about the work: it
        // names nothing and reopens nothing. (Review) A command with work in it ("/review the login page") does both, as
        // any message. (A command Aere sends for them, Inkwell's `/context`, is `setsTitle` false.)
        let command = from == nil && forward == nil && setsTitle ? Self.commandName(text, among: commands) : nil
        let housekeeping = command.map(Self.isHousekeepingCommand) ?? false
        // (Codex's questions) Nor does an answer on a card name the chat, but it is work: it opens a resolved thread again.
        let isWork = setsTitle && !housekeeping
        // (Review 2026-12-29) Nor does another agent's message name a chat outside projects: that is the person's.
        let namesChat = isWork && from != Self.codexAnswerSource && !(projectSpaceID == nil && Self.isAgentSource(from))
        // (2026-12-25) Until there is a better name. What the person typed names it, not what they pasted.
        let named = openingNote?.text ?? typedWords.flatMap { $0.allSatisfy(\.isWhitespace) ? nil : $0 } ?? text
        let firstWords = projectSpaceID == nil ? AgentChatTitle.words(of: named)
            // Code marks (`cart.py`) read as noise in a title: agents, the coordinator above all, write them a lot.
            : AgentAttentionCaption.singleLine((EarlierChats.title(in: named) ?? text).replacingOccurrences(of: "`", with: ""), limit: 80)
        if var last = unsavedLastChat, standsInFor == nil {
            // The agent writes the session with this first prompt: from now on it can be reopened. (One that went on from a
            // session that couldn't be opened stays that in the lists until the prompt is really on its way: `runTurn`.)
            unsavedLastChat = nil
            // (Beta 34 fix) A name the person gave it before the first message stays.
            if namesChat, !firstWords.isEmpty, last.title?.isEmpty ?? true { last.title = firstWords }
            remember(last)
        }
        if namesChat { rememberTitle(firstWords) }
        if namesChat, title == nil, !firstWords.isEmpty {
            title = firstWords
            if projectSpaceID == nil { findName(for: named) }
        }
        // (Coordinator inbox) Cards kept while the coordinator chat wasn't there come first.
        if isCoordinator { ProjectInbox.coordinatorReady(self) }
        // (iPhone) A command has to come first in its message: the note waits for the next one.
        var opening: [AgentChatContent] = []
        // (Review 2026-12-29) Outside projects an agent's message can come before the person's: the note doesn't call it theirs.
        let isFromOutside = projectSpaceID == nil && Self.isAgentSource(from)
        if isFromOutside, let note = openingNote, note.text.hasSuffix(AgentPickUp.personFollows) {
            openingNote = (String(note.text.dropLast(AgentPickUp.personFollows.count)) + AgentPickUp.messageFollows, note.from)
            if let row = entries.firstIndex(where: { $0.id == noteRow }) {
                entries[row].kind = .user(text: openingNote?.text ?? note.text, context: nil)
                markDirty(row)
            }
        }
        if let note = openingNote, from == nil || isTakingOver || isFromOutside, isWork, command == nil {
            (noteOnItsWay, openingNote) = (note, nil)
            if !entries.contains(where: { $0.id == noteRow }) {
                noteRow = nextEntryID
                appendEntry(.user(text: note.text, context: nil))
                entries[entries.count - 1].from = note.from
            }
            opening = [.text(note.text)]
        }
        // Only strip an incoming reply envelope on remote wire messages; local typed text is already separate from `raw`.
        let isRemoteWire = !fromAfar.isEmpty && ownPart == nil
        let shownText = isRemoteWire ? (replyTo?.displayText(from: text) ?? text) : text
        appendEntry(.user(text: shownText, context: contextNames))
        entries[entries.count - 1].attachments = files
        entries[entries.count - 1].from = from
        if from == Self.aereNoteSource { pendingNoteID = entries[entries.count - 1].id }
        entries[entries.count - 1].typed = typedWords
        entries[entries.count - 1].replyTo = replyTo
        if isTakingOver, setsTitle {
            noteSentMeanwhile(SentMeanwhile(text: text, from: from, forward: forward, raw: raw, own: fromAfar.isEmpty ? (text, files) : ownPart, afar: fromAfar))
        }
        commandTurn = command.map { ($0, entries[entries.count - 1].id, usage.contextUsed, housekeeping) }
        if isForwarded {
            entries[entries.count - 1].note = forward?.note.flatMap { $0.isEmpty ? nil : $0 }
            entries[entries.count - 1].forwardKey = forward?.key
        }
        if let otherProject { ProjectAnswers.offer(in: self, project: otherProject) }
        // (PR 97 review) What the agent gets starts with exactly what the bubble shows (`sentText`). (2026-12-17) A
        // forwarded message then has Aere's line and the coordinator's note, which the person's chat doesn't show
        // (Sanskar: like Claude Projects, only the person's own words in the thread).
        var content: [AgentChatContent] = opening + [.text(raw ?? Self.sentText(text, from: from))] + files.map { $0.content() } + context
        if isForwarded {
            // (Second review) The person's own Codex command forwarded word for word ("/review the login code"): it goes
            // as the command alone. Codex's own commands take nothing else, and Aere's line about the forward would make
            // Codex refuse it; files or a selection that came with it are said to have stayed behind.
            if choice.kind == .codex, let slash = CodexAppServerClient.slash(text),
               CodexAppServerClient.builtinCommands.contains(where: { $0.name == slash.name }) {
                if content.count > 1 { showNote("Codex's /\(slash.name) takes only typed words: what came with it wasn't sent.") }
                content = [.text(Self.sentText(text, from: from))]
            } else {
                content.append(.text(Self.forwardedNote(forward?.note)))
            }
        }
        if from == nil, setsTitle { personWroteAt = Date(); personWroteEntry = entries.last?.id }  // (not a command Aere sends for them, Inkwell's `/context`)
        if from == nil { ProjectMessageGuard.personWrote(to: self) }
        if let key = forward?.key { ProjectForwards.refresh(key) }
        // (2026-12-16) Any message to a resolved thread (the person's, the coordinator's) opens it again. (A command Aere
        // sends for the person, Inkwell's `/context`, doesn't.)
        if isWork, from != Self.summarySource { ProjectCoordinator.reopenIfResolved(self) }
        ProjectCoordinator.persist(self)
        closeTakenOutFolders()
        if phase == .resting {
            contentAfterWake = content
            let persons = Self.isThePersons(from) && setsTitle
            let wrote = Self.isThePersonsText(text, files: files)
            textAfterWake = persons && wrote && fromAfar.isEmpty ? text : nil
            afarAfterWake = fromAfar
            answerAfterWake = from == Self.codexAnswerSource || from == Self.aereAnswerSource
            // (Review) Their files come back too if it can't wake (they stay on disk until the chat closes).
            filesAfterWake = persons && fromAfar.isEmpty ? files : []
            wake()
            return true
        }
        takeSlot(for: content)
        return true
    }

    /// Runs the turn: right away, or after a wait for memory (`.waiting`).
    private func takeSlot(for content: [AgentChatContent]) {
        cancelRest()
        // This message's turn will say it all.
        holdBeforeMessage = backgroundHold
        endBackgroundHold()
        setPhase(.waiting)
        // (Review) If the chat is gone by the time the slot comes, the slot goes straight back.
        weak var made: AgentRunSlots.Ticket?
        let ticket = AgentRunSlots.Ticket { [weak self] in
            if let self { self.runTurn(content) } else if let made { AgentRunSlots.shared.finish(made) }
        }
        made = ticket
        self.ticket = ticket
        AgentRunSlots.shared.enqueue(ticket)
    }

    /// (Instant agent switch) Until the picks the chips show reached the agent (and, for an agent that listed settings
    /// before, its first list came; for a reopened chat also its modes): at most a few seconds, then the message goes anyway.
    private func waitForPicks() async {
        let until = Date().addingTimeInterval(5)
        let listWait = Date().addingTimeInterval(1)
        let listedBefore = !listNeverCame && !AgentPaneOptionsMemory.last(for: choice.kind).isEmpty
        while Date() < until {
            let waitingForList = listedBefore && !appliedRememberedOptions && Date() < listWait
            guard !pendingPicks.isEmpty || waitingForList || modeComesLater, phase == .running, !stopAskedThisTurn else { break }
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
        // (Review) Never again for this chat: no list came (the picks can't go), or picks the agent never answered.
        if configOptions.isEmpty, !appliedRememberedOptions, listedBefore, Date() >= listWait {
            listNeverCame = true
            pendingPicks = [:]
            deferredEffortDisplay = nil
            onChange?(.options)
        } else if Date() >= until {
            listNeverCame = modeComesLater
            pendingPicks = [:]
            deferredEffortDisplay = nil
            onChange?(.options)
        }
    }

    /// (Agents on other machines) Which Macs this Codex chat knows of (`AgentChatMacs`), and which are in the instructions it runs with.
    private var macsTold: String?
    private var macsInstructed: String?

    /// A Codex chat that goes on hears of the Macs it doesn't know yet, or that are others now (`ProjectMCPTools.macs`), before the
    /// person's next message. Codex's own commands go alone, and a Codex that can't be told so goes on without.
    private func tellOfMacs(_ client: any AgentChatClient, before content: [AgentChatContent]) async {
        guard phase == .running, !stopAskedThisTurn, let macs = ProjectMCPTools.macs(for: openSessionID, kind: choice.kind), macs.mark != macsTold else { return }
        if case .text(let text)? = content.first, let name = CodexAppServerClient.slash(text)?.name,
           CodexAppServerClient.builtinCommands.contains(where: { $0.name == name }) { return }
        do {
            try await client.tell(macs.line)
        } catch AgentChatError.timedOut {
            // (It has the words, or never answers: not a second time, nor another wait.)
        } catch { return }
        macsTold = macs.mark
    }

    /// The slot is ours: the turn runs.
    private func runTurn(_ content: [AgentChatContent]) {
        guard phase == .waiting, let client else {
            // The chat closed, failed or was stopped while it waited: the slot goes back.
            _ = takeBackWaitingNote()
            if let ticket { AgentRunSlots.shared.finish(ticket) }
            ticket = nil
            return
        }
        if let id = pendingNoteID {
            pendingNoteID = nil
            if let project = projectSpaceID { ProjectInbox.noteStarted(id, in: project) }
        }
        reportedThisTurn = false
        reportedStuckThisTurn = false
        endWaitsForAnswer = false
        planDeclinedAt = nil
        // (Queueing) Antigravity's "Queued Messages" setting may have changed since the last turn.
        queueStyle = AgentPaneQueueStyle.of(choice.kind)
        stepEndedSinceHandOver = false
        steerRetries = 0
        queueTurn += 1
        readsBeforeAnswer = 0
        // (Review) A new turn: a hold left by an earlier failed turn ends (else what is queued now would sit there).
        holdQueueForNextMessage = false
        // (Review) A `done` from a turn whose end was never told (its background work outlived it) isn't this turn's.
        resolvesWhenTurnEnds = false
        stopAskedThisTurn = false
        backgroundStopPending = false
        turnTookOverHold = holdBeforeMessage != .none
        holdBeforeMessage = .none
        setPhase(.running)
        turnEndedEarly = false
        answeredWhileWriting = false
        turnStartedAt = Date()
        tokenLedger.beginTurn()
        cumulativeGrewThisTurn = false
        turnTokensReportedThisTurn = nil
        turnModelsReportedThisTurn = []
        if commandsSince == nil { commandsSince = turnStartedAt }
        ProjectInbox.turnStarted(self)
        lastChunkAt = nil
        revealGap = 0.1
        plan = []
        onChange?(.plan)
        let turnEndsBefore = turnEndsSeen
        // A client that promises the marker is waited for from its first turn on. (Learning it only from a marker seen
        // earlier left the first turn to the quiet-hop guess: a busy main actor made one hop look quiet while hundreds
        // of chunks were still buffered, so the turn ended mid-answer and the rest landed after "ready".)
        if client.sendsTurnEnded { clientSendsTurnEnded = true }
        let isGoAhead = content.contains { if case .text(AgentChatHeld.goAhead) = $0 { true } else { false } }
        isGoAheadNext = isGoAhead
        Task { [weak self] in
            var note: (text: String, from: String)?
            var replaced: (session: ProjectChatRecord.Session, by: AgentPaneLastChat, record: AgentPaneLastChat?)?
            var tookOver: TookOver?
            var toldFolders: [AgentChatAttachment] = []
            do {
                // (Instant agent switch) The chips may show picks the agent hasn't taken yet (the permission mode, a
                // model picked while it started): the message waits for them, so it never runs on the agent's defaults.
                await self?.waitForPicks()
                // (Folders picked since the last message: its agent takes them only between two turns.)
                let newFolders = await self?.joinFolders(client) ?? []
                await self?.tellOfMacs(client, before: content)
                let isInItsMode = await self?.goBackToMode(client) ?? true
                // (Review) Closed or failed meanwhile: nothing goes (the slot went back with it).
                guard let chat = self, chat.phase == .running else { return }
                // Stopped while it waited: the message never went (and is said so: never "arrived").
                if chat.stopAskedThisTurn {
                    chat.settleMessage(arrived: false)
                    chat.turnEnded(.cancelled)
                    return
                }
                guard isInItsMode else {
                    if chat.modeToStartIn != nil {
                        throw AgentChatError.notReady("\(chat.choice.displayName) hasn’t said which modes it has, so your message wasn’t sent. Start a new chat to go on without the mode you picked.")
                    }
                    throw AgentChatError.notReady("\(chat.choice.displayName) didn't switch to this chat's mode, so your message wasn't sent. Send it again, or pick a mode first.")
                }
                // What the person allowed is said with its own message only. This one speaks for all of it.
                if isGoAhead {
                    await chat.passOnAllowed(client)
                    guard chat.phase == .running else { return }
                    chat.isGoAheadNext = false
                    // (What was allowed after a Stop waits for the next one.)
                    let isStopped = chat.stopAskedThisTurn
                    let isOwed = chat.owesGoAhead
                    if !isStopped {
                        chat.owesGoAhead = false
                        chat.queuedMessages.removeAll(where: Self.goesAhead)
                    }
                    guard isOwed, !isStopped else {
                        chat.settleMessage(arrived: false)
                        // (Nobody stopped what the agent didn't take.)
                        if isStopped { chat.turnEnded(.cancelled) } else { chat.endTurn(outcome: .finished) }
                        return
                    }
                }
                chat.sessionOnDisk = true
                note = chat.noteOnItsWay
                chat.noteOnItsWay = nil
                if let earlier = chat.standsInFor, let last = chat.unsavedLastChat {
                    replaced = (earlier, last, AgentPaneRecentChats.load().first { $0.sessionID == earlier.id && $0.kind == earlier.kind })
                    chat.unsavedLastChat = nil
                    chat.remember(last)
                }
                tookOver = chat.takesOver()
                chat.keepMode()
                if let id = chat.agentSessionID {
                    AgentChatProfiles.set(chat.profileID, of: id, kind: chat.choice.kind)
                    if chat.choice.kind == .codex { AgentChatMacs.set(chat.macsTold, of: id) }
                }
                chat.wereTold(newFolders)
                toldFolders = newFolders
                let reason = try await client.prompt(chat.withoutTakenBackAnswer(content) + newFolders.map { .attachment($0) })
                await self?.drainEvents(expectTurnEnd: true, turnEndsBefore: turnEndsBefore)
                self?.letGoOfBefore()
                // (Smooth reveal) The answer's last line types out before the turn ends (at most `revealMaxDelay`);
                // a stopped turn shows what's waiting at once (`endTurn`).
                if reason != .cancelled { await self?.waitForReveal() }
                self?.turnEnded(reason)
            } catch {
                await self?.drainEvents(expectTurnEnd: false, turnEndsBefore: turnEndsBefore)
                // (Some agents say only now that nobody is signed in: they didn't take it. Not when it stops them half way.)
                if replaced != nil || tookOver != nil { await self?.waitForQuietEvents() }
                if let chat = self, chat.phase == .running, case .notSignedIn? = error as? AgentChatError, !chat.hasAnswerToLastMessage {
                    if let note { chat.openingNote = note }
                    if let replaced { chat.forget(replaced.by, for: replaced.session, replaced.record) }
                    if let tookOver { chat.takesBack(tookOver) }
                }
                if let chat = self, chat.phase == .running, !chat.hasAnswerToLastMessage { chat.werentTold(toldFolders) }
                self?.letGoOfBefore()
                // Nor is it said with a later one.
                if let chat = self, isGoAhead, !chat.queuedMessages.contains(where: Self.goesAhead) { chat.forgetAllowed() }
                self?.turnFailed(error)
            }
        }
    }

    /// (Review) A message that waited for a slot or for its agent to wake, while the person turned "Answer your other projects"
    /// off: it goes without it, and its bubble says so too.
    private func withoutTakenBackAnswer(_ content: [AgentChatContent]) -> [AgentChatContent] {
        guard !ProjectAnswers.isAllowed, case .text(let words)? = content.first,
              let index = entries.lastIndex(where: { if case .user = $0.kind { true } else { false } }),
              case .user(let text, _) = entries[index].kind, let from = entries[index].from,
              let outsider = ProjectOutsider(from), outsider.mayAnswer, words == Self.sentText(text, from: from) else { return content }
        // Only what it allowed goes: the address an answer needs stays (`ProjectOutsider.id`).
        let without = outsider.source(mayAnswer: false)
        entries[index].from = without
        markDirty(index)
        ProjectCoordinator.persist(self)
        return [.text(Self.sentText(text, from: without))] + content.dropFirst()
    }

    /// Gives the slot back (a turn ended, failed or was taken back).
    private func releaseSlot() {
        guard let ticket else { return }
        self.ticket = nil
        AgentRunSlots.shared.finish(ticket)
    }

    /// (Agent experience PR A) The person renamed the chat (the page header, a thread row's Rename): one line, 80 at most.
    func rename(_ newTitle: String) {
        let line = AgentAttentionCaption.singleLine(newTitle, limit: 80)
        guard !line.isEmpty, line != title else { return }
        title = line
        changedSinceRestored = true
        // (Beta 34 fix) Its saved record (Recent, the sidebar's Chats) takes the new name too, so it isn't lost when the
        // chat is reopened (also while it rests, before its agent is back).
        if let session = listedSessionID { AgentPaneRecentChats.retitle(session, kind: listedKind, to: line) }
        if unsavedLastChat != nil { unsavedLastChat?.title = line }
        // (Managing things) Earlier chats, the agent's own list, has only the agent's title: the name is kept beside it.
        titleSource = .person
        endNaming()
        keepName()
        if projectSpaceID != nil { ProjectCoordinator.persist(self) }
        ProjectSpaces.changed()
        onChange?(.name)
    }

    // MARK: Its name (2026-12-25)

    /// The chat was just named by the first words of `message`: looks for a better name. An agent known to name its chats gets a
    /// little time; without its title (and at once for other agents) the Mac's own model is asked. A short message is a good name.
    private func findName(for message: String) {
        namingMessage = message
        guard message.split(whereSeparator: \.isWhitespace).count > AgentChatTitle.shortWords, EarlierChats.title(in: message) == nil else { return }
        let agentNames = AgentChatTitles.namesChats(choice.kind)
        guard agentNames || AgentChatTitles.canAsk else { return }
        isNaming = true
        naming?.cancel()
        naming = Task { [weak self] in
            if agentNames { try? await Task.sleep(for: .seconds(Self.agentTitleWait)) }
            guard !Task.isCancelled else { return }
            let title = await AgentChatTitles.ask(about: message)
            guard let self, !Task.isCancelled else { return }
            // (`take` cancels this task only for a better name.)
            if let title, self.titleSource < .onDevice {
                self.take(title, from: .onDevice)
            } else {
                self.endNaming()
                ProjectSpaces.changed()
                self.onChange?(.name)
            }
        }
    }

    /// The message the chat was named by (an agent's title that only repeats it says nothing new).
    private var namingMessage: String?
    /// Its name is only the first words of a message.
    private var isNamedByWords: Bool {
        guard titleSource == .words else { return false }
        if let namingMessage { return AgentChatTitle.words(of: namingMessage) == title }
        // One opened again. (A command before it, or what was pasted into it, named nothing.)
        return entries.contains { entry in
            guard case .user(let text, _) = entry.kind else { return false }
            return AgentChatTitle.words(of: entry.typed ?? text) == title
        }
    }

    private func endNaming() {
        isNaming = false
        naming?.cancel()
        naming = nil
    }

    /// A name that isn't the person's: kept unless a better one is there.
    private func take(_ name: String, from source: AgentChatTitle.Source) {
        guard projectSpaceID == nil, source >= titleSource else { return }
        let wasNaming = isNaming
        titleSource = source
        endNaming()
        guard name != title || wasNaming else { return }
        title = name
        if let session = listedSessionID { AgentPaneRecentChats.retitle(session, kind: listedKind, to: name) }
        if unsavedLastChat != nil { unsavedLastChat?.title = name }
        ProjectSpaces.changed()
        onChange?(.name)
    }

    /// It goes on from `earlier` and keeps the name that one was given (by the person, its agent or this Mac's model): the new agent
    /// doesn't rename it. Only a name made of the first words can still get better.
    func keepName(of earlier: AgentPaneChat) {
        guard earlier !== self, projectSpaceID == nil, earlier.projectSpaceID == nil, let name = earlier.title, !name.isEmpty,
              !earlier.isNamedByWords else { return }
        title = name
        titleSource = .person
        endNaming()
        keepName()
    }

    /// The name is kept with the agent's id of the chat (`AgentChatNames`, for Earlier chats), as soon as there is one.
    private func keepName() {
        guard titleSource == .person, projectSpaceID == nil, let title, let id = listedSessionID else { return }
        AgentChatNames.set(title, of: id, kind: listedKind)
    }

    /// (Session history) The last chat gets the first message's words as its title when it has none yet.
    private func rememberTitle(_ line: String) {
        guard let agentSessionID, var last = AgentPaneLastChat.load(), last.sessionID == agentSessionID,
              last.title?.isEmpty ?? true, !line.isEmpty else { return }
        last.title = line
        AgentPaneLastChat.save(last)
    }

    /// Esc / Stop: cancels the active turn, interrupts background/goal turns through the client, and stops this chat's own browser session.
    func cancel() {
        let stoppedBrowser = stopBrowserSessions()
        if phase == .waiting {
            // Not started yet: it leaves the line. A coordinator's note goes back to its inbox.
            cancelCount += 1
            takeBackAllowed()
            releaseSlot()
            if !takeBackWaitingNote() {
                appendEntry(.notice(text: Self.stoppedBeforeItStarted, isProblem: false))
            }
            settleQueueAfterTurn(.stopped)
            setPhase(.ready)
            // The thread still waits for what it left in the background.
            if holdBeforeMessage != .none {
                backgroundHold = holdBeforeMessage
                holdBeforeMessage = .none
                if backgroundHold == .waiting { startBackgroundTimer() }
                backgroundChanged(tasks: backgroundTasks, inTurn: agentInTurn)
                onChange?(.phase)
            }
            settleMessage(arrived: false)
            ProjectSpaces.changed()
            return
        }
        if phase == .running {
            cancelCount += 1
            stopAskedThisTurn = true
            takeBackAllowed()
            guard let client else {
                // No live client attached: clear stuck running state so Stop never becomes a no-op.
                cancelAllPermissions(nil)
                finishActivity()
                settleTurnTools(failed: true)
                appendEntry(.notice(text: Self.stoppedLine, isProblem: false))
                settleMessage(arrived: false)
                endTurn(outcome: .stopped)
                onChange?(.phase)
                ProjectSpaces.changed()
                return
            }
            cancelAllPermissions(client)
            Task { await client.cancel() }
            onChange?(.phase)
            ProjectSpaces.changed()
            return
        }
        // Idle/ready/resting with background work, an unsolicited goal turn, or a stale turnStartedAt.
        let hadBackground = backgroundHold != .none || holdBeforeMessage != .none || backgroundTasks > 0 || agentInTurn
        let hadStaleTurn = turnStartedAt != nil
        guard hadBackground || hadStaleTurn || stoppedBrowser else { return }
        cancelCount += 1
        if hadStaleTurn { turnStartedAt = nil }
        if hadBackground, let client {
            // Keep background/goal state live until the client acknowledges completion (e.g. Codex turn/completed).
            backgroundStopPending = true
            cancelAllPermissions(client)
            Task { await client.cancel() }
            onChange?(.phase)
            ProjectSpaces.changed()
            return
        }
        if hadBackground {
            let wasWaitingHold = backgroundHold != .none
            endBackgroundHold()
            holdBeforeMessage = .none
            backgroundTasks = 0
            agentInTurn = false
            lastWordsAt = nil
            finishActivity()
            settleTurnTools(failed: true)
            if wasWaitingHold {
                tellAboutBackground(.stopped)
            } else {
                onChange?(.phase)
            }
            ProjectSpaces.changed()
            return
        }
        onChange?(.phase)
        ProjectSpaces.changed()
    }

    /// Stops only this chat's directly owned browser session (`openSessionID`), never touching other sessions via
    /// display-only caller-PID heuristics. Returns true when a live session or monitor entry was stopped/cleared.
    @discardableResult
    func stopBrowserSessions() -> Bool {
        guard let id = openSessionID else { return false }
        if let session = AgentSessionManager.shared.sessions[id] {
            guard session.agent.kind == .pane, !session.isClosed else { return false }
            session.stopTurn()
            return true
        }
        if AgentMonitorCenter.shared.entry(for: id) != nil {
            AgentAttentionModel.shared.stopped(id)
            return true
        }
        return false
    }

    /// Answers every waiting question `.cancelled` (Esc, a turn's end) and takes the card away.
    private func cancelAllPermissions(_ client: (any AgentChatClient)?) {
        forgetForms()
        // (Decision cards) Questions Aere asked for the agent stay: they don't belong to a turn.
        let waiting = permissionQueue.filter { !localQuestions.contains($0.id) }
        guard !waiting.isEmpty else { return }
        permissionQueue.removeAll { !localQuestions.contains($0.id) }
        for request in waiting { notePermission(request, .refused) }
        if let ticket { AgentRunSlots.shared.setWaitingForPerson(ticket, false) }
        onChange?(.permission)
        if let client { Task { for request in waiting { await client.respond(to: request.id, with: .cancelled) } } }
        for request in waiting { ProjectCoordinator.noteAnswer(self, requestID: request.id, optionKind: "cancelled") }
        ProjectCoordinator.permissionsChanged(self)
    }

    /// The person's answer on the permission card: answers `requestID` only if it is still the question on screen (a
    /// card answering a question that was replaced or already answered does nothing; the next one, if any, shows next).
    func answerPermission(requestID: String?, optionID: String) {
        answer(requestID: requestID, with: .selected(optionID: optionID))
    }

    /// (Decision cards) The person's answer to an agent's question: several choices, or their own words.
    /// `message`: they are a message from the box here, or from another device's.
    func answerQuestion(requestID: String?, words: [String], message: AgentPaneAfar? = nil, isFromAfar: Bool = false) {
        if let message, let request = permissionQueue.first, request.id == requestID, let form = request.form {
            formMessages[form, default: []].append((message, isFromAfar))
        }
        answer(requestID: requestID, with: .answered(words))
    }

    /// (Question card) ‹ and › on a question of a form: back to the one before (`.back`), or on with the answer it has
    /// (`.keep`). The agent hears nothing of it: it gets the answers together at the end.
    func moveInQuestions(requestID: String?, _ way: AgentChatPermissionAnswer, draft: AgentPaneQuestionDraft? = nil) {
        guard let request = permissionQueue.first, request.id == requestID, let form = request.form, let question = request.question else { return }
        switch way {
        case .back where question.canGoBack:
            formDrafts[form, default: [:]][question.position?.index ?? 0] = question.isSecret ? nil : draft
            answer(requestID: requestID, with: way)
        case .keep where question.wasAnswered: answer(requestID: requestID, with: way)
        default: return
        }
    }

    /// What the person had ticked or typed on this question when they went back from it.
    func questionDraft(for request: AgentChatPermissionRequest) -> AgentPaneQuestionDraft? {
        request.form.flatMap { formDrafts[$0]?[request.question?.position?.index ?? 0] }
    }

    /// Not sent and not saved: by form, then by the question's place.
    private var formDrafts: [String: [Int: AgentPaneQuestionDraft]] = [:]

    /// A turn's end takes its questions with it, not those that hold no turn (`openForms`).
    private func forgetForms() {
        formAnswers = formAnswers.filter { openForms[$0.key] != nil }
        formDrafts = formDrafts.filter { openForms[$0.key] != nil }
        nextQuestionForm = nil
        let unsent = formMessages.filter { openForms[$0.key] == nil }.values.flatMap { $0 }
        formMessages = formMessages.filter { openForms[$0.key] != nil }
        guard !unsent.isEmpty, phase != .closed else { return }
        let mine = unsent.filter { !$0.isFromAfar }.map(\.message.text)
        if !mine.isEmpty { draftToRestore = (([draftToRestore?.text].compactMap { $0 } + mine).joined(separator: "\n\n"), draftToRestore?.files ?? []) }
        for one in unsent where one.isFromAfar {
            appendEntry(.notice(text: "Your answer wasn't sent: \(AgentAttentionCaption.singleLine(one.message.text, limit: 1_200))", isProblem: true))
        }
        onChange?(.queue)
    }

    /// Messages that answered a question of a form which isn't over: the agent gets its answers together at the end. It never does when the
    /// turn is stopped before: then they go back in the box, or are said in the chat.
    private var formMessages: [String: [(message: AgentPaneAfar, isFromAfar: Bool)]] = [:]

    /// (Question card) What the person answered in forms that are still being asked: by form, then by the question's place.
    private var formAnswers: [String: [Int: AgentPaneCard.Answered]] = [:]

    /// The form whose next question is on its way: one of its questions was just answered (or the person went back), and
    /// it isn't over.
    private(set) var nextQuestionForm: String?

    /// Remembers an answer, and with the form's last one says them all in a "You answered" card.
    private func noteFormAnswer(_ answer: AgentChatPermissionAnswer, to question: AgentChatQuestion, of request: AgentChatPermissionRequest) {
        guard answer != .back, answer != .cancelled else { return }
        let form = request.form ?? request.id
        formDrafts[form]?[question.position?.index ?? 0] = nil
        if answer != .keep {
            let labels = question.labels(for: answer)
            // (SEC-B2) A secret, or what was typed for an MCP server's form, is never shown: only that it was answered.
            let shown = question.hidesAnswer ? nil : labels.map { question.shown($0).map { AgentAttentionCaption.singleLine($0, limit: 400) } }
            formAnswers[form, default: [:]][question.position?.index ?? 0] = AgentPaneCard.Answered(
                topic: AgentAttentionCaption.withoutMarks(AgentAttentionCaption.singleLine(question.header ?? question.text, limit: 1_200)), words: shown ?? [], isSkipped: labels == nil)
        }
        guard question.isLast, let answers = formAnswers.removeValue(forKey: form) else { return }
        formMessages[form] = nil
        formDrafts[form] = nil
        let card = AgentPaneCard(kind: .answered(agent: question.source ?? choice.displayName,
                                                 answers: answers.keys.sorted().compactMap { answers[$0] }))
        if openForms[form] == nil { appendCard(card) } else { placeAnswer(.card(card)) }
    }

    // MARK: Answering from the message box (2026-12-27)

    /// The question a message the person sends now is the answer to, as if it were typed in the card's "Something else…" row. Not one that
    /// takes no words of theirs, a secret (the box shows what is typed), nor an MCP server's form: what is written to the agent is not
    /// for that server.
    var questionForMessage: AgentChatPermissionRequest? {
        guard !holdsMessages, !isSetAside, !hasFailed, phase != .closed, let request = pendingPermission, let question = request.question,
              question.allowsOther, !question.hidesAnswer else { return nil }
        if localQuestions.contains(request.id) { return request }
        // A form field without choices may want a number, or come from a server the agent doesn't name. (Codex names it.)
        return phase == .running && client != nil && (choice.kind == .codex || !question.options.isEmpty) ? request : nil
    }

    /// `text` came from another device: it answers what has been up long enough to be read there and answered. One sent just before the
    /// question came was written for something else. `asked`: what that device says was in front of the person (`RemoteRequest.send`); a
    /// message can wait there for the line, or for its pictures.
    func question(forMessageFromAfar text: String, asked: String? = nil) -> AgentChatPermissionRequest? {
        guard AgentChatQuestion.canBeAnswer(text), let request = questionForMessage else { return nil }
        if let asked { return request.id == asked ? request : nil }
        return ProcessInfo.processInfo.systemUptime - pendingSince >= Self.afarReadingTime ? request : nil
    }
    static var afarReadingTime: TimeInterval = 2

    /// The message goes to the agent as any other and is the answer by itself (`ask_person`: its answers are messages anyway, and this one
    /// needn't wait for the turn's end). The others are answered with `answerQuestion`: the agent waits for the answer in its own form.
    func isAnsweredByMessage(_ request: AgentChatPermissionRequest) -> Bool {
        localQuestions.contains(request.id) && request.form == nil && !request.isHeld && request.machine == nil
    }

    /// What Aere tells the agent with that message. `beside`: what the person had ticked or typed on the card.
    func answerNote(beside: [String] = []) -> String {
        let waiting = permissionQueue.filter(isAnsweredByMessage).count
        return "From Aere: the person wrote this message as the answer to your ask_person card, which is closed now."
            + (waiting > 1 ? " (Of the \(waiting) that waited, it is the one you asked first.)" : "")
            + (beside.isEmpty ? "" : " On the card they had also put: \(beside.joined(separator: ", "))")
    }

    /// That message is on its way: the card goes, and nothing else is sent for it.
    func closeQuestion(_ requestID: String, saidInMessage words: [String]) {
        guard let request = permissionQueue.first, request.id == requestID, isAnsweredByMessage(request) else { return }
        answer(requestID: requestID, with: .answered(words), isInMessage: true)
    }

    /// What goes to the agent right after an answer that can't hold it: files, a picked selection.
    static let withAnswer = "This goes with my answer."

    /// The person's yes to a change of their project (`AgentChatQuestion.change`), from a card that shows all of it. `keys`: what they typed
    /// there; they go to the Keychain and nowhere else. Nil: it is being made. Else what is wrong, in a sentence, and the card stays.
    func approveChange(requestID: String, keys: [String: String]) -> String? {
        guard let request = permissionQueue.first, request.id == requestID, localQuestions.contains(requestID), let change = request.question?.change else {
            return "That isn\u{2019}t asked any more."
        }
        if let problem = ProjectChanges.problem(change, keys: keys, in: projectSpaceID) { return problem }
        answer(requestID: requestID, with: .selected(optionID: "choice.0"), approvedKeys: keys)
        return nil
    }

    /// `isInMessage`: a message of the person's says it already (`closeQuestion`). `approvedKeys`: from `approveChange` only.
    private func answer(requestID: String?, with answer: AgentChatPermissionAnswer, isInMessage: Bool = false, approvedKeys: [String: String]? = nil) {
        guard let request = permissionQueue.first, request.id == requestID else { return }
        // Any other card, key or device can only say no to a change of the project: it doesn't show all of it.
        if let question = request.question, question.change != nil, question.labels(for: answer) != nil, approvedKeys == nil { return }
        let local = localQuestions.contains(request.id)
        guard local || client != nil else { return }
        permissionQueue.removeFirst()
        let open = local ? request.form.flatMap { openForms[$0] } : nil
        let isOver = open.map { takeOpenAnswer(answer, in: $0) }
        if permissionQueue.allSatisfy({ localQuestions.contains($0.id) }), let ticket { AgentRunSlots.shared.setWaitingForPerson(ticket, false) }
        var kind: String? = nil
        var said: String? = nil
        if case .selected(let optionID) = answer { kind = request.options.first { $0.id == optionID }?.kind }
        // (What the agent's reviewer held back didn't run, whatever the person says to it now.)
        if !request.isHeld, request.machine == nil { notePermission(request, answer == .cancelled || kind?.hasPrefix("reject") == true ? .refused : nil) }
        if request.toolCall.plan != nil {
            var steps = 0
            if case .activity(let activity)? = entries.last?.kind { steps = activity.tools.count + activity.droppedTools }
            planDeclinedAt = kind?.hasPrefix("reject") == true ? (entries.last?.id ?? 0, steps) : nil
        }
        if let question = request.question {
            let labels = question.labels(for: answer)
            // (Questions that hold no turn: the next one is in the queue already.)
            nextQuestionForm = !local && (answer == .back || !question.isLast) ? request.form : nil
            kind = switch answer {
            case .back: "back"
            case .keep: request.form.flatMap { formAnswers[$0]?[question.position?.index ?? 0]?.isSkipped } == true ? "skipped" : "answer"
            default: labels == nil ? "skipped" : "answer"
            }
            // (SEC-B2) Nor what was typed for an MCP server's form: it may be a token the server asked for.
            said = question.hidesAnswer ? nil : (answer == .keep ? question.earlierAnswer : labels).map { question.shown($0).joined(separator: ", ") }
        }
        ProjectCoordinator.noteAnswer(self, requestID: request.id, optionKind: kind, said: said, isForChat: request.machine != nil)
        onChange?(.permission)
        ProjectCoordinator.permissionsChanged(self)
        if local {
            localQuestions.remove(request.id)
            ProjectCoordinator.persist(self)
            if phase == .ready { scheduleRest() }
            if let held = heldBack.removeValue(forKey: request.id) {
                if kind == "allow_once" { allow(held) }
                return
            }
            if let machine = machineAsks.removeValue(forKey: request.id) { return machine(kind ?? "reject_once") }
            if let notify = notificationAsks.removeValue(forKey: request.id) { return notify(kind ?? "reject_once") }
            guard let question = request.question else { return }
            if let change = question.change {
                // (The person's yes shows as the change's own line.)
                guard answer != .cancelled else { return }
                if let approvedKeys { return makeProjectChange(change, keys: approvedKeys, isAllowed: true) }
                return hearAboutChange("The person said no to “\(change.question)” Nothing was changed.",
                                       startsAgain: false)
            }
            guard let form = request.form, let isOver else {
                if !isInMessage { deliverLocalAnswer(question, answer) }
                return
            }
            noteFormAnswer(answer, to: question, of: request)
            if isOver, let done = openForms.removeValue(forKey: form), answer != .cancelled { sendOpenAnswers(done) }
            ProjectCoordinator.persist(self)
            return
        }
        if let question = request.question { noteFormAnswer(answer, to: question, of: request) }
        if let client { Task { await client.respond(to: request.id, with: answer) } }
    }

    // MARK: Questions Aere asks for the agent (Decision cards)

    /// Questions asked with `ask_person` (their request ids): they wait without holding a turn, and the answer goes to
    /// the agent as the person's next message.
    private(set) var localQuestions: Set<String> = []
    static let maxLocalQuestions = 3

    /// Waiting `ask_person` questions to persist across relaunches (excludes project-change approvals, held-back and machine cards).
    var waitingAskPersonQuestions: [AgentChatQuestion] {
        permissionQueue.compactMap { request in
            guard isAnsweredByMessage(request), let question = request.question, question.change == nil else { return nil }
            return question
        }
    }

    /// Restores waiting `ask_person` questions and `openForms` in the exact queue order they were saved.
    func restoreWaitingState(questions: [AgentChatQuestion]?, forms: [ProjectChatRecord.SavedOpenForm]?, order: [String]?) {
        let qs = questions ?? []
        let fs = forms ?? []
        guard let order, !order.isEmpty else {
            if !qs.isEmpty { restoreWaitingQuestions(qs) }
            if !fs.isEmpty { restoreWaitingOpenForms(fs) }
            return
        }
        var usedQ = Set<Int>(), usedF = Set<Int>()
        for token in order {
            if token.hasPrefix("q:"), let idx = Int(token.dropFirst(2)), qs.indices.contains(idx), usedQ.insert(idx).inserted {
                _ = askPerson(qs[idx], persists: false)
            } else if token.hasPrefix("f:"), let idx = Int(token.dropFirst(2)), fs.indices.contains(idx), usedF.insert(idx).inserted {
                restoreWaitingOpenForms([fs[idx]])
            }
        }
        for idx in qs.indices where !usedQ.contains(idx) { _ = askPerson(qs[idx], persists: false) }
        for idx in fs.indices where !usedF.contains(idx) { restoreWaitingOpenForms([fs[idx]]) }
    }

    /// Captures all waiting `ask_person` questions and `openForms` along with their exact `permissionQueue` order.
    func waitingState(in savedEntries: [AgentPaneEntry]) -> (questions: [AgentChatQuestion], forms: [ProjectChatRecord.SavedOpenForm], order: [String]) {
        var questions: [AgentChatQuestion] = []
        var forms: [ProjectChatRecord.SavedOpenForm] = []
        var order: [String] = []
        var seenForms = Set<String>()
        for request in permissionQueue {
            guard localQuestions.contains(request.id) else { continue }
            if let formKey = request.form, let open = openForms[formKey] {
                guard seenForms.insert(formKey).inserted else { continue }
                var answers = open.run.answers
                var asked = open.run.askedIndices
                for idx in open.asked.questions.indices where open.asked.questions[idx].hidesAnswer {
                    answers[idx] = nil
                    asked.remove(idx)
                }
                let entryIndex = ProjectChatStore.storedEntryIndex(for: open.entry, in: savedEntries)
                order.append("f:\(forms.count)")
                forms.append(ProjectChatRecord.SavedOpenForm(
                    id: open.asked.id,
                    text: open.asked.text,
                    questions: open.asked.questions,
                    answers: answers,
                    askedIndices: asked.sorted(),
                    index: open.run.index,
                    entryIndex: entryIndex
                ))
            } else if isAnsweredByMessage(request), let question = request.question, question.change == nil {
                order.append("q:\(questions.count)")
                questions.append(question)
            }
        }
        return (questions, forms, order)
    }

    /// Restores waiting `ask_person` questions loaded from disk without triggering another immediate save.
    func restoreWaitingQuestions(_ questions: [AgentChatQuestion]) {
        for question in questions { _ = askPerson(question, persists: false) }
    }

    /// Puts `question` in front of the person for the agent (`ask_person`). False: too many wait already.
    func askPerson(_ question: AgentChatQuestion, persists: Bool = true) -> Bool {
        guard localQuestions.count - heldBack.count < Self.maxLocalQuestions, permissionQueue.count < Self.maxQueuedPermissions,
              phase != .closed, !hasFailed else { return false }
        let id = "ask-\(UUID().uuidString.prefix(8).lowercased())"
        localQuestions.insert(id)
        permissionQueue.append(.asking(question, id: id))
        if permissionQueue.count == 1 { onChange?(.permission) }
        if persists { ProjectCoordinator.persist(self) }
        ProjectCoordinator.permissionsChanged(self)
        ProjectSpaces.changed()
        if phase == .ready { scheduleRest() }
        return true
    }

    /// The person's answer, in their voice, as the agent's next message (it waits if the agent is busy).
    private func deliverLocalAnswer(_ question: AgentChatQuestion, _ answer: AgentChatPermissionAnswer) {
        // (Review) Not the question's text (an agent's words read back as the person's), and a skip grants nothing.
        let text: String
        if let labels = question.labels(for: answer) {
            // (2026-12-14) Their own words read as theirs, not as a pick from the choices.
            let choices = Set(question.options.map(\.label))
            let own = labels.filter { !choices.contains($0) }
            let picked = labels.filter { choices.contains($0) }
            var parts: [String] = []
            if !picked.isEmpty { parts.append("They picked: \(picked.joined(separator: ", "))") }
            if !own.isEmpty { parts.append("They answered in their own words: \(own.joined(separator: " "))") }
            text = parts.joined(separator: "\n")
        } else {
            text = "They skipped the question without answering."
        }
        if !deliver(text, from: Self.aereAnswerSource) { appendEntry(.notice(text: "Your answer couldn't be sent: this chat stopped.", isProblem: true)) }
    }

    // MARK: Work on another machine of the person's (`AgentMachineWork`, 2026-12-29)

    /// By request id: who hears the kind of the option that was picked. Nil: nobody will answer any more. They wait like `ask_person`'s
    /// questions (`localQuestions` has them too), as the command that waits may be gone before the person answers.
    private var machineAsks: [String: (String?) -> Void] = [:]

    /// The request's id. Nil: too much waits for the person already.
    func askAboutMachine(_ name: String, command: String?, done: @escaping (String?) -> Void) -> String? {
        guard permissionQueue.count < Self.maxQueuedPermissions, phase != .closed, !hasFailed else { return nil }
        let id = "machine-\(UUID().uuidString.prefix(8).lowercased())"
        machineAsks[id] = done
        localQuestions.insert(id)
        permissionQueue.append(.working(on: name, command: command, id: id))
        if permissionQueue.count == 1 { onChange?(.permission) }
        ProjectCoordinator.permissionsChanged(self)
        ProjectSpaces.changed()
        return id
    }

    /// "Never" since, or that machine is gone: nothing is left to answer.
    func withdrawMachineAsk(_ id: String) {
        guard machineAsks.removeValue(forKey: id) != nil else { return }
        let shown = permissionQueue.first?.id
        permissionQueue.removeAll { $0.id == id }
        localQuestions.remove(id)
        if permissionQueue.first?.id != shown { onChange?(.permission) }
        ProjectCoordinator.noteAnswer(self, requestID: id, optionKind: "ended")
        ProjectCoordinator.permissionsChanged(self)
        ProjectSpaces.changed()
    }

    private func endMachineAsks() {
        let ended = machineAsks.values
        machineAsks = [:]
        for done in ended { done(nil) }
    }

    // MARK: App-owned approval for `notify_person`

    private var notificationAsks: [String: (String?) -> Void] = [:]

    /// Enqueues an app-owned permission request for `notify_person`, bound to this chat and the final sanitized content.
    /// Never added to `safeProjectTools` and never offers "Always allow".
    func askToNotify(title: String, message: String, done: @escaping (String?) -> Void) -> String? {
        guard permissionQueue.count < Self.maxQueuedPermissions, phase != .closed, !hasFailed else { return nil }
        let id = "notify-\(UUID().uuidString.lowercased())"
        let call = AgentChatToolCall(id: id, title: "Send notification: \(title)", kind: "other", status: .pending, detail: message)
        let request = AgentChatPermissionRequest(id: id, toolCall: call, options: [
            .init(id: "allow", name: "Send notification", kind: "allow_once"),
            .init(id: "deny", name: "Don't send", kind: "reject_once"),
        ])
        notificationAsks[id] = done
        localQuestions.insert(id)
        permissionQueue.append(request)
        if permissionQueue.count == 1 { onChange?(.permission) }
        ProjectCoordinator.permissionsChanged(self)
        ProjectSpaces.changed()
        return id
    }

    func withdrawNotificationAsk(_ id: String) {
        guard notificationAsks.removeValue(forKey: id) != nil else { return }
        let shown = permissionQueue.first?.id
        permissionQueue.removeAll { $0.id == id }
        localQuestions.remove(id)
        if permissionQueue.first?.id != shown { onChange?(.permission) }
        ProjectCoordinator.noteAnswer(self, requestID: id, optionKind: "ended")
        ProjectCoordinator.permissionsChanged(self)
        ProjectSpaces.changed()
    }

    private func endNotificationAsks() {
        let ended = notificationAsks.values
        notificationAsks = [:]
        for done in ended { done(nil) }
    }

    /// Waits for explicit `start_thread(model?, effort?)` overrides to be confirmed or refused by the new session.
    func waitForStartupOverrides(timeout: Duration = .seconds(35)) async -> StartupOverrideOutcome {
        // Check settled outcome FIRST: `finishStartupOverrides` clears `startupOverrides` for both confirmation and refusal.
        if let outcome = startupOverrideOutcome { return outcome }
        guard let overrides = startupOverrides, overrides.model != nil || overrides.effort != nil else {
            return .confirmed(model: nil, effort: nil)
        }
        guard phase != .closed, !hasFailed else {
            return .refused("The chat stopped before confirming its startup model/effort overrides.")
        }
        return await withCheckedContinuation { continuation in
            startupOverrideWaiters.append { outcome in continuation.resume(returning: outcome) }
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: timeout)
                self?.finishStartupOverrides(.refused("Timed out waiting for \(self?.choice.displayName ?? "the agent") to confirm its startup model/effort overrides."))
            }
        }
    }

    private func finishStartupOverrides(_ outcome: StartupOverrideOutcome) {
        guard startupOverrideOutcome == nil else { return }
        startupOverrideOutcome = outcome
        // Clear transient startup intent once settled so subsequent wakes and user chip edits use persisted choices.
        startupOverrides = nil
        let waiters = startupOverrideWaiters
        startupOverrideWaiters = []
        for waiter in waiters { waiter(outcome) }
    }

    /// The answer came after the command had stopped waiting for it.
    func hearAboutMachine(_ said: String) {
        _ = deliver(said, from: Self.codexAnswerSource, raw: "From Aere, not a message the person typed: " + said)
    }

    // MARK: What the agent's own reviewer held back (Codex in Auto, 2026-12-27)

    /// By request id. They wait like `ask_person`'s questions (`localQuestions` has them too): the agent works on without what was refused.
    private var heldBack: [String: AgentChatHeld] = [:]
    static let maxHeld = 5
    /// Allowed by the person, for the agent to hear before the next message. `row` says so in the chat.
    private var allowedHeld: [(approval: Data, row: Int, what: String)] = []
    /// The agent has taken a yes and not the message that goes with it.
    private var owesGoAhead = false
    /// The turn that starts is that message's.
    private var isGoAheadNext = false
    /// How often what was allowed was taken back.
    private var takeBacks = 0
    /// Hands yeses on. One at a time, so that nobody goes on before it is known what the agent took.
    private var passingOn: Task<Void, Never>?

    private func hold(_ new: AgentChatHeld) {
        if new.isWholeStep { notePermission(new.request, .refused) }
        guard !hasFailed else { return }
        // It tried the same once more: one card for it, which the person may be reading.
        if let same = heldBack.first(where: { $0.value.isSame(as: new) }) {
            heldBack[same.key]?.approval = new.approval
            return
        }
        guard permissionQueue.count < Self.maxQueuedPermissions else { return }
        if heldBack.count >= Self.maxHeld { dropHeld(permissionQueue.first { $0.isHeld }.map { [$0.id] } ?? []) }
        heldBack[new.request.id] = new
        localQuestions.insert(new.request.id)
        permissionQueue.append(new.request)
        if permissionQueue.count == 1 { onChange?(.permission) }
        ProjectCoordinator.permissionsChanged(self)
        ProjectSpaces.changed()
    }

    /// The person went on without them, or there are too many.
    private func dropHeld(_ ids: [String]) {
        guard !ids.isEmpty else { return }
        let shown = permissionQueue.first?.id
        permissionQueue.removeAll { ids.contains($0.id) }
        for id in ids {
            heldBack[id] = nil
            localQuestions.remove(id)
            ProjectCoordinator.noteAnswer(self, requestID: id, optionKind: "held")
        }
        if permissionQueue.first?.id != shown { onChange?(.permission) }
        ProjectCoordinator.permissionsChanged(self)
    }

    /// Codex takes the yes for that one thing and starts no turn for it: a message lets it try again.
    private func allow(_ held: AgentChatHeld) {
        let what = held.request.toolCall.title
        let row = placeAnswer(.notice(text: "Allowed once: \(what)", isProblem: false))
        allowedHeld.append((held.approval, row, what))
        let text = AgentChatHeld.goAhead
        // It hears both together: here in the running turn, else at the start of the message's own (`runTurn`).
        guard phase == .running, canSteer, !stopAskedThisTurn, let client else { return deliverOpenAnswers(text, raw: text) }
        let before = takeBacks
        Task { [weak self] in
            await self?.passOnAllowed(client)
            guard let self, self.takeBacks == before, self.owesGoAhead, !(self.isGoAheadNext && self.phase == .running),
                  !self.queuedMessages.contains(where: Self.goesAhead) else { return }
            self.owesGoAhead = false
            self.sendCardAnswer(text, raw: text, unlessTakenBackSince: before)
        }
    }

    /// The message about what was allowed, still in line.
    private static func goesAhead(_ message: (text: String, from: String?, forward: AgentPaneForward?, raw: String?)) -> Bool {
        message.from == codexAnswerSource && message.text == AgentChatHeld.goAhead
    }

    /// Stopped, deleted or handed to another agent: what the person allowed and the agent hasn't heard yet is gone, with its message.
    private func takeBackAllowed() {
        takeBacks += 1
        owesGoAhead = false
        forgetAllowed()
        queuedMessages.removeAll(where: Self.goesAhead)
    }

    /// The agent never heard of these: nor does the chat say that they are allowed.
    private func forgetAllowed() {
        for yes in allowedHeld {
            guard let index = entries.lastIndex(where: { $0.id == yes.row }) else { continue }
            entries[index].kind = .notice(text: "Taken back: \(yes.what)", isProblem: false)
            markDirty(index)
        }
        allowedHeld = []
    }

    private func passOnAllowed(_ client: any AgentChatClient) async {
        let earlier = passingOn
        let before = takeBacks
        let task = Task { [weak self] in
            await earlier?.value
            while let self, self.takeBacks == before, !self.allowedHeld.isEmpty {
                let approval = self.allowedHeld.removeFirst().approval
                do {
                    try await client.allowHeld(approval)
                    if self.takeBacks == before { self.owesGoAhead = true }
                } catch {
                    self.appendEntry(.notice(text: "\(self.choice.displayName) didn’t take that: \(Self.describe(error, agent: self.choice.displayName))", isProblem: true))
                }
            }
        }
        passingOn = task
        await task.value
    }

    // MARK: Questions the agent doesn't wait for (Codex outside its Plan mode, 2026-12-22)

    /// Questions of one `AgentChatEvent.asked` still in front of the person. Like `ask_person`'s they hold no turn: the
    /// message box stays, a turn's end leaves them, and the chat may rest.
    private struct OpenForm {
        var form: String
        var asked: AgentChatAsked
        var run: AgentChatQuestionRun
        /// The message they came in (`AgentPaneEntry.isOnCard`).
        var entry: Int
    }
    private var openForms: [String: OpenForm] = [:]
    /// The agent finished the message it was writing (`AgentChatEvent.messageEnded`): what comes next is another one.
    private var replyIsWhole = false
    /// The same for a message of the person's that it tells again.
    private var askedIsWhole = false
    /// (Play-test, #2354) What stands between the finished message and the next one when they share a row (no step or card
    /// came between them): a blank line, or "Starting now.All done." reads as one.
    private var gapBeforeNextMessage: String {
        guard replyIsWhole, !startsNewReply else { return "" }
        if !revealBacklog.isEmpty { return "\n\n" }
        guard case .agent = entries.last?.kind else { return "" }
        return "\n\n"
    }
    /// An answer was put above a message still being written: the one after it gets a row of its own.
    private var answeredWhileWriting = false

    /// Snapshot of waiting `openForms` for persistence, scrubbing sensitive (`hidesAnswer`) answers.
    func waitingOpenForms(in savedEntries: [AgentPaneEntry]) -> [ProjectChatRecord.SavedOpenForm] {
        let orderedKeys: [String] = permissionQueue.compactMap { request in
            guard localQuestions.contains(request.id), let form = request.form, openForms[form] != nil else { return nil }
            return form
        }
        var seen = Set<String>()
        var result: [ProjectChatRecord.SavedOpenForm] = []
        for key in orderedKeys where seen.insert(key).inserted {
            guard let open = openForms[key] else { continue }
            var answers = open.run.answers
            var asked = open.run.askedIndices
            for idx in open.asked.questions.indices where open.asked.questions[idx].hidesAnswer {
                answers[idx] = nil
                asked.remove(idx)
            }
            let entryIndex = ProjectChatStore.storedEntryIndex(for: open.entry, in: savedEntries)
            result.append(ProjectChatRecord.SavedOpenForm(
                id: open.asked.id,
                text: open.asked.text,
                questions: open.asked.questions,
                answers: answers,
                askedIndices: asked.sorted(),
                index: open.run.index,
                entryIndex: entryIndex
            ))
        }
        return result
    }

    /// Restores persisted `openForms` onto `openForms` + `permissionQueue` using the form-specific answer path.
    func restoreWaitingOpenForms(_ forms: [ProjectChatRecord.SavedOpenForm]) {
        guard phase != .closed, !hasFailed else { return }
        for saved in forms {
            let formKey = "asked-\(saved.id)"
            guard openForms[formKey] == nil,
                  !saved.questions.isEmpty,
                  localQuestions.count - heldBack.count < Self.maxLocalQuestions,
                  permissionQueue.count < Self.maxQueuedPermissions else { continue }
            let asked = AgentChatAsked(id: saved.id, questions: saved.questions, text: saved.text)
            var answers = saved.answers.count == asked.questions.count
                ? saved.answers
                : Array(repeating: nil, count: asked.questions.count)
            var askedSet = Set(saved.askedIndices.filter { asked.questions.indices.contains($0) })
            for idx in asked.questions.indices where asked.questions[idx].hidesAnswer {
                answers[idx] = nil
                askedSet.remove(idx)
            }
            // If an earlier secret/sensitive step was scrubbed before the saved cursor, rewind to it so the person
            // re-enters it instead of submitting the form with a silently skipped answer.
            let clampedIndex = asked.questions.indices.contains(saved.index) ? saved.index : 0
            let firstScrubbed = asked.questions.indices.first { asked.questions[$0].hidesAnswer && $0 < clampedIndex && !askedSet.contains($0) }
            let restoredIndex = firstScrubbed ?? clampedIndex
            let run = AgentChatQuestionRun(questions: asked.questions, answers: answers, asked: askedSet, index: restoredIndex)
                ?? AgentChatQuestionRun(asked.questions)
            var entryID = -1
            if let entryIndex = saved.entryIndex, entries.indices.contains(entryIndex),
               case .agent = entries[entryIndex].kind {
                entries[entryIndex].isOnCard = true
                entryID = entries[entryIndex].id
            }
            let open = OpenForm(form: formKey, asked: asked, run: run, entry: entryID)
            openForms[formKey] = open
            for idx in run.askedIndices.sorted() where asked.questions.indices.contains(idx) {
                let q = asked.questions[idx]
                guard !q.hidesAnswer else { continue }
                let words = answers[idx].map { q.shown($0).map { AgentAttentionCaption.singleLine($0, limit: 400) } }
                formAnswers[formKey, default: [:]][idx] = AgentPaneCard.Answered(
                    topic: AgentAttentionCaption.withoutMarks(AgentAttentionCaption.singleLine(q.header ?? q.text, limit: 1_200)),
                    words: words ?? [],
                    isSkipped: words == nil
                )
            }
            permissionQueue.append(openRequest(open))
            if permissionQueue.count == 1 { onChange?(.permission) }
        }
        if !forms.isEmpty {
            ProjectCoordinator.permissionsChanged(self)
            ProjectSpaces.changed()
        }
    }

    /// Puts the agent's questions on a card. False: they can't wait now (their message is shown as any other).
    private func ask(_ asked: AgentChatAsked) -> Bool {
        let form = "asked-\(asked.id)"
        guard openForms[form] == nil else { return true }
        guard localQuestions.count - heldBack.count < Self.maxLocalQuestions, permissionQueue.count < Self.maxQueuedPermissions else { return false }
        // The message is kept in its own row: the chat's words after a relaunch, and what the coordinator's tools read.
        revealAll()
        endStreamingReply()
        startsNewReply = true
        appendReply(Self.displayText(asked.text))
        endStreamingReply()
        startsNewReply = true
        guard let entry = entries.last, case .agent = entry.kind else { return false }
        entries[entries.count - 1].isOnCard = true
        let open = OpenForm(form: form, asked: asked, run: AgentChatQuestionRun(asked.questions), entry: entry.id)
        openForms[form] = open
        permissionQueue.append(openRequest(open))
        if permissionQueue.count == 1 { onChange?(.permission) }
        ProjectCoordinator.persist(self)
        ProjectCoordinator.permissionsChanged(self)
        ProjectSpaces.changed()
        return true
    }

    private func openRequest(_ open: OpenForm) -> AgentChatPermissionRequest {
        let id = "ask-\(UUID().uuidString.prefix(8).lowercased())"
        localQuestions.insert(id)
        return .asking(open.run.current, id: id, form: open.form)
    }

    /// Takes the answer to the form's question; the next one goes right to the front. True: that was the last.
    private func takeOpenAnswer(_ answer: AgentChatPermissionAnswer, in open: OpenForm) -> Bool {
        var open = open
        let step = open.run.take(answer)
        openForms[open.form] = open
        guard step == .ask else { return true }
        permissionQueue.insert(openRequest(open), at: 0)
        return false
    }

    /// The answers as one message, in Codex's own form: into the running turn (it may be waiting a little for them), else
    /// as the next one. Every question skipped: nothing to say.
    private func sendOpenAnswers(_ open: OpenForm) {
        guard let raw = open.asked.reply(open.run.answers), let text = AgentChatAsked.readable(raw) else {
            // No turn follows whose end would be told.
            if endWaitsForAnswer, phase == .ready, !needsAnswer { ProjectInbox.turnEnded(self, outcome: .finished) }
            // (2026-12-29) Nor one that would send a coordinator what waited meanwhile.
            else if isCoordinator, !needsAnswer, let project = projectSpaceID { ProjectInbox.coordinatorIsBack(in: project) }
            return
        }
        sendCardAnswer(text, raw: raw)
    }

    /// Into the running turn, else as the next message. `before`: it speaks of what was allowed, and goes nowhere once that was taken
    /// back since (`takeBacks`).
    private func sendCardAnswer(_ text: String, raw: String, unlessTakenBackSince before: Int? = nil) {
        guard phase == .running, canSteer, !stopAskedThisTurn, let client else {
            if before != nil { owesGoAhead = true }
            return deliverOpenAnswers(text, raw: raw)
        }
        // Here, where the person gave them: the agent may write on before it says it took them.
        let entry = placeAnswer(.user(text: text, context: nil), from: Self.codexAnswerSource, joinsTurn: true)
        Task { [weak self] in
            let outcome = await client.steer([.text(raw)])
            guard let self, outcome != .joinedTurn else { return }
            // That turn is over, or takes nothing: the next message, which has its own row.
            if let index = self.entries.firstIndex(where: { $0.id == entry }) {
                self.entries.remove(at: index)
                self.dirty = []
                self.needsReload = true
                self.scheduleFlush()
            }
            guard self.phase != .closed, before == nil || before == self.takeBacks else { return }
            if before != nil { self.owesGoAhead = true }
            self.deliverOpenAnswers(text, raw: raw)
        }
    }

    /// A row about the person's answer. The agent may be in the middle of a sentence (it waited for nobody): the row then
    /// goes above the text being written, not through it. Returns its id.
    @discardableResult
    func placeAnswer(_ kind: AgentPaneEntry.Kind, from: String? = nil, joinsTurn: Bool = false) -> Int {
        revealAll()
        finishActivity()
        let isWriting = entries.last?.isStreaming == true && !replyIsWhole
        appendEntry(kind)
        let end = entries.count - 1
        entries[end].from = from
        entries[end].joinedTurn = joinsTurn
        let id = entries[end].id
        if isWriting {
            entries.swapAt(end - 1, end)
            entries[end].isStreaming = true
            hasStreamingReply = true
            answeredWhileWriting = true
            markDirty(end - 1)
            markDirty(end)
        }
        ProjectCoordinator.persist(self)
        return id
    }

    private func deliverOpenAnswers(_ text: String, raw: String) {
        if !deliver(text, from: Self.codexAnswerSource, raw: raw) {
            appendEntry(.notice(text: hasFailed ? "Your answer couldn't be sent: this chat stopped." : "Your answer couldn't be sent.",
                                isProblem: true))
        }
    }

    /// The chat can't go on: its open questions leave the card.
    private func endOpenForms() {
        guard !openForms.isEmpty else { return }
        let ended = permissionQueue.filter { $0.form.map { openForms[$0] != nil } ?? false }
        permissionQueue.removeAll { request in ended.contains { $0.id == request.id } }
        localQuestions.subtract(ended.map(\.id))
        dropOpenForms()
        forgetForms()
        onChange?(.permission)
        for request in ended { ProjectCoordinator.noteAnswer(self, requestID: request.id, optionKind: "ended") }
        ProjectCoordinator.permissionsChanged(self)
    }

    /// What was asked and not answered is an ordinary message again.
    private func dropOpenForms() {
        for open in openForms.values {
            guard let index = entries.firstIndex(where: { $0.id == open.entry }) else { continue }
            entries[index].isOnCard = false
            markDirty(index)
        }
        openForms = [:]
    }

    private func turnEnded(_ reason: AgentChatStopReason) {
        guard phase == .running else { return }
        finishActivity()
        settleTurnTools(failed: reason != .endTurn)
        // (PR agent commands) A command that showed nothing ("/compact") still says it ran, with what changed.
        let command = commandTurn
        // A problem it reported (OpenCode's "Free usage limit reached.") isn't a quiet run either.
        let silent = command.map { command in
            !entries.contains(where: { entry in
                guard entry.id > command.entry else { return false }
                if case .notice(_, true) = entry.kind { return true }
                return Self.showsOutput(entry)
            })
        } ?? false
        switch reason {
        case .endTurn:
            AgentPaneSignInMemory.set(choice.kind, needsSignIn: false)   // It answered, so it's signed in.
            RemoteHostSignIns.shared.worked(choice.kind)
            if let command, silent {
                appendEntry(.notice(text: Self.commandRanLine(agent: choice.displayName, command: command.name,
                                                              contextBefore: command.contextBefore, contextAfter: usage.contextUsed,
                                                              contextSize: usage.contextSize), isProblem: false))
            }
        case .cancelled: appendEntry(.notice(text: Self.stoppedLine, isProblem: false))
        case .refusal: appendEntry(.notice(text: "The agent declined.", isProblem: true))
        case .maxTokens, .maxTurnRequests: appendEntry(.notice(text: "The agent hit its limit for one turn.", isProblem: true))
        }
        let outcome: TurnOutcome = switch reason {
        case .endTurn: .finished
        case .cancelled: stopAskedThisTurn ? .stopped : .finished
        case .refusal: .failed("The agent declined.")
        case .maxTokens, .maxTurnRequests: .failed("The agent hit its limit for one turn.")
        }
        // (A person's Stop doesn't take the message back: the agent has it.)
        settleMessage(arrived: reason == .endTurn || reason == .cancelled)
        // (Review) Only this turn's end, and only when it ended well, is kept from the coordinator.
        let quiet = command.map { $0.housekeeping || silent } ?? false
        endsQuietCommandTurn = quiet && outcome == .finished && !turnTookOverHold
        endTurn(outcome: outcome)
    }

    /// (PR agent commands) The slash command `text` runs, when it is one: "/name" (with or without arguments) for a name
    /// the agent listed, or a lone "/word" (an agent may run commands it doesn't list). Nil for anything else ("/ path"
    /// or "/usr/bin is…" aren't commands).
    static func commandName(_ text: String, among commands: [AgentChatCommand]) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("/") else { return nil }
        let word = trimmed.dropFirst().prefix { !$0.isWhitespace }
        guard !word.isEmpty, !word.contains("/") else { return nil }
        let name = String(word)
        if commands.contains(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) { return name }
        return trimmed.count == word.count + 1 ? name : nil
    }

    /// (PR agent commands, review) Commands that look after the chat itself, not the work: they never name the chat or
    /// reopen a resolved thread, and the coordinator doesn't hear of them. Any other command ("/review the login page",
    /// a skill such as "/fix-issue 42") is work like any message, unless it showed nothing.
    static let housekeepingCommands: Set<String> = [
        "compact", "clear", "context", "cost", "usage", "model", "models", "help", "status", "mcp", "permissions",
        "config", "settings", "doctor", "export", "version", "theme", "vim", "keybindings", "memory", "agents", "hooks",
        "login", "logout", "resume", "rewind", "statusline", "terminal-setup", "privacy-settings", "release-notes",
        "upgrade", "effort", "fast", "skills", "tools", "sessions", "new", "share", "unshare", "fork",
    ]
    static func isHousekeepingCommand(_ name: String) -> Bool { housekeepingCommands.contains(name.lowercased()) }

    /// The agent did or said something after the last message.
    private var hasAnswerToLastMessage: Bool {
        pendingRevealCharacters > 0 || entries.reversed().prefix { if case .user = $0.kind { false } else { true } }.contains(where: Self.showsOutput)
    }

    /// A row that shows something the agent did or said (not the person's message, not Aere's own line).
    private static func showsOutput(_ entry: AgentPaneEntry) -> Bool {
        switch entry.kind {
        case .agent, .activity, .card: return true
        case .user, .notice: return false
        }
    }

    /// (PR agent commands) The line after a command that showed nothing: "OpenCode ran /compact." plus the context it
    /// left when the agent reported it ("Context: 40k → 12k of 1M tokens.").
    static func commandRanLine(agent: String, command: String, contextBefore: Int?, contextAfter: Int?, contextSize: Int?) -> String {
        var line = "\(agent) ran /\(command)."
        guard let after = contextAfter else { return line }
        let size = contextSize.map { " of \(AgentInkwell.count($0))" } ?? ""
        if let before = contextBefore, before != after {
            line += " Context: \(AgentInkwell.count(before)) → \(AgentInkwell.count(after))\(size) tokens."
        } else if contextBefore == nil {
            line += " Context: \(AgentInkwell.count(after))\(size) tokens."
        }
        return line
    }

    /// (Coordinator inbox) How a turn ended, for the coordinator's card and note.
    enum TurnOutcome: Equatable { case finished, stopped, failed(String) }

    /// The message its agent refused because it isn't signed in. The phone it is from sends it again.
    private var refusedSignedOut: String?

    /// What was written on another device waits here because its agent couldn't start signed out.
    var waitsForSignIn: Bool {
        !unsentFromAfar.isEmpty && entries.suffix(6).contains { if case .notice(let text, _) = $0.kind { text.hasPrefix("\(choice.displayName) isn't signed in.") } else { false } }
    }

    private func turnFailed(_ error: Error) {
        guard phase == .running else { return }
        finishActivity()
        settleTurnTools(failed: true)
        let text: String
        if case .notSignedIn(let said) = error as? AgentChatError, choice.kind == .claude, Self.saysSignedOut(said) {
            // (2026-12-16) Claude Code starts signed out and says "Authentication required" only now: the same plain line
            // and Settings link as a start that failed for it. Only Claude Code (seen doing it), and only when its words
            // are about signing in: a bare -32000 or another service's 401 keeps the agent's own words.
            AgentPaneSignInMemory.messageNeedsSignIn(choice.kind)
            if AgentCredentials.isRealApp { AgentPaneSignInMemory.ask(choice.kind) }
            refusedSignedOut = entries.last { if case .user = $0.kind { $0.from == nil } else { false } }.flatMap { if case .user(let text, _) = $0.kind { text } else { nil } }
            text = Self.signedOutLine(choice.displayName, goesOn: entries.contains(where: Self.showsOutput))
        } else {
            text = Self.describe(error, agent: choice.displayName)
        }
        // The agent often reports the same error twice (an error event, then the failed turn): show it once.
        var repeated = false
        if case .notice(let last, true)? = entries.last?.kind {
            repeated = last == text || last == AgentAttentionCaption.singleLine(text, limit: 300)
        }
        if !repeated { appendEntry(.notice(text: text, isProblem: true)) }
        settleMessage(arrived: false)
        endTurn(outcome: .failed(AgentAttentionCaption.singleLine(text, limit: 300)))
    }

    private func endTurn(outcome: TurnOutcome) {
        revealAll()
        endStreamingReply()
        // (2026-12-14) The monitor stops saying what the agent was doing (its session, and the command line its agent used).
        if let id = openSessionID { AgentAttentionModel.shared.turnEnded(id) }
        if let pid = agentProcessIdentifier {
            for entry in AgentMonitorCenter.shared.entries where AgentSessionCallers.session(entry.sessionID, wasStartedUnder: pid) {
                AgentAttentionModel.shared.turnEnded(entry.sessionID)
            }
        }
        turnStartedAt = nil
        lastTurnEndedAt = Date()
        // An agent may also say what went wrong and then end its turn as usual.
        if case .failed(let why) = outcome { turnProblem = why } else if outcome == .finished, case .notice(let why, true)? = entries.last?.kind { turnProblem = why } else { turnProblem = nil }
        lastTurnWentWell = outcome == .finished && turnProblem == nil
        lastTurnFailed = turnProblem != nil
        if outcome == .finished, backgroundTasks > 0, projectSpaceID != nil, !isCoordinator {
            backgroundHold = .waiting
            // What comes out of the background is news of its own, also when this turn reported.
            wordsAtReportedHold = (reportedThisTurn, ProjectInbox.lastWords(of: self))
            reportedThisTurn = false
            startBackgroundTimer()
        }
        let waitsForBackground = isWorkingInBackground
        // (2026-12-29) What a coordinator writes while other threads still work is folded: nothing to look at yet.
        let isFolded = isCoordinator && lastTurnWentWell && entries.last { switch $0.kind { case .agent, .user: true; default: false } }.map { last in
            last.foldsAnswer || ProjectNoteLine.foldedAnswers(entries).contains(last.id)
        } ?? false
        if !isOnScreen(), !waitsForBackground, !isFolded { hasUnseenFinish = true }
        releaseSlot()
        cancelAllPermissions(client)
        // (2026-12-13) The chooser's "2 h ago" counts from the last turn, not the chat's start.
        if !isSetAside, let agentSessionID {
            if let last = AgentPaneLastChat.load(), last.sessionID == agentSessionID { AgentPaneLastChat.save(last) }
            else { AgentPaneRecentChats.used(standsInFor?.id ?? agentSessionID, kind: listedKind) }
        }
        // (Queueing) What the person queued goes on the way their harness does it (sent once the chat is ready).
        settleQueueAfterTurn(outcome)
        if case .failed = outcome { holdQueueForNextMessage = true }
        if phase == .running { setPhase(.ready) }
        // (PR 2) The agent's own turn started during ours (Codex's goal turn, begun as "/goal …" was answered): what
        // it says next is a reply of its own, not more of this turn's answer.
        if agentInTurn { startsNewReply = true }
        if !isSetAside, outcome == .finished, commandTurn?.housekeeping != true, !endsQuietCommandTurn {
            let changed = tokenLedger.finishTurn(
                agent: choice.kind.rawValue,
                model: tokenModelLabel,
                sessionID: agentSessionID,
                turnTokens: turnTokensReportedThisTurn,
                turnModels: turnModelsReportedThisTurn,
                cumulativeGrew: cumulativeGrewThisTurn,
                countsIfUnreported: true
            )
            if changed {
                onChange?(.usage)
                if projectSpaceID != nil { ProjectSpaces.changed() }
            }
        }
        cumulativeGrewThisTurn = false
        turnTokensReportedThisTurn = nil
        turnModelsReportedThisTurn = []
        ProjectCoordinator.persist(self)
        if let fork = forkedTo {
            forkedTo = nil
            handOverFork(fork)
        }
        lastEndedTurnWasQuietCommand = endsQuietCommandTurn
        commandTurn = nil
        // (Set aside for another agent: the thread goes on with that one.)
        if !waitsForBackground, !isSetAside { ProjectInbox.turnEnded(self, outcome: outcome) }
        endsQuietCommandTurn = false
    }

    /// The agent said what it still does outside a prompt (`fromClient: false` for the inactivity watchdog).
    private func backgroundChanged(tasks: Int, inTurn: Bool, fromClient: Bool = true) {
        if !fromClient && backgroundStopPending {
            // Inactivity timeout must not settle a pending Stop without client completion.
            return
        }
        // (PR 2) A turn the agent starts on its own (Codex working toward a /goal) answers in a reply of its own. Not
        // while our own turn runs: Claude Code says it's in a turn for every prompt too, and its reply stays one row.
        // (Review) Also once this turn's end marker came, though its answer isn't handled yet: the goal's turn follows.
        let wasBackgroundWorking = backgroundTasks > 0 || agentInTurn
        if inTurn, !agentInTurn, phase != .running || turnEndedEarly { startsNewReply = true }
        if backgroundTasks > 0, tasks == 0 { backgroundEndedAt = .now }
        backgroundTasks = tasks
        if agentInTurn, !inTurn { lastWordsAt = nil }
        agentInTurn = inTurn
        let isBackgroundWorking = backgroundTasks > 0 || agentInTurn
        if phase == .ready { scheduleRest() }
        if wasBackgroundWorking != isBackgroundWorking {
            ProjectSpaces.activityChanged(for: self, force: true)
        } else if isBackgroundWorking && phase == .ready {
            ProjectSpaces.activityChanged(for: self)
        }
        if fromClient, backgroundStopPending, tasks == 0, !inTurn, backgroundHold == .none, phase == .ready || phase == .resting {
            backgroundStopPending = false
            finishActivity()
            settleTurnTools(failed: true)
            onChange?(.phase)
            ProjectSpaces.changed()
            return
        }
        guard backgroundHold != .none, phase == .ready || phase == .resting else { return }
        guard tasks == 0, !inTurn else {
            backgroundSettling?.cancel()
            backgroundSettling = nil
            return
        }
        backgroundSettling?.cancel()
        backgroundSettling = Task { [weak self] in
            try? await Task.sleep(for: Self.backgroundSettle)
            guard !Task.isCancelled else { return }
            self?.backgroundWorkEnded()
        }
    }

    /// Nothing runs any more and the agent has said its last word: the thread finished now.
    private func backgroundWorkEnded() {
        guard backgroundHold != .none else { return }
        let stopped = backgroundStopPending
        endBackgroundHold()
        lastTurnEndedAt = Date()
        tellAboutBackground(stopped ? .stopped : .none)
        ProjectCoordinator.persist(self)
        if phase == .ready { scheduleRest() }
    }

    private func startBackgroundTimer(_ wait: Duration? = nil) {
        let wait = wait ?? Self.maxBackgroundWait
        backgroundTimer?.cancel()
        backgroundTimer = Task { [weak self] in
            try? await Task.sleep(for: wait)
            guard !Task.isCancelled else { return }
            self?.backgroundWaitIsOver()
        }
    }

    private func backgroundWaitIsOver() {
        guard backgroundHold == .waiting else { return }
        guard backgroundTasks > 0 else {
            // Nothing runs any more. Either the agent still writes about it (`watchAgentTurn` ends that when it goes
            // quiet), or it's done.
            if agentInTurn { startBackgroundTimer(Self.agentTurnStaleAfter) } else { backgroundWorkEnded() }
            return
        }
        backgroundHold = .overdue
        tellAboutBackground(.running)
    }

    /// The project hears how the background work of a thread stands, unless the thread's own report said it already.
    private func tellAboutBackground(_ left: ProjectInbox.BackgroundWork) {
        finishActivity()
        revealAll()
        if !isOnScreen() { hasUnseenFinish = true }
        onChange?(.phase)
        let nothingNew = left != .stopped && wordsAtReportedHold.reported && ProjectInbox.lastWords(of: self) == wordsAtReportedHold.words
        if nothingNew { reportedThisTurn = true }
        ProjectInbox.turnEnded(self, outcome: .finished, background: left)
    }

    /// The agent says it's in a turn of its own: that holds until it says otherwise, or goes quiet for too long.
    private func watchAgentTurn() {
        agentTurnWatch?.cancel()
        agentTurnWatch = Task { [weak self] in
            while !Task.isCancelled {
                guard let self, self.agentInTurn, self.phase == .ready else { return }
                let limit = self.hasOpenStep ? Self.maxBackgroundWait : Self.agentTurnStaleAfter
                let left = limit - (ContinuousClock.now - self.lastEventAt)
                if left <= .zero {
                    self.backgroundChanged(tasks: self.backgroundTasks, inTurn: false, fromClient: false)
                    return
                }
                // Short sleeps: a step can end in between, and the shorter limit counts then.
                try? await Task.sleep(for: min(left, Self.agentTurnStaleAfter))
            }
        }
    }

    /// A step since the last message still runs (a long command the agent waits for sends nothing meanwhile).
    private var hasOpenStep: Bool {
        for entry in entries.reversed() {
            if Self.startsTurn(entry) { return false }
            if case .activity(let activity) = entry.kind,
               activity.tools.contains(where: { $0.status == .pending || $0.status == .inProgress }) { return true }
        }
        return false
    }

    private func endBackgroundHold() {
        backgroundTimer?.cancel()
        backgroundTimer = nil
        backgroundSettling?.cancel()
        backgroundSettling = nil
        backgroundHold = .none
        backgroundStopPending = false
    }

    // MARK: Settings (model, mode, thinking)

    static func rememberedKey(_ kind: AgentPaneAgentKind, _ optionID: String) -> String {
        "aere.agentPane.option.\(kind.rawValue).\(optionID)"
    }

    /// (Instant agent switch) The settings the chips show: the agent's own list with picks on their way applied; while it
    /// starts and hasn't listed them yet, the list it sent last time as this chat will have it (`AgentPaneOptionsMemory`).
    var shownOptions: [AgentChatConfigOption] {
        if configOptions.isEmpty {
            // (Review) Also until the first list is handled once the chat is ready (its event can come a moment later).
            guard beforeFirstList else { return [] }
            var picks = pendingPicks
            let list = AgentPaneOptionsMemory.last(for: choice.kind)
            if let ours = projectModel(in: list), picks[ours.id] == nil { picks[ours.id] = ours.value }
            if let effort = projectEffort(in: list, forModel: projectModel(in: list)?.value), picks[effort.id] == nil { picks[effort.id] = effort.value }
            if let mode = reopenedMode(in: list), picks[mode.id] == nil { picks[mode.id] = mode.value }
            return AgentPaneOptionsMemory.predicted(for: choice.kind, picks: picks, mustAsk: mustAsk(in: list))
        }
        var list = configOptions
        // While it reopens a session, an agent can list a part of its settings first (Claude Code: without its modes): the
        // mode shown before stays until the whole list comes, so its button doesn't go and come back.
        if phase == .starting, AgentPanePermissionDefault.option(in: list) == nil,
           var mode = AgentPanePermissionDefault.option(in: AgentPaneOptionsMemory.last(for: choice.kind)) {
            let own = reopenedMode(in: [mode])?.value ?? writtenSessionID.flatMap { AgentChatModes.mode(of: $0, kind: choice.kind) }
            if let own, mode.choices.contains(where: { $0.value == own }) { mode.currentValue = own }
            list.append(mode)
        }
        list = AgentPaneOptionsMemory.applying(pendingPicks, to: list)
        if let held = deferredEffortDisplay {
            if let index = list.firstIndex(where: { $0.id == held.id }) {
                if !AgentPaneOptionsMemory.isValid(held.currentValue, for: list[index]) {
                    list[index] = held
                }
            } else if !list.contains(where: \.isEffort) {
                list.append(held)
            }
        }
        return AgentPaneOptionsMemory.saysPayLater(choice.kind) && !hasSaidWhoPays ? AgentPaneOptionsMemory.paying(list, for: choice.kind) : list
    }

    /// An agent began this chat, or somebody on a phone: that new chats here start in a mode that asks nothing isn't meant for it.
    var isBegunElsewhere = false

    /// Whether this chat may not start in a mode that asks nothing, though the person's new chats with this agent do. One that is
    /// opened again may when it was in that very mode.
    func mustAsk(in options: [AgentChatConfigOption]) -> Bool {
        if isBegunElsewhere { return true }
        // (Also when the agent couldn't open it again and began a new one: it is the same chat to the person.)
        guard let resume else { return false }
        guard let option = AgentPanePermissionDefault.option(in: options), let last = AgentChatModes.mode(of: resume.id, kind: choice.kind) else { return true }
        return last != AgentPanePermissionDefault.usual(for: choice.kind, in: option)
    }

    /// The settings shown are last time's, until the agent lists its own (tests).
    var showsRememberedOptions: Bool { configOptions.isEmpty && !shownOptions.isEmpty }

    /// The option the composer's model pill shows (category `model`).
    var modelOption: AgentChatConfigOption? { shownOptions.first(where: \.isModel) }
    /// The permission mode (the agent's `mode` setting), for the permission pill.
    var permissionOption: AgentChatConfigOption? { AgentPanePermissionDefault.option(in: shownOptions) }
    /// Every other option (thinking, …), for the options menu.
    var otherOptions: [AgentChatConfigOption] {
        let shown = shownOptions
        let permission = AgentPanePermissionDefault.option(in: shown)?.id
        return shown.filter { !$0.isModel && $0.id != permission }
    }

    /// (Project models) The model this chat's project wants it on, when the agent's `options` offer it: the coordinator's,
    /// or a thread's own pick, else the threads'. Nil outside projects, and when the project has no say.
    private func projectModel(in options: [AgentChatConfigOption]) -> (id: String, value: String)? {
        guard let projectSpaceID, model == nil, let option = options.first(where: \.isModel) else { return nil }
        // Explicit MCP startup model override never silently falls back to project defaults.
        if let requested = startupOverrides?.model {
            return AgentPaneOptionsMemory.isValid(requested, for: option) ? (option.id, requested) : nil
        }
        if !isCoordinator, let pickedModel, AgentPaneOptionsMemory.isValid(pickedModel, for: option) { return (option.id, pickedModel) }
        return ProjectModels.model(for: isCoordinator ? .coordinator : .thread, choice.kind, in: projectSpaceID, from: option)
            .map { (option.id, $0) }
    }

    /// (Project models) The effort this chat's project wants on the active (or target) model, when the harness's live
    /// options offer it. Returns nil outside projects, when unset, or when the model doesn't support that value.
    private func projectEffort(in options: [AgentChatConfigOption], forModel modelValue: String? = nil) -> (id: String, value: String)? {
        guard let projectSpaceID, model == nil, let effortOpt = options.first(where: \.isEffort) else { return nil }
        let activeModel = modelValue
            ?? options.first(where: \.isModel)?.currentValue
            ?? ProjectModels.effectiveModelValue(for: isCoordinator ? .coordinator : .thread, choice.kind, in: projectSpaceID)
        if let overrides = startupOverrides, let requestedEffort = overrides.effort {
            guard activeModel == overrides.effortTargetModel,
                  AgentPaneOptionsMemory.isValid(requestedEffort, for: effortOpt) else { return nil }
            return (effortOpt.id, requestedEffort)
        }
        if !isCoordinator, let pickedEffort, let pickedEffortModel,
           activeModel == pickedEffortModel,
           AgentPaneOptionsMemory.isValid(pickedEffort, for: effortOpt) {
            return (effortOpt.id, pickedEffort)
        }
        guard let activeModel else { return nil }
        return ProjectModels.effort(for: isCoordinator ? .coordinator : .thread, choice.kind, model: activeModel,
                                    in: projectSpaceID, from: effortOpt)
            .map { (effortOpt.id, $0) }
    }

    /// Returns the harness-reported default effort specifically confirmed for `modelValue` when clearing a custom project effort.
    private func defaultEffortReset(in options: [AgentChatConfigOption], forModel modelValue: String?) -> (id: String, value: String)? {
        guard projectSpaceID != nil, model == nil, let effortOpt = options.first(where: \.isEffort) else { return nil }
        let targetModel = modelValue ?? options.first(where: \.isModel)?.currentValue
        guard let targetModel, !targetModel.isEmpty else { return nil }
        if let reported = options.first(where: \.isModel)?.choices.first(where: { $0.value == targetModel })?.defaultEffort,
           AgentPaneOptionsMemory.isValid(reported, for: effortOpt) {
            return (effortOpt.id, reported)
        }
        if let confirmed = AgentPaneOptionsMemory.confirmedDefaultEffort(for: choice.kind, model: targetModel),
           AgentPaneOptionsMemory.isValid(confirmed, for: effortOpt) {
            return (effortOpt.id, confirmed)
        }
        return nil
    }

    /// (Project models) A model change waits for the agent: another change is on its way, or it is starting or queued.
    private var takesProjectModelLater = false
    private var clearsProjectEffortLater = false

    /// (Project models) The model (or effort) this chat should be on changed (the project's setting, or this thread's pick):
    /// it is used from the next message on. Resting, it shows now and is set when the chat wakes. `onRefusal`: the agent said no.
    func takeProjectModel(onRefusal: (() -> Void)? = nil, clearingEffort: Bool = false) {
        // No say any more (an agent without Automatic): what a new chat with this agent would use.
        let usual = AgentPaneOptionsMemory.predicted(for: choice.kind).first(where: \.isModel).map { (id: $0.id, value: $0.currentValue) }
        guard model == nil, let ours = projectModel(in: shownOptions) ?? usual else { return }
        // Taken once that is over (`setPhase`, or the other change's end), so the newest choice wins.
        takesProjectModelLater = changingOption != nil || phase == .waiting || (phase == .starting && !beforeFirstList)
        if clearingEffort { clearsProjectEffortLater = true }
        if !takesProjectModelLater {
            let shouldResetEffort = clearingEffort || clearsProjectEffortLater
            clearsProjectEffortLater = false
            let modelMatches = configOptions.first(where: { $0.id == ours.id })?.currentValue == ours.value
            if modelMatches {
                if let effort = projectEffort(in: configOptions, forModel: ours.value) {
                    if configOptions.first(where: { $0.id == effort.id })?.currentValue != effort.value {
                        changeOption(effort.id, value: effort.value, keeps: false)
                    }
                } else if shouldResetEffort,
                          let reset = defaultEffortReset(in: configOptions, forModel: ours.value),
                          configOptions.first(where: { $0.id == reset.id })?.currentValue != reset.value {
                    changeOption(reset.id, value: reset.value, keeps: false)
                }
            } else {
                if beforeFirstList { pendingPicks[ours.id] = nil }  // the box already shows the project's
                changeOption(ours.id, value: ours.value, keeps: false, onRefusal: onRefusal,
                             reconcileProjectEffort: true, clearingProjectEffort: shouldResetEffort)
            }
        }
        onChange?(.options)
    }

    /// (Project models) A thread's own pick (nil: back to the project's model for threads), saved with the thread.
    func setPickedModel(_ value: String?) {
        guard pickedModel != value else { return }
        pickedModel = value
        changedSinceRestored = true
        ProjectCoordinator.persist(self)
    }

    /// Per-thread effort override bound to `modelValue` (nil: back to the project's default effort), saved with the thread.
    func setPickedEffort(_ value: String?, forModel modelValue: String? = nil) {
        let boundModel = value == nil ? nil : modelValue
        guard pickedEffort != value || pickedEffortModel != boundModel else { return }
        pickedEffort = value
        pickedEffortModel = boundModel
        changedSinceRestored = true
        ProjectCoordinator.persist(self)
    }

    /// Changes one of the agent's settings, as the person asked. Model and thinking are remembered for this agent's next
    /// chats; the permission mode is per chat (new chats start in Settings' default). (Project models) A project chat's
    /// model is the project's setting (its coordinator's chip) or this thread's own, and never the other chats'.
    func setOption(_ id: String, value: String) {
        // Isolate MCP startup effort overrides: only threads that already carry a per-thread effort override keep chip
        // edits scoped to the thread; ordinary project threads retain the existing `keeps: true` path.
        let hasEffortOverride = !isCoordinator && (pickedEffort != nil || startupOverrides?.effort != nil)
        if projectSpaceID != nil, hasEffortOverride, model == nil,
           let option = shownOptions.first(where: { $0.id == id }), option.isEffort,
           AgentPaneOptionsMemory.isValid(value, for: option) {
            let beforeEffort = pickedEffort
            let beforeModel = pickedEffortModel
            let activeModel = shownOptions.first(where: \.isModel)?.currentValue
            startupOverrides?.effort = nil
            startupOverrides?.effortTargetModel = nil
            setPickedEffort(value, forModel: activeModel)
            return changeOption(id, value: value, keeps: false, onRefusal: { [weak self] in
                if self?.pickedEffort == value { self?.setPickedEffort(beforeEffort, forModel: beforeModel) }
            })
        }
        guard let project = projectSpaceID, model == nil, let option = shownOptions.first(where: { $0.id == id }), option.isModel else {
            return changeOption(id, value: value, keeps: true)
        }
        guard AgentPaneOptionsMemory.isValid(value, for: option) else { return }
        let kind = choice.kind
        // Kept first, also when it is the model shown already: picked, it stays when a newer one comes out.
        if isCoordinator {
            let before = ProjectModels.picked(.coordinator, kind, in: project)
            ProjectModels.pick(value, for: .coordinator, kind, in: project)
            takeProjectModel { ProjectModels.putBack(before, insteadOf: value, for: .coordinator, kind, in: project) }
        } else {
            let before = pickedModel
            setPickedModel(value)
            takeProjectModel { [weak self] in if self?.pickedModel == value { self?.setPickedModel(before) } }
        }
    }

    /// `keeps`: remembered for this agent's next chats (never the permission mode, or a project chat's model).
    private func changeOption(_ id: String, value: String, keeps: Bool, onRefusal: (() -> Void)? = nil,
                              reconcileProjectEffort: Bool = false, clearingProjectEffort: Bool = false) {
        let (kind, isInProject) = (choice.kind, projectSpaceID != nil)
        func keep(_ option: AgentChatConfigOption) {
            guard keeps, option.category != "mode", !(option.isModel && isInProject) else { return }
            AereSettings.shared.defaults.set(value, forKey: Self.rememberedKey(kind, option.id))
        }
        /// A mode picked while no agent runs is the chat's too when it never starts again before Aere quits.
        func keepPick(_ option: AgentChatConfigOption) {
            guard option.id == permissionOption?.id, let session = writtenSessionID ?? resume?.id, !reopenFailed else { return }
            AgentChatModes.set(value, of: session, kind: kind)
        }
        // Whichever mode the person picks, the chat no longer waits for the one it was in.
        if id == permissionOption?.id { (owedMode, modeToStartIn, modePickedMeanwhile) = (nil, nil, value) }
        if deferredEffortDisplay?.id == id || modelOption?.id == id { deferredEffortDisplay = nil }
        // (Instant agent switch) Picked from last time's list while the agent starts: kept, shown, and applied with the
        // remembered picks once the agent lists its settings.
        if beforeFirstList, changingOption == nil,
           let option = shownOptions.first(where: { $0.id == id }), option.currentValue != value,
           AgentPaneOptionsMemory.isValid(value, for: option) {
            pendingPicks[id] = value
            keepPick(option)
            onChange?(.options)
            return
        }
        // (Project models) Resting: shown now, and set when it wakes. (A pick here used to do nothing.)
        // So is one made while its agent comes back (the first thing one does after an update: pick the new model).
        if phase == .resting || isWakingUp, let option = shownOptions.first(where: { $0.id == id }), option.currentValue != value,
           AgentPaneOptionsMemory.isValid(value, for: option) {
            pendingPicks[id] = value
            if isWakingUp {
                pickedWhileWaking[id] = value
                repicked.insert(id)
            }
            keep(option)
            keepPick(option)
            onChange?(.options)
            return
        }
        // (Review) Against what the chips show: a pick still on its way (`pendingPicks`) is replaced by this one.
        guard let client, phase == .ready || phase == .running, changingOption == nil,
              let option = shownOptions.first(where: { $0.id == id }), option.currentValue != value else { return }
        // (Review) Already the agent's value, and no other pick on its way that would land after this one: nothing to send.
        let onItsWay = pendingPicks.removeValue(forKey: id) != nil
        if !onItsWay, configOptions.first(where: { $0.id == id })?.currentValue == value {
            onChange?(.options)
            keep(option)
            return
        }
        (changingOption, changingValue) = (id, value)
        onChange?(.options)
        changes += 1
        let agentName = choice.displayName, change = changes
        Task { [weak self] in
            do {
                let updated = try await client.setConfigOption(id, value: value)
                // (The chat rests: it is set when it wakes, `closeForRest`.)
                if let self, self.changes != change { return keep(option) }
                if !updated.isEmpty {
                    self?.configOptions = updated
                    AgentPaneOptionsMemory.remember(updated, for: kind, asDefaults: false, expectedGeneration: self?.optionsGeneration)
                    if let self, reconcileProjectEffort,
                       updated.first(where: { $0.id == id })?.currentValue == value {
                        let targetEffort: (id: String, value: String)? =
                            self.projectEffort(in: updated, forModel: value)
                            ?? (clearingProjectEffort ? self.defaultEffortReset(in: updated, forModel: value) : nil)
                        if let effort = targetEffort,
                           updated.first(where: { $0.id == effort.id })?.currentValue != effort.value,
                           let afterEffort = try? await client.setConfigOption(effort.id, value: effort.value),
                           !afterEffort.isEmpty {
                            self.configOptions = afterEffort
                            AgentPaneOptionsMemory.remember(afterEffort, for: kind, asDefaults: false, expectedGeneration: self.optionsGeneration)
                        }
                    }
                }
                keep(option)
            } catch {
                if let self, self.changes != change { return keep(option) }
                onRefusal?()
                self?.appendEntry(.notice(text: "Couldn't change \(option.name): \(Self.describe(error, agent: agentName))", isProblem: true))
            }
            self?.changingOption = nil
            self?.changingValue = nil
            self?.onChange?(.options)
            if self?.takesProjectModelLater == true { self?.takeProjectModel() }
        }
    }

    /// The first time the agent lists its settings, the person's earlier picks for this agent are applied (when the
    /// agent still offers them).
    /// `knownMode`: the mode setting it listed in an earlier chat.
    /// `knownEfforts`: effort settings cached before `remember` updated the store with this session's initial list.
    private func applyRememberedOptions(knownMode: AgentChatConfigOption?, knownEfforts: [AgentChatConfigOption] = []) {
        let modeOption = AgentPanePermissionDefault.option(in: configOptions), isFirst = !appliedRememberedOptions
        guard isFirst || (!appliedMode && modeOption != nil), let client else { return }
        appliedRememberedOptions = true
        appliedMode = modeOption != nil
        if isFirst, let overrides = startupOverrides, overrides.model != nil || overrides.effort != nil {
            let generation = clientGeneration
            let modeID = modeOption?.id
            let modeDefault = modeOption.flatMap { option in
                AgentPanePermissionDefault.usual(for: choice.kind, in: option, mustAsk: mustAsk(in: configOptions))
                    .flatMap { $0 != option.currentValue ? (option.id, $0) : nil }
            }
            Task { @MainActor [weak self] in
                guard let self else { return }
                await self.applyExplicitStartupOverrides(overrides, in: self.configOptions, modeDefault: modeDefault,
                                                         modeID: modeID, client: client, generation: generation)
            }
            return
        }
        // (A later list that is the first with modes: only the mode is new.)
        let options = isFirst ? configOptions : [modeOption].compactMap { $0 }
        // Remembered model/thinking picks and Settings' permission mode (`AgentPaneOptionsMemory.startingPicks`), then
        // (Instant agent switch) whatever was picked in the box before the agent answered.
        let mustAsk = mustAsk(in: configOptions)
        var picks = AgentPaneOptionsMemory.startingPicks(for: choice.kind, in: options, mustAsk: mustAsk)
        let pickedProjectModel = projectModel(in: options)
        if let ours = pickedProjectModel { picks[ours.id] = ours.value }
        // Project effort overrides any standalone-chat remembered effort (applied after model switch so live choices match the model).
        let targetModelForEffort = pickedProjectModel?.value ?? options.first(where: \.isModel)?.currentValue
        if let effort = projectEffort(in: options, forModel: targetModelForEffort) {
            picks[effort.id] = effort.value
        } else if projectSpaceID != nil, let effortID = options.first(where: \.isEffort)?.id {
            // Never leak a standalone-chat effort into a project chat that uses default/model-default effort.
            picks[effortID] = nil
        }
        // The agent went back to a mode that never asks, and nothing here says another one: as a new chat of its.
        let neverAsks = modeOption.map { mode in
            guard resume != nil, !reopenFailed, AgentPanePermissionDefault.reopened(mode.currentValue, in: mode) == nil else { return false }
            return mustAsk || mode.currentValue != AgentPanePermissionDefault.usual(for: choice.kind, in: mode)
        } ?? false
        if neverAsks, let modeOption, picks[modeOption.id] == nil {
            let last = AgentPanePermissionDefault.option(in: AgentPaneOptionsMemory.last(for: choice.kind))?.currentValue
            picks[modeOption.id] = last.flatMap { AgentPanePermissionDefault.reopened($0, in: modeOption) }
                ?? AgentPanePermissionDefault.ask.match(modeOption)
        }
        if let mode = reopenedMode(in: options) { picks[mode.id] = mode.value }
        // (A chat that rested: the modes came so late that a message already went.)
        if let modeOption, let owedMode { picks[modeOption.id] = owedMode }
        for (id, value) in pendingPicks where options.first(where: { $0.id == id }).map({ AgentPaneOptionsMemory.isValid(value, for: $0) }) ?? false {
            picks[id] = value
        }
        var wanted = options.compactMap { option -> (String, String)? in
            guard let value = picks[option.id], value != option.currentValue, AgentPaneOptionsMemory.isValid(value, for: option)
            else { return nil }
            return (option.id, value)
        }
        // Apply model first because changing models on Codex / ACP can change (or remove) supported effort choices.
        // Never queue an effort validated only against the initial model alongside a model switch — re-read and validate
        // effort only AFTER the harness confirms the target model.
        let modelOptionID = options.first(where: \.isModel)?.id
        let cachedEffortIDs = Set((knownEfforts + AgentPaneOptionsMemory.last(for: choice.kind).filter(\.isEffort)).map(\.id))
        let effortOptionIDs = Set(options.filter(\.isEffort).map(\.id)).union(cachedEffortIDs)
        let switchesModel = modelOptionID.map { id in wanted.contains { $0.0 == id } } ?? false
        // Capture effort intent BEFORE initial-model filtering so equal, disjoint, or absent initial effort
        // options stay visually held until the target model switch confirms and effort is reconciled.
        var explicitStandaloneEffortValue: String?
        var rememberedStandaloneEffortFallback: String?
        var deferredEffortValues: [String: String] = [:]
        var heldEffortDisplay: AgentChatConfigOption?
        if switchesModel {
            let targetModelValue = modelOptionID.flatMap { id in wanted.first { $0.0 == id }?.1 }
            let cachedEffort = targetModelValue.flatMap { AgentPaneOptionsMemory.effortOption(for: choice.kind, model: $0) }
                ?? AgentPaneOptionsMemory.last(for: choice.kind).first(where: \.isEffort)
                ?? knownEfforts.first
                ?? options.first(where: \.isEffort)
            if projectSpaceID == nil {
                explicitStandaloneEffortValue = pendingPicks.first { effortOptionIDs.contains($0.key) }?.value
                rememberedStandaloneEffortFallback = effortOptionIDs.lazy.compactMap {
                    AereSettings.shared.defaults.string(forKey: Self.rememberedKey(self.choice.kind, $0))
                }.first
                for effortID in effortOptionIDs {
                    if let value = pendingPicks[effortID]
                        ?? picks[effortID]
                        ?? AereSettings.shared.defaults.string(forKey: Self.rememberedKey(choice.kind, effortID)) {
                        deferredEffortValues[effortID] = value
                    }
                }
            } else {
                for effortID in effortOptionIDs {
                    if let value = pendingPicks[effortID] ?? picks[effortID] {
                        deferredEffortValues[effortID] = value
                    }
                }
                if let cachedEffort, let targetModelValue,
                   let configured = projectEffort(in: [cachedEffort], forModel: targetModelValue) {
                    deferredEffortValues[configured.id] = deferredEffortValues[configured.id] ?? configured.value
                }
            }
            if var display = cachedEffort,
               let desired = deferredEffortValues[display.id]
                   ?? explicitStandaloneEffortValue
                   ?? rememberedStandaloneEffortFallback,
               AgentPaneOptionsMemory.isValid(desired, for: display) {
                display.currentValue = desired
                deferredEffortValues[display.id] = desired
                heldEffortDisplay = display
            }
            wanted.removeAll { effortOptionIDs.contains($0.0) }
        }
        wanted.sort { lhs, rhs in
            if lhs.0 == modelOptionID && rhs.0 != modelOptionID { return true }
            if rhs.0 == modelOptionID && lhs.0 != modelOptionID { return false }
            return false
        }
        // The chips show the picks while they go (no flip to the agent's defaults and back).
        // Deferred effort picks stay displayed until the model switch confirms whether the target model supports them.
        // One for a mode that isn't listed yet waits for it.
        let known = Set(options.map(\.id)), laterMode = modeOption == nil ? knownMode?.id : nil
        pendingPicks = pendingPicks.filter { key, _ in
            if switchesModel && effortOptionIDs.contains(key) { return deferredEffortValues[key] != nil }
            return isFirst ? key == laterMode : !known.contains(key)
        }.merging(wanted) { _, new in new }.merging(deferredEffortValues) { _, new in new }
        if switchesModel { deferredEffortDisplay = heldEffortDisplay }
        if let mode = reopenedMode(in: options), pendingPicks[mode.id] == mode.value { owedMode = mode.value }
        // (In a mode that never asks no message goes before the other one is there.)
        if neverAsks, let modeOption, let value = pendingPicks[modeOption.id] { owedMode = value }
        guard !wanted.isEmpty else { return }
        let kind = choice.kind
        let modeID = AgentPanePermissionDefault.option(in: configOptions)?.id
        // (Project models) A project chat's model and effort never overwrite standalone chats outside projects.
        let projectModelID = projectSpaceID == nil ? nil : configOptions.first(where: \.isModel)?.id
        let projectEffortID = projectSpaceID == nil ? nil : configOptions.first(where: \.isEffort)?.id
        let generation = clientGeneration
        Task {
            @MainActor func clearDeferredEffort() {
                for (effortKey, heldValue) in deferredEffortValues where self.pendingPicks[effortKey] == heldValue {
                    self.pendingPicks[effortKey] = nil
                }
                if let held = heldEffortDisplay,
                   self.deferredEffortDisplay?.id == held.id,
                   self.deferredEffortDisplay?.currentValue == held.currentValue {
                    self.deferredEffortDisplay = nil
                }
            }
            for (id, value) in wanted {
                // (The chat rests: they are set when it wakes.)
                if self.clientGeneration != generation, !self.hasFailed, self.phase != .closed { return }
                // (Review) Replaced by a newer pick meanwhile: that one went (or goes) by itself.
                guard self.pendingPicks[id] == value else { continue }
                if let updated = try? await client.setConfigOption(id, value: value), !updated.isEmpty {
                    self.configOptions = updated
                    AgentPaneOptionsMemory.remember(updated, for: kind, asDefaults: false, expectedGeneration: self.optionsGeneration)
                    // A pick made while it started is kept for this agent's next chats once the agent took it (never
                    // the permission mode, which is per chat, and never project model/effort settings).
                    if id != modeID, id != projectModelID, id != projectEffortID, updated.first(where: { $0.id == id })?.currentValue == value {
                        AereSettings.shared.defaults.set(value, forKey: Self.rememberedKey(kind, id))
                    }
                    // After confirming the target model switch, re-read the live effort option from `updated` and validate
                    // against THAT model's choices (handles disjoint choices, changed option IDs, and model-switch refusal).
                    if id == modelOptionID, updated.first(where: { $0.id == id })?.currentValue == value {
                        if self.projectSpaceID != nil {
                            if let effort = self.projectEffort(in: updated, forModel: value),
                               updated.first(where: { $0.id == effort.id })?.currentValue != effort.value,
                               self.pendingPicks[effort.id] == nil || (deferredEffortValues[effort.id] != nil && self.pendingPicks[effort.id] == deferredEffortValues[effort.id]) {
                                let heldValue = self.pendingPicks[effort.id]
                                self.pendingPicks[effort.id] = effort.value
                                if let afterEffort = try? await client.setConfigOption(effort.id, value: effort.value), !afterEffort.isEmpty {
                                    self.configOptions = afterEffort
                                    AgentPaneOptionsMemory.remember(afterEffort, for: kind, asDefaults: false, expectedGeneration: self.optionsGeneration)
                                }
                                if self.pendingPicks[effort.id] == effort.value || (heldValue != nil && self.pendingPicks[effort.id] == heldValue) {
                                    self.pendingPicks[effort.id] = nil
                                }
                            }
                        } else if let freshEffort = updated.first(where: \.isEffort),
                                  let desired = explicitStandaloneEffortValue
                                      ?? AereSettings.shared.defaults.string(forKey: Self.rememberedKey(kind, freshEffort.id))
                                      ?? rememberedStandaloneEffortFallback,
                                  AgentPaneOptionsMemory.isValid(desired, for: freshEffort),
                                  freshEffort.currentValue != desired,
                                  self.pendingPicks[freshEffort.id] == nil || (deferredEffortValues[freshEffort.id] != nil && self.pendingPicks[freshEffort.id] == deferredEffortValues[freshEffort.id]) {
                            let heldValue = self.pendingPicks[freshEffort.id]
                            self.pendingPicks[freshEffort.id] = desired
                            if let afterEffort = try? await client.setConfigOption(freshEffort.id, value: desired), !afterEffort.isEmpty {
                                self.configOptions = afterEffort
                                AgentPaneOptionsMemory.remember(afterEffort, for: kind, asDefaults: false, expectedGeneration: self.optionsGeneration)
                                if afterEffort.first(where: { $0.id == freshEffort.id })?.currentValue == desired {
                                    AereSettings.shared.defaults.set(desired, forKey: Self.rememberedKey(kind, freshEffort.id))
                                }
                            }
                            if self.pendingPicks[freshEffort.id] == desired || (heldValue != nil && self.pendingPicks[freshEffort.id] == heldValue) {
                                self.pendingPicks[freshEffort.id] = nil
                            }
                        }
                        clearDeferredEffort()
                    } else if id == modelOptionID {
                        clearDeferredEffort()
                    }
                } else if self.clientGeneration != generation, !self.hasFailed, self.phase != .closed {
                    return
                } else if id == modelOptionID {
                    clearDeferredEffort()
                }
                if self.pendingPicks[id] == value { self.pendingPicks[id] = nil }
                if self.configOptions.first(where: { $0.id == id })?.currentValue == value { self.keepMode() }
                self.onChange?(.options)
            }
        }
    }

    /// Applies and confirms explicit MCP `start_thread(model?, effort?)` overrides against the live session before
    /// reporting success or releasing the thread's first message. Preserves project effort defaults when only `model`
    /// is overridden, rechecks session generation across awaits, verifies the final config snapshot still matches
    /// requested overrides, and clears transient startup intent once settled.
    private func applyExplicitStartupOverrides(_ overrides: ExplicitStartupOverrides,
                                               in initialOptions: [AgentChatConfigOption],
                                               modeDefault: (String, String)?,
                                               modeID: String?,
                                               client: any AgentChatClient,
                                               generation: Int) async {
        func fail(_ reason: String) {
            guard startupOverrideOutcome == nil else { return }
            finishStartupOverrides(.refused(reason))
            onChange?(.options)
        }
        func stillValid() -> Bool {
            guard startupOverrideOutcome == nil, clientGeneration == generation, phase != .closed, !hasFailed else { return false }
            if let expected = overrides.expectedGeneration, expected != AgentPaneOptionsMemory.generation(for: choice.kind) {
                return false
            }
            return !AgentPaneSignInMemory.signedOutInSettings.contains(choice.kind)
                && !RemoteHostOptions.explicitlySignedOut.contains(choice.kind)
        }
        guard stillValid() else {
            return fail("The chat stopped before confirming its startup model/effort overrides.")
        }
        if let expected = overrides.expectedGeneration, expected != AgentPaneOptionsMemory.generation(for: choice.kind) {
            return fail("\(choice.displayName) options changed while starting; retry after calling list_threads(models: true).")
        }
        if AgentPaneSignInMemory.signedOutInSettings.contains(choice.kind)
            || RemoteHostOptions.explicitlySignedOut.contains(choice.kind) {
            return fail("\(choice.displayName) is signed out; startup overrides were not applied.")
        }
        var liveOptions = initialOptions
        let kind = choice.kind
        let targetModel = overrides.model ?? overrides.effortTargetModel

        if let modelToUse = targetModel {
            guard let modelOpt = liveOptions.first(where: \.isModel),
                  AgentPaneOptionsMemory.isValid(modelToUse, for: modelOpt) else {
                return fail("\(choice.displayName) did not advertise target model \"\(AgentAttentionCaption.singleLine(modelToUse, limit: 80))\".")
            }
            if modelOpt.currentValue != modelToUse {
                guard let updated = try? await client.setConfigOption(modelOpt.id, value: modelToUse),
                      stillValid(),
                      !updated.isEmpty,
                      updated.first(where: { $0.id == modelOpt.id })?.currentValue == modelToUse else {
                    return fail("\(choice.displayName) refused target model \"\(AgentAttentionCaption.singleLine(modelToUse, limit: 80))\".")
                }
                liveOptions = updated
                configOptions = updated
                AgentPaneOptionsMemory.remember(updated, for: kind, asDefaults: false, expectedGeneration: optionsGeneration)
            }
            guard stillValid() else {
                return fail("The chat stopped or harness options changed while switching to target model.")
            }
        }

        let confirmedModel = liveOptions.first(where: \.isModel)?.currentValue
        if let requestedEffort = overrides.effort {
            guard let expectedModel = overrides.effortTargetModel, !expectedModel.isEmpty, confirmedModel == expectedModel else {
                return fail("\(choice.displayName) started on a different model than effort \"\(AgentAttentionCaption.singleLine(requestedEffort, limit: 80))\" was validated for.")
            }
            guard let effortOpt = liveOptions.first(where: \.isEffort),
                  AgentPaneOptionsMemory.isValid(requestedEffort, for: effortOpt) else {
                return fail("\(choice.displayName) model \"\(AgentAttentionCaption.singleLine(expectedModel, limit: 80))\" did not advertise requested effort \"\(AgentAttentionCaption.singleLine(requestedEffort, limit: 80))\".")
            }
            if effortOpt.currentValue != requestedEffort {
                guard let afterEffort = try? await client.setConfigOption(effortOpt.id, value: requestedEffort),
                      stillValid(),
                      !afterEffort.isEmpty,
                      afterEffort.first(where: { $0.id == effortOpt.id })?.currentValue == requestedEffort else {
                    return fail("\(choice.displayName) refused requested effort \"\(AgentAttentionCaption.singleLine(requestedEffort, limit: 80))\" on model \"\(AgentAttentionCaption.singleLine(expectedModel, limit: 80))\".")
                }
                liveOptions = afterEffort
                configOptions = afterEffort
                AgentPaneOptionsMemory.remember(afterEffort, for: kind, asDefaults: false, expectedGeneration: optionsGeneration)
            }
        } else if let projectSpaceID, let confirmedModel,
                  let effortOpt = liveOptions.first(where: \.isEffort),
                  let defaultEffort = ProjectModels.effort(for: .thread, kind, model: confirmedModel, in: projectSpaceID, from: effortOpt),
                  effortOpt.currentValue != defaultEffort {
            // Preserve the project's configured effort default for the overridden model when effort wasn't explicitly set.
            guard let afterEffort = try? await client.setConfigOption(effortOpt.id, value: defaultEffort),
                  stillValid() else {
                return fail("The chat stopped or harness options changed while applying project default effort.")
            }
            if !afterEffort.isEmpty {
                liveOptions = afterEffort
                configOptions = afterEffort
                AgentPaneOptionsMemory.remember(afterEffort, for: kind, asDefaults: false, expectedGeneration: optionsGeneration)
            }
        }

        // Preserve default permission mode on newly started threads even when explicit model/effort overrides are set.
        if let modeDefault, let modeID,
           liveOptions.first(where: { $0.id == modeID })?.currentValue != modeDefault.1 {
            guard let afterMode = try? await client.setConfigOption(modeDefault.0, value: modeDefault.1),
                  stillValid() else {
                return fail("The chat stopped or harness options changed while applying default permission mode.")
            }
            if !afterMode.isEmpty {
                liveOptions = afterMode
                configOptions = afterMode
                AgentPaneOptionsMemory.remember(afterMode, for: kind, asDefaults: false, expectedGeneration: optionsGeneration)
            }
        }

        // Final snapshot verification before persisting or releasing the first task.
        guard stillValid() else {
            return fail("The chat stopped or harness options changed before confirming startup overrides.")
        }
        let finalModel = liveOptions.first(where: \.isModel)?.currentValue
        if let modelToVerify = targetModel, finalModel != modelToVerify {
            return fail("\(choice.displayName) did not stay on target model \"\(AgentAttentionCaption.singleLine(modelToVerify, limit: 80))\".")
        }
        if let requestedEffort = overrides.effort,
           liveOptions.first(where: \.isEffort)?.currentValue != requestedEffort {
            return fail("\(choice.displayName) did not stay on requested effort \"\(AgentAttentionCaption.singleLine(requestedEffort, limit: 80))\".")
        }

        // Stop if a timeout or external cancellation settled the outcome while awaiting configuration.
        guard startupOverrideOutcome == nil else { return }
        keepMode()
        if let requestedModel = overrides.model { setPickedModel(requestedModel) }
        if let requestedEffort = overrides.effort, let finalModel {
            setPickedEffort(requestedEffort, forModel: finalModel)
        }
        finishStartupOverrides(.confirmed(model: overrides.model, effort: overrides.effort))
        onChange?(.options)
    }

    /// A reopened chat whose agent listed its settings without the modes it has: no message goes in a mode nobody knows.
    private var modeComesLater: Bool {
        guard let resume, appliedRememberedOptions, !appliedMode, !listNeverCame, !reopenFailed else { return false }
        return AgentPanePermissionDefault.option(in: AgentPaneOptionsMemory.last(for: choice.kind)) != nil
            || AgentChatModes.mode(of: resume.id, kind: choice.kind) != nil
    }

    /// (iPhone) Nobody sees here that the agent didn't take the mode picked there: no message goes in a freer one then.
    func mustStart(in mode: String) { if beforeFirstList { modeToStartIn = mode } }

    /// The mode a reopened chat was in, for the agent's `options`.
    private func reopenedMode(in options: [AgentChatConfigOption]) -> (id: String, value: String)? {
        guard let resume, !reopenFailed, let option = AgentPanePermissionDefault.option(in: options),
              let value = AgentPanePermissionDefault.reopened(AgentChatModes.mode(of: resume.id, kind: choice.kind), in: option) else { return nil }
        return (option.id, value)
    }

    /// Remembers the mode the chat is in, whoever changed it (an approved plan does), for when it is opened again. Not while
    /// it starts: the agent's list then has its own default.
    private func keepMode() {
        guard let session = writtenSessionID, phase == .ready || phase == .running, appliedMode, owedMode == nil,
              let option = AgentPanePermissionDefault.option(in: configOptions), pendingPicks[option.id] == nil else { return }
        AgentChatModes.set(option.currentValue, of: session, kind: choice.kind)
    }

    /// Before a message goes: once more the mode that the agent didn't take when the chat was opened again. False: still not.
    private func goBackToMode(_ client: any AgentChatClient) async -> Bool {
        if let mode = modeToStartIn {
            // (No modes listed yet: nothing goes until they are, or until another one is picked.)
            guard let option = AgentPanePermissionDefault.option(in: configOptions) else { return false }
            // Said once. A message after that goes in the mode its chips show.
            modeToStartIn = nil
            guard AgentPaneOptionsMemory.isValid(mode, for: option) else { return false }
            if option.currentValue != mode { owedMode = mode }
        }
        // (No modes listed yet: it is still owed when they come.)
        guard let mode = owedMode, let option = AgentPanePermissionDefault.option(in: configOptions) else { return true }
        guard option.choices.contains(where: { $0.value == mode }) else { owedMode = nil; return true }
        if let updated = try? await client.setConfigOption(option.id, value: mode), !updated.isEmpty { configOptions = updated }
        onChange?(.options)
        return owedMode == nil
    }

    // MARK: What the agent is doing (the working line)

    /// One phrase for the working animation: "thinking", "reading the page", "running a command", "waiting for you".
    var workingLabel: String {
        guard phase == .running else { return "" }
        // (Questions that hold no turn: it works on.)
        if !onlyLocalQuestionsWait { return "waiting for you" }
        guard let last = entries.last else { return "thinking" }
        switch last.kind {
        case .agent: return "writing"
        case .activity(let activity):
            if let running = activity.currentStep {
                return Self.workingPhrase(for: running)
            }
            return "thinking"
        case .card(let card):
            if case .artifact(let artifact) = card.kind, artifact.state == .making { return "making an artifact" }
            return "thinking"
        default: return "thinking"
        }
    }

    /// What the turn is at, for the one line under the chat (`AgentStepLine`).
    var stepsUnderWay: [AgentLineStep] { phase == .running ? Self.stepsUnderWay(entries) : [] }

    static func stepsUnderWay(_ entries: [AgentPaneEntry]) -> [AgentLineStep] {
        var steps: [AgentLineStep] = []
        for entry in entries.reversed() {
            if startsTurn(entry) { break }
            switch entry.kind {
            case .activity(let activity) where activity.isRunning || activity.hasOpenStep:
                AgentLineStep.add(AgentLineStep.of(activity.tools, AgentPaneToolText.lineStep), isRunning: activity.isRunning, above: &steps)
            case .card(let card):
                guard case .artifact(let artifact) = card.kind, artifact.state == .making else { continue }
                AgentLineStep.add([AgentLineStep(id: "artifact \(card.id)", verb: "Making", rest: "an artifact", group: .artifacts, isOpen: true)], isRunning: true, above: &steps)
            default: continue
            }
        }
        return steps
    }

    /// How many tools run now. (Claude Code calls a tool pending until its answer is there.)
    var runningTools: Int {
        guard phase == .running, case .activity(let activity)? = entries.last?.kind else { return 0 }
        return activity.tools.count(where: \.runs)
    }

    /// A shell step that runs Aere's own command line: the agent is using the browser, not "running a command".
    static func isAereCommand(_ title: String) -> Bool { AgentStepWords.isAereCommand(title) }

    static func workingPhrase(for call: AgentChatToolCall) -> String {
        let title = call.title.lowercased()
        if let tool = AgentPanePermissionText.aereTool(call) {
            // (Review) Aere's project tools (report, start_thread…) aren't the browser.
            if ArtifactMCPTools.handles(tool) { return "working on an artifact" }
            if tool == EarlierChatTool.name { return "looking up the earlier chat" }
            if tool == ProjectMemoryTool.name { return "checking Aere's memory" }
            return AgentPanePermissionText.aereToolArguments[tool] != nil ? "working with the project" : "using the browser"
        }
        let aerePrefixes = ["aere.", "aere/", "aere:", "aere_chat.", "aere_chat/", "aere_chat:", "mcp__aere__", "mcp__aere_chat__", "mcp_aere_"]
        if aerePrefixes.contains(where: title.hasPrefix) { return "using the browser" }
        if call.kind == "execute" || call.kind.isEmpty || call.kind == "other", isAereCommand(title) { return "using the browser" }
        switch call.kind {
        case "read": return title.contains("page") ? "reading the page" : "reading files"
        case "edit": return "editing files"
        case "delete": return "deleting files"
        case "move": return "moving files"
        case "search": return "searching"
        case "execute": return "running a command"
        case "fetch": return "looking on the web"
        case "think": return "thinking"
        case "mcp": return "using a tool"
        default: return "working"
        }
    }

    // MARK: Events

    /// Events handled so far (the turn's end waits for the stream to go quiet, below).
    private(set) var eventsHandled = 0

    /// (#1730) The agent's last chunks arrive on the events stream while the prompt's answer comes back on another
    /// task, so the answer can win: the turn would end (and "Stopped." be written) before the final text is drawn.
    /// Everything the agent sent before answering is already buffered in the stream, so hop the main actor until a
    /// hop handles no event.
    /// (#1747) That used to stop after 64 hops, and each hop handles about one buffered event: a fast agent with a few
    /// thousand chunks still queued had its turn end mid-answer (the rest was drawn after "ready", under the next
    /// message). The real clients put `.turnEnded` into the stream right before `prompt` returns, so once a client has
    /// been seen to do that (or says it does, `AgentChatClient.sendsTurnEnded`) the turn waits for it; otherwise (and
    /// after a failure, which sends none) it waits for a quiet hop. Either way at most `drainLimit` seconds.
    static var drainLimit: TimeInterval = 5
    private var turnEndsSeen = 0
    private var clientSendsTurnEnded = false

    private func drainEvents(expectTurnEnd: Bool, turnEndsBefore: Int) async {
        let deadline = Date().addingTimeInterval(Self.drainLimit)
        var last = -1
        while Date() < deadline, phase == .running {
            if expectTurnEnd, clientSendsTurnEnded {
                if turnEndsSeen > turnEndsBefore { return }
                await Task.yield()
                continue
            }
            await Task.yield()
            if eventsHandled == last { return }
            last = eventsHandled
        }
    }

    /// (Not private: the unit tests send a chat events without an agent.)
    func handle(_ event: AgentChatEvent) {
        eventsHandled += 1
        lastEventAt = .now
        guard phase != .closed else { return }
        // (Also the steps of a session that is opened again.)
        switch event {
        case .toolCall(let call), .toolCallUpdate(let call): shellPlace.note(call, folder: sessionCwd ?? resume?.cwd ?? workplace.workingFolder?.path)
        default: break
        }
        if isWaking || hidesReplay {
            // (Project Spaces, step 1) The agent replays the transcript the chat already shows: only its settings,
            // commands, the end of the replay and a failure count.
            switch event {
            case .messageChunk, .media, .messageEnded, .userMessageChunk, .thoughtChunk, .toolCall, .toolCallUpdate, .plan, .asked, .held, .turnEnded: return
            case .permissionRequest(let request):
                if let client { Task { await client.respond(to: request.id, with: .cancelled) } }
                return
            default: break
            }
        }
        if onSettled != nil, phase == .running {
            switch event {
            case .messageChunk, .media, .thoughtChunk, .toolCall, .toolCallUpdate, .plan, .permissionRequest, .asked: settleMessage(arrived: true)
            default: break
            }
        }
        switch event {
        case .messageChunk(let raw):
            chunkCount += 1
            queueSawAnswer()
            finishActivity()
            let gap = gapBeforeNextMessage
            replyIsWhole = false
            receiveReply(gap + Self.displayText(raw))
        case .media(let made):
            show(made)
        case .messageEnded:
            (replyIsWhole, askedIsWhole) = (true, true)
            lastWordsAt = nil
            guard answeredWhileWriting else { break }
            answeredWhileWriting = false
            revealAll()
            startsNewReply = true
        case .asked(let asked):
            chunkCount += 1
            queueSawAnswer()
            finishActivity()
            if !ask(asked) {
                receiveReply(gapBeforeNextMessage + Self.displayText(asked.text))
                replyIsWhole = true
            }
        case .userMessageChunk(let raw):
            // (Session history) The person's own earlier message, replayed: chunks in a row make one row. Only while
            // a reopened session replays (a live echo of what was just sent would show it twice).
            guard isReplayingHistory else { return }
            finishActivity()
            // What Claude Code writes in the person's place when they stop it.
            if ["[Request interrupted by user]", "[Request interrupted by user for tool use]"].contains(raw.trimmingCharacters(in: .whitespacesAndNewlines)) {
                appendEntry(.notice(text: Self.stoppedLine, isProblem: false))
                return
            }
            appendReplayedUserText(Self.displayText(raw))
        case .historyLoaded:
            historyLoadedSeen = true
            endReplay()
        case .steerRead:
            // (Queueing) The agent says it took a steered message in (codex `userMessage`, a merged ACP prompt). It can
            // say so before its answer to the steer arrives: then that answer marks it read.
            if personQueue.handedOver.isEmpty, !personQueue.steering.isEmpty { readsBeforeAnswer += 1 } else { markHandedOverRead(onlyOldest: true) }
        case .forgotWhatItWasTold(let hasInstructions):
            if !hasInstructions { macsInstructed = nil }
            macsTold = macsInstructed
            if sessionOnDisk, let agentSessionID { AgentChatMacs.set(macsTold, of: agentSessionID) }
        case .thoughtChunk(let text):
            chunkCount += 1
            let replaying = isReplayingHistory
            updateActivity { activity in
                // A replayed thought has no timing of its own: no "thought N s".
                if activity.thoughtStarted == nil, !replaying { activity.thoughtStarted = Date() }
                activity.thoughtEnded = nil
                // (#1738) Kept up to a cap (the expanded row shows its first 600 characters anyway).
                let room = Self.maxThoughtCharacters - activity.thought.utf16.count
                if room > 0 { activity.thought += text.utf16.count <= room ? text : String(text.prefix(room)) }
            }
        case .toolCall(let raw):
            let call = askedAbout(media.kept(Self.bounded(raw)))
            // (Thread safety PR 2) Which files a project thread changed (only watched, nothing is stopped).
            if projectSpaceID != nil, !isCoordinator, !isReplayingHistory { ProjectThreadEdits.note(call, of: self) }
            if cardedCalls.contains(call.id) { return }
            defer { claimAwaitingCards(); queueSawStep(call); showWhatItMade(call); media.stepEnded(raw) }
            // (2026-12-14) The same step sent again after the agent wrote more: updated where it is, not copied.
            if updateEarlierTool(call) { return }
            if addAboveAnswer(call) { return }
            // (What a reopened session says again has no times.)
            let replaying = isReplayingHistory
            updateActivity { activity in
                activity.thoughtEnded = activity.thoughtEnded ?? (activity.thoughtStarted == nil ? nil : Date())
                if let index = activity.tools.lastIndex(where: { $0.id == call.id }) {
                    let before = activity.tools[index]
                    activity.tools[index] = call
                    if call.permission == nil { activity.tools[index].permission = before.permission }
                    if call.helper == nil { activity.tools[index].helper = before.helper }
                    activity.tools[index].isHelper = call.isHelper || before.isHelper
                    activity.tools[index].isByHelper = call.isByHelper || before.isByHelper
                    activity.tools[index].keepTime(of: before)
                } else {
                    Self.appendTool(call, to: &activity, began: replaying ? nil : Date())
                }
            }
        case .toolCallUpdate(let raw):
            let call = askedAbout(media.kept(Self.bounded(raw)))
            // (Thread safety PR 2) Which files a project thread changed (only watched, nothing is stopped).
            if projectSpaceID != nil, !isCoordinator, !isReplayingHistory { ProjectThreadEdits.note(call, of: self) }
            if cardedCalls.contains(call.id) { return }
            defer { claimAwaitingCards(); queueSawStep(call); showWhatItMade(call); media.stepEnded(raw) }
            // (2026-12-14) A step that finishes after the agent already wrote more (Antigravity does) is updated where it
            // is, in its own row: it used to start a new row with a copy of the step, and its first copy spun forever.
            // A command left running ends in a later turn.
            if updateEarlierTool(call, inThisTurn: false) { return }
            if addAboveAnswer(call, isUpdate: true) { return }
            let replaying = isReplayingHistory
            updateActivity { activity in
                if let index = activity.tools.lastIndex(where: { $0.id == call.id }) {
                    Self.merge(call, into: &activity.tools[index])
                } else if activity.droppedTools == 0 {
                    Self.appendTool(call, to: &activity, began: replaying ? nil : Date())
                }
                // else: an update of a call no longer kept (counted already).
            }
        case .held(let held): hold(held)
        case .plan(let entries):
            plan = Array(entries.prefix(Self.maxPlanEntries))
            let normalized = AgentTaskItem.fromPlan(plan)
            if normalized != tasks {
                tasks = normalized
                NotificationCenter.default.post(name: Self.tasksDidChangeNotification, object: projectKey)
            }
            onChange?(.plan)
        case .permissionRequest(let request):
            guard phase == .running else {
                // Not in a turn: nothing can answer it; refuse at once.
                if let client { Task { await client.respond(to: request.id, with: .cancelled) } }
                return
            }
            // (#1739) Queued behind the one on screen; one too many is refused at once.
            // The same id again is ignored (answering it would answer the queued one).
            guard !permissionQueue.contains(where: { $0.id == request.id }) else { return }
            // Its step shows it.
            if let option = ChatMemory.readingAnswer(for: request, in: self), let client {
                Task { await client.respond(to: request.id, with: .selected(optionID: option)) }
                return
            }
            // (PR 4) Something the person said this project's threads may do without asking: answered at once, said once.
            if let option = ProjectCoordinator.standingAnswer(for: request, in: self), let client {
                appendEntry(.notice(text: "Allowed without asking (you said this project may: \(ProjectCoordinator.kindName(ProjectCoordinator.rule(for: request, in: self) ?? request.toolCall.kind))): \(AgentAttentionCaption.singleLine(request.toolCall.title, limit: 120))",
                                    isProblem: false))
                Task { await client.respond(to: request.id, with: .selected(optionID: option)) }
                return
            }
            guard permissionQueue.count < Self.maxQueuedPermissions else {
                if let client { Task { await client.respond(to: request.id, with: .cancelled) } }
                return
            }
            // (Decision cards) The agent waits on it now: ahead of questions Aere asked for it (`ask_person`), which
            // wait without holding the turn.
            nextQuestionForm = nil
            let before = permissionQueue.first?.id
            let at = permissionQueue.firstIndex { localQuestions.contains($0.id) } ?? permissionQueue.endIndex
            permissionQueue.insert(request, at: at)
            notePermission(request, .waiting)
            if permissionQueue.first?.id != before {
                // (Project Spaces, step 1 follow-up) While it waits for the person, another chat may work even when memory is tight.
                if let ticket { AgentRunSlots.shared.setWaitingForPerson(ticket, true) }
                onChange?(.permission)
            }
            ProjectCoordinator.permissionsChanged(self)
        case .configOptions(let list):
            configOptions = list
            if list.first(where: \.isModel)?.choices.contains(where: { $0.pay != nil }) == true {
                hasSaidWhoPays = true
            } else if hasSaidWhoPays { AgentPaneOptionsMemory.forgetPay(of: choice.kind) }
            let previousOptions = AgentPaneOptionsMemory.last(for: choice.kind)
            let knownMode = AgentPanePermissionDefault.option(in: previousOptions)
            let knownEfforts = previousOptions.filter(\.isEffort)
            // (Review) The agent's own defaults come only from a fresh session's first list; later lists (a pick, a
            // reopened session) refresh what it offers but never stand for its defaults.
            AgentPaneOptionsMemory.remember(list, for: choice.kind, asDefaults: !appliedRememberedOptions && resume == nil && !isWaking
                                                && model == choice.models.first, expectedGeneration: optionsGeneration)
            applyRememberedOptions(knownMode: knownMode, knownEfforts: knownEfforts)
            onChange?(.options)
            // (Project models) The Models in a project's settings name models from this list.
            if projectSpaceID != nil { ProjectSpaces.changed() }
        case .commands(let list):
            commands = list
            if projectSpaceID == nil, workplace.mode == .none { AgentPaneCommandsMemory.remember(list, for: choice.kind) }
            startSkillWatch()
            onChange?(.options)
        case .title(let raw):
            // (The first message, in a chat opened again.)
            let first = entries.lazy.compactMap { entry -> String? in if case .user(let text, _) = entry.kind { text } else { nil } }.first
            guard let name = AgentChatTitle.fromAgent(raw, agentName: choice.displayName, message: namingMessage ?? first) else { break }
            AgentChatTitles.named(choice.kind)
            take(name, from: .agent)
        case .turnEnded:
            // `prompt`'s answer ends the turn; this marks where its events end in the stream (#1747).
            clientSendsTurnEnded = true
            turnEndsSeen += 1
            lastWordsAt = nil
            if phase == .running { turnEndedEarly = true }
            let kept = usageBeforeWake.afterTurn(total: usage.chatTotal, was: totalBeforeWake)
            if kept != usageBeforeWake {
                usageBeforeWake = kept
                (usage.lastTurn, usage.lastTurnModels) = (nil, [])
                onChange?(.usage)
            }
        case .background(let tasks, let inTurn):
            backgroundChanged(tasks: tasks, inTurn: inTurn)
        case .usage(let reported):
            RemoteHostUsage.heard(reported, before: usage, from: choice.kind)
            let beforeTotal = tokenLedger.total.total
            var ledgerChanged = false
            if let chatTotal = reported.chatTotal {
                let recorded = tokenLedger.recordCumulative(
                    chatTotal,
                    models: reported.chatTotalModels,
                    agent: choice.kind.rawValue,
                    model: tokenModelLabel,
                    sessionID: agentSessionID
                )
                if recorded {
                    ledgerChanged = true
                    if tokenLedger.total.total > beforeTotal { cumulativeGrewThisTurn = true }
                }
            }
            let next = reported.filled(from: usageBeforeWake)
            usageBeforeWake = usageBeforeWake.dropping(whatIsIn: reported)
            guard next != usage || ledgerChanged else { return }
            usage = next
            onChange?(.usage)
            if ledgerChanged, projectSpaceID != nil { ProjectSpaces.changed() }
        case .turnUsage(let tokens, let models):
            // Explicit per-turn report from the client (positive or nil for zero/omitted), never stale `lastTurn`.
            turnTokensReportedThisTurn = tokens
            turnModelsReportedThisTurn = models
        case .failed(let message):
            appendEntry(.notice(text: AgentAttentionCaption.singleLine(message, limit: 300), isProblem: true))
        case .notice(let message):
            if CodexAppServerClient.kitNotices.contains(message), hasSaid(message) { break }
            appendEntry(.notice(text: AgentAttentionCaption.singleLine(message, limit: 300), isProblem: false))
        case .forkedSession(let id):
            // (The copy knows what this one does.)
            AgentChatMacs.set(macsTold, of: id)
            // Opened once this turn ends (`handOverFork`).
            if phase == .running { forkedTo = id } else { handOverFork(id) }
        case .exited(let code):
            let why = code.map { "The agent stopped (exit \($0))." } ?? "The agent stopped."
            if phase == .starting {
                // (Playtest) While it starts (or wakes), the start says why it failed: a timeout, a sign-in, else this
                // exit. Handled here it hid the reason ("The agent stopped." for an agent that never answered).
                exitedWhileStarting = why
                return
            }
            finishActivity()
            settleTurnTools(failed: true)
            appendEntry(.notice(text: why, isProblem: true))
            // (Review) A crash mid-turn is the safety net's most important case: `fail` below ends the phase, so the
            // prompt's own failure path returns early and never reaches `endTurn`.
            let wasInTurn = turnStartedAt != nil || phase == .running || backgroundHold != .none || holdBeforeMessage != .none
            turnStartedAt = nil
            if wasInTurn {
                lastTurnEndedAt = Date()
                lastTurnWentWell = false
                lastTurnFailed = true
            }
            dropOpenForms()
            forgetForms()
            if !permissionQueue.isEmpty {
                let waiting = permissionQueue
                permissionQueue = []
                (localQuestions, heldBack) = ([], [:])
                endMachineAsks()
                endNotificationAsks()
                finishStartupOverrides(.refused("The chat failed before confirming its startup model/effort overrides."))
                onChange?(.permission)
                for request in waiting { ProjectCoordinator.noteAnswer(self, requestID: request.id, optionKind: "ended") }
                ProjectCoordinator.permissionsChanged(self)
            }
            fail(why)
            if wasInTurn { ProjectInbox.turnEnded(self, outcome: .failed(why)) }
            shutDownAgent(keepsFiles: true)
        }
    }

    /// A replayed message of the person: joined to the `.user` row right above, else a new row (capped like answers).
    private func appendReplayedUserText(_ text: String) {
        guard !text.isEmpty else { return }
        defer { askedIsWhole = false }
        // (iPhone) The note this chat began with and the person's message right after it: two rows, as they were.
        if EarlierChats.has(projectKey), let end = EarlierChats.endOfOpeningNote(in: text) {
            let message = String(text[end...].drop(while: \.isWhitespace))
            replayUserText(String(text[..<end]), joins: false)
            return replayUserText(message, joins: false)
        }
        // (2026-12-29) Nor is a coordinator's message, with Aere's line above it, the rest of what the person wrote before it.
        replayUserText(text, joins: !askedIsWhole && ProjectOutsider.told(text) == nil && !(entries.last.map { if case .user(let said, _) = $0.kind { EarlierChats.isWholeOpeningNote(said) } else { false } } ?? false))
    }

    private func replayUserText(_ text: String, joins: Bool) {
        guard !text.isEmpty else { return }
        if joins, let last = entries.indices.last, case .user(let earlier, let context) = entries[last].kind {
            let room = Self.maxReplyCharacters - earlier.utf16.count
            guard room > 0 else { return }
            entries[last].kind = .user(text: earlier + (text.utf16.count <= room ? text : String(text.prefix(room))), context: context)
            entries[last].isReplayed = true
            markDirty(last)
        } else {
            appendEntry(.user(text: text.utf16.count <= Self.maxReplyCharacters ? text : String(text.prefix(Self.maxReplyCharacters)),
                              context: nil))
            entries[entries.count - 1].isReplayed = true
        }
    }

    /// Changes the open activity row (thoughts / tools since the last answer text), making one when needed.
    private func updateActivity(_ change: (inout AgentPaneActivity) -> Void) {
        if let last = entries.indices.last, case .activity(var activity) = entries[last].kind, activity.isRunning {
            // (Perf) The row lets go of its activity while it changes, so the thought and the tool list grow in place
            // instead of being copied for every chunk (see `appendInPlace`).
            entries[last].kind = .activity(AgentPaneActivity())
            change(&activity)
            entries[last].kind = .activity(activity)
            markDirty(last)
        } else {
            var activity = AgentPaneActivity()
            change(&activity)
            appendEntry(.activity(activity))
        }
    }

    /// (Media in chats) A picture, video or sound in the answer, on a line of its own.
    private func show(_ made: AgentChatMedia) {
        let picture = media.markdown(for: made)
        chunkCount += 1
        queueSawAnswer()
        finishActivity()
        receiveReply("\n\n" + picture + "\n\n")
    }

    /// What a step that makes pictures made stands in the answer too, not only in the step.
    private func showWhatItMade(_ update: AgentChatToolCall) {
        // (A helper's is in its step: the agent says itself what comes of it.)
        guard !update.media.isEmpty, update.status == .completed, !update.isByHelper else { return }
        let title = update.title.isEmpty ? media.title(ofStep: update.id) : update.title
        guard AgentPaneMediaDesk.makesMedia(title), media.showsOnce(update.id) else { return }
        update.media.forEach(show)
    }

    /// Folds a tool call update into the call it updates.
    static func merge(_ call: AgentChatToolCall, into merged: inout AgentChatToolCall) {
        let before = merged
        defer { merged.keepTime(of: before) }
        merged.status = call.status
        if call.isHelper { merged.isHelper = true }
        if call.isByHelper { merged.isByHelper = true }
        if call.helper != nil { merged.helper = call.helper }
        if call.permission != nil { merged.permission = call.permission }
        if !call.title.isEmpty { merged.title = call.title }
        if call.detail != nil { merged.detail = call.detail }
        if call.output != nil { merged.output = call.output }
        if !call.diffs.isEmpty { merged.diffs = call.diffs }
        if !call.paths.isEmpty { merged.paths = call.paths }
        if call.summary != nil { merged.summary = call.summary }
        if call.plan != nil { merged.plan = call.plan }
        if !call.media.isEmpty { merged.media = call.media }
        if merged.kind.isEmpty || merged.kind == "other", !call.kind.isEmpty { merged.kind = call.kind }
    }

    /// How far back (rows) a step sent again is looked for in this turn's earlier activity rows.
    private static let earlierToolSearch = 60

    /// (2026-12-14) Updates `call` in an activity row (of this turn) that is no longer the open one. False when it isn't
    /// there (the open row, or a new call, takes it).
    private func updateEarlierTool(_ call: AgentChatToolCall, inThisTurn: Bool = true) -> Bool {
        var index = entries.count - 1
        var looked = 0, isEarlierTurn = false
        while index >= 0, looked < Self.earlierToolSearch || !inThisTurn {
            defer { index -= 1; looked += 1 }
            switch entries[index].kind {
            case .user where Self.startsTurn(entries[index]):
                if inThisTurn { return false }
                isEarlierTurn = true
            case .activity(var activity):
                guard let at = activity.tools.lastIndex(where: { $0.id == call.id }) else { continue }
                var call = call
                // Its turn is over, and nothing would stop it again (`settleTurnTools`).
                if isEarlierTurn, ![.completed, .failed].contains(call.status) { call.status = activity.tools[at].status }
                // The open row (the last, still running) is `updateActivity`'s.
                if index == entries.count - 1, activity.isRunning { return false }
                Self.merge(call, into: &activity.tools[at])
                // (Its last step ended, and something else stands below it.)
                if activity.isRunning, !activity.hasOpenStep { activity.stop() }
                entries[index].kind = .activity(activity)
                markDirty(index)
                return true
            default: continue
            }
        }
        return false
    }

    /// The agent still writes its answer when its last words came so lately (nothing says that a message ended, with most agents).
    static var answerPause: TimeInterval = 5
    /// When they came; nil once that message or its turn is over.
    private var lastWordsAt: Date?

    /// (2026-12-29) A helper works on while the agent writes. A new step of it goes with the steps above the answer: a row of its own
    /// would cut the answer in two there. False: nothing is being written, or the step isn't a helper's.
    /// `isUpdate`: the agent told of the step before, so it may be one that the row above keeps no longer.
    private func addAboveAnswer(_ call: AgentChatToolCall, isUpdate: Bool = false) -> Bool {
        guard call.isByHelper, !isReplayingHistory, let lastWordsAt, Date().timeIntervalSince(lastWordsAt) < Self.answerPause else { return false }
        // (The answer's first words may still wait to be shown.)
        revealAll()
        guard let answer = entries.indices.last, case .agent(let text) = entries[answer].kind, !entries[answer].isOnCard else { return false }
        if answer > 0, case .activity(var activity) = entries[answer - 1].kind {
            if isUpdate, activity.droppedTools > 0 { return true }
            Self.appendTool(call, to: &activity, began: Date())
            entries[answer - 1].kind = .activity(activity)
            markDirty(answer - 1)
            return true
        }
        // No steps there yet: they take the answer's row, and the answer the next one.
        var activity = AgentPaneActivity()
        Self.appendTool(call, to: &activity, began: Date())
        let isCapped = cappedReplies.remove(entries[answer].id) != nil
        entries[answer] = AgentPaneEntry(id: entries[answer].id, kind: .activity(activity))
        appendEntry(.agent(text: text))
        if isCapped, let id = entries.last?.id { cappedReplies.insert(id) }
        needsReload = true
        return true
    }

    /// The step that `request` asks about says how its permission stands. (Another request for the same step may still wait.)
    private func notePermission(_ request: AgentChatPermissionRequest, _ permission: AgentChatToolPermission?) {
        guard request.question == nil else { return }
        let permission = asksAbout(request.toolCall.id) ? .waiting : permission == .refused && request.toolCall.plan != nil ? nil : permission
        for index in entries.indices.reversed() {
            if Self.startsTurn(entries[index]) { return }
            guard case .activity(var activity) = entries[index].kind,
                  let at = activity.tools.lastIndex(where: { $0.id == request.toolCall.id }) else { continue }
            guard activity.tools[at].permission != permission else { return }
            // It begins once the person says yes.
            if permission == nil, activity.tools[at].began != nil { activity.tools[at].began = Date() }
            activity.tools[at].permission = permission
            entries[index].kind = .activity(activity)
            markDirty(index)
            return
        }
    }

    private func asksAbout(_ step: String) -> Bool { permissionQueue.contains { $0.question == nil && !$0.isHeld && $0.toolCall.id == step } }

    /// An agent may ask before it tells of the step.
    private func askedAbout(_ call: AgentChatToolCall) -> AgentChatToolCall {
        guard !permissionQueue.isEmpty, asksAbout(call.id) else { return call }
        var call = call
        call.permission = .waiting
        return call
    }

    /// (2026-12-14) The turn is over: its steps that never said they finished stop spinning. They count as done after a
    /// turn that ended normally, as failed after one that stopped or failed.
    private func settleTurnTools(failed: Bool) {
        settleArtifactCards()
        // (Not for a turn that the agent begins itself later.)
        let stop = stopAskedAt
        stopAskedAt = nil
        var index = entries.count - 1
        while index >= 0 {
            defer { index -= 1 }
            switch entries[index].kind {
            case .user where Self.startsTurn(entries[index]): return
            case .activity(var activity):
                // (Play-test 2026-12-16) The row itself stops too: one with a card under it ("Started t1") isn't the last
                // row, so `finishActivity` never reached it and it read "Working · 2 steps" for good.
                // (Real agents, 2026-12-29) After Stop, Claude Code, OpenCode and Antigravity say that the step failed, and then end the turn.
                let cutOff = activity.tools.indices.filter { activity.tools[$0].wasCutOff(by: stop) }
                guard activity.isRunning || activity.hasOpenStep || !cutOff.isEmpty else { continue }
                for tool in cutOff { activity.tools[tool].wasStopped = true }
                if activity.isRunning { activity.stop() }
                for tool in activity.tools.indices where activity.tools[tool].status == .pending || activity.tools[tool].status == .inProgress {
                    // What the person hadn't allowed didn't run.
                    let asked = activity.tools[tool].permission != nil
                    let before = activity.tools[tool]
                    activity.tools[tool].status = failed || asked ? .failed : .completed
                    activity.tools[tool].wasStopped = failed && !asked
                    activity.tools[tool].keepTime(of: before)
                    if asked { activity.tools[tool].permission = activity.tools[tool].plan == nil ? .refused : nil }
                }
                entries[index].kind = .activity(activity)
                markDirty(index)
            default: continue
            }
        }
    }

    /// The open activity row stops ticking (answer text came, or the turn ended). `unlessBusy`: not while a step of it runs.
    private func finishActivity(unlessBusy: Bool = false) {
        guard let last = entries.indices.last, case .activity(var activity) = entries[last].kind, activity.isRunning,
              !(unlessBusy && activity.hasOpenStep) else { return }
        activity.stop()
        entries[last].kind = .activity(activity)
        markDirty(last)
    }

    /// (PR 2, agent commands) A line from Aere in the chat (what one of Aere's commands did: "Copied the last answer.").
    func showNote(_ text: String, isProblem: Bool = false) {
        appendEntry(.notice(text: AgentAttentionCaption.singleLine(text, limit: 300), isProblem: isProblem))
        flush()
    }

    /// (PR 2) The agent's last answer (`/copy`), or nil when it hasn't answered.
    var lastAnswerText: String? {
        for entry in entries.reversed() {
            if case .agent(let text) = entry.kind, !text.isEmpty { return text }
        }
        return nil
    }

    /// A line of Aere's own in the chat.
    func say(_ notice: String) { appendEntry(.notice(text: notice, isProblem: false)) }

    private func appendEntry(_ kind: AgentPaneEntry.Kind) {
        // (Smooth reveal) A new row of another kind comes after the answer text that arrived before it.
        if case .agent = kind {} else {
            revealAll()
            endStreamingReply()
        }
        // What comes next gets a row of its own below this one (a card, a note), so the steps above are over.
        finishActivity(unlessBusy: true)
        var entry = AgentPaneEntry(id: nextEntryID, kind: kind)
        if case .agent = kind, Self.settlesStreamingText, phase == .running, !isReplayingHistory {
            entry.isStreaming = true
            hasStreamingReply = true
        }
        entries.append(entry)
        nextEntryID += 1
        if case .agent(let text) = kind { lastReplyLength = text.utf16.count }
        markDirty(entries.count - 1)
        trimEntriesIfNeeded()
    }

    // MARK: Limits (#1738)

    /// Appends answer text to the last answer row (or starts one), up to `maxReplyCharacters` per answer; past that the
    /// row gets one note and later chunks are dropped. O(chunk) per chunk: the length is tracked, not recounted.
    private func appendReply(_ text: String) {
        guard !text.isEmpty else { return }
        let fresh = startsNewReply
        startsNewReply = false
        guard !fresh, let last = entries.indices.last, case .agent = entries[last].kind else {
            let first = text.utf16.count <= Self.maxReplyCharacters ? text : String(text.prefix(Self.maxReplyCharacters))
            appendEntry(.agent(text: first))
            if first.utf16.count < text.utf16.count {
                // What the first piece brought past the cap is dropped too. (Chunks that arrive between two flushes
                // reach here joined, so without this the count depended on how many came before the first flush.)
                droppedReplyCharacters += text.utf16.count - first.utf16.count
                capReply(at: entries.count - 1)
            }
            return
        }
        let id = entries[last].id
        guard !cappedReplies.contains(id) else {
            droppedReplyCharacters += text.utf16.count
            return
        }
        let room = Self.maxReplyCharacters - lastReplyLength
        if text.utf16.count <= room {
            appendInPlace(text, toReplyAt: last)
            lastReplyLength += text.utf16.count
            markDirty(last)
        } else {
            let kept = String(text.prefix(max(0, room)))
            appendInPlace(kept, toReplyAt: last)
            lastReplyLength += kept.utf16.count
            droppedReplyCharacters += text.utf16.count - kept.utf16.count
            capReply(at: last)
        }
    }

    /// (Perf) Appends to the answer row's text in place: the row lets go of its text while it grows, so the string is
    /// usually the only reference to its buffer and a burst of chunks between two redraws (a fast agent, the drain at a
    /// turn's end) grows one buffer instead of copying the whole answer for every chunk (O(n²) per burst).
    private func appendInPlace(_ piece: String, toReplyAt index: Int) {
        guard case .agent(var text) = entries[index].kind else { return }
        entries[index].kind = .agent(text: "")
        text += piece
        entries[index].kind = .agent(text: text)
    }

    static let replyCapNote = "\n\n… The rest of this answer isn't shown (it is longer than 60,000 characters)."

    private func capReply(at index: Int) {
        guard case .agent(let text) = entries[index].kind else { return }
        cappedReplies.insert(entries[index].id)
        entries[index].kind = .agent(text: text + Self.replyCapNote)
        markDirty(index)
    }

    /// Characters of answer text dropped by the cap (tests).
    private(set) var droppedReplyCharacters = 0

    /// Past `maxEntries + entryTrimBatch` rows, the oldest go (one notice says how many), so a flood of rows costs one
    /// rebuild per batch and the transcript never holds more than ~500 rows.
    private func trimEntriesIfNeeded() {
        guard entries.count > Self.maxEntries + Self.entryTrimBatch else { return }
        // The first row may be an earlier "… earlier lines" notice: it is replaced.
        var drop = entries.count - Self.maxEntries
        if case .notice(let text, _) = entries[0].kind, text.hasPrefix(Self.trimmedNotePrefix) { drop = max(drop, 1) }
        let removed = entries.prefix(drop).filter { entry in
            if case .notice(let text, _) = entry.kind, text.hasPrefix(Self.trimmedNotePrefix) { return false }
            return true
        }.count
        droppedEntries += removed
        let gone = Set(entries.prefix(drop).map(\.id))
        entries.removeFirst(drop)
        cappedReplies.subtract(gone)
        let note = AgentPaneEntry(id: nextEntryID, kind: .notice(text: "\(Self.trimmedNotePrefix) (\(droppedEntries)) aren't shown.",
                                                                  isProblem: false))
        nextEntryID += 1
        entries.insert(note, at: 0)
        dirty = []
        needsReload = true
        scheduleFlush()
    }

    static let trimmedNotePrefix = "… Earlier lines"

    /// A tool call with its text fields cut to the caps.
    static func bounded(_ call: AgentChatToolCall) -> AgentChatToolCall {
        var out = call
        if out.title.utf16.count > maxToolTitleCharacters { out.title = String(out.title.prefix(maxToolTitleCharacters)) }
        if out.kind.utf16.count > 40 { out.kind = String(out.kind.prefix(40)) }
        if let summary = out.summary, summary.utf16.count > AgentChatToolCall.maxSummaryCharacters {
            out.summary = String(summary.prefix(AgentChatToolCall.maxSummaryCharacters))
        }
        if let detail = out.detail, detail.utf16.count > maxToolPartCharacters { out.detail = String(detail.prefix(maxToolPartCharacters)) }
        if let output = out.output, output.utf16.count > maxToolPartCharacters { out.output = String(output.prefix(maxToolPartCharacters)) }
        return out
    }

    private static func appendTool(_ call: AgentChatToolCall, to activity: inout AgentPaneActivity, began: Date?) {
        var call = call
        call.began = began
        call.keepTime(of: nil)
        activity.tools.append(call)
        if activity.tools.count > maxToolsPerActivity {
            // (Not one that still runs: a helper is the oldest of its own steps.)
            activity.tools.remove(at: activity.tools.firstIndex { !$0.isOpen } ?? 0)
            activity.droppedTools += 1
        }
    }

    /// (#1740) The agent's answer as it may be drawn: bidi embedding / override / isolate controls (which can make a
    /// line read backwards or hide what follows), other format characters except the joiners emoji need, and control
    /// characters other than line breaks and tabs are dropped. Markdown is drawn by `AgentPaneMarkdownView` (no HTML, web and mail links only; pictures by `AgentPaneMediaDesk`'s rules).
    static func displayText(_ text: String) -> String {
        guard text.unicodeScalars.contains(where: { !isAllowedInReply($0) }) else { return text }
        var out = String.UnicodeScalarView()
        for scalar in text.unicodeScalars {
            if isAllowedInReply(scalar) {
                out.append(scalar)
            } else if scalar.properties.generalCategory == .lineSeparator || scalar.properties.generalCategory == .paragraphSeparator {
                out.append("\n")
            }
        }
        return String(out)
    }

    private static func isAllowedInReply(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x0A, 0x09: return true
        case 0x200C, 0x200D: return true   // joiners (emoji sequences, Indic and Arabic scripts)
        default: break
        }
        switch scalar.properties.generalCategory {
        case .control, .format, .lineSeparator, .paragraphSeparator: return false
        default: return true
        }
    }

    // MARK: Smooth reveal (2026-12-14)

    /// An answer chunk: queued and typed out (shown at once when not pacing: replays, tests, outside a turn).
    private func receiveReply(_ text: String) {
        guard !text.isEmpty else { return }
        let now = Date()
        if let lastChunkAt {
            let gap = min(Self.revealMaxDelay, max(Self.revealTick, now.timeIntervalSince(lastChunkAt)))
            revealGap = revealGap * 0.7 + gap * 0.3
        }
        lastChunkAt = now
        lastWordsAt = now
        guard Self.smoothReveal, !isReplayingHistory, phase == .running else {
            revealAll()
            appendReply(text)
            return
        }
        // (2026-12-16) Every chunk is paced, also token-sized ones (Claude Code's ~15 characters every ~50 ms), so text
        // flows a few characters each frame instead of in bursts.
        revealBacklog += text
        // Recounted: a character can join across two chunks (an emoji sequence).
        revealBacklogCount = revealBacklog.count
        guard revealBacklogCount <= Self.revealMaxBacklog else {
            revealAll()
            return
        }
        // Everything waiting is shown in about the time until the agent's next chunk.
        revealRate = Double(revealBacklogCount) / max(Self.revealTick, revealGap)
        if lastRevealAt == nil { lastRevealAt = now }
        scheduleReveal()
    }

    private func scheduleReveal() {
        guard !revealScheduled else { return }
        revealScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.revealTick) { [weak self] in
            MainActor.assumeIsolated { self?.revealStep() }
        }
    }

    /// Shows the next few words of the waiting text (as many as the rate allows since the last step).
    private func revealStep() {
        revealScheduled = false
        guard !revealBacklog.isEmpty else { return }
        let now = Date()
        let elapsed = min(0.1, max(Self.revealTick, now.timeIntervalSince(lastRevealAt ?? now)))
        lastRevealAt = now
        let take = max(1, Int((revealRate * elapsed).rounded(.up)))
        // Whole words: carry on to the next space (a few characters at most).
        var end = revealBacklog.index(revealBacklog.startIndex, offsetBy: take, limitedBy: revealBacklog.endIndex) ?? revealBacklog.endIndex
        var extra = 0
        while end < revealBacklog.endIndex, extra < 8, !revealBacklog[end].isWhitespace {
            end = revealBacklog.index(after: end)
            extra += 1
        }
        let piece = String(revealBacklog[..<end])
        revealBacklog.removeSubrange(..<end)
        revealBacklogCount = revealBacklog.isEmpty ? 0 : max(0, revealBacklogCount - take - extra)
        revealStepCount += 1
        appendReply(piece)
        // (2026-12-16) Drawn in this frame, not up to a frame later (two unsynced 60 Hz timers made uneven steps).
        if flushScheduled { flush() }
        if revealBacklog.isEmpty {
            lastRevealAt = nil
        } else {
            scheduleReveal()
        }
    }

    /// Shows everything still waiting at once (another row comes, the turn ends, the chat closes).
    private func revealAll() {
        guard !revealBacklog.isEmpty else { return }
        let rest = revealBacklog
        clearReveal()
        appendReply(rest)
    }

    /// (2026-12-16) The answer that was streaming is finished: it is drawn from the agent's text as it is.
    private func endStreamingReply() {
        guard hasStreamingReply else { return }
        hasStreamingReply = false
        for index in entries.indices.reversed() where entries[index].isStreaming {
            entries[index].isStreaming = false
            markDirty(index)
        }
    }

    private func clearReveal() {
        revealBacklog = ""
        revealBacklogCount = 0
        lastRevealAt = nil
    }

    /// Waits (at most `revealMaxDelay` and a frame) until the waiting text is shown.
    private func waitForReveal() async {
        let deadline = Date().addingTimeInterval(Self.revealMaxDelay + Self.revealTick)
        while !revealBacklog.isEmpty, phase == .running, Date() < deadline {
            try? await Task.sleep(for: .milliseconds(10))
        }
    }

    /// (2026-12-29) Whether what is answered to Aere's note `id` is folded into its line.
    func setFoldsAnswer(_ folds: Bool, to id: Int) {
        guard let note = entries.firstIndex(where: { $0.id == id }), entries[note].foldsAnswer != folds else { return }
        entries[note].foldsAnswer = folds
        // (The rows of the answers are drawn anew with it.)
        for index in note..<entries.count { markDirty(index) }
        ProjectCoordinator.persist(self)
        if !folds, !isOnScreen() { hasUnseenFinish = true }
    }

    private func markDirty(_ index: Int) {
        if !needsReload { dirty.insert(index) }
        scheduleFlush()
    }

    private func scheduleFlush() {
        guard !flushScheduled else { return }
        flushScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.flushDelay) { [weak self] in
            MainActor.assumeIsolated { self?.flush() }
        }
    }

    /// Tells the pane what changed since the last flush (also called by tests to skip the wait).
    func flush() {
        flushScheduled = false
        if needsReload {
            needsReload = false
            dirty = []
            flushCount += 1
            onChange?(.reloaded)
            return
        }
        guard !dirty.isEmpty else { return }
        let changed = dirty
        dirty = []
        flushCount += 1
        onChange?(.entries(changed))
    }

    // MARK: Ending

    private func setPhase(_ phase: Phase) {
        guard phase != self.phase else { return }
        if phase == .starting {
            hasSaidWhoPays = false
            payWait?.cancel()
            payWait = nil
        }
        // (Review 2026-12-16) Whatever ends a running turn (not only `endTurn`), the waiting text shows and the answer is
        // drawn as the agent sent it: a streaming answer left `isStreaming` would keep its last line held back.
        if self.phase == .running {
            revealAll()
            endStreamingReply()
        }
        let wasBusy = isBusy
        self.phase = phase
        // (With a folder taken out meanwhile it starts once more for them.)
        if phase == .ready, !hasMessageWaiting || foldersStillOpen.isEmpty { whenItCantStart = [] }
        if wasBusy && !isBusy || hasFailed || phase == .closed {
            ArtifactDesignComments.turnEnded(self)
            ArtifactDesignEdits.turnEnded(self)
        }
        if phase != .starting, let place = startPlace {
            startPlace = nil
            AgentRunSlots.shared.startEnded(place)
        }
        if phase == .ready { idleSince = Date(); scheduleRest() } else { cancelRest() }
        if phase == .ready { waitForWhoPays() }
        keepMode()
        onChange?(.phase)
        if takesProjectModelLater, phase == .ready || phase == .running {
            Task { @MainActor [weak self] in if self?.takesProjectModelLater == true { self?.takeProjectModel() } }
        }
        // (Project Spaces, step 3) A message kept for later goes once the chat is ready (after this change is told).
        // (2026-12-16) The message that woke a chat that had never started goes once it's ready (after a summary's turn,
        // when there is one). `wake` sends its own at once, and this then finds nothing.
        if phase == .ready, contentAfterWake != nil {
            Task { @MainActor [weak self] in self?.sendContentAfterWake() }
        }
        // (A folder taken out while it worked. With a message on its way, that one sees to it.)
        if phase == .ready, contentAfterWake == nil, !foldersStillOpen.isEmpty {
            Task { @MainActor [weak self] in if self?.queuedMessages.isEmpty == true { self?.closeTakenOutFolders() } }
        }
        // (2026-12-17) The person's queued messages go before the coordinator's (after a failed turn they wait for the
        // person's next message instead).
        if phase == .ready, !personQueue.isEmpty, !holdQueueForNextMessage {
            Task { @MainActor [weak self] in self?.sendPersonQueue() }
        }
        if phase == .ready, !queuedMessages.isEmpty {
            Task { @MainActor [weak self] in self?.sendQueuedMessage() }
        }
    }

    /// A project's coordinator may start any number of threads: their programs load a few at a time, and while memory is tight
    /// only when nothing works. False when the start was called off meanwhile. `setPhase` gives the place back.
    ///
    /// What the person writes or opens starts at once: their message then waits for its turn, where Stop takes it back.
    private func mayStartNow() async -> Bool {
        let isThePersons = contentAfterWake != nil
            ? textAfterWake != nil || !afarAfterWake.isEmpty || !filesAfterWake.isEmpty || answerAfterWake
            : queuedMessages.first.map { Self.isThePersons($0.from) || $0.from == Self.codexAnswerSource || $0.from == Self.aereAnswerSource } ?? true
        guard projectSpaceID != nil, !isCoordinator, !isThePersons, startPlace == nil else { return true }
        let place = AgentRunSlots.StartPlace()
        startPlace = place
        guard await AgentRunSlots.shared.waitToStart(place) else { return false }
        return phase == .starting && startPlace === place
    }

    private func setStartingNote(_ note: String?) {
        guard note != startNote else { return }
        startNote = note
        onChange?(.phase)
    }

    /// Reading a key saved in Aere can ask the person on this Mac to confirm it, and they may be looking at their phone.
    private func sayingWhenAsked<Result: Sendable>(_ start: () async throws -> Result) async throws -> Result {
        let noteBefore = startNote, generation = clientGeneration
        return try await AgentSecretQuestion.$isUp.withValue({ @MainActor [weak self] isUp in
            guard let self, phase == .starting, clientGeneration == generation else { return }
            setStartingNote(isUp ? "confirm it on your Mac…" : noteBefore)
        }) { try await start() }
    }

    /// Takes `client` as the chat's agent: its events are handled until another client replaces it.
    private func attach(_ client: any AgentChatClient) {
        eventsTask?.cancel()
        clientGeneration += 1
        let generation = clientGeneration
        exitedWhileStarting = nil
        self.client = client
        let stream = client.events
        eventsTask = Task { [weak self] in
            for await event in stream {
                guard let self else { return }
                guard self.clientGeneration == generation else { return }
                self.handle(event)
            }
        }
    }

    /// (Agent experience PR D) A chat ready with `client`, without starting an agent (the unit tests have no workspace).
    /// `info` stands in for what the agent's start would say (how it steers, for the queue tests).
    func becomeReadyForTests(_ client: any AgentChatClient, info: AgentChatAgentInfo? = nil, session: String? = nil,
                             sessionOnDisk: Bool = false, openSessionID: AgentSessionID? = nil) {
        attach(client)
        if let openSessionID { sessionID = openSessionID }
        if let session {
            agentSessionID = session
            macsTold = AgentChatMacs.told(session)
        }
        if let info { agentInfo = info }
        if sessionOnDisk { self.sessionOnDisk = true }
        setPhase(.ready)
    }

    /// Fires the pending auto-rest timer synchronously for deterministic unit tests (zero sleeps).
    func fireRestTimerForTests() {
        guard restTimer != nil else { return }
        restTimer?.invalidate()
        autoRestTimerFired()
    }

    /// Inserts a non-local permission request without cancelling the armed timer, so unit tests can exercise the
    /// `onlyLocalQuestionsWait` gate in `idleRestWait`, `autoRestTimerFired()`, and `rest()` while a timer is live.
    func addNonLocalPermissionForTests(_ request: AgentChatPermissionRequest) {
        permissionQueue.append(request)
    }

    /// Re-evaluates automatic resting right now (used when a report arrives while idle or by unit tests).
    func refreshRestTimer() {
        if phase == .ready { scheduleRest() }
    }

    /// Re-evaluates automatic resting right now (used by unit tests after changing mock state without a phase change).
    func rescheduleRestForTests() {
        scheduleRest()
    }

    /// Marks the last turn ended cleanly for deterministic resting tests without driving a full turn loop.
    func markTurnFinishedForTests(wentWell: Bool = true, reported: Bool = false, stuck: Bool = false,
                                  awaitingFrom: Set<UUID> = [], cwd: String? = nil) {
        lastTurnEndedAt = Date()
        lastTurnWentWell = wentWell
        lastTurnFailed = !wentWell
        reportedThisTurn = reported
        reportedStuckThisTurn = stuck
        awaitingReplyFrom = awaitingFrom
        if let cwd { sessionCwd = cwd }
    }

    // MARK: Resting (Project Spaces, step 1)

    /// The agent can close and come back: it reopens sessions, and this one is on its disk (Claude Code and Codex write
    /// a session only with its first prompt; until then the chat just stays running).
    /// (PR 2, Codex /fork) The copy Codex made, opened in a chat of its own once this turn ends.
    private var forkedTo: String?
    /// The close of the agent's process when the chat last rested.
    private var restClosing: Task<Void, Never>?

    /// Codex keeps the copy it made loaded in this chat's process, and won't open it in another one while it does
    /// ("already has an active writer"; `thread/unsubscribe` doesn't let go of it). So this chat rests first (it wakes
    /// as itself when used again), and the copy opens once its process has ended.
    private func handOverFork(_ id: String) {
        // Working on its own (Codex's goal turn, a command in the background): resting would end that work.
        guard !agentInTurn, backgroundTasks == 0, rest() else {
            // Still busy (a question waits, or it works on its own): opened now, Codex would refuse it.
            appendEntry(.notice(text: "The copy is in Earlier chats: open it there once this chat is done.", isProblem: false))
            return
        }
        let closing = restClosing
        Task { [weak self] in
            await closing?.value
            self?.onForked?(id)
        }
    }

    var canRest: Bool {
        (agentInfo?.canLoadSessions ?? false) && agentSessionID != nil && sessionOnDisk && client != nil
    }

    /// (Review) Nothing but Aere's own ask_person questions waits: they need no agent process, so the chat may rest.
    private var onlyLocalQuestionsWait: Bool { permissionQueue.allSatisfy { localQuestions.contains($0.id) } }

    /// Whether this chat is a project coordinator while at least one open thread in its project is still starting,
    /// running, waiting for a slot, or working in the background.
    var hasActiveProjectThreads: Bool {
        guard isCoordinator, let spaceID = projectSpaceID else { return false }
        return Self.projectThreadsProvider(spaceID).contains { thread in
            thread.isBusy || thread.phase == .starting || thread.isWorkingInBackground || thread.agentInTurn || thread.backgroundTasks > 0
        }
    }

    /// The idle delay before automatic resting should fire, or `nil` when auto-resting must not be scheduled now.
    ///
    /// Idle resting policy:
    /// - Never auto-rest unless `phase == .ready`, `canRest`, `onlyLocalQuestionsWait`, `!agentInTurn`,
    ///   `!hasMessageWaiting`, and `restAfter > 0`.
    /// - Background tasks running (`backgroundTasks > 0 || isWorkingInBackground`): keep
    ///   `max(restAfter, restWithBackgroundAfter)` (2 hours by default) so servers/commands are not ended early.
    /// - Finished or non-stuck reported project thread (`projectSpaceID != nil && !isCoordinator &&
    ///   !isWaitingOnReply && (reportedThisTurn || lastTurnWentWell)`): `min(restAfter, threadRestAfter)` (45 s by
    ///   default) so idle threads promptly free ~300 MB and resume transparently from disk on the next message.
    /// - A thread waiting on an unanswered local question (`ask_person` / open form), a stuck report
    ///   (`reportedStuckThisTurn`), or an open agent handoff (`awaitingAgentReply`) stays at `restAfter` (600 s).
    /// - Coordinator while any project thread is actively working (`hasActiveProjectThreads`): deferred (`nil`;
    ///   `scheduleRest()` re-checks after `restAfter` without resting prematurely).
    /// - Coordinator with no active threads, standalone chats, or threads without a clean finish: `restAfter` (600 s).
    var idleRestWait: TimeInterval? {
        guard phase == .ready, canRest, onlyLocalQuestionsWait, !agentInTurn, !hasMessageWaiting, Self.restAfter > 0 else { return nil }
        if backgroundTasks > 0 || isWorkingInBackground {
            return max(Self.restAfter, Self.restWithBackgroundAfter)
        }
        if hasActiveProjectThreads {
            return nil
        }
        let isWaitingOnReply = !permissionQueue.isEmpty || reportedStuckThisTurn || awaitingAgentReply
        let isFinishedProjectThread = projectSpaceID != nil && !isCoordinator
            && !isWaitingOnReply
            && (reportedThisTurn || lastTurnWentWell)
        if isFinishedProjectThread && Self.threadRestAfter > 0 {
            return min(Self.restAfter, Self.threadRestAfter)
        }
        return Self.restAfter
    }

    private func scheduleRest() {
        cancelRest()
        // Closing the program would end what it runs in the background, so that gets much longer (not forever).
        if agentInTurn { return watchAgentTurn() }
        takeNewVersionSoon()
        closeTakenOutFoldersLater()
        guard let wait = idleRestWait else {
            // A coordinator waits while its project's threads work; check again after `restAfter` so it still rests once they finish.
            if phase == .ready, canRest, onlyLocalQuestionsWait, !hasMessageWaiting, hasActiveProjectThreads, Self.restAfter > 0 {
                scheduleRestTimer(after: Self.restAfter)
            }
            return
        }
        scheduleRestTimer(after: wait)
    }

    private func scheduleRestTimer(after wait: TimeInterval) {
        scheduledRestWait = wait
        restTimer = Timer.scheduledTimer(withTimeInterval: wait, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.autoRestTimerFired() }
        }
    }

    private func autoRestTimerFired() {
        let expiredWait = scheduledRestWait
        restTimer = nil
        scheduledRestWait = nil
        guard phase == .ready, canRest, onlyLocalQuestionsWait, !agentInTurn, !hasMessageWaiting else { return }
        if hasActiveProjectThreads {
            if Self.restAfter > 0 { scheduleRestTimer(after: Self.restAfter) }
            return
        }
        guard let requiredWait = idleRestWait else { return }
        // Revalidate against current policy so a background task, local question, stuck report, or handoff that
        // appeared without rearming extends the wait instead of resting early.
        if let expiredWait, requiredWait > expiredWait {
            scheduleRestTimer(after: requiredWait)
            return
        }
        _ = rest()
    }

    private func cancelRest() {
        restTimer?.invalidate()
        restTimer = nil
        scheduledRestWait = nil
        newVersionTask?.cancel()
        newVersionTask = nil
        folderCloseTask?.cancel()
        folderCloseTask = nil
        agentTurnWatch?.cancel()
        agentTurnWatch = nil
    }

    /// Idle long enough: the agent's program closes (its MCP key with it); the transcript, the browser session and its
    /// tabs stay. Returns false when the chat can't rest now.
    @discardableResult
    func rest() -> Bool {
        guard phase == .ready, canRest, onlyLocalQuestionsWait, let client else { return false }
        cancelRest()
        // Its project still waits for what runs in the background, and that ends here (idle for too long, or another
        // agent takes over its folder): it hears so now.
        if backgroundHold != .none {
            endBackgroundHold()
            tellAboutBackground(backgroundTasks > 0 ? .stopped : .none)
        }
        closeForRest(client)
        return true
    }

    private func closeForRest(_ client: any AgentChatClient) {
        backgroundTasks = 0
        agentInTurn = false
        restCount += 1
        stopSkillWatch()
        eventsTask?.cancel()
        eventsTask = nil
        clientGeneration += 1
        self.client = nil
        if let id = changingOption, let value = changingValue {
            pendingPicks[id] = value
            (changingOption, changingValue) = (nil, nil)
            changes += 1
            if id == permissionOption?.id, let session = writtenSessionID { AgentChatModes.set(value, of: session, kind: choice.kind) }
        }
        (givenFolders, saidStillOpen) = ([], [])
        if workplace.workingFolder == nil, let cwd = sessionCwd {
            keptFolder = keptFolder ?? URL(fileURLWithPath: cwd, isDirectory: true)
            if let removal = (client as? AgentPaneDeferredClient)?.takeCleanup() {
                let earlier = keptFolderCleanup
                keptFolderCleanup = { earlier?(); removal() }
            }
        }
        restClosing = Task { await client.close() }
        if let id = sessionID {
            AgentPaneServices.keys?.revokeKey(for: id)
            AgentSessionManager.shared.sessions[id]?.setIdle(true)
        }
        setPhase(.resting)
    }

    /// `wake` runs, and what was picked meanwhile: the agent gets it with the chat's other settings.
    private var isWakingUp = false
    private var pickedWhileWaking: [String: String] = [:]
    private var repicked: Set<String> = []

    // MARK: A new version of its agent (2026-12-27, `AgentNewVersions`)

    /// What its agent's program was started from.
    private var startedFrom: AgentProgramStamp?
    private var newVersionTask: Task<Void, Never>?
    /// The chat's first message to the program it runs: what the agent started since may be a command that it left running.
    private var commandsSince: Date?
    /// Its last command in the background ended: it may have a word to say about that (`backgroundSettle`).
    private var backgroundEndedAt: ContinuousClock.Instant?
    /// How long it is idle first: a message, a comment or the coordinator may come right after a turn.
    static var newVersionWait: Duration = .seconds(2)
    /// Between two looks at a command that still runs.
    private static let commandsWait: Duration = .seconds(30)
    /// It moves to the new version just now, which nobody has to notice: it shows as ready, and takes messages as it does while it works.
    var isTakingNewVersion: Bool {
        movesToNewVersion && !hasMessageWaiting && !isAskingAboutProjectServers && (phase == .resting || phase == .starting)
    }
    private var movesToNewVersion = false
    /// Not when starting it asks the person something.
    private var comesBackByItself = true
    /// (Tests) How often it did.
    private(set) var newVersionCount = 0

    /// Its agent was updated since the program it runs was started.
    var runsOlderVersion: Bool {
        guard client != nil, let startedFrom, let now = AgentPaneServices.launcher?.programStamp(for: choice.kind) else { return false }
        return now != startedFrom
    }

    /// `before`: as it was when the program was started, for an update that came while it did. (The person's own Claude Code is only
    /// tried then, which decides what runs.)
    private func noteWhatItStartedFrom(_ before: AgentProgramStamp?) {
        let now = AgentPaneServices.launcher?.programStamp(for: choice.kind)
        startedFrom = choice.kind == .claude ? now : before ?? now
        commandsSince = nil
    }

    /// Closing the program would end a command that it left running, which its chat doesn't know of (`backgroundTasks`).
    private func hasCommandsRunning() async -> Bool {
        guard let commandsSince, choice.kind != .claude, let client else { return false }
        if let said = await client.hasCommandsRunning() { return said }
        guard let pid = client.processIdentifier else { return false }
        return await Task.detached { AgentLeftCommands.areRunning(under: pid, since: commandsSince) }.value
    }

    /// Goes on with the new version of its agent once nothing goes on in the chat. Asked again whenever it becomes idle, so what
    /// is at work now (a turn, a question, a command in the background) ends first.
    func takeNewVersionSoon(after wait: Duration? = nil) {
        newVersionTask?.cancel()
        newVersionTask = nil
        guard phase == .ready, canRest, onlyLocalQuestionsWait, !worksInBackground, !hasMessageWaiting, runsOlderVersion else { return }
        let kind = choice.kind, profile = profileID
        let settles = backgroundEndedAt.map { Self.backgroundSettle - ($0.duration(to: .now)) } ?? .zero
        newVersionTask = Task { [weak self] in
            var wait = max(wait ?? Self.newVersionWait, settles)
            while true {
                try? await Task.sleep(for: wait)
                guard !Task.isCancelled else { return }
                wait = Self.newVersionWait
                // (Half of it may be there. `arrived` asks again.)
                if AgentUpdates.running.contains(kind) { continue }
                guard await AgentNewVersions.problem(kind) == nil else { return }
                let asks = await AgentNewVersions.asksThePerson(kind, profileID: profile)
                guard !Task.isCancelled, let self else { return }
                if await self.hasCommandsRunning() {
                    wait = Self.commandsWait
                    continue
                }
                guard !Task.isCancelled else { return }
                self.comesBackByItself = !asks
                if self.takeNewVersion() { return }
            }
        }
    }

    /// The old program closes, as when the chat rests. On screen the new one starts at once; elsewhere the next message starts it.
    /// False when something short is in the way.
    private func takeNewVersion() -> Bool {
        guard phase == .ready, runsOlderVersion else { return true }
        guard changingOption == nil, !isNaming, forkedTo == nil, !isSetAside, !holdsMessages else { return false }
        let comesBack = comesBackByItself && isOnScreen()
        movesToNewVersion = comesBack
        guard rest() else {
            movesToNewVersion = false
            return true
        }
        newVersionCount += 1
        if comesBack { wake() }
        return true
    }

    /// Nobody asked for this start, and it failed: the chat rests, and the next message tries again (and says why, if it still can't).
    private func restAfterFailedMove() {
        if choice.kind == .claude { AgentPaneLauncher.shared.forgetOwnClaudeCode() }
        setStartingNote(nil)
        if let client { closeForRest(client) } else { setPhase(.resting) }
        movesToNewVersion = false
        onChange?(.phase)
    }

    /// A new version of its agent may not have the mode or the model the chat was in (`before`). It asks first then: never a freer mode
    /// than the person picked. Both are said, for nobody picked what it has now.
    private func sayWhatIsGone(_ before: [AgentChatConfigOption], _ client: any AgentChatClient) async {
        func gone(_ old: AgentChatConfigOption?, _ now: AgentChatConfigOption?) -> (was: String, now: AgentChatConfigOption)? {
            guard let old, let now, !repicked.contains(old.id), AgentPaneOptionsMemory.isValid(old.currentValue, for: old),
                  !AgentPaneOptionsMemory.isValid(old.currentValue, for: now) else { return nil }
            return (old.choices.first { $0.value == old.currentValue }?.name ?? old.currentValue, now)
        }
        func name(_ option: AgentChatConfigOption?) -> String {
            option.flatMap { now in now.choices.first { $0.value == now.currentValue }?.name ?? now.currentValue } ?? ""
        }
        if let (was, now) = gone(AgentPanePermissionDefault.option(in: before), AgentPanePermissionDefault.option(in: configOptions)) {
            if let ask = AgentPanePermissionDefault.ask.match(now), ask != now.currentValue {
                owedMode = ask
                if let updated = try? await client.setConfigOption(now.id, value: ask), !updated.isEmpty { configOptions = updated }
            }
            appendEntry(.notice(text: "\(choice.displayName) no longer has \(was). This chat is in \(name(permissionOption)) now.", isProblem: false))
        }
        // (A project's chats follow the project's model.)
        if projectModel(in: configOptions) == nil, let (was, _) = gone(before.first(where: \.isModel), configOptions.first(where: \.isModel)) {
            appendEntry(.notice(text: "\(choice.displayName) no longer has \(was). This chat uses \(name(configOptions.first(where: \.isModel))) now.", isProblem: false))
        }
    }

    /// Brings a resting chat back: starts the agent again and reopens its session from the agent's own history (the
    /// replayed transcript is dropped: the chat shows it already), with the chat's settings as they were. A message
    /// sent while it rested goes once it's back.
    func wake() {
        // (2026-12-16) A chat that was only opened to be read starts now, as any chat does (its saved session reopened).
        if phase == .resting, startsWhenWoken {
            startsWhenWoken = false
            startFromWake = true
            wakeCount += 1
            setPhase(.starting)
            Task { [weak self] in await self?.start() }
            return
        }
        guard phase == .resting, let launcher = AgentPaneServices.launcher, let agentSessionID, let sessionID else {
            if phase == .resting, contentAfterWake != nil { failWake("Aere can't start agents in this build yet.") }
            return
        }
        wakeCount += 1
        let settings = shownOptions.map { (id: $0.id, value: $0.currentValue) }  // with what was picked while it rested
        let modeID = permissionOption?.id, shown = shownOptions
        isWakingUp = true
        (pickedWhileWaking, repicked) = ([:], [])
        // The agent lists its own defaults first: nobody sees them, and they aren't the chat's when it can't start.
        if movesToNewVersion { for (id, value) in settings { pendingPicks[id] = value } }
        setStartingNote("picking up where it left off…")
        setPhase(.starting)
        Task { [weak self] in
            // (Nightly review) Closed before this ran (the window or the Agents switch, same run-loop turn): never start
            // an agent for a chat that's gone; nothing would ever stop it.
            guard let self else { return }
            defer {
                let moved = self.movesToNewVersion
                (self.isWakingUp, self.movesToNewVersion) = (false, false)
                if moved, self.isCoordinator, let project = self.projectSpaceID { ProjectInbox.coordinatorIsBack(in: project) }
            }
            guard self.phase == .starting else { return }
            // One program at a time has a session: Codex refuses a second while the first still closes.
            await self.restClosing?.value
            guard self.phase == .starting, await self.mayStartNow() else { return }
            do {
                guard AereSettings.shared.agentsEnabled else {
                    throw AgentChatError.launchFailed("Agents are switched off. Turn them on in Settings ▸ Agents.")
                }
                // (Review) Claude Code starts again in the folder: a server added to its .mcp.json since is asked about
                // first, as at a fresh start (cheap: nothing is read when the folder has no .mcp.json).
                if self.choice.kind == .claude, let folder = self.workplace.workingFolder ?? self.keptFolder {
                    await self.askAboutProjectServers(in: folder, source: self.projectServersSource)
                    guard self.phase == .starting else { return }
                }
                let kit = await self.projectKit()
                guard self.phase == .starting else { return }
                let client = try launcher.makeClient(for: self.choice.kind, model: self.model,
                                                     projectFolder: self.workplace.workingFolder ?? self.keptFolder,
                                                     profileID: self.profileID, kit: kit)
                (self.usageBeforeWake, self.totalBeforeWake) = (self.usage, self.usage.chatTotal)
                self.attach(client)
                let before = launcher.programStamp(for: self.choice.kind)
                let info = try await self.sayingWhenAsked { try await client.start() }
                guard self.phase == .starting else { return }
                self.agentInfo = info
                self.noteWhatItStartedFrom(before)
                let server = try launcher.mcpServer(for: sessionID, of: client, kind: self.choice.kind)
                var options = AgentChatSessionOptions(mcpServer: server, projectFolder: nil, model: self.model)
                options.additionalDirectories = self.workplace.foldersToTell
                options.addedFolders = self.foldersThere
                options.roleNote = ProjectMCPTools.roleNote(for: sessionID, kind: self.choice.kind)
                self.macsInstructed = options.roleNote == nil ? nil : ProjectMCPTools.macs(for: sessionID, kind: self.choice.kind)?.mark
                // (Project tools) As the project has them now: one added, changed or turned off while the chat rested counts.
                options.projectServers = ProjectToolStarter.servers(for: self.projectSpaceID, beside: server)
                self.give(kit, to: &options, agent: info)
                self.isWaking = true
                self.historyLoadedSeen = false
                let cwd = self.sessionCwd
                Self.keepWorkingFolder(for: cwd, workplace: self.workplace, in: &options)
                _ = try await self.withoutSlowTools(&options) { try await client.loadSession(agentSessionID, cwd: cwd, options: $0) }
                guard self.phase == .starting else { return }
                self.foldersWereGiven(options.addedFolders, isReopened: true)
                await self.waitForHistory()
                self.isWaking = false
                // The chat's own picks (model, mode…) come back too; the agent may start a reopened session on its defaults.
                // (Project models) The project's model as it is now: another one picked, or a newer one listed, meanwhile.
                let ours = self.projectModel(in: self.configOptions)
                // Its modes can come in a later list than the rest: the chat's own is set then, before any message goes.
                if AgentPanePermissionDefault.option(in: self.configOptions) == nil, let mode = settings.first(where: { $0.id == modeID }) {
                    self.appliedMode = false
                    let value = self.pickedWhileWaking.removeValue(forKey: mode.id) ?? mode.value
                    self.owedMode = value
                    self.pendingPicks[mode.id] = value
                }
                var left = settings[...]
                while let (id, saved) = left.popFirst() ?? self.pickedWhileWaking.first.map({ (id: $0.key, value: $0.value) }) {
                    let value = self.pickedWhileWaking.removeValue(forKey: id) ?? ours.flatMap { $0.id == id ? $0.value : nil } ?? saved
                    guard let now = self.configOptions.first(where: { $0.id == id }), now.currentValue != value,
                          now.isBoolean || now.choices.contains(where: { $0.value == value }) else { continue }
                    if now.id == AgentPanePermissionDefault.option(in: self.configOptions)?.id { self.owedMode = value }
                    if let updated = try? await client.setConfigOption(id, value: value), !updated.isEmpty {
                        self.configOptions = updated
                        self.onChange?(.options)
                    }
                    guard self.phase == .starting else { return }
                }
                await self.sayWhatIsGone(shown, client)
                guard self.phase == .starting else { return }
                if let why = self.exitedWhileStarting { throw AgentChatError.launchFailed(why) }
                self.pendingPicks = self.pendingPicks.filter { !self.appliedMode && $0.key == modeID }
                self.setStartingNote(nil)
                self.setPhase(.ready)
                // (Else `setPhase` sends it once this is over: it has to wake again.)
                if self.foldersStillOpen.isEmpty { self.sendContentAfterWake() }
            } catch {
                guard self.phase == .starting else { return }
                self.isWaking = false
                if self.movesToNewVersion, !self.hasMessageWaiting { return self.restAfterFailedMove() }
                var why = Self.reopenReason(error, agent: self.choice.displayName)
                if let exit = self.exitedWhileStarting,
                   error as? AgentChatError == .closed || error as? AgentChatError == .launchFailed(exit) {
                    why = "the agent stopped" + exit.dropFirst("The agent stopped".count).dropLast()  // "the agent stopped (exit 3)"
                }
                self.failWake("Couldn't pick this chat up again: \(why). Start a new chat to go on.")
            }
        }
    }

    // MARK: Folders added to it (docs/features/agent-chats-and-folders.md)

    /// The chat's, beside the one it began in.
    var folders: [AgentChatFolder] { addedFolders.filter { !$0.isOut } }

    /// Those its agent can work in now.
    private var foldersThere: [URL] { folders.compactMap(\.place) }

    /// It joins with the next message: its agent takes no folder while it works.
    func isWaiting(_ folder: AgentChatFolder) -> Bool { !folder.hasJoined && isAtWork }

    /// The person picked a folder for this chat. One that was taken out comes back as it was.
    func addFolder(_ folder: AgentChatFolder) {
        if let index = addedFolders.firstIndex(where: { $0.isAt(folder.url) }) {
            guard addedFolders[index].isOut else { return }
            addedFolders[index].isOut = false
        } else {
            addedFolders.append(folder)
        }
        foldersChanged()
    }

    /// Its files stay where they are, and a copy until the chat ends (it may hold work, and the folder can come back).
    func removeFolder(_ url: URL) {
        guard let index = addedFolders.firstIndex(where: { !$0.isOut && $0.isAt(url) }) else { return }
        if addedFolders[index].hasJoined || addedFolders[index].part.entry != nil {
            addedFolders[index].isOut = true
        } else {
            addedFolders.remove(at: index)
        }
        foldersChanged()
        closeTakenOutFolders()
        // (The answer it writes goes on with what it began with.)
        if phase == .running || phase == .waiting && agentInfo?.takesFoldersBack != true {
            let there = Set(foldersThere.map(\.standardizedFileURL.path))
            sayStillOpen(givenFolders.filter { !there.contains($0.standardizedFileURL.path) },
                         agentInfo?.takesFoldersBack == true || agentInfo?.canLoadSessions == true ? "until this answer is done" : "in this chat")
        }
    }

    /// Its own copy, or the person's files: until its agent has it.
    func setFolder(_ url: URL, ownCopy: Bool) {
        guard let index = addedFolders.firstIndex(where: { !$0.isOut && $0.isAt(url) }), addedFolders[index].isGit,
              !addedFolders[index].hasJoined || isNewChat, addedFolders[index].part.ownCopy != ownCopy else { return }
        addedFolders[index].part.ownCopy = ownCopy
        addedFolders[index].hasJoined = false
        foldersChanged()
    }

    /// What was added in the box before the chat started, or to the chat when it was open last.
    func startWith(_ folders: [AgentChatFolder]) { addedFolders = folders }

    /// It goes on from `earlier`, with its folders: another agent, which has yet to be given them.
    func takeFolders(of earlier: AgentPaneChat) {
        addedFolders = earlier.addedFolders.filter { !$0.isOut || $0.part.entry != nil }.map { folder in
            var folder = folder
            folder.hasJoined = false
            return folder
        }
    }

    private func foldersChanged() {
        if let session = listedSessionID { AgentPaneRecentChats.keepFolders(addedFolders, of: session, kind: listedKind) }
        if unsavedLastChat != nil { unsavedLastChat?.folders = addedFolders.isEmpty ? nil : addedFolders }
        if projectSpaceID != nil { ProjectCoordinator.persist(self) }
        onChange?(.folders)
    }

    /// The copies that aren't there yet. A folder whose copy can't be made is left out: the person said not to touch its files.
    private func makeFolderCopies() async {
        for folder in folders where folder.needsCopy {
            do {
                let made = try await folder.withCopy(for: choice.displayName)
                guard phase != .closed, let index = addedFolders.firstIndex(where: { $0.url == folder.url }) else {
                    if folder.part.entry == nil, let copy = made.copy { _ = try? await AgentWorktrees.removeCopy(copy, discardChanges: false) }
                    continue
                }
                // (Changed while it was made: the copy isn't worked in, and ends with the chat.)
                let wants = addedFolders[index].part.ownCopy
                addedFolders[index].part = made.part
                addedFolders[index].part.ownCopy = wants
            } catch {
                guard phase != .closed else { return }
                addedFolders.removeAll { $0.url == folder.url }
                appendEntry(.notice(text: "\(folder.name) couldn\u{2019}t be added. \(error.localizedDescription)", isProblem: true))
            }
            foldersChanged()
        }
    }

    /// Its session was opened with `given`.
    private func foldersWereGiven(_ given: [URL], isReopened: Bool) {
        (givenFolders, saidStillOpen) = ([], [])
        guard !addedFolders.isEmpty || !given.isEmpty else { return }
        // (A new session knows none of them yet, whatever an earlier one had.)
        if !isReopened { for index in addedFolders.indices { addedFolders[index].hasJoined = false } }
        guard agentInfo?.acceptsAdditionalDirectories == true || agentInfo?.changesFolders == true else { return }
        // (One taken out before the chat was closed: Codex still has it, and is told with the next message. Another agent's program is
        // new, and never heard of it.)
        givenFolders = given + (isReopened && agentInfo?.takesFoldersBack == true ? addedFolders.filter { $0.isOut && $0.hasJoined }.compactMap(\.place) : [])
        forgetTakenOut()
        joined(given)
    }

    /// Those that its agent doesn't have any more. One with a copy is kept, for what is in it.
    private func forgetTakenOut() {
        let before = addedFolders, given = Set(givenFolders.map(\.standardizedFileURL.path))
        func isGone(_ folder: AgentChatFolder) -> Bool { folder.isOut && !(folder.place.map { given.contains($0.standardizedFileURL.path) } ?? false) }
        addedFolders.removeAll { isGone($0) && $0.part.entry == nil }
        for index in addedFolders.indices where isGone(addedFolders[index]) { addedFolders[index].hasJoined = false }
        if addedFolders != before { foldersChanged() }
    }

    /// Taken out by the person, but its agent's program has them until it ends (`AgentChatAgentInfo.takesFoldersBack`).
    private var foldersStillOpen: [URL] {
        guard agentInfo?.takesFoldersBack != true, !givenFolders.isEmpty else { return [] }
        let wanted = Set(foldersThere.map(\.standardizedFileURL.path))
        return givenFolders.filter { !wanted.contains($0.standardizedFileURL.path) }
    }

    /// The program that had a folder which was taken out closes, once it doesn't work: the chat rests, and the next message starts it again
    /// without the folder. What it runs in the background isn't ended for that. The person hears then that the folder is still open to it.
    @discardableResult
    private func closeTakenOutFolders() -> Bool {
        guard phase == .ready else { return false }
        let open = foldersStillOpen
        guard !open.isEmpty else {
            saidStillOpen = []
            return false
        }
        let runsCommand = choice.kind != .claude && commandsSince.map { since in
            client?.processIdentifier.map { AgentLeftCommands.areRunning(under: $0, since: since) } ?? false
        } ?? false
        if !worksInBackground, !runsCommand, rest() { return true }
        if open != saidStillOpen { sayStillOpen(open, canRest ? "until what it runs in the background is done" : "in this chat") }
        saidStillOpen = open
        return false
    }

    /// What it runs in the background may end without a word of it: looked at now and then.
    private func closeTakenOutFoldersLater() {
        folderCloseTask?.cancel()
        folderCloseTask = nil
        guard canRest, !foldersStillOpen.isEmpty else { return }
        folderCloseTask = Task { [weak self] in
            while true {
                try? await Task.sleep(for: Self.commandsWait)
                guard !Task.isCancelled, let self, self.phase == .ready, !self.foldersStillOpen.isEmpty, !self.closeTakenOutFolders() else { return }
            }
        }
    }
    private var folderCloseTask: Task<Void, Never>?

    /// Never as a problem: that would count as the turn having failed.
    private func sayStillOpen(_ open: [URL], _ howLong: String) {
        guard !open.isEmpty else { return }
        let names = open.map { url in addedFolders.first { $0.place?.standardizedFileURL == url.standardizedFileURL }?.name ?? url.lastPathComponent }
        let notice = AgentPaneEntry.Kind.notice(text: "\(choice.displayName) can still use \(names.formatted(.list(type: .and).locale(Locale(identifier: "en_US")))) \(howLong).", isProblem: false)
        // It stands above an answer that is being written, which it would cut in two.
        revealAll()
        guard phase == .running, let answer = entries.indices.last, case .agent(let text) = entries[answer].kind, !entries[answer].isOnCard else {
            return appendEntry(notice)
        }
        let isCapped = cappedReplies.remove(entries[answer].id) != nil
        entries[answer] = AgentPaneEntry(id: entries[answer].id, kind: notice)
        appendEntry(.agent(text: text))
        if isCapped, let id = entries.last?.id { cappedReplies.insert(id) }
        needsReload = true
    }

    private func joined(_ given: [URL]) {
        let before = addedFolders, given = Set(given.map(\.standardizedFileURL.path))
        for index in addedFolders.indices where !addedFolders[index].isOut {
            if let place = addedFolders[index].place, given.contains(place.path) { addedFolders[index].hasJoined = true }
        }
        if addedFolders != before { foldersChanged() }
    }

    /// Before a message goes: its agent gets the folders as they are now. Returns those it couldn't be given, to be named with the message.
    private func joinFolders(_ client: any AgentChatClient) async -> [AgentChatAttachment] {
        guard !addedFolders.isEmpty || !givenFolders.isEmpty else { return [] }
        await makeFolderCopies()
        guard phase == .running, !stopAskedThisTurn else { return [] }
        let wanted = foldersThere + foldersStillOpen
        // (What it runs in the background goes on: opening the session anew could end that. The next message tries again.)
        if Set(wanted) != Set(givenFolders), !agentInTurn, backgroundTasks == 0, !(await hasCommandsRunning()) {
            let modeBefore = owedMode ?? AgentPanePermissionDefault.option(in: configOptions)?.currentValue
            // (One picked just before is still on its way: the settings don't have it yet.)
            if changingOption == nil || changingOption != permissionOption?.id { modePickedMeanwhile = nil }
            let change = try? await client.changeFolders(wanted)
            // (It starts its tool servers again for that: they are no commands of the chat's.)
            commandsSince = Date()
            guard phase == .running else { return [] }
            let mode = modePickedMeanwhile ?? modeBefore
            if let change {
                givenFolders = wanted
                if let id = change.sessionID { sessionChanged(to: id) }
                if !change.options.isEmpty { configOptions = change.options }
                // (It started the session on a mode of its own: no message goes in that one.)
                if let mode, let option = AgentPanePermissionDefault.option(in: configOptions), option.currentValue != mode { owedMode = mode }
                forgetTakenOut()
                joined(wanted)
                foldersChanged()
            } else if agentInfo?.changesFolders == true, let mode {
                // (Its session may have been opened anew all the same, on a mode of its own.)
                owedMode = mode
            }
        }
        return folders.filter { !$0.hasJoined }.compactMap { folder in folder.place.map { .folder($0, name: folder.name) } }
    }

    /// Nothing was said in its session yet, so it has another one: all that is kept by the session's id moves there.
    private func sessionChanged(to id: String) {
        guard let earlier = agentSessionID, earlier != id else { return }
        agentSessionID = id
        if unsavedLastChat?.sessionID == earlier { unsavedLastChat?.sessionID = id }
        AgentPaneRecentChats.move(earlier, to: id, kind: choice.kind)
        if standsInFor == nil { keepName() }
    }

    /// The message with them goes now.
    private func wereTold(_ told: [AgentChatAttachment]) {
        guard !told.isEmpty else { return }
        joined(told.map(\.fileURL))
    }

    /// Its agent never took that message: they go with the next one.
    private func werentTold(_ told: [AgentChatAttachment]) {
        guard !told.isEmpty else { return }
        let paths = Set(told.map(\.fileURL.standardizedFileURL.path))
        for index in addedFolders.indices {
            if let place = addedFolders[index].place, paths.contains(place.standardizedFileURL.path) { addedFolders[index].hasJoined = false }
        }
        foldersChanged()
    }

    /// (Project skills and instructions, 2026-12-22) What this chat's project has of its own beside its tools, made ready before
    /// the agent starts: skills, instructions, and what the agent has for every chat that it goes without. Empty outside a
    /// project. What goes wrong is said once and never stops the chat.
    private func projectKit() async -> ProjectChatKit {
        guard let project = projectSpaceID else { return ProjectChatKit() }
        var kit = ProjectChatKit()
        let hasSkills = ProjectSkills.hasSkills(in: project), words = ProjectInstructions.text(in: project)
        kit.leftOut = ProjectSharedTools.leftOut(for: choice.kind, in: project)
        guard hasSkills || !words.isEmpty || !kit.leftOut.isEmpty else { return kit }
        if let problem = AgentPaneServices.launcher?.projectKitProblem(choice.kind) {
            let on = kit.leftOut.isEmpty ? "" : " What you turned off in this project is on in it."
            sayAboutKit(hasSkills || !words.isEmpty ? "\(problem) This chat goes on without them.\(on)"
                : "\(choice.displayName) can't leave out what you turned off in this project, so it is on in this chat.")
            return ProjectChatKit()
        }
        if !words.isEmpty {
            kit.instructions = words
            if choice.kind == .opencode {
                do { kit.instructionsFile = try await ProjectInstructions.copy(in: project) } catch {
                    sayAboutKit("The project's instructions couldn't be made ready: \(error.localizedDescription)")
                }
            }
        }
        guard hasSkills else { return kit }
        if choice.kind == .claude {
            let plugins = await ProjectPlugins.folders(in: project)
            kit.plugins = plugins.folders
            for plugin in plugins.failed { sayAboutKit("The plugin \(plugin.name) was left out: \(plugin.why)") }
        }
        do {
            kit.skills = try await ProjectSkills.copy(for: choice.kind, in: project)
            for skill in ProjectSkills.skills(in: project) where skill.isLeftOut {
                sayAboutKit("The skill \(skill.name) was left out: \(skill.problem ?? "")")
            }
        } catch {
            sayAboutKit("The project's skills couldn't be made ready: \(error.localizedDescription)")
        }
        return kit
    }

    private func give(_ kit: ProjectChatKit, to options: inout AgentChatSessionOptions, agent: AgentChatAgentInfo) {
        options.leftOut = kit.leftOut
        // (OpenCode reads its file: it was named when the agent was started.)
        if let words = kit.instructions, choice.kind != .opencode {
            options.projectInstructions = words
            if !agent.acceptsInstructions {
                sayAboutKit("This version of \(choice.displayName) can't take the project's instructions. Update it to use them here.")
            }
        }
        options.pluginFolders = kit.plugins
        guard let skills = kit.skills else { return }
        options.skillsFolder = skills.skills
        guard ProjectSkillCopies.readsExtraRoots(choice.kind) else { return }
        options.additionalDirectories.append(skills.root)
        if !agent.acceptsAdditionalDirectories {
            sayAboutKit("This version of \(choice.displayName) can't load the project's skills. Update it to use them here.")
        }
    }

    private func hasSaid(_ text: String) -> Bool {
        entries.contains { if case .notice(text, _) = $0.kind { true } else { false } }
    }

    /// Once in a chat, however often its agent starts again (its saved lines count too).
    private func sayAboutKit(_ text: String) {
        guard phase == .starting, !hasSaid(text) else { return }
        appendEntry(.notice(text: text, isProblem: true))
    }

    /// (Project tools, 2026-12-22) Some agents open a session only once its MCP servers answered. When that takes too long,
    /// the chat goes on without the project's own: a slow tool must not cost the person the chat.
    private func withoutSlowTools(_ options: inout AgentChatSessionOptions,
                                  _ open: (AgentChatSessionOptions) async throws -> String) async throws -> String {
        do {
            return try await open(options)
        } catch AgentChatError.timedOut(let method) {
            guard !options.projectServers.isEmpty, phase == .starting else { throw AgentChatError.timedOut(method) }
            options.projectServers = []
            let id = try await open(options)
            if phase == .starting {
                appendEntry(.notice(text: "The project's tools took too long to start. This chat goes on without them.", isProblem: true))
            }
            return id
        }
    }

    /// When reopening or waking a session whose saved `cwd` still exists elsewhere (e.g. a coordinator's first folder
    /// was removed or reordered), keep the chat's current `workingFolder` in `additionalDirectories`.
    static func keepWorkingFolder(for cwd: String?, workplace: AgentChatWorkplace, in options: inout AgentChatSessionOptions) {
        guard let cwd, let working = workplace.workingFolder,
              URL(fileURLWithPath: cwd, isDirectory: true).resolvingSymlinksInPath().standardizedFileURL.path
                  != working.resolvingSymlinksInPath().standardizedFileURL.path else { return }
        options.additionalDirectories.append(working)
    }

    private func failWake(_ text: String) {
        contentAfterWake = nil
        setStartingNote(nil)
        appendEntry(.notice(text: text, isProblem: true))
        // (PR agent commands) The message that was to wake it never went: back in the box (`fail`).
        fail(text)
        shutDownAgent(keepsFiles: true)
    }

    /// A coordinator note that never started goes back to its project's inbox, and its row leaves the transcript.
    @discardableResult
    private func takeBackWaitingNote() -> Bool {
        guard let id = pendingNoteID else { return false }
        pendingNoteID = nil
        if let index = entries.firstIndex(where: { $0.id == id }) {
            entries.remove(at: index)
            dirty = []
            needsReload = true
            scheduleFlush()
            if projectSpaceID != nil { ProjectCoordinator.persist(self) }
        }
        if let project = projectSpaceID { ProjectInbox.noteStopped(id, in: project) }
        return true
    }

    private func fail(_ reason: String) {
        guard phase != .closed else { return }
        _ = takeBackWaitingNote()
        // (2026-12-29) What its coordinator sent goes with it. It was told that it's on its way, and would wait for this thread.
        let lost = queuedMessages.map(\.from) + (contentAfterWake == nil ? [] : [newestMessage?.from])
        let isAwaited = phase == .starting && !isTakingOver && !isSetAside && !isBehind
            && lost.contains { $0 == "the coordinator" || $0 == "the coordinator's plan" || $0 == Self.forwardedSource }
        if phase == .starting, choice.kind == .claude { AgentPaneLauncher.shared.forgetOwnClaudeCode() }
        turnStartedAt = nil
        if showsSavedEntries { settleRestoredArtifacts() }
        settleArtifactCards()
        forgetAllowed()
        if isTakingOver {
            // (The one that was to wake it is one of them.)
            (textAfterWake, filesAfterWake, afarAfterWake) = (nil, [], [])
            takeBackSent()
        }
        keepUnsentFromAfar()
        if let words = textAfterWake { keepUnsent([words]) }
        // (Review) Their files too: back with the box's files (on disk until the chat closes).
        if !filesAfterWake.isEmpty {
            sayLeftOut(attachments.giveBack(filesAfterWake))
            if textAfterWake == nil { keepUnsent([]) }
        }
        textAfterWake = nil
        filesAfterWake = []
        contentAfterWake = nil
        if answerAfterWake {
            answerAfterWake = false
            appendEntry(.notice(text: "Your answer wasn't sent: this chat stopped.", isProblem: true))
        }
        endOpenForms()
        startsWhenWoken = false
        setPhase(.failed(reason))
        dropQueuedMessages()
        returnQueueToBox(saying: "this chat stopped")
        settleMessage(arrived: false)
        let isTold = whenItCantStart
        whenItCantStart = []
        // (With another agent in its place the messages go to that one, or wait for Try again.)
        if !isTakingOver, !isSetAside, !isBehind { isTold.forEach { $0() } }
        if isAwaited {
            reportedThisTurn = false
            reportedStuckThisTurn = false
            ProjectInbox.turnEnded(self, outcome: .failed(reason))
        }
        // (PR 97 review) A thread woken only to take a message, whose agent then couldn't start, goes back to sleep
        // (it doesn't hold one of the project's running places with nothing to show for it).
        if wokenForMessage {
            wokenForMessage = false
            // (iPhone) What was written there would go with it.
            guard unsentFromAfar.isEmpty else { return }
            Task { @MainActor [weak self] in
                guard let self, self.phase != .closed else { return }
                ProjectSpaces.controller(of: self)?.closeChat(self, ask: false, reselect: false)
            }
        }
    }

    /// (Playtest) A chat that can't go on drops the messages waiting for it (from the coordinator or a hand-off) and says so,
    /// so nothing (the coordinator's tools included) counts them as still on their way.
    private func dropQueuedMessages() {
        // (PR agent commands) The person's own (a first message, a hand-off note they sent) go back in the box; only the
        // others' are dropped with a line.
        let persons = queuedMessages.filter { Self.isThePersons($0.from) && $0.forward == nil }
        if !persons.isEmpty {
            keepUnsent(persons.map(\.text))
            queuedMessages.removeAll { Self.isThePersons($0.from) && $0.forward == nil }
        }
        // (Codex's questions) The person's answers have no row to point at: they are named.
        let waiting = queuedMessages.count
        queuedMessages.removeAll { $0.from == Self.codexAnswerSource }
        if queuedMessages.count < waiting {
            appendEntry(.notice(text: "Your answer wasn't sent: this chat stopped.", isProblem: true))
        }
        guard !queuedMessages.isEmpty else { return }
        let count = queuedMessages.count
        let first = queuedMessages.first?.from
        // (2026-12-17) The person's own forwarded message is named as theirs.
        let from = first == Self.forwardedSource ? "the coordinator (your forwarded message)" : first.map(Self.plainSource)
        let what = count == 1 ? (from.map { "The message from \($0)" } ?? "A waiting message")
                              : "\(count) waiting messages" + (from.map { " from \($0)" } ?? "")
        // (They go with Try again, or back to the agent before.)
        guard !isTakingOver else {
            appendEntry(.notice(text: "\(what) \(count == 1 ? "wasn't" : "weren't") sent.", isProblem: true))
            unsentNoticeID = entries.last?.id
            return
        }
        forgetQueuedForwards()
        queuedMessages = []
        appendEntry(.notice(text: "\(what) \(count == 1 ? "wasn't" : "weren't") sent: this chat stopped.", isProblem: true))
    }

    /// (Review) Forwards that never went aren't counted as this thread's ("already has it", "also in t3").
    private func forgetQueuedForwards() {
        for case let key? in queuedMessages.map({ $0.forward?.key }) { ProjectForwards.forget(key, thread: projectKey) }
    }

    /// Ends the chat: the agent's process, its MCP key, its session. Idempotent; the transcript stays readable.
    func close() {
        guard phase != .closed else { return }
        _ = takeBackWaitingNote()
        closeCount += 1
        before?.close()
        before = nil
        endNaming()
        stopSkillWatch()
        if let waiter = projectServersWaiter {
            // The card stays in the transcript, no longer waiting.
            updateCard(waiter.id) { card in
                if case .projectServers(let folder, let servers, nil) = card.kind {
                    card.kind = .projectServers(folder: folder, servers: servers, answer: "closed")
                }
            }
            finishProjectServersWait(waiter.id)
        }
        settleArtifactCards()
        // The client's close answers every question it still holds `cancelled`.
        let waiting = permissionQueue
        permissionQueue = []
        (localQuestions, heldBack) = ([], [:])
        endMachineAsks()
        endNotificationAsks()
        finishStartupOverrides(.refused("The chat closed before confirming its startup model/effort overrides."))
        // (Another agent that took the chat over has its key, and works on.)
        if !ProjectSpaces.allChats.contains(where: { $0 !== self && $0.projectKey == projectKey && $0.phase != .closed }) { AgentMachineWork.shared.chatEnded(projectKey) }
        forgetAllowed()
        dropOpenForms()
        forgetForms()
        if !waiting.isEmpty {
            for request in waiting { ProjectCoordinator.noteAnswer(self, requestID: request.id, optionKind: "ended") }
            ProjectCoordinator.permissionsChanged(self)
        }
        contentAfterWake = nil
        forgetQueuedForwards()
        queuedMessages = []
        // (Review) The person's queue ends with the chat (a closed chat can't send; ⌘W asks first while work waits).
        personQueue = AgentPaneMessageQueue()
        releaseSlot()
        if phase == .running { markInterruptedByQuit() }
        revealAll()
        endStreamingReply()
        setPhase(.closed)
        settleMessage(arrived: false)
        shutDownAgent(deletesUnused: true)
        AgentRunSlots.shared.chatClosed()
    }

    /// Marks any in-progress activity row as interrupted/stopped when the chat closes mid-turn (e.g. Aere quitting),
    /// so it restores as "Stopped" instead of "Worked".
    func markInterruptedByQuit() {
        for index in entries.indices.reversed() {
            switch entries[index].kind {
            case .user where Self.startsTurn(entries[index]): return
            case .activity(var activity):
                guard activity.isRunning || activity.hasOpenStep else { continue }
                activity.stop(interrupted: true)
                for tool in activity.tools.indices where activity.tools[tool].status == .pending || activity.tools[tool].status == .inProgress {
                    let before = activity.tools[tool]
                    activity.tools[tool].status = .failed
                    activity.tools[tool].wasStopped = true
                    activity.tools[tool].keepTime(of: before)
                }
                entries[index].kind = .activity(activity)
                markDirty(index)
            default: continue
            }
        }
    }

    /// Stops the process, revokes the key, closes the session (the transcript and phase stay).
    /// (Review) `keepsFiles`: a start or wake that failed keeps the files in the box (the person's, to send again); they
    /// go when the chat closes.
    /// `deletesUnused`: a session that never got a message goes from the agent's own history too (some agents, like
    /// OpenCode, write it down at once, so every chat opened and closed left an empty one there).
    private func shutDownAgent(keepsFiles: Bool = false, deletesUnused: Bool = false) {
        endBackgroundHold()
        holdBeforeMessage = .none
        backgroundTasks = 0
        agentInTurn = false
        // (Review) Every way the agent goes (a failure, a switch, a restart) ends the watch too; a new agent starts its own.
        stopSkillWatch()
        revealAll()
        if !keepsFiles { attachments.removeAll() }
        releaseSlot()
        cancelRest()
        clientGeneration += 1
        eventsTask?.cancel()
        eventsTask = nil
        let earlier = keptFolderCleanup, own = ownFolder
        let removal: @MainActor () -> Void = {
            earlier?()
            if let own { AgentChatFolders.closed(own) }
        }
        keptFolderCleanup = nil
        if let client {
            self.client = nil
            closingClients += 1
            let unused = deletesUnused ? unusedSessionID : nil
            Task {
                if let unused {
                    // An agent that doesn't answer is closed anyway, which ends the question too.
                    let limit = Task {
                        try? await Task.sleep(for: .seconds(1))
                        if !Task.isCancelled { await client.close() }
                    }
                    try? await client.deleteSession(unused)
                    limit.cancel()
                }
                await client.close()
                removal()
                self.closingClients -= 1
            }
        } else {
            removal()
        }
        releaseSession()
    }

    /// The agent's session when this chat made it and never sent anything to it, and the agent can delete sessions.
    private var unusedSessionID: String? {
        guard !leavesSessionToDelete, !sessionOnDisk, let id = agentSessionID, unsavedLastChat?.sessionID == id, agentInfo?.canDeleteSessions == true else { return nil }
        return id
    }

    private func releaseSession() {
        guard let id = sessionID else { return }
        sessionID = nil
        session = nil
        AgentPaneServices.keys?.revokeKey(for: id)
        AgentSessionManager.shared.closeSession(id)
    }

    /// (Playtest) The agent's program ended while the chat was starting or waking ("The agent stopped (exit 1)."); the
    /// start's own failure reports it. Cleared whenever a new program is attached.
    private var exitedWhileStarting: String?

    /// (Playtest) Agent programs of this chat still closing.
    private var closingClients = 0

    /// (Playtest) Waits (at most `seconds`) until the agent's program has ended, so nothing it still does (a tool
    /// finishing as it closes) lands after its folder was checked or removed.
    func waitForAgentToEnd(within seconds: TimeInterval) async {
        let deadline = Date().addingTimeInterval(seconds)
        while closingClients > 0, Date() < deadline {
            try? await Task.sleep(for: .milliseconds(20))
        }
    }

    /// The session's id while it is open (the pane's Watch tab and audit rows use it).
    var openSessionID: AgentSessionID? { sessionID }

    /// Tests: attach a session id without opening a live WKWebView session.
    func setSessionIDForTests(_ id: AgentSessionID?) { sessionID = id }
}
