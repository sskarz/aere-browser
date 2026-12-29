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
        let only = light.replacingOccurrences(of: "<title>Light</title>", with: "<title>Only Light</title><meta name=\"color-scheme\" content=\"only light\">")
        fixtureServer.registerRoute("/sm/only-light") { _ in .html(only) }
        let painted = only.replacingOccurrences(of: "<body style=\"margin:0\">", with: "<body style=\"margin:0;background:#fff\">")
        fixtureServer.registerRoute("/sm/only-light-painted") { _ in .html(painted) }
        fixtureServer.registerRoute("/sm/only-light-sandbox") { _ in
            LocalHTTPFixtureServer.HTTPResponse(headers: ["Content-Security-Policy": "sandbox allow-scripts"], body: Data(only.utf8))
        }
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

    /// How dark and light an element is drawn, words and ground.
    private func tones(of selector: String, in tab: BrowserTabHandle) async throws -> (darkest: Double, lightest: Double, mean: Double) {
        let raw = try await js("(() => { const r = document.querySelector('\(selector)').getBoundingClientRect(); return [r.x, r.y, r.width, r.height, innerWidth, innerHeight]; })()", in: tab)
        let rect = try XCTUnwrap(raw as? [Double]), bitmap = try await bitmap(of: tab)
        let across = Double(bitmap.pixelsWide) / rect[4], down = Double(bitmap.pixelsHigh) / rect[5]
        var all: [Double] = []
        // (Only its left part: a heading is as wide as the page.)
        for y in stride(from: rect[1] * down, to: (rect[1] + rect[3]) * down - 1, by: 1) {
            for x in stride(from: rect[0] * across, to: (rect[0] + min(rect[2], 200)) * across - 1, by: 1) {
                guard let color = driver.srgbColor(in: bitmap, x: Int(x), y: Int(y)) else { continue }
                all.append(luminance((Double(color.redComponent), Double(color.greenComponent), Double(color.blueComponent))))
            }
        }
        return (try XCTUnwrap(all.min()), try XCTUnwrap(all.max()), all.reduce(0, +) / Double(all.count))
    }

    private func luminance(_ c: (r: Double, g: Double, b: Double)) -> Double { 0.2126 * c.r + 0.7152 * c.g + 0.0722 * c.b }

    /// Whether the page is drawn dark: its ground at the bottom right, where the pages here have nothing.
    private func isDark(_ tab: BrowserTabHandle) async -> Bool {
        guard let bitmap = try? await bitmap(of: tab),
              let color = driver.srgbColor(in: bitmap, x: bitmap.pixelsWide - 12, y: bitmap.pixelsHigh - 12) else { return false }
        return luminance((Double(color.redComponent), Double(color.greenComponent), Double(color.blueComponent))) < 0.3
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
        let darkened = await waitUntilAsync(timeout: 5) { await self.isDark(tab) }
        XCTAssertTrue(darkened, "A page without a dark look turns")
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
        let otherMode = await isDark(other)
        XCTAssertFalse(otherMode)
        let otherWhite = luminance(try await pixel(of: "#h", in: other))
        XCTAssertGreaterThan(otherWhite, 0.8, "Another site is untouched")
        try browser.selectTab(id: tab.id)

        // Relaunch (Dark host): the answer is kept and the page is dark from its first load.
        try XCTUnwrap(try workspace.store).flush()
        relaunchSession(storageID: storage, arguments: ["-AppleInterfaceStyle", "Dark"])
        registerPages()
        tab = try await openTabAndWait(url)
        _ = await waitUntil { (try? self.webView(of: tab).window) != nil }
        let reopened = await waitUntilAsync(timeout: 5) { await self.isDark(tab) }
        XCTAssertTrue(reopened, "Dark appearance survives a relaunch")
        try await Task.sleep(for: .milliseconds(300))
        let reopenedLum = luminance(try await pixel(of: "#h", in: tab))
        XCTAssertLessThan(reopenedLum, 0.3)

        // Off again, live: the original page, no reload.
        let before = try await loadToken(of: tab)
        try await clickDarkToggle(in: try browser)
        let off = await waitUntilAsync(timeout: 5) {
            await !self.isDark(tab)
        }
        XCTAssertTrue(off)
        try await Task.sleep(for: .milliseconds(300))
        white = luminance(try await pixel(of: "#h", in: tab))
        XCTAssertGreaterThan(white, 0.5, "Switched off: light again")
        tokenAfter = try await loadToken(of: tab)
        XCTAssertEqual(tokenAfter, before)
        let restored = try webView(of: tab).appearance
        XCTAssertEqual(restored?.bestMatch(from: [.aqua, .darkAqua]), .aqua, "In a dark Aere, off is an answer of its own: light")

        // The View menu / Command Bar entry point flips the same answer.
        XCTAssertEqual(PageLook.isDark(in: try browser), false)
        XCTAssertTrue(PageLook.toggle(in: try browser))
        XCTAssertEqual(PageLook.isDark(in: try browser), true)
        XCTAssertTrue(PageLook.toggle(in: try browser))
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
        let ownMode = await waitUntilAsync(timeout: 5) { await self.isDark(own) }
        XCTAssertTrue(ownMode, "The page's own dark look is used")
        let matches = try await js("matchMedia('(prefers-color-scheme: dark)').matches", in: own) as? Bool
        XCTAssertEqual(matches, true)
        let ownGround = try await pixel(of: "body", in: own)
        XCTAssertLessThan(ownGround.r, ownGround.b, "In its own blue-black, not a turned one (\(ownGround))")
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
        let slowMode = await isDark(slowTab)
        XCTAssertTrue(slowMode)
    }

    /// User story: apple.com asks to stay light, and does in a dark Aere, where its switch says so. Switched on for that
    /// site, it turns dark all the same, live, and is dark from its first load the next time. Off: as before, no answer kept.
    func testAPageThatAsksToStayLightTurnsOnlyWhenChosen() async throws {
        try await askedToStayLight("/sm/only-light-painted")
    }

    /// WebKit would darken this one's ground by itself: it leaves alone only what such a page paints.
    func testAPageThatAsksToStayLightAndPaintsNothingTurnsOnlyWhenChosen() async throws {
        try await askedToStayLight("/sm/only-light")
    }

    /// User story: from such a page the user opens a link to another site that takes its time. The page stays as it is until
    /// the next one is there, which is dark; back, it is light again. One in its server's sandbox, without an origin, too.
    func testAPageThatAsksToStayLightStaysSoUntilTheNextOneIsThere() async throws {
        PageLook.includesLocalSites = true
        defer { PageLook.includesLocalSites = false }
        relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Dark"])
        registerPages()
        let opened = try await openTabAndWait(fixtureURL("/sm/only-light-sandbox")), tab = try XCTUnwrap(opened as? WebKitTab)
        _ = await waitUntil { tab.webView?.window != nil }
        let known = await waitUntil { PageLook.state(of: tab).keeps?.look == .light }
        XCTAssertTrue(known, "Told without an origin")
        tab.load(fixtureURL("/sm/only-light"))
        let there = await waitUntil(timeout: 10) { tab.webView?.isLoading == false && tab.webView?.url?.path() == "/sm/only-light" }
        XCTAssertTrue(there)
        let slow = fixtureURL("/sm/late", secondary: true)
        fixtureServer.registerRoute("/sm/late") { _ in
            LocalHTTPFixtureServer.HTTPResponse(body: Data("<!doctype html><title>Late</title><body style='margin:0;background:#fff'><h1 id='h'>Late</h1>".utf8), delay: 1.5)
        }
        tab.load(slow)
        let asked = await fixtureServer.waitForRequest(matchingPath: "/sm/late")
        XCTAssertTrue(asked, "The next page is on its way")
        let waiting = try await tones(of: "#h", in: tab)
        XCTAssertTrue(waiting.darkest < 0.3 && waiting.mean > 0.6, "Dark words on white while the next page loads (\(waiting))")
        let next = await waitUntilAsync(timeout: 10) { if tab.webView?.url?.path() == "/sm/late" { await self.isDark(tab) } else { false } }
        XCTAssertTrue(next, "The next one is dark")
        tab.goBack()
        let back = await waitUntilAsync(timeout: 10) { if tab.webView?.url?.path() == "/sm/only-light" { await !self.isDark(tab) } else { false } }
        XCTAssertTrue(back, "And back it is light")
        let words = try await tones(of: "#h", in: tab)
        XCTAssertTrue(words.darkest < 0.3 && words.mean > 0.6, "\(words)")
    }

    /// The same where Aere's script makes the dark look (before macOS 27.3).
    func testAPageThatAsksToStayLightTurnsOnlyWhenChosenByScript() async throws {
        let had = PageLook.hasAdaptiveDarkMode
        PageLook.hasAdaptiveDarkMode = false
        defer { PageLook.hasAdaptiveDarkMode = had }
        try await askedToStayLight("/sm/only-light-painted")
    }

    private func askedToStayLight(_ path: String) async throws {
        PageLook.includesLocalSites = true
        defer { PageLook.includesLocalSites = false }
        relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Dark"])
        registerPages()
        let url = fixtureURL(path)
        let opened = try await openTabAndWait(url), tab = try XCTUnwrap(opened as? WebKitTab)
        _ = await waitUntil { tab.webView?.window != nil }
        let known = await waitUntil { PageLook.state(of: tab).keeps?.look == .light }
        XCTAssertTrue(known, "The page said that it stays light")
        let left = await isDark(tab)
        XCTAssertFalse(left, "A dark Aere leaves it alone")
        let plain = try await tones(of: "#h", in: tab)
        XCTAssertTrue(plain.darkest < 0.3 && plain.mean > 0.6, "Its words too, which have no colour of their own: dark on white (\(plain))")
        XCTAssertEqual(PageLook.isDark(in: try browser), false, "And the switch says what is seen")

        let token = try await loadToken(of: tab)
        try await clickDarkToggle(in: try browser)
        XCTAssertEqual(PageLook.answer(tab, url: url), .dark, "An answer, though Aere is dark too")
        let turned = await waitUntilAsync(timeout: 5) { await self.isDark(tab) }
        XCTAssertTrue(turned, "The person's choice wins")
        let dark = try await tones(of: "#h", in: tab)
        XCTAssertTrue(dark.lightest > 0.7 && dark.mean < 0.4, "Light words on dark (\(dark))")
        XCTAssertEqual(PageLook.isDark(in: try browser), true)
        let photo = try await pixel(of: "#photo", in: tab)
        XCTAssertGreaterThan(photo.r - max(photo.g, photo.b), 0.4, "The photo keeps its red (\(photo))")

        let again = try await openTabAndWait(url)
        _ = await waitUntil { (try? self.webView(of: again).window) != nil }
        let first = await waitUntilAsync(timeout: 5) { await self.isDark(again) }
        XCTAssertTrue(first, "Dark from its first load")
        try browser.selectTab(id: tab.id)

        XCTAssertTrue(PageLook.toggle(in: try browser))
        XCTAssertNil(PageLook.answer(tab, url: url), "It is light without an answer")
        let back = await waitUntilAsync(timeout: 5) { await !self.isDark(tab) }
        XCTAssertTrue(back, "As its makers want it again")
        let light = try await tones(of: "#h", in: tab)
        XCTAssertTrue(light.darkest < 0.3 && light.mean > 0.6, "\(light)")
        let after = try await loadToken(of: tab)
        XCTAssertEqual(after, token, "Not loaded again")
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
        let darkened = await waitUntilAsync(timeout: 5) { await self.isDark(privateTab) }
        XCTAssertTrue(darkened)
        let store = try XCTUnwrap(try workspace.store)
        store.flush()
        let stored = await store.storedPrivacySiteSettings()
        XCTAssertFalse(stored.contains { $0.profileID == privateTab.profile.id }, "Never stored")
        incognito.window?.close()

        // Same site, normal profile: light.
        let normal = try await openTabAndWait(url)
        let normalMode = await isDark(normal)
        XCTAssertFalse(normalMode)

        // Dark site → another site in the same tab: the tab's appearance is given back.
        let browser = try self.browser
        settings.setFlag(true, .forceDark, profile: normal.profile, url: url)
        let live = await waitUntilAsync(timeout: 5) { await self.isDark(normal) }
        XCTAssertTrue(live, "Setting the answer darkens the open tab")
        let web = try webView(of: normal)
        XCTAssertNotNil(web.appearance)
        _ = try await js("location.href = '\(fixtureURL("/sm/light", secondary: true).absoluteString)'; 0", in: normal)
        let left = await waitUntilAsync(timeout: 8) { web.url?.absoluteString.contains("localhost") == true && !normal.state.isLoading }
        XCTAssertTrue(left)
        XCTAssertNil(web.appearance, "A site without the answer gets the normal look back")
        _ = browser
    }

    /// WebKit leaves a blue link that stands right on the page's own ground too dark to read (RFC pages): Aere's script
    /// helps it. Switched off, nothing of that is left on the page.
    func testABlueLinkOnTheBarePageIsReadableInDark() async throws {
        guard PageLook.hasAdaptiveDarkMode else { throw XCTSkip("Without Adaptive Dark Mode the script turns the page itself") }
        relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        fixtureServer.registerRoute("/sm/links") { _ in
            .html("""
            <!doctype html><html><head><meta charset="utf-8"><title>Links</title><style>body{margin:0;background:#fff;color:#222}
            p{margin:20px;font:60px/80px Menlo}a{color:#22e;text-decoration:none;transition:color .2s}.active{background:#1a56db;color:#fff}</style></head>
            <body><p><a id="link" href="/x">███</a></p><p><a id="tab" href="/y">███</a></p><p><a id="red" href="/z" style="color:#c00">███</a></p>
            <span id="icon" style="display:block;width:40px;height:40px;background:#404244;mask-image:linear-gradient(#000,#000)"></span>
            <span id="shade" style="display:block;width:300px;height:40px;background:#111;mask-image:linear-gradient(#000,#000)"></span></body></html>
            """)
        }
        let url = fixtureURL("/sm/links"), tab = try await openTabAndWait(url)
        _ = await waitUntil { (try? self.webView(of: tab).window) != nil }
        try forceDark(for: url, profile: tab.profile)
        let readable = await waitUntilAsync(timeout: 5) {
            guard await self.isDark(tab), let link = try? await self.pixel(of: "#link", in: tab) else { return false }
            return self.luminance(link) > 0.42 && link.b > link.r + 0.2
        }
        XCTAssertTrue(readable, "The blue is light enough on the dark ground")
        let ids = "[...document.querySelectorAll('[data-aere-look]')].map((e) => e.id).join()"
        let marks = try await js(ids, in: tab) as? String
        XCTAssertEqual(marks, "link,tab,icon", "Only the blue ones, and the icon, not the wide shade")
        let icon = try await pixel(of: "#icon", in: tab)
        XCTAssertGreaterThan(luminance(icon), 0.6, "A dark icon cut out by a mask is light on the dark ground (\(icon))")
        _ = try await js("document.getElementById('tab').className = 'active'; 0", in: tab)
        let left = await waitUntilAsync(timeout: 5) { (try? await self.js(ids, in: tab) as? String) == "link,icon" }
        XCTAssertTrue(left, "A tab that is selected keeps the page's own white on blue")
        // The shade behind a dialog: on its own, then with the dialog in it.
        for (id, inside) in [("back", ""), ("holder", "<b>Dialog</b>")] {
            _ = try await js("document.body.insertAdjacentHTML('beforeend', '<div id=\"\(id)\" style=\"position:fixed;inset:0;background:rgba(0,0,0,.4)\">\(inside)</div>'); 0", in: tab)
            let darker = await waitUntilAsync(timeout: 5) {
                guard let shade = try? await self.pixel(of: "#\(id)", in: tab) else { return false }
                return self.luminance(shade) < 0.1
            }
            XCTAssertTrue(darker, "\(id): a shade makes the dark page darker, not lighter")
            // A white close button beside the shade, on top of it.
            _ = try await js("document.getElementById('\(id)').insertAdjacentHTML('afterend', '<div><svg id=\"close\" style=\"position:fixed;right:40px;top:40px;width:60px;height:60px\"><rect width=\"60\" height=\"60\" fill=\"#fff\"/></svg></div>'); 0", in: tab)
            let light = await waitUntilAsync(timeout: 5) {
                guard let close = try? await self.pixel(of: "#close", in: tab) else { return false }
                return self.luminance(close) > 0.6
            }
            XCTAssertTrue(light, "\(id): a white icon on the shade stays light")
            _ = try await js("document.getElementById('close').parentElement.remove(); 0", in: tab)
            _ = try await js("document.getElementById('\(id)').style.background = 'transparent'; 0", in: tab)
            let gone = await waitUntilAsync(timeout: 5) { (try? await self.js(ids, in: tab) as? String) == "link,icon" }
            XCTAssertTrue(gone, "\(id): a shade the page clears is gone")
        }
        // A shade that is closed by its opacity says nothing about the icons after it, and one dark shape isn't a light icon.
        _ = try await js("""
        document.body.insertAdjacentHTML('beforeend', '<div id="closed" style="position:fixed;inset:0;background:rgba(0,0,0,.6);opacity:0;visibility:hidden"></div>' +
          '<div><svg id="dark" width="24" height="24"><rect width="24" height="24" fill="#111"/><defs><clipPath id="clip"><rect width="24" height="24" fill="white"/></clipPath></defs></svg></div>'); 0
        """, in: tab)
        let seen = await waitUntilAsync(timeout: 5) { (try? await self.js(ids, in: tab) as? String) == "link,icon,closed" }
        XCTAssertTrue(seen)
        try forceDark(false, for: url, profile: tab.profile)
        let clean = await waitUntilAsync(timeout: 5) { (try? await self.js("document.querySelectorAll('[data-aere-look]').length", in: tab) as? Int) == 0 }
        XCTAssertTrue(clean)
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
        let aDark = await waitUntilAsync(timeout: 5) { await self.isDark(a) }
        XCTAssertTrue(aDark)
        try chooseMenuItem("aere.menu.addToSplit", for: .item(a.id), in: browser)
        XCTAssertNotNil(driver.findView(identifier: "aere.splitContainer", in: window), "Split View with the two sites")
        let mode1 = await isDark(a)
        XCTAssertTrue(mode1)
        let mode2 = await isDark(b)
        XCTAssertFalse(mode2, "The other pane's site is not forced")
        XCTAssertNotNil(try webView(of: a).appearance)
        XCTAssertNil(try webView(of: b).appearance, "Only the forced pane gets the dark appearance")

        // A Peek of the forced site (the Peek tab shares the profile's answers).
        browser.showPeek(fixtureURL("/sm/light"))
        let peek = try XCTUnwrap(browser.peek)
        _ = await waitForLoad(of: peek.tab, title: "Light")
        let peekDark = await waitUntilAsync(timeout: 5) { await self.isDark(peek.tab) }
        XCTAssertTrue(peekDark, "A Fold of a forced site is dark")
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
        let mode3 = await isDark(c)
        XCTAssertFalse(mode3)
        // The next script rebuild (a reload) must not carry the forced site's bake either.
        c.reload()
        _ = await waitForLoad(of: c, title: "Light")
        let mode4 = await isDark(c)
        XCTAssertFalse(mode4, "A reload after the download is still the normal page")
    }

    /// Forced site → normal site → back: the look is restored each way, also when the answer changed meanwhile.
    func testBackForwardAndHibernationRestoreTheLookOfEachSite() async throws {
        relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        registerHostilePages()
        let urlA = fixtureURL("/sm/light"), urlB = fixtureURL("/sm/light", secondary: true)
        let tab = try await openTabAndWait(urlA)
        try forceDark(for: urlA, profile: tab.profile)
        let live = await waitUntilAsync(timeout: 5) { await self.isDark(tab) }
        XCTAssertTrue(live)
        let web = try webView(of: tab)
        _ = try await js("location.href = '\(urlB.absoluteString)'; 0", in: tab)
        _ = await waitUntilAsync(timeout: 10) { tab.state.url?.host == urlB.host && !tab.state.isLoading }
        XCTAssertNil(web.appearance)
        let mode5 = await isDark(tab)
        XCTAssertFalse(mode5)
        tab.goBack()
        _ = await waitUntilAsync(timeout: 10) { tab.state.url?.host == urlA.host && !tab.state.isLoading }
        let back = await waitUntilAsync(timeout: 5) { await self.isDark(tab) }
        XCTAssertTrue(back, "Back to the forced site: dark again")
        XCTAssertNotNil(web.appearance)
        tab.goForward()
        _ = await waitUntilAsync(timeout: 10) { tab.state.url?.host == urlB.host && !tab.state.isLoading }
        XCTAssertNil(web.appearance, "Forward to the normal site: the dark appearance is given back")
        let mode6 = await isDark(tab)
        XCTAssertFalse(mode6)

        // The answer is switched off while the forced page waits in the history: coming back shows the light page.
        tab.goBack()
        _ = await waitUntilAsync(timeout: 10) { tab.state.url?.host == urlA.host && !tab.state.isLoading }
        tab.goForward()
        _ = await waitUntilAsync(timeout: 10) { tab.state.url?.host == urlB.host && !tab.state.isLoading }
        try forceDark(false, for: urlA, profile: tab.profile)
        tab.goBack()
        _ = await waitUntilAsync(timeout: 10) { tab.state.url?.host == urlA.host && !tab.state.isLoading }
        try await Task.sleep(for: .milliseconds(500))
        let stillDark = await isDark(tab)
        XCTAssertFalse(stillDark, "A page restored from the history follows the current answer")
        XCTAssertNil(web.appearance)
        // …and the other way: switched on while it waits.
        tab.goForward()
        _ = await waitUntilAsync(timeout: 10) { tab.state.url?.host == urlB.host && !tab.state.isLoading }
        try forceDark(true, for: urlA, profile: tab.profile)
        tab.goBack()
        _ = await waitUntilAsync(timeout: 10) { tab.state.url?.host == urlA.host && !tab.state.isLoading }
        let on = await waitUntilAsync(timeout: 5) { await self.isDark(tab) }
        XCTAssertTrue(on, "Switched on while the page waited in the history: dark on return")

        // A hibernated forced tab wakes dark from its first moment.
        let native = try XCTUnwrap(tab as? WebKitTab)
        native.hibernate()
        native.wake()
        let woken = try XCTUnwrap(native.webView)
        XCTAssertNotNil(woken.appearance, "The new web view is dark before the page loads")
        XCTAssertLessThan(Double(woken.privateBackground?.usingColorSpace(.sRGB)?.brightnessComponent ?? 1), 0.2)
        _ = await waitForLoad(of: tab)
        let wokeDark = await waitUntilAsync(timeout: 5) { await self.isDark(tab) }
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
            let native = await waitUntilAsync(timeout: 5) { await self.isDark(tab) }
            XCTAssertTrue(native, "\(title): the declared dark scheme is used")
            let lum = luminance(try await pixel(of: "h1", in: tab))
            XCTAssertLessThan(lum, 0.3, "\(title) is dark")
        }

        // Late cross-origin stylesheet with prefers-color-scheme rules: the first decision sees no styles, the load
        // event decides again; the page must end dark (not inverted back to light).
        let late = try await openTabAndWait(fixtureURL("/sm/late-css"), timeout: 15)
        _ = await waitUntil { (try? self.webView(of: late).window) != nil }
        let decided = await waitUntilAsync(timeout: 8) { await self.isDark(late) }
        XCTAssertTrue(decided, "The late stylesheet's own dark scheme is used")
        try await Task.sleep(for: .milliseconds(300))
        let lum_late = luminance(try await pixel(of: "#h", in: late))
        XCTAssertLessThan(lum_late, 0.3, "Dark, not a double inversion")

        // DOMContentLoaded 3 s late: dark while it waits.
        let hung = fixtureURL("/sm/hung")
        let tab = browserOpen(hung)
        _ = await waitUntil { (try? self.webView(of: tab).window) != nil }
        try await Task.sleep(for: .seconds(2))
        XCTAssertEqual(PageLook.waitsDark(try XCTUnwrap(tab as? WebKitTab)), true)
        _ = await waitForLoad(of: tab, title: "Hung", timeout: 10)
        let final = await waitUntilAsync(timeout: 5) { await self.isDark(tab) }
        XCTAssertTrue(final)
        let lum_tab = luminance(try await pixel(of: "h1", in: tab))
        XCTAssertLessThan(lum_tab, 0.3)

        // A poster, a CSS background picture on body and an inline SVG keep their colours.
        let media = try await openTabAndWait(fixtureURL("/sm/media"))
        _ = await waitUntil { (try? self.webView(of: media).window) != nil }
        _ = await waitUntilAsync(timeout: 5) { await self.isDark(media) }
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
        _ = await waitUntilAsync(timeout: 5) { await self.isDark(tab) }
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

