@testable import Aere_Browser
import AppKit
import Foundation
import XCTest

/// (2026-12-10) The shell's privacy surfaces. User story: I open an http page and the address pill says "Not secure"
/// next to the open lock, unless the sidebar is too narrow for the host and the caption together (the host and the
/// lock always stay). A site that doesn't offer https has a lock that says so. I forget a site and its dark and
/// auto-play answers go with it (other sites keep theirs). A tab I drag to another app and Little Arc's Copy URL carry
/// the cleaned link. From the Command Bar "dark" finds the dark appearance command; on an Easel it isn't offered.
@MainActor
final class PrivacySurfacesE2ETests: AereE2ETestCase {
    override func tearDownWithError() throws {
        AddressPillView.notSecureCaptionUnderTests = false
        try super.tearDownWithError()
    }

    private func pill(_ browser: BrowserWindowController) -> AddressPillView { browser.rootView.sidebar.addressPill }

    func testNotSecureCaptionNarrowSidebarAndFellBackLock() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        // Default under tests: nothing shows (fixture pages are plain http on loopback).
        let tab = try await openTabAndWait(fixtureURL("/page-a?title=Plain"))
        XCTAssertFalse(pill(browser).showsNotSecureCaption)

        AddressPillView.notSecureCaptionUnderTests = true
        let again = try await openTabAndWait(fixtureURL("/page-a?title=Plain2"))
        let shown = await waitUntil { self.pill(browser).showsNotSecureCaption }
        XCTAssertTrue(shown, "An http page says Not secure")
        let caption = try XCTUnwrap(driver.findView(identifier: "aere.addressPill.notSecure", in: window))
        XCTAssertFalse(caption.isHidden)
        XCTAssertEqual((caption as? NSTextField)?.stringValue, "Not secure")
        let glyph = try XCTUnwrap(driver.findView(identifier: "aere.securityIndicator", in: window))
        XCTAssertLessThanOrEqual(caption.frame.maxX, glyph.frame.minX, "The caption sits beside the lock")
        XCTAssertTrue(pill(browser).shownTextFits, "The host keeps all its room")

        // A narrow sidebar: the caption goes first; the host and the lock stay inside the pill.
        browser.rootView.sidebarWidth = SidebarWidth.minimum
        pill(browser).superview?.layoutSubtreeIfNeeded()
        pill(browser).layoutSubtreeIfNeeded()
        XCTAssertFalse(pill(browser).showsNotSecureCaption, "Too narrow for the caption")
        XCTAssertTrue(caption.isHidden)
        XCTAssertTrue(pill(browser).bounds.contains(convertedFrame(of: glyph, in: pill(browser))), "The lock stays in the pill")
        XCTAssertTrue(pill(browser).shownTextFits || pill(browser).shownText.contains("0.1"), "The host stays")
        browser.rootView.sidebarWidth = SidebarWidth.default

        // HTTPS-First fell back: the lock explains why.
        again.state.httpsUpgradeStatus = .fellBack
        let label = "Not secure — this site doesn't offer HTTPS"
        let named = await waitUntil { glyph.accessibilityLabel() == label }
        XCTAssertTrue(named)
        XCTAssertEqual(glyph.toolTip, label)
        _ = tab
    }

    private func convertedFrame(of view: NSView, in other: NSView) -> NSRect { other.convert(view.bounds, from: view) }

    func testForgetThisSiteDropsItsDarkAndAutoplayAnswersOnly() async throws {
        relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        let tab = try await openTabAndWait(fixtureURL("/page-a?title=Forget"))
        let settings = try XCTUnwrap(PrivacySiteSettings.current)
        let profile = tab.profile
        let mine = try XCTUnwrap(URL(string: "http://127.0.0.1:\(fixtureURL("/").port ?? 80)/"))
        let other = try XCTUnwrap(URL(string: "http://news.example.org/"))
        settings.setFlag(true, .forceDark, profile: profile, url: mine)
        settings.setAutoplay(.block, profile: profile, url: mine)
        settings.setFlag(true, .forceDark, profile: profile, url: other)
        XCTAssertEqual(settings.value(.forceDark, profile: profile, url: mine)?.flag, true)
        let host = try XCTUnwrap(mine.host())
        let space = try workspace
        await space.forgetSite(host: host, profileID: profile.id)
        XCTAssertNil(settings.value(.forceDark, profile: profile, url: mine), "Forgotten with the site")
        XCTAssertNil(settings.value(.autoplay, profile: profile, url: mine))
        XCTAssertEqual(settings.value(.forceDark, profile: profile, url: other)?.flag, true, "Other sites keep theirs")
        _ = browser
    }

    func testCleanedLinksInTheDragPayloadAndLittleArcCopyURL() async throws {
        relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        let tab = try await openTabAndWait(fixtureURL("/page-a?title=Tracked&utm_source=news&keep=1&fbclid=abc"))
        let payload = try XCTUnwrap(browser.rootView.sidebar.dragPayload?(tab.id))
        XCTAssertNotNil(payload.profile)
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("\(AereBuildIdentity.current.testNamePrefix).test-dnd.\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        pasteboard.clearContents()
        XCTAssertTrue(pasteboard.writeObjects([SidebarDragPayload.pasteboardItem(itemID: tab.id, url: payload.url, title: payload.title,
                                                                               profile: payload.profile)]))
        let dragged = try XCTUnwrap(pasteboard.string(forType: .URL))
        XCTAssertFalse(dragged.contains("utm_source") || dragged.contains("fbclid"), dragged)
        XCTAssertTrue(dragged.contains("keep=1") && dragged.contains("title=Tracked"), "Other parameters stay: \(dragged)")

        driver.openExternalURL(fixtureURL("/page-a?title=Arc&utm_campaign=x&keep=2"))
        let littleArc = try XCTUnwrap(AereAppController.shared.littleArcControllers.first)
        let loaded = await waitForLoad(of: littleArc.tab, title: "Arc")
        XCTAssertTrue(loaded)
        littleArc.copyURL()
        let copied = try XCTUnwrap(littleArc.pasteboard.string(forType: .string))
        XCTAssertFalse(copied.contains("utm_campaign"), copied)
        XCTAssertTrue(copied.contains("keep=2"), copied)
    }

    func testCommandBarFindsDarkAppearanceAndAnEaselDoesNotOfferIt() async throws {
        relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        _ = try await openTabAndWait(fixtureURL("/page-a?title=Night"))
        XCTAssertEqual(PageLook.isDark(in: browser), false)
        try runCommand("dark", in: browser)
        let flipped = await waitUntil { PageLook.isDark(in: browser) == true }
        XCTAssertTrue(flipped, "Running the command turns the site dark")
        try runCommand("dark appearance for this site", in: browser)
        let back = await waitUntil { PageLook.isDark(in: browser) == false }
        XCTAssertTrue(back, "And back")

        _ = try XCTUnwrap(browser.newEasel())
        XCTAssertTrue(browser.hasNoPageSelected)
        XCTAssertFalse(browser.availableCommands.contains(.darkAppearance), "Page-only: not offered on a Sketchbook")
    }
}
