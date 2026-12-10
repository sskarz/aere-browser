//
//  WebAppManifest.swift
//  Aere Browser
//
//  (Apps 2026-12-10) Reading a site's web app manifest for "Add to Dock…" (Safari 17 web apps / Chrome "Install as
//  app"). Everything here is untrusted input and runs off the main actor: the manifest is parsed defensively (wrong
//  types are ignored, strings are cleaned and capped), and its addresses are checked the way the W3C manifest spec
//  says: `start_url` must be same-origin with the page, `scope` same-origin with `start_url` and containing it (else
//  the scope is `start_url`'s directory). Only http(s) addresses survive; `javascript:` / `data:` / `file:` never do.
//

import Foundation

/// What the page itself says (read once in the "aere" world): its manifest link, title, app-name metas, theme colour
/// and declared icons. All strings untrusted.
nonisolated struct WebAppPageHints: Sendable, Equatable {
    var documentURL: URL
    var manifestURL: URL?
    var title: String
    var applicationName: String?
    var themeColor: String?
    /// `<link rel=icon|apple-touch-icon>` candidates.
    var icons: [WebAppIconCandidate]

    /// Builds the hints from the page script's answer (a dictionary of strings / arrays); nil for anything else.
    static func parse(_ value: Any?, documentURL: URL) -> WebAppPageHints? {
        guard let dict = value as? [String: Any] else { return nil }
        func string(_ key: String, max: Int) -> String? {
            guard let raw = dict[key] as? String, !raw.isEmpty, raw.utf8.count <= max else { return nil }
            return raw
        }
        let manifest = string("manifest", max: 4096).flatMap { URL(string: $0, relativeTo: documentURL)?.absoluteURL }
            .flatMap { WebAppManifestParser.isWeb($0) ? $0 : nil }
        var icons: [WebAppIconCandidate] = []
        for entry in (dict["icons"] as? [Any] ?? []).prefix(16) {
            guard let icon = entry as? [String: Any], let href = icon["href"] as? String, href.utf8.count <= 4096,
                  let url = URL(string: href, relativeTo: documentURL)?.absoluteURL, WebAppManifestParser.isWeb(url) else { continue }
            let sizes = (icon["sizes"] as? String).map { WebAppManifestParser.parseSizes($0) } ?? []
            let type = (icon["type"] as? String)?.lowercased()
            let touch = icon["touch"] as? Bool ?? false
            icons.append(WebAppIconCandidate(url: url, sizes: sizes, type: type, purposeAny: true, isTouchIcon: touch))
        }
        return WebAppPageHints(documentURL: documentURL, manifestURL: manifest,
                               title: WebAppManifestParser.cleanName(string("title", max: 4096) ?? "") ?? "",
                               applicationName: string("appName", max: 1024).flatMap(WebAppManifestParser.cleanName),
                               themeColor: string("themeColor", max: 128).flatMap(WebAppManifestParser.parseColor),
                               icons: icons)
    }
}

/// One icon an app could use.
nonisolated struct WebAppIconCandidate: Sendable, Equatable {
    var url: URL
    /// Declared sizes in pixels (the larger side); empty = unknown, `Int.max` = "any".
    var sizes: [Int]
    var type: String?
    /// Purpose includes "any" (or none was given): usable as is, unlike a "monochrome"-only icon.
    var purposeAny: Bool
    var isTouchIcon: Bool = false

    var largestSize: Int { sizes.max() ?? 0 }

    /// SVG is never decoded (no SVG in ImageIO's allow-list, and a script-bearing format anyway).
    var isVector: Bool {
        if let type, type.contains("svg") { return true }
        return url.path.lowercased().hasSuffix(".svg") || url.path.lowercased().hasSuffix(".svgz")
    }
}

/// The parts of a manifest Aere uses, validated.
nonisolated struct WebAppManifest: Sendable, Equatable {
    var name: String?
    var startURL: URL
    var scope: URL
    var themeColor: String?
    var icons: [WebAppIconCandidate]
    /// What was ignored and why (for tests and the doc's real-site table): "start_url:cross-origin", …
    var notes: [String]
}

