//
//  ACPClient.swift
//  AereAgentKit
//
//  (M18 Phase 5, acp-client) An Agent Client Protocol client (agentclientprotocol.com, protocol version 1) over stdio:
//  one child process per chat (`claude-agent-acp`, `codex-acp`, `agy acp`, `copilot --acp --stdio`).
//
//  Flow: `initialize` (capabilities below) → `session/new` {cwd, mcpServers:[Aere's, stdio form]} → `session/prompt`
//  {sessionId, prompt:[text | resource blocks]} with `session/update` notifications streamed back as `AgentChatEvent`s
//  (agent_message_chunk, agent_thought_chunk, tool_call, tool_call_update, plan; every other update is ignored) →
//  the prompt's answer ends the turn. `session/request_permission` becomes `.permissionRequest` and is answered by
//  `respond`. `session/cancel` is a notification; the agent then ends the turn with stopReason `cancelled`.
//
//  (Session history) `session/list` {cursor?} (no folder filter: every session the agent keeps, also ones started in a
//  terminal) when the agent advertises `sessionCapabilities.list`; `session/load` {sessionId, cwd, mcpServers} when it
//  advertises `loadSession`: the agent replays the history as `session/update`s (`user_message_chunk` →
//  `.userMessageChunk`, the rest as usual), then answers; the client then yields `.historyLoaded`. Nothing else is sent.
//
//  (Inkwell) Usage: `usage_update` updates and the prompt answer's `usage` become `.usage`; an agent that advertises
//  `quota` / `auth.status` is asked `quota/status` / `auth/status` once its session exists and pushes changes after
//  (`AgentChatUsage`). Read only: Aere never asks an agent to change anything for it.
//
//  Capabilities offered to the agent:
//  - `fs.readTextFile` / `fs.writeTextFile` ONLY when the chat has a project folder, and then only inside it
//    (`AgentChatFileSandbox`: symlinks resolved, escapes refused, 2 MB caps);
//  - `terminal`: always false (open item: a terminal capability would need its own confinement and approval card).
//  Any other request from the agent is answered "method not found".
//
//  Sign-in: the agent's own login (or the key delivered in the environment). An `auth_required` answer (code -32000) or
//  a stderr that says so is `AgentChatError.notSignedIn`; when the agent lists `authMethods` and the launch carries a
//  key the client tries `authenticate` once with an API-key method before giving up. A key of the person's own for this agent
//  (`AgentChatLaunch.signInKey`) is handed over right after `initialize`.
//

import Foundation

