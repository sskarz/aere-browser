//
//  PasswordsE2ETests+StrongPassword.swift
//  Aere BrowserE2ETests
//
//  (Privacy round 2026-12-10) "Use Strong Password" on new-password fields.
//
//  User stories (written first):
//   1. I open a sign-up page and click the password field. A card offers "Use Strong Password". I click it: both the
//      password and the confirm field hold the same password in Safari's shape (three groups of six, no look-alikes).
//      I submit, and Aere offers to save exactly that password for the user name I typed.
//   2. A page that limits the password (maxlength 8, a pattern with no hyphen, Apple's passwordrules) still gets a
//      password it accepts.
//   3. A login page, a "current-password" field, an incognito window and an iframe get no strong-password row; a
//      hidden second field isn't filled; a click on the row in the card's first moments is ignored.
//   4. The generator itself: format, alphabet, uniqueness, rules parsing.
//

import AppKit
import WebKit
import XCTest
@testable import Aere_Browser

extension PasswordsE2ETests {
    func registerStrongPages() {
        @Sendable func page(_ title: String, _ body: String) -> LocalHTTPFixtureServer.HTTPResponse {
            .html("""
            <!doctype html><html><head><meta charset="utf-8"><title>\(title)</title></head>
            <body style="font: 16px sans-serif; margin: 20px"><form method="post" action="/m12c/session">\(body)
            <button id="submit" type="submit">Continue</button></form></body></html>
            """)
        }
        let s = Self.fieldStyle
        fixtureServer.registerRoute("/sp/signup") { _ in
            page("Strong Signup", """
            <input id="user" type="text" style="\(s)" autocomplete="username">
            <input id="new1" type="password" autocomplete="new-password" style="\(s)">
            <input id="new2" type="password" autocomplete="new-password" style="\(s)">
            """)
        }
        fixtureServer.registerRoute("/sp/short") { _ in
            page("Strong Short", """
            <input id="user" type="text" style="\(s)">
            <input id="new1" type="password" autocomplete="new-password" maxlength="8" style="\(s)">
            <input id="new2" type="password" autocomplete="new-password" maxlength="8" style="\(s)">
            """)
        }
        fixtureServer.registerRoute("/sp/pattern") { _ in
            page("Strong Pattern", """
            <input id="new1" type="password" autocomplete="new-password" pattern="[a-z0-9]{10,}" style="\(s)">
            """)
        }
        fixtureServer.registerRoute("/sp/rules") { _ in
            page("Strong Rules", """
            <input id="new1" type="password" autocomplete="new-password" minlength="12"
              passwordrules="required: lower; required: digit; allowed: [-]; max-consecutive: 2; maxlength: 14" style="\(s)">
            """)
        }
        fixtureServer.registerRoute("/sp/impossible") { _ in
            page("Strong Impossible", """
            <input id="new1" type="password" autocomplete="new-password" pattern="[0-9]{3}x" style="\(s)">
            """)
        }
        fixtureServer.registerRoute("/sp/current") { _ in
            page("Strong Current", """
            <input id="user" type="text" style="\(s)">
            <input id="cur" type="password" autocomplete="current-password" style="\(s)">
            """)
        }
        fixtureServer.registerRoute("/sp/hidden") { _ in
            page("Strong Hidden", """
            <input id="new1" type="password" autocomplete="new-password" style="\(s)">
            <input id="new2" type="password" autocomplete="new-password" style="display: none">
            """)
        }
    }

    func strongValue(_ selector: String, in tab: BrowserTabHandle) async throws -> String {
        try await inputValue(selector, in: tab) ?? ""
    }

    private func strongCard(in window: NSWindow) async -> PasswordSuggestionsCard? {
        let card = await waitForCard(in: window)
        return card
    }

    private static let groupedShape = "^[a-km-z A-HJ-NP-Z2-9]{6}-[a-km-zA-HJ-NP-Z2-9]{6}-[a-km-zA-HJ-NP-Z2-9]{6}$"
        .replacingOccurrences(of: " ", with: "")

