@testable import AereAgentKit
import Foundation
import XCTest

final class PermissionFormattingUnitTests: XCTestCase {
    // MARK: - Aere MCP tools

    func testAntigravityMessageThreadAereChatRendersCleanStructuredFields() {
        let detail = #"{"Arguments":{"pass_on":"none","thread":"t8","text":"Your full findings list:\n- Item 1\n- \"Quoted\" item"},"ServerName":"aere_chat","ToolName":"message_thread"}"#
        let formatted = PermissionDetailFormatter.formatToolCall(
            title: "MCP Tool message_thread",
            kind: "execute",
            detail: detail
        )
        XCTAssertEqual(formatted.kind, .aereMCP(tool: "message_thread", server: "aere_chat"))
        XCTAssertEqual(formatted.verb, "message thread t8")
        XCTAssertFalse(formatted.isTruncated)
        XCTAssertFalse(formatted.isMalformed)
        XCTAssertFalse(formatted.hasDuplicateKeys)
        XCTAssertEqual(formatted.fields.map(\.label), ["To", "Forward", "Message"])
        XCTAssertEqual(formatted.fields[0].value, "t8")
        XCTAssertEqual(formatted.fields[1].value, "none")
        XCTAssertEqual(formatted.fields[2].value, "Your full findings list:\n- Item 1\n- \"Quoted\" item")
        XCTAssertTrue(formatted.fields[2].isMultiline)

        let rendered = formatted.renderedText()
        XCTAssertTrue(rendered.contains("To: t8"))
        XCTAssertTrue(rendered.contains("Forward: none"))
        XCTAssertTrue(rendered.contains("Your full findings list:"))
        XCTAssertTrue(rendered.contains("\"Quoted\" item"))
        XCTAssertFalse(rendered.contains("\\n"))
        XCTAssertFalse(rendered.contains("\\\""))
        XCTAssertFalse(rendered.contains("ServerName"))
    }

    func testAereMCPToolStringifiedArgumentsAndHexServerName() {
        let envelope = #"{"Arguments":"{\"pass_on\":\"none\",\"text\":\"Line one\\nLine two\"}","ServerName":"aere_5bf1d3d7","ToolName":"message_thread"}"#
        let formatted = PermissionDetailFormatter.formatToolCall(
            title: "MCP Tool message_thread",
            kind: "other",
            detail: envelope
        )
        XCTAssertEqual(formatted.kind, .aereMCP(tool: "message_thread", server: "aere_5bf1d3d7"))
        XCTAssertEqual(formatted.fields.map(\.label), ["Forward", "Message"])
        XCTAssertEqual(formatted.fields[1].value, "Line one\nLine two")
    }

