//
//  OpenCodeSignIn.swift
//  AereAgentKit
//
//  (2026-12-16, agent sign-in without Terminal) OpenCode's own sign-in for provider accounts (a ChatGPT plan, GitHub
//  Copilot, an OpenCode account…). `opencode auth login` is an interactive picker that needs a terminal, so Aere uses
//  OpenCode's OWN local server instead, the one its desktop app and SDK use:
//
//    `opencode serve --hostname 127.0.0.1 --port 0` with a fresh random OPENCODE_SERVER_PASSWORD (HTTP Basic, user
//    "opencode"), started only while the sign-in sheet is open and ended with it. It prints
//    "server listening on http://127.0.0.1:<port>".
//
//      GET    /api/integration                                         the providers and how each signs in
//      POST   /api/integration/{id}/connect/oauth {methodID, answer}   → {attemptID, url, instructions, mode auto|code, paste?}
//      GET    /api/integration/{id}/connect/oauth/{attempt}            → {status: pending | complete | failed {message} | expired}
//      POST   /api/integration/{id}/connect/oauth/{attempt}/complete   {code} (a code-based sign-in, or the pasted address)
//      DELETE /api/integration/{id}/connect/oauth/{attempt}            Cancel
//      GET    /api/model                                               what each model costs (`OpenCodePayLook`)
//      GET    /api/experimental/usage/limits                           how much of the Go plan is used (`OpenCodeGoLook`)
//      DELETE /api/credential/{credential}                             signs one account out (answers 204, nothing else)
//
//  Only OAuth sign-ins are offered here: API keys stay in Settings' "Your own keys", which OpenCode already reads. The
//  provider list also says which accounts are signed in (their id and label, no secret). Aere never READS /api/credential
//  (it lists the stored secrets) or calls anything else, talks only to 127.0.0.1, and OpenCode keeps the sign-in in its
//  own files. The integration API is marked experimental in OpenCode 2.5.1: an OpenCode that
//  doesn't answer it gets "Update OpenCode" (`OpenCodeSignInError.unsupported`).
//

import Foundation
import Security

nonisolated public enum OpenCodeSignInError: Error, Equatable, Sendable {
    /// This OpenCode doesn't have the sign-in API (too old).
    case unsupported
    /// OpenCode's server couldn't be started or didn't say where it listens.
    case couldNotStart(String)
    /// OpenCode answered something unexpected (or with an error).
    case badResponse(String)
}

/// One provider OpenCode can sign in to with a browser.
nonisolated public struct OpenCodeIntegration: Sendable, Equatable {
    public var id: String
    public var name: String
    public var choices: [OpenCodeSignInChoice]
    /// OpenCode already has a sign-in (not a key) for it.
    public var signedIn: Bool
    /// None of them works any more: it has to be signed in again.
    var hasEnded = false
    public var isWorking: Bool { signedIn && !hasEnded }

    /// OpenCode's own account (OpenCode 2.5.1 and 2.6.7: name "OpenCode", method "OpenCode account").
    public static let ownID = "opencode"

    /// The order they are shown in: OpenCode's own account, the plans many people have, then the rest by name.
    static func isBefore(_ one: (id: String, name: String), _ other: (id: String, name: String)) -> Bool {
        let first = [ownID, "openai", "github-copilot", "google-ai-plan", "xai"]
        let places = [one, other].map { first.firstIndex(of: $0.id) ?? first.count }
        return places[0] == places[1] ? one.name.localizedCaseInsensitiveCompare(other.name) == .orderedAscending : places[0] < places[1]
    }
}

/// An account OpenCode is signed in to. It can have several, also of one provider.
nonisolated public struct OpenCodeAccount: Sendable, Equatable {
    /// OpenCode's name for the stored sign-in, to sign it out. It opens nothing.
    public var credentialID: String
    public var integrationID: String
    /// "OpenAI"
    public var provider: String
    /// Whose it is, where OpenCode knows ("me@example.com").
    public var label: String?
    /// OpenCode says it has to be signed in again.
    public var hasEnded: Bool
}

