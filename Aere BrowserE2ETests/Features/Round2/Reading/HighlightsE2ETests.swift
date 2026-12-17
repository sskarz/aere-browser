@testable import Aere_Browser
import AppKit
import Foundation
import WebKit
import XCTest

/// (Reading round 2026-12-10) Highlights: real drags select the text, the page's right-click items and the floating
/// Scribble button make highlights, the page draws them through the CSS Custom Highlight API, they come back after a
/// reload, a relaunch and a same-document navigation, text that changed is listed as not found, and the
/// destinations (Note, Easel, Library) carry the quote and its source. User-story script and results:
/// docs/features/reading-2026-12-10.md ("Highlights").
@MainActor
final class HighlightsE2ETests: AereE2ETestCase {
    /// The "changed text" page serves its second version once this is set.
    private final class Switch: @unchecked Sendable {
        private let lock = NSLock()
        private var on = false
        var value: Bool {
            get { lock.withLock { on } }
            set { lock.withLock { on = newValue } }
        }
    }

    private let changed = Switch()

    override func setUpWithError() throws {
        // Before any tab exists: the Lead calls this from AereAppController.init once the feature merges.
        MainActor.assumeIsolated { HighlightsFeature.install() }
        try super.setUpWithError()
        MainActor.assumeIsolated { HighlightsController.shared.resetForTests() }
        registerFixtures()
    }

    override func tearDownWithError() throws {
        MainActor.assumeIsolated {
            HighlightsController.shared.resetForTests()
            AereMotion.finishAll()
        }
        try super.tearDownWithError()
    }

    // MARK: Fixtures

    static let style = """
        <style>body{font:18px/1.6 -apple-system,sans-serif;margin:30px 40px;background:#fff;color:#111;max-width:640px}
        @media (prefers-color-scheme: dark){body{background:#151515;color:#eee}}</style>
        """

    private func registerFixtures() {
        let long = String(repeating: "Long paragraph words keep going on and on. ", count: 150)
        let article = """
            <!doctype html><html><head><meta charset="utf-8"><title>Highlight Article</title>\(Self.style)</head><body>
            <h1 id="h">Tides and Harbours</h1>
            <p id="p1">Harbour pilots learn every sandbar of the estuary before they guide a ship.</p>
            <p id="p2">The lighthouse keeper wrote a careful log of every storm that passed the cape.</p>
            <p id="p3">On the north shore, the tide comes in twice a day and floods the low road.</p>
            <p id="p4">On the south shore, the tide comes in twice a day but the dunes hold it back.</p>
            <div style="display:contents"><section id="wrap"><p id="p5">Inside a box-less wrapper, the ferry timetable changes in winter.</p></section></div>
            <script>window.secretToken = "the lighthouse keeper wrote a careful log";</script>
            <div id="hidden" style="display:none">The lighthouse keeper wrote a careful log hidden</div>
            <p><input id="field" value="a form field value that should never be highlighted" size="50"></p>
            <iframe id="frame" srcdoc="<p>Harbour pilots learn every sandbar of the estuary.</p>" width="300" height="60"></iframe>
            <p id="long">\(long)</p>
            </body></html>
            """
        fixtureServer.registerRoute("/hl/article") { _ in .html(article) }
        let changed = changed
        fixtureServer.registerRoute("/hl/changing") { _ in
            let second = changed.value
                ? "<p id=\"c2\">This sentence was rewritten by the editors since.</p>"
                : "<p id=\"c2\">This sentence will be rewritten later by the editors.</p>"
            return .html("""
                <!doctype html><html><head><meta charset="utf-8"><title>Changing</title>\(Self.style)</head><body>
                <p id="c1">The first sentence never changes at all on this page.</p>\(second)</body></html>
                """)
        }
        fixtureServer.registerRoute("/hl/lazy") { _ in
            .html("""
                <!doctype html><html><head><meta charset="utf-8"><title>Lazy</title>\(Self.style)</head><body>
                <p id="l1">Loaded at once with the page.</p><div id="later"></div>
                <script>
                const late = () => { document.getElementById('later').innerHTML = '<p id="l2">This comment arrives a moment after the page loads.</p>'; };
                if (location.hash !== '#now') { setTimeout(late, 1500); } else { late(); }
                </script></body></html>
                """)
        }
        let spa = """
            <!doctype html><html><head><meta charset="utf-8"><title>Single Page</title>\(Self.style)</head><body>
            <nav><a id="toA" href="/hl/spa">First view</a> · <a id="toB" href="/hl/spa/b">Second view</a></nav>
            <main id="main"></main>
            <script>
            const views = { '/hl/spa': '<p id="s1">The first view talks about mountain passes and snow.</p>',
                            '/hl/spa/b': '<p id="s2">The second view talks about river deltas and silt.</p>' };
            const render = () => { document.getElementById('main').innerHTML = views[location.pathname] || ''; };
            document.querySelectorAll('nav a').forEach(a => a.addEventListener('click', e => {
              e.preventDefault(); history.pushState({}, '', a.getAttribute('href')); render(); }));
            window.addEventListener('popstate', render);
            render();
            </script></body></html>
            """
        fixtureServer.registerRoute("/hl/spa") { _ in .html(spa) }
        fixtureServer.registerRoute("/hl/spa/b") { _ in .html(spa) }
    }

    // MARK: Helpers

    /// Assertions whose arguments may `await` (XCTest's autoclosures can't, #55).
    func expect(_ value: Bool, _ message: String = "", file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(value, message, file: file, line: line)
    }

    func expectEqual<T: Equatable>(_ a: T, _ b: T, _ message: String = "", file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(a, b, message, file: file, line: line)
    }

    func unwrap<T>(_ value: T?, file: StaticString = #filePath, line: UInt = #line) throws -> T {
        try XCTUnwrap(value, file: file, line: line)
    }

    var controller: HighlightsController { HighlightsController.shared }

    func aereTab(_ tab: BrowserTabHandle) throws -> WebKitTab { try XCTUnwrap(tab as? WebKitTab) }

