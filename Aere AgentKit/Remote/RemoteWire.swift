//
//  RemoteWire.swift
//  AereAgentKit
//
//  (Your Machines, step 1, 2026-12-22) What two Aeres say to each other when one opens the other's projects over SSH
//  (docs/features/your-machines.md). The Mac a project lives on is the host; the Mac looking at it is the client. The
//  host keeps everything: the client only draws what it is sent and sends back what the person wrote or pressed.
//
//  One JSON object per line, both ways, through `ssh … aere attach` and the host's own agent socket.
//    - First the handshake (`RemoteGreeting`, RemoteHandshake.swift): both sides prove their keys, and a device the host
//      doesn't know waits until the person allows it there.
//    - Then `RemoteRequest` lines from the client and `RemoteNumbered` lines from the host. Every host line has the next
//      number, so a later version can ask for what it missed; this one gets everything again when it reconnects.
//    - A line either side doesn't know is skipped, never an error: a newer Aere may say more.
//
//  These types are the wire's own. Aere's chat types change with the app; these change only with `RemoteWire.version`.
//

import Foundation

nonisolated public enum RemoteWire {
    /// Both sides send theirs; the lower one is spoken. A side that can't go that low says so (`RemoteTrouble`).
    /// 2 (2026-12-23): a device says what kind it is, and can ask for the end of a chat only.
    public static let version = 2
    public static let oldestVersion = 1

    /// The longest line either side reads (the agent socket's own limit).
    public static let maxLineBytes = 8 * 1024 * 1024
    /// What one chat's lines are fitted under, so a line never comes near `maxLineBytes`.
    public static let maxChatBytes = 3 * 1024 * 1024
    /// The same for a phone, which asks for the end of a chat only: for each so many entries it asks for.
    public static let maxEndingBytes = 400 * 1024
    public static let endingEntries = 40
    /// The newest entries of a chat that travel.
    public static let maxEntries = 200
    public static let maxToolCharacters = 4_000
    public static let maxTextCharacters = 60_000
    /// Above this what an agent asks isn't sent whole, so it can't be answered from the other Mac.
    public static let maxAskBytes = 1_000_000
    /// What the person may send in one message.
    public static let maxMessageCharacters = 100_000

    /// The project of a chat that is in none.
    public static let noProject = UUID(uuid: (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0))

    static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.withoutEscapingSlashes, .sortedKeys]
        encoder.dateEncodingStrategy = .secondsSince1970
        return encoder
    }()
    static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return decoder
    }()

    /// `value` as one line, without its newline.
    public static func line(_ value: some Encodable) -> Data { (try? encoder.encode(value)) ?? Data("{}".utf8) }

    /// Nil for a line this version doesn't know.
    public static func read<T: Decodable>(_ type: T.Type, from line: Data) -> T? {
        guard line.count <= maxLineBytes else { return nil }
        return try? decoder.decode(type, from: line)
    }

    /// Suffix appended by `clipped(_:to:)` when text is truncated for the wire.
    public static let clippedSuffix = "\n… (cut here, the rest is on that Mac)"

    /// At most `limit` characters of `text`, saying that it was cut.
    public static func clipped(_ text: String, to limit: Int) -> String {
        guard text.utf8.count > limit, text.count > limit else { return text }
        return String(text.prefix(limit)) + clippedSuffix
    }
    /// What `RemoteChatState.waiting` says of a message.
    public static func inLine(_ text: String) -> String { clipped(text, to: maxToolCharacters) }
}

// MARK: - What the client asks

