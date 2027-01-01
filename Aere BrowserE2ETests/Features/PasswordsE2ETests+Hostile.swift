@testable import Aere_Browser
import AppKit
import Foundation
import SQLite3
import WebKit
import XCTest

@MainActor
extension PasswordsE2ETests {
    // MARK: 1. The page can't reach Aere's script

    func testPageWorldCannotReachThePasswordScriptHookItOrFakeItsMessages() async throws {
        let window = launch()
        let manager = try manager
        let password = "Fake-qa-hook-1"
        try await save("alice", password, origin: primaryOrigin)

        // Nothing of Aere's is visible from the page world.
        let plain = try await openTabAndWait(fixtureURL("/qa/login"))
        let reach = try await jsString("""
            [typeof window.__aerePasswords, typeof window.__aereInstalled, typeof window.__aereMedia,
             typeof (window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.aere)].join(',')
            """, in: plain)
        XCTAssertEqual(reach, "undefined,undefined,undefined,undefined", "The page world sees none of Aere's script")
        let aereWorld = await withCheckedContinuation { continuation in
            (plain as? WebKitTab)?.callInAereWorld("return typeof window.__aerePasswords;") { continuation.resume(returning: $0 as? String) }
        }
        XCTAssertEqual(aereWorld, "object", "…while it is there in the \"aere\" world")

        // Fake messages from the page world: there is no handler to post to.
        let before = manager.events.count
        let spoofed = try await jsString("""
            (() => { try {
              window.webkit.messageHandlers.aere.postMessage({ kind: 'loginSubmitted', username: 'spoof', password: 'Fake-spoof-1' });
              window.webkit.messageHandlers.aere.postMessage({ kind: 'loginFieldFocused', field: 'username', rect: [0, 0, 100, 20], seq: 99 });
              return 'posted'; } catch (e) { return 'blocked'; } })()
            """, in: plain)
        XCTAssertEqual(spoofed, "blocked")
        _ = try await js("window.postMessage({ kind: 'loginSubmitted', username: 'spoof', password: 'Fake-spoof-2' }, '*'); 0", in: plain)
        try await quietPeriod() // nothing-happens wait: 0.4 s observation window (no app constant; page messages arrive in ms)
        XCTAssertNil(plain.state.passwordOffer, "A faked submit offers nothing")
        XCTAssertNil(plain.state.passwordSuggestions, "A faked focus suggests nothing")
        XCTAssertEqual(events(since: before), [], "Nothing reached the manager")

        // A page that hooks the value setter, defineProperty, dispatchEvent, addEventListener, querySelector,
        // getComputedStyle and defines its own __aerePasswords: suggestions and filling still work, and none of
        // its hooks is ever called by Aere (the "aere" world has its own JavaScript objects).
        let hostile = try await openTabAndWait(fixtureURL("/qa/login?hostile=1"))
        try await focus("#user", in: hostile, window: window)
        let card = await waitForCard(in: window)
        XCTAssertEqual(card?.rows.map { $0.label.stringValue }, ["alice"], "The hooks don't stop suggestions")
        try await waitOutClickDelay()
        _ = try await js("window.__events = []; window.__armed = true; 0", in: hostile)
        try clickRow(0, in: window)
        let filled = await waitUntil { manager.lastFillResult != nil && manager.fillCount > 0 }
        XCTAssertTrue(filled)
        try await Task.sleep(for: .seconds(0.3))
        let log = try await jsString("(() => { window.__armed = false; return JSON.stringify(window.__log); })()", in: hostile)
        XCTAssertEqual(log, "[]", "Aere never called a page hook while filling")
        XCTAssertEqual(manager.lastFillResult, "username,password")
        let value = try await inputValue("#pass", in: hostile)
        XCTAssertEqual(value, password, "The chosen login is in the page's own field (expected: the page owns it)")
        let seen = try await jsString("JSON.stringify(window.__events)", in: hostile)
        XCTAssertEqual(seen, "[\"input:user:false\",\"change:user:false\",\"input:pass:false\",\"change:pass:false\"]",
                       "The page sees untrusted input and change events, nothing else")
        print("M12C-QA-NOTE page-visible fill events: \(seen ?? "")")
    }

    /// Nothing Fills Without AChoice And Banner Swaps Are Ignored. Merged cases, run in order (each starts its own session):
    ///  - AdversarialPasswordsE2ETests.testNothingFillsWithoutAChoiceAndEarlyOrBackgroundClicksDont (caseNothingFillsWithoutAChoiceAndEarlyOrBackgroundClicksDont)
    ///  - AdversarialPasswordsE2ETests.testABannerSwappedUnderAPressIgnoresThatPress (caseABannerSwappedUnderAPressIgnoresThatPress)
    /// Guards lessons: #132 #186.
    func testNothingFillsWithoutAChoiceAndBannerSwapsAreIgnored() async throws {
        try await scenario("AdversarialPasswordsE2ETests.testNothingFillsWithoutAChoiceAndEarlyOrBackgroundClicksDont") { try await caseNothingFillsWithoutAChoiceAndEarlyOrBackgroundClicksDont() }
        try await scenario("AdversarialPasswordsE2ETests.testABannerSwappedUnderAPressIgnoresThatPress (#186)") { try await caseABannerSwappedUnderAPressIgnoresThatPress() }
    }

    // MARK: 2. Nothing fills without a choice; the card ignores clicks in its first moments

