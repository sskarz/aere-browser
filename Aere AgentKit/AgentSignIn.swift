//
//  AgentSignIn.swift
//  AereAgentKit
//
//  (2026-12-16, "Make agent sign-in feel like a normal sign-in") Signing an agent in WITHOUT Terminal. Before this,
//  "Sign in…" wrote a `Sign in to <Agent>.command` script and opened it in Terminal, which looked like something was
//  happening behind the person's back. Now Aere asks the agent itself how it signs in and drives that sign-in from its
//  own sheet. Every sign-in is the agent's OWN, unmodified:
//
//    • `AgentACPSignIn.offer`         a short-lived connection to the agent (the program and environment its chats use)
//                                     sends ACP `initialize` with `clientCapabilities.auth.terminal: true` (and the older
//                                     `_meta["terminal-auth"]: true`), and reads the `authMethods` the agent lists:
//                                       – an "agent" method (no `type`): the agent signs in by itself when asked with
//                                         `authenticate {methodId}` (Antigravity's "Continue with Google" opens Google's
//                                         page in the browser and answers once the person finished);
//                                       – a "terminal" method (`type: "terminal"`, `args`): the agent's own program with
//                                         its launch arguments plus `args` (Claude Code's adapter: `--cli auth login
//                                         --claudeai`), which Aere runs OUT OF SIGHT (`AgentLoginCommand`), never in
//                                         Terminal;
//                                       – an older `_meta["terminal-auth"] {command, args}` (GitHub Copilot: `copilot
//                                         login`): the same, with the command it names.
//                                     `env` of a terminal method is never applied (ACP: not without the person's OK).
//    • `AgentACPSignIn.authenticate`  `authenticate {methodId}` on a fresh connection, waits (up to 10 minutes) and ends
//                                     the agent afterwards. Cancelling the task ends the agent (and its sign-in).
//    • `AgentACPSignIn.account`       `auth/status` when the agent advertises `auth.status`: who it is signed in as.
//    • `AgentLoginCommand`            one login command as a hidden child process (its own process group, like a chat):
//                                     Aere reads only the sign-in ADDRESS and a one-time CODE from what it prints (to offer
//                                     "Open the sign-in page again" and show a device code), passes a code the person
//                                     pastes to its stdin, and waits for it to exit (0 = signed in). The output is never
//                                     logged or stored.
//
//  Aere never reads, copies or stores the agent's sign-in (tokens, credential files): the agent keeps it where it always
//  does (Keychain or its own folder), so the chat, the agent in Terminal and this sheet all see the same account. That
//  is also what Antigravity's terms ask (its own sign-in, unmodified `agy`, no token reuse).
//

import Foundation

/// One way an agent offers to sign in, as it listed it.
nonisolated public struct AgentSignInMethod: Sendable, Equatable {
    nonisolated public enum Kind: Sendable, Equatable {
        /// The agent signs in by itself on `authenticate` (it opens the browser and answers when done).
        case agent
        /// Aere runs this program (the agent's own) with these arguments, out of sight.
        case command(executable: URL, arguments: [String])
    }

    public var id: String
    /// The agent's own name for it ("Continue with Google", "Claude Subscription").
    public var name: String
    /// The agent's own description, one line, or nil.
    public var detail: String?
    public var kind: Kind

    public init(id: String, name: String, detail: String?, kind: Kind) {
        self.id = id
        self.name = name
        self.detail = detail
        self.kind = kind
    }

    /// An API-key method ("gemini-api-key", "api_key"): the agent needs a key in its environment, which Aere doesn't hand
    /// out from here (keys are added under "Your own keys").
    public var isKeyMethod: Bool {
        let id = id.lowercased()
        return (id.contains("api") && id.contains("key")) || id.hasSuffix("-key") || id.hasSuffix("_key")
    }
}

