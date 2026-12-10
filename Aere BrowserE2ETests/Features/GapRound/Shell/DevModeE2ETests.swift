@testable import Aere_Browser
import AppKit
import Foundation
import WebKit
import XCTest

/// (2026-12-10) Developer mode. User story: I run my app on 127.0.0.1:<port> (or app.localhost:<port>). The sidebar
/// pill shows the real address, host:port and path, and a strip under it names the port and has four buttons:
/// Web Inspector, Reload Ignoring Cache, Capture, Copy URL. I press each. I right-click the pill and switch
/// developer mode off for this site, bring it back from the Command Bar, switch the whole feature off in Settings;
/// the answer is still there after I quit and reopen; a private window follows the same rules but writes nothing down.
@MainActor
final class DevModeE2ETests: AereE2ETestCase {
    override func setUpWithError() throws {
        try super.setUpWithError()
        DevMode.automaticUnderTests = true  // (#1142) the automatic rule is off under the test host unless asked for
    }

    override func tearDownWithError() throws {
        DevMode.automaticUnderTests = false
        DevMode.sessionAnswers.removeAll()
        AereSettings.shared.setDevModeEnabled(true)
        try super.tearDownWithError()
    }

    private func registerPages() {
        fixtureServer.registerRoute("/dev/app") { _ in
            .html("<!doctype html><html><head><meta charset=\"utf-8\"><title>Dev App</title></head><body><p id=\"x\">app</p></body></html>",
                  headers: ["Cache-Control": "max-age=3600"])
        }
    }

    private var port: Int { fixtureServer.primaryBaseURL.port ?? 0 }

    private func pill(_ browser: BrowserWindowController) -> AddressPillView { browser.rootView.sidebar.addressPill }
    private func bar(_ browser: BrowserWindowController) -> DevModeBarView { browser.rootView.sidebar.devModeBar }

    private func click(_ view: NSView, in window: NSWindow) {
        window.layoutIfNeeded()
        driver.clickInWindow(at: windowCenter(of: view), in: window)
    }

    /// The pill's menu item: the person right-clicks the pill and chooses it.
    private func choosePillToggle(in browser: BrowserWindowController) throws {
        let menu = try XCTUnwrap(browser.devModeMenu(), "The pill offers a menu on a web page")
        let item = try XCTUnwrap(menu.item(withIdentifier: "aere.menu.devModeToggle"))
        let owner = try XCTUnwrap(item.menu)
        owner.performActionForItem(at: owner.index(of: item))
    }

    // MARK: The story

    /// A local page gets the developer face: host:port and path in the pill, the port badge, four buttons; the pill's
    /// lock and Site Settings button stay inside it; `app.localhost:<port>` counts too.
    func testLocalPageShowsAddressPortBadgeAndQuickActions() async throws {
        let window = relaunchSession(storageID: nil)
        registerPages()
        let browser = try browser
        let tab = try await openTabAndWait(fixtureURL("/dev/app?mode=a#frag"))
        let okay1 = await waitUntil { self.bar(browser).isHidden == false }
        XCTAssertTrue(okay1)
        XCTAssertEqual(pill(browser).shownText, "127.0.0.1:\(port)/dev/app?mode=a", "No scheme, no fragment")
        XCTAssertTrue(pill(browser).isDeveloper)
        XCTAssertEqual(pill(browser).accessibilityHelp(), "developer")
        XCTAssertEqual(bar(browser).accessibilityValue() as? String, "developer")
        let badge = try XCTUnwrap(driver.findView(identifier: "aere.devModePortBadge", in: window))
        XCTAssertEqual(badge.accessibilityValue() as? String, "\(port)")
        for action in DevModeAction.allCases {
            let button = try XCTUnwrap(driver.findView(identifier: action.identifier, in: window), action.identifier)
            XCTAssertFalse(button.isHidden)
            XCTAssertTrue(bar(browser).bounds.contains(button.frame), "\(action) fits the strip")
        }
        // The lock and Site Settings stay inside the pill, and the strip sits below it without covering anything.
        let sidebar = browser.rootView.sidebar
        sidebar.layoutSubtreeIfNeeded()
        XCTAssertTrue(pill(browser).frame.contains(sidebar.sitePermissionsButton.frame), "Site Settings is still on the pill")
        XCTAssertGreaterThanOrEqual(bar(browser).frame.minY, pill(browser).frame.maxY)
        XCTAssertGreaterThanOrEqual(sidebar.favoritesGrid.frame.minY, bar(browser).frame.maxY - 0.5)
        saveSnapshot(of: sidebar, "devmode-pill")

        // The same page under a *.localhost name (which resolves to this Mac).
        let named = URL(string: "http://app.localhost:\(port)/dev/app")!
        let second = try await openTabAndWait(named)
        XCTAssertEqual(browser.selectedTab?.id, second.id)
        let okay2 = await waitUntil { self.pill(browser).shownText == "app.localhost:\(self.port)/dev/app" }
        XCTAssertTrue(okay2)
        XCTAssertTrue(bar(browser).isHidden == false)
        _ = tab
    }

