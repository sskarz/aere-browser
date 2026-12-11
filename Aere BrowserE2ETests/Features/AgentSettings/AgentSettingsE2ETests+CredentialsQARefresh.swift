import AereAgentKit
@testable import Aere_Browser
import Foundation
import os
import XCTest

/// A ChatGPT-style token endpoint with rotating refresh tokens for MANY accounts: every refresh token works once.
final class RotatingTokenServer: @unchecked Sendable {
    enum Mode: Sendable { case normal, reject, fail500 }
    private struct State {
        var valid = Set<String>()
        var mode = Mode.normal
        var delay: TimeInterval = 0
        var hits = 0
        var issued = 0
        var presented: [String] = []
    }
    private let state = OSAllocatedUnfairLock(initialState: State())
    let server: LocalHTTPFixtureServer

    init(server: LocalHTTPFixtureServer) {
        self.server = server
        server.registerRoute("/rotating/token") { [self] request in respond(request) }
    }

    var tokenURL: URL { server.primaryBaseURL.appendingPathComponent("rotating/token") }
    var hits: Int { state.withLock { $0.hits } }
    var presented: [String] { state.withLock { $0.presented } }
    var valid: Set<String> { state.withLock { $0.valid } }
    var mode: Mode {
        get { state.withLock { $0.mode } }
        set { state.withLock { $0.mode = newValue } }
    }
    var delay: TimeInterval {
        get { state.withLock { $0.delay } }
        set { state.withLock { $0.delay = newValue } }
    }
    func allow(_ refreshToken: String) { state.withLock { _ = $0.valid.insert(refreshToken) } }

    private func respond(_ request: LocalHTTPFixtureServer.RecordedRequest) -> LocalHTTPFixtureServer.HTTPResponse {
        let body = AgentOAuthFixture.parse(query: String(decoding: request.body, as: UTF8.self))
        func json(_ object: [String: Any], status: Int = 200, delay: TimeInterval = 0) -> LocalHTTPFixtureServer.HTTPResponse {
            LocalHTTPFixtureServer.HTTPResponse(statusCode: status, statusText: status == 200 ? "OK" : "Error", contentType: "application/json",
                                                body: (try? JSONSerialization.data(withJSONObject: object)) ?? Data(), delay: delay)
        }
        let outcome: (mode: Mode, delay: TimeInterval, access: String?, refresh: String?) = state.withLock { state in
            state.hits += 1
            state.presented.append(body["refresh_token"] ?? "")
            switch state.mode {
            case .reject: return (.reject, state.delay, nil, nil)
            case .fail500: return (.fail500, state.delay, nil, nil)
            case .normal:
                guard let presented = body["refresh_token"], state.valid.remove(presented) != nil else { return (.reject, state.delay, nil, nil) }
                state.issued += 1
                let refresh = "rt-new-\(state.issued)"
                state.valid.insert(refresh)
                return (.normal, state.delay, "at-new-\(state.issued)", refresh)
            }
        }
        switch outcome.mode {
        case .reject: return json(["error": "invalid_grant"], status: 400, delay: outcome.delay)
        case .fail500: return json(["error": "server_error"], status: 500, delay: outcome.delay)
        case .normal:
            return json(["access_token": outcome.access ?? "", "refresh_token": outcome.refresh ?? "", "expires_in": 3600], delay: outcome.delay)
        }
    }
}

/// (M18 Phase 4, credentials stream QA) The refresh actor under concurrency, failures and cancellation.
extension AgentSettingsE2ETests {
    private func makeRefresher(_ rotating: RotatingTokenServer, store: any AgentCredentialStore,
                               session: URLSession? = nil) -> AgentOAuthRefresher {
        var config = AgentChatGPTConfig.live
        config.tokenURL = rotating.tokenURL
        config.clientID = "fixture_client"
        let fixed = config
        return AgentOAuthRefresher(store: store, config: { fixed }, session: session)
    }

    private func expired(refresh: String?, secret: String = "at-old") -> AgentCredential {
        AgentCredential(secret: secret, refreshToken: refresh, expiresAt: Date().addingTimeInterval(-10), scopes: ["openid"])
    }

