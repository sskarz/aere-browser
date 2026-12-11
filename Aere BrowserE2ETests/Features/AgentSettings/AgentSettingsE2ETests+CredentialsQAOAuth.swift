import AereAgentKit
@testable import Aere_Browser
import Foundation
import os
import XCTest

/// A token endpoint that lies in a chosen way, and counts what reached a "sink" it redirects to.
final class HostileTokenServer: @unchecked Sendable {
    enum Mode: Sendable {
        case malformedJSON, missingToken, emptyToken, notAnObject, tokenIsNumber
        case server500, html500, huge, redirect307, redirect302, slow
        case expiresString, expiresNegative, expiresHuge, expiresNull
        case longErrorText
        case orNoKey, orHugeKey, orKeyIsNumber
    }

    private struct State { var mode = Mode.malformedJSON; var sinkHits = 0; var sinkBodies: [String] = []; var tokenHits = 0 }
    private let state = OSAllocatedUnfairLock(initialState: State())
    let server: LocalHTTPFixtureServer

    init(server: LocalHTTPFixtureServer) {
        self.server = server
        server.registerRoute("/hostile/token") { [self] request in respond(request) }
        server.registerRoute("/hostile/sink") { [self] request in
            state.withLock { $0.sinkHits += 1; $0.sinkBodies.append(String(decoding: request.body, as: UTF8.self)) }
            return LocalHTTPFixtureServer.HTTPResponse(contentType: "application/json", body: Data("{\"access_token\":\"from-sink\"}".utf8))
        }
    }

    var mode: Mode {
        get { state.withLock { $0.mode } }
        set { state.withLock { $0.mode = newValue } }
    }
    var sinkHits: Int { state.withLock { $0.sinkHits } }
    var tokenHits: Int { state.withLock { $0.tokenHits } }
    var tokenURL: URL { server.primaryBaseURL.appendingPathComponent("hostile/token") }

    private func json(_ text: String, status: Int = 200, delay: TimeInterval = 0) -> LocalHTTPFixtureServer.HTTPResponse {
        LocalHTTPFixtureServer.HTTPResponse(statusCode: status, statusText: status == 200 ? "OK" : "Error", contentType: "application/json",
                                            body: Data(text.utf8), delay: delay)
    }

    private func respond(_ request: LocalHTTPFixtureServer.RecordedRequest) -> LocalHTTPFixtureServer.HTTPResponse {
        let mode = state.withLock { $0.tokenHits += 1; return $0.mode }
        let sink = server.primaryBaseURL.appendingPathComponent("hostile/sink").absoluteString
        switch mode {
        case .malformedJSON: return json("{not json at all")
        case .missingToken: return json("{\"refresh_token\":\"r\",\"expires_in\":10}")
        case .emptyToken: return json("{\"access_token\":\"\"}")
        case .notAnObject: return json("[1,2,3]")
        case .tokenIsNumber: return json("{\"access_token\":12345}")
        case .server500: return json("{\"error\":\"boom\"}", status: 500)
        case .html500: return LocalHTTPFixtureServer.HTTPResponse(statusCode: 500, statusText: "Error", body: Data("<html>oops</html>".utf8))
        case .huge: return json("{\"access_token\":\"x\",\"pad\":\"" + String(repeating: "a", count: 3_000_000) + "\"}")
        case .redirect307: return LocalHTTPFixtureServer.HTTPResponse(statusCode: 307, statusText: "Temporary Redirect", contentType: "text/plain",
                                                                      headers: ["Location": sink], body: Data())
        case .redirect302: return LocalHTTPFixtureServer.HTTPResponse(statusCode: 302, statusText: "Found", contentType: "text/plain",
                                                                      headers: ["Location": sink], body: Data())
        case .slow: return json("{\"access_token\":\"late\"}", delay: 3)
        case .expiresString: return json("{\"access_token\":\"tok\",\"expires_in\":\"120\"}")
        case .expiresNegative: return json("{\"access_token\":\"tok\",\"expires_in\":-50}")
        case .expiresHuge: return json("{\"access_token\":\"tok\",\"expires_in\":1e300}")
        case .expiresNull: return json("{\"access_token\":\"tok\",\"expires_in\":null,\"scope\":[\"a\"]}")
        case .longErrorText: return json("{\"error\":\"" + String(repeating: "E", count: 5000) + "\"}", status: 400)
        case .orNoKey: return json("{\"user_id\":\"u\"}")
        case .orHugeKey: return json("{\"key\":\"" + String(repeating: "k", count: 600) + "\"}")
        case .orKeyIsNumber: return json("{\"key\":99999}")
        }
    }
}

