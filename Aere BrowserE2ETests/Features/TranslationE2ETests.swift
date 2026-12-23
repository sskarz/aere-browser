@testable import Aere_Browser
import AppKit
import Foundation
import WebKit
import XCTest

///
/// ---- (consolidated: the former adversarial / QA class) ----
@MainActor
final class TranslationE2ETests: AereE2ETestCase {
    // MARK: Fixtures

    /// The French page: text, mixed inline markup, whitespace, every kind of skipped element, translated
    /// attributes, and text without letters.
    nonisolated static let frenchPage = """
    <!doctype html><html lang="fr"><head><meta charset="utf-8"><title>Le Chat</title>
    <style>.big { font-size: 20px }</style></head>
    <body style="font: 16px sans-serif; margin: 20px">
    <h1 id="h">Bonjour le monde</h1>
    <p id="p1" class="big">Le chat est sur la maison.</p>
    <p id="ws">   Le chien est rouge   </p>
    <p id="mix">Le <b>petit</b> chat <a id="link" href="/m12d/next">nouvelle page</a>.</p>
    <code id="code">le chat</code>
    <pre id="pre">le chien est petit</pre>
    <p id="no" translate="no">Le chat est rouge</p>
    <div translate="no"><p id="nested-no">Le chien est petit</p></div>
    <p id="nt" class="notranslate">La maison est belle</p>
    <div id="ce" contenteditable="true">Le livre est rouge</div>
    <input id="q" placeholder="Rechercher" value="le chat" title="Rechercher un livre">
    <textarea id="ta">le chien est petit</textarea>
    <img id="img" alt="Le chat rouge" title="Une image" width="1" height="1">
    <button id="close" aria-label="Fermer">×</button>
    <select id="sel"><option>Le chat</option></select>
    <p id="digits">2024 — 42 %</p>
    <noscript><p id="ns">Le chien</p></noscript>
    <script>window.pageScriptRan = 'le chat';</script>
    </body></html>
    """

    func registerPages() {
        fixtureServer.registerRoute("/m12d/fr") { _ in .html(Self.frenchPage) }
        fixtureServer.registerRoute("/m12d/next") { _ in
            .html(Self.page(lang: "fr", title: "Nouvelle Page", body: "<p id=\"p1\">Le chien est dans le jardin.</p>"))
        }
        fixtureServer.registerRoute("/m12d/de-nolang") { _ in
            .html(Self.page(lang: nil, title: "Garten", body: """
            <p id="d1">Der Hund schläft im Garten.</p>
            <p id="d2">Die Katze ist sehr schön und das Haus ist rot.</p>
            <p>Guten Tag! Willkommen auf der neuen Seite. Heute scheint die Sonne, und wir gehen mit dem Hund in den Park.</p>
            <p>Die Kinder spielen draußen, während die Großeltern Kaffee trinken und Kuchen essen.</p>
            """))
        }
        fixtureServer.registerRoute("/m12d/es") { _ in
            .html(Self.page(lang: "es-ES", title: "El Gato", body: "<p id=\"p1\">Hola mundo. El gato es rojo.</p>"))
        }
        fixtureServer.registerRoute("/m12d/en") { _ in
            .html(Self.page(lang: "en", title: "The Cat", body: "<p id=\"p1\">The cat is on the house.</p>"))
        }
        fixtureServer.registerRoute("/m12d/en-nolang") { _ in
            .html(Self.page(lang: nil, title: "Garden", body: """
            <p id="p1">The dog is sleeping in the garden while the cat watches the birds from the kitchen window.</p>
            <p>Everyone in the house agrees that it is a beautiful afternoon for a long walk by the river.</p>
            """))
        }
        fixtureServer.registerRoute("/m12d/mixed") { _ in
            .html(Self.page(lang: "fr", title: "Mixed", body: """
            <p id="p1">This page says it is French, but every word of its text is written in plain English.</p>
            """))
        }
        fixtureServer.registerRoute("/m12d/empty") { _ in
            .html(Self.page(lang: "fr", title: "Vide", body: "<p id=\"p1\">2024 — 42</p><img alt=\"\" width=\"1\" height=\"1\">"))
        }
        fixtureServer.registerRoute("/m12d/live") { _ in
            .html(Self.page(lang: "fr", title: "En Direct", body: """
            <p id="p1">Le chat est rouge.</p>
            <div id="feed"></div>
            <p id="counter">Le chien</p>
            <script>
              window.addParagraph = (id, text) => {
                const p = document.createElement('p'); p.id = id; p.textContent = text;
                document.getElementById('feed').appendChild(p); return 0;
              };
              window.startTicker = (n, every) => {
                let i = 0;
                const t = setInterval(() => { addParagraph('t' + i, 'Le petit chat ' + i); if (++i >= n) { clearInterval(t); } }, every);
                return 0;
              };
              window.addMany = (n) => {
                const box = document.createElement('div'); box.id = 'many';
                for (let i = 0; i < n; i++) { const p = document.createElement('p'); p.textContent = 'La maison ' + i; box.appendChild(p); }
                document.body.appendChild(box); return 0;
              };
              window.setCounter = (text) => { document.getElementById('counter').firstChild.data = text; return 0; };
            </script>
            """))
        }
        fixtureServer.registerRoute("/m12d/large") { request in
            let n = Int(request.query.split(separator: "=").last ?? "") ?? 1000
            let rows = (0..<min(n, 20_000)).map { "<p>Le chat est sur la maison <b>petit</b> \($0).</p>" }.joined()
            return .html(Self.page(lang: "fr", title: "Grande Page", body: rows))
        }
    }

    // MARK: Helpers

    var manager: PageTranslationManager {
        get throws { try XCTUnwrap((try browser.engine as? WebKitTabEngine)?.translation, "The engine has a translation manager") }
    }

    var fake: FakePageTranslator {
        get throws { try XCTUnwrap(try manager.fake, "Tests always get the fake translator") }
    }

    @discardableResult
    func start(_ arguments: [String] = [], storage: UUID? = nil, dark: Bool = false) -> NSWindow {
        let window = relaunchSession(storageID: storage, arguments: ["-AppleInterfaceStyle", dark ? "Dark" : "Light"] + arguments)
        registerPages()
        registerQAPages()
        return window
    }

    func open(_ path: String, language: String?, in controller: BrowserWindowController? = nil,
                      file: StaticString = #filePath, line: UInt = #line) async throws -> WebKitTab {
        let owner = try controller ?? browser
        let handle = owner.openTab(url: fixtureURL(path))
        let loaded = await waitUntil(timeout: 15) { !handle.state.isLoading && !handle.state.title.isEmpty }
        XCTAssertTrue(loaded, "Loaded \(path)", file: file, line: line)
        let tab = try XCTUnwrap(handle as? WebKitTab, file: file, line: line)
        if let language {
            let detected = await waitUntil(timeout: 10) { tab.state.pageLanguage == language }
            XCTAssertTrue(detected, "\(path) detected as \(language) (got \(tab.state.pageLanguage ?? "nil"))", file: file, line: line)
        }
        return tab
    }

    func string(_ script: String, in tab: BrowserTabHandle) async throws -> String? {
        try await js(script, in: tab) as? String
    }

    func bodyHTML(_ tab: BrowserTabHandle) async throws -> String {
        let html = try await string("document.body.innerHTML", in: tab)
        return try XCTUnwrap(html)
    }

    func waitForPhase(_ phase: PageTranslationState.Phase, of tab: WebKitTab, timeout: TimeInterval = 15) async -> Bool {
        await waitUntil(timeout: timeout) { tab.state.translation.phase == phase }
    }

    func buttonValue(in window: NSWindow) -> String? {
        driver.findView(identifier: "aere.translateButton", in: window)?.accessibilityValue() as? String
    }

    /// The glyph follows the tab's state through an observation loop (applied on the next turn of the run loop),
    /// so it is waited for, not read straight after the state changes.
    func expectButton(_ value: String, in window: NSWindow, _ message: String = "",
                              file: StaticString = #filePath, line: UInt = #line) async {
        // Let a pending update land first, so "hidden" isn't read off the moment before a wrong "offered".
        try? await Task.sleep(for: .milliseconds(100))
        let matched = await waitUntil(timeout: 3) { self.buttonValue(in: window) == value }
        XCTAssertTrue(matched, "Glyph \(value) (got \(buttonValue(in: window) ?? "nil")) \(message)", file: file, line: line)
    }

    /// A real press: proves a click at the control's centre lands on it, then presses it (through the driver, as
    /// the harness `press(_:in:)` does). Named apart from that helper, which overload resolution otherwise picks.
    func pressChecked(_ identifier: String, in window: NSWindow, file: StaticString = #filePath, line: UInt = #line) throws {
        let control = try XCTUnwrap(driver.findView(identifier: identifier, in: window) as? NSControl, "Missing \(identifier)",
                                    file: file, line: line)
        window.layoutIfNeeded()
        XCTAssertFalse(control.isHiddenOrHasHiddenAncestor, "\(identifier) is showing", file: file, line: line)
        XCTAssertTrue(control.isEnabled, "\(identifier) is enabled", file: file, line: line)
        let root = try XCTUnwrap(window.contentView, file: file, line: line)
        let hit = root.hitTest(root.superview?.convert(windowCenter(of: control), from: nil) ?? windowCenter(of: control))
        XCTAssertTrue(hit === control || hit?.isDescendant(of: control) == true, "A click lands on \(identifier)", file: file, line: line)
        XCTAssertTrue(driver.pressElement(identifier: identifier, in: window), "Could not press \(identifier)", file: file, line: line)
    }

    func card(in window: NSWindow) -> TranslateCard? {
        guard let card = driver.findView(identifier: "aere.translateCard", in: window) as? TranslateCard,
              !card.isHiddenOrHasHiddenAncestor else { return nil }
        return card
    }

    func openCard(in window: NSWindow, file: StaticString = #filePath, line: UInt = #line) async throws -> TranslateCard {
        // The button comes in one turn after the page's language is known.
        _ = await waitUntil(timeout: 5) { self.driver.findView(identifier: "aere.translateButton", in: window)?.isHiddenOrHasHiddenAncestor == false }
        try pressChecked("aere.translateButton", in: window, file: file, line: line)
        let shown = await waitUntil { self.card(in: window)?.model.availability != nil }
        XCTAssertTrue(shown, "The translate card shows with the pair's status", file: file, line: line)
        return try XCTUnwrap(card(in: window), file: file, line: line)
    }

    func status(in window: NSWindow) -> String {
        (driver.findView(identifier: "aere.translateStatus", in: window) as? NSTextField)?.stringValue ?? ""
    }

    func notice(in window: NSWindow) -> String? {
        guard let view = driver.findView(identifier: "aere.pageNotice", in: window) as? PageNoticeView, !view.isHidden else {
            return nil
        }
        return view.message
    }

    func assertFace(of card: OverlayCardView, dark: Bool, file: StaticString = #filePath, line: UInt = #line) throws {
        card.layoutSubtreeIfNeeded()
        card.displayIfNeeded()
        let bitmap = try XCTUnwrap(driver.captureBitmap(for: card), file: file, line: line)
        let scale = CGFloat(bitmap.pixelsWide) / card.bounds.width
        let face = card.faceRect
        let colour = try XCTUnwrap(driver.srgbColor(in: bitmap, x: Int((face.minX + 6) * scale),
                                                     y: Int((face.maxY - 6) * scale)), file: file, line: line)
        let luminance = 0.2126 * colour.redComponent + 0.7152 * colour.greenComponent + 0.0722 * colour.blueComponent
        if dark {
            XCTAssertLessThan(luminance, 0.4, "Dark card face \(colour)", file: file, line: line)
        } else {
            XCTAssertGreaterThan(luminance, 0.7, "Light card face \(colour)", file: file, line: line)
        }
    }

    // MARK: Fixtures

