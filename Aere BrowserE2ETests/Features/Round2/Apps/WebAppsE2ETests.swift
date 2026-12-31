@testable import Aere_Browser
import AppKit
import Foundation
import WebKit
import XCTest

/// (Apps 2026-12-10) Web apps ("Add to Dock…"). User story: I open a site I use every day, choose Add to Dock… from
/// the Command Bar (or the tab's / page's right-click menu); a card shows the name and icon the site's manifest gives;
/// I rename it and press Add. It opens in its own window with no sidebar, a title strip in the site's theme colour,
/// and my cookies. Links to other places open in my browser (Air Traffic Control first); links inside it stay. Its
/// window comes back where I left it; a Dock launcher in Applications ▸ Aere Web Apps opens it. Manage Web Apps
/// renames, re-icons, reveals and removes (two presses). Private windows refuse it and write nothing; another profile
/// lists only its own apps.
///
/// Launchers go to `<test storage>/WebAppLaunchers` (never ~/Applications); nothing is launched, the Dock is never
/// touched, "Show in Finder" is recorded and the icon picker is answered by a hook.
@MainActor
final class WebAppsE2ETests: AereE2ETestCase {
    override func tearDownWithError() throws {
        WebAppCenter.resetForTests()
        try super.tearDownWithError()
    }

    // MARK: Fixture site

    /// A solid square PNG.
    nonisolated static func png(side: Int, red: CGFloat, green: CGFloat, blue: CGFloat) -> Data {
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        let ctx = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(CGColor(srgbRed: red, green: green, blue: blue, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: side, height: side))
        let rep = NSBitmapImageRep(cgImage: ctx.makeImage()!)
        return rep.representation(using: .png, properties: [:])!
    }

    nonisolated static func page(_ title: String, _ head: String = "", _ body: String = "") -> LocalHTTPFixtureServer.HTTPResponse {
        .html("<!doctype html><html><head><meta charset=\"utf-8\"><title>\(title)</title>\(head)</head><body>\(body)</body></html>")
    }

    /// The mail app: manifest (name, start_url with a query, scope /wa/app/, theme colour, 512 px icon), links in
    /// and out of the scope, to another site, and a new-window link in the scope.
    func registerSite() {
        let icon = Self.png(side: 512, red: 0.85, green: 0.1, blue: 0.1)
        let elsewhere = fixtureURL("/wa/elsewhere", secondary: true).absoluteString
        fixtureServer.registerRoute("/wa/app/index.html") { _ in
            Self.page("Fixture Mail",
                 "<link rel=\"manifest\" href=\"/wa/app/manifest.json\"><meta name=\"theme-color\" content=\"#1f6feb\">",
                 """
                 <a id="in-scope" href="/wa/app/inbox">Inbox</a>
                 <a id="out-path" href="/wa/other">Other</a>
                 <a id="out-site" href="\(elsewhere)">Elsewhere</a>
                 <a id="blank-in" href="/wa/app/inbox?blank=1" target="_blank">Inbox in a new window</a>
                 """)
        }
        fixtureServer.registerRoute("/wa/app/manifest.json") { _ in
            .init(contentType: "application/manifest+json", body: Data("""
                {"name": "Fixture Mail App", "short_name": "Mail", "start_url": "/wa/app/index.html?source=pwa",
                 "scope": "/wa/app/", "theme_color": "#1f6feb", "display": "standalone",
                 "icons": [{"src": "/wa/app/icon-512.png", "sizes": "512x512", "type": "image/png"}]}
                """.utf8))
        }
        fixtureServer.registerRoute("/wa/app/icon-512.png") { _ in .init(contentType: "image/png", body: icon) }
        fixtureServer.registerRoute("/wa/app/inbox") { _ in Self.page("Inbox", "", "<p id=\"inbox\">Inbox</p>") }
        fixtureServer.registerRoute("/wa/other") { _ in Self.page("Other Page", "", "<p>Other</p>") }
        fixtureServer.registerRoute("/wa/elsewhere") { _ in Self.page("Elsewhere", "", "<p>Elsewhere</p>") }
    }

    var center: WebAppCenter { WebAppCenter.shared }
    var storageRoot: URL { AereAppController.shared.launchOptions.isolatedStorageRoot }
    var launcherRoot: URL { storageRoot.appendingPathComponent("WebAppLaunchers", isDirectory: true) }

    func card(in window: NSWindow) -> WebAppCard? {
        driver.findView(identifier: "aere.webAppCard", in: window) as? WebAppCard
    }

    /// Discovery + create straight through the center (for scenarios about the app, not the card).
    func makeApp(from tab: BrowserTabHandle, profileID: UUID, name: String? = nil) async throws -> WebAppRecord {
        let draft = try await XCTUnwrapAsync(await center.discover(tab: tab, profileID: profileID))
        let app = try XCTUnwrap(center.create(from: draft, name: name ?? draft.name, open: false))
        await center.waitUntilIdle()
        return try XCTUnwrap(center.app(app.id))
    }