/// (M18 Phase 4, credentials stream QA) The sign-ins against a token endpoint that misbehaves, and the refresher under races.
extension AgentSettingsE2ETests {
    private func hostileSetup() -> (fixture: AgentOAuthFixture, hostile: HostileTokenServer) {
        let fixture = AgentOAuthFixture(server: fixtureServer)
        fixture.install()
        return (fixture, HostileTokenServer(server: fixtureServer))
    }

    private func browser() -> @Sendable (URL) async -> Void {
        { url in
            let session = URLSession(configuration: .ephemeral)
            Task.detached { _ = try? await session.data(from: url) }
        }
    }

    private func signInAgainst(_ hostile: HostileTokenServer, fixture: AgentOAuthFixture, session: URLSession? = nil)
        async -> Result<AgentCredential, AgentSignInError> {
        var config = fixture.chatGPTConfig
        config.tokenURL = hostile.tokenURL
        config.timeout = 8
        do { return .success(try await AgentChatGPTSignIn.signIn(config: config, openURL: browser(), session: session)) }
        catch let error as AgentSignInError { return .failure(error) }
        catch { return .failure(.badResponse("other: \(error)")) }
    }

    func testSignInAgainstMisbehavingTokenEndpoints() async throws {
        let (fixture, hostile) = hostileSetup()

        try await scenario("answers that are not tokens end the sign-in with a message and store nothing") {
            for mode in [HostileTokenServer.Mode.malformedJSON, .missingToken, .emptyToken, .notAnObject, .tokenIsNumber] {
                hostile.mode = mode
                let result = await signInAgainst(hostile, fixture: fixture)
                guard case .failure(.badResponse(let text)) = result else { return XCTFail("\(mode): \(result)") }
                XCTAssertFalse(text.isEmpty)
            }
        }

        try await scenario("HTTP 500 and a huge error text give a short message (never the whole body)") {
            for mode in [HostileTokenServer.Mode.server500, .html500, .longErrorText] {
                hostile.mode = mode
                let result = await signInAgainst(hostile, fixture: fixture)
                guard case .failure(.badResponse(let text)) = result else { return XCTFail("\(mode): \(result)") }
                XCTAssertLessThanOrEqual(text.count, 200, "\(mode)")
            }
        }

        try await scenario("a 3 MB answer is refused instead of read into memory") {
            hostile.mode = .huge
            let result = await signInAgainst(hostile, fixture: fixture)
            guard case .failure(.badResponse(let text)) = result else { return XCTFail("\(result)") }
            XCTAssertTrue(text.contains("too much"), text)
        }

        try await scenario("a redirect is never followed: the code, verifier and refresh token stay with the endpoint that was asked") {
            for mode in [HostileTokenServer.Mode.redirect307, .redirect302] {
                hostile.mode = mode
                let result = await signInAgainst(hostile, fixture: fixture)
                guard case .failure = result else { return XCTFail("\(mode) must fail: \(result)") }
                XCTAssertEqual(hostile.sinkHits, 0, "\(mode): the body was sent to the redirect target")
            }
        }

        try await scenario("a slow endpoint times out with a message, not a hang") {
            hostile.mode = .slow
            let configuration = URLSessionConfiguration.ephemeral
            configuration.timeoutIntervalForRequest = 1
            let started = Date()
            let result = await signInAgainst(hostile, fixture: fixture, session: URLSession(configuration: configuration))
            guard case .failure(.badResponse) = result else { return XCTFail("\(result)") }
            XCTAssertLessThan(Date().timeIntervalSince(started), 3, "gave up after the request timeout")
        }

        try await scenario("odd expires_in values: a numeric string works, negative is already expired, huge is capped, null is none") {
            hostile.mode = .expiresString
            if case .success(let credential) = await signInAgainst(hostile, fixture: fixture) {
                XCTAssertEqual(credential.expiresAt?.timeIntervalSinceNow ?? 0, 120, accuracy: 30)
            } else { XCTFail("string expires_in") }
            hostile.mode = .expiresNegative
            if case .success(let credential) = await signInAgainst(hostile, fixture: fixture) {
                XCTAssertLessThan(credential.expiresAt?.timeIntervalSinceNow ?? 1, 0)
            } else { XCTFail("negative expires_in") }
            hostile.mode = .expiresHuge
            if case .success(let credential) = await signInAgainst(hostile, fixture: fixture) {
                XCTAssertLessThanOrEqual(credential.expiresAt?.timeIntervalSinceNow ?? .infinity, 315_360_000 + 60)
                let data = try JSONEncoder().encode(credential)
                XCTAssertFalse(data.isEmpty)
            } else { XCTFail("huge expires_in") }
            hostile.mode = .expiresNull
            if case .success(let credential) = await signInAgainst(hostile, fixture: fixture) {
                XCTAssertNil(credential.expiresAt)
                XCTAssertEqual(credential.scopes, [])
            } else { XCTFail("null expires_in") }
        }

        try await scenario("OpenRouter: a missing, oversized or non-string key is refused") {
            for mode in [HostileTokenServer.Mode.orNoKey, .orHugeKey, .orKeyIsNumber, .malformedJSON, .server500] {
                hostile.mode = mode
                var config = fixture.openRouterConfig
                config.keysURL = hostile.tokenURL
                config.timeout = 8
                do {
                    _ = try await AgentOpenRouterConnect.connect(config: config, openURL: browser())
                    XCTFail("\(mode) must fail")
                } catch { XCTAssertTrue(error is AgentSignInError, "\(mode): \(error)") }
            }
            hostile.mode = .redirect307
            var config = fixture.openRouterConfig
            config.keysURL = hostile.tokenURL
            _ = try? await AgentOpenRouterConnect.connect(config: config, openURL: browser())
            XCTAssertEqual(hostile.sinkHits, 0, "the key exchange never follows a redirect either")
        }

        try await scenario("sign-ins differ every time (state, verifier, OpenRouter's secret path) and the sign-in can't be replayed") {
            var states = Set<String>(), challenges = Set<String>(), callbacks = Set<String>()
            let before = fixture.authorizeQueries.count
            for _ in 0..<6 {
                hostile.mode = .expiresString
                _ = await signInAgainst(hostile, fixture: fixture)
            }
            for query in fixture.authorizeQueries.dropFirst(before) {
                states.insert(query["state"] ?? ""); challenges.insert(query["code_challenge"] ?? "")
            }
            XCTAssertEqual(states.count, 6)
            XCTAssertEqual(challenges.count, 6)
            let beforeOR = fixture.openRouterAuthQueries.count
            for _ in 0..<4 {
                var config = fixture.openRouterConfig
                config.keysURL = fixture.base.appendingPathComponent("openrouter/keys")
                _ = try? await AgentOpenRouterConnect.connect(config: config, openURL: browser())
            }
            for query in fixture.openRouterAuthQueries.dropFirst(beforeOR) { callbacks.insert(query["callback_url"] ?? "") }
            XCTAssertEqual(callbacks.count, 4)
            XCTAssertTrue(callbacks.allSatisfy { ($0.split(separator: "/").last?.count ?? 0) >= 32 }, "a secret path segment of 192 bits")
        }

        try await scenario("a fixed callback port that is taken fails with couldNotListen, and the next try works") {
            let squatter = AgentLoopbackReceiver(path: "/x", expectedState: nil, timeout: 30)
            let port = try await squatter.start()
            hostile.mode = .expiresString
            var config = fixture.chatGPTConfig
            config.tokenURL = hostile.tokenURL
            config.callbackPort = port
            do { _ = try await AgentChatGPTSignIn.signIn(config: config, openURL: browser()); XCTFail("port is taken") }
            catch { XCTAssertEqual(error as? AgentSignInError, .couldNotListen) }
            squatter.cancel()
            config.callbackPort = port
            // The kernel frees the port a moment after the listener is cancelled.
            var retry: AgentCredential?
            var lastError = ""
            for _ in 0..<40 where retry == nil {
                do { retry = try await AgentChatGPTSignIn.signIn(config: config, openURL: browser()) } catch {
                    lastError = "\(error)"
                    try await Task.sleep(nanoseconds: 100_000_000)
                }
            }
            XCTAssertEqual(retry?.secret, "tok", lastError)
        }

        try await scenario("cancelling while the listener starts never opens a browser tab") {
            hostile.mode = .expiresString
            let opened = OSAllocatedUnfairLock(initialState: 0)
            var config = fixture.chatGPTConfig
            config.tokenURL = hostile.tokenURL
            let task = Task { () -> AgentSignInError? in
                do {
                    _ = try await AgentChatGPTSignIn.signIn(config: config, openURL: { _ in opened.withLock { $0 += 1 } })
                    return nil
                } catch { return error as? AgentSignInError }
            }
            task.cancel()
            let outcome = await task.value
            XCTAssertEqual(outcome, .cancelled)
            XCTAssertEqual(opened.withLock { $0 }, 0)
        }
    }
}
