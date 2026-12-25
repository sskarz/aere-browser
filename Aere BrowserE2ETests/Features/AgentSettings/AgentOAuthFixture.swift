import AereAgentKit
import Foundation
import os

/// (M18 Phase 4, credentials stream) OpenRouter's auth page and key exchange (the PKCE verifier checked) on the test's
/// `fixtureServer`. Nothing here talks to a real provider.
final class AgentOAuthFixture: @unchecked Sendable {
    struct Grant: Sendable {
        var challenge: String
        var redirectURI: String
        var used = false
    }

    private struct State: Sendable {
        var openRouterGrants: [String: Grant] = [:]
        var openRouterAuthQueries: [[String: String]] = []
        var openRouterKeyBodies: [[String: Any]] = []
    }

    static let openRouterKey = "sk-or-v1-fixture-key-0123456789"

    let server: LocalHTTPFixtureServer
    private let state = OSAllocatedUnfairLock(initialState: State())

    init(server: LocalHTTPFixtureServer) { self.server = server }

    var base: URL { server.primaryBaseURL }

    var openRouterConfig: AgentOpenRouterConfig {
        AgentOpenRouterConfig(authURL: base.appendingPathComponent("openrouter/auth"), keysURL: base.appendingPathComponent("openrouter/keys"),
                              callbackPort: 0, timeout: 10)
    }

    var openRouterAuthQueries: [[String: String]] { state.withLock { $0.openRouterAuthQueries } }
    var openRouterKeyBodies: [[String: Any]] { state.withLock { $0.openRouterKeyBodies } }

    func install() {
        server.registerRoute("/openrouter/auth") { [self] in openRouterAuth($0) }
        server.registerRoute("/openrouter/keys") { [self] in openRouterKeys($0) }
    }

    // MARK: - Parsing

    static func parse(query: String) -> [String: String] {
        var result: [String: String] = [:]
        for pair in query.split(separator: "&") {
            let parts = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            guard let name = parts.first?.removingPercentEncoding else { continue }
            result[name] = parts.count > 1 ? (String(parts[1]).replacingOccurrences(of: "+", with: " ").removingPercentEncoding ?? "") : ""
        }
        return result
    }

    private static func json(_ object: [String: Any], status: Int = 200, statusText: String = "OK",
                             delay: TimeInterval = 0) -> LocalHTTPFixtureServer.HTTPResponse {
        LocalHTTPFixtureServer.HTTPResponse(statusCode: status, statusText: statusText, contentType: "application/json",
                                            body: (try? JSONSerialization.data(withJSONObject: object)) ?? Data(), delay: delay)
    }

    private static func redirect(to location: String) -> LocalHTTPFixtureServer.HTTPResponse {
        LocalHTTPFixtureServer.HTTPResponse(statusCode: 302, statusText: "Found", contentType: "text/plain",
                                            headers: ["Location": location], body: Data())
    }

    // MARK: - OpenRouter

    /// A code as if the user had approved on OpenRouter's page for this challenge (tests that call the key exchange directly).
    func issueOpenRouterCode(challenge: String) -> String {
        let code = "orcode-" + AgentPKCE.randomToken(bytes: 12)
        state.withLock { $0.openRouterGrants[code] = Grant(challenge: challenge, redirectURI: "http://127.0.0.1:1/x") }
        return code
    }

    private func openRouterAuth(_ request: LocalHTTPFixtureServer.RecordedRequest) -> LocalHTTPFixtureServer.HTTPResponse {
        let query = Self.parse(query: request.query)
        state.withLock { $0.openRouterAuthQueries.append(query) }
        guard let callback = query["callback_url"], callback.hasPrefix("http://127.0.0.1:"), query["code_challenge_method"] == "S256",
              let challenge = query["code_challenge"] else {
            return Self.json(["error": "invalid_request"], status: 400, statusText: "Bad Request")
        }
        let code = "orcode-" + AgentPKCE.randomToken(bytes: 12)
        state.withLock { $0.openRouterGrants[code] = Grant(challenge: challenge, redirectURI: callback) }
        return Self.redirect(to: "\(callback)?code=\(code)")
    }

    private func openRouterKeys(_ request: LocalHTTPFixtureServer.RecordedRequest) -> LocalHTTPFixtureServer.HTTPResponse {
        guard let body = (try? JSONSerialization.jsonObject(with: request.body)) as? [String: Any] else {
            return Self.json(["error": ["code": 400, "message": "bad body"]], status: 400, statusText: "Bad Request")
        }
        state.withLock { $0.openRouterKeyBodies.append(body) }
        let granted: Bool = state.withLock { state in
            guard let code = body["code"] as? String, var grant = state.openRouterGrants[code], !grant.used,
                  let verifier = body["code_verifier"] as? String, AgentPKCE.challenge(forVerifier: verifier) == grant.challenge else { return false }
            grant.used = true
            state.openRouterGrants[code] = grant
            return true
        }
        guard granted else { return Self.json(["error": ["code": 400, "message": "Invalid code or verifier"]], status: 400, statusText: "Bad Request") }
        return Self.json(["key": Self.openRouterKey, "user_id": "user_fixture"])
    }
}
