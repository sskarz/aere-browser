//
//  Beta60UXKitTests.swift
//  AereAgentKitTests
//
//  Pure Swift tests for shared Beta 60 UX models (`AgentMessageReply`, `PermissionHistory`, `AwaySummary`).
//

@testable import AereAgentKit
import Foundation
import XCTest

final class Beta60UXKitTests: XCTestCase {
    // MARK: - AgentMessageReply (a6 Option A)

    func testReplyCleanClampsWhitespaceAndLength() {
        XCTAssertEqual(AgentMessageReply.clean("  hello\n\tworld  "), "hello world")
        let long = String(repeating: "word ", count: 50)
        let clamped = AgentMessageReply.clean(long, limit: 40)
        XCTAssertLessThanOrEqual(clamped.count, 40)
        XCTAssertTrue(clamped.hasSuffix("\u{2026}"))
    }

    func testReplyFormatAndDisplayTextStrip() {
        let reply = AgentMessageReply(messageID: 7, speaker: "Claude Code", excerpt: "We should split the parser.")
        let wire = reply.formattedMessage("Yes, please do.")
        XCTAssertEqual(wire, "Replying to Claude Code:\n> We should split the parser.\n\nYes, please do.")
        XCTAssertEqual(reply.formattedMessage(wire), wire)
        XCTAssertEqual(reply.displayText(from: wire), "Yes, please do.")
        XCTAssertEqual(reply.displayText(from: reply.quotePrefix), "")
    }

    func testRemoteEntryAndSendRequestDecodeWithoutReplyTo() throws {
        let legacyEntryJSON = #"{"id":1,"kind":"user","text":"Hi"}"#
        let legacyEntry = try JSONDecoder().decode(RemoteEntry.self, from: Data(legacyEntryJSON.utf8))
        XCTAssertNil(legacyEntry.replyTo)

        let reply = AgentMessageReply(messageID: 1, speaker: "You", excerpt: "Hi")
        var withReply = RemoteEntry(id: 2, kind: "user", text: "Follow-up")
        withReply.replyTo = reply
        withReply.hasReplyEnvelope = false
        let decodedEntry = try JSONDecoder().decode(RemoteEntry.self, from: JSONEncoder().encode(withReply))
        XCTAssertEqual(decodedEntry.replyTo, reply)
        XCTAssertEqual(decodedEntry.hasReplyEnvelope, false)

        let chat = UUID(), project = UUID()
        let request = RemoteRequest.send(id: "r1", project: project, chat: chat, text: "Follow-up", replyTo: reply)
        let encoded = RemoteWire.line(request)
        let decodedRequest = RemoteWire.read(RemoteRequest.self, from: encoded)
        XCTAssertEqual(decodedRequest, request)
    }

    // MARK: - PermissionHistory (a8 Option A)

    func testPermissionHistoryClassifiesAndSummarizes() {
        XCTAssertEqual(PermissionHistory.decision(for: "Allowed once"), .allowed)
        XCTAssertEqual(PermissionHistory.decision(for: "Always allowed in this project"), .allowed)
        XCTAssertEqual(PermissionHistory.decision(for: "Denied"), .denied)
        XCTAssertEqual(PermissionHistory.decision(for: "Don't allow"), .denied)
        XCTAssertEqual(PermissionHistory.decision(for: "No longer asked (its turn ended)"), .cancelled)
        XCTAssertEqual(PermissionHistory.decision(for: "Taken back"), .cancelled)

        let one = PermissionHistory.item(id: 1, thread: nil, threadTitle: "", tool: "git status", toolKind: "execute", answer: "Allowed once")
        XCTAssertEqual(PermissionHistory.summaryLine(for: [one]), "Allowed bash · git status")
        XCTAssertFalse(PermissionHistory.hasDenial(in: [one]))

        let two = PermissionHistory.item(id: 2, thread: nil, threadTitle: "", tool: "ls", toolKind: "execute", answer: "Allowed once")
        XCTAssertEqual(PermissionHistory.summaryLine(for: [one, two]), "Allowed 2 actions")

        let denied = PermissionHistory.item(id: 3, thread: nil, threadTitle: "", tool: "rm -rf /", toolKind: "execute", answer: "Denied")
        XCTAssertEqual(PermissionHistory.summaryLine(for: [denied]), "Denied bash · rm -rf /")
        XCTAssertEqual(PermissionHistory.summaryLine(for: [one, two, denied]), "2 allowed · 1 denied")
        XCTAssertTrue(PermissionHistory.hasDenial(in: [one, two, denied]))
    }

