import AereAgentKit
@testable import Aere_Browser
import CryptoKit
import Foundation
import os
import XCTest

/// What the fake "browser" saw while it followed sign-in addresses.
final class BrowserTrace: @unchecked Sendable {
    private let lock = OSAllocatedUnfairLock(initialState: [URL]())
    private let statuses = OSAllocatedUnfairLock(initialState: [Int]())
    var opened: [URL] { lock.withLock { $0 } }
    func record(_ url: URL) { lock.withLock { $0.append(url) } }
    func recordStatus(_ status: Int) { statuses.withLock { $0.append(status) } }
    var callbackStatuses: [Int] { statuses.withLock { $0 } }
}

/// (M18 Phase 4, credentials stream) The browser sign-ins against a fixture authorization server, through the real
/// loopback listener, the real token exchange over URLSession and the real refresh actor.
extension AgentSettingsE2ETests {
    private func makeFixture() -> AgentOAuthFixture {
        let fixture = AgentOAuthFixture(server: fixtureServer)
        fixture.install()
        CredentialsTestState.fixture = fixture
        AgentCredentials.shared.resetForTests()
        AgentCredentials.shared.chatGPTConfig = fixture.chatGPTConfig
        AgentCredentials.shared.openRouterConfig = fixture.openRouterConfig
        return fixture
    }

    /// The sign-in address is followed the way a browser would: redirects included, response ignored.
    private func followLikeBrowser(trace: BrowserTrace, beforeFollowing: (@Sendable (URL) async -> Void)? = nil) -> @Sendable (URL) async -> Void {
        { url in
            trace.record(url)
            if let beforeFollowing { await beforeFollowing(url) }
            let session = URLSession(configuration: .ephemeral)
            Task.detached { _ = try? await session.data(from: url) }
        }
    }

    private func status(of url: URL) async -> Int? {
        let session = URLSession(configuration: .ephemeral)
        return (try? await session.data(from: url)).flatMap { ($0.1 as? HTTPURLResponse)?.statusCode }
    }

    private func option(_ id: String) throws -> AgentAccountOption {
        try XCTUnwrap(AgentAccountCatalog.option(id: id))
    }

    private func profileID() throws -> UUID {
        try XCTUnwrap(AgentCredentials.shared.target(), "a browser window with a profile").id
    }

