//
//  AgentDriver+Actions.swift
//  Aere Browser
//
//  (M18 Phase 1, actions stream) click, type, fill, select, key, scroll, wait, batch, console, network.
//  Details: docs/features/m18-agent-driver.md ("Actions, waits and developer data").
//
//  Every action: resolve the ref in its frame → probe in the agent world (scroll into view, reject disabled / inert /
//  hidden, hit-test, name what covers it) → real input (an `NSEvent` to the web view, see AgentInput.swift) or a value
//  set for `<select>` and date-like inputs → wait for the page (AgentWaits.swift) → one reply: an effect line
//  (`ok click b7 → nav 127.0.0.1:5000/next (412 ms)`), the snapshot diff, the revision.
//

import AppKit
import Foundation
import WebKit

/// What the probe found about one element, ready to act on.
struct AgentTarget {
    enum Kind: String { case text, editable, select, value, file, toggle, button, other }

    var ref: AgentRef
    var frame: AgentFrameHandle
    var localRef: String
    var kind: Kind
    var type: String
    var desc: String
    /// The click point in the main frame's viewport (CSS px); nil when the probe didn't hit-test.
    var point: CGPoint?
    var viaJS: Bool
    var checked: Bool?
    var inputs: (mouseup: Int, keyup: Int)
}

extension AgentDriver {
    /// Points between the end of typed text and where the pen nib rests after typing, so the tip sits just past the
    /// caret instead of on the last letter.
    static let nibRestGap: CGFloat = 3

    // MARK: Plumbing

    /// Starts an action on `id`: the attached tab and a context that remembers how the page looked before.
    private func beginAction(_ id: AgentTabID, allowingPrompt: Bool) async throws -> AgentActionContext {
        purgeClosedTabs()
        let (tab, state) = try await attachedTab(id, allowingPrompt: allowingPrompt)
        return AgentActionContext(tab: tab, state: state)
    }

    /// Runs `body` as one action and answers the reply. `realInput`: the action sends real events, so the tab's web view
    /// is put in a window first when none shows it (`hostForInput`).
    func performAction(_ id: AgentTabID, allowingPrompt: Bool = false, realInput: Bool = false,
                               _ body: @escaping @MainActor (AgentActionContext) async throws -> String) async throws -> AgentActionReply {
        let ctx = try await beginAction(id, allowingPrompt: allowingPrompt)
        try ctx.ensureStillDriving("begin")
        if realInput { await hostForInput(ctx.tab) }
        let observer = AgentGateObserver.shared
        let gateMark = observer.begin()
        defer { observer.end(gateMark) }
        ctx.gateMark = gateMark
        // (QA) A tab that closes mid-action ends the action (its page calls would never answer).
        return try await untilTabCloses(ctx.tab) {
            let fragment = try await body(ctx)
            return try await self.finishAction(ctx, fragment: fragment)
        }
    }

    /// Settles, computes the diff and writes the effect line. (2026-12-18, card waits) A card the action raised about its
    /// own page (a link, a submit or a redirect to a site that asks) is waited for first: on Allow the navigation is
    /// settled from the answer on, so the reply carries the new page; on a no the effect line says the person refused.
    private func finishAction(_ ctx: AgentActionContext, fragment: String, failure: String? = nil) async throws -> AgentActionReply {
        let tab = ctx.tab
        var outcome = await settle(ctx, quick: Self.quickSettle)
        // A redirect of an allowed navigation can ask again: a few rounds at most.
        for _ in 0..<3 where outcome != .prompt {
            guard try await awaitPageQuestions(ctx) == true else { break }
            outcome = await settleAfterAllow(ctx)
        }
        var diff: String?
        var revision = ctx.state.revision
        // (2026-12-22) A page the agent has no OK for yet (an app went on to its checkout): nothing of it is in the reply.
        let hidden = AgentDriveGuard.pageBlock?(tab)
        if hidden == nil, outcome != .prompt, blockingPrompt(tab) == nil {
            // (2026-12-22) A new page (or an app's new address) that still says "Loading…" gets a moment more.
            if ctx.navigated || tab.state.url != ctx.urlBefore { await awaitContent(tab) }
            let fingerprint = ctx.state.frames.isEmpty ? await currentFingerprint(tab) : nil
            if let result = try? await raced(tab, timeout: 8, { try await self.snapshotDiff(tab: tab) }) {
                diff = result.diff
                revision = result.revision
                if let fingerprint, let body = ctx.state.lastBody[.overview] {
                    ctx.state.actions.speculative = (body, fingerprint, ctx.state.documentGeneration, Date(),
                                                     ctx.state.allowedFrameOrigins)
                }
            }
        }
        var effect = failure ?? "ok \(fragment)"
        effect += outcomeText(ctx)
        if let hidden = hidden ?? AgentDriveGuard.pageBlock?(tab) {
            diff = nil
            if failure == nil { effect += " → \(hidden.message)" + (hidden.nextStep.map { " \($0)" } ?? "") }
        }
        effect += " (\(ctx.elapsedMilliseconds) ms)"
        return AgentActionReply(effect: effect, diff: diff, revision: revision, elapsedMilliseconds: ctx.elapsedMilliseconds,
                                navigated: ctx.navigated)
    }

    /// The part of the effect line after the action: navigation, dialog, downloads, blocked requests.
    private func outcomeText(_ ctx: AgentActionContext) -> String {
        let tab = ctx.tab
        var text = ""
        if ctx.navigated {
            if let failure = tab.state.navigationFailure {
                text += " → nav failed: \(AgentUntrustedText.line(failure.title, limit: 120))"
            } else {
                text += " → nav \(Self.shortURL(tab.state.url))"
            }
        } else if let url = tab.state.url, url != ctx.urlBefore, !tab.state.isLoading {
            text += " → url \(Self.shortURL(url))"
        }
        if let prompt = tab.state.pendingPrompt {
            if prompt.blocksPage {
                text += " → dialog \(prompt.effectText) (key Enter accepts, key Escape dismisses)"
            } else {
                text += " → \(prompt.effectText) is waiting for the user"
            }
        }
        var sawDownloadEvent = false
        var seen = Set<String>()
        for event in AgentGateObserver.shared.events(for: tab.id, from: ctx.gateMark) {
            // (2026-12-18, card waits) The answer to a card about the page is said once, by its question.
            if event.viaCard, event.isMainFrame, [.navigation, .redirect, .formSubmission].contains(event.kind) { continue }
            if event.isPageQuestion {
                let target = "\(event.kind.rawValue) to \(Self.shortURL(event.url))"
                let line: String?
                switch event.answer {
                case true?: line = nil
                case false? where event.answeredAtOnce: line = "\(target) was blocked"
                case false? where Date().timeIntervalSince(event.askedAt) >= AgentGrantPresenter.answerTimeout - 1:
                    line = "\(target) got no answer from the user"
                case false?: line = "\(target) was refused by the user"
                case nil: line = "\(target) is still waiting for the user's OK (read the page again after they answer)"
                }
                if let line, seen.insert(line).inserted { text += " → \(line)" }
                continue
            }
            let last = event.url?.lastPathComponent ?? ""
            // (Review round) `lastPathComponent` is percent-decoded (%0A is a real line break): one line.
            let name = AgentUntrustedText.line(last.isEmpty ? (event.url?.host(percentEncoded: false) ?? "a file") : last, limit: 80)
            var line: String?
            switch (event.kind, event.outcome) {
            case (.download, .allowed): line = "download of \(name) started"; sawDownloadEvent = true
            case (.download, .asked):
                line = "download of \(name) needs the user's OK (nothing saved yet)" + Self.readInstead(event.url)
                sawDownloadEvent = true
            case (.download, .denied):
                line = "download of \(name) was refused (nothing saved)" + Self.readInstead(event.url)
                sawDownloadEvent = true
            case (.popup, .denied): line = "a pop-up to \(Self.shortURL(event.url)) was blocked"
            case (.popup, .asked): line = "a pop-up to \(Self.shortURL(event.url)) needs the user's OK"
            case (_, .denied): line = "\(event.kind.rawValue) to \(Self.shortURL(event.url)) was blocked"
            case (_, .asked): line = "\(event.kind.rawValue) to \(Self.shortURL(event.url)) needs the user's OK"
            default: break
            }
            if let line, seen.insert(line).inserted { text += " → \(line)" }
        }
        if !sawDownloadEvent, tab.downloadedNavigationURLs.count > ctx.downloadsBefore, let url = tab.downloadedNavigationURLs.last {
            text += " → download of \(AgentUntrustedText.line(url.lastPathComponent, limit: 80)) started"
        }
        for note in ctx.notes { text += " → \(note)" }
        return text
    }

