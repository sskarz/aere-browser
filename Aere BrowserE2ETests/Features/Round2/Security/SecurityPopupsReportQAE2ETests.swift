@testable import Aere_Browser
import AppKit
import Foundation
import WebKit
import XCTest

/// (Round 2, 2026-12-10, security QA) Adversarial pop-ups and Privacy Report: hostile pages, other profiles, Split
/// View, pages with no site, a burst of blocked loads, and a card full of huge numbers and long names.
@MainActor
final class SecurityPopupsReportQAE2ETests: AereE2ETestCase {
    private var port: Int { fixtureServer.primaryBaseURL.port ?? 0 }

    override func setUpWithError() throws {
        try super.setUpWithError()
        registerRoutes()
    }

    override func tearDownWithError() throws {
        TabNoticeView.answerDelay = 0.5
        PrivacyReportRecorder.flushDelay = 2
        try super.tearDownWithError()
    }

    private func registerRoutes() {
        let frame = fixtureServer.secondaryBaseURL.appendingPathComponent("pq/frame").absoluteString
        fixtureServer.registerRoute("/pq/frame") { _ in
            .html("<!doctype html><script>window.open('/pq/child?from=frame', '_blank'); setTimeout(() => window.open('/pq/child?from=frame2'), 300);</script>")
        }
        fixtureServer.registerRoute("/pq/hostile") { _ in
            .html("""
            <!doctype html><html><head><meta charset="utf-8"><title>Hostile</title></head><body>
            <a id="lnk" target="_blank" href="/pq/child?from=timerlink">link</a>
            <iframe src="\(frame)"></iframe>
            <script>
            for (let i = 0; i < 40; i++) window.open('/pq/child?from=loop' + i, '_blank');
            setTimeout(() => window.open('/pq/child?from=t1'), 200);
            setTimeout(() => document.getElementById('lnk').click(), 300);
            let n = 0; const id = setInterval(() => { window.open('/pq/child?from=iv' + n); if (++n > 8) clearInterval(id); }, 100);
            addEventListener('pagehide', () => window.open('/pq/child?from=unload'));
            </script></body></html>
            """)
        }
        fixtureServer.registerRoute("/pq/clicks") { _ in
            .html("""
            <!doctype html><html><head><meta charset="utf-8"><title>Clicks</title></head><body>
            <button id="two" style="width:160px;height:40px" onclick="window.open('/pq/child?from=two-a'); window.open('/pq/child?from=two-b')">two</button>
            <a id="user" target="_blank" href="/pq/child?from=userlink" style="display:block;width:160px;height:40px">link</a>
            </body></html>
            """)
        }
        fixtureServer.registerRoute("/pq/later") { _ in
            .html("""
            <!doctype html><html><head><meta charset="utf-8"><title>Later</title></head><body>
            <button id="later" style="width:160px;height:40px" onclick="window.__c = (window.__c || 0) + 1; setTimeout(() => window.open('/pq/child?from=later'), 1600)">later</button>
            </body></html>
            """)
        }
        fixtureServer.registerRoute("/pq/auto") { _ in
            .html("<!doctype html><title>Auto</title><script>setTimeout(() => window.open('/pq/child?from=auto'), 150);</script>")
        }
        fixtureServer.registerRoute("/pq/child") { _ in
            .html("<!doctype html><html><head><title>Child</title></head><body>child</body></html>")
        }
        let port = port
        fixtureServer.registerRoute("/pq/many") { _ in
            .html("""
            <!doctype html><html><head><meta charset="utf-8"><title>Many</title></head><body><script>
            for (let i = 0; i < 500; i++) { const img = new Image(); img.src = 'http://ads.manyco.localhost:\(port)/ads/i' + i + '.gif'; document.body.appendChild(img); }
            addEventListener('load', () => { document.title = 'Many Done'; });
            </script></body></html>
            """)
        }
    }

    private func notice(in window: NSWindow) -> TabNoticeView? {
        driver.findView(identifier: PopupBlocker.noticeIdentifier, in: window) as? TabNoticeView
    }

    private func press(_ identifier: String, in window: NSWindow) async throws {
        await waitUntilTakesAnswers(identifier, in: window)
        window.layoutIfNeeded()
        let button = try XCTUnwrap(driver.findView(identifier: identifier, in: window), "Missing \(identifier)")
        driver.clickInWindow(at: button.convert(NSPoint(x: button.bounds.midX, y: button.bounds.midY), to: nil), in: window)
    }

    private func childRequests() -> Int { fixtureServer.requestCount(matchingPath: "/pq/child") }

    // MARK: Pop-ups

