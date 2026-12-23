@testable import Aere_Browser
import AppKit
import Foundation
import WebKit
import XCTest

/// Onboarding and import (M8): when it shows, skip / Escape, scenes, Reduce Motion, keyboard-only tour, importers per browser against generated fixtures (never real browser data), Customize, launch URL, replay.
@MainActor
final class OnboardingE2ETests: AereE2ETestCase {
    // MARK: Tests

    /// Not shown by default but with the flag, the first-launch flag persists across a relaunch, Skip and Escape open the browser.
    ///
    /// Merged from: OnboardingSmokeE2ETests.testNotShownUnderTestsByDefaultButShownWithFlag, OnboardingSmokeE2ETests.testFirstLaunchFlagPersistsAcrossRelaunch, OnboardingSmokeE2ETests.testSkipButtonAndEscapeOpenTheBrowser.
    func testFirstLaunchRulesPersistenceSkipAndEscape() async throws {
        try scenario("OnboardingSmokeE2ETests.testNotShownUnderTestsByDefaultButShownWithFlag") {
            defer { try? self.removeFakeBrowserHomes() }
            try self.ob_NotShownUnderTestsByDefaultButShownWithFlag()
        }
        try await scenario("OnboardingSmokeE2ETests.testFirstLaunchFlagPersistsAcrossRelaunch") {
            try self.resetScenarioState()
            defer { try? self.removeFakeBrowserHomes() }
            try await self.ob_FirstLaunchFlagPersistsAcrossRelaunch()
        }
        try await scenario("OnboardingSmokeE2ETests.testSkipButtonAndEscapeOpenTheBrowser") {
            try self.resetScenarioState()
            defer { try? self.removeFakeBrowserHomes() }
            try await self.ob_SkipButtonAndEscapeOpenTheBrowser()
        }
    }

    /// Next / Back reach every scene, Reduce Motion shows finished frames, keyboard-only tour.
    ///
    /// Merged from: OnboardingSmokeE2ETests.testNextAndBackReachEveryScene, OnboardingSmokeE2ETests.testReduceMotionShowsFinishedFrames, OnboardingSmokeE2ETests.testKeyboardOnlyTour.
    /// Guards lessons: #72.
    func testTourScenesReduceMotionAndKeyboardOnly() async throws {
        try scenario("OnboardingSmokeE2ETests.testNextAndBackReachEveryScene") {
            defer { try? self.removeFakeBrowserHomes() }
            try self.ob_NextAndBackReachEveryScene()
        }
        try scenario("OnboardingSmokeE2ETests.testReduceMotionShowsFinishedFrames") {
            try self.resetScenarioState()
            defer { try? self.removeFakeBrowserHomes() }
            try self.ob_ReduceMotionShowsFinishedFrames()
        }
        try scenario("OnboardingSmokeE2ETests.testKeyboardOnlyTour (#72)") {
            try self.resetScenarioState()
            defer { try? self.removeFakeBrowserHomes() }
            try self.ob_KeyboardOnlyTour()
        }
    }

    /// Only present browsers are detected; Chrome bookmarks, history and profiles; Firefox places.
    ///
    /// Merged from: OnboardingSmokeE2ETests.testDetectsOnlyTheBrowsersThatArePresent, OnboardingSmokeE2ETests.testImportChromeBookmarksHistoryAndProfiles, OnboardingSmokeE2ETests.testImportFirefoxPlaces.
    /// Guards lessons: #105.
    func testImportersDetectChromeAndFirefox() async throws {
        try await scenario("OnboardingSmokeE2ETests.testDetectsOnlyTheBrowsersThatArePresent (#105)") {
            defer { try? self.removeFakeBrowserHomes() }
            try await self.ob_DetectsOnlyTheBrowsersThatArePresent()
        }
        try await scenario("OnboardingSmokeE2ETests.testImportChromeBookmarksHistoryAndProfiles") {
            try self.resetScenarioState()
            defer { try? self.removeFakeBrowserHomes() }
            try await self.ob_ImportChromeBookmarksHistoryAndProfiles()
        }
        try await scenario("OnboardingSmokeE2ETests.testImportFirefoxPlaces") {
            try self.resetScenarioState()
            defer { try? self.removeFakeBrowserHomes() }
            try await self.ob_ImportFirefoxPlaces()
        }
    }

    /// Safari and the Full Disk Access card, Arc Spaces and pinned tabs, Netscape bookmarks file, malformed and empty profiles.
    ///
    /// Merged from: OnboardingSmokeE2ETests.testImportSafariAndFullDiskAccessCard, OnboardingSmokeE2ETests.testImportArcSpacesAndPinnedTabs, OnboardingSmokeE2ETests.testImportNetscapeBookmarksFile, OnboardingSmokeE2ETests.testMalformedAndEmptyProfilesFailGracefully.
    func testImportersSafariArcBookmarksFileAndMalformedProfiles() async throws {
        try await scenario("OnboardingSmokeE2ETests.testImportSafariAndFullDiskAccessCard") {
            defer { try? self.removeFakeBrowserHomes() }
            try await self.ob_ImportSafariAndFullDiskAccessCard()
        }
        try await scenario("OnboardingSmokeE2ETests.testImportArcSpacesAndPinnedTabs") {
            try self.resetScenarioState()
            defer { try? self.removeFakeBrowserHomes() }
            try await self.ob_ImportArcSpacesAndPinnedTabs()
        }
        try await scenario("OnboardingSmokeE2ETests.testImportNetscapeBookmarksFile") {
            try self.resetScenarioState()
            defer { try? self.removeFakeBrowserHomes() }
            try await self.ob_ImportNetscapeBookmarksFile()
        }
        try await scenario("OnboardingSmokeE2ETests.testMalformedAndEmptyProfilesFailGracefully") {
            try self.resetScenarioState()
            defer { try? self.removeFakeBrowserHomes() }
            try await self.ob_MalformedAndEmptyProfilesFailGracefully()
        }
    }

