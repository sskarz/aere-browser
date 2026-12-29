@testable import Aere_Browser
import AppKit
import CoreFoundation
import CoreGraphics
import Foundation
import QuartzCore
import SwiftUI
import WebKit
import XCTest

/// Adversarial: scenarios and helpers of SidebarLayoutE2ETests, moved from AdversarialSidebarLayoutE2ETests.swift.
@MainActor
extension SidebarLayoutE2ETests {

    // MARK: Pinned home

    /// A pinned tab on a data: page is away from home ("/" and the menu's Back to Pinned URL), but "Set Pinned URL"
    /// refuses it. `pushState` away counts, `history.back()` comes home. "Set Pinned URL to This Page" during a
    /// navigation that hasn't committed takes the page on screen, not the one only requested (with the other's
    /// title). Comparison rules on ports, case, IPv6, trailing slashes and file URLs.
    func scenarioPinnedHomeOnNonWebPagesHistoryAPIAndPendingLoads() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        let workspace = try workspace
        fixtureServer.registerRoute("/qa13a/spa") { _ in
            .html("<!doctype html><html><head><meta charset=\"utf-8\"><title>SPA</title></head><body>spa</body></html>")
        }
        fixtureServer.registerRoute("/qa13a/slow") { _ in
            LocalHTTPFixtureServer.HTTPResponse(body: Data(
                "<!doctype html><html><head><meta charset=\"utf-8\"><title>Slow</title></head><body>slow</body></html>".utf8),
                delay: 2.5)
        }
        let tab = try await openTabAndWait(fixtureURL("/qa13a/spa"))
        try chooseMenuItem("aere.menu.pin", for: .item(tab.id), in: browser)
        let item = try self.item(tab.id)
        let pinnedRow = try row(tab.id, in: window)
        XCTAssertFalse(pinnedRow.isAwayFromHome)

        // A data: page is somewhere else.
        tab.load(URL(string: "data:text/html,<title>Data Page</title>data")!)
        let onData = await waitForLoad(of: tab, title: "Data Page")
        XCTAssertTrue(onData)
        let dataAway = await waitUntil { pinnedRow.isAwayFromHome }
        XCTAssertTrue(dataAway, "A pinned tab showing a data: page is away from its pinned URL")
        XCTAssertTrue(browser.isAwayFromPinnedURL(item))
        let menu = try XCTUnwrap(browser.menu(for: .item(tab.id)))
        XCTAssertEqual(menu.item(withIdentifier: "aere.menu.backToPinnedURL")?.isEnabled, true, "Back is offered")
        XCTAssertEqual(menu.item(withIdentifier: "aere.menu.setPinnedURL")?.isEnabled, false, "A data: page can't be home")
        XCTAssertFalse(workspace.setPinnedURLToCurrent(tab.id), "Refused for a data: page")
        XCTAssertEqual(item.url?.path(), "/qa13a/spa")
        click(pinnedRow.homeButton, at: NSPoint(x: pinnedRow.homeButton.iconRect.midX, y: pinnedRow.homeButton.iconRect.midY))
        let home = await waitForLoad(of: tab, title: "SPA")
        XCTAssertTrue(home)
        XCTAssertEqual(tab.state.url?.path(), "/qa13a/spa")
        let homeAgain = await waitUntil { !pinnedRow.isAwayFromHome }
        XCTAssertTrue(homeAgain)

        // about:blank (what a tab shows before its first page) never shows the marker.
        XCTAssertFalse(PinnedHome.isAway(current: URL(string: "about:blank"), initial: nil, home: item.url))

        // pushState to another path is away; history.back() is home again.
        _ = try await evaluateJavaScript("history.pushState(null, '', '/qa13a/spa/inbox'); 0", in: webView(of: tab))
        let pushed = await waitUntil { pinnedRow.isAwayFromHome }
        XCTAssertTrue(pushed, "pushState away from home shows the '/'")
        _ = try await evaluateJavaScript("history.back(); 0", in: webView(of: tab))
        let backHome = await waitUntil { !pinnedRow.isAwayFromHome && tab.state.url?.path() == "/qa13a/spa" }
        XCTAssertTrue(backHome, "history.back() to the pinned URL")
        // replaceState rewrites the entry that was requested as home: like a redirect, it stays home (documented).
        _ = try await evaluateJavaScript("history.replaceState(null, '', '/qa13a/spa/replaced'); 0", in: webView(of: tab))
        try await Task.sleep(for: .milliseconds(200))
        print("M13A-QA replaceState away=\(browser.isAwayFromPinnedURL(item)) url=\(tab.state.url?.path() ?? "nil")")

        // Set Pinned URL while the next page is only requested: the page on screen is what becomes home.
        _ = await load("/page-b", title: "Page B", in: tab)
        tab.load(fixtureURL("/qa13a/slow"))
        let pending = await waitUntil { tab.state.url?.path() == "/qa13a/slow" && tab.state.isLoading }
        XCTAssertTrue(pending, "The slow page is requested (WKWebView.url is the provisional URL)")
        XCTAssertEqual(tab.state.title, "Page B", "Page B is still on screen")
        workspace.setPinnedURLToCurrent(tab.id)
        XCTAssertEqual(item.url?.path(), "/page-b", "Home is the page on screen, not the one only requested")
        XCTAssertEqual(item.title, "Page B")
        let slow = await waitForLoad(of: tab, title: "Slow")
        XCTAssertTrue(slow)
        XCTAssertTrue(workspace.setPinnedURLToCurrent(tab.id))
        XCTAssertEqual(item.url?.path(), "/qa13a/slow")
        XCTAssertEqual(item.title, "Slow")

