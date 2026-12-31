@testable import Aere_Browser
import AppKit
import Foundation
import os
import WebKit
import XCTest

extension ExtensionsE2ETests {
    // MARK: Helpers

    private func su_writeArchive(in scratch: URL, named fileName: String, files: [String: String],
                                 extraEntries: [ZipFixtureWriter.Entry] = []) throws -> URL {
        var writer = ZipFixtureWriter()
        for (name, content) in files.sorted(by: { $0.key < $1.key }) {
            writer.add(name, content)
        }
        for entry in extraEntries {
            writer.add(entry)
        }
        let url = scratch.appendingPathComponent(fileName, isDirectory: false)
        try writer.write(to: url)
        return url
    }

    private func su_zipData(in scratch: URL, files: [String: String]) throws -> Data {
        let archive = try su_writeArchive(in: scratch, named: "pkg-\(UUID().uuidString.prefix(6)).zip", files: files)
        return try Data(contentsOf: archive)
    }

    private func su_extensionFiles(name: String, version: String, markerKey: String, markerValue: String,
                                   extraManifestFields: [String] = [],
                                   includeStoragePermission: Bool = false) -> [String: String] {
        var permissions = ["\"tabs\""]
        if includeStoragePermission { permissions.append("\"storage\"") }
        let extra = extraManifestFields.isEmpty ? "" : ",\n  " + extraManifestFields.joined(separator: ",\n  ")
        let manifest = """
        {
          "manifest_version": 3,
          "name": "\(name)",
          "version": "\(version)",
          "permissions": [\(permissions.joined(separator: ", "))],
          "action": { "default_popup": "popup.html", "default_title": "\(name)" },
          "content_scripts": [{
            "matches": ["http://127.0.0.1/*", "http://localhost/*"],
            "js": ["content.js"],
            "run_at": "document_end"
          }]\(extra)
        }
        """
        let content = """
        document.documentElement.dataset.\(markerKey) = '\(markerValue)';
        """
        let popup = """
        <!doctype html><html><head><meta charset="utf-8"></head>
        <body style="font: 14px sans-serif; margin: 12px">
        <div id="version">\(version)</div>
        <div id="tab-title">pending</div>
        <script src="popup.js"></script></body></html>
        """
        let popupJS = Self.testExtensionPopupJS
        return [
            "manifest.json": manifest,
            "content.js": content,
            "popup.html": popup,
            "popup.js": popupJS,
        ]
    }

    private func su_evalPopup(_ js: String, in card: ExtensionPopupCard) async throws -> Any? {
        let ready = await waitUntil(timeout: 5) {
            guard let web = card.popupWebView else { return false }
            return !web.isLoading && web.url?.scheme?.lowercased() == "webkit-extension"
        }
        XCTAssertTrue(ready, "Popup web view ready")
        let popupWebView = try XCTUnwrap(card.popupWebView)
        return try await popupWebView.callAsyncJavaScript(js, arguments: [:], in: nil, contentWorld: .page)
    }

    private func su_marker(_ key: String, in tab: BrowserTabHandle) async throws -> String? {
        try await driver.evaluateJavaScript("document.documentElement.dataset.\(key) || 'absent'",
                                            in: webView(of: tab)) as? String
    }

    // MARK: Tests

    /// Local `.xpi` install preserves Gecko/side-panel metadata and SafeZip refuses hostile `.xpi` entries.
    func testXPIInstallAndSafeZipHardening() async throws {
        let scratch = try makeScratchDirectory("xpi-local")
        defer { try? FileManager.default.removeItem(at: scratch) }

        _ = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try self.browser
        let window = try mainWindow(of: browser)
        let manager = try extensionManager

        let files = su_extensionFiles(
            name: "Local XPI",
            version: "1.0",
            markerKey: "xpiLocal",
            markerValue: "yes",
            extraManifestFields: [
                "\"browser_specific_settings\": { \"gecko\": { \"id\": \"local-xpi@example.org\", \"update_url\": \"https://example.com/updates.json\" } }",
                "\"side_panel\": { \"default_path\": \"panel.html\" }",
            ]
        )
        var xpiFiles = files
        xpiFiles["panel.html"] = "<!doctype html><html><body>Panel</body></html>"
        let goodXPI = try su_writeArchive(in: scratch, named: "good.xpi", files: xpiFiles)

        let record = try await installAndAllow(goodXPI, named: "Local XPI", in: browser)
        XCTAssertTrue(manager.isLoaded(record.id))
        XCTAssertEqual(record.crxID, "local-xpi@example.org")
        XCTAssertEqual(record.sourceStore, "local")
        XCTAssertEqual(record.updateURL, "https://example.com/updates.json")
        XCTAssertEqual(record.sidePanelPath, "panel.html")

        let targetTab = try await openTabAndWait(fixtureURL("/extension-target"))
        let injected = await waitUntilAsync(timeout: 5) { (try? await self.su_marker("xpiLocal", in: targetTab)) == "yes" }
        XCTAssertTrue(injected, "Local .xpi content script runs")

        // Hostile .xpi: path traversal and symlink must be refused by SafeZip without installing anything.
        let countBefore = AereAppController.shared.workspace?.extensions.records.count ?? 0
        let traversalXPI = try su_writeArchive(
            in: scratch,
            named: "traversal.xpi",
            files: su_extensionFiles(name: "Evil Traversal", version: "1.0", markerKey: "evilT", markerValue: "yes"),
            extraEntries: [.init(name: "../../escaped-xpi.js", data: Data("evil".utf8))]
        )
        try installExtension(traversalXPI, in: browser)
        try await waitForExtensionsIdle()
        XCTAssertTrue((manager.lastError ?? "").contains("outside"), manager.lastError ?? "nil")
        XCTAssertNotNil(bannerMessage("aere.extensionErrorBanner", in: window))
        XCTAssertNil(driver.findView(identifier: "aere.extensionPermissionCard", in: window))
        XCTAssertFalse(FileManager.default.fileExists(atPath: manager.root.appendingPathComponent("escaped-xpi.js").path))
        XCTAssertEqual(AereAppController.shared.workspace?.extensions.records.count, countBefore)

        let symlinkXPI = try su_writeArchive(
            in: scratch,
            named: "symlink.xpi",
            files: su_extensionFiles(name: "Evil Symlink", version: "1.0", markerKey: "evilS", markerValue: "yes"),
            extraEntries: [.init(name: "link.js", data: Data("/etc/hosts".utf8), unixMode: 0o120777)]
        )
        try installExtension(symlinkXPI, in: browser)
        try await waitForExtensionsIdle()
        XCTAssertTrue((manager.lastError ?? "").contains("symbolic link"), manager.lastError ?? "nil")
        XCTAssertNil(driver.findView(identifier: "aere.extensionPermissionCard", in: window))
        XCTAssertEqual(AereAppController.shared.workspace?.extensions.records.count, countBefore)
        browser.dismissOverlay()
    }

    /// AMO and CWS store installs persist `crxID`, `sourceStore`, `updateURL`, and `sidePanelPath` across relaunch.
    func testAMOAndCWSMetadataPersistAcrossRelaunch() async throws {
        // Address parsing sanity for FirefoxAMOStore.
        XCTAssertEqual(FirefoxAMOStore.addonSlug(from: "https://addons.mozilla.org/en-US/firefox/addon/ublock-origin/"), "ublock-origin")
        XCTAssertEqual(FirefoxAMOStore.addonSlug(from: "addons.mozilla.org/firefox/addon/darkreader"), "darkreader")
        XCTAssertNil(FirefoxAMOStore.addonSlug(from: "https://example.com/en-US/firefox/addon/ublock-origin/"))
        XCTAssertNil(FirefoxAMOStore.addonSlug(from: "https://addons.mozilla.org/en-US/firefox/addon/../evil/"))

        let scratch = try makeScratchDirectory("store-persist")
        defer { try? FileManager.default.removeItem(at: scratch) }

        let storageID = UUID()
        _ = relaunchSession(storageID: storageID, arguments: ["-AppleInterfaceStyle", "Light"])
        var browser = try self.browser
        var window = try mainWindow(of: browser)
        var manager = try extensionManager
        let profileID = browser.currentSpace.profileID

        let amoSlug = "aere-amo-addon"
        var amoFiles = su_extensionFiles(
            name: "AMO Persisted",
            version: "1.0",
            markerKey: "amoPersist",
            markerValue: "yes",
            extraManifestFields: [
                "\"browser_specific_settings\": { \"gecko\": { \"id\": \"amo-persisted@example.org\", \"update_url\": \"https://amo.example/update.json\" } }",
                "\"sidebar_action\": { \"default_panel\": \"amo-panel.html\" }",
            ]
        )
        amoFiles["amo-panel.html"] = "<!doctype html><html><body>AMO Panel</body></html>"
        let amoXPI = try su_zipData(in: scratch, files: amoFiles)
        let amoXPIURL = fixtureURL("/amo/files/\(amoSlug).xpi").absoluteString
        let amoJSON = """
        {
          "slug": "\(amoSlug)",
          "current_version": {
            "version": "1.0",
            "file": { "url": "\(amoXPIURL)" }
          }
        }
        """
        fixtureServer.registerRoute("/amo/api/v5/addons/addon/\(amoSlug)/") { _ in
            .init(contentType: "application/json", body: Data(amoJSON.utf8))
        }
        fixtureServer.registerRoute("/amo/files/\(amoSlug).xpi") { _ in
            .init(contentType: "application/x-xpinstall", body: amoXPI)
        }

        let devKey = CRXFixtureWriter.Key.newECDSA()
        let cwsID = devKey.extensionID
        var cwsFiles = su_extensionFiles(
            name: "CWS Persisted",
            version: "1.0",
            markerKey: "cwsPersist",
            markerValue: "yes",
            extraManifestFields: [
                "\"update_url\": \"https://clients2.google.com/service/update2/crx\"",
                "\"side_panel\": { \"default_path\": \"cws-panel.html\" }",
            ]
        )
        cwsFiles["cws-panel.html"] = "<!doctype html><html><body>CWS Panel</body></html>"
        let cwsCRX = CRXFixtureWriter.make(zip: try su_zipData(in: scratch, files: cwsFiles), signers: [devKey])
        fixtureServer.registerRoute("/cws/persist-crx") { _ in
            .init(contentType: "application/x-chrome-extension", body: cwsCRX)
        }

        manager.amoMetadataTemplate = fixtureURL("/amo/api/v5/addons/addon").absoluteString + "/%s/"
        manager.storeDownloadTemplate = fixtureURL("/cws/persist-crx").absoluteString + "?id=%s"

        // Install AMO extension via the Extensions manager card URL box.
        try runCommand("extensions", in: browser)
        let field = try textField("aere.extensionStoreURLInput", in: window)
        field.stringValue = ""
        driver.typeText("https://addons.mozilla.org/en-US/firefox/addon/\(amoSlug)/", into: field)
        XCTAssertTrue(driver.pressElement(identifier: "aere.extensionStoreInstallButton", in: window))
        await answerExtensionPermission(allow: true, in: window)
        try await waitForExtensionsIdle()
        browser.dismissOverlay()

        // Install CWS extension via installFromStore.
        manager.installFromStore("https://chromewebstore.google.com/detail/cws-persisted/\(cwsID)",
                                 profileID: profileID, presenter: browser)
        await answerExtensionPermission(allow: true, in: window)
        try await waitForExtensionsIdle()

        let amoBefore = try extensionRecord(named: "AMO Persisted")
        XCTAssertEqual(amoBefore.crxID, amoSlug)
        XCTAssertEqual(amoBefore.sourceStore, "amo")
        XCTAssertEqual(amoBefore.updateURL, "https://amo.example/update.json")
        XCTAssertEqual(amoBefore.sidePanelPath, "amo-panel.html")

        let cwsBefore = try extensionRecord(named: "CWS Persisted")
        XCTAssertEqual(cwsBefore.crxID, cwsID)
        XCTAssertEqual(cwsBefore.sourceStore, "cws")
        XCTAssertEqual(cwsBefore.updateURL, "https://clients2.google.com/service/update2/crx")
        XCTAssertEqual(cwsBefore.sidePanelPath, "cws-panel.html")

        // Ensure SQLite flush completes before relaunch.
        let store = try XCTUnwrap(AereAppController.shared.store)
        let flushed = await waitUntilAsync {
            let stored = await store.storedExtensions()
            return stored.count == 2
        }
        XCTAssertTrue(flushed)

        _ = relaunchSession(storageID: storageID, arguments: ["-AppleInterfaceStyle", "Light"])
        browser = try self.browser
        window = try mainWindow(of: browser)
        manager = try extensionManager
        try await waitForExtensionsIdle()

        let amoAfter = try extensionRecord(named: "AMO Persisted")
        XCTAssertEqual(amoAfter.id, amoBefore.id)
        XCTAssertEqual(amoAfter.crxID, amoSlug)
        XCTAssertEqual(amoAfter.sourceStore, "amo")
        XCTAssertEqual(amoAfter.updateURL, "https://amo.example/update.json")
        XCTAssertEqual(amoAfter.sidePanelPath, "amo-panel.html")
        XCTAssertTrue(manager.isLoaded(amoAfter.id))

        let cwsAfter = try extensionRecord(named: "CWS Persisted")
        XCTAssertEqual(cwsAfter.id, cwsBefore.id)
        XCTAssertEqual(cwsAfter.crxID, cwsID)
        XCTAssertEqual(cwsAfter.sourceStore, "cws")
        XCTAssertEqual(cwsAfter.updateURL, "https://clients2.google.com/service/update2/crx")
        XCTAssertEqual(cwsAfter.sidePanelPath, "cws-panel.html")
        XCTAssertTrue(manager.isLoaded(cwsAfter.id))
    }

