@testable import Aere_Browser
import Darwin
import Foundation
import XCTest

/// (M18 Phase 3, connect-setup QA) Adversarial tests of the one-click setup: tricky JSON / TOML, hostile files and
/// links, the real `Process` runner against fake scripts. Temp HOMEs only; nothing opens the real home or a real CLI.
extension AgentBridgeUnitTests {
    // MARK: Helpers

    private static let qaHelper = "/tmp/Aere Browser Dev.app/Contents/Helpers/aere"

    private func qaHome() throws -> URL {
        let root = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("aere-bridge-connectqa-\(UUID().uuidString)", isDirectory: true)
        let home = root.appendingPathComponent("home", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        addTeardownBlock {
            // Restore modes so the removal works after permission tests.
            if let walker = FileManager.default.enumerator(atPath: root.path) {
                for case let name as String in walker { chmod(root.appendingPathComponent(name).path, 0o700) }
            }
            try? FileManager.default.removeItem(at: root)
        }
        return home
    }

    private func qaConnector(_ home: URL, helper: String = qaHelper,
                             environment: AgentConnectEnvironment = .none) -> AgentConnector {
        AgentConnector(home: home, helperPath: helper, environment: environment)
    }

    @discardableResult
    private func qaWrite(_ home: URL, _ relative: String, _ content: String) throws -> URL {
        try qaWriteData(home, relative, Data(content.utf8))
    }

    @discardableResult
    private func qaWriteData(_ home: URL, _ relative: String, _ content: Data) throws -> URL {
        let url = home.appendingPathComponent(relative)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try content.write(to: url)
        return url
    }

    private func qaBytes(_ home: URL, _ relative: String) throws -> Data {
        try Data(contentsOf: home.appendingPathComponent(relative))
    }

    private func qaText(_ home: URL, _ relative: String) throws -> String {
        String(decoding: try qaBytes(home, relative), as: UTF8.self)
    }

    private func qaMode(_ url: URL) throws -> Int {
        ((try FileManager.default.attributesOfItem(atPath: url.path))[.posixPermissions] as? NSNumber)?.intValue ?? -1
    }

    private func qaApply(_ connector: AgentConnector, _ target: AgentConnectTarget) async throws {
        try await connector.apply(try await connector.preview(target))
    }

    /// Previews and applies, expecting the preview or the apply to throw an AgentError; returns it.
    private func qaRefused(_ connector: AgentConnector, _ target: AgentConnectTarget,
                           file: StaticString = #filePath, line: UInt = #line) async -> AgentError? {
        do {
            try await qaApply(connector, target)
            XCTFail("expected a refusal", file: file, line: line)
            return nil
        } catch let error as AgentError {
            return error
        } catch {
            XCTFail("expected an AgentError, got \(error)", file: file, line: line)
            return nil
        }
    }

    /// The `aere` entry's command / args found by Foundation in the root's `mcpServers` of `data` (comments stripped by
    /// the scanner first, since Foundation can't).
    private func qaEntry(_ data: Data) throws -> (command: String?, args: [String]?) {
        let scan = try AgentConnectJSON.scan(data)
        let root = try AgentConnectJSON.parse(scan)
        let servers = root["mcpServers"] as? [String: Any]
        let aere = servers?["aere"] as? [String: Any]
        return (aere?["command"] as? String, aere?["args"] as? [String])
    }

    /// Removes the single changed region: everything before / after it must be identical to the original.
    private func qaChangedRegion(_ old: Data, _ new: Data) -> (kept: Int, removed: Int, added: Int) {
        let a = [UInt8](old), b = [UInt8](new)
        var prefix = 0
        while prefix < a.count, prefix < b.count, a[prefix] == b[prefix] { prefix += 1 }
        var suffix = 0
        while suffix < a.count - prefix, suffix < b.count - prefix, a[a.count - 1 - suffix] == b[b.count - 1 - suffix] { suffix += 1 }
        return (prefix + suffix, a.count - prefix - suffix, b.count - prefix - suffix)
    }

    // MARK: JSON strings that look like structure

    /// Strings holding `//`, `/*`, braces, escaped quotes and the words "mcpServers" / "aere" are not structure.
    func testQAJSONStringsThatLookLikeStructure() async throws {
        let home = try qaHome()
        let original = """
        {
          "url": "http://example.com/a//b /* not a comment */",
          "tricky": "\\"mcpServers\\": { \\"aere\\": {} } } {",
          "path": "C:\\\\dir\\\\",
          "mcpServers": {
            "weird } name": { "command": "// nope", "args": ["/*", "*/", "\\\\"] }
          }
        }
        """
        try qaWrite(home, ".gemini/settings.json", original)
        try await qaApply(qaConnector(home), .geminiCLI)
        let data = try qaBytes(home, ".gemini/settings.json")
        let entry = try qaEntry(data)
        XCTAssertEqual(entry.command, Self.qaHelper)
        XCTAssertEqual(entry.args, ["mcp"])
        let region = qaChangedRegion(Data(original.utf8), data)
        XCTAssertEqual(region.removed, 0, "pure insertion")
        let root = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(root["url"] as? String, "http://example.com/a//b /* not a comment */")
        XCTAssertEqual(root["tricky"] as? String, "\"mcpServers\": { \"aere\": {} } } {")
        XCTAssertNotNil((root["mcpServers"] as? [String: Any])?["weird } name"])
    }

    /// An `mcpServers` nested in another key is not the root's: the root gets its own and the nested one stays.
    func testQANestedMcpServersIsNotTheRoots() async throws {
        let home = try qaHome()
        let original = "{\"projects\":{\"/x\":{\"mcpServers\":{\"aere\":{\"command\":\"/nested\"}}}}}"
        try qaWrite(home, ".gemini/settings.json", original)
        try await qaApply(qaConnector(home), .geminiCLI)
        let data = try qaBytes(home, ".gemini/settings.json")
        let root = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let nested = ((root["projects"] as? [String: Any])?["/x"] as? [String: Any])?["mcpServers"] as? [String: Any]
        XCTAssertEqual((nested?["aere"] as? [String: Any])?["command"] as? String, "/nested", "nested entry untouched")
        XCTAssertEqual(try qaEntry(data).command, Self.qaHelper)
        XCTAssertTrue(String(decoding: data, as: UTF8.self).hasPrefix("{\"projects\":{\"/x\":{\"mcpServers\":{\"aere\":{\"command\":\"/nested\"}}}}"))
    }

    func testQACommentsBetweenKeyAndColonAndAfterValues() async throws {
        let home = try qaHome()
        let original = "{ /* a */ \"mcpServers\" /* b */ : /* c */ { // d\n  \"x\" // e\n : 1 } // f\n}\n"
        try qaWrite(home, ".gemini/settings.json", original)
        try await qaApply(qaConnector(home), .geminiCLI)
        let result = try qaText(home, ".gemini/settings.json")
        for kept in ["/* a */", "/* b */", "/* c */", "// d", "// e", "// f"] { XCTAssertTrue(result.contains(kept), "lost \(kept)\n\(result)") }
        XCTAssertEqual(try qaEntry(Data(result.utf8)).command, Self.qaHelper)
    }

    func testQAEmptyShapes() async throws {
        for (index, original) in ["{}", "{\"mcpServers\":{}}", "{\n}\n", "{ /* only a comment */ }", "{\"mcpServers\":{ /* c */ }}",
                                  "{\"a\":1}", "{\"a\":1,}", "{\"mcpServers\":{\"o\":{},}}"].enumerated() {
            let home = try qaHome()
            try qaWrite(home, ".gemini/settings.json", original)
            try await qaApply(qaConnector(home), .geminiCLI)
            let data = try qaBytes(home, ".gemini/settings.json")
            XCTAssertEqual(try qaEntry(data).command, Self.qaHelper, "case \(index): \(original)\n→\n\(String(decoding: data, as: UTF8.self))")
            if original.contains("only a comment") { XCTAssertTrue(String(decoding: data, as: UTF8.self).contains("/* only a comment */")) }
            // The result is itself connected, so a second round is a no-op.
            let again = try await qaConnector(home).preview(.geminiCLI)
            XCTAssertTrue(again.isAlreadyConnected, "case \(index)")
        }
    }

    func testQAEmptyFileAndWhitespaceFileAreRefusedUntouched() async throws {
        for content in ["", "  \n\t\n", "\u{FEFF}"] {
            let home = try qaHome()
            let file = try qaWrite(home, ".gemini/settings.json", content)
            let error = await qaRefused(qaConnector(home), .geminiCLI)
            XCTAssertEqual(error?.code, .invalidArguments)
            XCTAssertEqual(try Data(contentsOf: file), Data(content.utf8))
            XCTAssertFalse(FileManager.default.fileExists(atPath: file.path + ".aere-backup"))
        }
    }

    func testQAFileWithoutFinalNewlineKeepsItsEnding() async throws {
        let home = try qaHome()
        try qaWrite(home, ".gemini/settings.json", "{\n  \"mcpServers\": {\n    \"a\": {}\n  }\n}")
        try await qaApply(qaConnector(home), .geminiCLI)
        let result = try qaText(home, ".gemini/settings.json")
        XCTAssertTrue(result.hasSuffix("  }\n}"), result)
        XCTAssertEqual(try qaEntry(Data(result.utf8)).command, Self.qaHelper)
    }

    /// Two root `mcpServers`: parsers use the last, so that's the one edited.
    func testQADuplicateRootMcpServersEditsTheLast() async throws {
        let home = try qaHome()
        let original = "{\"mcpServers\":{\"first\":{}},\"mcpServers\":{\"second\":{}}}"
        try qaWrite(home, ".gemini/settings.json", original)
        try await qaApply(qaConnector(home), .geminiCLI)
        let result = try qaText(home, ".gemini/settings.json")
        XCTAssertTrue(result.hasPrefix("{\"mcpServers\":{\"first\":{}},\"mcpServers\":{\"second\":{},"), result)
        let again = try await qaConnector(home).preview(.geminiCLI)
        XCTAssertTrue(again.isAlreadyConnected, "the last mcpServers is the one parsers use")
    }

    func testQAWrongShapesAreRefusedUntouched() async throws {
        let cases = ["[]", "{\"mcpServers\":[]}", "{\"mcpServers\":null}", "{\"mcpServers\":\"x\"}", "{\"a\":1} {\"b\":2}", "{\"a\":",
                     "{\"a\":1} // fine\n/* open", "{'a':1}", "{\"a\":01x}", "nul", "{\"a\":\"x\ny\"}"]
        for original in cases {
            let home = try qaHome()
            let file = try qaWrite(home, ".gemini/settings.json", original)
            _ = await qaRefused(qaConnector(home), .geminiCLI)
            XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), original, "untouched: \(original)")
        }
    }

    func testQANulAndInvalidUTF8AreRefusedUntouched() async throws {
        let blobs: [Data] = [Data("{\"a\":\"x\u{0}y\"}".utf8), Data([0x7B, 0x22, 0x61, 0x22, 0x3A, 0x22, 0xFF, 0xFE, 0x22, 0x7D]),
                             Data("{\"mcpServers\":{}}".utf8) + Data([0x00]), Data([0x00, 0x00, 0x00])]
        for blob in blobs {
            let home = try qaHome()
            let file = try qaWriteData(home, ".gemini/settings.json", blob)
            _ = await qaRefused(qaConnector(home), .geminiCLI)
            XCTAssertEqual(try Data(contentsOf: file), blob)
        }
        for blob in [Data([0x5B, 0x78, 0xFF, 0x5D]), Data("a = \"\u{0}\"\n".utf8)] {
            let home = try qaHome()
            let file = try qaWriteData(home, ".codex/config.toml", blob)
            if blob.contains(0xFF) { _ = await qaRefused(qaConnector(home), .codex) }
            XCTAssertEqual(try Data(contentsOf: file), blob.contains(0xFF) ? blob : blob)
        }
    }

    // MARK: Size

    /// A 5 MB config (Claude Code's own file grows like that) is scanned and edited quickly, bytes outside kept.
    func testQAHugeJSONAndTOML() async throws {
        let home = try qaHome()
        var json = "{\n  \"history\": [\n"
        let row = "    { \"id\": 123456789, \"text\": \"some // history /* line */ with \\\"quotes\\\"\", \"ok\": true },\n"
        while json.utf8.count < 5_000_000 { json += row }
        json += "    null\n  ],\n  \"mcpServers\": {}\n}\n"
        let file = try qaWrite(home, ".gemini/settings.json", json)
        let started = Date()
        try await qaApply(qaConnector(home), .geminiCLI)
        XCTAssertLessThan(Date().timeIntervalSince(started), 20, "5 MB JSON setup time")
        let data = try Data(contentsOf: file)
        XCTAssertEqual(try qaEntry(data).command, Self.qaHelper)
        let region = qaChangedRegion(Data(json.utf8), data)
        XCTAssertEqual(region.removed, 0)
        XCTAssertGreaterThan(region.kept, 5_000_000)

        var toml = ""
        while toml.utf8.count < 5_000_000 { toml += "[plugin.x]\nname = \"a\" # comment\nlist = [1, 2, 3]\n" }
        let tomlFile = try qaWrite(home, ".codex/config.toml", toml)
        let tomlStarted = Date()
        try await qaApply(qaConnector(home), .codex)
        XCTAssertLessThan(Date().timeIntervalSince(tomlStarted), 30, "5 MB TOML setup time")
        let tomlData = try Data(contentsOf: tomlFile)
        XCTAssertTrue(String(decoding: tomlData, as: UTF8.self).hasPrefix(toml))
        let again7126 = try await qaConnector(home).preview(.codex)
        XCTAssertTrue(again7126.isAlreadyConnected)
    }

    func testQAFileOverTheCapIsRefusedWithoutReadingIt() async throws {
        let home = try qaHome()
        let file = home.appendingPathComponent(".gemini/settings.json")
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: file.path, contents: nil)
        let handle = try FileHandle(forWritingTo: file)
        try handle.truncate(atOffset: UInt64(AgentConnectFiles.maxFileBytes) + 1)   // sparse
        try handle.close()
        let error = await qaRefused(qaConnector(home), .geminiCLI)
        XCTAssertTrue(error?.message.contains("larger than") ?? false, "\(String(describing: error))")
    }

    // MARK: TOML shapes

    func testQATOMLHeaderInsideMultilineStringIsNotATable() async throws {
        let home = try qaHome()
        let original = "note = \"\"\"\n[mcp_servers.aere]\ncommand = \"trap\"\n\"\"\"\nother = '''\n[mcp_servers.aere]\n'''\n"
        try qaWrite(home, ".codex/config.toml", original)
        try await qaApply(qaConnector(home), .codex)
        let result = try qaText(home, ".codex/config.toml")
        XCTAssertTrue(result.hasPrefix(original), "everything before stays\n\(result)")
        XCTAssertTrue(connectMasked(result).hasSuffix("[mcp_servers.aere]\ncommand = \"\(Self.qaHelper)\"\nargs = [\"mcp\"]\n"
                                                      + "env = { AERE_CLIENT_TOKEN = \"KEY\" }\n"), result)
        XCTAssertEqual(result.components(separatedBy: "command = \"trap\"").count, 2, "the string's text is intact")
    }

    func testQATOMLArrayTablesDottedKeysAndInlineFormsAreRefusedUntouched() async throws {
        let cases = ["[[mcp_servers.aere]]\ncommand = \"x\"\n", "[[mcp_servers]]\nname = \"a\"\n",
                     "mcp_servers.aere.command = \"x\"\n", "mcp_servers = { aere = { command = \"x\" } }\n",
                     "[mcp_servers]\naere = { command = \"x\" }\n", "[mcp_servers]\naere.command = \"x\"\n"]
        for original in cases {
            let home = try qaHome()
            let file = try qaWrite(home, ".codex/config.toml", original)
            _ = await qaRefused(qaConnector(home), .codex)
            XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), original, original)
        }
    }

    func testQATOMLOtherArrayTablesAreFine() async throws {
        let home = try qaHome()
        let original = "[[profiles]]\nname = \"a\"\n\n[[profiles]]\nname = \"b\"\n"
        try qaWrite(home, ".codex/config.toml", original)
        try await qaApply(qaConnector(home), .codex)
        let result = try qaText(home, ".codex/config.toml")
        XCTAssertTrue(result.hasPrefix(original))
        let again7126 = try await qaConnector(home).preview(.codex)
        XCTAssertTrue(again7126.isAlreadyConnected)
    }

    func testQATOMLHeaderCommentsCRLFQuotedHeaderAndNoFinalNewline() async throws {
        let home = try qaHome()
        // (#1660) An inline env and an env table together set env twice (invalid TOML): refused, untouched.
        let twice = "[mcp_servers.aere]\r\nenv = { A = \"1\" }\r\n[mcp_servers.aere.env]\r\nB = \"2\"\r\n"
        try qaWrite(home, ".codex/config.toml", twice)
        _ = await qaRefused(qaConnector(home), .codex)
        XCTAssertEqual(try qaText(home, ".codex/config.toml"), twice)
        // An inline env keeps its other variables; the key is added in front.
        let inlineHome = try qaHome()
        try qaWrite(inlineHome, ".codex/config.toml", "[mcp_servers.aere]\ncommand = \"old\"\nenv = { A = \"1\", 'B' = \"2\" } # c\n")
        try await qaApply(qaConnector(inlineHome), .codex)
        XCTAssertEqual(connectMasked(try qaText(inlineHome, ".codex/config.toml")),
                       "[mcp_servers.aere]\ncommand = \"\(Self.qaHelper)\"\nenv = { AERE_CLIENT_TOKEN = \"KEY\", A = \"1\", 'B' = \"2\" }\nargs = [\"mcp\"]\n")

        let original = "[ mcp_servers . \"aere\" ]   # mine\r\ncommand = \"old\"   # c\r\n[mcp_servers.aere.env]\r\nB = \"2\"\r\n\r\n[other]\r\nx = 1"
        try qaWrite(home, ".codex/config.toml", original)
        try await qaApply(qaConnector(home), .codex)
        let result = connectMasked(try qaText(home, ".codex/config.toml"))
        XCTAssertTrue(result.contains("# mine\r\ncommand = \"\(Self.qaHelper)\"\r\nargs = [\"mcp\"]\r\n"), result)
        XCTAssertTrue(result.contains("[mcp_servers.aere.env]\r\nAERE_CLIENT_TOKEN = \"KEY\"\r\nB = \"2\"\r\n"), result)
        XCTAssertTrue(result.hasSuffix("[other]\r\nx = 1"), "no newline added at the end")
        XCTAssertFalse(result.replacingOccurrences(of: "\r\n", with: "").contains("\n"), "no bare LF")
    }

    func testQATOMLNoFinalNewlineAndTableLastWithoutNewline() async throws {
        let home = try qaHome()
        try qaWrite(home, ".codex/config.toml", "a = 1")
        try await qaApply(qaConnector(home), .codex)
        XCTAssertEqual(connectMasked(try qaText(home, ".codex/config.toml")),
                       "a = 1\n\n[mcp_servers.aere]\ncommand = \"\(Self.qaHelper)\"\nargs = [\"mcp\"]\nenv = { AERE_CLIENT_TOKEN = \"KEY\" }\n")
        let home2 = try qaHome()
        try qaWrite(home2, ".codex/config.toml", "[mcp_servers.aere]")
        try await qaApply(qaConnector(home2), .codex)
        let again3823 = try await qaConnector(home2).preview(.codex)
        XCTAssertTrue(again3823.isAlreadyConnected)
    }

    func testQATOMLMultilineArgsAreReplacedWhole() async throws {
        let home = try qaHome()
        let original = "[mcp_servers.aere]\ncommand = \"old\"\nargs = [\n  \"serve\", # c ] [\n  \"--x\",\n]\ntimeout = 5\n"
        try qaWrite(home, ".codex/config.toml", original)
        try await qaApply(qaConnector(home), .codex)
        XCTAssertEqual(connectMasked(try qaText(home, ".codex/config.toml")),
                       "[mcp_servers.aere]\ncommand = \"\(Self.qaHelper)\"\nargs = [\"mcp\"]\nenv = { AERE_CLIENT_TOKEN = \"KEY\" }\ntimeout = 5\n")
    }

    /// Paths with a backslash, quote, tab, newline and non-ASCII round-trip in both formats.
    func testQAHostileHelperPathRoundTrips() async throws {
        let helper = "/Users/a\"b\\c d/\u{E9}\u{1F600}/tab\there/Aere Browser Dev.app/Contents/Helpers/aere"
        let home = try qaHome()
        let connector = qaConnector(home, helper: helper)
        try await qaApply(connector, .geminiCLI)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: try qaBytes(home, ".gemini/settings.json")) as? [String: Any])
        XCTAssertEqual(((json["mcpServers"] as? [String: Any])?["aere"] as? [String: Any])?["command"] as? String, helper)
        try await qaApply(connector, .codex)
        let again9431 = try await connector.preview(.codex)
        XCTAssertTrue(again9431.isAlreadyConnected)
        XCTAssertTrue(try qaText(home, ".codex/config.toml").contains("\\\"b\\\\c d"))
        let newline = "/x\ny/aere"
        let other = qaConnector(try qaHome(), helper: newline)
        try await qaApply(other, .codex)
        let again6819 = try await other.preview(.codex)
        XCTAssertTrue(again6819.isAlreadyConnected)
    }

    // MARK: Hostile files and links

    func testQAConfigThatIsADirectoryOrUnreadable() async throws {
        let home = try qaHome()
        try FileManager.default.createDirectory(at: home.appendingPathComponent(".gemini/settings.json"), withIntermediateDirectories: true)
        let dirError = await qaRefused(qaConnector(home), .geminiCLI)
        XCTAssertEqual(dirError?.code, .invalidArguments)

        let home2 = try qaHome()
        let file = try qaWrite(home2, ".gemini/config/mcp_config.json", "{}")
        chmod(file.path, 0)
        let connector = qaConnector(home2)
        let status = await connector.targets()
        XCTAssertEqual(status.first(where: { $0.target == .antigravity })?.isConnected, false)
        let error = await qaRefused(connector, .antigravity)
        XCTAssertEqual(error?.code, .invalidArguments)
        XCTAssertTrue(error?.message.contains("can't read") ?? false, "\(String(describing: error))")
        chmod(file.path, 0o600)
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), "{}")
    }

    func testQAFIFOConfigDoesNotHang() async throws {
        let home = try qaHome()
        let fifo = home.appendingPathComponent(".gemini/settings.json")
        try FileManager.default.createDirectory(at: fifo.deletingLastPathComponent(), withIntermediateDirectories: true)
        XCTAssertEqual(mkfifo(fifo.path, 0o600), 0)
        let error = await qaRefused(qaConnector(home), .geminiCLI)
        XCTAssertEqual(error?.code, .invalidArguments)
    }

    func testQASymlinkLoopIsRefusedAndTheLinkStays() async throws {
        let home = try qaHome()
        let dir = home.appendingPathComponent(".gemini")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: dir.appendingPathComponent("settings.json").path, withDestinationPath: "loop2.json")
        try FileManager.default.createSymbolicLink(atPath: dir.appendingPathComponent("loop2.json").path, withDestinationPath: "settings.json")
        let error = await qaRefused(qaConnector(home), .geminiCLI)
        XCTAssertEqual(error?.code, .invalidArguments)
        XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: dir.appendingPathComponent("settings.json").path), "loop2.json")
    }

    /// A config linked to a file outside the home is written through (dotfile managers), the link survives, the
    /// target keeps its mode, the backup sits beside the target.
    func testQASymlinkToOutsideHomeWritesThroughKeepingModeAndLink() async throws {
        let home = try qaHome()
        let outside = home.deletingLastPathComponent().appendingPathComponent("dotfiles", isDirectory: true)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        let target = outside.appendingPathComponent("mcp.json")
        try Data("{\n  \"mcpServers\": {}\n}\n".utf8).write(to: target)
        chmod(target.path, 0o640)
        let link = home.appendingPathComponent(".gemini/settings.json")
        try FileManager.default.createDirectory(at: link.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
        try await qaApply(qaConnector(home), .geminiCLI)
        XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: link.path), target.path)
        XCTAssertEqual(try qaMode(target), 0o640)
        XCTAssertTrue(FileManager.default.fileExists(atPath: target.path + ".aere-backup"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: link.path + ".aere-backup"))
        XCTAssertEqual(try qaEntry(Data(contentsOf: target)).command, Self.qaHelper)
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: outside.path).filter { $0.hasPrefix(".aere-tmp") }
        XCTAssertEqual(leftovers, [])
    }

    func testQADanglingSymlinkCreatesItsTarget() async throws {
        let home = try qaHome()
        let outside = home.deletingLastPathComponent().appendingPathComponent("dotfiles2", isDirectory: true)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        let link = home.appendingPathComponent(".gemini/settings.json")
        try FileManager.default.createDirectory(at: link.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: outside.appendingPathComponent("new.json").path)
        try await qaApply(qaConnector(home), .geminiCLI)
        XCTAssertNotNil(try? FileManager.default.destinationOfSymbolicLink(atPath: link.path))
        XCTAssertEqual(try qaEntry(Data(contentsOf: outside.appendingPathComponent("new.json"))).command, Self.qaHelper)
    }

    /// The backup is taken once; an existing one (even a dangling link planted there) is never overwritten or followed.
    func testQABackupIsNeverOverwrittenOrFollowed() async throws {
        let home = try qaHome()
        let file = try qaWrite(home, ".gemini/settings.json", "{\"a\":1}")
        try Data("mine".utf8).write(to: URL(fileURLWithPath: file.path + ".aere-backup"))
        try await qaApply(qaConnector(home), .geminiCLI)
        XCTAssertEqual(try String(contentsOfFile: file.path + ".aere-backup", encoding: .utf8), "mine")

        let home2 = try qaHome()
        let file2 = try qaWrite(home2, ".gemini/settings.json", "{\"a\":1}")
        let victim = home2.deletingLastPathComponent().appendingPathComponent("victim.txt")
        try FileManager.default.createSymbolicLink(atPath: file2.path + ".aere-backup", withDestinationPath: victim.path)
        try await qaApply(qaConnector(home2), .geminiCLI)
        XCTAssertFalse(FileManager.default.fileExists(atPath: victim.path), "a planted backup link is not followed")
        XCTAssertEqual(try qaEntry(Data(contentsOf: file2)).command, Self.qaHelper)
    }

    /// The file and its backup are never group / world readable at any moment; a private file stays private.
    func testQAPrivateFileStaysPrivateAndBackupMatches() async throws {
        let home = try qaHome()
        let file = try qaWrite(home, ".gemini/settings.json", "{\"apiKey\":\"secret\"}")
        chmod(file.path, 0o600)
        let previous = umask(0)           // a permissive umask must not leak the temp file
        defer { umask(previous) }
        try await qaApply(qaConnector(home), .geminiCLI)
        XCTAssertEqual(try qaMode(file), 0o600)
        XCTAssertEqual(try qaMode(URL(fileURLWithPath: file.path + ".aere-backup")), 0o600)
        XCTAssertEqual(try String(contentsOfFile: file.path + ".aere-backup", encoding: .utf8), "{\"apiKey\":\"secret\"}")
        XCTAssertEqual(try qaMode(home.appendingPathComponent(".gemini")), try qaMode(home.appendingPathComponent(".gemini")))
        let fresh = try qaHome()
        try await qaApply(qaConnector(fresh), .geminiCLI)
        XCTAssertEqual(try qaMode(fresh.appendingPathComponent(".gemini/settings.json")), 0o600)
        XCTAssertEqual(try qaMode(fresh.appendingPathComponent(".gemini")), 0o700)
    }

    /// A folder that can't be written: a clean error, the file untouched, no temp file left.
    func testQAUnwritableFolderLeavesNothingBehind() async throws {
        let home = try qaHome()
        let file = try qaWrite(home, ".gemini/settings.json", "{}")
        let connector = qaConnector(home)
        let preview = try await connector.preview(.geminiCLI)
        chmod(file.deletingLastPathComponent().path, 0o500)
        do {
            try await connector.apply(preview)
            XCTFail("expected a failure")
        } catch let error as AgentError {
            XCTAssertEqual(error.code, .internalError)
        }
        chmod(file.deletingLastPathComponent().path, 0o700)
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), "{}")
        let names = try FileManager.default.contentsOfDirectory(atPath: file.deletingLastPathComponent().path)
        XCTAssertEqual(names, ["settings.json"])
    }

    // MARK: Races and repeats

    func testQAPreviewEditPreviewApplyAndRapidRepeats() async throws {
        let home = try qaHome()
        let file = try qaWrite(home, ".gemini/settings.json", "{}")
        let connector = qaConnector(home)
        let stale = try await connector.preview(.geminiCLI)
        try Data("{\"mcpServers\":{}}".utf8).write(to: file)
        let error = await { () -> AgentError? in
            do { try await connector.apply(stale); return nil } catch { return error as? AgentError }
        }()
        XCTAssertTrue(error?.message.contains("changed since the preview") ?? false, "\(String(describing: error))")
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), "{\"mcpServers\":{}}")
        let fresh = try await connector.preview(.geminiCLI)
        try await connector.apply(fresh)
        let mtime = try FileManager.default.attributesOfItem(atPath: file.path)[.modificationDate] as? Date
        // A second press (double click) is a quiet no-op, not an error and not a rewrite.
        try await connector.apply(fresh)
        try await connector.apply(fresh)
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: file.path)[.modificationDate] as? Date, mtime)
        XCTAssertEqual(try qaText(home, ".gemini/settings.json").components(separatedBy: "\"aere\"").count, 2)
    }

    func testQAConcurrentSetupsOfDifferentTargetsAndTheSameTarget() async throws {
        let home = try qaHome()
        let connector = qaConnector(home)
        let targets: [AgentConnectTarget] = [.codex, .geminiCLI, .antigravity]
        try await withThrowingTaskGroup(of: Void.self) { group in
            for target in targets + targets {
                group.addTask { @MainActor in try await connector.apply(try await connector.preview(target)) }
            }
            try await group.waitForAll()
        }
        for status in await connector.targets() where targets.contains(status.target) {
            XCTAssertTrue(status.isConnected, "\(status.target)")
        }
        let geminiPreview = try await connector.preview(.geminiCLI)
        XCTAssertTrue(geminiPreview.isAlreadyConnected, "geminiCLI")
        for relative in [".gemini/settings.json", ".gemini/config/mcp_config.json"] {
            XCTAssertEqual(try qaText(home, relative).components(separatedBy: "\"aere\"").count, 2, relative)
        }
        XCTAssertEqual(try qaText(home, ".codex/config.toml").components(separatedBy: "[mcp_servers.aere]").count, 2)
        let strays = try FileManager.default.subpathsOfDirectory(atPath: home.path).filter { $0.contains(".aere-tmp") }
        XCTAssertEqual(strays, [])
    }

    // MARK: Skills

    /// A skills folder linked to somewhere outside the home is refused; one linked inside the home is followed.
    func testQASkillThroughSymlinkedFolders() async throws {
        let home = try qaHome()
        let outside = home.deletingLastPathComponent().appendingPathComponent("elsewhere", isDirectory: true)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: home.appendingPathComponent(".claude"), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: home.appendingPathComponent(".claude/skills").path,
                                                   withDestinationPath: outside.path)
        let connector = qaConnector(home)
        do {
            _ = try await connector.installSkill(for: .claudeCode)
            XCTFail("expected a refusal")
        } catch let error as AgentError {
            XCTAssertTrue(error.message.contains("outside your home folder"), error.message)
        }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: outside.path), [], "nothing written outside")

        // Inside the home (a dotfiles folder): followed.
        let dots = home.appendingPathComponent("dotfiles/agents-skills", isDirectory: true)
        try FileManager.default.createDirectory(at: dots, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: home.appendingPathComponent(".agents").path,
                                                   withDestinationPath: home.appendingPathComponent("dotfiles").path)
        let path = try await connector.installSkill(for: .codex)
        XCTAssertTrue(FileManager.default.fileExists(atPath: dots.appendingPathComponent("../skills/aere/SKILL.md").standardizedFileURL.path)
                      || FileManager.default.fileExists(atPath: home.appendingPathComponent("dotfiles/skills/aere/SKILL.md").path), path)

        // The aere folder itself linked outside.
        let home3 = try qaHome()
        try FileManager.default.createDirectory(at: home3.appendingPathComponent(".gemini/skills"), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: home3.appendingPathComponent(".gemini/skills/aere").path,
                                                   withDestinationPath: outside.path)
        do {
            _ = try await qaConnector(home3).installSkill(for: .antigravity)
            XCTFail("expected a refusal")
        } catch is AgentError {}
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: outside.path), [])
    }

    func testQASkillOverwritesOnlyItsOwnFileAndKeepsMode() async throws {
        let home = try qaHome()
        let skills = home.appendingPathComponent(".claude/skills")
        try FileManager.default.createDirectory(at: skills.appendingPathComponent("other"), withIntermediateDirectories: true)
        try Data("other skill".utf8).write(to: skills.appendingPathComponent("other/SKILL.md"))
        let mine = try qaWrite(home, ".claude/skills/aere/SKILL.md", "old")
        chmod(mine.path, 0o644)
        let connector = qaConnector(home)
        let first = try await connector.installSkill(for: .claudeCode)
        let second = try await connector.installSkill(for: .claudeCode)
        XCTAssertEqual(first, second)
        XCTAssertEqual(try qaMode(mine), 0o644, "an existing file keeps its mode")
        XCTAssertEqual(try String(contentsOf: skills.appendingPathComponent("other/SKILL.md"), encoding: .utf8), "other skill")
        XCTAssertTrue(try qaText(home, ".claude/skills/aere/SKILL.md").hasPrefix("---\nname: aere\n"))
    }

    // MARK: The real Process runner

    private func qaScript(_ home: URL, _ body: String) throws -> URL {
        let bin = home.deletingLastPathComponent().appendingPathComponent("bin", isDirectory: true)
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        let url = bin.appendingPathComponent("claude-\(UUID().uuidString)")
        try Data("#!/bin/sh\n\(body)\n".utf8).write(to: url)
        chmod(url.path, 0o755)
        return url
    }

    /// A program that prints far more than a pipe holds must not stall; only a bounded prefix is kept.
    func testQARunnerDrainsHugeOutput() throws {
        let home = try qaHome()
        let script = try qaScript(home, "i=0; while [ $i -lt 4000 ]; do printf '%0200d\\n' $i; i=$((i+1)); done; echo done; exit 3")
        let started = Date()
        let result = try AgentConnectEnvironment.runProcess(script, [], home: home, timeout: 15)
        XCTAssertEqual(result.status, 3)
        XCTAssertLessThan(Date().timeIntervalSince(started), 10, "would block on a full pipe if not drained")
        XCTAssertLessThanOrEqual(result.output.utf8.count, 65_536)
        XCTAssertFalse(result.output.isEmpty)
    }

    func testQARunnerTimeoutTerminatesAndKillsStubbornPrograms() throws {
        let home = try qaHome()
        let sleeper = try qaScript(home, "exec sleep 30")
        var started = Date()
        XCTAssertThrowsError(try AgentConnectEnvironment.runProcess(sleeper, [], home: home, timeout: 1)) { error in
            XCTAssertEqual((error as? AgentError)?.code, .timeout)
        }
        XCTAssertLessThan(Date().timeIntervalSince(started), 6)
        let stubborn = try qaScript(home, "trap '' TERM; while :; do sleep 0.1; done")
        started = Date()
        XCTAssertThrowsError(try AgentConnectEnvironment.runProcess(stubborn, [], home: home, timeout: 1)) { error in
            XCTAssertEqual((error as? AgentError)?.code, .timeout)
        }
        XCTAssertLessThan(Date().timeIntervalSince(started), 8, "SIGTERM ignored → SIGKILL")
    }

    /// The runner's environment is minimal: HOME is the temp home, nothing else of ours leaks in.
    func testQARunnerEnvironmentIsMinimalAndArgvIsNotShellInterpreted() throws {
        let home = try qaHome()
        setenv("AERE_QA_SECRET", "leak", 1)
        defer { unsetenv("AERE_QA_SECRET") }
        let script = try qaScript(home, "echo \"HOME=$HOME\"; echo \"SECRET=${AERE_QA_SECRET:-none}\"; echo \"ARG=$1\"; pwd")
        let result = try AgentConnectEnvironment.runProcess(script, ["$(touch /tmp/aere-qa-injected); `x`; a b"], home: home, timeout: 10)
        XCTAssertEqual(result.status, 0)
        XCTAssertTrue(result.output.contains("HOME=\(home.path)"), result.output)
        XCTAssertTrue(result.output.contains("SECRET=none"), result.output)
        XCTAssertTrue(result.output.contains("ARG=$(touch /tmp/aere-qa-injected); `x`; a b"), result.output)
        XCTAssertFalse(FileManager.default.fileExists(atPath: "/tmp/aere-qa-injected"))
    }

    func testQARunnerMissingOrNonExecutableProgramIsACleanError() throws {
        let home = try qaHome()
        XCTAssertThrowsError(try AgentConnectEnvironment.runProcess(home.appendingPathComponent("nope"), [], home: home, timeout: 2)) {
            XCTAssertTrue($0 is AgentError)
        }
    }

    /// Claude Code end to end through the real runner and a fake `claude`: its own file is rewritten only by the script.
    func testQAClaudeThroughRealRunnerFailureAndHugeOutput() async throws {
        let home = try qaHome()
        let failing = try qaScript(home, "i=0; while [ $i -lt 3000 ]; do printf '%0100d\\n' $i; i=$((i+1)); done; exit 1")
        let environment = AgentConnectEnvironment(claudeExecutable: { _ in failing }, claudeRunner: { executable, arguments, home in
            try AgentConnectEnvironment.runProcess(executable, arguments, home: home, timeout: 15)
        })
        let connector = qaConnector(home, environment: environment)
        let error = await qaRefused(connector, .claudeCode)
        XCTAssertEqual(error?.code, .pageError)
        XCTAssertLessThan(error?.message.count ?? 0, 600, "output in the message is cut")
        XCTAssertFalse(FileManager.default.fileExists(atPath: home.appendingPathComponent(".claude.json").path))

        // Exit 0 but the file doesn't list Aere → refused rather than reported as done.
        let liar = try qaScript(home, "exit 0")
        let liarEnv = AgentConnectEnvironment(claudeExecutable: { _ in liar }, claudeRunner: environment.claudeRunner)
        let liarError = await qaRefused(qaConnector(home, environment: liarEnv), .claudeCode)
        XCTAssertTrue(liarError?.message.contains("don't list Aere") ?? false, "\(String(describing: liarError))")
    }

    func testQAClaudeStateFromTrickyClaudeJSON() async throws {
        let home = try qaHome()
        // A project-level server named aere must not count as the user's.
        try qaWrite(home, ".claude.json", "{\"projects\":{\"/x\":{\"mcpServers\":{\"aere\":{\"command\":\"\(Self.qaHelper)\",\"args\":[\"mcp\"]}}}}}")
        var status = await qaConnector(home).targets()
        XCTAssertEqual(status.first(where: { $0.target == .claudeCode })?.isConnected, false)
        try qaWrite(home, ".claude.json", "{\"mcpServers\":{\"aere\":{\"command\":\"\(Self.qaHelper)\",\"args\":[\"mcp\"]}}}")
        status = await qaConnector(home).targets()
        XCTAssertEqual(status.first(where: { $0.target == .claudeCode })?.isConnected, false, "no key (#1660)")
        let key = AgentClientTokens.newToken()
        AgentClientTokens.shared.register(token: key, name: "Claude Code", target: AgentConnectTarget.claudeCode.rawValue, via: "mcp")
        try qaWrite(home, ".claude.json", "{\"mcpServers\":{\"aere\":{\"command\":\"\(Self.qaHelper)\",\"args\":[\"mcp\"],"
                    + "\"env\":{\"AERE_CLIENT_TOKEN\":\"\(key)\"}}}}")
        status = await qaConnector(home).targets()
        XCTAssertEqual(status.first(where: { $0.target == .claudeCode })?.isConnected, true)
        try qaWrite(home, ".claude.json", "{\"mcpServers\":{\"aere\":{\"command\":\"\(Self.qaHelper)\",\"args\":[\"mcp\"],"
                    + "\"env\":{\"AERE_CLIENT_TOKEN\":\"\(AgentClientTokens.newToken())\"}}}}")
        status = await qaConnector(home).targets()
        XCTAssertEqual(status.first(where: { $0.target == .claudeCode })?.isConnected, false, "a key Aere doesn't know")
        try qaWrite(home, ".claude.json", "not json at all {{{")
        status = await qaConnector(home).targets()
        XCTAssertEqual(status.first(where: { $0.target == .claudeCode })?.isConnected, false)
    }
}
