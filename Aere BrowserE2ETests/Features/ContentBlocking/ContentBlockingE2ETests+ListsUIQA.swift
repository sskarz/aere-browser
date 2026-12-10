@testable import Aere_Browser
import AppKit
import Foundation
import WebKit
import XCTest

extension ContentBlockingE2ETests {
    func testQA_SSRFSchemeCredentialsAndTamperedPersistence() async throws {
        // 1. Production URL policy: HTTPS only, no loopback HTTP, no embedded credentials.
        let rejectedInProd = [
            "http://127.0.0.1/a.txt",
            "http://127.0.0.1:8080/a.txt",
            "http://localhost/a.txt",
            "http://[::1]/a.txt",
            "http://0.0.0.0/a.txt",
            "https://user:pass@example.com/a.txt",
            "https://user@example.com/a.txt",
            "https://:pass@example.com/a.txt",
            "file:///etc/passwd",
            "ftp://example.com/a.txt",
            "https:///missing-host.txt",
        ]
        for raw in rejectedInProd {
            let url = try XCTUnwrap(URL(string: raw), raw)
            XCTAssertFalse(
                FilterListManager.isAllowedURL(url, allowLoopbackHTTP: false),
                "Production policy must reject \(raw)"
            )
        }
        XCTAssertTrue(FilterListManager.isAllowedURL(URL(string: "https://example.com/a.txt")!, allowLoopbackHTTP: false))
        XCTAssertTrue(FilterListManager.isAllowedURL(URL(string: "https://[::1]/a.txt")!, allowLoopbackHTTP: false))

        // Under test mode, loopback HTTP is allowed, but 0.0.0.0, non-loopback, file, and embedded credentials remain blocked.
        XCTAssertTrue(FilterListManager.isAllowedURL(URL(string: "http://127.0.0.1:8080/a.txt")!, allowLoopbackHTTP: true))
        XCTAssertTrue(FilterListManager.isAllowedURL(URL(string: "http://localhost:8080/a.txt")!, allowLoopbackHTTP: true))
        XCTAssertTrue(FilterListManager.isAllowedURL(URL(string: "http://[::1]:8080/a.txt")!, allowLoopbackHTTP: true))
        XCTAssertFalse(FilterListManager.isAllowedURL(URL(string: "http://0.0.0.0:8080/a.txt")!, allowLoopbackHTTP: true))
        XCTAssertFalse(FilterListManager.isAllowedURL(URL(string: "http://user:pass@127.0.0.1:8080/a.txt")!, allowLoopbackHTTP: true))

        // 2. Real FilterListManager.fetch refuses loopback HTTP when allowLoopbackHTTP == false and refuses 302 redirects to HTTP or credentials.
        fixtureServer.registerRoute("/abp/qa-loopback.txt") { _ in
            .init(statusCode: 200, statusText: "OK", contentType: "text/plain", body: Data("/ad\n".utf8))
        }
        fixtureServer.registerRoute("/abp/qa-redirect-http") { _ in
            .init(statusCode: 302, statusText: "Found", contentType: "text/plain",
                  headers: ["Location": "http://example.com/evil.txt"], body: Data())
        }
        fixtureServer.registerRoute("/abp/qa-redirect-creds") { _ in
            .init(statusCode: 302, statusText: "Found", contentType: "text/plain",
                  headers: ["Location": "https://user:pass@example.com/secret.txt"], body: Data())
        }

        let prodLoopbackFetch = await FilterListManager.fetch(
            fixtureURL("/abp/qa-loopback.txt"),
            etag: nil,
            lastModified: nil,
            allowLoopbackHTTP: false
        )
        if case .failure(let reason) = prodLoopbackFetch {
            XCTAssertEqual(reason, "refused")
        } else {
            XCTFail("Production fetch must refuse loopback HTTP")
        }
        XCTAssertEqual(fixtureServer.requestCount(matchingPath: "/abp/qa-loopback.txt"), 0)

        let redirectHTTP = await FilterListManager.fetch(
            fixtureURL("/abp/qa-redirect-http"),
            etag: nil,
            lastModified: nil,
            allowLoopbackHTTP: true
        )
        if case .failure(let reason) = redirectHTTP {
            XCTAssertEqual(reason, "refused")
        } else {
            XCTFail("Redirect to http:// must be refused")
        }

        let redirectCreds = await FilterListManager.fetch(
            fixtureURL("/abp/qa-redirect-creds"),
            etag: nil,
            lastModified: nil,
            allowLoopbackHTTP: true
        )
        if case .failure(let reason) = redirectCreds {
            XCTAssertEqual(reason, "refused")
        } else {
            XCTFail("Redirect with embedded credentials must be refused")
        }

        // 3. Corrupted and tampered SQLite meta entries are sanitized on init without crashing.
        let corruptSettings = ContentBlockingSettings(
            meta: [
                ContentBlockingSettings.listOverridesKey: "{not-json",
                ContentBlockingSettings.customListURLsKey: "not-an-array",
            ],
            store: nil,
            isXCTestHost: false
        )
        XCTAssertEqual(corruptSettings.listOverrides, [:])
        XCTAssertEqual(corruptSettings.customFilterListURLs, [])

        var tamperedList = [
            "http://evil.com/x.txt",
            "http://127.0.0.1:8080/x.txt",
            "file:///etc/passwd",
            "https://user:pass@example.com/x.txt",
            "https://easylist.to/easylist/easylist.txt",
            "https://valid-0.example/list.txt",
            "HTTPS://VALID-0.EXAMPLE/list.txt",
        ]
        for idx in 1...25 {
            tamperedList.append("https://valid-\(idx).example/list.txt")
        }
        let encodedTampered = String(data: try JSONEncoder().encode(tamperedList), encoding: .utf8)!
        let sanitizedSettings = ContentBlockingSettings(
            meta: [ContentBlockingSettings.customListURLsKey: encodedTampered],
            store: nil,
            isXCTestHost: false
        )
        XCTAssertEqual(sanitizedSettings.customFilterListURLs.count, ContentBlockingSettings.maxCustomLists)
        XCTAssertEqual(
            sanitizedSettings.customFilterListURLs,
            (0..<ContentBlockingSettings.maxCustomLists).map { "https://valid-\($0).example/list.txt" }
        )

        // 4. Card UI enforces the 20-custom-list cap with .limitReached(20).
        try resetBlockListServers()
        registerLists()
        serve(list1, Self.easyListV1, etag: "\"v1\"", lastModified: nil)
        serve(list2, Self.easyPrivacy, etag: "\"p1\"", lastModified: nil)
        for idx in 0...ContentBlockingSettings.maxCustomLists {
            fixtureServer.registerRoute("/abp/cap-\(idx).txt") { _ in
                .init(statusCode: 200, statusText: "OK", contentType: "text/plain",
                      body: Data("/bl/cap-\(idx).png\n".utf8))
            }
        }
        let window = launch()
        let services = try services()
        let browser = try browser
        let manager = services.filterLists
        try runCommand("content blocking", in: browser)
        XCTAssertTrue(driver.pressElement(identifier: "aere.contentBlockerFilterListsToggle", in: window))
        let listsReady = await waitForActiveLists(services)
        XCTAssertTrue(listsReady)

        let urlInput = try textField("aere.contentBlockerCustomListURLInput", in: window)
        for idx in 0..<ContentBlockingSettings.maxCustomLists {
            driver.typeText(fixtureURL("/abp/cap-\(idx).txt").absoluteString, into: urlInput)
            XCTAssertTrue(driver.pressElement(identifier: "aere.contentBlockerCustomListAddButton", in: window))
            XCTAssertNil(bannerMessage("aere.contentBlockerCustomListBanner", in: window))
        }
        XCTAssertEqual(manager.allSources.filter(\.isCustom).count, ContentBlockingSettings.maxCustomLists)

        driver.typeText(fixtureURL("/abp/cap-20.txt").absoluteString, into: urlInput)
        XCTAssertTrue(driver.pressElement(identifier: "aere.contentBlockerCustomListAddButton", in: window))
        XCTAssertEqual(
            bannerMessage("aere.contentBlockerCustomListBanner", in: window),
            ContentBlockingSettings.CustomListURLError.limitReached(ContentBlockingSettings.maxCustomLists).localizedDescription
        )
        XCTAssertEqual(manager.allSources.filter(\.isCustom).count, ContentBlockingSettings.maxCustomLists)
        let settled = await waitUntil(timeout: 15) {
            services.isBlockingReady && manager.phase == .ready
        }
        XCTAssertTrue(settled)
    }