/// `id`: made by the client, one per press. The host answers it once (`RemoteEvent.done`) and acts once, also when the
/// client sends it again because the connection dropped before the answer came.
nonisolated public enum RemoteRequest: Codable, Equatable, Sendable {
    /// Show this chat from now on: the host sends all of it, then its changes. `have`: how far this device is with it already;
    /// if the host still knows what came after that, only that is sent.
    /// `most`: only so many of its newest entries (a phone on the road). More: `watch` again with a higher number.
    case watch(chat: UUID, have: RemoteMark?, most: Int? = nil)
    case unwatch(chat: UUID)
    /// The person here looked at this chat after its turn ended (`RemoteChatState.isUnseen`).
    case seen(chat: UUID)
    /// `chat` nil: the project's coordinator, started if the project has none yet. `files`: what goes with it, given with `file` before.
    /// `next`: another agent goes on with this thread or coordinator, from this message on. Where that one has the chat already it is a message
    /// like any other. Only where `RemoteProjects.switchesProjectAgents` is said.
    /// `asked`: the question the person had in front of them as they pressed Send (`RemoteAsk.id`), "" for none: only that one is answered by it.
    /// Nil: from an Aere that doesn't say.
    /// `replyTo`: optional reference to an earlier message in the same chat (`a6` Option A).
    case send(id: String, project: UUID, chat: UUID?, text: String, files: [UUID]? = nil, next: RemoteNextAgent? = nil, asked: String? = nil, replyTo: AgentMessageReply? = nil)
    case stop(id: String, chat: UUID)
    /// The person's answer to a question on screen: one of its options, or their own words / several choices.
    case answer(id: String, chat: UUID, request: String, option: String?, words: [String]?)
    /// The person's yes to a change an agent wants to make to its project (`AgentChatQuestion.change`), with the keys they typed for it, by
    /// name. `answer` can only say no to one: an app that doesn't know this can't show what the yes would do.
    case approve(id: String, chat: UUID, request: String, keys: [String: String])
    /// A button on one of Aere's cards in a chat ("allow_once", "start.0"), or words typed into it.
    case card(id: String, chat: UUID, card: UUID, action: String?, words: [String]?)
    /// ‹ and › on a question asked together with others: back to the one before, or on with the answer it has.
    case move(id: String, chat: UUID, request: String, back: Bool)
    /// This device's own SSH key ("ssh-ed25519 …"), to let it in from now on (RemoteSetup.swift). Only after the person allowed it.
    case register(id: String, key: String)
    /// The projects there, changed from here. Only where `RemoteProjects.agents` is said: an Aere from before that makes them at the Mac.
    case project(id: String, RemoteProjectChange)
    /// The folders there, to pick one for a project or a chat. Answered once with `RemoteEvent.folders`, never sent again by itself.
    /// `path`: nil: where to begin. Only where `RemoteProjects.agents` is said.
    case folders(id: String, path: String?)
    /// (A phone) What a project's page shows of how it is set up. Answered once with `RemoteEvent.projectSettings`, never sent again by
    /// itself. Only where `RemoteProjects.changesProjects` is said.
    case projectSettings(id: String, project: UUID)
    /// One of the pictures, videos and sounds of a chat this device looks at. Answered once with `RemoteEvent.media`, never sent again by
    /// itself. Only where `RemoteProjects.showsMedia` is said.
    case media(id: String, chat: UUID, RemoteMediaAsk)
    /// (A phone) Something an agent made. `chat`: one this device looks at that has a card of it, or the project (`noProject`: the chats
    /// outside projects) that lists it (`RemoteEvent.artifacts`). Answered once with `RemoteEvent.artifact`. Only where
    /// `RemoteProjects.showsArtifacts` is said.
    case artifact(id: String, chat: UUID, RemoteArtifactAsk)
    /// (A phone) The person renames or deletes one of those a project lists, or takes an older version again. Only where
    /// `RemoteProjects.listsArtifacts` is said.
    case artifactEdit(id: String, project: UUID, artifact: UUID, RemoteArtifactEdit)
    /// (A phone) A part of a file for its next message. Answered with `RemoteEvent.file`. Only where `RemoteProjects.takesFiles` is said.
    case file(id: String, RemoteFilePart)
    /// A chat of its own there, outside projects. `chat`: its key, made here, so that it is made once and can be opened at once.
    /// Only where `RemoteProjects.chats` is said. `setup`: only where `RemoteProjects.takesPicks` is.
    /// `project`: a thread of that project instead, which works where the project's threads work (`folder` says nothing then). Only where
    /// `RemoteProjects.startsThreads` is said.
    case newChat(id: String, chat: UUID, folder: String?, agent: String?, text: String, setup: RemoteChatSetup? = nil, files: [UUID]? = nil, project: UUID? = nil)
    /// Another model, mode or amount of thinking for a chat: one of the choices `RemoteEvent.options` said it has. `isSure`: as
    /// `RemoteChatSetup.isSure`, for one that is `onlyThere`.
    case option(id: String, chat: UUID, option: String, value: String, isSure: Bool? = nil)
    /// A folder comes into a chat that is awake there, leaves it, or is worked in another way. `path`: whole; one that comes has to be one a
    /// phone is shown (`RemoteFolderLook.isOffered`). Only where `RemoteProjects.takesFolders` is said.
    case chatFolder(id: String, chat: UUID, path: String, RemoteFolderChange)
    /// A thread, or a chat outside projects, is renamed, settled or taken away. Only where `RemoteProjects.takesEdits` is said.
    case edit(id: String, chat: UUID, RemoteChatEdit)
    /// One of the person's messages that wait there (`RemoteChatState.held`). `text`: what it says, so that it is never another one.
    case queue(id: String, chat: UUID, item: Int, text: String, RemoteQueueEdit)
    /// (A phone) Tell it, or not any more, when an agent needs the person while the app is closed. `account`: whose iCloud the phone
    /// uses (`RemoteAlertAccount`), since an alert only gets to the same person's. Only after `RemoteEvent.alerts` said it is possible.
    case alerts(id: String, on: Bool, account: String?)
    /// (A phone) One alert in a few seconds, to see that they arrive.
    case tryAlert(id: String)
    /// (A phone) About a newer Aere there. Answered before that Aere restarts for it. Only after `RemoteEvent.update` was said.
    case update(id: String, RemoteUpdateAsk)
    /// (A phone) How much of each agent's plan is used, as each says it now. Answered with `RemoteEvent.usage` for every agent; one nobody
    /// used there for a while is asked first. Only where `RemoteProjects.saysUsage` is said.
    case usage
    /// (A phone) What the agents there remember across chats (`RemoteEvent.notes`), now and whenever it changes, until it says false. Only
    /// where `RemoteProjects.keepsNotes` is said, and so for the next two.
    case notes(Bool)
    /// (A phone) The text of one. Answered once with `RemoteEvent.note`.
    case note(id: String, owner: UUID, file: String)
    case changeNote(id: String, RemoteNoteChange)
    /// (A phone) What this agent there has for all of its chats (`RemoteEvent.plugins`), now and whenever it changes, until another one is
    /// asked for or none (nil). `agent`: one of `RemoteProjects.pluginAgents`; only where that is said, and so for the next one.
    case plugins(agent: String?)
    case changePlugin(id: String, agent: String, item: String, RemotePluginChange)
    /// (A phone) How the agents there work (`RemoteEvent.settings`), now and whenever it changes, until it says false. Only where
    /// `RemoteProjects.takesSettings` is said, and so for the next one.
    case settings(Bool)
    case changeSetting(id: String, RemoteSettingChange)
    /// (A phone) A key of the person's for an agent there. Answered once with `RemoteEvent.keyChanged`: no press, for those are kept and sent
    /// again. Only for an agent whose `RemoteAgentSettings.Agent.keys` are said.
    case changeKey(id: String, RemoteKeyChange)
    /// (A phone) One step of signing an agent in again. `run`: made by the phone at the start, the same for all its steps. Answered as soon as
    /// that Mac has it; how it goes on is `RemoteEvent.signIn`. Only where `RemoteProjects.signIns` is said.
    case signIn(id: String, run: UUID, RemoteSignInAsk)
    /// A page here loads from a server there (RemotePort.swift). Only where `RemoteProjects.opensPorts` says so.
    case port(stream: Int, RemotePortMessage)
    /// A terminal there, or its screen (RemoteBytes.swift). Only after `RemoteEvent.grants` said that this device may.
    case stream(Int, RemoteBytesMessage)
    /// The person here wants that: the person there is asked. Answered at once, before they answer: what they say is `RemoteEvent.grants`.
    /// Only after `RemoteEvent.grants` was said.
    case askGrant(id: String, RemoteGrantAsk)
    /// Whether the agents there may use this Mac's browser (`RemoteEvent.browse`). Said after every welcome and when it changed.
    case offersBrowser(Bool)
    /// The person here is being asked something (true), or answered it, before `RemoteEvent.browse` with this id can go on.
    case browseWaits(id: String, Bool)
    /// "Stop working there": one of `RemoteChatState.machines`.
    case stopWork(id: String, chat: UUID, machine: UUID)
    /// What came of it: the app's own result or error, as JSON. `mayRead`: the page it left may be read without asking again.
    case browsed(id: String, result: String?, error: String?, mayRead: Bool)
    /// (Direct connection) The person allowed the host on this Mac too, so it may open this one's projects now. Said after every welcome
    /// on a direct line, with where this Mac is to be found.
    case mutual(RemoteAbout)
    /// This Mac doesn't know the host any more: it was removed here, or nothing came of connecting them.
    /// It is to forget this one too.
    case forgetMe
    /// (Direct connection) That Mac knows this one, but not the other way round: its person is to be asked once more, so that both see the
    /// digits. What this one may do there until then stays.
    case askAgain
    case ping

    /// The press this is, for the ones that do something.
    public var pressID: String? {
        switch self {
        case .send(let id, _, _, _, _, _, _, _), .stop(let id, _), .answer(let id, _, _, _, _), .approve(let id, _, _, _), .card(let id, _, _, _, _), .move(let id, _, _, _),
             .register(let id, _), .project(let id, _), .newChat(let id, _, _, _, _, _, _, _), .option(let id, _, _, _, _), .chatFolder(let id, _, _, _), .edit(let id, _, _), .queue(let id, _, _, _, _), .alerts(let id, _, _), .tryAlert(let id), .update(let id, _),
             .changeNote(let id, _), .changeSetting(let id, _), .changePlugin(let id, _, _, _), .artifactEdit(let id, _, _, _), .signIn(let id, _, _), .askGrant(let id, _), .stopWork(let id, _, _): id
        case .watch, .unwatch, .seen, .folders, .projectSettings, .media, .artifact, .file, .usage, .notes, .note, .plugins, .settings, .changeKey, .port, .stream, .offersBrowser, .browseWaits, .browsed, .mutual, .forgetMe, .askAgain, .ping: nil
        }
    }
}

