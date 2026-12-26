@testable import Aere_Browser
import XCTest

/// (2026-12-26) What another device hands to this Mac opens only if it is a web page, from Aere or from any other app.
final class HandedPageUnitTests: XCTestCase {
    func testOnlyWebPagesAreTaken() {
        func page(_ type: String, _ address: String?) -> String? {
            let activity = NSUserActivity(activityType: type)
            // (Apple's own check stops the app for any other scheme.)
            if let address { activity.webpageURL = URL(string: address) }
            return HandoffPolicy.page(from: activity)?.absoluteString
        }
        XCTAssertEqual(page(HandoffPolicy.activityType, "https://example.com/a?b=1"), "https://example.com/a?b=1")
        XCTAssertEqual(page(NSUserActivityTypeBrowsingWeb, "http://example.com/"), "http://example.com/")
        XCTAssertNil(page(HandoffPolicy.activityType, nil))
        XCTAssertNil(page("com.example.other", "https://example.com/"))
    }

    /// Without it macOS never offers the page.
    func testTheKindIsDeclared() {
        let declared = Bundle(for: AereAppController.self).object(forInfoDictionaryKey: "NSUserActivityTypes") as? [String] ?? []
        XCTAssertTrue(declared.contains(HandoffPolicy.activityType) && declared.contains(NSUserActivityTypeBrowsingWeb))
    }
}
