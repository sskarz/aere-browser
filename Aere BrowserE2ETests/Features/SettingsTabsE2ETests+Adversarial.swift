//
//  AdversarialSettingsTabsE2ETests.swift
//  Aere BrowserE2ETests
//
//  (Settings tabs QA) Trying to break the tabbed Settings window through the REAL window the app opens
//  (`AereAppController.showSettings()`, AppKit-owned): rapid and mid-animation switches, closing mid-animation,
//  Reduce Motion, garbage stored tabs, every control against the one-page pane, Light/Dark layout, keyboard and
//  accessibility presses, a window the user made smaller, Settings over an open card, Replay / Import.
//

import AppKit
import XCTest
@testable import Aere_Browser

@MainActor
extension SettingsTabsE2ETests {
    private var tabIDs: [String] { ["general", "appearance", "browsing", "privacy", "websites", "shortcuts", "siteSearch", "ai", "agents"] }
    private var light: [String] { ["-AppleInterfaceStyle", "Light"] }

    private func openRealSettings() throws -> (NSWindow, AereSettingsTabsView) {
        let controller = AereAppController.shared.showSettings()
        let window = try XCTUnwrap(controller.window)
        // At the top of the screen, so a tall page fits below the fixed top edge (#1406).
        if let visible = (window.screen ?? NSScreen.main)?.visibleFrame {
            window.setFrameTopLeftPoint(NSPoint(x: visible.minX + 40, y: visible.maxY - AereSettingsTabsView.screenMargin))
        }
        controller.tabsView.layoutSubtreeIfNeeded()
        return (window, controller.tabsView)
    }

    private func contentSize(_ window: NSWindow) -> NSSize { window.contentRect(forFrameRect: window.frame).size }

    private func pageViews(in view: AereSettingsTabsView) -> [NSView] {
        view.subviews.compactMap { ($0 as? NSScrollView)?.documentView }.filter { $0 is AereSettingsPage }
    }

    private func pressTab(_ tab: String, in window: NSWindow) {
        XCTAssertTrue(driver.pressElement(identifier: "aere.settings.tab.\(tab)", in: window), "Tab \(tab)")
    }

    private func assertSettled(_ tab: String, _ window: NSWindow, _ view: AereSettingsTabsView, top: CGFloat,
                               file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertFalse(view.isTransitioning, file: file, line: line)
        XCTAssertEqual(view.selectedPageID, tab, file: file, line: line)
        XCTAssertEqual(contentSize(window).height, view.fittedSize(for: tab).height, accuracy: 0.5, "Height of \(tab)", file: file, line: line)
        XCTAssertEqual(contentSize(window).width, AereSettingsTabsView.width, accuracy: 0.5, file: file, line: line)
        XCTAssertEqual(window.frame.maxY, top, accuracy: 0.5, "Top edge fixed", file: file, line: line)
        let pages = pageViews(in: view)
        XCTAssertEqual(pages.count, 1, "Exactly one page in the hierarchy", file: file, line: line)
        XCTAssertEqual(pages.first?.alphaValue ?? 0, 1, "Its alpha", file: file, line: line)
        XCTAssertTrue(pages.first === view.currentPage, file: file, line: line)
        let selected = view.tabButtons.filter { ($0.accessibilityValue() as? String) == "selected" }
        XCTAssertEqual(selected.count, 1, "One selected tab", file: file, line: line)
        XCTAssertEqual(selected.first?.accessibilityIdentifier(), "aere.settings.tab.\(tab)", file: file, line: line)
        XCTAssertEqual(view.tabButtons.filter(\.isChosen).count, 1, file: file, line: line)
        XCTAssertEqual(AereSettings.shared.selectedSettingsTab, tab, file: file, line: line)
    }

    // MARK: The real window

    func realSettingsWindowIsAppKitOwnedAndFollowsEveryTab() async throws {
        relaunchSession(storageID: nil, arguments: light)
        let (window, view) = try openRealSettings()
        XCTAssertTrue(window.isVisible)
        XCTAssertFalse(NSApp.isActive, "Opening Settings never activates the app under tests")
        XCTAssertTrue(window.contentView === view)
        XCTAssertNotNil(driver.findView(identifier: "aere.settingsWindow", in: window))
        XCTAssertTrue(window.styleMask.contains(.resizable), "Sized by the tab, and resizable in height (a page taller than the screen scrolls, #1406)")
        XCTAssertEqual(window.title, "Settings")
        var top = window.frame.maxY
        for tab in ["privacy", "shortcuts", "appearance", "siteSearch", "general", "browsing"] {
            pressTab(tab, in: window)
            assertSettled(tab, window, view, top: top)
            top = window.frame.maxY
        }
        // Nothing re-snaps the window later (a SwiftUI scene would re-ask the content for its size).
        let frame = window.frame
        try await Task.sleep(nanoseconds: 400_000_000)
        XCTAssertEqual(window.frame, frame)
        // A second request shows the same window.
        let again = AereAppController.shared.showSettings()
        XCTAssertTrue(again.window === window)
    }

