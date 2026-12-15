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

import AppKit
import Foundation

nonisolated enum ArtifactRender {
    static let viewFile = ".aere-view.html"
    static let scriptFile = ".aere-view.js"
    static let mermaidFile = ".aere-mermaid.js"

    /// The address that shows a version: the page itself, or Aere's view of a doc, diagram or image.
    static func viewURL(_ artifactID: UUID, version: Int, kind: ArtifactKind, entry: String) -> URL {
        ArtifactSchemeHandler.url(artifactID, version: version, entry: kind == .page ? entry : viewFile)
    }

    static let mermaidSource: Data? = Bundle.main.url(forResource: "mermaid.min", withExtension: "js").flatMap { try? Data(contentsOf: $0) }

    /// Aere's view of a doc, diagram or image whose entry file is `entry` with the bytes `data`.
    static func viewHTML(kind: ArtifactKind, entry: String, data: Data) -> String {
        switch kind {
        case .page: return String(decoding: data, as: UTF8.self)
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
        <!doctype html><html><head><meta charset="utf-8">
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
        return AgentPaneMarkdownParser.parse(markdown).map { block -> String in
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
            case .list(let items): return list(items)
            case .table(let header, let rows, let alignments):
                func row(_ cells: [String], _ tag: String) -> String {
                    "<tr>" + cells.enumerated().map { index, cell in
                        let side = index < alignments.count ? alignments[index] : .left
                        let name = side == .center ? "center" : side == .right ? "right" : "left"
                        return "<\(tag) style=\"text-align:\(name)\">\(inline(cell))</\(tag)>"
                    }.joined() + "</tr>\n"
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

    private static func list(_ items: [AgentPaneMarkdownListItem]) -> String {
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

    /// One line of Markdown as HTML: `code`, pictures, links, bare addresses, **bold**, *italic*, ~~struck~~.
    static func inline(_ text: String, depth: Int = 0) -> String {
        guard depth < 8 else { return escape(text) }
        var html = ""
        var rest = text[...]
        while let first = rest.first {
            if first == "\n" { html += "<br>"; rest = rest.dropFirst(); continue }
            if first == "\\", let next = rest.dropFirst().first, "\\`*_{}[]()#+-.!~|<>".contains(next) {
                html += escape(String(next)); rest = rest.dropFirst(2); continue
            }
            if first == "`" {
                let fence = String(rest.prefix { $0 == "`" })
                let after = rest.dropFirst(fence.count)
                if let end = after.range(of: fence) {
                    html += "<code>\(escape(String(after[..<end.lowerBound])))</code>"
                    rest = after[end.upperBound...]
                } else {
                    html += fence; rest = after
                }
                continue
            }
            if first == "!" || first == "[", let match = rest.prefixMatch(of: /(!?)\[((?:[^\[\]\\]|\\.|\[[^\]]*\](?:\([^)]*\))?)*)\]\(\s*<?([^\s<>()]*(?:\([^\s<>()]*\)[^\s<>()]*)*)>?(?:\s+["'][^"']*["'])?\s*\)/) {
                let (label, target) = (String(match.2), String(match.3))
                html += match.1.isEmpty ? link(target, inline(label, depth: depth + 1)) : picture(target, label)
                rest = rest[match.range.upperBound...]
                continue
            }
            if first == "h" || first == "<", let match = rest.prefixMatch(of: /<?(https?:\/\/[^\s<>"'`]*[^\s<>"'`.,;:!?)\]*_])>?/) {
                html += link(String(match.1), escape(String(match.1)))
                rest = rest[match.range.upperBound...]
                continue
            }
            if let (mark, tag) = [("**", "strong"), ("__", "strong"), ("~~", "del"), ("*", "em"), ("_", "em")].first(where: { rest.hasPrefix($0.0) }) {
                let after = rest.dropFirst(mark.count)
                let wordBefore = rest.startIndex > text.startIndex && (text[text.index(before: rest.startIndex)].isLetter || text[text.index(before: rest.startIndex)].isNumber)
                if !(mark.hasPrefix("_") && wordBefore), let start = after.first, !start.isWhitespace,
                   let end = after.range(of: mark), end.lowerBound > after.startIndex, !after[after.index(before: end.lowerBound)].isWhitespace {
                    html += "<\(tag)>\(inline(String(after[..<end.lowerBound]), depth: depth + 1))</\(tag)>"
                    rest = after[end.upperBound...]
                } else {
                    html += mark; rest = after
                }
                continue
            }
            html += escape(String(first))
            rest = rest.dropFirst()
        }
        return html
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
