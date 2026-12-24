//
//  FeedParser.swift
//  Aere Browser
//
//  (M14 Live Folders) RSS 2.0 / Atom parsing, off the main actor. A feed is untrusted input: the parser never
//  loads a DTD or an external entity, refuses any entity declaration (so no entity can expand), caps the element
//  depth, the number of items parsed and the text read, and every field that reaches the sidebar is sanitized.
//  The iPhone app uses this file too (docs/features/iphone-browser.md): nothing of the Mac app that isn't linked there too.
//

import Foundation
#if canImport(FoundationXML)
import FoundationXML  // (the iPhone app's package is tested on Linux too)
#endif

/// The numbers every feed is held to (tests read them; nothing else changes them).
nonisolated enum LiveFeedLimits {
    /// A response is cut off past this many bytes.
    static let maxBytes = 5 * 1_048_576
    /// Seconds a fetch may take (also the idle timeout).
    static let defaultTimeout: TimeInterval = 20
    /// Items kept per folder (the newest).
    static let maxItemsKept = 25
    /// Items read from one feed before the parser stops.
    static let maxItemsParsed = 500
    /// Element nesting deeper than this is refused.
    static let maxDepth = 64
    /// Characters of text (all fields together) read before the parser gives up.
    static let maxTextCharacters = 4 * 1_048_576
    static let maxTitleCharacters = 200
    static let maxLinkCharacters = 2048
    static let maxGUIDCharacters = 500
    /// A redirect chain is cut after this many hops.
    static let maxRedirects = 5
}

nonisolated struct ParsedFeedItem: Sendable, Equatable {
    var guid: String
    var title: String
    var url: URL
    var published: Date?
}

nonisolated struct ParsedFeed: Sendable, Equatable {
    /// Newest first, at most `LiveFeedLimits.maxItemsKept`.
    var items: [ParsedFeedItem]
    /// The feed's own title (sanitized), for naming a new folder.
    var title: String?
    /// Items skipped because their link was missing or not http(s).
    var skipped: Int
    /// (Polish 2026-12-13) The feed was larger than `LiveFeedLimits.maxBytes`: only its first part was read.
    var truncated = false
}

nonisolated enum FeedParseError: Error, Equatable, Sendable {
    case notAFeed
    case malformed
    case forbidden(String)
    case tooDeep
    case tooMuchText

    var message: String {
        switch self {
        case .notAFeed: "This address isn't an RSS or Atom feed."
        case .malformed: "The feed is damaged and couldn't be read."
        case .forbidden(let what): "The feed uses \(what), which Aere refuses."
        case .tooDeep: "The feed is nested too deeply."
        case .tooMuchText: "The feed holds too much text."
        }
    }
}

nonisolated enum LiveFeedText {
    /// One line of plain text: tags stripped, entities decoded (the common ones), control, format and bidi
    /// characters dropped, whitespace collapsed, at most `limit` characters.
    static func oneLine(_ raw: String, limit: Int) -> String {
        var text = String(raw.prefix(limit * 8 + 64))
        if text.contains("<") { text = stripTags(text) }
        if text.contains("&") { text = decodeEntities(text) }
        var out = String.UnicodeScalarView()
        var lastWasSpace = true
        for scalar in text.unicodeScalars {
            let property = scalar.properties.generalCategory
            let isSpace = scalar.properties.isWhitespace || property == .lineSeparator || property == .paragraphSeparator
                || scalar == "\u{0A}" || scalar == "\u{0D}" || scalar == "\u{09}"
            if isSpace {
                if !lastWasSpace { out.append(" ") }
                lastWasSpace = true
                continue
            }
            // Cc (controls), Cf (format: bidi marks and embeddings, zero width), Cs, Co, Cn.
            switch property {
            case .control, .format, .surrogate, .privateUse, .unassigned: continue
            default: break
            }
            out.append(scalar)
            lastWasSpace = false
        }
        var line = String(out).trimmingCharacters(in: .whitespaces)
        if line.count > limit { line = String(line.prefix(limit - 1)) + "…" }
        return line
    }

    private static func stripTags(_ text: String) -> String {
        var result = ""
        var depth = 0
        for character in text {
            if character == "<" { depth += 1; result.append(" ") }
            else if character == ">" && depth > 0 { depth -= 1 }
            else if depth == 0 { result.append(character) }
        }
        return result
    }

    private static let namedEntities: [String: String] = [
        "amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "nbsp": " ", "ndash": "–", "mdash": "—",
        "hellip": "…", "rsquo": "’", "lsquo": "‘", "rdquo": "”", "ldquo": "“",
    ]

    private static func decodeEntities(_ text: String) -> String {
        var result = ""
        var index = text.startIndex
        while index < text.endIndex {
            let character = text[index]
            if character == "&", let end = text[index...].prefix(12).firstIndex(of: ";") {
                let name = String(text[text.index(after: index)..<end])
                var replacement: String?
                if name.hasPrefix("#") {
                    let digits = name.dropFirst()
                    let value = digits.hasPrefix("x") || digits.hasPrefix("X")
                        ? UInt32(digits.dropFirst(), radix: 16) : UInt32(digits, radix: 10)
                    replacement = value.flatMap(Unicode.Scalar.init).map { String($0) }
                } else {
                    replacement = namedEntities[name]
                }
                if let replacement {
                    result += replacement
                    index = text.index(after: end)
                    continue
                }
            }
            result.append(character)
            index = text.index(after: index)
        }
        return result
    }

    /// An http(s) link, resolved against `base`, without credentials or a fragment; nil for anything else.
    static func link(_ raw: String, relativeTo base: URL?) -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= LiveFeedLimits.maxLinkCharacters,
              !trimmed.unicodeScalars.contains(where: { $0.properties.generalCategory == .control }) else { return nil }
        guard let url = URL(string: trimmed, relativeTo: base)?.absoluteURL,
              let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = url.host(), !host.isEmpty,
              var components = URLComponents(url: url, resolvingAgainstBaseURL: true) else { return nil }
        components.user = nil
        components.password = nil
        components.fragment = nil
        return components.url
    }
}