    func XCTUnwrapAsync<T>(_ value: @autoclosure () async throws -> T?) async throws -> T {
        let result = try await value()
        return try XCTUnwrap(result)
    }

    func appWindow(_ id: UUID) -> WebAppWindowController? { center.window(of: id) }

    private func srgb(_ color: NSColor?) -> (Int, Int, Int) {
        guard let c = color?.usingColorSpace(.sRGB) else { return (-1, -1, -1) }
        return (Int((c.redComponent * 255).rounded()), Int((c.greenComponent * 255).rounded()), Int((c.blueComponent * 255).rounded()))
    }

    // MARK: Scenarios

    /// The whole story through real controls: Command Bar → card prefilled from the manifest → typed name → Add →
    /// app window (no sidebar, theme strip, start_url, shared cookies, credential-less manifest fetch) → launcher on
    /// disk → frame remembered → launch address fronts the open window → after a relaunch the app and frame are back.
    func testAddToDockFromCommandBarOpensAppWindowWritesLauncherAndRemembersFrame() async throws {
        let storageID = UUID()
        let window = relaunchSession(storageID: storageID)
        registerSite()
        let browser = try browser
        let tab = try await openTabAndWait(fixtureURL("/wa/app/index.html"))
        _ = try await evaluateJavaScript("document.cookie = 'wa_session=signed-in; path=/'; 0", in: webView(of: tab))

        var created: WebAppRecord?
        try await scenario("card prefilled from the manifest, renamed by typing, Add") {
            try runCommand("add to dock", in: browser)
            let shown = await waitUntil { self.card(in: window) != nil }
            XCTAssertTrue(shown, "aere.webAppCard opens")
            let card = try XCTUnwrap(card(in: window))
            let ready = await waitUntil(timeout: 10) { card.accessibilityValue() as? String == "ready" }
            XCTAssertTrue(ready, "The site has been read")
            let field = try textField("aere.webAppCard.name", in: window)
            XCTAssertEqual(field.stringValue, "Fixture Mail App", "Name from the manifest")
            XCTAssertEqual(card.iconView.accessibilityValue() as? String, "manifest", "Icon from the manifest")
            XCTAssertEqual(card.draft.startURL.path, "/wa/app/index.html")
            XCTAssertEqual(card.draft.startURL.query, "source=pwa")
            XCTAssertEqual(card.draft.scope.path(percentEncoded: false), "/wa/app/")
            XCTAssertEqual(card.draft.themeColor, "#1f6feb")
            // Aere's own fetches (URLSession: "CFNetwork" in the user agent; WebKit may read the manifest itself too).
            let ours = fixtureServer.recordedRequests.filter { $0.headers["user-agent"]?.contains("CFNetwork") == true }
            XCTAssertTrue(ours.contains { $0.path == "/wa/app/manifest.json" })
            XCTAssertTrue(ours.contains { $0.path == "/wa/app/icon-512.png" })
            for request in ours {
                XCTAssertNil(request.headers["cookie"], "No cookie on \(request.path)")
                XCTAssertNil(request.headers["referer"], "No Referer on \(request.path)")
            }
            saveSnapshot(window: window, "webapps-card")
            driver.typeText("My Mail", into: field)
            press("aere.webAppCard.add", in: window)
            let gone = await waitUntil { self.card(in: window) == nil }
            XCTAssertTrue(gone, "The card closes")
            created = center.apps(of: browser.currentSpace.profileID).first
            XCTAssertEqual(created?.name, "My Mail")
        }
        let app = try XCTUnwrap(created)

        try await scenario("own window: no sidebar, theme-coloured strip, start_url, the profile's cookies") {
            let controller = try XCTUnwrap(appWindow(app.id))
            let appWin = try XCTUnwrap(controller.window)
            XCTAssertEqual(appWin.identifier?.rawValue, "aere.webAppWindow")
            XCTAssertNil(driver.findView(identifier: "aere.sidebar", in: appWin), "No sidebar")
            XCTAssertNil(driver.findView(identifier: "aere.commandBarInput", in: appWin))
            XCTAssertNotNil(driver.findView(identifier: "aere.webApp.back", in: appWin))
            XCTAssertNotNil(driver.findView(identifier: "aere.webApp.reload", in: appWin))
            XCTAssertEqual(controller.titleStrip.name, "My Mail")
            let loaded = await waitForLoad(of: controller.tab, title: "Fixture Mail")
            XCTAssertTrue(loaded)
            XCTAssertEqual(controller.tab.state.url?.query, "source=pwa", "Opens at start_url")
            appWin.layoutIfNeeded()
            appWin.displayIfNeeded()
            let bitmap = try XCTUnwrap(driver.captureBitmap(forViewWithIdentifier: "aere.webAppTitleStrip", in: appWin))
            let (r, g, b) = srgb(driver.srgbColor(in: bitmap, x: bitmap.pixelsWide - 20, y: bitmap.pixelsHigh / 3))
            XCTAssertEqual(r, 31, accuracy: 4)
            XCTAssertEqual(g, 111, accuracy: 4)
            XCTAssertEqual(b, 235, accuracy: 4)
            XCTAssertTrue(controller.titleStrip.usesLightText, "White text on a dark blue strip")
            let cookie = try await evaluateJavaScript("document.cookie", in: webView(of: controller.tab)) as? String
            XCTAssertEqual(cookie, "wa_session=signed-in", "Signed in already: the profile's data store")
            saveSnapshot(window: appWin, "webapps-window")
        }

        try await scenario("launcher bundle: script, ids, icon, signature, inside the test root") {
            await center.waitUntilIdle()
            let record = try XCTUnwrap(center.app(app.id))
            let path = try XCTUnwrap(record.launcherPath)
            let bundle = URL(fileURLWithPath: path)
            XCTAssertTrue(WebAppLauncherWriter.isInside(bundle, root: launcherRoot), "Never outside the test root")
            XCTAssertEqual(bundle.lastPathComponent, "My Mail.app")
            let host = AereBuildIdentity.current.bundleIdentifier
            let info = try XCTUnwrap(NSDictionary(contentsOf: bundle.appendingPathComponent("Contents/Info.plist")) as? [String: Any])
            XCTAssertEqual(info["CFBundleIdentifier"] as? String, "\(host).webapp.\(app.id.uuidString.lowercased())")
            XCTAssertEqual(info["CFBundleName"] as? String, "My Mail")
            XCTAssertEqual(info["AereWebAppID"] as? String, app.id.uuidString)
            XCTAssertEqual(info["CFBundleIconFile"] as? String, "AppIcon")
            XCTAssertEqual(info["LSMinimumSystemVersion"] as? String, "26.0")
            let executable = bundle.appendingPathComponent("Contents/MacOS/launcher")
            XCTAssertTrue(FileManager.default.isExecutableFile(atPath: executable.path))
            let script = try String(contentsOf: executable, encoding: .utf8)
            XCTAssertTrue(script.hasPrefix("#!/bin/sh\n"))
            // (Polish 2026-12-13) Launcher v2: finds the maker by bundle id, `open -b` only as the last resort.
            XCTAssertTrue(script.contains(WebAppLauncherWriter.scriptMarker))
            XCTAssertTrue(script.contains("id='\(host)'\nurl='aere-webapp://open?id=\(app.id.uuidString)'"), script)
            XCTAssertTrue(script.contains("run /usr/bin/open -b \"$id\" \"$url\""), script)
            let icns = try Data(contentsOf: bundle.appendingPathComponent("Contents/Resources/AppIcon.icns"))
            XCTAssertEqual(String(decoding: icns.prefix(4), as: UTF8.self), "icns")
            XCTAssertTrue(WebAppLauncherWriter.isSigned(bundle), "Ad-hoc signed")
            let iconFile = try XCTUnwrap(center.iconURL(of: record))
            XCTAssertTrue(iconFile.path.hasPrefix(storageRoot.appendingPathComponent("WebApps/\(record.profileID.uuidString)").path))
            XCTAssertNotNil(NSImage(contentsOf: iconFile))
            let home = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications").path
            XCTAssertFalse(path.hasPrefix(home), "Nothing in ~/Applications under tests")
        }

        let frame = NSRect(x: 140, y: 160, width: 820, height: 600)
        try await scenario("frame remembered; the launch address fronts an open window and reopens a closed one") {
            let controller = try XCTUnwrap(appWindow(app.id))
            let appWin = try XCTUnwrap(controller.window)
            appWin.setFrame(frame, display: false)
            XCTAssertTrue(center.handle(url: WebAppLauncherWriter.launchURL(for: app.id)))
            XCTAssertTrue(appWindow(app.id) === controller, "Already open: the same window comes forward")
            XCTAssertEqual(NSApp.windows.filter { $0.identifier?.rawValue == "aere.webAppWindow" && $0.isVisible }.count, 1)
            appWin.close()
            let closed = await waitUntil { self.appWindow(app.id) == nil }
            XCTAssertTrue(closed)
            XCTAssertTrue(center.handle(url: WebAppLauncherWriter.launchURL(for: app.id)))
            let reopened = try XCTUnwrap(appWindow(app.id)?.window)
            XCTAssertEqual(reopened.frame.size.width, frame.width, accuracy: 1)
            XCTAssertEqual(reopened.frame.size.height, frame.height, accuracy: 1)
            XCTAssertEqual(reopened.frame.origin.x, frame.origin.x, accuracy: 1)
            XCTAssertEqual(reopened.frame.origin.y, frame.origin.y, accuracy: 1)
            // Bad addresses are ours but refused; other schemes aren't ours.
            XCTAssertTrue(center.handle(url: URL(string: "aere-webapp://open?id=nope")!))
            XCTAssertTrue(center.handle(url: URL(string: "aere-webapp://open?id=\(UUID().uuidString)")!))
            XCTAssertTrue(center.handle(url: URL(string: "aere-webapp://delete?id=\(app.id.uuidString)")!))
            XCTAssertEqual(center.refusedLaunchURLs.count, 3)
            XCTAssertFalse(center.handle(url: URL(string: "https://example.com/")!))
        }

        try await scenario("after a relaunch the app, its launcher and its frame are back") {
            relaunchSession(storageID: storageID)
            await center.waitUntilIdle()
            let record = try XCTUnwrap(center.app(app.id), "Saved in web_apps")
            XCTAssertEqual(record.name, "My Mail")
            XCTAssertTrue(FileManager.default.fileExists(atPath: try XCTUnwrap(record.launcherPath)))
            XCTAssertTrue(center.handle(url: WebAppLauncherWriter.launchURL(for: app.id)))
            let reopened = try XCTUnwrap(appWindow(app.id)?.window)
            XCTAssertEqual(reopened.frame.size.width, frame.width, accuracy: 1)
            XCTAssertEqual(reopened.frame.origin.x, frame.origin.x, accuracy: 1)
        }
    }