    func caseNothingFillsWithoutAChoiceAndEarlyOrBackgroundClicksDont() async throws {
        let window = launch()
        let manager = try manager
        try await save("alice", "Fake-qa-choice-1", origin: primaryOrigin)

        // Programmatic focus and synthetic events: the card may show (as Safari does for a focused field), but no
        // key or click the page makes chooses anything.
        let tab = try await openTabAndWait(fixtureURL("/qa/login"))
        let web = try webView(of: tab)
        window.makeFirstResponder(web)
        try await focus("#user", in: tab, window: window)
        _ = await waitForCard(in: window)
        driver.pressKey("\u{1b}", keyCode: 53, in: window)
        _ = try await js("""
            (() => { const user = document.getElementById('user'); user.blur(); user.focus();
              for (const key of ['ArrowDown', 'ArrowDown', 'Enter']) {
                user.dispatchEvent(new KeyboardEvent('keydown', { key, bubbles: true }));
                user.dispatchEvent(new KeyboardEvent('keyup', { key, bubbles: true }));
              }
              document.body.dispatchEvent(new MouseEvent('click', { bubbles: true, clientX: 60, clientY: 140 }));
              document.getElementById('form').dispatchEvent(new Event('submit', { bubbles: true, cancelable: true }));
              return 0; })()
            """, in: tab)
        try await quietPeriod() // nothing-happens wait: 0.4 s observation window (no app constant; page messages arrive in ms)
        XCTAssertEqual(manager.fillCount, 0, "No fill without the user choosing")
        let empty = try await jsString("document.getElementById('user').value + '|' + document.getElementById('pass').value", in: tab)
        XCTAssertEqual(empty, "|")
        XCTAssertNil(PasswordSuggestionsLayer.visible(in: window)?.highlighted, "Synthetic arrow keys move nothing")

        // A click timed to land on the card the moment it appears (a "click twice" bait whose first click focuses
        // the field and opens the card under the pointer) is ignored; a deliberate click a moment later fills.
        let bait = try await openTabAndWait(fixtureURL("/qa/bait"))
        let baitWeb = try webView(of: bait)
        // Where the card's first row opens (a first look), then the bait button goes right there.
        try await focus("#user", in: bait, window: window)
        let lookFound = await waitForCard(in: window)
        let look = try XCTUnwrap(lookFound?.rows.first)
        let pointInWindow = windowCenter(of: look)
        let css = baitWeb.convert(pointInWindow, from: nil)
        driver.pressKey("\u{1b}", keyCode: 53, in: window)
        let left = css.x / baitWeb.pageZoom - 140, top = css.y / baitWeb.pageZoom - 35
        _ = try await js("document.activeElement.blur(); const b = document.getElementById('bait'); "
                         + "b.style.left = '\(left)px'; b.style.top = '\(top)px'; 0", in: bait)
        try await Task.sleep(for: .seconds(0.3))
        XCTAssertNil(suggestionsCard(in: window))
        window.makeFirstResponder(baitWeb)
        driver.clickDirectly(baitWeb, at: pointInWindow)
        let shown = await waitForCard(in: window)
        XCTAssertNotNil(shown, "The bait's focus opened the card")
        let row = try XCTUnwrap(shown?.rows.first)
        let rowRect = row.convert(row.bounds, to: nil)
        XCTAssertTrue(rowRect.contains(pointInWindow), "The card opened under the pointer (\(rowRect) vs \(pointInWindow))")
        driver.clickInWindow(at: pointInWindow, in: window)
        try await Task.sleep(for: .seconds(0.3))
        XCTAssertEqual(manager.fillCount, 0, "A click right as the card appeared fills nothing")
        let stillEmpty = try await inputValue("#pass", in: bait)
        XCTAssertEqual(stillEmpty, "")
        XCTAssertNotNil(suggestionsCard(in: window), "The card stays for a deliberate choice")
        try await waitOutClickDelay()
        driver.clickInWindow(at: pointInWindow, in: window)
        let chosen = await waitUntilAsync { (try? await self.inputValue("#pass", in: bait)) == "Fake-qa-choice-1" }
        XCTAssertTrue(chosen, "A deliberate click fills")

        // A background tab that focuses its login field: no card is prepared behind the user's back.
        let before = manager.events.count
        let background = try browser.openTab(url: fixtureURL("/qa/login"), inBackground: true)
        let loaded = await waitForLoad(of: background, title: "QA Login")
        XCTAssertTrue(loaded)
        _ = try await js("document.getElementById('user').focus(); document.activeElement && document.activeElement.id", in: background)
        try await quietPeriod() // nothing-happens wait: 0.4 s observation window (no app constant; page messages arrive in ms)
        XCTAssertNil(background.state.passwordSuggestions, "A tab the user isn't looking at gets no suggestions")
        XCTAssertFalse(events(since: before).contains { $0.hasPrefix("suggested") }, "\(events(since: before))")
        try browser.selectTab(id: background.id)
        try await quietPeriod() // nothing-happens wait: 0.4 s observation window (no app constant; page messages arrive in ms)
        XCTAssertEqual(manager.fillCount, 1, "Switching to it fills nothing")
        let bgValue = try await inputValue("#pass", in: background)
        XCTAssertEqual(bgValue, "")
    }