nonisolated enum FeedParser {
    /// Parses RSS 2.0 or Atom. `base` resolves relative links (the address the feed was served from).
    /// `truncated`: `data` is the first part of a larger feed, cut after a whole item (`FeedCut`), so the document
    /// ends early; the items read up to there are the answer.
    static func parse(_ data: Data, base: URL?, truncated: Bool = false) -> Result<ParsedFeed, FeedParseError> {
        // A fast refusal of any entity declaration (also what `FeedHandler` enforces for encodings this misses).
        let marker = "<!ENTITY"
        if data.range(of: Data(marker.utf8)) != nil
            || data.range(of: Data(marker.utf16.flatMap { [UInt8($0 & 0xFF), UInt8($0 >> 8)] })) != nil
            || data.range(of: Data(marker.utf16.flatMap { [UInt8($0 >> 8), UInt8($0 & 0xFF)] })) != nil {
            return .failure(.forbidden("entity declarations"))
        }
        let handler = FeedHandler(base: base)
        let parser = XMLParser(data: data)
        parser.shouldResolveExternalEntities = false
        parser.shouldProcessNamespaces = false
        parser.shouldReportNamespacePrefixes = false
        parser.delegate = handler
        let completed = parser.parse()
        if let failure = handler.failure { return .failure(failure) }
        // A cut document always ends early; anything else that stops the parser is damage.
        if !completed && !handler.stoppedOnPurpose && !(truncated && handler.sawFeedRoot) {
            return .failure(handler.sawRoot ? .malformed : .notAFeed)
        }
        guard handler.sawFeedRoot else { return .failure(.notAFeed) }
        var feed = handler.result()
        feed.truncated = truncated
        return .success(feed)
    }

    /// The date formats feeds use: RFC 822 (RSS) and ISO 8601 (Atom).
    static func date(_ raw: String) -> Date? {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text.count < 64 else { return nil }
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = iso.date(from: text) { return date }
        iso.formatOptions = [.withInternetDateTime]
        if let date = iso.date(from: text) { return date }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        for format in ["EEE, dd MMM yyyy HH:mm:ss Z", "EEE, dd MMM yyyy HH:mm Z", "dd MMM yyyy HH:mm:ss Z",
                       "EEE, dd MMM yyyy HH:mm:ss zzz", "EEE, d MMM yyyy HH:mm:ss Z", "yyyy-MM-dd'T'HH:mm:ss",
                       "yyyy-MM-dd"] {
            formatter.dateFormat = format
            if let date = formatter.date(from: text) { return date }
        }
        return nil
    }
}