    /// The viewport rectangle of `phrase` inside the element `id` (page world; the test reads the page like a person).
    func rect(of phrase: String, in id: String, web: WKWebView, occurrence: Int = 0) async throws -> CGRect {
        let value = try await evaluateJavaScript("""
            (() => { const el = document.getElementById(\(jsString(id))); const phrase = \(jsString(phrase));
              const walker = document.createTreeWalker(el, NodeFilter.SHOW_TEXT); let n, seen = 0;
              while ((n = walker.nextNode())) { let at = -1;
                while ((at = n.data.indexOf(phrase, at + 1)) >= 0) { if (seen++ === \(occurrence)) {
                  const r = document.createRange(); r.setStart(n, at); r.setEnd(n, at + phrase.length);
                  el.scrollIntoView({block: 'center'}); const b = r.getBoundingClientRect(); return [b.left, b.top, b.width, b.height]; } } }
              return null; })()
            """, in: web) as? [Double]
        let numbers = try XCTUnwrap(value, "No “\(phrase)” in #\(id)")
        return CGRect(x: numbers[0], y: numbers[1], width: numbers[2], height: numbers[3])
    }

    func jsString(_ text: String) -> String {
        let data = try! JSONSerialization.data(withJSONObject: [text])
        let array = String(data: data, encoding: .utf8)!
        return String(array.dropFirst().dropLast())
    }

