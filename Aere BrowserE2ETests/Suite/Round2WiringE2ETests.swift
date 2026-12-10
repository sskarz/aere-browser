@testable import Aere_Browser
import AppKit
import Foundation
import WebKit
import XCTest

/// (Round 2, 2026-12-10) The Lead's wiring of the round-2 features into shared places: the Command Bar commands a user
/// types, and the Pop-up Windows row in Site Settings. Each feature's own behaviour is tested in its area's classes
/// (Features/Round2/…); this only proves the entry points reach them.
@MainActor
final class Round2WiringE2ETests: AereE2ETestCase {
    override func setUpWithError() throws {
        try super.setUpWithError()
        fixtureServer.registerRoute("/r2wiring/article") { _ in
            .html("""
            <!doctype html><html lang="en"><head><meta charset="utf-8"><title>Wiring Article</title></head><body>
            <main><article><h1>Wiring Article</h1>
            <p>The first paragraph of the article says something plain about browsers and the pages they show.</p>
            <p>The second paragraph goes on for a while so that the reader has enough text to read aloud here.</p>
            <p>The third paragraph ends the article with one more sentence about reading pages slowly.</p>
            </article></main></body></html>
            """)
        }
    }

    override func tearDownWithError() throws {
        ListenToPage.shared.stop(.user)
        try super.tearDownWithError()
    }

    private func card(_ identifier: String, in window: NSWindow) async -> Bool {
        await waitUntil(timeout: 5) { self.driver.findView(identifier: identifier, in: window) != nil }
    }

    /// A user types each new command's name in the Command Bar and presses Return: the matching card opens (or, for
    /// Listen to Page, the page starts being read).
    func testCommandBarReachesEachRound2Feature() async throws {
        let browser = try self.browser
        let window = try XCTUnwrap(browser.window)
        let tab = try await openTabAndWait(fixtureURL("/r2wiring/article"))

        for (query, identifier) in [("Privacy Report", "aere.privacyReportCard"),
                                    ("Show Highlights", "aere.highlightsCard"),
                                    ("Manage Web Apps", "aere.webAppsCard"),
                                    ("Check Passwords", "aere.passwordsOverlay")] {
            try runCommand(query, in: browser)
            let shown = await card(identifier, in: window)
            XCTAssertTrue(shown, "\"\(query)\" should open \(identifier)")
            browser.dismissOverlay()
            _ = await waitUntil(timeout: 3) { self.driver.findView(identifier: identifier, in: window) == nil }
        }

        try runCommand("Listen to Page", in: browser)
        let reading = await waitUntil(timeout: 5) { ListenToPage.shared.speakingTabID == tab.id }
        XCTAssertTrue(reading, "\"Listen to Page\" should start reading the page in front")
        ListenToPage.shared.stop(.user)

        // Every new command's own name matches it first.
        for command in [AppCommand.privacyReport, .importPasswords, .checkPasswords, .listenToPage, .addToReadingList,
                        .showHighlights, .highlightSelection] {
            XCTAssertTrue(command.keywords.contains(command.title.lowercased()), "\(command) keywords lack its title")
            XCTAssertTrue(browser.availableCommands.contains(command), "\(command) should be offered on a page")
        }
    }

    /// Site Settings ▸ Pop-up Windows: Allow, then the row reads Allowed and the answer is stored for the site.
    func testSiteSettingsPopupRowAllowsAndResets() async throws {
        let browser = try self.browser
        let window = try XCTUnwrap(browser.window)
        let opened = try await openTabAndWait(fixtureURL("/r2wiring/article"))
        let tab = try XCTUnwrap(opened as? WebKitTab)
        let url = tab.state.url

        browser.showSiteSettings()
        let allow = try XCTUnwrap(driver.findView(identifier: "aere.sitePermissionChange.popups", in: window) as? NSButton,
                                  "Site Settings should list Pop-up Windows")
        allow.performClick(nil)
        XCTAssertEqual(PopupSiteSettings.current.answer(profile: tab.profile, url: url), .allow)

        let reset = try XCTUnwrap(driver.findView(identifier: "aere.sitePermissionRevoke.popups", in: window) as? NSButton,
                                  "An answered row offers Reset")
        reset.performClick(nil)
        XCTAssertEqual(PopupSiteSettings.current.answer(profile: tab.profile, url: url), .blockAndNotify)
    }
}
