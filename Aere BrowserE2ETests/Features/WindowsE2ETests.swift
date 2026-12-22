@testable import Aere_Browser
import AppKit
import Darwin
import Foundation
import SQLite3
import WebKit
import XCTest

/// Windows: session restore (every window, Safari-style closing, clamped frames) and dragging tabs between windows and to other apps.
@MainActor
final class WindowsE2ETests: AereE2ETestCase {
    /// Every open window comes back; closing windows one by one follows Safari; saved frames are clamped to existing screens.
    ///
    /// Merged from: WindowRestoreSmokeE2ETests.testEveryOpenWindowComesBackWithSpaceFrameSelectionSplitAndSidebar, WindowRestoreSmokeE2ETests.testClosingWindowsOneByOneFollowsSafari, WindowRestoreSmokeE2ETests.testSavedFramesAreClampedToTheScreensThatExist.
    func testWindowRestoreClosingAndClampedFrames() async throws {
        try await freshScenario("WindowRestoreSmoke.testEveryOpenWindowComesBackWithSpaceFrameSelectionSplitAndSidebar", first: true) { try await self.windowRestoreSmoke_everyOpenWindowComesBackWithSpaceFrameSelectionSplitAndSidebar() }
        try await freshScenario("WindowRestoreSmoke.testClosingWindowsOneByOneFollowsSafari") { try await self.windowRestoreSmoke_closingWindowsOneByOneFollowsSafari() }
        try await freshScenario("WindowRestoreSmoke.testSavedFramesAreClampedToTheScreensThatExist") { try await self.windowRestoreSmoke_savedFramesAreClampedToTheScreensThatExist() }
    }

    /// A tab dragged to another window's sidebar moves live (reopens across profiles); a dragged tab carries its URL and title.
    ///
    /// Merged from: DragBetweenWindowsSmokeE2ETests.testATabDraggedToAnotherWindowsSidebarMovesThereLiveAndAcrossProfilesReopens, DragBetweenWindowsSmokeE2ETests.testADraggedTabCarriesItsURLAndTitleForOtherApps.
    func testTabDragsBetweenWindowsAndToOtherApps() async throws {
        try await freshScenario("DragBetweenWindowsSmoke.testATabDraggedToAnotherWindowsSidebarMovesThereLiveAndAcrossProfilesReopens", first: true) { try await self.dragBetweenWindowsSmoke_aTabDraggedToAnotherWindowsSidebarMovesThereLiveAndAcrossProfilesReopens() }
        try await freshScenario("DragBetweenWindowsSmoke.testADraggedTabCarriesItsURLAndTitleForOtherApps") { try await self.dragBetweenWindowsSmoke_aDraggedTabCarriesItsURLAndTitleForOtherApps() }
    }

    /// Drags between windows with dialogs, video, splits and the last tab; a cross-profile drag shows the reload banner.
    ///
    /// Merged from: AdversarialM15aE2ETests.testDragsBetweenWindowsWithDialogsVideoSplitsAndTheLastTab, AdversarialM15aE2ETests.testACrossProfileDragShowsTheReloadBanner.
    /// Guards lessons: #308 #313 #316.
    func testDragsBetweenWindowsEdgeCasesAndTheCrossProfileBanner() async throws {
        try await freshScenario("AdversarialM15a.testDragsBetweenWindowsWithDialogsVideoSplitsAndTheLastTab (#308, #313, #316)", first: true) { try await self.adversarialM15a_dragsBetweenWindowsWithDialogsVideoSplitsAndTheLastTab() }
        try await freshScenario("AdversarialM15a.testACrossProfileDragShowsTheReloadBanner") { try await self.adversarialM15a_aCrossProfileDragShowsTheReloadBanner() }
    }

    /// Two windows with the same tab selected: the page is in one of them, and goes back to the other when that one closes or
    /// shows something else. Guards lesson #2343.
    func testAPageAnotherWindowTookComesBackWhenThatWindowLetsGo() async throws {
        try await freshScenario("the second window closes (#2343)", first: true) { try await self.sharedPage_comesBackWhenTheSecondWindowCloses() }
        try await freshScenario("the second window shows another tab (#2343)") { try await self.sharedPage_comesBackWhenTheSecondWindowShowsAnotherTab() }
        try await freshScenario("a Split View in both windows (#2343)") { try await self.sharedPage_bothPanesOfASplitComeBack() }
        try await freshScenario("a page in the miniplayer waits (#2343)") { try await self.sharedPage_waitsForTheMiniplayer() }
        try await freshScenario("a playing video another window shows doesn't pop out (#2343)") { try await self.sharedPage_aVideoAnotherWindowShowsStaysThere() }
    }

    // MARK: - The same tab in two windows (#2343)

    func isInCard(_ web: WKWebView, _ browser: BrowserWindowController) -> Bool {
        web.window === browser.window && web.isDescendant(of: browser.rootView.container) && !web.isHiddenOrHasHiddenAncestor
    }

