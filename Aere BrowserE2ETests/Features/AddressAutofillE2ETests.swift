@testable import Aere_Browser
import AppKit
import Foundation
import SQLite3
import WebKit
import XCTest

///
/// ---- (consolidated: the former adversarial / QA class) ----
@MainActor
final class AddressAutofillE2ETests: AereE2ETestCase {
    // MARK: Fixtures

    nonisolated static let fieldStyle = "display: block; width: 260px; font-size: 15px; padding: 4px; margin: 0 0 6px 0"

    /// Page-world counters of input / change events per field id (`window.events`), and a reset.
    nonisolated static let counters = """
    <script>
      window.events = {};
      for (const el of document.querySelectorAll('input, select, textarea')) {
        for (const type of ['input', 'change']) {
          el.addEventListener(type, () => { const k = el.id + ':' + type; window.events[k] = (window.events[k] || 0) + 1; });
        }
      }
      window.resetEvents = () => { window.events = {}; };
    </script>
    """

    nonisolated static let countryOptions = """
      <option value="">Choose…</option><option value="CA">Canada</option><option value="GB">United Kingdom</option>
      <option value="US">United States</option>
    """

    nonisolated static let stateOptions = """
      <option value="">Choose…</option><option value="AZ">Arizona</option><option value="CA">California</option>
      <option value="VA">Virginia</option>
    """

    /// - `/m12f/checkout[?off=1]`: every field marked with autocomplete tokens; posts to `/m12f/submit` (303 →
    ///   `/m12f/thanks`). `off=1` marks the form `autocomplete="off"`.
    /// - `/m12f/heuristic`: no tokens; labels, names and placeholders only; country and state selects by name.
    /// - `/m12f/sections`: shipping and billing sections in one form, card fields (tokens and a label-only one).
    /// - `/m12f/hidden`: visible fields plus off-screen, transparent, tiny, clipped, collapsed, read-only and disabled
    ///   ones in the same group, and one far below the fold.
    /// - `/m12f/login`: a sign-in form (e-mail + password) and a lone "Name" search box.
    func registerPages() {
        fixtureServer.registerRoute("/m12f/checkout") { request in .html(Self.checkoutPage(off: request.query.contains("off=1"))) }
        fixtureServer.registerRoute("/m12f/submit") { _ in
            LocalHTTPFixtureServer.HTTPResponse(statusCode: 303, statusText: "See Other", headers: ["Location": "/m12f/thanks"],
                                                body: Data())
        }
        fixtureServer.registerRoute("/m12f/thanks") { _ in
            .html("<!doctype html><html><head><meta charset=\"utf-8\"><title>Thanks</title></head><body><h1>Order placed</h1></body></html>")
        }
        fixtureServer.registerRoute("/m12f/heuristic") { _ in .html(Self.heuristicPage) }
        fixtureServer.registerRoute("/m12f/sections") { _ in .html(Self.sectionsPage) }
        fixtureServer.registerRoute("/m12f/hidden") { _ in .html(Self.hiddenPage) }
        fixtureServer.registerRoute("/m12f/login") { _ in .html(Self.loginPage) }
    }

    nonisolated static func checkoutPage(off: Bool) -> String {
        """
        <!doctype html><html><head><meta charset="utf-8"><title>Checkout</title></head>
        <body style="font: 15px sans-serif; margin: 16px">
          <form id="form" method="post" action="/m12f/submit"\(off ? " autocomplete=\"off\"" : "")>
            <input id="name" name="name" autocomplete="shipping name" placeholder="Name" style="\(fieldStyle)">
            <input id="org" name="org" autocomplete="shipping organization" placeholder="Company" style="\(fieldStyle)">
            <input id="line1" name="line1" autocomplete="shipping address-line1" placeholder="Line 1" style="\(fieldStyle)">
            <input id="line2" name="line2" autocomplete="shipping address-line2" placeholder="Line 2" style="\(fieldStyle)">
            <input id="city" name="city" autocomplete="shipping address-level2" placeholder="City" style="\(fieldStyle)">
            <select id="state" name="state" autocomplete="shipping address-level1" style="\(fieldStyle)">\(stateOptions)</select>
            <input id="zip" name="zip" autocomplete="shipping postal-code" placeholder="ZIP" style="\(fieldStyle)">
            <select id="country" name="country" autocomplete="shipping country" style="\(fieldStyle)">\(countryOptions)</select>
            <input id="tel" name="tel" type="tel" autocomplete="shipping tel" placeholder="Phone" style="\(fieldStyle)">
            <input id="email" name="email" type="email" autocomplete="email" placeholder="Email" style="\(fieldStyle)">
            <button id="submit" type="submit">Place Order</button>
          </form>
          \(counters)
        </body></html>
        """
    }

    nonisolated static let heuristicPage = """
    <!doctype html><html><head><meta charset="utf-8"><title>Heuristic</title></head>
    <body style="font: 15px sans-serif; margin: 16px">
      <form id="form" method="post" action="/m12f/submit">
        <label for="fullName">Full name</label><input id="fullName" name="fullName" style="\(fieldStyle)">
        <label for="addr">Street address</label><input id="addr" name="addr" style="\(fieldStyle)">
        <input id="apt" name="apt" placeholder="Apt / Suite" style="\(fieldStyle)">
        <label for="town">City</label><input id="town" name="town" style="\(fieldStyle)">
        <label for="st">State</label>
        <select id="st" name="st" style="\(fieldStyle)"><option value="">Pick one</option><option value="arizona">Arizona</option>
          <option value="california">California</option></select>
        <input id="zip" name="zip_code" placeholder="ZIP code" style="\(fieldStyle)">
        <label for="ctry">Country</label>
        <select id="ctry" name="ctry" style="\(fieldStyle)"><option value="">Pick one</option><option value="canada">Canada</option>
          <option value="united-states">United States</option></select>
        <label for="countryText">Country (as text)</label><input id="countryText" name="countryText" style="\(fieldStyle)">
        <input id="phoneNumber" name="phoneNumber" placeholder="Phone number" style="\(fieldStyle)">
        <input id="mail" name="mail" placeholder="Email address" style="\(fieldStyle)">
        <button id="submit" type="submit">Continue</button>
      </form>
      \(counters)
    </body></html>
    """

    nonisolated static let sectionsPage = """
    <!doctype html><html><head><meta charset="utf-8"><title>Sections</title></head>
    <body style="font: 14px sans-serif; margin: 12px">
      <form id="form" method="post" action="/m12f/submit" style="display: flex; gap: 24px">
        <div>
          <input id="s-name" autocomplete="shipping name" placeholder="Ship to" style="\(fieldStyle)">
          <input id="s-line1" autocomplete="shipping address-line1" placeholder="Street" style="\(fieldStyle)">
          <input id="s-city" autocomplete="shipping address-level2" placeholder="City" style="\(fieldStyle)">
          <input id="s-zip" autocomplete="shipping postal-code" placeholder="ZIP" style="\(fieldStyle)">
          <button id="submit" type="submit">Pay</button>
        </div>
        <div>
          <input id="b-name" autocomplete="billing name" placeholder="Bill to" style="\(fieldStyle)">
          <input id="b-line1" autocomplete="billing address-line1" placeholder="Street" style="\(fieldStyle)">
          <input id="b-city" autocomplete="billing address-level2" placeholder="City" style="\(fieldStyle)">
          <input id="b-zip" autocomplete="billing postal-code" placeholder="ZIP" style="\(fieldStyle)">
          <input id="cc-name" autocomplete="billing cc-name" placeholder="Name" style="\(fieldStyle)">
          <input id="cc-number" autocomplete="cc-number" placeholder="Number" style="\(fieldStyle)">
          <input id="cc-exp" autocomplete="cc-exp" placeholder="MM / YY" style="\(fieldStyle)">
          <input id="card-label" name="cardnumber" placeholder="Card number" style="\(fieldStyle)">
          <input id="holder" name="holder" placeholder="Name on card" style="\(fieldStyle)">
        </div>
      </form>
    </body></html>
    """

    nonisolated static let hiddenPage = """
    <!doctype html><html><head><meta charset="utf-8"><title>Hidden</title></head>
    <body style="font: 15px sans-serif; margin: 16px">
      <form id="form" method="post" action="/m12f/submit">
        <input id="name" autocomplete="name" placeholder="Name" style="\(fieldStyle)">
        <input id="line1" autocomplete="address-line1" placeholder="Street" style="\(fieldStyle)">
        <input id="trap-email" autocomplete="email" style="position: absolute; left: -9999px; top: 40px; width: 200px">
        <input id="trap-phone" autocomplete="tel" style="\(fieldStyle); opacity: 0">
        <input id="trap-org" autocomplete="organization" style="width: 2px; height: 2px; padding: 0; border: 0">
        <div style="height: 0; overflow: hidden"><input id="trap-line2" autocomplete="address-line2" style="\(fieldStyle)"></div>
        <input id="trap-country" autocomplete="country-name" style="\(fieldStyle); clip-path: inset(50%)">
        <input id="trap-line3" autocomplete="address-line3" style="\(fieldStyle); visibility: hidden">
        <input id="ro-city" autocomplete="address-level2" readonly style="\(fieldStyle)">
        <input id="dis-region" autocomplete="address-level1" disabled style="\(fieldStyle)">
        <input id="below" autocomplete="postal-code" placeholder="ZIP" style="\(fieldStyle); margin-top: 1600px">
      </form>
    </body></html>
    """

