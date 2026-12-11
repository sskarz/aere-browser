@testable import Aere_Browser
import AppKit
import Foundation
import XCTest

/// (M18 Phase 3, socket-mcp QA) `aere <command>` argv edge cases through the real helper and the real parser: `--`,
/// unicode, missing and malformed arguments, bad batch / script files, 4 MiB limits, stdin.
extension AgentBridgeE2ETests {
    /// Usage mistakes exit 64, say what's wrong, and never reach a session (no card, no driver call).
    func testQAUsageErrors() async throws {
        try await startAgents()
        let bad: [[String]] = [
            ["navigate"], ["click"], ["inspect"], ["type"], ["type", "b7"], ["fill"], ["fill", "b7"], ["fill", "=x"], ["select", "b7"],
            ["key"], ["scroll"], ["scroll", "sideways"], ["scroll", "down", "--amount", "nan"], ["scroll", "down", "--amount", "inf"],
            ["scroll", "down", "--amount"], ["wait"], ["wait", "bogus"], ["wait", "time", "5", "--timeout", "soon"], ["find"],
            ["read", "--mode", "loud"], ["console", "--since", "x"], ["console", "--since", "99999999999999999999"],
            ["batch"], ["run"], ["frobnicate"], ["tabs", "--bogus"], ["tabs", "--json=1"], ["click", "b7", "--tab"],
            ["batch", "missing.json"], ["run", "missing.js"],
        ]
        for arguments in bad {
            let result = try await runCLI(arguments, timeout: 30)
            XCTAssertEqual(result.code, 64, "\(arguments): \(result.stderr) \(result.stdout)")
        }
        XCTAssertEqual(consent.shownCount, 0, "usage errors never ask the user")
        XCTAssertTrue(fake.calls.isEmpty)
        let none = try await runCLI([])
        XCTAssertEqual(none.code, 64)
        let help = try await runCLI(["help"])
        XCTAssertEqual(help.code, 0)
        XCTAssertTrue(help.stdout.contains("usage: aere"))
    }

    /// Text that starts with `--` after a `--`, unicode and emoji, empty-string arguments.
    func testQAArgumentTextEdgeCases() async throws {
        try await startAgents()
        try await grantFixtureOrigin()
        allowAlways(cliClientID, name: "x")
        _ = try await runCLI(["navigate", fixtureURL("/bridge/page").absoluteString])
        let dashes = try await runCLI(["type", "t2", "--", "--submit", "--flag"])
        XCTAssertEqual(dashes.code, 0, dashes.stderr)
        XCTAssertTrue(fake.completed.contains("type t2"), "text after -- is text")
        let unicode = try await runCLI(["find", "日本語", "🙂", "Ünïcode"])
        XCTAssertEqual(unicode.code, 0, unicode.stderr)
        XCTAssertTrue(fake.calls.contains("find 日本語 🙂 Ünïcode"), "\(fake.calls)")
        let fullWidth = try await runCLI(["click", "ｂ７"])
        XCTAssertTrue([0, 1].contains(fullWidth.code), "a strange ref is the session's to judge: \(fullWidth.stderr)")
        let empty = try await runCLI(["click", ""])
        XCTAssertTrue([0, 1].contains(empty.code), empty.stderr)
        let withEquals = try await runCLI(["fill", "t2=a=b", "t2==", "b7=--x"])
        XCTAssertEqual(withEquals.code, 0, withEquals.stderr)
        let inlineValues = try await runCLI(["read", "--mode=text", "--tab=tab-1"])
        XCTAssertTrue([0, 1].contains(inlineValues.code), inlineValues.stderr)
    }

    /// Bad batch / script files and the 4 MiB limits: the helper refuses what it shouldn't send, a big legal batch goes
    /// through, a file that would blow the 8 MiB line fails cleanly.
    func testQABatchFilesAndLimits() async throws {
        try await startAgents()
        try await grantFixtureOrigin()
        allowAlways(cliClientID, name: "x")
        _ = try await runCLI(["navigate", fixtureURL("/bridge/page").absoluteString])
        func write(_ name: String, _ text: String) throws { try text.write(to: tempHome.appendingPathComponent(name), atomically: true, encoding: .utf8) }
        for (name, text) in [("notjson.json", "{oops"), ("scalar.json", "5"), ("wrapped.json", #"{"steps":"x"}"#),
                             ("notool.json", #"[{"ref":"b7"}]"#), ("badtool.json", #"[{"tool":"teleport"}]"#),
                             ("badtype.json", #"[{"tool":"click","ref":7}]"#), ("emptyfile.json", "")] {
            try write(name, text)
            let result = try await runCLI(["batch", name])
            XCTAssertEqual(result.code, 64, "\(name): \(result.stderr)")
        }
        try write("empty.json", "[]")
        let emptyBatch = try await runCLI(["batch", "empty.json"])
        XCTAssertTrue([0, 1].contains(emptyBatch.code), "an empty batch is answered, not hung: \(emptyBatch.stderr)")
        let emptyStdin = try await runCLI(["batch", "-"], stdin: "")
        XCTAssertEqual(emptyStdin.code, 64, emptyStdin.stderr)

        // Just over 4 MiB: refused by the helper, never sent. A big legal batch (3.5 MiB of padding) works.
        try write("toobig.json", String(repeating: " ", count: 4 * 1024 * 1024 + 1))
        let tooBig = try await runCLI(["batch", "toobig.json"])
        XCTAssertEqual(tooBig.code, 64)
        XCTAssertTrue(tooBig.stderr.contains("4 MiB"), tooBig.stderr)
        try write("padded.json", #"[{"tool":"key","key":"Enter"}"# + String(repeating: " ", count: 3_500_000) + "]")
        let padded = try await runCLI(["batch", "padded.json"], timeout: 60)
        XCTAssertEqual(padded.code, 0, padded.stderr)
        XCTAssertTrue(fake.completed.contains("batch key"))
        // 4 MiB of quote characters is 8 MiB once escaped: over the wire limit, so Aere refuses the line: a clean failure.
        try write("quotes.js", String(repeating: "\"", count: 4 * 1024 * 1024))
        let quotes = try await runCLI(["run", "quotes.js"], timeout: 60)
        XCTAssertNotEqual(quotes.code, 0, "a file that escapes past 8 MiB fails")
        XCTAssertNotNil(quotes.code, "and does not hang")
        // A script that isn't UTF-8.
        try Data([0xFF, 0xFE, 0x41]).write(to: tempHome.appendingPathComponent("latin.js"))
        let latin = try await runCLI(["run", "latin.js"])
        XCTAssertEqual(latin.code, 64, latin.stderr)
        // Aere is still fine afterwards.
        let tabs = try await runCLI(["tabs"])
        XCTAssertEqual(tabs.code, 0, tabs.stderr)
    }
}
