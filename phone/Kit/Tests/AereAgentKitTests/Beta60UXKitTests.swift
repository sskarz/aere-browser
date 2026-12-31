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
        let decodedEntry = try JSONDecoder().decode(RemoteEntry.self, from: JSONEncoder().encode(withReply))
        XCTAssertEqual(decodedEntry.replyTo, reply)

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

    func testReplyInitCleansExcerptMarkdownWithoutAlteringSpeaker() {
        let reply = AgentMessageReply(
            messageID: 12,
            speaker: "1. Thread",
            excerpt: "### Here's **where** `everything` stands"
        )
        XCTAssertEqual(reply.speaker, "1. Thread")
        XCTAssertEqual(reply.excerpt, "Here's where everything stands")
        XCTAssertEqual(AgentMessageReply.clean("###   \n---\n```swift\n```"), "")
    }

    func testResolveForDisplayStripsPrefixWithAndWithoutMetadata() {
        let rawWire = "Replying to Antigravity:\n> ### Already shipped **Beta 60**\n\nYes, keep going!"

        // With metadata whose excerpt is already Markdown-stripped (slight drift from raw wire text).
        let meta = AgentMessageReply(messageID: 9, speaker: "Antigravity", excerpt: "Already shipped Beta 60")
        let withMeta = AgentMessageReply.resolveForDisplay(text: rawWire, replyTo: meta)
        XCTAssertEqual(withMeta.reply, meta)
        XCTAssertEqual(withMeta.reply?.isNavigable, true)
        XCTAssertEqual(withMeta.body, "Yes, keep going!")

        // Without metadata (older transcript / reload where replyTo is nil): fallback extracts trimmed tether + strips raw prefix.
        let withoutMeta = AgentMessageReply.resolveForDisplay(text: rawWire, replyTo: nil)
        XCTAssertEqual(withoutMeta.reply?.speaker, "Antigravity")
        XCTAssertEqual(withoutMeta.reply?.excerpt, "Already shipped Beta 60")
        XCTAssertEqual(withoutMeta.reply?.isNavigable, false)
        XCTAssertEqual(withoutMeta.body, "Yes, keep going!")
        XCTAssertEqual(AgentMessageReply.displayText(from: rawWire, replyTo: nil), "Yes, keep going!")

        // CRLF + multi-line quote block + empty body.
        let crlfOnly = "Replying to Claude Code:\r\n> Line **one**\r\n> Line `two`"
        let parsedCRLF = AgentMessageReply.resolveForDisplay(text: crlfOnly, replyTo: nil)
        XCTAssertEqual(parsedCRLF.reply?.speaker, "Claude Code")
        XCTAssertEqual(parsedCRLF.reply?.excerpt, "Line one Line two")
        XCTAssertEqual(parsedCRLF.body, "")

        // Speakerless header form.
        let speakerless = "Replying to:\n> Quick check\n\nLooks good."
        let parsedSpeakerless = AgentMessageReply.resolveForDisplay(text: speakerless, replyTo: nil)
        XCTAssertEqual(parsedSpeakerless.reply?.speaker, "")
        XCTAssertEqual(parsedSpeakerless.reply?.excerpt, "Quick check")
        XCTAssertEqual(parsedSpeakerless.body, "Looks good.")
    }

    func testResolveForDisplayLeavesOrdinaryUserTextUntouched() {
        let samples = [
            "Replying to your email from yesterday, I think we should ship Friday.",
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
}