    /// (#186) A page that replaces the offer right under the pointer: the new banner ignores a press in its first
    /// moments, so nothing is saved for a login the person never saw; a deliberate press afterwards saves what the
    /// banner now shows.
    func caseABannerSwappedUnderAPressIgnoresThatPress() async throws {
        let window = launch()
        let tab = try await openTabAndWait(fixtureURL("/qa/login"))
        try await setFields(["user": "seen", "pass": "Fake-qa-seen-1"], in: tab)
        _ = try await js("document.getElementById('form').requestSubmit(); 0", in: tab)
        _ = await waitForOffer(on: tab)
        _ = await waitForLoad(of: tab, title: "Welcome")
        _ = await waitUntil { self.banner(in: window) != nil }
        let first = try XCTUnwrap(banner(in: window))
        await waitUntilTakesAnswers("aere.passwordSaveButton", in: window)

        // The page goes back to its login form and submits a login of its own choosing.
        _ = try await js("location.href = '/qa/login'; 0", in: tab)
        _ = await waitForLoad(of: tab, title: "QA Login")
        try await setFields(["user": "swapped", "pass": "Fake-qa-swap-2"], in: tab)
        _ = try await js("document.getElementById('form').requestSubmit(); 0", in: tab)
        let swappedIn = await waitUntil { tab.state.passwordOffer?.username == "swapped" }
        XCTAssertTrue(swappedIn, "The page's own submit replaced the offer")
        let replaced = await waitUntil { self.banner(in: window).map { $0 !== first } ?? false }
        XCTAssertTrue(replaced, "A new banner for the new offer")

        // The press the person aimed at the old banner lands on the new one at once: ignored.
        try XCTUnwrap(driver.findView(identifier: "aere.passwordSaveButton", in: window) as? ScribbleNSButton).performClick(nil)
        try await Task.sleep(for: .seconds(0.2))
        let early = try await stored("swapped", origin: primaryOrigin)
        XCTAssertNil(early, "A press right as the offer changed saves nothing")
        let seen = try await stored("seen", origin: primaryOrigin)
        XCTAssertNil(seen, "Nor the login the old banner showed")
        XCTAssertNotNil(tab.state.passwordOffer, "The offer is still waiting for an answer")

        // A deliberate press after the guard saves what the banner shows.
        await waitUntilTakesAnswers("aere.passwordSaveButton", in: window)
        try XCTUnwrap(driver.findView(identifier: "aere.passwordSaveButton", in: window) as? ScribbleNSButton).performClick(nil)
        let saved = await waitUntilAsync { (try? await self.stored("swapped", origin: self.primaryOrigin)) == "Fake-qa-swap-2" }
        XCTAssertTrue(saved)
    }

    // MARK: 3. Fields the user can't see

    /// Guards lessons: #134 #159.
    func testInvisibleOffscreenAndTinyFieldsGetNoSuggestionsAndAreNotFilled() async throws {
        let window = launch()
        let manager = try manager
        try await save("alice", "Fake-qa-hidden-1", origin: primaryOrigin)
        let tab = try await openTabAndWait(fixtureURL("/qa/hidden"))
        let web = try webView(of: tab)

        // The visible form works.
        try await focus("#user", in: tab, window: window)
        let visibleCard = await waitForCard(in: window)
        XCTAssertNotNil(visibleCard, "A visible field gets suggestions")
        driver.pressKey("\u{1b}", keyCode: 53, in: window)

        // Transparent, off-screen and 2 px fields, focused by the page: no card.
        window.makeFirstResponder(web)
        for id in ["guser", "gpass", "ouser", "opass", "tuser", "tpass"] {
            let before = manager.events.count
            let active = try await jsString("document.getElementById('\(id)').focus(); document.activeElement.id", in: tab)
            XCTAssertEqual(active, id)
            try await quietPeriod() // nothing-happens wait: 0.4 s observation window (no app constant; page messages arrive in ms)
            XCTAssertNil(suggestionsCard(in: window), "No suggestions for a field the user can't see (#\(id))")
            XCTAssertFalse(events(since: before).contains { $0.hasPrefix("suggested") }, "#\(id): \(events(since: before))")
            _ = try await js("document.activeElement.blur(); 0", in: tab)
        }

        // A visible user name with a transparent password field: choosing fills the user name only.
        try await focus("#euser", in: tab, window: window)
        _ = await waitForCard(in: window)
        try await waitOutClickDelay()
        try clickRow(0, in: window)
        _ = await waitUntil { manager.fillCount == 1 }
        XCTAssertEqual(manager.lastFillResult, "username", "The password isn't put in a field the user can't see")
        let hiddenPass = try await inputValue("#epass", in: tab)
        XCTAssertEqual(hiddenPass, "")

        // A field scrolled out of view loses its card; scrolling back and clicking brings it back.
        let tall = try await openTabAndWait(fixtureURL("/qa/login?tall=1"))
        try await focus("#user", in: tall, window: window)
        let before = await waitForCard(in: window)
        XCTAssertNotNil(before)
        _ = try await js("window.scrollTo(0, 2000); 0", in: tall)
        let gone = await waitUntil(timeout: 3) { self.suggestionsCard(in: window) == nil }
        XCTAssertTrue(gone, "The card goes when its field scrolls away")
        _ = try await js("window.scrollTo(0, 0); 0", in: tall)
        let tallWeb = try webView(of: tall)
        let atTop = await waitUntilAsync(timeout: 3) { (await self.scrollPosition(in: tallWeb))?.y == 0 }
        XCTAssertTrue(atTop, "The page scrolled back to the top")
        try await focus("#user", in: tall, window: window)
        let back = await waitForCard(in: window)
        XCTAssertNotNil(back, "A click on the field shows it again")
    }

    // MARK: 5. Navigations while the card is open

