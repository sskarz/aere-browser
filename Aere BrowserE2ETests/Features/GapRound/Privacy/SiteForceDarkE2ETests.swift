@testable import Aere_Browser
import AppKit
import Foundation
import WebKit
import XCTest

/// Forced dark appearance per site (privacy round 2026-12-10), the way a user meets it.
///
/// User story: a bright page hurts at night. The user opens Site Settings and switches on "Dark appearance": the page
/// turns dark at once, photos keep their colours, the page never flashes white while it loads, the choice survives a
/// relaunch and is only for that site. A page that has its own dark look uses it. Switching it off brings the
/// original page back without a reload. A private window's choice is not stored.
@MainActor
final class SiteForceDarkE2ETests: AereE2ETestCase {
    private static let redSVG = "/sm/red.svg"

    private func registerPages() {
        let light = """
        <!doctype html><html><head><meta charset="utf-8"><title>Light</title></head><body style="margin:0">
        <h1 id="h">A light page</h1><p>Plain text on white.</p>
        <img id="photo" src="\(Self.redSVG)" width="80" height="80" style="display:block;margin:10px">
        <div id="hero" style="width:80px;height:80px;margin:10px;background-image:url('\(Self.redSVG)')"></div>
        <div id="load-token"></div><script>document.getElementById('load-token').textContent = String(Math.random());</script>
        </body></html>
        """
        fixtureServer.registerRoute("/sm/red.svg") { _ in
            LocalHTTPFixtureServer.HTTPResponse(contentType: "image/svg+xml", body: Data("<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"80\" height=\"80\"><rect width=\"80\" height=\"80\" fill=\"#ff0000\"/></svg>".utf8))
        }
        fixtureServer.registerRoute("/sm/light") { _ in .html(light) }
        let pad = String(repeating: "<!-- padding to make several chunks -->\n", count: 120)
        let slow = "<!doctype html><html><head><meta charset=\"utf-8\"><title>Slow</title></head><body><h1>Slow light page</h1>\(pad)<p>The end.</p></body></html>"
        fixtureServer.registerRoute("/sm/slow") { _ in
            LocalHTTPFixtureServer.HTTPResponse(body: Data(slow.utf8), delay: 0.4, trickle: 1.6, chunks: 8)
        }
        let own = """
        <!doctype html><html><head><meta charset="utf-8"><title>Own Dark</title>
        <style>body{background:#ffffff;color:#000} @media (prefers-color-scheme: dark){body{background:#10161c;color:#eee}}</style></head>
        <body><h1>Has its own dark look</h1></body></html>
        """
        fixtureServer.registerRoute("/sm/own-dark") { _ in .html(own) }
    }

    private func bitmap(of tab: BrowserTabHandle) async throws -> NSBitmapImageRep {
        let snapshot = await snapshotImage(of: try webView(of: tab), timeout: 3)
        let image = try XCTUnwrap(snapshot, "A snapshot of the page")
        let data = try XCTUnwrap(image.tiffRepresentation)
        return try XCTUnwrap(NSBitmapImageRep(data: data))
    }

    /// The colour of the pixel at the centre of the element, as sRGB 0...1 components.
    private func pixel(of selector: String, in tab: BrowserTabHandle) async throws -> (r: Double, g: Double, b: Double) {
        let raw = try await js("(() => { const r = document.querySelector('\(selector)').getBoundingClientRect(); return [r.x + r.width / 2, r.y + r.height / 2, innerWidth, innerHeight]; })()", in: tab)
        let rect = try XCTUnwrap(raw as? [Double])
        let bitmap = try await bitmap(of: tab)
        let x = Int(rect[0] / rect[2] * Double(bitmap.pixelsWide))
        let y = Int(rect[1] / rect[3] * Double(bitmap.pixelsHigh))
        let color = try XCTUnwrap(driver.srgbColor(in: bitmap, x: x, y: y))
        return (Double(color.redComponent), Double(color.greenComponent), Double(color.blueComponent))
    }

    private func luminance(_ c: (r: Double, g: Double, b: Double)) -> Double { 0.2126 * c.r + 0.7152 * c.g + 0.0722 * c.b }

    private func mode(of tab: BrowserTabHandle) async throws -> String? {
        try await (tab as? WebKitTab)?.evaluateInAereWorld("return window.__aereDark ? window.__aereDark.mode : 'none'") as? String
    }

