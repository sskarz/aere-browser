@testable import Aere_Browser
import AppKit
import Foundation
import WebKit
import XCTest

@MainActor
extension TranslationE2ETests {
    /// Large Huge Deep And Giant Pages. Merged cases, run in order (each starts its own session):
    ///  - TranslationSmokeE2ETests.testLargePagePerformance (caseLargePagePerformance)
    ///  - AdversarialTranslationE2ETests.testHugeDeepAndGiantPages (caseHugeDeepAndGiantPages)
    /// Guards lessons: #149.
    func testLargeHugeDeepAndGiantPages() async throws {
        try await scenario("TranslationSmokeE2ETests.testLargePagePerformance") { try await caseLargePagePerformance() }
        try await scenario("AdversarialTranslationE2ETests.testHugeDeepAndGiantPages (#149)") { try await caseHugeDeepAndGiantPages() }
    }

    // MARK: Performance

    /// A 3000-paragraph page (6000 text nodes with letters): how long the whole first pass takes with the instant fake (the
    /// cost of walking, messaging and writing back, not of a model).
    func caseLargePagePerformance() async throws {
        _ = start()
        let tab = try await open("/m12d/large?n=3000", language: "fr")
        let fake = try fake
        let manager = try manager
        let started = Date()
        let outcome = await manager.translate(tab)
        let elapsed = Date().timeIntervalSince(started)
        XCTAssertEqual(outcome, .translated)
        let nodes = tab.state.translation.total
        XCTAssertEqual(nodes, 6000, "Two text nodes a paragraph (\" 2999.\" has no letters)")
        let last = try await string("document.querySelector('p:last-of-type').textContent", in: tab)
        XCTAssertEqual(last, "The cat is on the house small 2999.")
        print("M12d-METRIC translate-large-page nodes=\(nodes) batches=\(fake.counters.batches) "
              + "ms=\(Int(elapsed * 1000)) firstPassMs=\(Int(manager.lastDuration * 1000))")
        XCTAssertLessThan(elapsed, 30, "6000 nodes translate in well under half a minute")
        let restoreStart = Date()
        let restored = await manager.showOriginal(tab)
        print("M12d-METRIC restore-large-page nodes=\(restored) ms=\(Int(Date().timeIntervalSince(restoreStart) * 1000))")
        XCTAssertEqual(restored, 6000)
    }

    // MARK: 5. Size

