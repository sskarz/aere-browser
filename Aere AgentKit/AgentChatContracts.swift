//
//  AgentChatContracts.swift
//  AereAgentKit
//
//  (M18 Phase 5) The one interface the Agent pane talks to, whatever program is on the other end: an ACP agent
//  (`claude-agent-acp`, `codex-acp`, `agy acp`, `copilot --acp --stdio`, JSON-RPC 2.0 over stdio) or
//  `codex app-server` (OpenAI's own JSON-RPC over stdio). Each client turns its protocol into `AgentChatEvent`s, so
//  the pane never sees protocol names. The clients live in this framework (provider names stay out of
//  "Aere Browser/", tools/ai-guard.sh); the app picks one through `Agents/Pane/AgentPaneContracts.swift`.
//
//  Rules every client follows:
//  - one child process per chat; `close()` ends it (SIGTERM, then SIGKILL after 2 s) and is idempotent; a client that
//    is deallocated or whose process exits emits `.exited` once and finishes `events`;
//  - nothing is written to the agent's own config files; per-chat settings go on the command line (`-c key=value`)
//    or in the environment of the direct child;
//  - the file system and terminal capabilities are advertised only when `AgentChatSessionOptions.projectFolder` is
//    set, and then only inside that folder;
//  - lines from the agent are capped (8 MiB a line) and parsed strictly; anything malformed is a `.failed` event, never
//    a crash; text in events is the agent's (untrusted) text, shown as plain text by the pane.
//

import Foundation

/// The protocol a launch speaks.
nonisolated public enum AgentChatProtocolKind: String, Sendable, Codable, CaseIterable {
    /// Agent Client Protocol (agentclientprotocol.com), protocol version 1.
    case acp
    /// `codex app-server` (thread/start, turn/start, item notifications, approvals).
    case codexAppServer
}

/// How to start one chat's agent program.
nonisolated public struct AgentChatLaunch: Sendable, Equatable, CustomStringConvertible {
    public var protocolKind: AgentChatProtocolKind
    public var executable: URL
    public var arguments: [String]
    /// The direct child's whole environment (the launcher builds it: the person's own login environment, as in Terminal,
    /// plus the key it delivers, if any).
    public var environment: [String: String]
    public var workingDirectory: URL?
    /// The variable holding a key Aere itself delivered, or nil. Only then may a client sign the agent in with an
    /// API-key method: a key the person keeps in their own environment is theirs and the agent uses it (or not) as it
    /// would in Terminal.
    public var deliveredKeyVariable: String?
    /// (Own keys, 2026-12-29) The key the person gave this agent, for one that takes it in its own ACP sign-in (Antigravity). It is handed
    /// over after `initialize`, so the commands the agent runs never see it.
    public var signInKey: String?
    /// The variables that hold a key saved in Aere: the others are the person's own (`AgentPay`).
    public var savedKeyVariables: Set<String>

    public init(protocolKind: AgentChatProtocolKind, executable: URL, arguments: [String], environment: [String: String],
                workingDirectory: URL?, deliveredKeyVariable: String? = nil, savedKeyVariables: Set<String> = [], signInKey: String? = nil) {
        self.protocolKind = protocolKind
        self.executable = executable
        self.arguments = arguments
        self.environment = environment
        self.workingDirectory = workingDirectory
        self.deliveredKeyVariable = deliveredKeyVariable
        self.savedKeyVariables = savedKeyVariables
        self.signInKey = signInKey
    }

    /// Those that say something. Never what.
    var setVariables: Set<String> { Set(environment.filter { !$0.value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }.keys) }

    /// (#1722) Never prints the environment values (a delivered API key lives there): a test failure, a `print` or a log line
    /// that shows a launch shows the variable names only.
    public var description: String {
        "AgentChatLaunch(\(protocolKind), \(executable.lastPathComponent), args: \(arguments), env: \(environment.keys.sorted()))"
    }
}

/// Aere's MCP server as handed to the agent in `session/new` (ACP `mcpServers`, stdio form) or on the
/// `codex app-server` command line (`-c mcp_servers.aere.…`). `environment` carries the per-chat key
/// (`AERE_CLIENT_TOKEN`), which ties every tool call of that MCP connection to this chat's session and its grants.
nonisolated public struct AgentChatMCPServer: Sendable, Equatable, CustomStringConvertible {
    public var name: String
    public var command: String
    public var arguments: [String]
    public var environment: [String: String]

    public init(name: String = "aere", command: String, arguments: [String] = ["mcp"], environment: [String: String]) {
        self.name = name
        self.command = command
        self.arguments = arguments
        self.environment = environment
    }

    /// Never prints the environment (it holds the chat's key).
    public var description: String { "AgentChatMCPServer(\(name), \(command), env: redacted)" }
}

nonisolated public struct AgentChatSessionOptions: Sendable, Equatable {
    public var mcpServer: AgentChatMCPServer
    /// (Project tools, 2026-12-22) The MCP servers the person added to this chat's project, beside Aere's own. Each runs
    /// through the `aere` helper (`aere project-tool <id>`), so no agent is handed a tool's keys. Empty outside a project.
    public var projectServers: [AgentChatMCPServer] = []
    /// The folder the user picked for this chat, or nil: then no file-system or terminal capability is offered and
    /// the agent's working directory is a fresh empty temporary folder.
    public var projectFolder: URL?
    /// A model the user picked (nil = the agent's default).
    public var model: String?
    /// (Agents redesign PR 3) The real folders of a project with several folders. Sent only to agents that advertise
    /// ACP `sessionCapabilities.additionalDirectories`; the working folder stays the thread's workbench.
    public var additionalDirectories: [URL] = []
    /// (Folders in any chat) What the person added to this chat beside its own folder. For an agent that takes extra roots, and for Codex.
    public var addedFolders: [URL] = []
    /// (2026-12-17, Sanskar's pick) A fixed note about the chat's role in an Aere project, for an agent that reads Aere's
    /// MCP notes but doesn't act on them (Codex): sent as its developer instructions, before the person's own. Nil for
    /// every other agent. (2026-12-30) Also which other Macs agents may work on, in any chat while there is one. Never
    /// anything the person or a page wrote, but for those Macs' names.
    public var roleNote: String?

    /// (Project skills, 2026-12-22) The folder that holds the project's own skills (a folder with a SKILL.md each), for an
    /// agent told of it in words of its own: Codex (`skills/extraRoots/set`). Agents that read skills in their extra roots
    /// have it in `additionalDirectories`, OpenCode in its environment.
    public var skillsFolder: URL?

    /// (Project marketplace, 2026-12-22) The project's plugins, a folder each, for an agent that loads a plugin from a folder for
    /// one session (Claude Code). Their MCP servers are in `projectServers`: the agent is told to leave the ones in them alone.
    public var pluginFolders: [URL] = []

    /// (Project instructions, 2026-12-22, Sanskar's pick "Build all three") What the person wrote for every chat of this
    /// project, sent word for word through the agent's own way of adding to its instructions; Aere adds nothing to it. The
    /// person's exception to "no injected prompts": only words they typed in the project's Context tab. Nil outside a project.
    /// (OpenCode reads them from a file named in its environment.)
    public var projectInstructions: String?
    /// (Project tools, Plugins & Skills) What the agent has for every chat and the person turned off in this project. Only this
    /// session is told; the agent's settings stay as they are.
    public var leftOut = AgentChatLeftOut()

    /// Aere's own server first, then the project's.
    public var allServers: [AgentChatMCPServer] { ([mcpServer] + projectServers).filter { !$0.command.isEmpty } }

    public init(mcpServer: AgentChatMCPServer, projectFolder: URL? = nil, model: String? = nil,
                additionalDirectories: [URL] = []) {
        self.mcpServer = mcpServer
        self.projectFolder = projectFolder
        self.model = model
        self.additionalDirectories = additionalDirectories
    }
}