    /// One-click `aere-extension-store` user script rewrites store buttons, installs on click, marks installed
    /// on subsequent visits, and does not activate on non-store hosts or incognito windows.
    func testOneClickStoreScriptCWSAMOGuardsAndIncognitoIsolation() async throws {
        let scratch = try makeScratchDirectory("store-script")
        defer { try? FileManager.default.removeItem(at: scratch) }

        _ = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try self.browser
        let window = try mainWindow(of: browser)
        let manager = try extensionManager

        let devKey = CRXFixtureWriter.Key.newECDSA()
        let cwsID = devKey.extensionID
        let cwsCRX = CRXFixtureWriter.make(
            zip: try su_zipData(in: scratch, files: su_extensionFiles(name: "OneClick CWS", version: "1.0",
                                                                     markerKey: "oneClickCws", markerValue: "yes")),
            signers: [devKey]
        )

        let amoSlug = "one-click-amo"
        let amoXPI = try su_zipData(
            in: scratch,
            files: su_extensionFiles(name: "OneClick AMO", version: "1.0", markerKey: "oneClickAmo", markerValue: "yes")
        )
        let amoXPIURL = fixtureURL("/oneclick/amo/\(amoSlug).xpi").absoluteString
        fixtureServer.registerRoute("/oneclick/cws/download") { _ in
            .init(contentType: "application/x-chrome-extension", body: cwsCRX)
        }
        fixtureServer.registerRoute("/oneclick/amo/api/\(amoSlug)/") { _ in
            let json = """
            { "slug": "\(amoSlug)", "current_version": { "version": "1.0", "file": { "url": "\(amoXPIURL)" } } }
            """
            return .init(contentType: "application/json", body: Data(json.utf8))
        }
        fixtureServer.registerRoute("/oneclick/amo/\(amoSlug).xpi") { _ in
            .init(contentType: "application/x-xpinstall", body: amoXPI)
        }

        // Store detail HTML pages served on 127.0.0.1 (primary origin).
        let cwsPath = "/detail/one-click-cws/\(cwsID)"
        fixtureServer.registerRoute(cwsPath) { _ in
            .html("""
            <!doctype html><html><head><meta charset="utf-8"><title>CWS Store Detail</title></head>
            <body><button id="cws-install-btn">Add to Chrome</button></body></html>
            """)
        }
        let amoPath = "/en-US/firefox/addon/\(amoSlug)/"
        fixtureServer.registerRoute(amoPath) { _ in
            .html("""
            <!doctype html><html><head><meta charset="utf-8"><title>AMO Store Detail</title></head>
            <body><button class="AMInstallButton-button" id="amo-install-btn">Add to Firefox</button></body></html>
            """)
        }

        // Configure fixture store host ONLY on 127.0.0.1 (not localhost).
        manager.storeDownloadTemplate = fixtureURL("/oneclick/cws/download").absoluteString + "?id=%s"
        manager.amoMetadataTemplate = fixtureURL("/oneclick/amo/api").absoluteString + "/%s/"
        manager.storeFixtureHosts = ["127.0.0.1": .auto]

        // 1. CWS store page: button rewritten to "Add to Aere", real DOM click installs, revisit shows "Installed in Aere".
        let cwsTab = try await openTabAndWait(fixtureURL(cwsPath))
        let cwsWeb = try webView(of: cwsTab)
        let cwsPatched = await waitUntilAsync(timeout: 5) {
            (try? await self.driver.evaluateJavaScript("document.getElementById('cws-install-btn').textContent", in: cwsWeb) as? String)
                == "Add to Aere"
        }
        XCTAssertTrue(cwsPatched, "CWS store script rewrites Add to Chrome -> Add to Aere")
        // (#940) A page script's own click is untrusted and installs nothing; a page that rewrites the button's key
        // attribute gets the id of the ADDRESS installed, never the one it wrote.
        let downloadsBeforeScripted = manager.storeDownloadURLs.count
        _ = try await driver.evaluateJavaScript("document.getElementById('cws-install-btn').click(); 0", in: cwsWeb)
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertEqual(manager.storeDownloadURLs.count, downloadsBeforeScripted, "A scripted click never installs")
        _ = try await driver.evaluateJavaScript(
            "document.getElementById('cws-install-btn').dataset.aereStoreKey = 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa'; 0", in: cwsWeb)
        let clickedCWS = try await clickElement("#cws-install-btn", in: cwsWeb)
        XCTAssertTrue(clickedCWS, "Real click on the CWS button")
        await answerExtensionPermission(allow: true, in: window)
        try await waitForExtensionsIdle()
        let cwsRecord = try extensionRecord(named: "OneClick CWS")
        XCTAssertEqual(cwsRecord.crxID, cwsID)
        XCTAssertEqual(cwsRecord.sourceStore, "cws")

        let cwsRevisitTab = try await openTabAndWait(fixtureURL(cwsPath))
        let cwsRevisitWeb = try webView(of: cwsRevisitTab)
        let cwsMarkedInstalled = await waitUntilAsync(timeout: 5) {
            let text = try? await self.driver.evaluateJavaScript("document.getElementById('cws-install-btn').textContent",
                                                               in: cwsRevisitWeb) as? String
            let disabled = try? await self.driver.evaluateJavaScript("document.getElementById('cws-install-btn').disabled",
                                                                   in: cwsRevisitWeb) as? Bool
            return text == "Installed in Aere" && disabled == true
        }
        XCTAssertTrue(cwsMarkedInstalled, "Subsequent visit shows Installed in Aere")

        // 2. AMO store page: button rewritten to "Add to Aere", real DOM click installs, revisit shows "Installed in Aere".
        let amoTab = try await openTabAndWait(fixtureURL(amoPath))
        let amoWeb = try webView(of: amoTab)
        let amoPatched = await waitUntilAsync(timeout: 5) {
            (try? await self.driver.evaluateJavaScript("document.getElementById('amo-install-btn').textContent", in: amoWeb) as? String)
                == "Add to Aere"
        }
        XCTAssertTrue(amoPatched, "AMO store script rewrites Add to Firefox -> Add to Aere")
        let clickedAMO = try await clickElement("#amo-install-btn", in: amoWeb)
        XCTAssertTrue(clickedAMO, "Real click on the AMO button")
        await answerExtensionPermission(allow: true, in: window)
        try await waitForExtensionsIdle()
        let amoRecord = try extensionRecord(named: "OneClick AMO")
        XCTAssertEqual(amoRecord.crxID, amoSlug)
        XCTAssertEqual(amoRecord.sourceStore, "amo")

        let amoRevisitTab = try await openTabAndWait(fixtureURL(amoPath))
        let amoRevisitWeb = try webView(of: amoRevisitTab)
        let amoMarkedInstalled = await waitUntilAsync(timeout: 5) {
            let text = try? await self.driver.evaluateJavaScript("document.getElementById('amo-install-btn').textContent",
                                                               in: amoRevisitWeb) as? String
            let disabled = try? await self.driver.evaluateJavaScript("document.getElementById('amo-install-btn').disabled",
                                                                   in: amoRevisitWeb) as? Bool
            return text == "Installed in Aere" && disabled == true
        }
        XCTAssertTrue(amoMarkedInstalled, "Subsequent AMO visit shows Installed in Aere")

        // 3. Non-store host (`localhost` is NOT in storeFixtureHosts): script must NOT rewrite or install.
        let otherID = CRXFixtureWriter.Key.newECDSA().extensionID
        let otherPath = "/detail/non-store/\(otherID)"
        fixtureServer.registerRoute(otherPath) { _ in
            .html("""
            <!doctype html><html><head><meta charset="utf-8"><title>Non-Store Detail</title></head>
            <body><button id="cws-install-btn">Add to Chrome</button></body></html>
            """)
        }
        let nonStoreTab = try await openTabAndWait(fixtureURL(otherPath, secondary: true))
        let nonStoreWeb = try webView(of: nonStoreTab)
        try await Task.sleep(for: .milliseconds(300))
        let nonStoreText = try await driver.evaluateJavaScript("document.getElementById('cws-install-btn').textContent",
                                                             in: nonStoreWeb) as? String
        XCTAssertEqual(nonStoreText, "Add to Chrome")
        let downloadsBefore = manager.storeDownloadURLs.count
        _ = try await driver.evaluateJavaScript("document.getElementById('cws-install-btn').click(); 0", in: nonStoreWeb)
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(manager.storeDownloadURLs.count, downloadsBefore)

        // 4. Incognito window visiting the real 127.0.0.1 store host: script must NOT run or install.
        let incognito = AereAppController.shared.openIncognitoWindow()
        defer {
            incognito.dismissOverlay()
            incognito.window?.close()
        }
        let incognitoTab = incognito.openTab(url: fixtureURL(otherPath))
        let incognitoLoaded = await waitForLoad(of: incognitoTab, title: "Non-Store Detail")
        XCTAssertTrue(incognitoLoaded)
        let incognitoWeb = try webView(of: incognitoTab)
        try await Task.sleep(for: .milliseconds(300))
        let incognitoText = try await driver.evaluateJavaScript("document.getElementById('cws-install-btn').textContent",
                                                              in: incognitoWeb) as? String
        XCTAssertEqual(incognitoText, "Add to Chrome")
        _ = try await driver.evaluateJavaScript("document.getElementById('cws-install-btn').click(); 0", in: incognitoWeb)
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(manager.storeDownloadURLs.count, downloadsBefore)
        XCTAssertEqual(AereAppController.shared.workspace?.extensions.records.count, 2)
    }

    /// Omaha XML (CWS) and AMO JSON auto-updates: atomic in-place swap preserves `id`, `directory`,
    /// `chrome.storage.local`, rejects tampered/mis-signed CRX3, and persists upgraded v2.0 across relaunch.
    func testOmahaAndAMOAutoUpdatesPreserveStorageAndRejectTamperedCRX() async throws {
        let scratch = try makeScratchDirectory("auto-updates")
        ExtensionManager.usesPersistentStorageForTesting = true
        var persistentStoreIDs: [UUID] = []
        defer {
            ExtensionManager.usesPersistentStorageForTesting = false
            try? FileManager.default.removeItem(at: scratch)
            if let lib = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask).first {
                let webExtRoot = lib.appendingPathComponent("WebKit/\(AereBuildIdentity.current.bundleIdentifier)/WebExtensions",
                                                            isDirectory: true)
                for id in persistentStoreIDs {
                    try? FileManager.default.removeItem(at: webExtRoot.appendingPathComponent(id.uuidString, isDirectory: true))
                }
            }
        }

        let storageID = UUID()
        _ = relaunchSession(storageID: storageID, arguments: ["-AppleInterfaceStyle", "Light"])
        var browser = try self.browser
        var window = try mainWindow(of: browser)
        var manager = try extensionManager
        let profileID = browser.currentSpace.profileID

        // Verify prodVersion >= 136.0.0.0.
        let majorProd = Int(ChromeWebStore.prodVersion.split(separator: ".").first ?? "0") ?? 0
        XCTAssertGreaterThanOrEqual(majorProd, 136)

        // --- CWS v1.0 & v2.0 signed with developer key; impostor v3.0 signed with wrong key ---
        let devKey = CRXFixtureWriter.Key.newECDSA()
        let cwsID = devKey.extensionID
        let cwsV1CRX = CRXFixtureWriter.make(
            zip: try su_zipData(in: scratch, files: su_extensionFiles(
                name: "Updater CWS",
                version: "1.0",
                markerKey: "cwsVer",
                markerValue: "1.0",
                extraManifestFields: ["\"update_url\": \"https://clients2.google.com/service/update2/crx\""],
                includeStoragePermission: true
            )),
            signers: [devKey]
        )
        let cwsV2CRX = CRXFixtureWriter.make(
            zip: try su_zipData(in: scratch, files: su_extensionFiles(
                name: "Updater CWS",
                version: "2.0",
                markerKey: "cwsVer",
                markerValue: "2.0",
                extraManifestFields: ["\"update_url\": \"https://clients2.google.com/service/update2/crx\""],
                includeStoragePermission: true
            )),
            signers: [devKey]
        )
        let impostorCRX = CRXFixtureWriter.make(
            zip: try su_zipData(in: scratch, files: su_extensionFiles(
                name: "Updater CWS",
                version: "3.0",
                markerKey: "cwsVer",
                markerValue: "3.0",
                includeStoragePermission: true
            )),
            signers: [.newECDSA()]
        )

        fixtureServer.registerRoute("/upd/cws/v1.crx") { _ in .init(contentType: "application/x-chrome-extension", body: cwsV1CRX) }
        fixtureServer.registerRoute("/upd/cws/v2.crx") { _ in .init(contentType: "application/x-chrome-extension", body: cwsV2CRX) }
        fixtureServer.registerRoute("/upd/cws/bad.crx") { _ in .init(contentType: "application/x-chrome-extension", body: impostorCRX) }

        let serveBadOmaha = OSAllocatedUnfairLock(initialState: false)
        let v2Codebase = fixtureURL("/upd/cws/v2.crx").absoluteString
        let badCodebase = fixtureURL("/upd/cws/bad.crx").absoluteString
        fixtureServer.registerRoute("/upd/omaha") { _ in
            let isBad = serveBadOmaha.withLock { $0 }
            let version = isBad ? "3.0" : "2.0"
            let codebase = isBad ? badCodebase : v2Codebase
            let xml = """
            <?xml version="1.0" encoding="UTF-8"?>
            <gupdate xmlns="http://www.google.com/update2/response" protocol="2.0">
              <app appid="\(cwsID)">
                <updatecheck status="ok" codebase="\(codebase)" version="\(version)" />
              </app>
            </gupdate>
            """
            return .init(contentType: "application/xml", body: Data(xml.utf8))
        }

