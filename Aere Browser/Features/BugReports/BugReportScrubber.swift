//
//  BugReportScrubber.swift
//  Aere Browser
//
//  (Report Bug) Takes personal data out of any text that goes into a bug report: links, email addresses, home and volume
//  folder names, secrets, ids, network addresses and names, phone numbers, and this Mac's user name and full name.
//  The relay runs the same rules again (tools/bug-relay/src/report.js `RULES`: keep the two in step). Stack frames, symbol
//  names and hex offsets pass through unchanged, so a report still says where something failed.
//

import Foundation
import SystemConfiguration

nonisolated struct BugReportScrubber: Sendable {
    /// The person's own names on this Mac (the account's short name and full name), replaced wherever they appear.
    let ownNames: [String]

    init(ownNames: [String]) {
        // Too short a name would eat ordinary words.
        self.ownNames = ownNames.map { $0.trimmingCharacters(in: .whitespaces) }.filter { $0.count >= 3 }
            .sorted { $0.count > $1.count }
    }

    /// The names of the account Aere runs in.
    static var forThisMac: BugReportScrubber {
        // Whole names only: a first name alone ("Will", "Mark") is too often an ordinary word. The Mac's own name too
        // ("Jane's MacBook Pro"), and its local host name.
        let computer = SCDynamicStoreCopyComputerName(nil, nil) as String?
        let local = SCDynamicStoreCopyLocalHostName(nil) as String?
        return BugReportScrubber(ownNames: [NSUserName(), NSFullUserName(), computer, local].compactMap { $0 })
    }

    /// (pattern, replacement, case-insensitive), in order.
    private static let patterns: [(String, String, Bool)] = [
        // Links first: an address can hold an email, a token or a path.
        (#"\b[a-z][a-z0-9+.-]{1,15}://[^\s"'<>()\]]+"#, "<link>", true),
        (#"\b[A-Z0-9._%+-]+@[A-Z0-9.-]+\.[A-Z]{2,}\b"#, "<email>", true),
        // A path in a home folder, on another disk or in a temp folder: the whole path (folder and file names can hold
        // spaces), up to a quote, a bracket, the line's end or a ", ", "; " or ". " that ends the phrase. Where it ends
        // can't be told for sure, so too much goes rather than too little.
        (#"(?:/(?:Users|home|Volumes)/|/(?:private/)?var/folders/)[^"'\n<>]*?(?=[,;.]\s|[.,;]?$|["'\n<>()\[\]])"#, "<path>", false),
        // Well-known secret shapes.
        (#"\b(sk-[A-Za-z0-9_-]{8,}|gh[pousr]_[A-Za-z0-9]{20,}|github_pat_[A-Za-z0-9_]{20,}|xox[abposr]-[A-Za-z0-9-]{8,}|AKIA[0-9A-Z]{16}|eyJ[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]{8,})"#,
         "<secret>", false),
        (#"\b[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\b"#, "<id>", true),
        // Long hex or base64 runs (hashes, keys, cookies). Swift's mangled names start with "$s" and are kept.
        (#"(?<![$\w])[0-9a-f]{32,}\b"#, "<secret>", true),
        (#"(?<![$\w/])(?!_+Z)(?=[A-Za-z0-9+/_-]{40,})(?=\S*[A-Z])(?=\S*[a-z])(?=\S*[0-9])[A-Za-z0-9+/_-]{40,}={0,2}"#, "<secret>", false),
        // Network names.
        (#"\b(?:\d{1,3}\.){3}\d{1,3}\b"#, "<ip>", false),
        (#"\b(?:[0-9a-f]{1,4}:){3,7}[0-9a-f]{1,4}\b"#, "<ip>", true),
        (#"\b[\w-]+\.(local|lan|home|internal)\b"#, "<host>", true),
        // Bare domain names ("www.mybank.com"): lower-case labels and a common top-level domain, so Swift names
        // ("Foo.bar", "com.apple.main-thread") stay.
        (#"\b(?:[a-z0-9-]+\.)+(?:com|net|org|io|dev|app|co|edu|gov|me|ai|xyz|info|biz|us|uk|de|fr|ca|au|in|jp|cn|ru|br|nl|es|it|ch|se|no)\b(?![.\w-])"#,
         "<host>", false),
        // Phone numbers (a + and at least 9 digits, or the US shape).
        (#"\+\d[\d ()-]{8,}\d"#, "<phone>", false),
        (#"\(?\b\d{3}\)?[ .-]\d{3}[ .-]\d{4}\b"#, "<phone>", false),
    ]

    private static let rules: [(NSRegularExpression, String)] = patterns.map { pattern, replacement, caseless in
        // The patterns are constants: a typo fails every unit test at once.
        (try! NSRegularExpression(pattern: pattern, options: caseless ? [.caseInsensitive] : []), replacement)
    }

    func scrub(_ text: String) -> String {
        var out = text
        // The shapes first (a name inside an email address or a home folder goes with it), then the names left over.
        for (rule, replacement) in Self.rules {
            out = rule.stringByReplacingMatches(in: out, range: NSRange(out.startIndex..., in: out),
                                                withTemplate: NSRegularExpression.escapedTemplate(for: replacement))
        }
        for name in ownNames {
            let pattern = #"(?<![\w])"# + NSRegularExpression.escapedPattern(for: name) + #"(?![\w])"#
            guard let rule = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { continue }
            out = rule.stringByReplacingMatches(in: out, range: NSRange(out.startIndex..., in: out), withTemplate: "<name>")
        }
        return out
    }

    /// Cleaned and cut to `limit` characters (an ellipsis marks the cut).
    func scrub(_ text: String, limit: Int) -> String {
        let clean = scrub(text)
        return clean.count > limit ? String(clean.prefix(limit)) + "…" : clean
    }
}
