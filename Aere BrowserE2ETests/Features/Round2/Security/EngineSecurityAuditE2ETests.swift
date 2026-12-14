@testable import Aere_Browser
import AppKit
import Foundation
import WebKit
import XCTest

/// (Security audit 2026-12-12, engine) Findings EN-1, EN-3 and EN-4 of the engine / web-content audit.
///
/// - EN-1: a page's link to another app's scheme asks first ("Open “<App>”?"); nothing opens until Allow.
/// - EN-3: while a navigation the page started to another site is pending, the pill keeps naming the page on screen.
/// - EN-4: a finished download carries `com.apple.quarantine`; an incognito one names no addresses in it.
@MainActor
final class EngineSecurityAuditE2ETests: AereE2ETestCase {
    override func setUpWithError() throws {
        try super.setUpWithError()
        registerRoutes()
    }

    override func tearDownWithError() throws {
        TabNoticeView.answerDelay = 0.5
        try super.tearDownWithError()
    }

    private func registerRoutes() {
        fixtureServer.registerRoute("/en/links") { _ in
            .html("""
            <!doctype html><html><head><meta charset="utf-8"><title>Links</title></head><body>
            <a id="ft" href="facetime:audit@example.com" style="display:block;width:200px;height:40px">Call</a>
            </body></html>
            """)
        }
    }

    /// EN-1: a click on a page's `facetime:` link shows the permission card and hands nothing to FaceTime; Allow (after
    /// the card's press guard) hands it over once; a page that changes its own location to the scheme gets nothing.
    func testPageLinkToAnotherAppAsksFirst() async throws {
        let probe = URL(string: "facetime:audit@example.com")!
        try XCTSkipIf(NSWorkspace.shared.urlForApplication(toOpen: probe) == nil, "No app opens facetime: here")
        let browser = try browser
        let window = try XCTUnwrap(browser.window)
        let engine = try XCTUnwrap(browser.engine as? WebKitTabEngine)
        let tab = try await openTabAndWait(fixtureURL("/en/links"))
        let web = try webView(of: tab)
        let before = engine.externallyOpenedURLs.count

        try await scenario("A gesture-less location change to the scheme does nothing") {
            _ = try? await evaluateJavaScript("setTimeout(() => { location.href = 'facetime:audit@example.com'; }, 1500); 0", in: web)
            try await Task.sleep(for: .seconds(2.5))
            XCTAssertEqual(engine.externallyOpenedURLs.count, before)
            XCTAssertNil(driver.findView(identifier: "aere.permissionPrompt", in: window))
        }
        try await scenario("A click asks first and opens nothing") {
            let clicked = try await clickElement("#ft", in: web)
            XCTAssertTrue(clicked)
            let asked = await waitUntil(timeout: 5) { self.driver.findView(identifier: "aere.permissionPrompt", in: window) != nil }
            XCTAssertTrue(asked, "The card asks")
            XCTAssertEqual((tab as? WebKitTab)?.externalAppPromptCount, 1)
            XCTAssertEqual(engine.externallyOpenedURLs.count, before, "Nothing handed over yet")
        }
        try await scenario("Allow hands it over once") {
            try await Task.sleep(for: .seconds(TabNoticeView.answerDelay + 0.1))
            XCTAssertTrue(driver.pressElement(identifier: "aere.permissionAllowButton", in: window))
            let opened = await waitUntil(timeout: 3) { engine.externallyOpenedURLs.count == before + 1 }
            XCTAssertTrue(opened)
            XCTAssertEqual(engine.externallyOpenedURLs.last?.scheme, "facetime")
        }
    }

    /// EN-3: the page on 127.0.0.1 sends itself to another site whose answer never comes (`/hang`): WebKit's URL is
    /// already the other site, but the pill still names the page on screen. A typed address shows at once.
    func testPendingPageNavigationDoesNotRenameThePill() async throws {
        let tab = try await openTabAndWait(fixtureURL("/en/links"))
        let web = try webView(of: tab)
        let onScreenHost = URLDisplay.host(of: fixtureURL("/en/links"))
        let target = fixtureURL("/hang", secondary: true)
        _ = try? await evaluateJavaScript("location.href = \(String(reflecting: target.absoluteString)); 0", in: web)
        let pending = await waitUntil(timeout: 5) { tab.state.url?.host() == target.host() }
        XCTAssertTrue(pending, "WebKit reports the pending address")
        XCTAssertTrue(tab.state.urlIsUncommittedPageNavigation)
        XCTAssertEqual(tab.state.displayHost, onScreenHost, "The pill still names the page on screen")
        tab.stopLoading()

        let typed = fixtureURL("/hang?typed=1", secondary: true)
        tab.load(typed)
        let shown = await waitUntil(timeout: 5) { tab.state.url == typed }
        XCTAssertTrue(shown)
        XCTAssertFalse(tab.state.urlIsUncommittedPageNavigation, "An address the user asked for shows at once")
        XCTAssertEqual(tab.state.displayHost, URLDisplay.host(of: typed))
        tab.stopLoading()
    }

