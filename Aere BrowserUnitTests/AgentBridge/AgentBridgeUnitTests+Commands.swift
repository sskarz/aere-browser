@testable import Aere_Browser
import Foundation
import XCTest

/// (2026-12-22) The command line's grammar for names and the newer actions (`browser_act` takes the same words).
extension AgentBridgeUnitTests {
    private func step(_ argv: String...) throws -> AgentStep {
        try XCTUnwrap(try AgentBridgeCLI.parse(argv, files: [:]).step, argv.joined(separator: " "))
    }

    func testARefOrAName() throws {
        XCTAssertEqual(try step("click", "b7").ref, "b7")
        XCTAssertEqual(try step("click", "Add", "to", "cart").ref, "Add to cart")
        XCTAssertEqual(try step("click", "button \"Edit\" in \"Order 7\"").ref, "button \"Edit\" in \"Order 7\"")
        XCTAssertEqual(try step("fill", "Email address=a=b").fields, [AgentFillField(ref: "Email address", value: "a=b")])
        for (ref, real) in [("b7", true), ("f2b4", true), ("L12", true), ("Save", false), ("button \"b7\"", false), ("b7 b8", false)] {
            XCTAssertEqual(AgentDriver.isRef(AgentRef(rawValue: ref)), real, ref)
        }
    }

    func testNewerActionsAndOptions() throws {
        XCTAssertEqual(try step("click", "e4", "--double").double, true)
        XCTAssertNil(try step("click", "e4").double)
        XCTAssertEqual(try step("hover", "Account").tool, .hover)
        let drag = try step("drag", "e4", "to", "e9", "--before")
        XCTAssertEqual([drag.ref, drag.to], ["e4", "e9"])
        XCTAssertEqual(drag.place, .before)
        XCTAssertNil(try step("drag", "Report", "Done").place)
        XCTAssertThrowsError(try AgentBridgeCLI.parse(["drag", "e4"], files: [:]))
        XCTAssertEqual(try step("read", "--full").mode, .full)
        XCTAssertEqual(try step("read", "--mode", "full").mode, .full)
        XCTAssertEqual(try step("type", "t2", "x").textEdit, .replaceAll)
        XCTAssertEqual(try step("type", "t2", "x", "--append").textEdit, .append)
        XCTAssertEqual(try step("type", "t2", "x", "--replace", "old words").textEdit, .replacing("old words"))
    }

    /// The log of what agents did keeps refs, never what an element is called (page text).
    func testTheLogKeepsNoNames() {
        var click = AgentStep(tool: .click)
        click.ref = "button \"Pay Ada 40 euros\""
        XCTAssertEqual(AgentAuditText.action(for: click), "click (by name)")
        click.ref = "b7"
        click.double = true
        XCTAssertEqual(AgentAuditText.action(for: click), "double-click b7")
        var drag = AgentStep(tool: .drag)
        drag.ref = "e4"
        drag.to = "e9"
        XCTAssertEqual(AgentAuditText.action(for: drag), "drag e4 to e9")
    }
}