/// The same stories the way an older macOS gets them: without WebKit's Adaptive Dark Mode, by Aere's own script.
@MainActor
final class SiteForceDarkByScriptE2ETests: AereE2ETestCase {
    private var had = true

    override func setUpWithError() throws {
        try super.setUpWithError()
        (had, PageLook.hasAdaptiveDarkMode) = (PageLook.hasAdaptiveDarkMode, false)
        PageLook.includesLocalSites = true
    }

    override func tearDownWithError() throws {
        PageLook.hasAdaptiveDarkMode = had
        PageLook.includesLocalSites = false
        try super.tearDownWithError()
    }

    /// Asked again while a test waits, so it doesn't record a failure of its own (#1191).
    private struct NoPicture: Error {}

    /// The colour in the middle of an element, as drawn.
    private func color(of selector: String, in tab: BrowserTabHandle) async throws -> (r: Double, g: Double, b: Double) {
        guard let raw = try? await js("(() => { const r = document.querySelector('\(selector)').getBoundingClientRect(); return [r.x + r.width / 2, r.y + r.height / 2, innerWidth, innerHeight]; })()", in: tab),
              let rect = raw as? [Double], let web = try? webView(of: tab),
              let data = await snapshotImage(of: web, timeout: 3)?.tiffRepresentation, let bitmap = NSBitmapImageRep(data: data),
              let color = driver.srgbColor(in: bitmap, x: Int(rect[0] / rect[2] * Double(bitmap.pixelsWide)),
                                           y: Int(rect[1] / rect[3] * Double(bitmap.pixelsHigh))) else { throw NoPicture() }
        return (Double(color.redComponent), Double(color.greenComponent), Double(color.blueComponent))
    }

