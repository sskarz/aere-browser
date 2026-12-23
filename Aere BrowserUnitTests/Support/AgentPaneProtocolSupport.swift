@testable import Aere_Browser
import AereAgentKit
import Darwin
import Foundation
import XCTest

/// Helpers for `AgentPaneUnitTests`, copied from the E2E tier's `Features/AgentPane/AgentPaneProtocolSupport.swift`
/// (which its pane tests still use): the fake agent script as a real child process, the events a client produced, and
/// the little scratch folder each test owns. Real child processes and temp folders only: no session, no window.

/// The fake agents are python3 scripts kept once, in the E2E tier next to the pane tests that also run them
/// (`Aere BrowserE2ETests/Features/AgentPane/*.py`). The unit tier runs them from the source tree, as the README and demo
/// recorders find the repository (`#filePath`), instead of bundling a second copy that could drift.
enum AgentChatScripts {
    static func url(_ name: String, file: StaticString = #filePath, line: UInt = #line) throws -> URL {
        let repository = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent()
        let script = repository.appendingPathComponent("Aere BrowserE2ETests/Features/AgentPane/\(name).py", isDirectory: false)
        guard FileManager.default.fileExists(atPath: script.path) else {
            XCTFail("\(name).py not found at \(script.path) (the unit tier runs it from the source tree)", file: file, line: line)
            throw CocoaError(.fileNoSuchFile)
        }
        return script
    }
}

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
    var notices: [String] { events.compactMap { if case .notice(let text) = $0 { text } else { nil } } }
    var exits: [Int32?] { events.compactMap { if case .exited(let status) = $0 { .some(status) } else { nil } } }
    var toolCalls: [AgentChatToolCall] { events.compactMap { if case .toolCall(let call) = $0 { call } else { nil } } }
    var toolUpdates: [AgentChatToolCall] { events.compactMap { if case .toolCallUpdate(let call) = $0 { call } else { nil } } }
    var plans: [[AgentChatPlanEntry]] { events.compactMap { if case .plan(let entries) = $0 { entries } else { nil } } }
    var permissions: [AgentChatPermissionRequest] { events.compactMap { if case .permissionRequest(let request) = $0 { request } else { nil } } }
    var turnEnds: [AgentChatStopReason] { events.compactMap { if case .turnEnded(let reason) = $0 { reason } else { nil } } }
}

extension AgentPaneUnitTests {
    var fakeAgentScript: URL {
        get throws { try AgentChatScripts.url("AgentPaneFakeACPAgent") }
    }

    /// The hostile agent (`AgentPaneHostileAgent.py`) for the `+QA` tests.
    var hostileScript: URL {
        get throws { try AgentChatScripts.url("AgentPaneHostileAgent") }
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
                   mcp: AgentChatMCPServer? = nil, skills: URL? = nil) async throws -> (client: any AgentChatClient, log: AgentChatLog, info: AgentChatAgentInfo) {
        let launch = try fakeLaunch(codex: codex, extra, scratch: scratch)
        let client: any AgentChatClient = codex ? CodexAppServerClient(launch: launch, projectFolder: folder)
                                                : ACPClient(launch: launch, projectFolder: folder)
        let log = AgentChatLog(client)
        let info = try await client.start()
        var options = AgentChatSessionOptions(
            mcpServer: mcp ?? AgentChatMCPServer(command: "/usr/bin/true", environment: ["AERE_CLIENT_TOKEN": "placeholder-key"]),
            projectFolder: folder)
        options.skillsFolder = skills
        _ = try await client.newSession(options)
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
