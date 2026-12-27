@testable import Aere_Browser
import AereAgentKit
import AppKit
import Darwin
import Foundation
import XCTest

/// (M18 Phase 5, acp-client) Helpers for `AgentPaneE2ETests+Protocol*`: the fake agent script as a real child process
/// (`AgentPaneFakeACPAgent.py` next to it, bundled into the test target), the events a client produced, and the little
/// scratch folder each test owns.
@MainActor
final class AgentPaneScratch {
    let folder: URL
    private(set) var pids: [pid_t] = []

    init() throws {
        folder = URL(fileURLWithPath: "/tmp/aere-pane-acp-\(UUID().uuidString.prefix(8).lowercased())", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    func path(_ name: String) -> String { folder.appendingPathComponent(name).path }

    /// Reads a pid file the fake agent wrote (waits for it).
    func pid(_ name: String, timeout: TimeInterval = 5) -> pid_t? {
        let deadline = Date().addingTimeInterval(timeout)
        repeat {
            if let text = try? String(contentsOfFile: path(name), encoding: .utf8), let value = pid_t(text.trimmingCharacters(in: .whitespacesAndNewlines)) {
                if !pids.contains(value) { pids.append(value) }
                return value
            }
            if timeout > 0 { Thread.sleep(forTimeInterval: 0.02) }
        } while Date() < deadline
        return nil
    }

    /// The pid file, waited for without blocking the main actor.
    func awaitPid(_ name: String, timeout: TimeInterval = 5) async -> pid_t? {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if let value = pid(name, timeout: 0) { return value }
            try? await Task.sleep(for: .milliseconds(25))
        }
        return nil
    }

    /// Kills whatever is left (a failed test must not leave a process behind) and removes the folder.
    func cleanUp() {
        for pid in pids where kill(pid, 0) == 0 { killpg(pid, SIGKILL); kill(pid, SIGKILL) }
        try? FileManager.default.removeItem(at: folder)
    }
}

/// Every event a client produced, in order (a task reads the stream on the main actor).
@MainActor
final class AgentChatLog {
    private(set) var events: [AgentChatEvent] = []
    private var task: Task<Void, Never>?
    /// Set when the stream finished.
    private(set) var finished = false

    init(_ client: any AgentChatClient) {
        let stream = client.events
        task = Task { @MainActor [weak self] in
            for await event in stream { self?.events.append(event) }
            self?.finished = true
        }
    }

    deinit { task?.cancel() }

    var text: String { events.compactMap { if case .messageChunk(let text) = $0 { text } else { nil } }.joined() }
    var thoughts: String { events.compactMap { if case .thoughtChunk(let text) = $0 { text } else { nil } }.joined() }
    var chunks: [String] { events.compactMap { if case .messageChunk(let text) = $0 { text } else { nil } } }
    var failures: [String] { events.compactMap { if case .failed(let text) = $0 { text } else { nil } } }
    var exits: [Int32?] { events.compactMap { if case .exited(let status) = $0 { .some(status) } else { nil } } }
    var toolCalls: [AgentChatToolCall] { events.compactMap { if case .toolCall(let call) = $0 { call } else { nil } } }
    var toolUpdates: [AgentChatToolCall] { events.compactMap { if case .toolCallUpdate(let call) = $0 { call } else { nil } } }
    var plans: [[AgentChatPlanEntry]] { events.compactMap { if case .plan(let entries) = $0 { entries } else { nil } } }
    var permissions: [AgentChatPermissionRequest] { events.compactMap { if case .permissionRequest(let request) = $0 { request } else { nil } } }
    var turnEnds: [AgentChatStopReason] { events.compactMap { if case .turnEnded(let reason) = $0 { reason } else { nil } } }
}

extension AgentPaneE2ETests {
    var fakeAgentScript: URL {
        get throws {
            try XCTUnwrap(Bundle(for: AgentPaneE2ETests.self).url(forResource: "AgentPaneFakeACPAgent", withExtension: "py"),
                          "the fake agent script is bundled into the E2E target")
        }
    }

    /// A scratch folder removed when the test ends.
    func makeScratch() throws -> AgentPaneScratch {
        let scratch = try AgentPaneScratch()
        addTeardownBlock { MainActor.assumeIsolated { scratch.cleanUp() } }
        return scratch
    }

    /// The fake agent as a launch (`--acp` or `--codex`, plus `extra`).
    func fakeLaunch(codex: Bool = false, _ extra: [String] = [], scratch: AgentPaneScratch, directory: URL? = nil) throws -> AgentChatLaunch {
        AgentChatLaunch(protocolKind: codex ? .codexAppServer : .acp, executable: URL(fileURLWithPath: "/usr/bin/python3"),
                        arguments: [try fakeAgentScript.path, codex ? "--codex" : "--acp"] + extra,
                        environment: ["PATH": "/usr/bin:/bin", "HOME": scratch.folder.path, "LANG": "en_US.UTF-8"],
                        workingDirectory: directory ?? scratch.folder)
    }

    /// Starts a client and a session on the fake agent. The MCP entry is a placeholder unless the test passes one.
    func startFake(codex: Bool = false, _ extra: [String] = [], scratch: AgentPaneScratch, folder: URL? = nil,
                   mcp: AgentChatMCPServer? = nil) async throws -> (client: any AgentChatClient, log: AgentChatLog, info: AgentChatAgentInfo) {
        let launch = try fakeLaunch(codex: codex, extra, scratch: scratch)
        let client: any AgentChatClient = codex ? CodexAppServerClient(launch: launch, projectFolder: folder)
                                                : ACPClient(launch: launch, projectFolder: folder)
        let log = AgentChatLog(client)
        let info = try await client.start()
        _ = try await client.newSession(AgentChatSessionOptions(
            mcpServer: mcp ?? AgentChatMCPServer(command: "/usr/bin/true", environment: ["AERE_CLIENT_TOKEN": "placeholder-key"]),
            projectFolder: folder))
        return (client, log, info)
    }

