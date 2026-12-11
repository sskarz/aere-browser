//
//  AgentSnapshotDiff.swift
//  Aere Browser
//
//  (M18 Phase 1) Line diff between two snapshots of the same document (the idea of Playwright MCP's snapshot diffs;
//  Aere's own code). Refs are stable for a document's life, so an unchanged element renders to the same line and
//  a diff is meaningful line by line.
//
//  Format (one hunk per run of changes, each after the nearest unchanged line before it):
//
//      r8 Δ r7 (+2 −1)
//      @ h4 heading "Blue mug" level=3
//      - b5 button "Add to cart"
//      + b5 button "Added" disabled
//      + d20 dialog "Added to cart"
//
//  Lines keep their indentation after the marker.
//
//  (Review round 2026-12-11, #1695) How: the common head and tail are trimmed, the middle lines are interned to Ints,
//  Myers' O((n+m)·D) search finds the edit distance D, and a dynamic program over only the 2D+1 diagonals an optimal
//  path can use (instead of the full n×m table) picks the same script the full LCS did: an equal pair is kept, and on
//  a tie a removal comes before an addition. The output is byte for byte what the n×m LCS answered. Too large (more
//  than `maxCells` cells in that band) answers nil: the caller sends the full snapshot. The driver runs it off the
//  main actor.
//

import Foundation

