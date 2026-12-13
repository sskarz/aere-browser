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
//    - Native code checks the tab is still on one of the provider's hosts (`AskSubmitPlan.hosts`). Elsewhere (a sign-in
//      page, an OAuth host) it waits, showing the card ("Sign in…, Aere sends it after"), for up to `Timing.signInWait`.
//    - `AskAutoSubmit.stepScript` runs in Aere's isolated script world (the page can't see or change it; the question
//      is passed as an argument, never spliced into source). It finds the message box (the provider's selectors, then
//      a generic search: visible textarea / contenteditable / role=textbox, ProseMirror, Lexical, Quill), checks the
//      page is still on an allowed host, and does ONE step: fill (execCommand insertText, which every editor framework
//      handles; the native value setter + input event for a plain textarea; a synthetic paste as a last resort), press
//      the send button (provider selectors, then a nearby enabled submit/send button), or Return in the box when no
//      button is found. Then it verifies: the question left the box AND (the address moved to a conversation OR the
//      question shows on the page outside the box).
//    - Never twice: once a send was attempted Aere only verifies, presses Return/send again while the question is still
//      sitting unsent in the box, and stops at the first sign it was sent. A box holding OTHER text (a draft the site
//      restored, something the user typed) is never overwritten: Aere stops and shows the copy card.
//    - Modes: `.watch` (the address sends it, e.g. Perplexity's search: Aere only presses send if the question is still
//      sitting in the box), `.prefill` (the address fills the box: Aere presses send; if the box stays empty after a
//      grace period it fills it itself), `.fill` (Aere fills and sends).
//    - A dialog over the page that hides the box (aria-hidden / inert around it, e.g. a terms dialog) is a wait like a
//      sign-in: Aere never clicks behind it, and sends once the user has closed it.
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

    func allows(host: String?) -> Bool {
        guard let host = host?.lowercased(), !host.isEmpty else { return false }
        return hosts.contains { host == $0 || host.hasSuffix("." + $0) }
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
    /// The tab was closed, the card closed, or the tab went somewhere else.
    case cancelled
    /// (watch mode) Nothing showed whether the address sent it; nothing more was done.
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
        /// (prefill / watch) How long a question the address put in the box sits there before Aere presses send, in
        /// case the page sends it by itself.
        var holdGrace: TimeInterval = 1.5
        /// After a send attempt, how long to wait for a sign before pressing Return / send again.
        var verifyWindow: TimeInterval = 4
        /// A page with no box but a "Sign in" button counts as a sign-in wall only after this long (boxes load late).
        var signInWallAfter: TimeInterval = 8
        /// How long Aere keeps waiting while the user signs in or finishes a human check.
        var signInWait: TimeInterval = 300
        /// One script call's deadline (a hung page never answers `callAsyncJavaScript`).
        var callDeadline: TimeInterval = 3
    }

    static var timing = Timing()
    /// Every finished auto-submit, newest last (tests only read it; it never holds the question).
    private(set) static var log: [(provider: String, outcome: AskSubmitOutcome)] = []
    static func resetLog() { log.removeAll() }

    let destination: AskAIDestination
    let plan: AskSubmitPlan
    private weak var tab: WebKitTab?
    private var task: Task<Void, Never>?
    private(set) var outcome: AskSubmitOutcome?
    /// Called on the main actor when waiting for the user (sign-in / human check) starts, and when the job ends.
    var onWaitingForUser: ((String) -> Void)?
    var onFinish: ((AskSubmitOutcome) -> Void)?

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
        Self.log.append((destination.providerName, result))
        onFinish?(result)
    }

    private enum Phase { case start, verify }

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
        var lost = 0
        var waitingForUser = false
        // After a sign-in / human check the address' question is gone and nobody else sent it: Aere fills.
        var cameBack = false
        var weFilled = false
        var lastState = ""
        // Where the page was, and how often the question showed on it outside the box, when Aere last looked before
        // acting: "sent" means the address moved on from there or the question showed up more often (a sidebar that
        // lists an older identical question doesn't count).
        var basePath: String?
        var baseCount = 0

        func startWaiting(_ hint: String) {
            basePath = nil
            phase = .start
            sendAttempt = nil
            holdingSince = nil
            firstComposer = nil
            guard !waitingForUser else { return }
            waitingForUser = true
            cameBack = true
            deadline = Date().addingTimeInterval(timing.signInWait)
            onWaitingForUser?(hint)
        }

        while !Task.isCancelled, outcome == nil {
            guard let tab, !tab.isClosed, tab.isLoaded else { return finish(.cancelled) }
            let now = Date()
            if now >= deadline {
                switch lastState {
                case "login", "challenge", "offsite", "maybeLogin", "blocked": return finish(.signedOut)
                case "busy": return finish(.composerBusy)
                case "filled", "holding", "noSend", "stillThere": return finish(.filledNotSent)
                default:
                    if phase == .verify { return finish(.filledNotSent) }
                    return finish(plan.mode == .watch && !cameBack ? .unknown : .noComposer)
                }
            }
            // Off the provider's hosts (a sign-in page, an OAuth host, a redirect in flight): never touch the page.
            let host = tab.state.url?.host(percentEncoded: false)
            if !plan.allows(host: host) {
                // Right after a send, the provider itself went to its sign-in host: it took the question and keeps it
                // for after sign-in (Mistral signed out). Never fill it again.
                if phase == .verify, tab.state.url != nil, !tab.state.isLoading {
                    return finish(.sent)
                }
                if tab.state.url != nil, !tab.state.isLoading || now.timeIntervalSince(opened) > 3 {
                    lastState = "offsite"
                    startWaiting("Sign in to \(destination.providerName). Aere sends your question after.")
                }
                try? await Task.sleep(for: .seconds(waitingForUser ? max(timing.interval, 1) : timing.interval))
                continue
            }
            let fills = plan.mode == .fill || cameBack
            let allowFill: Bool = fills
                || (plan.mode == .prefill && firstComposer.map { now.timeIntervalSince($0) >= timing.prefillGrace } == true)
            // A question the address put in the box sits there a moment first, in case the page sends it itself.
            let allowSend = fills || weFilled || holdingSince.map { now.timeIntervalSince($0) >= timing.holdGrace } == true
            let pressAgain = phase == .verify && sendAttempt.map { now.timeIntervalSince($0) >= timing.verifyWindow } == true
            // A send button that stays disabled with the question in the box: try Return instead.
            let stuck = noSendSince.map { now.timeIntervalSince($0) >= timing.verifyWindow / 2 } == true
            let arguments: [String: Any] = [
                "question": destination.question,
                "phase": phase == .start ? "start" : "verify",
                "allowFill": allowFill,
                "allowSend": allowSend,
                // Only the address could have sent it (never in fill mode: a sidebar listing an older identical question
                // must not read as sent), and only before Aere tried.
                "mayBeSent": plan.mode != .fill && sendTries == 0 && lost == 0,
                "pressAgain": pressAgain,
                "useEnter": (pressAgain && sendTries % 2 == 1) || stuck,
                "basePath": basePath ?? "",
                "baseCount": baseCount,
                "hosts": plan.hosts,
                "composerSelectors": plan.composerSelectors,
                "sendSelectors": plan.sendSelectors,
            ]
            let raw = await Self.call(tab, arguments: arguments, deadline: timing.callDeadline) as? [String: Any]
            guard !Task.isCancelled, outcome == nil else { return }
            let state = raw?["s"] as? String ?? "wait"
            let path = raw?["path"] as? String
            let count = (raw?["count"] as? NSNumber)?.intValue ?? 0
            let hasComposer = (raw?["composer"] as? Bool) == true
            lastState = state
            if hasComposer {
                if firstComposer == nil { firstComposer = now }
                if phase == .start, basePath == nil { basePath = path }
                if phase == .start { baseCount = count }
            }
            if state == "noSend" { noSendSince = noSendSince ?? now } else { noSendSince = nil }
            if state == "holding" { holdingSince = holdingSince ?? now } else if state != "noSend" { holdingSince = nil }
            switch state {
            case "sent":
                return finish(.sent)
            case "login":
                startWaiting("Sign in to \(destination.providerName). Aere sends your question after.")
            case "challenge":
                startWaiting("Finish the check on the page. Aere sends your question after.")
            case "blocked":
                // A dialog over the page hides the box (Mistral's terms dialog signed out): never click behind it.
                startWaiting("Close or finish what's open on the page. Aere sends your question after.")
            case "maybeLogin":
                // No box, only a "Sign in" button (Copilot signed out): a sign-in wall once the page had time to load.
                if now.timeIntervalSince(opened) >= timing.signInWallAfter {
                    startWaiting("Sign in to \(destination.providerName). Aere sends your question after.")
                }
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
                // After a sign-in wait the user is back: give the send a normal window, not five minutes.
                if waitingForUser {
                    waitingForUser = false
                    deadline = min(deadline, now.addingTimeInterval(timing.deadline))
                }
            case "lost":
                // The box emptied but nothing shows it was sent (the page re-rendered): fill again, a few times only.
                lost += 1
                if lost >= 3 { return finish(.filledNotSent) }
                phase = .start
                sendAttempt = nil
            default:
                break
            }
            try? await Task.sleep(for: .seconds(waitingForUser ? max(timing.interval, 1) : timing.interval))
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

    /// One step (see the file header). Arguments: question, phase ("start" | "verify"), allowFill, pressAgain, useEnter,
    /// startPath, hosts, composerSelectors, sendSelectors. Returns `{s: state}`.
    static let stepScript = """
        const here = location.pathname;
        const host = location.hostname.toLowerCase();
        if (!hosts.some(h => host === h || host.endsWith("." + h))) return {s: "offsite", path: here};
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
        const findComposer = () => {
            for (const sel of composerSelectors) {
                for (const el of query(sel)) {
                    const box = el.isContentEditable ? outermost(el) : el;
                    if (visible(box) && editable(box)) return box;
                }
            }
            const words = /ask|message|prompt|chat|question|anything|type|send|reply|write/i;
            const seen = new Set();
            let best = null, bestScore = -1;
            for (const raw of query('textarea, [contenteditable="true"], [contenteditable=""], [contenteditable="plaintext-only"], [role="textbox"], input[type="text"], input[type="search"], input:not([type])')) {
                const el = raw.isContentEditable ? outermost(raw) : raw;
                if (seen.has(el)) continue;
                seen.add(el);
                if (!visible(el) || !editable(el)) continue;
                if (!isField(el) && !el.isContentEditable) continue;
                if (el instanceof HTMLInputElement && /mail|pass|user|login|otp|code|phone/i.test([el.name, el.id, el.autocomplete, el.type].join(" "))) continue;
                const r = el.getBoundingClientRect();
                const inner = el.querySelector ? el.querySelector("[data-placeholder]") : null;
                const label = [el.getAttribute("placeholder"), el.getAttribute("aria-label"), el.getAttribute("data-placeholder"),
                               inner ? inner.getAttribute("data-placeholder") : "", el.id, String(el.className || "")].join(" ");
                let score = Math.min(r.width * Math.max(r.height, 20), 400000) / 1000;
                if (words.test(label)) score += 1000;
                if (el instanceof HTMLTextAreaElement || el.isContentEditable) score += 300;
                if (document.activeElement === el || el.contains(document.activeElement)) score += 200;
                if (score > bestScore) { best = el; bestScore = score; }
            }
            return best;
        };
        const composer = findComposer();
        const inBox = composer ? norm(textOf(composer)) : "";
        const holdsQuestion = !!composer && q.length > 0 && (inBox === q || inBox.includes(q));
        // How often the question shows on the page outside any message box. Every rendered contenteditable box counts
        // as a box, not only the one found: a box hidden behind a dialog (aria-hidden / inert) isn't "found" but its
        // text is still in the page's innerText, and must not read as a sent question.
        const shown = (() => {
            if (!needle) return 0;
            const body = norm(document.body ? document.body.innerText : "");
            let n = body.split(needle).length - 1;
            const boxes = new Set(query('[contenteditable="true"], [contenteditable=""], [contenteditable="plaintext-only"]').map(outermost));
            if (composer && !isField(composer)) boxes.add(composer);
            for (const el of boxes) if (el.getClientRects().length) n -= norm(el.innerText || "").split(needle).length - 1;
            return Math.max(0, n);
        })();
        // A box that is on screen but hidden from the user by a dialog over the page (aria-hidden / inert around it).
        const behindDialog = () => query('textarea, [contenteditable="true"], [contenteditable=""], [contenteditable="plaintext-only"]').some(el => {
            const r = el.getBoundingClientRect();
            return r.width >= 4 && r.height >= 4 && editable(el) && !!el.closest('[aria-hidden="true"],[inert]');
        });
        const out = (s) => ({s, path: here, count: shown, composer: !!composer});
        const strip = (p) => p.replace(/\\/+$/, "") || "/";
        const moved = () => basePath !== "" && strip(here) !== strip(basePath);
        const sentSigns = () => moved() || shown > baseCount;
        const loginPage = () => /(^|[\\/_-])(login|log-in|signin|sign-in|signup|sign-up|oauth|sso|auth)([\\/_.-]|$)/i.test(here)
            || !!query('input[type="password"]').find(visible);
        const challenge = () => /just a moment|attention required|verify you are human|are you a robot|security check/i.test(document.title)
            || !!query('iframe[src*="challenges.cloudflare.com"], iframe[src*="recaptcha"], iframe[src*="hcaptcha"], #challenge-form, #cf-challenge-running').find(visible);

        if (phase === "verify") {
            if (!holdsQuestion) {
                // Sent, or the provider took it and asks for a sign-in first (it keeps the question for after).
                if (sentSigns() || loginPage()) return out("sent");
                if (!composer) return out("wait");
                return out("lost");
            }
            if (!pressAgain) return out("stillThere");
        } else {
            if (!composer) {
                if (challenge()) return out("challenge");
                if (loginPage()) return out("login");
                if (behindDialog()) return out("blocked");
                const signIn = query('a, button, [role="button"]').find(el => visible(el) && /^\\s*(sign in|log in|sign up|continue with)/i.test(el.innerText || el.getAttribute("aria-label") || ""));
                // The address sent it and the page moved on to the answer.
                if (mayBeSent && shown > 0) return out("sent");
                return out(signIn ? "maybeLogin" : "wait");
            }
            if (!holdsQuestion) {
                if (mayBeSent && (shown > 0 || moved())) return out("sent");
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
                } else {
                    const selection = getSelection();
                    const range = document.createRange();
                    range.selectNodeContents(composer);
                    selection.removeAllRanges();
                    selection.addRange(range);
                    let ok = false;
                    try { ok = document.execCommand("insertText", false, question); } catch (e) {}
                    if (!ok || !norm(textOf(composer)).includes(q)) {
                        try {
                            const data = new DataTransfer();
                            data.setData("text/plain", question);
                            composer.dispatchEvent(new ClipboardEvent("paste", {clipboardData: data, bubbles: true, cancelable: true}));
                        } catch (e) {}
                    }
                }
                const after = norm(textOf(composer));
                return out((after === q || after.includes(q)) ? "filled" : "fillFailed");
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
            const no = /stop|voice|dictat|speech|mic|attach|upload|file|image|photo|model|tool|plus|add|more|menu|setting|search the web|deep|cancel|close|new chat|login|log in|sign/i;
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
            if (!button && !useEnter && phase === "start" && form) {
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
