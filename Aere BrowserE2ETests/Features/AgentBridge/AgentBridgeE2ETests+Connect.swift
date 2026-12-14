@testable import Aere_Browser
import Darwin
import Foundation
import XCTest

/// (M18 Phase 3, connect-setup) One-click setup: config writers round-tripped on fixture files in a temp HOME. Every
/// test uses its own folder under the temp directory; nothing here opens the real home or runs a real agent CLI.
extension AgentBridgeE2ETests {
    // MARK: Helpers

    private static let connectHelper = "/tmp/Aere Browser Dev.app/Contents/Helpers/aere"

    private func connectTempHome() throws -> URL {
        let root = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("aere-bridge-connect-\(UUID().uuidString)", isDirectory: true)
        let home = root.appendingPathComponent("home", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return home
    }

    private func connectConnector(_ home: URL, helper: String = connectHelper,
                                  environment: AgentConnectEnvironment = .none) -> AgentConnector {
        AgentConnector(home: home, helperPath: helper, environment: environment)
    }

    @discardableResult
    private func connectWrite(_ home: URL, _ relative: String, _ content: String) throws -> URL {
        let url = home.appendingPathComponent(relative)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(content.utf8).write(to: url)
        return url
    }

    private func connectRead(_ home: URL, _ relative: String) throws -> String {
        String(decoding: try Data(contentsOf: home.appendingPathComponent(relative)), as: UTF8.self)
    }

    /// (#1660) The text with every Connect key replaced by `KEY` (keys are random).
    func connectMasked(_ text: String) -> String {
        text.replacingOccurrences(of: "aere_[A-Za-z0-9_-]{20,100}", with: "KEY", options: .regularExpression)
    }

    /// The Connect keys in a text.
    func connectKeys(_ text: String) -> [String] {
        let regex = try! NSRegularExpression(pattern: "aere_[A-Za-z0-9_-]{20,100}")
        return regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap {
            Range($0.range, in: text).map { String(text[$0]) }
        }
    }

    private func connectPermissions(_ url: URL) throws -> Int {
        ((try FileManager.default.attributesOfItem(atPath: url.path))[.posixPermissions] as? NSNumber)?.intValue ?? -1
    }

    private func connectModified(_ url: URL) throws -> Date {
        (try FileManager.default.attributesOfItem(atPath: url.path))[.modificationDate] as? Date ?? .distantPast
    }

    /// The `aere` entry of a JSON(C) file, parsed by Aere's tolerant scanner and then Foundation.
    private func connectEntry(_ text: String) throws -> (command: String?, args: [String]?) {
        let scan = try AgentConnectJSON.scan(Data(text.utf8))
        let root = try AgentConnectJSON.parse(scan)
        _ = root
        // The last duplicate wins, as in every other JSON parser (Foundation keeps the first).
        let found = try AgentConnectJSON.existingEntry(in: scan)
        return (found?.command, found?.args)
    }

    private func connectExpectError(_ code: AgentError.Code, file: StaticString = #filePath, line: UInt = #line,
                                    _ body: () async throws -> Void) async {
        do {
            try await body()
            XCTFail("expected AgentError(\(code))", file: file, line: line)
        } catch let error as AgentError {
            XCTAssertEqual(error.code, code, "\(error)", file: file, line: line)
        } catch {
            XCTFail("unexpected error \(error)", file: file, line: line)
        }
    }

    private func connectApply(_ connector: AgentConnector, _ target: AgentConnectTarget) async throws -> AgentConnectPreview {
        let preview = try await connector.preview(target)
        try await connector.apply(preview)
        return preview
    }

    // MARK: JSON(C)

    /// Comments, a trailing comma, another server and tabs survive; the new member uses the file's indentation.
    func testConnectJSONKeepsCommentsTabsAndOtherServers() async throws {
        let home = try connectTempHome()
        let original = "{\n\t// Gemini settings\n\t\"theme\": \"dark\", /* keep */\n\t\"mcpServers\": {\n\t\t// my server\n"
            + "\t\t\"other\": { \"command\": \"x\", \"args\": [\"a\"] },\n\t},\n}\n"
        try connectWrite(home, ".gemini/settings.json", original)
        let connector = connectConnector(home)
        let preview = try await connectApply(connector, .geminiCLI)
        XCTAssertFalse(preview.isAlreadyConnected)
        XCTAssertEqual(preview.filePath, home.appendingPathComponent(".gemini/settings.json").path)
        XCTAssertTrue(preview.changeText.contains("+ \"aere\""), preview.changeText)
        let result = try connectRead(home, ".gemini/settings.json")
        for kept in ["// Gemini settings", "/* keep */", "// my server", "\"other\": { \"command\": \"x\", \"args\": [\"a\"] },"] {
            XCTAssertTrue(result.contains(kept), "lost \(kept):\n\(result)")
        }
        XCTAssertTrue(result.contains("\n\t\t\"aere\": {\n\t\t\t\"command\""), "tab indentation:\n\(result)")
        XCTAssertTrue(result.hasSuffix("\t},\n}\n"), "closing structure and trailing commas kept:\n\(result)")
        let entry = try connectEntry(result)
        XCTAssertEqual(entry.command, Self.connectHelper)
        XCTAssertEqual(entry.args, ["mcp"])
    }

    /// No trailing comma: the previous member gets one, a comment after it stays with it.
    func testConnectJSONAddsCommaAfterLastMemberWithComment() async throws {
        let home = try connectTempHome()
        try connectWrite(home, ".gemini/settings.json",
                         "{\n    \"mcpServers\": {\n        \"a\": { \"command\": \"a\" } // the a server\n    }\n}\n")
        _ = try await connectApply(connectConnector(home), .geminiCLI)
        let result = try connectRead(home, ".gemini/settings.json")
        XCTAssertTrue(result.contains("\"a\": { \"command\": \"a\" }, // the a server\n"), result)
        XCTAssertTrue(result.contains("        \"aere\": {\n            \"command\""), "four-space indentation:\n\(result)")
        XCTAssertEqual(try connectEntry(result).command, Self.connectHelper)
    }

    func testConnectJSONKeepsCRLFBOMAndUnicode() async throws {
        let home = try connectTempHome()
        let original = "\u{FEFF}{\r\n  \"note\": \"caf\u{E9} \u{1F600}\",\r\n  \"mcpServers\": {}\r\n}\r\n"
        try connectWrite(home, ".gemini/settings.json", original)
        _ = try await connectApply(connectConnector(home), .geminiCLI)
        let data = try Data(contentsOf: home.appendingPathComponent(".gemini/settings.json"))
        XCTAssertEqual(Array(data.prefix(3)), [0xEF, 0xBB, 0xBF], "BOM kept")
        let result = String(decoding: data, as: UTF8.self)
        XCTAssertTrue(result.contains("caf\u{E9} \u{1F600}"))
        XCTAssertFalse(result.replacingOccurrences(of: "\r\n", with: "").contains("\n"), "every line ending stays CRLF")
        XCTAssertEqual(try connectEntry(result).args, ["mcp"])
    }

    /// An existing `aere` with another command is replaced; its neighbours and the duplicate rule hold.
    func testConnectJSONReplacesExistingEntryAndLastDuplicate() async throws {
        let home = try connectTempHome()
        let original = "{\n  \"mcpServers\": {\n    \"aere\": { \"command\": \"old-one\" },\n    \"keep\": { \"command\": \"k\" },\n"
            + "    \"aere\": { \"command\": \"/old/aere\", \"args\": [\"serve\"] }\n  }\n}\n"
        try connectWrite(home, ".gemini/config/mcp_config.json", original)
        let connector = connectConnector(home)
        let preview = try await connector.preview(.antigravity)
        XCTAssertTrue(preview.changeText.contains("2 \"aere\" entries"), preview.changeText)
        XCTAssertTrue(preview.changeText.contains("- \"aere\": { \"command\": \"/old/aere\", \"args\": [\"serve\"] }"), preview.changeText)
        try await connector.apply(preview)
        let result = try connectRead(home, ".gemini/config/mcp_config.json")
        XCTAssertTrue(result.contains("\"aere\": { \"command\": \"old-one\" },"), "the first duplicate is untouched")
        XCTAssertTrue(result.contains("\"keep\": { \"command\": \"k\" },"))
        XCTAssertFalse(result.contains("/old/aere"))
        XCTAssertEqual(try connectEntry(result).command, Self.connectHelper)
    }

    /// Already connected: the preview says so and apply leaves bytes and modification time alone.
    func testConnectAlreadyConnectedIsANoOp() async throws {
        let home = try connectTempHome()
        let connector = connectConnector(home)
        _ = try await connectApply(connector, .geminiCLI)
        let file = home.appendingPathComponent(".gemini/settings.json")
        let past = Date(timeIntervalSince1970: 1_700_000_000)
        try FileManager.default.setAttributes([.modificationDate: past], ofItemAtPath: file.path)
        let before = try Data(contentsOf: file)
        let preview = try await connector.preview(.geminiCLI)
        XCTAssertTrue(preview.isAlreadyConnected)
        try await connector.apply(preview)
        XCTAssertEqual(try Data(contentsOf: file), before)
        XCTAssertEqual(try connectModified(file), past)
        // Same for TOML.
        _ = try await connectApply(connector, .codex)
        let toml = home.appendingPathComponent(".codex/config.toml")
        try FileManager.default.setAttributes([.modificationDate: past], ofItemAtPath: toml.path)
        let tomlPreview = try await connector.preview(.codex)
        XCTAssertTrue(tomlPreview.isAlreadyConnected)
        try await connector.apply(tomlPreview)
        XCTAssertEqual(try connectModified(toml), past)
    }

    /// Text Aere can't scan safely is refused with a sentence and never written.
    func testConnectRefusesFilesItCannotEditSafely() async throws {
        let home = try connectTempHome()
        let cases: [(String, String)] = [
            ("{ \"mcpServers\": { \"a\": ", "unterminated"),
            ("[1, 2, 3]\n", "root array"),
            ("{ \"mcpServers\": [] }\n", "servers not an object"),
            ("{ \"mcpServers\": \"nope\" }\n", "servers a string"),
            ("{ \"a\": 1 } trailing\n", "text after"),
            ("", "empty file"),
        ]
        let connector = connectConnector(home)
        for (text, name) in cases {
            let url = try connectWrite(home, ".gemini/settings.json", text)
            await connectExpectError(.invalidArguments) { _ = try await connector.preview(.geminiCLI) }
            await connectExpectError(.invalidArguments) { try await connector.apply(AgentConnectPreview(
                target: .geminiCLI, filePath: url.path, command: nil, changeText: "", isAlreadyConnected: false)) }
            XCTAssertEqual(try connectRead(home, ".gemini/settings.json"), text, "untouched: \(name)")
            XCTAssertFalse(FileManager.default.fileExists(atPath: url.path + ".aere-backup"), name)
        }
        let error = try await { () async throws -> AgentError? in
            do { _ = try await connector.preview(.geminiCLI); return nil } catch let error as AgentError { return error }
        }()
        XCTAssertTrue(error?.message.contains("settings.json") ?? false, "the sentence names the file")
    }

    /// A missing file and folder are created, 0700 folders / 0600 file.
    func testConnectCreatesMissingFileAndFolders() async throws {
        let home = try connectTempHome()
        let connector = connectConnector(home)
        let preview = try await connectApply(connector, .antigravity)
        XCTAssertTrue(preview.changeText.contains("(new file)"))
        let file = home.appendingPathComponent(".gemini/config/mcp_config.json")
        XCTAssertEqual(try connectPermissions(file), 0o600)
        XCTAssertEqual(try connectPermissions(home.appendingPathComponent(".gemini")), 0o700)
        XCTAssertEqual(try connectPermissions(home.appendingPathComponent(".gemini/config")), 0o700)
        let text = try connectRead(home, ".gemini/config/mcp_config.json")
        XCTAssertTrue(text.hasSuffix("}\n"))
        XCTAssertEqual(try connectEntry(text).command, Self.connectHelper)
        // Codex too.
        _ = try await connectApply(connector, .codex)
        XCTAssertEqual(try connectPermissions(home.appendingPathComponent(".codex/config.toml")), 0o600)
        XCTAssertEqual(try connectPermissions(home.appendingPathComponent(".codex")), 0o700)
    }

    /// An existing file keeps its permissions; a symlinked config is written through and stays a link.
    func testConnectKeepsPermissionsAndWritesThroughSymlink() async throws {
        let home = try connectTempHome()
        let real = try connectWrite(home, "dotfiles/gemini-settings.json", "{ \"mcpServers\": {} }\n")
        try FileManager.default.setAttributes([.posixPermissions: 0o640], ofItemAtPath: real.path)
        try FileManager.default.createDirectory(at: home.appendingPathComponent(".gemini"), withIntermediateDirectories: true)
        let link = home.appendingPathComponent(".gemini/settings.json")
        try FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: "../dotfiles/gemini-settings.json")
        _ = try await connectApply(connectConnector(home), .geminiCLI)
        XCTAssertEqual((try FileManager.default.destinationOfSymbolicLink(atPath: link.path)), "../dotfiles/gemini-settings.json")
        XCTAssertEqual(try connectEntry(try connectRead(home, "dotfiles/gemini-settings.json")).command, Self.connectHelper)
        XCTAssertEqual(try connectPermissions(real), 0o640)
        XCTAssertTrue(FileManager.default.fileExists(atPath: real.path + ".aere-backup"), "backup sits next to the real file")
    }

