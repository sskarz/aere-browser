//
//  LinksAIE2ETests+Hardening.swift
//  Aere BrowserE2ETests
//
//  (M16d) Link previews, the history meaning index and Ask-row safety (docs/features/m16-links-ai.md): hover rules,
//  fetch safety (addresses, redirects, caps, cookies), parsing, history vectors, dwell and power rules, migration.
//  Merged from LinkPreviewSmoke, HistoryIndexSmoke, AdversarialLinksAI and AdversarialLinksAIQA (consolidation).
//

import AppKit
import Foundation
import SQLite3
import WebKit
import XCTest
@testable import Aere_Browser

@MainActor
extension LinksAIE2ETests {
    /// Every spelling of a private address is refused, IDN look-alikes of local names, action-looking addresses in other spellings.
    ///
    /// Merged from: AdversarialLinksAIQAE2ETests.testEverySpellingOfAPrivateAddressIsRefused, AdversarialLinksAIQAE2ETests.testIDNLookAlikesOfLocalNamesAreRefusedOrNeedAPublicLookup, AdversarialLinksAIQAE2ETests.testActionLookingAddressesInOtherSpellings.
    /// Also guards: #745.
    func testAddressSpellingsIDNAndActionSpellings() async throws {
        try await scenario("AdversarialLinksAIQAE2ETests.testEverySpellingOfAPrivateAddressIsRefused") {
            resetLinksAI()
            fixtureServer.clearRequests()
            let refused = [
                // IPv4 in every spelling inet_aton accepts
                "http://127.0.0.1/", "http://127.1/", "http://127.0.1/", "http://2130706433/", "http://0x7f.1/", "http://0x7f000001/",
                "http://0177.0.0.1/", "http://017700000001/", "http://0/", "http://0.0.0.0/", "http://0000.0000.0000.0000/",
                "http://192.168.1.1./", "http://10.0.0.1:8080/", "http://0xa.0.0.1/", "http://3232235777/", "http://169.254.169.254/latest/meta-data/",
                "http://100.64.0.1/", "http://198.18.0.1/", "http://224.0.0.1/", "http://255.255.255.255/", "http://240.0.0.1/",
                // IPv6
                "http://[::]/", "http://[::1]/", "http://[0:0:0:0:0:0:0:1]/", "http://[::ffff:127.0.0.1]/", "http://[::ffff:7f00:1]/",
                "http://[::ffff:10.0.0.1]/", "http://[::127.0.0.1]/", "http://[::10.0.0.1]/", "http://[64:ff9b::7f00:1]/",
                "http://[64:ff9b::10.0.0.1]/", "http://[64:ff9b::a9fe:a9fe]/", "http://[2002:7f00:1::]/", "http://[2002:a00:1::]/",
                "http://[fe80::1]/", "http://[fe80::1%25en0]/", "http://[fd00::1]/", "http://[fc00::1]/", "http://[ff02::1]/",
                "http://[2001:db8::1]/", "http://[fec0::1]/",
                // Names
                "http://localhost/", "http://localhost./", "http://LOCALHOST/", "http://LocalHost./", "http://foo.localhost/",
                "http://foo.localhost./", "http://printer.local/", "http://nas.internal/", "http://router/", "http://host.lan/",
                "http://box.home.arpa/", "http://x.corp/",
                // Spelled to look different, but the URL parser reads them as 127.0.0.1
                "http://%31%32%37.0.0.1/", "http://127%2E0.0.1/", "http://127。0。0。1/", "http://①②⑦.0.0.1/", "http://１２７.０.０.１/",
                // Credentials and schemes
                "http://user:pw@example.com/", "http://user@example.com/", "https://:pw@example.com/",
                "ftp://example.com/", "file:///etc/hosts", "data:text/html,hi", "javascript:alert(1)", "blob:https://example.com/x",
                "mailto:a@example.com", "about:blank", "ws://example.com/",
            ]
            for string in refused {
                guard let url = URL(string: string) else { continue }
                XCTAssertNotNil(LinkSafety.refusal(for: url), "\(string) (host \(url.host(percentEncoded: false) ?? "nil")) must be refused")
            }
            let allowed = [
                "https://example.com/", "https://example.com./", "https://EXAMPLE.com/Article", "http://8.8.8.8/", "http://[2001:4860:4860::8888]/",
                "http://[::ffff:8.8.8.8]/", "http://[64:ff9b::808:808]/", "https://xn--bcher-kva.de/", "https://www.bücher.de/",
                "https://example.com:8443/path?x=1", "http://1.1.1.1/", "http://100.63.255.255/", "http://172.32.0.1/", "http://172.15.0.1/",
                "http://192.169.0.1/", "http://11.0.0.1/",
            ]
            for string in allowed {
                guard let url = URL(string: string) else { XCTFail("\(string) isn't a URL"); continue }
                XCTAssertNil(LinkSafety.refusal(for: url), "\(string) is a public address")
            }
        }
        try await scenario("AdversarialLinksAIQAE2ETests.testIDNLookAlikesOfLocalNamesAreRefusedOrNeedAPublicLookup") {
            resetLinksAI()
            fixtureServer.clearRequests()
            // A look-alike letter that IDNA maps to a plain one must not slip past the "single label" rule.
            for string in ["http://ⅼocalhost/", "http://ⅼocalhost.localdomain/", "http://lоcalhost/", "http://localhost。/"] {
                guard let url = URL(string: string) else { continue }
                let host = url.host(percentEncoded: false) ?? ""
                // Either refused by the string rules, or it is a different (dotted) name that the resolver check decides.
                if LinkSafety.refusal(for: url) == nil {
                    XCTAssertTrue(host.contains("."), "\(string) → \(host) is a single-label name and must be refused")
                }
            }
        }
        try await scenario("AdversarialLinksAIQAE2ETests.testActionLookingAddressesInOtherSpellings") {
            resetLinksAI()
            fixtureServer.clearRequests()
            let actions = [
                "https://example.com/LOGOUT", "https://example.com/LogOut/", "https://example.com/%6Cogout", "https://example.com/a/Log%2Dout",
                "https://example.com/a;logout", "https://example.com/a/b/UNSUBSCRIBE.html", "https://example.com/?Action=LOGOUT",
                "https://example.com/?%61ction=logout", "https://example.com/?logout", "https://example.com/?do=Logout", "https://example.com/doLogout",
                "https://example.com/user/logoutAction", "https://example.com/logoff", "https://example.com/session/destroy",
                "https://example.com/invite/accept", "https://example.com/newsletter/subscribe", "https://example.com/rsvp/yes",
                "https://example.com/p?TOKEN=abc", "https://example.com/p?%74oken=abc", "https://example.com/p?sig=1", "https://example.com/p?X-Amz-Signature=1",
                "https://example.com/p?apiKey=1", "https://example.com/p?api_key=1", "https://example.com/p?code=1", "https://example.com/p?otp=1",
                "https://example.com/delete%2Faccount", "https://example.com/account/Delete", "https://example.com/oauth/authorize",
                "https://example.com/checkout", "https://example.com/verify-email", "https://example.com//logout", "https://example.com/x/../logout",
            ]
            for string in actions {
                guard let url = URL(string: string) else { XCTFail(string); continue }
                XCTAssertEqual(LinkSafety.refusal(for: url), .actionLike, string)
            }
            for string in ["https://example.com/blog/logging", "https://example.com/news/2026/gardens", "https://example.com/?page=2&sort=new",
                           "https://example.com/search?q=logout+button+css"] {
                XCTAssertNil(LinkSafety.refusal(for: URL(string: string)!), "\(string) is an ordinary page")
            }
        }
    }

