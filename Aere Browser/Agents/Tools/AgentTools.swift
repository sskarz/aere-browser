//
//  AgentTools.swift
//  Aere Browser
//
//  (PR MCP servers & skills, 2026-12-17) "Tools & skills": the MCP servers and skills each agent really has, in plain
//  words, read and changed through the agent's OWN command line where it has one, else its own config file in its own
//  format. Aere never keeps a list of its own: what the sheet shows is what the agent itself would use in Terminal.
//
//    Claude Code  `claude mcp list` (status) + its config files read-only (scope), `claude mcp add/remove/login`
//    Codex        `codex mcp list --json`, `codex mcp add/remove/login`
//    Antigravity  `agy mcp list`, `agy mcp add/remove` (no sign-in command)
//    OpenCode     its config files (`opencode mcp list` only lists servers its running service has connected),
//                 `opencode mcp add [--global]`; no remove command, so Aere removes the entry from its config file,
//                 editing only that entry's bytes (`AgentToolsConfigEdit`)
//
//  Plugins, and what is on or off for every chat: `Agents/Plugins` (`AgentPluginsHarness`).
//
//  Skills are folders with a SKILL.md in each agent's skills folders (`AgentToolsSkills`).
//
//  This file: the model (`AgentToolsServer`, `AgentToolsDraft`), the harness protocol, where each agent's program is
//  (`AgentToolsServices`), and the small process runner (`AgentToolsCLI`) every harness uses.
//

import AppKit
import Darwin
import Foundation

// MARK: - Model

/// Where a server or skill applies, in the agent's own terms.
nonisolated enum AgentToolsScope: String, Sendable, Equatable, CaseIterable {
    /// The agent's user scope: every folder.
    case everywhere
    /// This project only, private to the person (Claude Code's "local", OpenCode's project config).
    case project
    /// This project, shared with everyone who has it (Claude Code's `.mcp.json`, Codex's `.codex/config.toml`).
    case projectShared
    /// From the person's account (Claude Code's claude.ai connectors).
    case account
    /// Came with a plugin the agent installed.
    case plugin

    var words: String {
        switch self {
        case .everywhere: "Everywhere"
        case .project: "This project"
        case .projectShared: "This project · shared"
        case .account: "From your account"
        case .plugin: "From a plugin"
        }
    }
}

/// One MCP server an agent has.
nonisolated struct AgentToolsServer: Sendable, Equatable, Identifiable {
    enum Status: Sendable, Equatable {
        case connected
        case needsSignIn
        case failed(String?)
        case disabled
        /// A project's `.mcp.json` server the person hasn't said yes or no to yet.
        case pendingApproval
        case notChecked
        case unknown

        var words: String {
            switch self {
            case .connected: "Connected"
            case .needsSignIn: "Needs sign-in"
            case .failed(let why): why.map { "Couldn't connect: \($0)" } ?? "Couldn't connect"
            case .disabled: "Turned off"
            case .pendingApproval: "Waiting for your OK"
            case .notChecked: "Checked when a chat starts"
            case .unknown: ""
            }
        }

        /// The accessibility value of a row's status.
        var value: String {
            switch self {
            case .connected: "connected"
            case .needsSignIn: "needsSignIn"
            case .failed: "failed"
            case .disabled: "disabled"
            case .pendingApproval: "pending"
            case .notChecked: "notChecked"
            case .unknown: "unknown"
            }
        }
    }

    var name: String
    /// What it runs ("npx -y @foo/server"), or the address it connects to.
    var target: String
    var isRemote: Bool
    var scope: AgentToolsScope
    var status: Status = .unknown
    /// Why Aere can't remove it here, and where to do it instead (nil: removable here).
    var managedElsewhere: String?
    /// (OpenCode) The config file that lists it, and where in that file (`mcp.servers.<name>` or `mcp.<name>`): it is
    /// removed there and nowhere else.
    var sourceFile: URL?
    var sourcePath: [String]?

    var id: String { scope.rawValue + "/" + name }
    var isRemovable: Bool { managedElsewhere == nil }

    /// "Runs npx -y @foo/server" / "Connects to https://…".
    var targetLine: String {
        if target.isEmpty { return "" }
        return isRemote ? "Connects to \(target)" : "Runs \(target)"
    }
}