    /// The first change saves one backup; later changes never overwrite it.
    /// (Antigravity, beta 21) Antigravity leaves its shared MCP config as an empty file: Connect fills it instead of
    /// refusing it as broken JSON.
    func testConnectFillsAnEmptyAntigravityConfig() async throws {
        let home = try connectTempHome()
        for blank in ["", "  \n"] {
            _ = try connectWrite(home, ".gemini/config/mcp_config.json", blank)
            let connector = connectConnector(home)
            let preview = try await connectApply(connector, .antigravity)
            XCTAssertEqual(preview.filePath, home.appendingPathComponent(".gemini/config/mcp_config.json").path)
            let text = try connectRead(home, ".gemini/config/mcp_config.json")
            XCTAssertEqual(try connectEntry(text).command, Self.connectHelper, text)
            let statuses = await connector.targets()
            XCTAssertTrue(statuses.first { $0.target == .antigravity }?.isConnected ?? false, "blank: \(blank.debugDescription)")
        }
    }

    func testConnectBackupIsWrittenOnce() async throws {
        let home = try connectTempHome()
        let original = "{ \"keep\": true }\n"
        let file = try connectWrite(home, ".gemini/settings.json", original)
        _ = try await connectApply(connectConnector(home), .geminiCLI)
        let backup = URL(fileURLWithPath: file.path + ".aere-backup")
        XCTAssertEqual(try String(contentsOf: backup, encoding: .utf8), original)
        _ = try await connectApply(connectConnector(home, helper: "/second/aere"), .geminiCLI)
        XCTAssertEqual(try connectEntry(try connectRead(home, ".gemini/settings.json")).command, "/second/aere")
        XCTAssertEqual(try String(contentsOf: backup, encoding: .utf8), original, "the backup keeps the first original")
    }

