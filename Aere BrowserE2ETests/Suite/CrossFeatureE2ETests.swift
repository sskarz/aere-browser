@testable import Aere_Browser
import AppKit
import Foundation
import WebKit
import XCTest

/// Cross-feature interactions: ATC, Little Arc, hibernation, Spaces, Boosts, blocking, Reader, Easels, mini-player, Split View,
/// Peek, zoom, inspector and relaunch.
@MainActor
final class CrossFeatureE2ETests: AereE2ETestCase {
    /// ATC-matched links skip Little Arc; hibernation spares the playing tab; the Command Bar switches Spaces and resurrects archived pages.
    ///
    /// Merged from: CrossFeatureContentE2ETests.testATCMatchedLinksSkipLittleArcAndUnmatchedOnesUseIt, CrossFeatureContentE2ETests.testHibernationSparesTheTabPlayingVideo, CrossFeatureContentE2ETests.testCommandBarSwitchesSpacesAndResurrectsArchivedPages.
    /// Guards lessons: #131.
    func testATCHibernationAndCommandBarAcrossSpaces() async throws {
        try await freshScenario("CrossFeatureContent.testATCMatchedLinksSkipLittleArcAndUnmatchedOnesUseIt", first: true) { try await self.crossFeatureContent_aTCMatchedLinksSkipLittleArcAndUnmatchedOnesUseIt() }
        try await freshScenario("CrossFeatureContent.testHibernationSparesTheTabPlayingVideo (#131)") { try await self.crossFeatureContent_hibernationSparesTheTabPlayingVideo() }
        try await freshScenario("CrossFeatureContent.testCommandBarSwitchesSpacesAndResurrectsArchivedPages") { try await self.crossFeatureContent_commandBarSwitchesSpacesAndResurrectsArchivedPages() }
    }

    /// A Boost runs on a blocked page while blocking holds; Reader keeps the Boost; Boost, ATC rule and Easel survive a relaunch.
    ///
    /// Merged from: CrossFeatureContentE2ETests.testBoostRunsOnABlockedPageAndBlockingHolds, CrossFeatureContentE2ETests.testReaderOnABoostedArticleKeepsTheBoost, CrossFeatureContentE2ETests.testBoostATCRuleAndEaselSurviveRelaunch.
    func testBoostsBlockingReaderAndRelaunch() async throws {
        try await freshScenario("CrossFeatureContent.testBoostRunsOnABlockedPageAndBlockingHolds", first: true) { try await self.crossFeatureContent_boostRunsOnABlockedPageAndBlockingHolds() }
        try await freshScenario("CrossFeatureContent.testReaderOnABoostedArticleKeepsTheBoost") { try await self.crossFeatureContent_readerOnABoostedArticleKeepsTheBoost() }
        try await freshScenario("CrossFeatureContent.testBoostATCRuleAndEaselSurviveRelaunch") { try await self.crossFeatureContent_boostATCRuleAndEaselSurviveRelaunch() }
    }

    /// Clip to Easel keeps the live tab and its input; the mini-player controls another Space's media.
    ///
    /// Merged from: CrossFeatureContentE2ETests.testClipToEaselKeepsTheLiveTabAndItsInput, CrossFeatureContentE2ETests.testMiniPlayerControlsAnotherSpacesMedia.
    func testClipToEaselAndMiniPlayer() async throws {
        try await freshScenario("CrossFeatureContent.testClipToEaselKeepsTheLiveTabAndItsInput", first: true) { try await self.crossFeatureContent_clipToEaselKeepsTheLiveTabAndItsInput() }
        try await freshScenario("CrossFeatureContent.testMiniPlayerControlsAnotherSpacesMedia") { try await self.crossFeatureContent_miniPlayerControlsAnotherSpacesMedia() }
    }

    /// Promotion then split keeps typed input; zoom in one pane leaves the other; a Peek above a split restores on Esc and Expand adds a tab.
    ///
    /// Merged from: CrossFeatureLayoutE2ETests.testLittleArcPromotionThenSplitKeepsTypedInput, CrossFeatureLayoutE2ETests.testZoomInOnePaneLeavesTheOtherAlone, CrossFeatureLayoutE2ETests.testPeekAboveSplitEscRestoresAndExpandAddsATab.
    func testLittleArcPromotionZoomAndPeekWithSplits() async throws {
        try await freshScenario("CrossFeatureLayout.testLittleArcPromotionThenSplitKeepsTypedInput", first: true) { try await self.crossFeatureLayout_littleArcPromotionThenSplitKeepsTypedInput() }
        try await freshScenario("CrossFeatureLayout.testZoomInOnePaneLeavesTheOtherAlone") { try await self.crossFeatureLayout_zoomInOnePaneLeavesTheOtherAlone() }
        try await freshScenario("CrossFeatureLayout.testPeekAboveSplitEscRestoresAndExpandAddsATab") { try await self.crossFeatureLayout_peekAboveSplitEscRestoresAndExpandAddsATab() }
    }

