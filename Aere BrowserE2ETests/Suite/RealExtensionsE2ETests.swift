@testable import Aere_Browser
import AppKit
import Foundation
import WebKit
import XCTest

/// (2026-12-08) Real store QA for web extensions. **Opt-in, public stores only.**
///
///     TEST_RUNNER_AERE_REAL_EXTENSIONS=1 tools/e2e.sh --slot 4 --wait \
///         -only-testing:"Aere BrowserE2ETests/RealExtensionsE2ETests"
///
/// Without `AERE_REAL_EXTENSIONS=1` every test skips, so the default suite never touches the internet.
///
/// The fixture tests of `ExtensionsE2ETests` point the store templates at a loopback server; under the XCTest
/// host the real templates are nil. These tests switch the REAL templates (`ChromeWebStore.downloadTemplate`,
/// `ChromeWebStore.updateCheckTemplate`, `FirefoxAMOStore.metadataTemplate`) on for the test session only and
/// run popular public extensions through `ExtensionManager.installFromStore`, the code behind "Add from Store" and
/// the "Add to Aere" button. They then prove the extension works in WebKit on a loopback fixture page.
/// Rules: no sign-ins, accounts, forms or cookie banners; everything lives in the session's temporary storage
/// (`.nonPersistent()` controllers, test store) and is removed at teardown. Network trouble and store refusals
/// are skips with the reason, never failures.
@MainActor
final class RealExtensionsE2ETests: AereE2ETestCase {
    static let darkReaderCWS = "eimadpbcbfnmbkopoojfekhnkhdbieeh"
    static let uBlockLiteCWS = "ddkjiahejlhfcafbddmgiahcphecmpfh"
    static let darkReaderAMOSlug = "darkreader"

    override func setUpWithError() throws {
        try super.setUpWithError()
        try XCTSkipUnless(ProcessInfo.processInfo.environment["AERE_REAL_EXTENSIONS"] == "1",
                          "Real extension-store QA is opt-in: set TEST_RUNNER_AERE_REAL_EXTENSIONS=1 (downloads public extensions)")
    }

    // MARK: Helpers

    private func useRealStores(_ manager: ExtensionManager) {
        manager.storeDownloadTemplate = ChromeWebStore.downloadTemplate
        manager.omahaUpdateTemplate = ChromeWebStore.updateCheckTemplate
        manager.amoMetadataTemplate = FirefoxAMOStore.metadataTemplate
    }

    /// Reasons that are the network's or the store's, not the app's.
    private func skipIfStoreOrNetworkProblem(_ message: String) throws {
        let markers = ["couldn't be downloaded", "answered with HTTP", "isn't available", "timed out", "offline",
                       "not connected", "Firefox Add-ons didn't return"]
        if markers.contains(where: { message.contains($0) }) {
            throw XCTSkip("Store or network problem (not an app failure): \(message)")
        }
    }

    /// Starts the real store install and waits for the permission card (or an error), answers Allow and waits for idle.
    /// Returns the record and the seconds spent from start to "installed".
    private func installFromRealStore(_ address: String, named name: String, in browser: BrowserWindowController,
                                      timeout: TimeInterval = 150) async throws -> (ExtensionRecord, Double) {
        let manager = try extensionManager
        let window = try mainWindow(of: browser)
        let started = Date()
        manager.installFromStore(address, profileID: browser.currentSpace.profileID, presenter: browser)
        let appeared = await waitUntil(timeout: timeout, pollIntervalMilliseconds: 100) {
            self.driver.findView(identifier: "aere.extensionPermissionCard", in: window) != nil
                || (manager.lastError != nil && manager.isIdle)
        }
        if driver.findView(identifier: "aere.extensionPermissionCard", in: window) == nil {
            let message = manager.lastError ?? "no permission card within \(Int(timeout)) s"
            try skipIfStoreOrNetworkProblem(message)
            XCTFail("Installing \(address) from the real store: \(message) (appeared: \(appeared))")
            throw XCTSkip("install failed, see the failure above")
        }
        XCTAssertTrue(driver.pressElement(identifier: "aere.extensionPermissionAllow", in: window))
        let idle = await waitUntil(timeout: 90) { manager.isIdle }
        XCTAssertTrue(idle, "The install finishes")
        browser.dismissOverlay()
        let record = try extensionRecord(named: name)
        return (record, Date().timeIntervalSince(started))
    }