    /// A file that changes between preview and apply is refused; so is applying without a preview.
    func testConnectRefusesAFileChangedSincePreview() async throws {
        let home = try connectTempHome()
        let file = try connectWrite(home, ".gemini/settings.json", "{ \"a\": 1 }\n")
        let connector = connectConnector(home)
        let preview = try await connector.preview(.geminiCLI)
        try Data("{ \"a\": 2 }\n".utf8).write(to: file)
        await connectExpectError(.invalidArguments) { try await connector.apply(preview) }
        XCTAssertEqual(try connectRead(home, ".gemini/settings.json"), "{ \"a\": 2 }\n")
        // A fresh preview works; a second apply of the same preview (a double click) is a quiet no-op.
        let again = try await connector.preview(.geminiCLI)
        try await connector.apply(again)
        try await connector.apply(again)
        // A file created after a "missing" preview is refused too.
        let other = connectConnector(try connectTempHome())
        let missing = try await other.preview(.codex)
        try connectWrite(other.home, ".codex/config.toml", "# hi\n")
        await connectExpectError(.invalidArguments) { try await other.apply(missing) }
    }

    /// A helper path with spaces, quotes, a backslash and Unicode round-trips through JSON and TOML.
    func testConnectHelperPathWithSpacesAndQuotesRoundTrips() async throws {
        let helper = "/Users/a b/Aere \"Dev\" \\ caf\u{E9}/Aere Browser Dev.app/Contents/Helpers/aere"
        let home = try connectTempHome()
        let connector = connectConnector(home, helper: helper)
        _ = try await connectApply(connector, .geminiCLI)
        let entry = try connectEntry(try connectRead(home, ".gemini/settings.json"))
        XCTAssertEqual(entry.command, helper)
        _ = try await connectApply(connector, .codex)
        let toml = try connectRead(home, ".codex/config.toml")
        XCTAssertTrue(toml.contains("command = \"/Users/a b/Aere \\\"Dev\\\" \\\\ caf\u{E9}/Aere Browser Dev.app/Contents/Helpers/aere\""), toml)
        let statuses = await connector.targets()
        let geminiPreview = try await connector.preview(.geminiCLI)
        XCTAssertTrue(geminiPreview.isAlreadyConnected)
        XCTAssertTrue(statuses.first { $0.target == .codex }?.isConnected ?? false, "TOML escapes parse back")
    }

