//
//  SettingsTabsSmokeE2ETests.swift
//  Aere BrowserE2ETests
//
//  The Settings window's tabs (docs/features/settings-tabs.md): every tab and page, every setting on exactly one
//  tab, window sizing (instant and animated), remembering the tab, Reduce Motion, layout in Light and Dark, snapshots.
//

import AppKit
import XCTest
@testable import Aere_Browser

@MainActor
extension SettingsTabsE2ETests {
    private var tabIDs: [String] { ["general", "appearance", "browsing", "privacy", "websites", "shortcuts", "siteSearch", "ai", "agents"] }

    /// Every `aere.settings.*` id that existed before the tabs, and the tab each belongs on.
    private var placement: [String: String] { [
        "aere.settings.searchEngine": "general", "aere.settings.defaultBrowserButton": "general",
        "aere.settings.defaultBrowserNote": "general", "aere.settings.importButton": "general",
        "aere.settings.replayOnboardingButton": "general", "aere.settings.autoUpdateToggle": "general",
        "aere.settings.autoInstallToggle": "general",
        "aere.settings.autoUpdateNote": "general", "aere.settings.versionLabel": "general",
        "aere.settings.buildLabel": "general",
        "aere.settings.sidebarOnRightToggle": "appearance", "aere.settings.showEaselButtonToggle": "appearance",
        "aere.settings.reduceMotionToggle": "appearance",
        "aere.settings.refreshRateToggle": "browsing", "aere.settings.autoPiPToggle": "browsing",
        "aere.settings.askDownloadLocationToggle": "browsing",
        "aere.settings.contentBlockingToggle": "privacy", "aere.settings.filterListsToggle": "privacy",
        "aere.settings.notificationRequestsToggle": "privacy", "aere.settings.addressesToggle": "privacy",
    ] }

    private func openSettings(dark: Bool = false, size: NSSize? = nil) -> (NSWindow, AereSettingsTabsView) {
        let view = AereSettingsTabsView(frame: NSRect(origin: .zero, size: size ?? AereSettingsTabsView.size(for: AereSettings.shared.selectedSettingsTab)))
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

    private func settingsIDs(in view: NSView) -> Set<String> {
        var found: Set<String> = []
        func visit(_ v: NSView) {
            let id = v.accessibilityIdentifier()
            if id.hasPrefix("aere.settings."), !id.hasPrefix("aere.settings.tab."), !id.hasPrefix("aere.settings.page.") { found.insert(id) }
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
            if ["general", "appearance", "browsing", "privacy"].contains(tab) {
                XCTAssertNotNil(driver.findView(identifier: "aere.settings.page.\(tab)", in: window), "Page id of \(tab)")
            }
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
        let unplaced = settingsIDs(in: all).subtracting(placement.keys).subtracting(["aere.settings.resetSidebarWidthButton"])
        XCTAssertEqual(unplaced, [], "Every id of the one-page pane has a tab")
        XCTAssertEqual(seen["aere.settings.resetSidebarWidthButton"], ["appearance"])
    }

    func switchingTabsResizesTheWindowKeepingTheTopLeft() async throws {
        relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let (window, view) = openSettings()
        defer { window.orderOut(nil) }
        var previousTop = window.frame.maxY, previousLeft = window.frame.minX
        for tab in ["privacy", "shortcuts", "appearance", "general", "browsing"] {
            press(tab, in: window, view)
            XCTAssertEqual(contentHeight(window), view.fittedSize(for: tab).height, accuracy: 0.5, "Height of \(tab)")
            XCTAssertEqual(window.contentRect(forFrameRect: window.frame).width, AereSettingsTabsView.width, accuracy: 0.5)
            XCTAssertEqual(window.frame.maxY, previousTop, accuracy: 0.5, "Top edge fixed at \(tab)")
            XCTAssertEqual(window.frame.minX, previousLeft, accuracy: 0.5)
            previousTop = window.frame.maxY
            previousLeft = window.frame.minX
        }
        XCTAssertNotEqual(AereSettingsTabsView.size(for: "browsing").height, AereSettingsTabsView.size(for: "shortcuts").height,
                          "The tabs really differ in size")
    }

    func animatedSwitchPassesThroughInBetweenSizes() async throws {
        relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let (window, view) = openSettings()
        defer { window.orderOut(nil) }
        AereSettingsTabsView.transitionDuration = Self.watchedTransition
        let startFrame = window.frame
        let startHeight = contentHeight(window)
        // The tab whose height differs most from the open page (General's height changes as rows are added, #1409).
        let tabID = try XCTUnwrap(["appearance", "browsing", "privacy", "shortcuts", "siteSearch"].max {
            abs(view.fittedSize(for: $0).height - startHeight) < abs(view.fittedSize(for: $1).height - startHeight)
        })
        let target = view.fittedSize(for: tabID).height
        XCTAssertGreaterThan(abs(target - startHeight), 24, "The two pages really differ in height")
        XCTAssertTrue(driver.pressElement(identifier: "aere.settings.tab.\(tabID)", in: window))
        XCTAssertTrue(view.isTransitioning)
        XCTAssertEqual(view.selectedPageID, tabID)
        let low = min(startHeight, target) + 6, high = max(startHeight, target) - 6
        var sawMiddle = false
        let finished = await driver.waitForCondition(timeout: 20, description: "animated switch ends") {
            let height = self.contentHeight(window)
            if view.isTransitioning, height > low, height < high { sawMiddle = true }
            XCTAssertEqual(window.frame.maxY, startFrame.maxY, accuracy: 0.5, "Top edge fixed while animating")
            return !view.isTransitioning
        }
        XCTAssertTrue(finished, "The switch ends")
        XCTAssertTrue(sawMiddle, "A frame between the old and new size was on screen")
        XCTAssertEqual(contentHeight(window), target, accuracy: 0.5)
        XCTAssertEqual(window.frame.maxY, startFrame.maxY, accuracy: 0.5)
        XCTAssertEqual(view.currentPage?.alphaValue, 1)
        XCTAssertNil(driver.findView(identifier: "aere.settings.page.general", in: window), "The old page left")
    }

    func reduceMotionSwitchesInstantlyEvenWithALongHook() async throws {
        relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light", "--reduce-motion"])
        let (window, view) = openSettings()
        defer { window.orderOut(nil) }
        AereSettingsTabsView.transitionDuration = 5
        XCTAssertTrue(driver.pressElement(identifier: "aere.settings.tab.shortcuts", in: window))
        XCTAssertFalse(view.isTransitioning)
        XCTAssertEqual(contentHeight(window), view.fittedSize(for: "shortcuts").height, accuracy: 0.5)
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
        XCTAssertEqual(contentHeight(window), view.fittedSize(for: "privacy").height, accuracy: 0.5)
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
        press("browsing", in: window, view)
        XCTAssertTrue(driver.pressElement(identifier: "aere.settings.askDownloadLocationToggle", in: window))
        XCTAssertTrue(AereSettings.shared.askWhereToSaveDownloads)
        window.orderOut(nil)

        relaunchSession(storageID: storage, arguments: ["-AppleInterfaceStyle", "Light"])
        (window, view) = openSettings()
        defer { window.orderOut(nil) }
        XCTAssertTrue(AereSettings.shared.alwaysReduceMotion)
        press("appearance", in: window, view)
        XCTAssertTrue(try toggle("aere.settings.reduceMotionToggle", in: window).isOn)
        press("browsing", in: window, view)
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