    /// A page with a white background and black text, loaded from the loopback fixture server.
    private func registerColourPage() {
        fixtureServer.registerRoute("/real-ext/colours") { _ in
            .html("""
            <!doctype html><html><head><meta charset="utf-8"><title>Real Extension Colours</title></head>
            <body style="background:#ffffff;color:#000000;margin:20px"><h1>Real extension colours</h1>
            <p id="p" style="color:#000000">Plain black text on white.</p></body></html>
            """)
        }
    }

    private func bodyBackground(in web: WKWebView) async -> String {
        (try? await driver.evaluateJavaScript("getComputedStyle(document.body).backgroundColor", in: web) as? String) ?? ""
    }

    /// Presses a site-access card's Always when one shows up while we wait (WebKit asks per site).
    private func answerSiteAccessIfShown(in window: NSWindow) {
        if driver.findView(identifier: "aere.extensionSiteAccessCard", in: window) != nil {
            _ = driver.pressElement(identifier: "aere.extensionSiteAccessAlways", in: window)
        }
    }

    /// Reloads `tab` until `condition` holds (a content script that only starts after the grant runs on the next load).
    private func reloadUntil(_ tab: BrowserTabHandle, in window: NSWindow, attempts: Int = 4, perAttempt: TimeInterval = 6,
                             condition: () async -> Bool) async throws -> Bool {
        for attempt in 0..<attempts {
            if attempt > 0 {
                tab.reload()
                _ = await waitForLoad(of: tab, timeout: 15)
            }
            let end = Date().addingTimeInterval(perAttempt)
            while Date() < end {
                answerSiteAccessIfShown(in: window)
                if await condition() { return true }
                try await Task.sleep(for: .milliseconds(200))
            }
        }
        return await condition()
    }

    private func isDark(_ cssColour: String) -> Bool {
        // "rgb(r, g, b)" or "rgba(r, g, b, a)"
        let numbers = cssColour.split(whereSeparator: { !"0123456789.".contains($0) }).compactMap { Double($0) }
        guard numbers.count >= 3 else { return false }
        return (numbers[0] + numbers[1] + numbers[2]) / 3 < 110
    }

    /// Forces the record's stored version, so the real updater has something to upgrade (or must refuse to downgrade).
    private func setStoredVersion(_ id: UUID, _ version: String) {
        AereAppController.shared.workspace?.extensions.updateMetadata(id, version: version)
    }

