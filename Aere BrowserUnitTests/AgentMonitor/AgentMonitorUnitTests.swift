@testable import Aere_Browser
import AppKit
import Foundation
import SwiftUI
import XCTest

/// (Unit tier, Needs-you QA) The attention note and caption rules against hostile hosts and names. From
/// `AgentMonitorE2ETests+AttentionQA`, whose card and window tests stay in the E2E tier.
@MainActor
final class AgentMonitorUnitTests: AereUnitTestCase {
    /// Hostile hosts and names: one line, no control or bidi characters, ≤ 60 characters in notes and notification
    /// title / body, ports and very long names included.
    func testHostileHostsAndNamesAreSanitised() throws {
        let hosts = ["https://xn--e1afmkfd.xn--p1ai", "https://пример.рф:8443", "https://\(String(repeating: "a", count: 300)).example.com",
                     "https://evil\u{202E}moc.example\u{200B}.com", "https://a\nb.example.com", "https://tab\there\u{0007}.com",
                     "https://[::1]:8080"]
        let forbidden = CharacterSet.controlCharacters.union(CharacterSet(charactersIn: "\u{202A}\u{202B}\u{202C}\u{202D}\u{202E}\u{2066}\u{2067}\u{2068}\u{2069}\u{200B}\u{200E}\u{200F}\u{2028}\u{2029}"))
        for host in hosts {
            for question in [AgentGrantQuestion.open(origin: host), .act(origin: host), .download(origin: host, fileName: "x\u{202E}.exe"),
                             .upload(origin: host, file: "/tmp/x\u{202E}.exe")] {
                let note = AgentAttentionModel.note(for: question).note
                XCTAssertLessThanOrEqual(note.count, 60, note)
                XCTAssertNil(note.rangeOfCharacter(from: forbidden), "\(host) → \(note.debugDescription)")
                XCTAssertFalse(note.contains("\n"))
            }
        }
        let name = AgentAttentionCaption.singleLine("Claude\u{202E} Code\nNeeds\u{0000}You " + String(repeating: "x", count: 200), limit: 40)
        XCTAssertLessThanOrEqual(name.count, 40)
        XCTAssertNil(name.rangeOfCharacter(from: forbidden), name)
        XCTAssertEqual(AgentAttentionCaption.text(for: { var s = AgentStep(tool: .navigate); s.url = "https://evil%0Aname.example/"; return s }()),
                       "Opening evil name.example")
    }

    /// (Perf) A long text with a limit is folded from its head only; the line is the same as folding the whole text.
    func testSingleLineOfALongTextEqualsFoldingTheWholeText() {
        func whole(_ text: String, limit: Int) -> String {
            var out = ""
            for scalar in text.unicodeScalars {
                switch scalar.properties.generalCategory {
                case .control, .format, .lineSeparator, .paragraphSeparator: out += " "
                default: out.unicodeScalars.append(scalar)
                }
            }
            let flat = out.split(whereSeparator: { $0 == " " }).joined(separator: " ")
            guard flat.count > limit else { return flat }
            return String(flat.prefix(limit - 1)) + "…"
        }
        let pieces = ["word", " ", "   ", "\n", "\t", "\u{202E}", "\u{200D}", "e\u{301}", "👩‍👩‍👧", "🇫🇷", "\u{0000}", "日本語",
                      "\u{2028}", "a\u{301}\u{302}\u{303}", " \u{301}", "x"]
        var generator = SystemRandomNumberGenerator()
        for limit in [1, 2, 40, 160, 600] {
            for round in 0..<60 {
                var text = ""
                let count = round % 3 == 0 ? 4 * limit + 200 : Int.random(in: 0...(3 * limit + 100), using: &generator)
                for _ in 0..<count { text += pieces.randomElement(using: &generator)! }
                if round % 5 == 0 { text = String(repeating: " ", count: 3 * limit + 80) + text }
                XCTAssertEqual(AgentAttentionCaption.singleLine(text, limit: limit), whole(text, limit: limit),
                               "limit \(limit), round \(round)")
            }
        }
        let long = String(repeating: "out put\n", count: 2_000)
        XCTAssertEqual(AgentAttentionCaption.singleLine(long, limit: 600), whole(long, limit: 600))
        XCTAssertEqual(AgentAttentionCaption.singleLine(long), whole(long, limit: Int.max))
    }

