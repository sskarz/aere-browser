//
//  HTMLText.swift
//  Aere Browser
//
//  (M16d) A small readability pass over fetched HTML, off the main actor, for link previews. It never runs script and
//  never loads anything: it is a tokenizer over the bytes that keeps the page's title and the text of its content.
//    • skipped with everything inside: script, style, noscript, template, svg, iframe, head (except <title> and
//      <meta og:title / og:description / description>), nav, footer, aside, form, select, button, dialog, menu, and
//      anything marked `hidden`, `aria-hidden="true"` or `display:none`;
//    • content: the text inside <article> / <main> when it holds enough; else paragraphs, list items, headings and
//      quotes; else every block of text. Paragraphs under 40 characters are dropped as page furniture unless nothing
//      else is left;
//    • a page that yields under `thinLimit` characters is "thin": it needs JavaScript (or has no prose), and the
//      preview says to open it in Peek instead of guessing.
//  The text is plain: entities decoded, whitespace collapsed, control and bidi characters dropped, capped.
//

import Foundation

nonisolated struct ExtractedPage: Sendable, Equatable {
    var title: String
    /// Blocks separated by newlines.
    var text: String
    /// `<html lang>` (lower case), when given.
    var language: String?
    /// Too little text to say what the page is about.
    var isThin: Bool
}