/// A server the person is about to add.
nonisolated struct AgentToolsDraft: Sendable, Equatable {
    var name: String
    /// What they typed: a command line, or an http(s) address.
    var commandOrURL: String
    var scope: AgentToolsScope
    /// (Project tools, part 3) Its environment variables, or headers for an address: only when a project's tool goes back to
    /// an agent's own settings. They are on that agent's command line while it saves them, as when typed in Terminal.
    var keys: [String: String] = [:]

    var trimmedName: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }
    var trimmedTarget: String { commandOrURL.trimmingCharacters(in: .whitespacesAndNewlines) }
    var isURL: Bool {
        let lower = trimmedTarget.lowercased()
        return (lower.hasPrefix("https://") || lower.hasPrefix("http://")) && !trimmedTarget.contains(" ")
    }

    /// The command and its arguments, split as a shell would (quotes and backslashes; nothing is expanded).
    var words: [String] { AgentToolsDraft.split(trimmedTarget) }

    /// `keys` as an agent's command takes them: `flag`, then the name and the value.
    func keyWords(_ flag: String, _ between: String) -> [String] {
        keys.sorted { $0.key < $1.key }.flatMap { [flag, $0.key + between + $0.value] }
    }

    /// What is wrong with it, in one sentence (nil: it can be added).
    func problem(existing: [AgentToolsServer]) -> String? {
        let name = trimmedName
        if name.isEmpty { return "Give it a name." }
        if name.range(of: "^[A-Za-z0-9][A-Za-z0-9_.-]*$", options: .regularExpression) == nil {
            return "Use letters, numbers, dashes, dots or underscores in the name."
        }
        if trimmedTarget.isEmpty { return "Type the command it runs, or its address." }
        if !isURL, words.isEmpty { return "Type the command it runs, or its address." }
        if existing.contains(where: { $0.name == name && ($0.scope == scope || scope == .everywhere) }) {
            return "There's already a server called \(name)."
        }
        return nil
    }

    /// Shell-like word splitting: spaces separate words; '…' and "…" keep them together; \ escapes the next character.
    static func split(_ line: String) -> [String] {
        var words: [String] = []
        var current = ""
        var inWord = false
        var quote: Character?
        var escaped = false
        for char in line {
            if escaped {
                // In double quotes a backslash only escapes $ ` " \ (as in a shell): "\d+" stays \d+.
                if quote == "\"" && !"$`\"\\".contains(char) { current.append("\\") }
                current.append(char); escaped = false; inWord = true; continue
            }
            if char == "\\" && quote != "'" { escaped = true; inWord = true; continue }
            if let open = quote {
                if char == open { quote = nil } else { current.append(char) }
                continue
            }
            if char == "'" || char == "\"" { quote = char; inWord = true; continue }
            if char.isWhitespace {
                if inWord { words.append(current); current = ""; inWord = false }
                continue
            }
            current.append(char)
            inWord = true
        }
        if inWord { words.append(current) }
        return words
    }

    /// A word as a terminal would need it typed (quoted only when it must be).
    static func shellQuoted(_ word: String) -> String {
        if word.isEmpty { return "''" }
        let plain = word.unicodeScalars.allSatisfy { CharacterSet.alphanumerics.contains($0) || "-_./=:@%+,".unicodeScalars.contains($0) }
        return plain ? word : "'" + word.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}

/// A command a harness runs: its program's own words (the agent's program is added in front by the runner).
nonisolated struct AgentToolsCommand: Sendable, Equatable {
    var arguments: [String]
    /// Where it runs (the project folder for a project scope).
    var folder: URL?
}

// MARK: - The harness

/// One agent's MCP servers and skills, through its own command line or config files.
nonisolated protocol AgentToolsHarness: Sendable {
    var kind: AgentPaneAgentKind { get }
    /// The scopes a new server can go in, the agent's own default first (`project` only when there is a project).
    func addScopes(project: URL?) -> [AgentToolsScope]
    /// Every server the agent has here.
    func servers(project: URL?) async throws -> [AgentToolsServer]
    /// (Project tools, part 3) The servers in the agent's own user-wide settings, with what they need to run
    /// elsewhere (`AgentToolsOwnServers`). Starts none of them.
    func ownServers() async throws -> [AgentToolsOwnServer]
    /// The agent's own command that adds `draft` (shown before adding, as the terminal would run it).
    func addCommand(_ draft: AgentToolsDraft, project: URL?) -> AgentToolsCommand
    func add(_ draft: AgentToolsDraft, project: URL?) async throws
    func remove(_ server: AgentToolsServer, project: URL?) async throws
    /// The agent's own sign-in for a server, when it has one (nil: `signInHelp` says where to do it).
    func signInCommand(_ server: AgentToolsServer, project: URL?) -> AgentToolsCommand?
    func signIn(_ server: AgentToolsServer, project: URL?) async throws
    /// Where to sign in when the agent has no command for it.
    func signInHelp(_ server: AgentToolsServer) -> String
    /// The program's name as typed in Terminal ("claude", "codex", "agy", "opencode").
    var programName: String { get }
}

