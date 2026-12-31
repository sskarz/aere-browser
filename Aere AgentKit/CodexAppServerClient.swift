//
//  CodexAppServerClient.swift
//  AereAgentKit
//
//  (M18 Phase 5, acp-client) `codex app-server` (OpenAI's own JSON-RPC over stdio, lines without the `"jsonrpc"`
//  member; the protocol was read from `codex app-server generate-json-schema`, codex-cli 0.167). One child process
//  per chat. Its threads are Codex's own: kept in `~/.codex` like any other (the history lists them), under the
//  approval policy and sandbox of the person's own Codex config.
//
//  Flow: `initialize` + `initialized`, `account/read` (no account → `notSignedIn`; not asked of a start only to list or
//  delete sessions, `startForSessions`, which Codex allows signed out) → `thread/start` {cwd, model?, config:
//  {mcp_servers:{aere:{command, args, env}}}} → `turn/start` {threadId, input:[text]} with `item/*` / `turn/*`
//  notifications turned into `AgentChatEvent`s → `turn/completed` ends the turn. Approvals (`item/commandExecution/
//  requestApproval`, `item/fileChange/requestApproval`, `mcpServer/elicitation/request`) become `.permissionRequest`;
//  `turn/interrupt` is cancel.
//
//  (Session history) `thread/list` {limit 50, sortKey updated_at, cursor?} (no folder filter) lists Codex's own threads;
//  `thread/resume` {threadId, cwd, config with Aere's MCP server, model only when picked} reopens one: the answer's
//  `thread.turns[].items[]` are replayed as `.userMessageChunk` / `.messageChunk`, then `.historyLoaded`.
//
//  (Inkwell) Usage: `thread/tokenUsage/updated` (this thread's) and, for a ChatGPT sign-in, `account/rateLimits/read` once
//  plus `account/rateLimits/updated` become `.usage` (`AgentChatUsage`).
//
//  (PR 2, agent commands) The "/" menu, as in Codex's own terminal (`codex-rs/tui/src/slash_command.rs`, 0.178): its skills
//  (`skills/list` {cwds:[the thread's folder]}, again on `skills/changed`), each run as `$name …` text plus the
//  `{type: skill, name, path}` input item; and the built-ins that have an app-server call of their own: `/compact`
//  (`thread/compact/start`), `/review [instructions]` (`review/start`, inline: uncommitted changes, or custom), `/mcp
//  [verbose | login <server>]` (`mcpServerStatus/list`, a Sign in link from `mcpServer/oauth/login`), `/status` (what
//  the client knows: model, permissions, folder, account, context), `/goal [objective | pause | resume | clear]`
//  (`thread/goal/*`), `/fork` (`thread/fork`, opened in a new chat) and `/skills`. `/init` (a canned prompt) and `/diff`
//  (`command/exec` of git) are not listed. Aere's own controls (`/new`, `/model`…) are the pane's.
//
//  Aere's MCP server reaches codex through the PER-THREAD `config` of `thread/start` (the same override as
//  `-c mcp_servers.aere.…`, but over the pipe): the chat key travels in that JSON line, never in argv (`ps`) and never in
//  a config file. Context chips arrive as text with a header (`acceptsEmbeddedContext` false).
//

import Foundation

