//
//  ListContinuation.swift
//  Aere Browser
//
//  (2026-12-22, Sanskar: "when i use numbers it should auto add second numbers, same thing how google docs does it")
//  A new line in the chat box continues the list the caret is in:
//
//      1. first⇧↩        →  2.          also 1) a. a) A. i. i) I. and the bullets - * •
//      2. (empty)⇧↩      →  the list ends; an empty item under a parent goes back up to the parent's next number
//      in the middle     →  the items after it are renumbered
//
//  Pure text in, one edit out, so ⌘Z takes it back in one step. The words stay plain text: the agent reads "2. …".
//

import Foundation

struct ListContinuation: Equatable {
    /// What the new line changes: `range` (UTF-16, as `NSTextView` counts) becomes `replacement`, the caret goes to `caret`.
    let range: NSRange
    let replacement: String
    let caret: Int

    /// The edit a new line makes at `selection` in `text`, or nil when the caret isn't in a list item (a plain new line).
    init?(newLineIn text: String, selection: NSRange) {
        let ns = text as NSString
        guard selection.location != NSNotFound, NSMaxRange(selection) <= ns.length else { return nil }
        let line = Line(at: selection.location, in: ns)
        guard let item = Item(line, in: ns), selection.location >= line.start + item.prefixLength,
              !Self.isInCodeBlock(line, in: ns) else { return nil }

        // An empty item: the list ends here, or goes back up to the list around it.
        let isEmpty = ns.substring(with: NSRange(location: line.start + item.prefixLength,
                                                 length: line.end - line.start - item.prefixLength))
            .allSatisfy(\.isWhitespace)
        if isEmpty, selection.length == 0 {
            let whole = NSRange(location: line.start, length: line.end - line.start)
            let parent = item.parent(above: line, in: ns)?.next
            self.init(replacing: whole, with: parent?.prefix ?? "", newItem: parent, in: ns)
            return
        }
        guard let next = item.next else { return nil }
        self.init(replacing: selection, with: "\n" + next.prefix, newItem: next, in: ns)
    }

    /// The caret goes after `text`; the items that follow `newItem` in its list count on from it.
    private init(replacing range: NSRange, with text: String, newItem: Item?, in ns: NSString) {
        let caret = range.location + (text as NSString).length
        var replaced = range
        var replacement = text
        if let newItem {
            var expected = newItem
            var line = Line(at: NSMaxRange(range), in: ns)
            while let below = line.below(in: ns) {
                line = below
                if line.isBlank(in: ns) { continue }
                guard let raw = RawItem(line, in: ns), raw.width >= newItem.width else { break }
                if raw.width > newItem.width { continue }
                guard raw.marker == expected.marker, let next = expected.next else { break }
                let marker = NSRange(location: line.start + (raw.indent as NSString).length, length: (raw.marker as NSString).length)
                let between = NSRange(location: NSMaxRange(replaced), length: marker.location - NSMaxRange(replaced))
                replacement += ns.substring(with: between) + next.marker
                replaced.length = NSMaxRange(marker) - replaced.location
                expected = next
            }
        }
        self.range = replaced
        self.replacement = replacement
        self.caret = caret
    }

    /// Between ``` fences a "- " or "1. " is code, not a list.
    private static func isInCodeBlock(_ line: Line, in ns: NSString) -> Bool {
        var fences = 0
        var line = line
        while let above = line.above(in: ns) {
            line = above
            if line.text(in: ns).drop(while: { $0 == " " || $0 == "\t" }).hasPrefix("```") { fences += 1 }
        }
        return fences % 2 == 1
    }
}

// MARK: - Lines and items

private extension ListContinuation {
    /// One line of the text, without its line break.
    struct Line {
        let start: Int
        let end: Int
        /// Where the next line starts (== `end` on a last line without a line break).
        let nextStart: Int

        init(at location: Int, in ns: NSString) {
            var start = 0, end = 0, contentsEnd = 0
            ns.getLineStart(&start, end: &end, contentsEnd: &contentsEnd, for: NSRange(location: location, length: 0))
            (self.start, self.end, nextStart) = (start, contentsEnd, end)
        }

        func text(in ns: NSString) -> String { ns.substring(with: NSRange(location: start, length: end - start)) }
        func isBlank(in ns: NSString) -> Bool { text(in: ns).allSatisfy(\.isWhitespace) }
        func above(in ns: NSString) -> Line? { start > 0 ? Line(at: start - 1, in: ns) : nil }
        func below(in ns: NSString) -> Line? { nextStart > end && nextStart < ns.length ? Line(at: nextStart, in: ns) : nil }
    }

    /// A line that looks like a list item: its indent, "2" and "." (or a bullet), and the blanks after them.
    struct RawItem {
        let indent: String
        /// "2", "b", "iv", or the bullet itself.
        let label: String
        /// "." or ")"; empty for a bullet.
        let delimiter: String
        let gap: String