    func testSignInWithChatGPTAgainstFixtureServer() async throws {
        let fixture = makeFixture()
        let profile = try profileID()
        let chatgpt = try option("chatgpt")
        let credentials = AgentCredentials.shared

        try await scenario("full sign-in: PKCE, state, loopback callback, token exchange, tokens stored") {
            credentials.openURL = followLikeBrowser(trace: BrowserTrace())
            let problem = await credentials.connect(chatgpt, profileID: profile)
            XCTAssertNil(problem)
            let stored = await credentials.store.credential(provider: .chatgpt, account: "default", profileID: profile)
            XCTAssertEqual(stored?.secret, "access-1")
            XCTAssertEqual(stored?.refreshToken, AgentOAuthFixture.refreshToken0)
            XCTAssertEqual(stored?.metadata["email"], "fixture@example.test")
            let expires = try XCTUnwrap(stored?.expiresAt)
            XCTAssertEqual(expires.timeIntervalSinceNow, 3600, accuracy: 60)
            XCTAssertEqual(credentials.openedURLs.count, 1)

            let query = try XCTUnwrap(fixture.authorizeQueries.first)
            XCTAssertEqual(query["response_type"], "code")
            XCTAssertEqual(query["code_challenge_method"], "S256")
            XCTAssertGreaterThanOrEqual(query["state"]?.count ?? 0, 24)
            XCTAssertTrue(query["redirect_uri"]?.hasPrefix("http://127.0.0.1:") == true)
            XCTAssertEqual(query["scope"], "openid profile email offline_access")
            let exchange = try XCTUnwrap(fixture.tokenRequests(grant: "authorization_code").first)
            XCTAssertEqual(AgentPKCE.challenge(forVerifier: exchange["code_verifier"] ?? ""), query["code_challenge"])
            XCTAssertEqual(exchange["redirect_uri"], query["redirect_uri"])
            XCTAssertGreaterThanOrEqual(exchange["code_verifier"]?.count ?? 0, 43)
        }

        try await scenario("a callback with the wrong state is refused and the real one still works; a second callback finds nothing") {
            let before = fixture.tokenRequests(grant: "authorization_code").count
            let trace = BrowserTrace()
            let forged = followLikeBrowser(trace: trace) { [self] url in
                let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
                let redirect = items.first { $0.name == "redirect_uri" }?.value ?? ""
                let forgedStatus = await status(of: URL(string: "\(redirect)?code=attacker&state=guess")!)
                let wrongPath = await status(of: URL(string: "http://127.0.0.1:\(URL(string: redirect)?.port ?? 0)/elsewhere?code=x")!)
                trace.recordStatus(forgedStatus ?? -1)
                trace.recordStatus(wrongPath ?? -1)
            }
            credentials.openURL = forged
            let problem = await credentials.connect(chatgpt, profileID: profile)
            XCTAssertNil(problem, "the forged request did not end the wait")
            XCTAssertEqual(trace.callbackStatuses, [400, 404])
            XCTAssertEqual(fixture.tokenRequests(grant: "authorization_code").count, before + 1, "the forged code was never exchanged")
            // The listener is gone after the one valid callback.
            let redirect = try XCTUnwrap(URLComponents(url: trace.opened[0], resolvingAgainstBaseURL: false)?.queryItems?
                .first { $0.name == "redirect_uri" }?.value)
            let state = try XCTUnwrap(URLComponents(url: trace.opened[0], resolvingAgainstBaseURL: false)?.queryItems?
                .first { $0.name == "state" }?.value)
            let second = await status(of: URL(string: "\(redirect)?code=again&state=\(state)")!)
            XCTAssertNil(second, "nothing listens after the first valid callback")
        }

        try await scenario("a forged state from the provider side never reaches the token endpoint (times out)") {
            fixture.mode = .wrongState
            var config = fixture.chatGPTConfig
            config.timeout = 1.0
            credentials.chatGPTConfig = config
            let before = fixture.tokenRequests(grant: "authorization_code").count
            credentials.openURL = followLikeBrowser(trace: BrowserTrace())
            let problem = await credentials.connect(chatgpt, profileID: profile)
            XCTAssertEqual(problem, AgentCredentials.message(for: .timedOut))
            XCTAssertEqual(fixture.tokenRequests(grant: "authorization_code").count, before)
        }

        try await scenario("timeout closes the listener") {
            fixture.mode = .stall
            var config = fixture.chatGPTConfig
            config.timeout = 0.6
            credentials.chatGPTConfig = config
            let trace = BrowserTrace()
            credentials.openURL = { url in trace.record(url) }
            let problem = await credentials.connect(chatgpt, profileID: profile)
            XCTAssertEqual(problem, AgentCredentials.message(for: .timedOut))
            let redirect = try XCTUnwrap(URLComponents(url: trace.opened[0], resolvingAgainstBaseURL: false)?.queryItems?
                .first { $0.name == "redirect_uri" }?.value)
            let after = await status(of: URL(string: "\(redirect)?code=late&state=x")!)
            XCTAssertNil(after)
        }

        try await scenario("denied in the browser stores nothing") {
            fixture.mode = .deny
            credentials.chatGPTConfig = fixture.chatGPTConfig
            await credentials.removeAllAccounts(profileID: profile)
            credentials.openURL = followLikeBrowser(trace: BrowserTrace())
            let problem = await credentials.connect(chatgpt, profileID: profile)
            XCTAssertEqual(problem, AgentCredentials.message(for: .denied("access_denied")))
            let accounts = await credentials.accounts(profileID: profile)
            XCTAssertTrue(accounts.isEmpty)
        }

        try await scenario("cancelling while the browser is open ends the wait at once") {
            fixture.mode = .stall
            credentials.chatGPTConfig = fixture.chatGPTConfig
            let trace = BrowserTrace()
            credentials.openURL = { url in trace.record(url) }
            let task = Task { await credentials.connect(chatgpt, profileID: profile) }
            let opened = await waitUntil(timeout: 5) { !trace.opened.isEmpty }
            XCTAssertTrue(opened)
            let started = Date()
            task.cancel()
            let problem = await task.value
            XCTAssertEqual(problem, AgentCredentials.message(for: .cancelled))
            XCTAssertLessThan(Date().timeIntervalSince(started), 3)
        }
    }