nonisolated struct AgentToolsFailure: LocalizedError, Equatable {
    var message: String
    var errorDescription: String? { message }
    init(_ message: String) { self.message = message }
}

// MARK: - Where each agent's program is

/// An agent's own program, with the environment its chats run with.
nonisolated struct AgentToolsProgram: Sendable, Equatable {
    var executable: URL
    /// Put before the harness's own words (tests: a fake script run by python3).
    var prefix: [String] = []
    var environment: [String: String]
    /// The agent's own config folder under `home` (".claude", ".codex", ".config/opencode", ".gemini"), set by
    /// `AgentToolsServices.makeHarness`.
    var configFolder: String? = nil
    /// The home folder its config lives in (the environment's HOME).
    var home: URL {
        URL(fileURLWithPath: environment["HOME"] ?? NSHomeDirectory(), isDirectory: true)
    }

    /// Where a command with no project runs: the agent's own config folder, never the home folder itself (an agent
    /// run there reads and may look through the whole home folder: ~/Documents, ~/Desktop… and their privacy prompts).
    /// A folder of Aere's own in the temporary folder when the agent has no config folder yet.
    var workFolder: URL {
        if let configFolder {
            let own = configFolder.hasPrefix("/") ? URL(fileURLWithPath: configFolder, isDirectory: true)
                : home.appendingPathComponent(configFolder, isDirectory: true)
            var isDirectory: ObjCBool = false
            if FileManager.default.fileExists(atPath: own.path, isDirectory: &isDirectory), isDirectory.boolValue { return own }
        }
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("aere-agent-tools", isDirectory: true)
        try? FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        return scratch
    }
}

@MainActor
enum AgentToolsServices {
    /// (Tests) A harness of their own for each agent (nil: the real ones).
    static var testHarness: ((AgentPaneAgentKind) -> (any AgentToolsHarness)?)?
    /// (Tests) Where skills live instead of the home folder.
    static var testHome: URL?
    /// (Tests) Programs to run instead of the agents' own.
    static var testProgram: ((AgentPaneAgentKind) -> AgentToolsProgram?)?

    /// The agents this view is for, in the roster's order.
    nonisolated static let kinds: [AgentPaneAgentKind] = [.claude, .codex, .opencode, .antigravity]

    static func program(for kind: AgentPaneAgentKind) async -> AgentToolsProgram? {
        if let testProgram { return testProgram(kind) }
        return await AgentPaneLauncher.shared.toolsProgram(kind)
    }

    /// The harness for `kind`, or nil when the agent isn't on this Mac (or isn't one of the four).
    static func harness(for kind: AgentPaneAgentKind) async -> (any AgentToolsHarness)? {
        if let testHarness { return testHarness(kind) }
        guard kinds.contains(kind), let program = await program(for: kind) else { return nil }
        return makeHarness(kind, program: program)
    }

    nonisolated static func makeHarness(_ kind: AgentPaneAgentKind, program: AgentToolsProgram,
                                        runner: @escaping AgentToolsRunner = AgentToolsCLI.run) -> (any AgentToolsHarness)? {
        var program = program
        if program.configFolder == nil {
            switch kind {
            case .claude: program.configFolder = program.environment["CLAUDE_CONFIG_DIR"].flatMap { $0.isEmpty ? nil : $0 } ?? ".claude"
            case .codex: program.configFolder = ".codex"
            case .opencode: program.configFolder = ".config/opencode"
            case .antigravity: program.configFolder = ".gemini"
            case .copilot: break
            }
        }
        switch kind {
        case .claude: return ClaudeToolsHarness(program: program, run: runner)
        case .codex: return CodexToolsHarness(program: program, run: runner)
        case .antigravity: return AntigravityToolsHarness(program: program, run: runner)
        case .opencode: return OpenCodeToolsHarness(program: program, run: runner)
        case .copilot: return nil
        }
    }

