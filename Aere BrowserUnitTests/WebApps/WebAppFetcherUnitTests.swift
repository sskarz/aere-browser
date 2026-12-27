@testable import Aere_Browser
import XCTest

/// Bug class: a page on the public web makes Aere ask a machine on the person's own network, by a public name that leads there.
final class WebAppFetcherUnitTests: AereUnitTestCase {
    private func leadsInside(_ address: String, from page: String?, inside: Set<String>) throws -> Bool {
        WebAppFetcher.leadsToPrivateAddress(try XCTUnwrap(URL(string: address)), from: page) { !inside.contains($0) }
    }

    func testAPublicNameWithAPrivateAddressIsRefusedOnlyForAPublicPage() throws {
        XCTAssertTrue(try leadsInside("https://sneaky.example.com/icon.png", from: "example.org", inside: ["sneaky.example.com"]))
        XCTAssertFalse(try leadsInside("https://cdn.example.com/icon.png", from: "example.org", inside: []))
        // A company's site on its own network keeps its icons, from itself and from its other names.
        XCTAssertFalse(try leadsInside("https://app.example.com/icon.png", from: "app.example.com", inside: ["app.example.com"]))
        XCTAssertFalse(try leadsInside("https://cdn.example.com/icon.png", from: "app.example.com", inside: ["app.example.com", "cdn.example.com"]))
        // A local page may ask anywhere, as before.
        XCTAssertFalse(try leadsInside("http://sneaky.example.com/icon.png", from: "localhost", inside: ["sneaky.example.com"]))
        XCTAssertFalse(try leadsInside("http://sneaky.example.com/icon.png", from: nil, inside: ["sneaky.example.com"]))
    }
}