    /// EN-4: the quarantine mark is written once, with the addresses for a normal download and none for a private one.
    func testDownloadsAreQuarantined() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("en4-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let source = URL(string: "https://user:secret@files.example/run.command")!
        let page = URL(string: "https://files.example/page")!

        let normal = folder.appendingPathComponent("run.command")
        try Data("echo hi\n".utf8).write(to: normal)
        DownloadCenter.applyQuarantine(to: normal, sourceURL: source, pageURL: page, isPrivate: false)
        let marked = try XCTUnwrap(try normal.resourceValues(forKeys: [.quarantinePropertiesKey]).quarantineProperties)
        XCTAssertEqual(marked[kLSQuarantineTypeKey as String] as? String, kLSQuarantineTypeWebDownload as String)
        let dataURL = (marked[kLSQuarantineDataURLKey as String] as? URL)?.absoluteString
            ?? marked[kLSQuarantineDataURLKey as String] as? String
        // macOS 27 keeps the source address in the quarantine events database and may not return it here (it reads
        // back nil on 27.2); when it is returned it must be the address without the user name and password.
        if let dataURL {
            XCTAssertEqual(dataURL, "https://files.example/run.command", "Credentials are dropped")
        }
        XCTAssertFalse(marked.values.contains { "\($0)".contains("secret") }, "No credentials in the quarantine mark")

        let secret = folder.appendingPathComponent("private.command")
        try Data("echo hi\n".utf8).write(to: secret)
        DownloadCenter.applyQuarantine(to: secret, sourceURL: source, pageURL: page, isPrivate: true)
        let privateMark = try XCTUnwrap(try secret.resourceValues(forKeys: [.quarantinePropertiesKey]).quarantineProperties)
        XCTAssertNotNil(privateMark[kLSQuarantineTypeKey as String])
        XCTAssertNil(privateMark[kLSQuarantineDataURLKey as String], "A private download names no address")
        XCTAssertNil(privateMark[kLSQuarantineOriginURLKey as String])
    }

    /// SEC-W1 (nightly 2026-12-14): an address an extension loads (`tabs.update` / `tabs.create`) is not typed: another
    /// app's scheme asks first ("An extension wants to open …") and nothing is handed over until Allow.
    func testExtensionLoadOfAnotherAppsSchemeAsksFirst() async throws {
        let probe = URL(string: "facetime:extension@example.com")!
        try XCTSkipIf(NSWorkspace.shared.urlForApplication(toOpen: probe) == nil, "No app opens facetime: here")
        XCTAssertTrue(ExtensionManager.opensAnotherApp(probe))
        XCTAssertFalse(ExtensionManager.opensAnotherApp(URL(string: "https://example.com/")))
        XCTAssertFalse(ExtensionManager.opensAnotherApp(nil))
        let browser = try browser
        let window = try XCTUnwrap(browser.window)
        let engine = try XCTUnwrap(browser.engine as? WebKitTabEngine)
        let tab = try await openTabAndWait(fixtureURL("/en/links"))
        let webTab = try XCTUnwrap(tab as? WebKitTab)
        let before = engine.externallyOpenedURLs.count
        webTab.load(probe, fromExtension: true)
        let asked = await waitUntil(timeout: 5) { self.driver.findView(identifier: "aere.permissionPrompt", in: window) != nil }
        XCTAssertTrue(asked, "The card asks")
        XCTAssertEqual(webTab.externalAppPromptCount, 1)
        XCTAssertEqual(webTab.state.pendingPrompt?.message.hasPrefix("An extension wants to open"), true)
        try await Task.sleep(for: .seconds(0.5))
        XCTAssertEqual(engine.externallyOpenedURLs.count, before, "Nothing handed over without Allow")
        // The same address typed by the person still opens at once.
        webTab.load(probe)
        let opened = await waitUntil(timeout: 3) { engine.externallyOpenedURLs.count == before + 1 }
        XCTAssertTrue(opened)
    }

    /// SEC-W5 (nightly 2026-12-14): a `mailto:` link a script clicks (in the page or a cross-site frame) opens nothing;
    /// the person's own click still opens Mail at once.
    func testMailtoNeedsARealClick() async throws {
        let probe = URL(string: "mailto:w5@example.invalid")!
        try XCTSkipIf(NSWorkspace.shared.urlForApplication(toOpen: probe) == nil, "No app opens mailto: here")
        fixtureServer.registerRoute("/w5/frame") { _ in
            .html("""
            <!doctype html><html><body><a id="m" href="mailto:frame@example.invalid">m</a>
            <script>setTimeout(() => document.getElementById('m').click(), 300);</script></body></html>
            """)
        }
        let frame = fixtureURL("/w5/frame", secondary: true).absoluteString
        fixtureServer.registerRoute("/w5/page") { _ in
            .html("""
            <!doctype html><html><head><meta charset="utf-8"><title>Mail</title></head><body>
            <a id="m" href="mailto:w5@example.invalid" style="display:block;width:200px;height:40px">Mail</a>
            <a id="s" href="mailto:script@example.invalid">s</a>
            <iframe src="\(frame)"></iframe>
            <script>setTimeout(() => document.getElementById('s').click(), 300);</script>
            </body></html>
            """)
        }
        let browser = try browser
        let engine = try XCTUnwrap(browser.engine as? WebKitTabEngine)
        let before = engine.externallyOpenedURLs.count
        let tab = try await openTabAndWait(fixtureURL("/w5/page"))
        try await Task.sleep(for: .seconds(1.5))
        XCTAssertEqual(engine.externallyOpenedURLs.count, before, "Script clicks open nothing")
        XCTAssertGreaterThanOrEqual((tab as? WebKitTab)?.blockedNavigationCount ?? 0, 1)
        let clicked = try await clickElement("#m", in: webView(of: tab))
        XCTAssertTrue(clicked)
        let opened = await waitUntil(timeout: 3) { engine.externallyOpenedURLs.count == before + 1 }
        XCTAssertTrue(opened, "A real click opens Mail at once")
        XCTAssertEqual(engine.externallyOpenedURLs.last?.absoluteString, "mailto:w5@example.invalid")
    }

