@testable import Aere_Browser
import AppKit
import CryptoKit
import Foundation
import SQLite3
import WebKit
import XCTest

/// Web extensions (M6, M9, M15b): zip / CRX / Web Store installs, signatures and hostile packages, content scripts and popups, tab and window events, toolbar buttons, site-access prompts, private windows. Consolidated from the smoke and adversarial classes; each old test body runs as a scenario.
@MainActor
final class ExtensionsE2ETests: AereE2ETestCase {
    // MARK: Tests

    /// Zip and CRX extensions: content script, popup, toggle, relaunch, denied permission, bad packages, profile isolation.
    ///
    /// Merged from: WebExtensionsSmokeE2ETests.testZipExtensionInjectsShowsItsPopupTogglesAndSurvivesRelaunch, WebExtensionsSmokeE2ETests.testCRXDeniedPermissionBadPackagesAndProfileIsolation.
    /// Guards lessons: #49.
    func testZipAndCRXExtensionsInjectShowPopupsIsolateProfilesAndSurviveRelaunch() async throws {
        try await scenario("WebExtensionsSmokeE2ETests.testZipExtensionInjectsShowsItsPopupTogglesAndSurvivesRelaunch") {
            try self.makeZipScratchFolder()
            defer { try? self.removeZipScratchFolder() }
            try await self.zip_ZipExtensionInjectsShowsItsPopupTogglesAndSurvivesRelaunch()
        }
        try await scenario("WebExtensionsSmokeE2ETests.testCRXDeniedPermissionBadPackagesAndProfileIsolation") {
            try self.resetScenarioState()
            try self.makeZipScratchFolder()
            defer { try? self.removeZipScratchFolder() }
            try await self.zip_CRXDeniedPermissionBadPackagesAndProfileIsolation()
        }
    }

    /// CRX3 signatures, Web Store address installs from the fixture store, malformed headers and transport rules.
    ///
    /// Merged from: ExtensionPackagesSmokeE2ETests.testSignedCRXInstallsAndUnsignedTamperedOrMisSignedOnesAreRefused, ExtensionPackagesSmokeE2ETests.testChromeWebStoreAddressInstallsFromTheFixtureStore, AdversarialM15bE2ETests.testCRXParserRefusesEveryMalformedHeaderAndSignedArchivesCantEscape, AdversarialM15bE2ETests.testStoreAddressesAndDownloadTransportRules.
    /// Guards lessons: #344, #346.
    func testSignedCRXAndWebStoreInstallsAndMalformedHeaders() async throws {
        try await scenario("ExtensionPackagesSmokeE2ETests.testSignedCRXInstallsAndUnsignedTamperedOrMisSignedOnesAreRefused") {
            try self.makePackagesScratchFolder()
            defer { try? self.removePackagesScratchFolder() }
            try await self.pkg_SignedCRXInstallsAndUnsignedTamperedOrMisSignedOnesAreRefused()
        }
        try await scenario("ExtensionPackagesSmokeE2ETests.testChromeWebStoreAddressInstallsFromTheFixtureStore") {
            try self.resetScenarioState()
            try self.makePackagesScratchFolder()
            defer { try? self.removePackagesScratchFolder() }
            try await self.pkg_ChromeWebStoreAddressInstallsFromTheFixtureStore()
        }
        try scenario("AdversarialM15bE2ETests.testCRXParserRefusesEveryMalformedHeaderAndSignedArchivesCantEscape") {
            try self.resetScenarioState()
            try self.makeM15bScratchFolder()
            defer { try? self.removeM15bScratchAndRestoreKnobs() }
            try self.m15b_CRXParserRefusesEveryMalformedHeaderAndSignedArchivesCantEscape()
        }
        try await scenario("AdversarialM15bE2ETests.testStoreAddressesAndDownloadTransportRules (#346)") {
            try self.resetScenarioState()
            try self.makeM15bScratchFolder()
            defer { try? self.removeM15bScratchAndRestoreKnobs() }
            try await self.m15b_StoreAddressesAndDownloadTransportRules()
        }
    }

    /// Hostile zip entries, zip bombs and lying sizes, hostile archives through the install path.
    ///
    /// Merged from: AdversarialLimitsE2ETests.testHostileZipEntriesAreRefused, AdversarialLimitsE2ETests.testZipBombsAndLyingSizesAreRefused, AdversarialLimitsE2ETests.testHostileArchivesShowAnErrorAndInstallNothing.
    func testHostileZipsAndArchivesAreRefusedAndInstallNothing() async throws {
        try scenario("AdversarialLimitsE2ETests.testHostileZipEntriesAreRefused") {
            try self.makeLimitsScratchFolder()
            defer { try? self.removeLimitsScratchFolder() }
            try self.lim_HostileZipEntriesAreRefused()
        }
        try scenario("AdversarialLimitsE2ETests.testZipBombsAndLyingSizesAreRefused") {
            try self.resetScenarioState()
            try self.makeLimitsScratchFolder()
            defer { try? self.removeLimitsScratchFolder() }
            try self.lim_ZipBombsAndLyingSizesAreRefused()
        }
        try await scenario("AdversarialLimitsE2ETests.testHostileArchivesShowAnErrorAndInstallNothing") {
            try self.resetScenarioState()
            try self.makeLimitsScratchFolder()
            defer { try? self.removeLimitsScratchFolder() }
            try await self.lim_HostileArchivesShowAnErrorAndInstallNothing()
        }
    }

    /// Tab / window events reach the background, toolbar icon, title and badges, more extensions than one row, event storms, incognito tabs and a closing second window.
    ///
    /// Merged from: ExtensionEventsSmokeE2ETests.testTabAndWindowEventsReachTheBackgroundAndTheToolbarShowsIconTitleAndBadges, AdversarialM15bE2ETests.testToolbarBadgesTitlesIconsAndMoreExtensionsThanOneRow, AdversarialM15bE2ETests.testTabEventStormsIncognitoTabsAndClosingASecondWindow.
    /// Guards lessons: #347.
    func testTabAndWindowEventsToolbarBadgesAndEventStorms() async throws {
        try await scenario("ExtensionEventsSmokeE2ETests.testTabAndWindowEventsReachTheBackgroundAndTheToolbarShowsIconTitleAndBadges") {
            try self.prepareExtensionEventsScenario()
            defer { try? self.restoreExtensionEventsKnobs() }
            try await self.evt_TabAndWindowEventsReachTheBackgroundAndTheToolbarShowsIconTitleAndBadges()
        }
        try await scenario("AdversarialM15bE2ETests.testToolbarBadgesTitlesIconsAndMoreExtensionsThanOneRow (#347)") {
            try self.resetScenarioState()
            try self.makeM15bScratchFolder()
            defer { try? self.removeM15bScratchAndRestoreKnobs() }
            try await self.m15b_ToolbarBadgesTitlesIconsAndMoreExtensionsThanOneRow()
        }
        try await scenario("AdversarialM15bE2ETests.testTabEventStormsIncognitoTabsAndClosingASecondWindow") {
            try self.resetScenarioState()
            try self.makeM15bScratchFolder()
            defer { try? self.removeM15bScratchAndRestoreKnobs() }
            try await self.m15b_TabEventStormsIncognitoTabsAndClosingASecondWindow()
        }
    }

    /// Site-access card: ask, always / deny, queue, early presses ignored, per extension, private answers not saved.
    ///
    /// Merged from: ExtensionEventsSmokeE2ETests.testSiteAccessRequestsAskInAnInWindowCardAndRememberAlwaysAndDeny, AdversarialM15bE2ETests.testSiteAccessPromptsQueueIgnoreEarlyPressesStayPerExtensionAndPrivateAnswersArentSaved.
    /// Guards lessons: #344, #350.
    func testSiteAccessPromptsAskRememberQueueAndStayPerExtension() async throws {
        try await scenario("ExtensionEventsSmokeE2ETests.testSiteAccessRequestsAskInAnInWindowCardAndRememberAlwaysAndDeny (#344)") {
            try self.prepareExtensionEventsScenario()
            defer { try? self.restoreExtensionEventsKnobs() }
            try await self.evt_SiteAccessRequestsAskInAnInWindowCardAndRememberAlwaysAndDeny()
        }
        try await scenario("AdversarialM15bE2ETests.testSiteAccessPromptsQueueIgnoreEarlyPressesStayPerExtensionAndPrivateAnswersArentSaved (#350)") {
            try self.resetScenarioState()
            try self.makeM15bScratchFolder()
            defer { try? self.removeM15bScratchAndRestoreKnobs() }
            try await self.m15b_SiteAccessPromptsQueueIgnoreEarlyPressesStayPerExtensionAndPrivateAnswersArentSaved()
        }
    }

    /// Extensions in private windows (off by default, allowed at install, WebKit's gate, stored and restored on relaunch).
    ///
    /// Merged from: PrivateExtensionsSmokeE2ETests.testIncognitoGetsNothingUntilAllowedThenButtonPopupAndContentScriptWithPrivateData, PrivateExtensionsSmokeE2ETests.testWebKitGatesContentScriptsInPrivateWebViewsOnHasAccessToPrivateData, PrivateExtensionsSmokeE2ETests.testAllowedAtInstallIsStoredAndComesBackAfterARelaunch.
    func testExtensionsInPrivateWindows() async throws {
        try await scenario("PrivateExtensionsSmokeE2ETests.testIncognitoGetsNothingUntilAllowedThenButtonPopupAndContentScriptWithPrivateData") {
            defer { try? self.removePrivateExtensionsScratchFolder() }
            try await self.prv_IncognitoGetsNothingUntilAllowedThenButtonPopupAndContentScriptWithPrivateData()
        }
        try await scenario("PrivateExtensionsSmokeE2ETests.testWebKitGatesContentScriptsInPrivateWebViewsOnHasAccessToPrivateData") {
            try self.resetScenarioState()
            defer { try? self.removePrivateExtensionsScratchFolder() }
            try await self.prv_WebKitGatesContentScriptsInPrivateWebViewsOnHasAccessToPrivateData()
        }
        try await scenario("PrivateExtensionsSmokeE2ETests.testAllowedAtInstallIsStoredAndComesBackAfterARelaunch") {
            try self.resetScenarioState()
            defer { try? self.removePrivateExtensionsScratchFolder() }
            try await self.prv_AllowedAtInstallIsStoredAndComesBackAfterARelaunch()
        }
    }

