//
//  AgentOAuth.swift
//  AereAgentKit
//
//  (M18 Phase 4) "Connect OpenRouter": PKCE that mints an API key; and what every browser sign-in shares (PKCE, a token
//  endpoint's answers), which the projects' tools use too (`ProjectToolOAuth`). Every endpoint and the port are
//  configurable, so tests point them at a fixture server. Opening the authorization URL is a closure (the app opens the
//  user's browser; tests follow the URL themselves). "ChatGPT plan" is Codex's own sign-in (`CodexAccount`).
//
//  UNVERIFIED against the live provider (owner's rule: no real accounts in development): whether OpenRouter's consent page
//  honours `limit` / `expires_at` on its URL (its docs show them on the code-creation call; if ignored the user sets them
//  on OpenRouter's page).
//

import CryptoKit
import Foundation
import Security

// MARK: - PKCE

nonisolated public struct AgentPKCE: Sendable {
    public let verifier: String
    public let challenge: String

    public init() {
        verifier = Self.randomToken(bytes: 32)
        challenge = Self.challenge(forVerifier: verifier)
    }

    public static func challenge(forVerifier verifier: String) -> String {
        base64URL(Data(SHA256.hash(data: Data(verifier.utf8))))
    }

    /// `bytes` random bytes from the system generator, base64url without padding (32 bytes → 43 characters).
    public static func randomToken(bytes: Int) -> String {
        var data = Data(count: bytes)
        let status = data.withUnsafeMutableBytes { SecRandomCopyBytes(kSecRandomDefault, bytes, $0.baseAddress!) }
        precondition(status == errSecSuccess, "SecRandomCopyBytes failed")
        return base64URL(data)
    }

    static func base64URL(_ data: Data) -> String {
        data.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}

// MARK: - Plumbing

/// Refuses every redirect: a token endpoint never redirects, and following one (a 307 / 308 keeps the body) would send
/// the authorization code, the PKCE verifier or the refresh token to whatever address the answer names.
nonisolated final class AgentNoRedirectDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

/// (Project sign-in, 2026-12-22) Follows a redirect only to an address that is let through.
nonisolated final class AgentCheckedRedirectDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private let allows: @Sendable (URL) -> Bool

    init(allows: @escaping @Sendable (URL) -> Bool) { self.allows = allows }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(request.url.map(allows) == true ? request : nil)
    }
}

nonisolated enum AgentOAuthHTTP {
    /// The largest answer read from a token endpoint (a real one is a few kilobytes).
    static let maxBodyBytes = 1_048_576

    /// No cookies, no cache, no credentials, no redirects followed (a token endpoint never redirects).
    static func makeSession(timeout: TimeInterval = 30) -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = timeout
        configuration.timeoutIntervalForResource = 3 * timeout
        return URLSession(configuration: configuration)
    }

    static func formBody(_ fields: [(String, String)]) -> Data {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        let text = fields.map { name, value in
            (name.addingPercentEncoding(withAllowedCharacters: allowed) ?? "") + "="
                + (value.addingPercentEncoding(withAllowedCharacters: allowed) ?? "")
        }.joined(separator: "&")
        return Data(text.utf8)
    }

    static func post(_ url: URL, contentType: String, body: Data, headers: [String: String] = [:],
                     session: URLSession) async throws -> (Data, Int) {
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.httpBody = body
        request.setValue(contentType, forHTTPHeaderField: "Content-Type")
        for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
        return try await send(request, session: session, delegate: AgentNoRedirectDelegate())
    }

    /// (Project sign-in, 2026-12-22) A public description. A redirect is followed to an address that `allows` lets through.
    static func get(_ url: URL, session: URLSession, allows: @escaping @Sendable (URL) -> Bool) async throws -> (Data, Int) {
        try await send(URLRequest(url: url), session: session, delegate: AgentCheckedRedirectDelegate(allows: allows))
    }

    private static func send(_ request: URLRequest, session: URLSession, delegate: any URLSessionTaskDelegate) async throws -> (Data, Int) {
        var request = request
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.httpShouldHandleCookies = false
        do {
            let (bytes, response) = try await session.bytes(for: request, delegate: delegate)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            if response.expectedContentLength > Int64(maxBodyBytes) {
                throw AgentSignInError.badResponse("The sign-in service sent too much data.")
            }
            var data = Data()
            for try await byte in bytes {
                data.append(byte)
                if data.count > maxBodyBytes { throw AgentSignInError.badResponse("The sign-in service sent too much data.") }
            }
            return (data, status)
        } catch let error as AgentSignInError {
            throw error
        } catch is CancellationError {
            throw AgentSignInError.cancelled
        } catch let error as URLError where error.code == .cancelled {
            throw AgentSignInError.cancelled
        } catch {
            throw AgentSignInError.badResponse("The sign-in service could not be reached.")
        }
    }

    /// The `error` / `error_description` of a failed answer, trimmed, never the request.
    static func errorText(_ data: Data, status: Int) -> String {
        if let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            if let code = object["error"] as? String { return String(code.prefix(80)) }
            if let nested = (object["error"] as? [String: Any])?["message"] as? String { return String(nested.prefix(120)) }
        }
        return "HTTP \(status)"
    }
}