    func animatedSwitchOnTheRealWindowPassesThroughInBetweenSizesAndStaysPut() async throws {
        relaunchSession(storageID: nil, arguments: light)
        let (window, view) = try openRealSettings()
        AereSettingsTabsView.transitionDuration = Self.watchedTransition
        let top = window.frame.maxY
        let start = contentSize(window).height
        let target = view.fittedSize(for: "shortcuts").height
        pressTab("shortcuts", in: window)
        XCTAssertTrue(view.isTransitioning)
        var sawMiddle = false
        var previous = start
        let done = await driver.waitForCondition(timeout: 20, description: "animation ends") {
            let height = self.contentSize(window).height
            if view.isTransitioning, height > min(start, target) + 6, height < max(start, target) - 6 { sawMiddle = true }
            if view.isTransitioning {
                // Monotonic: never snaps back toward the old size.
                if target > start { XCTAssertGreaterThanOrEqual(height, previous - 0.5) } else { XCTAssertLessThanOrEqual(height, previous + 0.5) }
            }
            previous = height
            XCTAssertEqual(window.frame.maxY, top, accuracy: 0.5)
            return !view.isTransitioning
        }
        XCTAssertTrue(done)
        XCTAssertTrue(sawMiddle)
        assertSettled("shortcuts", window, view, top: top)
        try await Task.sleep(nanoseconds: 300_000_000)
        assertSettled("shortcuts", window, view, top: top)
    }

    // MARK: Rapid switching

    func sixTabsPressedWithinOneAnimationAndBackMidAnimation() async throws {
        relaunchSession(storageID: nil, arguments: light)
        let (window, view) = try openRealSettings()
        AereSettingsTabsView.transitionDuration = 0.8
        let top = window.frame.maxY
        for tab in ["appearance", "browsing", "privacy", "shortcuts", "siteSearch", "general"] {
            pressTab(tab, in: window)
            XCTAssertLessThanOrEqual(pageViews(in: view).count, 2, "At most the fading pair mid-animation")
        }
        XCTAssertTrue(view.isTransitioning)
        // Back mid-animation to the tab it was already heading to / a different one.
        pressTab("privacy", in: window)
        pressTab("general", in: window)
        pressTab("general", in: window)
        let done = await driver.waitForCondition(timeout: 20, description: "settles") { !view.isTransitioning }
        XCTAssertTrue(done)
        assertSettled("general", window, view, top: top)
        for tab in tabIDs {
            let alive = view.page(tab)
            if tab != "general" { XCTAssertFalse(alive?.isDescendant(of: view) ?? false, "\(tab) is not in the view") }
        }
        // And the end of a fast run on another tab.
        for tab in ["shortcuts", "browsing", "siteSearch"] { pressTab(tab, in: window) }
        _ = await driver.waitForCondition(timeout: 20, description: "settles again") { !view.isTransitioning }
        assertSettled("siteSearch", window, view, top: top)
    }

    func closingTheWindowMidAnimationThenReopening() async throws {
        let storage = UUID()
        relaunchSession(storageID: storage, arguments: light)
        let (window, view) = try openRealSettings()
        AereSettingsTabsView.transitionDuration = 1.0
        let top = window.frame.maxY
        pressTab("shortcuts", in: window)
        XCTAssertTrue(view.isTransitioning)
        window.close()
        XCTAssertFalse(view.isTransitioning, "Closing ends the animation")
        XCTAssertFalse(window.isVisible)
        let (again, sameView) = try openRealSettings()
        XCTAssertTrue(again === window && sameView === view)
        XCTAssertTrue(again.isVisible)
        assertSettled("shortcuts", again, sameView, top: top)
        // The animation that was cut by the close lasted `transitionDuration` (1.0 s) + 0.2 s margin: at +0.4 s the window is still
        // 9-10 pt short of the tab's height (666 vs 676, measured), so this wait must outlast it.
        try await Task.sleep(nanoseconds: 1_200_000_000)
        assertSettled("shortcuts", again, sameView, top: top)
        pressTab("general", in: again)
        _ = await driver.waitForCondition(timeout: 20, description: "settles") { !sameView.isTransitioning }
        assertSettled("general", again, sameView, top: top)
    }

