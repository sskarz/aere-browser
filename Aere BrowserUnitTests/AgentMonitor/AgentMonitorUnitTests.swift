@testable import Aere_Browser
import AppKit
import Foundation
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

    /// (2026-12-18) The monitor card's buttons: every label (Pause's "Resume" too) on one line, all four inside the
    /// row, side by side; after the session ended Take over and Expand stay equal halves.
    func testMonitorButtonLabelsFitOnOneLine() {
        let card = AgentMonitorCardView(frame: .zero)
        card.layout(aspect: 0.625, thumbnailCount: 0)
        let pad = AgentMonitorLayout.pad
        let rowEnd = pad + AgentMonitorLayout.viewportWidth
        let row = [card.takeOverButton, card.pauseButton, card.stopButton, card.expandButton]
        for button in row {
            XCTAssertGreaterThanOrEqual(button.frame.width, button.oneLineWidth(), "\(button.title) on one line")
            XCTAssertGreaterThanOrEqual(button.titleSize, 12, "\(button.title) stays readable")
        }
        XCTAssertGreaterThanOrEqual(card.pauseButton.frame.width, card.pauseButton.oneLineWidth(for: "Resume"))
        XCTAssertEqual(row.first?.frame.minX ?? 0, pad, accuracy: 0.5)
        XCTAssertEqual(row.last?.frame.maxX ?? 0, rowEnd, accuracy: 0.5)
        for (left, right) in zip(row, row.dropFirst()) {
            XCTAssertGreaterThan(right.frame.minX, left.frame.maxX, "\(left.title) | \(right.title) side by side")
        }

        card.layout(aspect: 0.625, thumbnailCount: 0, ended: true)
        XCTAssertEqual(card.takeOverButton.frame.width, card.expandButton.frame.width, accuracy: 1)
        XCTAssertEqual(card.expandButton.frame.maxX, rowEnd, accuracy: 0.5)
        XCTAssertGreaterThanOrEqual(card.takeOverButton.frame.width, card.takeOverButton.oneLineWidth())
    }

    /// (2026-12-18) A session with no tab of its own (only reading the person's page): no empty lens box saying
    /// "Starting…" and no buttons, just the name and caption; a tab arriving brings both back and re-arms the press guard.
    func testMonitorCardWithoutATabHasNoLensOrButtons() {
        let card = AgentMonitorCardView(frame: .zero)
        card.layout(aspect: 0.625, thumbnailCount: 0)
        let withPage = card.frame.height
        let row = [card.takeOverButton, card.pauseButton, card.stopButton, card.expandButton]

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
}
