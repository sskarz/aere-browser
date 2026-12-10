@testable import Aere_Browser
import AppKit
import Foundation
import WebKit
import XCTest

extension ContentBlockingE2ETests {
    func testDefaultSourcesCatalogDefaultOnPolicyAndCadence() async throws {
        // 1. Default runtime source catalog (never bundled, HTTPS only, 5 default-on + 2 optional).
        let sources = FilterListManager.defaultSources
        XCTAssertEqual(sources.map(\.id), [
            "ublock-filters",
            "ublock-quick-fixes",
            "easylist",
            "easyprivacy",
            "peter-lowe",
            "adguard-base",
            "fanboy-annoyances",
        ])
        XCTAssertTrue(sources.allSatisfy { $0.url.scheme?.lowercased() == "https" })
        XCTAssertEqual(sources.filter(\.enabledByDefault).map(\.id), [
            "ublock-filters",
            "ublock-quick-fixes",
            "easylist",
            "easyprivacy",
            "peter-lowe",
        ])
        XCTAssertEqual(sources.filter { !$0.enabledByDefault }.map(\.id), [
            "adguard-base",
            "fanboy-annoyances",
        ])
        let quickFixes = try XCTUnwrap(sources.first { $0.id == "ublock-quick-fixes" })
        XCTAssertEqual(quickFixes.updateInterval, 24 * 60 * 60)

        // 2. Default-ON in real app, default-OFF under XCTest host, explicit "0" opt-out persists.
        XCTAssertTrue(ContentBlockingSettings(meta: [:], store: nil, isXCTestHost: false).filterListsEnabled)
        XCTAssertFalse(ContentBlockingSettings(meta: [:], store: nil, isXCTestHost: true).filterListsEnabled)
        XCTAssertFalse(ContentBlockingSettings(
            meta: [ContentBlockingSettings.filterListsKey: "0"],
            store: nil,
            isXCTestHost: false
        ).filterListsEnabled)

        let storageID = UUID()
        _ = relaunchSession(storageID: storageID)
        let store = try XCTUnwrap(app.store)
        try workspace.contentBlocking.setFilterListsEnabled(true)
        XCTAssertTrue(try workspace.contentBlocking.filterListsEnabled)
        try workspace.contentBlocking.setFilterListsEnabled(false)
        XCTAssertFalse(try workspace.contentBlocking.filterListsEnabled)
        store.flush()

        _ = relaunchSession(storageID: storageID)
        let dbURL = app.launchOptions.databaseURL
        let opened = await AereStore.openRecovering(at: dbURL)
        let persistedMeta = opened.snapshot.meta
        XCTAssertEqual(persistedMeta[ContentBlockingSettings.filterListsKey], "0")
        XCTAssertFalse(ContentBlockingSettings(meta: persistedMeta, store: nil, isXCTestHost: false).filterListsEnabled)

        // 3. Per-source 24h vs weekly refresh cadence.
        try resetBlockListServers()
        registerLists()
        serve(list1, Self.easyListV1, etag: "\"qf1\"", lastModified: nil)
        serve(list2, Self.easyPrivacy, etag: "\"el1\"", lastModified: nil)

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("aere-cadence-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let cadenceSettings = ContentBlockingSettings(meta: [:], store: nil, isXCTestHost: false)
        let dailySource = FilterListManager.Source(
            id: "ublock-quick-fixes",
            name: "uBlock Quick Fixes",
            url: fixtureURL("/abp/easylist.txt"),
            updateInterval: 24 * 60 * 60,
            enabledByDefault: true
        )
        let weeklySource = FilterListManager.Source(
            id: "easylist",
            name: "EasyList",
            url: fixtureURL("/abp/easyprivacy.txt"),
            updateInterval: nil,
            enabledByDefault: true
        )
        let cadenceManager = FilterListManager(
            sources: [dailySource, weeklySource],
            updateInterval: FilterListManager.defaultUpdateInterval,
            directory: tempDir,
            settings: cadenceSettings
        )
        defer { cadenceManager.shutDown() }

        XCTAssertEqual(cadenceManager.effectiveUpdateInterval(for: dailySource), 24 * 60 * 60)
        XCTAssertEqual(cadenceManager.effectiveUpdateInterval(for: weeklySource), FilterListManager.defaultUpdateInterval)

        cadenceManager.setEnabled(true)
        let fetched = await waitUntil(timeout: 10) {
            cadenceManager.states[dailySource.url.absoluteString]?.fetchedAt != nil
                && cadenceManager.states[weeklySource.url.absoluteString]?.fetchedAt != nil
        }
        XCTAssertTrue(fetched, "Both cadence fixture lists fetch cleanly")

        let fetchedAt = try XCTUnwrap(cadenceManager.states[dailySource.url.absoluteString]?.fetchedAt)
        XCTAssertFalse(cadenceManager.isSourceDueForUpdate(dailySource, now: fetchedAt.addingTimeInterval(12 * 3600)))
        XCTAssertTrue(cadenceManager.isSourceDueForUpdate(dailySource, now: fetchedAt.addingTimeInterval(25 * 3600)))
        XCTAssertFalse(cadenceManager.isSourceDueForUpdate(weeklySource, now: fetchedAt.addingTimeInterval(25 * 3600)))
        XCTAssertTrue(cadenceManager.isSourceDueForUpdate(weeklySource, now: fetchedAt.addingTimeInterval(8 * 24 * 3600)))

        // When updateInterval is overridden below defaultUpdateInterval (e.g. test flag), it overrides 24h too.
        let testCadenceManager = FilterListManager(
            sources: [dailySource, weeklySource],
            updateInterval: 1,
            directory: tempDir,
            settings: cadenceSettings
        )
        defer { testCadenceManager.shutDown() }
        XCTAssertEqual(testCadenceManager.effectiveUpdateInterval(for: dailySource), 1)
        XCTAssertEqual(testCadenceManager.effectiveUpdateInterval(for: weeklySource), 1)
    }

    func testPerListTogglesAndCustomSubscriptionManagementViaCardUI() async throws {
        try resetBlockListServers()
        registerLists()
        serve(list1, Self.easyListV1, etag: "\"v1\"", lastModified: nil)
        serve(list2, Self.easyPrivacy, etag: "\"p1\"", lastModified: nil)

        let customListBody = """
        [Adblock Plus 2.0]
        ! Title: Custom Fixture List
        /bl/custom-sub-banner.png
        127.0.0.1##+js(set, __customSubRan, 1)
        127.0.0.1#?#div:has-text(custom-ad-marker)
        ||127.0.0.1^$removeparam=utm_custom
        """
        fixtureServer.registerRoute("/abp/custom-sub.txt") { _ in
            .init(statusCode: 200, statusText: "OK", contentType: "text/plain; charset=utf-8", body: Data(customListBody.utf8))
        }
        fixtureServer.registerRoute("/abp/redirect-evil") { _ in
            .init(
                statusCode: 302,
                statusText: "Found",
                contentType: "text/plain",
                headers: ["Location": "http://example.com/evil.txt"],
                body: Data()
            )
        }
        fixtureServer.registerRoute("/bl/custom-sub-banner.png") { _ in
            .init(contentType: "image/png", body: IconBytes.png(side: 4, color: .systemRed))
        }
        fixtureServer.registerRoute("/bl/custom-sub-page") { _ in
            .html("""
            <!doctype html>
            <html><head><meta charset="utf-8"><title>Custom Sub Page</title></head>
            <body>
              <div id="ext-ad">custom-ad-marker</div>
              <div id="results">PENDING</div>
              <div id="load-token"></div>
              <script>
                document.getElementById('load-token').textContent = String(Date.now()) + Math.random();
                (async () => {
                  const res = {};
                  res.url = location.href;
                  res.scriptletRan = window.__customSubRan === 1;
                  const imgStatus = await new Promise((resolve) => {
                    const img = document.createElement('img');
                    img.onload = () => resolve('loaded');
                    img.onerror = () => resolve('blocked');
                    img.src = '/bl/custom-sub-banner.png?t=' + Date.now();
                    document.body.appendChild(img);
                  });
                  res.banner = imgStatus;
                  await new Promise((r) => setTimeout(r, 80));
                  res.extDisplay = getComputedStyle(document.getElementById('ext-ad')).display;
                  document.getElementById('results').textContent = JSON.stringify(res);
                  document.title = 'Custom Sub Done';
                })();
              </script>
            </body></html>
            """)
        }

        // Register /bl/page routes used below.
        let png = IconBytes.png(side: 4, color: .systemGreen)
        for path in ["/bl/block-image.png", "/bl/privacy-pixel.png", "/bl/tp.png", "/bl/control.png",
                     "/bl/typed-b.png", "/bl/sep/x.png", "/bl/sepx.png", "/bl/domain-only.png",
                     "/bl/v2-only.png", "/bl/huge-last.png"] {
            fixtureServer.registerRoute(path) { _ in .init(contentType: "image/png", body: png) }
        }
        fixtureServer.registerRoute("/bl/typed-a.js") { _ in
            .init(contentType: "text/javascript", body: Data("window.typedA = 1;".utf8))
        }
        let primary = fixtureURL("").absoluteString
        let secondary = fixtureURL("", secondary: true).absoluteString
        fixtureServer.registerRoute("/bl/page") { request in
            let other = request.origin == .primary ? secondary : primary
            return .html("""
            <!doctype html>
            <html><head><meta charset="utf-8"><title>Filter Page</title></head>
            <body>
              <div class="abp-generic-ad">generic</div>
              <div class="abp-scoped-ad">scoped</div>
              <div class="abp-unhidden">unhidden</div>
              <div id="results">PENDING</div>
              <div id="load-token"></div>
              <script>
                document.getElementById('load-token').textContent = String(Date.now()) + Math.random();
                const bust = 't=' + Date.now() + Math.random();
                const checks = [
                  ['image', 'img', '/bl/block-image.png'],
                  ['privacy', 'img', '/bl/privacy-pixel.png'],
                  ['thirdParty', 'img', '\(other)/bl/tp.png'],
                  ['control', 'img', '/bl/control.png'],
                ];
                const results = {};
                Promise.all(checks.map(([name, tag, url]) => new Promise((resolve) => {
                  const el = document.createElement(tag);
                  el.onload = () => { results[name] = 'loaded'; resolve(); };
                  el.onerror = () => { results[name] = 'blocked'; resolve(); };
                  el.src = url + (url.includes('?') ? '&' : '?') + bust;
                  document.body.appendChild(el);
                }))).then(() => {
                  setTimeout(() => {
                    document.getElementById('results').textContent = JSON.stringify(results);
                    document.title = 'Filter Page Done';
                  }, 50);
                });
              </script>
            </body></html>
            """)
        }

        // Scheme safety checks for FilterListManager.fetch and production URL validation.
        let nonLoopbackResult = await FilterListManager.fetch(URL(string: "http://example.com/list.txt")!, etag: nil, lastModified: nil)
        if case .failure(let reason) = nonLoopbackResult {
            XCTAssertEqual(reason, "refused")
        } else {
            XCTFail("Non-loopback HTTP fetch must be refused")
        }
        let fileFetchResult = await FilterListManager.fetch(URL(string: "file:///etc/passwd")!, etag: nil, lastModified: nil)
        if case .failure(let reason) = fileFetchResult {
            XCTAssertEqual(reason, "refused")
        } else {
            XCTFail("file:// fetch must be refused")
        }
        let redirectEvilResult = await FilterListManager.fetch(fixtureURL("/abp/redirect-evil"), etag: nil, lastModified: nil)
        if case .failure(let reason) = redirectEvilResult {
            XCTAssertEqual(reason, "refused")
        } else {
            XCTFail("Redirect to non-loopback HTTP must be refused")
        }
        if case .failure(let err) = ContentBlockingSettings.validateCustomListURL(
            "http://127.0.0.1:8080/list.txt",
            existingURLs: [],
            allowLoopbackHTTP: false
        ) {
            XCTAssertEqual(err, .unsupportedScheme)
        } else {
            XCTFail("Production validator must reject http://127.0.0.1")
        }
        if case .failure(let err) = ContentBlockingSettings.validateCustomListURL(
            "HTTPS://EASYLIST.TO/easylist/easylist.txt",
            existingURLs: FilterListManager.defaultSources.map(\.url),
            allowLoopbackHTTP: false
        ) {
            XCTAssertEqual(err, .duplicate)
        } else {
            XCTFail("Validator must reject case-insensitive scheme/host duplicate against default sources")
        }

        let storageID = UUID()
        let blocklistArg = "--blocklist-urls=" + [fixtureURL("/abp/easylist.txt"), fixtureURL("/abp/easyprivacy.txt")]
            .map(\.absoluteString)
            .joined(separator: ",")
        var window = relaunchSession(storageID: storageID, arguments: ["-AppleInterfaceStyle", "Light", blocklistArg])
        var currentServices = try self.services()
        var currentBrowser = try self.browser
        var manager = currentServices.filterLists

        // Turn filter lists on and verify starter/runtime summary updates.
        try runCommand("content blocking", in: currentBrowser)
        let runtimeStatus = try XCTUnwrap(
            driver.findView(identifier: "aere.contentBlockerRuntimeStatus", in: window) as? NSTextField
        )
        XCTAssertEqual(runtimeStatus.stringValue, "Starter protection active")

        XCTAssertTrue(driver.pressElement(identifier: "aere.contentBlockerFilterListsToggle", in: window))
        let initiallyActive = await waitForActiveLists(currentServices)
        XCTAssertTrue(initiallyActive)
        XCTAssertTrue(runtimeStatus.stringValue.contains("2 lists active"), runtimeStatus.stringValue)
        XCTAssertTrue(runtimeStatus.stringValue.contains("1 scriptlet"), runtimeStatus.stringValue)
        XCTAssertTrue(runtimeStatus.stringValue.contains("2 extended CSS"), runtimeStatus.stringValue)

        let list1ID = fixtureURL("/abp/easylist.txt").absoluteString
        let list2ID = fixtureURL("/abp/easyprivacy.txt").absoluteString
        XCTAssertTrue(try toggle("aere.contentBlockerListToggle.\(list1ID)", in: window).isOn)
        XCTAssertTrue(try toggle("aere.contentBlockerListToggle.\(list2ID)", in: window).isOn)
        currentBrowser.dismissOverlay()

        let blTab = currentBrowser.openTab(url: fixtureURL("/bl/page"))
        let blDone1 = await waitUntil(timeout: 10) { blTab.state.title == "Filter Page Done" && !blTab.state.isLoading }
        XCTAssertTrue(blDone1)
        var blResults = try jsonDict(try await text("#results", in: blTab))
        XCTAssertEqual(blResults["image"], "blocked")
        XCTAssertEqual(blResults["privacy"], "blocked")

        // Disable list2 (EasyPrivacy) via card UI → immediately removes its blocking rules on live reload.
        try runCommand("content blocking", in: currentBrowser)
        XCTAssertTrue(driver.pressElement(identifier: "aere.contentBlockerListToggle.\(list2ID)", in: window))
        XCTAssertFalse(try toggle("aere.contentBlockerListToggle.\(list2ID)", in: window).isOn)
        let afterDisable = await waitUntil(timeout: 10) {
            currentServices.isBlockingReady
                && manager.activeSources.map(\.id) == [list1ID]
                && currentServices.activeFilterPlanVersion == manager.planVersion
                && manager.phase == .ready
        }
        XCTAssertTrue(afterDisable)
        currentBrowser.dismissOverlay()

        blResults = try await reloadFilterPage(blTab)
        XCTAssertEqual(blResults["image"], "blocked", "EasyList remains active")
        XCTAssertEqual(blResults["privacy"], "loaded", "Disabling EasyPrivacy immediately drops its rules")

        // Persist across relaunch, then re-enable list2.
        try XCTUnwrap(app.store).flush()
        window = relaunchSession(storageID: storageID, arguments: ["-AppleInterfaceStyle", "Light", blocklistArg])
        currentServices = try self.services()
        currentBrowser = try self.browser
        manager = currentServices.filterLists
        let relaunchedActive = await waitForActiveLists(currentServices)
        XCTAssertTrue(relaunchedActive)
        XCTAssertEqual(manager.activeSources.map(\.id), [list1ID])

        let blTab2 = currentBrowser.openTab(url: fixtureURL("/bl/page"))
        let blDone2 = await waitUntil(timeout: 10) { blTab2.state.title == "Filter Page Done" && !blTab2.state.isLoading }
        XCTAssertTrue(blDone2)
        blResults = try jsonDict(try await text("#results", in: blTab2))
        XCTAssertEqual(blResults["image"], "blocked")
        XCTAssertEqual(blResults["privacy"], "loaded", "Disabled list stays disabled across relaunch")

        try runCommand("content blocking", in: currentBrowser)
        XCTAssertFalse(try toggle("aere.contentBlockerListToggle.\(list2ID)", in: window).isOn)
        XCTAssertTrue(driver.pressElement(identifier: "aere.contentBlockerListToggle.\(list2ID)", in: window))
        XCTAssertNotEqual(manager.phase, .ready, "Toggling a list on synchronously moves phase out of .ready")
        let afterReenable = await waitUntil(timeout: 10) {
            currentServices.isBlockingReady
                && manager.activeSources.count == 2
                && manager.activeLoadedSourceCount == 2
                && currentServices.activeFilterPlanVersion == manager.planVersion
                && manager.phase == .ready
        }
        XCTAssertTrue(afterReenable)
        currentBrowser.dismissOverlay()

        blResults = try await reloadFilterPage(blTab2)
        XCTAssertEqual(blResults["privacy"], "blocked", "Re-enabling restores blocking")

        // Custom subscription URL validation via Card UI.
        try runCommand("content blocking", in: currentBrowser)
        let urlInput = try textField("aere.contentBlockerCustomListURLInput", in: window)
        for invalid in [
            "   ",
            "http://ads.example.com/list.txt",
            "file:///etc/passwd",
            "https://user:pass@example.com/list.txt",
            list1ID.replacingOccurrences(of: "http://", with: "HTTP://"),
        ] {
            driver.typeText(invalid, into: urlInput)
            XCTAssertTrue(driver.pressElement(identifier: "aere.contentBlockerCustomListAddButton", in: window))
            let message = bannerMessage("aere.contentBlockerCustomListBanner", in: window)
            XCTAssertNotNil(message, "Invalid custom URL '\(invalid)' must show validation banner")
        }

        // Valid custom subscription URL adds, fetches, compiles, runs scriptlets/ExtendedCss/$removeparam.
        let customSubURL = fixtureURL("/abp/custom-sub.txt")
        driver.typeText(customSubURL.absoluteString, into: urlInput)
        XCTAssertTrue(driver.pressElement(identifier: "aere.contentBlockerCustomListAddButton", in: window))
        XCTAssertNil(bannerMessage("aere.contentBlockerCustomListBanner", in: window))
        let customCompiled = await waitUntil(timeout: 10) {
            currentServices.isBlockingReady
                && manager.allSources.contains { $0.isCustom && $0.url == customSubURL }
                && manager.activeLoadedSourceCount == 3
                && currentServices.activeFilterPlanVersion == manager.planVersion
                && manager.phase == .ready
        }
        XCTAssertTrue(customCompiled, "Custom subscription list fetched and compiled")

        XCTAssertNotNil(driver.findView(identifier: "aere.contentBlockerCustomListRemove.0", in: window))
        XCTAssertTrue(try toggle("aere.contentBlockerListToggle.\(customSubURL.absoluteString)", in: window).isOn)
        let updatedRuntimeStatus = try XCTUnwrap(
            driver.findView(identifier: "aere.contentBlockerRuntimeStatus", in: window) as? NSTextField
        )
        XCTAssertTrue(updatedRuntimeStatus.stringValue.contains("3 lists active"), updatedRuntimeStatus.stringValue)
        XCTAssertTrue(updatedRuntimeStatus.stringValue.contains("2 scriptlets"), updatedRuntimeStatus.stringValue)
        XCTAssertTrue(updatedRuntimeStatus.stringValue.contains("3 extended CSS"), updatedRuntimeStatus.stringValue)
        XCTAssertTrue(updatedRuntimeStatus.stringValue.contains("1 param cleaner"), updatedRuntimeStatus.stringValue)
        saveSnapshot(window: window, "adblock-lists-ui-card")
        currentBrowser.dismissOverlay()

        let customPageURL = URL(string: fixtureURL("/bl/custom-sub-page").absoluteString + "?utm_custom=stripme&keep=1")!
        let customTab = currentBrowser.openTab(url: customPageURL)
        let customDone = await waitUntil(timeout: 10) { customTab.state.title == "Custom Sub Done" && !customTab.state.isLoading }
        XCTAssertTrue(customDone)
        var customRes = try jsonAnyDict(try await text("#results", in: customTab))
        XCTAssertEqual(customRes["banner"] as? String, "blocked")
        XCTAssertEqual(customRes["scriptletRan"] as? Bool, true)
        XCTAssertEqual(customRes["extDisplay"] as? String, "none")
        XCTAssertFalse((customRes["url"] as? String ?? "").contains("utm_custom"))
        XCTAssertTrue((customRes["url"] as? String ?? "").contains("keep=1"))

        let customFile = FilterListManager.textURL(
            for: FilterListManager.Source(name: "custom", url: customSubURL),
            in: manager.directory
        )
        XCTAssertTrue(FileManager.default.fileExists(atPath: customFile.path))

        // Persist custom subscription across relaunch.
        try XCTUnwrap(app.store).flush()
        window = relaunchSession(storageID: storageID, arguments: ["-AppleInterfaceStyle", "Light", blocklistArg])
        currentServices = try self.services()
        currentBrowser = try self.browser
        manager = currentServices.filterLists
        let persistedCustom = await waitUntil(timeout: 10) {
            currentServices.isBlockingReady
                && manager.allSources.contains { $0.isCustom && $0.url == customSubURL }
                && manager.activeLoadedSourceCount == 3
                && currentServices.activeFilterPlanVersion == manager.planVersion
                && manager.phase == .ready
        }
        XCTAssertTrue(persistedCustom)

        let customTab2 = currentBrowser.openTab(url: customPageURL)
        let customDone2 = await waitUntil(timeout: 10) { customTab2.state.title == "Custom Sub Done" && !customTab2.state.isLoading }
        XCTAssertTrue(customDone2)
        customRes = try jsonAnyDict(try await text("#results", in: customTab2))
        XCTAssertEqual(customRes["banner"] as? String, "blocked")
        XCTAssertEqual(customRes["scriptletRan"] as? Bool, true)

        // Remove custom subscription via card UI → deletes rules & disk file and persists removal.
        try runCommand("content blocking", in: currentBrowser)
        XCTAssertTrue(driver.pressElement(identifier: "aere.contentBlockerCustomListRemove.0", in: window))
        let removed = await waitUntil(timeout: 10) {
            currentServices.isBlockingReady
                && !manager.allSources.contains { $0.url == customSubURL }
                && manager.activeLoadedSourceCount == 2
                && currentServices.activeFilterPlanVersion == manager.planVersion
                && manager.phase == .ready
        }
        XCTAssertTrue(removed)
        XCTAssertNil(driver.findView(identifier: "aere.contentBlockerCustomListRemove.0", in: window))
        XCTAssertFalse(FileManager.default.fileExists(atPath: customFile.path), "Removed custom list file deleted from disk")
        currentBrowser.dismissOverlay()

        // Reload custom page: custom rules no longer apply.
        let token = try await loadToken(of: customTab2)
        customTab2.reload()
        let reloaded = await waitUntilAsync(timeout: 10) {
            guard customTab2.state.title == "Custom Sub Done", !customTab2.state.isLoading else { return false }
            return (try? await self.loadToken(of: customTab2)) != token
        }
        XCTAssertTrue(reloaded)
        customRes = try jsonAnyDict(try await text("#results", in: customTab2))
        XCTAssertEqual(customRes["banner"] as? String, "loaded")
        XCTAssertEqual(customRes["scriptletRan"] as? Bool, false)
        XCTAssertEqual(customRes["extDisplay"] as? String, "block")

        try XCTUnwrap(app.store).flush()
        _ = relaunchSession(storageID: storageID, arguments: ["-AppleInterfaceStyle", "Light", blocklistArg])
        currentServices = try self.services()
        manager = currentServices.filterLists
        let afterRemoveRelaunch = await waitForActiveLists(currentServices)
        XCTAssertTrue(afterRemoveRelaunch)
        XCTAssertFalse(manager.allSources.contains { $0.url == customSubURL })
    }

    private func reloadFilterPage(_ tab: BrowserTabHandle) async throws -> [String: String] {
        let token = try await loadToken(of: tab)
        tab.reload()
        let reloaded = await waitUntilAsync(timeout: 10) {
            guard tab.state.title == "Filter Page Done", !tab.state.isLoading else { return false }
            return (try? await self.loadToken(of: tab)) != token
        }
        XCTAssertTrue(reloaded)
        return try jsonDict(try await text("#results", in: tab))
    }

    private func jsonDict(_ raw: String?) throws -> [String: String] {
        let text = try XCTUnwrap(raw)
        return (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: String] ?? [:]
    }

    private func jsonAnyDict(_ raw: String?) throws -> [String: Any] {
        let text = try XCTUnwrap(raw)
        return (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any] ?? [:]
    }
}
