@testable import Aere_Browser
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
        let html = ArtifactRender.docHTML("""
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
        XCTAssertEqual(ArtifactRender.inline("[a](https://x.test/?a=1&b=2)"), "<a href=\"https://x.test/?a=1&amp;b=2\">a</a>")
        XCTAssertEqual(ArtifactRender.inline("[up](#top)"), "<a href=\"#top\">up</a>")
        for bad in ["javascript:a()", "JaVaScRiPt:a()", "data:text/html,x", "file:///etc/passwd", "aere://x"] {
            XCTAssertFalse(ArtifactRender.inline("[a](\(bad))").contains("<a "), bad)
            XCTAssertFalse(ArtifactRender.inline("![a](\(bad))").contains("<img"), bad)
        }
        XCTAssertEqual(ArtifactRender.inline("![a \"b\"](./img/one.png)"), "<img alt=\"a &quot;b&quot;\" src=\"img/one.png\">")
        XCTAssertFalse(ArtifactRender.inline("![a](../x.png)").contains("<img"))
        XCTAssertEqual(ArtifactRender.inline("![a](https://x.test/p.png)"), "<a href=\"https://x.test/p.png\">a</a>", "a web picture isn't loaded")
        XCTAssertFalse(ArtifactRender.inline("[a](https://x.test/\"onmouseover=\"b)").contains("\"onmouseover"))
        XCTAssertEqual(ArtifactRender.inline("snake_case_name and 2 * 3 * 4"), "snake_case_name and 2 * 3 * 4")
    }

    func testLabelsAndTargetsMayNest() {
        XCTAssertEqual(ArtifactRender.inline("[a [b] c](https://x.test/w_(y)) z"), "<a href=\"https://x.test/w_(y)\">a [b] c</a> z")
        XCTAssertEqual(ArtifactRender.inline("[![p](a.png)](https://x.test)"), "<a href=\"https://x.test\"><img alt=\"p\" src=\"a.png\"></a>")
        XCTAssertEqual(ArtifactRender.inline("[**b**](<https://x.test> \"t\")"), "<a href=\"https://x.test\"><strong>b</strong></a>")
        XCTAssertEqual(ArtifactRender.inline("see [a](<my file (1).html>)."), "see a.", "its address has spaces, and it is no web address")
        XCTAssertEqual(ArtifactRender.inline("[a] (b) [c"), "[a] (b) [c")
        XCTAssertEqual(ArtifactRender.inline("see https://x.test/a. <https://y.test>"),
                       "see <a href=\"https://x.test/a\">https://x.test/a</a>. <a href=\"https://y.test\">https://y.test</a>")
    }

    func testADocKeepsItsWholeTables() {
        let columns = (1...15).map { "c\($0)" }
        let table = "|" + columns.joined(separator: "|") + "|\n|" + columns.map { _ in "-" }.joined(separator: "|") + "|\n"
            + (1...300).map { "| r\($0) |" }.joined(separator: "\n")
        let html = ArtifactRender.docHTML(table)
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
            quick("doc \(text.prefix(12))") { _ = ArtifactRender.docHTML(text) }
        }
        quick("a wide table") { _ = ArtifactRender.docHTML(String(repeating: "|a", count: 200_000) + "|\n" + String(repeating: "|-", count: 200_000) + "|\n" + String(repeating: "|\n", count: 400_000)) }
        for html in [fill("<!-- a -->"), fill("<!--"), fill("<!-- "), fill(" "), fill("<!-->")] {
            quick("page \(html.prefix(12))") { _ = ArtifactSchemeHandler.withCSPMeta(Data(html.utf8)) }
        }
        for svg in [fill("<script"), fill("<script>"), fill("<foreignObject>"), fill(" on"), fill(" onload=\""), fill(" onload  "), fill("<a:"), fill("<script>") + fill("</a:"), fill("&#"), fill("j&#10;"), "j" + fill("&#10;")] {
            quick("svg \(svg.prefix(12))") { _ = ArtifactSchemeHandler.strippedSVG(Data(svg.utf8)) }
        }
    }

    func testListsNest() {
        XCTAssertEqual(ArtifactRender.docHTML("- a\n  - b\n- c\n"), "<ul><li>a<ul><li>b</li></ul></li><li>c</li></ul>\n")
        XCTAssertEqual(ArtifactRender.docHTML("3. a\n4. b"), "<ol start=\"3\"><li>a</li><li>b</li></ol>\n")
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
}