nonisolated enum HTMLTextExtractor {
    static let thinLimit = 160
    static let maxCharacters = 12_000
    static let maxTitleCharacters = 300
    static let maxDescriptionCharacters = 1_000

    private static let skipElements: Set<String> = [
        "script", "style", "noscript", "template", "svg", "iframe", "head", "nav", "footer", "aside", "form", "select",
        "button", "dialog", "menu", "object", "embed", "canvas", "math", "textarea", "datalist", "audio", "video",
    ]
    /// Elements that may be marked hidden (void or often-unclosed ones are left out: a stray `<p hidden>` must not
    /// swallow the rest of the page).
    private static let hideableElements: Set<String> = ["div", "section", "span", "ul", "ol", "table", "article", "main", "details"]
    private static let blockStarts: Set<String> = [
        "p", "div", "section", "article", "main", "li", "ul", "ol", "h1", "h2", "h3", "h4", "h5", "h6", "blockquote", "pre",
        "br", "tr", "td", "th", "table", "figcaption", "figure", "dd", "dt", "dl", "hr", "header", "details", "summary", "body",
    ]
    private static let proseElements: Set<String> = ["p", "li", "blockquote", "pre", "figcaption", "dd"]
    private static let headingElements: Set<String> = ["h1", "h2", "h3", "h4", "h5", "h6"]
    private static let voidElements: Set<String> = ["br", "hr", "img", "input", "meta", "link", "area", "base", "col", "source", "track", "wbr"]

    private enum Kind { case generic, prose, heading }
    private struct Block { var text: String; var kind: Kind; var inMain: Bool }

    static func extract(_ data: Data, contentType: String? = nil) -> ExtractedPage {
        let string = decode(data, contentType: contentType)
        return extract(string)
    }

    static func extract(_ html: String) -> ExtractedPage {
        let bytes = Array(html.utf8)
        var index = 0
        var blocks: [Block] = []
        var buffer = ""
        var kind = Kind.generic
        var title = ""
        var ogTitle = ""
        var description = ""
        var language: String?
        var mainDepth = 0
        var skipName: String?
        var skipDepth = 0
        var total = 0

        func flush() {
            let collapsed = collapse(buffer)
            buffer = ""
            guard !collapsed.isEmpty else { return }
            blocks.append(Block(text: collapsed, kind: kind, inMain: mainDepth > 0))
            total += collapsed.count
        }

        func lowerName(from start: Int) -> (name: String, end: Int) {
            var end = start
            while end < bytes.count, isNameByte(bytes[end]) { end += 1 }
            return (String(decoding: bytes[start..<end], as: UTF8.self).lowercased(), end)
        }

        while index < bytes.count, total < 400_000 {
            let byte = bytes[index]
            if byte != UInt8(ascii: "<") {
                // A text run up to the next tag.
                var end = index
                while end < bytes.count, bytes[end] != UInt8(ascii: "<") { end += 1 }
                if skipName == nil { buffer += String(decoding: bytes[index..<end], as: UTF8.self) }
                index = end
                continue
            }
            // Comments, doctype, processing instructions.
            if matches(bytes, at: index, "<!--") {
                index = indexOf(bytes, "-->", from: index + 4).map { $0 + 3 } ?? bytes.count
                continue
            }
            if index + 1 < bytes.count, bytes[index + 1] == UInt8(ascii: "!") || bytes[index + 1] == UInt8(ascii: "?") {
                index = (bytes[index...].firstIndex(of: UInt8(ascii: ">"))).map { $0 + 1 } ?? bytes.count
                continue
            }
            let closing = index + 1 < bytes.count && bytes[index + 1] == UInt8(ascii: "/")
            let nameStart = index + (closing ? 2 : 1)
            let (name, nameEnd) = lowerName(from: nameStart)
            if name.isEmpty {
                // A stray "<" in text.
                if skipName == nil { buffer += "<" }
                index += 1
                continue
            }
            // The tag's end, respecting quoted attribute values.
            var end = nameEnd
            var quote: UInt8?
            while end < bytes.count {
                let b = bytes[end]
                if let q = quote { if b == q { quote = nil } } else if b == UInt8(ascii: "\"") || b == UInt8(ascii: "'") { quote = b } else if b == UInt8(ascii: ">") { break }
                end += 1
            }
            let attributeBytes = bytes[min(nameEnd, bytes.count)..<min(end, bytes.count)]
            index = min(end + 1, bytes.count)

            if closing {
                if let skip = skipName {
                    if name == skip { skipDepth -= 1; if skipDepth <= 0 { skipName = nil; skipDepth = 0 } }
                    continue
                }
                if blockStarts.contains(name) || headingElements.contains(name) { flush(); kind = .generic }
                if name == "article" || name == "main" { mainDepth = max(0, mainDepth - 1) }
                continue
            }

            if let skip = skipName {
                if skip == "head", name == "body" { skipName = nil; skipDepth = 0 } else if skip == "head", name == "title" || name == "meta" {
                    // The head is skipped, but its title and descriptions are read.
                } else {
                    if name == skip, !voidElements.contains(name) { skipDepth += 1 }
                    continue
                }
            }
            // Rawtext / RCDATA: script and style are skipped to their end tag; title is read.
            if name == "title" {
                let close = indexOf(bytes, "</title", from: index) ?? bytes.count
                if title.isEmpty { title = collapse(decodeEntities(String(decoding: bytes[index..<close], as: UTF8.self))) }
                index = (bytes[min(close, bytes.count)...].firstIndex(of: UInt8(ascii: ">"))).map { $0 + 1 } ?? bytes.count
                continue
            }
            if name == "script" || name == "style" || name == "textarea" {
                let close = indexOf(bytes, "</\(name)", from: index, caseInsensitive: true) ?? bytes.count
                index = (bytes[min(close, bytes.count)...].firstIndex(of: UInt8(ascii: ">"))).map { $0 + 1 } ?? bytes.count
                continue
            }
            if name == "html" {
                language = attribute("lang", in: attributeBytes)?.lowercased()
                continue
            }
            if name == "meta" {
                let property = (attribute("property", in: attributeBytes) ?? attribute("name", in: attributeBytes))?.lowercased()
                let content = attribute("content", in: attributeBytes).map { collapse(decodeEntities($0)) } ?? ""
                if property == "og:title", ogTitle.isEmpty { ogTitle = content }
                if property == "og:description" || property == "description", description.isEmpty { description = content }
                continue
            }
            if skipElements.contains(name), !voidElements.contains(name) {
                // `<head>` ends at `</head>` or, in sloppy pages, at the first `<body`: handled by treating body as
                // the end of the skip.
                flush()
                skipName = name
                skipDepth = 1
                continue
            }
            if hideableElements.contains(name), isHidden(attributeBytes) {
                flush()
                skipName = name
                skipDepth = 1
                continue
            }
            if name == "body", skipName == nil { flush(); continue }
            if blockStarts.contains(name) || headingElements.contains(name) {
                flush()
                if name == "article" || name == "main" { mainDepth += 1 }
                kind = headingElements.contains(name) ? .heading : (proseElements.contains(name) ? .prose : .generic)
                if name == "br" { kind = .generic }
                continue
            }
        }
        flush()

        // A `<head>` that was never closed would have swallowed the page: re-read without skipping `head`.
        if blocks.isEmpty, html.lowercased().contains("<head"), !html.lowercased().contains("</head") {
            return extract(html.replacingOccurrences(of: "<head", with: "<div", options: .caseInsensitive))
        }

        let inMain = blocks.filter { $0.inMain && ($0.kind != .generic || $0.text.count >= 40) }
        let prose = blocks.filter { $0.kind == .prose && $0.text.count >= 40 || $0.kind == .heading }
        let chosen: [Block]
        if inMain.reduce(0, { $0 + $1.text.count }) >= thinLimit * 2 {
            chosen = inMain
        } else if prose.reduce(0, { $0 + $1.text.count }) >= thinLimit {
            chosen = prose
        } else {
            chosen = blocks.filter { $0.text.count >= 25 }
        }
        var lines: [String] = []
        var length = 0
        for block in chosen {
            let line = sanitized(block.text)
            guard !line.isEmpty, lines.last != line else { continue }
            lines.append(line)
            length += line.count + 1
            if length >= maxCharacters { break }
        }
        var text = lines.joined(separator: "\n")
        if text.count > maxCharacters { text = String(text.prefix(maxCharacters)) }
        // Pages with little visible text still often carry a description (JavaScript apps do).
        let isThin = text.count < thinLimit
        // (QA) A page can make its title or description as long as its whole body (an unclosed <title>, a 2 MB attribute):
        // both are bounded, so the title never eats the model's input budget or the card's layout.
        let finalTitle = String(sanitized(!title.isEmpty ? title : ogTitle).prefix(maxTitleCharacters))
        let cleanDescription = String(sanitized(String(description.prefix(maxDescriptionCharacters * 2))).prefix(maxDescriptionCharacters))
        if isThin, !cleanDescription.isEmpty, text.count < cleanDescription.count {
            // Not enough to preview, but the caller may show the description as a hint.
            return ExtractedPage(title: finalTitle, text: cleanDescription, language: language, isThin: true)
        }
        return ExtractedPage(title: finalTitle, text: text, language: language, isThin: isThin)
    }

    // MARK: Decoding

    static func decode(_ data: Data, contentType: String?) -> String {
        if let charset = charset(in: contentType) ?? sniffedCharset(data),
           let encoding = encoding(named: charset), let text = String(data: data, encoding: encoding) {
            return text
        }
        return String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) ?? ""
    }

    private static func charset(in contentType: String?) -> String? {
        guard let contentType, let range = contentType.range(of: "charset=", options: .caseInsensitive) else { return nil }
        let value = contentType[range.upperBound...].prefix { !";, ".contains($0) }
        return String(value).trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
    }

    private static func sniffedCharset(_ data: Data) -> String? {
        let head = String(decoding: data.prefix(2048), as: UTF8.self).lowercased()
        guard let range = head.range(of: "charset=") else { return nil }
        let value = head[range.upperBound...].drop { "\"' ".contains($0) }.prefix { !"\"'; />".contains($0) }
        return value.isEmpty ? nil : String(value)
    }

    private static func encoding(named name: String) -> String.Encoding? {
        let cf = CFStringConvertIANACharSetNameToEncoding(name as CFString)
        guard cf != kCFStringEncodingInvalidId else { return nil }
        return String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(cf))
    }

    // MARK: Helpers

    private static func isNameByte(_ b: UInt8) -> Bool {
        (b >= 0x30 && b <= 0x39) || (b >= 0x41 && b <= 0x5A) || (b >= 0x61 && b <= 0x7A) || b == UInt8(ascii: "-") || b == UInt8(ascii: ":")
    }

    private static func matches(_ bytes: [UInt8], at index: Int, _ literal: String) -> Bool {
        let needle = Array(literal.utf8)
        guard index + needle.count <= bytes.count else { return false }
        for (offset, byte) in needle.enumerated() where bytes[index + offset] != byte { return false }
        return true
    }

    private static func indexOf(_ bytes: [UInt8], _ literal: String, from start: Int, caseInsensitive: Bool = false) -> Int? {
        let needle = Array((caseInsensitive ? literal.lowercased() : literal).utf8)
        guard !needle.isEmpty, start >= 0, bytes.count >= needle.count else { return nil }
        var i = start
        let last = bytes.count - needle.count
        while i <= last {
            var found = true
            for j in 0..<needle.count {
                var b = bytes[i + j]
                if caseInsensitive, b >= 0x41, b <= 0x5A { b += 0x20 }
                if b != needle[j] { found = false; break }
            }
            if found { return i }
            i += 1
        }
        return nil
    }

    /// The value of attribute `name` in the bytes after a tag name (quoted or bare), decoded.
    private static func attribute(_ name: String, in bytes: ArraySlice<UInt8>) -> String? {
        let text = String(decoding: bytes, as: UTF8.self)
        let lower = text.lowercased()
        var search = lower.startIndex
        while let range = lower.range(of: name, range: search..<lower.endIndex) {
            search = range.upperBound
            // Must start an attribute (preceded by whitespace or a quote) and be followed by "=".
            if range.lowerBound != lower.startIndex {
                let previous = lower[lower.index(before: range.lowerBound)]
                guard previous.isWhitespace || previous == "\"" || previous == "'" else { continue }
            }
            var cursor = range.upperBound
            while cursor < lower.endIndex, lower[cursor].isWhitespace { cursor = lower.index(after: cursor) }
            guard cursor < lower.endIndex, lower[cursor] == "=" else { continue }
            cursor = lower.index(after: cursor)
            while cursor < lower.endIndex, lower[cursor].isWhitespace { cursor = lower.index(after: cursor) }
            guard cursor < lower.endIndex else { return "" }
            // Read from the original text at the same offsets (lowercasing can change nothing about indices for ASCII).
            let offset = lower.distance(from: lower.startIndex, to: cursor)
            let originalStart = text.index(text.startIndex, offsetBy: offset)
            let first = text[originalStart]
            if first == "\"" || first == "'" {
                let valueStart = text.index(after: originalStart)
                guard let close = text[valueStart...].firstIndex(of: first) else { return String(text[valueStart...]) }
                return decodeEntities(String(text[valueStart..<close]))
            }
            let value = text[originalStart...].prefix { !$0.isWhitespace && $0 != ">" }
            return decodeEntities(String(value))
        }
        return nil
    }

    private static func isHidden(_ attributes: ArraySlice<UInt8>) -> Bool {
        let text = String(decoding: attributes, as: UTF8.self).lowercased()
        if text.contains("aria-hidden=\"true\"") || text.contains("aria-hidden='true'") || text.contains("aria-hidden=true") { return true }
        if text.range(of: "display\\s*:\\s*none", options: .regularExpression) != nil { return true }
        if text.range(of: "(^|\\s)hidden(\\s|=|$)", options: .regularExpression) != nil { return true }
        return false
    }

    private static func collapse(_ text: String) -> String {
        var result = ""
        var lastSpace = true
        for character in text {
            if character.isWhitespace || character == "\u{A0}" {
                if !lastSpace { result.append(" "); lastSpace = true }
            } else {
                result.append(character)
                lastSpace = false
            }
        }
        while result.hasSuffix(" ") { result.removeLast() }
        return decodeEntities(result)
    }

    /// Drops control, bidi and zero-width characters; the text is shown and given to the model as plain text.
    static func sanitized(_ text: String) -> String {
        var scalars = String.UnicodeScalarView()
        for scalar in text.unicodeScalars {
            switch scalar.properties.generalCategory {
            case .control, .format, .lineSeparator, .paragraphSeparator: continue
            default: scalars.append(scalar)
            }
        }
        return String(scalars).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static let named: [String: String] = [
        "amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "nbsp": " ", "ndash": "–", "mdash": "—", "hellip": "…",
        "rsquo": "’", "lsquo": "‘", "rdquo": "”", "ldquo": "“", "copy": "©", "reg": "®", "trade": "™", "bull": "•",
        "middot": "·", "laquo": "«", "raquo": "»", "euro": "€", "pound": "£", "times": "×", "eacute": "é", "egrave": "è",
        "agrave": "à", "uuml": "ü", "ouml": "ö", "auml": "ä", "szlig": "ß", "ntilde": "ñ", "ccedil": "ç",
    ]

    static func decodeEntities(_ text: String) -> String {
        guard text.contains("&") else { return text }
        var result = ""
        var index = text.startIndex
        while index < text.endIndex {
            let character = text[index]
            guard character == "&", let semicolon = text[index...].prefix(12).firstIndex(of: ";") else {
                result.append(character)
                index = text.index(after: index)
                continue
            }
            let body = String(text[text.index(after: index)..<semicolon])
            var replacement: String?
            if body.hasPrefix("#") {
                let digits = body.dropFirst()
                let value: UInt32? = digits.first == "x" || digits.first == "X"
                    ? UInt32(digits.dropFirst(), radix: 16) : UInt32(digits)
                replacement = value.flatMap(Unicode.Scalar.init).map { String(Character($0)) }
            } else {
                replacement = named[body.lowercased()] ?? named[body]
            }
            if let replacement {
                result += replacement
                index = text.index(after: semicolon)
            } else {
                result.append(character)
                index = text.index(after: index)
            }
        }
        return result
    }
}
