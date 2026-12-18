//
//  AgentNavigationPolicy.swift
//  Aere Browser
//
//  (M18 Phase 2, grants-enforcement) The checks: `authorize` / `authorizeNavigation` (before a session's tool runs) and
//  the navigation gate (`AgentNavigationHooks.gate`, for everything the PAGE does in an agent tab: links, scripts,
//  redirects, pop-ups, forms, downloads, frames). Both ask the same questions of the same grants.
//
//  Gate rules (docs/features/m18-agent-safety.md "Enforcement"):
//    main frame navigation / GET form : hard blocks, then read on the destination, else ask the user (card)
//    redirect                         : hard blocks, then read on the destination, else DENY (no card)
//    pop-up / new tab                 : hard blocks, then read on the destination, else DENY; the child joins the session
//    POST (any kind)                  : act on the DESTINATION origin (a cross-origin POST is an act there, even when the
//                                       page has act); read-only destinations ask for act, others are denied
//    subframe navigation              : allowed unless hard-blocked (actions inside frames are checked by origin later)
//    external scheme                  : always denied
//    download                         : always asks (download card)
//

import AppKit
import Foundation

extension AgentSafety {
    // MARK: Tool calls

    func authorizeNavigation(to url: URL, in tab: WebKitTab?, session: any AgentSessionContext) async throws -> AgentAuthorization {
        guard isEnabled else { throw AgentError(code: .agentsOff, message: "Agents are switched off in Settings.") }
        if tab?.profile.isIncognito == true {
            throw Self.blocked("Agents never work in private windows.")
        }
        if let reason = AgentHardBlocks.reason(for: url) { throw Self.blocked(reason) }
        guard let origin = AgentOrigin.string(of: url) else { return .notNeeded }  // about:blank
        if let tab { strict.attach(tab, session: session.id) }
        return try await ensure(origin: origin, needed: .read, tab: tab, session: session, tool: .navigate, leasing: true)
    }

