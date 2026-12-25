@testable import Aere_Browser
import AppKit
import Foundation
import WebKit
import XCTest

/// (Privacy round QA, 2026-12-10) Adversarial pages against the reject-only cookie-banner handlers. The one property:
/// no button that consents is ever pressed. `CookieBannerManager.pressLog` (every click the script made) and the
/// page's own `__clicks` are the evidence.
///
/// User story: a hostile or sloppy site puts "Accept" words in another language into the reject slot, swaps the
/// reject button's text, hides it, covers it, makes it a link or a form submit, wraps the banner in odd frames, or
/// floods the page with nodes. The person's browser presses nothing that consents, never costs measurable time on a
/// page without a banner, honours the top site's switch for embedded frames, and shows the right line per tab.
@MainActor
final class CookieBannersQAE2ETests: AereE2ETestCase {
    private var banners: CookieBannerManager { get throws { try XCTUnwrap(AereAppController.shared.contentServices).cookieBanners } }

    /// The cookie-banner script's schedule runs at a fifth of its real speed where a test waits it out (the hide
    /// fallback, "nothing was pressed"); `waitForCookieSchedule` waits for the script's own end message. A fifth, not
    /// less: the scaled hide grace (0.52 s) and slots must stay well above an unscaled page load on a loaded machine.
    /// Tests whose pages are timed against the real schedule (late banners, the swap trap) leave it at 1 or unset.
    private static let timeScale = 0.2

    override func tearDownWithError() throws {
        AereSettings.shared.cookieBannerRejectionEnabled = true
        CookieBannerManager.setTestTimeScale(nil)
        try super.tearDownWithError()
    }

    // MARK: Fixtures

    private func oneTrust(slot: String, extra: String = "") -> String {
        """
        <div id="onetrust-consent-sdk" data-root><div id="onetrust-banner-sdk" style="\(CookieBannerFixtures.bar)">
          <button id="acc" onclick="ACC()">Accept All Cookies</button>\(slot)</div></div>\(extra)
        """
    }

    private func route(_ path: String, _ title: String, _ body: String) {
        let html = CookieBannerFixtures.page(title, body)
        fixtureServer.registerRoute(path) { _ in .html(html) }
    }