    /// The id the Site Settings card gives the dark switch (the column's raw value now, camelCase once the https stream's fix lands).
    private func window_toggleID(in window: NSWindow) -> String {
        driver.findView(identifier: "aere.sitePrivacy.forceDark", in: window) != nil ? "aere.sitePrivacy.forceDark" : "aere.sitePrivacy.force_dark"
    }

    private func clickDarkToggle(in controller: BrowserWindowController) async throws {
        let window = try XCTUnwrap(controller.window)
        controller.showSiteSettings()
        let shown = await waitUntil { self.driver.findView(identifier: "aere.sitePrivacy.force_dark", in: window) != nil || self.driver.findView(identifier: "aere.sitePrivacy.forceDark", in: window) != nil }
        XCTAssertTrue(shown, "The card has the dark switch")
        try toggle(window_toggleID(in: window), in: window).performClick(nil)
        controller.dismissOverlay()
    }

    func testDarkAppearanceIsLiveKeepsPicturesPerSiteAndSurvivesARelaunch() async throws {
        let storage = UUID()
        relaunchSession(storageID: storage, arguments: ["-AppleInterfaceStyle", "Light"])
        registerPages()
        let url = fixtureURL("/sm/light")
        var tab = try await openTabAndWait(url)
        let other = try await openTabAndWait(fixtureURL("/sm/light", secondary: true))
        try browser.selectTab(id: tab.id)
        _ = await waitUntil { (try? self.webView(of: tab).window) != nil }
        var white = luminance(try await pixel(of: "#h", in: tab))
        XCTAssertGreaterThan(white, 0.8, "The page is white to begin with")

        // The switch in Site Settings darkens the open page at once (no reload) and keeps the photo red.
        let token = try await loadToken(of: tab)
        try await clickDarkToggle(in: try browser)
        let darkened = await waitUntilAsync(timeout: 5) { (try? await self.mode(of: tab)) == "filter" }
        XCTAssertTrue(darkened, "No page dark scheme: the filter look")
        var tokenAfter = try await loadToken(of: tab)
        XCTAssertEqual(tokenAfter, token, "Switching it on doesn't reload the page")
        try await Task.sleep(for: .milliseconds(300))
        let background = luminance(try await pixel(of: "#h", in: tab))
        XCTAssertLessThan(background, 0.3, "The page is dark")
        let photo = try await pixel(of: "#photo", in: tab)
        // Filters clamp between steps, so a pure primary shifts a little; what matters is red, not inverted cyan.
        XCTAssertGreaterThan(photo.r - max(photo.g, photo.b), 0.4, "The photo keeps its red (\(photo))")
        let hero = try await pixel(of: "#hero", in: tab)
        XCTAssertGreaterThan(hero.r - max(hero.g, hero.b), 0.4, "A CSS background picture keeps its colours too (\(hero))")

        // Only this site: the same page on another origin stays light.
        try browser.selectTab(id: other.id)
        _ = await waitUntil { (try? self.webView(of: other).window) != nil }
        let otherMode = try await mode(of: other)
        XCTAssertEqual(otherMode, "none")
        let otherWhite = luminance(try await pixel(of: "#h", in: other))
        XCTAssertGreaterThan(otherWhite, 0.8, "Another site is untouched")
        try browser.selectTab(id: tab.id)

        // Relaunch (Dark host): the answer is kept and the page is dark from its first load.
        try XCTUnwrap(try workspace.store).flush()
        relaunchSession(storageID: storage, arguments: ["-AppleInterfaceStyle", "Dark"])
        registerPages()
        tab = try await openTabAndWait(url)
        _ = await waitUntil { (try? self.webView(of: tab).window) != nil }
        let reopened = await waitUntilAsync(timeout: 5) { (try? await self.mode(of: tab)) == "filter" }
        XCTAssertTrue(reopened, "Dark appearance survives a relaunch")
        try await Task.sleep(for: .milliseconds(300))
        let reopenedLum = luminance(try await pixel(of: "#h", in: tab))
        XCTAssertLessThan(reopenedLum, 0.3)

        // Off again, live: the original page, no reload.
        let before = try await loadToken(of: tab)
        try await clickDarkToggle(in: try browser)
        let off = await waitUntilAsync(timeout: 5) {
            let current = try? await self.mode(of: tab)
            return current == "none" || current == "off"
        }
        XCTAssertTrue(off)
        try await Task.sleep(for: .milliseconds(300))
        white = luminance(try await pixel(of: "#h", in: tab))
        XCTAssertGreaterThan(white, 0.5, "Switched off: light again")
        tokenAfter = try await loadToken(of: tab)
        XCTAssertEqual(tokenAfter, before)
        let restored = try webView(of: tab).appearance
        XCTAssertNil(restored, "The web view's own appearance is given back")

        // The View menu / Command Bar entry point flips the same answer.
        XCTAssertEqual(ForceDark.isOn(in: try browser), false)
        XCTAssertTrue(ForceDark.toggle(in: try browser))
        XCTAssertEqual(ForceDark.isOn(in: try browser), true)
        XCTAssertTrue(ForceDark.toggle(in: try browser))
        relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
    }

