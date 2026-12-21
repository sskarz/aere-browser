@testable import Aere_Browser
import AppKit
import Foundation
import WebKit
import XCTest

/// Settings and control audits: every setting is pressed and persists across a relaunch, every card fits in Light and Dark,
/// and every sidebar / page-tool button does what it says.
@MainActor
final class AuditsE2ETests: AereE2ETestCase {
    /// Search engine choice, ask-where-to-save downloads and the notification-requests switch change behaviour and persist.
    ///
    /// Merged from: SettingsAuditE2ETests.testSearchEngineChoiceChangesSearchURLsAndPersists, SettingsAuditE2ETests.testAskWhereToSaveDownloadsAsksAndPersists, SettingsAuditE2ETests.testNotificationRequestsSwitchDeniesAskingAndPersists.
    func testSearchEngineDownloadsAndNotificationSettings() async throws {
        try await freshScenario("SettingsAudit.testSearchEngineChoiceChangesSearchURLsAndPersists", first: true) { try await self.settingsAudit_searchEngineChoiceChangesSearchURLsAndPersists() }
        try await freshScenario("SettingsAudit.testAskWhereToSaveDownloadsAsksAndPersists") { try await self.settingsAudit_askWhereToSaveDownloadsAsksAndPersists() }
        try await freshScenario("SettingsAudit.testNotificationRequestsSwitchDeniesAskingAndPersists") { try await self.settingsAudit_notificationRequestsSwitchDeniesAskingAndPersists() }
    }

    /// The blocking switch covers every Space; translation settings persist and their card fits.
    ///
    /// Merged from: SettingsAuditE2ETests.testBlockingSwitchCoversEverySpaceAndPersists, SettingsAuditE2ETests.testTranslationSettingsPersistAndCardFits.
    func testBlockingAndTranslationSettings() async throws {
        try await freshScenario("SettingsAudit.testBlockingSwitchCoversEverySpaceAndPersists", first: true) { try await self.settingsAudit_blockingSwitchCoversEverySpaceAndPersists() }
        try await freshScenario("SettingsAudit.testTranslationSettingsPersistAndCardFits") { try await self.settingsAudit_translationSettingsPersistAndCardFits() }
    }

    /// Default-browser, import and replay buttons; the Settings pane fits in Light and Dark.
    ///
    /// Merged from: SettingsAuditE2ETests.testDefaultBrowserImportAndReplayButtons, SettingsAuditE2ETests.testSettingsPaneFitsInLightAndDark.
    func testDefaultBrowserButtonsAndSettingsPaneFit() async throws {
        try await freshScenario("SettingsAudit.testDefaultBrowserImportAndReplayButtons", first: true) { try await self.settingsAudit_defaultBrowserImportAndReplayButtons() }
        try await freshScenario("SettingsAudit.testSettingsPaneFitsInLightAndDark") { try await self.settingsAudit_settingsPaneFitsInLightAndDark() }
    }

    /// Every card fits in Light and Dark.
    ///
    /// Merged from: SettingsAuditE2ETests.testEveryCardFitsInLightAndDark.
    func testEveryCardFitsInLightAndDark() async throws {
        try await freshScenario("SettingsAudit.testEveryCardFitsInLightAndDark", first: true) { try await self.settingsAudit_everyCardFitsInLightAndDark() }
    }

    /// The refresh-rate switch reaches web views (skips on a WebKit without the feature).
    ///
    /// Merged from: SettingsAuditE2ETests.testRefreshRateSwitchReachesWebViewsAndPersists.
    func testRefreshRateSwitchReachesWebViews() async throws {
        try await freshScenario("SettingsAudit.testRefreshRateSwitchReachesWebViewsAndPersists", first: true) { try await self.settingsAudit_refreshRateSwitchReachesWebViewsAndPersists() }
    }

    /// Always-reduce-motion stills the loading mark (skips when the system setting is on).
    ///
    /// Merged from: SettingsAuditE2ETests.testAlwaysReduceMotionStillsTheLoadingMarkAndPersists.
    func testAlwaysReduceMotionStillsTheLoadingMark() async throws {
        try await freshScenario("SettingsAudit.testAlwaysReduceMotionStillsTheLoadingMarkAndPersists", first: true) { try await self.settingsAudit_alwaysReduceMotionStillsTheLoadingMarkAndPersists() }
    }

    /// Sidebar buttons and the start page; find close, Peek and Little Arc forward buttons.
    ///
    /// Merged from: ControlsAuditE2ETests.testSidebarButtonsAndTheStartPage, ControlsAuditE2ETests.testFindCloseAndPeekAndLittleArcForwardButtons.
    func testSidebarButtonsStartPageAndFindPeekLittleArcButtons() async throws {
        try await freshScenario("ControlsAudit.testSidebarButtonsAndTheStartPage", first: true) { try await self.controlsAudit_sidebarButtonsAndTheStartPage() }
        try await freshScenario("ControlsAudit.testFindCloseAndPeekAndLittleArcForwardButtons") { try await self.controlsAudit_findCloseAndPeekAndLittleArcForwardButtons() }
    }

    /// Delete Space / folder / move to top / split menus; Space delete, incognito, archive and site reset buttons.
    ///
    /// Merged from: ControlsAuditE2ETests.testDeleteSpaceFolderMoveToTopAndSplitMenus, ControlsAuditE2ETests.testSpaceDeleteIncognitoArchiveAndSiteResetButtons.
    /// Guards lessons: #98.
    func testSpaceFolderSplitMenusAndDeleteResetButtons() async throws {
        try await freshScenario("ControlsAudit.testDeleteSpaceFolderMoveToTopAndSplitMenus (#98)", first: true) { try await self.controlsAudit_deleteSpaceFolderMoveToTopAndSplitMenus() }
        try await freshScenario("ControlsAudit.testSpaceDeleteIncognitoArchiveAndSiteResetButtons") { try await self.controlsAudit_spaceDeleteIncognitoArchiveAndSiteResetButtons() }
    }

    // MARK: - From SettingsAuditE2ETests
    // (M10) Every Settings control used the way a person uses it: press the real control, look at what changes in
    // the browser, relaunch with the same storage and check it stuck. Plus a layout audit of the Settings pane and
    // every overlay card in Light and Dark (labels that truncate, wrap past their frame or sit outside their card).

