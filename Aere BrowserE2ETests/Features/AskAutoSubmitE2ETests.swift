//
//  AskAutoSubmitE2ETests.swift
//  Aere BrowserE2ETests
//
//  (Ask auto-submit, 2026-12-13) "Ask <provider>" puts the question in the provider's box and sends it
//  (`AskAutoSubmit.swift`). These tests use fixture chat pages on the loopback server that copy how the real providers'
//  boxes behave: a React-style textarea whose send button wakes on input, a ProseMirror/Lexical-style contenteditable,
//  a Quill-style editor inside a custom element, Return-only boxes, a send button that never enables, a box that
//  appears late, an address that fills the box, an address that already sends it, a restored draft, an editor that
//  refuses scripted text, a page that re-renders and drops the text once, sign-in pages (on another host and on the
//  provider's own host), a human check, closing the card while waiting, and a closed tab. Every send hits
//  `/askfx/sent?q=…`, so each test counts exactly how many times the question went out (never twice).
//  The real providers' sites: `RealAskProviderE2ETests` (opt-in, `tools/e2e.sh --real-ask`).
//

import AppKit
import Foundation
import WebKit
import XCTest
@testable import Aere_Browser

@MainActor
final class AskAutoSubmitE2ETests: AereE2ETestCase {
    private var savedTiming = AskAutoSubmitter.Timing()

    override func setUpWithError() throws {
        try super.setUpWithError()
        savedTiming = AskAutoSubmitter.timing
        AskAutoSubmitter.timing = AskAutoSubmitter.Timing(interval: 0.2, deadline: 8, prefillGrace: 1, holdGrace: 1,
                                                          watchHoldGrace: 2, verifyWindow: 1.5, signInWait: 20, callDeadline: 2)
        AskAutoSubmitter.resetLog()
    }

    override func tearDownWithError() throws {
        AskAutoSubmitter.timing = savedTiming
        AskAutoSubmitter.resetLog()
        AereSettings.shared.setAskProvider(.none)
        try super.tearDownWithError()
    }

    // MARK: Fixture chat pages