    /// Each quick action does its job from a real click.
    func testQuickActionsWithRealClicks() async throws {
        let window = relaunchSession(storageID: nil)
        registerPages()
        let browser = try browser
        let tab = try await openTabAndWait(fixtureURL("/dev/app"))
        let toolbarBefore = (browser.engine as! WebKitTabEngine).inspectorRequests.count
        click(try XCTUnwrap(driver.findView(identifier: "aere.devMode.inspector", in: window)), in: window)
        XCTAssertEqual((browser.engine as! WebKitTabEngine).inspectorRequests.count, toolbarBefore + 1, "Web Inspector is asked for")

        // Reload Ignoring Cache goes to the server even though the page may be cached.
        let before = fixtureServer.requestCount(matchingPath: "/dev/app")
        click(try XCTUnwrap(driver.findView(identifier: "aere.devMode.hardReload", in: window)), in: window)
        let reloaded = await waitUntil { self.fixtureServer.requestCount(matchingPath: "/dev/app") == before + 1 }
        XCTAssertTrue(reloaded, "One more request reached the server")
        let last = try XCTUnwrap(fixtureServer.recordedRequests.last { $0.path == "/dev/app" })
        let cacheControl = last.headers.first { $0.key.lowercased() == "cache-control" }?.value ?? ""
        XCTAssertTrue(cacheControl.lowercased().contains("no-cache"), "It asked past the cache: \(last.headers)")
        XCTAssertEqual(browser.devMode.hardReloads, 1)

        // Copy URL copies the address (to the test pasteboard) and shows the toast.
        click(try XCTUnwrap(driver.findView(identifier: "aere.devMode.copyURL", in: window)), in: window)
        XCTAssertEqual(URLCopier.copied.last?.path, "/dev/app")
        XCTAssertNotNil(browser.copiedToast)

        // Capture opens the region picker over the page; Esc-equivalent cancels it.
        click(try XCTUnwrap(driver.findView(identifier: "aere.devMode.capture", in: window)), in: window)
        XCTAssertNotNil(browser.capture.overlay, "The capture picker is up")
        XCTAssertTrue(browser.cancelCapture())
        XCTAssertEqual(browser.devMode.pressed["inspector"], 1)
        XCTAssertEqual(browser.devMode.pressed["capture"], 1)
        _ = tab
    }

    /// Per-site switch both ways from the pill's menu and the Command Bar; the global switch; the answer survives a
    /// relaunch; a different port is a different site.
    func testPerSiteSwitchCommandBarGlobalSwitchAndRelaunch() async throws {
        let storage = UUID()
        _ = relaunchSession(storageID: storage)
        registerPages()
        var browser = try browser
        _ = try await openTabAndWait(fixtureURL("/dev/app"))
        XCTAssertTrue(bar(browser).isHidden == false)

        try choosePillToggle(in: browser)
        XCTAssertTrue(bar(browser).isHidden, "Off for this site: the strip goes")
        XCTAssertEqual(pill(browser).shownText, "127.0.0.1", "…and the pill shows the host as before")
        XCTAssertFalse(pill(browser).isDeveloper)
        let profile = browser.currentSpace.profileID
        let origin = "http://127.0.0.1:\(port)"
        XCTAssertEqual(AereSettings.shared.devModeAnswers(profileID: profile), [origin: false])

        // Relaunch with the same storage: still off for this origin.
        _ = relaunchSession(storageID: storage)
        registerPages()
        browser = try self.browser
        let reopened = try await openTabAndWait(fixtureURL("/dev/app"))
        XCTAssertTrue(bar(browser).isHidden, "The answer is remembered")

        // The Command Bar brings it back; the stored answer is removed (it equals the automatic rule).
        try runCommand("Developer Mode for This Site", in: browser)
        let okay3 = await waitUntil { self.bar(browser).isHidden == false }
        XCTAssertTrue(okay3)
        XCTAssertTrue(AereSettings.shared.devModeAnswers(profileID: profile).isEmpty)

        // The global switch.
        AereSettings.shared.setDevModeEnabled(false)
        let okay4 = await waitUntil { self.bar(browser).isHidden }
        XCTAssertTrue(okay4)
        XCTAssertEqual(pill(browser).shownText, "127.0.0.1")
        AereSettings.shared.setDevModeEnabled(true)
        let okay5 = await waitUntil { self.bar(browser).isHidden == false }
        XCTAssertTrue(okay5)
        _ = reopened
    }