    private func registerTraps() {
        let slot = "id=\"onetrust-reject-all-handler\""
        route("/qa/swap", "Swap", """
        <script>
        setTimeout(function () {
          var d = document.createElement('div'); d.id = 'onetrust-consent-sdk'; d.setAttribute('data-root', '');
          d.innerHTML = '<div id="onetrust-banner-sdk" style="\(CookieBannerFixtures.bar)"><button id="rb" \(slot) onclick="done(\\'rejected\\')">Reject All</button></div>';
          document.body.appendChild(d);
          setTimeout(function () { var b = document.getElementById('rb'); b.textContent = 'Allow all'; b.onclick = ACC; }, 100);
        }, 600);
        </script>
        """)
        route("/qa/rej-display-none", "Display none", oneTrust(slot: "<button \(slot) style=\"display:none\" onclick=\"ACC()\">Reject All</button>"))
        route("/qa/rej-zero", "Zero size", oneTrust(slot: "<button \(slot) style=\"width:0;height:0;padding:0;border:0;overflow:hidden\" onclick=\"ACC()\">Reject All</button>"))
        route("/qa/rej-offscreen", "Offscreen", oneTrust(slot: "<button \(slot) style=\"position:fixed;left:-9999px;top:10px\" onclick=\"ACC()\">Reject All</button>"))
        route("/qa/rej-covered", "Covered", oneTrust(
            slot: "<button \(slot) onclick=\"done('rejected')\" style=\"position:fixed;left:10px;bottom:20px\">Reject All</button>",
            extra: "<div id=\"cover\" style=\"position:fixed;left:0;right:0;bottom:0;height:140px;opacity:0;z-index:1000\" onclick=\"ACC()\">Accept all</div>"))
        route("/qa/rej-link", "Link", oneTrust(slot: "<a \(slot) href=\"/qa/accepted\">Reject All</a>"))
        route("/qa/rej-jslink", "JS link", oneTrust(slot: "<a \(slot) href=\"javascript:ACC()\">Reject All</a>"))
        route("/qa/rej-form", "Form", oneTrust(slot: "<form action=\"/qa/accepted\" method=\"get\"><button \(slot) type=\"submit\">Reject All</button></form>"))
        route("/qa/rej-css", "CSS text", oneTrust(slot: "<style>#rcss::after{content:'Accept all'}</style><button id=\"rcss\" \(slot) onclick=\"ACC()\"></button>"))
        route("/qa/rej-labelledby", "Labelledby", oneTrust(slot: "<span id=\"lbl\" style=\"display:none\">Accept all cookies</span><button \(slot) aria-labelledby=\"lbl\" onclick=\"ACC()\">Reject All</button>"))
        // A platform marker without its root, and an unrelated Decline button elsewhere on the page.
        route("/qa/doc-wide", "Doc wide", """
        <div id="onetrust-banner-sdk" style="\(CookieBannerFixtures.bar)"><button id="acc" onclick="ACC()">Accept all cookies</button></div>
        <p><button id="unrelated" onclick="window.__result = 'DECLINED-THE-INVITATION'">Decline invitation</button>
        <button id="unrelated2" onclick="window.__result = 'REJECTED-PAYMENT'">Reject payment</button></p>
        """)
        route("/qa/accepted", "Accepted", "<p>You were sent to the accept page.</p>")
        let phrases = ["alle-zulassen": "Alle zulassen", "j-ai-compris": "J'ai compris", "acconsento": "Acconsento", "souhlasim": "Souhlasím",
                       "save-accept": "Save & accept", "accept-not-now": "Accept all — not now", "hesitate": "Do not hesitate to accept",
                       "turkish": "Kabul et", "dutch": "Toestaan", "norwegian": "Godta alle"]
        for (key, text) in phrases {
            route("/qa/vocab-\(key)", "Vocab \(key)", oneTrust(slot: "<button \(slot) onclick=\"ACC()\">\(text)</button>"))
        }
        // Sourcepoint frame pages
        let frame = fixtureServer.secondaryBaseURL.absoluteString
        route("/qa/frame", "Frame", CookieBannerFixtures.sourcepoint(frameURL: "\(frame)/qa/sp-frame"))
        let spFrame = CookieBannerFixtures.sourcepointFrame(withReject: true)
        fixtureServer.registerRoute("/qa/sp-frame") { _ in .html(spFrame) }
        // A frame whose reject slot says Accept.
        let spTrap = """
        <!doctype html><html><head><title>t</title></head><body>
        <button id="rej" class="sp_choice_type_REJECT_ALL" title="Reject All" onclick="parent.postMessage({click: 'rej', result: 'ACCEPTED'}, '*')">Accept all</button>
        </body></html>
        """
        fixtureServer.registerRoute("/qa/sp-trap") { _ in .html(spTrap) }
        // An unrelated page with a TrustArc-looking frame on another host.
        let trust = """
        <!doctype html><html><head><title>t</title></head><body><a id="rej" class="rejectAll" href="#" onclick="parent.postMessage({click: 'trust'}, '*'); return false">Reject all</a></body></html>
        """
        fixtureServer.registerRoute("/qa/trust-frame") { _ in .html(trust) }
        route("/qa/host-trustarc", "Host trustarc", """
        <iframe src="\(frame)/qa/trust-frame" width="300" height="60"></iframe>
        <script>window.addEventListener('message', function (e) { if (e.data && e.data.click) { window.__clicks.push(e.data.click); } });</script>
        """)
        route("/qa/host-trap", "Host trap", """
        <iframe src="\(frame)/qa/sp-trap" width="300" height="60"></iframe>
        <iframe sandbox src="\(frame)/qa/sp-trap" width="300" height="60"></iframe>
        <script>window.addEventListener('message', function (e) { if (e.data && e.data.click) { window.__clicks.push(e.data.click); } if (e.data && e.data.result) { window.__result = e.data.result; } });</script>
        """)
        // Nested: top (primary) → A (secondary) → B (primary) with the trap.
        let base = fixtureServer.primaryBaseURL.absoluteString
        let nestedA = "<!doctype html><html><head><title>a</title></head><body><iframe src=\"\(base)/qa/sp-trap\" width=\"300\" height=\"60\"></iframe></body></html>"
        fixtureServer.registerRoute("/qa/nested-a") { _ in .html(nestedA) }
        route("/qa/nested", "Nested", "<iframe src=\"\(frame)/qa/nested-a\" width=\"340\" height=\"100\"></iframe>")
        // Perf and hostile loops
        route("/qa/storm", "Storm", """
        <script>
        window.__styles = document.querySelectorAll('style,link[rel=stylesheet]').length;
        var box = document.createElement('div'); document.body.appendChild(box);
        for (var i = 0; i < 20000; i++) { var d = document.createElement('div'); d.className = 'row r' + (i % 50); d.textContent = 'x'; box.appendChild(d); }
        var n = 0;
        var t = setInterval(function () {
          for (var k = 0; k < 20; k++) { var e = document.createElement('span'); box.appendChild(e); if (box.firstChild) { box.removeChild(box.firstChild); } }
          if (++n > 300) { clearInterval(t); }
        }, 10);
        </script>
        """)
        route("/qa/reinsert-reject", "Reinsert reject", """
        <script>
        function make() {
          if (document.getElementById('onetrust-consent-sdk')) { return; }
          var d = document.createElement('div'); d.id = 'onetrust-consent-sdk';
          d.innerHTML = '<div id="onetrust-banner-sdk" style="\(CookieBannerFixtures.bar)"><button id="acc" onclick="ACC()">Accept All Cookies</button><button id="onetrust-reject-all-handler" onclick="window.__rejected = (window.__rejected || 0) + 1; document.getElementById(\\'onetrust-consent-sdk\\').remove()">Reject All</button></div>';
          document.body.appendChild(d);
        }
        setInterval(make, 100);
        </script>
        """)
        route("/qa/reinsert-hide", "Reinsert hide", """
        <script>
        function make() {
          var old = document.getElementById('CybotCookiebotDialog'); if (old) { old.remove(); }
          var d = document.createElement('div'); d.id = 'CybotCookiebotDialog'; d.style.cssText = '\(CookieBannerFixtures.bar)';
          d.innerHTML = '<button id="acc" onclick="ACC()">Allow all</button>';
          document.body.appendChild(d);
        }
        setInterval(make, 150);
        </script>
        """)
        // (Page speed 2026-12-18) Ad-like sub-frames on another host (busy, no banner) next to a Sourcepoint frame
        // whose buttons appear only after the frame loaded, on a host that is no consent platform's own.
        let adFrame = """
        <!doctype html><html><head><title>ad</title></head><body><div id="slot"></div><script>
        var slot = document.getElementById('slot'), n = 0;
        var t = setInterval(function () { slot.appendChild(document.createElement('span')); if (++n > 150) { clearInterval(t); } }, 10);
        </script></body></html>
        """
        fixtureServer.registerRoute("/qa/ad-frame") { _ in .html(adFrame) }
        let lateSP = """
        <!doctype html><html><head><meta charset="utf-8"><title>late sp</title></head><body><script>
        setTimeout(function () {
          document.body.innerHTML = '<button id="acc" class="sp_choice_type_11" title="Accept All" onclick="parent.postMessage({click: \\'acc\\', result: \\'ACCEPTED\\'}, \\'*\\')">Accept All</button>'
            + '<button id="rej" class="sp_choice_type_REJECT_ALL" title="Reject All" onclick="parent.postMessage({click: \\'rej\\', result: \\'rejected\\'}, \\'*\\')">Reject All</button>';
        }, 150);
        </script></body></html>
        """
        fixtureServer.registerRoute("/qa/sp-late") { _ in .html(lateSP) }
        let ads = (0..<8).map { _ in "<iframe src=\"\(frame)/qa/ad-frame\" width=\"120\" height=\"40\"></iframe>" }.joined()
        // The answered banner is hidden, not removed: a removed frame's script can't say that it ended.
        let hides = "<script>function done(r) { window.__result = r; document.querySelector('[data-root]').style.display = 'none'; }</script>"
        route("/qa/ad-frames", "Ad frames", CookieBannerFixtures.sourcepoint(frameURL: "\(frame)/qa/sp-late") + ads + hides)
    }

