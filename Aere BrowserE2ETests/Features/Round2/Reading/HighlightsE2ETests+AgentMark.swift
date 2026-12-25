@testable import Aere_Browser
import AppKit
import Foundation
import XCTest

/// The selection popup's Ask button wears Aere's agent mark: Cue looking over an edge, from the same lines as the sidebar's
/// Agents button (`CuePeek`, `CueArt`).
extension HighlightsE2ETests {
    func testAskButtonWearsTheSidebarsCue() throws {
        let svg = CuePeek.svg
        for (name, path) in [("card", CueArt.card), ("rule", CueArt.rule), ("edge", CuePeek.edge)] {
            XCTAssertTrue(svg.contains("d=\"\(ScribbleGlyph.svgPathData(path))\""), "the button's own \(name)")
        }
        XCTAssertEqual(svg.components(separatedBy: "class=\"eye\"").count, 3, "two eyes")
        XCTAssertFalse(svg.contains("'"), "No single quotes: the markup sits in a single-quoted JS string")
        XCTAssertFalse(svg.contains("url("), "nothing that needs an id in the page")

        let source = HighlightsScript.source
        XCTAssertTrue(source.contains(svg), "The page script carries the generated mark")
        XCTAssertFalse(source.contains("__AGENT_MARK__") || source.contains("__ACCENT"), "Every placeholder is filled")
        XCTAssertTrue(source.contains(".agent .tip { stroke: #c92a2a; }"), "Light accent")
        XCTAssertTrue(source.contains(".agent .tip { stroke: #ff6b6b; }"), "Dark accent")
    }
}