/// What an agent has for every chat and one session goes without, each by the agent's own name for it.
nonisolated public struct AgentChatLeftOut: Codable, Sendable, Equatable {
    /// MCP servers of its settings.
    public var servers: [String]
    /// "github@claude-plugins-official"
    public var plugins: [String]
    /// Claude Code and OpenCode: the skill's name. Codex: its SKILL.md.
    public var skills: [String]
    /// Codex: apps of the person's ChatGPT account.
    public var apps: [String]

    public init(servers: [String] = [], plugins: [String] = [], skills: [String] = [], apps: [String] = []) {
        (self.servers, self.plugins, self.skills, self.apps) = (servers, plugins, skills, apps)
    }

    public var isEmpty: Bool { servers.isEmpty && plugins.isEmpty && skills.isEmpty && apps.isEmpty }

    private static let parts: [WritableKeyPath<AgentChatLeftOut, [String]>] = [\.servers, \.plugins, \.skills, \.apps]

    public func adding(_ other: AgentChatLeftOut) -> AgentChatLeftOut { merged(other) { $0.union($1) } }
    public func removing(_ other: AgentChatLeftOut) -> AgentChatLeftOut { merged(other) { $0.subtracting($1) } }
    /// All of `other` is in it.
    public func contains(_ other: AgentChatLeftOut) -> Bool { adding(other) == adding(.init()) }

    private func merged(_ other: AgentChatLeftOut, _ how: (Set<String>, Set<String>) -> Set<String>) -> AgentChatLeftOut {
        var all = AgentChatLeftOut()
        for part in Self.parts { all[keyPath: part] = how(Set(self[keyPath: part]), Set(other[keyPath: part])).sorted() }
        return all
    }
}

/// What the agent said about itself after `initialize`.
nonisolated public struct AgentChatAgentInfo: Sendable, Equatable {
    public var name: String
    public var version: String?
    /// The agent accepts images / embedded context in prompts (ACP `promptCapabilities`).
    public var acceptsImages: Bool
    public var acceptsEmbeddedContext: Bool
    /// (Session history) The agent lists its own sessions (ACP `sessionCapabilities.list`, codex `thread/list`).
    public var canListSessions: Bool
    /// (Session history) The agent reopens one of its sessions with its transcript (ACP `loadSession`, codex
    /// `thread/resume`).
    public var canLoadSessions: Bool
    /// (Agents redesign PR 3) The agent takes extra workspace roots on `session/new` and `session/load` (ACP
    /// `sessionCapabilities.additionalDirectories`, an object when supported).
    public var acceptsAdditionalDirectories = false
    /// (Folders in any chat) It takes other folders into a session that goes on, between two turns (ACP `session/resume` with
    /// `additionalDirectories`, codex `runtimeWorkspaceRoots`).
    public var changesFolders = false
    /// (Folders in any chat) A shorter list takes a folder away from it (codex: its sandbox gets the list with each turn). ACP has no word
    /// for that: an agent can say yes and read on there, so only a program that starts anew is surely without the folder.
    public var takesFoldersBack = false
    /// (2026-12-16) The agent deletes one of its own sessions from its history (ACP `sessionCapabilities.delete`, an
    /// object when supported, stable since June 2026; codex `thread/delete`).
    public var canDeleteSessions = false
    /// (Project instructions, 2026-12-22) The agent takes words to add to its own instructions when a session starts (ACP
    /// `sessionCapabilities.systemPrompt`, Antigravity's `_meta.antigravity.systemPrompt`, codex `developerInstructions`).
    public var acceptsInstructions = false
    /// (2026-12-17, queueing) How the agent takes a message into a turn that runs (steering), if it can.
    public var steering: AgentChatSteering = .none

    public init(name: String, version: String?, acceptsImages: Bool, acceptsEmbeddedContext: Bool,
                canListSessions: Bool = false, canLoadSessions: Bool = false) {
        self.name = name
        self.version = version
        self.acceptsImages = acceptsImages
        self.acceptsEmbeddedContext = acceptsEmbeddedContext
        self.canListSessions = canListSessions
        self.canLoadSessions = canLoadSessions
    }
}

/// (2026-12-17, queueing) How an agent takes a message while a turn runs, in its own protocol.
nonisolated public enum AgentChatSteering: Sendable, Equatable {
    /// It can't: a message waits for the turn to end.
    case none
    /// ACP `_session/steering` (advertised as `_meta.steering.supported` in `initialize`; claude-agent-acp): the message
    /// joins the running turn and the agent reads it at its next step.
    case steeringRequest
    /// A second ACP `session/prompt` while one runs joins the running turn: the first prompt answers `end_turn` at once
    /// and the second's answer ends the merged turn (Antigravity's `agy acp`, probed 2026-12-17 on 1.5.29; it has no
    /// `_session/steering`).
    case promptDuringTurn
    /// codex app-server `turn/steer` {threadId, expectedTurnId, input}.
    case codexTurnSteer
}

/// (2026-12-17, queueing) What became of a message steered into a running turn.
nonisolated public enum AgentChatSteerOutcome: Sendable, Equatable {
    /// The agent took it into the turn that runs; it reads it at its next step.
    case joinedTurn
    /// No turn was running any more (it ended meanwhile): send it as a new prompt.
    case noTurnRunning
    /// The agent can't take it into this turn (no steering, or this turn can't be steered: a review, a compaction):
    /// it waits for the turn to end.
    case refused(String?)
}