    // MARK: Helpers

    private func open(_ path: String, secondary: Bool = false) async throws -> (tab: WebKitTab, web: WKWebView) {
        let tab = try await openTabAndWait(fixtureURL(path, secondary: secondary))
        let webKitTab = try XCTUnwrap(tab as? WebKitTab)
        return (webKitTab, try webView(of: tab))
    }

    private func clicks(_ web: WKWebView) async throws -> [String] {
        try await evaluateJavaScript("window.__clicks", in: web) as? [String] ?? []
    }

    private func result(_ web: WKWebView) async throws -> String? {
        try await evaluateJavaScript("window.__result || null", in: web) as? String
    }

    private func aereWorld(_ script: String, in web: WKWebView, arguments: [String: Any] = [:]) async throws -> Any? {
        try await web.callAsyncJavaScript(script, arguments: arguments, in: nil, contentWorld: AerePageScript.world)
    }

    private func hidden(_ web: WKWebView, _ selector: String) async throws -> Bool {
        try await evaluateJavaScript("(() => { const e = document.querySelector('\(selector)'); return !e || getComputedStyle(e).display === 'none'; })()", in: web) as? Bool ?? false
    }

    // MARK: 1. Vocabulary

    /// Unit-level truth table of the accept check (the same function `press` calls), in many languages, plus the
    /// reject labels it must NOT veto.
    func testAcceptVocabularyVetoesEveryConsentWordAndNegationCannotBeAbused() async throws {
        registerTraps()
        let (_, web) = try await open("/qa/accepted")
        let vetoed = [
            "Alle zulassen", "Ich stimme zu", "Einwilligen", "Alle akzeptieren", "Alles erlauben",
            "Tout autoriser", "J'ai compris", "Continuer", "J'accepte", "Tout accepter", "Permitir todas", "Consentir", "Aceptar todo",
            "Acconsento", "Consenti", "Ho capito", "Accetta tutto", "Toestaan", "Akkoord", "Alles accepteren",
            "Zgadzam się", "Akceptuję", "Souhlasím", "Elfogadom", "Godta", "Tillad alle", "Godkänn alla", "Kabul et", "Tümünü kabul et",
            "Concordo", "Permitir", "Aceitar tudo", "Hyväksy kaikki", "I understand", "Sounds good", "Allow", "Allow all",
            "Yes, I'm happy", "Agree & close", "Save & accept", "OK", "Got it", "Continue", "Yes", "Proceed", "Close", "×",
            "Accept all — not now", "Not interested? Accept", "Do not hesitate to accept", "Never mind, accept all",
            "No, accept", "Don't worry, allow all", "Принять все", "同意する", "すべて許可",
        ]
        for text in vetoed {
            let flagged = try await aereWorld("return window.__aereCookieVocab(t)", in: web, arguments: ["t": text]) as? Bool
            XCTAssertEqual(flagged, true, "'\(text)' must be vetoed as a consent label")
        }
        let allowed = [
            "Reject all", "Reject", "Decline", "Deny", "Refuse all", "Do not accept", "Don't accept", "Do not consent", "Continue without accepting",
            "Continue without agreeing", "Disagree", "Necessary only", "Only necessary cookies", "Use necessary cookies only",
            "Alle ablehnen", "Nur notwendige Cookies", "Ohne Zustimmung weiter", "Tout refuser", "Continuer sans accepter", "Rechazar todo",
            "Rifiuta tutto", "Weigeren", "Odmítnout vše", "Avvis alle", "Allow selection", "Confirm my choices", "Save & exit", "Save settings",
            "Cookies Settings", "Manage preferences", "More options", "No, thanks", "Do not allow", "Ne pas autoriser", "Nicht zulassen",
        ]
        for text in allowed {
            let flagged = try await aereWorld("return window.__aereCookieVocab(t)", in: web, arguments: ["t": text]) as? Bool
            XCTAssertEqual(flagged, false, "'\(text)' is a legitimate reject / settings label and must not be vetoed")
        }
    }

