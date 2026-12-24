import Foundation
import XCTest
@testable import Aere_Browser

/// What a page of another Mac's agent may load by itself (`RemoteGuestShield`).
final class RemoteGuestShieldUnitTests: XCTestCase {
    private struct Rule: Decodable {
        struct Trigger: Decodable { var filter: String; var types: [String]?; enum CodingKeys: String, CodingKey { case filter = "url-filter", types = "resource-type" } }
        struct Action: Decodable { var type: String }
        var trigger: Trigger, action: Action
    }

    /// As WebKit goes through a list: the last rule that fits decides.
    private func blocks(_ address: String, as type: String = "fetch", ports: [Int]) throws -> Bool {
        let rules = try JSONDecoder().decode([Rule].self, from: Data(RemoteGuestShield.rulesJSON(ports: ports).utf8))
        return rules.last { $0.trigger.types?.contains(type) != false && address.range(of: $0.trigger.filter, options: [.regularExpression, .caseInsensitive]) != nil }?.action.type == "block"
    }

    func testOnlyTheOtherMacsSitesAreOpenAtThisMacsAddress() throws {
        for address in ["http://localhost/", "http://localhost:3000/a", "https://localhost./", "ws://app.localhost:3000/", "http://me@localhost:80/", "http://127.0.0.1:43001/",
                        "http://127.8.9.1/", "http://0.0.0.0:3000/", "http://[::1]:3000/", "http://[::]/", "http://[::ffff:7f00:1]/", "http://localhost:43002/", "http://localhost:4300/"] {
            XCTAssertTrue(try blocks(address, ports: [43_000, 43_001]), address)
        }
        for address in ["http://localhost:43000/", "ws://localhost:43001/live", "https://example.com/", "https://notlocalhost.com/", "https://localhost.example.com/",
                        "https://example.com/?next=http://localhost:3000/", "http://10.127.0.1/", "https://127.example.com/"] {
            XCTAssertFalse(try blocks(address, ports: [43_000, 43_001]), address)
        }
        // A new window is for the gate to decide. What it loads isn't.
        XCTAssertFalse(try blocks("http://localhost:3000/", as: "popup", ports: [43_000]))
        for type in ["document", "image", "script", "raw", "websocket", "other"] {
            XCTAssertTrue(try blocks("http://localhost:3000/", as: type, ports: [43_000]), type)
        }
    }
}