    func sharedPage_comesBackWhenTheSecondWindowCloses() async throws {
        let first = try browser
        _ = try await openTabAndWait(fixtureURL("/page-a"))
        let tab = try await openTabAndWait(fixtureURL("/split/pane-x"))
        try await setInputValue("#pane-input", "typed", in: tab)
        let web = try webView(of: tab)
        let token = try await loadToken(of: tab)
        XCTAssertTrue(isInCard(web, first))
        XCTAssertTrue(try XCTUnwrap(first.window).makeFirstResponder(web))

        // The owner's steps: ⌘N, ⌘T and a page, ⌘W, then the window is closed.
        let second = try XCTUnwrap(app.openBrowserWindow())
        XCTAssertEqual(second.selectedItemID, tab.id)
        XCTAssertTrue(isInCard(web, second), "the new window opens on the Space's selected tab and takes its page")
        let other = second.openTab(url: fixtureURL("/page-b"))
        _ = await waitForLoad(of: other)
        second.closeTab(id: other.id)
        XCTAssertEqual(second.selectedItemID, tab.id)
        let taken = await waitUntil { self.isInCard(web, second) }
        XCTAssertTrue(taken, "back on the shared tab, the second window has its page")
        second.window?.close()

        let back = await waitUntil { self.isInCard(web, first) }
        XCTAssertTrue(back, "the first window has its page again, with no tab switch")
        XCTAssertEqual(first.selectedItemID, tab.id)
        XCTAssertEqual(web.frame, web.superview?.bounds)
        XCTAssertTrue(first.window?.firstResponder === web, "and the keyboard")
        XCTAssertTrue(try webView(of: tab) === web)
        let tokenAfter = try await loadToken(of: tab)
        XCTAssertEqual(tokenAfter, token, "not reloaded")
        let typed = try await inputValue("#pane-input", in: tab)
        XCTAssertEqual(typed, "typed")
    }

    func sharedPage_comesBackWhenTheSecondWindowShowsAnotherTab() async throws {
        let first = try browser
        let a = try await openTabAndWait(fixtureURL("/page-a"))
        let tab = try await openTabAndWait(fixtureURL("/page-b"))
        let web = try webView(of: tab)
        let second = try XCTUnwrap(app.openBrowserWindow())
        XCTAssertTrue(isInCard(web, second))
        second.selectTab(id: a.id)
        let back = await waitUntil { self.isInCard(web, first) }
        XCTAssertTrue(back, "the first window has its page while the second one is still open")
        let webA = try webView(of: a)
        XCTAssertTrue(isInCard(webA, second))
        // The second window takes it again when it is chosen there, and only one window has it.
        second.selectTab(id: tab.id)
        let taken = await waitUntil { self.isInCard(web, second) }
        XCTAssertTrue(taken)
        let stolen = await waitUntil(timeout: 0.3) { !self.isInCard(web, second) }
        XCTAssertFalse(stolen, "the first window doesn't take it from a window that shows it")
    }

    func sharedPage_bothPanesOfASplitComeBack() async throws {
        let first = try browser
        let a = try await openTabAndWait(fixtureURL("/page-a"))
        let b = try await openTabAndWait(fixtureURL("/page-b"))
        _ = try workspace.addToSplit(b.id, joining: a.id, in: first.currentSpace)
        first.selectTab(id: b.id)
        let webs = [try webView(of: a), try webView(of: b)]
        XCTAssertTrue(first.rootView.container.isShowingSplit)
        let second = try XCTUnwrap(app.openBrowserWindow())
        let taken = await waitUntil { webs.allSatisfy { self.isInCard($0, second) } }
        XCTAssertTrue(taken)
        second.window?.close()
        let back = await waitUntil { webs.allSatisfy { self.isInCard($0, first) } }
        XCTAssertTrue(back, "both panes have their pages again")
    }

    func sharedPage_waitsForTheMiniplayer() async throws {
        let first = try browser
        let a = try await openTabAndWait(fixtureURL("/page-a"))
        let opened = try await openTabAndWait(fixtureURL("/page-b"))
        let tab = try XCTUnwrap(opened as? WebKitTab)
        let web = try webView(of: tab)
        let second = try XCTUnwrap(app.openBrowserWindow())
        XCTAssertTrue(isInCard(web, second))
        tab.isHostedInMiniplayer = true
        second.selectTab(id: a.id)
        let free = await waitUntil { web.superview == nil }
        XCTAssertTrue(free)
        let stolen = await waitUntil(timeout: 0.3) { web.superview != nil }
        XCTAssertFalse(stolen, "the miniplayer has the page's video: it isn't taken")
        tab.isHostedInMiniplayer = false
        let back = await waitUntil { self.isInCard(web, first) }
        XCTAssertTrue(back, "it comes back when the miniplayer lets go")
    }

    func sharedPage_aVideoAnotherWindowShowsStaysThere() async throws {
        AutoPictureInPicture.recordsInsteadOfPresenting = true
        AereSettings.shared.setAutoPictureInPicture(true)
        defer {
            AereSettings.shared.setAutoPictureInPicture(false)
            AutoPictureInPicture.recordsInsteadOfPresenting = false
        }
        let first = try browser
        let a = try await openTabAndWait(fixtureURL("/page-a"))
        let video = try await openTabAndWait(fixtureURL("/media/video"))
        try await startMediaPlayback(of: video, button: "#play-video")
        let canPop = await waitUntil(timeout: 8) { video.state.media?.canAutoPictureInPicture == true }
        XCTAssertTrue(canPop)
        let web = try webView(of: video)
        let second = try XCTUnwrap(app.openBrowserWindow())
        XCTAssertTrue(isInCard(web, second))
        first.selectTab(id: a.id)
        let left = await waitUntil(timeout: 0.3) { !self.isInCard(web, second) }
        XCTAssertFalse(left, "the second window keeps showing the video")
        XCTAssertFalse(first.autoPictureInPicture.events.contains { $0.itemID == video.id && $0.kind == .enter })
    }

    // MARK: - From WindowRestoreSmokeE2ETests
    // M9 / F9.3: multi-window restore. Every open browser window comes back after a relaunch with its Space, frame,
    // selected tab, Split View and sidebar state; incognito windows never do. Closing windows follows Safari: a
    // window closed while others stay open is gone, the last window closed comes back. Saved frames are clamped to
    // the screens that exist.

