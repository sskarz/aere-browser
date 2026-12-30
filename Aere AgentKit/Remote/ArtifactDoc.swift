//
//  ArtifactDoc.swift
//  AereAgentKit
//
//  A doc the person types in while its agent may be writing it too (docs/features/designs.md, "Docs"): both changes as one text, piece by piece
//  (a paragraph, an item, a row, a code block). Where both changed the same piece the person's stands, and what they took out stays out.
//

import Foundation

nonisolated public enum ArtifactDoc {
    /// `mine` is the person's text, made from `base`; `theirs` is what is stored now.
    public static func merged(base: String, mine: String, theirs: String) -> String {
        if theirs == base || theirs == mine { return mine }
        if mine == base { return theirs }
        // (By "\n" alone, so that other line ends stay.)
        func lines(_ text: String) -> [String] { text.unicodeScalars.split(separator: "\n", omittingEmptySubsequences: false).map { String($0) } }
        let (old, person, agent) = (lines(base), lines(mine), lines(theirs))
        var out = joined(Text(old), Text(person), Text(agent))
        // (The last line of a file has no end of its own, and may not be the last one any more.)
        if [person, agent].allSatisfy({ $0.count > 1 && $0.dropLast().allSatisfy { $0.hasSuffix("\r") } }) {
            for index in out.indices { while out[index].hasSuffix("\r") { out[index].unicodeScalars.removeLast() } }
            for index in out.indices.dropLast() { out[index] += "\r" }
        }
        return out.joined(separator: "\n")
    }

    private static func joined(_ old: Text, _ person: Text, _ agent: Text) -> [String] {
        let ((inPerson, anewByPerson), (inAgent, anewByAgent)) = (places(of: old, in: person), places(of: old, in: agent))
        var out: [Placed] = [], new: (person: [Placed], agent: [Placed]) = ([], [])
        var (p, a) = (0, 0)
        /// The last piece of `old` each of them still has.
        var (keptByPerson, keptByAgent) = (-1, -1)
        /// The pieces the person changed or took out, and for which the agent wrote something else: that isn't said beside theirs.
        var replaced: [Int] = []
        /// What both wrote anew before the piece they still share: the person's first, but not before what the agent wrote further up.
        func join() {
            // (Both are in the order of `old`: each piece that was replaced takes the first one left that stands for it.)
            var gone = replaced[...]
            var added = new.agent.filter { one in
                while let index = gone.first, index < one.gap.lowerBound { gone.removeFirst() }
                guard let index = gone.first, one.gap.contains(index) else { return true }
                gone.removeFirst()
                return false
            }[...]
            if added.map(\.piece.text) == new.person.map(\.piece.text) { added = [] }
            for piece in new.person {
                while let first = added.first, first.gap.lowerBound < piece.gap.lowerBound, first.gap.upperBound <= piece.gap.upperBound { out.append(added.removeFirst()) }
                out.append(piece)
            }
            out += added
            (new, replaced) = (([], []), [])
        }
        /// Before the piece `index` of `old`.
        func takeNew(_ index: Int, _ toPerson: Int?, _ toAgent: Int?) {
            if let toPerson {
                new.person += (p..<toPerson).map { Placed(piece: person.pieces[$0], person: $0, gap: keptByPerson + 1..<index) }
                (p, keptByPerson) = (toPerson + 1, index)
            }
            if let toAgent {
                new.agent += (a..<toAgent).map { Placed(piece: agent.pieces[$0], agent: $0, gap: keptByAgent + 1..<index) }
                (a, keptByAgent) = (toAgent + 1, index)
            }
        }
        for (index, piece) in old.pieces.enumerated() {
            takeNew(index, inPerson[index], inAgent[index])
            let (here, there) = (inPerson[index].map { person.pieces[$0] }, inAgent[index].map { agent.pieces[$0] })
            if let here, let there {
                join()
                // (One written anew only stands where that one did: nothing of the two is mixed.)
                let isAnew = anewByPerson.contains(index) || anewByAgent.contains(index)
                out.append(Placed(piece: !isAnew ? piece.with(here, there) : here.saysTheSame(as: piece) ? there : here, old: index, person: inPerson[index], agent: inAgent[index]))
            } else if let here, !here.saysTheSame(as: piece) {
                join()
                out.append(Placed(piece: here, old: index, person: inPerson[index]))
                replaced = [index]
            } else if here == nil, there == nil {
                replaced.append(index)
            }
        }
        takeNew(old.pieces.count, person.pieces.count, agent.pieces.count)
        join()
        if !out.isEmpty { out[0].piece.before = person.pieces.first?.before ?? [] }
        // What stands before a piece is as on the side where the one before it is the same. A piece that is new on one side only may stand right
        // behind one that had nothing after it. Items of a list and rows of a table stay together, and so does what always did.
        for index in out.indices.dropFirst() {
            let (last, next) = (out[index - 1], out[index])
            func follows(_ one: Int?, _ other: Int?) -> Bool { if let one, let other { one + 1 == other } else { false } }
            switch (follows(last.person, next.person), follows(last.agent, next.agent)) {
            case (true, true): break
            case (true, false): out[index].piece.before = person.pieces[next.person!].before
            case (false, true): out[index].piece.before = agent.pieces[next.agent!].before
            case (false, false):
                guard next.piece.before.isEmpty, !(last.piece.isRow && next.piece.isRow) else { continue }
                if let from = last.old, let to = next.old, from < to, old.pieces[(from + 1)...to].allSatisfy(\.before.isEmpty) { continue }
                out[index].piece.before = [""]
            }
        }
        return out.flatMap { $0.piece.before + $0.piece.lines } + (person.end == old.end ? agent.end : person.end)
    }

    /// A piece in the joined text, and where it stood in the three others.
    private struct Placed {
        var piece: Piece
        var old, person, agent: Int?
        /// Of a new one: the pieces of `old` it stands for (empty: it was only added there).
        var gap = 0..<0
    }

    // MARK: Pieces

    private struct Piece {
        /// What stands before the words: the spaces and the dot, number or signs.
        var mark = ""
        var box = ""
        var body: [String]
        /// The empty lines before it.
        var before: [String] = []
        /// Of a list, a table or a quote, whose lines follow each other.
        var isRow = false
        /// Code: every space counts.
        var isExact = false
        /// What it says, however it is spaced and broken into lines.
        private(set) var key = ""

        init(_ lines: [String], before: [String], isRow: Bool = false, isTable: Bool = false, isExact: Bool = false) {
            (body, self.before, self.isRow, self.isExact) = (lines, before, isRow || isTable, isExact)
            if !isTable, !isExact { mark = String(lines[0].prefix(isRow ? ArtifactDoc.itemMark(lines[0]) ?? 0 : ArtifactDoc.heading(lines[0]))) }
            body[0].removeFirst(mark.count)
            if isRow, let sign = body[0].dropFirst().first, body[0].hasPrefix("["), " xX".contains(sign), body[0].dropFirst(2).hasPrefix("] ") {
                box = String(body[0].prefix(4))
                body[0].removeFirst(4)
            }
            if isExact { key = body.map { $0.hasSuffix("\r") ? String($0.unicodeScalars.dropLast()) : $0 }.joined(separator: "\n"); return }
            var words = body.joined(separator: " ").split(whereSeparator: \.isWhitespace).joined(separator: " ")
            if isTable {
                words = words.replacingOccurrences(of: " |", with: "|").replacingOccurrences(of: "| ", with: "|")
                if words.allSatisfy({ "|:- ".contains($0) }) { while words.contains("----") { words = words.replacingOccurrences(of: "----", with: "---") } }
                if words.hasPrefix("|") { words.removeFirst() }
                if words.hasSuffix("|"), !words.hasSuffix("\\|") { words.removeLast() }
            }
            key = words
        }

        /// One line as it is, for joining what stands inside a piece.
        init(line: String) { (body, isRow, isExact, key) = ([line], true, true, line) }

        var lines: [String] { [mark + box + body[0]] + body.dropFirst() }
        var text: String { lines.joined(separator: "\n") }

        /// Which mark, not which number or how far in.
        private var kind: String { let kind = mark.filter { !$0.isWhitespace }; return kind.first?.isNumber == true ? "1" : kind }
        /// Text, a row or code, both.
        func isLike(_ other: Piece) -> Bool { isRow == other.isRow && isExact == other.isExact }
        func saysTheSame(as other: Piece) -> Bool { key == other.key && isTicked == other.isTicked && kind == other.kind }
        private var isTicked: Bool? { box.isEmpty ? nil : !box.hasPrefix("[ ") }

        /// What both made of this one.
        func with(_ here: Piece, _ there: Piece) -> Piece {
            var out = here
            if here.mark == mark || (here.kind == kind && there.kind != kind) { out.mark = there.mark }
            if here.isTicked == isTicked { out.box = there.box }
            if here.before == before { out.before = there.before }
            if here.key == key { if there.key != key || here.body == body { out.body = there.body } } else if there.key != key, here.key != there.key, let both = inside(here, there), !both.isEmpty { out.body = both }
            return out
        }

        /// Both changed it: line by line, if each left most of its lines.
        private func inside(_ here: Piece, _ there: Piece) -> [String]? {
            guard body.count > 1, here.body.count > 1, there.body.count > 1 else { return nil }
            let lines = Set(body)
            guard [here, there].allSatisfy({ $0.body.count { lines.contains($0) } * 2 >= max(body.count, $0.body.count) }) else { return nil }
            return ArtifactDoc.joined(Text(of: body), Text(of: here.body), Text(of: there.body))
        }
    }

    /// How long "## " at a line's start is.
    private static func heading(_ line: String) -> Int {
        let signs = line.prefix { $0 == "#" }.count
        return (1...6).contains(signs) && line.dropFirst(signs).first == " " ? signs + 1 : 0
    }

    /// How long "  - " or "12. " at a line's start is.
    private static func itemMark(_ line: String) -> Int? {
        let spaces = line.prefix { $0 == " " || $0 == "\t" }.count, rest = line.dropFirst(spaces)
        if let first = rest.first, "-*+".contains(first) { return rest.dropFirst().first == " " ? spaces + 2 : nil }
        let digits = rest.prefix { $0.isNumber }.count, after = rest.dropFirst(digits)
        return (1...9).contains(digits) && (after.first == "." || after.first == ")") && after.dropFirst().first == " " ? spaces + digits + 2 : nil
    }

    private struct Text {
        var pieces: [Piece] = []
        /// The empty lines at its end.
        var end: [String] = []

        init(of lines: [String]) { pieces = lines.map(Piece.init(line:)) }

        init(_ lines: [String]) {
            let trimmed = lines.map { $0.trimmingCharacters(in: .whitespaces.union(.newlines)) }
            func isSeparator(_ index: Int) -> Bool { index < lines.count && trimmed[index].contains("-") && trimmed[index].contains("|") && trimmed[index].allSatisfy { "|:- ".contains($0) } }
            func fence(_ line: String) -> (sign: Character, count: Int)? {
                guard let sign = line.first, sign == "`" || sign == "~" else { return nil }
                let count = line.prefix { $0 == sign }.count
                return count >= 3 && !(sign == "`" && line.dropFirst(count).contains("`")) ? (sign, count) : nil
            }
            func isRule(_ line: String) -> Bool { let signs = line.filter { $0 != " " }; return signs.count >= 3 && "-*_".contains(signs.first!) && signs.allSatisfy { $0 == signs.first } }
            var index = 0, isInTable = false
            func startsAnew(_ index: Int) -> Bool {
                let line = trimmed[index]
                return line.isEmpty || fence(line) != nil || ArtifactDoc.heading(line) > 0 || isRule(line) || ArtifactDoc.itemMark(lines[index]) != nil || line.hasPrefix(">")
                    || line.hasPrefix("|") || (line.contains("|") && isSeparator(index + 1))
            }
            while index < lines.count {
                let line = trimmed[index], begins = index
                if line.isEmpty { end.append(lines[index]); index += 1; isInTable = false; continue }
                index += 1
                let wasInTable = isInTable
                isInTable = false
                func add(isRow: Bool = false, isTable: Bool = false, isExact: Bool = false) {
                    pieces.append(Piece(Array(lines[begins..<index]), before: end, isRow: isRow, isTable: isTable, isExact: isExact))
                    end = []
                }
                if let opened = fence(line) {
                    while index < lines.count {
                        index += 1
                        if let closing = fence(trimmed[index - 1]), closing.sign == opened.sign, closing.count >= opened.count, trimmed[index - 1].count == closing.count { break }
                    }
                    add(isExact: true)
                } else if ArtifactDoc.heading(line) > 0 || isRule(line) {
                    add()
                } else if line.contains("|"), wasInTable || line.hasPrefix("|") || isSeparator(index) {
                    isInTable = true
                    add(isTable: true)
                } else if line.hasPrefix(">") {
                    while index < lines.count, trimmed[index].hasPrefix(">") || !startsAnew(index) { index += 1 }
                    add(isRow: true)
                } else {
                    let isItem = ArtifactDoc.itemMark(lines[begins]) != nil
                    while index < lines.count, !startsAnew(index) { index += 1 }
                    add(isRow: isItem)
                }
            }
        }
    }

    // MARK: What became of each piece

    /// Where each piece of `old` is in `new`, reworded or not; nil: it isn't there any more. `anew`: only its place says so, not one word.
    private static func places(of old: Text, in new: Text) -> (places: [Int?], anew: Set<Int>) {
        var places = [Int?](repeating: nil, count: old.pieces.count)
        var ids: [String: Int] = [:]
        func id(_ word: String) -> Int { ids[word, default: ids.count + 1] }
        func numbered(_ pieces: [Piece]) -> [Int] { pieces.map { let id = id($0.key); ids[$0.key] = id; return id } }
        let (from, to) = (numbered(old.pieces), numbered(new.pieces))

        /// First what says the same: at both ends, then what stands there only once on each side, in the longest order they share.
        func match(_ o: Range<Int>, _ n: Range<Int>, isLast: Bool) {
            var (o, n) = (o, n)
            while let a = o.first, let b = n.first, from[a] == to[b] { places[a] = b; o.removeFirst(); n.removeFirst() }
            while let a = o.last, let b = n.last, from[a] == to[b] { places[a] = b; o.removeLast(); n.removeLast() }
            guard !o.isEmpty, !n.isEmpty else { return }
            // (`isLast`: the second "End." is that of the other text.)
            func once(_ range: Range<Int>, _ ids: [Int]) -> [[Int]: Int] {
                var seen: [Int: Int] = [:], found: [[Int]: Int] = [:]
                for index in range { seen[ids[index], default: 0] += 1; found[[ids[index], isLast ? seen[ids[index]]! : 1]] = index }
                return isLast ? found : found.filter { seen[$0.key[0]] == 1 }
            }
            let there = once(n, to), pairs = once(o, from).compactMap { key, index in there[key].map { (index, $0) } }.sorted { $0.0 < $1.0 }
            let kept = longestOrder(pairs)
            if kept.isEmpty {
                if o.count * n.count <= 250_000 { reworded(o, n) } else if !isLast { match(o, n, isLast: true) }
                return
            }
            var (a, b) = (o.lowerBound, n.lowerBound)
            for (one, other) in kept {
                places[one] = other
                match(a..<one, b..<other, isLast: isLast)
                (a, b) = (one + 1, other + 1)
            }
            match(a..<o.upperBound, b..<n.upperBound, isLast: isLast)
        }

        func words(_ piece: Piece) -> Set<Int> {
            Set(piece.key.lowercased().split { !$0.isLetter && !$0.isNumber }.map { let word = "\u{0}\($0)", id = id(word); ids[word] = id; return id })
        }
        /// Then, in between, what is most alike.
        func reworded(_ o: Range<Int>, _ n: Range<Int>) {
            let (one, other) = (o.map { words(old.pieces[$0]) }, n.map { words(new.pieces[$0]) })
            func alike(_ a: Int, _ b: Int) -> Double {
                if from[o.lowerBound + a] == to[n.lowerBound + b] { return 3 }
                let most = max(one[a].count, other[b].count), least = min(one[a].count, other[b].count)
                guard most > 1, least * 2 >= most, old.pieces[o.lowerBound + a].isExact == new.pieces[n.lowerBound + b].isExact else { return 0 }
                let shared = one[a].intersection(other[b]).count
                return shared * 2 >= most ? Double(shared) / Double(most) : 0
            }
            var best = [[Double]](repeating: Array(repeating: 0, count: other.count + 1), count: one.count + 1), same = best
            for a in one.indices.reversed() {
                for b in other.indices.reversed() {
                    same[a][b] = alike(a, b)
                    best[a][b] = max(best[a + 1][b], best[a][b + 1], same[a][b] > 0 ? same[a][b] + best[a + 1][b + 1] : 0)
                }
            }
            var (a, b) = (0, 0)
            while a < one.count, b < other.count {
                if same[a][b] > 0, best[a][b] == same[a][b] + best[a + 1][b + 1] { places[o.lowerBound + a] = n.lowerBound + b; a += 1; b += 1 } else if best[a][b] == best[a + 1][b] { a += 1 } else { b += 1 }
            }
        }
        match(old.pieces.indices, new.pieces.indices, isLast: false)
        // As many as before between two that stayed: those were written anew, one for one.
        var (o, n) = (0, 0), anew: Set<Int> = []
        for next in Array(places.indices.filter { places[$0] != nil }) + [places.count] {
            let to = next < places.count ? places[next]! : new.pieces.count
            if next - o == to - n { for step in 0..<(next - o) where old.pieces[o + step].isLike(new.pieces[n + step]) {
                places[o + step] = n + step
                anew.insert(o + step)
            } }
            (o, n) = (next + 1, to + 1)
        }
        return (places, anew)
    }

    /// Of pairs in the first one's order, the most whose second ones are in order too.
    private static func longestOrder(_ pairs: [(Int, Int)]) -> [(Int, Int)] {
        var ends: [Int] = [], before = [Int?](repeating: nil, count: pairs.count)
        for (index, pair) in pairs.enumerated() {
            var (low, high) = (0, ends.count)
            while low < high { let middle = (low + high) / 2; if pairs[ends[middle]].1 < pair.1 { low = middle + 1 } else { high = middle } }
            before[index] = low > 0 ? ends[low - 1] : nil
            if low == ends.count { ends.append(index) } else { ends[low] = index }
        }
        var out: [(Int, Int)] = [], at = ends.last
        while let index = at { out.append(pairs[index]); at = before[index] }
        return out.reversed()
    }
}