    /// (2026-12-22) A text file can be read without the download: navigate shows it (`AgentSafety.showsAsText`).
    nonisolated static func readInstead(_ url: URL?) -> String {
        guard let url, ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
              ["csv", "tsv", "txt", "json", "md", "log"].contains(url.pathExtension.lowercased()) else { return "" }
        return "; to only read it, navigate to \(AgentUntrustedText.line(url.absoluteString, limit: 300))"
    }

    /// (2026-12-18, card waits) The most an action waits for the person's answer to its cards, seconds: under the 60 s
    /// that some harnesses (Codex) give a tool call, so the agent hears back instead of timing out.
    nonisolated static let cardWaitCap: TimeInterval = 45

    /// (2026-12-18, card waits) Waits until the person answered every card this action raised about its tab's own page
    /// (the card's own timeout is a no). nil: nothing was asked; true: allowed (the page goes on); false: refused.
    /// Ends early when the tab closes, the call is cancelled, the session stops or the person takes the tab over.
    func awaitPageQuestions(_ ctx: AgentActionContext) async throws -> Bool? {
        let tab = ctx.tab, observer = AgentGateObserver.shared
        guard !observer.unansweredPageQuestions(for: tab.id, from: ctx.gateMark).isEmpty else { return nil }
        // One allowance per action, whatever number of steps ask: past it the reply says the card is still up.
        let deadline = ctx.cardWaitDeadline ?? Date().addingTimeInterval(min(AgentGrantPresenter.answerTimeout + 1, Self.cardWaitCap))
        ctx.cardWaitDeadline = deadline
        let left = deadline.timeIntervalSinceNow
        guard left > 0 else { return false }
        let answered = try await AgentTabEvents.waitFor(tab, timeout: left) { () -> Bool? in
            if tab.isClosed { throw AgentDriveGuard.closed }
            try ctx.ensureStillDriving("card")
            return observer.unansweredPageQuestions(for: tab.id, from: ctx.gateMark).isEmpty ? true : nil
        }
        guard answered != nil else { return false }
        let last = observer.events(for: tab.id, from: ctx.gateMark).last { $0.isPageQuestion }
        return last?.answer == true
    }

    /// After an Allow: the navigation gets its own time from the answer on (it was held while the card was up).
    @discardableResult
    func settleAfterAllow(_ ctx: AgentActionContext, quiet: Double = 80, cap: Double = 800, paint: Bool = true) async -> AgentSettleOutcome {
        ctx.navigationClock = Date()
        let tab = ctx.tab
        // WebKit starts the load once the decision is in: wait for it (2 s at most) so the settle sees it. (Review) A
        // load already running when the action began doesn't count.
        _ = try? await AgentTabEvents.waitFor(tab, timeout: 2) { () -> Bool? in
            ctx.navigated || (tab.state.isLoading && !ctx.loadingBefore) || tab.state.navigationFailure != nil
                || tab.isClosed ? true : nil
        }
        return await settle(ctx, quiet: quiet, cap: cap, paint: paint)
    }

    private func currentFingerprint(_ tab: WebKitTab) async -> String? {
        try? await callAgent("return __aereAgentActions.fingerprint();", in: tab) as? String
    }

    /// The speculative snapshot body for the next overview `read`, when the page is exactly as it was when the last
    /// action's reply was computed (same document, same fingerprint, at most 60 s old); nil otherwise.
    func speculativeOverviewBody(_ tab: WebKitTab, state: AgentDriverTabState) async -> String? {
        guard let cached = state.actions.speculative, cached.generation == state.documentGeneration, state.frames.isEmpty,
              cached.filter == state.allowedFrameOrigins,
              Date().timeIntervalSince(cached.at) < 60 else { return nil }
        guard let now = await currentFingerprint(tab), now == cached.fingerprint else {
            state.actions.speculative = nil
            return nil
        }
        return cached.body
    }

    /// (Review round, #1650) Real input needs the web view in a window. Only a window's selected tab has one, so a
    /// session's other tabs (a second session's tab took the agent window, a `newTab`, a signed-in tab) are hosted first
    /// by `AgentDriverHooks.hostForInput` (Agents/Sessions: selected in the agent window, else an off-screen window;
    /// never a user's window, never activating Aere), then the page is given one presentation update at its size.
    func hostForInput(_ tab: WebKitTab) async {
        guard let webView = tab.webView, webView.shownWindow == nil, let host = AgentDriverHooks.hostForInput else { return }
        await host(tab)
        if tab.webView === webView, webView.shownWindow != nil {
            hostedForInput += 1
            await presented(tab, timeout: 0.3)
        }
    }

    /// Forgets the state of tabs that closed.
    func purgeClosedTabs() {
        for id in Array(states.keys) where AgentTabLookup.tab(AgentTabID(id)).map({ $0.isClosed }) ?? true {
            forgetState(of: id)
        }
    }

    // MARK: Locating

    private func prefixed(_ frame: AgentFrameHandle, _ ref: String) -> String { frame.refPrefix + ref }

    /// Resolves and probes `ref`. Throws the actionable error when the element can't be acted on.
    func locate(_ ref: AgentRef, ctx: AgentActionContext, scroll: Bool = true, hit: Bool = true,
                        forText: Bool = false) async throws -> AgentTarget {
        let tab = ctx.tab
        try ctx.ensureStillDriving("locate")  // the probe may scroll the page
        let resolved = try await resolve(ref, in: tab)
        let answer = try await actionsCall("probe(args.ref, args.opts)", in: tab, frame: resolved.frame,
                                           arguments: ["ref": resolved.localRef,
                                                       "opts": ["scroll": scroll, "hit": hit, "forText": forText]])
        // (Review round) The element's name is page text and goes into errors / next steps: one line.
        let desc = AgentUntrustedText.line((answer["desc"] as? String) ?? "", limit: 80)
        let label = "\(ref)" + (desc.isEmpty ? "" : " \(desc)")
        if answer["ok"] as? Bool != true {
            let prefix = resolved.frame.refPrefix
            switch answer["reason"] as? String {
            case "stale":
                throw staleError(ref, nearest: answer["nearest"] as? String, prefix: prefix)
            case "disabled":
                throw AgentError(code: .notInteractable, message: "\(label) is disabled.",
                                 nextStep: "Fill the fields it depends on, then read the page to see if it is enabled.")
            case "inert":
                throw AgentError(code: .notInteractable, message: "\(label) is inert: something modal is open.",
                                 nextStep: "Close the dialog or modal first, then read the page again.")
            case "readonly":
                throw AgentError(code: .notInteractable, message: "\(label) is read-only.", nextStep: "It can't be typed into.")
            case "pointer-events":
                throw AgentError(code: .notInteractable, message: "\(label) ignores the pointer (pointer-events: none).",
                                 nextStep: "Look for the control that does the same thing, or read the page again.")
            case "hidden":
                throw AgentError(code: .notInteractable, message: "\(label) is hidden (not displayed, invisible or zero-size).",
                                 nextStep: "Open whatever reveals it, then read the page again.")
            case "covered":
                let cover = answer["cover"] as? [String: Any] ?? [:]
                let coverRef = prefixed(resolved.frame, (cover["ref"] as? String) ?? "?")
                let coverDesc = AgentUntrustedText.line((cover["desc"] as? String) ?? "", limit: 80)
                var next = "Close or scroll away what covers it, then try again."
                if let button = cover["button"] as? [String: Any], let buttonRef = button["ref"] as? String {
                    let name = prefixed(resolved.frame, buttonRef)
                    next = "Click \(name) \(AgentUntrustedText.line((button["desc"] as? String) ?? "", limit: 80)) first, then try again."
                }
                throw AgentError(code: .covered, message: "\(ref) is covered by \(coverRef) \(coverDesc).", nextStep: next)
            default:
                throw AgentError(code: .notInteractable, message: "\(label) can't be scrolled into view (clipped by its container or off the page).",
                                 nextStep: "Scroll the page or its container, then read the page again.")
            }
        }
        var point: CGPoint?
        if let x = answer["x"] as? Double, let y = answer["y"] as? Double {
            var offset = try await frameOffset(resolved.frame, in: tab)
            point = CGPoint(x: x + offset.x, y: y + offset.y)
            // (QA) The probe scrolled the element into view inside its own frame, but a frame below the fold (or one
            // that scrolled out of its parent) is still off screen: bring each iframe on the path into view in its parent.
            if resolved.frame.id != 0, let webView = tab.webView, let found = point {
                let zoom = max(webView.pageZoom, 0.01)
                let visible = CGRect(x: 0, y: 0, width: webView.bounds.width / zoom, height: webView.bounds.height / zoom).insetBy(dx: 1, dy: 1)
                if !visible.contains(found), await scrollFrameChainIntoView(resolved.frame, in: tab) {
                    offset = try await frameOffset(resolved.frame, in: tab)
                    point = CGPoint(x: x + offset.x, y: y + offset.y)
                }
            }
        }
        let inputs = answer["inputs"] as? [String: Any]
        return AgentTarget(ref: ref, frame: resolved.frame, localRef: resolved.localRef,
                           kind: AgentTarget.Kind(rawValue: (answer["kind"] as? String) ?? "") ?? .other,
                           type: (answer["type"] as? String) ?? "", desc: desc,
                           point: point, viaJS: answer["viaJS"] as? Bool ?? false, checked: answer["checked"] as? Bool,
                           inputs: (inputs?["mouseup"] as? Int ?? 0, inputs?["keyup"] as? Int ?? 0))
    }

