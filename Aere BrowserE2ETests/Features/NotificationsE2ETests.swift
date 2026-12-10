@testable import Aere_Browser
import AppKit
import Foundation
import SQLite3
import WebKit
import XCTest

///
/// ---- (consolidated: the former adversarial / QA class) ----
@MainActor
final class NotificationsE2ETests: AereE2ETestCase {
    // MARK: Fixtures

    /// `/m12e/page` (either origin): `#ask` asks with requestPermission (promise and legacy callback, results in
    /// `answers` / `callbacks`); `notify(key, title, options)` makes a notification and logs its events as
    /// `<type>:<key>` (plus `onclick:<key>` from the handler attribute); `early` is `Notification.permission` read by
    /// an inline script in `<head>`. `?frame=same|cross` adds an iframe of this origin or the other one.
    /// `/m12e/inner`: reports its `Notification` to the parent (`window.inner`) and tries to ask and to show one.
    func registerPages() {
        let cross = fixtureURL("/m12e/inner", secondary: true).absoluteString
        let same = fixtureURL("/m12e/inner").absoluteString
        fixtureServer.registerRoute("/m12e/page") { request in
            let frame: String
            if request.query.contains("frame=cross") {
                frame = Self.iframe(cross)
            } else if request.query.contains("frame=same") {
                frame = Self.iframe(same)
            } else {
                frame = ""
            }
            return .html(Self.page(frame: frame))
        }
        fixtureServer.registerRoute("/m12e/plain") { _ in
            .html("<!doctype html><html><head><meta charset=\"utf-8\"><title>Plain</title></head><body>Plain</body></html>")
        }
        fixtureServer.registerRoute("/m12e/inner") { _ in
            .html("""
            <!doctype html><html><head><meta charset="utf-8"><title>Inner</title></head><body><script>
            const out = [];
            const post = (m) => { out.push(m); parent.postMessage(out.join(' | '), '*'); };
            post((typeof Notification) + ' ' + (typeof Notification === 'function' ? Notification.permission : '')
                 + ' sameAsTop:' + (() => { try { return Notification === top.Notification; } catch (e) { return 'no'; } })());
            Notification.requestPermission().then((p) => post('req:' + p), (e) => post('reqerr:' + e));
            try {
              const n = new Notification('From a frame');
              n.onerror = () => post('error'); n.onshow = () => post('show');
            } catch (e) { post('threw:' + e); }
            </script></body></html>
            """)
        }
    }

    nonisolated static func iframe(_ src: String) -> String {
        "<iframe id=\"frame\" src=\"\(src)\" style=\"position: absolute; left: 20px; top: 120px; width: 300px; height: 120px\"></iframe>"
    }

    nonisolated static func page(frame: String) -> String {
        """
        <!doctype html><html><head><meta charset="utf-8"><title>Notify</title>
        <script>
          window.early = typeof Notification === 'function' ? Notification.permission : 'none';
          window.log = []; window.answers = []; window.callbacks = []; window.made = {}; window.inner = '';
          window.notify = (key, title, options) => {
            const n = new Notification(title, options || {});
            window.made[key] = n;
            for (const type of ['show', 'click', 'close', 'error']) { n.addEventListener(type, () => window.log.push(type + ':' + key)); }
            n.onclick = () => { window.log.push('onclick:' + key); };
            return 0;
          };
          window.addEventListener('message', (event) => { window.inner = String(event.data); });
        </script></head>
        <body style="margin: 0; font: 16px sans-serif">
          <button id="ask" style="position: absolute; left: 20px; top: 20px; width: 220px; height: 44px">Turn on notifications</button>
          <div id="answer" style="position: absolute; left: 20px; top: 80px"></div>
          <span id="load-token" hidden></span>
          <script>document.getElementById('load-token').textContent = String(Math.random());</script>
          \(frame)
          <script>
            document.getElementById('ask').addEventListener('click', () => {
              Notification.requestPermission((p) => window.callbacks.push(p)).then((p) => {
                window.answers.push(p);
                document.getElementById('answer').textContent = p;
              });
            });
          </script>
        </body></html>
        """
    }

    // MARK: Helpers

    var manager: NotificationManager {
        get throws { try XCTUnwrap(AereAppController.shared.engine.notifications, "Expected the notification manager") }
    }

    var sink: RecordingNotificationSink {
        get throws { try XCTUnwrap(try manager.sink as? RecordingNotificationSink, "Tests record, never post") }
    }

    func origin(secondary: Bool = false) -> String {
        PasswordPolicy.origin(of: secondary ? fixtureServer.secondaryBaseURL : fixtureServer.primaryBaseURL)!
    }

    func host(secondary: Bool = false) -> String { PasswordPolicy.displayHost(ofOrigin: origin(secondary: secondary)) }

    func prompt(in window: NSWindow) -> TabNoticeView? {
        driver.findView(identifier: "aere.notificationPrompt", in: window) as? TabNoticeView
    }

    func button(_ identifier: String, in window: NSWindow) throws -> ScribbleNSButton {
        try XCTUnwrap(driver.findView(identifier: identifier, in: window) as? ScribbleNSButton, "No \(identifier)")
    }

    /// Clicks "Turn on notifications" for real (user activation) and waits for the prompt.
    @discardableResult
    func ask(_ tab: BrowserTabHandle, in window: NSWindow, expectPrompt: Bool = true,
                     file: StaticString = #filePath, line: UInt = #line) async throws -> TabNoticeView? {
        let web = try webView(of: tab)
        let clicked = try await clickElement("#ask", in: web)
        XCTAssertTrue(clicked, "Clicked #ask", file: file, line: line)
        guard expectPrompt else { return nil }
        let shown = await waitUntil(timeout: 5) { self.prompt(in: window) != nil }
        XCTAssertTrue(shown, "The notification prompt appeared", file: file, line: line)
        return prompt(in: window)
    }

    /// Presses a prompt button once the prompt has been up long enough to take answers.
    func answer(_ identifier: String, in window: NSWindow) async throws {
        try await Task.sleep(for: .milliseconds(Int(TabNoticeView.answerDelay * 1000) + 120))
        try button(identifier, in: window).performClick(nil)
    }

    func strings(_ script: String, in tab: BrowserTabHandle) async throws -> [String] {
        (try await js(script, in: tab) as? [Any])?.compactMap { $0 as? String } ?? []
    }

    func permission(in tab: BrowserTabHandle) async throws -> String? {
        try await jsString("Notification.permission", in: tab)
    }

    func waitForPermission(_ value: String, in tab: BrowserTabHandle, timeout: TimeInterval = 5) async -> Bool {
        await waitUntilAsync(timeout: timeout) { (try? await self.permission(in: tab)) == value }
    }

    func waitForLog(_ entry: String, in tab: BrowserTabHandle, timeout: TimeInterval = 5) async -> Bool {
        await waitUntilAsync(timeout: timeout) { (try? await self.strings("window.log", in: tab))?.contains(entry) == true }
    }

    func storedDecision(origin: String, profileID: UUID) async throws -> Bool? {
        let store = try XCTUnwrap(self.workspace.store)
        store.flush()
        return await store.storedSiteSettings().first { $0.profileID == profileID && $0.origin == origin }?
            .permissions[.notifications]
    }

    /// Handles a forged message the way the router would, returning the reply.
    func forge(_ body: Any?, from tab: WebKitTab, isMainFrame: Bool = true, frameOrigin: String?) async throws -> Any? {
        let manager = try manager
        var answer: Any?
        var answered = false
        manager.handle(body, from: tab, isMainFrame: isMainFrame, frameOrigin: frameOrigin) { value, _ in
            answer = value
            answered = true
        }
        _ = await waitUntil(timeout: 1) { answered }
        return answer
    }

    // MARK: Fixtures

    /// `/qa12e/page[?to=primary][&auto=1][&spy=1]`:
    /// - `#ask` asks on click, `#askdown` on mousedown, `#askalert` asks and then shows `alert()`;
    /// - `#go` links to the OTHER origin's `/qa12e/page?auto=1` (or this one's with `to=primary`), `#open`
    ///   `window.open`s the other origin's page; `#blank` is an inert area to click;
    /// - `fakeActivation()` makes `navigator.userActivation.isActive` read true (a page lying to the shim);
    ///   `auto=1` lies and asks as soon as the page runs; `askOnKey` asks (lying) on every keydown;
    /// - `spy=1` hooks `Promise.prototype.then` from `<head>` and keeps every value it sees in `window.spied`;
    /// - `notify(key, title, options)` logs `<type>:<key>`; `early` is `Notification.permission` from `<head>`.
    func registerQAPages() {
        let primaryNext = fixtureURL("/qa12e/page?auto=1").absoluteString
        let secondaryNext = fixtureURL("/qa12e/page?auto=1", secondary: true).absoluteString
        let primaryPopup = fixtureURL("/qa12e/page").absoluteString
        let secondaryPopup = fixtureURL("/qa12e/page", secondary: true).absoluteString
        fixtureServer.registerRoute("/qa12e/page") { request in
            let toPrimary = request.query.contains("to=primary")
            return .html(Self.page(next: toPrimary ? primaryNext : secondaryNext,
                                   popup: toPrimary ? primaryPopup : secondaryPopup))
        }
        fixtureServer.registerRoute("/qa12e/slow") { _ in
            LocalHTTPFixtureServer.HTTPResponse(body: Data("""
                <!doctype html><html><head><meta charset="utf-8"><title>Slow</title><script>
                window.early = typeof Notification === 'function' ? Notification.permission : 'none';
                </script></head><body>slow</body></html>
                """.utf8), delay: 2.5)
        }
        fixtureServer.registerRoute("/qa12e/sandboxed") { _ in
            .html("""
            <!doctype html><html><head><meta charset="utf-8"><title>Sandboxed</title><script>
            window.early = typeof Notification === 'function' ? Notification.permission : 'none';
            window.log = [];
            window.report = String(window.origin) + ' ' + String(location.origin) + ' native:'
              + /native code/.test(String(window.Notification));
            </script></head><body>sandboxed</body></html>
            """, headers: ["Content-Security-Policy": "sandbox allow-scripts"])
        }
        let inner = fixtureURL("/qa12e/inner").absoluteString
        fixtureServer.registerRoute("/qa12e/frames") { _ in
            .html("""
            <!doctype html><html><head><meta charset="utf-8"><title>Frames</title><script>
            window.reports = {};
            window.addEventListener('message', (event) => { window.reports[event.data.name] = event.data.text; });
            </script></head><body>
            <iframe id="srcdoc" srcdoc="<script>parent.postMessage({name: 'srcdoc', text: (typeof window.webkit) + ' ' + (typeof Notification === 'function' ? Notification.permission : 'none') + ' top:' + (Notification === parent.Notification)}, '*')</script>"></iframe>
            <iframe id="sandboxed" sandbox="allow-scripts" src="\(inner)"></iframe>
            <iframe id="blank"></iframe>
            </body></html>
            """)
        }
        fixtureServer.registerRoute("/qa12e/inner") { _ in
            .html("""
            <!doctype html><html><head><meta charset="utf-8"><title>Inner</title></head><body><script>
            const text = String(window.origin) + ' ' + (typeof window.webkit) + ' '
              + (typeof Notification === 'function' ? Notification.permission : 'none');
            Notification.requestPermission().then((p) => {
              let shown = 'none';
              try { const n = new Notification('From a sandbox'); n.onshow = () => { shown = 'show'; }; } catch (e) { shown = 'threw'; }
              setTimeout(() => parent.postMessage({ name: 'sandboxed', text: text + ' req:' + p + ' ' + shown }, '*'), 300);
            });
            </script></body></html>
            """)
        }
    }

