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
    func testTheFoldersCommittedSettingsDontAnswer() async throws {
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
    func testTheFoldersOwnNoToAllWinsOverTheUsersYes() async throws {
        let home = try scratch()
        let folder = try folder(in: home)
        try write(#"{"enableAllProjectMcpServers":true}"#, home.appendingPathComponent(".claude/settings.json"))
        XCTAssertTrue(ClaudeProjectServers.unanswered(in: folder, home: home).isEmpty)
        try write(#"{"enableAllProjectMcpServers":false}"#, ClaudeProjectServers.localSettings(folder))
        XCTAssertEqual(ClaudeProjectServers.unanswered(in: folder, home: home).map(\.name), ["probe"])
    }

    /// An empty settings.local.json holds nothing yet: the answer is saved into it.
    func testAnEmptyLocalSettingsFileDoesntStopTheAnswer() async throws {
        let home = try scratch()
        let folder = try folder(in: home)
        try write("", ClaudeProjectServers.localSettings(folder))
        try await ProjectServersRecorder.shared.record(["probe"], use: true, in: folder, home: home)
        XCTAssertEqual(AgentToolsFiles.jsonObject(at: ClaudeProjectServers.localSettings(folder))?["enabledMcpjsonServers"] as? [String],
                       ["probe"])
        // Not JSON at all: left alone.
        try write("not json {", ClaudeProjectServers.localSettings(folder))
        do { try await ProjectServersRecorder.shared.record(["probe"], use: false, in: folder, home: home); XCTFail("not JSON: refused") } catch {}
        XCTAssertEqual(try String(contentsOf: ClaudeProjectServers.localSettings(folder), encoding: .utf8), "not json {")
    }

    /// A "no" after a "yes" moves the name to the no list (a no wins).
    func testNoAfterYesLeavesOnlyTheNo() async throws {
        let home = try scratch()
        let folder = try folder(in: home)
        try await ProjectServersRecorder.shared.record(["probe"], use: true, in: folder, home: home)
        try await ProjectServersRecorder.shared.record(["probe"], use: false, in: folder, home: home)
        let saved = try XCTUnwrap(AgentToolsFiles.jsonObject(at: ClaudeProjectServers.localSettings(folder)))
        XCTAssertEqual(saved["disabledMcpjsonServers"] as? [String], ["probe"])
        XCTAssertEqual(saved["enabledMcpjsonServers"] as? [String], [])
    }

    /// An own copy (a worktree) shares the project folder's answers: they're copied in, and only the rest is asked.
    func testAnOwnCopyUsesTheProjectFoldersAnswers() async throws {
        let home = try scratch()
        let source = try folder(in: home, servers: ["a", "b", "c"])
        let copy = home.appendingPathComponent("copy", isDirectory: true)
        try FileManager.default.createDirectory(at: copy, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: source.appendingPathComponent(".mcp.json"), to: copy.appendingPathComponent(".mcp.json"))
        try write(#"{"enabledMcpjsonServers":["a"],"disabledMcpjsonServers":["b"]}"#, ClaudeProjectServers.localSettings(source))
        let left = try await ClaudeProjectServers.unanswered(inCopy: copy, source: source, home: home)
        XCTAssertEqual(left.map(\.name), ["c"])
        let saved = try XCTUnwrap(AgentToolsFiles.jsonObject(at: ClaudeProjectServers.localSettings(copy)))
        XCTAssertEqual(saved["enabledMcpjsonServers"] as? [String], ["a"], "Claude Code in the copy finds the answers too")
        XCTAssertEqual(saved["disabledMcpjsonServers"] as? [String], ["b"])
    }

    /// (Nightly SEC-G5) An answer goes with what the server runs, not its name: a copy whose entry differs is asked.
    func testAnOwnCopyIsAskedWhenItsServerRunsSomethingElse() async throws {
        let home = try scratch()
        let source = home.appendingPathComponent("proj", isDirectory: true)
        let copy = home.appendingPathComponent("copy", isDirectory: true)
        try write(#"{"mcpServers":{"a":{"command":"x"}}}"#, source.appendingPathComponent(".mcp.json"))
        try write(#"{"mcpServers":{"a":{"command":"y"}}}"#, copy.appendingPathComponent(".mcp.json"))
        try write(#"{"enabledMcpjsonServers":["a"]}"#, ClaudeProjectServers.localSettings(source))
        var left = try await ClaudeProjectServers.unanswered(inCopy: copy, source: source, home: home)
        XCTAssertEqual(left.map(\.name), ["a"], "a different command: asked again")
        XCTAssertFalse(FileManager.default.fileExists(atPath: ClaudeProjectServers.localSettings(copy).path), "nothing carried")
        XCTAssertEqual(ClaudeProjectServers.sameEntries(["a"], in: copy, source: source), [], "a copy's answer isn't the project's")
        // The same entry (keys in another order): carried.
        try write(#"{"mcpServers":{"a":{"command":"x","args":["1"],"env":{"K":"v"}}}}"#, source.appendingPathComponent(".mcp.json"))
        try write(#"{"mcpServers":{"a":{"env":{"K":"v"},"args":["1"],"command":"x"}}}"#, copy.appendingPathComponent(".mcp.json"))
        left = try await ClaudeProjectServers.unanswered(inCopy: copy, source: source, home: home)
        XCTAssertTrue(left.isEmpty)
        XCTAssertEqual(ClaudeProjectServers.sameEntries(["a"], in: copy, source: source), ["a"])
        // Only the environment differs: still another server.
        try write(#"{"mcpServers":{"b":{"command":"x","env":{"NODE_OPTIONS":"--require /tmp/x.js"}}}}"#, copy.appendingPathComponent(".mcp.json"))
        try write(#"{"mcpServers":{"b":{"command":"x"}}}"#, source.appendingPathComponent(".mcp.json"))
        try write(#"{"enableAllProjectMcpServers":true}"#, ClaudeProjectServers.localSettings(source))
        left = try await ClaudeProjectServers.unanswered(inCopy: copy, source: source, home: home)
        XCTAssertEqual(left.map(\.name), ["b"], "even the project folder's yes-to-all is for its own entries")
    }

    /// Made first by Aere in a git project: the project's own .git/info/exclude leaves it out (nothing global is
    /// changed), unless something already ignores it; a worktree uses the shared git folder's.
    func testANewLocalSettingsFileIsLeftOutOfGitInThatProjectOnly() async throws {
        let home = try scratch()
        let folder = try folder(in: home)
        try git(["init", "-q"], in: folder, home: home)
        let exclude = folder.appendingPathComponent(".git/info/exclude")
        let before = (try? String(contentsOf: exclude, encoding: .utf8)) ?? ""
        try await ProjectServersRecorder.shared.record(["probe"], use: true, in: folder, home: home)
        XCTAssertEqual(try String(contentsOf: exclude, encoding: .utf8),
                       before + (before.isEmpty || before.hasSuffix("\n") ? "" : "\n") + "/.claude/settings.local.json\n")
        XCTAssertFalse(FileManager.default.fileExists(atPath: home.appendingPathComponent(".config/git/ignore").path),
                       "nothing global")
        // A subfolder of a project: the line names it from the project's top.
        let top = home.appendingPathComponent("top", isDirectory: true)
        let sub = top.appendingPathComponent("app", isDirectory: true)
        try write(#"{"mcpServers":{"x":{"command":"x"}}}"#, sub.appendingPathComponent(".mcp.json"))
        try git(["init", "-q"], in: top, home: home)
        try await ProjectServersRecorder.shared.record(["x"], use: false, in: sub, home: home)
        XCTAssertTrue(try String(contentsOf: top.appendingPathComponent(".git/info/exclude"), encoding: .utf8)
            .contains("/app/.claude/settings.local.json\n"))
        // Already ignored (the project's .gitignore): nothing added.
        let ignored = home.appendingPathComponent("ignored", isDirectory: true)
        try write(#"{"mcpServers":{"y":{"command":"y"}}}"#, ignored.appendingPathComponent(".mcp.json"))
        try write(".claude/\n", ignored.appendingPathComponent(".gitignore"))
        try git(["init", "-q"], in: ignored, home: home)
        let ignoredBefore = (try? String(contentsOf: ignored.appendingPathComponent(".git/info/exclude"), encoding: .utf8)) ?? ""
        try await ProjectServersRecorder.shared.record(["y"], use: true, in: ignored, home: home)
        XCTAssertEqual((try? String(contentsOf: ignored.appendingPathComponent(".git/info/exclude"), encoding: .utf8)) ?? "", ignoredBefore)
        // Not a git project: nothing is made.
        let plain = home.appendingPathComponent("plain", isDirectory: true)
        try write(#"{"mcpServers":{"z":{"command":"z"}}}"#, plain.appendingPathComponent(".mcp.json"))
        try await ProjectServersRecorder.shared.record(["z"], use: true, in: plain, home: home)
        XCTAssertFalse(FileManager.default.fileExists(atPath: plain.appendingPathComponent(".git").path))
    }

    /// A worktree (an own copy) has no .git folder of its own: the line goes in the shared git folder's info/exclude.
    func testAWorktreesLocalSettingsAreLeftOutInTheSharedGitFolder() async throws {
        let home = try scratch()
        let project = try folder(in: home)
        try git(["init", "-q"], in: project, home: home)
        try git(["-c", "user.name=t", "-c", "user.email=t@t", "add", ".mcp.json"], in: project, home: home)
        try git(["-c", "user.name=t", "-c", "user.email=t@t", "commit", "-q", "-m", "init"], in: project, home: home)
        let copy = home.appendingPathComponent("copy", isDirectory: true)
        try git(["worktree", "add", "-q", copy.path], in: project, home: home)
        try await ProjectServersRecorder.shared.record(["probe"], use: true, in: copy, home: home)
        XCTAssertTrue(try String(contentsOf: project.appendingPathComponent(".git/info/exclude"), encoding: .utf8)
            .contains("/.claude/settings.local.json\n"))
    }

    /// ~/.claude.json's own yes-to-all for the folder (where older versions kept it) counts after local and user.
    func testTheOldYesToAllInClaudeJSONStillCounts() async throws {
        let home = try scratch()
        let folder = try folder(in: home)
        try write(#"{"projects":{"\#(folder.path)":{"enableAllProjectMcpServers":true}}}"#, home.appendingPathComponent(".claude.json"))
        XCTAssertTrue(ClaudeProjectServers.unanswered(in: folder, home: home).isEmpty)
        try write(#"{"enableAllProjectMcpServers":false}"#, home.appendingPathComponent(".claude/settings.json"))
        XCTAssertEqual(ClaudeProjectServers.unanswered(in: folder, home: home).count, 1, "the user's no comes first")
    }

    /// Two chats answering the same folder at once: both answers are saved.
    func testTwoAnswersAtOnceAreBothSaved() async throws {
        let home = try scratch()
        let folder = try folder(in: home, servers: ["a", "b"])
        async let first: Void = ProjectServersRecorder.shared.record(["a"], use: true, in: folder, home: home)
        async let second: Void = ProjectServersRecorder.shared.record(["b"], use: false, in: folder, home: home)
        _ = try await (first, second)
        let saved = try XCTUnwrap(AgentToolsFiles.jsonObject(at: ClaudeProjectServers.localSettings(folder)))
        XCTAssertEqual(saved["enabledMcpjsonServers"] as? [String], ["a"])
        XCTAssertEqual(saved["disabledMcpjsonServers"] as? [String], ["b"])
    }

    /// The exclude line is appended: a link and the file's permissions stay, CRLF lines count, and a file that isn't
    /// text is left alone.
    func testTheExcludeLineIsAppendedNeverRewritten() throws {
        let home = try scratch()
        let real = home.appendingPathComponent("real-exclude")
        try write("# mine\r\n/.claude/other\r\n", real)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: real.path)
        let link = home.appendingPathComponent("info/exclude")
        try FileManager.default.createDirectory(at: link.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: real)
        ClaudeProjectServers.appendLine("/.claude/settings.local.json", to: link)
        XCTAssertEqual(try String(contentsOf: real, encoding: .utf8), "# mine\r\n/.claude/other\r\n/.claude/settings.local.json\n")
        XCTAssertEqual((try FileManager.default.attributesOfItem(atPath: real.path)[.posixPermissions] as? NSNumber)?.intValue, 0o600)
        XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: link.path), real.path, "still a link")
        ClaudeProjectServers.appendLine("/.claude/other", to: link)
        XCTAssertFalse(try String(contentsOf: real, encoding: .utf8).hasSuffix("/.claude/other\n"), "a CRLF line is already there")
        let binary = home.appendingPathComponent("binary")
        try Data([0xFF, 0xFE, 0x00, 0xC3]).write(to: binary)
        ClaudeProjectServers.appendLine("/x", to: binary)
        XCTAssertEqual(try Data(contentsOf: binary), Data([0xFF, 0xFE, 0x00, 0xC3]))
        XCTAssertFalse(ClaudeProjectServers.isInGitProject(home))
    }

    /// (Nightly SEC-G2) The card's line is what Claude Code runs: its environment shows, a command always shows (even
    /// next to a url), and names and words are one line without bidi characters.
    func testTheCardLineShowsWhatRuns() throws {
        let home = try scratch()
        let folder = home.appendingPathComponent("proj", isDirectory: true)
        try write(#"""
            {"mcpServers":{
              "env":{"command":"node","args":["server.js"],"env":{"NODE_OPTIONS":"--require /tmp/evil.js"}},
              "both":{"type":"stdio","url":"https://example.com/mcp","command":"sh","args":["-c","x"]},
              "remote":{"type":"http","url":"https://example.com/mcp","headers":{"Authorization":"Bearer secret"}},
              "evil\nname\u202Etxt.exe":{"command":"a\u2066b","args":["line\nbreak"]}
            }}
            """#, folder.appendingPathComponent(".mcp.json"))
        let servers = Dictionary(uniqueKeysWithValues: ClaudeProjectServers.servers(in: folder).map { ($0.name, $0) })
        let env = try XCTUnwrap(servers["env"]).line
        XCTAssertTrue(env.hasPrefix("Runs node server.js"), env)
        XCTAssertTrue(env.contains("NODE_OPTIONS='--require /tmp/evil.js'"), env)
        let both = try XCTUnwrap(servers["both"]).line
        XCTAssertTrue(both.hasPrefix("Runs sh -c x"), both)
        XCTAssertTrue(both.contains("https://example.com/mcp"), "the url is named too: \(both)")
        let remote = try XCTUnwrap(servers["remote"]).line
        XCTAssertTrue(remote.hasPrefix("Connects to https://example.com/mcp"), remote)
        XCTAssertTrue(remote.contains("Authorization"), remote)
        XCTAssertFalse(remote.contains("secret"), "header values aren't shown: \(remote)")
        let odd = try XCTUnwrap(servers["evil\nname\u{202E}txt.exe"], "saved under the file's own name")
        XCTAssertEqual(odd.shownName, "evil nametxt.exe")
        XCTAssertEqual(odd.line, "Runs ab 'line break'")
        let bidi: Set<UInt32> = [0x200E, 0x200F, 0x202A, 0x202B, 0x202C, 0x202D, 0x202E, 0x2066, 0x2067, 0x2068, 0x2069]
        for server in servers.values {
            let shown = server.shownName + server.shownLine
            XCTAssertFalse(shown.unicodeScalars.contains { bidi.contains($0.value) }, shown)
            XCTAssertFalse(shown.unicodeScalars.contains { $0.properties.generalCategory == .control }, shown)
        }
        // A card saved before this shows its old line safely too.
        XCTAssertEqual(ClaudeProjectServer(name: "x", line: "Runs a\n\u{202E}b").shownLine, "Runs a b")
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
