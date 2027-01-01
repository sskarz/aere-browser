@testable import Aere_Browser
import AppKit
import Darwin
import Foundation
import XCTest

/// (M18 Phase 3) The bridge: the app's agent socket, the `aere` helper (MCP and command line), consent, and tool calls
/// end to end through the REAL built helper (`Contents/Helpers/aere`) into real agent sessions and real safety, with a
/// canned driver. Every helper runs with an explicit environment (HOME = a temp folder, PATH = /usr/bin:/bin, the
/// test's AERE_* variables); its "start Aere" path runs a fake launcher script that only writes a marker file.
/// Topics: `+Socket` (switch, peers, launch path, frames), `+MCP` (initialize, tools, calls, resources, cancel),
/// `+Consent`, `+CLI`. The connect-setup stream adds `+Connect`.
@MainActor
final class AgentBridgeE2ETests: AereE2ETestCase {
    var fake: BridgeFakeDriver!
    /// Short (Unix socket paths hold ≤ 103 bytes) and removed in teardown.
    var tempHome: URL!
    var helpers: [BridgeHelperProcess] = []
    /// The driver that was installed before this test (the real `AgentDriver` from the driver area): put back in
    /// teardown, never nil, so later tests and classes get the real one. `+RealDriver` reinstalls it at once.
    var savedDriver: (any AgentDriving)?
    /// (#1660) This test's Connect key: every helper it starts gets it as AERE_CLIENT_TOKEN while set.
    var agentToken: String?

    override func setUpWithError() throws {
        try super.setUpWithError()
        AgentBridgeFeature.resetForTests()
        tempHome = URL(fileURLWithPath: "/tmp/aere-bridge-sm-\(UUID().uuidString.prefix(8).lowercased())", isDirectory: true)
        try FileManager.default.createDirectory(at: tempHome, withIntermediateDirectories: true)
        savedDriver = AgentServices.shared.driver
        fake = BridgeFakeDriver()
        AgentServices.shared.driver = fake
        fixtureServer.registerRoute("/bridge/page") { _ in
            .html("<!doctype html><html><head><title>Bridge Page</title></head><body><button>Go</button></body></html>")
        }
    }

    override func tearDownWithError() throws {
        for helper in helpers { helper.terminateIfRunning() }
        helpers = []
        agentToken = nil
        AereSettings.shared.defaults.removeObject(forKey: AgentClientTokens.storeKey)
        AereSettings.shared.defaults.removeObject(forKey: AgentBridgeConsent.allowedClientsKey)
        AereSettings.shared.setAgentsEnabled(false)
        AgentBridgeFeature.resetForTests()
        AgentSessionsFeature.resetForTests()
        AgentServices.shared.driver = savedDriver
        AgentDriver.shared.resetForTests()
        AgentGrantCardView.answerGuardDelay = 0.5
        AgentBridgeClient.helloTimeout = 10
        if let tempHome { try? FileManager.default.removeItem(at: tempHome) }
        try super.tearDownWithError()
    }

    // MARK: Paths and environment

    var helperURL: URL { AgentBridgePeerRule.embeddedHelperURL }
    var socketPath: String { AereAppController.shared.launchOptions.agentSocketPath }
    var originA: String { AgentOrigin.string(of: fixtureServer.primaryBaseURL)! }
    var launchMarker: URL { tempHome.appendingPathComponent("launched.txt") }

    /// A launcher that only records that it ran (never starts an app).
    var launcherPath: String {
        let url = tempHome.appendingPathComponent("fake-launcher.sh")
        if !FileManager.default.fileExists(atPath: url.path) {
            try? "#!/bin/sh\necho \"$1\" >> \"\(launchMarker.path)\"\n".write(to: url, atomically: true, encoding: .utf8)
            chmod(url.path, 0o755)
        }
        return url.path
    }

    func environment(socket: String? = nil, _ extra: [String: String] = [:]) -> [String: String] {
        var values = ["HOME": tempHome.path, "PATH": "/usr/bin:/bin", "AERE_SOCKET": socket ?? socketPath,
                      "AERE_HELPER_LAUNCHER": launcherPath, "AERE_HELPER_CONNECT_TIMEOUT": "5"]
        if let agentToken { values[AgentClientTokens.environmentName] = agentToken }
        for (key, value) in extra { values[key] = value }
        return values
    }

    /// The same environment without any Connect key (an unverified client).
    func environmentWithoutKey(socket: String? = nil, _ extra: [String: String] = [:]) -> [String: String] {
        var values = environment(socket: socket, extra)
        values[AgentClientTokens.environmentName] = nil
        return values
    }

    // MARK: Agents and helpers

    /// Agents on (the socket appears), consent card guard short.
    func startAgents() async throws {
        AgentConsentCardView.answerGuardDelay = 0.05
        AgentGrantCardView.answerGuardDelay = 0.05
        AereSettings.shared.setAgentsEnabled(true)
        let up = await waitUntil(timeout: 5) { FileManager.default.fileExists(atPath: self.socketPath) }
        XCTAssertTrue(up, "the socket appears (\(AgentBridgeFeature.lastStartError ?? "no error"))")
    }

