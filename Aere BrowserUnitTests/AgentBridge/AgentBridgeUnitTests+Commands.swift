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

    func testRowsIsARead() throws {
        let all = try step("rows"), one = try step("rows", "e4"), named = try step("rows", "table \"Late\"")
        XCTAssertEqual([all.tool, one.tool], [.read, .read])
        XCTAssertEqual([all.mode, one.mode, named.mode], [.rows, .rows, .rows])
        XCTAssertNil(all.ref)
        XCTAssertEqual([one.ref, named.ref], ["e4", "table \"Late\""])
        XCTAssertEqual(try step("rows", "full").ref, "full", "something called full, not the mode")
        XCTAssertNil(all.whole, "only Aere asks for a read's whole text, for a script")
        XCTAssertTrue(AgentDriver.isShortened("| a |\n41 items, showing 8 (more: L3)"))
        XCTAssertFalse(AgentDriver.isShortened("heading \"Learn more\""))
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
        // (2026-12-23) The mode as a plain word; a thing with that name needs its quotes, and an explicit mode wins.
        for mode in ["full", "interactive", "text", "overview"] {
            let bare = try step("read", mode)
            XCTAssertEqual(bare.mode?.rawValue, mode)
            XCTAssertNil(bare.ref)
        }
        XCTAssertEqual(try step("read", "\"full\"").ref, "\"full\"")
        XCTAssertEqual(try step("read", "Full").ref, "Full")
        XCTAssertEqual(try step("read", "full", "report").ref, "full report")
        let both = try step("read", "text", "--mode", "full")
        XCTAssertEqual(both.ref, "text")
        XCTAssertEqual(both.mode, .full)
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

    /// (2026-12-23, play-test) Asked to read "this page", Codex ran `tabs` in a script, heard only "none yet (call navigate)" and
    /// asked the person for a link: the answer names `page` too.
    func testNoTabsNamesTheUsersPage() {
        let text = AgentBridgeFormat.blocks(for: .tabs([]), tool: .tabs, inline: false, allowsResources: false) { $0 }
        XCTAssertTrue("\(text)".contains("page is the one the user has in front"), "\(text)")
    }
}
