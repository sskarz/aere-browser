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
        AgentConnector.claudeLostItsEntry = false
    }

    override func tearDown() async throws {
        AgentConnectFiles.beforeReplaceForTests = nil
        AgentConnector.claudeLostItsEntry = false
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

    /// A `claude` that logs its arguments and writes ~/.claude.json the way `claude mcp add/remove` would. `add` fails as often as
    /// the file "failures" beside the home has characters.
    private func connector() throws -> AgentConnector {
        let script = home.deletingLastPathComponent().appendingPathComponent("claude")
        let body = "#!/bin/sh\necho \"$@\" >> \"$HOME/argv.log\"\ncase \"$2\" in\n"
            + "  add) f=$(cat \"$HOME/../failures\" 2>/dev/null); if [ -n \"$f\" ]; then printf %s \"${f#?}\" > \"$HOME/../failures\"; exit 1; fi ;;\nesac\ncase \"$2\" in\n"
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

    /// (Review) An update that also brings new words for the skill.
    func testACommandStaysTheSameAgentWhenItsSkillIsUpdated() async throws {
        let old = try connectTheOldWay()
        let current = AgentConnectSkill.text(commandPath: home.path + "/.agents/skills/aere/aere")
        // (Words Aere wrote, only not today's for this folder.)
        try write(".agents/skills/aere/SKILL.md", AgentConnectSkill.text(commandPath: "/Users/a b/.agents/skills/aere/aere"))
        let command = try XCTUnwrap(AgentClientTokens.shared.entry(forToken: old[3]))
        AgentBridgeConsent.shared.remember(clientID: command.clientID, displayName: command.name)
        let connector = try connector()
        let outcome = await AgentConnectRepair.repair(using: connector, fileExists: { $0 == self.helper })
        XCTAssertEqual(outcome.skills, [.codex])
        XCTAssertEqual(read(".agents/skills/aere/SKILL.md"), current)
        let place = AgentKeyFile.value(for: connector.keyFile(for: .codex, via: "cli"))
        XCTAssertEqual(AgentClientTokens.shared.entry(inSettings: place)?.clientID, command.clientID)
        XCTAssertEqual(AgentBridgeConsent.shared.allowedClients, [command.clientID: command.name])
        XCTAssertNotNil(AgentClientTokens.shared.entry(forToken: old[3]), "until the next launch")
        XCTAssertEqual(try filesWithAKey(), [])
    }

    private func codexSettings(_ key: String) -> String {
        "model = \"gpt\"\n\n[mcp_servers.aere]\ncommand = \"\(helper)\" # mine\nargs = [\"mcp\"]\nenv = { A = \"1\", AERE_CLIENT_TOKEN = \"\(key)\" }\n"
    }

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
                try write(".codex/config.toml", codexSettings(entry))
                try write(".codex/config.toml.aere-backup", codexSettings(entry))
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
        XCTAssertEqual(outcome, .init(newKeys: targets))
        XCTAssertEqual(try filesWithAKey(), [], "the backup copy too")
        let place = AgentKeyFile.value(for: connector.keyFile(for: .codex, via: "mcp"))
        XCTAssertEqual(AgentClientTokens.shared.entry(forToken: old[2])?.clientID, always.clientID, "an agent that is open has it in memory")
        XCTAssertEqual(AgentClientTokens.shared.entry(inSettings: place)?.clientID, always.clientID, "with its new key it is the same agent")
        XCTAssertEqual(Set(AgentClientTokens.shared.entries.map(\.clientID)), Set(old.map(AgentClientTokens.clientID(forToken:))))
        statuses = await connector.targets()
        for target in targets {
            XCTAssertEqual(statuses.first { $0.target == target }?.isConnected, true, "\(target)")
            let folder = try XCTUnwrap(AgentConnector.skillFolder(for: target))
            XCTAssertEqual(AgentConnector.wrapperEntry(home.appendingPathComponent(folder))?.target, target.rawValue)
            XCTAssertEqual(read(folder + "/SKILL.md"), "My own words.\n", "only the key moves")
        }
        let codex = try XCTUnwrap(read(".codex/config.toml"))
        XCTAssertEqual(codex, codexSettings(place), "every other byte stays")
        XCTAssertTrue(read(".gemini/config/mcp_config.json")?.contains("\"keep\":{\"command\":\"k\"}") == true)

        XCTAssertEqual(AgentBridgeConsent.shared.allowedClients, [always.clientID: always.name], "it still connects without asking, only it")

        // The next launch finds nothing to do.
        let keys = Set(AgentClientTokens.shared.entries.map(\.keyID))
        XCTAssertTrue(AgentConnectRepair.stale(home: home, helper: helper, keys: keys, fileExists: { _ in true }).isEmpty)
        let log = read("argv.log")
        let again = await AgentConnectRepair.repair(using: connector, fileExists: { $0 == self.helper })
        XCTAssertEqual(again, .init())
        XCTAssertEqual(read("argv.log"), log)

        // It ends the old keys, except one that an agent wrote back.
        try write(".codex/config.toml", codexSettings(old[2]))
        await AgentConnectRepair.dropReplacedKeys(home: home, before: .distantPast)
        XCTAssertNotNil(AgentClientTokens.shared.entry(forToken: old[0]), "not in the launch that replaced it")
        await AgentConnectRepair.dropReplacedKeys(home: home, before: .distantFuture)
        XCTAssertEqual(old.map { AgentClientTokens.shared.entry(forToken: $0) != nil }, [false, false, true, false, false, false])
        let third = await AgentConnectRepair.repair(using: connector, fileExists: { $0 == self.helper })
        XCTAssertEqual(third, .init(newKeys: [.codex]))
        XCTAssertEqual(read(".codex/config.toml"), codexSettings(place))
        await AgentConnectRepair.dropReplacedKeys(home: home, before: .distantFuture)
        XCTAssertNil(AgentClientTokens.shared.entry(forToken: old[2]))
        XCTAssertEqual(AgentClientTokens.shared.entry(inSettings: place)?.clientID, always.clientID)
        XCTAssertEqual(AgentBridgeConsent.shared.allowedClients, [always.clientID: always.name])

        // Disconnect ends all of them.
        _ = try await connector.disconnect(.codex)
        XCTAssertFalse(AgentClientTokens.shared.entries.contains { $0.target == "codex" })
        XCTAssertEqual(AgentBridgeConsent.shared.allowedClients, [:])
    }

    /// (Review) A file its agent is writing just now may hold an old key.
    func testNoKeyEndsWhileSettingsCantBeRead() async throws {
        let old = try connectTheOldWay()
        _ = await AgentConnectRepair.repair(using: try connector(), fileExists: { $0 == self.helper })
        try write(".gemini/config/mcp_config.json", "{\"mcpServers\": {")
        await AgentConnectRepair.dropReplacedKeys(home: home, before: .distantFuture)
        XCTAssertNotNil(AgentClientTokens.shared.entry(forToken: old[4]))
        XCTAssertNil(AgentClientTokens.shared.entry(forToken: old[2]), "another agent's still ends")
        try write(".gemini/config/mcp_config.json", "\n")
        await AgentConnectRepair.dropReplacedKeys(home: home, before: .distantFuture)
        XCTAssertNil(AgentClientTokens.shared.entry(forToken: old[4]))
    }

    /// (Review) What the person set in Aere's entry stays, and an entry Aere can't change that way isn't touched.
    func testOnlyTheKeyChangesInAnEntry() async throws {
        let old = try connectTheOldWay()
        let connector = try connector()
        let json = "{ // mine\n  \"mcpServers\": {\"aere\": {\"command\": \"\(helper)\", \"args\": [\"mcp\", \"-x\"], \"disabled\": true,\n"
            + "    \"env\": {\"B\": \"2\", \"AERE_CLIENT_TOKEN\": \"\(old[4])\"}}}\r\n}"
        try write(".gemini/config/mcp_config.json", json)
        let claude = "{\"mcpServers\":{\"aere\":{\"command\":\"\(helper)\",\"args\":[\"mcp\"],\"env\":{\"AERE_CLIENT_TOKEN\":\"\(old[0])\",\"B\":\"2\"}}}}"
        try write(".claude.json", claude)
        let command = AgentConnectSkill.wrapper(helperPath: helper, token: old[3]).replacingOccurrences(of: "AERE_CLIENT", with: "export MINE=1\nAERE_CLIENT")
        try write(".agents/skills/aere/aere", command)

        let outcome = await AgentConnectRepair.repair(using: connector, fileExists: { $0 == self.helper })
        XCTAssertEqual(outcome.newKeys, targets)
        XCTAssertEqual(outcome.problems.count, 1)
        XCTAssertTrue(outcome.problems.first?.hasPrefix("Claude Code key:") == true)
        func place(_ target: AgentConnectTarget, _ via: String) -> String { AgentKeyFile.value(for: connector.keyFile(for: target, via: via)) }
        XCTAssertEqual(read(".gemini/config/mcp_config.json"), json.replacingOccurrences(of: old[4], with: place(.antigravity, "mcp")))
        XCTAssertEqual(read(".agents/skills/aere/aere"), command.replacingOccurrences(of: old[3], with: place(.codex, "cli")))
        XCTAssertEqual(read(".claude.json"), claude)
        XCTAssertNil(read("argv.log"))
        XCTAssertNotNil(AgentClientTokens.shared.entry(forToken: old[0]), "it goes on with the key it has")
    }

    /// (Review) `claude` takes the old entry out before it adds the new one.
    func testClaudeCodeNeverStaysWithoutItsEntry() async throws {
        let old = try connectTheOldWay()
        let connector = try connector()
        let id = AgentClientTokens.clientID(forToken: old[0])
        AgentBridgeConsent.shared.remember(clientID: id, displayName: "Claude Code")
        func isConnected() async -> Bool { await connector.targets().first { $0.target == .claudeCode }?.isConnected == true }
        try write("../failures", "xx")
        var outcome = await AgentConnectRepair.repair(using: connector, fileExists: { $0 == self.helper })
        XCTAssertEqual(outcome.problems.count, 1)
        XCTAssertNotNil(AgentClientTokens.shared.entry(forToken: old[0]))
        var isThere = await isConnected()
        XCTAssertFalse(isThere)

        // One failure is tried again, and the next launch adds what is missing.
        try write("../failures", "")
        outcome = await AgentConnectRepair.repair(using: connector, fileExists: { $0 == self.helper })
        XCTAssertEqual(outcome, .init(newKeys: [.claudeCode]))
        isThere = await isConnected()
        XCTAssertTrue(isThere)
        XCTAssertFalse(AgentConnector.claudeLostItsEntry)
        XCTAssertEqual(AgentBridgeConsent.shared.allowedClients.count, 1, "it still connects without asking")
        XCTAssertNotNil(AgentClientTokens.shared.entry(forToken: old[0]), "nor is one that is open cut off")

        // An entry the person took out themselves stays out.
        try write(".claude.json", "{}")
        outcome = await AgentConnectRepair.repair(using: connector, fileExists: { $0 == self.helper })
        XCTAssertEqual(outcome, .init())

        // One failure is only tried again.
        try write(".claude.json", "{\"mcpServers\":{\"aere\":{\"command\":\"other\"}}}")
        try write("../failures", "x")
        try await connector.apply(try await connector.preview(.claudeCode))
        isThere = await isConnected()
        XCTAssertTrue(isThere)
    }

    /// (Review) A key file that is gone, a link or readable by others, and a key Aere forgot.
    func testALostKeyComesBackAtLaunch() async throws {
        let connector = try connector()
        for target in targets { _ = try await AgentConnectFlow.connect(target, using: connector) }
        let settings = [".claude.json", ".codex/config.toml", ".gemini/config/mcp_config.json", ".agents/skills/aere/aere"]
        let before = settings.map(read)
        let files = targets.flatMap { target in ["mcp", "cli"].map { connector.keyFile(for: target, via: $0) } }
        try FileManager.default.removeItem(at: files[0])
        try FileManager.default.removeItem(at: files[2])
        try FileManager.default.createSymbolicLink(at: files[2], withDestinationURL: home.appendingPathComponent("elsewhere"))
        try FileManager.default.removeItem(at: files[3])
        try Data(AgentClientTokens.newToken().utf8).write(to: files[4])
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: files[4].path)

        let outcome = await AgentConnectRepair.repair(using: connector, fileExists: { $0 == self.helper })
        XCTAssertEqual(outcome, .init(newKeys: targets))
        XCTAssertEqual(settings.map(read), before)
        for file in files {
            XCTAssertNotNil(AgentClientTokens.shared.entry(inSettings: AgentKeyFile.value(for: file)), file.path)
            XCTAssertEqual(try mode(file), 0o600)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: home.appendingPathComponent("elsewhere").path))

        // A home folder that came from another Mac, with another name.
        let there = "/Users/o'before/Library"
        for path in settings {
            let text = try XCTUnwrap(read(path)), here = home.path + "/Library"
            try write(path, text.replacingOccurrences(of: here, with: path.hasSuffix("/aere") ? there.replacingOccurrences(of: "'", with: "'\\''") : there))
        }
        let moved = await AgentConnectRepair.repair(using: connector, fileExists: { $0 == self.helper })
        XCTAssertEqual(moved, .init(newKeys: targets))
        XCTAssertEqual(Array(settings.map(read)[1...]), Array(before[1...]))
        let statuses = await connector.targets()
        for target in targets { XCTAssertEqual(statuses.first { $0.target == target }?.isConnected, true, "\(target)") }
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
