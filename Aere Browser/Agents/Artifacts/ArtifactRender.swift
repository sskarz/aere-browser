//
//  ArtifactRender.swift
//  Aere Browser
//
//  (Agent experience PR C) The HTML Aere itself writes to show a doc, a diagram or an image in the artifact sandbox (a
//  page is shown as made). It is served by `ArtifactSchemeHandler` at the version's root (`/.aere-view.html`), so a
//  doc's relative images resolve; agents can't store dot files, so nothing of theirs can take these names.
//
//  A doc's Markdown is read by the chat's parser (`AgentPaneMarkdownParser`). Every piece of its text is escaped: raw
//  HTML shows as text. Links keep http, https, mailto and #anchors; pictures must be files of the artifact.
//  Mermaid (bundled, Mermaid/mermaid.min.js, no network) draws diagrams and ```mermaid blocks with its "strict" level.
//
//  A design is shown on Aere's canvas (Canvas/, docs/features/designs.md), which gets its pages as text and draws them in frames where no
//  script runs.
//

import AereAgentKit
import AppKit
import Foundation

nonisolated enum ArtifactRender {
    static let viewFile = ".aere-view.html"
    static let scriptFile = ".aere-view.js"
    static let mermaidFile = ArtifactRules.mermaidFile
    static let canvasFile = ArtifactRules.canvasFile, canvasStyleFile = ArtifactRules.canvasStyleFile

    /// The address that shows a version: the page itself, or Aere's view of a doc, diagram or image.
    static func viewURL(_ artifactID: UUID, version: Int, kind: ArtifactKind, entry: String) -> URL {
        ArtifactSchemeHandler.url(artifactID, version: version, entry: kind == .page ? entry : viewFile)
    }

    static let mermaidSource: Data? = Bundle.main.url(forResource: "mermaid.min", withExtension: "js").flatMap { try? Data(contentsOf: $0) }

    static let canvasSource: Data? = {
        let parts = ["canvas-design", "canvas-page", "canvas", "canvas-hands", "canvas-parts"].map { name in
            Bundle.main.url(forResource: name, withExtension: "js").flatMap { try? String(contentsOf: $0, encoding: .utf8) }
        }
        return parts.contains(nil) ? nil : Data(parts.compactMap(\.self).joined(separator: "\n").utf8)
    }()

    static let canvasStyle: Data? = Bundle.main.url(forResource: "canvas", withExtension: "css").flatMap { try? Data(contentsOf: $0) }

    /// What the canvas begins with. Aere makes it one that can be changed (`ArtifactDesignPipe`); anything else that loads this page, for a small
    /// picture or a file, only looks.
    struct CanvasState: Encodable {
        var files: [String: String]
        var design: String
        var canEdit = false
        var isStill = true

        init(_ files: [String: Data]) {
            self.files = files.filter { ArtifactDesign.isFile($0.key) }.mapValues { String(decoding: $0, as: UTF8.self) }
            design = String(decoding: files[ArtifactDesign.file] ?? Data(), as: UTF8.self)
        }
    }

    static func canvasHTML(_ files: [String: Data]) -> String {
        // ("<" can't stand in it: nothing a page says ends the element.)
        let state = (try? JSONEncoder().encode(CanvasState(files))).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
        return """
        <!doctype html><html><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1,maximum-scale=1,viewport-fit=cover">
        <link rel="stylesheet" href="aere-artifact://kit/notebook.css"><link rel="stylesheet" href="/\(canvasStyleFile)"></head>
        <body><script type="application/json" id="aere-state">\(state.replacingOccurrences(of: "<", with: "\\u003c"))</script>\
        <script src="/\(canvasFile)"></script></body></html>
        """
    }

    /// Aere's view of a doc, diagram or image whose entry file is `entry` with the bytes `data`.
    static func viewHTML(kind: ArtifactKind, entry: String, data: Data) -> String {
        switch kind {
        case .page, .design: return String(decoding: data, as: UTF8.self)
        case .doc:
            return document("<main class=\"doc\">\n" + docHTML(String(decoding: data, as: UTF8.self)) + "</main>", kind: "doc")
        case .diagram where !entry.lowercased().hasSuffix(".svg"):
            return document(mermaidHTML(String(decoding: data, as: UTF8.self)), kind: "diagram")
        case .diagram, .image:
            return document("<img class=\"picture\" alt=\"\" src=\"\(escape(encoded(entry)))\">", kind: "picture")
        }
    }

    private static func document(_ body: String, kind: String) -> String {
        let mermaid = body.contains("class=\"aere-mermaid\"") ? "<script src=\"/\(mermaidFile)\"></script>" : ""
        return """
        <!doctype html><html><head><meta charset="utf-8"><meta name="viewport" content="width=device-width">
        <link rel="stylesheet" href="aere-artifact://kit/notebook.css"><style>\(css)</style></head>
        <body class="\(kind)">\(body)\(mermaid)<script src="/\(scriptFile)"></script></body></html>
        """
    }

    static func escape(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&#39;")
    }

    private static func encoded(_ path: String) -> String {
        path.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed.subtracting(CharacterSet(charactersIn: ":"))) ?? ""
    }

    // MARK: Docs

    static func mermaidHTML(_ source: String) -> String {
        "<figure class=\"aere-mermaid\"><div class=\"drawing\"></div><p class=\"problem\" hidden></p><pre class=\"source\" hidden>\(escape(source))</pre></figure>\n"
    }

    static func docHTML(_ markdown: String) -> String {
        var anchors: [String: Int] = [:]
        let budget = SearchBudget()
        func inline(_ text: String) -> String { Self.inline(text, budget: budget) }
        return AgentPaneMarkdownParser.parse(markdown, wholeTables: true).map { block -> String in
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
                return language.lowercased() == "mermaid" ? mermaidHTML(text) : "<pre><code>\(escape(text))</code></pre>\n"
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
        init(_ bytes: Int = 24_000_000) { left = bytes }

        var isUsedUp: Bool { left <= 0 }

        func spend(_ bytes: Int) { left -= bytes + 1 }

        /// The first `mark` in `text`.
        func find(_ mark: String, in text: Substring) -> Range<Substring.Index>? {
            let found = text.range(of: mark, options: .literal)
            spend(text.utf8.distance(from: text.startIndex, to: found?.lowerBound ?? text.endIndex))
            return found
        }
    }

    /// One line of Markdown as HTML: `code`, pictures, links, bare addresses, **bold**, *italic*, ~~struck~~.
    static func inline(_ text: String, depth: Int = 0, budget: SearchBudget = SearchBudget()) -> String {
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
                if let found = linkParts(rest, budget: budget) {
                    let label = String(found.label)
                    take(first == "!" ? picture(found.target, label) : link(found.target, inline(label, depth: depth + 1, budget: budget)), upTo: found.end)
                    continue
                }
            case "h", "<":
                if rest.hasPrefix("http") || rest.hasPrefix("<http"),
                   let match = rest.prefixMatch(of: /<?(https?:\/\/[^\s<>"'`]*[^\s<>"'`.,;:!?)\]*_])>?/) {
                    take(link(String(match.1), escape(String(match.1))), upTo: match.range.upperBound)
                    continue
                }
            case "*", "_", "~":
                guard let (mark, tag) = [("**", "strong"), ("__", "strong"), ("~~", "del"), ("*", "em"), ("_", "em")].first(where: { rest.hasPrefix($0.0) }) else { break }
                let after = rest.dropFirst(mark.count)
                let wordBefore = rest.startIndex > text.startIndex && (text[text.index(before: rest.startIndex)].isLetter || text[text.index(before: rest.startIndex)].isNumber)
                if !(mark.hasPrefix("_") && wordBefore), let start = after.first, !start.isWhitespace,
                   let end = budget.find(mark, in: after), end.lowerBound > after.startIndex, !after[after.index(before: end.lowerBound)].isWhitespace {
                    take("<\(tag)>\(inline(String(after[..<end.lowerBound]), depth: depth + 1, budget: budget))</\(tag)>", upTo: end.upperBound)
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

    private static func link(_ target: String, _ label: String) -> String {
        guard target.hasPrefix("#") || URL(string: target).map(ArtifactWebView.opensOutside) == true else { return label }
        return "<a href=\"\(escape(target))\">\(label)</a>"
    }

    private static func picture(_ target: String, _ label: String) -> String {
        let path = String((target.hasPrefix("./") ? String(target.dropFirst(2)) : target)).removingPercentEncoding ?? ""
        if !path.contains(":"), ArtifactFiles.isSafeRelative(path) { return "<img alt=\"\(escape(label))\" src=\"\(escape(encoded(path)))\">" }
        // A picture from the web isn't loaded (no network): its address stays as a link.
        return link(target, escape(label.isEmpty ? target : label))
    }

    // MARK: Style and script

    static let css = """
    body { margin: 0; line-height: 1.6; font-size: 15px; }
    main.doc { max-width: 760px; margin: 0 auto; padding: 40px 32px 80px; overflow-wrap: break-word; }
    main.doc h1 { font-size: 28px; line-height: 1.25; margin: 0 0 18px; }
    main.doc h2 { font-size: 21px; margin: 34px 0 10px; padding-bottom: 5px; border-bottom: 1px solid var(--aere-ink-faint); }
    main.doc h3 { font-size: 17px; margin: 26px 0 8px; } main.doc h4, main.doc h5, main.doc h6 { font-size: 15px; margin: 20px 0 6px; }
    main.doc p, main.doc ul, main.doc ol { margin: 0 0 14px; } main.doc li { margin: 4px 0; } li.task { list-style: none; margin-left: -20px !important; }
    main.doc img { max-width: 100%; border-radius: 6px; }
    code { font: 0.88em var(--aere-mono); background: var(--aere-card); border: 1px solid var(--aere-ink-faint); border-radius: 4px; padding: 1px 4px; }
    pre { font: 12.5px/1.55 var(--aere-mono); background: var(--aere-card); border: 1px solid var(--aere-ink-faint); border-radius: 8px; padding: 12px 14px; overflow-x: auto; }
    pre code { border: 0; padding: 0; background: none; font-size: inherit; }
    blockquote { margin: 0 0 14px; padding: 2px 0 2px 14px; border-left: 3px solid var(--aere-accent); color: var(--aere-ink-2); }
    .table { overflow-x: auto; margin-bottom: 16px; } table { border-collapse: collapse; }
    th, td { border: 1px solid var(--aere-ink-faint); padding: 6px 10px; vertical-align: top; } th { background: var(--aere-card); }
    .aere-mermaid { margin: 18px 0; text-align: center; } .aere-mermaid .drawing svg { max-width: 100%; height: auto; }
    .problem { color: var(--aere-accent); text-align: left; white-space: pre-wrap; font: 12.5px/1.5 var(--aere-mono); }
    .source { text-align: left; }
    body.diagram { box-sizing: border-box; min-height: 100vh; padding: 28px; display: grid; align-items: center; } body.diagram .aere-mermaid { margin: 0; }
    @media (max-width: 500px) { main.doc { padding: 18px 20px 60px; } body.diagram { padding: 16px; } }
    body.picture { display: grid; place-items: center; min-height: 100vh; }
    img.picture { display: block; max-width: 100%; max-height: 100vh; cursor: zoom-in; }
    img.picture.actual { max-width: none; max-height: none; cursor: zoom-out; }
    """

    /// Draws the Mermaid blocks (again when light or dark changes) and lets a picture be clicked to its real size.
    static let script = #"""
    (() => {
      const root = document.documentElement, scheme = matchMedia('(prefers-color-scheme: dark)');
      const value = (name) => getComputedStyle(root).getPropertyValue(name).trim();
      let round = 0;
      async function draw(report) {
        const blocks = [...document.querySelectorAll('.aere-mermaid')], mine = ++round;
        if (blocks.length && !window.mermaid) { root.dataset.aereReady = '1'; throw new Error("Mermaid didn't load"); }
        if (blocks.length) mermaid.initialize({
          startOnLoad: false, securityLevel: 'strict', suppressErrorRendering: true, theme: 'base', darkMode: scheme.matches,
          fontFamily: value('--aere-font'),
          themeVariables: { darkMode: scheme.matches, background: value('--aere-paper'), primaryColor: value('--aere-card'),
            primaryTextColor: value('--aere-ink'), primaryBorderColor: value('--aere-ink'), lineColor: value('--aere-ink-2'),
            secondaryColor: value('--aere-paper'), tertiaryColor: value('--aere-paper'), textColor: value('--aere-ink') } });
        for (const [index, block] of blocks.entries()) {
          const [drawing, problem, source] = ['.drawing', '.problem', '.source'].map((name) => block.querySelector(name));
          try {
            const { svg } = await mermaid.render(`aere-mermaid-${mine}-${index}`, source.textContent);
            if (mine !== round) return;
            drawing.innerHTML = svg; problem.hidden = source.hidden = true;
          } catch (error) {
            drawing.textContent = ''; problem.textContent = String(error?.message ?? error); problem.hidden = source.hidden = false;
            if (report) reportError(new Error('Mermaid: ' + problem.textContent));
          }
        }
        root.dataset.aereReady = '1';
      }
      scheme.addEventListener('change', () => draw(false));
      document.querySelector('img.picture')?.addEventListener('click', (event) => event.target.classList.toggle('actual'));
      draw(true);
    })();
    """#
}
