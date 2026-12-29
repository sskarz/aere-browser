//
//  AgentOwnClaudeCodeUnitTests.swift
//
//  (2026-12-26) The person's own Claude Code in Aere's chats when it is newer than Aere's copy. The Linux tests link to this file.
//

import AereAgentKit
import Foundation
import XCTest

final class AgentOwnClaudeCodeUnitTests: XCTestCase {
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent("aere-own-\(UUID().uuidString)", isDirectory: true)
    private var claude: String { root.appendingPathComponent("bin/claude").path }

    override func tearDown() { try? FileManager.default.removeItem(at: root) }

    private func write(_ text: String, to path: String) throws {
        let file = root.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: file, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
    }

    /// Claude Code itself is a big file; a small one stands for a program that starts whichever version was picked.
    private func writeClaude(_ script: String, isWhole: Bool = true) throws {
        try write("#!/bin/sh\n\(script)\nexit 0\n", to: "bin/claude")
        guard isWhole else { return }
        let file = try FileHandle(forWritingTo: URL(fileURLWithPath: claude))
        try file.truncate(atOffset: 60_000_000)
        try file.close()
    }

    /// Aere's copy with Claude Code 2.1.355. Its adapter opens a chat only when the Claude Code it is told to run starts, and lists that
    /// one's version as its model.
    private func setUpCopy() throws {
        let modules = "Claude Code/\(AgentAdapterCopies.version)/node_modules"
        try write(#"{"claudeCodeVersion":"2.1.355"}"#, to: "\(modules)/@anthropic-ai/claude-agent-sdk/package.json")
        try write(##"""
        #!/bin/sh
        while read -r line; do
          id=$(printf '%s' "$line" | sed -n 's/.*"id":\([0-9]*\).*/\1/p')
          case "$line" in
            *protocolVersion*) printf '{"jsonrpc":"2.0","id":%s,"result":{"protocolVersion":1,"agentCapabilities":{}}}\n' "$id" ;;
            *mcpServers*)
              if model=$("$CLAUDE_CODE_EXECUTABLE" --version); then
                printf '{"jsonrpc":"2.0","id":%s,"result":{"sessionId":"s","configOptions":[{"id":"model","name":"Model","category":"model","type":"select","currentValue":"m","options":[{"value":"m","name":"%s"}]}]}}\n' "$id" "$model"
              else
                printf '{"jsonrpc":"2.0","id":%s,"error":{"code":-32603,"message":"no"}}\n' "$id"
              fi ;;
          esac
        done
        """##, to: "\(modules)/.bin/claude-agent-acp")
    }

    @MainActor private final class Counter { var looks = 0, chats = 0 }

    @MainActor private func look(_ own: AgentOwnClaudeCode, says version: String, _ counter: Counter) async -> [AgentChatConfigOption]? {
        let copies = AgentAdapterCopies(root: root)
        return await own.look(at: claude) { _ in
            counter.looks += 1
            return version
        } launch: { program, folder in
            counter.chats += 1
            return copies.current.map { AgentChatLaunch(protocolKind: .acp, executable: URL(fileURLWithPath: $0.program), arguments: [],
                                                        environment: ["PATH": "/usr/bin:/bin", AgentOwnClaudeCode.variable: program], workingDirectory: folder) }
        }
    }

    @MainActor private func make() -> AgentOwnClaudeCode {
        let root = root
        return AgentOwnClaudeCode { AgentAdapterCopies(root: root) }
    }

    @MainActor func testANewerOneIsUsedOnceItHasOpenedAChat() async throws {
        try setUpCopy()
        try writeClaude("echo new")
        let own = make(), counter = Counter()
        XCTAssertNil(own.used(claude), "not tried yet")
        XCTAssertFalse(own.isKnown(claude))
        let options = await look(own, says: "2.1.360 (Claude Code)", counter)
        XCTAssertEqual(options?.first?.choices.first?.name, "new", "its own models")
        XCTAssertEqual(own.used(claude), claude)

        // Known from now on, also after Aere was closed.
        _ = await look(own, says: "2.1.360", counter)
        let later = make()
        XCTAssertEqual(later.used(claude), claude)
        _ = await look(later, says: "2.1.360", counter)
        XCTAssertEqual(counter.looks, 1)
        XCTAssertEqual(counter.chats, 1)

        // It updated itself: the new one opens a chat first.
        try writeClaude("echo newer")
        XCTAssertNil(own.used(claude))
        XCTAssertFalse(own.isKnown(claude), "an open chat sees that there is something new")
        let newer = await look(own, says: "2.1.361", counter)
        XCTAssertEqual(newer?.first?.choices.first?.name, "newer")
        XCTAssertEqual(own.used(claude), claude)

        try FileManager.default.removeItem(atPath: claude)
        XCTAssertNil(own.used(claude), "gone: Aere's copy runs")
    }

    @MainActor func testOneThatIsntNewerIsLeftAlone() async throws {
        try setUpCopy()
        try writeClaude("echo old")
        let own = make(), counter = Counter()
        for version in ["2.1.355 (Claude Code)", "2.1.352", "what?"] {
            let options = await look(own, says: version, counter)
            XCTAssertNil(options, version)
            try writeClaude("echo old # \(version)")
        }
        XCTAssertEqual(counter.chats, 0)
        XCTAssertNil(own.used(claude))
        XCTAssertFalse(own.isBroken(claude))
    }

    @MainActor func testOneThatCantOpenAChatIsPassedOver() async throws {
        try setUpCopy()
        try writeClaude("exit 1")
        let own = make(), counter = Counter()
        for _ in 0..<2 {
            let options = await look(own, says: "2.1.360", counter)
            XCTAssertNil(options)
        }
        XCTAssertEqual(counter.chats, 1, "not again for every chat")
        XCTAssertNil(own.used(claude))
        XCTAssertTrue(own.isKnown(claude), "nothing new for an open chat")
        XCTAssertTrue(own.isBroken(claude), "open chats stay on the version they have")
        try writeClaude("echo fixed")
        _ = await look(own, says: "2.1.361", counter)
        XCTAssertEqual(own.used(claude), claude)
    }

    /// Aere's copy moved past it.
    @MainActor func testTheCopyTakesOverWhenItIsNewer() async throws {
        try setUpCopy()
        try writeClaude("echo new")
        let own = make()
        _ = await look(own, says: "2.1.360", Counter())
        XCTAssertEqual(own.used(claude), claude)
        try write(#"{"claudeCodeVersion":"2.1.370"}"#, to: "Claude Code/\(AgentAdapterCopies.version)/node_modules/@anthropic-ai/claude-agent-sdk/package.json")
        XCTAssertNil(own.used(claude))
    }

    /// Volta and the like: the program on the PATH stays the same when Claude Code behind it changes.
    @MainActor func testAVersionManagersProgramIsAskedEachTime() async throws {
        try setUpCopy()
        try writeClaude("echo new", isWhole: false)
        let own = make(), counter = Counter()
        _ = await look(own, says: "2.1.360", counter)
        _ = await look(own, says: "2.1.360", counter)
        XCTAssertEqual(counter.chats, 1)
        XCTAssertEqual(own.used(claude), claude)
        _ = await look(own, says: "2.1.361", counter)
        XCTAssertEqual(counter.chats, 2, "another version opens a chat first")
        _ = await look(own, says: "2.1.340", counter)
        XCTAssertNil(own.used(claude), "an older one again: Aere's copy runs")
    }

    @MainActor func testOneThatStoppedStartingChatsIsTriedAgain() async throws {
        try setUpCopy()
        try writeClaude("echo new")
        let own = make(), counter = Counter()
        _ = await look(own, says: "2.1.360", counter)
        own.forget()
        XCTAssertNil(own.used(claude))
        _ = await look(own, says: "2.1.360", counter)
        XCTAssertEqual(counter.chats, 2)
        XCTAssertEqual(own.used(claude), claude)
    }
}
