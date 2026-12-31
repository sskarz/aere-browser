@testable import Aere_Browser
import AppKit
import Foundation
import WebKit
import XCTest

/// (Reading QA 2026-12-10) Listen to Page attacked the way a person would: a pause that mute / unmute must not undo,
/// two windows, a window closed or the session relaunched mid-speech, Peek expanded while it reads, Split View, an
/// Easel in front, single-page-app navigation, a page whose text changes, hostile text, the Reader card on another
/// tab, the sidebar collapsing under the player.
extension ListenToPageE2ETests {
    private func isMuted(_ tab: BrowserTabHandle) -> Bool { (tab as? WebKitTab)?.state.isAudioMuted ?? false }

    private func toggleMute(_ tab: BrowserTabHandle, in browser: BrowserWindowController) throws {
        try chooseMenuItem("aere.menu.muteTab", for: .item(tab.id), in: browser)
    }

    /// Finishes utterances until the session ends or `limit` were spoken.
    private func readToTheEnd(limit: Int = 60) async throws {
        var count = 0
        while listen.status != .idle, count < limit {
            try await finishAndWait()
            count += 1
        }
    }

    /// A user's pause is not the mute's to undo; a play on a muted tab wins until the next mute; fast mute toggles end
    /// consistent; the voice list is asked for once; nothing watches once the session ended.
    func testQAUserPauseSurvivesMuteVoiceListIsCachedAndNothingWatchesWhenIdle() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        let tab = try await listenFromPageMenu()
        let synth = try synth
        XCTAssertTrue(listen.isWatching, "A session watches its tab")

        try click("aere.listenPlayPause", in: window)
        XCTAssertEqual(listen.status, .paused)
        XCTAssertFalse(listen.isPausedByMute, "The user's pause")
        try toggleMute(tab, in: browser)
        let muted = await waitUntil { self.isMuted(tab) }
        XCTAssertTrue(muted)
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertFalse(listen.isPausedByMute, "A pause that was already there is not the mute's")
        try toggleMute(tab, in: browser)
        let unmuted = await waitUntil { !self.isMuted(tab) }
        XCTAssertTrue(unmuted)
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(listen.status, .paused, "Unmuting does not resume what the user paused")
        XCTAssertNotEqual(synth.events.last, .resume)

        // Play, mute (pauses), Play on the muted tab (plays), unmute (nothing to resume), mute again (pauses again).
        try click("aere.listenPlayPause", in: window)
        XCTAssertEqual(listen.status, .playing)
        try toggleMute(tab, in: browser)
        let pausedByMute = await waitUntil { self.listen.status == .paused && self.listen.isPausedByMute }
        XCTAssertTrue(pausedByMute)
        try click("aere.listenPlayPause", in: window)
        XCTAssertEqual(listen.status, .playing, "Play wins on a muted tab")
        XCTAssertFalse(listen.isPausedByMute)
        try toggleMute(tab, in: browser)
        let again = await waitUntil { !self.isMuted(tab) }
        XCTAssertTrue(again)
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(listen.status, .playing)

        // Four toggles without waiting: the end state is the tab's (unmuted, playing, nothing left paused).
        for _ in 0..<4 { try toggleMute(tab, in: browser) }
        let settled = await waitUntil { !self.isMuted(tab) && self.listen.status == .playing && !synth.isPaused }
        XCTAssertTrue(settled, "muted \(isMuted(tab)), status \(listen.status), paused \(synth.isPaused)")

        // The player re-reads its state on every sentence; the voice list is not asked for each time.
        for _ in 0..<5 { try await finishAndWait() }
        XCTAssertLessThanOrEqual(synth.voiceLookups, 3, "Voice lookups over 6 sentences: \(synth.voiceLookups)")

