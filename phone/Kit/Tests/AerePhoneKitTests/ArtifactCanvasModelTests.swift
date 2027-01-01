import AereAgentKit
@testable import AerePhoneKit
import XCTest

/// The full-screen artifact canvas layout and quiet top-left chrome (`a26`).
final class ArtifactCanvasModelTests: XCTestCase {
    func testArtifactCanvasFillsWholeDisplayOnDuo() {
        XCTAssertTrue(ArtifactCanvasLayout.isFullScreen(topIsArtifact: true))
        XCTAssertFalse(ArtifactCanvasLayout.isFullScreen(topIsArtifact: false))
        XCTAssertFalse(ArtifactCanvasLayout.showsSidebar(isWide: true, keepsSide: true, hasPanel: false, topIsArtifact: true), "full-screen artifact hides the sidebar")
        XCTAssertTrue(ArtifactCanvasLayout.showsSidebar(isWide: true, keepsSide: true, hasPanel: false, topIsArtifact: false))
        XCTAssertFalse(ArtifactCanvasLayout.showsSidebar(isWide: true, keepsSide: true, hasPanel: true, topIsArtifact: false))
        XCTAssertFalse(ArtifactCanvasLayout.showsSplit(isWide: true, hasPanel: true, topIsArtifact: true), "an opened artifact never sits beside the chat")
        XCTAssertTrue(ArtifactCanvasLayout.showsSplit(isWide: true, hasPanel: true, topIsArtifact: false))
        XCTAssertFalse(ArtifactCanvasLayout.showsSplit(isWide: false, hasPanel: true, topIsArtifact: false))
        XCTAssertTrue(ArtifactCanvasLayout.stripCarriesArtifactControls(hasStrip: true, topIsArtifact: true))
        XCTAssertFalse(ArtifactCanvasLayout.stripCarriesArtifactControls(hasStrip: true, topIsArtifact: false))
        XCTAssertFalse(ArtifactCanvasLayout.stripCarriesArtifactControls(hasStrip: false, topIsArtifact: true))
    }

    func testVersionTitleFormat() {
        XCTAssertEqual(ArtifactCanvasChrome.versionTitle(version: 3, title: "Three ways"), "3  Three ways")
        XCTAssertEqual(ArtifactCanvasChrome.versionTitle(version: 12, title: "Pricing page"), "12  Pricing page")
    }
}