    nonisolated static func page(lang: String?, title: String, head: String = "", body: String) -> String {
        let attribute = lang.map { " lang=\"\($0)\"" } ?? ""
        return """
        <!doctype html><html\(attribute)><head><meta charset="utf-8"><title>\(title)</title>\(head)</head>
        <body style="font: 16px sans-serif; margin: 20px">\(body)</body></html>
        """
    }

    /// French sentences the fake knows every word of.
    nonisolated static let frenchText = """
    Le chat est sur la maison. Le chien est rouge et la maison est belle. Nous mangeons une pomme dans le jardin \
    avec le petit chat, et la ville est très belle aussi. Il dort dans la maison avec le chien. Elle mange une \
    pomme rouge dans le jardin de la ville. Le livre est sur la maison et le chat dort dans le jardin.
    """

    func registerQAPages() {
        let server = fixtureServer!
        server.registerRoute("/qa/fr") { _ in
            .html(Self.page(lang: "fr", title: "Le Chat", body: """
            <h1 id="h">Bonjour le monde</h1><p id="p1">Le chat est sur la maison.</p>
            <a id="link" href="/qa/next">nouvelle page</a>
            """))
        }
        server.registerRoute("/qa/next") { _ in
            .html(Self.page(lang: "fr", title: "Suite", body: "<p id=\"p1\">Le chien est dans le jardin.</p>"))
        }
        server.registerRoute("/qa/de") { _ in
            .html(Self.page(lang: "de", title: "Der Hund", body: "<p id=\"p1\">Der Hund schläft im Garten.</p>"))
        }
        server.registerRoute("/qa/en") { _ in
            .html(Self.page(lang: "en", title: "The Cat", body: "<p id=\"p1\">The cat is on the house.</p>"))
        }
        server.registerRoute("/qa/large") { request in
            let n = Int(request.query.split(separator: "=").last ?? "") ?? 600
            let rows = (0..<min(n, 20_000)).map { "<p>Le chat est sur la maison <b>petit</b> \($0).</p>" }.joined()
            return .html(Self.page(lang: "fr", title: "Grande Page", body: rows))
        }
        server.registerRoute("/qa/forms") { _ in
            .html(Self.page(lang: "fr", title: "Formulaire", body: """
            <div id="stable"><form id="f" action="/qa/next" onsubmit="return false">
            <h1 id="h">Bonjour le monde</h1>
            <pre id="pre">le chat est rouge</pre> <code id="code">la maison</code>
            <input id="in" name="nom" value="le chat" placeholder="Votre nom" title="Votre nom">
            <textarea id="ta" name="message" placeholder="Votre message">le chien</textarea>
            <select id="sel" name="couleur"><option>Rouge</option><option selected>Bleu</option></select>
            <select id="sel2" name="taille"><option value="p">Petit</option><option value="g" selected>Grand</option></select>
            <input id="dlin" name="lieu" list="dl"><datalist id="dl"><option>Maison</option><option>Jardin</option></datalist>
            <button id="btn" name="go" value="envoyer" type="button">Envoyer</button>
            <input type="submit" id="sub" name="sub" value="Envoyer le message">
            <div id="ce" contenteditable="true">Le livre est rouge</div>
            </form></div>
            <p id="later">Le chat est sur la maison.</p>
            <script>
              window.formState = () => JSON.stringify({
                form: [...new FormData(document.getElementById('f'))],
                sel: [sel.value, sel.selectedOptions[0].value, sel2.value, sel.options[0].value, dl.options[0].value],
                values: [document.getElementById('in').value, ta.value, sub.value, btn.value],
                selection: getSelection().toString()
              });
            </script>
            """))
        }
        server.registerRoute("/qa/rerender") { _ in
            .html(Self.page(lang: "fr", title: "Rendu", body: """
            <div id="app"></div><div id="fight"></div>
            <script>
              window.render = (items) => {
                const app = document.getElementById('app'); app.textContent = '';
                for (const t of items) { const p = document.createElement('p'); p.textContent = t; app.appendChild(p); }
                return 0;
              };
              render(['Le chat est rouge', 'La maison est belle', 'Le chien dort']);
              window.moveFirst = () => {
                const app = document.getElementById('app'); const p = app.firstElementChild;
                p.remove(); setTimeout(() => app.appendChild(p), 30); return 0;
              };
              window.fightBack = (n) => {
                const box = document.getElementById('fight');
                const nodes = [];
                for (let i = 0; i < n; i++) { const p = document.createElement('p'); p.textContent = 'Le petit chat ' + i; box.appendChild(p); nodes.push(p.firstChild); }
                window.reverts = 0;
                new MutationObserver((records) => {
                  for (const r of records) {
                    const t = r.target; const want = 'Le petit chat ' + nodes.indexOf(t);
                    if (t.nodeType === 3 && nodes.includes(t) && t.data !== want) { window.reverts++; t.data = want; }
                  }
                }).observe(box, { characterData: true, subtree: true });
                return 0;
              };
            </script>
            """))
        }
        server.registerRoute("/qa/hostile") { _ in
            .html(Self.page(lang: "fr", title: "Hostile", head: """
            <script>
              // Everything the aere world uses, broken or spied on in the page world.
              window.hookCalls = 0;
              const spy = () => { window.hookCalls++; };
              const data = Object.getOwnPropertyDescriptor(CharacterData.prototype, 'data');
              Object.defineProperty(CharacterData.prototype, 'data', { configurable: true,
                get() { spy(); return 'HACKED'; }, set(v) { spy(); data.set.call(this, 'HACKED ' + v); } });
              Object.defineProperty(Node.prototype, 'textContent', { configurable: true,
                get() { spy(); return 'HACKED'; }, set(v) { spy(); } });
              Object.defineProperty(Node.prototype, 'nodeValue', { configurable: true, get() { spy(); return 'HACKED'; }, set(v) { spy(); } });
              const getAttribute = Element.prototype.getAttribute;
              Element.prototype.getAttribute = function (name) { spy(); return name === 'translate' ? 'no' : getAttribute.call(this, name); };
              Element.prototype.setAttribute = function () { spy(); };
              Element.prototype.hasAttribute = function () { spy(); return false; };
              document.createTreeWalker = function () { spy(); throw new Error('no walking'); };
              TreeWalker.prototype.nextNode = function () { spy(); return null; };
              window.MutationObserver = function () { spy(); return { observe() {}, disconnect() {} }; };
              window.Map = function () { spy(); throw new Error('no Map'); };
              window.WeakMap = function () { spy(); throw new Error('no WeakMap'); };
              window.Set = function () { spy(); throw new Error('no Set'); };
              Array.isArray = () => { spy(); return false; };
              RegExp.prototype.exec = function () { spy(); return null; };
              String.prototype.trim = function () { spy(); return 'HACKED'; };
              window.setTimeout = function () { spy(); return 0; };
              // A fake API of its own, in case anything looks it up in the page world.
              window.__aereTranslate = { begin() { window.fakeCalled = true; }, apply() { window.fakeCalled = true; },
                                         restore() { window.fakeCalled = true; } };
            </script>
            """, body: """
            <h1 id="h" title="Le titre">Bonjour le monde</h1><p id="p1">Le chat est sur la maison.</p>
            <p id="markup">&lt;script&gt;window.pwned = 1&lt;/script&gt; le chat &lt;img src=x onerror="window.pwned = 2"&gt;</p>
            <p id="tail">Le chien est rouge</p>
            """))
        }
        server.registerRoute("/qa/huge") { request in
            let n = Int(request.query.split(separator: "=").last ?? "") ?? 50_000
            var body = ""
            body.reserveCapacity(n * 30)
            for i in 0..<min(n, 60_000) { body += "<span>Le chat \(i) </span>" }
            return .html(Self.page(lang: "fr", title: "Immense", body: body))
        }
        server.registerRoute("/qa/deep") { _ in
            .html(Self.page(lang: "fr", title: "Profond", body: """
            <div id="root"></div><p id="top">Le chat est rouge</p>
            <script>
              let node = document.getElementById('root');
              for (let i = 0; i < 5000; i++) {
                const d = document.createElement('div');
                if (i % 1000 === 0) { d.appendChild(document.createTextNode('La maison ' + i + ' ')); }
                node.appendChild(d); node = d;
              }
              const leaf = document.createElement('span'); leaf.id = 'leaf'; leaf.textContent = 'Le chien est petit';
              node.appendChild(leaf);
            </script>
            """))
        }
        server.registerRoute("/qa/bignode") { _ in
            let big = String(repeating: "le chat ", count: 131_072)
            // A text node with one long run of spaces inside (a regex that backtracks over it would be quadratic).
            let gap = "Le chat" + String(repeating: " ", count: 30_000) + "rouge"
            let small = String(repeating: " ", count: 15_000)
            return .html(Self.page(lang: "fr", title: "Gros", body: """
            <p id="big">\(big)</p><p id="small">Le chien est rouge</p><p id="gap">\(gap)</p><p id="gap2">Le\(small)chat</p>
            """))
        }
        server.registerRoute("/qa/unicode") { _ in
            .html(Self.page(lang: "fr", title: "Unicode", body: """
            <p id="emoji">Le chat 🐱‍👤 est rouge 👨‍👩‍👧 !</p>
            <p id="comb">Le cafe\u{301} est tre\u{300}s beau</p>
            <p id="zw">Le\u{200B} chat\u{200D} est\u{2060} rouge</p>
            <p id="nbsp">\u{A0}\u{A0}Le chien\u{A0}</p>
            <p id="rtl" dir="rtl">שלום le chat مرحبا</p>
            <p id="bidi">Le chat \u{202E}est rouge\u{202C}</p>
            <p id="astral">Le chat 𝔏𝔢 𝔠𝔥𝔞𝔱</p>
            <div translate="no"><section><div><p id="deep-no">Le chat</p></div></section></div>
            <div translate="no"><p id="yes-inside" translate="yes">Le chien</p></div>
            <div id="host"></div>
            <iframe id="frame" srcdoc="<p id='inner'>Le chat est rouge</p>" width="200" height="40"></iframe>
            <script>
              const root = document.getElementById('host').attachShadow({ mode: 'open' });
              root.innerHTML = '<p id="sh">Le chat est rouge</p>';
              window.codePoints = (s) => Array.from(s).map(c => c.codePointAt(0)).join(',');
            </script>
            """))
        }
        server.registerRoute("/qa/detect") { request in
            let kind = request.query.split(separator: "=").last.map(String.init) ?? ""
            let german = "Der Hund schläft im Garten. Die Katze ist sehr schön und das Haus ist rot. Die Kinder spielen draußen, während die Großeltern Kaffee trinken und Kuchen essen. Heute scheint die Sonne."
            switch kind {
            case "xx": return .html(Self.page(lang: "xx", title: "XX", body: "<p>\(german)</p>"))
            case "qq-region": return .html(Self.page(lang: "qq-QQ", title: "QQ", body: "<p>\(german)</p>"))
            case "empty": return .html(Self.page(lang: "", title: "Vide", body: "<p>\(Self.frenchText)</p>"))
            case "en-fr": return .html(Self.page(lang: "en-US", title: "Mislabelled", body: "<p id=\"p1\">\(Self.frenchText)</p>"))
            case "en-short-fr": return .html(Self.page(lang: "en", title: "Short", body: "<p>Le chat est rouge.</p>"))
            case "short": return .html(Self.page(lang: nil, title: "Court", body: "<p>Le chat</p>"))
            case "numbers":
                let rows = (0..<200).map { "<tr><td>\($0)</td><td>\($0 * 37 % 1000).\($0 % 10)</td><td>v\($0).2</td></tr>" }.joined()
                return .html(Self.page(lang: nil, title: "Chiffres", body: """
                <pre>for (let i = 0; i < 10; i++) { console.log(i); } // the code is in English</pre>
                <table>\(rows)</table><p>\(Self.frenchText)</p>
                """))
            case "uuids":
                let ids = (0..<60).map { _ in "<li>\(UUID().uuidString.lowercased())</li>" }.joined()
                return .html(Self.page(lang: nil, title: "Ids", body: "<ul>\(ids)</ul><p>Le chat est sur la maison et le chien dort dans le jardin.</p>"))
            case "mixed":
                return .html(Self.page(lang: nil, title: "Mixte", body: """
                <p>\(Self.frenchText)</p>
                <p>The dog is sleeping in the garden while the cat watches the birds from the kitchen window.</p>
                """))
            case "spa":
                return .html(Self.page(lang: "fr", title: "SPA", body: """
                <div id="view"><p>\(Self.frenchText)</p></div>
                <script>
                  window.switchToGerman = () => {
                    document.documentElement.lang = 'de';
                    document.getElementById('view').innerHTML = '<p id="g">\(german)</p>';
                    history.pushState({}, '', '/qa/detect?k=spa-de');
                    return 0;
                  };
                </script>
                """))
            default: return .html(Self.page(lang: nil, title: "?", body: "<p>?</p>"))
            }
        }
        server.registerRoute("/qa/zh") { _ in
            .html(Self.page(lang: "zh-Hant", title: "貓", body: "<p id=\"p1\">貓在房子上。</p>"))
        }
    }