/// (2026-12-23) A project is made on any machine from any other (docs/features/your-machines.md); on one without a screen there is no
/// other way (docs/features/linux-host.md).
nonisolated public enum RemoteProjectChange: Codable, Equatable, Sendable {
    /// `folder`: on that machine, "~/code/app". `agent`: for its coordinator (`RemoteAgent.kind`); nil: the first that is ready.
    /// `icon`: the app's `ProjectIcon`, as JSON. A Mac also makes one without a folder ("").
    /// `id`: what it is to be known by, so that whoever asks can open it. From a phone only where `RemoteProjects.makesProjects` is said, and
    /// only in a folder that `RemoteFolderLook.isOffered`.
    case add(folder: String, name: String?, agent: String?, icon: String? = nil, id: UUID? = nil)
    case rename(project: UUID, name: String)
    /// The project and its chats. Its folder stays.
    case remove(project: UUID)
    /// A new empty folder, inside a folder that is there. From a phone only where `RemoteProjects.makesFolders` is said, and only where
    /// `RemoteFolderLook.mayMake`.
    case makeFolder(path: String)
    /// (A phone, and only where `RemoteProjects.changesProjects` is said) No alerts from it, or again.
    case mute(project: UUID, Bool)
    /// (The same) Out of the list. Nothing of it goes, and it is brought back on that Mac.
    case archive(project: UUID)
    /// (A phone, and from here to `disallow` only where `RemoteProjects.setsUpProjects` is said) Back into the list.
    case unarchive(project: UUID)
    /// `RemoteProject.icon`.
    case icon(project: UUID, String)
    /// Its coordinator starts over: the old chat is deleted, as a thread is. The threads stay. `chat`: that old one, so that it is never
    /// another one when it is asked again.
    case newCoordinator(project: UUID, chat: UUID)
    case folder(project: UUID, path: String, RemoteFolderChange)
    /// A `RemoteProjectSettings.Part.id`.
    case part(project: UUID, part: String, RemotePartChange)
    /// (Only where `RemoteProjectSettings.agentItems` is said) Something its agents have for every chat, on or off in this project's.
    case agentItem(project: UUID, item: String, on: Bool)
    /// Its threads ask again for this. `rule`: a `RemoteProjectSettings.Allowed.id`.
    case disallow(project: UUID, rule: String)
    /// (Only where `RemoteProjects.changesProjects` is said) What its new chats start with. `before`: what stood there (`RemoteProjectSettings`), so that words written there meanwhile
    /// aren't lost.
    case instruct(project: UUID, String, before: String)
    /// (The same) One of the models it uses: a `RemoteOption.id` of `RemoteProjectSettings.models`, and one of its choices.
    case model(project: UUID, option: String, value: String)
    /// Sets a project's effort override for `option` (a `RemoteOption.id` in `RemoteProjectSettings.models`) on `model`.
    /// Empty `value` clears the override back to the AI Agents default / harness default.
    case modelEffort(project: UUID, option: String, model: String, value: String)
    /// Clears all per-project model overrides so the project uses global AI Agents defaults again.
    case resetModels(project: UUID)
    /// (Only where `RemoteProjectSettings.agentsMay` is said, and so for the next) Whether its agents may change it: a `RemoteProjectSettings.AgentsMay`.
    case agentsMay(project: UUID, String)
    /// Undoes one of `RemoteProjectSettings.changes`, or puts it back.
    case agentChange(project: UUID, change: UUID, isUndone: Bool)
    /// Looks again which agents are there: the person has installed one. `RemoteProjects.agents` is up to date when it is done.
    case lookForAgents
}

/// An agent that is ready on a machine whose projects are made from here.
nonisolated public struct RemoteAgent: Codable, Equatable, Sendable, Identifiable {
    /// As `RemoteThread.agent`.
    public var kind: String
    public var name: String
    /// It said last that it isn't signed in there. Only a hint: somebody may have signed in since, so a chat with it can still be tried.
    public var isSignedOut: Bool?
    public var id: String { kind }
    public init(kind: String, name: String, isSignedOut: Bool? = nil) {
        self.kind = kind
        self.name = name
        self.isSignedOut = isSignedOut
    }
}

/// What the person does with a chat in a list. A project's coordinator stays as it is: it goes only with its project.
nonisolated public enum RemoteChatEdit: Codable, Equatable, Sendable {
    case rename(String)
    /// (A thread) It is done and rests, or is open again.
    case resolve, reopen
    /// (A thread) Pinned to the top of its list.
    case pin(Bool)
    /// (Outside projects) Out of the list. Its agent keeps it.
    case close
    /// For good. What nobody committed in its own copy is kept on that Mac, as when it is deleted there.
    case delete
    /// (A thread with `RemoteThread.merge`) Its work up to `commit` is merged into `into`, the branch its folder is on: what the person was shown.
    case bringIn(into: String, commit: String)
}

/// What a thread did in its own copy, and whether it fits into the project's folder.
nonisolated public struct RemoteMerge: Codable, Equatable, Sendable {
    /// The branch the folder is on.
    public var into: String
    public var commits: Int
    /// The last of them.
    public var commit: String
    /// It doesn't fit yet: what to ask the thread for. Nil: it does.
    public var asks: String?
    public init(into: String, commits: Int, commit: String, asks: String? = nil) {
        self.into = into
        self.commits = commits
        self.commit = commit
        self.asks = asks
    }
}

/// How a new chat is to start, besides its agent and folder.
nonisolated public struct RemoteChatSetup: Codable, Equatable, Sendable {
    /// `RemoteOption.id`: `RemoteOption.Choice.value`. What the agent doesn't offer any more is passed over.
    public var picks: [String: String]
    /// In a git project: its own copy of it, or right in the folder. Nil: as that Mac did last.
    public var ownCopy: Bool?
    /// The chat there that this one goes on from, with another agent: it works where that one did, whatever `folder` and `ownCopy` say, and
    /// its agent can look up what was said there. Only where `RemoteProjects.switchesAgents` is said.
    public var goesOnFrom: UUID?
    /// The person was warned of the mode they picked (`RemoteOption.Choice.onlyThere`). Only where `RemoteProjects.takesFreeModes` is said.
    public var isSure: Bool?
    /// More folders for the chat, or for a project's thread. Only where `RemoteProjects.takesFolders` is said.
    public var folders: [RemoteChatFolder]?
    public init(picks: [String: String] = [:], ownCopy: Bool? = nil, goesOnFrom: UUID? = nil, isSure: Bool? = nil, folders: [RemoteChatFolder]? = nil) {
        self.isSure = isSure
        self.folders = folders
        self.picks = picks
        self.ownCopy = ownCopy
        self.goesOnFrom = goesOnFrom
    }
}

/// The agent that goes on with a project's thread or its coordinator (`RemoteRequest.send`). The chat stays the same one, with all that was said.
nonisolated public struct RemoteNextAgent: Codable, Equatable, Sendable {
    /// `RemoteAgent.kind`.
    public var agent: String
    /// As `RemoteChatSetup.picks`. Without a model it gets the one its project says.
    public var picks: [String: String]
    /// As `RemoteChatSetup.isSure`.
    public var isSure: Bool?
    public init(agent: String, picks: [String: String] = [:], isSure: Bool? = nil) {
        self.agent = agent
        self.picks = picks
        self.isSure = isSure
    }
}

