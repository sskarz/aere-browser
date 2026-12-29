@testable import Aere_Browser
import AppKit
import XCTest

/// (docs/design/cards-and-buttons.md) Where the buttons of a card go. Bug class: a button cut off, one over another, or a
/// button that is out of sight and can still be pressed.
@MainActor
final class CardButtonsUnitTests: AereUnitTestCase {
    private func button(_ title: String, _ look: ScribbleNSButton.Look = .solid, icon: ScribbleGlyph? = nil) -> ScribbleNSButton {
        let button = ScribbleNSButton(frame: .zero)
        button.title = title
        button.look = look
        button.icon = icon
        return button
    }

    func testTheRowPutsExtrasLeftAndTheMainActionBottomRight() {
        let extra = button("Always allow", .bare), hidden = button("Page"), no = button("Deny"), yes = button("Allow")
        hidden.isHidden = true
        let rect = NSRect(x: 16, y: 100, width: 380, height: 34)
        ScribbleButtonRow.layout(leading: [extra], trailing: [no, hidden, yes], in: rect)
        // A bare button's words start at the edge; a solid one's face ends there (its frame is 2 pt wider).
        XCTAssertEqual(extra.frame.minX, rect.minX - 9)
        XCTAssertEqual(yes.frame.maxX, rect.maxX + 2)
        XCTAssertEqual(no.frame.maxX + ScribbleButtonRow.gap, yes.frame.minX, "a hidden button takes no room")
        XCTAssertLessThan(extra.frame.maxX, no.frame.minX)
        for one in [extra, no, yes] { XCTAssertEqual(one.frame.size, one.intrinsicContentSize, one.title) }
    }

    func testAButtonHasRoomForItsIconAndForWhatItSaysAfterwards() {
        let copy = button("Copy"), plain = copy.intrinsicContentSize.width
        copy.doneTitle = "Copied"
        let withDone = copy.intrinsicContentSize.width
        XCTAssertGreaterThan(withDone, plain)
        copy.title = "Copied"
        copy.icon = .check
        XCTAssertEqual(copy.intrinsicContentSize.width, withDone, "it doesn't grow as it says so")
        XCTAssertGreaterThan(button("Save", icon: .download).intrinsicContentSize.width, button("Save").intrinsicContentSize.width)
        let alone = button("", .bare, icon: .trash).intrinsicContentSize
        XCTAssertEqual(alone.width, alone.height)
        XCTAssertEqual(button("Stop", .stop).intrinsicContentSize, alone, "Stop is its ring, without a word")
    }

    func testCopySaysCopiedAndIsItselfAgain() async {
        let copy = button("Copy")
        copy.flashDone()
        XCTAssertEqual(copy.title, "Copy", "nothing to say")
        copy.doneTitle = "Copied"
        copy.flashDone()
        XCTAssertEqual(copy.title, "Copied")
        XCTAssertEqual(copy.icon, .check)
        copy.flashDone()
        let isBack = await waitUntil { copy.title == "Copy" && copy.icon == nil }
        XCTAssertTrue(isBack)
    }

    func testTheDockLiesInsideThePictureAndItsButtonsInsideIt() {
        let holder = FlippedView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
        let dock = ScribbleDockView(), pause = button("", .bare, icon: .pause), main = button("Take over"), gone = button("Resume")
        gone.isHidden = true
        holder.addSubview(dock)
        dock.setButtons([pause, main, gone])
        let picture = NSRect(x: 12, y: 40, width: 316, height: 200)
        dock.place(on: picture)
        let strip = dock.strip(on: picture)
        XCTAssertTrue(picture.contains(strip))
        XCTAssertEqual(strip.midX, picture.midX, accuracy: 1)
        for one in [pause, main] { XCTAssertTrue(strip.contains(holder.convert(one.bounds, from: one)), one.title) }
        XCTAssertLessThanOrEqual(pause.frame.maxX, main.frame.minX)

        let middle = holder.convert(NSPoint(x: main.bounds.midX, y: main.bounds.midY), from: main)
        XCTAssertTrue(dock.hitTest(middle) === main)
        XCTAssertNil(dock.hitTest(NSPoint(x: strip.minX - 5, y: strip.midY)), "the room for its shadow is the picture's")
        dock.setShown(false, animated: false)
        XCTAssertNil(dock.hitTest(middle), "out of sight, nothing to press")
        XCTAssertEqual(dock.alphaValue, 0)
        dock.setShown(true, animated: false)
        XCTAssertTrue(dock.hitTest(middle) === main)
    }

    /// Bug class (review of PR 475): a hidden button gets no frame, so one that shows later needs the row laid out again.
    func testShowPageComesWithARealFrameWhenItIsOfferedLater() throws {
        let card = AgentGrantCardView(question: .checkout(origin: "https://shop.example"), agentName: "Claude Code", offersAlways: false)
        card.frame = NSRect(x: 0, y: 0, width: 640, height: 480)
        card.layoutSubtreeIfNeeded()
        let show = try XCTUnwrap(card.subviews.first { $0.identifier?.rawValue == "aere.agentGrant.showPage" })
        XCTAssertTrue(show.isHidden)
        card.offersShowPage = true
        card.layoutSubtreeIfNeeded()
        XCTAssertFalse(show.isHidden)
        XCTAssertGreaterThan(show.frame.width, 40)
        XCTAssertTrue(card.bounds.contains(show.frame))
    }

    func testAMenuCardsRowsAreAsWideAsTheCard() {
        let rows = [button("New Space", .row, icon: .plus), button("Downloads", .row, icon: .download)]
        ScribbleButtonRow.stack(rows, x: 14, width: 200, top: 10)
        XCTAssertEqual(rows.map(\.frame.minX), [5, 5])
        XCTAssertEqual(rows.map(\.frame.width), [218, 218])
        XCTAssertEqual(rows[0].frame.maxY, rows[1].frame.minY)
        for row in rows { XCTAssertGreaterThan(row.frame.width, row.intrinsicContentSize.width, row.title) }
    }
}