    func testPermissionHistoryParsesNoticeLines() {
        let allowed = PermissionHistory.item(fromNotice: "Allowed once: git diff", id: 10)
        XCTAssertEqual(allowed?.decision, .allowed)
        XCTAssertEqual(allowed?.action, "git diff")

        let takenBack = PermissionHistory.item(fromNotice: "Taken back: git push", id: 11)
        XCTAssertEqual(takenBack?.decision, .cancelled)
        XCTAssertEqual(takenBack?.action, "git push")

        XCTAssertNil(PermissionHistory.item(fromNotice: "Stopped.", id: 12))
    }

    // MARK: - AwaySummary (a7 Option B)

    func testAwaySummaryPillAndBullets() {
        let waiting = AwaySummary.Part(thread: UUID(), label: "t1", title: "Pick DB", phrase: "picking a database", state: .waiting)
        let done = AwaySummary.Part(thread: UUID(), label: "t2", title: "Icons", phrase: "redrawing icons", state: .finished)
        let summary = AwaySummary(parts: [done, waiting], away: "40 min")
        XCTAssertTrue(summary.needsAttention)
        XCTAssertEqual(summary.pillTitle, "1 waiting · 1 more · 40 min")
        XCTAssertEqual(summary.bullets.map(\.stateWord), ["Waiting", "Finished"])
        XCTAssertEqual(summary.bullets.map(\.label), ["t1", "t2"])
    }

    // MARK: - PR 535 Review Regression Tests

    func testReplyDecodedSanitizesMultilineBidiControlsAndOversizedClusters() throws {
        let combiningFlood = "e" + String(repeating: "\u{0301}", count: 250)
        let payload: [String: Any] = [
            "messageID": 4,
            "speaker": "Claude\n\u{202E}Code\u{0007}\u{2066}",
            "excerpt": "line 1\u{2028}line 2\u{200F}\u{202E} \(combiningFlood) tail",
        ]
        let rawData = try JSONSerialization.data(withJSONObject: payload)
        let decoded = try JSONDecoder().decode(AgentMessageReply.self, from: rawData)
        XCTAssertFalse(decoded.speaker.contains("\n"))
        XCTAssertFalse(decoded.speaker.contains("\u{202E}"))
        XCTAssertFalse(decoded.speaker.contains("\u{2066}"))
        XCTAssertFalse(decoded.speaker.contains("\u{0007}"))
        XCTAssertFalse(decoded.excerpt.contains("\u{2028}"))
        XCTAssertFalse(decoded.excerpt.contains("\u{200F}"))
        XCTAssertFalse(decoded.excerpt.contains("\u{202E}"))
        XCTAssertLessThanOrEqual(decoded.speaker.utf8.count, AgentMessageReply.maxSpeakerBytes)
        XCTAssertLessThanOrEqual(decoded.excerpt.utf8.count, AgentMessageReply.maxExcerptBytes)
        XCTAssertLessThanOrEqual(decoded.excerpt.count, AgentMessageReply.maxExcerptLength)
    }

    func testPermissionHistoryPreservesFullActionTextAndDenialsDoNotFold() {
        let longAction = "rm -rf " + String(repeating: "very/long/path/", count: 16) + "final-target"
        let noticeItem = PermissionHistory.item(fromNotice: "Allowed once: \(longAction)", id: 20)
        XCTAssertEqual(noticeItem?.action, longAction, "expanded audit item must not clip notice action")
        let cardItem = PermissionHistory.item(id: 21, thread: nil, threadTitle: "t4", tool: longAction, toolKind: "execute", answer: "Denied")
        XCTAssertTrue(cardItem.detailLine.contains("final-target"), "expanded audit item must preserve unclipped tool text")
        XCTAssertLessThanOrEqual(PermissionHistory.summaryLine(for: [cardItem]).count, "Denied ".count + 80)

        let allowed = PermissionHistory.item(id: 22, thread: nil, threadTitle: "", tool: "ls", toolKind: "execute", answer: "Allowed once")
        let cancelled = PermissionHistory.item(id: 23, thread: nil, threadTitle: "", tool: "pwd", toolKind: "execute", answer: "Taken back")
        XCTAssertTrue(PermissionHistory.shouldFold(cancelled, with: allowed))
        XCTAssertFalse(PermissionHistory.shouldFold(cardItem, with: allowed))
        XCTAssertFalse(PermissionHistory.shouldFold(allowed, with: cardItem))
    }

