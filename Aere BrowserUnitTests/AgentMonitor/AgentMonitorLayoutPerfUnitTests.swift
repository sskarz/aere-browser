@testable import Aere_Browser
import AppKit
import XCTest

/// (Perf, n8) The agent monitor card lays itself out on every `AgentMonitorCenter` change, and each layout measured the
/// button labels again. Lays one card out 2,000 times across the shapes it takes (thumbnails, ended, no page), checks
/// the buttons land where today's code puts them, and prints `PERF-MONITOR` lines. Uses only APIs main has too, so the
/// same file times main and a branch.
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

    /// Today's `buttonWidths`, copied, measuring every label afresh: the reference the card's buttons must match.
    private static func referenceWidths(_ card: AgentMonitorCardView, _ buttons: [AgentMonitorButton], room: CGFloat) -> [CGFloat] {
        guard !buttons.isEmpty else { return [] }
        func needed(_ button: AgentMonitorButton) -> CGFloat {
            let titles = button === card.pauseButton ? ["Pause", "Resume", button.title] : [button.title]
            return titles.map { button.oneLineWidth(for: $0) }.max() ?? 0
        }
        var titleSize: CGFloat = 13
        var needs: [CGFloat] = []
        while true {
            for button in buttons where button.titleSize != titleSize { button.titleSize = titleSize }
            needs = buttons.map(needed)
            if needs.reduce(0, +) <= room || titleSize <= 11 { break }
            titleSize -= 1
        }
        let equal = floor(room / CGFloat(buttons.count))
        var widths: [CGFloat]
        if needs.allSatisfy({ $0 <= equal }) || needs.reduce(0, +) > room {
            widths = Array(repeating: equal, count: buttons.count)
        } else {
            let spare = max(0, room - needs.reduce(0, +))
            widths = needs.map { floor($0 + spare / CGFloat(buttons.count)) }
        }
        widths[widths.count - 1] = max(widths[widths.count - 1], room - widths.dropLast().reduce(0, +))
        return widths
    }

    private func row(_ card: AgentMonitorCardView) -> [AgentMonitorButton] {
        [card.takeOverButton, card.pauseButton, card.stopButton, card.expandButton]
    }

    private func assertMatchesFresh(_ card: AgentMonitorCardView, _ shape: Shape, _ note: String) {
        let fresh = AgentMonitorCardView(frame: .zero)
        fresh.layout(aspect: 0.625, thumbnailCount: shape.thumbnails, ended: shape.ended, hasPage: shape.hasPage)
        XCTAssertEqual(card.frame.size, fresh.frame.size, note)
        for (mine, theirs) in zip(row(card), row(fresh)) {
            XCTAssertEqual(mine.isHidden, theirs.isHidden, "\(note) \(mine.title)")
            // A hidden button keeps the frame of the last layout that showed it (main does the same): not compared.
            if !theirs.isHidden { XCTAssertEqual(mine.frame, theirs.frame, "\(note) \(mine.title)") }
            XCTAssertEqual(mine.titleSize, theirs.titleSize, "\(note) \(mine.title)")
        }
        // And today's arithmetic, measured afresh on a third card's buttons.
        guard shape.hasPage else { return }
        let reference = AgentMonitorCardView(frame: .zero)
        let shown = shape.ended ? [reference.takeOverButton, reference.expandButton] : row(reference)
        let gap = AgentMonitorLayout.buttonGap
        let widths = Self.referenceWidths(reference, shown,
                                          room: AgentMonitorLayout.viewportWidth - CGFloat(shown.count - 1) * gap)
        var x = AgentMonitorLayout.pad
        let mine = shape.ended ? [card.takeOverButton, card.expandButton] : row(card)
        for (index, button) in mine.enumerated() {
            XCTAssertEqual(button.frame.minX, x, "\(note) \(button.title) x")
            XCTAssertEqual(button.frame.width, widths[index], "\(note) \(button.title) width")
            XCTAssertEqual(button.titleSize, shown[index].titleSize, "\(note) \(button.title) title size")
            x += widths[index] + gap
        }
    }

    func testMonitorLayoutIsTodaysLayoutAndQuick() {
        let card = AgentMonitorCardView(frame: .zero)
        // Every shape, in the order the run below meets them, matches a fresh card and today's arithmetic.
        for i in 0..<60 {
            let shape = Self.shape(i)
            card.layout(aspect: 0.625, thumbnailCount: shape.thumbnails, ended: shape.ended, hasPage: shape.hasPage)
            assertMatchesFresh(card, shape, "layout \(i)")
        }

        let layouts = 2_000
        var layoutMs: [Double] = []
        var moves = 0
        for _ in 0..<7 {
            layoutMs.append(perfMs {
                for i in 0..<layouts {
                    let shape = Self.shape(i)
                    if card.layout(aspect: 0.625, thumbnailCount: shape.thumbnails, ended: shape.ended,
                                   hasPage: shape.hasPage) {
                        moves += 1
                    }
                }
            })
        }
        XCTAssertGreaterThan(moves, 0)
        let last = Self.shape(layouts - 1)
        assertMatchesFresh(card, last, "after the run")
        print("PERF-MONITOR card layout x2000: median \(String(format: "%.3f", perfMedian(layoutMs))) ms")
    }
}