    func testConnectOpenRouterPKCEExchange() async throws {
        let fixture = makeFixture()
        let profile = try profileID()
        let openRouter = try option("openrouter")
        let credentials = AgentCredentials.shared

        try await scenario("connect mints a key with the limit and expiry asked for") {
            let trace = BrowserTrace()
            credentials.openURL = followLikeBrowser(trace: trace) { url in
                // Guessing the callback address (wrong path) gets nothing; only the secret path works.
                let callback = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "callback_url" }?.value ?? ""
                let port = URL(string: callback)?.port ?? 0
                let guess = await URLSession(configuration: .ephemeral).statusCode(for: URL(string: "http://127.0.0.1:\(port)/openrouter/guess?code=x")!)
                trace.recordStatus(guess ?? -1)
            }
            let problem = await credentials.connect(openRouter, profileID: profile)
            XCTAssertNil(problem)
            XCTAssertEqual(trace.callbackStatuses, [404])
            let stored = await credentials.store.credential(provider: .openrouter, account: "default", profileID: profile)
            XCTAssertEqual(stored?.secret, AgentOAuthFixture.openRouterKey)
            XCTAssertEqual(stored?.metadata["limit"], "$10")
            XCTAssertEqual(stored?.metadata["hint"], String(AgentOAuthFixture.openRouterKey.suffix(4)))

            let auth = try XCTUnwrap(fixture.openRouterAuthQueries.first)
            XCTAssertEqual(auth["code_challenge_method"], "S256")
            XCTAssertEqual(auth["limit"], "10")
            let expires = try XCTUnwrap(ISO8601DateFormatter().date(from: auth["expires_at"] ?? ""))
            XCTAssertEqual(expires.timeIntervalSinceNow, 30 * 86_400, accuracy: 120)
            XCTAssertTrue(auth["callback_url"]?.contains("/openrouter/") == true)
            XCTAssertEqual(stored?.expiresAt?.timeIntervalSinceNow ?? 0, 30 * 86_400, accuracy: 120)

            let body = try XCTUnwrap(fixture.openRouterKeyBodies.first)
            XCTAssertEqual(body["code_challenge_method"] as? String, "S256")
            XCTAssertEqual(AgentPKCE.challenge(forVerifier: body["code_verifier"] as? String ?? ""), auth["code_challenge"])
        }