    /// Scrolls the iframes on `frame`'s path into view, outermost first, each in its own parent (a script in the parent
    /// frame's agent world; WebKit doesn't scroll ancestors of a cross-origin frame for the child's own scroll).
    private func scrollFrameChainIntoView(_ frame: AgentFrameHandle, in tab: WebKitTab) async -> Bool {
        guard let state = states[tab.id], let entry = state.frames[frame.id] else { return false }
        var moved = false
        for depth in 0..<entry.path.count {
            let parentPath = Array(entry.path.prefix(depth))
            let parent: AgentFrameHandle
            if parentPath.isEmpty { parent = .main } else {
                guard let found = state.frame(path: parentPath) else { break }
                parent = AgentFrameHandle(id: found.id, info: found.info)
            }
            let answer = try? await callAgent("""
                const target = window.frames[args.index];
                for (const f of Document.prototype.querySelectorAll.call(document, 'iframe,frame')) {
                  if (f.contentWindow === target) { f.scrollIntoView({ block: 'center', inline: 'center', behavior: 'instant' }); return true; }
                }
                return false;
                """, in: tab, frame: parent, arguments: ["index": entry.path[depth]]) as? Bool
            if answer == true { moved = true }
        }
        return moved
    }

    /// (Review round QA, #1693) The web view for one real event, sent in the same main-actor turn: hosted again when it
    /// left its window since the action began (another session's action selected its own tab in the agent window, the
    /// user selected another tab there, the agent window closed). `AgentInput` drops events to a web view with no window,
    /// so without this the action reported a click or key that never happened. The hosted size is the one the probe saw
    /// (same agent window page, or the web view's own frame off screen).
    func webViewForInput(_ tab: WebKitTab) throws -> WKWebView {
        if let webView = tab.webView, webView.shownWindow == nil, let host = AgentDriverHooks.hostForInputNow {
            host(tab)
            if tab.webView?.shownWindow != nil { hostedForInput += 1 }
        }
        return try shownWebView(tab)
    }

    private func shownWebView(_ tab: WebKitTab) throws -> WKWebView {
        guard let webView = tab.webView, webView.shownWindow != nil else {
            throw AgentError(code: .pageError, message: "The tab couldn't be put in a window, so real input can't be delivered.",
                             nextStep: "Try again; if it keeps failing, open a new tab with `navigate` (newTab).")
        }
        return webView
    }

    /// The point in the web view's own coordinates (points), checked to be inside the visible page.
    func viewPoint(for target: AgentTarget, in webView: WKWebView) throws -> CGPoint {
        guard let point = target.point else {
            throw AgentError(code: .notInteractable, message: "\(target.ref) has no point to click.", nextStep: "Read the page again.")
        }
        let zoom = webView.pageZoom
        let view = CGPoint(x: point.x * zoom, y: point.y * zoom)
        guard webView.bounds.insetBy(dx: 1, dy: 1).contains(view) else {
            throw AgentError(code: .notInteractable, message: "\(target.ref) is outside the visible page.",
                             nextStep: "Scroll its frame into view, then try again.")
        }
        return view
    }

    /// A real click on `target` (or a script click for hidden checkboxes and file inputs), then waits for the page to
    /// have seen it.
    private func clickTarget(_ target: AgentTarget, ctx: AgentActionContext) async throws {
        let tab = ctx.tab
        _ = try webViewForInput(tab)
        try ctx.ensureStillDriving("click")
        if target.viaJS {
            _ = try await callAgent("const el = __aereAgent.element(args.ref); if (el) { el.click(); } return true;",
                                    in: tab, frame: target.frame, arguments: ["ref": target.localRef])
            return
        }
        let webView = try webViewForInput(tab)
        let point = try viewPoint(for: target, in: webView)
        // The nib's glide is short (≤ 0.18 s) and the click never waits for it: the web view and the probe's hit-test
        // must stay in the same main-actor turn as the click (#1693).
        AgentMarkingHooks.showCursor(at: point, tabID: tab.id)
        AgentInput.click(at: point, in: webView)
        await awaitInput(tab, frame: target.frame, key: false, baseline: target.inputs)
    }

    // MARK: click

    func click(_ id: AgentTabID, ref: AgentRef) async throws -> AgentActionReply {
        try await click(id, ref: ref, double: false)
    }

    func click(_ id: AgentTabID, ref: AgentRef, double: Bool) async throws -> AgentActionReply {
        try await performAction(id, realInput: true) { ctx in try await self.doClick(ctx, ref: ref, double: double) }
    }

    private func doClick(_ ctx: AgentActionContext, ref: AgentRef, double: Bool = false) async throws -> String {
        let target = try await locate(ref, ctx: ctx)
        guard double else {
            try await clickTarget(target, ctx: ctx)
            if target.kind == .file { ctx.notes.append("a file field opens no window here: \(Self.fileFieldStep(ref))") }
            return "click \(ref)"
        }
        guard !target.viaJS else {
            throw AgentError(code: .notInteractable, message: "\(ref) is a hidden control: it can't be double-clicked.", nextStep: "Click it once.")
        }
        // Both clicks in one main-actor turn: a page that rearranges itself on the first can't slip something else under
        // the second.
        try ctx.ensureStillDriving("click")
        let webView = try webViewForInput(ctx.tab)
        let point = try viewPoint(for: target, in: webView)
        AgentMarkingHooks.showCursor(at: point, tabID: ctx.tab.id)
        AgentInput.click(at: point, in: webView)
        AgentInput.secondClick(at: point, in: webView)
        await awaitInput(ctx.tab, frame: target.frame, key: false, baseline: (target.inputs.mouseup + 1, target.inputs.keyup))
        return "double-click \(ref)"
    }

    // MARK: type, fill

    func type(_ id: AgentTabID, ref: AgentRef, text: String, submit: Bool) async throws -> AgentActionReply {
        try await type(id, ref: ref, text: text, submit: submit, edit: .replaceAll)
    }