    static var home: URL { testHome ?? URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true) }

    /// (Tests) Claude Code's config folder, as if CLAUDE_CONFIG_DIR were set.
    static var testClaudeDir: URL?

    /// Claude Code's config folder when CLAUDE_CONFIG_DIR (in the environment its chats run with) moves it; nil: ~/.claude.
    static func claudeDir() async -> URL? {
        if testHome != nil || testProgram != nil { return testClaudeDir }
        guard let dir = await program(for: .claude)?.environment["CLAUDE_CONFIG_DIR"], !dir.isEmpty else { return nil }
        return URL(fileURLWithPath: (dir as NSString).expandingTildeInPath, isDirectory: true)
    }
}

// MARK: - Running the agent's program

nonisolated struct AgentToolsRunResult: Sendable, Equatable {
    var status: Int32?
    var output: String
    var errors: String
    var timedOut = false

    var succeeded: Bool { status == 0 && !timedOut }
    /// The most useful line to show when it failed.
    var reason: String {
        if timedOut { return "it took too long" }
        let text = (errors.isEmpty ? output : errors).trimmingCharacters(in: .whitespacesAndNewlines)
        let lines = text.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        // An error line first ("Error: …"), else the first line.
        let line = lines.first { $0.lowercased().hasPrefix("error") } ?? lines.first ?? "it stopped with code \(status ?? -1)"
        return String(line.prefix(240))
    }
}

/// Runs `program` with `arguments` in `folder`, waiting at most `timeout` seconds.
typealias AgentToolsRunner = @Sendable (_ program: AgentToolsProgram, _ arguments: [String], _ folder: URL?,
                                                    _ timeout: TimeInterval) async -> AgentToolsRunResult