        // --- AMO v1.0 & v2.0 ---
        let amoSlug = "updater-amo-ext"
        let amoV1XPI = try su_zipData(in: scratch, files: su_extensionFiles(
            name: "Updater AMO", version: "1.0", markerKey: "amoVer", markerValue: "1.0"
        ))
        let amoV2XPI = try su_zipData(in: scratch, files: su_extensionFiles(
            name: "Updater AMO", version: "2.0", markerKey: "amoVer", markerValue: "2.0"
        ))
        let amoRemoteVersion = OSAllocatedUnfairLock(initialState: "1.0")
        let amoV1URL = fixtureURL("/upd/amo/v1.xpi").absoluteString
        let amoV2URL = fixtureURL("/upd/amo/v2.xpi").absoluteString
        fixtureServer.registerRoute("/upd/amo/v1.xpi") { _ in .init(contentType: "application/x-xpinstall", body: amoV1XPI) }
        fixtureServer.registerRoute("/upd/amo/v2.xpi") { _ in .init(contentType: "application/x-xpinstall", body: amoV2XPI) }
        fixtureServer.registerRoute("/upd/amo/api/\(amoSlug)/") { _ in
            let ver = amoRemoteVersion.withLock { $0 }
            let url = ver == "2.0" ? amoV2URL : amoV1URL
            let json = """
            { "slug": "\(amoSlug)", "current_version": { "version": "\(ver)", "file": { "url": "\(url)" } } }
            """
            return .init(contentType: "application/json", body: Data(json.utf8))
        }

        manager.storeDownloadTemplate = fixtureURL("/upd/cws/v1.crx").absoluteString + "?id=%s"
        manager.amoMetadataTemplate = fixtureURL("/upd/amo/api").absoluteString + "/%s/"
        manager.omahaUpdateTemplate = fixtureURL("/upd/omaha").absoluteString

        // Install CWS v1.0 and AMO v1.0.
        manager.installFromStore(cwsID, profileID: profileID, presenter: browser)
        await answerExtensionPermission(allow: true, in: window)
        try await waitForExtensionsIdle()
        let cwsV1 = try extensionRecord(named: "Updater CWS")
        let originalID = cwsV1.id
        let originalDir = cwsV1.directory

        manager.installFromStore("https://addons.mozilla.org/en-US/firefox/addon/\(amoSlug)/",
                                 profileID: profileID, presenter: browser)
        await answerExtensionPermission(allow: true, in: window)
        try await waitForExtensionsIdle()
        let amoV1 = try extensionRecord(named: "Updater AMO")
        let amoOriginalID = amoV1.id
        let amoOriginalDir = amoV1.directory

        // Save a value in CWS v1.0's chrome.storage.local before upgrading.
        _ = try await openTabAndWait(fixtureURL("/extension-target"))
        let popupV1 = try await openExtensionPopup(originalID, in: window)
        let saved = try await su_evalPopup("""
        const api = globalThis.browser || globalThis.chrome;
        await api.storage.local.set({ persistedKey: 'keep-me-v1' });
        const got = await api.storage.local.get('persistedKey');
        return api.runtime.id + '|' + api.runtime.getManifest().version + '|' + got.persistedKey;
        """, in: popupV1) as? String
        XCTAssertEqual(saved?.components(separatedBy: "|").last, "keep-me-v1", "v1=\(saved ?? "nil")")
        let runtimeIDBefore = saved?.components(separatedBy: "|").first
        browser.dismissOverlay()

        // Flip AMO server to v2.0 and run update check (CWS Omaha also serves v2.0).
        amoRemoteVersion.withLock { $0 = "2.0" }
        let updateResult = await manager.updater.checkForUpdates(profileID: profileID)
        try await waitForExtensionsIdle()
        XCTAssertEqual(updateResult.checkedCount, 2)
        XCTAssertEqual(updateResult.updatedCount, 2)
        XCTAssertEqual(updateResult.failedCount, 0)

        // Verify Omaha request included response=updatecheck and prodversion >= 136.0.0.0.
        let omahaReq = try XCTUnwrap(fixtureServer.recordedRequests.last { $0.path == "/upd/omaha" })
        XCTAssertTrue(omahaReq.query.contains("response=updatecheck"), omahaReq.query)
        XCTAssertTrue(omahaReq.query.contains("prodversion=\(ChromeWebStore.prodVersion)"), omahaReq.query)

        // Verify CWS upgraded to 2.0 preserving id, directory, and chrome.storage.local.
        let cwsV2 = try extensionRecord(named: "Updater CWS")
        XCTAssertEqual(cwsV2.id, originalID)
        XCTAssertEqual(cwsV2.directory, originalDir)
        XCTAssertEqual(cwsV2.version, "2.0")
        XCTAssertTrue(manager.isLoaded(originalID))

        let amoV2 = try extensionRecord(named: "Updater AMO")
        XCTAssertEqual(amoV2.id, amoOriginalID)
        XCTAssertEqual(amoV2.directory, amoOriginalDir)
        XCTAssertEqual(amoV2.version, "2.0")
        XCTAssertTrue(manager.isLoaded(amoOriginalID))

        let targetTab = try await openTabAndWait(fixtureURL("/extension-target"))
        let cwsMarkerV2 = await waitUntilAsync(timeout: 5) { (try? await self.su_marker("cwsVer", in: targetTab)) == "2.0" }
        XCTAssertTrue(cwsMarkerV2, "Upgraded CWS v2.0 content script runs")
        let amoMarkerV2 = await waitUntilAsync(timeout: 5) { (try? await self.su_marker("amoVer", in: targetTab)) == "2.0" }
        XCTAssertTrue(amoMarkerV2, "Upgraded AMO v2.0 content script runs")

        let popupV2 = try await openExtensionPopup(originalID, in: window)
        let preserved = try await su_evalPopup("""
        const api = globalThis.browser || globalThis.chrome;
        const got = await api.storage.local.get(null);
        return api.runtime.id + '|' + api.runtime.getManifest().version + '|' + JSON.stringify(got);
        """, in: popupV2) as? String
        XCTAssertEqual(preserved, "\(runtimeIDBefore ?? "")|2.0|{\"persistedKey\":\"keep-me-v1\"}",
                       "chrome.storage.local survives atomic in-place upgrade; got=\(preserved ?? "nil")")
        browser.dismissOverlay()

        // Mis-signed / wrong-CRX-ID update must be rejected and leave v2.0 intact.
        serveBadOmaha.withLock { $0 = true }
        let badResult = await manager.updater.checkForUpdates(profileID: profileID)
        try await waitForExtensionsIdle()
        XCTAssertEqual(badResult.updatedCount, 0)
        XCTAssertEqual(badResult.failedCount, 1)
        XCTAssertNotNil(manager.updater.lastError)
        let afterBad = try extensionRecord(named: "Updater CWS")
        XCTAssertEqual(afterBad.version, "2.0")
        XCTAssertTrue(manager.isLoaded(originalID))

        // Verify v2.0 and chrome.storage.local survive relaunch.
        let store = try XCTUnwrap(AereAppController.shared.store)
        let synced = await waitUntilAsync {
            let rows = await store.storedExtensions()
            return rows.first(where: { $0.id == originalID })?.version == "2.0"
                && rows.first(where: { $0.id == amoOriginalID })?.version == "2.0"
        }
        XCTAssertTrue(synced)

        _ = relaunchSession(storageID: storageID, arguments: ["-AppleInterfaceStyle", "Light"])
        browser = try self.browser
        window = try mainWindow(of: browser)
        manager = try extensionManager
        try await waitForExtensionsIdle()

        let cwsRelaunched = try extensionRecord(named: "Updater CWS")
        XCTAssertEqual(cwsRelaunched.id, originalID)
        XCTAssertEqual(cwsRelaunched.directory, originalDir)
        XCTAssertEqual(cwsRelaunched.version, "2.0")
        XCTAssertTrue(manager.isLoaded(originalID))

        let targetAfterRelaunch = try await openTabAndWait(fixtureURL("/extension-target"))
        let cwsMarkerRelaunch = await waitUntilAsync(timeout: 5) {
            (try? await self.su_marker("cwsVer", in: targetAfterRelaunch)) == "2.0"
        }
        XCTAssertTrue(cwsMarkerRelaunch, "Upgraded CWS v2.0 content script still runs after relaunch")

        let popupRelaunch = try await openExtensionPopup(originalID, in: window)
        let afterRelaunchStorage = try await su_evalPopup("""
        const api = globalThis.browser || globalThis.chrome;
        const got = await api.storage.local.get('persistedKey');
        return got.persistedKey;
        """, in: popupRelaunch) as? String
        XCTAssertEqual(afterRelaunchStorage, "keep-me-v1", "chrome.storage.local survives relaunch too")
        browser.dismissOverlay()

        let amoRelaunched = try extensionRecord(named: "Updater AMO")
        XCTAssertEqual(amoRelaunched.id, amoOriginalID)
        XCTAssertEqual(amoRelaunched.directory, amoOriginalDir)
        XCTAssertEqual(amoRelaunched.version, "2.0")
        XCTAssertTrue(manager.isLoaded(amoOriginalID))