    // MARK: - a9 Option A · Ink Tether (Markdown Stripping & Fallback Prefix Extraction)

    func testReplyCleanStripsMarkdownNoiseIntoPlainText() {
        let md = """
        ### Already shipped & live
        - **Mac Beta 60** (build `2130`) is live.
        - *iPhone* _Beta 60_ with ~~old~~ [a9 design](https://example.com/a_(b)) and ![shot](https://example.com/x.png)
        1. Keep `pages` tabs
        - [x] Done task
        > Quoted **note**
        ```swift
        let x = 1
        ```
        ---
        Math stays: 2 * 3 * 4 and snake_case_name
        """
        let cleaned = AgentMessageReply.clean(md, limit: 320, maxBytes: 640)
        XCTAssertFalse(cleaned.contains("###"))
        XCTAssertFalse(cleaned.contains("**"))
        XCTAssertFalse(cleaned.contains("`"))
        XCTAssertFalse(cleaned.contains("~~"))
        XCTAssertFalse(cleaned.contains("https://"))
        XCTAssertFalse(cleaned.contains("- [x]"))
        XCTAssertTrue(cleaned.contains("Already shipped & live"))
        XCTAssertTrue(cleaned.contains("Mac Beta 60 (build 2130) is live."))
        XCTAssertTrue(cleaned.contains("iPhone Beta 60 with old a9 design and shot"))
        XCTAssertTrue(cleaned.contains("Keep pages tabs"))
        XCTAssertTrue(cleaned.contains("Done task"))
        XCTAssertTrue(cleaned.contains("Quoted note"))
        XCTAssertTrue(cleaned.contains("let x = 1"))
        XCTAssertTrue(cleaned.contains("2 * 3 * 4"))
        XCTAssertTrue(cleaned.contains("snake_case_name"))
    }

    func testReplyInitPreservesPlainExcerptWithoutAlteringSpeakerOrReStripping() {
        let cleaned = AgentMessageReply.clean("### Here's **where** `everything` stands")
        let reply = AgentMessageReply(
            messageID: 12,
            speaker: "1. Thread",
            excerpt: cleaned
        )
        XCTAssertEqual(reply.speaker, "1. Thread")
        XCTAssertEqual(reply.excerpt, "Here's where everything stands")
        XCTAssertEqual(reply.sanitized(), reply)
        XCTAssertEqual(AgentMessageReply.clean("###   \n---\n```swift\n```"), "")

        // Literal punctuation inside inline code spans (triple-backtick single-line span and table-row pipe) must survive.
        XCTAssertEqual(AgentMessageReply.clean("```x``` is literal"), "x is literal")
        XCTAssertEqual(AgentMessageReply.clean("| col | `a|b` |"), "col a|b")
        XCTAssertEqual(AgentMessageReply.clean("| col | a\\|b |"), "col a|b")
        XCTAssertEqual(AgentMessageReply.clean("Keep `**name**` and \\*hello\\* literal"), "Keep **name** and *hello* literal")
        let codeAndEscapes = AgentMessageReply.clean("Keep `**name**` and \\*hello\\* literal")
        let stored = AgentMessageReply(messageID: 13, speaker: "Codex", excerpt: codeAndEscapes)
        XCTAssertEqual(stored.excerpt, "Keep **name** and *hello* literal")
        XCTAssertEqual(stored.sanitized().sanitized(), stored, "repeated sanitization must be strictly idempotent")
    }