    /// Shared updater proof for one store: current → no update; old → upgraded in place to the store's version;
    /// newer than the store → never downgraded.
    private func proveRealUpdater(for record: ExtensionRecord, expectedStoreVersion: String?, in manager: ExtensionManager,
                                  label: String) async throws {
        let profileID = record.profileID
        let storeVersion = record.version
        let originalDirectory = record.directory

        // 1. Current version → checked, nothing updated, nothing failed.
        var started = Date()
        var result = await manager.updater.checkForUpdates(profileID: profileID)
        print("REAL-EXT \(label) updater current: checked \(result.checkedCount) updated \(result.updatedCount) "
              + "failed \(result.failedCount) in \(String(format: "%.1f", Date().timeIntervalSince(started))) s: "
              + "\(manager.updater.lastUpdateCheckSummary ?? "-")")
        if result.failedCount > 0, let error = manager.updater.lastError { try skipIfStoreOrNetworkProblem(error) }
        XCTAssertEqual(result.checkedCount, 1, "\(label): the store extension is checked")
        XCTAssertEqual(result.failedCount, 0, "\(label): the answer parses (\(manager.updater.lastError ?? "-"))")
        XCTAssertEqual(result.updatedCount, 0, "\(label): already current")
        XCTAssertEqual(AereAppController.shared.workspace?.extensions.record(record.id)?.version, storeVersion)

        // 2. An older stored version → upgraded in place to the store's version, same record, same folder.
        setStoredVersion(record.id, "0.0.1")
        started = Date()
        result = await manager.updater.checkForUpdates(profileID: profileID)
        print("REAL-EXT \(label) updater old→new: checked \(result.checkedCount) updated \(result.updatedCount) "
              + "failed \(result.failedCount) in \(String(format: "%.1f", Date().timeIntervalSince(started))) s")
        if result.failedCount > 0, let error = manager.updater.lastError { try skipIfStoreOrNetworkProblem(error) }
        XCTAssertEqual(result.updatedCount, 1, "\(label): the old version is upgraded (\(manager.updater.lastError ?? "-"))")
        let upgraded = try XCTUnwrap(AereAppController.shared.workspace?.extensions.record(record.id))
        XCTAssertEqual(upgraded.version, storeVersion, "\(label): the store's version again")
        XCTAssertEqual(upgraded.directory, originalDirectory, "\(label): swapped in place")
        XCTAssertTrue(manager.isLoaded(record.id), "\(label): reloaded after the swap")

        // 3. A version newer than the store's → never downgraded.
        setStoredVersion(record.id, "99.0.0")
        result = await manager.updater.checkForUpdates(profileID: profileID)
        XCTAssertEqual(result.updatedCount, 0, "\(label): no downgrade")
        XCTAssertEqual(result.failedCount, 0)
        XCTAssertEqual(AereAppController.shared.workspace?.extensions.record(record.id)?.version, "99.0.0")
        if let expectedStoreVersion { XCTAssertEqual(storeVersion, expectedStoreVersion) }
    }

    // MARK: Tests

    /// Dark Reader from the Chrome Web Store: real download, CRX3 verified, loaded, background runs, and its content
    /// script darkens a loopback page; then the real Omaha updater.
    func testDarkReaderFromTheChromeWebStoreRunsAndUpdates() async throws {
        let browser = try self.browser
        let window = try mainWindow(of: browser)
        let manager = try extensionManager
        useRealStores(manager)
        registerColourPage()
        let blocking = AereAppController.shared.workspace?.contentBlocking
        blocking?.setEnabled(false, inSpace: browser.currentSpace.id)

        // The package itself: signed, and signed as this id.
        let packageURL = try XCTUnwrap(ChromeWebStore.downloadURL(for: Self.darkReaderCWS, template: ChromeWebStore.downloadTemplate))
        let package: Data
        do { package = try await ExtensionStoreDownload.fetch(packageURL) } catch {
            try skipIfStoreOrNetworkProblem(error.localizedDescription)
            throw error
        }
        let verified = try CRXVerifier.verify(package, expectedID: Self.darkReaderCWS)
        XCTAssertEqual(verified.extensionID, Self.darkReaderCWS)
        print("REAL-EXT cws dark-reader crx \(package.count) bytes, crx_id verified")

        // Baseline: a white page.
        let tab = try await openTabAndWait(fixtureURL("/real-ext/colours"))
        let web = try webView(of: tab)
        let before = await bodyBackground(in: web)
        XCTAssertFalse(isDark(before), "Baseline background is light: \(before)")

        let (record, seconds) = try await installFromRealStore(
            "https://chromewebstore.google.com/detail/dark-reader/\(Self.darkReaderCWS)", named: "Dark Reader", in: browser)
        print("REAL-EXT cws dark-reader installed v\(record.version) in \(String(format: "%.1f", seconds)) s; "
              + "granted \(record.grantedPermissions.count) permissions, \(record.grantedMatchPatterns.count) patterns; "
              + "updateURL \(record.updateURL ?? "nil")")
        XCTAssertEqual(record.crxID, Self.darkReaderCWS)
        XCTAssertEqual(record.sourceStore, "cws")
        XCTAssertFalse(record.version.isEmpty)
        XCTAssertTrue(manager.isLoaded(record.id), "Loaded into the WKWebExtensionController")
        XCTAssertEqual(manager.storeDownloadURLs.first, packageURL)
        XCTAssertNil(manager.lastError, manager.lastError ?? "")

        let darkened = try await reloadUntil(tab, in: window) { self.isDark(await self.bodyBackground(in: web)) }
        let after = await bodyBackground(in: web)
        print("REAL-EXT cws dark-reader page background \(before) -> \(after)")
        XCTAssertTrue(darkened, "Dark Reader's content script (fed by its background) changed the page colours: \(after)")
        let sheets = (try? await driver.evaluateJavaScript(
            "document.querySelectorAll('style.darkreader').length", in: web) as? Int) ?? 0
        print("REAL-EXT cws dark-reader style.darkreader elements: \(sheets)")
        saveSnapshot(window: window, "real-ext-darkreader-cws")

        try await proveRealUpdater(for: record, expectedStoreVersion: nil, in: manager, label: "cws-dark-reader")
    }