    func storedWindows() async throws -> [WindowRecord] {
        try await XCTUnwrap(app.store).storedWindows()
    }

    func assertFrame(_ actual: NSRect?, _ expected: NSRect, _ message: String, file: StaticString = #filePath,
                             line: UInt = #line) {
        guard let actual else { return XCTFail("No window: \(message)", file: file, line: line) }
        XCTAssertEqual(actual.minX, expected.minX, accuracy: 1, message, file: file, line: line)
        XCTAssertEqual(actual.minY, expected.minY, accuracy: 1, message, file: file, line: line)
        XCTAssertEqual(actual.width, expected.width, accuracy: 1, message, file: file, line: line)
        XCTAssertEqual(actual.height, expected.height, accuracy: 1, message, file: file, line: line)
    }

    func windowRestoreSmoke_everyOpenWindowComesBackWithSpaceFrameSelectionSplitAndSidebar() async throws {
        let storageID = UUID()
        _ = relaunchSession(storageID: storageID, arguments: ["-AppleInterfaceStyle", "Light"])
        let first = try browser
        let workspace = try workspace
        let home = first.currentSpace
        let a1 = try await openTabAndWait(fixtureURL("/page-a?title=One"))
        let a2 = try await openTabAndWait(fixtureURL("/page-a?title=Two"))
        _ = try workspace.addToSplit(a2.id, joining: a1.id, in: home)
        first.selectTab(id: a1.id)
        XCTAssertNotNil(first.currentSplitGroup)
        let firstFrame = try XCTUnwrap(first.window?.frame)

        // A second window on another Space, moved and resized, sidebar collapsed.
        let work = try workspace.createSpace(name: "Work", theme: .green)
        let second = try XCTUnwrap(app.openBrowserWindow())
        second.switchToSpace(work.id)
        let b1 = second.openTab(url: fixtureURL("/page-b"))
        _ = await waitForLoad(of: b1)
        second.toggleSidebar()
        XCTAssertTrue(second.isSidebarCollapsed)
        let secondFrame = NSRect(x: 260, y: 140, width: 900, height: 620)
        second.window?.setFrame(secondFrame, display: false)

        // An incognito window is never saved.
        let incognito = app.openIncognitoWindow()
        _ = incognito.openTab(url: fixtureURL("/page-c"))
        XCTAssertEqual(app.browserControllers.count, 3)

        // Quit and relaunch.
        _ = relaunchSession(storageID: storageID, arguments: ["-AppleInterfaceStyle", "Light"])
        let saved = try await storedWindows()
        XCTAssertEqual(saved.count, 2, "Two persistent windows saved; the incognito one isn't")
        let controllers = app.browserControllers
        XCTAssertEqual(controllers.count, 2)
        XCTAssertFalse(controllers.contains { $0.isIncognito })
        let restoredHome = try XCTUnwrap(controllers.first { $0.currentSpaceID == home.id })
        let restoredWork = try XCTUnwrap(controllers.first { $0.currentSpaceID == work.id })
        XCTAssertTrue(app.browserControllers.first === restoredHome, "The front window comes back in front")
        assertFrame(restoredHome.window?.frame, firstFrame, "Home window frame")
        assertFrame(restoredWork.window?.frame, secondFrame, "Work window frame")
        XCTAssertEqual(restoredHome.selectedItemID, a1.id)
        XCTAssertEqual(restoredHome.currentSplitGroup?.itemIDs.sorted { $0.uuidString < $1.uuidString },
                       [a1.id, a2.id].sorted { $0.uuidString < $1.uuidString }, "The Space's Split View comes back")
        XCTAssertTrue(restoredHome.displayedItemIDs.contains(a2.id))
        XCTAssertEqual(restoredWork.selectedItemID, b1.id)
        XCTAssertTrue(restoredWork.isSidebarCollapsed)
        XCTAssertFalse(restoredHome.isSidebarCollapsed)
        let loaded = await waitForLoad(of: try XCTUnwrap(restoredWork.selectedTab))
        XCTAssertTrue(loaded, "The selected tab of each window loads")
        XCTAssertTrue(restoredHome.window?.isVisible == true && restoredWork.window?.isVisible == true)
        XCTAssertFalse(NSApp.isActive)
        if let window = restoredWork.window { saveSnapshot(window: window, "m9-window-restore-work") }
    }

    func windowRestoreSmoke_closingWindowsOneByOneFollowsSafari() async throws {
        let storageID = UUID()
        _ = relaunchSession(storageID: storageID, arguments: ["-AppleInterfaceStyle", "Light"])
        let first = try browser
        let workspace = try workspace
        let work = try workspace.createSpace(name: "Work", theme: .blue)
        let second = try XCTUnwrap(app.openBrowserWindow())
        second.switchToSpace(work.id)

        // Closing a window while another stays open drops it from the saved set.
        second.window?.close()
        var saved = try await storedWindows()
        XCTAssertEqual(saved.map(\.spaceID), [first.currentSpaceID])
        _ = relaunchSession(storageID: storageID, arguments: ["-AppleInterfaceStyle", "Light"])
        XCTAssertEqual(app.browserControllers.count, 1, "The window closed earlier doesn't come back")
        XCTAssertEqual(try browser.currentSpaceID, first.currentSpaceID)

        // Closing the last window keeps it: quitting now and relaunching reopens it.
        let only = try browser
        only.switchToSpace(work.id)
        let frame = NSRect(x: 180, y: 160, width: 980, height: 660)
        only.window?.setFrame(frame, display: false)
        only.window?.close()
        XCTAssertTrue(app.browserControllers.isEmpty)
        saved = try await storedWindows()
        XCTAssertEqual(saved.map(\.spaceID), [work.id])
        _ = relaunchSession(storageID: storageID, arguments: ["-AppleInterfaceStyle", "Light"])
        XCTAssertEqual(app.browserControllers.count, 1)
        XCTAssertEqual(try browser.currentSpaceID, work.id)
        assertFrame(try browser.window?.frame, frame, "The last window comes back where it was")
    }