        // Clean up persistent extension storage created for this test profile.
        if let profile = AereAppController.shared.workspace?.profile(profileID)?.tabProfile,
           let dataStoreID = profile.dataStoreID {
            persistentStoreIDs.append(dataStoreID)
            if let controller = manager.controller(for: profile) {
                let types = WKWebExtensionController.allExtensionDataTypes
                await withCheckedContinuation { continuation in
                    controller.fetchDataRecords(ofTypes: types) { records in
                        controller.removeData(ofTypes: types, from: records) {
                            continuation.resume()
                        }
                    }
                }
            }
        }
        AereAppController.shared.workspace?.extensions.remove(originalID)
        AereAppController.shared.workspace?.extensions.remove(amoOriginalID)
        try await waitForExtensionsIdle()
    }

    /// `ExtensionsManagerCard` exposes Check for Updates button, update status label, and curated
    /// Recommended Extensions rows that trigger store install and reflect Installed state.
    func testExtensionsManagerCardUpdatesAndRecommendedUI() async throws {
        let scratch = try makeScratchDirectory("cards-ui")
        defer { try? FileManager.default.removeItem(at: scratch) }

        _ = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try self.browser
        let window = try mainWindow(of: browser)
        let manager = try extensionManager

        let firstRecommended = try XCTUnwrap(RecommendedExtension.curated.first)
        fixtureServer.registerRoute("/rec/cws") { _ in
            .html("missing", statusCode: 404, statusText: "Not Found")
        }
        manager.storeDownloadTemplate = fixtureURL("/rec/cws").absoluteString + "?id=%s"

        try runCommand("extensions", in: browser)
        let card = try XCTUnwrap(driver.findView(identifier: "aere.extensionsManager", in: window) as? ExtensionsManagerCard)
        XCTAssertNotNil(driver.findView(identifier: "aere.extensionCheckUpdatesButton", in: window))
        XCTAssertNotNil(driver.findView(identifier: "aere.extensionRecommendedSection", in: window))

        // Ensure card fits inside window without clipping controls off-screen.
        window.contentView?.layoutSubtreeIfNeeded()
        XCTAssertTrue(card.frame.maxY <= window.contentView?.bounds.height ?? 0, "Card fits inside window")
        let recButton = try XCTUnwrap(
            driver.findView(identifier: "aere.extensionRecommendedInstall.\(firstRecommended.id)", in: window) as? ScribbleNSButton
        )
        XCTAssertEqual(recButton.title, "Install")
        XCTAssertTrue(recButton.isEnabled)

        // Press Check for Updates -> status label updates.
        XCTAssertTrue(driver.pressElement(identifier: "aere.extensionCheckUpdatesButton", in: window))
        let checked = await waitUntil(timeout: 5) {
            !manager.updater.isCheckingForUpdates && manager.isIdle && manager.updater.lastUpdateCheckSummary != nil
        }
        XCTAssertTrue(checked)
        XCTAssertEqual(driver.elementLabel(identifier: "aere.extensionUpdateStatus", in: window),
                       "No store-managed extensions to update.")

        // Press a recommended extension's Install button -> triggers store install with its CWS ID.
        XCTAssertTrue(driver.pressElement(identifier: "aere.extensionRecommendedInstall.\(firstRecommended.id)", in: window))
        try await waitForExtensionsIdle()
        XCTAssertTrue(manager.storeDownloadURLs.last?.absoluteString.contains(firstRecommended.id) == true)
        XCTAssertEqual(fixtureServer.requestCount(matchingPath: "/rec/cws"), 1)

        // Install a local extension and tag its crxID with firstRecommended.id to verify Installed state in UI.
        let extFolder = try writeTestExtension(in: scratch, name: firstRecommended.name, key: "recTest")
        let record = try await installAndAllow(extFolder, named: firstRecommended.name, in: browser)
        AereAppController.shared.workspace?.extensions.updateMetadata(record.id, crxID: .some(firstRecommended.id),
                                                                       sourceStore: .some("cws"))

        try runCommand("extensions", in: browser)
        let installedButton = try XCTUnwrap(
            driver.findView(identifier: "aere.extensionRecommendedInstall.\(firstRecommended.id)", in: window) as? ScribbleNSButton
        )
        XCTAssertEqual(installedButton.title, "Installed")
        XCTAssertFalse(installedButton.isEnabled)
        browser.dismissOverlay()
    }

    // MARK: Adversarial QA

    /// Production (`isTesting == false`) must reject loopback HTTP/HTTPS manifest `update_url` values to prevent
    /// localhost SSRF, while allowing loopback `update_url` under tests (`isTesting == true`).
    func testOmahaManifestUpdateURLLocalhostSSRFAndProdGuard() async throws {
        let scratch = try makeScratchDirectory("ssrf-guard")
        defer { try? FileManager.default.removeItem(at: scratch) }

        _ = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try self.browser
        let window = try mainWindow(of: browser)
        let manager = try extensionManager
        let profileID = browser.currentSpace.profileID

        let devKey = CRXFixtureWriter.Key.newECDSA()
        let cwsID = devKey.extensionID
        let ssrfURL = fixtureURL("/ssrf/trap").absoluteString
        let v1CRX = CRXFixtureWriter.make(
            zip: try su_zipData(in: scratch, files: su_extensionFiles(
                name: "SSRF Probe",
                version: "1.0",
                markerKey: "ssrfProbe",
                markerValue: "1.0",
                extraManifestFields: ["\"update_url\": \"\(ssrfURL)\""]
            )),
            signers: [devKey]
        )
        fixtureServer.registerRoute("/ssrf/install.crx") { _ in
            .init(contentType: "application/x-chrome-extension", body: v1CRX)
        }
        fixtureServer.registerRoute("/ssrf/trap") { _ in
            let xml = """
            <?xml version="1.0" encoding="UTF-8"?>
            <gupdate xmlns="http://www.google.com/update2/response" protocol="2.0">
              <app appid="\(cwsID)"><updatecheck status="noupdate" /></app>
            </gupdate>
            """
            return .init(contentType: "application/xml", body: Data(xml.utf8))
        }
        fixtureServer.registerRoute("/ssrf/safe-default") { _ in
            let xml = """
            <?xml version="1.0" encoding="UTF-8"?>
            <gupdate xmlns="http://www.google.com/update2/response" protocol="2.0">
              <app appid="\(cwsID)"><updatecheck status="noupdate" /></app>
            </gupdate>
            """
            return .init(contentType: "application/xml", body: Data(xml.utf8))
        }

        manager.storeDownloadTemplate = fixtureURL("/ssrf/install.crx").absoluteString + "?id=%s"
        manager.installFromStore(cwsID, profileID: profileID, presenter: browser)
        await answerExtensionPermission(allow: true, in: window)
        try await waitForExtensionsIdle()
        let record = try extensionRecord(named: "SSRF Probe")

        // Production updater (`isTesting == false`): loopback update_url must be ignored.
        let prodUpdater = ExtensionUpdater(manager: manager, isTesting: false)
        defer { prodUpdater.shutDown() }

        manager.omahaUpdateTemplate = nil
        XCTAssertNil(prodUpdater.omahaCheckURL(for: record, crxID: cwsID, manager: manager),
                     "Loopback HTTP update_url must be rejected when isTesting == false")
        for loopbackURL in [
            "http://127.0.0.1:8080/omaha",
            "https://127.0.0.1:8443/omaha",
            "http://localhost:9000/omaha",
            "http://[::1]:8080/omaha",
        ] {
            var copy = record
            copy.updateURL = loopbackURL
            XCTAssertNil(prodUpdater.omahaCheckURL(for: copy, crxID: cwsID, manager: manager),
                         "Production must reject loopback \(loopbackURL)")
        }
        var externalRecord = record
        externalRecord.updateURL = "https://updates.example.com/service/update2/crx#frag"
        let externalCheck = try XCTUnwrap(prodUpdater.omahaCheckURL(for: externalRecord, crxID: cwsID, manager: manager))
        XCTAssertEqual(externalCheck.host(), "updates.example.com")
        XCTAssertNil(externalCheck.fragment())
        XCTAssertTrue(externalCheck.query()?.contains("response=updatecheck") == true)

        // End-to-end checkForUpdates with isTesting == false must NOT hit /ssrf/trap.
        _ = await prodUpdater.checkForUpdates(profileID: profileID)
        XCTAssertEqual(fixtureServer.requestCount(matchingPath: "/ssrf/trap"), 0)

        manager.omahaUpdateTemplate = fixtureURL("/ssrf/safe-default").absoluteString
        _ = await prodUpdater.checkForUpdates(profileID: profileID)
        XCTAssertEqual(fixtureServer.requestCount(matchingPath: "/ssrf/trap"), 0)
        XCTAssertEqual(fixtureServer.requestCount(matchingPath: "/ssrf/safe-default"), 1)

        // Test updater (`isTesting == true`): loopback update_url is allowed for fixture server tests.
        let testCheck = try XCTUnwrap(manager.updater.omahaCheckURL(for: record, crxID: cwsID, manager: manager))
        XCTAssertEqual(testCheck.path(), "/ssrf/trap")
        let testResult = await manager.updater.checkForUpdates(profileID: profileID)
        XCTAssertEqual(testResult.checkedCount, 1)
        XCTAssertEqual(testResult.failedCount, 0)
        XCTAssertEqual(fixtureServer.requestCount(matchingPath: "/ssrf/trap"), 1)
    }

    /// Rejects downgrade / same-version version-lie packages in `applyInPlaceUpgrade`, enforces target path
    /// containment inside `root`, and clears removed `sidePanelPath` / `updateURL` metadata on upgrade.
    func testUpdaterRejectsDowngradeVersionLieAndClearsStaleMetadata() async throws {
        let scratch = try makeScratchDirectory("downgrade-metadata")
        defer { try? FileManager.default.removeItem(at: scratch) }

        // Path containment validation unit checks.
        let tempRoot = scratch.appendingPathComponent("root", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        XCTAssertNotNil(ExtensionPackage.resolvedContainedFolder(relativePath: "abc-123", inside: tempRoot))
        XCTAssertNotNil(ExtensionPackage.resolvedContainedFolder(relativePath: "abc-123/sub", inside: tempRoot))
        for hostilePath in ["", ".", "..", "../outside", "abc/../../outside", "/tmp/evil", "abc\\evil", "abc\0def"] {
            XCTAssertNil(ExtensionPackage.resolvedContainedFolder(relativePath: hostilePath, inside: tempRoot),
                         "Must reject \(hostilePath)")
        }

        let storageID = UUID()
        _ = relaunchSession(storageID: storageID, arguments: ["-AppleInterfaceStyle", "Light"])
        var browser = try self.browser
        var window = try mainWindow(of: browser)
        var manager = try extensionManager
        let profileID = browser.currentSpace.profileID

        let devKey = CRXFixtureWriter.Key.newECDSA()
        let cwsID = devKey.extensionID
        let cwsCustomOmaha = fixtureURL("/meta/cws-omaha").absoluteString
        var cwsV1Files = su_extensionFiles(
            name: "Meta CWS",
            version: "1.0",
            markerKey: "metaCws",
            markerValue: "1.0",
            extraManifestFields: [
                "\"update_url\": \"\(cwsCustomOmaha)\"",
                "\"side_panel\": { \"default_path\": \"panel.html\" }",
            ]
        )
        cwsV1Files["panel.html"] = "<!doctype html><html><body>V1 Panel</body></html>"
        let cwsV1CRX = CRXFixtureWriter.make(zip: try su_zipData(in: scratch, files: cwsV1Files), signers: [devKey])
        // v2.0 removes both `side_panel` and `update_url`.
        let cwsV2CRX = CRXFixtureWriter.make(
            zip: try su_zipData(in: scratch, files: su_extensionFiles(
                name: "Meta CWS", version: "2.0", markerKey: "metaCws", markerValue: "2.0"
            )),
            signers: [devKey]
        )
        // Downgrade & same-version packages signed by the genuine developer key.
        let cwsDowngradeCRX = CRXFixtureWriter.make(
            zip: try su_zipData(in: scratch, files: su_extensionFiles(
                name: "Meta CWS", version: "1.0", markerKey: "metaCws", markerValue: "downgraded"
            )),
            signers: [devKey]
        )
        let cwsSameCRX = CRXFixtureWriter.make(
            zip: try su_zipData(in: scratch, files: su_extensionFiles(
                name: "Meta CWS", version: "2.0", markerKey: "metaCws", markerValue: "replayed"
            )),
            signers: [devKey]
        )

        let amoSlug = "meta-amo-ext"
        var amoV1Files = su_extensionFiles(
            name: "Meta AMO",
            version: "1.0",
            markerKey: "metaAmo",
            markerValue: "1.0",
            extraManifestFields: [
                "\"browser_specific_settings\": { \"gecko\": { \"id\": \"meta@example.org\", \"update_url\": \"https://amo.example/v1.json\" } }",
                "\"sidebar_action\": { \"default_panel\": \"amo-panel.html\" }",
            ]
        )
        amoV1Files["amo-panel.html"] = "<!doctype html><html><body>AMO V1 Panel</body></html>"
        let amoV1XPI = try su_zipData(in: scratch, files: amoV1Files)
        // v2.0 removes `sidebar_action` and `update_url`.
        let amoV2XPI = try su_zipData(in: scratch, files: su_extensionFiles(
            name: "Meta AMO", version: "2.0", markerKey: "metaAmo", markerValue: "2.0"
        ))
        // Downgrade XPI claiming version 0.5 in manifest.json.
        let amoDowngradeXPI = try su_zipData(in: scratch, files: su_extensionFiles(
            name: "Meta AMO", version: "0.5", markerKey: "metaAmo", markerValue: "downgraded"
        ))

        let cwsPhase = OSAllocatedUnfairLock(initialState: "v1")
        let amoPhase = OSAllocatedUnfairLock(initialState: "v1")

        let cwsV1URL = fixtureURL("/meta/cws-v1.crx").absoluteString
        let cwsV2URL = fixtureURL("/meta/cws-v2.crx").absoluteString
        let cwsDownURL = fixtureURL("/meta/cws-down.crx").absoluteString
        let cwsSameURL = fixtureURL("/meta/cws-same.crx").absoluteString
        fixtureServer.registerRoute("/meta/cws-v1.crx") { _ in .init(contentType: "application/x-chrome-extension", body: cwsV1CRX) }
        fixtureServer.registerRoute("/meta/cws-v2.crx") { _ in .init(contentType: "application/x-chrome-extension", body: cwsV2CRX) }
        fixtureServer.registerRoute("/meta/cws-down.crx") { _ in .init(contentType: "application/x-chrome-extension", body: cwsDowngradeCRX) }
        fixtureServer.registerRoute("/meta/cws-same.crx") { _ in .init(contentType: "application/x-chrome-extension", body: cwsSameCRX) }
        fixtureServer.registerRoute("/meta/cws-omaha") { _ in
            let phase = cwsPhase.withLock { $0 }
            let (ver, url): (String, String) = switch phase {
            case "v2": ("2.0", cwsV2URL)
            case "lie-downgrade": ("3.0", cwsDownURL)
            case "lie-same": ("3.0", cwsSameURL)
            default: ("1.0", cwsV1URL)
            }
            let xml = """
            <?xml version="1.0" encoding="UTF-8"?>
            <gupdate xmlns="http://www.google.com/update2/response" protocol="2.0">
              <app appid="\(cwsID)"><updatecheck status="ok" codebase="\(url)" version="\(ver)" /></app>
            </gupdate>
            """
            return .init(contentType: "application/xml", body: Data(xml.utf8))
        }

        let amoV1URL = fixtureURL("/meta/amo-v1.xpi").absoluteString
        let amoV2URL = fixtureURL("/meta/amo-v2.xpi").absoluteString
        let amoDownURL = fixtureURL("/meta/amo-down.xpi").absoluteString
        fixtureServer.registerRoute("/meta/amo-v1.xpi") { _ in .init(contentType: "application/x-xpinstall", body: amoV1XPI) }
        fixtureServer.registerRoute("/meta/amo-v2.xpi") { _ in .init(contentType: "application/x-xpinstall", body: amoV2XPI) }
        fixtureServer.registerRoute("/meta/amo-down.xpi") { _ in .init(contentType: "application/x-xpinstall", body: amoDowngradeXPI) }
        fixtureServer.registerRoute("/meta/amo/api/\(amoSlug)/") { _ in
            let phase = amoPhase.withLock { $0 }
            let (ver, url): (String, String) = switch phase {
            case "v2": ("2.0", amoV2URL)
            case "lie-downgrade": ("3.0", amoDownURL)
            default: ("1.0", amoV1URL)
            }
            let json = """
            { "slug": "\(amoSlug)", "current_version": { "version": "\(ver)", "file": { "url": "\(url)" } } }
            """
            return .init(contentType: "application/json", body: Data(json.utf8))
        }

        manager.storeDownloadTemplate = fixtureURL("/meta/cws-v1.crx").absoluteString + "?id=%s"
        manager.amoMetadataTemplate = fixtureURL("/meta/amo/api").absoluteString + "/%s/"
        manager.omahaUpdateTemplate = fixtureURL("/meta/cws-omaha").absoluteString

        manager.installFromStore(cwsID, profileID: profileID, presenter: browser)
        await answerExtensionPermission(allow: true, in: window)
        manager.installFromStore("https://addons.mozilla.org/en-US/firefox/addon/\(amoSlug)/",
                                 profileID: profileID, presenter: browser)
        await answerExtensionPermission(allow: true, in: window)
        try await waitForExtensionsIdle()

        let cwsV1 = try extensionRecord(named: "Meta CWS")
        let amoV1 = try extensionRecord(named: "Meta AMO")
        XCTAssertEqual(cwsV1.sidePanelPath, "panel.html")
        XCTAssertEqual(cwsV1.updateURL, cwsCustomOmaha)
        XCTAssertEqual(amoV1.sidePanelPath, "amo-panel.html")
        XCTAssertEqual(amoV1.updateURL, "https://amo.example/v1.json")

        // Upgrade to v2.0 -> removed sidePanelPath & updateURL must be cleared (not left stale).
        cwsPhase.withLock { $0 = "v2" }
        amoPhase.withLock { $0 = "v2" }
        let upResult = await manager.updater.checkForUpdates(profileID: profileID)
        try await waitForExtensionsIdle()
        XCTAssertEqual(upResult, .init(checkedCount: 2, updatedCount: 2, failedCount: 0))

        let cwsV2 = try extensionRecord(named: "Meta CWS")
        let amoV2 = try extensionRecord(named: "Meta AMO")
        XCTAssertEqual(cwsV2.version, "2.0")
        XCTAssertNil(cwsV2.sidePanelPath, "Removed side_panel must clear stale sidePanelPath")
        XCTAssertNil(cwsV2.updateURL, "Removed update_url must clear stale updateURL")
        XCTAssertEqual(amoV2.version, "2.0")
        XCTAssertNil(amoV2.sidePanelPath, "Removed sidebar_action must clear stale sidePanelPath")
        XCTAssertNil(amoV2.updateURL, "Removed gecko.update_url must clear stale updateURL")

        // Version-lie downgrade attacks: remote metadata claims 3.0 while package manifest has 1.0 / 0.5.
        cwsPhase.withLock { $0 = "lie-downgrade" }
        amoPhase.withLock { $0 = "lie-downgrade" }
        let downResult = await manager.updater.checkForUpdates(profileID: profileID)
        try await waitForExtensionsIdle()
        XCTAssertEqual(downResult.checkedCount, 2)
        XCTAssertEqual(downResult.updatedCount, 0)
        XCTAssertEqual(downResult.failedCount, 2)
        XCTAssertEqual(try extensionRecord(named: "Meta CWS").version, "2.0")
        XCTAssertEqual(try extensionRecord(named: "Meta AMO").version, "2.0")
        XCTAssertTrue(manager.isLoaded(cwsV2.id))
        XCTAssertTrue(manager.isLoaded(amoV2.id))

        // Same-version replay: Omaha claims 3.0 while package manifest is still 2.0.
        cwsPhase.withLock { $0 = "lie-same" }
        amoPhase.withLock { $0 = "v2" }
        let sameResult = await manager.updater.checkForUpdates(profileID: profileID)
        try await waitForExtensionsIdle()
        XCTAssertEqual(sameResult.updatedCount, 0)
        XCTAssertEqual(sameResult.failedCount, 1)
        XCTAssertEqual(try extensionRecord(named: "Meta CWS").version, "2.0")
        XCTAssertTrue(manager.isLoaded(cwsV2.id))

        // Path escape guard in applyInPlaceUpgrade against tampered record.directory.
        let outsideMarker = manager.root.deletingLastPathComponent().appendingPathComponent("outside-guard-\(UUID().uuidString)")
        try Data("keep".utf8).write(to: outsideMarker)
        defer { try? FileManager.default.removeItem(at: outsideMarker) }
        var escapedRecord = ExtensionRecord(id: UUID(), profileID: profileID,
                                            directory: "../\(outsideMarker.lastPathComponent)",
                                            name: "Escaped", version: "1.0", isEnabled: false,
                                            crxID: cwsID, sourceStore: "cws", createdAt: Date())
        AereAppController.shared.workspace?.extensions.add(escapedRecord)
        do {
            _ = try await manager.applyInPlaceUpgrade(recordID: escapedRecord.id, packageData: cwsV2CRX,
                                                      fileExtension: "crx", expectedCRXID: cwsID)
            XCTFail("applyInPlaceUpgrade must reject directory escaping root")
        } catch {
            XCTAssertTrue(FileManager.default.fileExists(atPath: outsideMarker.path))
        }
        escapedRecord.directory = "clean-clean"
        AereAppController.shared.workspace?.extensions.remove(escapedRecord.id)

        // Verify cleared metadata survived SQLite persistence across relaunch.
        let store = try XCTUnwrap(AereAppController.shared.store)
        let synced = await waitUntilAsync {
            let rows = await store.storedExtensions()
            guard let c = rows.first(where: { $0.id == cwsV2.id }),
                  let a = rows.first(where: { $0.id == amoV2.id }) else { return false }
            return c.version == "2.0" && c.sidePanelPath == nil && c.updateURL == nil
                && a.version == "2.0" && a.sidePanelPath == nil && a.updateURL == nil
        }
        XCTAssertTrue(synced)

        _ = relaunchSession(storageID: storageID, arguments: ["-AppleInterfaceStyle", "Light"])
        browser = try self.browser
        window = try mainWindow(of: browser)
        manager = try extensionManager
        try await waitForExtensionsIdle()

        let cwsRelaunched = try extensionRecord(named: "Meta CWS")
        XCTAssertNil(cwsRelaunched.sidePanelPath)
        XCTAssertNil(cwsRelaunched.updateURL)
        let amoRelaunched = try extensionRecord(named: "Meta AMO")
        XCTAssertNil(amoRelaunched.sidePanelPath)
        XCTAssertNil(amoRelaunched.updateURL)
    }

    /// Probes `OmahaUpdateParser` and CWS update checks with XXE, entity-expansion bombs, multi-`<app>` responses,
    /// `noupdate`, missing/insecure codebases, malformed/empty XML, and large multi-app payloads.
    func testOmahaXMLParserAdversarialMultiAppXXEAndEdgeCases() async throws {
        let scratch = try makeScratchDirectory("omaha-xml")
        defer { try? FileManager.default.removeItem(at: scratch) }

        let targetID = CRXFixtureWriter.Key.newECDSA().extensionID
        let otherID = CRXFixtureWriter.Key.newECDSA().extensionID

        // 1. XXE and internal entity expansion (Billion Laughs) must be rejected without leaking or hanging.
        let xxeXML = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE gupdate [<!ENTITY xxe SYSTEM "file:///etc/passwd">]>
        <gupdate xmlns="http://www.google.com/update2/response" protocol="2.0">
          <app appid="\(targetID)"><updatecheck status="ok" codebase="https://example.com/a.crx" version="&xxe;" /></app>
        </gupdate>
        """
        XCTAssertThrowsError(try OmahaUpdateParser.parse(Data(xxeXML.utf8), expectedAppID: targetID)) { error in
            XCTAssertEqual(error as? OmahaUpdateParser.Failure, .invalidXML)
        }

        let billionLaughs = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE gupdate [
          <!ENTITY a "aaaaaaaaaa">
          <!ENTITY b "&a;&a;&a;&a;&a;&a;&a;&a;&a;&a;">
        ]>
        <gupdate><app appid="\(targetID)"><updatecheck status="ok" codebase="https://example.com/a.crx" version="&b;" /></app></gupdate>
        """
        XCTAssertThrowsError(try OmahaUpdateParser.parse(Data(billionLaughs.utf8), expectedAppID: targetID)) { error in
            XCTAssertEqual(error as? OmahaUpdateParser.Failure, .invalidXML)
        }

        // 2. Multiple <app> elements: must find matching appid even when preceded by another <app>.
        let multiAppXML = """
        <?xml version="1.0" encoding="UTF-8"?>
        <gupdate xmlns="http://www.google.com/update2/response" protocol="2.0">
          <app appid="\(otherID)">
            <updatecheck status="ok" codebase="https://example.com/other.crx" version="1.0" />
          </app>
          <app appid="\(targetID)">
            <updatecheck status="ok" codebase="https://example.com/target.crx" version="2.5" />
          </app>
        </gupdate>
        """
        let matched = try XCTUnwrap(try OmahaUpdateParser.parse(Data(multiAppXML.utf8), expectedAppID: targetID))
        XCTAssertEqual(matched.appID, targetID)
        XCTAssertEqual(matched.version, "2.5")
        XCTAssertEqual(matched.codebase?.absoluteString, "https://example.com/target.crx")

        // When none of the <app> entries match expectedAppID, appIDMismatch is thrown.
        let thirdID = CRXFixtureWriter.Key.newECDSA().extensionID
        XCTAssertThrowsError(try OmahaUpdateParser.parse(Data(multiAppXML.utf8), expectedAppID: thirdID)) { error in
            XCTAssertEqual(error as? OmahaUpdateParser.Failure, .appIDMismatch(expected: thirdID, found: otherID))
        }

        // 3. status="noupdate", malformed XML, empty XML, and huge XML (500 <app> elements).
        let noUpdateXML = """
        <?xml version="1.0" encoding="UTF-8"?>
        <gupdate><app appid="\(targetID)"><updatecheck status="noupdate" /></app></gupdate>
        """
        let noUpdate = try XCTUnwrap(try OmahaUpdateParser.parse(Data(noUpdateXML.utf8), expectedAppID: targetID))
        XCTAssertEqual(noUpdate.status, "noupdate")

        XCTAssertThrowsError(try OmahaUpdateParser.parse(Data(), expectedAppID: targetID)) { error in
            XCTAssertEqual(error as? OmahaUpdateParser.Failure, .invalidXML)
        }
        XCTAssertThrowsError(try OmahaUpdateParser.parse(Data("<gupdate><app>".utf8), expectedAppID: targetID)) { error in
            XCTAssertEqual(error as? OmahaUpdateParser.Failure, .invalidXML)
        }

        var hugeParts = ["<?xml version=\"1.0\" encoding=\"UTF-8\"?><gupdate>"]
        for idx in 0..<500 {
            let fakeID = String(format: "%032x", idx).map { ch -> Character in
                let hex = Int(String(ch), radix: 16) ?? 0
                return Character(UnicodeScalar(97 + hex)!)
            }
            hugeParts.append("<app appid=\"\(String(fakeID))\"><updatecheck status=\"noupdate\" /></app>")
        }
        hugeParts.append("<app appid=\"\(targetID)\"><updatecheck status=\"ok\" codebase=\"https://example.com/huge.crx\" version=\"9.0\" /></app></gupdate>")
        let hugeParsed = try XCTUnwrap(try OmahaUpdateParser.parse(Data(hugeParts.joined().utf8), expectedAppID: targetID))
        XCTAssertEqual(hugeParsed.version, "9.0")

        // 4. End-to-end updater with missing codebase & insecure http://evil.example codebase.
        _ = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try self.browser
        let window = try mainWindow(of: browser)
        let manager = try extensionManager
        let profileID = browser.currentSpace.profileID

        let devKey = CRXFixtureWriter.Key.newECDSA()
        let cwsID = devKey.extensionID
        let v1CRX = CRXFixtureWriter.make(
            zip: try su_zipData(in: scratch, files: su_extensionFiles(name: "XML Edge", version: "1.0",
                                                                     markerKey: "xmlEdge", markerValue: "1.0")),
            signers: [devKey]
        )
        let omahaBody = OSAllocatedUnfairLock(initialState: "")
        fixtureServer.registerRoute("/xml/v1.crx") { _ in .init(contentType: "application/x-chrome-extension", body: v1CRX) }
        fixtureServer.registerRoute("/xml/omaha") { _ in
            .init(contentType: "application/xml", body: Data(omahaBody.withLock { $0 }.utf8))
        }
        manager.storeDownloadTemplate = fixtureURL("/xml/v1.crx").absoluteString + "?id=%s"
        manager.omahaUpdateTemplate = fixtureURL("/xml/omaha").absoluteString

        manager.installFromStore(cwsID, profileID: profileID, presenter: browser)
        await answerExtensionPermission(allow: true, in: window)
        try await waitForExtensionsIdle()

        // Missing codebase -> failedCount == 1
        omahaBody.withLock {
            $0 = "<gupdate><app appid=\"\(cwsID)\"><updatecheck status=\"ok\" version=\"2.0\" /></app></gupdate>"
        }
        var res = await manager.updater.checkForUpdates(profileID: profileID)
        XCTAssertEqual(res, .init(checkedCount: 1, updatedCount: 0, failedCount: 1))

        // Insecure http://evil.example codebase -> failedCount == 1
        omahaBody.withLock {
            $0 = "<gupdate><app appid=\"\(cwsID)\"><updatecheck status=\"ok\" codebase=\"http://evil.example/a.crx\" version=\"2.0\" /></app></gupdate>"
        }
        res = await manager.updater.checkForUpdates(profileID: profileID)
        XCTAssertEqual(res, .init(checkedCount: 1, updatedCount: 0, failedCount: 1))

        // noupdate -> checkedCount == 1, updatedCount == 0, failedCount == 0
        omahaBody.withLock {
            $0 = "<gupdate><app appid=\"\(cwsID)\"><updatecheck status=\"noupdate\" /></app></gupdate>"
        }
        res = await manager.updater.checkForUpdates(profileID: profileID)
        XCTAssertEqual(res, .init(checkedCount: 1, updatedCount: 0, failedCount: 0))
    }

    /// Tests rapid double-click / concurrent `installFromStore`, coalesced concurrent `checkForUpdates`, and
    /// removing an extension or deleting its profile while an install or update is in flight.
    func testConcurrentStoreInstallsAndMidUpdateRemovalRaces() async throws {
        let scratch = try makeScratchDirectory("races")
        defer { try? FileManager.default.removeItem(at: scratch) }

        _ = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try self.browser
        let window = try mainWindow(of: browser)
        let manager = try extensionManager
        let workspace = try XCTUnwrap(AereAppController.shared.workspace)
        let profileID = browser.currentSpace.profileID

        let devKey = CRXFixtureWriter.Key.newECDSA()
        let cwsID = devKey.extensionID
        let cwsV1CRX = CRXFixtureWriter.make(
            zip: try su_zipData(in: scratch, files: su_extensionFiles(name: "Race CWS", version: "1.0",
                                                                     markerKey: "raceCws", markerValue: "1.0")),
            signers: [devKey]
        )
        let cwsV2CRX = CRXFixtureWriter.make(
            zip: try su_zipData(in: scratch, files: su_extensionFiles(name: "Race CWS", version: "2.0",
                                                                     markerKey: "raceCws", markerValue: "2.0")),
            signers: [devKey]
        )

        let amoSlug = "race-amo-ext"
        let amoV1XPI = try su_zipData(in: scratch, files: su_extensionFiles(
            name: "Race AMO", version: "1.0", markerKey: "raceAmo", markerValue: "1.0"
        ))

        let cwsDelay = OSAllocatedUnfairLock(initialState: 0.35)
        let omahaDelay = OSAllocatedUnfairLock(initialState: 0.35)
        fixtureServer.registerRoute("/race/cws/v1.crx") { _ in
            .init(contentType: "application/x-chrome-extension", body: cwsV1CRX, delay: cwsDelay.withLock { $0 })
        }
        let raceCwsV2URL = fixtureURL("/race/cws/v2.crx").absoluteString
        let raceAmoV1URL = fixtureURL("/race/amo/v1.xpi").absoluteString
        fixtureServer.registerRoute("/race/cws/v2.crx") { _ in
            .init(contentType: "application/x-chrome-extension", body: cwsV2CRX, delay: 0.35)
        }
        fixtureServer.registerRoute("/race/omaha") { _ in
            let xml = """
            <?xml version="1.0" encoding="UTF-8"?>
            <gupdate><app appid="\(cwsID)"><updatecheck status="ok" codebase="\(raceCwsV2URL)" version="2.0" /></app></gupdate>
            """
            return .init(contentType: "application/xml", body: Data(xml.utf8), delay: omahaDelay.withLock { $0 })
        }
        fixtureServer.registerRoute("/race/amo/api/\(amoSlug)/") { _ in
            let json = """
            { "slug": "\(amoSlug)", "current_version": { "version": "1.0", "file": { "url": "\(raceAmoV1URL)" } } }
            """
            return .init(contentType: "application/json", body: Data(json.utf8), delay: 0.35)
        }
        fixtureServer.registerRoute("/race/amo/v1.xpi") { _ in
            .init(contentType: "application/x-xpinstall", body: amoV1XPI)
        }

        manager.storeDownloadTemplate = fixtureURL("/race/cws/v1.crx").absoluteString + "?id=%s"
        manager.amoMetadataTemplate = fixtureURL("/race/amo/api").absoluteString + "/%s/"
        manager.omahaUpdateTemplate = fixtureURL("/race/omaha").absoluteString

        // 1. Rapid double-click concurrent installFromStore for CWS and AMO -> deduplicated to 1 install each.
        manager.installFromStore(cwsID, profileID: profileID, presenter: browser)
        manager.installFromStore(cwsID, profileID: profileID, presenter: browser)
        manager.installFromStore(cwsID, profileID: profileID, presenter: browser)
        await answerExtensionPermission(allow: true, in: window)
        try await waitForExtensionsIdle()

        XCTAssertEqual(fixtureServer.requestCount(matchingPath: "/race/cws/v1.crx"), 1)
        XCTAssertEqual(workspace.extensions.records(for: profileID).filter { $0.crxID == cwsID }.count, 1)
        XCTAssertNil(manager.lastError)

        // Calling installFromStore again after already installed must not create a duplicate record.
        manager.installFromStore(cwsID, profileID: profileID, presenter: browser)
        try await waitForExtensionsIdle()
        XCTAssertEqual(fixtureServer.requestCount(matchingPath: "/race/cws/v1.crx"), 1)
        XCTAssertEqual(workspace.extensions.records(for: profileID).filter { $0.crxID == cwsID }.count, 1)

        manager.installFromStore("https://addons.mozilla.org/en-US/firefox/addon/\(amoSlug)/",
                                 profileID: profileID, presenter: browser)
        manager.installFromStore("https://addons.mozilla.org/en-US/firefox/addon/\(amoSlug)/",
                                 profileID: profileID, presenter: browser)
        await answerExtensionPermission(allow: true, in: window)
        try await waitForExtensionsIdle()
        XCTAssertEqual(fixtureServer.requestCount(matchingPath: "/race/amo/api/\(amoSlug)/"), 1)
        XCTAssertEqual(workspace.extensions.records(for: profileID).filter { $0.crxID == amoSlug }.count, 1)

        // Remove AMO record so subsequent Omaha check only checks CWS.
        let amoRec = try extensionRecord(named: "Race AMO")
        workspace.extensions.remove(amoRec.id)
        try await waitForExtensionsIdle()

        // 2. Concurrent checkForUpdates coalescing onto activeCheckTask + balanced pendingOperations.
        let omahaBefore = fixtureServer.requestCount(matchingPath: "/race/omaha")
        async let check1 = manager.updater.checkForUpdates(profileID: profileID)
        async let check2 = manager.updater.checkForUpdates(profileID: profileID)
        async let check3 = manager.updater.checkForUpdatesAll()
        let (r1, r2, r3) = await (check1, check2, check3)
        try await waitForExtensionsIdle()
        XCTAssertEqual(r1, r2)
        XCTAssertEqual(r2, r3)
        XCTAssertEqual(r1.updatedCount, 1)
        XCTAssertEqual(fixtureServer.requestCount(matchingPath: "/race/omaha") - omahaBefore, 1,
                       "Concurrent checks coalesce onto one activeCheckTask")
        XCTAssertEqual(manager.pendingOperations, 0)
        XCTAssertFalse(manager.updater.isCheckingForUpdates)

        // 3. Uninstall extension while an update download is in flight.
        let cwsRec = try extensionRecord(named: "Race CWS")
        let cwsDir = cwsRec.directory
        // Downgrade installed version field locally so updater attempts a download again.
        workspace.extensions.updateMetadata(cwsRec.id, version: "1.0")
        let updateTask = Task { await manager.updater.checkForUpdates(profileID: profileID) }
        let startedCheck = await waitUntil(timeout: 3) { manager.updater.isCheckingForUpdates }
        XCTAssertTrue(startedCheck)
        workspace.extensions.remove(cwsRec.id)
        _ = await updateTask.value
        try await waitForExtensionsIdle()
        XCTAssertNil(workspace.extensions.record(cwsRec.id), "Removed record must not be resurrected")
        let folderCleaned = await waitUntil(timeout: 3) {
            !FileManager.default.fileExists(atPath: manager.root.appendingPathComponent(cwsDir).path)
        }
        XCTAssertTrue(folderCleaned, "No ghost directory left behind")
        XCTAssertEqual(manager.pendingOperations, 0)

        // 4. Delete secondary profile mid-install and mid-update -> no crash, no permission card, no orphan files.
        let work = try workspace.createProfileWithSpace(name: "DoomedProfile")
        cwsDelay.withLock { $0 = 0.5 }
        manager.installFromStore(cwsID, profileID: work.profile.id, presenter: browser)
        let installStarted = await waitUntil(timeout: 2) { manager.pendingOperations > 0 }
        XCTAssertTrue(installStarted)
        let deleted1 = expectation(description: "profile deleted mid-install")
        try workspace.deleteProfile(work.profile.id) { _ in deleted1.fulfill() }
        await fulfillment(of: [deleted1], timeout: 10)
        try await waitForExtensionsIdle()
        XCTAssertNil(driver.findView(identifier: "aere.extensionPermissionCard", in: window))
        XCTAssertTrue(workspace.extensions.records(for: work.profile.id).isEmpty)
        XCTAssertEqual(manager.pendingOperations, 0)

        // Also test profile deletion mid-update.
        let work2 = try workspace.createProfileWithSpace(name: "DoomedUpdateProfile")
        cwsDelay.withLock { $0 = 0 }
        manager.installFromStore(cwsID, profileID: work2.profile.id, presenter: browser)
        await answerExtensionPermission(allow: true, in: window)
        try await waitForExtensionsIdle()
        let work2Rec = try XCTUnwrap(workspace.extensions.records(for: work2.profile.id).first)
        let work2Dir = work2Rec.directory
        omahaDelay.withLock { $0 = 0.5 }
        let updTask = Task { await manager.updater.checkForUpdates(profileID: work2.profile.id) }
        let updStarted = await waitUntil(timeout: 2) { manager.updater.isCheckingForUpdates }
        XCTAssertTrue(updStarted)
        let deleted2 = expectation(description: "profile deleted mid-update")
        try workspace.deleteProfile(work2.profile.id) { _ in deleted2.fulfill() }
        await fulfillment(of: [deleted2], timeout: 10)
        _ = await updTask.value
        try await waitForExtensionsIdle()
        XCTAssertTrue(workspace.extensions.records(for: work2.profile.id).isEmpty)
        let work2Cleaned = await waitUntil(timeout: 3) {
            !FileManager.default.fileExists(atPath: manager.root.appendingPathComponent(work2Dir).path)
        }
        XCTAssertTrue(work2Cleaned)
        let leftovers = (try? FileManager.default.contentsOfDirectory(atPath: manager.root.path))?.filter { $0.hasPrefix(".") } ?? []
        XCTAssertTrue(leftovers.isEmpty, "No leftover temp/staging files: \(leftovers)")
        XCTAssertEqual(manager.pendingOperations, 0)
    }

    /// Probes isolated-world store script boundaries (subframes, page-world isolation, invalid payloads, mode mismatch),
    /// adversarial AMO URLs, and AMO metadata JSON/HTTP/size-cap errors.
    func testStoreScriptAndAMOMetadataAdversarialInputs() async throws {
        // 1. Adversarial AMO URL parsing.
        let validSlug = String(repeating: "a", count: 128)
        XCTAssertEqual(FirefoxAMOStore.addonSlug(from: "HTTPS://ADDONS.MOZILLA.ORG/en-US/firefox/addon/ublock-origin/?src=hp#top"),
                       "ublock-origin")
        XCTAssertEqual(FirefoxAMOStore.addonSlug(from: "addons.mozilla.org/firefox/addon/\(validSlug)/reviews/"), validSlug)
        for badAMO in [
            "https://addons.mozilla.org/en-US/firefox/addon/../etc/",
            "https://addons.mozilla.org/en-US/firefox/addon/%2e%2e/",
            "https://addons.mozilla.org/en-US/firefox/addon/has%20space/",
            "https://addons.mozilla.org/en-US/firefox/addon/\(String(repeating: "a", count: 129))/",
            "https://addons.mozilla.org/en-US/firefox/addon//",
            "https://addons.mozilla.org/bad_locale/firefox/addon/ublock-origin/",
            "https://addons.mozilla.org/12-US/firefox/addon/ublock-origin/",
            "https://addons.mozilla.org.evil.com/en-US/firefox/addon/ublock-origin/",
            "javascript://addons.mozilla.org/firefox/addon/ublock-origin/",
            "",
            "https://addons.mozilla.org/en-US/firefox/addon/foo\nbar/",
        ] {
            XCTAssertNil(FirefoxAMOStore.addonSlug(from: badAMO), "Must reject \(badAMO)")
        }

        // 2. Adversarial AMO metadata JSON parsing.
        let httpsMeta = try XCTUnwrap(URL(string: "https://addons.mozilla.org/api/v5/addons/addon/x/"))
        XCTAssertThrowsError(try FirefoxAMOStore.parseAddonMetadata(Data("{\"slug\":\"x\"}".utf8), relativeTo: httpsMeta)) { error in
            XCTAssertEqual(error as? FirefoxAMOStore.Failure, .invalidMetadata)
        }
        XCTAssertThrowsError(try FirefoxAMOStore.parseAddonMetadata(Data("not json".utf8), relativeTo: httpsMeta)) { error in
            XCTAssertEqual(error as? FirefoxAMOStore.Failure, .invalidMetadata)
        }
        let insecureXPIJSON = """
        { "current_version": { "version": "1.0", "file": { "url": "http://evil.example/foo.xpi" } } }
        """
        XCTAssertThrowsError(try FirefoxAMOStore.parseAddonMetadata(Data(insecureXPIJSON.utf8), relativeTo: httpsMeta)) { error in
            XCTAssertEqual(error as? ExtensionStoreDownload.Failure, .insecureRedirect)
        }
        let localXPIJSON = """
        { "current_version": { "version": "1.0", "file": { "url": "http://127.0.0.1:8080/foo.xpi" } } }
        """
        XCTAssertThrowsError(try FirefoxAMOStore.parseAddonMetadata(Data(localXPIJSON.utf8), relativeTo: httpsMeta)) { error in
            XCTAssertEqual(error as? ExtensionStoreDownload.Failure, .insecureRedirect)
        }

        // 3. Isolated-world script & handleStoreScriptMessage adversarial inputs in a live WebKitTab.
        _ = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try self.browser
        let manager = try extensionManager
        let profileID = browser.currentSpace.profileID
        let validCWSID = CRXFixtureWriter.Key.newECDSA().extensionID

        let downloadsSeen = OSAllocatedUnfairLock(initialState: 0)
        fixtureServer.registerRoute("/adv-store/cws") { _ in
            downloadsSeen.withLock { $0 += 1 }
            return .html("missing", statusCode: 404, statusText: "Not Found")
        }
        fixtureServer.registerRoute("/adv-store/amo/404/") { _ in
            .html("not found", statusCode: 404, statusText: "Not Found")
        }
        fixtureServer.registerRoute("/adv-store/amo/500/") { _ in
            .html("error", statusCode: 500, statusText: "Server Error")
        }
        let bigPayload = "{\"current_version\":{\"version\":\"1.0\",\"file\":{\"url\":\"https://addons.mozilla.org/a.xpi\"}},\"pad\":\"\(String(repeating: "x", count: 400_000))\"}"
        fixtureServer.registerRoute("/adv-store/amo/huge/") { _ in
            .init(contentType: "application/json", body: Data(bigPayload.utf8))
        }

        let iframeChildPath = "/detail/subframe/\(validCWSID)"
        fixtureServer.registerRoute(iframeChildPath) { _ in
            .html("<!doctype html><html><head><title>Subframe</title></head><body><button id=\"sub-btn\">Add to Chrome</button></body></html>")
        }
        fixtureServer.registerRoute("/adv-store/host") { _ in
            .html("""
            <!doctype html><html><head><meta charset="utf-8"><title>Host Store</title></head>
            <body>
              <iframe id="subframe" src="\(iframeChildPath)"></iframe>
            </body></html>
            """)
        }

        manager.storeDownloadTemplate = fixtureURL("/adv-store/cws").absoluteString + "?id=%s"
        manager.amoMetadataTemplate = fixtureURL("/adv-store/amo").absoluteString + "/%s/"
        manager.storeFixtureHosts = ["127.0.0.1": .cws]

        let script = ExtensionStorePageScript.script(fixtureHosts: manager.storeFixtureHosts, installedIDs: [])
        XCTAssertTrue(script.isForMainFrameOnly, "Store user script must only inject into main frame")

        let hostTab = try await openTabAndWait(fixtureURL("/adv-store/host"))
        let hostWeb = try webView(of: hostTab)

        // Subframe button must NOT be rewritten; page world has no access to aereExtensionStore.
        let iframeText = await waitUntilAsync(timeout: 5) {
            let txt = try? await self.driver.evaluateJavaScript(
                "document.getElementById('subframe').contentDocument?.getElementById('sub-btn')?.textContent",
                in: hostWeb
            ) as? String
            return txt != nil
        }
        XCTAssertTrue(iframeText)
        let subButtonText = try await driver.evaluateJavaScript(
            "document.getElementById('subframe').contentDocument.getElementById('sub-btn').textContent",
            in: hostWeb
        ) as? String
        XCTAssertEqual(subButtonText, "Add to Chrome", "Iframe button must not be rewritten")

        let pageWorldHandler = try await driver.evaluateJavaScript(
            "typeof (window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.aereExtensionStore)",
            in: hostWeb
        ) as? String
        XCTAssertEqual(pageWorldHandler, "undefined", "Page world cannot see isolated message handler")

        // Post adversarial messages directly into ExtensionStorePageScript.world on a CWS-only host (.cws).
        let cwsHostPayloads = [
            "({ store: 'amo', slug: 'ublock-origin' })", // wrong store mode for .cws host
            "({ store: 'cws', id: '\(validCWSID.uppercased())' })", // uppercase
            "({ store: 'cws', id: '\(String(validCWSID.dropLast()))' })", // 31 chars
            "({ store: 'cws', id: '\(String(repeating: "q", count: 32))' })", // non a-p
            "({ store: 'unknown', id: '\(validCWSID)' })",
            "'not-a-dict'",
        ]
        for payload in cwsHostPayloads {
            _ = try await hostWeb.callAsyncJavaScript(
                "window.webkit.messageHandlers.aereExtensionStore.postMessage(\(payload));",
                arguments: [:], in: nil, contentWorld: ExtensionStorePageScript.world
            )
        }
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(downloadsSeen.withLock { $0 }, 0, "CWS-only host rejects AMO and malformed CWS payloads")

        // Switch host mode to .amo only and verify CWS & invalid AMO slugs are rejected.
        manager.storeFixtureHosts = ["127.0.0.1": .amo]
        let amoHostPayloads = [
            "({ store: 'cws', id: '\(validCWSID)' })", // wrong store mode for .amo host
            "({ store: 'amo', slug: '../etc' })",
            "({ store: 'amo', slug: 'bad slug' })",
            "({ store: 'amo', slug: '\(String(repeating: "a", count: 129))' })",
            "({ store: 'amo', slug: '' })",
        ]
        for payload in amoHostPayloads {
            _ = try await hostWeb.callAsyncJavaScript(
                "window.webkit.messageHandlers.aereExtensionStore.postMessage(\(payload));",
                arguments: [:], in: nil, contentWorld: ExtensionStorePageScript.world
            )
        }
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertTrue(manager.storeDownloadURLs.isEmpty, "AMO-only host rejects CWS and invalid AMO slugs")

        // Non-store host (localhost) posting even valid payloads must be ignored.
        let nonStoreTab = try await openTabAndWait(fixtureURL(iframeChildPath, secondary: true))
        let nonStoreWeb = try webView(of: nonStoreTab)
        _ = try await nonStoreWeb.callAsyncJavaScript(
            "window.webkit.messageHandlers.aereExtensionStore.postMessage({ store: 'cws', id: '\(validCWSID)' });",
            arguments: [:], in: nil, contentWorld: ExtensionStorePageScript.world
        )
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(downloadsSeen.withLock { $0 }, 0)

        // HTTP 404, 500, and oversized payload through AMO installFromStore.
        manager.installFromStore("https://addons.mozilla.org/en-US/firefox/addon/404/", profileID: profileID, presenter: browser)
        try await waitForExtensionsIdle()
        XCTAssertTrue(manager.lastError?.contains("404") == true, manager.lastError ?? "nil")

        manager.installFromStore("https://addons.mozilla.org/en-US/firefox/addon/500/", profileID: profileID, presenter: browser)
        try await waitForExtensionsIdle()
        XCTAssertTrue(manager.lastError?.contains("500") == true, manager.lastError ?? "nil")

        let originalMax = ExtensionStoreDownload.maxBytes
        ExtensionStoreDownload.maxBytes = 128 * 1024
        defer { ExtensionStoreDownload.maxBytes = originalMax }
        manager.installFromStore("https://addons.mozilla.org/en-US/firefox/addon/huge/", profileID: profileID, presenter: browser)
        try await waitForExtensionsIdle()
        XCTAssertTrue(manager.lastError?.contains("larger than") == true, manager.lastError ?? "nil")
        XCTAssertEqual(manager.pendingOperations, 0)
    }
}