    /// (2026-12-09, owner: "you can't remove them") Removing an extension is apparent: the toolbar icon's right-click
    /// menu (Manage / Disable / Remove…, as Zen) with a confirm card, Settings ▸ Browsing "Manage Extensions…", and a
    /// worded two-press Remove in the Extensions card. Each path deletes the files, the record and the toolbar icon.
    func testToolbarMenuAndSettingsRemoveExtensions() async throws {
        try makeZipScratchFolder()
        defer { try? removeZipScratchFolder() }
        _ = relaunchSession(storageID: UUID(), arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        let window = try mainWindow(of: browser)
        for (name, key) in [("Remove Me A", "removeA"), ("Remove Me B", "removeB")] {
            try load(try zip(try zip_writeExtension(name: name, key: key)), in: browser)
            await answerPermission(allow: true, in: window)
            try await waitForIdle()
        }
        browser.dismissOverlay()
        let a = try record(named: "Remove Me A"), b = try record(named: "Remove Me B")
        let root = try manager().root.path

        // The toolbar button has a context menu with the three actions.
        let button = try evt_toolbarButton(a.id, in: window)
        let buttonMenu = try XCTUnwrap(button.menuProvider?(), "Right-clicking an extension's icon shows a menu")
        XCTAssertEqual(buttonMenu.items.first?.title, "Remove Me A", "The menu names the extension")
        let ids = menuIdentifiers(for: .extensionAction(a.id), in: browser)
        XCTAssertEqual(ids, ["aere.menu.manageExtensions", "aere.menu.disableExtension", "aere.menu.removeExtension"])

        // Disable: off the toolbar, still installed.
        try chooseMenuItem("aere.menu.disableExtension", for: .extensionAction(a.id), in: browser)
        let disabled = await waitUntil { self.driver.findView(identifier: "aere.extensionAction.\(a.id.uuidString)", in: window) == nil }
        XCTAssertTrue(disabled, "A disabled extension leaves the toolbar")
        XCTAssertEqual(try record(named: "Remove Me A").isEnabled, false)
        app.workspace?.extensions.setEnabled(a.id, true)
        try await waitForIdle()
        let back = await waitUntil { self.driver.findView(identifier: "aere.extensionAction.\(a.id.uuidString)", in: window) != nil }
        XCTAssertTrue(back)

        // Remove…: a confirm card; Cancel keeps it.
        try chooseMenuItem("aere.menu.removeExtension", for: .extensionAction(a.id), in: browser)
        XCTAssertNotNil(driver.findView(identifier: "aere.extensionRemoveCard", in: window), "Remove asks first")
        saveSnapshot(window: window, "extension-remove-confirm")
        XCTAssertTrue(driver.pressElement(identifier: "aere.extensionRemoveCancel", in: window))
        let cancelled = await waitUntil { self.driver.findView(identifier: "aere.extensionRemoveCard", in: window) == nil }
        XCTAssertTrue(cancelled)
        XCTAssertNotNil(app.workspace?.extensions.record(a.id), "Cancel keeps the extension")

        // …and Remove deletes it.
        try chooseMenuItem("aere.menu.removeExtension", for: .extensionAction(a.id), in: browser)
        XCTAssertTrue(driver.pressElement(identifier: "aere.extensionRemoveConfirm", in: window))
        XCTAssertNil(app.workspace?.extensions.record(a.id))
        let goneA = await waitUntil {
            self.driver.findView(identifier: "aere.extensionAction.\(a.id.uuidString)", in: window) == nil
                && !FileManager.default.fileExists(atPath: "\(root)/\(a.directory)")
        }
        XCTAssertTrue(goneA, "Toolbar icon and files are gone")
        XCTAssertNil(driver.findView(identifier: "aere.extensionRemoveCard", in: window))

        // Manage Extensions… from the menu opens the Extensions card.
        try chooseMenuItem("aere.menu.manageExtensions", for: .extensionAction(b.id), in: browser)
        XCTAssertNotNil(driver.findView(identifier: "aere.extensionsManager", in: window))
        browser.dismissOverlay()

        // Settings ▸ Browsing "Manage Extensions…" opens the same card in the browser window.
        let pane = AereSettingsPaneView(frame: NSRect(x: 0, y: 0, width: 576, height: 600), group: .browsing)
        pane.layoutSubtreeIfNeeded()
        XCTAssertFalse(pane.manageExtensionsButton.isHidden)
        XCTAssertTrue(pane.bounds.contains(pane.manageExtensionsButton.frame), "The button is laid out on the page")
        pane.manageExtensionsButton.performClick(nil)
        let managerShown = await waitUntil { self.driver.findView(identifier: "aere.extensionsManager", in: window) != nil }
        XCTAssertTrue(managerShown, "Settings opens the Extensions card")
        saveSnapshot(window: window, "extension-manager-remove-buttons")

        // In the card, Remove is a worded button that asks once before removing.
        let removeID = "aere.extensionRemove.\(b.id.uuidString)"
        let removeButton = try XCTUnwrap(driver.findView(identifier: removeID, in: window) as? ScribbleNSButton)
        XCTAssertEqual(removeButton.title, "Remove")
        XCTAssertTrue(driver.pressElement(identifier: removeID, in: window))
        XCTAssertEqual(removeButton.title, "Remove?")
        XCTAssertNotNil(app.workspace?.extensions.record(b.id))
        XCTAssertTrue(driver.pressElement(identifier: removeID, in: window))
        XCTAssertNil(app.workspace?.extensions.record(b.id))
        let goneB = await waitUntil { !FileManager.default.fileExists(atPath: "\(root)/\(b.directory)") }
        XCTAssertTrue(goneB)
        let storeAfter = try XCTUnwrap(app.store)
        let emptied = await waitUntilAsync { await storeAfter.storedExtensions().isEmpty }
        XCTAssertTrue(emptied)
        XCTAssertFalse(NSApp.isActive)
    }

    /// Runs every old class's teardown once more: a failed assertion aborts the test before the scenario's `defer`.
    override func tearDownWithError() throws {
        try? removeZipScratchFolder()
        try? restoreExtensionEventsKnobs()
        try? removePackagesScratchFolder()
        try? removePrivateExtensionsScratchFolder()
        try? removeM15bScratchAndRestoreKnobs()
        try? removeLimitsScratchFolder()
        try super.tearDownWithError()
    }

    // MARK: Per-scenario setup / teardown (the old classes' overrides)

    private func makeZipScratchFolder() throws {
        zip_scratch = FileManager.default.temporaryDirectory.appendingPathComponent("aere-ext-fixtures-\(UUID().uuidString)",
                                                                                 isDirectory: true)
        try FileManager.default.createDirectory(at: zip_scratch, withIntermediateDirectories: true)
    }

    private func removeZipScratchFolder() throws {
        if let zip_scratch { try? FileManager.default.removeItem(at: zip_scratch) }
    }

    private func prepareExtensionEventsScenario() throws {
        evt_scratch = try makeScratchDirectory("ext-events")
        // The first card of the scenario runs with the real 0.5 s press guard (early press ignored, press after it
        // accepted); once that is proven the guard is shortened so the other answers don't each wait 0.6 s.
        XCTAssertEqual(ExtensionSiteAccessCard.answerDelay, 0.5, "The real guard is in force at the start (#344)")
    }

    private func restoreExtensionEventsKnobs() throws {
        if let evt_scratch { try? FileManager.default.removeItem(at: evt_scratch) }
        ExtensionManager.allowOnceDuration = 60
        ExtensionSiteAccessCard.answerDelay = 0.5
    }

    private func makePackagesScratchFolder() throws {
        pkg_scratch = try makeScratchDirectory("ext-packages")
    }

    private func removePackagesScratchFolder() throws {
        if let pkg_scratch { try? FileManager.default.removeItem(at: pkg_scratch) }
    }

    private func removePrivateExtensionsScratchFolder() throws {
        if let prv_scratch { try? FileManager.default.removeItem(at: prv_scratch) }
    }

    private func makeM15bScratchFolder() throws {
        m15b_scratch = try makeScratchDirectory("m15b-qa")
    }

    private func removeM15bScratchAndRestoreKnobs() throws {
        if let m15b_scratch { try? FileManager.default.removeItem(at: m15b_scratch) }
        ExtensionSiteAccessCard.answerDelay = 0.5
        ExtensionManager.siteAccessCooldown = 30
        ExtensionManager.allowOnceDuration = 60
        ExtensionStoreDownload.maxBytes = 64 * 1_048_576
        ExtensionStoreDownload.requestTimeout = 30
    }

    private func makeLimitsScratchFolder() throws {
        lim_scratch = try makeScratchDirectory("limits")
    }

    private func removeLimitsScratchFolder() throws {
        if let lim_scratch { try? FileManager.default.removeItem(at: lim_scratch) }
    }

    // MARK: - From WebExtensionsSmokeE2ETests

    // M6 / F4.4 web extensions. Each test writes its own small MV3 extension (a content script that marks the
    // page, and an action popup that reads the active tab's title through `tabs.query`), packs it as a .zip
    // (`ditto -c -k`) or a .crx, and installs it through the Extensions card with the Load button's test hook.
    // Covered: permission card (allow / deny), content-script injection, the popup card and Esc, toggle, remove,
    // relaunch persistence, signed CRX3 installs, malformed manifest and corrupt .crx banners, and isolation
    // between profiles.

    private var app: AereAppController { AereAppController.shared }

    private var zip_scratch: URL!

    // MARK: Fixtures

    /// Writes an unpacked MV3 extension whose content script sets `data-<key>` on <html>.
    private func zip_writeExtension(name: String, key: String, manifestOverride: String? = nil) throws -> URL {
        let folder = zip_scratch.appendingPathComponent("\(key)-\(UUID().uuidString.prefix(6))", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let manifest = manifestOverride ?? """
        {
          "manifest_version": 3,
          "name": "\(name)",
          "version": "1.0",
          "permissions": ["tabs"],
          "action": { "default_popup": "popup.html", "default_title": "\(name)" },
          "content_scripts": [{
            "matches": ["http://127.0.0.1/*", "http://localhost/*"],
            "js": ["content.js"],
            "run_at": "document_end"
          }]
        }
        """
        let content = """
        document.documentElement.dataset.\(key) = 'yes';
        const marker = document.createElement('div');
        marker.id = 'ext-\(key)';
        marker.textContent = '\(name)';
        document.body.appendChild(marker);
        """
        let popup = """
        <!doctype html><html><head><meta charset="utf-8"></head>
        <body style="font: 14px sans-serif"><h3>\(name)</h3><div id="tab-title">pending</div>
        <script src="popup.js"></script></body></html>
        """
        let popupJS = """
        const api = globalThis.browser || globalThis.chrome;
        api.tabs.query({ active: true, currentWindow: true }).then((tabs) => {
          document.getElementById('tab-title').textContent = tabs.length ? String(tabs[0].title) : 'none';
        }).catch((error) => {
          document.getElementById('tab-title').textContent = 'error: ' + error.message;
        });
        """
        for (file, text) in [("manifest.json", manifest), ("content.js", content), ("popup.html", popup), ("popup.js", popupJS)] {
            try text.write(to: folder.appendingPathComponent(file), atomically: true, encoding: .utf8)
        }
        return folder
    }

    /// `ditto -c -k <folder> <folder>.zip` (contents at the archive's root).
    private func zip(_ folder: URL) throws -> URL {
        let archive = folder.appendingPathExtension("zip")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        process.arguments = ["-c", "-k", folder.path, archive.path]
        try process.run()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0)
        return archive
    }

    /// A CRX3 file: "Cr24", version 3, header length, the header, then the zip. (M15b) Signed with a fresh
    /// P-256 key: unsigned CRX files are refused now (`CRXVerifier`).
    private func zip_crx(_ folder: URL) throws -> URL {
        let zipData = try Data(contentsOf: try zip(folder))
        let url = folder.appendingPathExtension("crx")
        try CRXFixtureWriter.make(zip: zipData, signers: [.newECDSA()]).write(to: url)
        return url
    }

    private func manager() throws -> ExtensionManager {
        try XCTUnwrap(app.contentServices?.extensions)
    }

    /// Opens the Extensions card and presses Load with `source` as the picked file.
    private func load(_ source: URL, in browser: BrowserWindowController) throws {
        let manager = try manager()
        manager.sourceResponder = { source }
        let window = try mainWindow(of: browser)
        if driver.findView(identifier: "aere.extensionsManager", in: window) == nil {
            try runCommand("extensions", in: browser)
        }
        XCTAssertNotNil(driver.findView(identifier: "aere.extensionsManager", in: window), "The Extensions card opens")
        XCTAssertTrue(driver.pressElement(identifier: "aere.extensionLoadButton", in: window))
    }

    /// Answers the permission card that the install puts up.
    private func answerPermission(allow: Bool, in window: NSWindow, snapshot: String? = nil) async {
        let shown = await waitUntil(timeout: 10) {
            self.driver.findView(identifier: "aere.extensionPermissionCard", in: window) != nil
        }
        XCTAssertTrue(shown, "The permission card appears")
        if let snapshot { saveSnapshot(window: window, snapshot) }
        XCTAssertTrue(driver.pressElement(identifier: allow ? "aere.extensionPermissionAllow" : "aere.extensionPermissionDeny",
                                          in: window))
    }

    private func waitForIdle() async throws {
        let manager = try manager()
        let idle = await waitUntil(timeout: 10) { manager.isIdle }
        XCTAssertTrue(idle, "Installs and loads finish")
    }

    private func record(named name: String) throws -> ExtensionRecord {
        try XCTUnwrap(app.workspace?.extensions.records.first { $0.name == name }, "No extension \(name)")
    }

    private func marker(_ key: String, in tab: BrowserTabHandle) async throws -> String? {
        try await driver.evaluateJavaScript("document.documentElement.dataset.\(key) || 'absent'", in: webView(of: tab))
            as? String
    }

    private func openTarget(in browser: BrowserWindowController) async throws -> BrowserTabHandle {
        let tab = browser.openTab(url: fixtureURL("/extension-target"))
        let loaded = await waitForLoad(of: tab, title: "Extension Target")
        XCTAssertTrue(loaded)
        return tab
    }

    /// Waits until the content script marked the page (or proves it didn't within a grace period).
    private func waitForMarker(_ key: String, in tab: BrowserTabHandle, expected: String) async throws {
        let matched = await waitUntilAsync(timeout: expected == "yes" ? 5 : 1) {
            (try? await self.marker(key, in: tab)) == expected
        }
        XCTAssertTrue(matched, "data-\(key) should be \(expected)")
        let value = try await marker(key, in: tab)
        XCTAssertEqual(value, expected)
    }

    private func reloadAndWait(_ tab: BrowserTabHandle) async throws {
        let token = try await loadToken(of: tab)
        tab.reload()
        let reloaded = await waitUntilAsync(timeout: 10) {
            guard !tab.state.isLoading else { return false }
            return (try? await self.loadToken(of: tab)) != token
        }
        XCTAssertTrue(reloaded)
    }

    /// Presses the toolbar button, waits for the popup card and returns what the popup's tabs.query saw.
    private func popupTabTitle(for id: UUID, in window: NSWindow) async throws -> String? {
        XCTAssertTrue(driver.pressElement(identifier: "aere.extensionAction.\(id.uuidString)", in: window))
        let shown = await waitUntil(timeout: 5) { self.driver.findView(identifier: "aere.extensionPopup", in: window) != nil }
        XCTAssertTrue(shown, "The popup card opens")
        let card = try XCTUnwrap(driver.findView(identifier: "aere.extensionPopup", in: window) as? ExtensionPopupCard)
        let popup = try XCTUnwrap(card.popupWebView, "The card hosts the popup web view")
        var title: String?
        let answered = await waitUntilAsync(timeout: 10) {
            title = try? await popup.evaluateJavaScript("document.getElementById('tab-title')?.textContent") as? String
            return title != nil && title != "pending"
        }
        XCTAssertTrue(answered, "The popup ran tabs.query")
        return title
    }

    private func findExtensionRows(in window: NSWindow) -> [NSView] {
        guard let card = driver.findView(identifier: "aere.extensionsManager", in: window) else { return [] }
        var rows: [NSView] = []
        func walk(_ view: NSView) {
            if view.identifier?.rawValue.hasPrefix("aere.extensionRow.") == true { rows.append(view) }
            view.subviews.forEach(walk)
        }
        walk(card)
        return rows
    }

    // MARK: Tests

    private func zip_ZipExtensionInjectsShowsItsPopupTogglesAndSurvivesRelaunch() async throws {
        let storageID = UUID()
        _ = relaunchSession(storageID: storageID, arguments: ["-AppleInterfaceStyle", "Light"])
        var browser = try browser
        var window = try mainWindow(of: browser)
        let archive = try zip(try zip_writeExtension(name: "Aere Marker", key: "aereMarker"))

        try load(archive, in: browser)
        await answerPermission(allow: true, in: window, snapshot: "m6-extension-permission")
        try await waitForIdle()
        let record = try record(named: "Aere Marker")
        XCTAssertEqual(record.grantedPermissions, ["tabs"])
        XCTAssertTrue(record.grantedMatchPatterns.contains("http://127.0.0.1/*"))
        XCTAssertTrue(try manager().isLoaded(record.id))
        XCTAssertNil(bannerMessage("aere.extensionErrorBanner", in: window))
        // Unpacked under the isolated test root, never in ~/Library.
        let root = try manager().root.standardizedFileURL.path
        XCTAssertTrue(root.hasPrefix("/tmp/aere-uitest-") || root.hasPrefix("/private/tmp/aere-uitest-"), root)
        XCTAssertTrue(FileManager.default.fileExists(atPath: "\(root)/\(record.directory)/manifest.json"))
        browser.dismissOverlay()

        // The toolbar shows it; the content script marks the page.
        XCTAssertNotNil(driver.findView(identifier: "aere.extensionsToolbar", in: window))
        XCTAssertNotNil(driver.findView(identifier: "aere.extensionAction.\(record.id.uuidString)", in: window))
        let tab = try await openTarget(in: browser)
        try await waitForMarker("aereMarker", in: tab, expected: "yes")
        let injected = try await text("#ext-aereMarker", in: tab)
        XCTAssertEqual(injected, "Aere Marker")

        // The popup is an in-window card; tabs.query sees the active tab's title (the "tabs" permission).
        let title = try await popupTabTitle(for: record.id, in: window)
        XCTAssertEqual(title, "Extension Target")
        await saveComposedSnapshot(window: window, "m6-extension-popup")
        driver.sendKeyEquivalent(characters: "\u{1b}", modifierFlags: [], keyCode: 53, in: window)
        XCTAssertNil(driver.findView(identifier: "aere.extensionPopup", in: window), "Esc closes the popup")

        // A Boost change rebuilds the page's user scripts (removeAllUserScripts): the extension's content script
        // must survive it.
        let workspace = try XCTUnwrap(app.workspace)
        let origin = try XCTUnwrap(Workspace.origin(of: fixtureURL("/")))
        workspace.boosts.save(origin: origin, profileID: browser.currentSpace.profileID, css: "h1 { color: rgb(9, 9, 9); }",
                              js: "")
        try await reloadAndWait(tab)
        try await waitForMarker("aereMarker", in: tab, expected: "yes")

        // Off: no injection after a reload, no toolbar button. On again: back.
        try runCommand("extensions", in: browser)
        XCTAssertTrue(driver.pressElement(identifier: "aere.extensionToggle.\(record.id.uuidString)", in: window))
        try await waitForIdle()
        XCTAssertNil(driver.findView(identifier: "aere.extensionAction.\(record.id.uuidString)", in: window))
        saveSnapshot(window: window, "m6-extensions-manager")
        browser.dismissOverlay()
        try await reloadAndWait(tab)
        try await waitForMarker("aereMarker", in: tab, expected: "absent")
        try runCommand("extensions", in: browser)
        XCTAssertTrue(driver.pressElement(identifier: "aere.extensionToggle.\(record.id.uuidString)", in: window))
        try await waitForIdle()
        browser.dismissOverlay()
        try await reloadAndWait(tab)
        try await waitForMarker("aereMarker", in: tab, expected: "yes")

        // Stored, then a relaunch loads it again with its answers (no permission card).
        let store = try XCTUnwrap(app.store)
        let stored = await waitUntilAsync { await store.storedExtensions().first?.grantedPermissions == ["tabs"] }
        XCTAssertTrue(stored, "Saved in the extensions table")
        _ = relaunchSession(storageID: storageID, arguments: ["-AppleInterfaceStyle", "Light"])
        browser = try self.browser
        window = try mainWindow(of: browser)
        try await waitForIdle()
        XCTAssertTrue(try manager().isLoaded(record.id), "Loaded again after a relaunch")
        XCTAssertNil(driver.findView(identifier: "aere.extensionPermissionCard", in: window))
        let again = try await openTarget(in: browser)
        try await waitForMarker("aereMarker", in: again, expected: "yes")

        // Remove: gone from the toolbar, the store and the disk.
        try runCommand("extensions", in: browser)
        // (2026-12-09) Two presses: "Remove" arms ("Remove?"), the second removes.
        XCTAssertTrue(driver.pressElement(identifier: "aere.extensionRemove.\(record.id.uuidString)", in: window))
        XCTAssertNotNil(driver.findView(identifier: "aere.extensionAction.\(record.id.uuidString)", in: window),
                        "One press only arms the removal")
        XCTAssertEqual(driver.findView(identifier: "aere.extensionRemove.\(record.id.uuidString)", in: window)?
            .accessibilityValue() as? String, "armed")
        XCTAssertTrue(driver.pressElement(identifier: "aere.extensionRemove.\(record.id.uuidString)", in: window))
        XCTAssertNil(driver.findView(identifier: "aere.extensionAction.\(record.id.uuidString)", in: window))
        let folder = "\(try manager().root.path)/\(record.directory)"
        let deleted = await waitUntil { !FileManager.default.fileExists(atPath: folder) }
        XCTAssertTrue(deleted, "The unpacked files are deleted")
        let storeAfter = try XCTUnwrap(app.store)
        let emptied = await waitUntilAsync { await storeAfter.storedExtensions().isEmpty }
        XCTAssertTrue(emptied)
    }

    private func zip_CRXDeniedPermissionBadPackagesAndProfileIsolation() async throws {
        _ = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        let window = try mainWindow(of: browser)
        let manager = try manager()

        // CRX3: the header is stripped and the zip installed.
        try load(try zip_crx(try zip_writeExtension(name: "Crx Marker", key: "crxMarker")), in: browser)
        await answerPermission(allow: true, in: window)
        try await waitForIdle()
        let crxRecord = try record(named: "Crx Marker")
        XCTAssertTrue(manager.isLoaded(crxRecord.id))

        // Malformed manifest: a banner, nothing installed, the other extension keeps working.
        let broken = try zip_writeExtension(name: "Broken", key: "broken", manifestOverride: "{ \"manifest_version\": 3, \"name\": ")
        try load(try zip(broken), in: browser)
        try await waitForIdle()
        let malformed = bannerMessage("aere.extensionErrorBanner", in: window)
        XCTAssertNotNil(malformed, "A malformed manifest shows the banner")
        XCTAssertTrue(malformed?.contains("manifest.json") == true, malformed ?? "")
        saveSnapshot(window: window, "m6-extension-error-banner")
        XCTAssertEqual(app.workspace?.extensions.records.count, 1)

        // A corrupt .crx (header claims more than the file has) and a file that isn't a CRX at all.
        let corrupt = zip_scratch.appendingPathComponent("corrupt.crx")
        var bytes = Data("Cr24".utf8)
        for value in [UInt32(3), UInt32(4096)] { withUnsafeBytes(of: value.littleEndian) { bytes.append(contentsOf: $0) } }
        bytes.append(Data(repeating: 7, count: 32))
        try bytes.write(to: corrupt)
        try load(corrupt, in: browser)
        try await waitForIdle()
        XCTAssertTrue(bannerMessage("aere.extensionErrorBanner", in: window)?.contains(".crx") == true)
        let notCRX = zip_scratch.appendingPathComponent("plain.crx")
        try Data("PK not really".utf8).write(to: notCRX)
        try load(notCRX, in: browser)
        try await waitForIdle()
        XCTAssertNotNil(bannerMessage("aere.extensionErrorBanner", in: window))
        XCTAssertEqual(app.workspace?.extensions.records.count, 1, "Nothing half-installed")

        // Denied: installed (an unpacked folder this time) but it may neither inject nor read tab titles.
        try load(try zip_writeExtension(name: "Denied Marker", key: "deniedMarker"), in: browser)
        await answerPermission(allow: false, in: window)
        try await waitForIdle()
        let denied = try record(named: "Denied Marker")
        XCTAssertEqual(denied.deniedPermissions, ["tabs"])
        XCTAssertTrue(manager.isLoaded(denied.id))
        browser.dismissOverlay()

        let tab = try await openTarget(in: browser)
        try await waitForMarker("crxMarker", in: tab, expected: "yes")
        try await waitForMarker("deniedMarker", in: tab, expected: "absent")
        let deniedTitle = try await popupTabTitle(for: denied.id, in: window)
        XCTAssertNotEqual(deniedTitle, "Extension Target", "Without 'tabs' the popup can't read the title")
        browser.dismissOverlay()

        // Another profile: no toolbar buttons, nothing injected.
        let workspace = try XCTUnwrap(app.workspace)
        let work = try workspace.createProfile(name: "Work")
        let office = try workspace.createSpace(name: "Office", theme: .blue, profileID: work.id)
        browser.switchToSpace(office.id)
        XCTAssertNil(driver.findView(identifier: "aere.extensionAction.\(crxRecord.id.uuidString)", in: window))
        let other = try await openTarget(in: browser)
        try await waitForMarker("crxMarker", in: other, expected: "absent")
        try runCommand("extensions", in: browser)
        XCTAssertTrue(findExtensionRows(in: window).isEmpty, "The Work profile has no extensions")
        browser.dismissOverlay()
    }

    // MARK: - From ExtensionEventsSmokeE2ETests

    // M15b web extensions: tab and window events reach an extension's background (tabs.onCreated / onActivated /
    // onUpdated / onMoved / onRemoved, windows.onCreated / onRemoved), the toolbar button shows the action's own
    // icon, title and badge (global and per tab), the popup card sizes itself to the popup page, and run-time site
    // access requests get an in-window card (Allow Once / Always Allow on This Site / Don't Allow) whose answers are
    // remembered per extension.

    private var evt_scratch: URL!

    // MARK: Fixtures

    private func evt_writeExtension(_ files: [String: String], icon: Bool = false) throws -> URL {
        let folder = evt_scratch.appendingPathComponent("ext-\(UUID().uuidString.prefix(6))", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for (name, text) in files { try text.write(to: folder.appendingPathComponent(name), atomically: true, encoding: .utf8) }
        if icon { try iconPNG().write(to: folder.appendingPathComponent("icon.png")) }
        return folder
    }

    /// A 32×32 solid blue square PNG.
    private func iconPNG() throws -> Data {
        let rep = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 32, pixelsHigh: 32, bitsPerSample: 8,
                                                 samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                                 colorSpaceName: .calibratedRGB, bytesPerRow: 0, bitsPerPixel: 0))
        let context = try XCTUnwrap(NSGraphicsContext(bitmapImageRep: rep))
        context.cgContext.setFillColor(CGColor(srgbRed: 0.1, green: 0.5, blue: 0.9, alpha: 1))
        context.cgContext.fill(CGRect(x: 0, y: 0, width: 32, height: 32))
        context.flushGraphics()
        return try XCTUnwrap(rep.representation(using: .png, properties: [:]))
    }

