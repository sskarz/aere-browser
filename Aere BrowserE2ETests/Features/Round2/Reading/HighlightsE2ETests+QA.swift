@testable import Aere_Browser
import AppKit
import Foundation
import WebKit
import XCTest

/// (Reading QA 2026-12-10) Highlights attacked like a person who is trying to break it: nested / overlapping / repeated
/// highlights, selections across blocks and list items, a page that wipes the highlight registry or churns its DOM,
/// the floating button under a hostile or strict page, shadow DOM / contenteditable / SVG text, odd white space, the
/// same page in two tabs and a Peek, key variants, hostile titles and notes, private-window clean-up, very large
/// pages, and marker colours on light and dark pages. Findings: docs/features/reading-2026-12-10.md ("QA findings").
extension HighlightsE2ETests {
    // MARK: Fixtures

    private func registerQAFixtures() {
        let blocks = """
            <!doctype html><html><head><meta charset="utf-8"><title>QA Blocks</title>\(Self.style)</head><body>
            <p id="a">Alpha bravo charlie delta echo foxtrot golf hotel.</p>
            <p id="b">Kilo lima mike november oscar papa quebec romeo sierra tango.</p>
            <ul id="l"><li id="l1">First list item about oranges and pears.</li><li id="l2">Second list item about plums and figs.</li><li id="l3">Third list item about grapes and limes.</li></ul>
            <p id="c">Uniform victor whiskey xray yankee zulu.</p><p id="d">A closing paragraph after the others.</p>
            </body></html>
            """
        fixtureServer.registerRoute("/hl/qa/blocks") { _ in .html(blocks) }

        let hostile = """
            <!doctype html><html><head><meta charset="utf-8"><title>QA Hostile</title>\(Self.style)</head><body style="min-height:3000px">
            <p id="g">Gamma delta epsilon zeta eta theta iota kappa.</p><p id="h">Lambda mu nu xi omicron pi rho sigma.</p>
            <div id="churn"></div>
            <p id="low" style="position:fixed;left:12px;bottom:2px;margin:0;background:#fff">Pinned words at the very bottom.</p>
            </body></html>
            """
        fixtureServer.registerRoute("/hl/qa/hostile") { _ in .html(hostile) }

        let csp = """
            <!doctype html><html><head><meta charset="utf-8"><title>QA Strict</title>
            <meta http-equiv="Content-Security-Policy" content="default-src 'none'; img-src 'self'">
            </head><body><p id="s" style="font:18px sans-serif">Strict policy pages block inline styles and styles.</p></body></html>
            """
        fixtureServer.registerRoute("/hl/qa/csp") { _ in .html(csp) }

        let nel = "Odd\u{85}gaps\u{FEFF}between\u{00A0}\u{00A0}words\u{2003}stay findable."
        let exotic = """
            <!doctype html><html><head><meta charset="utf-8"><title>QA Exotic</title>\(Self.style)</head><body>
            <p id="plain">Plain words are fine here.</p>
            <svg width="300" height="40"><text id="svgt" x="5" y="25">Vector words drawn here</text></svg>
            <p><select id="sel"><option>Option words one</option></select></p>
            <div id="host"></div>
            <div id="ce" contenteditable="true">Editable words live in here only.</div>
            <p id="odd">\(nel)</p>
            <script>document.getElementById('host').attachShadow({mode: 'open'}).innerHTML = '<p id="sp">Shadow words stay out of reach.</p>';</script>
            </body></html>
            """
        fixtureServer.registerRoute("/hl/qa/exotic") { _ in .html(exotic) }

        let title = "<b>bold</b> " + String(repeating: "T", count: 100_000)
        let titled = """
            <!doctype html><html><head><meta charset="utf-8"><title>\(title)</title>\(Self.style)</head><body>
            <p id="t">A page with an enormous title still gets small highlights.</p></body></html>
            """
        fixtureServer.registerRoute("/hl/qa/title") { _ in .html(titled) }

        for (name, background, text) in [("light", "#ffffff", "#111111"), ("dark", "#151515", "#eeeeee")] {
            var paragraphs = ""
            for (index, word) in ["yellow", "green", "blue", "pink"].enumerated() {
                paragraphs += "<p id=\"t\(index)\">The \(word) marker sits under these words.</p>"
            }
            let page = """
                <!doctype html><html><head><meta charset="utf-8"><title>QA \(name)</title>
                <style>body{font:20px/1.8 sans-serif;margin:30px 40px;background:\(background);color:\(text)}</style></head>
                <body>\(paragraphs)</body></html>
                """
            fixtureServer.registerRoute("/hl/qa/\(name)") { _ in .html(page) }
        }

        var huge = "<!doctype html><html><head><meta charset=\"utf-8\"><title>QA Huge</title></head><body>"
        huge.reserveCapacity(5_600_000)
        for i in 0..<44_500 {
            huge += "<p id=\"h\(i)\">Paragraph \(i) of an enormous report about harbours and the many tides that reach them each day.</p>"
        }
        huge += "</body></html>"
        let hugePage = huge
        fixtureServer.registerRoute("/hl/qa/huge") { _ in .html(hugePage) }
    }