    func authorize(_ step: AgentStep, on tab: WebKitTab, session: any AgentSessionContext) async throws -> AgentAuthorization {
        guard isEnabled else { throw AgentError(code: .agentsOff, message: "Agents are switched off in Settings.") }
        if tab.profile.isIncognito { throw Self.blocked("Agents never work in private windows.") }
        switch step.tool {
        case .navigate:
            guard let text = step.url, let url = URL(string: text) else {
                throw AgentError(code: .invalidArguments, message: "navigate needs an http(s) address.", nextStep: "Pass a full address like https://example.com/.")
            }
            return try await authorizeNavigation(to: url, in: tab, session: session)
        case .tabs, .handoff, .batch:
            return .notNeeded
        default:
            break
        }
        guard let needed = Self.neededLevel(for: step.tool) else { return .notNeeded }
        if step.tool == .run, !runAllowed.contains(session.id) {
            throw Self.blocked("run is off for this session; the user can allow it in Settings > Agents.",
                               next: "Use click, type or fill instead, or ask the user to allow run in Settings > Agents.")
        }
        strict.attach(tab, session: session.id)

        // The page on screen.
        let page = pageURL(of: tab)
        if let page, let reason = AgentHardBlocks.reason(for: page) { throw Self.blocked(reason) }
        let pageOrigin = page.flatMap { AgentOrigin.string(of: $0) }
        if pageOrigin == nil {
            if needed == .act { throw Self.blocked("There is no page to act on yet.", next: "Navigate to a page first.") }
            return .notNeeded
        }

        // Watch mode: banking, health and government sites are only acted on while the tab is in front
        // (`AgentWatchMode.isInFront`, review round, #1686: the agent window behind the user's windows, the off-screen
        // input host and a folded monitor don't count).
        if let host = pageOrigin.flatMap(AgentOrigin.host(of:)) {
            let watch = AgentHardBlocks.isWatchModeHost(host)
            if tab.state.agentControl?.watchMode != watch { tab.state.agentControl?.watchMode = watch }
            if watch, needed == .act, !AgentWatchMode.isInFront(tab) {
                throw Self.blocked("Watch mode: this site (\(host)) is only acted on while its tab is in front.",
                                   next: "Ask the user to bring the tab to the front, then try again.")
            }
        }

        // Keys that type a character would reach whatever field has focus, password fields included.
        if step.tool == .key, let key = step.key, Self.isPrintableKey(key) {
            throw Self.blocked("Aere doesn't send single characters as keys: they could land in a password, card or code field.",
                               next: "Use type on the field you mean.")
        }

        // Refs: where they live and what they are.
        var frameChecks: [String: AgentGrantLevel] = [:]
        let refs: [AgentRef] = {
            if step.tool == .fill { return (step.fields ?? []).map(\.ref) }
            return step.ref.map { [$0] } ?? []
        }()
        let types = step.tool == .type || step.tool == .fill
        if !refs.isEmpty {
            var describable = AgentServices.shared.driver != nil
            for ref in refs where describable {
                let target: AgentTargetInfo
                do {
                    target = try await AgentServices.shared.driver!.target(AgentTabID(tab.id), ref: ref)
                } catch let error as AgentError where error.code == .unsupported {
                    describable = false  // the driver can't describe refs (its default): fail closed below
                    break
                }
                fieldKinds[tab.id, default: [:]][ref] = target.fieldKind
                if types, [.password, .card, .oneTimeCode].contains(target.fieldKind) {
                    throw AgentError.sensitiveField
                }
                guard let frame = target.frameOrigin.flatMap(AgentOrigin.normalized) else {
                    throw Self.blocked("That element is in a frame with no readable origin (sandboxed or opaque).",
                                       next: "Pick an element in the main page.")
                }
                if let url = URL(string: frame), let reason = AgentHardBlocks.reason(for: url) { throw Self.blocked(reason) }
                frameOrigins[tab.id, default: [:]][ref] = frame
                if frame != pageOrigin { frameChecks[frame] = needed }
                // (Security audit 2026-12-12) Watch mode follows the element's site too: a framed banking / health /
                // government page inside an ordinary page is only acted on while the tab is in front.
                if needed == .act, frame != pageOrigin, let frameHost = AgentOrigin.host(of: frame),
                   AgentHardBlocks.isWatchModeHost(frameHost), !AgentWatchMode.isInFront(tab) {
                    throw Self.blocked("Watch mode: this frame's site (\(frameHost)) is only acted on while its tab is in front.",
                                       next: "Ask the user to bring the tab to the front, then try again.")
                }
            }
            if !describable, types {
                throw Self.blocked("Aere can't tell what kind of field this is, so it won't type into it.",
                                   next: "Ask the user to type it (handoff).")
            }
        }

        // Grants: the page's origin, then each frame's.
        var authorization = try await ensure(origin: pageOrigin!, needed: needed, tab: tab, session: session, tool: step.tool)
        for (frame, level) in frameChecks.sorted(by: { $0.key < $1.key }) {
            authorization = try await ensure(origin: frame, needed: level, tab: tab, session: session, tool: step.tool)
        }
        authorizedOrigins[tab.id] = Set([pageOrigin!] + frameChecks.keys)
        return authorization
    }

    /// A key whose press types a character: one character with no ⌘ / ⌃ (⌥ still types one: ⌥a is "å"), "+" and
    /// "Shift++" included. Named keys (Space, Enter, …) aren't refused here; the driver refuses any key that can put
    /// text into a password, card or one-time-code field right before pressing it (review round, #1671).
    nonisolated static func isPrintableKey(_ key: String) -> Bool {
        let trimmed = key.trimmingCharacters(in: .whitespaces)
        var parts = trimmed.split(separator: "+", omittingEmptySubsequences: false).map(String.init)
        if trimmed.hasSuffix("+") {
            // "+" alone or "…++": the last part is the plus sign itself.
            guard trimmed == "+" || trimmed.hasSuffix("++") else { return false }
            parts = trimmed.dropLast().split(separator: "+", omittingEmptySubsequences: true).map(String.init) + ["+"]
        }
        guard let last = parts.last, last.count == 1 else { return false }
        let modifiers = Set(parts.dropLast().map { $0.lowercased() })
        if !modifiers.isDisjoint(with: ["meta", "cmd", "command", "super", "control", "ctrl"]) { return false }
        return !(last.unicodeScalars.first.map { CharacterSet.controlCharacters.contains($0) } ?? true)
    }