    /// (2026-12-29) What a press does in every state: Stop stays in the header, the rest lies on the page's dock, one main
    /// button at most two in all, each label on one line and inside the page.
    func testMonitorButtonsOfEveryState() {
        let card = AgentMonitorCardView(frame: .zero)
        func shown() -> [String] {
            card.dock.buttons.filter { !$0.isHidden }.compactMap { $0.identifier?.rawValue.components(separatedBy: ".").last }
        }
        let states: [(AgentMonitorDockMode, [String], stop: Bool, stays: Bool)] = [
            (.working, ["pause", "takeOver"], true, false), (.paused(taken: false), ["resume"], true, true),
            (.paused(taken: true), ["resume"], true, true), (.needsYou, ["takeOver"], true, true), (.over, ["open"], false, false),
        ]
        for (mode, buttons, hasStop, stays) in states {
            card.layout(aspect: 0.625, thumbnailCount: 0, mode: mode)
            XCTAssertEqual(shown(), buttons, "\(mode)")
            XCTAssertEqual(card.stopButton.isHidden, !hasStop, "\(mode)")
            XCTAssertTrue(card.expandButton.isDescendant(of: card) && !card.expandButton.isHidden, "the page opens the tab: \(mode)")
            XCTAssertEqual(card.dock.isShown, stays || NSWorkspace.shared.isVoiceOverEnabled, "\(mode)")
            card.setPointing(true)
            XCTAssertTrue(card.dock.isShown, "\(mode)")
            card.setPointing(false)
            for case let button as AgentMonitorButton in card.dock.buttons where !button.isHidden {
                XCTAssertGreaterThanOrEqual(button.frame.width, button.intrinsicContentSize.width, button.title)
                XCTAssertTrue(card.viewport.frame.contains(card.convert(button.bounds, from: button)), "\(button.title) on the page")
            }
            XCTAssertEqual(card.expandButton.isDimmed, buttons == ["resume"], "\(mode)")
        }
        card.layout(aspect: 0.625, thumbnailCount: 0, mode: .paused(taken: true))
        XCTAssertEqual(card.resumeButton.title, "Give back")
        card.layout(aspect: 0.625, thumbnailCount: 0, mode: .paused(taken: false))
        XCTAssertEqual(card.resumeButton.title, "Resume")
    }

    func testMonitorDockModeOfAnEntry() {
        func mode(_ state: AgentAttentionState, paused: Bool = false, ended: Bool = false, taken: Bool = false) -> AgentMonitorDockMode {
            AgentMonitorDockMode(AgentMonitorEntry(sessionID: AgentSessionID(rawValue: "s"), agentName: "A", colorHex: "#2F6FDE", tabID: UUID(),
                                                   caption: "", state: state, isPaused: paused, startedAt: Date()), ended: ended, taken: taken)
        }
        let need = AgentAttentionState.needsYou(AgentNeedsYou(kind: .handoff, note: "Needs you"))
        XCTAssertEqual(mode(.working), .working)
        XCTAssertEqual(mode(.working, paused: true), .paused(taken: false))
        XCTAssertEqual(mode(.working, paused: true, taken: true), .paused(taken: true))
        XCTAssertEqual(mode(need), .needsYou)
        XCTAssertEqual(mode(need, paused: true), .needsYou, "a handed-over tab is paused, but nobody took it yet")
        XCTAssertEqual(mode(need, paused: true, taken: true), .paused(taken: true))
        XCTAssertEqual(mode(.done), .over)
        XCTAssertEqual(mode(.failed(reason: "x")), .over)
        XCTAssertEqual(mode(need, ended: true), .over, "nothing to take over once it is gone")
    }

    /// (2026-12-18) A session with no tab of its own (only reading the person's page): no empty lens box saying
    /// "Starting…" and no buttons, just the name and caption; a tab arriving brings both back and re-arms the press guard.
    func testMonitorCardWithoutATabHasNoLensOrButtons() {
        let card = AgentMonitorCardView(frame: .zero)
        card.layout(aspect: 0.625, thumbnailCount: 0)
        let withPage = card.frame.height
        let row = [card.takeOverButton, card.pauseButton, card.stopButton, card.expandButton, card.dock] as [NSView]

        XCTAssertTrue(card.layout(aspect: 0.625, thumbnailCount: 0, hasPage: false), "the buttons went: the guard re-arms")
        XCTAssertTrue(card.viewport.isHidden)
        XCTAssertTrue(card.ring.isHidden)
        XCTAssertTrue(row.allSatisfy(\.isHidden))
        XCTAssertLessThan(card.captionLabel.frame.minY, AgentMonitorLayout.headerHeight + 10, "caption right under the name")
        XCTAssertLessThan(card.frame.height, withPage - 150, "the card shrinks to name + caption")
        XCTAssertGreaterThan(card.faceRect.maxY, card.captionLabel.frame.maxY, "caption inside the card")

        XCTAssertTrue(card.layout(aspect: 0.625, thumbnailCount: 0), "a tab arrived: the buttons are back")
        XCTAssertFalse(card.viewport.isHidden)
        XCTAssertFalse(row.contains(where: \.isHidden))
        XCTAssertEqual(card.frame.height, withPage)
    }