/// One browser sign-in of a provider, with the answers its form needs (its defaults, or the first option).
nonisolated public struct OpenCodeSignInChoice: Sendable, Equatable {
    public var integrationID: String
    public var methodID: String
    public var label: String
    public var answer: [String: String]
}

/// A sign-in OpenCode started.
nonisolated public struct OpenCodeSignInAttempt: Sendable, Equatable {
    public enum Mode: Sendable, Equatable { case automatic, code }
    public var integrationID: String
    public var attemptID: String
    public var url: URL
    /// OpenCode's own words for the person ("Enter code ABCD-1234"), one line, or "".
    public var instructions: String
    public var mode: Mode
    /// The browser's final address may be pasted back (an automatic sign-in whose callback can't be reached).
    public var acceptsPaste: Bool
}

nonisolated public enum OpenCodeSignInStatus: Sendable, Equatable {
    case pending, complete, failed(String), expired
}

/// OpenCode's local server for one sign-in sheet. `start()` first; `close()` ends it (always call it).
nonisolated public final class OpenCodeSignInServer: @unchecked Sendable {
    public static let startTimeout: TimeInterval = 20
    public static let requestTimeout: TimeInterval = 20
    /// How long the provider list may take to fill in after a start.
    public static let listTimeout: TimeInterval = 10

    private let process = AgentChatProcess()
    private let launch: AgentChatLaunch
    private let password: String
    private let session: URLSession
    private let lock = NSLock()
    private var base: URL?
    private var closed = false
    private var drain: Task<Void, Never>?

    /// `program` is OpenCode (the copy the chat would run), with `environment` (the person's, as for the chat).
    public init(program: URL, environment: [String: String], workingDirectory: URL?) {
        var bytes = [UInt8](repeating: 0, count: 32)
        // (Nightly security SEC-F3) Never all zeros: should the system's generator refuse, the standard one (also the
        // system's CSPRNG, arc4random) fills it, so the password is never a known one.
        if SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) != errSecSuccess {
            var generator = SystemRandomNumberGenerator()
            bytes = (0..<bytes.count).map { _ in UInt8.random(in: .min ... .max, using: &generator) }
        }
        password = Data(bytes).base64EncodedString().replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "=", with: "")
        var env = environment
        env["OPENCODE_SERVER_PASSWORD"] = password
        env["OPENCODE_SERVER_USERNAME"] = nil
        launch = AgentChatLaunch(protocolKind: .acp, executable: program, arguments: ["serve", "--hostname", "127.0.0.1", "--port", "0"],
                                 environment: env, workingDirectory: workingDirectory)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = Self.requestTimeout
        configuration.connectionProxyDictionary = [:]   // 127.0.0.1 only: never through a proxy
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        // Never follow a redirect: it could carry the request (and its password) away from 127.0.0.1.
        session = URLSession(configuration: configuration, delegate: OpenCodeNoRedirects(), delegateQueue: nil)
    }

    deinit { session.invalidateAndCancel() }

    /// Starts the server and waits until it says where it listens (127.0.0.1 only).
    /// When `gate` is supplied, cancellation and `posix_spawn` share the gate's lock atomically;
    /// the gate lock is never held during async startup waits.
    public func start(gate: AgentLaunchGate? = nil) async throws {
        if lock.withLock({ closed }) || gate?.isOpen == false { throw AgentSignInError.cancelled }
        do {
            try process.start(launch, gate: gate)
        } catch is CancellationError {
            throw AgentSignInError.cancelled
        } catch {
            throw OpenCodeSignInError.couldNotStart("OpenCode couldn't be started.")
        }
        // Closed while it was being started (`close` found nothing running yet): end it now.
        if lock.withLock({ closed }) || gate?.isOpen == false {
            await process.close()
            throw AgentSignInError.cancelled
        }
        let items = process.items
        let found: URL? = await withTaskGroup(of: URL?.self) { group in
            group.addTask {
                for await item in items {
                    switch item {
                    case .line(let data):
                        if let url = Self.listeningAddress(in: String(decoding: data, as: UTF8.self)) { return url }
                    case .oversize: continue
                    case .exited: return nil
                    }
                }
                return nil
            }
            group.addTask {
                try? await Task.sleep(for: .seconds(Self.startTimeout))
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
        guard let found else {
            await close()
            throw OpenCodeSignInError.couldNotStart("OpenCode didn't start its sign-in service.")
        }
        // The rest of what it prints is read and dropped (a full pipe would stall it).
        let drain = Task.detached { for await _ in items {} }
        let closedMeanwhile = lock.withLock {
            base = found
            self.drain = drain
            return closed
        }
        if closedMeanwhile {
            drain.cancel()
            await process.close()
            throw AgentSignInError.cancelled
        }
    }

    /// Ends the server. Requests after this are refused here (never sent on the ended session).
    public func close() async {
        let drain: Task<Void, Never>? = lock.withLock {
            closed = true
            return self.drain
        }
        session.invalidateAndCancel()
        await process.close()
        drain?.cancel()
    }

    /// "server listening on http://127.0.0.1:4096" → that address (any other host is refused).
    public static func listeningAddress(in line: String) -> URL? {
        guard line.lowercased().contains("listening"), let url = AgentLoginCommand.address(in: line),
              url.scheme == "http", url.host == "127.0.0.1", let port = url.port, port > 0 else { return nil }
        return URL(string: "http://127.0.0.1:\(port)")
    }

    // MARK: Questions

    /// The providers with a browser sign-in, OpenCode's own first. OpenCode listens before its list is ready: 2.5.1 answers with an
    /// empty list at first, then adds providers as they load. So this asks until the list stays the same for three
    /// answers in a row (an empty one never counts), or `listTimeout` passes.
    public func integrations() async throws -> [OpenCodeIntegration] {
        Self.integrations(try await list())
    }

    /// The accounts that are signed in, in the same order.
    public func accounts() async throws -> [OpenCodeAccount] {
        let list = try await list()
        // Still loading: that isn't "none".
        guard !list.isEmpty else { throw OpenCodeSignInError.badResponse("OpenCode's provider list stayed empty.") }
        return Self.accounts(list)
    }

    /// What pays for its models. `saved`: the variables that hold a key saved in Aere.
    func pay(saved: Set<String>) async throws -> OpenCodePay {
        let integrations = try await list()
        guard !integrations.isEmpty else { throw OpenCodeSignInError.badResponse("OpenCode's provider list stayed empty.") }
        // (It listens before it has them.)
        var models: [[String: Any]] = []
        let deadline = Date().addingTimeInterval(Self.listTimeout)
        while models.isEmpty, let list = try? await send("GET", ["api", "model"]) as? [[String: Any]] {
            models = list
            if list.isEmpty { if Date() >= deadline { break } else { try await Task.sleep(for: .milliseconds(250)) } }
        }
        return OpenCodePay(integrations: integrations, models: models, saved: saved, hasLocalKey: saved.contains(AgentOpenCodeEnvironment.localKeyVariable))
    }

    /// How much of the Go plan is used. OpenCode (2.5.1 to 2.7.0) says it of the account it is signed in to, and nil without one.
    func goPlan() async throws -> OpenCodeGoPlan {
        // (It listens before it knows its accounts.)
        let integrations = try await list()
        guard !integrations.isEmpty else { throw OpenCodeSignInError.badResponse("OpenCode's provider list stayed empty.") }
        // Of an account it always says something, the Go plan or not. Nothing: there is none, or its sign-in ended (the list may not say so yet).
        if let said = try await send("GET", Self.limitsPath) as? [String: Any] { return OpenCodeGoPlan(pool: AgentChatUsageParsing.openCodeGo(said), hasAccount: true) }
        func connections(of id: String) -> [[String: Any]] { integrations.first { $0["id"] as? String == id }?["connections"] as? [[String: Any]] ?? [] }
        // (A key in the environment may be for OpenCode's other models, so it doesn't say that there is a Go plan.)
        let hasKey = connections(of: OpenCodePay.goID).contains { $0["type"] as? String == "credential" }
        let hadAccount = integrations.contains { $0["id"] as? String == OpenCodeIntegration.ownID && !Self.signIns(of: $0).isEmpty }
        return OpenCodeGoPlan(needsAccount: hasKey || hadAccount)
    }

    private static let limitsPath = ["api", "experimental", "usage", "limits"]

    private func list() async throws -> [[String: Any]] {
        let deadline = Date().addingTimeInterval(Self.listTimeout)
        var last: [String] = []
        var same = 0
        while true {
            let data = try await send("GET", ["api", "integration"])
            guard let list = data as? [[String: Any]] else {
                throw OpenCodeSignInError.badResponse("OpenCode's provider list wasn't readable.")
            }
            // (A provider can be there before its ways to sign in are: OpenCode's own is, for a moment.)
            let now = list.map { entry in
                ([entry] + ((entry["methods"] as? [[String: Any]]) ?? []) + ((entry["connections"] as? [[String: Any]]) ?? []))
                    .map { $0["id"] as? String ?? "" }.joined(separator: " ")
            }
            same = !now.isEmpty && now == last ? same + 1 : 1
            last = now
            if (!now.isEmpty && same >= 3) || Date() >= deadline { return list }
            try await Task.sleep(for: .milliseconds(250))
        }
    }

    public func begin(_ choice: OpenCodeSignInChoice) async throws -> OpenCodeSignInAttempt {
        var body: [String: Any] = ["methodID": choice.methodID]
        if !choice.answer.isEmpty { body["answer"] = choice.answer }
        let data = try await send("POST", ["api", "integration", choice.integrationID, "connect", "oauth"], body: body)
        guard let attempt = Self.attempt(data as? [String: Any], integrationID: choice.integrationID) else {
            throw OpenCodeSignInError.badResponse("OpenCode didn't give a sign-in address.")
        }
        return attempt
    }

    public func status(_ attempt: OpenCodeSignInAttempt) async throws -> OpenCodeSignInStatus {
        let data = try await send("GET", ["api", "integration", attempt.integrationID, "connect", "oauth", attempt.attemptID])
        let status = Self.status(data as? [String: Any])
        if status == .complete { await OpenCodePayLook.shared.signInsChanged() }
        return status
    }

    /// Hands OpenCode the code (or the browser's address) the person pasted.
    public func complete(_ attempt: OpenCodeSignInAttempt, code: String) async throws {
        _ = try await send("POST", ["api", "integration", attempt.integrationID, "connect", "oauth", attempt.attemptID, "complete"],
                           body: ["code": code])
    }

    /// Signs one account out: OpenCode forgets that sign-in.
    public func signOut(_ account: OpenCodeAccount) async throws {
        _ = try await send("DELETE", ["api", "credential", account.credentialID])
        await OpenCodePayLook.shared.signInsChanged()
    }

    public func cancel(_ attempt: OpenCodeSignInAttempt) async {
        _ = try? await send("DELETE", ["api", "integration", attempt.integrationID, "connect", "oauth", attempt.attemptID])
    }

    // MARK: HTTP

    /// Only these path segments exist; anything else (ids included) must be plain letters, digits, dot, dash, underscore.
    static func isSafeSegment(_ text: String) -> Bool {
        !text.isEmpty && text.count <= 200 && text != "." && text != ".."
            && text.unicodeScalars.allSatisfy { $0.isASCII && (CharacterSet.alphanumerics.contains($0) || "._-".unicodeScalars.contains($0)) }
    }

    /// What Aere may ask: the integration routes, the models, the plan's limits, and of the stored sign-ins only to forget one (reading them gives secrets).
    static func mayAsk(_ method: String, _ segments: [String]) -> Bool {
        guard segments.first == "api", segments.count >= 2, segments.allSatisfy(isSafeSegment) else { return false }
        return segments[1] == "integration" || (method == "GET" && (segments == ["api", "model"] || segments == limitsPath)) || (method == "DELETE" && segments[1] == "credential" && segments.count == 3)
    }

    /// One request; the answer's `data` member (or nil for 204). Never sent anywhere but the server's 127.0.0.1 port.
    private func send(_ method: String, _ segments: [String], body: [String: Any]? = nil) async throws -> Any? {
        guard Self.mayAsk(method, segments),
              let base = lock.withLock({ closed ? nil : base }) else {
            if lock.withLock({ closed }) { throw AgentSignInError.cancelled }
            throw OpenCodeSignInError.badResponse("Aere refused an unexpected request.")
        }
        var url = base
        for segment in segments { url.appendPathComponent(segment) }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("Basic " + Data("opencode:\(password)".utf8).base64EncodedString(), forHTTPHeaderField: "Authorization")
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try? JSONSerialization.data(withJSONObject: body)
        }
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch is CancellationError {
            throw AgentSignInError.cancelled
        } catch let error as URLError where error.code == .cancelled {
            throw AgentSignInError.cancelled
        } catch {
            throw OpenCodeSignInError.badResponse("OpenCode's sign-in service didn't answer.")
        }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status == 204 { return nil }
        let object = data.count <= 8 * 1024 * 1024 ? try? JSONSerialization.jsonObject(with: data) : nil
        guard (200..<300).contains(status) else {
            // A route this OpenCode doesn't have (its web app answers 404 or HTML) = too old for this sign-in.
            if status == 404 || status == 405 || object == nil { throw OpenCodeSignInError.unsupported }
            let message = ((object as? [String: Any])?["message"] as? String).map(AgentChatText.line) ?? "OpenCode answered with error \(status)."
            throw OpenCodeSignInError.badResponse(String(message.prefix(200)))
        }
        guard let wrapper = object as? [String: Any] else { throw OpenCodeSignInError.unsupported }
        return wrapper["data"]
    }

    // MARK: Reading the answers

    /// The providers that have at least one OAuth method whose form Aere can answer, OpenCode's own first.
    public static func integrations(_ list: [[String: Any]]) -> [OpenCodeIntegration] {
        var result: [OpenCodeIntegration] = []
        for entry in list.prefix(2000) {
            guard let id = entry["id"] as? String, isSafeSegment(id) else { continue }
            let name = String(AgentChatText.line((entry["name"] as? String) ?? id).prefix(80))
            var choices: [OpenCodeSignInChoice] = []
            for method in (entry["methods"] as? [[String: Any]]) ?? [] where method["type"] as? String == "oauth" {
                guard let methodID = method["id"] as? String, isSafeSegment(methodID),
                      let answer = answer(for: method["form"]) else { continue }
                let label = String(AgentChatText.line((method["label"] as? String) ?? name).prefix(80))
                choices.append(OpenCodeSignInChoice(integrationID: id, methodID: methodID, label: label, answer: answer))
            }
            guard !choices.isEmpty else { continue }
            let had = signIns(of: entry)
            result.append(OpenCodeIntegration(id: id, name: name.isEmpty ? id : name, choices: choices, signedIn: !had.isEmpty, hasEnded: !had.isEmpty && had.allSatisfy(hasEnded)))
        }
        return result.sorted { OpenCodeIntegration.isBefore(($0.id, $0.name), ($1.id, $1.name)) }
    }

    /// The signed-in accounts of every provider. Keys aren't among them.
    public static func accounts(_ list: [[String: Any]]) -> [OpenCodeAccount] {
        list.prefix(2000).flatMap { entry -> [OpenCodeAccount] in
            guard let id = entry["id"] as? String else { return [] }
            let name = String(AgentChatText.line((entry["name"] as? String) ?? "").prefix(80))
            return signIns(of: entry).prefix(20).compactMap { signIn in
                guard let credential = signIn["id"] as? String, isSafeSegment(credential) else { return nil }
                // "default" is OpenCode's own word where it doesn't know whose it is.
                let label = String(AgentChatText.line((signIn["label"] as? String) ?? "").prefix(120))
                return OpenCodeAccount(credentialID: credential, integrationID: id, provider: name.isEmpty ? id : name,
                                       label: label.isEmpty || label == "default" ? nil : label, hasEnded: hasEnded(signIn))
            }
        }
        .sorted { OpenCodeIntegration.isBefore(($0.integrationID, $0.provider), ($1.integrationID, $1.provider)) }
    }

    /// A provider's connections that are sign-ins (not keys, nor from the environment).
    private static func signIns(of entry: [String: Any]) -> [[String: Any]] {
        ((entry["connections"] as? [[String: Any]]) ?? []).filter { $0["type"] as? String == "credential" && $0["method"] as? String == "oauth" }
    }

    private static func hasEnded(_ signIn: [String: Any]) -> Bool { (signIn["status"] as? [String: Any])?["status"] as? String == "needs_auth" }

    /// The answers a method's form needs: each field's default, else its first option; nil when a required field has
    /// neither (Aere doesn't ask for typed answers here). A field whose `when` doesn't hold for the answers so far is
    /// left out: GitHub Copilot requires an Enterprise address only once Enterprise is picked.
    static func answer(for form: Any?) -> [String: String]? {
        guard let fields = form as? [[String: Any]] else { return [:] }
        var answer: [String: String] = [:]
        for field in fields {
            guard let key = field["key"] as? String, !key.isEmpty, applies(field["when"], to: answer) else { continue }
            if let value = field["default"] as? String {
                answer[key] = value
            } else if let first = (field["options"] as? [[String: Any]])?.first?["value"] as? String {
                answer[key] = first
            } else if field["required"] as? Bool == true {
                return nil
            }
        }
        return answer
    }

    /// Whether every condition of a field's `when` holds. A condition Aere doesn't know counts as holding.
    private static func applies(_ when: Any?, to answer: [String: String]) -> Bool {
        ((when as? [[String: Any]]) ?? []).allSatisfy { condition in
            guard let key = condition["key"] as? String, let value = condition["value"] as? String else { return true }
            switch condition["op"] as? String {
            case "eq"?: return answer[key] == value
            case "neq"?: return answer[key] != value
            default: return true
            }
        }
    }

    static func attempt(_ object: [String: Any]?, integrationID: String) -> OpenCodeSignInAttempt? {
        guard let object, let attemptID = object["attemptID"] as? String, isSafeSegment(attemptID),
              let text = object["url"] as? String, let url = URL(string: text),
              let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http", url.host?.isEmpty == false else { return nil }
        let instructions = String(AgentChatText.line((object["instructions"] as? String) ?? "").prefix(300))
        let mode: OpenCodeSignInAttempt.Mode = object["mode"] as? String == "code" ? .code : .automatic
        return OpenCodeSignInAttempt(integrationID: integrationID, attemptID: attemptID, url: url, instructions: instructions,
                                     mode: mode, acceptsPaste: object["paste"] as? Bool == true)
    }

    static func status(_ object: [String: Any]?) -> OpenCodeSignInStatus {
        switch object?["status"] as? String {
        case "complete"?: return .complete
        case "failed"?:
            let message = AgentChatText.line((object?["message"] as? String) ?? "")
            return .failed(message.isEmpty ? "The sign-in didn't finish." : String(message.prefix(200)))
        case "expired"?: return .expired
        default: return .pending
        }
    }
}

/// Refuses every redirect (the sign-in service is only ever asked on 127.0.0.1).
nonisolated private final class OpenCodeNoRedirects: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        // The completion-handler form on purpose: Swift 6.4.4 crashes compiling the `async` one here.
        completionHandler(nil)
    }
}