    /// 30,100 text nodes (was 50,000: the cap is 30,000, so 100 past it proves the cut and costs 40 % less time; the first pass stops at 30,000 and says so, #149), a 5000-level DOM and a 1 MB text node:
    /// caps hold, the main thread keeps turning, Show Original restores everything.
    func caseHugeDeepAndGiantPages() async throws {
        start()
        let manager = try manager
        let fake = try fake
        let tab = try await open("/qa/huge?n=30100", language: "fr")
        // How long the main thread goes without turning while the translation runs.
        var last = Date()
        var worst: TimeInterval = 0
        let timer = Timer(timeInterval: 0.01, repeats: true) { _ in
            MainActor.assumeIsolated {
                let now = Date()
                worst = max(worst, now.timeIntervalSince(last))
                last = now
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        let started = Date()
        let outcome = await manager.translate(tab)
        let elapsed = Date().timeIntervalSince(started)
        timer.invalidate()
        XCTAssertEqual(outcome, .translated)
        XCTAssertEqual(tab.state.translation.total, PageTranslationManager.maxItems, "The first pass stops at the cap")
        XCTAssertTrue(tab.state.translation.message.hasPrefix("Translated the first 30,000 pieces of text"),
                      "The status says the page was cut (\(tab.state.translation.message))")
        let edge = try await js("(() => { const s = document.querySelectorAll('span'); return [29999, 30000, 30099].map(i => s[i].firstChild.data.trim()); })()",
                                in: tab) as? [String]
        XCTAssertEqual(edge, ["The cat 29999", "Le chat 30000", "Le chat 30099"])
        print("M12d-METRIC huge-page nodes=30100 translated=\(tab.state.translation.total) batches=\(fake.counters.batches) "
              + "ms=\(Int(elapsed * 1000)) worstMainThreadStallMs=\(Int(worst * 1000))")
        XCTAssertLessThan(elapsed, 60)
        XCTAssertLessThan(worst, 3, "The main thread never stalls for seconds")
        let restoreStart = Date()
        let restored = await manager.showOriginal(tab)
        print("M12d-METRIC huge-page-restore nodes=\(restored) ms=\(Int(Date().timeIntervalSince(restoreStart) * 1000))")
        XCTAssertEqual(restored, 30_000)
        try browser.closeTab(id: tab.id)

        // 5000 levels deep (built by script; the HTML parser would flatten it).
        let deep = try await open("/qa/deep", language: "fr")
        let deepHTML = try await bodyHTML(deep)
        let deepOutcome = await manager.translate(deep)
        XCTAssertEqual(deepOutcome, .translated)
        let leaf = try await qaString("leaf.innerText", in: deep)
        XCTAssertEqual(leaf, "The dog is small", "Text 5000 levels down is translated")
        XCTAssertEqual(deep.state.translation.total, 7)
        // Text added deep down while translated.
        _ = try await js("{ const s = document.createElement('span'); s.id = 'deep-new'; s.textContent = 'Le livre'; leaf.parentElement.appendChild(s); } 0", in: deep)
        let deepAdded = await waitUntilAsync { (try? await self.string("document.getElementById('deep-new').innerText", in: deep)) == "The book" }
        XCTAssertTrue(deepAdded)
        _ = try await js("document.getElementById('deep-new').remove(); 0", in: deep)
        _ = await manager.showOriginal(deep)
        let deepAfter = try await bodyHTML(deep)
        XCTAssertEqual(deepAfter.count, deepHTML.count)
        XCTAssertTrue(deepAfter == deepHTML, "The deep page is restored exactly")
        try browser.closeTab(id: deep.id)

        // One 1 MB text node: not sent (over 20,000 characters), the rest is translated, nothing stalls.
        let giant = try await open("/qa/bignode", language: "fr")
        fake.resetCounters()
        let giantStart = Date()
        let giantOutcome = await manager.translate(giant)
        XCTAssertEqual(giantOutcome, .translated)
        let small = try await qaString("small.innerText", in: giant)
        XCTAssertEqual(small, "The dog is red")
        // The HTML parser splits it into Text nodes of 65,536 characters; each is over the 20,000-character limit.
        let big = try await js("[big.childNodes.length, big.textContent.length, big.textContent.startsWith('le chat le chat')]", in: giant) as? [Any]
        XCTAssertEqual(big?[1] as? Int, 131_072 * 8, "The giant text is untouched")
        XCTAssertEqual(big?[2] as? Bool, true)
        print("M12d-QA-NOTE giant-node textNodes=\(big?[0] ?? "?")")
        let gap2 = try await js("[gap2.firstChild.data.slice(0, 3), gap2.firstChild.data.length]", in: giant) as? [Any]
        XCTAssertEqual(gap2?.first as? String, "The", "A node with 15,000 spaces inside is translated")
        let giantMs = Int(Date().timeIntervalSince(giantStart) * 1000)
        print("M12d-METRIC giant-node chars=1048576 gap=30000 ms=\(giantMs) sentChars=\(fake.counters.characters)")
        XCTAssertLessThan(giantMs, 3_000, "Long text and long runs of spaces don't stall the walk")
        XCTAssertLessThan(fake.counters.characters, 20_000)
    }

    /// Hostile Page World And Unicode Opt Outs Shadow DOMAnd Iframes. Merged cases, run in order (each starts its own session):
    ///  - AdversarialTranslationE2ETests.testHostilePageWorldCannotReachOrBreakTranslation (caseHostilePageWorldCannotReachOrBreakTranslation)
    ///  - AdversarialTranslationE2ETests.testUnicodeOptOutsShadowDOMAndIframes (caseUnicodeOptOutsShadowDOMAndIframes)
    func testHostilePageWorldAndUnicodeOptOutsShadowDOMAndIframes() async throws {
        try await scenario("AdversarialTranslationE2ETests.testHostilePageWorldCannotReachOrBreakTranslation") { try await caseHostilePageWorldCannotReachOrBreakTranslation() }
        try await scenario("AdversarialTranslationE2ETests.testUnicodeOptOutsShadowDOMAndIframes") { try await caseUnicodeOptOutsShadowDOMAndIframes() }
    }

    // MARK: 4. Hostile pages

    /// The page world breaks or spies on every DOM and JS built-in the translation script uses, and plants a fake
    /// `__aereTranslate`: the aere world is unaffected, the page's hooks are never called, it sees no ids, and
    /// markup in text or in a translation is written as text (nothing parsed, nothing run).
    func caseHostilePageWorldCannotReachOrBreakTranslation() async throws {
        start()
        let tab = try await open("/qa/hostile", language: "fr")
        let manager = try manager
        let original = try await bodyHTML(tab)
        let hooksBefore = try await js("window.hookCalls", in: tab) as? Int ?? -1
        // The "model" answers with markup for the text that mentions <script>.
        try setFake { configuration in
            configuration.transform = { texts in
                texts.map { text in
                    text.contains("pwned") ? "<img src=x onerror=\"window.pwned = 3\"><script>window.pwned = 4</script>" + text
                        : FakePageTranslator.fakeTranslation(text, from: "fr", to: "en")
                }
            }
        }
        let outcome = await manager.translate(tab)
        XCTAssertEqual(outcome, .translated, "\(manager.events.suffix(3))")
        let html = try await bodyHTML(tab)
        XCTAssertTrue(html.contains("Hello the world"), html)
        XCTAssertTrue(html.contains("title=\"The title\""), "Attributes are translated despite the page's getAttribute")
        XCTAssertTrue(html.contains("&lt;img src=x onerror=\"window.pwned = 3\"&gt;&lt;script&gt;"), "Markup is text: \(html)")
        try await Task.sleep(for: .milliseconds(300))
        let state = try await js("""
        [String(window.pwned), document.querySelectorAll('img').length, document.querySelectorAll('body script').length,
         String(window.fakeCalled), window.hookCalls,
         document.querySelectorAll('[data-aere], [data-aere-id], [class*="aere"]').length,
         Object.keys(window).filter(k => k.toLowerCase().includes('aere')).join(',')]
        """, in: tab) as? [Any]
        XCTAssertEqual(state?[0] as? String, "undefined", "No script ran")
        XCTAssertEqual(state?[1] as? Int, 0, "No element was created")
        XCTAssertEqual(state?[2] as? Int, 0)
        XCTAssertEqual(state?[3] as? String, "undefined", "The page's fake API is never called")
        XCTAssertEqual(state?[4] as? Int, hooksBefore, "The aere world never runs the page's hooks")
        XCTAssertEqual(state?[5] as? Int, 0, "No ids or markers in the DOM")
        XCTAssertEqual(state?[6] as? String, "__aereTranslate", "The page sees only its own fake")
        XCTAssertFalse(manager.events.joined(separator: " ").contains("pwned"), "Events never hold page text")

        _ = await manager.showOriginal(tab)
        let after = try await bodyHTML(tab)
        XCTAssertEqual(after, original, "Restored exactly")
    }

    // MARK: 6. Text that isn't plain

    /// Emoji sequences, combining marks, zero-width characters, NBSP, RTL and bidi controls, astral letters come
    /// back code point for code point; opt-outs hold at any depth; shadow DOM and iframes are left alone and keep
    /// working.
    func caseUnicodeOptOutsShadowDOMAndIframes() async throws {
        start()
        let tab = try await open("/qa/unicode", language: "fr")
        let manager = try manager
        let before = try await qaString("codePoints(document.body.innerHTML)", in: tab)
        let outcome = await manager.translate(tab)
        XCTAssertEqual(outcome, .translated)
        let shown = try await js("""
        ['emoji', 'zw', 'nbsp', 'deep-no', 'yes-inside', 'astral'].map(id => document.getElementById(id).firstChild.data)
        """, in: tab) as? [String]
        XCTAssertEqual(shown?[0], "The cat 🐱‍👤 is red 👨‍👩‍👧 !", "Emoji sequences survive")
        for mark in ["\u{200B}", "\u{200D}", "\u{2060}"] {
            XCTAssertEqual(shown?[1].components(separatedBy: mark).count, 2, "Each zero-width character is kept once")
        }
        XCTAssertEqual(shown?[2], "\u{A0}\u{A0}The dog\u{A0}", "NBSP padding is kept")
        XCTAssertEqual(shown?[3], "Le chat", "translate=\"no\" holds three levels down")
        XCTAssertEqual(shown?[4], "Le chien", "translate=\"yes\" inside translate=\"no\" isn't translated (documented limit)")
        XCTAssertEqual(shown?[5], "The cat 𝔏𝔢 𝔠𝔥𝔞𝔱".replacingOccurrences(of: "𝔏𝔢 𝔠𝔥𝔞𝔱", with: "⟦𝔏𝔢⟧ ⟦𝔠𝔥𝔞𝔱⟧"))
        let shadow = try await qaString("document.getElementById('host').shadowRoot.getElementById('sh').innerText", in: tab)
        XCTAssertEqual(shadow, "Le chat est rouge", "Shadow DOM isn't translated (documented)")
        let frame = try await qaString("document.getElementById('frame').contentDocument.getElementById('inner').innerText", in: tab)
        XCTAssertEqual(frame, "Le chat est rouge", "Iframes aren't translated (documented)")
        // Both still work: the page can change them, and nothing breaks.
        _ = try await js("document.getElementById('host').shadowRoot.getElementById('sh').textContent = 'Le chien'; document.getElementById('frame').contentDocument.body.append('Le livre'); 0", in: tab)
        _ = await manager.showOriginal(tab)
        let after = try await qaString("codePoints(document.body.innerHTML)", in: tab)
        XCTAssertEqual(after, before, "Every code point is back (Swift string equality would hide NFC/NFD differences)")
        let comb = try await qaString("codePoints(comb.firstChild.data)", in: tab)
        XCTAssertTrue(comb.contains("101,769"), "Decomposed é stays decomposed")
        let shadowAfter = try await qaString("document.getElementById('host').shadowRoot.getElementById('sh').innerText", in: tab)
        XCTAssertEqual(shadowAfter, "Le chien", "The page's own shadow DOM change is kept")
    }

    /// Split View panes translate independently; Translate Page acts on an open Peek's page; a second window has
    /// its own pages.
    func testSplitViewPeekAndSecondWindow() async throws {
        let window = start()
        let browser = try browser
        let manager = try manager
        let a = try await open("/qa/fr", language: "fr")
        let b = try await open("/qa/de", language: "de")
        browser.selectTab(id: a.id)
        XCTAssertTrue(browser.addToSplit(b.id))
        XCTAssertEqual(browser.selectedTab?.id, b.id, "The added pane is focused")
        browser.toggleTranslation()
        let bTranslated = await waitForPhase(.translated, of: b)
        XCTAssertTrue(bTranslated)
        let bText = try await qaString("p1.innerText", in: b), aText = try await qaString("p1.innerText", in: a)
        XCTAssertEqual(bText, "The Dog sleeps in the Garden.", "(the fake keeps German nouns' capitals)")
        XCTAssertEqual(aText, "Le chat est sur la maison.", "The other pane is untouched")
        browser.focusPane(0)
        let offered = await waitUntil { self.buttonValue(in: window) == "offered" }
        XCTAssertTrue(offered, "The glyph follows the focused pane")
        browser.toggleTranslation()
        let aTranslated = await waitForPhase(.translated, of: a)
        XCTAssertTrue(aTranslated)
        browser.focusPane(1)
        browser.toggleTranslation()
        let bOriginal = await waitForPhase(.original, of: b)
        XCTAssertTrue(bOriginal)
        XCTAssertEqual(a.state.translation.phase, .translated, "Show Original in one pane leaves the other")
        let bBack = try await qaString("p1.innerText", in: b)
        XCTAssertEqual(bBack, "Der Hund schläft im Garten.")
        await saveComposedSnapshot(window: window, "m12d-qa-split-one-pane-translated")

        // Peek of a foreign page: Translate Page translates the Peek, not the pane behind it.
        browser.showPeek(fixtureURL("/qa/next"))
        let peekOpen = await waitUntil { browser.peek != nil }
        XCTAssertTrue(peekOpen)
        let peekTab = try XCTUnwrap(browser.peek?.tab as? WebKitTab)
        let peekReady = await waitUntil(timeout: 10) { !peekTab.state.isLoading && peekTab.state.pageLanguage == "fr" }
        XCTAssertTrue(peekReady)
        browser.toggleTranslation()
        let peekTranslated = await waitForPhase(.translated, of: peekTab)
        XCTAssertTrue(peekTranslated)
        let peekText = try await qaString("p1.innerText", in: peekTab)
        XCTAssertEqual(peekText, "The dog is in the garden.")
        XCTAssertEqual(b.state.translation.phase, .original, "The focused pane behind the Fold is untouched")
        browser.dismissOverlay()

        // A second window.
        let second = try XCTUnwrap(AereAppController.shared.openBrowserWindow())
        defer { second.window?.close() }
        let other = try await open("/qa/fr", language: "fr", in: second)
        let otherOutcome = await manager.translate(other)
        XCTAssertEqual(otherOutcome, .translated)
        XCTAssertEqual(a.state.translation.phase, .translated)
        XCTAssertEqual(b.state.translation.phase, .original)
        _ = await manager.showOriginal(other)
        XCTAssertEqual(a.state.translation.phase, .translated, "Each window's pages are their own")
    }

    /// Card In Light Dark And ANarrow Window. Merged cases, run in order (each starts its own session):
    ///  - TranslationSmokeE2ETests.testCardInLightAndDark (caseCardInLightAndDark)
    ///  - AdversarialTranslationE2ETests.testCardInANarrowWindowWithLongLanguageNames (caseCardInANarrowWindowWithLongLanguageNames)
    /// Guards lessons: #144.
    func testCardInLightDarkAndANarrowWindow() async throws {
        try await scenario("TranslationSmokeE2ETests.testCardInLightAndDark (#144)") { try await caseCardInLightAndDark() }
        try await scenario("AdversarialTranslationE2ETests.testCardInANarrowWindowWithLongLanguageNames") { try await caseCardInANarrowWindowWithLongLanguageNames() }
    }

    // MARK: Look

    /// The card in Light and Dark: the face follows the appearance, nothing overlaps or is cut off.
    func caseCardInLightAndDark() async throws {
        for dark in [false, true] {
            let mode = dark ? "dark" : "light"
            let window = start(dark: dark)
            let tab = try await open("/m12d/fr", language: "fr")
            let card = try await openCard(in: window)
            card.layoutSubtreeIfNeeded()
            try assertFace(of: card, dark: dark)
            XCTAssertEqual(AereTheme.Swatch.isDark(card.effectiveAppearance), dark)
            for label in [card.summaryLabel, card.statusLabel] {
                XCTAssertGreaterThanOrEqual(label.frame.height + 0.5, label.fittingSize.height, "\(label.stringValue) isn't cut off")
                XCTAssertLessThanOrEqual(label.frame.maxX, card.faceRect.maxX)
            }
            XCTAssertLessThanOrEqual(card.showOriginalButton.frame.maxX, card.confirmButton.frame.minX)
            XCTAssertLessThanOrEqual(card.confirmButton.frame.maxY, card.faceRect.maxY)
            saveSnapshot(of: card, "m12d-card-\(mode)")
            await saveComposedSnapshot(window: window, "m12d-card-window-\(mode)")
            try pressChecked("aere.translateConfirmButton", in: window)
            _ = await waitForPhase(.translated, of: tab)
            card.layoutSubtreeIfNeeded()
            saveSnapshot(of: card, "m12d-card-translated-\(mode)")
            try browser.dismissOverlay()
            await saveComposedSnapshot(window: window, "m12d-translated-\(mode)")
            let button = try XCTUnwrap(driver.findView(identifier: "aere.translateButton", in: window) as? ScribbleIconButton)
            XCTAssertEqual(button.glyphColor, .accent, "The red accent marks a translated page")
            // The glyph on its own (it stays visible while the other tools fade, #144; the alpha is set for the picture only).
            let tools = button.alphaValue
            button.alphaValue = 1
            saveSnapshot(of: button, "m12d-translate-glyph-\(mode)")
            button.alphaValue = tools
        }
    }

    // MARK: 11. Layout

    /// The card at the minimum window size with long language names, in Light and Dark: nothing cut off or outside.
    func caseCardInANarrowWindowWithLongLanguageNames() async throws {
        for dark in [false, true] {
            let mode = dark ? "dark" : "light"
            let window = start(dark: dark)
            window.setFrame(NSRect(origin: window.frame.origin, size: window.minSize), display: true)
            window.layoutIfNeeded()
            let browser = try browser
            let fake = try fake
            let tab = try await open("/qa/zh", language: "zh-Hant")
            _ = tab
            fake.setStatus(.downloadable, from: "zh-Hant", to: "zh-Hans")
            let button = browser.rootView.sidebar.translateButton
            let offered = await waitUntil { self.buttonValue(in: window) == "offered" }
            XCTAssertTrue(offered)
            window.layoutIfNeeded()
            browser.rootView.sidebar.layoutSubtreeIfNeeded()
            XCTAssertEqual(button.alphaValue, 1, "The glyph shows in the smallest window too")
            XCTAssertTrue(driver.pressElement(identifier: "aere.translateButton", in: window))
            let shown = await waitUntil { self.card(in: window)?.model.availability != nil }
            XCTAssertTrue(shown)
            try choose("aere.translateTarget.zh-Hans", inPicker: "aere.translateTargetPicker", in: window)
            let ready = await waitUntil { self.card(in: window)?.model.availability == .downloadable }
            XCTAssertTrue(ready)
            let card = try XCTUnwrap(card(in: window))
            window.contentView?.layoutSubtreeIfNeeded()
            card.layoutSubtreeIfNeeded()
            XCTAssertEqual(card.summaryLabel.stringValue, "Translate from Chinese, Traditional to Chinese, Simplified")
            XCTAssertEqual(card.confirmButton.title, "Download and Translate")
            let problems = layoutProblems(in: card)
            XCTAssertTrue(problems.isEmpty, "Layout problems (\(mode)):\n" + problems.joined(separator: "\n"))
            let content = try XCTUnwrap(window.contentView)
            XCTAssertTrue(content.bounds.contains(card.convert(card.bounds, to: content)), "The card fits the window (\(mode))")
            XCTAssertLessThanOrEqual(card.showOriginalButton.frame.maxX, card.confirmButton.frame.minX)
            saveSnapshot(window: window, "m12d-qa-card-narrow-\(mode)")
            saveSnapshot(of: card, "m12d-qa-card-long-names-\(mode)")
            browser.dismissOverlay()
            AereSettings.shared.setTranslationTarget(nil)
        }
    }
}
