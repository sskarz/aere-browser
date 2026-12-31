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
    static let canvasFile = ArtifactRules.canvasFile, canvasStyleFile = ArtifactRules.canvasStyleFile, docFile = ArtifactRules.docFile

    /// The address that shows a version: Aere's unified canvas for designs, slides and pages, or Aere's view of a doc, diagram or image.
    static func viewURL(_ artifactID: UUID, version: Int, kind: ArtifactKind, entry: String) -> URL {
        ArtifactSchemeHandler.url(artifactID, version: version, entry: viewFile)
    }

    static let mermaidSource: Data? = Bundle.main.url(forResource: "mermaid.min", withExtension: "js").flatMap { try? Data(contentsOf: $0) }

    static let canvasSource: Data? = {
        let parts = ["canvas-design", "canvas-page", "canvas", "canvas-hands", "canvas-slides", "canvas-parts"].map { name in
            Bundle.main.url(forResource: name, withExtension: "js").flatMap { try? String(contentsOf: $0, encoding: .utf8) }
        }
        return parts.contains(nil) ? nil : Data(parts.compactMap(\.self).joined(separator: "\n").utf8)
    }()

    static let docSource: Data? = Bundle.main.url(forResource: "doc", withExtension: "js").flatMap { try? Data(contentsOf: $0) }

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

    /// What a page of Aere's begins with. ("<" can't stand in it: nothing a page or a doc says ends the element.)
    private static func stateHTML(_ state: some Encodable) -> String {
        let json = (try? JSONEncoder().encode(state)).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
        return "<script type=\"application/json\" id=\"aere-state\">\(json.replacingOccurrences(of: "<", with: "\\u003c"))</script>"
    }

    static func canvasHTML(_ files: [String: Data]) -> String {
        return """
        <!doctype html><html><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1,maximum-scale=1,viewport-fit=cover">
        <link rel="stylesheet" href="aere-artifact://kit/notebook.css"><link rel="stylesheet" href="/\(canvasStyleFile)"></head>
        <body>\(stateHTML(CanvasState(files)))\
        <script src="/\(canvasFile)"></script></body></html>
        """
    }

    /// Aere's view of a doc, diagram or image whose entry file is `entry` with the bytes `data`.
    static func viewHTML(kind: ArtifactKind, entry: String, data: Data) -> String {
        switch kind {
        case .page, .design, .slides: return String(decoding: data, as: UTF8.self)
        case .doc:
            // (Its script does nothing until the viewer says that it may be typed in.)
            let text = String(decoding: data, as: UTF8.self)
            return document("<main class=\"doc\">\n" + docHTML(text) + "</main>", kind: "doc", then: stateHTML(["design": text, "file": entry]) + "<script src=\"/\(docFile)\"></script>")
        case .diagram where !entry.lowercased().hasSuffix(".svg"):
            return document(ArtifactDocHTML.mermaid(String(decoding: data, as: UTF8.self)), kind: "diagram")
        case .diagram, .image:
            return document("<img class=\"picture\" alt=\"\" src=\"\(ArtifactDocHTML.escape(ArtifactDocHTML.encoded(entry)))\">", kind: "picture")
        }
    }

    /// The blocks of a doc's page, each with where it stands in the file.
    static func docHTML(_ text: String) -> String { ArtifactDocHTML.html(text, isMarked: true) }

    private static func document(_ body: String, kind: String, then more: String = "") -> String {
        let mermaid = body.contains("class=\"aere-mermaid\"") ? "<script src=\"/\(mermaidFile)\"></script>" : ""
        return """
        <!doctype html><html><head><meta charset="utf-8"><meta name="viewport" content="width=device-width">
        <link rel="stylesheet" href="aere-artifact://kit/notebook.css"><style>\(css)</style></head>
        <body class="\(kind)">\(body)\(mermaid)<script src="/\(scriptFile)"></script>\(more)</body></html>
        """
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
    /* (Typed in, smaller words make an iPhone zoom in, and the page is cut off at its side.) */
    .phone main.doc { font-size: 16px; }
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
        // (A doc's first diagram may come while it is open.)
        if (blocks.length && !window.mermaid) await new Promise((done) => { const el = document.createElement('script'); el.src = '/\#(mermaidFile)'; el.onload = el.onerror = done; document.head.append(el); });
        if (mine !== round) return;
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
      document.addEventListener('aere-draw', () => draw(false));
      document.querySelector('img.picture')?.addEventListener('click', (event) => event.target.classList.toggle('actual'));
      draw(true);
    })();
    """#
}