/// What an agent lets the person set for a chat from afar (its model, thinking and mode), as the agent itself says it: Aere has no list
/// of models or modes. What else an agent has to set stays at the Mac: Aere can't tell what it allows.
nonisolated public struct RemoteOption: Codable, Equatable, Sendable, Identifiable {
    public struct Choice: Codable, Equatable, Sendable, Identifiable {
        public var value: String
        public var name: String
        /// The agent's few words about it.
        public var line: String?
        /// The heading it stands under.
        public var group: String?
        /// A mode in which the agent never asks, or may not. Picked only at that Mac, or here after a warning (`RemoteProjects.takesFreeModes`).
        public var onlyThere: Bool?
        /// A model: what pays for it, where that Mac knows.
        public var pay: AgentPay?
        /// Per-model effort choices advertised live by the harness. Nil: not reported per model; empty: explicitly unsupported.
        public var supportedEfforts: [AgentModelEffort]?
        /// Harness-reported default effort value for this model choice (when provided).
        public var defaultEffort: String?
        public var id: String { value }
        public init(value: String, name: String, line: String? = nil, group: String? = nil, onlyThere: Bool? = nil, pay: AgentPay? = nil,
                    supportedEfforts: [AgentModelEffort]? = nil, defaultEffort: String? = nil) {
            self.value = value
            self.name = name
            self.line = line
            self.group = group
            self.onlyThere = onlyThere
            self.pay = pay
            self.supportedEfforts = supportedEfforts
            self.defaultEffort = defaultEffort
        }
    }
    public var id: String
    public var name: String
    /// "model", "mode", "thought_level", another harness category (e.g. "model_config"), or "option".
    public var kind: String
    /// The choice it is on (for a boolean option, "true" or "false").
    public var value: String
    public var choices: [Choice]
    /// Of the next chat's mode: the one that new chats begun at that Mac start in, where that is `Choice.onlyThere` and so isn't `value`.
    public var usual: String?
    /// True for a boolean toggle option (`value` is "true" or "false"). Nil on older hosts.
    public var isBoolean: Bool?
    /// Short description of the option itself (used for boolean toggles). Nil on older hosts.
    public var line: String?

    /// Some agents list hundreds of models.
    public static let maxChoices = 300

    public init(id: String, name: String, kind: String, value: String, choices: [Choice], usual: String? = nil,
                isBoolean: Bool? = nil, line: String? = nil) {
        self.usual = usual
        self.isBoolean = isBoolean
        self.line = line
        self.id = id
        self.name = name
        self.kind = kind
        self.value = value
        self.choices = choices
    }

    public var choice: Choice? { choices.first { $0.value == value } }
    public var isEffort: Bool {
        isBoolean != true && (kind == "thought_level" || kind == "reasoning_effort"
            || ["thought_level", "reasoning_effort", "effort"].contains(id.lowercased()))
    }
    public func takes(_ value: String) -> Bool {
        if isBoolean == true { return value == "true" || value == "false" }
        return choices.contains { $0.value == value }
    }

    public struct MenuGroup: Equatable, Sendable {
        public var title: String?
        public var isGo: Bool
        public var choices: [Choice]
        public init(title: String?, isGo: Bool, choices: [Choice]) {
            self.title = title
            self.isGo = isGo
            self.choices = choices
        }
    }

    public static func isGoModel(_ choice: Choice) -> Bool {
        AgentModelMenuOrdering.isGoModel(value: choice.value, group: choice.group)
    }

    /// Groups choices for iOS menus/sheets with **`OpenCode Go`** above **`Free`**.
    public func menuGroups(of choices: [Choice]) -> [MenuGroup] {
        var order: [String] = []
        var byKey: [String: (title: String?, choices: [Choice])] = [:]
        for choice in choices {
            var title = choice.group?.trimmingCharacters(in: .whitespacesAndNewlines)
            if title?.isEmpty == true { title = nil }
            if title == nil {
                if Self.isGoModel(choice) {
                    title = "OpenCode Go"
                } else if choice.pay?.kind == "free" {
                    title = "Free"
                }
            }
            let key = title?.lowercased() ?? ""
            if byKey[key] == nil {
                order.append(key)
                byKey[key] = (title, [])
            }
            byKey[key]?.choices.append(choice)
        }
        let sorted = order.enumerated().sorted { lhs, rhs in
            let leftRank = AgentModelMenuOrdering.rank(byKey[lhs.element]?.title)
            let rightRank = AgentModelMenuOrdering.rank(byKey[rhs.element]?.title)
            return leftRank == rightRank ? lhs.offset < rhs.offset : leftRank < rightRank
        }
        return sorted.compactMap { _, key in
            guard let entry = byKey[key], !entry.choices.isEmpty else { return nil }
            let isGo = entry.title?.localizedCaseInsensitiveCompare("OpenCode Go") == .orderedSame
            return MenuGroup(title: entry.title, isGo: isGo, choices: entry.choices)
        }
    }
}

nonisolated public struct RemoteOptions: Codable, Equatable, Sendable {
    /// `RemoteAgent.kind`.
    public var agent: String
    /// Nil: for the next chat with that agent.
    public var chat: UUID?
    public var options: [RemoteOption]
    /// That Mac doesn't know yet and is asking the agent: the list comes, or this again without it.
    public var isComing: Bool?
    public init(agent: String, chat: UUID? = nil, options: [RemoteOption], isComing: Bool? = nil) {
        self.agent = agent
        self.chat = chat
        self.options = options
        self.isComing = isComing
    }
}

/// One of an agent's commands and skills, as "/" lists them there.
nonisolated public struct RemoteAgentCommand: Codable, Equatable, Sendable, Identifiable {
    /// Without the "/".
    public var name: String
    public var line: String
    /// What to type after it.
    public var hint: String?
    /// A skill this agent only takes up in a new chat.
    public var inNewChat: Bool?
    /// Never sent to the agent, which doesn't know it: in its terminal the terminal does it, here the app (`Act`). One this version doesn't
    /// know isn't shown.
    public var act: String?
    /// Other names it has.
    public var aliases: [String]?
    public var id: String { name }

    public enum Act: String, CaseIterable, Sendable {
        case newChat, earlierChats, model, permissions, options, usage, rename, attach, copy, accounts, help, close, status
        /// The agent's servers and skills.
        case tools
    }

    public static let maxCommands = 500

    public init(name: String, line: String = "", hint: String? = nil, inNewChat: Bool? = nil, act: Act? = nil, aliases: [String]? = nil) {
        self.name = name
        self.line = line
        self.hint = hint
        self.inNewChat = inNewChat
        self.act = act?.rawValue
        self.aliases = aliases
    }
}

nonisolated public struct RemoteAgentCommands: Codable, Equatable, Sendable {
    /// `RemoteAgent.kind`.
    public var agent: String
    /// Nil: for the next chat with that agent.
    public var chat: UUID?
    public var commands: [RemoteAgentCommand]
    public init(agent: String, chat: UUID? = nil, commands: [RemoteAgentCommand]) {
        self.agent = agent
        self.chat = chat
        self.commands = commands
    }
}

// MARK: - What the host says

nonisolated public struct RemoteNumbered: Codable, Equatable, Sendable {
    public var n: Int
    /// Nil: something this version doesn't know (a newer Aere said it).
    public var event: RemoteEvent?
    public init(n: Int, event: RemoteEvent) {
        self.n = n
        self.event = event
    }

    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        n = try values.decode(Int.self, forKey: .n)
        event = try? values.decode(RemoteEvent.self, forKey: .event)
    }
}