    /// A page with its own dark look is left to it; a forced site never flashes white while a slow page loads.
    func testOwnDarkSchemeIsUsedAndTheLoadNeverFlashesWhite() async throws {
        relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        registerPages()
        let settings = try XCTUnwrap(PrivacySiteSettings.current)
        let browser = try self.browser
        let probe = try await openTabAndWait(fixtureURL("/sm/light"))
        settings.setFlag(true, .forceDark, profile: probe.profile, url: fixtureURL("/sm/light"))

        // Own dark scheme: native appearance, no filter.
        let own = try await openTabAndWait(fixtureURL("/sm/own-dark"))
        _ = await waitUntil { (try? self.webView(of: own).window) != nil }
        let ownMode = await waitUntilAsync(timeout: 5) { (try? await self.mode(of: own)) == "native" }
        XCTAssertTrue(ownMode, "The page's own dark look is used")
        let matches = try await js("matchMedia('(prefers-color-scheme: dark)').matches", in: own) as? Bool
        XCTAssertEqual(matches, true)
        let filter = try await js("getComputedStyle(document.documentElement).filter", in: own) as? String
        XCTAssertEqual(filter, "none", "No filter on top of a page that is dark itself")
        let ownLum = luminance(try await pixel(of: "h1", in: own))
        XCTAssertLessThan(ownLum, 0.3)

        // No white flash: sample frames from the moment the tab opens until the slow page is done.
        let slowTab = browser.openTab(url: fixtureURL("/sm/slow"))
        _ = await waitUntil { (try? self.webView(of: slowTab).window) != nil }
        var brightest = 0.0
        var brightestUnderPage = 0.0
        var samples = 0
        let end = Date().addingTimeInterval(4)
        while Date() < end {
            if let image = await snapshotImage(of: try webView(of: slowTab), timeout: 1),
               let data = image.tiffRepresentation, let bitmap = NSBitmapImageRep(data: data) {
                // WebKit's snapshot of a page that has not committed yet is white whatever the view's colour is, so
                // until the first commit the view's own under-page colour and appearance are checked instead.
                if slowTab.state.title.isEmpty {
                    let under = try XCTUnwrap(try webView(of: slowTab).privateBackground)
                    brightestUnderPage = max(brightestUnderPage, Double(under.usingColorSpace(.sRGB)?.brightnessComponent ?? 1))
                    XCTAssertNotNil(try webView(of: slowTab).appearance)
                } else {
                    let lum = driver.averageRelativeLuminance(of: bitmap)
                    brightest = max(brightest, lum)
                    samples += 1
                }
            }
            if !slowTab.state.isLoading, samples > 15, slowTab.state.title == "Slow" { break }
        }
        XCTAssertLessThan(brightestUnderPage, 0.2, "Before the first paint the view's own colour is dark")
        XCTAssertGreaterThan(samples, 8, "Frames were sampled during the load")
        XCTAssertLessThan(brightest, 0.3, "No frame of a forced page is bright (\(samples) frames)")
        let slowMode = try await mode(of: slowTab)
        XCTAssertEqual(slowMode, "filter")
    }

