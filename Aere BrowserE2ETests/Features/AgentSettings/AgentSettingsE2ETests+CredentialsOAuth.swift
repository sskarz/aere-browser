import AereAgentKit
@testable import Aere_Browser
import CryptoKit
import Foundation
import os
import XCTest

/// What the fake "browser" saw while it followed sign-in addresses.
nonisolated final class BrowserTrace: @unchecked Sendable {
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
        // (Agents redesign PR 1) The minted key is checked before it is kept: against the local fixture.
        AgentServiceCheckFixture(server: fixtureServer).install()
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

    /// (2026-12-13) "Sign in with ChatGPT" is Codex's own sign-in: Aere opens exactly the address Codex gives, Codex
    /// finishes it and keeps the account; Aere's Keychain stays empty.
    func testSignInWithChatGPTRunsCodexsOwnSignIn() async throws {
        _ = makeFixture()
        let profile = try profileID()
        let chatgpt = try option("chatgpt")
        let credentials = AgentCredentials.shared

        await scenario("Codex isn't set up: nothing opens and the line says so") {
            credentials.codexLaunch = { nil }
            let trace = BrowserTrace()
            credentials.openURL = { url in trace.record(url) }
            let problem = await credentials.connect(chatgpt, profileID: profile)
            XCTAssertEqual(problem, "Set up Codex first, then sign in.")
            XCTAssertTrue(trace.opened.isEmpty)
            let lookup = await credentials.codexAccount()
            XCTAssertEqual(lookup, .notInstalled)
        }

        let file = try useFakeCodexAccount()

        try await scenario("full sign-in: Codex's address opens unchanged, Codex keeps the account, Aere stores nothing") {
            let before = await credentials.codexAccount()
            XCTAssertEqual(before, .state(.signedOut))
            credentials.openURL = followLikeBrowser(trace: BrowserTrace())
            let problem = await credentials.connect(chatgpt, profileID: profile)
            XCTAssertNil(problem)
            XCTAssertEqual(credentials.openedURLs.count, 1)
            let opened = try XCTUnwrap(credentials.openedURLs.first)
            XCTAssertEqual(opened.path, "/oauth/authorize")
            XCTAssertEqual(opened.query, Self.fakeCodexAuthQuery, "the address is opened exactly as Codex gave it")
            XCTAssertEqual(fakeCodexAccount(file)?["email"] as? String, "fixture@example.test")
            let after = await credentials.codexAccount()
            XCTAssertEqual(after, .state(.chatGPT(email: "fixture@example.test", plan: "plus")))
            let stored = await credentials.store.credential(provider: .chatgpt, account: "default", profileID: profile)
            XCTAssertNil(stored, "ChatGPT tokens stay with Codex")
        }

        await scenario("Sign Out is Codex's own logout") {
            let removed = await credentials.remove(chatgpt, profileID: profile)
            XCTAssertTrue(removed)
            XCTAssertNil(fakeCodexAccount(file))
            let lookup = await credentials.codexAccount()
            XCTAssertEqual(lookup, .state(.signedOut))
        }

        try await scenario("declined in the browser: Codex's reason is shown and nobody is signed in") {
            try useFakeCodexAccount(login: "fail", accountFile: file)
            credentials.openURL = followLikeBrowser(trace: BrowserTrace())
            let problem = await credentials.connect(chatgpt, profileID: profile)
            XCTAssertEqual(problem, "The sign-in didn't finish: access_denied")
            XCTAssertNil(fakeCodexAccount(file))
        }

        try await scenario("cancelling while the browser is open ends the wait at once and tells Codex") {
            try useFakeCodexAccount(accountFile: file)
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
            // Codex's sign-in page is gone with it: opening the old address now finds nothing.
            let late = await status(of: try XCTUnwrap(trace.opened.first))
            XCTAssertNil(late)
            XCTAssertNil(fakeCodexAccount(file))
        }

        await scenario("a sign-in nobody finishes times out and is cancelled") {
            credentials.codexSignInTimeout = 0.8
            credentials.openURL = { _ in }
            let problem = await credentials.connect(chatgpt, profileID: profile)
            XCTAssertEqual(problem, AgentCredentials.message(for: .timedOut))
            credentials.codexSignInTimeout = CodexAccount.signInTimeout
        }

        await scenario("Codex that can't start gives a plain message") {
            let broken = AgentChatLaunch(protocolKind: .codexAppServer, executable: URL(fileURLWithPath: "/nonexistent/codex"),
                                         arguments: ["app-server"], environment: [:], workingDirectory: nil)
            credentials.codexLaunch = { broken }
            let problem = await credentials.connect(chatgpt, profileID: profile)
            XCTAssertEqual(problem, "Codex couldn't be started. Try setting it up again.")
            let lookup = await credentials.codexAccount()
            if case .failed = lookup {} else { XCTFail("\(lookup)") }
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

        await scenario("no sign-in or no refresh token") {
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
