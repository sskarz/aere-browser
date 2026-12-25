@testable import Aere_Browser
import AppKit
import Foundation
import SQLite3
import WebKit
import XCTest

@MainActor
extension AddressAutofillE2ETests {
    /// Frames Panes Peek And Little Arc Fill Only Their Own Page. Merged cases, run in order (each starts its own session):
    ///  - AdversarialAddressesE2ETests.testFramesNeverGetSuggestionsOrFills (caseFramesNeverGetSuggestionsOrFills)
    ///  - AdversarialAddressesE2ETests.testSplitPanesPeekAndLittleArcFillOnlyTheirOwnPage (caseSplitPanesPeekAndLittleArcFillOnlyTheirOwnPage)
    func testFramesPanesPeekAndLittleArcFillOnlyTheirOwnPage() async throws {
        try await scenario("AdversarialAddressesE2ETests.testFramesNeverGetSuggestionsOrFills") { try await caseFramesNeverGetSuggestionsOrFills() }
        try await scenario("AdversarialAddressesE2ETests.testSplitPanesPeekAndLittleArcFillOnlyTheirOwnPage") { try await caseSplitPanesPeekAndLittleArcFillOnlyTheirOwnPage() }
    }

    // MARK: 6. Frames

    /// Address forms in a same-origin and a cross-origin frame get no suggestions; a fill in the main page never
    /// reaches either frame.
    func caseFramesNeverGetSuggestionsOrFills() async throws {
        let window = launch()
        let manager = try manager
        try seed()
        let tab = try await openTabAndWait(fixtureURL("/aq/frames"))
        let web = try webView(of: tab)
        _ = await waitUntilAsync {
            (try? await self.js("document.getElementById('same').contentDocument.getElementById('name') ? 1 : 0", in: tab)) as? Int == 1
        }
        try await Task.sleep(for: .seconds(0.8))
        let before = manager.events.count
        for frame in ["same", "cross"] {
            let point = try await js("""
                (() => { const f = document.getElementById('\(frame)').getBoundingClientRect();
                         return [f.left + 16 + 130, f.top + 16 + 14]; })()
                """, in: tab) as? [Double]
            let css = try XCTUnwrap(point)
            window.makeFirstResponder(web)
            driver.clickDirectly(web, at: web.convert(NSPoint(x: css[0] * web.pageZoom, y: css[1] * web.pageZoom), to: nil))
            try await Task.sleep(for: .seconds(0.8))
            let active = try await jsString("document.activeElement && document.activeElement.id", in: tab)
            XCTAssertEqual(active, frame, "The click went into the \(frame) frame")
            XCTAssertNil(qaSuggestionsCard(in: window), "No suggestions in the \(frame) frame")
        }
        XCTAssertFalse(events(since: before).contains { $0.hasPrefix("suggested") }, "\(events(since: before))")

        try await focus("#name", in: tab, window: window)
        _ = await waitForCard(in: window)
        try await waitOutClickDelay()
        try clickQARow(0, in: window)
        let result = try await waitForFill(after: 0)
        XCTAssertEqual(kinds(result), ["name", "line1", "city"])
        for frame in ["same", "cross"] {
            let raw = try await web.callAsyncJavaScript("return await window.frameValues(id);", arguments: ["id": frame],
                                                        in: nil, contentWorld: .page)
            let frameValues = try XCTUnwrap(raw as? [String: String], "\(frame) answered")
            XCTAssertTrue(frameValues.values.allSatisfy(\.isEmpty), "The \(frame) frame is never filled: \(frameValues)")
        }
    }

    // MARK: 7. Split View, Peek, Little Arc

    /// The card belongs to the pane whose page has focus, and the fill reaches that page only: Split View panes,
    /// Peek over a tab, and the Little Arc panel.
    func caseSplitPanesPeekAndLittleArcFillOnlyTheirOwnPage() async throws {
        let window = launch()
        let manager = try manager
        let browser = try browser
        try seed()
        let a = try await openTabAndWait(fixtureURL("/aq/checkout"))
        let b = try await openTabAndWait(fixtureURL("/aq/checkout?autofocus=1"))
        browser.selectTab(id: a.id)
        XCTAssertTrue(browser.addToSplit(b.id))
        let split = try XCTUnwrap(driver.findView(identifier: "aere.splitContainer", in: window) as? SplitContainerView)
        _ = await waitUntil { split.panes.count == 2 }
        let webA = try webView(of: a), webB = try webView(of: b)

        try await focus("#city", in: b, window: window)
        _ = await waitForCard(in: window)
        let layerB = try XCTUnwrap(AddressSuggestionsLayer.visible(in: window))
        let paneB = try XCTUnwrap(split.panes.first { webB.isDescendant(of: $0) })
        XCTAssertTrue(layerB.isDescendant(of: paneB), "The card is in B's pane")
        try await waitOutClickDelay()
        try clickQARow(0, in: window)
        _ = try await waitForFill(after: 0)
        let gotB = try await qaValues(in: b)
        let gotA = try await qaValues(in: a)
        XCTAssertEqual(gotB["city"], "Springfield")
        XCTAssertTrue(gotA.values.allSatisfy(\.isEmpty), "The other pane is left alone: \(gotA)")

        // Focus moves to A: B's card (if any) goes, A's card is in A's pane.
        try await focus("#name", in: b, window: window)
        _ = await waitForCard(in: window)
        try await focus("#zip", in: a, window: window)
        _ = await waitUntil { AddressSuggestionsLayer.visible(in: window).map { $0.webView === webA } == true }
        let layerA = try XCTUnwrap(AddressSuggestionsLayer.visible(in: window))
        XCTAssertTrue(layerA.webView === webA, "Only A's card shows")
        XCTAssertNil(b.state.addressSuggestions, "B lost focus, so its card went")
        try await waitOutClickDelay()
        try clickQARow(0, in: window)
        _ = try await waitForFill(after: 1)
        let zipA = try await inputValue("#zip", in: a)
        XCTAssertEqual(zipA, "94016")

        // Peek: the card is in the Peek card, the fill reaches the peeked page and not the page under it.
        _ = try await js("document.getElementById('line1').value = 'under peek'; 0", in: a)
        browser.showPeek(fixtureURL("/aq/checkout"))
        _ = await waitUntil { browser.peek != nil }
        let peek = try XCTUnwrap(browser.peek)
        _ = await waitForLoad(of: peek.tab, title: "AQ Checkout")
        try await focus("#line1", in: peek.tab, window: window)
        _ = await waitForCard(in: window)
        let peekLayer = try XCTUnwrap(AddressSuggestionsLayer.visible(in: window))
        let overlay = try XCTUnwrap(driver.findView(identifier: "aere.peekOverlay", in: window))
        XCTAssertTrue(peekLayer.isDescendant(of: overlay), "The card is inside Fold")
        try await waitOutClickDelay()
        try clickQARow(0, in: window)
        _ = try await waitForFill(after: 2)
        let peekLine = try await inputValue("#line1", in: peek.tab)
        XCTAssertEqual(peekLine, "12 Example Street")
        let underLine = try await inputValue("#line1", in: a)
        XCTAssertEqual(underLine, "under peek", "The page under Fold is left alone")
        browser.dismissOverlay()

        // Little Arc: its own panel, its own card.
        _ = try await js("document.getElementById('name').value = 'main page'; 0", in: b)
        let little = try XCTUnwrap(AereAppController.shared.openLittleArc(url: fixtureURL("/aq/checkout")))
        let panel = try XCTUnwrap(little.window)
        _ = await waitForLoad(of: little.tab, title: "AQ Checkout")
        try await focus("#name", in: little.tab, window: panel)
        let littleCard = await waitForCard(in: panel)
        print("M12F-QA-NOTE Paper Plane card shown: \(littleCard != nil)")
        if littleCard != nil {
            XCTAssertNil(qaSuggestionsCard(in: window), "Not in the main window")
            try await waitOutClickDelay()
            try clickQARow(0, in: panel)
            _ = try await waitForFill(after: 3)
            let littleName = try await inputValue("#name", in: little.tab)
            XCTAssertEqual(littleName, "Ada Lovelace")
        }
        let mainName = try await inputValue("#name", in: b)
        XCTAssertEqual(mainName, "main page", "The main window's pages are left alone")
        _ = manager
        panel.close()
    }

    // MARK: 8. Navigations, documents, sandboxes