    func testStrongPasswordFillsBothFieldsAndTheSaveBannerOffersIt() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        registerLoginPages()
        registerStrongPages()
        let manager = try manager
        let profileID = try profileID
        let tab = try await openTabAndWait(fixtureURL("/sp/signup"))

        try await type("nadia", into: "#user", in: tab, window: window)
        // The user name field is not a new-password field: no strong row there.
        try await quietPeriod()
        XCTAssertNil(suggestionsCard(in: window))

        try await focus("#new1", in: tab, window: window)
        let shownCard = await strongCard(in: window)
        let card = try XCTUnwrap(shownCard, "Focusing a new-password field shows the card")
        XCTAssertEqual(card.rows.count, 1)
        let row = try XCTUnwrap(driver.findView(identifier: "aere.passwordSuggestion.0", in: window) as? PasswordSuggestionRowView)
        XCTAssertTrue(row.login.isStrongPasswordRow)
        XCTAssertEqual(row.label.stringValue, "Use Strong Password")
        let before = try await strongValue("#new1", in: tab)
        XCTAssertEqual(before, "", "Nothing is filled before a choice")

        // A click in the card's first moments is ignored (a page can't open it under a pointer about to click).
        try clickRow(0, in: window)
        try await quietPeriod()
        let early = try await strongValue("#new1", in: tab)
        XCTAssertEqual(early, "", "An early click is ignored")
        try await waitOutClickDelay()
        try clickRow(0, in: window)
        let filled = await waitUntilAsync { ((try? await self.inputValue("#new1", in: tab)) ?? "").count == 20 }
        XCTAssertTrue(filled, "Choosing the row fills the field with a 20-character password")
        let first = try await strongValue("#new1", in: tab)
        let second = try await strongValue("#new2", in: tab)
        XCTAssertEqual(first, second, "The confirm field holds the same password")
        XCTAssertNotNil(first.range(of: Self.groupedShape, options: .regularExpression), "Safari's shape")
        XCTAssertEqual(manager.lastStrongResult, "password:2")
        XCTAssertNil(suggestionsCard(in: window), "Choosing closes the card")
        try assertNoLeak(first, in: window, "strong password")