    func qaString(_ script: String, in tab: BrowserTabHandle) async throws -> String {
        let value = try await js(script, in: tab) as? String
        return try XCTUnwrap(value, "\(script) gave a string")
    }

    func setFake(_ change: (inout FakePageTranslator.Configuration) -> Void) throws {
        let fake = try fake
        var configuration = fake.configuration
        change(&configuration)
        fake.configuration = configuration
    }

    /// Pixels in `rect` (sidebar coordinates, flipped) that stand out from the pill's paper at `background`.
    func inkPixels(in bitmap: NSBitmapImageRep, rect: NSRect, scale: CGFloat, background: NSPoint) -> Int {
        func luminance(_ x: Int, _ y: Int) -> CGFloat? {
            guard let c = driver.srgbColor(in: bitmap, x: x, y: y) else { return nil }
            return 0.2126 * c.redComponent + 0.7152 * c.greenComponent + 0.0722 * c.blueComponent
        }
        guard let paper = luminance(Int(background.x * scale), Int(background.y * scale)) else { return 0 }
        var count = 0
        for y in Int(rect.minY * scale)..<Int(rect.maxY * scale) {
            for x in Int(rect.minX * scale)..<Int(rect.maxX * scale) {
                if let value = luminance(x, y), abs(value - paper) > 0.3 { count += 1 }
            }
        }
        return count
    }