    /// A choice racing a navigation: another origin never gets the fill, and (same origin) a newer document with an
    /// autofocused address field doesn't either. A sandboxed page gets no suggestions and no save offer.
    /// Guards lessons: #174.
    func testChoicesRacingNavigationsNeverFillAnotherDocument() async throws {
        let window = launch()
        let manager = try manager
        let ada = try seed()
        let tab = try await openTabAndWait(fixtureURL("/aq/checkout"))
        let webTab = try XCTUnwrap(tab as? WebKitTab)

        // Cross-origin: a choice made from the old page's card arrives after the page left (the new page has an
        // autofocused address field, so the tab already shows suggestions for it).
        try await focus("#name", in: tab, window: window)
        _ = await waitForCard(in: window)
        let layer = try XCTUnwrap(AddressSuggestionsLayer.visible(in: window))
        let oldCard = layer.suggestions
        tab.load(fixtureURL("/aq/checkout?autofocus=1", secondary: true))
        _ = await waitUntilAsync(timeout: 8) { ((try? await self.jsString("location.host", in: tab)) ?? nil)?.hasPrefix("localhost") == true }
        _ = await waitForLoad(of: tab, title: "AQ Checkout")
        _ = await waitUntil(timeout: 3) { tab.state.addressSuggestions?.origin.contains("localhost") == true }
        let fillsBefore = manager.fillCount
        webTab.chooseAddressSuggestion(ada, from: oldCard)
        try await Task.sleep(for: .seconds(0.5))
        var got = try await qaValues(in: tab)
        XCTAssertTrue(got.values.allSatisfy(\.isEmpty), "Nothing on the other origin: \(got)")
        XCTAssertEqual(manager.fillCount, fillsBefore, "The stale choice never reached the page")
        // When the pane hands the same card to the new page, it counts as a new card (#174).
        if let now = AddressSuggestionsLayer.visible(in: window), now === layer {
            XCTAssertFalse(now.suggestions.isSameFocus(as: oldCard))
            print("M12F-QA-NOTE the pane reused the card for the new page; placed \(Date().timeIntervalSince(now.placedAt)) s ago")
        }

        // Fills sent the instant a cross-origin navigation starts.
        for _ in 0..<4 {
            tab.load(fixtureURL("/aq/checkout"))
            _ = await waitForLoad(of: tab, title: "AQ Checkout")
            try await focus("#name", in: tab, window: window)
            _ = await waitForCard(in: window)
            let suggestions = try XCTUnwrap(tab.state.addressSuggestions)
            tab.load(fixtureURL("/aq/checkout?autofocus=1", secondary: true))
            manager.fill(ada, for: suggestions, in: webTab)
            _ = await waitUntilAsync(timeout: 8) {
                guard !tab.state.isLoading else { return false }
                let host = (try? await self.jsString("location.host", in: tab)) ?? nil
                return host?.hasPrefix("localhost") == true
            }
            try await Task.sleep(for: .seconds(0.3))
            got = try await qaValues(in: tab)
            XCTAssertTrue(got.values.allSatisfy(\.isEmpty), "A raced fill never lands on the other origin: \(got)")
        }

        // Same origin, a newer document with an autofocused address field: a choice made for the old document
        // (its suggestions) fills nothing there.
        tab.load(fixtureURL("/aq/checkout"))
        _ = await waitForLoad(of: tab, title: "AQ Checkout")
        try await focus("#name", in: tab, window: window)
        _ = await waitForCard(in: window)
        let stale = try XCTUnwrap(tab.state.addressSuggestions)
        tab.load(fixtureURL("/aq/checkout?autofocus=1"))
        _ = await waitUntilAsync(timeout: 8) { (try? await self.jsString("location.search", in: tab)) == "?autofocus=1" }
        _ = await waitForLoad(of: tab, title: "AQ Checkout")
        let autofocused = await waitUntilAsync { (try? await self.jsString("document.activeElement.id", in: tab)) == "name" }
        XCTAssertTrue(autofocused)
        let count = manager.fillCount
        manager.fill(ada, for: stale, in: webTab)
        let staleResult = try await waitForFill(after: count)
        got = try await qaValues(in: tab)
        XCTAssertTrue(got.values.allSatisfy(\.isEmpty), "A choice for the old document fills nothing in the new one: \(got)")
        XCTAssertEqual(staleResult, "stale-document")

        // The page script's own checks: another origin, another document, another focus.
        let mismatch = await webTab.evaluateInAereWorld("return window.__aereAddresses.fill({ name: 'X' }, 'http://evil.example', 1, 'x');")
        XCTAssertEqual(mismatch as? String, "origin-mismatch")
        try await focus("#line1", in: tab, window: window)
        _ = await waitForCard(in: window)
        let current = try XCTUnwrap(tab.state.addressSuggestions)
        let otherDocument = await webTab.evaluateInAereWorld("return window.__aereAddresses.fill({ name: 'X' }, o, s, 'not-this-one');",
                                                             arguments: ["o": qaOrigin, "s": current.focusSequence])
        XCTAssertEqual(otherDocument as? String, "stale-document")
        let otherFocus = await webTab.evaluateInAereWorld("return window.__aereAddresses.fill({ name: 'X' }, o, s, d);",
                                                          arguments: ["o": qaOrigin, "s": current.focusSequence - 1, "d": current.documentID])
        XCTAssertEqual(otherFocus as? String, "stale-field")
        let nameNow = try await inputValue("#name", in: tab)
        XCTAssertEqual(nameNow, "")
        driver.pressKey("\u{1b}", keyCode: 53, in: window)

        // A sandboxed page (opaque origin): no suggestions, no offer.
        let before = manager.events.count
        let sandboxed = try await openTabAndWait(fixtureURL("/aq/sandboxed"))
        try await focus("#name", in: sandboxed, window: window)
        try await quietPeriod() // nothing-happens wait: 0.4 s observation window (no app constant; page messages arrive in ms)
        XCTAssertNil(qaSuggestionsCard(in: window), "No suggestions in a sandboxed document")
        _ = try await js("""
            (() => { for (const [id, v] of [['name', 'Sandy Box'], ['line1', '1 Sand Road'], ['city', 'Dune']]) { document.getElementById(id).value = v; }
                     return 0; })()
            """, in: sandboxed)
        try await focus("#city", in: sandboxed, window: window)
        driver.pressReturn(in: window)
        _ = await waitForLoad(of: sandboxed, title: "Thanks")
        try await Task.sleep(for: .seconds(0.5))
        XCTAssertNil(sandboxed.state.addressOffer, "No offer from a sandboxed document")
        XCTAssertFalse(events(since: before).contains { $0.hasPrefix("suggested") || $0.hasPrefix("offered") },
                       "\(events(since: before))")
    }

    /// Save Prompt After Submit Update Opt Out And Spam Rules. Merged cases, run in order (each starts its own session):
    ///  - AddressAutofillSmokeE2ETests.testSavePromptAfterSubmitThenUpdateAndOptOut (caseSavePromptAfterSubmitThenUpdateAndOptOut)
    ///  - AdversarialAddressesE2ETests.testSavePromptRulesSpamSwapsAndOddValues (caseSavePromptRulesSpamSwapsAndOddValues)
    func testSavePromptAfterSubmitUpdateOptOutAndSpamRules() async throws {
        try await scenario("AddressAutofillSmokeE2ETests.testSavePromptAfterSubmitThenUpdateAndOptOut") { try await caseSavePromptAfterSubmitThenUpdateAndOptOut() }
        try await scenario("AdversarialAddressesE2ETests.testSavePromptRulesSpamSwapsAndOddValues") { try await caseSavePromptRulesSpamSwapsAndOddValues() }
    }