/// (Session history) One of the agent's OWN sessions, as the agent lists it: every session it knows, including ones
/// started in a terminal or another app, not an Aere store. Cleaned and bounded by the client
/// (`AgentChatSessionParsing`).
nonisolated public struct AgentChatSessionSummary: Sendable, Equatable, Identifiable {
    /// The agent's session id (ACP `sessionId`, codex thread id).
    public var id: String
    /// One clean line (≤ 200 characters); may be empty when the agent has no title for it.
    public var title: String
    /// The folder the session ran in, as the agent reported it.
    public var cwd: String?
    /// Its last activity, when the agent says.
    public var updatedAt: Date?
    /// The agent has no title for it: `title` is how its first message starts.
    public var titleIsMessage = false

    public init(id: String, title: String, cwd: String?, updatedAt: Date?) {
        self.id = id
        self.title = title
        self.cwd = cwd
        self.updatedAt = updatedAt
    }
}

/// (Session history) One page of `AgentChatClient.listSessions`.
nonisolated public struct AgentChatSessionPage: Sendable, Equatable {
    /// At most `AgentChatSessionParsing.maxSessionsPerPage`, in the agent's order.
    public var sessions: [AgentChatSessionSummary]
    /// Pass to the next `listSessions` call; nil = no more.
    public var nextCursor: String?

    public init(sessions: [AgentChatSessionSummary], nextCursor: String?) {
        self.sessions = sessions
        self.nextCursor = nextCursor
    }
}

/// One block of a prompt. The pane builds these from the composer text and the context chips.
nonisolated public enum AgentChatContent: Sendable, Equatable {
    case text(String)
    /// A context chip: an embedded resource (ACP `resource` with `uri` + `text`), or plain text with a header for
    /// agents that don't accept embedded context.
    case resource(uri: String, title: String, mimeType: String, text: String)
    /// (Chat redesign) A file the person attached (picked, dropped, pasted, or a screenshot of the page). The pane has
    /// already copied it into the chat's own attachments folder (`fileURL`). Each client sends the best form its agent
    /// takes: an image block when the agent sees images, the text as an embedded resource for a small text file, else
    /// a link to the file (ACP `resource_link`, codex `mention` / `localImage`) the agent can open itself.
    case attachment(AgentChatAttachment)
}

/// A file attached to a prompt (see `AgentChatContent.attachment`).
nonisolated public struct AgentChatAttachment: Sendable, Equatable {
    /// The copy in the chat's attachments folder (always a regular file Aere wrote).
    public var fileURL: URL
    /// The name people saw ("Screenshot 2026-12-12.png").
    public var name: String
    public var mimeType: String
    public var byteCount: Int
    /// The bytes of an image (≤ `maxInlineImageBytes`), so a client can send it inline without reading the disk.
    public var imageData: Data?
    /// The text of a small text file (≤ `maxInlineTextBytes`, valid UTF-8).
    public var text: String?

    public nonisolated static let maxInlineImageBytes = 5 * 1024 * 1024
    public nonisolated static let maxInlineTextBytes = 256 * 1024

    public init(fileURL: URL, name: String, mimeType: String, byteCount: Int, imageData: Data? = nil, text: String? = nil) {
        self.fileURL = fileURL
        self.name = name
        self.mimeType = mimeType
        self.byteCount = byteCount
        self.imageData = imageData
        self.text = text
    }

    /// A folder the agent may work in, for one that takes no extra roots into a chat that goes on.
    public static func folder(_ url: URL, name: String) -> AgentChatAttachment {
        AgentChatAttachment(fileURL: URL(fileURLWithPath: url.path, isDirectory: true), name: name, mimeType: folderType, byteCount: 0)
    }

    public static let folderType = "application/x-directory"
    public var isFolder: Bool { mimeType == Self.folderType }

    /// The picture types model APIs take inline (Claude, OpenAI, Gemini all accept these four).
    public static let inlineImageTypes: Set<String> = ["image/png", "image/jpeg", "image/gif", "image/webp"]

    /// A picture the agent can be sent as a picture. Other image types (HEIC, TIFF, SVG, …) go as a file link or path,
    /// so a model API that refuses them doesn't fail the whole message.
    public var isImage: Bool { Self.inlineImageTypes.contains(mimeType.lowercased()) }

    /// For agents that take neither form: one line that names the file and where it is.
    public var textFallback: String {
        isFolder ? "[Attached folder: \(name) at \(fileURL.path)]"
            : "[Attached file: \(name) (\(mimeType), \(byteCount) bytes) at \(fileURL.path)]"
    }
}

/// Per-model effort/reasoning choice advertised live by a harness (e.g. Codex `supportedReasoningEfforts`
/// or ACP `thought_level`). Never hardcoded.
nonisolated public struct AgentModelEffort: Codable, Sendable, Equatable, Identifiable {
    public var value: String
    public var name: String
    public var description: String?
    public var id: String { value }

    public init(value: String, name: String, description: String? = nil) {
        self.value = value
        self.name = name
        self.description = description
    }
}

/// (Chat redesign) One setting the agent offers for its session: the model, the mode (ask / plan / auto), the thinking
/// level, or anything else it lists. From ACP's session config options (or the older `models` / `modes` fields) and
/// codex's `model/list`. The pane shows the `model` one as the composer's model pill and the rest in its menu.
nonisolated public struct AgentChatConfigOption: Sendable, Equatable, Identifiable {
    public struct Choice: Sendable, Equatable, Identifiable {
        public var value: String
        public var name: String
        public var description: String?
        /// A heading the agent grouped this choice under (ACP option groups), or nil.
        public var group: String?
        /// A model: what pays for it, where that is known.
        public var pay: AgentPay?
        /// Per-model effort choices advertised live by the harness. Nil: not reported per model; empty: explicitly unsupported.
        public var supportedEfforts: [AgentModelEffort]?
        /// The harness's default effort value for this model choice (when reported live).
        public var defaultEffort: String?
        public var id: String { value }
        public init(value: String, name: String, description: String? = nil, group: String? = nil, pay: AgentPay? = nil,
                    supportedEfforts: [AgentModelEffort]? = nil, defaultEffort: String? = nil) {
            self.value = value
            self.name = name
            self.description = description
            self.group = group
            self.pay = pay
            self.supportedEfforts = supportedEfforts
            self.defaultEffort = defaultEffort
        }
    }

    public var id: String
    public var name: String
    /// ACP category: `model`, `mode`, `thought_level`, `model_config`, or nil / anything else.
    public var category: String?
    public var description: String?
    /// The current value (for a boolean option "true" / "false").
    public var currentValue: String
    /// Empty for a boolean option.
    public var choices: [Choice]
    public var isBoolean: Bool

    public init(id: String, name: String, category: String? = nil, description: String? = nil, currentValue: String,
                choices: [Choice], isBoolean: Bool = false) {
        self.id = id
        self.name = name
        self.category = category
        self.description = description
        self.currentValue = currentValue
        self.choices = choices
        self.isBoolean = isBoolean
    }

    public var currentName: String {
        if isBoolean { return currentValue == "true" ? "On" : "Off" }
        return choices.first { $0.value == currentValue }?.name ?? currentValue
    }

    public var isModel: Bool { category == "model" || (category == nil && (id == "model" || id == "models")) }

    /// True for a thinking / reasoning effort option advertised by ACP or Codex (never hardcoded lists).
    public var isEffort: Bool {
        !isBoolean && (category == "thought_level" || category == "reasoning_effort"
            || (category == nil && ["thought_level", "reasoning_effort", "effort"].contains(id.lowercased())))
    }
}