    /// uBlock Origin Lite from the Chrome Web Store: installs, its declarativeNetRequest rules load, and an ad-host
    /// script request from a loopback page that loaded before the install is blocked after it.
    func testUBlockOriginLiteFromTheChromeWebStoreBlocksAnAdRequest() async throws {
        let browser = try self.browser
        let window = try mainWindow(of: browser)
        let manager = try extensionManager
        useRealStores(manager)
        // Aere's own blocker would also stop the request; switch it off so only the extension is being tested.
        AereAppController.shared.workspace?.contentBlocking.setEnabled(false, inSpace: browser.currentSpace.id)
        let adURL = "https://pagead2.googlesyndication.com/pagead/js/adsbygoogle.js"
        fixtureServer.registerRoute("/real-ext/ad") { _ in
            .html("""
            <!doctype html><html><head><meta charset="utf-8"><title>Real Extension Ad</title></head>
            <body><p>ad test</p>
            <script>
              window.__adResult = 'pending';
              const s = document.createElement('script');
              s.src = '\(adURL)?cb=' + Date.now();
              s.onload = () => { window.__adResult = 'loaded'; };
              s.onerror = () => { window.__adResult = 'blocked-or-failed'; };
              document.head.appendChild(s);
            </script></body></html>
            """)
        }
        func adResult(_ web: WKWebView) async -> String {
            let settled = await waitUntilAsync(timeout: 20) {
                ((try? await self.driver.evaluateJavaScript("window.__adResult", in: web) as? String) ?? "pending") != "pending"
            }
            _ = settled
            return (try? await driver.evaluateJavaScript("window.__adResult", in: web) as? String) ?? "unknown"
        }

        // Baseline: nothing blocks the ad host, so the script loads. If it doesn't, the network is the problem.
        let tab = try await openTabAndWait(fixtureURL("/real-ext/ad"))
        let web = try webView(of: tab)
        let baseline = await adResult(web)
        guard baseline == "loaded" else {
            throw XCTSkip("The ad host script didn't load before the install (\(baseline)): offline, or blocked by something else on this Mac")
        }

        let (record, seconds) = try await installFromRealStore(
            "https://chromewebstore.google.com/detail/ublock-origin-lite/\(Self.uBlockLiteCWS)",
            named: "uBlock Origin Lite", in: browser, timeout: 240)
        print("REAL-EXT cws ublock-lite installed v\(record.version) in \(String(format: "%.1f", seconds)) s; "
              + "granted \(record.grantedPermissions) patterns \(record.grantedMatchPatterns)")
        XCTAssertEqual(record.crxID, Self.uBlockLiteCWS)
        XCTAssertEqual(record.sourceStore, "cws")
        XCTAssertTrue(manager.isLoaded(record.id))
        XCTAssertNil(manager.lastError, manager.lastError ?? "")

        // The rules need a moment to be compiled and attached; reload until the ad script is refused.
        var result = "loaded"
        let started = Date()
        for attempt in 0..<6 {
            answerSiteAccessIfShown(in: window)
            tab.reload()
            _ = await waitForLoad(of: tab, timeout: 15)
            result = await adResult(web)
            if result != "loaded" { break }
            print("REAL-EXT cws ublock-lite attempt \(attempt): still loaded")
            try await Task.sleep(for: .seconds(2))
        }
        print("REAL-EXT cws ublock-lite ad request: \(baseline) -> \(result) after \(String(format: "%.1f", Date().timeIntervalSince(started))) s")
        XCTAssertEqual(result, "blocked-or-failed", "uBlock Origin Lite's declarativeNetRequest rules blocked the ad host")
        saveSnapshot(window: window, "real-ext-ublock-lite")
    }