    /// Names resolving to private addresses (stubbed resolver), redirect hops to private hosts / other schemes, the loopback switch is read at every hop.
    ///
    /// Merged from: AdversarialLinksAIQAE2ETests.testNamesThatResolveToPrivateAddressesAreRefusedWithAStubbedResolver, AdversarialLinksAIQAE2ETests.testRedirectHopsToPrivateHostsAndOtherSchemesAreRefused, AdversarialLinksAIQAE2ETests.testLoopbackSwitchIsReadAtEveryHopNotOnlyAtTheStart.
    /// Also guards: #745.
    func testResolverStubRedirectHopsAndLoopbackPerHop() async throws {
        try await scenario("AdversarialLinksAIQAE2ETests.testNamesThatResolveToPrivateAddressesAreRefusedWithAStubbedResolver") {
            resetLinksAI()
            fixtureServer.clearRequests()
            LinkSafety.setResolverForTests { (name: String) -> [LinkSafety.Address]? in
                switch name {
                case "evil.example.com": [.v4(0x0A00_0001)]                                   // 10.0.0.1
                case "mixed.example.com": [.v4(0x0808_0808), .v4(0x7F00_0001)]                  // 8.8.8.8 and 127.0.0.1
                case "v6.example.com": [.v6([0xFD, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1])]
                case "mapped.example.com": [.v6([0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0xFF, 0xFF, 169, 254, 169, 254])]
                case "nat64.example.com": [.v6([0, 0x64, 0xFF, 0x9B, 0, 0, 0, 0, 0, 0, 0, 0, 192, 168, 0, 1])]
                case "empty.example.com": []
                case "good.example.com": [.v4(0x0808_0808), .v6([0x20, 0x01, 0x48, 0x60, 0x48, 0x60, 0, 0, 0, 0, 0, 0, 0, 0, 0x88, 0x88])]
                default: nil
                }
            }
            for name in ["evil.example.com", "mixed.example.com", "v6.example.com", "mapped.example.com", "nat64.example.com", "empty.example.com", "unknown.example.com"] {
                let ok = await Task.detached { LinkSafety.resolvesToPublicAddresses(name) }.value
                XCTAssertFalse(ok, "\(name) must not be fetched")
                let result = await LinkFetcher.fetch(URL(string: "https://\(name)/page")!, userAgent: agent, timeout: 2)
                XCTAssertEqual(result, .refused(.privateAddress), name)
            }
            let good = await Task.detached { LinkSafety.resolvesToPublicAddresses("good.example.com") }.value
            XCTAssertTrue(good, "Every address public")
            // A literal address never asks the resolver.
            let literal = await Task.detached { LinkSafety.resolvesToPublicAddresses("127.0.0.1") }.value
            XCTAssertFalse(literal)
        }
        try await scenario("AdversarialLinksAIQAE2ETests.testRedirectHopsToPrivateHostsAndOtherSchemesAreRefused") {
            resetLinksAI()
            fixtureServer.clearRequests()
            _ = try start()
            LinkSafety.setResolverForTests { (name: String) -> [LinkSafety.Address]? in name == "intranet-app.example.com" ? [.v4(0x0A00_0009)] : nil }
            let targets = [
                "http://169.254.169.254/latest/meta-data/", "http://[::ffff:10.0.0.1]/", "http://192.168.1.1/admin", "http://0.0.0.0/",
                "http://[::]/", "http://[fd00::1]/", "http://router/", "http://printer.local/", "http://intranet-app.example.com/x",
                "file:///etc/hosts", "ftp://example.com/x", "data:text/html,hi", "javascript:alert(1)", "https://user:pw@example.com/",
                "http://example.com/logout",
            ]
            for (index, target) in targets.enumerated() {
                let path = "/qa/hop/\(index)"
                fixtureServer.registerRoute(path) { _ in
                    .init(statusCode: 302, statusText: "Found", headers: ["Location": target], body: Data())
                }
                let result = await LinkFetcher.fetch(fixtureURL(path), userAgent: agent, timeout: 3)
                switch result {
                case .refused: break
                case .failed where !target.hasPrefix("http"):
                    break  // URLSession itself won't follow a redirect to file:, data: or javascript:
                default: XCTFail("A redirect to \(target) must be refused, got \(result)")
                }
                XCTAssertEqual(fixtureServer.requestCount(matchingPath: path), 1, "Only the redirecting page was requested")
            }
        }
        try await scenario("AdversarialLinksAIQAE2ETests.testLoopbackSwitchIsReadAtEveryHopNotOnlyAtTheStart") {
            resetLinksAI()
            fixtureServer.clearRequests()
            _ = try start()
            // The first request passes with loopback allowed; the answer is a redirect that arrives after the switch went off.
            fixtureServer.registerRoute("/qa/late-redirect") { _ in
                .init(statusCode: 302, statusText: "Found", headers: ["Location": "/pv/article"], body: Data(), delay: 0.6)
            }
            let fetch = Task { await LinkFetcher.fetch(self.fixtureURL("/qa/late-redirect"), userAgent: self.agent, timeout: 4) }
            _ = await fixtureServer.waitForRequest(matchingPath: "/qa/late-redirect", timeout: 3)
            LinkSafety.allowLoopbackForTests(false)
            let result = await fetch.value
            XCTAssertEqual(result, .refused(.localHost), "The hop is judged when it happens")
            XCTAssertEqual(fixtureServer.requestCount(matchingPath: "/pv/article"), 0)
        }
    }

    /// The fetch sends no cookie / authorization / referer / origin and stores nothing, a decoded-size bomb and a chunked answer without length are cut at the cap.
    ///
    /// Merged from: AdversarialLinksAIQAE2ETests.testFetchSendsNoCookieAuthorizationRefererOrOriginAndStoresNothing, AdversarialLinksAIQAE2ETests.testDecodedSizeBombIsCutAtTheCap, AdversarialLinksAIQAE2ETests.testChunkedAnswerWithoutLengthIsCutAtTheCap.
    /// Also guards: #747.
    func testNoCredentialsDecodedBombAndChunkedCap() async throws {
        try await scenario("AdversarialLinksAIQAE2ETests.testFetchSendsNoCookieAuthorizationRefererOrOriginAndStoresNothing") {
            resetLinksAI()
            fixtureServer.clearRequests()
            let controller = try start()
            // A page in the profile sets a cookie in the real web data store; one is also planted in the shared storage.
            fixtureServer.registerRoute("/qa/setcookie") { _ in
                .init(headers: ["Set-Cookie": "profilecookie=1; Path=/"], body: Data(Self.articleHTML(title: "Cookie Page").utf8))
            }
            let tab = try await openTabAndWait(fixtureURL("/qa/setcookie"))
            let store = try webView(of: tab).configuration.websiteDataStore.httpCookieStore
            let before = await store.allCookies().map { "\($0.name)=\($0.value)" }.sorted()
            XCTAssertTrue(before.contains("profilecookie=1"))
            let shared = HTTPCookieStorage.shared
            let planted = HTTPCookie(properties: [.name: "plantedcookie", .value: "1", .path: "/", .domain: "127.0.0.1"])!
            shared.setCookie(planted)
            defer { shared.deleteCookie(planted) }
            let sharedBefore = (shared.cookies ?? []).map(\.name).sorted()

            fixtureServer.registerRoute("/qa/fetched") { _ in
                .init(headers: ["Set-Cookie": "fetchcookie=1; Path=/", "WWW-Authenticate": "Basic realm=\"x\""],
                      body: Data(Self.articleHTML(title: "Fetched").utf8))
            }
            controller.previewFromMenu(fixtureURL("/qa/fetched"), tabID: nil)
            _ = await waitForPreviewCard(controller, state: "ready")
            let request = try XCTUnwrap(fixtureServer.recordedRequests.last { $0.path == "/qa/fetched" })
            for name in ["cookie", "authorization", "referer", "origin", "x-requested-with", "if-none-match", "if-modified-since", "proxy-authorization"] {
                XCTAssertNil(request.headers[name], "The fetch must not send \(name)")
            }
            XCTAssertEqual(request.headers["dnt"], "1")
            XCTAssertEqual(request.method, "GET")
            print("QA-HEADERS \(request.headers.keys.sorted())")
            let after = await store.allCookies().map { "\($0.name)=\($0.value)" }.sorted()
            XCTAssertEqual(after, before, "The profile's cookie store is untouched (no cookie set by the fetched page)")
            XCTAssertEqual((shared.cookies ?? []).map(\.name).sorted(), sharedBefore, "HTTPCookieStorage.shared is untouched")
            XCTAssertFalse((shared.cookies ?? []).contains { $0.name == "fetchcookie" })
            // The same through the fetcher with the planted cookie in the shared storage: still nothing sent.
            _ = await LinkFetcher.fetch(fixtureURL("/qa/fetched"), userAgent: agent, timeout: 3)
            let again = try XCTUnwrap(fixtureServer.recordedRequests.last { $0.path == "/qa/fetched" })
            XCTAssertNil(again.headers["cookie"])
            XCTAssertFalse((shared.cookies ?? []).contains { $0.name == "fetchcookie" })
        }
        try await scenario("AdversarialLinksAIQAE2ETests.testDecodedSizeBombIsCutAtTheCap") {
            resetLinksAI()
            fixtureServer.clearRequests()
            _ = try start()
            let gzip = try Self.gzip(ofZeros: 60 * 1024 * 1024)
            XCTAssertLessThan(gzip.count, 200_000, "A small answer on the wire")
            fixtureServer.registerRoute("/qa/bomb") { _ in
                .init(headers: ["Content-Encoding": "gzip"], body: gzip)
            }
            let started = Date()
            let result = await LinkFetcher.fetch(fixtureURL("/qa/bomb"), userAgent: agent, timeout: 5)
            let elapsed = Date().timeIntervalSince(started)
            guard case .page(let data, _, _, let truncated) = result else { return XCTFail("Expected a cut page, got \(result)") }
            XCTAssertLessThanOrEqual(data.count, LinkFetcher.maxBytes, "The cap applies to the decoded bytes")
            XCTAssertTrue(truncated)
            XCTAssertLessThan(elapsed, 4)
        }
        try await scenario("AdversarialLinksAIQAE2ETests.testChunkedAnswerWithoutLengthIsCutAtTheCap") {
            resetLinksAI()
            fixtureServer.clearRequests()
            _ = try start()
            let body = Data(Self.articleHTML(title: "Endless", paragraphs: 40_000).utf8)
            XCTAssertGreaterThan(body.count, 5_000_000)
            fixtureServer.registerRoute("/qa/endless") { _ in .init(body: body, omitsContentLength: true) }
            let result = await LinkFetcher.fetch(fixtureURL("/qa/endless"), userAgent: agent, timeout: 5)
            guard case .page(let data, _, _, let truncated) = result else { return XCTFail("\(result)") }
            XCTAssertLessThanOrEqual(data.count, LinkFetcher.maxBytes)
            XCTAssertTrue(truncated)
        }
    }