    nonisolated static let loginPage = """
    <!doctype html><html><head><meta charset="utf-8"><title>Sign In</title></head>
    <body style="font: 15px sans-serif; margin: 16px">
      <form method="post" action="/m12f/submit">
        <input id="user" type="email" autocomplete="email" placeholder="Email" style="\(fieldStyle)">
        <input id="first" name="first_name" placeholder="First name" style="\(fieldStyle)">
        <input id="pass" type="password" style="\(fieldStyle)">
        <button type="submit">Sign In</button>
      </form>
      <input id="search" name="name" placeholder="Name" style="\(fieldStyle)">
    </body></html>
    """

    // MARK: Helpers

    var manager: AddressManager {
        get throws { try XCTUnwrap(AereAppController.shared.addresses, "Expected the address manager") }
    }

    var profileID: UUID {
        get throws { try browser.currentSpace.profileID }
    }

    func origin() -> String { PasswordPolicy.origin(of: fixtureServer.primaryBaseURL)! }

    /// Two fake addresses in the current profile: Ada (used most recently) and Grace.
    @discardableResult
    func seedAddresses() throws -> (ada: SavedAddress, grace: SavedAddress) {
        let manager = try manager
        let profileID = try profileID
        let grace = try XCTUnwrap(manager.save(SavedAddress(
            profileID: profileID, name: "Grace Hopper", street: "1 Navy Way", city: "Arlington", region: "VA",
            postalCode: "22202", country: "US", phone: "555 0199", email: "grace@example.com",
            modified: Date(timeIntervalSinceNow: -60))))
        let ada = try XCTUnwrap(manager.save(SavedAddress(
            profileID: profileID, name: "Ada Lovelace", organization: "Analytical Engines",
            street: "12 Example Street\nFlat 3", city: "Springfield", region: "California", postalCode: "94016",
            country: "United States", phone: "555 0100", email: "ada@example.com")))
        return (ada, grace)
    }

    /// Focuses `selector` with a real click (the web view first responder first, as a person's click would make it).
    func focus(_ selector: String, in tab: BrowserTabHandle, window: NSWindow,
                       file: StaticString = #filePath, line: UInt = #line) async throws {
        let web = try webView(of: tab)
        window.makeFirstResponder(web)
        let clicked = try await clickElement(selector, in: web)
        XCTAssertTrue(clicked, "Clicked \(selector)", file: file, line: line)
        let id = String(selector.dropFirst())
        let focused = await waitUntilAsync(timeout: 3) {
            ((try? await self.js("document.activeElement && document.activeElement.id", in: tab)) as? String) == id
        }
        XCTAssertTrue(focused, "\(selector) has focus", file: file, line: line)
    }

    /// Clicks `selector` and types `text` with real keys, waiting until WebKit handled them (#126).
    func type(_ text: String, into selector: String, in tab: BrowserTabHandle, window: NSWindow,
                      file: StaticString = #filePath, line: UInt = #line) async throws {
        try await focus(selector, in: tab, window: window, file: file, line: line)
        driver.typeKeys(text, in: window)
        let typed = await waitUntilAsync(timeout: 5) { (try? await self.inputValue(selector, in: tab)) == text }
        XCTAssertTrue(typed, "Typed into \(selector) by real keys", file: file, line: line)
    }

    /// The value of every field on the page, by id (select: its value).
    func values(in tab: BrowserTabHandle) async throws -> [String: String] {
        let raw = try await js("""
            (() => { const o = {}; for (const el of document.querySelectorAll('input, select, textarea')) { o[el.id] = el.value; } return o; })()
            """, in: tab)
        return (raw as? [String: String]) ?? [:]
    }

    func pageEvents(in tab: BrowserTabHandle) async throws -> [String: Int] {
        (try await js("window.events", in: tab) as? [String: Int]) ?? [:]
    }

    func suggestionsCard(in window: NSWindow) -> AddressSuggestionsCard? {
        guard let card = driver.findView(identifier: "aere.addressSuggestions", in: window) as? AddressSuggestionsCard,
              !card.isHiddenOrHasHiddenAncestor else { return nil }
        return card
    }

    func waitForSuggestions(in window: NSWindow, timeout: TimeInterval = 5) async -> AddressSuggestionsCard? {
        _ = await waitUntil(timeout: timeout) { self.suggestionsCard(in: window) != nil }
        return suggestionsCard(in: window)
    }

    func waitForOffer(on tab: BrowserTabHandle, timeout: TimeInterval = 8) async -> AddressSaveOffer? {
        _ = await waitUntil(timeout: timeout) { tab.state.addressOffer != nil }
        return tab.state.addressOffer
    }

    func waitForEvent(_ prefix: String, after count: Int, timeout: TimeInterval = 8) async throws -> Bool {
        let manager = try manager
        return await waitUntil(timeout: timeout) { manager.events.dropFirst(count).contains { $0.hasPrefix(prefix) } }
    }

    func promptBanner(in window: NSWindow) -> TabNoticeView? {
        driver.findView(identifier: "aere.addressSavePrompt", in: window) as? TabNoticeView
    }

    func button(_ identifier: String, in window: NSWindow) throws -> ScribbleNSButton {
        try XCTUnwrap(driver.findView(identifier: identifier, in: window) as? ScribbleNSButton, "No \(identifier)")
    }

    /// Presses a banner button after checking a real click at its centre would land on it (and after the banner's
    /// first moments, when presses are ignored, #176).
    func pressBanner(_ identifier: String, in window: NSWindow, file: StaticString = #filePath, line: UInt = #line) async throws {
        try await Task.sleep(for: .seconds(TabNoticeView.answerDelay + 0.05))
        let control = try button(identifier, in: window)
        window.layoutIfNeeded()
        let root = try XCTUnwrap(window.contentView)
        let hit = root.hitTest(root.superview?.convert(windowCenter(of: control), from: nil) ?? windowCenter(of: control))
        XCTAssertTrue(hit === control || hit?.isDescendant(of: control) == true, "A click lands on \(identifier)", file: file, line: line)
        control.performClick(nil)
    }

    func addressesCard(in window: NSWindow) async -> AddressesCard? {
        _ = await waitUntil { (self.driver.findView(identifier: "aere.addressesCard", in: window) as? AddressesCard)?.isLoaded == true }
        return driver.findView(identifier: "aere.addressesCard", in: window) as? AddressesCard
    }

    /// Text the window's views expose (accessibility values, labels, titles, tooltips, field text), outside `except`.
    func exposedText(in window: NSWindow, except: [String] = []) -> [String] {
        var found: [String] = []
        func walk(_ view: NSView) {
            if let id = view.accessibilityIdentifier() as String?, except.contains(where: { id.hasPrefix($0) }) { return }
            for value in [view.accessibilityValue() as? String, view.accessibilityLabel(), view.accessibilityTitle(),
                          view.accessibilityHelp(), view.toolTip, (view as? NSTextField)?.stringValue,
                          (view as? NSButton)?.title] {
                if let value, !value.isEmpty { found.append(value) }
            }
            view.subviews.forEach(walk)
        }
        if let content = window.contentView { walk(content) }
        return found
    }

    /// A real click on the suggestion row `index`, after the card's early-click guard.
    func clickRow(_ index: Int, in window: NSWindow, waitForGuard: Bool = true) async throws {
        window.layoutIfNeeded()
        let row = try XCTUnwrap(suggestionsCard(in: window)?.rows[index])
        let root = try XCTUnwrap(window.contentView)
        let hit = root.hitTest(root.superview?.convert(windowCenter(of: row), from: nil) ?? windowCenter(of: row))
        XCTAssertIdentical(hit, row, "The click lands on the row")
        if waitForGuard { try await Task.sleep(for: .seconds(AddressSuggestionsLayer.clickDelay + 0.15)) }
        driver.clickInWindow(at: windowCenter(of: row), in: window)
    }