    /// A background split hibernates and restores both panes; collapsing the sidebar widens the split and keeps the mini-player; the inspector targets the focused boosted pane; Reduce Motion keeps chrome still.
    ///
    /// Merged from: CrossFeatureLayoutE2ETests.testBackgroundSplitHibernatesAndRestoresBothPanes, CrossFeatureLayoutE2ETests.testSidebarCollapseWidensSplitAndKeepsMiniPlayer, CrossFeatureLayoutE2ETests.testInspectorTargetsTheFocusedBoostedPane, CrossFeatureLayoutE2ETests.testReduceMotionKeepsChromeStillAcrossSpaceSwitchAndLoading.
    func testSplitHibernationCollapseInspectorAndReduceMotion() async throws {
        try await freshScenario("CrossFeatureLayout.testBackgroundSplitHibernatesAndRestoresBothPanes", first: true) { try await self.crossFeatureLayout_backgroundSplitHibernatesAndRestoresBothPanes() }
        try await freshScenario("CrossFeatureLayout.testSidebarCollapseWidensSplitAndKeepsMiniPlayer") { try await self.crossFeatureLayout_sidebarCollapseWidensSplitAndKeepsMiniPlayer() }
        try await freshScenario("CrossFeatureLayout.testInspectorTargetsTheFocusedBoostedPane") { try await self.crossFeatureLayout_inspectorTargetsTheFocusedBoostedPane() }
        try await freshScenario("CrossFeatureLayout.testReduceMotionKeepsChromeStillAcrossSpaceSwitchAndLoading") { try await self.crossFeatureLayout_reduceMotionKeepsChromeStillAcrossSpaceSwitchAndLoading() }
    }

    // MARK: - From CrossFeatureContentE2ETests
    // M7 Tier 3: page-content features crossed with each other and with Spaces, hibernation and relaunch
    // (TEST_INFRA T3-06, 08, 09, 10, 14, 15, 23, 24).

    var app: AereAppController { AereAppController.shared }

    func rows(in panel: NSPanel) -> [CommandBarSuggestion] {
        (0..<CommandBarSuggestion.maxRows).compactMap { index in
            (driver.findView(identifier: "aere.commandBarResult.\(index)", in: panel) as? CommandBarRowView)?.suggestion
        }
    }

    /// Moves the Command Bar selection down to `row` and presses Return.
    func choose(row: Int) throws {
        let bar = try browser.commandBar
        for _ in 0..<CommandBarSuggestion.maxRows where bar.selectedIndex < row {
            try commandBarCommand(#selector(NSResponder.moveDown(_:)))
        }
        XCTAssertEqual(bar.selectedIndex, row)
        try commandBarCommand(#selector(NSResponder.insertNewline(_:)))
    }

    /// T3-06: with Air Traffic Control rules, a matched link goes straight into its Space (no Little Arc) and an
    /// unmatched one still opens Little Arc on the fallback's profile, from which it can be promoted.
    func crossFeatureContent_aTCMatchedLinksSkipLittleArcAndUnmatchedOnesUseIt() async throws {
        let browser = try browser
        let workspace = try workspace
        let personal = browser.currentSpace
        let (workProfile, work) = try makeWorkSpace(in: browser)
        _ = try workspace.airTraffic.addRule(kind: .prefix, pattern: fixtureURL("/atc/work", secondary: true).absoluteString,
                                             targetSpaceID: work.id)

        driver.openExternalURL(fixtureURL("/atc/work", secondary: true))
        XCTAssertTrue(app.littleArcControllers.isEmpty, "A matched link skips Paper Plane")
        XCTAssertEqual(browser.currentSpaceID, work.id)
        let workTab = try XCTUnwrap(browser.selectedTab)
        XCTAssertEqual(workTab.profile, workProfile.tabProfile)
        let workLoaded = await waitForLoad(of: workTab, title: "ATC Work")
        XCTAssertTrue(workLoaded)

        driver.openExternalURL(fixtureURL("/atc/unmatched"))
        XCTAssertEqual(app.littleArcControllers.count, 1, "An unmatched link opens Paper Plane")
        let littleArc = try XCTUnwrap(app.littleArcControllers.first)
        XCTAssertEqual(browser.currentSpaceID, work.id, "…without moving the window")
        let littleLoaded = await waitForLoad(of: littleArc.tab, title: "ATC Default")
        XCTAssertTrue(littleLoaded)
        XCTAssertNil(workspace.items[littleArc.tab.id])
        XCTAssertEqual(littleArc.tab.profile, workProfile.tabProfile, "Paper Plane uses the window's current profile")
        XCTAssertNotEqual(littleArc.tab.profile.id, personal.profileID)
        let panel = try XCTUnwrap(littleArc.window)
        XCTAssertTrue(driver.pressElement(identifier: "aere.littleArcPromoteButton", in: panel))
        XCTAssertTrue(app.littleArcControllers.isEmpty)
        XCTAssertEqual(workspace.items[littleArc.tab.id]?.spaceID, work.id, "Promoted into the Space it was opened over")
        XCTAssertEqual(browser.selectedTabID, littleArc.tab.id)
    }

    /// T3-08: a hibernation sweep sends a silent background tab to sleep but keeps a background tab that is
    /// playing video live.
    func crossFeatureContent_hibernationSparesTheTabPlayingVideo() async throws {
        let browser = try browser
        let workspace = try workspace
        let video = try await openTabAndWait(fixtureURL("/media/video"))
        try await startMediaPlayback(of: video, button: "#play-video")
        let silent = try await openTabAndWait(fixtureURL("/page-b"))
        let current = try await openTabAndWait(fixtureURL("/page-c"))
        XCTAssertEqual(browser.selectedTabID, current.id)

        workspace.hibernationSweep(now: Date().addingTimeInterval(2 * workspace.hibernationThreshold))
        let slept = await waitUntil { !silent.isLoaded }
        XCTAssertTrue(slept, "The silent background tab hibernates")
        XCTAssertTrue(video.isLoaded, "The playing tab stays live")
        XCTAssertEqual(video.state.media?.isPlaying, true)
        let status = try await text("#media-status", in: video)
        XCTAssertEqual(status, "MEDIA-PLAYING")

        // Paused, it's an ordinary idle tab again.
        _ = try await js("document.querySelector('video').pause(); 0", in: video)
        let paused = await waitUntil { video.state.media?.isPlaying == false }
        XCTAssertTrue(paused)
        workspace.hibernationSweep(now: Date().addingTimeInterval(4 * workspace.hibernationThreshold))
        let videoSlept = await waitUntil { !video.isLoaded }
        XCTAssertTrue(videoSlept)
    }

    /// T3-09: ⌘T finds a tab in another Space ("Switch to Tab in Far") and switches Space to it; a page whose
    /// tab was auto-archived comes back from the history rows.
    func crossFeatureContent_commandBarSwitchesSpacesAndResurrectsArchivedPages() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["--archive-threshold-seconds=2"])
        let browser = try browser
        let workspace = try workspace
        let store = try XCTUnwrap(app.store)
        let home = browser.currentSpace
        let far = try workspace.createSpace(name: "Far", theme: .blue)
        browser.switchToSpace(far.id)
        let farTab = try await openTabAndWait(fixtureURL("/page-a?title=Quokka%20Far"))
        browser.switchToSpace(home.id)
        let stale = try await openTabAndWait(fixtureURL("/page-a?title=Wombat%20Archived"))
        _ = try await openTabAndWait(fixtureURL("/page-c"))
        let visited = await waitUntilAsync { await store.historyCount() >= 3 }
        XCTAssertTrue(visited)

        XCTAssertTrue(driver.sendKeyEquivalent(characters: "t", modifierFlags: .command, in: window))
        let panel = try XCTUnwrap(commandBarPanel())
        try typeInCommandBar("quokka far")
        let tabIndex = try XCTUnwrap(rows(in: panel).firstIndex { $0.kind == .tab }, "The other Space's tab is offered")
        let row = rows(in: panel)[tabIndex]
        XCTAssertEqual(row.title, "Quokka Far")
        XCTAssertEqual(row.subtitle, "Switch to Tab in Far")
        try choose(row: tabIndex)
        XCTAssertEqual(browser.currentSpaceID, far.id, "Choosing it switches Space")
        XCTAssertEqual(browser.selectedTabID, farTab.id)

        // The stale Today tab is archived; its page is still one ⌘T away.
        browser.switchToSpace(home.id)
        workspace.archiveSweep(now: Date().addingTimeInterval(10))
        let archived = await waitUntil { workspace.items[stale.id] == nil }
        XCTAssertTrue(archived, "The idle Today tab is archived")
        let inDrawer = await waitUntilAsync {
            await workspace.archivedTabs(for: home.profileID).contains { $0.title == "Wombat Archived" }
        }
        XCTAssertTrue(inDrawer, "It is in the archive drawer")
        XCTAssertTrue(driver.sendKeyEquivalent(characters: "t", modifierFlags: .command, in: window))
        let barAgain = try XCTUnwrap(commandBarPanel())
        try typeInCommandBar("wombat")
        let historyShown = await waitUntil { self.rows(in: barAgain).contains { $0.kind == .history } }
        XCTAssertTrue(historyShown)
        let historyIndex = try XCTUnwrap(rows(in: barAgain).firstIndex { $0.kind == .history })
        XCTAssertEqual(rows(in: barAgain)[historyIndex].title, "Wombat Archived")
        try choose(row: historyIndex)
        let reopened = try XCTUnwrap(browser.selectedTab)
        let loaded = await waitForLoad(of: reopened, title: "Wombat Archived")
        XCTAssertTrue(loaded, "The archived page opens again")
        XCTAssertEqual(browser.currentSpaceID, home.id)
    }