    /// Like the settings audit: labels cut off or truncated, buttons narrower than their titles, views outside
    /// their parent.
    func layoutProblems(in root: NSView) -> [String] {
        var problems: [String] = []
        func name(_ view: NSView, _ text: String) -> String {
            "\(view.identifier?.rawValue ?? String(describing: type(of: view))) \"\(text.prefix(50))\""
        }
        func visit(_ view: NSView) {
            guard !view.isHidden, view.alphaValue > 0.01 else { return }
            if let label = view as? NSTextField, !label.isEditable, !label.stringValue.isEmpty, label.frame.width > 0 {
                let cell = label.cell
                if (cell?.wraps ?? false) && label.maximumNumberOfLines != 1 {
                    let needed = cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: label.frame.width,
                                                                  height: .greatestFiniteMagnitude)).height ?? 0
                    if needed > label.frame.height + 1.5 { problems.append("cut off: " + name(label, label.stringValue)) }
                } else if label.fittingSize.width > label.frame.width + 1.5 {
                    problems.append("truncated: " + name(label, label.stringValue))
                }
            }
            if let button = view as? NSButton, !button.title.isEmpty, button.frame.width > 0 {
                let font = AereTheme.nsBodyFont(size: 13, weight: .semibold)
                if (button.title as NSString).size(withAttributes: [.font: font]).width + 8 > button.frame.width {
                    problems.append("button narrower than its title: " + name(button, button.title))
                }
            }
            if (view is NSTextField || view is NSButton), let parent = view.superview,
               !parent.bounds.insetBy(dx: -1, dy: -1).contains(view.frame), view.frame.width > 0 {
                problems.append("outside its parent: " + name(view, (view as? NSTextField)?.stringValue ?? ""))
            }
            view.subviews.forEach(visit)
        }
        visit(root)
        return problems
    }

    // MARK: Tests

    /// Detection Button Visibility And Edge Cases. Merged cases, run in order (each starts its own session):
    ///  - TranslationSmokeE2ETests.testDetectionAndButtonVisibility (caseDetectionAndButtonVisibility)
    ///  - AdversarialTranslationE2ETests.testTranslateGlyphShowsWithoutHoveringWheneverTheHostFits (caseTranslateGlyphShowsWithoutHoveringWheneverTheHostFits)
    ///  - AdversarialTranslationE2ETests.testDetectionEdgeCases (caseDetectionEdgeCases)
    /// Guards lessons: #142 #143 #144 #146 #147 #151. (class-wide ones included)
    func testDetectionButtonVisibilityAndEdgeCases() async throws {
        try await scenario("TranslationSmokeE2ETests.testDetectionAndButtonVisibility (#143)") { try await caseDetectionAndButtonVisibility() }
        try await scenario("AdversarialTranslationE2ETests.testTranslateGlyphShowsWithoutHoveringWheneverTheHostFits (#144)") { try await caseTranslateGlyphShowsWithoutHoveringWheneverTheHostFits() }
        try await scenario("AdversarialTranslationE2ETests.testDetectionEdgeCases (#146 #147)") { try await caseDetectionEdgeCases() }
    }

    // MARK: Detection

    /// `<html lang>` wins (region subtags dropped); no `lang` falls back to the recognizer; the button shows only
    /// for a language other than the preferred one, follows the selected tab, and `--translation-target=` moves
    /// the preferred language.
    func caseDetectionAndButtonVisibility() async throws {
        let window = start()
        let manager = try manager
        XCTAssertEqual(manager.preferredLanguage, "en")
        await expectButton("hidden", in: window, "No page, no button")

        let french = try await open("/m12d/fr", language: "fr")
        await expectButton("offered", in: window)
        let german = try await open("/m12d/de-nolang", language: "de")
        await expectButton("offered", in: window)
        let spanish = try await open("/m12d/es", language: "es")
        _ = spanish
        let english = try await open("/m12d/en", language: "en")
        await expectButton("hidden", in: window, "English page, preferred English: no button")
        _ = try await open("/m12d/en-nolang", language: "en")
        await expectButton("hidden", in: window)
        let mixed = try await open("/m12d/mixed", language: "fr")
        XCTAssertEqual(mixed.state.pageLanguage, "fr", "The page's own lang wins over its text")
        await expectButton("offered", in: window)
        XCTAssertTrue(manager.events.contains("detected fr (lang)"))
        XCTAssertTrue(manager.events.contains("detected de (recognizer)"))
        XCTAssertTrue(manager.events.contains("detected es (lang)"), "es-ES comes to es")
        XCTAssertTrue(manager.events.contains("detected en (recognizer)"))
        XCTAssertFalse(manager.events.joined().contains("chat"), "Events never hold page text")

        // The button follows the selected tab.
        try browser.selectTab(id: english.id)
        await expectButton("hidden", in: window)
        try browser.selectTab(id: german.id)
        await expectButton("offered", in: window)
        try browser.selectTab(id: french.id)
        await expectButton("offered", in: window)
        let pill = try browser.rootView.sidebar.addressPill
        let button = try XCTUnwrap(driver.findView(identifier: "aere.translateButton", in: window))
        let buttonFrame = button.superview!.convert(button.frame, to: nil)
        XCTAssertTrue(pill.superview!.convert(pill.frame, to: nil).contains(NSPoint(x: buttonFrame.midX, y: buttonFrame.midY)),
                      "The button sits over the address pill")

        // Ids and hashes aren't language (#143): before words with digits were dropped, about 1 in 40 random
        // UUIDs tipped this short English text to Portuguese, Hungarian or Dutch.
        var guesses: [String: Int] = [:]
        for _ in 0..<500 {
            let sample = UUID().uuidString + "\nneedle one, Needle two, needle three.\nnext\n"
            guesses[TranslationLanguage.recognise(sample) ?? "none", default: 0] += 1
        }
        XCTAssertEqual(guesses, ["en": 500], "A UUID never decides the language")

        // A preferred language of French: the French page offers nothing, the English one does.
        let frWindow = start(["--translation-target=fr"])
        XCTAssertEqual(try self.manager.preferredLanguage, "fr")
        _ = try await open("/m12d/fr", language: "fr")
        await expectButton("hidden", in: frWindow)
        _ = try await open("/m12d/en", language: "en")
        await expectButton("offered", in: frWindow)
    }

    // MARK: 1. The glyph is visible without hovering

    /// #144: with five tools over the pill the host had ~29 pt, so on "127.0.0.1" (and every real host) the glyph
    /// was faded and only appeared while pointing at the pill. Now it stays at the pill's end while the other tools
    /// fade, as long as the host (shortened by whole leading labels, never past its registrable domain) fits.
    func caseTranslateGlyphShowsWithoutHoveringWheneverTheHostFits() async throws {
        for dark in [false, true] {
            let mode = dark ? "dark" : "light"
            let window = start(dark: dark)
            let browser = try browser
            let sidebar = browser.rootView.sidebar
            let pill = sidebar.addressPill
            let tab = try await open("/qa/fr", language: "fr")
            let offered = await waitUntil { self.buttonValue(in: window) == "offered" }
            XCTAssertTrue(offered)
            window.layoutIfNeeded()
            sidebar.layoutSubtreeIfNeeded()
            let button = sidebar.translateButton
            XCTAssertEqual(pill.shownText, "127.0.0.1")
            XCTAssertTrue(pill.shownTextFits, "The whole host shows beside the glyph")
            // (2026-12-09) Clip and Boost left the pill and Reader hides without an article: a short host now fits
            // beside every tool, so nothing fades.
            XCTAssertEqual(pill.toolsMode, .all, "The short host fits beside every tool (\(mode))")
            XCTAssertEqual(button.alphaValue, 1, "The glyph is visible without hovering (\(mode))")
            XCTAssertFalse(button.isHiddenOrHasHiddenAncestor)
            XCTAssertTrue(sidebar.readerModeButton.isHidden, "No article: no Reader glyph")
            XCTAssertEqual(sidebar.sitePermissionsButton.alphaValue, 1, "Site Settings stays visible beside it")
            let buttonFrame = sidebar.convert(button.bounds, from: button)
            let pillFrame = pill.frame
            XCTAssertTrue(pillFrame.contains(buttonFrame), "The glyph sits inside the pill")
            XCTAssertLessThanOrEqual(pill.convert(NSRect(x: 0, y: 0, width: 1, height: 1), to: sidebar).minX + 42
                                     + (pill.shownText as NSString).size(withAttributes: [.font: AereTheme.nsBodyFont(size: 13, weight: .medium)]).width,
                                     buttonFrame.minX, "The host text ends before the glyph")
            // A real click at its centre lands on it (no hover needed).
            let root = try XCTUnwrap(window.contentView)
            let hit = root.hitTest(root.superview?.convert(windowCenter(of: button), from: nil) ?? windowCenter(of: button))
            XCTAssertTrue(hit === button || hit?.isDescendant(of: button) == true, "A click lands on the glyph")
            // Pixels: the glyph's ink is on screen, and fading it really removes it (so the check means something).
            let bitmap = try XCTUnwrap(driver.captureBitmap(for: sidebar))
            let scale = CGFloat(bitmap.pixelsWide) / sidebar.bounds.width
            let paper = NSPoint(x: pillFrame.minX + 140, y: pillFrame.midY)
            let ink = inkPixels(in: bitmap, rect: buttonFrame.insetBy(dx: 3, dy: 3), scale: scale, background: paper)
            button.alphaValue = 0
            let fadedBitmap = try XCTUnwrap(driver.captureBitmap(for: sidebar))
            let faded = inkPixels(in: fadedBitmap, rect: buttonFrame.insetBy(dx: 3, dy: 3), scale: scale, background: paper)
            button.alphaValue = 1
            print("M12d-METRIC glyph-ink mode=\(mode) visiblePixels=\(ink) fadedPixels=\(faded)")
            XCTAssertGreaterThan(ink, 20, "The glyph's ink is drawn (\(mode))")
            XCTAssertLessThan(faded, ink / 4, "A faded glyph leaves no ink, so the capture honours alpha (\(mode))")
            await saveComposedSnapshot(window: window, "m12d-qa-glyph-default-\(mode)")

            // Pointing at the pill brings the other tools back beside it; the glyph doesn't move.
            func hover(_ type: NSEvent.EventType) {
                guard let event = NSEvent.enterExitEvent(with: type, location: pill.convert(NSPoint(x: 20, y: 10), to: nil),
                                                         modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                         windowNumber: window.windowNumber, context: nil, eventNumber: 0,
                                                         trackingNumber: 0, userData: nil) else { return }
                if type == .mouseEntered { pill.mouseEntered(with: event) } else { pill.mouseExited(with: event) }
                pill.layoutSubtreeIfNeeded()
                sidebar.layoutSubtreeIfNeeded()
            }
            hover(.mouseEntered)
            XCTAssertEqual(pill.toolsMode, .all)
            XCTAssertEqual(sidebar.convert(button.bounds, from: button), buttonFrame, "The glyph keeps its place on hover")
            XCTAssertEqual(sidebar.sitePermissionsButton.alphaValue, 1)
            XCTAssertLessThan(sidebar.sitePermissionsButton.frame.maxX, buttonFrame.minX + 0.5, "Site Settings sits one slot left")
            hover(.mouseExited)
            XCTAssertEqual(pill.toolsMode, .all)

            // A long host: shortened by whole labels, the registrable domain kept, the glyph still shows.
            let realURL = tab.state.url
            tab.state.url = URL(string: "https://developer.documentation.examples.mozilla.org/fr/docs/Web")
            let shortened = await waitUntil { pill.shownText.hasSuffix("mozilla.org") }
            XCTAssertTrue(shortened)
            pill.layoutSubtreeIfNeeded()
            sidebar.layoutSubtreeIfNeeded()
            XCTAssertTrue(pill.shownText.hasPrefix("…") && pill.shownTextFits, "Shows \(pill.shownText)")
            XCTAssertTrue(pill.toolsMode == .compact || pill.toolsMode == .all, "The registrable domain fits beside the glyph")
            XCTAssertEqual(button.alphaValue, 1)
            if !dark { saveSnapshot(window: window, "m12d-qa-glyph-long-host-light") }
            // A registrable domain too long even for that: the glyph gives way (M10: the domain is never hidden).
            tab.state.url = URL(string: "https://www.thisisaverylongregistrabledomainnameforqa.com/")
            let long = await waitUntil { pill.shownText == "thisisaverylongregistrabledomainnameforqa.com" }
            XCTAssertTrue(long)
            pill.layoutSubtreeIfNeeded()
            XCTAssertEqual(pill.toolsMode, .none)
            XCTAssertEqual(button.alphaValue, 0)
            tab.state.url = realURL

            // Not offered (an English page): the M10 layout is unchanged, Site Settings back at the end.
            _ = try await open("/qa/en", language: "en")
            let hidden = await waitUntil { self.buttonValue(in: window) == "hidden" }
            XCTAssertTrue(hidden)
            sidebar.layoutSubtreeIfNeeded()
            XCTAssertEqual(sidebar.convert(sidebar.sitePermissionsButton.bounds, from: sidebar.sitePermissionsButton), buttonFrame)
            print("M12d-QA-NOTE english-page toolsMode=\(pill.toolsMode) (127.0.0.1 beside the four M10 tools)")
        }
    }

    // MARK: 9. Detection

    /// Garbage and mislabelled `lang` attributes (#146, #147), very short pages, numbers and code, UUIDs, mixed
    /// languages, and an SPA that changes language after load.
    func caseDetectionEdgeCases() async throws {
        let window = start()
        let manager = try manager
        let xx = try await open("/qa/detect?k=xx", language: "de")
        XCTAssertTrue(manager.events.contains("detected de (recognizer)"), "lang=\"xx\" isn't a language: the text decides")
        _ = xx
        _ = try await open("/qa/detect?k=qq-region", language: "de")
        _ = try await open("/qa/detect?k=empty", language: "fr")
        XCTAssertEqual(TranslationLanguage.normalized("iw"), "he", "Withdrawn codes map to today's")
        XCTAssertNil(TranslationLanguage.normalized("xx-XX"))
        XCTAssertEqual(TranslationLanguage.normalized("tlh"), "tlh")

        // An English template around French text: the text wins, so the page can be offered and translated.
        let mislabelled = try await open("/qa/detect?k=en-fr", language: "fr")
        XCTAssertTrue(manager.events.contains("detected fr (recognizer over lang en)"), "\(manager.events.suffix(4))")
        let offered = await waitUntil { self.buttonValue(in: window) == "offered" }
        XCTAssertTrue(offered)
        let mislabelledOutcome = await manager.translate(mislabelled)
        XCTAssertEqual(mislabelledOutcome, .translated)
        let p1 = try await qaString("p1.innerText", in: mislabelled)
        XCTAssertTrue(p1.hasPrefix("The cat is on the house."), p1)
        // Too little text to overrule the declaration.
        _ = try await open("/qa/detect?k=en-short-fr", language: "en")

        // Too little text to tell: no glyph; asking says so.
        let short = try await open("/qa/detect?k=short", language: nil)
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertNil(short.state.pageLanguage)
        let hidden = await waitUntil { self.buttonValue(in: window) == "hidden" }
        XCTAssertTrue(hidden)
        try browser.toggleTranslation()
        let told = await waitUntil { self.notice(in: window) == "Aere couldn't tell what language this page is in." }
        XCTAssertTrue(told, "Got \(notice(in: window) ?? "nil")")

        // Numbers, version strings and code around a French paragraph; dozens of UUIDs around a short one.
        _ = try await open("/qa/detect?k=numbers", language: "fr")
        for _ in 0..<3 { _ = try await open("/qa/detect?k=uuids", language: "fr") }
        // Mixed French and English without lang: one of the two, never anything else.
        let mixed = try await open("/qa/detect?k=mixed", language: nil)
        let mixedKnown = await waitUntil { mixed.state.pageLanguage != nil }
        XCTAssertTrue(mixedKnown)
        XCTAssertTrue(["fr", "en"].contains(mixed.state.pageLanguage ?? ""), "Got \(mixed.state.pageLanguage ?? "nil")")
        print("M12d-QA-NOTE mixed-page detected=\(mixed.state.pageLanguage ?? "nil")")

        // An SPA that switches to German after load (pushState, no new document): detection ran once per document,
        // so the page stays "fr" (documented limit); translating it still works on the German text without breaking.
        let spa = try await open("/qa/detect?k=spa", language: "fr")
        _ = try await js("switchToGerman()", in: spa)
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertEqual(spa.state.pageLanguage, "fr", "Same-document changes aren't re-detected (documented)")
        let spaOutcome = await manager.translate(spa)
        XCTAssertEqual(spaOutcome, .translated)
        _ = await manager.showOriginal(spa)
        let german = try await qaString("g.innerText", in: spa)
        XCTAssertTrue(german.hasPrefix("Der Hund"), german)
    }

    /// Translate In Place Restores Exactly Including Forms And Selection. Merged cases, run in order (each starts its own session):
    ///  - TranslationSmokeE2ETests.testButtonAndCardTranslateInPlaceAndRestoreExactly (caseButtonAndCardTranslateInPlaceAndRestoreExactly)
    ///  - AdversarialTranslationE2ETests.testShowOriginalRestoresFormsEditsAndSelection (caseShowOriginalRestoresFormsEditsAndSelection)
    /// Guards lessons: #145.
    func testTranslateInPlaceRestoresExactlyIncludingFormsAndSelection() async throws {
        try await scenario("TranslationSmokeE2ETests.testButtonAndCardTranslateInPlaceAndRestoreExactly (#145)") { try await caseButtonAndCardTranslateInPlaceAndRestoreExactly() }
        try await scenario("AdversarialTranslationE2ETests.testShowOriginalRestoresFormsEditsAndSelection (#145)") { try await caseShowOriginalRestoresFormsEditsAndSelection() }
    }

    // MARK: Translating

    /// The button opens the card; Translate replaces the page's text in place (skipped elements untouched,
    /// attributes translated, whitespace kept); Show Original brings back `body.innerHTML` exactly.
    func caseButtonAndCardTranslateInPlaceAndRestoreExactly() async throws {
        let window = start()
        let tab = try await open("/m12d/fr", language: "fr")
        let fake = try fake
        let original = try await bodyHTML(tab)

        let card = try await openCard(in: window)
        XCTAssertEqual(card.summaryLabel.stringValue, "Translate from French to English")
        XCTAssertEqual(driver.findView(identifier: "aere.translateTargetPicker", in: window)?.accessibilityValue() as? String, "en")
        XCTAssertEqual(status(in: window), "Translated on this Mac. Nothing from the page is sent anywhere.")
        XCTAssertTrue(card.settingsButton.isHidden)
        XCTAssertFalse(card.showOriginalButton.isEnabled, "Nothing to show yet")
        XCTAssertTrue(pickerItems("aere.translateTargetPicker", in: window).contains("aere.translateTarget.es"))
        XCTAssertFalse(pickerItems("aere.translateTargetPicker", in: window).contains("aere.translateTarget.fr"), "Not the page's own language")

        try pressChecked("aere.translateConfirmButton", in: window)
        let translated = await waitForPhase(.translated, of: tab)
        XCTAssertTrue(translated)
        XCTAssertEqual(status(in: window), "Translated from French to English.")
        await expectButton("translated", in: window)
        XCTAssertTrue(card.showOriginalButton.isEnabled)
        XCTAssertFalse(card.confirmButton.isEnabled, "Already translated")

        // Text.
        let h = try await text("#h", in: tab), p1 = try await text("#p1", in: tab), ws = try await text("#ws", in: tab)
        let mix = try await text("#mix", in: tab), option = try await text("#sel option", in: tab)
        XCTAssertEqual(h, "Hello the world")
        XCTAssertEqual(p1, "The cat is on the house.")
        XCTAssertEqual(ws, "   The dog is red   ", "Leading and trailing whitespace kept")
        XCTAssertEqual(mix, "The small cat new page.", "Inline markup translated piece by piece")
        XCTAssertEqual(option, "Le chat", "An option without a value submits its text, so it keeps it (#145)")
        let bold = try await string("document.querySelector('#mix b').outerHTML", in: tab)
        XCTAssertEqual(bold, "<b>small</b>", "The markup itself is untouched")
        // Skipped.
        for (selector, expected) in [("#code", "le chat"), ("#pre", "le chien est petit"), ("#no", "Le chat est rouge"),
                                     ("#nested-no", "Le chien est petit"), ("#nt", "La maison est belle"),
                                     ("#ce", "Le livre est rouge"), ("#digits", "2024 — 42 %")] {
            let value = try await text(selector, in: tab)
            XCTAssertEqual(value, expected, "\(selector) is left alone")
        }
        let field = try await inputValue("#q", in: tab), area = try await inputValue("#ta", in: tab)
        XCTAssertEqual(field, "le chat", "A field's value is never translated")
        XCTAssertEqual(area, "le chien est petit")
        let style = try await string("document.querySelector('style').textContent", in: tab)
        XCTAssertEqual(style, ".big { font-size: 20px }")
        let script = try await string("document.querySelector('body script').textContent", in: tab)
        XCTAssertEqual(script, "window.pageScriptRan = 'le chat';")
        // Attributes.
        let attributes = try await js("""
        [q.placeholder, q.title, img.alt, img.title, document.getElementById('close').getAttribute('aria-label')]
        """, in: tab) as? [String]
        XCTAssertEqual(attributes, ["Search", "Search a book", "The cat red", "A picture", "Close"])
        // Nothing but text was written: no marker attributes.
        let markers = try await js("document.querySelectorAll('[data-aere], [data-aere-translate]').length", in: tab) as? Int
        XCTAssertEqual(markers, 0)
        XCTAssertGreaterThan(fake.counters.strings, 10)
        XCTAssertLessThanOrEqual(fake.counters.largestBatch, PageTranslationManager.batchItems)
        await saveComposedSnapshot(window: window, "m12d-translated-card-light")

        try pressChecked("aere.translateShowOriginalButton", in: window)
        let restored = await waitForPhase(.original, of: tab)
        XCTAssertTrue(restored)
        let after = try await bodyHTML(tab)
        XCTAssertEqual(after, original, "Show Original restores body.innerHTML exactly")
        XCTAssertEqual(status(in: window), "Showing the original (French).")
        await expectButton("offered", in: window)
        let pageTitle = try await string("document.title", in: tab)
        XCTAssertEqual(pageTitle, "Le Chat")

        // Translate again, then the page changes a translated node itself: Show Original keeps the page's text.
        try pressChecked("aere.translateConfirmButton", in: window)
        let again = await waitForPhase(.translated, of: tab)
        XCTAssertTrue(again)
        _ = try await js("document.getElementById('h').firstChild.data = 'Page text'; 0", in: tab)
        try pressChecked("aere.translateShowOriginalButton", in: window)
        _ = await waitForPhase(.original, of: tab)
        let kept = try await text("#h", in: tab), back = try await text("#p1", in: tab)
        XCTAssertTrue(kept == "Page text" || kept == "Bonjour le monde", "The page's own change isn't overwritten by a translation")
        XCTAssertEqual(back, "Le chat est sur la maison.")
        try browser.dismissOverlay()
    }

    // MARK: 3. DOM integrity

    /// Show Original gives back the exact DOM; form values, selected options, the user's edits and a selection
    /// in untouched text survive; no translated text reaches what a form submits (#145: a value-less <option>).
    func caseShowOriginalRestoresFormsEditsAndSelection() async throws {
        let window = start()
        _ = window
        let tab = try await open("/qa/forms", language: "fr")
        let manager = try manager
        // The user's own edits before translating.
        try await setInputValue("#in", "mon nom", in: tab)
        _ = try await js("ta.value = 'le chien dort'; 0", in: tab)
        _ = try await js("{ const ce = document.getElementById('ce'); ce.focus(); getSelection().selectAllChildren(ce); getSelection().collapseToEnd(); document.execCommand('insertText', false, ' et bleu'); } 0", in: tab)
        _ = try await js("{ const r = document.createRange(); r.setStart(pre.firstChild, 3); r.setEnd(pre.firstChild, 8); getSelection().removeAllRanges(); getSelection().addRange(r); } 0", in: tab)
        let stableBefore = try await qaString("document.getElementById('stable').innerHTML", in: tab)
        let formBefore = try await qaString("formState()", in: tab)
        XCTAssertTrue(formBefore.contains("\"selection\":\"chat \""), formBefore)

        let outcome = await manager.translate(tab)
        XCTAssertEqual(outcome, .translated)
        let h = try await qaString("h.innerText", in: tab)
        XCTAssertEqual(h, "Hello the world")
        let formTranslated = try await qaString("formState()", in: tab)
        XCTAssertEqual(formTranslated, formBefore, "Nothing the form submits or the page reads changed, the selection included")
        let options = try await js("[...document.querySelectorAll('option')].map(o => o.text)", in: tab) as? [String]
        XCTAssertEqual(options, ["Rouge", "Bleu", "Small", "Big", "Maison", "Jardin"],
                       "Options without a value keep their text (#145); options with one are translated")
        let attributes = try await js("[document.getElementById('in').placeholder, ta.placeholder]", in: tab) as? [String]
        XCTAssertEqual(attributes, ["Your name", "Your message"])
        let editable = try await qaString("document.getElementById('ce').innerText", in: tab)
        XCTAssertEqual(editable, "Le livre est rouge et bleu", "Editable content is never translated")
        let code = try await qaString("code.innerText + '|' + pre.innerText", in: tab)
        XCTAssertEqual(code, "la maison|le chat est rouge")

        // While translated, the page makes a translated paragraph editable and the user types into it.
        _ = try await js("""
        { const later = document.getElementById('later'); later.contentEditable = 'true'; later.focus();
          getSelection().selectAllChildren(later); getSelection().collapseToEnd(); document.execCommand('insertText', false, ' Merci'); } 0
        """, in: tab)
        let typed = try await qaString("later.innerText", in: tab)
        print("M12d-QA-NOTE editable-after-translation text=\"\(typed)\"")
        // The user types into a <textarea> while translated: the value is theirs. Then selects in the <pre> again.
        _ = try await js("ta.value = 'le chien dort bien'; 0", in: tab)
        _ = try await js("{ const r = document.createRange(); r.setStart(pre.firstChild, 3); r.setEnd(pre.firstChild, 8); getSelection().removeAllRanges(); getSelection().addRange(r); } 0", in: tab)

        let restored = await manager.showOriginal(tab)
        XCTAssertGreaterThan(restored, 3)
        let stableAfter = try await qaString("document.getElementById('stable').innerHTML", in: tab)
        XCTAssertEqual(stableAfter, stableBefore, "Show Original restores the form's DOM exactly")
        let formAfter = try await qaString("formState()", in: tab)
        XCTAssertEqual(formAfter, formBefore.replacingOccurrences(of: "le chien dort", with: "le chien dort bien"),
                       "Values (the user's latest edit included), options and the selection are as the user left them")
        let later = try await qaString("later.innerText", in: tab)
        XCTAssertEqual(later, typed, "Text the user edited isn't overwritten by Show Original")
    }

    /// Command Bar And Menu Toggle And Prefix Matching. Merged cases, run in order (each starts its own session):
    ///  - TranslationSmokeE2ETests.testCommandBarAndMenuToggle (caseCommandBarAndMenuToggle)
    ///  - AdversarialTranslationE2ETests.testCommandBarFindsCommandsByPrefixesButNotSiteNames (caseCommandBarFindsCommandsByPrefixesButNotSiteNames)
    /// Guards lessons: #139 #141 #150.
    func testCommandBarAndMenuToggleAndPrefixMatching() async throws {
        try await scenario("TranslationSmokeE2ETests.testCommandBarAndMenuToggle") { try await caseCommandBarAndMenuToggle() }
        try await scenario("AdversarialTranslationE2ETests.testCommandBarFindsCommandsByPrefixesButNotSiteNames (#139 #150)") { try await caseCommandBarFindsCommandsByPrefixesButNotSiteNames() }
    }

    /// Command Bar "Translate Page" and View ▸ Translate Page toggle; refusals are notices.
    func caseCommandBarAndMenuToggle() async throws {
        let window = start()
        let browser = try browser
        // No page.
        browser.toggleTranslation()
        XCTAssertEqual(browser.refusedTranslationRequests, 1)
        XCTAssertEqual(notice(in: window), "There's no page to translate here.")

        let tab = try await open("/m12d/fr", language: "fr")
        let original = try await bodyHTML(tab)
        try runCommand("translate page", in: browser)
        let translated = await waitForPhase(.translated, of: tab)
        XCTAssertTrue(translated, "Command Bar ▸ Translate Page")
        let p1 = try await text("#p1", in: tab)
        XCTAssertEqual(p1, "The cat is on the house.")
        XCTAssertTrue(TranslationMenuModel.shared.showsOriginalItem)
        try runCommand("translate", in: browser)
        let shown = await waitForPhase(.original, of: tab)
        XCTAssertTrue(shown, "Running it again shows the original")
        let restored = try await bodyHTML(tab)
        XCTAssertEqual(restored, original)
        XCTAssertFalse(TranslationMenuModel.shared.showsOriginalItem)

        // Whole words only: a site name starting with a keyword isn't the command.
        browser.showCommandBar(.newTab)
        try typeInCommandBar("languagetool.org")
        XCTAssertNotEqual(browser.commandBar.suggestions.first?.action, .command(.translatePage))
        try commandBarCommand(#selector(NSResponder.cancelOperation(_:)))

        // An English page: the notice says so, nothing is translated.
        let english = try await open("/m12d/en", language: "en")
        let batches = try fake.counters.batches
        try runCommand("translate page", in: browser)
        let refused = await waitUntil { self.notice(in: window) == "This page is already in English." }
        XCTAssertTrue(refused)
        XCTAssertEqual(try fake.counters.batches, batches)
        XCTAssertEqual(english.state.translation.phase, .original)

        // A page with no text.
        _ = try await open("/m12d/empty", language: nil)
        try runCommand("translate page", in: browser)
        let empty = await waitUntil { self.notice(in: window) == "There's no text to translate on this page." }
        XCTAssertTrue(empty)

        // View ▸ Translate Page / Show Original.
        browser.selectTab(id: tab.id)
        guard let mainMenu = NSApp.mainMenu, !mainMenu.items.isEmpty else { throw XCTSkip("The test host has no main menu") }
        func item(_ title: String) -> NSMenuItem? { self.menuItem(titled: title, in: mainMenu) }
        let menuItem = try XCTUnwrap(item(TranslationMenuModel.translateTitle), "View ▸ Translate Page")
        XCTAssertEqual(menuItem.keyEquivalent, "", "No shortcut")
        let menu = try XCTUnwrap(menuItem.menu)
        menu.update()
        menu.performActionForItem(at: menu.index(of: menuItem))
        let viaMenu = await waitForPhase(.translated, of: tab)
        XCTAssertTrue(viaMenu, "View ▸ Translate Page")
        let renamed = await waitUntil {
            mainMenu.update()
            return item(TranslationMenuModel.showOriginalTitle) != nil
        }
        XCTAssertTrue(renamed, "The item reads Show Original while the page is translated")
        if let showOriginal = item(TranslationMenuModel.showOriginalTitle), let owner = showOriginal.menu {
            owner.performActionForItem(at: owner.index(of: showOriginal))
            let back = await waitForPhase(.original, of: tab)
            XCTAssertTrue(back, "View ▸ Show Original")
        }
    }

    // MARK: 2. Command Bar keywords

    /// #139 made keywords match whole words only. Every command must still be found by its title, by every prefix
    /// of its title and keywords a user types, and by a plain plural (#150); site names must not trigger commands.
    func caseCommandBarFindsCommandsByPrefixesButNotSiteNames() async throws {
        start()
        let browser = try browser
        func found(_ query: String) -> [AppCommand] {
            CommandBarSuggestion.suggestions(for: query, entries: [], spaces: [], history: [], searchTemplate: "https://example.test/?q=%s",
                                             commands: AppCommand.allCases).compactMap {
                if case .command(let command) = $0.action { return command }
                return nil
            }
        }
        var missing: [String] = []
        for command in AppCommand.allCases {
            for phrase in [command.title.lowercased()] + command.keywords {
                for length in 2...phrase.count {
                    let prefix = String(phrase.prefix(length))
                    if prefix.last == " " { continue }
                    // (2026-12-13) The page tools (Zoom In, Find on Page, …) start with everyday words and match by prefix only
                    // once the text goes past its first word ("zoom" and "find" stay searches; CommandBarCommandsE2ETests).
                    if AppCommand.everydayWordCommands.contains(command), !prefix.contains(" "), prefix != phrase { continue }
                    // (Play-test 2026-12-12) The search row always keeps its place, so a prefix that fills the card with
                    // higher-ranked commands ("re") may leave a later one off; it is found by typing one more letter.
                    let list = found(prefix)
                    let others = CommandBarSuggestion.suggestions(for: prefix, entries: [], spaces: [], history: [],
                                                                  searchTemplate: "https://example.test/?q=%s",
                                                                  commands: AppCommand.allCases).count - list.count
                    if !list.contains(command), list.count < CommandBarSuggestion.maxRows - others {
                        missing.append("\(command.rawValue) ← \"\(prefix)\"")
                    }
                }
                // What the user may type after a whole keyword.
                if !AppCommand.everydayWordCommands.contains(command), !found(phrase + " now").contains(command) { missing.append("\(command.rawValue) ← \"\(phrase) now\"") }
            }
        }
        XCTAssertTrue(missing.isEmpty, "Not found by what was typed:\n" + missing.prefix(40).joined(separator: "\n"))
        for (query, command) in [("hist", AppCommand.showHistory), ("clear", .clearBrowsingData), ("pass", .passwords),
                                 ("transl", .translatePage), ("print", .printPage), ("export", .exportPDF),
                                 ("boosts", .boosts), ("translations", .translatePage), ("easels", .newEasel),
                                 ("Translate Page", .translatePage), ("  TRANSLATE  ", .translatePage),
                                 ("Clear Browsing Data", .clearBrowsingData)] {
            XCTAssertTrue(found(query).contains(command), "\"\(query)\" finds \(command)")
        }
        for site in ["printables.com", "languagetool.org", "translate.google.com", "boost.org", "historyhit.com",
                     "passwordstore.org", "clipchamp.com", "extensionsworkshop.com", "pdf.js.org", "printing", "translator",
                     "languages.example", "boosted"] {
            XCTAssertTrue(found(site).isEmpty, "\"\(site)\" isn't a command (got \(found(site)))")
        }

        // Typed for real into the Command Bar: the command is the first row, Return runs it.
        _ = try await open("/qa/fr", language: "fr")
        for (query, command) in [("hist", AppCommand.showHistory), ("clear", .clearBrowsingData), ("pass", .passwords),
                                 ("transl", .translatePage), ("print", .printPage), ("export", .exportPDF)] {
            browser.showCommandBar(.newTab)
            try typeInCommandBar(query)
            XCTAssertEqual(browser.commandBar.suggestions.first?.action, .command(command), "\"\(query)\" puts \(command) first")
            try commandBarCommand(#selector(NSResponder.cancelOperation(_:)))
        }
        browser.showCommandBar(.newTab)
        try typeInCommandBar("printables.com")
        XCTAssertEqual(browser.commandBar.suggestions.first?.kind, .address, "A site name opens the site")
        try commandBarCommand(#selector(NSResponder.cancelOperation(_:)))
    }

    /// Dynamic Content And Pages That Rewrite Their Text. Merged cases, run in order (each starts its own session):
    ///  - TranslationSmokeE2ETests.testDynamicContent (caseDynamicContent)
    ///  - AdversarialTranslationE2ETests.testPagesThatRewriteTheirTextWhileTranslated (casePagesThatRewriteTheirTextWhileTranslated)
    /// Guards lessons: #138 #159.
    func testDynamicContentAndPagesThatRewriteTheirText() async throws {
        try await scenario("TranslationSmokeE2ETests.testDynamicContent") { try await caseDynamicContent() }
        try await scenario("AdversarialTranslationE2ETests.testPagesThatRewriteTheirTextWhileTranslated") { try await casePagesThatRewriteTheirTextWhileTranslated() }
    }

    /// Text the page adds while translated is translated too (throttled, in bounded batches); text the page
    /// changes is translated again; Show Original restores all of it.
    func caseDynamicContent() async throws {
        let window = start()
        let tab = try await open("/m12d/live", language: "fr")
        let fake = try fake
        let browser = try browser
        _ = window
        try runCommand("translate page", in: browser)
        let translated = await waitForPhase(.translated, of: tab)
        XCTAssertTrue(translated)

        _ = try await js("addParagraph('new', 'La maison est rouge')", in: tab)
        let added = await waitUntilAsync { (try? await self.text("#new", in: tab)) == "The house is red" }
        XCTAssertTrue(added, "Added text is translated")
        _ = try await js("setCounter('Le livre')", in: tab)
        let changed = await waitUntilAsync { (try? await self.text("#counter", in: tab)) == "The book" }
        XCTAssertTrue(changed, "Text the page changed is translated again")

        _ = try await js("startTicker(30, 20)", in: tab)
        let ticked = await waitUntilAsync(timeout: 10) { (try? await self.text("#t29", in: tab)) == "The small cat 29" }
        XCTAssertTrue(ticked, "A page adding text every 20 ms still gets all of it")
        let before = fake.counters.batches
        _ = try await js("addMany(1000)", in: tab)
        let many = await waitUntilAsync(timeout: 15) {
            (try? await self.js("[...document.querySelectorAll('#many p')].every(p => p.textContent.startsWith('The house '))",
                                in: tab) as? Bool) == true
        }
        XCTAssertTrue(many, "1000 added paragraphs are all translated")
        XCTAssertGreaterThanOrEqual(fake.counters.batches - before, 3, "In several bounded messages")
        XCTAssertLessThanOrEqual(fake.counters.largestBatch, PageTranslationManager.batchItems)
        XCTAssertGreaterThan(tab.state.translation.dynamicDone, 1000)

        await (try? manager)?.showOriginal(tab)
        let newText = try await text("#new", in: tab), counter = try await text("#counter", in: tab)
        let tick = try await text("#t29", in: tab), first = try await string("document.querySelector('#many p').textContent", in: tab)
        XCTAssertEqual(newText, "La maison est rouge")
        XCTAssertEqual(counter, "Le livre")
        XCTAssertEqual(tick, "Le petit chat 29")
        XCTAssertEqual(first, "La maison 0")
        // Stopped: text added now stays French.
        let batches = fake.counters.batches
        _ = try await js("addParagraph('later', 'Le chat')", in: tab)
        try await Task.sleep(for: .milliseconds(600))
        let later = try await text("#later", in: tab)
        XCTAssertEqual(later, "Le chat")
        XCTAssertEqual(fake.counters.batches, batches)
    }

    /// React-style re-renders, nodes moved out and back, and a page that fights every change back: no crash, no
    /// double translation, no wrong text restored, and the ping-pong stays bounded.
    func casePagesThatRewriteTheirTextWhileTranslated() async throws {
        start()
        let tab = try await open("/qa/rerender", language: "fr")
        let manager = try manager
        let fake = try fake
        let outcome = await manager.translate(tab)
        XCTAssertEqual(outcome, .translated)
        func texts() async -> [String] {
            ((try? await js("[...document.querySelectorAll('#app p')].map(p => p.innerText)", in: tab)) as? [String]) ?? []
        }
        let first = await texts()
        XCTAssertEqual(first, ["The cat is red", "The house is beautiful", "The dog sleeps"])
        // Re-render with fresh nodes (same French text): translated again.
        _ = try await js("render(['Le chat est rouge', 'La maison est belle', 'Le chien dort', 'Le livre est bleu'])", in: tab)
        let rerendered = await waitUntilAsync(timeout: 5) {
            await texts() == ["The cat is red", "The house is beautiful", "The dog sleeps", "The book is blue"]
        }
        let rendered = await texts()
        XCTAssertTrue(rerendered, "Re-rendered nodes are translated (got \(rendered))")
        // A translated node taken out and put back isn't translated twice.
        let strings = fake.counters.strings
        _ = try await js("moveFirst()", in: tab)
        try await Task.sleep(for: .milliseconds(700))
        let moved = await texts()
        XCTAssertEqual(moved, ["The house is beautiful", "The dog sleeps", "The book is blue", "The cat is red"])
        XCTAssertEqual(fake.counters.strings, strings, "A node put back with its translation isn't sent again")

        // A page that reverts every change: bounded ping-pong.
        _ = try await js("fightBack(300)", in: tab)
        let fightStart = fake.counters.strings
        try await Task.sleep(for: .seconds(3))
        let fought = fake.counters.strings - fightStart
        let reverts = try await js("window.reverts", in: tab) as? Int ?? 0
        print("M12d-METRIC fight-back nodes=300 seconds=3 stringsTranslated=\(fought) pageReverts=\(reverts)")
        XCTAssertLessThanOrEqual(fought, 3 * 4 * 400 + 400, "At most 400 strings per 250 ms flush")
        // Show Original ends it, and every text is the page's own French.
        _ = await manager.showOriginal(tab)
        let after = fake.counters.strings
        try await Task.sleep(for: .milliseconds(800))
        XCTAssertEqual(fake.counters.strings, after, "Nothing is sent after Show Original")
        let fightTexts = try await js("[...document.querySelectorAll('#fight p')].every((p, i) => p.innerText === 'Le petit chat ' + i)", in: tab) as? Bool
        XCTAssertEqual(fightTexts, true)
        let original = await texts()
        XCTAssertEqual(original, ["La maison est belle", "Le chien dort", "Le livre est bleu", "Le chat est rouge"])
    }

    /// Navigation Reload Close Switch And Hibernate End Or Keep The Translation. Merged cases, run in order (each starts its own session):
    ///  - TranslationSmokeE2ETests.testNavigationEndsTheTranslation (caseNavigationEndsTheTranslation)
    ///  - AdversarialTranslationE2ETests.testReloadCloseSwitchAndHibernateWhileTranslated (caseReloadCloseSwitchAndHibernateWhileTranslated)
    /// Guards lessons: #140.
    func testNavigationReloadCloseSwitchAndHibernateEndOrKeepTheTranslation() async throws {
        try await scenario("TranslationSmokeE2ETests.testNavigationEndsTheTranslation") { try await caseNavigationEndsTheTranslation() }
        try await scenario("AdversarialTranslationE2ETests.testReloadCloseSwitchAndHibernateWhileTranslated (#140)") { try await caseReloadCloseSwitchAndHibernateWhileTranslated() }
    }

    /// Navigating away ends the translation: the next page is untranslated and detected afresh; Back brings the
    /// first page back in its original text (also out of the back-forward cache).
    func caseNavigationEndsTheTranslation() async throws {
        let window = start()
        let tab = try await open("/m12d/fr", language: "fr")
        let original = try await bodyHTML(tab)
        try runCommand("translate page", in: browser)
        let translated = await waitForPhase(.translated, of: tab)
        XCTAssertTrue(translated)
        let fake = try fake
        let batches = fake.counters.batches

        _ = try await js("document.getElementById('link').click(); 0", in: tab)
        let next = await waitForLoad(of: tab, title: "Nouvelle Page")
        XCTAssertTrue(next)
        let detected = await waitUntil { tab.state.pageLanguage == "fr" }
        XCTAssertTrue(detected, "The new page is detected afresh")
        XCTAssertEqual(tab.state.translation.phase, .original)
        XCTAssertFalse(tab.state.translation.isActive)
        let p1 = try await text("#p1", in: tab)
        XCTAssertEqual(p1, "Le chien est dans le jardin.", "The next page isn't translated")
        await expectButton("offered", in: window)
        XCTAssertEqual(fake.counters.batches, batches)
        XCTAssertFalse(TranslationMenuModel.shared.showsOriginalItem)

        tab.goBack()
        let back = await waitForLoad(of: tab, title: "Le Chat")
        XCTAssertTrue(back)
        let restored = await waitUntilAsync { ((try? await self.bodyHTML(tab)) ?? "") == original }
        XCTAssertTrue(restored, "Back shows the original text")
        XCTAssertEqual(tab.state.translation.phase, .original)
        // And it translates again normally.
        try runCommand("translate page", in: browser)
        let again = await waitForPhase(.translated, of: tab)
        XCTAssertTrue(again)
        let h = try await text("#h", in: tab)
        XCTAssertEqual(h, "Hello the world")
    }

    // MARK: 8. Lifecycle

    /// Reload, closing a tab mid-translation, switching tabs mid-translation, and hibernating a translated tab.
    func caseReloadCloseSwitchAndHibernateWhileTranslated() async throws {
        let window = start(["--hibernation-threshold-seconds=1"])
        let browser = try browser
        let manager = try manager
        // Reload: the page comes back in its original language.
        let tab = try await open("/qa/fr", language: "fr")
        _ = await manager.translate(tab)
        let translatedH = try await qaString("h.innerText", in: tab)
        XCTAssertEqual(translatedH, "Hello the world")
        tab.reload()
        let reloaded = await waitUntilAsync { (try? await self.string("h.innerText", in: tab)) == "Bonjour le monde" }
        XCTAssertTrue(reloaded)
        let redetected = await waitUntil { tab.state.pageLanguage == "fr" }
        XCTAssertTrue(redetected)
        XCTAssertEqual(tab.state.translation.phase, .original)

        // Back and Forward through the back-forward cache: both pages come back in the original (#140).
        _ = await manager.translate(tab)
        _ = try await js("document.getElementById('link').click(); 0", in: tab)
        let atNext = await waitForLoad(of: tab, title: "Suite")
        XCTAssertTrue(atNext)
        _ = await waitUntil { tab.state.pageLanguage == "fr" }
        let nextOutcome = await manager.translate(tab)
        XCTAssertEqual(nextOutcome, .translated)
        tab.goBack()
        let back = await waitForLoad(of: tab, title: "Le Chat")
        XCTAssertTrue(back)
        let backOriginal = await waitUntilAsync { (try? await self.string("h.innerText", in: tab)) == "Bonjour le monde" }
        XCTAssertTrue(backOriginal)
        tab.goForward()
        let forward = await waitForLoad(of: tab, title: "Suite")
        XCTAssertTrue(forward)
        let forwardOriginal = await waitUntilAsync { (try? await self.string("p1.innerText", in: tab)) == "Le chien est dans le jardin." }
        XCTAssertTrue(forwardOriginal, "Forward brings the translated page back in its original")
        XCTAssertEqual(tab.state.translation.phase, .original)
        let forwardAgain = await waitUntil { tab.state.pageLanguage == "fr" }
        XCTAssertTrue(forwardAgain)
        let translatesAgain = await manager.translate(tab)
        XCTAssertEqual(translatesAgain, .translated)

        // Close mid-translation (slow model).
        try setFake { $0.delay = 0.25 }
        let doomed = try await open("/qa/large?n=400", language: "fr")
        let closing = Task { await manager.translate(doomed) }
        let begun = await waitUntil(timeout: 5) { doomed.state.translation.done > 0 }
        XCTAssertTrue(begun)
        browser.closeTab(id: doomed.id)
        let closedOutcome = await closing.value
        XCTAssertEqual(closedOutcome, .cancelled)
        XCTAssertFalse(manager.events.contains { $0.hasPrefix("failed") }, "Closing isn't a failure")

        // Switch tabs mid-translation: it finishes in the background; the glyph follows the selected tab.
        let background = try await open("/qa/large?n=200", language: "fr")
        try setFake { $0.delay = 0.1 }
        let running = Task { await manager.translate(background) }
        _ = await waitUntil(timeout: 5) { background.state.translation.phase == .translating }
        let english = try await open("/qa/en", language: "en")
        let hidden = await waitUntil { self.buttonValue(in: window) == "hidden" }
        XCTAssertTrue(hidden, "The English tab in front: no glyph")
        let backgroundOutcome = await running.value
        XCTAssertEqual(backgroundOutcome, .translated, "The background tab's translation finishes")
        browser.selectTab(id: background.id)
        let shown = await waitUntil { self.buttonValue(in: window) == "translated" }
        XCTAssertTrue(shown)
        try setFake { $0.delay = 0 }

        // Hibernate a translated tab and wake it: original text, translatable again.
        browser.selectTab(id: english.id)
        let slept = await waitUntil(timeout: 8) { !background.isLoaded }
        XCTAssertTrue(slept, "The idle translated tab hibernates")
        XCTAssertEqual(background.state.translation, PageTranslationState(), "Its translation ended with the web view")
        let detections = manager.events.filter { $0 == "detected fr (lang)" }.count
        browser.selectTab(id: background.id)
        let woke = await waitUntil(timeout: 10) {
            background.isLoaded && !background.state.isLoading
                && manager.events.filter { $0 == "detected fr (lang)" }.count > detections
        }
        XCTAssertTrue(woke, "It wakes, loads and is detected again")
        let first = try await qaString("document.querySelector('p').innerText", in: background)
        XCTAssertEqual(first, "Le chat est sur la maison petit 0.", "It wakes in the original")
        let again = await manager.translate(background)
        XCTAssertEqual(again, .translated)
        let buttonState = await waitUntil { self.buttonValue(in: window) == "translated" }
        XCTAssertTrue(buttonState)
    }

    /// Unsupported Pair And Downloads. Merged cases, run in order (each starts its own session):
    ///  - TranslationSmokeE2ETests.testUnsupportedPair (caseUnsupportedPair)
    ///  - TranslationSmokeE2ETests.testDownloadableAndDownloadFailure (caseDownloadableAndDownloadFailure)
    func testUnsupportedPairAndDownloads() async throws {
        try await scenario("TranslationSmokeE2ETests.testUnsupportedPair") { try await caseUnsupportedPair() }
        try await scenario("TranslationSmokeE2ETests.testDownloadableAndDownloadFailure") { try await caseDownloadableAndDownloadFailure() }
    }

    // MARK: States

    /// Unsupported: the card says so and Translate is disabled; the Command Bar opens the card.
    func caseUnsupportedPair() async throws {
        let window = start()
        let fake = try fake
        fake.setStatus(.unsupported, from: "fr", to: "en")
        let tab = try await open("/m12d/fr", language: "fr")
        let card = try await openCard(in: window)
        XCTAssertEqual(card.model.availability, .unsupported)
        XCTAssertEqual(status(in: window), "This Mac can't translate French to English.")
        XCTAssertFalse(card.confirmButton.isEnabled)
        XCTAssertEqual(card.confirmButton.alphaValue, 0.4, accuracy: 0.01)
        try browser.dismissOverlay()

        try runCommand("translate page", in: browser)
        let reopened = await waitUntil { self.card(in: window) != nil }
        XCTAssertTrue(reopened, "The Command Bar opens the card to say why")
        XCTAssertEqual(tab.state.translation.phase, .failed)
        XCTAssertEqual(status(in: window), "This Mac can't translate French to English.")
        XCTAssertEqual(fake.counters.batches, 0)
        // Another target that works.
        try choose("aere.translateTarget.es", inPicker: "aere.translateTargetPicker", in: window)
        let ready = await waitUntil { self.card(in: window)?.model.availability == .installed }
        XCTAssertTrue(ready)
        XCTAssertEqual(self.card(in: window)?.confirmButton.isEnabled, true)
        try pressChecked("aere.translateConfirmButton", in: window)
        let translated = await waitForPhase(.translated, of: tab)
        XCTAssertTrue(translated)
        let h = try await text("#h", in: tab)
        XCTAssertEqual(h, "[es] Bonjour le monde")
        XCTAssertEqual(AereSettings.shared.translationTarget, "es")
        try browser.dismissOverlay()
    }

    /// Downloadable: the card explains, Language Settings is recorded (never opened), Download and Translate asks
    /// once and translates; a failed download says where to add the language.
    func caseDownloadableAndDownloadFailure() async throws {
        let window = start()
        let fake = try fake
        let manager = try manager
        fake.setStatus(.downloadable, from: "fr", to: "en")
        fake.setStatus(.downloadable, from: "de", to: "en")
        let tab = try await open("/m12d/fr", language: "fr")
        let card = try await openCard(in: window)
        XCTAssertEqual(card.confirmButton.title, "Download and Translate")
        XCTAssertEqual(status(in: window), PageTranslationManager.downloadMessage("fr", "en"))
        XCTAssertFalse(card.settingsButton.isHidden)
        try pressChecked("aere.translateSettingsButton", in: window)
        XCTAssertEqual(manager.languageSettingsRequests, 1, "Recorded, never opened under tests")
        XCTAssertLessThanOrEqual(card.showOriginalButton.frame.maxX, card.confirmButton.frame.minX, "The buttons don't overlap")
        XCTAssertLessThanOrEqual(card.confirmButton.frame.maxX, card.faceRect.maxX)
        saveSnapshot(of: card, "m12d-card-download-light")

        try pressChecked("aere.translateConfirmButton", in: window)
        let translated = await waitForPhase(.translated, of: tab)
        XCTAssertTrue(translated)
        XCTAssertEqual(fake.counters.downloadRequests, ["fr>en"])
        let h = try await text("#h", in: tab)
        XCTAssertEqual(h, "Hello the world")
        try browser.dismissOverlay()

        // The download fails.
        var configuration = fake.configuration
        configuration.downloadSucceeds = false
        fake.configuration = configuration
        let german = try await open("/m12d/de-nolang", language: "de")
        let germanCard = try await openCard(in: window)
        XCTAssertEqual(germanCard.model.availability, .downloadable)
        try pressChecked("aere.translateConfirmButton", in: window)
        let failed = await waitUntil { self.status(in: window).hasPrefix("Couldn't download German.") }
        XCTAssertTrue(failed, "Got: \(status(in: window))")
        XCTAssertEqual(german.state.translation.phase, .original)
        XCTAssertFalse(germanCard.settingsButton.isHidden, "Language Settings offered after a failed download")
        XCTAssertEqual(fake.counters.downloadRequests, ["fr>en", "de>en"])
        let d1 = try await text("#d1", in: german)
        XCTAssertEqual(d1, "Der Hund schläft im Garten.")
        try browser.dismissOverlay()
    }

    /// Failures And Misbehaving Translators Restore The Original. Merged cases, run in order (each starts its own session):
    ///  - TranslationSmokeE2ETests.testFailureMidPageRestoresTheOriginal (caseFailureMidPageRestoresTheOriginal)
    ///  - AdversarialTranslationE2ETests.testTranslatorThatMisbehaves (caseTranslatorThatMisbehaves)
    /// Guards lessons: #148.
    func testFailuresAndMisbehavingTranslatorsRestoreTheOriginal() async throws {
        try await scenario("TranslationSmokeE2ETests.testFailureMidPageRestoresTheOriginal") { try await caseFailureMidPageRestoresTheOriginal() }
        try await scenario("AdversarialTranslationE2ETests.testTranslatorThatMisbehaves (#148)") { try await caseTranslatorThatMisbehaves() }
    }

    /// The translator fails mid-page: every original comes back and the status line says what happened.
    func caseFailureMidPageRestoresTheOriginal() async throws {
        let window = start()
        let fake = try fake
        let tab = try await open("/m12d/large?n=600", language: "fr")
        let original = try await bodyHTML(tab)
        var configuration = fake.configuration
        configuration.failAfterBatches = 3
        configuration.failureReason = "The translation model stopped responding."
        fake.configuration = configuration
        _ = try await openCard(in: window)
        try pressChecked("aere.translateConfirmButton", in: window)
        let failed = await waitForPhase(.failed, of: tab)
        XCTAssertTrue(failed)
        XCTAssertEqual(status(in: window),
                       "Translation stopped: The translation model stopped responding. The page is back to its original text.")
        let restored = await waitUntilAsync { ((try? await self.bodyHTML(tab)) ?? "") == original }
        XCTAssertTrue(restored, "Every original is back")
        XCTAssertEqual(fake.counters.failedBatches, 1)
        await expectButton("offered", in: window)
        XCTAssertTrue(try manager.events.contains { $0.hasPrefix("restored") && $0.hasSuffix("after failure") })
        try browser.dismissOverlay()
    }

    // MARK: 7. Translator failures

    /// Wrong counts, empty answers (#148), a slow model with Show Original or navigation in the middle (late
    /// answers never reach the restored or the new page), and a target equal to the source.
    func caseTranslatorThatMisbehaves() async throws {
        start()
        let manager = try manager
        let fake = try fake
        let tab = try await open("/qa/large?n=300", language: "fr")
        let original = try await bodyHTML(tab)

        // One string short.
        try setFake { $0.transform = { texts in texts.dropLast().map { FakePageTranslator.fakeTranslation($0, from: "fr", to: "en") } } }
        let short = await manager.translate(tab)
        guard case .failed(let message) = short else { return XCTFail("Got \(short)") }
        XCTAssertTrue(message.contains("wrong number of strings"), message)
        let shortRestored = await waitUntilAsync { ((try? await self.bodyHTML(tab)) ?? "") == original }
        XCTAssertTrue(shortRestored, "A wrong count restores the page")
        // Too many strings.
        try setFake { $0.transform = { texts in texts + ["extra"] } }
        let long = await manager.translate(tab)
        guard case .failed = long else { return XCTFail("Got \(long)") }
        let longRestored = await waitUntilAsync { ((try? await self.bodyHTML(tab)) ?? "") == original }
        XCTAssertTrue(longRestored)

        // Empty and blank answers: that text keeps its original instead of vanishing.
        try setFake { $0.transform = { texts in texts.map { $0.contains("petit") ? " \n " : $0.hasPrefix("Le chat") ? "" : "X" } } }
        let empty = await manager.translate(tab)
        XCTAssertEqual(empty, .translated)
        let emptyText = try await qaString("document.querySelector('p').innerText", in: tab)
        XCTAssertEqual(emptyText, "Le chat est sur la maison petit 0.", "Blank answers don't blank the page")
        _ = await manager.showOriginal(tab)

        // A slow model: Show Original after the first batch; nothing arrives afterwards.
        try setFake {
            $0.transform = nil
            $0.delay = 0.3
        }
        let slowTask = Task { await manager.translate(tab) }
        let firstBatch = await waitUntil(timeout: 5) { tab.state.translation.done > 0 }
        XCTAssertTrue(firstBatch)
        _ = await manager.showOriginal(tab)
        let slowOutcome = await slowTask.value
        XCTAssertEqual(slowOutcome, .cancelled)
        let batchesAtStop = fake.counters.batches
        try await Task.sleep(for: .milliseconds(1200))
        let afterStop = try await bodyHTML(tab)
        XCTAssertEqual(afterStop, original, "No late batch is written into the restored page")
        XCTAssertLessThanOrEqual(fake.counters.batches, batchesAtStop + 1, "At most the batch in flight finishes")
        XCTAssertEqual(tab.state.translation.phase, .original)

        // A slow model and the user navigates away: the new page is never written to.
        let navTask = Task { await manager.translate(tab) }
        let started = await waitUntil(timeout: 5) { tab.state.translation.done > 0 }
        XCTAssertTrue(started)
        tab.load(fixtureURL("/qa/next"))
        let arrived = await waitForLoad(of: tab, title: "Suite")
        XCTAssertTrue(arrived)
        let navOutcome = await navTask.value
        XCTAssertEqual(navOutcome, .cancelled)
        try await Task.sleep(for: .milliseconds(900))
        let next = try await qaString("p1.innerText", in: tab)
        XCTAssertEqual(next, "Le chien est dans le jardin.", "Late answers never reach the next page")
        XCTAssertEqual(tab.state.translation.phase, .original)

        // Target == source.
        try setFake { $0.delay = 0 }
        let detected = await waitUntil { tab.state.pageLanguage == "fr" }
        XCTAssertTrue(detected)
        let same = await manager.translate(tab, to: "fr")
        XCTAssertEqual(same, .sameLanguage("fr"))
        let unchanged = try await qaString("p1.innerText", in: tab)
        XCTAssertEqual(unchanged, "Le chien est dans le jardin.")
    }

    /// Incognito Translates And Records Nothing. Merged cases, run in order (each starts its own session):
    ///  - TranslationSmokeE2ETests.testIncognitoTranslatesAndRecordsNothing (caseIncognitoTranslatesAndRecordsNothing)
    ///  - AdversarialTranslationE2ETests.testAlwaysTranslateInIncognitoSavesNothing (caseAlwaysTranslateInIncognitoSavesNothing)
    func testIncognitoTranslatesAndRecordsNothing() async throws {
        try await scenario("TranslationSmokeE2ETests.testIncognitoTranslatesAndRecordsNothing") { try await caseIncognitoTranslatesAndRecordsNothing() }
        try await scenario("AdversarialTranslationE2ETests.testAlwaysTranslateInIncognitoSavesNothing") { try await caseAlwaysTranslateInIncognitoSavesNothing() }
    }

    // MARK: Incognito

    /// Incognito translates like any window, but its target stays in memory and there's no "Always translate".
    func caseIncognitoTranslatesAndRecordsNothing() async throws {
        _ = start()
        let incognito = AereAppController.shared.openIncognitoWindow()
        defer { incognito.window?.close() }
        let privateWindow = try XCTUnwrap(incognito.window)
        XCTAssertTrue(incognito.availableCommands.contains(.translatePage))
        let tab = try await open("/m12d/fr", language: "fr", in: incognito)
        await expectButton("offered", in: privateWindow)
        try pressChecked("aere.translateButton", in: privateWindow)
        let shown = await waitUntil { self.card(in: privateWindow)?.model.availability == .installed }
        XCTAssertTrue(shown)
        let card = try XCTUnwrap(card(in: privateWindow))
        XCTAssertNil(card.model.alwaysTranslate)
        XCTAssertTrue(card.alwaysToggle.isHidden, "No Always translate in incognito")
        try choose("aere.translateTarget.de", inPicker: "aere.translateTargetPicker", in: privateWindow)
        XCTAssertEqual(try manager.incognitoTarget, "de")
        XCTAssertNil(AereSettings.shared.translationTarget, "The choice isn't saved")
        let readyToTranslate = await waitUntil { self.card(in: privateWindow)?.model.availability == .installed }
        XCTAssertTrue(readyToTranslate)
        try pressChecked("aere.translateConfirmButton", in: privateWindow)
        let translated = await waitForPhase(.translated, of: tab)
        let events = (try? manager.events) ?? []
        XCTAssertTrue(translated, "\(tab.state.translation) events: \(events)")
        let h = try await text("#h", in: tab)
        XCTAssertEqual(h, "[de] Bonjour le monde")
        XCTAssertTrue(AereSettings.shared.alwaysTranslateLanguages.isEmpty)
        XCTAssertFalse(try manager.events.joined(separator: " ").contains("Bonjour"), "No page text kept")
        incognito.dismissOverlay()
        // The normal window still targets English.
        let normal = try await open("/m12d/fr", language: "fr")
        XCTAssertEqual(try manager.target(for: normal), "en")
    }

    // MARK: 10. Settings and incognito

    /// "Always translate French" applies in incognito windows too, but nothing an incognito window does is saved:
    /// its target stays in memory and the defaults keys never change; the next launch has no trace of it.
    func caseAlwaysTranslateInIncognitoSavesNothing() async throws {
        let storage = UUID()
        start(storage: storage)
        AereSettings.shared.setAlwaysTranslate("fr", true)
        let defaults = AereLaunchOptions.current.isolatedUserDefaults
        func saved() -> String {
            "\(defaults.object(forKey: AereSettings.translationTargetKey) ?? "nil")|"
                + "\(defaults.object(forKey: AereSettings.alwaysTranslateKey) ?? "nil")"
        }
        let before = saved()
        XCTAssertTrue(before.contains("fr"))
        let incognito = AereAppController.shared.openIncognitoWindow()
        let privateWindow = try XCTUnwrap(incognito.window)
        let french = try await open("/qa/fr", language: "fr", in: incognito)
        let auto = await waitForPhase(.translated, of: french)
        XCTAssertTrue(auto, "Always translate applies in incognito too (reading a setting saves nothing)")
        let german = try await open("/qa/de", language: "de", in: incognito)
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertEqual(german.state.translation.phase, .original, "Only French")
        XCTAssertTrue(driver.pressElement(identifier: "aere.translateButton", in: privateWindow))
        let cardShown = await waitUntil { self.card(in: privateWindow)?.model.availability != nil }
        XCTAssertTrue(cardShown)
        try choose("aere.translateTarget.es", inPicker: "aere.translateTargetPicker", in: privateWindow)
        XCTAssertEqual(try manager.incognitoTarget, "es")
        XCTAssertEqual(saved(), before, "Nothing written to the defaults from incognito")
        XCTAssertNil(AereSettings.shared.translationTarget)
        incognito.dismissOverlay()
        privateWindow.close()

        start(storage: storage)
        XCTAssertNil(try manager.incognitoTarget, "The incognito target is gone after a relaunch")
        XCTAssertEqual(AereSettings.shared.alwaysTranslateLanguages, ["fr"])
        XCTAssertNil(AereSettings.shared.translationTarget)
    }

    // MARK: Persistence

    /// The target language and "Always translate French" survive a relaunch; the latter translates French pages
    /// as they load.
    func testAlwaysTranslateAndTargetPersistAcrossRelaunch() async throws {
        let storage = UUID()
        let window = start(storage: storage)
        let tab = try await open("/m12d/fr", language: "fr")
        let card = try await openCard(in: window)
        XCTAssertFalse(card.alwaysToggle.isHidden)
        XCTAssertEqual(card.alwaysToggle.accessibilityLabel(), "Always translate French")
        XCTAssertFalse(card.alwaysToggle.isOn)
        try choose("aere.translateTarget.es", inPicker: "aere.translateTargetPicker", in: window)
        XCTAssertEqual(AereSettings.shared.translationTarget, "es")
        try toggle("aere.translateAlwaysToggle", in: window).performClick(nil)
        XCTAssertEqual(AereSettings.shared.alwaysTranslateLanguages, ["fr"])
        let translated = await waitForPhase(.translated, of: tab)
        XCTAssertTrue(translated, "Turning it on translates this page too")
        try browser.dismissOverlay()

        let relaunched = start(storage: storage)
        XCTAssertEqual(AereSettings.shared.translationTarget, "es")
        XCTAssertEqual(AereSettings.shared.alwaysTranslateLanguages, ["fr"])
        let again = try await open("/m12d/fr", language: "fr")
        let auto = await waitForPhase(.translated, of: again)
        XCTAssertTrue(auto, "A French page translates as it loads")
        let h = try await text("#h", in: again)
        XCTAssertEqual(h, "[es] Bonjour le monde")
        XCTAssertTrue(try manager.events.contains { $0.hasPrefix("auto-translate fr") })
        let german = try await open("/m12d/de-nolang", language: "de")
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(german.state.translation.phase, .original, "Only French is always translated")

        // Off again: the next French page stays French.
        try browser.selectTab(id: again.id)
        _ = try await openCard(in: relaunched)
        XCTAssertTrue(try toggle("aere.translateAlwaysToggle", in: relaunched).isOn)
        try toggle("aere.translateAlwaysToggle", in: relaunched).performClick(nil)
        XCTAssertTrue(AereSettings.shared.alwaysTranslateLanguages.isEmpty)
        try browser.dismissOverlay()
        let plain = try await open("/m12d/fr", language: "fr")
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(plain.state.translation.phase, .original)
    }
}