    /// Customize applies live and persists, Always Reduce Motion, launch URL opens after finishing, replay from the Command Bar and Settings.
    ///
    /// Merged from: OnboardingSmokeE2ETests.testCustomizeAppliesLiveAndPersists, OnboardingSmokeE2ETests.testAlwaysReduceMotionToggleTakesEffectAndPersists (now the search-suggestions switch, #1410), OnboardingSmokeE2ETests.testLaunchURLOpensAfterFinishing, OnboardingSmokeE2ETests.testReplayFromCommandBarAndSettings.
    func testCustomizeAlwaysReduceMotionLaunchURLAndReplay() async throws {
        try await scenario("OnboardingSmokeE2ETests.testCustomizeAppliesLiveAndPersists") {
            defer { try? self.removeFakeBrowserHomes() }
            try await self.ob_CustomizeAppliesLiveAndPersists()
        }
        try scenario("Onboarding.searchSuggestionsSwitchAndPrivacyNotes (#1410)") {
            try self.resetScenarioState()
            defer { try? self.removeFakeBrowserHomes() }
            try self.ob_SearchSuggestionsSwitchAndPrivacyNotes()
        }
        try await scenario("OnboardingSmokeE2ETests.testLaunchURLOpensAfterFinishing") {
            try self.resetScenarioState()
            defer { try? self.removeFakeBrowserHomes() }
            try await self.ob_LaunchURLOpensAfterFinishing()
        }
        try await scenario("OnboardingSmokeE2ETests.testReplayFromCommandBarAndSettings") {
            try self.resetScenarioState()
            defer { try? self.removeFakeBrowserHomes() }
            try await self.ob_ReplayFromCommandBarAndSettings()
        }
    }

    /// (Learn Aere, 2026-12-21) Cue's card on the last page: Maybe Later puts it away for good and the setup ends as before;
    /// Show Me ends the setup and starts the five quick moves over the person's own window.
    func testTheLastPageOffersTheFiveQuickMovesOnce() async throws {
        defer { try? removeFakeBrowserHomes() }
        func lastPage() throws -> (OnboardingWindowController, NSWindow) {
            let controller = try launchOnboarding(), window = try onboardingWindow(controller)
            settle(controller)
            for scene in controller.tourScenes.dropFirst() {
                XCTAssertFalse(controller.rootView.cue.isShowing, "Not before the last page (\(scene.id))")
                press("aere.onboarding.nextButton", in: window)
                settle(controller)
            }
            XCTAssertEqual(controller.timeline.scene, .done)
            window.layoutIfNeeded()
            return (controller, window)
        }

        var (controller, window) = try lastPage()
        let cue = controller.rootView.cue
        XCTAssertEqual(cue.card?.title, "Five quick moves?")
        XCTAssertTrue(cue.bounds.contains(cue.paperFrame), "\(cue.paperFrame) in \(cue.bounds)")
        XCTAssertFalse(cue.paperFrame.intersects(cue.convert(controller.bar.bounds, from: controller.bar)), "Never over Start Browsing")
        saveSnapshot(window: window, "learn-onboarding-hello")
        press("aere.cueCard.other", in: window)
        let gone = await waitUntil { !cue.isShowing }
        XCTAssertTrue(gone)
        settle(controller)
        XCTAssertFalse(cue.isShowing, "Asked once")
        press("aere.onboarding.nextButton", in: window)
        _ = try await completeExit(controller)
        XCTAssertFalse(controller.wantsFiveMoves)
        XCTAssertFalse(app.browserControllers.contains { $0.workspace.isPractice })

        (controller, window) = try lastPage()
        press("aere.cueCard.go", in: window)
        _ = try await completeExit(controller)
        let started = await waitUntil { self.app.browserControllers.contains { $0.workspace.isPractice } }
        XCTAssertTrue(started, "Show Me starts the five moves")
        XCTAssertEqual(app.browserControllers.count { !$0.workspace.isPractice }, 1, "Their own window is there too")
    }

    /// Runs every old class's teardown once more: a failed assertion aborts the test before the scenario's `defer`.
    override func tearDownWithError() throws {
        try? removeFakeBrowserHomes()
        try super.tearDownWithError()
    }

    // MARK: Per-scenario setup / teardown (the old classes' overrides)

    private func removeFakeBrowserHomes() throws {
        fakeHomes.forEach { $0.remove() }
        fakeHomes = []
    }

    // MARK: - From OnboardingSmokeE2ETests

    // (M8) First-run onboarding: when it shows, the motion graphic and its controls, importing from other
    // browsers (generated fake profiles only, never the real ~/Library), Customize, Settings, and handing over to
    // the browser window. Snapshots: /tmp/aere-e2e-snapshots/m8-*.png (Light appearance).

    /// Every fake home a test made: a test may make more than one, and each is removed (#105).
    private var fakeHomes: [FakeBrowserHome] = []

    private func makeHome(_ build: (FakeBrowserHome) throws -> Void) throws -> FakeBrowserHome {
        let home = try FakeBrowserHome.make()
        fakeHomes.append(home)
        try build(home)
        return home
    }

    // MARK: When it shows

    private func ob_NotShownUnderTestsByDefaultButShownWithFlag() throws {
        // setUp's plain session: straight to the browser.
        XCTAssertNil(onboarding)
        XCTAssertNotNil(driver.mainWindow())
        XCTAssertNil(driver.window(identifier: "aere.onboardingWindow"))

        let controller = try launchOnboarding()
        XCTAssertFalse(controller.isReplay)
        XCTAssertNil(driver.mainWindow(), "No browser window while first-run onboarding is up")
        XCTAssertEqual(controller.timeline.scene, .welcome)

        // --skip-onboarding wins over everything.
        relaunchSession(storageID: nil, arguments: ["--show-onboarding", "--skip-onboarding"])
        XCTAssertNil(onboarding)
        XCTAssertNotNil(driver.mainWindow())
    }

