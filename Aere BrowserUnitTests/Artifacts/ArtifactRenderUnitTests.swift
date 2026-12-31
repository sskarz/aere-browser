@testable import Aere_Browser
import AereAgentKit
import Foundation
import XCTest

/// (Agent experience PR C) What Aere writes for the artifact sandbox: where the CSP goes, docs as escaped HTML, which
/// files a view may ask for, and the bundled Mermaid.
@MainActor
final class ArtifactRenderUnitTests: AereUnitTestCase {
    private func withMeta(_ html: String) -> String { String(decoding: ArtifactSchemeHandler.withCSPMeta(Data(html.utf8)), as: UTF8.self) }

    func testTheCSPComesBeforeAnythingThePageHolds() {
        let meta = "<meta http-equiv=\"Content-Security-Policy\""
        for html in ["<header>a</header><script>x()</script>", "<!-- <head> --><script>x()</script><head></head>", "<script>x()</script><!doctype html>", "", "plain",
                     "<!--><script>x()</script>--><!doctype html>", "<!-- a --><script>x()</script><!-- b --><!doctype html>", "<!doctype html"] {
            XCTAssertTrue(withMeta(html).hasPrefix(meta), html)
        }
        for doctype in ["<!DOCTYPE html>", "\n <!doctype html>", "<!-- note <head> -->\n<!doctype html>", "<!-- a --> <!----><!-- b --!><!doctype html>"] {
            XCTAssertTrue(withMeta(doctype + "<script>x()</script>").hasPrefix(doctype + meta), doctype)
        }
    }

    func testAByteOrderMarkDoesNotHideTheDoctype() {
        XCTAssertTrue(withMeta("\u{FEFF}<!doctype html><p>x").hasPrefix("<!doctype html><meta"))
    }

    func testTheKitIsTheOnlyAdditionToTheDesignsCSP() {
        XCTAssertEqual(ArtifactSchemeHandler.csp.replacingOccurrences(of: " aere-artifact://kit", with: ""),
                       "default-src 'none'; script-src 'self' 'unsafe-inline' https://cdn.jsdelivr.net https://unpkg.com https://cdnjs.cloudflare.com; "
                           + "style-src 'self' 'unsafe-inline' https://fonts.googleapis.com https://cdn.jsdelivr.net; font-src 'self' data: https://fonts.gstatic.com; "
                           + "img-src 'self' data: blob:; media-src 'self' data: blob:; connect-src 'none'; frame-src 'none'; form-action 'none'; base-uri 'none'")
    }

    /// A page that is all Aere's has the narrower rules, and nothing in it needs the others.
    func testAeresOwnPagesHaveNoScriptInThem() {
        XCTAssertTrue(ArtifactRules.ownCSP.contains("script-src 'self';"))
        XCTAssertFalse(ArtifactRules.ownCSP.contains("https:"))
        for (kind, entry, text) in [(ArtifactKind.doc, "a.md", "# x\n\n```mermaid\ngraph TD\n```"), (.diagram, "a.mmd", "graph TD"), (.image, "a.png", "")] {
            let html = ArtifactRender.viewHTML(kind: kind, entry: entry, data: Data(text.utf8))
            for script in html.components(separatedBy: "<script").dropFirst() { XCTAssertTrue(script.hasPrefix(" src=\"/.aere-") || script.hasPrefix(" type=\"application/json\""), script.prefix(60).description) }
        }
    }