    /// SEC-W3 (nightly 2026-12-14): the quarantine origin is the page the download started on, even when the page goes
    /// to another site before the last byte lands (the tab's address then is never used).
    func testDownloadOriginIsThePageItStartedOn() async throws {
        fixtureServer.registerRoute("/w3/file.bin") { _ in
            LocalHTTPFixtureServer.HTTPResponse(contentType: "application/octet-stream",
                                                headers: ["Content-Disposition": "attachment; filename=\"w3-origin.bin\""],
                                                body: Data(repeating: 7, count: 64 * 1024), trickle: 2, chunks: 8)
        }
        fixtureServer.registerRoute("/w3/elsewhere") { _ in
            .html("<!doctype html><html><head><title>Elsewhere</title></head><body>elsewhere</body></html>")
        }
        fixtureServer.registerRoute("/w3/start") { _ in
            .html("""
            <!doctype html><html><head><meta charset="utf-8"><title>Start</title></head><body>
            <a id="dl" href="/w3/file.bin" style="display:block;width:200px;height:40px">Get it</a></body></html>
            """)
        }
        let browser = try browser
        let downloads = browser.engine.downloads
        let start = fixtureURL("/w3/start")
        let elsewhere = fixtureURL("/w3/elsewhere", secondary: true)
        let tab = try await openTabAndWait(start)
        let web = try webView(of: tab)
        let before = downloads.items.count
        let clicked = try await clickElement("#dl", in: web)
        XCTAssertTrue(clicked)
        let started = await waitUntil(timeout: 5) { downloads.items.count > before }
        XCTAssertTrue(started, "The download started")
        let item = try XCTUnwrap(downloads.items.last)
        _ = try? await evaluateJavaScript("location.href = '\(elsewhere.absoluteString)'; 0", in: web)
        let moved = await waitForLoad(of: tab, title: "Elsewhere")
        XCTAssertTrue(moved, "The page went elsewhere while the file was still coming")
        let finished = await waitUntil(timeout: 15) { item.status == .finished }
        XCTAssertTrue(finished)
        XCTAssertEqual(item.pageURL?.path, "/w3/start", "Recorded when the download started")
        let file = try XCTUnwrap(item.destination)
        defer { try? FileManager.default.removeItem(at: file) }
        let mark = try XCTUnwrap(try file.resourceValues(forKeys: [.quarantinePropertiesKey]).quarantineProperties)
        let origin = (mark[kLSQuarantineOriginURLKey as String] as? URL)?.absoluteString
            ?? mark[kLSQuarantineOriginURLKey as String] as? String
        // As with the data address (EN-4 above), macOS may keep the origin elsewhere; when it is returned it is the start.
        if let origin {
            XCTAssertEqual(URL(string: origin)?.path, "/w3/start", origin)
            XCTAssertNotEqual(origin, elsewhere.absoluteString)
        }
    }

    /// EX-3 / EN-6: a web page may only open an extension page the manifest lists as web-accessible for its site.
    func testExtensionPageWebAccessibleMatching() {
        XCTAssertTrue(ExtensionManager.resourceGlob("images/*", matches: "images/logo.png"))
        XCTAssertTrue(ExtensionManager.resourceGlob("/blocked.html", matches: "blocked.html"))
        XCTAssertFalse(ExtensionManager.resourceGlob("images/*", matches: "options.html"))
        XCTAssertFalse(ExtensionManager.resourceGlob("a.html", matches: "aXhtml"), "a dot is literal")
        let page = URL(string: "https://news.example.com/story")
        XCTAssertTrue(ExtensionManager.matchPattern("<all_urls>", matches: page))
        XCTAssertTrue(ExtensionManager.matchPattern("*://*.example.com/*", matches: page))
        XCTAssertTrue(ExtensionManager.matchPattern("https://news.example.com/*", matches: page))
        XCTAssertFalse(ExtensionManager.matchPattern("https://other.test/*", matches: page))
        XCTAssertFalse(ExtensionManager.matchPattern("*://*.example.com/*", matches: URL(string: "https://evilexample.com/")))
        XCTAssertFalse(ExtensionManager.matchPattern("*://*/*", matches: nil))
    }
}