nonisolated enum AgentToolsCLI {
    static let listTimeout: TimeInterval = 60
    static let changeTimeout: TimeInterval = 60
    /// A plugin is fetched from the web first.
    static let installTimeout: TimeInterval = 180
    /// A sign-in waits for the person to finish in their browser.
    static let signInTimeout: TimeInterval = 600

    /// How many programs this started (tests: nothing runs while Agents are off).
    nonisolated(unsafe) private static var _launches = 0
    private static let lock = NSLock()
    static var launches: Int { lock.withLock { _launches } }
    /// What a running program is doing, for what may stop it.
    enum Kind: Sendable, Equatable {
        /// Reading the agent's servers: nobody needs it once the sheet is closed.
        case list
        /// Adding or removing a server: it runs to its end (at most `changeTimeout`), never cut off mid-write.
        case change
        /// Waiting for the person in their browser: nobody is waiting for it once the sheet is closed.
        case signIn
    }

    /// The kind of `arguments` (the words after the program's own): a sign-in has its long timeout, a list says "list".
    static func kind(of arguments: [String], timeout: TimeInterval) -> Kind {
        if timeout >= signInTimeout { return .signIn }
        if arguments.count >= 2, ["mcp", "plugin"].contains(arguments[0]), arguments[1] == "list" { return .list }
        return .change
    }

    /// Who runs what is run in this task: a sheet, which stops its own when it closes and nobody else's.
    @TaskLocal static var owner: UUID?

    /// The programs still running, by kind.
    nonisolated(unsafe) private static var running: [(process: Process, kind: Kind, owner: UUID?)] = []

    /// A sign-in still waiting for the browser (or any other of the agents' commands) ends when Aere quits, whoever started it.
    nonisolated(unsafe) private static let quitObserver: any NSObjectProtocol = NotificationCenter.default.addObserver(
        forName: NSApplication.willTerminateNotification, object: nil, queue: nil) { _ in stopAll() }

    /// (Tests) The kinds of the programs running now.
    static var runningKinds: [Kind] { lock.withLock { running.map(\.kind) } }

    /// The sheet of `owner` closed: its lists and sign-ins stop (nobody is waiting for them any more). An add or remove runs to its
    /// end, so a config is never left half written; its result is kept for the sheet (`AgentToolsSheetController`).
    static func stopOnClose(of owner: UUID) { stop(where: { $0 != .change && $1 == owner }) }

    /// Aere quits: everything stops, with whatever it started.
    static func stopAll() { stop(where: { _, _ in true }) }

    private static func stop(where matches: (Kind, UUID?) -> Bool) {
        let processes = lock.withLock { () -> [Process] in
            let stopping = running.filter { matches($0.kind, $0.owner) }.map(\.process)
            running.removeAll { matches($0.kind, $0.owner) }
            return stopping
        }
        for process in processes where process.isRunning { stop(process) }
    }

    /// How long a stopped program and what it started get to end on their own before they are killed.
    static let stopGrace: TimeInterval = 1

    /// Ends `process` and its process group (Foundation starts each program as the leader of its own group, so a
    /// server or browser helper it started goes too): asked first, then made to, a second later.
    private static func stop(_ process: Process) {
        let pid = process.processIdentifier
        guard pid > 0 else { return }
        if killpg(pid, SIGTERM) != 0 { process.terminate() }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + stopGrace) {
            if killpg(pid, SIGKILL) != 0, process.isRunning { kill(pid, SIGKILL) }
        }
    }

    static let run: AgentToolsRunner = { program, arguments, folder, timeout in
        let owner = AgentToolsCLI.owner
        _ = quitObserver
        return await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(returning: runBlocking(program, arguments, folder: folder, timeout: timeout, owner: owner))
            }
        }
    }

    private static func runBlocking(_ program: AgentToolsProgram, _ arguments: [String], folder: URL?,
                                    timeout: TimeInterval, owner: UUID?) -> AgentToolsRunResult {
        lock.withLock { _launches += 1 }
        let temp = FileManager.default.temporaryDirectory
        let outURL = temp.appendingPathComponent("aere-agent-tools-\(UUID().uuidString).out")
        let errURL = temp.appendingPathComponent("aere-agent-tools-\(UUID().uuidString).err")
        defer {
            try? FileManager.default.removeItem(at: outURL)
            try? FileManager.default.removeItem(at: errURL)
        }
        // Files, not pipes: a grandchild that outlives the program (a server it started) can't keep Aere waiting.
        guard FileManager.default.createFile(atPath: outURL.path, contents: nil, attributes: [.posixPermissions: 0o600]),
              FileManager.default.createFile(atPath: errURL.path, contents: nil, attributes: [.posixPermissions: 0o600]),
              let out = try? FileHandle(forWritingTo: outURL), let err = try? FileHandle(forWritingTo: errURL) else {
            return AgentToolsRunResult(status: nil, output: "", errors: "Aere couldn't make a temporary file.")
        }
        let process = Process()
        process.executableURL = program.executable
        process.arguments = program.prefix + arguments
        var environment = program.environment
        // No colours or prompts: the agent talks to a file, not a terminal.
        environment["NO_COLOR"] = "1"
        process.environment = environment
        process.currentDirectoryURL = folder ?? program.workFolder
        process.standardOutput = out
        process.standardError = err
        process.standardInput = FileHandle.nullDevice
        let finished = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in finished.signal() }
        do { try process.run() } catch {
            try? out.close()
            try? err.close()
            return AgentToolsRunResult(status: nil, output: "", errors: (error as NSError).localizedDescription)
        }
        let kind = Self.kind(of: arguments, timeout: timeout)
        lock.withLock { running.append((process, kind, owner)) }
        defer { lock.withLock { running.removeAll { $0.process === process } } }
        var timedOut = false
        if finished.wait(timeout: .now() + timeout) == .timedOut {
            // Its whole process group: a server it started could otherwise go on without anyone waiting for it. Asked
            // first; after the grace the group is killed whatever happened, as a child may have outlived (or ignored)
            // the ask while the program itself ended. ESRCH (nothing left in the group) is fine.
            timedOut = true
            let pid = process.processIdentifier
            let grace = Date(timeIntervalSinceNow: Self.stopGrace)
            if killpg(pid, SIGTERM) != 0 { process.terminate() }
            let ended = finished.wait(timeout: .now() + Self.stopGrace) == .success
            Thread.sleep(until: grace)
            if killpg(pid, SIGKILL) != 0, process.isRunning { kill(pid, SIGKILL) }
            if !ended { _ = finished.wait(timeout: .now() + 1) }
        }
        try? out.close()
        try? err.close()
        let output = String(decoding: ((try? Data(contentsOf: outURL)) ?? Data()).prefix(20_000_000), as: UTF8.self)
        let errors = String(decoding: ((try? Data(contentsOf: errURL)) ?? Data()).prefix(200_000), as: UTF8.self)
        return AgentToolsRunResult(status: timedOut ? nil : process.terminationStatus, output: Self.plain(output),
                                   errors: Self.plain(errors), timedOut: timedOut)
    }

    /// Drops terminal colour codes.
    static func plain(_ text: String) -> String {
        guard text.contains("\u{1B}") else { return text }
        return text.replacingOccurrences(of: "\u{1B}\\[[0-9;?]*[A-Za-z]", with: "", options: .regularExpression)
    }
}

