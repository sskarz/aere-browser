import AereAgentKit
@testable import Aere_Browser
import Foundation
import os

/// (Agents redesign, PR 1) Stand-ins, on the local fixture server, for what "Your own keys" asks before saving: each
/// service's "list models" (or OpenRouter's "this key") endpoint, which accepts only its good key and answers the way the
/// real one does for a refused key; and Ollama's / LM Studio's model lists. Nothing here reaches the network.
final class AgentServiceCheckFixture: @unchecked Sendable {
    static let anthropicKey = "sk-ant-fixture-good-0123456789"
    static let openAIKey = "sk-fixture-good-openai-0123456789"
    static let geminiKey = "AIzaFixtureGoodGemini0123456789"
    /// OpenRouter: a pasted key, and the one `AgentOAuthFixture` mints.
    static let openRouterKeys = ["sk-or-v1-fixture-good-0123456789", AgentOAuthFixture.openRouterKey]
    /// A refused key of the right shape for each service.
    static let badAnthropicKey = "sk-ant-fixture-bad-0123456789"
    /// The key the "keyed" OpenAI-style server (vLLM / LiteLLM stand-in) wants.
    static let serverKey = "fixture-server-key-0123456789"

    private struct State: Sendable {
        var requests: [String] = []
        /// Seconds every check waits before it answers (a slow service).
        var delay: TimeInterval = 0
        var ollamaModels = ["llama-a", "llama-b", "llama-c"]
        var lmStudioModels = ["studio-x"]
        /// When set, every service check answers this status instead (403 a limited key, 503 a busy service…).
        var forcedStatus: Int?
        /// The Authorization headers the keyed server got.
        var serverAuthorizations: [String] = []
    }

    let server: LocalHTTPFixtureServer
    private let state = OSAllocatedUnfairLock(initialState: State())

    init(server: LocalHTTPFixtureServer) { self.server = server }

    var base: URL { server.primaryBaseURL }

    /// The check endpoints of this fixture, with short timeouts.
    var config: AgentServiceCheckConfig {
        AgentServiceCheckConfig(anthropicModels: base.appendingPathComponent("checks/anthropic/v1/models"),
                                openAIModels: base.appendingPathComponent("checks/openai/v1/models"),
                                geminiModels: base.appendingPathComponent("checks/gemini/v1beta/models"),
                                openRouterKey: base.appendingPathComponent("checks/openrouter/api/v1/key"),
                                timeout: 5, localTimeout: 2)
    }

    /// Where the fake Ollama and LM Studio answer.
    var ollamaAddress: String { base.appendingPathComponent("ollama").absoluteString }
    var lmStudioAddress: String { base.appendingPathComponent("lmstudio/v1").absoluteString }
    /// An address where nothing answers.
    static let deadAddress = "http://127.0.0.1:9"

    /// The paths asked, in order.
    var requests: [String] { state.withLock { $0.requests } }
    /// The paths asked of the services' check endpoints (not Ollama / LM Studio, which the table looks for by itself).
    var serviceRequests: [String] { requests.filter { $0.hasPrefix("/checks/") } }
    var delay: TimeInterval {
        get { state.withLock { $0.delay } }
        set { state.withLock { $0.delay = newValue } }
    }
    var forcedStatus: Int? {
        get { state.withLock { $0.forcedStatus } }
        set { state.withLock { $0.forcedStatus = newValue } }
    }
    var serverAuthorizations: [String] { state.withLock { $0.serverAuthorizations } }
    /// An OpenAI-style server that wants `serverKey` as a bearer token.
    var keyedServerAddress: String { base.appendingPathComponent("keyed/v1").absoluteString }
    var ollamaModels: [String] {
        get { state.withLock { $0.ollamaModels } }
        set { state.withLock { $0.ollamaModels = newValue } }
    }

    /// Points `AgentCredentials` at this fixture: its checks, and Ollama / LM Studio "running on this Mac".
    @MainActor
    func install(ollamaRunning: Bool = true, lmStudioRunning: Bool = false) {
        server.registerRoute("/checks/anthropic/v1/models") { [self] request in
            keyed(request, good: request.headers["x-api-key"] == Self.anthropicKey && request.headers["anthropic-version"] != nil)
        }
        server.registerRoute("/checks/openai/v1/models") { [self] request in
            keyed(request, good: request.headers["authorization"] == "Bearer \(Self.openAIKey)")
        }
        server.registerRoute("/checks/gemini/v1beta/models") { [self] request in
            guard request.headers["x-goog-api-key"] == Self.geminiKey else {
                // Gemini answers a wrong key with 400 and API_KEY_INVALID, not 401.
                return reply(request, Self.json(["error": ["code": 400, "status": "INVALID_ARGUMENT",
                                                           "details": [["reason": "API_KEY_INVALID"]]]], status: 400))
            }
            return reply(request, Self.json(["models": []]))
        }
        server.registerRoute("/checks/openrouter/api/v1/key") { [self] request in
            keyed(request, good: Self.openRouterKeys.contains { request.headers["authorization"] == "Bearer \($0)" })
        }
        server.registerRoute("/ollama/api/tags") { [self] request in
            reply(request, Self.json(["models": ollamaModels.map { ["name": $0] }]))
        }
        server.registerRoute("/keyed/v1/models") { [self] request in
            let auth = request.headers["authorization"] ?? ""
            state.withLock { $0.serverAuthorizations.append(auth) }
            guard auth == "Bearer \(Self.serverKey)" else {
                return reply(request, Self.json(["error": ["message": "missing or bad key"]], status: 401))
            }
            return reply(request, Self.json(["data": [["id": "served-a"], ["id": "served-b"]]]))
        }
        server.registerRoute("/lmstudio/v1/models") { [self] request in
            reply(request, Self.json(["data": state.withLock { $0.lmStudioModels }.map { ["id": $0] }]))
        }
        let credentials = AgentCredentials.shared
        credentials.serviceCheckConfig = config
        credentials.localServerAddresses = [
            .ollama: ollamaRunning ? ollamaAddress : Self.deadAddress,
            .lmstudio: lmStudioRunning ? lmStudioAddress : Self.deadAddress,
        ]
    }

    private func keyed(_ request: LocalHTTPFixtureServer.RecordedRequest, good: Bool) -> LocalHTTPFixtureServer.HTTPResponse {
        reply(request, good ? Self.json(["data": []]) : Self.json(["error": ["message": "invalid x-api-key"]], status: 401))
    }

    private func reply(_ request: LocalHTTPFixtureServer.RecordedRequest,
                       _ given: LocalHTTPFixtureServer.HTTPResponse) -> LocalHTTPFixtureServer.HTTPResponse {
        let (wait, forced) = state.withLock { state -> (TimeInterval, Int?) in
            state.requests.append(request.path)
            return (state.delay, state.forcedStatus)
        }
        var response = given
        if let forced, request.path.hasPrefix("/checks/") {
            response = Self.json(["error": ["message": "forced \(forced)"]], status: forced)
        }
        guard wait > 0 else { return response }
        return LocalHTTPFixtureServer.HTTPResponse(statusCode: response.statusCode, statusText: response.statusText,
                                                   contentType: response.contentType, body: response.body, delay: wait)
    }

    private static func json(_ object: [String: Any], status: Int = 200) -> LocalHTTPFixtureServer.HTTPResponse {
        LocalHTTPFixtureServer.HTTPResponse(statusCode: status, statusText: status == 200 ? "OK" : "Error", contentType: "application/json",
                                            body: (try? JSONSerialization.data(withJSONObject: object)) ?? Data())
    }
}