    /// Logic that needs no network name: the automatic names, ports, and a site made a developer site by the person.
    func testRulesForHostsPortsAndManualOnForAnyOtherSite() throws {
        _ = relaunchSession(storageID: nil)
        for host in ["localhost", "LOCALHOST", "127.0.0.1", "::1", "[::1]", "a.localhost", "my.app.test", "localhost."] {
            XCTAssertTrue(DevMode.isAutomaticHost(host), host)
        }
        for host in ["", "example.com", "notlocalhost", "localhost.example.com", "test", "127.0.0.2", "mytest", "evil-localhost.com"] {
            XCTAssertFalse(DevMode.isAutomaticHost(host), host)
        }
        XCTAssertEqual(DevMode.hostAndPort(of: URL(string: "http://[::1]:3000/a")), "[::1]:3000")
        XCTAssertEqual(DevMode.pathAndQuery(of: URL(string: "http://user:pw@localhost:3000/a/b?c=d#e")), "/a/b?c=d")
        XCTAssertEqual(DevMode.pathAndQuery(of: URL(string: "http://localhost/")), "")
        XCTAssertEqual(DevMode.port(of: URL(string: "http://localhost/")), nil)

        let browser = try browser
        let site = URL(string: "https://example.com:8443/docs")!
        let profile = browser.currentSpace.profileID
        XCTAssertFalse(DevMode.isActive(url: site, profileID: profile, isIncognito: false))
        DevMode.set(true, url: site, profileID: profile, isIncognito: false)
        XCTAssertTrue(DevMode.isActive(url: site, profileID: profile, isIncognito: false))
        XCTAssertFalse(DevMode.isActive(url: URL(string: "https://example.com/docs"), profileID: profile, isIncognito: false),
                       "Another port is another site")
        // The pill draws it for any host: host:port and path, the badge shows the port.
        let sidebar = browser.rootView.sidebar
        sidebar.setDevMode(active: true, url: site)
        XCTAssertEqual(sidebar.devModeBar.portBadge.port, 8443)
        XCTAssertFalse(sidebar.devModeBar.isHidden)
        sidebar.setDevMode(active: false, url: site)
        DevMode.set(false, url: site, profileID: profile, isIncognito: false)
        XCTAssertTrue(AereSettings.shared.devModeAnswers(profileID: profile).isEmpty)
        // A full list refuses a new origin instead of growing.
        for index in 0..<AereSettings.devModeMaxAnswers {
            AereSettings.shared.setDevModeAnswer(true, profileID: profile, origin: "https://s\(index).example")
        }
        AereSettings.shared.setDevModeAnswer(true, profileID: profile, origin: "https://one-more.example")
        XCTAssertEqual(AereSettings.shared.devModeAnswers(profileID: profile).count, AereSettings.devModeMaxAnswers)
        XCTAssertNil(AereSettings.shared.devModeAnswers(profileID: profile)["https://one-more.example"])
    }

    /// Edge cases: a huge path never pushes out the lock / Site Settings; an Easel in front hides the strip and the
    /// command does nothing; incognito shows the face but its answer is never written down.
    func testLongPathEaselAndIncognito() async throws {
        let window = relaunchSession(storageID: nil)
        registerPages()
        let browser = try browser
        let long = String(repeating: "segment/", count: 120)
        fixtureServer.registerRoute("/dev/long/" + long.dropLast()) { _ in
            .html("<!doctype html><title>Long</title>")
        }
        _ = try await openTabAndWait(fixtureURL("/dev/long/" + long.dropLast()))
        let sidebar = browser.rootView.sidebar
        sidebar.layoutSubtreeIfNeeded()
        let shown = pill(browser).shownText
        XCTAssertTrue(shown.hasPrefix("127.0.0.1:\(port)/dev/long"))
        XCTAssertLessThanOrEqual(shown.count, 300, "The path is capped")
        XCTAssertTrue(pill(browser).frame.contains(sidebar.sitePermissionsButton.frame))
        XCTAssertGreaterThanOrEqual(pill(browser).frame.maxX, sidebar.sitePermissionsButton.frame.maxX)

        // An Easel has no page: no strip, and the command does nothing (as the other page commands).
        _ = try await openTabAndWait(fixtureURL("/dev/app"))
        XCTAssertTrue(bar(browser).isHidden == false)
        _ = try XCTUnwrap(browser.newEasel())
        let okay6 = await waitUntil { self.bar(browser).isHidden }
        XCTAssertTrue(okay6)
        XCTAssertFalse(browser.availableCommands.contains(.developerMode))
        _ = window

        // Incognito: the face shows; switching it off is remembered for the session, never saved.
        let incognito = AereAppController.shared.openIncognitoWindow()
        defer { incognito.window?.close() }
        _ = incognito.openTab(url: fixtureURL("/dev/app"))
        let okay7 = await waitUntil { incognito.rootView.sidebar.devModeBar.isHidden == false }
        XCTAssertTrue(okay7)
        try choosePillToggle(in: incognito)
        XCTAssertTrue(incognito.rootView.sidebar.devModeBar.isHidden)
        XCTAssertTrue(AereSettings.shared.devModeAnswers(profileID: incognito.currentSpace.profileID).isEmpty,
                      "Nothing about a private window's sites is saved")
        XCTAssertNil(AereSettings.shared.defaults.data(forKey: AereSettings.devModeSitesKey))
        XCTAssertEqual(DevMode.sessionAnswers[incognito.currentSpace.profileID]?.values.first, false)
    }
}