    func windowRestoreSmoke_savedFramesAreClampedToTheScreensThatExist() async throws {
        // The clamping rules on their own (two screens side by side).
        let main = CGRect(x: 0, y: 0, width: 1440, height: 875)
        let side = CGRect(x: 1440, y: 0, width: 1920, height: 1055)
        let screens = [main, side]
        let normal = CGRect(x: 100, y: 100, width: 1000, height: 700)
        XCTAssertEqual(WindowRestore.clamped(normal, screens: screens), normal, "A window on screen stays put")
        let onSide = CGRect(x: 1600, y: 200, width: 1200, height: 800)
        XCTAssertEqual(WindowRestore.clamped(onSide, screens: screens), onSide, "The second screen is kept")
        let gone = WindowRestore.clamped(CGRect(x: 5000, y: 3000, width: 1000, height: 700), screens: screens)
        XCTAssertEqual(gone, CGRect(x: 220, y: 88, width: 1000, height: 700), "A vanished display: centred on main")
        let huge = WindowRestore.clamped(CGRect(x: -50, y: -40, width: 9000, height: 9000), screens: screens)
        XCTAssertEqual(huge, side, "Never bigger than the screen it is mostly on")
        let tiny = WindowRestore.clamped(CGRect(x: 10, y: 10, width: 3, height: 3), screens: screens)
        XCTAssertGreaterThanOrEqual(tiny.width, WindowRestore.minimumSize.width)
        XCTAssertGreaterThanOrEqual(tiny.height, WindowRestore.minimumSize.height)
        let hanging = WindowRestore.clamped(CGRect(x: 1300, y: -300, width: 1000, height: 700), screens: [main])
        XCTAssertTrue(main.contains(hanging), "Pulled fully onto the screen: \(hanging)")
        let nonsense = WindowRestore.clamped(CGRect(x: CGFloat.nan, y: .infinity, width: -1, height: 1e12), screens: screens)
        XCTAssertTrue(main.contains(nonsense), "Non-finite values fall back to a default window: \(nonsense)")

        // Hostile rows in a real store: a far-away frame and a Space that doesn't exist.
        let storageID = UUID()
        _ = relaunchSession(storageID: storageID, arguments: ["-AppleInterfaceStyle", "Light"])
        let space = try browser.currentSpaceID
        let store = try XCTUnwrap(app.store)
        store.saveWindows([
            WindowRecord(id: UUID(), spaceID: space, frame: CGRect(x: 90_000, y: -70_000, width: 50_000, height: 2),
                         selectedItemID: UUID(), isSidebarCollapsed: false, isFullScreen: false),
            WindowRecord(id: UUID(), spaceID: UUID(), frame: normal, selectedItemID: nil, isSidebarCollapsed: false,
                         isFullScreen: false),
        ])
        let stored = await store.storedWindows()
        XCTAssertEqual(stored.count, 1, "A window of a Space that doesn't exist isn't saved")
        // Relaunch without letting the session save its own (normal) window over the hostile set.
        app.discardBrowserWindowsForTesting()
        _ = relaunchSession(storageID: storageID, arguments: ["-AppleInterfaceStyle", "Light"])
        let window = try XCTUnwrap(try browser.window)
        let screensNow = WindowRestore.currentScreens
        XCTAssertTrue(screensNow.contains { $0.contains(window.frame) }, "Restored on a real screen: \(window.frame)")
        XCTAssertGreaterThanOrEqual(window.frame.height, WindowRestore.minimumSize.height)
    }

    // MARK: - From DragBetweenWindowsSmokeE2ETests
    // M15a / drag and drop between windows and into other apps. Real mouse events go to the source window (its row
    // keeps the drag, as AppKit does); the in-process tracking path routes a point over another browser window's
    // sidebar to that window, which shows its own drop indicator and takes the tab: the same live web view for the
    // same profile, a reopened page for another profile. What a drag carries to other apps (URL, title, item id) is
    // checked on a private pasteboard; no real NSDraggingSession is started under tests.

    /// A point inside `view` (window coordinates): `fx`/`fy` are fractions of its width/height from its top-left.
    func point(in view: NSView, fx: CGFloat = 0.5, fy: CGFloat = 0.5) -> NSPoint {
        let local = NSPoint(x: view.bounds.width * fx,
                            y: view.isFlipped ? view.bounds.height * fy : view.bounds.height * (1 - fy))
        return view.convert(local, to: nil)
    }

    /// `point` in `other`'s window, expressed in `window`'s coordinates (where the drag's events go).
    func translate(_ point: NSPoint, from other: NSWindow, to window: NSWindow) -> NSPoint {
        window.convertPoint(fromScreen: other.convertPoint(toScreen: point))
    }

    func row(_ id: UUID, in window: NSWindow) throws -> NSView {
        try XCTUnwrap(driver.findView(identifier: "aere.tabRow.\(id.uuidString)", in: window), "No row for \(id)")
    }

    func indicator(in window: NSWindow) throws -> SidebarDropIndicatorView {
        try XCTUnwrap(driver.findView(identifier: "aere.sidebarDropIndicator", in: window) as? SidebarDropIndicatorView)
    }

