@testable import Aere_Browser
import AppKit
import XCTest

/// Tips from Cue in real windows (docs/features/tips.md): each comes at its moment, does what its button says, and stays away
/// when it should. Bug class: a card over something the person is doing, one that comes back after a no, one that tells of a
/// private window, a tip whose button does nothing.
@MainActor
final class TipsE2ETests: AereE2ETestCase {
    override func setUpWithError() throws {
        try super.setUpWithError()
        // The pictures are "-light" at night too.
        relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        AereTips.isOnInTests = true
        AereTips.pause = 0.1
        AereTips.stay = 30
    }

    override func tearDownWithError() throws {
        AereTips.isOnInTests = false
        AereTips.pause = 1
        AereTips.stay = 12
        try super.tearDownWithError()
    }

    private func press(_ identifier: String, in window: NSWindow, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(driver.pressElement(identifier: identifier, in: window), "Expected \(identifier)", file: file, line: line)
    }

    private func waitForCard(_ title: String, in browser: BrowserWindowController, file: StaticString = #filePath, line: UInt = #line) async {
        let came = await waitUntil { browser.cueCards.card?.title == title }
        XCTAssertTrue(came, "Expected “\(title)”, not \(browser.cueCards.card?.title ?? "nothing"); busy: \(browser.isBusyForTips)", file: file, line: line)
    }

    /// Long enough for a card that shouldn't come to have come.
    private func assertNoCard(_ why: String, in browser: BrowserWindowController, file: StaticString = #filePath, line: UInt = #line) async {
        let came = await waitUntil(timeout: 0.7) { browser.cueCards.isShowing }
        XCTAssertFalse(came, "\(why): \(browser.cueCards.card?.title ?? "")", file: file, line: line)
    }

    /// Every word is there, none ends in "…".
    private func assertWordsFit(in view: NSView, file: StaticString = #filePath, line: UInt = #line) {
        view.layoutSubtreeIfNeeded()
        let labels = view.subviews.compactMap { $0 as? NSTextField }
        XCTAssertFalse(labels.isEmpty, file: file, line: line)
        for label in labels {
            XCTAssertGreaterThanOrEqual(label.frame.width, label.fittingSize.width, "“\(label.stringValue)” is cut short", file: file, line: line)
            XCTAssertTrue(view.bounds.contains(label.frame), "“\(label.stringValue)” is on the paper", file: file, line: line)
        }
    }

    /// Two tabs, back and forth.
    @discardableResult
    private func goBackAndForth(_ browser: BrowserWindowController) async throws -> (UUID, UUID) {
        try await openTabAndWait(fixtureURL("/page-a"))
        let first = try XCTUnwrap(browser.selectedItemID)
        try await openTabAndWait(fixtureURL("/page-b"))
        let second = try XCTUnwrap(browser.selectedItemID)
        for id in [first, second, first, second] { browser.selectTab(id: id) }
        return (first, second)
    }

    // MARK: Cards

    func testBackAndForthOffersBothSideBySide() async throws {
        let browser = try browser, window = try mainWindow(of: browser)
        let (first, second) = try await goBackAndForth(browser)
        await waitForCard("Side by side", in: browser)
        window.layoutIfNeeded()
        saveSnapshot(window: window, "tip-split-light")
        XCTAssertFalse(window.firstResponder is CueCardView, "It never takes the keyboard")

        press("aere.cueCard.go", in: window)
        let isSplit = await waitUntil { browser.currentSplitGroup != nil }
        XCTAssertTrue(isSplit)
        XCTAssertEqual(Set(browser.displayedItemIDs), [first, second])
        let said = await waitUntil { browser.cueCards.card?.text.hasPrefix("Next time, drag a tab") == true }
        XCTAssertTrue(said, "The one thing worth remembering")
        let gone = await waitUntil { !browser.cueCards.isShowing }
        XCTAssertTrue(gone)

        browser.unsplitCurrent()
        for id in [first, second, first, second] { browser.selectTab(id: id) }
        await assertNoCard("They know it now", in: browser)
    }

