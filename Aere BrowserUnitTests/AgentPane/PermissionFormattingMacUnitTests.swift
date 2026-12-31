@testable import Aere_Browser
import AereAgentKit
import AppKit
import XCTest

@MainActor
final class PermissionFormattingMacUnitTests: AereUnitTestCase {
    private let options = [
        AgentChatPermissionRequest.Option(id: "allow", name: "Allow once", kind: "allow_once"),
        AgentChatPermissionRequest.Option(id: "deny", name: "Don't allow", kind: "reject_once"),
    ]

    func testAntigravityMessageThreadCardRendersPrettyFieldsWithoutRawJSON() {
        let detail = #"{"Arguments":{"pass_on":"none","thread":"t8","text":"Your full findings list:\n- Finding 1\n- \"Quoted\""},"ServerName":"aere_chat","ToolName":"message_thread"}"#
        let call = AgentChatToolCall(id: "m1", title: "MCP Tool message_thread", kind: "execute", status: .pending, detail: detail)
        let card = AgentPanePermissionCard(request: AgentChatPermissionRequest(id: "p1", toolCall: call, options: options), agentName: "Antigravity")
        card.frame = card.frame(over: NSRect(x: 0, y: 0, width: 420, height: 480))
        card.layoutSubtreeIfNeeded()

        XCTAssertEqual(card.detailMaximumNumberOfLines, 0, "rich detail scrolls instead of clipping")
        let shown = card.detailDisplayedText
        XCTAssertTrue(shown.contains("To: t8"), shown)
        XCTAssertTrue(shown.contains("Forward: none"), shown)
        XCTAssertTrue(shown.contains("Your full findings list:"), shown)
        XCTAssertTrue(shown.contains("\"Quoted\""), shown)
        XCTAssertFalse(shown.contains("\\n"), shown)
        XCTAssertFalse(shown.contains("ServerName"), shown)

        // Zoom scaling keeps attributed detail intact.
        card.style.scale = 1.3
        card.resize()
        XCTAssertTrue(card.detailDisplayedText.contains("To: t8"))
    }

    func testShellPipelineCardFormatsMultiLineWithoutDroppingArguments() {
        let detail = #"{"command":"FOO=1 npm run build && curl -s https://example.org | grep ok; echo end","timeout":30}"#
        let call = AgentChatToolCall(id: "s1", title: "Run build", kind: "execute", status: .pending, detail: detail)
        let card = AgentPanePermissionCard(request: AgentChatPermissionRequest(id: "p2", toolCall: call, options: options), agentName: "Codex")
        card.frame = card.frame(over: NSRect(x: 0, y: 0, width: 420, height: 480))
        card.layoutSubtreeIfNeeded()

        let shown = card.detailDisplayedText
        XCTAssertTrue(shown.contains("FOO=1 npm run build && curl -s https://example.org | grep ok; echo end"), shown)
        XCTAssertTrue(shown.contains("Extra \"timeout\": 30"), shown)
        XCTAssertEqual(card.detailMaximumNumberOfLines, 0)
        XCTAssertTrue(card.buttons.contains { $0.option.kind == "allow_once" })
    }

    func testOriginalToggleShowsCompleteEscapedOriginalAndShortEscapedJSONUsesRichView() {
        let detail = #"{"msg":"hi\u202Eworld"}"#
        let call = AgentChatToolCall(id: "esc1", title: "ShortTool", kind: "other", status: .pending, detail: detail)
        let card = AgentPanePermissionCard(request: AgentChatPermissionRequest(id: "p-esc", toolCall: call, options: options), agentName: "Codex")
        card.frame = card.frame(over: NSRect(x: 0, y: 0, width: 420, height: 480))
        card.layoutSubtreeIfNeeded()

        XCTAssertEqual(card.detailMaximumNumberOfLines, 0, "short JSON with escapes must use scrollable decoded view")
        XCTAssertTrue(card.detailDisplayedText.contains("\"msg\": hi⟨U+202E⟩world"), card.detailDisplayedText)
        let toggle = card.rawToggleButton
        XCTAssertNotNil(toggle)
        XCTAssertEqual(toggle?.title, "Original")
        card.toggleOriginalPressed()
        XCTAssertTrue(card.isShowingOriginal)
        XCTAssertEqual(toggle?.title, "Formatted")
        XCTAssertEqual(card.detailDisplayedText, detail)
    }

    func testDuplicateKeyAndBidiJSONShowsWarningsNeutralizesOverridesAndWithholdsAllow() {
        let detail = #"{"cmd":"echo ok","cmd":"rm -rf /tmp/\u202Eevil","note":"line1\nline2"}"#
        let call = AgentChatToolCall(id: "j1", title: "CustomTool", kind: "other", status: .pending, detail: detail)
        let card = AgentPanePermissionCard(request: AgentChatPermissionRequest(id: "p3", toolCall: call, options: options), agentName: "Claude Code")
        card.frame = card.frame(over: NSRect(x: 0, y: 0, width: 420, height: 480))
        card.layoutSubtreeIfNeeded()

        let shown = card.detailDisplayedText
        XCTAssertFalse(shown.contains("\u{202E}"), shown)
        XCTAssertTrue(shown.contains("⟨U+202E⟩"), shown)
        XCTAssertTrue(shown.contains("Duplicate"), shown)
        XCTAssertTrue(shown.contains("rm -rf /tmp/"), shown)
        XCTAssertTrue(shown.contains("line1"), shown)
        XCTAssertTrue(shown.contains("line2"), shown)
        XCTAssertFalse(card.buttons.contains { $0.option.kind.hasPrefix("allow") }, "ambiguous duplicate keys must withhold Allow")
        XCTAssertTrue(card.buttons.contains { $0.option.kind == "reject_once" })
    }

