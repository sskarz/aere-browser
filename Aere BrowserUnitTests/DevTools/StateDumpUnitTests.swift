@testable import Aere_Browser
import Foundation
import XCTest

/// Bug class: a state dump that gives away more than which tabs are open.
final class StateDumpUnitTests: AereUnitTestCase {
    func testAddressesLoseWhatCanBeSecret() {
        func shown(_ address: String) -> String? { StateDump.address(URL(string: address)) }
        XCTAssertEqual(shown("https://me:secret@site.example/a?b=1#c"), "https://site.example/a?b=…")
        XCTAssertEqual(shown("https://me@site.example/"), "https://site.example/")
        XCTAssertEqual(shown("https://site.example/a%20b?token=%2Fx&y=2"), "https://site.example/a%20b?token=…&y=…")
        XCTAssertEqual(shown("https://site.example/reset?secret"), "https://site.example/reset?…=…")
        XCTAssertEqual(shown("https://site.example/#access_token=secret"), "https://site.example/")
        XCTAssertEqual(shown("data:text/html,<p>secret"), "data:")
        XCTAssertNil(StateDump.address(nil))
    }

    func testTheFileIsReadableOnlyByItsOwner() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("state-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: file) }
        StateDump.write(Data("old".utf8), to: file)
        StateDump.write(Data("new".utf8), to: file)
        XCTAssertEqual(try Data(contentsOf: file), Data("new".utf8))
        let mode = try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int
        XCTAssertEqual(mode, 0o600)
    }
}