    func testRefreshUnderConcurrencyFailuresAndCancellation() async throws {
        let rotating = RotatingTokenServer(server: fixtureServer)

        try await scenario("40 callers over two profiles and two accounts: exactly one refresh per account, every rotated token saved") {
            let store = InMemoryAgentCredentialStore()
            let refresher = makeRefresher(rotating, store: store)
            let profiles = [UUID(), UUID()]
            let accounts = ["default", "work"]
            for (pi, profile) in profiles.enumerated() {
                for account in accounts {
                    let token = "rt-seed-\(pi)-\(account)"
                    rotating.allow(token)
                    _ = await store.save(expired(refresh: token), provider: .chatgpt, account: account, profileID: profile)
                }
            }
            let before = rotating.hits
            var secrets: [String: Set<String>] = [:]
            await withTaskGroup(of: (String, String?).self) { group in
                for i in 0..<40 {
                    let profile = profiles[i % 2], account = accounts[(i / 2) % 2]
                    group.addTask {
                        let token = try? await refresher.accessToken(account: account, profileID: profile)
                        return ("\(profile)|\(account)", token)
                    }
                }
                for await (key, token) in group { if let token { secrets[key, default: []].insert(token) } }
            }
            XCTAssertEqual(rotating.hits - before, 4)
            XCTAssertEqual(refresher.refreshRequestCount, 4)
            XCTAssertEqual(secrets.count, 4)
            XCTAssertTrue(secrets.values.allSatisfy { $0.count == 1 }, "all callers of one account got the same token")
            for profile in profiles {
                for account in accounts {
                    let saved = await store.credential(provider: .chatgpt, account: account, profileID: profile)
                    XCTAssertTrue(rotating.valid.contains(saved?.refreshToken ?? "-"), "the saved refresh token is the live one")
                    XCTAssertEqual(secrets["\(profile)|\(account)"], [saved?.secret ?? "-"])
                }
            }
            // A caller that arrives later finds the rotated token valid and sends nothing.
            let late = try await refresher.accessToken(account: "default", profileID: profiles[0])
            XCTAssertEqual(refresher.refreshRequestCount, 4)
            XCTAssertTrue(late.hasPrefix("at-new-"))
        }

        try await scenario("a rejected or failed refresh keeps the stored sign-in; a retry then works; a newer token is not wiped") {
            let store = InMemoryAgentCredentialStore()
            let refresher = makeRefresher(rotating, store: store)
            let profile = UUID()
            rotating.allow("rt-keep")
            _ = await store.save(expired(refresh: "rt-keep"), provider: .chatgpt, account: "default", profileID: profile)

            rotating.mode = .reject
            do { _ = try await refresher.accessToken(profileID: profile); XCTFail() } catch { XCTAssertEqual(error as? AgentSignInError, .refreshRejected) }
            rotating.mode = .fail500
            do { _ = try await refresher.accessToken(profileID: profile); XCTFail() } catch {
                guard case .badResponse = error as? AgentSignInError else { return XCTFail("\(error)") }
            }
            var kept = await store.credential(provider: .chatgpt, account: "default", profileID: profile)
            XCTAssertEqual(kept?.refreshToken, "rt-keep")
            XCTAssertEqual(kept?.secret, "at-old")

            rotating.mode = .normal
            let token = try await refresher.accessToken(profileID: profile)
            XCTAssertTrue(token.hasPrefix("at-new-"))

            // Another process rotates while ours is rejected: ours must not delete or overwrite what it saved.
            rotating.mode = .reject
            rotating.delay = 0.6
            kept = await store.credential(provider: .chatgpt, account: "default", profileID: profile)
            _ = await store.save(expired(refresh: kept?.refreshToken), provider: .chatgpt, account: "default", profileID: profile)
            let pending = Task { try await refresher.accessToken(profileID: profile) }
            try await Task.sleep(nanoseconds: 200_000_000)
            let newer = AgentCredential(secret: "at-from-other-process", refreshToken: "rt-other", expiresAt: Date().addingTimeInterval(3600))
            _ = await store.save(newer, provider: .chatgpt, account: "default", profileID: profile)
            do { _ = try await pending.value; XCTFail() } catch { XCTAssertEqual(error as? AgentSignInError, .refreshRejected) }
            let after = await store.credential(provider: .chatgpt, account: "default", profileID: profile)
            XCTAssertEqual(after, newer, "a rejected refresh must not wipe a newer token")
            rotating.delay = 0
            rotating.mode = .normal
        }

        try await scenario("nothing to refresh with: no credential, no refresh token, a declined confirmation") {
            let store = InMemoryAgentCredentialStore()
            let refresher = makeRefresher(rotating, store: store)
            let profile = UUID()
            let hitsBefore = rotating.hits
            do { _ = try await refresher.accessToken(profileID: profile); XCTFail() } catch { XCTAssertEqual(error as? AgentSignInError, .noRefreshToken) }
            _ = await store.save(expired(refresh: nil), provider: .chatgpt, account: "default", profileID: profile)
            do { _ = try await refresher.accessToken(profileID: profile); XCTFail() } catch { XCTAssertEqual(error as? AgentSignInError, .noRefreshToken) }
            _ = await store.save(AgentCredential(secret: "forever", expiresAt: nil), provider: .chatgpt, account: "default", profileID: profile)
            let forever = try await refresher.accessToken(profileID: profile)
            XCTAssertEqual(forever, "forever", "no expiry: used as is")

            let authorizer = CountingAuthorizer()
            authorizer.allows = false
            let guarded = InMemoryAgentCredentialStore(authorizer: authorizer)
            _ = await guarded.save(expired(refresh: "rt-x"), provider: .chatgpt, account: "default", profileID: profile)
            let declined = makeRefresher(rotating, store: guarded)
            do { _ = try await declined.accessToken(profileID: profile); XCTFail() } catch { XCTAssertEqual(error as? AgentSignInError, .noRefreshToken) }
            XCTAssertEqual(rotating.hits, hitsBefore, "none of these reached the network")
        }

        try await scenario("a forced refresh is not satisfied by a caller that only handed back the stored token") {
            let authorizer = SlowAuthorizer(milliseconds: 500)
            let store = InMemoryAgentCredentialStore(authorizer: authorizer)
            let refresher = makeRefresher(rotating, store: store)
            let profile = UUID()
            rotating.allow("rt-force")
            let fresh = AgentCredential(secret: "at-still-valid", refreshToken: "rt-force", expiresAt: Date().addingTimeInterval(3600))
            _ = await store.save(fresh, provider: .chatgpt, account: "default", profileID: profile)
            let before = rotating.hits
            let plain = Task { try await refresher.accessToken(profileID: profile) }
            try await Task.sleep(nanoseconds: 100_000_000)
            let forced = Task { try await refresher.accessToken(profileID: profile, forceRefresh: true) }
            let plainToken = try await plain.value
            let forcedToken = try await forced.value
            XCTAssertEqual(plainToken, "at-still-valid")
            XCTAssertTrue(forcedToken.hasPrefix("at-new-"), "the 401'd token came back instead of a refreshed one: \(forcedToken)")
            XCTAssertEqual(rotating.hits - before, 1)
        }

        try await scenario("a caller that gives up mid-refresh does not lose the rotated token") {
            let store = InMemoryAgentCredentialStore()
            let refresher = makeRefresher(rotating, store: store)
            let profile = UUID()
            rotating.allow("rt-cancel")
            _ = await store.save(expired(refresh: "rt-cancel"), provider: .chatgpt, account: "default", profileID: profile)
            rotating.delay = 0.5
            let caller = Task { try await refresher.accessToken(profileID: profile) }
            try await Task.sleep(nanoseconds: 150_000_000)
            caller.cancel()
            let saved = await waitUntil(timeout: 5) { rotating.valid.contains("rt-new-\(rotating.hits)") || rotating.valid.contains(where: { $0.hasPrefix("rt-new-") }) }
            XCTAssertTrue(saved)
            let landed = await { () -> AgentCredential? in
                for _ in 0..<100 {
                    let credential = await store.credential(provider: .chatgpt, account: "default", profileID: profile)
                    if credential?.refreshToken != "rt-cancel" { return credential }
                    try? await Task.sleep(nanoseconds: 50_000_000)
                }
                return nil
            }()
            XCTAssertNotNil(landed, "the rotated refresh token reached the store although the caller left")
            XCTAssertTrue(rotating.valid.contains(landed?.refreshToken ?? "-"))
            rotating.delay = 0
        }

        try await scenario("an unreachable endpoint fails with a message and keeps the sign-in") {
            let store = InMemoryAgentCredentialStore()
            var config = AgentChatGPTConfig.live
            config.tokenURL = URL(string: "http://127.0.0.1:1/token")!
            let fixed = config
            let refresher = AgentOAuthRefresher(store: store, config: { fixed })
            let profile = UUID()
            _ = await store.save(expired(refresh: "rt-offline"), provider: .chatgpt, account: "default", profileID: profile)
            do { _ = try await refresher.accessToken(profileID: profile); XCTFail() } catch {
                guard case .badResponse = error as? AgentSignInError else { return XCTFail("\(error)") }
            }
            let kept = await store.credential(provider: .chatgpt, account: "default", profileID: profile)
            XCTAssertEqual(kept?.refreshToken, "rt-offline")
        }
    }
}
