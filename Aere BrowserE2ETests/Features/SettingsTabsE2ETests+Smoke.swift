//
//  SettingsTabsSmokeE2ETests.swift
//  Aere BrowserE2ETests
//
//  The Settings window's tabs (docs/features/settings-tabs.md): every tab and page, every setting on exactly one
//  tab, one window size, crossfades (animated and instant), remembering the tab, Reduce Motion, layout in Light and Dark, snapshots.
//

import AppKit
import XCTest
@testable import Aere_Browser

@MainActor
extension SettingsTabsE2ETests {
    private var tabIDs: [String] { ["about", "general", "appearance", "tabs", "search", "shortcuts", "privacy", "passwords", "media", "websites", "ai", "agents", "machines"] }

    /// Every `aere.settings.*` id of the plain pages, and the section each belongs in.
    private var placement: [String: String] {
        let sections = [
            "about": "versionLabel buildLabel autoUpdateToggle autoInstallToggle autoUpdateNote checkForUpdatesButton offerBugReportsToggle "
                + "bugReportsNote reportBugButton",
            "general": "defaultBrowserButton defaultBrowserNote importButton profilesButton replayOnboardingButton autoBackupToggle "
                + "backupStatusLabel backupNowButton restoreBackupButton handoffToggle spotlightToggle spotlightOpenTabsToggle "
                + "tipsMode tipsNote showTipsAgainButton learnAereButton",
            "appearance": "look websitesMatchLookToggle sidebarOnRightToggle resetSidebarWidthButton showEaselButtonToggle reduceMotionToggle refreshRateToggle",
            "tabs": "archiveTodayAfter tabSleep tabSleepNote tabSleepKeptNote flightPathsButton readingListRemoveAfterReadingToggle",
            "search": "searchEngine searchSuggestionsToggle searchSuggestionsNote ai.askProvider ai.askNote ai.askCustomTemplate ai.askProblem",
            "privacy": "contentBlockingToggle filterListsToggle filterListsNote cookieBannersToggle linkCleaningToggle filterListsButton "
                + "httpsUpgradeToggle privateLockToggle",
            "passwords": "passwordsButton neverSavedButton passwordsCheckCompromisedToggle passkeysNote addressesToggle addressesButton",
            "media": "autoPiPToggle autoplay autoplayNote askDownloadLocationToggle",
            "websites": "notificationRequestsToggle alwaysTranslateButton devModeToggle devModeNote allWebsitesButton manageExtensionsButton "
                + "manageExtensionsNote manageWebAppsButton",
        ]
        return Dictionary(uniqueKeysWithValues: sections.flatMap { tab, names in
            names.split(separator: " ").map { ("aere.settings.\($0)", tab) }
        })
    }