    /// A background that logs tab and window events into the action's title ("events:a|b|…") and the event count
    /// into the badge; a tab titled "Badge Me" gets its own badge "!".
    private var eventsExtension: [String: String] {
        let manifest = """
        {
          "manifest_version": 3,
          "name": "Event Log",
          "version": "1.0",
          "permissions": ["tabs"],
          "host_permissions": ["http://127.0.0.1/*"],
          "background": { "service_worker": "background.js" },
          "action": { "default_title": "Event Log", "default_popup": "popup.html",
                      "default_icon": { "16": "icon.png", "32": "icon.png" } },
          "icons": { "32": "icon.png" }
        }
        """
        let background = """
        const api = globalThis.browser || globalThis.chrome;
        let events = null;
        let chain = Promise.resolve();
        function log(entry) {
          chain = chain.then(async () => {
            if (events === null) {
              const title = await api.action.getTitle({});
              events = title.startsWith('events:') ? title.slice(7).split('|').filter(Boolean) : [];
            }
            events.push(entry);
            await api.action.setTitle({ title: 'events:' + events.join('|') });
            await api.action.setBadgeText({ text: String(events.length) });
          }).catch(() => {});
        }
        api.tabs.onCreated.addListener(() => log('created'));
        api.tabs.onActivated.addListener(() => log('activated'));
        api.tabs.onRemoved.addListener(() => log('removed'));
        api.tabs.onMoved.addListener((id, info) => log('moved:' + info.fromIndex + '>' + info.toIndex));
        api.tabs.onUpdated.addListener((id, change, tab) => {
          if (change.title) {
            log('title:' + change.title);
            if (change.title === 'Badge Me') { api.action.setBadgeText({ tabId: id, text: '!' }); }
          }
        });
        api.windows.onCreated.addListener(() => log('wincreated'));
        api.windows.onRemoved.addListener(() => log('winremoved'));
        """
        // A popup with a fixed-size body: the card sizes itself to it (M7, checked again here).
        let popup = """
        <!doctype html><html><head><meta charset="utf-8">
        <style>html, body { margin: 0; } #box { width: 480px; height: 260px; background: #eee; }</style></head>
        <body><div id="box">Sized popup</div></body></html>
        """
        return ["manifest.json": manifest, "background.js": background, "popup.html": popup]
    }

    private func evt_toolbarButton(_ id: UUID, in window: NSWindow) throws -> ExtensionToolbarButton {
        try XCTUnwrap(driver.findView(identifier: "aere.extensionAction.\(id.uuidString)", in: window) as? ExtensionToolbarButton)
    }

    /// The events the background logged (from the toolbar button's title), as shown in the window.
    private func loggedEvents(_ id: UUID, in window: NSWindow) -> [String] {
        guard let button = try? evt_toolbarButton(id, in: window), let title = button.toolTip, title.hasPrefix("events:") else {
            return []
        }
        return title.dropFirst(7).split(separator: "|").map(String.init)
    }

    private func waitForEvent(_ event: String, count: Int = 1, _ id: UUID, in window: NSWindow,
                              timeout: TimeInterval = 10) async -> Bool {
        await waitUntil(timeout: timeout) { self.loggedEvents(id, in: window).filter { $0 == event }.count >= count }
    }

    private func loadBackground(of id: UUID) async throws {
        let context = try XCTUnwrap(try extensionManager.context(for: id))
        let loaded: Bool = await withCheckedContinuation { continuation in
            context.loadBackgroundContent { error in continuation.resume(returning: error == nil) }
        }
        XCTAssertTrue(loaded, "The background service worker loads")
    }

    // MARK: Tests

    private func evt_TabAndWindowEventsReachTheBackgroundAndTheToolbarShowsIconTitleAndBadges() async throws {
        _ = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        fixtureServer.registerRoute("/badge-me") { _ in
            .html("<!doctype html><html><head><title>Badge Me</title></head><body><h1>Badge Me</h1></body></html>")
        }
        let browser = try browser
        let window = try mainWindow(of: browser)
        let workspace = try workspace
        let manager = try extensionManager
        let source = try dittoZip(try evt_writeExtension(eventsExtension, icon: true))
        let record = try await installAndAllow(source, named: "Event Log", in: browser)
        try await loadBackground(of: record.id)

        // The toolbar button: the extension's own icon, the action's title.
        let button = try evt_toolbarButton(record.id, in: window)
        XCTAssertNotNil(button.iconImage, "The action's icon, not the puzzle glyph")
        let iconBitmap = try XCTUnwrap(driver.captureBitmap(for: button))
        let iconPixels = countPixels(in: iconBitmap, near: NSColor(srgbRed: 0.1, green: 0.5, blue: 0.9, alpha: 1),
                                     tolerance: 0.15, step: 1)
        XCTAssertGreaterThan(iconPixels, 40, "The icon's own pixels are drawn (\(iconBitmap.pixelsWide) px wide)")
        XCTAssertEqual(button.toolTip, "Event Log")
        XCTAssertEqual(button.badge, "")

        // tabs.onCreated, onActivated, onUpdated (title).
        let first = browser.openTab(url: fixtureURL("/page-a"))
        let firstLoaded = await waitForLoad(of: first, title: "Page A")
        XCTAssertTrue(firstLoaded)
        let created = await waitForEvent("created", record.id, in: window)
        XCTAssertTrue(created, "tabs.onCreated: \(loggedEvents(record.id, in: window))")
        let activated = await waitForEvent("activated", record.id, in: window)
        XCTAssertTrue(activated, "tabs.onActivated: \(loggedEvents(record.id, in: window))")
        let titled = await waitForEvent("title:Page A", record.id, in: window)
        XCTAssertTrue(titled, "tabs.onUpdated with the title: \(loggedEvents(record.id, in: window)) sent \(manager.sentEvents)")
        // A later title change (no navigation) is reported too.
        _ = try await driver.evaluateJavaScript("document.title = 'Renamed'; 0", in: webView(of: first))
        let renamed = await waitForEvent("title:Renamed", record.id, in: window)
        XCTAssertTrue(renamed, "\(loggedEvents(record.id, in: window))")
        // The badge counts the events (the action's global badge).
        let counted = await waitUntil(timeout: 5) {
            (try? self.evt_toolbarButton(record.id, in: window).badge) == String(self.loggedEvents(record.id, in: window).count)
        }
        XCTAssertTrue(counted, "The badge shows the action's badge text")

        // A second tab, then back to the first: two more activations.
        let second = browser.openTab(url: fixtureURL("/badge-me"))
        let secondLoaded = await waitForLoad(of: second, title: "Badge Me")
        XCTAssertTrue(secondLoaded)
        let createdTwice = await waitForEvent("created", count: 2, record.id, in: window)
        XCTAssertTrue(createdTwice)
        // Per-tab badge: the "Badge Me" tab shows "!", the others the global count.
        let perTab = await waitUntil(timeout: 5) { (try? self.evt_toolbarButton(record.id, in: window).badge) == "!" }
        XCTAssertTrue(perTab, "The selected tab's own badge")
        await saveComposedSnapshot(window: window, "m15b-extension-badge")
        browser.selectTab(id: first.id)
        let activatedAgain = await waitForEvent("activated", count: 3, record.id, in: window)
        XCTAssertTrue(activatedAgain, "\(loggedEvents(record.id, in: window))")
        let globalAgain = await waitUntil(timeout: 5) { (try? self.evt_toolbarButton(record.id, in: window).badge) != "!" }
        XCTAssertTrue(globalAgain, "Another tab shows the global badge")

        // tabs.onMoved: whichever of the two tabs is lower in Today moves to its top.
        let space = browser.currentSpace
        let order = browser.extensionTabs
        let lower = try XCTUnwrap(order.last { $0 === first as? WebKitTab || $0 === second as? WebKitTab })
        let before = order.firstIndex { $0 === lower }
        workspace.move(lower.id, to: .today, parentID: nil, index: 0, in: space)
        let after = browser.extensionTabs.firstIndex { $0 === lower }
        XCTAssertNotEqual(before, after)
        let moved = await waitUntil(timeout: 5) { self.loggedEvents(record.id, in: window).contains { $0.hasPrefix("moved:") } }
        XCTAssertTrue(moved, "tabs.onMoved: \(loggedEvents(record.id, in: window))")
        XCTAssertEqual(manager.sentEvents.filter { $0 == "moveTab" }.count, 1, "Only the moved tab is reported")

        // tabs.onRemoved.
        browser.closeTab(id: second.id)
        let removed = await waitForEvent("removed", record.id, in: window)
        XCTAssertTrue(removed, "tabs.onRemoved: \(loggedEvents(record.id, in: window))")

        // windows.onCreated / onRemoved.
        let other = try XCTUnwrap(app.openBrowserWindow())
        let winCreated = await waitForEvent("wincreated", record.id, in: window)
        XCTAssertTrue(winCreated, "windows.onCreated: \(loggedEvents(record.id, in: window))")
        other.window?.close()
        let winRemoved = await waitForEvent("winremoved", record.id, in: window)
        XCTAssertTrue(winRemoved, "windows.onRemoved: \(loggedEvents(record.id, in: window))")

        // The popup card takes the popup page's size (480 × 260 here).
        XCTAssertTrue(driver.pressElement(identifier: "aere.extensionAction.\(record.id.uuidString)", in: window))
        let shown = await waitUntil(timeout: 5) { self.driver.findView(identifier: "aere.extensionPopup", in: window) != nil }
        XCTAssertTrue(shown)
        let card = try XCTUnwrap(driver.findView(identifier: "aere.extensionPopup", in: window) as? ExtensionPopupCard)
        let sized = await waitUntil(timeout: 5) {
            abs(card.popupSize.width - 480) <= 8 && abs(card.popupSize.height - 260) <= 8
        }
        XCTAssertTrue(sized, "Popup size \(card.popupSize)")
        XCTAssertFalse(try evt_toolbarButton(record.id, in: window).badgeIsUnread, "Opening the extension reads its badge")
        browser.dismissOverlay()
    }

    private func evt_SiteAccessRequestsAskInAnInWindowCardAndRememberAlwaysAndDeny() async throws {
        let storageID = UUID()
        _ = relaunchSession(storageID: storageID, arguments: ["-AppleInterfaceStyle", "Light"])
        ExtensionManager.allowOnceDuration = 1
        var browser = try browser
        var window = try mainWindow(of: browser)
        // No host permissions at install: the popup asks to run a script in the active tab at run time.
        let manifest = """
        {
          "manifest_version": 3,
          "name": "Page Painter",
          "version": "1.0",
          "permissions": ["scripting", "tabs"],
          "optional_host_permissions": ["http://*/*"],
          "action": { "default_popup": "popup.html", "default_title": "Page Painter" }
        }
        """
        let popup = """
        <!doctype html><html><head><meta charset="utf-8"></head>
        <body style="font: 14px sans-serif; margin: 12px"><div id="result">pending</div><script src="popup.js"></script></body></html>
        """
        let popupJS = """
        const api = globalThis.browser || globalThis.chrome;
        (async () => {
          try {
            const [tab] = await api.tabs.query({ active: true, currentWindow: true });
            await api.scripting.executeScript({ target: { tabId: tab.id },
              func: () => { document.documentElement.dataset.painted = 'yes'; } });
            document.getElementById('result').textContent = 'ok';
          } catch (error) {
            document.getElementById('result').textContent = 'error: ' + error.message;
          }
        })();
        """
        let folder = try evt_writeExtension(["manifest.json": manifest, "popup.html": popup, "popup.js": popupJS])
        let record = try await installAndAllow(folder, named: "Page Painter", in: browser)
        let manager = try extensionManager
        XCTAssertTrue(record.grantedMatchPatterns.isEmpty, "No sites granted at install")

        var realGuardChecked = false
        /// Opens the popup and returns its result once the script finished (answering the site card if one comes).
        func runPopup(answer: String?) async throws -> String? {
            let prompts = manager.siteAccessPromptCount
            XCTAssertTrue(driver.pressElement(identifier: "aere.extensionAction.\(record.id.uuidString)", in: window))
            if let answer {
                // The popup's script asks at once: the site card stands in for the popup card.
                let asked = await waitUntil(timeout: 10) {
                    self.driver.findView(identifier: "aere.extensionSiteAccessCard", in: window) != nil
                }
                XCTAssertTrue(asked, "The site access card appears")
                XCTAssertEqual(manager.siteAccessPromptCount, prompts + 1)
                if answer == "aere.extensionSiteAccessAlways" { saveSnapshot(window: window, "m15b-extension-site-access") }
                // (M15b QA) The card ignores presses in its first 0.5 s (#344): proven once on the real guard.
                if !realGuardChecked {
                    realGuardChecked = true
                    let siteCard = try XCTUnwrap(driver.findView(identifier: "aere.extensionSiteAccessCard", in: window) as? ExtensionSiteAccessCard)
                    XCTAssertEqual(ExtensionSiteAccessCard.answerDelay, 0.5)
                    _ = driver.pressElement(identifier: answer, in: window)
                    XCTAssertTrue(driver.findView(identifier: "aere.extensionSiteAccessCard", in: window) === siteCard,
                                  "A press in the card's first 0.5 s is ignored: still asking (#344)")
                    XCTAssertEqual(siteCard.ignoredEarlyPresses, 1, "The early press was counted as ignored (#344)")
                    try await Task.sleep(for: .seconds(ExtensionSiteAccessCard.answerDelay + 0.1))
                    ExtensionSiteAccessCard.answerDelay = 0.05   // the rest only needs to wait past a short guard
                } else {
                    try await Task.sleep(for: .seconds(ExtensionSiteAccessCard.answerDelay + 0.1))
                }
                XCTAssertTrue(driver.pressElement(identifier: answer, in: window))
            }
            // The popup card (back after the answer, with the same page) finishes its script.
            let shown = await waitUntil(timeout: 5) {
                (self.driver.findView(identifier: "aere.extensionPopup", in: window) as? ExtensionPopupCard)?.popupWebView != nil
            }
            XCTAssertTrue(shown, "The popup card is shown")
            let card = try XCTUnwrap(driver.findView(identifier: "aere.extensionPopup", in: window) as? ExtensionPopupCard)
            let popupView = try XCTUnwrap(card.popupWebView)
            var result: String?
            let finished = await waitUntilAsync(timeout: 10) {
                result = try? await popupView.evaluateJavaScript("document.getElementById('result').textContent") as? String
                return result != nil && result != "pending"
            }
            XCTAssertTrue(finished, "The popup's script finished")
            if answer == nil { XCTAssertEqual(manager.siteAccessPromptCount, prompts, "No card this time") }
            browser.dismissOverlay()
            return result
        }

        func painted(_ tab: BrowserTabHandle) async throws -> String? {
            try await driver.evaluateJavaScript("document.documentElement.dataset.painted || 'no'", in: webView(of: tab)) as? String
        }

        // 127.0.0.1 → Don't Allow: refused, remembered (no card the second time).
        let local = try await openTabAndWait(fixtureURL("/page-a"))
        let denied = try await runPopup(answer: "aere.extensionSiteAccessDeny")
        XCTAssertTrue(denied?.hasPrefix("error") == true, denied ?? "")
        let deniedPainted = try await painted(local)
        XCTAssertEqual(deniedPainted, "no")
        let deniedStored = try extensionRecord(named: "Page Painter").deniedMatchPatterns
        XCTAssertEqual(deniedStored, ["http://127.0.0.1/*"])
        let deniedAgain = try await runPopup(answer: nil)
        XCTAssertTrue(deniedAgain?.hasPrefix("error") == true)

        // localhost → Allow Once: runs, not remembered; after it expires the card asks again.
        let other = try await openTabAndWait(fixtureURL("/page-b", secondary: true))
        let once = try await runPopup(answer: "aere.extensionSiteAccessOnce")
        XCTAssertEqual(once, "ok")
        let oncePainted = try await painted(other)
        XCTAssertEqual(oncePainted, "yes")
        XCTAssertFalse(try extensionRecord(named: "Page Painter").grantedMatchPatterns.contains("http://localhost/*"))
        try await Task.sleep(for: .seconds(1.5))
        // → Always Allow on This Site: runs and is remembered, also after a relaunch.
        let always = try await runPopup(answer: "aere.extensionSiteAccessAlways")
        XCTAssertEqual(always, "ok")
        XCTAssertEqual(try extensionRecord(named: "Page Painter").grantedMatchPatterns, ["http://localhost/*"])
        let store = try XCTUnwrap(app.store)
        let saved = await waitUntilAsync {
            await store.storedExtensions().first?.grantedMatchPatterns == ["http://localhost/*"]
        }
        XCTAssertTrue(saved)

        _ = relaunchSession(storageID: storageID, arguments: ["-AppleInterfaceStyle", "Light"])
        browser = try self.browser
        window = try mainWindow(of: browser)
        try await waitForExtensionsIdle()
        _ = try await openTabAndWait(fixtureURL("/page-b", secondary: true))
        let afterRelaunch = try await runPopup(answer: nil)
        XCTAssertEqual(afterRelaunch, "ok", "Always is remembered across launches")
        _ = try await openTabAndWait(fixtureURL("/page-a"))
        let deniedAfterRelaunch = try await runPopup(answer: nil)
        XCTAssertTrue(deniedAfterRelaunch?.hasPrefix("error") == true, "Deny is remembered across launches")
    }

