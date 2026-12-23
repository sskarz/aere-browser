//
//  PageDisplay.swift
//  Aere Browser
//
//  How an address and what a page says about itself are shown.
//  The iPhone app uses this file too (docs/features/iphone-browser.md): only Foundation in here.
//

import Foundation

/// How URLs and page-supplied text are shown in the chrome (M7 hardening).
nonisolated enum URLDisplay {
    /// The longest excerpt of a host-less URL (data:, blob:, javascript:) the chrome shows.
    static let excerptLength = 64

    /// The host as the pill shows it: `URLComponents.encodedHost` (IDNA/punycode, never the decoded Unicode
    /// form `URL.host()` can return), without "www.". Host-less URLs give a short excerpt.
    static func host(of url: URL?) -> String {
        guard let url else { return "" }
        if let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
           let host = components.encodedHost, !host.isEmpty {
            let lower = asciiHost(host.lowercased())
            return lower.hasPrefix("www.") ? String(lower.dropFirst(4)) : lower
        }
        let text = url.absoluteString
        return text.count > excerptLength ? String(text.prefix(excerptLength)) + "…" : text
    }

    /// A name with letters outside ASCII, also when they are percent-encoded (as `URL.host()` gives them), in punycode:
    /// "b%C3%BCcher.de" → "xn--bcher-kva.de". Anything else, and what would no longer be one name once decoded, stays as it is.
    static func asciiHost(_ host: String) -> String {
        guard !host.contains(":"), !host.allSatisfy(\.isASCII) || host.contains("%"),
              let decoded = host.removingPercentEncoding,
              decoded.allSatisfy({ !$0.isASCII || $0.isLetter || $0.isNumber || "-._".contains($0) }) else { return host }
        return URL(string: "https://" + decoded)?.host(percentEncoded: false)?.lowercased() ?? host
    }

    /// (M10) `host` shortened to fit (`fits` measures a candidate): whole labels are dropped from the front
    /// ("developer.mozilla.org" → "…mozilla.org"), never from the end, because the registrable domain is the part
    /// that says whose site it is. Character truncation in the middle ("de….org") hid exactly that. IP addresses
    /// and two-label hosts are returned whole (the label then truncates at its head, keeping the end visible).
    static func shortened(host: String, fits: (String) -> Bool) -> String {
        guard !host.isEmpty, !fits(host) else { return host }
        let labels = host.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
        let keep = registrableLabelCount(labels)
        guard labels.count > keep, !host.hasPrefix("["), !labels.allSatisfy({ $0.allSatisfy(\.isNumber) }) else {
            return host
        }
        var candidate = host
        for start in 1...(labels.count - keep) {
            candidate = "…" + labels[start...].joined(separator: ".")
            if fits(candidate) { return candidate }
        }
        return candidate
    }

    /// Labels that make up the registrable domain: two ("mozilla.org"), or three under a common two-letter
    /// country second level ("bbc.co.uk"). A heuristic, not the Public Suffix List: it only decides how far the
    /// pill may shorten a host, never what is trusted.
    static func registrableLabelCount(_ labels: [String]) -> Int {
        guard labels.count >= 3, let tld = labels.last, tld.count == 2 else { return 2 }
        let second = labels[labels.count - 2]
        return ["co", "com", "org", "net", "ac", "gov", "edu", "or", "ne", "go", "gv", "nhs", "ltd", "plc", "sch"]
            .contains(second) ? 3 : 2
    }

    /// `url` without its `user:password@` part (tooltips and accessibility values show the rest).
    static func withoutCredentials(_ url: URL) -> URL {
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              components.user != nil || components.password != nil else { return url }
        components.user = nil
        components.password = nil
        return components.url ?? url
    }
}

/// Page titles are written by the page. Before they reach the sidebar, window title, history and the
/// database they are made single-line and bounded (M7 hardening).
nonisolated enum PageText {
    /// Longest title kept (characters). A 100 KB `<title>` otherwise lands in every sidebar row layout, the
    /// window title and the history FTS index.
    static let maxTitleLength = 300
    /// Longest JavaScript dialog message shown in a prompt card.
    static let maxDialogMessageLength = 2_000

    /// Bidirectional overrides and isolates (U+202A–U+202E, U+2066–U+2069) and marks: they can reorder what a
    /// title looks like ("gpj.exe" shown as "exe.jpg").
    private static let bidiControls: Set<UInt32> = [0x200E, 0x200F, 0x202A, 0x202B, 0x202C, 0x202D, 0x202E,
                                                     0x2066, 0x2067, 0x2068, 0x2069, 0x061C]

    /// One line: control characters, line/paragraph separators and runs of whitespace become one space;
    /// bidi controls are dropped; the result is trimmed and cut to `limit` characters.
    static func singleLine(_ text: String, limit: Int = maxTitleLength) -> String {
        // Counted by hand: UnicodeScalarView.count walks the whole view, which made this quadratic (lesson #64).
        var scalars = String.UnicodeScalarView()
        var kept = 0
        var lastWasSpace = true
        for scalar in text.unicodeScalars {
            if bidiControls.contains(scalar.value) { continue }
            let category = scalar.properties.generalCategory
            let isSpace = scalar.properties.isWhitespace || category == .control || category == .lineSeparator
                || category == .paragraphSeparator
            if isSpace {
                if !lastWasSpace {
                    scalars.append(" ")
                    kept += 1
                }
                lastWasSpace = true
            } else {
                scalars.append(scalar)
                kept += 1
                lastWasSpace = false
            }
            if kept > limit * 4 { break }
        }
        var result = String(scalars).trimmingCharacters(in: .whitespaces)
        if result.count > limit { result = String(result.prefix(limit - 1)) + "…" }
        return result
    }

    /// A dialog message: newlines are kept (alerts use them), other controls and bidi overrides are dropped,
    /// and it is cut to `maxDialogMessageLength`.
    static func dialogMessage(_ text: String) -> String {
        var scalars = String.UnicodeScalarView()
        var kept = 0
        for scalar in text.unicodeScalars {
            if bidiControls.contains(scalar.value) { continue }
            if scalar.properties.generalCategory == .control, scalar != "\n", scalar != "\t" { continue }
            scalars.append(scalar)
            kept += 1
            if kept > maxDialogMessageLength * 4 { break }
        }
        let result = String(scalars)
        return result.count > maxDialogMessageLength ? String(result.prefix(maxDialogMessageLength)) + "…" : result
    }
}
