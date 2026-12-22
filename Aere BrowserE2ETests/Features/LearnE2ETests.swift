@testable import Aere_Browser
import AppKit
import XCTest

/// Learn Aere in real windows (docs/features/learn-aere.md): its tab, search and Show Me, the stamps, the five quick moves
/// done one after the other in the practice window, and that nothing of the practice stays. Bug class: a lesson that covers or
/// changes the person's own tabs, a card that goes on by itself or never goes on, a practice window that leaves something behind.
@MainActor
final class LearnE2ETests: AereE2ETestCase {
    private func press(_ identifier: String, in window: NSWindow, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(driver.pressElement(identifier: identifier, in: window), "Expected \(identifier)", file: file, line: line)
    }

    private var practice: BrowserWindowController? { app.browserControllers.first { $0.workspace.isPractice } }

    // MARK: The tab

    func testLearnAereIsATabThatSearchesAndComesBackToThePage() async throws {
        let tab = try await openTabAndWait(fixtureURL("/page-a"))
        let browser = try browser, window = try mainWindow(of: browser)
        let selected = browser.selectedItemID, items = browser.workspace.items.count

        XCTAssertTrue(browser.availableCommands.contains(.learnAere))
        browser.run(.learnAere)
        XCTAssertTrue(browser.isShowingLearn)
        XCTAssertEqual(window.title, "Learn Aere")
        let page = browser.learnPage
        XCTAssertNotNil(driver.findView(identifier: "aere.learn.page", in: window))
        XCTAssertNotNil(driver.findView(identifier: "aere.learnRow", in: window), "It has a row in the sidebar")
        XCTAssertEqual(browser.workspace.items.count, items, "…that is no item of the Space")
        XCTAssertEqual(page.shownMoves.count, 42)
        window.layoutIfNeeded()
        saveSnapshot(window: window, "learn-page-light")

        // Search, open the first with Return, Esc back out, one layer at a time.
        driver.typeText("screenshot", into: page.searchField)
        XCTAssertEqual(page.shownMoves.first, .capture)
        XCTAssertTrue(page.control(page.searchField, textView: NSTextView(), doCommandBy: #selector(NSResponder.insertNewline(_:))))
        XCTAssertEqual(page.detail?.move, .capture)
        window.layoutIfNeeded()
        saveSnapshot(window: window, "learn-move-light")
        XCTAssertTrue(page.escape())
        XCTAssertNil(page.detail)
        XCTAssertEqual(page.searchField.stringValue, "screenshot")
        XCTAssertTrue(page.escape())
        XCTAssertEqual(page.shownMoves.count, 42)
        XCTAssertFalse(page.escape(), "Nothing left for Esc")
        driver.typeText("qwxz", into: page.searchField)
        XCTAssertEqual(page.shownMoves, [])
        XCTAssertTrue(page.escape())

        // A click on the tab under it leaves the row; ⌘W closes Learn Aere and not the page.
        browser.selectTab(id: try XCTUnwrap(selected))
        XCTAssertFalse(browser.isShowingLearn)
        XCTAssertNotNil(driver.findView(identifier: "aere.learnRow", in: window))
        browser.selectTab(id: browser.learn.rowID)
        XCTAssertTrue(browser.isShowingLearn)
        XCTAssertTrue(browser.perform(.closeTab))
        XCTAssertFalse(browser.learn.isOpen)
        XCTAssertNil(driver.findView(identifier: "aere.learnRow", in: window))
        XCTAssertEqual(browser.selectedItemID, selected)
        XCTAssertTrue(browser.selectedTab === tab, "The page is back")

        // ⌫ on its row (Go to Sidebar) closes it too.
        browser.showLearn()
        let delete = try XCTUnwrap(browser.rowKeys(for: .item(browser.learn.rowID)).delete, "⌫ does something on its row")
        delete()
        XCTAssertFalse(browser.learn.isOpen)
    }

    func testShowMePointsAtTheRealThingAndAStampLands() async throws {
        try await openTabAndWait(fixtureURL("/page-a"))
        let browser = try browser, window = try mainWindow(of: browser)
        XCTAssertFalse(AereMoveLog.isUsed(.hide))
        browser.showLearn(.hide)
        press("aere.learn.detail.showMe", in: window)
        XCTAssertFalse(browser.isShowingLearn, "The page makes room")
        let layer = browser.cueCards
        XCTAssertEqual(layer.card?.title, "Just the page")
        window.layoutIfNeeded()
        saveSnapshot(window: window, "learn-show-me-light")
        // Clicks beside the card go through.
        XCTAssertNil(layer.hitTest(NSPoint(x: 4, y: 4)))
        XCTAssertNotNil(layer.hitTest(layer.convert(NSPoint(x: layer.paperFrame.midX, y: layer.paperFrame.midY), to: layer.superview)))

        press("aere.cueCard.go", in: window)
        let done = await waitUntil { browser.rootView.isSidebarCollapsed && !layer.isShowing }
        XCTAssertTrue(done, "Do It for Me does it and the card goes")
        XCTAssertTrue(AereMoveLog.isUsed(.hide))
        browser.toggleSidebar()

        // Esc puts a card away; Back returns to the move.
        browser.showMe(.split)
        XCTAssertTrue(browser.closeShowMe())
        let gone = await waitUntil { !layer.isShowing && browser.learn.shown == nil }
        XCTAssertTrue(gone)
        browser.showMe(.capture)
        press("aere.cueCard.other", in: window)
        XCTAssertTrue(browser.isShowingLearn)
        XCTAssertEqual(browser.learnPage.detail?.move, .capture)
    }

    func testEveryMoveCanBeShownInAnEmptyWindow() async throws {
        let browser = try browser, window = try mainWindow(of: browser)
        for move in AereMove.allCases {
            browser.showMe(move)
            window.layoutIfNeeded()
            let layer = browser.cueCards
            XCTAssertEqual(layer.card?.title, move.title)
            XCTAssertTrue(layer.bounds.contains(layer.paperFrame), "\(move): \(layer.paperFrame) in \(layer.bounds)")
        }
        browser.endShowMe()
        XCTAssertFalse(browser.cueCards.isShowing)
    }

    /// Its mark draws itself all the time it can be seen, and under Learn Aere it can't.
    func testTheStartPageRestsUnderLearnAere() async throws {
        let browser = try browser, window = try mainWindow(of: browser)
        func ticking(_ view: NSView) -> Int {
            (((view as? AereBrowserMarkView)?.hasDisplayLink ?? false) ? 1 : 0) + view.subviews.map(ticking).reduce(0, +)
        }
        let card = browser.rootView.container
        window.layoutIfNeeded()
        let drawn = await waitUntil { ticking(card) > 0 }
        XCTAssertTrue(drawn, "The start page's mark is alive")
        browser.showLearn()
        let rests = await waitUntil { ticking(card) == 0 }
        XCTAssertTrue(rests, "Nothing ticks under the page")
        browser.leaveLearn(closing: true)
        let back = await waitUntil { ticking(card) > 0 }
        XCTAssertTrue(back, "The start page is back")
    }

    /// The cards move under a pointer that stays where it is: the one it was on comes down.
    func testACardThatMovesAwayFromThePointerComesDown() async throws {
        let browser = try browser, window = try mainWindow(of: browser)
        browser.showLearn()
        window.layoutIfNeeded()
        let page = browser.learnPage
        let card = try XCTUnwrap(driver.findView(identifier: "aere.learn.card.hide", in: window) as? LearnMoveCard)
        let event = try XCTUnwrap(NSEvent.enterExitEvent(with: .mouseEntered, location: .zero, modifierFlags: [], timestamp: 0,
                                                         windowNumber: window.windowNumber, context: nil, eventNumber: 0, trackingNumber: 0, userData: nil))
        card.mouseEntered(with: event)
        XCTAssertTrue(card.isLifted)
        driver.typeText("sidebar", into: page.searchField)
        window.layoutIfNeeded()
        XCTAssertFalse(card.isHidden)
        XCTAssertFalse(card.isLifted)
    }

    func testAPrivateWindowTellsNothingAndOpensLearnElsewhere() async throws {
        let browser = try browser, incognito = app.openIncognitoWindow()
        defer { incognito.window?.close() }
        XCTAssertFalse(incognito.availableCommands.contains(.learnAere))
        incognito.toggleSidebar()
        XCTAssertFalse(AereMoveLog.isUsed(.hide), "What is done in a private window isn't noted")
        XCTAssertEqual(PrivateLockController.shared.lockAll(trigger: .command), 1)
        XCTAssertEqual(AereMoveLog.firstUses, [:], "…and a lock would say that one was open, and when")
        incognito.showLearn()
        XCTAssertFalse(incognito.isShowingLearn)
        XCTAssertTrue(browser.isShowingLearn)
    }

    func testClosingTheTabUnderLearnAereKeepsItInFront() async throws {
        try await openTabAndWait(fixtureURL("/page-a"))
        try await openTabAndWait(fixtureURL("/page-b"))
        let browser = try browser
        browser.showLearn()
        browser.closeTab(id: try XCTUnwrap(browser.selectedItemID))
        XCTAssertTrue(browser.isShowingLearn)
        browser.closeTab(id: browser.learn.rowID)
        let back = await waitUntil { browser.selectedTab?.state.title == "Page A" }
        XCTAssertTrue(back, "The tab selected meanwhile is under it")
    }

    // MARK: The five quick moves

    func testTheFiveQuickMovesAreDoneForRealAndLeaveNothingBehind() async throws {
        try await openTabAndWait(fixtureURL("/page-a"))
        let browser = try browser, home = try mainWindow(of: browser)
        let items = Set(browser.workspace.items.keys), selected = browser.selectedItemID
        enableAI(false)  // as on a new Mac: sorting is shown all the same

        let practice = try XCTUnwrap(app.startFiveMoves()), window = try XCTUnwrap(practice.window)
        XCTAssertTrue(app.startFiveMoves() === practice, "Asked again: the same window")
        let walk = try XCTUnwrap(practice.learn.walk), layer = practice.cueCards
        XCTAssertEqual(walk.steps, PracticeWalk.Step.all(canSort: true))
        func reached(_ step: PracticeWalk.Step, _ line: UInt = #line) async {
            let there = await waitUntil(timeout: 10) { walk.step == step && layer.isShowing && !layer.isCelebrating }
            XCTAssertTrue(there, "Expected \(step), at \(walk.step) (\(String(describing: layer.card?.title)))", line: line)
            window.layoutIfNeeded()
            saveSnapshot(window: window, "learn-walk-\(step)")
        }
        await reached(.go)
        // The wrong move goes nowhere, and the pages are the made-up ones.
        practice.noteMove(.hide)
        XCTAssertEqual(walk.step, .go)
        XCTAssertFalse(walk.isStepDone)
        let loaded = await waitUntil { practice.selectedTab?.state.title == "Kyoto in autumn" }
        XCTAssertTrue(loaded, "\(String(describing: practice.selectedTab?.state.title))")

        XCTAssertTrue(practice.perform(.newTab))
        let stamped = await waitUntil { walk.isStepDone }
        XCTAssertTrue(stamped)
        practice.commandBar.dismiss()
        await reached(.split)

        let flights = try XCTUnwrap(practice.workspace.items.values.first { PracticePage.page(at: $0.tab?.state.url ?? $0.url) == .flights })
        let glide = try XCTUnwrap(practice.splitGlide(of: flights.id), "The tab is shown gliding to the page")
        let drop = practice.rootView.container.splitDropTarget(atWindowPoint: practice.rootView.convert(glide.to, to: nil))
        XCTAssertEqual(drop?.edge, .right, "Let go where it glides to, it splits the page")
        let paper = layer.paperFrame
        XCTAssertTrue(practice.addToSplit(flights.id))
        layer.follow()
        XCTAssertTrue(layer.isCelebrating)
        XCTAssertEqual(layer.paperFrame, paper, "The card stays put for its stamp, not off to the next tab")
        await reached(.sort)
        XCTAssertEqual(layer.card?.text.contains("turn on On\u{2011}Device AI"), true)
        XCTAssertNil(practice.currentSplitGroup)
        practice.rootView.sidebar.tidyTabsButton.performClick(nil)
        let sorted = await waitUntil(timeout: 10) { practice.workspace.todayFolders(in: practice.currentSpace).count == 3 }
        XCTAssertTrue(sorted, "Three folders")
        await reached(.shot)
        XCTAssertTrue(practice.perform(.captureRegion))
        let picking = await waitUntil { practice.capture.overlay?.window != nil }
        XCTAssertTrue(picking)
        let hidden = await waitUntil { layer.isHidden }
        XCTAssertTrue(hidden, "The card keeps out of the picture")
        let card = practice.rootView.container
        let middle = card.convert(NSPoint(x: card.cardRect.midX, y: card.cardRect.midY), to: nil)
        for (type, offset) in [(NSEvent.EventType.leftMouseDown, 0.0), (.leftMouseUp, 0.03)] {
            let event = try XCTUnwrap(NSEvent.mouseEvent(with: type, location: middle, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime + offset,
                                                         windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1,
                                                         pressure: type == .leftMouseUp ? 0 : 1))
            window.sendEvent(event)
        }
        await reached(.hide)
        XCTAssertTrue(practice.perform(.toggleSidebar))
        await reached(.end)

        press("aere.cueCard.other", in: window)
        let over = await waitUntil { self.practice == nil }
        XCTAssertTrue(over, "The practice window folds itself away")
        XCTAssertEqual(PracticePage.profiles, [])
        XCTAssertTrue(browser.isShowingLearn, "See Them All")
        XCTAssertEqual(Set(browser.workspace.items.keys), items, "None of their own tabs were touched")
        XCTAssertEqual(browser.selectedItemID, selected)
        XCTAssertFalse(app.browserControllers.contains { $0.workspace.items.values.contains { PracticePage.page(at: $0.url) != nil } })
        for step in walk.steps { if let move = step.move { XCTAssertTrue(AereMoveLog.isUsed(move), "\(move) is stamped") } }
        home.layoutIfNeeded()
        saveSnapshot(window: home, "learn-page-after-walk")
    }

    /// A practice page brought back any way is written by the app again, never asked for (nor its icon); and the step shows the
    /// other tab when the one it means is on the page already.
    func testPracticePagesComeBackAndTheSplitStepNeedsNoCertainTab() async throws {
        let practice = try XCTUnwrap(app.startFiveMoves()), walk = try XCTUnwrap(practice.learn.walk)
        let favicons = try XCTUnwrap(practice.engine as? WebKitTabEngine).favicons
        let hits = favicons.networkHits, rejections = favicons.rejections
        func item(_ page: PracticePage) -> SidebarItem? {
            practice.workspace.items.values.first { PracticePage.page(at: $0.tab?.state.url ?? $0.url) == page }
        }
        let up = await waitUntil { practice.cueCards.isShowing && item(.flights) != nil }
        XCTAssertTrue(up)
        let flights = try XCTUnwrap(item(.flights)?.id)
        practice.selectTab(id: flights)
        let loaded = await waitUntil { practice.selectedTab?.state.title == PracticePage.flights.title }
        XCTAssertTrue(loaded)
        practice.closeTab(id: flights)
        practice.reopenClosedTab()
        await practice.waitForReopens()
        let back = await waitUntil { practice.selectedTab?.state.title == PracticePage.flights.title && practice.selectedTab?.state.isLoading == false }
        XCTAssertTrue(back, "\(String(describing: practice.selectedTab?.state.navigationFailure))")
        XCTAssertNil(practice.selectedTab?.state.navigationFailure)
        XCTAssertNotNil(favicons.image(for: PracticePage.flights.url, profile: try XCTUnwrap(practice.selectedTab as? WebKitTab).profile))
        XCTAssertEqual(favicons.networkHits, hits)
        XCTAssertEqual(favicons.rejections, rejections)

        XCTAssertTrue(practice.perform(.newTab))
        practice.commandBar.dismiss()
        let splitting = await waitUntil(timeout: 10) { walk.step == .split && practice.cueCards.isShowing && !practice.cueCards.isCelebrating }
        XCTAssertTrue(splitting)
        practice.selectTab(id: try XCTUnwrap(item(.flights)?.id))
        let other = await waitUntil { practice.tabToDrag != nil && practice.splitGlide(of: practice.tabToDrag) != nil }
        XCTAssertTrue(other)
        XCTAssertTrue(practice.addToSplit(try XCTUnwrap(practice.tabToDrag)))
        let gone = await waitUntil(timeout: 10) { walk.step != .split }
        XCTAssertTrue(gone, "Any two tabs will do")
        practice.window?.close()
    }

    func testClosingThePracticeEndsItAndSaysWhereToFindItLater() async throws {
        let browser = try browser, home = try mainWindow(of: browser)
        let first = try XCTUnwrap(app.startFiveMoves())
        let up = await waitUntil { first.cueCards.isShowing }
        XCTAssertTrue(up)
        press("aere.cueCard.close", in: try XCTUnwrap(first.window))
        let closed = await waitUntil { self.practice == nil }
        XCTAssertTrue(closed)
        XCTAssertNotNil(driver.findView(identifier: "aere.learnReminder", in: home))
        press("aere.learnReminder.open", in: home)
        XCTAssertTrue(browser.isShowingLearn)

        // Its own close button.
        let second = try XCTUnwrap(app.startFiveMoves())
        second.window?.performClose(nil)
        let ended = await waitUntil { self.practice == nil }
        XCTAssertTrue(ended)
        XCTAssertEqual(PracticePage.profiles, [])
        XCTAssertNil(second.learn.walk)
        XCTAssertNil(driver.findView(identifier: "aere.learnReminder", in: home), "They are looking at it already")
    }
}