    /// The real store pages: the isolated-world script must find the REAL install button (CWS and AMO), rewrite it to
    /// "Add to Aere", and a DOM click on it installs through the same path (permission card included).
    func testAddToAereButtonOnTheRealStorePages() async throws {
        let browser = try self.browser
        let window = try mainWindow(of: browser)
        let manager = try extensionManager
        useRealStores(manager)
        AereAppController.shared.workspace?.contentBlocking.setEnabled(false, inSpace: browser.currentSpace.id)
        let probe = """
        JSON.stringify(Array.from(document.querySelectorAll('button, [role="button"], a')).filter(e => /add to|get|firefox|chrome|aere/i.test((e.textContent||'').trim()) && (e.textContent||'').trim().length < 60).slice(0, 12).map(e => ({tag: e.tagName, text: (e.textContent||'').trim(), cls: (e.className||'').toString().slice(0, 60), disabled: !!e.disabled, key: e.dataset ? (e.dataset.aereStoreKey||'') : ''})))
        """
        let pages: [(label: String, url: String, name: String, record: (String) -> Bool)] = [
            ("cws", "https://chromewebstore.google.com/detail/dark-reader/\(Self.darkReaderCWS)", "Dark Reader",
             { $0 == "cws" }),
            ("amo", "https://addons.mozilla.org/en-US/firefox/addon/\(Self.darkReaderAMOSlug)/", "Dark Reader",
             { $0 == "amo" }),
        ]
        for page in pages {
            let tab = browser.openTab(url: try XCTUnwrap(URL(string: page.url)))
            let web = try webView(of: tab)
            _ = await waitUntil(timeout: 45) { !tab.state.isLoading && tab.state.url != nil && !tab.state.title.isEmpty }
            if let failure = tab.state.navigationFailure {
                throw XCTSkip("\(page.url) didn't load: \(failure.title)")
            }
            let patched = await waitUntilAsync(timeout: 30) {
                ((try? await self.driver.evaluateJavaScript("document.querySelector('[data-aere-store-target]') ? document.querySelector('[data-aere-store-target]').textContent : ''", in: web) as? String) ?? "") == "Add to Aere"
            }
            let dom = (try? await self.driver.evaluateJavaScript(probe, in: web) as? String) ?? "?"
            print("REAL-EXT \(page.label) page title '\(tab.state.title)' patched \(patched) buttons \(dom)")
            guard patched else {
                XCTFail("\(page.label): the real store page's install button was not rewritten to Add to Aere; buttons: \(dom)")
                continue
            }
            let enabled = (try? await self.driver.evaluateJavaScript("!document.querySelector('[data-aere-store-target]').disabled", in: web) as? Bool) ?? false
            XCTAssertTrue(enabled, "\(page.label): the button is clickable")
            // A scripted click must not install; a real one (below) does.
            _ = try await driver.evaluateJavaScript("document.querySelector('[data-aere-store-target]').click(); 0", in: web)
            try await Task.sleep(for: .milliseconds(500))
            XCTAssertNil(driver.findView(identifier: "aere.extensionPermissionCard", in: window), "\(page.label): a scripted click installs nothing")
            let clicked = try await clickElement("[data-aere-store-target]", in: web)
            XCTAssertTrue(clicked, "\(page.label): real click")
            let card = await waitUntil(timeout: 90) {
                self.driver.findView(identifier: "aere.extensionPermissionCard", in: window) != nil
            }
            XCTAssertTrue(card, "\(page.label): clicking Add to Aere opens the permission card (\(manager.lastError ?? "-"))")
            if card {
                XCTAssertTrue(driver.pressElement(identifier: "aere.extensionPermissionDeny", in: window))
                _ = await waitUntil(timeout: 20) { manager.isIdle }
                browser.dismissOverlay()
            }
            // Denying the permissions still installs the extension (with them denied); remove it for the next page.
            let installed = AereAppController.shared.workspace?.extensions.records ?? []
            XCTAssertEqual(installed.count, 1, "\(page.label): exactly the clicked extension was installed")
            XCTAssertTrue(page.record(installed.first?.sourceStore ?? ""), "\(page.label): installed from its own store")
            XCTAssertEqual(installed.first?.crxID, page.label == "cws" ? Self.darkReaderCWS : Self.darkReaderAMOSlug)
            installed.forEach { AereAppController.shared.workspace?.extensions.remove($0.id) }
            try await waitForExtensionsIdle()
        }
    }