    /// A slow trickle ends at the overall timeout, non-HTML types are refused, meta refresh and script redirects are never followed or run.
    ///
    /// Merged from: AdversarialLinksAIQAE2ETests.testSlowTrickleEndsAtTheOverallTimeout, AdversarialLinksAIQAE2ETests.testNonHTMLTypesAreRefusedNotParsed, AdversarialLinksAIQAE2ETests.testMetaRefreshAndScriptRedirectsAreNeverFollowedOrRun.
    /// Also guards: #751.
    func testTrickleNonHTMLTypesAndMetaRefresh() async throws {
        try await scenario("AdversarialLinksAIQAE2ETests.testSlowTrickleEndsAtTheOverallTimeout") {
            resetLinksAI()
            fixtureServer.clearRequests()
            _ = try start()
            let body = Data(Self.articleHTML(title: "Trickle", paragraphs: 30).utf8)
            fixtureServer.registerRoute("/qa/trickle") { _ in .init(body: body, trickle: 30, chunks: 60) }
            let started = Date()
            let result = await LinkFetcher.fetch(fixtureURL("/qa/trickle"), userAgent: agent, timeout: 1.5)
            let elapsed = Date().timeIntervalSince(started)
            XCTAssertEqual(result, .failed("timedOut"), "A server that keeps sending slowly can't hold the fetch past the timeout")
            XCTAssertLessThan(elapsed, 4)
        }
        try await scenario("AdversarialLinksAIQAE2ETests.testNonHTMLTypesAreRefusedNotParsed") {
            resetLinksAI()
            fixtureServer.clearRequests()
            let controller = try start()
            let types = ["application/pdf", "application/octet-stream", "image/png", "image/svg+xml", "video/mp4", "application/json",
                         "application/zip", "audio/mpeg", "application/javascript", "font/woff2"]
            for (index, type) in types.enumerated() {
                let path = "/qa/type/\(index)"
                fixtureServer.registerRoute(path) { _ in .init(contentType: type, body: Data("%PDF-1.7 not html <p>text text text</p>".utf8)) }
                let result = await LinkFetcher.fetch(fixtureURL(path), userAgent: agent, timeout: 3)
                XCTAssertEqual(result, .unsupported, type)
            }
            for type in ["TEXT/HTML", "text/html; charset=utf-8", "application/xhtml+xml", "text/plain"] {
                let path = "/qa/ok/" + type.filter(\.isLetter)
                fixtureServer.registerRoute(path) { _ in .init(contentType: type, body: Data(Self.articleHTML(title: "Fine").utf8)) }
                let result = await LinkFetcher.fetch(fixtureURL(path), userAgent: agent, timeout: 3)
                guard case .page = result else { XCTFail("\(type): \(result)"); continue }
            }
            fixtureServer.registerRoute("/qa/404") { _ in .init(statusCode: 404, statusText: "Not Found", body: Data(Self.articleHTML(title: "Gone").utf8)) }
            let missing = await LinkFetcher.fetch(fixtureURL("/qa/404"), userAgent: agent, timeout: 3)
            XCTAssertEqual(missing, .failed("http404"), "An error page isn't summarised")
            controller.previewFromMenu(fixtureURL("/qa/type/0"), tabID: nil)
            let shown = await waitForPreviewCard(controller, state: "needsPeek")
            XCTAssertTrue(shown)
            XCTAssertTrue(fakeAI.requests.isEmpty)
        }
        try await scenario("AdversarialLinksAIQAE2ETests.testMetaRefreshAndScriptRedirectsAreNeverFollowedOrRun") {
            resetLinksAI()
            fixtureServer.clearRequests()
            let controller = try start()
            fixtureServer.registerRoute("/qa/never") { _ in .init(body: Data(Self.articleHTML(title: "Never").utf8)) }
            let never = fixtureURL("/qa/never").absoluteString
            let html = Self.articleHTML(title: "Redirecting", extra: "<script>location.href='\(never)';fetch('\(never)')</script><noscript><meta http-equiv=refresh content=\"0;url=\(never)\"></noscript>")
                .replacingOccurrences(of: "<head>", with: "<head><meta http-equiv=\"refresh\" content=\"0;url=\(never)\">")
            fixtureServer.registerRoute("/qa/refresh") { _ in .init(body: Data(html.utf8)) }
            controller.previewFromMenu(fixtureURL("/qa/refresh"), tabID: nil)
            let ready = await waitForPreviewCard(controller, state: "ready")
            XCTAssertTrue(ready)
            try await Task.sleep(for: .milliseconds(400))
            XCTAssertEqual(fixtureServer.requestCount(matchingPath: "/qa/never"), 0, "Neither a meta refresh nor script ever causes a second request")
            let text = try XCTUnwrap(fakeAI.requests.first?.untrusted.first { $0.label == "page text" }).text
            XCTAssertFalse(text.contains("location.href"), "Script text isn't page text")
        }
    }