    /// T3-10: a Boost (CSS + JS) runs on a page whose ads and trackers are blocked, and the blocking holds.
    func crossFeatureContent_boostRunsOnABlockedPageAndBlockingHolds() async throws {
        try await waitForContentBlocker()
        let browser = try browser
        let workspace = try workspace
        let origin = try XCTUnwrap(Workspace.origin(of: fixtureURL("/")))
        workspace.boosts.save(origin: origin, profileID: browser.currentSpace.profileID,
                              css: "h1 { color: rgb(7, 8, 9); }",
                              js: "document.documentElement.dataset.boosted = 'yes';")
        let tab = browser.openTab(url: fixtureURL("/ad-tracker-page"))
        let (report, display) = try await adReport(tab)
        XCTAssertEqual(report, "first,custom", "Ads stay blocked")
        XCTAssertEqual(display, "none", "The cosmetic rule still hides the slot")
        let color = try await jsString("getComputedStyle(document.querySelector('h1')).color", in: tab)
        XCTAssertEqual(color, "rgb(7, 8, 9)", "The Touch-up's CSS applies")
        let boosted = await waitUntilAsync {
            ((try? await self.jsString("document.documentElement.dataset.boosted || ''", in: tab)) ?? nil) == "yes"
        }
        XCTAssertTrue(boosted, "The Touch-up's JS runs")
        for path in ["/ads/banner.js", "/trackers/pixel.gif", "/analytics/collect"] {
            XCTAssertEqual(fixtureServer.requestCount(matchingPath: path), 0, path)
        }
    }