// MARK: - (2026-12-09) The store button in Scribble style, with the install's live state

extension ExtensionsE2ETests {
    /// The store page's install button is drawn in Aere's style (paper, rough ink outline, checker shadow, the window
    /// mark) in Light and Dark, and shows the install as it happens on the SAME page: Adding… at the click, back to Add
    /// to Aere when the permission card is dismissed, Installed in Aere after Allow, Add to Aere again after a removal,
    /// Try Again (reason as tooltip) when the download fails.
    func testStoreButtonScribbleStyleAndLiveInstallStates() async throws {
        let scratch = try makeScratchDirectory("store-button")
        defer { try? FileManager.default.removeItem(at: scratch) }
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try self.browser
        let manager = try extensionManager
        let key = CRXFixtureWriter.Key.newECDSA()
        let id = key.extensionID
        let crx = CRXFixtureWriter.make(
            zip: try su_zipData(in: scratch, files: su_extensionFiles(name: "Scribble Button", version: "1.0",
                                                                      markerKey: "scribbleButton", markerValue: "yes")),
            signers: [key])
        fixtureServer.registerRoute("/store-button/download") { _ in
            .init(contentType: "application/x-chrome-extension", body: crx, delay: 0.5)
        }
        fixtureServer.registerRoute("/store-button/missing") { _ in .init(statusCode: 404, statusText: "Not Found", contentType: "text/plain", body: Data()) }
        // A store-like page whose own CSS styles the button (blue, square, white text): Aere's style must win.
        let path = "/detail/scribble-button/\(id)"
        fixtureServer.registerRoute(path) { _ in
            .html("""
            <!doctype html><html><head><meta charset="utf-8"><title>Store Detail</title>
            <style>body { font: 14px sans-serif; padding: 40px; }
            #b { background: #1a73e8; color: white; border-radius: 0; border: 0; padding: 10px 24px; }</style></head>
            <body><h1>Scribble Button</h1><button id="b">Add to Chrome</button><span id="load-token" hidden></span>
            <script>document.getElementById('load-token').textContent = String(Math.random());</script></body></html>
            """)
        }
        manager.storeDownloadTemplate = fixtureURL("/store-button/download").absoluteString + "?id=%s"
        manager.storeFixtureHosts = ["127.0.0.1": .auto]

        let tab = try await openTabAndWait(fixtureURL(path))
        let web = try webView(of: tab)
        struct ButtonState { var text: String; var state: String; var disabled: Bool; var background: String; var title: String
            var hasMark: Bool; var outline: Int; var shadow: String; var font: String }
        func read() async -> ButtonState? {
            let js = """
            (() => { const b = document.getElementById('b'); if (!b) return null;
              const cs = getComputedStyle(b); const before = getComputedStyle(b, '::before');
              const p = b.querySelector(':scope > .aere-sb-outline path');
              return { text: b.textContent, state: b.dataset.aereState || '', disabled: !!b.disabled,
                background: cs.backgroundColor, title: b.title || '', hasMark: !!b.querySelector(':scope > .aere-sb-mark'),
                outline: p ? (p.getAttribute('d') || '').length : 0, shadow: before.backgroundImage, font: cs.fontFamily }; })()
            """
            guard let d = try? await driver.evaluateJavaScript(js, in: web) as? [String: Any] else { return nil }
            return ButtonState(text: d["text"] as? String ?? "", state: d["state"] as? String ?? "",
                               disabled: d["disabled"] as? Bool ?? false, background: d["background"] as? String ?? "",
                               title: d["title"] as? String ?? "", hasMark: d["hasMark"] as? Bool ?? false,
                               outline: (d["outline"] as? NSNumber)?.intValue ?? 0, shadow: d["shadow"] as? String ?? "",
                               font: d["font"] as? String ?? "")
        }
        func waitFor(_ label: String, _ condition: @escaping (ButtonState) -> Bool) async -> ButtonState? {
            var last: ButtonState?
            let ok = await waitUntilAsync(timeout: 8) {
                last = await read()
                return last.map(condition) ?? false
            }
            XCTAssertTrue(ok, "\(label): \(String(describing: last))")
            return last
        }

        // Drawn in Scribble: paper fill (not the page's blue), the mark, a rough outline, the checker shadow.
        let idle = await waitFor("styled") { $0.text == "Add to Aere" && $0.state == "idle" }
        XCTAssertEqual(idle?.background, "rgb(247, 245, 239)", "Aere's paper wins over the page's blue")
        XCTAssertEqual(idle?.hasMark, true, "The Aere window mark sits before the label")
        XCTAssertGreaterThan(idle?.outline ?? 0, 100, "A hand-drawn outline path")
        XCTAssertTrue(idle?.shadow.contains("conic-gradient") == true, "The checker shadow: \(idle?.shadow ?? "")")
        XCTAssertTrue(idle?.font.contains("ui-rounded") == true, "SF Rounded like Aere's chrome: \(idle?.font ?? "")")
        XCTAssertEqual(idle?.disabled, false)
        await saveComposedSnapshot(window: window, "store-button-light")

        // Click → Adding… at once; dismissing the permission card → back to Add to Aere.
        let clicked1 = try await clickElement("#b", in: web)
        XCTAssertTrue(clicked1)
        _ = await waitFor("adding") { $0.text == "Adding…" && $0.state == "adding" }
        let card = await waitUntil(timeout: 10) { self.driver.findView(identifier: "aere.extensionPermissionCard", in: window) != nil }
        XCTAssertTrue(card)
        await saveComposedSnapshot(window: window, "store-button-adding")
        browser.dismissOverlay()
        _ = await waitFor("cancelled → idle") { $0.text == "Add to Aere" && $0.state == "idle" && !$0.disabled }
        XCTAssertTrue(manager.storeStateNotifications.contains("cws:\(id):adding"))
        XCTAssertTrue(manager.storeStateNotifications.contains("cws:\(id):idle"))
        XCTAssertNil(AereAppController.shared.workspace?.extensions.records.first { $0.name == "Scribble Button" })

        // Click → Allow → Installed in Aere on the same page (no reload), disabled.
        let loads = try await loadToken(of: tab)
        let clicked2 = try await clickElement("#b", in: web)
        XCTAssertTrue(clicked2)
        await answerExtensionPermission(allow: true, in: window)
        try await waitForExtensionsIdle()
        _ = await waitFor("installed") { $0.text == "Installed in Aere" && $0.state == "installed" && $0.disabled }
        let loadsAfter = try await loadToken(of: tab)
        XCTAssertNotNil(loads)
        XCTAssertEqual(loadsAfter, loads, "The page wasn't reloaded")
        await saveComposedSnapshot(window: window, "store-button-installed")
        let record = try extensionRecord(named: "Scribble Button")

        // Removed elsewhere (Extensions card / sidebar) → the open page offers it again.
        AereAppController.shared.workspace?.extensions.remove(record.id)
        _ = await waitFor("removed → idle") { $0.text == "Add to Aere" && $0.state == "idle" && !$0.disabled }

        // A failed download → Try Again, the reason as the tooltip; a later success still works from there.
        manager.storeDownloadTemplate = fixtureURL("/store-button/missing").absoluteString + "?id=%s"
        let clicked3 = try await clickElement("#b", in: web)
        XCTAssertTrue(clicked3)
        let failed = await waitFor("failed") { $0.text == "Try Again" && $0.state == "failed" }
        XCTAssertFalse(failed?.title.isEmpty ?? true, "The reason is the tooltip")
        XCTAssertEqual(failed?.disabled, false, "Try Again stays pressable")
        await saveComposedSnapshot(window: window, "store-button-failed")

        // The button follows the page it sits on: a light store page keeps light paper even in Dark Mode (Firefox
        // Add-ons is always light), a dark store page gets Aere's dark paper and ink.
        let darkPath = "/detail/scribble-button-dark/\(id)"
        fixtureServer.registerRoute(darkPath) { _ in
            .html("""
            <!doctype html><html><head><meta charset="utf-8"><title>Dark Store</title>
            <style>body { font: 14px sans-serif; padding: 40px; background: #202124; color: #e8eaed; }</style></head>
            <body><h1>Scribble Button</h1><button id="b">Add to Chrome</button></body></html>
            """)
        }
        _ = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Dark"])
        let darkWindow = try mainWindow(of: try self.browser)
        let darkManager = try extensionManager
        darkManager.storeDownloadTemplate = fixtureURL("/store-button/download").absoluteString + "?id=%s"
        darkManager.storeFixtureHosts = ["127.0.0.1": .auto]
        func styledBackground(_ web: WKWebView) async -> String? {
            try? await driver.evaluateJavaScript(
                "(() => { const b = document.getElementById('b'); return b && b.dataset.aereState ? getComputedStyle(b).backgroundColor : ''; })()",
                in: web) as? String
        }
        let lightPageWeb = try webView(of: try await openTabAndWait(fixtureURL(path)))
        let lightOK = await waitUntilAsync(timeout: 8) { await styledBackground(lightPageWeb) == "rgb(247, 245, 239)" }
        XCTAssertTrue(lightOK, "A light page keeps light paper in Dark Mode")
        let darkTab = try await openTabAndWait(fixtureURL(darkPath))
        let darkWeb = try webView(of: darkTab)
        let darkOK = await waitUntilAsync(timeout: 8) { await styledBackground(darkWeb) == "rgb(20, 20, 19)" }
        XCTAssertTrue(darkOK, "A dark page gets Aere's dark paper")
        await saveComposedSnapshot(window: darkWindow, "store-button-dark")
    }