    /// Hostile HTML shapes parse quickly and never crash, bad charsets / binary bodies, a huge single line parses off the main thread, a megabyte title still previews with a bounded title for the model.
    ///
    /// Merged from: AdversarialLinksAIQAE2ETests.testHostileHTMLShapesParseQuicklyAndNeverCrash, AdversarialLinksAIQAE2ETests.testBadCharsetsAndBinaryBodiesDoNotCrash, AdversarialLinksAIQAE2ETests.testAHugeSingleLineParsesOffTheMainThread, AdversarialLinksAIQAE2ETests.testAPageWithAMegabyteTitleStillPreviewsAndTheModelGetsABoundedTitle.
    /// Also guards: #714.
    func testHostileHTMLCharsetsHugeLineAndMegabyteTitle() async throws {
        try await scenario("AdversarialLinksAIQAE2ETests.testHostileHTMLShapesParseQuicklyAndNeverCrash") {
            resetLinksAI()
            fixtureServer.clearRequests()
            let mb = 2 * 1024 * 1024
            func repeating(_ unit: String, bytes: Int = mb) -> String { String(repeating: unit, count: bytes / max(1, unit.utf8.count)) }
            let shapes: [(String, String)] = [
                ("one 2 MB line", repeating("word ")),
                ("2 MB of <p>a</p>", repeating("<p>a</p>")),
                ("unclosed divs", repeating("<div>")),
                ("hidden nest", repeating("<div hidden>x")),
                ("unclosed attribute quotes", repeating("<a href=\"x ")),
                ("stray <", repeating("< ")),
                ("unclosed comment", "<!--" + repeating("x")),
                ("many comments", repeating("<!-- a -->")),
                ("<! without end", repeating("<!x ")),
                ("unclosed script", "<script>" + repeating("var a=1;")),
                ("many titles", repeating("<title>t</title>")),
                ("many unclosed titles", repeating("<title>")),
                ("huge meta attribute", "<meta name=\"description\" content=\"" + repeating("x") + "\">"),
                ("many metas", repeating("<meta name=\"description\" content=\"d\">")),
                ("entities", repeating("&amp;&#x41;&#0;&bogus;&")),
                ("ampersands", repeating("&")),
                ("unclosed head", "<html><head><title>x</title>" + repeating("<p>text text text text text text text text text text</p>")),
                ("deep nest of skip elements", repeating("<nav>")),
                ("attribute named like lookups", "<meta " + repeating("content ") + ">"),
                ("html tags with huge lang", "<html lang=\"" + repeating("e") + "\">"),
                ("bidi / control", repeating("\u{202E}a\u{0007}\u{200B}")),
                ("NUL bytes", repeating("a\u{0}b")),
                ("deep inline", repeating("<span>")),
                ("long names", "<" + repeating("a") + ">"),
            ]
            var slowest = ("", 0.0)
            // The shapes are parsed concurrently (each still timed on its own against the same 6 s budget; run one after
            // the other the 24 parses of 2 MB took 7 s of wall time in a Debug build).
            let measured = await withTaskGroup(of: (String, Double, Int, Int).self) { group in
                for (name, html) in shapes {
                    group.addTask {
                        let started = Date()
                        let page = HTMLTextExtractor.extract(html)
                        return (name, Date().timeIntervalSince(started), page.text.count, page.title.count)
                    }
                }
                var all: [(String, Double, Int, Int)] = []
                for await item in group { all.append(item) }
                return all
            }
            for (name, elapsed, textCount, titleCount) in measured {
                if elapsed > slowest.1 { slowest = (name, elapsed) }
                XCTAssertLessThan(elapsed, 6, "\(name) took \(elapsed) s")
                XCTAssertLessThanOrEqual(textCount, HTMLTextExtractor.maxCharacters, name)
                XCTAssertLessThanOrEqual(titleCount, 5000, name)
            }
            print("QA-PARSE slowest shape: \(slowest.0) \(String(format: "%.2f", slowest.1)) s")
        }
        try await scenario("AdversarialLinksAIQAE2ETests.testBadCharsetsAndBinaryBodiesDoNotCrash") {
            resetLinksAI()
            fixtureServer.clearRequests()
            var generator = SystemRandomNumberGenerator()
            let html = Self.articleHTML(title: "Café ünïcode")
            let utf16 = html.data(using: .utf16)!
            let latin1 = html.data(using: .isoLatin1, allowLossyConversion: true)!
            let random = Data((0..<200_000).map { _ in UInt8.random(in: 0...255, using: &generator) })
            let cases: [(String, Data, String?)] = [
                ("bogus charset", Data(html.utf8), "text/html; charset=bogus-9999"),
                ("empty charset", Data(html.utf8), "text/html; charset="),
                ("quoted charset", Data(html.utf8), "text/html; charset=\"utf-8\""),
                ("utf-16 label on utf-8 bytes", Data(html.utf8), "text/html; charset=utf-16"),
                ("utf-16 data, no label", utf16, "text/html"),
                ("latin1 data, utf-8 label", latin1, "text/html; charset=utf-8"),
                ("shift_jis label on ascii", Data(html.utf8), "text/html; charset=shift_jis"),
                ("random bytes", random, "text/html"),
                ("random bytes, utf-16", random, "text/html; charset=utf-16"),
                ("nil type, random", random, nil),
                ("meta charset junk", Data("<meta charset=\"\u{0}\u{1}\"><p>hello</p>".utf8), nil),
                ("empty", Data(), "text/html"),
                ("a lone <", Data("<".utf8), "text/html"),
            ]
            for (name, data, type) in cases {
                let page = await Task.detached { HTMLTextExtractor.extract(data, contentType: type) }.value
                XCTAssertLessThanOrEqual(page.text.count, HTMLTextExtractor.maxCharacters, name)
            }
            let good = HTMLTextExtractor.extract(Data(html.utf8), contentType: "text/html; charset=utf-8")
            XCTAssertFalse(good.isThin)
            XCTAssertTrue(good.title.contains("Café"))
        }
        try await scenario("AdversarialLinksAIQAE2ETests.testAHugeSingleLineParsesOffTheMainThread") {
            resetLinksAI()
            fixtureServer.clearRequests()
            let controller = try start()
            let line = (0..<22_000).map { "<p>garden number \($0) " + String(repeating: "bed ", count: 18) + "</p>" }.joined()
            XCTAssertGreaterThan(line.utf8.count, 1_900_000)
            fixtureServer.registerRoute("/qa/oneline") { _ in .init(body: Data(("<html><head><title>One line</title></head><body><article>" + line + "</article></body></html>").utf8)) }
            var longest: TimeInterval = 0
            let ticker = Task { @MainActor in
                var last = ContinuousClock.now
                while !Task.isCancelled {
                    try? await Task.sleep(for: .milliseconds(5))
                    let now = ContinuousClock.now
                    let gap = (now - last).components.seconds.asDouble + Double((now - last).components.attoseconds) / 1e18
                    longest = max(longest, gap)
                    last = now
                }
            }
            controller.previewFromMenu(fixtureURL("/qa/oneline"), tabID: nil)
            let ready = await waitForPreviewCard(controller, state: "ready", timeout: 15)
            ticker.cancel()
            XCTAssertTrue(ready, "\(String(describing: controller.card?.accessibilityValue()))")
            print("QA-MAINTHREAD longest main-actor gap during a 1.5 MB preview: \(String(format: "%.0f", longest * 1000)) ms")
            XCTAssertLessThan(longest, 0.35, "Fetch, parse and model call never block the main thread")
        }
        try await scenario("AdversarialLinksAIQAE2ETests.testAPageWithAMegabyteTitleStillPreviewsAndTheModelGetsABoundedTitle") {
            resetLinksAI()
            fixtureServer.clearRequests()
            let controller = try start()
            let title = String(repeating: "Gardens ", count: 120_000)   // ~1 MB, inside the 2 MB cap with room for the article
            let page = Self.articleHTML(title: "x").replacingOccurrences(of: "<title>x</title>", with: "<title>\(title)</title>")
            fixtureServer.registerRoute("/qa/bigtitle") { _ in .init(body: Data(page.utf8)) }
            controller.previewFromMenu(fixtureURL("/qa/bigtitle"), tabID: nil)
            let ready = await waitForPreviewCard(controller, state: "ready")
            XCTAssertTrue(ready, "\(String(describing: controller.card?.accessibilityValue()))")
            let request = try XCTUnwrap(fakeAI.requests.first)
            let sentTitle = try XCTUnwrap(request.untrusted.first { $0.label == "page title" }).text
            XCTAssertLessThanOrEqual(sentTitle.count, HTMLTextExtractor.maxTitleCharacters, "The title the model sees is bounded")
            let text = try XCTUnwrap(request.untrusted.first { $0.label == "page text" }).text
            XCTAssertTrue(text.contains("community gardens"), "The page text wasn't starved by the title")
        }
    }

    /// Rapid shift-hover across many links runs only the last preview, the pointer moving straight to another link closes the old card (or replaces it with shift held).
    ///
    /// Merged from: AdversarialLinksAIQAE2ETests.testRapidShiftHoverAcrossManyLinksRunsOnlyTheLastPreview, AdversarialLinksAIQAE2ETests.testPointerMovingStraightToAnotherLinkClosesTheOldCard, AdversarialLinksAIQAE2ETests.testPointerMovingStraightToAnotherLinkWithShiftHeldReplacesTheCard.
    /// Also guards: #749.
    func testRapidShiftHoverAndPointerMovingBetweenLinks() async throws {
        try await scenario("AdversarialLinksAIQAE2ETests.testRapidShiftHoverAcrossManyLinksRunsOnlyTheLastPreview") {
            resetLinksAI()
            fixtureServer.clearRequests()
            let controller = try start()
            for index in 0..<10 {
                fixtureServer.registerRoute("/qa/many/\(index)") { _ in .init(body: Data(Self.articleHTML(title: "Many \(index)").utf8), delay: 1) }  // the ten hovers below take milliseconds: 1 s is plenty for every earlier preview to still be unfinished (was 3 s)
            }
            let id = UUID()
            for index in 0..<10 {
                controller.linkHover(fixtureURL("/qa/many/\(index)"), flags: [.shift], tabID: id)
                XCTAssertTrue(controller.isHoverPending)
                controller.fireHoverTimer()
                XCTAssertEqual(controller.card?.url, fixtureURL("/qa/many/\(index)"))
            }
            XCTAssertEqual(controller.startedCount, 10)
            XCTAssertEqual(controller.cancelledCount, 9, "Every earlier unfinished preview was cancelled when the pointer moved on")
            let ready = await waitForPreviewCard(controller, state: "ready", timeout: 10)
            XCTAssertTrue(ready)
            XCTAssertEqual(fakeAI.requests.count, 1, "Only the last link reached the model")
            XCTAssertEqual(controller.card?.url, fixtureURL("/qa/many/9"))
            controller.dismiss()
            XCTAssertFalse(controller.isHoverPending)
            XCTAssertFalse(controller.isClosePending)
        }
        try await scenario("AdversarialLinksAIQAE2ETests.testPointerMovingStraightToAnotherLinkClosesTheOldCard") {
            resetLinksAI()
            fixtureServer.clearRequests()
            let controller = try start()
            let id = UUID()
            controller.linkHover(fixtureURL("/pv/article"), flags: [.shift], tabID: id)
            controller.fireHoverTimer()
            let ready = await waitForPreviewCard(controller, state: "ready")
            XCTAssertTrue(ready)
            // No gap between the two links, ⇧ released: nothing for the second link, and the first card must not linger.
            controller.linkHover(fixtureURL("/pv/inject"), flags: [], tabID: id)
            XCTAssertTrue(controller.isClosePending, "The card of a link the pointer left has a close delay")
            controller.fireCloseTimer()
            XCTAssertNil(controller.card)
            XCTAssertFalse(controller.isClosePending)
            XCTAssertFalse(controller.isHoverPending)
        }
        try await scenario("AdversarialLinksAIQAE2ETests.testPointerMovingStraightToAnotherLinkWithShiftHeldReplacesTheCard") {
            resetLinksAI()
            fixtureServer.clearRequests()
            let controller = try start()
            let id = UUID()
            controller.linkHover(fixtureURL("/pv/article"), flags: [.shift], tabID: id)
            controller.fireHoverTimer()
            _ = await waitForPreviewCard(controller, state: "ready")
            controller.linkHover(fixtureURL("/pv/inject"), flags: [.shift], tabID: id)
            XCTAssertTrue(controller.isHoverPending)
            controller.fireHoverTimer()
            XCTAssertEqual(controller.card?.url, fixtureURL("/pv/inject"))
            controller.fireCloseTimer()
            XCTAssertNotNil(controller.card, "The new link's card isn't closed by the old link's close delay")
            controller.dismiss()
            XCTAssertFalse(controller.isClosePending)
        }
    }