    /// After a submit with a new address: Save (banner over the next page) stores it in SQLite; the same address again
    /// asks nothing; a changed phone offers Update; Not Now stores nothing; `autocomplete="off"` opts the form out.
    func caseSavePromptAfterSubmitThenUpdateAndOptOut() async throws {
        let storage = UUID()
        let window = relaunchSession(storageID: storage, arguments: ["-AppleInterfaceStyle", "Light"])
        registerPages()
        let manager = try manager
        let profileID = try profileID
        let store = try XCTUnwrap(try workspace.store)
        let tab = try await openTabAndWait(fixtureURL("/m12f/checkout"))

        func fillByHand(name: String, phone: String) async throws {
            try await type(name, into: "#name", in: tab, window: window)
            driver.pressKey("\u{1b}", keyCode: 53, in: window)
            try await type("7 Test Lane", into: "#line1", in: tab, window: window)
            driver.pressKey("\u{1b}", keyCode: 53, in: window)
            try await type("Testville", into: "#city", in: tab, window: window)
            driver.pressKey("\u{1b}", keyCode: 53, in: window)
            _ = try await js("""
                (() => { document.getElementById('zip').value = '10001'; document.getElementById('state').value = 'AZ';
                         document.getElementById('country').value = 'US'; document.getElementById('tel').value = '\(phone)'; return 0; })()
                """, in: tab)
            try await focus("#zip", in: tab, window: window)
            driver.pressKey("\u{1b}", keyCode: 53, in: window)
        }

        try await fillByHand(name: "Mary Example", phone: "555 0111")
        driver.pressReturn(in: window)
        let offer = await waitForOffer(on: tab)
        let welcomed = await waitForLoad(of: tab, title: "Thanks")
        XCTAssertTrue(welcomed, "The real form POST went through")
        let shown = try XCTUnwrap(offer, "Submitting a new address offers to save it")
        XCTAssertEqual(shown.kind, .save)
        XCTAssertEqual(shown.address.name, "Mary Example")
        XCTAssertEqual(shown.address.street, "7 Test Lane")
        XCTAssertEqual(shown.address.country, "US")
        XCTAssertEqual(shown.address.region, "AZ")
        _ = await waitUntil { self.promptBanner(in: window) != nil }
        let banner = try XCTUnwrap(promptBanner(in: window), "The banner outlived the navigation")
        XCTAssertEqual(banner.content.title, "Save this address?")
        XCTAssertTrue(banner.content.message.hasPrefix("Mary Example — 7 Test Lane, Testville"), banner.content.message)
        XCTAssertEqual(try button("aere.addressSaveButton", in: window).title, "Save")
        XCTAssertNotNil(driver.findView(identifier: "aere.addressNotNowButton", in: window))
        window.layoutIfNeeded()
        XCTAssertEqual(banner.cardFrame.minY, 14, accuracy: 1, "The banner sits at the top of the page")
        try await pressBanner("aere.addressSaveButton", in: window)
        XCTAssertNil(tab.state.addressOffer)
        let saved = manager.addresses(profileID: profileID)
        XCTAssertEqual(saved.map(\.name), ["Mary Example"])
        XCTAssertEqual(saved.first?.postalCode, "10001")
        XCTAssertEqual(saved.first?.phone, "555 0111")
        let stored = await waitUntilAsync { await store.storedAddresses().map(\.name) == ["Mary Example"] }
        XCTAssertTrue(stored, "The address is in SQLite")
        _ = await waitUntil { self.promptBanner(in: window) == nil }
        XCTAssertNil(promptBanner(in: window), "The banner goes once answered")

        // The same address again: nothing to ask.
        var before = manager.events.count
        tab.load(fixtureURL("/m12f/checkout"))
        _ = await waitForLoad(of: tab, title: "Checkout")
        try await fillByHand(name: "Mary Example", phone: "555 0111")
        driver.pressReturn(in: window)
        let known = try await waitForEvent("already saved", after: before)
        XCTAssertTrue(known, "An address that is already saved asks nothing: \(manager.events.suffix(3))")
        _ = await waitForLoad(of: tab, title: "Thanks")
        XCTAssertNil(tab.state.addressOffer)

        // Same name and street, a new phone: Update.
        tab.load(fixtureURL("/m12f/checkout"))
        _ = await waitForLoad(of: tab, title: "Checkout")
        try await fillByHand(name: "Mary Example", phone: "555 0122")
        driver.pressReturn(in: window)
        let update = await waitForOffer(on: tab)
        XCTAssertEqual(update?.kind, .update)
        _ = await waitUntil { self.promptBanner(in: window)?.content.title == "Update this address?" }
        XCTAssertEqual(try button("aere.addressSaveButton", in: window).title, "Update")
        try await pressBanner("aere.addressSaveButton", in: window)
        let updated = manager.addresses(profileID: profileID)
        XCTAssertEqual(updated.count, 1, "Update doesn't add a second address")
        XCTAssertEqual(updated.first?.phone, "555 0122")
        XCTAssertEqual(updated.first?.id, saved.first?.id)

        // Not Now: nothing stored.
        tab.load(fixtureURL("/m12f/checkout"))
        _ = await waitForLoad(of: tab, title: "Checkout")
        try await fillByHand(name: "Someone Else", phone: "555 0133")
        driver.pressReturn(in: window)
        _ = await waitForOffer(on: tab)
        _ = await waitUntil { self.promptBanner(in: window) != nil }
        try await pressBanner("aere.addressNotNowButton", in: window)
        XCTAssertNil(tab.state.addressOffer)
        XCTAssertEqual(manager.addresses(profileID: profileID).count, 1, "Not Now stores nothing")

        // autocomplete="off" on the form: no prompt.
        before = manager.events.count
        tab.load(fixtureURL("/m12f/checkout?off=1"))
        _ = await waitForLoad(of: tab, title: "Checkout")
        try await fillByHand(name: "Opted Out", phone: "555 0144")
        driver.pressReturn(in: window)
        let refused = try await waitForEvent("refused autocomplete-off", after: before)
        XCTAssertTrue(refused, "A form marked autocomplete=off is never offered: \(manager.events.suffix(3))")
        _ = await waitForLoad(of: tab, title: "Thanks")
        XCTAssertNil(tab.state.addressOffer)
        XCTAssertFalse(manager.events.contains { $0.contains("Mary") || $0.contains("Test Lane") }, "No value is ever recorded")

        // Clear Browsing Data doesn't touch addresses; a relaunch finds them (SQLite).
        await (try workspace).clearBrowsingData(profileID: profileID, since: nil, history: true, siteData: true, cache: true)
        XCTAssertEqual(manager.addresses(profileID: profileID).count, 1, "Clearing browsing data keeps addresses")
        _ = relaunchSession(storageID: storage, arguments: ["-AppleInterfaceStyle", "Light"])
        let restored = try self.manager.addresses(profileID: try self.profileID)
        XCTAssertEqual(restored.map(\.name), ["Mary Example"])
        XCTAssertEqual(restored.first?.phone, "555 0122")
    }

    // MARK: 9. Save prompt

    /// Incomplete addresses, every field `autocomplete=off`, huge and odd values, submit spam, an address swapped in
    /// right before a press on Save, one banner at a time, and the right profile.
    func caseSavePromptRulesSpamSwapsAndOddValues() async throws {
        let window = launch()
        let manager = try manager
        let browser = try browser
        let personal = try profileID
        let tab = try await openTabAndWait(fixtureURL("/aq/spam"))
        func submit(_ name: String, _ street: String = "1 Spam Street", _ city: String = "Spamton") async throws {
            let json = try XCTUnwrap(String(data: try JSONSerialization.data(withJSONObject: [name, street, city]), encoding: .utf8))
            _ = try await js("window.submitAs(...\(json)); 0", in: tab)
        }

        // Incomplete (no city or postal code): the page script sends nothing; a 10 000-character name isn't read
        // either; a 300-character one reaches native code, which drops it (never cuts it), so it is incomplete too.
        var before = manager.events.count
        try await submit("Half Address", "2 Half Road", "")
        try await submit(String(repeating: "N", count: 10_000))
        try await submit(String(repeating: "M", count: 300))
        let huge = await waitUntil { self.events(since: before).contains("refused incomplete") }
        XCTAssertTrue(huge, "Too-long names make the address incomplete: \(events(since: before))")
        try await quietPeriod() // nothing-happens wait: 0.4 s observation window (no app constant; page messages arrive in ms)
        XCTAssertNil(tab.state.addressOffer)
        XCTAssertFalse(events(since: before).contains { $0.hasPrefix("offered") }, "\(events(since: before))")

        // Odd values are cleaned: bidi overrides and controls dropped, new lines and tabs collapsed, emoji kept.
        try await submit("🏠 Ada\u{202E}evil\u{2066}\n\tLovelace\u{0007}", "12 Example\u{200F} Street\n\nFlat\u{202D} 3", "Spring\u{0}field")
        _ = await waitUntil(timeout: 8) { tab.state.addressOffer != nil }
        let odd = try XCTUnwrap(tab.state.addressOffer)
        XCTAssertEqual(odd.address.name, "🏠 Adaevil Lovelace")
        XCTAssertFalse(odd.address.parts.values.contains { $0.unicodeScalars.contains { (0x202A...0x202E).contains($0.value)
            || (0x2066...0x2069).contains($0.value) || $0.properties.generalCategory == .control && $0 != "\n" } }, "Cleaned")
        print("M12F-QA-NOTE odd street: \(odd.address.street.debugDescription) city: \(odd.address.city.debugDescription)")

        // Spam: 25 submits in a row. One banner at a time, showing the last address.
        before = manager.events.count
        _ = try await js("for (let i = 0; i < 25; i++) { window.submitAs('Spam Person ' + i); } 0", in: tab)
        let last = await waitUntil(timeout: 8) { tab.state.addressOffer?.address.name == "Spam Person 24" }
        XCTAssertTrue(last, "The last submit wins: \(tab.state.addressOffer?.address.name ?? "nil")")
        _ = await waitUntil { self.banner(in: window)?.content.message.hasPrefix("Spam Person 24") == true }
        XCTAssertEqual(driver.findViews(identifier: "aere.addressSavePrompt", in: window).count, 1, "One banner at a time")
        print("M12F-QA-NOTE offers during spam: \(events(since: before).filter { $0.hasPrefix("offered") }.count)")

        // An address swapped in right before the user's press: the press is ignored; a deliberate one saves what
        // the banner shows.
        try await Task.sleep(for: .seconds(1))
        try await submit("Swapped In", "66 Swap Street", "Swapton")
        _ = await waitUntil { self.banner(in: window)?.content.message.hasPrefix("Swapped In") == true }
        try button("aere.addressSaveButton", in: window).performClick(nil)
        try await Task.sleep(for: .seconds(0.2))
        XCTAssertTrue(manager.addresses(profileID: personal).isEmpty, "A press right as the address changed saves nothing")
        await waitUntilTakesAnswers("aere.addressSaveButton", in: window)
        try button("aere.addressSaveButton", in: window).performClick(nil)
        _ = await waitUntil { !manager.addresses(profileID: personal).isEmpty }
        XCTAssertEqual(manager.addresses(profileID: personal).map(\.name), ["Swapped In"])

        // Every field marked autocomplete=off (the form isn't): opted out.
        before = manager.events.count
        _ = try await js("for (const el of document.querySelectorAll('#form input')) { el.setAttribute('autocomplete', 'off'); } 0", in: tab)
        try await submit("Off Fields", "3 Off Road", "Offton")
        let optOut = await waitUntil { self.events(since: before).contains("refused autocomplete-off") }
        XCTAssertTrue(optOut, "\(events(since: before))")

        // Long values: the banner keeps its buttons inside and fits the pane.
        let window2 = window
        _ = try await js("""
            (() => { const ids = { name: 'name', 'address-line1': 'line1', 'address-level2': 'city', 'postal-code': 'zip' };
                     for (const [token, id] of Object.entries(ids)) { document.getElementById(id).setAttribute('autocomplete', token); } return 0; })()
            """, in: tab)
        try await submit(String(repeating: "W", count: 200), String(repeating: "S", count: 200), String(repeating: "C", count: 200))
        _ = await waitUntil(timeout: 8) { tab.state.addressOffer?.address.name.count == 200 }
        _ = await waitUntil { self.banner(in: window2)?.content.message.hasPrefix("WWW") == true }
        let long = try XCTUnwrap(banner(in: window2))
        window2.layoutIfNeeded()
        long.layoutSubtreeIfNeeded()
        XCTAssertTrue(long.bounds.contains(long.cardFrame), "The banner fits its pane: \(long.cardFrame) in \(long.bounds)")
        for id in ["aere.addressSaveButton", "aere.addressNotNowButton"] {
            XCTAssertTrue(long.cardFrame.contains(try button(id, in: window2).frame.insetBy(dx: 1, dy: 1)), "\(id) inside the banner")
        }
        if let message = driver.findView(identifier: "aere.addressSaveMessage", in: window2) {
            XCTAssertTrue(long.cardFrame.contains(message.frame), "The message stays inside the banner")
            XCTAssertLessThanOrEqual(message.frame.maxY, try button("aere.addressSaveButton", in: window2).frame.minY,
                                     "The message stays above the buttons")
        }
        await saveComposedSnapshot(window: window2, "m12f-qa-long-banner")
        await waitUntilTakesAnswers("aere.addressNotNowButton", in: window2)
        try button("aere.addressNotNowButton", in: window2).performClick(nil)

        // The right profile: a submit in a Work tab saves to Work.
        let (work, space) = try makeWorkSpace(in: browser)
        browser.switchToSpace(space.id)
        let workTab = try await openTabAndWait(fixtureURL("/aq/spam"))
        XCTAssertEqual(workTab.profile.id, work.id)
        _ = try await js("window.submitAs('Work Person', '8 Office Park', 'Deskton'); 0", in: workTab)
        _ = await waitUntil(timeout: 8) { workTab.state.addressOffer != nil }
        XCTAssertEqual(workTab.state.addressOffer?.profileID, work.id)
        _ = await waitUntil { self.banner(in: window)?.content.message.hasPrefix("Work Person") == true }
        await waitUntilTakesAnswers("aere.addressSaveButton", in: window)
        try button("aere.addressSaveButton", in: window).performClick(nil)
        _ = await waitUntil { !manager.addresses(profileID: work.id).isEmpty }
        XCTAssertEqual(manager.addresses(profileID: work.id).map(\.name), ["Work Person"])
        XCTAssertEqual(manager.addresses(profileID: personal).map(\.name), ["Swapped In"], "Personal is unchanged")
    }