/// What an agent said about signing in.
nonisolated public struct AgentSignInOffer: Sendable, Equatable {
    public var methods: [AgentSignInMethod]
    /// `agentCapabilities.auth.logout` was offered.
    public var canSignOut: Bool
    /// `agentCapabilities.auth.status` was offered (`AgentACPSignIn.account` can say who is signed in).
    public var reportsAccount: Bool

    public init(methods: [AgentSignInMethod], canSignOut: Bool, reportsAccount: Bool) {
        self.methods = methods
        self.canSignOut = canSignOut
        self.reportsAccount = reportsAccount
    }
}

/// Who an agent says it is signed in as (`auth/status`).
nonisolated public struct AgentSignInAccount: Sendable, Equatable {
    /// The account's own label ("Claude Max", "you@gmail.com").
    public var label: String
    /// Its email, when the agent gave one that isn't already the label.
    public var email: String?

    public init(label: String, email: String?) {
        self.label = label
        self.email = email
    }
}

nonisolated public enum AgentACPSignIn {
    /// How long one question (`initialize`, `auth/status`) may take.
    public static let requestTimeout: TimeInterval = 30
    /// How long a sign-in may take before it is given up (the person is in the browser meanwhile).
    public static let signInTimeout: TimeInterval = 600

    /// What Aere tells the agent it can do here: run a terminal sign-in (out of sight), in both spellings ACP has used.
    static let clientCapabilities: [String: Any] = [
        "terminal": false,
        "auth": ["terminal": true],
        "_meta": ["terminal-auth": true],
    ]

    /// The agent's sign-in methods (`initialize`). Throws `AgentChatError` when it couldn't be asked.
    public static func offer(launch: AgentChatLaunch) async throws -> AgentSignInOffer {
        try await withConnection(launch) { connection in
            let result = try await connection.initialize()
            return offer(initializeResult: result, launch: launch)
        }
    }

    /// Asks the agent to sign in with an "agent" method and waits for it. Throws `AgentSignInError` (`.denied(text)`,
    /// `.timedOut`, `.cancelled`, `.badResponse(text)`) or `AgentChatError`.
    public static func authenticate(launch: AgentChatLaunch, methodID: String, timeout: TimeInterval = signInTimeout) async throws {
        try await withConnection(launch) { connection in
            _ = try await connection.initialize()
            if Task.isCancelled { throw AgentSignInError.cancelled }
            try await connection.authenticate(methodID, timeout: timeout)
        }
    }

    /// Who the agent is signed in as, when it says (`auth/status`); nil when it can't say or isn't signed in.
    public static func account(launch: AgentChatLaunch) async -> AgentSignInAccount? {
        try? await withConnection(launch) { connection -> AgentSignInAccount? in
            let result = try await connection.initialize()
            let capabilities = result["agentCapabilities"] as? [String: Any]
            guard (capabilities?["auth"] as? [String: Any])?["status"] is [String: Any] else { return nil }
            let status = try await connection.call("auth/status", [:], timeout: requestTimeout)?.object
            return account(status: status)
        }
    }

    /// Signs the agent out, where it offers that (ACP `logout`). Throws when it doesn't, or couldn't.
    public static func signOut(launch: AgentChatLaunch) async throws {
        try await withConnection(launch) { connection in
            let offer = offer(initializeResult: try await connection.initialize(), launch: launch)
            guard offer.canSignOut else { throw AgentSignInError.badResponse("The agent can't be signed out from Aere.") }
            _ = try await connection.call("logout", [:], timeout: requestTimeout)
        }
    }

    // MARK: Reading the answers

    /// The methods of an `initialize` answer. `launch` is the agent's own launch (a terminal method runs its program).
    public static func offer(initializeResult result: [String: Any], launch: AgentChatLaunch) -> AgentSignInOffer {
        let raw = (result["authMethods"] as? [[String: Any]]) ?? []
        var methods: [AgentSignInMethod] = []
        var seen: Set<String> = []
        for entry in raw.prefix(20) {
            guard let id = entry["id"] as? String, !id.isEmpty, id.count <= 200, !seen.contains(id) else { continue }
            let name = String(AgentChatText.line((entry["name"] as? String) ?? id).prefix(80))
            let detail = (entry["description"] as? String).map { String(AgentChatText.line($0).prefix(160)) }.flatMap { $0.isEmpty ? nil : $0 }
            let meta = (entry["_meta"] as? [String: Any])?["terminal-auth"] as? [String: Any]
            let kind: AgentSignInMethod.Kind
            switch entry["type"] as? String {
            case "terminal"?:
                guard let args = stringArray(entry["args"] ?? [String]()) else { continue }
                kind = .command(executable: launch.executable, arguments: launch.arguments + args)
            case nil, "agent"?:
                if let meta {
                    // The older form names the whole command. It must be a program file (never a shell line); the agent
                    // already runs with the person's full trust, so the program it names for its own sign-in is its own.
                    guard let args = stringArray(meta["args"] ?? [String]()), let named = meta["command"] as? String,
                          let command = program(named, launch: launch) else { continue }
                    kind = .command(executable: command, arguments: args)
                } else {
                    kind = .agent
                }
            default:
                continue   // env_var and anything newer: not something Aere can run from here.
            }
            seen.insert(id)
            methods.append(AgentSignInMethod(id: id, name: name.isEmpty ? id : name, detail: detail, kind: kind))
        }
        let auth = (result["agentCapabilities"] as? [String: Any])?["auth"] as? [String: Any]
        return AgentSignInOffer(methods: methods, canSignOut: auth?["logout"] is [String: Any],
                                reportsAccount: auth?["status"] is [String: Any])
    }

    /// The account of an `auth/status` answer: the active one, else the first; nil unless signed in.
    public static func account(status: [String: Any]?) -> AgentSignInAccount? {
        guard let status, (status["state"] as? String) == "authenticated" else { return nil }
        let accounts = (status["accounts"] as? [[String: Any]]) ?? []
        guard let chosen = accounts.first(where: { $0["active"] as? Bool == true }) ?? accounts.first else { return nil }
        let label = AgentChatText.line((chosen["label"] as? String) ?? "")
        let email = (chosen["email"] as? String).map(AgentChatText.line).flatMap { $0.isEmpty ? nil : String($0.prefix(120)) }
        if label.isEmpty { return email.map { AgentSignInAccount(label: $0, email: nil) } }
        return AgentSignInAccount(label: String(label.prefix(80)), email: email == label ? nil : email)
    }

    /// The program an older `terminal-auth` names: an absolute path to a program file, or the bare name of the agent's own
    /// program (`copilot`), which is the program its chats run. Anything else (a shell line, another name) is refused.
    static func program(_ named: String, launch: AgentChatLaunch) -> URL? {
        if named.hasPrefix("/") {
            return FileManager.default.isExecutableFile(atPath: named) ? URL(fileURLWithPath: named) : nil
        }
        guard !named.isEmpty, !named.contains("/"), named == launch.executable.lastPathComponent,
              FileManager.default.isExecutableFile(atPath: launch.executable.path) else { return nil }
        return launch.executable
    }

    /// Text arguments only, at most 32, each a short line without NUL (a list with anything else is refused whole).
    static func stringArray(_ value: Any?) -> [String]? {
        guard let list = value as? [Any], list.count <= 32 else { return nil }
        var strings: [String] = []
        for item in list {
            guard let text = item as? String, text.count <= 1000, !text.contains("\0") else { return nil }
            strings.append(text)
        }
        return strings
    }

    /// Starts the agent, runs `body`, and always ends the program afterwards (also when the task is cancelled).
    private static func withConnection<T: Sendable>(_ launch: AgentChatLaunch,
                                                    _ body: @Sendable (AgentSignInConnection) async throws -> T) async throws -> T {
        let connection = AgentSignInConnection(launch: launch)
        do {
            let result = try await withTaskCancellationHandler {
                try await connection.start()
                return try await body(connection)
            } onCancel: {
                Task { await connection.close() }
            }
            await connection.close()
            return result
        } catch {
            await connection.close()
            if Task.isCancelled { throw AgentSignInError.cancelled }
            throw error
        }
    }
}

