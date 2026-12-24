//
//  PinnedAddress.swift
//  Aere Browser
//
//  When a pinned tab is at home (`PinnedHome.swift` has the rules and draws the way back).
//  The iPhone app uses this file too (docs/features/iphone-browser.md): only Foundation in here.
//

import Foundation

nonisolated enum PinnedHome {
    /// The comparable form of `url`, or nil when it isn't an http/https/file URL.
    static func normalized(_ url: URL) -> String? {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let scheme = components.scheme?.lowercased(), ["http", "https", "file"].contains(scheme) else { return nil }
        let host = (components.encodedHost ?? "").lowercased()
        var port = components.port
        if (scheme == "http" && port == 80) || (scheme == "https" && port == 443) { port = nil }
        var path = components.percentEncodedPath
        if path.isEmpty { path = "/" }
        if path.count > 1, path.hasSuffix("/") { path.removeLast() }
        let query = components.percentEncodedQuery.flatMap { $0.isEmpty ? nil : "?" + $0 } ?? ""
        return "\(scheme)://\(host)\(port.map { ":\($0)" } ?? "")\(path)\(query)"
    }

    /// True when a tab whose home is `home` shows `current` (first requested as `initial`) and that isn't home.
    static func isAway(current: URL?, initial: URL?, home: URL?) -> Bool {
        guard let home, let homeKey = normalized(home), let current else { return false }
        guard let currentKey = normalized(current) else {
            // (M13a QA, #198) A page that isn't a web page (data:, blob:) is somewhere else too; only about: (a tab
            // before its first page, or between pages) isn't.
            guard let scheme = current.scheme?.lowercased(), !scheme.isEmpty else { return false }
            return scheme != "about"
        }
        if currentKey == homeKey { return false }
        if let initial, normalized(initial) == homeKey { return false }
        return true
    }

    /// The same with the fragment: what makes two pinned rows the same page (an import, joining a sync).
    static func key(_ url: URL) -> String {
        guard let base = normalized(url) else { return url.absoluteString }
        guard let fragment = URLComponents(url: url, resolvingAgainstBaseURL: false)?.percentEncodedFragment,
              !fragment.isEmpty else { return base }
        return base + "#" + fragment
    }
}
