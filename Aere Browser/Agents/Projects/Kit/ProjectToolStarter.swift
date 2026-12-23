//
//  ProjectToolStarter.swift
//  Aere Browser
//
//  (Project tools, 2026-12-22) Between a project's tools and the agents that use them.
//
//    1. A chat's agent starts: `servers(for:beside:)` gives it one MCP server per tool that is on. Each is Aere's own
//       helper, `aere project-tool <id>`, with the chat's key, exactly as Aere's own server is given to it.
//    2. The agent starts that helper, which asks Aere for the tool (`answer(_:)`, wire mode "tool"). Aere answers only when
//       the key is an open chat's, that chat is in a project with this tool turned on, and the helper runs under that
//       chat's own agent program. The answer has the tool's keys in it, once, over the socket.
//    3. The helper becomes the program, or relays to the web address (aere/HelperProjectTool.swift).
//
//  "Check" in the card does the same with a tool that isn't saved yet: Aere starts the helper itself with a one-time key
//  (as `browser_script` does), then asks the tool for its list, as an agent would.
//

import AereAgentKit
import Foundation
import Security

/// What the bridge sends back to `aere project-tool`: what to start, or why not.
nonisolated enum ProjectToolAnswer: Equatable, Sendable {
    case launch(ProjectToolLaunch, name: String)
    /// `needsSignIn`: the person has to sign in again before it goes on.
    case refused(String, needsSignIn: Bool = false)

    var line: [String: Any] {
        switch self {
        case .launch(let launch, let name): ["launch": launch.object, "name": name]
        case .refused(let why, let needsSignIn): ["error": ["code": needsSignIn ? ProjectToolLaunch.signInOverCode : "refused", "message": why]]
        }
    }
}

@MainActor
enum ProjectToolStarter {
    /// (Tests) The environment tools are checked in, instead of the login shell's.
    static var testEnvironment: [String: String]?

    private static func environment() async -> [String: String] {
        if let testEnvironment { return testEnvironment }
        return await AgentPaneLauncher.shared.toolEnvironment()
    }

    // MARK: For an agent

    /// The project's tools as MCP servers for one chat. `server` is Aere's own for that chat (its key is reused: a new one
    /// would end the first). Empty outside a project.
    static func servers(for project: UUID?, beside server: AgentChatMCPServer) -> [AgentChatMCPServer] {
        guard let project else { return [] }
        return ProjectKit.tools(in: project).filter(\.isOn).map { tool in
            AgentChatMCPServer(name: tool.serverName, command: server.command, arguments: ["project-tool", tool.id.uuidString.lowercased()],
                               environment: server.environment)
        }
    }

