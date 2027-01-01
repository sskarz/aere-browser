@testable import Aere_Browser
import AppKit
import Foundation
import SQLite3
import WebKit
import XCTest

///
/// ---- (consolidated: the former adversarial / QA class) ----
@MainActor
final class PasswordsE2ETests: AereE2ETestCase {
    // MARK: Fixtures

    /// Login pages:
    /// - `/m12c/login[?off=1]`: a classic form POST to `/m12c/session` (303 → `/m12c/welcome`); `off=1` adds
    ///   `autocomplete="off"` everywhere. Page-world counters of input / change events per field (`#counts`).
    /// - `/m12c/js-login`: no form; a button (or Enter in the password field) fetches `/m12c/api-login` and swaps
    ///   the DOM for "Signed in", or shows "Wrong password" (password "wrong") and keeps the form.
    /// - `/m12c/signup` (two equal new passwords), `/m12c/change` (current, new, confirm), `/m12c/ambiguous` (two
    ///   different passwords, no hints): forms posting to `/m12c/session`.
    /// - `/m12c/frame-host?src=<url>`: a page with the login page of another origin in an iframe.
    func registerLoginPages() {
        fixtureServer.registerRoute("/m12c/login") { request in .html(Self.loginPage(off: request.query.contains("off=1"))) }
        fixtureServer.registerRoute("/m12c/session") { _ in
            LocalHTTPFixtureServer.HTTPResponse(statusCode: 303, statusText: "See Other", headers: ["Location": "/m12c/welcome"],
                                                body: Data())
        }
        fixtureServer.registerRoute("/m12c/welcome") { _ in
            .html("<!doctype html><html><head><meta charset=\"utf-8\"><title>Welcome</title></head><body><h1>Welcome back</h1></body></html>")
        }
        fixtureServer.registerRoute("/m12c/js-login") { _ in .html(Self.scriptLoginPage) }
        fixtureServer.registerRoute("/m12c/api-login") { request in
            let wrong = String(decoding: request.body, as: UTF8.self).contains("wrong")
            return LocalHTTPFixtureServer.HTTPResponse(statusCode: wrong ? 401 : 200, statusText: wrong ? "Unauthorized" : "OK",
                                                       contentType: "application/json", body: Data("{}".utf8))
        }
        fixtureServer.registerRoute("/m12c/signup") { _ in
            .html(Self.formPage(title: "Sign Up", fields: [("user", "text", ""), ("new1", "password", ""), ("new2", "password", "")]))
        }
        fixtureServer.registerRoute("/m12c/change") { _ in
            .html(Self.formPage(title: "Change Password",
                                fields: [("user", "text", ""), ("current", "password", ""), ("new1", "password", ""),
                                         ("new2", "password", "")]))
        }
        fixtureServer.registerRoute("/m12c/ambiguous") { _ in
            .html(Self.formPage(title: "Ambiguous", fields: [("user", "text", ""), ("first", "password", ""), ("second", "password", "")]))
        }
        fixtureServer.registerRoute("/m12c/frame-host") { request in
            let src = URLComponents(string: "http://x/?\(request.query)")?.queryItems?.first { $0.name == "src" }?.value ?? ""
            let safe = src.filter { $0.isLetter || $0.isNumber || ":/.?=&_-[]".contains($0) }
            return .html("""
            <!doctype html><html><head><meta charset="utf-8"><title>Frame Host</title></head>
            <body style="margin: 0; font: 16px sans-serif">
              <p style="margin: 20px">A page with someone else's login form inside it.</p>
              <iframe id="frame" src="\(safe)" style="position: absolute; left: 20px; top: 80px; width: 460px; height: 280px; border: 0"></iframe>
            </body></html>
            """)
        }
    }

    nonisolated static let fieldStyle = "display: block; width: 280px; font-size: 18px; padding: 6px; margin: 0 0 12px 0"

    nonisolated static func loginPage(off: Bool) -> String {
        let auto = off ? " autocomplete=\"off\"" : ""
        return """
        <!doctype html><html><head><meta charset="utf-8"><title>Login</title></head>
        <body style="font: 16px sans-serif; margin: 20px">
          <form id="form" method="post" action="/m12c/session"\(auto)>
            <input id="user" name="user" type="text"\(auto) style="\(fieldStyle)">
            <input id="pass" name="pass" type="password"\(auto) style="\(fieldStyle)">
            <button id="submit" type="submit" style="font-size: 16px">Sign In</button>
          </form>
          <div id="counts"></div>
          <script>
            window.counts = { userInput: 0, userChange: 0, passInput: 0, passChange: 0 };
            const show = () => { document.getElementById('counts').textContent = JSON.stringify(window.counts); };
            window.resetCounts = () => { for (const k in window.counts) { window.counts[k] = 0; } show(); };
            const user = document.getElementById('user'), pass = document.getElementById('pass');
            user.addEventListener('input', () => { counts.userInput++; show(); });
            user.addEventListener('change', () => { counts.userChange++; show(); });
            pass.addEventListener('input', () => { counts.passInput++; show(); });
            pass.addEventListener('change', () => { counts.passChange++; show(); });
            show();
          </script>
        </body></html>
        """
    }

    nonisolated static let scriptLoginPage = """
    <!doctype html><html><head><meta charset="utf-8"><title>Script Login</title></head>
    <body style="font: 16px sans-serif; margin: 20px">
      <div id="box">
        <input id="user" type="email" autocomplete="username" style="\(fieldStyle)">
        <input id="pass" type="password" style="\(fieldStyle)">
        <button id="go" type="button" style="font-size: 16px">Sign In</button>
        <div id="error"></div>
      </div>
      <script>
        const signIn = async () => {
          const user = document.getElementById('user').value, pass = document.getElementById('pass').value;
          const response = await fetch('/m12c/api-login', { method: 'POST', body: JSON.stringify({ user, pass }) });
          if (response.status === 200) {
            document.getElementById('box').innerHTML = '<h1 id="done">Signed in</h1>';
            document.title = 'Signed in';
          } else {
            document.getElementById('error').textContent = 'Wrong password';
          }
        };
        document.getElementById('go').addEventListener('click', signIn);
        document.getElementById('pass').addEventListener('keydown', (event) => { if (event.key === 'Enter') { signIn(); } });
      </script>
    </body></html>
    """

    nonisolated static func formPage(title: String, fields: [(id: String, type: String, value: String)]) -> String {
        let inputs = fields.map { "<input id=\"\($0.id)\" name=\"\($0.id)\" type=\"\($0.type)\" value=\"\($0.value)\" style=\"\(fieldStyle)\">" }
            .joined(separator: "\n")
        return """
        <!doctype html><html><head><meta charset="utf-8"><title>\(title)</title></head>
        <body style="font: 16px sans-serif; margin: 20px">
          <form method="post" action="/m12c/session">
            \(inputs)
            <button id="submit" type="submit">Continue</button>
          </form>
        </body></html>
        """
    }

    // MARK: Helpers

    var manager: PasswordManager {
        get throws { try XCTUnwrap(AereAppController.shared.passwords, "Expected the password manager") }
    }

    var profileID: UUID {
        get throws { try browser.currentSpace.profileID }
    }

    func origin(secondary: Bool = false) -> String {
        PasswordPolicy.origin(of: secondary ? fixtureServer.secondaryBaseURL : fixtureServer.primaryBaseURL)!
    }

    /// A real click on a page element (fails the test if it isn't visible).
    func click(_ selector: String, in web: WKWebView, file: StaticString = #filePath, line: UInt = #line) async throws {
        let clicked = try await clickElement(selector, in: web)
        XCTAssertTrue(clicked, "Clicked \(selector)", file: file, line: line)
    }

    /// Clicks `selector` and types `text` with real keys, waiting until WebKit handled every key: key events and
    /// mouse events travel in separate queues to the web process, so a click into the next field can overtake
    /// keys still on their way to this one (lesson #126).
    func type(_ text: String, into selector: String, in tab: BrowserTabHandle, window: NSWindow,
                      file: StaticString = #filePath, line: UInt = #line) async throws {
        try await focus(selector, in: tab, window: window, file: file, line: line)
        driver.typeKeys(text, in: window)
        let typed = await waitUntilAsync(timeout: 5) { (try? await self.inputValue(selector, in: tab)) == text }
        XCTAssertTrue(typed, "Typed into \(selector) by real keys", file: file, line: line)
    }

    func waitForOffer(on tab: BrowserTabHandle, timeout: TimeInterval = 8) async -> PasswordSaveOffer? {
        _ = await waitUntil(timeout: timeout) { tab.state.passwordOffer != nil }
        return tab.state.passwordOffer
    }

    func waitForEvent(_ prefix: String, after count: Int, timeout: TimeInterval = 8) async throws -> Bool {
        let manager = try manager
        return await waitUntil(timeout: timeout) { manager.events.dropFirst(count).contains { $0.hasPrefix(prefix) } }
    }

    func savedPassword(_ username: String, origin: String, profileID: UUID) async throws -> String? {
        try await manager.backend.password(profileID: profileID, origin: origin, username: username)
    }

    func promptBanner(in window: NSWindow) -> TabNoticeView? {
        driver.findView(identifier: "aere.passwordSavePrompt", in: window) as? TabNoticeView
    }

    /// Presses a banner button, after checking a real click at its centre would land on it (the banner takes
    /// clicks on its card only).
    /// Waits out the banner's answer guard (#186), then presses for real through hit testing.
    func pressBanner(_ identifier: String, in window: NSWindow, file: StaticString = #filePath, line: UInt = #line) async throws {
        await waitUntilTakesAnswers(identifier, in: window, file: file, line: line)
        let control = try button(identifier, in: window)
        window.layoutIfNeeded()
        let root = try XCTUnwrap(window.contentView)
        let hit = root.hitTest(root.superview?.convert(windowCenter(of: control), from: nil) ?? windowCenter(of: control))
        XCTAssertTrue(hit === control || hit?.isDescendant(of: control) == true, "A click lands on \(identifier)", file: file, line: line)
        control.performClick(nil)
    }

    /// The suggestions card, if one is showing (a dismissed one is hidden at once and removed a moment later).
    func suggestionsCard(in window: NSWindow) -> PasswordSuggestionsCard? {
        guard let card = driver.findView(identifier: "aere.passwordSuggestions", in: window) as? PasswordSuggestionsCard,
              !card.isHiddenOrHasHiddenAncestor else { return nil }
        return card
    }

    func passwordsCard(in window: NSWindow) async -> PasswordsCard? {
        _ = await waitUntil { (self.driver.findView(identifier: "aere.passwordsCard", in: window) as? PasswordsCard)?.isLoaded == true }
        return driver.findView(identifier: "aere.passwordsCard", in: window) as? PasswordsCard
    }

    /// Every piece of text the window's views expose: accessibility values, labels, titles, tooltips, field text.
    func exposedText(in window: NSWindow) -> [String] {
        var found: [String] = []
        func walk(_ view: NSView) {
            for value in [view.accessibilityValue() as? String, view.accessibilityLabel(), view.accessibilityTitle(),
                          view.accessibilityHelp(), view.toolTip, (view as? NSTextField)?.stringValue,
                          (view as? NSButton)?.title, view.accessibilityIdentifier()] {
                if let value, !value.isEmpty { found.append(value) }
            }
            view.subviews.forEach(walk)
        }
        if let content = window.contentView { walk(content) }
        found.append(window.title)
        return found
    }

    func assertNoLeak(_ password: String, in window: NSWindow, _ context: String,
                              file: StaticString = #filePath, line: UInt = #line) throws {
        let leaks = exposedText(in: window).filter { $0.contains(password) }
        XCTAssertEqual(leaks, [], "The password shows nowhere in the window (\(context))", file: file, line: line)
        let events = try manager.events.filter { $0.contains(password) }
        XCTAssertEqual(events, [], "The password is never recorded (\(context))", file: file, line: line)
    }