// MARK: - Shared helpers

nonisolated enum AgentToolsFiles {
    /// Runs file and JSON work off the main thread: here a nonisolated async function runs on its caller's actor
    /// (SWIFT_APPROACHABLE_CONCURRENCY), so without this ~/.claude.json would be read and parsed on the main thread.
    @concurrent
    static func offMain<T: Sendable>(_ work: @Sendable () throws -> T) async rethrows -> T { try work() }

    /// A JSON object file (JSONC allowed), or nil when it's missing or isn't one.
    static func jsonObject(at url: URL) -> [String: Any]? {
        (try? Data(contentsOf: url)).flatMap(jsonObject(from:))
    }

    /// The same, for when a file that can't be read must not pass for an empty one: throws then. A missing or empty file is {}.
    static func ownObject(at url: URL) throws -> [String: Any] {
        guard FileManager.default.fileExists(atPath: url.path) else { return [:] }
        guard let data = try? Data(contentsOf: url) else { throw AgentToolsFailure("Aere can't open \(url.lastPathComponent).") }
        if data.allSatisfy({ [9, 10, 13, 32].contains($0) }) { return [:] }
        guard let object = jsonObject(from: data) else { throw AgentToolsFailure("Aere can't read \(url.lastPathComponent): it isn't valid JSON.") }
        return object
    }

    /// `data` as a JSON object (JSONC allowed), or nil when it isn't one.
    static func jsonObject(from data: Data) -> [String: Any]? {
        guard !data.isEmpty else { return nil }
        if let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] { return object }
        guard let scan = try? AgentConnectJSON.scan(data) else { return nil }
        return try? AgentConnectJSON.parse(scan)
    }

    /// Writes `data` over `url` in one step (a temporary file next to it, then a rename), keeping its permissions.
    /// `unchangedFrom`: the bytes the change was made from; when the file no longer holds them (changed meanwhile, by
    /// the agent or the person), nothing is written and it says so.
    static func replace(_ url: URL, with data: Data, unchangedFrom original: Data? = nil) throws {
        let manager = FileManager.default
        // A link (a dotfiles repo's) is followed: its file is replaced, the link stays.
        let target = (try? manager.destinationOfSymbolicLink(atPath: url.path)).map {
            URL(fileURLWithPath: $0, relativeTo: url.deletingLastPathComponent()).standardizedFileURL
        } ?? url
        // Written beside the file, made with its permissions from the start (a config holding keys may be 0600, and
        // must never be readable by others even for a moment), then renamed over it.
        let mode = ((try? manager.attributesOfItem(atPath: target.path)[.posixPermissions]) as? NSNumber)?.uint16Value ?? 0o644
        let temporary = target.deletingLastPathComponent()
            .appendingPathComponent(".\(target.lastPathComponent).aere-\(UUID().uuidString.prefix(8))")
        let descriptor = open(temporary.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, mode_t(mode))
        guard descriptor >= 0 else {
            throw AgentToolsFailure("Aere couldn't save \(url.lastPathComponent) (\(String(cString: strerror(errno)))).")
        }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        do {
            _ = fchmod(descriptor, mode_t(mode))  // the umask may have taken bits away
            try handle.write(contentsOf: data)
            try handle.close()
        } catch {
            try? manager.removeItem(at: temporary)
            throw AgentToolsFailure("Aere couldn't save \(url.lastPathComponent) (\(error.localizedDescription)).")
        }
        if let original, (try? Data(contentsOf: target)) != original {
            try? manager.removeItem(at: temporary)
            throw AgentToolsFailure("\(url.lastPathComponent) changed while Aere was editing it, so Aere left it as it is. Try again.")
        }
        if rename(temporary.path, target.path) != 0 {
            let code = errno
            try? manager.removeItem(at: temporary)
            throw AgentToolsFailure("Aere couldn't save \(url.lastPathComponent) (\(String(cString: strerror(code)))).")
        }
    }
}