/// (Chat redesign) A slash command the agent offers (ACP `available_commands_update`).
nonisolated public struct AgentChatCommand: Sendable, Equatable {
    public var name: String
    public var description: String
    /// What to type after the name, or nil.
    public var hint: String?
    /// (PR 2, agent commands) A skill added on disk while the chat runs that this agent only picks up in a new chat
    /// (Antigravity): listed, marked so.
    public var inNewChat: Bool
    public init(name: String, description: String, hint: String? = nil, inNewChat: Bool = false) {
        self.name = name
        self.description = description
        self.hint = hint
        self.inNewChat = inNewChat
    }
}

/// (Chat redesign) A file change a tool call made (ACP `diff` content, codex `fileChange`).
nonisolated public struct AgentChatDiff: Sendable, Equatable {
    public var path: String
    public var oldText: String?
    public var newText: String
    /// `newText` is a patch as `diff -u` writes it (Codex), not what the file will say. Never guessed from the text: a new file may look like one.
    public var isPatch: Bool
    public init(path: String, oldText: String?, newText: String, isPatch: Bool = false) {
        self.path = path
        self.oldText = oldText
        self.newText = newText
        self.isPatch = isPatch
    }

    /// (iPhone) An agent may send a whole long file for one changed word (OpenCode does). Then only the part that changes is kept, with
    /// three lines around it, so that it can be read whole. `isCut`: that part alone is longer than `limit`.
    static func fitting(path: String, old: String?, new: String, limit: Int = AgentChatToolCall.maxDiffCharacters) -> (diff: AgentChatDiff, isCut: Bool) {
        var old = old, new = new
        if let whole = old, whole.count > limit || new.count > limit { (old, new) = changedPart(whole, new) }
        let isCut = (old?.count ?? 0) > limit || new.count > limit
        return (AgentChatDiff(path: path, oldText: old.map { String($0.prefix(limit)) }, newText: String(new.prefix(limit))), isCut)
    }

    /// Whole lines, found byte by byte: a file can be long.
    private static func changedPart(_ old: String, _ new: String, around: Int = 3) -> (String, String) {
        let a = Array(old.utf8), b = Array(new.utf8), newline = UInt8(ascii: "\n")
        var start = 0
        while start < min(a.count, b.count), a[start] == b[start] { start += 1 }
        var end = 0
        while end < min(a.count, b.count) - start, a[a.count - 1 - end] == b[b.count - 1 - end] { end += 1 }
        // Back to the start of this line, and of those before it.
        var lines = 0
        while start > 0 {
            if a[start - 1] == newline {
                if lines == around { break }
                lines += 1
            }
            start -= 1
        }
        // On to the end of the last one, and of those after it.
        lines = 0
        while end > 0 {
            end -= 1
            if a[a.count - 1 - end] == newline {
                if lines == around { break }
                lines += 1
            }
        }
        return (String(decoding: a[start..<a.count - end], as: UTF8.self), String(decoding: b[start..<b.count - end], as: UTF8.self))
    }
}

nonisolated public enum AgentChatToolStatus: String, Sendable, Equatable {
    case pending, inProgress, completed, failed
}

/// How the person's permission for a call stands, where it was asked for. Allowed: nothing is left to say.
nonisolated public enum AgentChatToolPermission: String, Sendable, Equatable {
    case waiting, refused
}

/// One tool call as the agent reported it (ACP `tool_call` / `tool_call_update`, codex `item/*`).
nonisolated public struct AgentChatToolCall: Sendable, Equatable {
    public var id: String
    /// One line for people ("aere.click e12", "Read file", …).
    public var title: String
    /// ACP kind (`read`, `edit`, `execute`, `fetch`, `think`, `other`, …) or the codex item type.
    public var kind: String
    public var status: AgentChatToolStatus
    /// (Permissions, 2026-12-27) Its permission waits for the person, or they didn't give it.
    public var permission: AgentChatToolPermission?
    /// The call's input as compact text (capped by the client at 4 KB), shown only when the row is expanded.
    public var detail: String?
    /// The call's output as text (capped at 16 KB), shown only when expanded.
    public var output: String?
    /// (Chat redesign) File changes, at most 8, each text capped at 16 KB.
    public var diffs: [AgentChatDiff]
    /// (Chat redesign) Files the call touches (ACP `locations`), at most 20.
    public var paths: [String]
    /// (Media in chats) Pictures, videos and sounds in the call's result, at most `AgentChatMedia.maxPerCall`.
    public var media: [AgentChatMedia] = []
    /// (Friendly steps, 2026-12-16) What the step is for in the agent's own words, when its input carries one (the
    /// `description` a shell call gives: "Show working tree status"). One line, at most 200 characters.
    public var summary: String?
    /// (Your Machines) What the Mac this call runs on says it is ("Discord: send message"): only that Mac knows its projects' tools.
    public var words: String?
    /// (iPhone) The input as JSON where `detail` hasn't all of it: Codex gives its reason there, and a long one is cut.
    public var input: String?
    /// (iPhone) Part of what it would do is in none of these: a longer input, more files, a longer change.
    public var isInputCut = false, areChangesCut = false
    /// (Codex) `detail` is what the agent says about it, not its input.
    public var detailIsReason = false
    /// It asks for more than stands here: a whole folder, wider access, files that aren't named.
    public var goesFurther = false
    /// (One line for every step) When Aere heard of it, and that it ended. Nil: nobody knows, as for a step of an old chat.
    public var began: Date?, ended: Date?
    /// The turn ended before it did: no failure.
    public var wasStopped = false
    /// It is a helper: an agent that this agent sent (Claude Code's "Agent").
    public var isHelper = false
    /// The call of the helper whose step this is.
    public var helper: String?
    /// A helper took this step, not the agent itself (`helper` says which one, where the harness does). It can come while the agent writes.
    public var isByHelper = false
    /// It hasn't said that it ended.
    public var isOpen: Bool { status == .pending || status == .inProgress }
    public var waitsForPermission: Bool { permission == .waiting && isOpen }
    /// It never ran, because the person didn't allow it: no failure. (One that ran all the same is what it says it is.)
    public var wasRefused: Bool { permission == .refused && status != .completed }
    /// Not while it waits for the person, nor after their no.
    public var runs: Bool { isOpen && permission == nil }
    public static let maxSummaryCharacters = 200, maxDetailCharacters = 4096, maxInputCharacters = 64 * 1024
    public static let maxDiffs = 8, maxDiffCharacters = 16 * 1024

    /// Takes the call's input: short in `detail`, and whole in `input` where that isn't all of it.
    mutating func take(input value: Any?) {
        guard let whole = AgentChatText.compactJSON(value, limit: Self.maxInputCharacters + 1) else { return }
        detail = String(whole.prefix(Self.maxDetailCharacters))
        detailIsReason = false
        isInputCut = whole.count > Self.maxInputCharacters
        input = isInputCut || whole.count <= Self.maxDetailCharacters ? nil : whole
    }

    /// Codex says why it asks: that stands in `detail`, and the input moves to `input`.
    mutating func giveReason(_ reason: String?) {
        guard let reason else { return }
        if input == nil, !isInputCut { input = detail }
        detail = String(reason.prefix(Self.maxDetailCharacters))
        detailIsReason = true
    }

    /// (Plan card) The plan this call asks the person to approve, as Markdown, whole. `detail` is then the rest of the input.
    public var plan: String?
    /// Far above any real plan. A longer one says that it goes on.
    public static let maxPlanCharacters = 200_000

    public init(id: String, title: String, kind: String, status: AgentChatToolStatus, detail: String? = nil, output: String? = nil,
                diffs: [AgentChatDiff] = [], paths: [String] = [], summary: String? = nil) {
        self.id = id
        self.summary = summary
        self.title = title
        self.kind = kind
        self.status = status
        self.detail = detail
        self.output = output
        self.diffs = diffs
        self.paths = paths
    }
}

