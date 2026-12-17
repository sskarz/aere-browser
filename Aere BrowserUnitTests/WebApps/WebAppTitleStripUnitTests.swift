@testable import Aere_Browser
import AppKit
import XCTest

/// Bug class: a web app's title strip writes ink on a dark theme colour (or white on a light one), unreadable.
@MainActor
final class WebAppTitleStripUnitTests: AereUnitTestCase {
    func testTextColourFollowsTheStripsContrast() {
        func light(_ hex: String) throws -> Bool {
            WebAppTitleStripView.prefersLightText(on: try XCTUnwrap(WebAppTitleStripView.color(fromHex: hex), hex))
        }
        XCTAssertTrue(WebAppTitleStripView.prefersLightText(on: NSColor(srgbRed: 0, green: 0, blue: 0, alpha: 1)))
        XCTAssertFalse(WebAppTitleStripView.prefersLightText(on: NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)))
        // Dark theme colours take white; light ones take ink.
        for hex in ["#1A73E8", "#202124", "#6200EE", "#B00020"] { XCTAssertTrue(try light(hex), hex) }
        for hex in ["#FFFFFF", "#FFEB3B", "#E8F0FE", "#4CAF50"] { XCTAssertFalse(try light(hex), hex) }
        XCTAssertNil(WebAppTitleStripView.color(fromHex: "1A73E8"))
        XCTAssertNil(WebAppTitleStripView.color(fromHex: "#12345"))
    }
}