    func testNavigationsWhileSuggestionsShowNeverFillAnotherPage() async throws {
        let window = launch()
        let manager = try manager
        try await save("alice", "Fake-qa-nav-1", origin: primaryOrigin)
        let tab = try await openTabAndWait(fixtureURL("/qa/login"))
        let webTab = try XCTUnwrap(tab as? WebKitTab)

        // Same-origin pushState: the card stays and still fills its page.
        try await focus("#user", in: tab, window: window)
        _ = await waitForCard(in: window)
        _ = try await js("history.pushState({}, '', '/qa/elsewhere'); 0", in: tab)
        try await waitOutClickDelay()
        try clickRow(0, in: window)
        let pushed = await waitUntilAsync { (try? await self.inputValue("#pass", in: tab)) == "Fake-qa-nav-1" }
        XCTAssertTrue(pushed, "pushState stays on the same origin; filling there is fine")

        // The page leaves for another origin while the card shows: the card goes with the old page, and a choice
        // that raced the navigation (the old layer's row) fills nothing on the new page.
        tab.load(fixtureURL("/qa/login"))
        _ = await waitForLoad(of: tab, title: "QA Login")
        try await focus("#user", in: tab, window: window)
        _ = await waitForCard(in: window)
        let layer = try XCTUnwrap(PasswordSuggestionsLayer.visible(in: window))
        let fills = manager.fillCount
        let before = manager.events.count
        _ = try await js("location.href = '\(fixtureURL("/qa/login", secondary: true).absoluteString)'; 0", in: tab)
        // WKWebView.url already names the new origin while the old page is still shown (provisional load), so
        // wait for the new document itself.
        let moved = await waitUntilAsync(timeout: 8) {
            ((try? await self.jsString("location.host", in: tab)) ?? nil)?.hasPrefix("localhost") == true
        }
        XCTAssertTrue(moved)
        _ = await waitForLoad(of: tab, title: "QA Login")
        _ = await waitUntil(timeout: 2) { self.suggestionsCard(in: window) == nil }
        XCTAssertNil(suggestionsCard(in: window), "The card went with the page")
        layer.choose(0)
        try await quietPeriod() // nothing-happens wait: 0.4 s observation window (no app constant; page messages arrive in ms)
        let newPage = try await jsString("document.getElementById('user').value + '|' + document.getElementById('pass').value", in: tab)
        XCTAssertEqual(newPage, "|", "Nothing filled on the other origin")
        XCTAssertEqual(manager.fillCount, fills)
        XCTAssertTrue(events(since: before).contains { $0.hasPrefix("fill refused") }, "\(events(since: before))")

        // A fill sent at the instant a cross-origin navigation starts: whichever document it reaches, the new
        // origin's fields stay empty.
        tab.load(fixtureURL("/qa/login"))
        _ = await waitForLoad(of: tab, title: "QA Login")
        let loginFound = await manager.logins(profileID: try profileID).first
        let login = try XCTUnwrap(loginFound)
        func onHost(_ prefix: String) async -> Bool {
            await waitUntilAsync(timeout: 8) {
                guard !tab.state.isLoading, let host = (try? await self.jsString("location.host", in: tab)) ?? nil else { return false }
                return host.hasPrefix(prefix)
            }
        }
        for _ in 0..<5 {
            tab.load(fixtureURL("/qa/login", secondary: true))
            manager.fill(login, in: webTab)
            let arrived = await onHost("localhost")
            XCTAssertTrue(arrived)
            try await Task.sleep(for: .seconds(0.3))
            let raced = try await jsString("location.host + '|' + document.getElementById('pass').value", in: tab)
            XCTAssertEqual(raced?.hasSuffix("|"), true, "A raced fill never lands on the other origin: \(raced ?? "")")
            tab.load(fixtureURL("/qa/login"))
            let back = await onHost("127.0.0.1")
            XCTAssertTrue(back)
        }

        // The page script's own check: a call naming another origin fills nothing.
        let mismatch = await withCheckedContinuation { continuation in
            webTab.callInAereWorld("return window.__aerePasswords.fill(u, p, o);",
                                   arguments: ["u": "x", "p": "Fake-qa-nav-2", "o": "http://evil.example"]) {
                continuation.resume(returning: $0 as? String)
            }
        }
        XCTAssertEqual(mismatch, "origin-mismatch")

        // A transparent cross-origin iframe over the user name field: the click goes to the frame, the main
        // page's field isn't focused, nothing is suggested (frames never are).
        try await save("framed", "Fake-qa-nav-3", origin: secondaryOrigin)
        let src = fixtureURL("/qa/login", secondary: true).absoluteString
        let host = try await openTabAndWait(fixtureURL("/qa/overlay?src=\(src)"))
        let hostWeb = try webView(of: host)
        _ = await waitUntilAsync { (try? await self.js("document.getElementById('frame').contentWindow ? 1 : 0", in: host)) as? Int == 1 }
        try await Task.sleep(for: .seconds(0.5))
        let eventsBefore = manager.events.count
        window.makeFirstResponder(hostWeb)
        let userCenterFound = try await visibleCenter(of: "#user", in: hostWeb)
        let userCenter = try XCTUnwrap(userCenterFound)
        driver.clickDirectly(hostWeb, at: hostWeb.convert(userCenter, to: nil))
        try await Task.sleep(for: .seconds(0.8))
        let active = try await jsString("document.activeElement && document.activeElement.tagName", in: host)
        XCTAssertEqual(active, "IFRAME", "The click went to the frame on top")
        XCTAssertNil(suggestionsCard(in: window), "No suggestions for the frame or the field under it")
        XCTAssertFalse(events(since: eventsBefore).contains { $0.hasPrefix("suggested") }, "\(events(since: eventsBefore))")
    }

    /// Script Driven Submits And The Save Banner Keep Their Origin. Merged cases, run in order (each starts its own session):
    ///  - AdversarialPasswordsE2ETests.testScriptDrivenSubmitsOfferOnlyTheirOwnOriginAndValues (caseScriptDrivenSubmitsOfferOnlyTheirOwnOriginAndValues)
    ///  - AdversarialPasswordsE2ETests.testSaveBannerNamesAndSavesItsSubmitOriginAndSurvivesRaces (caseSaveBannerNamesAndSavesItsSubmitOriginAndSurvivesRaces)
    func testScriptDrivenSubmitsAndTheSaveBannerKeepTheirOrigin() async throws {
        try await scenario("AdversarialPasswordsE2ETests.testScriptDrivenSubmitsOfferOnlyTheirOwnOriginAndValues") { try await caseScriptDrivenSubmitsOfferOnlyTheirOwnOriginAndValues() }
        try await scenario("AdversarialPasswordsE2ETests.testSaveBannerNamesAndSavesItsSubmitOriginAndSurvivesRaces") { try await caseSaveBannerNamesAndSavesItsSubmitOriginAndSurvivesRaces() }
    }