    /// Dark Reader from Firefox Add-ons (.xpi): metadata API, signed package, install, loaded, colours change; AMO updater.
    func testDarkReaderFromFirefoxAddOnsRunsAndUpdates() async throws {
        let browser = try self.browser
        let window = try mainWindow(of: browser)
        let manager = try extensionManager
        useRealStores(manager)
        registerColourPage()
        AereAppController.shared.workspace?.contentBlocking.setEnabled(false, inSpace: browser.currentSpace.id)

        // The metadata answer as the real API sends it.
        let metadataURL = try XCTUnwrap(FirefoxAMOStore.metadataURL(for: Self.darkReaderAMOSlug,
                                                                    template: FirefoxAMOStore.metadataTemplate))
        let metadata: FirefoxAMOStore.AddonMetadata
        do {
            let data = try await ExtensionStoreDownload.fetch(metadataURL)
            metadata = try FirefoxAMOStore.parseAddonMetadata(data, relativeTo: metadataURL)
        } catch {
            try skipIfStoreOrNetworkProblem(error.localizedDescription)
            throw error
        }
        print("REAL-EXT amo dark-reader metadata: v\(metadata.version) \(metadata.xpiURL.absoluteString)")
        XCTAssertFalse(metadata.version.isEmpty)
        XCTAssertEqual(metadata.xpiURL.pathExtension, "xpi")

        let tab = try await openTabAndWait(fixtureURL("/real-ext/colours"))
        let web = try webView(of: tab)
        let before = await bodyBackground(in: web)
        XCTAssertFalse(isDark(before), "Baseline background is light: \(before)")

        let (record, seconds) = try await installFromRealStore(
            "https://addons.mozilla.org/en-US/firefox/addon/\(Self.darkReaderAMOSlug)/", named: "Dark Reader", in: browser)
        print("REAL-EXT amo dark-reader installed v\(record.version) in \(String(format: "%.1f", seconds)) s; "
              + "granted \(record.grantedPermissions.count) permissions, \(record.grantedMatchPatterns.count) patterns")
        XCTAssertEqual(record.crxID, Self.darkReaderAMOSlug)
        XCTAssertEqual(record.sourceStore, "amo")
        XCTAssertEqual(record.version, metadata.version, "The installed version is the one the API announced")
        XCTAssertTrue(manager.isLoaded(record.id))
        XCTAssertNil(manager.lastError, manager.lastError ?? "")

        let darkened = try await reloadUntil(tab, in: window) { self.isDark(await self.bodyBackground(in: web)) }
        let after = await bodyBackground(in: web)
        print("REAL-EXT amo dark-reader page background \(before) -> \(after)")
        XCTAssertTrue(darkened, "The .xpi's content script changed the page colours: \(after)")
        saveSnapshot(window: window, "real-ext-darkreader-amo")

        try await proveRealUpdater(for: record, expectedStoreVersion: metadata.version, in: manager, label: "amo-dark-reader")
    }
}
