//
//  AgentAdapterCopiesUnitTests.swift
//
//  (2026-12-25) Aere's own copies of what Claude Code's chats run. The Linux tests link to this file.
//

import AereAgentKit
import Foundation
import XCTest

final class AgentAdapterCopiesUnitTests: XCTestCase {
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent("aere-copies-\(UUID().uuidString)", isDirectory: true)
    private var copies: AgentAdapterCopies { AgentAdapterCopies(root: root) }

    override func tearDown() { try? FileManager.default.removeItem(at: root) }

    private func write(_ text: String, to path: String, runs: Bool = false) throws {
        let file = root.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: file, atomically: true, encoding: .utf8)
        if runs { try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path) }
    }

    /// The one copy there was until beta 51, beside `others`.
    private func early(_ version: String, beside others: [String] = []) throws {
        try write("#!/bin/sh\n", to: "node_modules/.bin/claude-agent-acp", runs: true)
        try write(#"{"version":"\#(version)"}"#, to: "node_modules/@agentclientprotocol/claude-agent-acp/package.json")
        try write("x", to: "node_modules/@anthropic-ai/claude-agent-sdk/sdk.mjs")
        let packages = ([AgentAdapterCopies.package] + others).map { "\"\($0)\":\"1.0.0\"" }.joined(separator: ",")
        try write("{\"dependencies\":{\(packages)}}", to: "package.json")
        try write("{}", to: "package-lock.json")
        try write("x", to: ".npm-cache/x")
    }

    private func add() throws -> String {
        let staging = try copies.staging()
        let bin = staging.appendingPathComponent("node_modules/.bin", isDirectory: true)
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        try "#!/bin/sh\n".write(to: bin.appendingPathComponent("claude-agent-acp"), atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: bin.appendingPathComponent("claude-agent-acp").path)
        XCTAssertNotNil(AgentAdapterCopies.program(inStaging: staging))
        return try copies.keep(staging)
    }

    private func isThere(_ path: String) -> Bool { FileManager.default.fileExists(atPath: root.appendingPathComponent(path).path) }

    func testVersionsAreComparedAsNumbers() {
        XCTAssertTrue(AgentAdapterCopies.isOlder("0.99.0", than: "0.119.2"))
        XCTAssertTrue(AgentAdapterCopies.isOlder("0.119.2", than: "0.119.10"))
        XCTAssertTrue(AgentAdapterCopies.isOlder("0", than: "0.0.1"))
        XCTAssertFalse(AgentAdapterCopies.isOlder("0.119.2", than: "0.119.2"))
        XCTAssertFalse(AgentAdapterCopies.isOlder("1.0.0", than: "0.119.2"))
    }

    func testNoCopyIsNotBehind() {
        XCTAssertNil(copies.current)
        XCTAssertFalse(copies.isBehind)
        XCTAssertTrue(copies.leftovers().isEmpty)
    }

    func testANewCopyComesBesideTheOldOneWhichGoesLater() throws {
        try early("0.117.1")
        XCTAssertEqual(copies.current?.version, "0.117.1")
        XCTAssertTrue(copies.isBehind)
        XCTAssertTrue(copies.leftovers().isEmpty, "the only copy there is stays")
        _ = try copies.staging()
        try write("x", to: "Claude Code/.npm-cache/x")
        XCTAssertEqual(copies.current?.version, "0.117.1", "one that isn't whole yet doesn't count")

        let program = try add()
        XCTAssertEqual(copies.current?.program, program)
        XCTAssertEqual(copies.current?.version, AgentAdapterCopies.version)
        XCTAssertFalse(copies.isBehind)
        XCTAssertFalse(isThere("Claude Code/.npm-cache"), "200 MB nobody needs any more")
        XCTAssertTrue(isThere("node_modules/.bin/claude-agent-acp"), "a chat may still run it")

        copies.delete(copies.leftovers())
        for gone in ["node_modules", "package.json", "package-lock.json", ".npm-cache"] { XCTAssertFalse(isThere(gone), gone) }
        XCTAssertEqual(copies.current?.program, program)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent("Claude Code").path), [AgentAdapterCopies.version])
        XCTAssertTrue(copies.leftovers().isEmpty)
    }

    func testOtherAgentsInTheSameFolderStay() throws {
        try early("0.117.1", beside: ["@openai/codex"])
        try write("#!/bin/sh\n", to: "node_modules/.bin/codex", runs: true)
        try write("{}", to: "node_modules/@openai/codex/package.json")
        try write("node", to: "Node/node-v24/bin/node")
        _ = try add()
        copies.delete(copies.leftovers())
        XCTAssertFalse(isThere("node_modules/.bin/claude-agent-acp"))
        XCTAssertFalse(isThere("node_modules/@anthropic-ai"))
        for kept in ["node_modules/.bin/codex", "node_modules/@openai/codex/package.json", "Node/node-v24/bin/node"] { XCTAssertTrue(isThere(kept), kept) }
        let notes = try String(contentsOf: root.appendingPathComponent("package.json"), encoding: .utf8)
        XCTAssertTrue(notes.contains("codex"), notes)
        XCTAssertFalse(notes.contains("claude-agent-acp"), "npm would bring it back with the next agent: \(notes)")
        XCTAssertTrue(copies.leftovers().isEmpty)
    }

    /// Something else at the last step, and the copy that was set aside comes back.
    func testACopyThatCantBeKeptLeavesTheOldOne() throws {
        let program = try add()
        XCTAssertThrowsError(try copies.keep(root.appendingPathComponent("nothing here")))
        XCTAssertEqual(copies.current?.program, program)
    }

    func testAFirstInstallThatStoppedHalfwayGoes() throws {
        let half = try copies.staging()
        try write("x", to: "Claude Code/.first-look/x")
        XCTAssertEqual(copies.leftovers().map(\.lastPathComponent), [half.lastPathComponent])
    }

    func testTheSameVersionAgainTakesItsPlace() throws {
        let first = try add()
        XCTAssertEqual(try add(), first)
        XCTAssertEqual(copies.leftovers().count, 1)
        copies.delete(copies.leftovers())
        XCTAssertEqual(copies.current?.program, first)
    }
}