    // MARK: - From ExtensionPackagesSmokeE2ETests

    // M15b: `.crx` signature checks and "Add from Chrome Web Store". Every CRX is built by the test
    // (`CRXFixtureWriter`, in-memory keys) and the "store" is the local fixture server: tests never reach the real
    // Chrome Web Store (the manager's download template is nil under tests until a test points it at the fixture).

    private var pkg_scratch: URL!

    private func pkg_zipData(name: String, key: String) throws -> Data {
        try Data(contentsOf: dittoZip(try writeTestExtension(in: pkg_scratch, name: name, key: key)))
    }

    private func pkg_write(_ data: Data, named name: String) throws -> URL {
        let url = pkg_scratch.appendingPathComponent(name)
        try data.write(to: url)
        return url
    }

    private var recordCount: Int { app.workspace?.extensions.records.count ?? 0 }

    /// Loads `source` and waits for the banner (a refused package).
    private func expectRefusal(_ source: URL, containing text: String, in browser: BrowserWindowController) async throws {
        let before = recordCount
        try installExtension(source, in: browser)
        try await waitForExtensionsIdle()
        let window = try mainWindow(of: browser)
        let message = bannerMessage("aere.extensionErrorBanner", in: window)
        XCTAssertTrue(message?.contains(text) == true, "Expected “\(text)” in “\(message ?? "no banner")”")
        XCTAssertNil(driver.findView(identifier: "aere.extensionPermissionCard", in: window), "Nothing to allow")
        XCTAssertEqual(recordCount, before, "Nothing installed")
    }

    private func pkg_SignedCRXInstallsAndUnsignedTamperedOrMisSignedOnesAreRefused() async throws {
        _ = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        let window = try mainWindow(of: browser)
        let manager = try extensionManager

        // ECDSA developer key plus a second ("publisher") proof: installs.
        let developer = CRXFixtureWriter.Key.newECDSA()
        let ecdsa = CRXFixtureWriter.make(zip: try pkg_zipData(name: "Ecdsa Marker", key: "ecdsaMarker"),
                                          signers: [developer, .newECDSA()])
        let ecdsaRecord = try await installAndAllow(try pkg_write(ecdsa, named: "ecdsa.crx"), named: "Ecdsa Marker", in: browser)
        XCTAssertTrue(manager.isLoaded(ecdsaRecord.id))
        XCTAssertNil(bannerMessage("aere.extensionErrorBanner", in: window))

        // RSA (sha256_with_rsa): installs.
        let rsa = CRXFixtureWriter.make(zip: try pkg_zipData(name: "Rsa Marker", key: "rsaMarker"), signers: [try .newRSA()])
        let rsaRecord = try await installAndAllow(try pkg_write(rsa, named: "rsa.crx"), named: "Rsa Marker", in: browser)
        XCTAssertTrue(manager.isLoaded(rsaRecord.id))

        // Both content scripts run.
        let tab = browser.openTab(url: fixtureURL("/extension-target"))
        let loaded = await waitForLoad(of: tab, title: "Extension Target")
        XCTAssertTrue(loaded)
        for key in ["ecdsaMarker", "rsaMarker"] {
            let injected = await waitUntilAsync(timeout: 5) { (try? await self.marker(key, in: tab)) == "yes" }
            XCTAssertTrue(injected, "\(key) injected")
        }

        let plain = try pkg_zipData(name: "Bad Marker", key: "badMarker")
        // No proofs at all.
        try await expectRefusal(try pkg_write(CRXFixtureWriter.make(zip: plain, signers: [], idKey: developer), named: "unsigned.crx"),
                                containing: "isn't signed", in: browser)
        saveSnapshot(window: window, "m15b-crx-unsigned")
        // Signed, then the archive changed.
        try await expectRefusal(try pkg_write(CRXFixtureWriter.make(zip: plain, signers: [.newECDSA()], tamper: true),
                                          named: "tampered.crx"),
                                containing: "changed after it was signed", in: browser)
        // A valid signature, but not by the key the extension id comes from.
        try await expectRefusal(try pkg_write(CRXFixtureWriter.make(zip: plain, signers: [.newECDSA()], idKey: developer),
                                          named: "missigned.crx"),
                                containing: "isn't signed by its developer", in: browser)
        // No signed header data (no crx_id).
        try await expectRefusal(try pkg_write(CRXFixtureWriter.make(zip: plain, signers: [.newECDSA()], omitSignedData: true),
                                          named: "no-id.crx"),
                                containing: "isn't signed", in: browser)
        // A garbage proof (a public key that isn't one).
        var garbage = CRXFixtureWriter.make(zip: plain, signers: [.newECDSA()])
        garbage[20] ^= 0x55
        try await expectRefusal(try pkg_write(garbage, named: "garbage.crx"), containing: ".crx", in: browser)
        // CRX2.
        try await expectRefusal(try pkg_write(CRXFixtureWriter.makeCRX2(zip: plain), named: "old.crx"),
                                containing: "CRX2", in: browser)
        // Nothing half-unpacked under the extensions root (only the two installs' folders).
        let folders = try FileManager.default.contentsOfDirectory(atPath: manager.root.path).filter { !$0.hasPrefix(".") }
        XCTAssertEqual(folders.count, 2, "\(folders)")
    }

    private func pkg_ChromeWebStoreAddressInstallsFromTheFixtureStore() async throws {
        // Address parsing (no network).
        let id = String(repeating: "abcdefghijklmnop", count: 2)
        XCTAssertEqual(ChromeWebStore.extensionID(from: "https://chromewebstore.google.com/detail/some-name/\(id)?hl=en"), id)
        XCTAssertEqual(ChromeWebStore.extensionID(from: "chromewebstore.google.com/detail/\(id)"), id)
        XCTAssertEqual(ChromeWebStore.extensionID(from: "https://chrome.google.com/webstore/detail/old-name/\(id)#reviews"), id)
        XCTAssertEqual(ChromeWebStore.extensionID(from: "  \(id)  "), id)
        XCTAssertNil(ChromeWebStore.extensionID(from: "https://example.com/detail/x/\(id)"))
        XCTAssertNil(ChromeWebStore.extensionID(from: "https://chromewebstore.google.com/detail/\(id.uppercased())"))
        XCTAssertNil(ChromeWebStore.extensionID(from: String(id.dropLast())))
        // The documented download address, built but never fetched.
        let real = try XCTUnwrap(ChromeWebStore.downloadURL(for: id, template: ChromeWebStore.downloadTemplate))
        XCTAssertEqual(real.host(), "clients2.google.com")
        XCTAssertTrue(real.absoluteString.contains("x=id%3D\(id)%26uc"), real.absoluteString)
        XCTAssertNil(ChromeWebStore.downloadURL(for: id, template: "http://example.com/crx/%s"), "Plain http only to loopback")

        _ = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        let window = try mainWindow(of: browser)
        let manager = try extensionManager
        XCTAssertNil(manager.storeDownloadTemplate, "No store under tests unless a test points it at the fixture")

        // The fixture "store": /cws/redirect?x=id%3D<id>%26uc → 302 → /cws/crx?id=<id>, which serves a CRX signed by
        // the key of that id (or, for the mismatch id, by another key).
        let developer = CRXFixtureWriter.Key.newECDSA()
        let storeID = developer.extensionID
        let impostorID = CRXFixtureWriter.Key.newECDSA().extensionID
        let good = CRXFixtureWriter.make(zip: try pkg_zipData(name: "Store Marker", key: "storeMarker"), signers: [developer])
        let wrong = CRXFixtureWriter.make(zip: try pkg_zipData(name: "Impostor", key: "impostor"), signers: [.newECDSA()])
        let crxPath = fixtureURL("/cws/crx").absoluteString
        fixtureServer.registerRoute("/cws/redirect") { request in
            let x = request.query.removingPercentEncoding ?? ""
            let requested = x.components(separatedBy: "id=").last?.components(separatedBy: "&").first ?? ""
            return .init(statusCode: 302, statusText: "Found", headers: ["Location": "\(crxPath)?id=\(requested)"], body: Data())
        }
        fixtureServer.registerRoute("/cws/crx") { request in
            let requested = request.query.components(separatedBy: "id=").last ?? ""
            switch requested {
            case storeID: return .init(contentType: "application/x-chrome-extension", body: good)
            case impostorID: return .init(contentType: "application/x-chrome-extension", body: wrong)
            default: return .html("<h1>Not found</h1>", statusCode: 404, statusText: "Not Found")
            }
        }

        try runCommand("extensions", in: browser)
        let field = try textField("aere.extensionStoreURLInput", in: window)
        func install(_ text: String) async throws {
            field.stringValue = ""
            driver.typeText(text, into: field)
            XCTAssertTrue(driver.pressElement(identifier: "aere.extensionStoreInstallButton", in: window))
            try await waitForExtensionsIdle()
        }

        // Switched off (no template): a clear message, no request.
        try await install("https://chromewebstore.google.com/detail/store-marker/\(storeID)")
        XCTAssertTrue(bannerMessage("aere.extensionErrorBanner", in: window)?.contains("isn't available") == true)
        XCTAssertEqual(fixtureServer.requestCount(matchingPath: "/cws/redirect"), 0)

        manager.storeDownloadTemplate = fixtureURL("/cws/redirect").absoluteString + "?x=id%3D%s%26uc"

        // Not a store address.
        try await install("https://example.com/detail/store-marker/\(storeID)")
        XCTAssertTrue(bannerMessage("aere.extensionErrorBanner", in: window)?.contains("isn't a Chrome Web Store") == true)
        XCTAssertEqual(fixtureServer.requestCount(matchingPath: "/cws/redirect"), 0)

        // The real thing: address → id → download (through a redirect) → verify (signed as that id) → permission card.
        field.stringValue = ""
        driver.typeText("https://chromewebstore.google.com/detail/store-marker/\(storeID)?hl=en", into: field)
        XCTAssertTrue(driver.pressElement(identifier: "aere.extensionStoreInstallButton", in: window))
        await answerExtensionPermission(allow: true, in: window)
        try await waitForExtensionsIdle()
        let record = try extensionRecord(named: "Store Marker")
        XCTAssertTrue(manager.isLoaded(record.id))
        XCTAssertEqual(manager.storeDownloadURLs.last?.path(), "/cws/redirect")
        XCTAssertEqual(fixtureServer.requestCount(matchingPath: "/cws/crx"), 1)
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: manager.root.path).filter { $0.hasPrefix(".store-") }
        let cleaned = await waitUntil(timeout: 3) {
            ((try? FileManager.default.contentsOfDirectory(atPath: manager.root.path)) ?? []).allSatisfy { !$0.hasPrefix(".store-") }
        }
        XCTAssertTrue(cleaned, "The downloaded .crx is deleted after the install (\(leftovers))")
        browser.dismissOverlay()
        let tab = browser.openTab(url: fixtureURL("/extension-target"))
        let loaded = await waitForLoad(of: tab, title: "Extension Target")
        XCTAssertTrue(loaded)
        let injected = await waitUntilAsync(timeout: 5) { (try? await self.marker("storeMarker", in: tab)) == "yes" }
        XCTAssertTrue(injected, "The store extension's content script runs")

        // The store served a CRX signed as another extension: refused.
        try runCommand("extensions", in: browser)
        let field2 = try textField("aere.extensionStoreURLInput", in: window)
        field2.stringValue = ""
        driver.typeText(impostorID, into: field2)
        XCTAssertTrue(driver.pressElement(identifier: "aere.extensionStoreInstallButton", in: window))
        try await waitForExtensionsIdle()
        XCTAssertTrue(bannerMessage("aere.extensionErrorBanner", in: window)?.contains("signed as extension") == true,
                      bannerMessage("aere.extensionErrorBanner", in: window) ?? "")
        saveSnapshot(window: window, "m15b-store-mismatch")

