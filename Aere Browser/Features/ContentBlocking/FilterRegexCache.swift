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

import Foundation

nonisolated enum FilterRegexCache {
    /// Most patterns kept (compiled and refused together).
    static let limit = 8_192

    private struct Key: Hashable {
        let pattern: String
        let options: UInt
    }

    nonisolated(unsafe) private static var compiled: [Key: NSRegularExpression] = [:]
    nonisolated(unsafe) private static var refused: Set<Key> = []
    private static let lock = NSLock()

    /// `try? NSRegularExpression(pattern: pattern, options: options)`, compiled once per pattern and options.
    static func regex(_ pattern: String, options: NSRegularExpression.Options = []) -> NSRegularExpression? {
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
        lock.unlock()
    }
}