    // MARK: Helpers

    /// Selects from the start of `from.1` inside `#from.0` to the end of `to.1` inside `#to.0` (page world).
    private func select(from: (String, String), to: (String, String), web: WKWebView) async throws {
        let ok = try await evaluateJavaScript("""
            (() => {
              const find = (id, phrase, end) => { const el = document.getElementById(id); const w = document.createTreeWalker(el, NodeFilter.SHOW_TEXT); let n;
                while ((n = w.nextNode())) { const at = n.data.indexOf(phrase); if (at >= 0) { return [n, end ? at + phrase.length : at]; } } return null; };
              const a = find(\(jsString(from.0)), \(jsString(from.1)), false), b = find(\(jsString(to.0)), \(jsString(to.1)), true);
              if (!a || !b) { return false; }
              const r = document.createRange(); r.setStart(a[0], a[1]); r.setEnd(b[0], b[1]);
              const s = getSelection(); s.removeAllRanges(); s.addRange(r); return true; })()
            """, in: web) as? Bool
        XCTAssertEqual(ok, true, "Selecting “\(from.1)” … “\(to.1)”")
    }

    private func select(_ phrase: String, in id: String, web: WKWebView) async throws {
        try await select(from: (id, phrase), to: (id, phrase), web: web)
    }

    private func make(_ page: WebKitTab, _ color: String = "yellow") async -> String {
        (await page.evaluateInAereWorld("return await window.__aereHL.create(colour);", arguments: ["colour": color]) as? String) ?? "nil"
    }

    private func records(_ page: WebKitTab, url: URL) -> [HighlightRecord] {
        guard let key = HighlightPageKey.key(for: url) else { return [] }
        return controller.loadedRecords(profileID: page.profile.id, pageKey: key)
    }

    /// The marker's pixel once it is painted: a snapshot right after the script says "drawn" can still show the page.
    private func markerPixel(_ id: UUID, page: WebKitTab, web: WKWebView, differentFrom background: NSColor) async throws -> NSColor {
        var sample = background
        for _ in 0..<25 {
            let r = try unwrap(await highlightRect(id, tab: page))
            sample = try unwrap(await pixel(at: CGPoint(x: r.minX + 2, y: r.maxY - 2), web: web))
            let delta = abs(sample.redComponent - background.redComponent) + abs(sample.greenComponent - background.greenComponent)
                + abs(sample.blueComponent - background.blueComponent)
            if delta > 0.08 { break }
            try await Task.sleep(for: .milliseconds(120))
        }
        return sample
    }

    private func stripped(_ text: String) -> String { text.filter { !$0.isWhitespace } }

    private func luminance(_ c: NSColor) -> Double {
        func lin(_ v: CGFloat) -> Double { let x = Double(v); return x <= 0.03928 ? x / 12.92 : pow((x + 0.055) / 1.055, 2.4) }
        return 0.2126 * lin(c.redComponent) + 0.7152 * lin(c.greenComponent) + 0.0722 * lin(c.blueComponent)
    }

    private func setUpQA(storage: UUID? = nil) {
        relaunchSession(storageID: storage, arguments: ["-AppleInterfaceStyle", "Light"])
        HighlightsController.shared.resetForTests()
        registerQAFixtures()
    }

    // MARK: QA 1. Nested, overlapping, repeated, rapid; blocks and lists

