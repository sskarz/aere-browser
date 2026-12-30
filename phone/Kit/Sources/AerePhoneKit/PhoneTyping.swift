//
//  PhoneTyping.swift
//  AerePhoneKit
//
//  (Screen and terminal, 2026-12-30) iOS' keyboard writes into a text: it looks at what stands before the cursor, goes on deleting only while there
//  is something, and puts a word it heard better in the place of the first one. On a Mac's screen there is no text on the phone, only keys that
//  go there. So this is one: the last words that were written, after a stretch that is always there. What iOS changes in it becomes ⌫ and letters.
//
//  Only what was just written, one thing after the other, is in it: after a tap, an arrow or the return key nobody here knows what is before that
//  Mac's cursor (`forget`). It is never kept or shown.
//

import Foundation

nonisolated public struct PhoneTyping: Equatable, Sendable {
    /// There is always something to delete. (Words of one letter: iOS soon takes a whole word at a time. And a new line: what is written first is no
    /// part of a word, and a space is no second one, which iOS makes a period of.)
    static let before = Array(repeating: "x", count: 48).joined(separator: " ") + "\n"
    /// More ⌫ at once don't all arrive (`RemoteHandsBudget`).
    static let mostDeletes = 250
    private static let most = 10_000
    private var written = ""
    /// Which text it is. A place in one before means nothing in this one.
    public private(set) var number = 0

    /// What iOS sees; the cursor is at its end.
    public var text: String { Self.before + written }
    /// In UTF-16, as iOS counts.
    public var length: Int { text.utf16.count }
    /// What one ⌫ takes.
    public var last: Range<Int> { length - (text.last?.utf16.count ?? 0)..<length }
    var isEmpty: Bool { written.isEmpty }

    /// What to press for it: that many ⌫, then these letters.
    mutating func change(_ range: Range<Int>, to new: String) -> (deletes: Int, letters: String) {
        let known = Self.before.utf16.count, old = written.utf16
        let start = min(max(range.lowerBound - known, 0), old.count), end = min(max(range.upperBound - known, start), old.count)
        // (Half of a letter, which nobody writes.)
        guard let head = String(old.prefix(start)), let tail = String(old.dropFirst(end)) else { return (0, "") }
        let after = head + new + tail, same = zip(written, after).prefix { $0 == $1 }.count
        var deletes = written.count - same, letters = String(after.dropFirst(same))
        // Too far back, or over a return, which may have sent what was before it: that stays as it is, and only what is new comes after it.
        if deletes > Self.mostDeletes || (deletes > 1 && written.dropFirst(same).contains(where: \.isNewline)) {
            (deletes, letters) = (0, tail.isEmpty ? Self.more(after, than: written) : "")
            written += letters
        } else { written = after }
        // Of what is only made up here, one: that Mac knows what it is.
        if !range.isEmpty, range.upperBound <= known { deletes += 1 }
        if written.count > Self.most { forget() }
        return (deletes, letters)
    }

    /// What follows in it where the other one ends.
    private static func more(_ after: String, than old: String) -> String {
        for letters in stride(from: 12, through: 3, by: -1) {
            if let found = after.range(of: String(old.suffix(letters)), options: .backwards) { return String(after[found.upperBound...]) }
        }
        return String(after.dropFirst(old.count))
    }

    mutating func forget() {
        guard !written.isEmpty else { return }
        written = ""
        number += 1
    }
}
