@testable import Aere_Browser
import AppKit
import Foundation
import WebKit
import XCTest

/// (2026-12-10) Opt-in real-site checks for the unread-badge rule and Developer mode:
///     tools/e2e.sh --real-sites -only-testing:"Aere BrowserE2ETests/RealUnreadBadgesE2ETests"
/// Without `AERE_REAL_SITES=1` every test skips. Rules as in `RealSitesE2ETests`: read-only, no sign-ins, no cookie
/// banner is touched, one load per page, throwaway data stores. No public page that needs no sign-in carries an
/// unread count in its title (mail and chat sites do, behind a login), so the positive case is not tested on real
/// sites (the fixture tests cover it); these tests check the false-positive side: real titles, with brackets and
/// numbers in them, never make a badge, and real https sites are not developer pages until the person says so.
@MainActor
final class RealUnreadBadgesE2ETests: AereE2ETestCase {
    override func setUpWithError() throws {
        try super.setUpWithError()
        try XCTSkipUnless(ProcessInfo.processInfo.environment["AERE_REAL_SITES"] == "1",
                          "Real-site QA is opt-in: set TEST_RUNNER_AERE_REAL_SITES=1 (loads public websites)")
        DevMode.automaticUnderTests = true  // (#1142) as in the real app
    }

    override func tearDownWithError() throws {
        DevMode.automaticUnderTests = false
        DevMode.sessionAnswers.removeAll()
        try super.tearDownWithError()
    }

    private func load(_ address: String, timeout: TimeInterval = 40) async throws -> BrowserTabHandle {
        let url = try XCTUnwrap(URL(string: address))
        let tab = try browser.openTab(url: url)
        let settled = await waitUntil(timeout: timeout, pollIntervalMilliseconds: 100) {
            tab.state.isCrashed || tab.state.navigationFailure != nil || (!tab.state.isLoading && tab.state.url != nil && !tab.state.title.isEmpty)
        }
        if let failure = tab.state.navigationFailure {
            throw XCTSkip("\(url.host() ?? address) is unreachable from this Mac: \(failure.title) (\(failure.domain) \(failure.code))")
        }
        if !settled { throw XCTSkip("\(url.host() ?? address) didn't finish loading within \(Int(timeout)) s") }
        XCTAssertFalse(tab.state.isCrashed, "\(address): the web content process crashed")
        return tab
    }

    /// Real pages as Favorites: titles with brackets, numbers and years produce no badge.
    func testRealTitlesNeverMakeABadge() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        let pages = ["https://example.com/", "https://en.wikipedia.org/wiki/Python_(programming_language)",
                     "https://en.wikipedia.org/wiki/Mercury_(element)", "https://en.wikipedia.org/wiki/2026_in_science"]
        var titles: [(String, String)] = []
        var favorites: [BrowserTabHandle] = []
        for address in pages {
            let tab = try await load(address)
            try chooseMenuItem("aere.menu.addToFavorites", for: .item(tab.id), in: browser)
            favorites.append(tab)
            titles.append((address, tab.state.title))
        }
        let rest = try await load("https://www.w3.org/")
        titles.append(("https://www.w3.org/", rest.state.title))
        for tab in favorites {
            XCTAssertNil(UnreadCount.parse(title: tab.state.title), "The rule reads no count in \(tab.state.title)")
            let badge = driver.findView(identifier: "aere.unreadBadge.\(tab.id.uuidString)", in: window)
            XCTAssertTrue(badge?.isHidden ?? true, "No badge on \(tab.state.title)")
        }
        for (address, title) in titles { print("REAL-BADGE \(address) title=\"\(title)\" count=\(UnreadCount.parse(title: title)?.text ?? "none")") }
        print("REAL-BADGE positive case: skipped, no public sign-in-free page carries a count in its title")
    }

    /// A real https site is not a developer page; the person can turn it on (the strip shows, the port is its
    /// default one so no badge), and off again.
    func testRealSiteIsNotADeveloperPageUntilTurnedOn() async throws {
        _ = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        let tab = try await load("https://example.com/")
        let sidebar = browser.rootView.sidebar
        XCTAssertTrue(sidebar.devModeBar.isHidden)
        XCTAssertEqual(sidebar.addressPill.shownText, "example.com")
        let menu = try XCTUnwrap(browser.devModeMenu())
        let item = try XCTUnwrap(menu.item(withIdentifier: "aere.menu.devModeToggle"))
        menu.performActionForItem(at: menu.index(of: item))
        XCTAssertFalse(sidebar.devModeBar.isHidden, "On for this site")
        XCTAssertEqual(sidebar.addressPill.shownText, "example.com", "The default port isn't shown; no path on this address")
        XCTAssertNil(sidebar.devModeBar.portBadge.port)
        XCTAssertEqual(AereSettings.shared.devModeAnswers(profileID: browser.currentSpace.profileID), ["https://example.com": true])
        browser.toggleDeveloperModeForSite()
        XCTAssertTrue(sidebar.devModeBar.isHidden)
        XCTAssertTrue(AereSettings.shared.devModeAnswers(profileID: browser.currentSpace.profileID).isEmpty)
        _ = tab
    }
}
