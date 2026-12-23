@testable import Aere_Browser
import AppKit
import Foundation
import XCTest

/// (2026-12-15, PR 116's play-test) Text that was cut in the wrong place: words broken in the middle in a table's narrow
/// columns, and thread titles cut short in the threads panel.
extension AgentPaneUnitTests {
    private func column(_ table: AgentPaneTableBlockView, _ index: Int) -> [NSTextField] {
        var fields: [NSTextField] = []
        func collect(_ view: NSView) {
            for child in view.subviews {
                if let field = child as? NSTextField { fields.append(field) } else { collect(child) }
            }
        }
        collect(table)
        let left = Set(fields.map(\.frame.minX)).sorted()
        return fields.filter { $0.frame.minX == left[index] }
    }

    /// The lines a label draws, as its own cell breaks them.
    private func lines(_ field: NSTextField) -> [String] {
        let storage = NSTextStorage(attributedString: field.attributedStringValue)
        let manager = NSLayoutManager()
        let container = NSTextContainer(size: NSSize(width: field.frame.width - 4, height: 10_000))
        container.lineFragmentPadding = 0
        storage.addLayoutManager(manager)
        manager.addTextContainer(container)
        var found: [String] = []
        manager.enumerateLineFragments(forGlyphRange: manager.glyphRange(for: container)) { _, _, _, glyphs, _ in
            let range = manager.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
            found.append((field.stringValue as NSString).substring(with: range).trimmingCharacters(in: .whitespaces))
        }
        return found
    }

    func testTableCellsNeverBreakAWord() {
        let header = ["City", "Temperature", "Precipitation", "Notes"]
        let rows = [["Kathmandu", "18 degrees", "Thunderstorms", "Bring an umbrella in the afternoon, it clears up again by the evening"],
                    ["Reykjavik", "2 degrees", "Snow", "Roads may be closed, so check before leaving and take the coastal one"]]
        let words = Set((header + rows.flatMap { $0 }).flatMap { $0.split(separator: " ").map(String.init) })
        for width in [300, 360, 420, 520, 700, 1000] as [CGFloat] {
            let table = AgentPaneTableBlockView()
            table.show(header: header, rows: rows, alignments: header.map { _ in .left })
            table.frame = NSRect(x: 0, y: 0, width: width, height: table.height(forWidth: width))
            table.layoutSubtreeIfNeeded()
            XCTAssertEqual(table.columnWidthsForTests.count, header.count)
            for index in header.indices {
                for field in column(table, index) {
                    for line in lines(field) {
                        for word in line.split(separator: " ") {
                            XCTAssertTrue(words.contains(String(word)), "\"\(word)\" is a whole word at \(width) pt (\(field.stringValue))")
                        }
                    }
                }
            }
        }
    }

    func testTableKeepsItsWidthWhenEveryWordFitsAndCapsAVeryLongOne() {
        let table = AgentPaneTableBlockView()
        table.show(header: ["Name", "What it does"], rows: [["Export", String(repeating: "writes the rows to a file ", count: 8)]], alignments: [.left, .left])
        _ = table.height(forWidth: 400)
        XCTAssertEqual(table.columnWidthsForTests.reduce(0, +), 400, accuracy: 1, "wrapping is enough: no sideways scrolling")
        XCTAssertGreaterThan(table.columnWidthsForTests[1], table.columnWidthsForTests[0] * 2, "the room goes to the column with more text")

        table.show(header: ["Link"], rows: [["https://example.com/" + String(repeating: "abcdef", count: 60)]], alignments: [.left])
        _ = table.height(forWidth: 200)
        XCTAssertLessThanOrEqual(table.columnWidthsForTests[0], 260, "a web address doesn't make a huge column")
    }