public actor ACPClient: AgentChatClient {
    public nonisolated static let protocolVersion = 1
    /// A var for the test of an agent that never answers.
    public nonisolated(unsafe) static var initializeTimeout: TimeInterval = 20
    public nonisolated static let requestTimeout: TimeInterval = 30

    public nonisolated let events: AsyncStream<AgentChatEvent>
    private let continuation: AsyncStream<AgentChatEvent>.Continuation
    private nonisolated let channel = AgentRPCChannel(sendsVersionMember: true)

    /// (Project Spaces, step 1) The agent program's pid while it runs.
    public nonisolated var processIdentifier: Int32? {
        let pid = channel.process.processIdentifier
        return pid > 0 && !channel.process.hasExited ? pid : nil
    }
    private let launch: AgentChatLaunch
    private let sandbox: AgentChatFileSandbox?

    private var consumer: Task<Void, Never>?
    private var info: AgentChatAgentInfo?
    private var authMethods: [[String: Any]] = []
    private var sessionID: String?
    /// (Session history) The folder sent with `session/new` / `session/load`.
    private var sessionCwd: String?
    /// What the session was opened with, to say it again with other folders (`changeFolders`).
    private var sessionOptions: AgentChatSessionOptions?
    /// It got a message or was opened again: an agent has written it down only then, and can resume it.
    private var isSessionWritten = false
    /// The agent's settings pass through its defaults meanwhile: nobody is told until they are the chat's again.
    private var isChangingFolders = false
    /// What the person picked meanwhile: it goes before what the session had.
    private var pickedMeanwhile: [String: String] = [:]
    /// Those that the agent has yet to answer: `configOptions` still has what was there before.
    private var picksOnTheirWay: [String: [String]] = [:]
    private var started = false
    private var exitedEmitted = false
    private var closed = false
    private var turnRunning = false
    /// (PR 2) Events of the running turn that show something (text, thoughts, tools, a plan).
    private var turnShown = 0
    /// (PR 2) Stop was pressed while an OpenCode command was followed.
    private var followStopped = false
    /// (Review) The store read in flight while a command is followed (Stop ends it at once).
    private var followRead: AgentOpenCodeFollow.Read?
    /// (Second review) When Stop came: the grace counts from then.
    private var followStoppedAt: Date?
    /// (Review) The commands the agent listed (`available_commands_update`): only those are followed.
    private var listedCommands = Set<String>()
    /// The skills this session goes without. OpenCode leaves them out of the chat, and still lists them as commands.
    private var skillsLeftOut = Set<String>()
    /// (2026-12-15) The agent can say what it left running in the background (`backgroundFeed`), and what it said last.
    private var reportsBackgroundWork = false
    /// (Project instructions, 2026-12-22) How the agent takes words to add to its own instructions, if it does.
    private enum InstructionsWay { case systemPrompt, antigravity }
    private var instructionsWay: InstructionsWay?
    private var backgroundTasks = 0
    private var agentInTurn = false
    /// (Inkwell) What the agent reported about usage, and whether it answers `quota/status` / `auth/status`.
    private var usage = AgentChatUsage()
    private var offersQuota = false
    private var offersAuthStatus = false
    /// (2026-12-18) Antigravity's limits come from its own `/usage` command, run in a side session of its own so nothing
    /// shows in the chat: that session's id (one per chat, reused: agy keeps a file for every session it opens), whether
    /// a `/usage` answer is being read, what it answered, and when it last ran. Its updates never reach the chat.
    private var usageSessionID: String?
    private var usageReading = false
    private var usageAnswer = ""
    private var usageAskedAt: Date?
    private var usageAsking = false
    private var nextPermission = 1
    /// `AgentChatPermissionRequest.newRun()`
    private let askRun = AgentChatPermissionRequest.newRun()
    /// Permission requests waiting for the person: our id → (the agent's request id, valid option ids).
    private var permissions: [String: (id: AgentJSON, options: Set<String>)] = [:]
    /// (Decision cards) A form the agent asked (`elicitation/create`), one question on screen at a time: by the waiting
    /// question's id, the agent's request id, the form's fields and how far the person is.
    private var questionRuns: [String: (id: AgentJSON, fields: [AgentChatQuestionForms.Field], form: String, run: AgentChatQuestionRun)] = [:]
    private var toolCalls: [String: AgentChatToolCall] = [:]
    /// (Chat redesign) The session's settings as last reported (ACP config options, or the older models / modes).
    private var configOptions: [AgentChatConfigOption] = []
    /// What pays for its models: one for all of them, or in OpenCode by who they come from.
    private var pay: AgentPay?
    private var openCodePay: OpenCodePay?
    private var isAskingWhoPays = false
    private var isAskingGoPlan = false
    /// When a reply on Go failed: its limits may be used up since.
    private var goFailedAt = Date.distantPast
    /// Whose models OpenCode listed when it was asked.
    private var knownProviders: Set<String> = []
    private var toolOrder: [String] = []
    /// What was shown of each call that writes a plan (`showWrittenPlan`).
    private var shownPlans: [String: String] = [:]
    /// (Plan card) A plan that the agent changed in its file, shown when its answer ends (`showWrittenPlan`).
    private var changedPlan: String?
    /// The calls that change a plan's file: the end of one may come without its input.
    private var planEdits: Set<String> = []
    private nonisolated static let maxTrackedToolCalls = 500
    /// (#1716) Permission requests the person hasn't answered; more are answered "cancelled" at once (a storm of them
    /// would be a storm of cards).
    public nonisolated static let maxPendingPermissions = 16

    /// `projectFolder`: the folder this chat may read and write through the agent (nil = no file-system capability).
    public init(launch: AgentChatLaunch, projectFolder: URL? = nil) {
        self.launch = launch
        self.sandbox = projectFolder.map { AgentChatFileSandbox(folder: $0) }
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
    }

    // MARK: AgentChatClient

    public func start() async throws -> AgentChatAgentInfo {
        guard !closed else { throw AgentChatError.closed }  // (#1717) closed before it started: no process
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
        // (Decision cards) Aere shows form elicitations (an agent's own questions, e.g. Claude Code's AskUserQuestion) as
        // cards; URL elicitations aren't offered.
        var capabilities: [String: Any] = ["terminal": false, "elicitation": ["form": [String: Any]()]]
        if sandbox != nil { capabilities["fs"] = ["readTextFile": true, "writeTextFile": true] }
        let params: [String: Any] = [
            "protocolVersion": Self.protocolVersion,
            "clientCapabilities": capabilities,
            "clientInfo": ["name": "aere", "title": "Aere Browser", "version": "1"],
        ]
        let result: AgentJSON?
        do {
            result = try await call("initialize", params, timeout: Self.initializeTimeout)
        } catch {
            await close()  // (#1718) a start that failed leaves no program behind
            throw error
        }
        guard let object = result?.object else {
            await close()
            throw AgentChatError.protocolError("The agent's initialize answer wasn't an object.")
        }
        authMethods = (object["authMethods"] as? [[String: Any]]) ?? []
        let agent = object["agentInfo"] as? [String: Any]
        let agentCapabilities = object["agentCapabilities"] as? [String: Any]
        let prompt = agentCapabilities?["promptCapabilities"] as? [String: Any]
        // (Session history) `loadSession: true`; `sessionCapabilities.list` is an object (`{}`) when supported.
        let sessionCapabilities = agentCapabilities?["sessionCapabilities"] as? [String: Any]
        let listCapability = sessionCapabilities?["list"]
        var agentInfo = AgentChatAgentInfo(
            name: (agent?["title"] as? String) ?? (agent?["name"] as? String) ?? launch.executable.lastPathComponent,
            version: agent?["version"] as? String,
            acceptsImages: (prompt?["image"] as? Bool) ?? false,
            acceptsEmbeddedContext: (prompt?["embeddedContext"] as? Bool) ?? false,
            canListSessions: listCapability is [String: Any] || (listCapability as? Bool) == true,
            canLoadSessions: (agentCapabilities?["loadSession"] as? Bool) ?? false)
        agentInfo.acceptsAdditionalDirectories = sessionCapabilities?["additionalDirectories"] is [String: Any]
        agentInfo.changesFolders = agentInfo.acceptsAdditionalDirectories && sessionCapabilities?["resume"] is [String: Any]
        // (2026-12-16) `sessionCapabilities.delete` is an object (`{}`) when supported; absent or null: never call it.
        agentInfo.canDeleteSessions = sessionCapabilities?["delete"] is [String: Any]
        // (2026-12-17, queueing) The ACP steering extension: `_meta.steering.supported` (claude-agent-acp).
        if ((object["_meta"] as? [String: Any])?["steering"] as? [String: Any])?["supported"] as? Bool == true {
            agentInfo.steering = .steeringRequest
        } else if Self.steersWithAPrompt(agentName: agent?["name"] as? String ?? agent?["title"] as? String) {
            agentInfo.steering = .promptDuringTurn
        }
        if sessionCapabilities?["systemPrompt"] is [String: Any] {
            instructionsWay = .systemPrompt
        } else if (((agentCapabilities?["_meta"] as? [String: Any])?["antigravity"] as? [String: Any])?["systemPrompt"] as? [String: Any])?["append"] as? Bool == true {
            instructionsWay = .antigravity
        }
        agentInfo.acceptsInstructions = instructionsWay != nil
        info = agentInfo
        reportsBackgroundWork = (agent?["name"] as? String)?.hasSuffix("claude-agent-acp") == true
        // (Inkwell) `quota: {}` / `auth: {status: {}}` (ACP RFDs "Quotas and Limits", "auth/status"): asked once a session
        // exists (Claude Code reads the limits through a live session), then the agent pushes changes.
        offersQuota = agentCapabilities?["quota"] is [String: Any]
        offersAuthStatus = (agentCapabilities?["auth"] as? [String: Any])?["status"] is [String: Any]
        if let key = launch.signInKey {
            do {
                try await signIn(key)
                changePay { pay = .apiKey(AgentPay.savedInAere) }
            } catch {
                await close()
                throw error
            }
        }
        return agentInfo
    }

    /// (Own keys, 2026-12-29) Hands the agent the person's own key, in the way the agent names itself (Antigravity 1.5.32: "pass an API key
    /// in _meta.apiKey"). It counts for this process only: the account the agent is signed in with stays as it is. Before the first chat
    /// is opened, or the agent would open it with that account.
    private func signIn(_ key: String) async throws {
        guard let methodID = keyMethodID else {
            throw AgentChatError.launchFailed("This version of the agent can't use an API key. Update it in Settings ▸ AI Agents, or remove the key there.")
        }
        do {
            _ = try await call("authenticate", ["methodId": methodID, "_meta": ["apiKey": key]], timeout: Self.requestTimeout)
        } catch let error as AgentRPCError {
            let words = AgentChatText.line(error.message)
            throw AgentChatError.launchFailed(words.isEmpty || AgentChatText.mayHold(key, in: words) ? "The agent didn't take the API key." : "The agent didn't take the API key: \(words)")
        }
    }

    private var keyMethodID: String? {
        authMethods.lazy.compactMap { $0["id"] as? String }.first {
            let id = $0.lowercased()
            return id.contains("api") && id.contains("key")
        }
    }

    // MARK: Background work

    /// ACP says nothing about a command the agent left running: its tool call is `completed` as soon as it detaches, and
    /// the prompt ends. Claude Code's adapter passes on chosen messages of Claude Code itself, as `_claude/sdkMessage`
    /// notifications; these two say what still runs and when Claude Code is in a turn. They go to Aere only: nothing is
    /// added to what the agent reads.
    private nonisolated static var backgroundFeed: [[String: Any]] {
        [["type": "system", "subtype": "background_tasks_changed"], ["type": "system", "subtype": "session_state_changed"]]
    }

    /// What `session/new` and `session/load` carry beside the folder and the servers: Claude Code's background feed, and
    /// (2026-12-22) the project's own instructions, its plugins and the servers it goes without, each only for an agent that has a
    /// way to take them.
    private func addExtras(_ options: AgentChatSessionOptions, to params: inout [String: Any]) {
        skillsLeftOut = info?.name == "OpenCode" ? Set(options.leftOut.skills) : []
        var meta: [String: Any] = [:]
        if reportsBackgroundWork {
            var claude: [String: Any] = ["emitRawSDKMessages": Self.backgroundFeed]
            // For this session only, on top of the person's own settings and plugins.
            var own: [String: Any] = [:]
            let leftOut = options.leftOut
            var settings: [String: Any] = [:]
            if !leftOut.servers.isEmpty { settings["deniedMcpServers"] = leftOut.servers.map { ["serverName": $0] } }
            if !leftOut.plugins.isEmpty { settings["enabledPlugins"] = Dictionary(leftOut.plugins.map { ($0, false) }, uniquingKeysWith: { first, _ in first }) }
            if !leftOut.skills.isEmpty { settings["skillOverrides"] = Dictionary(leftOut.skills.map { ($0, "off") }, uniquingKeysWith: { first, _ in first }) }
            if !settings.isEmpty { own["settings"] = settings }
            if !options.pluginFolders.isEmpty {
                own["plugins"] = options.pluginFolders.map { ["type": "local", "path": $0.path, "skipMcpDiscovery": true] as [String: Any] }
            }
            if !own.isEmpty { claude["options"] = own }
            meta["claudeCode"] = claude
        }
        if let words = options.projectInstructions, !words.isEmpty {
            switch instructionsWay {
            case .systemPrompt?: params["systemPrompt"] = ["mode": "append", "content": [["type": "text", "text": words]]] as [String: Any]
            case .antigravity?: meta["antigravity"] = ["systemPrompt": ["append": words]]
            case nil: break
            }
        }
        if !meta.isEmpty { params["_meta"] = meta }
    }

    private func claudeMessage(_ params: [String: Any]) {
        guard let id = params["sessionId"] as? String, id == sessionID, let message = params["message"] as? [String: Any],
              message["type"] as? String == "system" else { return }
        let before = (backgroundTasks, agentInTurn)
        switch message["subtype"] as? String {
        case "background_tasks_changed":
            // The whole list each time. `ambient` ones are housekeeping, not work.
            guard let tasks = message["tasks"] as? [[String: Any]] else { return }
            backgroundTasks = tasks.count { ($0["ambient"] as? Bool) != true }
        case "session_state_changed":
            guard let state = message["state"] as? String else { return }
            agentInTurn = state != "idle"
        default: return
        }
        if before != (backgroundTasks, agentInTurn) { continuation.yield(.background(tasks: backgroundTasks, inTurn: agentInTurn)) }
    }

    public func newSession(_ options: AgentChatSessionOptions) async throws -> String {
        guard info != nil else { throw AgentChatError.notReady("The agent hasn't started yet.") }
        let cwd = (options.projectFolder ?? launch.workingDirectory)?.path ?? FileManager.default.temporaryDirectory.path
        var params: [String: Any] = ["cwd": cwd, "mcpServers": options.allServers.map(Self.mcpEntry)]
        Self.addRoots(options, to: &params, info: info)
        addExtras(options, to: &params)
        let answer = try await sessionCall("session/new", params)
        guard let id = answer?.object?["sessionId"] as? String, !id.isEmpty else {
            throw AgentChatError.protocolError("The agent didn't return a session id.")
        }
        sessionID = id
        sessionCwd = cwd
        sessionOptions = options
        await adoptSettings(answer?.object ?? [:], id: id, options: options)
        adoptAntigravityTier(answer?.object ?? [:])
        askForAccountUsage()
        askAntigravityUsage()
        return id
    }

    /// (Agents redesign PR 3) A project's real folders, only for an agent that said it takes extra roots.
    private nonisolated static func addRoots(_ options: AgentChatSessionOptions, to params: inout [String: Any], info: AgentChatAgentInfo?) {
        guard info?.acceptsAdditionalDirectories == true else { return }
        // (PR 3 review) Absolute, still there (a reopened session's folders may be gone), once each by resolved path,
        // and not the working folder itself.
        let cwd = (params["cwd"] as? String).map { URL(fileURLWithPath: $0).resolvingSymlinksInPath().standardizedFileURL.path }
        var seen = Set<String>()
        let paths = (options.additionalDirectories + options.addedFolders).map { $0.standardizedFileURL.path }.filter { path in
            var isDirectory: ObjCBool = false
            guard path.hasPrefix("/"), FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory),
                  isDirectory.boolValue else { return false }
            let resolved = URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL.path
            guard resolved != cwd else { return false }
            return seen.insert(resolved).inserted
        }
        if !paths.isEmpty { params["additionalDirectories"] = paths }
    }

    /// An MCP server (Aere's own, or one of the project's) in ACP's stdio form (`session/new`, `session/load`).
    private nonisolated static func mcpEntry(_ server: AgentChatMCPServer) -> [String: Any] {
        [
            "name": server.name, "command": server.command, "args": server.arguments,
            "env": server.environment.sorted { $0.key < $1.key }.map { ["name": $0.key, "value": $0.value] },
        ]
    }

    /// `session/new` / `session/load`, running an API-key sign-in once when the agent asks for one first.
    private func sessionCall(_ method: String, _ params: [String: Any]) async throws -> AgentJSON? {
        do {
            return try await call(method, params, timeout: Self.requestTimeout)
        } catch let error as AgentRPCError {
            guard Self.isAuthRequired(error) else { throw error.chatError }
            // The agent wants a sign-in method run first: only an API-key method with a key already in the environment.
            guard try await authenticateWithKey() else { throw AgentChatError.notSignedIn(AgentChatText.line(error.message)) }
            do {
                return try await call(method, params, timeout: Self.requestTimeout)
            } catch let again as AgentRPCError {
                throw again.chatError
            }
        }
    }

    // MARK: Session history

    public func listSessions(cursor: String?) async throws -> AgentChatSessionPage {
        guard let info else { throw AgentChatError.notReady("The agent hasn't started yet.") }
        guard info.canListSessions else { throw AgentChatError.protocolError("This agent can't list its sessions.") }
        // No `cwd` filter: every session the agent knows, wherever it ran.
        var params: [String: Any] = [:]
        if let cursor, !cursor.isEmpty { params["cursor"] = cursor }
        let answer: AgentJSON?
        do {
            answer = try await call("session/list", params, timeout: Self.requestTimeout)
        } catch let error as AgentRPCError {
            if Self.isAuthRequired(error) { throw AgentChatError.notSignedIn(AgentChatText.line(error.message)) }
            throw error.chatError
        }
        let object = answer?.object ?? [:]
        let list = (object["sessions"] as? [[String: Any]]) ?? []
        let sessions = list.prefix(AgentChatSessionParsing.maxSessionsPerPage).compactMap {
            AgentChatSessionParsing.summary(id: $0["sessionId"], title: $0["title"], cwd: $0["cwd"], updatedAt: $0["updatedAt"])
        }
        return AgentChatSessionPage(sessions: sessions, nextCursor: AgentChatSessionParsing.cursor(object["nextCursor"], after: sessions))
    }

    public func loadSession(_ id: String, cwd: String?, options: AgentChatSessionOptions) async throws -> String {
        guard let info else { throw AgentChatError.notReady("The agent hasn't started yet.") }
        guard info.canLoadSessions else { throw AgentChatError.protocolError("This agent can't load its sessions.") }
        guard sessionID == nil else { throw AgentChatError.protocolError("This chat already has a session.") }
        guard !id.isEmpty else { throw AgentChatError.protocolError("No session to load.") }
        let folder = AgentChatResumeFolder.resolve(cwd, fallback: options.projectFolder ?? launch.workingDirectory)
        let path = folder?.path ?? FileManager.default.temporaryDirectory.path
        var params: [String: Any] = ["sessionId": id, "cwd": path, "mcpServers": options.allServers.map(Self.mcpEntry)]
        Self.addRoots(options, to: &params, info: info)
        addExtras(options, to: &params)
        // The agent replays the history as `session/update`s for this id before it answers: take them.
        sessionID = id
        let answer: AgentJSON?
        do {
            answer = try await sessionCall("session/load", params)
        } catch {
            sessionID = nil
            throw error
        }
        sessionCwd = path
        sessionOptions = options
        isSessionWritten = true
        // Updates and answers share one ordered stream, so every replayed update was handled before this answer. The
        // settings go first, so a chat that waits for `.historyLoaded` has them too when it says it's ready.
        await adoptSettings(answer?.object ?? [:], id: id, options: options)
        showChangedPlan()
        continuation.yield(.historyLoaded)
        adoptAntigravityTier(answer?.object ?? [:])
        askForAccountUsage()
        askAntigravityUsage()
        return id
    }

    public func sessionWorkingDirectory() async -> String? { sessionCwd }

    /// `session/resume` of the session that is open: the same program goes on with what was said, and with these folders. Claude Code can't
    /// resume one that nothing was said in: that one gives way to a new one. It is asked first all the same, because Antigravity can, and
    /// never lets go of a folder that a session began with (`session/new`), not even in a new process. The agent may start it on its own
    /// defaults, so what the person picked is set again before anyone hears of it.
    public func changeFolders(_ folders: [URL]) async throws -> AgentChatFolderChange {
        guard let info, let earlier = sessionID, let sessionCwd, var options = sessionOptions else {
            throw AgentChatError.notReady("The chat hasn't started yet.")
        }
        guard isSessionWritten ? info.changesFolders : info.acceptsAdditionalDirectories else {
            throw AgentChatError.protocolError("This agent can't take other folders into a chat that goes on.")
        }
        guard !turnRunning, !agentInTurn, !isChangingFolders else { throw AgentChatError.notReady("It's still answering.") }
        options.addedFolders = folders
        var params: [String: Any] = ["cwd": sessionCwd, "mcpServers": options.allServers.map(Self.mcpEntry)]
        Self.addRoots(options, to: &params, info: info)
        // (Said also when there is none any more.)
        if params["additionalDirectories"] == nil { params["additionalDirectories"] = [String]() }
        addExtras(options, to: &params)
        let before = configOptions
        pickedMeanwhile = picksOnTheirWay.compactMapValues(\.last)
        isChangingFolders = true
        defer {
            isChangingFolders = false
            if !configOptions.isEmpty { continuation.yield(.configOptions(paidOptions)) }
        }
        var newID: String?
        var object: [String: Any] = [:]
        var goesOn = info.changesFolders
        if goesOn {
            do {
                object = try await sessionCall("session/resume", params.merging(["sessionId": earlier]) { $1 })?.object ?? [:]
            } catch {
                // (Only a refusal: one that is just slow would have the folder in its beginning, for good.)
                if case AgentChatError.timedOut = error { throw error }
                guard !isSessionWritten else { throw error }
                goesOn = false
            }
        }
        if !goesOn {
            object = try await sessionCall("session/new", params)?.object ?? [:]
            guard let id = object["sessionId"] as? String, !id.isEmpty else {
                throw AgentChatError.protocolError("The agent didn't return a session id.")
            }
            (sessionID, newID) = (id, id)
            if info.canDeleteSessions { try? await deleteSession(earlier) }
        }
        sessionOptions = options
        let found = Self.settings(in: object)
        if !found.isEmpty { configOptions = found }
        // The model first: another one can have other choices for the rest.
        for old in before.filter(\.isModel) + before.filter({ !$0.isModel }) {
            let value = pickedMeanwhile[old.id] ?? old.currentValue
            // (An answer without settings doesn't say which it is on now.)
            guard let now = configOptions.first(where: { $0.id == old.id }), found.isEmpty || now.currentValue != value,
                  now.isBoolean || now.choices.contains(where: { $0.value == value }) else { continue }
            _ = try? await set(old.id, to: value)
        }
        return AgentChatFolderChange(sessionID: newID, options: paidOptions)
    }

    /// The settings in what the agent says of a session it opened.
    private nonisolated static func settings(in object: [String: Any]) -> [AgentChatConfigOption] {
        var found = AgentChatConfigParsing.options(object["configOptions"])
        if !found.contains(where: \.isModel), let models = AgentChatConfigParsing.legacyModels(object["models"]) { found.insert(models, at: 0) }
        if !found.contains(where: { $0.category == "mode" }), let modes = AgentChatConfigParsing.legacyModes(object["modes"]) { found.append(modes) }
        return found
    }

    /// (2026-12-16) `session/delete` {sessionId}. The spec: a session that is already gone succeeds, and a `-32002`
    /// (resource not found) answer counts as deleted.
    public func deleteSession(_ id: String) async throws {
        guard let info else { throw AgentChatError.notReady("The agent hasn't started yet.") }
        guard info.canDeleteSessions else { throw AgentChatError.protocolError("This agent can't delete its sessions.") }
        guard !id.isEmpty else { throw AgentChatError.protocolError("No session to delete.") }
        do {
            _ = try await call("session/delete", ["sessionId": id], timeout: Self.requestTimeout)
        } catch let error as AgentRPCError {
            if error.code == -32002 { return }
            if Self.isAuthRequired(error) { throw AgentChatError.notSignedIn(AgentChatText.line(error.message)) }
            throw error.chatError
        }
    }

    /// (Chat redesign) The session's settings from a `session/new` or `session/load` answer: config options, else the
    /// older `models` / `modes` fields; the person's model pick applied when the agent offers it.
    private func adoptSettings(_ object: [String: Any], id: String, options: AgentChatSessionOptions) async {
        let found = Self.settings(in: object)
        configOptions = found
        if let model = options.model, !model.isEmpty {
            if let option = found.first(where: \.isModel) {
                if option.currentValue != model, option.choices.contains(where: { $0.value == model }) {
                    _ = try? await setConfigOption(option.id, value: model)
                }
            } else {
                // The agent lists no models: try `session/set_model` as before (unstable in the spec; an agent without
                // it answers "method not found" and keeps its default).
                _ = try? await call("session/set_model", ["sessionId": id, "modelId": model], timeout: Self.requestTimeout)
            }
        }
        if !configOptions.isEmpty { continuation.yield(.configOptions(paidOptions)) }
    }

    public func setConfigOption(_ configID: String, value: String) async throws -> [AgentChatConfigOption] {
        if isChangingFolders { pickedMeanwhile[configID] = value }
        picksOnTheirWay[configID, default: []].append(value)
        defer { if let index = picksOnTheirWay[configID]?.firstIndex(of: value) { picksOnTheirWay[configID]?.remove(at: index) } }
        do {
            return try await set(configID, to: value)
        } catch {
            if pickedMeanwhile[configID] == value { pickedMeanwhile[configID] = nil }
            throw error
        }
    }

    private func set(_ configID: String, to value: String) async throws -> [AgentChatConfigOption] {
        guard let sessionID else { throw AgentChatError.notReady("The chat hasn't started yet.") }
        guard let option = configOptions.first(where: { $0.id == configID }) else {
            throw AgentChatError.protocolError("The agent has no setting called \(configID).")
        }
        guard option.isBoolean ? (value == "true" || value == "false") : option.choices.contains(where: { $0.value == value }) else {
            throw AgentChatError.protocolError("\(value) isn't one of the choices for \(option.name).")
        }
        do {
            switch configID {
            case AgentChatConfigParsing.legacyModelID:
                _ = try await call("session/set_model", ["sessionId": sessionID, "modelId": value], timeout: Self.requestTimeout)
                setCurrent(configID, value)
            case AgentChatConfigParsing.legacyModeID:
                _ = try await call("session/set_mode", ["sessionId": sessionID, "modeId": value], timeout: Self.requestTimeout)
                setCurrent(configID, value)
            default:
                var params: [String: Any] = ["sessionId": sessionID, "configId": configID]
                if option.isBoolean {
                    params["type"] = "boolean"
                    params["value"] = value == "true"
                } else {
                    params["value"] = value
                }
                let answer = try await call("session/set_config_option", params, timeout: Self.requestTimeout)
                let updated = AgentChatConfigParsing.options(answer?.object?["configOptions"])
                if updated.isEmpty {
                    setCurrent(configID, value)
                } else {
                    configOptions = keepingLegacy(updated)
                }
            }
        } catch let error as AgentRPCError {
            throw error.chatError
        }
        if !isChangingFolders { continuation.yield(.configOptions(paidOptions)) }
        #if canImport(Security)
        askGoPlan()
        #endif
        return paidOptions
    }

    /// Sets `configID`'s value, looked up again by id: the list can change while a call awaits (a
    /// `config_option_update`, another change), so an index found before the await may point elsewhere or past the end.
    private func setCurrent(_ configID: String, _ value: String) {
        guard let index = configOptions.firstIndex(where: { $0.id == configID }) else { return }
        configOptions[index].currentValue = value
    }

    /// The agent's whole list, plus the settings Aere made from the older `models` / `modes` fields whose kind the
    /// list doesn't have (so the model or mode pill doesn't vanish when the agent updates other options).
    private func keepingLegacy(_ updated: [AgentChatConfigOption]) -> [AgentChatConfigOption] {
        let categories = Set(updated.map(\.category))
        return updated + configOptions.filter { $0.id.hasPrefix("aere.legacy.") && !categories.contains($0.category) }
    }

    /// `prompt` yields `.turnEnded` right before it returns.
    public nonisolated var sendsTurnEnded: Bool { true }

    public func prompt(_ content: [AgentChatContent]) async throws -> AgentChatStopReason {
        guard let sessionID, let info else { throw AgentChatError.notReady("The chat hasn't started yet.") }
        guard !turnRunning else { throw AgentChatError.notReady("It's still answering. Wait for it to finish, or press Stop.") }
        turnRunning = true
        isSessionWritten = true
        cancelAsked = false
        changedPlan = nil
        followUps = []
        defer { turnRunning = false; followUps = [] }
        let blocks = content.map { Self.block($0, embedded: info.acceptsEmbeddedContext, images: info.acceptsImages) }
        turnShown = 0
        followStopped = false
        followStoppedAt = nil
        let sentAt = Date().timeIntervalSince1970 * 1000
        var answer: AgentJSON?
        do {
            answer = try await call("session/prompt", ["sessionId": sessionID, "prompt": blocks], timeout: nil)
            // (2026-12-17, queueing) A message steered in with a second `session/prompt` (`promptDuringTurn`): the first
            // answer came because the agent took it in; the turn goes on under its prompt, whose answer ends it.
            while !followUps.isEmpty {
                let next = followUps.removeFirst()
                // (Review) Stopped: what the agent hadn't taken in yet is refused ("the running prompt is being
                // cancelled"); it isn't marked read, so the pane sends it again or puts it back.
                if cancelAsked {
                    answer = AgentJSON(["stopReason": "cancelled"])
                    break
                }
                showChangedPlan()  // it belongs above the message that was steered in
                continuation.yield(.steerRead)
                do {
                    answer = try await next.value
                } catch is AgentRPCError where cancelAsked {
                    answer = AgentJSON(["stopReason": "cancelled"])
                }
            }
        } catch let error as AgentRPCError {
            showChangedPlan()
            #if canImport(Security)
            if isOnGo { goFailedAt = Date() }
            askGoPlan()
            #endif
            if Self.isAuthRequired(error) { throw AgentChatError.notSignedIn(AgentChatText.line(error.message)) }
            throw error.chatError
        }
        let reason = (answer?.object?["stopReason"] as? String).flatMap(AgentChatStopReason.init(rawValue:)) ?? .endTurn
        let freshTurn: (tokens: AgentChatUsage.Tokens?, models: [AgentChatUsage.ModelTokens])
        if let object = answer?.object {
            freshTurn = AgentChatUsageParsing.promptAnswerTokens(object)
            changeUsage { AgentChatUsageParsing.applyPromptAnswer(object, to: &$0) }
        } else {
            freshTurn = (nil, [])
        }
        continuation.yield(.turnUsage(tokens: freshTurn.tokens, models: freshTurn.models))
        // (PR 2) OpenCode answers one of its commands before it runs (`AgentOpenCodeFollow`): follow the run.
        var ended = reason
        if reason == .endTurn, turnShown == 0, info.name == "OpenCode", let name = Self.commandName(content), name != "compact",
           listedCommands.contains(name.lowercased()) {
            ended = await followOpenCode(since: sentAt - 1000)
        }
        showChangedPlan()
        continuation.yield(.turnEnded(ended))
        askAntigravityUsage()
        #if canImport(Security)
        askGoPlan()
        #endif
        return ended
    }

    /// The name of the command a message is ("/review …"), or nil.
    private nonisolated static func commandName(_ content: [AgentChatContent]) -> String? {
        guard case .text(let text)? = content.first else { return nil }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("/") else { return nil }
        let word = trimmed.dropFirst().prefix { !$0.isWhitespace }
        return word.isEmpty || word.contains("/") ? nil : String(word)
    }

    /// Reads OpenCode's session until the command's run ends (`idle`), sending what it does as this turn's events.
    private func followOpenCode(since: Double) async -> AgentChatStopReason {
        guard let sessionID else { return .endTurn }
        var seen = AgentOpenCodeFollow.Seen()
        let started = Date()
        var failures = 0
        while !closed, Date().timeIntervalSince(started) < AgentOpenCodeFollow.longest {
            // Stop: OpenCode's own end ("interrupted") is waited for a moment, then the turn ends without it.
            if followStopped {
                let stoppedAt = followStoppedAt ?? Date()
                followStoppedAt = stoppedAt
                if Date().timeIntervalSince(stoppedAt) > AgentOpenCodeFollow.stopGrace { return .cancelled }
            }
            let read = AgentOpenCodeFollow.Read()
            followRead = read
            // Once stopped, a read waits only as long as the stop's grace has left.
            let timeout = followStoppedAt.map { max(0.5, AgentOpenCodeFollow.stopGrace - Date().timeIntervalSince($0)) } ?? AgentOpenCodeFollow.readTimeout
            let messages = await AgentOpenCodeFollow.messages(program: launch.executable, environment: launch.environment,
                                                             folder: launch.workingDirectory, session: sessionID, read: read,
                                                             timeout: timeout)
            followRead = nil
            if let messages {
                failures = 0
                let step = AgentOpenCodeFollow.run(from: messages, since: since, seen: &seen)
                for event in step.events { continuation.yield(event) }
                if let outcome = step.outcome {
                    if outcome == "interrupted" || followStopped { return .cancelled }
                    if outcome != "succeeded" {
                        let said = step.error.map { AgentChatText.line($0) } ?? "OpenCode couldn't finish the command (\(AgentChatText.line(outcome)))."
                        continuation.yield(.failed(said))
                        #if canImport(Security)
                        if isOnGo { goFailedAt = Date() }  // (asked at the turn's end)
                        #endif
                    }
                    return .endTurn
                }
            } else if !followStopped {
                failures += 1
                if failures >= 3 {
                    continuation.yield(.notice("OpenCode ran the command on its own and didn't send its answer here. Reopen the chat to see it."))
                    return .endTurn
                }
            }
            // Stopped: read again at once (OpenCode's "interrupted" end is all that's waited for, `stopGrace` at most;
            // a quarter second apart so a read that fails at once doesn't spin).
            let pause = followStopped ? .milliseconds(250) : AgentOpenCodeFollow.pause(after: Date().timeIntervalSince(started))
            try? await Task.sleep(for: pause)
        }
        return followStopped ? .cancelled : .endTurn
    }

    /// (2026-12-17, queueing) Messages steered in as a second `session/prompt` (`promptDuringTurn`), oldest first: each
    /// one's answer, awaited by `prompt` in turn.
    private var followUps: [Task<AgentJSON?, Error>] = []
    /// `cancel()` came in this turn (a follow-up refused then ends the turn as stopped).
    private var cancelAsked = false

    /// Antigravity's `agy acp` takes a second `session/prompt` into the running turn (its changelog: "steering a running
    /// turn by sending another prompt"; probed 2026-12-17). It advertises no `_session/steering`.
    nonisolated static func steersWithAPrompt(agentName: String?) -> Bool {
        guard let name = agentName?.lowercased() else { return false }
        return name.contains("antigravity")
    }

    /// (2026-12-17, queueing) `_session/steering` {sessionId, prompt, _meta.steering.idleBehavior "promptRequired"}: the
    /// agent answers `injected` (it reads the message at its next step) or `promptRequired` (no turn runs; nothing was
    /// sent). Anything else (an error, an old adapter) is a refusal: the message waits for the turn's end.
    public func steer(_ content: [AgentChatContent]) async -> AgentChatSteerOutcome {
        guard let sessionID, let info, !closed else { return .refused(nil) }
        guard info.steering == .steeringRequest || info.steering == .promptDuringTurn else { return .refused(nil) }
        guard turnRunning else { return .noTurnRunning }
        guard !cancelAsked else { return .noTurnRunning }
        let blocks = content.map { Self.block($0, embedded: info.acceptsEmbeddedContext, images: info.acceptsImages) }
        if info.steering == .promptDuringTurn {
            let params: [String: Any] = ["sessionId": sessionID, "prompt": blocks]
            let sending = AgentJSON(params)
            // (Review) Strongly held, so the task runs on this actor and the prompts go out in the order steered.
            followUps.append(Task { try await self.followUp(sending) })
            return .joinedTurn
        }
        do {
            let answer = try await call("_session/steering", [
                "sessionId": sessionID, "prompt": blocks,
                "_meta": ["steering": ["idleBehavior": "promptRequired"]],
            ], timeout: Self.steerTimeout)
            switch answer?.object?["outcome"] as? String {
            case "injected": return .joinedTurn
            case "promptRequired": return .noTurnRunning
            default: return .refused(nil)
            }
        } catch let error as AgentRPCError {
            return .refused(AgentChatText.line(error.message))
        } catch {
            return .refused(nil)
        }
    }

    nonisolated static let steerTimeout: TimeInterval = 20

    private func followUp(_ params: AgentJSON) async throws -> AgentJSON? {
        try await channel.request("session/prompt", params.object ?? [:], timeout: nil)
    }

    public func respond(to requestID: String, with answer: AgentChatPermissionAnswer) async {
        if var asked = questionRuns.removeValue(forKey: requestID) {
            let step = asked.run.take(answer)
            guard step != .ask else { return askNext(asked) }
            channel.reply(to: asked.id, result: AgentChatQuestionForms.elicitationResult(asked.fields, answers: asked.run.answers,
                                                                                         cancelled: step == .cancelled))
            return
        }
        guard let waiting = permissions.removeValue(forKey: requestID) else { return }
        let outcome: [String: Any]
        switch answer {
        case .selected(let optionID) where waiting.options.contains(optionID):
            outcome = ["outcome": "selected", "optionId": optionID]
        default:
            outcome = ["outcome": "cancelled"]
        }
        channel.reply(to: waiting.id, result: ["outcome": outcome])
    }

    public func cancel() async {
        if turnRunning { cancelAsked = true }
        for (key, waiting) in permissions {
            channel.reply(to: waiting.id, result: ["outcome": ["outcome": "cancelled"]])
            permissions[key] = nil
        }
        cancelQuestions()
        if turnRunning {
            followStopped = true
            if followStoppedAt == nil { followStoppedAt = Date() }
            followRead?.abort()
        }
        if let sessionID { channel.notify("session/cancel", ["sessionId": sessionID]) }
    }

    public func close() async {
        closed = true
        followRead?.abort()
        for (_, waiting) in permissions { channel.reply(to: waiting.id, result: ["outcome": ["outcome": "cancelled"]]) }
        permissions.removeAll()
        cancelQuestions()
        await channel.close()
        // The consumer sees `.exited` and finishes the events; wait for it so `close()` returns with the stream ended.
        await consumer?.value
        if !exitedEmitted { finishEvents(status: nil) }
        #if canImport(Security)
        await OpenCodePayLook.shared.unfollow(ObjectIdentifier(self))
        #endif
    }

    // MARK: Requests

    private func call(_ method: String, _ params: [String: Any], timeout: TimeInterval?) async throws -> AgentJSON? {
        do {
            return try await channel.request(method, params, timeout: timeout)
        } catch let error as AgentChatError where error == .closed {
            if AgentChatText.looksSignedOut(channel.process.stderrTail) {
                throw AgentChatError.notSignedIn(AgentChatText.line(channel.process.stderrTail.split(separator: "\n").last.map(String.init) ?? "Not signed in."))
            }
            throw error
        }
    }

    private nonisolated static func isAuthRequired(_ error: AgentRPCError) -> Bool {
        error.code == -32000 || AgentChatText.looksSignedOut(error.message)
    }

    private func authenticateWithKey() async throws -> Bool {
        // Only a key Aere delivered: the person's own variables are left to the agent, as in Terminal.
        let hasKey = launch.deliveredKeyVariable.map { launch.environment[$0]?.isEmpty == false } ?? false
        guard hasKey, let methodID = keyMethodID else { return false }
        do {
            _ = try await call("authenticate", ["methodId": methodID], timeout: Self.requestTimeout)
            return true
        } catch {
            return false
        }
    }

    nonisolated static func block(_ content: AgentChatContent, embedded: Bool, images: Bool = false) -> [String: Any] {
        switch content {
        case .text(let text):
            return ["type": "text", "text": text]
        case .resource(let uri, let title, let mimeType, let text):
            if embedded {
                return ["type": "resource", "resource": ["uri": uri, "mimeType": mimeType, "text": text]]
            }
            return ["type": "text", "text": "[\(title)] (\(uri))\n\(text)"]
        case .attachment(let file):
            // An image the agent can see goes inline; a small text file as an embedded resource; anything else as a
            // link to the copy in the chat's folder (every ACP agent takes `resource_link`).
            if file.isImage, images, let data = file.imageData {
                return ["type": "image", "mimeType": file.mimeType, "data": data.base64EncodedString(),
                        "uri": file.fileURL.absoluteString]
            }
            if embedded, let text = file.text {
                return ["type": "resource", "resource": ["uri": file.fileURL.absoluteString, "mimeType": file.mimeType, "text": text]]
            }
            var link: [String: Any] = ["type": "resource_link", "uri": file.fileURL.absoluteString, "name": file.name, "mimeType": file.mimeType]
            if !file.isFolder { link["size"] = file.byteCount }
            return link
        }
    }

    // MARK: Incoming (in order, one at a time)

    private func handle(_ message: AgentRPCMessage) async {
        switch message {
        case .response(let id, let result, let error):
            channel.complete(id: id, result: result, error: error)
        case .notification(let method, let params):
            if method == "session/update" { sessionUpdate(params.object ?? [:]) }
            if method == "_claude/sdkMessage" { claudeMessage(params.object ?? [:]) }
            if method == "quota/status_update" { quotaPushes += 1; adoptQuota(params) }
            if method == "auth/status_update" { accountPushes += 1; adoptAccount(params) }
        case .request(let id, let method, let params):
            await serverRequest(id: id, method: method, params: params.object ?? [:])
        case .invalid(let reason):
            continuation.yield(.failed(AgentChatText.line(reason)))
        case .oversize:
            continuation.yield(.failed("The agent sent a line longer than 8 MiB; it was dropped."))
        case .exited(let status):
            let tail = channel.process.stderrTail
            channel.failAll(AgentChatError.closed)
            if !closed, AgentChatText.looksSignedOut(tail), sessionID == nil {
                continuation.yield(.failed("Not signed in: " + AgentChatText.line(tail.split(separator: "\n").last.map(String.init) ?? "")))
            }
            permissions.removeAll()
            questionRuns.removeAll()
            finishEvents(status: status)
        }
    }

    private func finishEvents(status: Int32?) {
        guard !exitedEmitted else { return }
        exitedEmitted = true
        continuation.yield(.exited(status))
        continuation.finish()
    }

    private func serverRequest(id: AgentJSON, method: String, params: [String: Any]) async {
        switch method {
        case "session/request_permission":
            permissionRequest(id: id, params)
        case "elicitation/create":
            // (Decision cards) A form: its questions, one card each; anything Aere can't show (a URL, no fields) is declined.
            guard let fields = AgentChatQuestionForms.fields(fromElicitation: params) else {
                return channel.reply(to: id, result: ["action": "decline"])
            }
            guard permissions.count + questionRuns.count < Self.maxPendingPermissions else {
                return channel.reply(to: id, result: ["action": "cancel"])
            }
            askNext((id, fields, "form-\(askRun)-\(nextPermission)", AgentChatQuestionRun(fields.map(\.question))))
        case "fs/read_text_file":
            guard let sandbox else { return channel.replyError(to: id, code: -32601, message: "File access isn't enabled for this chat.") }
            guard let path = params["path"] as? String else { return channel.replyError(to: id, code: -32602, message: "path is required.") }
            do {
                let text = try sandbox.read(path: path, line: params["line"] as? Int, limit: params["limit"] as? Int)
                channel.reply(to: id, result: ["content": text])
            } catch let refusal as AgentChatFileSandbox.Refusal {
                channel.replyError(to: id, code: -32602, message: refusal.message)
            } catch {
                channel.replyError(to: id, code: -32603, message: "The file couldn't be read.")
            }
        case "fs/write_text_file":
            guard let sandbox else { return channel.replyError(to: id, code: -32601, message: "File access isn't enabled for this chat.") }
            guard let path = params["path"] as? String, let content = params["content"] as? String else {
                return channel.replyError(to: id, code: -32602, message: "path and content are required.")
            }
            do {
                try sandbox.write(path: path, content: content)
                channel.reply(to: id, result: NSNull())
            } catch let refusal as AgentChatFileSandbox.Refusal {
                channel.replyError(to: id, code: -32602, message: refusal.message)
            } catch {
                channel.replyError(to: id, code: -32603, message: "The file couldn't be written.")
            }
        default:
            channel.replyError(to: id, code: -32601, message: "Method not found: \(method).")
        }
    }

    /// (Decision cards) The form's question as a card.
    private func askNext(_ asked: (id: AgentJSON, fields: [AgentChatQuestionForms.Field], form: String, run: AgentChatQuestionRun)) {
        let key = "q-\(askRun)-\(nextPermission)"
        nextPermission += 1
        questionRuns[key] = asked
        continuation.yield(.permissionRequest(.asking(asked.run.current, id: key, form: asked.form)))
    }

    private func cancelQuestions() {
        for (_, asked) in questionRuns {
            channel.reply(to: asked.id, result: AgentChatQuestionForms.elicitationResult(asked.fields, answers: asked.run.answers, cancelled: true))
        }
        questionRuns.removeAll()
    }

    private func permissionRequest(id: AgentJSON, _ params: [String: Any]) {
        let toolObject = params["toolCall"] as? [String: Any] ?? [:]
        var options: [AgentChatPermissionRequest.Option] = (params["options"] as? [[String: Any]] ?? []).compactMap {
            guard let optionID = $0["optionId"] as? String else { return nil }
            return .init(id: optionID, name: AgentChatText.line(($0["name"] as? String) ?? optionID),
                         // One that doesn't say may be one that lasts.
                         kind: ($0["kind"] as? String) ?? "allow_always")
        }
        guard !options.isEmpty, permissions.count < Self.maxPendingPermissions else {
            channel.reply(to: id, result: ["outcome": ["outcome": "cancelled"]])
            return
        }
        let toolID = (toolObject["toolCallId"] as? String) ?? "tool-\(askRun)-\(nextPermission)"
        forgetEnded(toolID)
        var call = merged(toolID, from: toolObject)
        // (Plan card) A plan that isn't all here can only be refused.
        if call.plan != nil, call.isInputCut { options.removeAll { !$0.kind.hasPrefix("reject") } }
        if call.title.isEmpty { call.title = "Tool call" }
        let key = "perm-\(askRun)-\(nextPermission)"
        nextPermission += 1
        permissions[key] = (id, Set(options.map(\.id)))
        continuation.yield(.permissionRequest(AgentChatPermissionRequest(id: key, toolCall: call, options: options)))
    }

    // MARK: Usage (Inkwell)

    /// Changes what the chat knows about usage; the pane hears of it only when something changed.
    private func changeUsage(_ change: (inout AgentChatUsage) -> Void) {
        var next = usage
        change(&next)
        guard next != usage else { return }
        usage = next
        continuation.yield(.usage(next))
    }

    /// The account's limits and name, asked once per session in the background (a slow answer holds nothing up).
    /// A slow answer never replaces an update the agent pushed while it was on its way.
    private func askForAccountUsage() {
        #if canImport(Security)
        followSignIns()
        askWhoPays()
        askGoPlan()
        #endif
        if offersQuota {
            let pushes = quotaPushes
            Task { [weak self] in
                guard let self, let answer = try? await self.call("quota/status", [:], timeout: Self.requestTimeout) else { return }
                await self.adoptQuota(answer, ifNoPushSince: pushes)
            }
        }
        if offersAuthStatus {
            let pushes = accountPushes
            Task { [weak self] in
                guard let self, let answer = try? await self.call("auth/status", [:], timeout: Self.requestTimeout) else { return }
                await self.adoptAccount(answer, ifNoPushSince: pushes)
            }
        }
    }

    private var quotaPushes = 0
    private var accountPushes = 0

    private func adoptQuota(_ json: AgentJSON, ifNoPushSince pushes: Int? = nil) {
        if let pushes, pushes != quotaPushes { return }
        guard let pools = AgentChatUsageParsing.quotaPools(json.object) else { return }
        changeUsage { $0.pools = pools }
    }

    private func adoptAccount(_ json: AgentJSON, ifNoPushSince pushes: Int? = nil) {
        if let pushes, pushes != accountPushes { return }
        let account = AgentChatUsageParsing.account(json.object)
        let pay = AgentPay.claude(json.object, variables: launch.setVariables, saved: launch.savedKeyVariables)
        changeUsage {
            $0.accountLabel = account.label
            // (It calls a token from the environment a subscription.)
            $0.isSubscription = pay?.isPerUse == true && account.isSubscription == true ? false : account.isSubscription
        }
        changePay { self.pay = pay }
    }

    // MARK: What pays

    /// Its settings with what pays on each model.
    private var paidOptions: [AgentChatConfigOption] {
        if let openCodePay { return configOptions.map { $0.paid(openCodePay.pay) } }
        return pay.map { pay in configOptions.map { $0.paid { _ in pay } } } ?? configOptions
    }

    private func changePay(_ change: () -> Void) {
        let before = paidOptions
        change()
        let now = paidOptions
        if now != before { continuation.yield(.configOptions(now)) }
    }

    #if canImport(Security)
    /// OpenCode says it only to its own local service (`OpenCodePayLook`). Asked when a session begins, when somebody signs in or out here,
    /// and when it lists models of someone new.
    private func askWhoPays() {
        guard info?.name == "OpenCode", launch.arguments.first == "acp", !isAskingWhoPays, !closed else { return }
        isAskingWhoPays = true
        let launch = launch
        Task { [weak self] in
            let found = await OpenCodePayLook.shared.pay(for: launch)
            await self?.adopt(found)
        }
    }

    private func adopt(_ found: OpenCodePay?) {
        isAskingWhoPays = false
        guard !closed else { return }
        // (Nil: what it said before a sign-out doesn't count any more.)
        knownProviders = listedProviders
        changePay { openCodePay = found }
    }

    private var listedProviders: Set<String> { Set(configOptions.first(where: \.isModel)?.choices.compactMap { OpenCodePay.provider(of: $0.value) } ?? []) }

    private func signInsChanged() {
        guard !closed, sessionID != nil else { return }
        askWhoPays()
        askGoPlan()
    }

    /// How much of OpenCode's Go plan is used (`OpenCodeGoLook`), in a chat on one of its models: with another one its limits don't count.
    private func askGoPlan() {
        guard info?.name == "OpenCode", launch.arguments.first == "acp", !closed else { return }
        guard isOnGo else { return changeUsage { ($0.pools, $0.hasNoPools, $0.isSubscription) = ([], true, nil) } }
        // (The cost it says is each token at its list price, which nobody pays here.)
        changeUsage { $0.isSubscription = true }
        guard !isAskingGoPlan else { return }
        isAskingGoPlan = true
        let launch = launch, since = goFailedAt
        Task { [weak self] in
            let found = await OpenCodeGoLook.shared.plan(program: launch.executable, environment: launch.environment, workingDirectory: launch.workingDirectory, since: since)
            await self?.adopt(found, since: since)
        }
    }

    private func adopt(_ found: OpenCodeGoPlan?, since: Date) {
        isAskingGoPlan = false
        guard !closed, isOnGo else { return }
        if let found { changeUsage { ($0.pools, $0.hasNoPools) = (found.pools, found.pools.isEmpty) } }
        if goFailedAt > since { askGoPlan() }
    }

    private var isOnGo: Bool { configOptions.first(where: \.isModel).flatMap { OpenCodePay.provider(of: $0.currentValue) } == OpenCodePay.goID }

    private func followSignIns() {
        guard info?.name == "OpenCode" else { return }
        let id = ObjectIdentifier(self)
        Task { [weak self] in await OpenCodePayLook.shared.follow(id) { [weak self] in await self?.signInsChanged() } }
    }
    #endif

    /// It lists models of somebody new: a sign-in that Aere didn't see, in Terminal. Or it didn't say the last time.
    private func noticeNewProviders() {
        #if canImport(Security)
        guard openCodePay != nil else { return askWhoPays() }
        guard !listedProviders.isSubset(of: knownProviders) else { return }
        knownProviders = listedProviders
        Task { [weak self] in
            await OpenCodePayLook.shared.forget()
            await self?.askWhoPays()
        }
        #endif
    }

    /// The plan Antigravity says the chat runs on ("Google AI Pro"), from its session answer.
    private func adoptAntigravityTier(_ answer: [String: Any]) {
        // (With a key of the person's own the plan it is signed in with doesn't pay.)
        guard launch.signInKey == nil, let tier = AgentChatUsageParsing.antigravityTier(answer) else { return }
        changeUsage { $0.accountLabel = tier }
        changePay { pay = .antigravity(tier: tier) }
    }

    /// Antigravity's own `/usage` (agy 1.5.31+), only when the agent lists it: asked once the command shows up and after
    /// each reply, at most once a minute. It runs in a side session of its own, opened once per chat and always reused (agy writes
    /// a small store for every session it opens, and ACP can't remove it), never in the chat, so the chat's history and
    /// the agent's context don't change; agy answers it without the model, and a session with no model turn isn't kept in
    /// its list. Aere reads only what agy prints.
    private func askAntigravityUsage() {
        guard sessionID != nil, Self.isAntigravity(info?.name), listedCommands.contains("usage"), !usageAsking, !closed,
              usageAskedAt.map({ Date().timeIntervalSince($0) >= 60 }) ?? true else { return }
        usageAsking = true
        usageAskedAt = Date()
        let cwd = sessionCwd ?? FileManager.default.temporaryDirectory.path
        Task { [weak self] in await self?.runAntigravityUsage(cwd: cwd) }
    }

    private func runAntigravityUsage(cwd: String) async {
        defer { usageAsking = false; usageReading = false; usageAnswer = "" }
        let id: String
        if let open = usageSessionID {
            id = open
        } else {
            guard let opened = try? await call("session/new", ["cwd": cwd, "mcpServers": [Any]()], timeout: Self.requestTimeout),
                  let new = opened.object?["sessionId"] as? String, !new.isEmpty else { return }
            usageSessionID = new
            id = new
        }
        usageAnswer = ""
        usageReading = true
        let prompt: [[String: Any]] = [["type": "text", "text": "/usage"]]
        let answered = (try? await call("session/prompt", ["sessionId": id, "prompt": prompt], timeout: Self.requestTimeout)) != nil
        usageReading = false
        // No answer (an error, or slow past the time limit): stop that check and keep the session for the next one, so a
        // failing check never opens a new session (and a new file) each time.
        guard answered else { channel.notify("session/cancel", ["sessionId": id]); return }
        guard let pools = AgentChatUsageParsing.antigravityQuota(usageAnswer) else { return }
        changeUsage { $0.pools = pools }
    }

    nonisolated static func isAntigravity(_ name: String?) -> Bool {
        name?.range(of: "antigravity", options: .caseInsensitive) != nil
    }

    // MARK: session/update

    private func sessionUpdate(_ params: [String: Any]) {
        if let usageSessionID, (params["sessionId"] as? String) == usageSessionID {
            let update = params["update"] as? [String: Any]
            if usageReading, update?["sessionUpdate"] as? String == "agent_message_chunk", let text = Self.text(of: update?["content"]),
               usageAnswer.utf8.count + text.utf8.count <= 64 * 1024 {
                usageAnswer += text
            }
            return
        }
        guard (params["sessionId"] as? String) == sessionID || sessionID == nil,
              let update = params["update"] as? [String: Any], let kind = update["sessionUpdate"] as? String else { return }
        // (2026-12-29) What a helper writes and thinks is for the agent that sent it, not part of the answer. Only its steps are shown.
        if Self.isByHelper(update), !["tool_call", "tool_call_update"].contains(kind) { return }
        switch kind {
        case "agent_message_chunk":
            if let text = Self.text(of: update["content"]), !text.isEmpty {
                turnShown += 1
                // Another message than the last words': two that follow each other would read as one sentence.
                if let id = update["messageId"] as? String {
                    if let before = writtenMessage, before != id { continuation.yield(.messageEnded) }
                    writtenMessage = id
                }
                continuation.yield(.messageChunk(text))
            } else if let media = AgentChatMedia.block(update["content"]) {
                turnShown += 1
                continuation.yield(.media(media))
            }
        case "user_message_chunk":
            // Only a reopened session's replay carries these (the person's own earlier messages).
            showChangedPlan()
            if let text = Self.text(of: update["content"]), !text.isEmpty { continuation.yield(.userMessageChunk(text)) }
        case "agent_thought_chunk":
            if let text = Self.text(of: update["content"]), !text.isEmpty {
                turnShown += 1
                continuation.yield(.thoughtChunk(text))
            }
        case "tool_call":
            turnShown += 1
            let id = (update["toolCallId"] as? String) ?? UUID().uuidString
            forgetEnded(id)
            let call = merged(id, from: update)
            continuation.yield(.toolCall(call))
            recordTasksIfAny(from: update, call: call)
            showWrittenPlan(id, update)
        case "tool_call_update":
            guard let id = update["toolCallId"] as? String else { return }
            let call = merged(id, from: update)
            continuation.yield(.toolCallUpdate(call))
            recordTasksIfAny(from: update, call: call)
            showWrittenPlan(id, update)
        case "config_option_update":
            let updated = AgentChatConfigParsing.options(update["configOptions"])
            guard !updated.isEmpty else { return }
            configOptions = keepingLegacy(updated)
            if !isChangingFolders { continuation.yield(.configOptions(paidOptions)) }
            noticeNewProviders()
            #if canImport(Security)
            askGoPlan()
            #endif
        case "current_mode_update":
            guard let mode = (update["currentModeId"] as? String) ?? (update["modeId"] as? String),
                  let index = configOptions.firstIndex(where: { $0.id == AgentChatConfigParsing.legacyModeID })
                    ?? configOptions.firstIndex(where: { $0.category == "mode" && !$0.isBoolean }),
                  configOptions[index].choices.contains(where: { $0.value == mode }) else { return }
            let optionID = configOptions[index].id
            guard picksOnTheirWay[optionID]?.isEmpty ?? true else { return }
            guard configOptions[index].currentValue != mode else { return }
            configOptions[index].currentValue = mode
            if !isChangingFolders { continuation.yield(.configOptions(paidOptions)) }
        case "available_commands_update":
            let commands: [AgentChatCommand] = (update["availableCommands"] as? [[String: Any]] ?? []).filter {
                !skillsLeftOut.contains($0["name"] as? String ?? "")
            }.prefix(100).compactMap {
                guard let name = $0["name"] as? String, !name.isEmpty else { return nil }
                let hint = ($0["input"] as? [String: Any])?["hint"] as? String
                return AgentChatCommand(name: AgentChatText.line(name), description: AgentChatText.line(($0["description"] as? String) ?? ""),
                                        hint: hint.map(AgentChatText.line))
            }
            let hadUsage = listedCommands.contains("usage")
            listedCommands = Set(commands.map { $0.name.lowercased() })
            continuation.yield(.commands(commands))
            if !hadUsage { askAntigravityUsage() }
        case "session_info_update":
            // (Agents send it for other facts of the session too: then it has no title.)
            if let title = AgentChatSessionParsing.title(update["title"]) { continuation.yield(.title(title)) }
        case "usage_update":
            changeUsage { AgentChatUsageParsing.applyUsageUpdate(update, to: &$0) }
        case "plan":
            let rawEntries = (update["entries"] as? [[String: Any]] ?? [])
            let entries = taskTracker.applyPlanUpdate(rawEntries)
            continuation.yield(.plan(entries))
        default:
            break
        }
    }

    /// Single authoritative ACP task state tracker (native `plan` entries + completed task tool calls).
    private var taskTracker = ACPTaskTracker()

    /// Extracts native task updates from ACP tool calls without changing how the harness runs.
    /// Tool identity is preserved across updates; mutations apply only once completed so failed calls never alter the checklist.
    private func recordTasksIfAny(from update: [String: Any], call: AgentChatToolCall) {
        if let updated = taskTracker.applyToolUpdate(update, call: call) {
            continuation.yield(.plan(AgentTaskItem.toPlanEntries(updated)))
        }
    }

    /// (Plan card) Antigravity writes its plan into a file of its own, marked as waiting for the person's word, and its answer
    /// only links to that file; it asks for no permission, the person approves by writing back. The plan is shown as
    /// part of the answer, whole, as soon as the call has it: its end can come after more of the answer. If what was
    /// written in the end is something else, that is shown too.
    ///
    /// After the person's word it often changes that file instead (`edit_file`: `Target` and `Replacement`, no `Content`). The
    /// whole new plan is then in the diff of the call's end, which comes in the middle of a sentence, and more changes can
    /// follow: the last one is shown when the answer ends.
    private func showWrittenPlan(_ id: String, _ update: [String: Any]) {
        guard let call = toolCalls[id] else { return }
        let input = update["rawInput"] as? [String: Any]
        let isPlan = (input?["ArtifactMetadata"] as? [String: Any])?["RequestFeedback"] as? Bool == true
        if input?["Content"] != nil { planEdits.remove(id) } else if isPlan { planEdits.insert(id) }
        if planEdits.contains(id) {
            let changes = (update["content"] as? [[String: Any]] ?? []).filter { ($0["type"] as? String) == "diff" }
            guard call.status == .completed, changes.count == 1, let written = Self.plan(changes[0]["newText"]) else { return }
            changedPlan = Self.shown(written)
            return
        }
        guard isPlan, shownPlans[id] == nil || call.status == .completed, let written = Self.plan(input?["Content"]) else { return }
        let plan = Self.shown(written)
        guard plan != shownPlans[id] else { return }
        shownPlans[id] = plan
        changedPlan = nil
        showPlan(plan)
    }

    private func showChangedPlan() {
        guard let plan = changedPlan else { return }
        changedPlan = nil
        showPlan(plan)
    }

    private func showPlan(_ plan: String) {
        turnShown += 1
        continuation.yield(.messageEnded)
        continuation.yield(.messageChunk(plan))
        continuation.yield(.messageEnded)
    }

    private nonisolated static func shown(_ plan: (text: String, isCut: Bool)) -> String {
        plan.text + (plan.isCut ? "\n\n**The plan goes on in its file, too long to show here.**" : "")
    }

    private nonisolated static func text(of content: Any?) -> String? {
        guard let object = content as? [String: Any], (object["type"] as? String) == "text" else { return nil }
        return object["text"] as? String
    }

    /// An id used again after its call ended is another call: nothing of the old one stays.
    private func forgetEnded(_ id: String) {
        guard let old = toolCalls[id], [.completed, .failed].contains(old.status) else { return }
        toolCalls[id] = AgentChatToolCall(id: id, title: "", kind: "other", status: .pending)
        shownPlans[id] = nil
        planEdits.remove(id)
        taskTracker.forget(id)
    }

    /// The message the agent's last words belong to, where the agent says it (OpenCode and Claude Code do).
    private var writtenMessage: String?

    /// OpenCode and Claude Code send what the agent's helpers do in the agent's own session, with their mark on it.
    private nonisolated static func isByHelper(_ update: [String: Any]) -> Bool {
        guard let meta = update["_meta"] as? [String: Any] else { return false }
        return meta["opencode/child-session"] is [String: Any]
            || ((meta["claudeCode"] as? [String: Any])?["parentToolUseId"] as? String)?.isEmpty == false
    }

    /// The tool call with `id` after applying the fields `update` carries (updates carry only what changed).
    private func merged(_ id: String, from update: [String: Any]) -> AgentChatToolCall {
        var call = toolCalls[id] ?? AgentChatToolCall(id: id, title: "", kind: "other", status: .pending)
        if let title = update["title"] as? String { call.title = AgentChatText.line(title) }
        // (Review) Two are Aere's own words on a card (`RemoteHostCard`): no agent calls its step that.
        if let kind = update["kind"] as? String { call.kind = ["held", "plan"].contains(kind) ? "other" : kind }
        // (Claude Code) A helper it sends, and which steps are a helper's.
        if let claude = (update["_meta"] as? [String: Any])?["claudeCode"] as? [String: Any] {
            if let tool = claude["toolName"] as? String { call.isHelper = ["Agent", "Task"].contains(tool) }
            if let helper = claude["parentToolUseId"] as? String, !helper.isEmpty { call.helper = String(helper.prefix(200)) }
        }
        if Self.isByHelper(update) { call.isByHelper = true }
        if call.kind != "switch_mode" { call.plan = nil }
        switch update["status"] as? String {
        case "pending": call.status = .pending
        case "in_progress": call.status = .inProgress
        case "completed": call.status = .completed
        case "failed": call.status = .failed
        default: break
        }
        if var input = update["rawInput"] as? [String: Any], call.kind == "switch_mode", let plan = Self.plan(input["plan"]) {
            // (Plan card) Its own field: in `detail` a plan above 4 KB would be cut, and approved unread.
            input["plan"] = nil
            let rest = input.isEmpty ? nil : AgentChatText.compactJSON(input, limit: AgentChatToolCall.maxPlanCharacters + 1)
            call.isInputCut = plan.isCut || (rest?.count ?? 0) > AgentChatToolCall.maxPlanCharacters
            call.plan = plan.text + (call.isInputCut ? "\n\n**There is more, too long to show here, so it can't be approved here. Ask for a shorter plan.**" : "")
            call.detail = rest.map { String($0.prefix(AgentChatToolCall.maxPlanCharacters)) }
            call.input = nil
        } else {
            if update["rawInput"] is [String: Any] { call.plan = nil }
            call.take(input: update["rawInput"])
        }
        // (Friendly steps) The agent's own words for the step, when its input has them (Claude Code, OpenCode and Copilot
        // shell calls carry a `description`, Antigravity's a `toolSummary`); nothing is asked of the agent for it.
        if let input = update["rawInput"] as? [String: Any],
           let words = (input["description"] as? String) ?? (input["toolSummary"] as? String) {
            let line = AgentChatText.line(words)
            call.summary = line.isEmpty ? nil : String(line.prefix(AgentChatToolCall.maxSummaryCharacters))
        }
        // (Claude Code sends its plan as the call's content too.)
        if let output = Self.outputText(update), call.plan == nil || Self.plan(output)?.text != call.plan { call.output = String(output.prefix(16 * 1024)) }
        let media = AgentChatMedia.blocks((update["content"] as? [[String: Any]] ?? []).compactMap { $0["type"] as? String == "content" ? $0["content"] : nil })
        if !media.isEmpty { call.media = media }
        let diffs = Self.diffs(update)
        if !diffs.kept.isEmpty || diffs.isCut {
            call.diffs = diffs.kept
            call.areChangesCut = diffs.isCut
            if diffs.isMissing { call.goesFurther = true }
        }
        if let locations = update["locations"] as? [[String: Any]] {
            if locations.count > 20 || locations.contains(where: { !($0["path"] is String) }) { call.goesFurther = true }
            call.paths = locations.prefix(20).compactMap { $0["path"] as? String }.map { String($0.prefix(1024)) }
        }
        if toolCalls[id] == nil {
            toolOrder.append(id)
            if toolOrder.count > Self.maxTrackedToolCalls {
                let gone = toolOrder.removeFirst()
                toolCalls[gone] = nil
                shownPlans[gone] = nil
                planEdits.remove(gone)
                taskTracker.forget(gone)
            }
        }
        toolCalls[id] = call
        return call
    }

    /// `value` as a plan to show: nil when there are no words in it.
    private nonisolated static func plan(_ value: Any?) -> (text: String, isCut: Bool)? {
        guard let text = (value as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
        guard text.count > AgentChatToolCall.maxPlanCharacters else { return (text, false) }
        return (String(text.prefix(AgentChatToolCall.maxPlanCharacters)), true)
    }

    /// `isMissing`: a file it changes isn't in `kept`.
    private nonisolated static func diffs(_ update: [String: Any]) -> (kept: [AgentChatDiff], isCut: Bool, isMissing: Bool) {
        let all = (update["content"] as? [[String: Any]] ?? []).filter { ($0["type"] as? String) == "diff" }
        var kept: [AgentChatDiff] = [], isCut = all.count > AgentChatToolCall.maxDiffs
        for diff in all.prefix(AgentChatToolCall.maxDiffs) {
            guard let path = diff["path"] as? String, let new = diff["newText"] as? String else {
                isCut = true
                continue
            }
            let fitted = AgentChatDiff.fitting(path: String(path.prefix(1024)), old: diff["oldText"] as? String, new: new)
            kept.append(fitted.diff)
            isCut = isCut || fitted.isCut
        }
        return (kept, isCut, kept.count < all.count)
    }

    private nonisolated static func outputText(_ update: [String: Any]) -> String? {
        var parts: [String] = []
        for item in update["content"] as? [[String: Any]] ?? [] {
            switch item["type"] as? String {
            case "content":
                if let text = text(of: item["content"]) { parts.append(text) }
            case "diff":
                if let path = item["path"] as? String { parts.append("Changed \(path)") }
            case "terminal":
                parts.append("(terminal)")
            default:
                break
            }
        }
        if parts.isEmpty, let raw = update["rawOutput"] { return AgentChatText.compactJSON(raw, limit: 16 * 1024) }
        return parts.isEmpty ? nil : parts.joined(separator: "\n")
    }
}