    func testQA_TurningOffAllActiveListsAndReenabling() async throws {
        try resetBlockListServers()
        registerLists()
        registerQAFilterPageRoutes()
        serve(list1, Self.easyListV1, etag: "\"v1\"", lastModified: nil)
        serve(list2, Self.easyPrivacy, etag: "\"p1\"", lastModified: nil)

        let window = launch()
        let services = try services()
        let browser = try browser
        let manager = services.filterLists

        try runCommand("content blocking", in: browser)
        XCTAssertTrue(driver.pressElement(identifier: "aere.contentBlockerFilterListsToggle", in: window))
        let listsReady = await waitForActiveLists(services)
        XCTAssertTrue(listsReady)
        browser.dismissOverlay()

        let tab = browser.openTab(url: fixtureURL("/bl/qa-page"))
        var res = try await qaFilterPageResults(of: tab)
        XCTAssertEqual(res["image"], "blocked")
        XCTAssertEqual(res["privacy"], "blocked")

        // Turn OFF both active lists while master toggle stays ON.
        let list1ID = fixtureURL("/abp/easylist.txt").absoluteString
        let list2ID = fixtureURL("/abp/easyprivacy.txt").absoluteString
        try runCommand("content blocking", in: browser)
        XCTAssertTrue(driver.pressElement(identifier: "aere.contentBlockerListToggle.\(list1ID)", in: window))
        XCTAssertTrue(driver.pressElement(identifier: "aere.contentBlockerListToggle.\(list2ID)", in: window))

        let allOffSettled = await waitUntil(timeout: 10) {
            services.isBlockingReady
                && manager.isEnabled
                && manager.activeSources.isEmpty
                && manager.plan == nil
                && services.activeFilterPlanVersion == 0
                && manager.phase == .ready
        }
        XCTAssertTrue(allOffSettled)
        let filterStatus = try XCTUnwrap(
            driver.findView(identifier: "aere.contentBlockerFilterListsStatus", in: window) as? NSTextField
        )
        let runtimeStatus = try XCTUnwrap(
            driver.findView(identifier: "aere.contentBlockerRuntimeStatus", in: window) as? NSTextField
        )
        XCTAssertEqual(filterStatus.stringValue, "All filter lists are turned off.")
        XCTAssertEqual(runtimeStatus.stringValue, "Starter protection active")
        XCTAssertTrue(try toggle("aere.contentBlockerFilterListsToggle", in: window).isOn)
        browser.dismissOverlay()

        res = try await qaFilterPageResults(of: tab, reload: true)
        XCTAssertEqual(res["image"], "loaded", "Turning off all lists removes EasyList blocking")
        XCTAssertEqual(res["privacy"], "loaded", "Turning off all lists removes EasyPrivacy blocking")

        // Re-enabling one list restores blocking immediately.
        try runCommand("content blocking", in: browser)
        XCTAssertTrue(driver.pressElement(identifier: "aere.contentBlockerListToggle.\(list1ID)", in: window))
        let oneRestored = await waitUntil(timeout: 10) {
            services.isBlockingReady
                && manager.activeSources.map(\.id) == [list1ID]
                && manager.activeLoadedSourceCount == 1
                && services.activeFilterPlanVersion == manager.planVersion
                && manager.phase == .ready
        }
        XCTAssertTrue(oneRestored)
        browser.dismissOverlay()

        res = try await qaFilterPageResults(of: tab, reload: true)
        XCTAssertEqual(res["image"], "blocked", "Re-enabling EasyList restores blocking")
        XCTAssertEqual(res["privacy"], "loaded", "EasyPrivacy stays off")
    }