    /// T3-14: Reader on a boosted article reads the boosted page (the Boost's added note shows) and closing it
    /// leaves the page and its Boost exactly as they were.
    func crossFeatureContent_readerOnABoostedArticleKeepsTheBoost() async throws {
        let browser = try browser
        let workspace = try workspace
        let window = try mainWindow(of: browser)
        let origin = try XCTUnwrap(Workspace.origin(of: fixtureURL("/")))
        workspace.boosts.save(origin: origin, profileID: browser.currentSpace.profileID,
                              css: "#site-nav { display: none; }",
                              js: """
                              const note = document.createElement('p');
                              note.id = 'boost-note';
                              note.textContent = 'BOOST-NOTE added by a Touch-up.';
                              document.querySelector('article').appendChild(note);
                              """)
        let article = try await openTabAndWait(fixtureURL("/article"))
        let ready = await waitUntilAsync {
            guard article.state.isReaderAvailable else { return false }
            return ((try? await self.text("#boost-note", in: article)) ?? nil) != nil
        }
        XCTAssertTrue(ready)
        XCTAssertEqual(fixtureServer.requestCount(matchingPath: "/article"), 1)

        browser.showReader()
        let shown = await waitUntil { self.driver.findView(identifier: "aere.readerOverlay", in: window) != nil }
        XCTAssertTrue(shown)
        let card = try XCTUnwrap(driver.findView(identifier: "aere.readerOverlay", in: window) as? ReaderCard)
        XCTAssertEqual(card.content.title, "Aere Architecture Deep Dive")
        XCTAssertTrue(card.textView.string.contains("BOOST-NOTE"), "Reader reads the boosted page")
        XCTAssertTrue(card.textView.string.contains("READER-BODY-TEXT"))
        XCTAssertTrue(driver.pressElement(identifier: "aere.readerCloseButton", in: window))
        XCTAssertNil(driver.findView(identifier: "aere.readerOverlay", in: window))

        XCTAssertEqual(fixtureServer.requestCount(matchingPath: "/article"), 1, "Reader doesn't reload the page")
        let note = try await text("#boost-note", in: article)
        XCTAssertEqual(note, "BOOST-NOTE added by a Touch-up.")
        let nav = try await jsString("getComputedStyle(document.getElementById('site-nav')).display", in: article)
        XCTAssertEqual(nav, "none", "The Touch-up's CSS is still there")
        article.reload()
        let reboosted = await waitUntilAsync(timeout: 10) {
            guard self.fixtureServer.requestCount(matchingPath: "/article") == 2, !article.state.isLoading else { return false }
            return ((try? await self.text("#boost-note", in: article)) ?? nil) != nil
        }
        XCTAssertTrue(reboosted, "…and comes back on reload")
    }

    /// T3-24: a Boost, an ATC rule and an Easel (text + clip) all survive a relaunch on the same storage and
    /// still work afterwards.
    func crossFeatureContent_boostATCRuleAndEaselSurviveRelaunch() async throws {
        let storageID = UUID()
        var window = relaunchSession(storageID: storageID)
        var browser = try browser
        var workspace = try workspace
        let home = browser.currentSpace
        let (_, work) = try makeWorkSpace(in: browser)
        let origin = try XCTUnwrap(Workspace.origin(of: fixtureURL("/")))
        workspace.boosts.save(origin: origin, profileID: home.profileID, css: "#computed-bg { background-color: rgb(9, 9, 9); }",
                              js: "document.getElementById('boost-marker').textContent = 'Relaunched Touch-up';")
        _ = try workspace.airTraffic.addRule(kind: .host, pattern: "localhost", targetSpaceID: work.id)
        _ = try await openTabAndWait(fixtureURL("/easel-clip-target"))
        XCTAssertTrue(try clipSelectedPageToEasel(in: browser))
        var clippedID: UUID?
        let clipped = await waitUntil(timeout: 5) {
            clippedID = workspace.items.values.first { $0.kind == .easel }?.id
            return clippedID.map { workspace.easelDocument($0).clips.count == 1 } ?? false
        }
        XCTAssertTrue(clipped)
        let easelID = try XCTUnwrap(clippedID)
        XCTAssertTrue(driver.pressElement(identifier: "aere.easelRow.Sketchbook", in: window))
        let canvas = try XCTUnwrap(driver.findView(identifier: "aere.easelCanvas", in: window) as? EaselCanvasView)
        canvas.addText("Remember the relaunch")
        let saved = await waitUntilAsync {
            await workspace.store?.storedEasels().first { $0.id == easelID }?.document.texts.first?.text == "Remember the relaunch"
        }
        XCTAssertTrue(saved, "The Sketchbook is written to the store")
        let storedBoosts = await workspace.store?.storedBoosts() ?? []
        XCTAssertEqual(storedBoosts.count, 1)

        window = relaunchSession(storageID: storageID)
        browser = try self.browser
        workspace = try self.workspace
        XCTAssertEqual(workspace.boosts.boosts.count, 1)
        XCTAssertEqual(workspace.airTraffic.rules.map(\.pattern), ["localhost"])
        let document = workspace.easelDocument(easelID)
        XCTAssertEqual(document.texts.map(\.text), ["Remember the relaunch"])
        XCTAssertEqual(document.clips.first?.title, "Sketchbook Clip Target")

        // …and they still work.
        let boosted = browser.openTab(url: fixtureURL("/boost-target"))
        let loaded = await waitForLoad(of: boosted, title: "Touch-up Target")
        XCTAssertTrue(loaded)
        let marker = await waitUntilAsync {
            ((try? await self.text("#boost-marker", in: boosted)) ?? nil) == "Relaunched Touch-up"
        }
        XCTAssertTrue(marker, "The Touch-up applies after relaunch")
        let workID = try XCTUnwrap(workspace.space(named: "Work")?.id)
        driver.openExternalURL(fixtureURL("/atc/work", secondary: true))
        XCTAssertEqual(browser.currentSpaceID, workID, "The ATC rule routes after relaunch")
        XCTAssertTrue(app.littleArcControllers.isEmpty)
        browser.switchToSpace(home.id)
        XCTAssertTrue(driver.pressElement(identifier: "aere.easelRow.Sketchbook", in: window))
        XCTAssertNotNil(driver.findView(identifier: "aere.easelClipCard.0", in: window), "The Sketchbook shows its clip again")
    }