nonisolated struct AgentTokenResponse: Sendable {
    var accessToken: String
    var refreshToken: String?
    var expiresIn: TimeInterval?

    init(data: Data) throws {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let token = object["access_token"] as? String, !token.isEmpty else {
            throw AgentSignInError.badResponse("The sign-in service sent an answer Aere could not read.")
        }
        accessToken = token
        refreshToken = (object["refresh_token"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        if let seconds = object["expires_in"] as? Double { expiresIn = seconds }
        else if let seconds = object["expires_in"] as? Int { expiresIn = TimeInterval(seconds) }
        else if let text = object["expires_in"] as? String, let seconds = Double(text) { expiresIn = seconds }
        if let seconds = expiresIn { expiresIn = seconds.isFinite ? min(seconds, 315_360_000) : nil }
    }
}

// MARK: - Connect OpenRouter

nonisolated public struct AgentOpenRouterConfig: Sendable {
    public var authURL: URL
    public var keysURL: URL
    public var callbackPort: UInt16
    public var timeout: TimeInterval
    /// Credit limit asked for on the key (USD) and its lifetime.
    public var creditLimit: Int
    public var keyLifetimeDays: Int

    public init(authURL: URL, keysURL: URL, callbackPort: UInt16, timeout: TimeInterval, creditLimit: Int = 10,
                keyLifetimeDays: Int = 30) {
        self.authURL = authURL
        self.keysURL = keysURL
        self.callbackPort = callbackPort
        self.timeout = timeout
        self.creditLimit = creditLimit
        self.keyLifetimeDays = keyLifetimeDays
    }

    public static var live: AgentOpenRouterConfig {
        AgentOpenRouterConfig(authURL: URL(string: "https://openrouter.ai/auth")!,
                              keysURL: URL(string: "https://openrouter.ai/api/v1/auth/keys")!, callbackPort: 0, timeout: 300)
    }
}

nonisolated public enum AgentOpenRouterConnect {
    /// OpenRouter returns only `?code=` to the callback address, so the callback path carries a random secret segment
    /// instead of a `state` (single use, 192 bits). Nothing is stored.
    public static func connect(config: AgentOpenRouterConfig, openURL: @Sendable (URL) async -> Void, session: URLSession? = nil,
                               now: @Sendable () -> Date = { Date() }) async throws -> AgentCredential {
        let session = session ?? AgentOAuthHTTP.makeSession()
        let pkce = AgentPKCE()
        let receiver = AgentLoopbackReceiver(path: "/openrouter/" + AgentPKCE.randomToken(bytes: 24), expectedState: nil,
                                             port: config.callbackPort, timeout: config.timeout)
        let port = try await receiver.start()
        defer { receiver.cancel() }
        let expires = now().addingTimeInterval(TimeInterval(config.keyLifetimeDays) * 86_400)
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]

        var components = URLComponents(url: config.authURL, resolvingAgainstBaseURL: false)!
        components.queryItems = (components.queryItems ?? []) + [
            URLQueryItem(name: "callback_url", value: "http://127.0.0.1:\(port)\(receiver.path)"),
            URLQueryItem(name: "code_challenge", value: pkce.challenge),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
            URLQueryItem(name: "limit", value: String(config.creditLimit)),
            URLQueryItem(name: "expires_at", value: formatter.string(from: expires)),
        ]
        guard let url = components.url else { throw AgentSignInError.badResponse("Bad sign-in address.") }
        if Task.isCancelled { throw AgentSignInError.cancelled }
        await openURL(url)
        let code = try await receiver.waitForCode()

        let body = try JSONSerialization.data(withJSONObject: ["code": code, "code_verifier": pkce.verifier,
                                                               "code_challenge_method": "S256"])
        let (data, status) = try await AgentOAuthHTTP.post(config.keysURL, contentType: "application/json", body: body, session: session)
        guard (200..<300).contains(status) else { throw AgentSignInError.badResponse(AgentOAuthHTTP.errorText(data, status: status)) }
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let key = object["key"] as? String, !key.isEmpty, key.count <= AgentAccountCatalog.maxKeyLength else {
            throw AgentSignInError.badResponse("The sign-in service sent an answer Aere could not read.")
        }
        var metadata = ["hint": AgentAccountCatalog.hint(forKey: key), "limit": "$\(config.creditLimit)"]
        if let user = object["user_id"] as? String, user.count <= 100 { metadata["user"] = user }
        return AgentCredential(secret: key, expiresAt: expires, metadata: metadata)
    }
}
