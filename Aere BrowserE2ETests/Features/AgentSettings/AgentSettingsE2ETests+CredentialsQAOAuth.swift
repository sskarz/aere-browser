import AereAgentKit
@testable import Aere_Browser
import Foundation
import os
import XCTest

/// A token endpoint that lies in a chosen way, and counts what reached a "sink" it redirects to.
final class HostileTokenServer: @unchecked Sendable {
    enum Mode: Sendable {
        case malformedJSON, notAnObject
        case server500, html500, huge, redirect307, redirect302, slow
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
            return LocalHTTPFixtureServer.HTTPResponse(contentType: "application/json", body: Data("{\"key\":\"from-sink\"}".utf8))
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
        case .notAnObject: return json("[1,2,3]")
        case .server500: return json("{\"error\":\"boom\"}", status: 500)
        case .html500: return LocalHTTPFixtureServer.HTTPResponse(statusCode: 500, statusText: "Error", body: Data("<html>oops</html>".utf8))
        case .huge: return json("{\"key\":\"x\",\"pad\":\"" + String(repeating: "a", count: 3_000_000) + "\"}")
        case .redirect307: return LocalHTTPFixtureServer.HTTPResponse(statusCode: 307, statusText: "Temporary Redirect", contentType: "text/plain",
                                                                      headers: ["Location": sink], body: Data())
        case .redirect302: return LocalHTTPFixtureServer.HTTPResponse(statusCode: 302, statusText: "Found", contentType: "text/plain",
                                                                      headers: ["Location": sink], body: Data())
        case .slow: return json("{\"key\":\"late\"}", delay: 3)
        case .longErrorText: return json("{\"error\":\"" + String(repeating: "E", count: 5000) + "\"}", status: 400)
        case .orNoKey: return json("{\"user_id\":\"u\"}")
        case .orHugeKey: return json("{\"key\":\"" + String(repeating: "k", count: 600) + "\"}")
        case .orKeyIsNumber: return json("{\"key\":99999}")
        }
    }
}

/// (M18 Phase 4, credentials stream QA) Connecting OpenRouter against a key endpoint that misbehaves. It is asked with the same code as
/// the token endpoints of the projects' tools; how their answers are read is in `ProjectSignInUnitTests`.
extension AgentSettingsE2ETests {
    private func browser() -> @Sendable (URL) async -> Void {
        { url in
            let session = URLSession(configuration: .ephemeral)
            Task.detached { _ = try? await session.data(from: url) }
        }
    }

    private func connect(_ config: AgentOpenRouterConfig, session: URLSession? = nil) async -> Result<AgentCredential, AgentSignInError> {
        do { return .success(try await AgentOpenRouterConnect.connect(config: config, openURL: browser(), session: session)) }
        catch let error as AgentSignInError { return .failure(error) }
        catch { return .failure(.badResponse("other: \(error)")) }
    }

    func testConnectingAgainstMisbehavingKeyEndpoints() async throws {
        let fixture = AgentOAuthFixture(server: fixtureServer)
        fixture.install()
        let hostile = HostileTokenServer(server: fixtureServer)
        var hostileConfig = fixture.openRouterConfig
        hostileConfig.keysURL = hostile.tokenURL
        hostileConfig.timeout = 8
        let config = hostileConfig

        await scenario("an answer without a usable key ends the sign-in with a short message, never the whole body") {
            for mode in [HostileTokenServer.Mode.malformedJSON, .notAnObject, .orNoKey, .orHugeKey, .orKeyIsNumber, .server500, .html500,
                         .longErrorText] {
                hostile.mode = mode
                let result = await connect(config)
                guard case .failure(.badResponse(let text)) = result else { return XCTFail("\(mode): \(result)") }
                XCTAssertFalse(text.isEmpty)
                XCTAssertLessThanOrEqual(text.count, 200, "\(mode)")
            }
        }

        await scenario("a 3 MB answer is refused instead of read into memory") {
            hostile.mode = .huge
            let result = await connect(config)
            guard case .failure(.badResponse(let text)) = result else { return XCTFail("\(result)") }
            XCTAssertTrue(text.contains("too much"), text)
        }

        await scenario("a redirect is never followed: the code and the verifier stay with the endpoint that was asked") {
            for mode in [HostileTokenServer.Mode.redirect307, .redirect302] {
                hostile.mode = mode
                let result = await connect(config)
                guard case .failure = result else { return XCTFail("\(mode) must fail: \(result)") }
                XCTAssertEqual(hostile.sinkHits, 0, "\(mode): the body was sent to the redirect target")
            }
        }

        await scenario("a slow endpoint times out with a message, not a hang") {
            hostile.mode = .slow
            let configuration = URLSessionConfiguration.ephemeral
            configuration.timeoutIntervalForRequest = 1
            let started = Date()
            let result = await connect(config, session: URLSession(configuration: configuration))
            guard case .failure(.badResponse) = result else { return XCTFail("\(result)") }
            XCTAssertLessThan(Date().timeIntervalSince(started), 3, "gave up after the request timeout")
        }

        await scenario("sign-ins differ every time (challenge and secret path)") {
            var challenges = Set<String>(), callbacks = Set<String>()
            let before = fixture.openRouterAuthQueries.count
            for _ in 0..<4 { _ = await connect(fixture.openRouterConfig) }
            for query in fixture.openRouterAuthQueries.dropFirst(before) {
                callbacks.insert(query["callback_url"] ?? "")
                challenges.insert(query["code_challenge"] ?? "")
            }
            XCTAssertEqual(callbacks.count, 4)
            XCTAssertEqual(challenges.count, 4)
            XCTAssertTrue(callbacks.allSatisfy { ($0.split(separator: "/").last?.count ?? 0) >= 32 }, "a secret path segment of 192 bits")
        }

        try await scenario("a fixed callback port that is taken fails with couldNotListen, and the next try works") {
            let squatter = AgentLoopbackReceiver(path: "/x", expectedState: nil, timeout: 30)
            let port = try await squatter.start()
            var fixed = fixture.openRouterConfig
            fixed.callbackPort = port
            let taken = await connect(fixed)
            XCTAssertEqual(taken, .failure(.couldNotListen))
            squatter.cancel()
            // The kernel frees the port a moment after the listener is cancelled.
            var retry = taken
            for _ in 0..<40 {
                retry = await connect(fixed)
                if case .success = retry { break }
                try await Task.sleep(nanoseconds: 100_000_000)
            }
            guard case .success(let credential) = retry else { return XCTFail("\(retry)") }
            XCTAssertEqual(credential.secret, AgentOAuthFixture.openRouterKey)
        }

        await scenario("cancelling while the listener starts never opens a browser tab") {
            let opened = OSAllocatedUnfairLock(initialState: 0)
            let task = Task { () -> AgentSignInError? in
                do {
                    _ = try await AgentOpenRouterConnect.connect(config: config, openURL: { _ in opened.withLock { $0 += 1 } })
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
