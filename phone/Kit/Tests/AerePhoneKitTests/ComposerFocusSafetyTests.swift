//
//  ComposerFocusSafetyTests.swift
//  AerePhoneKitTests
//
//  Regression guard for the Beta 62 (20270101.1232) 0x8BADF00D watchdog crash:
//  calling becomeFirstResponder / resignFirstResponder / reloadInputViews synchronously
//  inside ComposerField.updateUIView re-enters AttributeGraph::UpdateStack::update().
//

import Foundation
import XCTest

final class ComposerFocusSafetyTests: XCTestCase {
    private static func composerSource() throws -> String {
        let file = URL(fileURLWithPath: #filePath)
            .appendingPathComponent("../../../../Aere Agents/Chat/ComposerField.swift")
            .standardizedFileURL
        return try String(contentsOf: file, encoding: .utf8)
    }

    /// Extracts the balanced `{ ... }` body immediately following the first occurrence of `marker`.
    private static func body(after marker: String, in source: String, file: StaticString = #filePath, line: UInt = #line) -> String {
        guard let start = source.range(of: marker),
              let open = source[start.upperBound...].firstIndex(of: "{") else {
            XCTFail("Missing marker: \(marker)", file: file, line: line)
            return ""
        }
        var depth = 0
        var index = open
        while index < source.endIndex {
            let ch = source[index]
            if ch == "{" { depth += 1 }
            else if ch == "}" {
                depth -= 1
                if depth == 0 {
                    return String(source[source.index(after: open)..<index])
                }
            }
            index = source.index(after: index)
        }
        XCTFail("Unbalanced braces for marker: \(marker)", file: file, line: line)
        return ""
    }

    func testUpdateUIViewNeverTouchesResponderOrInputViewsSynchronously() throws {
        let source = try Self.composerSource()
        for marker in [
            "private func configure(_ view: ComposerTextView, context: Context)",
            "override func didMoveToWindow()",
            "var showsCommands = false",
            "var wantsFocus = false",
        ] {
            let section = Self.body(after: marker, in: source)
            XCTAssertFalse(section.contains("becomeFirstResponder"), "\(marker) must defer becomeFirstResponder")
            XCTAssertFalse(section.contains("resignFirstResponder"), "\(marker) must defer resignFirstResponder")
            XCTAssertFalse(section.contains("reloadInputViews("), "\(marker) must defer reloadInputViews")
        }
    }

    func testTearDownCancelsDeferredFocusAndReloadTasks() throws {
        let source = try Self.composerSource()
        let tearDown = Self.body(after: "func tearDown()", in: source)
        XCTAssertTrue(tearDown.contains("focusTask?.cancel()"))
        XCTAssertTrue(tearDown.contains("reloadTask?.cancel()"))
        let move = Self.body(after: "override func didMoveToWindow()", in: source)
        XCTAssertTrue(move.contains("focusTask?.cancel()"))
        XCTAssertTrue(move.contains("reloadTask?.cancel()"))
        let focus = Self.body(after: "func scheduleFocusUpdate()", in: source)
        XCTAssertTrue(focus.contains("Task { @MainActor"))
        XCTAssertTrue(focus.contains("await Task.yield()"))
        let reload = Self.body(after: "func scheduleReloadInputViews()", in: source)
        XCTAssertTrue(reload.contains("Task { @MainActor"))
        XCTAssertTrue(reload.contains("await Task.yield()"))
    }
}