    private func ob_FirstLaunchFlagPersistsAcrossRelaunch() async throws {
        let storage = UUID()
        // A fresh install (no database yet) with the real first-launch rule.
        relaunchSession(storageID: storage, arguments: ["--onboarding-if-needed", "--onboarding-manual-clock"])
        var controller = try XCTUnwrap(onboarding, "Fresh install should start with onboarding")
        XCTAssertTrue(AereSettings.shared.onboardingPending)

        // Quit halfway: it comes back next launch.
        relaunchSession(storageID: storage, arguments: ["--onboarding-if-needed", "--onboarding-manual-clock"])
        controller = try XCTUnwrap(onboarding, "Interrupted onboarding should show again")

        controller.skip()
        _ = try await completeExit(controller)
        XCTAssertTrue(AereSettings.shared.onboardingCompleted)
        XCTAssertFalse(AereSettings.shared.onboardingPending)

        relaunchSession(storageID: storage, arguments: ["--onboarding-if-needed", "--onboarding-manual-clock"])
        XCTAssertNil(onboarding, "Finished onboarding must not show again")
        XCTAssertNotNil(driver.mainWindow())

        // An existing user (database from before, never saw onboarding) isn't interrupted either.
        let existing = UUID()
        relaunchSession(storageID: existing, arguments: ["--skip-onboarding"])
        relaunchSession(storageID: existing, arguments: ["--onboarding-if-needed"])
        XCTAssertNil(onboarding)
    }

    // MARK: Controls

    private func ob_SkipButtonAndEscapeOpenTheBrowser() async throws {
        var controller = try launchOnboarding()
        var window = try onboardingWindow(controller)
        press("aere.onboarding.skipButton", in: window)
        XCTAssertEqual(controller.outcome, .skipped)
        controller.advance(by: 0.5)
        window.layoutIfNeeded()
        saveSnapshot(window: window, "m8-exit-flourish")
        let browser = try await completeExit(controller)
        XCTAssertNil(window.isVisible ? window : nil, "The onboarding window closes")
        XCTAssertEqual(browser.window?.frame, window.frame, "The browser window takes the onboarding window's place")
        XCTAssertTrue(AereSettings.shared.onboardingCompleted)

        controller = try launchOnboarding()
        window = try onboardingWindow(controller)
        settle(controller)
        sendKey(53, characters: "\u{1b}", to: window)
        XCTAssertEqual(controller.outcome, .skipped)
        _ = try await completeExit(controller)

        // The close light skips too.
        controller = try launchOnboarding()
        window = try onboardingWindow(controller)
        press("aere.closeWindowButton", in: window)
        XCTAssertEqual(controller.outcome, .skipped)
        _ = try await completeExit(controller)
    }

    private func ob_NextAndBackReachEveryScene() throws {
        let controller = try launchOnboarding()
        let window = try onboardingWindow(controller)
        let canvas = controller.canvas

        // The opening, part way through: the mark drawing, then the cursor writing the wordmark.
        controller.advance(by: 1.2)
        saveSnapshot(window: window, "m8-welcome-drawing")
        controller.advance(by: 2.6)
        saveSnapshot(window: window, "m8-welcome-cursor")
        controller.advance(by: 1.2)
        saveSnapshot(window: window, "m8-welcome-writing")
        settle(controller)
        saveSnapshot(window: window, "m8-scene-welcome")
        XCTAssertEqual(controller.bar.nextButton.title, "Get Started")
        XCTAssertTrue(controller.bar.backButton.isHidden)

        // (2026-12-12) The agents step is only part of the tour when its Customize toggle is on: 8 scenes here.
        XCTAssertFalse(controller.includesAgentsStep)
        XCTAssertEqual(controller.tourScenes.count, 8)
        let tour = controller.tourScenes
        for scene in tour.dropFirst() {
            press("aere.onboarding.nextButton", in: window)
            XCTAssertEqual(controller.timeline.scene, scene)
            if scene == .spaces {
                controller.advance(by: OnboardingTimeline.wipeDuration * 0.45)
                saveSnapshot(window: window, "m8-transition-wipe")
            }
            if scene == .peek {
                controller.advance(by: 2.4)
                saveSnapshot(window: window, "m8-peek-pop")
            }
            settle(controller)
            XCTAssertEqual(canvas.accessibilityValue() as? String, scene.id)
            XCTAssertEqual(driver.elementLabel(identifier: "aere.onboarding.progress", in: window), "Progress")
            XCTAssertEqual(driver.findView(identifier: "aere.onboarding.progress", in: window)?.accessibilityValue() as? String,
                           "\((tour.firstIndex(of: scene) ?? 0) + 1) of 8")
            XCTAssertEqual(controller.importPanel.isHidden, scene != .importData)
            XCTAssertEqual(controller.customizePanel.isHidden, scene != .customize)
            saveSnapshot(window: window, "m8-scene-\(scene.id)")
        }
        XCTAssertEqual(controller.bar.nextButton.title, "Start Browsing")

        // Back walks the other way (the wipe runs mirrored).
        press("aere.onboarding.backButton", in: window)
        XCTAssertEqual(controller.timeline.scene, .customize)
        XCTAssertEqual(controller.timeline.transition?.forward, false)
        // Arrow keys and Return move too.
        settle(controller)
        sendKey(123, characters: "\u{F702}", to: window)
        XCTAssertEqual(controller.timeline.scene, .importData)
        settle(controller)
        sendKey(124, characters: "\u{F703}", to: window)
        XCTAssertEqual(controller.timeline.scene, .customize)
        settle(controller)
        sendKey(36, characters: "\r", to: window)
        XCTAssertEqual(controller.timeline.scene, .done)
        XCTAssertEqual(controller.timeline.visited.count, tour.count)
    }