    func reopeningFollowsATabStoredMeanwhile() async throws {
        relaunchSession(storageID: nil, arguments: light)
        let (window, view) = try openRealSettings()
        window.orderOut(nil)
        AereSettings.shared.setSelectedSettingsTab("privacy")
        let (_, again) = try openRealSettings()
        XCTAssertTrue(again === view)
        XCTAssertEqual(view.selectedPageID, "privacy")
        XCTAssertEqual(contentSize(window).height, view.fittedSize(for: "privacy").height, accuracy: 0.5)
        XCTAssertEqual(pageViews(in: view).count, 1)
    }

    func reduceMotionToggledOnAppearanceMakesTheNextSwitchInstant() async throws {
        relaunchSession(storageID: nil, arguments: light)
        let (window, view) = try openRealSettings()
        AereSettingsTabsView.transitionDuration = 5
        pressTab("appearance", in: window)
        view.finishTransition()
        XCTAssertTrue(driver.pressElement(identifier: "aere.settings.reduceMotionToggle", in: window))
        XCTAssertTrue(AereTheme.reduceMotion)
        pressTab("shortcuts", in: window)
        XCTAssertFalse(view.isTransitioning)
        assertSettled("shortcuts", window, view, top: window.frame.maxY)
        // Off again: the long hook applies again.
        pressTab("appearance", in: window)
        XCTAssertFalse(view.isTransitioning)
        XCTAssertTrue(driver.pressElement(identifier: "aere.settings.reduceMotionToggle", in: window))
        XCTAssertFalse(AereTheme.reduceMotion)
        pressTab("browsing", in: window)
        XCTAssertTrue(view.isTransitioning)
        view.finishTransition()
        XCTAssertEqual(view.selectedPageID, "browsing")
    }

    // MARK: Stored garbage

    func garbageStoredTabsOpenGeneralWithoutCrashing() async throws {
        let long = String(repeating: "privacy", count: 20_000)
        for value in ["", "../x", long, "Privacy", "PRIVACY", "siteSEARCH", " general", "general\n", "\0", "👩‍💻", "aere.settings.tab.privacy"] {
            relaunchSession(storageID: nil, arguments: light)
            AereSettings.shared.defaults.set(value, forKey: AereSettings.selectedSettingsTabKey)
            XCTAssertEqual(AereSettings.shared.selectedSettingsTab, "general", "Stored \(value.prefix(12).debugDescription)")
            let (window, view) = try openRealSettings()
            assertSettled("general", window, view, top: window.frame.maxY)
            window.orderOut(nil)
        }
        for value: Any in [42, true, ["a"], Data([1, 2, 3])] {
            relaunchSession(storageID: nil, arguments: light)
            AereSettings.shared.defaults.set(value, forKey: AereSettings.selectedSettingsTabKey)
            XCTAssertEqual(AereSettings.shared.selectedSettingsTab, "general", "Stored non-string \(value)")
            let (window, view) = try openRealSettings()
            assertSettled("general", window, view, top: window.frame.maxY)
            window.orderOut(nil)
        }
    }

    // MARK: Every control

    /// A toggle on a settings page and the defaults key(s) it writes.
    private var toggles: [(tab: String, id: String, key: String)] { [
        ("appearance", "aere.settings.sidebarOnRightToggle", "aere.layout.sidebarOnRight"),
        ("appearance", "aere.settings.showEaselButtonToggle", "aere.sidebar.showEaselButton"),
        ("appearance", "aere.settings.reduceMotionToggle", "aere.reduceMotion.always"),
        ("browsing", "aere.settings.refreshRateToggle", "aere.rendering.matchDisplayRefreshRate"),
        ("browsing", "aere.settings.autoPiPToggle", "aere.media.autoPictureInPicture"),
        ("browsing", "aere.settings.askDownloadLocationToggle", "aere.downloads.askWhereToSave"),
        ("privacy", "aere.settings.notificationRequestsToggle", "aere.notifications.allowRequests"),
        ("privacy", "aere.settings.addressesToggle", "aere.addresses.offer"),
    ] }