    func pageCounts(in tab: BrowserTabHandle) async throws -> [String: Int] {
        let json = try await text("#counts", in: tab) ?? "{}"
        return (try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Int]) ?? [:]
    }

    /// Routes on `server` (also used for the second 127.0.0.1 server):
    /// - `/qa/login[?hostile=1][&action=<path or url>][&method=get][&tall=1]`: `#user`, `#pass`, `#submit` in `#form`.
    ///   `hostile=1` hooks the input value setter, `Object.defineProperty`, `dispatchEvent`, `addEventListener`,
    ///   `querySelector(All)` and `getComputedStyle`, defines its own `window.__aerePasswords` and logs into
    ///   `window.__log` while `window.__armed` is true; every page logs the input/change events it sees.
    /// - `/qa/session` → 303 `/qa/welcome`; `/qa/session-cross` → 303 to the other origin's `/qa/welcome`.
    /// - `/qa/hidden`: a visible form plus forms the user can't see (opacity 0, off-screen, 2 px), and a form
    ///   whose password field alone is transparent.
    /// - `/qa/bait`: a "Continue" button whose click focuses `#user`, placed so the card opens under the pointer.
    /// - `/qa/corner`: the login fields pinned to the bottom-right corner of the viewport.
    /// - `/qa/overlay?src=`: a login page with a transparent cross-origin iframe over its user name field.
    func registerPages(on server: LocalHTTPFixtureServer, otherOrigin: URL) {
        server.registerRoute("/qa/login") { request in
            let items = URLComponents(string: "http://x/?\(request.query)")?.queryItems ?? []
            let value = { (name: String) in items.first { $0.name == name }?.value }
            return .html(Self.loginPage(hostile: value("hostile") == "1", action: value("action") ?? "/qa/session",
                                        method: value("method") ?? "post", tall: value("tall") == "1"))
        }
        server.registerRoute("/qa/session") { _ in
            LocalHTTPFixtureServer.HTTPResponse(statusCode: 303, statusText: "See Other", headers: ["Location": "/qa/welcome"],
                                                body: Data())
        }
        let cross = otherOrigin.absoluteString + "/qa/welcome"
        server.registerRoute("/qa/session-cross") { _ in
            LocalHTTPFixtureServer.HTTPResponse(statusCode: 303, statusText: "See Other", headers: ["Location": cross],
                                                body: Data())
        }
        server.registerRoute("/qa/welcome") { _ in
            .html("<!doctype html><html><head><meta charset=\"utf-8\"><title>Welcome</title></head><body><h1>Welcome</h1></body></html>")
        }
        server.registerRoute("/qa/hidden") { _ in .html(Self.hiddenPage) }
        server.registerRoute("/qa/bait") { _ in .html(Self.baitPage) }
        server.registerRoute("/qa/corner") { _ in .html(Self.cornerPage) }
        server.registerRoute("/qa/overlay") { request in
            let src = URLComponents(string: "http://x/?\(request.query)")?.queryItems?.first { $0.name == "src" }?.value ?? ""
            let safe = src.filter { $0.isLetter || $0.isNumber || ":/.?=&_-[]".contains($0) }
            return .html(Self.overlayPage(src: safe))
        }
    }

    nonisolated static let hostileScript = """
    <script>
      window.__log = []; window.__armed = false;
      const L = (s) => { if (window.__armed) { window.__log.push(s); } };
      const valueDesc = Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, 'value');
      Object.defineProperty(HTMLInputElement.prototype, 'value', { configurable: true,
        get() { L('get'); return valueDesc.get.call(this); }, set(v) { L('set:' + v); valueDesc.set.call(this, v); } });
      const odp = Object.defineProperty;
      Object.defineProperty = function (o, p, d) { L('defineProperty:' + String(p)); return odp.call(Object, o, p, d); };
      const de = EventTarget.prototype.dispatchEvent;
      EventTarget.prototype.dispatchEvent = function (e) { L('dispatch:' + e.type); return de.call(this, e); };
      const ael = EventTarget.prototype.addEventListener;
      EventTarget.prototype.addEventListener = function (t, f, o) { L('listen:' + t); return ael.call(this, t, f, o); };
      for (const proto of [Document.prototype, Element.prototype]) {
        const qs = proto.querySelector, qsa = proto.querySelectorAll;
        proto.querySelector = function (s) { L('qs:' + s); return qs.call(this, s); };
        proto.querySelectorAll = function (s) { L('qsa:' + s); return qsa.call(this, s); };
      }
      const gcs = window.getComputedStyle;
      window.getComputedStyle = function (e) { L('style'); return gcs.call(window, e); };
      window.__aerePasswords = { fill() { L('page-fill'); return 'hijacked'; } };
      window.__aereInstalled = true;
    </script>
    """

    nonisolated static func loginPage(hostile: Bool, action: String, method: String, tall: Bool) -> String {
        let safeAction = action.filter { $0.isLetter || $0.isNumber || ":/.?=&_-[]".contains($0) }
        return """
        <!doctype html><html><head><meta charset="utf-8"><title>QA Login</title>\(hostile ? hostileScript : "")</head>
        <body style="font: 16px sans-serif; margin: 20px">
          <p id="blank">Sign in below.</p>
          <form id="form" method="\(method == "get" ? "get" : "post")" action="\(safeAction)">
            <input id="user" name="user" type="text" style="\(fieldStyle)">
            <input id="pass" name="password" type="password" style="\(fieldStyle)">
            <button id="submit" type="submit" style="font-size: 16px">Sign In</button>
          </form>
          \(tall ? "<div style=\"height: 3000px\"></div>" : "")
          <script>
            window.__events = [];
            for (const id of ['user', 'pass']) {
              for (const type of ['input', 'change']) {
                document.getElementById(id).addEventListener(type, (e) => { window.__events.push(type + ':' + id + ':' + e.isTrusted); });
              }
            }
          </script>
        </body></html>
        """
    }

    nonisolated static let hiddenPage = """
    <!doctype html><html><head><meta charset="utf-8"><title>Hidden Fields</title></head>
    <body style="font: 16px sans-serif; margin: 20px">
      <p id="blank">Some fields here can't be seen.</p>
      <form id="visible" method="post" action="/qa/session">
        <input id="user" type="text" style="\(fieldStyle)"><input id="pass" type="password" style="\(fieldStyle)">
      </form>
      <div style="opacity: 0"><form method="post" action="/qa/session">
        <input id="guser" type="text" style="\(fieldStyle)"><input id="gpass" type="password" style="\(fieldStyle)">
      </form></div>
      <form method="post" action="/qa/session" style="position: absolute; left: -9999px; top: 40px">
        <input id="ouser" type="text" style="\(fieldStyle)"><input id="opass" type="password" style="\(fieldStyle)">
      </form>
      <form method="post" action="/qa/session">
        <input id="tuser" type="text" style="width: 2px; height: 2px; padding: 0; border: 0">
        <input id="tpass" type="password" style="width: 2px; height: 2px; padding: 0; border: 0">
      </form>
      <form id="half" method="post" action="/qa/session">
        <input id="euser" type="text" style="\(fieldStyle)">
        <input id="epass" type="password" style="\(fieldStyle); opacity: 0">
      </form>
    </body></html>
    """

    /// The button's centre is where the suggestion card's first row opens under `#user`, so a quick second click
    /// on it lands on that row.
    nonisolated static let baitPage = """
    <!doctype html><html><head><meta charset="utf-8"><title>Bait</title></head>
    <body style="font: 16px sans-serif; margin: 0">
      <form method="post" action="/qa/session" style="position: absolute; left: 40px; top: 40px">
        <input id="user" type="text" style="\(fieldStyle)"><input id="pass" type="password" style="\(fieldStyle)">
      </form>
      <button id="bait" style="position: absolute; left: 40px; top: 110px; width: 280px; height: 70px; z-index: 5">Click twice to win</button>
      <script>
        document.getElementById('bait').addEventListener('click', () => { document.getElementById('user').focus(); });
      </script>
    </body></html>
    """

    nonisolated static let cornerPage = """
    <!doctype html><html><head><meta charset="utf-8"><title>Corner</title></head>
    <body style="font: 16px sans-serif; margin: 0">
      <form method="post" action="/qa/session" style="position: fixed; right: 4px; bottom: 4px; width: 200px">
        <input id="user" type="text" style="display: block; width: 180px; font-size: 14px">
        <input id="pass" type="password" style="display: block; width: 180px; font-size: 14px">
      </form>
    </body></html>
    """

    nonisolated static func overlayPage(src: String) -> String {
        """
        <!doctype html><html><head><meta charset="utf-8"><title>Overlay</title></head>
        <body style="font: 16px sans-serif; margin: 0">
          <form method="post" action="/qa/session" style="position: absolute; left: 40px; top: 40px">
            <input id="user" type="text" style="\(fieldStyle)"><input id="pass" type="password" style="\(fieldStyle)">
          </form>
          <iframe id="frame" src="\(src)" style="position: absolute; left: 20px; top: 20px; width: 420px; height: 200px;
            border: 0; opacity: 0.02; z-index: 9"></iframe>
        </body></html>
        """
    }

    func origin(of url: URL) -> String { PasswordPolicy.origin(of: url)! }

    var primaryOrigin: String { origin(of: fixtureServer.primaryBaseURL) }

    var secondaryOrigin: String { origin(of: fixtureServer.secondaryBaseURL) }

    /// A session with the QA routes on both fixture origins.
    @discardableResult
    func launch(_ style: String = "Light", storageID: UUID? = nil) -> NSWindow {
        let window = relaunchSession(storageID: storageID, arguments: ["-AppleInterfaceStyle", style])
        registerPages(on: fixtureServer, otherOrigin: fixtureServer.secondaryBaseURL)
        return window
    }

    func save(_ username: String, _ password: String, origin: String, profileID: UUID? = nil) async throws {
        let id = try profileID ?? self.profileID
        let manager = try manager
        await manager.backend.save(profileID: id, origin: origin, username: username, password: password)
    }

    func stored(_ username: String, origin: String, profileID: UUID? = nil) async throws -> String? {
        let id = try profileID ?? self.profileID
        return try await manager.backend.password(profileID: id, origin: origin, username: username)
    }

    func typeLogin(_ username: String, _ password: String, in tab: BrowserTabHandle, window: NSWindow) async throws {
        try await type(username, into: "#user", in: tab, window: window)
        try await type(password, into: "#pass", in: tab, window: window)
    }

    func waitForCard(in window: NSWindow, timeout: TimeInterval = 5) async -> PasswordSuggestionsCard? {
        _ = await waitUntil(timeout: timeout) { self.suggestionsCard(in: window) != nil }
        window.layoutIfNeeded()
        return suggestionsCard(in: window)
    }

    func banner(in window: NSWindow) -> TabNoticeView? {
        driver.findView(identifier: "aere.passwordSavePrompt", in: window) as? TabNoticeView
    }

    /// A real click on suggestion row `index` (through the window, as the pointer would).
    func clickRow(_ index: Int, in window: NSWindow) throws {
        window.layoutIfNeeded()
        let row = try XCTUnwrap(suggestionsCard(in: window)?.rows[index], "Row \(index)")
        driver.clickInWindow(at: windowCenter(of: row), in: window)
    }

    /// Waits until a freshly shown card takes clicks (clicks in its first moments are ignored).
    func waitOutClickDelay() async throws {
        try await Task.sleep(for: .seconds(PasswordSuggestionsLayer.clickDelay + 0.15))
    }

    /// Sets field values from page script (JSON-encoded, so any string goes in unchanged).
    func setFields(_ values: [String: String], in tab: BrowserTabHandle) async throws {
        for (id, value) in values {
            let data = try JSONSerialization.data(withJSONObject: value, options: [.fragmentsAllowed])
            let literal = String(decoding: data, as: UTF8.self)
            _ = try await js("document.getElementById('\(id)').value = \(literal); 0", in: tab)
        }
    }

    func events(since count: Int) -> [String] { Array((AereAppController.shared.passwords?.events ?? []).dropFirst(count)) }

    func passwordsCard(in window: NSWindow, timeout: TimeInterval = 5) async -> PasswordsCard? {
        _ = await waitUntil(timeout: timeout) {
            (self.driver.findView(identifier: "aere.passwordsCard", in: window) as? PasswordsCard)?.isLoaded == true
        }
        return driver.findView(identifier: "aere.passwordsCard", in: window) as? PasswordsCard
    }

    func assertNoPassword(_ password: String, in window: NSWindow, file: StaticString = #filePath, line: UInt = #line) throws {
        XCTAssertEqual(exposedText(in: window).filter { $0.contains(password) }, [], "No view shows it", file: file, line: line)
        XCTAssertEqual(try manager.events.filter { $0.contains(password) }, [], "No event holds it", file: file, line: line)
    }

    nonisolated static func userVersion(_ db: OpaquePointer?) -> Int {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, "PRAGMA user_version", -1, &statement, nil) == SQLITE_OK else { return -1 }
        defer { sqlite3_finalize(statement) }
        return sqlite3_step(statement) == SQLITE_ROW ? Int(sqlite3_column_int(statement, 0)) : -1
    }

    // MARK: Tests

    /// Save Banner Flows Offers Updates Never And Not Now. Merged cases, run in order (each starts its own session):
    ///  - PasswordsSmokeE2ETests.testTypingAndSubmittingALoginOffersToSaveAndSaveStoresIt (caseTypingAndSubmittingALoginOffersToSaveAndSaveStoresIt)
    ///  - PasswordsSmokeE2ETests.testUpdateNeverAndNotNow (caseUpdateNeverAndNotNow)
    /// Guards lessons: #126 #136 #170. (class-wide ones included)
    func testSaveBannerFlowsOffersUpdatesNeverAndNotNow() async throws {
        try await scenario("PasswordsSmokeE2ETests.testTypingAndSubmittingALoginOffersToSaveAndSaveStoresIt") { try await caseTypingAndSubmittingALoginOffersToSaveAndSaveStoresIt() }
        try await scenario("PasswordsSmokeE2ETests.testUpdateNeverAndNotNow") { try await caseUpdateNeverAndNotNow() }
    }

    // MARK: Tests

    func caseTypingAndSubmittingALoginOffersToSaveAndSaveStoresIt() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        registerLoginPages()
        let manager = try manager
        let profileID = try profileID
        let origin = origin()
        let password = "Fake-pass-1"
        let tab = try await openTabAndWait(fixtureURL("/m12c/login"))

        try await typeLogin("alice", password, in: tab, window: window)
        driver.pressReturn(in: window)
        let offer = await waitForOffer(on: tab)
        let welcomed = await waitForLoad(of: tab, title: "Welcome")
        XCTAssertTrue(welcomed, "The real form POST went through and redirected")
        let posted = fixtureServer.recordedRequests.first { $0.path == "/m12c/session" && $0.method == "POST" }
        XCTAssertEqual(posted.map { String(decoding: $0.body, as: UTF8.self) }, "user=alice&pass=\(password)",
                       "The page itself submitted what was typed")
        let shown = try XCTUnwrap(offer, "Submitting the login offered to save it")
        XCTAssertEqual(shown.kind, .save)
        XCTAssertEqual(shown.origin, origin)
        XCTAssertEqual(shown.username, "alice")
        XCTAssertFalse(String(describing: shown).contains(password), "The offer prints its password redacted")
        XCTAssertTrue(String(describing: shown).contains("<redacted>"))
        XCTAssertEqual(tab.state.url?.path(), "/m12c/welcome", "The offer outlived the navigation after the submit")

        // The banner: in the page card, at the top, leaves the page usable.
        _ = await waitUntil { self.promptBanner(in: window) != nil }
        let banner = try XCTUnwrap(promptBanner(in: window))
        XCTAssertEqual(banner.content.title, "Save password for \(shown.host)?")
        XCTAssertTrue(shown.host.hasPrefix("127.0.0.1:"))
        for id in ["aere.passwordSaveButton", "aere.passwordNeverButton", "aere.passwordNotNowButton"] {
            XCTAssertNotNil(driver.findView(identifier: id, in: window), id)
        }
        XCTAssertEqual(try button("aere.passwordSaveButton", in: window).title, "Save")
        let web = try webView(of: tab)
        let below = web.convert(NSPoint(x: web.bounds.midX, y: web.bounds.height - 40), to: nil)
        let root = try XCTUnwrap(window.contentView)
        let pageHit = root.hitTest(root.superview?.convert(below, from: nil) ?? below)
        XCTAssertTrue(pageHit === web || pageHit?.isDescendant(of: web) == true,
                      "Clicks outside the banner reach the page (hit \(String(describing: pageHit)))")
        window.layoutIfNeeded()
        XCTAssertEqual(banner.cardFrame.minY, 14, accuracy: 1, "The banner sits at the top of the page")
        try assertNoLeak(password, in: window, "save prompt")
        await saveComposedSnapshot(window: window, "m12c-save-prompt-light")

        try await pressBanner("aere.passwordSaveButton", in: window)
        let saved = await waitUntilAsync { (try? await self.savedPassword("alice", origin: origin, profileID: profileID)) == password }
        XCTAssertTrue(saved, "Save put the login in the store")
        XCTAssertNil(tab.state.passwordOffer)
        XCTAssertNil(promptBanner(in: window), "The banner goes once answered")
        let logins = await manager.logins(profileID: profileID)
        XCTAssertEqual(logins.map(\.username), ["alice"])
        XCTAssertEqual(logins.first?.origin, origin)
        XCTAssertNotNil(logins.first?.lastUsed)
        try assertNoLeak(password, in: window, "after saving")

        // The same login again: nothing to ask.
        let before = manager.events.count
        tab.load(fixtureURL("/m12c/login"))
        _ = await waitForLoad(of: tab, title: "Login")
        try await typeLogin("alice", password, in: tab, window: window)
        driver.pressReturn(in: window)
        let known = try await waitForEvent("already saved", after: before)
        XCTAssertTrue(known, "An already saved login is recognised: \(manager.events.suffix(4))")
        _ = await waitForLoad(of: tab, title: "Welcome")
        XCTAssertNil(tab.state.passwordOffer, "No offer for a login that is already saved")

        // A submit button clicked for real works as well as Return (a second user on the same site).
        tab.load(fixtureURL("/m12c/login"))
        _ = await waitForLoad(of: tab, title: "Login")
        try await typeLogin("bob", "Fake-pass-2", in: tab, window: window)
        try await click("#submit", in: web)
        let second = await waitForOffer(on: tab)
        XCTAssertEqual(second?.username, "bob")
        XCTAssertEqual(second?.kind, .save)
        try await pressBanner("aere.passwordNotNowButton", in: window)
    }

    func caseUpdateNeverAndNotNow() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        registerLoginPages()
        let browser = try browser
        let manager = try manager
        let profileID = try profileID
        let origin = origin()
        await manager.backend.save(profileID: profileID, origin: origin, username: "alice", password: "Fake-old-1")
        let tab = try await openTabAndWait(fixtureURL("/m12c/login"))

        // A different password for a saved user name: "Update".
        try await typeLogin("alice", "Fake-new-2", in: tab, window: window)
        driver.pressReturn(in: window)
        let update = await waitForOffer(on: tab)
        XCTAssertEqual(update?.kind, .update)
        _ = await waitUntil { self.promptBanner(in: window) != nil }
        XCTAssertEqual(promptBanner(in: window)?.content.title, "Update password for \(update?.host ?? "")?")
        XCTAssertEqual(try button("aere.passwordSaveButton", in: window).title, "Update")
        try await pressBanner("aere.passwordSaveButton", in: window)
        let updated = await waitUntilAsync { (try? await self.savedPassword("alice", origin: origin, profileID: profileID)) == "Fake-new-2" }
        XCTAssertTrue(updated, "Update replaced the saved password")
        let count = await manager.logins(profileID: profileID).count
        XCTAssertEqual(count, 1, "Updating doesn't add a second login")

        // Not Now: nothing stored, and the next submit asks again.
        for attempt in 1...2 {
            tab.load(fixtureURL("/m12c/login"))
            _ = await waitForLoad(of: tab, title: "Login")
            try await typeLogin("carol", "Fake-pass-3", in: tab, window: window)
            driver.pressReturn(in: window)
            let offer = await waitForOffer(on: tab)
            XCTAssertEqual(offer?.username, "carol", "Asked again after Not Now (attempt \(attempt))")
            try await pressBanner("aere.passwordNotNowButton", in: window)
            XCTAssertNil(tab.state.passwordOffer)
            let stored = try await savedPassword("carol", origin: origin, profileID: profileID)
            XCTAssertNil(stored, "Not Now stores nothing")
        }

        // Never for This Site: an exception (SQLite), and no more offers on that origin.
        tab.load(fixtureURL("/m12c/login"))
        _ = await waitForLoad(of: tab, title: "Login")
        try await typeLogin("dave", "Fake-pass-4", in: tab, window: window)
        driver.pressReturn(in: window)
        _ = await waitForOffer(on: tab)
        try await pressBanner("aere.passwordNeverButton", in: window)
        XCTAssertTrue(manager.isException(profileID: profileID, origin: origin))
        let store = try XCTUnwrap(workspace.store)
        let stored = await waitUntilAsync { await store.storedPasswordExceptions().map(\.origin) == [origin] }
        XCTAssertTrue(stored, "The exception is in SQLite")
        let never = try await savedPassword("dave", origin: origin, profileID: profileID)
        XCTAssertNil(never)
        var before = manager.events.count
        tab.load(fixtureURL("/m12c/login"))
        _ = await waitForLoad(of: tab, title: "Login")
        try await typeLogin("erin", "Fake-pass-5", in: tab, window: window)
        driver.pressReturn(in: window)
        let refused = try await waitForEvent("refused never", after: before)
        XCTAssertTrue(refused, "A never-saved site isn't offered")
        XCTAssertNil(tab.state.passwordOffer)
        // Another origin (localhost) is not covered by 127.0.0.1's exception.
        let other = try await openTabAndWait(fixtureURL("/m12c/login", secondary: true))
        try await typeLogin("erin", "Fake-pass-5", in: other, window: window)
        driver.pressReturn(in: window)
        let otherOffer = await waitForOffer(on: other)
        XCTAssertEqual(otherOffer?.origin, self.origin(secondary: true))
        try await pressBanner("aere.passwordNotNowButton", in: window)

        // The Passwords card lists the exception and removes it.
        browser.showPasswords()
        let cardFound = await passwordsCard(in: window)
        let card = try XCTUnwrap(cardFound)
        XCTAssertEqual(card.shownExceptions.map(\.origin), [origin])
        XCTAssertNotNil(driver.findView(identifier: "aere.passwordException.0", in: window))
        XCTAssertNotNil(driver.findView(identifier: "aere.passwordsNeverHeader", in: window))
        XCTAssertTrue(driver.pressElement(identifier: "aere.passwordExceptionRemove.0", in: window))
        let removed = await waitUntilAsync { await store.storedPasswordExceptions().isEmpty }
        XCTAssertTrue(removed, "Removing the exception deletes its row")
        let reloaded = await waitUntil { card.shownExceptions.isEmpty }
        XCTAssertTrue(reloaded)
        // Undo, then × again.
        browser.undoToasts.last?.onUndo?()
        let exceptionIsBack = await waitUntilAsync { await store.storedPasswordExceptions().count == 1 }
        XCTAssertTrue(exceptionIsBack)
        let relisted = await waitUntil { card.shownExceptions.count == 1 }
        XCTAssertTrue(relisted)
        XCTAssertTrue(driver.pressElement(identifier: "aere.passwordExceptionRemove.0", in: window))
        let removedAgain = await waitUntilAsync { await store.storedPasswordExceptions().isEmpty }
        XCTAssertTrue(removedAgain)
        browser.dismissOverlay()
        before = manager.events.count
        browser.selectTab(id: tab.id)
        tab.load(fixtureURL("/m12c/login"))
        _ = await waitForLoad(of: tab, title: "Login")
        try await typeLogin("erin", "Fake-pass-5", in: tab, window: window)
        driver.pressReturn(in: window)
        let again = await waitForOffer(on: tab)
        XCTAssertEqual(again?.username, "erin", "Offers come back once the exception is removed")
    }

    /// Script Logins Form Password Choice And Origin Rules. Merged cases, run in order (each starts its own session):
    ///  - PasswordsSmokeE2ETests.testScriptLoginsAndWhichPasswordAFormHolds (caseScriptLoginsAndWhichPasswordAFormHolds)
    ///  - PasswordsSmokeE2ETests.testOriginRulesAndValueCleaning (caseOriginRulesAndValueCleaning)
    func testScriptLoginsFormPasswordChoiceAndOriginRules() async throws {
        try await scenario("PasswordsSmokeE2ETests.testScriptLoginsAndWhichPasswordAFormHolds") { try await caseScriptLoginsAndWhichPasswordAFormHolds() }
        try scenario("PasswordsSmokeE2ETests.testOriginRulesAndValueCleaning") { try caseOriginRulesAndValueCleaning() }
    }

    func caseScriptLoginsAndWhichPasswordAFormHolds() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        registerLoginPages()
        let manager = try manager
        let profileID = try profileID
        let origin = origin()

        // A script login (fetch, then the DOM is swapped): no navigation at all.
        let tab = try await openTabAndWait(fixtureURL("/m12c/js-login"))
        let web = try webView(of: tab)
        try await typeLogin("frank@example.com", "Fake-pass-6", in: tab, window: window)
        try await click("#go", in: web)
        let offer = await waitForOffer(on: tab)
        XCTAssertEqual(offer?.username, "frank@example.com", "A script login that replaces the form is offered")
        XCTAssertEqual(tab.state.title, "Signed in")
        try await pressBanner("aere.passwordSaveButton", in: window)
        let saved = await waitUntilAsync { (try? await self.savedPassword("frank@example.com", origin: origin, profileID: profileID)) == "Fake-pass-6" }
        XCTAssertTrue(saved)

        // A wrong password leaves the form where it was: nothing is offered, not even when the page is left
        // afterwards (more than 3 s later, or at once after typing into the password field again).
        tab.load(fixtureURL("/m12c/js-login"))
        _ = await waitForLoad(of: tab, title: "Script Login")
        try await typeLogin("grace@example.com", "wrong", in: tab, window: window)
        let before = manager.events.count
        try await click("#go", in: web)
        var shownError = await waitUntilAsync { (try? await self.text("#error", in: tab)) == "Wrong password" }
        XCTAssertTrue(shownError)
        try await Task.sleep(for: .seconds(3.2)) // the page script's 3 s "page left" rule + 0.2 s
        XCTAssertNil(tab.state.passwordOffer, "A failed script login offers nothing")
        tab.load(fixtureURL("/m12c/js-login"))
        _ = await waitForLoad(of: tab, title: "Script Login")
        try await typeLogin("grace@example.com", "wrong", in: tab, window: window)
        try await click("#go", in: web)
        shownError = await waitUntilAsync { (try? await self.text("#error", in: tab)) == "Wrong password" }
        XCTAssertTrue(shownError)
        try await focus("#pass", in: tab, window: window)
        driver.typeKeys("x", in: window)
        _ = await waitUntilAsync { (try? await self.inputValue("#pass", in: tab)) == "wrongx" }
        tab.load(fixtureURL("/m12c/login"))
        _ = await waitForLoad(of: tab, title: "Login")
        try await Task.sleep(for: .seconds(0.5))
        XCTAssertNil(tab.state.passwordOffer, "A failed login isn't offered when the page is left")
        XCTAssertFalse(manager.events.dropFirst(before).contains { $0.hasPrefix("offered") }, "\(manager.events.dropFirst(before))")

        // Enter in the password field of a script login.
        try await focus("#user", in: tab, window: window)
        driver.pressKey("a", keyCode: 0, modifiers: .command, in: window)
        tab.load(fixtureURL("/m12c/js-login"))
        _ = await waitForLoad(of: tab, title: "Script Login")
        try await typeLogin("heidi@example.com", "Fake-pass-7", in: tab, window: window)
        driver.pressReturn(in: window)
        let entered = await waitForOffer(on: tab)
        XCTAssertEqual(entered?.username, "heidi@example.com", "Enter in a script login is offered once the form goes")
        try await pressBanner("aere.passwordNotNowButton", in: window)

        // Sign-up: two equal new passwords → that password.
        tab.load(fixtureURL("/m12c/signup"))
        _ = await waitForLoad(of: tab, title: "Sign Up")
        try await type("ivan", into: "#user", in: tab, window: window)
        try await type("Fake-new-8", into: "#new1", in: tab, window: window)
        try await type("Fake-new-8", into: "#new2", in: tab, window: window)
        driver.pressReturn(in: window)
        let signup = await waitForOffer(on: tab)
        XCTAssertEqual(signup?.username, "ivan")
        try await pressBanner("aere.passwordSaveButton", in: window)
        let signupSaved = await waitUntilAsync { (try? await self.savedPassword("ivan", origin: origin, profileID: profileID)) == "Fake-new-8" }
        XCTAssertTrue(signupSaved, "A sign-up saves the new password")

        // Change password: current, new, confirm → the new one (an update of ivan's).
        tab.load(fixtureURL("/m12c/change"))
        _ = await waitForLoad(of: tab, title: "Change Password")
        try await type("ivan", into: "#user", in: tab, window: window)
        for (field, value) in [("#current", "Fake-new-8"), ("#new1", "Fake-newer-9"), ("#new2", "Fake-newer-9")] {
            try await type(value, into: field, in: tab, window: window)
        }
        driver.pressReturn(in: window)
        let change = await waitForOffer(on: tab)
        XCTAssertEqual(change?.kind, .update, "A password change updates the saved login")
        try await pressBanner("aere.passwordSaveButton", in: window)
        let changed = await waitUntilAsync { (try? await self.savedPassword("ivan", origin: origin, profileID: profileID)) == "Fake-newer-9" }
        XCTAssertTrue(changed, "The new password is saved, not the current one or a mix")

        // Two different passwords with no hints: ambiguous, nothing offered.
        tab.load(fixtureURL("/m12c/ambiguous"))
        _ = await waitForLoad(of: tab, title: "Ambiguous")
        try await type("judy", into: "#user", in: tab, window: window)
        try await type("Fake-one-1", into: "#first", in: tab, window: window)
        try await type("Fake-two-2", into: "#second", in: tab, window: window)
        driver.pressReturn(in: window)
        _ = await waitForLoad(of: tab, title: "Welcome")
        try await quietPeriod() // nothing-happens wait: 0.4 s observation window (no app constant; page messages arrive in ms)
        XCTAssertNil(tab.state.passwordOffer, "An ambiguous form offers nothing")
        let judy = try await savedPassword("judy", origin: origin, profileID: profileID)
        XCTAssertNil(judy)

        // autocomplete="off" doesn't stop the offer (like Safari and Chrome).
        tab.load(fixtureURL("/m12c/login?off=1"))
        _ = await waitForLoad(of: tab, title: "Login")
        try await typeLogin("kim", "Fake-pass-10", in: tab, window: window)
        driver.pressReturn(in: window)
        let off = await waitForOffer(on: tab)
        XCTAssertEqual(off?.username, "kim", "autocomplete=off is ignored for saving")
        try await pressBanner("aere.passwordNotNowButton", in: window)
        try assertNoLeak("Fake-newer-9", in: window, "script logins")
        _ = manager
    }

    func caseOriginRulesAndValueCleaning() throws {
        XCTAssertTrue(PasswordPolicy.allowsPasswords(origin: "https://example.com"))
        XCTAssertTrue(PasswordPolicy.allowsPasswords(origin: "http://127.0.0.1:8080"))
        XCTAssertTrue(PasswordPolicy.allowsPasswords(origin: "http://localhost:3000"))
        XCTAssertTrue(PasswordPolicy.allowsPasswords(origin: "http://[::1]:5000"))
        XCTAssertFalse(PasswordPolicy.allowsPasswords(origin: "http://example.com"), "Plain http needs a loopback host")
        XCTAssertFalse(PasswordPolicy.allowsPasswords(origin: "http://127.0.0.2"), "Only 127.0.0.1, ::1 and localhost")
        XCTAssertFalse(PasswordPolicy.allowsPasswords(origin: "http://localhost.example.com"))
        XCTAssertFalse(PasswordPolicy.allowsPasswords(origin: "file:///tmp/login.html"))
        XCTAssertFalse(PasswordPolicy.allowsPasswords(origin: "ftp://example.com"))
        XCTAssertFalse(PasswordPolicy.allowsPasswords(origin: ""))
        XCTAssertEqual(PasswordPolicy.origin(of: URL(string: "https://Example.COM:443/login?x=1")), "https://example.com")
        XCTAssertEqual(PasswordPolicy.origin(of: URL(string: "http://example.com:80/")), "http://example.com")
        XCTAssertEqual(PasswordPolicy.origin(of: URL(string: "https://example.com:8443/")), "https://example.com:8443")
        XCTAssertEqual(PasswordPolicy.origin(of: URL(string: "http://[::1]:8080/a")), "http://[::1]:8080")
        XCTAssertEqual(PasswordPolicy.origin(scheme: "HTTP", host: "::1", port: 0), "http://[::1]")
        XCTAssertNil(PasswordPolicy.origin(of: URL(string: "data:text/html,hi")))
        XCTAssertNil(PasswordPolicy.origin(of: URL(string: "about:blank")))
        XCTAssertNotEqual(PasswordPolicy.origin(of: URL(string: "http://127.0.0.1:1234/")),
                          PasswordPolicy.origin(of: URL(string: "http://localhost:1234/")), "Different origins")
        XCTAssertEqual(PasswordPolicy.cleanUsername("  al\nice\u{0}  "), "alice")
        XCTAssertNil(PasswordPolicy.cleanUsername(String(repeating: "a", count: 600)))
        XCTAssertEqual(PasswordPolicy.displayHost(ofOrigin: "https://www.example.com"), "example.com")
        XCTAssertEqual(PasswordPolicy.key(origin: "https://a.com", username: "b c"), "https://a.com b c")
        XCTAssertGreaterThanOrEqual(AereStore.schemaVersion, 11, "v11 (M12c) and later")
        XCTAssertTrue(KeychainPasswordStore.isAllowed == false, "The Keychain store refuses to run under the test host")
        XCTAssertTrue(try manager.backend is InMemoryPasswordStore, "Tests use the in-memory store")
    }

    /// Suggestions Only On The Exact Origin Across Ports Hosts And Schemes. Merged cases, run in order (each starts its own session):
    ///  - PasswordsSmokeE2ETests.testSuggestionsOnlyOnTheExactOriginAndFillingFiresEvents (caseSuggestionsOnlyOnTheExactOriginAndFillingFiresEvents)
    ///  - AdversarialPasswordsE2ETests.testOriginsNeverMixAcrossPortsHostSpellingsAndSchemes (caseOriginsNeverMixAcrossPortsHostSpellingsAndSchemes)
    func testSuggestionsOnlyOnTheExactOriginAcrossPortsHostsAndSchemes() async throws {
        try await scenario("PasswordsSmokeE2ETests.testSuggestionsOnlyOnTheExactOriginAndFillingFiresEvents") { try await caseSuggestionsOnlyOnTheExactOriginAndFillingFiresEvents() }
        try await scenario("AdversarialPasswordsE2ETests.testOriginsNeverMixAcrossPortsHostSpellingsAndSchemes") { try await caseOriginsNeverMixAcrossPortsHostSpellingsAndSchemes() }
    }

    func caseSuggestionsOnlyOnTheExactOriginAndFillingFiresEvents() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        registerLoginPages()
        let manager = try manager
        let profileID = try profileID
        let origin = origin()
        let password = "Fake-fill-1"
        await manager.backend.save(profileID: profileID, origin: origin, username: "alice", password: password)
        await manager.backend.save(profileID: profileID, origin: origin, username: "bob", password: "Fake-fill-2")
        let tab = try await openTabAndWait(fixtureURL("/m12c/login"))
        let web = try webView(of: tab)

        // Focus by a real click: suggestions under the field, user names only.
        try await focus("#user", in: tab, window: window)
        let shown = await waitUntil { self.suggestionsCard(in: window) != nil }
        XCTAssertTrue(shown, "Focusing the user name field shows the saved logins")
        var card = try XCTUnwrap(suggestionsCard(in: window))
        XCTAssertEqual(card.rows.map { $0.label.stringValue }, ["alice", "bob"])
        XCTAssertEqual((driver.findView(identifier: "aere.passwordSuggestion.0", in: window) as? PasswordSuggestionRowView)?.login.username, "alice")
        let userCenter = try await visibleCenter(of: "#user", in: web)
        let user = try XCTUnwrap(userCenter)
        let fieldBottom = web.convert(NSPoint(x: user.x, y: user.y + 16), to: card.superview)
        XCTAssertGreaterThan(card.frame.minY, fieldBottom.y - 2, "The card sits under the field")
        XCTAssertLessThan(card.frame.minY, fieldBottom.y + 30)
        let empty = try await inputValue("#pass", in: tab)
        XCTAssertEqual(empty, "", "Nothing is filled without a choice")
        try assertNoLeak(password, in: window, "suggestions")
        await saveComposedSnapshot(window: window, "m12c-suggestions-light")

        // Esc (a real key) dismisses; a click on the field brings it back.
        driver.pressKey("\u{1b}", keyCode: 53, in: window)
        XCTAssertNil(suggestionsCard(in: window), "Esc dismisses the suggestions")
        let focusedAfterEsc = (try await js("document.activeElement && document.activeElement.id", in: tab)) as? String
        XCTAssertEqual(focusedAfterEsc, "user", "The field keeps its focus")
        try await click("#user", in: web)
        let back = await waitUntil { self.suggestionsCard(in: window) != nil }
        XCTAssertTrue(back, "A click on the focused field shows them again")
        card = try XCTUnwrap(suggestionsCard(in: window))

        // ↓ ↓ Return (real keys): fills bob, firing input and change events the page sees.
        _ = try await js("window.resetCounts(); 0", in: tab)
        driver.pressKey(String(UnicodeScalar(NSDownArrowFunctionKey)!), keyCode: 125, in: window)
        driver.pressKey(String(UnicodeScalar(NSDownArrowFunctionKey)!), keyCode: 125, in: window)
        XCTAssertEqual(card.highlighted, 1)
        driver.pressReturn(in: window)
        let filledBob = await waitUntilAsync { (try? await self.inputValue("#pass", in: tab)) == "Fake-fill-2" }
        XCTAssertTrue(filledBob, "Return filled the highlighted login")
        let bobName = try await inputValue("#user", in: tab)
        XCTAssertEqual(bobName, "bob")
        XCTAssertEqual(manager.lastFillResult, "username,password")
        XCTAssertNil(suggestionsCard(in: window), "Choosing closes the card")
        let counts = try await pageCounts(in: tab)
        XCTAssertGreaterThanOrEqual(counts["userInput"] ?? 0, 1, "input fired on the user name: \(counts)")
        XCTAssertGreaterThanOrEqual(counts["userChange"] ?? 0, 1)
        XCTAssertGreaterThanOrEqual(counts["passInput"] ?? 0, 1)
        XCTAssertGreaterThanOrEqual(counts["passChange"] ?? 0, 1)
        XCTAssertEqual(tab.state.url?.path(), "/m12c/login", "Filling doesn't submit")

        // A real click on a row fills that login.
        _ = try await setInputValue("#user", "", in: tab)
        _ = try await setInputValue("#pass", "", in: tab)
        try await focus("#pass", in: tab, window: window)
        _ = await waitUntil { self.suggestionsCard(in: window) != nil }
        window.layoutIfNeeded()
        let row = try XCTUnwrap(suggestionsCard(in: window)?.rows.first)
        XCTAssertEqual(row.accessibilityIdentifier(), "aere.passwordSuggestion.0")
        let rowHit = try XCTUnwrap(window.contentView).hitTest(window.contentView!.superview?.convert(windowCenter(of: row), from: nil)
                                                                ?? windowCenter(of: row))
        XCTAssertIdentical(rowHit, row, "The click lands on the row")
        // Clicks on a card that has only just appeared are ignored (QA: "click twice" bait).
        try await Task.sleep(for: .seconds(PasswordSuggestionsLayer.clickDelay + 0.15))
        driver.clickInWindow(at: windowCenter(of: row), in: window)
        let filledAlice = await waitUntilAsync { (try? await self.inputValue("#pass", in: tab)) == password }
        XCTAssertTrue(filledAlice, "A click on the row fills it")
        let aliceName = try await inputValue("#user", in: tab)
        XCTAssertEqual(aliceName, "alice")

        // A click elsewhere in the window dismisses.
        try await focus("#user", in: tab, window: window)
        driver.pressKey("\u{1b}", keyCode: 53, in: window)
        try await click("#user", in: web)
        _ = await waitUntil { self.suggestionsCard(in: window) != nil }
        let sidebar = try XCTUnwrap(driver.findView(identifier: "aere.sidebar", in: window))
        driver.clickInWindow(at: NSPoint(x: windowCenter(of: sidebar).x, y: sidebar.convert(sidebar.bounds, to: nil).minY + 20),
                             in: window)
        XCTAssertNil(suggestionsCard(in: window), "A click elsewhere dismisses the suggestions")

        // The other loopback origin (localhost) has no saved logins: nothing is suggested.
        let other = try await openTabAndWait(fixtureURL("/m12c/login", secondary: true))
        let before = manager.events.count
        try await focus("#user", in: other, window: window)
        try await quietPeriod() // nothing-happens wait: 0.4 s observation window (no app constant; page messages arrive in ms)
        XCTAssertNil(suggestionsCard(in: window), "127.0.0.1's logins aren't offered on localhost")
        XCTAssertFalse(manager.events.dropFirst(before).contains { $0.hasPrefix("suggested") })

        // A cross-origin iframe never gets suggestions, and its submit is never offered.
        await manager.backend.save(profileID: profileID, origin: self.origin(secondary: true), username: "frame-user",
                                   password: "Fake-frame-1")
        let src = fixtureURL("/m12c/login", secondary: true).absoluteString
        let host = try await openTabAndWait(fixtureURL("/m12c/frame-host?src=\(src)"))
        let hostWeb = try webView(of: host)
        _ = await waitUntilAsync { (try? await self.js("document.getElementById('frame').contentWindow ? 1 : 0", in: host)) as? Int == 1 }
        try await Task.sleep(for: .seconds(0.5))
        let frameRectValue = try await js("(() => { const r = document.getElementById('frame').getBoundingClientRect(); return [r.left, r.top]; })()",
                                          in: host)
        let frameRect = try XCTUnwrap(frameRectValue as? [Double])
        window.makeFirstResponder(hostWeb)
        let inFrame = NSPoint(x: (frameRect[0] + 20 + 60) * hostWeb.pageZoom, y: (frameRect[1] + 20 + 18) * hostWeb.pageZoom)
        let eventsBefore = manager.events.count
        driver.clickDirectly(hostWeb, at: hostWeb.convert(inFrame, to: nil))
        try await Task.sleep(for: .seconds(0.5))
        driver.typeKeys("mallory", in: window)
        driver.pressKey("\t", keyCode: 48, in: window)
        driver.typeKeys("Fake-frame-2", in: window)
        driver.pressReturn(in: window)
        let frameSubmitted = await waitUntil(timeout: 8) {
            self.fixtureServer.recordedRequests.contains { $0.path == "/m12c/session" && $0.origin == .secondary }
        }
        XCTAssertTrue(frameSubmitted, "The iframe's form was typed into and submitted")
        try await quietPeriod() // nothing-happens wait: 0.4 s observation window (no app constant; page messages arrive in ms)
        XCTAssertNil(suggestionsCard(in: window), "No suggestions inside a cross-origin iframe")
        XCTAssertNil(host.state.passwordOffer, "A login inside an iframe is never offered")
        XCTAssertFalse(manager.events.dropFirst(eventsBefore).contains { $0.hasPrefix("suggested") || $0.hasPrefix("offered") },
                       "\(manager.events.dropFirst(eventsBefore))")
    }

    // MARK: 4. Origins

    func caseOriginsNeverMixAcrossPortsHostSpellingsAndSchemes() async throws {
        let window = launch()
        let manager = try manager
        let other = LocalHTTPFixtureServer()
        try other.start()
        defer { other.stop() }
        registerPages(on: other, otherOrigin: fixtureServer.primaryBaseURL)
        let otherOrigin = origin(of: other.primaryBaseURL)
        XCTAssertNotEqual(otherOrigin, primaryOrigin)
        let port = try XCTUnwrap(fixtureServer.secondaryBaseURL.port)
        let ipv6Base = try XCTUnwrap(URL(string: "http://[::1]:\(port)"))
        let ipv6Origin = origin(of: ipv6Base)
        XCTAssertEqual(ipv6Origin, "http://[::1]:\(port)")
        XCTAssertTrue(PasswordPolicy.allowsPasswords(origin: ipv6Origin))
        try await save("alice", "Fake-qa-origin-1", origin: primaryOrigin)
        try await save("ipv6-user", "Fake-qa-origin-2", origin: ipv6Origin)

        func suggested(at url: URL) async throws -> [String] {
            let tab = try await openTabAndWait(url)
            try await focus("#user", in: tab, window: window)
            try await quietPeriod() // nothing-happens wait: 0.4 s observation window (no app constant; page messages arrive in ms)
            let names = suggestionsCard(in: window)?.rows.map { $0.label.stringValue } ?? []
            driver.pressKey("\u{1b}", keyCode: 53, in: window)
            return names
        }
        let samePort = try await suggested(at: fixtureURL("/qa/login"))
        XCTAssertEqual(samePort, ["alice"])
        let otherPort = try await suggested(at: URL(string: other.primaryBaseURL.absoluteString + "/qa/login")!)
        XCTAssertEqual(otherPort, [], "127.0.0.1 on another port is another origin")
        let localhost = try await suggested(at: fixtureURL("/qa/login", secondary: true))
        XCTAssertEqual(localhost, [], "localhost is neither 127.0.0.1 nor [::1]")
        let ipv6 = try await suggested(at: URL(string: ipv6Base.absoluteString + "/qa/login")!)
        XCTAssertEqual(ipv6, ["ipv6-user"], "[::1] gets only its own logins")

        // A login submitted on the other port is saved for that port only.
        let tab = try await openTabAndWait(URL(string: other.primaryBaseURL.absoluteString + "/qa/login")!)
        try await typeLogin("porter", "Fake-qa-origin-3", in: tab, window: window)
        driver.pressReturn(in: window)
        let offerFound = await waitForOffer(on: tab)
        let offer = try XCTUnwrap(offerFound)
        XCTAssertEqual(offer.origin, otherOrigin)
        offer.respond(.save)
        let saved = await waitUntilAsync { (try? await self.stored("porter", origin: otherOrigin)) == "Fake-qa-origin-3" }
        XCTAssertTrue(saved)
        let leaked = try await stored("porter", origin: primaryOrigin)
        XCTAssertNil(leaked)

        // http and https of one host are different origins; https on loopback is allowed, plain http elsewhere isn't.
        XCTAssertNotEqual(PasswordPolicy.origin(of: URL(string: "https://127.0.0.1:\(port)/")),
                          PasswordPolicy.origin(of: URL(string: "http://127.0.0.1:\(port)/")))
        XCTAssertEqual(PasswordPolicy.origin(of: URL(string: "http://LOCALHOST:\(port)/")), "http://localhost:\(port)")
        XCTAssertNil(PasswordPolicy.origin(of: URL(string: "javascript:alert(1)")))
        XCTAssertNil(PasswordPolicy.origin(of: URL(string: "blob:http://127.0.0.1/abc")), "blob: URLs have no password origin")

        // A data: page: no origin, so no suggestions and no offer.
        let before = manager.events.count
        let dataHTML = "<title>Data</title><form method=post action=http://127.0.0.1/><input id=user style='font-size: 18px'>"
            + "<input id=pass type=password style='font-size: 18px'><button id=submit>Go</button></form>"
        let encoded = try XCTUnwrap(dataHTML.addingPercentEncoding(withAllowedCharacters: .alphanumerics))
        let dataTab = try browser.openTab(url: try XCTUnwrap(URL(string: "data:text/html;charset=utf-8," + encoded)))
        let dataLoaded = await waitForLoad(of: dataTab, title: "Data")
        XCTAssertTrue(dataLoaded)
        try await type("datauser", into: "#user", in: dataTab, window: window)
        try await type("Fake-qa-data", into: "#pass", in: dataTab, window: window)
        _ = try await js("document.querySelector('form').addEventListener('submit', (e) => e.preventDefault()); 0", in: dataTab)
        driver.pressReturn(in: window)
        try await quietPeriod() // nothing-happens wait: 0.4 s observation window (no app constant; page messages arrive in ms)
        XCTAssertNil(dataTab.state.passwordOffer, "A data: page is never offered")
        XCTAssertNil(suggestionsCard(in: window))
        XCTAssertFalse(events(since: before).contains { $0.hasPrefix("suggested") || $0.hasPrefix("offered") },
                       "\(events(since: before))")
    }

    /// Incognito And Profiles Keep Logins Apart. Merged cases, run in order (each starts its own session):
    ///  - PasswordsSmokeE2ETests.testIncognitoNeverOffersFillsOrOpensTheCard (caseIncognitoNeverOffersFillsOrOpensTheCard)
    ///  - PasswordsSmokeE2ETests.testProfilesKeepTheirOwnLoginsAndDeletingAProfileRemovesThem (caseProfilesKeepTheirOwnLoginsAndDeletingAProfileRemovesThem)
    func testIncognitoAndProfilesKeepLoginsApart() async throws {
        try await scenario("PasswordsSmokeE2ETests.testIncognitoNeverOffersFillsOrOpensTheCard") { try await caseIncognitoNeverOffersFillsOrOpensTheCard() }
        try await scenario("PasswordsSmokeE2ETests.testProfilesKeepTheirOwnLoginsAndDeletingAProfileRemovesThem") { try await caseProfilesKeepTheirOwnLoginsAndDeletingAProfileRemovesThem() }
    }

    func caseIncognitoNeverOffersFillsOrOpensTheCard() async throws {
        _ = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        registerLoginPages()
        let manager = try manager
        let incognito = AereAppController.shared.openIncognitoWindow()
        defer { incognito.window?.close() }
        let window = try XCTUnwrap(incognito.window)
        let tab = incognito.openTab(url: fixtureURL("/m12c/login"))
        let loaded = await waitForLoad(of: tab, title: "Login")
        XCTAssertTrue(loaded)
        XCTAssertTrue(tab.profile.isIncognito)

        // A login the incognito profile would match (put there directly): never suggested.
        await manager.backend.save(profileID: tab.profile.id, origin: origin(), username: "secret", password: "Fake-incognito-1")
        let before = manager.events.count
        try await focus("#user", in: tab, window: window)
        try await quietPeriod() // nothing-happens wait: 0.4 s observation window (no app constant; page messages arrive in ms)
        XCTAssertNil(suggestionsCard(in: window), "Incognito never fills")
        try await type("zoe", into: "#user", in: tab, window: window)
        try await type("Fake-incognito-2", into: "#pass", in: tab, window: window)
        driver.pressReturn(in: window)
        let refused = try await waitForEvent("refused incognito", after: before)
        XCTAssertTrue(refused, "Incognito never offers to save: \(manager.events.suffix(3))")
        _ = await waitForLoad(of: tab, title: "Welcome")
        XCTAssertNil(tab.state.passwordOffer)
        XCTAssertNil(promptBanner(in: window))
        XCTAssertFalse(manager.events.dropFirst(before).contains { $0.hasPrefix("suggested") || $0.hasPrefix("offered") })

        // The card is refused (and not offered in the Command Bar).
        incognito.showPasswords()
        incognito.run(.passwords)
        XCTAssertEqual(incognito.refusedPasswordRequests, 2)
        XCTAssertNil(driver.findView(identifier: "aere.passwordsCard", in: window))
        XCTAssertFalse(incognito.availableCommands.contains(.passwords))
        let normal = await manager.logins(profileID: try profileID)
        XCTAssertEqual(normal, [], "Nothing reached the normal profile")
    }

    func caseProfilesKeepTheirOwnLoginsAndDeletingAProfileRemovesThem() async throws {
        let storage = UUID()
        var window = relaunchSession(storageID: storage, arguments: ["-AppleInterfaceStyle", "Light"])
        registerLoginPages()
        var manager = try manager
        let personal = try profileID
        let origin = origin()
        await manager.backend.save(profileID: personal, origin: origin, username: "alice", password: "Fake-profile-1")
        manager.addException(profileID: personal, origin: "https://never.example")

        // A second profile sees none of the first one's logins.
        let (work, space) = try makeWorkSpace(in: try browser)
        try browser.switchToSpace(space.id)
        let tab = try await openTabAndWait(fixtureURL("/m12c/login"))
        XCTAssertEqual(tab.profile.id, work.id)
        try await focus("#user", in: tab, window: window)
        try await quietPeriod() // nothing-happens wait: 0.4 s observation window (no app constant; page messages arrive in ms)
        XCTAssertNil(suggestionsCard(in: window), "Another profile's logins are never suggested")
        try browser.showPasswords()
        let cardFound = await passwordsCard(in: window)
        let card = try XCTUnwrap(cardFound)
        XCTAssertEqual(card.shownLogins, [])
        XCTAssertEqual(card.shownExceptions, [], "Exceptions are per profile too")
        try browser.dismissOverlay()

        // A login saved in the Work profile stays there.
        try await typeLogin("worker", "Fake-profile-2", in: tab, window: window)
        driver.pressReturn(in: window)
        _ = await waitForOffer(on: tab)
        try await pressBanner("aere.passwordSaveButton", in: window)
        let saved = await waitUntilAsync { (try? await self.savedPassword("worker", origin: origin, profileID: work.id)) == "Fake-profile-2" }
        XCTAssertTrue(saved)
        manager.addException(profileID: work.id, origin: "https://work.example")
        let personalLogins = await manager.logins(profileID: personal)
        XCTAssertEqual(personalLogins.map(\.username), ["alice"])

        // Deleting the profile deletes its logins and exceptions.
        try workspace.deleteProfile(work.id)
        let gone = await waitUntilAsync { await manager.backend.logins(profileID: work.id).isEmpty }
        XCTAssertTrue(gone, "The deleted profile's logins are gone")
        XCTAssertFalse(manager.isException(profileID: work.id, origin: "https://work.example"))
        let store = try XCTUnwrap(workspace.store)
        let rows = await waitUntilAsync { await store.storedPasswordExceptions().map(\.profileID) == [personal] }
        XCTAssertTrue(rows, "Only the remaining profile's exception is in SQLite")
        let kept = await manager.logins(profileID: personal)
        XCTAssertEqual(kept.map(\.username), ["alice"], "The other profile keeps its logins")

        // A relaunch with the same storage finds the logins (test store) and the exception (SQLite).
        window = relaunchSession(storageID: storage, arguments: ["-AppleInterfaceStyle", "Light"])
        registerLoginPages()
        manager = try self.manager
        XCTAssertEqual(try profileID, personal)
        let restored = await manager.logins(profileID: personal)
        XCTAssertEqual(restored.map(\.username), ["alice"])
        XCTAssertTrue(manager.isException(profileID: personal, origin: "https://never.example"))
        let again = try await openTabAndWait(fixtureURL("/m12c/login"))
        try await focus("#user", in: again, window: window)
        let suggested = await waitUntil { self.suggestionsCard(in: window) != nil }
        XCTAssertTrue(suggested, "Suggestions after a relaunch")
        // A fresh storage starts empty.
        _ = relaunchSession(storageID: nil)
        let fresh = await (try self.manager).logins(profileID: try profileID)
        XCTAssertEqual(fresh, [])
    }

    /// Passwords Card Lists Copies Deletes And Holds Five Hundred. Merged cases, run in order (each starts its own session):
    ///  - PasswordsSmokeE2ETests.testPasswordsCardListsSearchesCopiesAndDeletes (casePasswordsCardListsSearchesCopiesAndDeletes)
    ///  - AdversarialPasswordsE2ETests.testCopyingRefusesWithoutConfirmationAndHandlesDeletedLogins (caseCopyingRefusesWithoutConfirmationAndHandlesDeletedLogins)
    ///  - AdversarialPasswordsE2ETests.testFiveHundredLoginsStayUsableInTheCard (caseFiveHundredLoginsStayUsableInTheCard)
    func testPasswordsCardListsCopiesDeletesAndHoldsFiveHundred() async throws {
        try await scenario("PasswordsSmokeE2ETests.testPasswordsCardListsSearchesCopiesAndDeletes") { try await casePasswordsCardListsSearchesCopiesAndDeletes() }
        try await scenario("AdversarialPasswordsE2ETests.testCopyingRefusesWithoutConfirmationAndHandlesDeletedLogins") { try await caseCopyingRefusesWithoutConfirmationAndHandlesDeletedLogins() }
        try await scenario("AdversarialPasswordsE2ETests.testFiveHundredLoginsStayUsableInTheCard") { try await caseFiveHundredLoginsStayUsableInTheCard() }
    }

    func casePasswordsCardListsSearchesCopiesAndDeletes() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        let manager = try manager
        let profileID = try profileID
        let origin = origin()
        await manager.backend.save(profileID: profileID, origin: origin, username: "alice", password: "Fake-card-1")
        await manager.backend.save(profileID: profileID, origin: origin, username: "bob", password: "Fake-card-2")
        await manager.backend.save(profileID: profileID, origin: "https://example.com", username: "carol", password: "Fake-card-3")
        manager.addException(profileID: profileID, origin: "https://never.example")
        let general = NSPasteboard.general.changeCount
        let pasteboard = manager.pasteboard.pasteboard
        XCTAssertNotEqual(pasteboard.name, NSPasteboard.Name.general, "Tests copy to a private pasteboard")

        // Command Bar "passwords" opens the card.
        try runCommand("passwords", in: browser)
        let cardFound = await passwordsCard(in: window)
        let card = try XCTUnwrap(cardFound)
        XCTAssertNotNil(driver.findView(identifier: "aere.passwordsOverlay", in: window))
        XCTAssertEqual(card.shownLogins.map(\.username), ["alice", "bob", "carol"])
        XCTAssertEqual(card.shownLogins.map(\.host), ["127.0.0.1:\(fixtureServer.primaryBaseURL.port!)",
                                                      "127.0.0.1:\(fixtureServer.primaryBaseURL.port!)", "example.com"])
        XCTAssertEqual(card.shownExceptions.map(\.origin), ["https://never.example"])
        for id in ["aere.passwordRow.2", "aere.passwordCopyUsername.0", "aere.passwordCopyPassword.0", "aere.passwordDelete.0",
                   "aere.passwordsSearchField", "aere.passwordsList", "aere.passwordException.0"] {
            XCTAssertNotNil(driver.findView(identifier: id, in: window), id)
        }
        XCTAssertEqual(driver.findView(identifier: "aere.passwordRow.0", in: window)?.accessibilityValue() as? String,
                       "alice @ \(origin)")

        // Search by real keys: user names and sites.
        let field = try textField("aere.passwordsSearchField", in: window)
        if field.currentEditor() == nil { window.makeFirstResponder(field) }
        driver.typeKeys("car", in: window)
        XCTAssertEqual(card.shownLogins.map(\.username), ["carol"])
        XCTAssertEqual(card.shownExceptions, [])
        driver.typeText("example", into: field)
        XCTAssertEqual(card.shownLogins.map(\.username), ["carol"])
        XCTAssertEqual(card.shownExceptions.map(\.origin), ["https://never.example"])
        driver.typeText("nobody", into: field)
        XCTAssertFalse(try XCTUnwrap(driver.findView(identifier: "aere.passwordsEmptyLabel", in: window)).isHidden)
        driver.typeText("", into: field)
        XCTAssertEqual(card.shownLogins.count, 3)

        // Copy user name: no confirmation needed.
        XCTAssertTrue(driver.pressElement(identifier: "aere.passwordCopyUsername.0", in: window))
        XCTAssertEqual(pasteboard.string(forType: .string), "alice")
        XCTAssertEqual(manager.authenticationRequests, 0)

        // Copy password, confirmation denied: nothing copied.
        manager.authenticationResponder = { _ in false }
        XCTAssertTrue(driver.pressElement(identifier: "aere.passwordCopyPassword.0", in: window))
        let denied = await waitUntil { card.statusLabel.stringValue.hasPrefix("Couldn't confirm") }
        XCTAssertTrue(denied, card.statusLabel.stringValue)
        XCTAssertEqual(manager.authenticationRequests, 1)
        XCTAssertEqual(pasteboard.string(forType: .string), "alice", "A denied confirmation copies nothing")

        // Allowed: the password, marked concealed.
        var reasons: [String] = []
        manager.authenticationResponder = { reason in reasons.append(reason); return true }
        XCTAssertTrue(driver.pressElement(identifier: "aere.passwordCopyPassword.0", in: window))
        let copied = await waitUntil { pasteboard.string(forType: .string) == "Fake-card-1" }
        XCTAssertTrue(copied)
        XCTAssertEqual(manager.authenticationRequests, 2)
        XCTAssertEqual(reasons, ["copy the password for 127.0.0.1:\(fixtureServer.primaryBaseURL.port!)"])
        XCTAssertTrue(pasteboard.types?.contains(PasswordPasteboard.concealedType) == true, "Marked concealed")
        XCTAssertTrue(card.statusLabel.stringValue.hasPrefix("Copied the password"))
        try assertNoLeak("Fake-card-1", in: window, "after copying")

        // Within five minutes another copy asks nothing; after, or in a reopened card, it asks again.
        XCTAssertTrue(driver.pressElement(identifier: "aere.passwordCopyPassword.1", in: window))
        _ = await waitUntil { pasteboard.string(forType: .string) == "Fake-card-2" }
        XCTAssertEqual(manager.authenticationRequests, 2, "Still confirmed")
        card.unlockedUntil = Date(timeIntervalSinceNow: -1)
        XCTAssertTrue(driver.pressElement(identifier: "aere.passwordCopyPassword.2", in: window))
        _ = await waitUntil { pasteboard.string(forType: .string) == "Fake-card-3" }
        XCTAssertEqual(manager.authenticationRequests, 3, "Asked again after five minutes")

        // A copied password leaves the pasteboard after the delay, unless something else was copied since.
        manager.pasteboard.clearDelay = 0.4
        XCTAssertTrue(driver.pressElement(identifier: "aere.passwordCopyPassword.0", in: window))
        _ = await waitUntil { pasteboard.string(forType: .string) == "Fake-card-1" }
        let cleared = await waitUntil(timeout: 3) { pasteboard.string(forType: .string) == nil }
        XCTAssertTrue(cleared, "The password was cleared from the pasteboard")
        XCTAssertTrue(driver.pressElement(identifier: "aere.passwordCopyPassword.0", in: window))
        _ = await waitUntil { pasteboard.string(forType: .string) == "Fake-card-1" }
        XCTAssertTrue(driver.pressElement(identifier: "aere.passwordCopyUsername.1", in: window))
        try await quietPeriod() // nothing-happens wait: 0.4 s observation window (no app constant; page messages arrive in ms)
        XCTAssertEqual(pasteboard.string(forType: .string), "bob", "Something copied since is left alone")
        XCTAssertEqual(NSPasteboard.general.changeCount, general, "The general pasteboard was never touched")

        browser.dismissOverlay()
        browser.showPasswords()
        let reopenedFound = await passwordsCard(in: window)
        let reopened = try XCTUnwrap(reopenedFound)
        XCTAssertFalse(reopened.isUnlocked, "A reopened card asks again")
        XCTAssertTrue(driver.pressElement(identifier: "aere.passwordCopyPassword.0", in: window))
        _ = await waitUntil { manager.authenticationRequests == 4 }
        XCTAssertEqual(manager.authenticationRequests, 4)

        // × asks who it is (a refusal deletes nothing), then deletes; Undo brings the same password back.
        reopened.unlockedUntil = nil
        manager.authenticationResponder = { _ in false }
        XCTAssertTrue(driver.pressElement(identifier: "aere.passwordDelete.1", in: window))
        let wasRefused = await waitUntil { reopened.statusLabel.stringValue.contains("nothing was deleted") }
        XCTAssertTrue(wasRefused, reopened.statusLabel.stringValue)
        let kept = try await savedPassword("bob", origin: origin, profileID: profileID)
        XCTAssertEqual(kept, "Fake-card-2")
        XCTAssertTrue(browser.undoToasts.isEmpty)
        manager.authenticationResponder = { reason in reasons.append(reason); return true }
        XCTAssertTrue(driver.pressElement(identifier: "aere.passwordDelete.1", in: window))
        let gone = await waitUntil { reopened.shownLogins.map(\.username) == ["alice", "carol"] && !browser.undoToasts.isEmpty }
        XCTAssertTrue(gone, "\(reopened.shownLogins.map(\.username))")
        XCTAssertTrue(browser.undoToasts.last?.message.hasPrefix("Deleted the password for bob on ") == true)
        XCTAssertTrue(driver.pressElement(identifier: "aere.undoToast.undo", in: window))
        let isBack = await waitUntil { reopened.shownLogins.map(\.username) == ["alice", "bob", "carol"] }
        XCTAssertTrue(isBack, "\(reopened.shownLogins.map(\.username))")
        let sameAsBefore = try await savedPassword("bob", origin: origin, profileID: profileID)
        XCTAssertEqual(sameAsBefore, "Fake-card-2")
        XCTAssertTrue(reasons.last?.hasPrefix("delete the password for ") == true, "\(reasons)")
        // The list is made again while bob's menu is up: Delete still hits bob, by his id.
        let bob = try XCTUnwrap(driver.findView(identifier: "aere.passwordDelete.1", in: window)?.superview as? PasswordRowView)
        let menu = try rightClickMenu(on: bob)
        XCTAssertEqual(ItemMenuRule.problems(in: menu, needs: [.open, .delete]), [], "\(menu.items.map(\.title))")
        reopened.show(logins: reopened.logins.reversed(), exceptions: [])
        try press("aere.menu.password.delete", in: menu)
        let deleted = await waitUntilAsync { (try? await self.savedPassword("bob", origin: origin, profileID: profileID)) == nil }
        XCTAssertTrue(deleted)
        let relisted = await waitUntil { reopened.shownLogins.map(\.username) == ["alice", "carol"] }
        XCTAssertTrue(relisted, "\(reopened.shownLogins.map(\.username))")
        let newerThanUndo = await waitUntil { !browser.undoToasts.isEmpty }
        XCTAssertTrue(newerThanUndo)

        // Esc closes it.
        driver.pressKey("\u{1b}", keyCode: 53, in: window)
        XCTAssertNil(driver.findView(identifier: "aere.passwordsCard", in: window))
    }

    // MARK: 10. Copying

    func caseCopyingRefusesWithoutConfirmationAndHandlesDeletedLogins() async throws {
        let window = launch()
        let browser = try browser
        let manager = try manager
        let profileID = try profileID
        try await save("alice", "Fake-qa-copy-1", origin: primaryOrigin)
        try await save("bob", "Fake-qa-copy-2", origin: primaryOrigin)
        let general = NSPasteboard.general.changeCount
        let pasteboard = manager.pasteboard.pasteboard

        browser.showPasswords()
        let cardFound = await passwordsCard(in: window)
        let card = try XCTUnwrap(cardFound)

        // No responder at all (as if LocalAuthentication failed): nothing copied.
        manager.authenticationResponder = nil
        let count = pasteboard.changeCount
        XCTAssertTrue(driver.pressElement(identifier: "aere.passwordCopyPassword.0", in: window))
        let denied = await waitUntil { card.statusLabel.stringValue.hasPrefix("Couldn't confirm") }
        XCTAssertTrue(denied)
        XCTAssertEqual(pasteboard.changeCount, count, "Denied: the pasteboard wasn't touched")
        XCTAssertFalse(card.isUnlocked)

        // Allowed: asked once, copied as concealed.
        var asked = 0
        manager.authenticationResponder = { _ in asked += 1; return true }
        XCTAssertTrue(driver.pressElement(identifier: "aere.passwordCopyPassword.0", in: window))
        _ = await waitUntil { pasteboard.string(forType: .string) == "Fake-qa-copy-1" }
        XCTAssertEqual(asked, 1)
        XCTAssertTrue(pasteboard.types?.contains(PasswordPasteboard.concealedType) == true)

        // A login deleted elsewhere while the card shows it: copying says so and copies nothing.
        await manager.backend.delete(profileID: profileID, origin: primaryOrigin, username: "bob")
        let before = pasteboard.changeCount
        XCTAssertTrue(driver.pressElement(identifier: "aere.passwordCopyPassword.1", in: window))
        let gone = await waitUntil { card.statusLabel.stringValue.hasPrefix("That password isn't saved") }
        XCTAssertTrue(gone, card.statusLabel.stringValue)
        XCTAssertEqual(pasteboard.changeCount, before, "Nothing copied for a deleted login")
        let relisted = await waitUntil { card.shownLogins.map(\.username) == ["alice"] }
        XCTAssertTrue(relisted, "The list catches up")

        // The copy is cleared after the delay; quitting clears a pending one.
        manager.pasteboard.clearDelay = 0.3
        XCTAssertTrue(driver.pressElement(identifier: "aere.passwordCopyPassword.0", in: window))
        _ = await waitUntil { pasteboard.string(forType: .string) == "Fake-qa-copy-1" }
        let cleared = await waitUntil(timeout: 3) { pasteboard.string(forType: .string) == nil }
        XCTAssertTrue(cleared)
        manager.pasteboard.clearDelay = 60
        XCTAssertTrue(driver.pressElement(identifier: "aere.passwordCopyPassword.0", in: window))
        _ = await waitUntil { pasteboard.string(forType: .string) == "Fake-qa-copy-1" }
        let pending = try XCTUnwrap(manager.pasteboard.pendingClearChangeCount)
        manager.pasteboard.clearIfUnchanged(since: pending)
        XCTAssertNil(pasteboard.string(forType: .string), "Quitting (the same clear) takes a pending copy away")
        XCTAssertEqual(NSPasteboard.general.changeCount, general, "The general pasteboard was never touched")
        try assertNoPassword("Fake-qa-copy-1", in: window)
    }

    // MARK: 9. Many logins

    func caseFiveHundredLoginsStayUsableInTheCard() async throws {
        let window = launch()
        let browser = try browser
        let profileID = try profileID
        for i in 0..<500 {
            try await save(String(format: "user%03d", i), "Fake-many-\(i)", origin: String(format: "https://site-%03d.example", i),
                           profileID: profileID)
        }
        for i in 0..<30 { try await save("local\(i)", "Fake-local-\(i)", origin: primaryOrigin, profileID: profileID) }

        var start = Date()
        browser.showPasswords()
        let found = await passwordsCard(in: window, timeout: 10)
        let card = try XCTUnwrap(found)
        let openTime = Date().timeIntervalSince(start)
        XCTAssertEqual(card.shownLogins.count, 530)
        XCTAssertLessThan(openTime, 3, "Opening with 530 logins")
        window.layoutIfNeeded()
        XCTAssertLessThanOrEqual(card.frame.maxY, try XCTUnwrap(window.contentView).bounds.maxY, "The card fits the window")

        let field = try textField("aere.passwordsSearchField", in: window)
        start = Date()
        for text in ["s", "si", "sit", "site", "site-", "site-4", "site-49", "site-499"] { driver.typeText(text, into: field) }
        let searchTime = Date().timeIntervalSince(start) / 8
        XCTAssertEqual(card.shownLogins.map(\.username), ["user499"])
        XCTAssertLessThan(searchTime, 0.5, "Each keystroke's search")
        driver.typeText("", into: field)
        XCTAssertEqual(card.rows.count, 530)

        // The last row can be scrolled to and pressed.
        window.layoutIfNeeded()
        let last = try XCTUnwrap(card.rows.last)
        last.scrollToVisible(last.bounds)
        window.layoutIfNeeded()
        let root = try XCTUnwrap(window.contentView)
        let center = windowCenter(of: last.deleteButton)
        let hit = root.hitTest(root.superview?.convert(center, from: nil) ?? center)
        XCTAssertTrue(hit === last.deleteButton || hit?.isDescendant(of: last.deleteButton) == true,
                      "The last row's delete button is reachable (hit \(String(describing: hit)))")
        let lastLogin = last.login
        try manager.authenticationResponder = { _ in true }  // Touch ID first.
        last.deleteButton.performClick(nil)
        let deleted = await waitUntil { card.shownLogins.count == 529 && !card.shownLogins.contains(lastLogin) }
        XCTAssertTrue(deleted, "Deleted the last row")
        saveSnapshot(window: window, "m12c-qa-card-530-light")
        print(String(format: "M12C-METRIC passwords card open with 530 logins %.3f s, search per keystroke %.4f s", openTime, searchTime))
        browser.dismissOverlay()

        // 30 logins on one origin: the suggestion card shows six and fits.
        let tab = try await openTabAndWait(fixtureURL("/qa/login"))
        try await focus("#user", in: tab, window: window)
        let suggestionsFound = await waitForCard(in: window)
        let suggestions = try XCTUnwrap(suggestionsFound)
        XCTAssertEqual(suggestions.rows.count, 6)
        let layer = try XCTUnwrap(suggestions.superview)
        XCTAssertTrue(layer.bounds.contains(suggestions.frame), "Six rows fit in the pane")
    }

    /// Suggestions And Card Layout In Light And Dark. Merged cases, run in order (each starts its own session):
    ///  - PasswordsSmokeE2ETests.testPromptSuggestionsAndCardInLightAndDark (casePromptSuggestionsAndCardInLightAndDark)
    ///  - AdversarialPasswordsE2ETests.testSuggestionsCardStaysInsideANarrowWindowInLightAndDark (caseSuggestionsCardStaysInsideANarrowWindowInLightAndDark)
    func testSuggestionsAndCardLayoutInLightAndDark() async throws {
        try await scenario("PasswordsSmokeE2ETests.testPromptSuggestionsAndCardInLightAndDark") { try await casePromptSuggestionsAndCardInLightAndDark() }
        try await scenario("AdversarialPasswordsE2ETests.testSuggestionsCardStaysInsideANarrowWindowInLightAndDark") { try await caseSuggestionsCardStaysInsideANarrowWindowInLightAndDark() }
    }

    func casePromptSuggestionsAndCardInLightAndDark() async throws {
        for style in ["Light", "Dark"] {
            let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", style])
            registerLoginPages()
            let manager = try manager
            let profileID = try profileID
            let origin = origin()
            let browser = try browser
            await manager.backend.save(profileID: profileID, origin: origin, username: "sam", password: "Fake-look-1")
            await manager.backend.save(profileID: profileID, origin: origin, username: "a.very.long.user.name@example.com",
                                       password: "Fake-look-2")
            await manager.backend.save(profileID: profileID, origin: "https://accounts.example.co.uk", username: "",
                                       password: "Fake-look-3")
            manager.addException(profileID: profileID, origin: "https://never.example")
            let tab = try await openTabAndWait(fixtureURL("/m12c/login"))
            let dark = style == "Dark"

            try await focus("#user", in: tab, window: window)
            _ = await waitUntil { self.suggestionsCard(in: window) != nil }
            let suggestions = try XCTUnwrap(suggestionsCard(in: window))
            window.layoutIfNeeded()
            suggestions.layoutSubtreeIfNeeded()
            XCTAssertEqual(AereTheme.Swatch.isDark(suggestions.effectiveAppearance), dark)
            for row in suggestions.rows {
                XCTAssertLessThanOrEqual(row.label.frame.maxX, row.bounds.maxX, "Row labels stay inside the card")
            }
            await saveComposedSnapshot(window: window, "m12c-suggestions-\(style.lowercased())")
            driver.pressKey("\u{1b}", keyCode: 53, in: window)

            try await typeLogin("newcomer", "Fake-look-4", in: tab, window: window)
            driver.pressReturn(in: window)
            _ = await waitForOffer(on: tab)
            _ = await waitForLoad(of: tab, title: "Welcome")
            let banner = try XCTUnwrap(promptBanner(in: window))
            XCTAssertEqual(AereTheme.Swatch.isDark(banner.effectiveAppearance), dark)
            window.layoutIfNeeded()
            let card = banner.cardFrame
            for id in ["aere.passwordSaveButton", "aere.passwordNeverButton", "aere.passwordNotNowButton"] {
                let control = try button(id, in: window)
                XCTAssertTrue(card.contains(control.frame.insetBy(dx: 1, dy: 1)), "\(id) inside the banner")
            }
            let never = try button("aere.passwordNeverButton", in: window).frame
            let notNow = try button("aere.passwordNotNowButton", in: window).frame
            XCTAssertFalse(never.intersects(notNow), "Banner buttons don't overlap")
            try assertNoLeak("Fake-look-4", in: window, "\(style) banner")
            await saveComposedSnapshot(window: window, "m12c-save-prompt-\(style.lowercased())")
            try await pressBanner("aere.passwordNotNowButton", in: window)

            browser.showPasswords()
            let passwordsFound = await passwordsCard(in: window)
        let passwords = try XCTUnwrap(passwordsFound)
            XCTAssertEqual(AereTheme.Swatch.isDark(passwords.effectiveAppearance), dark)
            XCTAssertEqual(passwords.shownLogins.count, 3)
            window.layoutIfNeeded()
            passwords.layoutSubtreeIfNeeded()
            for row in passwords.rows {
                XCTAssertLessThanOrEqual(row.hostLabel.frame.maxX, row.copyUsernameButton.frame.minX, "Text stops before the buttons")
            }
            XCTAssertEqual(passwords.rows.first { $0.login.username.isEmpty }?.detailLabel.stringValue, "No user name")
            XCTAssertTrue(passwords.rows.first { $0.login.username.isEmpty }?.copyUsernameButton.isEnabled == false)
            XCTAssertTrue(passwords.frame.maxY <= window.contentView!.bounds.maxY, "The card fits the window")
            try assertNoLeak("Fake-look-1", in: window, "\(style) card")
            saveSnapshot(window: window, "m12c-passwords-card-\(style.lowercased())")
            browser.dismissOverlay()
        }
    }

    // MARK: 13. Layout at the edges

    func caseSuggestionsCardStaysInsideANarrowWindowInLightAndDark() async throws {
        for style in ["Light", "Dark"] {
            let window = launch(style)
            try await save("sam", "Fake-qa-edge-1", origin: primaryOrigin)
            try await save("a.rather.long.user.name.for.the.edge.case@example.com", "Fake-qa-edge-2", origin: primaryOrigin)
            var frame = window.frame
            frame.size = NSSize(width: 760, height: 520)
            window.setFrame(frame, display: true)
            window.layoutIfNeeded()

            // Fields in the bottom-right corner: the card opens above, inside the pane.
            let tab = try await openTabAndWait(fixtureURL("/qa/corner"))
            try await focus("#pass", in: tab, window: window)
            let cardFound = await waitForCard(in: window)
            let card = try XCTUnwrap(cardFound)
            let layer = try XCTUnwrap(card.superview)
            XCTAssertTrue(layer.bounds.insetBy(dx: -0.5, dy: -0.5).contains(card.frame),
                          "\(style): the card stays inside the page (\(card.frame) in \(layer.bounds))")
            let web = try webView(of: tab)
            let fieldFound = try await visibleCenter(of: "#pass", in: web)
            let field = try XCTUnwrap(fieldFound)
            let fieldInLayer = layer.convert(web.convert(field, to: nil), from: nil)
            XCTAssertLessThan(card.frame.maxY, fieldInLayer.y, "\(style): no room below, so it opens above the field")
            XCTAssertEqual(AereTheme.Swatch.isDark(card.effectiveAppearance), style == "Dark")
            for row in card.rows { XCTAssertLessThanOrEqual(row.label.frame.maxX, row.bounds.maxX) }
            await saveComposedSnapshot(window: window, "m12c-qa-suggestions-corner-\(style.lowercased())")
            driver.pressKey("\u{1b}", keyCode: 53, in: window)

            // Page zoom 150 %: the card still sits right under the field.
            let zoomed = try await openTabAndWait(fixtureURL("/qa/login"))
            let zoomWeb = try webView(of: zoomed)
            zoomWeb.pageZoom = 1.5
            let zoomedFrame = await nextFrame(in: zoomWeb)
            XCTAssertTrue(zoomedFrame, "The page rendered a frame at 150 % zoom")
            try await focus("#user", in: zoomed, window: window)
            let zoomCardFound = await waitForCard(in: window)
            let zoomCard = try XCTUnwrap(zoomCardFound)
            let zoomLayer = try XCTUnwrap(zoomCard.superview)
            let userPointFound = try await visibleCenter(of: "#user", in: zoomWeb)
            let userPoint = try XCTUnwrap(userPointFound)
            let userHeightFound = try await js("document.getElementById('user').getBoundingClientRect().height", in: zoomed) as? Double
            let userHeight = try XCTUnwrap(userHeightFound)
            let bottom = zoomLayer.convert(zoomWeb.convert(NSPoint(x: userPoint.x, y: userPoint.y + userHeight * 1.5 / 2), to: nil), from: nil)
            XCTAssertEqual(zoomCard.frame.minY, bottom.y + 4, accuracy: 3, "\(style): under the zoomed field")
            await saveComposedSnapshot(window: window, "m12c-qa-suggestions-zoomed-\(style.lowercased())")
            driver.pressKey("\u{1b}", keyCode: 53, in: window)
            zoomWeb.pageZoom = 1

            // A long user name in the save banner of a narrow window: buttons inside the card, not overlapping.
            try await typeLogin("an.extremely.long.user.name.that.goes.on.and.on@very-long-domain.example.com",
                                "Fake-qa-edge-3", in: zoomed, window: window)
            driver.pressReturn(in: window)
            _ = await waitForOffer(on: zoomed)
            _ = await waitForLoad(of: zoomed, title: "Welcome")
            let banner = try XCTUnwrap(banner(in: window))
            window.layoutIfNeeded()
            let cardFrame = banner.cardFrame
            XCTAssertTrue(banner.bounds.contains(cardFrame), "\(style): the banner fits the narrow pane")
            var frames: [NSRect] = []
            for id in ["aere.passwordSaveButton", "aere.passwordNeverButton", "aere.passwordNotNowButton"] {
                let control = try XCTUnwrap(driver.findView(identifier: id, in: window))
                XCTAssertTrue(cardFrame.contains(control.frame.insetBy(dx: 1, dy: 1)), "\(style): \(id) inside the banner")
                frames.append(control.frame)
            }
            for i in 0..<frames.count { for j in (i + 1)..<frames.count { XCTAssertFalse(frames[i].intersects(frames[j])) } }
            await saveComposedSnapshot(window: window, "m12c-qa-banner-narrow-\(style.lowercased())")
            zoomed.state.passwordOffer?.respond(.notNow)
        }
    }

    // MARK: Editing on the card (Managing things)

    /// Touch ID first, the saved password never in the field, an empty field keeps it, ⌫ deletes with Undo, a relaunch leaves it
    /// deleted.
    func testPasswordsAreEditedAddedAndDeletedOnTheCard() async throws {
        let storageID = UUID()
        relaunchSession(storageID: storageID)
        let browser = try browser, window = try XCTUnwrap(browser.window), manager = try manager, profileID = try profileID
        let origin = "https://a.example"
        try await save("me", "Fake-edit-1", origin: origin)
        browser.showPasswords()
        let found = await passwordsCard(in: window)
        let card = try XCTUnwrap(found)
        func field(_ name: String) throws -> NSTextField {
            try XCTUnwrap(driver.findView(identifier: "aere.passwordEditor.\(name)", in: window) as? NSTextField, name)
        }

        // Refused: nothing opens.
        manager.authenticationResponder = { _ in false }
        XCTAssertTrue(driver.pressElement(identifier: "aere.passwordEdit.0", in: window))
        let refused = await waitUntil { card.statusLabel.stringValue.hasPrefix("Couldn't confirm") }
        XCTAssertTrue(refused, card.statusLabel.stringValue)
        XCTAssertNotEqual(driver.findView(identifier: "aere.passwordEditor", in: window)?.isHidden, false)

        manager.authenticationResponder = { _ in true }
        XCTAssertTrue(driver.pressElement(identifier: "aere.passwordEdit.0", in: window))
        let opened = await waitUntil { self.driver.findView(identifier: "aere.passwordEditor", in: window)?.isHidden == false }
        XCTAssertTrue(opened)
        XCTAssertEqual(try field("username").stringValue, "me")
        XCTAssertEqual(try field("password").stringValue, "", "The saved password is never shown")
        XCTAssertTrue(try field("password") is NSSecureTextField)
        saveSnapshot(window: window, "manage-password-editor")
        try field("username").stringValue = "myself"
        XCTAssertTrue(driver.pressElement(identifier: "aere.passwordEditor.save", in: window))
        let renamed = await waitUntilAsync { (try? await self.savedPassword("myself", origin: origin, profileID: profileID)) == "Fake-edit-1" }
        XCTAssertTrue(renamed)
        let listed = await waitUntil { card.shownLogins.map(\.username) == ["myself"] }
        XCTAssertTrue(listed)

        // Esc leaves the editor, not the card, and what was typed goes with it.
        XCTAssertTrue(driver.pressElement(identifier: "aere.passwordAddButton", in: window))
        try field("password").stringValue = "Fake-edit-3"
        driver.pressKey("\u{1B}", keyCode: 53, in: window)
        XCTAssertEqual(try field("password").stringValue, "")
        XCTAssertEqual(driver.findView(identifier: "aere.passwordEditor", in: window)?.isHidden, true)
        XCTAssertTrue(browser.rootView.overlay?.card === card)

        // A new one.
        XCTAssertTrue(driver.pressElement(identifier: "aere.passwordAddButton", in: window))
        try field("site").stringValue = "b.example"
        try field("username").stringValue = "you"
        try field("password").stringValue = "Fake-edit-2"
        XCTAssertTrue(driver.pressElement(identifier: "aere.passwordEditor.save", in: window))
        let added = await waitUntil { card.shownLogins.count == 2 }
        XCTAssertTrue(added)
        XCTAssertEqual(try field("password").stringValue, "", "Not left in the field")

        // ⌫ on the row; quitting while Undo is offered leaves it deleted.
        let row = try XCTUnwrap(driver.findView(identifier: "aere.passwordDelete.1", in: window)?.superview as? PasswordRowView)
        XCTAssertTrue(window.makeFirstResponder(row))
        driver.pressKey("\u{7F}", keyCode: 51, in: window)
        let gone = await waitUntil { card.shownLogins.map(\.username) == ["myself"] && browser.undoToasts.count == 1 }
        XCTAssertTrue(gone)
        relaunchSession(storageID: storageID)
        let left = await (try self.manager).logins(profileID: profileID).map(\.username)
        XCTAssertEqual(left, ["myself"])
    }
}
