//
//  TouchUpUndoUnitTests.swift
//  Aere BrowserUnitTests
//
//  (Managing things) Undo of a deleted Touch-up gives back the same one, and never takes a newer one's place.
//

import XCTest
@testable import Aere_Browser

@MainActor
final class TouchUpUndoUnitTests: XCTestCase {
    func testUndoGivesTheSameOneBackUnlessThereIsANewOne() throws {
        let library = BoostLibrary(boosts: [], store: nil)
        let profile = UUID(), other = UUID(), site = "https://example.com"
        var changes: [String] = []
        library.onChange = { change in
            switch change {
            case .saved(let record): changes.append("saved \(record.css)")
            case .deleted(let record): changes.append("deleted \(record.css)")
            }
        }
        let record = library.save(origin: site, profileID: profile, css: "a", js: "b", isEnabled: false)
        library.save(origin: site, profileID: other, css: "z", js: "")
        XCTAssertEqual(library.delete(record.id), record)
        XCTAssertNil(library.delete(record.id), "Twice does nothing")
        XCTAssertNil(library.boost(origin: site, profileID: profile))
        XCTAssertTrue(library.restore(record), "Another profile's is no reason to refuse")
        XCTAssertEqual(library.boost(origin: site, profileID: profile), record, "Off, as it was")
        XCTAssertEqual(changes, ["saved a", "saved z", "deleted a", "saved a"], "The open pages hear of each")

        let deleted = try XCTUnwrap(library.delete(record.id))
        let newer = library.save(origin: site, profileID: profile, css: "new", js: "")
        XCTAssertFalse(library.restore(deleted))
        XCTAssertEqual(library.boost(origin: site, profileID: profile), newer)
        XCTAssertEqual(library.boosts.count, 2)
    }
}
