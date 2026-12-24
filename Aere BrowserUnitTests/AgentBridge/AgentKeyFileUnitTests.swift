@testable import Aere_Browser
import AereAgentKit
import Foundation
import XCTest

/// (2026-12-24, Sanskar: "stop the token from getting into logs") Reading an agent's settings, or the `aere` command beside its
/// skill, must never show a key: they only say where it is. Everything is in a temporary home with a made-up `claude`.
@MainActor
final class AgentKeyFileUnitTests: XCTestCase {
    private let helper = "/Applications/Aere Browser.app/Contents/Helpers/aere"
    private let targets: [AgentConnectTarget] = [.claudeCode, .codex, .antigravity]
    private var home: URL!

    override func setUp() async throws {
        home = FileManager.default.temporaryDirectory.appendingPathComponent("aere-keys-\(UUID().uuidString)/home", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        AgentConnectFlow.disconnected = []
    }

    override func tearDown() async throws {
        AgentConnectFiles.beforeReplaceForTests = nil
        try? FileManager.default.removeItem(at: home.deletingLastPathComponent())
        for entry in AgentClientTokens.shared.entries { AgentClientTokens.shared.revoke(clientID: entry.clientID) }
    }

    private func write(_ relative: String, _ text: String) throws {
        let file = home.appendingPathComponent(relative)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: file)
    }

    private func read(_ relative: String) -> String? {
        (try? Data(contentsOf: home.appendingPathComponent(relative))).map { String(decoding: $0, as: UTF8.self) }
    }

    /// A `claude` that logs its arguments and writes ~/.claude.json the way `claude mcp add/remove` would.
    private func connector() throws -> AgentConnector {
        let script = home.deletingLastPathComponent().appendingPathComponent("claude")
        let body = "#!/bin/sh\necho \"$@\" >> \"$HOME/argv.log\"\ncase \"$2\" in\n"
            + "  add) printf '{\"mcpServers\":{\"aere\":{\"command\":\"%s\",\"args\":[\"mcp\"],\"env\":{\"AERE_CLIENT_TOKEN\":\"%s\"}}}}' \"$9\" \"${7#AERE_CLIENT_TOKEN=}\" > \"$HOME/.claude.json\" ;;\n"
            + "  remove) printf '{\"mcpServers\":{}}' > \"$HOME/.claude.json\" ;;\nesac\n"
        try Data(body.utf8).write(to: script)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        return AgentConnector(home: home, helperPath: helper, environment: AgentConnectEnvironment(
            claudeExecutable: { _ in script }, claudeRunner: AgentConnectEnvironment.live.claudeRunner))
    }

    /// Files in the home folder, outside Aere's key folder, that hold something like a key.
    private func filesWithAKey() throws -> [String] {
        try FileManager.default.subpathsOfDirectory(atPath: home.path).filter { path in
            guard !path.contains("/Agents/keys/"), let text = read(path) else { return false }
            return text.range(of: "aere_[A-Za-z0-9_-]{20,}", options: .regularExpression) != nil
        }
    }

    private func mode(_ url: URL) throws -> Int {
        ((try FileManager.default.attributesOfItem(atPath: url.path))[.posixPermissions] as? NSNumber)?.intValue ?? -1
    }

    // MARK: Connect

    func testNothingAnAgentReadsHoldsAKey() async throws {
        let connector = try connector()
        for target in targets {
            let problem = try await AgentConnectFlow.connect(target, using: connector)
            XCTAssertNil(problem)
        }
        XCTAssertEqual(try filesWithAKey(), [])
        XCTAssertTrue(read("argv.log")?.contains("AERE_CLIENT_TOKEN=file:/") == true, "nor do the arguments of `claude`")
        let statuses = await connector.targets()
        for target in targets {
            XCTAssertEqual(statuses.first { $0.target == target }?.isConnected, true, "\(target)")
            for via in ["mcp", "cli"] {
                let file = connector.keyFile(for: target, via: via)
                let key = try XCTUnwrap(AgentKeyFile.key(from: AgentKeyFile.value(for: file)), "\(target) \(via)")
                XCTAssertEqual(AgentClientTokens.shared.entry(forToken: key)?.target, target.rawValue)
                XCTAssertEqual(try mode(file), 0o600)
                XCTAssertEqual(try mode(file.deletingLastPathComponent()), 0o700)
            }
        }
    }