    /// Only web links to other pages are previewed, a real modifier key event arms and disarms, hover inside a Peek does nothing, the card closes on Esc / tab gone and leaves no timers.
    ///
    /// Merged from: AdversarialLinksAIQAE2ETests.testOnlyWebLinksToOtherPagesArePreviewed, AdversarialLinksAIQAE2ETests.testRealModifierKeyEventOnTheWebViewArmsAndDisarmsThePreview, AdversarialLinksAIQAE2ETests.testHoverInsideAPeekDoesNothing, AdversarialLinksAIQAE2ETests.testCardClosesOnEscAndWhenItsTabGoesAndLeavesNoTimersBehind.
    func testWebLinksRealModifierKeysPeekAndCardTimers() async throws {
        try await scenario("AdversarialLinksAIQAE2ETests.testOnlyWebLinksToOtherPagesArePreviewed") {
            resetLinksAI()
            fixtureServer.clearRequests()
            let controller = try start()
            let tab = try await openTabAndWait(fixtureURL("/page-a?title=Hover"))
            let itemID = tab.id
            for string in ["javascript:alert(1)", "data:text/html,hi", "mailto:a@example.com", "blob:https://example.com/abc",
                           "tel:+15555550100", "ftp://example.com/x", "file:///etc/hosts", "about:blank"] {
                controller.linkHover(URL(string: string)!, flags: [.shift], tabID: itemID)
                XCTAssertFalse(controller.isHoverPending, string)
                XCTAssertNil(controller.hoveredURL, string)
            }
            // A link to the very page the tab shows (an in-page anchor) has nothing to preview.
            controller.linkHover(URL(string: fixtureURL("/page-a?title=Hover").absoluteString + "#section")!, flags: [.shift], tabID: itemID)
            XCTAssertFalse(controller.isHoverPending, "An in-page #anchor link isn't previewed")
            XCTAssertNil(controller.hoveredURL)
            controller.linkHover(fixtureURL("/pv/article"), flags: [.shift], tabID: itemID)
            XCTAssertTrue(controller.isHoverPending, "A link to another page is")
            controller.linkLeft()
            XCTAssertFalse(controller.isHoverPending)
            XCTAssertEqual(fixtureServer.requestCount(matchingPath: "/pv/article"), 0)
        }
        try await scenario("AdversarialLinksAIQAE2ETests.testRealModifierKeyEventOnTheWebViewArmsAndDisarmsThePreview") {
            resetLinksAI()
            fixtureServer.clearRequests()
            let controller = try start()
            let tab = try await openTabAndWait(fixtureURL("/page-a?title=Hover"))
            let webTab = try XCTUnwrap(tab as? WebKitTab)
            let view = try XCTUnwrap(webTab.webView)
            let window = try XCTUnwrap(view.window)
            func flags(_ flags: NSEvent.ModifierFlags, keyCode: UInt16) -> NSEvent {
                NSEvent.keyEvent(with: .flagsChanged, location: .zero, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime,
                                 windowNumber: window.windowNumber, context: nil, characters: "", charactersIgnoringModifiers: "",
                                 isARepeat: false, keyCode: keyCode)!
            }
            webTab.handleLinkHover(url: fixtureURL("/pv/article"), flags: [])
            XCTAssertFalse(controller.isHoverPending, "Pointer on the link, no ⇧")
            view.flagsChanged(with: flags([.shift], keyCode: 56))
            XCTAssertTrue(controller.isHoverPending, "⇧ pressed while resting arms the delay")
            view.flagsChanged(with: flags([], keyCode: 56))
            XCTAssertFalse(controller.isHoverPending, "⇧ released before the delay disarms it")
            view.flagsChanged(with: flags([.shift, .option], keyCode: 58))
            XCTAssertFalse(controller.isHoverPending, "⇧⌥ isn't the gesture")
            webTab.handleLinkHover(url: nil, flags: [.shift])
            XCTAssertNil(controller.hoveredURL)
            XCTAssertEqual(fixtureServer.requestCount(matchingPath: "/pv/article"), 0)
        }
        try await scenario("AdversarialLinksAIQAE2ETests.testHoverInsideAPeekDoesNothing") {
            resetLinksAI()
            fixtureServer.clearRequests()
            let controller = try start()
            _ = try await openTabAndWait(fixtureURL("/page-a?title=Hover"))
            try browser.showPeek(fixtureURL("/page-b?title=Peeked"), from: nil)
            let peek = try XCTUnwrap(browser.peek)
            let webTab = try XCTUnwrap(peek.tab as? WebKitTab)
            webTab.handleLinkHover(url: fixtureURL("/pv/article"), flags: [.shift])
            XCTAssertNil(controller.hoveredURL)
            XCTAssertFalse(controller.isHoverPending)
            XCTAssertNil(controller.card)
            XCTAssertEqual(fixtureServer.requestCount(matchingPath: "/pv/article"), 0)
            XCTAssertEqual(controller.startedCount, 0)
        }
        try await scenario("AdversarialLinksAIQAE2ETests.testCardClosesOnEscAndWhenItsTabGoesAndLeavesNoTimersBehind") {
            resetLinksAI()
            fixtureServer.clearRequests()
            let controller = try start()
            let tab = try await openTabAndWait(fixtureURL("/page-a?title=Hover"))
            let window = try XCTUnwrap(browser.window)
            controller.linkHover(fixtureURL("/pv/article"), flags: [.shift], tabID: tab.id)
            controller.fireHoverTimer()
            let ready = await waitForPreviewCard(controller, state: "ready")
            XCTAssertTrue(ready)
            driver.pressKey("\u{1b}", keyCode: 53, in: window)
            XCTAssertNil(controller.card, "Esc closes it")
            XCTAssertFalse(controller.isHoverPending)
            XCTAssertFalse(controller.isClosePending)
            // Its tab goes while the card is up.
            controller.linkHover(fixtureURL("/pv/article"), flags: [.shift], tabID: tab.id)
            controller.fireHoverTimer()
            _ = await waitForPreviewCard(controller, state: "ready")
            try browser.closeTab(id: tab.id)
            _ = await waitUntil { controller.card == nil }
            XCTAssertNil(controller.card, "A card whose tab closed goes with it")
            XCTAssertFalse(controller.isHoverPending)
            XCTAssertFalse(controller.isClosePending)
            XCTAssertEqual(controller.shownCount, controller.closedCount)
        }
    }