    /// Two profiles checked concurrently each get their own `UpdateCheckResult` instead of returning the first
    /// profile's result and skipping the second profile.
    func testCrossProfileUpdateCheckReturnsEachProfilesOwnResult() async throws {
        let scratch = try makeScratchDirectory("cross-profile-update")
        defer { try? FileManager.default.removeItem(at: scratch) }

        _ = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try self.browser
        let window = try mainWindow(of: browser)
        let manager = try extensionManager
        let workspace = try XCTUnwrap(AereAppController.shared.workspace)
        let profileA = browser.currentSpace.profileID
        let profileB = try workspace.createProfileWithSpace(name: "CrossProfileB").profile.id

        let keyA = CRXFixtureWriter.Key.newECDSA()
        let keyB = CRXFixtureWriter.Key.newECDSA()
        let idA = keyA.extensionID
        let idB = keyB.extensionID
        let crxA1 = CRXFixtureWriter.make(
            zip: try su_zipData(in: scratch, files: su_extensionFiles(name: "Cross A", version: "1.0",
                                                                     markerKey: "crossA", markerValue: "1.0")),
            signers: [keyA]
        )
        let crxB1 = CRXFixtureWriter.make(
            zip: try su_zipData(in: scratch, files: su_extensionFiles(name: "Cross B", version: "1.0",
                                                                     markerKey: "crossB", markerValue: "1.0")),
            signers: [keyB]
        )
        let crxB2 = CRXFixtureWriter.make(
            zip: try su_zipData(in: scratch, files: su_extensionFiles(name: "Cross B", version: "2.0",
                                                                     markerKey: "crossB", markerValue: "2.0")),
            signers: [keyB]
        )

        let startedA = OSAllocatedUnfairLock(initialState: false)
        let bV2URL = fixtureURL("/cross-profile/b-v2.crx").absoluteString
        fixtureServer.registerRoute("/cross-profile/download") { request in
            let isB = request.query.contains(idB)
            return .init(contentType: "application/x-chrome-extension", body: isB ? crxB1 : crxA1)
        }
        fixtureServer.registerRoute("/cross-profile/b-v2.crx") { _ in
            .init(contentType: "application/x-chrome-extension", body: crxB2)
        }
        fixtureServer.registerRoute("/cross-profile/omaha") { request in
            if request.query.contains(idA) {
                startedA.withLock { $0 = true }
                return .init(statusCode: 500, statusText: "Server Error", contentType: "text/plain",
                             body: Data("boom".utf8), delay: 0.6)
            }
            let xml = """
            <?xml version="1.0" encoding="UTF-8"?>
            <gupdate><app appid="\(idB)"><updatecheck status="ok" codebase="\(bV2URL)" version="2.0" /></app></gupdate>
            """
            return .init(contentType: "application/xml", body: Data(xml.utf8))
        }

        manager.storeDownloadTemplate = fixtureURL("/cross-profile/download").absoluteString + "?id=%s"
        manager.omahaUpdateTemplate = fixtureURL("/cross-profile/omaha").absoluteString

        manager.installFromStore(idA, profileID: profileA, presenter: browser)
        await answerExtensionPermission(allow: true, in: window)
        try await waitForExtensionsIdle()

        manager.installFromStore(idB, profileID: profileB, presenter: browser)
        await answerExtensionPermission(allow: true, in: window)
        try await waitForExtensionsIdle()

        let taskA = Task { await manager.updater.checkForUpdates(profileID: profileA) }
        let aInFlight = await waitUntil(timeout: 3) {
            startedA.withLock { $0 } && manager.updater.isCheckingForUpdates
        }
        XCTAssertTrue(aInFlight)

        let resultB = await manager.updater.checkForUpdates(profileID: profileB)
        let resultA = await taskA.value
        try await waitForExtensionsIdle()

        XCTAssertEqual(resultB, .init(checkedCount: 1, updatedCount: 1, failedCount: 0),
                       "Profile B must run its own check and return its own result")
        XCTAssertEqual(resultA, .init(checkedCount: 1, updatedCount: 0, failedCount: 1),
                       "Profile A must return its own failure result")
        XCTAssertEqual(workspace.extensions.records(for: profileA).first?.version, "1.0")
        XCTAssertEqual(workspace.extensions.records(for: profileB).first?.version, "2.0")
        XCTAssertEqual(manager.pendingOperations, 0)
        XCTAssertFalse(manager.updater.isCheckingForUpdates)
    }

