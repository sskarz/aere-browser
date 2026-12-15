@testable import Aere_Browser
import AppKit
import Foundation
import WebKit
import XCTest

/// (Reading round 2026-12-10) Listen to Page, driven the way a person uses it: the page's own right-click menu, the
/// Reader card's Listen button and the player's buttons with real clicks, ⇧⌘R / ⌘W with real key events, the sidebar
/// row's Mute item, a real click on a link. Speech goes to `RecordingListenSynthesizer` (no sound); a test "finishes"
/// an utterance to move on, as the real synthesizer's `didFinish` does.
///
/// User story: a person opens a long article, right-clicks the page and picks "Listen to Page". The article is read
/// from its title on, one sentence at a time, never the menus, cookie bar or footer. They pause and play, skip to the
/// next paragraph and back, pick 1.5× and another voice. They switch to another tab to check mail: it keeps reading.
/// They mute the tab: it pauses; unmute: it goes on. They open Reader: the sentence being read is underlined there.
/// They click a link: the reading stops and the player goes. Closing the tab stops it too.
@MainActor
final class ListenToPageE2ETests: AereE2ETestCase {
    override func setUpWithError() throws {
        ListenToPageFeature.install()
        ListenToPage.shared.resetForTests()
        try super.setUpWithError()
        fixtureServer.registerRoute("/listen/article") { _ in .html(ListenToPageFixtures.article()) }
        fixtureServer.registerRoute("/listen/other") { _ in .html(ListenToPageFixtures.other) }
        fixtureServer.registerRoute("/listen/french") { _ in .html(ListenToPageFixtures.french) }
        fixtureServer.registerRoute("/listen/empty") { _ in .html(ListenToPageFixtures.empty) }
        fixtureServer.registerRoute("/listen/wall") { _ in .html(ListenToPageFixtures.long(paragraphs: 3, wall: true)) }
        let long = ListenToPageFixtures.long(paragraphs: 2_300)
        fixtureServer.registerRoute("/listen/long") { _ in .html(long) }
    }

    override func tearDownWithError() throws {
        ListenToPage.shared.resetForTests()
        try super.tearDownWithError()
    }

    // MARK: Helpers

    var listen: ListenToPage { ListenToPage.shared }

    var synth: RecordingListenSynthesizer {
        get throws { try XCTUnwrap(listen.recordingSynthesizer, "Tests use the recording synthesizer") }
    }

    func spokenTexts() throws -> [String] { try synth.spoken.map(\.text) }

    /// Waits for the `count`-th utterance (1-based) to be handed to the synthesizer.
    @discardableResult
    func waitForUtterance(_ count: Int, timeout: TimeInterval = 8) async throws -> ListenUtterance? {
        let synth = try synth
        _ = await waitUntil(timeout: timeout) { synth.spoken.count >= count }
        return synth.spoken.count >= count ? synth.spoken[count - 1] : nil
    }

    /// Finishes the current utterance and waits for the next one (or for the session to end).
    func finishAndWait() async throws {
        let synth = try synth
        let before = synth.spoken.count
        XCTAssertTrue(synth.finishCurrent(), "An utterance was being spoken")
        _ = await waitUntil(timeout: 3) { synth.spoken.count > before || self.listen.status == .idle }
    }

    /// Real mouse click on a view's centre, after checking the click lands on it.
    func click(_ identifier: String, in window: NSWindow, file: StaticString = #filePath, line: UInt = #line) throws {
        window.layoutIfNeeded()
        let view = try XCTUnwrap(driver.findView(identifier: identifier, in: window), "Missing \(identifier)", file: file, line: line)
        let point = view.convert(NSPoint(x: view.bounds.midX, y: view.bounds.midY), to: nil)
        let root = try XCTUnwrap(window.contentView, file: file, line: line)
        let hit = root.hitTest(root.superview?.convert(point, from: nil) ?? point)
        XCTAssertTrue(hit === view || hit?.isDescendant(of: view) == true,
                      "The click lands on \(identifier) (hit \(String(describing: hit)))", file: file, line: line)
        driver.clickInWindow(at: point, in: window)
    }