    /// A private window's answer isn't stored; navigating from a dark site to a normal one restores the light page.
    func testPrivateAnswerIsNotStoredAndLeavingTheSiteRestoresTheLook() async throws {
        relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        registerPages()
        let settings = try XCTUnwrap(PrivacySiteSettings.current)
        let url = fixtureURL("/sm/light")
        let incognito = AereAppController.shared.openIncognitoWindow()
        let privateTab = incognito.openTab(url: url)
        _ = await waitForLoad(of: privateTab, title: "Light")
        _ = await waitUntil { (try? self.webView(of: privateTab).window) != nil }
        try await clickDarkToggle(in: incognito)
        let darkened = await waitUntilAsync(timeout: 5) { (try? await self.mode(of: privateTab)) == "filter" }
        XCTAssertTrue(darkened)
        let store = try XCTUnwrap(try workspace.store)
        store.flush()
        let stored = await store.storedPrivacySiteSettings()
        XCTAssertFalse(stored.contains { $0.profileID == privateTab.profile.id }, "Never stored")
        incognito.window?.close()

        // Same site, normal profile: light.
        let normal = try await openTabAndWait(url)
        let normalMode = try await mode(of: normal)
        XCTAssertEqual(normalMode, "none")

        // Dark site → another site in the same tab: the tab's appearance is given back.
        let browser = try self.browser
        settings.setFlag(true, .forceDark, profile: normal.profile, url: url)
        let live = await waitUntilAsync(timeout: 5) { (try? await self.mode(of: normal)) == "filter" }
        XCTAssertTrue(live, "Setting the answer darkens the open tab")
        let web = try webView(of: normal)
        XCTAssertNotNil(web.appearance)
        _ = try await js("location.href = '\(fixtureURL("/sm/light", secondary: true).absoluteString)'; 0", in: normal)
        let left = await waitUntilAsync(timeout: 8) { web.url?.absoluteString.contains("localhost") == true && !normal.state.isLoading }
        XCTAssertTrue(left)
        XCTAssertNil(web.appearance, "A site without the answer gets the normal look back")
        _ = browser
    }

    // MARK: Adversarial (QA)

    private func registerHostilePages() {
        registerPages()
        let meta = "<!doctype html><html><head><meta charset=\"utf-8\"><title>MetaDark</title><meta name=\"color-scheme\" content=\"dark light\"></head><body><h1>Meta scheme</h1></body></html>"
        fixtureServer.registerRoute("/sm/meta-dark") { _ in .html(meta) }
        let root = "<!doctype html><html><head><meta charset=\"utf-8\"><title>RootDark</title><style>:root{color-scheme:dark}</style></head><body><h1>Root scheme</h1></body></html>"
        fixtureServer.registerRoute("/sm/root-dark") { _ in .html(root) }
        // The page's dark scheme sits in a cross-origin stylesheet that arrives late.
        let cssURL = fixtureURL("/sm/late.css", secondary: true).absoluteString
        fixtureServer.registerRoute("/sm/late.css") { _ in
            LocalHTTPFixtureServer.HTTPResponse(contentType: "text/css", body: Data("body{background:#ffffff;color:#000}@media (prefers-color-scheme: dark){body{background:#10161c;color:#eee}}".utf8), delay: 0.8)
        }
        let late = "<!doctype html><html><head><meta charset=\"utf-8\"><title>LateCSS</title><link rel=\"stylesheet\" href=\"\(cssURL)\"></head><body><h1 id=\"h\">Late dark scheme</h1></body></html>"
        fixtureServer.registerRoute("/sm/late-css") { _ in .html(late) }
        // The parser is blocked for 3 s by a script, so DOMContentLoaded comes late.
        fixtureServer.registerRoute("/sm/hang.js") { _ in
            LocalHTTPFixtureServer.HTTPResponse(contentType: "text/javascript", body: Data("/* done */".utf8), delay: 3)
        }
        let hung = "<!doctype html><html><head><meta charset=\"utf-8\"><title>Hung</title><script src=\"/sm/hang.js\"></script></head><body><h1>Late body</h1></body></html>"
        fixtureServer.registerRoute("/sm/hung") { _ in .html(hung) }
        let media = """
        <!doctype html><html><head><meta charset="utf-8"><title>Media</title></head><body style="margin:0;background-image:url('\(Self.redSVG)');background-size:100px 100px;background-repeat:no-repeat">
        <video id="poster" poster="\(Self.redSVG)" width="80" height="80" style="display:block;margin:120px 10px 10px"></video>
        <svg id="inline" width="80" height="80" style="display:block;margin:10px"><rect width="80" height="80" fill="#ff0000"/></svg>
        </body></html>
        """
        fixtureServer.registerRoute("/sm/media") { _ in .html(media) }
        let article = """
        <!doctype html><html><head><meta charset="utf-8"><title>Article</title></head><body><article><h1>Forced article</h1>
        \((1...6).map { "<p>Paragraph \($0) of the forced article with enough words to look like a real article body for the reader heuristics. Reader text marker \($0).</p>" }.joined())
        </article></body></html>
        """
        fixtureServer.registerRoute("/sm/article") { _ in .html(article) }
        fixtureServer.registerRoute("/sm/attachment") { _ in
            LocalHTTPFixtureServer.HTTPResponse(contentType: "application/octet-stream", headers: ["Content-Disposition": "attachment; filename=\"x.bin\""], body: Data("payload".utf8))
        }
    }