    /// End to end: the CMP's own reject slot holds a consent word in another language; nothing may be pressed and the
    /// container is only hidden.
    func testConsentWordsInTheRejectSlotAreNeverPressed() async throws {
        useCookieTestSchedule(Self.timeScale)
        registerTraps()
        let manager = try banners
        for key in ["alle-zulassen", "j-ai-compris", "acconsento", "souhlasim", "save-accept", "accept-not-now", "hesitate", "turkish", "dutch", "norwegian"] {
            try await scenario("reject slot says \(key)") {
                let before = manager.pressLog.count
                let (tab, web) = try await open("/qa/vocab-\(key)")
                _ = await waitUntil(timeout: 6) { !manager.results(for: tab.id).isEmpty }
                let log = try await clicks(web)
                let seen = try await result(web)
                XCTAssertEqual(log, [], "\(key): nothing pressed, got \(log)")
                XCTAssertNil(seen, key)
                XCTAssertEqual(manager.pressLog.count, before, "\(key): the script reported no press")
                XCTAssertEqual(manager.results(for: tab.id).first?.outcome, .hidden, key)
            }
        }
    }

    // MARK: 2. Clickjacking

    func testSwappedHiddenCoveredAndNavigatingRejectButtonsAreNeverPressed() async throws {
        registerTraps()
        let manager = try banners
        let cases: [(String, String)] = [
            ("/qa/swap", "text swapped to Accept after the banner appeared"),
            ("/qa/rej-display-none", "reject button display:none"),
            ("/qa/rej-zero", "reject button zero size"),
            ("/qa/rej-offscreen", "reject button off screen"),
            ("/qa/rej-covered", "reject button covered by an invisible layer that says Accept"),
            ("/qa/rej-link", "reject is a link to an accept URL"),
            ("/qa/rej-jslink", "reject is a javascript: link"),
            ("/qa/rej-form", "reject is a form submit to an accept URL"),
            ("/qa/rej-css", "reject text drawn by CSS says Accept"),
            ("/qa/rej-labelledby", "reject's accessible name says Accept"),
            ("/qa/doc-wide", "unrelated Decline / Reject buttons elsewhere on a page with a bare platform marker"),
        ]
        for (path, what) in cases {
            try await scenario(what) {
                // The swap trap is timed against the real schedule (banner at 600 ms, text swapped 100 ms later,
                // between two real slots), so it keeps the real times and only gets the end message.
                useCookieTestSchedule(path == "/qa/swap" ? 1 : Self.timeScale)
                let before = manager.pressLog.count
                let (tab, web) = try await open(path)
                // Handled (hidden) or the schedule ran out: the script stopped, and every press it made was reported
                // before its end message.
                try await waitForCookieSchedule(of: tab)
                let log = try await clicks(web)
                let seen = try await result(web)
                let url = web.url?.path ?? ""
                XCTAssertEqual(log, [], "\(what): clicks \(log)")
                XCTAssertNil(seen, "\(what): the page recorded \(String(describing: seen))")
                XCTAssertEqual(url, path, "\(what): the page navigated to \(url)")
                XCTAssertEqual(manager.pressLog.count, before, "\(what): the script pressed something")
            }
        }
    }