nonisolated public enum RemoteEvent: Codable, Equatable, Sendable {
    /// Every project of that Mac with its threads. Sent at the start and whenever it changed.
    case projects(RemoteProjects)
    case chat(RemoteChat)
    case changed(RemoteChatChange)
    /// The chat isn't there any more (deleted, or its project was).
    case gone(chat: UUID)
    /// `problem`: why it wasn't done, in plain words. Nil: done.
    case done(id: String, problem: String?)
    case folders(id: String, RemoteFolders)
    /// Nil: that project isn't open there any more.
    case projectSettings(id: String, RemoteProjectSettings?)
    /// (To a phone) The project whose settings it asked for last is set up differently now. Only where `RemoteProjects.setsUpProjects` is said.
    case projectSetup(project: UUID, RemoteProjectSettings)
    case media(id: String, RemoteMedia)
    case artifact(id: String, RemoteArtifact)
    /// (To a phone) One it asked about has another version, name or picture now, or is deleted or back.
    case artifactChanged(UUID)
    /// (To a phone) Everything the agents of a project made, the newest change first, or of the chats outside projects
    /// (`RemoteWire.noProject`). For each of them after the first list of a connection, and again when it changed.
    case artifacts(project: UUID, [RemoteArtifactItem])
    case file(id: String, RemoteFileState)
    /// (To a phone) What this chat's pictures wait for may have changed: one was pressed there or on another device, or a step made a file.
    case mediaChanged(chat: UUID)
    /// (To a phone) What can be picked for an agent's next chat, or for one that is there. Said again when it changed.
    case options(RemoteOptions)
    /// (To a phone) What "/" offers in a chat that it looks at, or in an agent's next one. Said again when it changed.
    case commands(RemoteAgentCommands)
    /// (To a phone) How full a chat is that it looks at, or an agent's limits. Said again when it changed.
    case usage(RemoteUsage)
    /// (To a phone that asked) What the agents here remember across chats.
    case notes(RemoteNotes)
    /// (To a phone that asked) How the agents here work.
    case settings(RemoteAgentSettings)
    case keyChanged(id: String, RemoteKeyAnswer)
    /// `text` nil: there is none by that name any more.
    case note(id: String, text: String?)
    /// (To a phone that asked)
    case plugins(RemotePlugins)
    /// (The same, and with a project's settings) A small PNG, once per connection. `isWhole`: it has a ground of its own out to its edges;
    /// the others stand on a white tile.
    case kitPicture(key: String, Data, isWhole: Bool)
    /// (To the phone that started it) How far signing in an agent is.
    case signIn(RemoteSignIn)
    case port(stream: Int, RemotePortMessage)
    case stream(Int, RemoteBytesMessage)
    /// What the person here allowed this device besides the projects. Said at the start and whenever it changed; never by an Aere from before that.
    case grants(RemoteGrantState)
    /// The terminals here. Only to a device that may use them, at the start and whenever it changed.
    case terminals([RemoteTerminal])
    case alerts(RemoteAlertOffer)
    /// (To a phone) Which Aere this is, and whether a newer one can go in. Never said by one that doesn't update itself.
    case update(RemoteUpdate)
    /// An agent of `chat` wants something done in the client's browser: one of the app's steps, as JSON. Only to a device that said
    /// `RemoteRequest.offersBrowser(true)`, which asks its own person first.
    case browse(id: String, chat: UUID, agent: String, step: String)
    /// Nobody waits for that one any more.
    case stopBrowsing(id: String)
    /// `chat` ended there: what it had open in the client's browser is over.
    case browsingDone(chat: UUID)
    /// Said when the client offers its browser again after a break: the only chats that still have something open there.
    case browsingOpen(chats: [UUID])
    case pong
    /// The host ends the connection and says why; the client doesn't connect again by itself for these.
    case ended(RemoteEnding)
}

/// One folder there and what is in it, or where to begin.
nonisolated public struct RemoteFolders: Codable, Equatable, Sendable {
    public struct Folder: Codable, Hashable, Sendable, Identifiable {
        /// The whole path, "/Users/sam/code/app".
        public var path: String
        public var name: String
        /// It is a git project: its threads can each have their own copy.
        public var isGit: Bool?
        public var id: String { path }
        public init(path: String, name: String, isGit: Bool? = nil) {
            self.path = path
            self.name = name
            self.isGit = isGit
        }
    }
    /// The folder these are in, the way there from the home folder or the disk ("Home", "code"). Nil: where to begin.
    public var path: String?
    /// The folder around it. Nil: there is none to look at.
    public var parent: String?
    /// Those used there last, in front (only where to begin).
    public var recent: [Folder]?
    public var folders: [Folder]
    /// There are more than travel.
    public var isCut: Bool?
    /// Why it can't be looked at, in plain words.
    public var problem: String?

    public static let maxFolders = 500

    public init(path: String? = nil, parent: String? = nil, recent: [Folder]? = nil, folders: [Folder], isCut: Bool? = nil, problem: String? = nil) {
        self.path = path
        self.parent = parent
        self.recent = recent
        self.folders = folders
        self.isCut = isCut
        self.problem = problem
    }
}

nonisolated public enum RemoteEnding: String, Codable, Equatable, Sendable {
    /// The person switched "Let my other devices open this Mac's projects" off.
    case sharingOff
    /// The person removed this device in the host's list.
    case removed
    /// Agents were switched off there.
    case agentsOff
    /// Aere is quitting there.
    case quitting
}

