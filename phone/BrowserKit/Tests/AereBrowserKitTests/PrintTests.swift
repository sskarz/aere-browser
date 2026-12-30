//
//  PrintTests.swift
//  AereBrowserKitTests
//
//  A page's own Print button reaches the app: from the page, from a frame, and from a window the page writes itself. On paper: tools/phone-pages/print.html.
//

#if canImport(WebKit)
@testable import AereBrowserKit
import Foundation
import Testing
import WebKit

@MainActor @Suite("A page prints itself") struct PrintTests {
    private final class Heard: NSObject, WKScriptMessageHandler {
        var all: [(news: [String: Any], isMain: Bool)] = []
        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            all.append((message.body as? [String: Any] ?? [:], message.frameInfo.isMainFrame))
        }
    }

    private func page(_ html: String) async throws -> (WKWebView, Heard) {
        let configuration = WKWebViewConfiguration(), corner = WKContentWorld.world(name: "Aere"), heard = Heard()
        configuration.websiteDataStore = .nonPersistent()
        let scripts = configuration.userContentController
        scripts.addUserScript(WKUserScript(source: PhonePrintScript.pageSource(event: "print-1"), injectionTime: .atDocumentStart, forMainFrameOnly: false, in: .page))
        scripts.addUserScript(WKUserScript(source: PhonePrintScript.source(event: "print-1"), injectionTime: .atDocumentStart, forMainFrameOnly: false, in: corner))
        scripts.add(heard, contentWorld: corner, name: PhonePrintScript.name)
        let web = WKWebView(frame: CGRect(x: 0, y: 0, width: 400, height: 800), configuration: configuration), url = try #require(URL(string: "https://print.example/"))
        web.loadSimulatedRequest(URLRequest(url: url), responseHTML: "<!doctype html><title>Print</title>" + html)
        for _ in 0..<200 where web.isLoading || web.title != "Print" { try await Task.sleep(for: .milliseconds(25)) }
        return (web, heard)
    }

    private func wait(for heard: Heard, _ count: Int) async throws {
        for _ in 0..<200 where heard.all.count < count { try await Task.sleep(for: .milliseconds(25)) }
        #expect(heard.all.count == count)
    }

    @Test func thePageItselfIsHeardAndSeesNoApp() async throws {
        let (web, heard) = try await page("<p>All of it</p>")
        #expect(try await web.evaluateJavaScript("print(); typeof window.webkit + print.name + /native code/.test(print)") as? String == "undefinedprinttrue")
        try await wait(for: heard, 1)
        #expect(heard.all[0].isMain && heard.all[0].news["html"] == nil && heard.all[0].news["pressed"] is Bool)
    }

    @Test func aPageWrittenAnewStillPrints() async throws {
        let (web, heard) = try await page("<p>Before</p>")
        try await web.evaluateJavaScript("document.open(); document.write('<title>Written</title><p>After</p>'); document.close(); print(); 0")
        try await wait(for: heard, 1)
        #expect(heard.all.first?.isMain == true)
    }

    @Test func aFrameSendsACopyOfItself() async throws {
        let (web, heard) = try await page("<p>Around</p>")
        try await web.evaluateJavaScript("""
            const frame = document.createElement("iframe");
            document.body.append(frame);
            const inside = frame.contentDocument;
            inside.open(); inside.write("<!doctype html><p>RECEIPT</p><script>window.ran = 1<\\/script><noscript>No script</noscript>"); inside.close();
            frame.contentWindow.print(); 0
            """)
        try await wait(for: heard, 1)
        let html = try #require(heard.all.first?.news["html"] as? String)
        #expect(heard.all[0].isMain == false && html.hasPrefix("<!doctype html>") && html.contains("RECEIPT"))
        #expect(!html.contains("Around") && !html.contains("script"))
    }

    @Test func aTapPrintsOnceAndOthersWait() {
        var prints = PhonePrints()
        let start = Date(), tap = start.addingTimeInterval(6)
        let first = prints.mayPrint(lastTap: nil, now: start)
        prints.ended(now: start.addingTimeInterval(5))
        let soon = prints.mayPrint(lastTap: nil, now: start.addingTimeInterval(6)), tapped = prints.mayPrint(lastTap: tap, now: tap)
        let sameTap = prints.mayPrint(lastTap: tap, now: tap.addingTimeInterval(1))
        #expect(first && !soon && tapped && !sameTap)
        prints.personOpenedPage()
        let onTheNext = prints.mayPrint(lastTap: nil, now: tap.addingTimeInterval(1))
        #expect(onTheNext)
    }
}
#endif