/// One short-lived ACP connection for the sign-in questions.
actor AgentSignInConnection {
    private let launch: AgentChatLaunch
    private let channel = AgentRPCChannel(sendsVersionMember: true)
    private var consumer: Task<Void, Never>?
    private var started = false
    /// Closed (a cancel can arrive before `start`): nothing starts after that.
    private var closed = false

    init(launch: AgentChatLaunch) {
        self.launch = launch
    }

    func start() throws {
        if closed { throw AgentSignInError.cancelled }
        guard !started else { return }
        started = true
        try channel.start(launch)
        let stream = channel.messages
        consumer = Task { [weak self] in
            for await message in stream {
                guard let self else { break }
                await self.handle(message)
            }
        }
    }

    func initialize() async throws -> [String: Any] {
        let answer = try await call("initialize", [
            "protocolVersion": 1,
            "clientCapabilities": AgentACPSignIn.clientCapabilities,
            "clientInfo": ["name": "aere", "title": "Aere Browser", "version": "1"],
        ], timeout: AgentACPSignIn.requestTimeout)
        guard let object = answer?.object else {
            throw AgentChatError.protocolError("The agent's initialize answer wasn't an object.")
        }
        return object
    }

    func authenticate(_ methodID: String, timeout: TimeInterval) async throws {
        do {
            _ = try await channel.request("authenticate", ["methodId": methodID], timeout: timeout)
        } catch let error as AgentRPCError {
            let text = AgentChatText.line(error.message)
            throw AgentSignInError.denied(text.isEmpty ? "The agent couldn't sign in." : text)
        } catch AgentChatError.timedOut {
            throw AgentSignInError.timedOut
        } catch AgentChatError.closed {
            // The agent ended mid-sign-in: say what it last said, when it said something.
            if Task.isCancelled { throw AgentSignInError.cancelled }
            let tail = channel.process.stderrTail.split(separator: "\n").last.map { AgentChatText.line(String($0)) } ?? ""
            throw AgentSignInError.badResponse(tail.isEmpty ? "The agent stopped before the sign-in finished." : String(tail.prefix(200)))
        }
    }

    func call(_ method: String, _ params: [String: Any], timeout: TimeInterval) async throws -> AgentJSON? {
        do {
            return try await channel.request(method, params, timeout: timeout)
        } catch let error as AgentRPCError {
            throw error.chatError
        }
    }

    private func handle(_ message: AgentRPCMessage) {
        switch message {
        case .response(let id, let result, let error):
            channel.complete(id: id, result: result, error: error)
        case .request(let id, _, _):
            // Nothing else is offered on this connection: say no rather than leave the agent waiting.
            channel.replyError(to: id, code: -32601, message: "Not supported here.")
        case .notification, .invalid, .oversize:
            break
        case .exited:
            channel.failAll(AgentChatError.closed)
        }
    }

    func close() async {
        closed = true
        channel.failAll(AgentChatError.closed)
        await channel.close()
        consumer?.cancel()
    }
}