        // An id the store doesn't have: HTTP 404.
        field2.stringValue = ""
        driver.typeText(String(repeating: "p", count: 32), into: field2)
        XCTAssertTrue(driver.pressElement(identifier: "aere.extensionStoreInstallButton", in: window))
        try await waitForExtensionsIdle()
        XCTAssertTrue(bannerMessage("aere.extensionErrorBanner", in: window)?.contains("404") == true)
        XCTAssertEqual(app.workspace?.extensions.records.count, 1, "Only the genuine store extension is installed")
    }

    // MARK: - From PrivateExtensionsSmokeE2ETests

    // M9 / F9.6 — extensions in private windows (TEST_INFRA T2-FB9-04, "Incognito Private Access Guard"). Off by
    // default: no toolbar button, popup or content script in incognito. "Allow in Private Windows" (manager card, or
    // the permission card at install) loads a second context in incognito's own non-persistent controller with
    // `hasAccessToPrivateData`; the choice is stored (schema v9) and survives a relaunch.

    private var prv_scratch: URL?

    private func makeExtension(name: String, key: String) throws -> URL {
        let folder = try makeScratchDirectory("private-ext")
        prv_scratch = folder
        return try writeTestExtension(in: folder, name: name, key: key)
    }

    private func hasButton(_ id: UUID, in window: NSWindow) -> Bool {
        guard let view = driver.findView(identifier: "aere.extensionAction.\(id.uuidString)", in: window) else { return false }
        return !view.isHiddenOrHasHiddenAncestor
    }

    private func prv_IncognitoGetsNothingUntilAllowedThenButtonPopupAndContentScriptWithPrivateData() async throws {
        _ = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        let window = try mainWindow(of: browser)
        let manager = try extensionManager
        let source = try makeExtension(name: "Private Probe", key: "privprobe")

        // Install: the permission card offers "Allow in Private Windows", off by default.
        try installExtension(source, in: browser)
        let shown = await waitUntil(timeout: 10) {
            self.driver.findView(identifier: "aere.extensionPermissionCard", in: window) != nil
        }
        XCTAssertTrue(shown)
        let offered = try XCTUnwrap(driver.findView(identifier: "aere.extensionPermissionAllowPrivate", in: window) as? ScribbleToggle)
        XCTAssertFalse(offered.isOn, "Off by default")
        XCTAssertTrue(driver.pressElement(identifier: "aere.extensionPermissionAllow", in: window))
        try await waitForExtensionsIdle()
        browser.dismissOverlay()
        let record = try extensionRecord(named: "Private Probe")
        XCTAssertFalse(record.allowsPrivate)

        // A normal window: content script + toolbar button.
        let normalTab = try await openExtensionTarget(in: browser)
        let injected = await extensionMarker("privprobe", in: normalTab, expectInjected: true)
        XCTAssertTrue(injected)
        XCTAssertTrue(hasButton(record.id, in: window))

        // Incognito, not allowed: no button, no popup, no content script.
        let incognito = app.openIncognitoWindow()
        let privateWindow = try XCTUnwrap(incognito.window)
        let privateTab = try await openExtensionTarget(in: incognito)
        let leaked = await extensionMarker("privprobe", in: privateTab, expectInjected: false)
        XCTAssertFalse(leaked, "No content script in incognito until allowed")
        XCTAssertFalse(hasButton(record.id, in: privateWindow), "No toolbar button in incognito")
        XCTAssertTrue(manager.privateContexts.isEmpty)
        let privateController = try XCTUnwrap(manager.privateController, "Incognito web views get the private controller")
        XCTAssertFalse(privateController.configuration.isPersistent, "Nothing stored on disk for private windows")
        XCTAssertEqual(privateController.configuration.defaultWebsiteDataStore?.isPersistent, false)
        manager.performAction(record.id, in: incognito)
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertNil(driver.findView(identifier: "aere.extensionPopup", in: privateWindow), "No popup either")
        saveSnapshot(window: privateWindow, "m9-private-extension-off")

        // Allow it in the manager card.
        try runCommand("extensions", in: browser)
        let rowToggle = try toggle("aere.extensionPrivateToggle.\(record.id.uuidString)", in: window)
        XCTAssertFalse(rowToggle.isOn)
        saveSnapshot(window: window, "m9-private-extension-manager")
        XCTAssertTrue(driver.pressElement(identifier: "aere.extensionPrivateToggle.\(record.id.uuidString)", in: window))
        XCTAssertTrue(try extensionRecord(named: "Private Probe").allowsPrivate)
        let loaded = await waitUntil(timeout: 10) { manager.isLoadedPrivately(record.id) }
        XCTAssertTrue(loaded, "A private context loads")
        browser.dismissOverlay()
        let stored = await (try XCTUnwrap(app.store)).storedExtensions()
        XCTAssertEqual(stored.first { $0.id == record.id }?.allowsPrivate, true, "Stored (schema v9)")
        let context = try XCTUnwrap(manager.privateContexts[record.id])
        XCTAssertTrue(context.hasAccessToPrivateData)
        XCTAssertFalse(manager.context(for: record.id)?.hasAccessToPrivateData ?? true,
                       "The normal context still has no private access")

        let buttonShown = await waitUntil { self.hasButton(record.id, in: privateWindow) }
        XCTAssertTrue(buttonShown, "The toolbar button appears in incognito")
        let reloaded = try await openExtensionTarget(in: incognito)
        let nowInjected = await extensionMarker("privprobe", in: reloaded, expectInjected: true)
        XCTAssertTrue(nowInjected, "The content script runs in incognito once allowed")

        // The popup sees the incognito tab.
        let popup = try await openExtensionPopup(record.id, in: privateWindow)
        let popupView = try XCTUnwrap(popup.popupWebView)
        let titled = await waitUntilAsync(timeout: 8) {
            ((try? await self.evaluateJavaScript("document.getElementById('tab-title').textContent", in: popupView)) as? String)
                == "Extension Target"
        }
        XCTAssertTrue(titled, "The popup's tabs.query sees the private tab")
        await saveComposedSnapshot(window: privateWindow, "m9-private-extension-popup")
        incognito.dismissOverlay()

        // Off again: gone from incognito, still in the normal window.
        try runCommand("extensions", in: browser)
        XCTAssertTrue(driver.pressElement(identifier: "aere.extensionPrivateToggle.\(record.id.uuidString)", in: window))
        browser.dismissOverlay()
        XCTAssertNil(manager.privateContexts[record.id])
        let buttonGone = await waitUntil { !self.hasButton(record.id, in: privateWindow) }
        XCTAssertTrue(buttonGone)
        let after = try await openExtensionTarget(in: incognito)
        let afterInjected = await extensionMarker("privprobe", in: after, expectInjected: false)
        XCTAssertFalse(afterInjected)
        XCTAssertTrue(hasButton(record.id, in: window))

        // The private session ends with the last incognito window.
        incognito.window?.close()
        XCTAssertNil(manager.privateController)
    }

    private func prv_WebKitGatesContentScriptsInPrivateWebViewsOnHasAccessToPrivateData() async throws {
        _ = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        let manager = try extensionManager
        let source = try makeExtension(name: "Gate Probe", key: "gateprobe")
        let record = try await installAndAllow(source, named: "Gate Probe", in: browser)
        try workspace.extensions.setAllowsPrivate(record.id, true)
        let incognito = app.openIncognitoWindow()
        XCTAssertNil(manager.privateController, "Created with the first private web view")
        _ = try await openExtensionTarget(in: incognito)
        let loaded = await waitUntil(timeout: 10) { manager.isLoadedPrivately(record.id) }
        XCTAssertTrue(loaded)
        let context = try XCTUnwrap(manager.privateContexts[record.id])

        // The same loaded context, with the flag off: WebKit doesn't inject into the ephemeral web view.
        context.hasAccessToPrivateData = false
        let gated = try await openExtensionTarget(in: incognito)
        let gatedInjected = await extensionMarker("gateprobe", in: gated, expectInjected: false)
        context.hasAccessToPrivateData = true
        let open = try await openExtensionTarget(in: incognito)
        let openInjected = await extensionMarker("gateprobe", in: open, expectInjected: true)
        print("PRIVATE-EXT: injected without hasAccessToPrivateData = \(gatedInjected), with = \(openInjected)")
        XCTAssertFalse(gatedInjected, "WebKit keeps content scripts out of private web views without private access")
        XCTAssertTrue(openInjected)
    }

    private func prv_AllowedAtInstallIsStoredAndComesBackAfterARelaunch() async throws {
        let storageID = UUID()
        _ = relaunchSession(storageID: storageID, arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        let window = try mainWindow(of: browser)
        let source = try makeExtension(name: "Remembered", key: "remembered")
        try installExtension(source, in: browser)
        let shown = await waitUntil(timeout: 10) {
            self.driver.findView(identifier: "aere.extensionPermissionAllowPrivate", in: window) != nil
        }
        XCTAssertTrue(shown)
        saveSnapshot(window: window, "m9-private-extension-permission")
        XCTAssertTrue(driver.pressElement(identifier: "aere.extensionPermissionAllowPrivate", in: window))
        XCTAssertTrue(driver.pressElement(identifier: "aere.extensionPermissionAllow", in: window))
        try await waitForExtensionsIdle()
        browser.dismissOverlay()
        XCTAssertTrue(try extensionRecord(named: "Remembered").allowsPrivate, "Chosen on the permission card")

        // A denied install never runs in private windows, whatever the switch said.
        let denied = try writeTestExtension(in: try XCTUnwrap(prv_scratch), name: "Denied", key: "deniedext")
        try installExtension(denied, in: browser)
        let deniedShown = await waitUntil(timeout: 10) {
            self.driver.findView(identifier: "aere.extensionPermissionAllowPrivate", in: window) != nil
        }
        XCTAssertTrue(deniedShown)
        XCTAssertTrue(driver.pressElement(identifier: "aere.extensionPermissionAllowPrivate", in: window))
        XCTAssertTrue(driver.pressElement(identifier: "aere.extensionPermissionDeny", in: window))
        try await waitForExtensionsIdle()
        browser.dismissOverlay()
        XCTAssertFalse(try extensionRecord(named: "Denied").allowsPrivate)

        _ = relaunchSession(storageID: storageID, arguments: ["-AppleInterfaceStyle", "Light"])
        let record = try extensionRecord(named: "Remembered")
        XCTAssertTrue(record.allowsPrivate, "Survives a relaunch")
        let manager = try extensionManager
        XCTAssertNil(manager.privateController, "No private controller until an incognito window needs one")
        let incognito = app.openIncognitoWindow()
        let tab = try await openExtensionTarget(in: incognito)
        let injected = await extensionMarker("remembered", in: tab, expectInjected: true)
        XCTAssertTrue(injected, "Runs in incognito after the relaunch")
        let privateWindow = try XCTUnwrap(incognito.window)
        let button = await waitUntil { self.hasButton(record.id, in: privateWindow) }
        XCTAssertTrue(button)
        XCTAssertFalse(hasButton(try extensionRecord(named: "Denied").id, in: privateWindow))
    }

    // MARK: - From AdversarialM15bE2ETests

    // (M15b QA) Trying to break M15b: CRX3 headers cut at every byte, oversized and malformed protobuf, proofs that
    // lie, signed archives that try to write outside the extension folder; Chrome Web Store addresses that look right
    // but aren't, and downloads that redirect, stall, lie about their size or loop; extensions that ask for site access
    // many times at once, again right after the user waved the card away, from a private window, or under the pointer;
    // badge and title text in every awkward shape, huge / missing / SVG icons and more extensions than one toolbar row
    // holds; tab-event storms, incognito tabs and closing a second window; in-app ATC with non-web links, script
    // popups (OAuth), lookalike hosts and rules that point home or at a deleted Space; Easels with hostile names and
    // picture paths, huge documents, two windows editing one Easel, and a Space or profile deleted under an open Easel;
    // databases at v13, hand-downgraded to v14, with damaged pictures and documents, and opened twice.
    //
    // Fixture server only (127.0.0.1, localhost and [::1]); keys exist only in memory; the real Chrome Web Store is
    // never contacted.

    private var m15b_scratch: URL!

    // MARK: Fixtures

    private func manifest(_ name: String, extra: String = "") -> String {
        """
        { "manifest_version": 3, "name": "\(name)", "version": "1.0"\(extra.isEmpty ? "" : ", " + extra) }
        """
    }

    /// A zip (written byte by byte) of `entries`.
    private func m15b_zipData(_ build: (inout ZipFixtureWriter) -> Void) throws -> Data {
        var writer = ZipFixtureWriter()
        build(&writer)
        let url = m15b_scratch.appendingPathComponent("z-\(UUID().uuidString).zip")
        try writer.write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        return try Data(contentsOf: url)
    }

    private func le32(_ value: UInt32) -> Data {
        withUnsafeBytes(of: value.littleEndian) { Data($0) }
    }

    private func crxID(_ key: CRXFixtureWriter.Key) -> Data { Data(SHA256.hash(data: key.publicKeySPKI).prefix(16)) }

    /// A proof (field body) by `key` over `signedData` + `archive`.
    private func proof(_ key: CRXFixtureWriter.Key, signedData: Data, archive: Data) -> Data {
        var message = Data("CRX3 SignedData".utf8) + Data([0])
        message.append(le32(UInt32(signedData.count)))
        message.append(signedData)
        message.append(archive)
        return CRXFixtureWriter.field(1, key.publicKeySPKI) + CRXFixtureWriter.field(2, key.sign(message))
    }

    private func m15b_crx(header: Data, archive: Data, version: UInt32 = 3, declaredLength: UInt32? = nil) -> Data {
        Data("Cr24".utf8) + le32(version) + le32(declaredLength ?? UInt32(header.count)) + header + archive
    }

    private func refusal(_ data: Data) -> ExtensionPackageError? {
        do {
            _ = try CRXVerifier.verify(data)
            return nil
        } catch {
            return error as? ExtensionPackageError
        }
    }

    private func m15b_write(_ data: Data, _ name: String) throws -> URL {
        let url = m15b_scratch.appendingPathComponent(name)
        try data.write(to: url)
        return url
    }

    /// A 32-bit solid PNG of `size` px (CoreGraphics fill, lesson #333).
    private func png(_ size: Int, red: CGFloat = 0.1, green: CGFloat = 0.5, blue: CGFloat = 0.9) throws -> Data {
        let rep = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size, bitsPerSample: 8,
                                                 samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                                 colorSpaceName: .calibratedRGB, bytesPerRow: 0, bitsPerPixel: 0))
        let context = try XCTUnwrap(NSGraphicsContext(bitmapImageRep: rep))
        context.cgContext.setFillColor(CGColor(srgbRed: red, green: green, blue: blue, alpha: 1))
        context.cgContext.fill(CGRect(x: 0, y: 0, width: size, height: size))
        context.flushGraphics()
        return try XCTUnwrap(rep.representation(using: .png, properties: [:]))
    }

    /// An unpacked extension folder of `files`.
    private func folder(_ files: [String: Data]) throws -> URL {
        let url = m15b_scratch.appendingPathComponent("ext-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        for (name, data) in files { try data.write(to: url.appendingPathComponent(name)) }
        return url
    }

    private func text(_ files: [String: String]) -> [String: Data] { files.mapValues { Data($0.utf8) } }

    /// Installs an extension that asks for nothing (no permission card) and returns its record.
    private func installQuietly(_ source: URL, named name: String, in browser: BrowserWindowController) async throws -> ExtensionRecord {
        try installExtension(source, in: browser)
        try await waitForExtensionsIdle()
        let record = try extensionRecord(named: name)
        let loaded = await waitUntil(timeout: 10) { (try? self.extensionManager.isLoaded(record.id)) == true }
        XCTAssertTrue(loaded, "\(name) loads")
        return record
    }

    private func m15b_toolbarButton(_ id: UUID, in window: NSWindow) -> ExtensionToolbarButton? {
        driver.findView(identifier: "aere.extensionAction.\(id.uuidString)", in: window) as? ExtensionToolbarButton
    }

    private func siteCard(in window: NSWindow) -> ExtensionSiteAccessCard? {
        driver.findView(identifier: "aere.extensionSiteAccessCard", in: window) as? ExtensionSiteAccessCard
    }

    private static let bidiAndControls: Set<UInt32> = [0x202A, 0x202B, 0x202C, 0x202D, 0x202E, 0x2066, 0x2067, 0x2068,
                                                       0x2069, 0x200E, 0x200F, 0x0A, 0x0D, 0x09]

    private func isClean(_ text: String) -> Bool {
        !text.unicodeScalars.contains { Self.bidiAndControls.contains($0.value) }
    }

    // MARK: 3. Site access

    /// A popup that runs a script in every tab of its window at once and writes the hosts (or "error") into #result.
    private func paintersFiles(name: String, allTabs: Bool) -> [String: Data] {
        let manifest = """
        { "manifest_version": 3, "name": "\(name)", "version": "1.0", "permissions": ["scripting", "tabs"],
          "optional_host_permissions": ["http://*/*"], "action": { "default_popup": "popup.html", "default_title": "\(name)" } }
        """
        let popup = """
        <!doctype html><html><head><meta charset="utf-8"></head>
        <body style="font: 14px sans-serif; margin: 12px"><div id="result">pending</div><script src="popup.js"></script></body></html>
        """
        let query = allTabs ? "{ currentWindow: true }" : "{ active: true, currentWindow: true }"
        let script = """
        const api = globalThis.browser || globalThis.chrome;
        (async () => {
          const tabs = await api.tabs.query(\(query));
          const results = await Promise.allSettled(tabs.map((t) => api.scripting.executeScript({ target: { tabId: t.id },
            func: () => location.host })));
          document.getElementById('result').textContent = JSON.stringify(results.map((r) =>
            r.status === 'fulfilled' ? String(r.value[0].result) : 'error'));
        })();
        """
        return text(["manifest.json": manifest, "popup.html": popup, "popup.js": script])
    }

    private func popupResult(in window: NSWindow) async throws -> [String]? {
        let shown = await waitUntil(timeout: 10) {
            (self.driver.findView(identifier: "aere.extensionPopup", in: window) as? ExtensionPopupCard)?.popupWebView != nil
        }
        guard shown, let card = driver.findView(identifier: "aere.extensionPopup", in: window) as? ExtensionPopupCard,
              let web = card.popupWebView else { return nil }
        var result: String?
        _ = await waitUntilAsync(timeout: 10) {
            result = try? await web.evaluateJavaScript("document.getElementById('result').textContent") as? String
            return result != nil && result != "pending"
        }
        guard let data = result?.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode([String].self, from: data)
    }

    // MARK: 4. Toolbar

    private func setAction(_ script: String, popup card: ExtensionPopupCard) async throws {
        let web = try XCTUnwrap(card.popupWebView)
        _ = try await web.evaluateJavaScript("(globalThis.browser || globalThis.chrome).action.\(script).then(() => {}); 0")
    }

    private func jsString(_ text: String) throws -> String {
        try XCTUnwrap(String(data: JSONEncoder().encode(text), encoding: .utf8))
    }

    // MARK: 5. Tab events

    private var loggerFiles: [String: Data] {
        let manifest = """
        { "manifest_version": 3, "name": "Storm Log", "version": "1.0", "permissions": ["tabs"],
          "host_permissions": ["http://127.0.0.1/*"], "background": { "service_worker": "background.js" },
          "action": { "default_title": "Storm Log" } }
        """
        let background = """
        const api = globalThis.browser || globalThis.chrome;
        const counts = { created: 0, removed: 0, activated: 0, wincreated: 0, winremoved: 0 };
        let chain = Promise.resolve();
        function log(key) {
          counts[key] += 1;
          chain = chain.then(() => api.action.setTitle({ title: 'log:' + JSON.stringify(counts) })).catch(() => {});
        }
        api.tabs.onCreated.addListener(() => log('created'));
        api.tabs.onRemoved.addListener(() => log('removed'));
        api.tabs.onActivated.addListener(() => log('activated'));
        api.windows.onCreated.addListener(() => log('wincreated'));
        api.windows.onRemoved.addListener(() => log('winremoved'));
        """
        return text(["manifest.json": manifest, "background.js": background])
    }

    private func logged(_ id: UUID, in window: NSWindow) -> [String: Int] {
        guard let tip = m15b_toolbarButton(id, in: window)?.toolTip, tip.hasPrefix("log:"),
              let data = tip.dropFirst(4).data(using: .utf8) else { return [:] }
        return (try? JSONDecoder().decode([String: Int].self, from: data)) ?? [:]
    }

    // MARK: 1. CRX parsing

    private func m15b_CRXParserRefusesEveryMalformedHeaderAndSignedArchivesCantEscape() throws {
        let key = CRXFixtureWriter.Key.newECDSA()
        let zip = try m15b_zipData { $0.add("manifest.json", manifest("Crx Target")) }
        let valid = CRXFixtureWriter.make(zip: zip, signers: [key])
        XCTAssertEqual(try CRXVerifier.verify(valid).extensionID, key.extensionID)

        // Cut at every byte: refused, never a crash or a hang.
        let started = Date()
        for length in 0..<valid.count {
            XCTAssertNotNil(refusal(Data(valid.prefix(length))), "Prefix of \(length) bytes accepted")
        }
        XCTAssertLessThan(Date().timeIntervalSince(started), 20, "Truncations are cheap")
        // A slice that doesn't start at index 0 (Data indices) verifies the same.
        let padded = Data([0, 0, 0]) + valid
        XCTAssertEqual(try CRXVerifier.verify(padded.subdata(in: 3..<padded.count)).extensionID, key.extensionID)
        XCTAssertEqual(try CRXVerifier.verify(padded[3...]).extensionID, key.extensionID)

        let signedData = CRXFixtureWriter.field(1, crxID(key))
        let goodProof = CRXFixtureWriter.field(3, proof(key, signedData: signedData, archive: zip))
        let tail = CRXFixtureWriter.field(10000, signedData)

        // A header of exactly 1 MB (an unknown filler field) is accepted; one byte more is refused before parsing.
        let base = goodProof + tail
        let fillerSize = CRXVerifier.maxHeaderLength - base.count - 2 - 3
        let exact = base + CRXFixtureWriter.field(99, Data(count: fillerSize))
        XCTAssertEqual(exact.count, CRXVerifier.maxHeaderLength)
        XCTAssertEqual(try CRXVerifier.verify(m15b_crx(header: exact, archive: zip)).extensionID, key.extensionID)
        let over = base + CRXFixtureWriter.field(99, Data(count: fillerSize + 1))
        XCTAssertEqual(refusal(m15b_crx(header: over, archive: zip)), .truncatedCRX)
        // Declared lengths past the file or past the cap.
        for declared in [UInt32(CRXVerifier.maxHeaderLength), UInt32(CRXVerifier.maxHeaderLength + 1), UInt32.max, UInt32(base.count + 1)] {
            XCTAssertEqual(refusal(m15b_crx(header: base, archive: zip, declaredLength: declared)), .truncatedCRX, "\(declared)")
        }
        // Versions.
        XCTAssertEqual(refusal(m15b_crx(header: base, archive: zip, version: 2)), .crx2NotAccepted)
        for version in [UInt32(0), 4, UInt32.max] {
            XCTAssertEqual(refusal(m15b_crx(header: base, archive: zip, version: version)), .unsupportedCRXVersion(version))
        }
        // Not followed by a zip.
        XCTAssertEqual(refusal(m15b_crx(header: base, archive: Data("PK\u{01}\u{02}".utf8) + zip)), .truncatedCRX)

        // Protobuf that lies.
        let malformed: [(String, Data)] = [
            ("11-byte varint", Data(repeating: 0xFF, count: 11)),
            ("10-byte key, no value", Data(repeating: 0x80, count: 9) + Data([0x01])),
            ("length past the end", Data([0x12, 0x64, 1, 2, 3, 4, 5])),
            ("length 2^64-1", Data([0x12]) + CRXFixtureWriter.varint(UInt64.max) + Data([1, 2, 3])),
            ("nested proof with a 2^40 length", CRXFixtureWriter.field(2, Data([0x0A]) + CRXFixtureWriter.varint(1 << 40) + Data("abc".utf8))),
            ("proof without a signature", CRXFixtureWriter.field(3, CRXFixtureWriter.field(1, key.publicKeySPKI)) + tail),
            ("proof that is a varint", Data([0x18, 0x01]) + tail),
            ("wire type 3", Data([0x0B, 0x00])),
            ("wire type 4", Data([0x0C])),
            ("wire type 6", Data([0x0E, 0x00])),
            ("wire type 7", Data([0x0F, 0x00])),
            ("fixed64 cut short", Data([0x09, 1, 2, 3])),
            ("fixed32 cut short", Data([0x0D, 1])),
        ]
        for (label, header) in malformed {
            let error = refusal(m15b_crx(header: header, archive: zip))
            XCTAssertTrue(error == .malformedCRXHeader || error == .unsignedCRX, "\(label): \(String(describing: error))")
        }
        // An empty key and signature: a proof that can't verify.
        let empty = CRXFixtureWriter.field(3, CRXFixtureWriter.field(1, Data()) + CRXFixtureWriter.field(2, Data()))
        XCTAssertEqual(refusal(m15b_crx(header: empty + tail, archive: zip)), .badCRXSignature)
        // An RSA key whose DER says it is 4 GB long.
        let hugeDER = CRXFixtureWriter.field(2, CRXFixtureWriter.field(1, Data([0x30, 0x84, 0xFF, 0xFF, 0xFF, 0xFF, 0x30]))
                                                + CRXFixtureWriter.field(2, Data(count: 256)))
        XCTAssertEqual(refusal(m15b_crx(header: goodProof + hugeDER + tail, archive: zip)), .badCRXSignature)
        // The developer's valid proof plus one invalid extra proof: every proof must verify.
        let other = CRXFixtureWriter.Key.newECDSA()
        let forged = CRXFixtureWriter.field(3, CRXFixtureWriter.field(1, other.publicKeySPKI) + CRXFixtureWriter.field(2, Data(count: 70)))
        XCTAssertEqual(refusal(m15b_crx(header: goodProof + forged + tail, archive: zip)), .badCRXSignature)
        // crx_id of the wrong length (signed correctly): not bound to a key.
        for length in [0, 15, 17, 32] {
            let wrongID = CRXFixtureWriter.field(1, Data(crxID(key).prefix(length)) + Data(count: max(0, length - 16)))
            let header = CRXFixtureWriter.field(3, proof(key, signedData: wrongID, archive: zip)) + CRXFixtureWriter.field(10000, wrongID)
            XCTAssertEqual(refusal(m15b_crx(header: header, archive: zip)), .unsignedCRX, "crx_id of \(length) bytes")
        }
        // Two signed_header_data fields: the last one counts (protobuf), and the proofs must cover that one.
        let otherData = CRXFixtureWriter.field(1, crxID(other))
        let otherProof = CRXFixtureWriter.field(3, proof(other, signedData: otherData, archive: zip))
        XCTAssertEqual(try CRXVerifier.verify(m15b_crx(header: otherProof + tail + CRXFixtureWriter.field(10000, otherData), archive: zip)).extensionID,
                       other.extensionID)
        XCTAssertEqual(refusal(m15b_crx(header: otherProof + CRXFixtureWriter.field(10000, otherData) + tail, archive: zip)), .badCRXSignature)
        // 50,000 unknown fields before the proof: parsed in linear time.
        var noise = Data()
        for _ in 0..<50_000 { noise.append(contentsOf: [0x08, 0x01]) }
        let noisyStart = Date()
        XCTAssertEqual(try CRXVerifier.verify(m15b_crx(header: noise + goodProof + tail, archive: zip)).extensionID, key.extensionID)
        XCTAssertLessThan(Date().timeIntervalSince(noisyStart), 5)
        // Store installs: the signed id must be the one asked for.
        XCTAssertThrowsError(try CRXVerifier.verify(valid, expectedID: other.extensionID))

        // Validly signed archives that try to write outside the extension's folder, link out, or explode.
        let root = m15b_scratch.appendingPathComponent("Extensions", isDirectory: true)
        let marker = "m15b-qa-escape-\(UUID().uuidString.prefix(6))"
        let hostile: [(String, (inout ZipFixtureWriter) -> Void)] = [
            ("../", { $0.add("../\(marker).txt", "out") }),
            ("nested ../", { $0.add("sub/../../\(marker).txt", "out") }),
            ("absolute", { $0.add("/tmp/\(marker).txt", "out") }),
            ("home", { $0.add("~/\(marker).txt", "out") }),
            ("backslash", { $0.add("..\\\(marker).txt", "out") }),
            ("symbolic link", { $0.add(.init(name: "link", data: Data("/etc".utf8), unixMode: 0o120777)) }),
            ("deflate bomb", { $0.add(.init(name: "bomb.bin", data: Data(count: 20 * 1_048_576), deflate: true, declaredSize: 1000)) }),
            ("declared 2 × 70 MB", {
                $0.add(.init(name: "a.bin", data: Data(count: 10), declaredSize: 70 * 1_048_576))
                $0.add(.init(name: "b.bin", data: Data(count: 10), declaredSize: 70 * 1_048_576))
            }),
            ("duplicate names", { $0.add("dup.js", "1"); $0.add("DUP.js", "2") }),
        ]
        for (label, build) in hostile {
            let archive = try m15b_zipData { writer in
                writer.add("manifest.json", manifest("Hostile"))
                build(&writer)
            }
            let file = try m15b_write(CRXFixtureWriter.make(zip: archive, signers: [key]), "hostile.crx")
            XCTAssertThrowsError(try ExtensionPackage.install(from: file, into: root), label) { error in
                guard case .unzipFailed = error as? ExtensionPackageError else {
                    return XCTFail("\(label): \(error)")
                }
            }
            let left = (try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []
            XCTAssertTrue(left.isEmpty, "\(label): nothing left behind (\(left))")
        }
        for place in [m15b_scratch!, URL(fileURLWithPath: "/tmp"), FileManager.default.homeDirectoryForCurrentUser] {
            XCTAssertFalse(FileManager.default.fileExists(atPath: place.appendingPathComponent("\(marker).txt").path), "Escaped to \(place.path)")
        }
        // The same archive without the hostile entry installs (so each refusal above was the entry's).
        let clean = try m15b_write(CRXFixtureWriter.make(zip: try m15b_zipData { $0.add("manifest.json", manifest("Hostile")) }, signers: [key]),
                              "clean.crx")
        let unpacked = try ExtensionPackage.install(from: clean, into: root)
        XCTAssertEqual(unpacked.crxID, key.extensionID)
    }

    // MARK: 2. Store install

    private func m15b_StoreAddressesAndDownloadTransportRules() async throws {
        let id = String(repeating: "abcdefghijklmnop", count: 2)
        let accepted = [
            "https://chromewebstore.google.com/detail/x/\(id)",
            "HTTPS://ChromeWebStore.Google.com/detail/x/\(id)?hl=de#reviews",
            "https://someone@chromewebstore.google.com/detail/x/\(id)",
            "chrome.google.com/webstore/detail/\(id)",
            "\n \(id)\t",
        ]
        for text in accepted { XCTAssertEqual(ChromeWebStore.extensionID(from: text), id, text) }
        let refused = [
            "https://chromewebstore.google.com@evil.example/detail/x/\(id)",
            "https://chromewebstore.google.com.evil.example/detail/x/\(id)",
            "https://evilchromewebstore.google.com/detail/x/\(id)",
            "https://chromewebstore.google.co/detail/x/\(id)",
            "https://chromewebstore.google.com/search/\(id)",
            "https://chrome.google.com/detail/\(id)",
            "ftp://chromewebstore.google.com/detail/x/\(id)",
            "javascript:chromewebstore.google.com/detail/\(id)",
            "https://chromewebstore.google.com/detail/x/\(id.uppercased())",
            "https://chromewebstore.google.com/detail/x/\(id)q",
            "https://chromewebstore.google.com/detail/x/\(String(id.dropLast()))q",
            "\(String(id.prefix(16)))\n\(String(id.suffix(16)))",
            String(repeating: "a", count: 31),
            "",
        ]
        for text in refused { XCTAssertNil(ChromeWebStore.extensionID(from: text), text) }
        // The download address only ever uses the template.
        XCTAssertNil(ChromeWebStore.downloadURL(for: "../../x", template: ChromeWebStore.downloadTemplate))
        XCTAssertNil(ChromeWebStore.downloadURL(for: id, template: "file:///tmp/%s.crx"))

        // (#346) Redirects: https anywhere; loopback http only when the download started at loopback http.
        let store = try XCTUnwrap(URL(string: "https://clients2.google.com/service/update2/crx?x=1"))
        let local = try XCTUnwrap(URL(string: "http://127.0.0.1:8080/cws"))
        func allowed(_ to: String, from: URL?) -> Bool { ChromeWebStore.isAllowedRedirect(to: URL(string: to)!, from: from) }
        XCTAssertTrue(allowed("https://clients2.googleusercontent.com/crx/blobs/x", from: store))
        XCTAssertFalse(allowed("http://127.0.0.1:631/printers", from: store), "The real store can't point Aere at this Mac")
        XCTAssertFalse(allowed("http://localhost/x", from: store))
        XCTAssertFalse(allowed("http://[::1]/x", from: store))
        XCTAssertFalse(allowed("http://example.com/x.crx", from: store))
        XCTAssertTrue(allowed("http://localhost:9/x", from: local))
        XCTAssertFalse(allowed("http://example.com/x", from: local))
        XCTAssertFalse(allowed("file:///etc/passwd", from: local))
        XCTAssertFalse(allowed("ftp://127.0.0.1/x", from: local))

        // The fixture "store".
        fixtureServer.registerRoute("/cwsq/ok") { _ in .init(contentType: "text/html", body: Data("CRX bytes".utf8)) }
        fixtureServer.registerRoute("/cwsq/500") { _ in .html("no", statusCode: 500, statusText: "Server Error") }
        fixtureServer.registerRoute("/cwsq/304") { _ in .init(statusCode: 304, statusText: "Not Modified", body: Data()) }
        fixtureServer.registerRoute("/cwsq/insecure") { _ in
            .init(statusCode: 302, statusText: "Found", headers: ["Location": "http://aere-qa.invalid/x.crx"], body: Data())
        }
        let loopPath = fixtureURL("/cwsq/loop").absoluteString
        fixtureServer.registerRoute("/cwsq/loop") { _ in
            .init(statusCode: 302, statusText: "Found", headers: ["Location": loopPath], body: Data())
        }
        let bigBody = Data(repeating: 0x41, count: 1_048_576)
        fixtureServer.registerRoute("/cwsq/big") { _ in .init(contentType: "application/x-chrome-extension", body: bigBody) }
        fixtureServer.registerRoute("/cwsq/big-stream") { _ in
            .init(contentType: "application/x-chrome-extension", body: bigBody, trickle: 0.4, chunks: 16, omitsContentLength: true)
        }
        let smallBody = Data(repeating: 0x42, count: 100_000)
        fixtureServer.registerRoute("/cwsq/small-stream") { _ in
            .init(contentType: "application/octet-stream", body: smallBody, omitsContentLength: true)
        }
        fixtureServer.registerRoute("/cwsq/stall") { _ in .init(body: Data("late".utf8), delay: 30) }

        func failure(_ path: String) async -> ExtensionStoreDownload.Failure? {
            do {
                _ = try await ExtensionStoreDownload.fetch(fixtureURL(path))
                return nil
            } catch {
                return error as? ExtensionStoreDownload.Failure
            }
        }
        // A content type that lies doesn't matter (the signature decides later).
        let ok = try await ExtensionStoreDownload.fetch(fixtureURL("/cwsq/ok"))
        XCTAssertEqual(ok, Data("CRX bytes".utf8))
        let serverError = await failure("/cwsq/500")
        XCTAssertEqual(serverError, .http(500))
        let notModified = await failure("/cwsq/304")
        XCTAssertEqual(notModified, .http(304))
        let insecure = await failure("/cwsq/insecure")
        XCTAssertEqual(insecure, .insecureRedirect, "A redirect to plain http elsewhere is stopped before it is followed")
        let loopStart = Date()
        let loop = await failure("/cwsq/loop")
        if case .network = loop {} else { XCTFail("A redirect loop ends in an error: \(String(describing: loop))") }
        XCTAssertLessThan(Date().timeIntervalSince(loopStart), 15)

        // Size cap, lowered for the test: declared too big → stopped at once; no Content-Length → stopped while streaming.
        ExtensionStoreDownload.maxBytes = 256 * 1024
        let declared = await failure("/cwsq/big")
        XCTAssertEqual(declared, .tooLarge)
        let streamed = await failure("/cwsq/big-stream")
        XCTAssertEqual(streamed, .tooLarge, "Cut while streaming, not after buffering")
        let small = try await ExtensionStoreDownload.fetch(fixtureURL("/cwsq/small-stream"))
        XCTAssertEqual(small.count, smallBody.count, "Under the cap without a Content-Length: the whole body")

        // A stalled response times out (timeout lowered for the test).
        ExtensionStoreDownload.requestTimeout = 1.5
        let stallStart = Date()
        let stalled = await failure("/cwsq/stall")
        if case .network = stalled {} else { XCTFail("A stalled download fails: \(String(describing: stalled))") }
        XCTAssertLessThan(Date().timeIntervalSince(stallStart), 12)
        ExtensionStoreDownload.requestTimeout = 30

        // Through the Extensions card: a too-large download is refused with a message and leaves no file behind.
        _ = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        let window = try mainWindow(of: browser)
        let manager = try extensionManager
        manager.storeDownloadTemplate = fixtureURL("/cwsq/big-stream").absoluteString + "?id=%s"
        try runCommand("extensions", in: browser)
        let field = try textField("aere.extensionStoreURLInput", in: window)
        driver.typeText(id, into: field)
        XCTAssertTrue(driver.pressElement(identifier: "aere.extensionStoreInstallButton", in: window))
        try await waitForExtensionsIdle()
        XCTAssertTrue(bannerMessage("aere.extensionErrorBanner", in: window)?.contains("larger than") == true,
                      bannerMessage("aere.extensionErrorBanner", in: window) ?? "no banner")
        XCTAssertTrue(app.workspace?.extensions.records.isEmpty == true)
        let leftovers = ((try? FileManager.default.contentsOfDirectory(atPath: manager.root.path)) ?? []).filter { $0.hasPrefix(".store-") }
        XCTAssertTrue(leftovers.isEmpty, "\(leftovers)")
        // A body that isn't a CRX at all, served as one.
        manager.storeDownloadTemplate = fixtureURL("/cwsq/ok").absoluteString + "?id=%s"
        field.stringValue = ""
        driver.typeText(id, into: field)
        XCTAssertTrue(driver.pressElement(identifier: "aere.extensionStoreInstallButton", in: window))
        try await waitForExtensionsIdle()
        XCTAssertTrue(bannerMessage("aere.extensionErrorBanner", in: window)?.contains("CRX header") == true,
                      bannerMessage("aere.extensionErrorBanner", in: window) ?? "no banner")
        let cleaned = await waitUntil(timeout: 3) {
            ((try? FileManager.default.contentsOfDirectory(atPath: manager.root.path)) ?? []).allSatisfy { !$0.hasPrefix(".") }
        }
        XCTAssertTrue(cleaned, "Downloaded and temporary files are deleted")
    }

    private func m15b_ToolbarBadgesTitlesIconsAndMoreExtensionsThanOneRow() async throws {
        _ = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        let window = try mainWindow(of: browser)
        let popupHTML = "<!doctype html><html><head><meta charset=\"utf-8\"></head><body><div style=\"width:200px;height:80px\">Badger</div></body></html>"
        let badger = try await installQuietly(try folder(text([
            "manifest.json": manifest("Badger", extra: "\"action\": { \"default_popup\": \"popup.html\", \"default_title\": \"Badger\" }"),
            "popup.html": popupHTML,
        ])), named: "Badger", in: browser)
        browser.dismissOverlay()
        _ = try await openTabAndWait(fixtureURL("/page-a"))
        let card = try await openExtensionPopup(badger.id, in: window)
        let ready = await waitUntil(timeout: 5) { card.popupWebView != nil }
        XCTAssertTrue(ready)

        let badges = [
            String(repeating: "W", count: 500),
            "\u{202E}gnol\u{202C}",
            "👨‍👩‍👧‍👦🎉🇬🇧",
            "a\nb\rc\td",
            "\u{2067}\u{05D0}\u{05D1}\u{2069}",
            "",
        ]
        for badge in badges {
            try await setAction("setBadgeText({ text: \(try jsString(badge)) })", popup: card)
            browser.refreshExtensionsToolbar()
            let expected = PageText.singleLine(badge, limit: 32)
            let shown = await waitUntil(timeout: 5) {
                browser.refreshExtensionsToolbar()
                return self.m15b_toolbarButton(badger.id, in: window)?.badge == expected
            }
            let button = try XCTUnwrap(m15b_toolbarButton(badger.id, in: window))
            XCTAssertTrue(shown, "Badge \(badge.debugDescription) → \(button.badge.debugDescription), expected \(expected.debugDescription)")
            XCTAssertTrue(isClean(button.badge), button.badge.debugDescription)
            XCTAssertTrue(isClean(button.accessibilityValue() as? String ?? ""))
            XCTAssertNotNil(driver.captureBitmap(for: button), "Draws")
        }
        let title = "Title\u{202E}evil\u{202C}\nline two " + String(repeating: "t", count: 400)
        try await setAction("setTitle({ title: \(try jsString(title)) })", popup: card)
        let titled = await waitUntil(timeout: 5) {
            browser.refreshExtensionsToolbar()
            return self.m15b_toolbarButton(badger.id, in: window)?.toolTip?.hasPrefix("Title") == true
        }
        XCTAssertTrue(titled)
        let tip = m15b_toolbarButton(badger.id, in: window)?.toolTip ?? ""
        XCTAssertTrue(isClean(tip), tip.debugDescription)
        XCTAssertLessThanOrEqual(tip.count, 201)
        try await setAction("setBadgeText({ text: '99+' })", popup: card)
        browser.dismissOverlay()

        // Icons: huge, missing, SVG. Each installs (or is refused cleanly), and the toolbar never breaks.
        let huge = try png(2048)
        let svg = "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"32\" height=\"32\"><rect width=\"32\" height=\"32\" fill=\"red\"/></svg>"
        let icons: [(String, [String: Data], String)] = [
            ("Huge Icon", ["icon.png": huge], "\"icons\": { \"128\": \"icon.png\" }, \"action\": { \"default_icon\": \"icon.png\" }"),
            ("Missing Icon", [:], "\"icons\": { \"32\": \"nope.png\" }, \"action\": { \"default_icon\": { \"16\": \"gone.png\" } }"),
            ("Svg Icon", ["icon.svg": Data(svg.utf8)], "\"icons\": { \"32\": \"icon.svg\" }, \"action\": { \"default_icon\": \"icon.svg\" }"),
        ]
        for (name, files, extra) in icons {
            var all = files
            all["manifest.json"] = Data(manifest(name, extra: extra).utf8)
            try installExtension(try folder(all), in: browser)
            try await waitForExtensionsIdle()
            guard let record = app.workspace?.extensions.records.first(where: { $0.name == name }) else {
                XCTAssertNotNil(bannerMessage("aere.extensionErrorBanner", in: window), "\(name): installed or refused with a message")
                continue
            }
            _ = await waitUntil(timeout: 5) { (try? self.extensionManager.isLoaded(record.id)) == true }
            browser.refreshExtensionsToolbar()
            window.layoutIfNeeded()
            let button = try XCTUnwrap(m15b_toolbarButton(record.id, in: window), name)
            if let icon = button.iconImage {
                XCTAssertLessThanOrEqual(max(icon.size.width, icon.size.height), 64, "\(name): drawn at toolbar size, not \(icon.size)")
            }
            XCTAssertNotNil(driver.captureBitmap(for: button), name)
        }
        browser.dismissOverlay()

        // (#347) More extensions than one row holds: the buttons wrap; every one stays inside the sidebar and presses.
        for index in 0..<14 {
            let source = try folder(text(["manifest.json": manifest("Filler \(index)", extra: "\"action\": { \"default_title\": \"Filler \(index)\" }")]))
            try installExtension(source, in: browser)
        }
        try await waitForExtensionsIdle()
        browser.dismissOverlay()
        let manager = try extensionManager
        let allLoaded = await waitUntil(timeout: 15) {
            (self.app.workspace?.extensions.records ?? []).allSatisfy { manager.isLoaded($0.id) || !$0.isEnabled }
        }
        XCTAssertTrue(allLoaded)
        browser.refreshExtensionsToolbar()
        window.layoutIfNeeded()
        let toolbar = browser.rootView.sidebar.extensionsToolbar
        let sidebar = browser.rootView.sidebar
        XCTAssertGreaterThanOrEqual(toolbar.buttons.count, 15)
        XCTAssertGreaterThan(toolbar.frame.height, ExtensionsToolbarView.rowHeight, "Wrapped onto more rows")
        let sidebarBounds = sidebar.bounds
        for button in toolbar.buttons {
            let inSidebar = toolbar.convert(button.frame, to: sidebar)
            XCTAssertTrue(sidebarBounds.contains(inSidebar), "\(button.toolTip ?? "?") at \(inSidebar) outside \(sidebarBounds)")
            XCTAssertLessThanOrEqual(button.frame.maxX, toolbar.bounds.width + 0.5)
            XCTAssertLessThanOrEqual(button.frame.maxY, toolbar.bounds.height + 0.5)
        }
        // Nothing below the toolbar sits under it.
        XCTAssertGreaterThanOrEqual(sidebar.favoritesGrid.frame.minY, toolbar.frame.maxY)
        saveSnapshot(window: window, "m15bqa-toolbar-wrapped")
    }

    private func m15b_TabEventStormsIncognitoTabsAndClosingASecondWindow() async throws {
        _ = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        let window = try mainWindow(of: browser)
        let workspace = try workspace
        let manager = try extensionManager
        let record = try await installAndAllow(try folder(loggerFiles), named: "Storm Log", in: browser)
        let context = try XCTUnwrap(manager.context(for: record.id))
        let loaded: Bool = await withCheckedContinuation { continuation in
            context.loadBackgroundContent { error in continuation.resume(returning: error == nil) }
        }
        XCTAssertTrue(loaded)
        let home = browser.currentSpace
        let storm = try workspace.createSpace(name: "Storm", theme: .green, profileID: home.profileID)
        func count(_ event: String) -> Int { manager.sentEvents.filter { $0 == event }.count }
        let opensBefore = count("openTab"), closesBefore = count("closeTab")
        let tabsBefore = browser.extensionTabs.count

        // Open 10, switch Spaces back and forth, select around, close 6 — all without waiting.
        var opened: [BrowserTabHandle] = []
        for index in 0..<10 {
            opened.append(browser.openTab(url: fixtureURL(index % 2 == 0 ? "/page-a" : "/page-b"), inBackground: index % 3 == 0))
            if index % 4 == 0 {
                browser.switchToSpace(storm.id)
                browser.switchToSpace(home.id)
            }
        }
        for tab in opened.shuffled() { browser.selectTab(id: tab.id) }
        for _ in 0..<8 {
            browser.switchToSpace(storm.id)
            browser.switchToSpace(home.id)
        }
        for tab in opened.prefix(6) { browser.closeTab(id: tab.id) }
        let settled = await waitUntil(timeout: 10) {
            (count("openTab") - opensBefore) - (count("closeTab") - closesBefore) == browser.extensionTabs.count - tabsBefore
        }
        XCTAssertTrue(settled, "Announced − closed = the tabs that exist (opened \(count("openTab") - opensBefore), closed \(count("closeTab") - closesBefore), live \(browser.extensionTabs.count - tabsBefore))")
        XCTAssertEqual(count("closeTab") - closesBefore, 6, "Only real closes are reported; Space switches aren't")
        let createdLogged = count("openTab")
        let backgroundCaughtUp = await waitUntil(timeout: 15) {
            self.logged(record.id, in: window)["created"] == createdLogged && self.logged(record.id, in: window)["removed"] == 6
        }
        XCTAssertTrue(backgroundCaughtUp, "The background heard every event: \(logged(record.id, in: window)), sent \(createdLogged) opens")

        // Incognito tabs never reach the normal controller (the extension isn't allowed in private windows).
        let before = logged(record.id, in: window)
        let sentBefore = manager.sentEvents.count
        let incognito = app.openIncognitoWindow()
        var privateTabs: [BrowserTabHandle] = []
        for _ in 0..<3 { privateTabs.append(incognito.openTab(url: fixtureURL("/page-a"))) }
        let privateLoaded = await waitForLoad(of: privateTabs[2], title: "Page A")
        XCTAssertTrue(privateLoaded)
        incognito.closeTab(id: privateTabs[0].id)
        incognito.window?.close()
        try await Task.sleep(for: .seconds(1.5))
        XCTAssertEqual(logged(record.id, in: window)["created"], before["created"], "No onCreated for private tabs")
        XCTAssertEqual(logged(record.id, in: window)["removed"], before["removed"], "No onRemoved for private tabs")
        XCTAssertFalse(manager.sentEvents.dropFirst(sentBefore).contains { $0 == "openTab" || $0 == "closeTab" },
                       "\(Array(manager.sentEvents.dropFirst(sentBefore)))")

        // A pinned tab, a second window on the same Space, then that window closes: windows.onRemoved only.
        let pinned = try XCTUnwrap(browser.extensionTabs.last)
        workspace.pin(pinned.id)
        let removedBefore = logged(record.id, in: window)["removed"] ?? 0
        let second = try XCTUnwrap(app.openBrowserWindow())
        let created = await waitUntil(timeout: 10) { (self.logged(record.id, in: window)["wincreated"] ?? 0) >= 1 }
        XCTAssertTrue(created, "\(logged(record.id, in: window))")
        second.window?.close()
        let removed = await waitUntil(timeout: 10) { (self.logged(record.id, in: window)["winremoved"] ?? 0) >= 1 }
        XCTAssertTrue(removed, "\(logged(record.id, in: window))")
        try await Task.sleep(for: .seconds(1))
        XCTAssertEqual(logged(record.id, in: window)["removed"] ?? 0, removedBefore, "The pinned tab lives on in the first window")
        XCTAssertTrue(browser.extensionTabs.contains { $0 === pinned as? WebKitTab })
        XCTAssertFalse((pinned as? WebKitTab)?.isClosed ?? true)
    }

    private func m15b_SiteAccessPromptsQueueIgnoreEarlyPressesStayPerExtensionAndPrivateAnswersArentSaved() async throws {
        _ = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        let window = try mainWindow(of: browser)
        let manager = try extensionManager
        let workspace = try workspace

        // The window's queue on its own first: one card at a time, identical questions share it, stale ones and the
        // overflow are refused without a card, waving the card away refuses the rest; early presses are ignored.
        ExtensionSiteAccessCard.answerDelay = 3
        var answers: [String: String] = [:]
        func record(_ key: String) -> (ExtensionManager.SiteAccessAnswer?) -> Void {
            { answer in answers[key] = answer.map { "\($0)" } ?? "none" }
        }
        var tabClosed = false
        browser.showExtensionSiteAccess(name: "Alpha", sites: ["a.test"], completion: record("a1"))
        browser.showExtensionSiteAccess(name: "Alpha", sites: ["a.test"], completion: record("a2"))
        browser.showExtensionSiteAccess(name: "Beta", sites: ["b.test"], isStale: { tabClosed }, completion: record("b"))
        browser.showExtensionSiteAccess(name: "Gamma", sites: ["c.test"], completion: record("c"))
        for index in 0..<10 {
            browser.showExtensionSiteAccess(name: "Delta \(index)", sites: ["d.test"], completion: record("d\(index)"))
        }
        XCTAssertEqual(driver.findViews(identifier: "aere.extensionSiteAccessCard", in: window).count, 1, "One card, no storm")
        XCTAssertEqual(browser.queuedSiteAccess.count, BrowserWindowController.maxQueuedSiteAccess)
        XCTAssertEqual(browser.overflowedSiteAccess, 4, "Beta, Gamma and six Deltas wait; the other four are refused")
        XCTAssertEqual(answers.values.filter { $0 == "none" }.count, 4)
        let first = try XCTUnwrap(siteCard(in: window))
        XCTAssertTrue(first.titleLabel.stringValue.contains("Alpha"))
        // A press that lands as the card appears (it popped up under the pointer) does nothing.
        XCTAssertTrue(driver.pressElement(identifier: "aere.extensionSiteAccessAlways", in: window))
        XCTAssertTrue(siteCard(in: window) === first, "Pressed too soon: still asking")
        XCTAssertEqual(first.ignoredEarlyPresses, 1)
        XCTAssertNil(answers["a1"])
        ExtensionSiteAccessCard.answerDelay = 0
        tabClosed = true
        XCTAssertTrue(driver.pressElement(identifier: "aere.extensionSiteAccessOnce", in: window))
        XCTAssertEqual(answers["a1"], "allowOnce")
        XCTAssertEqual(answers["a2"], "allowOnce", "The identical question got the same answer")
        let gamma = await waitUntil(timeout: 3) { self.siteCard(in: window)?.titleLabel.stringValue.contains("Gamma") == true }
        XCTAssertTrue(gamma, "Beta's tab closed: refused without a card; Gamma is next")
        XCTAssertEqual(answers["b"], "none")
        browser.dismissOverlay()
        XCTAssertEqual(answers["c"], "none")
        XCTAssertTrue((0..<6).allSatisfy { answers["d\($0)"] == "none" }, "Waving the card away refuses the waiting ones")
        XCTAssertTrue(browser.queuedSiteAccess.isEmpty)
        let noMore = await waitUntil(timeout: 1) { self.siteCard(in: window) != nil }
        XCTAssertFalse(noMore)
        // Names can't turn the rest of the title around (bidi) or span lines.
        let name = ExtensionManager.displayName("Evil\u{202E}moc.elgoog\u{202C}\nSecond line" + String(repeating: "x", count: 200))
        XCTAssertTrue(isClean(name), name)
        XCTAssertLessThanOrEqual(name.count, 61)
        XCTAssertEqual(ExtensionManager.displayName("\u{202E}\n"), "Extension")
        // Early presses were refused above with the default 0.5 s guard; the rest only needs to wait past a short one.
        ExtensionSiteAccessCard.answerDelay = 0.1

        // (IPv6) The pattern Aere stores for [::1] must be one WebKit can read back at the next launch.
        XCTAssertNoThrow(try WKWebExtension.MatchPattern(string: try XCTUnwrap(ExtensionManager.sitePattern(for: URL(string: "http://[::1]:8080/x")!))))

        // A real extension asking for three sites at once (two tabs on 127.0.0.1, one on localhost, one on [::1]).
        let multi = try await installAndAllow(try folder(paintersFiles(name: "Multi Painter", allTabs: true)), named: "Multi Painter",
                                              in: browser)
        let secondary = fixtureURL("/page-b", secondary: true)
        let ipv6 = try XCTUnwrap(URL(string: secondary.absoluteString.replacingOccurrences(of: "localhost", with: "[::1]")))
        _ = try await openTabAndWait(fixtureURL("/page-a"))
        _ = try await openTabAndWait(fixtureURL("/page-a?again"))
        _ = try await openTabAndWait(secondary)
        _ = try await openTabAndWait(ipv6)
        let tabCount = browser.extensionTabs.count
        XCTAssertTrue(driver.pressElement(identifier: "aere.extensionAction.\(multi.id.uuidString)", in: window))
        // WebKit asks for every tab's site at once, then tab by tab; each site is asked about once (#350).
        var cards: [String] = []
        while cards.count < 6 {
            let shown = await waitUntil(timeout: cards.isEmpty ? 10 : 2) { self.siteCard(in: window) != nil }
            guard shown, let card = siteCard(in: window) else { break }
            XCTAssertLessThanOrEqual(driver.findViews(identifier: "aere.extensionSiteAccessCard", in: window).count, 1)
            cards.append(card.summaryText)
            if cards.count == 1 { saveSnapshot(window: window, "m15bqa-site-access-queued") }
            try await Task.sleep(for: .seconds(ExtensionSiteAccessCard.answerDelay + 0.1))
            let pressed = driver.pressElement(identifier: "aere.extensionSiteAccessAlways", in: window)
            XCTAssertTrue(pressed, "\(cards) still shown: \(card.window != nil), now \(String(describing: siteCard(in: window)?.summaryText)), queued \(browser.queuedSiteAccess.count), log \(browser.siteAccessLog)")
            _ = await waitUntil(timeout: 3) { self.siteCard(in: window) !== card }
        }
        for host in ["127.0.0.1", "::1", "localhost"] {
            XCTAssertEqual(cards.filter { $0.contains(host) }.count, 1, "\(host) asked about once: \(cards)")
        }
        let results = try await popupResult(in: window)
        XCTAssertEqual(results?.count, tabCount, "Every tab got its answer: \(String(describing: results))")
        XCTAssertFalse(results?.contains("error") ?? true, "\(String(describing: results))")
        XCTAssertTrue(results?.contains { $0.hasPrefix("[::1]") } == true)
        browser.dismissOverlay()
        XCTAssertEqual(Set(try extensionRecord(named: "Multi Painter").grantedMatchPatterns),
                       ["http://[::1]/*", "http://127.0.0.1/*", "http://localhost/*"])

        // Answers stay with their extension: a second extension on the [::1] tab is asked, not let in.
        let solo = try await installAndAllow(try folder(paintersFiles(name: "Solo Painter", allTabs: false)), named: "Solo Painter",
                                             in: browser)
        let ipv6Tab = try XCTUnwrap(browser.extensionTabs.first { $0.state.url?.host() == "::1" })
        browser.selectTab(id: ipv6Tab.id)
        let soloPrompts = manager.siteAccessPromptCount
        XCTAssertTrue(driver.pressElement(identifier: "aere.extensionAction.\(solo.id.uuidString)", in: window))
        let soloAsked = await waitUntil(timeout: 10) { self.siteCard(in: window) != nil }
        XCTAssertTrue(soloAsked, "Multi Painter's Always doesn't let Solo Painter in")
        XCTAssertEqual(manager.siteAccessPromptCount, soloPrompts + 1)
        // Waved away (click outside): refused, and asking again right away gets no card (no nagging loop).
        browser.dismissOverlay()
        XCTAssertTrue(try extensionRecord(named: "Solo Painter").grantedMatchPatterns.isEmpty)
        let suppressed = manager.suppressedSiteAccessPrompts
        XCTAssertTrue(driver.pressElement(identifier: "aere.extensionAction.\(solo.id.uuidString)", in: window))
        let again = try await popupResult(in: window)
        XCTAssertEqual(again, ["error"])
        XCTAssertEqual(manager.siteAccessPromptCount, soloPrompts + 1, "No second card")
        XCTAssertEqual(manager.suppressedSiteAccessPrompts, suppressed + 1)
        browser.dismissOverlay()

        // Allow Once on the localhost tab lasts a minute and isn't saved; asking again inside it gets no card
        // (WebKit keeps the grant until it expires). Don't Allow on a 127.0.0.1 tab is saved; asking again gets no
        // card either (#350).
        for (host, answer) in [("localhost", "aere.extensionSiteAccessOnce"), ("127.0.0.1", "aere.extensionSiteAccessDeny")] {
            let tab = try XCTUnwrap(browser.extensionTabs.first { $0.state.url?.host() == host })
            browser.selectTab(id: tab.id)
            let prompts = manager.siteAccessPromptCount
            XCTAssertTrue(driver.pressElement(identifier: "aere.extensionAction.\(solo.id.uuidString)", in: window))
            let asked = await waitUntil(timeout: 10) { self.siteCard(in: window) != nil }
            XCTAssertTrue(asked, host)
            try await Task.sleep(for: .seconds(ExtensionSiteAccessCard.answerDelay + 0.1))
            XCTAssertTrue(driver.pressElement(identifier: answer, in: window))
            let first = try await popupResult(in: window)
            browser.dismissOverlay()
            XCTAssertTrue(driver.pressElement(identifier: "aere.extensionAction.\(solo.id.uuidString)", in: window))
            let second = try await popupResult(in: window)
            browser.dismissOverlay()
            XCTAssertEqual(manager.siteAccessPromptCount, prompts + 1, "\(host): asked once")
            XCTAssertEqual(first, second, host)
            XCTAssertEqual(first?.first == "error", host == "127.0.0.1", "\(host): \(String(describing: first))")
        }
        XCTAssertNotNil(manager.lastAllowOnceExpiry)
        XCTAssertEqual(manager.lastAllowOnceExpiry?.timeIntervalSinceNow ?? 0, 60, accuracy: 30, "Allow Once lasts a minute")
        let soloRecord = try extensionRecord(named: "Solo Painter")
        XCTAssertTrue(soloRecord.grantedMatchPatterns.isEmpty, "\(soloRecord.grantedMatchPatterns)")
        XCTAssertEqual(soloRecord.deniedMatchPatterns, ["http://127.0.0.1/*"])

        // Private windows: Solo Painter allowed there; its answers aren't written to the profile's record.
        workspace.extensions.setAllowsPrivate(solo.id, true)
        let incognito = app.openIncognitoWindow()
        let privateWindow = try mainWindow(of: incognito)
        let privateTab = incognito.openTab(url: fixtureURL("/page-b", secondary: true))
        let privateLoaded = await waitForLoad(of: privateTab, title: "Page B")
        XCTAssertTrue(privateLoaded)
        let privateReady = await waitUntil(timeout: 10) {
            manager.isLoadedPrivately(solo.id) && self.m15b_toolbarButton(solo.id, in: privateWindow) != nil
        }
        XCTAssertTrue(privateReady, "Solo Painter runs in the private window")
        incognito.refreshExtensionsToolbar()
        XCTAssertTrue(driver.pressElement(identifier: "aere.extensionAction.\(solo.id.uuidString)", in: privateWindow))
        let privateAsked = await waitUntil(timeout: 10) { self.siteCard(in: privateWindow) != nil }
        XCTAssertTrue(privateAsked)
        let privateCard = try XCTUnwrap(siteCard(in: privateWindow))
        let summary = privateCard.subviews.compactMap { ($0 as? NSTextField)?.stringValue }.joined(separator: " ")
        XCTAssertTrue(summary.contains("private windows close"), summary)
        saveSnapshot(window: privateWindow, "m15bqa-site-access-private")
        try await Task.sleep(for: .seconds(ExtensionSiteAccessCard.answerDelay + 0.1))
        XCTAssertTrue(driver.pressElement(identifier: "aere.extensionSiteAccessAlways", in: privateWindow))
        let privateResult = try await popupResult(in: privateWindow)
        XCTAssertEqual(privateResult?.first?.hasPrefix("localhost"), true, "\(String(describing: privateResult))")
        let afterPrivate = try extensionRecord(named: "Solo Painter")
        XCTAssertTrue(afterPrivate.grantedMatchPatterns.isEmpty && afterPrivate.deniedMatchPatterns == ["http://127.0.0.1/*"],
                      "Nothing about the private site is saved: \(afterPrivate.grantedMatchPatterns) \(afterPrivate.deniedMatchPatterns)")
        incognito.dismissOverlay()
        incognito.window?.close()
    }

    // MARK: - From AdversarialLimitsE2ETests

    // M7 Tier 5: size limits. 1 MB Boosts, 10 000 Air Traffic Control rules, catastrophic-backtracking regexes, and
    // extension archives built to hurt: `../` and absolute entry names, symbolic links, zip bombs and entries that
    // lie about their size. Times are measured and printed as `M7-METRIC` lines.

    private var lim_scratch: URL!

    // MARK: Extension archives

    private func manifestEntries(name: String) -> [ZipFixtureWriter.Entry] {
        testExtensionFiles(name: name, key: "limits").map { ZipFixtureWriter.Entry(name: $0.key, data: Data($0.value.utf8)) }
    }

    private func archive(_ name: String, extra: [ZipFixtureWriter.Entry]) throws -> URL {
        var writer = ZipFixtureWriter()
        manifestEntries(name: name).forEach { writer.add($0) }
        extra.forEach { writer.add($0) }
        let url = lim_scratch.appendingPathComponent("\(name).zip")
        try writer.write(to: url)
        return url
    }

    private func extract(_ archive: URL) -> (SafeZip.Failure?, URL) {
        let destination = lim_scratch.appendingPathComponent("out-\(UUID().uuidString)", isDirectory: true)
        do {
            try SafeZip.extract(archive, to: destination)
            return (nil, destination)
        } catch {
            return (error as? SafeZip.Failure, destination)
        }
    }

    private func lim_HostileZipEntriesAreRefused() throws {
        let cases: [(String, ZipFixtureWriter.Entry)] = [
            ("dotdot", .init(name: "../escaped.js", data: Data("x".utf8))),
            ("nested-dotdot", .init(name: "a/../../escaped.js", data: Data("x".utf8))),
            ("absolute", .init(name: "/tmp/aere-absolute-escape.js", data: Data("x".utf8))),
            ("backslash", .init(name: "..\\escaped.js", data: Data("x".utf8))),
            ("nul", .init(name: "ok.js\u{0}../../x", data: Data("x".utf8))),
            ("symlink", .init(name: "link.js", data: Data("/etc/hosts".utf8), unixMode: 0o120777)),
        ]
        for (label, entry) in cases {
            let (failure, destination) = extract(try archive("Hostile \(label)", extra: [entry]))
            switch (label, failure) {
            case ("symlink", .symbolicLink?): break
            case (_, .unsafeName?) where label != "symlink": break
            default: XCTFail("\(label): expected a refusal, got \(String(describing: failure))")
            }
            XCTAssertFalse(FileManager.default.fileExists(atPath: lim_scratch.appendingPathComponent("escaped.js").path), label)
            XCTAssertFalse(FileManager.default.fileExists(atPath: "/tmp/aere-absolute-escape.js"), label)
            // Refused before anything was written.
            XCTAssertFalse(FileManager.default.fileExists(atPath: destination.appendingPathComponent("manifest.json").path), label)
        }
        // Duplicate names (case-insensitively, as APFS sees them).
        let duplicate = try archive("Dup", extra: [.init(name: "MANIFEST.json", data: Data("{}".utf8))])
        if case .damaged? = extract(duplicate).0 {} else { XCTFail("Duplicate entry names are refused") }
    }

    private func lim_ZipBombsAndLyingSizesAreRefused() throws {
        // Declares 200 MB: refused from the central directory, before inflating anything.
        let declared = try archive("Declared Bomb", extra: [
            .init(name: "big.bin", data: Data(repeating: 0, count: 1024), deflate: true, declaredSize: 200 * 1024 * 1024),
        ])
        var start = Date()
        if case .tooLarge? = extract(declared).0 {} else { XCTFail("A 200 MB entry is too large") }
        XCTAssertLessThan(Date().timeIntervalSince(start), 0.5)

        // Declares 1 KB but inflates to 16 MB: inflation stops at the declared size.
        let lying = try archive("Lying Bomb", extra: [
            .init(name: "lie.bin", data: Data(repeating: 0, count: 16 * 1024 * 1024), deflate: true, declaredSize: 1024),
        ])
        let lyingSize = try FileManager.default.attributesOfItem(atPath: lying.path)[.size] as? Int ?? 0
        start = Date()
        let (failure, destination) = extract(lying)
        if case .tooLarge? = failure {} else { XCTFail("Got \(String(describing: failure))") }
        print("M7-METRIC zipLyingBomb archive=\(lyingSize)B refusedIn=\(String(format: "%.3f", Date().timeIntervalSince(start)))s")
        let leftover = FileManager.default.fileExists(atPath: destination.appendingPathComponent("lie.bin").path)
        XCTAssertFalse(leftover, "The partial file isn't left behind")

        // Too many entries.
        var many = ZipFixtureWriter()
        manifestEntries(name: "Many").forEach { many.add($0) }
        for i in 0...SafeZip.maxEntries { many.add("f\(i).txt", "") }
        let manyURL = lim_scratch.appendingPathComponent("many.zip")
        try many.write(to: manyURL)
        if case .tooLarge? = extract(manyURL).0 {} else { XCTFail("More than \(SafeZip.maxEntries) entries is too many") }

        // A normal archive (stored and deflated entries) still extracts, byte for byte.
        var good = ZipFixtureWriter()
        manifestEntries(name: "Good").forEach { good.add($0) }
        let payload = Data((0..<300_000).map { UInt8($0 % 251) })
        good.add(.init(name: "assets/data.bin", data: payload, deflate: true))
        let goodURL = lim_scratch.appendingPathComponent("good.zip")
        try good.write(to: goodURL)
        let (goodFailure, goodOut) = extract(goodURL)
        XCTAssertNil(goodFailure)
        XCTAssertEqual(try Data(contentsOf: goodOut.appendingPathComponent("assets/data.bin")), payload)
    }

    private func lim_HostileArchivesShowAnErrorAndInstallNothing() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        let manager = try extensionManager
        let hostile = try archive("Traversal", extra: [.init(name: "../../escaped.js", data: Data("x".utf8))])
        try installExtension(hostile, in: browser)
        try await waitForExtensionsIdle()
        let message = manager.lastError ?? ""
        XCTAssertTrue(message.contains("outside"), message)
        XCTAssertNotNil(bannerMessage("aere.extensionErrorBanner", in: window))
        XCTAssertNil(driver.findView(identifier: "aere.extensionPermissionCard", in: window), "No install was offered")
        XCTAssertTrue(try XCTUnwrap(AereAppController.shared.workspace).extensions.records.isEmpty)
        await saveComposedSnapshot(window: window, "m7-extension-zip-refused")

        // A folder that links outside itself is refused too.
        let folder = try writeTestExtension(in: lim_scratch, name: "Linky", key: "linky")
        try FileManager.default.createSymbolicLink(atPath: folder.appendingPathComponent("hosts.txt").path,
                                                   withDestinationPath: "/etc/hosts")
        try installExtension(folder, in: browser)
        try await waitForExtensionsIdle()
        XCTAssertTrue((manager.lastError ?? "").contains("symbolic link"), manager.lastError ?? "nil")
        XCTAssertTrue(try XCTUnwrap(AereAppController.shared.workspace).extensions.records.isEmpty)
    }

}