    nonisolated static func page(next: String, popup: String) -> String {
        """
        <!doctype html><html><head><meta charset="utf-8"><title>QA Notify</title>
        <script>
          window.early = typeof Notification === 'function' ? Notification.permission : 'none';
          window.log = []; window.answers = []; window.made = {}; window.spied = []; window.askOnKey = false;
          window.fakeActivation = () => {
            Object.defineProperty(Navigator.prototype, 'userActivation', { configurable: true,
              get: () => ({ isActive: true, hasBeenActive: true }) });
            return 0;
          };
          window.ask = (label) => {
            Notification.requestPermission().then((p) => { window.answers.push((label || '') + p); });
            return 0;
          };
          window.notify = (key, title, options) => {
            const n = new Notification(title, options || {});
            window.made[key] = n;
            for (const type of ['show', 'click', 'close', 'error']) { n.addEventListener(type, () => window.log.push(type + ':' + key)); }
            return 0;
          };
          if (location.search.includes('spy=1')) {
            const then = Promise.prototype.then;
            Promise.prototype.then = function (onFulfilled, onRejected) {
              return then.call(this, (value) => {
                try { window.spied.push(JSON.stringify(value)); } catch (e) {}
                return typeof onFulfilled === 'function' ? onFulfilled(value) : value;
              }, onRejected);
            };
          }
          window.addEventListener('keydown', (event) => {
            window.log.push('key:' + event.key);
            if (window.askOnKey) { window.fakeActivation(); window.ask('key:'); }
          });
          window.addEventListener('pageshow', (event) => window.log.push('pageshow:' + event.persisted));
        </script></head>
        <body style="margin: 0; font: 16px sans-serif">
          <button id="ask" style="position: absolute; left: 20px; top: 20px; width: 180px; height: 40px">Ask</button>
          <button id="askdown" style="position: absolute; left: 220px; top: 20px; width: 180px; height: 40px">Ask on press</button>
          <button id="askalert" style="position: absolute; left: 420px; top: 20px; width: 180px; height: 40px">Ask, then alert</button>
          <a id="go" href="\(next)" style="position: absolute; left: 20px; top: 80px; width: 180px; height: 30px; display: block">Go</a>
          <button id="open" style="position: absolute; left: 220px; top: 80px; width: 180px; height: 30px">Open</button>
          <div id="blank" style="position: absolute; left: 20px; top: 140px; width: 300px; height: 80px">Nothing here</div>
          <span id="load-token" hidden></span>
          <script>
            document.getElementById('load-token').textContent = String(Math.random());
            document.getElementById('ask').addEventListener('click', () => window.ask('click:'));
            document.getElementById('askdown').addEventListener('mousedown', () => window.ask('down:'));
            document.getElementById('askalert').addEventListener('click', () => {
              window.ask('alert:');
              setTimeout(() => alert('Hello'), 150);
            });
            document.getElementById('open').addEventListener('click', () => { window.popup = window.open('\(popup)'); });
            if (location.search.includes('auto=1')) { window.fakeActivation(); window.ask('auto:'); }
          </script>
        </body></html>
        """
    }

    func aereWebView(of tab: BrowserTabHandle) throws -> AereWebView {
        try XCTUnwrap(try webView(of: tab) as? AereWebView)
    }

    func answers(in tab: BrowserTabHandle) async -> [String] {
        (try? await strings("window.answers", in: tab)) ?? []
    }

    func waitForAnswers(_ count: Int, in tab: BrowserTabHandle, timeout: TimeInterval = 5) async -> [String] {
        _ = await waitUntilAsync(timeout: timeout) { await self.answers(in: tab).count >= count }
        return await answers(in: tab)
    }

    /// A real press on a page element (mouse down / up `NSEvent`s to the web view).
    func press(_ selector: String, in tab: BrowserTabHandle, file: StaticString = #filePath,
                       line: UInt = #line) async throws {
        let clicked = try await clickElement(selector, in: try webView(of: tab))
        XCTAssertTrue(clicked, "Pressed \(selector)", file: file, line: line)
    }

    /// A real click on an AppKit button: mouse down / up `NSEvent`s through `window.sendEvent` (hit-tested like a
    /// person's click; Scribble buttons take the first click of an inactive window).
    func realClick(_ button: NSButton) {
        guard let window = button.window else { return }
        window.layoutIfNeeded()
        driver.clickInWindow(at: button.convert(NSPoint(x: button.bounds.midX, y: button.bounds.midY), to: nil), in: window)
    }

    func decision(_ origin: String, profileID: UUID) throws -> Bool? {
        try workspace.permissionDecision(.notifications, origin: origin, profileID: profileID)
    }

    // MARK: Tests

    /// Allow Shows Replaces Closes And Events Stay With Their Origin. Merged cases, run in order (each starts its own session):
    ///  - NotificationsSmokeE2ETests.testAllowShowsNotificationsReplacesByTagClosesAndClicksBackToTheTab (caseAllowShowsNotificationsReplacesByTagClosesAndClicksBackToTheTab)
    ///  - AdversarialNotificationsE2ETests.testEventsNeverReachAnotherOriginsDocumentAndTheBackForwardCachePageGetsItsClick (caseEventsNeverReachAnotherOriginsDocumentAndTheBackForwardCachePageGetsItsClick)
    /// Guards lessons: #158 #170 #560. (class-wide ones included)
    func testAllowShowsReplacesClosesAndEventsStayWithTheirOrigin() async throws {
        try await scenario("NotificationsSmokeE2ETests.testAllowShowsNotificationsReplacesByTagClosesAndClicksBackToTheTab") { try await caseAllowShowsNotificationsReplacesByTagClosesAndClicksBackToTheTab() }
        try await scenario("AdversarialNotificationsE2ETests.testEventsNeverReachAnotherOriginsDocumentAndTheBackForwardCachePageGetsItsClick") { try await caseEventsNeverReachAnotherOriginsDocumentAndTheBackForwardCachePageGetsItsClick() }
    }

    // MARK: 1. Allow, show, tags, close, click

    /// The whole happy path with real clicks: the prompt, Allow, the page's permission and callbacks, notifications
    /// with the right title, body, origin, profile and tab, a tag replacing the earlier one (which gets `close`),
    /// `close()`, and a click in Notification Center selecting the tab and firing `click` in the page. Closing the
    /// tab removes what is left; a click after that reopens the site.
    func caseAllowShowsNotificationsReplacesByTagClosesAndClicksBackToTheTab() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        registerPages()
        let manager = try manager
        let sink = try sink
        let workspace = try self.workspace
        let profileID = try browser.currentSpace.profileID
        let origin = origin()
        let tab = try await openTabAndWait(fixtureURL("/m12e/page"))
        let early = try await jsString("window.early", in: tab)
        XCTAssertEqual(early, "default", "Undecided: an inline <head> script reads \"default\"")
        let start = try await permission(in: tab)
        XCTAssertEqual(start, "default")
        // The surface pages see: Notification shaped like WebKit's, no window.webkit.
        let shape = try await strings("""
            [typeof Notification, String(Notification.length), Object.prototype.toString.call(Notification.prototype),
             typeof Notification.requestPermission, typeof window.webkit, String(Object.keys(window).includes('Notification'))]
            """, in: tab)
        XCTAssertEqual(shape, ["function", "1", "[object Notification]", "function", "undefined", "false"])
        let source = try await jsString("String(Notification) + String(Notification.requestPermission)", in: tab) ?? ""
        XCTAssertFalse(source.lowercased().contains("aere"), "The shim's code doesn't name Aere")

        let shownPrompt = try await ask(tab, in: window)
        let prompt = try XCTUnwrap(shownPrompt)
        XCTAssertEqual(prompt.content.title, "\(host()) wants to send notifications")
        XCTAssertTrue(prompt.content.guardsAnswers)
        let allow = try button("aere.notificationAllowButton", in: window)
        let deny = try button("aere.notificationDenyButton", in: window)
        XCTAssertEqual(allow.title, "Allow")
        XCTAssertEqual(deny.title, "Don't Allow")
        XCTAssertEqual(allow.keyEquivalent, "", "Return doesn't answer")
        XCTAssertEqual(deny.keyEquivalent, "", "Esc doesn't answer")
        XCTAssertNotNil(driver.findView(identifier: "aere.notificationPromptMessage", in: window))
        // A press right away (the page asked during a click) is ignored.
        allow.performClick(nil)
        XCTAssertEqual(prompt.ignoredEarlyPresses, 1)
        XCTAssertNotNil(self.prompt(in: window), "An immediate press doesn't answer")
        XCTAssertEqual(sink.authorizationRequests, 0, "macOS isn't asked before a site is allowed")