    /// T3-15: clipping the live tab into an Easel leaves the tab exactly as it was (typed input, no reload),
    /// and the clip card brings you back to that same tab.
    func crossFeatureContent_clipToEaselKeepsTheLiveTabAndItsInput() async throws {
        let browser = try browser
        let workspace = try workspace
        let window = try mainWindow(of: browser)
        let tab = try await openTabAndWait(fixtureURL("/split/pane-a"))
        try await setInputValue("#pane-input", "clip-typed", in: tab)
        let token = try await loadToken(of: tab)

        XCTAssertTrue(try clipSelectedPageToEasel(in: browser))
        var easelID: UUID?
        let clipped = await waitUntil(timeout: 5) {
            easelID = workspace.items.values.first { $0.kind == .easel }?.id
            return easelID.map { workspace.easelDocument($0).clips.count == 1 } ?? false
        }
        XCTAssertTrue(clipped)
        XCTAssertEqual(browser.selectedTabID, tab.id)
        let typed = try await inputValue("#pane-input", in: tab)
        XCTAssertEqual(typed, "clip-typed", "Clipping doesn't disturb the page")
        let tokenAfter = try await loadToken(of: tab)
        XCTAssertEqual(tokenAfter, token)

        XCTAssertTrue(driver.pressElement(identifier: "aere.easelRow.Sketchbook", in: window))
        let card = try XCTUnwrap(driver.findView(identifier: "aere.easelClipCard.0", in: window))
        driver.clickInWindow(at: windowCenter(of: card), in: window)
        XCTAssertEqual(browser.selectedTabID, tab.id, "The clip focuses the live tab")
        let typedBack = try await inputValue("#pane-input", in: tab)
        XCTAssertEqual(typedBack, "clip-typed")
        XCTAssertEqual(fixtureServer.requestCount(matchingPath: "/split/pane-a"), 1)
        _ = easelID
    }

    /// T3-23: audio playing in Space A keeps the mini-player while you're in Space B; pausing it there pauses
    /// Space A's tab, and its title takes you back to Space A.
    func crossFeatureContent_miniPlayerControlsAnotherSpacesMedia() async throws {
        let browser = try browser
        let workspace = try workspace
        let window = try mainWindow(of: browser)
        let home = browser.currentSpace
        let audio = try await openTabAndWait(fixtureURL("/media/audio"))
        try await startMediaPlayback(of: audio)
        let other = try workspace.createSpace(name: "Quiet", theme: .green)
        browser.switchToSpace(other.id)
        _ = try await openTabAndWait(fixtureURL("/page-a"))

        let bar = try XCTUnwrap(driver.findView(identifier: "aere.mediaControlsBar", in: window))
        let shown = await waitUntil { !bar.isHidden }
        XCTAssertTrue(shown, "The mini-player follows you into Space B")
        XCTAssertEqual(browser.mediaItemID, audio.id)
        XCTAssertTrue(driver.pressElement(identifier: "aere.mediaPlayPauseButton", in: window))
        let paused = await waitUntilAsync { (try? await self.text("#media-status", in: audio)) == "MEDIA-PAUSED" }
        XCTAssertTrue(paused, "Space A's audio pauses from Space B")
        XCTAssertFalse(bar.isHidden, "Paused from here: still offered")

        XCTAssertTrue(driver.pressElement(identifier: "aere.mediaControlsTitle", in: window))
        XCTAssertEqual(browser.currentSpaceID, home.id, "The title jumps back to Space A")
        XCTAssertEqual(browser.selectedTabID, audio.id)
        let hidden = await waitUntil { bar.isHidden }
        XCTAssertTrue(hidden, "No mini-player for the tab you're looking at")
    }

    // MARK: - From CrossFeatureLayoutE2ETests
    // M7 Tier 3: Split View, Little Arc, Peek, zoom, hibernation, sidebar collapse, Web Inspector and Reduce Motion
    // crossed with each other (TEST_INFRA T3-07, 12, 17, 18, 19, 25, 26). "No reload" is proved with the page's
    // load token and the fixture's request log, as in the M5 suites.

    func splitView(in window: NSWindow) throws -> SplitContainerView {
        try XCTUnwrap(driver.findView(identifier: "aere.splitContainer", in: window) as? SplitContainerView)
    }

    func pane(_ index: Int, in window: NSWindow) throws -> SplitPaneView {
        try XCTUnwrap(driver.findView(identifier: "aere.splitPane.\(index)", in: window) as? SplitPaneView)
    }

    /// Two tabs side by side, `first` in pane 0.
    func makeSplit(_ first: BrowserTabHandle, _ second: BrowserTabHandle,
                           in browser: BrowserWindowController) throws {
        browser.selectTab(id: first.id)
        XCTAssertTrue(browser.addToSplit(second.id))
        XCTAssertEqual(browser.displayedItemIDs, [first.id, second.id])
    }

