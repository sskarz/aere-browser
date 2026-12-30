@testable import Aere_Browser
import AereAgentKit
import Foundation
import XCTest

/// (Managing things, part 5) Disconnect takes out what Connect put in and not one byte more, and edits nothing it can't read.
/// Everything is in a temporary home with a made-up `claude`; nothing here opens the real home or runs a real agent.
@MainActor
final class AgentDisconnectUnitTests: XCTestCase {
    private let helper = "/Applications/Aere Browser.app/Contents/Helpers/aere"
    private let token = "aere_" + String(repeating: "k", count: 43)
    private var home: URL!

    override func setUp() async throws {
        home = FileManager.default.temporaryDirectory.appendingPathComponent("aere-disconnect-\(UUID().uuidString)/home", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        AgentConnectFlow.disconnected = []
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: home.deletingLastPathComponent())
        AgentConnectFlow.disconnected = []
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

    private func connector(_ environment: AgentConnectEnvironment = .none) -> AgentConnector {
        AgentConnector(home: home, helperPath: helper, environment: environment)
    }

    // MARK: JSON

    private func withoutAere(_ text: String) throws -> String? {
        try AgentConnectJSON.removing(helper: helper, from: AgentConnectJSON.scan(Data(text.utf8))).map { String(decoding: $0.data, as: UTF8.self) }
    }

    /// Connect, then Disconnect: the same bytes as before.
    func testJSONComesBackByteForByte() throws {
        let files = [
            "{\n  \"mcpServers\": {\n    \"a\": { \"command\": \"a\" }\n  }\n}\n",
            "{\n  \"mcpServers\": {\n    \"a\": { \"command\": \"a\" } // mine\n  },\n  \"theme\": \"dark\"\n}\n",
            "{\n\t// top\n\t\"theme\": \"dark\", /* keep */\n\t\"mcpServers\": {\n\t\t// my server\n\t\t\"a\": { \"command\": \"x\", \"args\": [\"a\"] },\n\t},\n}\n",
            "\u{FEFF}{\r\n  \"note\": \"caf\u{E9} \u{1F600}\",\r\n  \"mcpServers\": {}\r\n}\r\n",
            "{ \"mcpServers\": {}, \"last\": [1, 2,] }",
            "{\"mcpServers\":{\"a\":{\"command\":\"a\"}\n}}",
        ]
        for original in files {
            let connected = try AgentConnectJSON.setting(helper: helper, token: token, in: AgentConnectJSON.scan(Data(original.utf8)))
            XCTAssertNotEqual(String(decoding: connected, as: UTF8.self), original)
            let back = try AgentConnectJSON.removing(helper: helper, from: AgentConnectJSON.scan(connected))
            XCTAssertEqual(back.map { String(decoding: $0.data, as: UTF8.self) }, original)
            XCTAssertEqual(back?.token, token)
        }
    }

    /// Wherever the agent itself moved the entry to.
    func testJSONEntryInAnyPlace() throws {
        let ours = "\"aere\": { \"command\": \"\(helper)\", \"args\": [\"mcp\"], \"env\": { \"AERE_CLIENT_TOKEN\": \"\(token)\" } }"
        XCTAssertEqual(try withoutAere("{ \"mcpServers\": { \(ours), \"b\": 1 } }"), "{ \"mcpServers\": { \"b\": 1 } }")
        XCTAssertEqual(try withoutAere("{ \"mcpServers\": { \"a\": 1, \(ours), \"b\": 2 } }"), "{ \"mcpServers\": { \"a\": 1, \"b\": 2 } }")
        XCTAssertEqual(try withoutAere("{ \"mcpServers\": { \"a\": 1, \(ours) } }"), "{ \"mcpServers\": { \"a\": 1 } }")
        XCTAssertEqual(try withoutAere("{ \"mcpServers\": { \(ours) } }"), "{ \"mcpServers\": {} }")
        XCTAssertEqual(try withoutAere("{\n  \"mcpServers\": {\n    \(ours), // about aere\n    // about b\n    \"b\": 1\n  }\n}"),
                       "{\n  \"mcpServers\": {\n    // about aere\n    // about b\n    \"b\": 1\n  }\n}")
        // Named twice (the last one counts): both go, or the old one would come back to life.
        XCTAssertEqual(try withoutAere("{ \"mcpServers\": { \(ours), \"b\": 1, \(ours) } }"), "{ \"mcpServers\": { \"b\": 1 } }")
        XCTAssertNil(try withoutAere("{ \"mcpServers\": { \"b\": 1 } }"), "nothing of Aere's there")
        XCTAssertNil(try withoutAere("{ \"aere\": 1 }"))
        XCTAssertThrowsError(try withoutAere("{ \"mcpServers\": { \"aere\": { \"command\": \"/usr/local/bin/aere\" } } }"), "the person's own")
    }

    // MARK: TOML

    private func tomlWithoutAere(_ text: String) throws -> String? {
        try AgentConnectTOML.removing(helper: helper, from: text)?.text
    }

    func testTOMLRemovesOnlyAeresTables() throws {
        let before = "model = \"gpt\" # mine\nnotify = [\n  \"a\", # one\n  \"[mcp_servers.aere]\",\n]\n"
            + "text = \"\"\"\n[mcp_servers.aere]\ncommand = \"x\"\n\"\"\"\n\n[mcp_servers.other]\ncommand = \"o\"\n"
        let after = "\n# about my profile\n[profiles.fast]\nmodel = \"mini\"\n\n[[things]]\nname = 'a'\n"
        let aere = "[mcp_servers.aere]\ncommand = \"\(helper)\"\n# a note\nargs = [\n  \"mcp\",\n]\n"
        let env = "\n[mcp_servers.aere.env]\nAERE_CLIENT_TOKEN = \"\(token)\"\n"
        let tools = "\n[mcp_servers.aere.tools.navigate]\napproval_mode = \"approve\"\n"
        // (The empty lines between the tables stay: whose they are can't be told.)
        XCTAssertEqual(try tomlWithoutAere(before + "\n" + aere + after), before + "\n" + after)
        XCTAssertEqual(try tomlWithoutAere(before + "\n" + aere + env + tools + after), before + "\n" + "\n" + "\n" + after)
        XCTAssertNil(try tomlWithoutAere(before + after))
        // What Connect added at the end goes; the line endings stay.
        for original in ["model = \"gpt\"\r\n", "[mcp_servers.other]\ncommand = \"o\"\n\n", ""] {
            let connected = try AgentConnectTOML.setting(helper: helper, token: token, in: AgentConnectTOML.Document(original))
            let back = try XCTUnwrap(tomlWithoutAere(connected))
            XCTAssertTrue(back.hasPrefix(original))
            XCTAssertEqual(back.trimmingCharacters(in: .newlines), original.trimmingCharacters(in: .newlines))
        }
    }

    func testTOMLRefusesWhatItCantRead() {
        let aere = "[mcp_servers.aere]\ncommand = \"\(helper)\"\n"
        for broken in ["model = \n" + aere, "model = \"gpt\n" + aere, "just words\n" + aere, "[profiles\n" + aere, aere + aere,
                       "a = \"\"\"\nnever closed\n" + aere, aere + "args = [\"mcp\"\n", "[mcp_servers]\naere = { command = \"\(helper)\" }\n",
                       "[mcp_servers.aere]\ncommand = \"/my/own/aere\"\n", "[mcp_servers.aere.env]\nA = \"1\"\n"] {
            XCTAssertThrowsError(try tomlWithoutAere(broken), broken) { XCTAssertTrue($0 is AgentConnectTOML.Failure, "\($0)") }
        }
    }

    /// (Review) A bracket in a `"""` string opened an array that never closed, so every later table was swallowed: Disconnect
    /// said it was done and left the entry.
    func testTOMLBracketsAndHeadersInStringsHideNothing() throws {
        let aere = "[mcp_servers.aere]\ncommand = \"\(helper)\"\nargs = [\"mcp\"]\n"
        let texts = ["note = \"\"\"\nsee [1\n\"\"\"\n", "note = '''a [ b'''\n", "note = \"\"\"[\"\"\"\n", "list = [ '''\n]\n[x''', \"[\" ] # [\n",
                     "quotes = \"\"\"\"two\"\"\"\"\"\n", "nested = [\n  [1, 2],\n  { a = \"[\", b.c = 1979-05-27 07:32:00 },\n]\n",
                     "\"mcp_servers.aere\" = 1\n", "[a.\"b]c\"]\nd = 1\n"]
        for text in texts {
            XCTAssertEqual(try tomlWithoutAere(text + aere + "[z]\ny = 1\n"), text + "[z]\ny = 1\n", text)
            XCTAssertNil(try tomlWithoutAere(text), text)
        }
        // Only text in a string: not a server.
        XCTAssertNil(try tomlWithoutAere("a = \"\"\"\n\(aere)\"\"\"\n"))
        // The two ways of reading it differ, or a key from elsewhere reaches into the server: refused, never "done".
        for text in ["\"mcp_servers\".aere.command = \"\(helper)\"\n", aere + "note = \"\"\"\ncommand = 1\n\"\"\"\n\"command\" = \"/mine\"\n"] {
            XCTAssertThrowsError(try tomlWithoutAere(text), text)
        }
    }

    // MARK: The files

    /// Codex connected, with a settings file that held `original`.
    private func connected(_ original: Data) async throws -> AgentConnector {
        let file = home.appendingPathComponent(".codex/config.toml")
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try original.write(to: file)
        let connector = connector()
        _ = try await AgentConnectFlow.connect(.codex, using: connector)
        return connector
    }

    private func mode(_ url: URL) throws -> Int {
        try XCTUnwrap((FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? NSNumber)?.intValue) & 0o7777
    }

    func testAByteOrderMarkStays() async throws {
        let mark = Data([0xEF, 0xBB, 0xBF])
        for text in ["[mcp_servers.other]\ncommand = \"o\"\n\n", "model = \"gpt\"\n\n"] {
            let original = mark + Data(text.utf8)
            let connector = try await connected(original)
            let file = home.appendingPathComponent(".codex/config.toml")
            XCTAssertTrue(try Data(contentsOf: file).starts(with: original), "Connect keeps it too")
            let status = await connector.targets().first { $0.target == .codex }
            XCTAssertEqual(status?.isConnected, true)
            _ = try await connector.disconnect(.codex)
            XCTAssertEqual(try Data(contentsOf: file), original)
        }
        // The entry is the first thing after the mark.
        let aere = mark + Data("[mcp_servers.aere]\ncommand = \"\(helper)\"\n[z]\ny = 1\n".utf8)
        XCTAssertEqual(try AgentConnectTOML.removing(helper: helper, from: aere)?.data, mark + Data("[z]\ny = 1\n".utf8))
        XCTAssertThrowsError(try AgentConnectTOML.removing(helper: helper, from: Data([0xFF, 0xFE, 0x5B, 0x00])))
    }

    func testALinkedFileAndItsModeAreKept() async throws {
        let real = home.appendingPathComponent("dotfiles/codex.toml")
        try write("dotfiles/codex.toml", "model = \"gpt\"\n\n")
        try FileManager.default.setAttributes([.posixPermissions: 0o640], ofItemAtPath: real.path)
        let link = home.appendingPathComponent(".codex/config.toml")
        try FileManager.default.createDirectory(at: link.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: "../dotfiles/codex.toml")
        let connector = connector()
        _ = try await AgentConnectFlow.connect(.codex, using: connector)
        XCTAssertTrue(read("dotfiles/codex.toml")?.contains("mcp_servers.aere") == true)
        _ = try await connector.disconnect(.codex)
        XCTAssertEqual(read("dotfiles/codex.toml"), "model = \"gpt\"\n\n")
        XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: link.path), "../dotfiles/codex.toml")
        XCTAssertEqual(try mode(real), 0o640)
    }

    /// The copy Connect made stays (it is from before Aere), without any key; one Disconnect had to make goes again.
    func testBackupsKeepNoKeyAndNoneIsLeftBehind() async throws {
        let backup = home.appendingPathComponent(".codex/config.toml.aere-backup")
        let connector = try await connected(Data("model = \"gpt\"\n".utf8))
        XCTAssertEqual(read(".codex/config.toml.aere-backup"), "model = \"gpt\"\n")
        // An entry from before keys had files of their own.
        let key = token
        try write(".codex/config.toml", "[mcp_servers.aere]\ncommand = \"\(helper)\"\nargs = [\"mcp\"]\nenv = { AERE_CLIENT_TOKEN = \"\(key)\" }\n")
        try Data("old = \"\(key)\"\n".utf8).write(to: backup)
        _ = try await connector.disconnect(.codex)
        XCTAssertEqual(read(".codex/config.toml.aere-backup"), "old = \"\(AgentConnector.replacedKeyPlaceholder)\"\n")

        try FileManager.default.removeItem(at: backup)
        try write(".codex/config.toml", "[mcp_servers.aere]\ncommand = \"\(helper)\"\n")
        _ = try await connector.disconnect(.codex)
        XCTAssertEqual(read(".codex/config.toml"), "")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: backup.deletingLastPathComponent().path), ["config.toml"])
    }

    /// The agent saves its settings while Aere edits them: what it wrote stays, and the person is told.
    func testAWriteDuringTheEditIsNeverLost() async throws {
        let connector = try await connected(Data("model = \"gpt\"\n".utf8))
        try FileManager.default.removeItem(at: home.appendingPathComponent(".codex/config.toml.aere-backup"))
        let theirs = try XCTUnwrap(read(".codex/config.toml")) + "[profiles.new]\nmodel = \"mini\"\n"
        AgentConnectFiles.beforeReplaceForTests = { try? Data(theirs.utf8).write(to: $0) }
        defer { AgentConnectFiles.beforeReplaceForTests = nil }
        do {
            _ = try await AgentConnectFlow.disconnect(.codex, using: connector)
            XCTFail("wrote over the agent's change")
        } catch { XCTAssertTrue(AgentConnectFlow.describe(error).contains("changed just now"), AgentConnectFlow.describe(error)) }
        XCTAssertEqual(read(".codex/config.toml"), theirs)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: home.appendingPathComponent(".codex").path), ["config.toml"])
        XCTAssertEqual(AgentConnectFlow.disconnected, [])
        AgentConnectFiles.beforeReplaceForTests = nil
        _ = try await AgentConnectFlow.disconnect(.codex, using: connector)
        XCTAssertEqual(read(".codex/config.toml"), "model = \"gpt\"\n\n[profiles.new]\nmodel = \"mini\"\n")
    }

    /// `claude` failed, or never came back, but the entry is gone: that is a Disconnect. Still there: it says so.
    func testClaudeCodesAnswerIsTakenFromItsFile() async throws {
        let ours = "{\"mcpServers\":{\"aere\":{\"command\":\"\(helper)\"}}}"
        let home = try XCTUnwrap(home)
        func connector(_ run: @escaping @Sendable (URL) throws -> Int32) -> AgentConnector {
            self.connector(AgentConnectEnvironment(claudeExecutable: { _ in URL(fileURLWithPath: "/nonexistent/claude") },
                                                   claudeRunner: { _, _, home in AgentClaudeRunResult(status: try run(home), output: "oops") }))
        }
        @Sendable func put(_ text: String, _ home: URL) throws { try Data(text.utf8).write(to: home.appendingPathComponent(".claude.json")) }
        let late = AgentError(code: .timeout, message: "It didn't finish.")

        for gone in [connector({ try put("{}", $0); throw late }), connector({ try put("{}", $0); return 1 })] {
            try put(ours, home)
            ProjectSkill.install(for: .claude, home: home)
            let problem = try await AgentConnectFlow.disconnect(.claudeCode, using: gone)
            XCTAssertNil(problem)
            XCTAssertEqual(AgentConnectFlow.disconnected, [.claudeCode])
            XCTAssertNil(read(".claude/skills/aere-projects/SKILL.md"), "the cleanup goes on")
            AgentConnectFlow.disconnected = []
        }
        for (broken, word) in [(connector({ _ in throw late }), "still have Aere's entry"), (connector({ _ in 1 }), "still have Aere's entry"),
                               (connector({ _ in 0 }), "still have Aere's entry"), (connector({ try put("{", $0); return 0 }), "doesn't know")] {
            try put(ours, home)
            do {
                _ = try await AgentConnectFlow.disconnect(.claudeCode, using: broken)
                XCTFail(word)
            } catch {
                let said = AgentConnectFlow.describe(error)
                XCTAssertTrue(said.contains(word), said)
                XCTAssertFalse(said.contains("Nothing was changed"), said)
            }
            XCTAssertEqual(AgentConnectFlow.disconnected, [])
        }
    }

    // MARK: The whole thing

    func testDisconnectingCodexTakesItsEntrySkillsAndKeys() async throws {
        let original = "model = \"gpt\"\n\n[mcp_servers.other]\ncommand = \"o\"\n"
        try write(".codex/config.toml", original)
        try write(".agents/skills/mine/SKILL.md", "---\nname: mine\n---\n")
        let connector = connector()
        _ = try await AgentConnectFlow.connect(.codex, using: connector)
        ProjectSkill.install(for: .codex, home: home)
        ArtifactSkill.file.install(for: .codex, home: home)
        ChatMemorySkill.file.install(for: .codex, home: home)
        try write(".agents/skills/aere-artifacts/notes.txt", "the person's own")
        XCTAssertEqual(AgentClientTokens.shared.entries.count { $0.target == "codex" }, 2)
        let place = try XCTUnwrap(AgentConnectTOML.entry(in: AgentConnectTOML.Document(XCTUnwrap(read(".codex/config.toml"))))?.token)
        let key = try XCTUnwrap(AgentKeyFile.key(from: place))
        XCTAssertNotNil(AgentClientTokens.shared.entry(forToken: key))

        let problem = try await AgentConnectFlow.disconnect(.codex, using: connector)
        XCTAssertNil(problem)
        XCTAssertEqual(read(".codex/config.toml"), original + "\n")
        XCTAssertNil(AgentClientTokens.shared.entry(forToken: key), "its keys stop working")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: connector.keyFile(for: .codex, via: "mcp").deletingLastPathComponent().path), [],
                       "and are deleted")
        XCTAssertFalse(AgentClientTokens.shared.entries.contains { $0.target == "codex" })
        let skills = home.appendingPathComponent(".agents/skills")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: skills.path).sorted(), ["aere-artifacts", "mine"])
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: skills.appendingPathComponent("aere-artifacts").path), ["notes.txt"])
        let status = await connector.targets().first { $0.target == .codex }
        XCTAssertEqual(status?.isConnected, false)

        // "Connect agents automatically" leaves it alone, until it is connected by a press.
        XCTAssertEqual(AgentConnectFlow.disconnected, [.codex])
        _ = try await AgentConnectFlow.connect(.codex, using: connector)
        XCTAssertEqual(AgentConnectFlow.disconnected, [])
        // Twice does no harm.
        _ = try await AgentConnectFlow.disconnect(.codex, using: connector)
        let again = try await AgentConnectFlow.disconnect(.codex, using: connector)
        XCTAssertNil(again)
    }

    func testAFileAereCantReadStaysAsItIsAndTheAgentStaysConnected() async throws {
        try write(".gemini/config/mcp_config.json", "{ \"mcpServers\": {} }")
        let connector = connector()
        _ = try await AgentConnectFlow.connect(.antigravity, using: connector)
        let broken = try XCTUnwrap(read(".gemini/config/mcp_config.json")) + "}"
        try write(".gemini/config/mcp_config.json", broken)
        do {
            _ = try await AgentConnectFlow.disconnect(.antigravity, using: connector)
            XCTFail("edited a file it can't read")
        } catch {
            let said = AgentConnectFlow.describe(error)
            XCTAssertTrue(said.contains("Nothing was changed."), said)
        }
        XCTAssertEqual(read(".gemini/config/mcp_config.json"), broken)
        XCTAssertNotNil(read(".gemini/skills/aere/SKILL.md"))
        XCTAssertFalse(AgentClientTokens.shared.entries.isEmpty)
        XCTAssertEqual(AgentConnectFlow.disconnected, [])
    }

    func testClaudeCodeRemovesItsOwnEntry() async throws {
        let script = home.deletingLastPathComponent().appendingPathComponent("claude")
        let body = "#!/bin/sh\necho \"$@\" >> \"$HOME/argv.log\"\ncase \"$2\" in\n"
            + "  add) printf '{\"mcpServers\":{\"aere\":{\"command\":\"%s\",\"args\":[\"mcp\"],\"env\":{\"AERE_CLIENT_TOKEN\":\"%s\"}}}}' \"$9\" \"${7#AERE_CLIENT_TOKEN=}\" > \"$HOME/.claude.json\" ;;\n"
            + "  remove) printf '{\"mcpServers\":{}}' > \"$HOME/.claude.json\" ;;\nesac\n"
        try Data(body.utf8).write(to: script)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        let connector = connector(AgentConnectEnvironment(claudeExecutable: { _ in script }, claudeRunner: AgentConnectEnvironment.live.claudeRunner))
        _ = try await AgentConnectFlow.connect(.claudeCode, using: connector)
        XCTAssertNotNil(read(".claude/skills/aere/aere"))
        _ = try await AgentConnectFlow.disconnect(.claudeCode, using: connector)
        XCTAssertEqual(read("argv.log")?.split(separator: "\n").last, "mcp remove --scope user aere")
        XCTAssertNil(read(".claude/skills/aere/aere"))

        // The person's own `aere` server: Claude Code is never asked to remove it.
        try write(".claude.json", "{\"mcpServers\":{\"aere\":{\"command\":\"/my/own/aere\"}}}")
        let asked = read("argv.log")
        do {
            _ = try await connector.disconnect(.claudeCode)
            XCTFail("removed someone else's server")
        } catch {}
        XCTAssertEqual(read("argv.log"), asked)
        // Without `claude` nothing changes, and the person is told what to run.
        try write(".claude.json", "{\"mcpServers\":{\"aere\":{\"command\":\"\(helper)\"}}}")
        do {
            _ = try await self.connector().disconnect(.claudeCode)
            XCTFail("nothing could have removed it")
        } catch { XCTAssertTrue(AgentConnectFlow.describe(error).contains("claude mcp remove --scope user aere")) }
        XCTAssertNotNil(read(".claude.json"))
    }

    // MARK: Skills

    /// Disconnect deletes only a skill that says what Aere wrote. Changed a skill's text? Add the hash below to
    /// `AgentSkillVersions.shipped`, and keep the old ones.
    func testEverySkillTextAereWritesIsKnown() {
        for (skill, text) in [("aere", AgentConnectSkill.text(commandPath: "/Users/some one/.agents/skills/aere/aere")),
                              ("aere", AgentConnectSkill.text(commandPath: "/Users/someone/.claude/skills/aere/aere")),
                              (ProjectSkill.folderName, ProjectSkill.text), (ArtifactSkill.folderName, ArtifactSkill.text),
                              ("aere-artifacts/designs.md", ArtifactSkill.designs), (ChatMemorySkill.folderName, ChatMemorySkill.text), (OtherMacsSkill.folderName, OtherMacsSkill.text)] {
            XCTAssertTrue(AgentSkillVersions.isShipped(text, skill: skill), "\(skill): add \(AgentSkillVersions.hash(text, skill: skill))")
            XCTAssertFalse(AgentSkillVersions.isShipped(text + "\nMy own note.", skill: skill))
        }
        let command = AgentConnectSkill.wrapper(helperPath: "/Users/o'brien/Applications/Aere Browser.app/Contents/Helpers/aere", token: token)
        XCTAssertTrue(AgentSkillVersions.isShippedCommand(command), "one from before 2026-12-24, with its key")
        XCTAssertEqual(AgentConnectSkill.token(inWrapper: command), token)
        let place = "file:/Users/o'brien/Library/Application Support/Aere Browser/Agents/keys/codex-cli"
        let current = AgentConnectSkill.wrapper(helperPath: "/Applications/Aere Browser.app/Contents/Helpers/aere", token: place)
        XCTAssertTrue(AgentSkillVersions.isShippedCommand(current))
        XCTAssertEqual(AgentConnectSkill.token(inWrapper: current), place)
        XCTAssertFalse(AgentSkillVersions.isShippedCommand(command + "echo mine\n"))
        XCTAssertFalse(AgentSkillVersions.isShippedCommand("#!/bin/sh\n"))
    }

    func testAnEditedSkillGoesToTheTrashAndIsSaid() async throws {
        let realTrash = AgentConnectRemoval.trash
        let bin = home.deletingLastPathComponent().appendingPathComponent("bin", isDirectory: true)
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        AgentConnectRemoval.trash = { try FileManager.default.moveItem(at: $0, to: bin.appendingPathComponent($0.lastPathComponent)) }
        defer { AgentConnectRemoval.trash = realTrash }
        let connector = try await connected(Data())
        ProjectSkill.install(for: .codex, home: home)
        let mine = try XCTUnwrap(read(".agents/skills/aere-projects/SKILL.md")) + "\nAlways answer in Nepali.\n"
        try write(".agents/skills/aere-projects/SKILL.md", mine)
        let note = try await connector.disconnect(.codex)
        XCTAssertEqual(note, "The skill aere-projects was changed after Aere wrote it, so it is in the Trash.")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: bin.path), ["SKILL.md"], "the others are as Aere wrote them")
        XCTAssertEqual(try String(contentsOf: bin.appendingPathComponent("SKILL.md"), encoding: .utf8), mine)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: home.appendingPathComponent(".agents/skills").path), [])
    }

    /// A chat's tools work without the skills, so an agent the person disconnected doesn't get them back.
    func testAChatPutsNoSkillsBackIntoADisconnectedAgent() async throws {
        let before = ProjectSkill.homeOverride
        ProjectSkill.homeOverride = home
        defer { ProjectSkill.homeOverride = before }
        AgentConnectFlow.disconnected = [.codex]
        XCTAssertNil(AgentConnectFlow.addChatSkills(for: .codex, inProject: true))
        await AgentConnectFlow.addChatSkills(for: .claude, inProject: false)?.value
        await AgentConnectFlow.addChatSkills(for: .opencode, inProject: true)?.value
        XCTAssertNil(read(".agents/skills/aere-projects/SKILL.md"))
        XCTAssertNotNil(read(".claude/skills/aere-artifacts/SKILL.md"))
        XCTAssertNil(read(".claude/skills/aere-projects/SKILL.md"))
        XCTAssertNotNil(read(".claude/skills/aere-memory/SKILL.md"), "memory across chats is on")
        XCTAssertNil(read(".config/opencode/skills/aere-memory/SKILL.md"), "a project's chats have the projects skill")
        XCTAssertNotNil(read(".config/opencode/skills/aere-projects/SKILL.md"), "Aere can't connect or disconnect it")
        AgentConnectFlow.disconnected = []
        await AgentConnectFlow.addChatSkills(for: .codex, inProject: true)?.value
        XCTAssertNotNil(read(".agents/skills/aere-projects/SKILL.md"))
    }

    // MARK: Half connected

    private func status(_ connector: AgentConnector, _ target: AgentConnectTarget = .codex) async throws -> AgentConnectTargetStatus {
        let all = await connector.targets()
        return try XCTUnwrap(all.first { $0.target == target })
    }

    func testWhatIsLeftAfterTheEntryWasDeletedByHandCanBeRemoved() async throws {
        let connector = try await connected(Data("model = \"gpt\"\n".utf8))
        var now = try await status(connector)
        XCTAssertFalse(now.hasLeftovers, "connected: that is Disconnect")
        try write(".codex/config.toml", "model = \"gpt\"\n")
        now = try await status(connector)
        XCTAssertFalse(now.isConnected)
        XCTAssertTrue(now.hasLeftovers)
        _ = try await AgentConnectFlow.disconnect(.codex, using: connector)
        now = try await status(connector)
        XCTAssertFalse(now.hasLeftovers)
        XCTAssertNil(read(".agents/skills/aere/aere"))
        XCTAssertFalse(AgentClientTokens.shared.entries.contains { $0.target == "codex" })
        XCTAssertEqual(read(".codex/config.toml"), "model = \"gpt\"\n")

        // The person put a server of their own in its place: it stays, Aere's skill goes.
        _ = try await AgentConnectFlow.connect(.codex, using: connector)
        let own = "[mcp_servers.aere]\ncommand = \"/my/own/aere\"\n"
        try write(".codex/config.toml", own)
        now = try await status(connector)
        XCTAssertTrue(now.hasLeftovers)
        _ = try await AgentConnectFlow.disconnect(.codex, using: connector)
        XCTAssertEqual(read(".codex/config.toml"), own)
        XCTAssertNil(read(".agents/skills/aere/aere"))
        now = try await status(connector)
        XCTAssertFalse(now.hasLeftovers)
    }

    /// (Review) The person's own entry is a server at an address (no command): what is left of Aere's goes all the same.
    func testAnEntryWithoutACommandIsThePersonsOwn() async throws {
        let address = "https://example.test/mcp"
        for own in ["[mcp_servers.aere]\nurl = \"\(address)\"\n", "[mcp_servers]\naere = { url = \"\(address)\" }\n"] {
            let connector = try await connected(Data("model = \"gpt\"\n".utf8))
            try write(".codex/config.toml", own)
            var now = try await status(connector)
            XCTAssertTrue(now.hasLeftovers)
            _ = try await AgentConnectFlow.disconnect(.codex, using: connector)
            XCTAssertEqual(read(".codex/config.toml"), own)
            XCTAssertNil(read(".agents/skills/aere/aere"))
            XCTAssertFalse(AgentClientTokens.shared.entries.contains { $0.target == "codex" })
            now = try await status(connector)
            XCTAssertFalse(now.hasLeftovers, "it can be finished")
        }
        // The same in a JSON file; one Aere can't read is still refused.
        let connector = connector()
        let own = "{ \"mcpServers\": { \"aere\": { \"serverUrl\": \"\(address)\" } } }\n"
        try write(".gemini/config/mcp_config.json", own)
        _ = try await connector.installSkill(for: .antigravity)
        _ = try await AgentConnectFlow.disconnect(.antigravity, using: connector)
        XCTAssertEqual(read(".gemini/config/mcp_config.json"), own)
        XCTAssertNil(read(".gemini/skills/aere/aere"))
        try write(".gemini/config/mcp_config.json", "{ \"mcpServers\": ")
        AgentConnectFlow.disconnected = []
        _ = try await connector.installSkill(for: .antigravity)
        do {
            _ = try await AgentConnectFlow.disconnect(.antigravity, using: connector)
            XCTFail("edited a file it can't read")
        } catch {}
        XCTAssertNotNil(read(".gemini/skills/aere/aere"))
    }

    // MARK: While something else works on the agent

    /// Connect pressed in another window while a Disconnect runs: it waits, then connects for real.
    func testAConnectWaitsForTheDisconnectThatRuns() async throws {
        for fails in [false, true] {
            AgentConnectFlow.disconnected = []
            let connector = SlowConnector()
            let (started, start) = AsyncStream<Void>.makeStream(), (gate, open) = AsyncStream<Void>.makeStream()
            connector.duringDisconnect = {
                start.finish()
                for await _ in gate {}
                if fails { throw AgentError(code: .invalidArguments, message: "No.") }
            }
            let disconnect = Task { try? await AgentConnectFlow.disconnect(.codex, using: connector) }
            for await _ in started {}
            let connect = Task { try await AgentConnectFlow.connect(.codex, using: connector) }
            for _ in 0..<50 { await Task.yield() }
            XCTAssertEqual(connector.steps, ["disconnect"], "nothing is read or written while the entry is taken out")
            open.finish()
            _ = await disconnect.value
            let problem = try await connect.value
            XCTAssertNil(problem)
            XCTAssertEqual(connector.steps, ["disconnect", "disconnect ended", "preview", "apply", "skill"])
            XCTAssertEqual(AgentConnectFlow.disconnected, [], "the last press counts")
        }
    }

    func testADisconnectIsNotedBeforeTheFilesAndTakenBackWhenItFails() async throws {
        let connector = SlowConnector()
        var problem: Error?
        for fails in [false, true] {
            AgentConnectFlow.disconnected = []
            connector.onDisconnect = {
                XCTAssertEqual(AgentConnectFlow.disconnected, [.codex], "known while the file is being edited")
                if fails { throw AgentError(code: .invalidArguments, message: "No.") }
            }
            do { _ = try await AgentConnectFlow.disconnect(.codex, using: connector) } catch { problem = error }
            XCTAssertEqual(AgentConnectFlow.disconnected, fails ? [] : [.codex])
        }
        XCTAssertNotNil(problem)

        // Disconnected while an automatic connect looks at the file: it writes nothing.
        AgentConnectFlow.disconnected = []
        connector.onPreview = { AgentConnectFlow.disconnected = [.codex] }
        do {
            _ = try await AgentConnectFlow.connect(.codex, using: connector, automatically: true)
            XCTFail("connected what was just disconnected")
        } catch {}
        XCTAssertEqual(connector.writes, 0)
        XCTAssertEqual(AgentConnectFlow.disconnected, [.codex])
    }

    func testRepairAndSkillsLeaveADisconnectedAgentAlone() async throws {
        // Aere's old helper is gone: the launch repair would point the entry at this one.
        let stale = "[mcp_servers.aere]\ncommand = \"/Applications/Old.app/Contents/Helpers/aere\"\n"
        try write(".codex/config.toml", stale)
        let connector = connector()
        AgentConnectFlow.disconnected = [.codex]
        var outcome = await AgentConnectRepair.repair(using: connector, fileExists: { _ in false })
        XCTAssertEqual(outcome, .init())
        XCTAssertEqual(read(".codex/config.toml"), stale)
        do {
            _ = try await connector.installSkill(for: .codex)
            XCTFail("put the skill back")
        } catch { XCTAssertTrue(AgentConnectFlow.describe(error).contains("was disconnected")) }
        XCTAssertNil(read(".agents/skills/aere/SKILL.md"))
        AgentConnectFlow.disconnected = []
        outcome = await AgentConnectRepair.repair(using: connector, fileExists: { _ in false })
        XCTAssertEqual(outcome.repaired, [.codex])
    }

    func testConnectingAutomaticallySkipsWhatWasDisconnected() {
        let wasAutomatic = AgentConnectFlow.autoConnect
        AgentConnectFlow.resetForTests()
        AgentConnectFlow.autoConnect = true
        defer {
            AgentConnectFlow.autoConnect = wasAutomatic
            AgentConnectFlow.resetForTests()
        }
        let found: [AgentConnectTarget: AgentConnectTargetStatus] = [.codex: .init(target: .codex, isInstalled: true, isConnected: false)]
        XCTAssertEqual(AgentConnectFlow.nextToConnect(found) { _ in true }, .codex)
        XCTAssertNil(AgentConnectFlow.nextToConnect(found) { _ in false })
        AgentConnectFlow.disconnected = [.codex]
        XCTAssertNil(AgentConnectFlow.nextToConnect(found) { _ in true })
        AgentConnectFlow.disconnected = []
        AgentConnectFlow.autoConnect = false
        XCTAssertNil(AgentConnectFlow.nextToConnect(found) { _ in true })
    }

    /// `~/.gemini/skills/aere` may hold another agent's key: that one's skill stays.
    func testAnotherAgentsSkillInASharedFolderStays() async throws {
        let connector = connector()
        _ = try await connector.installSkill(for: .geminiCLI)
        _ = try await connector.disconnect(.antigravity)
        XCTAssertNotNil(read(".gemini/skills/aere/aere"))
        _ = try await connector.disconnect(.geminiCLI)
        XCTAssertNil(read(".gemini/skills/aere/aere"))
    }
}

/// A connector that does nothing but tell when it is asked, and takes as long as the test says.
@MainActor
private final class SlowConnector: AgentConnecting {
    var onPreview: () -> Void = {}
    var onDisconnect: () throws -> Void = {}
    var duringDisconnect: () async throws -> Void = {}
    private(set) var writes = 0
    private(set) var steps: [String] = []

    func targets() async -> [AgentConnectTargetStatus] { [] }
    func preview(_ target: AgentConnectTarget) async throws -> AgentConnectPreview {
        steps.append("preview")
        onPreview()
        return AgentConnectPreview(target: target, filePath: nil, command: nil, changeText: "", isAlreadyConnected: false)
    }
    func apply(_ preview: AgentConnectPreview) async throws { writes += 1; steps.append("apply") }
    func installSkill(for target: AgentConnectTarget) async throws -> String { writes += 1; steps.append("skill"); return "" }
    func hasSkill(for target: AgentConnectTarget) async -> Bool { false }
    func disconnect(_ target: AgentConnectTarget) async throws -> String? {
        steps.append("disconnect")
        defer { steps.append("disconnect ended") }
        try onDisconnect()
        try await duringDisconnect()
        return nil
    }
}