    func testResolveForDisplayRequiresTrustedProvenanceAndHandlesLegacyPrefixes() {
        let rawWire = "Replying to Antigravity:\n> ### Already shipped **Beta 60**\n\nYes, keep going!"

        // With trusted metadata whose excerpt is already Markdown-stripped (drift from raw wire text).
        let meta = AgentMessageReply(messageID: 9, speaker: "Antigravity", excerpt: "Already shipped Beta 60")
        let withMeta = AgentMessageReply.resolveForDisplay(text: rawWire, replyTo: meta)
        XCTAssertEqual(withMeta.reply, meta)
        XCTAssertEqual(withMeta.reply?.isNavigable, true)
        XCTAssertEqual(withMeta.body, "Yes, keep going!")

        // Without trusted metadata: NEVER strip or fabricate a trimmed tether, even if text matches wire grammar!
        let ambiguous = "Replying to your question:\n> What changed?\n\nHere is my answer."
        let withoutMeta = AgentMessageReply.resolveForDisplay(text: ambiguous, replyTo: nil)
        XCTAssertNil(withoutMeta.reply)
        XCTAssertEqual(withoutMeta.body, ambiguous)
        XCTAssertEqual(AgentMessageReply.displayText(from: ambiguous, replyTo: nil), ambiguous)
        XCTAssertEqual(AgentMessageReply.resolveForDisplay(text: rawWire, replyTo: nil).body, rawWire)

        // Legacy quote-only reply whose raw excerpt becomes empty after Markdown stripping (`> ---`) STILL strips cleanly.
        let ruleWire = "Replying to Codex:\n> ---\n\nThanks"
        let ruleMeta = AgentMessageReply(messageID: 4, speaker: "Codex", excerpt: "---")
        let ruleResolved = AgentMessageReply.resolveForDisplay(text: ruleWire, replyTo: ruleMeta)
        XCTAssertEqual(ruleResolved.body, "Thanks")
        XCTAssertEqual(ruleResolved.reply?.excerpt, "---")

        let emptyMeta = AgentMessageReply(messageID: 4, speaker: "Codex", excerpt: "")
        let emptyResolved = AgentMessageReply.resolveForDisplay(text: ruleWire, replyTo: emptyMeta)
        XCTAssertEqual(emptyResolved.body, "Thanks")
        XCTAssertEqual(emptyResolved.reply?.excerpt, "---")

        // CRLF + multi-line quote block + empty body with trusted metadata.
        let crlfOnly = "Replying to Claude Code:\r\n> Line **one**\r\n> Line `two`"
        let crlfMeta = AgentMessageReply(messageID: 7, speaker: "Claude Code", excerpt: "Line one Line two")
        let parsedCRLF = AgentMessageReply.resolveForDisplay(text: crlfOnly, replyTo: crlfMeta)
        XCTAssertEqual(parsedCRLF.reply?.speaker, "Claude Code")
        XCTAssertEqual(parsedCRLF.reply?.excerpt, "Line one Line two")
        XCTAssertEqual(parsedCRLF.body, "")

        // Agent-facing formattedMessage must only strip exact quotePrefix, never heuristics.
        let heuristicLike = "Replying to Antigravity:\n> Already\n\nBody"
        XCTAssertTrue(meta.formattedMessage(heuristicLike).hasSuffix(heuristicLike))

        // Arbitrary non-truncated prefix AND literal user-typed ellipsis must NOT match trusted metadata.
        let nonTruncated = AgentMessageReply(messageID: 9, speaker: "Antigravity", excerpt: "Already")
        XCTAssertEqual(AgentMessageReply.resolveForDisplay(text: rawWire, replyTo: nonTruncated).body, rawWire)

        let fridayReply = AgentMessageReply(messageID: 5, speaker: "Codex", excerpt: "Build status for Friday")
        let typedEllipsis = "Replying to Codex:\n> Build status\u{2026}\n\nMy actual answer"
        XCTAssertEqual(AgentMessageReply.resolveForDisplay(text: typedEllipsis, replyTo: fridayReply).body, typedEllipsis)
        XCTAssertEqual(fridayReply.displayText(from: typedEllipsis), typedEllipsis)
    }

    func testMarkdownStrippingIsLinearOnPathologicalInputs() {
        let manyBrackets = String(repeating: "[", count: 10_000) + "tail"
        let manyStars = String(repeating: " *a", count: 10_000)
        let start = Date()
        let outBrackets = AgentMessageReply.clean(manyBrackets)
        let outStars = AgentMessageReply.clean(manyStars)
        let elapsed = Date().timeIntervalSince(start)
        XCTAssertFalse(outBrackets.isEmpty)
        XCTAssertFalse(outStars.isEmpty)
        XCTAssertLessThan(elapsed, 1.0, "bounded linear scanner must finish pathological inputs quickly (took \(elapsed)s)")
    }

    func testResolveForDisplayLeavesOrdinaryUserTextUntouched() {
        let samples = [
            "Replying to your email from yesterday, I think we should ship Friday.",
            "Replying to your question:\n> What changed?\n\nHere is my answer.",
            "Replying to the list:\n- item 1\n- item 2",
            "> Quoted markdown line\n\nMy normal reply",
            "Please summarize this:\nReplying to Alice:\n> hi\n\nthanks",
            "Replying to Alice:\n> hi\nno blank separator here",
            "Replying to: no newline",
            "Just a normal message.",
        ]
        for sample in samples {
            let resolved = AgentMessageReply.resolveForDisplay(text: sample, replyTo: nil)
            XCTAssertNil(resolved.reply, "Must not invent a tether for ordinary text: \(sample)")
            XCTAssertEqual(resolved.body, sample, "Must never strip ordinary text: \(sample)")
        }
    }