nonisolated extension AgentChatToolCall: AgentStepSaid {
    public var said: String? { nil }
    public var stepPaths: [String] { paths.isEmpty ? diffs.map(\.path) : paths }
    public var tense: AgentStepWords.Tense {
        // (Whether a plan was approved is the answer's business.)
        if plan == nil, waitsForPermission { return .waits }
        if plan == nil, wasRefused { return .refused }
        return switch status {
        case .pending, .inProgress: .runs
        case .completed: .done
        case .failed: wasStopped ? .stopped : .failed
        }
    }

    /// It says that it failed, but only since the person pressed Stop.
    public func wasCutOff(by stop: Date?) -> Bool {
        guard let stop, let ended, status == .failed, !wasStopped, permission == nil else { return false }
        return ended >= stop
    }

    /// Takes the times of the same step as it was before: when it began, and now that it ended if it just did.
    public mutating func keepTime(of before: AgentChatToolCall?, now: Date = Date()) {
        began = before?.began ?? began
        ended = isOpen ? nil : before?.ended ?? (began == nil ? nil : now)
    }
}

nonisolated public struct AgentChatPlanEntry: Sendable, Equatable {
    public enum Status: String, Sendable { case pending, inProgress, completed }
    public var content: String
    public var status: Status
    public var priority: String?

    public init(content: String, status: Status, priority: String? = nil) {
        self.content = content
        self.status = status
        self.priority = priority
    }
}

/// `session/request_permission` (ACP) or an approval request (codex). The pane shows a guarded card and answers with
/// `AgentChatClient.respond(to:with:)`.
nonisolated public struct AgentChatPermissionRequest: Sendable, Equatable {
    public struct Option: Sendable, Equatable {
        /// ACP kinds: `allow_once`, `allow_always`, `reject_once`, `reject_always` (codex answers are mapped to these).
        public var id: String
        public var name: String
        public var kind: String
        public init(id: String, name: String, kind: String) {
            self.id = id
            self.name = name
            self.kind = kind
        }
    }
    /// Client-chosen id for this request (unique per client).
    public var id: String
    public var toolCall: AgentChatToolCall
    public var options: [Option]
    /// (Decision cards) Not a permission but the agent's own question to the person (Claude Code's AskUserQuestion as
    /// an ACP form elicitation, Codex's request_user_input, Aere's `ask_person`). Its `options` are the choices
    /// (`choice.<n>`, kind `answer`) and Skip (`skip`, kind `reject_once`); it is answered with `.selected` (one choice
    /// or Skip) or `.answered` (several choices, or the person's own words).
    public var question: AgentChatQuestion?
    /// (Question card) The questions asked together share this (nil: a question on its own).
    public var form: String?
    /// The agent's own reviewer refused this, and the agent went on without it (`AgentChatHeld`).
    public var isHeld = false
    /// Aere itself asks whether this chat may work on that machine of the person's ("Mac mini"). Only Aere sets it: what an agent sends
    /// can't look like it.
    public var machine: String?

    public init(id: String, toolCall: AgentChatToolCall, options: [Option], question: AgentChatQuestion? = nil, form: String? = nil) {
        self.id = id
        self.toolCall = toolCall
        self.options = options
        self.question = question
        self.form = form
    }

    /// `command`: what waits for the answer. The title says it all for an Aere that doesn't know `machine`.
    public static func working(on machine: String, command: String?, id: String) -> AgentChatPermissionRequest {
        let call = AgentChatToolCall(id: id, title: "Work on \(machine). Commands there run as you, without asking.", kind: "other", status: .pending, detail: command)
        var request = AgentChatPermissionRequest(id: id, toolCall: call, options: [
            Option(id: "deny", name: "Deny", kind: "reject_once"),
            Option(id: "always", name: "Always allow", kind: "allow_always"),
            Option(id: "chat", name: "Allow in this chat", kind: "allow_once"),
        ])
        request.machine = machine
        return request
    }

    /// Whether this answer is a no.
    public func refuses(_ option: String) -> Bool { options.first { $0.id == option }?.kind.hasPrefix("reject") ?? false }

    /// (iPhone, 2026-12-23) What each agent client puts in the ids of its questions. A count alone starts again with every
    /// agent, and an answer that comes late from another device would then land on another question.
    static func newRun() -> String { String(UUID().uuidString.prefix(8)).lowercased() }

    /// A question as a request: a choice per option, then Skip.
    public static func asking(_ question: AgentChatQuestion, id: String, form: String? = nil) -> AgentChatPermissionRequest {
        var options = question.options.enumerated().map { index, option in
            Option(id: "choice.\(index)", name: option.label, kind: "answer")
        }
        options.append(Option(id: AgentChatQuestion.skipID, name: "Skip", kind: "reject_once"))
        // (SEC-B2) A question from someone other than the agent says who asks, wherever its title is shown.
        let title = question.source.map { "\($0) asks: \(question.text)" } ?? question.text
        let call = AgentChatToolCall(id: id, title: title, kind: "question", status: .pending, detail: question.header)
        return AgentChatPermissionRequest(id: id, toolCall: call, options: options, question: question, form: form)
    }
}