    /// Links: in the scope they stay in the app (also target=_blank); outside it (another path or another site) they
    /// open in the browser, with an Air Traffic Control rule choosing the Space; ⌘[ / ⌘T in the app window.
    func testOutOfScopeLinksOpenInTheBrowserAndInScopeLinksStay() async throws {
        let window = relaunchSession(storageID: nil)
        registerSite()
        let browser = try browser
        let tab = try await openTabAndWait(fixtureURL("/wa/app/index.html"))
        let app = try await makeApp(from: tab, profileID: browser.currentSpace.profileID)
        let controller = try XCTUnwrap(center.open(app.id))
        let appTab = controller.tab
        let start = await waitForLoad(of: appTab, title: "Fixture Mail")
        XCTAssertTrue(start)
        let appWebView = try webView(of: appTab)
        let browserTabs = browser.workspace.todayItems(in: browser.currentSpace).count

        try await scenario("a link in the scope stays in the app") {
            let clicked = try await clickElement("#in-scope", in: appWebView)
            XCTAssertTrue(clicked)
            let inbox = await waitForLoad(of: appTab, title: "Inbox")
            XCTAssertTrue(inbox)
            XCTAssertEqual(browser.workspace.todayItems(in: browser.currentSpace).count, browserTabs, "No browser tab")
            XCTAssertNil(controller.titleStrip.outsideHost)
            // The real ⌘[ goes back in the app window.
            let appWin = try XCTUnwrap(controller.window)
            XCTAssertTrue(driver.sendKeyEquivalent(characters: "[", modifierFlags: .command, keyCode: 33, in: appWin))
            let back = await waitForLoad(of: appTab, title: "Fixture Mail")
            XCTAssertTrue(back)
        }

        try await scenario("a link outside the scope (same site, other path) opens in the browser; the app stays") {
            let clicked = try await clickElement("#out-path", in: appWebView)
            XCTAssertTrue(clicked)
            let routed = await waitUntil { self.center.routedOutOfScope.contains { $0.path == "/wa/other" } }
            XCTAssertTrue(routed)
            let inBrowser = await waitUntil { browser.selectedTab?.state.url?.path == "/wa/other" }
            XCTAssertTrue(inBrowser, "A new tab in the browser")
            try? await Task.sleep(for: .milliseconds(300))
            XCTAssertEqual(appTab.state.url?.path, "/wa/app/index.html", "The app didn't navigate")
        }

        try await scenario("another site goes where an Flight Paths rule sends it") {
            let routedSpace = try browser.workspace.createSpace(name: "Routed", theme: .blue, profileID: browser.currentSpace.profileID)
            try browser.workspace.airTraffic.addRule(kind: .host, pattern: "localhost", targetSpaceID: routedSpace.id)
            let clicked = try await clickElement("#out-site", in: appWebView)
            XCTAssertTrue(clicked)
            let there = await waitUntil(timeout: 8) {
                browser.currentSpace.id == routedSpace.id && browser.selectedTab?.state.url?.path == "/wa/elsewhere"
            }
            XCTAssertTrue(there, "Opened in the rule's Space")
            XCTAssertEqual(appTab.state.url?.path, "/wa/app/index.html")
        }

        try await scenario("a new-window link in the scope loads in the app; ⌘T does nothing here") {
            let before = browser.workspace.todayItems(in: browser.currentSpace).count
            let clicked = try await clickElement("#blank-in", in: appWebView)
            XCTAssertTrue(clicked)
            let inbox = await waitUntil(timeout: 8) { appTab.state.url?.query == "blank=1" && !appTab.state.isLoading }
            XCTAssertTrue(inbox, "Loaded in place")
            XCTAssertEqual(browser.workspace.todayItems(in: browser.currentSpace).count, before)
            let appWin = try XCTUnwrap(controller.window)
            XCTAssertTrue(driver.sendKeyEquivalent(characters: "t", modifierFlags: .command, keyCode: 17, in: appWin))
            XCTAssertEqual(controller.ignoredKeys, 1)
            XCTAssertEqual(browser.workspace.todayItems(in: browser.currentSpace).count, before)
        }

        try await scenario("⌘+ and ⌘0 are the website's zoom, as in the browser, and stay for the next time") {
            let appWin = try XCTUnwrap(controller.window), profile = browser.currentSpace.profileID
            for _ in 0..<2 { XCTAssertTrue(driver.sendKeyEquivalent(characters: "=", modifierFlags: .command, in: appWin)) }
            XCTAssertEqual(appTab.pageZoom, 1.25, accuracy: 0.001)
            XCTAssertEqual(browser.workspace.pageZoom(for: appTab.state.url, profileID: profile), 1.25, accuracy: 0.001)
            let said = appWin.contentView?.subviews.compactMap { $0 as? ZoomIndicatorView }.first
            XCTAssertEqual(said?.accessibilityValue() as? String, "125 %")
            XCTAssertTrue(driver.sendKeyEquivalent(characters: "0", modifierFlags: .command, in: appWin))
            XCTAssertEqual(browser.workspace.pageZoom(for: appTab.state.url, profileID: profile), 1, accuracy: 0.001)
        }

        try await scenario("a scripted navigation away stays in the app (sign-in pages) and the strip names the host") {
            _ = try await evaluateJavaScript("location.href = '/wa/other'; 0", in: appWebView)
            let away = await waitForLoad(of: appTab, title: "Other Page")
            XCTAssertTrue(away)
            let shown = await waitUntil { controller.titleStrip.outsideHost != nil }
            XCTAssertTrue(shown)
            XCTAssertEqual(controller.titleStrip.outsideHost, appTab.state.url?.host(percentEncoded: false))
        }
        _ = window
    }

