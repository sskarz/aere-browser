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

    public init(protocolKind: AgentChatProtocolKind, executable: URL, arguments: [String], environment: [String: String],
                workingDirectory: URL?, deliveredKeyVariable: String? = nil) {
        self.protocolKind = protocolKind
        self.executable = executable
        self.arguments = arguments
        self.environment = environment
        self.workingDirectory = workingDirectory
        self.deliveredKeyVariable = deliveredKeyVariable
    }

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
    /// The folder the user picked for this chat, or nil: then no file-system or terminal capability is offered and
    /// the agent's working directory is a fresh empty temporary folder.
    public var projectFolder: URL?
    /// A model the user picked (nil = the agent's default).
    public var model: String?

    public init(mcpServer: AgentChatMCPServer, projectFolder: URL? = nil, model: String? = nil) {
        self.mcpServer = mcpServer
        self.projectFolder = projectFolder
        self.model = model
    }
}

/// What the agent said about itself after `initialize`.
nonisolated public struct AgentChatAgentInfo: Sendable, Equatable {
    public var name: String
    public var version: String?
    /// The agent accepts images / embedded context in prompts (ACP `promptCapabilities`).
    public var acceptsImages: Bool
    public var acceptsEmbeddedContext: Bool

    public init(name: String, version: String?, acceptsImages: Bool, acceptsEmbeddedContext: Bool) {
        self.name = name
        self.version = version
        self.acceptsImages = acceptsImages
        self.acceptsEmbeddedContext = acceptsEmbeddedContext
    }
}

/// One block of a prompt. The pane builds these from the composer text and the context chips.
nonisolated public enum AgentChatContent: Sendable, Equatable {
    case text(String)
    /// A context chip: an embedded resource (ACP `resource` with `uri` + `text`), or plain text with a header for
    /// agents that don't accept embedded context.
    case resource(uri: String, title: String, mimeType: String, text: String)
}

nonisolated public enum AgentChatToolStatus: String, Sendable, Equatable {
    case pending, inProgress, completed, failed
}

/// One tool call as the agent reported it (ACP `tool_call` / `tool_call_update`, codex `item/*`).
nonisolated public struct AgentChatToolCall: Sendable, Equatable {
    public var id: String
    /// One line for people ("aere.click e12", "Read file", …).
    public var title: String
    /// ACP kind (`read`, `edit`, `execute`, `fetch`, `think`, `other`, …) or the codex item type.
    public var kind: String
    public var status: AgentChatToolStatus
    /// The call's input as compact text (capped by the client at 4 KB), shown only when the row is expanded.
    public var detail: String?
    /// The call's output as text (capped at 16 KB), shown only when expanded.
    public var output: String?

    public init(id: String, title: String, kind: String, status: AgentChatToolStatus, detail: String? = nil, output: String? = nil) {
        self.id = id
        self.title = title
        self.kind = kind
        self.status = status
        self.detail = detail
        self.output = output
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

    public init(id: String, toolCall: AgentChatToolCall, options: [Option]) {
        self.id = id
        self.toolCall = toolCall
        self.options = options
    }
}

nonisolated public enum AgentChatPermissionAnswer: Sendable, Equatable {
    case selected(optionID: String)
    /// The card was dismissed, the turn cancelled or the chat closed.
    case cancelled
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
    case thoughtChunk(String)
    case toolCall(AgentChatToolCall)
    case toolCallUpdate(AgentChatToolCall)
    case plan([AgentChatPlanEntry])
    case permissionRequest(AgentChatPermissionRequest)
    /// The current prompt's turn ended.
    case turnEnded(AgentChatStopReason)
    /// Something went wrong that the person should see (one line, already cleaned); the chat may continue.
    case failed(String)
    /// The agent program ended (exit status, or nil when it was killed). Always the last event.
    case exited(Int32?)
}

nonisolated public enum AgentChatError: Error, Sendable, Equatable {
    case launchFailed(String)
    case notSignedIn(String)
    case protocolError(String)
    case closed
}

/// One chat with one agent program. Implementations are actors (or otherwise thread-safe); every call may be made
/// from the main actor.
public protocol AgentChatClient: AnyObject, Sendable {
    /// Ordered events of this chat; finishes after `.exited`.
    var events: AsyncStream<AgentChatEvent> { get }
    /// Starts the process and runs `initialize`.
    func start() async throws -> AgentChatAgentInfo
    /// ACP `session/new` (with `options.mcpServer`) / codex `thread/start`. Returns the agent's session id.
    func newSession(_ options: AgentChatSessionOptions) async throws -> String
    /// ACP `session/prompt` / codex `turn/start`. Returns when the turn ends (its events have been yielded).
    func prompt(_ content: [AgentChatContent]) async throws -> AgentChatStopReason
    /// Answers a `.permissionRequest` once; later answers for the same id are ignored.
    func respond(to requestID: String, with answer: AgentChatPermissionAnswer) async
    /// ACP `session/cancel` / codex `turn/interrupt`; pending permission requests are answered `.cancelled`.
    func cancel() async
    /// Ends the process (see the file header). Idempotent.
    func close() async
}
