@testable import Aere_Browser
import XCTest

/// The colors of a shared page are written into the file both apps share, which can't use the Mac's theme.
final class SharedSpacePaperUnitTests: XCTestCase {
    func testTheSharedPageHasTheThemesColors() {
        XCTAssertEqual([SharedSpaceExport.Paper.paper, SharedSpaceExport.Paper.card, SharedSpaceExport.Paper.ink, SharedSpaceExport.Paper.secondary, SharedSpaceExport.Paper.accent, SharedSpaceExport.Paper.dots],
                       [AereTheme.Swatch.paper, .card, .ink, .inkSecondary, .accent, .dots].map(\.light))
        XCTAssertEqual(SharedSpaceLimits.maxName, Workspace.maxNameLength)
        XCTAssertTrue(SharedSpaceExport.html(SharedSpaceDocument(name: "x")).contains("html{background:#f7f5ef;"))
    }
}