    func testQAOverlapsDuplicatesBlocksAndRapidPresses() async throws {
        setUpQA()
        let url = fixtureURL("/hl/qa/blocks")
        let tab = try await openTabAndWait(url)
        let web = try webView(of: tab)
        let page = try aereTab(tab)
        expect(await waitForScript(page))

        var outer = UUID(), inner = UUID()
        try await scenario("Nested and overlapping highlights; a click goes to the innermost") {
            try await select("charlie delta echo foxtrot", in: "a", web: web)
            expectEqual(await make(page, "yellow"), "ok")
            outer = try XCTUnwrap(controller.lastCreated)
            try await select("delta echo", in: "a", web: web)
            expectEqual(await make(page, "green"), "ok")
            inner = try XCTUnwrap(controller.lastCreated)
            try await select(from: ("a", "foxtrot"), to: ("a", "hotel"), web: web)
            expectEqual(await make(page, "blue"), "ok")
            expect(await waitUntilAsync { let f = await self.found(page); let d = await self.drawn(page); return f.count == 3 && d == 3 }, "\(await status(page))")

            let innerRect = try unwrap(await highlightRect(inner, tab: page))
            await contextClick(at: CGPoint(x: innerRect.midX, y: innerRect.midY), tab: page)
            expectEqual(controller.state(of: page.id)?.contextID, inner, "Inside the inner one: the inner one")
            let outerRect = try unwrap(await highlightRect(outer, tab: page))
            await contextClick(at: CGPoint(x: outerRect.minX + 3, y: outerRect.midY), tab: page)
            expectEqual(controller.state(of: page.id)?.contextID, outer, "Left of the inner one: the outer one")
        }

        try await scenario("The same words again (menu, double press) never leave a twin") {
            try await select("delta echo", in: "a", web: web)
            expect(await waitUntil(timeout: 3) { self.controller.state(of: page.id)?.hasSelection == true })
            try choosePageMenuItem("aere.menu.highlight.pink", for: tab, in: browser)
            expect(await waitUntil(timeout: 3) { self.controller.record(inner)?.color == .pink })
            expectEqual(records(page, url: url).count, 3, "Recoloured, not duplicated")
            try await select("Kilo lima", in: "b", web: web)
            let answers = await page.evaluateInAereWorld("""
                return await Promise.all([window.__aereHL.create('green'), window.__aereHL.create('blue')]);
                """) as? [String]
            expectEqual(answers ?? [], ["ok", "ok"])
            expectEqual(records(page, url: url).count, 4, "Two presses before the first answer: one highlight")
            expectEqual(records(page, url: url).last?.color, .blue, "The last press wins")
            expect(await waitUntilAsync { (await self.found(page)).count == 4 })
        }

        try await scenario("Create and remove in quick succession keeps page, store and list in step") {
            for phrase in ["mike november", "oscar papa", "quebec romeo"] {
                try await select(phrase, in: "b", web: web)
                expectEqual(await make(page), "ok")
                controller.remove(try XCTUnwrap(controller.lastCreated.flatMap { controller.record($0) }))
            }
            expect(await waitUntilAsync { let f = await self.found(page); let d = await self.drawn(page); return f.count == 4 && d == 4 }, "\(await status(page))")
            expectEqual(try await stored(tab).count, 4)
        }

        try await scenario("A triple-clicked paragraph, a selection across list items and across blocks") {
            // WebKit's triple click ends at the start of the next block.
            _ = try await evaluateJavaScript("""
                (() => { const c = document.getElementById('c'); const r = document.createRange(); r.setStart(c.firstChild, 0);
                  r.setEnd(document.getElementById('d'), 0); const s = getSelection(); s.removeAllRanges(); s.addRange(r); return 0; })()
                """, in: web)
            expectEqual(await make(page), "ok")
            expectEqual(controller.lastCreated.flatMap { controller.record($0) }?.text, "Uniform victor whiskey xray yankee zulu.")
            try await select(from: ("l1", "list item about oranges"), to: ("l3", "Third list item"), web: web)
            expectEqual(await make(page, "green"), "ok")
            try await select(from: ("b", "sierra tango."), to: ("c", "Uniform victor"), web: web)
            expectEqual(await make(page, "pink"), "ok")
            let list = records(page, url: url)
            expectEqual(list.count, 7)
            expectEqual(list[5].text, "list item about oranges and pears. Second list item about plums and figs. Third list item")
        }

        try await scenario("After a reload every one is found on the same words") {
            web.reload()
            _ = await waitForLoad(of: tab)
            let list = records(page, url: url)
            expect(await waitUntilAsync(timeout: 8) { (await self.found(page)).count == list.count }, "\(await status(page))")
            for record in list {
                let drawnText = await highlightText(record.id, tab: page) ?? ""
                expectEqual(stripped(drawnText), stripped(record.text), "Drawn on its own words: \(record.text)")
            }
            expectEqual(try await stored(tab).count, list.count)
        }
    }