nonisolated public enum AgentChatStopReason: String, Sendable, Equatable {
    case endTurn = "end_turn"
    case maxTokens = "max_tokens"
    case maxTurnRequests = "max_turn_requests"
    case refusal
    case cancelled
}

/// Everything the pane renders. Chunks arrive in order; a tool call's later updates carry the same `id`.
nonisolated public enum AgentChatEvent: Sendable, Equatable {
    case messageChunk(String)
    /// (Media in chats) A picture, video or sound in the answer itself, at this place in its text.
    case media(AgentChatMedia)
    /// The message its chunks made is complete; later text is another one (Codex says so, other agents don't).
    case messageEnded
    case thoughtChunk(String)
    case toolCall(AgentChatToolCall)
    case toolCallUpdate(AgentChatToolCall)
    case plan([AgentChatPlanEntry])
    case permissionRequest(AgentChatPermissionRequest)
    /// Questions the agent asked without waiting for them (Codex outside its Plan mode): the answers go to it as a message
    /// (`AgentChatAsked.reply`), into the turn or after it. Never in a replay (their text comes as a `messageChunk`).
    case asked(AgentChatAsked)
    /// The agent's own reviewer refused something the person may still allow (`allowHeld`). The agent doesn't wait for it.
    case held(AgentChatHeld)
    /// (Chat redesign) The session's settings (the whole list, each time it changes).
    case configOptions([AgentChatConfigOption])
    /// (Chat redesign) The agent's slash commands (the whole list).
    case commands([AgentChatCommand])
    /// The agent named the chat, or named it anew (one clean line, never empty).
    case title(String)
    /// (Session history) While a session is reopened (`loadSession`), the person's own earlier message text (chunks of
    /// one message come in order; agent text, thoughts and tool calls of the replay come as the usual events).
    case userMessageChunk(String)
    /// (Session history) The reopened session's replay is over (always after its last replayed event).
    case historyLoaded
    /// (2026-12-17, queueing) The agent took a message that was steered into the running turn into its conversation
    /// (codex: the steer's `userMessage` item). Agents that don't say so are judged by their next step.
    case steerRead
    /// (Codex) The agent shortened the chat: of what Aere told it (`tell`) only its instructions are left. Not even those when it
    /// couldn't be given them, which it says while the chat opens.
    case forgotWhatItWasTold(hasInstructions: Bool)
    /// The current prompt's turn ended.
    case turnEnded(AgentChatStopReason)
    /// What the agent still does on its own outside a prompt: how many commands it left running in the background (the
    /// whole number, each time it changes), and whether it is in a turn now, its own follow-up turns included (they come
    /// after such a command ends, with the usual events but no `turnEnded`).
    case background(tasks: Int, inTurn: Bool)
    /// (Inkwell) What the agent reported about its usage (the whole picture each time a part of it changes).
    case usage(AgentChatUsage)
    /// Something went wrong that the person should see (one line, already cleaned); the chat may continue.
    case failed(String)
    /// (PR 2, agent commands) A line for the person outside any turn, not a problem (Codex: "Signed in to Linear.").
    case notice(String)
    /// (PR 2, agent commands) The agent copied this chat into a new session of its own (Codex `/fork`): Aere opens it
    /// in a new chat.
    case forkedSession(String)
    /// The agent program ended (exit status, or nil when it was killed). Always the last event.
    case exited(Int32?)
}

nonisolated public enum AgentChatError: Error, Sendable, Equatable {
    case launchFailed(String)
    case notSignedIn(String)
    /// Aere couldn't make sense of the agent's answer.
    case protocolError(String)
    /// The agent itself reported this error (one line, already cleaned), e.g. a model its account can't use.
    case agentError(String)
    case closed
    /// (Playtest) The agent didn't answer `method` in time. The method is for logs only; people see
    /// "<Agent> didn't answer in time."
    case timedOut(String)
    /// (Playtest) The chat can't do that in its current state (not started, a turn still running): one plain sentence,
    /// shown as it is.
    case notReady(String)
}

/// The folders of a session were changed (`AgentChatClient.changeFolders`).
nonisolated public struct AgentChatFolderChange: Sendable, Equatable {
    /// The session is a new one, as nothing was said in the one before.
    public var sessionID: String?
    /// Its settings as they are now: what they were, where the agent still has that.
    public var options: [AgentChatConfigOption]

    public init(sessionID: String? = nil, options: [AgentChatConfigOption]) {
        self.sessionID = sessionID
        self.options = options
    }
}

