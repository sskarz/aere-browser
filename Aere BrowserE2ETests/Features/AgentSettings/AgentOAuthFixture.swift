import AereAgentKit
import Foundation
import os

/// (M18 Phase 4, credentials stream) A fixture authorization server on the test's `fixtureServer`: the authorize page of
/// the ChatGPT-style flow (redirects to the loopback address like a browser would be sent), its token endpoint (code
/// exchange with the PKCE verifier checked, rotating refresh tokens that reject reuse), and OpenRouter's auth page and
/// key exchange. Nothing here talks to a real provider.
final class AgentOAuthFixture: @unchecked Sendable {
    /// What the authorize page does with a request that passed its checks.
    enum AuthorizeMode: Sendable {
        case approve
        /// Redirects with a different `state` (a forged callback).
        case wrongState
        case deny
        /// Never redirects (the user walked away).
        case stall
    }

    struct Grant: Sendable {
        var challenge: String
        var redirectURI: String
        var used = false
    }

    private struct State: Sendable {
        var mode = AuthorizeMode.approve
        var grants: [String: Grant] = [:]
        var authorizeQueries: [[String: String]] = []
        var tokenBodies: [[String: String]] = []
        var currentRefresh = "refresh-0"
        var rotations = 0
        var accessCounter = 0
        var refreshDelay: TimeInterval = 0
        var openRouterGrants: [String: Grant] = [:]
        var openRouterAuthQueries: [[String: String]] = []
        var openRouterKeyBodies: [[String: Any]] = []
    }

    static let clientID = "fixture_client"
    static let refreshToken0 = "refresh-0"
    static let openRouterKey = "sk-or-v1-fixture-key-0123456789"

    let server: LocalHTTPFixtureServer
    private let state = OSAllocatedUnfairLock(initialState: State())

    init(server: LocalHTTPFixtureServer) { self.server = server }

    var base: URL { server.primaryBaseURL }

    var chatGPTConfig: AgentChatGPTConfig {
        AgentChatGPTConfig(authorizeURL: base.appendingPathComponent("oauth/authorize"), tokenURL: base.appendingPathComponent("oauth/token"),
                           clientID: Self.clientID, callbackPort: 0, callbackPath: "/auth/callback",
                           scopes: ["openid", "profile", "email", "offline_access"], timeout: 10)
    }

    var openRouterConfig: AgentOpenRouterConfig {
        AgentOpenRouterConfig(authURL: base.appendingPathComponent("openrouter/auth"), keysURL: base.appendingPathComponent("openrouter/keys"),
                              callbackPort: 0, timeout: 10)
    }

    var mode: AuthorizeMode {
        get { state.withLock { $0.mode } }
        set { state.withLock { $0.mode = newValue } }
    }
    var refreshDelay: TimeInterval {
        get { state.withLock { $0.refreshDelay } }
        set { state.withLock { $0.refreshDelay = newValue } }
    }
    var currentRefreshToken: String { state.withLock { $0.currentRefresh } }
    var rotations: Int { state.withLock { $0.rotations } }
    var authorizeQueries: [[String: String]] { state.withLock { $0.authorizeQueries } }
    var tokenBodies: [[String: String]] { state.withLock { $0.tokenBodies } }
    var openRouterAuthQueries: [[String: String]] { state.withLock { $0.openRouterAuthQueries } }
    var openRouterKeyBodies: [[String: Any]] { state.withLock { $0.openRouterKeyBodies } }
    /// Token requests of one grant type.
    func tokenRequests(grant: String) -> [[String: String]] { tokenBodies.filter { $0["grant_type"] == grant } }