    // MARK: QA 2. A page that fights back, the floating button, a strict policy

    func testQAHostilePageFloatingButtonAndStrictPolicy() async throws {
        setUpQA()
        let url = fixtureURL("/hl/qa/hostile")
        let tab = try await openTabAndWait(url)
        let web = try webView(of: tab)
        let page = try aereTab(tab)
        expect(await waitForScript(page))

        try await scenario("A page that replaces the style sheets and clears the registry gets them back on the next scroll") {
            try await select("Gamma delta", in: "g", web: web)
            expectEqual(await make(page), "ok")
            let id = try XCTUnwrap(controller.lastCreated)
            expect(await waitUntilAsync { await self.drawn(page) == 1 })
            _ = try await evaluateJavaScript("""
                document.adoptedStyleSheets = []; CSS.highlights.clear(); window.Highlight = function() {}; window.CSS = {}; window.scrollBy(0, 4); 0
                """, in: web)
            let back = await waitUntilAsync(timeout: 4) { await self.drawn(page) == 1 }
            expect(back, "Redrawn after the page wiped it: \(await status(page))")
            let inside = try await markerPixel(id, page: page, web: web, differentFrom: NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
            XCTAssertLessThan(inside.blueComponent, 0.8, "The marker is yellow again: \(inside)")
        }

        try await scenario("DOM churn every 10 ms with a highlight missing: the observer backs off") {
            let ghost = HighlightRecord(id: UUID(), profileID: page.profile.id, pageKey: try unwrap(HighlightPageKey.key(for: url)),
                                        url: url.absoluteString, pageTitle: "QA Hostile", text: "words that are nowhere on this page",
                                        prefix: "", suffix: "", color: .green, note: "", createdAt: Date())
            XCTAssertTrue(controller.add(ghost, profile: page.profile))
            expect(await waitUntilAsync { (await self.missing(page)).contains(ghost.id.uuidString) })
            let before = (await status(page))["builds"] as? Int ?? -1
            _ = try await evaluateJavaScript("""
                window.__churn = setInterval(() => { const i = document.createElement('i'); i.textContent = 'x';
                  document.getElementById('churn').appendChild(i); if (i.previousSibling) { i.previousSibling.remove(); } }, 10); 0
                """, in: web)
            try await Task.sleep(for: .seconds(3.2))
            let after = await status(page)
            _ = try await evaluateJavaScript("clearInterval(window.__churn); 0", in: web)
            let builds = (after["builds"] as? Int ?? 0) - before
            XCTAssertLessThanOrEqual(builds, 8, "At most one page walk per 500 ms while the page churns (saw \(builds))")
            XCTAssertGreaterThanOrEqual(builds, 1)
            XCTAssertEqual(after["observing"] as? Bool, true)
            controller.remove(ghost)
        }

        try await scenario("The floating button: the page can't press it, it stays on screen, it hides on Esc / scroll / selection change") {
            let before = controller.lastCreated
            try await dragSelect("delta epsilon zeta", in: "g", web: web)
            expect(await waitUntilAsync { (await self.status(page))["tools"] as? Bool == true })
            _ = try await evaluateJavaScript("""
                (() => { const host = [...document.documentElement.children].find(e => getComputedStyle(e).zIndex === '2147483647');
                  if (!host) { return 'no host'; }
                  const b = host.getBoundingClientRect();
                  const events = ['mousedown', 'mouseup', 'click'].map(t => new MouseEvent(t, { bubbles: true, composed: true, clientX: b.left + 30, clientY: b.top + 10 }));
                  events.forEach(e => host.dispatchEvent(e)); host.click();
                  const at = document.elementFromPoint(b.left + 30, b.top + 10); if (at) { at.click(); }
                  return 'tried'; })()
                """, in: web)
            try await Task.sleep(for: .milliseconds(400))
            expectEqual(controller.lastCreated, before, "Synthetic clicks make no highlight")
            let width = try await evaluateJavaScript("innerWidth", in: web) as? Double ?? 0
            let height = try await evaluateJavaScript("innerHeight", in: web) as? Double ?? 0
            for colour in ["yellow", "green", "blue", "pink"] {
                let r = try unwrap(await page.evaluateInAereWorld("return window.__aereHL.toolRect(c);", arguments: ["c": colour]) as? [Double])
                XCTAssertTrue(r[0] >= 0 && r[1] >= 0 && r[0] + r[2] <= width && r[1] + r[3] <= height, "\(colour) dot inside the viewport: \(r)")
            }
            _ = try await evaluateJavaScript("document.dispatchEvent(new KeyboardEvent('keydown', { key: 'Escape', bubbles: true })); 0", in: web)
            expect(await waitUntilAsync(timeout: 2) { (await self.status(page))["tools"] as? Bool == false }, "Esc hides it")

            try await dragSelect("Lambda mu nu", in: "h", web: web)
            expect(await waitUntilAsync { (await self.status(page))["tools"] as? Bool == true })
            _ = try await evaluateJavaScript("window.scrollBy(0, 40); 0", in: web)
            expect(await waitUntilAsync(timeout: 2) { (await self.status(page))["tools"] as? Bool == false }, "Scrolling hides it")

            try await dragSelect("xi omicron", in: "h", web: web)
            expect(await waitUntilAsync { (await self.status(page))["tools"] as? Bool == true })
            _ = try await evaluateJavaScript("getSelection().removeAllRanges(); 0", in: web)
            expect(await waitUntilAsync(timeout: 2) { (await self.status(page))["tools"] as? Bool == false }, "An emptied selection hides it")
        }

        try await scenario("Selecting at the bottom edge puts the button above the words, inside the viewport") {
            try await dragSelect("very bottom", in: "low", web: web)
            expect(await waitUntilAsync { (await self.status(page))["tools"] as? Bool == true })
            let height = try await evaluateJavaScript("innerHeight", in: web) as? Double ?? 0
            let r = try unwrap(await page.evaluateInAereWorld("return window.__aereHL.toolRect('yellow');") as? [Double])
            let words = try await rect(of: "very bottom", in: "low", web: web)
            XCTAssertLessThanOrEqual(r[1] + r[3], height)
            XCTAssertLessThan(r[1] + r[3], words.minY + 1, "Flipped above the selection")
        }

        try await scenario("A strict Content-Security-Policy page: the button is still drawn") {
            let strict = try await openTabAndWait(fixtureURL("/hl/qa/csp"))
            let strictPage = try aereTab(strict)
            expect(await waitForScript(strictPage))
            try await dragSelect("block inline styles", in: "s", web: try webView(of: strict))
            expect(await waitUntilAsync { (await self.status(strictPage))["tools"] as? Bool == true })
            expectEqual(await strictPage.evaluateInAereWorld("return window.__aereHL.toolStyle();") as? String, "flex", "Styled through the CSSOM, not markup")
            let r = try unwrap(await strictPage.evaluateInAereWorld("return window.__aereHL.toolRect('pink');") as? [Double])
            XCTAssertEqual(r[2], 15, accuracy: 3, "A 15 pt dot, not a default button")
        }
    }

    // MARK: QA 3. Shadow DOM, editable, SVG, select, odd white space

    func testQAExoticTextAndWhiteSpace() async throws {
        setUpQA()
        let url = fixtureURL("/hl/qa/exotic")
        let tab = try await openTabAndWait(url)
        let web = try webView(of: tab)
        let page = try aereTab(tab)
        expect(await waitForScript(page))

        try await scenario("Editable, shadow, SVG and select text are never highlighted") {
            _ = try await evaluateJavaScript("""
                (() => { const ce = document.getElementById('ce'); ce.focus(); const r = document.createRange(); r.selectNodeContents(ce);
                  const s = getSelection(); s.removeAllRanges(); s.addRange(r); return 0; })()
                """, in: web)
            expectEqual(await make(page), "editable")
            for target in ["host", "svgt"] {
                _ = try await evaluateJavaScript("""
                    (() => { document.activeElement && document.activeElement.blur(); const r = document.createRange();
                      r.selectNodeContents(document.getElementById(\(jsString(target)))); const s = getSelection(); s.removeAllRanges(); s.addRange(r); return 0; })()
                    """, in: web)
                expectEqual(await make(page), "empty", "\(target) has no text the page script can place")
            }
            // From the plain paragraph through everything else to the end of the editable one: only the plain text counts.
            _ = try await evaluateJavaScript("""
                (() => { const p = document.getElementById('plain'); const ce = document.getElementById('ce'); document.activeElement && document.activeElement.blur();
                  const r = document.createRange(); r.setStart(p.firstChild, 0); r.setEnd(ce.firstChild, 8);
                  const s = getSelection(); s.removeAllRanges(); s.addRange(r); return 0; })()
                """, in: web)
            expectEqual(await make(page), "ok")
            expectEqual(controller.lastCreated.flatMap { controller.record($0) }?.text, "Plain words are fine here.")
        }

        try await scenario("No-break spaces, NEL and a zero-width no-break space inside the words: found again after a reload") {
            try await select(from: ("odd", "Odd"), to: ("odd", "findable."), web: web)
            expectEqual(await make(page, "green"), "ok")
            let id = try XCTUnwrap(controller.lastCreated)
            expectEqual(controller.record(id)?.text.contains("\u{85}"), false, "The page's NEL is folded to a space like the other white space")
            web.reload()
            _ = await waitForLoad(of: tab)
            let both = await waitUntilAsync(timeout: 6) { (await self.found(page)).contains(id.uuidString) }
            expect(both, "\(await status(page))")
        }
    }

    // MARK: QA 4. The same page in two tabs, a Peek, key variants

    func testQATwoTabsPeekAndPageKeys() async throws {
        setUpQA()
        try await scenario("Page keys: tracking parameters, ports, slash, fragment and credentials never split a page") {
            func key(_ text: String) -> String? { URL(string: text).flatMap(HighlightPageKey.key(for:)) }
            XCTAssertEqual(key("HTTP://Example.COM:80/a/?x=1#frag"), key("http://example.com/a?x=1"))
            XCTAssertEqual(key("https://example.com:443/a?utm_source=n&x=1&fbclid=z"), key("https://example.com/a?x=1"))
            XCTAssertEqual(key("https://user:pw@example.com/a"), key("https://example.com/a"))
            XCTAssertEqual(key("https://example.com"), key("https://example.com/"))
            XCTAssertEqual(key("https://example.com/a?"), key("https://example.com/a"))
            XCTAssertNotEqual(key("https://example.com/a?x=1"), key("https://example.com/a?x=2"))
            XCTAssertNotEqual(key("http://example.com/a"), key("https://example.com/a"), "http and https stay separate pages")
            XCTAssertNotEqual(key("https://example.com:8443/a"), key("https://example.com/a"))
            XCTAssertNil(key("https://example.com/" + String(repeating: "a", count: 5_000)))
            XCTAssertNil(key("file:///tmp/a.html"))
            XCTAssertNil(key("about:blank"))
        }

        let url = fixtureURL("/hl/article")
        let tabA = try await openTabAndWait(url)
        let pageA = try aereTab(tabA)
        expect(await waitForScript(pageA))
        let tabB = try await openTabAndWait(fixtureURL("/hl/article?utm_source=feed&fbclid=zz#section"))
        let pageB = try aereTab(tabB)
        expect(await waitForScript(pageB))
        expectEqual(await status(pageA)["key"] as? String, await status(pageB)["key"] as? String, "One page key")
        var id = UUID()

        try await scenario("A highlight made in one tab appears in the other open tab at once, then follows colour and removal") {
            try await select("every sandbar", in: "p1", web: try webView(of: tabB))
            expectEqual(await make(pageB), "ok")
            id = try XCTUnwrap(controller.lastCreated)
            expect(await waitUntilAsync { let f = await self.found(pageA); let d = await self.drawn(pageA); return f == [id.uuidString] && d == 1 }, "Tab A: \(await status(pageA))")
            var record = try XCTUnwrap(controller.record(id))
            record.color = .blue
            controller.update(record)
            expect(await waitUntilAsync {
                await pageA.evaluateInAereWorld("return window.__aereHL.colourOf(id);", arguments: ["id": id.uuidString]) as? String == "blue"
            })
            controller.removeStored(try XCTUnwrap(controller.record(id)))
            expect(await waitUntilAsync { let a = await self.found(pageA); let b = await self.found(pageB); let d = await self.drawn(pageA); return a.isEmpty && b.isEmpty && d == 0 })
            expectEqual(try await stored(tabA).count, 0)
        }

        try await scenario("A Fold of the same page: highlight in the Fold, the Highlights action targets it") {
            let browser = try browser
            browser.showPeek(url)
            expect(await waitUntil(timeout: 4) { browser.peek != nil })
            let peekTab = try XCTUnwrap(browser.peek?.tab as? WebKitTab)
            expect(await waitForLoad(of: peekTab))
            expect(await waitForScript(peekTab))
            XCTAssertTrue(browser.highlightsTargetTab === peekTab)
            try await select("lighthouse keeper wrote", in: "p2", web: try XCTUnwrap(peekTab.webView))
            BrowserWindowController.highlightSelection(in: browser, color: .green)
            expect(await waitUntil(timeout: 4) { self.records(peekTab, url: url).count == 1 })
            let made = try XCTUnwrap(records(peekTab, url: url).first)
            expect(await waitUntilAsync { await self.found(peekTab) == [made.id.uuidString] }, "\(await status(peekTab))")
            expect(await waitUntilAsync { await self.found(pageA) == [made.id.uuidString] }, "The tab under the Fold shows it too")
            let menu = try pageMenu(for: peekTab, in: browser)
            XCTAssertNotNil(menu.item(withIdentifier: "aere.menu.showHighlights"))
            BrowserWindowController.showHighlights(in: browser)
            XCTAssertEqual(browser.highlightsCard?.records.map(\.id), [made.id])
            browser.dismissOverlay()
            AereMotion.finishAll()
            browser.dismissOverlay()
            AereMotion.finishAll()
            controller.remove(made)
        }
    }

    // MARK: QA 5. Hostile titles and notes, private windows

    func testQAHostileTitlesNotesAndPrivateClean() async throws {
        setUpQA()
        let browser = try browser
        let url = fixtureURL("/hl/qa/title")
        let tab = try await openTabAndWait(url)
        let web = try webView(of: tab)
        let page = try aereTab(tab)
        expect(await waitForScript(page))
        try await select("enormous title", in: "t", web: web)
        expectEqual(await make(page), "ok")
        let id = try XCTUnwrap(controller.lastCreated)

        try await scenario("A 100,000-character title is cut to 300") {
            let record = try XCTUnwrap(controller.record(id))
            XCTAssertLessThanOrEqual(record.pageTitle.count, HighlightLimits.maxTitleLength)
            XCTAssertTrue(record.pageTitle.hasPrefix("<b>bold</b> TTT"))
        }

        try await scenario("A hostile note (markup, 100,000 characters, controls, bidi, many lines) is cleaned and stays plain text") {
            browser.showHighlightEditor(try XCTUnwrap(controller.record(id)))
            let card = try XCTUnwrap(browser.highlightEditCard)
            let hostile = "<script>alert(1)</script>\u{202E}first\u{0}\u{7}\nsecond\n" + String(repeating: "x\n", count: 50_000)
            card.noteBox.field.stringValue = hostile
            card.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification))
            let record = try XCTUnwrap(controller.record(id))
            XCTAssertLessThanOrEqual(record.note.count, HighlightLimits.maxNoteLength)
            XCTAssertTrue(record.note.hasPrefix("<script>alert(1)</script>first"), "Markup is kept as text; controls and bidi dropped: \(record.note.prefix(40))")
            XCTAssertFalse(record.note.unicodeScalars.contains { $0.value == 0x202E || $0.value == 0 })
            browser.dismissOverlay()
            AereMotion.finishAll()
            expectEqual(try await stored(tab).first?.note, record.note)

            let document = BrowserWindowController.noteDocument(for: [record])
            XCTAssertLessThan(document.blocks.count, 2_100)
            XCTAssertTrue(document.blocks.contains { $0.runs.contains { $0.text.contains("<script>alert(1)</script>first") } })
            let title = try XCTUnwrap(browser.sendHighlightsToNote([record]))
            XCTAssertFalse(title.isEmpty)
            let easelTitle = browser.addHighlightsToEasel([record], into: .newEasel)
            XCTAssertNotNil(easelTitle)
        }