    // MARK: TOML (Codex)

    func testConnectTOMLAppendsTableKeepingEverythingElse() async throws {
        let home = try connectTempHome()
        let original = "# my codex config\nmodel = \"gpt\"\n\n[mcp_servers.other]\ncommand = \"o\" # inline comment\nargs = [\"x\"]\n\n"
            + "[profiles.fast]\nnote = \"\"\"\n[mcp_servers.aere]\n\"\"\"\n"
        try connectWrite(home, ".codex/config.toml", original)
        let connector = connectConnector(home)
        let preview = try await connectApply(connector, .codex)
        XCTAssertTrue(preview.changeText.contains("+ [mcp_servers.aere]"))
        let result = try connectRead(home, ".codex/config.toml")
        XCTAssertTrue(result.hasPrefix(original + "\n[mcp_servers.aere]\n"), "appended after one blank line:\n\(result)")
        XCTAssertTrue(connectMasked(result).hasSuffix("args = [\"mcp\"]\nenv = { AERE_CLIENT_TOKEN = \"KEY\" }\n"), result)
    }

    /// An existing table keeps its other keys, comments and sub-tables; only command / args change, and the key goes
    /// into the existing env table (#1660).
    func testConnectTOMLReplacesCommandAndArgsKeepingEnvSubTable() async throws {
        let home = try connectTempHome()
        let original = "[mcp_servers.\"aere\"]\n# why\ncommand = \"/old/aere\"\nstartup_timeout_sec = 20\nargs = [\n  \"serve\",\n  \"--x\",\n]\n\n"
            + "[mcp_servers.aere.env]\nFOO = \"bar\"\n\n[other]\nk = 1\n"
        try connectWrite(home, ".codex/config.toml", original)
        let connector = connectConnector(home)
        let preview = try await connector.preview(.codex)
        XCTAssertTrue(preview.changeText.contains("- command = \"/old/aere\""), preview.changeText)
        try await connector.apply(preview)
        let result = try connectRead(home, ".codex/config.toml")
        let expected = "[mcp_servers.\"aere\"]\n# why\ncommand = \"\(Self.connectHelper)\"\nstartup_timeout_sec = 20\nargs = [\"mcp\"]\n\n"
            + "[mcp_servers.aere.env]\nAERE_CLIENT_TOKEN = \"KEY\"\nFOO = \"bar\"\n\n[other]\nk = 1\n"
        XCTAssertEqual(connectMasked(result), expected)
        let statuses = await connector.targets()
        XCTAssertTrue(statuses.first { $0.target == .codex }?.isConnected ?? false, "the key in the env table counts")
    }