    /// The answer to a helper that came with chat `sessionID`'s key and asks for tool `id`. `problem`: the helper started it
    /// before and it didn't work (a web address that refused the key); there is nothing to start this time. `refused`: it runs, and the
    /// tool wouldn't have that sign-in any more; the answer has the next.
    static func answer(tool id: String, problem: ProjectToolWebBridge.Problem? = nil, refused: String? = nil, session sessionID: AgentSessionID) async -> ProjectToolAnswer {
        guard let project = ProjectSpaces.allChats.first(where: { $0.sessionID == sessionID })?.projectSpaceID,
              let id = UUID(uuidString: id), let tool = ProjectKit.tool(id, in: project) else {
            return .refused("This tool isn't in the project any more.")
        }
        guard tool.isOn else { return .refused("\(tool.name) is turned off in this project.") }
        func refuse(_ why: String, wantsSignIn: Bool = false) -> ProjectToolAnswer {
            ProjectKit.note(count: nil, problem: why, startsClearIt: true, of: tool.id, in: project)
            tell(sessionID, "\(tool.name) couldn't start: \(why)\(wantsSignIn ? signInWords : "") This chat goes on without it.")
            return .refused("\(tool.name) couldn't start: \(why)")
        }
        if let problem {
            let why = ProjectToolCheck.line(problem.why, secrets: [])
            guard let signIn = problem.signIn, tool.isWeb else { return refuse(why) }
            ProjectKit.noteSignIn(signIn, of: id, in: project)
            guard problem.isOpen else { return refuse(why, wantsSignIn: true) }
            tell(sessionID, "\(tool.name): \(why)\(signInWords)")
            return .refused(why)
        }
        let store = ProjectKit.keys, deadline = ContinuousClock.now + keyWait
        guard let keys = tool.keyNames.isEmpty ? [:] : await inTime(deadline, { await store.keys(of: id, project: project) }) else {
            return refuse("Aere couldn't read its key from your Keychain.")
        }
        let recipe = tool.plugin?.recipe
        if let missing = tool.keyNames.first(where: { (keys[$0] ?? "").isEmpty && recipe?.optional?.contains($0) != true }) {
            return refuse("Its \(recipe?.addressName == missing ? "address" : "key") \(missing) is missing.")
        }
        let path = await environment()["PATH"], places: ProjectToolRecipe.Places?
        do { places = try await ProjectPlugins.places(for: tool, in: project) } catch { return refuse(error.localizedDescription) }
        guard var launch = tool.launch(keys: keys, searchPath: path, places: places) else { return refuse(unreadable(tool)) }
        do {
            let found = await inTime(deadline) { () -> Result<ProjectToolLaunch?, any Error>? in
                do { return .success(try await signedIn(launch, tool, in: project, refused: refused)) } catch { return .failure(error) }
            }
            guard let found else { throw ProjectToolSignInError.failed("Your sign-in couldn’t be renewed in time.") }
            if let signedIn = try found.get() {
                launch = signedIn
            } else if refused != nil {
                return .refused("\(tool.name) wants you to sign in again.", needsSignIn: true)
            }
        } catch {
            // (Of a tool that runs, the helper says what came of it.)
            if refused != nil {
                if case ProjectToolSignInError.signedOut = error { return .refused(error.localizedDescription, needsSignIn: true) }
                return .refused("\(tool.name): your sign-in couldn’t be renewed just now. Try again in a little while. (\(error.localizedDescription))")
            }
            if case ProjectToolSignInError.signedOut = error { return refuse(error.localizedDescription, wantsSignIn: true) }
            return refuse(error.localizedDescription)
        }
        if case .program(let command, _, _, _, _) = launch, ProjectToolLaunch.program(command, searchPath: path) == nil {
            return refuse(missingProgram(command))
        }
        // (Everything above waited: the chat may have ended, or the tool been removed or turned off meanwhile.)
        guard AgentSessionManager.shared.sessions[sessionID] != nil, ProjectKit.tool(id, in: project)?.isOn == true else {
            return .refused("This tool isn't in the project any more.")
        }
        ProjectKit.noteStart(of: id, in: project)
        return .launch(launch, name: tool.name)
    }

    /// For the keys and the sign-in together: with the time the tool then has to answer (`ProjectToolWebBridge.helloSilence`), as long as
    /// some agents wait. (Tests may shorten it.)
    static var keyWait: Duration = .seconds(10)

    /// What `work` gives, or nil when that isn't soon: macOS may be asking to unlock the Keychain while nobody is there, and the agent
    /// is waiting for its tool.
    private static func inTime<T: Sendable>(_ deadline: ContinuousClock.Instant, _ work: @escaping @MainActor () async -> T?) async -> T? {
        await withCheckedContinuation { continuation in
            var waiting: CheckedContinuation<T?, Never>? = continuation
            func finish(_ value: T?) {
                waiting?.resume(returning: value)
                waiting = nil
            }
            Task { @MainActor in finish(await work()) }
            Task { @MainActor in
                try? await Task.sleep(until: deadline, clock: .continuous)
                finish(nil)
            }
        }
    }

    private static let signInWords = " You can in the project’s Context tab."

    /// `launch` with the person's sign-in; nil: there is none, or its headers already say who asks.
    private static func signedIn(_ launch: ProjectToolLaunch, _ tool: ProjectTool, in project: UUID, refused: String? = nil) async throws -> ProjectToolLaunch? {
        guard case .web(let url, var headers, _) = launch, !headers.keys.contains(where: { $0.lowercased() == "authorization" }),
              let account = try await ProjectToolSignIn.account(for: tool, at: url, in: project, refused: refused) else { return nil }
        headers["Authorization"] = account.header
        return .web(url: url, headers: headers, signIn: account.stamp)
    }

    private static var told: [AgentSessionID: Set<String>] = [:]

    /// Says it in the chat, once.
    private static func tell(_ sessionID: AgentSessionID, _ text: String) {
        guard told[sessionID, default: []].insert(text).inserted else { return }
        if told.count > 64 { told = told.filter { AgentSessionManager.shared.sessions[$0.key] != nil } }
        ProjectSpaces.allChats.first { $0.sessionID == sessionID }?.showNote(text, isProblem: true)
    }

    nonisolated static func missingProgram(_ command: String) -> String {
        "There is no program called \((command as NSString).lastPathComponent) on this Mac."
    }

    // MARK: Checking one

    nonisolated static let checkKeyPrefix = "aere_toolcheck_"
    private static var checks: [String: ProjectToolAnswer] = [:]