    func testAggregateOverflowWithholdsAllowOnMacCard() {
        let fields = (0..<5).map { "\"f\($0)\":\"" + String(repeating: "a", count: 3_500) + "\"" }.joined(separator: ",")
        let call = AgentChatToolCall(id: "ov1", title: "BigTool", kind: "other", status: .pending, detail: "{\(fields)}")
        let card = AgentPanePermissionCard(request: AgentChatPermissionRequest(id: "p4", toolCall: call, options: options), agentName: "Codex")
        card.frame = card.frame(over: NSRect(x: 0, y: 0, width: 420, height: 480))
        card.layoutSubtreeIfNeeded()

        XCTAssertFalse(card.buttons.contains { $0.option.kind.hasPrefix("allow") }, "display-clipped payload must withhold Allow")
        XCTAssertTrue(card.buttons.contains { $0.option.kind == "reject_once" })
    }

    func testOversizedPlanAndHeldCardsBoundBeforeLegacyParsingAndWithholdAllow() {
        let oversized = String(repeating: "p", count: PermissionDetailFormatter.Limits.default.maxInputBytes + 32)
        var planCall = AgentChatToolCall(
            id: "plan-ov",
            title: "Approve Plan",
            kind: "switch_mode",
            status: .pending,
            detail: #"{"note":""# + oversized + #""}"#
        )
        planCall.plan = "# Plan\n\n1. Safe step"
        let planCard = AgentPanePermissionCard(request: AgentChatPermissionRequest(id: "pp1", toolCall: planCall, options: options), agentName: "Claude Code")
        planCard.frame = planCard.frame(over: NSRect(x: 0, y: 0, width: 420, height: 480))
        planCard.layoutSubtreeIfNeeded()
        XCTAssertNil(planCard.planView, "oversized plan detail must skip unbounded plan view creation")
        XCTAssertFalse(planCard.buttons.contains { $0.option.kind.hasPrefix("allow") })
        XCTAssertTrue(planCard.buttons.contains { $0.option.kind == "reject_once" })
        XCTAssertTrue(planCard.detailDisplayedText.contains("can’t be allowed here"), planCard.detailDisplayedText)

        var bigPlanOnly = AgentChatToolCall(id: "plan-ov2", title: "Approve Plan", kind: "switch_mode", status: .pending, detail: "{}")
        bigPlanOnly.plan = oversized
        let bigPlanCard = AgentPanePermissionCard(request: AgentChatPermissionRequest(id: "pp2", toolCall: bigPlanOnly, options: options), agentName: "Claude Code")
        bigPlanCard.frame = bigPlanCard.frame(over: NSRect(x: 0, y: 0, width: 420, height: 480))
        bigPlanCard.layoutSubtreeIfNeeded()
        XCTAssertNil(bigPlanCard.planView)
        XCTAssertFalse(bigPlanCard.buttons.contains { $0.option.kind.hasPrefix("allow") })
        XCTAssertTrue(bigPlanCard.buttons.contains { $0.option.kind == "reject_once" })

        var bigTitlePlan = AgentChatToolCall(id: "plan-ov3", title: String(repeating: "t", count: 5_000), kind: "switch_mode", status: .pending, detail: "{}")
        bigTitlePlan.plan = "# Small plan"
        let bigTitlePlanCard = AgentPanePermissionCard(request: AgentChatPermissionRequest(id: "pp3", toolCall: bigTitlePlan, options: options), agentName: "Claude Code")
        bigTitlePlanCard.frame = bigTitlePlanCard.frame(over: NSRect(x: 0, y: 0, width: 420, height: 480))
        bigTitlePlanCard.layoutSubtreeIfNeeded()
        XCTAssertFalse(bigTitlePlanCard.buttons.contains { $0.option.kind.hasPrefix("allow") }, "truncated plan title must withhold Allow even when planView exists")
        XCTAssertTrue(bigTitlePlanCard.buttons.contains { $0.option.kind == "reject_once" })

        let heldCall = AgentChatToolCall(
            id: "held-ov",
            title: "Run command",
            kind: "execute",
            status: .pending,
            detail: String(repeating: " ", count: PermissionDetailFormatter.Limits.default.maxInputBytes + 32) + "{}"
        )
        var heldRequest = AgentChatPermissionRequest(id: "ph1", toolCall: heldCall, options: options)
        heldRequest.isHeld = true
        let heldCard = AgentPanePermissionCard(
            request: heldRequest,
            agentName: "Codex"
        )
        heldCard.frame = heldCard.frame(over: NSRect(x: 0, y: 0, width: 420, height: 480))
        heldCard.layoutSubtreeIfNeeded()
        XCTAssertFalse(heldCard.buttons.contains { $0.option.kind.hasPrefix("allow") })
        XCTAssertTrue(heldCard.buttons.contains { $0.option.kind == "reject_once" })
        XCTAssertTrue(heldCard.detailDisplayedText.contains("can’t be allowed here"), heldCard.detailDisplayedText)
    }