        try await scenario("A private window: Note and Sketchbook refused, and closing it drops its highlights from memory") {
            let incognito = AereAppController.shared.openIncognitoWindow()
            let privateTab = try XCTUnwrap(incognito.openTab(url: fixtureURL("/hl/qa/blocks")) as? WebKitTab)
            expect(await waitForLoad(of: privateTab))
            expect(await waitForScript(privateTab))
            try await select("Kilo lima", in: "b", web: try XCTUnwrap(privateTab.webView))
            expectEqual(await make(privateTab, "pink"), "ok")
            let privateID = try XCTUnwrap(controller.lastCreated)
            let record = try XCTUnwrap(controller.record(privateID))
            let easelsBefore = try workspace.items.values.filter { $0.kind == .easel }.count
            XCTAssertNil(incognito.addHighlightsToEasel([record], into: .newEasel))
            XCTAssertNil(incognito.sendHighlightsToNote([record]))
            expectEqual(try workspace.items.values.filter { $0.kind == .easel }.count, easelsBefore)
            incognito.window?.close()
            AereMotion.finishAll()
            // The next page commit anywhere prunes what no open window of that profile can show.
            let next = try browser.openTab(url: fixtureURL("/hl/qa/blocks"))
            expect(await waitForLoad(of: next))
            expect(await waitUntil(timeout: 4) { self.controller.record(privateID) == nil }, "Gone with the window")
        }
    }

    // MARK: QA 6. Marker colours on light and dark pages, a very large page

    func testQAMarkersAreReadableAndHugePagesStayBounded() async throws {
        setUpQA()
        try await scenario("All four markers on a light and a dark page: text keeps 4.5 : 1 and the marker shows against the page") {
            for (name, text, page) in [("light", 0x111111, 0xFFFFFF), ("dark", 0xEEEEEE, 0x151515)] {
                let tab = try await openTabAndWait(fixtureURL("/hl/qa/\(name)"))
                let aere = try aereTab(tab)
                let web = try webView(of: tab)
                expect(await waitForScript(aere))
                func colour(_ hex: Int) -> NSColor {
                    NSColor(srgbRed: CGFloat((hex >> 16) & 255) / 255, green: CGFloat((hex >> 8) & 255) / 255, blue: CGFloat(hex & 255) / 255, alpha: 1)
                }
                for (index, color) in HighlightColor.allCases.enumerated() {
                    try await select("marker sits", in: "t\(index)", web: web)
                    expectEqual(await make(aere, color.rawValue), "ok")
                    let id = try XCTUnwrap(controller.lastCreated)
                    expect(await waitUntilAsync { (await self.found(aere)).contains(id.uuidString) })
                    let sample = try await markerPixel(id, page: aere, web: web, differentFrom: colour(page))
                    let inkL = luminance(colour(text)), markL = luminance(sample)
                    let contrast = (max(inkL, markL) + 0.05) / (min(inkL, markL) + 0.05)
                    XCTAssertGreaterThanOrEqual(contrast, 4.5, "\(name) \(color.rawValue): text on marker \(sample) is \(contrast)")
                    let bg = colour(page)
                    let distance = sqrt(pow(Double(sample.redComponent - bg.redComponent), 2) + pow(Double(sample.greenComponent - bg.greenComponent), 2)
                                        + pow(Double(sample.blueComponent - bg.blueComponent), 2)) * 255
                    XCTAssertGreaterThan(distance, 40, "\(name) \(color.rawValue) differs from the page: \(sample)")
                }
            }
        }

        try await scenario("A 4.4-million-character page: one pass stays bounded; text past the model's cap says so") {
            let url = fixtureURL("/hl/qa/huge")
            let tab = try await openTabAndWait(url, timeout: 60)
            let page = try aereTab(tab)
            let web = try webView(of: tab)
            expect(await waitForScript(page))
            try await select("Paragraph 12 of", in: "h12", web: web)
            expectEqual(await make(page), "ok")
            let id = try XCTUnwrap(controller.lastCreated)
            web.reload()
            _ = await waitForLoad(of: tab, timeout: 60)
            expect(await waitUntilAsync(timeout: 30) { (await self.found(page)).contains(id.uuidString) }, "\(await status(page))")
            let info = await status(page)
            print("HIGHLIGHTS-METRIC huge_page_chars=4400000 build_ms=\(String(format: "%.0f", info["buildMs"] as? Double ?? -1)) anchor_ms=\(String(format: "%.0f", info["anchorMs"] as? Double ?? -1))")
            XCTAssertLessThan(info["anchorMs"] as? Double ?? .infinity, 8_000)
            try await select("Paragraph 44000 of", in: "h44000", web: web)
            expectEqual(await make(page), "huge")
            expect(await waitUntil(timeout: 3) { self.controller.lastNotice?.contains("too long") == true })
        }
    }
}