    /// Hostile and missing manifests never break "Add to Dock…": each falls back to what the page itself offers.
    /// Also the tab row's and the page's right-click items open the card.
    func testHostileManifestsFallBackSafelyAndMenusOpenTheCard() async throws {
        let window = relaunchSession(storageID: nil)
        let browser = try browser
        let other = fixtureURL("/wa/elsewhere", secondary: true).absoluteString
        let hugeIcon = Self.png(side: 4096, red: 0.1, green: 0.6, blue: 0.1)
        let pad = String(repeating: " ", count: 300 * 1024)
        func site(_ name: String, manifest: LocalHTTPFixtureServer.HTTPResponse?, linksManifest: Bool = true) {
            let link = linksManifest ? "<link rel=\"manifest\" href=\"/wa/h/\(name)/manifest.json\">" : ""
            fixtureServer.registerRoute("/wa/h/\(name)/index.html") { _ in Self.page("Hostile \(name)", link, "<p>\(name)</p>") }
            if let manifest { fixtureServer.registerRoute("/wa/h/\(name)/manifest.json") { _ in manifest } }
        }
        func json(_ text: String) -> LocalHTTPFixtureServer.HTTPResponse { .init(contentType: "application/json", body: Data(text.utf8)) }
        site("huge", manifest: json("{\"name\": \"Huge\"\(pad)}"))
        site("cross", manifest: json("{\"name\": \"Cross\", \"start_url\": \"\(other)\"}"))
        site("js", manifest: json("{\"name\": \"Script\", \"start_url\": \"javascript:alert(1)\", \"scope\": \"javascript:alert(2)\"}"))
        site("scope", manifest: json("{\"name\": \"Scoped\", \"start_url\": \"/wa/h/scope/app/\", \"scope\": \"/wa/h/other/\"}"))
        site("svg", manifest: json("{\"name\": \"Vector\", \"icons\": [{\"src\": \"/wa/h/svg/icon.svg\", \"type\": \"image/svg+xml\", \"sizes\": \"any\"}]}"))
        site("badicons", manifest: json("""
            {"name": "Bad Icons", "icons": [{"src": "/wa/h/badicons/page.png", "sizes": "512x512", "type": "image/png"},
                                            {"src": "/wa/h/badicons/huge.png", "sizes": "4096x4096", "type": "image/png"}]}
            """))
        fixtureServer.registerRoute("/wa/h/badicons/page.png") { _ in Self.page("Not an image") }
        fixtureServer.registerRoute("/wa/h/badicons/huge.png") { _ in .init(contentType: "image/png", body: hugeIcon) }
        fixtureServer.registerRoute("/wa/h/scope/app/") { _ in Self.page("Scoped start") }
        site("missing", manifest: nil)
        site("html", manifest: .html("<p>not a manifest</p>"))
        site("none", manifest: nil, linksManifest: false)
        let profileID = browser.currentSpace.profileID

        func draft(_ name: String) async throws -> WebAppDraft {
            let tab = try await openTabAndWait(fixtureURL("/wa/h/\(name)/index.html"))
            return try await XCTUnwrapAsync(await center.discover(tab: tab, profileID: profileID))
        }
        let pagePath: (String) -> String = { "/wa/h/\($0)/index.html" }

        try await scenario("a manifest over 256 KB is not read") {
            let d = try await draft("huge")
            XCTAssertTrue(d.notes.contains("manifest:too-large"), "\(d.notes)")
            XCTAssertEqual(d.name, "Hostile huge")
            XCTAssertEqual(d.startURL.path, pagePath("huge"))
        }
        try await scenario("a start_url on another origin is ignored") {
            let d = try await draft("cross")
            XCTAssertTrue(d.notes.contains("start_url:cross-origin"), "\(d.notes)")
            XCTAssertEqual(d.startURL.path, pagePath("cross"))
            XCTAssertEqual(d.startURL.host(percentEncoded: false), "127.0.0.1")
            XCTAssertEqual(d.name, "Cross")
        }
        try await scenario("javascript: start_url and scope are ignored") {
            let d = try await draft("js")
            XCTAssertTrue(d.notes.contains("start_url:not-web"), "\(d.notes)")
            XCTAssertTrue(d.notes.contains("scope:not-web"), "\(d.notes)")
            XCTAssertEqual(d.startURL.scheme, "http")
            XCTAssertEqual(d.startURL.path, pagePath("js"))
        }
        try await scenario("a scope that doesn't contain start_url is replaced by start_url's folder") {
            let d = try await draft("scope")
            XCTAssertTrue(d.notes.contains("scope:excludes-start"), "\(d.notes)")
            XCTAssertEqual(d.startURL.path(percentEncoded: false), "/wa/h/scope/app/")
            XCTAssertEqual(d.scope.path(percentEncoded: false), "/wa/h/scope/app/")
        }
        try await scenario("SVG, non-image and oversized icons are refused; the page's own icon or an initial is used") {
            let svg = try await draft("svg")
            XCTAssertTrue(svg.notes.contains("icon:svg"), "\(svg.notes)")
            XCTAssertNotEqual(svg.iconSource, .manifest)
            XCTAssertNotNil(svg.iconPNG, "Still an icon (favicon or initial)")
            XCTAssertEqual(fixtureServer.requestCount(matchingPath: "/wa/h/svg/icon.svg"), 0, "SVG never fetched")
            let bad = try await draft("badicons")
            XCTAssertTrue(bad.notes.contains("icons:unusable"), "\(bad.notes)")
            XCTAssertNotEqual(bad.iconSource, .manifest)
        }
        try await scenario("a missing manifest, an HTML manifest and no manifest at all fall back to title + favicon") {
            let missing = try await draft("missing")
            XCTAssertTrue(missing.notes.contains("manifest:http-error"), "\(missing.notes)")
            XCTAssertEqual(missing.name, "Hostile missing")
            let html = try await draft("html")
            XCTAssertTrue(html.notes.contains("manifest:not-json"), "\(html.notes)")
            let none = try await draft("none")
            XCTAssertTrue(none.notes.contains("no-manifest"), "\(none.notes)")
            XCTAssertEqual(none.name, "Hostile none")
            XCTAssertEqual(none.scope.path(percentEncoded: false), "/wa/h/none/")
            XCTAssertNil(none.manifestURL)
        }
        try await scenario("a hostile-site app is still made safely: start in scope, same origin") {
            let d = try await draft("cross")
            let app = try XCTUnwrap(center.create(from: d, name: "  Cross\u{202E}App\n ", open: false))
            XCTAssertEqual(app.name, "CrossApp", "Control and bidi characters dropped")
            XCTAssertTrue(WebAppManifestParser.isWithin(app.startURL, scope: app.scope))
            XCTAssertNil(center.create(from: d, name: "  \u{200B} ", open: false), "A name that cleans to nothing is refused")
            await center.waitUntilIdle()
        }

        try await scenario("the tab row's and the page's right-click items open the card") {
            registerSite()
            let tab = try await openTabAndWait(fixtureURL("/wa/app/index.html"))
            XCTAssertTrue(menuIdentifiers(for: .item(tab.id), in: browser).contains("aere.menu.addToDock"))
            try chooseMenuItem("aere.menu.addToDock", for: .item(tab.id), in: browser)
            let shown = await waitUntil { self.card(in: window) != nil }
            XCTAssertTrue(shown)
            press("aere.webAppCard.cancel", in: window)
            let gone = await waitUntil { self.card(in: window) == nil }
            XCTAssertTrue(gone)
            let pageMenu = try pageMenu(for: tab, in: browser)
            XCTAssertNotNil(pageMenu.item(withIdentifier: "aere.menu.addToDock"))
            try choosePageMenuItem("aere.menu.addToDock", for: tab, in: browser)
            let again = await waitUntil { self.card(in: window) != nil }
            XCTAssertTrue(again)
        }
    }