    /// Story: a hostile page opens windows from a load loop, timers, an interval, a cross-origin frame, a scripted
    /// link click and on unload. Nothing opens, one banner counts them, and leaving the page takes the banner with it.
    /// A real click that opens two windows is capped; a real click on a target=_blank link opens.
    func testHostilePageCannotOpenAnythingAndTheBannerDiesWithThePage() async throws {
        let browser = try browser
        let window = try XCTUnwrap(browser.window)
        let tab = try await openTabAndWait(fixtureURL("/pq/hostile"))
        let web = try webView(of: tab)
        let tabsBefore = browser.selectedTab?.id

        try await scenario("Nothing opens, one banner, the count matches") {
            let settled = await waitUntil(timeout: 8) { ((tab as? WebKitTab)?.popupsBlockedWithoutGesture ?? 0) >= 45 }
            XCTAssertTrue(settled, "Blocked \((tab as? WebKitTab)?.popupsBlockedWithoutGesture ?? -1)")
            try await Task.sleep(for: .milliseconds(800))
            XCTAssertEqual(childRequests(), 0, "No window ever loaded")
            XCTAssertEqual(browser.selectedTab?.id, tabsBefore)
            XCTAssertEqual(driver.findViews(identifier: PopupBlocker.noticeIdentifier, in: window).count, 1, "One banner, never a stack")
            let counted = (tab as? WebKitTab)?.popupNotice?.count
            XCTAssertEqual(notice(in: window)?.accessibilityValue() as? String, counted.map(String.init))
            XCTAssertEqual(counted, (tab as? WebKitTab)?.popupsBlockedWithoutGesture)
            XCTAssertTrue(web.window != nil && notice(in: window)?.isDescendant(of: web) == true)
        }
        try await scenario("Leaving the page (its unload handler opens one more) leaves no banner behind") {
            tab.load(fixtureURL("/pq/clicks"))
            _ = await waitForLoad(of: tab, title: "Clicks")
            try await Task.sleep(for: .milliseconds(700))
            XCTAssertNil(notice(in: window), "The old page's banner didn't follow the user")
            XCTAssertNil((tab as? WebKitTab)?.popupNotice)
            XCTAssertEqual(childRequests(), 0)
        }
        try await scenario("A real click that opens two windows opens at most two; a real link click opens") {
            do { let clicked = try await clickElement("#two", in: web); XCTAssertTrue(clicked) }
            let opened = await waitUntil(timeout: 8) { self.childRequests() >= 1 }
            XCTAssertTrue(opened, "The user's click opened a window")
            try await Task.sleep(for: .milliseconds(500))
            XCTAssertLessThanOrEqual(childRequests(), 2)
            XCTAssertNil(notice(in: window), "A user's windows never raise the banner")
            browser.selectTab(id: tab.id)
            _ = await waitUntil(timeout: 5) { web.window != nil }
            let before = childRequests()
            do { let clicked = try await clickElement("#user", in: web); XCTAssertTrue(clicked) }
            let linked = await waitUntil(timeout: 8) { self.fixtureServer.requestCount(matchingPath: "/pq/child") > before }
            XCTAssertTrue(linked, "A target=_blank link the user clicked opens")
        }
    }