    private func forceDark(_ on: Bool = true, for url: URL, profile: TabProfile) throws {
        try XCTUnwrap(PrivacySiteSettings.current).setFlag(on, .forceDark, profile: profile, url: url)
    }

    /// Two panes of different sites: only the forced one is dark; a Peek of the forced site is dark; a download
    /// that replaces nothing doesn't leave the page that stayed with the destination's look.
    func testSplitPeekAndACancelledNavigationNeverLeaveAStaleLook() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        registerHostilePages()
        let browser = try self.browser
        let a = try await openTabAndWait(fixtureURL("/sm/light"))
        let b = try await openTabAndWait(fixtureURL("/sm/light", secondary: true))
        try forceDark(for: fixtureURL("/sm/light"), profile: a.profile)
        let aDark = await waitUntilAsync(timeout: 5) { (try? await self.mode(of: a)) == "filter" }
        XCTAssertTrue(aDark)
        try chooseMenuItem("aere.menu.addToSplit", for: .item(a.id), in: browser)
        XCTAssertNotNil(driver.findView(identifier: "aere.splitContainer", in: window), "Split View with the two sites")
        let mode1 = try await mode(of: a)
        XCTAssertEqual(mode1, "filter")
        let mode2 = try await mode(of: b)
        XCTAssertEqual(mode2, "none", "The other pane's site is not forced")
        XCTAssertNotNil(try webView(of: a).appearance)
        XCTAssertNil(try webView(of: b).appearance, "Only the forced pane gets the dark appearance")

        // A Peek of the forced site (the Peek tab shares the profile's answers).
        browser.showPeek(fixtureURL("/sm/light"))
        let peek = try XCTUnwrap(browser.peek)
        _ = await waitForLoad(of: peek.tab, title: "Light")
        let peekDark = await waitUntilAsync(timeout: 5) { (try? await self.mode(of: peek.tab)) == "filter" }
        XCTAssertTrue(peekDark, "A Peek of a forced site is dark")
        XCTAssertNotNil(try webView(of: peek.tab).appearance)
        driver.sendKeyEquivalent(characters: "\u{1b}", modifierFlags: [], keyCode: 53, in: window)
        _ = await waitUntil { browser.peek == nil }

