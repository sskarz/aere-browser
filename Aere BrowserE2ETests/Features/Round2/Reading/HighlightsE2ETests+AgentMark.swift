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
        // In the page: both eyes are over the edge, and inside the picture.
        func numbers(_ pattern: String) throws -> [[Double]] {
            try NSRegularExpression(pattern: pattern).matches(in: svg, range: NSRange(svg.startIndex..., in: svg)).map { match in
                try (1..<match.numberOfRanges).map { try XCTUnwrap(Double((svg as NSString).substring(with: match.range(at: $0)))) }
            }
        }
        let place = try XCTUnwrap(numbers(#"translate\(([-\d.]+) ([-\d.]+)\) scale\(([-\d.]+)\)"#).first)
        let eyes = try numbers(#"class="eye" cx="([-\d.]+)" cy="([-\d.]+)" rx="([-\d.]+)" ry="([-\d.]+)""#)
        XCTAssertEqual(eyes.map { $0[0] < 0 }, [true, false], "one on each side")
        for eye in eyes {
            XCTAssertLessThan(place[1] + (eye[1] + eye[3]) * place[2], 23, "over the edge at 24")
            XCTAssertGreaterThan(place[1] + (eye[1] - eye[3]) * place[2], 4)
            XCTAssertTrue((6...28).contains(place[0] + eye[0] * place[2]))
        }
        XCTAssertFalse(svg.contains("'"), "No single quotes: the markup sits in a single-quoted JS string")
        XCTAssertFalse(svg.contains("url("), "nothing that needs an id in the page")

        let source = HighlightsScript.source
        XCTAssertTrue(source.contains(svg), "The page script carries the generated mark")
        XCTAssertFalse(source.contains("__AGENT_MARK__") || source.contains("__ACCENT"), "Every placeholder is filled")
        XCTAssertTrue(source.contains(".agent .tip { stroke: #c92a2a; }"), "Light accent")
        XCTAssertTrue(source.contains(".agent .tip { stroke: #ff6b6b; }"), "Dark accent")
    }
}
