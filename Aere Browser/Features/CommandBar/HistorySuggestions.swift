//
//  HistorySuggestions.swift
//  Aere Browser
//
//  (2026-12-12) How History rows are cleaned up before the Command Bar shows them, modelled on Firefox's address bar
//  (the one Zen ships; browser/components/urlbar/UrlbarMuxerStandard.sys.mjs and UrlbarProviderAutofill.sys.mjs):
//
//  • One row per page. URLs are compared without their scheme, a leading "www.", the fragment, a trailing "/" and an
//    empty "?" (Firefox's `stripPrefixAndTrim` dedupe), so http/https and www/non-www copies of a page are one row.
//  • One row per (site, title). Pages of one site that carry the same title ("Messenger", "Messenger", "Messenger" for
//    three conversations) can't be told apart in the list, so only the most-visited one is shown. Firefox does this
//    for pages that differ only by their #fragment; Aere extends it to any URL on the same site.
//  • Pages that only passed the user on are never offered: a "Redirecting…" / "Just a moment…" interstitial that a
//    script moved away from, and link wrappers such as facebook.com/l.php?u=…, google.com/url?q=… or t.co/…. Firefox
//    hides redirect sources from the address bar the same way (they stay in History).
//  • Top site: text that starts a site the user has visited ("mess", "messenger.com") makes that site the first row,
//    with its own address (https://www.messenger.com/), like Firefox's origin autofill.
//
//  Everything here is pure and runs on whatever hits the History query returned; nothing is written back.
//

import Foundation

