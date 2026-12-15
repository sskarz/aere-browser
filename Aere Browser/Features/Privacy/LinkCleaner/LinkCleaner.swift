//
//  LinkCleaner.swift
//  Aere Browser
//
//  (Privacy round 2026-12-10) Tracking-parameter stripping, like Safari's Link Tracking Protection and Firefox's
//  query stripping: a curated list of query parameters that only identify a click or a person (utm_*, fbclid,
//  gclid, msclkid, …) is removed from main-frame navigations and from Copy URL.
//
//  • Pure and `nonisolated`: `clean(_:)` returns the cleaned URL, or nil when nothing was removed.
//  • Only the query changes: the fragment, the order of the kept parameters and their exact encoding stay as they
//    were (the URL string is edited, never rebuilt through URLComponents, which can re-encode).
//  • Idempotent: cleaning a cleaned URL removes nothing (no rewrite can repeat on itself).
//  • Per-site rules only where they are known to be safe (e.g. Amazon's affiliate / ref parameters on product pages,
//    never `psc` / `th` which choose the variant; YouTube's `si`, never `t`, the timestamp).
//  • Where it runs and the switches (global `aere.privacy.linkCleaning`, per site `.linkCleaning` keyed on the
//    destination) are decided by `PrivacyNavigation` / `URLCopier`, not here.
//

import Foundation

nonisolated enum LinkCleaner {
    /// Parameters removed on every site (compared case-insensitively). Each one only carries a click, campaign or
    /// person id for a tracker; none changes what the page shows.
    static let globalParameters: Set<String> = [
        // Google Ads / Analytics
        "gclid", "gclsrc", "dclid", "gbraid", "wbraid", "_gl", "srsltid",
        // Meta / Instagram
        "fbclid", "igshid", "igsh",
        // Microsoft, Yandex, Twitter / X, TikTok, LinkedIn, Pinterest ads
        "msclkid", "yclid", "ysclid", "twclid", "ttclid", "li_fat_id", "epik",
        // Mailchimp, HubSpot, Marketo, Omeda, Vero, Rakuten, Wicked Reports, Openstat
        "mc_eid", "_hsenc", "_hsmi", "__hssc", "__hstc", "__hsfp", "hsctatracking", "mkt_tok",
        "oly_anon_id", "oly_enc_id", "vero_id", "vero_conv", "rb_clickid", "wickedid", "_openstat",
    ]

    /// Every parameter starting with one of these (compared case-insensitively) is removed.
    static let globalPrefixes: [String] = ["utm_"]

    /// A rule that applies only on some sites (the host or a subdomain of it) and, optionally, some paths.
    struct SiteRule: Sendable {
        /// Registrable names this rule covers, e.g. "youtube.com". `matchesAnyAmazonStore` matches any `amazon.<tld>` store.
        var hosts: [String]
        var matchesAnyAmazonStore = false
        /// Only on paths containing one of these (empty = every path).
        var pathMarkers: [String] = []
        var parameters: Set<String>
        var prefixes: [String] = []

        func applies(host: String, path: String) -> Bool {
            let hostMatches = hosts.contains { host == $0 || host.hasSuffix("." + $0) }
                || (matchesAnyAmazonStore && LinkCleaner.isAmazonStore(host))
            guard hostMatches else { return false }
            return pathMarkers.isEmpty || pathMarkers.contains { path.contains($0) }
        }
    }

    static let siteRules: [SiteRule] = [
        // Amazon product pages: affiliate tag, click refs, search position. Never `psc` / `th` (variant choice).
        SiteRule(hosts: [], matchesAnyAmazonStore: true, pathMarkers: ["/dp/", "/gp/product/", "/gp/aw/d/"],
                 parameters: ["tag", "ref", "ref_", "_encoding", "qid", "sr", "linkcode", "linkid", "ascsubtag",
                              "content-id", "crid", "sprefix", "dib", "dib_tag", "keywords", "smid", "spia"],
                 prefixes: ["pd_rd_", "pf_rd_"]),
        // YouTube / Spotify share ids (never YouTube's `t`, the start time).
        SiteRule(hosts: ["youtube.com", "youtu.be"], parameters: ["si"]),
        SiteRule(hosts: ["open.spotify.com"], parameters: ["si"]),
        // Twitter / X share source and token.
        SiteRule(hosts: ["x.com", "twitter.com"], parameters: ["s", "t"]),
        // LinkedIn click tracking.
        SiteRule(hosts: ["linkedin.com"], parameters: ["trk", "trkemail", "trackingid", "lipi", "midtoken", "midsig"]),
        // TikTok share tracking.
        SiteRule(hosts: ["tiktok.com"], parameters: ["_r", "_t", "is_from_webapp", "sender_device"]),
    ]

    /// `amazon.com`, `www.amazon.co.uk`, `smile.amazon.de`…: a label "amazon" followed only by a public suffix of
    /// one or two short labels.
    static func isAmazonStore(_ host: String) -> Bool {
        let labels = host.split(separator: ".")
        guard let index = labels.lastIndex(of: "amazon") else { return false }
        let suffix = labels[(index + 1)...]
        return (1...2).contains(suffix.count) && suffix.allSatisfy { $0.count <= 3 && $0.allSatisfy(\.isLetter) }
    }

    /// The URL without tracking parameters, or nil when it has none (or isn't http/https).
    static func clean(_ url: URL) -> URL? {
        guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else { return nil }
        let text = url.absoluteString
        let fragmentStart = text.firstIndex(of: "#") ?? text.endIndex
        guard let questionMark = text[..<fragmentStart].firstIndex(of: "?") else { return nil }
        let query = text[text.index(after: questionMark)..<fragmentStart]
        guard !query.isEmpty else { return nil }

        let host = url.host()?.lowercased() ?? ""
        let rules = siteRules.filter { $0.applies(host: host, path: url.path(percentEncoded: true)) }
        let segments = query.split(separator: "&", omittingEmptySubsequences: false)
        let kept = segments.filter { segment in
            guard !segment.isEmpty else { return true }
            let rawName = segment.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false).first ?? ""
            let name = (String(rawName).removingPercentEncoding ?? String(rawName)).lowercased()
            return !isTracking(name, rules: rules)
        }
        guard kept.count != segments.count else { return nil }

        let keptQuery = kept.joined(separator: "&")
        // Nothing left but empty segments: drop the "?" as well.
        let rebuilt = String(text[..<questionMark])
            + (kept.allSatisfy(\.isEmpty) ? "" : "?" + keptQuery)
            + String(text[fragmentStart...])
        return URL(string: rebuilt)
    }

    /// Whether `name` (lower-cased, decoded) is removed under the global list or one of `rules`.
    static func isTracking(_ name: String, rules: [SiteRule] = []) -> Bool {
        if globalParameters.contains(name) || globalPrefixes.contains(where: { name.hasPrefix($0) }) { return true }
        return rules.contains { rule in
            rule.parameters.contains(name) || rule.prefixes.contains(where: { name.hasPrefix($0) })
        }
    }
}