    /// Incognito Refuses Profiles Are Separate And Redaction Holds. Merged cases, run in order (each starts its own session):
    ///  - AddressAutofillSmokeE2ETests.testIncognitoRefusesAndTheSettingsSwitchPersists (caseIncognitoRefusesAndTheSettingsSwitchPersists)
    ///  - AdversarialAddressesE2ETests.testProfilesForgetSiteAndRedaction (caseProfilesForgetSiteAndRedaction)
    /// Guards lessons: #166 #168.
    func testIncognitoRefusesProfilesAreSeparateAndRedactionHolds() async throws {
        try await scenario("AddressAutofillSmokeE2ETests.testIncognitoRefusesAndTheSettingsSwitchPersists") { try await caseIncognitoRefusesAndTheSettingsSwitchPersists() }
        try await scenario("AdversarialAddressesE2ETests.testProfilesForgetSiteAndRedaction (#166)") { try await caseProfilesForgetSiteAndRedaction() }
    }

    /// Incognito never suggests, offers or opens the card; the Settings switch turns suggestions and prompts off and
    /// survives a relaunch.
    func caseIncognitoRefusesAndTheSettingsSwitchPersists() async throws {
        let storage = UUID()
        var window = relaunchSession(storageID: storage, arguments: ["-AppleInterfaceStyle", "Light"])
        registerPages()
        var manager = try manager
        try seedAddresses()

        let incognito = AereAppController.shared.openIncognitoWindow()
        let incognitoWindow = try XCTUnwrap(incognito.window)
        let tab = incognito.openTab(url: fixtureURL("/m12f/checkout"))
        let loaded = await waitForLoad(of: tab, title: "Checkout")
        XCTAssertTrue(loaded)
        XCTAssertTrue(tab.profile.isIncognito)
        var before = manager.events.count
        try await focus("#name", in: tab, window: incognitoWindow)
        try await quietPeriod() // nothing-happens wait: 0.4 s observation window (no app constant; page messages arrive in ms)
        XCTAssertNil(suggestionsCard(in: incognitoWindow), "Incognito never fills")
        _ = try await js("""
            (() => { for (const [id, v] of [['name', 'Private Person'], ['line1', '9 Hidden Road'], ['city', 'Nowhere'], ['zip', '00001']]) {
                       document.getElementById(id).value = v; } return 0; })()
            """, in: tab)
        try await focus("#zip", in: tab, window: incognitoWindow)
        driver.pressReturn(in: incognitoWindow)
        let refused = try await waitForEvent("refused incognito", after: before)
        XCTAssertTrue(refused, "Incognito never offers to save: \(manager.events.suffix(3))")
        _ = await waitForLoad(of: tab, title: "Thanks")
        XCTAssertNil(tab.state.addressOffer)
        incognito.showAddresses()
        incognito.run(.addresses)
        XCTAssertEqual(incognito.refusedAddressRequests, 2)
        XCTAssertNil(driver.findView(identifier: "aere.addressesCard", in: incognitoWindow))
        XCTAssertFalse(incognito.availableCommands.contains(.addresses))
        XCTAssertFalse(manager.events.dropFirst(before).contains { $0.hasPrefix("suggested") || $0.hasPrefix("offered") })
        incognitoWindow.close()

        // The Settings switch: on by default, a real press turns it off.
        var (settingsWindow, pane) = openSettings()
        _ = pane
        let toggle = try self.toggle("aere.settings.addressesToggle", in: settingsWindow)
        XCTAssertTrue(toggle.isOn)
        XCTAssertTrue(AereSettings.shared.offersAddresses)
        XCTAssertTrue(pane.bounds.contains(toggle.frame), "The switch fits the pane")
        XCTAssertTrue(driver.pressElement(identifier: "aere.settings.addressesToggle", in: settingsWindow))
        XCTAssertFalse(AereSettings.shared.offersAddresses)

        let normal = try await openTabAndWait(fixtureURL("/m12f/checkout"))
        before = manager.events.count
        try await focus("#name", in: normal, window: window)
        try await quietPeriod() // nothing-happens wait: 0.4 s observation window (no app constant; page messages arrive in ms)
        XCTAssertNil(suggestionsCard(in: window), "Switched off: no suggestions")
        _ = try await js("""
            (() => { for (const [id, v] of [['name', 'Switch Off'], ['line1', '3 Quiet Street'], ['city', 'Mute'], ['zip', '00002']]) {
                       document.getElementById(id).value = v; } return 0; })()
            """, in: normal)
        try await focus("#zip", in: normal, window: window)
        driver.pressReturn(in: window)
        let off = try await waitForEvent("refused off", after: before)
        XCTAssertTrue(off, "Switched off: no save prompt")
        XCTAssertNil(normal.state.addressOffer)

        // It persists; switching it back on works after the relaunch.
        window = relaunchSession(storageID: storage, arguments: ["-AppleInterfaceStyle", "Light"])
        registerPages()
        manager = try self.manager
        XCTAssertFalse(AereSettings.shared.offersAddresses, "The switch survives a relaunch")
        settingsWindow.orderOut(nil)
        (settingsWindow, _) = openSettings()
        defer { settingsWindow.orderOut(nil) }
        XCTAssertFalse(try self.toggle("aere.settings.addressesToggle", in: settingsWindow).isOn, "The pane shows it off")
        XCTAssertTrue(driver.pressElement(identifier: "aere.settings.addressesToggle", in: settingsWindow))
        XCTAssertTrue(AereSettings.shared.offersAddresses)
        let again = try await openTabAndWait(fixtureURL("/m12f/checkout"))
        try await focus("#name", in: again, window: window)
        let back = await waitForSuggestions(in: window)
        XCTAssertNotNil(back, "Switched on again: suggestions are back")
        XCTAssertEqual(manager.addresses(profileID: try profileID).count, 2, "The addresses survived both relaunches")
    }