    private func light(_ c: (r: Double, g: Double, b: Double)) -> Double { 0.2126 * c.r + 0.7152 * c.g + 0.0722 * c.b }

    private func mode(of tab: BrowserTabHandle) async -> String? {
        await (tab as? WebKitTab)?.evaluateInAereWorld("return window.__aereLook ? window.__aereLook.mode : 'none'") as? String
    }

    private func registerPages() {
        let parts = """
        <div id="other">.</div><button id="brand">.</button><img id="photo" width="80" height="80" src="/look/red.svg">
        <div id="host"></div><iframe id="frame" width="200" height="60" src="/look/frame"></iframe>
        <script>document.getElementById('host').attachShadow({mode: 'open'}).innerHTML = '<p>shadow</p>'</script>
        """
        func page(_ title: String, ground: String, ink: String, other: String, otherInk: String) -> String {
            """
            <!doctype html><html><head><meta charset="utf-8"><title>\(title)</title><style>body{margin:0;background:\(ground);color:\(ink)}
            #ground,#other{height:60px}#other{background:\(other);color:\(otherInk)}button{display:block;width:120px;height:40px;border:0;background:#1877f2;color:#fff}
            img,iframe{display:block;border:0}</style></head><body><div id="ground"></div>\(parts)</body></html>
            """
        }
        let lightPage = page("Light Page", ground: "#fff", ink: "#222", other: "#1b2a4a", otherInk: "#fff")
        let darkPage = page("Dark Page", ground: "oklch(0.18 0.01 260)", ink: "#eee", other: "#f4f4f4", otherInk: "#222")
        fixtureServer.registerRoute("/look/red.svg") { _ in
            LocalHTTPFixtureServer.HTTPResponse(contentType: "image/svg+xml", body: Data("<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"80\" height=\"80\"><rect width=\"80\" height=\"80\" fill=\"#ff0000\"/></svg>".utf8))
        }
        fixtureServer.registerRoute("/look/frame") { _ in .html("<!doctype html><body style='background:#111;color:#fff'>frame") }
        fixtureServer.registerRoute("/look/light") { _ in .html(lightPage) }
        fixtureServer.registerRoute("/look/dark") { _ in .html(darkPage) }
        // A page that allows no styles but its own.
        fixtureServer.registerRoute("/look/strict") { _ in
            LocalHTTPFixtureServer.HTTPResponse(headers: ["Content-Security-Policy": "style-src 'self'; script-src 'self'"],
                                                body: Data("<!doctype html><title>Strict</title><h1 id='ground'>Strict</h1>".utf8))
        }
    }

