@testable import Aere_Browser
import AppKit
import Darwin
import Foundation
import WebKit
import XCTest

/// Hostile pages and input (M7, M10): download names, popup / alert / dialog floods, redirect loops, huge titles, hanging and crashing pages, history search syntax, script: URLs, huge addresses, credentials in the pill, file: / data: navigation, external intake, and the offline regressions found on real sites.
@MainActor
final class PageRobustnessE2ETests: AereE2ETestCase {
    // MARK: Tests

    /// Hostile suggested names, sanitizer rules, simultaneous same-name downloads.
    ///
    /// Merged from: AdversarialDownloadsE2ETests.testHostileSuggestedNamesStayInsideTheDownloadsFolder, AdversarialDownloadsE2ETests.testSanitizerRules, AdversarialDownloadsE2ETests.testSimultaneousDownloadsWithTheSameNameGetDistinctFiles.
    func testHostileDownloadNamesStayInsideTheFolderAndSameNamesGetDistinctFiles() async throws {
        try await scenario("AdversarialDownloadsE2ETests.testHostileSuggestedNamesStayInsideTheDownloadsFolder") {
            try self.registerDownloadRoutes()
            try await self.dl_HostileSuggestedNamesStayInsideTheDownloadsFolder()
        }
        try scenario("AdversarialDownloadsE2ETests.testSanitizerRules") {
            try self.resetScenarioState()
            try self.registerDownloadRoutes()
            self.dl_SanitizerRules()
        }
        try await scenario("AdversarialDownloadsE2ETests.testSimultaneousDownloadsWithTheSameNameGetDistinctFiles") {
            try self.resetScenarioState()
            try self.registerDownloadRoutes()
            try await self.dl_SimultaneousDownloadsWithTheSameNameGetDistinctFiles()
        }
    }

    /// Popup flood capped, alert loop blockable with other tabs usable, huge dialog message bounded.
    ///
    /// Merged from: AdversarialPagesE2ETests.testPopupFloodIsCapped, AdversarialPagesE2ETests.testAlertLoopCanBeBlockedAndOtherTabsStayUsable, AdversarialPagesE2ETests.testHugeDialogMessageIsBounded.
    func testPopupFloodAlertLoopAndHugeDialogAreBounded() async throws {
        try await scenario("AdversarialPagesE2ETests.testPopupFloodIsCapped") {
            try self.registerHostilePageRoutes()
            try await self.pg_PopupFloodIsCapped()
        }
        try await scenario("AdversarialPagesE2ETests.testAlertLoopCanBeBlockedAndOtherTabsStayUsable") {
            try self.resetScenarioState()
            try self.registerHostilePageRoutes()
            try await self.pg_AlertLoopCanBeBlockedAndOtherTabsStayUsable()
        }
        try await scenario("AdversarialPagesE2ETests.testHugeDialogMessageIsBounded") {
            try self.resetScenarioState()
            try self.registerHostilePageRoutes()
            try await self.pg_HugeDialogMessageIsBounded()
        }
    }

    /// Redirect / reload loops, huge and deceptive titles, a page that never finishes, a crashing page never reloads itself.
    ///
    /// Merged from: AdversarialPagesE2ETests.testRedirectAndReloadLoopsDoNotTrapTheBrowser, AdversarialPagesE2ETests.testHugeAndDeceptiveTitlesAreSingleLineAndBounded, AdversarialPagesE2ETests.testAPageThatNeverFinishesCanBeStoppedOrClosed, AdversarialPagesE2ETests.testACrashingPageNeverReloadsByItself.
    func testLoopsTitlesHangsAndCrashesDoNotTrapTheBrowser() async throws {
        try await scenario("AdversarialPagesE2ETests.testRedirectAndReloadLoopsDoNotTrapTheBrowser") {
            try self.registerHostilePageRoutes()
            try await self.pg_RedirectAndReloadLoopsDoNotTrapTheBrowser()
        }
        try await scenario("AdversarialPagesE2ETests.testHugeAndDeceptiveTitlesAreSingleLineAndBounded") {
            try self.resetScenarioState()
            try self.registerHostilePageRoutes()
            try await self.pg_HugeAndDeceptiveTitlesAreSingleLineAndBounded()
        }
        try await scenario("AdversarialPagesE2ETests.testAPageThatNeverFinishesCanBeStoppedOrClosed") {
            try self.resetScenarioState()
            try self.registerHostilePageRoutes()
            try await self.pg_APageThatNeverFinishesCanBeStoppedOrClosed()
        }
        try await scenario("AdversarialPagesE2ETests.testACrashingPageNeverReloadsByItself") {
            try self.resetScenarioState()
            try self.registerHostilePageRoutes()
            try await self.pg_ACrashingPageNeverReloadsByItself()
        }
    }

    /// History search treats FTS syntax as text, typed script: URLs are searched, whitespace and huge addresses load with a short pill.
    ///
    /// Merged from: AdversarialInputE2ETests.testHistorySearchTreatsFTSSyntaxAsPlainText, AdversarialInputE2ETests.testTypedScriptURLsAreSearchedNotRun, AdversarialInputE2ETests.testWhitespaceAndHugeAddressesLoadAndThePillStaysShort.
    func testHistorySearchScriptURLsAndHugeAddresses() async throws {
        try await scenario("AdversarialInputE2ETests.testHistorySearchTreatsFTSSyntaxAsPlainText") {
            try self.registerEscapePageRoute()
            try await self.inp_HistorySearchTreatsFTSSyntaxAsPlainText()
        }
        try await scenario("AdversarialInputE2ETests.testTypedScriptURLsAreSearchedNotRun") {
            try self.resetScenarioState()
            try self.registerEscapePageRoute()
            try await self.inp_TypedScriptURLsAreSearchedNotRun()
        }
        try await scenario("AdversarialInputE2ETests.testWhitespaceAndHugeAddressesLoadAndThePillStaysShort") {
            try self.resetScenarioState()
            try self.registerEscapePageRoute()
            try await self.inp_WhitespaceAndHugeAddressesLoadAndThePillStaysShort()
        }
    }

    /// The pill never shows credentials and shows IDNs as punycode, pages cannot navigate the top frame to file: / data:, external intake only opens web URLs.
    ///
    /// Merged from: AdversarialInputE2ETests.testThePillNeverShowsCredentialsAndShowsIDNsAsPunycode, AdversarialInputE2ETests.testPagesCannotNavigateTheTopFrameToFileOrDataURLs, AdversarialInputE2ETests.testExternalIntakeOnlyOpensWebURLs.
    func testPillCredentialsFileAndDataNavigationAndExternalIntake() async throws {
        try await scenario("AdversarialInputE2ETests.testThePillNeverShowsCredentialsAndShowsIDNsAsPunycode") {
            try self.registerEscapePageRoute()
            try await self.inp_ThePillNeverShowsCredentialsAndShowsIDNsAsPunycode()
        }
        try await scenario("AdversarialInputE2ETests.testPagesCannotNavigateTheTopFrameToFileOrDataURLs") {
            try self.resetScenarioState()
            try self.registerEscapePageRoute()
            try await self.inp_PagesCannotNavigateTheTopFrameToFileOrDataURLs()
        }
        try await scenario("AdversarialInputE2ETests.testExternalIntakeOnlyOpensWebURLs") {
            try self.resetScenarioState()
            try self.registerEscapePageRoute()
            try await self.inp_ExternalIntakeOnlyOpensWebURLs()
        }
        try await scenario("Local web documents from Finder open as tabs (#1710)") {
            try self.resetScenarioState()
            try await self.inp_LocalHTMLFilesFromOtherAppsOpenAsTabs()
        }
    }

