//
//  SyncOrder.swift
//  Aere Browser
//
//  (Sync) Where a tab, a Space or a rule sits in its list, as a short text that sorts: moving one thing changes only that
//  thing's record, and something new always fits between two others.
//

import Foundation

nonisolated enum SyncOrder {
    private static let digits = Array("0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz".utf8)
    private static let values: [UInt8: Int] = Dictionary(uniqueKeysWithValues: digits.enumerated().map { ($1, $0) })
    static let maxLength = 512

    /// Only text `between` could have made: letters and digits, not ending in the lowest one (nothing fits below that).
    static func isValid(_ place: String) -> Bool {
        !place.isEmpty && place.utf8.count <= maxLength && place.utf8.last != digits[0] && place.utf8.allSatisfy { values[$0] != nil }
    }

    /// A place after `low` and before `high` (nil: the start, the end). `jitter` (0 up to 1) keeps two Macs that put something
    /// in the same gap from picking the same place.
    static func between(_ low: String?, _ high: String?, jitter: Double = .random(in: 0..<1)) -> String {
        let a = (low ?? "").utf8.map { values[$0] ?? 0 }
        let b = high?.utf8.map { values[$0] ?? 0 }
        var result: [Int] = []
        var index = 0
        /// Until the result is below `b` already, `b` limits its digits.
        var isBounded = b != nil
        while true {
            let from = index < a.count ? a[index] : 0
            let to = isBounded ? (index < b!.count ? b![index] : 0) : digits.count
            if to - from > 1 {
                // Near the low end of an open gap (things are mostly added at the end), anywhere inside a closed one.
                let room = isBounded ? to - from - 1 : min(to - from - 1, 8)
                result.append(from + 1 + Int(jitter * Double(room)))
                break
            }
            result.append(from)
            if from < to { isBounded = false }
            index += 1
            // `a` isn't below `b`: there is nothing between them. After `a` is as good as it gets.
            if isBounded, index >= b!.count, index >= a.count {
                result.append(digits.count / 2)
                break
            }
        }
        // A second digit of chance, so two Macs rarely meet in a narrow gap.
        result.append(1 + Int((jitter * 997).truncatingRemainder(dividingBy: 1) * Double(digits.count - 1)))
        return String(decoding: result.map { digits[$0] }, as: UTF8.self)
    }

    /// New places for a list in its order now: as few as possible, for what moved and what has none. `places` holds the old
    /// place of each (nil: none).
    static func changes(_ places: [String?], jitter: () -> Double = { .random(in: 0..<1) }) -> [Int: String] {
        let kept = longestRising(places)
        var changes: [Int: String] = [:]
        var last: String?
        var next = 0
        for index in places.indices {
            if next < kept.count, kept[next] == index {
                last = places[index]
                next += 1
                continue
            }
            let place = between(last, next < kept.count ? places[kept[next]] : nil, jitter: jitter())
            changes[index] = place
            last = place
        }
        return changes
    }

    /// The indices of the longest run (with gaps) of places that rise.
    private static func longestRising(_ places: [String?]) -> [Int] {
        var tails: [Int] = []
        var before = [Int](repeating: -1, count: places.count)
        for (index, place) in places.enumerated() {
            guard let place, isValid(place) else { continue }
            var low = 0, high = tails.count
            while low < high {
                let middle = (low + high) / 2
                if places[tails[middle]]! < place { low = middle + 1 } else { high = middle }
            }
            if low > 0 { before[index] = tails[low - 1] }
            if low == tails.count { tails.append(index) } else { tails[low] = index }
        }
        var result: [Int] = []
        var index = tails.last ?? -1
        while index >= 0 {
            result.append(index)
            index = before[index]
        }
        return result.reversed()
    }
}