    private func ob_ReduceMotionShowsFinishedFrames() throws {
        let controller = try launchOnboarding(extraArguments: ["--reduce-motion"])
        let window = try onboardingWindow(controller)
        XCTAssertTrue(controller.timeline.reduceMotion)
        // At time zero the scene is already finished, and it doesn't change while time passes.
        XCTAssertEqual(controller.timeline.localTime, OnboardingScene.welcome.introDuration)
        XCTAssertFalse(controller.timeline.isAnimating)
        window.layoutIfNeeded()
        controller.canvas.display()
        let first = try XCTUnwrap(driver.captureBitmap(for: controller.canvas))
        controller.advance(by: 3.3)
        controller.canvas.display()
        let later = try XCTUnwrap(driver.captureBitmap(for: controller.canvas))
        XCTAssertEqual(first.tiffRepresentation, later.tiffRepresentation, "Reduce Motion frames must be still")
        // The finished frame has the wordmark's caret (the one red accent). Sampled once a point: every 2nd pixel at
        // 2x, every pixel at 1x (on a 1x screen the caret is under 2 px wide and every 2nd column can miss it).
        let accent = AereTheme.Swatch.accent.resolved(dark: false)
        let pixelsPerPoint = max(1, Int((CGFloat(first.pixelsWide) / controller.canvas.bounds.width).rounded()))
        XCTAssertGreaterThan(countPixels(in: first, near: accent, step: pixelsPerPoint), 20)
        saveSnapshot(window: window, "m8-reduce-motion-welcome")

        // Scenes crossfade (0.3 s) instead of wiping, and the panels appear as soon as the fade ends.
        press("aere.onboarding.nextButton", in: window)
        XCTAssertNotNil(controller.timeline.transitionProgress)
        controller.advance(by: OnboardingTimeline.fadeDuration + 0.01)
        XCTAssertNil(controller.timeline.transitionProgress)
        controller.go(to: .importData)
        controller.advance(by: OnboardingTimeline.fadeDuration + 0.01)
        XCTAssertFalse(controller.importPanel.isHidden)
    }

    private func ob_KeyboardOnlyTour() throws {
        let controller = try launchOnboarding()
        let window = try onboardingWindow(controller)
        settle(controller)
        // Return = Get Started.
        sendKey(36, characters: "\r", to: window)
        XCTAssertEqual(controller.timeline.scene, .spaces)
        settle(controller)
        // Next starts with keyboard focus; Tab walks the controls and the focused one gets the red focus loop.
        XCTAssertTrue(window.firstResponder === controller.bar.nextButton)
        XCTAssertFalse(controller.bar.nextButton.isCircled, "No focus loop until the keyboard is used")
        sendKey(48, characters: "\t", to: window)
        let focused = try XCTUnwrap(window.firstResponder as? OnboardingButton, "Tab should focus a button")
        XCTAssertFalse(focused === controller.bar.nextButton)
        XCTAssertTrue(focused.isCircled)
        let ids = Set([controller.bar.skipButton, controller.bar.backButton, controller.bar.nextButton]
            .compactMap { $0.identifier?.rawValue })
        XCTAssertTrue(ids.contains(focused.identifier?.rawValue ?? ""))
        saveSnapshot(window: window, "m8-keyboard-focus")
        // Space on a focused button presses it.
        window.makeFirstResponder(controller.bar.backButton)
        sendKey(49, characters: " ", to: window)
        XCTAssertEqual(controller.timeline.scene, .welcome)
    }

    // MARK: Import

    private func ob_DetectsOnlyTheBrowsersThatArePresent() async throws {
        let home = try makeHome { home in
            try home.addChrome()
            try home.addFirefox()
            try home.addSafari()
            try home.addArc()
        }
        let controller = try launchOnboarding(scene: "import", extraArguments: [home.launchArgument])
        let window = try onboardingWindow(controller)
        let found = await waitForDetection(controller)
        XCTAssertEqual(found.map(\.kind), [.safari, .chrome, .arc, .firefox])
        XCTAssertEqual(found.first { $0.kind == .chrome }?.profiles.map(\.name), ["Person 1", "Work"])
        XCTAssertEqual(found.first { $0.kind == .firefox }?.profiles.map(\.id), ["Profiles/abcd1234.default-release"],
                       "Absolute Firefox profile paths are ignored")
        settle(controller)
        for kind in BrowserKind.allCases {
            let tile = driver.findView(identifier: "aere.onboarding.browser.\(kind.rawValue)", in: window)
            XCTAssertEqual(tile != nil, found.contains { $0.kind == kind }, kind.rawValue)
        }
        XCTAssertNotNil(driver.findView(identifier: "aere.onboarding.privacyNote", in: window))
        let note = (driver.findView(identifier: "aere.onboarding.privacyNote", in: window) as? NSTextField)?.stringValue ?? ""
        XCTAssertTrue(note.contains("Passwords, cookies and credit cards are never imported"))
        XCTAssertTrue(note.contains("CSV"), "Says passwords can come later from a CSV file (#1410)")
        saveSnapshot(window: window, "m8-import-detected")

        // Nothing found: an empty state pointing at the file import.
        let empty = try makeHome { _ in }
        let second = try launchOnboarding(scene: "import", extraArguments: [empty.launchArgument])
        let none = await waitForDetection(second)
        XCTAssertEqual(none.count, 0)
        settle(second)
        let secondWindow = try onboardingWindow(second)
        XCTAssertFalse(try XCTUnwrap(driver.findView(identifier: "aere.onboarding.noBrowsersNote", in: secondWindow)).isHidden)
        XCTAssertTrue(second.importPanel.importButton.isHidden)
        saveSnapshot(window: secondWindow, "m8-import-none-found")
    }

