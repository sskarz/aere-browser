//
//  PasswordSecuritySupport.swift
//  Aere BrowserE2ETests
//
//  (Security round 2026-12-10) Helpers for the compromised / reused / weak passwords and CSV import tests: a fake Pwned
//  Passwords range server on the fixture (`/hibp/range/<prefix>`), login pages, the Passwords card, real input.
//  Names are prefixed `pw` so they never clash with PasswordsE2ETests' own helpers.
//

@testable import Aere_Browser
import AppKit
import CryptoKit
import Foundation
import WebKit
import XCTest

extension AereE2ETestCase {
    // MARK: Fake range server

    /// The upper-case SHA-1 of `password`, as Pwned Passwords spells it.
    nonisolated static func pwSHA1(_ password: String) -> String {
        Insecure.SHA1.hash(data: Data(password.utf8)).map { String(format: "%02X", $0) }.joined()
    }

    /// Serves `/hibp/range/<prefix>` for the prefix of every password in `all`: the breached ones (with their counts)
    /// among padding lines of count 0, CRLF line ends like the real service. Returns the base to give the app.
    @discardableResult
    func pwServeRanges(breached: [String: Int], all: [String], padding: Int = 12,
                       status: Int = 200, body: String? = nil) -> URL {
        var byPrefix: [String: [String]] = [:]
        for password in Set(all).union(breached.keys) {
            let hash = Self.pwSHA1(password)
            byPrefix[String(hash.prefix(5)), default: []].append(password)
        }
        for (prefix, passwords) in byPrefix {
            var lines: [String] = []
            for password in passwords {
                if let count = breached[password] { lines.append("\(Self.pwSHA1(password).dropFirst(5)):\(count)") }
            }
            for n in 0..<padding {
                let fake = Self.pwSHA1("padding-\(prefix)-\(n)").dropFirst(5)
                lines.append("\(fake):0")
            }
            lines.shuffle()
            let text = body ?? lines.joined(separator: "\r\n")
            fixtureServer.registerRoute("/hibp/range/\(prefix)") { _ in
                LocalHTTPFixtureServer.HTTPResponse(statusCode: status, statusText: status == 200 ? "OK" : "Error",
                                                    contentType: "text/plain", body: Data(text.utf8))
            }
        }
        let base = fixtureServer.primaryBaseURL.appending(path: "hibp")
        PwnedPasswords.setBaseForTests(base)
        return base
    }

    /// Every range request the app sent to the fake server.
    func pwRangeRequests() -> [LocalHTTPFixtureServer.RecordedRequest] {
        fixtureServer.recordedRequests.filter { $0.path.hasPrefix("/hibp/range/") }
    }

    // MARK: App objects

    var pwManager: PasswordManager {
        get throws { try XCTUnwrap(AereAppController.shared.passwords, "Expected the password manager") }
    }

    var pwOrigin: String { PasswordPolicy.origin(of: fixtureServer.primaryBaseURL)! }
    var pwSecondaryOrigin: String { PasswordPolicy.origin(of: fixtureServer.secondaryBaseURL)! }

    func pwSave(_ username: String, _ password: String, origin: String, profileID: UUID? = nil) async throws {
        let id = try profileID ?? browser.currentSpace.profileID
        try await pwManager.backend.save(profileID: id, origin: origin, username: username, password: password)
    }

    func pwStored(_ username: String, origin: String, profileID: UUID? = nil) async throws -> String? {
        let id = try profileID ?? browser.currentSpace.profileID
        return try await pwManager.backend.password(profileID: id, origin: origin, username: username)
    }

    /// Opens the Passwords card the way a person does: ⌘K-style Command Bar "passwords" + Return.
    func pwOpenPasswordsCard(in window: NSWindow, timeout: TimeInterval = 5) async throws -> PasswordsCard {
        try runCommand("passwords", in: browser)
        _ = await waitUntil(timeout: timeout) {
            (self.driver.findView(identifier: "aere.passwordsCard", in: window) as? PasswordsCard)?.isLoaded == true
        }
        let card = try XCTUnwrap(driver.findView(identifier: "aere.passwordsCard", in: window) as? PasswordsCard, "Passwords card")
        _ = await waitUntil(timeout: timeout) { card.healthRefreshes > 0 }
        return card
    }

    /// Presses a native button by identifier after checking a click at its centre would land on it (hit testing), as a
    /// pointer would.
    func pwPress(_ identifier: String, in window: NSWindow, file: StaticString = #filePath, line: UInt = #line) throws {
        window.layoutIfNeeded()
        let control = try XCTUnwrap(driver.findView(identifier: identifier, in: window) as? NSControl, "No \(identifier)",
                                    file: file, line: line)
        XCTAssertFalse(control.isHiddenOrHasHiddenAncestor, "\(identifier) is visible", file: file, line: line)
        XCTAssertTrue(control.isEnabled, "\(identifier) is enabled", file: file, line: line)
        let root = try XCTUnwrap(window.contentView)
        let point = windowCenter(of: control)
        let hit = root.hitTest(root.superview?.convert(point, from: nil) ?? point)
        XCTAssertTrue(hit === control || hit?.isDescendant(of: control) == true, "A click lands on \(identifier)",
                      file: file, line: line)
        control.performClick(nil)
    }

