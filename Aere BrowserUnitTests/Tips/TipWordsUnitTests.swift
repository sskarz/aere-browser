@testable import Aere_Browser
import AppKit
import XCTest

/// The words of the tips, the answers to "how do I…", and where the small papers go (docs/features/tips.md). Bug class: an
/// everyday question that Aere takes for one about itself, a tag that hangs out of the window.
@MainActor
final class TipWordsUnitTests: AereUnitTestCase {
    func testQuestionsAboutAereAndOthers() {
        for (question, move) in [
            ("how do I split the screen", AereMove.split), ("How do I take a screenshot?", .capture), ("how to get rid of ads", .ads),
            ("how do i hide the sidebar", .hide), ("how to reopen a closed tab", .reopen), ("how do I pin a tab", .pin),
            ("how do i open a private window", .privateLock), ("where are my downloads", .library), ("how do i write a note", .note),
        ] {
            let answers = AereMove.answers(to: question)
            XCTAssertTrue(answers.contains(move), "\(question): \(answers)")
            XCTAssertLessThanOrEqual(answers.count, 3)
        }
        XCTAssertEqual(AereMove.answers(to: "where is the sidebar").first, .hide, "Not the two pages side by side")
        for question in ["how to boil an egg", "how do i split a bill", "how to tie a tie", "how do i renew my passport", "how to lose weight",
                         "split screen", "screenshot", "how do i", "how are you", ""] {
            XCTAssertEqual(AereMove.answers(to: question), [], question)
        }
    }

    func testAnswersSitUnderTheSearch() {
        let rows = CommandBarSuggestion.suggestions(for: "how do i split the screen", entries: [], spaces: [], history: [],
                                                    searchTemplate: "https://search.example/?q=%s", moves: [.split])
        XCTAssertEqual(rows.first?.kind, .search, "What was typed as a search is searched first")
        XCTAssertEqual(rows.dropFirst().first?.action, .showMove(.split))
        XCTAssertEqual(rows.dropFirst().first?.subtitle, "Show me")
    }

    func testEveryTipHasItsCard() {
        for tip in AereTip.allCases {
            let card = tip.card(site: "GitHub")
            XCTAssertFalse(card.title.isEmpty)
            XCTAssertNotNil(card.button)
            XCTAssertEqual(card.other, "Not Now")
            XCTAssertEqual(AereTip(move: tip.move), tip)
            let view = CueCardView(card)
            view.frame = CueCardView.frame(for: view.paper)
            view.layoutSubtreeIfNeeded()
            let caps = view.subviews.compactMap { $0 as? KeyCapsView }.first
            for button in [view.goButton, view.otherButton].compactMap({ $0 }) where caps?.isHidden == false {
                XCTAssertLessThanOrEqual(button.frame.maxX, caps?.frame.minX ?? 0, "\(tip): the keys lie over a button")
            }
        }
        XCTAssertEqual(AereTip.pin.card(site: "mail.google.com").button, "Pin It")
    }

    func testTheSmallPapersStayInTheWindow() {
        let window = NSRect(x: 0, y: 0, width: 900, height: 600)
        for place in [NSRect(x: 10, y: 4, width: 28, height: 28), NSRect(x: 860, y: 4, width: 28, height: 28), NSRect(x: 10, y: 570, width: 240, height: 28)] {
            let tag = KeyTagView.frame(width: 170, beside: place, in: window)
            XCTAssertTrue(window.contains(tag), "\(tag)")
            XCTAssertFalse(tag.intersects(place))
            for size in [NSSize(width: 160, height: 37), NSSize(width: 240, height: 178)] {
                let tip = HoverTipView.frame(size, at: place, in: window)
                XCTAssertTrue(window.contains(tip), "\(tip)")
                XCTAssertFalse(tip.intersects(place))
            }
        }
    }

    func testAButtonWithAHoverTipHasNoPlainTooltip() {
        let button = ScribbleIconButton(glyph: .plus, identifier: "aere.test", label: "Plus")
        XCTAssertEqual(button.toolTip, "Plus")
        button.hasHoverTip = true
        XCTAssertNil(button.toolTip)
        XCTAssertEqual(button.hoverWords, "Plus")
        button.setAccessibilityLabel("Minus")
        XCTAssertNil(button.toolTip)
        XCTAssertEqual(button.accessibilityHelp(), "Minus")
        button.toolTip = "Takes one away"
        button.setAccessibilityLabel("Less")
        XCTAssertEqual(button.hoverWords, "Takes one away", "Words of its own stay")
    }
}
