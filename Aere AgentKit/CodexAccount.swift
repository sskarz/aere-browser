//
//  CodexAccount.swift
//  AereAgentKit
//
//  (2026-12-13) The "ChatGPT plan" line under Codex in Settings ▸ AI Agents runs CODEX'S OWN sign-in, unmodified:
//  a short-lived `codex app-server` (the same program and environment the chat uses) is asked for
//    • `account/read`            → who Codex is signed in as (`{account: {type: "chatgpt", email, planType} | null}`);
//    • `account/login/start`     {type: "chatgpt"} → `{loginId, authUrl}`. Codex builds the authorize address (its own
//                                client id, PKCE, state) and runs its own callback listener on localhost; Aere only
//                                opens `authUrl` exactly as given, in the person's default browser, and waits for
//                                `account/login/completed` {loginId, success, error};
//                                With {type: "chatgptDeviceCode"} it answers `{loginId, verificationUrl, userCode}` instead: the
//                                person types the code on that page, on any device (signing in from the phone);
//                                With {type: "apiKey", apiKey} it keeps the person's own key instead (`signIn(launch:key:)`);
//    • `account/login/cancel`    {loginId} when the person presses Cancel (or the wait times out);
//    • `account/logout`          for Remove.
//  Codex keeps the sign-in where it always does (its own `~/.codex`), so the chat, `codex` in Terminal and this line
//  all see the same account. Aere stores no ChatGPT tokens. (Before this, Aere built its own authorize address with a
//  made-up client id, which OpenAI refused with `invalid_authorize_request`.)
//
//  Protocol: codex-rs/app-server-protocol (LoginAccountParams / LoginAccountResponse / AccountLoginCompletedNotification
//  / CancelLoginAccountParams / GetAccountResponse).
//

import Foundation

/// Who Codex is signed in as.
nonisolated public enum CodexAccountState: Sendable, Equatable {
    case signedOut
    /// Signed in with a ChatGPT plan.
    case chatGPT(email: String?, plan: String?)
    /// Codex uses an API key (its own config or environment).
    case apiKey
    /// Another kind of account Codex knows (its `type`).
    case other(String)

    init(accountRead object: [String: Any]?) {
        guard let account = object?["account"] as? [String: Any], let type = account["type"] as? String else {
            self = .signedOut
            return
        }
        switch type {
        case "chatgpt":
            self = .chatGPT(email: (account["email"] as? String).flatMap { $0.isEmpty ? nil : $0 },
                            plan: (account["planType"] as? String).flatMap { $0.isEmpty ? nil : $0 })
        case "apiKey": self = .apiKey
        default: self = .other(type)
        }
    }
}

