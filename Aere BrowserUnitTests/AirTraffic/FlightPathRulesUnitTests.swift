@testable import Aere_Browser
import XCTest

/// Editing, moving and bringing back Flight Paths. The first rule that matches wins, so a rule's place is part of it.
@MainActor
final class FlightPathRulesUnitTests: AereUnitTestCase {
    private let control = AirTrafficControl(rules: [], fallbackSpaceID: nil, store: nil, spaceExists: { _ in true })
    private var patterns: [String] { control.rules.map(\.pattern) }

    private func add(_ patterns: String...) throws -> [UUID] {
        try patterns.map { try control.addRule(kind: .host, pattern: $0, targetSpaceID: nil).id }
    }

    func testEditingKeepsThePlaceAndTheSwitch() throws {
        let ids = try add("a.com", "b.com", "c.com"), space = UUID()
        control.setEnabled(ids[1], false)
        try control.updateRule(ids[1], kind: .prefix, pattern: "b.com/docs", targetSpaceID: space)
        XCTAssertEqual(patterns, ["a.com", "b.com/docs", "c.com"])
        let rule = control.rules[1]
        XCTAssertEqual([rule.kind == .prefix, rule.isEnabled, rule.targetSpaceID == space, rule.id == ids[1]], [true, false, true, true])
        XCTAssertThrowsError(try control.updateRule(ids[1], kind: .host, pattern: " ", targetSpaceID: nil))
        XCTAssertEqual(patterns[1], "b.com/docs", "A pattern that can't be right changes nothing")
        XCTAssertThrowsError(try control.updateRule(UUID(), kind: .host, pattern: "x.com", targetSpaceID: nil))
    }

    func testMovingStopsAtTheEnds() throws {
        let ids = try add("a.com", "b.com")
        control.moveUp(ids[0])
        control.moveDown(ids[1])
        XCTAssertEqual(patterns, ["a.com", "b.com"])
        control.moveDown(ids[0])
        XCTAssertEqual(patterns, ["b.com", "a.com"])
        XCTAssertEqual(control.rules.map(\.sortOrder), [0, 1])
    }

    func testUndoPutsTheRuleBackInItsPlaceOnce() throws {
        let ids = try add("a.com", "b.com", "c.com")
        control.setEnabled(ids[1], false)
        let first = try XCTUnwrap(control.deleteRule(ids[0])), second = try XCTUnwrap(control.deleteRule(ids[1]))
        XCTAssertNil(control.deleteRule(ids[1]))
        control.restoreRule(first)
        control.restoreRule(second)
        control.restoreRule(second)
        XCTAssertEqual(patterns, ["a.com", "b.com", "c.com"])
        XCTAssertEqual(control.rules.map(\.isEnabled), [true, false, true])
    }
}