    func mouse(_ type: NSEvent.EventType, _ point: NSPoint, _ time: Double, in window: NSWindow) -> NSEvent {
        NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime + time,
                           windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1,
                           pressure: type == .leftMouseUp ? 0 : 1)!
    }

    /// A real drag over `phrase`: mouse down at its first character, drags across, mouse up at its end. The events go
    /// straight to the web view: the test host is never active, so a window would treat them as first clicks (#36).
    func dragSelect(_ phrase: String, in id: String, web: WKWebView, occurrence: Int = 0) async throws {
        let r = try await rect(of: phrase, in: id, web: web, occurrence: occurrence)
        try await Task.sleep(for: .milliseconds(150))
        let r2 = try await rect(of: phrase, in: id, web: web, occurrence: occurrence)
        let window = try XCTUnwrap(web.window)
        let y = r2.minY + min(r.height, r2.height) / 2
        let start = web.convert(NSPoint(x: r2.minX + 1, y: y), to: nil)
        let end = web.convert(NSPoint(x: r2.maxX - 1, y: y), to: nil)
        web.mouseDown(with: mouse(.leftMouseDown, start, 0, in: window))
        for step in 1...10 {
            let p = NSPoint(x: start.x + (end.x - start.x) * CGFloat(step) / 10, y: start.y)
            web.mouseDragged(with: mouse(.leftMouseDragged, p, 0.02 * Double(step), in: window))
            try await Task.sleep(for: .milliseconds(25))
        }
        web.mouseUp(with: mouse(.leftMouseUp, end, 0.3, in: window))
        let selected = await waitUntilAsync(timeout: 3) {
            let text = try? await self.evaluateJavaScript("getSelection().toString()", in: web) as? String
            return HighlightPageKey.folded(text ?? "") == HighlightPageKey.folded(phrase)
        }
        let text = try await evaluateJavaScript("getSelection().toString()", in: web) as? String
        XCTAssertTrue(selected, "The drag selected “\(text ?? "")”, not “\(phrase)”")
    }

    /// A real click on the page (straight to the web view).
    func click(at viewportPoint: CGPoint, web: WKWebView) {
        driver.clickDirectly(web, at: web.convert(NSPoint(x: viewportPoint.x, y: viewportPoint.y), to: nil))
    }

    func status(_ tab: WebKitTab) async -> [String: Any] {
        (await tab.evaluateInAereWorld("return window.__aereHL ? window.__aereHL.status() : null;") as? [String: Any]) ?? [:]
    }

    func found(_ tab: WebKitTab) async -> [String] { (await status(tab))["found"] as? [String] ?? [] }
    func missing(_ tab: WebKitTab) async -> [String] { (await status(tab))["missing"] as? [String] ?? [] }
    func drawn(_ tab: WebKitTab) async -> Int { (await status(tab))["drawn"] as? Int ?? -1 }

    /// The script answered its handshake (the page's highlights, if any, were handed over).
    func waitForScript(_ tab: WebKitTab, key: String? = nil) async -> Bool {
        await waitUntilAsync(timeout: 6) {
            let s = await self.status(tab)
            guard !s.isEmpty else { return false }
            if let key { return s["key"] as? String == key }
            return s["key"] is String
        }
    }

    func highlightRect(_ id: UUID, tab: WebKitTab) async -> CGRect? {
        guard let rects = await tab.evaluateInAereWorld("return window.__aereHL.rects(id);", arguments: ["id": id.uuidString]) as? [[Double]],
              let first = rects.first else { return nil }
        return CGRect(x: first[0], y: first[1], width: first[2], height: first[3])
    }

    func highlightText(_ id: UUID, tab: WebKitTab) async -> String? {
        await tab.evaluateInAereWorld("return window.__aereHL.text(id);", arguments: ["id": id.uuidString]) as? String
    }

    /// Right-clicks over a point of the page the way the page script sees it (the same "context" message a real
    /// right-click sends; a real right-click would run AppKit's modal menu loop in the test host).
    func contextClick(at point: CGPoint, tab: WebKitTab) async {
        _ = await tab.evaluateInAereWorld("return window.__aereHL.contextAt(x, y);", arguments: ["x": point.x, "y": point.y])
        _ = await waitUntil(timeout: 1) { false }
    }

    /// Select `phrase` with a real drag and highlight it through the page right-click "Highlight ▸ <colour>".
    @discardableResult
    func highlightByMenu(_ phrase: String, in id: String, color: HighlightColor = .yellow, tab: BrowserTabHandle,
                                 occurrence: Int = 0) async throws -> UUID {
        let web = try webView(of: tab)
        let page = try aereTab(tab)
        let before = controller.lastCreated
        try await dragSelect(phrase, in: id, web: web, occurrence: occurrence)
        let hasSelection = await waitUntil(timeout: 3) { self.controller.state(of: page.id)?.hasSelection == true }
        XCTAssertTrue(hasSelection, "The page reported its selection")
        try choosePageMenuItem("aere.menu.highlight.\(color.rawValue)", for: tab, in: browser)
        let made = await waitUntil(timeout: 4) { self.controller.lastCreated != nil && self.controller.lastCreated != before }
        XCTAssertTrue(made, "Highlight ▸ \(color.title) made a highlight")
        return try XCTUnwrap(controller.lastCreated)
    }

    func stored(_ tab: BrowserTabHandle) async throws -> [HighlightRecord] {
        let key = try XCTUnwrap(tab.state.url.flatMap(HighlightPageKey.key(for:)))
        let profile = try aereTab(tab).profile.id
        // A write queued before this read has run by the time it answers (one serial queue).
        let store = try workspace.store
        return await store?.highlights(profileID: profile, pageKey: key) ?? []
    }

    func pixel(at point: CGPoint, web: WKWebView) async -> NSColor? {
        let image: NSImage? = await withCheckedContinuation { c in web.takeSnapshot(with: nil) { image, _ in c.resume(returning: image) } }
        guard let image, let tiff = image.tiffRepresentation, let bitmap = NSBitmapImageRep(data: tiff) else { return nil }
        let scale = Double(bitmap.pixelsWide) / web.bounds.width
        return driver.srgbColor(in: bitmap, x: Int(point.x * scale), y: Int(point.y * scale))
    }

    /// (2026-12-12) With agents on, the selection popup has an Ask button after the colours: a real click hands the
    /// selected text (and the page's address and title) to the window's Agent pane, which opens with it as a token.
    func testSelectionPopupAskSendsTheSelectionToTheAgentPane() async throws {
        relaunchSession(storageID: UUID(), arguments: ["-AppleInterfaceStyle", "Light"])
        HighlightsController.shared.resetForTests()
        AereSettings.shared.setAgentsEnabled(true)
        defer { AereSettings.shared.setAgentsEnabled(false) }
        let tab = try await openTabAndWait(fixtureURL("/hl/article"))
        let web = try webView(of: tab)
        let page = try aereTab(tab)
        expect(await waitForScript(page))
        try await dragSelect("every sandbar of the estuary", in: "p1", web: web)
        let shown = await waitUntilAsync { (await self.status(page))["tools"] as? Bool == true }
        XCTAssertTrue(shown, "The popup shows after a real drag")
        let ask = try unwrap(await page.evaluateInAereWorld("return window.__aereHL.toolRect('agent');") as? [Double])
        XCTAssertGreaterThan(ask[2], 10, "The Ask button is shown while agents are on")
        let browser = try self.browser
        // The popup lives in the page (a shadow root), so the page's own snapshot shows it.
        let shot: NSImage? = await withCheckedContinuation { c in web.takeSnapshot(with: nil) { image, _ in c.resume(returning: image) } }
        if let tiff = shot?.tiffRepresentation, let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) {
            try? png.write(to: Self.snapshotDirectory.appendingPathComponent("highlights-selection-popup-ask.png"))
        }
        click(at: CGPoint(x: ask[0] + ask[2] / 2, y: ask[1] + ask[3] / 2), web: web)
        let handed = await waitUntil(timeout: 4) { browser.agentPaneController.pickedSelection != nil }
        XCTAssertTrue(handed, "A real click on Ask handed the selection to the pane")
        XCTAssertEqual(browser.agentPaneController.pickedSelection?.text, "every sandbar of the estuary")
        XCTAssertEqual(browser.agentPaneController.pickedSelection?.title, "Highlight Article")
        XCTAssertTrue(browser.isAgentPaneOpen, "the pane opened")
        XCTAssertTrue(browser.agentPaneController.visibleChips.contains(.selection))
    }

    // MARK: 1. The user story: highlight, reload, relaunch

    /// Select with a drag → Highlight ▸ Yellow from the page's right-click; select again → the floating button's
    /// green dot; both are drawn (yellow pixels on white), saved, drawn again after a reload and after a relaunch.
    func testHighlightByMenuAndFloatingButtonSurvivesReloadAndRelaunch() async throws {
        let storage = UUID()
        relaunchSession(storageID: storage, arguments: ["-AppleInterfaceStyle", "Light"])
        HighlightsController.shared.resetForTests()
        let tab = try await openTabAndWait(fixtureURL("/hl/article"))
        let web = try webView(of: tab)
        let page = try aereTab(tab)
        expect(await waitForScript(page))

        var yellow = UUID()
        try await scenario("Right-click ▸ Highlight ▸ Yellow over a dragged selection") {
            let menu = try pageMenu(for: tab, in: browser)
            XCTAssertNil(menu.item(withIdentifier: "aere.menu.highlight"), "No Highlight item without a selection")
            yellow = try await highlightByMenu("careful log of every storm", in: "p2", tab: tab)
            let drawnOK = await waitUntilAsync { let f = await self.found(page); let d = await self.drawn(page); return f == [yellow.uuidString] && d == 1 }
            expect(drawnOK, "Found and drawn: \(await status(page))")
            expectEqual(await highlightText(yellow, tab: page), "careful log of every storm")
            let selection = try await evaluateJavaScript("getSelection().toString()", in: web) as? String
            XCTAssertEqual(selection, "", "The selection is cleared once highlighted")
            let rows = try await stored(tab)
            XCTAssertEqual(rows.map(\.text), ["careful log of every storm"])
            XCTAssertEqual(rows.first?.prefix.count, HighlightLimits.contextLength)
            XCTAssertEqual(rows.first?.prefix.hasSuffix("The lighthouse keeper wrote a "), true, "Context runs across blocks, white space folded")
            XCTAssertEqual(rows.first?.color, .yellow)
            XCTAssertEqual(rows.first?.pageTitle, "Highlight Article")
            // The marker is really drawn: the word's background is yellow, the margin stays white.
            let r = try unwrap(await highlightRect(yellow, tab: page))
            let inside = try unwrap(await pixel(at: CGPoint(x: r.minX + 3, y: r.maxY - 3), web: web))
            let outside = try unwrap(await pixel(at: CGPoint(x: 12, y: r.maxY - 3), web: web))
            XCTAssertGreaterThan(inside.redComponent, 0.9)
            XCTAssertLessThan(inside.blueComponent, 0.8, "Yellow marker under the text: \(inside)")
            XCTAssertGreaterThan(outside.blueComponent, 0.95, "White margin: \(outside)")
            // The page's DOM is untouched.
            let html = try await evaluateJavaScript("document.getElementById('p2').innerHTML", in: web) as? String
            XCTAssertEqual(html, "The lighthouse keeper wrote a careful log of every storm that passed the cape.")
        }

        var green = UUID()
        try await scenario("The floating Scribble button's green dot") {
            try await dragSelect("every sandbar of the estuary", in: "p1", web: web)
            let shown = await waitUntilAsync { (await self.status(page))["tools"] as? Bool == true }
            XCTAssertTrue(shown, "The floating button shows after a real drag")
            let dot = try unwrap(await page.evaluateInAereWorld("return window.__aereHL.toolRect('green');") as? [Double])
            let before = controller.lastCreated
            click(at: CGPoint(x: dot[0] + dot[2] / 2, y: dot[1] + dot[3] / 2), web: web)
            let made = await waitUntil(timeout: 4) { self.controller.lastCreated != before }
            XCTAssertTrue(made, "A real click on the green dot made a highlight")
            green = try XCTUnwrap(controller.lastCreated)
            XCTAssertEqual(controller.record(green)?.color, .green)
            let both = await waitUntilAsync { Set(await self.found(page)) == [yellow.uuidString, green.uuidString] }
            XCTAssertTrue(both)
            expectEqual((await status(page))["tools"] as? Bool, false, "The button hides once used")
        }

        await scenario("A reload anchors both again") {
            web.reload()
            _ = await waitForLoad(of: tab)
            let back = await waitUntilAsync(timeout: 6) {
                let f = await self.found(page); let d = await self.drawn(page)
                return Set(f) == [yellow.uuidString, green.uuidString] && d == 2
            }
            expect(back, "After reload: \(await status(page))")
            expectEqual(await highlightText(green, tab: page), "every sandbar of the estuary")
        }

        try await scenario("A relaunch reads them from the store") {
            relaunchSession(storageID: storage, arguments: ["-AppleInterfaceStyle", "Light"])
            HighlightsController.shared.resetForTests()
            let again = try await openTabAndWait(fixtureURL("/hl/article"))
            let page = try aereTab(again)
            let back = await waitUntilAsync(timeout: 8) { Set(await self.found(page)) == [yellow.uuidString, green.uuidString] }
            expect(back, "After relaunch: \(await status(page))")
            expectEqual(await page.evaluateInAereWorld("return window.__aereHL.colourOf(id);", arguments: ["id": green.uuidString]) as? String, "green")
            saveSnapshot(window: try XCTUnwrap(browser.window), "highlights-light")
        }
    }

    // MARK: 2. Colour, note, remove

    /// Right-click over a highlight → Edit Highlight… (colour and note change at once and are saved); a click on a
    /// drawn highlight opens the same card; Remove takes it off the page and the store. Dark appearance.
    func testEditColourNoteAndRemove() async throws {
        relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Dark"])
        let tab = try await openTabAndWait(fixtureURL("/hl/article"))
        let web = try webView(of: tab)
        let page = try aereTab(tab)
        expect(await waitForScript(page))
        let id = try await highlightByMenu("tide comes in twice a day", in: "p3", color: .pink, tab: tab)
        _ = await waitUntilAsync { await self.found(page).contains(id.uuidString) }
        let r = try unwrap(await highlightRect(id, tab: page))
        let window = try XCTUnwrap(browser.window)

        try await scenario("Right-click over it ▸ Edit Highlight…: colour and note") {
            await contextClick(at: CGPoint(x: r.midX, y: r.midY), tab: page)
            let menu = try pageMenu(for: tab, in: browser)
            XCTAssertNotNil(menu.item(withIdentifier: "aere.menu.removeHighlight"))
            XCTAssertNotNil(menu.item(withIdentifier: "aere.menu.showHighlights"))
            try choosePageMenuItem("aere.menu.editHighlight", for: tab, in: browser)
            let card = try XCTUnwrap(browser.highlightEditCard)
            XCTAssertNotNil(driver.findView(identifier: "aere.highlightCard", in: window))
            let blue = try XCTUnwrap(driver.findView(identifier: "aere.highlight.color.blue", in: window) as? HighlightSwatchButton)
            XCTAssertEqual((driver.findView(identifier: "aere.highlight.color.pink", in: window) as? HighlightSwatchButton)?.isChosen, true)
            blue.performClick(nil)
            XCTAssertEqual(blue.accessibilityValue() as? String, "chosen")
            let recoloured = await waitUntilAsync {
                await page.evaluateInAereWorld("return window.__aereHL.colourOf(id);", arguments: ["id": id.uuidString]) as? String == "blue"
            }
            XCTAssertTrue(recoloured, "The page redraws in the new colour")
            driver.typeText("Check the tide tables", into: card.noteBox.field)
            XCTAssertEqual(controller.record(id)?.note, "Check the tide tables")
            saveSnapshot(window: window, "highlights-edit-dark")
            (driver.findView(identifier: "aere.highlight.done", in: window) as? NSButton)?.performClick(nil)
            AereMotion.finishAll()
            XCTAssertNil(try browser.highlightEditCard)
            let rows = try await stored(tab)
            XCTAssertEqual(rows.first?.color, .blue)
            XCTAssertEqual(rows.first?.note, "Check the tide tables")
        }

        try await scenario("A real click on the drawn highlight offers the same card") {
            _ = try await rect(of: "tide comes in twice a day", in: "p3", web: web)
            let now = try unwrap(await highlightRect(id, tab: page))
            click(at: CGPoint(x: now.midX, y: now.midY), web: web)
            let opened = await waitUntil(timeout: 3) { self.browser_highlightEditCard() != nil }
            XCTAssertTrue(opened)
            XCTAssertEqual(browser_highlightEditCard()?.noteBox.field.stringValue, "Check the tide tables")
        }

        try await scenario("Remove") {
            (driver.findView(identifier: "aere.highlight.remove", in: window) as? NSButton)?.performClick(nil)
            AereMotion.finishAll()
            let gone = await waitUntilAsync { let d = await self.drawn(page); let f = await self.found(page); return d == 0 && f.isEmpty }
            XCTAssertTrue(gone)
            expectEqual(try await stored(tab).count, 0)
            let menu = try pageMenu(for: tab, in: browser)
            XCTAssertNil(menu.item(withIdentifier: "aere.menu.showHighlights"), "Nothing left to show")
        }
    }

    private func browser_highlightEditCard() -> HighlightEditCard? {
        (try? browser)?.highlightEditCard
    }

    // MARK: 3. Anchoring: repeats, changed text, lazy content

    func testRepeatsChangedTextAndLazyContent() async throws {
        relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])

        try await scenario("The same words twice: the stored context picks the second") {
            let tab = try await openTabAndWait(fixtureURL("/hl/article"))
            let page = try aereTab(tab)
            expect(await waitForScript(page))
            let id = try await highlightByMenu("the tide comes in twice a day", in: "p4", tab: tab)
            XCTAssertEqual(controller.record(id)?.suffix.hasPrefix(" but the dunes"), true, "\(String(describing: controller.record(id)))")
            try webView(of: tab).reload()
            _ = await waitForLoad(of: tab)
            expect(await waitUntilAsync { await self.found(page) == [id.uuidString] })
            let drawnRect = try unwrap(await highlightRect(id, tab: page))
            let p4 = try await rect(of: "the tide comes in twice a day", in: "p4", web: try webView(of: tab))
            XCTAssertEqual(drawnRect.minY, p4.minY, accuracy: 2, "Anchored in the second paragraph, not the first")
        }

        try await scenario("Text that changed is listed as not found, never guessed") {
            changed.value = false
            let tab = try await openTabAndWait(fixtureURL("/hl/changing"))
            let page = try aereTab(tab)
            expect(await waitForScript(page))
            let kept = try await highlightByMenu("never changes at all", in: "c1", tab: tab)
            let lost = try await highlightByMenu("will be rewritten later", in: "c2", tab: tab)
            changed.value = true
            try webView(of: tab).reload()
            _ = await waitForLoad(of: tab)
            let reported = await waitUntilAsync { let m = await self.missing(page); let f = await self.found(page); return m == [lost.uuidString] && f == [kept.uuidString] }
            expect(reported, "\(await status(page))")
            XCTAssertEqual(controller.state(of: page.id)?.missing, [lost])
            BrowserWindowController.showHighlights(in: try browser)
            let card = try XCTUnwrap(try browser.highlightsCard)
            XCTAssertEqual(card.placements[lost], .missing)
            let window = try XCTUnwrap(try browser.window)
            XCTAssertNotNil(driver.findView(identifier: "aere.highlightsMissingHeader", in: window))
            XCTAssertEqual(driver.findView(identifier: "aere.highlightRow.\(lost.uuidString)", in: window)?.accessibilityValue() as? String, "missing")
            XCTAssertEqual(driver.findView(identifier: "aere.highlightRow.\(kept.uuidString)", in: window)?.accessibilityValue() as? String, "found")
            try browser.dismissOverlay()
            AereMotion.finishAll()
            expectEqual(try await stored(tab).count, 2, "A highlight not found is kept, not deleted")
        }

        try await scenario("Content added after load is found by the observer") {
            let tab = try await openTabAndWait(fixtureURL("/hl/lazy#now"))
            let page = try aereTab(tab)
            expect(await waitForScript(page))
            let id = try await highlightByMenu("arrives a moment after", in: "l2", tab: tab)
            try webView(of: tab).load(URLRequest(url: fixtureURL("/hl/lazy")))
            _ = await waitForLoad(of: tab)
            expect(await waitUntilAsync(timeout: 3) { await self.missing(page) == [id.uuidString] }, "Missing at first")
            expect(await waitUntilAsync(timeout: 5) { await self.found(page) == [id.uuidString] }, "Found once the text arrives")
            expectEqual((await status(page))["observing"] as? Bool, false, "The observer stops once everything is found")
        }
    }

    // MARK: 4. Same-document navigations

    /// pushState to another view clears the drawn highlights and asks for the new page's; Back brings them back.
    func testSinglePageNavigationsReanchor() async throws {
        relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let tab = try await openTabAndWait(fixtureURL("/hl/spa"))
        let web = try webView(of: tab)
        let page = try aereTab(tab)
        expect(await waitForScript(page))
        let first = try await highlightByMenu("mountain passes and snow", in: "s1", tab: tab)
        let keyA = try XCTUnwrap(HighlightPageKey.key(for: fixtureURL("/hl/spa")))
        let keyB = try XCTUnwrap(HighlightPageKey.key(for: fixtureURL("/hl/spa/b")))

        try await scenario("A real click on the page's pushState link") {
            let link = try await evaluateJavaScript("(() => { const b = document.getElementById('toB').getBoundingClientRect(); return [b.left + b.width / 2, b.top + b.height / 2]; })()", in: web) as? [Double]
            let point = try XCTUnwrap(link)
            click(at: CGPoint(x: point[0], y: point[1]), web: web)
            expect(await waitUntil(timeout: 3) { tab.state.url?.path() == "/hl/spa/b" })
            let switched = await waitUntilAsync(timeout: 4) {
                let s = await self.status(page)
                return s["key"] as? String == keyB && (s["drawn"] as? Int) == 0
            }
            expect(switched, "\(await status(page))")
            let second = try await highlightByMenu("river deltas and silt", in: "s2", tab: tab)
            XCTAssertEqual(controller.record(second)?.pageKey, keyB)
        }

        await scenario("Back (popstate) shows the first view's highlight again") {
            web.goBack()
            let back = await waitUntilAsync(timeout: 4) {
                let s = await self.status(page)
                return s["key"] as? String == keyA && (s["found"] as? [String]) == [first.uuidString]
            }
            expect(back, "\(await status(page))")
        }
    }

    // MARK: 5. Hostile pages and limits

    func testHostileContentAndLimits() async throws {
        relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let tab = try await openTabAndWait(fixtureURL("/hl/article"))
        let web = try webView(of: tab)
        let page = try aereTab(tab)
        expect(await waitForScript(page))

        try await scenario("Script and hidden text never count: the visible copy is the one drawn") {
            let id = try await highlightByMenu("wrote a careful log", in: "p2", tab: tab)
            web.reload()
            _ = await waitForLoad(of: tab)
            expect(await waitUntilAsync { await self.found(page) == [id.uuidString] })
            let drawnRect = try unwrap(await highlightRect(id, tab: page))
            let visible = try await rect(of: "wrote a careful log", in: "p2", web: web)
            XCTAssertEqual(drawnRect.minY, visible.minY, accuracy: 2)
        }

        try await scenario("Text inside a display: contents wrapper (MDN's <main>, #1377)") {
            let id = try await highlightByMenu("the ferry timetable changes", in: "p5", tab: tab)
            expect(await waitUntilAsync { (await self.found(page)).contains(id.uuidString) })
        }

        try await scenario("A selection over 5,000 characters is refused with a notice") {
            _ = try await evaluateJavaScript("""
                (() => { const el = document.getElementById('long'); el.scrollIntoView(); const r = document.createRange();
                  r.selectNodeContents(el); getSelection().removeAllRanges(); getSelection().addRange(r); return 0; })()
                """, in: web)
            _ = await waitUntil(timeout: 1) { self.controller.state(of: page.id)?.hasSelection == true }
            let before = try await stored(tab).count
            try choosePageMenuItem("aere.menu.highlight.yellow", for: tab, in: browser)
            expect(await waitUntil(timeout: 3) { self.controller.lastNotice?.contains("5,000") == true })
            expectEqual(try await stored(tab).count, before)
        }

        try await scenario("A form field's text is never highlighted") {
            _ = try await evaluateJavaScript("(() => { const f = document.getElementById('field'); f.focus(); f.select(); return 0; })()", in: web)
            let answer = await page.evaluateInAereWorld("return await window.__aereHL.create('yellow');") as? String
            XCTAssertEqual(answer, "editable")
            expect(await waitUntil(timeout: 2) { self.controller.lastNotice?.contains("form field") == true })
        }

        try await scenario("The page world can't reach the handler or the script") {
            let reach = try await evaluateJavaScript("""
                JSON.stringify({ handler: !!(window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.aereHighlights),
                  script: typeof window.__aereHL })
                """, in: web) as? String
            XCTAssertEqual(reach, #"{"handler":false,"script":"undefined"}"#)
        }

        try await scenario("Iframes are left alone (main frame only)") {
            let frameHasScript = try await evaluateJavaScript("""
                (() => { try { return typeof document.getElementById('frame').contentWindow.__aereHL; } catch (e) { return 'blocked'; } })()
                """, in: web) as? String
            XCTAssertEqual(frameHasScript, "undefined")
        }

        await scenario("Forged messages are refused natively") {
            let before = controller.rejectedMessages
            _ = await page.evaluateInAereWorld("""
                const h = window.webkit.messageHandlers.aereHighlights;
                await h.postMessage({ kind: 'create', url: 'https://bank.example/', title: 't', text: 'x', prefix: '', suffix: '', color: 'yellow' });
                await h.postMessage({ kind: 'result', key: 'nope', found: ['zzz'], missing: [] });
                await h.postMessage({ kind: 'mystery' });
                return 0;
                """)
            XCTAssertEqual(controller.rejectedMessages - before, 3)
            XCTAssertNil(controller.lastCreated.flatMap { controller.record($0) }.flatMap { $0.url.contains("bank.example") ? $0 : nil })
        }
    }

    // MARK: 5b. A 200 KB article: anchoring time and the per-page cap

    /// 200 stored highlights on a ~200 KB article are found and drawn in one pass (time printed as
    /// HIGHLIGHTS-METRIC); the 201st is refused with a notice.
    func testLargeArticleTimingAndPerPageCap() async throws {
        relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        var paragraphs: [String] = []
        for i in 0..<1_800 {
            paragraphs.append("<p id=\"q\(i)\">Paragraph \(i) of the long report describes harbour number \(i) and its many moorings in detail.</p>")
        }
        let html = "<!doctype html><html><head><meta charset=\"utf-8\"><title>Long Report</title>\(Self.style)</head><body>\(paragraphs.joined())</body></html>"
        XCTAssertGreaterThan(html.utf8.count, 195_000)
        fixtureServer.registerRoute("/hl/big") { _ in .html(html) }
        let tab = try await openTabAndWait(fixtureURL("/hl/big"))
        let page = try aereTab(tab)
        expect(await waitForScript(page))
        let url = fixtureURL("/hl/big")
        let key = try unwrap(HighlightPageKey.key(for: url))
        var ids: [UUID] = []
        for i in 0..<HighlightLimits.maxPerPage {
            let n = i * 7
            let record = HighlightRecord(id: UUID(), profileID: page.profile.id, pageKey: key, url: url.absoluteString,
                                         pageTitle: "Long Report", text: "describes harbour number \(n) and its",
                                         prefix: "Paragraph \(n) of the long report ", suffix: " many moorings in detail.",
                                         color: HighlightColor.allCases[i % 4], note: "", createdAt: Date().addingTimeInterval(Double(i)))
            XCTAssertTrue(controller.add(record, profile: page.profile))
            ids.append(record.id)
        }
        try webView(of: tab).reload()
        _ = await waitForLoad(of: tab)
        let all = await waitUntilAsync(timeout: 10) { (await self.found(page)).count == HighlightLimits.maxPerPage }
        expect(all, "\(await status(page))")
        let ms = (await status(page))["anchorMs"] as? Double ?? -1
        print("HIGHLIGHTS-METRIC article_bytes=\(html.utf8.count) highlights=\(HighlightLimits.maxPerPage) anchor_ms=\(String(format: "%.1f", ms))")
        XCTAssertLessThan(ms, 1_000, "Anchoring 200 highlights on a 200 KB page takes well under a second")
        expectEqual(await drawn(page), HighlightLimits.maxPerPage)

        let before = controller.lastCreated
        let web = try webView(of: tab)
        try await dragSelect("long report describes", in: "q3", web: web)
        _ = await waitUntil(timeout: 2) { self.controller.state(of: page.id)?.hasSelection == true }
        try choosePageMenuItem("aere.menu.highlight.yellow", for: tab, in: browser)
        expect(await waitUntil(timeout: 3) { self.controller.lastNotice?.contains("200 highlights") == true })
        XCTAssertEqual(controller.lastCreated, before, "The 201st is refused")
        expectEqual(try await stored(tab).count, HighlightLimits.maxPerPage)
    }

    // MARK: 6. Destinations: page card, Note, Easel, Library

    func testPageCardNoteEaselAndLibrary() async throws {
        relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let tab = try await openTabAndWait(fixtureURL("/hl/article"))
        let page = try aereTab(tab)
        expect(await waitForScript(page))
        let a = try await highlightByMenu("every sandbar of the estuary", in: "p1", tab: tab)
        let b = try await highlightByMenu("careful log of every storm", in: "p2", color: .green, tab: tab)
        let browser = try browser
        let window = try XCTUnwrap(browser.window)

        try scenario("Right-click ▸ Show Highlights… lists both; Send to Note") {
            try choosePageMenuItem("aere.menu.showHighlights", for: tab, in: browser)
            let card = try XCTUnwrap(browser.highlightsCard)
            XCTAssertEqual(card.records.map(\.id), [a, b])
            XCTAssertNotNil(driver.findView(identifier: "aere.highlightRow.\(a.uuidString)", in: window))
            let notesBefore = try workspace.items.values.filter { $0.kind == .note }.count
            let send = try XCTUnwrap(driver.findView(identifier: "aere.highlightSendToNote.\(a.uuidString)", in: window) as? NSButton)
            send.performClick(nil)
            let notes = try workspace.items.values.filter { $0.kind == .note }
            XCTAssertEqual(notes.count, notesBefore + 1)
            let note = try XCTUnwrap(notes.max { $0.createdAt < $1.createdAt })
            let document = try workspace.noteDocument(note.id)
            XCTAssertEqual(document.blocks.first?.runs.first?.text, "“every sandbar of the estuary”")
            XCTAssertEqual(document.blocks.first?.runs.first?.italic, true)
            let source = try XCTUnwrap(document.blocks.last?.runs.last)
            XCTAssertEqual(source.text, "Highlight Article")
            XCTAssertEqual(source.link, fixtureURL("/hl/article").absoluteString)
            XCTAssertTrue(card.noticeText.contains("Sent to the note"))
        }

        try scenario("Add All to Sketchbook ▸ New Sketchbook: a text card per quote with its source") {
            let card = try XCTUnwrap(browser.highlightsCard)
            _ = card
            try choose("aere.highlightsEasel.new", inPicker: "aere.highlightsAddAllToEasel", in: window)
            let easel = try XCTUnwrap(try workspace.items.values.filter { $0.kind == .easel }.max { $0.createdAt < $1.createdAt })
            let texts = try workspace.easelDocument(easel.id).texts.map(\.text)
            XCTAssertEqual(texts.count, 2)
            XCTAssertTrue(texts[0].hasPrefix("“every sandbar of the estuary”"))
            XCTAssertTrue(texts[1].contains(fixtureURL("/hl/article").absoluteString))
            browser.dismissOverlay()
            AereMotion.finishAll()
        }

        try await scenario("Remove in the card is at once; Undo puts the same record back, drawn on the page again") {
            ItemUndo.seconds = 60  // (a slow machine must not run out of Undo here)
            addTeardownBlock { MainActor.assumeIsolated { ItemUndo.seconds = ItemUndo.standardSeconds } }
            browser.showHighlights(for: page)
            let card = try XCTUnwrap(browser.highlightsCard)
            let before = try await stored(tab)
            (driver.findView(identifier: "aere.highlightRemove.\(a.uuidString)", in: window) as? NSButton)?.performClick(nil)
            XCTAssertEqual(card.records.map(\.id), [b])
            expect(await waitUntilAsync { await self.found(page) == [b.uuidString] })
            expectEqual(try await stored(tab).map(\.id), [b])
            let toast = try XCTUnwrap(browser.undoToasts.last)
            XCTAssertEqual(toast.message, "Removed “every sandbar of the estuary”")
            toast.onUndo?()
            XCTAssertEqual(card.records.map(\.id), [a, b], "Back in its place in the open card")
            expect(await waitUntilAsync { Set(await self.found(page)) == [a.uuidString, b.uuidString] }, "Drawn again")
            expectEqual(try await stored(tab), before, "The same record")
            browser.dismissOverlay()
            AereMotion.finishAll()
        }

        try await scenario("A double-click on Remove takes one highlight: the next one slid under the pointer") {
            browser.showHighlights(for: page)
            let card = try XCTUnwrap(browser.highlightsCard)
            window.layoutIfNeeded()
            let first = try XCTUnwrap(driver.findView(identifier: "aere.highlightRemove.\(a.uuidString)", in: window))
            let point = first.convert(NSPoint(x: first.bounds.midX, y: first.bounds.midY), to: nil)
            driver.clickInWindow(at: point, in: window)
            XCTAssertEqual(card.records.map(\.id), [b])
            window.layoutIfNeeded()
            let root = try XCTUnwrap(window.contentView)
            let under = root.hitTest(root.superview?.convert(point, from: nil) ?? point)
            XCTAssertEqual(under?.identifier?.rawValue, "aere.highlightRemove.\(b.uuidString)", "The next × is under the pointer now")
            driver.clickInWindow(at: point, in: window, clickCount: 2)
            XCTAssertEqual(card.records.map(\.id), [b], "The second click removes nothing")
            XCTAssertEqual(browser.undoToasts.count, 1)
            (under as? NSButton)?.performClick(nil)
            XCTAssertEqual(card.records.map(\.id), [], "A press from the keyboard or VoiceOver still works")
            browser.undoToasts.forEach { $0.onUndo?() }
            XCTAssertEqual(card.records.map(\.id), [a, b])
            browser.dismissOverlay()
            AereMotion.finishAll()
        }

        try await scenario("In a Paper Plane, which has no Undo, Remove Highlight… asks first") {
            let plane = try XCTUnwrap(AereAppController.shared.openLittleArc(url: fixtureURL("/hl/article")))
            defer { plane.window?.close() }
            let planePage = try aereTab(plane.tab)
            expect(await waitForLoad(of: planePage))
            expect(await waitUntilAsync { Set(await self.found(planePage)) == [a.uuidString, b.uuidString] })
            let box = try unwrap(await highlightRect(a, tab: planePage))
            await contextClick(at: CGPoint(x: box.midX, y: box.midY), tab: planePage)
            @MainActor func choose() throws -> ItemDeleteConfirm {
                let item = try XCTUnwrap(try pageMenu(for: planePage, in: browser).item(withIdentifier: "aere.menu.removeHighlight"))
                XCTAssertEqual(item.title, "Remove Highlight…")
                try choosePageMenuItem("aere.menu.removeHighlight", for: planePage, in: browser)
                return try XCTUnwrap(ItemDeleteConfirm.last)
            }
            // (Lesson #2224) Its card and its list open in a browser window, so neither is offered here; they were, and did nothing.
            let planeMenu = try pageMenu(for: planePage, in: browser)
            for id in ["aere.menu.editHighlight", "aere.menu.showHighlights"] { XCTAssertNil(planeMenu.item(withIdentifier: id), id) }
            let ask = try choose()
            XCTAssertEqual(ask.questionLabel.stringValue, "Remove the highlight “every sandbar of the estuary”? It can't be brought back.")
            ask.cancel()
            ask.confirm()
            expectEqual(try await stored(tab).map(\.id), [a, b], "Cancel removes nothing")
            try choose().confirm()
            expect(await waitUntilAsync { await self.found(planePage) == [b.uuidString] })
            expectEqual(try await stored(tab).map(\.id), [b])
        }
    }

    // MARK: 7. Private windows, profiles, Easel selected

    func testIncognitoProfilesAndEaselSelected() async throws {
        relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let normal = try browser
        let tab = try await openTabAndWait(fixtureURL("/hl/article"))
        let page = try aereTab(tab)
        expect(await waitForScript(page))
        let mine = try await highlightByMenu("every sandbar of the estuary", in: "p1", tab: tab)

        try await scenario("A private window: drawn, kept in memory only, never shown to the normal profile") {
            let incognito = AereAppController.shared.openIncognitoWindow()
            let privateTab = try XCTUnwrap(incognito.openTab(url: fixtureURL("/hl/article")) as? WebKitTab)
            expect(await waitForLoad(of: privateTab))
            expect(await waitForScript(privateTab))
            expectEqual(await found(privateTab), [], "The normal profile's highlight isn't in the private window")
            let web = try XCTUnwrap(privateTab.webView)
            try await dragSelect("careful log of every storm", in: "p2", web: web)
            let answer = await privateTab.evaluateInAereWorld("return await window.__aereHL.create('blue');") as? String
            XCTAssertEqual(answer, "ok")
            let id = try XCTUnwrap(controller.lastCreated)
            expect(await waitUntilAsync { await self.found(privateTab) == [id.uuidString] })
            let store = try workspace.store
            expectEqual(await store?.highlightCount(profileID: privateTab.profile.id), 0, "Never in SQL")
            expectEqual(try await stored(tab).map(\.id), [mine], "The normal profile's rows are unchanged")
            privateTab.webView?.reload()
            expect(await waitUntilAsync(timeout: 6) { await self.found(privateTab) == [id.uuidString] }, "Kept for the session")
            incognito.showHighlights(for: privateTab)
            let card = try XCTUnwrap(incognito.highlightsCard)
            XCTAssertFalse(card.sendAllButton.isEnabled, "Notes and Sketchbooks are refused in private windows")
            XCTAssertNil(incognito.sendHighlightsToNote(card.records))
            card.actions.remove(try XCTUnwrap(card.records.first))
            XCTAssertEqual(card.records, [])
            incognito.undoToasts.last?.onUndo?()
            XCTAssertEqual(card.records.map(\.id), [id], "Undo works here too")
            expectEqual(await store?.highlightCount(profileID: privateTab.profile.id), 0, "…and still never in SQL")
            incognito.dismissOverlay()
            incognito.window?.close()
            AereMotion.finishAll()
        }

        try await scenario("Another profile sees none of them") {
            let made = try workspace.createProfileWithSpace(name: "Work")
            normal.switchToSpace(made.space.id)
            let other = try await openTabAndWait(fixtureURL("/hl/article"))
            let otherPage = try aereTab(other)
            expect(await waitForScript(otherPage))
            expectEqual(await found(otherPage), [])
            expectEqual(await drawn(otherPage), 0)
            let store = try workspace.store
            expectEqual(await store?.highlightCount(profileID: made.profile.id), 0)
        }

        try scenario("With a Sketchbook selected there is no page to act on") {
            _ = try XCTUnwrap(normal.newEasel())
            let refused = normal.highlightsTargetTab
            XCTAssertNil(refused)
            BrowserWindowController.showHighlights(in: normal)
            XCTAssertNil(normal.highlightsCard)
        }
    }
}