nonisolated public enum CodexAccount {
    public static let requestTimeout: TimeInterval = 20
    /// How long the browser sign-in may take before it is cancelled (Codex's own listener gives up on its own too).
    public static let signInTimeout: TimeInterval = 600

    /// `account/read`.
    public static func read(launch: AgentChatLaunch) async throws -> CodexAccountState {
        try await withConnection(launch) { try await $0.readAccount() }
    }

    /// Codex's own ChatGPT sign-in: `account/login/start`, `openURL(authUrl)` (exactly the address Codex gave), then the
    /// wait for `account/login/completed`. Cancelling the task (or the timeout) sends `account/login/cancel`.
    /// Throws `AgentSignInError` (`.cancelled`, `.timedOut`, `.denied(text)`, `.badResponse(text)`) or `AgentChatError`.
    public static func signInWithChatGPT(launch: AgentChatLaunch, openURL: @Sendable (URL) async -> Void,
                                         timeout: TimeInterval = signInTimeout) async throws -> CodexAccountState {
        try await signIn(launch: launch, isByCode: false, timeout: timeout) { url, _ in await openURL(url) }
    }

    /// How long OpenAI keeps a one-time code.
    public static let codeTimeout: TimeInterval = 900

    /// The same with a one-time code: `show(page, code)`, and the person types the code there, on whatever device they have. ChatGPT takes
    /// it only with "Device code authorization" on in its settings.
    public static func signInWithCode(launch: AgentChatLaunch, timeout: TimeInterval = codeTimeout,
                                      show: @Sendable (URL, String) async -> Void) async throws -> CodexAccountState {
        try await signIn(launch: launch, isByCode: true, timeout: timeout) { url, code in await show(url, code ?? "") }
    }

    private static func signIn(launch: AgentChatLaunch, isByCode: Bool, timeout: TimeInterval,
                               open: @Sendable (URL, String?) async -> Void) async throws -> CodexAccountState {
        try await withConnection(launch) { connection in
            if Task.isCancelled { throw AgentSignInError.cancelled }
            let (loginID, url, code) = try await connection.startLogin(isByCode: isByCode)
            // A cancel that arrived while Codex prepared the sign-in must not open a browser tab.
            if Task.isCancelled {
                await connection.cancelLogin(loginID)
                throw AgentSignInError.cancelled
            }
            await open(url, code)
            switch await connection.waitForCompletion(loginID: loginID, timeout: timeout) {
            case .succeeded:
                return (try? await connection.readAccount()) ?? .chatGPT(email: nil, plan: nil)
            case .failed(let text):
                throw AgentSignInError.denied(text)
            case .cancelled:
                await connection.cancelLogin(loginID)
                throw AgentSignInError.cancelled
            case .timedOut:
                await connection.cancelLogin(loginID)
                throw AgentSignInError.timedOut
            case .exited:
                throw AgentSignInError.badResponse("Codex stopped before the sign-in finished.")
            }
        }
    }

    /// (Own keys, 2026-12-29) Hands Codex an API key (`account/login/start` {type: "apiKey"}, what `codex login --with-api-key` does). Codex
    /// keeps it, and it takes the place of a ChatGPT sign-in: Codex has one account at a time. Codex doesn't try the key.
    public static func signIn(launch: AgentChatLaunch, key: String) async throws {
        try await withConnection(launch) { connection in
            if Task.isCancelled { throw AgentSignInError.cancelled }
            do {
                _ = try await connection.call("account/login/start", ["type": "apiKey", "apiKey": key])
            } catch AgentSignInError.badResponse(let text) where AgentChatText.mayHold(key, in: text) {
                throw AgentSignInError.badResponse("Codex didn't take the key.")
            }
            guard try await connection.readAccount() == .apiKey else { throw AgentSignInError.badResponse("Codex didn't take the key.") }
        }
    }

    /// `account/logout`.
    public static func signOut(launch: AgentChatLaunch) async throws {
        try await withConnection(launch) { _ = try await $0.call("account/logout", nil) }
    }

    /// Starts Codex, runs `body`, and always ends the program afterwards.
    private static func withConnection<T: Sendable>(_ launch: AgentChatLaunch,
                                                    _ body: (CodexAccountConnection) async throws -> T) async throws -> T {
        let connection = CodexAccountConnection(launch: launch)
        do {
            try await connection.start()
            let result = try await body(connection)
            await connection.close()
            return result
        } catch {
            await connection.close()
            throw error
        }
    }
}