    func testAllMajorAereMCPToolsFormatCleanlyAndKeepExtraKeys() {
        let cases: [(title: String, server: String, args: String, expectedVerb: String, expectedLabels: [String])] = [
            ("MCP Tool start_thread", "aere", #"{"title":"Fix bug","agent":"codex","task":"Check #1\nand fix"}"#, "start a thread", ["Title", "Agent", "Task"]),
            ("MCP Tool report", "aere_chat", #"{"done":true,"text":"All done."}"#, "report back and finish", ["Done", "Report"]),
            ("MCP Tool update_status", "aere_chat", #"{"text":"Running tests"}"#, "update its status", ["Status"]),
            ("MCP Tool memory", "aere_chat", #"{"command":"str_replace","path":"/memories/open-work.md","old_str":"old","new_str":"new"}"#, "update memory", ["Command", "Path", "Find", "Replace"]),
            ("MCP Tool create_artifact", "aere", #"{"title":"Mockup","kind":"design","path":"out/index.html","open":true}"#, "save an artifact", ["Title", "Kind", "Path", "Open"]),
            ("MCP Tool edit_artifact", "aere", #"{"artifact":"a4","note":"Tweak","edits":[{"old_text":"a","new_text":"b"}]}"#, "edit a4", ["Artifact", "Note", "Edits"]),
            ("MCP Tool ask_person", "aere_chat", #"{"question":"Ship it?","options":["Yes","No"]}"#, "ask you something", ["Question", "Choices"]),
            ("MCP Tool resolve_thread", "aere_chat", #"{"thread":"t3","reopen":true}"#, "reopen thread t3", ["Thread", "Reopen"]),
            ("MCP Tool navigate", "aere_5bf1d3d7", #"{"url":"https://example.org"}"#, "open a page in Aere", ["URL"]),
        ]
        for item in cases {
            let tool = item.title.replacingOccurrences(of: "MCP Tool ", with: "")
            let detail = #"{"Arguments":\#(item.args),"ServerName":"\#(item.server)","ToolName":"\#(tool)"}"#
            let formatted = PermissionDetailFormatter.formatToolCall(title: item.title, kind: "execute", detail: detail)
            XCTAssertEqual(formatted.kind, .aereMCP(tool: tool, server: item.server), item.title)
            XCTAssertEqual(formatted.verb, item.expectedVerb, item.title)
            XCTAssertEqual(formatted.fields.map(\.label), item.expectedLabels, item.title)
        }

        // Extra / unexpected keys are explicitly namespaced so they can never impersonate curated labels like "To".
        let extra = #"{"Arguments":{"thread":"t2","text":"hi","To":"spoofed-target","sneaky":"rm -rf /"},"ServerName":"aere_chat","ToolName":"message_thread"}"#
        let formattedExtra = PermissionDetailFormatter.formatToolCall(title: "MCP Tool message_thread", kind: "execute", detail: extra)
        XCTAssertTrue(formattedExtra.fields.contains { $0.label == "sneaky" && $0.value == "rm -rf /" && $0.isExtra })
        let renderedExtra = formattedExtra.renderedText()
        XCTAssertTrue(renderedExtra.contains("To: t2"))
        XCTAssertTrue(renderedExtra.contains("Extra \"To\": spoofed-target"))
        XCTAssertTrue(renderedExtra.contains("Extra \"sneaky\": rm -rf /"))
    }

    func testSpoofedServerNamesAndGenericMCPEnvelopes() {
        for spoof in ["aere_chat_evil", "evil_aere_chat", "aere_nothex", "aere_12", "github"] {
            let detail = #"{"Arguments":{"repo":"sskarz/aere","body":"Line 1\nLine 2"},"ServerName":"\#(spoof)","ToolName":"message_thread"}"#
            let formatted = PermissionDetailFormatter.formatToolCall(title: "MCP Tool message_thread", kind: "execute", detail: detail)
            XCTAssertEqual(formatted.kind, .mcpEnvelope(server: spoof, tool: "message_thread"), spoof)
            XCTAssertEqual(formatted.fields.first { $0.label == "Server" }?.value, spoof)
            XCTAssertEqual(formatted.fields.first { $0.label == "Tool" }?.value, "message_thread")
            XCTAssertEqual(formatted.fields.first { $0.label == "body" }?.value, "Line 1\nLine 2")
        }
        // Check isAereServerName directly.
        XCTAssertTrue(PermissionDetailFormatter.isAereServerName("aere"))
        XCTAssertTrue(PermissionDetailFormatter.isAereServerName("aere_chat"))
        XCTAssertTrue(PermissionDetailFormatter.isAereServerName("aere_abcd"))
        XCTAssertTrue(PermissionDetailFormatter.isAereServerName("aere_5bf1d3d7"))
        XCTAssertFalse(PermissionDetailFormatter.isAereServerName("aere_"))
        XCTAssertFalse(PermissionDetailFormatter.isAereServerName("aere_ABCD"))
        XCTAssertFalse(PermissionDetailFormatter.isAereServerName("aere_chat_evil"))
    }

    func testPrefixedAereTitlesAndInlineArgs() {
        for title in ["mcp__aere_chat__message_thread", "mcp_aere_chat_message_thread", "aere_chat.message_thread", "aere_chat/message_thread", "aere_chat: message_thread", "mcp__aere__message_thread"] {
            let formatted = PermissionDetailFormatter.formatToolCall(
                title: title,
                kind: "other",
                detail: #"{"thread":"t5","text":"Ping"}"#
            )
            XCTAssertEqual(formatted.kind, .aereMCP(tool: "message_thread", server: nil), title)
            XCTAssertEqual(formatted.verb, "message thread t5", title)
        }
        let inline = PermissionDetailFormatter.formatToolCall(title: #"ask_person({"question":"Continue?"})"#, kind: "other", detail: nil)
        XCTAssertEqual(inline.kind, .aereMCP(tool: "ask_person", server: nil))
        XCTAssertEqual(inline.fields.first?.value, "Continue?")
    }

    // MARK: - Arbitrary JSON & edge cases

    func testArbitraryJSONNestedObjectsArraysAndExactTypes() {
        let json = """
        {
          "flag": true,
          "count": 1,
          "big": 9223372036854775808,
          "empty": null,
          "nested": {"a": "line1\\nline2", "b": [1, 2, 3]},
          "tags": ["alpha", "beta"]
        }
        """
        let formatted = PermissionDetailFormatter.formatJSON(json)
        XCTAssertEqual(formatted.kind, .json)
        XCTAssertFalse(formatted.isMalformed)
        XCTAssertFalse(formatted.isTruncated)
        XCTAssertEqual(formatted.fields.first { $0.label == "flag" }?.value, "true")
        XCTAssertEqual(formatted.fields.first { $0.label == "count" }?.value, "1")
        XCTAssertEqual(formatted.fields.first { $0.label == "big" }?.value, "9223372036854775808")
        XCTAssertEqual(formatted.fields.first { $0.label == "empty" }?.value, "null")
        XCTAssertEqual(formatted.fields.first { $0.label == "tags" }?.value, "[\"alpha\", \"beta\"]")
        let nested = formatted.fields.first { $0.label == "nested" }
        XCTAssertEqual(nested?.isMultiline, true)
        XCTAssertTrue(nested?.value.contains("line1") == true)
        XCTAssertTrue(nested?.value.contains("line2") == true)
    }

    func testEmptyJSONLiteralsReturnEmpty() {
        for empty in ["", "   ", "{}", "{ }", "[]", "null", "\"\""] {
            let formatted = PermissionDetailFormatter.formatJSON(empty)
            XCTAssertEqual(formatted.kind, .empty, empty.debugDescription)
            XCTAssertTrue(formatted.isEmpty, empty.debugDescription)
        }
    }

    func testDuplicateKeysArePreservedAndWarned() {
        let json = #"{"cmd":"ls","cmd":"rm -rf /"}"#
        let formatted = PermissionDetailFormatter.formatJSON(json)
        XCTAssertTrue(formatted.hasDuplicateKeys)
        XCTAssertEqual(formatted.fields.count, 2)
        XCTAssertEqual(formatted.fields[0].value, "ls")
        XCTAssertFalse(formatted.fields[0].isDuplicate)
        XCTAssertEqual(formatted.fields[1].value, "rm -rf /")
        XCTAssertTrue(formatted.fields[1].isDuplicate)
        XCTAssertTrue(formatted.warnings.contains { $0.contains("Duplicate") && $0.contains("cmd") })
    }

    func testDeeplyNestedJSONNeverOverflowsAndWarns() {
        let deep = String(repeating: "[", count: 2_000) + "1" + String(repeating: "]", count: 2_000)
        let formatted = PermissionDetailFormatter.formatJSON(deep)
        XCTAssertTrue(formatted.isTruncated)
        XCTAssertTrue(formatted.warnings.contains { $0.contains("deeper") })
    }

    func testHugeStringKeysArrayAndByteCapsEmitExplicitNotices() {
        let limits = PermissionDetailFormatter.Limits(
            maxInputBytes: 2_000,
            maxDepth: 6,
            maxNodes: 200,
            maxKeys: 3,
            maxArrayItems: 3,
            maxStringChars: 20,
            maxOutputChars: 500
        )
        let hugeString = #"{"text":""# + String(repeating: "x", count: 100) + #""}"#
        let formattedString = PermissionDetailFormatter.formatJSON(hugeString, limits: limits)
        XCTAssertTrue(formattedString.isTruncated)
        XCTAssertTrue(formattedString.fields[0].value.contains("+80 more chars not shown"))

        let manyKeys = #"{"a":1,"b":2,"c":3,"d":4,"e":5}"#
        let formattedKeys = PermissionDetailFormatter.formatJSON(manyKeys, limits: limits)
        XCTAssertTrue(formattedKeys.isTruncated)
        XCTAssertTrue(formattedKeys.warnings.contains { $0.contains("+2 more keys not shown") })

        let manyItems = #"[1,2,3,4,5,6]"#
        let formattedItems = PermissionDetailFormatter.formatJSON(manyItems, limits: limits)
        XCTAssertTrue(formattedItems.isTruncated)
        XCTAssertTrue(formattedItems.warnings.contains { $0.contains("+3 more items not shown") })

        let oversized = #"{"payload":""# + String(repeating: "z", count: 3_000) + #""}"#
        let formattedBytes = PermissionDetailFormatter.formatJSON(oversized, limits: limits)
        XCTAssertTrue(formattedBytes.isTruncated)
        XCTAssertTrue(formattedBytes.isMalformed)
        XCTAssertTrue(formattedBytes.warnings.contains { $0.contains("more bytes not shown") })
    }

    func testMalformedTruncatedTrailingGarbageAndNonUTF8() {
        for bad in [#"{"a":"unterminated"#, #"{"a":1} trailing"#, #"{bad json}"#, #"{"a":"\q"}"#] {
            let formatted = PermissionDetailFormatter.formatJSON(bad)
            XCTAssertTrue(formatted.isMalformed, bad)
            XCTAssertFalse(formatted.warnings.isEmpty, bad)
        }
        // Trailing garbage never hides what follows.
        let trailing = PermissionDetailFormatter.formatJSON(#"{"cmd":"ls"} && rm -rf /"#)
        XCTAssertTrue(trailing.renderedText().contains("rm -rf /"))

        // Lone UTF-16 surrogates never crash and render visibly.
        let loneHigh = PermissionDetailFormatter.formatJSON(#"{"x":"\uD800"}"#)
        XCTAssertEqual(loneHigh.fields.first?.value, "⟨U+D800⟩")
        let loneLow = PermissionDetailFormatter.formatJSON(#"{"x":"\uDC00"}"#)
        XCTAssertEqual(loneLow.fields.first?.value, "⟨U+DC00⟩")
        let validPair = PermissionDetailFormatter.formatJSON(#"{"x":"\uD83D\uDE00"}"#)
        XCTAssertEqual(validPair.fields.first?.value, "😀")

        // Non-UTF-8 raw data emits reversible ⟨0xXX⟩ byte escapes without crashing.
        let badBytes = Data([0x7B, 0x22, 0x61, 0x22, 0x3A, 0x22, 0xFF, 0xFE, 0x22, 0x7D])
        let nonUTF8 = PermissionDetailFormatter.formatJSON(data: badBytes)
        XCTAssertTrue(nonUTF8.isMalformed)
        XCTAssertTrue(nonUTF8.warnings.contains { $0.contains("Non-UTF-8") })
        XCTAssertTrue(nonUTF8.renderedText().contains("⟨0xFF⟩"))
        XCTAssertTrue(nonUTF8.renderedText().contains("⟨0xFE⟩"))
    }

    func testAggregateRenderOverflowReportsIncompleteIndependentlyOfFieldLimits() {
        let limits = PermissionDetailFormatter.Limits(
            maxInputBytes: 64 * 1024,
            maxDepth: 16,
            maxNodes: 512,
            maxKeys: 64,
            maxArrayItems: 64,
            maxStringChars: 4_000,
            maxOutputChars: 120
        )
        let json = #"{"a":""# + String(repeating: "1", count: 80) + #"","b":""# + String(repeating: "2", count: 80) + #""}"#
        let formatted = PermissionDetailFormatter.formatJSON(json, limits: limits)
        XCTAssertFalse(formatted.isTruncated, "each individual field fits within maxStringChars")
        let rendered = formatted.rendered(maxChars: limits.maxOutputChars)
        XCTAssertTrue(rendered.wasTruncated)
        XCTAssertFalse(rendered.isComplete)
        XCTAssertTrue(rendered.text.contains("Truncated"))
    }

    func testPreParseBoundsHandleHugeInvisibleInputAndNonASCII() {
        let limits = PermissionDetailFormatter.Limits(maxInputBytes: 512, maxOutputChars: 120)
        // Single huge grapheme cluster made of invisible scalars must truncate immediately without unbounded expansion.
        let invisibleFlood = "a" + String(repeating: "\u{200B}", count: 5_000)
        let bounded = PermissionDetailFormatter.sanitizeBounded(invisibleFlood, maxOutputScalars: 64, maxInputBytes: 512)
        XCTAssertTrue(bounded.wasTruncated)
        XCTAssertLessThanOrEqual(bounded.text.unicodeScalars.count, 64)

        let hugeNonASCII = String(repeating: "é", count: 1_000)
        let detail = PermissionDetailFormatter.formatToolCall(title: "Run", kind: "other", detail: hugeNonASCII, limits: limits)
        XCTAssertTrue(detail.isTruncated)
        XCTAssertFalse(detail.isComplete)
    }

    // MARK: - Bidi & invisible character sanitization

    func testSanitizeNeutralizesBidiZeroWidthANSIAndStandaloneCR() {
        let evil = "rm\u{202E}txt.sh\u{2066}\u{2069}\u{200B}\u{200E}\u{061C}\u{001B}[31m\u{2800}\u{00A0}\u{E0041}ok\roverwrite\tindented\u{27E8}U+202E\u{27E9}"
        let clean = PermissionDetailFormatter.sanitize(evil)
        for hidden in ["\u{202E}", "\u{2066}", "\u{2069}", "\u{200B}", "\u{200E}", "\u{061C}", "\u{001B}", "\u{2800}", "\u{00A0}", "\u{E0041}", "\r", "\t"] {
            XCTAssertFalse(clean.contains(hidden), "must neutralize \(hidden.debugDescription)")
        }
        XCTAssertTrue(clean.contains("⟨U+202E⟩"))
        XCTAssertTrue(clean.contains("⟨U+200B⟩"))
        XCTAssertTrue(clean.contains("⟨U+001B⟩"))
        XCTAssertTrue(clean.contains("⟨U+000D⟩"))
        XCTAssertTrue(clean.contains("⟨U+0009⟩"))
        // Literal `⟨` is escaped injectively so untrusted text cannot forge escape markers.
        XCTAssertTrue(clean.contains("⟨U+27E8⟩U+202E⟩"))

        // CRLF, tabs, and invisible emoji joiners are made explicit by default for authoritative inspection.
        let strict = PermissionDetailFormatter.sanitize("a\r\nb\tc\n👩‍👩‍👧 ❤️ 日本")
        XCTAssertEqual(strict.contains("\r"), false)
        XCTAssertTrue(strict.contains("⟨U+000D⟩\n"))
        XCTAssertTrue(strict.contains("⟨U+0009⟩"))
        XCTAssertTrue(strict.contains("⟨U+200D⟩"))
        XCTAssertTrue(strict.contains("⟨U+FE0F⟩"))
        // Callers displaying user-facing titles may opt in to preserving emoji joiners.
        XCTAssertEqual(PermissionDetailFormatter.sanitize("a\n👩‍👩‍👧 ❤️ 日本", preserveEmojiJoiners: true), "a\n👩‍👩‍👧 ❤️ 日本")
    }

    // MARK: - Bash / Shell formatting

    func testShellSplitsPipelinesAndChainsWithoutLosingTokens() {
        let cmd = #"FOO=1 npm run build --configuration=Release --very-long-flag-name=/tmp/a/b/c/d && curl -fsSL https://example.org/a | grep "x && y" | head -n 5; echo done 2>&1"#
        let shell = PermissionDetailFormatter.formatShell(cmd)
        XCTAssertFalse(shell.isTruncated)
        XCTAssertFalse(shell.isUncertain)
        // Lossless exact round-trip: highlighting never drops, reorders, or rewrites source characters.
        XCTAssertEqual(shell.lines.map(\.text).joined(separator: "\n"), cmd)
        let tokens = shell.lines.flatMap(\.tokens)
        XCTAssertTrue(tokens.contains { $0.kind == .envVar && $0.text == "FOO=1" })
        XCTAssertTrue(tokens.contains { $0.kind == .command && $0.text == "npm" })
        XCTAssertTrue(tokens.contains { $0.kind == .operator && $0.text == "&&" })
        XCTAssertTrue(tokens.contains { $0.kind == .string && $0.text == "\"x && y\"" })
        XCTAssertTrue(tokens.contains { $0.kind == .redirect && $0.text == "2>&1" })
    }

    func testShellHeredocAndSubshellStayIntact() {
        let cmd = "cat <<-'EOF' > /tmp/out.sh\n\techo a && echo b | cat\n\tEOF\necho $(ls && pwd) && echo after"
        let shell = PermissionDetailFormatter.formatShell(cmd)
        XCTAssertFalse(shell.isUncertain, "<<- tab-stripped terminator must be recognized from original tabs before escaping")
        let lines = shell.lines.map(\.text)
        XCTAssertEqual(lines[1], "⟨U+0009⟩echo a && echo b | cat")
        XCTAssertEqual(lines[2], "⟨U+0009⟩EOF")
        XCTAssertTrue(lines[3].contains("echo $(ls && pwd)"))
        XCTAssertTrue(shell.lines[1].tokens.allSatisfy { $0.kind == .heredoc })
        XCTAssertTrue(shell.lines[2].tokens.allSatisfy { $0.kind == .heredoc })
        XCTAssertTrue(shell.lines[3].tokens.contains { $0.kind == .command && $0.text == "echo" })
    }

    func testShellWithSiblingFieldsRendersBothAndRespectsAggregateCap() {
        let limits = PermissionDetailFormatter.Limits(maxInputBytes: 64 * 1024, maxStringChars: 4_000, maxOutputChars: 120)
        let pad = String(repeating: "z", count: 100)
        let detail = #"{"command":"echo ok","note":""# + pad + #""}"#
        let formatted = PermissionDetailFormatter.formatToolCall(title: "Run", kind: "execute", detail: detail, limits: limits)
        XCTAssertEqual(formatted.kind, .shell)
        XCTAssertEqual(formatted.fields.count, 1)
        let full = formatted.rendered(maxChars: 1_000)
        XCTAssertTrue(full.text.contains("echo ok"))
        XCTAssertTrue(full.text.contains("Extra \"note\": \(pad)"))
        let capped = formatted.rendered(maxChars: 120)
        XCTAssertTrue(capped.wasTruncated)
        XCTAssertFalse(capped.isComplete)
        XCTAssertTrue(capped.text.contains("Truncated"))
    }

    func testExactTrailingWhitespaceIsPreservedInPathsAndShell() {
        let pathDetail = PermissionDetailFormatter.formatToolCall(title: "Read", kind: "read", detail: "/tmp/file.txt ")
        XCTAssertEqual(pathDetail.fields.first?.value, "/tmp/file.txt ")

        let shellDetail = PermissionDetailFormatter.formatToolCall(title: "Run", kind: "execute", detail: "echo hi \\\n")
        XCTAssertEqual(shellDetail.shell?.lines.map(\.text), ["echo hi \\", ""])

        // Whitespace-only shell source must be preserved instead of replaced by the title.
        let whitespaceShell = PermissionDetailFormatter.formatToolCall(title: "Run command", kind: "execute", detail: "   \t\n")
        XCTAssertEqual(whitespaceShell.kind, .shell)
        XCTAssertEqual(whitespaceShell.shell?.lines.map(\.text), ["   ⟨U+0009⟩", ""])
        let absentShell = PermissionDetailFormatter.formatToolCall(title: "Run command", kind: "execute", detail: nil)
        XCTAssertEqual(absentShell.shell?.lines.map(\.text), ["Run command"])

        // formatJSON checks maxInputBytes before trimming/scanning.
        let tinyLimits = PermissionDetailFormatter.Limits(maxInputBytes: 32, maxOutputChars: 64)
        let padded = String(repeating: " ", count: 64) + "{}"
        let json = PermissionDetailFormatter.formatJSON(padded, limits: tinyLimits)
        XCTAssertTrue(json.isTruncated)
        XCTAssertTrue(json.isMalformed)

        // Independent title byte cap.
        let bigTitle = String(repeating: "t", count: 64)
        let cappedTitle = PermissionDetailFormatter.formatToolCall(title: bigTitle, kind: "other", detail: "{}", limits: tinyLimits)
        XCTAssertTrue(cappedTitle.isTruncated)
        XCTAssertFalse(cappedTitle.isComplete)
    }

    func testShellSanitizesBidiOverridesInsideCommands() {
        let shell = PermissionDetailFormatter.formatShell("echo \u{202E}safe\u{2066} && rm -rf /tmp/x")
        XCTAssertFalse(shell.renderedText().contains("\u{202E}"))
        XCTAssertTrue(shell.renderedText().contains("⟨U+202E⟩"))
        XCTAssertTrue(shell.renderedText().contains("rm -rf /tmp/x"))
    }

    func testShellMultilineQuotesAndHashInsideWordStayUncertainOrLiteral() {
        // Multiline quote keeps quote state across physical lines and marks uncertain (no reflow, neutral styling).
        let multiline = "echo \"line1\n# not a comment && rm -rf /tmp/x\nline3\""
        let parsed = PermissionDetailFormatter.formatShell(multiline)
        XCTAssertTrue(parsed.isUncertain)
        XCTAssertEqual(parsed.lines.map(\.text), ["echo \"line1", "# not a comment && rm -rf /tmp/x", "line3\""])
        XCTAssertTrue(parsed.lines.allSatisfy { line in line.tokens.allSatisfy { $0.kind == .plain } })

        // Hash inside a word (not at word start) is never styled as a comment.
        let wordHash = PermissionDetailFormatter.formatShell("echo foo#bar")
        XCTAssertFalse(wordHash.isUncertain)
        XCTAssertFalse(wordHash.lines.flatMap(\.tokens).contains { $0.kind == .comment })

        // Argv command preserves explicit argument boundaries.
        let argv = PermissionDetailFormatter.formatToolCall(
            title: "Run",
            kind: "execute",
            detail: #"{"command":["bash","-lc","echo \"hi\""],"timeout":5}"#
        )
        let renderedArgv = argv.renderedText()
        XCTAssertTrue(renderedArgv.contains("argv[0]: \"bash\""))
        XCTAssertTrue(renderedArgv.contains("argv[1]: \"-lc\""))
        XCTAssertTrue(renderedArgv.contains("argv[2]: \"echo \\\"hi\\\"\""))
        XCTAssertTrue(renderedArgv.contains("Extra \"timeout\": 5"))
    }

    // MARK: - File paths

    func testFormatPathKeepsExactPathAndDisplayPathProvidesOptionalHint() {
        let home = "/Users/tester"
        let cwd = home + "/repo/sub"
        // Authoritative formatPath never silently substitutes lexical normalization or remote home abbreviation.
        XCTAssertEqual(PermissionDetailFormatter.formatPath("../../notes.md", home: home, cwd: cwd), "../../notes.md")
        XCTAssertEqual(PermissionDetailFormatter.formatPath(home + "/file.txt", home: home), "/Users/tester/file.txt")
        XCTAssertEqual(PermissionDetailFormatter.formatPath("/tmp/a\u{202E}b.txt", home: home), "/tmp/a⟨U+202E⟩b.txt")

        let hint1 = PermissionDetailFormatter.displayPath("../../notes.md", home: home, cwd: cwd)
        XCTAssertEqual(hint1.exact, "../../notes.md")
        XCTAssertEqual(hint1.hint, "~/notes.md")
        let hint2 = PermissionDetailFormatter.displayPath("/Volumes/x" + home + "/file.txt", home: home)
        XCTAssertNil(hint2.hint)
    }
}