private nonisolated final class FeedHandler: NSObject, XMLParserDelegate {
    private let base: URL?
    var failure: FeedParseError?
    var stoppedOnPurpose = false
    var sawRoot = false
    var sawFeedRoot = false

    private var depth = 0
    private var text = 0
    private var feedTitle: String?
    private var items: [ParsedFeedItem] = []
    private var skipped = 0
    private var parsed = 0

    // The item being read.
    private var itemDepth: Int?
    private var current = Fields()
    // The field being read inside it (or the channel / feed title).
    private var field: String?
    private var fieldDepth = 0
    private var buffer = ""

    private struct Fields {
        var title = ""
        var link: String?
        var altLink: String?
        var firstLink: String?
        var guid = ""
        var id = ""
        var date = ""
        var updated = ""
    }

    init(base: URL?) {
        self.base = base
    }

    private func fail(_ error: FeedParseError, _ parser: XMLParser) {
        guard failure == nil else { return }
        failure = error
        parser.abortParsing()
    }

    func result() -> ParsedFeed {
        // Newest first; undated items keep the feed's own order after the dated ones.
        let indexed = items.enumerated().sorted { a, b in
            switch (a.element.published, b.element.published) {
            case (let x?, let y?): return x == y ? a.offset < b.offset : x > y
            case (_?, nil): return true
            case (nil, _?): return false
            case (nil, nil): return a.offset < b.offset
            }
        }
        var seen = Set<String>()
        var kept: [ParsedFeedItem] = []
        for entry in indexed where seen.insert(entry.element.guid).inserted {
            kept.append(entry.element)
            if kept.count == LiveFeedLimits.maxItemsKept { break }
        }
        return ParsedFeed(items: kept, title: feedTitle, skipped: skipped)
    }

    // MARK: XMLParserDelegate

    func parser(_ parser: XMLParser, foundInternalEntityDeclarationWithName name: String, value: String?) {
        fail(.forbidden("entity declarations"), parser)
    }

    func parser(_ parser: XMLParser, foundExternalEntityDeclarationWithName name: String, publicID: String?,
                systemID: String?) {
        fail(.forbidden("external entities"), parser)
    }

    func parser(_ parser: XMLParser, foundUnparsedEntityDeclarationWithName name: String, publicID: String?,
                systemID: String?, notationName: String?) {
        fail(.forbidden("external entities"), parser)
    }

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?,
                attributes attributeDict: [String: String] = [:]) {
        depth += 1
        if depth > LiveFeedLimits.maxDepth { return fail(.tooDeep, parser) }
        let name = elementName.lowercased()
        if depth == 1 {
            sawRoot = true
            if name == "rss" || name == "feed" || name == "rdf:rdf" { sawFeedRoot = true } else {
                return fail(.notAFeed, parser)
            }
        }
        if itemDepth == nil {
            if name == "item" || name == "entry" {
                itemDepth = depth
                current = Fields()
                return
            }
            // The channel's / feed's own title.
            if name == "title", feedTitle == nil, field == nil, depth <= 3 {
                field = "feedTitle"
                fieldDepth = depth
                buffer = ""
            }
            return
        }
        guard depth == itemDepth! + 1 || field != nil else { return }
        if field != nil { return }  // Inside a field (xhtml title): its text counts, its elements don't.
        switch name {
        case "title", "guid", "id", "pubdate", "dc:date", "updated", "published":
            field = name
            fieldDepth = depth
            buffer = ""
        case "link":
            if let href = attributeDict["href"] {
                let rel = (attributeDict["rel"] ?? "alternate").lowercased()
                if rel == "alternate", current.altLink == nil { current.altLink = href }
                if current.firstLink == nil { current.firstLink = href }
            } else {
                field = name
                fieldDepth = depth
                buffer = ""
            }
        default: break
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        append(string, parser)
    }

    func parser(_ parser: XMLParser, foundCDATA CDATABlock: Data) {
        append(String(decoding: CDATABlock, as: UTF8.self), parser)
    }

    private func append(_ string: String, _ parser: XMLParser) {
        text += string.utf16.count
        if text > LiveFeedLimits.maxTextCharacters { return fail(.tooMuchText, parser) }
        guard field != nil, buffer.utf16.count < 8192 else { return }
        buffer += string
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        defer { depth -= 1 }
        if let active = field, depth == fieldDepth {
            switch active {
            case "feedTitle":
                let title = LiveFeedText.oneLine(buffer, limit: LiveFeedLimits.maxTitleCharacters)
                if !title.isEmpty { feedTitle = title }
            case "title": current.title = buffer
            case "guid": current.guid = buffer
            case "id": current.id = buffer
            case "pubdate", "dc:date", "published": if current.date.isEmpty { current.date = buffer }
            case "updated": current.updated = buffer
            case "link": current.link = buffer
            default: break
            }
            field = nil
            buffer = ""
        }
        guard let start = itemDepth, depth == start else { return }
        finishItem(parser)
        itemDepth = nil
    }

    private func finishItem(_ parser: XMLParser) {
        parsed += 1
        let raw = current.link ?? current.altLink ?? current.firstLink ?? ""
        if let url = LiveFeedText.link(raw, relativeTo: base) {
            var title = LiveFeedText.oneLine(current.title, limit: LiveFeedLimits.maxTitleCharacters)
            if title.isEmpty { title = url.host() ?? url.absoluteString }
            let rawID = [current.guid, current.id].first { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            let guid = LiveFeedText.oneLine(rawID ?? url.absoluteString, limit: LiveFeedLimits.maxGUIDCharacters)
            let dateText = current.date.isEmpty ? current.updated : current.date
            items.append(ParsedFeedItem(guid: guid.isEmpty ? url.absoluteString : guid, title: title, url: url,
                                        published: FeedParser.date(dateText)))
        } else {
            skipped += 1
        }
        if parsed >= LiveFeedLimits.maxItemsParsed {
            stoppedOnPurpose = true
            parser.abortParsing()
        }
    }
}