    /// The agent wrote its settings at the same moment: Aere writes nothing, and a key it had is as it was.
    func testAConnectThatFailsLeavesTheKeyAlone() async throws {
        let connector = try connector()
        let file = connector.keyFile(for: .codex, via: "mcp")
        for before in [nil, "aere_" + String(repeating: "b", count: 43) + "\n"] {
            try write(".codex/config.toml", "model = \"gpt\"\n")
            if let before { try Data(before.utf8).write(to: file) }
            AgentConnectFiles.beforeReplaceForTests = {
                if $0.lastPathComponent == "config.toml" { try? Data("model = \"mini\"\n".utf8).write(to: $0) }
            }
            do {
                try await connector.apply(try await connector.preview(.codex))
                XCTFail("wrote over the agent's change")
            } catch {}
            XCTAssertEqual(read(".codex/config.toml"), "model = \"mini\"\n")
            XCTAssertEqual((try? Data(contentsOf: file)).map { String(decoding: $0, as: UTF8.self) }, before)
        }
    }

    // MARK: Keys from before

    /// What an Aere before 2026-12-24 left: every key in plain text. Returns the keys.
    private func connectTheOldWay() throws -> [String] {
        func key(_ target: AgentConnectTarget, _ via: String) -> String {
            let key = AgentClientTokens.newToken()
            AgentClientTokens.shared.register(token: key, name: "\(target.displayName) \(via)", target: target.rawValue, via: via)
            return key
        }
        var keys: [String] = []
        for target in targets {
            let entry = key(target, "mcp"), command = key(target, "cli")
            keys += [entry, command]
            let json = "{\"mcpServers\":{\"keep\":{\"command\":\"k\"},\"aere\":{\"command\":\"\(helper)\",\"args\":[\"mcp\"],"
                + "\"env\":{\"AERE_CLIENT_TOKEN\":\"\(entry)\"}}}}"
            switch target {
            case .claudeCode: try write(".claude.json", json)
            case .codex:
                let toml = "model = \"gpt\"\n\n[mcp_servers.aere]\ncommand = \"\(helper)\"\nargs = [\"mcp\"]\nenv = { A = \"1\", AERE_CLIENT_TOKEN = \"\(entry)\" }\n"
                try write(".codex/config.toml", toml)
                try write(".codex/config.toml.aere-backup", toml)
            default: try write(".gemini/config/mcp_config.json", json)
            }
            let folder = try XCTUnwrap(AgentConnector.skillFolder(for: target))
            try write(folder + "/aere", AgentConnectSkill.wrapper(helperPath: helper, token: command))
            try write(folder + "/SKILL.md", "My own words.\n")
        }
        return keys
    }

    func testKeysFromBeforeMoveOutOfTheSettingsAtLaunch() async throws {
        let old = try connectTheOldWay()
        let connector = try connector()
        // They work until then.
        var statuses = await connector.targets()
        for target in targets { XCTAssertEqual(statuses.first { $0.target == target }?.isConnected, true, "\(target)") }
        let always = try XCTUnwrap(AgentClientTokens.shared.entry(forToken: old[2]))
        XCTAssertEqual(always.target, "codex")
        AgentBridgeConsent.shared.remember(clientID: always.clientID, displayName: always.name)

        let outcome = await AgentConnectRepair.repair(using: connector, fileExists: { $0 == self.helper })
        XCTAssertEqual(outcome, .init(movedKeys: targets))
        XCTAssertEqual(try filesWithAKey(), [], "the backup copy too")
        for key in old { XCTAssertNil(AgentClientTokens.shared.entry(forToken: key), "a key that may have been printed stops working") }
        statuses = await connector.targets()
        for target in targets {
            XCTAssertEqual(statuses.first { $0.target == target }?.isConnected, true, "\(target)")
            let folder = try XCTUnwrap(AgentConnector.skillFolder(for: target))
            XCTAssertEqual(AgentConnector.wrapperEntry(home.appendingPathComponent(folder))?.target, target.rawValue)
            XCTAssertEqual(read(folder + "/SKILL.md"), "My own words.\n", "only the key moves")
        }
        let codex = try XCTUnwrap(read(".codex/config.toml"))
        XCTAssertTrue(codex.hasPrefix("model = \"gpt\"\n\n[mcp_servers.aere]\n") && codex.contains("A = \"1\""), codex)
        XCTAssertTrue(read(".gemini/config/mcp_config.json")?.contains("\"keep\":{\"command\":\"k\"}") == true)

        // An agent that connects without asking still does, by its new key; the others still ask.
        let new = try XCTUnwrap(AgentClientTokens.clientID(inSettings: AgentKeyFile.value(for: connector.keyFile(for: .codex, via: "mcp"))))
        let allowed = AgentBridgeConsent.shared.allowedClients
        XCTAssertEqual(allowed[new], "Codex")
        XCTAssertNil(allowed[always.clientID])
        let command = AgentClientTokens.clientID(inSettings: AgentKeyFile.value(for: connector.keyFile(for: .codex, via: "cli")))
        XCTAssertNil(allowed[try XCTUnwrap(command)])

        // The next launch finds nothing to do.
        XCTAssertTrue(AgentConnectRepair.stale(home: home, helper: helper, fileExists: { _ in true }).isEmpty)
        let log = read("argv.log")
        let again = await AgentConnectRepair.repair(using: connector, fileExists: { $0 == self.helper })
        XCTAssertEqual(again, .init())
        XCTAssertEqual(read("argv.log"), log)
    }