    func type(_ id: AgentTabID, ref: AgentRef, text: String, submit: Bool, edit: AgentTextEdit) async throws -> AgentActionReply {
        try await performAction(id, allowingPrompt: true, realInput: true) { ctx in
            try await self.doType(ctx, ref: ref, text: text, submit: submit, edit: edit)
        }
    }

    func fill(_ id: AgentTabID, fields: [AgentFillField]) async throws -> AgentActionReply {
        try await performAction(id, realInput: true) { ctx in try await self.doFill(ctx, fields: fields) }
    }

    private func doFill(_ ctx: AgentActionContext, fields: [AgentFillField]) async throws -> String {
        guard !fields.isEmpty, fields.count <= 100 else {
            throw AgentError(code: .invalidArguments, message: "Fill 1 to 100 fields at a time.", nextStep: "Pass `fields`.")
        }
        var done: [String] = []
        for field in fields {
            do {
                try ctx.ensureStillDriving("fill.field")  // (Review round, #1645) Stop between fields ends the fill here
                try await fillOne(ctx, field)
            } catch let error as AgentError {
                let progress = done.isEmpty ? "" : " (filled \(done.joined(separator: ", ")) before)"
                throw AgentError(code: error.code, message: "\(error.message)\(progress)", nextStep: error.nextStep)
            }
            done.append(field.ref.rawValue)
        }
        return "fill \(done.joined(separator: " "))"
    }

    private func fillOne(_ ctx: AgentActionContext, _ field: AgentFillField) async throws {
        let target = try await locate(field.ref, ctx: ctx, scroll: true, hit: false, forText: false)
        switch target.kind {
        case .toggle:
            let wanted = ["true", "on", "yes", "1", "checked"].contains(field.value.lowercased())
            if target.checked != wanted {
                let clickable = try await locate(field.ref, ctx: ctx)
                try await clickTarget(clickable, ctx: ctx)
            }
        case .select:
            _ = try await setValue(ctx, target, values: [field.value])
        case .value:
            try await refuseIfSecret(target, ctx: ctx)
            _ = try await setValue(ctx, target, values: [field.value])
        case .file:
            throw Self.fileFieldError(field.ref)
        default:
            _ = try await typeInto(ctx, field.ref, text: field.value, submit: false)
        }
    }

    /// (2026-12-23) How a file goes into a file field, said by every action that isn't it (click, type, fill): agents tried
    /// three of them before `select`.
    nonisolated static func fileFieldStep(_ ref: AgentRef) -> String {
        "use select \(ref) with the file's full path (the user is asked about each file that isn't in a folder they share in Settings ▸ Agents)"
    }

    nonisolated static func fileFieldError(_ ref: AgentRef) -> AgentError {
        AgentError(code: .invalidArguments, message: "\(ref) is a file field.", nextStep: "To upload, \(fileFieldStep(ref)).")
    }

    // MARK: Password, card and one-time-code fields (review round, #1670–#1671)

    /// The field kinds Aere never types into. `unknown` (the classifier didn't answer) counts as one: refused.
    nonisolated static func isSecretFieldKind(_ raw: String?) -> Bool {
        guard let raw else { return true }
        return ["password", "card", "oneTimeCode", "unknown"].contains(raw)
    }

    /// Asks the classifier about `target` NOW, inside the driver, right before text goes in: the session's policy
    /// looked before a grant card wait or before earlier batch steps, and the page may have changed the field since.
    private func refuseIfSecret(_ target: AgentTarget, ctx: AgentActionContext) async throws {
        let raw = try await callAgent("return globalThis.__aereAgentTarget ? __aereAgentTarget.fieldKind(args.ref) : 'unknown';",
                                      in: ctx.tab, frame: target.frame, arguments: ["ref": target.localRef]) as? String
        if Self.isSecretFieldKind(raw) { throw AgentError.sensitiveField }
    }

    /// What a key press would land in: the focused element's kind in the main frame. When focus is inside a child
    /// frame every attached frame is asked (a frame's `hasFocus` is false while the window isn't key): any frame whose
    /// focused element is a password / card / code field makes the answer that kind, and a frame that can't be asked
    /// makes it `unknown` (refused).
    private func focusedFieldKind(_ tab: WebKitTab) async throws -> (kind: String, multiline: Bool) {
        let script = "return globalThis.__aereAgentTarget ? __aereAgentTarget.focused() : null;"
        guard let main = try await callAgent(script, in: tab) as? [String: Any] else { return ("unknown", false) }
        if main["frame"] as? Bool != true {
            return ((main["kind"] as? String) ?? "unknown", (main["multiline"] as? Bool) ?? false)
        }
        guard let state = states[tab.id], !state.frames.isEmpty else { return ("unknown", false) }
        var found: (kind: String, multiline: Bool) = ("none", false)
        for entry in state.frames.values {
            let handle = AgentFrameHandle(id: entry.id, info: entry.info)
            guard let answer = try? await callAgent(script, in: tab, frame: handle) as? [String: Any] else { return ("unknown", false) }
            guard answer["frame"] as? Bool != true else { continue }
            let kind = (answer["kind"] as? String) ?? "unknown"
            if Self.isSecretFieldKind(kind) { return (kind, (answer["multiline"] as? Bool) ?? false) }
            if kind != "none", answer["focus"] as? Bool == true || found.kind == "none" {
                found = (kind, (answer["multiline"] as? Bool) ?? false)
            }
        }
        return found
    }

    /// Refuses a key press that would put text into a password, card or one-time-code field: any single character
    /// without ⌘ / ⌃ (⌥ and ⇧ still type one), Space, and Enter in a multi-line field.
    private func refuseKeyIntoSecret(_ key: AgentInput.Key, tab: WebKitTab) async throws {
        guard !key.modifiers.contains(.command), !key.modifiers.contains(.control) else { return }
        let name = key.name.lowercased()
        let isEnter = name == "enter" || name == "return"
        guard key.name.count == 1 || name == "space" || isEnter else { return }
        let focused = try await focusedFieldKind(tab)
        guard Self.isSecretFieldKind(focused.kind) else { return }
        if isEnter, !focused.multiline { return }
        throw AgentError(code: .blocked,
                         message: "The focused field is a password, card or one-time-code field: Aere doesn't press keys that type into it.",
                         nextStep: "Use handoff so the user can fill this field.")
    }

    private func doType(_ ctx: AgentActionContext, ref: AgentRef, text: String, submit: Bool,
                        edit: AgentTextEdit = .replaceAll) async throws -> String {
        // A pending prompt() dialog is answered by typing its text (accepted with Enter or `submit`).
        if let prompt = blockingPrompt(ctx.tab) {
            guard case .textInput = prompt.kind else { throw dialogError(prompt) }
            try ctx.ensureStillDriving("dialog")
            ctx.state.actions.promptText = String(text.prefix(2_000))
            if submit { return "type dialog \(Self.quoted(text, 40)) → " + (try answerDialog(prompt, ctx: ctx, accept: true)) }
            return "type dialog \(Self.quoted(text, 40)) (press Enter to accept)"
        }
        let target = try await locate(ref, ctx: ctx, scroll: true, hit: true, forText: true)
        if edit != .replaceAll, target.kind != .text, target.kind != .editable {
            throw AgentError(code: .invalidArguments, message: "\(ref) \(target.desc) isn't a text field, so only part of it can't be changed.",
                             nextStep: "Set its whole value: type without append or replace.")
        }
        switch target.kind {
        case .select:
            return try await setValue(ctx, target, values: [text])
        case .value:
            try await refuseIfSecret(target, ctx: ctx)
            return try await setValue(ctx, target, values: [text])
        case .file:
            throw Self.fileFieldError(ref)
        case .text, .editable:
            return try await typeInto(ctx, ref, text: text, submit: submit, located: target, edit: edit)
        default:
            throw AgentError(code: .invalidArguments, message: "\(ref) \(target.desc) isn't a field you can type into.",
                             nextStep: target.kind == .button || target.kind == .toggle ? "Click it instead." : "Read the page for the field's ref.")
        }
    }