    /// Ask questions are encoded and capped, custom templates validated against tricky shapes, the Ask row is never first even for a provider name or site-search keyword.
    ///
    /// Merged from: AdversarialLinksAIQAE2ETests.testAskQuestionsAreEncodedAndCapped, AdversarialLinksAIQAE2ETests.testCustomTemplatesAreValidatedAgainstTrickyShapes, AdversarialLinksAIQAE2ETests.testAskRowIsNeverFirstEvenWhenTheTextIsAProviderNameOrASiteSearchKeyword.
    /// Also guards: #752.
    func testAskEncodingTemplatesAndRowOrder() async throws {
        try await scenario("AdversarialLinksAIQAE2ETests.testAskQuestionsAreEncodedAndCapped") {
            resetLinksAI()
            fixtureServer.clearRequests()
            let questions = [
                "1+1=2", "a&b=c#frag?x=1", "100% sure", "50%25", "line one\nline two", "tab\there", "emoji 🌱🚲 and 日本語", "../../etc/passwd",
                "https://evil.example/?x=1", "a b", "\u{202E}rtl", "quote\"s and 'apostrophes'", "<script>alert(1)</script>", "%s", "%",
            ]
            for question in questions {
                guard let destination = AskAI.destination(for: question, provider: .chatGPT, customTemplate: "") else { XCTFail(question); continue }
                XCTAssertFalse(destination.needsPaste, question)
                let components = URLComponents(url: destination.url, resolvingAgainstBaseURL: false)
                XCTAssertEqual(components?.host, "chatgpt.com", question)
                XCTAssertEqual(components?.queryItems?.count, 1, question)
                XCTAssertNil(components?.fragment, question)
                XCTAssertEqual(components?.queryItems?.first?.value, question.trimmingCharacters(in: .whitespacesAndNewlines), question)
                let raw = destination.url.absoluteString
                XCTAssertFalse(raw.contains("+"), "A literal + would be read as a space by servers: \(question)")
                XCTAssertFalse(raw.contains("\n"), question)
            }
            XCTAssertTrue(AskAI.destination(for: "1+1", provider: .chatGPT, customTemplate: "")!.url.absoluteString.hasSuffix("1%2B1"))
            // The caps: 2,000 characters in the address, more is cut for the Copy card (and says so); emoji make long addresses.
            let exact = String(repeating: "q", count: AskAI.maxQuestionLength)
            XCTAssertEqual(AskAI.destination(for: exact, provider: .claude, customTemplate: "")?.needsPaste, false)
            let over = AskAI.destination(for: exact + "q", provider: .claude, customTemplate: "")
            XCTAssertEqual(over?.needsPaste, true)
            XCTAssertEqual(over?.wasShortened, true)
            XCTAssertEqual(over?.question.count, AskAI.maxQuestionLength)
            XCTAssertNil(over?.url.query, "A question that doesn't fit goes nowhere in the address")
            let huge = AskAI.destination(for: String(repeating: "x", count: 5000), provider: .chatGPT, customTemplate: "")
            XCTAssertEqual(huge?.needsPaste, true)
            XCTAssertEqual(huge?.wasShortened, true)
            let emoji = AskAI.destination(for: String(repeating: "🌱", count: 1500), provider: .chatGPT, customTemplate: "")
            XCTAssertEqual(emoji?.needsPaste, true, "1,500 emoji would make a 18,000-character address")
            XCTAssertEqual(emoji?.wasShortened, false, "Nothing was cut: the whole question is on the card")
            XCTAssertEqual(emoji?.question.count, 1500)
            XCTAssertLessThanOrEqual(AskAI.destination(for: String(repeating: "é", count: 1900), provider: .chatGPT, customTemplate: "")?.url.absoluteString.count ?? 0,
                                     AskAI.maxAddressLength)
        }
        try await scenario("AdversarialLinksAIQAE2ETests.testCustomTemplatesAreValidatedAgainstTrickyShapes") {
            resetLinksAI()
            fixtureServer.clearRequests()
            let bad = [
                "javascript:alert(%s)", "file:///tmp/%s", "ftp://x.example/?q=%s", "https://x.example/", "https://%s.example/", "https://x.example%s/",
                "https://user:%s@x.example/", "https://%s:pw@x.example/", "https://x.example/?q=%%s", "https://x.example/?q=%zz%s", "https://x.example/?q=%s&r=100%",
                "//x.example/?q=%s", "x.example/?q=%s", "https:///?q=%s", "https://x.example:%s/", "https:// x.example/?q=%s",
                "https://x.example/?q=%s" + String(repeating: "a", count: 3000),
            ]
            for template in bad {
                XCTAssertNotNil(AereSettings.shared.setAskCustomTemplate(template), "\(template.prefix(60)) must be refused")
                XCTAssertEqual(AereSettings.shared.askCustomTemplate, "", "A refused template is never saved")
                XCTAssertNil(AskAI.destination(for: "question", provider: .custom, customTemplate: template), "\(template.prefix(60)) gives no row")
            }
            for template in ["https://x.example/?q=%s", "http://x.example:8080/a/%s", "https://x.example/#%s", "HTTPS://X.EXAMPLE/?q=%s", "https://x.example/ask?q=%s&lang=en"] {
                XCTAssertNil(AereSettings.shared.setAskCustomTemplate(template), template)
                let destination = AskAI.destination(for: "a&b/../c d", provider: .custom, customTemplate: template)
                XCTAssertNotNil(destination, template)
                XCTAssertEqual(destination?.url.host(percentEncoded: false)?.lowercased(), "x.example", "The question can't change the host: \(template)")
            }
            XCTAssertNil(AereSettings.shared.setAskCustomTemplate(""), "Empty clears it")
            XCTAssertEqual(AereSettings.shared.askCustomTemplate, "")
        }
        try await scenario("AdversarialLinksAIQAE2ETests.testAskRowIsNeverFirstEvenWhenTheTextIsAProviderNameOrASiteSearchKeyword") {
            resetLinksAI()
            fixtureServer.clearRequests()
            let window = relaunchSession(storageID: nil, arguments: light)
            XCTAssertNil(AereSettings.shared.setAskCustomTemplate(fixtureServer.primaryBaseURL.absoluteString + "/ask?q=%s"))
            AereSettings.shared.setAskProvider(.custom)
            fixtureServer.registerRoute("/ask") { _ in .init(body: Data("<html><title>Ask</title><body>a</body></html>".utf8)) }
            let keyword = try XCTUnwrap(AereSettings.shared.siteSearch.engines.first?.keyword)
            for text in ["chatgpt", "ChatGPT", "claude", "ask", "Ask Claude", keyword, "boosts", "history", "new tab", "what is a tab", "settings"] {
                let rows = try await commandBarRows(for: text, window: window)
                if let index = rows.firstIndex(where: { $0.kind == "askAI" }) {
                    XCTAssertGreaterThan(index, 0, "\(text): the Ask row is never first")
                } else {
                    XCTFail("\(text): expected an Ask row")
                }
                try browser.commandBar.dismiss()
                _ = await waitUntil { self.commandBarPanel() == nil }
            }
            XCTAssertEqual(fixtureServer.requestCount(matchingPath: "/ask"), 0)
        }
    }

