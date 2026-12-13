//
//  AddressResolver.swift
//  Aere Browser
//
//  Decides whether Command Bar input is an address or a search, and builds the URL for either.
//

import Foundation
import PublicSuffixList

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
    /// - (2026-12-13) A bare `name.word` (no path, port, query or `www.`) whose last word is not a real top-level domain
    ///   (`node.js`, `notes.txt`), or is one that is mostly a file name (`readme.md`, `setup.py`), → search;
    ///   `searchFirstAddress(from:)` gives the address for the "Open" row under the search.
    /// - anything with spaces, single words, numbers like `3.14` → search.
    static func url(from input: String) -> URL? {
        switch read(input) {
        case .address(let url, let schemeless):
            if schemeless { SchemelessAddresses.note(url) }
            return url
        case .searchFirst, .search: return nil
        }
    }

    /// (2026-12-13) The address a bare `name.word` would be when it is searched first (`readme.md`, `node.js`,
    /// `wiki.example-intranet`): the Command Bar offers it one row under the search. Nil for everything else.
    /// `remember: false` only asks (no `SchemelessAddresses` entry), for checks that never open it.
    static func searchFirstAddress(from input: String, remember: Bool = true) -> URL? {
        guard case .searchFirst(let url) = read(input) else { return nil }
        if remember { SchemelessAddresses.note(url) }
        return url
    }

    /// Words that are top-level domains but far more often a file's type when typed on their own: `readme.md`
    /// (Moldova), `setup.py` (Paraguay), `main.rs` (Serbia), `build.sh` (Saint Helena), `photos.zip`, `clip.mov`,
    /// `Main.java`. Deliberately short: TLDs with many everyday sites (`.pl`, `.ai`, `.so`, `.cc`, `.io`, `.app`,
    /// `.dev`) are not here, so `allegro.pl`, `x.ai` and `notion.so` keep opening.
    static let fileLikeTLDs: Set<String> = ["md", "py", "rs", "sh", "zip", "mov", "java"]

    /// Names that only mean something on a local network or in tests. They are not on the public suffix list but stay
    /// addresses (`printer.local`, `wiki.corp`, `app.localhost`, `site.test`).
    static let localNetworkTLDs: Set<String> = ["localhost", "test", "local", "lan", "internal", "intranet", "corp",
                                                "home", "private", "example", "invalid"]

    /// True when `label` is a real top-level domain: on the public suffix list's ICANN section (directly, or by a
    /// wildcard rule such as `*.mm`), a local-network name, or non-ASCII (an IDN TLD is left as before).
    static func isRealTopLevelDomain(_ label: String) -> Bool {
        let tld = label.lowercased()
        guard !tld.isEmpty else { return false }
        if !tld.allSatisfy(\.isASCII) || localNetworkTLDs.contains(tld) { return true }
        if PublicSuffixList.parsePublicSuffix(tld)?.icann == true { return true }
        return PublicSuffixList.parsePublicSuffix("x." + tld)?.icann == true
    }

    private enum Reading {
        /// `schemeless`: built from text typed without a scheme (https first, may fall back to http).
        case address(URL, schemeless: Bool = false)
        /// Searched, with this address one row below.
        case searchFirst(URL)
        case search
    }

    private static func read(_ input: String) -> Reading {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !text.contains(where: \.isWhitespace) else { return .search }
        // (M7) javascript: is never an address. Typed over the current page it would run as that page's origin
        // ("paste this into your address bar" self-XSS); like Safari's default, it is searched for instead.
        if text.lowercased().hasPrefix("javascript:") { return .search }

        if let range = text.range(of: "://"), isScheme(text[..<range.lowerBound]) {
            return URL(string: text).map { .address($0) } ?? .search
        }
        if let colon = text.firstIndex(of: ":") {
            let scheme = text[..<colon].lowercased()
            if opaqueSchemes.contains(scheme), let url = URL(string: text) { return .address(url) }
        }

        let hostPart = hostPortion(of: text)
        let host = hostPart.host.lowercased()
        if host == "localhost" || isIPv4(host) || host.hasPrefix("[") {
            return URL(string: "http://\(text)").map { .address($0) } ?? .search
        }
        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        guard labels.count >= 2, labels.allSatisfy({ !$0.isEmpty }),
              let tld = labels.last, tld.count >= 2, tld.first?.isLetter == true,
              tld.allSatisfy({ $0.isLetter || $0.isNumber }),
              host.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" || $0 == "." }) else {
            return .search
        }
        // (Decisions 2026-12-13) A last word with digits (`grafana.k8s`) is never a public top-level domain: typed bare it
        // is searched with an "Open" row under it, like `jira.acme`; with anything more it stays a search, as before.
        let tldHasDigits = !tld.allSatisfy(\.isLetter)
        if let port = hostPart.port, Int(port) == nil { return .search }
        // (Privacy 2026-12-10) No scheme was typed: https first, and the tab may fall back to http if https fails
        // (`SchemelessAddresses`, `PrivacyNavigation.userDidLoad`).
        guard let url = URL(string: "https://\(text)") else { return .search }
        // (2026-12-13) Only the bare name is read as maybe-a-word: a path, port, query, fragment or `www.` says "address".
        let bare = !text.contains(where: { "/:?#".contains($0) }) && !host.hasPrefix("www.")
        if tldHasDigits {
            return bare ? .searchFirst(URL(string: "https://\(host)") ?? url) : .search
        }
        if bare, !isRealTopLevelDomain(String(tld)) || fileLikeTLDs.contains(String(tld)) {
            // Bare, so the text is the host: shown and opened lower-case ("README.MD" → https://readme.md).
            return .searchFirst(URL(string: "https://\(host)") ?? url)
        }
        return .address(url, schemeless: true)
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