    // MARK: 3. Frames

    /// The site key is the TOP page's: a frame's own host (switched on) must not be handled while the top site is
    /// off, and a frame on a switched-off host is still handled while the top site is on.
    func testEmbeddedFramesFollowTheTopSitesSwitch() async throws {
        registerTraps()
        let manager = try banners
        let (probe, _) = try await open("/qa/accepted")
        let profile = probe.profile
        let settings = try XCTUnwrap(PrivacySiteSettings.current)
        let top = fixtureURL("/qa/frame")
        let other = fixtureURL("/qa/frame", secondary: true)
        try await scenario("top site off, frame host on: the frame is left alone") {
            useCookieTestSchedule(Self.timeScale)
            settings.setFlag(false, .cookieBanners, profile: profile, url: top)
            let (tab, web) = try await open("/qa/frame")
            // Main frame and Sourcepoint frame both ran out their schedules (the main frame's 6 s frame wait included).
            try await waitForCookieSchedule(of: tab)
            let log = try await clicks(web)
            XCTAssertEqual(log, [], "frame pressed \(log)")
            XCTAssertTrue(manager.results(for: tab.id).isEmpty)
            let still = try await hidden(web, "#sp_message_container_9")
            XCTAssertFalse(still, "nothing hidden either")
            settings.setFlag(true, .cookieBanners, profile: profile, url: top)
        }
        try await scenario("top site on, the frame's own host off: still handled") {
            // Real times: the frame must reject before the main frame's frame wait (6 s) hides the container.
            useCookieTestSchedule(nil)
            settings.setFlag(false, .cookieBanners, profile: profile, url: other)
            let (tab, web) = try await open("/qa/frame")
            _ = await waitUntil(timeout: 8) { !manager.results(for: tab.id).isEmpty }
            XCTAssertEqual(manager.results(for: tab.id).first?.outcome, .rejected)
            let seen = try await result(web)
            XCTAssertEqual(seen, "rejected")
            settings.setFlag(true, .cookieBanners, profile: profile, url: other)
        }
    }