    func launchHelper(_ arguments: [String], env: [String: String]? = nil) throws -> BridgeHelperProcess {
        XCTAssertTrue(FileManager.default.isExecutableFile(atPath: helperURL.path), "the helper is embedded")
        let helper = BridgeHelperProcess(helper: helperURL, arguments: arguments, environment: env ?? environment(),
                                         directory: tempHome)
        try helper.start()
        helpers.append(helper)
        return helper
    }

    func mcpClient(env: [String: String]? = nil) throws -> BridgeMCPClient {
        BridgeMCPClient(helper: try launchHelper(["mcp"], env: env))
    }

    struct CLIResult {
        var stdout: String
        var stderr: String
        var code: Int32?
    }

    /// Runs `aere <arguments>` to the end (stdin written and closed), without blocking the main actor.
    func runCLI(_ arguments: [String], stdin: String? = nil, env: [String: String]? = nil, timeout: TimeInterval = 60) async throws
        -> CLIResult {
        let helper = try launchHelper(arguments, env: env)
        if let stdin { helper.write(Data(stdin.utf8)) }
        helper.closeInput()
        _ = await waitUntil(timeout: timeout) { helper.exitCode != nil }
        // Let the pipes drain.
        try await Task.sleep(for: .milliseconds(80))
        return CLIResult(stdout: helper.stdoutText, stderr: helper.stderrText, code: helper.exitCode)
    }

    func waitForExit(_ helper: BridgeHelperProcess, timeout: TimeInterval = 10) async -> Int32? {
        _ = await waitUntil(timeout: timeout) { helper.exitCode != nil }
        return helper.exitCode
    }

    /// (#1660) A Connect key registered under `name` (as Settings ▸ Agents ▸ Connect does), used by every helper this
    /// test starts from now on. `always`: the key's client is also remembered as "Always".
    @discardableResult
    func useAgentKey(name: String, always: Bool = false, via: String = "mcp") -> AgentClientTokens.Entry {
        let token = AgentClientTokens.newToken()
        let entry = AgentClientTokens.shared.register(token: token, name: name, target: "test-" + UUID().uuidString, via: via)
        agentToken = token
        if always {
            var clients = AgentBridgeConsent.shared.allowedClients
            clients[entry.clientID] = name
            AereSettings.shared.defaults.set(clients, forKey: AgentBridgeConsent.allowedClientsKey)
        }
        return entry
    }

    /// The client is remembered as "Always" (no card): since #1660 that takes a Connect key, so this registers one under
    /// `name` and every later helper of the test sends it. (The first argument, the old name-based id, is ignored.)
    func allowAlways(_ clientID: String, name: String) {
        _ = clientID
        useAgentKey(name: name, always: true)
    }

    /// The command line's client id for helpers this test starts (their Connect key's id; nil-key helpers have none).
    var cliClientID: String {
        agentToken.map { AgentClientTokens.clientID(forToken: $0) } ?? "cli-once"
    }

    /// A stored (folder) act grant on the fixture's primary origin for the Agent profile, as Settings ▸ Agents would
    /// store one.
    func grantFixtureOrigin() async throws {
        let workspace = try XCTUnwrap(AereAppController.shared.workspace)
        let profile = try AgentProfile.ensure(in: workspace).profile.id
        let editor = try XCTUnwrap(AgentServices.shared.grantEditor, "safety fills the grant editor")
        try await editor.setStoredGrant(AgentStoredGrant(profileID: profile, origin: originA, level: .act, createdAt: Date(),
                                                         expiresAt: nil))
    }

    // MARK: The consent card

    var consent: AgentBridgeConsent { AgentBridgeConsent.shared }

    func waitForConsentCard(timeout: TimeInterval = 10) async throws -> AgentConsentCardView {
        _ = await waitUntil(timeout: timeout) { self.consent.shownCard != nil }
        return try XCTUnwrap(consent.shownCard, "the consent card appears")
    }

    /// Presses a card button the way a click does: the window must hit-test it at its centre first.
    func pressConsent(_ identifier: String, waitPastGuard: Bool = true) async throws {
        let card = try await waitForConsentCard()
        if waitPastGuard {
            let ready = await waitUntil(timeout: 3) { card.isGuardOver }
            XCTAssertTrue(ready, "the consent card guard elapsed")
        }
        let window = try XCTUnwrap(card.window)
        let button = try XCTUnwrap(driver.findViews(identifier: identifier, in: window).first as? NSControl, "no \(identifier)")
        window.layoutIfNeeded()
        let point = window.contentView?.superview?.convert(windowCenter(of: button), from: nil) ?? .zero
        let hit = window.contentView?.hitTest(point)
        XCTAssertTrue(hit === button, "\(identifier) is what the window hit-tests at its centre")
        button.performClick(nil)
    }

    /// `XCTUnwrap` for a value that needs `await` (its autoclosure can't hold one).
    func required<T>(_ value: T?, _ message: String = "", file: StaticString = #filePath, line: UInt = #line) throws -> T {
        try XCTUnwrap(value, message, file: file, line: line)
    }

    var openSessionIDs: [AgentSessionID] { AgentServices.shared.sessions?.openSessionIDs ?? [] }
}
