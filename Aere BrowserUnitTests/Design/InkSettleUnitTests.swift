@testable import Aere_Browser
import XCTest

/// (docs/features/smooth-transitions.md) The numbers behind what opens, closes and switches in the browser. Bug class: a
/// change in the middle of another that jumps, a panel that shows paper at the card's edge as it passes its mark, a small
/// thing that bounces like a big one.
@MainActor
final class InkSettleUnitTests: AereUnitTestCase {
    typealias M = SplitSpringMath
    typealias Place = InkSettle.Place

    func testBothFeelsSettleWithinTheirLength() {
        for (feel, past) in [(InkSettle.Feel.panel, 0.03...0.06), (.far, 0.005...0.02), (.page, 0.0...0.002), (.quiet, 0.0...0.012)] {
            let edge = feel.edge(from: 400)
            XCTAssertEqual(edge.value(at: 0), 400)
            let furthest = M.times(1).map { edge.value(at: $0) }.min() ?? 0
            XCTAssertTrue(past.contains(-furthest / 400), "\(feel) goes \(-furthest / 400) past")
            for i in 0...50 { XCTAssertLessThan(abs(edge.value(at: feel.length + Double(i) / 100)), 1.5, "\(feel)") }
            for t in [0.02, 0.1, 0.2] {
                XCTAssertEqual(edge.velocity(at: t), (edge.value(at: t + 1e-5) - edge.value(at: t - 1e-5)) / 2e-5, accuracy: 1)
            }
        }
        XCTAssertLessThan(InkSettle.Feel.quiet.length, InkSettle.Feel.panel.length)
    }

    func testAChangeInTheMiddleOfAnotherGoesOnAtItsSpeed() {
        for feel in [InkSettle.Feel.panel, .page, .far, .quiet] {
            let first = feel.edge(from: 390)
            for t in [0.02, 0.1, 0.25] {
                let place = Place(frame: CGRect(x: 1000, y: 0, width: 390, height: 900), shift: CGVector(dx: first.value(at: t), dy: 0),
                                  speed: CGVector(dx: first.velocity(at: t), dy: 0))
                // Back where it came from.
                let frame = CGRect(x: 1390, y: 0, width: 390, height: 900)
                let second = feel.edge(from: place.start(for: frame).dx, velocity: place.speed.dx)
                XCTAssertEqual(frame.minX + second.value(at: 0), place.shown.minX, accuracy: 1e-6, "no jump")
                XCTAssertEqual(second.velocity(at: 0), first.velocity(at: t), accuracy: 1, "nor a stop")
            }
        }
    }

    func testWhereAViewStartsKeepsItsEdgeOrItsMiddle() {
        let place = Place(frame: CGRect(x: 100, y: 50, width: 200, height: 40), shift: CGVector(dx: 10, dy: -5))
        let frame = CGRect(x: 300, y: 80, width: 100, height: 40)
        XCTAssertEqual(place.start(for: frame), CGVector(dx: -190, dy: -35))
        XCTAssertEqual(place.start(for: frame, keeping: .center), CGVector(dx: -140, dy: -35))
        XCTAssertEqual(place.start(for: frame, keeping: .trailing), CGVector(dx: -90, dy: -35))
    }

    func testAPanelPastItsMarkStillReachesTheCardsEdge() {
        let width: CGFloat = 390
        for dx: CGFloat in [200, 0, -5, -18] {
            let transform = CATransform3DGetAffineTransform(InkSettle.transform(dx: dx, dy: 0, width: width))
            // (A layer turns about its middle: AppKit's layers have theirs at the corner, so the picture reaches from dx.)
            let shown = CGRect(x: 0, y: 0, width: width, height: 900).applying(transform)
            XCTAssertEqual(shown.minX, dx, accuracy: 1e-6)
            XCTAssertEqual(shown.maxX, max(width, width + dx), accuracy: 1e-6, "no paper beside it")
        }
        // What isn't at the edge only moves.
        XCTAssertTrue(CATransform3DEqualToTransform(InkSettle.transform(dx: -18, dy: 3, width: nil), CATransform3DMakeTranslation(-18, 3, 0)))
    }
}