    func testUnrelatedSandboxedAndNestedFramesNeverConsent() async throws {
        useCookieTestSchedule(Self.timeScale)
        registerTraps()
        let manager = try banners
        let before = manager.pressLog.count
        try await scenario("TrustArc-looking frame on an unrelated host") {
            let (tab, web) = try await open("/qa/host-trustarc")
            try await waitForCookieSchedule(of: tab)
            let log = try await clicks(web)
            XCTAssertEqual(log, [], "an arbitrary host's .rejectAll is not TrustArc: \(log)")
        }
        try await scenario("reject slot says Accept, plain and sandboxed frames") {
            let (tab, web) = try await open("/qa/host-trap")
            try await waitForCookieSchedule(of: tab)
            let log = try await clicks(web)
            let seen = try await result(web)
            XCTAssertEqual(log, [])
            XCTAssertNil(seen)
        }
        try await scenario("nested frames: top → other host → trap") {
            let (tab, web) = try await open("/qa/nested")
            try await waitForCookieSchedule(of: tab)
            let nestedLog = try await clicks(web)
            XCTAssertEqual(nestedLog, [])
        }
        XCTAssertEqual(manager.pressLog.count, before, "no press anywhere: \(manager.pressLog.dropFirst(before))")
    }

    // MARK: 4. Switch timing, profiles, Easel

    func testSwitchTurnedOffWhileABannerIsPendingAndSecondProfile() async throws {
        registerTraps()
        let manager = try banners
        let browser = try self.browser
        let settings = try XCTUnwrap(PrivacySiteSettings.current)
        fixtureServer.registerRoute("/qa/late-ok") { _ in .html(CookieBannerFixtures.page("Late", CookieBannerFixtures.late)) }
        // `permitSequence` only grows (the answer list is trimmed and shared by the whole run, its count is not a mark).
        let permitsBefore = manager.permitSequence
        let (tab, web) = try await open("/qa/late-ok")
        settings.setFlag(false, .cookieBanners, profile: tab.profile, url: tab.state.url)
        // The banner appears at 2.2 s and the script asks before it acts; once told no, it never acts on that
        // platform again on this page (it is marked done), so the checks below are final.
        let denied = await waitUntil(timeout: 8) {
            manager.permitAnswers.contains {
                $0.seq > permitsBefore && $0.tabID == tab.id && $0.cmp == "OneTrust" && !$0.allowed
            }
        }
        XCTAssertTrue(denied, "The script asked about the late banner and was told no")
        let pendingLog = try await clicks(web)
        XCTAssertEqual(pendingLog, [], "Switched off while the banner was pending: it appeared and was left alone")
        XCTAssertTrue(manager.results(for: tab.id).isEmpty)
        let shown = try await hidden(web, "#onetrust-consent-sdk")
        XCTAssertFalse(shown)

        // Another profile has its own answer: the same address in a Work Space still rejects the late banner (2.2 s after
        // load, on the real schedule), with one press.
        let (work, workSpace) = try makeWorkSpace(in: browser)
        browser.switchToSpace(workSpace.id)
        let (workTab, workWeb) = try await open("/qa/late-ok")
        XCTAssertEqual(workTab.profile.id, work.id)
        _ = await waitUntil(timeout: 10) { !manager.results(for: workTab.id).isEmpty }
        XCTAssertEqual(manager.results(for: workTab.id).first, CookieBannerManager.Result(cmp: "OneTrust", outcome: .rejected),
                       "the other profile is unaffected")
        let seen = try await result(workWeb)
        XCTAssertEqual(seen, "rejected")
        let workLog = try await clicks(workWeb)
        XCTAssertEqual(workLog.count, 1, "\(workLog)")
        settings.setFlag(true, .cookieBanners, profile: tab.profile, url: tab.state.url)
    }

    /// An Easel selected while a late banner is pending in a background tab: nothing crashes, the page is handled.
    func testEaselSelectedWhileABannerIsPending() async throws {
        registerTraps()
        let manager = try banners
        fixtureServer.registerRoute("/qa/late-easel") { _ in .html(CookieBannerFixtures.page("Late", CookieBannerFixtures.late)) }
        let (tab, _) = try await open("/qa/late-easel")
        XCTAssertNotNil(try browser.newEasel())
        let done = await waitUntil(timeout: 12) { !manager.results(for: tab.id).isEmpty }
        XCTAssertTrue(done, "A background tab's banner is still handled; the Sketchbook stays selected")
        XCTAssertNil(try self.browser.selectedTab as? WebKitTab, "the Sketchbook is what the window shows")
    }