// MARK: - A login command, out of sight

/// What a login command showed so far.
nonisolated public enum AgentLoginCommandUpdate: Sendable, Equatable {
    /// The sign-in address it printed (the first http(s) one).
    case address(URL)
    /// A one-time code it asks the person to enter on the provider's page ("ABCD-1234").
    case code(String)
    /// What it said after it was handed a pasted code, while it keeps waiting ("That doesn't look like the full code…").
    case reply(String)
}

/// One login command (`claude-agent-acp --cli auth login --claudeai`, `copilot login`), run as a hidden child in its own
/// process group with the agent's environment. `updates` reports the address and code it prints; `finish()` waits for it
/// to exit. `cancel()` (or a task cancel) ends it and everything it started.
nonisolated public final class AgentLoginCommand: @unchecked Sendable {
    public let updates: AsyncStream<AgentLoginCommandUpdate>
    private let continuation: AsyncStream<AgentLoginCommandUpdate>.Continuation
    private let process = AgentChatProcess()
    private let launch: AgentChatLaunch
    private let lock = NSLock()
    private var address: URL?
    private var code: String?
    private var lastLine = ""
    /// Set by `send` until the next line it prints: what its stderr held then (older lines aren't an answer).
    private var stderrAtSend: String?
    private var exitStatus: Int32??
    private let accepts: @Sendable (URL) -> Bool
    private var exitWaiters: [CheckedContinuation<Int32?, Never>] = []
    private var pump: Task<Void, Never>?
    private var stderrWatch: Task<Void, Never>?

    /// `executable` + `arguments` with `base`'s environment and working folder (the agent's own launch). `accepts`: which of the addresses it
    /// prints can be the sign-in page; the first of those is.
    public init(executable: URL, arguments: [String], base: AgentChatLaunch, accepts: @escaping @Sendable (URL) -> Bool = { _ in true }) {
        self.accepts = accepts
        launch = AgentChatLaunch(protocolKind: base.protocolKind, executable: executable, arguments: arguments,
                                 environment: base.environment, workingDirectory: base.workingDirectory)
        var captured: AsyncStream<AgentLoginCommandUpdate>.Continuation!
        updates = AsyncStream(bufferingPolicy: .unbounded) { captured = $0 }
        continuation = captured
    }

    deinit {
        let (pump, watch) = lock.withLock { (self.pump, stderrWatch) }
        pump?.cancel()
        watch?.cancel()
        continuation.finish()
    }

    /// Starts the command. Throws `AgentChatError.launchFailed` when it can't be started.
    public func start() throws {
        try process.start(launch)
        let items = process.items
        let pump = Task.detached { [weak self] in
            for await item in items {
                guard let self else { return }
                switch item {
                case .line(let data):
                    let text = String(decoding: data, as: UTF8.self)
                    self.read(text)
                    self.answered(text)
                case .oversize: break
                case .exited(let status): self.exited(status)
                }
            }
        }
        // Some programs print the address on stderr: look there too, a few times a second, while it runs.
        let watch = Task.detached { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(300))
                guard let self, !self.process.hasExited else { return }
                let tail = self.process.stderrTail
                for line in tail.split(separator: "\n").suffix(20) { self.read(String(line), keepLine: false) }
                if let before = self.lock.withLock({ self.stderrAtSend }), tail != before, let last = tail.split(separator: "\n").last {
                    self.answered(String(last))
                }
            }
        }
        lock.withLock {
            self.pump = pump
            stderrWatch = watch
        }
    }

    /// Hands a code the person pasted to the command (its stdin), as one line. False when it no longer listens.
    @discardableResult
    public func send(code text: String) -> Bool {
        let line = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !line.isEmpty, line.count <= 4096, !line.contains("\n"), !line.contains("\r") else { return false }
        let before = process.stderrTail
        lock.withLock { stderrAtSend = before }
        let sent = process.send(line: Data(line.utf8))
        if !sent { lock.withLock { stderrAtSend = nil } }
        return sent
    }

    /// Reports `text` as the answer to a pasted code, once per code.
    private func answered(_ text: String) {
        let line = String(AgentChatText.line(text).prefix(200))
        // A line printed before the paste and read only now (the "Paste code here >" prompt, the address, the code) is
        // not an answer: it keeps the slot for the real one.
        guard !line.isEmpty, !Self.isPrompt(line), Self.address(in: line) == nil, Self.code(in: line) == nil else { return }
        let waited = lock.withLock {
            defer { stderrAtSend = nil }
            return stderrAtSend != nil
        }
        if waited { continuation.yield(.reply(line)) }
    }

    /// A line asking for input ("Paste code here if prompted >", "Enter the code:").
    static func isPrompt(_ line: String) -> Bool {
        let lower = line.lowercased().trimmingCharacters(in: .whitespaces)
        return lower.hasSuffix(">") || lower.hasSuffix(":") || lower.contains("paste code") || lower.contains("if prompted")
    }

    /// Waits for the command to exit; its status (nil when a signal ended it). Cancelling the task ends the command.
    public func finish() async -> Int32? {
        await withTaskCancellationHandler {
            await withCheckedContinuation { (waiter: CheckedContinuation<Int32?, Never>) in
                let done: Int32?? = lock.withLock {
                    if let exitStatus { return exitStatus }
                    exitWaiters.append(waiter)
                    return nil
                }
                if let done { waiter.resume(returning: done) }
            }
        } onCancel: {
            Task { await self.cancel() }
        }
    }

    /// Ends the command and what it started (SIGTERM to its group, SIGKILL after 2 s).
    public func cancel() async {
        await process.close()
    }

    /// The command's last line of output, cleaned (for "why it failed"); never logged.
    public var lastOutputLine: String {
        let fromErr = process.stderrTail.split(separator: "\n").last.map { AgentChatText.line(String($0)) } ?? ""
        let fromOut = lock.withLock { lastLine }
        return String((fromErr.isEmpty ? fromOut : fromErr).prefix(200))
    }

    private func read(_ text: String, keepLine: Bool = true) {
        let line = AgentChatText.line(text)
        guard !line.isEmpty else { return }
        var report: [AgentLoginCommandUpdate] = []
        lock.withLock {
            if keepLine { lastLine = line }
            // Never in the cut line: Antigravity's address alone is over 400 characters.
            if address == nil, let found = Self.address(in: AgentChatText.uncut(text)), accepts(found) {
                address = found
                report.append(.address(found))
            }
            if code == nil, let found = Self.code(in: line) {
                code = found
                report.append(.code(found))
            }
        }
        for update in report { continuation.yield(update) }
    }

    private func exited(_ status: Int32?) {
        lock.withLock { stderrWatch }?.cancel()
        let waiters: [CheckedContinuation<Int32?, Never>] = lock.withLock {
            exitStatus = .some(status)
            defer { exitWaiters.removeAll() }
            return exitWaiters
        }
        continuation.finish()
        for waiter in waiters { waiter.resume(returning: status) }
    }

    // MARK: Reading the output

    /// The first http(s) address in `line` (trailing punctuation dropped), when it has a host.
    public static func address(in line: String) -> URL? {
        guard let start = line.range(of: "https://") ?? line.range(of: "http://") else { return nil }
        var text = String(line[start.lowerBound...].prefix(while: { !$0.isWhitespace && $0 != "\"" && $0 != "'" && $0 != "<" && $0 != ">" }))
        while let last = text.last, ".,;:)]}".contains(last) { text.removeLast() }
        guard text.count <= 8192, let url = URL(string: text), let host = url.host, !host.isEmpty,
              let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http" else { return nil }
        return url
    }

    /// A one-time code on a line that talks about a code ("Enter code ABCD-1234", "one-time code: 8F3C-2D91"): two groups
    /// of 4 to 5 capital letters or digits joined by a dash.
    public static func code(in line: String) -> String? {
        guard line.lowercased().contains("code") else { return nil }
        for word in line.split(whereSeparator: { $0.isWhitespace || $0 == ":" || $0 == "\"" || $0 == "'" }) {
            var token = String(word)
            while let last = token.last, ".,;)".contains(last) { token.removeLast() }
            let parts = token.split(separator: "-", omittingEmptySubsequences: false)
            guard parts.count == 2, parts.allSatisfy({ (4...5).contains($0.count) }) else { continue }
            let allowed = CharacterSet.uppercaseLetters.union(.decimalDigits)
            guard token.unicodeScalars.allSatisfy({ $0 == "-" || (allowed.contains($0) && $0.isASCII) }) else { continue }
            return token
        }
        return nil
    }
}
