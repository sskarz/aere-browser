@testable import Aere_Browser
import XCTest

/// (Ink spring, docs/features/split-spring.md) The numbers behind Split View's motion and where panes come from and go to.
/// Bug class: a spring that never settles or jumps when it is interrupted, paper showing along the card's edge as a page
/// passes its mark, a pane that comes in from the wrong side, a divider that runs away past its limit.
@MainActor
final class SplitSpringUnitTests: AereUnitTestCase {
    typealias T = AereMotion.Timing.SplitSpring
    typealias M = SplitSpringMath
    private let card = CGRect(x: 0, y: 0, width: 1330, height: 984)
    private var left: CGRect { CGRect(x: 0, y: 0, width: 661, height: 984) }
    private var right: CGRect { CGRect(x: 669, y: 0, width: 661, height: 984) }

    func testAnEdgePassesItsMarkALittleAndSettles() {
        let edge = M.Edge(from: 1330, to: 661)
        XCTAssertEqual(edge.value(at: 0), 1330)
        let furthest = M.times(1).map { edge.value(at: $0) }.min() ?? 0
        XCTAssertEqual((661 - furthest) / 669, 0.046, accuracy: 0.01, "about 5 % past")
        for i in 0...100 { XCTAssertLessThan(abs(edge.value(at: T.settle + Double(i) / 100) - 661), 0.5) }
        // The speed is the slope of the way.
        for t in [0.02, 0.1, 0.2, 0.4] {
            XCTAssertEqual(edge.velocity(at: t), (edge.value(at: t + 1e-5) - edge.value(at: t - 1e-5)) / 2e-5, accuracy: 1)
        }
    }

    func testAChangeInTheMiddleOfAnotherGoesOnWithoutAJump() {
        let first = M.Path(from: .init(card), to: left)
        for t in [0.01, 0.08, 0.17, 0.3] {
            let pose = first.pose(at: t)
            let second = M.Path(from: pose, to: right)
            XCTAssertEqual(second.pose(at: 0), pose, "same place, same speed")
            let step = 1.0 / 240
            XCTAssertEqual(second.pose(at: step).maxX, first.pose(at: t).maxX + pose.speed[2] * step, accuracy: 3)
            XCTAssertEqual(second.pose(at: 1).rect.minX, 669, accuracy: 0.5)
        }
    }

    func testNoPaperShowsAlongTheCardsEdge() {
        // In from the right: past its mark, its outer edge stays on the card's.
        let incoming = M.Path(from: .init(right.offsetBy(dx: 669, dy: 0)), to: right)
        XCTAssertTrue(M.times(T.settle).contains { incoming.pose(at: $0).maxX < card.maxX - 10 }, "the spring itself goes past")
        for t in M.times(T.settle) {
            let shown = incoming.shown(at: t, in: card)
            XCTAssertGreaterThanOrEqual(shown.maxX, card.maxX - 1e-6)
            XCTAssertLessThan(shown.width, right.width * 1.09, "stretched a little at most")
        }
        // A pane on its way across the card (a swap) is not pinned to the edge it goes to.
        let crossing = M.Path(from: .init(right), to: left)
        XCTAssertGreaterThan(crossing.shown(at: 0.02, in: card).minX, 400)
    }

    func testAChangeWhileAnEdgeIsPinnedStartsFromTheCardsEdge() {
        let incoming = M.Path(from: .init(right.offsetBy(dx: 669, dy: 0)), to: right)
        for t in M.times(T.settle) {
            let pose = incoming.handOver(at: t, in: card)
            XCTAssertEqual(pose.rect.minX, incoming.shown(at: t, in: card).minX, accuracy: 1e-6)
            XCTAssertEqual(pose.rect.maxX, incoming.shown(at: t, in: card).maxX, accuracy: 1e-6, "from what is on screen")
            // Another layout in which it stays at that edge: no card shows beside it.
            let next = M.Path(from: pose, to: CGRect(x: 0, y: 496, width: 1330, height: 488))
            for later in M.times(T.settle) { XCTAssertGreaterThanOrEqual(next.shown(at: later, in: card).maxX, card.maxX - 1e-6) }
        }
    }

