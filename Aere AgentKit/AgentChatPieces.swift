import Foundation

/// (2026-12-29) Up to beta 56 what an agent's helpers wrote stood in the chat as its answer, cut wherever another of them had a
/// thought: also in the middle of a word. This finds those pieces in a saved chat, so that they can be put together again.
nonisolated public enum AgentChatPieces {
    public enum Row {
        case answer(String)
        /// A row of steps with nothing in it but a thought.
        case thought
        /// A message of the person's (or of another agent).
        case message
        case other
    }

    /// For each row that stays, the rows it is made of: itself, and the later pieces of its answer. (The thoughts between them go.)
    /// `most`: an answer gets no longer than this many bytes, because a longer one would be cut when the chat is saved.
    public static func joined(_ rows: [Row], most: Int) -> [[Int]] {
        var out: [[Int]] = []
        out.reserveCapacity(rows.count)
        var start = 0
        while start < rows.count {
            var end = start + 1
            while end < rows.count { if case .message = rows[end] { break }; end += 1 }
            join(rows, start..<end, most: most, into: &out)
            start = end
        }
        return out
    }

    private static func join(_ rows: [Row], _ turn: Range<Int>, most: Int, into out: inout [[Int]]) {
        // A message of its own doesn't begin with a space. Two that do, right after a thought: this turn was cut in pieces.
        var cuts = 0
        for index in turn.dropFirst(2) where cuts < 2 {
            if case .answer(let text) = rows[index], text.first == " ", case .thought = rows[index - 1], case .answer = rows[index - 2] { cuts += 1 }
        }
        guard cuts >= 2 else { return out += turn.map { [$0] } }
        var index = turn.lowerBound
        while index < turn.upperBound {
            var pieces = [index]
            if case .answer(var last) = rows[index] {
                var size = last.utf8.count
                while index + 2 < turn.upperBound, case .thought = rows[index + 1], case .answer(let next) = rows[index + 2],
                      size + next.utf8.count <= most, goesOn(last, with: next) {
                    size += next.utf8.count
                    last = next
                    index += 2
                    pieces.append(index)
                }
            }
            out.append(pieces)
            index += 1
        }
    }

    /// `next` is the rest of a sentence, a word or a table that `text` breaks off in.
    private static func goesOn(_ text: String, with next: String) -> Bool {
        guard let end = text.last, let start = next.first else { return true }
        if start == " " || end.isWhitespace { return true }
        // (An empty line first: some models begin a message of their own with one.)
        if start.isNewline { return next.dropFirst().first?.isNewline != true }
        if ",.;:!?)%’'".contains(start) || "-–/_([{,'’|#$=+&@<“".contains(end) { return true }
        return (end.isLetter || end.isNumber) && (start.isLowercase || start.isNumber)
    }
}