    /// Return without choosing the Ask row sends nothing, the row is off for empty text / addresses and works with AI off (copy card says when cut), Ask settings persist across a relaunch.
    ///
    /// Merged from: AdversarialLinksAIQAE2ETests.testReturnWithoutChoosingTheAskRowSendsNoQuestionToTheProvider, AdversarialLinksAIQAE2ETests.testAskRowIsOffForEmptyTextAndAddressesAndWorksWithAIOffAndTheCopyCardSaysWhenCut, AdversarialLinksAIQAE2ETests.testAskSettingsPersistAcrossARelaunch.
    /// Also guards: #759.
    func testAskReturnRowVisibilityAndSettingsPersist() async throws {
        try await scenario("AdversarialLinksAIQAE2ETests.testReturnWithoutChoosingTheAskRowSendsNoQuestionToTheProvider") {
            resetLinksAI()
            fixtureServer.clearRequests()
            let window = relaunchSession(storageID: nil, arguments: light)
            fixtureServer.registerRoute("/ask") { _ in .init(body: Data("<html><title>Ask</title></html>".utf8)) }
            fixtureServer.registerRoute("/search") { _ in .init(body: Data("<html><title>Search results</title></html>".utf8)) }
            XCTAssertNil(AereSettings.shared.setAskCustomTemplate(fixtureServer.primaryBaseURL.absoluteString + "/ask?q=%s"))
            AereSettings.shared.setAskProvider(.custom)
            _ = try await commandBarRows(for: "secret plans for tomorrow", window: window, waitFor: "askAI")
            try commandBarCommand(#selector(NSResponder.insertNewline(_:)))
            let searched = await fixtureServer.waitForRequest(matchingPath: "/search", timeout: 8)
            XCTAssertTrue(searched, "Return does what it did before the Ask row existed")
            XCTAssertEqual(fixtureServer.requestCount(matchingPath: "/ask"), 0, "The question went nowhere near the provider")
        }
        try await scenario("AdversarialLinksAIQAE2ETests.testAskRowIsOffForEmptyTextAndAddressesAndWorksWithAIOffAndTheCopyCardSaysWhenCut") {
            resetLinksAI()
            fixtureServer.clearRequests()
            let window = relaunchSession(storageID: nil, arguments: light)
            XCTAssertFalse(AereSettings.shared.aiEnabled)
            AereSettings.shared.setAskProvider(.gemini)
            var rows = try await commandBarRows(for: "how do tabs work", window: window, waitFor: "askAI")
            XCTAssertTrue(rows.contains { $0.kind == "askAI" }, "The master switch doesn't gate it: it isn't on-device AI")
            let ask = try XCTUnwrap(try browser.commandBar.suggestions.first { $0.kind == .askAI })
            XCTAssertEqual(ask.subtitle, "Ask Gemini")
            try browser.commandBar.dismiss()
            rows = try await commandBarRowsExpectingNone(for: "   ", window: window)
            XCTAssertFalse(rows.contains { $0.kind == "askAI" })
            // The Copy card for a question longer than the cap says it was shortened.
            let destination = try XCTUnwrap(AskAI.destination(for: String(repeating: "word ", count: 600), provider: .gemini, customTemplate: ""))
            XCTAssertTrue(destination.wasShortened)
            try browser.showAskCopyCard(destination)
            let hint = try XCTUnwrap(browser.askCopyCard).subviews.compactMap { $0 as? NSTextField }.map(\.stringValue)
            XCTAssertTrue(hint.contains { $0.contains("Shortened") }, "\(hint)")
            try browser.dismissAskCopyCard()
        }
        try await scenario("AdversarialLinksAIQAE2ETests.testAskSettingsPersistAcrossARelaunch") {
            resetLinksAI()
            fixtureServer.clearRequests()
            let storage = UUID()
            relaunchSession(storageID: storage, arguments: light)
            XCTAssertNil(AereSettings.shared.setAskCustomTemplate("https://ask.example/chat?q=%s"))
            AereSettings.shared.setAskProvider(.custom)
            relaunchSession(storageID: storage, arguments: light)
            XCTAssertEqual(AereSettings.shared.askProvider, .custom)
            XCTAssertEqual(AereSettings.shared.askCustomTemplate, "https://ask.example/chat?q=%s")
            AereSettings.shared.setAskProvider(.none)
            relaunchSession(storageID: storage, arguments: light)
            XCTAssertEqual(AereSettings.shared.askProvider, .none, "None removes the key")
            XCTAssertNil(AereSettings.shared.askDestination(for: "anything"))
            teardownSession(removeStorage: true)
        }
    }

    /// A range clear removes only the pages in the range and their vectors, a vector is never written for a page without a history row.
    ///
    /// Merged from: AdversarialLinksAIQAE2ETests.testARangeClearRemovesOnlyThePagesInTheRangeAndTheirVectors, AdversarialLinksAIQAE2ETests.testAVectorIsNeverWrittenForAPageWithoutAHistoryRow.
    /// Also guards: #755.
    func testRangeClearAndVectorWithoutHistoryRow() async throws {
        try await scenario("AdversarialLinksAIQAE2ETests.testARangeClearRemovesOnlyThePagesInTheRangeAndTheirVectors") {
            resetLinksAI()
            fixtureServer.clearRequests()
            _ = startHistory()
            let store = try store
            let profile = try profileID
            let workspace = try self.workspace
            let index = try XCTUnwrap(workspace.historyIndex)
            let now = Date()
            let pages: [(String, TimeInterval)] = [("old", -3 * 3600), ("recent", -1800), ("fresh", -300)]
            var urls: [URL] = []
            for (name, offset) in pages {
                let url = URL(string: "https://example.com/\(name)-page")!
                store.recordVisit(profileID: profile, url: url, title: "Bike \(name) page", at: now.addingTimeInterval(offset))
                index.noteVisit(profileID: profile, url: url, title: "Bike \(name) page", tab: nil, itemID: nil)
                urls.append(url)
            }
            let indexed = try await waitForVectorCount(3)
            XCTAssertTrue(indexed)
            // "Last hour" through Clear Browsing Data.
            await workspace.clearBrowsingData(profileID: profile, since: now.addingTimeInterval(-3600), history: true, siteData: false, cache: false)
            let oldInfo = await store.pageVectorInfo(profileID: profile, url: urls[0])
            XCTAssertNotNil(oldInfo, "The old page and its vector stay")
            for url in urls.dropFirst() {
                let info = await store.pageVectorInfo(profileID: profile, url: url)
                XCTAssertNil(info, "\(url) was inside the hour")
            }
            let remaining = await store.pageVectorCount(profileID: profile)
            XCTAssertEqual(remaining, 1)
            let rows = await workspace.historyEntries(profileID: profile, text: "", limit: 20)
            XCTAssertEqual(rows.map(\.url), [urls[0]], "History and index agree")
            // A page visited long ago and again just now is one row (its latest visit): the range clear takes it, and its vector.
            let again = URL(string: "https://example.com/revisited")!
            store.recordVisit(profileID: profile, url: again, title: "Bike revisited", at: now.addingTimeInterval(-5 * 3600))
            store.recordVisit(profileID: profile, url: again, title: "Bike revisited", at: now.addingTimeInterval(-60))
            index.noteVisit(profileID: profile, url: again, title: "Bike revisited", tab: nil, itemID: nil)
            _ = await waitUntilAsync { await store.pageVectorInfo(profileID: profile, url: again) != nil }
            await workspace.clearBrowsingData(profileID: profile, since: now.addingTimeInterval(-3600), history: true, siteData: false, cache: false)
            let gone = await store.pageVectorInfo(profileID: profile, url: again)
            XCTAssertNil(gone)
            // One row's delete (the History card ×) and a host delete take their vectors too.
            _ = await workspace.deleteHistory(profileID: profile, urls: [urls[0]])
            let last = await store.pageVectorCount(profileID: profile)
            XCTAssertEqual(last, 0)
        }
        try await scenario("AdversarialLinksAIQAE2ETests.testAVectorIsNeverWrittenForAPageWithoutAHistoryRow") {
            resetLinksAI()
            fixtureServer.clearRequests()
            _ = startHistory()
            let store = try store
            let profile = try profileID
            let url = URL(string: "https://example.com/cleared-meanwhile")!
            store.upsertPageVector(profileID: profile, url: url, model: "m", titleHash: 1, hasText: false, vector: VectorMath.encode([1, 0]))
            try await Task.sleep(for: .milliseconds(200))
            let count = await store.pageVectorCount(profileID: profile)
            XCTAssertEqual(count, 0, "An embed that finishes after the history was cleared writes nothing")
            // And a text vector is never replaced by a later title-only one.
            store.recordVisit(profileID: profile, url: url, title: "Bike")
            store.upsertPageVector(profileID: profile, url: url, model: "m", titleHash: 2, hasText: true, vector: VectorMath.encode([1, 0]))
            store.upsertPageVector(profileID: profile, url: url, model: "m", titleHash: 3, hasText: false, vector: VectorMath.encode([0, 1]))
            let info = await waitForInfo(store, profile, url) { $0.hasText }
            XCTAssertEqual(info?.hasText, true)
            XCTAssertEqual(info?.titleHash, 2)
        }
    }

    /// Switching away and back before the dwell does not count, closing a tab ends its dwell wait, no dwell wait without the page-text switch or with AI off.
    ///
    /// Merged from: AdversarialLinksAIQAE2ETests.testSwitchingAwayAndBackBeforeTheDwellEndsDoesNotCountAsStayingOnThePage, AdversarialLinksAIQAE2ETests.testClosingATabEndsItsDwellWaitAndAPageLoadedInTheBackgroundStartsNone, AdversarialLinksAIQAE2ETests.testNoDwellWaitWithoutThePageTextSwitchOrWithAIOff.
    /// Also guards: #714, #757.
    func testDwellSwitchingClosingTabsAndNoDwellWait() async throws {
        try await scenario("AdversarialLinksAIQAE2ETests.testSwitchingAwayAndBackBeforeTheDwellEndsDoesNotCountAsStayingOnThePage") {
            resetLinksAI()
            fixtureServer.clearRequests()
            let embedder = startHistory(pageText: true, dwell: 1.2)
            let article = fixtureURL("/pv/article")
            let tab = try await openTabAndWait(article)
            let index = try XCTUnwrap(workspace.historyIndex)
            XCTAssertEqual(index.pendingDwellCount, 1, "One dwell wait for the page on screen")
            let other = try await openTabAndWait(fixtureURL("/page-a?title=Other"))  // article leaves the screen at ~0.1 s
            XCTAssertFalse(index.isWaiting(itemID: tab.id), "Switching away ends the article's wait at once (no timer left running)")
            XCTAssertEqual(index.pendingDwellCount, 1, "Only the page now on screen waits")
            try browser.selectTab(id: tab.id)                                       // and comes back well before 1.2 s
            try await Task.sleep(for: .seconds(2))
            let info = await (try store).pageVectorInfo(profileID: try profileID, url: article)
            XCTAssertEqual(info?.hasText, false, "Staying 20 s means 20 s in a row on screen, not 20 s since the load")
            XCTAssertFalse(embedder.embeddedTexts.contains { $0.contains("community gardens") })
            XCTAssertEqual(index.textIndexedCount, 0)
            _ = other
        }
        try await scenario("AdversarialLinksAIQAE2ETests.testClosingATabEndsItsDwellWaitAndAPageLoadedInTheBackgroundStartsNone") {
            resetLinksAI()
            fixtureServer.clearRequests()
            _ = startHistory(pageText: true, dwell: 30)
            let tab = try await openTabAndWait(fixtureURL("/pv/article"))
            let index = try XCTUnwrap(workspace.historyIndex)
            XCTAssertEqual(index.pendingDwellCount, 1)
            _ = try await openTabAndWait(fixtureURL("/page-a?title=Front"))
            XCTAssertEqual(index.pendingDwellCount, 1, "Only the page left behind lost its wait; the new one has its own")
            try browser.closeTab(id: tab.id)
            let latest = try await openTabAndWait(fixtureURL("/pv/inject"))
            _ = latest
            // Everything but the page on screen has no wait.
            XCTAssertEqual(index.pendingDwellCount, 1)
            try browser.closeTab(id: latest.id)
            _ = await waitUntil { index.pendingDwellCount == 0 }
            XCTAssertEqual(index.pendingDwellCount, 0, "No timers left when nothing is shown for it")
        }
        try await scenario("AdversarialLinksAIQAE2ETests.testNoDwellWaitWithoutThePageTextSwitchOrWithAIOff") {
            resetLinksAI()
            fixtureServer.clearRequests()
            _ = startHistory(pageText: false)
            _ = try await openTabAndWait(fixtureURL("/pv/article"))
            var index = try XCTUnwrap(workspace.historyIndex)
            XCTAssertEqual(index.dwellScheduledCount, 0, "Page text off: no wait is ever armed")
            XCTAssertEqual(index.pendingDwellCount, 0)
            _ = await waitUntilAsync { await (try? self.store.pageVectorCount()) ?? 0 >= 1 }
            // AI off: nothing at all.
            _ = startHistory(storage: UUID(), pageText: true, ai: false)
            _ = try await openTabAndWait(fixtureURL("/pv/article"))
            index = try XCTUnwrap(workspace.historyIndex)
            try await Task.sleep(for: .milliseconds(600))
            XCTAssertEqual(index.dwellScheduledCount, 0)
            XCTAssertEqual(index.titleIndexedCount, 0)
            let count = await (try store).pageVectorCount()
            XCTAssertEqual(count, 0, "AI off indexes nothing")
        }
    }

    /// Low Power Mode and a hot Mac block page text but not titles.
    ///
    /// Merged from: AdversarialLinksAIQAE2ETests.testLowPowerModeAndAHotMacBlockPageTextButNotTitles.
    func testLowPowerAndHotMacBlockPageText() async throws {
        try await scenario("AdversarialLinksAIQAE2ETests.testLowPowerModeAndAHotMacBlockPageTextButNotTitles") {
            resetLinksAI()
            fixtureServer.clearRequests()
            for argument in ["--ai-low-power", "--ai-thermal=serious", "--ai-thermal=critical"] {
                let embedder = startHistory(arguments: [argument], pageText: true)
                let url = fixtureURL("/pv/article")
                _ = try await openTabAndWait(url)
                let index = try XCTUnwrap(workspace.historyIndex)
                let blocked = await waitUntil(timeout: 10) { index.blockedByPowerCount >= 1 }
                XCTAssertTrue(blocked, argument)
                XCTAssertEqual(index.textIndexedCount, 0, argument)
                XCTAssertFalse(embedder.embeddedTexts.contains { $0.contains("community gardens") }, argument)
                let info = await (try store).pageVectorInfo(profileID: try profileID, url: url)
                XCTAssertEqual(info?.hasText, false, "\(argument): the title is still indexed")
            }
        }
    }

    /// Backfill is capped at 200 pages per profile per launch.
    ///
    /// Merged from: AdversarialLinksAIQAE2ETests.testBackfillIsCappedAtTwoHundredPagesPerProfilePerLaunch.
    /// Also guards: #714.
    func testBackfillCappedPerProfilePerLaunch() async throws {
        try await scenario("AdversarialLinksAIQAE2ETests.testBackfillIsCappedAtTwoHundredPagesPerProfilePerLaunch") {
            resetLinksAI()
            fixtureServer.clearRequests()
            let storage = UUID()
            _ = startHistory(storage: storage, ai: false)
            let store = try store
            let profile = try profileID
            for number in 0..<260 {
                store.recordVisit(profileID: profile, url: URL(string: "https://example.com/old/\(number)")!, title: "Old bike page \(number)",
                                  at: Date().addingTimeInterval(-Double(number) * 60 - 7200))
            }
            store.flush()
            let before = await store.pageVectorCount()
            XCTAssertEqual(before, 0)
            enableAI()
            // One visit on the first launch with the switch on starts the catch-up.
            let url = fixtureURL("/page-a?title=Trigger")
            _ = try await openTabAndWait(url)
            let index = try XCTUnwrap(workspace.historyIndex)
            _ = await waitUntilAsync(timeout: 15) { await store.pageVectorCount() >= HistoryVectorIndex.backfillBatch && index.isIdle }
            try await Task.sleep(for: .milliseconds(500))
            let count = await store.pageVectorCount()
            XCTAssertTrue((HistoryVectorIndex.backfillBatch...(HistoryVectorIndex.backfillBatch + 1)).contains(count), "At most 200 older pages (the page just visited is one of the newest 200, or indexed on its own); the rest wait for a later launch: \(count)")
            // The newest 200 come first.
            let oldest = await store.pageVectorInfo(profileID: profile, url: URL(string: "https://example.com/old/259")!)
            XCTAssertNil(oldest, "The oldest are the ones left out")
            let newest = await store.pageVectorInfo(profileID: profile, url: URL(string: "https://example.com/old/0")!)
            XCTAssertNotNil(newest)
            teardownSession(removeStorage: true)
        }
    }

    /// Migration from v18 keeps history and adds the index idempotently; meaning search over 5,000 vectors is fast and off the main thread.
    ///
    /// Merged from: AdversarialLinksAIQAE2ETests.testMigrationFromV18KeepsHistoryAndAddsTheIndexIdempotently, AdversarialLinksAIQAE2ETests.testMeaningSearchOverFiveThousandVectorsIsFastAndOffTheMainThread.
    /// Also guards: #754.
    func testMigrationFromV18AndMeaningSearchOverFiveThousandVectors() async throws {
        try await scenario("AdversarialLinksAIQAE2ETests.testMigrationFromV18KeepsHistoryAndAddsTheIndexIdempotently") {
            resetLinksAI()
            fixtureServer.clearRequests()
            let storage = UUID()
            _ = startHistory(storage: storage)
            let file = app.launchOptions.databaseURL
            let store = try store
            let profile = try profileID
            for number in 0..<5 {
                store.recordVisit(profileID: profile, url: URL(string: "https://example.com/p/\(number)")!, title: "Page \(number)")
            }
            store.flush()
            teardownSession(removeStorage: false)
            // The shape of a v18 store: no page_vectors table, no trigger, user_version 18, history present.
            XCTAssertNil(exec(file, "DROP TRIGGER IF EXISTS history_vectors_ad; DROP TABLE IF EXISTS page_vectors; PRAGMA user_version = 18;"))
            XCTAssertEqual(rows(file, "SELECT count(*) FROM history").first?.first, "5")
            for _ in 0..<2 {
                relaunchSessionKeeping(storage)
                XCTAssertNil(app.storeIssue, "The v19 migration runs on a store that already has history")
                let live = try self.store
                live.flush()
                let historyCount = await live.historyEntries(profileID: try profileID, text: "", limit: 20).count
                XCTAssertEqual(historyCount, 5, "History is untouched")
                let vectors = await live.pageVectorCount()
                XCTAssertEqual(vectors, 0)
                teardownSession(removeStorage: false)
                XCTAssertEqual(rows(file, "PRAGMA user_version").first?.first, "\(AereStore.schemaVersion)")
                XCTAssertEqual(rows(file, "SELECT count(*) FROM sqlite_master WHERE name IN ('page_vectors','history_vectors_ad')").first?.first, "2")
                XCTAssertEqual(rows(file, "SELECT count(*) FROM pragma_foreign_key_list('page_vectors') WHERE \"on_delete\" = 'CASCADE'").first?.first, "1")
                // Back to 18 with the objects present (a downgrade test): the migration is IF NOT EXISTS.
                XCTAssertNil(exec(file, "PRAGMA user_version = 18;"))
            }
            // The trigger really removes a vector with its history row, on the migrated store.
            XCTAssertNil(exec(file, "PRAGMA user_version = \(AereStore.schemaVersion);"))
            XCTAssertNil(exec(file, """
                INSERT INTO page_vectors(profile_id, url, model, title_hash, has_text, vector, updated_at)
                SELECT profile_id, url, 'm', 1, 0, x'00', 0 FROM history WHERE url LIKE '%/p/1';
                """))
            XCTAssertEqual(rows(file, "SELECT count(*) FROM page_vectors").first?.first, "1")
            XCTAssertNil(exec(file, "DELETE FROM history WHERE url LIKE '%/p/1';"))
            XCTAssertEqual(rows(file, "SELECT count(*) FROM page_vectors").first?.first, "0")
            removeStorage(storage)
        }
        try await scenario("AdversarialLinksAIQAE2ETests.testMeaningSearchOverFiveThousandVectorsIsFastAndOffTheMainThread") {
            resetLinksAI()
            fixtureServer.clearRequests()
            let embedder = startHistory()
            embedder.synonyms = [:]
            let store = try store
            let profile = try profileID
            let dimension = FakePageEmbedder.dimensions
            var generator = SplitMix(seed: 7)
            let model = embedder.embed("bike")?.model ?? "fake"
            for number in 0..<5000 {
                let url = URL(string: "https://example.com/synthetic/\(number)")!
                store.recordVisit(profileID: profile, url: url, title: "Synthetic page \(number)")
                var values = (0..<dimension).map { _ in Float(generator.nextUnit()) - 0.5 }
                values = VectorMath.normalized(values)
                store.upsertPageVector(profileID: profile, url: url, model: model, titleHash: Int64(number), hasText: false, vector: VectorMath.encode(values))
            }
            let filled = try await waitForVectorCount(5000, timeout: 60)
            XCTAssertTrue(filled)
            let index = try XCTUnwrap(workspace.historyIndex)
            var longest: TimeInterval = 0
            let ticker = Task { @MainActor in
                var last = ContinuousClock.now
                while !Task.isCancelled {
                    try? await Task.sleep(for: .milliseconds(5))
                    let now = ContinuousClock.now
                    let gap = (now - last).components.seconds.asDouble + Double((now - last).components.attoseconds) / 1e18
                    longest = max(longest, gap)
                    last = now
                }
            }
            var timings: [Double] = []
            for query in ["bike paths in lisbon", "quarterly tax filing", "sourdough starter"] {
                let started = Date()
                _ = await index.search(profileID: profile, text: query, limit: 8)
                timings.append(Date().timeIntervalSince(started))
            }
            let direct = Date()
            let query = try XCTUnwrap(embedder.embed("bike paths"))
            let found = await store.nearestPages(profileID: profile, model: query.model, query: query.values, limit: 8, minScore: -1)
            let scan = Date().timeIntervalSince(direct)
            ticker.cancel()
            XCTAssertEqual(found.count, 8)
            print("QA-SEARCH 5000 vectors x \(dimension): search() \(timings.map { String(format: "%.0f ms", $0 * 1000) }), nearestPages \(String(format: "%.0f ms", scan * 1000)), longest main-actor gap \(String(format: "%.0f ms", longest * 1000))")
            XCTAssertLessThan(timings.max() ?? 0, 2.0)
            XCTAssertLessThan(longest, 0.3, "The scan runs on the store's queue, not the main thread")
        }
    }
}