    /// User story: Aere is set to Dark, then to Light. A light-only page and a dark-only page both follow, live; what
    /// already fits (a dark header, a brand's button, a photo) stays, and no page is loaded again.
    func testPagesFollowAeresLookBothWaysWithoutAReload() async throws {
        relaunchSession(storageID: nil, arguments: [])
        registerPages()
        AereSettings.shared.look = .dark
        defer { AereSettings.shared.look = .system }
        XCTAssertEqual(PageLook.appLook, .dark)
        let tab = try await openTabAndWait(fixtureURL("/look/light"))
        _ = await waitUntil { (try? self.webView(of: tab).window) != nil }
        XCTAssertNil(try webView(of: tab).appearance, "The page has Aere's appearance, not one of its own")
        let turned = await waitUntilAsync(timeout: 5) { (try? await self.color(of: "#ground", in: tab)).map { self.light($0) < 0.25 } ?? false }
        XCTAssertTrue(turned, "A light page is dark")
        let header = try await color(of: "#other", in: tab), brand = try await color(of: "#brand", in: tab), photo = try await color(of: "#photo", in: tab)
        XCTAssertLessThan(light(header), 0.3, "Its dark header stays dark (\(header))")
        XCTAssertGreaterThan(brand.b - brand.r, 0.4, "The blue button stays blue (\(brand))")
        XCTAssertGreaterThan(photo.r - max(photo.g, photo.b), 0.6, "The photo isn't touched (\(photo))")

        _ = try await js("window.stays = 1; 0", in: tab)
        AereSettings.shared.look = .light
        let back = await waitUntilAsync(timeout: 5) { (try? await self.color(of: "#ground", in: tab)).map { self.light($0) > 0.9 } ?? false }
        XCTAssertTrue(back, "Aere turned light: the page is as its makers drew it")
        let stays = try await js("window.stays", in: tab) as? Int
        XCTAssertEqual(stays, 1, "Not loaded again")
        let marks = try await js("document.querySelectorAll('[data-aere-look]').length", in: tab) as? Int
        XCTAssertEqual(marks, 0, "Nothing is left on the page")

        let dark = try await openTabAndWait(fixtureURL("/look/dark"))
        _ = await waitUntil { (try? self.webView(of: dark).window) != nil }
        let lightened = await waitUntilAsync(timeout: 5) { (try? await self.color(of: "#ground", in: dark)).map { self.light($0) > 0.85 } ?? false }
        XCTAssertTrue(lightened, "A dark-only page is light")
        let card = try await color(of: "#other", in: dark), frame = try await color(of: "#frame", in: dark)
        XCTAssertGreaterThan(light(card), 0.85, "Its light card stays light (\(card))")
        XCTAssertGreaterThan(light(frame), 0.85, "The page in its frame turns too (\(frame))")

        // Off: every page as it was made; the site's own answer still counts.
        AereSettings.shared.websitesMatchLook = false
        let off = await waitUntilAsync(timeout: 5) { (try? await self.color(of: "#ground", in: dark)).map { self.light($0) < 0.2 } ?? false }
        XCTAssertTrue(off, "Websites don't match any more")
        let frameOff = await waitUntilAsync(timeout: 5) { (try? await self.color(of: "#frame", in: dark)).map { self.light($0) < 0.2 } ?? false }
        XCTAssertTrue(frameOff, "Nor do the pages in their frames")
        AereSettings.shared.websitesMatchLook = true
        let on = await waitUntilAsync(timeout: 5) { (try? await self.color(of: "#ground", in: dark)).map { self.light($0) > 0.85 } ?? false }
        XCTAssertTrue(on)
        try browser.selectTab(id: dark.id)
        XCTAssertTrue(PageLook.toggle(in: try browser), "This site stays dark")
        let own = await waitUntilAsync(timeout: 5) { (try? await self.color(of: "#ground", in: dark)).map { self.light($0) < 0.2 } ?? false }
        XCTAssertTrue(own)
        XCTAssertTrue(PageLook.toggle(in: try browser))
        XCTAssertNil(PageLook.answer(try XCTUnwrap(dark as? WebKitTab), url: dark.state.url), "The same as Aere's look again: no answer is kept")
    }

