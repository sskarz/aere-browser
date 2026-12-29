@testable import Aere_Browser
import Foundation
import XCTest

/// Which pages follow Aere's look, and the script that turns them.
@MainActor
final class PageLookUnitTests: AereUnitTestCase {
    func testSitesOnThisMacAreLocal() {
        for address in ["http://localhost:3000/", "http://app.localhost/", "http://127.0.0.1:8080", "http://127.1.2.3/", "http://0.0.0.0:5173/", "http://[::1]:4000/"] {
            XCTAssertTrue(PageLook.isLocal(URL(string: address)), address)
        }
        for address in ["https://example.com/", "https://localhost.example.com/", "https://notlocalhost/", "https://128.0.0.1/"] {
            XCTAssertFalse(PageLook.isLocal(URL(string: address)), address)
        }
        XCTAssertFalse(PageLook.isLocal(nil))
    }

    func testTheScriptIsFilledIn() {
        let both = PageLookScript.source(on: true, isChosen: true, makesDark: true), light = PageLookScript.source(on: true, isChosen: false, makesDark: false)
        let off = PageLookScript.source(on: false, isChosen: true, makesDark: true)
        XCTAssertTrue(both.contains("const ON = true, CHOSEN = true;") && both.contains("'dark light'"))
        XCTAssertTrue(light.contains("const ON = true, CHOSEN = false;") && light.contains("'light'.split"))
        XCTAssertTrue(off.contains("const ON = false, CHOSEN = false;") && off.count < 1_000, "\(off.count)")
        for source in [both, light, off] {
            XCTAssertFalse(source.contains("__ON__") || source.contains("__MAKES__") || source.contains("__CHOSEN__"))
            XCTAssertTrue(source.hasSuffix("})();"))
        }
    }

    /// The old "off" answers meant "not forced"; now they would mean "light".
    func testOldOffAnswersAreForgotten() throws {
        let file = FileManager.default.temporaryDirectory.appending(path: "aere-look-\(UUID().uuidString).sqlite")
        defer { try? FileManager.default.removeItem(at: file) }
        let db = try SQLiteConnection(url: file)
        try db.execute("""
        CREATE TABLE site_settings (profile_id TEXT, origin TEXT, zoom REAL, force_dark INTEGER);
        INSERT INTO site_settings VALUES ('p', 'off', NULL, 0), ('p', 'off and zoomed', 1.5, 0), ('p', 'on', NULL, 1);
        """)
        try AereStore.forgetOldLightAnswers(db)
        var rows: [String] = []
        try db.query("SELECT origin, IFNULL(force_dark, 'none') FROM site_settings ORDER BY origin") { row in
            rows.append("\(row.string(0) ?? ""): \(row.string(1) ?? "")")
        }
        XCTAssertEqual(rows, ["off and zoomed: none", "on: 1"])
    }
}