    func testLongSingleFieldJSONAndTrailingWhitespacePathUseScrollableInspector() {
        let longNote = String(repeating: "x", count: 320)
        let jsonDetail = #"{"note":""# + longNote + #""}"#
        let jsonCall = AgentChatToolCall(id: "lf1", title: "SaveNote", kind: "other", status: .pending, detail: jsonDetail)
        let jsonCard = AgentPanePermissionCard(request: AgentChatPermissionRequest(id: "pj1", toolCall: jsonCall, options: options), agentName: "Codex")
        jsonCard.frame = jsonCard.frame(over: NSRect(x: 0, y: 0, width: 420, height: 480))
        jsonCard.layoutSubtreeIfNeeded()
        XCTAssertEqual(jsonCard.detailMaximumNumberOfLines, 0, "long single-field JSON must use scrollable view instead of 240-char compact summary")
        XCTAssertTrue(jsonCard.detailDisplayedText.contains(longNote), jsonCard.detailDisplayedText)
        let jsonToggle = jsonCard.rawToggleButton
        XCTAssertNotNil(jsonToggle)
        jsonCard.toggleOriginalPressed()
        XCTAssertEqual(jsonCard.detailDisplayedText, jsonDetail)

        let pathDetail = "/tmp/file.txt "
        let pathCall = AgentChatToolCall(id: "tp1", title: "Read file", kind: "read", status: .pending, detail: pathDetail)
        let pathCard = AgentPanePermissionCard(request: AgentChatPermissionRequest(id: "pp-ws", toolCall: pathCall, options: options), agentName: "Codex")
        pathCard.frame = pathCard.frame(over: NSRect(x: 0, y: 0, width: 420, height: 480))
        pathCard.layoutSubtreeIfNeeded()
        XCTAssertEqual(pathCard.detailMaximumNumberOfLines, 0, "plain path with trailing whitespace must use scrollable inspector")
        XCTAssertTrue(pathCard.detailDisplayedText.hasSuffix(pathDetail), "trailing whitespace must be preserved: \(String(reflecting: pathCard.detailDisplayedText))")
        let pathToggle = pathCard.rawToggleButton
        XCTAssertNotNil(pathToggle)
        pathCard.toggleOriginalPressed()
        XCTAssertEqual(pathCard.detailDisplayedText, pathDetail)
    }

    func testShortCardWithSub200BytePayloadUsesScrollableInspector() {
        let narrowRoom = NSRect(x: 0, y: 0, width: 240, height: 210)

        let compactJSONValue = String(repeating: "segment ", count: 18) + "end"
        let compactJSON = #"{"note":""# + compactJSONValue + #""}"#
        XCTAssertLessThan(compactJSON.utf8.count, 200)
        let jsonCall = AgentChatToolCall(id: "sc1", title: "Save", kind: "other", status: .pending, detail: compactJSON)
        let jsonCard = AgentPanePermissionCard(request: AgentChatPermissionRequest(id: "psc1", toolCall: jsonCall, options: options), agentName: "Codex")
        jsonCard.frame = jsonCard.frame(over: narrowRoom)
        jsonCard.layoutSubtreeIfNeeded()
        XCTAssertEqual(jsonCard.detailMaximumNumberOfLines, 0, "sub-200-byte JSON must still scroll in a narrow, short card")
        XCTAssertTrue(jsonCard.detailDisplayedText.contains(compactJSONValue), jsonCard.detailDisplayedText)
        XCTAssertNotNil(jsonCard.rawToggleButton)
        jsonCard.toggleOriginalPressed()
        XCTAssertEqual(jsonCard.detailDisplayedText, compactJSON)

        let compactPlain = String(repeating: "word ", count: 32) + "tail"
        XCTAssertLessThan(compactPlain.count, 240)
        let plainCall = AgentChatToolCall(id: "sc2", title: "Check", kind: "other", status: .pending, detail: compactPlain)
        let plainCard = AgentPanePermissionCard(request: AgentChatPermissionRequest(id: "psc2", toolCall: plainCall, options: options), agentName: "Codex")
        plainCard.frame = plainCard.frame(over: narrowRoom)
        plainCard.layoutSubtreeIfNeeded()
        XCTAssertEqual(plainCard.detailMaximumNumberOfLines, 0, "sub-240-char plain payload must still scroll in a narrow, short card")
        XCTAssertTrue(plainCard.detailDisplayedText.contains(compactPlain), plainCard.detailDisplayedText)
        XCTAssertNotNil(plainCard.rawToggleButton)
        plainCard.toggleOriginalPressed()
        XCTAssertEqual(plainCard.detailDisplayedText, compactPlain)
    }
}