public actor CodexAppServerClient: AgentChatClient {
    public nonisolated static let initializeTimeout: TimeInterval = 20
    public nonisolated static let requestTimeout: TimeInterval = 30

    public nonisolated let events: AsyncStream<AgentChatEvent>
    private let continuation: AsyncStream<AgentChatEvent>.Continuation
    private nonisolated let channel = AgentRPCChannel(sendsVersionMember: false)

    /// (Project Spaces, step 1) The agent program's pid while it runs.
    public nonisolated var processIdentifier: Int32? {
        let pid = channel.process.processIdentifier
        return pid > 0 && !channel.process.hasExited ? pid : nil
    }
    private let launch: AgentChatLaunch

    private var consumer: Task<Void, Never>?
    private var threadID: String?
    /// (Session history) The folder the thread runs in (as codex reported it, else as sent).
    private var sessionCwd: String?
    /// The folders the person added to this chat, and whether Codex has yet to be told of a change.
    private var addedFolders: [URL] = []
    private var owesFolders = false
    private var started = false
    private var exitedEmitted = false
    private var closed = false
    private var nextPermission = 1
    /// `AgentChatPermissionRequest.newRun()`
    private let askRun = AgentChatPermissionRequest.newRun()
    private enum PermissionKind { case command, fileChange, elicitation, permissions }
    private struct PendingPermission {
        var id: AgentJSON
        var kind: PermissionKind
        var decisions: [String: Any]
        var item: String
        var grantedPermissions: [String: Any]?
    }
    private var permissions: [String: PendingPermission] = [:]
    /// (Decision cards) Questions asked one card at a time: `request_user_input` (by question id) or an MCP server's
    /// form, by the waiting question's id.
    private enum QuestionSource { case userInput(ids: [String]), form([AgentChatQuestionForms.Field]) }
    private var questionRuns: [String: (id: AgentJSON, source: QuestionSource, form: String, run: AgentChatQuestionRun)] = [:]
    private var tools: [String: AgentChatToolCall] = [:]
    /// The commands of the running turn that Codex hasn't said ended, by item id.
    private var openCommands: [String: OpenCommand] = [:]
    private var commandCheck: Task<Void, Never>?
    private var commandLooks = 0
    /// The seconds between two looks at `openCommands`: each longer than the one before, short again when something happened.
    private let commandCheckDelays: [TimeInterval]
    /// (Chat redesign) `model/list`: each model's id, name, efforts, default effort and service tiers.
    private struct ServiceTierEntry { var id: String; var name: String; var description: String }
    private struct ModelEntry {
        var id: String; var name: String; var description: String?; var efforts: [(String, String)]; var defaultEffort: String?
        var serviceTiers: [ServiceTierEntry] = []; var defaultServiceTier: String? = nil
    }
    private var models: [ModelEntry] = []
    /// The model / effort the next `turn/start` asks for (nil = the thread's own).
    private var chosenModel: String?
    /// The model `model/list` marks `isDefault` for this account (Codex's own pick for this sign-in).
    private var accountDefaultModel: String?
    /// `account/read` said ChatGPT sign-in (not an API key): then `model/list` is exactly what this account may use.
    private var signedInWithChatGPT = false
    /// (Inkwell) What Codex reported about usage: the thread's tokens and the account's limits.
    private var usage = AgentChatUsage()
    /// The thread's tokens when the running turn began: what they gained since is the reply's. Nil: not known, as in a reopened
    /// thread whose total Codex hasn't said.
    private var tokensBefore: AgentChatUsage.Tokens?
    /// This client started the thread, so its count begins at nothing.
    private var threadIsNew = false
    private var askedForDays: Date?
    private var chosenEffort: String?
    private var configServiceTier: String?
    private var chosenServiceTier: String?
    /// The person picked a speed tier explicitly (otherwise Codex keeps its own config default).
    private var serviceTierPicked = false
    /// A non-default service tier is active on the thread (reported by Codex or sent on a prior turn).
    private var serviceTierSent = false
    /// Set when switching to a model that lacks the sticky tier previously sent on the thread.
    private var serviceTierNeedsReset = false
    private var configOptions: [AgentChatConfigOption] = []
    /// What pays, on the account Codex is signed in to.
    private var pay: AgentPay?
    /// Whose models this chat uses, from the person's Codex settings. Nil: OpenAI's.
    private var modelProvider: String?
    public nonisolated static let modelOptionID = "model"
    public nonisolated static let effortOptionID = "reasoning_effort"
    public nonisolated static let serviceTierOptionID = "service_tier"
    public nonisolated static let defaultServiceTierID = "default"
    /// (Permission picker) Codex's approval + sandbox presets (the ones its own /approvals offers), as one "mode" setting.
    public nonisolated static let permissionOptionID = "permissions"
    /// "Your Codex config": the person's own Codex settings, when none of the presets says the same.
    public nonisolated static let ownPermissionsID = "config"
    /// What stands under it when those settings let Codex only read.
    public nonisolated static let ownReadOnlyDetail = "However your Codex settings say: read only"
    /// `reviewer`: who answers what Codex asks for: the person (`user`), or Codex's own reviewer (`auto_review`). `profile`: which of
    /// `permissionProfile/list` it works in.
    private struct PermissionPreset {
        var value: String, name: String, detail: String, approval: String, sandbox: String, reviewer: String
        var profile: String { [Self.folder: ":workspace", "readOnly": ":read-only", "dangerFullAccess": ":danger-full-access"][sandbox] ?? "" }
        static let folder = "workspaceWrite"
    }
    /// (2026-12-27) As in Codex's own `/permissions`: "Ask for approval" and "Approve for me" (here "Auto") differ only in the
    /// reviewer. Auto used to leave the reviewer out, so it was one or the other by whether Codex trusted the folder.
    private nonisolated static let presets: [PermissionPreset] = [
        .init(value: "read-only", name: "Read only", detail: "Asks before any change",
              approval: "on-request", sandbox: "readOnly", reviewer: person),
        .init(value: "ask", name: "Ask for approval", detail: "Works in its folder, asks you for the rest",
              approval: "on-request", sandbox: "workspaceWrite", reviewer: person),
        .init(value: "auto", name: "Auto", detail: "Works in its folder, Codex checks the rest",
              approval: "on-request", sandbox: "workspaceWrite", reviewer: ownReviewer),
        .init(value: "full-access", name: "Full access", detail: "Everything on this computer, never asks",
              approval: "never", sandbox: "dangerFullAccess", reviewer: person),
    ]
    private nonisolated static let person = "user", ownReviewer = "auto_review", everything = "dangerFullAccess"
    /// Who may answer Codex's requests here; empty with a Codex that has no reviewer. The person's organization can rule one out.
    private var reviewers: [String] = []
    /// (2026-12-29) What Codex itself lists (`permissionProfile/list`), without what the person's organization rules out. Nil: a Codex that
    /// doesn't know the question, and then `presets` are all there is.
    private var profiles: [(id: String, detail: String?)]?
    /// The profiles that aren't one of `presets`: the person's own, and any that Codex gets later.
    private var ownProfiles: [(id: String, detail: String?)] {
        (profiles ?? []).filter { profile in !Self.presets.contains { $0.profile == profile.id } }
    }
    private func ownProfile(_ value: String) -> String? { ownProfiles.first { AgentModeLook.ownProfile + $0.id == value }?.id }
    /// The profile the thread came in, for the way back to the config; nil when it is in none that can be asked for by name.
    private var configProfile: String?
    /// Who is asked in a profile of the person's: as their config says. What a reopened thread came with is the mode it was in last.
    private var profileApproval: Any?
    private var profileReviewer: String?
    /// The person's profile whose `deny` holds in this thread. Codex keeps that under every policy but Full access, which ends it.
    private var closedBy: String?
    private var fullAccessSent = false
    private var offeredPresets: [PermissionPreset] {
        reviewedPresets.filter { preset in profiles?.contains { $0.id == preset.profile } ?? true }
    }
    private var reviewedPresets: [PermissionPreset] {
        guard reviewers.contains(Self.ownReviewer) else {
            // Without a reviewer of its own, Auto asks the person: that is "Ask for approval", under the name it had.
            return Self.presets.filter { $0.value != "ask" }.map { preset in
                var preset = preset
                if preset.value == "auto" { (preset.detail, preset.reviewer) = ("Works in its folder, asks you for the rest", Self.person) }
                return preset
            }
        }
        return Self.presets.filter { $0.value != "ask" || reviewers.contains(Self.person) }
    }
    /// The person's own limits for work in a folder (network, more folders), kept in Auto and Ask for approval.
    private var workspacePolicy: [String: Any]?
    /// What the thread started with (from the person's Codex config), shown as "Your Codex config" when no preset fits.
    private var configPermission: String?
    /// The preset the person picked (nil = Codex's own config).
    private var chosenPermission: String?
    /// What `thread/start` reported (the person's Codex config), sent back when they return to "Your Codex config"
    /// after a preset: a turn's overrides stay for the turns after it, so leaving them out wouldn't undo the preset.
    private var configApproval: Any?
    private var configSandbox: Any?
    private var configReviewer: String?
    /// A preset went out in a turn, so from then on the config has to be sent too when it is the mode.
    private var presetSent = false
    private var toolOrder: [String] = []
    private nonisolated static let maxTrackedTools = 500
    public nonisolated static let maxPendingPermissions = 16

    private final class Turn {
        var id: String?
        /// (#1719) `cancel()` came before `turn/start` was answered: interrupt as soon as the turn has an id.
        var cancelRequested = false
        var finished: (status: String, message: String?)?
        var waiter: CheckedContinuation<(status: String, message: String?), Never>?
        /// (PR 2) A turn this client started (`turn/start`, `review/start`, `thread/compact/start`): one whose id comes
        /// only with `turn/started` is this one. A built-in Aere answers itself starts none.
        var startsTurn = false
        /// (Second review) Its start call answers with no turn id (`thread/compact/start`): only then is a `turn/started`
        /// while it runs this turn's. Otherwise a turn that starts meanwhile is Codex's own (a goal's).
        var idComesWithStarted = false
    }
    private var activeTurn: Turn?
    /// (PR 2) A turn Codex started on its own (working toward a `/goal`): its events show as the agent working
    /// outside a prompt (`.background`), its text as a reply of its own.
    private var ownTurnID: String?
    /// (Nightly 12-17) Turns that completed while our start call's answer (which names the turn) was still on its way:
    /// a quick turn's `turn/completed` can be read before that answer resumes `awaitTurn`, and was then lost (the
    /// prompt waited forever). `awaitTurn` takes the outcome once the answer names the turn.
    private var earlyCompletions: [String: (status: String, message: String?)] = [:]
    /// Unsolicited `turn/started` / `turn/completed` notifications that arrive before `thread/start` assigns `threadID`.
    private var earlyThreadTurns: [(started: Bool, threadID: String, turnID: String)] = []

    /// (PR 2, agent commands) The thread's skills (`skills/list`), as commands.
    private struct Skill { var name: String; var description: String; var path: String }
    private var skills: [Skill] = []
    /// `agentMessage` items whose text came in deltas (a review's answer comes whole, in its `item/completed`).
    private var streamedMessages: Set<String> = []
    /// The review row of a running `/review` (`enteredReviewMode` → `exitedReviewMode`).
    private var reviewToolID: String?
    /// (Review) What `exitedReviewMode` said, shown when no agent message came during the review; and whether one did.
    private var reviewFallback: String?
    private var reviewSaid = false
    /// (Review) Each `skills/list` asked; only the newest answer is used.
    private var skillsGeneration = 0
    /// `mcpServer/oauth/login` attempts → the server's name.
    private var mcpLogins: [String: String] = [:]
    /// Codex's built-ins that have an app-server call of their own.
    public nonisolated static let builtinCommands: [AgentChatCommand] = [
        AgentChatCommand(name: "compact", description: "Summarize the conversation to free up context"),
        AgentChatCommand(name: "review", description: "Review your current changes, or follow your instructions",
                         hint: "[instructions]"),
        AgentChatCommand(name: "mcp", description: "List MCP servers and their tools; sign in to one that needs it",
                         hint: "[verbose | login <server>]"),
        AgentChatCommand(name: "status", description: "Show the model, permissions, folder and context"),
        AgentChatCommand(name: "goal", description: "Set or view a goal Codex keeps working toward",
                         hint: "[objective | pause | resume | clear]"),
        AgentChatCommand(name: "fork", description: "Copy this chat into a new one"),
        AgentChatCommand(name: "skills", description: "List the skills Codex can use here"),
    ]

    public init(launch: AgentChatLaunch, projectFolder: URL? = nil, commandCheckDelays: [TimeInterval] = [1.5, 3, 6, 12, 30]) {
        self.launch = launch
        self.commandCheckDelays = commandCheckDelays
        var captured: AsyncStream<AgentChatEvent>.Continuation!
        events = AsyncStream(bufferingPolicy: .unbounded) { captured = $0 }
        continuation = captured
    }

    deinit {
        if !exitedEmitted {
            continuation.yield(.exited(nil))
            continuation.finish()
        }
        consumer?.cancel()
        commandCheck?.cancel()
    }

    // MARK: AgentChatClient

    public func start() async throws -> AgentChatAgentInfo { try await start(needsAccount: true) }

    /// (2026-12-16) Signed out, Codex still lists and deletes its threads (`thread/list`, `thread/delete`): no account asked.
    public func startForSessions() async throws -> AgentChatAgentInfo { try await start(needsAccount: false) }

    private func start(needsAccount: Bool) async throws -> AgentChatAgentInfo {
        guard !closed else { throw AgentChatError.closed }  // (#1717)
        guard !started else { throw AgentChatError.protocolError("The agent was already started.") }
        started = true
        do {
            try channel.start(launch)
        } catch {
            finishEvents(status: nil)
            throw error
        }
        let stream = channel.messages
        consumer = Task { [weak self] in
            for await message in stream {
                guard let self else { break }
                await self.handle(message)
            }
        }
        let initialize: AgentJSON?
        do {
            initialize = try await call("initialize", [
                "clientInfo": ["name": "aere", "title": "Aere Browser", "version": "1"],
                // `thread/backgroundTerminals/list` (`checkCommands`) is behind it. What the model is sent is the same either way.
                "capabilities": ["experimentalApi": true],
            ], timeout: Self.initializeTimeout)
        } catch {
            await close()  // (#1718)
            throw error
        }
        channel.notify("initialized", nil)
        let agent = initialize?.object?["userAgent"] as? String
        // "aere/0.167.0 (Mac OS …)": the codex version follows the client's name.
        let version = agent.flatMap { $0.split(separator: " ").first?.split(separator: "/").last.map(String.init) }
        // No account = not signed in (the answer has `account` null / absent).
        if let account = try? await call("account/read", [:], timeout: Self.requestTimeout)?.object {
            pay = AgentPay.codex(account)
            signedInWithChatGPT = ((account["account"] as? [String: Any])?["type"] as? String) == "chatgpt"
            if needsAccount, account["account"] == nil || account["account"] is NSNull {
                await close()  // (#1718)
                throw AgentChatError.notSignedIn("Codex isn't signed in. Sign in under Settings ▸ AI Agents (ChatGPT plan).")
            }
        }
        // (Inkwell) A ChatGPT plan's limits, asked once in the background; Codex pushes changes after each turn. An API key
        // has none (the read fails or comes back empty, and the pane shows no limits).
        if signedInWithChatGPT {
            changeUsage { $0.isSubscription = true }
            Task { [weak self] in
                guard let self, let answer = try? await self.call("account/rateLimits/read", [:], timeout: Self.requestTimeout) else { return }
                await self.adoptRateLimits(answer)
            }
            Task { [weak self] in await self?.askForDays() }
        }
        // Images go as `localImage` items (the copy in the chat's folder).
        // (Session history) `thread/list` and `thread/resume` are part of every app-server this client speaks to.
        var info = AgentChatAgentInfo(name: "Codex", version: version, acceptsImages: true, acceptsEmbeddedContext: false,
                                      canListSessions: true, canLoadSessions: true)
        // (2026-12-16) `thread/delete`: an older app-server answers "method not found", said as such by `deleteSession`.
        info.canDeleteSessions = true
        // (2026-12-17, queueing) `turn/steer` is part of the stable v2 API.
        info.steering = .codexTurnSteer
        info.acceptsInstructions = true
        (info.changesFolders, info.takesFoldersBack) = (true, true)
        return info
    }

    public func newSession(_ options: AgentChatSessionOptions) async throws -> String {
        // (2026-12-11, owner rule) Aere adds its MCP server and the folder: no approval policy, sandbox or ephemeral flag,
        // so Codex runs the way the person's own Codex config says (Aere provides the UI, not the rules). The one
        // owner-approved exception (2026-12-17): a Codex project chat's short fixed role note (`roleNote`, from
        // `ProjectMCPTools.roleNote`), sent as developer instructions ahead of the person's own (`addKit`); since 2026-12-30 any
        // Codex chat's line about the person's other Macs, while one lets agents in, is in it. And (2026-12-22)
        // what the person wrote for the chat's project, word for word.
        var params = Self.threadParams(options)
        let folder = options.projectFolder ?? launch.workingDirectory
        if let folder { params["cwd"] = folder.path }
        await addKit(options, to: &params)
        await addSkills(options.skillsFolder)
        let answer: AgentJSON?
        do {
            answer = try await call("thread/start", params, timeout: Self.requestTimeout)
        } catch let error as AgentRPCError {
            if AgentChatText.looksSignedOut(error.message) { throw AgentChatError.notSignedIn(AgentChatText.line(error.message)) }
            throw error.chatError
        }
        guard let id = (answer?.object?["thread"] as? [String: Any])?["id"] as? String, !id.isEmpty else {
            throw AgentChatError.protocolError("codex didn't return a thread id.")
        }
        threadID = id
        applyEarlyThreadTurns(for: id)
        threadIsNew = true
        addedFolders = options.addedFolders
        let object = answer?.object ?? [:]
        sessionCwd = (object["cwd"] as? String) ?? folder?.path
        await adoptThread(object, options: options)
        await refreshCommands(reload: false)
        return id
    }

    /// What a chat says when Codex didn't take them (it says each once).
    public nonisolated static let kitNotices = [
        "This version of Codex can't load the project's skills. Update Codex to use them here.",
        "Codex didn't take the project's skills this time. This chat goes on without them.",
        "Aere couldn't read Codex's settings this time, so this chat goes on without the project's instructions.",
        "Aere couldn't read Codex's settings this time, so what you turned off in this project is on in this chat.",
    ]

    /// (Project skills, 2026-12-22) The project's own skills, beside the ones Codex finds by itself. It holds for this
    /// app-server only, which runs this one chat; nothing is written to the person's Codex settings. An older Codex that
    /// doesn't know the call goes on without them.
    private func addSkills(_ folder: URL?) async {
        guard let folder else { return }
        do {
            _ = try await call("skills/extraRoots/set", ["extraRoots": [folder.path]], timeout: Self.requestTimeout)
        } catch {
            guard !closed else { return }
            // Unknown to an older one ("Method not found", or "unknown variant" when it reads the call as one of its own).
            let answer = error as? AgentRPCError
            let isUnknown = answer.map { $0.code == -32601 || $0.message.contains("unknown variant") } ?? false
            continuation.yield(.notice(isUnknown ? Self.kitNotices[0] : Self.kitNotices[1]))
        }
    }

    /// What `thread/start` and `thread/resume` both carry: Aere's MCP server and the project's in the per-thread config, and the model
    /// only when the person picked one.
    private nonisolated static func threadParams(_ options: AgentChatSessionOptions) -> [String: Any] {
        var servers: [String: Any] = [:]
        for server in options.allServers {
            servers[server.name] = ["command": server.command, "args": server.arguments, "env": server.environment] as [String: Any]
        }
        var params: [String: Any] = ["config": ["mcp_servers": servers]]
        if let model = options.model, !model.isEmpty { params["model"] = model }
        return params
    }

    /// Aere's role note, the project's own instructions and the servers this project goes without. All of them need the
    /// person's own settings, read once for the folder (`config/read`):
    ///
    /// - (2026-12-17, Sanskar's pick: Codex project chats only) A thread's `developerInstructions` replace the person's own
    ///   `developer_instructions` from config.toml, so Aere's role note goes first and theirs last, word for word. Probed:
    ///   Codex 0.178 delegated 0/21 with the role in Aere's MCP notes only (it shows them cut off inside a tool namespace and
    ///   doesn't act on them), 3/3 with this note.
    /// - (2026-12-22, Sanskar's pick "Build all three") Between them, word for word, what the person wrote for the project.
    /// - Only a server the settings name can be turned off for the thread: Codex refuses the whole thread for any other. A plugin,
    ///   too, only when it is there (2026-12-29); a skill goes by its file, an app by its ID.
    ///
    /// When the settings can't be read nothing is sent: the person's own instructions are never dropped for it.
    private func addKit(_ options: AgentChatSessionOptions, to params: inout [String: Any]) async {
        let project = options.projectInstructions.flatMap { $0.isEmpty ? nil : $0 }
        guard options.roleNote != nil || project != nil || !options.leftOut.isEmpty else { return }
        guard let answer = try? await call("config/read", params["cwd"].map { ["cwd": $0] } ?? [:], timeout: Self.requestTimeout),
              let config = answer.object?["config"] as? [String: Any] else {
            guard !closed else { return }
            if options.roleNote != nil { continuation.yield(.forgotWhatItWasTold(hasInstructions: false)) }
            if project != nil { continuation.yield(.notice(Self.kitNotices[2])) }
            if !options.leftOut.isEmpty { continuation.yield(.notice(Self.kitNotices[3])) }
            return
        }
        let own = ((config["developer_instructions"] ?? config["developerInstructions"]) as? String)
            .flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 }
        let words = [options.roleNote, project].compactMap { $0 }
        if !words.isEmpty { params["developerInstructions"] = (words + [own].compactMap { $0 }).joined(separator: "\n\n") }
        let known = (config["mcp_servers"] ?? config["mcpServers"]) as? [String: Any] ?? [:]
        let leftOut = options.leftOut, plugins = config["plugins"] as? [String: Any] ?? [:]
        guard !leftOut.isEmpty, var settings = params["config"] as? [String: Any], var servers = settings["mcp_servers"] as? [String: Any] else { return }
        for name in leftOut.servers where known[name] != nil && servers[name] == nil { servers[name] = ["enabled": false] }
        settings["mcp_servers"] = servers
        func off(_ names: [String]) -> [String: Any] { Dictionary(names.map { ($0, ["enabled": false]) }, uniquingKeysWith: { first, _ in first }) }
        let hidden = leftOut.plugins.filter { plugins[$0] != nil }
        if !hidden.isEmpty { settings["plugins"] = off(hidden) }
        if !leftOut.apps.isEmpty { settings["apps"] = off(leftOut.apps) }
        if !leftOut.skills.isEmpty {
            // (A list in the thread's config takes the place of the person's own, so theirs goes along: what is off stays off.)
            let own = (config["skills"] as? [String: Any])?["config"] as? [[String: Any]] ?? []
            settings["skills"] = ["config": own.filter { !leftOut.skills.contains($0["path"] as? String ?? "") }
                + leftOut.skills.map { ["path": $0, "enabled": false] }]
        }
        params["config"] = settings
    }

    // MARK: Session history

    public func listSessions(cursor: String?) async throws -> AgentChatSessionPage {
        guard started, !closed else { throw AgentChatError.notReady("The agent hasn't started yet.") }
        // No folder filter: every thread Codex lists, newest activity first.
        var params: [String: Any] = ["limit": Self.listPageSize, "sortKey": "updated_at"]
        if let cursor, !cursor.isEmpty { params["cursor"] = cursor }
        let answer: AgentJSON?
        do {
            answer = try await call("thread/list", params, timeout: Self.requestTimeout)
        } catch let error as AgentRPCError {
            throw error.chatError
        }
        let object = answer?.object ?? [:]
        let list = (object["data"] as? [[String: Any]]) ?? []
        let sessions = list.prefix(AgentChatSessionParsing.maxSessionsPerPage).compactMap { thread -> AgentChatSessionSummary? in
            // The thread's own name, else its preview (usually the first message).
            let name = (thread["name"] as? String).flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 }
            let title = name ?? (thread["preview"] as? String)
            var summary = AgentChatSessionParsing.summary(id: thread["id"], title: title, cwd: thread["cwd"],
                                                          updatedAt: thread["updatedAt"])
            summary?.titleIsMessage = name == nil
            return summary
        }
        return AgentChatSessionPage(sessions: sessions, nextCursor: AgentChatSessionParsing.cursor(object["nextCursor"], after: sessions))
    }

    /// (2026-12-16) `thread/delete` {threadId}: removes the thread's rollout files and metadata. A thread Codex no longer
    /// has is answered with -32600 "no rollout found for thread id …", which `AgentPaneChat.isMissingSession` takes as
    /// already deleted.
    public func deleteSession(_ id: String) async throws {
        guard started, !closed else { throw AgentChatError.notReady("The agent hasn't started yet.") }
        guard !id.isEmpty else { throw AgentChatError.protocolError("No thread to delete.") }
        do {
            _ = try await call("thread/delete", ["threadId": id], timeout: Self.requestTimeout)
        } catch let error as AgentRPCError {
            // An app-server from before thread/delete: "Method not found", or (review) its request decoder's
            // -32600 "Invalid request: unknown variant `thread/delete`".
            if error.code == -32601 || (error.code == -32600 && error.message.lowercased().contains("unknown variant")) {
                throw AgentChatError.protocolError("This agent can't delete its sessions.")
            }
            throw error.chatError
        }
    }

    public nonisolated static let listPageSize = 50
    /// Items of a resumed thread turned into events, at most (the newest are kept).
    public nonisolated static let maxReplayItems = 2_000

    public func loadSession(_ id: String, cwd: String?, options: AgentChatSessionOptions) async throws -> String {
        guard started, !closed else { throw AgentChatError.notReady("The agent hasn't started yet.") }
        guard threadID == nil else { throw AgentChatError.protocolError("This chat already has a thread.") }
        guard !id.isEmpty else { throw AgentChatError.protocolError("No thread to resume.") }
        var params = Self.threadParams(options)
        params["threadId"] = id
        let folder = AgentChatResumeFolder.resolve(cwd, fallback: options.projectFolder ?? launch.workingDirectory)
        if let folder { params["cwd"] = folder.path }
        await addKit(options, to: &params)
        await addSkills(options.skillsFolder)
        // Those were waits: check again that nothing closed or took this chat meanwhile.
        guard !closed else { throw AgentChatError.notReady("The agent hasn't started yet.") }
        guard threadID == nil else { throw AgentChatError.protocolError("This chat already has a thread.") }
        // Notifications for the thread (an unfinished item's `item/started`) may come before the answer.
        threadID = id
        let answer: AgentJSON?
        do {
            do {
                answer = try await call("thread/resume", params, timeout: Self.requestTimeout)
            } catch let error as AgentRPCError where error.message.contains("permission profile") {
                // The profile it was in has another name now, or none: it opens in the one the config names (what that keeps out stays out,
                // whatever mode comes next), or in Codex's most careful one.
                let usual = await readConfig(params["cwd"] as? String)?["default_permissions"] as? String
                params["permissions"] = usual ?? ":read-only"
                do {
                    answer = try await call("thread/resume", params, timeout: Self.requestTimeout)
                } catch let error as AgentRPCError where usual != nil && error.message.contains("permission profile") {
                    params["permissions"] = ":read-only"
                    answer = try await call("thread/resume", params, timeout: Self.requestTimeout)
                }
            }
        } catch let error as AgentRPCError {
            threadID = nil
            if AgentChatText.looksSignedOut(error.message) { throw AgentChatError.notSignedIn(AgentChatText.line(error.message)) }
            throw error.chatError
        } catch {
            threadID = nil
            throw error
        }
        let object = answer?.object ?? [:]
        let thread = object["thread"] as? [String: Any]
        if let resumed = thread?["id"] as? String, !resumed.isEmpty {
            threadID = resumed
            applyEarlyThreadTurns(for: resumed)
        } else {
            earlyThreadTurns.removeAll()
        }
        sessionCwd = (object["cwd"] as? String) ?? (thread?["cwd"] as? String) ?? folder?.path
        addedFolders = options.addedFolders
        replay(thread?["turns"])
        await adoptThread(object, options: options)
        await refreshCommands(reload: false)
        continuation.yield(.historyLoaded)  // after the settings, so they're in when the chat says it's ready
        return threadID ?? id
    }

    public func sessionWorkingDirectory() async -> String? { sessionCwd }

    /// Codex takes them with a turn, and keeps them until another list comes.
    public func changeFolders(_ folders: [URL]) async throws -> AgentChatFolderChange {
        guard threadID != nil else { throw AgentChatError.notReady("The chat hasn't started yet.") }
        guard activeTurn == nil else { throw AgentChatError.notReady("It's still answering.") }
        (addedFolders, owesFolders) = (folders, true)
        return AgentChatFolderChange(options: configOptions)
    }

    private var addedPaths: [String] {
        var seen = Set([sessionCwd].compactMap { $0 })
        return addedFolders.map(\.standardizedFileURL.path).filter { seen.insert($0).inserted }
    }

    /// The folders of the chat, in `turn/start`: only when the person added some, or just took the last one out.
    private func folderParams() -> [String: Any] {
        guard let sessionCwd, owesFolders || !addedPaths.isEmpty else { return [:] }
        return ["runtimeWorkspaceRoots": [sessionCwd] + addedPaths]
    }

    /// A resumed thread's `turns[].items[]` as events: the person's messages (`userMessage`, its text parts joined) and
    /// the agent's (`agentMessage`); every other item is left out. Missing or odd fields are skipped.
    private func replay(_ rawTurns: Any?) {
        guard let turns = rawTurns as? [[String: Any]] else { return }
        let items = turns.flatMap { ($0["items"] as? [[String: Any]]) ?? [] }.suffix(Self.maxReplayItems)
        // (Play-test, #2354) Two of the agent's messages in a row are two paragraphs, not one run of words.
        var followsReply = false
        for item in items {
            switch item["type"] as? String {
            case "userMessage":
                followsReply = false
                let parts = ((item["content"] as? [[String: Any]]) ?? []).compactMap { part -> String? in
                    guard (part["type"] as? String) == "text", let text = part["text"] as? String, !text.isEmpty else { return nil }
                    return text
                }
                // (Codex's questions) An answer to them is a message in Codex's own form: shown as people read it.
                if !parts.isEmpty {
                    let text = parts.joined(separator: "\n\n")
                    continuation.yield(.userMessageChunk(AgentChatAsked.readable(text) ?? text))
                    // (Codex keeps nothing of an answer that was cut off: the next message follows right after.)
                    continuation.yield(.messageEnded)
                }
            case "agentMessage", "plan":  // (a plan made in Codex's Plan mode, in Terminal: its words are nowhere else)
                if let text = item["text"] as? String, !text.isEmpty {
                    continuation.yield(.messageChunk(followsReply ? "\n\n" + text : text))
                    followsReply = true
                }
            case "imageGeneration":
                if let media = AgentChatMedia.codexItem(item) { continuation.yield(.media(media)) }
            default:
                break
            }
        }
    }

    /// (Chat redesign) The model picker from a `thread/start` or `thread/resume` answer: codex's own list, the thread's
    /// model and effort as the current values.
    private func adoptThread(_ thread: [String: Any], options: AgentChatSessionOptions) async {
        chosenModel = (thread["model"] as? String) ?? options.model
        chosenEffort = thread["reasoningEffort"] as? String
        let rawTier = (thread["serviceTier"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        configServiceTier = rawTier
        chosenServiceTier = rawTier
        serviceTierPicked = false
        serviceTierSent = rawTier != nil && rawTier != Self.defaultServiceTierID
        serviceTierNeedsReset = false
        configApproval = thread["approvalPolicy"].flatMap { $0 is NSNull ? nil : $0 }
        configSandbox = thread["sandbox"]
        configReviewer = thread["approvalsReviewer"] as? String
        await readProfiles()
        let active = (thread["activePermissionProfile"] as? [String: Any])?["id"] as? String
        configProfile = profiles?.contains { $0.id == active } == true ? active : nil
        await readLimits(activeProfile: active)
        configPermission = preset(approval: thread["approvalPolicy"], sandbox: thread["sandbox"], reviewer: configReviewer)
        await loadModels()
        if let model = options.model, !model.isEmpty, models.contains(where: { $0.id == model }) { chosenModel = model }
        // (2026-12-12) The picker and the model each turn asks for must be the same one. Codex's own config (or its
        // built-in default) can name a model that isn't in `model/list`. Signed in with ChatGPT on OpenAI's models,
        // the list is exactly what the plan allows, so such a model fails ("The '…' model is not supported when using
        // Codex with a ChatGPT account") and the model Codex marks as this account's default is used instead. With an
        // API key or another provider (Ollama, Azure…) the list is only Codex's catalog: the configured model is kept
        // and shown as it is.
        modelProvider = (thread["modelProvider"] as? String)?.lowercased()
        if !models.isEmpty, !models.contains(where: { $0.id == chosenModel }) {
            let provider = modelProvider
            if let configured = chosenModel, !configured.isEmpty, !(signedInWithChatGPT && (provider == nil || provider == "openai")) {
                models.append(ModelEntry(id: configured, name: AgentChatText.line(configured), description: "From your Codex settings",
                                         efforts: [], defaultEffort: nil))
            } else {
                chosenModel = (accountDefaultModel.flatMap { id in models.first { $0.id == id } } ?? models[0]).id
            }
        }
        rebuildOptions()
        if !configOptions.isEmpty { continuation.yield(.configOptions(configOptions)) }
    }

    /// Who may answer Codex's requests, and what the person's own settings say about work in a folder.
    private func readLimits(activeProfile: String?) async {
        reviewers = []
        var policies: [Any]?
        if configReviewer != nil {
            let answer = try? await call("configRequirements/read", [:], timeout: Self.requestTimeout)?.object
            let required = answer?["requirements"] as? [String: Any]
            let allowed = required?["allowedApprovalsReviewers"] as? [String]
            policies = required?["allowedApprovalPolicies"] as? [Any]
            reviewers = [Self.person, Self.ownReviewer].filter { allowed?.contains($0) ?? true }
        }
        workspacePolicy = nil
        let config = await readConfig(sessionCwd)
        func said(_ key: String) -> Any? { config?[key].flatMap { $0 is NSNull ? nil : $0 } }
        let named = said("default_permissions") as? String
        closedBy = [configProfile, named].compactMap { $0 }.first { id in ownProfiles.contains { $0.id == id } }
        if threadIsNew {
            (profileApproval, profileReviewer) = (configApproval, configReviewer)
        } else {
            // (Where the config says nothing: as Codex starts a thread in this folder.)
            let policy = said("approval_policy") ?? (Self.isUntrusted(sessionCwd, in: said("projects") as? [String: Any]) ? "untrusted" : "on-request")
            let isAllowed = policies.map { all in (policy as? String).map { name in all.contains { $0 as? String == name } } ?? true } ?? true
            profileApproval = isAllowed ? policy : policies?.first
            let reviewer = said("approvals_reviewer") as? String ?? Self.person
            profileReviewer = reviewers.contains(reviewer) ? reviewer : reviewers.first
        }
        // (Codex leaves the table out as soon as the config names a profile.)
        if let own = said("sandbox_workspace_write") as? [String: Any], named == nil {
            workspacePolicy = Self.workspacePolicy(own)
        } else if threadIsNew, activeProfile?.hasPrefix(":") ?? true, let reported = Self.sandboxPolicy(configSandbox), reported["type"] as? String == PermissionPreset.folder,
                  reported["networkAccess"] != nil, !Self.isEverywhere(reported) {
            workspacePolicy = reported
        }
    }

    private func readConfig(_ folder: String?) async -> [String: Any]? {
        (try? await call("config/read", folder.map { ["cwd": $0] } ?? [:], timeout: Self.requestTimeout)?.object)?["config"] as? [String: Any]
    }

    /// Whether the person told Codex not to trust the folder, or one it is in.
    private nonisolated static func isUntrusted(_ folder: String?, in projects: [String: Any]?) -> Bool {
        guard let folder, let projects else { return false }
        let nearest = projects.keys.filter { folder == $0 || folder.hasPrefix($0.hasSuffix("/") ? $0 : $0 + "/") }.max { $0.count < $1.count }
        return nearest.flatMap { (projects[$0] as? [String: Any])?["trust_level"] as? String } == "untrusted"
    }

    /// Codex says Full access like that when something stays closed to it (a profile's `deny`): work in a folder, and the folder is the disk.
    private nonisolated static func isEverywhere(_ sandbox: Any?) -> Bool {
        ((sandbox as? [String: Any])?["writableRoots"] as? [String])?.contains("/") == true
    }

    /// `permissionProfile/list`, every page.
    private func readProfiles() async {
        var found: [(id: String, detail: String?)] = [], cursor: String?
        for page in 0..<10 {
            var params: [String: Any] = [:]
            if let sessionCwd { params["cwd"] = sessionCwd }
            if let cursor { params["cursor"] = cursor }
            guard let answer = try? await call("permissionProfile/list", params, timeout: Self.requestTimeout)?.object,
                  let data = answer["data"] as? [[String: Any]] else {
                if page == 0 { return }
                break
            }
            for item in data {
                guard let id = item["id"] as? String, !id.isEmpty, item["allowed"] as? Bool != false, !found.contains(where: { $0.id == id }) else { continue }
                found.append((id, (item["description"] as? String).map { AgentChatText.line($0) }))
            }
            guard let next = answer["nextCursor"] as? String, !next.isEmpty, next != cursor else { break }
            cursor = next
        }
        profiles = Array(found.prefix(AgentChatConfigParsing.maxChoices))
    }

    /// Codex's `[sandbox_workspace_write]` as a turn's `sandboxPolicy`: the same settings under the names a turn has for them
    /// (`network_access` → `networkAccess`), those Codex gets later too. Asking for its `:workspace` by name would leave them out.
    nonisolated static func workspacePolicy(_ config: [String: Any]) -> [String: Any] {
        var policy: [String: Any] = [:]
        for (key, value) in config where !(value is NSNull) { policy[camelCased(key, by: "_")] = value }
        policy["type"] = PermissionPreset.folder
        return policy
    }

    private nonisolated static func camelCased(_ name: String, by separator: Character) -> String {
        let parts = name.split(separator: separator)
        return (parts.first.map(String.init) ?? "") + parts.dropFirst().map { $0.prefix(1).uppercased() + $0.dropFirst() }.joined()
    }

    /// `model/list`, every page (Codex pages it), hidden models included so a hidden model the person's own Codex
    /// config names still shows as the current one; other hidden models stay out of the picker.
    private func loadModels() async {
        var raw: [[String: Any]] = []
        var cursor: String?
        for _ in 0..<10 {
            var params: [String: Any] = ["includeHidden": true]
            if let cursor { params["cursor"] = cursor }
            guard let answer = try? await call("model/list", params, timeout: Self.requestTimeout)?.object,
                  let page = answer["data"] as? [[String: Any]] else { break }
            raw += page
            guard let next = answer["nextCursor"] as? String, !next.isEmpty, next != cursor else { break }
            cursor = next
        }
        accountDefaultModel = nil
        var seen = Set<String>()
        models = raw.compactMap { item in
            guard let id = (item["model"] as? String) ?? (item["id"] as? String), !id.isEmpty,
                  (item["hidden"] as? Bool) != true || id == chosenModel, seen.insert(id).inserted else { return nil }
            // A hidden default isn't offered, so it can't be the fallback either (the first listed model is).
            if (item["isDefault"] as? Bool) == true, accountDefaultModel == nil { accountDefaultModel = id }
            let efforts: [(String, String)] = (item["supportedReasoningEfforts"] as? [[String: Any]] ?? []).compactMap {
                guard let effort = $0["reasoningEffort"] as? String else { return nil }
                return (effort, AgentChatText.line(($0["description"] as? String) ?? ""))
            }
            var seenTiers = Set<String>()
            let serviceTiers: [ServiceTierEntry] = (item["serviceTiers"] as? [[String: Any]] ?? []).compactMap {
                guard let tierID = $0["id"] as? String, !tierID.isEmpty, seenTiers.insert(tierID).inserted else { return nil }
                let tierName = AgentChatText.line(($0["name"] as? String) ?? tierID)
                let tierDetail = AgentChatText.line(($0["description"] as? String) ?? "")
                return ServiceTierEntry(id: tierID, name: tierName.isEmpty ? tierID : tierName, description: tierDetail)
            }
            let defaultTier = (item["defaultServiceTier"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            return ModelEntry(id: id, name: AgentChatText.line((item["displayName"] as? String) ?? id),
                              description: (item["description"] as? String).map { AgentChatText.line($0) }, efforts: efforts,
                              defaultEffort: item["defaultReasoningEffort"] as? String,
                              serviceTiers: serviceTiers, defaultServiceTier: defaultTier)
        }
        models = Array(models.prefix(AgentChatConfigParsing.maxChoices))
        if chosenModel == nil { chosenModel = accountDefaultModel }
    }

    /// A `sandboxPolicy` for `turn/start` from what `thread/start` reported: the policy object as is, or a mode string
    /// (`read-only`, `workspace-write`, `danger-full-access`) turned into `{type: readOnly…}`.
    nonisolated static func sandboxPolicy(_ reported: Any?) -> [String: Any]? {
        if let object = reported as? [String: Any], object["type"] is String { return object }
        guard let mode = reported as? String, !mode.isEmpty else { return nil }
        return ["type": camelCased(mode, by: "-")]
    }

    /// The preset matching what Codex reports (`approvalPolicy` string, `sandbox` policy object or mode string, `approvalsReviewer`).
    private func preset(approval: Any?, sandbox: Any?, reviewer: String?) -> String {
        let mode = ((sandbox as? [String: Any])?["type"] as? String) ?? (sandbox as? String)
        let normalized = Self.isEverywhere(sandbox) ? "dangerfullaccess" : mode.map { $0.replacingOccurrences(of: "-", with: "").lowercased() }
        // A profile of the person's may allow more than what Codex calls its kind (`readOnly`, and yet the network): it is none of the presets.
        if let configProfile, ownProfiles.contains(where: { $0.id == configProfile }) {
            return AgentModeLook.ownProfile + configProfile
        }
        return offeredPresets.first { preset in
            // Nobody is asked in a mode that never asks, and an older Codex names no reviewer: any will do then.
            preset.approval == approval as? String && preset.sandbox.lowercased() == normalized
                && (reviewer == nil || preset.approval == "never" || (reviewer == Self.person) == (preset.reviewer == Self.person))
        }?.value ?? Self.ownPermissionsID
    }

    private func permissionOption() -> AgentChatConfigOption {
        var choices: [AgentChatConfigOption.Choice] = offeredPresets.map { .init(value: $0.value, name: $0.name, description: $0.detail) }
        // (Codex's own are ":read-only"; one it gets later reads without the colon.)
        choices += ownProfiles.map { .init(value: AgentModeLook.ownProfile + $0.id, name: AgentChatText.line($0.id.hasPrefix(":") ? String($0.id.dropFirst()) : $0.id), description: $0.detail) }
        let fromConfig = configPermission ?? Self.ownPermissionsID
        if fromConfig == Self.ownPermissionsID {
            let reads = Self.sandboxPolicy(configSandbox)?["type"] as? String == "readOnly"
            choices.insert(.init(value: Self.ownPermissionsID, name: "Your Codex config",
                                 description: reads ? Self.ownReadOnlyDetail : "However your Codex settings say"), at: 0)
        }
        return AgentChatConfigOption(id: Self.permissionOptionID, name: "Permissions", category: "mode",
                                     currentValue: chosenPermission ?? fromConfig, choices: choices)
    }

    /// Somebody signed in or out while the chat was open.
    private func readAccountAgain() async {
        guard let account = try? await call("account/read", [:], timeout: Self.requestTimeout)?.object, !configOptions.isEmpty else { return }
        pay = AgentPay.codex(account)
        let before = configOptions
        rebuildOptions()
        if configOptions != before { continuation.yield(.configOptions(configOptions)) }
    }

    private func rebuildOptions() {
        // (Another provider than OpenAI is paid in its own way, which Codex doesn't say.)
        let pay = [nil, "openai"].contains(modelProvider) ? pay : nil
        guard !models.isEmpty else { configOptions = [permissionOption()]; return }
        let current = models.first { $0.id == chosenModel } ?? models[0]
        var list = [AgentChatConfigOption(id: Self.modelOptionID, name: "Model", category: "model", currentValue: current.id,
                                          choices: models.map { entry in
                                              .init(value: entry.id, name: entry.name, description: entry.description, pay: pay,
                                                    supportedEfforts: entry.efforts.map {
                                                        AgentModelEffort(value: $0.0, name: $0.0.capitalized, description: $0.1.isEmpty ? nil : $0.1)
                                                    },
                                                    defaultEffort: entry.defaultEffort)
                                          })]
        if !current.efforts.isEmpty {
            if chosenEffort == nil || !current.efforts.contains(where: { $0.0 == chosenEffort }) {
                chosenEffort = current.defaultEffort ?? current.efforts[0].0
            }
            list.append(AgentChatConfigOption(id: Self.effortOptionID, name: "Reasoning", category: "thought_level",
                                              currentValue: chosenEffort ?? current.efforts[0].0,
                                              choices: current.efforts.map { .init(value: $0.0, name: $0.0.capitalized, description: $0.1) }))
        }
        if !current.serviceTiers.isEmpty {
            var choices = current.serviceTiers.map {
                AgentChatConfigOption.Choice(value: $0.id, name: $0.name, description: $0.description.isEmpty ? nil : $0.description)
            }
            // Live Codex `model/list` lists only non-standard tiers (e.g. "priority" / "Fast"); Standard is represented by nil / "default".
            if !choices.contains(where: { $0.value == Self.defaultServiceTierID }) {
                choices.insert(.init(value: Self.defaultServiceTierID, name: "Standard", description: nil), at: 0)
            }
            let shownTier: String
            if let chosenServiceTier, choices.contains(where: { $0.value == chosenServiceTier }) {
                shownTier = chosenServiceTier
            } else if let defaultTier = current.defaultServiceTier, choices.contains(where: { $0.value == defaultTier }) {
                shownTier = defaultTier
            } else {
                shownTier = Self.defaultServiceTierID
            }
            list.append(AgentChatConfigOption(id: Self.serviceTierOptionID, name: "Speed", category: "model_config",
                                              currentValue: shownTier, choices: choices))
        }
        list.append(permissionOption())
        configOptions = list
    }

    public func setConfigOption(_ id: String, value: String) async throws -> [AgentChatConfigOption] {
        guard threadID != nil else { throw AgentChatError.notReady("The chat hasn't started yet.") }
        switch id {
        case Self.modelOptionID:
            guard let model = models.first(where: { $0.id == value }) else { throw AgentChatError.protocolError("\(value) isn't a Codex model here.") }
            chosenModel = value
            let tierUnsupported = chosenServiceTier.map { tier in
                tier != Self.defaultServiceTierID && !model.serviceTiers.contains(where: { $0.id == tier })
            } ?? false
            if tierUnsupported || (model.serviceTiers.isEmpty && (serviceTierSent || (chosenServiceTier != nil && chosenServiceTier != Self.defaultServiceTierID))) {
                self.chosenServiceTier = nil
                serviceTierPicked = false
                if serviceTierSent { serviceTierNeedsReset = true }
            }
        case Self.effortOptionID:
            guard let model = models.first(where: { $0.id == chosenModel }) ?? models.first,
                  model.efforts.contains(where: { $0.0 == value }) else {
                throw AgentChatError.protocolError("\(value) isn't a reasoning level of this model.")
            }
            chosenEffort = value
        case Self.serviceTierOptionID:
            guard let model = models.first(where: { $0.id == chosenModel }) ?? models.first, !model.serviceTiers.isEmpty,
                  value == Self.defaultServiceTierID || model.serviceTiers.contains(where: { $0.id == value }) else {
                throw AgentChatError.protocolError("\(value) isn't a speed tier of this model.")
            }
            chosenServiceTier = value
            serviceTierPicked = true
            serviceTierNeedsReset = false
        case Self.permissionOptionID:
            if value == Self.ownPermissionsID {
                guard configPermission == Self.ownPermissionsID || configPermission == nil else {
                    throw AgentChatError.protocolError("\(value) isn't a Codex permission setting.")
                }
                chosenPermission = nil
            } else {
                guard offeredPresets.contains(where: { $0.value == value }) || ownProfile(value) != nil else {
                    throw AgentChatError.protocolError("\(value) isn't a Codex permission setting.")
                }
                chosenPermission = value
            }
        default:
            throw AgentChatError.protocolError("Codex has no setting called \(id).")
        }
        rebuildOptions()
        continuation.yield(.configOptions(configOptions))
        return configOptions
    }

    /// `prompt` yields `.turnEnded` right before it returns.
    public nonisolated var sendsTurnEnded: Bool { true }

    public func prompt(_ content: [AgentChatContent]) async throws -> AgentChatStopReason {
        guard let threadID else { throw AgentChatError.notReady("The chat hasn't started yet.") }
        guard activeTurn == nil else { throw AgentChatError.notReady("It's still answering. Wait for it to finish, or press Stop.") }
        let turn = Turn()
        activeTurn = turn
        steersWaiting = []
        defer {
            activeTurn = nil
            if turn.finished == nil { forgetCommands() }  // (it never got going, or was given up)
        }
        var input = Self.input(content)
        // (PR 2, agent commands) "/name …" typed as the message: one of Codex's built-ins, or a skill ("$name …" with the
        // skill item, as its terminal sends it). Only what was typed counts: a picked selection, a file's text or a
        // forwarded note that comes with it is never read as the command's words. Anything else goes as typed.
        if case .text(let typed)? = content.first, let slash = Self.slash(typed) {
            let rest = Array(content.dropFirst())
            let restInput = rest.isEmpty ? [] : Self.input(rest)
            let along = (restInput.first?["text"] as? String) ?? ""
            let images = Array(restInput.dropFirst())
            if Self.builtinCommands.contains(where: { $0.name == slash.name }) {
                // (Review) Codex's own commands have no place for files, pictures or other text: refused, not dropped.
                // (Aere's pane keeps them in the box before they get here; this is for every other caller.)
                guard along.isEmpty, images.isEmpty else {
                    throw AgentChatError.agentError("Codex's /\(slash.name) takes only typed words: send the files or other text in a message of their own.")
                }
                return try await runBuiltin(slash.name, slash.rest, threadID: threadID, turn: turn)
            }
            if let skill = skills.first(where: { $0.name == slash.name }) {
                let asked = "$" + skill.name + (slash.rest.isEmpty ? "" : " " + slash.rest) + (along.isEmpty ? "" : "\n\n" + along)
                input = [["type": "text", "text": asked, "text_elements": [] as [Any]],
                         ["type": "skill", "name": skill.name, "path": skill.path]] + images
            }
        }
        var params: [String: Any] = [
            "threadId": threadID,
            "input": input,
        ]
        if let chosenModel, !models.isEmpty { params["model"] = chosenModel }
        if let chosenEffort, !models.isEmpty { params["effort"] = chosenEffort }
        if serviceTierPicked, let chosenServiceTier, !models.isEmpty {
            params["serviceTier"] = chosenServiceTier
            serviceTierSent = chosenServiceTier != Self.defaultServiceTierID
            serviceTierNeedsReset = false
        } else if serviceTierNeedsReset {
            params["serviceTier"] = Self.defaultServiceTierID
            serviceTierSent = false
            serviceTierNeedsReset = false
        }
        try await closeAgain(threadID)
        params.merge(try permissionParams()) { _, new in new }
        params.merge(folderParams()) { _, new in new }
        let owed = owesFolders
        owesFolders = false
        do {
            return try await awaitTurn(turn, threadID: threadID, starting: "turn/start", params)
        } catch {
            // (It may not have come to it: said once more, it changes nothing.)
            if owed { owesFolders = true }
            throw error
        }
    }

    /// The picked mode, as a turn takes it. Only when the person picked one; otherwise Codex keeps its own config.
    private func permissionParams() throws -> [String: Any] {
        var params: [String: Any] = [:]
        // (Also when it was picked while the thread was being closed again.)
        defer { if (params["sandboxPolicy"] as? [String: Any])?["type"] as? String == Self.everything { fullAccessSent = true } }
        if let chosenPermission, let preset = offeredPresets.first(where: { $0.value == chosenPermission }) {
            params["approvalPolicy"] = preset.approval
            params["sandboxPolicy"] = withAddedFolders(preset.sandbox == PermissionPreset.folder ? workspacePolicy ?? Self.workspacePolicy([:]) : ["type": preset.sandbox])
            if let reviewer = reviewers.contains(preset.reviewer) ? preset.reviewer : reviewers.first { params["approvalsReviewer"] = reviewer }
            presetSent = true
        } else if let chosenPermission, let profile = ownProfile(chosenPermission) {
            // It says what Codex may reach. Who is asked is as in the person's config, whatever mode came before.
            params["permissions"] = profile
            if let profileApproval { params["approvalPolicy"] = profileApproval }
            if let profileReviewer { params["approvalsReviewer"] = profileReviewer }
            presetSent = true
        } else if chosenPermission != nil {
            throw AgentChatError.agentError("The mode picked for this chat is no longer in your Codex settings. Pick another one.")
        } else if presetSent, let configApproval, let policy = Self.sandboxPolicy(configSandbox) {
            // Back to the person's own config after a preset: send what the thread started with.
            params["approvalPolicy"] = configApproval
            if let configProfile { params["permissions"] = configProfile } else { params["sandboxPolicy"] = withAddedFolders(policy) }
            if let configReviewer { params["approvalsReviewer"] = configReviewer }
        }
        return params
    }

    /// A mode in which Codex works in its folders says itself which those are: the ones the person added too.
    private func withAddedFolders(_ policy: [String: Any]) -> [String: Any] {
        guard !addedPaths.isEmpty, policy["type"] as? String == PermissionPreset.folder else { return policy }
        var policy = policy
        let own = policy["writableRoots"] as? [String] ?? []
        policy["writableRoots"] = own + addedPaths.filter { !own.contains($0) }
        return policy
    }

    /// After Full access, before a policy that is less: what the person's profile keeps out is closed again.
    private func closeAgain(_ threadID: String) async throws {
        if chosenPermission.map({ value in Self.presets.contains { $0.value == value && $0.sandbox == Self.everything } }) == true { return }
        guard fullAccessSent else { return }
        if let closedBy {
            do {
                do { try await putIn(closedBy) } catch let error as AgentRPCError where Self.isUnknownProfile(error) {
                    // The person gave it another name since, or took it out. (One that is still named, or can't be read, holds the message up.)
                    guard let config = await readConfig(sessionCwd) else { throw error }
                    let named = (config["default_permissions"] as? String).flatMap { $0.hasPrefix(":") ? nil : $0 }
                    guard named != closedBy else { throw error }
                    if let named { try await putIn(named) }
                    // (One that was there before is another one, not the same under a new name: a pick of the old one is then a pick of none.)
                    let isNew = !ownProfiles.contains { $0.id == named }
                    await readProfiles()
                    let was = AgentModeLook.ownProfile + closedBy, now = named.map { AgentModeLook.ownProfile + $0 }
                    if configProfile == closedBy { configProfile = named }
                    if configPermission == was { configPermission = now ?? Self.ownPermissionsID }
                    if chosenPermission == was, isNew, let now { chosenPermission = now }
                    self.closedBy = named
                    rebuildOptions()
                    continuation.yield(.configOptions(configOptions))
                }
            } catch let error as AgentRPCError { throw error.chatError }
        }
        fullAccessSent = false
        func putIn(_ profile: String) async throws {
            _ = try await call("thread/settings/update", ["threadId": threadID, "permissions": profile], timeout: Self.requestTimeout)
        }
    }

    /// Codex's words for a profile its settings don't have.
    private nonisolated static func isUnknownProfile(_ error: AgentRPCError) -> Bool {
        error.message.contains("undefined profile") || error.message.contains("default_permissions requires a")
    }

    /// A call that may carry a mode. Where the person's organization doesn't allow the network or the further folders of their settings,
    /// it goes without those, now and from then on; what the settings close beside stays.
    private func callInMode(_ method: String, _ params: [String: Any], timeout: TimeInterval?) async throws -> AgentJSON? {
        do {
            return try await call(method, params, timeout: timeout)
        } catch let error as AgentRPCError where error.message.contains("sandboxPolicy") {
            guard var policy = params["sandboxPolicy"] as? [String: Any], policy["type"] as? String == PermissionPreset.folder,
                  policy["networkAccess"] != nil || policy["writableRoots"] != nil else { throw error }
            policy["networkAccess"] = nil
            policy["writableRoots"] = nil
            workspacePolicy = policy
            return try await call(method, params.merging(["sandboxPolicy": policy]) { _, new in new }, timeout: timeout)
        }
    }

    /// A review, a compaction and a goal's own turns take no mode with them: the thread is put in it first.
    private func settleMode(_ threadID: String) async throws {
        try await closeAgain(threadID)
        let params = try permissionParams()
        guard !params.isEmpty else { return }
        do { _ = try await callInMode("thread/settings/update", params.merging(["threadId": threadID]) { _, new in new }, timeout: Self.requestTimeout) }
        catch let error as AgentRPCError {
            // An older Codex can't be told now: the next message tells it. Refused, it doesn't go on in the mode before, which may allow more.
            guard error.code == -32601 || error.message.contains("unknown variant") else { throw error.chatError }
        }
    }

    /// Starts a turn with `method` (`turn/start`, `review/start`, `thread/compact/start`) and waits for its end. A
    /// compaction's answer has no turn: its id comes with `turn/started`.
    private func awaitTurn(_ turn: Turn, threadID: String, starting method: String, _ params: [String: Any]) async throws -> AgentChatStopReason {
        turn.startsTurn = true
        // (Codex may take it into a turn of its own that runs: that one is counted from its start.)
        if ownTurnID == nil { beginCount() }
        turn.idComesWithStarted = method == "thread/compact/start"
        // (Second review) A review's leftovers never reach a later turn.
        reviewFallback = nil
        reviewSaid = false
        earlyCompletions = [:]
        defer {
            reviewFallback = nil
            reviewSaid = false
            earlyCompletions = [:]
        }
        let answer: AgentJSON?
        do {
            answer = try await callInMode(method, params, timeout: nil)
        } catch let error as AgentRPCError {
            if AgentChatText.looksSignedOut(error.message) { throw AgentChatError.notSignedIn(AgentChatText.line(error.message)) }
            throw error.chatError
        }
        if let id = (answer?.object?["turn"] as? [String: Any])?["id"] as? String {
            turn.id = id
            if turn.finished == nil, let early = earlyCompletions.removeValue(forKey: id) { turn.finished = early }
            // (Review) Sent while Codex's own goal turn ran, and Codex took it into that turn: it is ours now.
            if id == ownTurnID {
                ownTurnID = nil
                continuation.yield(.background(tasks: 0, inTurn: false))
            }
        }
        if turn.cancelRequested, turn.finished == nil, let turnID = turn.id {
            _ = try? await call("turn/interrupt", ["threadId": threadID, "turnId": turnID], timeout: Self.requestTimeout)
        }
        let outcome: (status: String, message: String?)
        if let done = turn.finished {
            outcome = done
        } else {
            outcome = await withCheckedContinuation { turn.waiter = $0 }
        }
        switch outcome.status {
        case "interrupted":
            continuation.yield(.turnEnded(.cancelled))
            return .cancelled
        case "failed":
            let message = AgentChatText.line(outcome.message ?? "The turn failed.")
            if AgentChatText.looksSignedOut(message) { throw AgentChatError.notSignedIn(message) }
            throw AgentChatError.agentError(message)
        default:
            // (Review) A review whose answer came only in `exitedReviewMode`: show that.
            if let fallback = reviewFallback, !reviewSaid { continuation.yield(.messageChunk(fallback)) }
            continuation.yield(.turnEnded(.endTurn))
            return .endTurn
        }
    }

    // MARK: Commands (PR 2)

    /// "/name rest" at the start of the message (the name: no spaces, no slash); nil for anything else.
    public nonisolated static func slash(_ text: String) -> (name: String, rest: String)? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("/") else { return nil }
        let word = trimmed.dropFirst().prefix { !$0.isWhitespace }
        guard !word.isEmpty, !word.contains("/") else { return nil }
        let rest = trimmed.dropFirst(1 + word.count).trimmingCharacters(in: .whitespacesAndNewlines)
        return (String(word), rest)
    }

    /// The thread's skills from `skills/list`, sent with the built-ins as the "/" menu.
    private func refreshCommands(reload: Bool) async {
        var params: [String: Any] = [:]
        if let sessionCwd { params["cwds"] = [sessionCwd] }
        if reload { params["forceReload"] = true }
        skillsGeneration += 1
        let generation = skillsGeneration
        let answer = try? await call("skills/list", params, timeout: Self.requestTimeout)?.object
        // A newer `skills/changed` asked again meanwhile: its answer wins, whichever comes back first.
        guard generation == skillsGeneration else { return }
        if let answer, let entries = answer["data"] as? [[String: Any]] {
            var found: [Skill] = []
            for entry in entries {
                for skill in (entry["skills"] as? [[String: Any]]) ?? [] {
                    guard (skill["enabled"] as? Bool) != false, let name = skill["name"] as? String, !name.isEmpty,
                          !name.contains(where: \.isWhitespace), let path = skill["path"] as? String,
                          !found.contains(where: { $0.name == name }) else { continue }
                    let short = (skill["interface"] as? [String: Any])?["shortDescription"] as? String
                    let text = short ?? (skill["shortDescription"] as? String) ?? (skill["description"] as? String) ?? ""
                    found.append(Skill(name: name, description: AgentChatText.line(text), path: path))
                }
            }
            skills = Array(found.prefix(500))
        }
        let builtins = Self.builtinCommands.map(\.name)
        continuation.yield(.commands(Self.builtinCommands + skills.filter { !builtins.contains($0.name) }
            .map { AgentChatCommand(name: $0.name, description: $0.description) }))
    }

    /// A built-in: a turn of Codex's own (`/compact`, `/review`) or an answer from Aere (`/mcp`, `/status`, `/goal`,
    /// `/fork`, `/skills`), shown as the agent's text.
    private func runBuiltin(_ name: String, _ rest: String, threadID: String, turn: Turn) async throws -> AgentChatStopReason {
        switch name {
        case "compact":
            try await settleMode(threadID)
            return try await awaitTurn(turn, threadID: threadID, starting: "thread/compact/start", ["threadId": threadID])
        case "review":
            try await settleMode(threadID)
            let target: [String: Any] = rest.isEmpty ? ["type": "uncommittedChanges"] : ["type": "custom", "instructions": rest]
            return try await awaitTurn(turn, threadID: threadID, starting: "review/start",
                                       ["threadId": threadID, "target": target, "delivery": "inline"])
        case "mcp":
            return answer(try await mcpText(rest, threadID: threadID))
        case "status":
            return answer(statusText())
        case "goal":
            return answer(try await goalText(rest, threadID: threadID))
        case "fork":
            let forked = try await request("thread/fork", ["threadId": threadID, "excludeTurns": true])
            guard let id = ((forked?["thread"] as? [String: Any])?["id"] as? String), !id.isEmpty else {
                throw AgentChatError.protocolError("Codex didn't fork the chat.")
            }
            // The copy opens in a chat of its own; the pane lets this process go first, since Codex opens a thread in
            // one process at a time.
            continuation.yield(.forkedSession(id))
            return answer("Copied this chat into a new one.")
        default:  // skills
            let lines = skills.map { "- **$\($0.name)**" + ($0.description.isEmpty ? "" : ": \($0.description)") }
            return answer(lines.isEmpty ? "No skills here." : "**Skills** (\(lines.count))\n\n" + lines.joined(separator: "\n"))
        }
    }

    /// An answer that isn't a turn of Codex's: the text, and the turn's end.
    private func answer(_ text: String) -> AgentChatStopReason {
        continuation.yield(.messageChunk(text))
        continuation.yield(.turnEnded(.endTurn))
        return .endTurn
    }

    private func request(_ method: String, _ params: [String: Any]) async throws -> [String: Any]? {
        do {
            return try await call(method, params, timeout: Self.requestTimeout)?.object
        } catch let error as AgentRPCError {
            throw error.chatError
        }
    }

    /// `/mcp`: each server, its state and tools; a server that needs a sign-in says how ("/mcp login <server>"), as in
    /// its terminal: listing starts no sign-in. "verbose" names the tools; "login <server>" gives that server's sign-in
    /// link (`mcpServer/oauth/login`, answered later by `mcpServer/oauthLogin/completed`).
    private func mcpText(_ rest: String, threadID: String) async throws -> String {
        let words = rest.split(separator: " ").map(String.init)
        if words.first == "login", words.count >= 2 {
            guard let link = try await mcpLogin(words[1], threadID: threadID) else { return "\(words[1]) has no sign-in." }
            return "[Sign in to \(words[1])](\(link))"
        }
        let verbose = words.first == "verbose"
        var servers: [[String: Any]] = []
        var cursor: String?
        for _ in 0..<5 {
            var params: [String: Any] = ["detail": "toolsAndAuthOnly", "threadId": threadID]
            if let cursor { params["cursor"] = cursor }
            let page = try await request("mcpServerStatus/list", params)
            servers += (page?["data"] as? [[String: Any]]) ?? []
            cursor = page?["nextCursor"] as? String
            if cursor == nil { break }
        }
        guard !servers.isEmpty else { return "No MCP servers." }
        var lines = ["**MCP servers** (\(servers.count))", ""]
        for server in servers.prefix(100) {
            let name = AgentChatText.line((server["name"] as? String) ?? "server")
            let tools = ((server["tools"] as? [String: Any]) ?? [:]).keys.sorted()
            let auth = server["authStatus"] as? String
            let state = server["runtimeStatus"] as? String
            var line = "- **\(name)**: " + Self.mcpState(state, auth: auth)
            if !tools.isEmpty { line += " · \(tools.count) tool\(tools.count == 1 ? "" : "s")" }
            if auth == "notLoggedIn" || state == "authenticationRequired" { line += " · `/mcp login \(name)`" }
            lines.append(line)
            if verbose, !tools.isEmpty { lines.append("  " + tools.prefix(200).joined(separator: ", ")) }
        }
        return lines.joined(separator: "\n")
    }

    private nonisolated static func mcpState(_ state: String?, auth: String?) -> String {
        if auth == "notLoggedIn" { return "needs sign-in" }
        switch state {
        case "connected": return "connected"
        case "starting", "notStarted": return "starting"
        case "authenticationRequired": return "needs sign-in"
        case "failed": return "failed"
        case "disabled": return "off"
        case "cancelled": return "stopped"
        default: return "ready"
        }
    }

    private func mcpLogin(_ name: String, threadID: String) async throws -> String? {
        let login = try await request("mcpServer/oauth/login", ["name": name, "threadId": threadID])
        guard let link = login?["authorizationUrl"] as? String, link.hasPrefix("https://") || link.hasPrefix("http://") else { return nil }
        mcpLogins[(login?["loginId"] as? String) ?? name] = name
        return link
    }

    /// `/status`: what Codex's own status shows, from what this client knows.
    private func statusText() -> String {
        var lines = ["**Status**", ""]
        if let model = models.first(where: { $0.id == chosenModel })?.name ?? chosenModel {
            lines.append("- Model: \(model)" + (chosenEffort.map { " (\($0) reasoning)" } ?? ""))
        }
        let permission = permissionOption().currentName
        lines.append("- Permissions: \(permission)")
        if let sessionCwd { lines.append("- Folder: \(sessionCwd)") }
        lines.append("- Account: " + (signedInWithChatGPT ? "ChatGPT" : "API key"))
        if let used = usage.contextUsed, let size = usage.contextSize, size > 0 {
            lines.append("- Context: \(used.formatted()) of \(size.formatted()) tokens (\(Int((Double(used) / Double(size) * 100).rounded()))%)")
        }
        for pool in usage.pools {
            for meter in pool.meters {
                guard let percent = meter.usedPercent else { continue }
                lines.append("- \(meter.label): \(Int(percent.rounded()))% used")
            }
        }
        if let threadID { lines.append("- Thread: \(threadID)") }
        return lines.joined(separator: "\n")
    }

    /// `/goal`: none = the goal now; "clear"; "pause" / "resume"; anything else sets it.
    private func goalText(_ rest: String, threadID: String) async throws -> String {
        switch rest.lowercased() {
        case "":
            let answer = try await request("thread/goal/get", ["threadId": threadID])
            guard let goal = answer?["goal"] as? [String: Any], let objective = goal["objective"] as? String else { return "No goal set." }
            let status = (goal["status"] as? String).map { " (\($0))" } ?? ""
            return "Goal\(status): \(objective)"
        case "clear":
            _ = try await request("thread/goal/clear", ["threadId": threadID])
            return "Goal cleared."
        case "pause", "resume":
            if rest.lowercased() == "resume" { try await settleMode(threadID) }
            _ = try await request("thread/goal/set", ["threadId": threadID, "status": rest.lowercased() == "pause" ? "paused" : "active"])
            return rest.lowercased() == "pause" ? "Goal paused." : "Goal resumed."
        default:
            try await settleMode(threadID)
            _ = try await request("thread/goal/set", ["threadId": threadID, "objective": rest, "status": "active"])
            return "Goal set: \(rest)"
        }
    }

    /// `turn/start` / `turn/steer` input: one text part (files that aren't pictures as text or a path) and the pictures.
    nonisolated static func input(_ content: [AgentChatContent]) -> [[String: Any]] {
        var images: [[String: Any]] = []
        let text = content.compactMap { item -> String? in
            switch item {
            case .text(let text): return text
            case .resource(let uri, let title, _, let body): return "[\(title)] (\(uri))\n\(body)"
            case .attachment(let file):
                if file.isImage {
                    images.append(["type": "localImage", "path": file.fileURL.path])
                    return nil
                }
                if let body = file.text { return "[\(file.name)] (\(file.fileURL.path))\n\(body)" }
                return file.textFallback
            }
        }.joined(separator: "\n\n")
        return [["type": "text", "text": text, "text_elements": [] as [Any]]] + images
    }

    /// (2026-12-17, queueing) `turn/steer` {threadId, expectedTurnId, input}: the message joins the running turn (Codex's
    /// Return while it works). Codex refuses a turn that can't be steered (a review, a compaction): the message then
    /// waits for the turn's end. The steer is read when its `userMessage` item comes (`.steerRead`).
    public func steer(_ content: [AgentChatContent]) async -> AgentChatSteerOutcome {
        guard let threadID, !closed else { return .refused(nil) }
        guard let turn = activeTurn, turn.finished == nil, !turn.cancelRequested else { return .noTurnRunning }
        // The turn's id comes with `turn/start`'s answer (a moment after it started).
        var waited = 0
        while turn.id == nil, turn.finished == nil, waited < 100 {
            try? await Task.sleep(nanoseconds: 20_000_000)
            waited += 1
        }
        guard let turnID = turn.id, turn.finished == nil, activeTurn === turn else { return .noTurnRunning }
        // (Review) Waited for by its words: its `userMessage` item may come before `turn/steer` answers, and the turn's
        // own input is a `userMessage` too.
        let input = Self.input(content)
        let words = input.first?["text"] as? String ?? ""
        // (Codex's questions) An answer to them isn't one of the person's queued messages: nobody waits to hear it was read.
        if AgentChatAsked.readable(words) == nil, words != AgentChatHeld.goAhead { steersWaiting.append(words) }
        do {
            _ = try await call("turn/steer", ["threadId": threadID, "expectedTurnId": turnID, "input": input],
                               timeout: Self.requestTimeout)
            return .joinedTurn
        } catch let error as AgentRPCError {
            if let index = steersWaiting.firstIndex(of: words) { steersWaiting.remove(at: index) }
            // The turn ended meanwhile (or another one runs): no turn to join.
            if activeTurn !== turn || turn.finished != nil { return .noTurnRunning }
            return .refused(AgentChatText.line(error.message))
        } catch {
            if let index = steersWaiting.firstIndex(of: words) { steersWaiting.remove(at: index) }
            return activeTurn !== turn || turn.finished != nil ? .noTurnRunning : .refused(nil)
        }
    }

    /// The words of steers sent and not yet seen as `userMessage` items in the turn.
    private var steersWaiting: [String] = []

    /// A `userMessage` item's text (codex `content: [{type: "text", text}]`).
    nonisolated static func userMessageText(_ item: [String: Any]) -> String? {
        guard let content = item["content"] as? [[String: Any]] else { return nil }
        return content.first { $0["type"] as? String == "text" }?["text"] as? String
    }

    public func respond(to requestID: String, with answer: AgentChatPermissionAnswer) async {
        if var asked = questionRuns.removeValue(forKey: requestID) {
            switch asked.run.take(answer) {
            case .ask: askNext(asked)
            case .finished: finishQuestions(asked, cancelled: false)
            case .cancelled: finishQuestions(asked, cancelled: true)
            }
            return
        }
        guard let waiting = permissions.removeValue(forKey: requestID) else { return }
        reply(waiting, answer)
    }

    public func allowHeld(_ approval: Data) async throws {
        guard var params = (try? JSONSerialization.jsonObject(with: approval)) as? [String: Any] else { return }
        // A helper's own chat may be over, and the message that follows goes to this one.
        if let threadID { params["threadId"] = threadID }
        _ = try await request("thread/approveGuardianDeniedAction", params)
    }

    static let tellTimeout: TimeInterval = 5
    public func tell(_ words: String) async throws {
        guard let threadID else { throw AgentChatError.notReady("Codex has no chat open yet.") }
        let item: [String: Any] = ["type": "message", "role": "developer", "content": [["type": "input_text", "text": words]]]
        do {
            // (The person's message waits for it.)
            _ = try await call("thread/inject_items", ["threadId": threadID, "items": [item]], timeout: Self.tellTimeout)
        } catch let error as AgentRPCError {
            throw error.chatError
        }
    }

    /// (Decision cards) The run's question as a card.
    private func askNext(_ asked: (id: AgentJSON, source: QuestionSource, form: String, run: AgentChatQuestionRun)) {
        let key = "q-\(askRun)-\(nextPermission)"
        nextPermission += 1
        questionRuns[key] = asked
        continuation.yield(.permissionRequest(.asking(asked.run.current, id: key, form: asked.form)))
    }

    private func finishQuestions(_ asked: (id: AgentJSON, source: QuestionSource, form: String, run: AgentChatQuestionRun), cancelled: Bool) {
        let answers = asked.run.answers
        switch asked.source {
        case .userInput(let ids):
            // Skipped or stopped questions are left out (an empty answer map tells codex nothing was picked).
            channel.reply(to: asked.id, result: AgentChatQuestionForms.codexResult(ids: ids, answers: cancelled ? [] : answers))
        case .form(let fields):
            channel.reply(to: asked.id, result: AgentChatQuestionForms.elicitationResult(fields, answers: answers, cancelled: cancelled))
        }
    }

    private func cancelQuestions() {
        for (_, asked) in questionRuns { finishQuestions(asked, cancelled: true) }
        questionRuns.removeAll()
    }

    private func reply(_ waiting: PendingPermission, _ answer: AgentChatPermissionAnswer) {
        switch waiting.kind {
        case .command, .fileChange:
            let decision: Any
            if case .selected(let optionID) = answer, let payload = waiting.decisions[optionID] {
                decision = payload
            } else {
                decision = "cancel"
            }
            channel.reply(to: waiting.id, result: ["decision": decision])
        case .elicitation:
            var choice = "cancel"
            if case .selected(let optionID) = answer, waiting.decisions[optionID] != nil { choice = optionID }
            channel.reply(to: waiting.id, result: ["action": choice])
        case .permissions:
            if case .selected(let optionID) = answer,
               let scope = waiting.decisions[optionID] as? String,
               scope == "turn" || scope == "session",
               let granted = waiting.grantedPermissions {
                channel.reply(to: waiting.id, result: ["permissions": granted, "scope": scope])
            } else {
                channel.reply(to: waiting.id, result: ["permissions": [String: Any](), "scope": "turn"])
            }
        }
    }

    public func cancel() async {
        for (key, waiting) in permissions {
            reply(waiting, .cancelled)
            permissions[key] = nil
        }
        cancelQuestions()
        activeTurn?.cancelRequested = true
        var turnIDs: [String] = []
        if let activeID = activeTurn?.id { turnIDs.append(activeID) }
        if let ownID = ownTurnID, ownID != activeTurn?.id { turnIDs.append(ownID) }
        guard let threadID, !turnIDs.isEmpty else { return }
        for turnID in turnIDs {
            _ = try? await call("turn/interrupt", ["threadId": threadID, "turnId": turnID], timeout: Self.requestTimeout)
        }
    }

    public func close() async {
        closed = true
        for (_, waiting) in permissions { reply(waiting, .cancelled) }
        permissions.removeAll()
        cancelQuestions()
        await channel.close()
        await consumer?.value
        if !exitedEmitted { finishEvents(status: nil) }
    }

    // MARK: Requests

    private func call(_ method: String, _ params: [String: Any], timeout: TimeInterval?) async throws -> AgentJSON? {
        do {
            return try await channel.request(method, params, timeout: timeout)
        } catch let error as AgentChatError where error == .closed {
            let tail = channel.process.stderrTail
            if AgentChatText.looksSignedOut(tail) {
                throw AgentChatError.notSignedIn(AgentChatText.line(tail.split(separator: "\n").last.map(String.init) ?? "Not signed in."))
            }
            throw error
        }
    }

    // MARK: Incoming

    private func handle(_ message: AgentRPCMessage) async {
        switch message {
        case .response(let id, let result, let error):
            channel.complete(id: id, result: result, error: error)
        case .notification(let method, let params):
            notification(method, params.object ?? [:])
        case .request(let id, let method, let params):
            serverRequest(id: id, method: method, params: params.object ?? [:])
        case .invalid(let reason):
            continuation.yield(.failed(AgentChatText.line(reason)))
        case .oversize:
            continuation.yield(.failed("The agent sent a line longer than 8 MiB; it was dropped."))
        case .exited(let status):
            channel.failAll(AgentChatError.closed)
            if let turn = activeTurn, turn.finished == nil {
                let done = (status: "failed", message: Optional("codex ended before the turn finished."))
                turn.finished = done
                turn.waiter?.resume(returning: done)
                turn.waiter = nil
            }
            permissions.removeAll()
            questionRuns.removeAll()
            earlyThreadTurns.removeAll()
            finishEvents(status: status)
        }
    }

    private func finishEvents(status: Int32?) {
        forgetCommands()
        guard !exitedEmitted else { return }
        exitedEmitted = true
        continuation.yield(.exited(status))
        continuation.finish()
    }

    /// (2026-12-29) Codex tells what the agent's helpers do too, each in a thread of its own. What they write and think is for the
    /// agent that sent them, not part of the answer. Only their steps are shown.
    private func isHelpersWords(_ method: String, _ params: [String: Any]) -> Bool {
        guard !isThisThread(params) else { return false }
        switch method {
        case "item/agentMessage/delta", "item/reasoning/textDelta", "item/reasoning/summaryTextDelta", "turn/plan/updated", "error": return true
        case "item/completed":
            guard let item = params["item"] as? [String: Any] else { return false }
            return ["agentMessage", "plan"].contains(item["type"] as? String) && AgentChatAsked(codexItem: item) == nil
        default: return false
        }
    }

    private func notification(_ method: String, _ params: [String: Any]) {
        if isHelpersWords(method, params) {
            // (It still works, when only a helper's turn is left.)
            if ownTurnID != nil { continuation.yield(.background(tasks: 0, inTurn: true)) }
            return
        }
        switch method {
        case "item/agentMessage/delta":
            if let delta = params["delta"] as? String, !delta.isEmpty {
                if let item = params["itemId"] as? String, streamedMessages.count < 10_000 { streamedMessages.insert(item) }
                reviewSaid = true
                continuation.yield(.messageChunk(delta))
            }
        case "turn/started":
            // (PR 2) A compaction's turn: its id only comes here. A review's inner turn names the review's as its root.
            guard let turn = params["turn"] as? [String: Any], let id = turn["id"] as? String else { return }
            let root = (turn["rootTurnId"] as? String) ?? id
            if root == id, isThisThread(params) { beginCount() }
            if let active = activeTurn, active.startsTurn {
                // A turn that names another as its root (a review's inner turn) is ours too; a goal's names none.
                if active.id == nil, active.idComesWithStarted || root != id {
                    active.id = root
                    // (Review) Stop came before the id did (a compaction's comes only here): interrupt it now.
                    if active.cancelRequested, active.finished == nil, let threadID {
                        Task { _ = try? await self.call("turn/interrupt", ["threadId": threadID, "turnId": root], timeout: Self.requestTimeout) }
                    }
                }
                if active.id == root { return }
            }
            if threadID == nil, let notificationThreadID = params["threadId"] as? String {
                if earlyThreadTurns.count < 64 {
                    earlyThreadTurns.append((started: true, threadID: notificationThreadID, turnID: id))
                }
                return
            }
            guard isThisThread(params) else { return }
            ownTurnID = id
            continuation.yield(.background(tasks: 0, inTurn: true))
        case "skills/changed":
            Task { await self.refreshCommands(reload: true) }
        case "mcpServer/oauthLogin/completed":
            let key = (params["loginId"] as? String) ?? (params["name"] as? String) ?? ""
            let name = mcpLogins.removeValue(forKey: key) ?? AgentChatText.line((params["name"] as? String) ?? "the server")
            if (params["success"] as? Bool) == true {
                continuation.yield(.notice("Signed in to \(name)."))
            } else {
                continuation.yield(.failed("Couldn't sign in to \(name)" + ((params["error"] as? String).map { ": " + AgentChatText.line($0) } ?? ".")))
            }
        case "item/reasoning/textDelta", "item/reasoning/summaryTextDelta":
            if let delta = params["delta"] as? String, !delta.isEmpty { continuation.yield(.thoughtChunk(delta)) }
        case "item/started":
            if let item = params["item"] as? [String: Any], let call = tool(from: item, finished: false, isByHelper: !isThisThread(params)) {
                commandStarted(item, thread: params["threadId"] as? String)
                continuation.yield(.toolCall(call))
            } else if let item = params["item"] as? [String: Any], item["type"] as? String == "userMessage", !steersWaiting.isEmpty,
                      let words = Self.userMessageText(item), let index = steersWaiting.firstIndex(of: words) {
                // (Queueing) A steered message became part of the turn.
                steersWaiting.remove(at: index)
                continuation.yield(.steerRead)
            }
        case "item/completed":
            guard let item = params["item"] as? [String: Any] else { return }
            if let id = item["id"] as? String, openCommands.removeValue(forKey: id) != nil, openCommands.isEmpty { forgetCommands() }
            if item["type"] as? String == "contextCompaction", isThisThread(params) { continuation.yield(.forgotWhatItWasTold(hasInstructions: true)) }
            if let call = tool(from: item, finished: true, isByHelper: !isThisThread(params)) {
                continuation.yield(.toolCallUpdate(call))
                if !call.isByHelper, item["type"] as? String == "imageGeneration", let media = AgentChatMedia.codexItem(item) { continuation.yield(.media(media)) }
            } else if let asked = AgentChatAsked(codexItem: item) {
                // Questions for the person that this turn doesn't wait for.
                streamedMessages.remove(asked.id)
                reviewSaid = true
                continuation.yield(.asked(asked))
            } else if (item["type"] as? String) == "agentMessage", let id = item["id"] as? String {
                // (PR 2) A message that came whole (a review's answer): no deltas went before it.
                if streamedMessages.remove(id) == nil, let text = item["text"] as? String, !text.isEmpty {
                    reviewSaid = true
                    continuation.yield(.messageChunk(text))
                }
                continuation.yield(.messageEnded)
            } else if (item["type"] as? String) == "plan", let text = item["text"] as? String, !text.isEmpty {
                // (Plan card) A chat left in Codex's Plan mode: the finished plan, whole. It comes before the end of the message
                // that has it, and its heading isn't the end of a sentence.
                reviewSaid = true
                continuation.yield(.messageEnded)
                continuation.yield(.messageChunk(text))
                continuation.yield(.messageEnded)
            }
        case "item/autoApprovalReview/completed":
            guard let held = AgentChatHeld(codexReview: params, steps: tools) else { return }
            if held.isWholeStep { tools[held.request.toolCall.id]?.permission = .refused }
            continuation.yield(.held(held))
        case "thread/tokenUsage/updated":
            modelWentOn(thread: params["threadId"] as? String)
            guard (params["threadId"] as? String) == threadID, let tokens = params["tokenUsage"] as? [String: Any] else { return }
            changeUsage { AgentChatUsageParsing.applyCodexTokenUsage(tokens, to: &$0) }
        case "thread/name/updated":
            guard (params["threadId"] as? String) == threadID, let title = AgentChatSessionParsing.title(params["threadName"]) else { return }
            continuation.yield(.title(title))
        case "account/updated":
            Task { [weak self] in await self?.readAccountAgain() }
        case "account/rateLimits/updated":
            guard let limits = params["rateLimits"] as? [String: Any] else { return }
            changeUsage { AgentChatUsageParsing.mergeCodexRateLimits(limits, into: &$0.pools) }
        case "turn/plan/updated":
            let entries: [AgentChatPlanEntry] = (params["plan"] as? [[String: Any]] ?? []).prefix(50).compactMap {
                guard let step = $0["step"] as? String else { return nil }
                let status: AgentChatPlanEntry.Status
                switch $0["status"] as? String {
                case "inProgress": status = .inProgress
                case "completed": status = .completed
                default: status = .pending
                }
                return AgentChatPlanEntry(content: String(step.prefix(500)), status: status)
            }
            continuation.yield(.plan(entries))
        case "error":
            let retry = (params["willRetry"] as? Bool) ?? false
            if !retry, let error = params["error"] as? [String: Any], let message = error["message"] as? String {
                continuation.yield(.failed(AgentChatText.line(message)))
            }
        case "turn/completed":
            guard let turn = params["turn"] as? [String: Any] else { return }
            let status = (turn["status"] as? String) ?? "completed"
            let message = (turn["error"] as? [String: Any])?["message"] as? String
            let done = (status: status, message: message)
            let completed = turn["id"] as? String
            if isThisThread(params), ((turn["rootTurnId"] as? String) ?? completed) == completed { countReply() }
            if isThisThread(params), let completed, let active = activeTurn, active.startsTurn, active.id == nil, active.finished == nil {
                if earlyCompletions.count >= 16 { earlyCompletions.removeAll() }
                earlyCompletions[completed] = done
            }
            if threadID == nil, let completed, let notificationThreadID = params["threadId"] as? String {
                if earlyThreadTurns.count < 64 {
                    earlyThreadTurns.append((started: false, threadID: notificationThreadID, turnID: completed))
                }
                return
            }
            if isThisThread(params), let own = ownTurnID, completed == own {
                ownTurnID = nil
                if activeTurn == nil { forgetCommands() }
                continuation.yield(.background(tasks: 0, inTurn: false))
                // (Review) Our prompt joined that turn (its answer named the same id): it ends with it.
                guard let active = activeTurn, active.startsTurn, active.id == own else { return }
            }
            // (2026-12-29) A helper's turn names ours as its root, too. Ours goes on when it ends. (A review's inner turn is in our thread.)
            guard isThisThread(params), let active = activeTurn, active.startsTurn else { return }
            if let id = active.id, let completed, id != completed, (turn["rootTurnId"] as? String) != id { return }
            forgetCommands()  // (the pane ends the turn's steps itself)
            active.finished = done
            active.waiter?.resume(returning: done)
            active.waiter = nil
        default:
            break
        }
    }

    // MARK: Usage (Inkwell)

    private func changeUsage(_ change: (inout AgentChatUsage) -> Void) {
        var next = usage
        change(&next)
        guard next != usage else { return }
        usage = next
        continuation.yield(.usage(next))
    }

    private func isThisThread(_ params: [String: Any]) -> Bool { (params["threadId"] as? String).map { $0 == threadID } ?? true }

    private func applyEarlyThreadTurns(for id: String) {
        let pending = earlyThreadTurns
        earlyThreadTurns.removeAll()
        for item in pending where item.threadID == id {
            if item.started {
                ownTurnID = item.turnID
                continuation.yield(.background(tasks: 0, inTurn: true))
            } else if ownTurnID == item.turnID {
                ownTurnID = nil
                if activeTurn == nil { forgetCommands() }
                continuation.yield(.background(tasks: 0, inTurn: false))
            }
        }
    }

    private func beginCount() { tokensBefore = usage.chatTotal ?? (threadIsNew ? AgentChatUsage.Tokens(total: 0) : nil) }

    /// A turn ended: its tokens are what the thread's total gained. One that used none (a command) leaves the last reply's.
    private func countReply() {
        let reply = tokensBefore.flatMap { usage.chatTotal?.gained(since: $0) }
        if let reply { changeUsage { $0.lastTurn = reply } }
        continuation.yield(.turnUsage(tokens: reply, models: []))
        tokensBefore = nil
        Task { [weak self] in await self?.askForDays() }
    }

    /// A ChatGPT account's tokens by day, at most every five minutes. An older Codex doesn't know the call: no days then.
    private func askForDays() async {
        guard signedInWithChatGPT, !closed, askedForDays.map({ Date().timeIntervalSince($0) >= 300 }) ?? true else { return }
        askedForDays = Date()
        guard let answer = try? await call("account/usage/read", [:], timeout: Self.requestTimeout)?.object else { return }
        let days = AgentChatUsageParsing.codexDays(answer)
        if !days.isEmpty { changeUsage { $0.days = days } }
    }

    /// The first read's buckets; a window Codex pushed while the read was on its way is newer and stays.
    private func adoptRateLimits(_ json: AgentJSON) {
        guard let object = json.object else { return }
        var pools = AgentChatUsageParsing.codexRateLimits(object)
        for pushed in usage.pools {
            guard let index = pools.firstIndex(where: { $0.id == pushed.id }) else { pools.append(pushed); continue }
            for meter in pushed.meters {
                if let at = pools[index].meters.firstIndex(where: { $0.id == meter.id }) { pools[index].meters[at] = meter } else { pools[index].meters.append(meter) }
            }
        }
        changeUsage { $0.pools = pools }
    }

    // MARK: Items → tool calls

    private func tool(from item: [String: Any], finished: Bool, isByHelper: Bool) -> AgentChatToolCall? {
        guard let type = item["type"] as? String, let id = item["id"] as? String else { return nil }
        var call = tools[id] ?? AgentChatToolCall(id: id, title: "", kind: type, status: .inProgress)
        if isByHelper { call.isByHelper = true }
        switch type {
        case "commandExecution":
            call.title = AgentChatText.line((item["command"] as? String) ?? "Run a command")
            call.kind = "execute"
            call.take(input: Self.commandInput(item))
            if let output = item["aggregatedOutput"] as? String { call.output = String(output.prefix(16 * 1024)) }
            call.status = Self.status(item["status"] as? String)
        case "fileChange":
            let paths = (item["changes"] as? [[String: Any]] ?? []).compactMap { $0["path"] as? String }
            call.title = paths.isEmpty ? "Change files" : "Change " + paths.prefix(3).map { ($0 as NSString).lastPathComponent }.joined(separator: ", ")
            call.kind = "edit"
            call.detail = paths.isEmpty ? nil : String(paths.joined(separator: "\n").prefix(4096))
            let changes = item["changes"] as? [[String: Any]] ?? []
            call.areChangesCut = changes.count > AgentChatToolCall.maxDiffs
                || changes.contains { (($0["diff"] as? String)?.count ?? 0) > AgentChatToolCall.maxDiffCharacters }
            // Where files go that are moved, too.
            let targets = changes.compactMap { ($0["kind"] as? [String: Any]).flatMap { ($0["move_path"] ?? $0["movePath"]) as? String } }
            call.goesFurther = paths.count < changes.count || paths.count + targets.count > 20
            call.paths = Array((paths + targets).prefix(20))
            call.diffs = changes.prefix(8).compactMap { change in
                guard let path = change["path"] as? String, let diff = change["diff"] as? String else { return nil }
                // A deleted file carries its old content, not a diff: show it as removed lines.
                let kind = ((change["kind"] as? [String: Any])?["type"] as? String) ?? (change["kind"] as? String)
                let body = String(diff.prefix(16 * 1024))
                if kind == "delete" { return AgentChatDiff(path: path, oldText: body, newText: "") }
                guard kind == "update" else { return AgentChatDiff(path: path, oldText: nil, newText: body) }
                // Where a moved file goes stands under it: "Moved to: …".
                return AgentChatDiff(path: path, oldText: nil, newText: body, isPatch: true)
            }
            call.status = Self.status(item["status"] as? String)
        case "mcpToolCall":
            let server = (item["server"] as? String) ?? "mcp"
            call.title = AgentChatText.line("\(server).\((item["tool"] as? String) ?? "tool")")
            call.kind = "mcp"
            call.detail = AgentChatText.compactJSON(item["arguments"], limit: 4096)
            call.status = Self.status(item["status"] as? String)
            if let result = item["result"] as? [String: Any] {
                let texts = (result["content"] as? [[String: Any]] ?? []).compactMap { ($0["type"] as? String) == "text" ? $0["text"] as? String : nil }
                if !texts.isEmpty { call.output = String(texts.joined(separator: "\n").prefix(16 * 1024)) }
                call.media = AgentChatMedia.blocks(result["content"] as? [Any] ?? [])
            } else if let error = item["error"] as? [String: Any], let message = error["message"] as? String {
                call.output = AgentChatText.line(message)
            }
        case "webSearch":
            call.title = AgentChatText.line("Search: " + ((item["query"] as? String) ?? ""))
            call.kind = "fetch"
            call.status = finished ? .completed : .inProgress
        case "enteredReviewMode":
            // (PR 2) A review's row, ended by `exitedReviewMode` (its answer comes as the agent's message).
            reviewToolID = id
            reviewSaid = false
            reviewFallback = nil
            call.title = AgentChatText.line("Review: " + ((item["review"] as? String) ?? "current changes"))
            call.kind = "think"
            call.status = .inProgress
            if tools[id] == nil { toolOrder.append(id) }
            tools[id] = call
            return finished ? nil : call
        case "exitedReviewMode":
            guard finished, let open = reviewToolID, var review = tools[open] else { return nil }
            reviewToolID = nil
            if let text = item["review"] as? String, !text.isEmpty { reviewFallback = text }
            review.status = .completed
            tools[open] = review
            return review
        case "contextCompaction":
            call.title = "Summarized the conversation"
            call.kind = "other"
            call.status = finished ? .completed : .inProgress
        case "dynamicToolCall":
            call.title = AgentChatText.line((item["tool"] as? String) ?? "Tool")
            call.kind = "other"
            call.detail = AgentChatText.compactJSON(item["arguments"], limit: 4096)
            call.media = AgentChatMedia.blocks(item["contentItems"] as? [Any] ?? [])
            call.status = Self.status(item["status"] as? String)
        case "imageGeneration":
            // (The picture itself goes into the answer: `.media`.)
            call.title = "Make a picture"
            call.detail = (item["revisedPrompt"] as? String).map { String($0.prefix(AgentChatToolCall.maxDetailCharacters)) }
            call.kind = "other"
            call.status = item["failure"] is [String: Any] ? .failed : finished ? .completed : .inProgress
        case "imageView":
            call.title = AgentChatText.line("Look at " + (((item["path"] as? String) ?? "a picture") as NSString).lastPathComponent)
            call.kind = "read"
            call.paths = (item["path"] as? String).map { [String($0.prefix(1024))] } ?? []
            call.media = AgentChatMedia.codexItem(item).map { [$0] } ?? []
            call.status = finished ? .completed : .inProgress
        default:
            return nil  // user / agent messages, reasoning, plans, … have their own events
        }
        if item["status"] as? String == "declined" { call.permission = .refused }
        // (`.pending` is a status this client doesn't know: the step is over all the same.)
        if finished, call.status == .inProgress || call.status == .pending { call.status = .completed }
        if tools[id] == nil {
            toolOrder.append(id)
            if toolOrder.count > Self.maxTrackedTools { tools[toolOrder.removeFirst()] = nil }
        }
        tools[id] = call
        return call
    }

    /// `command` and `cwd` of a command's item, or of the request to run it.
    private nonisolated static func commandInput(_ object: [String: Any]) -> [String: Any]? {
        let input = object.filter { ["command", "cwd"].contains($0.key) && !($0.value is NSNull) }
        return input["command"] == nil ? nil : input
    }

    private nonisolated static func status(_ text: String?) -> AgentChatToolStatus {
        switch text {
        case "completed": .completed
        case "failed", "declined": .failed
        case "inProgress": .inProgress
        default: .pending
        }
    }

    // MARK: Commands that never say they ended

    /// (2026-12-27) `item/completed` can come late or not at all for a command that is over: its step would spin until the
    /// turn ends. So Codex is asked which commands still run, and only a step whose command it no longer has is ended.
    private struct OpenCommand {
        /// Its thread: a helper agent's commands are in that agent's list only.
        let thread: String
        /// It was running for certain: one that waits for an answer, or for Codex's own review, isn't in the list either.
        var ran: Bool
        /// Looks in a row at a list without it. Its own end may be on its way at the first.
        var missing = 0
    }

    private func commandStarted(_ item: [String: Any], thread: String?) {
        guard item["type"] as? String == "commandExecution", let id = item["id"] as? String, let thread = thread ?? threadID,
              openCommands.count < Self.maxTrackedTools else { return }
        // A process of its own is named only once it was started.
        openCommands[id] = OpenCommand(thread: thread, ran: item["processId"] is String)
        lookAtCommands()
    }

    /// The token count comes when the model has the results of what it asked for: those commands ended or run in the background.
    private func modelWentOn(thread: String?) {
        let its = openCommands.filter { $0.value.thread == thread }.keys
        guard !its.isEmpty else { return }
        for id in its { openCommands[id]?.ran = true }
        lookAtCommands()
    }

    private func forgetCommands() {
        openCommands = [:]
        commandCheck?.cancel()
        commandCheck = nil
    }

    private func lookAtCommands() {
        // (One is due soon already: steps that follow each other quickly don't put it off.)
        if commandCheck != nil, commandLooks == 0 { return }
        commandCheck?.cancel()
        commandLooks = 0
        commandCheck = Task { [weak self] in
            while let delay = await self?.nextCommandLook {
                try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
                guard !Task.isCancelled, await self?.checkCommands() == true else { return }
            }
        }
    }

    private var nextCommandLook: TimeInterval? {
        openCommands.isEmpty ? nil : commandCheckDelays.dropFirst(commandLooks).first ?? commandCheckDelays.last
    }

    /// Ends the steps whose commands Codex no longer has. False when there is nothing more to look at.
    private func checkCommands() async -> Bool {
        let asked = openCommands.mapValues(\.thread)
        for thread in Set(asked.values) {
            let answer = await runningCommands(of: thread)
            guard !Task.isCancelled else { return false }
            let its = asked.filter { $0.value == thread }.keys
            switch answer {
            case .these(let running): settle(its, running: running)
            case .notNow: break
            // (An older Codex can't say, or the thread is gone: its next command asks again.)
            case .never: its.forEach { openCommands[$0] = nil }
            }
        }
        commandLooks += 1
        return !openCommands.isEmpty
    }

    private enum RunningCommands {
        case these(Set<String>), notNow, never
    }

    public func hasCommandsRunning() async -> Bool? {
        guard let threadID, case .these(let running) = await runningCommands(of: threadID) else { return nil }
        return !running.isEmpty
    }

    private func runningCommands(of thread: String) async -> RunningCommands {
        var running: Set<String> = [], cursor: String?
        for _ in 0..<20 {
            var params: [String: Any] = ["threadId": thread]
            params["cursor"] = cursor
            do {
                guard let list = try await call("thread/backgroundTerminals/list", params, timeout: Self.requestTimeout)?.object,
                      let data = list["data"] as? [[String: Any]] else { return .never }
                running.formUnion(data.compactMap { $0["itemId"] as? String })
                cursor = list["nextCursor"] as? String
                if cursor == nil { return .these(running) }
            } catch AgentChatError.timedOut {
                return .notNow
            } catch {
                return .never
            }
        }
        return .notNow  // (more than any list has)
    }

    private func settle(_ ids: some Sequence<String>, running: Set<String>) {
        let waiting = Set(permissions.values.map(\.item))
        for id in ids {
            guard var command = openCommands[id] else { continue }
            if running.contains(id) {
                command.ran = true
                command.missing = 0
            } else if command.ran, !waiting.contains(id) {
                command.missing += 1
            }
            openCommands[id] = command
            guard command.missing > 1, var call = tools[id] else { continue }
            openCommands[id] = nil
            call.status = .completed
            tools[id] = call
            continuation.yield(.toolCallUpdate(call))
        }
    }

    // MARK: Requests from codex

    private func serverRequest(id: AgentJSON, method: String, params: [String: Any]) {
        switch method {
        case "item/commandExecution/requestApproval":
            let itemID = (params["itemId"] as? String) ?? "command"
            var call = tools[itemID] ?? AgentChatToolCall(id: itemID, title: "", kind: "execute", status: .pending)
            if call.title.isEmpty { call.title = AgentChatText.line((params["command"] as? String) ?? "Run a command") }
            // What is asked for wins over what the step said before.
            if params["command"] is String { call.take(input: Self.commandInput(params)) }
            // Wider access, the network, or words typed into a running command: not the command alone.
            if ["additionalPermissions", "networkApprovalContext"].contains(where: { params[$0].map { !($0 is NSNull) } ?? false })
                || (params["kind"] as? String).map({ $0 != "command" }) ?? false { call.goesFurther = true }
            call.giveReason(params["reason"] as? String)
            let isHumanCommand = (params["kind"] as? String) == "humanCommand"
            let choices = Self.approvalChoices(from: params["availableDecisions"], allowAmendments: !isHumanCommand, isHumanCommand: isHumanCommand)
            ask(id: id, kind: .command, call: call, options: choices.options, decisions: choices.decisions)
        case "item/fileChange/requestApproval":
            let itemID = (params["itemId"] as? String) ?? "file"
            var call = tools[itemID] ?? AgentChatToolCall(id: itemID, title: "Change files", kind: "edit", status: .pending)
            // It asks for a whole folder, or didn't say what changes: no card shows that.
            if params["grantRoot"] is String || call.diffs.isEmpty { call.areChangesCut = true }
            if params["grantRoot"] is String { call.goesFurther = true }
            if let reason = params["reason"] as? String { (call.detail, call.detailIsReason) = (String(reason.prefix(4096)), true) }
            let choices = Self.approvalChoices(from: params["availableDecisions"], allowAmendments: false)
            ask(id: id, kind: .fileChange, call: call, options: choices.options, decisions: choices.decisions)
        case "mcpServer/elicitation/request":
            // The approval form (no fields) is a permission card; (Decision cards) a form with fields is asked question
            // by question; a URL is declined.
            let schema = params["requestedSchema"] as? [String: Any]
            let fields = (schema?["properties"] as? [String: Any]) ?? [:]
            guard (params["mode"] as? String) != "url" else {
                channel.reply(to: id, result: ["action": "decline"])
                return
            }
            if !fields.isEmpty {
                guard var form = AgentChatQuestionForms.fields(fromElicitation: params),
                      permissions.count + questionRuns.count < Self.maxPendingPermissions else {
                    channel.reply(to: id, result: ["action": "decline"])
                    return
                }
                // (Review R3-4 / SEC-B2) The server asks, not Codex: its cards say so.
                let server = String(AgentChatText.line((params["serverName"] as? String) ?? "").prefix(60))
                for index in form.indices { form[index].question.source = server.isEmpty ? "An MCP server" : server }
                askNext((id, .form(form), "form-\(askRun)-\(nextPermission)", AgentChatQuestionRun(form.map(\.question))))
                return
            }
            let server = (params["serverName"] as? String) ?? "mcp"
            let message = AgentChatText.line((params["message"] as? String) ?? "Allow \(server) to continue?")
            // Codex's own question before it calls a tool (a server may ask in the middle of one too). It doesn't say which step
            // it is about: the only open one of that server.
            let isApproval = (params["_meta"] as? [String: Any])?["codex_approval_kind"] as? String == "mcp_tool_call"
            let steps = tools.values.filter { isApproval && $0.kind == "mcp" && $0.isOpen && $0.title.hasPrefix(server + ".") }
            let call = AgentChatToolCall(id: steps.count == 1 ? steps[0].id : "elicitation-\(nextPermission)", title: message, kind: "mcp", status: .pending,
                                         detail: AgentChatText.line("Server: \(server)"))
            ask(id: id, kind: .elicitation, call: call, options: [
                .init(id: "accept", name: "Allow", kind: "allow_once"),
                .init(id: "decline", name: "Don't allow", kind: "reject_once"),
            ])
        case "item/permissions/requestApproval":
            guard let granted = Self.sanitizedPermissions(params["permissions"]),
                  permissions.count < Self.maxPendingPermissions else {
                channel.reply(to: id, result: ["permissions": [String: Any](), "scope": "turn"])
                return
            }
            let itemID = (params["itemId"] as? String) ?? "permissions-\(askRun)-\(nextPermission)"
            var call = AgentChatToolCall(id: itemID, title: Self.permissionsTitle(granted), kind: "other", status: .pending)
            call.goesFurther = true
            call.take(input: granted)
            call.giveReason(params["reason"] as? String)
            let options: [AgentChatPermissionRequest.Option]
            let decisions: [String: Any]
            if call.isInputCut {
                options = [.init(id: "decline", name: "Don't allow", kind: "reject_once")]
                decisions = [:]
            } else {
                options = [
                    .init(id: "turn", name: "Allow for this turn", kind: "allow_once"),
                    .init(id: "session", name: "Allow for this chat", kind: "allow_always"),
                    .init(id: "decline", name: "Don't allow", kind: "reject_once"),
                ]
                decisions = ["turn": "turn", "session": "session"]
            }
            ask(id: id, kind: .permissions, call: call, options: options, decisions: decisions, grantedPermissions: granted)
        case "item/tool/requestUserInput":
            // (Decision cards) Codex's own question tool: one card per question, the answers by question id.
            let asked = AgentChatQuestionForms.codexQuestions(params)
            guard !asked.isEmpty, permissions.count + questionRuns.count < Self.maxPendingPermissions else {
                channel.reply(to: id, result: ["answers": [String: Any]()])
                return
            }
            askNext((id, .userInput(ids: asked.map(\.id)), "form-\(askRun)-\(nextPermission)", AgentChatQuestionRun(asked.map(\.question))))
        case "applyPatchApproval", "execCommandApproval":
            channel.reply(to: id, result: ["decision": "denied"])
        default:
            channel.replyError(to: id, code: -32601, message: "Method not found: \(method).")
        }
    }

    private nonisolated static let commandOptions: [AgentChatPermissionRequest.Option] = [
        .init(id: "accept", name: "Allow", kind: "allow_once"),
        .init(id: "acceptForSession", name: "Allow for this chat", kind: "allow_always"),
        .init(id: "decline", name: "Don't allow", kind: "reject_once"),
    ]

    private nonisolated static let defaultCommandDecisions: [String: Any] = [
        "accept": "accept",
        "acceptForSession": "acceptForSession",
        "decline": "decline",
    ]

    private nonisolated static let humanCommandOptions: [AgentChatPermissionRequest.Option] = [
        .init(id: "accept", name: "Allow", kind: "allow_once"),
        .init(id: "decline", name: "Don't allow", kind: "reject_once"),
        .init(id: "cancel", name: "Don't allow and stop", kind: "reject_once"),
    ]

    private nonisolated static let humanCommandDecisions: [String: Any] = [
        "accept": "accept",
        "decline": "decline",
        "cancel": "cancel",
    ]

    /// Upper bound on non-reject options built from Codex's `availableDecisions` (reject options are always preserved).
    public nonisolated static let maxApprovalDecisions = 16
    /// Matches `AgentPanePermissionCard`'s visible button title limit so persistent amendment rules are never truncated (#2399).
    public nonisolated static let maxAmendmentLabelCharacters = 90

    /// Builds ordered permission options and exact JSON-RPC `decision` payloads from Codex's `availableDecisions`.
    /// Falls back to `commandOptions` (or `humanCommandOptions` when `isHumanCommand`) when absent, empty, or containing no valid entries.
    nonisolated static func approvalChoices(from raw: Any?, allowAmendments: Bool, isHumanCommand: Bool = false) -> (options: [AgentChatPermissionRequest.Option], decisions: [String: Any]) {
        let fallback = isHumanCommand ? (humanCommandOptions, humanCommandDecisions) : (commandOptions, defaultCommandDecisions)
        guard let entries = raw as? [Any], !entries.isEmpty else { return fallback }
        var options: [AgentChatPermissionRequest.Option] = []
        var decisions: [String: Any] = [:]
        var used: [String: Int] = [:]
        var nonRejectCount = 0
        var rejectCount = 0
        var seenDecline = false
        var seenCancel = false
        func uniqueID(_ base: String) -> String {
            let count = (used[base] ?? 0) + 1
            used[base] = count
            return count == 1 ? base : "\(base).\(count)"
        }
        for entry in entries {
            if let word = entry as? String {
                switch word {
                case "accept":
                    guard !isHumanCommand || !used.keys.contains("accept"), nonRejectCount < Self.maxApprovalDecisions else { continue }
                    let id = uniqueID("accept")
                    options.append(.init(id: id, name: "Allow", kind: "allow_once"))
                    decisions[id] = "accept"
                    nonRejectCount += 1
                case "acceptForSession":
                    guard !isHumanCommand, nonRejectCount < Self.maxApprovalDecisions else { continue }
                    let id = uniqueID("acceptForSession")
                    options.append(.init(id: id, name: "Allow for this chat", kind: "allow_always"))
                    decisions[id] = "acceptForSession"
                    nonRejectCount += 1
                case "decline":
                    guard !seenDecline else { continue }
                    seenDecline = true
                    let id = uniqueID("decline")
                    options.append(.init(id: id, name: "Don't allow", kind: "reject_once"))
                    decisions[id] = "decline"
                case "cancel":
                    guard !seenCancel else { continue }
                    seenCancel = true
                    let id = uniqueID("cancel")
                    options.append(.init(id: id, name: "Don't allow and stop", kind: "reject_once"))
                    decisions[id] = "cancel"
                default:
                    break
                }
            } else if allowAmendments, !isHumanCommand, let object = entry as? [String: Any] {
                if let wrapper = object["acceptWithExecpolicyAmendment"] as? [String: Any],
                   let prefix = wrapper["execpolicy_amendment"] as? [String], !prefix.isEmpty,
                   prefix.allSatisfy({ !$0.isEmpty }), nonRejectCount < Self.maxApprovalDecisions {
                    let rawJoined = prefix.joined(separator: " ")
                    let label = "Allow and remember \"\(rawJoined)\""
                    guard AgentChatText.line(rawJoined) == rawJoined, label.count <= Self.maxAmendmentLabelCharacters else { continue }
                    let id = uniqueID("acceptWithExecpolicyAmendment")
                    options.append(.init(id: id, name: label, kind: "allow_always"))
                    decisions[id] = ["acceptWithExecpolicyAmendment": ["execpolicy_amendment": prefix]]
                    nonRejectCount += 1
                } else if let wrapper = object["applyNetworkPolicyAmendment"] as? [String: Any],
                          let rule = wrapper["network_policy_amendment"] as? [String: Any],
                          let action = rule["action"] as? String, action == "allow" || action == "deny",
                          let host = rule["host"] as? String, !host.isEmpty {
                    let isAllow = action == "allow"
                    guard isAllow ? nonRejectCount < Self.maxApprovalDecisions : rejectCount < Self.maxApprovalDecisions else { continue }
                    let label = isAllow ? "Always allow \(host)" : "Always deny \(host)"
                    guard AgentChatText.line(host) == host, label.count <= Self.maxAmendmentLabelCharacters else { continue }
                    let id = uniqueID("applyNetworkPolicyAmendment")
                    options.append(.init(id: id, name: label, kind: isAllow ? "allow_always" : "reject_always"))
                    decisions[id] = ["applyNetworkPolicyAmendment": ["network_policy_amendment": ["action": action, "host": host]]]
                    if isAllow { nonRejectCount += 1 } else { rejectCount += 1 }
                }
            }
        }
        guard !options.isEmpty else { return fallback }
        return (options, decisions)
    }

    private nonisolated static func isRealBool(_ value: Any) -> Bool {
        guard let number = value as? NSNumber else { return false }
        return CFGetTypeID(number as CFTypeRef) == CFBooleanGetTypeID()
    }

    private nonisolated static func isRealPositiveInt(_ value: Any) -> Bool {
        guard let number = value as? NSNumber, CFGetTypeID(number as CFTypeRef) != CFBooleanGetTypeID() else { return false }
        let doubleValue = number.doubleValue
        return doubleValue.isFinite && doubleValue >= 1 && floor(doubleValue) == doubleValue && doubleValue < Double(Int.max)
    }

    private nonisolated static func isValidFileSystemEntry(_ raw: Any) -> Bool {
        guard let entry = raw as? [String: Any],
              Set(entry.keys).isSubset(of: ["access", "path"]),
              let access = entry["access"] as? String, ["read", "write", "deny"].contains(access),
              let path = entry["path"] as? [String: Any],
              let type = path["type"] as? String else { return false }
        switch type {
        case "path":
            guard Set(path.keys).isSubset(of: ["type", "path"]),
                  let value = path["path"] as? String, !value.isEmpty else { return false }
            return true
        case "glob_pattern":
            guard Set(path.keys).isSubset(of: ["type", "pattern"]),
                  let pattern = path["pattern"] as? String, !pattern.isEmpty else { return false }
            return true
        case "special":
            guard Set(path.keys).isSubset(of: ["type", "value"]),
                  let value = path["value"] as? [String: Any],
                  Set(value.keys).isSubset(of: ["kind", "subpath"]),
                  let kind = value["kind"] as? String, !kind.isEmpty else { return false }
            if let subpath = value["subpath"], !(subpath is NSNull), !(subpath is String) { return false }
            return true
        default:
            return false
        }
    }

    /// Keeps only schema-valid keys and element types of a Codex `RequestPermissionProfile`.
    nonisolated static func sanitizedPermissions(_ raw: Any?) -> [String: Any]? {
        guard let dict = raw as? [String: Any] else { return nil }
        var out: [String: Any] = [:]
        if let network = dict["network"] as? [String: Any],
           let rawEnabled = network["enabled"], isRealBool(rawEnabled),
           (rawEnabled as? Bool) == true {
            out["network"] = ["enabled": true]
        }
        if let fs = dict["fileSystem"] as? [String: Any] {
            var cleanFS: [String: Any] = [:]
            for key in ["read", "write"] {
                if let list = fs[key] as? [Any], !list.isEmpty,
                   let strings = list as? [String], strings.allSatisfy({ !$0.isEmpty }) {
                    cleanFS[key] = strings
                }
            }
            if let entries = fs["entries"] as? [Any], !entries.isEmpty,
               entries.allSatisfy(isValidFileSystemEntry) {
                cleanFS["entries"] = entries
            }
            if let rawDepth = fs["globScanMaxDepth"], isRealPositiveInt(rawDepth),
               let depth = (rawDepth as? NSNumber)?.intValue {
                cleanFS["globScanMaxDepth"] = depth
            }
            if cleanFS["read"] != nil || cleanFS["write"] != nil || cleanFS["entries"] != nil {
                out["fileSystem"] = cleanFS
            }
        }
        return out.isEmpty ? nil : out
    }

    private nonisolated static func permissionsTitle(_ granted: [String: Any]) -> String {
        let wantsNetwork = ((granted["network"] as? [String: Any])?["enabled"] as? Bool) == true
        let wantsFiles = granted["fileSystem"] != nil
        switch (wantsFiles, wantsNetwork) {
        case (true, true): return "Allow file and network access"
        case (false, true): return "Allow network access"
        case (true, false): return "Allow file access"
        case (false, false): return "More access"
        }
    }

    private func ask(id: AgentJSON, kind: PermissionKind, call: AgentChatToolCall, options: [AgentChatPermissionRequest.Option],
                     decisions: [String: Any]? = nil, grantedPermissions: [String: Any]? = nil) {
        let decisionMap = decisions ?? Dictionary(uniqueKeysWithValues: options.map { ($0.id, $0.id as Any) })
        guard permissions.count < Self.maxPendingPermissions else {  // (#1716)
            reply(PendingPermission(id: id, kind: kind, decisions: [:], item: call.id, grantedPermissions: nil), .cancelled)
            return
        }
        let key = "perm-\(askRun)-\(nextPermission)"
        nextPermission += 1
        permissions[key] = PendingPermission(id: id, kind: kind, decisions: decisionMap, item: call.id, grantedPermissions: grantedPermissions)
        continuation.yield(.permissionRequest(AgentChatPermissionRequest(id: key, toolCall: call, options: options)))
    }
}