    private func ob_ImportChromeBookmarksHistoryAndProfiles() async throws {
        let home = try makeHome { try $0.addChrome() }
        let controller = try launchOnboarding(scene: "import", extraArguments: [home.launchArgument],
                                              environment: ["AERE_SEARCH_URL_TEMPLATE": ""])
        let window = try onboardingWindow(controller)
        _ = await waitForDetection(controller)
        settle(controller)
        XCTAssertEqual(pickerItems("aere.onboarding.importProfilePicker", in: window),
                       ["aere.onboarding.importProfile.0", "aere.onboarding.importProfile.1"])
        press("aere.onboarding.importButton", in: window)
        let status = await waitForImport(controller)
        XCTAssertEqual(status, "Imported 4 bookmarks and 5 history entries from Chrome. Left in Chrome: 1 bookmark that isn't a web page.")
        saveSnapshot(window: window, "m8-import-chrome-done")

        let space = controller.targetSpace
        let folder = try XCTUnwrap(pinnedFolder("From Chrome", in: space))
        XCTAssertEqual(pinnedTitles(in: space, parent: folder.id), ["Aere Field Notes", "Marsupials", "Other Bookmarks"])
        let marsupials = try XCTUnwrap(pinnedFolder("Marsupials", in: space))
        XCTAssertEqual(pinnedTitles(in: space, parent: marsupials.id), ["Quokka facts", "Wombat burrows"],
                       "javascript: bookmarks are dropped")
        // Imported links are unloaded pinned tabs: no web views yet.
        XCTAssertTrue(AereAppController.shared.workspace!.items.values.filter { $0.parentID == marsupials.id }
            .allSatisfy { $0.tab == nil || $0.tab?.isLoaded == false })
        // The Chrome search engine is preselected.
        XCTAssertEqual(AereSettings.shared.searchEngine, .duckDuckGo)

        // The second Chrome profile.
        try choose("aere.onboarding.importProfile.1", inPicker: "aere.onboarding.importProfilePicker", in: window)
        press("aere.onboarding.importButton", in: window)
        let workStatus = await waitForImport(controller)
        XCTAssertEqual(workStatus, "Imported 1 bookmark from Chrome.")
        // (K4) Another profile gets its own folder, named after it (importing it again reuses that one).
        XCTAssertNil(pinnedFolder("From Chrome 2", in: space))
        let work = try XCTUnwrap(pinnedFolder("From Chrome (Work)", in: space))
        XCTAssertEqual(pinnedTitles(in: space, parent: work.id), ["Work Tracker"])
        XCTAssertEqual(pinnedTitles(in: space, parent: folder.id), ["Aere Field Notes", "Marsupials", "Other Bookmarks"])

        // History lands in the history table: the Command Bar finds it.
        let store = try XCTUnwrap(AereAppController.shared.store)
        let historyCount = await store.historyCount(profileID: space.profileID)
        XCTAssertEqual(historyCount, 5, "History has no age limit: the 120-day-old page comes over too")
        controller.skip()
        let browser = try await completeExit(controller)
        browser.showCommandBar(.newTab)
        try typeInCommandBar("bandicoot")
        let found = await waitUntilAsync(timeout: 5) {
            browser.commandBar.suggestions.contains { $0.kind == .history && $0.title == "Bandicoot burrow guide" }
        }
        XCTAssertTrue(found, "History imported from Chrome should be found by the Command Bar")
        // The address bar searches with the imported engine (no test override in this session).
        XCTAssertTrue(browser.commandBar.suggestions.contains { suggestion in
            if case .open(let url) = suggestion.action, suggestion.kind == .search { return url.host() == "duckduckgo.com" }
            return false
        })
        browser.commandBar.dismiss()
    }

    private func ob_ImportFirefoxPlaces() async throws {
        let home = try makeHome { try $0.addFirefox() }
        let controller = try launchOnboarding(scene: "import", extraArguments: [home.launchArgument])
        let window = try onboardingWindow(controller)
        _ = await waitForDetection(controller)
        settle(controller)
        XCTAssertTrue(controller.importPanel.profilePicker.isHidden, "One usable profile: no picker")
        press("aere.onboarding.importButton", in: window)
        let status = await waitForImport(controller)
        XCTAssertEqual(status, "Imported 3 bookmarks and 2 history entries from Firefox.")
        let space = controller.targetSpace
        let folder = try XCTUnwrap(pinnedFolder("From Firefox", in: space))
        XCTAssertEqual(pinnedTitles(in: space, parent: folder.id), ["Echidna spines", "Outback", "Bookmarks Menu"])
        let outback = try XCTUnwrap(pinnedFolder("Outback", in: space))
        XCTAssertEqual(pinnedTitles(in: space, parent: outback.id), ["Bilby ears"])
        let store = try XCTUnwrap(AereAppController.shared.store)
        let hits = await store.searchHistory(profileID: space.profileID, text: "echidna", limit: 5)
        XCTAssertEqual(hits.first?.title, "Echidna spines")
    }

