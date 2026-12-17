@testable import Aere_Browser
import XCTest

/// Undo of a deleted search keyword and of Restore Defaults.
@MainActor
final class SiteSearchUndoUnitTests: AereUnitTestCase {
    private let suite = "aere.unit.siteSearch.\(UUID().uuidString)"
    private lazy var defaults = UserDefaults(suiteName: suite)!
    private lazy var searches = SiteSearchSettings(defaults: defaults)
    private var keywords: [String] { searches.engines.map(\.keyword) }

    override func tearDownWithError() throws {
        defaults.removePersistentDomain(forName: suite)
        try super.tearDownWithError()
    }

    func testADeletedKeywordComesBackInItsPlace() throws {
        let before = searches.engines
        let first = try XCTUnwrap(searches.remove(id: before[0].id)), second = try XCTUnwrap(searches.remove(id: before[1].id))
        XCTAssertTrue(searches.putBack(second))
        XCTAssertTrue(searches.putBack(first))
        XCTAssertEqual(searches.engines, before)
        XCTAssertEqual(SiteSearchSettings(defaults: defaults).engines, before, "saved too")
    }

    func testAKeywordTakenMeanwhileStaysWhereItIs() throws {
        let gone = try XCTUnwrap(searches.remove(id: searches.engines[0].id))
        XCTAssertNil(searches.save(keyword: gone.keyword, name: "Mine", template: "https://example.com/?q=%s"))
        let now = searches.engines
        XCTAssertFalse(searches.putBack(gone))
        XCTAssertEqual(searches.engines, now)
    }

    func testRestoreDefaultsCanBeUndone() throws {
        XCTAssertNil(searches.restoreDefaults(), "Nothing to restore")
        XCTAssertNil(searches.save(keyword: "mine", name: "Mine", template: "https://example.com/?q=%s"))
        let mine = searches.engines
        let old = try XCTUnwrap(searches.restoreDefaults())
        XCTAssertFalse(keywords.contains("mine"))
        XCTAssertTrue(searches.undoRestoreDefaults(old))
        XCTAssertEqual(searches.engines, mine)
        let again = try XCTUnwrap(searches.restoreDefaults())
        XCTAssertNil(searches.save(keyword: "newer", name: "Newer", template: "https://example.com/?q=%s"))
        XCTAssertFalse(searches.undoRestoreDefaults(again), "What was made since isn't thrown away")
        XCTAssertTrue(keywords.contains("newer"))
    }
}
