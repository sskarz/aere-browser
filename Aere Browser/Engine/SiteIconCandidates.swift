//
//  SiteIconCandidates.swift
//  Aere Browser
//
//  (M9) Which of the icons a page declares is tried first. `FaviconStore` on the Mac and `PhoneIcons` on the iPhone ask.
//  The iPhone app uses this file too (docs/features/iphone-browser.md): only Foundation in here.
//

import Foundation

/// One `<link>` the page declared (untrusted text, already bounded by whoever read the page).
nonisolated struct DeclaredIcon: Sendable, Equatable {
    let href: String
    let rel: String
    let sizes: String
    let type: String

    /// Nothing here draws one.
    var isSVG: Bool { type.lowercased().contains("svg") || URL(string: href)?.path.lowercased().hasSuffix(".svg") == true }

    /// The largest it says it has, in pixels. When it says nothing, what is usual for its kind.
    var side: Int {
        let said = sizes.lowercased().split(separator: " ").compactMap { token -> Int? in
            let parts = token.split(separator: "x")
            guard parts.count == 2, let w = Int(parts[0]), let h = Int(parts[1]) else { return nil }
            return max(w, h)
        }.max() ?? 0
        return said == 0 ? (rel.lowercased().contains("apple-touch-icon") ? 180 : 32) : said
    }
}

nonisolated enum SiteIconCandidates {
    /// Candidates tried per origin (declared ones, best first), plus `/favicon.ico`.
    static let maxCandidates = 6

    /// Declared icons, best first (the smallest that is at least 64 px, then larger, then smaller ones), then
    /// `/favicon.ico`. Non-http(s) and SVG candidates are skipped (and reported).
    static func ordered(_ declared: [DeclaredIcon], origin: String) -> (urls: [URL], skipped: [String]) {
        var skipped: [String] = []
        var scored: [(url: URL, score: Int, order: Int)] = []
        for (order, icon) in declared.enumerated() {
            guard let url = URL(string: icon.href), let scheme = url.scheme?.lowercased() else { continue }
            guard scheme == "http" || scheme == "https", url.host() != nil else {
                skipped.append("refused:\(String(icon.href.prefix(80)))")
                continue
            }
            if icon.isSVG {
                skipped.append("svg:\(url.absoluteString)")
                continue
            }
            let size = icon.side
            // Closest to 64 px from above wins; then bigger ones; small ones last.
            let score = size >= 64 ? 100_000 - (size - 64) : size
            scored.append((url, score, order))
        }
        var urls: [URL] = []
        for entry in scored.sorted(by: { ($0.score, -$0.order) > ($1.score, -$1.order) })
        where !urls.contains(entry.url) {
            urls.append(entry.url)
            if urls.count == maxCandidates { break }
        }
        if let fallback = URL(string: origin + "/favicon.ico"), !urls.contains(fallback) { urls.append(fallback) }
        return (urls, skipped)
    }
}