    private func ob_ImportSafariAndFullDiskAccessCard() async throws {
        let home = try makeHome { try $0.addSafari() }
        let controller = try launchOnboarding(scene: "import", extraArguments: [home.launchArgument])
        let window = try onboardingWindow(controller)
        _ = await waitForDetection(controller)
        settle(controller)

        // Without Full Disk Access ~/Library/Safari can't even be listed.
        try home.lockSafari()
        press("aere.onboarding.importButton", in: window)
        _ = await waitForImport(controller)
        let card = try XCTUnwrap(driver.findView(identifier: "aere.onboarding.fullDiskAccessCard", in: window))
        XCTAssertFalse(card.isHidden)
        XCTAssertTrue(controller.importPanel.status.isHidden)
        saveSnapshot(window: window, "m8-import-safari-full-disk-access")
        press("aere.onboarding.openPrivacySettingsButton", in: window)
        XCTAssertEqual(controller.openedSystemURLs, [OnboardingWindowController.privacySettingsURL],
                       "Recorded, not opened, under tests")
        XCTAssertNil(pinnedFolder("From Safari", in: controller.targetSpace))

        // Access granted: Try Again imports.
        try home.unlockSafari()
        press("aere.onboarding.retryImportButton", in: window)
        let status = await waitForImport(controller)
        XCTAssertEqual(status, "Imported 3 bookmarks and 2 history entries from Safari.")
        XCTAssertTrue(card.isHidden)
        let space = controller.targetSpace
        let folder = try XCTUnwrap(pinnedFolder("From Safari", in: space))
        XCTAssertEqual(pinnedTitles(in: space, parent: folder.id), ["Wallaby Weekly", "Birds", "Bookmarks Menu"],
                       "The Reading List is not imported")
        let store = try XCTUnwrap(AereAppController.shared.store)
        let hits = await store.searchHistory(profileID: space.profileID, text: "wallaby", limit: 5)
        XCTAssertEqual(hits.first?.title, "Wallaby Weekly", "The latest visit's title wins")
    }

    private func ob_ImportArcSpacesAndPinnedTabs() async throws {
        let home = try makeHome { try $0.addArc() }
        let controller = try launchOnboarding(scene: "import", extraArguments: [home.launchArgument])
        let window = try onboardingWindow(controller)
        _ = await waitForDetection(controller)
        settle(controller)
        press("aere.onboarding.importButton", in: window)
        let status = await waitForImport(controller)
        XCTAssertEqual(status, "Imported 2 Spaces with 4 pinned tabs and 2 history entries from Arc.")
        let workspace = try XCTUnwrap(AereAppController.shared.workspace)
        let research = try XCTUnwrap(workspace.space(named: "Research"))
        let errands = try XCTUnwrap(workspace.space(named: "Errands"))
        XCTAssertEqual(pinnedTitles(in: research), ["Kangaroo Daily", "Papers"])
        let papers = try XCTUnwrap(pinnedFolder("Papers", in: research))
        XCTAssertEqual(pinnedTitles(in: research, parent: papers.id), ["Koala Paper", "Emu Paper"])
        XCTAssertEqual(pinnedTitles(in: errands), ["Groceries"])
        XCTAssertNotEqual(research.theme, errands.theme)
        saveSnapshot(window: window, "m8-import-arc-done")

        // They are in the sidebar once the browser opens.
        controller.skip()
        let browser = try await completeExit(controller)
        browser.switchToSpace(research.id)
        let browserWindow = try XCTUnwrap(browser.window)
        browserWindow.layoutIfNeeded()
        let rows = driver.dumpAccessibilityIdentifiers(in: browserWindow)
        let kangaroo = try XCTUnwrap(workspace.items.values.first { $0.title == "Kangaroo Daily" })
        XCTAssertTrue(rows.contains { $0.contains(kangaroo.id.uuidString) }, "Imported pinned tab should be in the sidebar")
        saveSnapshot(window: browserWindow, "m8-arc-space-in-sidebar")
    }

    private func ob_ImportNetscapeBookmarksFile() async throws {
        let home = try makeHome { _ in }
        let file = try home.writeBookmarksHTML()
        let controller = try launchOnboarding(scene: "import", extraArguments: [home.launchArgument])
        let window = try onboardingWindow(controller)
        _ = await waitForDetection(controller)
        settle(controller)
        var asked = false
        controller.importFileResponder = { answer in
            asked = true
            answer(file)
        }
        press("aere.onboarding.importFileButton", in: window)
        XCTAssertTrue(asked, "The open panel is answered by the test hook, never shown")
        let status = await waitForImport(controller)
        XCTAssertEqual(status, "Imported 3 bookmarks from exported-bookmarks.html. Left in exported-bookmarks.html: 1 bookmark that isn't a web page.")
        let space = controller.targetSpace
        let folder = try XCTUnwrap(pinnedFolder("Imported Bookmarks", in: space))
        XCTAssertEqual(pinnedTitles(in: space, parent: folder.id), ["Trips & Plans", "Possum <3"])
        let trips = try XCTUnwrap(pinnedFolder("Trips & Plans", in: space))
        let reef = try XCTUnwrap(AereAppController.shared.workspace?.items.values.first { $0.parentID == trips.id && $0.title == "Great Barrier Reef" })
        XCTAssertEqual(reef.url?.absoluteString, "https://reef.example/?a=1&b=2")
    }

    private func ob_MalformedAndEmptyProfilesFailGracefully() async throws {
        let home = try makeHome { home in
            try home.addMalformedBrave()
            try home.addEmptyEdge()
        }
        let controller = try launchOnboarding(scene: "import", extraArguments: [home.launchArgument])
        let window = try onboardingWindow(controller)
        let detected = await waitForDetection(controller)
        XCTAssertEqual(detected.map(\.kind), [.brave, .edge])
        settle(controller)
        press("aere.onboarding.importButton", in: window)
        var status = await waitForImport(controller)
        XCTAssertTrue(status.hasPrefix("Failed: Aere couldn't read"), status)
        XCTAssertFalse(controller.importPanel.isBusy)
        saveSnapshot(window: window, "m8-import-malformed")

        press("aere.onboarding.browser.edge", in: window)
        press("aere.onboarding.importButton", in: window)
        status = await waitForImport(controller)
        XCTAssertEqual(status, "Failed: Aere found no bookmarks or history in Edge.")
        let workspace = try XCTUnwrap(AereAppController.shared.workspace)
        XCTAssertFalse(workspace.items.values.contains { $0.title.hasPrefix("From ") }, "Nothing half-imported")
        // Onboarding carries on.
        press("aere.onboarding.nextButton", in: window)
        XCTAssertEqual(controller.timeline.scene, .customize)
    }