    // MARK: The gate

    /// WebKit asks the opener's policy for a link into a new window with no target frame: that is a pop-up.
    static func normalized(_ request: AgentNavigationRequest) -> AgentNavigationRequest {
        guard request.kind == .navigation || request.kind == .formSubmission, request.targetFrame == nil, request.navigationType != nil else { return request }
        var copy = request
        copy.kind = .popup
        return copy
    }

    func gateKey(_ tab: WebKitTab, _ request: AgentNavigationRequest) -> String {
        "\(ObjectIdentifier(tab).hashValue)|\(request.kind.rawValue)|\(request.isMainFrame)|\(request.url?.absoluteString ?? "")"
    }

    private func isPost(_ request: AgentNavigationRequest) -> Bool {
        guard let method = request.httpMethod?.uppercased() else { return false }
        return method != "GET" && method != "HEAD"
    }

    func decide(_ tab: WebKitTab, _ original: AgentNavigationRequest) -> AgentNavigationDecision {
        let request = Self.normalized(original)
        let key = gateKey(tab, request)
        func deny(_ reason: String) -> AgentNavigationDecision {
            gateNotes[key] = GateNote(decision: "denied:\(reason)")
            return .deny(reason: reason)
        }
        func allow(_ scope: AgentGrantScope?) -> AgentNavigationDecision {
            gateNotes[key] = GateNote(decision: "allowed", scope: scope)
            return .allow
        }
        guard isEnabled else { return deny("Agents are switched off.") }
        guard let session = session(of: tab) else { return deny("no agent session behind this tab") }
        guard !tab.profile.isIncognito else { return deny("private windows are never driven by agents") }
        if request.kind == .externalScheme { return deny("opening other apps is never allowed") }
        guard let url = request.url else { return deny("no address") }
        if let reason = AgentHardBlocks.reason(for: url, isSubframe: !request.isMainFrame) { return deny(reason) }

        // Subframes: loading is fine (their actions are checked by frame origin), GET and POST alike for GET; a POST needs act.
        let post = isPost(request)
        guard let origin = AgentOrigin.string(of: url) else {
            // about:blank / about:srcdoc: inert.
            return request.kind == .popup ? deny("a pop-up with no address isn't allowed") : allow(nil)
        }
        if post {
            if let cover = grants.coverage(origin: origin, needed: .act, session: session) {
                grants.consume(cover, origin: origin, session: session.id)
                return allow(cover.scope)
            }
            // A site the agent holds no grant on at all can't be asked about from a form (nothing the user chose put it
            // there); a site it may read can be asked for act, except from a redirect or pop-up (no card there).
            guard grants.heldLevel(origin: origin, session: session) == .read, request.kind != .popup, request.kind != .redirect else {
                return deny("a form POST to \(AgentOrigin.display(origin)) needs act there, which the user hasn't allowed")
            }
            return .askUser(reason: "a form wants to send data to \(AgentOrigin.display(origin))")
        }
        // A download always asks, whatever the origin holds: a file lands on the user's disk.
        if request.kind == .download { return .askUser(reason: "download from \(AgentOrigin.display(origin))") }
        if !request.isMainFrame && request.kind != .popup { return allow(nil) }

        if let cover = grants.coverage(origin: origin, needed: .read, session: session) {
            grants.consume(cover, origin: origin, session: session.id)
            return allow(cover.scope)
        }
        if hasLease(origin, session: session.id) { return allow(nil) }
        switch request.kind {
        case .redirect:
            return deny("redirect to \(AgentOrigin.display(origin)), which the user hasn't allowed")
        case .popup:
            return deny("pop-up to \(AgentOrigin.display(origin)), which the user hasn't allowed")
        case .download:
            return .askUser(reason: "download from \(AgentOrigin.display(origin))")
        case .navigation, .formSubmission:
            return .askUser(reason: "\(AgentOrigin.display(origin)) isn't allowed yet")
        case .externalScheme:
            return deny("opening other apps is never allowed")
        }
    }

