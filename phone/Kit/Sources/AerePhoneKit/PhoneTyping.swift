//
//  PhoneTyping.swift
//  AerePhoneKit
//
//  (Screen and terminal, 2026-12-30) iOS' keyboard writes into a text: it looks at what stands before the cursor, goes on deleting only while there
//  is something, and puts a word it heard better in the place of the first one. On a Mac's screen there is no text on the phone, only keys that
//  go there. So this is one: the last words that were written, after a stretch that is always there. What iOS changes in it becomes ⌫ and letters.
//
//  Only what was just written, one thing after the other, is in it: after a tap, an arrow or a return nobody here knows what is before that
//  Mac's cursor (`forget`). It is never kept or shown.
//

import Foundation

nonisolated public struct PhoneTyping: Equatable, Sendable {
    /// There is always something to delete. (Words of one letter: iOS soon takes a whole word at a time.)
    static let before = Array(repeating: "x", count: 48).joined(separator: " ")
    private static let most = 2_000
    private var written = ""

    /// What iOS sees; the cursor is at its end.
    public var text: String { Self.before + written }
    /// In UTF-16, as iOS counts.
    public var length: Int { text.utf16.count }
    /// What one ⌫ takes.
    public var last: Range<Int> { length - (text.last?.utf16.count ?? 0)..<length }

    /// What to press for it: that many ⌫, then these letters.
    mutating func change(_ range: Range<Int>, to new: String) -> (deletes: Int, letters: String) {
        let known = Self.before.utf16.count, old = written.utf16
        let start = min(max(range.lowerBound - known, 0), old.count), end = min(max(range.upperBound - known, start), old.count)
        // (Half of a letter, which nobody writes.)
        guard let head = String(old.prefix(start)), let tail = String(old.dropFirst(end)) else { return (0, new) }
        let after = head + new + tail, same = zip(written, after).prefix { $0 == $1 }.count
        // Of what is only made up here, one: that Mac knows what it is.
        let deletes = written.count - same + (range.lowerBound < known && !range.isEmpty ? 1 : 0)
        written = after
        if written.count > Self.most || written.contains(where: { $0.isNewline || $0 == "\t" }) { forget() }
        return (deletes, String(after.dropFirst(same)))
    }

    mutating func forget() { written = "" }
}