    /// Click to focus, select all, `insertText` for all but the last character, the last one as a real key press (so
    /// autocomplete and key handlers react), then check what the field holds. (2026-12-22) `edit`: only the end of the text,
    /// or the words to replace, are selected instead of everything.
    private func typeInto(_ ctx: AgentActionContext, _ ref: AgentRef, text: String, submit: Bool,
                          located: AgentTarget? = nil, edit: AgentTextEdit = .replaceAll) async throws -> String {
        let tab = ctx.tab
        let target: AgentTarget
        if let located { target = located } else { target = try await locate(ref, ctx: ctx, scroll: true, hit: true, forText: true) }
        guard target.kind == .text || target.kind == .editable else {
            throw AgentError(code: .invalidArguments, message: "\(ref) isn't a field you can type into.", nextStep: "Read the page for the field's ref.")
        }
        _ = try webViewForInput(tab)
        try await refuseIfSecret(target, ctx: ctx)
        try await clickTarget(target, ctx: ctx)
        try ctx.ensureStillDriving("type.text")
        // The nib writes on the field while the text goes in.
        if !target.viaJS, let webView = try? webViewForInput(tab), let point = try? viewPoint(for: target, in: webView) {
            AgentMarkingHooks.showCursor(at: point, tabID: tab.id, action: .type)
        }
        var head = text
        var tail: String?
        if let last = text.last, !last.isNewline, AgentInput.parse(String(last)) != nil {
            head = String(text.dropLast())
            tail = String(last)
        }
        var how: [String: Any] = ["mode": "all", "tail": tail ?? ""]
        switch edit {
        case .replaceAll: break
        case .append: how["mode"] = "append"
        case .replacing(let old): how["mode"] = "replace"; how["old"] = old
        }
        // What goes in here is one step for ⌘Z, apart from what comes after.
        defer { AgentInput.endUndoStep() }
        let prepared = try await actionsCall("prepareText(args.ref, args.head, args.willKey, args.edit)", in: tab, frame: target.frame,
                                             arguments: ["ref": target.localRef, "head": head, "willKey": tail != nil, "edit": how])
        guard prepared["ok"] as? Bool == true else {
            let reason = prepared["reason"] as? String
            if reason == "sensitive" { throw AgentError.sensitiveField }
            if case .replacing(let old) = edit, reason == "no-match" || reason == "many" {
                let has = (prepared["has"] as? String) ?? ""
                throw AgentError(code: .invalidArguments,
                                 message: "\(ref) has \(Self.quoted(old, 60)) \(reason == "many" ? "more than once" : "nowhere in it").",
                                 nextStep: reason == "many" ? "Give more of the words around it." : (has.isEmpty ? "The field is empty: type without replace."
                                    : "It holds \(Self.quoted(has, 160)). Copy the words exactly."))
            }
            throw AgentError(code: .notInteractable, message: "\(ref) can't take text.", nextStep: "Read the page again.")
        }
        // A field that can't be edited in part got its whole new value at once, last character included.
        if prepared["whole"] as? Bool == true { tail = nil }
        let before = (prepared["before"] as? String) ?? ""
        let inputs = prepared["inputs"] as? [String: Any]
        let baseline = (inputs?["mouseup"] as? Int ?? 0, inputs?["keyup"] as? Int ?? 0)
        if let tail, let key = AgentInput.parse(tail) {
            // The page saw the head go in (input events): it may have flipped the field or moved focus since.
            try await refuseIfSecret(target, ctx: ctx)
            try await refuseKeyIntoSecret(key, tab: tab)
            try ctx.ensureStillDriving("type.key")
            AgentInput.press(key, in: try webViewForInput(tab))
        }
        let after = try await actionsCall("afterText(args.ref, args.tail, args.before, args.base)", in: tab, frame: target.frame,
                                          arguments: ["ref": target.localRef, "tail": tail ?? "", "before": before,
                                                      "base": ["mouseup": baseline.0, "keyup": baseline.1]])
        if after["reason"] as? String == "sensitive" { throw AgentError.sensitiveField }
        if !submit, target.frame.id == 0, after["suggests"] as? Bool == true { ctx.suggests = true }
        // The nib rests where the typed text ends.
        if !target.viaJS, let caret = after["caret"] as? [String: Any], let x = caret["x"] as? Double, let y = caret["y"] as? Double,
           let webView = try? webViewForInput(tab), let offset = try? await frameOffset(target.frame, in: tab) {
            let zoom = webView.pageZoom
            let end = CGPoint(x: (x + offset.x) * zoom + Self.nibRestGap, y: (y + offset.y) * zoom)
            // (Review) The person may have taken over while the text went in: the nib then stays where it is. The
            // text is already in, so this isn't an error for the reply.
            if (try? ctx.ensureStillDriving("type.rest")) != nil, webView.bounds.contains(end) { AgentMarkingHooks.showCursor(at: end, tabID: tab.id, action: .rest) }
        }
        let isPassword = target.type.lowercased() == "password"
        var fragment = "type \(ref) " + (edit == .append ? "+= " : "") + (isPassword ? "(\(text.count) chars)" : Self.quoted(text, 40))
        if case .replacing(let old) = edit { fragment += " in place of \(Self.quoted(old, 40))" }
        if edit == .replaceAll, !isPassword, target.kind == .text, let value = after["value"] as? String, text.count <= 200, value != text {
            fragment += " ⚠ field now reads \(Self.quoted(value, 40))"
        }
        if submit {
            guard let enter = AgentInput.parse("Enter") else { return fragment }
            let afterInputs = after["inputs"] as? [String: Any]
            let base = (afterInputs?["mouseup"] as? Int ?? baseline.0, afterInputs?["keyup"] as? Int ?? baseline.1)
            try ctx.ensureStillDriving("type.submit")
            AgentInput.press(enter, in: try webViewForInput(tab))
            await awaitInput(tab, frame: target.frame, key: true, baseline: base)
            fragment += " + Enter"
        }
        return fragment
    }

    // MARK: select, uploads

    func select(_ id: AgentTabID, ref: AgentRef, values: [String]) async throws -> AgentActionReply {
        try await performAction(id, realInput: true) { ctx in try await self.doSelect(ctx, ref: ref, values: values) }
    }

    private func doSelect(_ ctx: AgentActionContext, ref: AgentRef, values: [String]) async throws -> String {
        guard !values.isEmpty, values.count <= 50 else {
            throw AgentError(code: .invalidArguments, message: "`values` needs 1 to 50 entries.", nextStep: nil)
        }
        let target = try await locate(ref, ctx: ctx, scroll: true, hit: false)
        switch target.kind {
        case .select:
            return try await setValue(ctx, target, values: values)
        case .value:
            // A card's end date can be a month field.
            try await refuseIfSecret(target, ctx: ctx)
            return try await setValue(ctx, target, values: values)
        case .file:
            return try await upload(ctx, target: target, paths: values)
        default:
            throw AgentError(code: .invalidArguments, message: "\(ref) \(target.desc) isn't a native dropdown, date field or file input.",
                             nextStep: "If it is a custom dropdown, click it and then click the option you want.")
        }
    }