        try await answer("aere.notificationAllowButton", in: window)
        let granted = await waitUntilAsync { (try? await self.strings("window.answers", in: tab)) == ["granted"] }
        XCTAssertTrue(granted, "requestPermission resolved \"granted\"")
        let callbacks = try await strings("window.callbacks", in: tab)
        XCTAssertEqual(callbacks, ["granted"], "The legacy callback ran too")
        let now = try await permission(in: tab)
        XCTAssertEqual(now, "granted")
        XCTAssertNil(self.prompt(in: window), "The prompt goes once answered")
        XCTAssertEqual(sink.authorizationRequests, 1, "macOS is asked the first time a site is allowed")
        XCTAssertEqual(workspace.permissionDecision(.notifications, origin: origin, profileID: profileID), true)
        let stored = try await storedDecision(origin: origin, profileID: profileID)
        XCTAssertEqual(stored, true, "Remembered in site_settings")

        // A notification.
        _ = try await js("notify('a', 'Hello', { body: 'World', tag: 'news', silent: true, data: { x: 1 }, dir: 'ltr', lang: 'en' })", in: tab)
        let delivered = await waitUntil { sink.current.count == 1 }
        XCTAssertTrue(delivered, "Delivered to the sink")
        let first = try XCTUnwrap(sink.current.first)
        XCTAssertEqual(first.title, "Hello")
        XCTAssertEqual(first.body, "World")
        XCTAssertEqual(first.origin, origin)
        XCTAssertEqual(first.profileID, profileID)
        XCTAssertEqual(first.tabID, tab.id)
        XCTAssertEqual(first.tag, "news")
        XCTAssertTrue(first.silent)
        XCTAssertTrue(first.identifier.contains(profileID.uuidString) && first.identifier.contains(tab.id.uuidString))
        XCTAssertEqual(first.userInfo["origin"], origin)
        XCTAssertEqual(first.userInfo["tag"], "news")
        let showed = await waitForLog("show:a", in: tab)
        XCTAssertTrue(showed, "The page got show")
        let attributes = try await strings("""
            [made.a.title, made.a.body, made.a.tag, String(made.a.silent), String(made.a.data.x), made.a.dir, made.a.lang,
             String(made.a.requireInteraction)]
            """, in: tab)
        XCTAssertEqual(attributes, ["Hello", "World", "news", "true", "1", "ltr", "en", "false"])

        // The same tag replaces it; the old one gets close.
        _ = try await js("notify('b', 'Hello again', { tag: 'news' })", in: tab)
        let replaced = await waitUntil { sink.current.count == 1 && sink.current.first?.title == "Hello again" }
        XCTAssertTrue(replaced, "The tag replaced the first notification: \(sink.current.map(\.title))")
        XCTAssertTrue(sink.removals.contains { $0.id == first.id })
        let closedA = await waitForLog("close:a", in: tab)
        XCTAssertTrue(closedA, "The replaced notification got close")
        let second = try XCTUnwrap(sink.current.first)
        XCTAssertFalse(second.silent, "Not silent unless asked")

        // close() takes it away.
        _ = try await js("notify('c', 'Third')", in: tab)
        _ = await waitUntil { sink.current.count == 2 }
        let third = try XCTUnwrap(sink.current.last)
        XCTAssertNil(third.tag)
        _ = try await js("made.c.close(); 0", in: tab)
        let gone = await waitUntil { sink.current.count == 1 && sink.removals.contains { $0.id == third.id } }
        XCTAssertTrue(gone, "close() removed it")
        let closedC = await waitForLog("close:c", in: tab)
        XCTAssertTrue(closedC)

        // A click brings the tab back and fires click in the page.
        let other = try await openTabAndWait(fixtureURL("/m12e/plain"))
        XCTAssertEqual(try browser.selectedItemID, other.id)
        XCTAssertTrue(sink.click(second.id), "Clicked in 'Notification Center'")
        let selected = await waitUntil { (try? self.browser.selectedItemID) == tab.id }
        XCTAssertTrue(selected, "The click selected the notification's tab")
        let clicked = await waitForLog("click:b", in: tab)
        XCTAssertTrue(clicked, "The page got click")
        let handler = await waitForLog("onclick:b", in: tab)
        XCTAssertTrue(handler, "onclick ran")
        XCTAssertNil(manager.delivered[second.id], "A clicked notification is gone")
        XCTAssertTrue(manager.events.contains { $0.hasPrefix("clicked \(origin) tab") })
        XCTAssertFalse(manager.events.contains { $0.contains("Hello") || $0.contains("World") }, "No titles or bodies in the log")