    func testQA_RapidTogglesConcurrentSlowFetchAndBrokenCustomListIsolation() async throws {
        try resetBlockListServers()
        registerLists()
        registerQAFilterPageRoutes()
        serve(list1, Self.easyListV1, etag: "\"v1\"", lastModified: nil)
        serve(list2, Self.easyPrivacy, etag: "\"p1\"", lastModified: nil)

        fixtureServer.registerRoute("/abp/slow-sub.txt") { _ in
            .init(
                statusCode: 200,
                statusText: "OK",
                contentType: "text/plain",
                body: Data("/bl/slow-sub.png\n".utf8),
                delay: 1.5
            )
        }
        fixtureServer.registerRoute("/abp/broken-500.txt") { _ in
            .init(statusCode: 500, statusText: "Internal Server Error", contentType: "text/plain", body: Data("err".utf8))
        }
        fixtureServer.registerRoute("/abp/broken-bin.txt") { _ in
            .init(statusCode: 200, statusText: "OK", contentType: "application/octet-stream",
                  body: Data([0x00, 0xFF, 0x41, 0x00]))
        }

        let window = launch()
        let services = try services()
        let browser = try browser
        let manager = services.filterLists
        let list1ID = fixtureURL("/abp/easylist.txt").absoluteString
        let list2ID = fixtureURL("/abp/easyprivacy.txt").absoluteString

        try runCommand("content blocking", in: browser)
        XCTAssertTrue(driver.pressElement(identifier: "aere.contentBlockerFilterListsToggle", in: window))
        let listsReady = await waitForActiveLists(services)
        XCTAssertTrue(listsReady)

        // Part A: Rapid toggles & custom URL add/remove while slow fetch is in flight.
        let slowURL = fixtureURL("/abp/slow-sub.txt")
        let urlInput = try textField("aere.contentBlockerCustomListURLInput", in: window)
        driver.typeText(slowURL.absoluteString, into: urlInput)
        XCTAssertTrue(driver.pressElement(identifier: "aere.contentBlockerCustomListAddButton", in: window))
        XCTAssertNotEqual(manager.phase, .ready)

        XCTAssertTrue(driver.pressElement(identifier: "aere.contentBlockerListToggle.\(list2ID)", in: window))
        XCTAssertTrue(driver.pressElement(identifier: "aere.contentBlockerListToggle.\(list2ID)", in: window))
        XCTAssertTrue(driver.pressElement(identifier: "aere.contentBlockerListToggle.\(list2ID)", in: window))
        XCTAssertTrue(driver.pressElement(identifier: "aere.contentBlockerListToggle.\(list2ID)", in: window))
        XCTAssertTrue(driver.pressElement(identifier: "aere.contentBlockerListToggle.\(list2ID)", in: window))
        XCTAssertTrue(driver.pressElement(identifier: "aere.contentBlockerCustomListRemove.0", in: window))

        let rapidSettled = await waitUntil(timeout: 10) {
            services.isBlockingReady
                && manager.phase == .ready
                && manager.activeSources.map(\.id) == [list1ID]
                && manager.activeLoadedSourceCount == 1
                && services.activeFilterPlanVersion == manager.planVersion
        }
        XCTAssertTrue(rapidSettled, "Rapid toggles with in-flight slow fetch settle cleanly (phase \(manager.phase))")
        XCTAssertFalse(manager.allSources.contains { $0.url == slowURL })
        browser.dismissOverlay()

        let tab = browser.openTab(url: fixtureURL("/bl/qa-page"))
        var res = try await qaFilterPageResults(of: tab)
        XCTAssertEqual(res["image"], "blocked")
        XCTAssertEqual(res["privacy"], "loaded")

        // Part B: Broken custom list (HTTP 500) surfaces banner & row Error without breaking healthy lists, and removal clears error.
        try runCommand("content blocking", in: browser)
        let broken500 = fixtureURL("/abp/broken-500.txt")
        driver.typeText(broken500.absoluteString, into: try textField("aere.contentBlockerCustomListURLInput", in: window))
        XCTAssertTrue(driver.pressElement(identifier: "aere.contentBlockerCustomListAddButton", in: window))

        let failed500 = await waitUntil(timeout: 10) {
            services.isBlockingReady
                && manager.phase == .ready
                && manager.errors.contains { $0.contains("HTTP 500") }
                && (self.bannerMessage("aere.contentBlockerFilterListsBanner", in: window) ?? "").contains("HTTP 500")
        }
        XCTAssertTrue(failed500, "HTTP 500 custom list surfaces error banner")
        let cardView = try XCTUnwrap(driver.findView(identifier: "aere.contentBlockingCard", in: window))
        XCTAssertTrue(qaContainsLabelText("Custom · Error", in: cardView), "Broken row shows Error detail")

        browser.dismissOverlay()
        res = try await qaFilterPageResults(of: tab, reload: true)
        XCTAssertEqual(res["image"], "blocked", "Healthy list keeps blocking despite broken custom list")

        try runCommand("content blocking", in: browser)
        XCTAssertTrue(driver.pressElement(identifier: "aere.contentBlockerCustomListRemove.0", in: window))
        let cleared500 = await waitUntil(timeout: 10) {
            services.isBlockingReady
                && manager.phase == .ready
                && manager.errors.isEmpty
                && self.bannerMessage("aere.contentBlockerFilterListsBanner", in: window) == nil
        }
        XCTAssertTrue(cleared500, "Removing broken custom list clears the error banner")

        // Binary garbage custom list also isolates cleanly and clears on removal.
        let brokenBin = fixtureURL("/abp/broken-bin.txt")
        driver.typeText(brokenBin.absoluteString, into: try textField("aere.contentBlockerCustomListURLInput", in: window))
        XCTAssertTrue(driver.pressElement(identifier: "aere.contentBlockerCustomListAddButton", in: window))

        let failedBin = await waitUntil(timeout: 10) {
            services.isBlockingReady
                && manager.phase == .ready
                && manager.errors.contains { $0.contains("not text") }
                && (self.bannerMessage("aere.contentBlockerFilterListsBanner", in: window) ?? "").contains("not text")
        }
        XCTAssertTrue(failedBin, "Binary custom list surfaces 'not text' error banner")
        browser.dismissOverlay()
        res = try await qaFilterPageResults(of: tab, reload: true)
        XCTAssertEqual(res["image"], "blocked", "Healthy list keeps blocking despite binary custom list")

        try runCommand("content blocking", in: browser)
        XCTAssertTrue(driver.pressElement(identifier: "aere.contentBlockerCustomListRemove.0", in: window))
        let clearedBin = await waitUntil(timeout: 10) {
            services.isBlockingReady
                && manager.phase == .ready
                && manager.errors.isEmpty
                && self.bannerMessage("aere.contentBlockerFilterListsBanner", in: window) == nil
        }
        XCTAssertTrue(clearedBin)
    }