nonisolated enum WebAppManifestParser {
    /// Longest name kept (the same limit as Profile / Space names).
    static let maxNameLength = 60
    static let maxIcons = 32

    static func isWeb(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = url.host(percentEncoded: false), !host.isEmpty else { return false }
        return url.user == nil && url.password == nil
    }

    /// scheme://host:port with default ports dropped, lower-cased.
    static func origin(of url: URL) -> String? {
        guard isWeb(url), let scheme = url.scheme?.lowercased(), let host = url.host(percentEncoded: false)?.lowercased() else {
            return nil
        }
        let port = url.port.flatMap { ($0 == 80 && scheme == "http") || ($0 == 443 && scheme == "https") ? nil : $0 }
        return "\(scheme)://\(host)" + (port.map { ":\($0)" } ?? "")
    }

    static func sameOrigin(_ a: URL, _ b: URL) -> Bool {
        guard let left = origin(of: a), let right = origin(of: b) else { return false }
        return left == right
    }

    /// The directory of `url` (its path up to and including the last "/"), no query or fragment.
    static func directory(of url: URL) -> URL {
        var components = URLComponents(url: url, resolvingAgainstBaseURL: false) ?? URLComponents()
        let path = components.percentEncodedPath
        if let slash = path.lastIndex(of: "/") {
            components.percentEncodedPath = String(path[...slash])
        } else {
            components.percentEncodedPath = "/"
        }
        components.query = nil
        components.fragment = nil
        return components.url ?? url
    }

    /// `url` without its fragment (a scope or start address never needs one).
    static func withoutFragment(_ url: URL) -> URL {
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false), components.fragment != nil else { return url }
        components.fragment = nil
        return components.url ?? url
    }

    /// True when `url` is inside `scope`: same origin and its path starts with the scope's path (the manifest spec's
    /// "within scope"; a query or fragment in the scope is ignored).
    static func isWithin(_ url: URL, scope: URL) -> Bool {
        guard sameOrigin(url, scope) else { return false }
        let scopePath = URLComponents(url: scope, resolvingAgainstBaseURL: false)?.percentEncodedPath ?? "/"
        let path = URLComponents(url: url, resolvingAgainstBaseURL: false)?.percentEncodedPath ?? "/"
        let prefix = scopePath.isEmpty ? "/" : scopePath
        return (path.isEmpty ? "/" : path).hasPrefix(prefix)
    }

    /// A display name: cleaned like a Profile name (no control / direction characters), ≤ `maxNameLength` characters,
    /// nil when nothing is left.
    static func cleanName(_ raw: String) -> String? {
        let cleaned = Workspace.cleanedName(raw)
        guard !cleaned.isEmpty else { return nil }
        return cleaned.count > maxNameLength ? String(cleaned.prefix(maxNameLength)).trimmingCharacters(in: .whitespaces) : cleaned
    }

    /// A CSS colour Aere accepts for a title strip: `#rgb`, `#rgba`, `#rrggbb`, `#rrggbbaa` (alpha dropped) or
    /// `rgb()` / `rgba()` with numbers or percentages. Returns "#rrggbb", else nil (names, hsl(), var(), … are ignored).
    static func parseColor(_ raw: String) -> String? {
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard value.utf8.count <= 64 else { return nil }
        if value.hasPrefix("#") {
            let hex = Array(value.dropFirst())
            guard hex.allSatisfy({ $0.isHexDigit && $0.isASCII }) else { return nil }
            switch hex.count {
            case 3, 4: return "#" + hex.prefix(3).map { "\($0)\($0)" }.joined()
            case 6, 8: return "#" + String(hex.prefix(6))
            default: return nil
            }
        }
        for prefix in ["rgba(", "rgb("] where value.hasPrefix(prefix) && value.hasSuffix(")") {
            let inner = value.dropFirst(prefix.count).dropLast()
            let parts = inner.split(whereSeparator: { $0 == "," || $0 == " " || $0 == "/" }).map(String.init).filter { !$0.isEmpty }
            guard parts.count == 3 || parts.count == 4 else { return nil }
            var channels: [Int] = []
            for part in parts.prefix(3) {
                if part.hasSuffix("%"), let percent = Double(part.dropLast()), percent.isFinite {
                    channels.append(Int((min(max(percent, 0), 100) * 2.55).rounded()))
                } else if let number = Double(part), number.isFinite {
                    channels.append(Int(min(max(number, 0), 255).rounded()))
                } else {
                    return nil
                }
            }
            return String(format: "#%02x%02x%02x", channels[0], channels[1], channels[2])
        }
        return nil
    }

    /// "48x48 96x96", "any" → pixel sizes (larger side); junk entries are skipped.
    static func parseSizes(_ raw: String) -> [Int] {
        raw.lowercased().split(whereSeparator: \.isWhitespace).prefix(16).compactMap { token -> Int? in
            if token == "any" { return Int.max }
            let parts = token.split(separator: "x")
            guard parts.count == 2, let w = Int(parts[0]), let h = Int(parts[1]), w > 0, h > 0, w <= 100_000, h <= 100_000 else {
                return nil
            }
            return max(w, h)
        }
    }

    /// Parses `data` (the manifest at `manifestURL`, linked from `documentURL`). Nil when it isn't a JSON object.
    static func parse(_ data: Data, manifestURL: URL, documentURL: URL) -> WebAppManifest? {
        guard let object = try? JSONSerialization.jsonObject(with: data, options: []), let json = object as? [String: Any] else {
            return nil
        }
        var notes: [String] = []
        func resolved(_ key: String) -> URL? {
            guard let raw = json[key] else { return nil }
            guard let text = raw as? String, !text.isEmpty, text.utf8.count <= 4096 else {
                notes.append("\(key):invalid")
                return nil
            }
            guard let url = URL(string: text.trimmingCharacters(in: .whitespacesAndNewlines), relativeTo: manifestURL)?.absoluteURL else {
                notes.append("\(key):unparsable")
                return nil
            }
            guard isWeb(url) else {
                notes.append("\(key):not-web")
                return nil
            }
            return withoutFragment(url)
        }
        let document = withoutFragment(documentURL)
        var start = document
        if let declared = resolved("start_url") {
            if sameOrigin(declared, document) {
                start = declared
            } else {
                notes.append("start_url:cross-origin")
            }
        }
        var scope = directory(of: start)
        if let declared = resolved("scope") {
            if !sameOrigin(declared, start) {
                notes.append("scope:cross-origin")
            } else if !isWithin(start, scope: declared) {
                notes.append("scope:excludes-start")
            } else {
                var components = URLComponents(url: declared, resolvingAgainstBaseURL: false)
                components?.query = nil
                scope = components?.url ?? declared
            }
        }
        let name = (json["name"] as? String).flatMap(cleanName)
        let shortName = (json["short_name"] as? String).flatMap(cleanName)
        // A long full name gives way to the short one (it is a Dock label).
        let chosenName: String? = {
            if let name, let shortName, name.count > 30 { return shortName }
            return name ?? shortName
        }()
        let theme = (json["theme_color"] as? String).flatMap(parseColor)
        if json["theme_color"] != nil, theme == nil { notes.append("theme_color:ignored") }
        var icons: [WebAppIconCandidate] = []
        if let list = json["icons"] as? [Any] {
            for entry in list.prefix(maxIcons) {
                guard let icon = entry as? [String: Any], let src = icon["src"] as? String, !src.isEmpty, src.utf8.count <= 4096,
                      let url = URL(string: src.trimmingCharacters(in: .whitespacesAndNewlines), relativeTo: manifestURL)?.absoluteURL
                else { continue }
                guard isWeb(url) else {
                    notes.append("icon:not-web")
                    continue
                }
                let sizes = (icon["sizes"] as? String).map(parseSizes) ?? []
                let type = (icon["type"] as? String)?.lowercased()
                let purposes = ((icon["purpose"] as? String) ?? "any").lowercased().split(whereSeparator: \.isWhitespace).map(String.init)
                let purposeAny = purposes.isEmpty || purposes.contains("any")
                let candidate = WebAppIconCandidate(url: url, sizes: sizes, type: type, purposeAny: purposeAny)
                if candidate.isVector {
                    notes.append("icon:svg")
                    continue
                }
                icons.append(candidate)
            }
        }
        return WebAppManifest(name: chosenName, startURL: start, scope: scope, themeColor: theme, icons: icons, notes: notes)
    }

    /// The icons to try, best first: raster, "any" purpose before maskable-only, declared ≥ 128 px first (the size
    /// closest to 512 from above, then the largest below), unknown sizes last. At most `limit`.
    static func rankedIcons(_ candidates: [WebAppIconCandidate], limit: Int = 4) -> [WebAppIconCandidate] {
        let usable = candidates.filter { !$0.isVector }
        func score(_ icon: WebAppIconCandidate) -> (Int, Int, Int) {
            let size = icon.largestSize
            let purpose = icon.purposeAny ? 0 : 1
            if size == Int.max { return (purpose, 1, 0) }
            if size >= 512 { return (purpose, 0, size - 512) }
            if size >= 128 { return (purpose, 0, 10_000 + (512 - size)) }
            if size == 0 { return (purpose, 2, 0) }
            return (purpose, 3, 512 - size)
        }
        var seen = Set<String>()
        return usable.sorted { score($0) < score($1) }.filter { seen.insert($0.url.absoluteString).inserted }.prefix(limit).map { $0 }
    }

    /// The app made from the page alone (no manifest, or one that couldn't be read): the page address as the start,
    /// its directory as the scope.
    static func fallback(for hints: WebAppPageHints) -> WebAppManifest {
        let start = withoutFragment(hints.documentURL)
        return WebAppManifest(name: hints.applicationName ?? (hints.title.isEmpty ? nil : hints.title), startURL: start,
                              scope: directory(of: start), themeColor: hints.themeColor, icons: [], notes: ["no-manifest"])
    }
}