    // MARK: Customize

    private func ob_CustomizeAppliesLiveAndPersists() async throws {
        let storage = UUID()
        let controller = try launchOnboarding(storageID: storage, scene: "customize",
                                              environment: ["AERE_SEARCH_URL_TEMPLATE": ""])
        let window = try onboardingWindow(controller)
        settle(controller)
        let workspace = try XCTUnwrap(AereAppController.shared.workspace)
        let spaceID = controller.targetSpaceID
        XCTAssertTrue(workspace.contentBlocking.isEnabled(inSpace: spaceID))

        driver.typeText("Studio", into: try textField("aere.onboarding.spaceNameField", in: window))
        press("aere.onboarding.spaceColor.green", in: window)
        driver.typeText("Sanskrit Notes", into: try textField("aere.onboarding.profileNameField", in: window))
        press("aere.onboarding.searchEngine.duckDuckGo", in: window)
        press("aere.onboarding.contentBlockingToggle", in: window)

        XCTAssertEqual(workspace.space(spaceID)?.name, "Studio")
        XCTAssertEqual(workspace.space(spaceID)?.theme, .green)
        XCTAssertEqual(workspace.profile(workspace.space(spaceID)!.profileID)?.name, "Sanskrit Notes")
        XCTAssertEqual(AereSettings.shared.searchEngine, .duckDuckGo)
        XCTAssertTrue(workspace.spaces.allSatisfy { !workspace.contentBlocking.isEnabled(inSpace: $0.id) })
        XCTAssertEqual(controller.customizePanel.preview.accessibilityValue() as? String, "Studio, green, Sanskrit Notes, duckDuckGo")
        XCTAssertEqual(driver.findView(identifier: "aere.onboarding.spaceColor.green", in: window)?.accessibilityValue() as? String,
                       "selected")
        saveSnapshot(window: window, "m8-customize-edited")

        // The default-browser button only records a request under tests.
        press("aere.onboarding.defaultBrowserButton", in: window)
        XCTAssertEqual(controller.defaultBrowserRequests, 1)
        XCTAssertEqual(AereAppController.shared.defaultBrowserRequestCount, 1)

        press("aere.onboarding.nextButton", in: window)
        settle(controller)
        saveSnapshot(window: window, "m8-scene-done-customized")
        press("aere.onboarding.nextButton", in: window)
        XCTAssertEqual(controller.outcome, .finished)
        controller.advance(by: OnboardingTimeline.exitDuration * 0.6)
        saveSnapshot(window: window, "m8-exit-into-browser")
        let browser = try await completeExit(controller)
        XCTAssertEqual(browser.currentSpaceID, spaceID)
        XCTAssertEqual(browser.space, .green)
        let browserWindow = try XCTUnwrap(browser.window)
        browserWindow.layoutIfNeeded()
        browserWindow.displayIfNeeded()
        // The bezel (the window's edge) is Moss green.
        let bezel = try XCTUnwrap(driver.captureBitmap(forViewWithIdentifier: "aere.spaceBezel", in: browserWindow))
        let moss = SpaceTheme.green.face.resolved(dark: false)
        XCTAssertGreaterThan(countPixels(in: bezel, near: moss, tolerance: 0.1, step: 3), 200)
        saveSnapshot(window: browserWindow, "m8-browser-after-onboarding")

        // Searches go to DuckDuckGo.
        browser.showCommandBar(.newTab)
        try typeInCommandBar("wombat facts")
        let search = browser.commandBar.suggestions.first { $0.kind == .search }
        if case .open(let url)? = search?.action {
            XCTAssertEqual(url.host(), "duckduckgo.com")
        } else {
            XCTFail("No search suggestion")
        }
        browser.commandBar.dismiss()

        // Everything survives a relaunch.
        relaunchSession(storageID: storage, environment: ["AERE_SEARCH_URL_TEMPLATE": ""])
        let reopened = try XCTUnwrap(AereAppController.shared.workspace)
        XCTAssertEqual(reopened.space(spaceID)?.name, "Studio")
        XCTAssertEqual(reopened.space(spaceID)?.theme, .green)
        XCTAssertEqual(AereSettings.shared.searchEngine, .duckDuckGo)
        XCTAssertFalse(reopened.contentBlocking.isEnabled(inSpace: spaceID))
        XCTAssertTrue(AereSettings.shared.onboardingCompleted)
    }