    /// Offline regressions found on real sites: Reader furniture, shortened hosts, address pill labels and placeholder, resize handle and page tools after an animated collapse.
    ///
    /// Merged from: RealSiteRegressionsE2ETests.testReaderSkipsHiddenListsAndPageFurniture, RealSiteRegressionsE2ETests.testShortenedHostsKeepTheRegistrableDomain, RealSiteRegressionsE2ETests.testAddressPillDropsLeadingLabelsInsteadOfTheMiddle, RealSiteRegressionsE2ETests.testAddressPillPlaceholderFitsWithNoPage, RealSiteRegressionsE2ETests.testResizeHandleAndPageToolsFollowTheLayoutAfterAnAnimatedCollapseAndExpand.
    /// Guards lessons: #94, #95, #97, #106, #380, #430.
    func testRealSiteRegressionsOnFixtures() async throws {
        try await scenario("RealSiteRegressionsE2ETests.testReaderSkipsHiddenListsAndPageFurniture (#94)") {
            try await self.reg_ReaderSkipsHiddenListsAndPageFurniture()
        }
        try scenario("RealSiteRegressionsE2ETests.testShortenedHostsKeepTheRegistrableDomain (#95)") {
            try self.resetScenarioState()
            self.reg_ShortenedHostsKeepTheRegistrableDomain()
        }
        try await scenario("RealSiteRegressionsE2ETests.testAddressPillDropsLeadingLabelsInsteadOfTheMiddle (#95, #97)") {
            try self.resetScenarioState()
            try await self.reg_AddressPillDropsLeadingLabelsInsteadOfTheMiddle()
        }
        try await scenario("RealSiteRegressionsE2ETests.testAddressPillPlaceholderFitsWithNoPage (#106)") {
            try self.resetScenarioState()
            try await self.reg_AddressPillPlaceholderFitsWithNoPage()
        }
        try await scenario("RealSiteRegressionsE2ETests.testResizeHandleAndPageToolsFollowTheLayoutAfterAnAnimatedCollapseAndExpand (#380, #430)") {
            try self.resetScenarioState()
            try await self.reg_ResizeHandleAndPageToolsFollowTheLayoutAfterAnAnimatedCollapseAndExpand()
        }
    }

    // MARK: Per-scenario setup / teardown (the old classes' overrides)

    private func registerDownloadRoutes() throws {
        // /cd-download?n=<percent-encoded UTF-8 name>[&slow=1]: an attachment whose filename* is exactly `n`.
        fixtureServer.registerRoute("/cd-download") { request in
            var encodedName = ""
            var slow = false
            for pair in request.query.split(separator: "&") {
                if pair.hasPrefix("n=") { encodedName = String(pair.dropFirst(2)) }
                if pair == "slow=1" { slow = true }
            }
            let body = Data(repeating: 0x61, count: 4096)
            return LocalHTTPFixtureServer.HTTPResponse(
                contentType: "application/octet-stream",
                headers: ["Content-Disposition": "attachment; filename*=UTF-8''\(encodedName)"],
                body: body, trickle: slow ? 1.0 : 0, chunks: slow ? 8 : 1)
        }
    }

    private func registerHostilePageRoutes() throws {
        let server = fixtureServer!
        server.registerRoute("/popup-flood") { _ in
            .html("""
            <!doctype html><html><head><title>Popup Flood</title></head><body><script>
            window.flood = function () {
              let opened = 0;
              for (let i = 0; i < 20; i++) { if (window.open('/page-a?title=Pop' + i)) opened++; }
              document.title = 'opened ' + opened;
            };
            </script></body></html>
            """)
        }
        server.registerRoute("/alert-loop") { _ in
            .html("""
            <!doctype html><html><head><title>Alert Loop</title></head><body><script>
            window.loop = function () {
              for (let i = 0; i < 40; i++) { alert('loop ' + i); }
              document.title = 'Loop Done';
            };
            </script></body></html>
            """)
        }
        server.registerRoute("/redirect-loop") { _ in
            LocalHTTPFixtureServer.HTTPResponse(statusCode: 302, statusText: "Found", headers: ["Location": "/redirect-loop"],
                                                body: Data())
        }
        server.registerRoute("/reload-loop") { _ in
            .html("<!doctype html><title>Reload Loop</title><script>setTimeout(() => location.reload(), 30)</script>")
        }
        server.registerRoute("/hostile-title") { _ in
            let huge = String(repeating: "A", count: 100_000)
            return .html("<!doctype html><title>\(huge)\nsecond line \u{202E}exe.txt\u{202C} end</title><body>t</body>")
        }
        server.registerRoute("/huge-dialog") { _ in
            .html("""
            <!doctype html><title>Huge Dialog</title><script>
            window.big = function () { alert('X'.repeat(200000) + '\\u202Eflipped'); document.title = 'Huge Done'; };
            </script>
            """)
        }
    }

    private func registerEscapePageRoute() throws {
        // A page whose links/scripts try to leave for file: and data: documents.
        fixtureServer.registerRoute("/escape-page") { _ in
            .html("""
            <!doctype html><html><head><title>Escape Page</title></head><body>
            <a id="file-link" href="file:///etc/hosts">hosts</a>
            <a id="data-link" href="data:text/html,%3Ctitle%3EData%20Doc%3C%2Ftitle%3E">data</a>
            </body></html>
            """)
        }
    }

    // MARK: - From AdversarialDownloadsE2ETests

    // M7 Tier 5: hostile `Content-Disposition` file names. Whatever the server suggests (`../`, absolute paths,
    // slashes, NUL and other control characters, bidi overrides, 300-character names, `.`, `..`, empty), the file
    // lands directly inside the downloads folder under a sanitized, unique name, and nothing is written elsewhere.

    private func encoded(_ name: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-_")
        return name.addingPercentEncoding(withAllowedCharacters: allowed) ?? name
    }