    private func openSettings(dark: Bool = false, size: NSSize? = nil) -> (NSWindow, AereSettingsTabsView) {
        let view = AereSettingsTabsView(frame: NSRect(origin: .zero, size: size ?? AereSettingsTabsView.defaultSize))
        let window = NSWindow(contentRect: view.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.animationBehavior = .none
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        window.contentView = view
        // At the top of the screen, so a tall page fits below the fixed top edge (#1406).
        if let visible = (window.screen ?? NSScreen.main)?.visibleFrame {
            window.setFrameTopLeftPoint(NSPoint(x: visible.minX + 40, y: visible.maxY - AereSettingsTabsView.screenMargin))
        }
        window.orderBack(nil)
        view.layoutSubtreeIfNeeded()
        return (window, view)
    }

    private func press(_ tab: String, in window: NSWindow, _ view: AereSettingsTabsView) {
        XCTAssertTrue(driver.pressElement(identifier: "aere.settings.tab.\(tab)", in: window), "Tab \(tab)")
        view.finishTransition()
        view.layoutSubtreeIfNeeded()
    }

    /// The window's own parts, there on every page.
    private static let chrome: Set = ["aere.settings.search", "aere.settings.search.clear", "aere.settings.searchNote", "aere.settings.picture", "aere.settings.picture.pause", "aere.settings.sidebar", "aere.settings.back", "aere.settings.title"]

    private func settingsIDs(in view: NSView) -> Set<String> {
        var found: Set<String> = []
        func visit(_ v: NSView) {
            let id = v.accessibilityIdentifier()
            if id.hasPrefix("aere.settings."), !id.hasPrefix("aere.settings.tab."), !id.hasPrefix("aere.settings.page"), !id.hasPrefix("aere.settings.play."), !Self.chrome.contains(id) { found.insert(id) }
            v.subviews.forEach(visit)
        }
        visit(view)
        return found
    }

    private func contentHeight(_ window: NSWindow) -> CGFloat { window.contentRect(forFrameRect: window.frame).height }

    func everyTabHasItsIdPageAndSelectedValue() async throws {
        relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let (window, view) = openSettings()
        defer { window.orderOut(nil) }
        XCTAssertEqual(AereSettingsTabsView.pages.map(\.id), tabIDs)
        for tab in tabIDs {
            press(tab, in: window, view)
            XCTAssertEqual(view.selectedPageID, tab)
            for other in tabIDs {
                let button = try XCTUnwrap(driver.findView(identifier: "aere.settings.tab.\(other)", in: window) as? NSButton)
                XCTAssertEqual(button.accessibilityRole(), .radioButton)
                XCTAssertEqual(button.accessibilityValue() as? String, other == tab ? "selected" : "", "\(other) while \(tab)")
            }
            if !["shortcuts"].contains(tab) {
                XCTAssertNotNil(driver.findView(identifier: "aere.settings.page.\(tab)", in: window), "Page id of \(tab)")
            }
            let title = driver.findView(identifier: "aere.settings.title", in: window) as? NSTextField
            XCTAssertEqual(title?.stringValue, AereSettingsTabsView.page(tab)?.title, "The page says its name")
        }
    }

    func everyExistingSettingIsOnExactlyOneTab() async throws {
        relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let (window, view) = openSettings()
        defer { window.orderOut(nil) }
        var seen: [String: [String]] = [:]
        for tab in tabIDs {
            press(tab, in: window, view)
            for id in settingsIDs(in: view) { seen[id, default: []].append(tab) }
        }
        for (id, tab) in placement {
            XCTAssertEqual(seen[id], [tab], "\(id) is on exactly the \(tab) tab")
        }
        // The original one-page pane shows the same set (so nothing was lost or invented on the way).
        let all = AereSettingsPaneView(frame: NSRect(x: 0, y: 0, width: 480, height: AereSettingsPaneView.height))
        let unplaced = settingsIDs(in: all).subtracting(placement.keys)
        XCTAssertEqual(unplaced, [], "Every id of the one-page pane has a tab")
        for (id, tabs) in seen { XCTAssertEqual(tabs.count, 1, "\(id) is on \(tabs)") }
    }

    func switchingTabsKeepsTheWindowFrame() async throws {
        relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let (window, view) = openSettings()
        defer { window.orderOut(nil) }
        let frame = window.frame
        XCTAssertEqual(contentHeight(window), AereSettingsTabsView.defaultSize.height, accuracy: 0.5)
        for tab in tabIDs.reversed() {
            press(tab, in: window, view)
            XCTAssertEqual(window.frame, frame, "Same window at \(tab)")
            XCTAssertEqual(view.currentPageScroller?.frame, view.scrollerFrame, "The page fills its area at \(tab)")
            XCTAssertEqual(view.currentPageScroller?.documentVisibleRect.minY ?? -1, 0, accuracy: 0.5, "\(tab) opens at its top")
        }
    }

    func animatedSwitchCrossfadesThePages() async throws {
        relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let (window, view) = openSettings()
        defer { window.orderOut(nil) }
        AereSettingsTabsView.transitionDuration = Self.watchedTransition
        let frame = window.frame
        XCTAssertTrue(driver.pressElement(identifier: "aere.settings.tab.privacy", in: window))
        XCTAssertTrue(view.isTransitioning)
        XCTAssertEqual(view.selectedPageID, "privacy")
        XCTAssertNotNil(driver.findView(identifier: "aere.settings.page.general", in: window), "The old page fades out")
        XCTAssertNotNil(driver.findView(identifier: "aere.settings.page.privacy", in: window), "while the new one fades in")
        let finished = await driver.waitForCondition(timeout: 20, description: "animated switch ends") {
            XCTAssertEqual(window.frame, frame, "The window keeps still")
            return !view.isTransitioning
        }
        XCTAssertTrue(finished, "The switch ends")
        XCTAssertEqual(view.currentPageScroller?.alphaValue, 1)
        XCTAssertNil(driver.findView(identifier: "aere.settings.page.general", in: window), "The old page left")
    }

    func reduceMotionSwitchesInstantlyEvenWithALongHook() async throws {
        relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light", "--reduce-motion"])
        let (window, view) = openSettings()
        defer { window.orderOut(nil) }
        AereSettingsTabsView.transitionDuration = 5
        XCTAssertTrue(driver.pressElement(identifier: "aere.settings.tab.shortcuts", in: window))
        XCTAssertFalse(view.isTransitioning)
        XCTAssertTrue(view.currentPage is ShortcutsEditorView)
        XCTAssertNil(driver.findView(identifier: "aere.settings.page.general", in: window), "The old page left at once")
    }

    func selectedTabSurvivesReopeningAndRelaunch() async throws {
        let storage = UUID()
        relaunchSession(storageID: storage, arguments: ["-AppleInterfaceStyle", "Light"])
        var (window, view) = openSettings()
        XCTAssertEqual(view.selectedPageID, "general")
        press("privacy", in: window, view)
        XCTAssertEqual(AereSettings.shared.selectedSettingsTab, "privacy")
        window.orderOut(nil)
        (window, view) = openSettings()
        XCTAssertEqual(view.selectedPageID, "privacy", "A new Settings window opens on the last tab")
        window.orderOut(nil)

        relaunchSession(storageID: storage, arguments: ["-AppleInterfaceStyle", "Light"])
        (window, view) = openSettings()
        defer { window.orderOut(nil) }
        XCTAssertEqual(view.selectedPageID, "privacy", "…and after a relaunch")
        XCTAssertNotNil(driver.findView(identifier: "aere.settings.contentBlockingToggle", in: window))
    }

    func unknownStoredTabOpensGeneral() async throws {
        let storage = UUID()
        relaunchSession(storageID: storage, arguments: ["-AppleInterfaceStyle", "Light"])
        AereSettings.shared.defaults.set("nope", forKey: AereSettings.selectedSettingsTabKey)
        XCTAssertEqual(AereSettings.shared.selectedSettingsTab, "general")
        AereSettings.shared.setSelectedSettingsTab("bogus")
        XCTAssertEqual(AereSettings.shared.defaults.string(forKey: AereSettings.selectedSettingsTabKey), "nope",
                       "An unknown tab is never stored")
        let (window, view) = openSettings()
        defer { window.orderOut(nil) }
        XCTAssertEqual(view.selectedPageID, "general")
    }

    func toggleOnAnotherTabPersistsAndBehavesAsBefore() async throws {
        let storage = UUID()
        relaunchSession(storageID: storage, arguments: ["-AppleInterfaceStyle", "Light"])
        var (window, view) = openSettings()
        press("appearance", in: window, view)
        let motion = try toggle("aere.settings.reduceMotionToggle", in: window)
        XCTAssertFalse(motion.isOn)
        XCTAssertTrue(driver.pressElement(identifier: "aere.settings.reduceMotionToggle", in: window))
        XCTAssertTrue(AereSettings.shared.alwaysReduceMotion)
        XCTAssertTrue(AereTheme.reduceMotion)
        press("media", in: window, view)
        XCTAssertTrue(driver.pressElement(identifier: "aere.settings.askDownloadLocationToggle", in: window))
        XCTAssertTrue(AereSettings.shared.askWhereToSaveDownloads)
        window.orderOut(nil)

        relaunchSession(storageID: storage, arguments: ["-AppleInterfaceStyle", "Light"])
        (window, view) = openSettings()
        defer { window.orderOut(nil) }
        XCTAssertTrue(AereSettings.shared.alwaysReduceMotion)
        press("appearance", in: window, view)
        XCTAssertTrue(try toggle("aere.settings.reduceMotionToggle", in: window).isOn)
        press("media", in: window, view)
        XCTAssertTrue(try toggle("aere.settings.askDownloadLocationToggle", in: window).isOn)
    }

    func resetSidebarWidthButtonOnAppearance() async throws {
        relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let (window, view) = openSettings()
        defer { window.orderOut(nil) }
        press("appearance", in: window, view)
        let button = try XCTUnwrap(driver.findView(identifier: "aere.settings.resetSidebarWidthButton", in: window) as? NSButton)
        XCTAssertFalse(button.isEnabled, "Disabled at the default width")
        AereSettings.shared.setSidebarWidth(300)
        XCTAssertEqual(AereSettings.shared.sidebarWidth, 300)
        XCTAssertTrue(button.isEnabled)
        XCTAssertTrue(driver.pressElement(identifier: "aere.settings.resetSidebarWidthButton", in: window))
        XCTAssertEqual(AereSettings.shared.sidebarWidth, SidebarWidth.default)
    }

    func everyTabFitsInLightAndDarkAndSnapshots() async throws {
        for dark in [false, true] {
            let mode = dark ? "dark" : "light"
            relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", dark ? "Dark" : "Light"])
            let (window, view) = openSettings(dark: dark)
            defer { window.orderOut(nil) }
            for tab in tabIDs {
                press(tab, in: window, view)
                XCTAssertEqual(layoutProblems(in: view), [], "\(tab) (\(mode))")
                if let page = view.currentPage as? AereSettingsPaneView {
                    let lowest = page.subviews.filter { !$0.isHidden }.map(\.frame.maxY).max() ?? 0
                    XCTAssertLessThanOrEqual(lowest, page.bounds.height - 8, "Nothing hangs off the bottom of \(tab) (\(mode))")
                }
                saveSnapshot(of: view, "settings-tabs-\(tab)-\(mode)")
            }
        }
    }

}