    /// T3-07: a Little Arc page with typed input is promoted into the Space and then joins a split — two
    /// reparentings, one web view, one request, the input intact.
    func crossFeatureLayout_littleArcPromotionThenSplitKeepsTypedInput() async throws {
        let browser = try browser
        let window = try mainWindow(of: browser)
        let other = try await openTabAndWait(fixtureURL("/split/pane-b"))

        driver.openExternalURL(fixtureURL("/split/pane-a"))
        let littleArc = try XCTUnwrap(app.littleArcControllers.first)
        let panel = try XCTUnwrap(littleArc.window)
        let loaded = await waitForLoad(of: littleArc.tab, title: "Pane A")
        XCTAssertTrue(loaded)
        try await setInputValue("#pane-input", "little-typed", in: littleArc.tab)
        let token = try await loadToken(of: littleArc.tab)
        let liveWebView = try webView(of: littleArc.tab)

        XCTAssertTrue(driver.pressElement(identifier: "aere.littleArcPromoteButton", in: panel))
        XCTAssertEqual(browser.selectedTabID, littleArc.tab.id)
        XCTAssertTrue(browser.addToSplit(other.id))
        XCTAssertEqual(browser.displayedItemIDs, [littleArc.tab.id, other.id])
        XCTAssertTrue(liveWebView.isDescendant(of: try pane(0, in: window)), "The promoted page is pane 0")
        XCTAssertIdentical(try webView(of: littleArc.tab), liveWebView)
        let tokenAfter = try await loadToken(of: littleArc.tab)
        XCTAssertEqual(tokenAfter, token, "Neither move reloads the page")
        let typed = try await inputValue("#pane-input", in: littleArc.tab)
        XCTAssertEqual(typed, "little-typed")
        XCTAssertEqual(fixtureServer.requestCount(matchingPath: "/split/pane-a"), 1)
    }

    /// T3-12: zooming the focused left pane (127.0.0.1) leaves the right pane (localhost) at 100 %, and the
    /// split keeps its panes and divider position.
    func crossFeatureLayout_zoomInOnePaneLeavesTheOtherAlone() async throws {
        let browser = try browser
        let window = try mainWindow(of: browser)
        let left = try await openTabAndWait(fixtureURL("/zoom/measure"))
        let right = try await openTabAndWait(fixtureURL("/zoom/measure", secondary: true))
        try makeSplit(left, right, in: browser)
        let split = try splitView(in: window)
        window.layoutIfNeeded()
        let widthsBefore = split.paneWidths()

        browser.focusPane(0)
        XCTAssertEqual(browser.selectedTabID, left.id)
        driver.sendKeyEquivalent(characters: "=", modifierFlags: .command, in: window)
        XCTAssertEqual(left.pageZoom, 1.1, accuracy: 0.001)
        XCTAssertEqual(try webView(of: left).pageZoom, 1.1, accuracy: 0.001)
        XCTAssertEqual(right.pageZoom, 1, accuracy: 0.001, "The other pane keeps 100 %")
        XCTAssertEqual(try webView(of: right).pageZoom, 1, accuracy: 0.001)
        window.layoutIfNeeded()
        XCTAssertEqual(split.panes.count, 2)
        XCTAssertNotNil(driver.findView(identifier: "aere.splitDivider.0", in: window))
        for (before, after) in zip(widthsBefore, split.paneWidths()) {
            XCTAssertEqual(before, after, accuracy: 0.5, "Zoom doesn't move the divider")
        }

        // Focusing the right pane retargets ⌘-: only it zooms out.
        browser.focusPane(1)
        driver.sendKeyEquivalent(characters: "-", modifierFlags: .command, in: window)
        XCTAssertEqual(right.pageZoom, 0.9, accuracy: 0.001)
        XCTAssertEqual(left.pageZoom, 1.1, accuracy: 0.001)
    }

    /// T3-18: Peek over a split: it opens above the split, Esc leaves the split exactly as it was, and Expand
    /// adds the peeked page as a Today tab without touching the split group.
    func crossFeatureLayout_peekAboveSplitEscRestoresAndExpandAddsATab() async throws {
        let browser = try browser
        let workspace = try workspace
        let window = try mainWindow(of: browser)
        let source = try await openTabAndWait(fixtureURL("/peek-source"))
        let b = try await openTabAndWait(fixtureURL("/split/pane-b"))
        try makeSplit(source, b, in: browser)
        browser.focusPane(0)
        let tokens = (try await loadToken(of: source), try await loadToken(of: b))
        let group = try XCTUnwrap(workspace.splitGroup(containing: source.id))

        browser.showPeek(fixtureURL("/peek-target"), from: source.id)
        let session = try XCTUnwrap(browser.peek)
        let peekLoaded = await waitForLoad(of: session.tab, title: "Fold Target")
        XCTAssertTrue(peekLoaded)
        let overlay = try XCTUnwrap(driver.findView(identifier: "aere.peekOverlay", in: window))
        XCTAssertFalse(try splitView(in: window).isHidden, "The split stays underneath")
        let container = try splitView(in: window)
        XCTAssertTrue(overlay.frame.intersects(container.convert(container.bounds, to: overlay.superview)))
        XCTAssertNotNil(driver.findView(identifier: "aere.peekBackdrop", in: window))

        driver.sendKeyEquivalent(characters: "\u{1b}", modifierFlags: [], keyCode: 53, in: window)
        XCTAssertNil(browser.peek, "Esc closes Fold")
        XCTAssertNil(driver.findView(identifier: "aere.peekOverlay", in: window))
        XCTAssertEqual(browser.displayedItemIDs, [source.id, b.id])
        XCTAssertTrue(try webView(of: source).isDescendant(of: try pane(0, in: window)))
        XCTAssertTrue(try webView(of: b).isDescendant(of: try pane(1, in: window)))
        let tokensAfter = (try await loadToken(of: source), try await loadToken(of: b))
        XCTAssertEqual(tokensAfter.0, tokens.0)
        XCTAssertEqual(tokensAfter.1, tokens.1)

        browser.showPeek(fixtureURL("/peek-target"), from: source.id)
        let second = try XCTUnwrap(browser.peek)
        let secondLoaded = await waitForLoad(of: second.tab, title: "Fold Target")
        XCTAssertTrue(secondLoaded)
        let peekToken = try await loadToken(of: second.tab)
        browser.expandPeek()
        XCTAssertNil(browser.peek)
        XCTAssertNotNil(workspace.items[second.tab.id], "Expand adds a Today tab")
        XCTAssertEqual(browser.selectedTabID, second.tab.id)
        let expandedToken = try await loadToken(of: second.tab)
        XCTAssertEqual(expandedToken, peekToken, "The live page moves, it isn't reloaded")
        XCTAssertEqual(workspace.splitGroup(containing: source.id)?.itemIDs, group.itemIDs, "The split group is untouched")
        XCTAssertNil(workspace.splitGroup(containing: second.tab.id))

        browser.selectTab(id: source.id)
        XCTAssertEqual(browser.displayedItemIDs, [source.id, b.id], "Selecting a pane shows the split again")
    }