    private func aereDefaults() -> [String: String] {
        var out: [String: String] = [:]
        for (key, value) in AereSettings.shared.defaults.dictionaryRepresentation() where key.hasPrefix("aere.") && key != AereSettings.selectedSettingsTabKey {
            out[key] = "\(value)"
        }
        return out
    }

    func everyToggleOnEveryTabWritesTheSameKeysAsTheOnePagePane() async throws {
        relaunchSession(storageID: nil, arguments: light)
        let (window, view) = try openRealSettings()
        let all = AereSettingsPaneView(frame: NSRect(x: 0, y: 0, width: 480, height: AereSettingsPaneView.height))
        let allWindow = NSWindow(contentRect: all.frame, styleMask: [.titled], backing: .buffered, defer: false)
        allWindow.isReleasedWhenClosed = false
        allWindow.animationBehavior = .none
        allWindow.contentView = all
        allWindow.orderBack(nil)
        defer { allWindow.orderOut(nil) }
        all.layoutSubtreeIfNeeded()
        for item in toggles {
            pressTab(item.tab, in: window)
            view.finishTransition()
            let before = aereDefaults()
            let tabToggle = try toggle(item.id, in: window)
            let wasOn = tabToggle.isOn
            XCTAssertTrue(driver.pressElement(identifier: item.id, in: window))
            let tabDiff = diff(before, aereDefaults())
            XCTAssertNotEqual(tabToggle.isOn, wasOn, "\(item.id) flipped")
            XCTAssertNotNil(tabDiff[item.key], "\(item.id) writes \(item.key); wrote \(tabDiff)")
            // Back, then the same through the one-page pane: identical effect.
            XCTAssertTrue(driver.pressElement(identifier: item.id, in: window))
            XCTAssertEqual(try toggle(item.id, in: window).isOn, wasOn)
            let beforeAll = aereDefaults()
            XCTAssertTrue(driver.pressElement(identifier: item.id, in: allWindow))
            XCTAssertEqual(diff(beforeAll, aereDefaults()), tabDiff, "\(item.id): tab == one-page pane")
            XCTAssertTrue(driver.pressElement(identifier: item.id, in: allWindow))
            XCTAssertEqual(try toggle(item.id, in: allWindow).isOn, wasOn, "\(item.id) restored")
            XCTAssertEqual(try toggle(item.id, in: window).isOn, wasOn, "\(item.id) restored on the tab")
            XCTAssertEqual(Set(diff(before, aereDefaults()).keys).subtracting([item.key]), [], "\(item.id) touched nothing else")
        }
    }

    private func diff(_ a: [String: String], _ b: [String: String]) -> [String: String] {
        var out: [String: String] = [:]
        for key in Set(a.keys).union(b.keys) where a[key] != b[key] { out[key] = b[key] ?? "<removed>" }
        return out
    }

    func everyToggleSurvivesARelaunchOnItsOwnTab() async throws {
        let storage = UUID()
        relaunchSession(storageID: storage, arguments: light)
        var (window, view) = try openRealSettings()
        var expected: [String: Bool] = [:]
        for item in toggles {
            pressTab(item.tab, in: window)
            view.finishTransition()
            XCTAssertTrue(driver.pressElement(identifier: item.id, in: window))
            expected[item.id] = try toggle(item.id, in: window).isOn
        }
        let workspace = try XCTUnwrap(AereAppController.shared.workspace)
        let blocking = workspace.contentBlocking.isEnabled(inSpace: try browser.currentSpaceID)
        pressTab("privacy", in: window)
        view.finishTransition()
        XCTAssertTrue(driver.pressElement(identifier: "aere.settings.contentBlockingToggle", in: window))
        let blockingToggled = try toggle("aere.settings.contentBlockingToggle", in: window).isOn
        XCTAssertNotEqual(blocking, blockingToggled)
        window.orderOut(nil)

        relaunchSession(storageID: storage, arguments: light)
        (window, view) = try openRealSettings()
        for item in toggles {
            pressTab(item.tab, in: window)
            view.finishTransition()
            XCTAssertEqual(try toggle(item.id, in: window).isOn, expected[item.id], "\(item.id) after relaunch")
        }
        pressTab("privacy", in: window)
        view.finishTransition()
        XCTAssertEqual(try toggle("aere.settings.contentBlockingToggle", in: window).isOn, blockingToggled)
    }