    /// One page per kind of box. `send(text)` shows a user bubble, clears the box, reports `/askfx/sent?q=` and (unless
    /// `stays`) moves the address to `/askfx/c/1` like a real conversation.
    nonisolated private static func chatPage(_ kind: String) -> String {
        let box: String
        switch kind {
        case "pm", "enteronly", "lost", "modal", "smart":
            box = #"<div class="ProseMirror" contenteditable="true" role="textbox" aria-label="Write your prompt"><p><br></p></div>"#
        case "quill":
            box = #"<rich-textarea><div class="ql-editor ql-blank" contenteditable="true" data-placeholder="Ask Fixture"><p><br></p></div></rich-textarea>"#
        case "slow":
            box = ""
        default:
            box = #"<textarea placeholder="Message Fixture AI" rows="2"></textarea>"#
        }
        let button: String
        switch kind {
        case "enteronly": button = ""
        case "pm", "quill", "lost", "modal", "smart": button = #"<button type="button" aria-label="Send message" disabled>↑</button>"#
        default: button = #"<button type="submit" aria-label="Send prompt" data-testid="send-button" disabled>↑</button>"#
        }
        return """
        <!doctype html><html><head><title>Fixture AI \(kind)</title>
        <style>body{font:14px -apple-system;margin:0;padding:20px} textarea,[contenteditable]{display:block;width:600px;min-height:40px;border:1px solid #888;padding:6px} button{width:40px;height:32px}</style>
        </head><body><h1>Fixture AI</h1><div id="thread"></div>
        <form id="composer" onsubmit="return false">\(box)\(button)<button type="button" aria-label="Attach files">+</button></form>
        <script>
        const kind = \(String(reflecting: kind));
        const params = new URLSearchParams(location.search);
        let sends = 0, lostOnce = false;
        const box = () => document.querySelector('textarea, [contenteditable="true"]');
        const button = () => document.querySelector('#composer button[aria-label^="Send"]');
        const text = (el) => el.tagName === 'TEXTAREA' ? el.value : el.innerText;
        function clear(el) { if (el.tagName === 'TEXTAREA') el.value = ''; else el.innerHTML = '<p><br></p>'; refresh(); }
        function refresh() {
          const b = button(), el = box();
          if (b && el) b.disabled = kind === 'disabledbutton' || text(el).trim().length === 0;
        }
        function send() {
          const el = box(); const value = text(el).trim();
          if (!value) return;
          if (kind === 'lost' && !lostOnce) { lostOnce = true; clear(el); return; }  // a re-render drops it once
          if (kind === 'slowsend') {
            // The box clears at once; the bubble and the new address come a second later (the server's answer).
            sends += 1; clear(el); fetch('/askfx/sent?q=' + encodeURIComponent(value));
            setTimeout(() => {
              const bubble = document.createElement('div'); bubble.className = 'bubble user'; bubble.textContent = value;
              document.getElementById('thread').appendChild(bubble); history.pushState({}, '', '/askfx/c/1');
            }, 1000);
            return;
          }
          sends += 1;
          const bubble = document.createElement('div'); bubble.className = 'bubble user'; bubble.textContent = value;
          document.getElementById('thread').appendChild(bubble);
          clear(el);
          fetch('/askfx/sent?q=' + encodeURIComponent(value));
          if (kind !== 'stays') history.pushState({}, '', '/askfx/c/1');
        }
        function wire(el) {
          if (kind === 'refuse') {
            el.addEventListener('input', () => { el.value = ''; });
            return;
          }
          if (kind === 'smart') {
            // A markdown-ish editor that rewrites straight quotes as it goes.
            el.addEventListener('input', () => {
              const t = el.innerText;
              if (/'/.test(t)) { el.innerHTML = '<p></p>'; el.firstChild.textContent = t.replace(/'/g, '\\u2019'); }
              refresh();
            });
          } else
          el.addEventListener('input', refresh);
          el.addEventListener('keydown', (e) => {
            if (e.key === 'Enter' && !e.shiftKey && kind !== 'buttononly') { e.preventDefault(); send(); }
          });
        }
        function start() {
          if (kind === 'slow') {
            setTimeout(() => {
              const el = document.createElement('textarea'); el.placeholder = 'Ask anything';
              document.getElementById('composer').prepend(el); wire(el); refresh();
            }, 2500);
          } else wire(box());
          const b = button(); if (b) b.addEventListener('click', send);
          if (kind === 'draft') { box().value = 'my unfinished draft'; refresh(); }
          if (kind === 'prefill' && params.get('q')) { box().value = params.get('q'); refresh(); }
          if (kind === 'modal') {
            // The address fills the box, then a terms dialog covers the page and hides the rest from the user.
            if (params.get('q')) { box().innerHTML = '<p></p>'; box().firstChild.textContent = params.get('q'); }
            for (const id of ['thread', 'composer']) document.getElementById(id).setAttribute('aria-hidden', 'true');
            const d = document.createElement('div');
            d.setAttribute('role', 'dialog'); d.setAttribute('aria-modal', 'true'); d.id = 'terms';
            d.innerHTML = '<p>Terms of Service</p><button type="button" id="accept">Accept and continue</button>';
            document.body.appendChild(d);
            d.querySelector('#accept').addEventListener('click', () => {
              d.remove();
              for (const id of ['thread', 'composer']) document.getElementById(id).removeAttribute('aria-hidden');
            });
          }
          if (kind === 'autosend' && params.get('q')) { box().value = params.get('q'); refresh(); setTimeout(send, 300); }
          // Sends by itself at once, before Aere's first look.
          if (kind === 'quickautosend' && params.get('q')) { box().value = params.get('q'); send(); }
          // Lists an older question with the same words, and its box stays empty.
          // `movedsidebar`: and the page goes to another address without the question, having sent nothing.
          if (kind === 'movedsidebar') history.replaceState({}, '', '/askfx/home');
          if (kind.endsWith('sidebar')) document.body.insertAdjacentHTML('afterbegin', '<nav><a href="/askfx/c/0">what is a cold frame?</a></nav>');
          // Sends by itself, but only after a check longer than the prefill hold (ChatGPT signed out).
          if (kind === 'lateautosend' && params.get('q')) { box().value = params.get('q'); refresh(); setTimeout(send, 1500); }
          if (kind === 'signinmodal') {
            const m = document.createElement('form'); m.id = 'modal';
            m.innerHTML = '<input type="text" placeholder="Enter your email"><button type="submit">Continue</button>';
            m.addEventListener('submit', (e) => { e.preventDefault(); fetch('/askfx/modal-submit'); });
            document.body.appendChild(m);
          }
          refresh();
        }
        start();
        </script></body></html>
        """
    }