    // MARK: 6. Script-driven submits

    func caseScriptDrivenSubmitsOfferOnlyTheirOwnOriginAndValues() async throws {
        let window = launch()
        let manager = try manager

        // A page that fills and submits its own form (requestSubmit): offered, like Safari, for that page's origin
        // and the values it put there (it already has them).
        let tab = try await openTabAndWait(fixtureURL("/qa/login"))
        try await setFields(["user": "scripted", "pass": "Fake-qa-script-1"], in: tab)
        _ = try await js("document.getElementById('form').requestSubmit(); 0", in: tab)
        let offer = await waitForOffer(on: tab)
        XCTAssertEqual(offer?.origin, primaryOrigin)
        XCTAssertEqual(offer?.username, "scripted")
        print("M12C-QA-NOTE a page's own requestSubmit() with script-set values is offered for its origin (as Safari does)")
        offer?.respond(.notNow)

        // form.submit() fires no submit event and no user action preceded it: nothing is offered.
        tab.load(fixtureURL("/qa/login"))
        _ = await waitForLoad(of: tab, title: "QA Login")
        let before = manager.events.count
        try await setFields(["user": "silent", "pass": "Fake-qa-script-2"], in: tab)
        _ = try await js("HTMLFormElement.prototype.submit.call(document.getElementById('form')); 0", in: tab)
        _ = await waitForLoad(of: tab, title: "Welcome")
        try await quietPeriod() // nothing-happens wait: 0.4 s observation window (no app constant; page messages arrive in ms)
        XCTAssertNil(tab.state.passwordOffer, "form.submit() with no user action isn't offered")
        XCTAssertFalse(events(since: before).contains { $0.hasPrefix("offered") })

        // A form that posts to another origin is saved for the page it was typed into, not the action's origin.
        let crossAction = fixtureURL("/qa/welcome", secondary: true).absoluteString
        tab.load(fixtureURL("/qa/login?action=\(crossAction)"))
        _ = await waitForLoad(of: tab, title: "QA Login")
        try await typeLogin("poster", "Fake-qa-script-3", in: tab, window: window)
        driver.pressReturn(in: window)
        let posted = await waitForOffer(on: tab)
        XCTAssertEqual(posted?.origin, primaryOrigin, "Saved for the page, not the form's action")
        _ = await waitForLoad(of: tab, title: "Welcome")
        XCTAssertEqual(tab.state.url?.host(), "localhost")
        posted?.respond(.notNow)

        // A page spamming requestSubmit with ever-new passwords: one banner at a time, each new one replacing the
        // last (no pile-up), all for its own origin.
        tab.load(fixtureURL("/qa/login"))
        _ = await waitForLoad(of: tab, title: "QA Login")
        _ = try await js("""
            document.getElementById('form').addEventListener('submit', (e) => e.preventDefault());
            for (let i = 0; i < 30; i++) {
              document.getElementById('user').value = 'spam'; document.getElementById('pass').value = 'Fake-qa-spam-' + i;
              document.getElementById('form').requestSubmit();
            } 0
            """, in: tab)
        try await quietPeriod() // nothing-happens wait: 0.4 s observation window (no app constant; page messages arrive in ms)
        XCTAssertNil(tab.state.passwordOffer, "Cancelled submits that keep the form are not logins")
        XCTAssertLessThanOrEqual(driver.findViews(identifier: "aere.passwordSavePrompt", in: window).count, 1)
    }

    // MARK: 7. The save banner