    /// When store install A fails while store install B is open at the permission card, cancelling B must send
    /// `idle` (not `failed` with A's error) to B's store page.
    func testCancelledStoreInstallDoesNotInheritAnotherInstallsError() async throws {
        let scratch = try makeScratchDirectory("cancel-error-leak")
        defer { try? FileManager.default.removeItem(at: scratch) }

        _ = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try self.browser
        let window = try mainWindow(of: browser)
        let manager = try extensionManager
        let profileID = browser.currentSpace.profileID

        let keyA = CRXFixtureWriter.Key.newECDSA()
        let keyB = CRXFixtureWriter.Key.newECDSA()
        let idA = keyA.extensionID
        let idB = keyB.extensionID
        let crxB = CRXFixtureWriter.make(
            zip: try su_zipData(in: scratch, files: su_extensionFiles(name: "Cancel B", version: "1.0",
                                                                     markerKey: "cancelB", markerValue: "1.0")),
            signers: [keyB]
        )
        let pathB = "/detail/cancel-leak/\(idB)"
        fixtureServer.registerRoute("/cancel-leak/download") { request in
            if request.query.contains(idA) {
                return .init(statusCode: 404, statusText: "Not Found", contentType: "text/plain", body: Data())
            }
            return .init(contentType: "application/x-chrome-extension", body: crxB)
        }
        fixtureServer.registerRoute(pathB) { _ in
            .html("""
            <!doctype html><html><head><meta charset="utf-8"><title>Store Detail</title></head>
            <body><button id="b">Add to Chrome</button></body></html>
            """)
        }

        manager.storeDownloadTemplate = fixtureURL("/cancel-leak/download").absoluteString + "?id=%s"
        manager.storeFixtureHosts = ["127.0.0.1": .auto]

        let tab = try await openTabAndWait(fixtureURL(pathB))
        let web = try webView(of: tab)
        let buttonReady = await waitUntilAsync(timeout: 8) {
            (try? await self.driver.evaluateJavaScript(
                "document.getElementById('b')?.dataset.aereState || ''", in: web) as? String) == "idle"
        }
        XCTAssertTrue(buttonReady)

        // Start install B and wait until its permission card is on screen.
        let clickedB = try await clickElement("#b", in: web)
        XCTAssertTrue(clickedB)
        let cardUp = await waitUntil(timeout: 8) {
            self.driver.findView(identifier: "aere.extensionPermissionCard", in: window) != nil
        }
        XCTAssertTrue(cardUp)

        // While B is waiting for an answer, fail install A so manager.lastError is populated.
        manager.installFromStore(idA, profileID: profileID, presenter: browser)
        let aFailed = await waitUntil(timeout: 8) {
            manager.lastError != nil && manager.storeStateNotifications.contains("cws:\(idA):failed")
        }
        XCTAssertTrue(aFailed)

        // Dismiss B's permission card without answering (cancel B).
        browser.dismissOverlay()
        let bFinished = await waitUntil(timeout: 8) {
            manager.storeStateNotifications.contains("cws:\(idB):idle")
                || manager.storeStateNotifications.contains("cws:\(idB):failed")
        }
        XCTAssertTrue(bFinished)
        XCTAssertTrue(manager.storeStateNotifications.contains("cws:\(idB):idle"),
                      "Cancelling B must report idle, got: \(manager.storeStateNotifications)")
        XCTAssertFalse(manager.storeStateNotifications.contains("cws:\(idB):failed"),
                       "Cancelling B must not leak A's error as failed")
        let buttonText = await waitUntilAsync(timeout: 8) {
            (try? await self.driver.evaluateJavaScript(
                "document.getElementById('b')?.textContent || ''", in: web) as? String) == "Add to Aere"
        }
        XCTAssertTrue(buttonText, "B's button should return to Add to Aere, not Try Again")
    }

