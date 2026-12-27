//
//  AgentPaneMediaText.swift
//  Aere Browser
//
//  (Media in chats, 2026-12-25) The pictures, videos and sounds an answer names in Markdown, `![words](address)`, taken out
//  of its blocks: each stands under the text it was written in, neighbours together. The iPhone app finds them the same way, so there
//  is nothing of the Mac app here. docs/features/chat-media.md
//

import AereAgentKit
import Foundation

/// One picture, video or sound of an answer or a step.
nonisolated struct AgentPaneMediaItem: Hashable, Sendable {
    /// As written: a web address, a `data:` one, a file's path, or `aere-media:` and a file of the chat's own folder.
    var target: String
    /// The agent's words for it.
    var words: String
    /// The address it links to (`[![words](picture)](address)`).
    var link: String?

    /// Bytes an agent handed over, by their file in the chat's own folder.
    static let keptScheme = "aere-media:"

    /// As far as its address tells (a web address without an ending is most likely a picture).
    var kind: AgentMediaType.Kind {
        if target.prefix(5).lowercased() == "data:" {
            return AgentMediaType(mime: String(target.dropFirst(5).prefix { $0 != ";" && $0 != "," }))?.kind ?? .picture
        }
        let path = target.contains("://") ? URL(string: target)?.path ?? target : target
        return AgentMediaType(fileName: path)?.kind ?? .picture
    }

    /// What the person reads for one that isn't shown.
    var name: String {
        if !words.isEmpty { return words }
        if target.hasPrefix(Self.keptScheme) || target.prefix(5).lowercased() == "data:" { return "" }
        let path = webAddress?.path ?? target
        return ((path.removingPercentEncoding ?? path) as NSString).lastPathComponent
    }

    var webAddress: URL? { Self.webAddress(target) }

    /// The https address (an http one is asked for over https); nil for anything else.
    static func webAddress(_ target: String) -> URL? {
        guard let url = URL(string: target), let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http", url.host()?.isEmpty == false else { return nil }
        guard scheme == "http", url.port == nil, var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return url }
        parts.scheme = "https"
        return parts.url ?? url
    }
}