nonisolated enum AgentSnapshotDiff {
    static let maxCells = 4_000_000

    /// The diff text from `old` (revision `from`) to `new` (revision `to`), or nil when too large to compute.
    static func diff(old: String, new: String, from: Int, to: Int) -> String? {
        let a = old.split(separator: "\n", omittingEmptySubsequences: false)
        let b = new.split(separator: "\n", omittingEmptySubsequences: false)
        guard let script = editScript(a, b) else { return nil }
        var added = 0, removed = 0
        for step in script {
            if step.kind == .add { added += 1 } else if step.kind == .remove { removed += 1 }
        }
        if added == 0 && removed == 0 { return "r\(to) Δ r\(from): no changes" }
        var out = ["r\(to) Δ r\(from) (+\(added) −\(removed))"]
        var lastKept: Substring?
        var inHunk = false
        for step in script {
            switch step.kind {
            case .keep:
                lastKept = step.line
                inHunk = false
            case .add, .remove:
                if !inHunk {
                    if let anchor = lastKept { out.append("@ " + anchor.trimmingCharacters(in: .whitespaces)) }
                    else { out.append("@ top") }
                    inHunk = true
                }
                out.append((step.kind == .add ? "+ " : "- ") + step.line)
            }
        }
        return out.joined(separator: "\n")
    }

    enum Kind { case keep, add, remove }
    struct Step { var kind: Kind; var line: Substring }

    /// A shortest edit script over the part between the common head and tail (see the file comment for the rule that
    /// picks among equally short ones). nil when too large.
    static func editScript(_ a: [Substring], _ b: [Substring]) -> [Step]? {
        var head = 0
        while head < a.count, head < b.count, a[head] == b[head] { head += 1 }
        var tail = 0
        while tail < a.count - head, tail < b.count - head, a[a.count - 1 - tail] == b[b.count - 1 - tail] { tail += 1 }
        let midA = Array(a[head..<(a.count - tail)]), midB = Array(b[head..<(b.count - tail)])
        var steps: [Step] = []
        steps.reserveCapacity(a.count + b.count - head - tail)
        for line in a[0..<head] { steps.append(Step(kind: .keep, line: line)) }
        if midA.isEmpty || midB.isEmpty {
            for line in midA { steps.append(Step(kind: .remove, line: line)) }
            for line in midB { steps.append(Step(kind: .add, line: line)) }
        } else {
            // Interned: Int comparisons instead of String ones.
            var ids: [Substring: Int32] = [:]
            ids.reserveCapacity(midA.count + midB.count)
            func intern(_ line: Substring) -> Int32 {
                if let id = ids[line] { return id }
                let id = Int32(ids.count)
                ids[line] = id
                return id
            }
            let x = midA.map(intern), y = midB.map(intern)
            guard let moves = path(x, y) else { return nil }
            var i = 0, j = 0
            for move in moves {
                switch move {
                case .keep: steps.append(Step(kind: .keep, line: midA[i])); i += 1; j += 1
                case .remove: steps.append(Step(kind: .remove, line: midA[i])); i += 1
                case .add: steps.append(Step(kind: .add, line: midB[j])); j += 1
                }
            }
        }
        for line in a[(a.count - tail)...] { steps.append(Step(kind: .keep, line: line)) }
        return steps
    }

    /// The edit distance (insertions + deletions) from `x` to `y` by Myers' greedy search, or nil past `limit`.
    static func distance(_ x: [Int32], _ y: [Int32], limit: Int) -> Int? {
        let n = x.count, m = y.count, maxD = min(n + m, limit)
        let offset = maxD + 1
        var v = [Int](repeating: 0, count: 2 * maxD + 3)
        for d in 0...maxD {
            for k in stride(from: -d, through: d, by: 2) {
                var i: Int
                if k == -d || (k != d && v[offset + k - 1] < v[offset + k + 1]) { i = v[offset + k + 1] }
                else { i = v[offset + k - 1] + 1 }
                var j = i - k
                while i < n, j < m, x[i] == y[j] { i += 1; j += 1 }
                v[offset + k] = i
                if i >= n, j >= m { return d }
            }
        }
        return nil
    }

    /// The moves of the script. For a point on an optimal path, `E(i, j)` (the distance from there to the end)
    /// decides as the full LCS did: keep an equal pair, remove when `E(i+1, j) <= E(i, j+1)`, else add. Only the
    /// diagonals `k = i − j` an optimal path can touch are computed (|k| ≤ D and |k − (n − m)| ≤ D); a neighbour
    /// outside them lies on no optimal path, so treating it as unreachable never changes a decision.
    static func path(_ x: [Int32], _ y: [Int32]) -> [Kind]? {
        let n = x.count, m = y.count
        // When the full table fits, any band fits; otherwise the band of 2D+1 diagonals must.
        let fullFits = n * m <= maxCells
        let limit = fullFits ? n + m : max(0, (maxCells / (n + 1) - 1) / 2)
        guard let d = distance(x, y, limit: limit) else { return nil }
        let kLo = max(-d, n - m - d), kHi = min(d, n - m + d)
        let width = kHi - kLo + 1
        guard fullFits || (n + 1) * width <= maxCells else { return nil }
        let unreachable = Int32.max / 2
        var e = [Int32](repeating: unreachable, count: (n + 1) * width)
        func at(_ i: Int, _ j: Int) -> Int32 {
            let k = i - j
            guard i <= n, j <= m, j >= 0, k >= kLo, k <= kHi else { return unreachable }
            return e[i * width + (k - kLo)]
        }
        for i in stride(from: n, through: 0, by: -1) {
            for k in kLo...kHi {
                let j = i - k
                guard j >= 0, j <= m else { continue }
                let value: Int32
                if i == n { value = Int32(m - j) }
                else if j == m { value = Int32(n - i) }
                else if x[i] == y[j] { value = at(i + 1, j + 1) }
                else { value = min(min(at(i + 1, j), at(i, j + 1)) + 1, unreachable) }
                e[i * width + (k - kLo)] = value
            }
        }
        var moves: [Kind] = []
        moves.reserveCapacity(n + m)
        var i = 0, j = 0
        while i < n, j < m {
            if x[i] == y[j] { moves.append(.keep); i += 1; j += 1 }
            else if at(i + 1, j) <= at(i, j + 1) { moves.append(.remove); i += 1 }
            else { moves.append(.add); j += 1 }
        }
        while i < n { moves.append(.remove); i += 1 }
        while j < m { moves.append(.add); j += 1 }
        return moves
    }
}