    /// The last rule that fits an address counts, as in WebKit.
    func testTheContentRulesLeaveOnlyTheCSPsSites() throws {
        let rules = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(ArtifactSchemeHandler.siteRules.utf8)) as? [[String: [String: String]]])
        func isBlocked(_ address: String) -> Bool {
            rules.last { address.range(of: $0["trigger"]?["url-filter"] ?? "none", options: .regularExpression) != nil }?["action"]?["type"] == "block"
        }
        let sites = Set(ArtifactSchemeHandler.csp.split(whereSeparator: { " ;".contains($0) }).filter { $0.hasPrefix("https://") })
        XCTAssertEqual(sites.count, 5)
        for site in sites { XCTAssertFalse(isBlocked(site + "/x.js"), String(site)) }
        for own in ["aere-artifact://kit/notebook.css", "data:text/plain,x", "blob:aere-artifact://x/y"] { XCTAssertFalse(isBlocked(own), own) }
        for other in ["https://a.example/", "http://a.example/", "http://unpkg.com/x.js", "wss://unpkg.com/", "https://x.unpkg.com/", "https://unpkg.com.a.example/", "https://unpkgxcom/"] {
            XCTAssertTrue(isBlocked(other), other)
        }
    }

    func testADocsRawHTMLShowsAsText() {
        let html = ArtifactDocHTML.html("""
        # <img src=x onerror=a()>
        <script>b()</script> **bold <i>** `<b>`

        - <iframe src=x>
        > <svg onload=c()>

        | <td> | b |
        |---|---|
        | <u>x</u> | "q" |

        ```html
        </code></pre><script>d()</script>
        ```
        ```mermaid
        </pre><script>e()</script>
        ```
        """)
        for tag in ["<script", "<img", "<iframe", "<svg", "<i>", "<b>", "<u>"] { XCTAssertFalse(html.contains(tag), "\(tag) in \(html)") }
        XCTAssertTrue(html.contains("<strong>bold &lt;i&gt;</strong>"), html)
        XCTAssertTrue(html.contains("class=\"aere-mermaid\""))
    }

    func testDocLinksAndPictures() {
        XCTAssertEqual(ArtifactDocHTML.inline("[a](https://x.test/?a=1&b=2)"), "<a href=\"https://x.test/?a=1&amp;b=2\">a</a>")
        XCTAssertEqual(ArtifactDocHTML.inline("[up](#top)"), "<a href=\"#top\">up</a>")
        for bad in ["javascript:a()", "JaVaScRiPt:a()", "data:text/html,x", "file:///etc/passwd", "aere://x"] {
            XCTAssertFalse(ArtifactDocHTML.inline("[a](\(bad))").contains("<a "), bad)
            XCTAssertFalse(ArtifactDocHTML.inline("![a](\(bad))").contains("<img"), bad)
        }
        XCTAssertEqual(ArtifactDocHTML.inline("![a \"b\"](./img/one.png)"), "<img alt=\"a &quot;b&quot;\" src=\"img/one.png\">")
        XCTAssertFalse(ArtifactDocHTML.inline("![a](../x.png)").contains("<img"))
        XCTAssertEqual(ArtifactDocHTML.inline("![a](https://x.test/p.png)"), "<a href=\"https://x.test/p.png\">a</a>", "a web picture isn't loaded")
        XCTAssertFalse(ArtifactDocHTML.inline("[a](https://x.test/\"onmouseover=\"b)").contains("\"onmouseover"))
        XCTAssertEqual(ArtifactDocHTML.inline("snake_case_name and 2 * 3 * 4"), "snake_case_name and 2 * 3 * 4")
    }

    func testLabelsAndTargetsMayNest() {
        XCTAssertEqual(ArtifactDocHTML.inline("[a [b] c](https://x.test/w_(y)) z"), "<a href=\"https://x.test/w_(y)\">a [b] c</a> z")
        XCTAssertEqual(ArtifactDocHTML.inline("[![p](a.png)](https://x.test)"), "<a href=\"https://x.test\"><img alt=\"p\" src=\"a.png\"></a>")
        XCTAssertEqual(ArtifactDocHTML.inline("[**b**](<https://x.test> \"t\")"), "<a href=\"https://x.test\"><strong>b</strong></a>")
        XCTAssertEqual(ArtifactDocHTML.inline("see [a](<my file (1).html>)."), "see a.", "its address has spaces, and it is no web address")
        XCTAssertEqual(ArtifactDocHTML.inline("[a] (b) [c"), "[a] (b) [c")
        XCTAssertEqual(ArtifactDocHTML.inline("see https://x.test/a. <https://y.test>"),
                       "see <a href=\"https://x.test/a\">https://x.test/a</a>. <a href=\"https://y.test\">https://y.test</a>")
    }

    func testADocKeepsItsWholeTables() {
        let columns = (1...15).map { "c\($0)" }
        let table = "|" + columns.joined(separator: "|") + "|\n|" + columns.map { _ in "-" }.joined(separator: "|") + "|\n"
            + (1...300).map { "| r\($0) |" }.joined(separator: "\n")
        let html = ArtifactDocHTML.html(table)
        XCTAssertTrue(html.contains(">c15</th>"))
        XCTAssertTrue(html.contains(">r300</td><td colspan=\"14\"></td>"), "a short row is filled up")
        XCTAssertFalse(html.contains("<p>"), "no row falls out of the table")
        guard case .table(let header, let rows, _) = AgentPaneMarkdownParser.parse(table)[0] else { return XCTFail("a table") }
        XCTAssertEqual([header.count, rows.count, rows[0].count], [12, 200, 12], "a chat's answer keeps its limits")
    }

    /// What an agent hands over is drawn without anyone asking (the thumbnail), so nothing it writes may take long.
    func testHostileTextIsQuick() {
        func quick(_ name: String, _ body: () -> Void) {
            let start = ContinuousClock.now
            body()
            let took = start.duration(to: .now)
            XCTAssertLessThan(took, .seconds(5), "\(name) took \(took)")
        }
        let size = 300_000
        func fill(_ text: String) -> String { String(repeating: text, count: size / text.utf8.count) }
        for text in ["[" + fill("[a](b) "), fill("["), fill("[a]("), fill("![a](b \""), fill("*a "), fill("**a"), fill("_a*b~~c`"), fill("` `` ``` "),
                     fill("[[a]"), fill("\\["), fill("http://"), fill("http://."), fill("<"), fill("a"), fill("|a|b|\n|-|-|\n"), "|" + fill("a|") + "\n|" ] {
            quick("doc \(text.prefix(12))") { _ = ArtifactDocHTML.html(text) }
        }
        quick("a wide table") { _ = ArtifactDocHTML.html(String(repeating: "|a", count: 200_000) + "|\n" + String(repeating: "|-", count: 200_000) + "|\n" + String(repeating: "|\n", count: 400_000)) }
        for html in [fill("<!-- a -->"), fill("<!--"), fill("<!-- "), fill(" "), fill("<!-->")] {
            quick("page \(html.prefix(12))") { _ = ArtifactSchemeHandler.withCSPMeta(Data(html.utf8)) }
        }
        for svg in [fill("<script"), fill("<script>"), fill("<foreignObject>"), fill(" on"), fill(" onload=\""), fill(" onload  "), fill("<a:"), fill("<script>") + fill("</a:"), fill("&#"), fill("j&#10;"), "j" + fill("&#10;")] {
            quick("svg \(svg.prefix(12))") { _ = ArtifactSchemeHandler.strippedSVG(Data(svg.utf8)) }
        }
    }

    func testListsNest() {
        XCTAssertEqual(ArtifactDocHTML.html("- a\n  - b\n- c\n"), "<ul><li>a<ul><li>b</li></ul></li><li>c</li></ul>\n")
        XCTAssertEqual(ArtifactDocHTML.html("3. a\n4. b"), "<ol start=\"3\"><li>a</li><li>b</li></ol>\n")
    }

    func testAViewAsksOnlyForItsOwnVersionsFiles() {
        let id = UUID()
        func file(_ text: String) -> String? { URL(string: text).flatMap { ArtifactSchemeHandler.file(for: $0, artifactID: id, version: 2) } }
        let base = "aere-artifact://\(id.uuidString.lowercased())-v2/"
        XCTAssertEqual(file(base + "a/b.css"), "a/b.css")
        for bad in [base + "%2e%2e/v1/index.html", base + "a/%2e%2e/%2e%2e/x", base + "a%5Cb", base, base.replacingOccurrences(of: "-v2", with: "-v1") + "index.html",
                    "aere-artifact://\(UUID().uuidString.lowercased())-v2/index.html", "file:///etc/passwd", "aere-artifact://kit/notebook.css"] {
            XCTAssertNil(file(bad), bad)
        }
    }

    func testOnlyWebAndMailLinksLeave() {
        for good in ["https://a.test", "http://a.test/x", "mailto:a@b.test"] { XCTAssertTrue(ArtifactWebView.opensOutside(URL(string: good)!), good) }
        for bad in ["file:///etc/passwd", "aere://artifact/x/y", "aere-artifact://kit/x", "javascript:a()", "data:text/html,x", "tel:1", "https:"] {
            XCTAssertFalse(URL(string: bad).map(ArtifactWebView.opensOutside) ?? false, bad)
        }
    }

    func testMermaidIsBundled() {
        XCTAssertGreaterThan(ArtifactRender.mermaidSource?.count ?? 0, 1_000_000)
    }

    func testLegacyPageSynthesizesDesignJSONForCanvas() throws {
        XCTAssertTrue(ArtifactRules.usesCanvas("design"))
        XCTAssertTrue(ArtifactRules.usesCanvas("slides"))
        XCTAssertTrue(ArtifactRules.usesCanvas("page"))
        XCTAssertFalse(ArtifactRules.usesCanvas("doc"))
        XCTAssertFalse(ArtifactRules.usesCanvas("diagram"))
        XCTAssertFalse(ArtifactRules.usesCanvas("image"))

        let phoneHTML = Data("<meta name=\"viewport\" content=\"width=390\"><h1>Hi</h1>".utf8)
        let wrapped = ArtifactDesign.files(forPage: ["index.html": phoneHTML], entry: "index.html")
        let design = ArtifactDesign(reading: wrapped[ArtifactDesign.file])
        XCTAssertEqual(design.frames.count, 1)
        XCTAssertEqual(design.frames.first?.file, "index.html")
        XCTAssertEqual(design.frames.first?.name, "Page")
        XCTAssertEqual(design.frames.first?.width, 390)

        let desktopHTML = Data("<h1>Desktop</h1>".utf8)
        let desktopWrapped = ArtifactDesign.files(forPage: ["index.html": desktopHTML], entry: "index.html")
        XCTAssertEqual(ArtifactDesign(reading: desktopWrapped[ArtifactDesign.file]).frames.first?.width, 1_280)

        let customDesign = Data(#"{"frames":[{"id":"hero","name":"Hero","file":"index.html","width":800,"x":10,"y":20}]}"#.utf8)
        let kept = ArtifactDesign.files(forPage: ["index.html": desktopHTML, ArtifactDesign.file: customDesign], entry: "index.html")
        XCTAssertEqual(kept[ArtifactDesign.file], customDesign, "existing design.json is preserved untouched")
        XCTAssertEqual(ArtifactRender.viewURL(UUID(), version: 1, kind: .page, entry: "index.html").path, "/\(ArtifactRender.viewFile)")
    }

    func testArtifactDesignPagesParsingAndBackwardsCompatibility() {
        let withPages = Data(#"""
        {
          "pages": ["Mac", "iPhone", "Rust", "Mac"],
          "frames": [
            {"id": "mac-main", "name": "Main", "file": "mac.html", "width": 1280, "x": 0, "y": 0, "page": "Mac"},
            {"id": "ios-main", "name": "Phone", "file": "iphone.html", "width": 393, "x": 0, "y": 0, "page": "iPhone"},
            {"id": "linux-main", "name": "Linux", "file": "linux.html", "width": 1280, "x": 0, "y": 0, "page": "Rust"},
            {"id": "extra", "name": "Extra", "file": "extra.html", "width": 800, "x": 0, "y": 0, "page": "Web"}
          ]
        }
        """#.utf8)
        let parsed = ArtifactDesign(reading: withPages)
        XCTAssertEqual(parsed.pages, ["Mac", "iPhone", "Rust", "Web"])
        XCTAssertTrue(parsed.showsPageTabs)
        XCTAssertEqual(parsed.frames(on: "Mac").map(\.id), ["mac-main"])
        XCTAssertEqual(parsed.frames(on: "iPhone").map(\.id), ["ios-main"])
        XCTAssertEqual(parsed.frames(on: "Web").map(\.id), ["extra"])

        let roundTripped = ArtifactDesign(reading: parsed.data)
        XCTAssertEqual(roundTripped.pages, parsed.pages)
        XCTAssertEqual(roundTripped.frames.map(\.page), ["Mac", "iPhone", "Rust", "Web"])

        // Backwards compatibility: designs without "pages" / "page" show all frames with no tab bar.
        let legacy = Data(#"{"frames":[{"id":"a","name":"A","file":"a.html","width":1280,"x":0,"y":0},{"id":"b","name":"B","file":"b.html","width":390,"x":1376,"y":0}]}"#.utf8)
        let legacyDesign = ArtifactDesign(reading: legacy)
        XCTAssertTrue(legacyDesign.pages.isEmpty)
        XCTAssertFalse(legacyDesign.showsPageTabs)
        XCTAssertEqual(legacyDesign.frames(on: nil).map(\.id), ["a", "b"])
        XCTAssertFalse(String(decoding: legacyDesign.data, as: UTF8.self).contains("\"pages\""))
    }

    func testNestedLegacyPagePreservesEntryPathForRelativeAssetBase() {
        let nestedHTML = Data(#"<link rel="stylesheet" href="app.css"><script src="app.js"></script><img src="logo.png">"#.utf8)
        let files: [String: Data] = [
            "screens/main.html": nestedHTML,
            "screens/app.css": Data("body{color:red}".utf8),
        ]
        let wrapped = ArtifactDesign.files(forPage: files, entry: "screens/main.html")
        let design = ArtifactDesign(reading: wrapped[ArtifactDesign.file])
        XCTAssertEqual(design.frames.count, 1)
        XCTAssertEqual(design.frames.first?.file, "screens/main.html")
        XCTAssertEqual(ArtifactRender.viewURL(UUID(), version: 1, kind: .page, entry: "screens/main.html").path, "/\(ArtifactRender.viewFile)")
    }

    func testCanvasCSPAllowsOnlyOwnArtifactVersionOriginAndBlocksCDNs() {
        let id = UUID()
        let csp = ArtifactRules.canvasCSP(artifact: id, version: 3)
        let origin = "\(ArtifactRules.scheme)://\(ArtifactRules.host(id, version: 3))"
        XCTAssertTrue(csp.contains("script-src 'self' \(origin) 'unsafe-inline'"), csp)
        XCTAssertTrue(csp.contains("style-src 'self' \(origin) 'unsafe-inline' aere-artifact://kit"), csp)
        XCTAssertTrue(csp.contains("connect-src 'none'"), csp)
        XCTAssertTrue(csp.contains("frame-src 'none'"), csp)
        XCTAssertTrue(csp.contains("form-action 'none'"), csp)
        XCTAssertTrue(csp.contains("base-uri 'self' \(origin)"), csp)
        for forbidden in ["cdn.jsdelivr.net", "unpkg.com", "cdnjs.cloudflare.com", "fonts.googleapis.com", "fonts.gstatic.com"] {
            XCTAssertFalse(csp.contains(forbidden), "canvasCSP must not allow \(forbidden)")
        }
    }

    func testUpgradingCanvasHTMLReplacesLegacyMetaCSPWithoutTouchingState() {
        let id = UUID()
        let legacy = Data("""
        <!doctype html><html><head><meta charset="utf-8"><meta http-equiv="Content-Security-Policy" content="default-src 'none'; script-src 'self' 'unsafe-inline' https://cdn.jsdelivr.net; base-uri 'none'"></head>
        <body><script type="application/json" id="aere-state">{"design":"base-uri 'none'","files":{"screens/a.html":"\\u003cmeta http-equiv=\\"Content-Security-Policy\\" content=\\"base-uri 'none'\\">"}}</script></body></html>
        """.utf8)
        let upgraded = String(decoding: ArtifactRules.upgradingCanvasHTML(legacy, artifact: id, version: 2), as: UTF8.self)
        let expectedOrigin = "\(ArtifactRules.scheme)://\(ArtifactRules.host(id, version: 2))"
        XCTAssertTrue(upgraded.contains("base-uri 'self' \(expectedOrigin)"), upgraded)
        XCTAssertFalse(upgraded.contains("https://cdn.jsdelivr.net"), upgraded)
        XCTAssertTrue(upgraded.contains(#"{"design":"base-uri 'none'"#), "state JSON must remain untouched")
    }
}