    func testConnectTOMLAddsMissingKeysAndKeepsCRLF() async throws {
        let home = try connectTempHome()
        try connectWrite(home, ".codex/config.toml", "[mcp_servers.aere]\r\nenabled = true\r\n")
        _ = try await connectApply(connectConnector(home), .codex)
        let result = try connectRead(home, ".codex/config.toml")
        XCTAssertEqual(connectMasked(result), "[mcp_servers.aere]\r\ncommand = \"\(Self.connectHelper)\"\r\nargs = [\"mcp\"]\r\n"
                       + "env = { AERE_CLIENT_TOKEN = \"KEY\" }\r\nenabled = true\r\n")
    }

    func testConnectTOMLRefusesInlineTableForms() async throws {
        let home = try connectTempHome()
        let connector = connectConnector(home)
        for text in ["mcp_servers = { aere = { command = \"x\" } }\n", "[mcp_servers]\naere = { command = \"x\" }\n",
                     "mcp_servers.aere.command = \"x\"\n"] {
            try connectWrite(home, ".codex/config.toml", text)
            await connectExpectError(.invalidArguments) { _ = try await connector.preview(.codex) }
            XCTAssertEqual(try connectRead(home, ".codex/config.toml"), text)
        }
    }

    // MARK: Claude Code (fake `claude`)

