//
//  FilterRegexCache.swift
//  Aere Browser
//
//  (Perf 2026-12-15) Compiled regular expressions of the filter lists' rules, kept for the session. Every main-frame
//  navigation used to compile them again on the main actor: each element-hiding / document exception's URL pattern
//  (`FilterListConverter.AdvancedExceptionRule.matches`, run over every exception for the page's user scripts), each
//  `$removeparam` rule's pattern, each scriptlet / extended-CSS path pattern and each `/regex/` domain. The lists only
//  change with a list update, so the same few thousand patterns were compiled on every page load.
//
//  The answer is the same `NSRegularExpression` (or nil for a pattern ICU refuses) as `try? NSRegularExpression(pattern:
//  options:)`; NSRegularExpression is immutable and safe to share between threads. At most `limit` patterns are kept
//  (the lists hold far fewer); past that a pattern is compiled each time, as before.
//
//  (EX-5, #2414) A list is a stranger's file, and one pattern that backtracks ("(a+)+$") froze Aere on a long address. So a
//  pattern has at most `maxPattern` characters, and one search at most `timeLimit`: past either it counts as one ICU refuses.
//  A list with thousands of such patterns would still add up: after `maxSlow` of them a search has a millisecond.
//  The iPhone app uses this file too (docs/features/iphone-browser.md).
//

import Foundation

nonisolated enum FilterRegexCache {
    /// Most patterns kept (compiled and refused together).
    static let limit = 8_192

    /// Longest pattern taken (EasyList's longest are a few hundred characters).
    static let maxPattern = 2_000

    /// Longest one search may take. An ordinary one takes microseconds.
    static let timeLimit: TimeInterval = 0.02

    static let maxSlow = 10

    private struct Key: Hashable {
        let pattern: String
        let options: UInt
    }

    nonisolated(unsafe) private static var compiled: [Key: NSRegularExpression] = [:]
    nonisolated(unsafe) private static var refused: Set<Key> = []
    nonisolated(unsafe) private static var slow = 0
    private static let lock = NSLock()

    /// `try? NSRegularExpression(pattern: pattern, options: options)`, compiled once per pattern and options.
    static func regex(_ pattern: String, options: NSRegularExpression.Options = []) -> NSRegularExpression? {
        guard pattern.utf16.count <= maxPattern else { return nil }
        let key = Key(pattern: pattern, options: options.rawValue)
        lock.lock()
        if let hit = compiled[key] {
            lock.unlock()
            return hit
        }
        let isRefused = refused.contains(key)
        lock.unlock()
        if isRefused { return nil }
        let made = try? NSRegularExpression(pattern: pattern, options: options)
        lock.lock()
        if compiled.count + refused.count < limit {
            if let made { compiled[key] = made } else { refused.insert(key) }
        }
        lock.unlock()
        return made
    }

    /// Whether `regex` is found in `text`; nil when that took longer than `limit`. Such a pattern is refused from then on (as one ICU
    /// can't read), so the next page doesn't wait for it again.
    static func matches(_ regex: NSRegularExpression, _ text: String, limit: TimeInterval = timeLimit) -> Bool? {
        lock.lock()
        let limit = slow < maxSlow ? limit : min(limit, 0.001)
        lock.unlock()
        let end = ProcessInfo.processInfo.systemUptime + limit
        var isFound = false, ranOut = false
        regex.enumerateMatches(in: text, options: .reportProgress, range: NSRange(text.startIndex..., in: text)) { match, _, stop in
            if match != nil {
                isFound = true
            } else if ProcessInfo.processInfo.systemUptime < end {
                return
            } else {
                ranOut = true
            }
            stop.pointee = true
        }
        guard !ranOut else {
            let key = Key(pattern: regex.pattern, options: regex.options.rawValue)
            lock.lock()
            compiled[key] = nil
            refused.insert(key)
            slow += 1
            lock.unlock()
            return nil
        }
        return isFound
    }

    /// Patterns kept (tests).
    static var count: Int {
        lock.lock()
        defer { lock.unlock() }
        return compiled.count + refused.count
    }

    /// Forgets every kept pattern (tests measure a cold first navigation with it).
    static func reset() {
        lock.lock()
        compiled.removeAll()
        refused.removeAll()
        slow = 0
        lock.unlock()
    }
}