/// One chat with one agent program. Implementations are actors (or otherwise thread-safe); every call may be made
/// from the main actor.
public protocol AgentChatClient: AnyObject, Sendable {
    /// Ordered events of this chat; finishes after `.exited`.
    var events: AsyncStream<AgentChatEvent> { get }
    /// Starts the process and runs `initialize`.
    func start() async throws -> AgentChatAgentInfo
    /// (2026-12-16) Starts it only to list or delete its sessions, with no chat: an agent that needs a sign-in to chat
    /// (Codex) doesn't need one for that. Default: `start()`.
    func startForSessions() async throws -> AgentChatAgentInfo
    /// ACP `session/new` (with `options.mcpServer`) / codex `thread/start`. Returns the agent's session id.
    func newSession(_ options: AgentChatSessionOptions) async throws -> String
    /// ACP `session/prompt` / codex `turn/start`. Returns when the turn ends (its events have been yielded).
    func prompt(_ content: [AgentChatContent]) async throws -> AgentChatStopReason
    /// (2026-12-17, queueing) Adds `content` to the turn that runs (`AgentChatAgentInfo.steering`). Never starts a turn:
    /// with none running it answers `.noTurnRunning`. Default: `.refused`.
    func steer(_ content: [AgentChatContent]) async -> AgentChatSteerOutcome
    /// Answers a `.permissionRequest` once; later answers for the same id are ignored.
    func respond(to requestID: String, with answer: AgentChatPermissionAnswer) async
    /// The person allows what the agent's reviewer refused (`AgentChatHeld.approval`): it may try that once more, in the turn that runs or
    /// the next one.
    func allowHeld(_ approval: Data) async throws
    /// Puts Aere's own words into the conversation, as part of what the agent was told before the next message: no turn starts, and the
    /// person's message stays theirs. Codex only (`thread/inject_items`).
    func tell(_ words: String) async throws
    /// ACP `session/cancel` / codex `turn/interrupt`; pending permission requests are answered `.cancelled`.
    func cancel() async
    /// Ends the process (see the file header). Idempotent.
    func close() async
    /// (Chat redesign) Changes one of the session's settings (`AgentChatConfigOption.id`, a choice's value, or "true" /
    /// "false"). Returns the whole list as it is now (also sent as a `.configOptions` event). Throws when the agent
    /// refuses; the old value then stays.
    func setConfigOption(_ id: String, value: String) async throws -> [AgentChatConfigOption]
    /// (Folders in any chat) From the next message on the session has these folders beside its own (`addedFolders`): the whole list. A
    /// shorter one takes a folder out only with `AgentChatAgentInfo.takesFoldersBack`. Only when `AgentChatAgentInfo.changesFolders` (or before the first message, for an agent that
    /// takes extra roots), and never while a turn runs: that would end it.
    func changeFolders(_ folders: [URL]) async throws -> AgentChatFolderChange
    /// (Session history) One page of the agent's own sessions (ACP `session/list` with no folder filter, codex
    /// `thread/list`). Only when `AgentChatAgentInfo.canListSessions`; call after `start()`.
    func listSessions(cursor: String?) async throws -> AgentChatSessionPage
    /// (Session history) Reopens one of the agent's sessions instead of `newSession` (ACP `session/load`, codex
    /// `thread/resume`) with Aere's MCP server, as `newSession` would. Its transcript arrives first as events
    /// (`.userMessageChunk`, `.messageChunk`, thoughts, tool calls), then `.historyLoaded`. `cwd` is the folder the
    /// session ran in (nil or gone: see `AgentChatResumeFolder`). Returns the session id.
    func loadSession(_ id: String, cwd: String?, options: AgentChatSessionOptions) async throws -> String
    /// (Session history) The folder the current session runs in, as sent to the agent (nil before a session, or
    /// when the client doesn't know).
    func sessionWorkingDirectory() async -> String?
    /// (2026-12-16) Deletes one of the agent's own sessions from its history (ACP `session/delete`, codex
    /// `thread/delete`). Only when `AgentChatAgentInfo.canDeleteSessions`; call after `start()`. A session the agent no
    /// longer has counts as deleted (ACP: `-32002` is a success). Needs no session of its own.
    func deleteSession(_ id: String) async throws
    /// True when every `prompt` that returns puts `.turnEnded` into `events` first, so a turn can wait for that marker
    /// instead of guessing from a quiet moment that the stream is drained. No default (review): a wrapper that forgot
    /// it silently said false. Clients that answer false are drained until the stream goes quiet.
    var sendsTurnEnded: Bool { get }
    /// (Project Spaces, step 1) The agent program's pid (it leads its own process group), nil before it started or
    /// for clients without a process. Read for the memory a chat uses.
    var processIdentifier: Int32? { get }
    /// Whether commands the agent left running still do (a dev server): closing it would end them. Nil: it can't say.
    func hasCommandsRunning() async -> Bool?
}

extension AgentChatClient {
    public var processIdentifier: Int32? { nil }

    public func hasCommandsRunning() async -> Bool? { nil }

    public func steer(_ content: [AgentChatContent]) async -> AgentChatSteerOutcome { .refused(nil) }

    public func allowHeld(_ approval: Data) async throws { throw AgentChatError.protocolError("This agent has no reviewer.") }

    public func tell(_ words: String) async throws { throw AgentChatError.protocolError("This agent can't be told anything beside a message.") }

    public func startForSessions() async throws -> AgentChatAgentInfo { try await start() }

    /// Clients without settings (test doubles) refuse every change.
    public func setConfigOption(_ id: String, value: String) async throws -> [AgentChatConfigOption] {
        throw AgentChatError.protocolError("This agent has no settings to change.")
    }

    public func changeFolders(_ folders: [URL]) async throws -> AgentChatFolderChange {
        throw AgentChatError.protocolError("This agent can't take other folders into a chat that goes on.")
    }

    public func listSessions(cursor: String?) async throws -> AgentChatSessionPage {
        throw AgentChatError.protocolError("This agent can't list its sessions.")
    }

    public func loadSession(_ id: String, cwd: String?, options: AgentChatSessionOptions) async throws -> String {
        throw AgentChatError.protocolError("This agent can't load its sessions.")
    }

    public func sessionWorkingDirectory() async -> String? { nil }

    public func deleteSession(_ id: String) async throws {
        throw AgentChatError.protocolError("This agent can't delete its sessions.")
    }
}

/// (Session history) Reading the agents' session lists into `AgentChatSessionSummary`s: strict and bounded.
nonisolated public enum AgentChatSessionParsing {
    public static let maxSessionsPerPage = 200
    public static let maxTitleCharacters = 200
    static let maxIDCharacters = 512
    static let maxPathCharacters = 4096
    static let maxCursorCharacters = 4096

    /// A summary, or nil when the id is missing, empty or too long. `title`: control, bidi and line characters
    /// dropped (as `AgentChatText.line`), one line, ≤ 200 characters.
    public static func summary(id: Any?, title: Any?, cwd: Any?, updatedAt: Any?) -> AgentChatSessionSummary? {
        guard let id = id as? String, !id.isEmpty, id.utf16.count <= maxIDCharacters else { return nil }
        let path = (cwd as? String).flatMap { $0.isEmpty || $0.utf16.count > maxPathCharacters ? nil : $0 }
        return AgentChatSessionSummary(id: id, title: Self.title(title) ?? "", cwd: path, updatedAt: date(updatedAt))
    }

    /// A title as one clean line, or nil (absent, empty, not text).
    static func title(_ raw: Any?) -> String? {
        let line = AgentChatText.line((raw as? String) ?? "")
        return line.isEmpty ? nil : String(line.prefix(maxTitleCharacters))
    }

    /// An ISO 8601 text (with or without fractional seconds) or a number of seconds since 1970.
    public static func date(_ raw: Any?) -> Date? {
        if let number = raw as? NSNumber, CFGetTypeID(number as CFTypeRef) != CFBooleanGetTypeID() {
            var seconds = number.doubleValue
            if seconds > 100_000_000_000 { seconds /= 1000 }  // milliseconds
            return seconds > 0 ? Date(timeIntervalSince1970: seconds) : nil
        }
        guard let text = raw as? String, !text.isEmpty, text.count <= 64 else { return nil }
        let plain = ISO8601DateFormatter()
        if let date = plain.date(from: text) { return date }
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return fractional.date(from: text)
    }

    /// The cursor of a page with `sessions` on it: none after an empty page. (OpenCode gives one on every page, the last
    /// included; the empty page after it ends the list.)
    public static func cursor(_ raw: Any?, after sessions: [AgentChatSessionSummary]) -> String? {
        sessions.isEmpty ? nil : cursor(raw)
    }

    /// A page cursor as the agent gave it, or nil (absent, empty, not text, too long).
    public static func cursor(_ raw: Any?) -> String? {
        guard let text = raw as? String, !text.isEmpty, text.utf16.count <= maxCursorCharacters else { return nil }
        return text
    }
}

