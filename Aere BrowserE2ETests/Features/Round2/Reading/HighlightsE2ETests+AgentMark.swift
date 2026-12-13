@testable import Aere_Browser
import AppKit
import Foundation
import XCTest

/// (2026-12-13) The selection popup's Ask button wears Aere's agent mark (since the footer redesign the "Ink tap": a
/// dot and a red stroke, no longer a pen nib): the same mark the sidebar's Agent button
/// draws, generated from `ScribbleGlyph.agent` (one source of truth), not the old speech bubble.
extension HighlightsE2ETests {
    func testAskButtonUsesTheSidebarAgentNib() throws {
        let svg = ScribbleGlyph.agentMarkSVG()
        // The box the sidebar's Agent button really draws its glyph in, from its live frame.
        let button = AgentPaneButton()
        XCTAssertEqual(button.lineWidth, ScribbleIconButton.defaultLineWidth, "Same stroke as the sidebar button")
        let inset = button.bounds.insetBy(dx: ScribbleIconButton.glyphInset, dy: ScribbleIconButton.glyphInset)
        let box = CGRect(origin: .zero, size: inset.size)
        XCTAssertEqual(box, ScribbleGlyph.agentMarkBox)
        let ink = ScribbleGlyph.svgPathData(ScribbleGlyph.agent.path(in: box, seed: button.seed))
        let tip = ScribbleGlyph.svgPathData(ScribbleGlyph.agentTip(in: box))
        XCTAssertTrue(svg.contains("d=\"\(ink)\""), "The ink is the sidebar mark's own path")
        XCTAssertTrue(svg.contains("d=\"\(tip)\""), "The red stroke is the sidebar mark's own")
        XCTAssertFalse(svg.contains("'"), "No single quotes: the markup sits in a single-quoted JS string")
        XCTAssertEqual(ScribbleGlyph.agentMarkSeed, button.seed, "Same seed as the sidebar's Agent button")
        XCTAssertTrue(svg.contains("stroke-width=\"\(ScribbleIconButton.defaultLineWidth)\""))

        let source = HighlightsScript.source
        XCTAssertTrue(source.contains(svg), "The page script carries the generated mark")
        XCTAssertFalse(source.contains("__AGENT_MARK__") || source.contains("__ACCENT"), "Every placeholder is filled")
        XCTAssertFalse(source.contains("M3 3.2 C 6 2.6"), "The old speech bubble is gone")
        XCTAssertTrue(source.contains(".agent .tip { fill: #c92a2a; }"), "Light accent")
        XCTAssertTrue(source.contains(".agent .tip { fill: #ff6b6b; }"), "Dark accent")
    }
}