    /// A page whose security policy allows no added styles turns too.
    func testAStrictPageTurnsToo() async throws {
        relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Dark"])
        registerPages()
        let tab = try await openTabAndWait(fixtureURL("/look/strict"))
        _ = await waitUntil { (try? self.webView(of: tab).window) != nil }
        let turned = await waitUntilAsync(timeout: 5) { await self.mode(of: tab) == "turned" }
        XCTAssertTrue(turned)
        let ground = try await color(of: "#ground", in: tab)
        XCTAssertLessThan(light(ground), 0.25, "\(ground)")
    }

    /// A dialog's dark cover, or a dark first screen, doesn't make a light page a dark one.
    func testALightPageStaysLightUnderADialog() async throws {
        relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        fixtureServer.registerRoute("/look/hero") { _ in
            .html("<!doctype html><title>Hero</title><body style='margin:0;background:#fff'><div style='height:1500px;background:#111;color:#fff'>Hero</div><div style='height:900px'>")
        }
        let tab = try await openTabAndWait(fixtureURL("/look/hero"))
        _ = await waitUntil { (try? self.webView(of: tab).window) != nil }
        let settled = await waitUntilAsync(timeout: 5) { await self.mode(of: tab) == "native" }
        XCTAssertTrue(settled)
        _ = try await js("(() => { const d = document.createElement('div'); d.style = 'position:fixed;inset:0;background:#000d'; document.body.append(d); document.body.style.overflow = 'hidden'; })()", in: tab)
        _ = await (tab as? WebKitTab)?.evaluateInAereWorld("await new Promise((r) => requestAnimationFrame(() => requestAnimationFrame(r)));")
        let mode = await mode(of: tab)
        XCTAssertEqual(mode, "native")
    }