    /// The marker values of the card's rows, by "user@host" (only flagged rows).
    func pwMarkers(_ card: PasswordsCard) -> [String: String] {
        var result: [String: String] = [:]
        for row in card.rows where !row.issues.isEmpty {
            result["\(row.login.username)@\(row.login.host)"] = row.healthLabel.accessibilityValue() as? String
        }
        return result
    }

    /// Every piece of text the window's views expose.
    func pwExposedText(in window: NSWindow) -> [String] {
        var found: [String] = []
        func walk(_ view: NSView) {
            for value in [view.accessibilityValue() as? String, view.accessibilityLabel(), view.accessibilityTitle(),
                          view.toolTip, (view as? NSTextField)?.stringValue, (view as? NSButton)?.title] {
                if let value, !value.isEmpty { found.append(value) }
            }
            view.subviews.forEach(walk)
        }
        if let content = window.contentView { walk(content) }
        return found
    }

    /// No view, event or defaults key holds any of `secrets` (passwords and their full hashes).
    func pwAssertNoLeak(_ secrets: [String], in window: NSWindow, file: StaticString = #filePath, line: UInt = #line) throws {
        let exposed = pwExposedText(in: window)
        let events = try pwManager.events
        let defaults = AereSettings.shared.defaults.dictionaryRepresentation().map { "\($0.key)=\($0.value)" }
        for secret in secrets {
            let hash = Self.pwSHA1(secret)
            for needle in [secret, hash, String(hash.dropFirst(5))] {
                XCTAssertEqual(exposed.filter { $0.contains(needle) }, [], "No view shows it", file: file, line: line)
                XCTAssertEqual(events.filter { $0.contains(needle) }, [], "No event holds it", file: file, line: line)
                XCTAssertEqual(defaults.filter { $0.contains(needle) }, [], "No defaults key holds it", file: file, line: line)
            }
        }
    }

    // MARK: Pages and real input

    /// `/pw/login`: a classic login form (`#user`, `#pass`, `#submit`) posting to `/pw/session` (303 → `/pw/welcome`), and
    /// `/.well-known/change-password` (303 → `/pw/change`, a change form on the same origin).
    func pwRegisterPages() {
        let style = "display: block; width: 280px; font-size: 18px; padding: 6px; margin: 0 0 12px 0"
        let login = """
        <!doctype html><html><head><meta charset="utf-8"><title>PW Login</title></head>
        <body style="font: 16px sans-serif; margin: 20px">
          <form id="form" method="post" action="/pw/session">
            <input id="user" name="user" type="text" autocomplete="username" style="\(style)">
            <input id="pass" name="pass" type="password" autocomplete="current-password" style="\(style)">
            <button id="submit" type="submit">Sign In</button>
          </form>
        </body></html>
        """
        let change = """
        <!doctype html><html><head><meta charset="utf-8"><title>PW Change</title></head>
        <body style="font: 16px sans-serif; margin: 20px"><h1>Change your password</h1>
          <form method="post" action="/pw/session">
            <input id="user" name="user" type="text" autocomplete="username" style="\(style)">
            <input id="pass" name="pass" type="password" autocomplete="current-password" style="\(style)">
            <button id="submit" type="submit">Save</button>
          </form>
        </body></html>
        """
        fixtureServer.registerRoute("/pw/login") { _ in .html(login) }
        fixtureServer.registerRoute("/pw/change") { _ in .html(change) }
        fixtureServer.registerRoute("/pw/session") { _ in
            LocalHTTPFixtureServer.HTTPResponse(statusCode: 303, statusText: "See Other", headers: ["Location": "/pw/welcome"], body: Data())
        }
        fixtureServer.registerRoute("/pw/welcome") { _ in
            .html("<!doctype html><html><head><meta charset=\"utf-8\"><title>PW Welcome</title></head><body>Welcome</body></html>")
        }
        fixtureServer.registerRoute("/.well-known/change-password") { _ in
            LocalHTTPFixtureServer.HTTPResponse(statusCode: 303, statusText: "See Other", headers: ["Location": "/pw/change"], body: Data())
        }
    }

    /// Focuses `selector` with a real click on the page.
    func pwFocus(_ selector: String, in tab: BrowserTabHandle, window: NSWindow) async throws {
        let web = try webView(of: tab)
        window.makeFirstResponder(web)
        let clicked = try await clickElement(selector, in: web)
        XCTAssertTrue(clicked, "Clicked \(selector)")
        let id = String(selector.dropFirst())
        let focused = await waitUntilAsync(timeout: 3) {
            ((try? await self.js("document.activeElement && document.activeElement.id", in: tab)) as? String) == id
        }
        XCTAssertTrue(focused, "\(selector) has focus")
    }

    /// Clicks into `selector` and types `text` with real key events.
    func pwType(_ text: String, into selector: String, in tab: BrowserTabHandle, window: NSWindow) async throws {
        try await pwFocus(selector, in: tab, window: window)
        driver.typeKeys(text, in: window)
        let typed = await waitUntilAsync(timeout: 5) { (try? await self.inputValue(selector, in: tab)) == text }
        XCTAssertTrue(typed, "Typed into \(selector) by real keys")
    }

    /// A uuid temp folder for files a test writes (removed in the test's own teardown block).
    func pwTempFolder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appending(path: "aere-pw-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        return folder
    }
}