        // A script as home (an imported bookmarklet) is never run by Back to Pinned URL.
        item.url = URL(string: "javascript:document.title='HACKED';void(0)")
        browser.workspaceDidChange(workspace)
        browser.backToPinnedURL(tab.id)
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(tab.state.title, "Slow", "javascript: homes don't run")
        XCTAssertFalse(pinnedRow.isAwayFromHome, "No marker against a home that isn't a web page")

        // A home that 404s is still home once it's shown.
        item.url = fixtureURL("/status/404")
        browser.workspaceDidChange(workspace)
        let marked404 = await waitUntil { pinnedRow.isAwayFromHome }
        XCTAssertTrue(marked404)
        browser.backToPinnedURL(tab.id)
        let at404 = await waitUntil(timeout: 10) { tab.state.url?.path() == "/status/404" && !tab.state.isLoading }
        XCTAssertTrue(at404)
        let unmarked404 = await waitUntil { !pinnedRow.isAwayFromHome }
        XCTAssertTrue(unmarked404, "A 404 home is still home")

        // The comparison rules.
        func away(_ current: String, _ home: String) -> Bool {
            PinnedHome.isAway(current: URL(string: current), initial: nil, home: URL(string: home))
        }
        XCTAssertFalse(away("http://example.com:80/a", "http://example.com/a"))
        XCTAssertTrue(away("https://example.com:8443/a", "https://example.com/a"), "A different port is another site")
        XCTAssertTrue(away("http://example.com:443/a", "http://example.com/a"), "443 is only https's default")
        XCTAssertFalse(away("HTTPS://EXAMPLE.com/a", "https://example.com/a"), "Scheme and host ignore case")
        XCTAssertTrue(away("https://example.com/A", "https://example.com/a"), "Paths keep case")
        XCTAssertFalse(away("http://[::1]:8080/x/", "http://[::1]:8080/x"))
        XCTAssertTrue(away("http://[::1]:8080/x", "http://127.0.0.1:8080/x"))
        XCTAssertTrue(away("https://example.com/a?b=2&a=1", "https://example.com/a?a=1&b=2"), "Query order is kept")
        XCTAssertFalse(away("https://user:pw@example.com/a", "https://example.com/a"))
        XCTAssertFalse(away("file:///tmp/a.html#top", "file:///tmp/a.html"))
        XCTAssertTrue(away("https://example.com/a", "http://example.com/a"), "http and https are different pages")
        XCTAssertTrue(away("blob:https://example.com/1234", "https://example.com/a"), "A blob: page is away")
        XCTAssertFalse(away("about:blank", "https://example.com/a"))
        XCTAssertFalse(away("https://example.com/a", "javascript:void(0)"), "No home to compare with")
        XCTAssertFalse(away("https://example.com/inbox?a=1", "https://Example.com:443/inbox/?a=1#top"))
        XCTAssertTrue(away("https://example.com/inbox?a=2", "https://Example.com:443/inbox/?a=1#top"))
        XCTAssertTrue(away("http://example.com/inbox?a=1", "https://Example.com:443/inbox/?a=1#top"))
        XCTAssertFalse(away("about:blank", "https://Example.com:443/inbox/?a=1#top"), "Only web pages count")
        XCTAssertFalse(away("https://example.com", "https://example.com/"))
        XCTAssertFalse(NSApp.isActive)
    }

    /// Where pinned homes live: a redirect-landed home stays home through hibernation and a relaunch; a hibernated
    /// away tab keeps its "/" and goes home in the same tab; folders; favorites (menu only); a pinned tab in a Split
    /// View pane; incognito pins; and an away row can still be dragged by its icon.
    func scenarioPinnedHomeAcrossHibernationFoldersFavoritesSplitAndDrags() async throws {
        let storage = UUID()
        var window = relaunchSession(storageID: storage, arguments: ["-AppleInterfaceStyle", "Light"])
        var browser = try browser
        var workspace = try workspace

        // Redirect-landed home, then hibernate + wake, then relaunch + wake: still home.
        let redirected = try await openTabAndWait(fixtureURL("/page-a"))
        try chooseMenuItem("aere.menu.pin", for: .item(redirected.id), in: browser)
        let redirectItem = try item(redirected.id)
        redirectItem.url = fixtureURL("/redirect-1")
        browser.workspaceDidChange(workspace)
        browser.backToPinnedURL(redirected.id)
        let landed = await waitUntil(timeout: 10) {
            redirected.state.url?.path() == "/redirect-final" && !redirected.state.isLoading && redirected.state.title == "Redirect Final"
        }
        XCTAssertTrue(landed)
        // WebKit's back/forward item keeps the URL that was asked for, so a server redirect from home is still home.
        let initial = await waitUntil { redirected.state.currentItemInitialURL?.path() == "/redirect-1" }
        XCTAssertTrue(initial, "The back/forward item remembers the requested URL (got \(String(describing: redirected.state.currentItemInitialURL)))")
        XCTAssertFalse(browser.isAwayFromPinnedURL(redirectItem), "A redirect from home is home")
        let redirectedRow = try row(redirected.id, in: window)
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertFalse(redirectedRow.isAwayFromHome)
        redirected.hibernate()
        XCTAssertTrue(redirected.state.isHibernated)
        XCTAssertFalse(browser.isAwayFromPinnedURL(redirectItem), "Hibernated: still home")
        redirected.wake()
        let woke = await waitUntil(timeout: 10) { redirected.state.url?.path() == "/redirect-final" && !redirected.state.isLoading }
        XCTAssertTrue(woke)
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertFalse(try row(redirected.id, in: window).isAwayFromHome, "Woken: still home")

        // A hibernated away tab keeps its "/" and the click goes home in the same tab (waking it).
        let sleeper = try await openTabAndWait(fixtureURL("/page-a?title=Sleeper"))
        try chooseMenuItem("aere.menu.pin", for: .item(sleeper.id), in: browser)
        _ = await load("/page-b", title: "Page B", in: sleeper)
        var sleeperRow = try row(sleeper.id, in: window)
        let sleeperAway = await waitUntil { sleeperRow.isAwayFromHome }
        XCTAssertTrue(sleeperAway)
        browser.selectTab(id: redirected.id)
        sleeper.hibernate()
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertTrue(sleeperRow.isAwayFromHome, "A hibernated tab away from home keeps its '/'")
        let tabCount = browser.tabs.count
        click(sleeperRow.homeButton, at: NSPoint(x: sleeperRow.homeButton.iconRect.midX, y: sleeperRow.homeButton.iconRect.midY))
        let sleeperHome = await waitForLoad(of: sleeper, title: "Sleeper")
        XCTAssertTrue(sleeperHome, "Home from hibernation")
        XCTAssertEqual(browser.selectedTabID, sleeper.id)
        XCTAssertEqual(browser.tabs.count, tabCount)
        XCTAssertFalse(sleeper.state.isHibernated)

        // In a folder: the marker sits after the indented icon and the click still goes home.
        let folder = browser.newFolder(containing: sleeper.id)
        _ = await load("/page-c", title: "Page C", in: sleeper)
        sleeperRow = try row(sleeper.id, in: window)
        let inFolderAway = await waitUntil { sleeperRow.isAwayFromHome }
        XCTAssertTrue(inFolderAway, "Pinned tabs in folders get the marker")
        XCTAssertGreaterThan(sleeperRow.homeButton.frame.minX, 4, "Indented with the row")
        click(sleeperRow.homeButton, at: NSPoint(x: sleeperRow.homeButton.iconRect.midX, y: sleeperRow.homeButton.iconRect.midY))
        let folderHome = await waitForLoad(of: sleeper, title: "Sleeper")
        XCTAssertTrue(folderHome)
        _ = folder

        // Favorites: no marker on the tile, but the menu goes home.
        let fav = try await openTabAndWait(fixtureURL("/page-a?title=Fav"))
        workspace.addToFavorites(fav.id)
        let favItem = try item(fav.id)
        XCTAssertEqual(favItem.section, .favorite)
        _ = await load("/page-b", title: "Page B", in: fav)
        let favMenu = try XCTUnwrap(browser.menu(for: .item(fav.id)))
        XCTAssertEqual(favMenu.item(withIdentifier: "aere.menu.backToPinnedURL")?.isEnabled, true)
        try chooseMenuItem("aere.menu.backToPinnedURL", for: .item(fav.id), in: browser)
        let favHome = await waitForLoad(of: fav, title: "Fav")
        XCTAssertTrue(favHome)

        // A pinned tab in a Split View pane goes home in its pane.
        let splitPinned = try await openTabAndWait(fixtureURL("/page-a?title=SplitHome"))
        try chooseMenuItem("aere.menu.pin", for: .item(splitPinned.id), in: browser)
        let other = try await openTabAndWait(fixtureURL("/page-c"))
        browser.selectTab(id: splitPinned.id)
        try chooseMenuItem("aere.menu.addToSplit", for: .item(other.id), in: browser)
        _ = await load("/page-b", title: "Page B", in: splitPinned)
        let splitRow = try row(splitPinned.id, in: window)
        let splitAway = await waitUntil { splitRow.isAwayFromHome }
        XCTAssertTrue(splitAway)
        browser.selectTab(id: other.id)
        click(splitRow.homeButton, at: NSPoint(x: splitRow.homeButton.iconRect.midX, y: splitRow.homeButton.iconRect.midY))
        let splitHome = await waitForLoad(of: splitPinned, title: "SplitHome")
        XCTAssertTrue(splitHome)
        XCTAssertEqual(other.state.url?.path(), "/page-c", "The other pane is untouched")
        XCTAssertTrue(browser.rootView.container.isShowingSplit, "Still split")
        browser.unsplitCurrent()

        // An away row can still be dragged by its icon: the drag reorders, it doesn't go home.
        let first = try await openTabAndWait(fixtureURL("/page-a?title=DragFirst"))
        try chooseMenuItem("aere.menu.pin", for: .item(first.id), in: browser)
        let second = try await openTabAndWait(fixtureURL("/page-a?title=DragSecond"))
        try chooseMenuItem("aere.menu.pin", for: .item(second.id), in: browser)
        _ = await load("/page-b", title: "Page B", in: second)
        let secondRow = try row(second.id, in: window)
        let secondAway = await waitUntil { secondRow.isAwayFromHome }
        XCTAssertTrue(secondAway)
        let pinnedBefore = workspace.pinnedTree(in: browser.currentSpace).filter { $0.depth == 0 }.map(\.item.id)
        let firstRow = try row(first.id, in: window)
        let iconPoint = secondRow.homeButton.convert(NSPoint(x: secondRow.homeButton.iconRect.midX,
                                                             y: secondRow.homeButton.iconRect.midY), to: nil)
        let target = firstRow.convert(NSPoint(x: firstRow.bounds.midX, y: firstRow.bounds.height * 0.2), to: nil)
        driver.pressAndDrag(from: iconPoint, through: [target], in: window)
        let indicator = try XCTUnwrap(driver.findView(identifier: "aere.sidebarDropIndicator", in: window))
        XCTAssertEqual(indicator.accessibilityValue() as? String, "before:\(first.id.uuidString)",
                       "Dragging by the icon of an away row starts a drag")
        driver.release(at: target, in: window)
        let pinnedAfter = workspace.pinnedTree(in: browser.currentSpace).filter { $0.depth == 0 }.map(\.item.id)
        XCTAssertNotEqual(pinnedAfter, pinnedBefore, "The drag reordered")
        XCTAssertEqual(pinnedAfter.firstIndex(of: second.id).map { $0 + 1 }, pinnedAfter.firstIndex(of: first.id))
        XCTAssertEqual(second.state.url?.path(), "/page-b", "A drag isn't a click: no trip home")

        // Incognito: pins and Set Pinned URL stay in the incognito window, nothing reaches the saved workspace.
        let incognito = AereAppController.shared.openIncognitoWindow()
        let privateWindow = try XCTUnwrap(incognito.window)
        let privateTab = incognito.openTab(url: fixtureURL("/page-a?title=Private"))
        let privateLoaded = await waitForLoad(of: privateTab, title: "Private")
        XCTAssertTrue(privateLoaded)
        try chooseMenuItem("aere.menu.pin", for: .item(privateTab.id), in: incognito)
        _ = await load("/page-b", title: "Page B", in: privateTab)
        let privateRow = try row(privateTab.id, in: privateWindow)
        let privateAway = await waitUntil { privateRow.isAwayFromHome }
        XCTAssertTrue(privateAway)
        try chooseMenuItem("aere.menu.setPinnedURL", for: .item(privateTab.id), in: incognito)
        XCTAssertEqual(incognito.workspace.items[privateTab.id]?.url?.path(), "/page-b")
        XCTAssertNil(workspace.items[privateTab.id], "Incognito pins aren't in the saved workspace")
        privateWindow.close()

        // Relaunch: the redirect-landed home is still home once woken.
        window = relaunchSession(storageID: storage, arguments: ["-AppleInterfaceStyle", "Light"])
        browser = try self.browser
        workspace = try self.workspace
        browser.selectTab(id: redirected.id)
        let restored = try XCTUnwrap(browser.selectedTab)
        let restoredLoaded = await waitUntil(timeout: 10) { restored.state.url?.path() == "/redirect-final" && !restored.state.isLoading }
        XCTAssertTrue(restoredLoaded)
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertFalse(try row(redirected.id, in: window).isAwayFromHome, "After a relaunch: still home")
        XCTAssertNil(workspace.items[privateTab.id])
        XCTAssertFalse(NSApp.isActive)
    }

    // MARK: Compact mode

    /// The edge brings the sidebar in at the smallest window, a large one and in between, from the top, middle and
    /// bottom of the edge; jitter at the edge slides it once; a card over the window (History) keeps it out; the
    /// Command Bar leaves it hidden; cards opened from it (Space editor, colour picker) bring it in beside their
    /// control and stay inside the window; a drag out of it keeps it until it ends.
    func scenarioCompactModeAtEverySizeWithJitterOverlaysAndDrags() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        let first = try await openTabAndWait(fixtureURL("/page-a"))
        _ = try await openTabAndWait(fixtureURL("/page-b"))
        let root = browser.rootView
        setCollapsedEverywhere(true)
        let delay = Int(FloatingSidebarController.hideDelay * 1000) + 100

        for size in [NSSize(width: 560, height: 420), NSSize(width: 1400, height: 900), NSSize(width: 900, height: 600)] {
            resize(window, to: size)
            XCTAssertEqual(root.bounds.size.width, max(size.width, window.minSize.width), accuracy: 1)
            XCTAssertFalse(root.isSidebarRevealed)
            for y in [1, root.bounds.midY, root.bounds.height - 1] {
                movePointer(to: NSPoint(x: 0.5, y: y), in: browser)
                XCTAssertTrue(root.isSidebarRevealed, "The edge reveals at \(size) y=\(y)")
                XCTAssertTrue(root.bounds.contains(root.sidebar.frame), "Inside the window at \(size): \(root.sidebar.frame)")
                XCTAssertFalse(root.header.isHidden)
                movePointer(to: NSPoint(x: root.bounds.width - 30, y: root.bounds.midY), in: browser)
                let hidden = await waitUntil(timeout: 3) { !root.isSidebarRevealed }
                XCTAssertTrue(hidden)
            }
        }
        saveSnapshot(window: window, "m13a-qa-compact-mid-size")

        // Jitter at the edge: one slide in, one out.
        let edge = NSPoint(x: 2, y: root.bounds.midY)
        let page = NSPoint(x: root.bounds.width - 40, y: root.bounds.midY)
        let slides = root.slideCount
        for i in 0..<40 { movePointer(to: i.isMultiple(of: 2) ? edge : page, in: browser) }
        XCTAssertEqual(root.slideCount, slides + 1, "Jitter doesn't thrash the slide")
        XCTAssertTrue(root.isSidebarRevealed)
        XCTAssertTrue(root.floating.isHidePending)
        let jitterHidden = await waitUntil(timeout: 3) { !root.isSidebarRevealed }
        XCTAssertTrue(jitterHidden)
        XCTAssertEqual(root.slideCount, slides + 2)

        // A card over the window: the edge does nothing beneath it.
        browser.showHistory()
        XCTAssertNotNil(root.overlay)
        movePointer(to: edge, in: browser)
        XCTAssertFalse(root.isSidebarRevealed, "No sliding in under a card's backdrop")
        browser.dismissOverlay()
        movePointer(to: edge, in: browser)
        XCTAssertTrue(root.isSidebarRevealed, "Back to normal once it closes")
        movePointer(to: page, in: browser)
        let hiddenAfterCard = await waitUntil(timeout: 3) { !root.isSidebarRevealed }
        XCTAssertTrue(hiddenAfterCard)

        // The Command Bar leaves the sidebar alone.
        browser.showCommandBar(.newTab)
        XCTAssertTrue(browser.commandBar.isVisible)
        XCTAssertFalse(root.isSidebarRevealed)
        browser.commandBar.dismiss()

        // Cards opened from the hidden sidebar (from the Command Bar or a menu) bring it in beside their control.
        for open in [{ browser.showSpaceEditor(editing: browser.currentSpaceID) },
                     { browser.showSpaceColorPicker(for: browser.currentSpaceID) },
                     { browser.showProfileSwitcher() }] {  // (2026-12-14) Downloads is the Library drawer now, over the column
            XCTAssertFalse(root.isSidebarRevealed)
            open()
            XCTAssertTrue(root.isSidebarRevealed, "Its control is shown")
            let card = try overlayCardFrame(browser)
            XCTAssertTrue(root.bounds.contains(card), "Card inside the window: \(card)")
            XCTAssertLessThan(card.minX, root.sidebar.frame.maxX, "Beside the sidebar")
            movePointer(to: page, in: browser)
            try await Task.sleep(for: .milliseconds(delay))
            XCTAssertTrue(root.isSidebarRevealed, "Kept while the card is up")
            browser.dismissOverlay()
            let gone = await waitUntil(timeout: 3) { !root.isSidebarRevealed }
            XCTAssertTrue(gone)
        }

        // A drag out of the floating sidebar keeps it until the drag ends.
        movePointer(to: edge, in: browser)
        let firstRow = try row(first.id, in: window)
        let start = firstRow.convert(NSPoint(x: firstRow.bounds.midX, y: firstRow.bounds.midY), to: nil)
        let pageInWindow = root.convert(page, to: nil)
        driver.pressAndDrag(from: start, through: [pageInWindow], in: window)
        movePointer(to: page, in: browser)
        try await Task.sleep(for: .milliseconds(delay))
        XCTAssertTrue(root.isSidebarRevealed, "Not while a drag from it is going on")
        driver.release(at: pageInWindow, in: window)
        movePointer(to: page, in: browser)
        let afterDrag = await waitUntil(timeout: 3) { !root.isSidebarRevealed }
        XCTAssertTrue(afterDrag)
        XCTAssertNotNil(browser.workspace.items[first.id], "Dropping on the page did nothing to the tab")
        XCTAssertFalse(NSApp.isActive)
    }

    /// Compact mode and Split View: the floating sidebar and its header lie over a pane, and a click on the header's
    /// Back there goes back in the focused pane without moving the focus. Quick toggling leaves a clean layout,
    /// including with a card held open; several windows and incognito follow the setting, each revealing on its own;
    /// a tiny right-hand compact window.
    func scenarioCompactModeSplitQuickTogglesWindowsAndRightEdge() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        resize(window, to: NSSize(width: 1100, height: 720))
        let root = browser.rootView
        let a = try await openTabAndWait(fixtureURL("/page-a?title=LeftA"))
        _ = await load("/page-b", title: "Page B", in: a)
        let b = try await openTabAndWait(fixtureURL("/page-a?title=RightA"))
        _ = await load("/page-c", title: "Page C", in: b)
        browser.selectTab(id: a.id)
        try chooseMenuItem("aere.menu.addToSplit", for: .item(b.id), in: browser)
        let splitShown = await waitUntil { root.container.isShowingSplit }
        XCTAssertTrue(splitShown)
        setCollapsedEverywhere(true)
        movePointer(to: NSPoint(x: 2, y: root.bounds.midY), in: browser)
        XCTAssertTrue(root.isSidebarRevealed)
        let back = root.header.backButton
        let backPoint = back.convert(NSPoint(x: back.bounds.midX, y: back.bounds.midY), to: nil)
        let split = root.container.splitView
        let under = try XCTUnwrap(split.paneIndex(atWindowPoint: backPoint), "The header lies over a pane")
        // Focus the other pane, the one not under the floating header.
        let tabs = [a, b]
        let paneTabs = browser.currentSplitGroup?.itemIDs ?? []
        XCTAssertEqual(paneTabs.count, 2)
        let focusedID = paneTabs[1 - under]
        let focusedTab = try XCTUnwrap(tabs.first { $0.id == focusedID })
        let underTab = try XCTUnwrap(tabs.first { $0.id == paneTabs[under] })
        browser.selectTab(id: focusedID)
        XCTAssertEqual(split.focusedIndex, 1 - under)
        let underURL = underTab.state.url
        movePointer(to: NSPoint(x: root.sidebar.frame.midX, y: root.sidebar.frame.midY), in: browser)
        driver.clickInWindow(at: backPoint, in: window)
        let wentBack = await waitUntil(timeout: 10) { focusedTab.state.url?.path() == "/page-a" && !focusedTab.state.isLoading }
        XCTAssertTrue(wentBack, "Back went back in the focused pane")
        XCTAssertEqual(split.focusedIndex, 1 - under, "The click on the floating header didn't move the focus")
        XCTAssertEqual(browser.selectedTabID, focusedID)
        XCTAssertEqual(underTab.state.url, underURL, "The pane under the header stayed where it was")
        // A click into a pane's page still focuses it.
        let underPane = split.panes[under]
        let pagePoint = underPane.convert(NSPoint(x: underPane.bounds.maxX - 30, y: underPane.bounds.midY), to: nil)
        XCTAssertFalse(root.sidebar.frame.contains(root.convert(pagePoint, from: nil)), "Clear of the sidebar")
        driver.clickInWindow(at: pagePoint, in: window)
        XCTAssertEqual(split.focusedIndex, under, "A click into the other pane focuses it")
        browser.unsplitCurrent()

        // Quick toggles, ending off: the normal layout, sidebar under the page card again.
        setCollapsedEverywhere(false)
        root.layoutSubtreeIfNeeded()
        let normalContainer = root.container.frame
        let normalSidebar = root.sidebar.frame
        for i in 0..<21 { setCollapsedEverywhere(i.isMultiple(of: 2)) }
        XCTAssertTrue(root.isSidebarCollapsed)
        setCollapsedEverywhere(false)
        XCTAssertEqual(root.container.frame, normalContainer)
        XCTAssertEqual(root.sidebar.frame, normalSidebar)
        XCTAssertFalse(root.sidebar.isFloating)
        XCTAssertFalse(root.sidebar.isHidden)
        XCTAssertFalse(root.header.isHidden)
        XCTAssertTrue(root.floatingShadow.isHidden)
        let order = root.subviews
        XCTAssertLessThan(try XCTUnwrap(order.firstIndex(of: root.sidebar)), try XCTUnwrap(order.firstIndex(of: root.container)),
                          "The sidebar is back under the page card")

        // Turned off with a card held open, then on again: nothing stale.
        setCollapsedEverywhere(true)
        browser.showProfileSwitcher()
        XCTAssertTrue(root.isSidebarRevealed)
        setCollapsedEverywhere(false)
        XCTAssertFalse(root.sidebar.isHidden)
        browser.dismissOverlay()
        try await Task.sleep(for: .milliseconds(Int(FloatingSidebarController.hideDelay * 1000) + 100))
        XCTAssertFalse(root.sidebar.isHidden, "No stray hide after compact mode is off")
        setCollapsedEverywhere(true)
        XCTAssertFalse(root.isSidebarRevealed)
        movePointer(to: NSPoint(x: root.bounds.width - 40, y: root.bounds.midY), in: browser)
        try await Task.sleep(for: .milliseconds(Int(FloatingSidebarController.hideDelay * 1000) + 100))
        XCTAssertFalse(root.isSidebarRevealed)
        XCTAssertEqual(root.accessibilityValue() as? String, "left collapsed")

        // A second window and an incognito one follow the setting; each reveals on its own.
        let second = try XCTUnwrap(AereAppController.shared.openBrowserWindow())
        let incognito = AereAppController.shared.openIncognitoWindow()
        setCollapsedEverywhere(true)
        for other in [second, incognito] {
            XCTAssertTrue(other.rootView.isSidebarCollapsed)
            XCTAssertFalse(other.rootView.isSidebarRevealed)
        }
        movePointer(to: NSPoint(x: 2, y: second.rootView.bounds.midY), in: second)
        XCTAssertTrue(second.rootView.isSidebarRevealed)
        XCTAssertFalse(root.isSidebarRevealed, "Only the window the pointer is in")
        XCTAssertFalse(incognito.rootView.isSidebarRevealed)
        movePointer(to: NSPoint(x: 2, y: incognito.rootView.bounds.midY), in: incognito)
        XCTAssertTrue(incognito.rootView.isSidebarRevealed, "Incognito windows reveal too")
        incognito.window?.close()
        second.window?.close()

        // Right edge, tiny window: the sidebar and its cards stay inside.
        AereSettings.shared.setSidebarOnRight(true)
        resize(window, to: NSSize(width: 560, height: 420))
        movePointer(to: NSPoint(x: 2, y: root.bounds.midY), in: browser)
        XCTAssertFalse(root.isSidebarRevealed, "The left edge does nothing")
        movePointer(to: NSPoint(x: root.bounds.width - 0.5, y: 1), in: browser)
        XCTAssertTrue(root.isSidebarRevealed)
        XCTAssertTrue(root.bounds.contains(root.sidebar.frame))
        browser.showProfileSwitcher()
        let card = try overlayCardFrame(browser)
        XCTAssertTrue(root.bounds.contains(card), "Card inside the tiny window: \(card)")
        saveSnapshot(window: window, "m13a-qa-right-compact-tiny")
        browser.dismissOverlay()
        AereSettings.shared.setSidebarOnRight(false)
        setCollapsedEverywhere(false)
        XCTAssertFalse(NSApp.isActive)
    }

    /// The floating sidebar is the top layer of the page area: with the find bar open (it sits at the card's top
    /// right, under the header of a right-hand floating sidebar, and over a left-hand one in a narrow window) a
    /// click on the traffic lights or Back still reaches them. The edge strip never overlaps the page card. ⌘L works
    /// with the sidebar hidden. An Easel fills the full card and the sidebar floats over it.
    func scenarioCompactFloatingSidebarIsAboveTheFindBarAndEasels() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        let root = browser.rootView
        _ = try await openTabAndWait(fixtureURL("/find-target"))
        setCollapsedEverywhere(true)
        for (right, size) in [(true, NSSize(width: 1100, height: 720)), (false, NSSize(width: 560, height: 420))] {
            AereSettings.shared.setSidebarOnRight(right)
            resize(window, to: size)
            // (ui-fixes) The card itself (not its checker shadow, which may reach the strip) is clear of the edge strip.
            let pageCard = root.container.convert(root.container.cardRect, to: root)
            XCTAssertFalse(root.floatingEdgeZone.intersects(pageCard), "The edge strip is clear of the page card")
            browser.showFind()
            XCTAssertTrue(browser.isFindBarVisible)
            movePointer(to: NSPoint(x: right ? root.bounds.width - 2 : 2, y: root.bounds.midY), in: browser)
            XCTAssertTrue(root.isSidebarRevealed)
            root.layoutSubtreeIfNeeded()
            let find = try XCTUnwrap(root.findBar).frame
            var covered = 0
            for id in ["aere.closeWindowButton", "aere.zoomWindowButton", "aere.navBackButton", "aere.navForwardButton"] {
                let button = try XCTUnwrap(driver.findView(identifier: id, in: window))
                let center = button.convert(NSPoint(x: button.bounds.midX, y: button.bounds.midY), to: nil)
                if find.contains(root.convert(center, from: nil)) { covered += 1 }
                let hit = root.hitTest(root.superview?.convert(center, from: nil) ?? center)
                XCTAssertTrue(hit === button || hit?.isDescendant(of: button) == true,
                              "\(id) is reachable over the find bar (\(right ? "right" : "left"), \(size)); hit \(String(describing: hit))")
            }
            print("M13A-QA find bar over \(covered) header controls (\(right ? "right" : "left"), \(size))")
            saveSnapshot(window: window, "m13a-qa-compact-find-\(right ? "right" : "left")")
            browser.closeFind()
            movePointer(to: NSPoint(x: root.bounds.midX, y: root.bounds.midY), in: browser)
            let hidden = await waitUntil(timeout: 3) { !root.isSidebarRevealed }
            XCTAssertTrue(hidden)
        }
        // Opened while compact: the find bar stays under the floating sidebar.
        setCollapsedEverywhere(false)
        browser.showFind()
        setCollapsedEverywhere(true)
        movePointer(to: NSPoint(x: 2, y: root.bounds.midY), in: browser)
        let order = root.subviews
        let findIndex = try XCTUnwrap(order.firstIndex { $0 === root.findBar })
        XCTAssertLessThan(findIndex, try XCTUnwrap(order.firstIndex(of: root.sidebar)), "Find bar under the floating sidebar")
        XCTAssertLessThan(findIndex, try XCTUnwrap(order.firstIndex(of: root.header)))
        browser.closeFind()
        movePointer(to: NSPoint(x: root.bounds.midX, y: root.bounds.midY), in: browser)
        let hiddenAgain = await waitUntil(timeout: 3) { !root.isSidebarRevealed }
        XCTAssertTrue(hiddenAgain)

        // ⌘L with the sidebar hidden: the Command Bar opens on the current page, the sidebar stays away.
        XCTAssertTrue(driver.sendKeyEquivalent(characters: "l", modifierFlags: .command, keyCode: 37, in: window))
        let opened = await waitUntil { browser.commandBar.isVisible }
        XCTAssertTrue(opened, "⌘L works with the sidebar hidden")
        XCTAssertFalse(root.isSidebarRevealed)
        browser.commandBar.dismiss()

        // An Easel takes the full card; the sidebar floats over it.
        let easel = try XCTUnwrap(browser.newEasel())
        let canvas = try XCTUnwrap(driver.findViews(identifier: "aere.easelCanvas", in: window).first { !$0.isHiddenOrHasHiddenAncestor })
        let canvasFrame = canvas.convert(canvas.bounds, to: root)
        XCTAssertTrue(root.container.frame.insetBy(dx: -1, dy: -1).contains(canvasFrame))
        XCTAssertGreaterThan(canvasFrame.width, root.bounds.width - 120, "The Sketchbook has the whole width")
        movePointer(to: NSPoint(x: 2, y: root.bounds.midY), in: browser)
        XCTAssertTrue(root.isSidebarRevealed)
        XCTAssertEqual(browser.selectedTabID, easel)
        saveSnapshot(window: window, "m13a-qa-compact-easel")
        setCollapsedEverywhere(false)
        AereSettings.shared.setSidebarOnRight(false)
        XCTAssertFalse(NSApp.isActive)
    }

    // MARK: Sidebar on the right

    /// With the sidebar on the right, in the smallest window and a normal one, every card opened from a sidebar
    /// control stays inside the window and beside its control (and the same with the sidebar on the left in the
    /// smallest window). The real traffic lights are where they're drawn: zoom and close work by real clicks.
    /// Little Arc doesn't change. Two windows come back on the right after a relaunch.
    func scenarioRightSidebarCardsTrafficLightsLittleArcAndRestore() async throws {
        let storage = UUID()
        var window = relaunchSession(storageID: storage, arguments: ["-AppleInterfaceStyle", "Light"])
        var browser = try browser
        let workspace = try workspace
        let page = try await openTabAndWait(fixtureURL("/page-a"))
        try chooseMenuItem("aere.menu.pin", for: .item(page.id), in: browser)
        let folder = browser.newFolder(containing: page.id)
        browser.selectTab(id: page.id)
        let root = browser.rootView
        let sidebar = root.sidebar

        typealias CardCase = (name: String, anchor: NSView?, open: () -> Void)
        let cases: [CardCase] = [
            // (2026-12-13) The profile pill and the Archived Tabs button left the footer, and Downloads shows there
            // only while something downloads: their cards open by the +, whose menu offers them.
            ("profiles", sidebar.newSpaceButton, { browser.showProfileSwitcher() }),
            // (2026-12-27) The Library stands at the window's edge and pushes the sidebar aside; the recent downloads are at
            // their own button.
            ("archive", nil, { browser.showArchiveDrawer() }),
            ("library", nil, { browser.showDownloads() }),
            ("downloads", sidebar.libraryButton, { browser.showDownloadsMenu() }),
            ("site settings", sidebar.sitePermissionsButton, { browser.showSiteSettings() }),
            ("boosts", sidebar.sitePermissionsButton, { browser.showBoosts() }),
            ("space editor", nil, { browser.showSpaceEditor(editing: browser.currentSpaceID) }),
            ("colour", nil, { browser.showSpaceColorPicker(for: browser.currentSpaceID) }),
            ("rename space", nil, { browser.showRenameSpace(browser.currentSpaceID) }),
            ("history", nil, { browser.showHistory() }),
            ("passwords", nil, { browser.showPasswords() }),
            ("addresses", nil, { browser.showAddresses() }),
        ]
        for (right, size) in [(true, NSSize(width: 560, height: 420)), (true, NSSize(width: 1100, height: 720)),
                              (false, NSSize(width: 560, height: 420))] {
            AereSettings.shared.setSidebarOnRight(right)
            resize(window, to: size)
            for card in cases {
                card.open()
                let overlayUp = await waitUntil(timeout: 3) { root.overlay != nil }
                XCTAssertTrue(overlayUp, "\(card.name) opened")
                let frame = try overlayCardFrame(browser)
                XCTAssertTrue(root.bounds.contains(frame), "\(card.name) inside the window (\(right ? "right" : "left"), \(size)): \(frame)")
                if let anchor = card.anchor {
                    let a = anchor.convert(anchor.bounds, to: root)
                    XCTAssertTrue(frame.maxX >= a.minX - 1 && frame.minX <= a.maxX + 1,
                                  "\(card.name) beside its control: card \(frame), control \(a)")
                }
                if right, size.width > 600, card.name == "space editor" { saveSnapshot(window: window, "m13a-qa-right-space-editor") }
                browser.dismissOverlay()
                let closed = await waitUntil(timeout: 3) { root.overlay == nil }
                XCTAssertTrue(closed)
            }
        }

        // The real traffic lights, on the right: each is what a click there hits; zoom and close by real clicks.
        AereSettings.shared.setSidebarOnRight(true)
        resize(window, to: NSSize(width: 1000, height: 700))
        for id in ["aere.closeWindowButton", "aere.minimizeWindowButton", "aere.zoomWindowButton"] {
            let button = try XCTUnwrap(driver.findView(identifier: id, in: window))
            let center = button.convert(NSPoint(x: button.bounds.midX, y: button.bounds.midY), to: nil)
            XCTAssertGreaterThan(center.x, window.frame.width / 2, "\(id) is on the right")
            let hit = window.contentView?.superview?.hitTest(center) ?? window.contentView?.hitTest(center)
            XCTAssertTrue(hit === button || hit?.isDescendant(of: button) == true, "\(id) gets the click (hit \(String(describing: hit)))")
        }
        let before = window.frame
        let zoom = try XCTUnwrap(driver.findView(identifier: "aere.zoomWindowButton", in: window))
        driver.clickInWindow(at: zoom.convert(NSPoint(x: zoom.bounds.midX, y: zoom.bounds.midY), to: nil), in: window)
        let zoomed = await waitUntil { window.frame.width > before.width }
        XCTAssertTrue(zoomed, "Zoom by a real click")
        window.setFrame(before, display: true)
        let second = try XCTUnwrap(AereAppController.shared.openBrowserWindow())
        let secondWindow = try XCTUnwrap(second.window)
        XCTAssertEqual(second.rootView.accessibilityValue() as? String, "right")

        // Little Arc is its own window: the layout settings don't touch it.
        func littleArcLayout() async throws -> [NSRect] {
            let little = try XCTUnwrap(AereAppController.shared.openLittleArc(url: fixtureURL("/page-b")))
            let littleWindow = try XCTUnwrap(little.window)
            littleWindow.contentView?.layoutSubtreeIfNeeded()
            let frames = littleWindow.contentView?.subviews.map(\.frame) ?? []
            littleWindow.close()
            return frames
        }
        setCollapsedEverywhere(true)
        let littleRight = try await littleArcLayout()
        setCollapsedEverywhere(false)
        AereSettings.shared.setSidebarOnRight(false)
        let littleLeft = try await littleArcLayout()
        XCTAssertEqual(littleRight, littleLeft, "Paper Plane lays out the same")
        AereSettings.shared.setSidebarOnRight(true)

        // Two windows, relaunch: both come back with the sidebar on the right.
        try await Task.sleep(for: .milliseconds(300))
        window = relaunchSession(storageID: storage, arguments: ["-AppleInterfaceStyle", "Light"])
        browser = try self.browser
        let restored = AereAppController.shared.browserControllers
        print("M13A-QA restored windows: \(restored.count)")
        XCTAssertFalse(restored.isEmpty)
        for controller in restored {
            XCTAssertEqual(controller.rootView.accessibilityValue() as? String, "right", "Restored on the right")
        }
        let restoredSidebar = browser.rootView.sidebar.frame
        XCTAssertEqual(restoredSidebar.maxX, browser.rootView.bounds.width - BrowserRootView.bezelThickness, accuracy: 0.5)

        // The second window's close button closes it by a real click.
        if restored.count > 1, let extra = restored.last, let extraWindow = extra.window, extra !== browser {
            let close = try XCTUnwrap(driver.findView(identifier: "aere.closeWindowButton", in: extraWindow))
            driver.clickInWindow(at: close.convert(NSPoint(x: close.bounds.midX, y: close.bounds.midY), to: nil), in: extraWindow)
            let closed = await waitUntil { !extraWindow.isVisible }
            XCTAssertTrue(closed, "Close by a real click on the right-hand traffic light")
        }
        _ = (secondWindow, workspace, window)
        XCTAssertFalse(NSApp.isActive)
    }
    // MARK: Helpers

    func row(_ id: UUID, in window: NSWindow) throws -> TabRowView {
        try XCTUnwrap(driver.findView(identifier: "aere.tabRow.\(id.uuidString)", in: window) as? TabRowView, "No row for \(id)")
    }

    /// A real click on an AppKit view's centre (or `point` in it), through the window.
    func click(_ view: NSView, at point: NSPoint? = nil) {
        guard let window = view.window else { return }
        window.layoutIfNeeded()
        let local = point ?? NSPoint(x: view.bounds.midX, y: view.bounds.midY)
        driver.clickInWindow(at: view.convert(local, to: nil), in: window)
    }

    func overlayCardFrame(_ browser: BrowserWindowController) throws -> NSRect {
        let overlay = try XCTUnwrap(browser.rootView.overlay, "An overlay is up")
        overlay.layoutSubtreeIfNeeded()
        return overlay.card.convert(overlay.card.bounds, to: browser.rootView)
    }

    func resize(_ window: NSWindow, to size: NSSize) {
        var frame = window.frame
        frame.size = size
        window.setFrame(frame, display: true)
        window.contentView?.layoutSubtreeIfNeeded()
    }
}