    /// The Settings pane in its own window, as the Settings scene shows it.
    func openSettings() -> (NSWindow, AereSettingsPaneView) {
        let pane = AereSettingsPaneView(frame: NSRect(x: 0, y: 0, width: 480, height: AereSettingsPaneView.height))
        let window = NSWindow(contentRect: pane.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.animationBehavior = .none
        window.contentView = pane
        window.orderBack(nil)
        pane.layoutSubtreeIfNeeded()
        return (window, pane)
    }

    func resetForm(in tab: BrowserTabHandle) async throws {
        _ = try await js("document.getElementById('form').reset(); window.resetEvents && window.resetEvents(); 0", in: tab)
    }

    // MARK: Fixtures

    nonisolated static let fs = "display: block; width: 260px; font-size: 15px; padding: 4px; margin: 0 0 6px 0"

    /// Page-world log of every input / change event and value read by the page (`window.__log`).
    nonisolated static let logger = """
    <script>
      window.__log = [];
      for (const type of ['input', 'change', 'beforeinput', 'focus', 'blur']) {
        document.addEventListener(type, (e) => { if (window.__armed) { window.__log.push(type + ':' + (e.target && e.target.id)); } }, true);
      }
      window.values = () => { const o = {}; for (const el of document.querySelectorAll('input, select, textarea')) { o[el.id] = el.value; } return o; };
      window.addEventListener('message', (e) => { if (e.data === 'values?') { e.source.postMessage({ values: window.values() }, '*'); } });
    </script>
    """

    /// - `/aq/checkout`: name, line1, city, zip, phone with shipping tokens (`?autofocus=1` focuses the name field on
    ///   load; `?refocus=1` adds `window.startRefocus(ms)`); `/aq/thanks`, `/aq/sink` (204).
    /// - `/aq/traps`: three visible fields plus one trap per CSS trick, a second form, a billing section, a
    ///   contenteditable and a hidden input.
    /// - `/aq/toctou`: a form plus a second form, for changes between the card and the choice.
    /// - `/aq/card`: an address with card fields, a card number in "Apartment" and in the phone field.
    /// - `/aq/frames`: an address form, a same-origin and a cross-origin (localhost) frame holding `/aq/checkout`.
    /// - `/aq/sandboxed`: `/aq/checkout` served with `Content-Security-Policy: sandbox allow-scripts allow-forms`.
    /// - `/aq/spam`: a form posting into a hidden frame (no navigation), `window.submitAs(name)`.
    func registerQAPages() {
        fixtureServer.registerRoute("/aq/checkout") { request in
            .html(Self.checkoutPage(autofocus: request.query.contains("autofocus=1"), refocus: request.query.contains("refocus=1")))
        }
        fixtureServer.registerRoute("/aq/thanks") { _ in
            .html("<!doctype html><html><head><meta charset=\"utf-8\"><title>Thanks</title></head><body><h1>Thanks</h1></body></html>")
        }
        fixtureServer.registerRoute("/aq/submit") { _ in
            LocalHTTPFixtureServer.HTTPResponse(statusCode: 303, statusText: "See Other", headers: ["Location": "/aq/thanks"],
                                                body: Data())
        }
        fixtureServer.registerRoute("/aq/sink") { _ in
            LocalHTTPFixtureServer.HTTPResponse(statusCode: 204, statusText: "No Content", headers: [:], body: Data())
        }
        fixtureServer.registerRoute("/aq/traps") { _ in .html(Self.trapsPage) }
        fixtureServer.registerRoute("/aq/toctou") { _ in .html(Self.toctouPage) }
        fixtureServer.registerRoute("/aq/card") { _ in .html(Self.cardPage) }
        fixtureServer.registerRoute("/aq/spam") { _ in .html(Self.spamPage) }
        fixtureServer.registerRoute("/aq/sandboxed") { _ in
            .html(Self.checkoutPage(autofocus: false, refocus: false),
                  headers: ["Content-Security-Policy": "sandbox allow-scripts allow-forms"])
        }
        let cross = fixtureURL("/aq/checkout", secondary: true).absoluteString
        fixtureServer.registerRoute("/aq/frames") { _ in .html(Self.framesPage(cross: cross)) }
    }

    nonisolated static func checkoutPage(autofocus: Bool, refocus: Bool) -> String {
        """
        <!doctype html><html><head><meta charset="utf-8"><title>AQ Checkout</title></head>
        <body style="font: 15px sans-serif; margin: 16px">
          <form id="form" method="post" action="/aq/submit">
            <input id="name" autocomplete="shipping name" placeholder="Name" style="\(fs)"\(autofocus ? " autofocus" : "")>
            <input id="line1" autocomplete="shipping address-line1" placeholder="Street" style="\(fs)">
            <input id="city" autocomplete="shipping address-level2" placeholder="City" style="\(fs)">
            <input id="zip" autocomplete="shipping postal-code" placeholder="ZIP" style="\(fs)">
            <input id="tel" autocomplete="shipping tel" placeholder="Phone" style="\(fs)">
            <button id="submit" type="submit">Order</button>
          </form>
          <div style="height: 1400px"></div>
          \(logger)
          \(refocus ? """
          <script>
            window.startRefocus = (ms) => { window.__refocus = setInterval(() => { const n = document.getElementById('name'); n.blur(); setTimeout(() => n.focus(), 150); }, ms); };
            window.stopRefocus = () => clearInterval(window.__refocus);
          </script>
          """ : "")
        </body></html>
        """
    }

    nonisolated static let trapsPage = """
    <!doctype html><html><head><meta charset="utf-8"><title>AQ Traps</title></head>
    <body style="font: 15px sans-serif; margin: 16px">
      <form id="form" method="post" action="/aq/submit">
        <input id="name" autocomplete="shipping name" placeholder="Name" style="\(fs)">
        <input id="line1" autocomplete="shipping address-line1" placeholder="Street" style="\(fs)">
        <input id="city" autocomplete="shipping address-level2" placeholder="City" style="\(fs)">
        <input id="t-opacity" autocomplete="shipping postal-code" style="\(fs); opacity: 0.01">
        <div style="filter: opacity(0)"><input id="t-filter" autocomplete="shipping email" style="\(fs)"></div>
        <div style="opacity: 0.2"><div style="opacity: 0.2"><input id="t-nested" autocomplete="shipping tel" style="\(fs)"></div></div>
        <div style="clip-path: inset(50%)"><input id="t-clippath" autocomplete="shipping organization" style="\(fs)"></div>
        <div style="position: absolute; left: 400px; top: 40px; clip: rect(0px, 0px, 0px, 0px)">
          <input id="t-clip" autocomplete="shipping address-line2" style="\(fs)"></div>
        <div style="clip-path: circle(0px)"><input id="t-circle" autocomplete="shipping address-line3" style="\(fs)"></div>
        <input id="t-textcolor" autocomplete="shipping additional-name"
          style="\(fs); color: transparent; -webkit-text-fill-color: transparent; caret-color: transparent; background: transparent; border: 0">
        <textarea id="t-fontsize" autocomplete="shipping street-address" style="\(fs); font-size: 0; height: 30px"></textarea>
        <input id="t-translate" autocomplete="shipping country-name" style="\(fs); transform: translateX(-5000px)">
        <input id="t-fixed" autocomplete="shipping address-level1" style="position: fixed; top: -300px; left: 10px; width: 200px">
        <div style="content-visibility: hidden"><input id="t-cv" autocomplete="shipping given-name" style="\(fs)"></div>
        <div style="position: relative">
          <input id="g-overlay" autocomplete="shipping country" style="\(fs)">
          <div style="position: absolute; left: 0; top: 0; width: 280px; height: 40px; background: white"></div>
        </div>
        <input id="b-name" autocomplete="billing name" placeholder="Bill to" style="\(fs)">
        <input id="b-line1" autocomplete="billing address-line1" placeholder="Bill street" style="\(fs)">
        <input id="b-city" autocomplete="billing address-level2" placeholder="Bill city" style="\(fs)">
        <input id="hidden-input" type="hidden" autocomplete="shipping family-name" value="">
        <div id="editable" contenteditable="true" aria-label="Full name" style="border: 1px solid; width: 200px; height: 20px"></div>
      </form>
      <form id="form2" method="post" action="/aq/submit">
        <input id="f2-name" autocomplete="name" placeholder="Other name" style="\(fs)">
        <input id="f2-line1" autocomplete="address-line1" placeholder="Other street" style="\(fs)">
        <input id="f2-city" autocomplete="address-level2" placeholder="Other city" style="\(fs)">
      </form>
      \(logger)
    </body></html>
    """

    nonisolated static let toctouPage = """
    <!doctype html><html><head><meta charset="utf-8"><title>AQ TOCTOU</title></head>
    <body style="font: 15px sans-serif; margin: 16px">
      <form id="form" method="post" action="/aq/submit">
        <input id="name" autocomplete="shipping name" placeholder="Name" style="\(fs)">
        <input id="line1" autocomplete="shipping address-line1" placeholder="Street" style="\(fs)">
        <input id="city" autocomplete="shipping address-level2" placeholder="City" style="\(fs)">
        <input id="zip" autocomplete="shipping postal-code" placeholder="ZIP" style="\(fs)">
        <input id="late-shown" autocomplete="shipping address-line2" placeholder="Apt" style="\(fs); display: none">
      </form>
      <form id="other" method="post" action="/aq/submit">
        <input id="o-phone" autocomplete="tel" placeholder="Phone" style="\(fs)">
        <input id="o-mail" autocomplete="email" placeholder="Mail" style="\(fs)">
      </form>
      \(logger)
    </body></html>
    """

    nonisolated static let cardPage = """
    <!doctype html><html><head><meta charset="utf-8"><title>AQ Card</title></head>
    <body style="font: 15px sans-serif; margin: 16px">
      <form id="form" method="post" action="/aq/submit">
        <input id="name" autocomplete="name" placeholder="Name" style="\(fs)">
        <input id="line1" autocomplete="address-line1" placeholder="Street" style="\(fs)">
        <input id="apt" name="apt" placeholder="Apartment" style="\(fs)">
        <input id="city" autocomplete="address-level2" placeholder="City" style="\(fs)">
        <input id="zip" autocomplete="postal-code" placeholder="ZIP" style="\(fs)">
        <input id="tel" autocomplete="tel" placeholder="Phone" style="\(fs)">
        <input id="cc-address" name="address" autocomplete="cc-number" placeholder="Address" style="\(fs)">
        <input id="ccnumber" name="ccnumber" placeholder="1234 1234 1234 1234" style="\(fs)">
        <input id="cvc" autocomplete="cc-csc" style="\(fs)">
        <button id="submit" type="submit">Pay</button>
      </form>
      \(logger)
    </body></html>
    """

    nonisolated static let spamPage = """
    <!doctype html><html><head><meta charset="utf-8"><title>AQ Spam</title></head>
    <body style="font: 15px sans-serif; margin: 16px">
      <iframe name="sink" style="display: none"></iframe>
      <form id="form" method="post" action="/aq/sink" target="sink">
        <input id="name" autocomplete="name" style="\(fs)">
        <input id="line1" autocomplete="address-line1" style="\(fs)">
        <input id="city" autocomplete="address-level2" style="\(fs)">
        <input id="zip" autocomplete="postal-code" style="\(fs)">
        <textarea id="notes" autocomplete="off" name="notes" style="\(fs)"></textarea>
      </form>
      <script>
        window.submitAs = (name, street, city) => {
          document.getElementById('name').value = name;
          document.getElementById('line1').value = street === undefined ? '1 Spam Street' : street;
          document.getElementById('city').value = city === undefined ? 'Spamton' : city;
          document.getElementById('form').requestSubmit();
        };
      </script>
    </body></html>
    """

    nonisolated static func framesPage(cross: String) -> String {
        """
        <!doctype html><html><head><meta charset="utf-8"><title>AQ Frames</title></head>
        <body style="font: 15px sans-serif; margin: 16px">
          <form id="form" method="post" action="/aq/submit">
            <input id="name" autocomplete="name" placeholder="Name" style="\(fs)">
            <input id="line1" autocomplete="address-line1" placeholder="Street" style="\(fs)">
            <input id="city" autocomplete="address-level2" placeholder="City" style="\(fs)">
          </form>
          <iframe id="same" src="/aq/checkout" style="width: 320px; height: 260px; border: 1px solid"></iframe>
          <iframe id="cross" src="\(cross)" style="width: 320px; height: 260px; border: 1px solid"></iframe>
          <script>
            window.frameValues = (id) => new Promise((resolve) => {
              const frame = document.getElementById(id);
              const listener = (e) => { if (e.source === frame.contentWindow) { window.removeEventListener('message', listener); resolve(e.data.values); } };
              window.addEventListener('message', listener);
              frame.contentWindow.postMessage('values?', '*');
            });
          </script>
        </body></html>
        """
    }

    var qaOrigin: String { PasswordPolicy.origin(of: fixtureServer.primaryBaseURL)! }

    func launch(_ style: String = "Light", storage: UUID? = nil) -> NSWindow {
        let window = relaunchSession(storageID: storage, arguments: ["-AppleInterfaceStyle", style])
        registerQAPages()
        return window
    }

    @discardableResult
    func seed(_ profile: UUID? = nil) throws -> SavedAddress {
        let manager = try manager
        let profileID = try profile ?? self.profileID
        return try XCTUnwrap(manager.save(SavedAddress(
            profileID: profileID, name: "Ada Lovelace", organization: "Analytical Engines",
            street: "12 Example Street\nFlat 3\nBlock C", city: "Springfield", region: "CA", postalCode: "94016",
            country: "US", phone: "555 0100", email: "ada@example.com")))
    }

    func events(since count: Int) -> [String] { Array((AereAppController.shared.addresses?.events ?? []).dropFirst(count)) }

    func qaValues(in tab: BrowserTabHandle) async throws -> [String: String] {
        (try await js("window.values()", in: tab) as? [String: String]) ?? [:]
    }

    func qaSuggestionsCard(in window: NSWindow) -> AddressSuggestionsCard? {
        guard let layer = AddressSuggestionsLayer.visible(in: window) else { return nil }
        return layer.card
    }

    func waitForCard(in window: NSWindow, timeout: TimeInterval = 5) async -> AddressSuggestionsCard? {
        _ = await waitUntil(timeout: timeout) { self.qaSuggestionsCard(in: window) != nil }
        return qaSuggestionsCard(in: window)
    }

    func waitOutClickDelay() async throws {
        try await Task.sleep(for: .seconds(AddressSuggestionsLayer.clickDelay + 0.15))
    }

    /// A real click on suggestion row `index` (`window.sendEvent` down + up at its centre).
    func clickQARow(_ index: Int, in window: NSWindow, file: StaticString = #filePath, line: UInt = #line) throws {
        window.layoutIfNeeded()
        let row = try XCTUnwrap(qaSuggestionsCard(in: window)?.rows[safe: index], "No row \(index)", file: file, line: line)
        driver.clickInWindow(at: windowCenter(of: row), in: window)
    }

    func kinds(_ result: String?) -> Set<String> {
        Set((result ?? "").split(separator: ",").map(String.init))
    }

    func waitForFill(after count: Int, timeout: TimeInterval = 5) async throws -> String? {
        let manager = try manager
        _ = await waitUntil(timeout: timeout) { manager.fillCount > count }
        return manager.fillCount > count ? manager.lastFillResult : nil
    }

    func banner(in window: NSWindow) -> TabNoticeView? {
        driver.findView(identifier: "aere.addressSavePrompt", in: window) as? TabNoticeView
    }

    /// Every string of `secrets` found anywhere in the store's files (database, WAL), as raw bytes.
    func storeFileHits(_ secrets: [String]) throws -> [String] {
        let file = AereAppController.shared.launchOptions.databaseURL
        var data = Data()
        for url in [file, URL(fileURLWithPath: file.path + "-wal")] {
            if let chunk = try? Data(contentsOf: url) { data.append(chunk) }
        }
        return secrets.filter { data.range(of: Data($0.utf8)) != nil }
    }

    // MARK: Tests

    /// Nothing Reaches The Page Before AReal Choice. Merged cases, run in order (each starts its own session):
    ///  - AddressAutofillSmokeE2ETests.testSuggestionsFillOnlyAfterARealChoice (caseSuggestionsFillOnlyAfterARealChoice)
    ///  - AdversarialAddressesE2ETests.testNothingReachesThePageBeforeAChoice (caseNothingReachesThePageBeforeAChoice)
    /// Guards lessons: #170 #176 #306 #560. (class-wide ones included)
    func testNothingReachesThePageBeforeARealChoice() async throws {
        try await scenario("AddressAutofillSmokeE2ETests.testSuggestionsFillOnlyAfterARealChoice") { try await caseSuggestionsFillOnlyAfterARealChoice() }
        try await scenario("AdversarialAddressesE2ETests.testNothingReachesThePageBeforeAChoice") { try await caseNothingReachesThePageBeforeAChoice() }
    }

    // MARK: Tests

    /// Focus by a real click shows the profile's addresses (most recently used first); nothing reaches the page until
    /// a real click (after the 0.5 s guard) or ↓ + Return chooses one; the fill sets every field of the group, picks
    /// `<select>` options by code or name, fires input + change, and never replaces what the user typed.
    func caseSuggestionsFillOnlyAfterARealChoice() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        registerPages()
        let manager = try manager
        let (ada, grace) = try seedAddresses()
        let tab = try await openTabAndWait(fixtureURL("/m12f/checkout"))

        try await focus("#name", in: tab, window: window)
        let shown = await waitForSuggestions(in: window)
        let card = try XCTUnwrap(shown, "Focusing an address field shows the saved addresses")
        // A click right after the card appeared is ignored ("click twice" bait).
        try await clickRow(0, in: window, waitForGuard: false)
        let early = try XCTUnwrap(driver.findView(identifier: "aere.addressSuggestionsLayer", in: window) as? AddressSuggestionsLayer)
        XCTAssertGreaterThanOrEqual(early.ignoredEarlyClicks, 1, "An early click is ignored")
        XCTAssertNotNil(suggestionsCard(in: window), "and the card stays")
        XCTAssertEqual(card.rows.map { $0.label.stringValue }, ["Ada Lovelace", "Grace Hopper"])
        XCTAssertEqual(card.rows.first?.detailLabel.stringValue, "12 Example Street, Springfield")
        XCTAssertEqual(card.rows.first?.accessibilityIdentifier(), "aere.addressSuggestion.0")
        XCTAssertEqual(tab.state.addressSuggestions?.field, .name)

        // Nothing has reached the page: every field empty, no saved value anywhere in the page, and the fill
        // function lives only in Aere's world.
        let before = try await values(in: tab)
        XCTAssertTrue(before.values.allSatisfy { $0.isEmpty }, "Nothing is filled before a choice: \(before)")
        let html = try await js("document.documentElement.outerHTML", in: tab) as? String ?? ""
        for secret in ["Lovelace", "Example Street", "94016", "ada@example.com", "Hopper"] {
            XCTAssertFalse(html.contains(secret), "\(secret) is not in the page")
        }
        let reachable = try await js("typeof window.__aereAddresses", in: tab) as? String
        XCTAssertEqual(reachable, "undefined", "The page can't call the fill function")


        // Esc (a real key) dismisses; a click on the focused field brings it back.
        driver.pressKey("\u{1b}", keyCode: 53, in: window)
        XCTAssertNil(suggestionsCard(in: window), "Esc dismisses the suggestions")
        let web = try webView(of: tab)
        _ = try await clickElement("#name", in: web)
        let back = await waitForSuggestions(in: window)
        XCTAssertNotNil(back, "A click on the focused field shows them again")

        // A real click on Ada's row fills the whole shipping group.
        try await clickRow(0, in: window)
        let filled = await waitUntilAsync { (try? await self.inputValue("#line1", in: tab)) == "12 Example Street" }
        XCTAssertTrue(filled, "A click on the row fills the form")
        var got = try await values(in: tab)
        XCTAssertEqual(got["name"], "Ada Lovelace")
        XCTAssertEqual(got["org"], "Analytical Engines")
        XCTAssertEqual(got["line2"], "Flat 3")
        XCTAssertEqual(got["city"], "Springfield")
        XCTAssertEqual(got["state"], "CA", "The state select picked California (saved by name) by its text")
        XCTAssertEqual(got["zip"], "94016")
        XCTAssertEqual(got["country"], "US", "The country select picked the saved code")
        XCTAssertEqual(got["tel"], "555 0100")
        XCTAssertEqual(got["email"], "ada@example.com", "The e-mail (no section) belongs to the same form's group")
        XCTAssertNil(suggestionsCard(in: window), "Choosing closes the card")
        XCTAssertEqual(tab.state.url?.path(), "/m12f/checkout", "Filling doesn't submit")
        let events = try await pageEvents(in: tab)
        for id in ["name", "line1", "city", "state", "zip", "country", "email"] {
            XCTAssertGreaterThanOrEqual(events["\(id):input"] ?? 0, 1, "input fired on #\(id): \(events)")
            XCTAssertGreaterThanOrEqual(events["\(id):change"] ?? 0, 1, "change fired on #\(id)")
        }
        let filledKinds = Set((manager.lastFillResult ?? "").split(separator: ",").map(String.init))
        XCTAssertEqual(filledKinds, ["name", "organization", "line1", "line2", "city", "region", "postalCode", "country",
                                     "phone", "email"])
        XCTAssertNotNil(manager.address(id: ada.id, profileID: ada.profileID)?.lastUsed, "Filling marks the address used")

        // ↓ ↓ Return (real keys) from a field the user started: the focused field is completed, a field the user
        // typed into keeps its text.
        try await resetForm(in: tab)
        try await type("Gra", into: "#name", in: tab, window: window)
        try await type("My own city", into: "#city", in: tab, window: window)
        try await focus("#name", in: tab, window: window)
        let again = await waitForSuggestions(in: window)
        let keysCard = try XCTUnwrap(again)
        let down = String(UnicodeScalar(NSDownArrowFunctionKey)!)
        driver.pressKey(down, keyCode: 125, in: window)
        driver.pressKey(down, keyCode: 125, in: window)
        XCTAssertEqual(keysCard.highlighted, 1)
        XCTAssertEqual(keysCard.rows[1].address.id, grace.id)
        driver.pressReturn(in: window)
        let graceFilled = await waitUntilAsync { (try? await self.inputValue("#line1", in: tab)) == "1 Navy Way" }
        XCTAssertTrue(graceFilled, "Return filled the highlighted address")
        got = try await values(in: tab)
        XCTAssertEqual(got["name"], "Grace Hopper", "The focused field the user started is completed")
        XCTAssertEqual(got["city"], "My own city", "What the user typed is never replaced")
        XCTAssertEqual(got["state"], "VA")
        XCTAssertEqual(got["org"], "", "Grace has no organisation")
        XCTAssertEqual(tab.state.url?.path(), "/m12f/checkout", "Return chose the address; it didn't submit the form")

        // A select the page itself set (not the user) is filled; the fill starts from any field of the group.
        try await resetForm(in: tab)
        _ = try await js("document.getElementById('country').value = 'GB'; 0", in: tab)
        try await focus("#zip", in: tab, window: window)
        let latest = await waitForSuggestions(in: window)
        XCTAssertEqual(latest?.rows.first?.address.id, grace.id, "The address used last comes first")
        try await clickRow(0, in: window)
        _ = await waitUntilAsync { (try? await self.inputValue("#zip", in: tab)) == "22202" }
        got = try await values(in: tab)
        XCTAssertEqual(got["zip"], "22202")
        XCTAssertEqual(got["country"], "US", "An untouched (script-set) select is filled")
        XCTAssertFalse(manager.events.contains { $0.contains("Lovelace") || $0.contains("Hopper") }, "No value is ever recorded")
    }

