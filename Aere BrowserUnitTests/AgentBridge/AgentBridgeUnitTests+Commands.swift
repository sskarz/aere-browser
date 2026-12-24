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

    /// (2026-12-24) A read says that nothing is folded or cut only when it is so.
    func testAReadSaysWhenNothingIsFoldedOrCut() {
        func header(_ text: String, _ mode: AgentSnapshotMode = .overview, base: Int? = nil) -> String {
            let read = AgentSnapshot(text: "page r2 a.test/?q=long… \"Load more…\"\n" + text, revision: 2, mode: mode, baseRevision: base)
            let answer = AgentBridgeFormat.plainText(AgentBridgeFormat.blocks(for: .snapshot(read), tool: .read, inline: true, allowsResources: false) { $0 })
            return String(answer.prefix { $0 != "\n" })
        }
        XCTAssertEqual(header("- a3 link \"Event 23\""), "snapshot r2 overview, nothing folded or cut")
        for part in ["130 items, showing 8 (more: L3)", "Dear Ann… (more: x4)", "s2 combobox options: A | +9 more", "frame f2 https://b.test (not granted)", "",
                     "f3 iframe \"Payment\":\n(frame not loaded yet)", "(the page holds 40 of 1000 rows now)",
                     "modal open, the rest of the page is hidden until it closes:"] {
            XCTAssertEqual(header(part), "snapshot r2 overview", part)
        }
        XCTAssertEqual(header("b1 button \"Save\"", .interactive), "snapshot r2 interactive", "only the controls")
        XCTAssertEqual(header("+ b1 button \"Save\"", base: 1), "snapshot r2 overview, changes since r1")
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
        // Behind a ref or a part of the page too, never behind another name.
        for (place, mode) in [("t61", "full"), ("main", "text"), ("region \"Results\"", "interactive"), ("L3", "rows")] {
            let read = try step("read", place, mode)
            XCTAssertEqual(read.ref?.rawValue, place)
            XCTAssertEqual(read.mode?.rawValue, mode)
        }
        XCTAssertEqual(try step("read", "Sales", "overview").ref, "Sales overview")
        XCTAssertEqual(try step("read", "Main menu", "text").ref, "Main menu text")
        let both = try step("read", "text", "--mode", "full")
        XCTAssertEqual(both.ref, "text")
        XCTAssertEqual(both.mode, .full)
        XCTAssertEqual(try step("type", "t2", "x").textEdit, .replaceAll)
        XCTAssertEqual(try step("type", "t2", "x", "--append").textEdit, .append)
        XCTAssertEqual(try step("type", "t2", "x", "--replace", "old words").textEdit, .replacing("old words"))
    }

    /// (2026-12-23) `tabs new <url>`, as agents write it, opens a tab; other words are an error, not a list without a word.
    func testTabsWithAnAddressOpensOne() throws {
        let opened = try step("tabs", "new", "https://example.com/a")
        XCTAssertEqual(opened.tool, .navigate)
        XCTAssertEqual(opened.url, "https://example.com/a")
        XCTAssertEqual(opened.newTab, true)
        XCTAssertEqual(try step("tabs").tool, .tabs)
        XCTAssertEqual(try step("tabs", "list").tool, .tabs)
        for wrong in [["tabs", "new"], ["tabs", "close", "A"], ["tabs", "https://example.com"]] {
            XCTAssertThrowsError(try AgentBridgeCLI.parse(wrong, files: [:]), wrong.joined(separator: " "))
        }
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