    func testNotNowIsRememberedAndEscIsANo() async throws {
        let browser = try browser, window = try mainWindow(of: browser)
        let (first, second) = try await goBackAndForth(browser)
        await waitForCard("Side by side", in: browser)
        driver.pressKey("\u{1b}", keyCode: 53, in: window)
        let gone = await waitUntil { !browser.cueCards.isShowing }
        XCTAssertTrue(gone)
        XCTAssertFalse(browser.closeTip())
        XCTAssertEqual(AereTips.book.cards["split"]?.refused, 1)
        for id in [first, second, first, second] { browser.selectTab(id: id) }
        await assertNoCard("Not Now is two weeks", in: browser)

        AereTips.showAllAgain()
        for id in [first, second, first, second] { browser.selectTab(id: id) }
        await waitForCard("Side by side", in: browser)
        press("aere.cueCard.other", in: window)
        XCTAssertEqual(AereTips.book.cards["split"]?.refused, 1)
    }

    /// Going on is no answer: the card leaves and may come once more.
    func testGoingOnPutsTheCardAway() async throws {
        let browser = try browser, window = try XCTUnwrap(mainWindow(of: browser) as? BrowserWindow)
        try await goBackAndForth(browser)
        await waitForCard("Side by side", in: browser)
        let click = try XCTUnwrap(NSEvent.mouseEvent(with: .rightMouseDown, location: NSPoint(x: window.frame.width - 60, y: 40), modifierFlags: [], timestamp: 0,
                                                     windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        window.inputObserver?(click)
        let gone = await waitUntil { !browser.cueCards.isShowing }
        XCTAssertTrue(gone)
        XCTAssertNil(AereTips.book.cards["split"].flatMap { $0.refused > 0 ? $0 : nil })
        XCTAssertTrue(AereTips.allows(.split))
    }

    /// What a card is about may go while it shows: its button must never do that to something else.
    func testACardGoesWithWhatItIsAbout() async throws {
        let browser = try browser
        let (first, second) = try await goBackAndForth(browser)
        await waitForCard("Side by side", in: browser)
        browser.openTab(url: fixtureURL("/page-c"))
        XCTAssertFalse([first, second].contains(browser.selectedItemID))
        browser.cueCards.onGo?()
        let gone = await waitUntil { !browser.cueCards.isShowing }
        XCTAssertTrue(gone)
        XCTAssertNil(browser.currentSplitGroup)
        XCTAssertEqual(AereTips.book.cards["split"]?.refused, 0, "No answer")
    }

    /// A Show Me whose move was started and left still waits for it: the next tip is not its card.
    func testEscIsANoAfterAnUnfinishedShowMe() async throws {
        let browser = try browser, window = try mainWindow(of: browser)
        try await openTabAndWait(fixtureURL("/page-a"))
        browser.showMe(.capture, isAnswer: true)
        press("aere.cueCard.go", in: window)
        let picks = await waitUntil { browser.capture.overlay != nil }
        XCTAssertTrue(picks)
        _ = browser.cancelCapture()
        try await goBackAndForth(browser)
        await waitForCard("Side by side", in: browser)
        driver.pressKey("\u{1b}", keyCode: 53, in: window)
        let gone = await waitUntil { !browser.cueCards.isShowing }
        XCTAssertTrue(gone)
        XCTAssertEqual(AereTips.book.cards["split"]?.refused, 1)
    }

    func testLearnAereTakesTheCardAway() async throws {
        let browser = try browser
        try await goBackAndForth(browser)
        await waitForCard("Side by side", in: browser)
        browser.showLearn()
        XCTAssertFalse(browser.cueCards.isShowing)
        browser.leaveLearn(closing: true)
    }

    /// The card would be in the picture: it comes when the Mac's screenshot is over.
    func testAMacScreenshotOffersAeresOwn() async throws {
        let browser = try browser, window = try mainWindow(of: browser), mac = MacScreenshots()
        try await openTabAndWait(fixtureURL("/page-a"))
        mac.changed(isRunning: true, front: nil)
        mac.changed(isRunning: false, front: browser)
        await assertNoCard("Another app was in front", in: browser)
        mac.changed(isRunning: true, front: browser)
        await assertNoCard("It is still being taken", in: browser)
        mac.changed(isRunning: false, front: nil)
        await waitForCard("Pictures, the easy way", in: browser)
        press("aere.cueCard.go", in: window)
        let picks = await waitUntil { browser.capture.overlay != nil }
        XCTAssertTrue(picks)
        // "Got it" waits until the picture's own card is gone: behind it nobody would see it.
        let root = browser.rootView, page = root.container.convert(root.container.bounds, to: root)
        driver.dragPath(from: root.convert(NSPoint(x: page.midX - 80, y: page.midY - 60), to: nil),
                        to: root.convert(NSPoint(x: page.midX + 80, y: page.midY + 60), to: nil), steps: 6, in: window)
        let taken = await waitUntil { browser.capture.cardLayer != nil }
        XCTAssertTrue(taken)
        await assertNoCard("The picture's card is up", in: browser)
        XCTAssertTrue(browser.dismissCaptureCard())
        await waitForCard("Got it", in: browser)
    }

    func testATipWaitsForWhatIsOpenAndForItsSwitch() async throws {
        let browser = try browser
        let (first, second) = try await goBackAndForth(browser)
        browser.showCommandBar(.newTab)
        await assertNoCard("The Command Bar is open", in: browser)
        browser.commandBar.dismiss()
        await waitForCard("Side by side", in: browser)
        AereSettings.shared.setTipsMode(.keyTags)
        XCTAssertFalse(browser.cueCards.isShowing, "Off means now")
        AereTips.showAllAgain()
        for id in [first, second, first, second] { browser.selectTab(id: id) }
        await assertNoCard("Key tags only", in: browser)
        AereSettings.shared.setTipsMode(.on)
    }

    func testAPrivateWindowHasNoTips() async throws {
        let incognito = app.openIncognitoWindow()
        let ids = [incognito.openTab(url: fixtureURL("/page-a")), incognito.openTab(url: fixtureURL("/page-b"))].compactMap { _ in incognito.selectedItemID }
        XCTAssertEqual(ids.count, 2)
        let tabs = incognito.workspace.items.values.filter { $0.kind == .tab }.map(\.id)
        for id in tabs + tabs + tabs { incognito.selectTab(id: id) }
        for _ in 0..<3 { incognito.zoom(1) }
        await assertNoCard("Private", in: incognito)
        XCTAssertEqual(AereTips.book, TipBook(), "Nothing is kept of it")
        incognito.window?.close()
    }

    func testALinkOpenedAndLeftTwiceOffersAQuickLook() async throws {
        let tab = try await openTabAndWait(fixtureURL("/page-a"))
        let browser = try browser, window = try mainWindow(of: browser)
        for page in ["/page-b", "/page-c"] {
            tab.load(fixtureURL(page))
            let there = await waitUntil { tab.state.url?.path() == page && !tab.state.isLoading }
            XCTAssertTrue(there)
            tab.goBack()
            let back = await waitUntil { tab.state.url?.path() == "/page-a" && !tab.state.isLoading }
            XCTAssertTrue(back)
        }
        await waitForCard("Just having a look?", in: browser)
        press("aere.cueCard.go", in: window)
        let peeks = await waitUntil { browser.peek != nil }
        XCTAssertTrue(peeks, "Show Me opens that link over the page")
        XCTAssertEqual(browser.peek?.tab.state.url?.path() ?? "/page-c", "/page-c")
        browser.dismissOverlay()
    }

    /// The Reader button only has ink while the pointer is on the address: the ring goes round the address itself.
    func testLargerThreeTimesOffersReaderAndPointsAtTheAddress() async throws {
        let article = try await openTabAndWait(fixtureURL("/article"))
        let browser = try browser, window = try mainWindow(of: browser)
        let isReadable = await waitUntil { article.state.isReaderAvailable && browser.pageToolIsAvailable(.reader) }
        XCTAssertTrue(isReadable)
        for _ in 0..<3 { browser.zoom(1) }
        await waitForCard("Hard to read?", in: browser)
        XCTAssertEqual(browser.cueCards.shownTarget, browser.learnRect(browser.rootView.sidebar.addressPill))
        XCTAssertNotNil(browser.cueCards.shownTarget)
        press("aere.cueCard.go", in: window)
        let isOpen = await waitUntil { self.driver.findView(identifier: "aere.readerOverlay", in: window) != nil }
        XCTAssertTrue(isOpen)
        browser.dismissOverlay()
    }

    /// A row scrolled up under the address isn't there to point at.
    func testARowScrolledAwayIsNotPointedAt() async throws {
        let browser = try browser, window = try mainWindow(of: browser), sidebar = browser.rootView.sidebar
        try await openTabAndWait(fixtureURL("/page-a"))
        for _ in 0..<40 { browser.openTab(url: fixtureURL("/page-b"), inBackground: true) }
        window.layoutIfNeeded()
        let id = try XCTUnwrap(browser.tabToDrag), row = try XCTUnwrap(sidebar.row(for: id))
        let clip = sidebar.scrollView.contentView
        // (The list had gone down to the open tab: its rows are newest first.)
        clip.scroll(to: .zero)
        XCTAssertNotNil(browser.learnRect(row), "In sight")
        let place = row.convert(row.bounds, to: sidebar.scrollView.documentView)
        clip.scroll(to: NSPoint(x: 0, y: place.maxY + 20))
        sidebar.scrollView.reflectScrolledClipView(clip)
        XCTAssertGreaterThan(clip.bounds.minY, place.maxY, "The list is long enough to scroll it away")
        XCTAssertNil(browser.learnRect(row), "Under the address")
        XCTAssertNil(browser.splitGlide(of: id))
        clip.scroll(to: .zero)
        XCTAssertNotNil(browser.learnRect(row), "Back in sight")
    }

    func testASiteOfFourDaysOffersToPinIt() async throws {
        let browser = try browser, window = try mainWindow(of: browser)
        let store = try XCTUnwrap(browser.workspace.store), profileID = browser.currentSpace.profileID
        let host = try XCTUnwrap(fixtureURL("/page-a").host())
        _ = await store.importHistory(profileID: profileID, entries: (1...3).map {
            ImportedHistoryEntry(url: URL(string: "http://\(host)/day-\($0)")!, title: "Day \($0)", visitCount: 1, lastVisit: Date().addingTimeInterval(Double(-$0) * 86400))
        })
        try await openTabAndWait(fixtureURL("/page-a"))
        await waitForCard("Keep it close", in: browser)
        window.layoutIfNeeded()
        saveSnapshot(window: window, "tip-pin-light")
        let id = try XCTUnwrap(browser.selectedItemID)
        press("aere.cueCard.go", in: window)
        let isPinned = await waitUntil { browser.workspace.items[id]?.section == .pinned }
        XCTAssertTrue(isPinned)
    }

    func testAClosedTabThatIsLookedForComesBack() async throws {
        let browser = try browser, window = try mainWindow(of: browser)
        try await openTabAndWait(fixtureURL("/page-a"))
        try await openTabAndWait(fixtureURL("/page-b"))
        let closed = try XCTUnwrap(browser.selectedItemID), title = try XCTUnwrap(browser.workspace.items[closed]?.displayTitle)
        browser.closeTab(id: closed)
        browser.showCommandBar(.newTab)
        driver.typeText(title, into: browser.commandBar.input)
        browser.commandBar.dismiss()
        await waitForCard("Closed it by accident?", in: browser)
        press("aere.cueCard.go", in: window)
        let back = await waitUntil { browser.closedItems.isEmpty && browser.workspace.items[browser.selectedItemID ?? UUID()]?.displayTitle == title }
        XCTAssertTrue(back)
    }

    /// Bug class: the button brings back what was closed after the tab that is looked for.
    func testSomethingElseClosedSinceIsNotOffered() async throws {
        let browser = try browser
        try await openTabAndWait(fixtureURL("/page-a"))
        let other = try XCTUnwrap(browser.selectedItemID)
        try await openTabAndWait(fixtureURL("/page-b"))
        let closed = try XCTUnwrap(browser.selectedItemID), title = try XCTUnwrap(browser.workspace.items[closed]?.displayTitle)
        browser.closeTab(id: closed)
        browser.windowTabs.archive(other)
        browser.showCommandBar(.newTab)
        driver.typeText(title, into: browser.commandBar.input)
        browser.commandBar.dismiss()
        await assertNoCard("⇧⌘T would bring back the other one", in: browser)
    }

    // MARK: Keys and hovering

    func testTheThirdClickShowsTheKey() async throws {
        let browser = try browser, window = try XCTUnwrap(mainWindow(of: browser) as? BrowserWindow)
        try await openTabAndWait(fixtureURL("/page-a"))
        window.layoutIfNeeded()
        func click(_ view: NSView) throws {
            let place = view.convert(NSPoint(x: view.bounds.midX, y: view.bounds.midY), to: nil)
            window.inputObserver?(try XCTUnwrap(NSEvent.mouseEvent(with: .leftMouseDown, location: place, modifierFlags: [], timestamp: 0,
                                                                   windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)))
        }
        let button = browser.rootView.sidebar.newTabButton
        try click(button)
        try click(button)
        XCTAssertNil(browser.tips.keyTag)
        try click(button)
        let shows = await waitUntil { browser.tips.keyTag?.key == .newTab }
        XCTAssertTrue(shows)
        window.layoutIfNeeded()
        saveSnapshot(window: window, "tip-key-tag-light")
        let tag = try XCTUnwrap(browser.tips.keyTag)
        assertWordsFit(in: tag)
        XCTAssertNil(tag.hitTest(NSPoint(x: tag.frame.midX, y: tag.frame.midY)))
        let gone = await waitUntil(timeout: 4) { browser.tips.keyTag == nil }
        XCTAssertTrue(gone)
        // The key itself, twice: it is known.
        window.keyObserver?(.newTab)
        window.keyObserver?(.newTab)
        for _ in 0..<3 { try click(button) }
        let again = await waitUntil(timeout: 0.6) { browser.tips.keyTag != nil }
        XCTAssertFalse(again)
        // The × of the tab in front closes it as ⌘W does; that of another tab doesn't.
        for _ in 0..<3 {
            try click(try XCTUnwrap(driver.findView(identifier: "aere.tabCloseButton.\(try XCTUnwrap(browser.selectedItemID))", in: window)))
        }
        let closes = await waitUntil { browser.tips.keyTag?.key == .closeTab }
        XCTAssertTrue(closes)
    }

    func testHoveringShowsTheWordsAndThenThePicture() async throws {
        let browser = try browser, window = try mainWindow(of: browser)
        try await openTabAndWait(fixtureURL("/page-a"))
        window.layoutIfNeeded()
        let toggle = browser.rootView.header.sidebarToggle
        XCTAssertNil(toggle.toolTip, "One or the other, never both")
        let area = try XCTUnwrap(browser.tips.hovers.first { $0.view === toggle })
        area.show()
        let bubble = try XCTUnwrap(area.bubble)
        XCTAssertEqual(bubble.tip.words, "Tucks the sidebar away")
        XCTAssertNil(bubble.stage)
        assertWordsFit(in: bubble)
        bubble.grow()
        window.layoutIfNeeded()
        XCTAssertEqual(bubble.stage?.move, .hide)
        XCTAssertTrue(browser.rootView.bounds.contains(bubble.frame))
        saveSnapshot(window: window, "tip-hover-light")
        browser.hideHoverTips()
        XCTAssertNil(area.bubble)
        XCTAssertNil(bubble.superview)
        for area in browser.tips.hovers where area.view?.isHiddenOrHasHiddenAncestor == false {
            area.show()
            XCTAssertFalse(area.bubble?.tip.words.isEmpty ?? true)
            assertWordsFit(in: try XCTUnwrap(area.bubble))
            area.leave()
        }
    }

    // MARK: How do I…

    func testTheCommandBarShowsHow() async throws {
        let browser = try browser, window = try mainWindow(of: browser)
        try await openTabAndWait(fixtureURL("/page-a"))
        browser.showCommandBar(.newTab)
        driver.typeText("how do i hide the sidebar", into: browser.commandBar.input)
        XCTAssertEqual(browser.commandBar.suggestions.first?.kind, .search)
        let row = try XCTUnwrap(browser.commandBar.suggestions.first { $0.action == .showMove(.hide) })
        browser.commandBar.dismiss()
        browser.commit(row, mode: .newTab)
        XCTAssertEqual(browser.cueCards.card?.title, "Just the page")
        XCTAssertEqual(browser.cueCards.card?.button, "Do It Now")
        XCTAssertEqual(browser.cueCards.card?.other, "Close")
        window.layoutIfNeeded()
        saveSnapshot(window: window, "tip-how-do-i-light")
        press("aere.cueCard.other", in: window)
        let gone = await waitUntil { !browser.cueCards.isShowing }
        XCTAssertTrue(gone)
        XCTAssertFalse(browser.isShowingLearn)
        browser.commit(row, mode: .newTab)
        press("aere.cueCard.go", in: window)
        let hidden = await waitUntil { browser.rootView.isSidebarCollapsed }
        XCTAssertTrue(hidden)
        browser.toggleSidebar()
    }

    func testCuesMenuHasTheSettingsChoices() throws {
        let menu = AereTips.menu()
        XCTAssertEqual(menu.item(withIdentifier: "aere.menu.tips.on")?.state, .on)
        AereSettings.shared.setTipsMode(.off)
        XCTAssertEqual(AereTips.menu().item(withIdentifier: "aere.menu.tips.off")?.state, .on)
        AereSettings.shared.setTipsMode(.on)
        XCTAssertNotNil(CueMascotView(frame: NSRect(x: 0, y: 0, width: 44, height: 44)).menu(for: NSEvent()))
    }
}