    /// Clicks the Reader button once the sidebar shows it: that happens a moment after the tab says Reader is available.
    func clickReader(in window: NSWindow, file: StaticString = #filePath, line: UInt = #line) async throws {
        let shown = await waitUntil { self.driver.findView(identifier: "aere.readerModeButton", in: window)?.isHidden == false }
        XCTAssertTrue(shown, "The Reader button shows", file: file, line: line)
        try click("aere.readerModeButton", in: window, file: file, line: line)
    }

    func player(in window: NSWindow) -> ListenPlayerView? {
        driver.findView(identifier: ListenPlayerView.identifier, in: window) as? ListenPlayerView
    }

    /// Opens the article and starts Listen from the page's right-click menu.
    func listenFromPageMenu(_ path: String = "/listen/article") async throws -> BrowserTabHandle {
        let browser = try browser
        let tab = try await openTabAndWait(fixtureURL(path))
        _ = await waitUntil(timeout: 5) { tab.state.pageLanguage != nil }
        let menu = try pageMenu(for: tab, in: browser)
        XCTAssertNotNil(menu.item(withIdentifier: "aere.menu.listenToPage"), "The page menu offers Listen to Page")
        try choosePageMenuItem("aere.menu.listenToPage", for: tab, in: browser)
        let first = try await waitForUtterance(1)
        XCTAssertNotNil(first, "Listening starts")
        return tab
    }

    // MARK: Scenarios

    /// Right-click → Listen to Page reads the article in order, sentence by sentence, and none of the furniture; the
    /// player shows while it reads and goes when the article ends.
    func testPageMenuReadsTheArticleInOrderAndNoFurniture() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let tab = try await listenFromPageMenu()
        XCTAssertEqual(listen.speakingTabID, tab.id, "The speaking tab is observable")
        XCTAssertEqual(listen.status, .playing)
        let shown = try XCTUnwrap(player(in: window), "The player card shows")
        XCTAssertEqual(shown.accessibilityValue() as? String, "playing")
        saveSnapshot(window: window, "listen-player-light")