    private func setValue(_ ctx: AgentActionContext, _ target: AgentTarget, values: [String]) async throws -> String {
        try ctx.ensureStillDriving("setValue")
        let answer = try await actionsCall("setValue(args.ref, args.values)", in: ctx.tab, frame: target.frame,
                                           arguments: ["ref": target.localRef, "values": values])
        if answer["ok"] as? Bool == true {
            if let selected = answer["selected"] as? [String] {
                return "select \(target.ref) " + selected.map { Self.quoted($0, 40) }.joined(separator: ", ")
            }
            return "select \(target.ref) → \(AgentUntrustedText.line((answer["value"] as? String) ?? "", limit: 80))"
        }
        let options = AgentUntrustedText.line(((answer["options"] as? [String]) ?? []).map { AgentUntrustedText.line($0, limit: 60) }
            .joined(separator: " | "), limit: 600)
        switch answer["reason"] as? String {
        case "no-option":
            throw AgentError(code: .invalidArguments, message: "\(target.ref) has no option \(Self.quoted((answer["wanted"] as? String) ?? "", 40)).",
                             nextStep: "Options, closest first: \(options). Use a label or value from that list.")
        case "option-disabled":
            throw AgentError(code: .notInteractable, message: "That option of \(target.ref) is disabled.", nextStep: "Pick another option.")
        case "single":
            throw AgentError(code: .invalidArguments, message: "\(target.ref) takes one option.", nextStep: "Options: \(options).")
        case "invalid-value":
            let type = (answer["type"] as? String) ?? ""
            let format = ["date": "yyyy-mm-dd", "time": "hh:mm", "datetime-local": "yyyy-mm-ddThh:mm", "month": "yyyy-mm",
                          "week": "yyyy-Www", "color": "#rrggbb", "range": "a number"][type] ?? "the right format"
            throw AgentError(code: .invalidArguments, message: "\(Self.quoted((answer["wanted"] as? String) ?? "", 40)) isn't a valid \(type) value for \(target.ref).",
                             nextStep: "Use \(format).")
        case "disabled":
            throw AgentError(code: .notInteractable, message: "\(target.ref) is disabled.", nextStep: "Fill what it depends on first.")
        case "stale":
            throw staleError(target.ref, nearest: answer["nearest"] as? String, prefix: target.frame.refPrefix)
        default:
            throw AgentError(code: .invalidArguments, message: "\(target.ref) isn't a native dropdown or date field.",
                             nextStep: "Click it and then click the option you want.")
        }
    }

    /// Files in a folder the user shared go right in. For any other the user is asked, file by file (Sanskar, 2026-12-23).
    private func upload(_ ctx: AgentActionContext, target found: AgentTarget, paths: [String]) async throws -> String {
        let tab = ctx.tab
        // (Your Machines, step 4b) The path is one of the agent's own Mac. Said before looking, so nothing is told about the files here.
        guard tab.profile.guest == nil else { throw AgentUploadPolicy.notFromThere }
        var target = found
        let files = try AgentUploadPolicy.files(at: paths, folders: uploadFolders?(AgentTabID(tab.id)) ?? []).get()
        // A shared folder's file too goes to the field's own site, not to another frame that asks at the same moment.
        let site = frameOrigin(of: target.frame, tab: tab, state: ctx.state)
        var unshared: [URL] = []
        for file in files where !file.isShared && !unshared.contains(file.url) { unshared.append(file.url) }
        if let first = unshared.first {
            guard let ask = AgentDriveGuard.askUpload else { throw AgentUploadPolicy.notShared(first) }
            guard let origin = site else {
                throw AgentError(code: .notAllowed, message: "Aere can't tell which site this file field belongs to.",
                                 nextStep: "Ask the user to add the file themselves.")
            }
            if files.count > 1 {
                let takesSeveral = try await callAgent("const el = __aereAgent.element(args.ref); return !!(el && el.multiple);",
                                                       in: tab, frame: target.frame, arguments: ["ref": target.localRef]) as? Bool
                guard takesSeveral == true else {
                    throw AgentError(code: .invalidArguments, message: "\(target.ref) takes one file.", nextStep: "Pass one path.")
                }
            }
            for file in unshared {
                try await ask(tab, file, origin)
                try ctx.ensureStillDriving("upload")
            }
            // The answer took its time: the field has to be there still, on the site that was on the card.
            target = try await locate(target.ref, ctx: ctx, scroll: true, hit: false)
            guard target.kind == .file, frameOrigin(of: target.frame, tab: tab, state: ctx.state) == origin else {
                throw AgentError(code: .pageError, message: "The page changed while the user was asked, so nothing was uploaded.",
                                 nextStep: "Read the page again.")
            }
            ctx.navigationClock = Date()
        }
        let state = ctx.state.actions
        state.armedUpload = AgentArmedUpload(files: files, site: site)
        state.uploadAnswer = nil
        defer { state.armedUpload = nil }
        try await clickTarget(target, ctx: ctx)
        // (Review round, #1647) Woken by `answerOpenPanel` (AgentTabEvents.signal), not a 10 ms poll.
        let answered = try await AgentTabEvents.waitFor(tab, timeout: 1.5) { () -> String? in
            if tab.isClosed { throw AgentDriveGuard.closed }
            return state.uploadAnswer
        }
        guard let answer = answered else {
            throw AgentError(code: .pageError, message: "The page didn't ask for files after the click.",
                             nextStep: "Check that \(target.ref) is the file input (or its button), then read the page.")
        }
        if answer != "ok" {
            throw AgentError(code: .notGranted, message: "The upload was refused: \(answer).", nextStep: "Read the page, then try again.")
        }
        let names = files.map(\.url.lastPathComponent)
        return "select \(target.ref) → uploaded \(names.count == 1 ? names[0] : "\(names.count) files (\(names.joined(separator: ", ")))")"
    }

    /// The open-panel hook for agent tabs: never the real panel. A page's request gets the armed files (checked again: a path
    /// that leads to another file now is refused, and so is another site than the one the user was asked about) or nothing.
    func answerOpenPanel(_ tab: WebKitTab, parameters: WKOpenPanelParameters, site: String?,
                         completion: @escaping @MainActor ([URL]?) -> Void) {
        defer { AgentTabEvents.signal(tab.id) }  // the upload's wait reads the answer
        guard let actions = states[tab.id]?.actions else { completion(nil); return }
        guard let armed = actions.armedUpload, Date().timeIntervalSince(armed.armedAt) < 10 else {
            actions.uploadAnswer = "the page asked for files by itself"
            completion(nil)
            return
        }
        actions.armedUpload = nil
        func refuse(_ why: String) {
            actions.uploadAnswer = why
            completion(nil)
        }
        let urls = armed.files.map(\.url)
        switch AgentUploadPolicy.files(at: urls.map(\.path), folders: uploadFolders?(AgentTabID(tab.id)) ?? []) {
        case .failure(let error):
            refuse(error.message)
        case .success(let now):
            // What was asked about may go in; what a shared folder held must still be in one.
            guard zip(armed.files, now).allSatisfy({ $0.url == $1.url && $0.stamp == $1.stamp && (!$0.isShared || $1.isShared) }) else {
                return refuse("a file changed meanwhile")
            }
            guard armed.site == nil || armed.site == site else { return refuse("another site asked for the file") }
            guard urls.count == 1 || parameters.allowsMultipleSelection else { return refuse("the page takes one file") }
            actions.uploadAnswer = "ok"
            completion(urls)
        }
    }

    // MARK: key

    func key(_ id: AgentTabID, _ key: String) async throws -> AgentActionReply {
        try await performAction(id, allowingPrompt: true, realInput: true) { ctx in try await self.doKey(ctx, key) }
    }

    private func answerDialog(_ prompt: TabPrompt, ctx: AgentActionContext, accept: Bool) throws -> String {
        let text = prompt.effectText
        var answer: String?
        if accept, case .textInput(let defaultText) = prompt.kind { answer = ctx.state.actions.promptText ?? defaultText }
        ctx.state.actions.promptText = nil
        prompt.resolve(accepted: accept, text: answer, answered: true)
        return "\(accept ? "accepted" : "dismissed") \(text)"
    }