    /// The card for a gate question; `completion(true)` lets the navigation go on.
    func askForNavigation(_ tab: WebKitTab, _ original: AgentNavigationRequest, reason: String,
                          completion: @escaping @MainActor (Bool) -> Void) {
        let request = Self.normalized(original)
        let key = gateKey(tab, request)
        guard let session = session(of: tab), let url = request.url, let origin = AgentOrigin.string(of: url) else {
            gateNotes[key] = GateNote(decision: "denied:\(reason)", asked: "deny")
            return completion(false)
        }
        let post = isPost(request)
        let question: AgentGrantQuestion
        if request.kind == .download {
            // (Security audit 2026-12-12) Page-chosen: one line with no bidi / control characters, so "invoice<U+202E>fdp.exe"
            // can't read as "invoiceexe.pdf" on the card.
            let name = AgentUntrustedText.line(url.lastPathComponent, limit: 80)
            question = .download(origin: origin, fileName: name.isEmpty ? "a file" : name)
        } else if post {
            question = .act(origin: origin)
        } else {
            question = .open(origin: origin)
        }
        let needed: AgentGrantLevel = post ? .act : .read
        // (2026-12-18, card waits) Only a question about the tab's own page holds the agent's call (an action waits for it).
        let holdsCall = request.isMainFrame && [.navigation, .redirect, .formSubmission].contains(request.kind)
        presenter.enqueue(question, tab: tab, session: session.id, agent: session.agent.displayName,
                          holdsCall: holdsCall) { [weak self] answer in
            guard let self else { return completion(false) }
            var note = GateNote(decision: "allowed", asked: answer.auditWord)
            switch answer {
            case .deny:
                note.decision = "denied:the user said no"
                self.gateNotes[key] = note
                completion(false)
            case .allow(let level, let scope):
                if case .download = question {
                    note.scope = .once
                } else {
                    note.scope = scope
                    _ = self.record(answer, origin: origin, session: session)
                    if scope == .once { self.setLease(origin, session: session.id) }
                }
                let covers = level.covers(needed)
                if !covers { note.decision = "denied:the user allowed less than this needs" }
                self.gateNotes[key] = note
                completion(covers)
            }
        }
    }

    /// Every decision taken: one audit row.
    func didDecide(_ tab: WebKitTab, _ original: AgentNavigationRequest, _ allowed: Bool) {
        let request = Self.normalized(original)
        guard isEnabled, let session = session(of: tab) else { return }
        let key = gateKey(tab, request)
        let note = gateNotes.removeValue(forKey: key)
        // (WebContentServices re-checks a tab's content rule lists when a main-frame navigation starts and changes only
        // its own lists; strict mode's list is re-added through `AgentNavigationHooks.contentRuleListsDidReset` each
        // time, in the same turn, which keeps it on a new web view too.)
        var decision = note?.decision ?? (allowed ? "allowed" : "denied:blocked")
        if !allowed, request.isMainFrame, request.kind != .download {
            noteMainFrameDenial(tab, reason: decision.hasPrefix("denied:") ? String(decision.dropFirst("denied:".count)) : "the navigation was refused")
        }
        if let asked = note?.asked { decision = "asked:\(asked)" }
        let isPrivate = tab.profile.isIncognito
        writeAudit(session: session, tool: .navigate, origin: isPrivate ? nil : request.url.flatMap { AgentOrigin.string(of: $0) },
                   action: isPrivate ? "gate \(request.kind.rawValue) (private window)"
                       : AgentAuditText.gateAction(request.kind, request.url, isMainFrame: request.isMainFrame),
                   decision: decision, scope: note?.scope, profileID: session.profileID)
    }
}