nonisolated public struct RemoteProjects: Codable, Equatable, Sendable {
    public var projects: [RemoteProject]
    /// Sites that run there can be opened from here (`RemoteRequest.port`). Nil: an Aere from before that.
    public var opensPorts: Bool?
    /// (To a phone) Where this Mac can be reached now, as in its setup link: Tailscale may have come on since, or its network changed.
    public var addresses: [String]?
    /// Projects there are made, renamed and removed from here (`RemoteRequest.project`), with one of these agents. Nil: an Aere on a Mac
    /// from before that, where it is done at the Mac.
    public var agents: [RemoteAgent]?
    /// The version of the program on a Linux machine (`RemoteLinux.version`). Nil: a Mac.
    public var linuxProgram: String?
    /// It just started there and doesn't know its agents yet: `agents` is empty for now.
    public var looksForAgents: Bool?
    /// What that Mac is and where it is to be found. Nil: an Aere from before the direct connection.
    public var about: RemoteAbout?
    /// The chats there outside projects, the newest first (`RemoteWire.noProject`). Nil: an Aere from before that.
    /// To a phone only when one came, went or moved: otherwise nil is as before, and `changedChats` has the rows that say something else now.
    public var chats: [RemoteThread]?
    public var changedChats: [RemoteThread]?
    /// A chat's folder, model, mode and thinking can be picked from a phone (`RemoteChatSetup`, `RemoteRequest.option`).
    public var takesPicks: Bool?
    /// Threads and chats can be renamed, resolved, closed and deleted from afar (`RemoteRequest.edit`).
    public var takesEdits: Bool?
    /// Host understands `RemoteChatEdit.pin(Bool)` and persists pinned threads. Nil on older hosts.
    public var takesPins: Bool?
    /// A phone's message can bring files (`RemoteRequest.file`).
    public var takesFiles: Bool?
    /// A project's threads can be started from a phone (`RemoteRequest.newChat`).
    public var startsThreads: Bool?
    /// A phone can make a project (`RemoteProjectChange.add`).
    public var makesProjects: Bool?
    /// A phone can rename, mute and archive a project and change its instructions and models (`RemoteProjectSettings`).
    public var changesProjects: Bool?
    /// And the rest of how it is set up, its icon, its coordinator's chat, those that are archived and which are deleted.
    public var setsUpProjects: Bool?
    /// (To a phone) The projects that are archived there: only their names and icons. Only when that changed: nil is as before.
    public var archived: [RemoteProject]?
    /// A phone gets the pictures, videos and sounds of a chat (`RemoteRequest.media`).
    public var showsMedia: Bool?
    /// A phone can open what the agents made (`RemoteRequest.artifact`).
    public var showsArtifacts: Bool?
    /// And is told what there is (`RemoteEvent.artifacts`), with its versions, and changes it (`RemoteRequest.artifactEdit`).
    public var listsArtifacts: Bool?
    /// Designs are changed and commented on from a phone (`RemoteArtifactEdit.design`).
    public var changesDesigns: Bool?
    /// It says to a phone what its agents say about their usage (`RemoteUsage`).
    public var saysUsage: Bool?
    /// A phone can read and change what its agents remember across chats (`RemoteNotes`).
    public var keepsNotes: Bool?
    /// A chat outside projects can go on with another agent (`RemoteChatSetup.goesOnFrom`).
    public var switchesAgents: Bool?
    /// And so can a project's thread or its coordinator (`RemoteRequest.send`).
    public var switchesProjectAgents: Bool?
    /// A phone can make a folder (`RemoteProjectChange.makeFolder`).
    public var makesFolders: Bool?
    /// A phone that warned the person may pick a mode in which an agent never asks (`RemoteOption.Choice.onlyThere`), and allow what an agent
    /// asks for good (ACP's `allow_always`).
    public var takesFreeModes: Bool?
    /// A phone sees and changes how the agents there work (`RemoteAgentSettings`).
    public var takesSettings: Bool?
    /// Folders come and go in a chat there, also from a phone (`RemoteRequest.chatFolder`).
    public var takesFolders: Bool?
    /// The agents that are signed out there, or soon will be, and can be signed in again from a phone (`RemoteRequest.signIn`). Nil: an Aere
    /// from before that, where it is done at the Mac.
    public var signIns: [RemoteSignInOffer]?
    /// The agents whose plugins and skills a phone can see and change (`RemoteRequest.plugins`), whether they are on that Mac or not.
    public var pluginAgents: [RemoteAgent]?
    /// This host also answers desktop Macs for options, commands, usage, project settings, notes, artifacts, media and files
    /// (earlier Mac hosts answered only phones for these).
    public var macSharesAll: Bool?
    /// This host supports pinning and unpinning artifacts (`RemoteArtifactEdit.pin`).
    public var pinsArtifacts: Bool?
    public init(_ projects: [RemoteProject], opensPorts: Bool? = nil, agents: [RemoteAgent]? = nil, linuxProgram: String? = nil, looksForAgents: Bool? = nil,
                about: RemoteAbout? = nil, chats: [RemoteThread]? = nil, addresses: [String]? = nil, takesPicks: Bool? = nil, showsMedia: Bool? = nil, saysUsage: Bool? = nil,
                keepsNotes: Bool? = nil, switchesAgents: Bool? = nil, takesEdits: Bool? = nil, takesPins: Bool? = nil, takesFiles: Bool? = nil, startsThreads: Bool? = nil, makesProjects: Bool? = nil, changesProjects: Bool? = nil,
                showsArtifacts: Bool? = nil, listsArtifacts: Bool? = nil, setsUpProjects: Bool? = nil, archived: [RemoteProject]? = nil, signIns: [RemoteSignInOffer]? = nil,
                switchesProjectAgents: Bool? = nil, makesFolders: Bool? = nil, takesFreeModes: Bool? = nil, takesSettings: Bool? = nil, takesFolders: Bool? = nil, changesDesigns: Bool? = nil, pluginAgents: [RemoteAgent]? = nil, macSharesAll: Bool? = nil, pinsArtifacts: Bool? = nil) {
        self.pinsArtifacts = pinsArtifacts
        self.macSharesAll = macSharesAll
        self.takesFolders = takesFolders
        self.changesDesigns = changesDesigns
        self.takesFreeModes = takesFreeModes
        self.takesSettings = takesSettings
        self.makesFolders = makesFolders
        self.switchesProjectAgents = switchesProjectAgents
        self.signIns = signIns
        self.pluginAgents = pluginAgents
        self.setsUpProjects = setsUpProjects
        self.archived = archived
        self.listsArtifacts = listsArtifacts
        self.showsArtifacts = showsArtifacts
        self.changesProjects = changesProjects
        self.startsThreads = startsThreads
        self.makesProjects = makesProjects
        self.takesFiles = takesFiles
        self.takesEdits = takesEdits
        self.takesPins = takesPins
        self.keepsNotes = keepsNotes
        self.switchesAgents = switchesAgents
        self.showsMedia = showsMedia
        self.takesPicks = takesPicks
        self.saysUsage = saysUsage
        self.addresses = addresses
        self.about = about
        self.chats = chats
        self.projects = projects
        self.opensPorts = opensPorts
        self.agents = agents
        self.linuxProgram = linuxProgram
        self.looksForAgents = looksForAgents
    }

    /// What a phone that knows `known` still has to hear of the chats.
    public mutating func leaveOutChats(known: [RemoteThread]?) {
        guard let known, let now = chats, known.map(\.id) == now.map(\.id) else { return }
        let changed = zip(known, now).filter { $0 != $1 }.map(\.1)
        chats = nil
        changedChats = changed.isEmpty ? nil : changed
    }

    /// The chats after this was said to one that had `known`.
    public func chats(after known: [RemoteThread]?) -> [RemoteThread]? {
        if let chats { return chats }
        guard let changedChats else { return known }
        let new = Dictionary(changedChats.map { ($0.id, $0) }) { $1 }
        return known?.map { new[$0.id] ?? $0 }
    }
}

nonisolated public struct RemoteProject: Codable, Equatable, Sendable, Identifiable {
    public var id: UUID
    public var name: String
    /// The app's `ProjectIcon`, as JSON (each app draws what it knows of it). To a phone only when it changed: nil is as before.
    public var icon: String?
    /// "aere-docs · own copy per thread": words, never a path.
    public var folderLine: String
    /// The project's profile there, when that Mac has several.
    public var profile: String?
    public var needsYou: Int
    /// Nil: nobody has written to its coordinator yet.
    public var coordinator: RemoteThread?
    public var threads: [RemoteThread]
    /// The agent (`RemoteAgent.kind`) a new thread starts with. Nil: from a Mac that doesn't say.
    public var threadAgent: String?
    /// The model a new thread starts with, for each agent (`RemoteAgent.kind`) the project has a say in.
    public var threadModels: [String: String]?
    /// The same for its coordinator, when another agent goes on there.
    public var coordinatorModels: [String: String]?
    /// It sends no alerts.
    public var isMuted: Bool?
    /// Cumulative normalized token totals across coordinator and threads (nil from older Macs or before any usage).
    public var tokenTotals: RemoteUsage.TokenTotals?

    public init(id: UUID, name: String, icon: String? = nil, folderLine: String = "", profile: String? = nil, needsYou: Int = 0,
                coordinator: RemoteThread? = nil, threads: [RemoteThread] = [], threadAgent: String? = nil, threadModels: [String: String]? = nil, isMuted: Bool? = nil,
                coordinatorModels: [String: String]? = nil, tokenTotals: RemoteUsage.TokenTotals? = nil) {
        self.coordinatorModels = coordinatorModels
        self.isMuted = isMuted
        self.tokenTotals = tokenTotals
        self.id = id
        self.name = name
        self.icon = icon
        self.folderLine = folderLine
        self.profile = profile
        self.needsYou = needsYou
        self.coordinator = coordinator
        self.threads = threads
        self.threadAgent = threadAgent
        self.threadModels = threadModels
    }
}

/// One line of a project's threads list.
nonisolated public struct RemoteThread: Codable, Equatable, Sendable, Identifiable {
    /// The chat's lasting key on its Mac.
    public var id: UUID
    /// "t3".
    public var label: String?
    public var title: String
    /// The agent's raw kind ("claude"); one this app doesn't know is drawn by its name.
    public var agent: String
    public var agentName: String
    /// "needsYou", "review", "working", "idle", "resolved".
    public var group: String
    public var line: String
    public var since: Date?
    /// The question it waits on, so the list marks each one once.
    public var question: String?
    /// It finished, and the person hasn't looked at it since on any Mac.
    public var isUnseen: Bool?
    /// The branch it works on, when it has its own copy of the project.
    public var branch: String?
    /// The addresses of its pull requests, the newest first.
    public var pulls: [String]?
    /// How each of `pulls` stands, as far as that Mac knows: "open", "draft", "merged", "closed", else "".
    public var pullStates: [String]?
    /// Its work can be brought in (`RemoteChatEdit.bringIn`), or doesn't fit yet.
    public var merge: RemoteMerge?
    /// Pinned to the top of its project's thread list.
    public var isPinned: Bool?

    public init(id: UUID, label: String? = nil, title: String, agent: String, agentName: String, group: String = "idle",
                line: String = "", since: Date? = nil, question: String? = nil) {
        self.id = id
        self.label = label
        self.title = title
        self.agent = agent
        self.agentName = agentName
        self.group = group
        self.line = line
        self.since = since
        self.question = question
    }
}