    /// (#1410) Customize offers "Show search suggestions as you type" (on by default since 2026-12-12; its note names the engine and follows
    /// it), says what is always on, and no longer has "Always reduce motion" (Settings ▸ Appearance keeps it).
    private func ob_SearchSuggestionsSwitchAndPrivacyNotes() throws {
        let storage = UUID()
        let controller = try launchOnboarding(storageID: storage, scene: "customize")
        let window = try onboardingWindow(controller)
        settle(controller)
        XCTAssertNil(driver.findView(identifier: "aere.onboarding.reduceMotionToggle", in: window), "Reduce motion left onboarding")
        let privacy = try XCTUnwrap(driver.findView(identifier: "aere.onboarding.privacyDefaultsNote", in: window) as? NSTextField)
        XCTAssertTrue(privacy.stringValue.contains("cookie banners"))
        XCTAssertFalse(privacy.isHidden)
        let toggle = try XCTUnwrap(driver.findView(identifier: "aere.onboarding.searchSuggestionsToggle", in: window) as? ScribbleToggle)
        XCTAssertTrue(toggle.isOn, "Suggestions are on unless turned off")
        XCTAssertTrue(AereSettings.shared.searchSuggestionsEnabled)
        let note = try XCTUnwrap(driver.findView(identifier: "aere.onboarding.searchSuggestionsNote", in: window) as? NSTextField)
        XCTAssertEqual(note.stringValue, AereSettings.shared.searchSuggestionsExplanation)

        press("aere.onboarding.searchSuggestionsToggle", in: window)
        XCTAssertFalse(AereSettings.shared.searchSuggestionsEnabled)
        XCTAssertFalse(toggle.isOn)
        press("aere.onboarding.searchEngine.\(SearchEngine.duckDuckGo.rawValue)", in: window)
        settle(controller)
        XCTAssertTrue(note.stringValue.contains(SearchEngine.duckDuckGo.displayName), "The note follows the engine: \(note.stringValue)")
        // Every row of the form fits inside the panel, without overlapping the next one.
        let panel = try XCTUnwrap(driver.findView(identifier: "aere.onboarding.customizePanel", in: window))
        let rows = panel.subviews.filter { !$0.isHidden && $0.frame.minX < panel.bounds.width * 0.6 && $0.frame.height > 0 }
        for view in rows { XCTAssertTrue(panel.bounds.contains(view.frame), "\(view.accessibilityIdentifier()) \(view.frame) inside the panel \(panel.bounds)") }
        for (a, b) in [(privacy, toggle), (toggle, note)] { XCTAssertLessThanOrEqual(a.frame.maxY, b.frame.minY + 1) }
        saveSnapshot(window: window, "onboarding-customize-1410")

        relaunchSession(storageID: storage, arguments: ["--skip-onboarding"])
        XCTAssertFalse(AereSettings.shared.searchSuggestionsEnabled, "The choice persists")
    }

    // MARK: Hand-over

    private func ob_LaunchURLOpensAfterFinishing() async throws {
        let controller = try launchOnboarding()
        let window = try onboardingWindow(controller)
        let url = fixtureURL("/title?value=Launch%20Link")
        driver.openExternalURL(url)
        XCTAssertEqual(controller.pendingURLs, [url])
        controller.advance(by: 0.1)
        window.layoutIfNeeded()
        let banner = try XCTUnwrap(driver.findView(identifier: "aere.onboarding.pendingLinkBanner", in: window))
        XCTAssertFalse(banner.isHidden)
        XCTAssertTrue(AereAppController.shared.littleArcControllers.isEmpty, "Nothing opens behind onboarding")
        saveSnapshot(window: window, "m8-pending-link")
        // Refused schemes stay refused.
        driver.openExternalURL(URL(string: "file:///etc/hosts")!)
        XCTAssertEqual(controller.pendingURLs, [url])

        press("aere.onboarding.openPendingLinkButton", in: window)
        XCTAssertEqual(controller.outcome, .skipped)
        let browser = try await completeExit(controller)
        let opened = await waitUntilAsync(timeout: 10) { browser.selectedTab?.state.url == url }
        XCTAssertTrue(opened, "The link that arrived during onboarding opens in the browser")
    }

    private func ob_ReplayFromCommandBarAndSettings() async throws {
        let browser = try XCTUnwrap(AereAppController.shared.currentBrowser)
        XCTAssertTrue(browser.availableCommands.contains(.replayOnboarding))
        try runCommand("replay onboarding", in: browser)
        var controller = try XCTUnwrap(onboarding)
        XCTAssertTrue(controller.isReplay)
        XCTAssertEqual(controller.timeline.scene, .welcome)
        XCTAssertNotNil(driver.mainWindow(), "Replay leaves the browser window open")
        controller.skip()
        controller.advance(by: OnboardingTimeline.exitDuration + 0.1)
        let closed = await waitUntilAsync(timeout: 5) { self.onboarding == nil }
        XCTAssertTrue(closed)
        XCTAssertEqual(AereAppController.shared.browserControllers.count, 1, "A replay doesn't open another window")

        try runCommand("import from", in: browser)
        controller = try XCTUnwrap(onboarding)
        XCTAssertEqual(controller.timeline.scene, .importData)
        controller.skip()
        controller.advance(by: OnboardingTimeline.exitDuration + 0.1)
        _ = await waitUntilAsync(timeout: 5) { self.onboarding == nil }

        // Settings reads and writes the same values.
        let pane = AereSettingsPaneView(frame: NSRect(x: 0, y: 0, width: 480, height: 330))
        let settingsWindow = NSWindow(contentRect: pane.frame, styleMask: [.titled], backing: .buffered, defer: false)
        settingsWindow.isReleasedWhenClosed = false
        settingsWindow.animationBehavior = .none
        settingsWindow.appearance = NSAppearance(named: .aqua)  // pin Light for the snapshot
        settingsWindow.contentView = pane
        settingsWindow.orderBack(nil)
        defer { settingsWindow.orderOut(nil) }
        pane.layoutSubtreeIfNeeded()
        try choose("aere.settings.searchEngine.kagi", inPicker: "aere.settings.searchEngine", in: settingsWindow)
        XCTAssertEqual(AereSettings.shared.searchEngine, .kagi)
        XCTAssertEqual(pane.searchPicker.button.accessibilityValue() as? String, SearchEngine.kagi.displayName)
        let workspace = try XCTUnwrap(AereAppController.shared.workspace)
        press("aere.settings.contentBlockingToggle", in: settingsWindow)
        XCTAssertFalse(workspace.contentBlocking.isEnabled(inSpace: browser.currentSpaceID))
        press("aere.settings.defaultBrowserButton", in: settingsWindow)
        XCTAssertEqual(AereAppController.shared.defaultBrowserRequestCount, 1)
        saveSnapshot(of: pane, "m8-settings")
        press("aere.settings.replayOnboardingButton", in: settingsWindow)
        XCTAssertEqual(onboarding?.timeline.scene, .welcome)
        onboarding?.skip()
    }

}