    private func assertSafe(_ item: DownloadItem, in directory: URL, file: StaticString = #filePath, line: UInt = #line) throws {
        let destination = try XCTUnwrap(item.destination, "No destination for \(item.filename)", file: file, line: line)
        XCTAssertEqual(destination.deletingLastPathComponent().standardizedFileURL.path, directory.standardizedFileURL.path,
                       "Lands directly in the downloads folder", file: file, line: line)
        let name = destination.lastPathComponent
        XCTAssertEqual(name, item.filename, file: file, line: line)
        XCTAssertFalse(name.isEmpty, file: file, line: line)
        XCTAssertFalse(name.hasPrefix("."), "No hidden or dot names: \(name)", file: file, line: line)
        XCTAssertFalse(name.contains("/") || name.contains(":") || name.contains("\\"), name, file: file, line: line)
        XCTAssertFalse(name.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) },
                       "No control or bidi characters: \(name.debugDescription)", file: file, line: line)
        XCTAssertLessThanOrEqual(name.utf8.count, 255, file: file, line: line)
        XCTAssertTrue(FileManager.default.fileExists(atPath: destination.path), file: file, line: line)
    }

    private func dl_HostileSuggestedNamesStayInsideTheDownloadsFolder() async throws {
        let browser = try browser
        let downloads = browser.engine.downloads
        let directory = AereAppController.shared.launchOptions.downloadsDirectory
        let root = AereAppController.shared.launchOptions.isolatedStorageRoot
        let rootBefore = Set(try FileManager.default.contentsOfDirectory(atPath: root.path))
        let tab = try await openTabAndWait(fixtureURL("/page-a"))

        let names = ["../../escape.txt", "/etc/aere-passwd", "a/b\\c:d.txt", "evil\u{0}name.txt", "line\nbreak\r.txt",
                     "\u{202E}gnp.exe", String(repeating: "Ä", count: 300) + ".txt", ".", "..", ".hidden", "...",
                     " spaced .txt "]
        for (index, name) in names.enumerated() {
            tab.load(fixtureURL("/cd-download?n=\(encoded(name))"))
            let finished = await waitUntil(timeout: 10) {
                downloads.items.count == index + 1 && downloads.items[index].status == .finished
            }
            XCTAssertTrue(finished, "Download \(index) (\(name.debugDescription)) finished: \(downloads.items.map(\.status))")
            try assertSafe(downloads.items[index], in: directory)
        }
        let saved = downloads.items.map(\.filename)
        XCTAssertEqual(Set(saved).count, saved.count, "Every download got its own file: \(saved)")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path).count, names.count)
        // Nothing escaped next to (or above) the downloads folder.
        // (Aere's own list of finished downloads is the only new file there.)
        XCTAssertEqual(Set(try FileManager.default.contentsOfDirectory(atPath: root.path)), rootBefore.union(["Finished Downloads.json"]))
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("escape.txt").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: "/etc/aere-passwd"))
        XCTAssertEqual(tab.state.title, "Page A", "The page stays put")
    }

    private func dl_SanitizerRules() {
        XCTAssertEqual(DownloadCenter.sanitizedFilename(""), "download")
        XCTAssertEqual(DownloadCenter.sanitizedFilename(".."), "download")
        XCTAssertEqual(DownloadCenter.sanitizedFilename("a/b:c\\d.txt"), "a-b-c-d.txt")
        XCTAssertEqual(DownloadCenter.sanitizedFilename("x\u{0}\u{7}y.txt"), "xy.txt")
        XCTAssertEqual(DownloadCenter.sanitizedFilename("\u{202E}gnp.exe"), "gnp.exe")
        XCTAssertEqual(DownloadCenter.sanitizedFilename("  .profile  "), "profile")
        let long = DownloadCenter.sanitizedFilename(String(repeating: "Ä", count: 300) + ".tar.gz")
        XCTAssertLessThanOrEqual(long.utf8.count, DownloadCenter.maxFilenameBytes - 12, "Room left for “ (n)”")
        XCTAssertTrue(long.hasSuffix(".gz"), long)
    }

    private func dl_SimultaneousDownloadsWithTheSameNameGetDistinctFiles() async throws {
        let browser = try browser
        let downloads = browser.engine.downloads
        let directory = AereAppController.shared.launchOptions.downloadsDirectory
        let first = try await openTabAndWait(fixtureURL("/page-a"))
        let second = try await openTabAndWait(fixtureURL("/page-b"))
        first.load(fixtureURL("/cd-download?n=same.bin&slow=1"))
        second.load(fixtureURL("/cd-download?n=same.bin&slow=1"))
        let both = await waitUntil(timeout: 10) {
            downloads.items.count == 2 && downloads.items.allSatisfy { $0.status == .finished }
        }
        XCTAssertTrue(both, "\(downloads.items.map(\.status))")
        XCTAssertEqual(Set(downloads.items.map(\.filename)), ["same.bin", "same (2).bin"])
        for item in downloads.items {
            try assertSafe(item, in: directory)
            let size = try FileManager.default.attributesOfItem(atPath: try XCTUnwrap(item.destination).path)[.size] as? Int
            XCTAssertEqual(size, 4096, "Neither download overwrote the other")
        }
    }

    // MARK: - From AdversarialPagesE2ETests

    // M7 Tier 5: hostile pages. Popup floods, alert loops, redirect and reload loops, enormous or deceptive titles,
    // a page that never finishes loading, and a page whose process keeps crashing. The browser stays usable and
    // the user always has a way out.

    private func pageScript(_ script: String, in tab: BrowserTabHandle) async throws {
        _ = try await driver.evaluateJavaScript(script, in: webView(of: tab))
    }

    private func pg_PopupFloodIsCapped() async throws {
        let browser = try browser
        let tab = try await openTabAndWait(fixtureURL("/popup-flood"))
        let before = browser.tabs.count
        try await pageScript("setTimeout(() => window.flood(), 0); 0", in: tab)
        let finished = await waitUntil { tab.state.title.hasPrefix("opened ") }
        XCTAssertTrue(finished)
        try await Task.sleep(for: .milliseconds(300))
        let opened = browser.tabs.count - before
        let webKitTab = try XCTUnwrap(tab as? WebKitTab)
        print("M7-METRIC popupFlood opened=\(opened) blocked=\(webKitTab.blockedPopupCount) title=\(tab.state.title)")
        XCTAssertLessThanOrEqual(opened, WebKitTab.maxPopupBurst, "At most \(WebKitTab.maxPopupBurst) popups per burst")
        XCTAssertEqual(tab.state.title, "opened \(opened)", "The page saw null for every refused popup")
        XCTAssertEqual(opened + webKitTab.blockedPopupCount, 20, "Every window.open was either opened or refused")
    }

    private func pg_AlertLoopCanBeBlockedAndOtherTabsStayUsable() async throws {
        relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        let window = try mainWindow(of: browser)
        let other = try await openTabAndWait(fixtureURL("/page-b"))
        let tab = try await openTabAndWait(fixtureURL("/alert-loop"))
        try await pageScript("setTimeout(() => window.loop(), 0); 0", in: tab)

        let first = await waitUntil { self.driver.findView(identifier: "aere.jsDialogSheet", in: window) != nil }
        XCTAssertTrue(first)
        XCTAssertNil(driver.findView(identifier: "aere.jsDialogBlockButton", in: window), "No block offer on the first dialog")

        // While the page is stuck in its dialog, other tabs work.
        browser.selectTab(id: other.id)
        XCTAssertNil(driver.findView(identifier: "aere.jsDialogSheet", in: window), "The card belongs to its tab")
        other.load(fixtureURL("/page-a?title=Elsewhere"))
        let elsewhere = await waitForLoad(of: other, title: "Elsewhere")
        XCTAssertTrue(elsewhere)
        browser.selectTab(id: tab.id)
        let back = await waitUntil { self.driver.findView(identifier: "aere.jsDialogSheet", in: window) != nil }
        XCTAssertTrue(back, "The dialog is still waiting in its tab")

        XCTAssertTrue(driver.pressElement(identifier: "aere.jsDialogConfirmButton", in: window))
        let offered = await waitUntil { self.driver.findView(identifier: "aere.jsDialogBlockButton", in: window) != nil }
        XCTAssertTrue(offered, "The second dialog offers Block Dialogs")
        await saveComposedSnapshot(window: window, "m7-dialog-block")
        XCTAssertTrue(driver.pressElement(identifier: "aere.jsDialogBlockButton", in: window))
        let done = await waitUntil { tab.state.title == "Loop Done" }
        XCTAssertTrue(done, "The remaining 38 alerts were answered without showing")
        let gone = await waitUntil { self.driver.findView(identifier: "aere.jsDialogSheet", in: window) == nil }
        XCTAssertTrue(gone)
        XCTAssertEqual(try XCTUnwrap(tab as? WebKitTab).dialogsShownOnPage, 2)

        // A new page gets dialogs again.
        tab.reload()
        _ = await waitForLoad(of: tab, title: "Alert Loop")
        try await pageScript("setTimeout(() => alert('fresh'), 0); 0", in: tab)
        let fresh = await waitUntil { self.driver.findView(identifier: "aere.jsDialogSheet", in: window) != nil }
        XCTAssertTrue(fresh, "Blocking lasts only for that page")
        XCTAssertTrue(driver.pressElement(identifier: "aere.jsDialogConfirmButton", in: window))
    }

    private func pg_HugeDialogMessageIsBounded() async throws {
        let browser = try browser
        let window = try mainWindow(of: browser)
        let tab = try await openTabAndWait(fixtureURL("/huge-dialog"))
        try await pageScript("setTimeout(() => window.big(), 0); 0", in: tab)
        let shown = await waitUntil { tab.state.pendingPrompt != nil }
        XCTAssertTrue(shown)
        let message = try XCTUnwrap(tab.state.pendingPrompt?.message)
        XCTAssertLessThanOrEqual(message.count, PageText.maxDialogMessageLength + 1)
        XCTAssertFalse(message.unicodeScalars.contains { $0.value == 0x202E })
        let card = await waitUntil { self.driver.findView(identifier: "aere.jsDialogConfirmButton", in: window) != nil }
        XCTAssertTrue(card, "The dialog card is on screen")
        XCTAssertTrue(driver.pressElement(identifier: "aere.jsDialogConfirmButton", in: window))
        let done = await waitUntil { tab.state.title == "Huge Done" }
        XCTAssertTrue(done)
    }

    private func pg_RedirectAndReloadLoopsDoNotTrapTheBrowser() async throws {
        let browser = try browser
        let window = try mainWindow(of: browser)
        let redirect = browser.openTab(url: fixtureURL("/redirect-loop"))
        let failed = await waitUntil(timeout: 10) { redirect.state.navigationFailure != nil }
        XCTAssertTrue(failed, "WebKit gives up on the redirect loop")
        let banner = await waitUntil { self.driver.findView(identifier: "aere.navigationErrorBanner", in: window) != nil }
        XCTAssertTrue(banner, "The tab explains the failure")
        let hops = fixtureServer.requestCount(matchingPath: "/redirect-loop")
        print("M7-METRIC redirectLoop requests=\(hops)")
        XCTAssertLessThan(hops, 30, "Bounded by WebKit's redirect limit")
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(fixtureServer.requestCount(matchingPath: "/redirect-loop"), hops, "And it stopped")

        // A page that reloads itself forever: other tabs still work, and closing it stops the loop.
        let looping = browser.openTab(url: fixtureURL("/reload-loop"))
        let spinning = await waitUntil(timeout: 5) { self.fixtureServer.requestCount(matchingPath: "/reload-loop") >= 5 }
        XCTAssertTrue(spinning)
        let other = browser.openTab(url: fixtureURL("/page-b"))
        let otherLoaded = await waitForLoad(of: other, title: "Page B")
        XCTAssertTrue(otherLoaded, "Other tabs still load while one reloads itself forever")
        browser.closeTab(id: looping.id)
        try await Task.sleep(for: .milliseconds(200))
        let afterClose = fixtureServer.requestCount(matchingPath: "/reload-loop")
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertEqual(fixtureServer.requestCount(matchingPath: "/reload-loop"), afterClose, "Closing the tab ends the loop")
    }

    private func pg_HugeAndDeceptiveTitlesAreSingleLineAndBounded() async throws {
        let browser = try browser
        let window = try mainWindow(of: browser)
        let store = try XCTUnwrap(AereAppController.shared.store)
        let tab = browser.openTab(url: fixtureURL("/hostile-title"))
        let loaded = await waitUntil(timeout: 10) { !tab.state.isLoading && tab.state.title.hasPrefix("AAAA") }
        XCTAssertTrue(loaded)
        let title = tab.state.title
        XCTAssertLessThanOrEqual(title.count, PageText.maxTitleLength + 1, "Bounded")
        XCTAssertTrue(title.hasSuffix("…"))
        XCTAssertFalse(title.contains("\n"), "Single line")
        let raw = try await driver.evaluateJavaScript("document.title.length", in: webView(of: tab)) as? Int
        XCTAssertGreaterThan(raw ?? 0, 100_000, "The page itself still has its full title")

        let row = try XCTUnwrap(driver.findView(identifier: "aere.tabRow.\(tab.id)", in: window))
        XCTAssertEqual(row.accessibilityLabel(), title, "The sidebar shows the bounded title")
        XCTAssertLessThanOrEqual(window.title.count, PageText.maxTitleLength + 1)
        XCTAssertLessThanOrEqual(try item(tab.id).title.count, PageText.maxTitleLength + 1, "Saved bounded")

        // Bidi overrides can't reorder a title ("exe.txt" shown reversed as "txt.exe").
        XCTAssertEqual(PageText.singleLine("invoice\u{202E}fdp.exe"), "invoicefdp.exe")
        XCTAssertEqual(PageText.singleLine("  two\nlines\t\u{2028}here  "), "two lines here")
        let history = await waitUntilAsync {
            await store.searchHistory(profileID: browser.currentSpace.profileID, text: "AAAA").first != nil
        }
        XCTAssertTrue(history)
        let hit = await store.searchHistory(profileID: browser.currentSpace.profileID, text: "AAAA").first
        XCTAssertLessThanOrEqual(hit?.title.count ?? .max, PageText.maxTitleLength + 1, "History stores the bounded title")
    }

    private func pg_APageThatNeverFinishesCanBeStoppedOrClosed() async throws {
        let browser = try browser
        let window = try mainWindow(of: browser)
        let hanging = browser.openTab(url: fixtureURL("/hang"))
        let started = await waitUntil { hanging.state.isLoading }
        XCTAssertTrue(started)
        let indicator = try XCTUnwrap(driver.findView(identifier: "aere.loadingIndicator", in: window))
        XCTAssertEqual(indicator.accessibilityValue() as? String, "loading")

        // The rest of the browser works meanwhile.
        let other = try await openTabAndWait(fixtureURL("/page-b"))
        browser.selectTab(id: hanging.id)
        XCTAssertTrue(hanging.state.isLoading, "Still waiting")
        hanging.stopLoading()
        let stopped = await waitUntil { !hanging.state.isLoading }
        XCTAssertTrue(stopped, "Stop ends the load")
        XCTAssertEqual(indicator.accessibilityValue() as? String, "idle")
        hanging.load(fixtureURL("/hang"))
        let again = await waitUntil { hanging.state.isLoading }
        XCTAssertTrue(again)
        browser.closeTab(id: hanging.id)
        XCTAssertNil(browser.workspace.items[hanging.id])
        XCTAssertEqual(browser.selectedTabID, other.id)
    }

    private func pg_ACrashingPageNeverReloadsByItself() async throws {
        let browser = try browser
        let window = try mainWindow(of: browser)
        let tab = try await openTabAndWait(fixtureURL("/page-a?title=Crashy"))
        for round in 1...3 {
            let before = fixtureServer.requestCount(matchingPath: "/page-a")
            let pid = try XCTUnwrap(try webView(of: tab).value(forKey: "_webProcessIdentifier") as? Int32)
            XCTAssertEqual(Darwin.kill(pid, SIGKILL), 0)
            let banner = await waitUntil(timeout: 10) { self.driver.findView(identifier: "aere.crashBanner", in: window) != nil }
            XCTAssertTrue(banner, "Round \(round): the crash card shows")
            try await Task.sleep(for: .milliseconds(500))
            XCTAssertEqual(fixtureServer.requestCount(matchingPath: "/page-a"), before, "Round \(round): no automatic reload")
            XCTAssertTrue(tab.state.isCrashed)
            XCTAssertTrue(driver.pressElement(identifier: "aere.crashReloadButton", in: window))
            let reloaded = await waitUntil(timeout: 10) { !tab.state.isCrashed && !tab.state.isLoading && tab.state.title == "Crashy" }
            XCTAssertTrue(reloaded, "Round \(round): one click reloads")
            XCTAssertEqual(fixtureServer.requestCount(matchingPath: "/page-a"), before + 1, "Exactly one reload per click")
            XCTAssertNil(driver.findView(identifier: "aere.crashBanner", in: window))
        }
        await assertTabsMatchWebKit()
        await assertClosedTabsAreFreed()
    }

    // MARK: - From AdversarialInputE2ETests

    // M7 Tier 5: hostile text and URLs from outside the page. FTS5 syntax in history search, script/data/file URLs
    // typed into the address bar or handed over by other apps, credentials and IDN homographs in the address pill,
    // 64 KB URLs, and pages that try to take the tab to a local file or a data: document.

    // MARK: History search

    private func inp_HistorySearchTreatsFTSSyntaxAsPlainText() async throws {
        let browser = try browser
        let store = try XCTUnwrap(AereAppController.shared.store)
        let profileID = browser.currentSpace.profileID
        let alpha = "Aere Frecency Alpha and near or not"
        _ = try await openTabAndWait(fixtureURL("/page-a?title=Aere%20Frecency%20Alpha%20and%20near%20or%20not"))
        _ = try await openTabAndWait(fixtureURL("/page-b"))
        let recorded = await waitUntilAsync { await store.historyCount(profileID: profileID) >= 2 }
        XCTAssertTrue(recorded)

        // Quotes, stars, column filters and NEAR() are separators and AND/OR/NOT plain words, never FTS5 syntax
        // (the page title contains the words "and near or not", so they must match as words).
        for query in ["\"aere", "aere\"", "frecency*", "title:aere", "aere AND", "AND aere", "aere OR NOT",
                      "-aere", "aere:frecency", "(aere", "NEAR(aere frecency)", "{aere}", "^aere", "aere 😀"] {
            let hits = await store.searchHistory(profileID: profileID, text: query)
            XCTAssertTrue(hits.contains { $0.title == alpha }, "\(query.debugDescription) → \(hits.map(\.title))")
        }
        // Nothing but syntax: no terms, no query, no error.
        for query in ["\"", "*", "-", ":", "\"\"\"", "😀", "", "   ", "()", "^"] {
            XCTAssertNil(AereStore.ftsQuery(for: query), query.debugDescription)
            let hits = await store.searchHistory(profileID: profileID, text: query)
            XCTAssertTrue(hits.isEmpty, query.debugDescription)
        }
        let injection = await store.searchHistory(profileID: profileID, text: "'; DROP TABLE history; --")
        XCTAssertTrue(injection.isEmpty)
        // 10 000 characters: bounded work (at most 12 terms of 64 characters).
        let huge = String(repeating: "aere frecency ", count: 715)
        XCTAssertNotNil(AereStore.ftsQuery(for: huge))
        XCTAssertLessThanOrEqual(AereStore.ftsQuery(for: huge)!.components(separatedBy: " ").count, 12)
        let start = Date()
        let hugeHits = await store.searchHistory(profileID: profileID, text: huge)
        XCTAssertLessThan(Date().timeIntervalSince(start), 1.0)
        XCTAssertTrue(hugeHits.contains { $0.title == alpha })
        let count = await store.historyCount(profileID: profileID)
        XCTAssertGreaterThanOrEqual(count, 2, "The history table is intact")

        // The same strings through the Command Bar: rows update, nothing hangs, the bar stays usable.
        browser.showCommandBar(.newTab)
        for query in ["\"aere", "NEAR(", "*", "😀", huge, "aere"] {
            try typeInCommandBar(query)
            let settled = await waitUntil(timeout: 3) { !browser.commandBar.isQueryingHistory }
            XCTAssertTrue(settled, "History query for \(query.prefix(20).debugDescription) finished")
        }
        XCTAssertTrue(browser.commandBar.suggestions.contains { $0.title == alpha }, "\(browser.commandBar.suggestions.map(\.title))")
        try commandBarCommand(#selector(NSResponder.cancelOperation(_:)))
    }

    // MARK: Address bar

    private func inp_TypedScriptURLsAreSearchedNotRun() async throws {
        let browser = try browser
        let window = try mainWindow(of: browser)
        let tab = try await openTabAndWait(fixtureURL("/page-a?title=Victim"))
        let token = try await loadToken(of: tab)
        for typed in ["javascript:alert(document.title)", "JavaScript://%0Aalert(1)", " javascript:confirm(1) \n"] {
            browser.showCommandBar(.currentTab)
            try typeInCommandBar(typed)
            try commandBarCommand(#selector(NSResponder.insertNewline(_:)))
            let searched = await waitUntil { tab.state.url?.path == "/search" && !tab.state.isLoading }
            XCTAssertTrue(searched, "\(typed.debugDescription) became a search (url \(tab.state.url?.absoluteString ?? "nil"))")
            XCTAssertNil(driver.findView(identifier: "aere.jsDialogSheet", in: window), "No script ran")
            XCTAssertNil(tab.state.pendingPrompt)
            tab.goBack()
            _ = await waitForLoad(of: tab, title: "Victim")
        }
        let tokenAfter = try await loadToken(of: tab)
        XCTAssertNotNil(tokenAfter)
        XCTAssertNotNil(token)
        XCTAssertEqual(AddressResolver.url(from: "javascript:alert(1)"), nil)
        // WebKitTab.load refuses script URLs from any caller.
        tab.load(try XCTUnwrap(URL(string: "javascript:document.title='pwned'")))
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(tab.state.title, "Victim")
    }

    private func inp_WhitespaceAndHugeAddressesLoadAndThePillStaysShort() async throws {
        let browser = try browser
        let window = try mainWindow(of: browser)
        browser.showCommandBar(.newTab)
        try typeInCommandBar("  \n\t\(fixtureURL("/page-b").absoluteString) \n ")
        try commandBarCommand(#selector(NSResponder.insertNewline(_:)))
        let loaded = await waitUntil { browser.selectedTab?.state.title == "Page B" }
        XCTAssertTrue(loaded, "Leading/trailing whitespace and newlines are trimmed")

        // A 64 KB URL loads; the pill shows only the host.
        let padding = String(repeating: "x", count: 64 * 1024)
        let big = try await openTabAndWait(fixtureURL("/page-a?title=Big&pad=\(padding)"))
        XCTAssertEqual(big.state.title, "Big")
        let pill = try XCTUnwrap(driver.findView(identifier: "aere.addressDisplay", in: window) as? AddressPillView)
        XCTAssertEqual(pill.shownText, "127.0.0.1")
        XCTAssertLessThan(big.state.displayTitle.count, 400)

        // Host-less URLs show a bounded excerpt.
        let longData = try XCTUnwrap(URL(string: "data:text/plain," + String(repeating: "y", count: 5000)))
        XCTAssertLessThanOrEqual(URLDisplay.host(of: longData).count, URLDisplay.excerptLength + 1)
    }

    private func inp_ThePillNeverShowsCredentialsAndShowsIDNsAsPunycode() async throws {
        let browser = try browser
        let window = try mainWindow(of: browser)
        let port = try XCTUnwrap(fixtureServer.primaryBaseURL.port)
        let url = try XCTUnwrap(URL(string: "http://alice:s3cret-pass@127.0.0.1:\(port)/page-a?title=Creds"))
        let tab = browser.openTab(url: url)
        let loaded = await waitForLoad(of: tab, title: "Creds")
        XCTAssertTrue(loaded)
        let pill = try XCTUnwrap(driver.findView(identifier: "aere.addressDisplay", in: window) as? AddressPillView)
        XCTAssertEqual(pill.shownText, "127.0.0.1")
        let a11y = pill.accessibilityValue() as? String ?? ""
        XCTAssertFalse(a11y.contains("s3cret"), "No password in the accessibility value: \(a11y)")
        XCTAssertFalse(a11y.contains("alice"), a11y)
        let row = try XCTUnwrap(driver.findView(identifier: "aere.tabRow.\(tab.id)", in: window))
        XCTAssertFalse((row.toolTip ?? "").contains("s3cret"), row.toolTip ?? "")

        // Homographs: Cyrillic "а" (U+0430) in "аpple.com" is shown as its punycode, never as Unicode.
        let homograph = try XCTUnwrap(URL(string: "https://\u{0430}pple.com/login"))
        XCTAssertEqual(URLDisplay.host(of: homograph), "xn--pple-43d.com")
        let mixed = try XCTUnwrap(URL(string: "https://www.p\u{0430}ypal.com/"))
        XCTAssertEqual(URLDisplay.host(of: mixed), "xn--pypal-4ve.com")
        XCTAssertEqual(URLDisplay.host(of: URL(string: "https://www.example.com/")), "example.com")
        let state = TabWebState()
        state.url = homograph
        XCTAssertEqual(state.displayHost, "xn--pple-43d.com")
        XCTAssertEqual(state.displayTitle, "xn--pple-43d.com", "An untitled page falls back to the safe host")
    }

    // MARK: Pages leaving for local files / data:

    private func inp_PagesCannotNavigateTheTopFrameToFileOrDataURLs() async throws {
        let browser = try browser
        let tab = try await openTabAndWait(fixtureURL("/escape-page"))
        let webKitTab = try XCTUnwrap(tab as? WebKitTab)
        let web = try webView(of: tab)
        for script in ["location.href = 'file:///etc/hosts'; 0",
                       "location.href = 'data:text/html,%3Ctitle%3EData%20Doc%3C%2Ftitle%3E'; 0",
                       "document.getElementById('file-link').click(); 0",
                       "document.getElementById('data-link').click(); 0",
                       "window.open('file:///etc/hosts', '_self'); 0"] {
            _ = try await driver.evaluateJavaScript(script, in: web)
            try await Task.sleep(for: .milliseconds(400))
            XCTAssertEqual(tab.state.url?.scheme, "http", "\(script): still on the web page")
            XCTAssertEqual(tab.state.title, "Escape Page", script)
        }
        print("M7-METRIC blockedNavigationCount=\(webKitTab.blockedNavigationCount)")
        XCTAssertGreaterThanOrEqual(webKitTab.blockedNavigationCount, 1, "Aere's own policy refused at least one")
        XCTAssertEqual(browser.tabs.count, 1, "No tab was opened for them either")

        // The same data: document typed by the user does open (an explicit choice, like Safari).
        browser.showCommandBar(.currentTab)
        try typeInCommandBar("data:text/html,%3Ctitle%3ETyped%20Data%3C%2Ftitle%3E")
        try commandBarCommand(#selector(NSResponder.insertNewline(_:)))
        let typed = await waitUntil { tab.state.title == "Typed Data" }
        XCTAssertTrue(typed)
    }

    // MARK: URLs from other apps

    private func inp_ExternalIntakeOnlyOpensWebURLs() async throws {
        let app = AereAppController.shared
        let browser = try browser
        let tabsBefore = browser.tabs.count
        let refused = ["file:///etc/hosts", "javascript:alert(1)", "data:text/html,hi", "blob:http://127.0.0.1/abc",
                       "aere-custom://open", "ftp://127.0.0.1/x", "http:no-host", "x-apple.systempreferences:"]
            .compactMap(URL.init(string:))
        XCTAssertEqual(refused.count, 8)
        app.handleExternalURLs(refused)
        XCTAssertEqual(app.refusedExternalURLs, refused)
        XCTAssertTrue(app.littleArcControllers.isEmpty, "Nothing opened in Paper Plane")
        XCTAssertEqual(browser.tabs.count, tabsBefore, "Nothing opened as a tab")
        XCTAssertTrue(try XCTUnwrap(browser.engine as? WebKitTabEngine).externallyOpenedURLs.isEmpty, "Nothing handed to other apps")

        // A web link (64 KB long, even) still opens.
        let accepted = fixtureURL("/page-a?title=External&pad=\(String(repeating: "z", count: 64 * 1024))")
        app.handleExternalURLs([accepted])
        let opened = await waitUntil { app.littleArcControllers.first?.tab.state.title == "External" }
        XCTAssertTrue(opened, "http(s) links open in Paper Plane")
        XCTAssertEqual(app.refusedExternalURLs.count, 8)
    }

    /// (#1710) Finder's "Open With ▸ Aere Browser" hands the app a file URL; it used to be refused like any other
    /// non-web URL, so nothing happened. An existing web document opens as a tab (relative assets beside it load);
    /// other local files, folders and missing files stay refused.
    private func inp_LocalHTMLFilesFromOtherAppsOpenAsTabs() async throws {
        let app = AereAppController.shared
        let browser = try browser
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("aere-local-html-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let page = folder.appendingPathComponent("Thesis Defense.html")
        try Data("""
        <!doctype html><html><head><meta charset="utf-8"><title>Local Defense</title>
        <link rel="stylesheet" href="style.css"></head><body><p id="p">Slides</p></body></html>
        """.utf8).write(to: page)
        try Data("#p { color: rgb(1, 2, 3); }".utf8).write(to: folder.appendingPathComponent("style.css"))
        let notes = folder.appendingPathComponent("notes.txt")
        try Data("plain".utf8).write(to: notes)
        let missing = folder.appendingPathComponent("missing.html")
        let dir = folder.appendingPathComponent("site.html", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        XCTAssertTrue(AereAppController.isOpenableLocalFile(page))
        for url in [notes, missing, dir, URL(fileURLWithPath: "/etc/hosts")] {
            XCTAssertFalse(AereAppController.isOpenableLocalFile(url), url.path)
        }

        let tabsBefore = browser.tabs.count
        let refusedBefore = app.refusedExternalURLs.count
        app.handleExternalURLs([notes, missing, dir, page])
        XCTAssertEqual(app.refusedExternalURLs.count, refusedBefore + 3, "Only the web document is accepted")
        let opened = await waitUntil { browser.tabs.contains { $0.state.title == "Local Defense" } }
        XCTAssertTrue(opened, "The HTML file opened as a tab and loaded")
        XCTAssertEqual(browser.tabs.count, tabsBefore + 1)
        XCTAssertTrue(app.littleArcControllers.isEmpty, "Never Paper Plane")
        let tab = try XCTUnwrap(browser.tabs.first { $0.state.title == "Local Defense" })
        XCTAssertEqual(tab.state.url?.isFileURL, true)
        let web = try webView(of: tab)
        let styled = await waitUntilAsync {
            let color = try? await self.driver.evaluateJavaScript("getComputedStyle(document.getElementById('p')).color", in: web) as? String
            return color == "rgb(1, 2, 3)"
        }
        XCTAssertTrue(styled, "A stylesheet beside the file loads (read access to its folder)")
    }

    // MARK: - From RealSiteRegressionsE2ETests

    // (M10) Fixture regressions for bugs found on real sites (`RealSitesE2ETests`), so the default suite keeps
    // them fixed without touching the network: Reader filled with hidden menus (Wikipedia), the address pill hiding
    // the registrable domain ("de….org" on MDN). ⌘. on a page that has only just started loading lives in
    // `ShortcutsAuditE2ETests.testCommandPeriodStopsALoadingPage`.

    private static let prose = String(repeating: "Hypertext links documents so a reader can follow a reference to another page. ", count: 4)

    /// Shaped like a Wikipedia article: `<main>` holds a closed language dropdown (display: none), a list hidden
    /// with visibility, a navigation box, a role="navigation" list and a menu — all with long text — and the prose.
    private func registerReaderPages() {
        let prose = Self.prose
        let hiddenItems = (1...60).map { "<li><a href=\"#\">LANG-ITEM-\($0) Afrikaans Alemannisch Asturianu</a></li>" }.joined()
        fixtureServer.registerRoute("/m10/reader-hidden") { _ in
            .html("""
            <!doctype html><html><head><meta charset="utf-8"><title>Hidden Furniture</title></head><body>
            <main>
              <div class="vector-dropdown"><ul style="display:none">\(hiddenItems)</ul></div>
              <ul style="visibility:hidden">\(hiddenItems.replacingOccurrences(of: "LANG-ITEM", with: "INVISIBLE-ITEM"))</ul>
              <h1>Hypertext</h1>
              <table class="infobox"><tr><td><ul><li>INFOBOX-ITEM (1989–1994)</li></ul></td></tr></table>
              <p>ARTICLE-PROSE-1 \(prose)</p>
              <p>ARTICLE-PROSE-2 \(prose)</p>
              <div role="navigation"><ul><li>ROLE-NAV-ITEM one</li><li>ROLE-NAV-ITEM two</li></ul></div>
              <div class="navbox"><p>NAVBOX-TEXT \(prose)</p><ul><li>NAVBOX-ITEM</li></ul></div>
              <div id="p-lang-menu"><ul><li>MENU-ITEM</li></ul></div>
              <p>ARTICLE-PROSE-3 \(prose)</p>
            </main></body></html>
            """)
        }
        // All of the long text is hidden: nothing to read.
        fixtureServer.registerRoute("/m10/reader-all-hidden") { _ in
            .html("""
            <!doctype html><html><head><meta charset="utf-8"><title>All Hidden</title></head><body>
            <main><h1>Menu</h1>
              <div style="display:none"><p>\(prose)</p><p>\(prose)</p></div>
              <p style="visibility:hidden">\(prose)</p>
              <p>Short visible line.</p>
            </main></body></html>
            """)
        }
    }

    private func reg_ReaderSkipsHiddenListsAndPageFurniture() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        registerReaderPages()
        let browser = try browser
        let readerButton = try XCTUnwrap(driver.findView(identifier: "aere.readerModeButton", in: window) as? NSButton)
        let article = try await openTabAndWait(fixtureURL("/m10/reader-hidden"))
        let available = await waitUntil { article.state.isReaderAvailable && readerButton.isEnabled }
        XCTAssertTrue(available, "The visible prose makes Reader available")

        XCTAssertTrue(driver.pressElement(identifier: "aere.readerModeButton", in: window))
        let shown = await waitUntil { self.driver.findView(identifier: "aere.readerOverlay", in: window) != nil }
        XCTAssertTrue(shown)
        let card = try XCTUnwrap(driver.findView(identifier: "aere.readerOverlay", in: window) as? ReaderCard)
        XCTAssertEqual(card.content.title, "Hypertext")
        let text = card.textView.string
        for prose in ["ARTICLE-PROSE-1", "ARTICLE-PROSE-2", "ARTICLE-PROSE-3"] {
            XCTAssertTrue(text.contains(prose), "Reader keeps \(prose)")
        }
        for clutter in ["LANG-ITEM", "INVISIBLE-ITEM", "INFOBOX-ITEM", "ROLE-NAV-ITEM", "NAVBOX-TEXT", "NAVBOX-ITEM", "MENU-ITEM"] {
            XCTAssertFalse(text.contains(clutter), "Reader drops \(clutter)")
        }
        XCTAssertEqual(card.content.blocks.count, 3, "Only the three paragraphs: \(card.content.blocks.map(\.text))")
        saveSnapshot(window: window, "m10-reader-hidden-furniture")
        driver.sendKeyEquivalent(characters: "\u{1b}", modifierFlags: [], keyCode: 53, in: window)

        // Hidden prose doesn't count towards "enough to read".
        let hidden = try await openTabAndWait(fixtureURL("/m10/reader-all-hidden"))
        let settled = await waitUntil { browser.selectedTabID == hidden.id && !readerButton.isEnabled }
        XCTAssertTrue(settled)
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertFalse(hidden.state.isReaderAvailable, "Hidden paragraphs don't make an article")
        XCTAssertFalse(readerButton.isEnabled)
    }

    // MARK: Address pill

    private func reg_ShortenedHostsKeepTheRegistrableDomain() {
        let fitsIn = { (limit: Int) in { (candidate: String) in candidate.count <= limit } }
        XCTAssertEqual(URLDisplay.shortened(host: "developer.mozilla.org", fits: fitsIn(14)), "…mozilla.org")
        XCTAssertEqual(URLDisplay.shortened(host: "developer.mozilla.org", fits: fitsIn(40)), "developer.mozilla.org")
        XCTAssertEqual(URLDisplay.shortened(host: "a.b.developer.mozilla.org", fits: fitsIn(22)), "…developer.mozilla.org")
        XCTAssertEqual(URLDisplay.shortened(host: "news.bbc.co.uk", fits: fitsIn(11)), "…bbc.co.uk")
        // Never shorter than the registrable domain, even when nothing fits (the label then truncates its head).
        XCTAssertEqual(URLDisplay.shortened(host: "news.bbc.co.uk", fits: fitsIn(3)), "…bbc.co.uk")
        XCTAssertEqual(URLDisplay.shortened(host: "en.wikipedia.org", fits: fitsIn(3)), "…wikipedia.org")
        XCTAssertEqual(URLDisplay.shortened(host: "mozilla.org", fits: fitsIn(3)), "mozilla.org")
        XCTAssertEqual(URLDisplay.shortened(host: "127.0.0.1", fits: fitsIn(3)), "127.0.0.1", "IP addresses stay whole")
        XCTAssertEqual(URLDisplay.shortened(host: "[::1]", fits: fitsIn(3)), "[::1]")
        XCTAssertEqual(URLDisplay.shortened(host: "", fits: fitsIn(3)), "")
        XCTAssertEqual(URLDisplay.registrableLabelCount(["www", "example", "com", "au"]), 3)
        XCTAssertEqual(URLDisplay.registrableLabelCount(["www", "example", "de"]), 2)
    }

    private func reg_AddressPillDropsLeadingLabelsInsteadOfTheMiddle() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let tab = try await openTabAndWait(fixtureURL("/page-a"))
        let pill = try XCTUnwrap(driver.findView(identifier: "aere.addressDisplay", in: window) as? AddressPillView)
        XCTAssertEqual(pill.shownText, "127.0.0.1")

        // A host far too long for the pill's label at the default sidebar width (what MDN and Wikipedia showed
        // as "de….org" / "en….org"). The state is set directly: the default suite never loads a real site.
        let host = "developer.documentation.examples.mozilla.org"
        tab.state.url = URL(string: "https://\(host)/en-US/docs/Web")
        let shortened = await waitUntil { pill.shownText != "127.0.0.1" }
        XCTAssertTrue(shortened)
        let shown = pill.shownText
        XCTAssertTrue(shown.hasPrefix("…") && shown.hasSuffix("mozilla.org"),
                      "The pill keeps whose site it is (shows \(shown))")
        XCTAssertTrue(host.hasSuffix(String(shown.dropFirst())), "Whole labels are dropped from the front")
        XCTAssertEqual(shown.filter { $0 == "…" }.count, 1, "One ellipsis, at the front")
        XCTAssertEqual(pill.toolTip, host, "The tooltip has the whole host")
        // The page tools over the pill's end give way to the host, and come back while the pointer is on the pill.
        // (2026-12-09) Clip and Boost left the pill; Reader shows only on readable pages.
        let tools = ["aere.sitePermissionsButton"].compactMap { driver.findView(identifier: $0, in: window) }
        XCTAssertEqual(tools.count, 1)
        XCTAssertNil(driver.findView(identifier: "aere.clipToEaselButton", in: window))
        XCTAssertNil(driver.findView(identifier: "aere.boostsButton", in: window))
        XCTAssertFalse(pill.showsTools)
        XCTAssertTrue(tools.allSatisfy { $0.alphaValue == 0 && !$0.isHidden }, "Faded, not removed (still in the AX tree)")
        saveSnapshot(window: window, "m10-address-pill-shortened")
        func hover(_ type: NSEvent.EventType) {
            guard let event = NSEvent.enterExitEvent(with: type, location: pill.convert(NSPoint(x: 20, y: 10), to: nil),
                                                     modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                     windowNumber: window.windowNumber, context: nil, eventNumber: 0,
                                                     trackingNumber: 0, userData: nil) else { return }
            if type == .mouseEntered { pill.mouseEntered(with: event) } else { pill.mouseExited(with: event) }
            pill.layoutSubtreeIfNeeded()
        }
        hover(.mouseEntered)
        XCTAssertTrue(pill.showsTools)
        XCTAssertTrue(tools.allSatisfy { $0.alphaValue == 1 }, "Pointing at the pill shows the tools")
        XCTAssertTrue(pill.shownText.hasSuffix("mozilla.org"), "The host still ends with its domain (\(pill.shownText))")
        saveSnapshot(window: window, "m10-address-pill-hover")
        hover(.mouseExited)
        XCTAssertFalse(pill.showsTools)

        // A short host fits beside the tools: they stay.
        tab.state.url = URL(string: "https://w.org/")
        let short = await waitUntil { pill.shownText == "w.org" }
        XCTAssertTrue(short)
        pill.layoutSubtreeIfNeeded()
        XCTAssertTrue(pill.showsTools)
        XCTAssertTrue(tools.allSatisfy { $0.alphaValue == 1 })
        XCTAssertFalse(NSApp.isActive)
    }

    /// #106: with no page selected the pill's placeholder showed as "…dress", squeezed by page tools that had
    /// nothing to act on. Now the tools fade, the placeholder gets their room and the lock's, and it fits.
    private func reg_AddressPillPlaceholderFitsWithNoPage() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let pill = try XCTUnwrap(driver.findView(identifier: "aere.addressDisplay", in: window) as? AddressPillView)
        window.layoutIfNeeded()
        XCTAssertEqual(pill.shownText, "Search or enter address")
        XCTAssertFalse(pill.showsTools, "No page: the page tools have nothing to act on")
        XCTAssertTrue(pill.shownTextFits, "The whole placeholder is visible, not \"…dress\"")
        let tools = ["aere.sitePermissionsButton"].compactMap { driver.findView(identifier: $0, in: window) }
        XCTAssertEqual(tools.count, 1)
        XCTAssertTrue(tools.allSatisfy { $0.alphaValue == 0 && !$0.isHidden }, "Faded, still in the AX tree")
        saveSnapshot(window: window, "m10-address-pill-placeholder")

        // A page with a short host brings the tools back beside it (state set directly, as above).
        let tab = try await openTabAndWait(fixtureURL("/page-a"))
        tab.state.url = URL(string: "https://w.org/")
        let short = await waitUntil { pill.shownText == "w.org" }
        XCTAssertTrue(short)
        pill.layoutSubtreeIfNeeded()
        XCTAssertTrue(pill.showsTools)
        XCTAssertTrue(tools.allSatisfy { $0.alphaValue == 1 })
        XCTAssertTrue(pill.shownTextFits)
        XCTAssertFalse(NSApp.isActive)
    }

    // MARK: Found by RealSiteRenderingE2ETests (#430)

    /// After the real animated collapse and expand the sidebar's resize handle sat at the collapsed position (x = -8),
    /// so a drag from where the handle should be did nothing: `BrowserRootView.layout()` read `sidebar.frame` back
    /// inside the implicit-animation group (the #380 pattern) to place the handle, find bar, zoom indicator and notice.
    private func reg_ResizeHandleAndPageToolsFollowTheLayoutAfterAnAnimatedCollapseAndExpand() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        window.setContentSize(NSSize(width: 1300, height: 820))
        let root = try browser.rootView
        _ = try await openTabAndWait(fixtureURL("/page-a"))
        func check(_ label: String) async {
            // Wait for the animated move to land (the sidebar frame stops changing), then assert on the settled layout.
            var last = root.sidebar.frame, stable = 0
            _ = await waitUntil(timeout: 3) {
                root.layoutSubtreeIfNeeded()
                let frame = root.sidebar.frame
                stable = frame == last ? stable + 1 : 0
                last = frame
                return stable >= 4
            }
            root.layoutSubtreeIfNeeded()
            let card = root.container.convert(root.container.cardRect, to: root)
            XCTAssertEqual(root.resizeHandle.frame.midX, root.sidebar.frame.maxX, accuracy: 0.5, "\(label): handle on the sidebar's inner edge")
            XCTAssertEqual(root.resizeHandle.frame.height, root.sidebar.frame.height, accuracy: 0.5, "\(label): handle height")
            XCTAssertEqual(root.zoomIndicator.frame.midX, card.midX, accuracy: 0.5, "\(label): zoom indicator centred on the card")
            XCTAssertEqual(root.pageNotice.frame.midX, card.midX, accuracy: 0.5, "\(label): page notice centred on the card")
        }
        await check("initial")
        root.setSidebarCollapsed(true, animated: true)
        await check("collapsed")
        root.setSidebarCollapsed(false, animated: true)
        await check("expanded")
        // The handle takes a real drag again (it is where it should be).
        let before = root.sidebar.frame.width
        let start = NSPoint(x: root.resizeHandle.frame.midX, y: root.resizeHandle.frame.midY)
        func send(_ type: NSEvent.EventType, _ point: NSPoint) {
            let event = NSEvent.mouseEvent(with: type, location: root.convert(point, to: nil), modifierFlags: [],
                                           timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                           context: nil, eventNumber: 1, clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1)
            if let event { window.sendEvent(event) }
        }
        send(.leftMouseDown, start)
        send(.leftMouseDragged, NSPoint(x: start.x + 60, y: start.y))
        send(.leftMouseUp, NSPoint(x: start.x + 60, y: start.y))
        XCTAssertEqual(root.sidebar.frame.width, before + 60, accuracy: 1, "A drag from the handle after the animated expand widens the sidebar")
        await check("widened")
        root.setSidebarCollapsed(true, animated: false)
        await check("collapsed instantly")
        root.setSidebarCollapsed(false, animated: false)
        await check("expanded again")
    }

}
