@testable import Aere_Browser
import AereAgentKit
import Darwin
import Foundation
import XCTest

/// (Security audit 2026-12-12, agent bridge) Fixes of that audit that a test can show.
extension AgentBridgeE2ETests {
    /// BR-1: an agent program Aere starts (`AgentChatProcess`, the Agent pane's chats) gets only its three pipes. A
    /// descriptor the app holds without close-on-exec (as the bridge's listening socket and helper connections were)
    /// must not reach it: with it, a chat's agent (and anything it starts) could `accept` helper connections and read
    /// their hellos.
    func testAuditAgentProcessInheritsNoStrayDescriptor() async throws {
        let stray = open("/dev/null", O_RDWR)
        XCTAssertGreaterThan(stray, 2, "a descriptor of the host without close-on-exec")
        defer { close(stray) }
        let script = "import os\ntry:\n    os.fstat(\(stray))\n    print('open')\nexcept OSError:\n    print('closed')\n"
        let launch = AgentChatLaunch(protocolKind: .acp, executable: URL(fileURLWithPath: "/usr/bin/python3"),
                                     arguments: ["-c", script], environment: ["PATH": "/usr/bin:/bin", "LANG": "en_US.UTF-8"],
                                     workingDirectory: nil)
        let process = AgentChatProcess()
        try process.start(launch)
        var lines: [String] = []
        for await item in process.items {
            if case .line(let data) = item { lines.append(String(decoding: data, as: UTF8.self)) }
            if case .exited = item { break }
        }
        await process.close()
        XCTAssertEqual(lines, ["closed"], "the child must not inherit descriptor \(stray): \(lines), stderr \(process.stderrTail)")
    }
}