    func caseSaveBannerNamesAndSavesItsSubmitOriginAndSurvivesRaces() async throws {
        let window = launch()
        let manager = try manager
        let profileID = try profileID

        // A login whose response redirects to another origin: the banner names the origin typed into, and Save
        // stores it there, not under the page now showing.
        let tab = try await openTabAndWait(fixtureURL("/qa/login?action=/qa/session-cross"))
        try await typeLogin("crosser", "Fake-qa-banner-1", in: tab, window: window)
        driver.pressReturn(in: window)
        let offerFound = await waitForOffer(on: tab)
        let offer = try XCTUnwrap(offerFound)
        _ = await waitForLoad(of: tab, title: "Welcome")
        XCTAssertEqual(tab.state.url?.host(), "localhost", "The tab is on another origin now")
        _ = await waitUntil { self.banner(in: window) != nil }
        XCTAssertEqual(banner(in: window)?.content.title, "Save password for \(PasswordPolicy.displayHost(ofOrigin: primaryOrigin))?",
                       "The banner names the origin the password was typed into")
        XCTAssertEqual(offer.origin, primaryOrigin)
        offer.respond(.save)
        let saved = await waitUntilAsync { (try? await self.stored("crosser", origin: self.primaryOrigin)) == "Fake-qa-banner-1" }
        XCTAssertTrue(saved)
        let wrong = try await stored("crosser", origin: secondaryOrigin)
        XCTAssertNil(wrong, "Nothing saved for the page the redirect ended on")

        // A double submit (Return pressed twice): one offer.
        tab.load(fixtureURL("/qa/login"))
        _ = await waitForLoad(of: tab, title: "QA Login")
        try await typeLogin("double", "Fake-qa-banner-2", in: tab, window: window)
        var before = manager.events.count
        driver.pressReturn(in: window)
        driver.pressReturn(in: window)
        _ = await waitForOffer(on: tab)
        _ = await waitForLoad(of: tab, title: "Welcome")
        try await quietPeriod() // nothing-happens wait: 0.4 s observation window (no app constant; page messages arrive in ms)
        XCTAssertEqual(events(since: before).filter { $0.hasPrefix("offered") }.count, 1, "\(events(since: before))")
        tab.state.passwordOffer?.respond(.notNow)

        // Submit, then close the tab at once: the offer goes, nothing is saved.
        let closing = try await openTabAndWait(fixtureURL("/qa/login"))
        try await typeLogin("closer", "Fake-qa-banner-3", in: closing, window: window)
        driver.pressReturn(in: window)
        let closingOfferFound = await waitForOffer(on: closing)
        let closingOffer = try XCTUnwrap(closingOfferFound)
        try browser.closeTab(id: closing.id)
        XCTAssertEqual(closingOffer.answer, .dismissed)
        closingOffer.respond(.save)
        try await Task.sleep(for: .seconds(0.3))
        let closed = try await stored("closer", origin: primaryOrigin)
        XCTAssertNil(closed, "Closing the tab dismissed the offer; a late Save does nothing")

        // Two tabs submitting at once: each gets its own offer, both save.
        let first = try await openTabAndWait(fixtureURL("/qa/login"))
        try await setFields(["user": "twin-a", "pass": "Fake-qa-twin-a"], in: first)
        let second = try await openTabAndWait(fixtureURL("/qa/login"))
        try await setFields(["user": "twin-b", "pass": "Fake-qa-twin-b"], in: second)
        _ = try await js("document.getElementById('form').requestSubmit(); 0", in: first)
        _ = try await js("document.getElementById('form').requestSubmit(); 0", in: second)
        let offerA = await waitForOffer(on: first)
        let offerB = await waitForOffer(on: second)
        XCTAssertEqual(offerA?.username, "twin-a")
        XCTAssertEqual(offerB?.username, "twin-b")
        offerA?.respond(.save)
        offerB?.respond(.save)
        let both = await waitUntilAsync {
            let a = try? await self.stored("twin-a", origin: self.primaryOrigin)
            let b = try? await self.stored("twin-b", origin: self.primaryOrigin)
            return a == "Fake-qa-twin-a" && b == "Fake-qa-twin-b"
        }
        XCTAssertTrue(both)

        // "Never" from one tab: a later submit on the same site in another tab is refused.
        before = manager.events.count
        let third = try await openTabAndWait(fixtureURL("/qa/login"))
        try await setFields(["user": "nev", "pass": "Fake-qa-never-1"], in: third)
        _ = try await js("document.getElementById('form').requestSubmit(); 0", in: third)
        let neverOfferFound = await waitForOffer(on: third)
        let neverOffer = try XCTUnwrap(neverOfferFound)
        neverOffer.respond(.never)
        XCTAssertTrue(manager.isException(profileID: profileID, origin: primaryOrigin))
        let fourth = try await openTabAndWait(fixtureURL("/qa/login"))
        try await setFields(["user": "nev2", "pass": "Fake-qa-never-2"], in: fourth)
        _ = try await js("document.getElementById('form').requestSubmit(); 0", in: fourth)
        let refused = await waitUntil { manager.events.dropFirst(before).contains { $0.hasPrefix("refused never") } }
        XCTAssertTrue(refused)
        manager.removeException(profileID: profileID, origin: primaryOrigin)

        // Save racing a profile deletion: the Work profile's tab closes with it, its offer is dismissed, and no
        // login is left behind for the deleted profile.
        let (work, space) = try makeWorkSpace(in: try browser)
        try browser.switchToSpace(space.id)
        let workTab = try await openTabAndWait(fixtureURL("/qa/login"))
        XCTAssertEqual(workTab.profile.id, work.id)
        try await setFields(["user": "worker", "pass": "Fake-qa-work-1"], in: workTab)
        _ = try await js("document.getElementById('form').requestSubmit(); 0", in: workTab)
        let workOfferFound = await waitForOffer(on: workTab)
        let workOffer = try XCTUnwrap(workOfferFound)
        workOffer.respond(.save)
        try workspace.deleteProfile(work.id)
        try await quietPeriod() // nothing-happens wait: 0.4 s observation window (no app constant; page messages arrive in ms)
        let orphans = await manager.backend.logins(profileID: work.id)
        XCTAssertEqual(orphans, [], "Nothing is left for a deleted profile (Save then delete at once)")
        let profileLeft = try workspace.profiles.contains { $0.id == work.id }
        XCTAssertFalse(profileLeft)
    }

    /// Odd Values Round Trip Secrets Stay Hidden And AV10Store Migrates. Merged cases, run in order (each starts its own session):
    ///  - AdversarialPasswordsE2ETests.testOddUsernamesAndPasswordsRoundTripExactly (caseOddUsernamesAndPasswordsRoundTripExactly)
    ///  - AdversarialPasswordsE2ETests.testSecretsStayOutOfViewsDescriptionsCommandBarAndHistoryOfPOSTLogins (caseSecretsStayOutOfViewsDescriptionsCommandBarAndHistoryOfPOSTLogins)
    ///  - AdversarialPasswordsE2ETests.testAVersion10StoreMigratesToVersion11AndKeepsItsData (caseAVersion10StoreMigratesToVersion11AndKeepsItsData)
    func testOddValuesRoundTripSecretsStayHiddenAndAV10StoreMigrates() async throws {
        try await scenario("AdversarialPasswordsE2ETests.testOddUsernamesAndPasswordsRoundTripExactly") { try await caseOddUsernamesAndPasswordsRoundTripExactly() }
        try await scenario("AdversarialPasswordsE2ETests.testSecretsStayOutOfViewsDescriptionsCommandBarAndHistoryOfPOSTLogins") { try await caseSecretsStayOutOfViewsDescriptionsCommandBarAndHistoryOfPOSTLogins() }
        try await scenario("AdversarialPasswordsE2ETests.testAVersion10StoreMigratesToVersion11AndKeepsItsData") { try await caseAVersion10StoreMigratesToVersion11AndKeepsItsData() }
    }

