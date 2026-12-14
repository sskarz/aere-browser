//
//  AgentServiceCheck.swift
//  AereAgentKit
//
//  (Agents redesign PR 1, 2026-12-14) Settings ▸ AI Agents ▸ "Your own keys": the services a person can add, and the one
//  quiet request that tells whether a key or an address works before Aere saves it.
//
//    • A key goes only to its own service, over HTTPS, in a header (never in an address), on an ephemeral session that
//      keeps no cookies or cache and follows no redirect, and only the status and a capped answer are read:
//        Anthropic   GET https://api.anthropic.com/v1/models                        x-api-key + anthropic-version
//        OpenAI      GET https://api.openai.com/v1/models                           Authorization: Bearer
//        Gemini      GET https://generativelanguage.googleapis.com/v1beta/models    x-goog-api-key
//        OpenRouter  GET https://openrouter.ai/api/v1/key                           Authorization: Bearer
//      2xx: works. 401 (and Gemini's "API key not valid", 400 or 403): refused. 403 otherwise: a problem (the key is
//      known but may not list models, e.g. a restricted project key), which the person may save anyway. Anything else:
//      a problem in plain words.
//    • An address (Ollama, LM Studio, any OpenAI-style server) is asked for its models: Ollama's `/api/tags`, then the
//      OpenAI-style `/v1/models`. The answer only counts the models; no model is named or picked here. Nothing answering
//      means "not running". An optional key (servers such as vLLM or LiteLLM) is sent as a bearer token, and only over
//      https or to this Mac.
//    • Every request runs off the main actor (`@concurrent`): reading and parsing an answer never blocks the page.
//
//  Storage stays as it was (`AgentAccountCatalog`): what a check finds is written into the credential's listing
//  (`metadata["check"]`), which OpenCode never reads, so what OpenCode gets at launch doesn't change.
//

import Foundation

/// One kind of row in "Your own keys".
nonisolated public enum AgentKeyService: String, CaseIterable, Sendable {
    case openrouter
    /// An OpenRouter key pasted by hand (the older "OpenRouter API key" row): shown when stored, never offered.
    case openrouterKey
    case anthropic
    case openai
    case gemini
    /// The one local or OpenAI-style address OpenCode gets (Ollama, LM Studio or another server).
    case local

    /// The catalogue row it is stored as (provider + account), unchanged since the Accounts section.
    public var option: AgentAccountOption { AgentAccountCatalog.option(id: rawValue)! }

    public var provider: AgentProvider { option.provider }

    public var title: String {
        switch self {
        case .openrouter: "OpenRouter"
        case .openrouterKey: "OpenRouter (your key)"
        case .anthropic: "Anthropic"
        case .openai: "OpenAI"
        case .gemini: "Google Gemini"
        case .local: "Local model"
        }
    }

    /// How a key of this service begins, shown before the masked end ("sk-ant-…4f2a"). Nothing of the key itself.
    public var keyPrefix: String {
        switch self {
        case .anthropic: "sk-ant-"
        case .openai: "sk-"
        case .openrouter, .openrouterKey: "sk-or-"
        case .gemini, .local: ""
        }
    }

    /// "sk-ant-…4f2a" from the last four characters kept in the listing.
    public func masked(hint: String?) -> String { keyPrefix + "…" + (hint ?? "") }
}

/// A local server the "+ Add a service" menu can offer once it answers on this Mac.
nonisolated public enum AgentLocalServer: String, CaseIterable, Sendable {
    case ollama
    case lmstudio

    public var title: String {
        switch self {
        case .ollama: "Ollama"
        case .lmstudio: "LM Studio"
        }
    }

    /// Its usual address (the same ones OpenCode looks at by itself).
    public var address: String {
        switch self {
        case .ollama: "http://127.0.0.1:11434"
        case .lmstudio: "http://127.0.0.1:1234"
        }
    }

    /// The server a saved address most likely is, from its usual port; nil for any other address.
    public static func matching(_ url: URL) -> AgentLocalServer? {
        guard let port = url.port else { return nil }
        return allCases.first { URL(string: $0.address)?.port == port }
    }
}