nonisolated public struct RemoteStep: Codable, Equatable, Sendable {
    public var text: String
    /// Nil: not begun, or something newer than this Aere knows.
    public var state: String?
    public static let now = "now", done = "done"

    public init(_ text: String, state: String? = nil) {
        self.text = text
        self.state = state
    }
}

/// Another machine of the person's that a chat's agent works on (`RemoteWork`). `kind`: a `RemoteMachineKind`, for its picture.
nonisolated public struct RemoteChatMachine: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var name: String
    public var kind: String?
    public init(id: UUID, name: String, kind: String? = nil) {
        self.id = id
        self.name = name
        self.kind = kind
    }
}

/// A message of the person's that Aere there still holds.
nonisolated public struct RemoteHeld: Codable, Equatable, Sendable {
    /// Of the messages in this chat.
    public var id: Int
    /// Files, something of a page or the end of its text, which only that Mac has.
    public var hasMore: Bool?
    /// The files that go with it: a phone knows its own by them. (Many a message with files says the same.)
    public var files: [UUID]?
    public init(id: Int, hasMore: Bool? = nil, files: [UUID]? = nil) {
        self.id = id
        self.hasMore = hasMore
        self.files = files
    }
}

nonisolated public enum RemoteQueueEdit: String, Codable, Equatable, Sendable {
    /// What runs stops, and it goes next.
    case sendNow
    /// Back to whoever asks, to be changed: it doesn't wait there any more.
    case takeBack
    case remove
}

/// One of the folders of a chat (`RemoteChatState.folders`), or of one that starts (`RemoteChatSetup.folders`: only `path` and `ownCopy` count).
nonisolated public struct RemoteChatFolder: Codable, Hashable, Sendable, Identifiable {
    /// The whole path, as in `RemoteFolders.Folder`.
    public var path: String
    public var name: String
    /// In a git project: the chat's own copy of it, or the person's files. Nil: it is no git project.
    public var ownCopy: Bool?
    /// That can still be changed.
    public var isOpen: Bool?
    /// Its agent gets it once it is done with its answer.
    public var waits: Bool?
    /// The one the chat began in: it stays.
    public var isFirst: Bool?
    /// The chat's project has it too.
    public var isInProject: Bool?
    public var id: String { path }
    public init(path: String, name: String, ownCopy: Bool? = nil, isOpen: Bool? = nil, waits: Bool? = nil, isFirst: Bool? = nil, isInProject: Bool? = nil) {
        self.path = path
        self.name = name
        self.ownCopy = ownCopy
        self.isOpen = isOpen
        self.waits = waits
        self.isFirst = isFirst
        self.isInProject = isInProject
    }
}

/// What stands around a chat's entries.
nonisolated public struct RemoteChatState: Codable, Equatable, Sendable {
    public var title: String
    public var agent: String
    public var agentName: String
    public var isCoordinator: Bool
    /// "ready", "working", "needsYou", "waiting", "resting", "starting", "failed".
    public var status: String
    /// "Working · 6 min", in the host's words.
    public var line: String
    /// Seconds the running turn has taken when this was sent (each Mac has its own clock). Nil: none runs.
    public var turnSeconds: Double?
    /// Another number for every turn, so its clock is only set again for a new one.
    public var turn: Int?
    /// When that was, by the host's clock. (Its number is just that.)
    public var turnBegan: Date? { turn.map { Date(timeIntervalSinceReferenceDate: Double($0) / 1000) } }
    /// Messages of the person's that wait for the agent, oldest first.
    public var waiting: [String]
    /// For each of `waiting`: how it can be sent now, changed or taken away. Nil in it: it can't, the agent has it already. Nil: an older Aere's.
    public var held: [RemoteHeld?]?
    /// The question on screen; `asksMore` more come after it.
    public var ask: RemoteAsk?
    public var asksMore: Int
    /// Why nothing can be sent to it now ("This project is archived."). Nil: it takes messages.
    public var closed: String?
    /// A turn ended and the person hasn't looked at it since, on any Mac.
    public var isUnseen: Bool?
    /// The last turn did what it was asked: not stopped, nor ended by a problem. (Nil also from an older Aere.)
    public var wentWell: Bool?
    /// The folder its agent works in, "~/code/app". Nil: none of the person's.
    public var folder: String?
    /// It works in a copy of its own of that folder.
    public var isOwnCopy: Bool?
    /// All its folders: that one, then those that were added to it. In a project's chat only these. Nil: it can't get any now.
    public var folders: [RemoteChatFolder]?
    /// The chat outside projects that this one went on from, with another agent, as long as it is there.
    public var earlier: UUID?
    /// Owning profile of a standalone chat (scopes standalone `aN` artifact handles across chats in the same profile). Nil from older hosts.
    public var profileID: UUID?
    /// The agent's own list of what it has to do. Nil: it made none this turn.
    public var steps: [RemoteStep]?
    /// Normalized checklist of tasks across all harnesses (`TodoWrite`/`TaskCreate`/`TaskUpdate`, `update_plan`, `update_steps`, `todowrite`). Optional for older hosts.
    public var tasks: [AgentTaskItem]?
    /// The person's other machines its agent may work on now. Nil: none.
    public var machines: [RemoteChatMachine]?

    public init(title: String, agent: String, agentName: String, isCoordinator: Bool = false, status: String = "ready",
                line: String = "", turnSeconds: Double? = nil, turn: Int? = nil, waiting: [String] = [], ask: RemoteAsk? = nil,
                asksMore: Int = 0, closed: String? = nil) {
        self.title = title
        self.agent = agent
        self.agentName = agentName
        self.isCoordinator = isCoordinator
        self.status = status
        self.line = line
        self.turnSeconds = turnSeconds
        self.turn = turn
        self.waiting = waiting
        self.ask = ask
        self.asksMore = asksMore
        self.closed = closed
    }
}

/// All of a chat (its newest entries). `project`: `RemoteWire.noProject` for one outside projects. `revision`: what the next change builds on.
nonisolated public struct RemoteChat: Codable, Equatable, Sendable {
    public var id: UUID
    public var project: UUID
    /// Which run of revisions `revision` belongs to (`RemoteStream`).
    public var stream = ""
    public var revision: Int
    public var state: RemoteChatState
    public var entries: [RemoteEntry]
    /// Earlier entries stayed on the host.
    public var isCut: Bool
    /// This many more are to be had there: only the end was asked for (`RemoteRequest.watch`).
    public var hidden: Int?
    /// (To a phone) How large its pictures are, width and height by target, as far as that Mac knows without looking: their rows have
    /// their height from the start.
    public var sizes: [String: [Double]]?

    public init(id: UUID, project: UUID, revision: Int, state: RemoteChatState, entries: [RemoteEntry], isCut: Bool = false) {
        self.id = id
        self.project = project
        self.revision = revision
        self.state = state
        self.entries = entries
        self.isCut = isCut
    }
}

/// From `revision - 1` to `revision`. See `RemoteChat.change(to:)` and `apply(_:)` (RemoteTranscript.swift).
nonisolated public struct RemoteChatChange: Codable, Equatable, Sendable {
    public var chat: UUID
    public var revision: Int
    /// Nil: unchanged.
    public var state: RemoteChatState?
    /// This many entries went from the front.
    public var dropped: Int?
    /// Then the entries from here on are `entries`.
    public var from: Int?
    public var entries: [RemoteEntry]?
    /// Or only the last entry's text grew by this (an answer coming in).
    public var grew: String?
    public var isCut: Bool?

    public init(chat: UUID, revision: Int) {
        self.chat = chat
        self.revision = revision
    }
}