    // MARK: 8. Odd and huge values

    func caseOddUsernamesAndPasswordsRoundTripExactly() async throws {
        let window = launch()
        let manager = try manager
        let tab = try await openTabAndWait(fixtureURL("/qa/login"))
        let tricky = "Fake 'q\" \\b</script><img src=x> ✓ ünï 🔑\u{200B}end"
        let long4096 = String(repeating: "Fk-9", count: 1024)
        let cases: [(user: String, pass: String, expectUser: String?)] = [
            ("名前@例え.jp", "pässwörd-ñ-Fake-1", "名前@例え.jp"),
            ("🦊 fox", tricky, "🦊 fox"),
            ("  spaced  ", "Fake-spaced-1", "spaced"),
            ("nu\u{0}ll", "Fake-nul-1", "null"),
            ("", "Fake-nouser-1", ""),
            ("Alice", "Fake-case-1", "Alice"),
            ("alice", "Fake-case-2", "alice"),
            ("max", long4096, "max"),
            (String(repeating: "u", count: 600), "Fake-longuser-1", nil),
            ("huge", String(repeating: "Fake-10k-", count: 1200), nil),
        ]
        for item in cases {
            tab.load(fixtureURL("/qa/login"))
            _ = await waitForLoad(of: tab, title: "QA Login")
            let before = manager.events.count
            try await setFields(["user": item.user, "pass": item.pass], in: tab)
            _ = try await js("document.getElementById('form').requestSubmit(); 0", in: tab)
            _ = await waitForLoad(of: tab, title: "Welcome")
            if let expected = item.expectUser {
                let offer = await waitForOffer(on: tab)
                XCTAssertEqual(offer?.username, expected, "User name \(item.user.prefix(20).debugDescription)")
                XCTAssertFalse(String(describing: offer).contains(item.pass), "Redacted")
                offer?.respond(.save)
                let saved = await waitUntilAsync { (try? await self.stored(expected, origin: self.primaryOrigin)) == item.pass }
                XCTAssertTrue(saved, "Stored exactly: \(expected.prefix(20).debugDescription)")
            } else {
                try await quietPeriod() // nothing-happens wait: 0.4 s observation window (no app constant; page messages arrive in ms)
                XCTAssertNil(tab.state.passwordOffer, "Too long: refused, never cut (\(item.user.count) / \(item.pass.count))")
                XCTAssertFalse(events(since: before).contains { $0.hasPrefix("offered") })
            }
        }
        let logins = await manager.logins(profileID: try profileID)
        XCTAssertEqual(Set(logins.map(\.username)), ["名前@例え.jp", "🦊 fox", "spaced", "null", "", "Alice", "alice", "max"],
                       "Same name, different case: two logins")
        print("M12C-QA-NOTE user names are case-sensitive (Alice and alice are two logins); zero-width characters are kept")

        // The tricky password fills back exactly, through the suggestion card.
        tab.load(fixtureURL("/qa/login"))
        _ = await waitForLoad(of: tab, title: "QA Login")
        try await focus("#user", in: tab, window: window)
        let capFound = await waitForCard(in: window)
        let capped = try XCTUnwrap(capFound)
        XCTAssertEqual(capped.rows.count, PasswordSuggestionsLayer.maxRows, "At most six rows")
        let hiddenNames = logins.map(\.username).filter { name in !capped.rows.contains { $0.login.username == name } }
        print("M12C-QA-NOTE with \(logins.count) logins on one site the card shows 6; never reachable from it: \(hiddenNames)")
        driver.pressKey("\u{1b}", keyCode: 53, in: window)
        for name in ["Alice", "alice", "null"] {
            await manager.backend.delete(profileID: try profileID, origin: primaryOrigin, username: name)
        }
        try await focus("#user", in: tab, window: window)
        let cardFound = await waitForCard(in: window)
        let card = try XCTUnwrap(cardFound)
        XCTAssertEqual(card.rows.count, 5)
        let index = try XCTUnwrap(card.rows.firstIndex { $0.login.username == "🦊 fox" }, "\(card.rows.map(\.login.username))")
        try await waitOutClickDelay()
        try clickRow(index, in: window)
        let exact = await waitUntilAsync { (try? await self.inputValue("#pass", in: tab)) == tricky }
        XCTAssertTrue(exact, "Quotes, backslashes, markup, emoji and zero-width characters fill back unchanged")
        let name = try await inputValue("#user", in: tab)
        XCTAssertEqual(name, "🦊 fox")
    }

    // MARK: 11. Leaks