        var marker: String { label + delimiter }
        var prefixLength: Int { ((indent + marker + gap) as NSString).length }
        /// How far in the item sits (a tab counts as four spaces).
        var width: Int { ListContinuation.width(indent) }

        init?(_ line: Line, in ns: NSString) {
            let text = line.text(in: ns)
            let pattern = #/([ \t]*)(?:([\-*•])|(0|[1-9][0-9]{0,2}|[a-zA-Z]{1,6})([.)]))([ \t]+)/#
            guard let match = text.prefixMatch(of: pattern) else { return nil }
            indent = String(match.1)
            label = String(match.2 ?? match.3 ?? "")
            delimiter = String(match.4 ?? "")
            gap = String(match.5)
        }
    }

    static func width(_ indent: String) -> Int { indent.reduce(0) { $0 + ($1 == "\t" ? 4 : 1) } }

    /// A list item whose place in its list is known.
    struct Item {
        let indent: String
        let kind: Kind
        let gap: String

        enum Kind {
            case bullet(String)
            case counted(Numbering, Int, delimiter: String)
        }

        var marker: String {
            switch kind {
            case .bullet(let bullet): bullet
            case .counted(let numbering, let ordinal, let delimiter): (numbering.label(ordinal) ?? "") + delimiter
            }
        }
        var prefix: String { indent + marker + gap }
        var prefixLength: Int { (prefix as NSString).length }
        var width: Int { ListContinuation.width(indent) }

        /// The item after this one; nil past the last one Aere counts to ("z.").
        var next: Item? {
            guard case .counted(let numbering, let ordinal, let delimiter) = kind else { return self }
            guard numbering.label(ordinal + 1) != nil else { return nil }
            return Item(indent: indent, kind: .counted(numbering, ordinal + 1, delimiter: delimiter), gap: gap)
        }

        private init(indent: String, kind: Kind, gap: String) {
            (self.indent, self.kind, self.gap) = (indent, kind, gap)
        }

        /// Any number is an item. A letter or a roman number is one only as the first ("a.", "i.") or right after the one
        /// before it, so "etc. " or "J. Smith" isn't a list, and "i." after "h." is a letter.
        init?(_ line: Line, in ns: NSString) {
            guard let raw = RawItem(line, in: ns) else { return nil }
            if raw.delimiter.isEmpty {
                self.init(indent: raw.indent, kind: .bullet(raw.label), gap: raw.gap)
                return
            }
            let readings = Numbering.allCases.compactMap { numbering in numbering.ordinal(raw.label).map { (numbering, $0) } }
            guard !readings.isEmpty else { return nil }
            let before = Self.markerBefore(raw, line, in: ns)
            guard let (numbering, ordinal) = readings.first(where: { numbering, ordinal in
                numbering == .number || numbering.label(ordinal - 1).map { $0 + raw.delimiter == before } == true
            }) ?? readings.first(where: { $0.1 == 1 }) else { return nil }
            self.init(indent: raw.indent, kind: .counted(numbering, ordinal, delimiter: raw.delimiter), gap: raw.gap)
        }

        /// The marker of the item above `line` in the same list.
        private static func markerBefore(_ raw: RawItem, _ line: Line, in ns: NSString) -> String? {
            var line = line
            while let above = line.above(in: ns) {
                line = above
                guard let other = RawItem(line, in: ns), other.width <= raw.width else { continue }
                return other.width == raw.width ? other.marker : nil
            }
            return nil
        }

        /// The item this one sits under: the nearest one above that is less far in.
        func parent(above line: Line, in ns: NSString) -> Item? {
            var line = line
            while width > 0, let above = line.above(in: ns) {
                line = above
                if let raw = RawItem(line, in: ns), raw.width < width { return Item(line, in: ns) }
            }
            return nil
        }
    }

    /// 1 2 3, i ii iii, I II III, a b c, A B C. Roman comes first: "i." starts a roman list, as in Google Docs.
    enum Numbering: CaseIterable {
        case number, lowerRoman, upperRoman, lowerLetter, upperLetter

        /// How `ordinal` is written; nil where this numbering doesn't count.
        func label(_ ordinal: Int) -> String? {
            switch self {
            case .number:
                return ordinal >= 0 ? String(ordinal) : nil
            case .lowerRoman:
                guard (1...39).contains(ordinal) else { return nil }
                let ones = ["", "i", "ii", "iii", "iv", "v", "vi", "vii", "viii", "ix"]
                return String(repeating: "x", count: ordinal / 10) + ones[ordinal % 10]
            case .lowerLetter:
                guard (1...26).contains(ordinal) else { return nil }
                return String(UnicodeScalar(UInt8(96 + ordinal)))
            case .upperRoman: return Self.lowerRoman.label(ordinal)?.uppercased()
            case .upperLetter: return Self.lowerLetter.label(ordinal)?.uppercased()
            }
        }

        func ordinal(_ label: String) -> Int? {
            self == .number ? Int(label) : (1...39).first { self.label($0) == label }
        }
    }
}