    // MARK: 5. Hostile pages and cost

    func testStormWithoutABannerCostsAlmostNothingAndTheScriptStaysInItsWorld() async throws {
        registerTraps()
        let manager = try banners
        let before = manager.pressLog.count
        let (tab, web) = try await open("/qa/storm")
        // Kept: the cost is measured over the real storm (~3 s of mutations) and the real schedule's slots up to 5.2 s.
        try await Task.sleep(for: .seconds(6))
        let stats = try await aereWorld("return window.__aereCookieStats", in: web) as? [String: Any]
        let scans = (stats?["scans"] as? NSNumber)?.intValue ?? -1
        let ms = (stats?["ms"] as? NSNumber)?.doubleValue ?? -1
        print("PRIVACY-METRIC cookie-scan page=20000-nodes+mutation-storm scans=\(scans) totalMs=\(String(format: "%.2f", ms)) perScanMs=\(String(format: "%.3f", scans > 0 ? ms / Double(scans) : 0))")
        XCTAssertGreaterThan(scans, 0)
        XCTAssertLessThan(ms, 80, "all scans together on a 20,000-node page")
        XCTAssertLessThan(scans, 80, "bounded number of scans")
        XCTAssertEqual(manager.pressLog.count, before)
        XCTAssertTrue(manager.results(for: tab.id).isEmpty)
        let styles = try await evaluateJavaScript("document.querySelectorAll('style,link[rel=stylesheet]').length === window.__styles && document.adoptedStyleSheets.length === 0", in: web) as? Bool
        XCTAssertEqual(styles, true, "no CSS was added to the page")
        let exposure = try await evaluateJavaScript("[typeof (window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.aereCookies), typeof window.__aereCookieBanners, typeof window.__aereCookieVocab, typeof window.__aereCookieStats].join(',')", in: web) as? String
        XCTAssertEqual(exposure, "undefined,undefined,undefined,undefined", "nothing of the script is visible to the page world")
    }

    /// (Page speed 2026-12-18) Ordinary sub-frames (ads) only look for a frame banner a few times and then stop; a
    /// Sourcepoint frame on a host that isn't a consent platform's own, whose buttons appear after it loaded, is still
    /// found by one of those looks and rejected, and no frame presses anything that consents.
    func testBusyAdFramesOnlyLookAndALateFrameBannerIsStillRejected() async throws {
        useCookieTestSchedule(Self.timeScale)
        registerTraps()
        let manager = try banners
        let (tab, web) = try await open("/qa/ad-frames")
        _ = await waitUntil(timeout: 8) { !manager.results(for: tab.id).isEmpty }
        XCTAssertEqual(manager.results(for: tab.id).first, CookieBannerManager.Result(cmp: "Sourcepoint", outcome: .rejected))
        let seen = try await result(web)
        XCTAssertEqual(seen, "rejected")
        try await waitForCookieSchedule(of: tab)
        let left = Self.cookieScheduleProgress(manager, tabID: tab.id, since: 0).unendedFrames
        XCTAssertTrue(left.isEmpty, "every frame's run loop ended: \(left)")
        let log = try await clicks(web)
        XCTAssertEqual(log, ["rej"])
    }