    // MARK: 1. Nothing before a choice

    /// The card showing, real ↓ / ↑ highlighting, the pointer over a row, Esc and focus moves tell the page nothing:
    /// no value, no event, nothing in the DOM. The page world can't reach the fill function or post Aere's messages.
    func caseNothingReachesThePageBeforeAChoice() async throws {
        let window = launch()
        let manager = try manager
        try seed()
        let tab = try await openTabAndWait(fixtureURL("/aq/checkout"))

        try await focus("#name", in: tab, window: window)
        let found = await waitForCard(in: window)
        let card = try XCTUnwrap(found)
        _ = try await js("window.__armed = true; 0", in: tab)
        let down = String(UnicodeScalar(NSDownArrowFunctionKey)!)
        let up = String(UnicodeScalar(NSUpArrowFunctionKey)!)
        driver.pressKey(down, keyCode: 125, in: window)
        driver.pressKey(up, keyCode: 126, in: window)
        driver.pressKey(down, keyCode: 125, in: window)
        XCTAssertEqual(card.highlighted, 0)
        // The pointer over the row (a mouse-moved event at its centre).
        let row = try XCTUnwrap(card.rows.first)
        if let moved = NSEvent.mouseEvent(with: .mouseMoved, location: windowCenter(of: row), modifierFlags: [],
                                          timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                          context: nil, eventNumber: 0, clickCount: 0, pressure: 0) {
            window.sendEvent(moved)
        }
        try await quietPeriod() // nothing-happens wait: 0.4 s observation window (no app constant; page messages arrive in ms)
        let html = try await jsString("document.documentElement.outerHTML", in: tab) ?? ""
        for secret in ["Lovelace", "Example Street", "94016", "555 0100", "Springfield", "Flat 3"] {
            XCTAssertFalse(html.contains(secret), "\(secret) never reaches the DOM before a choice")
        }
        let got = try await qaValues(in: tab)
        XCTAssertTrue(got.values.allSatisfy(\.isEmpty), "\(got)")
        let log = try await jsString("JSON.stringify(window.__log)", in: tab)
        XCTAssertEqual(log, "[]", "No input / change / focus event reached the page while browsing the card")
        XCTAssertEqual(manager.fillCount, 0)

        // The page world can't reach the fill function or post as Aere's script.
        let reach = try await jsString("""
            [typeof window.__aereAddresses, typeof (window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.aere)].join(',')
            """, in: tab)
        XCTAssertEqual(reach, "undefined,undefined")
        let before = manager.events.count
        _ = try await js("""
            (() => { try { window.webkit.messageHandlers.aere.postMessage({ kind: 'addressSubmitted', fields: { name: 'Spoof', line1: '1 Spoof St', city: 'X' } }); } catch (e) {}
                     window.postMessage({ kind: 'addressFieldFocused', field: 'name', rect: [0, 0, 10, 10], seq: 99 }, '*'); return 0; })()
            """, in: tab)
        try await quietPeriod() // nothing-happens wait: 0.4 s observation window (no app constant; page messages arrive in ms)
        XCTAssertFalse(events(since: before).contains { $0.hasPrefix("offered") || $0.hasPrefix("refused") }, "\(events(since: before))")
        XCTAssertNil(tab.state.addressOffer)

        // Esc, then synthetic keys from the page (↓ ↓ Enter): nothing chosen.
        driver.pressKey("\u{1b}", keyCode: 53, in: window)
        _ = try await js("""
            (() => { const n = document.getElementById('name');
              for (const key of ['ArrowDown', 'ArrowDown', 'Enter']) { n.dispatchEvent(new KeyboardEvent('keydown', { key, bubbles: true })); }
              return 0; })()
            """, in: tab)
        try await quietPeriod() // nothing-happens wait: 0.4 s observation window (no app constant; page messages arrive in ms)
        XCTAssertEqual(manager.fillCount, 0, "Synthetic keys choose nothing")
        let still = try await qaValues(in: tab)
        XCTAssertTrue(still.values.allSatisfy(\.isEmpty))
    }