    func testAWideTableShowsThatItHasMoreColumns() {
        let table = AgentPaneTableBlockView()
        table.show(header: ["Temperature", "Precipitation", "Recommendation", "Accessibility"], rows: [["a", "b", "c", "d"]],
                   alignments: [.left, .left, .left, .left])
        func lay(_ width: CGFloat) {
            table.frame = NSRect(x: 0, y: 0, width: width, height: table.height(forWidth: width))
            // One pass, as on screen: the arrows can't wait for the scroll view to lay itself out.
            table.layout()
        }
        lay(900)
        XCTAssertTrue(table.hiddenColumnsForTests == (left: false, right: false), "it all fits")
        lay(260)
        XCTAssertTrue(table.hiddenColumnsForTests == (left: false, right: true))
        let scroll = table.subviews.compactMap { $0 as? NSScrollView }.first
        scroll?.contentView.scroll(to: NSPoint(x: 40, y: 0))
        XCTAssertTrue(table.hiddenColumnsForTests == (left: true, right: true))
        scroll?.contentView.scroll(to: NSPoint(x: table.columnWidthsForTests.reduce(0, +) - 260, y: 0))
        XCTAssertTrue(table.hiddenColumnsForTests == (left: true, right: false), "scrolled to the last column")
    }

    func testAStreamedRowMeasuresOnlyItsOwnCells() {
        let table = AgentPaneTableBlockView()
        table.show(header: ["City", "Weather"], rows: [["Kathmandu", "Cool"]], alignments: [.left, .left])
        _ = table.height(forWidth: 300)
        XCTAssertEqual(table.cellsMeasuredForTests, 4)
        table.show(header: ["City", "Weather"], rows: [["Kathmandu", "Cool"], ["Reykjavik", "Cool"]], alignments: [.left, .left])
        _ = table.height(forWidth: 300)
        XCTAssertEqual(table.cellsMeasuredForTests, 5, "one new text")
    }

    func testLongestWordKnowsWhereALineMayBreak() {
        func width(_ text: String) -> CGFloat {
            AgentPaneTableBlockView.longestWordWidth(NSAttributedString(string: text, attributes: [.font: NSFont.systemFont(ofSize: 13)]))
        }
        XCTAssertEqual(width("a Temperature b"), width("Temperature"))
        XCTAssertEqual(width("Temperature "), width("Temperature"), "the space after it hangs past the line")
        XCTAssertLessThan(width("今日の天気は晴れです"), width("今日の天気は晴れです。今日の天気は") + 1)
        XCTAssertLessThan(width("今日の天気は晴れです"), 60, "Chinese and Japanese break between characters")
        XCTAssertEqual(width(""), 0)
    }

    func testThreadTitlesUseTheRowsWidthAndEndInAnEllipsis() {
        func rowView(_ name: String, since: Date?, width: CGFloat) -> ProjectThreadsRowView {
            let row = ProjectThreadsModel.Row(id: .live(UUID()), kind: .claude, threadID: "t1", name: name, agentName: "Claude Code",
                                              line: "Working…", since: since, group: .working, question: nil, isSelected: false)
            let view = ProjectThreadsRowView(row: row, identifier: "row")
            view.frame = NSRect(x: 0, y: 0, width: width, height: ProjectThreadsRowView.height(for: row, width: width))
            view.layoutSubtreeIfNeeded()
            return view
        }
        let long = "Reply with just: ok. Don't change any files in the repository"
        let narrow = ProjectThreadsPanel.minWidth
        for since in [Date(), Date().addingTimeInterval(-300), Date().addingTimeInterval(-40 * 86_400), nil] {
            let view = rowView(long, since: since, width: narrow)
            XCTAssertEqual(view.titleLineBreakMode, .byTruncatingTail, "cut at the end, with an ellipsis")
            // What's between the title and the time: the agent's logo and three small gaps.
            let free = (since == nil ? narrow - ProjectThreadsRowView.pad : view.timeFrame.minX) - view.titleFrame.maxX
            XCTAssertLessThanOrEqual(free, 28, "the title takes the rest of the row")
            XCTAssertLessThanOrEqual(view.timeFrame.maxX, narrow - ProjectThreadsRowView.pad + 2.5, "its words end at the row's margin")
            XCTAssertGreaterThan(view.titleFrame.width, 150)
        }
        XCTAssertLessThan(rowView(long, since: Date(), width: narrow).timeFrame.width, 38, "\"now\" doesn't take the room of a date")
        let short = rowView("Fix it", since: Date(), width: narrow)
        XCTAssertLessThan(short.titleFrame.width, 80, "only as wide as its words")
        XCTAssertEqual(short.titleText, "Fix it", "the row shows the name alone")
        XCTAssertTrue(short.toolTip?.hasPrefix("t1 · Fix it") == true, "the whole title on hover")
    }
}