    /// (2026-12-26, Sanskar's picture) "Needs you: allow www.example.com?" lay in a box of its own over the step's line,
    /// whose first letters stuck out beside it. A card without a page says it in that line instead, with no box over it.
    func testMonitorCardWithoutATabSaysWhatItNeedsInItsOwnLine() throws {
        func entry(_ state: AgentAttentionState, tab: UUID? = nil) -> AgentMonitorEntry {
            AgentMonitorEntry(sessionID: AgentSessionID(rawValue: "s"), agentName: "Antigravity", colorHex: "#2F6FDE", tabID: tab,
                              caption: "Opening www.example.com", state: state, isPaused: false, startedAt: Date())
        }
        let card = AgentMonitorCardView(frame: .zero)
        func show(_ entry: AgentMonitorEntry) {
            card.layout(aspect: 0.625, thumbnailCount: 0, hasPage: entry.tabID != nil, message: AgentMonitorCardView.message(for: entry))
            card.apply(entry)
        }
        let need = AgentNeedsYou(kind: .grant, note: "Needs you: allow www.example.com?")
        show(entry(.working))
        XCTAssertEqual(card.captionLabel.stringValue, "Opening www.example.com")
        let working = card.frame.size

        show(entry(.needsYou(need)))
        XCTAssertEqual(card.captionLabel.stringValue, need.note)
        XCTAssertEqual(card.frame.size, working, "a short question doesn't move the card")

        // One that needs two lines gets them, inside the card.
        let long = "Needs you: allow a download from www.averylongname.example.com?"
        show(entry(.needsYou(AgentNeedsYou(kind: .download, note: long))))
        XCTAssertEqual(card.captionLabel.stringValue, long)
        let text = try XCTUnwrap(card.captionLabel.cell).cellSize(forBounds: NSRect(x: 0, y: 0, width: card.captionLabel.frame.width, height: 500))
        XCTAssertLessThanOrEqual(text.height, card.captionLabel.frame.height)
        XCTAssertGreaterThan(card.frame.height, working.height)
        XCTAssertGreaterThan(card.faceRect.maxY, card.captionLabel.frame.maxY)

        show(entry(.failed(reason: "The connection ended mid-task.")))
        XCTAssertEqual(card.captionLabel.stringValue, "The connection ended mid-task.")
        show(entry(.working))
        XCTAssertEqual(card.captionLabel.stringValue, "Opening www.example.com")
        XCTAssertEqual(card.frame.size, working)
        // With a page the note card lies over the page, and the line keeps the step.
        show(entry(.needsYou(need), tab: UUID()))
        XCTAssertEqual(card.captionLabel.stringValue, "Opening www.example.com")

        let marks = AgentAttentionMarksView(frame: NSRect(x: 0, y: 0, width: 400, height: 120))
        func isShown(_ name: String) -> Bool {
            marks.subviews.contains { $0.identifier?.rawValue == "aere.agentAttention.\(name)" && !$0.isHidden }
        }
        let box = NSRect(x: 18, y: 18, width: 344, height: 70)
        for (state, name) in [(AgentAttentionState.needsYou(need), "note"), (.failed(reason: "x"), "reason")] {
            marks.showsNote = false
            marks.apply(entry(state), folded: false, cardRect: box, reduceMotion: true)
            XCTAssertFalse(isShown(name))
            XCTAssertFalse(isShown("caret"))
            marks.showsNote = true
            marks.apply(entry(state), folded: false, cardRect: box, reduceMotion: true)
            XCTAssertTrue(isShown(name))
        }
    }