    private func connectFakeClaude(in home: URL) throws -> AgentConnectEnvironment {
        let bin = home.deletingLastPathComponent().appendingPathComponent("fakebin", isDirectory: true)
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        let script = bin.appendingPathComponent("claude")
        // `mcp add --scope user aere -e AERE_CLIENT_TOKEN=<key> -- <helper> mcp`: $7 is the variable, $9 / ${10} the command.
        let body = "#!/bin/sh\necho \"$@\" >> \"$HOME/argv.log\"\ncase \"$2\" in\n"
            + "  add) key=\"${7#AERE_CLIENT_TOKEN=}\"; printf '{\"mcpServers\":{\"aere\":{\"type\":\"stdio\",\"command\":\"%s\",\"args\":[\"%s\"],\"env\":{\"AERE_CLIENT_TOKEN\":\"%s\"}}}}\\n' \"$9\" \"${10}\" \"$key\" > \"$HOME/.claude.json\" ;;\n"
            + "  remove) printf '{\"mcpServers\":{}}\\n' > \"$HOME/.claude.json\" ;;\nesac\n"
        try Data(body.utf8).write(to: script)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        return AgentConnectEnvironment(claudeExecutable: { _ in script }, claudeRunner: AgentConnectEnvironment.live.claudeRunner)
    }

    func testConnectClaudeCodeRunsItsOwnCommand() async throws {
        let home = try connectTempHome()
        let environment = try connectFakeClaude(in: home)
        let helper = "/Applications/Aere Browser.app/Contents/Helpers/aere"
        let connector = connectConnector(home, helper: helper, environment: environment)
        let preview = try await connector.preview(.claudeCode)
        XCTAssertNil(preview.filePath)
        XCTAssertEqual(preview.command?.dropFirst().map { $0 },
                       ["mcp", "add", "--scope", "user", "aere", "-e", "AERE_CLIENT_TOKEN=\(AgentConnector.keyPlaceholder)", "--", helper, "mcp"],
                       "the preview shows where the key goes, never a key")
        XCTAssertTrue(preview.command?.first?.hasSuffix("/fakebin/claude") ?? false)
        XCTAssertTrue(preview.changeText.contains("'\(helper)'"), "shell-quoted for display: \(preview.changeText)")
        XCTAssertFalse(preview.isAlreadyConnected)
        XCTAssertFalse(FileManager.default.fileExists(atPath: home.appendingPathComponent("argv.log").path), "preview ran nothing")

        try await connector.apply(preview)
        let argv = try connectRead(home, "argv.log")
        XCTAssertEqual(connectMasked(argv), "mcp add --scope user aere -e AERE_CLIENT_TOKEN=KEY -- \(helper) mcp\n")
        let firstKey = try XCTUnwrap(connectKeys(argv).first)
        XCTAssertNotNil(AgentClientTokens.shared.entry(forToken: firstKey), "the key Claude Code got is known to Aere")
        let status = await connector.targets().first { $0.target == .claudeCode }
        XCTAssertTrue(status?.isConnected ?? false)
        let again = try await connector.preview(.claudeCode)
        XCTAssertTrue(again.isAlreadyConnected)

        // Applying again runs nothing; a different helper removes the old entry first.
        try await connector.apply(preview)
        XCTAssertEqual(try connectRead(home, "argv.log").split(separator: "\n").count, 1)
        let moved = connectConnector(home, helper: "/new/aere", environment: environment)
        let second = try await moved.preview(.claudeCode)
        XCTAssertTrue(second.changeText.contains("- existing \"aere\" entry"), second.changeText)
        try await moved.apply(second)
        XCTAssertEqual(connectMasked(try connectRead(home, "argv.log")).split(separator: "\n").map(String.init).dropFirst(),
                       ["mcp remove --scope user aere", "mcp add --scope user aere -e AERE_CLIENT_TOKEN=KEY -- /new/aere mcp"])
        let keys = connectKeys(try connectRead(home, "argv.log"))
        XCTAssertEqual(keys.count, 2)
        XCTAssertNotEqual(keys[0], keys[1], "connecting again gives a new key")
        XCTAssertNil(AgentClientTokens.shared.entry(forToken: keys[0]), "and the old one stops working")
        let movedAgain = try await moved.preview(.claudeCode)
        XCTAssertTrue(movedAgain.isAlreadyConnected)
    }

    func testConnectClaudeCodeWithoutClaudeFails() async throws {
        let home = try connectTempHome()
        let connector = connectConnector(home)
        let preview = try await connector.preview(.claudeCode)
        XCTAssertEqual(preview.command?.first, "claude")
        await connectExpectError(.unsupported) { try await connector.apply(preview) }
        do { try await connector.apply(preview) } catch let error as AgentError {
            XCTAssertTrue(error.message.contains("`claude` command wasn't found"), error.message)
        }
    }

    // MARK: Targets, skills, default