    nonisolated static func isCheckKey(_ key: String?) -> Bool { key?.hasPrefix(checkKeyPrefix) == true }

    /// The launch a one-time check key stands for; the key is spent.
    static func takeCheck(_ key: String?) -> ProjectToolAnswer? { key.flatMap { checks.removeValue(forKey: $0) } }

    nonisolated struct Checked: Equatable, Sendable {
        /// The names of the tools it has.
        var tools: [String] = []
        /// Why it couldn't start or answer, in a sentence.
        var problem: String?
        /// (Project sign-in) Signing in would solve it.
        var signIn: ProjectToolSignInChallenge?
    }

    /// (Tests) Stands in for a real start.
    static var testCheck: ((ProjectTool, [String: String]) async -> Checked)?
    /// A first `npx` or `uvx` start downloads the tool.
    static var checkTimeout: TimeInterval = 90

    private static func unreadable(_ tool: ProjectTool) -> String { tool.isWeb ? "Its address isn't one Aere can use." : "What it runs can't be read." }

    /// Starts `tool` with `keys` as an agent would, asks what it can do, and stops it again. `project`: whose sign-in it is reached with.
    static func check(_ tool: ProjectTool, keys: [String: String], places: ProjectToolRecipe.Places? = nil, in project: UUID? = nil) async -> Checked {
        if let testCheck { return await testCheck(tool, keys) }
        let environment = await environment()
        guard let launch = tool.launch(keys: keys, searchPath: environment["PATH"], places: places) else {
            return Checked(problem: unreadable(tool))
        }
        if case .program(let command, _, _, _, _) = launch, ProjectToolLaunch.program(command, searchPath: environment["PATH"]) == nil {
            return Checked(problem: missingProgram(command))
        }
        guard let project else { return await start(launch, tool, secrets: Array(keys.values), environment) }
        // (A helper that checks can't ask for the next sign-in: its key is spent. So that is done here, once.)
        var refused: String?, found = Checked()
        for _ in 0..<2 {
            let signedIn: ProjectToolLaunch?
            do { signedIn = try await self.signedIn(launch, tool, in: project, refused: refused) } catch {
                if case ProjectToolSignInError.signedOut = error { return Checked(problem: error.localizedDescription, signIn: found.signIn ?? .init()) }
                return Checked(problem: error.localizedDescription)
            }
            guard case .web(_, let headers, let stamp?)? = signedIn, let signedIn else {
                return refused == nil ? await start(launch, tool, secrets: Array(keys.values), environment) : found
            }
            found = await start(signedIn, tool, secrets: Array(keys.values) + Array(headers.values), environment)
            guard found.signIn?.wantsMore == false else { break }
            refused = stamp
        }
        return found
    }

    /// Has Aere's own helper start it, with a one-time key.
    private static func start(_ launch: ProjectToolLaunch, _ tool: ProjectTool, secrets: [String], _ environment: [String: String]) async -> Checked {
        let helper = AgentBridgePeerRule.embeddedHelperURL
        guard let socket = AgentBridgeServer.shared.socketPath, FileManager.default.isExecutableFile(atPath: helper.path) else {
            return Checked(problem: "Agents are switched off. Turn them on in Settings ▸ AI Agents.")
        }
        var bytes = [UInt8](repeating: 0, count: 32)
        guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else {
            return Checked(problem: "Aere couldn't start it.")
        }
        let key = checkKeyPrefix + bytes.map { String(format: "%02x", $0) }.joined()
        checks[key] = .launch(launch, name: tool.name)
        defer { checks[key] = nil }
        var own = environment.filter { !$0.key.hasPrefix("AERE_") }
        own[AgentClientTokens.environmentName] = key
        own["AERE_HELPER_NO_LAUNCH"] = "1"
        let program = AgentChatLaunch(protocolKind: .acp, executable: helper,
                                      arguments: ["--socket", socket, "project-tool", tool.id.uuidString.lowercased()],
                                      environment: own, workingDirectory: URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true))
        return await ProjectToolCheck.run(program, secrets: secrets, timeout: checkTimeout)
    }

    static func resetForTests() {
        testEnvironment = nil
        testCheck = nil
        checkTimeout = 90
        keyWait = .seconds(10)
        checks = [:]
        told = [:]
    }
}

