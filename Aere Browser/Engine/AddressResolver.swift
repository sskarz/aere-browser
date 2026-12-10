//
//  AddressResolver.swift
//  Aere Browser
//
//  Decides whether Command Bar input is an address or a search, and builds the URL for either.
//

import Foundation

nonisolated enum AddressResolver {
    static let defaultSearchTemplate = "https://www.google.com/search?q=%s"

    /// Schemes accepted without "//" (typed `mailto:me@x.com`, `about:blank`…).
    private static let opaqueSchemes: Set<String> = ["mailto", "tel", "sms", "facetime", "facetime-audio",
                                                     "about", "data", "maps", "x-apple.systempreferences"]

    /// The URL `input` points at, or nil if it should be searched.
    ///
    /// - `scheme://…` → as typed (`aere-invalid://x` too; the navigation layer explains it can't open it).
    /// - `localhost`, IPv4, `[::1]` (optionally with `:port` / path) → `http://`.
    /// - `host.tld[/…]` with an alphabetic TLD of 2+ letters → `https://` (remembered in `SchemelessAddresses`, so
    ///   the tab can fall back to http when https fails).
    /// - anything with spaces, single words, numbers like `3.14` → search.
    static func url(from input: String) -> URL? {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !text.contains(where: \.isWhitespace) else { return nil }
        // (M7) javascript: is never an address. Typed over the current page it would run as that page's origin
        // ("paste this into your address bar" self-XSS); like Safari's default, it is searched for instead.
        if text.lowercased().hasPrefix("javascript:") { return nil }

        if let range = text.range(of: "://"), isScheme(text[..<range.lowerBound]) {
            return URL(string: text)
        }
        if let colon = text.firstIndex(of: ":") {
            let scheme = text[..<colon].lowercased()
            if opaqueSchemes.contains(scheme), let url = URL(string: text) { return url }
        }

        let hostPart = hostPortion(of: text)
        let host = hostPart.host.lowercased()
        if host == "localhost" || isIPv4(host) || host.hasPrefix("[") {
            return URL(string: "http://\(text)")
        }
        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        guard labels.count >= 2, labels.allSatisfy({ !$0.isEmpty }),
              let tld = labels.last, tld.count >= 2, tld.allSatisfy(\.isLetter),
              host.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" || $0 == "." }) else {
            return nil
        }
        if let port = hostPart.port, Int(port) == nil { return nil }
        // (Privacy 2026-12-10) No scheme was typed: https first, and the tab may fall back to http if https fails
        // (`SchemelessAddresses`, `PrivacyNavigation.userDidLoad`).
        guard let url = URL(string: "https://\(text)") else { return nil }
        SchemelessAddresses.note(url)
        return url
    }

    static func searchURL(for query: String, template: String = defaultSearchTemplate) -> URL? {
        var allowed = CharacterSet.urlQueryAllowed
        allowed.remove(charactersIn: "&+=?#/")
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let encoded = trimmed.addingPercentEncoding(withAllowedCharacters: allowed)?
            .replacingOccurrences(of: "%20", with: "+") ?? trimmed
        return URL(string: template.replacingOccurrences(of: "%s", with: encoded))
    }

    private static func isScheme(_ candidate: Substring) -> Bool {
        guard let first = candidate.first, first.isLetter, first.isASCII else { return false }
        return candidate.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "+" || $0 == "-" || $0 == ".") }
    }

    private static func hostPortion(of text: String) -> (host: String, port: String?) {
        let authority = text.split(separator: "/", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? text
        let withoutQuery = authority.split(whereSeparator: { $0 == "?" || $0 == "#" }).first.map(String.init) ?? authority
        if withoutQuery.hasPrefix("[") {
            return (withoutQuery, nil)
        }
        let parts = withoutQuery.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
        return (String(parts[0]), parts.count > 1 ? String(parts[1]) : nil)
    }

    private static func isIPv4(_ host: String) -> Bool {
        let parts = host.split(separator: ".", omittingEmptySubsequences: false)
        return parts.count == 4 && parts.allSatisfy { part in
            guard let value = Int(part), part.count <= 3 else { return false }
            return (0...255).contains(value)
        }
    }
}
