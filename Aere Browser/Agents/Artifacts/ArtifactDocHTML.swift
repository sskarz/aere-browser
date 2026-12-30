//
//  ArtifactDocHTML.swift
//  Aere Browser
//
//  A doc's Markdown as HTML (`ArtifactRender` puts it on a page). What an agent wrote never becomes a tag. For the page where the person types
//  in it (Canvas/doc.js) each block says which lines it is from, and what HTML can't hold of a link stands beside it: that way everything the
//  person doesn't touch stays as it was written. In a file of its own because the phone's tests build it on Linux.
//

import AereAgentKit
#if canImport(AppKit)
import AppKit
#elseif canImport(UIKit)
import UIKit
#endif
import Foundation

nonisolated enum ArtifactDocHTML {
    static func escape(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&#39;")
    }

    static func encoded(_ path: String) -> String {
        path.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed.subtracting(CharacterSet(charactersIn: ":"))) ?? ""
    }

    static func mermaid(_ source: String) -> String {
        "<figure class=\"aere-mermaid\"><div class=\"drawing\"></div><p class=\"problem\" hidden></p><pre class=\"source\" hidden>\(escape(source))</pre></figure>\n"
    }

    /// `isMarked`: for the page where the person types in it. A block says which lines it is from (`data-at="3-5"`, the last one not in it), and a
    /// link or picture what stood behind its words where HTML has no place for that (`data-md`).
    static func html(_ markdown: String, isMarked: Bool = false) -> String {
        // (That name is the page's own.)
        var anchors = ["aere-state": 1]
        let budget = SearchBudget(isMarked: isMarked)
        var places: [Range<Int>] = []
        func inline(_ text: String) -> String { Self.inline(text, budget: budget) }
        return AgentPaneMarkdownParser.parse(markdown, wholeTables: true) { places.append($0) }.map { block -> String in
            switch block {
            case .heading(let level, let text):
                let name = slug(text)
                let seen = anchors[name, default: 0]
                anchors[name] = seen + 1
                return "<h\(level) id=\"\(escape(seen == 0 ? name : "\(name)-\(seen)"))\">\(inline(text))</h\(level)>\n"
            case .paragraph(let text): return "<p>\(inline(text))</p>\n"
            case .quote(let text): return "<blockquote>\(inline(text))</blockquote>\n"
            case .rule: return "<hr>\n"
            case .code(let language, let text):
                return language.lowercased() == "mermaid" ? mermaid(text) : "<pre><code>\(escape(text))</code></pre>\n"
            case .list(let items): return list(items, inline)
            case .table(let header, let rows, let alignments):
                func row(_ cells: [String], _ tag: String) -> String {
                    "<tr>" + cells.enumerated().map { index, cell in
                        let side = index < alignments.count ? alignments[index] : .left
                        let name = side == .center ? "center" : side == .right ? "right" : "left"
                        return "<\(tag) style=\"text-align:\(name)\">\(inline(cell))</\(tag)>"
                    }.joined() + (cells.count < header.count ? "<\(tag) colspan=\"\(min(1_000, header.count - cells.count))\"></\(tag)>" : "") + "</tr>\n"
                }
                return "<div class=\"table\"><table><thead>\(row(header, "th"))</thead><tbody>\(rows.map { row($0, "td") }.joined())</tbody></table></div>\n"
            }
        }.enumerated().map { index, html in
            guard isMarked, index < places.count, let end = html.firstIndex(where: { $0 == " " || $0 == ">" }) else { return html }
            return html[..<end] + " data-at=\"\(places[index].lowerBound)-\(places[index].upperBound)\"" + html[end...]
        }.joined()
    }

    /// "Open questions!" → "open-questions".
    static func slug(_ text: String) -> String {
        let kept = text.lowercased().unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) || $0 == " " || $0 == "-" || $0 == "_" }
        return String(String.UnicodeScalarView(kept)).split(separator: " ").joined(separator: "-")
    }

    private static func list(_ items: [AgentPaneMarkdownListItem], _ inline: (String) -> String) -> String {
        var html = ""
        var open: [(depth: Int, tag: String)] = []
        for item in items {
            let tag = item.number == nil ? "ul" : "ol"
            while let last = open.last, last.depth > item.depth || (last.depth == item.depth && last.tag != tag) {
                html += "</li></\(last.tag)>"
                open.removeLast()
            }
            if open.last?.depth == item.depth {
                html += "</li>"
            } else {
                let start = item.number.flatMap { Int($0.dropLast()) } ?? 1
                html += start == 1 ? "<\(tag)>" : "<\(tag) start=\"\(start)\">"
                open.append((item.depth, tag))
            }
            let box = item.checked.map { "<input type=\"checkbox\" disabled\($0 ? " checked" : "")> " } ?? ""
            html += (item.checked == nil ? "<li>" : "<li class=\"task\">") + box + inline(item.text)
        }
        for last in open.reversed() { html += "</li></\(last.tag)>" }
        return html + "\n"
    }

    /// How much text the searches for closing marks may still go through in one doc. The text is an agent's: one long
    /// paragraph of marks that never close would otherwise be searched to its end from each of them. Plenty for any real
    /// doc (at most 2 MB); once it is used up, the rest shows as plain text.
    final class SearchBudget {
        private var left: Int
        /// Links say what HTML can't hold of them (`html(_:isMarked:)`).
        let isMarked: Bool
        init(_ bytes: Int = 24_000_000, isMarked: Bool = false) { (left, self.isMarked) = (bytes, isMarked) }

        var isUsedUp: Bool { left <= 0 }

        func spend(_ bytes: Int) { left -= bytes + 1 }

        /// The first `mark` in `text`.
        func find(_ mark: String, in text: Substring) -> Range<Substring.Index>? {
            let found = text.range(of: mark, options: .literal)
            spend(text.utf8.distance(from: text.startIndex, to: found?.lowerBound ?? text.endIndex))
            return found
        }
    }

    /// One line of Markdown as HTML: `code`, pictures, links, bare addresses, **bold**, *italic*, ~~struck~~. `isLabel`: the words of a link,
    /// in which there is no other one.
    static func inline(_ text: String, depth: Int = 0, budget: SearchBudget = SearchBudget(), isLabel: Bool = false) -> String {
        guard depth < 8 else { return escape(text) }
        budget.spend(text.utf8.count)
        var html = ""
        var rest = text[...]
        var plain = rest.startIndex  // the plain text from here to `rest` isn't in `html` yet
        func flush() { html += escape(String(text[plain..<rest.startIndex])) }
        func take(_ piece: String, upTo end: Substring.Index) {
            flush()
            html += piece
            rest = text[end...]
            plain = end
        }
        while let first = rest.first, !budget.isUsedUp {
            switch first {
            case "\n":
                take("<br>", upTo: rest.index(after: rest.startIndex))
                continue
            case "\\":
                if let next = rest.dropFirst().first, "\\`*_{}[]()#+-.!~|<>".contains(next) {
                    take(escape(String(next)), upTo: rest.index(rest.startIndex, offsetBy: 2))
                    continue
                }
            case "`":
                let fence = String(rest.prefix { $0 == "`" })
                let after = rest.dropFirst(fence.count)
                if let end = budget.find(fence, in: after) {
                    take("<code>\(escape(String(after[..<end.lowerBound])))</code>", upTo: end.upperBound)
                } else {
                    rest = after
                }
                continue
            case "!", "[":
                if first == "!" || !isLabel, let found = linkParts(rest, budget: budget) {
                    let label = String(found.label)
                    let behind = budget.isMarked ? String(rest[rest.index(after: found.label.endIndex)..<found.end]) : nil
                    take(first == "!" ? picture(found.target, label, behind, isLabel: isLabel) : link(found.target, inline(label, depth: depth + 1, budget: budget, isLabel: true), behind), upTo: found.end)
                    continue
                }
            case "h", "<":
                if !isLabel, rest.hasPrefix("http") || rest.hasPrefix("<http"),
                   let match = rest.prefixMatch(of: #/<?(https?:\/\/[^\s<>"'`]*[^\s<>"'`.,;:!?)\]*_])>?/#) {
                    take(link(String(match.1), escape(String(match.1))), upTo: match.range.upperBound)
                    continue
                }
            case "*", "_", "~":
                guard let (mark, tag) = [("**", "strong"), ("__", "strong"), ("~~", "del"), ("*", "em"), ("_", "em")].first(where: { rest.hasPrefix($0.0) }) else { break }
                let after = rest.dropFirst(mark.count)
                let wordBefore = rest.startIndex > text.startIndex && (text[text.index(before: rest.startIndex)].isLetter || text[text.index(before: rest.startIndex)].isNumber)
                if !(mark.hasPrefix("_") && wordBefore), let start = after.first, !start.isWhitespace,
                   let end = budget.find(mark, in: after), end.lowerBound > after.startIndex, !after[after.index(before: end.lowerBound)].isWhitespace {
                    take("<\(tag)>\(inline(String(after[..<end.lowerBound]), depth: depth + 1, budget: budget, isLabel: isLabel))</\(tag)>", upTo: end.upperBound)
                } else {
                    rest = after
                }
                continue
            default: break
            }
            rest = rest.dropFirst()
        }
        rest = text[text.endIndex...]
        flush()
        return html
    }

    /// The link or picture `text` starts with, `[label](target "title")`: brackets in the label and parentheses in the
    /// target may nest. Read once, left to right (no pattern: those go back and try again, which an agent's text can
    /// make take for ever), and a label or a target ends somewhere.
    private static func linkParts(_ text: Substring, budget: SearchBudget) -> (label: Substring, target: String, end: Substring.Index)? {
        let limit = 4_000
        var at = text.startIndex
        var steps = 0
        defer { budget.spend(steps) }
        func next() { at = text.index(after: at); steps += 1 }
        func skipSpace() { while at < text.endIndex, text[at].isWhitespace, steps < 3 * limit { next() } }

        if text[at] == "!" { next() }
        guard at < text.endIndex, text[at] == "[" else { return nil }
        next()
        let labelStart = at
        var open = 1
        while at < text.endIndex, steps < limit {
            let character = text[at]
            if character == "\\" {
                next()
                if at < text.endIndex { next() }
                continue
            }
            if character == "[" { open += 1 } else if character == "]" { open -= 1 }
            if open == 0 { break }
            next()
        }
        guard open == 0, at < text.endIndex, text[at] == "]" else { return nil }
        let label = text[labelStart..<at]
        next()
        guard at < text.endIndex, text[at] == "(" else { return nil }
        next()
        skipSpace()
        let isBracketed = at < text.endIndex && text[at] == "<"
        if isBracketed { next() }
        let targetStart = at
        open = 0
        while at < text.endIndex, steps < 2 * limit {
            let character = text[at]
            if character == "<" || character == ">" || character.isNewline { break }
            if isBracketed { next(); continue }  // ("[Open](</Users/me/My Files/a.html>)")
            if character.isWhitespace || (character == ")" && open == 0) { break }
            if character == "(" { open += 1 } else if character == ")" { open -= 1 }
            next()
        }
        guard open == 0 else { return nil }
        let target = String(text[targetStart..<at])
        if at < text.endIndex, text[at] == ">" { next() }
        let beforeSpace = at
        skipSpace()
        if at > beforeSpace, at < text.endIndex, text[at] == "\"" || text[at] == "'" {  // a title: read over
            next()
            while at < text.endIndex, text[at] != "\"", text[at] != "'", steps < 3 * limit { next() }
            guard at < text.endIndex else { return nil }
            next()
            skipSpace()
        }
        guard at < text.endIndex, text[at] == ")" else { return nil }
        return (label, target, text.index(after: at))
    }

    /// `behind`: "(target)" as it was written, with an exclamation mark before it where it is a picture's.
    private static func link(_ target: String, _ label: String, _ behind: String? = nil) -> String {
        let isLink = target.hasPrefix("#") || URL(string: target).map(ArtifactRules.opensOutside) == true
        let mark = behind.flatMap { isLink && $0 == "(\(target))" ? nil : " data-md=\"\(escape($0))\"" } ?? ""
        guard isLink else { return behind == nil ? label : "<span\(mark)>\(label)</span>" }
        return "<a href=\"\(escape(target))\"\(mark)>\(label)</a>"
    }

    private static func picture(_ target: String, _ label: String, _ behind: String?, isLabel: Bool) -> String {
        let path = String((target.hasPrefix("./") ? String(target.dropFirst(2)) : target)).removingPercentEncoding ?? ""
        if !path.contains(":"), ArtifactRules.isSafeRelative(path) { return "<img alt=\"\(escape(label))\" src=\"\(escape(encoded(path)))\"\(behind.map { " data-md=\"!\(escape($0))\"" } ?? "")>" }
        // A picture from the web isn't loaded (no network): its address stays as a link.
        let words = escape(label.isEmpty ? target : label), mark = behind.map { "!" + $0 }
        return isLabel ? mark.map { "<span data-md=\"\(escape($0))\">\(words)</span>" } ?? words : link(target, words, mark)
    }
}