    func testPanesComeFromAndGoToTheirOwnEdge() {
        let gap: CGFloat = 8
        let two = SplitArrangement(kind: .horizontal, rects: [left, right])
        // A second pane at the right / left of the page that filled the card: the gap between them stays the gap.
        XCTAssertEqual(two.offstage(1, card: card, gap: gap) { $0 == 0 ? self.card : nil }.minX, card.maxX + gap)
        XCTAssertEqual(two.offstage(0, card: card, gap: gap) { $0 == 1 ? self.card : nil }.maxX, card.minX - gap)
        // Between two others: shut at their seam.
        let three = SplitArrangement(kind: .horizontal, rects: (0..<3).map { CGRect(x: CGFloat($0) * 446, y: 0, width: 438, height: 984) })
        let middle = three.offstage(1, card: card, gap: gap) { $0 == 0 ? self.left : self.right }
        XCTAssertEqual(middle.width, 0)
        XCTAssertEqual(middle.minX, 665)
        // Stacked: over the top and the bottom.
        let top = CGRect(x: 0, y: 0, width: 1330, height: 488), bottom = CGRect(x: 0, y: 496, width: 1330, height: 488)
        let stacked = SplitArrangement(kind: .vertical, rects: [top, bottom])
        XCTAssertEqual(stacked.offstage(1, card: card, gap: gap) { $0 == 0 ? self.card : nil }.minY, card.maxY + gap)
        XCTAssertEqual(stacked.offstage(0, card: card, gap: gap) { $0 == 1 ? self.card : nil }.maxY, card.minY - gap)
        // A grid's second row comes from below; no neighbour at all still leaves the card.
        let grid = SplitArrangement(kind: .grid, rects: [CGRect(x: 0, y: 0, width: 661, height: 488), CGRect(x: 669, y: 0, width: 661, height: 488), bottom])
        XCTAssertGreaterThanOrEqual(grid.offstage(2, card: card, gap: gap) { _ in nil }.minY, card.maxY)
        XCTAssertLessThanOrEqual(grid.offstage(0, card: card, gap: gap) { _ in nil }.maxX, card.minX)
        // A grid's fourth pane comes in from the right, as the third gives up its right half: no card between them.
        let quarter = CGRect(x: 669, y: 496, width: 661, height: 488)
        let four = SplitArrangement(kind: .grid, rects: [CGRect(x: 0, y: 0, width: 661, height: 488), CGRect(x: 669, y: 0, width: 661, height: 488),
                                                         CGRect(x: 0, y: 496, width: 661, height: 488), quarter])
        let from = four.offstage(3, card: card, gap: gap) { _ in nil }
        XCTAssertEqual(from.minY, quarter.minY)
        XCTAssertEqual(from.minX, card.maxX + gap)
        let third = M.Path(from: .init(bottom), to: four.rects[2]), fourth = M.Path(from: .init(from), to: quarter)
        for t in M.times(T.settle) { XCTAssertEqual(fourth.shown(at: t, in: card).minX - third.shown(at: t, in: card).maxX, gap, accuracy: 1e-6) }
        XCTAssertGreaterThanOrEqual(two.offstage(0, card: card, gap: gap) { _ in nil }.minX, card.maxX)
    }

    func testADividerGivesLessAndLessPastItsLimit() {
        XCTAssertEqual(M.rubberBand(0), 0)
        XCTAssertEqual(M.rubberBand(.nan), 0)
        XCTAssertEqual(M.rubberBand(-60), -M.rubberBand(60))
        var last: CGFloat = 0, step = CGFloat.infinity
        for over in stride(from: CGFloat(10), through: 2000, by: 10) {
            let give = M.rubberBand(over)
            XCTAssertGreaterThan(give, last)
            XCTAssertLessThan(give, T.rubberMaximum)
            XCTAssertLessThanOrEqual(give - last, step + 1e-9)
            (step, last) = (give - last, give)
        }
        XCTAssertLessThan(M.rubberBand(10), 10, "less than the pointer")
    }

    func testTheLineBendsAsItLandsAndComesToRest() {
        let edge = M.Edge(from: 1330, to: 661)
        let bow = M.bow(times: M.times(T.line, rate: T.bowRate)) { edge.value(at: $0) }.map(\.offset)
        let most = bow.map(abs).max() ?? 0
        XCTAssertGreaterThan(most, 4, "it can be seen")
        XCTAssertLessThanOrEqual(most, CGFloat(T.bowMaximum))
        XCTAssertEqual(bow.first ?? 1, 0)
        XCTAssertLessThan(abs(bow.last ?? 9), 0.5)
        XCTAssertTrue(M.bow(times: M.times(T.line)) { _ in 300 }.allSatisfy { $0.offset == 0 }, "a line that stays is straight")
    }
}
