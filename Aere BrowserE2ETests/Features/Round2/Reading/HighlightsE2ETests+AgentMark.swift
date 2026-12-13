@testable import Aere_Browser
import AppKit
import Foundation
import XCTest

/// (2026-12-13) The selection popup's Ask button wears Aere's agent mark: the same pen nib the sidebar's Agent button
/// draws, generated from `ScribbleGlyph.agent` (one source of truth), not the old speech bubble.
extension HighlightsE2ETests {
    func testAskButtonUsesTheSidebarAgentNib() throws {
        let svg = ScribbleGlyph.agentMarkSVG()
        let box = CGRect(x: 0, y: 0, width: 30, height: 30)
        let ink = ScribbleGlyph.svgPathData(ScribbleGlyph.agent.path(in: box, seed: ScribbleGlyph.agentMarkSeed))
        let tip = ScribbleGlyph.svgPathData(ScribbleGlyph.agentTip(in: box))
        XCTAssertTrue(svg.contains("d=\"\(ink)\""), "The ink is the sidebar nib's own path")
        XCTAssertTrue(svg.contains("d=\"\(tip)\""), "The red tip is the sidebar nib's own tip")
        XCTAssertFalse(svg.contains("'"), "No single quotes: the markup sits in a single-quoted JS string")
        XCTAssertEqual(ScribbleGlyph.agentMarkSeed, AgentPaneButton().seed, "Same seed as the sidebar's Agent button")

        let source = HighlightsScript.source
        XCTAssertTrue(source.contains(svg), "The page script carries the generated mark")
        XCTAssertFalse(source.contains("__AGENT_MARK__") || source.contains("__ACCENT"), "Every placeholder is filled")
        XCTAssertFalse(source.contains("M3 3.2 C 6 2.6"), "The old speech bubble is gone")
        XCTAssertTrue(source.contains(".agent .tip { fill: #c92a2a; }"), "Light accent")
        XCTAssertTrue(source.contains(".agent .tip { fill: #ff6b6b; }"), "Dark accent")
    }
}