    /// T3-19: a split group in a Space you've left hibernates with everything else idle, and comes back as the
    /// same split with both pages and their back/forward history (interactionState).
    func crossFeatureLayout_backgroundSplitHibernatesAndRestoresBothPanes() async throws {
        let browser = try browser
        let workspace = try workspace
        let window = try mainWindow(of: browser)
        let home = browser.currentSpace
        let a = try await openTabAndWait(fixtureURL("/page-a"))
        a.load(fixtureURL("/split/pane-a"))
        let navigated = await waitForLoad(of: a, title: "Pane A")
        XCTAssertTrue(navigated)
        let b = try await openTabAndWait(fixtureURL("/split/pane-b"))
        try makeSplit(a, b, in: browser)
        let tabA = try XCTUnwrap(a as? WebKitTab), tabB = try XCTUnwrap(b as? WebKitTab)

        // Visible panes are exempt from hibernation.
        workspace.hibernationSweep(now: Date().addingTimeInterval(2 * workspace.hibernationThreshold))
        XCTAssertNotNil(tabA.webView)
        XCTAssertNotNil(tabB.webView)

        let away = try workspace.createSpace(name: "Away", theme: .green)
        browser.switchToSpace(away.id)
        _ = try await openTabAndWait(fixtureURL("/page-c"))
        workspace.hibernationSweep(now: Date().addingTimeInterval(2 * workspace.hibernationThreshold))
        let slept = await waitUntil { tabA.webView == nil && tabB.webView == nil }
        XCTAssertTrue(slept, "Both panes of the hidden split hibernate")
        XCTAssertTrue(a.state.isHibernated && b.state.isHibernated)
        XCTAssertNotNil(workspace.splitGroup(containing: a.id), "…without losing the split")

        browser.switchToSpace(home.id)
        let split = try splitView(in: window)
        XCTAssertFalse(split.isHidden)
        XCTAssertEqual(split.panes.count, 2)
        let wokeA = await waitForLoad(of: a, title: "Pane A")
        let wokeB = await waitForLoad(of: b, title: "Pane B")
        XCTAssertTrue(wokeA && wokeB, "Both panes come back")
        XCTAssertTrue(try webView(of: a).isDescendant(of: try pane(0, in: window)))
        XCTAssertTrue(try webView(of: b).isDescendant(of: try pane(1, in: window)))
        XCTAssertTrue(a.state.canGoBack, "Pane 0 keeps its back list")
        a.goBack()
        let back = await waitForLoad(of: a, title: "Page A")
        XCTAssertTrue(back)
    }

    /// T3-25: collapsing the sidebar widens the split without reloading its panes; expanding brings the media
    /// mini-player back.
    func crossFeatureLayout_sidebarCollapseWidensSplitAndKeepsMiniPlayer() async throws {
        let browser = try browser
        let window = try mainWindow(of: browser)
        let audio = try await openTabAndWait(fixtureURL("/media/audio"))
        try await startMediaPlayback(of: audio)
        let a = try await openTabAndWait(fixtureURL("/split/pane-a"))
        let b = try await openTabAndWait(fixtureURL("/split/pane-b"))
        try makeSplit(a, b, in: browser)
        let bar = try XCTUnwrap(driver.findView(identifier: "aere.mediaControlsBar", in: window))
        let barShown = await waitUntil { !bar.isHidden }
        XCTAssertTrue(barShown, "The background audio shows the mini-player")
        let split = try splitView(in: window)
        window.layoutIfNeeded()
        let width = split.frame.width
        let tokens = (try await loadToken(of: a), try await loadToken(of: b))

        browser.toggleSidebar()
        window.layoutIfNeeded()
        XCTAssertTrue(browser.isSidebarCollapsed)
        XCTAssertGreaterThan(split.frame.width, width + 100, "The split takes the sidebar's room")
        XCTAssertEqual(split.panes.count, 2)
        let collapsedTokens = (try await loadToken(of: a), try await loadToken(of: b))
        XCTAssertEqual(collapsedTokens.0, tokens.0)
        XCTAssertEqual(collapsedTokens.1, tokens.1)

        browser.toggleSidebar()
        window.layoutIfNeeded()
        XCTAssertFalse(browser.isSidebarCollapsed)
        XCTAssertEqual(split.frame.width, width, accuracy: 0.5)
        let restoredBar = try XCTUnwrap(driver.findView(identifier: "aere.mediaControlsBar", in: window))
        XCTAssertFalse(restoredBar.isHiddenOrHasHiddenAncestor, "The mini-player is back")
        XCTAssertEqual(browser.mediaItemID, audio.id)
        XCTAssertEqual(audio.state.media?.isPlaying, true, "Playback never stopped")
        XCTAssertEqual(fixtureServer.requestCount(matchingPath: "/split/pane-a"), 1)
        XCTAssertEqual(fixtureServer.requestCount(matchingPath: "/split/pane-b"), 1)
    }

