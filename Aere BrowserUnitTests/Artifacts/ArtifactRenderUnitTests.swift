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
        for html in ["<header>a</header><script>x()</script>", "<!-- <head> --><script>x()</script><head></head>", "<script>x()</script><!doctype html>", "", "plain"] {
            XCTAssertTrue(withMeta(html).hasPrefix(meta), html)
        }
        for doctype in ["<!DOCTYPE html>", "\n <!doctype html>", "<!-- note <head> -->\n<!doctype html>"] {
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
