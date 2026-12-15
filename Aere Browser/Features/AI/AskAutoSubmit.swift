//
//  AskAutoSubmit.swift
//  Aere Browser
//
//  (Ask auto-submit, 2026-12-13) After "Ask <provider>" opens the provider's page in a new tab, Aere puts the question
//  in the provider's message box and sends it, as if the user had typed it and pressed Return. It is the user's own
//  pick, on the provider's own site, in the user's own session (signed in or not); Aere never gets past a sign-in page
//  or a human check: it waits for the user to finish them, then sends.
//
//  How (per tick, every `Timing.interval`, until `Timing.deadline`):
//    - Native code checks the tab is still on one of the provider's hosts (`AskSubmitPlan.hosts`). On a sign-in host
//      (`AskSubmitPlan.isSignInPage`) it waits, showing the card ("Sign in…, Aere sends it after"), for up to
//      `Timing.signInWait`; anywhere else the user went somewhere else and it stops (`cancelled`).
//    - `AskAutoSubmitter.stepScript` runs in Aere's isolated script world (the page can't see or change it; the question
//      is passed as an argument, never spliced into source). It finds the message box (the provider's selectors, then
//      a generic search: visible textarea / contenteditable / role=textbox, ProseMirror, Lexical, Quill), checks the
//      page is still on an allowed host, and does ONE step: fill (execCommand insertText, which every editor framework
//      handles; the native value setter + input event for a plain textarea; a synthetic paste as a last resort), press
//      the send button (provider selectors, then a nearby enabled submit/send button), or Return in the box when no
//      button is found. Then it verifies: the question left the box AND (the address moved to a conversation OR the
//      question shows on the page outside the box).
//    - Never twice: once a send was attempted Aere only verifies (any sign it was sent wins, whatever the box holds),
//      presses Return/send again (at most `maxSendTries` in all) only while the question still sits in the box, waits
//      `verifyWindow` before deciding a send was dropped, and treats a step that timed out after it may have pressed
//      send as a send. A question the address put in the box sits there first (`holdGrace`, `watchHoldGrace`) in case
//      the page sends it itself. A box holding OTHER text (a draft the site restored, something the user typed) is
//      never overwritten: Aere stops and shows the copy card. A sign-in form (password, email, one-time-code field,
//      or a /login-style path) is never typed into, even when a chat box is on the same page; nor a custom site.
//    - Modes: `.watch` (the address sends it, e.g. Perplexity's search: Aere only presses send if the question is still
//      sitting in the box), `.prefill` (the address fills the box: Aere presses send; if the box stays empty after a
//      grace period it fills it itself), `.fill` (Aere fills and sends).
//    - A dialog over the page that hides the box with aria-hidden / inert around it (e.g. a terms dialog) is a wait
//      like a sign-in: Aere doesn't click behind it, and sends once the user has closed it. (A plain z-index overlay
//      without those attributes isn't detected.)
//    - Anything that fails (no box, the editor refuses the text, no way to send, deadline) ends with the existing copy
//      card, worded for what happened ("It's in the box on the page. Press Return to send." when the text is there).
//

import AppKit
import Foundation