    func testQA_DarkModeCardRenderingAndEmptyReturnSubmitGuard() async throws {
        try resetBlockListServers()
        registerLists()
        serve(list1, Self.easyListV1, etag: "\"v1\"", lastModified: nil)
        serve(list2, Self.easyPrivacy, etag: "\"p1\"", lastModified: nil)
        fixtureServer.registerRoute("/abp/dark-custom.txt") { _ in
            .init(statusCode: 200, statusText: "OK", contentType: "text/plain",
                  body: Data("/bl/dark-custom.png\n".utf8))
        }

        let urls = [fixtureURL("/abp/easylist.txt"), fixtureURL("/abp/easyprivacy.txt")].map(\.absoluteString)
        let window = relaunchSession(
            storageID: nil,
            arguments: ["-AppleInterfaceStyle", "Dark", "--blocklist-urls=" + urls.joined(separator: ",")]
        )
        XCTAssertEqual(window.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]), .darkAqua)

        let services = try services()
        let browser = try browser
        let manager = services.filterLists

        try runCommand("content blocking", in: browser)
        XCTAssertTrue(driver.pressElement(identifier: "aere.contentBlockerFilterListsToggle", in: window))
        let listsReady = await waitForActiveLists(services)
        XCTAssertTrue(listsReady)

        // Pressing Return when customListBox is empty (focused or via text command) must NOT trigger a spurious error banner.
        let urlInput = try textField("aere.contentBlockerCustomListURLInput", in: window)
        urlInput.stringValue = ""
        window.makeFirstResponder(urlInput)
        driver.pressReturn(in: window)
        XCTAssertNil(bannerMessage("aere.contentBlockerCustomListBanner", in: window))

        _ = driver.performTextCommand(#selector(NSResponder.insertNewline(_:)), in: urlInput)
        XCTAssertNil(bannerMessage("aere.contentBlockerCustomListBanner", in: window))

        driver.typeText("   ", into: urlInput)
        _ = driver.performTextCommand(#selector(NSResponder.insertNewline(_:)), in: urlInput)
        XCTAssertNil(bannerMessage("aere.contentBlockerCustomListBanner", in: window))

        // Clicking Add List explicitly with whitespace input still validates and displays the error.
        XCTAssertTrue(driver.pressElement(identifier: "aere.contentBlockerCustomListAddButton", in: window))
        XCTAssertEqual(
            bannerMessage("aere.contentBlockerCustomListBanner", in: window),
            ContentBlockingSettings.CustomListURLError.empty.localizedDescription
        )

        // Pressing Return with a non-empty valid URL submits cleanly and clears the field.
        let darkCustomURL = fixtureURL("/abp/dark-custom.txt")
        driver.typeText(darkCustomURL.absoluteString, into: urlInput)
        _ = driver.performTextCommand(#selector(NSResponder.insertNewline(_:)), in: urlInput)
        XCTAssertNil(bannerMessage("aere.contentBlockerCustomListBanner", in: window))
        XCTAssertEqual(urlInput.stringValue, "")

        let readyDark = await waitUntil(timeout: 10) {
            services.isBlockingReady
                && manager.allSources.contains { $0.isCustom && $0.url == darkCustomURL }
                && manager.activeLoadedSourceCount == 3
                && services.activeFilterPlanVersion == manager.planVersion
                && manager.phase == .ready
        }
        XCTAssertTrue(readyDark)
        saveSnapshot(window: window, "adblock-lists-ui-card-dark")
    }

    // MARK: - Helpers

    private func registerQAFilterPageRoutes() {
        let png = IconBytes.png(side: 4, color: .systemGreen)
        for path in ["/bl/block-image.png", "/bl/privacy-pixel.png", "/bl/control.png"] {
            fixtureServer.registerRoute(path) { _ in .init(contentType: "image/png", body: png) }
        }
        fixtureServer.registerRoute("/bl/qa-page") { _ in
            .html("""
            <!doctype html>
            <html><head><meta charset="utf-8"><title>QA Filter Page</title></head>
            <body>
              <div id="results">PENDING</div>
              <div id="load-token"></div>
              <script>
                document.getElementById('load-token').textContent = String(Date.now()) + Math.random();
                const bust = 't=' + Date.now() + Math.random();
                const checks = [
                  ['image', '/bl/block-image.png'],
                  ['privacy', '/bl/privacy-pixel.png'],
                  ['control', '/bl/control.png'],
                ];
                const results = {};
                Promise.all(checks.map(([name, url]) => new Promise((resolve) => {
                  const el = document.createElement('img');
                  el.onload = () => { results[name] = 'loaded'; resolve(); };
                  el.onerror = () => { results[name] = 'blocked'; resolve(); };
                  el.src = url + '?' + bust;
                  document.body.appendChild(el);
                }))).then(() => {
                  setTimeout(() => {
                    document.getElementById('results').textContent = JSON.stringify(results);
                    document.title = 'QA Filter Page Done';
                  }, 50);
                });
              </script>
            </body></html>
            """)
        }
    }

    private func qaFilterPageResults(of tab: BrowserTabHandle, reload: Bool = false) async throws -> [String: String] {
        if reload {
            let token = try await loadToken(of: tab)
            tab.reload()
            let reloaded = await waitUntilAsync(timeout: 10) { (try? await self.loadToken(of: tab)) != token }
            XCTAssertTrue(reloaded)
        }
        let done = await waitUntil(timeout: 10) { tab.state.title == "QA Filter Page Done" && !tab.state.isLoading }
        XCTAssertTrue(done, "QA filter page should finish loading")
        let raw = try await text("#results", in: tab) ?? "{}"
        return (try? JSONSerialization.jsonObject(with: Data(raw.utf8))) as? [String: String] ?? [:]
    }

    private func qaContainsLabelText(_ expected: String, in view: NSView) -> Bool {
        if let field = view as? NSTextField, field.stringValue == expected {
            return true
        }
        return view.subviews.contains { qaContainsLabelText(expected, in: $0) }
    }
}
