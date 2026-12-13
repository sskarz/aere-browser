@testable import Aere_Browser
import AppKit
import Foundation
import XCTest

/// (Play-test 2026-12-13) With "Block ads and trackers" off for a Space (Settings, or a new Space while blocking is
/// off everywhere), nothing is blocked there, but the Site Settings card still showed the site's own answer: ticked.
/// The card must show what applies: off, not changeable from the card, and saying why.
extension ContentBlockingE2ETests {
    func testSiteCardShowsBlockingOffInASpaceWithBlockingOff() async throws {
        _ = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let ready = await waitUntil(timeout: 10) { self.app.contentServices?.isBlockingReady == true }
        XCTAssertTrue(ready, "Rule lists compile")
        let browser = try browser
        let workspace = try workspace
        let window = try mainWindow(of: browser)
        fixtureServer.registerRoute("/space-off/page") { _ in
            .html("<!doctype html><html><head><title>Space off</title></head><body>page</body></html>")
        }
        let tab = browser.openTab(url: fixtureURL("/space-off/page"))
        let loaded = await waitForLoad(of: tab, title: "Space off")
        XCTAssertTrue(loaded)
        let spaceID = browser.currentSpace.id

        // Blocking on in the Space: the site's answer, ticked and changeable.
        browser.showSiteSettings()
        var blocker = try toggle("aere.contentBlockerToggle", in: window)
        XCTAssertTrue(blocker.isOn)
        XCTAssertTrue(blocker.isEnabled)
        XCTAssertEqual(try textField("aere.contentBlockerLabel", in: window).stringValue, "Block ads and trackers")
        browser.dismissOverlay()

        // Blocking off in the Space: off, not changeable here, and says why.
        workspace.contentBlocking.setEnabled(false, inSpace: spaceID)
        browser.showSiteSettings()
        blocker = try toggle("aere.contentBlockerToggle", in: window)
        XCTAssertFalse(blocker.isOn, "Nothing is blocked in this Space, so the card mustn't say it is")
        XCTAssertFalse(blocker.isEnabled, "The site's answer doesn't apply while the Space has blocking off")
        XCTAssertEqual(try textField("aere.contentBlockerLabel", in: window).stringValue,
                       "Ad blocking is off in this Space")
        let origin = try XCTUnwrap(Workspace.origin(of: fixtureURL("/")))
        _ = driver.pressElement(identifier: "aere.contentBlockerToggle", in: window)
        XCTAssertTrue(workspace.isContentBlockingEnabled(origin: origin, profileID: browser.currentSpace.profileID),
                      "A press on the disabled switch changes nothing")
        XCTAssertFalse(blocker.isOn, "The disabled switch stays off")
        browser.dismissOverlay()

        // A favorite belongs to no Space and is blocked whatever a Space says: the card shows the site's answer.
        workspace.addToFavorites(tab.id)
        let unspaced = await waitUntil(timeout: 5) { tab.spaceID == nil }
        XCTAssertTrue(unspaced, "A favorite's tab has no Space")
        browser.showSiteSettings()
        blocker = try toggle("aere.contentBlockerToggle", in: window)
        XCTAssertTrue(blocker.isOn, "A favorite is blocked even while its window's Space has blocking off")
        XCTAssertTrue(blocker.isEnabled)
        XCTAssertEqual(try textField("aere.contentBlockerLabel", in: window).stringValue, "Block ads and trackers")
        browser.dismissOverlay()
        workspace.removeFromFavorites(tab.id, to: browser.currentSpace)
        let spaced = await waitUntil(timeout: 5) { tab.spaceID == spaceID }
        XCTAssertTrue(spaced)

        // Back on: the card follows.
        workspace.contentBlocking.setEnabled(true, inSpace: spaceID)
        browser.showSiteSettings()
        blocker = try toggle("aere.contentBlockerToggle", in: window)
        XCTAssertTrue(blocker.isOn)
        XCTAssertTrue(blocker.isEnabled)
        XCTAssertEqual(try textField("aere.contentBlockerLabel", in: window).stringValue, "Block ads and trackers")
        browser.dismissOverlay()
    }
}