/// (Session history) The folder a reopened session runs in. The agents keep a session's history by its folder (Claude
/// Code under `~/.claude/projects/<folder>`), so it is reopened in the folder it ran in. An Aere chat without a project
/// ran in an `aere-agent-chat-<uuid>` folder of its own, removed when it closed with nothing in it: that one is made again (0700,
/// empty). Any other folder that is gone (or no folder) → `fallback`, the launch's own working folder.
nonisolated public enum AgentChatResumeFolder {
    public static let aereChatPrefix = "aere-agent-chat-"
    /// Where they are, in the home folder (Aere and its Dev build). Before 2026-12-25 they were in the temporary directory.
    public static let roots = [".aere/chats", ".aere-dev/chats"]
    /// (Tests) Another place for them.
    public nonisolated(unsafe) static var testRoot: URL?

    public static func resolve(_ cwd: String?, fallback: URL?) -> URL? {
        guard let cwd, !cwd.isEmpty, cwd.hasPrefix("/") else { return fallback }
        let url = URL(fileURLWithPath: cwd, isDirectory: true).standardizedFileURL
        var isDirectory: ObjCBool = false
        if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) {
            return isDirectory.boolValue ? url : fallback
        }
        guard isAereChatFolder(url) else { return fallback }
        do {
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            return url
        } catch {
            return fallback
        }
    }

    /// `aere-agent-chat-<uuid>` in one of `roots` or the temporary directory (compared with symlinks resolved:
    /// `/var/…` and `/private/var/…` are the same folder).
    public static func isAereChatFolder(_ url: URL) -> Bool {
        let name = url.lastPathComponent
        guard name.hasPrefix(aereChatPrefix), UUID(uuidString: String(name.dropFirst(aereChatPrefix.count))) != nil else { return false }
        let parent = url.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL.path
        let home = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
        let places = [FileManager.default.temporaryDirectory] + roots.map { home.appendingPathComponent($0, isDirectory: true) }
            + [testRoot].compactMap { $0 }
        return places.contains { $0.resolvingSymlinksInPath().standardizedFileURL.path == parent }
    }
}

/// (Chat redesign) Reading ACP's session config options (and the older `models` / `modes` session fields) into
/// `AgentChatConfigOption`s. Strict and bounded: at most 24 options of at most 200 choices, names cut to one line.
nonisolated public enum AgentChatConfigParsing {
    public static let maxOptions = 24
    public static let maxChoices = 200

    /// `configOptions` of a `session/new` answer, a `session/set_config_option` answer or a `config_option_update`.
    public static func options(_ raw: Any?) -> [AgentChatConfigOption] {
        guard let list = raw as? [[String: Any]] else { return [] }
        return list.prefix(maxOptions).compactMap(option)
    }

    static func option(_ object: [String: Any]) -> AgentChatConfigOption? {
        guard let id = object["id"] as? String, !id.isEmpty else { return nil }
        let name = AgentChatText.line((object["name"] as? String) ?? id)
        let type = (object["type"] as? String) ?? "select"
        let category = object["category"] as? String
        let description = (object["description"] as? String).map(AgentChatText.line)
        if type == "boolean" {
            let on = (object["currentValue"] as? Bool) ?? ((object["currentValue"] as? String) == "true")
            return AgentChatConfigOption(id: id, name: name, category: category, description: description,
                                         currentValue: on ? "true" : "false", choices: [], isBoolean: true)
        }
        var choices: [AgentChatConfigOption.Choice] = []
        for entry in object["options"] as? [[String: Any]] ?? [] {
            if let nested = entry["options"] as? [[String: Any]] {
                // A group: {group, name, options:[…]}.
                let group = (entry["name"] as? String).map(AgentChatText.line) ?? (entry["group"] as? String)
                for item in nested { if let choice = choice(item, group: group) { choices.append(choice) } }
            } else if let choice = choice(entry, group: nil) {
                choices.append(choice)
            }
            if choices.count >= maxChoices { break }
        }
        let current = (object["currentValue"] as? String) ?? choices.first?.value ?? ""
        guard !choices.isEmpty else { return nil }
        return AgentChatConfigOption(id: id, name: name, category: category, description: description,
                                     currentValue: current, choices: Array(choices.prefix(maxChoices)))
    }

    private static func choice(_ object: [String: Any], group: String?) -> AgentChatConfigOption.Choice? {
        guard let value = (object["value"] as? String) ?? (object["id"] as? String) ?? (object["modelId"] as? String),
              !value.isEmpty else { return nil }
        return .init(value: value, name: AgentChatText.line((object["name"] as? String) ?? value),
                     description: (object["description"] as? String).map { AgentChatText.line($0) }, group: group)
    }

    /// The older `models: {availableModels:[{modelId,name,description}], currentModelId}` session field.
    public static func legacyModels(_ raw: Any?) -> AgentChatConfigOption? {
        guard let object = raw as? [String: Any], let list = object["availableModels"] as? [[String: Any]] else { return nil }
        let choices = list.prefix(maxChoices).compactMap { choice($0, group: nil) }
        guard !choices.isEmpty else { return nil }
        return AgentChatConfigOption(id: legacyModelID, name: "Model", category: "model",
                                     currentValue: (object["currentModelId"] as? String) ?? choices[0].value, choices: choices)
    }

    /// The older `modes: {availableModes:[{id,name,description}], currentModeId}` session field.
    public static func legacyModes(_ raw: Any?) -> AgentChatConfigOption? {
        guard let object = raw as? [String: Any], let list = object["availableModes"] as? [[String: Any]] else { return nil }
        let choices = list.prefix(maxChoices).compactMap { choice($0, group: nil) }
        guard !choices.isEmpty else { return nil }
        return AgentChatConfigOption(id: legacyModeID, name: "Mode", category: "mode",
                                     currentValue: (object["currentModeId"] as? String) ?? choices[0].value, choices: choices)
    }

    /// Ids Aere gives the older fields (never sent to the agent as config ids).
    public static let legacyModelID = "aere.legacy.model"
    public static let legacyModeID = "aere.legacy.mode"
}