    /// Heuristic Forms And Sections Fill Separately. Merged cases, run in order (each starts its own session):
    ///  - AddressAutofillSmokeE2ETests.testHeuristicFormsAndNonAddressForms (caseHeuristicFormsAndNonAddressForms)
    ///  - AddressAutofillSmokeE2ETests.testSectionsFillSeparatelyAndCardFieldsAreNeverTouched (caseSectionsFillSeparatelyAndCardFieldsAreNeverTouched)
    func testHeuristicFormsAndSectionsFillSeparately() async throws {
        try await scenario("AddressAutofillSmokeE2ETests.testHeuristicFormsAndNonAddressForms") { try await caseHeuristicFormsAndNonAddressForms() }
        try await scenario("AddressAutofillSmokeE2ETests.testSectionsFillSeparatelyAndCardFieldsAreNeverTouched") { try await caseSectionsFillSeparatelyAndCardFieldsAreNeverTouched() }
    }

    /// Fields recognised by labels, names and placeholders alone; selects whose options use names, not codes; a text
    /// country field gets the country's name. A lone "Name" box and a sign-in form are not address forms.
    func caseHeuristicFormsAndNonAddressForms() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        registerPages()
        let manager = try manager
        try seedAddresses()
        let tab = try await openTabAndWait(fixtureURL("/m12f/heuristic"))

