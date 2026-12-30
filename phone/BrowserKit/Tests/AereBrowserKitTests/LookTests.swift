//
//  LookTests.swift
//  AereBrowserKitTests
//
//  Light and dark: which pages follow the app, and that a page made in one look is really turned into the other.
//

import Foundation
import Testing
@testable import AereBrowserKit
#if os(macOS)
import AppKit
import WebKit
#endif

private func url(_ text: String) -> URL { URL(string: text)! }

struct LookTests {
    @Test func websitesFollowTheAppUnlessTheyAreMadeHere() {
        let site = url("https://example.com/")
        #expect(SiteLook(site, answer: nil, matches: true) == SiteLook(answer: nil, isTurned: true))
        #expect(SiteLook(site, answer: nil, matches: true).isDark(app: true))
        #expect(!SiteLook(site, answer: nil, matches: true).isDark(app: false))
        #expect(SiteLook(site, answer: nil, matches: false) == SiteLook())
        for local in ["http://localhost:3000/", "http://app.localhost/", "http://127.0.0.1:8000/", "http://[::1]/", "http://0.0.0.0/"] {
            #expect(!SiteLook(url(local), answer: nil, matches: true).isTurned)
            #expect(SiteLook(url(local), answer: true, matches: true).isTurned)
        }
        for other in ["about:blank", "file:///a.html"] { #expect(SiteLook(url(other), answer: true, matches: true) == SiteLook()) }
    }

    @Test func aSitesAnswerCountsMore() {
        let site = url("https://example.com/")
        #expect(SiteLook(site, answer: true, matches: false).isDark(app: false))
        #expect(!SiteLook(site, answer: false, matches: true).isDark(app: true))
        #expect(SiteLook(site, answer: false, matches: false).isTurned)
        #expect([nil, false, true].map { SiteLook(site, answer: $0, matches: true).choice } == AppLook.allCases)
    }

    #if !os(Linux)
    /// A site is as the app is until one is chosen, which then stays, whatever the app does.
    @Test @MainActor func aSiteHasOneOfThree() throws {
        let name = "look-\(UUID().uuidString)", defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let browser = PhoneBrowser(folder: nil, transport: PracticeSyncTransport(cloud: PracticeCloud()), phoneName: "Phone", machine: { "a" }, defaults: defaults)
        let site = url("https://example.com/a"), other = url("https://example.org/"), me = UUID()
        #expect(browser.look(of: site, profile: me).choice == .system)
        for (look, isDark) in [(AppLook.dark, true), (.light, false)] {
            browser.setLook(look, of: site, profile: me)
            for matches in [true, false] {
                browser.websitesMatch = matches
                let there = browser.look(of: url("https://www.example.com/b"), profile: me)
                #expect(there.choice == look && there.isTurned)
                #expect(there.isDark(app: true) == isDark && there.isDark(app: false) == isDark)
            }
        }
        #expect(browser.look(of: other, profile: me).choice == .system && browser.look(of: site, profile: UUID()).choice == .system)
        browser.websitesMatch = true
        browser.setLook(.system, of: site, profile: me)
        #expect(browser.look(of: site, profile: me) == SiteLook(answer: nil, isTurned: true))
    }
    #endif

    @Test func anAnswerIsKeptBesideTheOthers() throws {
        var sites = PhoneSites()
        let me = UUID()
        sites[url("https://www.example.com/a"), me].dark = false
        sites[url("https://example.com/b"), me].ads = false
        #expect(sites[url("https://m.example.com/"), me] == .init(ads: false, dark: false))
        #expect(try JSONDecoder().decode(PhoneSites.self, from: JSONEncoder().encode(sites)) == sites)
        // As older versions wrote it down.
        let old = try JSONDecoder().decode(PhoneSites.Answer.self, from: Data(#"{"ads":false}"#.utf8))
        #expect(old == .init(ads: false))
    }

    @Test @MainActor func theLookIsKept() throws {
        let name = "look-\(UUID().uuidString)", defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        func browser() -> PhoneBrowser { PhoneBrowser(folder: nil, transport: PracticeSyncTransport(cloud: PracticeCloud()), phoneName: "Phone", machine: { "a" }, defaults: defaults) }
        let first = browser()
        #expect(first.look == .system && first.websitesMatch)
        (first.look, first.websitesMatch) = (.dark, false)
        let second = browser()
        #expect(second.look == .dark && !second.websitesMatch)
    }

    @Test func colorsAroundATurnedPage() {
        let white = PhoneLookScript.seen(red: 1, green: 1, blue: 1, soft: 0.93)
        #expect(abs(white.red - 0.07) < 0.001 && white.red == white.blue)
        let red = PhoneLookScript.drawn(red: 0.79, green: 0.16, blue: 0.16, soft: 0.93), seen = PhoneLookScript.seen(red: red.red, green: red.green, blue: red.blue, soft: 0.93)
        #expect(abs(seen.red - 0.79) < 0.001 && abs(seen.green - 0.16) < 0.001)
        #expect(PhoneLookScript.drawn(red: 0, green: 0, blue: 0, soft: 1).red == 1)
    }

    @Test func theScriptIsFilledIn() {
        let on = PhoneLookScript.source(for: SiteLook(isTurned: true)), off = PhoneLookScript.source(for: SiteLook())
        for text in [on, off] {
            #expect(!text.contains("__ON__") && !text.contains("__MAKES__") && !text.contains("__CHOSEN__") && !text.contains("//<") && !text.contains("messageHandlers.aere."))
            #expect(text.contains("messageHandlers.aereLook.") && text.hasSuffix("})();"))
        }
        #expect(on.contains("CHOSEN = false;") && PhoneLookScript.source(for: SiteLook(answer: true, isTurned: true)).contains("ON = true, CHOSEN = true;"))
        // Only what every page can do.
        #expect(!on.contains("apple-"))
        #expect(off.count < 1000)
    }
}

#if os(macOS)
@MainActor @Suite("A page is turned") struct TurnedPageTests {
    private let corner = WKContentWorld.world(name: "Aere")

    /// On a strict page: it allows no styles but its own.
    private func page(_ body: String, isDark: Bool, isChosen: Bool = false) async throws -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        // (Without a window no frame is ever drawn.)
        for source in ["window.requestAnimationFrame = work => setTimeout(work, 0);", PhoneLookScript.source(for: SiteLook(answer: isChosen ? isDark : nil, isTurned: true))] {
            configuration.userContentController.addUserScript(WKUserScript(source: source, injectionTime: .atDocumentStart, forMainFrameOnly: true, in: corner))
        }
        let web = WKWebView(frame: CGRect(x: 0, y: 0, width: 400, height: 800), configuration: configuration), url = url("https://strict.example/page")
        web.appearance = NSAppearance(named: isDark ? .darkAqua : .aqua)
        let answer = try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "text/html", "Content-Security-Policy": "default-src 'none'; style-src 'nonce-a'"]))
        web.loadSimulatedRequest(URLRequest(url: url), response: answer, responseData: Data("<!doctype html><title>Strict</title>\(body)".utf8))
        for _ in 0..<200 {
            try await Task.sleep(for: .milliseconds(25))
            if !web.isLoading, web.title == "Strict", try await ask(web, "return document.readyState + window.__aereLook?.mode") != "completepending" { break }
        }
        try await Task.sleep(for: .milliseconds(300))
        return web
    }

    private func ask(_ web: WKWebView, _ script: String) async throws -> String? { try await web.callAsyncJavaScript(script, in: nil, contentWorld: corner) as? String }

    private static let light = "<style nonce=a>body{background:#fff;color:#111}header{background:#1b2a4a;color:#fff}a{color:#1a4fd0}</style><header>Shop</header><p>Words <a href=/x>link</a></p><img width=9 height=9>"

    @Test func aLightPageTurnsDarkAndBack() async throws {
        let web = try await page(Self.light, isDark: true)
        #expect(try await ask(web, "return window.__aereLook.mode") == "turned")
        #expect(try await ask(web, "return getComputedStyle(document.documentElement).filter") == "invert(0.93)")
        // The picture is turned back, and the header, which is dark already, is given the color that comes out as its own.
        #expect(try await ask(web, "return getComputedStyle(document.querySelector('img')).filter")?.hasSuffix("invert(1)") == true)
        let header = try #require(try await ask(web, "return getComputedStyle(document.querySelector('header')).backgroundColor.match(/\\d+/g).slice(0, 3).join(' ')")).split(separator: " ").compactMap { Double($0) }
        let seen = PhoneLookScript.seen(red: header[0] / 255, green: header[1] / 255, blue: header[2] / 255, soft: PhoneLookScript.soft)
        #expect(abs(seen.red * 255 - 0x1b) < 4 && abs(seen.green * 255 - 0x2a) < 4 && abs(seen.blue * 255 - 0x4a) < 4)
        _ = try await web.callAsyncJavaScript(PhoneLookScript.source(for: SiteLook()), in: nil, contentWorld: corner)
        #expect(try await ask(web, "return getComputedStyle(document.documentElement).filter + document.querySelectorAll('[data-aere-look],[data-aere-look-dye]').length") == "none0")
        #expect(try await ask(web, "return getComputedStyle(document.querySelector('header')).backgroundColor") == "rgb(27, 42, 74)")
    }

    @Test func aPageThatHasTheLookIsLeftAlone() async throws {
        let light = try await page(Self.light, isDark: false)
        #expect(try await ask(light, "return window.__aereLook.mode") == "native")
        let dark = try await page("<style nonce=a>body{background:#111;color:#eee}</style><p>Words</p>", isDark: true)
        #expect(try await ask(dark, "return window.__aereLook.mode") == "native")
        let both = try await page("<style nonce=a>:root{color-scheme:light dark}</style><p>Words</p>", isDark: true)
        #expect(try await ask(both, "return window.__aereLook.mode + getComputedStyle(document.documentElement).filter") == "nativenone")
    }

    /// sentry.io's menu: a black frame, and the white paper in it is a `::before` behind the words.
    @Test func whitePaperInABlackFrameTurnsWithItsWords() async throws {
        let web = try await page(Self.light + "<style nonce=a>nav{position:relative;isolation:isolate;height:300px;color:#181225;background:#000}nav::before{content:'';position:absolute;inset:0 3px 3px;z-index:-1;background:#fff}</style><nav>Pricing</nav>", isDark: true)
        #expect(try await ask(web, "return String(document.querySelector('nav').getAttribute('data-aere-look'))") == "null")
        let ink = try #require(try await ask(web, "return getComputedStyle(document.querySelector('nav')).color.match(/\\d+/g).slice(0, 3).join(' ')")).split(separator: " ").compactMap { Double($0) }
        #expect(PhoneLookScript.seen(red: ink[0] / 255, green: ink[1] / 255, blue: ink[2] / 255, soft: PhoneLookScript.soft).green > 0.6)
    }

    /// Its switch: the black half is a box beside the white word that lies on it. Both turn.
    @Test func aWordOnABoxBesideItTurnsWithTheBox() async throws {
        let web = try await page(Self.light + "<style nonce=a>#s{display:grid;grid-template-columns:60px 60px;background:#fff}#s *{grid-row:1;height:26px}#b{grid-column:2;background:#000}#on{grid-column:2;color:#fff}</style><a href=/x><span id=s><span id=b></span><span>Off</span><span id=on>On</span></span></a>", isDark: true)
        #expect(try await ask(web, "return String(document.getElementById('b').getAttribute('data-aere-look') === document.getElementById('on').getAttribute('data-aere-look'))") == "true")
    }

    /// White words over a photo whose box is grey until it has come stay white, and a white card stays a card when it has a
    /// dark layer that only comes in under the pointer.
    @Test func whatOnlyLooksLikePaperOrABoxBesideIsNone() async throws {
        let web = try await page(Self.light + "<style nonce=a>#p{position:relative}#f{height:200px;background:#eee}#f img{width:100%;height:200px}#w{position:absolute;top:80px;color:#fff}#c{position:relative;z-index:1;height:60px;background:#fff}#c::before{content:'';position:absolute;inset:0;z-index:-1;background:#111;transform:scaleX(0)}</style><div id=p><div id=f><img></div><h2 id=w>Words</h2></div><div id=c>Card</div>", isDark: true)
        #expect(try await ask(web, "return ['w','c'].map((id) => String(document.getElementById(id).getAttribute('data-aere-look'))).join()") == "keep,null")
    }

    /// bankofamerica.com's offer: WebKit keeps the color it read from a clear bar until the bar is gone for a moment.
    @Test func aClearBarOnTheScreenIsGoneForAMomentAfterTheChange() async throws {
        let web = try await page(Self.light + "<style nonce=a>#t{position:fixed;left:0;right:0;bottom:0}#t div{height:50px;background:#f4f4f4}</style><div id=t><div>Offer</div></div>", isDark: false)
        _ = try await ask(web, "window.seen = []; new MutationObserver(() => seen.push(getComputedStyle(t).visibility)).observe(t, { attributes: true, attributeFilter: ['data-aere-look-away'] }); return ''")
        web.appearance = NSAppearance(named: .darkAqua)
        _ = try await web.callAsyncJavaScript(PhoneLookScript.source(for: SiteLook(answer: true, isTurned: true)), in: nil, contentWorld: corner)
        #expect(try await ask(web, "for (let n = 0; n < 60 && seen.length < 2; n += 1) { await new Promise((next) => setTimeout(next, 50)); } return seen.join()") == "hidden,visible")
    }

    /// apple.com says "only light". What a person chooses for one site counts more.
    @Test(arguments: ["<meta name=color-scheme content='only light'>", "<style nonce=a>:root{color-scheme:light only}</style>"]) func aPageThatAsksToStayLightTurnsOnlyWhenChosen(asks: String) async throws {
        let web = try await page(asks + Self.light, isDark: true)
        let how = "return window.__aereLook.mode + ' ' + getComputedStyle(document.documentElement).filter"
        #expect(try await ask(web, how) == "native none")
        // Live, both ways.
        for (look, wanted) in [(SiteLook(answer: true, isTurned: true), "turned invert(0.93)"), (SiteLook(isTurned: true), "native none")] {
            _ = try await web.callAsyncJavaScript(PhoneLookScript.source(for: look), in: nil, contentWorld: corner)
            for _ in 0..<100 {
                if try await ask(web, how) == wanted { break }
                try await Task.sleep(for: .milliseconds(20))
            }
            #expect(try await ask(web, how) == wanted)
        }
        #expect(try await ask(page(asks + Self.light, isDark: true, isChosen: true), how) == "turned invert(0.93)")
    }
}
#endif
