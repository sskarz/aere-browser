@testable import Aere_Browser
import AppKit
import QuartzCore
import XCTest

/// (Paper Feed, 2026-12-16) The ink trail never restarts: its shape repeats exactly every period, so sliding the line by
/// one period lands on the same picture, and the pen's up-and-down matches the line at the pen.
@MainActor
final class InkFeedLayerUnitTests: AereUnitTestCase {
    private let geometry = InkFeedLayer.Geometry(penX: 57, midY: 16, amplitude: 4.6, wavelength: 23, lineWidth: 2, fadeLeft: 24)

    func testTheWritingRepeatsExactlyEveryPeriod() {
        for i in 0..<200 {
            let t = Double(i) * 0.137
            XCTAssertEqual(InkFeedLayer.height(at: t), InkFeedLayer.height(at: t + InkFeedLayer.period), accuracy: 1e-9)
            XCTAssertLessThanOrEqual(abs(InkFeedLayer.height(at: t)), 1.2, "stays inside the mark")
        }
        // One stroke takes 1.1 s; the paper moves one wavelength in that time.
        XCTAssertEqual(InkFeedLayer.speed(for: geometry) * CGFloat(InkFeedLayer.period / InkFeedLayer.strokes), 23, accuracy: 1e-9)
    }

    func testItSlidesExactlyOnePeriodAndThePenFollowsTheLine() throws {
        let feed = InkFeedLayer()
        feed.frame = CGRect(x: 0, y: 0, width: 64, height: 28)
        XCTAssertFalse(feed.isAnimating)
        feed.start()
        XCTAssertFalse(feed.isAnimating, "nothing to run before it's laid out…")
        feed.configure(geometry: geometry, ink: CGColor(gray: 0, alpha: 1), penColor: CGColor(red: 1, green: 0, blue: 0, alpha: 1))
        XCTAssertTrue(feed.isAnimating, "…then it starts by itself")
        feed.stop()
        XCTAssertFalse(feed.isAnimating)
        // The fade: clear at the left edge, solid from 24 pt to the pen, nothing right of the pen.
        let fade = try XCTUnwrap(feed.line.superlayer?.mask as? CAGradientLayer)
        let stops = try XCTUnwrap(fade.locations).map(\.doubleValue)
        XCTAssertEqual(stops.count, 4)
        XCTAssertEqual(stops, stops.sorted(), "stops in order")
        XCTAssertEqual(stops[1], 24.0 / 64, accuracy: 1e-9)
        XCTAssertEqual(stops[2], 57.0 / 64, accuracy: 1e-9)
        XCTAssertEqual(stops[3], 57.0 / 64, accuracy: 0.001)
        XCTAssertEqual(feed.pen.position.x, 57)
        XCTAssertEqual(feed.pen.position.y, 16 + 4.6 * CGFloat(InkFeedLayer.height(at: 0)), accuracy: 1e-6)
        let box = try XCTUnwrap(feed.line.path?.boundingBoxOfPath)
        XCTAssertLessThanOrEqual(box.minX, 0, "the line reaches the left edge")
        XCTAssertGreaterThanOrEqual(box.maxX, 57 + InkFeedLayer.speed(for: geometry) * CGFloat(InkFeedLayer.period) - 0.5,
                                    "and a whole period past the pen, written while it slides")
        feed.start()
        XCTAssertTrue(feed.isAnimating)
        let slide = try XCTUnwrap(feed.line.animation(forKey: "feed") as? CABasicAnimation)
        XCTAssertEqual(slide.duration, InkFeedLayer.period)
        XCTAssertEqual(slide.repeatCount, .infinity)
        XCTAssertEqual(try XCTUnwrap(slide.toValue as? CGFloat), -InkFeedLayer.speed(for: geometry) * CGFloat(InkFeedLayer.period),
                       accuracy: 1e-6)
        let bob = try XCTUnwrap(feed.pen.animation(forKey: "pen") as? CAKeyframeAnimation)
        let values = try XCTUnwrap(bob.values as? [CGFloat])
        XCTAssertEqual(try XCTUnwrap(values.first), try XCTUnwrap(values.last), accuracy: 1e-9, "the pen's loop closes")
        feed.stop()
        XCTAssertFalse(feed.isAnimating)
    }

    func testWithoutAPenOnlyTheLineSlides() throws {
        let feed = InkFeedLayer()
        feed.showsPen = false
        feed.frame = CGRect(x: 0, y: 0, width: 44, height: 18)
        feed.configure(geometry: .init(penX: 41, midY: 9, amplitude: 4.5, wavelength: 15, lineWidth: 2, fadeLeft: 12,
                                       fadeRight: 8), ink: CGColor(gray: 0, alpha: 1), penColor: nil)
        let stops = try XCTUnwrap((feed.line.superlayer?.mask as? CAGradientLayer)?.locations).map(\.doubleValue)
        XCTAssertEqual(stops, [0, 12.0 / 44, 33.0 / 44, 41.0 / 44].map { $0 }, "fades in and out, ends at the tip")
        feed.start()
        XCTAssertTrue(feed.isAnimating)
        XCTAssertTrue(feed.pen.isHidden)
        XCTAssertNil(feed.pen.animation(forKey: "pen"))
    }
}