    /// T3-26: ⌥⌘I asks for the inspector of the focused (boosted) pane only; the other pane and the Boost are
    /// undisturbed.
    func crossFeatureLayout_inspectorTargetsTheFocusedBoostedPane() async throws {
        let browser = try browser
        let workspace = try workspace
        let window = try mainWindow(of: browser)
        let engine = try XCTUnwrap(browser.engine as? WebKitTabEngine)
        let origin = try XCTUnwrap(Workspace.origin(of: fixtureURL("/", secondary: true)))
        workspace.boosts.save(origin: origin, profileID: browser.currentSpace.profileID, css: "",
                              js: "document.getElementById('boost-marker').textContent = 'Inspected Touch-up';")
        let plain = try await openTabAndWait(fixtureURL("/split/pane-a"))
        let boosted = browser.openTab(url: fixtureURL("/boost-target", secondary: true))
        let boostedLoaded = await waitForLoad(of: boosted, title: "Touch-up Target")
        XCTAssertTrue(boostedLoaded)
        try makeSplit(plain, boosted, in: browser)
        let plainToken = try await loadToken(of: plain)
        let marker = "document.getElementById('boost-marker').textContent"
        let applied = await waitUntilAsync { ((try? await self.jsString(marker, in: boosted)) ?? nil) == "Inspected Touch-up" }
        XCTAssertTrue(applied)

        browser.focusPane(1)
        let requestsBefore = engine.inspectorRequests.count
        driver.sendKeyEquivalent(characters: "i", modifierFlags: [.command, .option], keyCode: 34, in: window)
        XCTAssertEqual(engine.inspectorRequests.count, requestsBefore + 1)
        XCTAssertEqual(engine.inspectorRequests.last, boosted.id, "The inspector is for the focused pane")
        XCTAssertEqual(browser.displayedItemIDs, [plain.id, boosted.id])
        let plainTokenAfter = try await loadToken(of: plain)
        XCTAssertEqual(plainTokenAfter, plainToken, "Pane 0 is untouched")
        let stillBoosted = try await jsString(marker, in: boosted)
        XCTAssertEqual(stillBoosted, "Inspected Touch-up")

        browser.focusPane(0)
        driver.sendKeyEquivalent(characters: "i", modifierFlags: [.command, .option], keyCode: 34, in: window)
        XCTAssertEqual(engine.inspectorRequests.last, plain.id, "Refocusing retargets the inspector")
    }

    /// T3-17: with --reduce-motion, switching Spaces while a page loads draws final frames only: the loading
    /// mark has no display link and the chrome (sidebar, address pill, bezel) doesn't change between captures.
    func crossFeatureLayout_reduceMotionKeepsChromeStillAcrossSpaceSwitchAndLoading() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["--reduce-motion", "-AppleInterfaceStyle", "Light"])
        let browser = try browser
        let workspace = try workspace
        let home = browser.currentSpace
        let other = try workspace.createSpace(name: "Other", theme: .blue)
        browser.switchToSpace(other.id)
        browser.openTab(url: fixtureURL("/hang"))
        let requested = await fixtureServer.waitForRequest(matchingPath: "/hang")
        XCTAssertTrue(requested)
        browser.switchToSpace(home.id)
        browser.switchToSpace(other.id)

        let pill = try XCTUnwrap(driver.findView(identifier: "aere.addressDisplay", in: window) as? AddressPillView)
        let mark = pill.indicator
        let loading = await waitUntil { (mark.accessibilityValue() as? String) == "loading" }
        XCTAssertTrue(loading, "The selected tab is loading")
        XCTAssertFalse(mark.isAnimating)
        XCTAssertFalse(mark.hasDisplayLink, "Nothing ticks under Reduce Motion")
        XCTAssertEqual(driver.findView(identifier: "aere.spaceBezel", in: window)?.accessibilityValue() as? String,
                       SpaceTheme.blue.rawValue, "The bezel is retinted at once")

        let sidebar = browser.rootView.sidebar
        let bezel = try XCTUnwrap(driver.findView(identifier: "aere.spaceBezel", in: window))
        let first = try [sidebar, pill, bezel].map { try XCTUnwrap(driver.captureBitmap(for: $0)) }
        try await Task.sleep(for: .milliseconds(450))
        let second = try [sidebar, pill, bezel].map { try XCTUnwrap(driver.captureBitmap(for: $0)) }
        for (name, (a, b)) in zip(["sidebar", "address pill", "bezel"], zip(first, second)) {
            XCTAssertEqual(driver.pixelDiffRatio(between: a, and: b), 0, "\(name) is one static frame")
        }
        browser.selectedTab?.stopLoading()
    }
}