    /// `checkForUpdatesAll()` must record its summary and clear `isCheckingForUpdates` before its final
    /// `didChangeNotification`, so an open Extensions card updates to the final summary instead of staying on
    /// "Checking for updates…".
    func testCheckForUpdatesAllUpdatesCardStatusAfterFinishing() async throws {
        let scratch = try makeScratchDirectory("check-all-status")
        defer { try? FileManager.default.removeItem(at: scratch) }

        _ = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try self.browser
        let window = try mainWindow(of: browser)
        let manager = try extensionManager
        let profileID = browser.currentSpace.profileID

        let key = CRXFixtureWriter.Key.newECDSA()
        let crxID = key.extensionID
        let v1 = CRXFixtureWriter.make(
            zip: try su_zipData(in: scratch, files: su_extensionFiles(name: "All Status", version: "1.0",
                                                                     markerKey: "allStatus", markerValue: "1.0")),
            signers: [key]
        )
        fixtureServer.registerRoute("/check-all/v1.crx") { _ in
            .init(contentType: "application/x-chrome-extension", body: v1)
        }
        fixtureServer.registerRoute("/check-all/omaha") { _ in
            let xml = """
            <?xml version="1.0" encoding="UTF-8"?>
            <gupdate><app appid="\(crxID)"><updatecheck status="noupdate" /></app></gupdate>
            """
            return .init(contentType: "application/xml", body: Data(xml.utf8))
        }
        manager.storeDownloadTemplate = fixtureURL("/check-all/v1.crx").absoluteString + "?id=%s"
        manager.omahaUpdateTemplate = fixtureURL("/check-all/omaha").absoluteString

        manager.installFromStore(crxID, profileID: profileID, presenter: browser)
        await answerExtensionPermission(allow: true, in: window)
        try await waitForExtensionsIdle()

        try runCommand("extensions", in: browser)
        let cardUp = await waitUntil(timeout: 5) {
            self.driver.findView(identifier: "aere.extensionsManager", in: window) != nil
        }
        XCTAssertTrue(cardUp)

        var lastNotifiedState: (checking: Bool, idle: Bool, summary: String?)?
        let token = NotificationCenter.default.addObserver(
            forName: ExtensionManager.didChangeNotification,
            object: manager,
            queue: .main
        ) { _ in
            MainActor.assumeIsolated {
                lastNotifiedState = (manager.updater.isCheckingForUpdates, manager.isIdle,
                                     manager.updater.lastUpdateCheckSummary)
            }
        }
        defer { NotificationCenter.default.removeObserver(token) }

        let result = await manager.updater.checkForUpdatesAll()
        XCTAssertEqual(result, .init(checkedCount: 1, updatedCount: 0, failedCount: 0))
        XCTAssertEqual(lastNotifiedState?.checking, false, "Final didChangeNotification must see checking == false")
        XCTAssertEqual(lastNotifiedState?.idle, true, "Final didChangeNotification must see manager.isIdle")
        XCTAssertEqual(lastNotifiedState?.summary, "All extensions are up to date.")
        XCTAssertEqual(driver.elementLabel(identifier: "aere.extensionUpdateStatus", in: window),
                       "All extensions are up to date.")
        try await waitForExtensionsIdle()
    }
}