        try await scenario("the fixture checks the verifier: a wrong one or a replayed code gets no key") {
            let pkce = AgentPKCE()
            let code = fixture.issueOpenRouterCode(challenge: pkce.challenge)
            func exchange(verifier: String) async throws -> Int {
                var request = URLRequest(url: fixture.openRouterConfig.keysURL)
                request.httpMethod = "POST"
                request.setValue("application/json", forHTTPHeaderField: "Content-Type")
                request.httpBody = try JSONSerialization.data(withJSONObject: ["code": code, "code_verifier": verifier, "code_challenge_method": "S256"])
                let (_, response) = try await URLSession(configuration: .ephemeral).data(for: request)
                return (response as? HTTPURLResponse)?.statusCode ?? 0
            }
            let wrong = try await exchange(verifier: "wrong-verifier-0123456789012345678901234567890")
            XCTAssertEqual(wrong, 400)
            let right = try await exchange(verifier: pkce.verifier)
            XCTAssertEqual(right, 200)
            let replay = try await exchange(verifier: pkce.verifier)
            XCTAssertEqual(replay, 400)
        }
    }

    func testRefreshTokensRotateOneRequestAtATime() async throws {
        let fixture = makeFixture()
        let profile = UUID()
        let store = InMemoryAgentCredentialStore()
        let refresher = AgentOAuthRefresher(store: store, config: { fixture.chatGPTConfig })
        func save(refresh: String, expiresIn: TimeInterval) async {
            _ = await store.save(AgentCredential(secret: "access-old", refreshToken: refresh, expiresAt: Date().addingTimeInterval(expiresIn),
                                                 scopes: ["openid"], metadata: ["email": "keep@example.test"]),
                                 provider: .chatgpt, account: "default", profileID: profile)
        }

        try await scenario("many callers on an expired token send exactly one refresh and all get the new token") {
            fixture.refreshDelay = 0.4
            await save(refresh: AgentOAuthFixture.refreshToken0, expiresIn: -10)
            let tokens = try await withThrowingTaskGroup(of: String.self) { group -> [String] in
                for _ in 0..<8 { group.addTask { try await refresher.accessToken(profileID: profile) } }
                var all: [String] = []
                for try await token in group { all.append(token) }
                return all
            }
            XCTAssertEqual(Set(tokens), ["access-1"])
            XCTAssertEqual(tokens.count, 8)
            XCTAssertEqual(fixture.tokenRequests(grant: "refresh_token").count, 1)
            XCTAssertEqual(refresher.refreshRequestCount, 1)
            XCTAssertEqual(fixture.rotations, 1)
            let stored = await store.credential(provider: .chatgpt, account: "default", profileID: profile)
            XCTAssertEqual(stored?.refreshToken, "refresh-1", "the rotated refresh token was saved before any caller got its answer")
            XCTAssertEqual(stored?.secret, "access-1")
            XCTAssertEqual(stored?.metadata["email"], "keep@example.test", "metadata survives a refresh")
            XCTAssertGreaterThan(stored?.expiresAt?.timeIntervalSinceNow ?? 0, 3000)
        }

        try await scenario("a valid token is returned without any request") {
            let token = try await refresher.accessToken(profileID: profile)
            XCTAssertEqual(token, "access-1")
            XCTAssertEqual(fixture.tokenRequests(grant: "refresh_token").count, 1)
        }

        try await scenario("the next expiry refreshes again with the rotated token (a stale one would be refused)") {
            await save(refresh: fixture.currentRefreshToken, expiresIn: 5) // inside the 60 s skew
            let tokens = try await withThrowingTaskGroup(of: String.self) { group -> [String] in
                for _ in 0..<5 { group.addTask { try await refresher.accessToken(profileID: profile) } }
                var all: [String] = []
                for try await token in group { all.append(token) }
                return all
            }
            XCTAssertEqual(Set(tokens), ["access-2"])
            XCTAssertEqual(fixture.tokenRequests(grant: "refresh_token").count, 2)
            XCTAssertEqual(fixture.rotations, 2)
            let stored = await store.credential(provider: .chatgpt, account: "default", profileID: profile)
            XCTAssertEqual(stored?.refreshToken, "refresh-2")
        }

        try await scenario("a refused refresh token is reported and nothing is overwritten") {
            fixture.refreshDelay = 0
            await save(refresh: "refresh-stale", expiresIn: -10)
            do {
                _ = try await refresher.accessToken(profileID: profile)
                XCTFail("a stale refresh token must be refused")
            } catch {
                XCTAssertEqual(error as? AgentSignInError, .refreshRejected)
            }
            let stored = await store.credential(provider: .chatgpt, account: "default", profileID: profile)
            XCTAssertEqual(stored?.refreshToken, "refresh-stale")
            // After the failure a later call tries again (nothing is stuck in flight).
            await save(refresh: fixture.currentRefreshToken, expiresIn: -10)
            let token = try await refresher.accessToken(profileID: profile)
            XCTAssertEqual(token, "access-3")
        }

        try await scenario("no sign-in or no refresh token") {
            do { _ = try await refresher.accessToken(profileID: UUID()); XCTFail("no account") } catch {
                XCTAssertEqual(error as? AgentSignInError, .noRefreshToken)
            }
            _ = await store.save(AgentCredential(secret: "access-only", expiresAt: Date().addingTimeInterval(-5)),
                                 provider: .chatgpt, account: "default", profileID: profile)
            do { _ = try await refresher.accessToken(profileID: profile); XCTFail("no refresh token") } catch {
                XCTAssertEqual(error as? AgentSignInError, .noRefreshToken)
            }
        }
    }
}

private extension URLSession {
    /// The status code of a GET, nil when nothing answered.
    func statusCode(for url: URL) async -> Int? {
        (try? await data(from: url)).flatMap { ($0.1 as? HTTPURLResponse)?.statusCode }
    }
}