    // MARK: 10. Storage, profiles, redaction

    /// Another profile's tab can't be filled with this profile's address; Forget This Site and Clear Browsing Data
    /// keep addresses; descriptions, dumps, events and unrelated views never show a value.
    func caseProfilesForgetSiteAndRedaction() async throws {
        let window = launch(storage: UUID())
        let manager = try manager
        let browser = try browser
        let personal = try profileID
        let ada = try seed()
        let tab = try await openTabAndWait(fixtureURL("/aq/checkout"))
        let webTab = try XCTUnwrap(tab as? WebKitTab)

        // The suggestions and the tab state print no values.
        try await focus("#name", in: tab, window: window)
        _ = await waitForCard(in: window)
        let suggestions = try XCTUnwrap(tab.state.addressSuggestions)
        var dumped = ""
        dump(suggestions, to: &dumped)
        dump(tab.state, to: &dumped)
        dumped += String(describing: suggestions) + String(reflecting: suggestions) + "\(ada)" + String(reflecting: ada)
        for secret in ["Lovelace", "Example Street", "94016", "555 0100", "ada@example"] {
            XCTAssertFalse(dumped.contains(secret), "\(secret) never printed")
        }
        // Views other than the card show no value.
        let outside = exposedText(in: window, except: ["aere.addressSuggestion"]).joined(separator: "|")
        XCTAssertFalse(outside.contains("Lovelace") || outside.contains("Example Street"), "Only the card shows the address")
        driver.pressKey("\u{1b}", keyCode: 53, in: window)
        // The pane removes the (hidden) layer on its next observation turn (#166).
        _ = await waitUntil { self.driver.findView(identifier: "aere.addressSuggestionsLayer", in: window) == nil }
        let afterward = exposedText(in: window).joined(separator: "|")
        XCTAssertFalse(afterward.contains("Lovelace"), "Nothing left behind after the card goes")

        // Another profile: no suggestions, and a fill of this profile's address into its tab is refused.
        let (work, space) = try makeWorkSpace(in: browser)
        browser.switchToSpace(space.id)
        let workTab = try await openTabAndWait(fixtureURL("/aq/checkout"))
        XCTAssertEqual(workTab.profile.id, work.id)
        try await focus("#name", in: workTab, window: window)
        try await quietPeriod() // nothing-happens wait: 0.4 s observation window (no app constant; page messages arrive in ms)
        XCTAssertNil(qaSuggestionsCard(in: window), "Work sees none of Personal's addresses")
        let fake = AddressSuggestions(origin: qaOrigin, field: .name, addresses: [ada], fieldRect: .zero, focusSequence: 1)
        let before = manager.events.count
        manager.fill(ada, for: fake, in: try XCTUnwrap(workTab as? WebKitTab))
        XCTAssertTrue(events(since: before).contains("fill refused"), "\(events(since: before))")
        let workValues = try await qaValues(in: workTab)
        XCTAssertTrue(workValues.values.allSatisfy(\.isEmpty))

        // Forget This Site and Clear Browsing Data keep addresses.
        await (try workspace).forgetSite(host: "127.0.0.1", profileID: personal)
        await (try workspace).clearBrowsingData(profileID: personal, since: nil, history: true, siteData: true, cache: true)
        XCTAssertEqual(manager.addresses(profileID: personal).map(\.id), [ada.id])
        XCTAssertFalse(manager.events.contains { $0.contains("Lovelace") || $0.contains("Example") }, "Events hold no values")
        _ = webTab
    }

    /// Addresses Card And Banner Layout In Light And Dark. Merged cases, run in order (each starts its own session):
    ///  - AddressAutofillSmokeE2ETests.testAddressesCardAddsEditsDeletesAndProfilesKeepTheirOwn (caseAddressesCardAddsEditsDeletesAndProfilesKeepTheirOwn)
    ///  - AddressAutofillSmokeE2ETests.testSuggestionsBannerAndCardInLightAndDark (caseSuggestionsBannerAndCardInLightAndDark)
    ///  - AdversarialAddressesE2ETests.testAddressesCardWithHostileInputInLightAndDark (caseAddressesCardWithHostileInputInLightAndDark)
    /// Guards lessons: #166.
    func testAddressesCardAndBannerLayoutInLightAndDark() async throws {
        try await scenario("AddressAutofillSmokeE2ETests.testAddressesCardAddsEditsDeletesAndProfilesKeepTheirOwn") { try await caseAddressesCardAddsEditsDeletesAndProfilesKeepTheirOwn() }
        try await scenario("AddressAutofillSmokeE2ETests.testSuggestionsBannerAndCardInLightAndDark (#166)") { try await caseSuggestionsBannerAndCardInLightAndDark() }
        try await scenario("AdversarialAddressesE2ETests.testAddressesCardWithHostileInputInLightAndDark") { try await caseAddressesCardWithHostileInputInLightAndDark() }
    }