        // A navigation that turns into a download keeps the page that stays on screen as it was.
        let c = try await openTabAndWait(fixtureURL("/sm/light", secondary: true))
        let cWeb = try webView(of: c)
        XCTAssertNil(cWeb.appearance)
        _ = try await js("location.href = '\(fixtureURL("/sm/attachment").absoluteString)'; 0", in: c)
        try await Task.sleep(for: .seconds(1.5))
        XCTAssertNil(cWeb.appearance, "A download from a forced site doesn't darken the page that stayed")
        let mode3 = try await mode(of: c)
        XCTAssertEqual(mode3, "none")
        // The next script rebuild (a reload) must not carry the forced site's bake either.
        c.reload()
        _ = await waitForLoad(of: c, title: "Light")
        let mode4 = try await mode(of: c)
        XCTAssertEqual(mode4, "none", "A reload after the download is still the normal page")
    }

    /// Forced site → normal site → back: the look is restored each way, also when the answer changed meanwhile.
    func testBackForwardAndHibernationRestoreTheLookOfEachSite() async throws {
        relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        registerHostilePages()
        let urlA = fixtureURL("/sm/light"), urlB = fixtureURL("/sm/light", secondary: true)
        let tab = try await openTabAndWait(urlA)
        try forceDark(for: urlA, profile: tab.profile)
        let live = await waitUntilAsync(timeout: 5) { (try? await self.mode(of: tab)) == "filter" }
        XCTAssertTrue(live)
        let web = try webView(of: tab)
        _ = try await js("location.href = '\(urlB.absoluteString)'; 0", in: tab)
        _ = await waitUntilAsync(timeout: 10) { tab.state.url?.host == urlB.host && !tab.state.isLoading }
        XCTAssertNil(web.appearance)
        let mode5 = try await mode(of: tab)
        XCTAssertEqual(mode5, "none")
        tab.goBack()
        _ = await waitUntilAsync(timeout: 10) { tab.state.url?.host == urlA.host && !tab.state.isLoading }
        let back = await waitUntilAsync(timeout: 5) { (try? await self.mode(of: tab)) == "filter" }
        XCTAssertTrue(back, "Back to the forced site: dark again")
        XCTAssertNotNil(web.appearance)
        tab.goForward()
        _ = await waitUntilAsync(timeout: 10) { tab.state.url?.host == urlB.host && !tab.state.isLoading }
        XCTAssertNil(web.appearance, "Forward to the normal site: the dark appearance is given back")
        let mode6 = try await mode(of: tab)
        XCTAssertEqual(mode6, "none")

        // The answer is switched off while the forced page waits in the history: coming back shows the light page.
        tab.goBack()
        _ = await waitUntilAsync(timeout: 10) { tab.state.url?.host == urlA.host && !tab.state.isLoading }
        tab.goForward()
        _ = await waitUntilAsync(timeout: 10) { tab.state.url?.host == urlB.host && !tab.state.isLoading }
        try forceDark(false, for: urlA, profile: tab.profile)
        tab.goBack()
        _ = await waitUntilAsync(timeout: 10) { tab.state.url?.host == urlA.host && !tab.state.isLoading }
        try await Task.sleep(for: .milliseconds(500))
        let current = try await mode(of: tab)
        XCTAssertTrue(current == "none" || current == "off", "A page restored from the history follows the current answer (mode \(current ?? "nil"))")
        XCTAssertNil(web.appearance)
        // …and the other way: switched on while it waits.
        tab.goForward()
        _ = await waitUntilAsync(timeout: 10) { tab.state.url?.host == urlB.host && !tab.state.isLoading }
        try forceDark(true, for: urlA, profile: tab.profile)
        tab.goBack()
        _ = await waitUntilAsync(timeout: 10) { tab.state.url?.host == urlA.host && !tab.state.isLoading }
        let on = await waitUntilAsync(timeout: 5) { (try? await self.mode(of: tab)) == "filter" }
        XCTAssertTrue(on, "Switched on while the page waited in the history: dark on return")

        // A hibernated forced tab wakes dark from its first moment.
        let native = try XCTUnwrap(tab as? WebKitTab)
        native.hibernate()
        native.wake()
        let woken = try XCTUnwrap(native.webView)
        XCTAssertNotNil(woken.appearance, "The new web view is dark before the page loads")
        XCTAssertLessThan(Double(woken.privateBackground?.usingColorSpace(.sRGB)?.brightnessComponent ?? 1), 0.2)
        _ = await waitForLoad(of: tab)
        let wokeDark = await waitUntilAsync(timeout: 5) { (try? await self.mode(of: tab)) == "filter" }
        XCTAssertTrue(wokeDark)
    }

    /// Pages whose own scheme is declared in different ways, a stylesheet that arrives late, a parser blocked for
    /// seconds, and media that must keep its colours.
    func testHostilePagesGetTheRightLookAndThePendingPaintNeverSticks() async throws {
        relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        registerHostilePages()
        let probe = try await openTabAndWait(fixtureURL("/sm/light"))
        try forceDark(for: fixtureURL("/sm/light"), profile: probe.profile)

        for (path, title) in [("/sm/meta-dark", "MetaDark"), ("/sm/root-dark", "RootDark")] {
            let tab = try await openTabAndWait(fixtureURL(path))
            _ = await waitUntil { (try? self.webView(of: tab).window) != nil }
            let native = await waitUntilAsync(timeout: 5) { (try? await self.mode(of: tab)) == "native" }
            XCTAssertTrue(native, "\(title): the declared dark scheme is used")
            let lum = luminance(try await pixel(of: "h1", in: tab))
            XCTAssertLessThan(lum, 0.3, "\(title) is dark")
        }

        // Late cross-origin stylesheet with prefers-color-scheme rules: the first decision sees no styles, the load
        // event decides again; the page must end dark (not inverted back to light).
        let late = try await openTabAndWait(fixtureURL("/sm/late-css"), timeout: 15)
        _ = await waitUntil { (try? self.webView(of: late).window) != nil }
        let decided = await waitUntilAsync(timeout: 8) { (try? await self.mode(of: late)) == "native" }
        let lateMode = try await mode(of: late)
        XCTAssertTrue(decided, "The late stylesheet's own dark scheme wins over the filter (mode \(lateMode ?? "nil"))")
        try await Task.sleep(for: .milliseconds(300))
        let lum_late = luminance(try await pixel(of: "#h", in: late))
        XCTAssertLessThan(lum_late, 0.3, "Dark, not a double inversion")

        // DOMContentLoaded 3 s late: the hidden-body paint is lifted after 1.2 s at the latest.
        let hung = fixtureURL("/sm/hung")
        let tab = browserOpen(hung)
        _ = await waitUntil { (try? self.webView(of: tab).window) != nil }
        try await Task.sleep(for: .seconds(2))
        let pendingCSS = try await (tab as? WebKitTab)?.evaluateInAereWorld("const s = document.getElementById('aere-force-dark'); return s ? s.textContent : 'none'") as? String
        let hungMode = try await mode(of: tab)
        XCTAssertFalse((pendingCSS ?? "").contains("visibility"), "The pending paint is gone after 1.2 s (mode \(hungMode ?? "nil"))")
        XCTAssertNotEqual(hungMode, "pending")
        _ = await waitForLoad(of: tab, title: "Hung", timeout: 10)
        let final = await waitUntilAsync(timeout: 5) { (try? await self.mode(of: tab)) == "filter" }
        XCTAssertTrue(final)
        let lum_tab = luminance(try await pixel(of: "h1", in: tab))
        XCTAssertLessThan(lum_tab, 0.3)

        // A poster, a CSS background picture on body and an inline SVG keep their colours.
        let media = try await openTabAndWait(fixtureURL("/sm/media"))
        _ = await waitUntil { (try? self.webView(of: media).window) != nil }
        _ = await waitUntilAsync(timeout: 5) { (try? await self.mode(of: media)) == "filter" }
        try await Task.sleep(for: .milliseconds(500))
        let poster = try await pixel(of: "#poster", in: media)
        XCTAssertGreaterThan(poster.r - max(poster.g, poster.b), 0.4, "A video poster keeps its colour (\(poster))")
        let inline = try await pixel(of: "#inline", in: media)
        XCTAssertGreaterThan(inline.r - max(inline.g, inline.b), 0.2, "An inline SVG keeps its hue (\(inline))")
    }

    private func browserOpen(_ url: URL) -> BrowserTabHandle { (try? browser)!.openTab(url: url) }

    /// Reader on a forced page reads the page's text and stays a normal light card.
    func testReaderOnAForcedPageStaysReadable() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        registerHostilePages()
        let url = fixtureURL("/sm/article")
        let tab = try await openTabAndWait(url)
        try forceDark(for: url, profile: tab.profile)
        _ = await waitUntilAsync(timeout: 5) { (try? await self.mode(of: tab)) == "filter" }
        let available = await waitUntil { tab.state.isReaderAvailable }
        XCTAssertTrue(available)
        let controller = try browser
        controller.showReader()
        let shown = await waitUntil { self.driver.findView(identifier: "aere.readerOverlay", in: window) != nil }
        XCTAssertTrue(shown)
        let card = try XCTUnwrap(driver.findView(identifier: "aere.readerOverlay", in: window) as? ReaderCard)
        XCTAssertTrue(card.textView.string.contains("Reader text marker 3"))
        XCTAssertEqual(card.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]), .aqua, "The Reader card is not darkened by the page's answer")
        controller.dismissOverlay()
    }
}