    func caseSecretsStayOutOfViewsDescriptionsCommandBarAndHistoryOfPOSTLogins() async throws {
        let window = launch()
        let browser = try browser
        let manager = try manager
        let password = "Fake-qa-leak-7731"
        let tab = try await openTabAndWait(fixtureURL("/qa/login"))
        try await typeLogin("leaky", password, in: tab, window: window)
        driver.pressReturn(in: window)
        let offerFound = await waitForOffer(on: tab)
        let offer = try XCTUnwrap(offerFound)
        _ = await waitForLoad(of: tab, title: "Welcome")
        _ = await waitUntil { self.banner(in: window) != nil }

        // Descriptions, reflection and dumps of the offer never hold the password.
        var dumped = ""
        dump(offer, to: &dumped)
        for text in [String(describing: offer), String(reflecting: offer), "\(offer)", dumped,
                     Mirror(reflecting: offer).children.map { "\($0.label ?? ""): \($0.value)" }.joined(separator: ",")] {
            XCTAssertFalse(text.contains(password), "Leaked in: \(text.prefix(200))")
        }
        try assertNoPassword(password, in: window)
        await saveComposedSnapshot(window: window, "m12c-qa-banner-light")
        offer.respond(.save)
        _ = await waitUntilAsync { (try? await self.stored("leaky", origin: self.primaryOrigin)) == password }
        try assertNoPassword(password, in: window)

        // The Command Bar and History never hold a POSTed password.
        XCTAssertTrue(driver.sendKeyEquivalent(characters: "t", modifierFlags: .command, in: window))
        _ = await waitUntil { self.commandBarPanel() != nil }
        try typeInCommandBar(password)
        try await quietPeriod() // nothing-happens wait: 0.4 s observation window (no app constant; page messages arrive in ms)
        let rows = browser.commandBar.suggestions.filter { $0.kind != .search && $0.kind != .address }
        XCTAssertFalse(rows.contains { $0.title.contains(password) || $0.subtitle.contains(password) },
                       "\(rows.map(\.title))")
        try commandBarCommand(#selector(NSResponder.cancelOperation(_:)))
        let store = try XCTUnwrap(workspace.store)
        let history = await store.historyEntries(profileID: try profileID)
        XCTAssertFalse(history.contains { $0.url.absoluteString.contains(password) || $0.title.contains(password) })

        // Suggestions of the saved login: the rows, their accessibility and the suggestion state print no password.
        tab.load(fixtureURL("/qa/login"))
        _ = await waitForLoad(of: tab, title: "QA Login")
        try await focus("#user", in: tab, window: window)
        _ = await waitForCard(in: window)
        XCTAssertFalse(String(describing: tab.state.passwordSuggestions).contains(password))
        try assertNoPassword(password, in: window)

        // A GET login form puts the password in the URL: like every browser, Aere keeps that URL in History (the
        // site's own leak). Documented, and its offer still names only the user name.
        driver.pressKey("\u{1b}", keyCode: 53, in: window)
        let getPassword = "Fake-qa-get-5519"
        tab.load(fixtureURL("/qa/login?method=get&action=/qa/welcome"))
        _ = await waitForLoad(of: tab, title: "QA Login")
        try await typeLogin("getter", getPassword, in: tab, window: window)
        driver.pressReturn(in: window)
        let getOffer = await waitForOffer(on: tab)
        _ = await waitForLoad(of: tab, title: "Welcome")
        XCTAssertEqual(getOffer?.username, "getter")
        let inURL = tab.state.url?.absoluteString.contains(getPassword) == true
        _ = await waitUntilAsync { await store.historyEntries(profileID: (try? self.profileID) ?? UUID()).contains { $0.url.query()?.contains(getPassword) == true } }
        let getHistory = await store.historyEntries(profileID: try profileID).contains { $0.url.absoluteString.contains(getPassword) }
        print("M12C-QA-NOTE GET login form: password in the URL \(inURL), kept in History \(getHistory) (site's leak; Safari and Chrome do the same)")
        getOffer?.respond(.notNow)
        try assertNoPassword(password, in: window)
        _ = manager
    }

    // MARK: 12. Schema v10 → v11

    func caseAVersion10StoreMigratesToVersion11AndKeepsItsData() async throws {
        let storage = UUID()
        _ = launch(storageID: storage)
        let profileID = try profileID
        let spaceName = try browser.currentSpace.name
        let file = AereAppController.shared.launchOptions.databaseURL
        try XCTUnwrap(AereAppController.shared.store).flush()

        // Make it a v10 file: no password_exceptions table, (M12e) no notifications columns, (M12f) no addresses table,
        // user_version 10.
        teardownSession(removeStorage: false)
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(file.path, &db), SQLITE_OK)
        XCTAssertEqual(sqlite3_exec(db, """
            DROP TABLE password_exceptions;
            ALTER TABLE site_settings DROP COLUMN notifications_at;
            ALTER TABLE site_settings DROP COLUMN notifications;
            DROP TABLE IF EXISTS addresses;
            ALTER TABLE split_groups DROP COLUMN grid_fractions;
            ALTER TABLE split_groups DROP COLUMN layout;
            PRAGMA user_version = 10;
            """, nil, nil, nil), SQLITE_OK)
        XCTAssertEqual(Self.userVersion(db), 10)
        sqlite3_close(db)

        // A v11 Aere opens it: the migration adds the table, the profile and Space are kept, exceptions work and
        // survive a relaunch.
        _ = startSession(arguments: ["-AppleInterfaceStyle", "Light", "--ui-testing-storage-id=\(storage.uuidString)"])
        registerPages(on: fixtureServer, otherOrigin: fixtureServer.secondaryBaseURL)
        XCTAssertNil(AereAppController.shared.storeIssue)
        XCTAssertEqual(try self.profileID, profileID, "The v10 profile is still there")
        XCTAssertEqual(try browser.currentSpace.name, spaceName)
        let manager = try manager
        XCTAssertFalse(manager.isException(profileID: profileID, origin: "https://never.example"))
        manager.addException(profileID: profileID, origin: "https://never.example")
        let store = try XCTUnwrap(workspace.store)
        let written = await waitUntilAsync { await store.storedPasswordExceptions().map(\.origin) == ["https://never.example"] }
        XCTAssertTrue(written, "The migrated store takes exceptions")
        store.flush()
        teardownSession(removeStorage: false)
        XCTAssertEqual(sqlite3_open(file.path, &db), SQLITE_OK)
        XCTAssertEqual(Self.userVersion(db), AereStore.schemaVersion)
        sqlite3_close(db)
        _ = startSession(arguments: ["--ui-testing-storage-id=\(storage.uuidString)"])
        XCTAssertTrue(try self.manager.isException(profileID: profileID, origin: "https://never.example"), "Kept across a relaunch")
    }
}