    /// The Addresses card from the Tools command and the Command Bar: add, edit (Esc goes back to the list), delete
    /// (two presses); SQLite follows; profiles keep their own addresses and a deleted profile's go.
    func caseAddressesCardAddsEditsDeletesAndProfilesKeepTheirOwn() async throws {
        let storage = UUID()
        let window = relaunchSession(storageID: storage, arguments: ["-AppleInterfaceStyle", "Light"])
        registerPages()
        let manager = try manager
        let browser = try browser
        let personal = try profileID
        let store = try XCTUnwrap(try workspace.store)

        try runCommand("addresses", in: browser)
        let opened = await addressesCard(in: window)
        let card = try XCTUnwrap(opened, "\"addresses\" in the Command Bar opens the card")
        XCTAssertTrue(card.rows.isEmpty)
        XCTAssertEqual((driver.findView(identifier: "aere.addressesEmptyLabel", in: window) as? NSTextField)?.isHidden, false)

        // Add.
        XCTAssertTrue(driver.pressElement(identifier: "aere.addressAddButton", in: window))
        XCTAssertTrue(card.isEditing)
        XCTAssertEqual(card.editorTitle.stringValue, "New address")
        for (field, text) in [("name", "Edith Example"), ("line1", "5 Card Road"), ("line2", "Unit 2"), ("city", "Paperton"),
                              ("region", "Ontario"), ("postalCode", "K1A 0B1"), ("country", "Canada"), ("phone", "555 0177"),
                              ("email", "edith@example.com")] {
            driver.typeText(text, into: try textField("aere.addressField.\(field)", in: window))
        }
        XCTAssertTrue(driver.pressElement(identifier: "aere.addressEditorSave", in: window))
        XCTAssertFalse(card.isEditing)
        XCTAssertEqual(card.rows.map { $0.titleLabel.stringValue }, ["Edith Example"])
        XCTAssertEqual(card.rows.first?.detailLabel.stringValue.hasPrefix("5 Card Road, Paperton, "), true)
        let edith = try XCTUnwrap(manager.addresses(profileID: personal).first)
        XCTAssertEqual(edith.country, "CA", "Saved as the country code")
        XCTAssertEqual(edith.street, "5 Card Road\nUnit 2")
        XCTAssertTrue(card.statusLabel.stringValue.hasPrefix("Saved"))
        let inStore = await waitUntilAsync { await store.storedAddresses().map(\.name) == ["Edith Example"] }
        XCTAssertTrue(inStore)

        // A bad e-mail is refused; an empty address too.
        XCTAssertTrue(driver.pressElement(identifier: "aere.addressAddButton", in: window))
        driver.typeText("not an email", into: try textField("aere.addressField.email", in: window))
        XCTAssertTrue(driver.pressElement(identifier: "aere.addressEditorSave", in: window))
        XCTAssertTrue(card.isEditing, "A bad e-mail keeps the editor open")
        XCTAssertEqual(card.statusLabel.stringValue, "That email address doesn't look right.")
        driver.typeText("", into: try textField("aere.addressField.email", in: window))
        XCTAssertTrue(driver.pressElement(identifier: "aere.addressEditorSave", in: window))
        XCTAssertEqual(card.statusLabel.stringValue, "Fill in at least one field.")
        // Esc (a real key) goes back to the list; a second Esc would close the card.
        window.makeFirstResponder(try textField("aere.addressField.name", in: window))
        driver.pressKey("\u{1b}", keyCode: 53, in: window)
        XCTAssertFalse(card.isEditing, "Esc leaves the editor")
        XCTAssertNotNil(driver.findView(identifier: "aere.addressesCard", in: window), "and keeps the card")
        // Cancel does the same, and nothing is added.
        XCTAssertTrue(driver.pressElement(identifier: "aere.addressAddButton", in: window))
        driver.typeText("Never Saved", into: try textField("aere.addressField.name", in: window))
        XCTAssertTrue(driver.pressElement(identifier: "aere.addressEditorCancel", in: window))
        XCTAssertFalse(card.isEditing, "Cancel leaves the editor")
        XCTAssertEqual(manager.addresses(profileID: personal).count, 1, "Cancel saves nothing")
        XCTAssertNotNil(driver.findView(identifier: "aere.addressesList", in: window))
        XCTAssertEqual(manager.addresses(profileID: personal).count, 1)

        // Edit: the editor shows the saved values; Return in a field saves.
        XCTAssertTrue(driver.pressElement(identifier: "aere.addressEdit.0", in: window))
        XCTAssertEqual(card.editorTitle.stringValue, "Edit address")
        XCTAssertEqual(card.field(.line2).stringValue, "Unit 2")
        XCTAssertEqual(card.field(.country).stringValue, AddressRegions.displayName(forCountry: "CA"))
        let cityField = try textField("aere.addressField.city", in: window)
        driver.typeText("Inkford", into: cityField)
        XCTAssertTrue(driver.performTextCommand(#selector(NSResponder.insertNewline(_:)), in: cityField))
        XCTAssertFalse(card.isEditing)
        let edited = try XCTUnwrap(manager.addresses(profileID: personal).first)
        XCTAssertEqual(edited.city, "Inkford")
        XCTAssertEqual(edited.id, edith.id, "Editing keeps the address")
        let editedInStore = await waitUntilAsync { await store.storedAddresses().first?.city == "Inkford" }
        XCTAssertTrue(editedInStore)

        // (2026-12-16) Delete: at once, with Undo. Two stack, and each Undo brings back its own address, as it was.
        ItemUndo.seconds = 60  // (a slow machine must not run out of Undo here)
        addTeardownBlock { MainActor.assumeIsolated { ItemUndo.seconds = ItemUndo.standardSeconds } }
        let other = try XCTUnwrap(manager.save(SavedAddress(profileID: personal, name: "Otto Inkwell", street: "2 Blot Lane", city: "Deskton")))
        browser.showAddresses()
        let found = await addressesCard(in: window)
        let listed = try XCTUnwrap(found)
        let before = await store.storedAddresses()
        let order = manager.addresses(profileID: personal).map(\.id)
        XCTAssertEqual(order, [other.id, edith.id])
        for _ in 0..<2 { XCTAssertTrue(driver.pressElement(identifier: "aere.addressDelete.0", in: window)) }
        XCTAssertEqual(manager.addresses(profileID: personal), [])
        XCTAssertNotNil(driver.findView(identifier: "aere.addressesCard", in: window), "The card stays open")
        let gone = await waitUntilAsync { await store.storedAddresses().isEmpty }
        XCTAssertTrue(gone)
        let toasts = browser.undoToasts
        XCTAssertEqual(toasts.map(\.message), ["Deleted the address “Otto Inkwell”", "Deleted the address “\(edited.title)”"])
        XCTAssertFalse(toasts[0].frame.intersects(toasts[1].frame), "They stack")
        toasts[0].onUndo?()
        XCTAssertEqual(manager.addresses(profileID: personal).map(\.id), [other.id], "The first toast's own address, not the other")
        XCTAssertEqual(browser.undoToasts.count, 1)
        // (A real click on the toast doesn't reach the card's backdrop.)
        let undo = try XCTUnwrap(driver.findView(identifier: "aere.undoToast.undo", in: window))
        driver.clickInWindow(at: undo.convert(NSPoint(x: undo.bounds.midX, y: undo.bounds.midY), to: nil), in: window)
        XCTAssertNotNil(driver.findView(identifier: "aere.addressesCard", in: window), "Undo leaves the card open")
        XCTAssertEqual(manager.addresses(profileID: personal).map(\.id), order, "Back in the same order")
        XCTAssertEqual(listed.rows.count, 2, "The open card lists them again")
        let back = await waitUntilAsync { await store.storedAddresses() == before }
        XCTAssertTrue(back, "The same records are in the store")

        // Never more than three toasts: the oldest makes room. A card opened over them leaves them pressable.
        var undone: [String] = []
        for name in ["one", "two", "three", "four"] { browser.showUndoToast(name) { undone.append(name); return true } }
        XCTAssertEqual(browser.undoToasts.map(\.message), ["two", "three", "four"])
        browser.showAddresses()
        let overCard = try XCTUnwrap(browser.rootView.overlay)
        let last = try XCTUnwrap(browser.undoToasts.last)
        XCTAssertEqual(browser.undoToasts.map(\.message), ["two", "three", "four"])
        XCTAssertTrue(browser.undoToasts.allSatisfy(\.isFadeScheduled), "They still go when their time is up")
        window.layoutIfNeeded()
        let spot = last.convert(NSPoint(x: last.bounds.maxX - 50, y: last.bounds.midY), to: nil)
        driver.clickInWindow(at: spot, in: window)
        XCTAssertEqual(undone, ["four"], "Its Undo is above the card")
        XCTAssertTrue(browser.rootView.overlay === overCard, "Undo leaves the card open")
        browser.undoToasts.forEach { $0.removeFromSuperview() }

        // The same from the row's right-click menu; nothing is undone, so both stay gone.
        let shown = try XCTUnwrap(overCard.card as? AddressesCard)
        let menu = try XCTUnwrap(shown.rows[0].itemMenu?().build())
        XCTAssertEqual(ItemMenuRule.problems(in: menu, needs: [.own, .delete]), [])
        for _ in 0..<2 {
            let item = try XCTUnwrap(shown.rows[0].itemMenu?().build()?.item(withIdentifier: "aere.menu.address.delete"))
            _ = NSApp.sendAction(try XCTUnwrap(item.action), to: item.target, from: item)
        }
        let deleted = await waitUntilAsync { await store.storedAddresses().isEmpty }
        XCTAssertTrue(deleted)
        driver.pressKey("\u{1b}", keyCode: 53, in: window)
        XCTAssertNil(driver.findView(identifier: "aere.addressesCard", in: window), "Esc closes the card")

        // Profiles: Work sees none of Personal's addresses; deleting Work deletes its own.
        try seedAddresses()
        let (work, space) = try makeWorkSpace(in: browser)
        browser.switchToSpace(space.id)
        browser.run(.addresses)
        let workCard = await addressesCard(in: window)
        XCTAssertEqual(workCard?.rows.count, 0, "Another profile's addresses never show")
        let tab = try await openTabAndWait(fixtureURL("/m12f/checkout"))
        XCTAssertEqual(tab.profile.id, work.id)
        browser.dismissOverlay()
        try await focus("#name", in: tab, window: window)
        try await quietPeriod() // nothing-happens wait: 0.4 s observation window (no app constant; page messages arrive in ms)
        XCTAssertNil(suggestionsCard(in: window), "Another profile's addresses are never suggested")
        manager.save(SavedAddress(profileID: work.id, name: "Work Person", street: "8 Office Park", city: "Deskton"))
        try (try workspace).deleteProfile(work.id)
        XCTAssertEqual(manager.addresses(profileID: work.id), [])
        let onlyPersonal = await waitUntilAsync { Set(await store.storedAddresses().map(\.profileID)) == [personal] }
        XCTAssertTrue(onlyPersonal, "The deleted profile's rows went with it")
        XCTAssertEqual(manager.addresses(profileID: personal).count, 2, "The other profile keeps its addresses")
    }

    /// Snapshots of the suggestions card, the save banner and the Addresses card (list and editor) in Light and Dark,
    /// with layout checks.
    func caseSuggestionsBannerAndCardInLightAndDark() async throws {
        for style in ["Light", "Dark"] {
            let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", style])
            registerPages()
            let browser = try browser
            let manager = try manager
            let dark = style == "Dark"
            try seedAddresses()
            manager.save(SavedAddress(profileID: try profileID, organization: "A Company With A Rather Long Registered Name Ltd",
                                      street: "Unit 400, The Very Long Industrial Estate Access Road", city: "Longtown",
                                      country: "GB"))
            let tab = try await openTabAndWait(fixtureURL("/m12f/checkout"))

            try await focus("#line1", in: tab, window: window)
            let found = await waitForSuggestions(in: window)
            let suggestions = try XCTUnwrap(found)
            window.layoutIfNeeded()
            suggestions.layoutSubtreeIfNeeded()
            XCTAssertEqual(AereTheme.Swatch.isDark(suggestions.effectiveAppearance), dark)
            XCTAssertEqual(suggestions.rows.count, 3)
            for row in suggestions.rows {
                XCTAssertLessThanOrEqual(row.label.frame.maxX, row.bounds.maxX, "Row labels stay inside the card")
                XCTAssertLessThanOrEqual(row.detailLabel.frame.maxY, row.bounds.maxY)
            }
            await saveComposedSnapshot(window: window, "m12f-suggestions-\(style.lowercased())")
            driver.pressKey("\u{1b}", keyCode: 53, in: window)

            _ = try await js("""
                (() => { for (const [id, v] of [['name', 'Snap Shot'], ['line1', '42 Picture Lane'], ['city', 'Framington'], ['zip', '12345']]) {
                           document.getElementById(id).value = v; } return 0; })()
                """, in: tab)
            try await focus("#zip", in: tab, window: window)
            driver.pressKey("\u{1b}", keyCode: 53, in: window)
            driver.pressReturn(in: window)
            _ = await waitForOffer(on: tab)
            _ = await waitForLoad(of: tab, title: "Thanks")
            _ = await waitUntil { self.promptBanner(in: window) != nil }
            let banner = try XCTUnwrap(promptBanner(in: window))
            XCTAssertEqual(AereTheme.Swatch.isDark(banner.effectiveAppearance), dark)
            window.layoutIfNeeded()
            for id in ["aere.addressSaveButton", "aere.addressNotNowButton"] {
                XCTAssertTrue(banner.cardFrame.contains(try button(id, in: window).frame.insetBy(dx: 1, dy: 1)), "\(id) inside the banner")
            }
            await saveComposedSnapshot(window: window, "m12f-save-prompt-\(style.lowercased())")
            try await pressBanner("aere.addressNotNowButton", in: window)
            // The pane drops the banner on its next observation turn (#166); don't snapshot the card over it.
            _ = await waitUntil { self.promptBanner(in: window) == nil }
            XCTAssertNil(promptBanner(in: window), "Not Now takes the banner away")

            browser.showAddresses()
            let cardFound = await addressesCard(in: window)
            let card = try XCTUnwrap(cardFound)
            XCTAssertEqual(AereTheme.Swatch.isDark(card.effectiveAppearance), dark)
            window.layoutIfNeeded()
            card.layoutSubtreeIfNeeded()
            XCTAssertEqual(card.rows.count, 3)
            for row in card.rows {
                XCTAssertLessThanOrEqual(row.titleLabel.frame.maxX, row.editButton.frame.minX, "Text stops before the buttons")
            }
            XCTAssertTrue(card.frame.maxY <= window.contentView!.bounds.maxY, "The card fits the window")
            saveSnapshot(window: window, "m12f-addresses-card-\(style.lowercased())")
            XCTAssertTrue(driver.pressElement(identifier: "aere.addressEdit.0", in: window))
            window.layoutIfNeeded()
            card.layoutSubtreeIfNeeded()
            XCTAssertTrue(card.frame.maxY <= window.contentView!.bounds.maxY, "The editor fits the window")
            for field in AddressesCard.EditorField.allCases {
                let box = try XCTUnwrap(driver.findView(identifier: "aere.addressField.\(field.rawValue)", in: window))
                let frame = box.convert(box.bounds, to: card)
                XCTAssertTrue(card.faceRect.contains(frame), "\(field) inside the card")
            }
            XCTAssertFalse(card.saveButton.frame.intersects(card.cancelButton.frame))
            XCTAssertLessThanOrEqual(card.faceRect.maxY - card.saveButton.frame.maxY, 40, "No empty strip under the buttons")
            saveSnapshot(window: window, "m12f-address-editor-\(style.lowercased())")
            browser.dismissOverlay()
        }
    }

    // MARK: 11. The Addresses card

    /// Real typing in the editor, hostile values (long, bidi, controls), whitespace only, an outside click while
    /// editing, and long values in the list and the suggestion card in Light and Dark.
    func caseAddressesCardWithHostileInputInLightAndDark() async throws {
        for style in ["Light", "Dark"] {
            let window = launch(style)
            let manager = try manager
            let browser = try browser
            let profileID = try profileID
            browser.showAddresses()
            _ = await waitUntil { (self.driver.findView(identifier: "aere.addressesCard", in: window) as? AddressesCard)?.isLoaded == true }
            let card = try XCTUnwrap(driver.findView(identifier: "aere.addressesCard", in: window) as? AddressesCard)

            if style == "Light" {
                // Real keys into the name field.
                XCTAssertTrue(driver.pressElement(identifier: "aere.addressAddButton", in: window))
                let name = try textField("aere.addressField.name", in: window)
                window.makeFirstResponder(name)
                driver.typeKeys("Typed Person", in: window)
                XCTAssertEqual(name.stringValue, "Typed Person", "Typed by real keys")
                driver.typeText("1 Key Street", into: try textField("aere.addressField.line1", in: window))
                driver.typeText("Keyton", into: try textField("aere.addressField.city", in: window))
                XCTAssertTrue(driver.pressElement(identifier: "aere.addressEditorSave", in: window))
                XCTAssertFalse(card.isEditing)
                XCTAssertEqual(manager.addresses(profileID: profileID).first?.name, "Typed Person")

                // Whitespace only.
                XCTAssertTrue(driver.pressElement(identifier: "aere.addressAddButton", in: window))
                driver.typeText("   \t ", into: try textField("aere.addressField.name", in: window))
                XCTAssertTrue(driver.pressElement(identifier: "aere.addressEditorSave", in: window))
                XCTAssertEqual(card.statusLabel.stringValue, "Fill in at least one field.")

                // Long values with bidi overrides and controls: saved cleaned and bounded.
                let longName = String(repeating: "Long ", count: 50) + "\u{202E}Reversed\u{0007}"
                driver.typeText(longName, into: try textField("aere.addressField.name", in: window))
                driver.typeText(String(repeating: "Street\u{2066} ", count: 40), into: try textField("aere.addressField.line1", in: window))
                driver.typeText("x@" + String(repeating: "e", count: 300) + ".example", into: try textField("aere.addressField.email", in: window))
                XCTAssertTrue(driver.pressElement(identifier: "aere.addressEditorSave", in: window))
                let saved = manager.addresses(profileID: profileID).first { $0.name.hasPrefix("Long") }
                let long = try XCTUnwrap(saved, "Saved: \(card.statusLabel.stringValue)")
                for (part, value) in long.parts {
                    XCTAssertFalse(value.unicodeScalars.contains { (0x202A...0x202E).contains($0.value) || (0x2066...0x2069).contains($0.value)
                        || ($0.properties.generalCategory == .control && $0 != "\n") }, "\(part) is cleaned")
                    XCTAssertLessThanOrEqual(value.count, AddressPolicy.maxEmailLength, "\(part) is bounded")
                }
                XCTAssertLessThanOrEqual(long.name.count, AddressPolicy.maxValueLength)

                // An outside click while editing closes the card without saving.
                XCTAssertTrue(driver.pressElement(identifier: "aere.addressAddButton", in: window))
                driver.typeText("Never Saved", into: try textField("aere.addressField.name", in: window))
                let count = manager.addresses(profileID: profileID).count
                let content = try XCTUnwrap(window.contentView)
                driver.clickInWindow(at: NSPoint(x: content.bounds.maxX - 12, y: 12), in: window)
                _ = await waitUntil { self.driver.findView(identifier: "aere.addressesCard", in: window) == nil }
                XCTAssertNil(driver.findView(identifier: "aere.addressesCard", in: window), "An outside click closes the card")
                XCTAssertEqual(manager.addresses(profileID: profileID).count, count, "and saves nothing")
            } else {
                manager.save(SavedAddress(profileID: profileID, name: String(repeating: "Wide ", count: 40),
                                          street: String(repeating: "Street ", count: 28), city: String(repeating: "City", count: 50)))
                manager.save(SavedAddress(profileID: profileID, name: String(repeating: "W", count: 200),
                                          street: String(repeating: "S", count: 200), city: "C"))
                browser.dismissOverlay()
            }

            // Long values: list rows and the suggestion card keep their text inside.
            if style == "Dark" {
                browser.showAddresses()
            } else {
                manager.save(SavedAddress(profileID: profileID, name: String(repeating: "W", count: 200),
                                          street: String(repeating: "S", count: 200), city: "C"))
                browser.showAddresses()
            }
            _ = await waitUntil { (self.driver.findView(identifier: "aere.addressesCard", in: window) as? AddressesCard)?.rows.isEmpty == false }
            let list = try XCTUnwrap(driver.findView(identifier: "aere.addressesCard", in: window) as? AddressesCard)
            window.layoutIfNeeded()
            list.layoutSubtreeIfNeeded()
            for row in list.rows {
                XCTAssertLessThanOrEqual(row.titleLabel.frame.maxX, row.editButton.frame.minX)
                XCTAssertLessThanOrEqual(row.detailLabel.frame.maxX, row.editButton.frame.minX)
            }
            XCTAssertLessThanOrEqual(list.frame.maxY, try XCTUnwrap(window.contentView).bounds.maxY, "The card fits")
            saveSnapshot(window: window, "m12f-qa-long-list-\(style.lowercased())")
            browser.dismissOverlay()

            let tab = try await openTabAndWait(fixtureURL("/aq/checkout"))
            try await focus("#line1", in: tab, window: window)
            let found = await waitForCard(in: window)
            let suggestions = try XCTUnwrap(found)
            window.layoutIfNeeded()
            suggestions.layoutSubtreeIfNeeded()
            let pane = try XCTUnwrap(AddressSuggestionsLayer.visible(in: window))
            XCTAssertTrue(pane.bounds.contains(suggestions.frame), "The card stays inside the page")
            for row in suggestions.rows {
                XCTAssertLessThanOrEqual(row.label.frame.maxX, row.bounds.maxX)
                XCTAssertLessThanOrEqual(row.detailLabel.frame.maxX, row.bounds.maxX)
            }
            await saveComposedSnapshot(window: window, "m12f-qa-long-suggestions-\(style.lowercased())")
            driver.pressKey("\u{1b}", keyCode: 53, in: window)
        }
    }

    /// AV12Store Migrates And Value Rules Hold. Merged cases, run in order (each starts its own session):
    ///  - AddressAutofillSmokeE2ETests.testAVersion12StoreMigratesAndAddressesSurviveARelaunch (caseAVersion12StoreMigratesAndAddressesSurviveARelaunch)
    ///  - AddressAutofillSmokeE2ETests.testValueRulesMatchingAndSchema (caseValueRulesMatchingAndSchema)
    /// Guards lessons: #337.
    func testAV12StoreMigratesAndValueRulesHold() async throws {
        try await scenario("AddressAutofillSmokeE2ETests.testAVersion12StoreMigratesAndAddressesSurviveARelaunch") { try await caseAVersion12StoreMigratesAndAddressesSurviveARelaunch() }
        try scenario("AddressAutofillSmokeE2ETests.testValueRulesMatchingAndSchema") { try caseValueRulesMatchingAndSchema() }
    }

    /// A v12 store (no addresses table) opens as v13 with its other data kept; addresses saved after the migration
    /// survive a relaunch.
    func caseAVersion12StoreMigratesAndAddressesSurviveARelaunch() async throws {
        let storage = UUID()
        relaunchSession(storageID: storage, arguments: ["-AppleInterfaceStyle", "Light"])
        let profileID = try profileID
        try workspace.setPermissionDecision(true, for: .camera, origin: "https://keep.example", profileID: profileID)
        let file = AereAppController.shared.launchOptions.databaseURL
        try XCTUnwrap(AereAppController.shared.store).flush()
        teardownSession(removeStorage: false)

        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(file.path, &db), SQLITE_OK)
        XCTAssertEqual(sqlite3_exec(db, "DROP TABLE addresses; ALTER TABLE split_groups DROP COLUMN grid_fractions; ALTER TABLE split_groups DROP COLUMN layout; PRAGMA user_version = 12;", nil, nil, nil), SQLITE_OK)
        sqlite3_close(db)

        startSession(arguments: ["-AppleInterfaceStyle", "Light", "--ui-testing-storage-id=\(storage.uuidString)"])
        XCTAssertNil(AereAppController.shared.storeIssue)
        XCTAssertEqual(try workspace.permissionDecision(.camera, origin: "https://keep.example", profileID: profileID), true,
                       "v12 data kept")
        let manager = try manager
        XCTAssertTrue(manager.addresses(profileID: profileID).isEmpty)
        let saved = try XCTUnwrap(manager.save(SavedAddress(profileID: profileID, name: "Migrated Person", street: "7 Upgrade Row",
                                                           city: "Versionville", country: "United Kingdom")))
        let store = try XCTUnwrap(AereAppController.shared.store)
        let written = await waitUntilAsync { await store.storedAddresses().map(\.id) == [saved.id] }
        XCTAssertTrue(written, "The migrated store takes addresses")
        store.flush()
        teardownSession(removeStorage: false)

        XCTAssertEqual(sqlite3_open(file.path, &db), SQLITE_OK)
        var statement: OpaquePointer?
        XCTAssertEqual(sqlite3_prepare_v2(db, "PRAGMA user_version", -1, &statement, nil), SQLITE_OK)
        XCTAssertEqual(sqlite3_step(statement), SQLITE_ROW)
        XCTAssertEqual(Int(sqlite3_column_int(statement, 0)), AereStore.schemaVersion)
        sqlite3_finalize(statement)
        sqlite3_close(db)

        startSession(arguments: ["-AppleInterfaceStyle", "Light", "--ui-testing-storage-id=\(storage.uuidString)"])
        let reloaded = try self.manager.addresses(profileID: profileID)
        XCTAssertEqual(reloaded.map(\.id), [saved.id], "Kept across a relaunch")
        XCTAssertEqual(reloaded.first?.country, "GB")
        XCTAssertEqual(reloaded.first?.street, "7 Upgrade Row")
    }

    /// Cleaning, matching, countries and regions, fill values, redaction and the schema version.
    func caseValueRulesMatchingAndSchema() throws {
        XCTAssertGreaterThanOrEqual(AereStore.schemaVersion, 13, "v13 (M12f) adds addresses")
        XCTAssertEqual(AddressPolicy.cleanLine("  Ada \n\t Lovelace\u{0}  "), "Ada Lovelace")
        XCTAssertEqual(AddressPolicy.cleanLine("Evil\u{202E}txt"), "Eviltxt", "Bidi overrides are dropped")
        XCTAssertNil(AddressPolicy.cleanLine(String(repeating: "a", count: 201)), "Too long is refused, not cut")
        XCTAssertEqual(AddressPolicy.cleanStreet("1 A St\n\n Flat 2 \nBlock C\nWing D"), "1 A St\nFlat 2\nBlock C, Wing D")
        XCTAssertEqual(AddressRegions.countryCode(for: "United States"), "US")
        XCTAssertEqual(AddressRegions.countryCode(for: "usa"), "US")
        XCTAssertEqual(AddressRegions.countryCode(for: "gb"), "GB")
        XCTAssertEqual(AddressRegions.countryCode(for: "Great Britain"), "GB")
        XCTAssertNil(AddressRegions.countryCode(for: "Atlantis"))
        XCTAssertEqual(AddressRegions.regionCandidates("ca", country: "US"), ["ca", "CA", "California"])
        XCTAssertEqual(AddressRegions.regionCandidates("Quebec", country: "Canada"), ["Quebec", "QC"])
        XCTAssertEqual(AddressRegions.regionCandidates("Bavaria", country: "DE"), ["Bavaria"])
        XCTAssertTrue(AddressPolicy.allows(origin: "http://example.com"))
        XCTAssertTrue(AddressPolicy.allows(origin: "https://example.com:8443"))
        XCTAssertFalse(AddressPolicy.allows(origin: "file:///tmp/form.html"))
        XCTAssertFalse(AddressPolicy.allows(origin: ""))

        let profile = UUID()
        XCTAssertNil(AddressPolicy.address(fromSubmitted: [.name: "A", .line1: "1 St"], profileID: profile),
                     "A city or postal code is needed")
        XCTAssertNil(AddressPolicy.address(fromSubmitted: [.line1: "1 St", .city: "X"], profileID: profile), "A name is needed")
        let built = try XCTUnwrap(AddressPolicy.address(fromSubmitted: [.givenName: "Ada", .familyName: "Lovelace", .line1: "1 St",
                                                                        .line2: "Flat 2", .postalCode: "N1", .countryName: "France"],
                                                        profileID: profile))
        XCTAssertEqual(built.name, "Ada Lovelace")
        XCTAssertEqual(built.street, "1 St\nFlat 2")
        XCTAssertEqual(built.country, "FR")
        let saved = SavedAddress(profileID: profile, name: "ADA  lovelace", street: "1 st.\nflat 2", postalCode: "N1", country: "France")
        XCTAssertEqual(AddressPolicy.match(built, in: [saved])?.id, saved.id, "Same name and street, case and punctuation aside")
        XCTAssertNil(AddressPolicy.merged(saved, with: built)?.name, "Nothing new: no update")
        var moved = built
        moved.city = "Paris"
        XCTAssertEqual(AddressPolicy.merged(saved, with: moved)?.city, "Paris")

        let values = AddressPolicy.fillValues(for: SavedAddress(profileID: profile, name: "Ada Mary Lovelace", street: "1 St\nFlat 2\nBlock C",
                                                                region: "CA", country: "US"))
        XCTAssertEqual(values["givenName"] as? String, "Ada")
        XCTAssertEqual(values["additionalName"] as? String, "Mary")
        XCTAssertEqual(values["familyName"] as? String, "Lovelace")
        XCTAssertEqual(values["line3"] as? String, "Block C")
        XCTAssertEqual((values["country"] as? [String])?.first, "US")
        XCTAssertEqual((values["countryName"] as? [String])?.first, "United States")
        XCTAssertEqual(values["region"] as? [String], ["CA", "California"])
        XCTAssertNil(values["organization"], "Empty values are not sent")
        XCTAssertNil(values["phone"])

        var dumped = ""
        dump(SavedAddress(profileID: profile, name: "Secret Name", street: "Secret Street"), to: &dumped)
        XCTAssertFalse(dumped.contains("Secret"), "dump shows no values")
        XCTAssertFalse(String(describing: saved).contains("lovelace"))
        XCTAssertTrue(AppCommand.toolsMenuCommands.contains(.addresses))
        XCTAssertEqual(AppCommand.addresses.menuTitle, "Addresses…")
        XCTAssertFalse(AppCommand.pageCommands.contains(.addresses), "Not offered in incognito windows")
    }
}