    func dragBetweenWindowsSmoke_aTabDraggedToAnotherWindowsSidebarMovesThereLiveAndAcrossProfilesReopens() async throws {
        _ = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let app = AereAppController.shared
        let first = try browser
        let workspace = try workspace
        let home = first.currentSpace
        let a1 = try await openTabAndWait(fixtureURL("/split/pane-x"))
        let a2 = try await openTabAndWait(fixtureURL("/page-b"))
        try await setInputValue("#pane-input", "typed", in: a1)
        let tokenA1 = try await loadToken(of: a1)
        let webA1 = try webView(of: a1)
        first.selectTab(id: a1.id)

        // A second window on another Space of the same profile, side by side with the first.
        let work = try workspace.createSpace(name: "Work", theme: .green)
        let second = try XCTUnwrap(app.openBrowserWindow())
        second.switchToSpace(work.id)
        let b1 = second.openTab(url: fixtureURL("/page-c"))
        _ = await waitForLoad(of: b1)
        let windowA = try XCTUnwrap(first.window), windowB = try XCTUnwrap(second.window)
        windowA.setFrame(NSRect(x: 40, y: 120, width: 820, height: 620), display: true)
        windowB.setFrame(NSRect(x: 900, y: 120, width: 820, height: 620), display: true)
        windowA.layoutIfNeeded()
        windowB.layoutIfNeeded()

        // 1. Drag A1 out of the first window over B1's row in the second: the second window shows the indicator.
        let overB1 = translate(point(in: try row(b1.id, in: windowB), fy: 0.2), from: windowB, to: windowA)
        driver.pressAndDrag(from: point(in: try row(a1.id, in: windowA)), through: [overB1], in: windowA)
        XCTAssertEqual(try indicator(in: windowB).accessibilityValue() as? String, "before:\(b1.id.uuidString)")
        XCTAssertFalse(try indicator(in: windowB).isHidden)
        XCTAssertTrue(try indicator(in: windowA).isHidden, "The source window shows nothing over another window")
        saveSnapshot(of: try XCTUnwrap(driver.findView(identifier: "aere.sidebar", in: windowB)), "m15a-drag-between-windows")
        driver.release(at: overB1, in: windowA)

        // It moved to Work, above B1, and the second window shows it: the same web view, not reloaded.
        XCTAssertEqual(try item(a1.id).spaceID, work.id)
        XCTAssertEqual(workspace.todayItems(in: work).map(\.id), [a1.id, b1.id])
        XCTAssertEqual(second.selectedTabID, a1.id, "The window it was dropped on selects it")
        XCTAssertNotEqual(first.selectedTabID, a1.id, "The first window lets go of it")
        XCTAssertEqual(first.selectedTabID, a2.id)
        XCTAssertNil(driver.findView(identifier: "aere.tabRow.\(a1.id.uuidString)", in: windowA))
        XCTAssertTrue(try indicator(in: windowB).isHidden)
        XCTAssertTrue(try webView(of: a1) === webA1)
        XCTAssertTrue(webA1.window === windowB, "The live page is in the second window now")
        let tokenAfter = try await loadToken(of: a1)
        XCTAssertEqual(tokenAfter, tokenA1)
        let typed = try await inputValue("#pane-input", in: a1)
        XCTAssertEqual(typed, "typed")
        XCTAssertEqual(fixtureServer.requestCount(matchingPath: "/split/pane-x"), 1)
        XCTAssertEqual(home.id, first.currentSpaceID, "Neither window switched Space")

        // 2. A drag that ends over neither sidebar nor a page changes nothing.
        let nowhere = translate(NSPoint(x: windowB.frame.width + 300, y: 300), from: windowB, to: windowA)
        driver.pressAndDrag(from: point(in: try row(a2.id, in: windowA)), through: [nowhere], in: windowA)
        driver.release(at: nowhere, in: windowA)
        XCTAssertEqual(try item(a2.id).spaceID, home.id)

        // 3. Another profile: the second window on a Space of profile "Second". The tab moves and reopens there
        //    (a live page can't change data store), at the same URL.
        let profile = try workspace.createProfile(name: "Second")
        let elsewhere = try workspace.createSpace(name: "Elsewhere", theme: .blue, profileID: profile.id)
        second.switchToSpace(elsewhere.id)
        windowB.layoutIfNeeded()
        let requestsB = fixtureServer.requestCount(matchingPath: "/page-b")
        let today = try XCTUnwrap(driver.findView(identifier: "aere.todaySection", in: windowB))
        let intoToday = translate(point(in: today, fy: 0.9), from: windowB, to: windowA)
        driver.pressAndDrag(from: point(in: try row(a2.id, in: windowA)), through: [intoToday], in: windowA)
        XCTAssertEqual(try indicator(in: windowB).accessibilityValue() as? String, "today:end")
        driver.release(at: intoToday, in: windowA)
        XCTAssertEqual(try item(a2.id).spaceID, elsewhere.id)
        XCTAssertEqual(try item(a2.id).profileID, profile.id)
        XCTAssertEqual(second.selectedTabID, a2.id)
        let moved = try XCTUnwrap(workspace.items[a2.id].flatMap { workspace.tab(for: $0) })
        XCTAssertEqual(moved.profile.id, profile.id)
        let reloaded = await fixtureServer.waitForRequest(matchingPath: "/page-b", minimumCount: requestsB + 1)
        XCTAssertTrue(reloaded, "Across profiles the page is loaded again in the other profile")
        XCTAssertEqual(moved.state.url?.path(), "/page-b")

        // 4. An incognito window never takes a tab of the persistent workspace.
        let incognito = app.openIncognitoWindow()
        let windowI = try XCTUnwrap(incognito.window)
        windowI.setFrame(windowB.frame, display: true)
        windowB.orderBack(nil)
        windowI.orderBack(nil)
        // (2026-12-13) Out of the way: moved to y 900 the screen clamped it back over the incognito window, and the drop
        // landed on its footer's Space icon (a valid drop: the tab moved to that Space).
        windowB.orderOut(nil)
        windowI.layoutIfNeeded()
        let incognitoToday = try XCTUnwrap(driver.findView(identifier: "aere.todaySection", in: windowI))
        let overIncognito = translate(point(in: incognitoToday, fy: 0.9), from: windowI, to: windowA)
        let a3 = try await openTabAndWait(fixtureURL("/page-a?title=Three"))
        driver.pressAndDrag(from: point(in: try row(a3.id, in: windowA)), through: [overIncognito], in: windowA)
        XCTAssertTrue(try indicator(in: windowI).isHidden)
        driver.release(at: overIncognito, in: windowA)
        XCTAssertEqual(try item(a3.id).spaceID, home.id)
        XCTAssertTrue(incognito.workspace.items[a3.id] == nil)
        XCTAssertFalse(NSApp.isActive)
    }