    func searchEngineAndGeneralControlsWork() async throws {
        relaunchSession(storageID: nil, arguments: light)
        let (window, _) = try openRealSettings()
        try choose("aere.settings.searchEngine.kagi", inPicker: "aere.settings.searchEngine", in: window)
        XCTAssertEqual(AereSettings.shared.searchEngine, .kagi)
        XCTAssertTrue(driver.pressElement(identifier: "aere.settings.defaultBrowserButton", in: window))
        XCTAssertEqual(AereAppController.shared.defaultBrowserRequestCount, 1)
    }

    // MARK: Layout

    func realWindowEveryTabInLightAndDarkHasNoClippingOrOverlap() async throws {
        for dark in [false, true] {
            let mode = dark ? "dark" : "light"
            relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", dark ? "Dark" : "Light"])
            let (window, view) = try openRealSettings()
            window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            defer { window.orderOut(nil) }
            for tab in tabIDs {
                pressTab(tab, in: window)
                view.finishTransition()
                view.layoutSubtreeIfNeeded()
                XCTAssertEqual(layoutProblems(in: view), [], "\(tab) (\(mode))")
                let page = try XCTUnwrap(view.currentPageScroller, tab)
                XCTAssertGreaterThanOrEqual(page.frame.minX, AereSettingsTabsView.sidebarWidth - 0.5, "\(tab) page right of the sidebar (\(mode))")
                XCTAssertLessThanOrEqual(page.frame.maxY, view.bounds.height + 0.5, "\(tab) page inside the window (\(mode))")
                for button in view.tabButtons {
                    XCTAssertLessThanOrEqual(button.frame.maxX, AereSettingsTabsView.sidebarWidth, "tab sidebar (\(mode))")
                    XCTAssertGreaterThanOrEqual(button.frame.minX, 0)
                    XCTAssertLessThanOrEqual(button.frame.maxY, view.bounds.height)
                }
                saveSnapshot(of: view, "adv-settings-tabs-\(tab)-\(mode)")
            }
        }
    }

    // MARK: Keyboard and accessibility

    func accessibilityPressAndRadioValuesOnEveryTab() async throws {
        relaunchSession(storageID: nil, arguments: light)
        let (window, view) = try openRealSettings()
        for tab in tabIDs.reversed() {
            let button = try XCTUnwrap(driver.findView(identifier: "aere.settings.tab.\(tab)", in: window) as? SettingsTabButton)
            XCTAssertEqual(button.accessibilityLabel(), button.tabTitle)
            XCTAssertTrue(button.accessibilityPerformPress())
            view.finishTransition()
            XCTAssertEqual(view.selectedPageID, tab)
            XCTAssertEqual(view.tabButtons.filter { ($0.accessibilityValue() as? String) == "selected" }.map { $0.accessibilityIdentifier() },
                           ["aere.settings.tab.\(tab)"])
        }
        // Pressing the selected tab again changes nothing.
        let top = window.frame.maxY
        pressTab(view.selectedPageID, in: window)
        assertSettled(view.selectedPageID, window, view, top: top)
    }

    func keyboardSpaceOnAFocusedTabSelectsIt() async throws {
        relaunchSession(storageID: nil, arguments: light)
        let (window, view) = try openRealSettings()
        let button = try XCTUnwrap(driver.findView(identifier: "aere.settings.tab.browsing", in: window) as? SettingsTabButton)
        XCTAssertTrue(button.acceptsFirstResponder)
        XCTAssertTrue(window.makeFirstResponder(button))
        driver.pressKey(" ", keyCode: 49, in: window)
        view.finishTransition()
        XCTAssertEqual(view.selectedPageID, "browsing", "Space presses the focused tab")
    }

    // MARK: A smaller window

    func windowMadeSmallerBeforeSwitchingStillEndsAtTheTabsSize() async throws {
        relaunchSession(storageID: nil, arguments: light)
        let (window, view) = try openRealSettings()
        // Not user-resizable, but a script or the system can shrink it: the next switch still ends exactly right.
        window.setContentSize(NSSize(width: AereSettingsTabsView.pageWidth, height: 120))
        view.layoutSubtreeIfNeeded()
        for tab in ["privacy", "shortcuts", "general"] {
            let top = window.frame.maxY
            pressTab(tab, in: window)
            view.finishTransition()
            view.layoutSubtreeIfNeeded()
            XCTAssertGreaterThan(contentSize(window).height, 0)
            XCTAssertEqual(contentSize(window).height, view.fittedSize(for: tab).height, accuracy: 0.5, "\(tab) after a shrink")
            XCTAssertEqual(window.frame.maxY, top, accuracy: 0.5)
            XCTAssertGreaterThanOrEqual(view.currentPageScroller?.frame.minX ?? -1, AereSettingsTabsView.sidebarWidth - 0.5)
        }
    }