        driver.pressReturn(in: window) // submits the form (focus is still in #new1)
        let offer = await waitForOffer(on: tab)
        XCTAssertEqual(offer?.username, "nadia")
        XCTAssertEqual(offer?.kind, .save)
        try await pressBanner("aere.passwordSaveButton", in: window)
        let saved = await waitUntilAsync { (try? await self.savedPassword("nadia", origin: self.origin(), profileID: profileID)) == first }
        XCTAssertTrue(saved, "The generated password is what gets saved")
    }

    func testStrongPasswordObeysMaxlengthPatternAndPasswordRules() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        registerLoginPages()
        registerStrongPages()
        let manager = try manager

        func choose(_ path: String, title: String) async throws -> (BrowserTabHandle, PasswordSuggestionsCard?) {
            let tab = try await openTabAndWait(fixtureURL(path))
            _ = await waitForLoad(of: tab, title: title)
            try await focus("#new1", in: tab, window: window)
            let card = await waitForCard(in: window)
            if card != nil {
                try await waitOutClickDelay()
                try clickRow(0, in: window)
            }
            return (tab, card)
        }

        // maxlength 8 on both fields: 8 characters, the same in both.
        var (tab, _) = try await choose("/sp/short", title: "Strong Short")
        _ = await waitUntilAsync { ((try? await self.inputValue("#new1", in: tab)) ?? "").count > 0 }
        let a = try await strongValue("#new1", in: tab)
        let b = try await strongValue("#new2", in: tab)
        XCTAssertEqual(a.count, 8)
        XCTAssertEqual(a, b)
        XCTAssertNotNil(a.range(of: "^[a-km-zA-HJ-NP-Z2-9]{8}$", options: .regularExpression), "Plain symbols at 8: \(a.count)")

        // pattern without a hyphen: the grouped candidate is refused by the page's own pattern, a plain one fits.
        (tab, _) = try await choose("/sp/pattern", title: "Strong Pattern")
        _ = await waitUntilAsync { ((try? await self.inputValue("#new1", in: tab)) ?? "").count > 0 }
        let p = try await strongValue("#new1", in: tab)
        XCTAssertNotNil(p.range(of: "^[a-z0-9]{10,}$", options: .regularExpression), "Matches the pattern: \(p.count) chars")
        let valid = try await js("document.getElementById('new1').checkValidity()", in: tab) as? Bool
        XCTAssertEqual(valid, true)

        // passwordrules: lower + digit required, hyphen allowed, ≤ 2 in a row, 12...14 long.
        (tab, _) = try await choose("/sp/rules", title: "Strong Rules")
        _ = await waitUntilAsync { ((try? await self.inputValue("#new1", in: tab)) ?? "").count > 0 }
        let r = try await strongValue("#new1", in: tab)
        XCTAssertTrue((12...14).contains(r.count), "Length \(r.count)")
        XCTAssertNotNil(r.range(of: "^[a-z0-9-]+$", options: .regularExpression), "Only allowed characters")
        XCTAssertNotNil(r.range(of: "[a-z]", options: .regularExpression))
        XCTAssertNotNil(r.range(of: "[0-9]", options: .regularExpression))
        XCTAssertNil(r.range(of: "(.)\\1\\1", options: .regularExpression), "No character three times in a row")

        // A pattern nothing generated can satisfy: nothing is filled, and the result says so.
        (tab, _) = try await choose("/sp/impossible", title: "Strong Impossible")
        let refused = try await waitForEvent("strong constraint", after: 0)
        XCTAssertTrue(refused, "\(manager.events.suffix(3))")
        let none = try await strongValue("#new1", in: tab)
        XCTAssertEqual(none, "", "No password the field refuses is ever filled")
    }

    func testStrongPasswordIsOfferedOnlyWhereItBelongs() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        registerLoginPages()
        registerStrongPages()
        let manager = try manager

        // A plain login form and a current-password field: no strong row.
        var tab = try await openTabAndWait(fixtureURL("/m12c/login"))
        try await focus("#pass", in: tab, window: window)
        try await quietPeriod()
        XCTAssertNil(suggestionsCard(in: window), "A login form's password field is not a new-password field")
        tab = try await openTabAndWait(fixtureURL("/sp/current"))
        try await focus("#cur", in: tab, window: window)
        try await quietPeriod()
        XCTAssertNil(suggestionsCard(in: window), "autocomplete=current-password never gets one")

        // A hidden second field is never filled; the visible one is.
        tab = try await openTabAndWait(fixtureURL("/sp/hidden"))
        try await focus("#new1", in: tab, window: window)
        _ = await waitForCard(in: window)
        try await waitOutClickDelay()
        try clickRow(0, in: window)
        let filled = await waitUntilAsync { ((try? await self.inputValue("#new1", in: tab)) ?? "").count == 20 }
        XCTAssertTrue(filled)
        let hiddenValue = try await js("document.getElementById('new2').value", in: tab) as? String
        XCTAssertEqual(hiddenValue, "", "The hidden field stays empty")
        XCTAssertEqual(manager.lastStrongResult, "password:1")

        // A sign-up inside a cross-origin iframe gets nothing (the script runs in the main frame only).
        let src = fixtureURL("/sp/signup", secondary: true).absoluteString
        let host = try await openTabAndWait(fixtureURL("/m12c/frame-host?src=\(src)"))
        let hostWeb = try webView(of: host)
        _ = await waitUntilAsync { (try? await self.js("document.getElementById('frame').contentWindow ? 1 : 0", in: host)) as? Int == 1 }
        try await Task.sleep(for: .seconds(0.5))
        let rectValue = try await js("(() => { const r = document.getElementById('frame').getBoundingClientRect(); return [r.left, r.top]; })()",
                                     in: host)
        let rect = try XCTUnwrap(rectValue as? [Double])
        window.makeFirstResponder(hostWeb)
        // 3rd field of the frame (#new1) sits about 100 pt down in the frame.
        let point = NSPoint(x: (rect[0] + 20 + 60) * hostWeb.pageZoom, y: (rect[1] + 20 + 18 + 50 + 50) * hostWeb.pageZoom)
        let eventsBefore = manager.events.count
        driver.clickDirectly(hostWeb, at: hostWeb.convert(point, to: nil))
        try await quietPeriod()
        XCTAssertNil(suggestionsCard(in: window))
        XCTAssertFalse(manager.events.dropFirst(eventsBefore).contains { $0.hasPrefix("suggested") })

        // Incognito: never.
        let incognito = AereAppController.shared.openIncognitoWindow()
        defer { incognito.window?.close() }
        let iwindow = try XCTUnwrap(incognito.window)
        let itab = incognito.openTab(url: fixtureURL("/sp/signup"))
        _ = await waitForLoad(of: itab, title: "Strong Signup")
        let eventsIncognito = manager.events.count
        try await focus("#new1", in: itab, window: iwindow)
        try await quietPeriod()
        XCTAssertNil(suggestionsCard(in: iwindow), "Incognito gets no strong-password row")
        XCTAssertFalse(manager.events.dropFirst(eventsIncognito).contains { $0.hasPrefix("suggested") })
    }

    func testStrongPasswordGeneratorShapeAlphabetAndRules() throws {
        var seen = Set<String>()
        for _ in 0..<300 {
            let password = try XCTUnwrap(StrongPasswordGenerator.generate(length: 20, rules: PasswordRules(), grouped: true))
            XCTAssertNotNil(password.range(of: Self.groupedShape, options: .regularExpression), "Shape")
            XCTAssertNotNil(password.range(of: "[a-z]", options: .regularExpression))
            XCTAssertNotNil(password.range(of: "[A-Z]", options: .regularExpression))
            XCTAssertNotNil(password.range(of: "[0-9]", options: .regularExpression))
            XCTAssertNil(password.range(of: "[lIoO01]", options: .regularExpression), "No look-alikes")
            seen.insert(password)
        }
        XCTAssertEqual(seen.count, 300, "Every password differs")
        XCTAssertEqual(StrongPasswordGenerator.candidates(maxLength: 8, minLength: 0, rulesText: "").first?.count, 8)
        XCTAssertEqual(StrongPasswordGenerator.candidates(maxLength: -1, minLength: 24, rulesText: "").first?.count, 24)
        XCTAssertTrue(StrongPasswordGenerator.candidates(maxLength: 0, minLength: 0, rulesText: "").isEmpty)

        let rules = PasswordRules.parse("required: upper; required: [!@]; allowed: lower, digit; minlength: 10; maxlength: 12; max-consecutive: 1")
        XCTAssertEqual(rules.required.count, 2)
        XCTAssertEqual(rules.minLength, 10)
        XCTAssertEqual(rules.maxLength, 12)
        XCTAssertEqual(rules.maxConsecutive, 1)
        for password in StrongPasswordGenerator.candidates(maxLength: -1, minLength: 0,
            rulesText: "required: upper; required: [!@]; allowed: lower, digit; minlength: 10; maxlength: 12; max-consecutive: 1") {
            XCTAssertTrue((10...12).contains(password.count))
            XCTAssertNotNil(password.range(of: "[A-Z]", options: .regularExpression))
            XCTAssertNotNil(password.range(of: "[!@]", options: .regularExpression))
            XCTAssertNil(password.range(of: "(.)\\1", options: .regularExpression))
        }
        XCTAssertTrue(PasswordRules.parse("garbage ; : ; required:").isEmpty)
    }

    // MARK: Adversarial (QA)

    func registerHostileStrongPages() {
        let s = Self.fieldStyle
        // One page, many hostile shapes of the same sign-up field (`?v=<name>`).
        fixtureServer.registerRoute("/sp/hostile") { request in
            let v = URLComponents(string: "http://x/?\(request.query)")?.queryItems?.first { $0.name == "v" }?.value ?? ""
            let junk = String(repeating: "x", count: 10_240)
            let attrs: String
            switch v {
            case "minmax": attrs = "minlength=\"200\" maxlength=\"8\""
            case "maxzero": attrs = "maxlength=\"0\""
            case "allowedEmpty": attrs = "passwordrules=\"allowed: [];\""
            case "unknown": attrs = "passwordrules=\"required: banana; allowed: wibble; frobnicate: 3\""
            case "junk": attrs = "passwordrules=\"\(junk)\""
            case "badPattern": attrs = "pattern=\"[\""
            default: attrs = ""
            }
            return .html("""
            <!doctype html><html><head><meta charset="utf-8"><title>Strong Hostile</title></head><body><form action="/m12c/session" method="post">
            <input id="new1" type="password" autocomplete="new-password" \(attrs) style="\(s)">
            <input id="new2" type="password" autocomplete="new-password" \(attrs) style="\(s)">
            <button id="submit" type="submit">Go</button></form></body></html>
            """)
        }
        fixtureServer.registerRoute("/sp/three") { _ in
            .html("""
            <!doctype html><html><head><meta charset="utf-8"><title>Strong Three</title></head><body><form action="/m12c/session" method="post">
            <input id="new1" type="password" autocomplete="new-password" style="\(s)">
            <input id="new2" type="password" autocomplete="new-password" style="\(s)">
            <input id="cur" type="password" autocomplete="current-password" style="\(s)">
            </form></body></html>
            """)
        }
        // The confirm field is swapped for a text input as soon as the first field is focused.
        fixtureServer.registerRoute("/sp/swap") { _ in
            .html("""
            <!doctype html><html><head><meta charset="utf-8"><title>Strong Swap</title></head><body><form action="/m12c/session" method="post">
            <input id="new1" type="password" autocomplete="new-password" style="\(s)">
            <input id="new2" type="password" autocomplete="new-password" style="\(s)">
            </form><script>
            document.getElementById('new1').addEventListener('focus', function () { setTimeout(function () {
              var t = document.createElement('input'); t.type = 'text'; t.id = 'new2'; t.setAttribute('style', '\(s)');
              document.getElementById('new2').replaceWith(t); }, 400); });
            </script></body></html>
            """)
        }
    }

    /// Focuses `#new1`, waits for the card and picks the strong row; returns the value of `#new1` once it settles.
    private func chooseStrong(_ path: String, title: String, window: NSWindow) async throws -> (BrowserTabHandle, Bool) {
        let tab = try await openTabAndWait(fixtureURL(path))
        _ = await waitForLoad(of: tab, title: title)
        try await focus("#new1", in: tab, window: window)
        guard await waitForCard(in: window) != nil else { return (tab, false) }
        try await waitOutClickDelay()
        try clickRow(0, in: window)
        try await Task.sleep(for: .milliseconds(700))
        return (tab, true)
    }

    func testStrongPasswordHostileAttributesNeverBreakOrFillWhatTheFieldRefuses() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        registerLoginPages()
        registerStrongPages()
        registerHostileStrongPages()

        // Limits no password can meet: nothing is filled, nothing crashes.
        for variant in ["minmax", "maxzero"] {
            let (tab, offered) = try await chooseStrong("/sp/hostile?v=\(variant)", title: "Strong Hostile", window: window)
            XCTAssertTrue(offered, variant)
            let value = try await strongValue("#new1", in: tab)
            XCTAssertEqual(value, "", "\(variant): the field refuses every candidate, so it stays empty")
        }
        // Rules that mean nothing (empty set, unknown classes, 10 KB of junk) and a pattern the browser itself ignores
        // (an invalid regular expression): the ordinary password is filled.
        for variant in ["allowedEmpty", "unknown", "junk", "badPattern"] {
            let (tab, offered) = try await chooseStrong("/sp/hostile?v=\(variant)", title: "Strong Hostile", window: window)
            XCTAssertTrue(offered, variant)
            let value = try await strongValue("#new1", in: tab)
            XCTAssertEqual(value.count, 20, "\(variant): an ordinary strong password (\(value.count) chars)")
            let confirm = try await strongValue("#new2", in: tab)
            XCTAssertEqual(value, confirm, variant)
            try assertNoLeak(value, in: window, variant)
        }

        // A current-password field in the same form is never filled.
        var (tab, offered) = try await chooseStrong("/sp/three", title: "Strong Three", window: window)
        XCTAssertTrue(offered)
        let n1 = try await strongValue("#new1", in: tab), n2 = try await strongValue("#new2", in: tab)
        let cur = try await strongValue("#cur", in: tab)
        XCTAssertEqual(n1.count, 20)
        XCTAssertEqual(n1, n2)
        XCTAssertEqual(cur, "", "The current-password field stays empty")

        // The page swaps the confirm field for a text input between the offer and the choice: only real password
        // fields are filled.
        tab = try await openTabAndWait(fixtureURL("/sp/swap"))
        try await focus("#new1", in: tab, window: window)
        _ = await waitForCard(in: window)
        try await Task.sleep(for: .milliseconds(700))
        if suggestionsCard(in: window) != nil {
            try clickRow(0, in: window)
            try await Task.sleep(for: .milliseconds(600))
        }
        let swapped = try await strongValue("#new2", in: tab)
        XCTAssertEqual(swapped, "", "A text input that replaced the confirm field never receives the password")

        // Two quick presses on the row fill once and offer one save.
        let manager = try manager
        let signup = try await openTabAndWait(fixtureURL("/sp/signup"))
        try await focus("#new1", in: signup, window: window)
        _ = await waitForCard(in: window)
        try await waitOutClickDelay()
        let before = manager.strongFillCount
        let rowPoint = windowCenter(of: try XCTUnwrap(suggestionsCard(in: window)?.rows[0]))
        driver.clickInWindow(at: rowPoint, in: window)
        driver.clickInWindow(at: rowPoint, in: window)
        try await Task.sleep(for: .milliseconds(800))
        XCTAssertEqual(manager.strongFillCount - before, 1, "A double press fills once")

        XCTAssertTrue(PasswordRules.parse("allowed: [];").isEmpty, "An empty allowed set is no rule")
        XCTAssertTrue(PasswordRules.parse("required: banana; allowed: wibble").isEmpty, "Unknown classes are no rule")

        // A Peek page is a normal page: the card is offered there and a choice fills the Peek's fields (decision: yes).
        let controller = try browser
        controller.showPeek(fixtureURL("/sp/signup"))
        let peek = try XCTUnwrap(controller.peek)
        _ = await waitForLoad(of: peek.tab, title: "Strong Signup")
        try await focus("#new1", in: peek.tab, window: window)
        let peekCard = await waitForCard(in: window)
        XCTAssertNotNil(peekCard, "The Fold page offers a strong password too")
        if peekCard != nil {
            try await waitOutClickDelay()
            try clickRow(0, in: window)
            let peekFilled = await waitUntilAsync { ((try? await self.inputValue("#new1", in: peek.tab)) ?? "").count == 20 }
            XCTAssertTrue(peekFilled)
        }
        driver.sendKeyEquivalent(characters: "\u{1b}", modifierFlags: [], keyCode: 53, in: window)

        // Plain http outside loopback never gets a password manager.
        XCTAssertFalse(PasswordPolicy.allowsPasswords(origin: "http://example.com"))
        XCTAssertTrue(PasswordPolicy.allowsPasswords(origin: "https://example.com"))
    }
}