    private func registerChatPages() {
        for kind in ["textarea", "pm", "quill", "enteronly", "disabledbutton", "buttononly", "slow", "draft", "prefill",
                     "autosend", "refuse", "lost", "stays", "modal", "slowsend", "quickautosend", "lateautosend", "smart", "signinmodal", "sidebar", "movedsidebar"] {
            fixtureServer.registerRoute("/askfx/\(kind)") { _ in .html(Self.chatPage(kind)) }
        }
        fixtureServer.registerRoute("/askfx/sent") { _ in .init(statusCode: 204, statusText: "No Content", body: Data()) }
        fixtureServer.registerRoute("/askfx/modal-submit") { _ in .init(statusCode: 204, statusText: "No Content", body: Data()) }
        // A search-style page: the address runs the search, and the box keeps the query afterwards.
        fixtureServer.registerRoute("/askfx/keepsquery") { request in
            let q = request.query.hasPrefix("q=") ? (String(request.query.dropFirst(2)).removingPercentEncoding ?? "") : ""
            let safe = q.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: "\"", with: "&quot;")
            return .html("""
                <title>Results</title><form id=f><input type=search placeholder="Ask anything" value="\(safe)"><button type=submit aria-label="Ask">Ask</button></form>
                <p class=results>Results for \(safe)</p>
                <script>document.getElementById('f').addEventListener('submit', (e) => { e.preventDefault(); fetch('/askfx/sent?q=' + encodeURIComponent(document.querySelector('input').value)); });</script>
                """)
        }
        // Somewhere unrelated, on the other host.
        fixtureServer.registerRoute("/askfx/elsewhere") { _ in .html("<title>Elsewhere</title><p>news</p>") }
        fixtureServer.registerRoute("/askfx/c/1") { _ in .html(Self.chatPage("textarea")) }
        // Sign-in on another host (the OAuth case): the button goes back to the provider's page.
        let back = fixtureURL("/askfx/textarea").absoluteString
        let signin = fixtureURL("/askfx/signin", secondary: true).absoluteString
        fixtureServer.registerRoute("/askfx/goto-signin") { _ in
            .html("<title>Redirecting</title><script>location.replace('\(signin)');</script>")
        }
        fixtureServer.registerRoute("/askfx/signin") { _ in
            .html("<title>Sign in</title><form><input type=email name=email><input type=password name=password>"
                + "<button id=go type=button onclick=\"location.href='\(back)'\">Sign in</button></form>")
        }
        // Sign-in on the provider's own host.
        fixtureServer.registerRoute("/askfx/login") { _ in
            .html("<title>Log in</title><form><input type=email><input type=password><button type=button>Continue</button></form>")
        }
        // A human check that clears itself after a moment.
        fixtureServer.registerRoute("/askfx/check") { _ in
            .html("<title>Just a moment...</title><p>Checking your browser</p><script>setTimeout(() => location.replace('/askfx/textarea'), 2500);</script>")
        }
    }

    private func sentQuestions() -> [String] {
        fixtureServer.recordedRequests.filter { $0.path == "/askfx/sent" }.map {
            ($0.query.hasPrefix("q=") ? String($0.query.dropFirst(2)) : $0.query).removingPercentEncoding ?? $0.query
        }
    }

    /// After an auto-submit ended: its sends have reached the server (`count`, the expected number), then one more
    /// poll interval of the submitter (`AskAutoSubmitter.timing.interval`) + 0.2 s for a second send to show. The
    /// submitter acts only before it logs its outcome, so a double send would already be on its way.
    private func settleSends(expecting count: Int) async {
        if count > 0 { _ = await waitUntil(timeout: 3) { self.sentQuestions().count >= count } }
        try? await Task.sleep(for: .seconds(AskAutoSubmitter.timing.interval + 0.2))
    }

    private func destination(_ path: String, mode: AskSubmitPlan.Mode, question: String = "how do I start a garden?",
                             composer: [String] = [], send: [String] = []) -> AskAIDestination {
        AskAIDestination(providerName: "Fixture AI", url: fixtureURL(path), question: question, needsPaste: mode == .fill,
                         submit: AskSubmitPlan(mode: mode, hosts: ["127.0.0.1"], composerSelectors: composer, sendSelectors: send))
    }

    /// Asks through the window's real `askAI` and waits for the auto-submit to end.
    @discardableResult
    private func ask(_ destination: AskAIDestination, timeout: TimeInterval = 15) async throws -> AskSubmitOutcome? {
        let browser = try browser
        let before = AskAutoSubmitter.log.count
        browser.askAI(destination)
        _ = await waitUntil(timeout: timeout) { AskAutoSubmitter.log.count > before }
        return AskAutoSubmitter.log.count > before ? AskAutoSubmitter.log.last?.outcome : nil
    }

    private func start() -> NSWindow {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        registerChatPages()
        return window
    }

    private func hint(in window: NSWindow) -> String? {
        (driver.findView(identifier: "aere.askAICopyHint", in: window) as? NSTextField)?.stringValue
    }

    // MARK: Tests

    /// Every kind of box gets the question and it is sent exactly once, with no copy card.
    func testFillsAndSendsInEveryKindOfBox() async throws {
        let window = start()
        let cases: [(String, String)] = [
            ("/askfx/textarea", "React-style textarea, send button wakes on input"),
            ("/askfx/pm", "ProseMirror-style contenteditable"),
            ("/askfx/quill", "Quill-style editor inside a custom element"),
            ("/askfx/enteronly", "no send button: Return"),
            ("/askfx/disabledbutton", "send button never enables: Return"),
            ("/askfx/buttononly", "Return does nothing: the button"),
            ("/askfx/slow", "the box appears 2.5 s after load"),
            ("/askfx/stays", "the address never changes: the bubble shows it was sent"),
        ]
        for (index, (path, what)) in cases.enumerated() {
            fixtureServer.clearRequests()
            let question = "question \(index): how deep should a raised bed be? & why #\(index)"
            let outcome = try await ask(destination(path, mode: .fill, question: question))
            XCTAssertEqual(outcome, .sent, "\(path) (\(what))")
            _ = await fixtureServer.waitForRequest(matchingPath: "/askfx/sent", timeout: 2)
            await settleSends(expecting: 1)
            XCTAssertEqual(sentQuestions(), [question], "\(path) (\(what)): sent exactly once, exactly as typed")
            XCTAssertNil(try browser.askCopyCard, "\(path): no copy card when it was sent")
        }
        _ = window
    }

    /// The address fills the box (prefill): Aere presses send once. The address already sends it (watch, and prefill
    /// on a page that sends by itself): Aere never sends it again.
    func testPrefillAndAddressThatSendsNeverDoubleSend() async throws {
        start()
        let question = "what is a cold frame?"
        let encoded = question.addingPercentEncoding(withAllowedCharacters: .alphanumerics)!
        var outcome = try await ask(destination("/askfx/prefill?q=\(encoded)", mode: .prefill, question: question))
        XCTAssertEqual(outcome, .sent)
        await settleSends(expecting: 1)
        XCTAssertEqual(sentQuestions(), [question], "The prefilled question is sent once")

        for mode in [AskSubmitPlan.Mode.watch, .prefill] {
            fixtureServer.clearRequests()
            outcome = try await ask(destination("/askfx/autosend?q=\(encoded)", mode: mode, question: question))
            XCTAssertEqual(outcome, .sent, "\(mode): the page sent it and Aere saw that")
            await settleSends(expecting: 1)
            XCTAssertEqual(sentQuestions(), [question], "\(mode): never sent twice")
        }

        // The same page is quicker than Aere's first look: Aere never saw the question in the box, which is empty by then.
        for mode in [AskSubmitPlan.Mode.watch, .prefill] {
            fixtureServer.clearRequests()
            outcome = try await ask(destination("/askfx/quickautosend?q=\(encoded)", mode: mode, question: question))
            XCTAssertEqual(outcome, .sent, "\(mode): sent before Aere looked")
            await settleSends(expecting: 1)
            XCTAssertEqual(sentQuestions(), [question], "\(mode): not filled and sent again")
        }

        // An older question with the same words in the sidebar isn't this one: Aere still fills it and sends it once.
        for page in ["sidebar", "movedsidebar"] {
            fixtureServer.clearRequests()
            outcome = try await ask(destination("/askfx/\(page)?q=\(encoded)", mode: .prefill, question: question))
            XCTAssertEqual(outcome, .sent, page)
            await settleSends(expecting: 1)
            XCTAssertEqual(sentQuestions(), [question], page)
        }

        // Prefill mode whose address did NOT fill the box: Aere fills it after the grace period and sends it once.
        fixtureServer.clearRequests()
        outcome = try await ask(destination("/askfx/textarea?q=\(encoded)", mode: .prefill, question: question))
        XCTAssertEqual(outcome, .sent)
        await settleSends(expecting: 1)
        XCTAssertEqual(sentQuestions(), [question])

        // Watch mode never types: an empty box stays empty and nothing is sent; no card (the address was the action).
        fixtureServer.clearRequests()
        outcome = try await ask(destination("/askfx/textarea?q=\(encoded)", mode: .watch, question: question))
        XCTAssertEqual(outcome, .unknown)
        XCTAssertEqual(sentQuestions(), [])
        XCTAssertNil(try browser.askCopyCard)
    }

    /// A box that already holds other text is never overwritten; an editor that refuses scripted text, and a box that
    /// keeps dropping the text, end with the copy card worded for what happened. Nothing is ever sent for them.
    func testDraftsRefusalsAndFailuresFallBackToTheCard() async throws {
        let window = start()
        var outcome = try await ask(destination("/askfx/draft", mode: .fill))
        XCTAssertEqual(outcome, .composerBusy)
        XCTAssertEqual(sentQuestions(), [])
        XCTAssertNotNil(try browser.askCopyCard, "The copy card is the fallback")
        XCTAssertEqual(hint(in: window)?.contains("already had text"), true, hint(in: window) ?? "nil")
        let tab = try XCTUnwrap(try browser.selectedTab)
        let draft = try await jsString("document.querySelector('textarea').value", in: tab)
        XCTAssertEqual(draft, "my unfinished draft", "The draft is left alone")

        outcome = try await ask(destination("/askfx/refuse", mode: .fill))
        XCTAssertEqual(outcome, .noComposer)
        XCTAssertEqual(hint(in: window)?.contains("Couldn't send it automatically"), true, hint(in: window) ?? "nil")
        XCTAssertEqual(sentQuestions(), [])

        // No box at all (an ordinary page): the card after the deadline.
        fixtureServer.registerRoute("/askfx/plain") { _ in .html("<title>Plain</title><p>No chat here</p>") }
        outcome = try await ask(destination("/askfx/plain", mode: .fill))
        XCTAssertEqual(outcome, .noComposer)
        XCTAssertNotNil(try browser.askCopyCard)
        XCTAssertEqual(sentQuestions(), [])

        // A re-render that drops the text once: Aere fills it again and sends it once.
        fixtureServer.clearRequests()
        outcome = try await ask(destination("/askfx/lost", mode: .fill))
        XCTAssertEqual(outcome, .sent)
        await settleSends(expecting: 1)
        XCTAssertEqual(sentQuestions(), ["how do I start a garden?"])
        XCTAssertNil(try browser.askCopyCard, "Sending closes an earlier card")
    }

    /// Signed out: the card says to sign in and that Aere sends it after; once back on the provider's page, it is sent
    /// (the address' question is gone after a sign-in, so prefill fills it). Closing the card stops the wait.
    func testSignInAndHumanCheckWaitThenSend() async throws {
        let window = start()
        // Sign-in on another host, then back.
        let pending = Task { @MainActor in try await self.ask(self.destination("/askfx/goto-signin", mode: .prefill), timeout: 25) }
        let waiting = await waitUntil(timeout: 8) { (try? self.browser.askCopyCard) != nil }
        XCTAssertTrue(waiting, "The card shows while the user signs in")
        XCTAssertEqual(hint(in: window)?.contains("Sign in to Fixture AI"), true, hint(in: window) ?? "nil")
        XCTAssertEqual(hint(in: window)?.contains("sends your question after"), true)
        XCTAssertEqual(sentQuestions(), [], "Nothing is typed into the sign-in page")
        let tab = try XCTUnwrap(try browser.selectedTab)
        let emailEmpty = try await jsString("document.querySelector('input[type=email]').value", in: tab)
        XCTAssertEqual(emailEmpty, "", "Never touches a sign-in form")
        _ = try await js("document.getElementById('go').click(); 0", in: tab)
        var outcome = try await pending.value
        XCTAssertEqual(outcome, .sent)
        await settleSends(expecting: 1)
        XCTAssertEqual(sentQuestions(), ["how do I start a garden?"])
        XCTAssertNil(try browser.askCopyCard, "The card goes once it is sent")

        // Sign-in on the provider's own host (a password box, no chat box), then the user gets to the chat.
        fixtureServer.clearRequests()
        let second = Task { @MainActor in try await self.ask(self.destination("/askfx/login", mode: .fill), timeout: 25) }
        _ = await waitUntil(timeout: 8) { (try? self.browser.askCopyCard) != nil }
        XCTAssertEqual(hint(in: window)?.contains("Sign in"), true, hint(in: window) ?? "nil")
        try XCTUnwrap(try browser.selectedTab).load(fixtureURL("/askfx/pm"))
        outcome = try await second.value
        XCTAssertEqual(outcome, .sent)
        await settleSends(expecting: 1)
        XCTAssertEqual(sentQuestions(), ["how do I start a garden?"])

        // A human check that clears: the card says to finish it, then it is sent.
        fixtureServer.clearRequests()
        let third = Task { @MainActor in try await self.ask(self.destination("/askfx/check", mode: .fill), timeout: 25) }
        _ = await waitUntil(timeout: 8) { (try? self.browser.askCopyCard) != nil }
        XCTAssertEqual(hint(in: window)?.contains("Finish the check"), true, hint(in: window) ?? "nil")
        outcome = try await third.value
        XCTAssertEqual(outcome, .sent)
        XCTAssertEqual(sentQuestions().count, 1)

        // Closing the card while waiting stops it: nothing is sent when the chat shows up later.
        fixtureServer.clearRequests()
        let fourth = Task { @MainActor in try await self.ask(self.destination("/askfx/login", mode: .fill), timeout: 10) }
        _ = await waitUntil(timeout: 8) { (try? self.browser.askCopyCard) != nil }
        let close = try XCTUnwrap(driver.findView(identifier: "aere.askAICopyClose", in: window) as? NSButton)
        close.performClick(nil)
        outcome = try await fourth.value
        XCTAssertEqual(outcome, .cancelled)
        try XCTUnwrap(try browser.selectedTab).load(fixtureURL("/askfx/textarea"))
        // Kept: a cancelled auto-submit that wrongly went on would act on the new page at no set time.
        try? await Task.sleep(for: .seconds(2))
        XCTAssertEqual(sentQuestions(), [], "Closed: nothing is sent afterwards")
    }

    /// A dialog over the page (a terms dialog, signed out) hides the prefilled box: the question sitting in that hidden
    /// box never reads as sent, nothing is clicked behind the dialog, the card says to close it, and once the user has
    /// closed it the question is sent once.
    func testDialogOverTheBoxWaitsThenSends() async throws {
        let window = start()
        let question = "what is a cold frame?"
        let encoded = question.addingPercentEncoding(withAllowedCharacters: .alphanumerics)!
        let before = AskAutoSubmitter.log.count
        let pending = Task { @MainActor in try await self.ask(self.destination("/askfx/modal?q=\(encoded)", mode: .prefill, question: question), timeout: 25) }
        let waiting = await waitUntil(timeout: 8) { (try? self.browser.askCopyCard) != nil }
        XCTAssertTrue(waiting, "The card shows while the dialog is open")
        XCTAssertEqual(hint(in: window)?.contains("what's open on the page"), true, hint(in: window) ?? "nil")
        // Kept: the dialog must stay up for a while for "still waiting" to mean something.
        try? await Task.sleep(for: .seconds(1))
        XCTAssertEqual(AskAutoSubmitter.log.count, before, "Still waiting: it didn't end as sent behind the dialog")
        XCTAssertEqual(sentQuestions(), [], "Nothing is sent, or read as sent, behind the dialog")
        let tab = try XCTUnwrap(try browser.selectedTab)
        _ = try await js("document.getElementById('accept').click(); 0", in: tab)
        let outcome = try await pending.value
        XCTAssertEqual(outcome, .sent)
        await settleSends(expecting: 1)
        XCTAssertEqual(sentQuestions(), [question], "Sent once, after the dialog closed")
        XCTAssertNil(try browser.askCopyCard, "The card goes once it is sent")
    }

    /// The page can't steer it: the question goes in as an argument in Aere's own world (a page that defines globals or
    /// overrides execCommand in its world changes nothing), it only ever acts on the plan's hosts, and closing the tab
    /// ends it.
    func testHostileOrClosedPagesAreSafe() async throws {
        start()
        fixtureServer.registerRoute("/askfx/hostile") { _ in
            .html(Self.chatPage("textarea").replacingOccurrences(of: "<script>", with: """
                <script>window.question = 'hijacked'; window.hosts = ['evil.example']; document.execCommand = () => false;
                HTMLTextAreaElement.prototype.select = function () { this.value = 'hijacked'; };</script><script>
                """))
        }
        let question = "'); alert(1); ('\\u0000 ${x} </script>"
        var outcome = try await ask(destination("/askfx/hostile", mode: .fill, question: question))
        XCTAssertEqual(outcome, .sent)
        await settleSends(expecting: 1)
        XCTAssertEqual(sentQuestions(), [question], "Exactly the question, never the page's globals")

        // A plan for another host never touches the page.
        fixtureServer.clearRequests()
        let other = AskAIDestination(providerName: "Fixture AI", url: fixtureURL("/askfx/textarea"), question: "x", needsPaste: true,
                                     submit: AskSubmitPlan(mode: .fill, hosts: ["chat.example"]))
        let browser = try browser
        browser.askAI(other)
        // Kept: a plan for another host never acts, so there is no end to wait for.
        try? await Task.sleep(for: .seconds(2))
        XCTAssertEqual(sentQuestions(), [])
        browser.askSubmitter?.cancel()

        // Closing the tab ends it.
        fixtureServer.registerRoute("/askfx/never") { _ in .html("<title>Never</title><p>no box</p>") }
        let before = AskAutoSubmitter.log.count
        browser.askAI(destination("/askfx/never", mode: .fill))
        // Kept: the auto-submit must be running when the tab closes.
        try? await Task.sleep(for: .milliseconds(500))
        try XCTUnwrap(browser.selectedTab).close()
        _ = await waitUntil(timeout: 5) { AskAutoSubmitter.log.count > before }
        outcome = AskAutoSubmitter.log.last?.outcome
        XCTAssertEqual(outcome, .cancelled)
    }

    /// The whole path from the Command Bar row (custom address, watch mode): picking the row loads the page with the
    /// question in the address, and Aere presses send on the box the page filled. Built-in providers carry a plan for
    /// their own hosts; a long question goes in by typing, a cut one never auto-sends.
    func testCommandBarRowAndProviderPlans() async throws {
        let window = start()
        XCTAssertNil(AereSettings.shared.setAskCustomTemplate(fixtureServer.primaryBaseURL.absoluteString + "/askfx/prefill?q=%s"))
        AereSettings.shared.setAskProvider(.custom)
        _ = try await commandBarRows(for: "best soil for tomatoes", window: window)
        let browser = try browser
        let index = try XCTUnwrap(browser.commandBar.suggestions.firstIndex { $0.kind == .askAI })
        while browser.commandBar.selectedIndex < index { try commandBarCommand(#selector(NSResponder.moveDown(_:))) }
        let before = AskAutoSubmitter.log.count
        try commandBarCommand(#selector(NSResponder.insertNewline(_:)))
        _ = await waitUntil(timeout: 15) { AskAutoSubmitter.log.count > before }
        XCTAssertEqual(AskAutoSubmitter.log.last?.outcome, .sent)
        await settleSends(expecting: 1)
        XCTAssertEqual(sentQuestions(), ["best soil for tomatoes"])

        for provider in AskProvider.allCases where provider != .none && provider != .custom {
            let short = try XCTUnwrap(AskAI.destination(for: "a b", provider: provider, customTemplate: ""))
            let plan = try XCTUnwrap(short.submit, "\(provider) has a plan")
            XCTAssertTrue(plan.allows(host: short.url.host()), "\(provider): the plan covers the page it opens")
            XCTAssertFalse(plan.allows(host: "evil.example"))
            XCTAssertFalse(plan.allows(host: "not\(plan.hosts[0])"), "Suffix match is on a dot boundary")
            XCTAssertEqual(plan.mode == .fill, short.url.query == nil, "\(provider): fill exactly when the address has no question")
            let long = try XCTUnwrap(AskAI.destination(for: String(repeating: "été ", count: 400), provider: provider, customTemplate: ""))
            XCTAssertEqual(long.submit?.mode, .fill, "\(provider): too long for an address, so Aere types it")
            let cut = try XCTUnwrap(AskAI.destination(for: String(repeating: "x", count: 2500), provider: provider, customTemplate: ""))
            XCTAssertNil(cut.submit, "\(provider): a shortened question is never sent as if whole")
        }
        let custom = AskAI.destination(for: "a", provider: .custom, customTemplate: "https://ask.example.com/chat?q=%s")
        XCTAssertEqual(custom?.submit?.mode, .watch)
        XCTAssertEqual(custom?.submit?.hosts, ["ask.example.com"])
        let customLong = AskAI.destination(for: String(repeating: "word ", count: 900), provider: .custom,
                                           customTemplate: "https://ask.example.com/chat?q=%s")
        XCTAssertNil(customLong?.submit, "Aere never types into a custom site")
    }

    // MARK: Review round (never twice, never a sign-in form, never a custom site)

    /// Real-world timing: the box clears at once but the bubble and address come a second later; an address that
    /// sends after a longer check than the hold; a search page whose box keeps the query; an editor that rewrites the
    /// text as it goes. Each ends sent with exactly one send.
    func testSlowPagesAndRewritingEditorsNeverSendTwice() async throws {
        start()
        var outcome = try await ask(destination("/askfx/slowsend", mode: .fill))
        XCTAssertEqual(outcome, .sent)
        await settleSends(expecting: 1)
        XCTAssertEqual(sentQuestions(), ["how do I start a garden?"], "The slow bubble is not read as a dropped send")

        let question = "what is a cold frame?"
        let encoded = question.addingPercentEncoding(withAllowedCharacters: .alphanumerics)!
        fixtureServer.clearRequests()
        outcome = try await ask(destination("/askfx/lateautosend?q=\(encoded)", mode: .watch, question: question))
        XCTAssertEqual(outcome, .sent)
        await settleSends(expecting: 1)
        XCTAssertEqual(sentQuestions(), [question], "An address that sends after 1.5 s is not sent again")

        fixtureServer.clearRequests()
        outcome = try await ask(destination("/askfx/keepsquery?q=\(encoded)", mode: .watch, question: question))
        XCTAssertEqual(outcome, .sent, "The results show the question: the address did it")
        await settleSends(expecting: 0)
        XCTAssertEqual(sentQuestions(), [], "A box that keeps the query is never resubmitted")

        fixtureServer.clearRequests()
        let quoted = "what's a cold frame's best spot?"
        outcome = try await ask(destination("/askfx/smart", mode: .fill, question: quoted))
        XCTAssertEqual(outcome, .sent, "Text the editor rewrote is still Aere's own, not someone's draft")
        await settleSends(expecting: 1)
        XCTAssertEqual(sentQuestions(), [quoted.replacingOccurrences(of: "'", with: "\u{2019}")], "One copy, sent once")
    }

    /// A sign-in form next to a chat box (a modal with a plain text email field) is never typed into or submitted: Aere
    /// waits, and sends once the form is gone. A custom site is never typed into, even after a sign-in. Esc on the page
    /// while waiting goes to the page, not the card. Going somewhere unrelated stops it; closing the tab while waiting
    /// leaves the plain copy card, never "Aere sends your question after".
    func testSignInFormsCustomSitesEscAndLeaving() async throws {
        let window = start()
        let pending = Task { @MainActor in try await self.ask(self.destination("/askfx/signinmodal", mode: .fill), timeout: 25) }
        _ = await waitUntil(timeout: 8) { (try? self.browser.askCopyCard) != nil }
        XCTAssertEqual(hint(in: window)?.contains("Sign in"), true, hint(in: window) ?? "nil")
        let tab = try XCTUnwrap(try browser.selectedTab)
        // Kept: the sign-in field must stay untouched for a while for the check to mean something.
        try? await Task.sleep(for: .seconds(1))
        let email = try await jsString("document.querySelector('#modal input').value", in: tab)
        XCTAssertEqual(email, "", "The sign-in field is never typed into")
        XCTAssertEqual(fixtureServer.requestCount(matchingPath: "/askfx/modal-submit"), 0, "Nor submitted")
        // Esc while waiting: the card and the wait stay.
        driver.pressKey("\u{1b}", keyCode: 53, in: window)
        XCTAssertNotNil(try browser.askCopyCard, "Esc goes to the page while Aere waits")
        XCTAssertEqual(try browser.askSubmitter?.isWaitingForUser, true)
        _ = try await js("document.getElementById('modal').remove(); 0", in: tab)
        var outcome = try await pending.value
        XCTAssertEqual(outcome, .sent)
        XCTAssertEqual(sentQuestions(), ["how do I start a garden?"])

        // Custom site (mayType false): after a sign-in, an empty box stays empty.
        fixtureServer.clearRequests()
        let custom = AskAIDestination(providerName: "Custom", url: fixtureURL("/askfx/login"), question: "custom q", needsPaste: false,
                                      submit: AskSubmitPlan(mode: .watch, hosts: ["127.0.0.1"], mayType: false))
        let browser = try browser
        browser.askAI(custom)
        _ = await waitUntil(timeout: 8) { browser.askSubmitter?.isWaitingForUser == true }
        try XCTUnwrap(browser.selectedTab).load(fixtureURL("/askfx/textarea"))
        // Kept: Aere never types into a custom site, so there is no end to wait for.
        try? await Task.sleep(for: .seconds(3))
        let typed = try await jsString("document.querySelector('textarea').value", in: try XCTUnwrap(browser.selectedTab))
        XCTAssertEqual(typed, "", "Aere never types into a custom site")
        XCTAssertEqual(sentQuestions(), [])
        browser.dismissAskCopyCard()

        // Going somewhere unrelated while waiting stops it.
        let before = AskAutoSubmitter.log.count
        browser.askAI(destination("/askfx/login", mode: .fill))
        _ = await waitUntil(timeout: 8) { browser.askSubmitter?.isWaitingForUser == true }
        try XCTUnwrap(browser.selectedTab).load(fixtureURL("/askfx/elsewhere", secondary: true))
        _ = await waitUntil(timeout: 8) { AskAutoSubmitter.log.count > before }
        outcome = AskAutoSubmitter.log.last?.outcome
        XCTAssertEqual(outcome, .cancelled, "The user went elsewhere")
        XCTAssertFalse(hint(in: window)?.contains("sends your question after") ?? false, "No promise left on screen")

        // Closing the tab while waiting: the plain copy card, not the waiting one.
        browser.askAI(destination("/askfx/login", mode: .fill))
        _ = await waitUntil(timeout: 8) { browser.askSubmitter?.isWaitingForUser == true }
        try XCTUnwrap(browser.selectedTab).close()
        _ = await waitUntil(timeout: 8) { browser.askSubmitter == nil }
        XCTAssertNotNil(browser.askCopyCard)
        XCTAssertEqual(hint(in: window), "Paste it into the box on the page.")
        XCTAssertEqual(sentQuestions(), [])
    }
}