    // MARK: Settings over other things

    func settingsOverAnOpenCardAndReplayAndImportStillWork() async throws {
        relaunchSession(storageID: nil, arguments: light)
        let browser = try self.browser
        AereAppController.shared.perform(.showHistory)
        let card = await driver.waitForCondition(timeout: 5, description: "history card") {
            self.driver.findView(identifier: "aere.historyCard", in: browser.window!) != nil
        }
        XCTAssertTrue(card)
        let (window, view) = try openRealSettings()
        XCTAssertTrue(window !== browser.window)
        XCTAssertNotNil(driver.findView(identifier: "aere.historyCard", in: browser.window!), "The card is untouched")
        pressTab("appearance", in: window)
        view.finishTransition()
        pressTab("general", in: window)
        view.finishTransition()
        XCTAssertTrue(driver.pressElement(identifier: "aere.settings.importButton", in: window))
        var onboarding = try XCTUnwrap(AereAppController.shared.onboarding, "Import opens the onboarding")
        XCTAssertEqual(onboarding.timeline.scene, .importData)
        onboarding.skip()
        onboarding.advance(by: OnboardingTimeline.exitDuration + 0.1)
        _ = await driver.waitForCondition(timeout: 5, description: "onboarding ends") { AereAppController.shared.onboarding == nil }
        XCTAssertTrue(driver.pressElement(identifier: "aere.settings.replayOnboardingButton", in: window))
        onboarding = try XCTUnwrap(AereAppController.shared.onboarding)
        XCTAssertEqual(onboarding.timeline.scene, .welcome)
        onboarding.skip()
        onboarding.advance(by: OnboardingTimeline.exitDuration + 0.1)
        _ = await driver.waitForCondition(timeout: 5, description: "onboarding ends") { AereAppController.shared.onboarding == nil }
        XCTAssertNotNil(AereAppController.shared.settingsController?.window)
    }

    // MARK: Helpers

    func layoutProblems(in root: NSView) -> [String] {
        var problems: [String] = []
        func name(_ view: NSView, _ text: String) -> String {
            "\(view.identifier?.rawValue ?? String(describing: type(of: view))) \"\(text.prefix(40))\""
        }
        func visit(_ view: NSView) {
            guard !view.isHidden, view.alphaValue > 0.01 else { return }
            if view is NSClipView { return }
            if let label = view as? NSTextField, !label.isEditable, !label.stringValue.isEmpty, label.frame.width > 0 {
                let wraps = (label.cell?.wraps ?? false) && label.maximumNumberOfLines != 1
                if wraps {
                    let needed = label.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: label.frame.width,
                                                                        height: .greatestFiniteMagnitude)).height ?? 0
                    if needed > label.frame.height + 1.5 { problems.append("cut off: " + name(label, label.stringValue)) }
                } else if label.fittingSize.width > label.frame.width + 1.5 {
                    problems.append("truncated: " + name(label, label.stringValue))
                }
            }
            if let button = view as? NSButton, !button.title.isEmpty, button.frame.width > 0 {
                let font = AereTheme.nsBodyFont(size: 13, weight: .semibold)
                if (button.title as NSString).size(withAttributes: [.font: font]).width + 8 > button.frame.width {
                    problems.append("button narrower than its title: " + name(button, button.title))
                }
            }
            if let tab = view as? SettingsTabButton {
                let font = AereTheme.nsBodyFont(size: 11, weight: .semibold)
                if (tab.tabTitle as NSString).size(withAttributes: [.font: font]).width + 8 > tab.frame.width {
                    problems.append("tab title wider than its tab: " + tab.tabTitle)
                }
            }
            if (view is NSTextField || view is NSButton), let parent = view.superview, !(parent is NSClipView),
               !parent.bounds.insetBy(dx: -1, dy: -1).contains(view.frame), view.frame.width > 0 {
                problems.append("outside its parent: " + name(view, (view as? NSTextField)?.stringValue ?? (view as? NSButton)?.title ?? ""))
            }
            view.subviews.forEach(visit)
        }
        visit(root)
        return problems
    }
}
