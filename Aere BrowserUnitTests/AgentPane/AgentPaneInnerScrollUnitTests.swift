@testable import Aere_Browser
import AppKit
import CoreGraphics
import Foundation
import XCTest

/// (2026-12-18, "can't scroll in this page") A long table or code block in an answer kept every wheel and swipe over it,
/// so with a long table on screen the chat didn't scroll. Now an answer's table or code keeps only the moves it can
/// make itself; the rest go on to the transcript. Also: a project thread reopened from history doesn't show its scratch
/// folder's id ("project-bf05bd2b-…") under its name.
@MainActor
final class AgentPaneInnerScrollUnitTests: AereUnitTestCase {
    /// Records the wheel events that reach it (the transcript's place in the responder chain).
    private final class Catcher: FlippedView {
        var caught: [NSEvent] = []
        override func scrollWheel(with event: NSEvent) { caught.append(event) }
    }

    /// A wheel or trackpad event: `dy` > 0 moves towards the top, `dx` > 0 towards the left. `phase` is a CGScrollPhase
    /// raw value (0: a mouse wheel's click, 1 began, 2 changed, 4 ended, 128 mayBegin).
    private func wheel(dy: Int32 = 0, dx: Int32 = 0, phase: Int64 = 0, momentum: Int64 = 0) throws -> NSEvent {
        let cg = try XCTUnwrap(CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: dy, wheel2: dx, wheel3: 0))
        if phase != 0 || momentum != 0 { cg.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1) }
        cg.setIntegerValueField(.scrollWheelEventScrollPhase, value: phase)
        cg.setIntegerValueField(.scrollWheelEventMomentumPhase, value: momentum)
        return try XCTUnwrap(NSEvent(cgEvent: cg))
    }

    /// The block's scroll view, laid out (the tests have no window).
    private func innerScroll(of view: NSView) throws -> AgentPaneInnerScrollView {
        let scroll = try XCTUnwrap(view.subviews.compactMap { $0 as? AgentPaneInnerScrollView }.first)
        scroll.tile()
        XCTAssertGreaterThan(scroll.contentView.bounds.width, 0, "the scroll view is laid out")
        return scroll
    }

    /// The bug: a long, narrow table (the screenshot's university list) fills the pane; up and down over it now scroll the chat.
    func testALongTableHandsUpAndDownToTheTranscript() throws {
        let catcher = Catcher(frame: NSRect(x: 0, y: 0, width: 420, height: 2000))
        let table = AgentPaneTableBlockView(frame: .zero)
        table.show(header: ["Rank", "University", "Notes"],
                   rows: (1...40).map { ["#\($0)", "University \($0)", "Active partner; strong MS in CS."] },
                   alignments: [.left, .left, .left])
        catcher.addSubview(table)
        table.frame = NSRect(x: 0, y: 0, width: 420, height: table.height(forWidth: 420))
        table.layoutSubtreeIfNeeded()
        XCTAssertEqual(table.hiddenColumnsForTests.right, false, "the table fits: nothing to scroll sideways")

        let scroll = try innerScroll(of: table)
        scroll.scrollWheel(with: try wheel(dy: -30))
        scroll.scrollWheel(with: try wheel(dy: 30))
        XCTAssertEqual(catcher.caught.count, 2, "a mouse wheel's clicks go on to the chat")

        // A trackpad swipe, momentum and all.
        catcher.caught = []
        scroll.scrollWheel(with: try wheel(phase: 128))
        scroll.scrollWheel(with: try wheel(dy: -12, phase: 1))
        scroll.scrollWheel(with: try wheel(dy: -20, phase: 2))
        scroll.scrollWheel(with: try wheel(dy: 0, phase: 4))
        scroll.scrollWheel(with: try wheel(dy: -8, momentum: 2))
        XCTAssertEqual(catcher.caught.count, 5, "the whole swipe goes on to the chat")
        // Momentum of a chat flick that carried the table under the pointer goes on too.
        catcher.caught = []
        scroll.scrollWheel(with: try wheel(dy: -8, momentum: 1))
        scroll.scrollWheel(with: try wheel(dy: -4, momentum: 2))
        scroll.scrollWheel(with: try wheel(momentum: 3))
        XCTAssertEqual(catcher.caught.count, 3, "a flick's momentum from elsewhere goes on to the chat")
        // Sideways over a table that fits goes on too (as over plain text).
        XCTAssertFalse(scroll.keeps(dx: -20, dy: 0))
    }

    /// A wide table still scrolls sideways itself, and a gesture's direction is settled when it starts.
    func testAWideTableKeepsSidewaysSwipesAndPassesUpAndDown() throws {
        let catcher = Catcher(frame: NSRect(x: 0, y: 0, width: 240, height: 2000))
        let table = AgentPaneTableBlockView(frame: .zero)
        let header = (1...8).map { "Column \($0)" }
        table.show(header: header, rows: (1...6).map { r in header.map { "cell \(r) \($0) with words" } },
                   alignments: header.map { _ in .left })
        catcher.addSubview(table)
        table.frame = NSRect(x: 0, y: 0, width: 240, height: table.height(forWidth: 240))
        table.layoutSubtreeIfNeeded()
        XCTAssertEqual(table.hiddenColumnsForTests.right, true, "more columns to the right")
        let scroll = try innerScroll(of: table)
        XCTAssertTrue(scroll.keeps(dx: -20, dy: 2), "sideways is the table's own")
        XCTAssertTrue(scroll.keeps(dx: 20, dy: 0), "even at its left edge (a bounce, never a back swipe)")
        XCTAssertFalse(scroll.keeps(dx: 2, dy: -20), "up and down is the chat's")
        // (2026-12-22) Only a plainly sideways move is the table's: a slanted scroll down the chat isn't.
        XCTAssertFalse(scroll.keeps(dx: -12, dy: -8), "slanted goes to the chat")
        XCTAssertFalse(scroll.keeps(dx: -16, dy: -8), "exactly 2:1 is still up and down")
        XCTAssertTrue(scroll.keeps(dx: -20, dy: -8), "more than 2:1 is sideways")

        // Began sideways: the rest of that swipe stays with the table even when it drifts up or down.
        scroll.scrollWheel(with: try wheel(dx: -15, phase: 1))
        scroll.scrollWheel(with: try wheel(dy: -25, phase: 2))
        XCTAssertTrue(catcher.caught.isEmpty, "a sideways swipe stays with the table")
        scroll.scrollWheel(with: try wheel(phase: 4))
        // A swipe whose first event hasn't moved yet is settled by its first move.
        scroll.scrollWheel(with: try wheel(phase: 1))
        scroll.scrollWheel(with: try wheel(dx: -15, phase: 2))
        scroll.scrollWheel(with: try wheel(dx: -15, phase: 2))
        scroll.scrollWheel(with: try wheel(phase: 4))
        XCTAssertEqual(catcher.caught.count, 1, "only the still first event went on; the sideways swipe stayed")
        catcher.caught = []
        // Began up and down: it all goes to the chat, even a sideways drift.
        scroll.scrollWheel(with: try wheel(dy: -15, phase: 1))
        scroll.scrollWheel(with: try wheel(dx: -25, phase: 2))
        XCTAssertEqual(catcher.caught.count, 2)
    }

    /// Code taller than its block scrolls inside until its end, then the chat takes over; short code never keeps up and down.
    func testCodeBlocksKeepUpAndDownOnlyWhileTheyCanMove() throws {
        let catcher = Catcher(frame: NSRect(x: 0, y: 0, width: 420, height: 2000))
        let tall = AgentPaneCodeBlockView(index: 0)
        tall.show(code: (1...80).map { "let line\($0) = \($0)" }.joined(separator: "\n"), language: "swift")
        catcher.addSubview(tall)
        tall.frame = NSRect(x: 0, y: 0, width: 420, height: tall.height(forWidth: 420))
        tall.layoutSubtreeIfNeeded()
        let scroll = try innerScroll(of: tall)
        XCTAssertFalse(scroll.keeps(dx: 0, dy: 20), "at its top, up goes to the chat")
        XCTAssertTrue(scroll.keeps(dx: 0, dy: -20), "down moves the code")
        let document = try XCTUnwrap(scroll.documentView)
        scroll.contentView.scroll(to: NSPoint(x: 0, y: document.frame.height - scroll.contentView.bounds.height))
        XCTAssertTrue(scroll.keeps(dx: 0, dy: 20), "up moves the code")
        XCTAssertFalse(scroll.keeps(dx: 0, dy: -20), "at its end, down goes to the chat")

        let short = AgentPaneCodeBlockView(index: 1)
        short.show(code: "print(\"hi\")", language: "swift")
        catcher.addSubview(short)
        short.frame = NSRect(x: 0, y: 0, width: 420, height: short.height(forWidth: 420))
        short.layoutSubtreeIfNeeded()
        let shortScroll = try innerScroll(of: short)
        shortScroll.scrollWheel(with: try wheel(dy: -30))
        XCTAssertEqual(catcher.caught.count, 1, "short code hands the wheel on")
    }

    /// A project's scratch folder is named only by the project's id: the header shows no folder for it.
    func testAProjectsScratchFolderIsKnown() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("aere-scratch-\(UUID().uuidString)", isDirectory: true)
        let earlier = AereProjects.scratchRootOverride
        AereProjects.scratchRootOverride = root
        defer {
            AereProjects.scratchRootOverride = earlier
            try? FileManager.default.removeItem(at: root)
        }
        let scratch = root.appendingPathComponent("project-bf05bd2b-bd75-474b-8573-1a2fa3f98e9e", isDirectory: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        XCTAssertTrue(AereProjects.isScratchFolder(scratch))
        XCTAssertTrue(AereProjects.isScratchFolder(URL(fileURLWithPath: scratch.path + "/")))
        XCTAssertTrue(AereProjects.isScratchFolder(URL(fileURLWithPath: scratch.resolvingSymlinksInPath().path, isDirectory: true)),
                      "the same folder spelled through /private")
        XCTAssertFalse(AereProjects.isScratchFolder(root.appendingPathComponent("notes", isDirectory: true)))
        XCTAssertFalse(AereProjects.isScratchFolder(URL(fileURLWithPath: "/tmp/elsewhere/project-bf05bd2b", isDirectory: true)),
                       "a person's own folder named project-… still shows")
    }
}