    /// A dark shop with pictures under the whole page (Steam) turns light, its pictures only a faint pattern. The menu icon
    /// in a clear header stays white over the first picture (Discord) and turns once the page has moved under it.
    func testPicturesUnderThePageAndAHeaderOverOneTurnReadable() async throws {
        relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        registerPages()
        fixtureServer.registerRoute("/look/dark.svg") { _ in
            LocalHTTPFixtureServer.HTTPResponse(contentType: "image/svg+xml", body: Data("<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"80\" height=\"80\"><rect width=\"80\" height=\"80\" fill=\"#101a80\"/></svg>".utf8))
        }
        fixtureServer.registerRoute("/look/white.svg") { _ in
            LocalHTTPFixtureServer.HTTPResponse(contentType: "image/svg+xml", body: Data("<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"24\" height=\"36\"><path d=\"M20 2L4 18L20 34\" stroke=\"white\" stroke-width=\"4\" fill=\"none\"/></svg>".utf8))
        }
        fixtureServer.registerRoute("/look/shop") { _ in
            .html("""
            <!doctype html><title>Shop</title><style>body{margin:0;transition:all .3s;color:#ccd;background:url(/look/dark.svg) repeat,#1b2838}
            #arrow{position:absolute;top:400px;left:10px;width:24px;height:36px;cursor:pointer;background:url(/look/white.svg)}
            #back{position:absolute;inset:0;max-height:500px;background:url(/look/dark.svg) center/cover}#words{position:relative;height:3000px}</style>
            <body><div id="ground" style="height:60px"></div><div style="position:relative"><div id="back"></div>
            <div id="words"><svg id="ink" width="80" height="80" style="position:absolute;top:100px;color:#fff"><rect width="80" height="80" fill="currentColor"/></svg><i id="arrow"></i><p style="margin:0;padding:200px 100px 0;height:20px">Words of the shop</p><i id="over" style="position:absolute;top:300px;width:80px;height:80px"></i></div></div>
            """)
        }
        fixtureServer.registerRoute("/look/header") { _ in
            .html("""
            <!doctype html><title>Header</title><style>body{margin:0;background:#1a2081;color:#fff}header{position:fixed;inset:0 0 auto;z-index:9;height:60px}
            button{margin:10px;padding:0;border:0;background:#ffffff1a}svg{display:block}#hero{height:400px;background:url(/look/dark.svg) center/cover}</style>
            <body><header><div style="position:relative;z-index:2"><button><svg id="icon" width="40" height="40"><rect width="40" height="40" fill="white"/></svg></button></div></header>
            <div id="hero"><h1 style="margin:0;padding-top:120px">Hero</h1></div><div style="height:3000px">Words</div>
            """)
        }
        let shop = try await openTabAndWait(fixtureURL("/look/shop"))
        _ = await waitUntil { (try? self.webView(of: shop).window) != nil }
        let turned = await waitUntilAsync(timeout: 5) { (try? await self.color(of: "#ground", in: shop)).map { self.light($0) > 0.7 } ?? false }
        XCTAssertTrue(turned, "A picture with a dark ground under it doesn't keep the page dark")
        let over = try await color(of: "#over", in: shop), ink = try await color(of: "#ink", in: shop)
        XCTAssertGreaterThan(light(over), 0.6, "The picture behind the words is faint (\(over))")
        XCTAssertLessThan(light(ink), 0.2, "The white words are dark (\(ink))")
        let arrow = try await js("document.getElementById('arrow').getAttribute('data-aere-look')", in: shop) as? String
        XCTAssertEqual(arrow, "halo", "A white icon drawn as a background gets an outline")
        // Another picture under the page, chosen while it is open: faint as well.
        _ = try await js("document.body.style.backgroundImage = 'url(/look/red.svg)'; 0", in: shop)
        let changed = await waitUntilAsync(timeout: 5) { (try? await self.color(of: "#ground", in: shop)).map { self.light($0) > 0.6 && $0.r > $0.g + 0.03 } ?? false }
        XCTAssertTrue(changed)

        let page = try await openTabAndWait(fixtureURL("/look/header"))
        _ = await waitUntil { (try? self.webView(of: page).window) != nil }
        let done = await waitUntilAsync(timeout: 5) { await self.mode(of: page) == "turned" }
        XCTAssertTrue(done)
        let stays = await waitUntilAsync(timeout: 5) { (try? await self.color(of: "#icon", in: page)).map { self.light($0) > 0.9 } ?? false }
        XCTAssertTrue(stays, "White on the dark first picture")
        _ = try await js("scrollTo(0, 900); 0", in: page)
        let follows = await waitUntilAsync(timeout: 5) { (try? await self.color(of: "#icon", in: page)).map { self.light($0) < 0.2 } ?? false }
        XCTAssertTrue(follows, "Dark on the page's light ground")
        _ = try await js("scrollTo(0, 0); 0", in: page)
        let again = await waitUntilAsync(timeout: 5) { (try? await self.color(of: "#icon", in: page)).map { self.light($0) > 0.9 } ?? false }
        XCTAssertTrue(again)
        // A photo opened over the page is what the person wants to see: not a faint pattern.
        _ = try await js("(() => { const d = document.createElement('div'); d.id = 'photo'; d.style = 'position:fixed;inset:0;z-index:99;background:url(/look/red.svg) center/cover'; document.body.append(d); })()", in: page)
        _ = await (page as? WebKitTab)?.evaluateInAereWorld("await new Promise((r) => setTimeout(r, 300));")
        let photo = try await color(of: "#photo", in: page)
        XCTAssertGreaterThan(photo.r - max(photo.g, photo.b), 0.6, "\(photo)")
    }