    /// The Settings pane in its own window, as the Settings scene shows it.
    func openSettings(dark: Bool = false) -> (NSWindow, AereSettingsPaneView) {
        let pane = AereSettingsPaneView(frame: NSRect(x: 0, y: 0, width: AereSettingsTabsView.pageWidth, height: AereSettingsPaneView.height))
        let window = NSWindow(contentRect: pane.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.animationBehavior = .none
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        window.contentView = pane
        window.orderBack(nil)
        pane.layoutSubtreeIfNeeded()
        return (window, pane)
    }

    /// Suggestions for `query` as typed into a new-tab Command Bar (never run: these are real engines).
    func searchSuggestion(for query: String, in browser: BrowserWindowController,
                                  window: NSWindow) throws -> CommandBarSuggestion? {
        if commandBarPanel() == nil {
            XCTAssertTrue(driver.sendKeyEquivalent(characters: "t", modifierFlags: .command, in: window))
        }
        try typeInCommandBar(query)
        return browser.commandBar.suggestions.first { $0.kind == .search }
    }

    /// Esc as a real key press to whatever has focus (the field editor, the page or the window).
    func pressEscape(in window: NSWindow) {
        driver.pressKey("\u{1b}", keyCode: 53, in: window)
    }

    /// Static text that doesn't fit: a single-line label narrower than its text (it shows "…"), a wrapping label
    /// shorter than its text, a button narrower than its title, or a label outside its parent.
    func layoutProblems(in root: NSView, allowTruncation: Set<String> = []) -> [String] {
        var problems: [String] = []
        func name(_ view: NSView, _ text: String) -> String {
            "\(view.identifier?.rawValue ?? String(describing: type(of: view))) \"\(text.prefix(40))\""
        }
        func visit(_ view: NSView) {
            guard !view.isHidden, view.alphaValue > 0.01 else { return }
            if view is WKWebView || view is NSClipView { return }
            if let label = view as? NSTextField, !label.isEditable, !label.stringValue.isEmpty, label.frame.width > 0,
               !allowTruncation.contains(label.identifier?.rawValue ?? "") {
                let cell = label.cell
                let wraps = (cell?.wraps ?? false) && label.maximumNumberOfLines != 1
                if wraps {
                    let needed = cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: label.frame.width,
                                                                  height: .greatestFiniteMagnitude)).height ?? 0
                    if needed > label.frame.height + 1.5 { problems.append("cut off: " + name(label, label.stringValue)) }
                } else if label.fittingSize.width > label.frame.width + 1.5 {
                    problems.append("truncated (\(Int(label.fittingSize.width)) > \(Int(label.frame.width))): "
                                    + name(label, label.stringValue))
                }
            }
            // A button's title (measured in the Scribble button font, semibold being the widest) needs a few
            // points of margin; the intrinsic size adds generous padding that compact buttons ("Aa") don't use.
            if let button = view as? NSButton, !button.title.isEmpty, button.frame.width > 0 {
                let font = AereTheme.nsBodyFont(size: 13, weight: .semibold)
                let text = (button.title as NSString).size(withAttributes: [.font: font]).width
                if text + 8 > button.frame.width { problems.append("button narrower than its title: " + name(button, button.title)) }
            }
            if (view is NSTextField || view is NSButton), let parent = view.superview, !(parent is NSClipView),
               !parent.bounds.insetBy(dx: -1, dy: -1).contains(view.frame), view.frame.width > 0 {
                problems.append("outside its parent: " + name(view, (view as? NSTextField)?.stringValue ?? ""))
            }
            view.subviews.forEach(visit)
        }
        visit(root)
        return problems
    }

    /// Each engine in the picker decides the Command Bar's search row (title, host and URL); the choice survives
    /// a relaunch. Nothing is opened: the search rows point at real engines.
    func settingsAudit_searchEngineChoiceChangesSearchURLsAndPersists() async throws {
        let storage = UUID()
        let environment = ["AERE_SEARCH_URL_TEMPLATE": "none"]
        var window = relaunchSession(storageID: storage, arguments: ["-AppleInterfaceStyle", "Light"],
                                     environment: environment)
        var browser = try browser
        let (settingsWindow, pane) = openSettings()
        defer { settingsWindow.orderOut(nil) }
        XCTAssertEqual(AereSettings.shared.searchEngine, .google, "Google by default")
        XCTAssertEqual(pickerItems("aere.settings.searchEngine", in: settingsWindow).count, SearchEngine.allCases.count)

        let expected: [(SearchEngine, String, String)] = [
            (.google, "www.google.com", "/search"), (.duckDuckGo, "duckduckgo.com", "/"),
            (.bing, "www.bing.com", "/search"), (.kagi, "kagi.com", "/search"),
            (.ecosia, "www.ecosia.org", "/search"), (.brave, "search.brave.com", "/search"),
        ]
        for (engine, host, path) in expected {
            try choose("aere.settings.searchEngine.\(engine.rawValue)", inPicker: "aere.settings.searchEngine",
                       in: settingsWindow)
            XCTAssertEqual(AereSettings.shared.searchEngine, engine)
            XCTAssertEqual(pane.searchPicker.button.accessibilityValue() as? String, engine.displayName)
            XCTAssertTrue(pane.searchPicker.title.hasPrefix(engine.displayName), "The picker shows \(engine.displayName)")
            let suggestion = try XCTUnwrap(searchSuggestion(for: "macOS tips", in: browser, window: window),
                                           "A search row for \(engine)")
            // The row names the site without "www.".
            let shownHost = host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
            XCTAssertEqual(suggestion.subtitle, "Search \(shownHost)")
            guard case .open(let url) = suggestion.action else { return XCTFail("Search rows open a URL") }
            let components = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false))
            XCTAssertEqual(components.scheme, "https")
            XCTAssertEqual(components.host, host)
            XCTAssertEqual(components.path, path)
            let raw = components.percentEncodedQueryItems?.first { $0.name == "q" }?.value
            XCTAssertEqual(raw.flatMap { $0.replacingOccurrences(of: "+", with: " ").removingPercentEncoding }, "macOS tips",
                           "\(engine) gets the query")
        }
        pressEscape(in: commandBarPanel() ?? window)
        // Characters that mean something in a query string arrive as typed.
        let tricky = try XCTUnwrap(searchSuggestion(for: "C++ & Swift?", in: browser, window: window))
        guard case .open(let trickyURL) = tricky.action else { return XCTFail("Search rows open a URL") }
        let trickyRaw = URLComponents(url: trickyURL, resolvingAgainstBaseURL: false)?
            .percentEncodedQueryItems?.first { $0.name == "q" }?.value
        XCTAssertEqual(trickyRaw, "C%2B%2B+%26+Swift%3F")
        pressEscape(in: commandBarPanel() ?? window)
        XCTAssertNil(browser.selectedTab, "Nothing was opened (no search ran)")

        // Kagi, then relaunch: the choice is read back from this storage's defaults.
        try choose("aere.settings.searchEngine.kagi", inPicker: "aere.settings.searchEngine", in: settingsWindow)
        settingsWindow.orderOut(nil)
        window = relaunchSession(storageID: storage, arguments: ["-AppleInterfaceStyle", "Light"], environment: environment)
        browser = try self.browser
        XCTAssertEqual(AereSettings.shared.searchEngine, .kagi, "The engine survives a relaunch")
        let (again, againPane) = openSettings()
        defer { again.orderOut(nil) }
        XCTAssertTrue(againPane.searchPicker.title.hasPrefix("Kagi"))
        let suggestion = try XCTUnwrap(searchSuggestion(for: "WebKit", in: browser, window: window))
        XCTAssertEqual(suggestion.subtitle, "Search kagi.com")
        pressEscape(in: commandBarPanel() ?? window)

        // A new storage starts on Google again (settings are per launch's defaults suite).
        _ = relaunchSession(storageID: nil, environment: environment)
        XCTAssertEqual(AereSettings.shared.searchEngine, .google)
    }

    /// "Ask where to save each download" makes the next download ask (a save panel the test answers), and survives
    /// a relaunch; off again, downloads go straight to the Downloads folder.
    func settingsAudit_askWhereToSaveDownloadsAsksAndPersists() async throws {
        let storage = UUID()
        relaunchSession(storageID: storage, arguments: ["-AppleInterfaceStyle", "Light"])
        let engine = try XCTUnwrap(try browser.engine as? WebKitTabEngine)
        let output = URL(fileURLWithPath: "/tmp/aere-m12b-settings-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: output) }
        engine.savePanelResponder = { output.appendingPathComponent("picked-\($0.suggestedFilename)") }

        let (settingsWindow, pane) = openSettings()
        defer { settingsWindow.orderOut(nil) }
        XCTAssertFalse(pane.askDownloadsToggle.isOn, "Off by default")
        press("aere.settings.askDownloadLocationToggle", in: settingsWindow)
        XCTAssertTrue(pane.askDownloadsToggle.isOn)
        XCTAssertTrue(AereSettings.shared.askWhereToSaveDownloads)
        try browser.openTab(url: fixtureURL("/download/sample.txt"))
        let picked = output.appendingPathComponent("picked-aere-sample.txt")
        let asked = await waitUntil(timeout: 10) {
            engine.downloads.items.first { $0.destination == picked }?.status == .finished
        }
        XCTAssertTrue(asked, "On: the download asks where and goes there")
        XCTAssertEqual(engine.savePanelRequests.map(\.purpose), [.download])

        settingsWindow.orderOut(nil)
        relaunchSession(storageID: storage, arguments: ["-AppleInterfaceStyle", "Light"])
        XCTAssertTrue(AereSettings.shared.askWhereToSaveDownloads, "The switch survives a relaunch")
        let (again, againPane) = openSettings()
        defer { again.orderOut(nil) }
        XCTAssertTrue(againPane.askDownloadsToggle.isOn)
        press("aere.settings.askDownloadLocationToggle", in: again)
        XCTAssertFalse(AereSettings.shared.askWhereToSaveDownloads)
        let relaunched = try XCTUnwrap(try browser.engine as? WebKitTabEngine)
        // The first one is still in the list after the relaunch.
        XCTAssertEqual(relaunched.downloads.items.map(\.destination?.lastPathComponent), [picked.lastPathComponent])
        try browser.openTab(url: fixtureURL("/download/sample.txt"))
        func second() -> DownloadItem? { relaunched.downloads.items.first { $0.destination?.lastPathComponent != picked.lastPathComponent } }
        let plain = await waitUntil(timeout: 10) { second()?.status == .finished }
        XCTAssertTrue(plain)
        XCTAssertEqual(second()?.destination?.deletingLastPathComponent().standardizedFileURL,
                       AereAppController.shared.launchOptions.downloadsDirectory.standardizedFileURL, "Off: the Downloads folder")
        XCTAssertTrue(relaunched.savePanelRequests.isEmpty, "Off: no panel")
    }

    /// "Allow websites to ask to send notifications" (on by default): off, an open page reads "denied" and a real
    /// click on its "turn on" button asks nothing; the switch survives a relaunch; on again, the page can ask.
    func settingsAudit_notificationRequestsSwitchDeniesAskingAndPersists() async throws {
        let storage = UUID()
        let window = relaunchSession(storageID: storage, arguments: ["-AppleInterfaceStyle", "Light"])
        let page = """
            <!doctype html><html><head><meta charset="utf-8"><title>Ask</title></head><body style="margin: 0">
            <button id="ask" style="position: absolute; left: 20px; top: 20px; width: 200px; height: 40px">Ask</button>
            <script>window.answers = [];
            document.getElementById('ask').addEventListener('click', () => {
              Notification.requestPermission().then((p) => window.answers.push(p));
            });</script></body></html>
            """
        fixtureServer.registerRoute("/m12e/settings-ask") { _ in .html(page) }
        let tab = try await openTabAndWait(fixtureURL("/m12e/settings-ask"))
        let (settingsWindow, pane) = openSettings()
        defer { settingsWindow.orderOut(nil) }
        XCTAssertTrue(pane.notificationRequestsToggle.isOn, "On by default")
        press("aere.settings.notificationRequestsToggle", in: settingsWindow)
        XCTAssertFalse(pane.notificationRequestsToggle.isOn)
        XCTAssertFalse(AereSettings.shared.allowsNotificationRequests)
        let denied = await waitUntilAsync { (try? await self.jsString("Notification.permission", in: tab)) == "denied" }
        XCTAssertTrue(denied, "Off: the open page reads denied")
        let clicked = try await clickElement("#ask", in: webView(of: tab))
        XCTAssertTrue(clicked)
        let answered = await waitUntilAsync { ((try? await self.js("window.answers", in: tab)) as? [String]) == ["denied"] }
        XCTAssertTrue(answered, "Off: denied without asking")
        XCTAssertNil(driver.findView(identifier: "aere.notificationPrompt", in: window), "Off: no prompt")

        settingsWindow.orderOut(nil)
        let relaunched = relaunchSession(storageID: storage, arguments: ["-AppleInterfaceStyle", "Light"])
        fixtureServer.registerRoute("/m12e/settings-ask") { _ in .html(page) }
        XCTAssertFalse(AereSettings.shared.allowsNotificationRequests, "The switch survives a relaunch")
        let (again, againPane) = openSettings()
        defer { again.orderOut(nil) }
        XCTAssertFalse(againPane.notificationRequestsToggle.isOn)
        press("aere.settings.notificationRequestsToggle", in: again)
        XCTAssertTrue(AereSettings.shared.allowsNotificationRequests)
        let next = try await openTabAndWait(fixtureURL("/m12e/settings-ask"))
        let asks = try await jsString("Notification.permission", in: next)
        XCTAssertEqual(asks, "default", "On: the page can ask")
        _ = try await clickElement("#ask", in: webView(of: next))
        let prompt = await waitUntil { self.driver.findView(identifier: "aere.notificationPrompt", in: relaunched) != nil }
        XCTAssertTrue(prompt, "On: the prompt appears")
    }

    /// "Block ads and trackers in every Space" switches every Space (not just the current one), the ad fixture
    /// shows it, and it survives a relaunch.
    func settingsAudit_blockingSwitchCoversEverySpaceAndPersists() async throws {
        let storage = UUID()
        relaunchSession(storageID: storage, arguments: ["-AppleInterfaceStyle", "Light"])
        var browser = try browser
        try await waitForContentBlocker()
        let other = try browser.workspace.createSpace(name: "Reading", theme: .green)
        let tab = try await openTabAndWait(fixtureURL("/ad-tracker-page"))
        var (report, _) = try await adReport(tab)
        XCTAssertEqual(report, "first,custom", "Blocked by default")

        var (settingsWindow, pane) = openSettings()
        XCTAssertTrue(pane.contentBlockingToggle.isOn)
        press("aere.settings.contentBlockingToggle", in: settingsWindow)
        XCTAssertFalse(pane.contentBlockingToggle.isOn)
        let blocking = try XCTUnwrap(browser.workspace.contentBlocking)
        for space in browser.workspace.spaces {
            XCTAssertFalse(blocking.isEnabled(inSpace: space.id), "Off in \(space.name)")
        }
        let token = try await loadToken(of: tab)
        tab.reload()
        (report, _) = try await adReport(tab, after: token)
        XCTAssertEqual(report, "first,ad,custom", "Ads run with blocking off")
        settingsWindow.orderOut(nil)

        relaunchSession(storageID: storage, arguments: ["-AppleInterfaceStyle", "Light"])
        browser = try self.browser
        let restored = try XCTUnwrap(browser.workspace.contentBlocking)
        XCTAssertFalse(restored.isEnabled(inSpace: other.id), "Off survives a relaunch (other Space)")
        XCTAssertFalse(restored.isEnabled(inSpace: browser.currentSpaceID), "Off survives a relaunch (current Space)")
        (settingsWindow, pane) = openSettings()
        defer { settingsWindow.orderOut(nil) }
        XCTAssertFalse(pane.contentBlockingToggle.isOn)
        // One Space back on by itself: the switch reads "not every Space" and one press turns them all on.
        restored.setEnabled(true, inSpace: other.id)
        pane.refresh()
        XCTAssertFalse(pane.contentBlockingToggle.isOn, "Only on when every Space blocks")
        press("aere.settings.contentBlockingToggle", in: settingsWindow)
        XCTAssertTrue(browser.workspace.spaces.allSatisfy { restored.isEnabled(inSpace: $0.id) })
    }

    /// The translate card's settings: the target language and "Always translate French" are pressed on the card,
    /// survive a relaunch with the same storage, and the card reads them back; the card's labels fit in Light and
    /// Dark, in the plain and the download states (fake translator: nothing is downloaded).
    func settingsAudit_translationSettingsPersistAndCardFits() async throws {
        let storage = UUID()
        func registerFrench() {
            fixtureServer.registerRoute("/m12d/audit-fr") { _ in
                .html("""
                <!doctype html><html lang="fr"><head><meta charset="utf-8"><title>Le Jardin</title></head>
                <body><h1 id="h">Bonjour le monde</h1><p>Le chat est sur la maison.</p></body></html>
                """)
            }
        }
        var window = relaunchSession(storageID: storage, arguments: ["-AppleInterfaceStyle", "Light"])
        registerFrench()
        var browser = try browser
        var tab = try await openTabAndWait(fixtureURL("/m12d/audit-fr"))
        var detected = await waitUntil { tab.state.pageLanguage == "fr" }
        XCTAssertTrue(detected)
        XCTAssertTrue(driver.pressElement(identifier: "aere.translateButton", in: window))
        _ = await waitUntil { (self.driver.findView(identifier: "aere.translateCard", in: window) as? TranslateCard)?.model.availability != nil }
        XCTAssertNil(AereSettings.shared.translationTarget, "No target chosen yet: the preferred language")
        XCTAssertTrue(AereSettings.shared.alwaysTranslateLanguages.isEmpty)
        try choose("aere.translateTarget.de", inPicker: "aere.translateTargetPicker", in: window)
        XCTAssertEqual(AereSettings.shared.translationTarget, "de")
        let always = try toggle("aere.translateAlwaysToggle", in: window)
        XCTAssertFalse(always.isOn)
        always.performClick(nil)
        XCTAssertTrue(always.isOn)
        XCTAssertEqual(AereSettings.shared.alwaysTranslateLanguages, ["fr"])
        browser.dismissOverlay()

        relaunchSession(storageID: storage, arguments: ["-AppleInterfaceStyle", "Light"])
        registerFrench()
        XCTAssertEqual(AereSettings.shared.translationTarget, "de", "The target survives a relaunch")
        XCTAssertEqual(AereSettings.shared.alwaysTranslateLanguages, ["fr"], "Always translate survives a relaunch")
        browser = try self.browser
        window = try XCTUnwrap(browser.window)
        tab = try await openTabAndWait(fixtureURL("/m12d/audit-fr"))
        let translated = await waitUntil(timeout: 10) { tab.state.translation.phase == .translated }
        XCTAssertTrue(translated, "The French page translates as it loads")
        XCTAssertTrue(driver.pressElement(identifier: "aere.translateButton", in: window))
        _ = await waitUntil { (self.driver.findView(identifier: "aere.translateCard", in: window) as? TranslateCard)?.model.availability != nil }
        XCTAssertTrue(try toggle("aere.translateAlwaysToggle", in: window).isOn, "The card reads it back")
        XCTAssertEqual(driver.findView(identifier: "aere.translateTargetPicker", in: window)?.accessibilityValue() as? String, "de")
        try toggle("aere.translateAlwaysToggle", in: window).performClick(nil)
        XCTAssertTrue(AereSettings.shared.alwaysTranslateLanguages.isEmpty)
        browser.dismissOverlay()

        // Layout in Light and Dark, plain and needing a download.
        var report: [String] = []
        for dark in [false, true] {
            let mode = dark ? "dark" : "light"
            window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", dark ? "Dark" : "Light"])
            registerFrench()
            browser = try self.browser
            let translator = try XCTUnwrap((browser.engine as? WebKitTabEngine)?.translation?.fake)
            tab = try await openTabAndWait(fixtureURL("/m12d/audit-fr"))
            detected = await waitUntil { tab.state.pageLanguage == "fr" }
            XCTAssertTrue(detected)
            for (state, status) in [("plain", TranslationAvailability.installed), ("download", .downloadable)] {
                translator.setStatus(status, from: "fr", to: "en")
                XCTAssertTrue(driver.pressElement(identifier: "aere.translateButton", in: window))
                let shown = await waitUntil {
                    (self.driver.findView(identifier: "aere.translateCard", in: window) as? TranslateCard)?.model.availability == status
                }
                XCTAssertTrue(shown, "The card shows (\(state), \(mode))")
                guard let card = driver.findView(identifier: "aere.translateCard", in: window) else { continue }
                window.contentView?.layoutSubtreeIfNeeded()
                report += layoutProblems(in: card).map { "translate-\(state) (\(mode)): \($0)" }
                XCTAssertTrue(window.contentView!.bounds.contains(card.convert(card.bounds, to: window.contentView)),
                              "The card sits inside the window (\(state), \(mode))")
                saveSnapshot(window: window, "m12d-audit-card-\(state)-\(mode)")
                browser.dismissOverlay()
                _ = await waitUntil { self.driver.findView(identifier: "aere.translateCard", in: window) == nil }
            }
        }
        XCTAssertTrue(report.isEmpty, "Layout problems:\n" + report.joined(separator: "\n"))
    }

    /// Default browser is counted (never asked of macOS under tests) and the note says what happened; Import
    /// opens onboarding at the import step; Replay at the start. Neither opens a second browser window.
    func settingsAudit_defaultBrowserImportAndReplayButtons() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light", "--onboarding-manual-clock"])
        _ = window
        let app = AereAppController.shared
        let (settingsWindow, _) = openSettings()
        defer { settingsWindow.orderOut(nil) }
        let note = try XCTUnwrap(driver.findView(identifier: "aere.settings.defaultBrowserNote", in: settingsWindow) as? NSTextField)
        XCTAssertEqual(note.stringValue, "macOS asks you to confirm.")
        XCTAssertEqual(app.defaultBrowserRequestCount, 0)
        press("aere.settings.defaultBrowserButton", in: settingsWindow)
        XCTAssertEqual(app.defaultBrowserRequestCount, 1, "Counted, not sent to macOS, under tests")
        XCTAssertTrue(note.stringValue.hasPrefix("Asked macOS"), "The note says what happened: \(note.stringValue)")
        settingsWindow.contentView?.layoutSubtreeIfNeeded()
        let needed = try XCTUnwrap(note.cell).cellSize(forBounds: NSRect(x: 0, y: 0, width: note.frame.width, height: 10_000)).height
        XCTAssertGreaterThanOrEqual(note.frame.height, needed - 1, "The longer note fits: every line of it shows")

        press("aere.settings.importButton", in: settingsWindow)
        var controller = try XCTUnwrap(onboarding, "Import opens onboarding")
        XCTAssertEqual(controller.timeline.scene, .importData, "…at the import step")
        controller.skip()
        controller.advance(by: OnboardingTimeline.exitDuration + 0.1)
        let closed = await waitUntilAsync(timeout: 5) { self.onboarding == nil }
        XCTAssertTrue(closed)

        press("aere.settings.replayOnboardingButton", in: settingsWindow)
        controller = try XCTUnwrap(onboarding, "Replay opens onboarding")
        XCTAssertEqual(controller.timeline.scene, .welcome)
        controller.skip()
        controller.advance(by: OnboardingTimeline.exitDuration + 0.1)
        _ = await waitUntilAsync(timeout: 5) { self.onboarding == nil }
        XCTAssertEqual(app.browserControllers.count, 1, "No extra browser window")
        XCTAssertEqual(app.defaultBrowserRequestCount, 1)
        XCTAssertFalse(NSApp.isActive)
    }

    func settingsAudit_settingsPaneFitsInLightAndDark() async throws {
        for dark in [false, true] {
            relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", dark ? "Dark" : "Light"])
            let (settingsWindow, pane) = openSettings(dark: dark)
            defer { settingsWindow.orderOut(nil) }
            let mode = dark ? "dark" : "light"
            XCTAssertEqual(layoutProblems(in: pane), [], "Settings (\(mode))")
            let lowest = pane.subviews.filter { !$0.isHidden }.map(\.frame.maxY).max() ?? 0
            XCTAssertLessThanOrEqual(lowest, pane.bounds.height - 8, "Nothing hangs off the bottom (\(mode))")
            // The longer note after "Make Aere your default browser" still fits.
            press("aere.settings.defaultBrowserButton", in: settingsWindow)
            pane.layoutSubtreeIfNeeded()
            XCTAssertEqual(layoutProblems(in: pane), [], "Settings after the default-browser note (\(mode))")
            saveSnapshot(of: pane, "m10-settings-\(mode)")
        }
    }

    /// Opens every overlay card (and the find bar, Reader, Peek, the Command Bar and Little Arc) and checks its
    /// labels in Light and Dark, saving a snapshot of each.
    func settingsAudit_everyCardFitsInLightAndDark() async throws {
        var report: [String] = []
        for dark in [false, true] {
            let mode = dark ? "dark" : "light"
            let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", dark ? "Dark" : "Light"])
            let browser = try browser
            let workspace = browser.workspace
            let article = try await openTabAndWait(fixtureURL("/article"))
            let folder = workspace.newFolder(in: browser.currentSpace, name: "Reading list")
            let readerReady = await waitUntil { article.state.isReaderAvailable }
            XCTAssertTrue(readerReady, "The article offers Reader")

            let cards: [(String, String, () -> Void)] = [
                ("space-editor", "aere.spaceEditorPopover", { browser.showSpaceEditor(editing: browser.currentSpaceID) }),
                ("new-space", "aere.spaceEditorPopover", { browser.showSpaceEditor(editing: nil) }),
                ("profile-switcher", "aere.profileSwitcher", { browser.showProfileSwitcher() }),
                ("profiles-manager", "aere.profilesManagerSheet", { browser.showProfilesManager() }),
                ("archive", "aere.libraryCard", { browser.showArchiveDrawer() }),
                ("rename-space", "aere.renameCard", { browser.showRenameSpace(browser.currentSpaceID) }),
                ("air-traffic", "aere.atcRulesCard", { browser.showAirTrafficControl() }),
                ("content-blocking", "aere.contentBlockingCard", { browser.showContentBlocking() }),
                ("boosts", "aere.boostsEditor", { browser.showBoosts() }),
                ("extensions", "aere.extensionsManager", { browser.showExtensions() }),
                ("downloads", "aere.libraryCard", { browser.showDownloads() }),
                ("site-settings", "aere.sitePermissionsCard", { browser.showSiteSettings() }),
            ]
            for (name, identifier, open) in cards {
                open()
                let shown = await waitUntil { self.driver.findView(identifier: identifier, in: window) != nil }
                guard shown, let card = driver.findView(identifier: identifier, in: window) else {
                    XCTFail("\(name) didn't open (\(mode))")
                    continue
                }
                window.contentView?.layoutSubtreeIfNeeded()
                let problems = layoutProblems(in: card)
                report += problems.map { "\(name) (\(mode)): \($0)" }
                XCTAssertTrue(window.contentView!.bounds.contains(card.convert(card.bounds, to: window.contentView)),
                              "\(name) sits inside the window (\(mode))")
                saveSnapshot(window: window, "m10-card-\(name)-\(mode)")
                browser.dismissOverlay()
                let gone = await waitUntil { self.driver.findView(identifier: identifier, in: window) == nil }
                XCTAssertTrue(gone, "\(name) closes")
            }

            // Find bar, Reader and Peek (they sit over the page card).
            browser.selectTab(id: article.id)
            browser.showFind()
            let find = try XCTUnwrap(driver.findView(identifier: "aere.findBar", in: window))
            report += layoutProblems(in: find).map { "find (\(mode)): \($0)" }
            await saveComposedSnapshot(window: window, "m10-card-find-\(mode)")
            pressEscape(in: window)
            let findClosed = await waitUntil { !browser.isFindBarVisible }
            XCTAssertTrue(findClosed, "Esc closes the find bar")
            let readable = await waitUntil { article.state.isReaderAvailable }
            XCTAssertTrue(readable)
            browser.showReader()
            _ = await waitUntil { self.driver.findView(identifier: "aere.readerOverlay", in: window) != nil }
            let reader = try XCTUnwrap(driver.findView(identifier: "aere.readerOverlay", in: window))
            report += layoutProblems(in: reader).map { "reader (\(mode)): \($0)" }
            saveSnapshot(window: window, "m10-card-reader-\(mode)")
            pressEscape(in: window)
            let readerClosed = await waitUntil { self.driver.findView(identifier: "aere.readerOverlay", in: window) == nil }
            XCTAssertTrue(readerClosed, "Esc closes Reader")
            browser.showPeek(fixtureURL("/page-b"))
            let peeked = await waitUntil { self.driver.findView(identifier: "aere.peekOverlay", in: window) != nil }
            XCTAssertTrue(peeked)
            if let peek = driver.findView(identifier: "aere.peekOverlay", in: window) {
                try? await Task.sleep(for: .milliseconds(500))
                report += layoutProblems(in: peek).map { "peek (\(mode)): \($0)" }
                await saveComposedSnapshot(window: window, "m10-card-peek-\(mode)")
            }
            pressEscape(in: window)
            let peekClosed = await waitUntil { self.driver.findView(identifier: "aere.peekOverlay", in: window) == nil }
            XCTAssertTrue(peekClosed, "Esc closes Fold")

            // Command Bar with a few rows.
            XCTAssertTrue(driver.sendKeyEquivalent(characters: "t", modifierFlags: .command, in: window))
            try typeInCommandBar("air traffic")
            let panel = try XCTUnwrap(commandBarPanel())
            panel.contentView?.layoutSubtreeIfNeeded()
            if let content = panel.contentView {
                report += layoutProblems(in: content).map { "command bar (\(mode)): \($0)" }
                saveSnapshot(of: content, "m10-card-command-bar-\(mode)")
            }
            pressEscape(in: panel)
            let barClosed = await waitUntil { self.commandBarPanel() == nil }
            XCTAssertTrue(barClosed, "Esc closes the Command Bar")

            // Little Arc.
            let littleArc = try XCTUnwrap(AereAppController.shared.openLittleArc(url: fixtureURL("/page-c")))
            let loaded = await waitUntil(timeout: 10) { !littleArc.tab.state.isLoading && !littleArc.tab.state.title.isEmpty }
            XCTAssertTrue(loaded)
            if let panelWindow = littleArc.window, let content = panelWindow.contentView {
                content.layoutSubtreeIfNeeded()
                report += layoutProblems(in: content).map { "little arc (\(mode)): \($0)" }
                await saveComposedSnapshot(window: panelWindow, "m10-card-little-arc-\(mode)")
                panelWindow.close()
            }
            await saveComposedSnapshot(window: window, "m10-window-\(mode)")
        }
        for line in report { print("M10-LAYOUT \(line)") }
        XCTAssertEqual(report, [], "Every card's labels fit")
    }

    /// "Smoother scrolling on 120 Hz displays" is on by default: every web view has WebKit's "near 60 fps"
    /// feature off. Off reaches the open page at once and the next new tab; it survives a relaunch.
    func settingsAudit_refreshRateSwitchReachesWebViewsAndPersists() async throws {
        let storage = UUID()
        _ = relaunchSession(storageID: storage, arguments: ["-AppleInterfaceStyle", "Light"])
        guard WebKitTabEngine.webKitFeature(WebKitTabEngine.near60FPSFeatureKey) != nil else {
            throw XCTSkip("This WebKit has no PreferPageRenderingUpdatesNear60FPSEnabled feature")
        }
        let tab = try await openTabAndWait(fixtureURL("/page-a?title=Rate"))
        let preferences = try XCTUnwrap((tab as? WebKitTab)?.webPreferences)
        XCTAssertEqual(WebKitTabEngine.prefersNear60FPS(preferences), false, "On by default: the display's full rate")
        let (settingsWindow, pane) = openSettings()
        defer { settingsWindow.orderOut(nil) }
        XCTAssertTrue(pane.refreshRateToggle.isOn, "On by default")
        press("aere.settings.refreshRateToggle", in: settingsWindow)
        XCTAssertFalse(pane.refreshRateToggle.isOn)
        XCTAssertFalse(AereSettings.shared.matchDisplayRefreshRate)
        XCTAssertEqual(WebKitTabEngine.prefersNear60FPS(preferences), true, "Off: the open page goes back to ~60 fps")
        let next = try await openTabAndWait(fixtureURL("/page-a?title=Rate2"))
        XCTAssertEqual(WebKitTabEngine.prefersNear60FPS(try XCTUnwrap((next as? WebKitTab)?.webPreferences)), true)

        settingsWindow.orderOut(nil)
        _ = relaunchSession(storageID: storage, arguments: ["-AppleInterfaceStyle", "Light"])
        XCTAssertFalse(AereSettings.shared.matchDisplayRefreshRate, "The switch survives a relaunch")
        let (again, againPane) = openSettings()
        defer { again.orderOut(nil) }
        XCTAssertFalse(againPane.refreshRateToggle.isOn)
        press("aere.settings.refreshRateToggle", in: again)
        XCTAssertTrue(AereSettings.shared.matchDisplayRefreshRate)
        let third = try await openTabAndWait(fixtureURL("/page-a?title=Rate3"))
        XCTAssertEqual(WebKitTabEngine.prefersNear60FPS(try XCTUnwrap((third as? WebKitTab)?.webPreferences)), false)
    }

    /// "Always reduce motion" stops the address pill's loading mark, and survives a relaunch.
    func settingsAudit_alwaysReduceMotionStillsTheLoadingMarkAndPersists() async throws {
        try XCTSkipIf(NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
                      "This Mac already reduces motion: the switch can't be seen to change anything")
        let storage = UUID()
        let window = relaunchSession(storageID: storage, arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        let pill = try XCTUnwrap(driver.findView(identifier: "aere.addressDisplay", in: window) as? AddressPillView)
        let tab = browser.openTab(url: fixtureURL("/hang"))
        let loading = await waitUntil { tab.state.isLoading && pill.indicator.isAnimating }
        XCTAssertTrue(loading, "A loading page animates the mark")

        let (settingsWindow, pane) = openSettings()
        defer { settingsWindow.orderOut(nil) }
        XCTAssertFalse(pane.reduceMotionToggle.isOn)
        press("aere.settings.reduceMotionToggle", in: settingsWindow)
        XCTAssertTrue(pane.reduceMotionToggle.isOn)
        XCTAssertTrue(AereSettings.shared.alwaysReduceMotion)
        XCTAssertTrue(AereTheme.reduceMotion)
        XCTAssertTrue(tab.state.isLoading, "Still loading")
        XCTAssertFalse(pill.indicator.isAnimating, "Reduce motion stills the loading mark")
        tab.stopLoading()

        settingsWindow.orderOut(nil)
        relaunchSession(storageID: storage, arguments: ["-AppleInterfaceStyle", "Light"])
        XCTAssertTrue(AereSettings.shared.alwaysReduceMotion, "The switch survives a relaunch")
        XCTAssertTrue(AereTheme.reduceMotion)
        let (again, againPane) = openSettings()
        defer { again.orderOut(nil) }
        XCTAssertTrue(againPane.reduceMotionToggle.isOn)
        press("aere.settings.reduceMotionToggle", in: again)
        XCTAssertFalse(AereSettings.shared.alwaysReduceMotion)
        XCTAssertFalse(AereTheme.reduceMotion)
    }

    // MARK: - From ControlsAuditE2ETests
    // (M10) Controls that no earlier test pressed (see `docs/features/qa-coverage.md`): each is pressed the way a
    // person would and its visible result checked — sidebar buttons, card close/forward buttons, context-menu items,
    // overlay card buttons and the permission card.

    func escape(_ window: NSWindow) {
        driver.pressKey("\u{1b}", keyCode: 53, in: commandBarPanel() ?? window)
    }

    func webViewIfLoaded(_ tab: BrowserTabHandle) -> WKWebView? { try? webView(of: tab) }

    func controlsAudit_sidebarButtonsAndTheStartPage() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser

        // The start page's New Tab button (no tab selected yet).
        let start = driver.findView(identifier: "aere.startNewTabButton", in: window)
        if start != nil {
            XCTAssertTrue(driver.pressElement(identifier: "aere.startNewTabButton", in: window))
        } else {
            // SwiftUI content: reached through accessibility.
            XCTAssertNotNil(driver.findAccessibilityElement(identifier: "aere.startNewTabButton", in: window),
                            "The start page offers New Tab")
            XCTAssertTrue(driver.pressElement(identifier: "aere.startNewTabButton", in: window))
        }
        let opened = await waitUntil { self.commandBarPanel() != nil }
        XCTAssertTrue(opened, "Start page New Tab opens the Command Bar")
        XCTAssertEqual(browser.commandBar.mode, .newTab)
        escape(window)
        _ = await waitUntil { self.commandBarPanel() == nil }

        // "+ New Tab" in Today.
        XCTAssertTrue(driver.pressElement(identifier: "aere.newTabButton", in: window))
        let barOpen = await waitUntil { self.commandBarPanel() != nil }
        XCTAssertTrue(barOpen, "+ New Tab opens the Command Bar")
        XCTAssertEqual(browser.commandBar.mode, .newTab)
        escape(window)
        _ = await waitUntil { self.commandBarPanel() == nil }

        // Back, then the Forward button.
        let tab = try await openTabAndWait(fixtureURL("/page-a"))
        tab.load(fixtureURL("/page-b"))
        _ = await waitForLoad(of: tab, title: "Page B")
        XCTAssertTrue(driver.pressElement(identifier: "aere.navBackButton", in: window))
        let back = await waitUntil { tab.state.url?.path == "/page-a" && !tab.state.isLoading }
        XCTAssertTrue(back)
        let canForward = await waitUntil {
            (self.driver.findView(identifier: "aere.navForwardButton", in: window) as? NSButton)?.isEnabled == true
        }
        XCTAssertTrue(canForward, "Forward is enabled after going back")
        XCTAssertTrue(driver.pressElement(identifier: "aere.navForwardButton", in: window))
        let forward = await waitUntil { tab.state.url?.path == "/page-b" && !tab.state.isLoading }
        XCTAssertTrue(forward, "Forward goes forward")

        // Clicking the address pill edits the current address in the Command Bar.
        XCTAssertTrue(driver.pressElement(identifier: "aere.addressDisplay", in: window))
        let editing = await waitUntil { self.commandBarPanel() != nil }
        XCTAssertTrue(editing, "The pill opens the Command Bar")
        XCTAssertEqual(browser.commandBar.mode, .currentTab)
        let input = try XCTUnwrap(driver.findView(identifier: "aere.commandBarInput", in: try XCTUnwrap(commandBarPanel()))
                                  as? NSTextField)
        XCTAssertEqual(input.stringValue, tab.state.url?.absoluteString, "…on the current address")
        escape(window)
        _ = await waitUntil { self.commandBarPanel() == nil }

        // The folder button adds an empty folder to Pinned.
        let before = browser.workspace.pinnedTree(in: browser.currentSpace, visibleOnly: false).filter { $0.item.kind == .folder }.count
        XCTAssertTrue(driver.pressElement(identifier: "aere.newFolderButton", in: window))
        let after = browser.workspace.pinnedTree(in: browser.currentSpace, visibleOnly: false).filter { $0.item.kind == .folder }.count
        XCTAssertEqual(after, before + 1, "New Folder adds a folder")
        XCTAssertFalse(NSApp.isActive)
    }

    func controlsAudit_findCloseAndPeekAndLittleArcForwardButtons() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        _ = try await openTabAndWait(fixtureURL("/find-target"))
        browser.showFind()
        XCTAssertTrue(browser.isFindBarVisible)
        XCTAssertTrue(driver.pressElement(identifier: "aere.findCloseButton", in: window))
        XCTAssertFalse(browser.isFindBarVisible, "The find bar's × closes it")

        // Peek: go to a second page inside the card, back, then Forward.
        browser.showPeek(fixtureURL("/page-a"))
        let peeked = await waitUntil { browser.peek != nil }
        XCTAssertTrue(peeked)
        let peekTab = try XCTUnwrap(browser.peek?.tab)
        _ = await waitForLoad(of: peekTab, title: "Page A")
        peekTab.load(fixtureURL("/page-b"))
        _ = await waitForLoad(of: peekTab, title: "Page B")
        XCTAssertTrue(driver.pressElement(identifier: "aere.peekBackButton", in: window))
        _ = await waitUntil { peekTab.state.url?.path == "/page-a" && !peekTab.state.isLoading }
        let forwardEnabled = await waitUntil {
            (self.driver.findView(identifier: "aere.peekForwardButton", in: window) as? NSButton)?.isEnabled == true
        }
        XCTAssertTrue(forwardEnabled, "Forward is enabled after going back")
        XCTAssertTrue(driver.pressElement(identifier: "aere.peekForwardButton", in: window))
        let peekForward = await waitUntil { peekTab.state.url?.path == "/page-b" && !peekTab.state.isLoading }
        XCTAssertTrue(peekForward, "Fold's Forward goes forward")
        escape(window)
        _ = await waitUntil { browser.peek == nil }

        // Little Arc.
        let littleArc = try XCTUnwrap(AereAppController.shared.openLittleArc(url: fixtureURL("/page-a")))
        let panel = try XCTUnwrap(littleArc.window)
        _ = await waitForLoad(of: littleArc.tab, title: "Page A")
        littleArc.tab.load(fixtureURL("/page-b"))
        _ = await waitForLoad(of: littleArc.tab, title: "Page B")
        littleArc.tab.goBack()
        _ = await waitUntil { littleArc.tab.state.url?.path == "/page-a" && !littleArc.tab.state.isLoading }
        XCTAssertTrue(driver.pressElement(identifier: "aere.littleArcForwardButton", in: panel))
        let arcForward = await waitUntil { littleArc.tab.state.url?.path == "/page-b" && !littleArc.tab.state.isLoading }
        XCTAssertTrue(arcForward, "Paper Plane's Forward goes forward")
        panel.close()
        XCTAssertFalse(NSApp.isActive)
    }

    func controlsAudit_deleteSpaceFolderMoveToTopAndSplitMenus() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        let workspace = browser.workspace

        // Delete Space (only offered with more than one).
        XCTAssertFalse(menuIdentifiers(for: .space(browser.currentSpaceID), in: browser).contains("aere.menu.deleteSpace"),
                       "The only Space can't be deleted")
        let temp = try workspace.createSpace(name: "Temp", theme: .red)
        try chooseMenuItem("aere.menu.deleteSpace", for: .space(temp.id), in: browser)
        XCTAssertTrue(driver.pressElement(identifier: "aere.spaceDeleteConfirm", in: window))
        XCTAssertNil(workspace.space(temp.id), "Delete Space removes it")

        // A pinned tab in a folder → Move to Folder ▸ Top Level, then Delete Folder.
        let tab = try await openTabAndWait(fixtureURL("/page-a"))
        workspace.pin(tab.id)
        let folder = browser.newFolder(containing: tab.id)
        XCTAssertEqual(workspace.items[tab.id]?.parentID, folder.id)
        try chooseMenuItem("aere.menu.moveToFolder.top", for: .item(tab.id), in: browser)
        XCTAssertNil(workspace.items[tab.id]?.parentID, "Top Level takes it out of the folder")
        try chooseMenuItem("aere.menu.deleteFolder", for: .item(folder.id), in: browser)
        XCTAssertNil(workspace.items[folder.id], "Delete Folder removes the folder")
        XCTAssertNotNil(workspace.items[tab.id], "…not the tab that left it")

        // Split View: Remove from Split View, then the pane's ×.
        let second = try await openTabAndWait(fixtureURL("/page-b"))
        browser.selectTab(id: tab.id)
        XCTAssertTrue(browser.addToSplit(second.id))
        XCTAssertNotNil(browser.currentSplitGroup)
        try chooseMenuItem("aere.menu.removeFromSplit", for: .item(second.id), in: browser)
        XCTAssertNil(browser.currentSplitGroup, "Removing one of two panes ends the split")
        browser.selectTab(id: tab.id)
        XCTAssertTrue(browser.addToSplit(second.id))
        let split = try XCTUnwrap(driver.findView(identifier: "aere.splitContainer", in: window))
        let shown = await waitUntil { !split.isHidden }
        XCTAssertTrue(shown)
        window.contentView?.layoutSubtreeIfNeeded()
        XCTAssertTrue(driver.pressElement(identifier: "aere.splitClosePaneButton.0", in: window))
        XCTAssertNil(browser.currentSplitGroup, "A pinned tab's pane × ends a two-pane split")
        let hidden = await waitUntil { split.isHidden }
        XCTAssertTrue(hidden)
        XCTAssertNotNil(workspace.items[tab.id], "The pinned tab stays pinned")
        XCTAssertEqual(browser.selectedTabID, second.id, "The other pane takes the card")

        // A Today tab's pane × closes the tab.
        let third = try await openTabAndWait(fixtureURL("/page-c"))
        browser.selectTab(id: second.id)
        XCTAssertTrue(browser.addToSplit(third.id))
        window.contentView?.layoutSubtreeIfNeeded()
        let thirdIndex = try XCTUnwrap(browser.currentSplitGroup?.itemIDs.firstIndex(of: third.id))
        XCTAssertTrue(driver.pressElement(identifier: "aere.splitClosePaneButton.\(thirdIndex)", in: window))
        XCTAssertNil(workspace.items[third.id], "A Today tab's pane × closes it")
        XCTAssertNil(browser.currentSplitGroup)
        XCTAssertFalse(NSApp.isActive)
    }

    func controlsAudit_spaceDeleteIncognitoArchiveAndSiteResetButtons() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        let workspace = browser.workspace
        let app = AereAppController.shared

        // Space editor → Delete Space.
        let temp = try workspace.createSpace(name: "Temp", theme: .blue)
        browser.showSpaceEditor(editing: temp.id)
        XCTAssertTrue(driver.pressElement(identifier: "aere.spaceDeleteButton", in: window))
        XCTAssertTrue(driver.pressElement(identifier: "aere.spaceDeleteConfirm", in: window))
        XCTAssertNil(workspace.space(temp.id), "The editor's Delete Space removes it")
        XCTAssertNil(driver.findView(identifier: "aere.spaceEditorPopover", in: window), "…and closes the editor")

        // Archive drawer, empty.
        browser.showArchiveDrawer()
        _ = await waitUntil { self.driver.findView(identifier: "aere.libraryEmptyLabel", in: window) != nil }
        let empty = try XCTUnwrap(driver.findView(identifier: "aere.libraryEmptyLabel", in: window) as? NSTextField)
        XCTAssertFalse(empty.isHidden)
        XCTAssertFalse(empty.stringValue.isEmpty, "The empty archive says so")
        browser.dismissOverlay()

        // Profile switcher and profiles manager → New Incognito Window.
        let windowsBefore = app.browserControllers.count
        browser.showProfileSwitcher()
        XCTAssertTrue(driver.pressElement(identifier: "aere.newIncognitoWindowButton", in: window))
        XCTAssertEqual(app.browserControllers.count, windowsBefore + 1)
        XCTAssertTrue(app.browserControllers.last?.isIncognito == true, "The switcher opens an incognito window")
        app.browserControllers.last?.window?.close()
        _ = await waitUntil { app.browserControllers.count == windowsBefore }
        browser.showProfilesManager()
        XCTAssertTrue(driver.pressElement(identifier: "aere.newIncognitoButton", in: window))
        XCTAssertEqual(app.browserControllers.count, windowsBefore + 1)
        XCTAssertTrue(app.browserControllers.last?.isIncognito == true, "The manager opens an incognito window")
        app.browserControllers.last?.window?.close()
        _ = await waitUntil { app.browserControllers.count == windowsBefore }

        // Site settings → Reset zoom.
        let tab = try await openTabAndWait(fixtureURL("/page-a"))
        XCTAssertTrue(driver.sendKeyEquivalent(characters: "=", modifierFlags: .command, in: window))
        let zoomed = await waitUntil { abs((self.webViewIfLoaded(tab)?.pageZoom ?? 1) - 1) > 0.01 }
        XCTAssertTrue(zoomed)
        browser.showSiteSettings()
        let reset = await waitUntil { self.driver.findView(identifier: "aere.sitePermissionReset.zoom", in: window) != nil }
        XCTAssertTrue(reset, "A zoomed site lists its zoom")
        XCTAssertTrue(driver.pressElement(identifier: "aere.sitePermissionReset.zoom", in: window))
        let unzoomed = await waitUntil { abs((self.webViewIfLoaded(tab)?.pageZoom ?? 0) - 1) < 0.001 }
        XCTAssertTrue(unzoomed, "Reset puts the page back to 100 %")
        let rowGone = await waitUntil { self.driver.findView(identifier: "aere.sitePermissionReset.zoom", in: window) == nil }
        XCTAssertTrue(rowGone, "…and the row goes")
        browser.dismissOverlay()

        // A permission card's Allow (the prompt is put on the tab directly: no real camera/microphone request).
        var answer: Bool?
        tab.state.pendingPrompt = TabPrompt(kind: .permission, title: "Use your camera?",
                                            message: "127.0.0.1 wants to use your camera.") { [weak tab] accepted, _ in
            answer = accepted
            tab?.state.pendingPrompt = nil  // what WebKitTab's own prompts do when answered
        }
        let card = await waitUntil { self.driver.findView(identifier: "aere.permissionAllowButton", in: window) != nil }
        XCTAssertTrue(card, "The permission card shows")
        // (EN-2) A permission card ignores presses in its first moment.
        try await Task.sleep(for: .seconds(TabNoticeView.answerDelay + 0.1))
        XCTAssertTrue(driver.pressElement(identifier: "aere.permissionAllowButton", in: window))
        XCTAssertEqual(answer, true, "Allow answers yes")
        let cleared = await waitUntil { self.driver.findView(identifier: "aere.permissionPrompt", in: window) == nil }
        XCTAssertTrue(cleared)
        XCTAssertFalse(NSApp.isActive)
    }
}