    /// (2026-12-26, the same picture) The red loop began with a straight stub sticking out left of the card.
    func testTheRedLoopStaysCloseToTheCard() {
        for size in [NSSize(width: 356, height: 82), NSSize(width: 356, height: 330), NSSize(width: 246, height: 54)] {
            let rect = NSRect(origin: NSPoint(x: 40, y: 40), size: size)
            for seed in 0..<40 {
                let loop = AgentAttentionStrokeView.scribbledRing(around: rect, seed: seed).boundingRect
                XCTAssertTrue(rect.insetBy(dx: -7, dy: -7).contains(loop), "\(size), seed \(seed): \(loop)")
            }
        }
    }

    /// (2026-12-23, play-test) The first card has no page yet and fits under a window with the Agent pane open; with a page
    /// it grew up over the question in the pane, so its Allow couldn't be pressed.
    func testMonitorStartsBesideAnOpenAgentPaneItWouldGrowOver() {
        let card = AgentMonitorCardView(frame: .zero)
        card.layout(aspect: 0.8, thumbnailCount: 0)
        XCTAssertEqual(AgentMonitorLayout.tallestCardHeight, card.frame.height, accuracy: 1)
        let grown = card.frame.size
        card.layout(aspect: 0.8, thumbnailCount: 0, hasPage: false)
        let small = card.frame.size
        let screen = NSRect(x: 0, y: 70, width: 1728, height: 1014)
        let pane = NSRect(x: 1360, y: 240, width: 364, height: 788)

        let start = AgentMonitorLayout.startOrigin(size: small, outset: 0, in: screen, panes: [pane])
        XCTAssertFalse(NSRect(origin: start, size: small).intersects(pane))
        XCTAssertFalse(NSRect(origin: start, size: grown).intersects(pane), "the grown card leaves the pane free")

        // No pane, or one well above the grown card: the screen's corner.
        let corner = NSPoint(x: screen.maxX - AgentMonitorLayout.screenMargin - small.width, y: screen.minY + AgentMonitorLayout.screenMargin)
        XCTAssertEqual(AgentMonitorLayout.startOrigin(size: small, outset: 0, in: screen, panes: []), corner)
        let high = NSRect(x: 1360, y: corner.y + grown.height + 1, width: 364, height: 400)
        XCTAssertEqual(AgentMonitorLayout.startOrigin(size: small, outset: 0, in: screen, panes: [high]), corner)
    }

    func testTurnEndedClearsStaleUntilSuccessNeed() {
        let model = AgentAttentionModel.shared
        let center = AgentMonitorCenter.shared
        let session = AgentSessionID(rawValue: "stale-need-\(UUID().uuidString)")
        let wasEnabled = AereSettings.shared.agentsEnabled
        AereSettings.shared.setAgentsEnabled(true)
        let handoffSession = AgentSession(
            id: AgentSessionID(rawValue: "active-handoff-\(UUID().uuidString)"),
            agent: AgentIdentity(displayName: "Claude Code", clientID: "test.handoff", kind: .pane, version: nil),
            colorHex: "#2F6FDE",
            profileID: UUID(),
            usesSignedInSessions: false,
            manager: AgentSessionManager.shared
        )
        AgentSessionManager.shared.registerForTests(handoffSession)
        defer {
            AgentSessionManager.shared.closeSession(handoffSession.id)
            AereSettings.shared.setAgentsEnabled(wasEnabled)
            model.resetForTests()
            center.resetForTests()
        }
        center.upsert(AgentMonitorEntry(sessionID: session, agentName: "Claude Code", colorHex: "#2F6FDE",
                                        tabID: nil, caption: "Typing", state: .working, isPaused: false, startedAt: Date()))
        model.end(session: session, error: AgentError(
            code: .blocked,
            message: "Aere never types into password, card or one-time-code fields; ask the user to do it (handoff).",
            nextStep: "Use handoff so the user can fill this field."
        ))
        XCTAssertEqual(center.entry(for: session)?.state.needsUser, true)

        model.turnEnded(session)
        XCTAssertEqual(center.entry(for: session)?.state, .done)

        // An active hand-off (untilSuccess == false) must STAY Needs you across turnEnded.
        XCTAssertNotNil(model.needsYou(handoffSession.id, AgentNeedsYou(kind: .handoff, note: "Needs you: sign in")))
        XCTAssertEqual(center.entry(for: handoffSession.id)?.state.needsUser, true)
        model.turnEnded(handoffSession.id)
        XCTAssertEqual(center.entry(for: handoffSession.id)?.state.needsUser, true)
    }
}
