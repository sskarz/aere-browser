//
//  FlightPathRule.swift
//  Aere Browser
//
//  One Flight Path (`AirTrafficControl`): what is stored of it, which patterns can be saved, and whether one matches a link. The iPhone's browser uses
//  this file too: a link goes to the same Space there.
//

import Foundation

/// How an Air Traffic Control rule matches a link (F4.1).
nonisolated enum ATCMatchKind: String, Sendable, CaseIterable {
    /// The link's host is the pattern or a subdomain of it (`example.com` matches `docs.example.com`).
    case host
    /// `host[:port]/path` starts with the pattern (`example.com/docs`). A scheme in the pattern is ignored.
    case prefix
    /// An ICU regular expression searched in the whole URL string.
    case regex

    var label: String {
        switch self {
        case .host: "Host"
        case .prefix: "Starts with"
        case .regex: "Regex"
        }
    }
}

/// An Air Traffic Control rule as stored (`atc_rules`, columns from v1 + v4). A nil `targetSpaceID` means
/// "Little Arc".
nonisolated struct ATCRuleRecord: Sendable, Equatable {
    var id: UUID
    var sortOrder: Int
    var kind: ATCMatchKind
    var pattern: String
    var targetSpaceID: UUID?
    var isEnabled: Bool
    var createdAt: Date
}

nonisolated enum ATCError: LocalizedError, Equatable {
    case emptyPattern
    case invalidRegex(String)
    case slowRegex
    case notFound

    var errorDescription: String? {
        switch self {
        case .emptyPattern: "Type a host, an address prefix or a regular expression."
        case .invalidRegex(let reason): "That regular expression doesn't compile: \(reason)"
        case .slowRegex: "That regular expression repeats a repeated group (like (a+)+), which can take forever on some links. Simplify it."
        case .notFound: "That rule no longer exists."
        }
    }
}

extension AirTrafficControl {
    /// Checks a pattern and returns it trimmed (host and prefix patterns lower-cased, scheme dropped).
    nonisolated static func validated(_ pattern: String, kind: ATCMatchKind) throws -> String {
        var trimmed = pattern.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw ATCError.emptyPattern }
        switch kind {
        case .regex:
            guard trimmed.count <= maxRegexLength else { throw ATCError.invalidRegex("it is over \(maxRegexLength) characters") }
            do {
                _ = try NSRegularExpression(pattern: trimmed, options: [.caseInsensitive])
            } catch {
                throw ATCError.invalidRegex((error as NSError).localizedFailureReason ?? "invalid pattern")
            }
            if hasNestedQuantifier(trimmed) { throw ATCError.slowRegex }
        case .host, .prefix:
            if let range = trimmed.range(of: "://") { trimmed = String(trimmed[range.upperBound...]) }
            trimmed = trimmed.lowercased()
            if kind == .host {
                trimmed = String(trimmed.prefix { $0 != "/" })
                if trimmed.hasPrefix("*.") { trimmed.removeFirst(2) }
            }
            guard !trimmed.isEmpty else { throw ATCError.emptyPattern }
        }
        return trimmed
    }

    /// True if `rule` (enabled or not) matches `url`.
    nonisolated static func matches(_ kind: ATCMatchKind, pattern: String, url: URL) -> Bool {
        guard let host = url.host()?.lowercased(), !host.isEmpty else { return false }
        switch kind {
        case .host:
            let bare = pattern.split(separator: ":").first.map(String.init) ?? pattern
            if pattern.contains(":"), let port = url.port {
                // "localhost:8080" pins the port too.
                return pattern == "\(host):\(port)"
            }
            return host == bare || host.hasSuffix("." + bare)
        case .prefix:
            let path = url.path(percentEncoded: true)
            let query = url.query(percentEncoded: true).map { "?" + $0 } ?? ""
            let tail = (path.isEmpty ? "/" : path) + query
            let candidates = [host + tail] + (url.port.map { ["\(host):\($0)" + tail] } ?? [])
            return candidates.contains { $0.lowercased().hasPrefix(pattern) }
        case .regex:
            guard let regex = compiled(pattern) else { return false }
            // ICU has no time limit here; bounding the input bounds the worst case of a pattern that slipped
            // past `hasNestedQuantifier` (rules saved before M7, or hand-edited databases).
            let string = String(url.absoluteString.prefix(maxRegexInputLength))
            return regex.firstMatch(in: string, range: NSRange(string.startIndex..., in: string)) != nil
        }
    }

    /// Longest regex pattern accepted, and how much of a URL a regex rule looks at.
    nonisolated static let maxRegexLength = 512
    nonisolated static let maxRegexInputLength = 2_048

    /// Compiled patterns, so 10 000 rules don't recompile on every link.
    private nonisolated static let regexCache = RegexCache()

    nonisolated static func compiled(_ pattern: String) -> NSRegularExpression? {
        regexCache.regex(for: pattern)
    }

    /// A cheap guard against catastrophic backtracking: a quantified group that itself contains a quantifier,
    /// like `(a+)+`, `(\\w*)*`, `(x|y+){2,}`. It rejects some harmless patterns too; the error says why.
    nonisolated static func hasNestedQuantifier(_ pattern: String) -> Bool {
        var stack: [Bool] = []          // per open group: does it contain a quantifier?
        var escaped = false
        var inClass = false
        var previousClosedGroupHadQuantifier = false
        for character in pattern {
            if escaped {
                escaped = false
                previousClosedGroupHadQuantifier = false
                continue
            }
            switch character {
            case "\\": escaped = true
            case "[" where !inClass: inClass = true
            case "]" where inClass: inClass = false
            case _ where inClass: continue
            case "(":
                stack.append(false)
                previousClosedGroupHadQuantifier = false
                continue
            case ")":
                let had = stack.popLast() ?? false
                if had, !stack.isEmpty { stack[stack.count - 1] = true }
                previousClosedGroupHadQuantifier = had
                continue
            case "+", "*", "{":
                if previousClosedGroupHadQuantifier { return true }
                if !stack.isEmpty { stack[stack.count - 1] = true }
            case "?":
                // `(?:`, lazy `+?` — not a repetition of its own.
                break
            default: break
            }
            previousClosedGroupHadQuantifier = false
        }
        return false
    }
}

/// Thread-safe cache of compiled ATC regexes (bounded; cleared when full).
nonisolated final class RegexCache: @unchecked Sendable {
    private let lock = NSLock()
    private var cache: [String: NSRegularExpression] = [:]
    private var failed: Set<String> = []

    func regex(for pattern: String) -> NSRegularExpression? {
        lock.lock()
        defer { lock.unlock() }
        if let regex = cache[pattern] { return regex }
        if failed.contains(pattern) { return nil }
        if cache.count > 20_000 { cache.removeAll() }
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
            failed.insert(pattern)
            return nil
        }
        cache[pattern] = regex
        return regex
    }
}
