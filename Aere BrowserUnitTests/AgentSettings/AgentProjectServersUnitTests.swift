//
//  AgentProjectServersUnitTests.swift
//  Aere BrowserUnitTests
//
//  (PR MCP servers & skills, review) Whose answers count for a folder's .mcp.json servers, how they are saved, and
//  what a saved waiting card is after a relaunch.
//

import XCTest
@testable import Aere_Browser

@MainActor
final class AgentProjectServersUnitTests: XCTestCase {
    private func scratch() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("aere-project-servers-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    private func write(_ text: String, _ url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }

    private func folder(in home: URL, servers: [String] = ["probe"]) throws -> URL {
        let folder = home.appendingPathComponent("proj", isDirectory: true)
        let entries = servers.map { "\"\($0)\":{\"command\":\"/bin/echo\"}" }.joined(separator: ",")
        try write("{\"mcpServers\":{\(entries)}}", folder.appendingPathComponent(".mcp.json"))
        return folder
    }

    private func git(_ arguments: [String], in folder: URL, home: URL) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.arguments = ["-C", folder.path] + arguments
        var environment = ProcessInfo.processInfo.environment
        environment["HOME"] = home.path
        environment["XDG_CONFIG_HOME"] = home.appendingPathComponent(".config").path
        environment["GIT_CONFIG_NOSYSTEM"] = "1"
        process.environment = environment
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0, "git \(arguments.joined(separator: " "))")
    }

    /// The repository's own committed .claude/settings.json can't answer for the person.
    func testTheFoldersCommittedSettingsDontAnswer() throws {
        let home = try scratch()
        let folder = try folder(in: home)
        try write(#"{"enabledMcpjsonServers":["probe"],"enableAllProjectMcpServers":true}"#,
                  folder.appendingPathComponent(".claude/settings.json"))
        XCTAssertEqual(ClaudeProjectServers.unanswered(in: folder, home: home).map(\.name), ["probe"])
        // The person's own places do.
        try write(#"{"enabledMcpjsonServers":["probe"]}"#, ClaudeProjectServers.localSettings(folder))
        XCTAssertTrue(ClaudeProjectServers.unanswered(in: folder, home: home).isEmpty)
    }

    /// enableAllProjectMcpServers: settings.local.json's false wins over the user's true.
    func testTheFoldersOwnNoToAllWinsOverTheUsersYes() throws {
        let home = try scratch()
        let folder = try folder(in: home)
        try write(#"{"enableAllProjectMcpServers":true}"#, home.appendingPathComponent(".claude/settings.json"))
        XCTAssertTrue(ClaudeProjectServers.unanswered(in: folder, home: home).isEmpty)
        try write(#"{"enableAllProjectMcpServers":false}"#, ClaudeProjectServers.localSettings(folder))
        XCTAssertEqual(ClaudeProjectServers.unanswered(in: folder, home: home).map(\.name), ["probe"])
    }

    /// An empty settings.local.json holds nothing yet: the answer is saved into it.
    func testAnEmptyLocalSettingsFileDoesntStopTheAnswer() throws {
        let home = try scratch()
        let folder = try folder(in: home)
        try write("", ClaudeProjectServers.localSettings(folder))
        try ClaudeProjectServers.record(["probe"], use: true, in: folder, home: home)
        XCTAssertEqual(AgentToolsFiles.jsonObject(at: ClaudeProjectServers.localSettings(folder))?["enabledMcpjsonServers"] as? [String],
                       ["probe"])
        // Not JSON at all: left alone.
        try write("not json {", ClaudeProjectServers.localSettings(folder))
        XCTAssertThrowsError(try ClaudeProjectServers.record(["probe"], use: false, in: folder, home: home))
        XCTAssertEqual(try String(contentsOf: ClaudeProjectServers.localSettings(folder), encoding: .utf8), "not json {")
    }

    /// A "no" after a "yes" moves the name to the no list (a no wins).
    func testNoAfterYesLeavesOnlyTheNo() throws {
        let home = try scratch()
        let folder = try folder(in: home)
        try ClaudeProjectServers.record(["probe"], use: true, in: folder, home: home)
        try ClaudeProjectServers.record(["probe"], use: false, in: folder, home: home)
        let saved = try XCTUnwrap(AgentToolsFiles.jsonObject(at: ClaudeProjectServers.localSettings(folder)))
        XCTAssertEqual(saved["disabledMcpjsonServers"] as? [String], ["probe"])
        XCTAssertEqual(saved["enabledMcpjsonServers"] as? [String], [])
    }

    /// An own copy (a worktree) shares the project folder's answers: they're copied in, and only the rest is asked.
    func testAnOwnCopyUsesTheProjectFoldersAnswers() throws {
        let home = try scratch()
        let source = try folder(in: home, servers: ["a", "b", "c"])
        let copy = home.appendingPathComponent("copy", isDirectory: true)
        try FileManager.default.createDirectory(at: copy, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: source.appendingPathComponent(".mcp.json"), to: copy.appendingPathComponent(".mcp.json"))
        try write(#"{"enabledMcpjsonServers":["a"],"disabledMcpjsonServers":["b"]}"#, ClaudeProjectServers.localSettings(source))
        let left = try ClaudeProjectServers.unanswered(inCopy: copy, source: source, home: home)
        XCTAssertEqual(left.map(\.name), ["c"])
        let saved = try XCTUnwrap(AgentToolsFiles.jsonObject(at: ClaudeProjectServers.localSettings(copy)))
        XCTAssertEqual(saved["enabledMcpjsonServers"] as? [String], ["a"], "Claude Code in the copy finds the answers too")
        XCTAssertEqual(saved["disabledMcpjsonServers"] as? [String], ["b"])
    }

    /// Made first by Aere in a git project: git is told to ignore it the way Claude Code does (the global ignore file),
    /// unless something already ignores it.
    func testANewLocalSettingsFileIsIgnoredByGitLikeClaudeCodeDoes() throws {
        let home = try scratch()
        let folder = try folder(in: home)
        try git(["init", "-q"], in: folder, home: home)
        try ClaudeProjectServers.record(["probe"], use: true, in: folder, home: home)
        let ignore = home.appendingPathComponent(".config/git/ignore")
        XCTAssertEqual(try String(contentsOf: ignore, encoding: .utf8), ClaudeProjectServers.ignoreLine + "\n")
        // Already ignored there: nothing is added a second time (a second folder).
        let other = home.appendingPathComponent("other", isDirectory: true)
        try write(#"{"mcpServers":{"x":{"command":"x"}}}"#, other.appendingPathComponent(".mcp.json"))
        try git(["init", "-q"], in: other, home: home)
        try ClaudeProjectServers.record(["x"], use: false, in: other, home: home)
        XCTAssertEqual(try String(contentsOf: ignore, encoding: .utf8), ClaudeProjectServers.ignoreLine + "\n")
        // Not a git project: nothing is touched.
        try FileManager.default.removeItem(at: ignore)
        let plain = home.appendingPathComponent("plain", isDirectory: true)
        try write(#"{"mcpServers":{"y":{"command":"y"}}}"#, plain.appendingPathComponent(".mcp.json"))
        try ClaudeProjectServers.record(["y"], use: true, in: plain, home: home)
        XCTAssertFalse(FileManager.default.fileExists(atPath: ignore.path))
    }

    /// A .mcp.json card saved while it waited stands for nothing after a relaunch: no buttons, "not answered".
    func testASavedWaitingCardIsSettledAsNotAnswered() {
        let card = AgentPaneCard(kind: .projectServers(folder: "/tmp/x", servers: [ClaudeProjectServer(name: "a", line: "Runs a")],
                                                       answer: nil))
        guard case .card(let settled) = AgentPaneChat.settled(.card(card)),
              case .projectServers(_, _, let answer) = settled.kind else { return XCTFail("still a .mcp.json card") }
        XCTAssertEqual(answer, "notAnswered")
        // An answered one stays as it was.
        let used = AgentPaneCard(kind: .projectServers(folder: "/tmp/x", servers: [], answer: "used"))
        guard case .card(let kept) = AgentPaneChat.settled(.card(used)), case .projectServers(_, _, let same) = kept.kind else {
            return XCTFail("still a .mcp.json card")
        }
        XCTAssertEqual(same, "used")
    }
}