    func testInkTetherLayoutClearsBubbleTopAndRoundedCorners() {
        let layout = AgentMessageReply.InkTetherLayout.self
        XCTAssertGreaterThan(layout.bubbleGap, 0, "tether must keep a positive gap above the bubble")
        XCTAssertGreaterThanOrEqual(layout.plainBodyGap, layout.bubbleGap)

        let stemBottom = layout.stemBottomY(inBoxHeight: layout.arrowHeight)
        XCTAssertLessThan(stemBottom, layout.arrowHeight, "round-capped stem must stay inside the arrow viewBox")
        XCTAssertGreaterThan(layout.tipVertexX - layout.tipLineWidth / 2, 0, "arrow tip must stay inside the arrow viewBox")
        XCTAssertLessThan(layout.stemEndX + layout.curveLineWidth / 2, layout.arrowWidth, "curved stem must stay inside the arrow viewBox")

        let paintedGap = layout.paintedGapToBubble()
        XCTAssertGreaterThanOrEqual(paintedGap, 2.0, "expected at least 2 pt breathing gap at 1x scale")
        XCTAssertLessThanOrEqual(paintedGap, 3.0, "expected crisp 2-3 pt breathing gap at 1x scale")

        // Verify zoomed Mac rounding (`style.room`) keeps the stem inside the arrow box and >= 2 pt above the bubble.
        for scale in [0.75, 1.0, 1.25, 1.5, 2.0] {
            let arrowH = (layout.arrowHeight * scale).rounded()
            let frameGap = (layout.bubbleGap * scale).rounded()
            let scaledStemBottom = layout.stemBottomY(inBoxHeight: arrowH)
            XCTAssertLessThan(scaledStemBottom, arrowH, "stem must stay inside arrow box at scale \(scale)")
            XCTAssertGreaterThanOrEqual(
                layout.paintedGapToBubble(arrowBoxHeight: arrowH, frameGap: frameGap),
                2.0,
                "painted gap must stay >= 2 pt at scale \(scale)"
            )
        }

        // Stem centerline clears circular (16/18 pt) and continuous short-pill corners without overshooting tiny pills.
        let stemFromTrailing = layout.stemCenterFromTrailingEdge()
        XCTAssertGreaterThan(stemFromTrailing, 24.0, "stem must clear short-pill continuous rounded corners")
        XCTAssertLessThan(stemFromTrailing, 48.0, "stem must remain inside minimum-width short bubbles")
    }

    func testRemoteChatStateWaitingRepliesRoundTripsAndFits() throws {
        let reply = AgentMessageReply(
            messageID: 15,
            speaker: "Antigravity",
            excerpt: "All three interactive Cue mockups are ready"
        )
        let wireText = reply.formattedMessage("Yes publish beta")
        var state = RemoteChatState(title: "Hub", agent: "antigravity", agentName: "Antigravity", status: "working",
                                    waiting: [wireText, "Second queued"])
        state.waitingReplies = [reply, nil]

        let encoded = try JSONEncoder().encode(state)
        let decoded = try JSONDecoder().decode(RemoteChatState.self, from: encoded)
        XCTAssertEqual(decoded.waitingReplies, [reply, nil])

        // `RemoteChat.fitted()` keeps sanitized reply metadata aligned and drops all-nil arrays.
        let chat = RemoteChat(id: UUID(), project: UUID(), revision: 1, state: state, entries: []).fitted()
        XCTAssertEqual(chat.state.waitingReplies, [reply.fitted(), nil])

        var plainState = RemoteChatState(title: "Hub", agent: "antigravity", agentName: "Antigravity", status: "working",
                                         waiting: ["No reply"])
        plainState.waitingReplies = [nil]
        let plainFitted = RemoteChat(id: UUID(), project: UUID(), revision: 1, state: plainState, entries: []).fitted()
        XCTAssertNil(plainFitted.state.waitingReplies)

        // Backwards compatibility: older hosts omitting `waitingReplies` decode cleanly as nil.
        let legacyState = RemoteChatState(title: "Old", agent: "codex", agentName: "Codex", waiting: ["Waiting"])
        let legacyDecoded = try JSONDecoder().decode(RemoteChatState.self, from: JSONEncoder().encode(legacyState))
        XCTAssertNil(legacyDecoded.waitingReplies)
    }
}