    private func doKey(_ ctx: AgentActionContext, _ keyText: String) async throws -> String {
        guard let key = AgentInput.parse(keyText) else {
            throw AgentError(code: .invalidArguments, message: "\(Self.quoted(keyText, 40)) isn't a key.",
                             nextStep: "Use names like Enter, Escape, Tab, ArrowDown, Backspace, a, or combinations like Shift+Tab, Meta+A.")
        }
        if AgentInput.isClipboardKey(key) {
            throw AgentError(code: .invalidArguments, message: "Copy, cut and paste aren't available to agents.",
                             nextStep: "Use `type` to enter text.")
        }
        // (QA) WebKit hands a ⌘ key the page didn't use to the main menu, so ⌘N / ⌘W / ⌘T … would run Aere's own commands
        // (windows opened, tabs closed). Only ⌘A and ⌘Z / ⇧⌘Z (taken back when unused, `AgentInput.takeBack`) and ⌘ with a named key
        // (arrows, Backspace: text editing) are sent.
        if key.modifiers.contains(.command), key.name.count == 1, !["a", "z"].contains(key.name.lowercased()) {
            throw AgentError(code: .invalidArguments, message: "\(Self.quoted(keyText, 40)) is a browser shortcut, not a page key.",
                             nextStep: "Command shortcuts other than Meta+A and Meta+Z aren't sent; click the control instead.")
        }
        if let prompt = blockingPrompt(ctx.tab) {
            try ctx.ensureStillDriving("dialog")
            switch key.name.lowercased() {
            case "enter", "return": return "key \(keyText) → " + (try answerDialog(prompt, ctx: ctx, accept: true))
            case "escape", "esc": return "key \(keyText) → " + (try answerDialog(prompt, ctx: ctx, accept: false))
            default: throw dialogError(prompt)
            }
        }
        let tab = ctx.tab
        _ = try webViewForInput(tab)
        try await refuseKeyIntoSecret(key, tab: tab)
        let inputs = try await actionsCall("inputs()", in: tab)
        let baseline = (inputs["mouseup"] as? Int ?? 0, inputs["keyup"] as? Int ?? 0)
        try ctx.ensureStillDriving("key")
        AgentInput.press(key, in: try webViewForInput(tab))
        await awaitInput(tab, frame: .main, key: true, baseline: baseline)
        return "key \(keyText)"
    }

    // MARK: scroll

    func scroll(_ id: AgentTabID, ref: AgentRef?, direction: AgentScrollDirection, amount: Double?) async throws
        -> AgentActionReply {
        try await performAction(id) { ctx in try await self.doScroll(ctx, ref: ref, direction: direction, amount: amount) }
    }

    private func doScroll(_ ctx: AgentActionContext, ref: AgentRef?, direction: AgentScrollDirection, amount: Double?) async throws -> String {
        if let ref, amount == nil {
            let target = try await locate(ref, ctx: ctx, scroll: true, hit: false)
            return "scroll \(target.ref) into view"
        }
        let tab = ctx.tab
        var frame = AgentFrameHandle.main
        var local: String?
        if let ref {
            let resolved = try await resolve(ref, in: tab)
            frame = resolved.frame
            local = resolved.localRef
        }
        let viewport = try await actionsCall("viewport()", in: tab, frame: frame)
        let width = (viewport["w"] as? Double) ?? 800, height = (viewport["h"] as? Double) ?? 600
        let vertical = direction == .up || direction == .down
        let distance = min(20_000, max(1, abs(amount ?? (vertical ? height : width) * 0.8)))
        let sign: Double = (direction == .up || direction == .left) ? -1 : 1
        let dx = vertical ? 0 : sign * distance, dy = vertical ? sign * distance : 0
        var arguments: [String: Any] = ["dx": dx, "dy": dy]
        arguments["ref"] = local ?? NSNull()
        try ctx.ensureStillDriving("scroll")
        let answer = try await actionsCall("scrollBy(args.ref, args.dx, args.dy)", in: tab, frame: frame, arguments: arguments)
        guard answer["ok"] as? Bool == true else {
            if answer["reason"] as? String == "not-scrollable", let ref {
                throw AgentError(code: .invalidArguments, message: "\(ref) doesn't scroll.",
                                 nextStep: "Scroll the page (no ref) or pick the scrolling container.")
            }
            throw staleError(ref ?? "b0", nearest: answer["nearest"] as? String, prefix: frame.refPrefix)
        }
        let before = answer["before"] as? [String: Any], after = answer["after"] as? [String: Any]
        let axis = vertical ? "y" : "x"
        let from = Int((before?[axis] as? Double) ?? 0), to = Int((after?[axis] as? Double) ?? 0)
        let limit = Int((answer[vertical ? "maxY" : "maxX"] as? Double) ?? 0)
        let moved = from == to ? " (already at the \(sign < 0 ? "start" : "end"))" : " (\(axis) \(from) → \(to) of \(limit))"
        return "scroll \(ref.map { "\($0) " } ?? "")\(direction.rawValue) \(Int(distance))px\(moved)"
    }

    // MARK: wait

    func wait(_ id: AgentTabID, for condition: AgentWaitCondition, timeout: TimeInterval) async throws -> AgentActionReply {
        try await performAction(id) { ctx in try await self.doWait(ctx, condition: condition, timeout: timeout) }
    }

    // MARK: batch

    /// Runs with the frame filter of the tab's last read.
    func batch(_ id: AgentTabID, steps: [AgentStep]) async throws -> AgentActionReply {
        try await batch(id, steps: steps, change: .keep)
    }

    /// (Integration) `batch` under an explicit frame filter (also becomes the tab's filter): the final diff leaves the
    /// text of ungranted frames out.
    func batch(_ id: AgentTabID, steps: [AgentStep], allowedFrameOrigins: Set<String>?) async throws -> AgentActionReply {
        try await batch(id, steps: steps, change: .set(allowedFrameOrigins))
    }

    func batch(_ id: AgentTabID, steps: [AgentStep], allowedFrameOrigins: Set<String>?, checkLate: @escaping AgentLateStepCheck)
        async throws -> AgentActionReply {
        try await batch(id, steps: steps, change: .set(allowedFrameOrigins), checkLate: checkLate)
    }

    private func batch(_ id: AgentTabID, steps: [AgentStep], change: AgentFrameFilterChange,
                       checkLate: AgentLateStepCheck? = nil) async throws -> AgentActionReply {
        guard !steps.isEmpty, steps.count <= 50 else {
            throw AgentError(code: .invalidArguments, message: "A batch has 1 to 50 steps.", nextStep: "Pass `steps`.")
        }
        let ctx = try await beginAction(id, allowingPrompt: true)
        try ctx.ensureStillDriving("begin")
        if steps.contains(where: { [.click, .hover, .drag, .type, .fill, .select, .key].contains($0.tool) }) { await hostForInput(ctx.tab) }
        if case .set(let filter) = change { setFrameFilter(filter, state: ctx.state) }
        let observer = AgentGateObserver.shared
        let gateMark = observer.begin()
        defer { observer.end(gateMark) }
        ctx.gateMark = gateMark
        var done: [String] = []
        // (Review round, #1676) The session authorized every step against the page the batch starts on: once a step
        // takes the tab to another site, the rest isn't run (it was never checked against that site's grants).
        let startOrigin = Self.mainDocumentOrigin(ctx.tab)
        for (index, step) in steps.enumerated() {
            do {
                try ctx.ensureStillDriving("batch.step")  // (Review round, #1645)
                let fragment = try await untilTabCloses(ctx.tab) {
                    try await self.runStep(try await self.lateNamed(step, index: index, ctx: ctx, check: checkLate), ctx: ctx)
                }
                done.append(fragment)
                if index < steps.count - 1 {
                    // Between steps: a short settle (a navigation is waited for), not the full one.
                    await settle(ctx, quiet: 30, cap: 300, paint: false)
                    // (2026-12-18, card waits) A step that asked about leaving the page waits for the person's answer.
                    if try await awaitPageQuestions(ctx) == true { await settleAfterAllow(ctx, quiet: 30, cap: 300, paint: false) }
                    let now = await originAfterStep(ctx, start: startOrigin)
                    if let startOrigin, now != startOrigin {
                        let failure = "error batch stopped after step \(index + 1) of \(steps.count): the page moved to another site "
                            + "(\(now.map(AgentOrigin.display) ?? "no address")), and the remaining \(steps.count - index - 1) step"
                            + "\(steps.count - index - 1 == 1 ? " was" : "s were") checked only against \(AgentOrigin.display(startOrigin)). "
                            + "Read the page, then send the rest as a new call. Done: \(done.joined(separator: "; "))."
                        return try await finishAction(ctx, fragment: "", failure: failure)
                    }
                }
            } catch let error as AgentError {
                // Stopped, taken over or cancelled: no reply is computed (no settle, no diff on the user's tab).
                if [.paused, .cancelled].contains(error.code) || Task.isCancelled { throw error }
                let name = step.ref.map { "\(step.tool.rawValue) \($0)" } ?? step.tool.rawValue
                var failure = "error batch step \(index + 1) of \(steps.count) (\(name)): \(error.message)"
                if let next = error.nextStep { failure += " \(next)" }
                if !done.isEmpty { failure += " Done before: \(done.joined(separator: "; "))." }
                return try await finishAction(ctx, fragment: "", failure: failure)
            }
        }
        return try await finishAction(ctx, fragment: "batch \(steps.count): " + done.joined(separator: "; "))
    }

