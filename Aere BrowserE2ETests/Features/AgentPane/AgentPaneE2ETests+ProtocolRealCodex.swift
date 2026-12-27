@testable import Aere_Browser
import AereAgentKit
import Foundation
import XCTest

/// (M18 Phase 5, acp-client) OPT-IN: `CodexAppServerClient` against the owner's REAL `codex` (signed in with their own
/// account), read-only. Run with
///
///     TEST_RUNNER_AERE_REAL_AGENTS=1 tools/e2e.sh --slot 1 --wait -only-testing:"Aere BrowserE2ETests/AgentPaneE2ETests/testRealCodexAppServerSmoke"
///
/// Safety: model gpt-6-luna, an empty temporary working folder, no project folder (so the thread is read-only), no
/// `CODEX_HOME`, nothing written to `~/.codex`, Aere's MCP server passed only in the thread's own config. Skips with a
/// reason when codex isn't installed or isn't signed in. Prints one `PANE-REAL` line.
extension AgentPaneE2ETests {
    func testRealCodexAppServerSmoke() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["AERE_REAL_AGENTS"] == "1",
                          "Real agents are opt-in: run with TEST_RUNNER_AERE_REAL_AGENTS=1.")
        let codex = try XCTUnwrap(RealAgentLocator.find("codex", overrideKey: "AERE_REAL_AGENTS_CODEX_PATH"),
                                  "codex isn't installed")
        let scratch = try makeScratch()
        try await startAgentsForPane(scratch: scratch)
        let session = try await openPaneSession()
        defer { AgentServices.shared.sessions?.closeSession(session.id) }

        let env = ["HOME": RealAgentLocator.realHome, "USER": NSUserName(), "LOGNAME": NSUserName(), "TERM": "dumb",
                   "LANG": "en_US.UTF-8", "PATH": "\(URL(fileURLWithPath: codex).deletingLastPathComponent().path):/usr/bin:/bin:/usr/sbin:/sbin"]
        let launch = AgentChatLaunch(protocolKind: .codexAppServer, executable: URL(fileURLWithPath: codex), arguments: ["app-server"],
                                     environment: env, workingDirectory: scratch.folder)
        let client = CodexAppServerClient(launch: launch, projectFolder: nil)
        let log = AgentChatLog(client)
        let started = Date()
        let info: AgentChatAgentInfo
        do {
            info = try await client.start()
        } catch let error as AgentChatError {
            await client.close()
            if case .notSignedIn(let message) = error { throw XCTSkip("codex isn't signed in: \(message)") }
            throw error
        }
        let mcp = try AgentPaneLauncher.shared.mcpServer(for: session.id, of: client)
        _ = try await client.newSession(AgentChatSessionOptions(mcpServer: mcp, projectFolder: nil, model: "gpt-6-luna"))

        // Approve whatever codex asks (the test stands in for the person pressing Allow once).
        let approver = Task { @MainActor in
            var answered = 0
            while !Task.isCancelled {
                if log.permissions.count > answered {
                    let request = log.permissions[answered]
                    answered += 1
                    let option = request.options.first { $0.kind == "allow_once" } ?? request.options.first
                    await client.respond(to: request.id, with: option.map { .selected(optionID: $0.id) } ?? .cancelled)
                }
                try? await Task.sleep(for: .milliseconds(50))
            }
        }
        defer { approver.cancel() }

        let first = try await withTimeout(120) { try await client.prompt([.text("Reply with the single word: ready")]) }
        let firstText = log.text
        XCTAssertEqual(first, .endTurn)
        XCTAssertTrue(firstText.lowercased().contains("ready"), "reply: \(firstText)")
        let firstMs = Int(Date().timeIntervalSince(started) * 1000)

        let before = log.text.count
        let secondStart = Date()
        let second = try await withTimeout(180) {
            try await client.prompt([.text("Use the aere MCP tool named tabs to list the browser tabs, then say how many tabs it reported in one short sentence.")])
        }
        XCTAssertEqual(second, .endTurn)
        let secondText = String(log.text.dropFirst(before))
        let mcpCalls = log.toolCalls.filter { ($0.title + ($0.detail ?? "")).lowercased().contains("tabs") || $0.kind == "mcp" }
        let entries = await paneAuditEntries()
        let audited = entries.contains { $0.sessionID == session.id && $0.tool == .tabs }
        XCTAssertTrue(audited, "the MCP call reached Aere under the chat's session; tool calls: \(log.toolCalls.map(\.title)), reply: \(secondText), failures: \(log.failures)")
        print("PANE-REAL codex \(info.name) \(info.version ?? "?") first=\(firstMs)ms reply1=\"\(firstText.prefix(40))\" second=\(Int(Date().timeIntervalSince(secondStart) * 1000))ms toolCalls=\(log.toolCalls.count) mcpCalls=\(mcpCalls.count) permissions=\(log.permissions.count) auditedTabs=\(audited) reply2=\"\(secondText.prefix(80))\"")
        await client.close()
        let gone = await waitUntil(timeout: 5) { log.finished }
        XCTAssertTrue(gone)
    }

    private func withTimeout<T: Sendable>(_ seconds: TimeInterval, _ work: @escaping @Sendable () async throws -> T) async throws -> T {
        try await withThrowingTaskGroup(of: T.self) { group in
            group.addTask { try await work() }
            group.addTask {
                try await Task.sleep(for: .seconds(seconds))
                throw AgentChatError.protocolError("timed out after \(Int(seconds)) s")
            }
            let value = try await group.next()!
            group.cancelAll()
            return value
        }
    }
}