/// Single authoritative ACP task checklist tracker (shared between `ACPClient` and unit tests).
/// - Preserves canonical tool identity (`_meta.claudeCode.toolName` / `name`) per `call.id` across metadata-free follow-up updates.
/// - Applies tool call mutations only on `call.status == .completed`, so failed or incomplete tool calls never alter the checklist.
/// - Preserves native `id` and `activeForm` fields on ACP `plan` entries.
nonisolated public struct ACPTaskTracker {
    public private(set) var tasks: [AgentTaskItem] = []
    private var toolNames: [String: String] = [:]
    /// Bounded, already-parsed task operation cached for open task tool calls so status-only completions
    /// and completions that repeat `rawInput` share the exact same single execution path and can never diverge.
    private var pendingOps: [String: PendingTaskOp] = [:]
    private static let maxPendingOps = 50

    private enum PendingTaskOp {
        case replace([AgentTaskItem])
        case taskCreate(title: String, status: AgentTaskItem.Status, detail: String?, explicitID: String?)
        case taskUpdate(id: String, status: AgentTaskItem.Status?, isDeleted: Bool, title: String?, detail: String?)
    }

    public init() {}

    public mutating func forget(_ callID: String) {
        toolNames[callID] = nil
        pendingOps[callID] = nil
    }

    public mutating func applyPlanUpdate(_ rawEntries: [[String: Any]]) -> [AgentChatPlanEntry] {
        var seen: Set<String> = []
        let entries: [AgentChatPlanEntry] = rawEntries.prefix(AgentTaskItem.maxItems).compactMap { entry in
            guard let text = entry["content"] as? String else { return nil }
            let status: AgentChatPlanEntry.Status
            switch entry["status"] as? String {
            case "in_progress": status = .inProgress
            case "completed": status = .completed
            default: status = .pending
            }
            let rawID = (entry["id"] as? String).flatMap { $0.isEmpty ? nil : AgentTaskItem.boundedID($0) }
            let id = rawID.map { AgentTaskItem.uniqueID($0, seen: &seen) }
            let activeForm = (entry["activeForm"] as? String)
                .map { AgentTaskItem.cleanLine($0, limit: AgentTaskItem.maxDetailCharacters) }
                .flatMap { $0.isEmpty ? nil : $0 }
            return AgentChatPlanEntry(id: id, content: String(text.prefix(500)), status: status,
                                      priority: entry["priority"] as? String, activeForm: activeForm)
        }
        tasks = AgentTaskItem.fromPlan(entries)
        return entries
    }

    /// Returns the updated checklist only when a completed non-helper task tool call changed `tasks`.
    public mutating func applyToolUpdate(_ update: [String: Any], call: AgentChatToolCall) -> [AgentTaskItem]? {
        // Remember canonical tool identity on the first event that carries it (even if display title is friendly text).
        if let metaTool = ((update["_meta"] as? [String: Any])?["claudeCode"] as? [String: Any])?["toolName"] as? String, !metaTool.isEmpty {
            toolNames[call.id] = metaTool
        } else if let explicitName = update["name"] as? String, !explicitName.isEmpty {
            toolNames[call.id] = explicitName
        }

        if call.isByHelper {
            if call.status == .completed || call.status == .failed {
                toolNames[call.id] = nil
                pendingOps[call.id] = nil
            }
            return nil
        }

        if call.status == .failed {
            toolNames[call.id] = nil
            pendingOps[call.id] = nil
            return nil
        }

        let currentName = toolNames[call.id] ?? call.title
        if call.status != .completed {
            if let rawInput = update["rawInput"] as? [String: Any],
               let op = Self.parseOp(rawInput, toolName: currentName) {
                if pendingOps[call.id] == nil, pendingOps.count >= Self.maxPendingOps,
                   let victim = pendingOps.keys.first {
                    pendingOps[victim] = nil
                }
                pendingOps[call.id] = op
            }
            return nil
        }

        // Completed: both repeated-rawInput and status-only completions execute through the exact same `PendingTaskOp`.
        let resolvedName = toolNames.removeValue(forKey: call.id) ?? call.title
        let cachedOp = pendingOps.removeValue(forKey: call.id)
        let op: PendingTaskOp?
        if let rawInput = update["rawInput"] as? [String: Any] {
            op = Self.parseOp(rawInput, toolName: resolvedName)
        } else if let cachedOp {
            op = cachedOp
        } else if let json = call.input ?? call.detail,
                  let data = json.data(using: .utf8),
                  let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] {
            op = Self.parseOp(object, toolName: resolvedName)
        } else {
            op = nil
        }
        guard let op, let updated = apply(op, output: call.output), updated != tasks else { return nil }
        tasks = updated
        return updated
    }

    private func apply(_ op: PendingTaskOp, output: String?) -> [AgentTaskItem]? {
        switch op {
        case .replace(let items):
            return items
        case .taskCreate(let title, let status, let detail, let explicitID):
            var raw: [String: Any] = ["subject": title, "status": status.rawValue]
            if let detail { raw["activeForm"] = detail }
            if let explicitID { raw["id"] = explicitID }
            return AgentTaskItem.normalize(toolName: "TaskCreate", rawInput: raw, output: output, existing: tasks)
        case .taskUpdate(let id, let status, let isDeleted, let title, let detail):
            var raw: [String: Any] = ["taskId": id]
            if isDeleted {
                raw["status"] = "deleted"
            } else if let status {
                raw["status"] = status.rawValue
            }
            if let title { raw["subject"] = title }
            if let detail { raw["activeForm"] = detail }
            return AgentTaskItem.normalize(toolName: "TaskUpdate", rawInput: raw, output: output, existing: tasks)
        }
    }

    /// Parses `rawInput` once into a bounded, typed `PendingTaskOp` matching `AgentTaskItem.normalize` exactly.
    /// No raw JSON dictionaries, unbounded strings, or non-scalar objects are ever retained.
    private static func parseOp(_ rawInput: [String: Any], toolName: String) -> PendingTaskOp? {
        let lower = toolName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let tail = lower.split(whereSeparator: { ":./ ".contains($0) }).last.map(String.init) ?? lower
        let canonical: String? = ["todowrite", "taskcreate", "taskupdate", "update_steps", "update_plan"].first {
            lower == $0 || tail == $0 || lower.hasPrefix($0 + " ")
        }
        guard let canonical else { return nil }

        switch canonical {
        case "todowrite", "update_steps", "update_plan":
            return AgentTaskItem.normalize(toolName: canonical, rawInput: rawInput).map(PendingTaskOp.replace)
        case "taskcreate":
            let rawTitle = (rawInput["subject"] as? String)
                ?? (rawInput["title"] as? String)
                ?? (rawInput["content"] as? String)
                ?? (rawInput["description"] as? String)
            guard let rawTitle else { return nil }
            let title = AgentTaskItem.cleanLine(rawTitle)
            guard !title.isEmpty else { return nil }
            let status = AgentTaskItem.parseStatus(rawInput["status"] as? String) ?? .pending
            let detail = (rawInput["activeForm"] as? String)
                .map { AgentTaskItem.cleanLine($0, limit: AgentTaskItem.maxDetailCharacters) }
                .flatMap { $0.isEmpty ? nil : $0 }
            let explicitID = boundedScalarID(rawInput["id"])
            return .taskCreate(title: title, status: status, detail: detail, explicitID: explicitID)
        case "taskupdate":
            // Exact precedence match with `AgentTaskItem.normalize`: `??` stops at a present blank/non-scalar higher-priority key.
            guard let id = boundedScalarID(rawInput["taskId"] ?? rawInput["task_id"] ?? rawInput["id"]) else { return nil }
            let rawStatus = rawInput["status"] as? String
            if let rawStatus, AgentTaskItem.parseStatus(rawStatus) == nil {
                return .taskUpdate(id: id, status: nil, isDeleted: true, title: nil, detail: nil)
            }
            let updatedStatus = rawStatus.flatMap(AgentTaskItem.parseStatus)
            let updatedTitle = ((rawInput["subject"] as? String) ?? (rawInput["title"] as? String) ?? (rawInput["content"] as? String))
                .map { AgentTaskItem.cleanLine($0) }
                .flatMap { $0.isEmpty ? nil : $0 }
            let updatedDetail = (rawInput["activeForm"] as? String)
                .map { AgentTaskItem.cleanLine($0, limit: AgentTaskItem.maxDetailCharacters) }
                .flatMap { $0.isEmpty ? nil : $0 }
            return .taskUpdate(id: id, status: updatedStatus, isDeleted: false, title: updatedTitle, detail: updatedDetail)
        default:
            return nil
        }
    }

    private static func boundedScalarID(_ raw: Any?) -> String? {
        if let s = raw as? String {
            let trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : AgentTaskItem.boundedID(trimmed)
        }
        if let n = raw as? Int { return String(n) }
        if let n = raw as? NSNumber { return AgentTaskItem.boundedID(n.stringValue) }
        return nil
    }
}