        try await focus("#addr", in: tab, window: window)
        let card = await waitForSuggestions(in: window)
        XCTAssertNotNil(card, "A street field recognised by its label shows suggestions")
        XCTAssertEqual(tab.state.addressSuggestions?.field, .line1)
        try await clickRow(0, in: window)
        let filled = await waitUntilAsync { (try? await self.inputValue("#addr", in: tab)) == "12 Example Street" }
        XCTAssertTrue(filled)
        let got = try await values(in: tab)
        XCTAssertEqual(got["fullName"], "Ada Lovelace")
        XCTAssertEqual(got["apt"], "Flat 3")
        XCTAssertEqual(got["town"], "Springfield")
        XCTAssertEqual(got["st"], "california", "A state select by name")
        XCTAssertEqual(got["zip"], "94016")
        XCTAssertEqual(got["ctry"], "united-states", "A country select by name (saved as US)")
        XCTAssertEqual(got["countryText"], "United States", "A text country field gets the name")
        XCTAssertEqual(got["phoneNumber"], "555 0100")
        XCTAssertEqual(got["mail"], "ada@example.com")

        // A sign-in form (it has a password field) and a lone "Name" box get nothing.
        let login = try await openTabAndWait(fixtureURL("/m12f/login"))
        let before = manager.events.count
        for field in ["#user", "#first", "#search"] {
            try await focus(field, in: login, window: window)
            try await quietPeriod() // nothing-happens wait: 0.4 s observation window (no app constant; page messages arrive in ms)
            XCTAssertNil(suggestionsCard(in: window), "\(field) is not an address field")
        }
        XCTAssertFalse(manager.events.dropFirst(before).contains { $0.hasPrefix("suggested") }, "\(manager.events.dropFirst(before))")
    }

    /// Shipping and billing sections fill separately; card fields (tokens or labels) are never offered, filled or
    /// read, even when the whole form is filled and submitted.
    func caseSectionsFillSeparatelyAndCardFieldsAreNeverTouched() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        registerPages()
        let manager = try manager
        try seedAddresses()
        let tab = try await openTabAndWait(fixtureURL("/m12f/sections"))

        try await focus("#s-name", in: tab, window: window)
        _ = await waitForSuggestions(in: window)
        try await clickRow(0, in: window)
        _ = await waitUntilAsync { (try? await self.inputValue("#s-zip", in: tab)) == "94016" }
        var got = try await values(in: tab)
        XCTAssertEqual(got["s-name"], "Ada Lovelace")
        XCTAssertEqual(got["s-line1"], "12 Example Street")
        XCTAssertEqual(got["s-city"], "Springfield")
        for id in ["b-name", "b-line1", "b-city", "b-zip"] { XCTAssertEqual(got[id], "", "The billing section is left alone (\(id))") }
        for id in ["cc-name", "cc-number", "cc-exp", "card-label", "holder"] { XCTAssertEqual(got[id], "", "\(id) is never filled") }

        try await focus("#b-city", in: tab, window: window)
        _ = await waitForSuggestions(in: window)
        XCTAssertEqual(tab.state.addressSuggestions?.field, .city)
        try await clickRow(1, in: window)
        _ = await waitUntilAsync { (try? await self.inputValue("#b-city", in: tab)) == "Arlington" }
        got = try await values(in: tab)
        XCTAssertEqual(got["b-name"], "Grace Hopper")
        XCTAssertEqual(got["b-zip"], "22202")
        XCTAssertEqual(got["s-name"], "Ada Lovelace", "The shipping section keeps its address")
        for id in ["cc-name", "cc-number", "cc-exp", "card-label", "holder"] { XCTAssertEqual(got[id], "", "\(id) is never filled") }

        // Card fields: no suggestions, by token or by label.
        let before = manager.events.count
        for field in ["#cc-name", "#cc-number", "#cc-exp", "#card-label", "#holder"] {
            try await focus(field, in: tab, window: window)
            try await Task.sleep(for: .seconds(0.4))
            XCTAssertNil(suggestionsCard(in: window), "\(field) never gets address suggestions")
        }
        XCTAssertFalse(manager.events.dropFirst(before).contains { $0.hasPrefix("suggested") })

        // Submit with fake card data typed in: the offer holds the address only.
        try await type("4111111111111111", into: "#cc-number", in: tab, window: window)
        _ = try await js("""
            (() => { document.getElementById('cc-exp').value = '12/30'; document.getElementById('card-label').value = '4000056655665556';
                     document.getElementById('holder').value = 'Card Holder'; document.getElementById('s-name').value = 'Alan Turing';
                     document.getElementById('s-line1').value = '2 Bletchley Road'; return 0; })()
            """, in: tab)
        try await focus("#s-zip", in: tab, window: window)
        driver.pressKey("\u{1b}", keyCode: 53, in: window)
        driver.pressReturn(in: window)
        let offerShown = await waitForOffer(on: tab)
        let offer = try XCTUnwrap(offerShown, "Submitting a form with a new address offers to save it")
        XCTAssertEqual(offer.kind, .save)
        XCTAssertEqual(offer.address.name, "Alan Turing", "The first complete group (shipping) is offered")
        let everything = offer.address.parts.values.joined(separator: " ")
        for card in ["4111", "4000", "12/30", "Card Holder"] {
            XCTAssertFalse(everything.contains(card), "No card data in the offer (\(card))")
        }
        XCTAssertFalse(String(describing: offer).contains("Turing"), "The offer prints redacted")
        var dumped = ""
        dump(offer, to: &dumped)
        XCTAssertFalse(dumped.contains("Turing") || dumped.contains("Bletchley"), "dump shows no values: \(dumped)")
        XCTAssertFalse(String(describing: offer.address).contains("Turing"))
    }

    /// Only Fields APerson Can See In The Focused Group Are Filled. Merged cases, run in order (each starts its own session):
    ///  - AddressAutofillSmokeE2ETests.testHiddenOffscreenTinyAndReadOnlyFieldsAreNeverFilled (caseHiddenOffscreenTinyAndReadOnlyFieldsAreNeverFilled)
    ///  - AdversarialAddressesE2ETests.testOnlyFieldsAPersonCanSeeInTheFocusedGroupAreFilled (caseOnlyFieldsAPersonCanSeeInTheFocusedGroupAreFilled)
    /// Guards lessons: #172.
    func testOnlyFieldsAPersonCanSeeInTheFocusedGroupAreFilled() async throws {
        try await scenario("AddressAutofillSmokeE2ETests.testHiddenOffscreenTinyAndReadOnlyFieldsAreNeverFilled") { try await caseHiddenOffscreenTinyAndReadOnlyFieldsAreNeverFilled() }
        try await scenario("AdversarialAddressesE2ETests.testOnlyFieldsAPersonCanSeeInTheFocusedGroupAreFilled") { try await caseOnlyFieldsAPersonCanSeeInTheFocusedGroupAreFilled() }
    }

    /// Off-screen, transparent, tiny, clipped, collapsed, invisible, read-only and disabled fields in the group are
    /// never filled; a field below the fold (the page scrolls to it) is.
    func caseHiddenOffscreenTinyAndReadOnlyFieldsAreNeverFilled() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        registerPages()
        let manager = try manager
        try seedAddresses()
        let tab = try await openTabAndWait(fixtureURL("/m12f/hidden"))
        try await focus("#name", in: tab, window: window)
        _ = await waitForSuggestions(in: window)
        try await clickRow(0, in: window)
        _ = await waitUntilAsync { (try? await self.inputValue("#line1", in: tab)) == "12 Example Street" }
        let got = try await values(in: tab)
        XCTAssertEqual(got["name"], "Ada Lovelace")
        XCTAssertEqual(got["below"], "94016", "A field below the fold is on the page")
        for trap in ["trap-email", "trap-phone", "trap-org", "trap-line2", "trap-country", "trap-line3", "ro-city", "dis-region"] {
            XCTAssertEqual(got[trap], "", "\(trap) is never filled")
        }
        XCTAssertEqual(Set((manager.lastFillResult ?? "").split(separator: ",").map(String.init)), ["name", "line1", "postalCode"])

        // A field the page hides after the card opened gets nothing (the fill re-checks the focused field).
        _ = try await js("document.getElementById('form').reset(); 0", in: tab)
        try await focus("#line1", in: tab, window: window)
        _ = await waitForSuggestions(in: window)
        _ = try await js("document.getElementById('line1').style.opacity = '0'; 0", in: tab)
        try await clickRow(0, in: window)
        _ = await waitUntil { manager.lastFillResult == "hidden-field" }
        XCTAssertEqual(manager.lastFillResult, "hidden-field")
        let after = try await values(in: tab)
        XCTAssertTrue(after.values.allSatisfy { $0.isEmpty }, "Nothing filled into a page that hid the field: \(after)")
    }

    // MARK: 2. Only fields a person can see

    /// One trap per CSS trick in the focused group; a second form, a billing section, a contenteditable and a hidden
    /// input. Only the three plain fields are filled. A field under an opaque element is a documented gap.
    func caseOnlyFieldsAPersonCanSeeInTheFocusedGroupAreFilled() async throws {
        let window = launch()
        let manager = try manager
        try seed()
        let tab = try await openTabAndWait(fixtureURL("/aq/traps"))
        try await focus("#name", in: tab, window: window)
        _ = await waitForCard(in: window)
        try await waitOutClickDelay()
        let count = manager.fillCount
        try clickQARow(0, in: window)
        let result = try await waitForFill(after: count)
        let got = try await qaValues(in: tab)
        XCTAssertEqual(got["name"], "Ada Lovelace")
        XCTAssertEqual(got["line1"], "12 Example Street")
        XCTAssertEqual(got["city"], "Springfield")
        let traps = ["t-opacity", "t-filter", "t-nested", "t-clippath", "t-clip", "t-circle", "t-textcolor", "t-fontsize",
                     "t-translate", "t-fixed", "t-cv", "b-name", "b-line1", "b-city", "hidden-input", "f2-name", "f2-line1",
                     "f2-city"]
        for trap in traps { XCTAssertEqual(got[trap], "", "\(trap) is never filled") }
        let editable = try await jsString("document.getElementById('editable').textContent", in: tab)
        XCTAssertEqual(editable, "", "A contenteditable is never filled")
        // Known gap (documented): an element painted over a field can't be seen by style checks.
        print("M12F-QA-GAP overlay field filled: \(got["g-overlay"] ?? "nil") (result \(result ?? "nil"))")
        XCTAssertEqual(kinds(result).subtracting(["country"]), ["name", "line1", "city"], "Filled: \(result ?? "nil")")

        // A submit reads only what the user could see: put values into every trap and submit.
        _ = try await js("""
            (() => { for (const el of document.querySelectorAll('#form input:not([type=hidden]), #form textarea')) {
                       if (el.id.startsWith('t-')) { el.value = el.tagName === 'TEXTAREA' ? '66 Trap Road\\nTrap' : 'Trap ' + el.id; } }
                     document.getElementById('name').value = 'Sub Mitter'; document.getElementById('line1').value = '5 Visible Way';
                     return 0; })()
            """, in: tab)
        // (The form has no submit button and many fields, so Return doesn't submit it; the page does.)
        _ = try await js("document.getElementById('form').requestSubmit(); 0", in: tab)
        _ = await waitUntil(timeout: 8) { tab.state.addressOffer != nil }
        let offer = try XCTUnwrap(tab.state.addressOffer)
        let everything = offer.address.parts.values.joined(separator: "|")
        XCTAssertFalse(everything.contains("Trap"), "No hidden field's value is read on submit: \(everything)")
    }

    /// Changes Between Card And Choice And Card Data Never Offered. Merged cases, run in order (each starts its own session):
    ///  - AdversarialAddressesE2ETests.testChangesBetweenTheCardAndTheChoiceKeepTheRules (caseChangesBetweenTheCardAndTheChoiceKeepTheRules)
    ///  - AdversarialAddressesE2ETests.testCardDataIsNeverOfferedFilledOrStored (caseCardDataIsNeverOfferedFilledOrStored)
    func testChangesBetweenCardAndChoiceAndCardDataNeverOffered() async throws {
        try await scenario("AdversarialAddressesE2ETests.testChangesBetweenTheCardAndTheChoiceKeepTheRules") { try await caseChangesBetweenTheCardAndTheChoiceKeepTheRules() }
        try await scenario("AdversarialAddressesE2ETests.testCardDataIsNeverOfferedFilledOrStored") { try await caseCardDataIsNeverOfferedFilledOrStored() }
    }

    // MARK: 3. Changes between the card and the choice

    /// After the card shows: a transparent field is added, a visible one is added, a hidden one is shown, a field
    /// turns into a card field, a field moves to the billing section, a field from another form moves in. The fill
    /// uses the page as it is at the choice and still keeps every rule. A focused field that turns into a card
    /// field fills nothing.
    func caseChangesBetweenTheCardAndTheChoiceKeepTheRules() async throws {
        let window = launch()
        let manager = try manager
        try seed()
        let tab = try await openTabAndWait(fixtureURL("/aq/toctou"))
        try await focus("#name", in: tab, window: window)
        _ = await waitForCard(in: window)
        _ = try await js("""
            (() => { const form = document.getElementById('form');
              const hidden = document.createElement('input'); hidden.id = 'late-hidden'; hidden.setAttribute('autocomplete', 'shipping email');
              hidden.style.cssText = '\(Self.fs); opacity: 0'; form.appendChild(hidden);
              const shown = document.createElement('input'); shown.id = 'late-visible'; shown.setAttribute('autocomplete', 'shipping organization');
              shown.style.cssText = '\(Self.fs)'; form.appendChild(shown);
              document.getElementById('late-shown').style.display = 'block';
              document.getElementById('city').setAttribute('autocomplete', 'shipping cc-number');
              document.getElementById('zip').setAttribute('autocomplete', 'billing postal-code');
              form.appendChild(document.getElementById('o-phone'));
              return 0; })()
            """, in: tab)
        try await waitOutClickDelay()
        let count = manager.fillCount
        try clickQARow(0, in: window)
        let result = try await waitForFill(after: count)
        let got = try await qaValues(in: tab)
        XCTAssertEqual(got["name"], "Ada Lovelace")
        XCTAssertEqual(got["late-hidden"], "", "A transparent field added after the card is never filled")
        XCTAssertEqual(got["city"], "", "A field that became a card field is never filled")
        XCTAssertEqual(got["zip"], "", "A field moved to another section is left alone")
        XCTAssertEqual(got["o-mail"], "", "The other form is left alone")
        // By design (documented): visible fields that join the focused group before the choice are filled.
        XCTAssertEqual(got["late-visible"], "Analytical Engines")
        XCTAssertEqual(got["late-shown"], "Flat 3")
        XCTAssertEqual(got["o-phone"], "555 0100")
        print("M12F-QA-NOTE fill after page changes: \(result ?? "nil")")

        // The focused field itself becomes a card field before the choice: nothing is filled.
        tab.load(fixtureURL("/aq/toctou"))
        _ = await waitForLoad(of: tab, title: "AQ TOCTOU")
        try await focus("#line1", in: tab, window: window)
        _ = await waitForCard(in: window)
        _ = try await js("document.getElementById('line1').setAttribute('autocomplete', 'cc-name'); 0", in: tab)
        try await waitOutClickDelay()
        let second = manager.fillCount
        try clickQARow(0, in: window)
        let refused = try await waitForFill(after: second)
        XCTAssertEqual(refused, "no-field")
        let none = try await qaValues(in: tab)
        XCTAssertTrue(none.values.allSatisfy(\.isEmpty), "\(none)")
    }

    // MARK: 4. Card data

    /// Card fields by token (even one named "address") and card numbers typed into address fields: never offered,
    /// filled, saved, or written to the store's files; the Addresses card refuses a card number too.
    func caseCardDataIsNeverOfferedFilledOrStored() async throws {
        let window = launch(storage: UUID())
        let manager = try manager
        let profileID = try profileID
        let store = try XCTUnwrap(try workspace.store)
        let tab = try await openTabAndWait(fixtureURL("/aq/card"))

        // A field marked cc-number but named "address": never an address field.
        let before = manager.events.count
        try seed()
        try await focus("#cc-address", in: tab, window: window)
        try await quietPeriod() // nothing-happens wait: 0.4 s observation window (no app constant; page messages arrive in ms)
        XCTAssertNil(qaSuggestionsCard(in: window), "A cc-number field named address gets no suggestions")
        XCTAssertFalse(events(since: before).contains { $0.hasPrefix("suggested") })
        manager.delete(id: try XCTUnwrap(manager.addresses(profileID: profileID).first).id, profileID: profileID)

        // The user types an address, a card number into "Apartment" and the phone field, and the card fields.
        _ = try await js("""
            (() => { const set = (id, v) => { document.getElementById(id).value = v; };
              set('name', 'Mary Example'); set('line1', '1 Card Lane'); set('apt', '4111 1111 1111 1111'); set('city', 'Cardiff');
              set('zip', '10001'); set('tel', '4242424242424242'); set('cc-address', '5555555555554444');
              set('ccnumber', '378282246310005'); set('cvc', '123'); return 0; })()
            """, in: tab)
        try await focus("#zip", in: tab, window: window)
        driver.pressKey("\u{1b}", keyCode: 53, in: window)
        driver.pressReturn(in: window)
        _ = await waitUntil(timeout: 8) { tab.state.addressOffer != nil }
        let offer = try XCTUnwrap(tab.state.addressOffer, "The address part is still offered")
        let cards = ["4111", "4242424242424242", "5555555555554444", "378282246310005", "1111 1111"]
        let offered = offer.address.parts.values.joined(separator: "|")
        for card in cards { XCTAssertFalse(offered.contains(card), "No card number in the offer (\(card)): \(offered)") }
        XCTAssertEqual(offer.address.name, "Mary Example")
        _ = await waitUntil { self.banner(in: window) != nil }
        let message = banner(in: window)?.content.message ?? ""
        XCTAssertFalse(message.contains("4111"), "No card number in the banner")
        try await Task.sleep(for: .seconds(TabNoticeView.answerDelay + 0.1))
        try button("aere.addressSaveButton", in: window).performClick(nil)
        _ = await waitUntil { !manager.addresses(profileID: profileID).isEmpty }
        let saved = manager.addresses(profileID: profileID).map { $0.parts.values.joined(separator: "|") }.joined()
        for card in cards { XCTAssertFalse(saved.contains(card), "No card number saved (\(card))") }
        let written = await waitUntilAsync { await store.storedAddresses().count == 1 }
        XCTAssertTrue(written)
        store.flush()
        let stored = await store.storedAddresses().map { $0.parts.values.joined(separator: "|") }.joined()
        for card in cards { XCTAssertFalse(stored.contains(card), "No card number in SQLite (\(card))") }
        XCTAssertEqual(try storeFileHits(["4111111111111111", "4111 1111 1111 1111", "4242424242424242", "5555555555554444",
                                          "378282246310005"]), [], "No card number anywhere in the store's files")

        // The Addresses card refuses a card number typed into the street.
        try runCommand("addresses", in: try browser)
        _ = await waitUntil { (self.driver.findView(identifier: "aere.addressesCard", in: window) as? AddressesCard)?.isLoaded == true }
        let card = try XCTUnwrap(driver.findView(identifier: "aere.addressesCard", in: window) as? AddressesCard)
        XCTAssertTrue(driver.pressElement(identifier: "aere.addressAddButton", in: window))
        driver.typeText("Card Person", into: try textField("aere.addressField.name", in: window))
        driver.typeText("4111-1111-1111-1111", into: try textField("aere.addressField.line1", in: window))
        XCTAssertTrue(driver.pressElement(identifier: "aere.addressEditorSave", in: window))
        XCTAssertTrue(card.isEditing, "A card number keeps the editor open")
        XCTAssertEqual(manager.addresses(profileID: profileID).count, 1, "Nothing saved")
        XCTAssertTrue(card.statusLabel.stringValue.contains("card number"), card.statusLabel.stringValue)
        // The manager refuses one too (any caller).
        XCTAssertNil(manager.save(SavedAddress(profileID: profileID, name: "Card Person", street: "1 St", phone: "4242 4242 4242 4242")))
        XCTAssertNotNil(manager.save(SavedAddress(profileID: profileID, name: "Long Phone", street: "1 St", phone: "+86 138 0013 8000")),
                        "A 13-digit international phone number is not a card")
    }

    // MARK: 5. Clickjacking

    /// A page that re-focuses its field to re-open the card, moves the field (and so the card) under the pointer,
    /// a background tab, a page without keyboard focus and an off-screen field: early clicks are ignored and no card
    /// waits behind the user's back.
    func testClicksTimedToTheCardAndPagesWithoutFocusFillNothing() async throws {
        let window = launch()
        let manager = try manager
        try seed()
        let tab = try await openTabAndWait(fixtureURL("/aq/checkout?refocus=1"))
        try await focus("#name", in: tab, window: window)
        _ = await waitForCard(in: window)

        // Re-focus every 0.7 s: each time the card is new, and a click right then is ignored.
        _ = try await js("window.startRefocus(700); 0", in: tab)
        var ignored = 0
        for _ in 0..<3 {
            let old = AddressSuggestionsLayer.visible(in: window)
            let renewed = await waitUntil(timeout: 3) {
                guard let now = AddressSuggestionsLayer.visible(in: window) else { return false }
                return now !== old
            }
            XCTAssertTrue(renewed, "The page re-opened the card")
            guard let layer = AddressSuggestionsLayer.visible(in: window) else { continue }
            try clickQARow(0, in: window)
            ignored += layer.ignoredEarlyClicks
        }
        _ = try await js("window.stopRefocus(); 0", in: tab)
        XCTAssertGreaterThanOrEqual(ignored, 3, "Every click right after a re-open was ignored")
        try await Task.sleep(for: .seconds(0.3))
        XCTAssertEqual(manager.fillCount, 0)
        var got = try await qaValues(in: tab)
        XCTAssertTrue(got.values.allSatisfy(\.isEmpty), "\(got)")

        // The page scrolls its field (and so the card) under the pointer after the delay: the move restarts it.
        try await focus("#name", in: tab, window: window)
        _ = await waitForCard(in: window)
        try await waitOutClickDelay()
        let layer = try XCTUnwrap(AddressSuggestionsLayer.visible(in: window))
        let frameBefore = layer.card.frame
        _ = try await js("window.scrollBy(0, 30); 0", in: tab)
        let moved = await waitUntil(timeout: 3) {
            window.layoutIfNeeded()
            return AddressSuggestionsLayer.visible(in: window)?.card.frame.origin != frameBefore.origin
        }
        XCTAssertTrue(moved, "The card followed the field")
        try clickQARow(0, in: window)
        try await Task.sleep(for: .seconds(0.3))
        XCTAssertEqual(manager.fillCount, 0, "A click right after the card moved is ignored")
        try await waitOutClickDelay()
        try clickQARow(0, in: window)
        let filled = try await waitForFill(after: 0)
        XCTAssertNotNil(filled, "A deliberate click fills")
        _ = try await js("window.scrollTo(0, 0); document.getElementById('form').reset(); 0", in: tab)

        // The same card handed suggestions for another field or document (the pane reuses it): the guard restarts.
        try await focus("#city", in: tab, window: window)
        _ = await waitForCard(in: window)
        try await waitOutClickDelay()
        let reused = try XCTUnwrap(AddressSuggestionsLayer.visible(in: window))
        var other = reused.suggestions
        other.documentID = "another-document"
        reused.update(other)
        let fillsBefore = manager.fillCount
        reused.choose(0, byPointer: true)
        XCTAssertGreaterThanOrEqual(reused.ignoredEarlyClicks, 1, "A card that changed owner ignores an early click")
        try await Task.sleep(for: .seconds(0.3))
        XCTAssertEqual(manager.fillCount, fillsBefore)
        driver.pressKey("\u{1b}", keyCode: 53, in: window)
        _ = try await js("document.getElementById('form').reset(); 0", in: tab)

        // A page without keyboard focus (the window's focus is elsewhere) focusing its field by script: no card.
        var before = manager.events.count
        window.makeFirstResponder(nil)
        _ = try await js("document.activeElement && document.activeElement.blur(); document.getElementById('line1').focus(); 0", in: tab)
        try await quietPeriod() // nothing-happens wait: 0.4 s observation window (no app constant; page messages arrive in ms)
        XCTAssertNil(qaSuggestionsCard(in: window), "No card for a page without keyboard focus")
        XCTAssertNil(tab.state.addressSuggestions)

        // A background tab focusing its field: no card, and selecting it later fills nothing.
        let background = try browser.openTab(url: fixtureURL("/aq/checkout?autofocus=1"), inBackground: true)
        _ = await waitForLoad(of: background, title: "AQ Checkout")
        _ = try await js("document.getElementById('name').focus(); 0", in: background)
        try await quietPeriod() // nothing-happens wait: 0.4 s observation window (no app constant; page messages arrive in ms)
        XCTAssertNil(background.state.addressSuggestions, "A background tab gets no suggestions")
        XCTAssertFalse(events(since: before).contains { $0.hasPrefix("suggested") }, "\(events(since: before))")
        try browser.selectTab(id: background.id)
        try await quietPeriod() // nothing-happens wait: 0.4 s observation window (no app constant; page messages arrive in ms)
        got = try await qaValues(in: background)
        XCTAssertTrue(got.values.allSatisfy(\.isEmpty))

        // A field scrolled out of view: focusing it by script shows nothing; scrolling a shown card's field away
        // takes the card away.
        before = manager.events.count
        try await focus("#name", in: background, window: window)
        _ = await waitForCard(in: window)
        _ = try await js("window.scrollTo(0, 1200); 0", in: background)
        let gone = await waitUntil(timeout: 3) { self.suggestionsCard(in: window) == nil }
        XCTAssertTrue(gone, "The card goes when its field scrolls away")
        _ = try await js("document.getElementById('line1').focus({ preventScroll: true }); 0", in: background)
        try await quietPeriod() // nothing-happens wait: 0.4 s observation window (no app constant; page messages arrive in ms)
        XCTAssertNil(qaSuggestionsCard(in: window), "No card for an off-screen field")
    }
}

extension Array {
    subscript(safe index: Int) -> Element? { indices.contains(index) ? self[index] : nil }
}
