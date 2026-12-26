//
//  ScriptTests.swift
//  AereBrowserKitTests
//
//  What Aere writes on a page is there on a strict one too: github.com, for one, allows no styles but its own.
//

#if canImport(WebKit)
import AereBrowserKit
import Foundation
import Testing
import WebKit

@MainActor @Suite("Scripts on a strict page") struct ScriptTests {
    private let corner = WKContentWorld.world(name: "Aere")

    private func page(policy: String) async throws -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.userContentController.addUserScript(WKUserScript(source: PhoneParts.source, injectionTime: .atDocumentStart, forMainFrameOnly: true, in: corner))
        var parts = PhoneParts()
        let url = try #require(URL(string: "https://strict.example/page"))
        parts.hide(try #require(PhonePart(["selector": "#promo"])), on: url)
        configuration.userContentController.addUserScript(WKUserScript(source: try #require(parts.script(for: url)), injectionTime: .atDocumentStart, forMainFrameOnly: true, in: corner))
        let web = WKWebView(frame: CGRect(x: 0, y: 0, width: 400, height: 800), configuration: configuration)
        let answer = try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "text/html", "Content-Security-Policy": policy]))
        web.loadSimulatedRequest(URLRequest(url: url), response: answer, responseData: Data("<!doctype html><title>Strict</title><p id=promo>Subscribe</p><p id=words>The lamp burned oil.</p>".utf8))
        for _ in 0..<200 where web.isLoading || web.title != "Strict" { try await Task.sleep(for: .milliseconds(25)) }
        return web
    }

    private func ask(_ web: WKWebView, _ script: String, _ arguments: [String: Any] = [:]) async throws -> String? {
        try await web.callAsyncJavaScript(script, arguments: arguments, in: nil, contentWorld: corner) as? String
    }

    @Test("A hidden part stays hidden, and comes back", arguments: ["default-src 'none'; style-src 'none'", "style-src 'unsafe-inline'"]) func parts(policy: String) async throws {
        let web = try await page(policy: policy), look = "return getComputedStyle(document.getElementById('promo')).display"
        #expect(try await ask(web, look) == "none")
        _ = try await ask(web, "window.aereParts.show([])")
        #expect(try await ask(web, look) == "block")
    }

    @Test("The words of an answer are underlined", arguments: ["default-src 'none'; style-src 'none'", "style-src 'unsafe-inline'"]) func quote(policy: String) async throws {
        let web = try await page(policy: policy)
        let look = "return getComputedStyle(document.getElementById('words'), '::highlight(aere-quote)').textDecorationLine"
        #expect(try await web.callAsyncJavaScript(PhoneQuoteScript.source, arguments: ["quote": "The lamp burned oil.", "calm": true, "red": "201 42 42"], in: nil, contentWorld: corner) as? Bool == true)
        #expect(try await ask(web, look) == "underline")
        _ = try await web.callAsyncJavaScript(PhoneQuoteScript.source, arguments: ["quote": "", "calm": true, "red": "201 42 42"], in: nil, contentWorld: corner)
        #expect(try await ask(web, look) != "underline")
    }
}
#endif