nonisolated public struct RemoteEntry: Codable, Equatable, Sendable, Identifiable {
    /// "user", "agent", "activity", "notice", "card".
    public var kind: String
    public var id: Int
    public var text: String
    /// Who sent a "user" entry that isn't the person ("the coordinator").
    public var from: String?
    /// Aere's own notes to a coordinator about its threads, and what the person picked on a question card, as the agent gets them: not
    /// for people to read.
    public static let threadUpdates = "Aere \u{00B7} thread updates", cardAnswers = "Aere \u{00B7} answers on the question card"
    /// `from` as people read it: without what is for Aere alone, the address an answer goes to and whether one is allowed
    /// ("thread t3 of “Website” (chat-1a2b3c4d) (answers allowed)").
    public static func senderName(_ from: String) -> String {
        from.replacingOccurrences(of: #"(?<=”)( \(chat-[0-9a-f]{8}\))?( \(answers allowed\))?$"#, with: "", options: .regularExpression)
    }
    /// The chips that went with a message ("This tab").
    public var context: String?
    /// Names of the files that went with it.
    public var files: [String]?
    /// Those of them a phone can show, by the same names.
    public var media: [RemoteMediaName]?
    public var isStreaming: Bool?
    public var isProblem: Bool?
    /// Its questions are on the card: the transcript leaves it out.
    public var isOnCard: Bool?
    /// (2026-12-29, one message when the work is done) Aere's note to a coordinator while other threads of the project still work: what
    /// it answers is folded into the note's line, for the person to open. Aere sets it; nothing in the text does.
    public var foldsAnswer: Bool?
    /// Optional reference to an earlier message in the same chat (`a6` Option A).
    public var replyTo: AgentMessageReply?
    /// Explicit provenance saying whether `text` still carries a leading `Replying to …:\n> …` wire envelope.
    /// `false` for plain bodies from updated hosts; `nil` only for older hosts that predate this field.
    public var hasReplyEnvelope: Bool?
    public var activity: RemoteActivity?
    /// One of Aere's cards as JSON; `text` says the same in words for an app that can't draw it.
    public var card: String?

    public init(id: Int, kind: String, text: String = "") {
        self.id = id
        self.kind = kind
        self.text = text
    }
}

nonisolated public struct RemoteActivity: Codable, Equatable, Sendable {
    public var tools: [RemoteTool]
    public var dropped: Int
    public var thought: String
    public var thoughtSeconds: Int?
    public var isRunning: Bool

    public init(tools: [RemoteTool] = [], dropped: Int = 0, thought: String = "", thoughtSeconds: Int? = nil, isRunning: Bool = false) {
        self.tools = tools
        self.dropped = dropped
        self.thought = thought
        self.thoughtSeconds = thoughtSeconds
        self.isRunning = isRunning
    }
}

nonisolated public struct RemoteTool: Codable, Equatable, Sendable, Identifiable {
    public struct Change: Codable, Equatable, Sendable {
        public var path: String
        public var old: String?
        public var new: String
        /// `new` is a patch, with a sign before each line. An older Aere doesn't say so.
        public var isPatch: Bool?
        public init(path: String, old: String?, new: String, isPatch: Bool? = nil) {
            self.path = path
            self.old = old
            self.new = new
            self.isPatch = isPatch
        }
    }
    public var id: String
    public var title: String
    /// What the host calls it, where it knows better than the title: "Discord: send message".
    public var words: String?
    /// The step as that Mac's own chat says it: "Waiting to run the tests", "Aere: start a thread \u{00B7} claude: Fix the export". Only an Aere
    /// from after beta 54 says it.
    public var line: String?
    public var kind: String
    /// `AgentChatToolStatus`'s raw value.
    public var status: String
    /// `AgentChatToolPermission`'s raw value.
    public var permission: String?
    public var detail: String?
    public var output: String?
    public var summary: String?
    public var paths: [String]?
    public var changes: [Change]?
    /// Only on what is asked: the input as JSON where `detail` hasn't all of it.
    public var input: String?
    /// Only on what is asked: part of what it would do is not in here.
    public var isCut: Bool?
    /// The plan it asks to approve (Markdown).
    public var plan: String?
    /// The pictures, videos and sounds it came back with.
    public var media: [RemoteMediaName]?
    /// One of Aere's own tools in the host's words: "open a page".
    public var said: String?
    /// When it began and ended, by the host's clock (seconds since 1970), as `RemoteChatState.turnBegan` is.
    public var startedAt: Double?, endedAt: Double?
    /// The turn ended before it did.
    public var stopped: Bool?
    /// It is a helper, an agent of the agent's.
    public var isAgent: Bool?
    /// The helper whose step it is.
    public var helper: String?

    public init(id: String, title: String, kind: String, status: String) {
        self.id = id
        self.title = title
        self.kind = kind
        self.status = status
    }

    /// It hasn't said that it ended.
    public var isOpen: Bool { status == "pending" || status == "inProgress" }
    /// Not while it waits for the person, nor after their no.
    public var runs: Bool { isOpen && permission == nil }
    public var waitsForPermission: Bool { permission == "waiting" && isOpen }
    /// It never ran, because the person didn't allow it: no failure.
    public var wasRefused: Bool { permission == "refused" && status != "completed" }
}

nonisolated extension RemoteTool: AgentStepSaid {
    public var stepPaths: [String] { paths ?? (changes ?? []).map(\.path) }
    public var isHelper: Bool { isAgent == true }
    public var began: Date? { startedAt.map(Date.init(timeIntervalSince1970:)) }
    public var ended: Date? { endedAt.map(Date.init(timeIntervalSince1970:)) }
    public var tense: AgentStepWords.Tense {
        if plan == nil, waitsForPermission { return .waits }
        if plan == nil, wasRefused { return .refused }
        return isOpen ? .runs : status == "completed" ? .done : status != "failed" ? .runs : stopped == true ? .stopped : .failed
    }

    /// Takes the times of a step of the host's. To a tenth: they are sent as text.
    public mutating func take(began: Date?, ended: Date?) {
        func short(_ date: Date?) -> Double? { date.map { ($0.timeIntervalSince1970 * 10).rounded() / 10 } }
        (startedAt, endedAt) = (short(began), short(ended))
    }
}

/// A question that waits on the person: a permission, or the agent's own question.
nonisolated public struct RemoteAsk: Codable, Equatable, Sendable, Identifiable {
    /// Option id sent in `.answer` for "Always allow in this project" (matches `AgentPanePermissionCard`).
    public static let alwaysInProjectID = "aere.alwaysInProject"

    public struct Option: Codable, Equatable, Sendable {
        public var id: String
        public var name: String
        public var kind: String
        public init(id: String, name: String, kind: String) {
            self.id = id
            self.name = name
            self.kind = kind
        }
    }
    public var id: String
    public var tool: RemoteTool
    public var options: [Option]
    public var question: AgentChatQuestion?
    /// Questions asked together share it.
    public var form: String?
    /// False: the agent works on while it waits, so the message box stays and nothing says "waiting for you".
    public var holdsTurn: Bool?
    /// The agent's own reviewer refused it and the agent went on without it (`AgentChatHeld`).
    public var isHeld: Bool?
    /// The folder in the tool's input is the one the chat is said to work in. (Nil on an older Aere, and where they differ.)
    public var isHere: Bool?
    /// That Aere asks whether the chat may work on this machine (`AgentChatPermissionRequest.machine`).
    public var machine: String?
    /// True when this permission qualifies for "Always allow in this project" (`ProjectCoordinator.wouldHold`).
    public var offersAlways: Bool?

    public init(id: String, tool: RemoteTool, options: [Option], question: AgentChatQuestion? = nil, form: String? = nil) {
        self.form = form
        self.id = id
        self.tool = tool
        self.options = options
        self.question = question
    }
}