    func install() {
        server.registerRoute("/oauth/authorize") { [self] in authorize($0) }
        server.registerRoute("/oauth/token") { [self] in token($0) }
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

    private static func fakeIDToken(email: String) -> String {
        func b64(_ object: [String: Any]) -> String {
            ((try? JSONSerialization.data(withJSONObject: object))?.base64EncodedString() ?? "")
                .replacingOccurrences(of: "=", with: "").replacingOccurrences(of: "+", with: "-")
                .replacingOccurrences(of: "/", with: "_")
        }
        return b64(["alg": "none"]) + "." + b64(["email": email, "sub": "fixture-user"]) + "."
    }

    // MARK: - ChatGPT-style flow

    private func authorize(_ request: LocalHTTPFixtureServer.RecordedRequest) -> LocalHTTPFixtureServer.HTTPResponse {
        let query = Self.parse(query: request.query)
        state.withLock { $0.authorizeQueries.append(query) }
        guard query["response_type"] == "code", query["client_id"] == Self.clientID, query["code_challenge_method"] == "S256",
              let challenge = query["code_challenge"], !challenge.isEmpty,
              let redirect = query["redirect_uri"], redirect.hasPrefix("http://127.0.0.1:"),
              let authState = query["state"], !authState.isEmpty else {
            return Self.json(["error": "invalid_request"], status: 400, statusText: "Bad Request")
        }
        let mode = state.withLock { $0.mode }
        let code = "code-" + AgentPKCE.randomToken(bytes: 12)
        switch mode {
        case .stall:
            return LocalHTTPFixtureServer.HTTPResponse(contentType: "text/plain", body: Data("waiting".utf8))
        case .deny:
            return Self.redirect(to: "\(redirect)?error=access_denied&state=\(authState)")
        case .wrongState:
            state.withLock { $0.grants[code] = Grant(challenge: challenge, redirectURI: redirect) }
            return Self.redirect(to: "\(redirect)?code=\(code)&state=forged-state")
        case .approve:
            state.withLock { $0.grants[code] = Grant(challenge: challenge, redirectURI: redirect) }
            return Self.redirect(to: "\(redirect)?code=\(code)&state=\(authState)")
        }
    }

    private func token(_ request: LocalHTTPFixtureServer.RecordedRequest) -> LocalHTTPFixtureServer.HTTPResponse {
        let body = Self.parse(query: String(decoding: request.body, as: UTF8.self))
        state.withLock { $0.tokenBodies.append(body) }
        guard body["client_id"] == Self.clientID else { return Self.json(["error": "invalid_client"], status: 401, statusText: "Unauthorized") }
        switch body["grant_type"] {
        case "authorization_code":
            let result: (ok: Bool, access: String)? = state.withLock { state in
                guard let code = body["code"], var grant = state.grants[code], !grant.used,
                      grant.redirectURI == body["redirect_uri"], let verifier = body["code_verifier"],
                      AgentPKCE.challenge(forVerifier: verifier) == grant.challenge else { return nil }
                grant.used = true
                state.grants[code] = grant
                state.accessCounter += 1
                return (true, "access-\(state.accessCounter)")
            }
            guard let result else { return Self.json(["error": "invalid_grant"], status: 400, statusText: "Bad Request") }
            return Self.json(["access_token": result.access, "refresh_token": Self.refreshToken0, "expires_in": 3600,
                              "scope": "openid profile email offline_access", "id_token": Self.fakeIDToken(email: "fixture@example.test")])
        case "refresh_token":
            let outcome: (access: String, refresh: String, delay: TimeInterval)? = state.withLock { state in
                guard body["refresh_token"] == state.currentRefresh else { return nil }
                state.rotations += 1
                state.accessCounter += 1
                state.currentRefresh = "refresh-\(state.rotations)"
                return ("access-\(state.accessCounter)", state.currentRefresh, state.refreshDelay)
            }
            guard let outcome else { return Self.json(["error": "invalid_grant"], status: 400, statusText: "Bad Request") }
            return Self.json(["access_token": outcome.access, "refresh_token": outcome.refresh, "expires_in": 3600,
                              "scope": "openid profile email offline_access"], delay: outcome.delay)
        default:
            return Self.json(["error": "unsupported_grant_type"], status: 400, statusText: "Bad Request")
        }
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