    /// What a sidebar drag carries out of the app: the item id (for Aere), the page's URL as `public.url` and text,
    /// and its title as `public.url-name`. Credentials never leave; a tab with no page carries only the id.
    func dragBetweenWindowsSmoke_aDraggedTabCarriesItsURLAndTitleForOtherApps() async throws {
        _ = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        let tab = try await openTabAndWait(fixtureURL("/page-a?title=Linkable"))
        let payload = try XCTUnwrap(browser.rootView.sidebar.dragPayload?(tab.id))
        XCTAssertEqual(payload.url, tab.state.url)
        XCTAssertEqual(payload.title, "Linkable")

        let pasteboard = NSPasteboard(name: NSPasteboard.Name("\(AereBuildIdentity.current.testNamePrefix).test-dnd.\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        pasteboard.clearContents()
        XCTAssertTrue(pasteboard.writeObjects([SidebarDragPayload.pasteboardItem(itemID: tab.id, url: payload.url,
                                                                               title: payload.title)]))
        XCTAssertEqual(pasteboard.string(forType: .aereSidebarItem), tab.id.uuidString)
        XCTAssertEqual(pasteboard.string(forType: .URL), payload.url.absoluteString)
        XCTAssertEqual(pasteboard.string(forType: .string), payload.url.absoluteString)
        XCTAssertEqual(pasteboard.string(forType: .urlName), "Linkable")
        let urls = pasteboard.readObjects(forClasses: [NSURL.self]) as? [URL]
        XCTAssertEqual(urls, [payload.url], "Other apps read it as a URL")

        // Credentials are dropped (like Copy URL); an untitled page is named by its URL.
        let secret = try XCTUnwrap(URL(string: "https://user:secret@example.test/path?q=1"))
        pasteboard.clearContents()
        pasteboard.writeObjects([SidebarDragPayload.pasteboardItem(itemID: tab.id, url: secret, title: "  ")])
        XCTAssertEqual(pasteboard.string(forType: .URL), "https://example.test/path?q=1")
        XCTAssertEqual(pasteboard.string(forType: .urlName), "https://example.test/path?q=1")
        XCTAssertFalse((pasteboard.string(forType: .string) ?? "").contains("secret"))

        // A tab with no page (a new empty tab) carries only the id; folders carry nothing for other apps.
        pasteboard.clearContents()
        pasteboard.writeObjects([SidebarDragPayload.pasteboardItem(itemID: tab.id, url: nil, title: "")])
        XCTAssertEqual(pasteboard.types ?? [], [.aereSidebarItem])
        let folder = try workspace.newFolder(in: browser.currentSpace, name: "Box")
        XCTAssertNil(browser.rootView.sidebar.dragPayload?(folder.id))
        XCTAssertFalse(NSApp.isActive)
    }

    // MARK: - From AdversarialM15aE2ETests
    // (M15a QA) Trying to break Split View layouts, drops into the page card, drags between windows, the Space colour
    // picker's hex field / eyedropper / crossfade, and Little Arc's "Open in Space" for another profile.
    //
    // Layouts: rapid switching while panes load, show a JS dialog, crash, or sit under a Peek; grids of 2, 3 and 4
    // panes taken apart pane by pane; dividers dragged far past the edges in tiny windows; fractions that are NaN,
    // infinite, zero, negative or overflow when summed; hostile `split_groups` rows (unknown layouts, junk and huge
    // fraction text, duplicate panes); a v13 store with splits migrating to v14; a v14 store opened twice.
    // Page-card drops: folders, Easels, the shown tab itself, tabs closed mid-drag, exact card corners and NaN
    // points, cancelled drags, compact mode, the sidebar on the right, incognito. Between windows: a page with a JS
    // dialog, playing video (auto picture in picture on), a split pane, the last tab of a window, folders, a 4,000
    // character right-to-left title, incognito both ways (the drag payload of a private tab), another profile (the
    // reload banner, owner's default). Colour: hostile hex text, NaN / black / white / Display P3 eyedropper answers
    // and the 7 : 1 guard, fades interrupted by a Space switch or a closed window, no timer left. Little Arc: POST
    // results, about:blank, data:, blob:, a crashed page, a page mid-download, Little Arc from an incognito window.
    //
    // Fixture server only; real mouse events through `window.sendEvent`; drags tracked in-process (#77).

    func translate_AdversarialM15a(_ point: NSPoint, from other: NSWindow, to window: NSWindow) -> NSPoint {
        window.convertPoint(fromScreen: other.convertPoint(toScreen: point))
    }

    /// Same-profile moves of a page with a pending alert, a playing video (auto picture in picture on), a split
    /// pane, a 4,000-character right-to-left title and finally a window's last tab; folders; incognito both ways.
    func adversarialM15a_dragsBetweenWindowsWithDialogsVideoSplitsAndTheLastTab() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        registerM15aRoutes()
        AutoPictureInPicture.recordsInsteadOfPresenting = true
        AereSettings.shared.setAutoPictureInPicture(true)
        let first = try browser
        let workspace = try workspace
        let home = first.currentSpace
        let dialog = try await openTabAndWait(fixtureURL("/dialogs"))
        let video = try await openTabAndWait(fixtureURL("/media/video"))
        let s1 = try await openTabAndWait(fixtureURL("/split/pane-a"))
        let s2 = try await openTabAndWait(fixtureURL("/split/pane-b"))
        let long = try await openTabAndWait(fixtureURL("/m15a/long-title"))
        let folder = workspace.newFolder(in: home, name: "Shelf")
        let work = try workspace.createSpace(name: "Work", theme: .green)
        let second = try XCTUnwrap(app.openBrowserWindow())
        second.switchToSpace(work.id)
        let b1 = second.openTab(url: fixtureURL("/page-c"))
        _ = await waitForLoad(of: b1)
        let windowB = try XCTUnwrap(second.window)
        window.setFrame(NSRect(x: 40, y: 120, width: 820, height: 620), display: true)
        windowB.setFrame(NSRect(x: 900, y: 120, width: 820, height: 620), display: true)
        window.layoutIfNeeded()
        windowB.layoutIfNeeded()
        func dropOnB(_ id: UUID) throws {
            let today = try XCTUnwrap(driver.findView(identifier: "aere.todaySection", in: windowB))
            let target = translate_AdversarialM15a(point(in: today, fy: 0.95), from: windowB, to: window)
            let source = try XCTUnwrap(driver.findView(identifier: "aere.tabRow.\(id.uuidString)", in: window)
                ?? driver.findView(identifier: "aere.folderRow.Shelf", in: window))
            driver.pressAndDrag(from: point(in: source), through: [target], in: window)
            driver.release(at: target, in: window)
        }

        // A page showing an alert: the same page arrives with its alert still up, and it answers in B.
        first.selectTab(id: dialog.id)
        try await openAlert(in: dialog)
        let dialogWeb = try webView(of: dialog)
        try dropOnB(dialog.id)
        XCTAssertEqual(try item(dialog.id).spaceID, work.id)
        XCTAssertTrue(try webView(of: dialog) === dialogWeb)
        XCTAssertNotNil(dialog.state.pendingPrompt)
        XCTAssertNotNil(driver.findView(identifier: "aere.jsDialogSheet", in: windowB), "The alert moved with its page")
        XCTAssertNil(driver.findView(identifier: "aere.jsDialogSheet", in: window))
        XCTAssertTrue(driver.pressElement(identifier: "aere.jsDialogConfirmButton", in: windowB))
        let answered = await waitUntilAsync { (try? await self.text("#dialog-result", in: dialog)) == "alert-ok" }
        XCTAssertTrue(answered)

        // A playing video: it keeps playing in B and doesn't pop out on the way (it never left the screen).
        first.selectTab(id: video.id)
        try await startMediaPlayback(of: video, button: "#play-video")
        let canPop = await waitUntil(timeout: 8) { video.state.media?.canAutoPictureInPicture == true }
        XCTAssertTrue(canPop, "The video is a picture-in-picture candidate: \(String(describing: video.state.media))")
        try dropOnB(video.id)
        XCTAssertEqual(second.selectedTabID, video.id)
        let pops = (first.autoPictureInPicture.events + second.autoPictureInPicture.events)
            .filter { $0.itemID == video.id && $0.kind == .enter }.count
        XCTAssertEqual(pops, 0, "A video moved to another window, where it is shown, doesn't pop out")
        XCTAssertEqual(video.state.media?.isPlaying, true)

        // A split pane: the split in A dissolves, the other pane stays shown in A, the moved page is live in B.
        first.selectTab(id: s1.id)
        XCTAssertTrue(first.addToSplit(s2.id))
        let tokenS2 = try await loadToken(of: s2)
        try dropOnB(s2.id)
        XCTAssertNil(workspace.splitGroup(containing: s1.id))
        XCTAssertEqual(first.selectedTabID, s1.id)
        XCTAssertFalse(first.rootView.container.isShowingSplit)
        XCTAssertEqual(second.selectedTabID, s2.id)
        XCTAssertTrue(try webView(of: s2).window === windowB)
        let tokenS2After = try await loadToken(of: s2)
        XCTAssertEqual(tokenS2After, tokenS2)

        // A folder of another Space isn't taken by B.
        try dropOnB(folder.id)
        XCTAssertEqual(workspace.items[folder.id]?.spaceID, home.id)

        // A 4,000-character right-to-left title (kept to 300 characters by the tab, M7) moves too, and its drag
        // payload carries the tab's title unchanged.
        XCTAssertEqual(long.state.title.count, PageText.maxTitleLength)
        XCTAssertEqual(first.rootView.sidebar.dragPayload?(long.id)?.title, long.state.displayTitle)
        try dropOnB(long.id)
        XCTAssertEqual(try item(long.id).spaceID, work.id)

        // The last tab in A: A falls back to its start page; B shows it.
        for id in workspace.todayItems(in: home).map(\.id) where id != s1.id { first.closeTab(id: id) }
        XCTAssertEqual(workspace.todayItems(in: home).map(\.id), [s1.id])
        try dropOnB(s1.id)
        XCTAssertEqual(try item(s1.id).spaceID, work.id)
        XCTAssertNil(first.selectedTabID, "A has nothing left to show")
        XCTAssertNil(first.rootView.container.hostedTab)
        XCTAssertEqual(second.selectedTabID, s1.id)

        // Incognito: a private tab's drag carries no URL (the drag pasteboard is system-wide), and a normal window
        // never takes it.
        let incognito = app.openIncognitoWindow()
        let windowI = try XCTUnwrap(incognito.window)
        windowI.setFrame(NSRect(x: 40, y: 120, width: 820, height: 620), display: true)
        let secret = incognito.openTab(url: fixtureURL("/page-a?title=Private"))
        _ = await waitForLoad(of: secret)
        windowI.layoutIfNeeded()
        XCTAssertNil(incognito.rootView.sidebar.dragPayload?(secret.id), "No private URL on the drag pasteboard")
        let today = try XCTUnwrap(driver.findView(identifier: "aere.todaySection", in: windowB))
        let overB = translate_AdversarialM15a(point(in: today, fy: 0.95), from: windowB, to: windowI)
        driver.pressAndDrag(from: point(in: try row(secret.id, in: windowI)), through: [overB], in: windowI)
        XCTAssertTrue(try indicator(in: windowB).isHidden)
        driver.release(at: overB, in: windowI)
        XCTAssertNil(workspace.items[secret.id], "The private tab never reaches the normal workspace")
        XCTAssertNotNil(incognito.workspace.items[secret.id])
        XCTAssertFalse(NSApp.isActive)
    }

    /// (Owner's default) A sidebar tab dropped on a window showing another profile reloads there, and now says so with
    /// the same banner as Little Arc's cross-profile promotion; a same-profile move shows none.
    func adversarialM15a_aCrossProfileDragShowsTheReloadBanner() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let first = try browser
        let workspace = try workspace
        let homeProfile = try XCTUnwrap(workspace.profile(first.currentSpace.profileID))
        let moving = try await openTabAndWait(fixtureURL("/form"))
        let staying = try await openTabAndWait(fixtureURL("/page-a"))
        let profile = try workspace.createProfile(name: "Second")
        let elsewhere = try workspace.createSpace(name: "Elsewhere", theme: .blue, profileID: profile.id)
        let work = try workspace.createSpace(name: "Work", theme: .green)
        let second = try XCTUnwrap(app.openBrowserWindow())
        second.switchToSpace(elsewhere.id)
        let windowB = try XCTUnwrap(second.window)
        window.setFrame(NSRect(x: 40, y: 120, width: 820, height: 620), display: true)
        windowB.setFrame(NSRect(x: 900, y: 120, width: 820, height: 620), display: true)
        window.layoutIfNeeded()
        windowB.layoutIfNeeded()
        let requests = fixtureServer.requestCount(matchingPath: "/form")

        let today = try XCTUnwrap(driver.findView(identifier: "aere.todaySection", in: windowB))
        let target = translate_AdversarialM15a(point(in: today, fy: 0.9), from: windowB, to: window)
        driver.pressAndDrag(from: point(in: try row(moving.id, in: window)), through: [target], in: window)
        driver.release(at: target, in: window)
        XCTAssertEqual(try item(moving.id).profileID, profile.id)
        let moved = try XCTUnwrap(second.selectedTab)
        let reloaded = await waitForLoad(of: moved, title: "Fixture Form")
        XCTAssertTrue(reloaded)
        XCTAssertEqual(fixtureServer.requestCount(matchingPath: "/form"), requests + 1)
        XCTAssertEqual(moved.state.profileMoveNotice?.toProfile, "Second")
        XCTAssertEqual(moved.state.profileMoveNotice?.fromProfile, homeProfile.name)
        let shown = await waitUntil(timeout: 2) { self.driver.findView(identifier: "aere.profileReloadNotice", in: windowB) != nil }
        XCTAssertTrue(shown, "B says why the page loaded again")
        XCTAssertEqual(driver.findView(identifier: "aere.profileReloadNotice", in: windowB)?.accessibilityValue() as? String,
                       "Second")
        XCTAssertNil(driver.findView(identifier: "aere.profileReloadNotice", in: window))
        await saveComposedSnapshot(window: windowB, "m15a-qa-cross-profile-drag-banner")

        // Another page in that tab: the banner goes.
        moved.load(fixtureURL("/page-b"))
        _ = await waitForLoad(of: moved, title: "Page B")
        XCTAssertNil(moved.state.profileMoveNotice)
        let gone = await waitUntil(timeout: 2) { self.driver.findView(identifier: "aere.profileReloadNotice", in: windowB) == nil }
        XCTAssertTrue(gone)

        // Same profile (B on Work): the live page moves, no banner.
        second.switchToSpace(work.id)
        windowB.layoutIfNeeded()
        let token = try await loadToken(of: staying)
        let workToday = try XCTUnwrap(driver.findView(identifier: "aere.todaySection", in: windowB))
        let workTarget = translate_AdversarialM15a(point(in: workToday, fy: 0.9), from: windowB, to: window)
        driver.pressAndDrag(from: point(in: try row(staying.id, in: window)), through: [workTarget], in: window)
        driver.release(at: workTarget, in: window)
        XCTAssertEqual(try item(staying.id).spaceID, work.id)
        XCTAssertNil(staying.state.profileMoveNotice)
        let tokenAfter = try await loadToken(of: staying)
        XCTAssertEqual(tokenAfter, token)
        XCTAssertNil(driver.findView(identifier: "aere.profileReloadNotice", in: windowB))
        XCTAssertFalse(NSApp.isActive)
    }
}