/// One short-lived `codex app-server` for the account calls.
actor CodexAccountConnection {
    nonisolated enum Outcome: Sendable, Equatable { case succeeded, failed(String), cancelled, timedOut, exited }

    private let launch: AgentChatLaunch
    private let channel = AgentRPCChannel(sendsVersionMember: false)
    private var consumer: Task<Void, Never>?
    private var started = false
    private var exited = false
    /// `account/login/completed` notifications that arrived (by login id; "" for a null id).
    private var completions: [String: Outcome] = [:]
    private var waiter: (loginID: String, continuation: CheckedContinuation<Outcome, Never>)?

    init(launch: AgentChatLaunch) {
        self.launch = launch
    }

    func start() async throws {
        guard !started else { return }
        started = true
        do {
            try channel.start(launch)
        } catch {
            throw AgentChatError.launchFailed("Codex couldn't be started.")
        }
        let stream = channel.messages
        consumer = Task { [weak self] in
            for await message in stream {
                guard let self else { break }
                await self.handle(message)
            }
        }
        _ = try await call("initialize", [
            "clientInfo": ["name": "aere", "title": "Aere Browser", "version": "1"],
            "capabilities": ["experimentalApi": false],
        ])
        channel.notify("initialized", nil)
    }

    func call(_ method: String, _ params: [String: Any]?) async throws -> AgentJSON? {
        do {
            return try await channel.request(method, params ?? [:], timeout: CodexAccount.requestTimeout)
        } catch let error as AgentRPCError {
            throw AgentSignInError.badResponse(AgentChatText.line(error.message))
        }
    }

    func readAccount() async throws -> CodexAccountState {
        CodexAccountState(accountRead: try await call("account/read", ["refreshToken": false])?.object)
    }

    func startLogin(isByCode: Bool) async throws -> (String, URL, String?) {
        let answer = try await call("account/login/start", ["type": isByCode ? "chatgptDeviceCode" : "chatgpt"])?.object
        guard let loginID = answer?["loginId"] as? String, !loginID.isEmpty,
              let text = answer?[isByCode ? "verificationUrl" : "authUrl"] as? String, let url = URL(string: text),
              let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http" else {
            throw AgentSignInError.badResponse("Codex didn't give a sign-in address.")
        }
        guard isByCode else { return (loginID, url, nil) }
        guard let code = (answer?["userCode"] as? String).map(AgentChatText.line), !code.isEmpty, code.count <= 40 else {
            throw AgentSignInError.badResponse("Codex didn't give a code.")
        }
        return (loginID, url, code)
    }

    func cancelLogin(_ loginID: String) async {
        guard !exited else { return }
        _ = try? await call("account/login/cancel", ["loginId": loginID])
    }

    /// Waits for this login's `account/login/completed`; a task cancel ends the wait as `.cancelled`.
    func waitForCompletion(loginID: String, timeout: TimeInterval) async -> Outcome {
        if let done = completions[loginID] ?? completions[""] { return done }
        if exited { return .exited }
        let timer = Task { [weak self] in
            try? await Task.sleep(for: .seconds(timeout))
            guard !Task.isCancelled else { return }
            await self?.finishWait(.timedOut)
        }
        defer { timer.cancel() }
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Outcome, Never>) in
                if Task.isCancelled { continuation.resume(returning: .cancelled); return }
                waiter = (loginID, continuation)
            }
        } onCancel: {
            Task { await self.finishWait(.cancelled) }
        }
    }

    private func finishWait(_ outcome: Outcome) {
        guard let waiter else { return }
        self.waiter = nil
        waiter.continuation.resume(returning: outcome)
    }

    private func handle(_ message: AgentRPCMessage) {
        switch message {
        case .response(let id, let result, let error):
            channel.complete(id: id, result: result, error: error)
        case .notification(let method, let params):
            guard method == "account/login/completed", let object = params.object else { return }
            let loginID = object["loginId"] as? String ?? ""
            let outcome: Outcome
            if object["success"] as? Bool == true {
                outcome = .succeeded
            } else {
                let text = (object["error"] as? String).map(AgentChatText.line) ?? ""
                outcome = .failed(text.isEmpty ? "The sign-in didn't finish." : text)
            }
            completions[loginID] = outcome
            if let waiter, loginID.isEmpty || loginID == waiter.loginID { finishWait(outcome) }
        case .request(let id, _, _):
            // Nothing else is expected on this connection: say no rather than leave Codex waiting.
            channel.replyError(to: id, code: -32601, message: "Not supported here.")
        case .invalid, .oversize:
            break
        case .exited:
            exited = true
            channel.failAll(AgentChatError.closed)
            finishWait(.exited)
        }
    }

    func close() async {
        finishWait(.exited)
        await channel.close()
        consumer?.cancel()
    }
}