nonisolated enum HistorySuggestions {
    /// How many History matches the Command Bar asks for: more than it shows, so duplicates and pass-through pages can
    /// be dropped and still leave a full list.
    static let fetchLimit = 24

    // MARK: Keys

    /// The page a URL stands for, for dedupe: no scheme, no "www.", no fragment, no trailing "/", no empty "?".
    /// (Review) Only the site is compared case-insensitively: a path or query can be case-sensitive (`?v=AbC`).
    static func pageKey(_ url: URL) -> String {
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false), components.host != nil else {
            return key(url)
        }
        components.fragment = nil
        if components.query?.isEmpty == true { components.query = nil }
        var path = components.percentEncodedPath
        while path.hasSuffix("/") { path.removeLast() }
        let query = components.percentEncodedQuery.map { "?" + $0 } ?? ""
        return site(of: url) + path + query
    }

    /// The site a URL belongs to: its host without a leading "www.", plus a port when one is given.
    static func site(of url: URL) -> String {
        var host = url.host()?.lowercased() ?? ""
        if host.hasPrefix("www.") { host.removeFirst(4) }
        if let port = url.port { host += ":\(port)" }
        return host
    }

    /// URLs compared without fragment / trailing slash.
    static func key(_ url: URL) -> String {
        var string = url.absoluteString
        if let hash = string.firstIndex(of: "#") { string = String(string[..<hash]) }
        if string.hasSuffix("/") { string.removeLast() }
        return string.lowercased()
    }

    // MARK: Pass-through pages

    /// Titles of pages that exist only to send the browser somewhere else (compared lowercased, without trailing dots,
    /// ellipses or spaces).
    static let passThroughTitles: Set<String> = [
        "redirecting", "redirect", "redirection", "loading", "please wait", "one moment", "one moment, please",
        "just a moment", "moved", "moved permanently", "moved temporarily", "object moved", "document moved", "found",
        "302 found", "301 moved permanently", "you are being redirected", "leaving facebook", "leaving instagram",
    ]

    /// Hosts that only wrap outgoing links.
    static let linkWrapperHosts: Set<String> = [
        "t.co", "l.facebook.com", "lm.facebook.com", "l.instagram.com", "l.messenger.com", "out.reddit.com",
        "href.li", "l.threads.net", "lnkd.in", "away.vk.com", "click.linksynergy.com",
    ]

    /// Paths that wrap an outgoing link on the sites that use them (`/l.php?u=`, `/url?q=`, `/redirect?q=`).
    static let linkWrapperPaths: Set<String> = ["/l.php", "/url", "/redirect", "/away", "/out", "/link", "/exit"]

    /// Query parameters that carry the address a page passes the user on to.
    static let forwardingParameters: Set<String> = [
        "u", "url", "q", "target", "dest", "destination", "redirect", "redirect_uri", "redirect_url", "redirecturl",
        "next", "continue", "to", "goto", "link", "out", "return", "returnto", "return_to", "ret",
    ]

    /// True for a page that only passed the user on, which the Command Bar never offers.
    static func isPassThrough(_ hit: HistoryHit) -> Bool {
        if passThroughTitles.contains(normalizedTitle(hit.title)) { return true }
        if normalizedTitle(hit.title).hasPrefix("redirecting to ") { return true }
        let url = hit.url
        guard let host = url.host()?.lowercased() else { return false }
        if linkWrapperHosts.contains(host) { return true }
        guard let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems, !items.isEmpty else {
            return false
        }
        let forwards = items.contains { item in
            guard forwardingParameters.contains(item.name.lowercased()),
                  let value = item.value?.lowercased() else { return false }
            return value.hasPrefix("http://") || value.hasPrefix("https://") || value.hasPrefix("//")
        }
        guard forwards else { return false }
        // A wrapper path (`/l.php?u=https://…`) or a page whose whole point is the address it carries.
        let path = url.path().lowercased()
        return linkWrapperPaths.contains(path) || linkWrapperPaths.contains(where: { path.hasSuffix($0) })
            || path.isEmpty || path == "/" || path.contains("login") || path.contains("signin") || path.contains("auth")
            || path.contains("redirect") || path.contains("checkpoint") || path.contains("oauth")
    }

    static func normalizedTitle(_ title: String) -> String {
        var text = title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        while let last = text.last, last == "." || last == "…" || last == " " || last == "!" { text.removeLast() }
        return text
    }

    // MARK: Cleaning

    /// `hits` (best first) with pass-through pages dropped and one row kept per page and per (site, title).
    static func clean(_ hits: [HistoryHit]) -> [HistoryHit] {
        var pages = Set<String>()
        var titled = Set<String>()
        var kept: [HistoryHit] = []
        for hit in hits where !isPassThrough(hit) {
            guard pages.insert(pageKey(hit.url)).inserted else { continue }
            let title = normalizedTitle(hit.title)
            if !title.isEmpty, !titled.insert(site(of: hit.url) + "\n" + title).inserted { continue }
            kept.append(hit)
        }
        return kept
    }

    // MARK: Top site

    struct TopSite: Equatable {
        /// The site's own front page, with the scheme and "www." the user actually visits it with.
        let url: URL
    }

    /// The visited site that `text` starts ("mess", "messenger.com", "https://www.mess"), or nil.
    ///
    /// Only a single word that could be the start of a host counts (no path, no spaces), only sites with a dot in their
    /// name (not `localhost` or an IP), and the site most visited by frecency wins. A site named exactly what was typed
    /// always wins. Once the text has a dot, it only completes the label being typed: `messenger.com` or `messenger.c`
    /// never offer a look-alike such as `messenger.com.evil.net` or `messenger.com-login.xyz`.
    static func topSite(for text: String, in hits: [HistoryHit]) -> TopSite? {
        var typed = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let typedHTTPS = typed.hasPrefix("https://")
        for prefix in ["https://", "http://"] where typed.hasPrefix(prefix) { typed.removeFirst(prefix.count) }
        if typed.hasPrefix("www.") { typed.removeFirst(4) }
        if typed.hasSuffix("/") { typed.removeLast() }
        guard typed.count >= 2, typed.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" || $0 == "." }),
              !typed.hasPrefix("."), !typed.hasPrefix("-") else { return nil }
        let typedHasDot = typed.contains(".")
        var best: (hit: HistoryHit, exact: Bool)?
        for hit in hits where !isPassThrough(hit) {
            guard ["http", "https"].contains(hit.url.scheme?.lowercased() ?? ""), hit.url.port == nil else { continue }
            let name = Self.site(of: hit.url)
            guard name.hasPrefix(typed), name.contains("."), !name.allSatisfy({ $0.isNumber || $0 == "." }) else { continue }
            let exact = name == typed
            // Text with a dot completes only the last label ("messenger.c" → "messenger.com"), never adds more labels.
            if typedHasDot, !exact, name.dropFirst(typed.count).contains(".") { continue }
            // (Review) A single word must start the site's registrable domain ("mess" → messenger.com), so "messenger"
            // never offers messenger.com-login.xyz or "paypal" paypal.com.secure-login.net (whose registrable domains are
            // com-login.xyz and secure-login.net). Subdomains (mail.google.com) are left to the History rows.
            if !typedHasDot {
                let labels = name.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
                let registrable = labels.suffix(URLDisplay.registrableLabelCount(labels)).joined(separator: ".")
                guard registrable == name, registrable.hasPrefix(typed) else { continue }
            }
            let better: Bool
            if let best {
                better = exact != best.exact ? exact : hit.frecency > best.hit.frecency
            } else {
                better = true
            }
            if better { best = (hit, exact) }
        }
        guard let best, var scheme = best.hit.url.scheme?.lowercased(), let host = best.hit.url.host()?.lowercased()
        else { return nil }
        if typedHTTPS { scheme = "https" }  // (Review) an explicitly typed https:// is kept
        guard let url = URL(string: "\(scheme)://\(host)/") else { return nil }
        return TopSite(url: url)
    }
}