    /// Runs one prompt to its end and waits for the events to arrive.
    @discardableResult
    func ask(_ client: any AgentChatClient, _ text: String) async throws -> AgentChatStopReason {
        try await client.prompt([.text(text)])
    }

    func processIsGone(_ pid: pid_t, timeout: TimeInterval = 4) async -> Bool {
        await waitUntil(timeout: timeout) { kill(pid, 0) != 0 && errno == ESRCH }
    }
}

// MARK: - Helpers of the protocol tests that moved to the unit tier and that pane tests here still use

extension AgentPaneE2ETests {
    /// The hostile agent (`AgentPaneHostileAgent.py`), bundled into this target (+PaneQA, +Playtest, +ProtocolQAKeys).
    var hostileScript: URL {
        get throws {
            try XCTUnwrap(Bundle(for: AgentPaneE2ETests.self).url(forResource: "AgentPaneHostileAgent", withExtension: "py"),
                          "the hostile agent script is bundled into the E2E target")
        }
    }

    func hostileLaunch(codex: Bool = false, _ extra: [String] = [], scratch: AgentPaneScratch,
                       environment: [String: String] = [:]) throws -> AgentChatLaunch {
        var env = ["PATH": "/usr/bin:/bin", "HOME": scratch.folder.path, "LANG": "en_US.UTF-8"]
        env.merge(environment) { $1 }
        return AgentChatLaunch(protocolKind: codex ? .codexAppServer : .acp, executable: URL(fileURLWithPath: "/usr/bin/python3"),
                               arguments: [try hostileScript.path, codex ? "--codex" : "--acp"] + extra, environment: env,
                               workingDirectory: scratch.folder)
    }

    /// A small red PNG (+ChatRedesign's attachments).
    static func tinyPNG(side: Int = 8) -> Data {
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: side, bitsPerSample: 8, samplesPerPixel: 4,
                                   hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        // Red pixels written as bytes: setColor(_:atX:y:) with an sRGB colour on this device-RGB rep leaves every pixel
        // transparent ("Unrecognized colorspace"), which made the thumbnails look blank.
        let bytes = rep.bitmapData!
        for row in 0..<side {
            for x in 0..<side {
                let i = row * rep.bytesPerRow + x * 4
                bytes[i] = 201; bytes[i + 1] = 41; bytes[i + 2] = 41; bytes[i + 3] = 255
            }
        }
        return rep.representation(using: .png, properties: [:])!
    }
}

// MARK: - Per-chat key tests

extension AgentPaneE2ETests {
    var paneSocketPath: String { AereAppController.shared.launchOptions.agentSocketPath }

    /// Agents on and the socket up; everything undone when the test ends.
    func startAgentsForPane(scratch: AgentPaneScratch) async throws {
        AgentConsentCardView.answerGuardDelay = 0.05
        AgentGrantCardView.answerGuardDelay = 0.05
        addTeardownBlock {
            MainActor.assumeIsolated {
                AgentConsentCardView.answerGuardDelay = 0.5
                AgentGrantCardView.answerGuardDelay = 0.5
                AgentPaneKeys.shared.resetForTests()
                AereSettings.shared.setAgentsEnabled(false)
                AgentBridgeFeature.resetForTests()
            }
        }
        AgentBridgeFeature.resetForTests()
        AereSettings.shared.setAgentsEnabled(true)
        let socket = paneSocketPath
        let up = await waitUntil(timeout: 5) { FileManager.default.fileExists(atPath: socket) }
        XCTAssertTrue(up, "the agent socket appears (\(AgentBridgeFeature.lastStartError ?? "no error"))")
    }

    /// A chat's session, as the pane opens one.
    func openPaneSession(name: String = "Codex") async throws -> any AgentSessionHandle {
        let manager = try XCTUnwrap(AgentServices.shared.sessions)
        return try await manager.openSession(for: AgentIdentity(displayName: name, clientID: name.lowercased(), kind: .pane, version: nil))
    }

    func helperEnvironment(scratch: AgentPaneScratch, key: String?) -> [String: String] {
        var env = ["HOME": scratch.folder.path, "PATH": "/usr/bin:/bin", "AERE_SOCKET": paneSocketPath, "AERE_HELPER_NO_LAUNCH": "1",
                   "AERE_HELPER_CONNECT_TIMEOUT": "5"]
        if let key { env[AgentClientTokens.environmentName] = key }
        return env
    }

    /// `by`: a line of a shell that starts it instead of Aere, where "$0" is the helper.
    func startHelper(_ arguments: [String], by line: String? = nil, scratch: AgentPaneScratch, key: String?) throws -> BridgeHelperProcess {
        let program = AgentBridgePeerRule.embeddedHelperURL
        let helper = BridgeHelperProcess(helper: line == nil ? program : URL(fileURLWithPath: "/bin/sh"),
                                         arguments: line.map { ["-c", $0, program.path] } ?? arguments,
                                         environment: helperEnvironment(scratch: scratch, key: key), directory: scratch.folder)
        try helper.start()
        addTeardownBlock { helper.terminateIfRunning() }
        return helper
    }

    func paneAuditEntries() async -> [AgentAuditEntry] {
        await AgentServices.shared.audit?.auditEntries(profileID: nil, before: nil, limit: 100) ?? []
    }
}
