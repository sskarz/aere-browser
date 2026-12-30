@testable import Aere_Browser
import AppKit
import XCTest

/// (Perf, n8) The agent monitor card lays itself out on every `AgentMonitorCenter` change. Lays one card out 2,000 times
/// across the shapes it takes (thumbnails, ended, no page), checks that the buttons land where a fresh card puts them, and
/// prints `PERF-MONITOR` lines.
@MainActor
final class AgentMonitorLayoutPerfUnitTests: AereUnitTestCase {
    private func perfMs(_ body: () -> Void) -> Double {
        let start = ContinuousClock.now
        body()
        let took = start.duration(to: .now).components
        return Double(took.seconds) * 1_000 + Double(took.attoseconds) / 1e15
    }

    private func perfMedian(_ values: [Double]) -> Double {
        let sorted = values.sorted()
        return sorted.isEmpty ? 0 : sorted[sorted.count / 2]
    }

    private struct Shape { var thumbnails: Int, ended: Bool, hasPage: Bool }

    private static func shape(_ i: Int) -> Shape {
        Shape(thumbnails: i % 3 == 0 ? 0 : 3, ended: i % 4 == 3, hasPage: i % 5 != 4)
    }

    private func lay(_ card: AgentMonitorCardView, _ shape: Shape) -> Bool {
        card.layout(aspect: 0.625, thumbnailCount: shape.thumbnails, mode: shape.ended ? .over : .working, ended: shape.ended,
                    hasPage: shape.hasPage)
    }

    private func assertMatchesFresh(_ card: AgentMonitorCardView, _ shape: Shape, _ note: String) {
        let fresh = AgentMonitorCardView(frame: .zero)
        _ = lay(fresh, shape)
        XCTAssertEqual(card.frame.size, fresh.frame.size, note)
        func buttons(_ card: AgentMonitorCardView) -> [AgentMonitorButton] {
            [card.stopButton, card.expandButton, card.pauseButton, card.takeOverButton, card.resumeButton, card.openButton]
        }
        for (mine, theirs) in zip(buttons(card), buttons(fresh)) {
            let name = mine.identifier?.rawValue ?? ""
            XCTAssertEqual(mine.isHidden, theirs.isHidden, "\(note) \(name)")
            // A hidden button keeps the frame of the last layout that showed it: not compared.
            if !theirs.isHidden { XCTAssertEqual(mine.frame, theirs.frame, "\(note) \(name)") }
        }
        if shape.hasPage { XCTAssertEqual(card.dock.frame, fresh.dock.frame, note) }
    }

    func testMonitorLayoutIsTheSameAfterAnyOtherAndQuick() {
        let card = AgentMonitorCardView(frame: .zero)
        // Every shape, in the order the run below meets them, matches a fresh card.
        for i in 0..<60 {
            let shape = Self.shape(i)
            _ = lay(card, shape)
            assertMatchesFresh(card, shape, "layout \(i)")
        }

        let layouts = 2_000
        var layoutMs: [Double] = []
        var moves = 0
        for _ in 0..<7 {
            layoutMs.append(perfMs {
                for i in 0..<layouts {
                    let shape = Self.shape(i)
                    if lay(card, shape) { moves += 1 }
                }
            })
        }
        XCTAssertGreaterThan(moves, 0)
        let last = Self.shape(layouts - 1)
        assertMatchesFresh(card, last, "after the run")
        print("PERF-MONITOR card layout x2000: median \(String(format: "%.3f", perfMedian(layoutMs))) ms")
    }
}