/// What one check found. `storedValue` is what the listing keeps.
nonisolated public enum AgentServiceCheckResult: Equatable, Sendable {
    /// The service took the key.
    case works
    /// The address answered with this many models.
    case models(Int)
    /// The service said no to the key.
    case refused
    /// Nothing answered at the address.
    case notRunning
    /// Something else went wrong (offline, the service failed, an answer that isn't a model list): plain words.
    case problem(String)

    public var storedValue: String {
        switch self {
        case .works: "works"
        case .models(let count): "models:\(count)"
        case .refused: "refused"
        case .notRunning: "notRunning"
        case .problem: "problem"
        }
    }

    /// Reads a listing's `check` back (nil: never checked).
    public init?(storedValue: String?) {
        guard let storedValue else { return nil }
        switch storedValue {
        case "works": self = .works
        case "refused": self = .refused
        case "notRunning": self = .notRunning
        case "problem": self = .problem("")
        default:
            guard storedValue.hasPrefix("models:"), let count = Int(storedValue.dropFirst(7)), count >= 0 else { return nil }
            self = .models(count)
        }
    }

    /// Good enough to save the row.
    public var isUsable: Bool {
        switch self {
        case .works, .models: true
        case .refused, .notRunning, .problem: false
        }
    }
}

/// Where the checks go. `live` is the services' own addresses; tests point every one at a fixture server.
nonisolated public struct AgentServiceCheckConfig: Sendable, Equatable {
    public var anthropicModels: URL
    public var openAIModels: URL
    public var geminiModels: URL
    public var openRouterKey: URL
    /// How long one request may take.
    public var timeout: TimeInterval
    /// How long a local address may take to answer (a server on this Mac answers at once or not at all).
    public var localTimeout: TimeInterval

    public init(anthropicModels: URL, openAIModels: URL, geminiModels: URL, openRouterKey: URL, timeout: TimeInterval = 15,
                localTimeout: TimeInterval = 3) {
        self.anthropicModels = anthropicModels
        self.openAIModels = openAIModels
        self.geminiModels = geminiModels
        self.openRouterKey = openRouterKey
        self.timeout = timeout
        self.localTimeout = localTimeout
    }

    public static let live = AgentServiceCheckConfig(
        anthropicModels: URL(string: "https://api.anthropic.com/v1/models")!,
        openAIModels: URL(string: "https://api.openai.com/v1/models")!,
        geminiModels: URL(string: "https://generativelanguage.googleapis.com/v1beta/models")!,
        openRouterKey: URL(string: "https://openrouter.ai/api/v1/key")!)
}