/// Talks to a tool just long enough to list what it can do: `initialize`, then `tools/list`.
nonisolated enum ProjectToolCheck {
    static let maxPages = 20

    /// Cancelling the task (the card was closed) stops the program at once.
    static func run(_ launch: AgentChatLaunch, secrets: [String], timeout: TimeInterval) async -> ProjectToolStarter.Checked {
        let channel = AgentRPCChannel(sendsVersionMember: true)
        return await withTaskCancellationHandler {
            await ask(channel, launch, secrets: secrets, timeout: timeout)
        } onCancel: {
            Task.detached { await channel.close() }
        }
    }

    private static func ask(_ channel: AgentRPCChannel, _ launch: AgentChatLaunch, secrets: [String],
                            timeout: TimeInterval) async -> ProjectToolStarter.Checked {
        guard !Task.isCancelled else { return .init(problem: "It was stopped.") }
        do {
            try channel.start(launch)
        } catch {
            return .init(problem: "Aere couldn't start it.")
        }
        // (Cancelled just before it started: that close had nothing to stop yet.)
        if Task.isCancelled { await channel.close() }
        let reader = Task.detached {
            for await message in channel.messages {
                switch message {
                case .response(let id, let result, let error): channel.complete(id: id, result: result, error: error)
                // A server may ask its client things (roots, a ping): a check has nothing to offer but an answer.
                case .request(let id, let method, _):
                    if method == "ping" { channel.reply(to: id, result: [String: Any]()) }
                    else { channel.replyError(to: id, code: -32601, message: "Not available while Aere checks the tool.") }
                case .exited: channel.failAll(AgentChatError.closed)
                case .notification, .invalid, .oversize: break
                }
            }
            channel.failAll(AgentChatError.closed)
        }
        let deadline = Date().addingTimeInterval(timeout)
        var checked = ProjectToolStarter.Checked()
        do {
            let hello = try await channel.request("initialize", [
                "protocolVersion": "2025-11-25", "capabilities": [String: Any](),
                "clientInfo": ["name": "Aere Browser", "version": "1"],
            ], timeout: timeout)
            if let why = hello?.object?[ProjectToolLaunch.problemKey] as? String {
                checked.problem = line(why, secrets: secrets)
                checked.signIn = ProjectToolSignInChallenge(object: hello?.object?[ProjectToolLaunch.signInKey])
            } else {
                channel.notify("notifications/initialized", nil)
                checked.tools = try await list(channel, until: deadline)
                if checked.tools.isEmpty { checked.problem = "It started, but it has no tools." }
            }
        } catch {
            // (The program's last words arrive a moment after it goes.)
            if case .closed = error as? AgentChatError { try? await Task.sleep(for: .milliseconds(200)) }
            checked = .init(problem: problem(error, errors: channel.process.stderrTail, secrets: secrets, timeout: timeout),
                            signIn: (error as? AgentRPCError)?.signIn)
        }
        await channel.close()
        reader.cancel()
        return checked
    }

    private static func list(_ channel: AgentRPCChannel, until deadline: Date) async throws -> [String] {
        var names: [String] = []
        var cursor: String?
        for _ in 0..<maxPages {
            let answer = try await channel.request("tools/list", cursor.map { ["cursor": $0] } ?? [:], timeout: max(5, deadline.timeIntervalSinceNow))
            names += (answer?.object?["tools"] as? [[String: Any]] ?? []).compactMap { $0["name"] as? String }
            cursor = (answer?.object?["nextCursor"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            if cursor == nil { break }
        }
        return names
    }

    /// One sentence for the card.
    static func problem(_ error: Error, errors: String, secrets: [String], timeout: TimeInterval) -> String {
        switch error {
        case let error as AgentRPCError:
            let said = line(error.message, secrets: secrets)
            return said.isEmpty ? "It answered with an error." : said
        case AgentChatError.timedOut:
            return "It didn't answer within \(Int(timeout)) seconds."
        default:
            let said = lastWords(errors).map { line($0, secrets: secrets) } ?? ""
            return said.isEmpty ? "It stopped right after it started." : "It stopped right after it started: \(said)"
        }
    }

    /// The line of a crashed program's output that says most: the last one naming an error, else the last one.
    static func lastWords(_ text: String) -> String? {
        let lines = text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && !$0.hasPrefix("at ") && !$0.hasPrefix("npm notice") && $0.contains(where: \.isLetter) }
        return lines.last { $0.range(of: "error|invalid|missing|required|denied|unauthorized|not found", options: [.regularExpression, .caseInsensitive]) != nil }
            ?? lines.last
    }

    /// Short, on one line, and without any key the tool may have printed.
    static func line(_ text: String, secrets: [String]) -> String {
        var text = text
        for secret in secrets.flatMap({ [$0] + $0.split(separator: " ").map(String.init) }) where secret.count >= 6 {
            text = text.replacingOccurrences(of: secret, with: "•••")
        }
        return AgentAttentionCaption.singleLine(text, limit: 200)
    }
}