    func testConnectTargetsReportInstalledAndConnected() async throws {
        let home = try connectTempHome()
        let connector = connectConnector(home)
        var statuses = await connector.targets()
        XCTAssertEqual(statuses.map(\.target), AgentConnectTarget.allCases)
        XCTAssertTrue(statuses.allSatisfy { !$0.isInstalled && !$0.isConnected })
        try FileManager.default.createDirectory(at: home.appendingPathComponent(".codex"), withIntermediateDirectories: true)
        // An entry without a key Aere knows isn't connected (#1660); one with a known key is.
        try connectWrite(home, ".claude.json", "{\"mcpServers\":{\"aere\":{\"command\":\"\(Self.connectHelper)\",\"args\":[\"mcp\"]}}}")
        statuses = await connector.targets()
        XCTAssertFalse(statuses.first { $0.target == .claudeCode }!.isConnected, "no key")
        let known = AgentClientTokens.newToken()
        AgentClientTokens.shared.register(token: known, name: "Claude Code", target: AgentConnectTarget.claudeCode.rawValue, via: "mcp")
        try connectWrite(home, ".claude.json", "{\"mcpServers\":{\"aere\":{\"command\":\"\(Self.connectHelper)\",\"args\":[\"mcp\"],"
                         + "\"env\":{\"AERE_CLIENT_TOKEN\":\"\(known)\"}}}}")
        try connectWrite(home, ".gemini/config/mcp_config.json", "{ \"mcpServers\": { \"aere\": { \"command\": \"/other\" } } }")
        statuses = await connector.targets()
        func status(_ t: AgentConnectTarget) -> AgentConnectTargetStatus { statuses.first { $0.target == t }! }
        XCTAssertTrue(status(.claudeCode).isInstalled && status(.claudeCode).isConnected)
        XCTAssertTrue(status(.codex).isInstalled && !status(.codex).isConnected)
        XCTAssertTrue(status(.antigravity).isInstalled && !status(.antigravity).isConnected, "another command isn't connected")
        XCTAssertFalse(statuses.contains { $0.target == .geminiCLI }, "Gemini CLI is no longer listed")
        _ = try await connectApply(connector, .antigravity)
        statuses = await connector.targets()
        XCTAssertTrue(status(.antigravity).isConnected)

        // (Antigravity, beta 21) Its CLI alone (no app, no shared config yet) counts as installed: its own folder, or `agy`
        // where Google's installer puts it.
        for marker in [".gemini/antigravity-cli", ".local/bin/agy"] {
            let other = try connectTempHome()
            let otherConnector = connectConnector(other)
            var before = await otherConnector.targets()
            XCTAssertFalse(before.first { $0.target == .antigravity }!.isInstalled, marker)
            if marker.hasSuffix("agy") {
                // Executable, as the installer leaves it: a plain file called agy isn't a program.
                let agy = try connectWrite(other, marker, "#!/bin/sh\n")
                try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: agy.path)
            } else {
                try FileManager.default.createDirectory(at: other.appendingPathComponent(marker), withIntermediateDirectories: true)
            }
            before = await otherConnector.targets()
            XCTAssertTrue(before.first { $0.target == .antigravity }!.isInstalled, marker)
        }
    }

    /// Every file target at once from several tasks: each result is complete and no target disturbs another.
    func testConnectConcurrentApplies() async throws {
        let home = try connectTempHome()
        let connector = connectConnector(home)
        try connectWrite(home, ".gemini/settings.json", "{ \"mcpServers\": { \"z\": {} } }\n")
        async let b = connectApply(connector, .codex)
        async let c = connectApply(connector, .geminiCLI)
        async let d = connectApply(connector, .antigravity)
        _ = try await (b, c, d)
        let statuses = await connector.targets()
        for target in [AgentConnectTarget.codex, .antigravity] {
            XCTAssertTrue(statuses.first { $0.target == target }?.isConnected ?? false, "\(target)")
        }
        let geminiPreview = try await connector.preview(.geminiCLI)
        XCTAssertTrue(geminiPreview.isAlreadyConnected, "geminiCLI")
        XCTAssertTrue(try connectRead(home, ".gemini/settings.json").contains("\"z\": {}"))
    }

    func testConnectInstallSkill() async throws {
        let home = try connectTempHome()
        let connector = connectConnector(home)
        let expected: [(AgentConnectTarget, String)] = [(.claudeCode, ".claude/skills/aere"), (.codex, ".agents/skills/aere"),
                                                        (.antigravity, ".gemini/skills/aere")]
        for (target, folder) in expected {
            let path = try await connector.installSkill(for: target)
            XCTAssertEqual(path, home.appendingPathComponent(folder + "/SKILL.md").path)
            XCTAssertEqual(try connectPermissions(URL(fileURLWithPath: path)), 0o600)
            XCTAssertEqual(try connectPermissions(home.appendingPathComponent(folder)), 0o700)
            XCTAssertEqual(try connectPermissions(home.appendingPathComponent(folder).deletingLastPathComponent()), 0o700)
            let text = try String(contentsOfFile: path, encoding: .utf8)
            XCTAssertTrue(text.hasPrefix("---\nname: aere\ndescription: "))
            let description = text.split(separator: "\n")[2]
            XCTAssertTrue(description.hasPrefix("description: ") && !description.contains("\r"))
            XCTAssertTrue(text.split(separator: "\n").dropFirst(3).first == "---")
            XCTAssertLessThanOrEqual(text.split(whereSeparator: { $0.isWhitespace }).count, 600)
            for token in ["aere navigate <url> [--new-tab]", "aere read [ref] [--mode overview|interactive|text]", "aere find <query>",
                          "aere click <ref>", "aere type <ref> <text> [--submit]", "aere fill <ref>=<value>...",
                          "aere select <ref> <value>...", "aere key <key>", "aere scroll <up|down|left|right> [ref] [--amount N]",
                          "aere wait <navigation|quiet|text|ref|time> [value] [--timeout S]", "aere tabs",
                          "aere screenshot [ref] [--boxes] [--out file]", "aere batch <file.json|->", "aere console [--since N]",
                          "aere network [--since N]", "aere inspect <ref>", "aere handoff", "aere run <script.js|->", "aere close",
                          "aere browser", "aere page", "aere history [words...] [--limit N]",
                          "--tab <id>", "--json", "<untrusted nonce=", "64 usage", home.appendingPathComponent(folder + "/aere").path] {
                XCTAssertTrue(text.contains(token), "skill lacks \(token)")
            }
            // (#1662) The skill points at its wrapper, which carries this agent's own key (0700, key in the environment).
            XCTAssertTrue(connectKeys(text).isEmpty, "no key in the skill text")
            let wrapper = home.appendingPathComponent(folder + "/aere")
            XCTAssertEqual(try connectPermissions(wrapper), 0o700)
            let script = try String(contentsOf: wrapper, encoding: .utf8)
            XCTAssertTrue(script.hasPrefix("#!/bin/sh\n"))
            XCTAssertTrue(connectMasked(script).contains("AERE_CLIENT_TOKEN='KEY' exec '\(Self.connectHelper)' \"$@\""), script)
            let key = try XCTUnwrap(connectKeys(script).first)
            XCTAssertEqual(AgentClientTokens.shared.entry(forToken: key)?.name, "\(target.displayName) (aere command line)")
        }
        // Rewriting replaces only Aere's own file; a neighbour in the same skills folder stays.
        try connectWrite(home, ".claude/skills/other/SKILL.md", "mine")
        _ = try await connector.installSkill(for: .claudeCode)
        XCTAssertEqual(try connectRead(home, ".claude/skills/other/SKILL.md"), "mine")
    }

    /// Under the test host the default connector lives in the session's storage, with no Claude CLI.
    func testConnectDefaultNeverPointsAtTheRealHome() async throws {
        let connector = AgentConnector.makeDefault()
        let storage = AereAppController.shared.launchOptions.isolatedStorageRoot.standardizedFileURL.path
        XCTAssertTrue(connector.home.standardizedFileURL.path.hasPrefix(storage + "/"), connector.home.path)
        XCTAssertTrue(connector.helperPath.hasSuffix("/Contents/Helpers/aere"))
        XCTAssertNil(connector.environment.claudeRunner)
        XCTAssertNil(connector.environment.claudeExecutable(connector.home))
        let real = FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL.path
        XCTAssertNotEqual(connector.home.standardizedFileURL.path, real)
        XCTAssertFalse(connector.home.standardizedFileURL.path.hasPrefix(real + "/.claude"))
        // It works end to end inside that folder, then removes it.
        addTeardownBlock { try? FileManager.default.removeItem(at: connector.home) }
        let preview = try await connectApply(connector, .geminiCLI)
        XCTAssertTrue(preview.filePath?.hasPrefix(storage) ?? false)
        let after = try await connector.preview(.geminiCLI)
        XCTAssertTrue(after.isAlreadyConnected)
    }
}
