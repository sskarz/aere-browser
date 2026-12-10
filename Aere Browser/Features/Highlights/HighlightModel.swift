//
//  HighlightModel.swift
//  Aere Browser
//
//  (Reading round 2026-12-10) Highlights as plain values: a stored highlight (`HighlightRecord`, one row of
//  `highlights`, schema v26), its four colours, the page key a highlight belongs to, and the limits every input is
//  checked against. Nothing here touches a view, the store or a web view.
//
//  Anchoring is a text-quote selector: the highlighted text plus up to 32 characters before and after it, all three
//  taken from the page's visible text with every run of white space folded to one space (the page script builds that
//  text the same way when it looks for the quote again). Nothing is stored about the DOM, so a highlight survives a
//  page whose markup changes but whose words don't, and a page whose words changed reports it as not found.
//

import AppKit
import Foundation

/// The four marker colours. The raw value is what is stored (`highlights.color`) and the id suffix
/// (`aere.menu.highlight.<raw>`, `aere.highlight.color.<raw>`).
nonisolated enum HighlightColor: String, CaseIterable, Sendable {
    case yellow, green, blue, pink

    var title: String {
        switch self {
        case .yellow: "Yellow"
        case .green: "Green"
        case .blue: "Blue"
        case .pink: "Pink"
        }
    }

    /// The page's marker: a translucent tint, so it reads on light and dark pages alike (the text keeps its colour).
    /// These strings are the only CSS the page gets from Aere; nothing in them comes from a page or a stored value.
    var css: String {
        switch self {
        case .yellow: "rgba(255, 208, 0, 0.42)"
        case .green: "rgba(64, 200, 96, 0.34)"
        case .blue: "rgba(70, 150, 255, 0.34)"
        case .pink: "rgba(255, 90, 170, 0.34)"
        }
    }

    /// The same marker for Aere's own cards (swatches, Library dots).
    @MainActor var swatch: AereTheme.Swatch {
        switch self {
        case .yellow: AereTheme.Swatch(light: 0xF5C400, dark: 0xD9AE00)
        case .green: AereTheme.Swatch(light: 0x3FAE5A, dark: 0x4CC46A)
        case .blue: AereTheme.Swatch(light: 0x3F86E0, dark: 0x5B9CF0)
        case .pink: AereTheme.Swatch(light: 0xE0559A, dark: 0xF06AAE)
        }
    }

    /// A stored or page-sent value; anything unknown is yellow.
    static func parse(_ text: String?) -> HighlightColor {
        text.flatMap(HighlightColor.init(rawValue:)) ?? .yellow
    }
}

/// One stored highlight.
nonisolated struct HighlightRecord: Sendable, Equatable, Identifiable {
    var id: UUID
    var profileID: UUID
    /// `HighlightPageKey.key(for:)` of the page.
    var pageKey: String
    /// The address it was made on (shown and opened; the key is what matches).
    var url: String
    var pageTitle: String
    /// The highlighted text (white space folded), at most `HighlightLimits.maxTextLength` characters.
    var text: String
    var prefix: String
    var suffix: String
    var color: HighlightColor
    var note: String
    var createdAt: Date

    /// What the page script gets for re-anchoring and drawing.
    var scriptValue: [String: Any] {
        ["id": id.uuidString, "text": text, "prefix": prefix, "suffix": suffix, "color": color.rawValue]
    }

    var pageURL: URL? { URL(string: url) }

    /// The site shown next to a quote ("en.wikipedia.org").
    var host: String { pageURL?.host() ?? "" }

    /// The quote on one line, for rows and titles.
    var oneLine: String {
        text.split(whereSeparator: \.isNewline).joined(separator: " ")
    }
}

/// The limits every highlight is checked against (on the page and again natively).
nonisolated enum HighlightLimits {
    /// Characters in one highlight; a longer selection is refused with a notice.
    static let maxTextLength = 5_000
    /// Highlights per page and profile; the 201st is refused with a notice.
    static let maxPerPage = 200
    /// Characters kept around the quote on each side (the page sends 32; up to 64 is accepted).
    static let contextLength = 32
    static let maxContextLength = 64
    static let maxNoteLength = 2_000
    static let maxTitleLength = 300
    /// Longer page addresses aren't highlighted (and never stored).
    static let maxURLLength = 4_096
}

/// The page a highlight belongs to: the address without what doesn't change the page.
nonisolated enum HighlightPageKey {
    /// http(s) only. Scheme and host lower-cased, the default port, credentials, the fragment and tracking parameters
    /// (`LinkCleaner`'s list) dropped, one trailing "/" ignored, an empty query dropped. Nil for any other address.
    static func key(for url: URL) -> String? {
        guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
              url.absoluteString.utf8.count <= HighlightLimits.maxURLLength else { return nil }
        let cleaned = LinkCleaner.clean(url) ?? url
        guard var components = URLComponents(url: cleaned, resolvingAgainstBaseURL: false),
              let host = components.percentEncodedHost?.lowercased(), !host.isEmpty else { return nil }
        components.scheme = scheme
        components.percentEncodedHost = host
        if (scheme == "http" && components.port == 80) || (scheme == "https" && components.port == 443) {
            components.port = nil
        }
        components.user = nil
        components.password = nil
        components.fragment = nil
        var path = components.percentEncodedPath
        if path.hasSuffix("/") { path.removeLast() }
        components.percentEncodedPath = path
        if components.percentEncodedQuery?.isEmpty == true { components.percentEncodedQuery = nil }
        return components.string
    }

    /// White space folded the way the page script folds it (every run of white space, no-break spaces included, is
    /// one space; ends trimmed).
    static func folded(_ text: String) -> String {
        text.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    }
}

/// Where a highlight is on the page it is shown on now.
nonisolated enum HighlightPlacement: String, Sendable {
    /// Found again and drawn.
    case found
    /// The page doesn't hold this text (any more): listed as "Not found on this page", never guessed.
    case missing
    /// Not reported yet (the page is still loading).
    case pending
}