    /// Manage Web Apps: only this profile's apps; rename (launcher renamed), new icon (hooked picker), Show in Finder
    /// (recorded), Remove with two presses (launcher, icon and window go); deleting a profile removes its apps' files.
    func testManageCardRenamesReiconsRemovesAndProfilesStaySeparate() async throws {
        let window = relaunchSession(storageID: nil)
        registerSite()
        let browser = try browser
        let tab = try await openTabAndWait(fixtureURL("/wa/app/index.html"))
        let personal = browser.currentSpace.profileID
        let app = try await makeApp(from: tab, profileID: personal, name: "Mail")
        let (work, _) = try makeWorkSpace(in: browser)
        let workApp = try await makeApp(from: tab, profileID: work.id, name: "Work Mail")
        center.open(app.id)
        let oldLauncher = try XCTUnwrap(app.launcherPath)

        try runCommand("manage web apps", in: browser)
        let shown = await waitUntil { self.driver.findView(identifier: "aere.webAppsCard", in: window) != nil }
        XCTAssertTrue(shown)
        let manage = try XCTUnwrap(driver.findView(identifier: "aere.webAppsCard", in: window) as? WebAppsCard)
        saveSnapshot(window: window, "webapps-manage")

        scenario("only this profile's apps are listed") {
            XCTAssertEqual(manage.rows.map(\.id), [app.id])
            XCTAssertNil(driver.findView(identifier: "aere.webApps.name.\(workApp.id.uuidString)", in: window))
            XCTAssertEqual(center.apps(of: work.id).map(\.id), [workApp.id])
        }

        try await scenario("the row's right-click menu") {
            let name = try textField("aere.webApps.name.\(app.id.uuidString)", in: window)
            XCTAssertTrue(window.makeFirstResponder(nil))
            let icon = try XCTUnwrap(driver.findView(identifier: "aere.webApps.iconImage.\(app.id.uuidString)", in: window))
            let menu = try rightClickMenu(on: icon)
            XCTAssertEqual(ItemMenuRule.problems(in: menu, needs: [.open, .rename, .delete]), [])
            try press("aere.menu.renameWebApp", in: menu)
            _ = await waitUntil { name.currentEditor() != nil }
            XCTAssertNotNil(name.currentEditor(), "Rename… puts the cursor in its name, and it stays there")
            try press("aere.menu.removeWebApp", in: menu)
            XCTAssertTrue(ItemDeleteConfirm.last?.questionLabel.stringValue.hasPrefix("Remove “") ?? false)
            ItemDeleteConfirm.last?.cancel()
            XCTAssertNotNil(center.app(app.id))
            // (Managing things) The keys on the row: ⌫ asks, Return goes to the name.
            let row = manage.rows[0].view
            XCTAssertTrue(window.makeFirstResponder(row))
            let askedBefore = ItemDeleteConfirm.last
            driver.pressKey("\u{7F}", keyCode: 51, in: window)
            XCTAssertFalse(ItemDeleteConfirm.last === askedBefore, "⌫ asks")
            ItemDeleteConfirm.last?.cancel()
            XCTAssertTrue(window.makeFirstResponder(row))
            driver.pressKey("\r", keyCode: 36, in: window)
            let typing = await waitUntil { name.currentEditor() != nil }
            XCTAssertTrue(typing, "Return puts the cursor in its name")
        }

        try await scenario("rename with Return: window strip and launcher follow") {
            let field = try textField("aere.webApps.name.\(app.id.uuidString)", in: window)
            driver.typeText("Team Mail", into: field)
            XCTAssertTrue(driver.performTextCommand(#selector(NSResponder.insertNewline(_:)), in: field))
            XCTAssertEqual(center.app(app.id)?.name, "Team Mail")
            XCTAssertEqual(appWindow(app.id)?.titleStrip.name, "Team Mail")
            await center.waitUntilIdle()
            let path = try XCTUnwrap(center.app(app.id)?.launcherPath)
            XCTAssertEqual(URL(fileURLWithPath: path).lastPathComponent, "Team Mail.app")
            XCTAssertFalse(FileManager.default.fileExists(atPath: oldLauncher), "The old launcher is gone")
        }

        try await scenario("a new icon from the picker (hooked)") {
            let before = try Data(contentsOf: try XCTUnwrap(center.iconURL(of: try XCTUnwrap(center.app(app.id)))))
            let file = storageRoot.appendingPathComponent("chosen-icon.png")
            try Self.png(side: 256, red: 0.1, green: 0.7, blue: 0.2).write(to: file)
            WebAppCenter.iconFileResponder = { file }
            press("aere.webApps.icon.\(app.id.uuidString)", in: window)
            await center.waitUntilIdle()
            let after = try Data(contentsOf: try XCTUnwrap(center.iconURL(of: try XCTUnwrap(center.app(app.id)))))
            XCTAssertNotEqual(before, after)
            let rep = try XCTUnwrap(NSBitmapImageRep(data: after))
            let (r, g, b) = srgb(driver.srgbColor(in: rep, x: rep.pixelsWide / 2, y: rep.pixelsHigh / 2))
            XCTAssertTrue(g > 150 && r < 60 && b < 90, "The chosen green icon (\(r),\(g),\(b))")
            XCTAssertNotNil(manage.rows.first { $0.id == app.id }?.iconView.image, "Row icon updates after async decode")
        }

        scenario("Show in Finder is recorded, never performed") {
            let reveal = "aere.webApps.reveal.\(app.id.uuidString)"
            // The list is rebuilt after the icon change; the launcher path is known by now.
            press(reveal, in: window)
            XCTAssertEqual(center.revealedPaths.last?.path, center.app(app.id)?.launcherPath)
        }

        try await scenario("Remove… asks; then launcher, icon, window and row go") {
            let record = try XCTUnwrap(center.app(app.id))
            let launcher = try XCTUnwrap(record.launcherPath)
            let icon = try XCTUnwrap(center.iconURL(of: record))
            let remove = "aere.webApps.remove.\(app.id.uuidString)"
            press(remove, in: window)
            let ask = try XCTUnwrap(ItemDeleteConfirm.last)
            XCTAssertTrue(ask.questionLabel.stringValue.hasPrefix("Remove “\(record.name)”? Its app goes"), ask.questionLabel.stringValue)
            ask.cancel()
            ask.confirm()
            XCTAssertNotNil(center.app(app.id), "Cancel removes nothing")
            press(remove, in: window)
            ItemDeleteConfirm.last?.confirm()
            XCTAssertNil(center.app(app.id))
            XCTAssertNil(appWindow(app.id), "Its window closed")
            await center.waitUntilIdle()
            XCTAssertFalse(FileManager.default.fileExists(atPath: launcher))
            XCTAssertFalse(FileManager.default.fileExists(atPath: icon.path))
            XCTAssertNotNil(driver.findView(identifier: "aere.webApps.empty", in: window))
            let rows = await browser.workspace.store?.webApps() ?? []
            XCTAssertEqual(rows.map(\.id), [workApp.id], "Row deleted; the other profile's stays")
        }

        try await scenario("deleting a profile removes its apps' launchers and icons") {
            let record = try XCTUnwrap(center.app(workApp.id))
            let launcher = try XCTUnwrap(record.launcherPath)
            browser.dismissOverlay()
            try browser.workspace.deleteProfile(work.id)
            XCTAssertNil(center.app(workApp.id))
            await center.waitUntilIdle()
            XCTAssertFalse(FileManager.default.fileExists(atPath: launcher))
            XCTAssertFalse(FileManager.default.fileExists(atPath: storageRoot.appendingPathComponent("WebApps/\(work.id.uuidString)").path))
            let leftovers = (try? FileManager.default.contentsOfDirectory(atPath: launcherRoot.path)) ?? []
            XCTAssertTrue(leftovers.filter { $0.hasSuffix(".app") }.isEmpty, "\(leftovers)")
        }
    }

    /// Private windows: the command isn't offered, the row menu has no item, running it anyway is refused with a
    /// notice, and nothing is written.
    func testIncognitoRefusesAndWritesNothing() async throws {
        relaunchSession(storageID: nil)
        registerSite()
        let incognito = AereAppController.shared.openIncognitoWindow()
        let incognitoWindow = try XCTUnwrap(incognito.window)
        let tab = incognito.openTab(url: fixtureURL("/wa/app/index.html"))
        let loaded = await waitForLoad(of: tab, title: "Fixture Mail")
        XCTAssertTrue(loaded)
        XCTAssertFalse(incognito.availableCommands.contains(.addToDock))
        XCTAssertFalse(incognito.availableCommands.contains(.manageWebApps))
        XCTAssertFalse(menuIdentifiers(for: .item(tab.id), in: incognito).contains("aere.menu.addToDock"))
        incognito.run(.addToDock)
        incognito.run(.manageWebApps)
        XCTAssertEqual(center.refusedAddRequests, 2)
        XCTAssertNil(card(in: incognitoWindow))
        XCTAssertNil(driver.findView(identifier: "aere.webAppsCard", in: incognitoWindow))
        let incognitoDraft = WebAppDraft(profileID: incognito.currentSpace.profileID, name: "Private", startURL: fixtureURL("/wa/app/"),
                                         scope: fixtureURL("/wa/app/"), themeColor: nil, iconPNG: nil, iconSource: .initial,
                                         siteIconPNG: nil, siteIconSource: nil, manifestURL: nil, notes: [])
        XCTAssertNil(center.create(from: incognitoDraft, name: "Private", open: false), "No app for an incognito profile")
        await center.waitUntilIdle()
        XCTAssertFalse(FileManager.default.fileExists(atPath: storageRoot.appendingPathComponent("WebApps").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: launcherRoot.path))
        let rows = await AereAppController.shared.workspace?.store?.webApps() ?? []
        XCTAssertTrue(rows.isEmpty)
        let ours = fixtureServer.recordedRequests.filter {
            $0.path.hasPrefix("/wa/app/") && $0.headers["user-agent"]?.contains("CFNetwork") == true
        }
        XCTAssertTrue(ours.isEmpty, "Aere didn't even read the site's manifest (\(ours.map(\.path)))")
    }
}