        // Stop: no timer, no observation, nothing speaks later.
        let spokenBefore = synth.spoken.count
        let menu = try pageMenu(for: tab, in: browser)
        XCTAssertNotNil(menu.item(withIdentifier: "aere.menu.stopListening"))
        try choosePageMenuItem("aere.menu.stopListening", for: tab, in: browser)
        XCTAssertEqual(listen.status, .idle)
        XCTAssertFalse(listen.isWatching, "No timer or observation once the session ended")
        XCTAssertNil(synth.current)
        try await Task.sleep(for: .milliseconds(700))
        XCTAssertEqual(synth.spoken.count, spokenBefore)
        XCTAssertNil(player(in: window))
    }

    /// Session ownership: a second window replaces the first's player; closing the window ends it; a relaunch mid-speech
    /// leaves nothing speaking; Peek expanded keeps reading; Split View reads its focused pane; an Easel in front
    /// leaves the player alone.
    func testQATwoWindowsRelaunchPeekExpandSplitAndEasel() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        let synth = try synth
        let app = AereAppController.shared

        try await scenario("Second window: one session, one player, closing its window ends it") {
            _ = try await listenFromPageMenu()
            XCTAssertNotNil(player(in: window))
            let second = try XCTUnwrap(app.openBrowserWindow())
            let secondWindow = try XCTUnwrap(second.window)
            let other = second.openTab(url: fixtureURL("/listen/other"))
            _ = await waitForLoad(of: other, title: "Another story")
            let start = synth.spoken.count
            try choosePageMenuItem("aere.menu.listenToPage", for: other, in: second)
            _ = try await waitForUtterance(start + 1)
            XCTAssertEqual(synth.spoken.last?.text, "Another story")
            XCTAssertNil(player(in: window), "The first window's player goes")
            XCTAssertNotNil(player(in: secondWindow), "The second window shows it")
            XCTAssertEqual(driver.findViews(identifier: ListenPlayerView.identifier, in: window).count
                           + driver.findViews(identifier: ListenPlayerView.identifier, in: secondWindow).count, 1)
            secondWindow.close()
            let ended = await waitUntil(timeout: 3) { self.listen.status == .idle }
            XCTAssertTrue(ended, "Closing the window ends the reading")
            XCTAssertFalse(listen.isWatching)
            XCTAssertNil(synth.current)
        }

        try await scenario("Fold expanded keeps reading under the new tab's id") {
            let start = synth.spoken.count
            browser.showPeek(fixtureURL("/listen/article"))
            let peek = try XCTUnwrap(browser.peek)
            _ = await waitForLoad(of: peek.tab, title: ListenToPageFixtures.title)
            XCTAssertTrue(ListenToPage.perform(in: browser))
            _ = try await waitForUtterance(start + 1)
            browser.expandPeek()
            let adopted = try XCTUnwrap(browser.selectedTab)
            try await Task.sleep(for: .milliseconds(700))
            XCTAssertEqual(listen.status, .playing, "Expanding the Fold does not end the reading")
            XCTAssertEqual(listen.speakingTabID, adopted.id, "The session follows the adopted tab")
            XCTAssertNotNil(player(in: window))
            let menu = try pageMenu(for: adopted, in: browser)
            XCTAssertNotNil(menu.item(withIdentifier: "aere.menu.stopListening"), "Its page menu offers Stop")
            listen.stop()
        }

        try await scenario("Split View reads the focused pane; Sketchbook in front keeps the player") {
            let workspace = try workspace
            let home = browser.currentSpace
            let a1 = try await openTabAndWait(fixtureURL("/listen/article"))
            let a2 = try await openTabAndWait(fixtureURL("/listen/other"))
            _ = try workspace.addToSplit(a2.id, joining: a1.id, in: home)
            browser.selectTab(id: a2.id)
            let start = synth.spoken.count
            XCTAssertTrue(ListenToPage.perform(in: browser))
            _ = try await waitForUtterance(start + 1)
            XCTAssertEqual(listen.speakingTabID, a2.id)
            XCTAssertEqual(synth.spoken.last?.text, "Another story", "The focused pane's page")
            browser.selectTab(id: a1.id)
            XCTAssertTrue(ListenToPage.perform(in: browser), "The other pane replaces it")
            _ = try await waitForUtterance(start + 2)
            XCTAssertEqual(listen.speakingTabID, a1.id)
            XCTAssertEqual(driver.findViews(identifier: ListenPlayerView.identifier, in: window).count, 1)

            _ = browser.newEasel()
            XCTAssertFalse(ListenToPage.perform(in: browser), "A Sketchbook has nothing to read")
            XCTAssertEqual(listen.speakingTabID, a1.id, "…and leaves the reading alone")
            XCTAssertEqual(listen.status, .playing)
            XCTAssertNotNil(player(in: window), "The player stays over the Sketchbook")
            try click("aere.listenPlayPause", in: window)
            XCTAssertEqual(listen.status, .paused)
            listen.stop()
        }

        try await scenario("Relaunch mid-speech") {
            _ = try await listenFromPageMenu()
            let fresh = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
            let ended = await waitUntil(timeout: 3) { self.listen.status == .idle }
            XCTAssertTrue(ended, "The old session ends with its window")
            XCTAssertNil(listen.speakingTabID)
            XCTAssertFalse(listen.isWatching)
            XCTAssertNil(synth.current, "Nothing is left speaking")
            XCTAssertNil(player(in: fresh), "No stale player in the new window")
        }
    }

    /// Single-page navigation keeps reading (decision: the same document), a page whose text changes is read as it was
    /// when Listen started, a real navigation stops; hostile text (no spaces, emoji, RTL, numbers, control characters in
    /// the title, a huge heading) is read in short whole utterances.
    func testQASinglePageNavigationChangingTextAndHostileText() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        let synth = try synth
        fixtureServer.registerRoute("/listen/hostile") { _ in .html(ListenQAFixtures.hostile) }

        try await scenario("pushState, hash, reload and a changed DOM keep the reading; a real navigation stops it") {
            let tab = try await listenFromPageMenu()
            let view = try webView(of: tab)
            // The same page again (a reload) keeps being read.
            _ = try await evaluateJavaScript("window.__qaMarker = 1; 0", in: view)
            _ = try await evaluateJavaScript("location.reload(); 0", in: view)
            let reloaded = await waitUntilAsync(timeout: 8) {
                (try? await self.evaluateJavaScript("typeof window.__qaMarker", in: view)) as? String == "undefined"
            }
            XCTAssertTrue(reloaded)
            try await Task.sleep(for: .milliseconds(700))
            XCTAssertEqual(listen.status, .playing, "The same page again keeps being read")

            // Same-document navigation (pushState, hash) and a changed DOM: still the reading that started.
            _ = try await evaluateJavaScript("history.pushState({}, '', '/listen/article?step=2'); location.hash = 'later'; 0", in: view)
            _ = try await evaluateJavaScript(
                "document.querySelector('article p:not(.slug-line):not(.byline)').textContent = 'CHANGEDTEXT replaced after listening began.'; 0",
                in: view)
            try await Task.sleep(for: .milliseconds(700))
            XCTAssertEqual(listen.status, .playing, "The same document keeps being read (pushState, hash)")
            for _ in 0..<3 { try await finishAndWait() }
            XCTAssertFalse(try spokenTexts().contains { $0.contains("CHANGEDTEXT") }, "What is read is what Listen started with")

            _ = try await evaluateJavaScript("location.href = '/listen/other'; 0", in: view)
            let stopped = await waitUntil(timeout: 8) { self.listen.status == .idle }
            XCTAssertTrue(stopped, "A real navigation stops it")
            XCTAssertEqual(listen.lastStopReason, .navigated)
            XCTAssertFalse(listen.isWatching)
        }

        try await scenario("Hostile page") {
            let tab = try await openTabAndWait(fixtureURL("/listen/hostile"))
            let start = synth.spoken.count
            XCTAssertTrue(ListenToPage.perform(in: browser))
            _ = try await waitForUtterance(start + 1)
            let label = try XCTUnwrap(driver.findView(identifier: "aere.listenTitle", in: window) as? NSTextField)
            XCTAssertFalse(label.stringValue.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) },
                           "The player's title has no control characters: \(label.stringValue.debugDescription)")
            try await readToTheEnd()
            let spoken = synth.spoken.dropFirst(start).map(\.text)
            XCTAssertGreaterThan(spoken.count, 8)
            for text in spoken {
                XCTAssertLessThanOrEqual((text as NSString).length, ListenPlan.maxSentenceLength)
                XCTAssertFalse(text.unicodeScalars.contains("\u{FFFD}"), "No broken character (a split emoji): \(text.prefix(40))")
                XCTAssertFalse(text.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) })
            }
            XCTAssertTrue(spoken.contains { $0.contains("42") }, "Numbers are read")
            XCTAssertTrue(spoken.contains { $0.contains("مرحبا") }, "Right-to-left text is read")
            XCTAssertTrue(spoken.last?.contains("Another one follows it") == true, "The page is read to its end")
            _ = tab
        }

        try scenario("The plan itself: emoji wall, 1 MB without spaces, nothing but symbols") {
            // Emoji alone have no letter or digit: nothing is spoken for them, and nothing crashes.
            XCTAssertNil(ListenPlan.make(reader: nil, fallback: String(repeating: "😀", count: 1_000), pageTitle: "t", language: "en"))
            // The 600-unit cut falls between the two halves of an emoji unless the cut backs up.
            let mixed = String(repeating: "a", count: 599) + "😀" + String(repeating: "a", count: 800)
            let mixedPlan = try XCTUnwrap(ListenPlan.make(reader: nil, fallback: mixed, pageTitle: "t", language: "en"))
            XCTAssertEqual(mixedPlan.sentences.count, 3, "599 letters + emoji + 800 letters: cut before the emoji, then 600 more")
            XCTAssertTrue(mixedPlan.sentences.allSatisfy { !$0.text.unicodeScalars.contains("\u{FFFD}") && ($0.text as NSString).length <= 600 },
                          "No piece holds half an emoji")

            let started = ContinuousClock.now
            let wall = String(repeating: "x", count: 1_000_000)
            let big = try XCTUnwrap(ListenPlan.make(reader: nil, fallback: wall, pageTitle: "t", language: "en"))
            let elapsed = ContinuousClock.now - started
            XCTAssertLessThanOrEqual(big.characterCount, AIPageTextExtraction.maxCharacters)
            XCTAssertTrue(big.sentences.allSatisfy { ($0.text as NSString).length <= 600 })
            XCTAssertLessThan(elapsed, .seconds(5), "1 MB without spaces plans in \(elapsed)")
            XCTAssertNil(ListenPlan.make(reader: nil, fallback: "• — … !!! ???", pageTitle: "t", language: "en"))
        }
    }

    /// The Reader card on a tab that is not the one being read shows no mark and offers Listen; Listen from it
    /// replaces the other session; closing and reopening the card re-marks the sentence; the player follows the page
    /// card when the sidebar collapses.
    func testQAReaderCardOnAnotherTabReopenAndPlayerFollowsTheCard() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Dark"])
        let browser = try browser
        let tabA = try await listenFromPageMenu()
        let tabB = try await openTabAndWait(fixtureURL("/listen/article"))
        XCTAssertEqual(browser.selectedTabID, tabB.id)
        let readable = await waitUntil { (tabB as? WebKitTab)?.state.isReaderAvailable == true }
        XCTAssertTrue(readable)

        try await clickReader(in: window)
        let shown = await waitUntil { self.driver.findView(identifier: "aere.readerOverlay", in: window) != nil }
        XCTAssertTrue(shown)
        let card = try XCTUnwrap(driver.findView(identifier: "aere.readerOverlay", in: window) as? ReaderCard)
        XCTAssertEqual(card.tabID, tabB.id)
        try await finishAndWait()
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertNil(card.markedRange, "Tab A is being read: the card of tab B marks nothing")
        XCTAssertEqual(listen.speakingTabID, tabA.id)
        XCTAssertEqual(card.listenButton.glyph, .speaker, "…and offers Listen, not Pause")

        try click("aere.readerListenButton", in: window)
        let replaced = await waitUntil { self.listen.speakingTabID == tabB.id && self.listen.status == .playing }
        XCTAssertTrue(replaced, "Listen on the card replaces the other tab's session")
        XCTAssertEqual(driver.findViews(identifier: ListenPlayerView.identifier, in: window).count, 1)
        try await finishAndWait()
        let marked = await waitUntil { card.markedRange != nil }
        XCTAssertTrue(marked)

        try click("aere.readerCloseButton", in: window)
        let closed = await waitUntil { self.driver.findView(identifier: "aere.readerOverlay", in: window) == nil }
        XCTAssertTrue(closed)
        XCTAssertEqual(listen.status, .playing, "Closing the card keeps the reading")
        XCTAssertNotNil(player(in: window))
        try await clickReader(in: window)
        let again = await waitUntil { self.driver.findView(identifier: "aere.readerOverlay", in: window) != nil }
        XCTAssertTrue(again)
        let second = try XCTUnwrap(driver.findView(identifier: "aere.readerOverlay", in: window) as? ReaderCard)
        let text = second.textView.string as NSString
        let remarked = await waitUntil {
            second.markedRange.map { text.substring(with: $0) } == self.listen.currentSentence?.text
        }
        XCTAssertTrue(remarked, "A reopened card marks the sentence being read")
        try click("aere.readerCloseButton", in: window)
        _ = await waitUntil { self.driver.findView(identifier: "aere.readerOverlay", in: window) == nil }

        // The sidebar collapses: the page card grows and moves; the player stays at the card's bottom centre.
        func centred() -> Bool {
            guard let shown = self.player(in: window) else { return false }
            let rect = browser.rootView.settledCardRect
            return abs(shown.frame.midX - rect.midX) <= 1 && rect.insetBy(dx: -1, dy: -1).contains(shown.frame)
        }
        XCTAssertTrue(centred(), "Centred on the card before")
        let before = player(in: window)?.frame
        XCTAssertTrue(driver.sendKeyEquivalent(characters: "s", modifierFlags: .command, keyCode: 1, in: window))
        XCTAssertTrue(browser.isSidebarCollapsed)
        let followed = await waitUntil(timeout: 2) { centred() }
        XCTAssertTrue(followed, "The player follows the card: \(String(describing: player(in: window)?.frame)) vs \(browser.rootView.settledCardRect)")
        XCTAssertNotEqual(player(in: window)?.frame, before)
        saveSnapshot(window: window, "listen-player-collapsed-dark")
        XCTAssertTrue(driver.sendKeyEquivalent(characters: "s", modifierFlags: .command, keyCode: 1, in: window))
        let back = await waitUntil(timeout: 2) { centred() }
        XCTAssertTrue(back)
        listen.stop()
    }

    /// The tab row's speaker mark follows `speakingTabID` (including background tabs and mute/unmute), clears when
    /// stopped or closed, and closing the tab stops listening synchronously via `watchClose` with no polling timer.
    func testQASpeakerMarkFollowsSpeakingTabAndStopsOnCloseWithoutPolling() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        let tabA = try await listenFromPageMenu()
        let tabB = try await openTabAndWait(fixtureURL("/listen/other"))

        func muteButton(_ tab: BrowserTabHandle) -> NSView? {
            driver.findView(identifier: "aere.tabMuteButton.\(tab.id.uuidString)", in: window)
        }

        // tabA is in the background while Listen to Page reads it: its speaker mark stays visible, tabB's stays hidden.
        let shownOnA = await waitUntil(timeout: 2) {
            guard let button = muteButton(tabA) else { return false }
            return !button.isHidden && (button.accessibilityValue() as? String) == "playing"
        }
        XCTAssertTrue(shownOnA, "Speaking tab row shows the speaker mark even while another tab is selected")
        XCTAssertTrue(muteButton(tabB)?.isHidden ?? true, "Non-speaking tab row hides the speaker mark")
        XCTAssertTrue(listen.isWatching)

        // Muting tabA turns the speaker mark to "muted" and pauses listening; unmuting restores "playing".
        try toggleMute(tabA, in: browser)
        let mutedMark = await waitUntil(timeout: 2) {
            self.listen.status == .paused && self.listen.isPausedByMute
                && (muteButton(tabA)?.accessibilityValue() as? String) == "muted"
        }
        XCTAssertTrue(mutedMark)
        try toggleMute(tabA, in: browser)
        let playingAgain = await waitUntil(timeout: 2) {
            self.listen.status == .playing && (muteButton(tabA)?.accessibilityValue() as? String) == "playing"
        }
        XCTAssertTrue(playingAgain)

        // Closing the speaking tab stops Listen synchronously (no 0.25 s polling timer).
        browser.closeTab(id: tabA.id)
        XCTAssertEqual(listen.status, .idle, "Stops immediately on tab close")
        XCTAssertNil(listen.speakingTabID)
        XCTAssertEqual(listen.lastStopReason, .tabClosed)
        XCTAssertFalse(listen.isWatching, "No lifecycle observers left after tab close")
        XCTAssertNil(player(in: window))

        // Stopping manually hides the speaker mark on the active tab row.
        browser.selectTab(id: tabB.id)
        XCTAssertTrue(ListenToPage.perform(in: browser))
        let shownOnB = await waitUntil(timeout: 2) {
            guard let button = muteButton(tabB) else { return false }
            return !button.isHidden && (button.accessibilityValue() as? String) == "playing"
        }
        XCTAssertTrue(shownOnB)
        listen.stop(.user)
        let hiddenOnB = await waitUntil(timeout: 2) { muteButton(tabB)?.isHidden == true }
        XCTAssertTrue(hiddenOnB, "Speaker mark clears when Listen to Page stops")
        XCTAssertFalse(listen.isWatching)
    }
}

/// Hostile page for the QA scenarios.
enum ListenQAFixtures {
    static let hostile: String = {
        let emoji = String(repeating: "😀", count: 700)
        let wall = String(repeating: "a", count: 3_000)
        let heading = String(repeating: "Huge heading words ", count: 120)
        return """
        <!doctype html><html lang="en"><head><meta charset="utf-8"><title>Hostile</title>
        <script>document.title = "Bad\\u0007 Title \\u202Eevil\\u0000 end";</script></head>
        <body><article><h1>Hostile page</h1>
        <p>مرحبا بالعالم. هذا اختبار للقراءة بصوت عال. 😀 العربية جميلة جدا.</p>
        <p>\(emoji)</p>
        <p>Numbers 12345 67890. Then 3.14159. And finally 42.</p>
        <p>\(wall)</p>
        <h2>\(heading)</h2>
        <p>Last normal sentence closes the page. Another one follows it.</p>
        </article></body></html>
        """
    }()
}