    /// Story: an answer belongs to one profile; Allow then Reset restores blocking and the stored row goes; a page
    /// with no site (a data: page) can't be "allowed", so the banner doesn't offer a button that does nothing.
    func testAnswersAreForOneProfileResetWorksAndSitelessPagesOfferNoAllow() async throws {
        let storage = UUID()
        relaunchSession(storageID: storage, arguments: ["-AppleInterfaceStyle", "Light"])
        registerRoutes()
        await PopupSiteSettings.current.whenLoaded()
        let browser = try browser
        let window = try XCTUnwrap(browser.window)
        let tab = try await openTabAndWait(fixtureURL("/pq/auto"))
        let shown = await waitUntil(timeout: 5) { self.notice(in: window) != nil }
        XCTAssertTrue(shown)

        try await scenario("Allow in one profile, another profile still blocks") {
            try await press("aere.popupAllow", in: window)
            XCTAssertEqual(PopupSiteSettings.current.answer(profile: tab.profile, url: tab.state.url), .allow)
            let work = try workspace.createProfileWithSpace(name: "Work")
            browser.switchToSpace(work.space.id)
            let other = try await openTabAndWait(fixtureURL("/pq/auto"))
            XCTAssertNotEqual(other.profile.id, tab.profile.id)
            let blocked = await waitUntil(timeout: 5) { ((other as? WebKitTab)?.popupsBlockedWithoutGesture ?? 0) == 1 }
            XCTAssertTrue(blocked, "The other profile blocks the same site")
            XCTAssertEqual(PopupSiteSettings.current.answer(profile: other.profile, url: other.state.url), .blockAndNotify)
            XCTAssertEqual(childRequests(), 0)
            browser.closeTab(id: other.id)
            browser.switchToSpace(browser.workspace.spaces.first { $0.profileID == tab.profile.id }!.id)
        }
        try await scenario("Reset puts the default back and the stored row is gone") {
            browser.selectTab(id: tab.id)
            browser.showSiteSettings()
            XCTAssertTrue(driver.pressElement(identifier: "aere.sitePermissionRevoke.popups", in: try XCTUnwrap(browser.window)))
            browser.dismissOverlay()
            let stored = await (try XCTUnwrap(try workspace.store)).storedPopupAnswers()
            XCTAssertTrue(stored.isEmpty, "\(stored)")
            tab.reload()
            let blocked = await waitUntil(timeout: 5) { ((tab as? WebKitTab)?.popupsBlockedWithoutGesture ?? 0) >= 1 }
            XCTAssertTrue(blocked)
            XCTAssertEqual(childRequests(), 0)
        }
        try await scenario("A page without a site gets a banner with no Allow button") {
            let data = URL(string: "data:text/html,%3Ctitle%3EData%3C%2Ftitle%3E%3Cscript%3EsetTimeout(()%3D%3Ewindow.open(%27http%3A%2F%2F127.0.0.1%3A\(port)%2Fpq%2Fchild%27)%2C200)%3C%2Fscript%3E")!
            tab.load(data)
            let shown = await waitUntil(timeout: 6) { self.notice(in: window) != nil }
            XCTAssertTrue(shown, "Banner for a data: page")
            XCTAssertNil(driver.findView(identifier: "aere.popupAllow", in: window), "Allow would store nothing")
            XCTAssertNotNil(driver.findView(identifier: "aere.popupDismiss", in: window))
            try await press("aere.popupDismiss", in: window)
            let gone = await waitUntil(timeout: 3) { self.notice(in: window) == nil }
            XCTAssertTrue(gone)
        }
    }