        // One utterance at a time: the next sentence goes to the synthesizer only when the current one finished.
        XCTAssertEqual(try synth.spoken.count, 1)
        var guardCount = 0
        while listen.status != .idle, guardCount < 40 {
            try await finishAndWait()
            guardCount += 1
        }
        let spoken = try spokenTexts()
        XCTAssertEqual(spoken, ListenToPageFixtures.expectedSentences, "The article, in order")
        for marker in ListenToPageFixtures.furnitureMarkers {
            XCTAssertFalse(spoken.contains { $0.contains(marker) }, "\(marker) is never read")
        }
        let utterance = try XCTUnwrap(try synth.spoken.first)
        XCTAssertEqual(utterance.language, "en", "The page's language")
        XCTAssertEqual(utterance.voiceIdentifier, "test.voice.en-US.ava", "An English voice")
        XCTAssertEqual(utterance.speed, 1)
        XCTAssertEqual(listen.lastStopReason, .finished)
        XCTAssertNil(listen.speakingTabID)
        XCTAssertNil(player(in: window), "The player goes when the article ends")
        let metrics = try XCTUnwrap(listen.lastStartMetrics)
        print("LISTEN-METRIC fixture article: \(metrics.sentences) sentences, \(metrics.characters) chars, main thread "
              + String(format: "%.2f", metrics.mainThreadMilliseconds) + " ms, first utterance after "
              + String(format: "%.1f", metrics.totalMilliseconds) + " ms")
    }

    /// The player's buttons with real clicks: pause / play, next / previous paragraph, speed and voice (each on the
    /// next utterance, the current sentence starting again), close.
    func testPlayerButtonsPauseSkipSpeedVoiceAndClose() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Dark"])
        _ = try await listenFromPageMenu()
        let synth = try synth
        let expected = ListenToPageFixtures.expectedSentences
        saveSnapshot(window: window, "listen-player-dark")

        try click("aere.listenPlayPause", in: window)
        XCTAssertEqual(listen.status, .paused)
        XCTAssertEqual(synth.events.last, .pause, "Pause stops at the next word")
        let shownPaused = await waitUntil { self.player(in: window)?.accessibilityValue() as? String == "paused" }
        XCTAssertTrue(shownPaused, "The player says paused")
        XCTAssertEqual(try XCTUnwrap(driver.findView(identifier: "aere.listenPlayPause", in: window) as? ScribbleIconButton).glyph, .play)
        XCTAssertFalse(synth.finishCurrent(), "Nothing finishes while paused")
        try click("aere.listenPlayPause", in: window)
        XCTAssertEqual(listen.status, .playing)
        XCTAssertEqual(synth.events.last, .resume, "Play resumes the same utterance")
        XCTAssertEqual(synth.spoken.count, 1)

        try await finishAndWait()  // title → p1 s1
        XCTAssertEqual(synth.spoken.last?.text, expected[1])
        try click("aere.listenForward", in: window)  // → p2
        _ = await waitUntil { synth.spoken.last?.text == expected[3] }
        XCTAssertEqual(synth.spoken.last?.text, expected[3], "Next paragraph starts at its first sentence")
        try click("aere.listenForward", in: window)  // → heading
        try click("aere.listenForward", in: window)  // → p3
        XCTAssertEqual(synth.spoken.last?.text, expected[6])
        try click("aere.listenBack", in: window)  // → heading
        XCTAssertEqual(synth.spoken.last?.text, expected[5], "Back goes to the previous paragraph")

        let countBeforeSpeed = synth.spoken.count
        try choose("aere.listenSpeed.1.5", inPicker: "aere.listenSpeed", in: window)
        XCTAssertEqual(synth.spoken.count, countBeforeSpeed + 1, "The current sentence starts again at the new speed")
        XCTAssertEqual(synth.spoken.last?.text, expected[5])
        XCTAssertEqual(synth.spoken.last?.speed, 1.5)
        XCTAssertEqual(synth.spoken.last?.rate ?? 0, ListenSpeed.rate(for: 1.5), accuracy: 0.0001)
        XCTAssertGreaterThan(synth.spoken.last?.rate ?? 0, ListenSpeed.rate(for: 1))
        let voiceItems = pickerItems("aere.listenVoice", in: window)
        XCTAssertEqual(voiceItems, ["aere.listenVoice.test.voice.en-US.ava", "aere.listenVoice.test.voice.en-GB.daniel"],
                       "Only voices for the page's language")
        try choose("aere.listenVoice.test.voice.en-GB.daniel", inPicker: "aere.listenVoice", in: window)
        XCTAssertEqual(synth.spoken.last?.voiceIdentifier, "test.voice.en-GB.daniel")
        try await finishAndWait()
        XCTAssertEqual(synth.spoken.last?.text, expected[6])
        XCTAssertEqual(synth.spoken.last?.speed, 1.5, "The speed holds for later sentences")
        XCTAssertEqual(synth.spoken.last?.voiceIdentifier, "test.voice.en-GB.daniel", "So does the voice")

        // Speed while paused: nothing is spoken until play, then the sentence at the new speed.
        try click("aere.listenPlayPause", in: window)
        let pausedCount = synth.spoken.count
        try choose("aere.listenSpeed.0.75", inPicker: "aere.listenSpeed", in: window)
        XCTAssertEqual(synth.spoken.count, pausedCount, "A paused player stays quiet")
        try click("aere.listenPlayPause", in: window)
        XCTAssertEqual(synth.spoken.last?.speed, 0.75)
        XCTAssertEqual(synth.spoken.last?.text, expected[6])

        // Forward on the last paragraph does nothing (the button is off).
        try click("aere.listenForward", in: window)  // item
        try click("aere.listenForward", in: window)  // p4
        XCTAssertEqual(synth.spoken.last?.text, expected[9])
        let forward = try XCTUnwrap(driver.findView(identifier: "aere.listenForward", in: window) as? NSButton)
        let off = await waitUntil { !forward.isEnabled }
        XCTAssertTrue(off, "No next paragraph after the last")
        XCTAssertFalse(listen.canSkipForward)

        try click("aere.listenClose", in: window)
        XCTAssertEqual(listen.status, .idle)
        XCTAssertEqual(listen.lastStopReason, .closed)
        XCTAssertEqual(synth.events.last, .stop)
        XCTAssertNil(player(in: window))
    }

    /// It follows the page: switching tabs keeps it reading; muting the tab (sidebar row menu) pauses and unmuting
    /// resumes; a click on a link stops it; closing the tab with ⌘W stops it.
    func testFollowsThePageAcrossTabSwitchMuteNavigationAndClose() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        let tab = try await listenFromPageMenu()
        let synth = try synth

        // Another tab in front: still reading the first one.
        let other = try await openTabAndWait(fixtureURL("/listen/other"))
        XCTAssertEqual(browser.selectedTabID, other.id)
        XCTAssertEqual(listen.speakingTabID, tab.id, "The speaking tab is still the article")
        XCTAssertEqual(listen.status, .playing)
        try await finishAndWait()
        XCTAssertEqual(synth.spoken.last?.text, ListenToPageFixtures.expectedSentences[1], "It keeps reading")
        XCTAssertNotNil(player(in: window), "The player stays while another tab is shown")
        let otherMenu = try pageMenu(for: other, in: browser)
        XCTAssertNotNil(otherMenu.item(withIdentifier: "aere.menu.listenToPage"), "Another page offers its own Listen")
        XCTAssertNil(otherMenu.item(withIdentifier: "aere.menu.stopListening"))

        // Mute the reading tab from its sidebar row: pauses; unmute: resumes the same utterance.
        try chooseMenuItem("aere.menu.muteTab", for: .item(tab.id), in: browser)
        let paused = await waitUntil { self.listen.status == .paused }
        XCTAssertTrue(paused, "Muting the tab pauses")
        XCTAssertTrue(listen.isPausedByMute)
        XCTAssertEqual(synth.events.last, .pause)
        try chooseMenuItem("aere.menu.muteTab", for: .item(tab.id), in: browser)
        let resumed = await waitUntil { self.listen.status == .playing }
        XCTAssertTrue(resumed, "Unmuting resumes")
        XCTAssertEqual(synth.events.last, .resume)

        // Back on the article: its menu says Pause / Stop Listening. A real click on a link navigates: it stops.
        browser.selectTab(id: tab.id)
        let menu = try pageMenu(for: tab, in: browser)
        XCTAssertNotNil(menu.item(withIdentifier: "aere.menu.pauseListening"))
        XCTAssertNotNil(menu.item(withIdentifier: "aere.menu.stopListening"))
        XCTAssertNil(menu.item(withIdentifier: "aere.menu.listenToPage"))
        let clicked = try await clickElement("#next", in: webView(of: tab))
        XCTAssertTrue(clicked)
        let stopped = await waitUntil(timeout: 8) { self.listen.status == .idle }
        XCTAssertTrue(stopped, "Navigating the tab stops Listen")
        XCTAssertEqual(listen.lastStopReason, .navigated)
        XCTAssertNil(player(in: window), "The player closes")

        // Listen to the new page, then close the tab with ⌘W: it stops.
        _ = await waitForLoad(of: tab, title: "Another story")
        let before = synth.spoken.count
        XCTAssertTrue(ListenToPage.perform(in: browser), "Listen via the Command Bar / menu entry point")
        _ = try await waitForUtterance(before + 1)
        XCTAssertEqual(listen.speakingTabID, tab.id)
        XCTAssertTrue(driver.sendKeyEquivalent(characters: "w", modifierFlags: .command, keyCode: 13, in: window))
        let closed = await waitUntil(timeout: 3) { self.listen.status == .idle }
        XCTAssertTrue(closed, "Closing the tab stops Listen")
        XCTAssertEqual(listen.lastStopReason, .tabClosed)
        XCTAssertNil(player(in: window))
    }

    /// Reader: a real click on the pill's Reader button, then on the card's Listen button reads the card's own text;
    /// the sentence being read is underlined in the card and moves with the reading; Listen there pauses.
    func testReaderCardListenButtonMarksTheSentenceBeingRead() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let tab = try await openTabAndWait(fixtureURL("/listen/article"))
        let readable = await waitUntil { tab.state.isReaderAvailable }
        XCTAssertTrue(readable)
        try await clickReader(in: window)
        let shown = await waitUntil { self.driver.findView(identifier: "aere.readerOverlay", in: window) != nil }
        XCTAssertTrue(shown, "Reader opens")
        let card = try XCTUnwrap(driver.findView(identifier: "aere.readerOverlay", in: window) as? ReaderCard)
        XCTAssertFalse(card.textView.string.contains("COOKIEBAR"))

        try click("aere.readerListenButton", in: window)
        let first = try await waitForUtterance(1)
        XCTAssertEqual(first?.text, ListenToPageFixtures.title)
        XCTAssertNil(card.markedRange, "The title isn't in the card's text: nothing marked")
        XCTAssertNotNil(player(in: window), "The player shows over the Reader card")
        let text = card.textView.string as NSString
        for index in 1...4 {
            try await finishAndWait()
            let sentence = ListenToPageFixtures.expectedSentences[index]
            let moved = await waitUntil { card.markedRange.map { text.substring(with: $0) } == sentence }
            XCTAssertTrue(moved, "The card marks “\(sentence)” (marked: \(card.markedRange.map { text.substring(with: $0) } ?? "nil"))")
            let range = try XCTUnwrap(card.markedRange)
            let underline = card.textView.textStorage?.attribute(.underlineStyle, at: range.location, effectiveRange: nil) as? Int
            XCTAssertEqual(underline, NSUnderlineStyle.thick.rawValue)
        }
        // Only one sentence is marked at a time.
        var underlined = 0
        card.textView.textStorage?.enumerateAttribute(.underlineStyle, in: NSRange(location: 0, length: text.length)) { value, _, _ in
            if value != nil { underlined += 1 }
        }
        XCTAssertEqual(underlined, 1)
        saveSnapshot(window: window, "listen-reader-mark")

        // The card's Listen button now pauses (the page is being read), and the player's play resumes it.
        try click("aere.readerListenButton", in: window)
        XCTAssertEqual(listen.status, .paused)
        try click("aere.listenPlayPause", in: window)
        XCTAssertEqual(listen.status, .playing, "The player sits above the Reader card and takes the click")
        XCTAssertNotNil(driver.findView(identifier: "aere.readerOverlay", in: window), "A click on the player keeps Reader open")
        try click("aere.listenClose", in: window)
        let cleared = await waitUntil { card.markedRange == nil }
        XCTAssertTrue(cleared, "Stopping clears the mark")
    }

    /// Edges: an incognito window reads (nothing stored), a French page uses French voices, Peek reads the peeked page
    /// and closing the Peek stops it, an Easel has nothing to read, a page without prose says so, starting a second
    /// page replaces the first at once (no stray sentence of the first), a page without punctuation is cut into short
    /// utterances.
    func testIncognitoFrenchPeekEaselEmptyRapidRepeatsAndUnpunctuatedText() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        let synth = try synth

        try await scenario("French page: French voices, French language") {
            let tab = try await openTabAndWait(fixtureURL("/listen/french"))
            let detected = await waitUntil(timeout: 8) { tab.state.pageLanguage == "fr" }
            XCTAssertTrue(detected, "The translation detector knows the page is French (\(tab.state.pageLanguage ?? "nil"))")
            XCTAssertTrue(ListenToPage.perform(in: browser))
            let first = try await waitForUtterance(synth.spoken.count + 1)
            XCTAssertEqual(first?.language, "fr")
            XCTAssertEqual(first?.voiceIdentifier, "test.voice.fr-FR.amelie")
            XCTAssertEqual(pickerItems("aere.listenVoice", in: window),
                           ["aere.listenVoice.test.voice.fr-FR.amelie", "aere.listenVoice.test.voice.fr-CA.thomas"])
            XCTAssertFalse(synth.spoken.contains { $0.text.contains("NAVTEXT") })
            listen.stop()
        }

        try await scenario("Rapid repeats: a second page replaces the first, toggles while preparing do nothing") {
            let a = try await openTabAndWait(fixtureURL("/listen/article"))
            let b = try await openTabAndWait(fixtureURL("/listen/other"))
            let start = synth.spoken.count
            browser.selectTab(id: a.id)
            XCTAssertTrue(ListenToPage.perform(in: browser))
            XCTAssertTrue(ListenToPage.perform(in: browser), "A second press while preparing")
            browser.selectTab(id: b.id)
            XCTAssertTrue(ListenToPage.perform(in: browser))
            _ = try await waitForUtterance(start + 1)
            try await Task.sleep(for: .milliseconds(400))
            let spoken = synth.spoken.dropFirst(start).map(\.text)
            XCTAssertEqual(spoken, ["Another story"], "Only the second page is read")
            XCTAssertEqual(listen.speakingTabID, b.id)
            XCTAssertEqual(driver.findViews(identifier: ListenPlayerView.identifier, in: window).count, 1, "One player")
            listen.stop()
        }

        try await scenario("A page with no prose: a notice, no session") {
            let start = synth.spoken.count
            _ = try await openTabAndWait(fixtureURL("/listen/empty"))
            XCTAssertTrue(ListenToPage.perform(in: browser))
            let ended = await waitUntil(timeout: 5) { self.listen.lastStopReason == .nothingToRead }
            XCTAssertTrue(ended)
            XCTAssertEqual(synth.spoken.count, start, "Nothing is spoken (never the typed form value)")
            XCTAssertNil(player(in: window))
        }

        try await scenario("No punctuation: cut at word boundaries into short utterances") {
            let start = synth.spoken.count
            _ = try await openTabAndWait(fixtureURL("/listen/wall"))
            XCTAssertTrue(ListenToPage.perform(in: browser))
            _ = try await waitForUtterance(start + 1)
            let plan = try XCTUnwrap(listen.plan)
            XCTAssertTrue(plan.sentences.allSatisfy { ($0.text as NSString).length <= ListenPlan.maxSentenceLength })
            let wall = plan.sentences.filter { $0.text.hasPrefix("word") || $0.text.contains(" word") }
            XCTAssertGreaterThan(wall.count, 5, "The wall of words is several utterances")
            XCTAssertTrue(wall.allSatisfy { !$0.text.hasPrefix(" ") && !$0.text.hasSuffix(" ") })
            listen.stop()
        }

        try await scenario("Fold: reads the peeked page; closing the Fold stops") {
            let start = synth.spoken.count
            browser.showPeek(fixtureURL("/listen/article"))
            let peek = try XCTUnwrap(browser.peek)
            _ = await waitForLoad(of: peek.tab, title: ListenToPageFixtures.title)
            XCTAssertTrue(ListenToPage.perform(in: browser))
            _ = try await waitForUtterance(start + 1)
            XCTAssertEqual(listen.speakingTabID, peek.tab.id)
            XCTAssertEqual(synth.spoken.last?.text, ListenToPageFixtures.title)
            _ = driver.sendKeyEquivalent(characters: "\u{1b}", modifierFlags: [], keyCode: 53, in: window)
            let stopped = await waitUntil(timeout: 3) { self.listen.status == .idle }
            XCTAssertTrue(stopped, "Closing the Fold stops Listen")
        }

        scenario("Sketchbook selected: nothing to read") {
            _ = browser.newEasel()
            XCTAssertFalse(ListenToPage.perform(in: browser), "A Sketchbook has no page to read")
            XCTAssertNil(listen.speakingTabID)
        }

        try await scenario("Incognito: reads; closing the window stops") {
            let incognito = AereAppController.shared.openIncognitoWindow()
            let incognitoWindow = try XCTUnwrap(incognito.window)
            let tab = incognito.openTab(url: fixtureURL("/listen/article"))
            let loaded = await waitUntil(timeout: 10) { !tab.state.isLoading && tab.state.title == ListenToPageFixtures.title }
            XCTAssertTrue(loaded)
            let menu = try pageMenu(for: tab, in: incognito)
            XCTAssertNotNil(menu.item(withIdentifier: "aere.menu.listenToPage"), "Incognito pages offer Listen too")
            let start = synth.spoken.count
            try choosePageMenuItem("aere.menu.listenToPage", for: tab, in: incognito)
            _ = try await waitForUtterance(start + 1)
            let begun = await waitUntil { self.listen.speakingTabID == tab.id && self.listen.status == .playing }
            XCTAssertTrue(begun)
            XCTAssertNotNil(player(in: incognitoWindow), "The player is in the incognito window")
            XCTAssertNil(player(in: window), "Not in the other window")
            incognitoWindow.close()
            let stopped = await waitUntil(timeout: 3) { self.listen.status == .idle }
            XCTAssertTrue(stopped, "Closing the window stops Listen")
        }
    }

    /// A 200 KB article (2,300 paragraphs, past the 200,000-character cap): planned off the main thread, so the main thread never stalls while it
    /// starts; only one utterance is queued at a time.
    func testLongArticleStartsWithoutStallingTheMainThread() async throws {
        relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        _ = try await openTabAndWait(fixtureURL("/listen/long"), timeout: 20)
        let synth = try synth
        let heartbeat = MainThreadHeartbeat()
        let probe = Timer.scheduledTimer(withTimeInterval: 0.005, repeats: true) { _ in
            MainActor.assumeIsolated { heartbeat.beat() }
        }
        RunLoop.main.add(probe, forMode: .common)
        let started = ContinuousClock.now
        XCTAssertTrue(ListenToPage.perform(in: browser))
        _ = try await waitForUtterance(1, timeout: 20)
        let elapsed = ContinuousClock.now - started
        probe.invalidate()
        let plan = try XCTUnwrap(listen.plan)
        let metrics = try XCTUnwrap(listen.lastStartMetrics)
        let gaps = heartbeat.gaps
        let worst = gaps.max() ?? 0
        print("LISTEN-METRIC 200KB: \(plan.sentences.count) sentences, \(plan.characterCount) chars, capped \(plan.wasCapped), "
              + "first utterance after \(String(format: "%.0f", Double(elapsed.components.attoseconds) / 1e15 + Double(elapsed.components.seconds) * 1000)) ms, "
              + "Listen's main-thread work \(String(format: "%.2f", metrics.mainThreadMilliseconds)) ms, "
              + "longest main-thread gap \(String(format: "%.1f", worst)) ms over \(gaps.count) probes")
        XCTAssertGreaterThanOrEqual(plan.sentences.count, 4_000, "Two sentences per paragraph")
        XCTAssertTrue(plan.wasCapped, "A page past 200,000 characters is read up to the cap")
        XCTAssertLessThanOrEqual(plan.characterCount, AIPageTextExtraction.maxCharacters)
        XCTAssertEqual(synth.spoken.count, 1, "One utterance queued, not thousands")
        XCTAssertLessThan(metrics.mainThreadMilliseconds, 30, "Listen's own main-thread work is small")
        XCTAssertLessThan(worst, 250, "The main thread never stalls for long while a 200 KB article starts")
        listen.stop()
    }
}

/// Records the time between main-thread timer fires (a stall shows as a long gap).
@MainActor
private final class MainThreadHeartbeat {
    private(set) var gaps: [Double] = []
    private var last = ContinuousClock.now

    func beat() {
        let now = ContinuousClock.now
        let gap = now - last
        gaps.append(Double(gap.components.seconds) * 1000 + Double(gap.components.attoseconds) / 1e15)
        last = now
    }
}