        // Closing the tab removes its notifications; a click on one from before reopens the site in a new tab.
        _ = try await js("notify('d', 'Fourth')", in: tab)
        _ = await waitUntil { sink.current.count == 1 }
        let fourth = try XCTUnwrap(sink.current.first)
        try browser.closeTab(id: tab.id)
        let removedWithTab = await waitUntil { sink.current.isEmpty }
        XCTAssertTrue(removedWithTab, "Closing the tab removed its notifications")
        XCTAssertTrue(sink.removals.contains { $0.id == fourth.id })
        let tabsBefore = workspace.items.count
        sink.click(userInfo: fourth.userInfo)
        let reopened = await waitUntil { (try? self.browser.selectedTab?.state.url?.absoluteString) == origin + "/" }
        XCTAssertTrue(reopened, "A click whose tab is gone opens the site: \(String(describing: try? browser.selectedTab?.state.url))")
        XCTAssertEqual(workspace.items.count, tabsBefore + 1)
        XCTAssertTrue(manager.events.contains("clicked \(origin) reopened"))
        sink.click(userInfo: ["id": UUID().uuidString, "profile": profileID.uuidString, "tab": UUID().uuidString,
                              "origin": "http://example.com"])
        XCTAssertEqual(manager.events.last, "refused click", "A click naming an insecure origin opens nothing")
    }

    // MARK: 6. Events stay with their document

    /// A click or close for a page's notification reaches only a document of that page's origin. While the tab shows
    /// another origin, that document (which hooks `Promise.prototype.then` to read the shim's replies) never sees the
    /// id; when the first page comes back from the back-forward cache it keeps listening and gets its click. A click
    /// on a hibernated tab's notification selects the tab and wakes it.
    func caseEventsNeverReachAnotherOriginsDocumentAndTheBackForwardCachePageGetsItsClick() async throws {
        relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        registerQAPages()
        let manager = try manager
        let sink = try sink
        let workspace = try self.workspace
        let browser = try browser
        let profileID = browser.currentSpace.profileID
        workspace.setPermissionDecision(true, for: .notifications, origin: origin(), profileID: profileID)
        let tab = try await openTabAndWait(fixtureURL("/qa12e/page"))
        _ = try await js("notify('a', 'First page')", in: tab)
        _ = await waitUntil { sink.current.count == 1 }
        let notification = try XCTUnwrap(sink.current.first)

        tab.load(fixtureURL("/qa12e/page?spy=1&to=primary", secondary: true))
        _ = await waitForLoad(of: tab, title: "QA Notify")
        XCTAssertEqual(tab.state.url?.host(), fixtureServer.secondaryBaseURL.host())
        // Cycle the spying page's listener once so its next listen goes through the hooked `then`.
        AereSettings.shared.setAllowsNotificationRequests(false)
        _ = await waitForPermission("denied", in: tab)
        AereSettings.shared.setAllowsNotificationRequests(true)
        let spying = await waitUntilAsync {
            ((try? await self.strings("window.spied", in: tab)) ?? []).contains { $0.contains("\"p\":\"default\"") }
        }
        XCTAssertTrue(spying, "The spy reads the shim's replies")

        XCTAssertTrue(sink.click(notification.id))
        try await Task.sleep(for: .milliseconds(400))
        let spied = try await strings("window.spied", in: tab)
        XCTAssertFalse(spied.contains { $0.contains(notification.id.uuidString) },
                       "Another origin's document never sees the id: \(spied.suffix(3))")

        tab.goBack()
        let restored = await waitForLog("pageshow:true", in: tab, timeout: 10)
        XCTAssertTrue(restored, "The first page came back from the back-forward cache")
        let clicked = await waitForLog("click:a", in: tab)
        let restoredLog = (try? await strings("window.log", in: tab)) ?? []
        XCTAssertTrue(clicked, "It kept listening and got its click: \(restoredLog)")

        // A hibernated tab: the click selects it (which loads it); nothing is left behind.
        _ = try await js("notify('h', 'Before hibernating')", in: tab)
        _ = await waitUntil { sink.current.count == 1 }
        let sleeping = try XCTUnwrap(sink.current.first)
        _ = try await openTabAndWait(fixtureURL("/qa12e/page", secondary: true))
        tab.hibernate()
        XCTAssertFalse(tab.isLoaded)
        XCTAssertTrue(sink.click(sleeping.id))
        let selected = await waitUntil { browser.selectedItemID == tab.id }
        XCTAssertTrue(selected, "The click selected the hibernated tab")
        let woke = await waitForLoad(of: tab, title: "QA Notify")
        XCTAssertTrue(woke && tab.isLoaded)
        XCTAssertNil(manager.delivered[sleeping.id])
    }

    /// Dont Allow Is Remembered And The Prompt Ignores Early Presses. Merged cases, run in order (each starts its own session):
    ///  - NotificationsSmokeE2ETests.testDontAllowIsRememberedAndAnUnansweredPromptIsNot (caseDontAllowIsRememberedAndAnUnansweredPromptIsNot)
    ///  - AdversarialNotificationsE2ETests.testPromptIgnoresEarlyClicksAndKeysNeverTakesFocusAndNeverReturnsAfterDontAllow (casePromptIgnoresEarlyClicksAndKeysNeverTakesFocusAndNeverReturnsAfterDontAllow)
    /// Guards lessons: #166.
    func testDontAllowIsRememberedAndThePromptIgnoresEarlyPresses() async throws {
        try await scenario("NotificationsSmokeE2ETests.testDontAllowIsRememberedAndAnUnansweredPromptIsNot (#166)") { try await caseDontAllowIsRememberedAndAnUnansweredPromptIsNot() }
        try await scenario("AdversarialNotificationsE2ETests.testPromptIgnoresEarlyClicksAndKeysNeverTakesFocusAndNeverReturnsAfterDontAllow") { try await casePromptIgnoresEarlyClicksAndKeysNeverTakesFocusAndNeverReturnsAfterDontAllow() }
    }

    // MARK: 2. Don't Allow, unanswered prompts

    /// Don't Allow is remembered: "denied", no prompt ever again, a new Notification fires error and nothing is shown.
    /// A prompt that goes without an answer (navigation, tab closed) remembers nothing.
    func caseDontAllowIsRememberedAndAnUnansweredPromptIsNot() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        registerPages()
        let manager = try manager
        let sink = try sink
        let workspace = try self.workspace
        let profileID = try browser.currentSpace.profileID
        let tab = try await openTabAndWait(fixtureURL("/m12e/page"))
        try await ask(tab, in: window)
        try await answer("aere.notificationDenyButton", in: window)
        let denied = await waitUntilAsync { (try? await self.strings("window.answers", in: tab)) == ["denied"] }
        XCTAssertTrue(denied)
        let after = try await permission(in: tab)
        XCTAssertEqual(after, "denied")
        XCTAssertEqual(workspace.permissionDecision(.notifications, origin: origin(), profileID: profileID), false)
        XCTAssertEqual(sink.authorizationRequests, 0, "Don't Allow never asks macOS")

        // Asking again: no prompt, "denied" at once.
        try await ask(tab, in: window, expectPrompt: false)
        let again = await waitUntilAsync { (try? await self.strings("window.answers", in: tab)) == ["denied", "denied"] }
        XCTAssertTrue(again, "A second request is answered without asking")
        XCTAssertNil(prompt(in: window), "No prompt after Don't Allow")
        _ = try await js("notify('x', 'Nope')", in: tab)
        let error = await waitForLog("error:x", in: tab)
        XCTAssertTrue(error, "A notification of a denied site fires error")
        XCTAssertTrue(sink.deliveries.isEmpty, "Nothing shown")
        // A reload keeps it (and the shim starts out "denied").
        try await reloadPageAndWait(tab)
        let early = try await jsString("window.early", in: tab)
        XCTAssertEqual(early, "denied", "The next page starts with the remembered answer")

        // Unanswered: the tab closes with the prompt up.
        let second = try await openTabAndWait(fixtureURL("/m12e/page", secondary: true))
        try await ask(second, in: window)
        try browser.closeTab(id: second.id)
        let note = await waitUntil { manager.events.contains("unanswered \(self.origin(secondary: true))") }
        XCTAssertTrue(note, "The prompt went without an answer: \(manager.events.suffix(4))")
        XCTAssertNil(workspace.permissionDecision(.notifications, origin: origin(secondary: true), profileID: profileID))
        let stored = try await storedDecision(origin: origin(secondary: true), profileID: profileID)
        XCTAssertNil(stored, "Nothing remembered")

        // Unanswered: the page navigates away with the prompt up; the next page can ask again.
        let third = try await openTabAndWait(fixtureURL("/m12e/page", secondary: true))
        try await ask(third, in: window)
        third.load(fixtureURL("/m12e/plain", secondary: true))
        _ = await waitForLoad(of: third, title: "Plain")
        // The notice view goes on the page card's next observation turn, not in the load's own turn (#166).
        let promptGone = await waitUntil { self.prompt(in: window) == nil }
        XCTAssertTrue(promptGone, "A navigation takes the prompt away")
        XCTAssertNil(workspace.permissionDecision(.notifications, origin: origin(secondary: true), profileID: profileID))
        third.load(fixtureURL("/m12e/page", secondary: true))
        _ = await waitForLoad(of: third, title: "Notify")
        try await ask(third, in: window)
        XCTAssertNotNil(prompt(in: window), "Still undecided: it asks again")
    }

    // MARK: 2. The prompt's guards

    /// The page asks on mousedown, so the prompt appears under a pointer that is already pressing: a real click on
    /// Allow in its first moment, Return, Enter, Space and Esc answer nothing, and the prompt never takes focus from
    /// the page. A real click after the delay answers. After Don't Allow, a flood of requests (with a real press)
    /// never shows another prompt.
    func casePromptIgnoresEarlyClicksAndKeysNeverTakesFocusAndNeverReturnsAfterDontAllow() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        registerQAPages()
        let manager = try manager
        let profileID = try browser.currentSpace.profileID
        let tab = try await openTabAndWait(fixtureURL("/qa12e/page"))
        let web = try aereWebView(of: tab)
        window.makeFirstResponder(web)
        try await press("#askdown", in: tab)
        let shown = await waitUntil { self.prompt(in: window) != nil }
        XCTAssertTrue(shown, "Asked on mousedown")
        let prompt = try XCTUnwrap(prompt(in: window))
        let allow = try button("aere.notificationAllowButton", in: window)
        realClick(allow)
        XCTAssertEqual(prompt.ignoredEarlyPresses, 1, "A real click in the first moment is ignored")
        XCTAssertNotNil(self.prompt(in: window))
        XCTAssertNil(try decision(origin(), profileID: profileID))

        for (characters, code) in [("\r", UInt16(36)), ("\u{3}", UInt16(76)), (" ", UInt16(49)), ("\u{1b}", UInt16(53))] {
            driver.pressKey(characters, keyCode: code, in: window)
        }
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertNotNil(self.prompt(in: window), "No key answers the prompt")
        XCTAssertNil(try decision(origin(), profileID: profileID))
        XCTAssertTrue(window.firstResponder === web, "The prompt never took focus: \(String(describing: window.firstResponder))")
        XCTAssertFalse(window.firstResponder is NSButton)

        try await Task.sleep(for: .milliseconds(Int(TabNoticeView.answerDelay * 1000) + 100))
        realClick(try button("aere.notificationDenyButton", in: window))
        let denied = await waitUntil { (try? self.decision(self.origin(), profileID: profileID)) == false }
        XCTAssertTrue(denied, "A real click after the delay answers")
        let answer = await waitForAnswers(1, in: tab)
        XCTAssertEqual(answer, ["down:denied"])

        // After Don't Allow: a flood, with a real press, never prompts.
        let prompts = manager.events.filter { $0.hasPrefix("prompt ") }.count
        _ = try await js("""
            document.getElementById('ask').addEventListener('click', () => { for (let i = 0; i < 30; i++) { ask('again:'); } }); 0
            """, in: tab)
        try await press("#ask", in: tab)
        let flood = await waitForAnswers(32, in: tab)
        XCTAssertEqual(flood.count, 32)
        XCTAssertTrue(flood.dropFirst().allSatisfy { $0.hasSuffix(":denied") }, "Every later request reads denied: \(flood)")
        XCTAssertNil(self.prompt(in: window))
        XCTAssertEqual(manager.events.filter { $0.hasPrefix("prompt ") }.count, prompts, "No prompt after Don't Allow")
    }

    /// Gestures And Floods Make One Prompt Per Tab. Merged cases, run in order (each starts its own session):
    ///  - NotificationsSmokeE2ETests.testRequestsNeedAGestureAndShareOnePromptPerTab (caseRequestsNeedAGestureAndShareOnePromptPerTab)
    ///  - AdversarialNotificationsE2ETests.testGestureMustBeARealPressOnTheAskingDocument (caseGestureMustBeARealPressOnTheAskingDocument)
    ///  - AdversarialNotificationsE2ETests.testRequestFloodsMakeOnePromptPerTabAndABackgroundPromptWaitsForItsTab (caseRequestFloodsMakeOnePromptPerTabAndABackgroundPromptWaitsForItsTab)
    /// Guards lessons: #160.
    func testGesturesAndFloodsMakeOnePromptPerTab() async throws {
        try await scenario("NotificationsSmokeE2ETests.testRequestsNeedAGestureAndShareOnePromptPerTab") { try await caseRequestsNeedAGestureAndShareOnePromptPerTab() }
        try await scenario("AdversarialNotificationsE2ETests.testGestureMustBeARealPressOnTheAskingDocument") { try await caseGestureMustBeARealPressOnTheAskingDocument() }
        try await scenario("AdversarialNotificationsE2ETests.testRequestFloodsMakeOnePromptPerTabAndABackgroundPromptWaitsForItsTab") { try await caseRequestFloodsMakeOnePromptPerTabAndABackgroundPromptWaitsForItsTab() }
    }

    // MARK: 3. Gestures, one prompt per tab

    /// A request without a real click or key press asks nothing ("default"), in the page and when forged straight to
    /// the manager. Two requests from one tab share one prompt and both get the answer.
    func caseRequestsNeedAGestureAndShareOnePromptPerTab() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        registerPages()
        let manager = try manager
        let tab = try await openTabAndWait(fixtureURL("/m12e/page"))
        let webTab = try XCTUnwrap(tab as? WebKitTab)
        XCTAssertFalse(webTab.hasRecentUserActivation(within: 5), "Nothing clicked yet")
        _ = try await js("Notification.requestPermission().then((p) => window.answers.push(p)); 0", in: tab)
        let quiet = await waitUntilAsync { (try? await self.strings("window.answers", in: tab)) == ["default"] }
        XCTAssertTrue(quiet, "No gesture: \"default\"")
        // Forged past the shim's own check: the manager wants a real NSEvent on the web view.
        let forged = try await forge(["t": "request"], from: webTab, frameOrigin: origin())
        XCTAssertEqual(forged as? String, "default")
        XCTAssertTrue(manager.events.contains("refused no-gesture \(origin())"))
        XCTAssertNil(prompt(in: window), "No prompt without a gesture")

        // Two requests in one click: one prompt, both answered.
        _ = try await js("""
            document.getElementById('ask').addEventListener('click', () => {
              Notification.requestPermission().then((p) => window.answers.push('second:' + p));
            }); 0
            """, in: tab)
        try await ask(tab, in: window)
        XCTAssertEqual(driver.findViews(identifier: "aere.notificationPrompt", in: window).count, 1, "One prompt")
        XCTAssertEqual(manager.events.filter { $0 == "prompt \(origin())" }.count, 1)
        try await answer("aere.notificationAllowButton", in: window)
        let both = await waitUntilAsync {
            Set((try? await self.strings("window.answers", in: tab)) ?? []) == ["default", "granted", "second:granted"]
        }
        XCTAssertTrue(both, "Both requests got the answer")
    }

    // MARK: 1. The gesture

    /// A request is only prompted after a real press on the asking document. Synthetic clicks, a page faking
    /// `navigator.userActivation` with no input, input in another tab, in the sidebar or in the Command Bar, a press
    /// more than 5 s ago, a click on a link that led to ANOTHER document (the new page lies to the shim and asks at
    /// once), and Esc all ask nothing. A real key press and a real click (which hit-tests to the web view itself, so
    /// the app sees the same NSEvent path) do ask.
    func caseGestureMustBeARealPressOnTheAskingDocument() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        registerQAPages()
        let manager = try manager
        let browser = try browser
        let profileID = browser.currentSpace.profileID
        let tab = try await openTabAndWait(fixtureURL("/qa12e/page"))
        let web = try aereWebView(of: tab)
        let center = try await visibleCenter(of: "#ask", in: web)
        let point = web.convert(try XCTUnwrap(center), to: nil)
        XCTAssertTrue(window.contentView?.hitTest(point) === web,
                      "A real click on the page reaches AereWebView.mouseDown: \(String(describing: window.contentView?.hitTest(point)))")

        // Synthetic clicks and a faked activation, with no input at all.
        _ = try await js("document.getElementById('ask').click(); 0", in: tab)
        _ = try await js("document.getElementById('ask').dispatchEvent(new MouseEvent('click', { bubbles: true })); 0", in: tab)
        _ = try await js("fakeActivation(); ask('fake:'); 0", in: tab)
        let quiet = await waitForAnswers(3, in: tab)
        XCTAssertEqual(quiet.sorted(), ["click:default", "click:default", "fake:default"], "Nothing real: nothing asked")
        XCTAssertNil(prompt(in: window))
        XCTAssertTrue(manager.events.contains("refused no-gesture \(origin())"), "The lie reached native code and was refused")

        // Input in another tab: a background tab that lies is still refused.
        let background = browser.openTab(url: fixtureURL("/qa12e/page"), inBackground: true)
        _ = await waitForLoad(of: background, title: "QA Notify")
        try await press("#blank", in: tab)
        _ = try await js("fakeActivation(); ask('other-tab:'); 0", in: background)
        let otherTab = await waitForAnswers(1, in: background)
        XCTAssertEqual(otherTab, ["other-tab:default"], "A press in another tab is not this tab's")
        XCTAssertNil((background as? WebKitTab)?.state.pendingPrompt)

        // Input in the sidebar and the Command Bar.
        let fresh = try await openTabAndWait(fixtureURL("/qa12e/page"))
        let row = try XCTUnwrap(driver.findView(identifier: "aere.tabRow.\(fresh.id)", in: window), "The tab's sidebar row")
        driver.clickInWindow(at: windowCenter(of: row), in: window)
        browser.showCommandBar(.newTab)
        let panel = try XCTUnwrap(commandBarPanel(), "The Command Bar")
        driver.typeKeys("hello", in: panel)
        driver.pressKey("\u{1b}", keyCode: 53, in: panel)
        _ = await waitUntil { self.commandBarPanel() == nil }
        _ = try await js("fakeActivation(); ask('chrome:'); 0", in: fresh)
        let chrome = await waitForAnswers(1, in: fresh)
        XCTAssertEqual(chrome, ["chrome:default"], "Clicks and keys in Aere's own chrome aren't page gestures")

        // A press more than 5 s ago.
        try await press("#blank", in: fresh)
        try await Task.sleep(for: .milliseconds(Int(NotificationPolicy.activationWindow * 1000) + 300))
        _ = try await js("fakeActivation(); ask('late:'); 0", in: fresh)
        let late = await waitForAnswers(2, in: fresh)
        XCTAssertEqual(late.last, "late:default", "The gesture expired")
        XCTAssertNil(prompt(in: window))

        // A click on a link: the next document (another origin) lies and asks while it loads, within the 5 s.
        let linkTab = try await openTabAndWait(fixtureURL("/qa12e/page"))
        try await press("#go", in: linkTab)
        let arrived = await waitUntil(timeout: 10) {
            linkTab.state.url?.host() == self.fixtureServer.secondaryBaseURL.host() && !linkTab.state.isLoading
        }
        XCTAssertTrue(arrived, "The link opened the other origin")
        let auto = await waitForAnswers(1, in: linkTab)
        XCTAssertEqual(auto, ["auto:default"], "A click on the previous page is not a gesture on this one")
        XCTAssertNil(prompt(in: window), "No prompt for a page the user never touched")
        XCTAssertNil(try decision(origin(secondary: true), profileID: profileID))

        // Esc is not a gesture (as in WebKit); a letter is.
        let keyTab = try await openTabAndWait(fixtureURL("/qa12e/page"))
        let keyWeb = try aereWebView(of: keyTab)
        _ = try await js("window.askOnKey = true; 0", in: keyTab)
        window.makeFirstResponder(keyWeb)
        driver.pressKey("\u{1b}", keyCode: 53, in: window)
        let escaped = await waitForLog("key:Escape", in: keyTab)
        XCTAssertTrue(escaped, "The page saw Esc")
        let afterEsc = await waitForAnswers(1, in: keyTab)
        XCTAssertEqual(afterEsc, ["key:default"], "Esc doesn't let a page ask")
        XCTAssertNil(prompt(in: window))
        driver.pressKey("a", keyCode: 0, in: window)
        let asked = await waitUntil { self.prompt(in: window) != nil }
        XCTAssertTrue(asked, "A real key press on the page lets it ask")
    }

    // MARK: 3. Floods and background tabs

    /// One press, twenty requests: one prompt, eight wait for it, the rest read "default". Two tabs each have their own
    /// prompt; a background tab's prompt isn't shown in the selected tab, and when its tab is selected it starts
    /// ignoring presses again.
    func caseRequestFloodsMakeOnePromptPerTabAndABackgroundPromptWaitsForItsTab() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        registerQAPages()
        let manager = try manager
        let browser = try browser
        let profileID = browser.currentSpace.profileID
        let tab = try await openTabAndWait(fixtureURL("/qa12e/page"))
        _ = try await js("""
            document.getElementById('ask').addEventListener('click', () => { for (let i = 0; i < 19; i++) { ask('flood:'); } }); 0
            """, in: tab)
        try await press("#ask", in: tab)
        let shown = await waitUntil { self.prompt(in: window) != nil }
        XCTAssertTrue(shown)
        let early = await waitForAnswers(12, in: tab)
        XCTAssertEqual(early.count, 12, "Past eight waiting, requests are answered at once: \(early)")
        XCTAssertTrue(early.allSatisfy { $0.hasSuffix("default") })
        XCTAssertEqual(driver.findViews(identifier: "aere.notificationPrompt", in: window).count, 1)
        XCTAssertEqual(manager.events.filter { $0 == "prompt \(origin())" }.count, 1, "One prompt for the flood")

        // A second tab (another origin) asks while the first prompt is up, then the user goes back to the first.
        let second = try await openTabAndWait(fixtureURL("/qa12e/page", secondary: true))
        try await press("#ask", in: second)
        let secondShown = await waitUntil { (second as? WebKitTab)?.state.pendingPrompt != nil && self.prompt(in: window) != nil }
        XCTAssertTrue(secondShown, "The second tab has its own prompt")
        XCTAssertTrue(prompt(in: window)?.content.title.contains(PasswordPolicy.displayHost(ofOrigin: origin(secondary: true))) == true)
        browser.selectTab(id: tab.id)
        let back = await waitUntil {
            self.prompt(in: window)?.content.title.contains(PasswordPolicy.displayHost(ofOrigin: self.origin())) == true
        }
        XCTAssertTrue(back, "The first tab's prompt is shown with its tab")
        XCTAssertEqual(driver.findViews(identifier: "aere.notificationPrompt", in: window).count, 1, "Only the selected tab's")
        let again = try XCTUnwrap(prompt(in: window))
        realClick(try button("aere.notificationAllowButton", in: window))
        XCTAssertEqual(again.ignoredEarlyPresses, 1, "Shown again: the delay starts again")
        try await Task.sleep(for: .milliseconds(Int(TabNoticeView.answerDelay * 1000) + 100))
        realClick(try button("aere.notificationAllowButton", in: window))
        let all = await waitForAnswers(20, in: tab)
        XCTAssertEqual(all.filter { $0.hasSuffix("granted") }.count, 8, "The prompt and seven waiting got the answer: \(all)")
        XCTAssertEqual(all.filter { $0.hasSuffix("default") }.count, 12)
        XCTAssertEqual(try decision(origin(), profileID: profileID), true)
        XCTAssertNil(try decision(origin(secondary: true), profileID: profileID), "The other tab's question is still open")
        XCTAssertNotNil((second as? WebKitTab)?.state.pendingPrompt)
    }

    /// Forged Oversized Malformed And Past The Limit Payloads Are Ignored. Merged cases, run in order (each starts its own session):
    ///  - NotificationsSmokeE2ETests.testForgedOversizedAndMalformedMessagesAreIgnored (caseForgedOversizedAndMalformedMessagesAreIgnored)
    ///  - AdversarialNotificationsE2ETests.testPayloadsAtAndPastEveryLimitAndIdsOfOtherTabs (casePayloadsAtAndPastEveryLimitAndIdsOfOtherTabs)
    func testForgedOversizedMalformedAndPastTheLimitPayloadsAreIgnored() async throws {
        try await scenario("NotificationsSmokeE2ETests.testForgedOversizedAndMalformedMessagesAreIgnored") { try await caseForgedOversizedAndMalformedMessagesAreIgnored() }
        try await scenario("AdversarialNotificationsE2ETests.testPayloadsAtAndPastEveryLimitAndIdsOfOtherTabs") { try await casePayloadsAtAndPastEveryLimitAndIdsOfOtherTabs() }
    }

    // MARK: 4. Untrusted messages

    /// Forged, oversized and malformed messages are ignored (and nothing crashes): non-main frames, insecure origins,
    /// wrong types, too-long fields, unknown keys or kinds, bogus ids. The shim cuts long titles and bodies; at most
    /// 20 notifications per origin per minute; a message flood is dropped.
    func caseForgedOversizedAndMalformedMessagesAreIgnored() async throws {
        relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        registerPages()
        let manager = try manager
        let sink = try sink
        let workspace = try self.workspace
        let profileID = try browser.currentSpace.profileID
        let origin = origin()
        let tab = try await openTabAndWait(fixtureURL("/m12e/page"))
        let webTab = try XCTUnwrap(tab as? WebKitTab)
        workspace.setPermissionDecision(true, for: .notifications, origin: origin, profileID: profileID)
        let live = await waitForPermission("granted", in: tab)
        XCTAssertTrue(live, "An answer given elsewhere reaches the open page")

        let otherOrigin = self.origin(secondary: true)
        let long = String(repeating: "t", count: 257)
        var tooMany: [String: Any] = ["t": "show", "title": "x"]
        for index in 0..<16 { tooMany["k\(index)"] = index }
        let forged: [(String, Any?, Bool, String?)] = [
            ("nil body", nil, true, origin),
            ("number", 42, true, origin),
            ("no kind", ["title": "x"], true, origin),
            ("unknown kind", ["t": "grant"], true, origin),
            ("show without title", ["t": "show"], true, origin),
            ("title not a string", ["t": "show", "title": 7], true, origin),
            ("title too long", ["t": "show", "title": long], true, origin),
            ("body too long", ["t": "show", "title": "x", "body": String(repeating: "b", count: 2049)], true, origin),
            ("tag too long", ["t": "show", "title": "x", "tag": String(repeating: "g", count: 129)], true, origin),
            ("silent not a boolean", ["t": "show", "title": "x", "silent": "yes"], true, origin),
            ("silent a number", ["t": "show", "title": "x", "silent": NSNumber(value: 1)], true, origin),
            ("bad dir", ["t": "show", "title": "x", "dir": "up"], true, origin),
            ("unknown key", ["t": "show", "title": "x", "origin": "https://bank.example"], true, origin),
            ("too many keys", tooMany, true, origin),
            ("close bogus id", ["t": "close", "id": "not-a-uuid"], true, origin),
            ("close unknown id", ["t": "close", "id": UUID().uuidString], true, origin),
            ("sync bad permission", ["t": "sync", "d": "abc", "p": "maybe"], true, origin),
            ("sync long token", ["t": "sync", "d": String(repeating: "a", count: 65), "p": "default"], true, origin),
            ("from a frame", ["t": "show", "title": "framed"], false, origin),
            ("insecure origin", ["t": "show", "title": "insecure"], true, "http://example.com"),
            ("no origin", ["t": "show", "title": "opaque"], true, nil),
            ("request from a frame", ["t": "request"], false, otherOrigin),
        ]
        for (name, body, mainFrame, frameOrigin) in forged {
            let reply = try await forge(body, from: webTab, isMainFrame: mainFrame, frameOrigin: frameOrigin)
            if let dictionary = reply as? [String: Any] {
                XCTAssertNil(dictionary["id"], "\(name): not shown")
            } else if let text = reply as? String {
                XCTAssertEqual(text, "denied", "\(name)")
            } else if let flag = reply as? Bool {
                XCTAssertFalse(flag, "\(name)")
            }
        }
        XCTAssertTrue(sink.deliveries.isEmpty, "Nothing forged was shown: \(sink.deliveries.map(\.title))")
        XCTAssertTrue(manager.events.contains("refused malformed"))
        XCTAssertTrue(manager.events.contains("refused frame \(origin)"))
        XCTAssertTrue(manager.events.contains("refused insecure http://example.com"))
        XCTAssertTrue(manager.events.contains("refused insecure opaque"))

        // A well-formed forged show from the main frame of a granted origin is a notification like any other
        // (the page could have used the shim), with the title and body cleaned.
        let honest = try await forge(["t": "show", "title": "Line\none\u{202E}gpj", "body": "A\u{0007}\u{202E}B\nC", "tag": "",
                                      "silent": false, "dir": "auto", "lang": "", "requireInteraction": false],
                                     from: webTab, frameOrigin: origin)
        XCTAssertNotNil((honest as? [String: Any])?["id"] as? String, "Shown: \(String(describing: honest))")
        XCTAssertEqual(sink.current.last?.title, "Line onegpj", "One line, no bidi override")
        XCTAssertEqual(sink.current.last?.body, "AB\nC", "No control characters, line breaks kept")
        XCTAssertNil(sink.current.last?.tag, "An empty tag is no tag")

        // The shim cuts what is too long (and never splits a surrogate pair).
        _ = try await js("notify('long', 'x'.repeat(254) + '😀' + 'y'.repeat(50), { body: 'b'.repeat(3000) })", in: tab)
        _ = await waitUntil { sink.current.count == 2 }
        let cut = try XCTUnwrap(sink.current.last)
        XCTAssertLessThanOrEqual(cut.title.utf16.count, 256)
        XCTAssertTrue(cut.title.hasSuffix("x…"), "Cut before the emoji, not through it: \(cut.title.suffix(4))")
        XCTAssertLessThanOrEqual(cut.body.utf16.count, 2048)
        XCTAssertTrue(cut.body.hasSuffix("b…"))

        // Rate limit: 25 more in a burst, 18 fit (20 a minute per origin).
        _ = try await js("for (let i = 0; i < 25; i++) { notify('r' + i, 'Burst ' + i); } 0", in: tab)
        let settled = await waitUntilAsync(timeout: 8) {
            let log = (try? await self.strings("window.log", in: tab)) ?? []
            return log.filter { $0.hasPrefix("show:r") || $0.hasPrefix("error:r") }.count == 25
        }
        XCTAssertTrue(settled, "Every burst notification got show or error")
        let log = try await strings("window.log", in: tab)
        XCTAssertEqual(log.filter { $0.hasPrefix("show:r") }.count, 18, "20 per minute (2 were shown before)")
        XCTAssertEqual(log.filter { $0.hasPrefix("error:r") }.count, 7)
        XCTAssertEqual(sink.deliveries.count, 20)
        XCTAssertTrue(manager.events.contains("refused rate \(origin)"))

        // A flood: past 200 messages a second the rest are dropped unread (and nothing changes).
        var unanswered = 0
        for _ in 0..<260 {
            // A refused close answers false; a message dropped as flood gets nil (the shim's promise ends).
            var answered = false
            manager.handle(["t": "close", "id": UUID().uuidString], from: webTab, isMainFrame: true, frameOrigin: origin) { value, _ in
                answered = value != nil
            }
            if !answered { unanswered += 1 }
        }
        XCTAssertGreaterThanOrEqual(unanswered, 50, "The flood was cut off")
        XCTAssertTrue(manager.events.contains("refused flood"))
        XCTAssertEqual(sink.deliveries.count, 20)
    }

    // MARK: 5. Payloads

    /// Values a page can send that the smoke test didn't: NSNull and wrong-typed fields, numbers posing as booleans,
    /// lengths at and past each limit (in UTF-16 units, emoji included), line and paragraph separators, NEL and tabs
    /// in titles, bidi and control characters, ids of another tab or origin. Nothing crashes, nothing unexpected is
    /// shown, and no title or body leaks into the window's views or the manager's log.
    func casePayloadsAtAndPastEveryLimitAndIdsOfOtherTabs() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        registerQAPages()
        let manager = try manager
        let sink = try sink
        let workspace = try self.workspace
        let profileID = try browser.currentSpace.profileID
        let origin = origin()
        workspace.setPermissionDecision(true, for: .notifications, origin: origin, profileID: profileID)
        let tab = try await openTabAndWait(fixtureURL("/qa12e/page"))
        let webTab = try XCTUnwrap(tab as? WebKitTab)

        let refused: [(String, Any)] = [
            ("NSNull title", ["t": "show", "title": NSNull()]),
            ("NSNull kind", ["t": NSNull(), "title": "x"]),
            ("array title", ["t": "show", "title": ["x"]]),
            ("dictionary body", ["t": "show", "title": "x", "body": ["a": 1]]),
            ("number tag", ["t": "show", "title": "x", "tag": 5]),
            ("silent 0", ["t": "show", "title": "x", "silent": NSNumber(value: 0)]),
            ("requireInteraction 1", ["t": "show", "title": "x", "requireInteraction": NSNumber(value: 1)]),
            ("requireInteraction string", ["t": "show", "title": "x", "requireInteraction": "true"]),
            ("dir upper case", ["t": "show", "title": "x", "dir": "LTR"]),
            ("lang 36", ["t": "show", "title": "x", "lang": String(repeating: "e", count: 36)]),
            ("title 257 with an emoji", ["t": "show", "title": String(repeating: "x", count: 255) + "😀"]),
            ("body 2049", ["t": "show", "title": "x", "body": String(repeating: "b", count: 2_049)]),
            ("tag 129", ["t": "show", "title": "x", "tag": String(repeating: "g", count: 129)]),
            ("close NSNull id", ["t": "close", "id": NSNull()]),
            ("sync token with a slash", ["t": "sync", "d": "abc/def", "p": "default"]),
            ("sync token empty", ["t": "sync", "d": "", "p": "default"]),
            ("request as array", ["request"]),
        ]
        for (name, body) in refused {
            let reply = try await forge(body, from: webTab, frameOrigin: origin)
            XCTAssertNil((reply as? [String: Any])?["id"], "\(name): not shown")
        }
        XCTAssertTrue(sink.deliveries.isEmpty, "\(sink.deliveries.map(\.title))")

        // Exactly at the limits: shown (an emoji counts as two units).
        let atLimit = try await forge(["t": "show", "title": String(repeating: "x", count: 254) + "😀",
                                       "body": String(repeating: "b", count: 2_048), "tag": String(repeating: "g", count: 128),
                                       "lang": String(repeating: "e", count: 35), "silent": NSNull(), "dir": NSNull()],
                                      from: webTab, frameOrigin: origin)
        XCTAssertNotNil((atLimit as? [String: Any])?["id"], "At every limit: shown \(String(describing: atLimit))")
        XCTAssertEqual(sink.current.last?.title.hasSuffix("😀"), true, "The emoji kept whole")

        // Separators and controls in titles become one space; the body keeps line breaks only.
        let messy = try await forge(["t": "show", "title": "A\u{2028}B\u{2029}C\u{0085}D\tE\r\nF\u{200F}G\u{0000}H",
                                     "body": "x\u{2066}y\u{0000}z\u{001B}[31m\nw"], from: webTab, frameOrigin: origin)
        XCTAssertNotNil((messy as? [String: Any])?["id"])
        let cleaned = try XCTUnwrap(sink.current.last)
        XCTAssertEqual(cleaned.title, "A B C D E FG H", "One line, no bidi mark, no NUL")
        XCTAssertFalse(cleaned.body.unicodeScalars.contains { $0.properties.generalCategory == .control && $0 != "\n" })
        XCTAssertFalse(cleaned.body.unicodeScalars.contains { $0.value == 0x2066 })
        XCTAssertEqual(cleaned.body, "xyz[31m\nw")

        // Ids of another tab of the same origin, and of another origin: close refuses, clicks go to their own tab.
        let otherTab = try await openTabAndWait(fixtureURL("/qa12e/page"))
        _ = try await js("notify('mine', 'Mine')", in: tab)
        _ = try await js("notify('theirs', 'Theirs')", in: otherTab)
        _ = await waitUntil { sink.current.count == 4 }
        let mine = try XCTUnwrap(sink.current.first { $0.tabID == tab.id && $0.title == "Mine" })
        let theirs = try XCTUnwrap(sink.current.first { $0.tabID == otherTab.id })
        let closeTheirs = try await forge(["t": "close", "id": theirs.id.uuidString], from: webTab, frameOrigin: origin)
        XCTAssertEqual(closeTheirs as? Bool, false, "A tab can't close another tab's notification")
        let closeAsOther = try await forge(["t": "close", "id": mine.id.uuidString], from: webTab, frameOrigin: self.origin(secondary: true))
        XCTAssertEqual(closeAsOther as? Bool, false, "Nor another origin in the same tab")
        XCTAssertNotNil(manager.delivered[theirs.id])
        XCTAssertNotNil(manager.delivered[mine.id])
        XCTAssertTrue(sink.click(theirs.id))
        let theirsClicked = await waitForLog("click:theirs", in: otherTab)
        XCTAssertTrue(theirsClicked)
        try await Task.sleep(for: .milliseconds(200))
        let mineLog = try await strings("window.log", in: tab)
        XCTAssertFalse(mineLog.contains { $0.hasPrefix("click:") }, "Only the tab that showed it gets click: \(mineLog)")

        // Nothing a page wrote shows up in the window's views or the manager's log.
        _ = try await js("notify('secret', 'Zebra-Title-7781', { body: 'Quokka-Body-5512' })", in: tab)
        let secretShown = await waitUntil { sink.deliveries.contains { $0.title == "Zebra-Title-7781" } }
        XCTAssertTrue(secretShown)
        var leaks: [String] = []
        func walk(_ view: NSView) {
            let texts = [view.accessibilityLabel(), view.accessibilityValue() as? String, view.accessibilityTitle(),
                         view.toolTip, (view as? NSTextField)?.stringValue, (view as? NSButton)?.title]
            for text in texts.compactMap({ $0 }) where text.contains("Zebra-Title") || text.contains("Quokka-Body") {
                leaks.append("\(type(of: view)): \(text)")
            }
            view.subviews.forEach(walk)
        }
        if let content = window.contentView { walk(content) }
        XCTAssertTrue(leaks.isEmpty, "Notification text in views: \(leaks)")
        XCTAssertFalse(manager.events.contains { $0.contains("Zebra") || $0.contains("Quokka") || $0.contains("Flood") })

        // A page flood: 300 notifications at once never get past the rate limit and every one settles.
        _ = try await js("for (let i = 0; i < 300; i++) { notify('f' + i, 'Flood ' + i); } 0", in: otherTab)
        let settled = await waitUntilAsync(timeout: 10) {
            ((try? await self.strings("window.log", in: otherTab)) ?? []).filter { $0.hasPrefix("show:f") || $0.hasPrefix("error:f") }.count == 300
        }
        XCTAssertTrue(settled, "Every notification of the flood got show or error")
        XCTAssertLessThanOrEqual(sink.deliveries.filter { $0.origin == origin }.count, NotificationPolicy.maxPerWindow)
    }

    /// Frames Insecure And Opaque Origins Never Act As The Site. Merged cases, run in order (each starts its own session):
    ///  - NotificationsSmokeE2ETests.testFramesAndInsecurePagesGetNoNotifications (caseFramesAndInsecurePagesGetNoNotifications)
    ///  - AdversarialNotificationsE2ETests.testOpaqueOriginsAndFramesNeverActAsTheSite (caseOpaqueOriginsAndFramesNeverActAsTheSite)
    func testFramesInsecureAndOpaqueOriginsNeverActAsTheSite() async throws {
        try await scenario("NotificationsSmokeE2ETests.testFramesAndInsecurePagesGetNoNotifications") { try await caseFramesAndInsecurePagesGetNoNotifications() }
        try await scenario("AdversarialNotificationsE2ETests.testOpaqueOriginsAndFramesNeverActAsTheSite") { try await caseOpaqueOriginsAndFramesNeverActAsTheSite() }
    }

    // MARK: 5. Frames and insecure pages

    /// A cross-origin iframe has no shim (WebKit's own inert Notification: its request resolves "denied", a new one
    /// fires error) even when its origin is allowed; a same-origin iframe uses the top window's Notification. Pages
    /// that aren't secure contexts (data:, about:blank) get no shim either. The policy functions say the same.
    func caseFramesAndInsecurePagesGetNoNotifications() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        registerPages()
        let sink = try sink
        let manager = try manager
        let workspace = try self.workspace
        let profileID = try browser.currentSpace.profileID
        workspace.setPermissionDecision(true, for: .notifications, origin: origin(secondary: true), profileID: profileID)

        let cross = try await openTabAndWait(fixtureURL("/m12e/page?frame=cross"))
        let reported = await waitUntilAsync {
            ((try? await self.jsString("window.inner", in: cross)) ?? "").components(separatedBy: " | ").count >= 3
        }
        let inner = try await jsString("window.inner", in: cross) ?? ""
        XCTAssertTrue(reported, "The cross-origin frame reported: \(inner)")
        XCTAssertTrue(inner.contains("req:denied"), "Its request is denied: \(inner)")
        XCTAssertTrue(inner.contains("error") || inner.contains("threw"), "Its notification fails: \(inner)")
        XCTAssertFalse(inner.contains("show"), inner)
        XCTAssertTrue(inner.contains("sameAsTop:no"), "Not the top window's: \(inner)")
        XCTAssertNil(prompt(in: window), "No prompt for a frame")
        XCTAssertTrue(sink.deliveries.isEmpty)

        let same = try await openTabAndWait(fixtureURL("/m12e/page?frame=same"))
        let sameReport = await waitUntilAsync {
            ((try? await self.jsString("window.inner", in: same)) ?? "").components(separatedBy: " | ").count >= 3
        }
        let sameInner = try await jsString("window.inner", in: same) ?? ""
        XCTAssertTrue(sameReport, sameInner)
        XCTAssertTrue(sameInner.contains("sameAsTop:true"), "A same-origin frame uses the top's Notification: \(sameInner)")
        XCTAssertTrue(sameInner.contains("req:default"), "Without a gesture it asks nothing: \(sameInner)")
        XCTAssertTrue(sameInner.contains("error"), "Undecided: its notification fails: \(sameInner)")

        // Insecure contexts: no shim (WebKit's own Notification).
        for url in ["data:text/html,<title>Data</title><p>data", "about:blank"] {
            let tab = try browser.openTab(url: URL(string: url)!)
            _ = await waitUntil { !tab.state.isLoading && tab.state.url != nil }
            try await Task.sleep(for: .milliseconds(200))
            let shim = try await jsString("""
                typeof Notification === 'function' && /native code/.test(String(Notification)) ? 'native' : typeof Notification
                """, in: tab)
            XCTAssertEqual(shim, "native", "\(url): no shim")
        }

        XCTAssertTrue(NotificationPolicy.isSecure(origin: "https://example.com"))
        XCTAssertTrue(NotificationPolicy.isSecure(origin: "https://example.com:8443"))
        XCTAssertTrue(NotificationPolicy.isSecure(origin: "http://127.0.0.1:8080"))
        XCTAssertTrue(NotificationPolicy.isSecure(origin: "http://[::1]:8080"))
        XCTAssertTrue(NotificationPolicy.isSecure(origin: "http://localhost"))
        XCTAssertFalse(NotificationPolicy.isSecure(origin: "http://example.com"))
        XCTAssertFalse(NotificationPolicy.isSecure(origin: "http://localhost.example.com"))
        XCTAssertFalse(NotificationPolicy.isSecure(origin: "ftp://example.com"))
        XCTAssertFalse(NotificationPolicy.isSecure(url: URL(string: "data:text/html,hi")))
        XCTAssertFalse(NotificationPolicy.isSecure(url: URL(string: "about:blank")))
        XCTAssertFalse(NotificationPolicy.isSecure(url: URL(fileURLWithPath: "/tmp/page.html")))
        XCTAssertTrue(NotificationPolicy.isSecure(url: URL(string: "https://example.com/a?b")))
        let profile = TabProfile(id: profileID, dataStoreID: nil, isIncognito: false)
        XCTAssertEqual(manager.permission(for: profile, origin: "http://example.com"), .denied, "Insecure: denied")
        let incognito = TabProfile(id: profileID, dataStoreID: nil, isIncognito: true)
        XCTAssertEqual(manager.permission(for: incognito, origin: origin(secondary: true)), .denied, "Incognito: denied")
        XCTAssertEqual(manager.permission(for: profile, origin: origin(secondary: true)), .granted)
    }

    // MARK: 8. Opaque origins, frames and the hidden handler

    /// A page the site sandboxes with CSP (an opaque origin, though `location.origin` reads the site) must not read
    /// the site's "granted" nor show anything; a sandboxed iframe asks nothing; `window.webkit` reads undefined in
    /// the main frame, a srcdoc frame and a script-made about:blank frame, so no frame can reach the handler.
    func caseOpaqueOriginsAndFramesNeverActAsTheSite() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        registerQAPages()
        let manager = try manager
        let sink = try sink
        let workspace = try self.workspace
        let profileID = try browser.currentSpace.profileID
        workspace.setPermissionDecision(true, for: .notifications, origin: origin(), profileID: profileID)

        let sandboxed = try await openTabAndWait(fixtureURL("/qa12e/sandboxed"))
        let report = try await jsString("window.report", in: sandboxed) ?? ""
        print("M12E-QA sandboxed page: \(report)")
        let early = try await jsString("window.early", in: sandboxed)
        XCTAssertNotEqual(early, "granted", "An opaque-origin page doesn't read its site's answer (\(report))")
        _ = try await js("""
            try { const n = new Notification('From an opaque page'); n.onerror = () => log.push('error'); n.onshow = () => log.push('show'); }
            catch (e) { log.push('threw'); } 0
            """, in: sandboxed)
        try await Task.sleep(for: .milliseconds(400))
        let log = try await strings("window.log", in: sandboxed)
        XCTAssertFalse(log.contains("show"), "\(log)")
        XCTAssertTrue(sink.deliveries.isEmpty, "Nothing shown for an opaque origin")

        let frames = try await openTabAndWait(fixtureURL("/qa12e/frames"))
        let reported = await waitUntilAsync(timeout: 5) {
            ((try? await self.js("Object.keys(window.reports).length", in: frames)) as? Int ?? 0) >= 2
        }
        XCTAssertTrue(reported)
        let srcdoc = try await jsString("window.reports.srcdoc", in: frames) ?? ""
        let sandboxedFrame = try await jsString("window.reports.sandboxed", in: frames) ?? ""
        print("M12E-QA frames: srcdoc=\(srcdoc) sandboxed=\(sandboxedFrame)")
        XCTAssertTrue(srcdoc.hasPrefix("undefined "), "srcdoc: no window.webkit (\(srcdoc))")
        XCTAssertTrue(sandboxedFrame.contains("undefined"), "sandboxed: no window.webkit (\(sandboxedFrame))")
        XCTAssertFalse(sandboxedFrame.contains("granted"), "A sandboxed frame never reads granted: \(sandboxedFrame)")
        XCTAssertFalse(sandboxedFrame.hasSuffix(" show"))
        let blank = try await jsString("""
            (() => { const f = document.getElementById('blank').contentWindow; const d = Object.getOwnPropertyDescriptor(f, 'webkit');
              return typeof f.webkit + ' ' + (d && (d.get || d.set) ? 'accessor' : 'data') + ' '
                + (typeof window.webkit) + ' ' + (Object.getOwnPropertyDescriptor(window, 'webkit').get ? 'accessor' : 'data'); })()
            """, in: frames)
        XCTAssertEqual(blank, "undefined data undefined data", "No frame and no getter leads back to the handler")

        // An insecure page (http on a host outside 127.0.0.1 / ::1 / localhost), even with a stored Allow: WebKit's
        // inert object. Loaded from a string; its favicon fallback can only reach 127.0.0.2, never the internet.
        let insecureOrigin = "http://127.0.0.2"
        workspace.setPermissionDecision(true, for: .notifications, origin: insecureOrigin, profileID: profileID)
        let insecure = try await openTabAndWait(fixtureURL("/qa12e/page"))
        try webView(of: insecure).loadHTMLString("""
            <!doctype html><html><head><title>Insecure</title><link rel="icon" href="data:,"><script>
            window.early = Notification.permission; window.native = /native code/.test(String(Notification));
            </script></head><body>insecure</body></html>
            """, baseURL: URL(string: insecureOrigin + "/"))
        _ = await waitForLoad(of: insecure, title: "Insecure")
        let insecureState = try await strings("[String(location.origin), String(window.native), window.early, typeof window.webkit]",
                                              in: insecure)
        XCTAssertEqual(insecureState, [insecureOrigin, "true", "default", "undefined"], "No shim on an insecure page")
        let insecureRequest = try await forge(["t": "request"], from: try XCTUnwrap(insecure as? WebKitTab), frameOrigin: insecureOrigin)
        XCTAssertEqual(insecureRequest as? String, "denied")
        XCTAssertNil(prompt(in: window))
        XCTAssertTrue(sink.deliveries.isEmpty)
        XCTAssertFalse(manager.events.contains { $0.hasPrefix("prompt") || $0.hasPrefix("delivered") })
    }

    /// Site Settings Card And The Settings Switch. Merged cases, run in order (each starts its own session):
    ///  - NotificationsSmokeE2ETests.testSiteSettingsCardShowsChangesAndResetsTheAnswer (caseSiteSettingsCardShowsChangesAndResetsTheAnswer)
    ///  - NotificationsSmokeE2ETests.testSettingsSwitchOffDeniesRequestsWithoutAsking (caseSettingsSwitchOffDeniesRequestsWithoutAsking)
    func testSiteSettingsCardAndTheSettingsSwitch() async throws {
        try await scenario("NotificationsSmokeE2ETests.testSiteSettingsCardShowsChangesAndResetsTheAnswer") { try await caseSiteSettingsCardShowsChangesAndResetsTheAnswer() }
        try await scenario("NotificationsSmokeE2ETests.testSettingsSwitchOffDeniesRequestsWithoutAsking") { try await caseSettingsSwitchOffDeniesRequestsWithoutAsking() }
    }

    // MARK: 6. Site settings card

    /// The site settings card lists Notifications with the current answer; Allow / Block flip it, Reset goes back to
    /// asking, and the open page reads each change. Light and Dark, with the prompt.
    func caseSiteSettingsCardShowsChangesAndResetsTheAnswer() async throws {
        for style in ["Light", "Dark"] {
            let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", style])
            registerPages()
            let browser = try browser
            let workspace = browser.workspace
            let profileID = browser.currentSpace.profileID
            let origin = origin()
            let tab = try await openTabAndWait(fixtureURL("/m12e/page"))
            browser.showSiteSettings()
            let open = await waitUntil { self.driver.findView(identifier: "aere.sitePermissionValue.notifications", in: window) != nil }
            XCTAssertTrue(open, "The site settings card lists Notifications")
            func value() -> String? {
                let view = driver.findView(identifier: "aere.sitePermissionValue.notifications", in: window)
                return (view as? NSTextField)?.stringValue ?? (view?.accessibilityValue() as? String)
            }
            XCTAssertEqual(value(), "Ask")
            XCTAssertEqual(try button("aere.sitePermissionChange.notifications", in: window).title, "Allow")
            XCTAssertNil(driver.findView(identifier: "aere.sitePermissionRevoke.notifications", in: window), "Nothing to reset")

            try button("aere.sitePermissionChange.notifications", in: window).performClick(nil)
            _ = await waitUntil { value() == "Allowed" }
            XCTAssertEqual(value(), "Allowed")
            XCTAssertEqual(workspace.permissionDecision(.notifications, origin: origin, profileID: profileID), true)
            let granted = await waitForPermission("granted", in: tab)
            XCTAssertTrue(granted, "The open page reads granted")
            XCTAssertEqual(try button("aere.sitePermissionChange.notifications", in: window).title, "Block")
            XCTAssertEqual(try button("aere.sitePermissionRevoke.notifications", in: window).title, "Reset")
            let reset = try button("aere.sitePermissionRevoke.notifications", in: window)
            let change = try button("aere.sitePermissionChange.notifications", in: window)
            if reset.superview === change.superview {
                XCTAssertLessThanOrEqual(reset.frame.maxX, change.frame.minX, "Reset sits left of Block")
            }
            await saveComposedSnapshot(window: window, "m12e-site-settings-\(style.lowercased())")

            try button("aere.sitePermissionChange.notifications", in: window).performClick(nil)
            _ = await waitUntil { value() == "Blocked" }
            XCTAssertEqual(value(), "Blocked")
            let denied = await waitForPermission("denied", in: tab)
            XCTAssertTrue(denied, "The open page reads denied")

            try button("aere.sitePermissionRevoke.notifications", in: window).performClick(nil)
            _ = await waitUntil { value() == "Ask" }
            XCTAssertEqual(value(), "Ask")
            XCTAssertNil(workspace.permissionDecision(.notifications, origin: origin, profileID: profileID))
            let asking = await waitForPermission("default", in: tab)
            XCTAssertTrue(asking, "The open page asks again")
            browser.dismissOverlay()

            // The prompt in this appearance.
            try await ask(tab, in: window)
            await saveComposedSnapshot(window: window, "m12e-prompt-\(style.lowercased())")
            let shown = try XCTUnwrap(prompt(in: window))
            let isDark = shown.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            XCTAssertEqual(isDark, style == "Dark")
        }
    }

    // MARK: 7. Settings switch

    /// "Allow websites to ask to send notifications" off: undecided sites read "denied" and requests are denied
    /// without a prompt (nothing remembered); allowed sites keep working. On again: they can ask.
    func caseSettingsSwitchOffDeniesRequestsWithoutAsking() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        registerPages()
        let sink = try sink
        let workspace = try self.workspace
        let profileID = try browser.currentSpace.profileID
        workspace.setPermissionDecision(true, for: .notifications, origin: origin(secondary: true), profileID: profileID)
        let allowedTab = try await openTabAndWait(fixtureURL("/m12e/page", secondary: true))
        let tab = try await openTabAndWait(fixtureURL("/m12e/page"))
        XCTAssertTrue(AereSettings.shared.allowsNotificationRequests, "On by default")

        AereSettings.shared.setAllowsNotificationRequests(false)
        let off = await waitForPermission("denied", in: tab)
        XCTAssertTrue(off, "Undecided sites read denied")
        try await ask(tab, in: window, expectPrompt: false)
        let answered = await waitUntilAsync { (try? await self.strings("window.answers", in: tab)) == ["denied"] }
        XCTAssertTrue(answered)
        XCTAssertNil(prompt(in: window), "No prompt while the switch is off")
        XCTAssertNil(workspace.permissionDecision(.notifications, origin: origin(), profileID: profileID), "Nothing remembered")
        let kept = try await permission(in: allowedTab)
        XCTAssertEqual(kept, "granted", "An allowed site keeps its answer")
        _ = try await js("notify('k', 'Still allowed')", in: allowedTab)
        let shown = await waitUntil { sink.current.count == 1 }
        XCTAssertTrue(shown)

        AereSettings.shared.setAllowsNotificationRequests(true)
        let on = await waitForPermission("default", in: tab)
        XCTAssertTrue(on, "On again: it can ask")
    }
}
