//
//  BugReportScrubber.swift
//  Aere Browser
//
//  (Report Bug) Takes personal data out of any text that goes into a bug report: links, email addresses, file names in
//  quotes, home, disk and temp folder paths, secrets, ids, network addresses and names, phone numbers, and this Mac's
//  user name and full name. The relay runs the same rules again (tools/bug-relay/src/report.js `RULES`: keep the two in
//  step). Stack frames, symbol names and hex offsets pass through unchanged, so a report still says where something failed.
//  The two engines differ in places: "\b" and "\w" take non-ASCII letters as word characters here (ICU) but not in
//  JavaScript, so a rule that must agree uses explicit classes ("\p{L}") instead; and `scrub(_:limit:)` cuts by
//  characters here, by UTF-16 units there.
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

    /// (pattern, replacement, case-insensitive), in order. Every repetition is bounded, or can only start at the beginning
    /// of a run, so no text makes a rule backtrack for long.
    private static let patterns: [(String, String, Bool)] = [
        // Links first: an address can hold an email, a token or a path.
        (#"\b[a-z][a-z0-9+.-]{1,15}://[^\s"'<>()\]]+"#, "<link>", true),
        (#"\bmailto:[^\s"'<>()]+"#, "<email>", true),
        // An email address. Any letter may be in it ("jürgen@bücher.de"); it starts where a run of letters, digits and
        // "_" starts (a lookbehind, not "\b", which ICU and JavaScript draw differently around non-ASCII letters). Its
        // domain may already be "<host>" (the relay cleans what the app already cleaned).
        (#"(?<![\p{L}\p{M}\p{N}_])[\p{L}\p{M}\p{N}_.%+-]{1,64}[@＠](?:[\p{L}\p{M}\p{N}.-]{1,253}\.[\p{L}\p{M}]{2,24}(?![\p{L}\p{M}\p{N}_])|<host>)"#, "<email>", true),
        // A file name in curly quotes, as Cocoa errors give it ("The file “Tax 2025.pdf” couldn’t be opened"): one that
        // looks like a file, or anything quoted after "file", "folder", "document", "item" or "named".
        (#"“[^”\n]{1,255}\.[A-Za-z0-9]{1,8}”|(?<=\b(?:file|folder|document|item|named) )“[^”\n]{1,255}”"#, "“<file>”", true),
        // A path in a home folder (also "~/" and URL-encoded), on another disk or in a temp folder: the whole path. Folder
        // and file names can hold spaces, apostrophes and brackets, so a path ends only at the line's end, a double quote,
        // a brace, a quote mark that closes, ", " or "; " (or ")" before a space) when no "/" follows later, or a final
        // ".". Where it ends can't be told for sure, so too much goes rather than too little.
        (#"%2F(?:Users|Volumes|home|private)%2F[^\s"'<>]*"#, "<path>", true),
        (#"(?:~/|/(?:Users|home|Volumes|Network)/|/private/(?:var|tmp)/|/var/folders/|/tmp/)(?:(?![,;)\]](?:\s|$)(?![^\n"”<>{}/]{0,256}/)|'(?![A-Za-z])|[.,;:](?:\n|$))[^\n"”<>{}]){0,2048}"#,
         "<path>", true),
        // Well-known secret shapes.
        (#"\b(?:sk-[A-Za-z0-9_-]{8,}|[sr]k_(?:live|test)_[A-Za-z0-9]{8,}|gh[pousr]_[A-Za-z0-9]{20,}|github_pat_[A-Za-z0-9_]{20,}|xox[abposr]-[A-Za-z0-9-]{8,}|AKIA[0-9A-Z]{16}|AIza[0-9A-Za-z_-]{35}|glpat-[0-9A-Za-z_-]{20,}|npm_[A-Za-z0-9]{36}|eyJ[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]{8,})"#,
         "<secret>", false),
        (#"\b[Bb]earer\s{1,4}[A-Za-z0-9._~+/=-]{8,}"#, "<secret>", false),
        (#"(?<=\b(?:password|passwd|pwd|token|secret|api_?key|access_token|auth)=)[^\s&"'<>,;]+"#, "<secret>", true),
        (#"\b[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\b"#, "<id>", true),
        // Long hex or base64 runs (hashes, keys, cookies). Swift's mangled names start with "$s" and are kept.
        (#"(?<![$\w])[0-9a-f]{32,}\b"#, "<secret>", true),
        (#"(?<![$\w/+-])(?!_+Z)(?=[A-Za-z0-9+/_-]{40,})(?=[A-Za-z0-9+/_=-]{0,512}[A-Z])(?=[A-Za-z0-9+/_=-]{0,512}[a-z])(?=[A-Za-z0-9+/_=-]{0,512}[0-9])[A-Za-z0-9+/_-]{40,}={0,2}"#,
         "<secret>", false),
        // Network names.
        (#"\b(?:\d{1,3}\.){3}\d{1,3}\b"#, "<ip>", false),
        (#"\b(?:[0-9a-f]{1,4}:){3,7}[0-9a-f]{1,4}\b"#, "<ip>", true),
        (#"\b[\w-]{1,63}\.(?:local|lan|home|internal)\b"#, "<host>", true),
        // Bare domain names ("www.mybank.com"): lower-case labels and a common top-level domain, so Swift names
        // ("Foo.bar", "com.apple.main-thread") stay.
        (#"\b(?:[a-z0-9-]{1,63}\.){1,10}(?:com|net|org|io|dev|app|co|edu|gov|me|ai|xyz|info|biz|us|uk|de|fr|ca|au|in|jp|cn|ru|br|nl|es|it|ch|se|no)\b(?![.\w-])"#,
         "<host>", false),
        // Phone numbers (a + and at least 9 digits, or the US shape).
        (#"\+\d[\d ()-]{8,24}\d"#, "<phone>", false),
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

    /// Cleaned and cut to `limit` characters (an ellipsis marks the cut). The text is cut to the limit and a margin first,
    /// so the rules never scan more than that. The margin goes again after cleaning: at its end may be half an address or key
    /// that no rule knows, and cleaning may have made the text in front of it much shorter.
    func scrub(_ text: String, limit: Int) -> String {
        let wasCut = text.count > limit + 256
        let clean = scrub(wasCut ? String(text.prefix(limit + 256)) : text)
        guard wasCut || clean.count > limit else { return clean }
        return String(clean.prefix(wasCut ? min(limit, max(0, clean.count - 256)) : limit)) + "…"
    }
}