/// How a provider's page takes the question; part of `AskAIDestination`.
nonisolated struct AskSubmitPlan: Equatable, Sendable {
    enum Mode: String, Sendable {
        /// The address both fills the box and sends: Aere only presses send if the question is still sitting in the box.
        case watch
        /// The address fills the box; Aere presses send (and fills the box itself if it stays empty).
        case prefill
        /// The address has no question; Aere fills the box and sends.
        case fill
    }

    var mode: Mode
    /// The page must be on one of these hosts (or a subdomain) for Aere to touch it.
    var hosts: [String]
    /// The provider's own message box selectors, tried first (a generic search follows).
    var composerSelectors: [String] = []
    /// The provider's own send button selectors, tried first (a generic search follows).
    var sendSelectors: [String] = []
    /// Aere may type the question itself (after a sign-in, or when the box stays empty). False for a custom address:
    /// Aere never types into an arbitrary site.
    var mayType = true

    func allows(host: String?) -> Bool {
        guard let host = host?.lowercased(), !host.isEmpty else { return false }
        return hosts.contains { host == $0 || host.hasSuffix("." + $0) }
    }

    /// Shared sign-in hosts the built-in providers use (Google, Microsoft, Apple, OpenAI, Mistral…).
    static let commonSignInHosts = ["accounts.google.com", "login.live.com", "login.microsoftonline.com", "login.microsoft.com",
                                    "account.microsoft.com", "appleid.apple.com", "auth.openai.com", "auth0.openai.com",
                                    "auth.mistral.ai", "github.com"]

    /// A page off the provider's hosts that is a sign-in step (Aere waits there), not the user going elsewhere.
    func isSignInPage(_ url: URL?) -> Bool {
        guard let url, let host = url.host(percentEncoded: false)?.lowercased() else { return false }
        if allows(host: host) { return false }
        let known = Self.commonSignInHosts
        if host == "github.com" { return url.path.hasPrefix("/login") || url.path.hasPrefix("/session") }
        if known.contains(where: { host == $0 || host.hasSuffix("." + $0) }) { return true }
        if let first = host.split(separator: ".").first,
           ["auth", "login", "accounts", "account", "signin", "sso", "id", "identity"].contains(String(first)) { return true }
        return url.path.range(of: #"(^|/)(login|log-in|signin|sign-in|oauth2?|sso|authorize)(/|$)"#, options: [.regularExpression, .caseInsensitive]) != nil
    }
}

/// How an auto-submit ended (tests read `AskAutoSubmitter.log`).
nonisolated enum AskSubmitOutcome: Equatable, Sendable {
    /// The question was sent.
    case sent
    /// The question is in the box but Aere couldn't send it.
    case filledNotSent
    /// The page has no usable message box, or the editor refused the text.
    case noComposer
    /// The box already held other text (a restored draft, the user's typing): left alone.
    case composerBusy
    /// Still on a sign-in page / human check when Aere gave up waiting.
    case signedOut
    /// The tab was closed, the card closed, or the user took the tab somewhere else.
    case cancelled
    /// Nothing showed whether it was sent (watch mode's address, or the box vanished after a send); nothing more done.
    case unknown
}

@MainActor
final class AskAutoSubmitter {
    struct Timing {
        var interval: TimeInterval = 0.4
        /// From opening the tab to giving up when no sign-in page is involved.
        var deadline: TimeInterval = 30
        /// (prefill) How long an empty box is given to receive the address' question before Aere fills it itself.
        var prefillGrace: TimeInterval = 4
        /// (prefill) How long a question the address put in the box sits there before Aere presses send.
        var holdGrace: TimeInterval = 1.5
        /// (watch) The same for an address that sends by itself (ChatGPT signed out runs a check before it sends).
        var watchHoldGrace: TimeInterval = 5
        /// After a send attempt, how long to wait for a sign before pressing Return / send again, or deciding the page
        /// dropped the text.
        var verifyWindow: TimeInterval = 4
        /// A page with no box but a "Sign in" button counts as a sign-in wall only after this long (boxes load late).
        var signInWallAfter: TimeInterval = 8
        /// How long Aere keeps waiting while the user signs in or finishes a human check.
        var signInWait: TimeInterval = 300
        /// One script call's deadline (a hung page never answers `callAsyncJavaScript`).
        var callDeadline: TimeInterval = 3
        /// Send / Return presses in all, ever.
        var maxSendTries = 3
    }

    static var timing = Timing()
    /// Finished auto-submits, newest last, at most 50 (tests read it; it never holds the question).
    private(set) static var log: [(provider: String, outcome: AskSubmitOutcome)] = []
    static func resetLog() { log.removeAll() }

    let destination: AskAIDestination
    let plan: AskSubmitPlan
    private weak var tab: WebKitTab?
    private var task: Task<Void, Never>?
    private(set) var outcome: AskSubmitOutcome?
    /// True while Aere waits for the user (sign-in, human check, a dialog over the box).
    private(set) var isWaitingForUser = false
    /// Called on the main actor when waiting for the user starts, and when the job ends.
    var onWaitingForUser: ((String) -> Void)?
    var onFinish: ((AskSubmitOutcome) -> Void)?

    /// Names this run's steps in the page, so a step that ran late (after `call` gave up on it) is still seen by the
    /// next one and the question is never sent twice.
    private let job = UUID().uuidString

    init(destination: AskAIDestination, plan: AskSubmitPlan, tab: WebKitTab) {
        self.destination = destination
        self.plan = plan
        self.tab = tab
    }

    func start() {
        task?.cancel()
        task = Task { @MainActor [weak self] in
            await self?.run()
        }
    }

    func cancel() {
        task?.cancel()
        task = nil
        finish(.cancelled)
    }

    private func finish(_ result: AskSubmitOutcome) {
        guard outcome == nil else { return }
        outcome = result
        isWaitingForUser = false
        Self.log.append((destination.providerName, result))
        if Self.log.count > 50 { Self.log.removeFirst(Self.log.count - 50) }
        onFinish?(result)
    }

    private enum Phase { case start, verify }

    /// The address still carries the question (a sign-in sent the user back to it): the page fills it again itself.
    private func addressCarriesQuestion(_ url: URL?) -> Bool {
        guard let url, let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems else { return false }
        let question = destination.question
        // A cut-short copy counts only when it is long enough to be the question, not a stray `?hl=en` or `?ref=w`.
        return items.contains { ($0.value ?? "") == question || ($0.value.map { $0.count >= 16 && question.hasPrefix($0) } ?? false) }
    }

    private func run() async {
        let timing = Self.timing
        let opened = Date()
        var deadline = opened.addingTimeInterval(timing.deadline)
        var phase = Phase.start
        var firstComposer: Date?
        var holdingSince: Date?
        var noSendSince: Date?
        var sendAttempt: Date?
        var sendTries = 0
        var fillTries = 0
        var refills = 0
        var weFilled = false
        // The address put the question in the box and Aere saw it there (if it then leaves without Aere acting, the
        // page sent it).
        var sawHolding = false
        // After a real sign-in (another host, or a sign-in page on this one) the address' question may be gone.
        var cameBack = false
        var lastState = ""
        // Where the page was when Aere pressed send, how often the question showed outside any box before Aere first
        // acted, and the very first time Aere looked: "sent" means the address moved on, the question showed up more
        // often, or the page is answering (a sidebar that lists an older identical question doesn't count).
        var basePath: String?
        var baseCount = 0
        var initialCount: Int?
        let openedPath = destination.url.path.isEmpty ? "/" : destination.url.path

        // A wait for the person (sign-in, check, dialog) starts a new round: a send from before it is not replayed.
        var waitRounds = 0

        func startWaiting(_ hint: String, signIn: Bool) {
            phase = .start
            sendAttempt = nil
            holdingSince = nil
            firstComposer = nil
            weFilled = false
            if signIn { cameBack = true }
            guard !isWaitingForUser else { return }
            waitRounds += 1
            isWaitingForUser = true
            deadline = Date().addingTimeInterval(timing.signInWait)
            onWaitingForUser?(hint)
        }
        let signInHint = "Sign in to \(destination.providerName). Aere sends your question after."

        while !Task.isCancelled, outcome == nil {
            guard let tab, !tab.isClosed else { return finish(.cancelled) }
            let now = Date()
            if now >= deadline {
                switch lastState {
                case "login", "challenge", "offsite", "maybeLogin", "blocked": return finish(.signedOut)
                case "busy": return finish(.composerBusy)
                case "filled", "holding", "noSend", "stillThere": return finish(.filledNotSent)
                default:
                    // After a send the box went away (a sign-up prompt, a new page): most likely sent; no card.
                    if phase == .verify { return finish(.unknown) }
                    return finish(plan.mode == .watch && !cameBack ? .unknown : .noComposer)
                }
            }
            // A tab the browser put to sleep in the background: pause, don't give up (the deadline still applies).
            guard tab.isLoaded else {
                try? await Task.sleep(for: .seconds(max(timing.interval, 1)))
                continue
            }
            // Off the provider's hosts: never touch the page.
            let url = tab.state.url
            if !plan.allows(host: url?.host(percentEncoded: false)) {
                let settled = url != nil && (!tab.state.isLoading || now.timeIntervalSince(opened) > 3)
                if settled {
                    if plan.isSignInPage(url) {
                        // Right after a send, the provider itself went to its sign-in host: it took the question and
                        // keeps it for after sign-in. Never fill it again.
                        if phase == .verify { return finish(.sent) }
                        lastState = "offsite"
                        startWaiting(signInHint, signIn: true)
                    } else if url?.scheme == "http" || url?.scheme == "https" {
                        // The user took the tab somewhere else.
                        return finish(.cancelled)
                    }
                }
                try? await Task.sleep(for: .seconds(isWaitingForUser ? max(timing.interval, 1) : timing.interval))
                continue
            }
            let mayType = plan.mayType
            let typesNow = mayType && (plan.mode == .fill || (cameBack && !addressCarriesQuestion(url)))
            let allowFill = typesNow
                || (mayType && plan.mode == .prefill && firstComposer.map { now.timeIntervalSince($0) >= timing.prefillGrace } == true)
            let hold = plan.mode == .watch ? timing.watchHoldGrace : timing.holdGrace
            let allowSend = typesNow || weFilled || holdingSince.map { now.timeIntervalSince($0) >= hold } == true
            let sinceSend = sendAttempt.map { now.timeIntervalSince($0) } ?? 0
            let pressAgain = phase == .verify && sinceSend >= timing.verifyWindow && sendTries < timing.maxSendTries
            // A send button that stays disabled with the question in the box: try Return instead.
            let stuck = noSendSince.map { now.timeIntervalSince($0) >= timing.verifyWindow / 2 } == true
            let arguments: [String: Any] = [
                "question": destination.question,
                // A refill after "lost", or a wait for the person, is a new round: it may send again.
                "mark": "\(job):\(refills):\(waitRounds)",
                "phase": phase == .start ? "start" : "verify",
                "allowFill": allowFill,
                "allowSend": allowSend,
                // Only an address that sends by itself could have sent it, and only before Aere tried (a signed-in sidebar
                // that later lists an older identical question must not read as sent in prefill / fill).
                "mayBeSent": (plan.mode == .watch || sawHolding) && sendTries == 0 && refills == 0,
                // An address that sends by itself: the question anywhere on the page means it went.
                "watch": plan.mode == .watch,
                "pressAgain": pressAgain,
                "useEnter": (pressAgain && sendTries % 2 == 1) || stuck,
                "dropped": phase == .verify && sinceSend >= timing.verifyWindow,
                "weFilled": weFilled,
                "basePath": basePath ?? "",
                "openedPath": openedPath,
                "baseCount": baseCount,
                "initialCount": initialCount ?? 0,
                // (Perf 2026-12-15) When the page's count is read below (the script skips the whole-page read otherwise).
                "countFirst": initialCount == nil,
                "countBase": phase == .start && sendTries == 0 && refills == 0,
                "hosts": plan.hosts,
                "composerSelectors": plan.composerSelectors,
                "sendSelectors": plan.sendSelectors,
            ]
            let raw = await Self.call(tab, arguments: arguments, deadline: timing.callDeadline) as? [String: Any]
            guard !Task.isCancelled, outcome == nil else { return }
            guard let raw else {
                // No answer in time. If this step may have pressed send, count it as a send: only verify from here.
                if phase == .start, allowSend, ["filled", "holding", "noSend"].contains(lastState) {
                    phase = .verify
                    sendAttempt = now
                    sendTries += 1
                }
                try? await Task.sleep(for: .seconds(timing.interval))
                continue
            }
            let state = raw["s"] as? String ?? "wait"
            let path = raw["path"] as? String
            let count = (raw["count"] as? NSNumber)?.intValue ?? 0
            let hasComposer = (raw["composer"] as? Bool) == true
            lastState = state
            if initialCount == nil, state != "offsite" { initialCount = count }
            if hasComposer {
                if firstComposer == nil { firstComposer = now }
                if phase == .start, sendTries == 0, refills == 0 { baseCount = count }
            }
            if state == "noSend" { noSendSince = noSendSince ?? now } else { noSendSince = nil }
            if state == "holding" { sawHolding = true }
            if state == "holding" { holdingSince = holdingSince ?? now } else if state != "noSend" { holdingSince = nil }
            switch state {
            case "sent":
                return finish(.sent)
            case "login":
                startWaiting(signInHint, signIn: true)
            case "challenge":
                startWaiting("Finish the check on the page. Aere sends your question after.", signIn: false)
            case "blocked":
                // A dialog over the page hides the box (Mistral's terms dialog signed out): never click behind it.
                startWaiting("Close or finish what's open on the page. Aere sends your question after.", signIn: false)
            case "maybeLogin":
                // No box, only a "Sign in" button (Copilot signed out): a sign-in wall once the page had time to load.
                if now.timeIntervalSince(opened) >= timing.signInWallAfter { startWaiting(signInHint, signIn: true) }
            case "busy":
                return finish(.composerBusy)
            case "filled":
                fillTries = 0
                weFilled = true
            case "fillFailed":
                fillTries += 1
                if fillTries >= 3 { return finish(.noComposer) }
            case "clicked", "entered":
                phase = .verify
                sendAttempt = now
                sendTries += 1
                if let path { basePath = path }
                // Back from a sign-in wait: give the send a normal window, not five minutes.
                if isWaitingForUser {
                    isWaitingForUser = false
                    deadline = min(deadline, now.addingTimeInterval(timing.deadline))
                }
            case "stillThere":
                if phase == .verify, sendTries >= timing.maxSendTries, sinceSend >= timing.verifyWindow {
                    return finish(.filledNotSent)
                }
            case "lost":
                // The box emptied a whole verify window ago and nothing shows it was sent: the page dropped the text.
                // Fill it again once (only where Aere may type); after that, say so.
                guard mayType, refills == 0 else { return finish(.noComposer) }
                refills += 1
                phase = .start
                sendAttempt = nil
                weFilled = false
            default:
                break
            }
            try? await Task.sleep(for: .seconds(isWaitingForUser ? max(timing.interval, 1) : timing.interval))
        }
    }

    private final class Once { var done = false }

    private static func call(_ tab: WebKitTab, arguments: [String: Any], deadline: TimeInterval) async -> Any? {
        let once = Once()
        return await withCheckedContinuation { (continuation: CheckedContinuation<Any?, Never>) in
            tab.callInAereWorld(stepScript, arguments: arguments) { value in
                guard !once.done else { return }
                once.done = true
                continuation.resume(returning: value)
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + deadline) {
                MainActor.assumeIsolated {
                    guard !once.done else { return }
                    once.done = true
                    continuation.resume(returning: nil)
                }
            }
        }
    }

    /// One step (see the file header). Returns `{s: state, path, count, composer}`.
    static let stepScript = """
        const here = location.pathname;
        const host = location.hostname.toLowerCase();
        if (!hosts.some(h => host === h || host.endsWith("." + h))) return {s: "offsite", path: here};
        // A send from an earlier step of this round that Aere never heard about (the call timed out but still ran):
        // report it again instead of filling and sending a second time.
        const sentBefore = globalThis.__aereAskSent;
        if (phase === "start" && sentBefore && sentBefore.mark === mark) return {s: sentBefore.s, path: sentBefore.path, count: 0, composer: false};
        const norm = (s) => (s || "").replace(/[\\u00a0\\s]+/g, " ").trim();
        const q = norm(question);
        const needle = q.slice(0, 80);
        const visible = (el) => {
            const r = el.getBoundingClientRect();
            if (r.width < 4 || r.height < 4) return false;
            const cs = getComputedStyle(el);
            if (cs.visibility === "hidden" || cs.display === "none" || Number(cs.opacity) === 0) return false;
            return !el.closest('[aria-hidden="true"],[inert],[hidden]');
        };
        const isField = (el) => el instanceof HTMLTextAreaElement || el instanceof HTMLInputElement;
        const editable = (el) => isField(el) ? !el.disabled && !el.readOnly : el.isContentEditable;
        const textOf = (el) => isField(el) ? el.value : (el.innerText || el.textContent || "");
        const query = (sel) => { try { return Array.from(document.querySelectorAll(sel)); } catch (e) { return []; } };
        const outermost = (el) => {
            let top = el;
            for (let p = el.parentElement; p; p = p.parentElement) if (p.isContentEditable) top = p;
            return top;
        };
        const words = /ask|message|prompt|chat|question|anything|reply|write/i;
        const credential = (el) => {
            if (!(el instanceof HTMLInputElement)) return false;
            if (/^(password|email|tel)$/i.test(el.type)) return true;
            return /mail|pass|user|login|otp|one-time|code|phone|account/i.test([el.name, el.id, el.autocomplete,
                el.getAttribute("placeholder"), el.getAttribute("aria-label")].join(" "));
        };
        const findComposer = () => {
            for (const sel of composerSelectors) {
                for (const el of query(sel)) {
                    const box = el.isContentEditable ? outermost(el) : el;
                    if (visible(box) && editable(box) && !credential(box)) return box;
                }
            }
            const seen = new Set();
            let best = null, bestScore = -1;
            for (const raw of query('textarea, [contenteditable="true"], [contenteditable=""], [contenteditable="plaintext-only"], [role="textbox"], input[type="text"], input[type="search"], input:not([type])')) {
                const el = raw.isContentEditable ? outermost(raw) : raw;
                if (seen.has(el)) continue;
                seen.add(el);
                if (!visible(el) || !editable(el) || credential(el)) continue;
                if (!isField(el) && !el.isContentEditable) continue;
                const inner = el.querySelector ? el.querySelector("[data-placeholder]") : null;
                const label = [el.getAttribute("placeholder"), el.getAttribute("aria-label"), el.getAttribute("data-placeholder"),
                               el.getAttribute("aria-placeholder"), inner ? inner.getAttribute("data-placeholder") : "",
                               el.id, String(el.className || "")].join(" ");
                // A one-line input only when it says it's for a question (never a stray text field).
                if (el instanceof HTMLInputElement && !words.test(label)) continue;
                const r = el.getBoundingClientRect();
                let score = Math.min(r.width * Math.max(r.height, 20), 400000) / 1000;
                if (words.test(label)) score += 1000;
                if (el instanceof HTMLTextAreaElement || el.isContentEditable) score += 300;
                if (document.activeElement === el || el.contains(document.activeElement)) score += 200;
                if (score > bestScore) { best = el; bestScore = score; }
            }
            return best;
        };
        // A sign-in form or page: never typed into, even with a chat box on the same page.
        const loginPage = () => /(^|[\\/_-])(login|log-in|signin|sign-in|signup|sign-up|oauth|sso|auth)([\\/_.-]|$)/i.test(here)
            || !!query("input").find(el => visible(el) && credential(el));
        const challenge = () => /just a moment|attention required|verify you are human|are you a robot|security check/i.test(document.title)
            || !!query('iframe[src*="challenges.cloudflare.com"], iframe[src*="recaptcha"], iframe[src*="hcaptcha"], #challenge-form, #cf-challenge-running').find(visible);
        const composer = findComposer();
        const inBox = composer ? norm(textOf(composer)) : "";
        const holdsQuestion = !!composer && q.length > 0 && (inBox === q || inBox.includes(q));
        // Aere's own text, as the editor rewrote it (markdown rules, smart quotes): still ours, never "busy".
        const ours = holdsQuestion || (weFilled && inBox.length > 0);
        // How often the question shows on the page outside any message box (a box hidden behind a dialog is still in
        // innerText and must not read as a sent question).
        // (Perf 2026-12-15) Read only when something asks for it, at most once a step: `document.body.innerText` lays out
        // and walks the whole page, every tick, while the provider's page is still loading too. Native code asks for
        // the count only on the first look (`countFirst`) and, before any send, when there is a box (`countBase`);
        // without those arguments it is always read, as before.
        let shownCache = -1;
        const shown = () => shownCache >= 0 ? shownCache : (shownCache = (() => {
            if (!needle) return 0;
            const body = norm(document.body ? document.body.innerText : "");
            let n = body.split(needle).length - 1;
            const boxes = new Set(query('[contenteditable="true"], [contenteditable=""], [contenteditable="plaintext-only"]').map(outermost));
            if (composer && !isField(composer)) boxes.add(composer);
            for (const el of boxes) if (el.getClientRects().length) n -= norm(el.innerText || "").split(needle).length - 1;
            return Math.max(0, n);
        })());
        const reportsCount = typeof countFirst === "undefined" || typeof countBase === "undefined"
            || countFirst === true || (countBase === true && !!composer);
        // Read here, before this step fills or sends anything, when native code uses it (the same moment as before).
        if (reportsCount) shown();
        // The page is writing an answer (a visible Stop button).
        const answering = () => !!query('button, [role="button"]').find(b => visible(b)
            && /^\\s*stop\\b|stop (generating|response|streaming)/i.test([b.getAttribute("aria-label"), b.getAttribute("data-testid"), b.getAttribute("title"), (b.innerText || "").slice(0, 30)].join(" ")));
        // A box on screen but hidden from the user by a dialog over the page (aria-hidden / inert around it).
        const behindDialog = () => query('textarea, [contenteditable="true"], [contenteditable=""], [contenteditable="plaintext-only"]').some(el => {
            const r = el.getBoundingClientRect();
            return r.width >= 4 && r.height >= 4 && editable(el) && !!el.closest('[aria-hidden="true"],[inert]');
        });
        const out = (s) => {
            // Remember a send in this document: a step that answered too late for Aere still sent it.
            if (s === "clicked" || s === "entered") globalThis.__aereAskSent = {mark, s, path: here};
            return {s, path: here, count: reportsCount ? shown() : 0, composer: !!composer};
        };
        const strip = (p) => p.replace(/\\/+$/, "") || "/";
        const movedFrom = (p) => p !== "" && strip(here) !== strip(p);

        if (challenge()) return out("challenge");
        if (phase === "verify") {
            // Any sign it was sent wins, whatever the box holds (a search box keeps the query; a provider can put the
            // text back after a hiccup).
            if (movedFrom(basePath) || shown() > baseCount || answering()) return out("sent");
            if (!ours) {
                // The provider took it and asks for a sign-in first (it keeps the question for after).
                if (loginPage()) return out("sent");
                if (!composer) return out("wait");
                // Empty for a whole verify window with no sign: the page dropped the text.
                return out(dropped ? "lost" : "stillThere");
            }
            if (!pressAgain) return out("stillThere");
        } else {
            // The address sent it (the page shows it more often than when Aere first looked, or is answering).
            if (mayBeSent && (answering() || (shown() > 0 && (watch || shown() > initialCount || movedFrom(openedPath))))) return out("sent");
            if (loginPage()) return out("login");
            if (!composer) {
                if (behindDialog()) return out("blocked");
                const signIn = query('a, button, [role="button"]').find(el => visible(el) && /^\\s*(sign in|log in|sign up|continue with)/i.test(el.innerText || el.getAttribute("aria-label") || ""));
                return out(signIn ? "maybeLogin" : "wait");
            }
            if (!ours) {
                if (inBox.length > 0) return out("busy");
                if (!allowFill) return out("empty");
                composer.focus();
                if (isField(composer)) {
                    composer.select();
                    let ok = false;
                    try { ok = document.execCommand("insertText", false, question); } catch (e) {}
                    if (!ok || norm(composer.value) !== q) {
                        const proto = composer instanceof HTMLTextAreaElement ? HTMLTextAreaElement.prototype : HTMLInputElement.prototype;
                        Object.getOwnPropertyDescriptor(proto, "value").set.call(composer, question);
                        composer.dispatchEvent(new InputEvent("input", {bubbles: true, inputType: "insertText", data: question}));
                        composer.dispatchEvent(new Event("change", {bubbles: true}));
                    }
                    return out(norm(composer.value) === q ? "filled" : "fillFailed");
                }
                const selectAll = () => {
                    const selection = getSelection();
                    const range = document.createRange();
                    range.selectNodeContents(composer);
                    selection.removeAllRanges();
                    selection.addRange(range);
                };
                selectAll();
                let ok = false;
                try { ok = document.execCommand("insertText", false, question); } catch (e) {}
                // The editor took it (perhaps rewriting it: markdown, smart quotes): that's filled. Paste only when
                // nothing went in, over a fresh selection so it never adds a second copy.
                if (!(ok && norm(textOf(composer)).length > 0)) {
                    try {
                        composer.focus();
                        selectAll();
                        const data = new DataTransfer();
                        data.setData("text/plain", question);
                        composer.dispatchEvent(new ClipboardEvent("paste", {clipboardData: data, bubbles: true, cancelable: true}));
                    } catch (e) {}
                }
                return out(norm(textOf(composer)).length > 0 ? "filled" : "fillFailed");
            }
            if (!allowSend) return out("holding");
        }

        // The question is in the box: send it.
        const disabled = (b) => b.disabled || b.getAttribute("aria-disabled") === "true";
        const findSend = () => {
            for (const sel of sendSelectors) {
                for (const el of query(sel)) if (visible(el)) return el;
            }
            const yes = /send|submit|ask|^go$|arrow.?up/i;
            const no = /stop|voice|dictat|speech|mic|attach|upload|file|image|photo|model|tool|plus|add|more|menu|setting|search the web|deep|cancel|close|new chat|login|log in|sign|continue/i;
            let scope = composer.closest("form");
            if (!scope) {
                scope = composer.parentElement;
                for (let i = 0; i < 6 && scope && !scope.querySelector('button, [role="button"]'); i++) scope = scope.parentElement;
                if (scope && scope.parentElement) scope = scope.parentElement;
            }
            if (!scope) return null;
            const buttons = Array.from(scope.querySelectorAll('button, [role="button"], input[type="submit"]')).filter(visible);
            const label = (b) => [b.getAttribute("aria-label"), b.getAttribute("title"), b.getAttribute("data-testid"), b.id,
                                  b.getAttribute("type") === "submit" ? "submit" : "", (b.innerText || "").slice(0, 40)].join(" ");
            const named = buttons.filter(b => yes.test(label(b)) && !no.test(label(b)));
            if (named.length) return named[named.length - 1];
            const submits = buttons.filter(b => b.getAttribute("type") === "submit" && !no.test(label(b)));
            return submits.length ? submits[submits.length - 1] : null;
        };
        const pressReturn = () => {
            composer.focus();
            const init = {key: "Enter", code: "Enter", keyCode: 13, which: 13, charCode: 13, bubbles: true, cancelable: true, composed: true};
            composer.dispatchEvent(new KeyboardEvent("keydown", init));
            composer.dispatchEvent(new KeyboardEvent("keypress", init));
            composer.dispatchEvent(new KeyboardEvent("keyup", init));
        };
        const button = findSend();
        if (useEnter || !button) {
            const form = composer.closest("form");
            if (!button && !useEnter && phase === "start" && form && !form.querySelector("input[type=password], input[type=email]")) {
                try { form.requestSubmit(); return out("clicked"); } catch (e) {}
            }
            pressReturn();
            return out("entered");
        }
        if (disabled(button)) return out("noSend");
        button.click();
        return out("clicked");
        """
}