    /// Story: in Split View the banner lives in the pane of the page that opened the window, not over the other
    /// pane, and its Allow button works with a real click there.
    func testBannerInASplitPaneStaysInThatPaneAndWorks() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        registerRoutes()
        let browser = try browser
        let a = try await openTabAndWait(fixtureURL("/pq/clicks"))
        let b = try await openTabAndWait(fixtureURL("/pq/later"))
        browser.selectTab(id: a.id)
        try chooseMenuItem("aere.menu.addToSplit", for: .item(b.id), in: browser)
        let webB = try webView(of: b), webA = try webView(of: a)
        _ = await waitUntil(timeout: 5) { webB.window != nil && webA.window != nil }
        window.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(800))
        window.layoutIfNeeded()
        for _ in 0..<4 {
            _ = try await clickElement("#later", in: webB)
            try await Task.sleep(for: .milliseconds(300))
            if let n = try await evaluateJavaScript("window.__c || 0", in: webB) as? Int, n > 0 { break }
        }
        let shown = await waitUntil(timeout: 8) { self.notice(in: window) != nil }
        let clicks = try await evaluateJavaScript("window.__c || 0", in: webB)
        XCTAssertTrue(shown, "clicks \(String(describing: clicks)) blocked \((b as? WebKitTab)?.popupsBlockedWithoutGesture ?? -1) child requests \(childRequests()) selected \(String(describing: browser.selectedTab?.state.url)) notice \(String(describing: (b as? WebKitTab)?.popupNotice?.count)) bannerSuper \(String(describing: (webB as? AereWebView)?.overlayBanner?.frame))")
        let banner = try XCTUnwrap(notice(in: window))
        XCTAssertTrue(banner.isDescendant(of: webB))
        XCTAssertFalse(banner.isDescendant(of: webA))
        let inWindow = banner.convert(banner.bounds, to: nil)
        let paneFrame = webB.convert(webB.bounds, to: nil)
        XCTAssertTrue(paneFrame.insetBy(dx: -1, dy: -1).contains(inWindow), "Banner \(inWindow) inside its pane \(paneFrame)")
        try await press("aere.popupAllow", in: window)
        XCTAssertEqual(PopupSiteSettings.current.answer(profile: b.profile, url: b.state.url), .allow)
        let gone = await waitUntil(timeout: 3) { self.notice(in: window) == nil }
        XCTAssertTrue(gone)
    }

    // MARK: Privacy Report

    /// Story: a page fires 500 blocked loads at once. They are counted per distinct request, written in one batch
    /// (not 500 writes), and the report shows one tracker with the total.
    func testFiveHundredBlockedLoadsAreOneBatchAndOneRow() async throws {
        relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        registerRoutes()
        let services = try XCTUnwrap(AereAppController.shared.contentServices)
        let ready = await waitUntil(timeout: 10) { services.isBlockingReady }
        XCTAssertTrue(ready)
        let recorder = PrivacyReportRecorder.shared
        PrivacyReportRecorder.flushDelay = 30
        let browser = try browser
        let profileID = browser.currentSpace.profileID
        let before = recorder.recordedCount, flushes = recorder.flushCount
        let tab = browser.openTab(url: URL(string: "http://burst.localhost:\(port)/pq/many")!)
        let counted = await waitUntil(timeout: 20) { tab.state.title == "Many Done" && recorder.recordedCount - before >= 500 }
        XCTAssertTrue(counted, "Recorded \(recorder.recordedCount - before) of 500")
        XCTAssertEqual(recorder.flushCount, flushes, "No write per request")
        recorder.flush()
        XCTAssertEqual(recorder.flushCount, flushes + 1)
        let rows = await (try XCTUnwrap(try workspace.store)).privacyReportRows(profileID: profileID, sinceDay: "0000-00-00")
        XCTAssertEqual(rows.count, 1)
        XCTAssertEqual(rows.first?.tracker, "manyco.localhost")
        XCTAssertEqual(rows.first?.count, recorder.recordedCount - before)
    }

    /// Story: a card full of huge numbers, 90-character tracker names and hundreds of sites stays inside its frame
    /// and its rows don't overlap, in Light and Dark.
    func testCardWithHugeNumbersAndLongNamesStaysInsideItsFrame() async throws {
        for style in ["Light", "Dark"] {
            let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", style])
            let browser = try browser
            let long = String(repeating: "verylongtrackername", count: 5) + ".example"
            var rows: [PrivacyReportRow] = []
            let days = PrivacyReportRecorder.days(endingAt: Date())
            for (index, day) in days.enumerated() {
                for site in 0..<40 {
                    rows.append(PrivacyReportRow(day: day, site: "site-with-a-rather-long-name-\(site).co.uk", tracker: long,
                                                 count: 70_000_000 * (index + 1)))
                }
            }
            for t in 0..<8 { rows.append(PrivacyReportRow(day: days[29], site: "a.com", tracker: "t\(t).net", count: 1_000_000_000)) }
            let summary = PrivacyReportSummary(rows: rows, days: days)
            let card = PrivacyReportCard()
            browser.presentCard(card, .centered)
            card.show(summary)
            window.layoutIfNeeded()
            try await Task.sleep(for: .milliseconds(300))
            window.layoutIfNeeded()
            saveSnapshot(window: window, "round2-privacy-report-huge-\(style.lowercased())")
            var problems: [String] = []
            var texts: [(String, NSRect)] = []
            func visit(_ view: NSView) {
                guard !view.isHidden else { return }
                if let label = view as? NSTextField, !label.stringValue.isEmpty {
                    let frame = label.convert(label.bounds, to: card)
                    if !card.bounds.insetBy(dx: -1, dy: -1).contains(frame) { problems.append("outside the card: \(label.stringValue.prefix(40)) \(frame)") }
                    if label.fittingSize.height > label.frame.height + 2 { problems.append("clipped height: \(label.stringValue.prefix(40))") }
                    if label.identifier?.rawValue == "aere.privacyReportTotal", label.lineBreakMode != .byWordWrapping {
                        problems.append("the headline would be cut: \(label.stringValue)")
                    }
                    if label.identifier?.rawValue.hasPrefix("aere.privacyReportTracker.") == true,
                       label.lineBreakMode != .byTruncatingMiddle {
                        problems.append("a long tracker name would hide its count: \(label.stringValue.prefix(30))")
                    }
                    texts.append((String(label.stringValue.prefix(30)), frame))
                }
                view.subviews.forEach(visit)
            }
            visit(card)
            for i in 0..<texts.count { for j in (i + 1)..<texts.count where texts[i].1.insetBy(dx: 0, dy: 2).intersects(texts[j].1.insetBy(dx: 0, dy: 2)) {
                problems.append("overlap: \(texts[i].0) / \(texts[j].0)")
            } }
            XCTAssertTrue(problems.isEmpty, "\(style): \(problems)")
            XCTAssertEqual(card.accessibilityValue() as? String, "ready")
            browser.dismissOverlay()
        }
    }
}