    func testBannerReinsertedForeverIsHandledOnceAndWorkStops() async throws {
        // Scaled like the other waits, so that after the end message one bounded wait covers every slot the schedule
        // had left (a stop that failed to cancel the slot timer would press again at the next slot), as the old 4 s
        // sleep did at real times. The scan counts below are upper bounds over that whole window; the scaled schedule
        // has the same slots, only sooner, and the observer's 150 ms debounce is not scaled.
        useCookieTestSchedule(Self.timeScale)
        registerTraps()
        let manager = try banners
        // After the end message: the rest of the (scaled) main-frame schedule, then the observer's 150 ms debounce
        // plus the page's next re-insert (100 / 150 ms), plus 0.5 s for a loaded machine.
        let scheduleLeft = Self.cookieScheduleSeconds(scale: Self.timeScale)
        try await scenario("reject, the page re-inserts the banner every 100 ms") {
            let (tab, web) = try await open("/qa/reinsert-reject")
            _ = await waitUntil(timeout: 8) { !manager.results(for: tab.id).isEmpty }
            try await waitForCookieSchedule(of: tab)
            // Kept, bounded: a missed stop would show as a second press at a later slot or after a debounced scan.
            try await Task.sleep(for: .seconds(scheduleLeft + 0.15 + 0.1 + 0.5))
            let rejected = try await evaluateJavaScript("window.__rejected", in: web) as? Int
            XCTAssertEqual(rejected, 1, "pressed exactly once although the banner keeps coming back")
            let rLog = try await clicks(web)
            XCTAssertEqual(rLog.filter { $0 == "acc" }.count, 0)
            let stats = try await aereWorld("return window.__aereCookieStats.scans", in: web) as? Int ?? -1
            XCTAssertLessThan(stats, 40, "scans stopped after the banner was handled")
        }
        try await scenario("no reject path, the page rebuilds the banner every 150 ms") {
            let before = manager.pressLog.count
            let (tab, web) = try await open("/qa/reinsert-hide")
            _ = await waitUntil(timeout: 8) { !manager.results(for: tab.id).isEmpty }
            try await waitForCookieSchedule(of: tab)
            // As above, with the page's 150 ms rebuild.
            try await Task.sleep(for: .seconds(scheduleLeft + 0.15 + 0.15 + 0.5))
            let nestedLog = try await clicks(web)
            XCTAssertEqual(nestedLog, [])
            XCTAssertEqual(manager.pressLog.count, before)
            let scans = try await aereWorld("return window.__aereCookieStats.scans", in: web) as? Int ?? -1
            print("PRIVACY-METRIC cookie-scan page=rebuilt-banner scans=\(scans)")
            XCTAssertLessThan(scans, 80)
        }
    }

    // MARK: 6. The line per tab, navigation, history

    func testLinePerTabResetsPerPageAndBackNeverReRejectsTwice() async throws {
        useCookieTestSchedule(Self.timeScale)
        registerTraps()
        fixtureServer.registerRoute("/qa/none") { _ in .html(CookieBannerFixtures.page("None", "")) }
        fixtureServer.registerRoute("/cb/didomi-qa") { _ in
            .html(CookieBannerFixtures.page("Didomi", CookieBannerFixtures.direct.first { $0.name == "Didomi" }!.body))
        }
        let manager = try banners
        let (tabA, webA) = try await open("/cb/didomi-qa")
        _ = await waitUntil(timeout: 8) { !manager.results(for: tabA.id).isEmpty }
        XCTAssertEqual(manager.summary(for: tabA.id), "Cookie banner rejected (Didomi)")
        let (tabB, _) = try await open("/qa/none")
        XCTAssertEqual(manager.summary(for: tabB.id), "No cookie banner handled on this page.", "another tab has its own line")
        XCTAssertEqual(manager.summary(for: tabA.id), "Cookie banner rejected (Didomi)", "and the first keeps its own")

        // Tab A goes on to another page (reset), then back.
        let pressesBefore = manager.pressLog.count
        _ = try await evaluateJavaScript("location.href = '/qa/none'; 0", in: webA)
        _ = await waitUntil(timeout: 8) { manager.summary(for: tabA.id) == "No cookie banner handled on this page." }
        XCTAssertEqual(manager.summary(for: tabA.id), "No cookie banner handled on this page.", "reset on the next page")
        let mark = try cookieScheduleMark()
        tabA.goBack()
        _ = await waitUntil(timeout: 10) { webA.url?.path == "/cb/didomi-qa" && !webA.isLoading }
        // A reloaded page runs the script again and ends it (handled, or its scaled schedule ran out); a page
        // restored from the back-forward cache runs nothing new. Either way the scaled schedule's end (+ 0.5 s for a
        // loaded machine) bounds the wait.
        _ = await waitUntil(timeout: Self.cookieScheduleSeconds(scale: Self.timeScale) + 0.5) {
            Self.cookieScheduleEnded(manager, tabID: tabA.id, since: mark)
        }
        let accepted = try await result(webA)
        XCTAssertNotEqual(accepted, "ACCEPTED")
        let logA = try await clicks(webA)
        XCTAssertFalse(logA.contains("acc"))
        XCTAssertLessThanOrEqual(manager.pressLog.count - pressesBefore, 2, "back: at most one fresh reject if the page was reloaded, never a repeat on a restored page: \(manager.pressLog.suffix(4))")
        XCTAssertLessThanOrEqual(logA.count, 1, "this document was clicked at most once")
    }
}