    /// Where the main document is after a batch step: an allowed main-frame navigation to another origin since the
    /// batch began counts at once (it may not have committed yet); a load still in flight is waited for (≤ 2 s).
    private func originAfterStep(_ ctx: AgentActionContext, start: String?) async -> String? {
        guard let start else { return Self.mainDocumentOrigin(ctx.tab) }
        for event in AgentGateObserver.shared.events(for: ctx.tab.id, from: ctx.gateMark)
        where event.isMainFrame && event.outcome == .allowed && [.navigation, .formSubmission, .redirect].contains(event.kind) {
            if let origin = event.url.flatMap({ AgentOrigin.string(of: $0) }), origin != start { return origin }
        }
        let deadline = Date().addingTimeInterval(2)
        while ctx.tab.state.isLoading, Self.mainDocumentOrigin(ctx.tab) == start, Date() < deadline, !ctx.tab.isClosed, !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(10))
        }
        return Self.mainDocumentOrigin(ctx.tab)
    }

    /// The main document's origin (the committed address), nil without one.
    static func mainDocumentOrigin(_ tab: WebKitTab) -> String? {
        (tab.webView?.url ?? tab.state.url).flatMap { AgentOrigin.string(of: $0) }
    }

    private func runStep(_ step: AgentStep, ctx: AgentActionContext) async throws -> String {
        func need<T>(_ value: T?, _ name: String) throws -> T {
            guard let value else {
                throw AgentError(code: .invalidArguments, message: "\(step.tool.rawValue) needs `\(name)`.", nextStep: nil)
            }
            return value
        }
        switch step.tool {
        case .click: return try await doClick(ctx, ref: try need(step.ref, "ref"), double: step.double ?? false)
        case .hover: return try await doHover(ctx, ref: try need(step.ref, "ref"))
        case .drag: return try await doDrag(ctx, ref: try need(step.ref, "ref"), to: try need(step.to, "to"), place: step.place)
        case .type:
            // A step without a ref answers the page's prompt() dialog.
            return try await doType(ctx, ref: step.ref ?? "b0", text: try need(step.text, "text"), submit: step.submit ?? false, edit: step.textEdit)
        case .fill:
            return try await doFill(ctx, fields: try need(step.fields, "fields"))
        case .select: return try await doSelect(ctx, ref: try need(step.ref, "ref"), values: try need(step.values, "values"))
        case .key: return try await doKey(ctx, try need(step.key, "key"))
        case .scroll: return try await doScroll(ctx, ref: step.ref == nil ? nil : try need(step.ref, "ref"), direction: step.direction ?? .down, amount: step.amount)
        case .wait: return try await doWait(ctx, condition: try need(step.wait, "wait"), timeout: step.timeout ?? 10)
        default:
            throw AgentError(code: .invalidArguments, message: "\(step.tool.rawValue) can't run inside a batch.",
                             nextStep: "A batch runs click, hover, drag, type, fill, select, key, scroll and wait.")
        }
    }

    // MARK: Developer data

    func console(_ id: AgentTabID, since: Int?) async throws -> AgentLogPage {
        try await devData(id).console.page(since: since)
    }

    func network(_ id: AgentTabID, since: Int?) async throws -> AgentLogPage {
        try await devData(id).network.page(since: since)
    }

    /// (Review round, #1674) Only the entries of frames whose origin is in `allowedFrameOrigins` (as `read`).
    func console(_ id: AgentTabID, since: Int?, allowedFrameOrigins: Set<String>?) async throws -> AgentLogPage {
        try await devData(id).console.page(since: since, allowedOrigins: allowedFrameOrigins)
    }

    func network(_ id: AgentTabID, since: Int?, allowedFrameOrigins: Set<String>?) async throws -> AgentLogPage {
        try await devData(id).network.page(since: since, allowedOrigins: allowedFrameOrigins)
    }

    private func devData(_ id: AgentTabID) async throws -> AgentDevData {
        purgeClosedTabs()
        let tab = try webTab(id)
        if states[tab.id] == nil { try await attach(id) }
        guard let state = states[tab.id] else {
            throw AgentError(code: .internalError, message: "Tab \(id) could not be attached.", nextStep: "Try again.")
        }
        await flushDevData(tab, state: state)
        return state.actions.dev
    }

    /// (Review round 2026-12-11, #1698) Entries wait up to 60 ms in the page before they are sent in a batch: ask every
    /// known frame to send what it holds now (its messages arrive before the call's answer), so a log written just
    /// before the call is in it. Never injects anything (a frame without the developer data has nothing to send).
    private func flushDevData(_ tab: WebKitTab, state: AgentDriverTabState) async {
        guard tab.webView != nil else { return }
        var handles = [AgentFrameHandle.main]
        handles += state.frames.values.sorted { $0.id < $1.id }.map { AgentFrameHandle(id: $0.id, info: $0.info) }
        for handle in handles {
            _ = try? await evaluate("if (globalThis.__aereAgentDevData && globalThis.__aereAgentDevData.flush) "
                                    + "{ globalThis.__aereAgentDevData.flush(); } return true;", in: tab, frame: handle)
        }
    }

    /// A message from an attached tab's agent world about the console or the network (`AgentFrameHelloRouter`).
    func devDataMessage(_ tab: WebKitTab, body: Any, origin: String? = nil) {
        guard tab.isAgentControlled, let state = states[tab.id] else { return }
        devDataMessageCount += 1
        // (Integration) Console switch off: nothing of the console (calls, JS errors, failed loads) is collected; the
        // network log stays.
        if let message = body as? [String: Any], message["type"] as? String == "console",
           !AereSettings.shared.agentsConsoleCapture { return }
        state.actions.dev.receive(body, origin: origin)
    }
}

extension AgentDriver {
    /// (Integration) Starts watching Settings ▸ Agents ▸ console switch (called once at launch).
    func observeConsoleSetting() {
        consoleCaptureWasOn = AereSettings.shared.agentsConsoleCapture
        NotificationCenter.default.addObserver(forName: AereSettings.didChangeNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { AgentDriver.shared.consoleSettingMayHaveChanged() }
        }
    }

    /// Rebuilds every attached tab's scripts when the switch changed (the page-world capture is added or left out from
    /// the next document on) and, turning off, tells the capture already running in the current documents to stop.
    func consoleSettingMayHaveChanged() {
        let now = AereSettings.shared.agentsConsoleCapture
        guard now != consoleCaptureWasOn else { return }
        consoleCaptureWasOn = now
        for uuid in states.keys {
            guard let tab = AgentTabLookup.tab(AgentTabID(uuid)), !tab.isClosed else { continue }
            AerePageFeatures.refreshUserScripts(of: tab)
            guard !now, let state = states[uuid] else { continue }
            var handles = [AgentFrameHandle.main]
            handles += state.frames.values.map { AgentFrameHandle(id: $0.id, info: $0.info) }
            for handle in handles {
                Task { @MainActor in
                    _ = try? await self.evaluate("window.dispatchEvent(new CustomEvent('__aere_agent_console_off')); return true;",
                                                 in: tab, frame: handle)
                }
            }
        }
    }
}