    /// A tab that a page opens has switches of its own: its look doesn't change its opener's.
    func testATabOpenedByAPageHasSwitchesOfItsOwn() async throws {
        relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Dark"])
        registerPages()
        let openerTab = try await openTabAndWait(fixtureURL("/look/light"))
        let opener = try XCTUnwrap(openerTab as? WebKitTab)
        _ = await waitUntil { (try? self.webView(of: opener).window) != nil }
        _ = try await js("window.open('/look/light', '_blank'); 0", in: opener)
        let engine = try XCTUnwrap(try browser.engine as? WebKitTabEngine)
        let opened = await waitUntil(timeout: 5) { engine.openTabs.contains { $0.openerID == opener.id && $0.webView != nil } }
        XCTAssertTrue(opened)
        let child = try XCTUnwrap(engine.openTabs.first { $0.openerID == opener.id })
        let own = try XCTUnwrap(child.webPreferences), openers = try XCTUnwrap(opener.webPreferences)
        XCTAssertFalse(own === openers)
        XCTAssertEqual(WebKitTabEngine.prefersNear60FPS(own), WebKitTabEngine.prefersNear60FPS(openers), "What was set stays set")
        let filter = try XCTUnwrap(WebKitTabEngine.webKitFeature("ColorFilterEnabled"))
        WebKitTabEngine.setFeature(filter, false, in: own)
        XCTAssertEqual(WebKitTabEngine.isFeatureOn(filter, in: openers), true)
    }

    /// A site on this Mac is left as its makers drew it.
    func testSitesOnThisMacAreLeftAlone() async throws {
        PageLook.includesLocalSites = false
        relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Dark"])
        registerPages()
        let tab = try await openTabAndWait(fixtureURL("/look/light"))
        _ = await waitUntil { (try? self.webView(of: tab).window) != nil }
        let mode = await mode(of: tab)
        XCTAssertEqual(mode, "none", "No script at all")
        let ground = try await color(of: "#ground", in: tab)
        XCTAssertGreaterThan(light(ground), 0.9)
    }
}