nonisolated public enum AgentServiceCheck {
    /// The most of an answer that is read (a model list is tens of kilobytes).
    static let maxBodyBytes = 4 * 1_048_576

    /// Checks `key` with its own service. The key is sent only to that service's address in `config`.
    @concurrent
    public static func check(key raw: String, for service: AgentKeyService, config: AgentServiceCheckConfig) async
        -> AgentServiceCheckResult {
        let key = AgentAccountCatalog.cleanedKey(raw)
        guard !key.isEmpty, !key.contains("\0") else { return .refused }
        var request: URLRequest
        switch service {
        case .anthropic:
            request = URLRequest(url: config.anthropicModels)
            request.setValue(key, forHTTPHeaderField: "x-api-key")
            request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
        case .openai:
            request = URLRequest(url: config.openAIModels)
            request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        case .gemini:
            request = URLRequest(url: config.geminiModels)
            request.setValue(key, forHTTPHeaderField: "x-goog-api-key")
        case .openrouter, .openrouterKey:
            request = URLRequest(url: config.openRouterKey)
            request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        case .local:
            return .problem("A local model has an address, not a key.")
        }
        request.timeoutInterval = config.timeout
        let name = service.provider.displayName
        switch await fetch(request, timeout: config.timeout) {
        case .failure(let failure):
            switch failure {
            case .noAnswer: return .problem("Aere couldn't reach \(name). Check your connection and try again.")
            case .tooLarge: return .problem("\(name) sent an answer Aere couldn't read.")
            }
        case .success(let (status, body)):
            if (200..<300).contains(status) { return .works }
            if status == 401 { return .refused }
            if service == .gemini, status == 400 || status == 403 {
                let text = String(decoding: body.prefix(8_192), as: UTF8.self)
                if text.contains("API_KEY_INVALID") || text.localizedCaseInsensitiveContains("API key not valid") { return .refused }
            }
            if status == 403 {
                return .problem("\(name) knows this key but didn't let it list models (it may be limited on purpose). "
                                + "You can save it anyway.")
            }
            if status == 429 { return .problem("\(name) is busy right now. Try again in a minute.") }
            return .problem("\(name) answered with a problem (\(status)). Try again later.")
        }
    }

    /// Whether a key may be sent to `url`: over https, or to this Mac (a key never crosses the network in the clear).
    public static func maySendKey(to url: URL) -> Bool {
        if url.scheme?.lowercased() == "https" { return true }
        let host = url.host(percentEncoded: false)?.lowercased() ?? ""
        return ["127.0.0.1", "localhost", "::1", "[::1]"].contains(host)
    }

    /// Asks the server at `url` for its models: Ollama's list first, then the OpenAI-style one. `key` (optional) goes as a
    /// bearer token, only where `maySendKey(to:)` allows it.
    @concurrent
    public static func check(address url: URL, key rawKey: String? = nil, config: AgentServiceCheckConfig) async
        -> AgentServiceCheckResult {
        let key = rawKey.map(AgentAccountCatalog.cleanedKey) ?? ""
        if !key.isEmpty {
            guard maySendKey(to: url) else {
                return .problem("Aere sends a key only over https or to this Mac. Use an https address, or leave the key out.")
            }
            guard !key.contains("\0"), key.unicodeScalars.allSatisfy({ $0.isASCII && $0.value > 32 && $0.value < 127 }) else {
                return .problem("That key has spaces or characters a key can't have. Paste it again.")
            }
        }
        var base = url.absoluteString
        while base.hasSuffix("/") { base.removeLast() }
        var candidates: [(URL, String)] = []
        if base.hasSuffix("/v1") {
            if let models = URL(string: base + "/models") { candidates.append((models, "data")) }
        } else {
            if let tags = URL(string: base + "/api/tags") { candidates.append((tags, "models")) }
            if let models = URL(string: base + "/v1/models") { candidates.append((models, "data")) }
        }
        var answered = false
        for (endpoint, field) in candidates {
            var request = URLRequest(url: endpoint)
            request.timeoutInterval = config.localTimeout
            if !key.isEmpty { request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization") }
            switch await fetch(request, timeout: config.localTimeout) {
            case .failure(.noAnswer):
                // Nothing listens there: the other path won't answer either.
                if !answered { return .notRunning }
            case .failure(.tooLarge):
                answered = true
            case .success(let (status, body)):
                answered = true
                if status == 401 || status == 403 {
                    return key.isEmpty ? .problem("That server wants a key. Add its key, then try again.") : .refused
                }
                guard (200..<300).contains(status),
                      let object = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
                      let list = object[field] as? [Any] else { continue }
                return .models(list.count)
            }
        }
        return answered ? .problem("Something answered at that address, but not with a list of models.") : .notRunning
    }

    /// The local servers answering now, in menu order (a quick look, each at most `config.localTimeout`). `addresses`
    /// replaces a server's usual address (tests).
    @concurrent
    public static func runningLocalServers(config: AgentServiceCheckConfig, addresses: [AgentLocalServer: String] = [:]) async
        -> [AgentLocalServer] {
        await withTaskGroup(of: (AgentLocalServer, Bool).self) { group in
            for server in AgentLocalServer.allCases {
                let address = addresses[server] ?? server.address
                group.addTask {
                    guard let url = URL(string: address) else { return (server, false) }
                    if case .models = await check(address: url, config: config) { return (server, true) }
                    return (server, false)
                }
            }
            var found: Set<AgentLocalServer> = []
            for await (server, running) in group where running { found.insert(server) }
            return AgentLocalServer.allCases.filter(found.contains)
        }
    }

    // MARK: - HTTP

    enum FetchFailure: Error { case noAnswer, tooLarge }

    /// One GET: no cookies, cache or stored credentials, no redirect followed, at most `maxBodyBytes` read. Off the main
    /// actor: the answer is read in chunks there, never on the page's thread.
    @concurrent
    static func fetch(_ request: URLRequest, timeout: TimeInterval) async -> Result<(Int, Data), FetchFailure> {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCache = nil
        configuration.urlCredentialStorage = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = timeout
        configuration.timeoutIntervalForResource = timeout + 5
        configuration.waitsForConnectivity = false
        let session = URLSession(configuration: configuration)
        defer { session.finishTasksAndInvalidate() }
        do {
            let (bytes, response) = try await session.bytes(for: request, delegate: AgentNoRedirectDelegate())
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            if response.expectedContentLength > Int64(maxBodyBytes) { return .failure(.tooLarge) }
            var data = Data()
            var chunk: [UInt8] = []
            chunk.reserveCapacity(65_536)
            for try await byte in bytes {
                chunk.append(byte)
                if chunk.count == 65_536 {
                    data.append(contentsOf: chunk)
                    chunk.removeAll(keepingCapacity: true)
                    if data.count > maxBodyBytes { return .failure(.tooLarge) }
                }
            }
            data.append(contentsOf: chunk)
            if data.count > maxBodyBytes { return .failure(.tooLarge) }
            return .success((status, data))
        } catch {
            return .failure(.noAnswer)
        }
    }
}