nonisolated enum AgentPaneMediaText {
    enum Piece: Equatable {
        case block(AgentPaneMarkdownBlock)
        case media([AgentPaneMediaItem])
    }

    /// Of one answer; the rest stays text.
    static let maxItems = 40

    static func pieces(_ blocks: [AgentPaneMarkdownBlock]) -> [Piece] {
        var out: [Piece] = []
        var left = maxItems
        func add(_ block: AgentPaneMarkdownBlock) { out.append(.block(block)) }
        func add(_ items: [AgentPaneMediaItem]) {
            guard !items.isEmpty else { return }
            if case .media(let before)? = out.last { out[out.count - 1] = .media(before + items) } else { out.append(.media(items)) }
        }
        for block in blocks {
            switch block {
            case .heading(let level, let text):
                let found = take(from: text, atMost: &left)
                if !found.text.isEmpty || found.items.isEmpty { add(.heading(level: level, text: found.text)) }
                add(found.items)
            case .paragraph(let text):
                let found = take(from: text, atMost: &left)
                if !found.text.isEmpty || found.items.isEmpty { add(.paragraph(found.text)) }
                add(found.items)
            case .quote(let text):
                let found = take(from: text, atMost: &left)
                if !found.text.isEmpty || found.items.isEmpty { add(.quote(found.text)) }
                add(found.items)
            case .list(let items):
                // The pictures stand under their own item, so the list is cut there.
                var run: [AgentPaneMarkdownListItem] = []
                for var item in items {
                    let found = take(from: item.text, atMost: &left)
                    guard !found.items.isEmpty else { run.append(item); continue }
                    item.text = found.text
                    if !found.text.isEmpty { run.append(item) }
                    if !run.isEmpty { add(.list(run)); run = [] }
                    add(found.items)
                }
                if !run.isEmpty || items.isEmpty { add(.list(run)) }
            case .table(let header, let rows, let alignments):
                // A cell keeps the words; its pictures stand under the table.
                var items: [AgentPaneMediaItem] = []
                func cell(_ text: String) -> String {
                    let found = take(from: text, atMost: &left, keepsWords: true)
                    items += found.items
                    return found.text
                }
                add(.table(header: header.map(cell), rows: rows.map { $0.map(cell) }, alignments: alignments))
                add(items)
            case .code, .rule:
                add(block)
            }
        }
        return out
    }

    /// `text` without its pictures, and the pictures. Not in `code` and not `\![escaped]`.
    static func take(from text: String, atMost left: inout Int, keepsWords: Bool = false) -> (text: String, items: [AgentPaneMediaItem]) {
        guard text.contains("![") else { return (text, []) }
        let all = Array(text)
        var out: [Character] = []
        var items: [AgentPaneMediaItem] = []
        // (A line of openers that never close isn't read to its end again and again.)
        var misses = 0
        var i = 0
        while i < all.count {
            let c = all[i]
            if c == "\\", i + 1 < all.count { out += all[i...i + 1]; i += 2; continue }
            if c == "`" {
                let run = all[i...].prefix { $0 == "`" }.count
                let end = closingTicks(all, from: i + run, run: run) ?? i + run
                out += all[i..<end]
                i = end
                continue
            }
            let opens = left > 0 && misses < 8 && (c == "!" || c == "[" && i + 1 < all.count && all[i + 1] == "!")
            if opens, let found = picture(all, at: i) ?? linkedPicture(all, at: i) {
                items.append(found.item)
                left -= 1
                if keepsWords { out += Array(found.item.words) }
                i = found.end
                // The spaces round it become one.
                if !keepsWords, out.last?.isWhitespace ?? true { while i < all.count, all[i] == " " { i += 1 } }
                continue
            }
            if opens, i + 1 < all.count, all[i + 1] == "[" || all[i + 1] == "!" { misses += 1 }
            out.append(c)
            i += 1
        }
        guard !items.isEmpty else { return (text, []) }
        return (String(out).trimmingCharacters(in: .whitespacesAndNewlines), items)
    }

    /// An answer as the person copies or shares it: a picture that only its chat has an address for is left as its words.
    static func shared(_ text: String) -> String {
        guard text.contains("![") else { return text }
        let all = Array(text)
        var out: [Character] = []
        var misses = 0, i = 0
        while i < all.count {
            if all[i] == "\\", i + 1 < all.count { out += all[i...i + 1]; i += 2; continue }
            if all[i] == "`" {
                let run = all[i...].prefix { $0 == "`" }.count, end = closingTicks(all, from: i + run, run: run) ?? i + run
                out += all[i..<end]
                i = end
                continue
            }
            if misses < 8, all[i] == "!", i + 1 < all.count, all[i + 1] == "[" {
                if let found = picture(all, at: i) {
                    let isOwn = found.item.target.hasPrefix(AgentPaneMediaItem.keptScheme) || found.item.target.prefix(5).lowercased() == "data:"
                    out += isOwn ? Array(found.item.words) : Array(all[i..<found.end])
                    i = found.end
                    continue
                }
                misses += 1
            }
            out.append(all[i])
            i += 1
        }
        return String(out).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func closingTicks(_ all: [Character], from start: Int, run: Int) -> Int? {
        var i = start
        while i < all.count {
            guard all[i] == "`" else { i += 1; continue }
            let here = all[i...].prefix { $0 == "`" }.count
            if here == run { return i + run }
            i += here
        }
        return nil
    }

    /// `![words](address "title")` at `at`.
    private static func picture(_ all: [Character], at: Int) -> (item: AgentPaneMediaItem, end: Int)? {
        guard at + 1 < all.count, all[at] == "!", all[at + 1] == "[", let words = closing(all, from: at + 1, "[", "]"),
              let target = address(all, at: words + 1) else { return nil }
        let said = String(all[(at + 2)..<words]).replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespaces)
        return (AgentPaneMediaItem(target: target.address, words: String(said.prefix(300)), link: nil), target.end)
    }

    /// `[![words](picture)](address)` at `at`.
    private static func linkedPicture(_ all: [Character], at: Int) -> (item: AgentPaneMediaItem, end: Int)? {
        guard all[at] == "[", var found = picture(all, at: at + 1), found.end < all.count, all[found.end] == "]",
              let link = address(all, at: found.end + 1) else { return nil }
        found.item.link = link.address
        return (found.item, link.end)
    }

    /// The address in the brackets at `at`, without its title, and the place after them. They must close before `stop`.
    static func address(_ all: [Character], at: Int, before stop: Int = .max) -> (address: String, end: Int)? {
        guard at < all.count, all[at] == "(" else { return nil }
        let end: Int
        var text: String
        if let open = all[(at + 1)...].firstIndex(where: { $0 != " " }), all[open] == "<" {
            guard let close = all[open...].firstIndex(of: ">"), let bracket = all[close...].firstIndex(of: ")") else { return nil }
            end = bracket
            text = String(all[(open + 1)..<close])
        } else {
            guard let close = closing(all, from: at, "(", ")", before: stop) else { return nil }
            end = close
            text = String(all[(at + 1)..<close]).trimmingCharacters(in: .whitespaces)
            for quote in ["\"", "'"] where text.hasSuffix(quote) {
                if let title = text.dropLast().range(of: " " + quote, options: .backwards) {
                    text = String(text[..<title.lowerBound]).trimmingCharacters(in: .whitespaces)
                    break
                }
            }
        }
        guard !text.isEmpty, !text.contains("\n") else { return nil }
        return (text, end + 1)
    }

    /// The bracket that closes the one at `from`.
    private static func closing(_ all: [Character], from: Int, _ open: Character, _ close: Character, before stop: Int = .max) -> Int? {
        var depth = 0
        var i = from
        while i < min(stop, all.count) {
            if all[i] == "\\" { i += 2; continue }
            if all[i] == open { depth += 1 }
            if all[i] == close { depth -= 1; if depth == 0 { return i } }
            i += 1
        }
        return nil
    }
}