    /// A disconnected agent, another copy's entry and a wrapper with another agent's key stay as they are.
    func testOnlyThisAppsOwnKeysMove() async throws {
        _ = try connectTheOldWay()
        AgentConnectFlow.disconnected = [.claudeCode]
        defer { AgentConnectFlow.disconnected = [] }
        let other = "[mcp_servers.aere]\ncommand = \"/Users/a/Applications/Aere Browser Dev.app/Contents/Helpers/aere\"\nargs = [\"mcp\"]\n"
            + "env = { AERE_CLIENT_TOKEN = \"\(AgentClientTokens.newToken())\" }\n"
        try write(".codex/config.toml", other)
        try FileManager.default.removeItem(at: home.appendingPathComponent(".agents"))
        try write(".gemini/config/mcp_config.json", "{}")
        let shared = AgentClientTokens.newToken()
        AgentClientTokens.shared.register(token: shared, name: "Gemini CLI", target: "geminiCLI", via: "cli")
        try write(".gemini/skills/aere/aere", AgentConnectSkill.wrapper(helperPath: helper, token: shared))
        let before = [".claude.json", ".claude/skills/aere/aere", ".gemini/skills/aere/aere"].map(read)

        let outcome = await AgentConnectRepair.repair(using: try connector(), fileExists: { _ in true })
        XCTAssertEqual(outcome, .init())
        XCTAssertEqual([".claude.json", ".claude/skills/aere/aere", ".gemini/skills/aere/aere"].map(read), before)
        XCTAssertEqual(read(".codex/config.toml"), other)
        XCTAssertNotNil(AgentClientTokens.shared.entry(forToken: shared))
        XCTAssertNil(read("argv.log"))
    }

    // MARK: The file

    /// The path comes from a settings file: nothing but one of Aere's keys is ever read through it.
    func testOnlyAKeyIsReadFromAFile() throws {
        let key = AgentClientTokens.newToken()
        XCTAssertEqual(AgentKeyFile.key(from: key), key, "a key itself, as Aere gives its own chats")
        let file = home.appendingPathComponent("it's a key")
        let value = AgentKeyFile.value(for: file)
        XCTAssertNil(AgentKeyFile.key(from: value), "no file")
        try Data((key + "\n").utf8).write(to: file)
        XCTAssertEqual(AgentKeyFile.key(from: value), key)
        for text in ["", "secret of another program", key + "\nmore", "aere_" + String(repeating: "x", count: 400)] {
            try Data(text.utf8).write(to: file)
            XCTAssertNil(AgentKeyFile.key(from: value), text)
        }
        XCTAssertNil(AgentKeyFile.key(from: AgentKeyFile.value(for: home)), "a folder")
        try Data(key.utf8).write(to: file)
        let link = home.appendingPathComponent("link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: file)
        XCTAssertNil(AgentKeyFile.key(from: AgentKeyFile.value(for: link)), "a link")
        XCTAssertNil(AgentClientTokens.validated(value), "a client can't send a place instead of a key")
    }
}
