//
//  AgentNavigationPolicy.swift
//  Aere Browser
//
//  (M18 Phase 2, grants-enforcement) The checks: `authorize` / `authorizeNavigation` (before a session's tool runs) and
//  the navigation gate (`AgentNavigationHooks.gate`, for everything the PAGE does in an agent tab: links, scripts,
//  redirects, pop-ups, forms, downloads, frames). Both ask the same questions of the same grants.
//
//  Gate rules (docs/features/m18-agent-safety.md "Enforcement"):
//    a shop's checkout (main frame)   : the person's OK for this order, else ask the user (AgentSafety+Checkout.swift)
//    main frame navigation / GET form : hard blocks, then read on the destination, else ask the user (card)
//    redirect                         : hard blocks, then read on the destination, else ask the user (card)
//    pop-up / new tab                 : hard blocks, then read on the destination, else DENY; the child joins the session
//    POST (any kind)                  : act on the DESTINATION origin (a cross-origin POST is an act there, even when the
//                                       page has act); read-only destinations ask for act, others are denied
//    subframe navigation              : allowed unless hard-blocked (actions inside frames are checked by origin later)
//    external scheme                  : always denied
//    another Mac's agent (`guestOf`)  : never this Mac's own localhost, by any of the above, nor a frame of the network this Mac
//                                       is in (`guestRefusal`)
//    download                         : always asks (download card); a text file the agent itself opened is shown instead
//                                       (`showsAsText`)
//
//  (Lend a tab, review 2) A tab the person lent while they use it themselves (the agent paused there: they clicked or
//  typed in the page, or pressed Stop) is let through like any tab of theirs, with no card and no grant: their own
//  browsing. Leases are per session AND lent tab, so the agent's own tab's lease never opens the person's tab.
//

import AereAgentKit
import AppKit
import Foundation

extension AgentSafety {
    // MARK: Tool calls

    func authorizeNavigation(to url: URL, in tab: WebKitTab?, session: any AgentSessionContext) async throws -> AgentAuthorization {
        guard isEnabled else { throw AgentError(code: .agentsOff, message: "Agents are switched off in Settings.") }
        if tab?.profile.isIncognito == true {
            throw Self.blocked("Agents never work in private windows.")
        }
        let isCheckout = AgentHardBlocks.isCheckout(url)
        if !isCheckout, let reason = AgentHardBlocks.reason(for: url) { throw Self.blocked(reason) }
        if let reason = guestRefusal(url, session: session) { throw Self.blocked(reason) }
        guard let origin = AgentOrigin.string(of: url) else { return .notNeeded }  // about:blank
        try await followStrictSettingOrStop(session)
        if let tab { strict.attach(tab, session: session.id) }
        return try await ensure(origin: origin, needed: .read, tab: tab, session: session, tool: .navigate, leasing: !isCheckout,
                                lentTab: lentKey(tab), checkout: isCheckout ? .opening : nil)
    }

    func authorize(_ step: AgentStep, on tab: WebKitTab, session: any AgentSessionContext) async throws -> AgentAuthorization {
        try await authorize(step, on: tab, session: session, covered: nil)
    }

    func authorize(_ step: AgentStep, on tab: WebKitTab, session: any AgentSessionContext, covered: AgentAuthorization?) async throws
        -> AgentAuthorization {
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
        try await followStrictSettingOrStop(session)
        // (Lend a tab, review) Only that lent tab's grants count on a tab the person lent (`lentKey`).
        let lent = lentKey(tab)
        if step.tool == .run, lent != nil {
            throw Self.blocked("run is never allowed on a tab the user lent: it is their own page and data.",
                               next: "Use click, type or fill instead.")
        }
        if step.tool == .run, !runAllowed.contains(session.id) {
            throw Self.blocked("run is off for this session; the user can allow it in Settings > Agents.",
                               next: "Use click, type or fill instead, or ask the user to allow run in Settings > Agents.")
        }
        strict.attach(tab, session: session.id)

        // The page on screen.
        let page = pageURL(of: tab)
        // (2026-12-22) A shop's checkout: the person's OK for this order, asked for below, whatever the site's grant.
        let isCheckout = page.map(AgentHardBlocks.isCheckout) ?? false
        if !isCheckout, let page, let reason = AgentHardBlocks.reason(for: page) { throw Self.blocked(reason) }
        addressDidChange(tab)
        if isCheckout, needed == .act, isLeavingCheckout(tab, session: session.id) {
            throw AgentError(code: .timeout, message: "The checkout's last step is still loading: the order may be on its way.",
                             nextStep: "Don't press anything again. Wait for the page (wait navigation), then read it.")
        }
        if isCheckout, step.tool == .run {
            throw Self.blocked("run is never allowed on a checkout.", next: "Use click, type or fill instead.")
        }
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
            return [step.ref, step.to].compactMap { $0 }  // drag: what is dragged and what it is dropped on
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
                if types || step.tool == .select, [.password, .card, .oneTimeCode].contains(target.fieldKind) {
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
        var authorization: AgentAuthorization
        if isCheckout {
            authorization = try await ensure(origin: pageOrigin!, needed: needed, tab: tab, session: session, tool: step.tool, lentTab: lent,
                                             checkout: .onPage)
        } else if let covered, covered.origin == pageOrigin, covered.level?.covers(needed) == true {
            authorization = covered
        } else {
            authorization = try await ensure(origin: pageOrigin!, needed: needed, tab: tab, session: session, tool: step.tool, lentTab: lent)
        }
        for (frame, level) in frameChecks.sorted(by: { $0.key < $1.key }) {
            authorization = try await ensure(origin: frame, needed: level, tab: tab, session: session, tool: step.tool,
                                             lentTab: lent)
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
            if request.isMainFrame, request.kind != .popup { mainFrameTargets[tab.id] = nil }
            return .deny(reason: reason)
        }
        func allow(_ scope: AgentGrantScope?, note: String = "allowed") -> AgentNavigationDecision {
            gateNotes[key] = GateNote(decision: note, scope: scope)
            if request.isMainFrame, request.kind != .popup, request.kind != .download, let url = request.url,
               let origin = AgentOrigin.string(of: url) {
                noteMainFrameTarget(tab, origin)
            }
            // (Lend a tab, review 3) Whose main-frame load this is (a redirect is a hop of the load already noted).
            if let id = self.session(of: tab)?.id { self.noteOpenedLoad(tab, request, session: id) }
            self.leavesCheckout(tab, request)
            if request.isMainFrame, request.kind != .popup, request.kind != .download, request.kind != .redirect {
                if note == Self.personBrowsingNote { agentMainFrameLoads.remove(tab.id) } else { agentMainFrameLoads.insert(tab.id) }
            }
            return .allow
        }
        guard isEnabled else { return deny("Agents are switched off.") }
        guard let session = session(of: tab) else { return deny("no agent session behind this tab") }
        guard !tab.profile.isIncognito else { return deny("private windows are never driven by agents") }
        // (Lend a tab, review 2) The person is using their lent tab themselves (the agent is paused there): their own
        // browsing goes on as in any tab of theirs (pop-ups, forms, downloads, other apps' links included), with no card
        // and no grant recorded. The agent's next call there is checked against the lent tab's own grants as ever.
        // (Review 3) Only once the PERSON took over (`isPersonBrowsing`; never after the agent's own handoff). A
        // pop-up their own click opens there is theirs too (`tabDidOpenChild`). A redirect of a main-frame load the
        // agent started before they took over is still the agent's: it is gated as before.
        let personBrowsing = isPersonBrowsing(tab)
        if request.kind == .popup {
            if personBrowsing, request.userInitiated { personOpenedPopups.insert(tab.id) } else { personOpenedPopups.remove(tab.id) }
        }
        if personBrowsing, !(request.kind == .redirect && request.isMainFrame && agentMainFrameLoads.contains(tab.id)) {
            // Their own next order isn't the one they allowed the agent.
            if request.isMainFrame, ![.popup, .download].contains(request.kind), !(request.url.map(AgentHardBlocks.isCheckout) ?? false) {
                checkoutPasses[tab.id] = nil
            }
            return allow(nil, note: Self.personBrowsingNote)
        }
        if request.kind == .externalScheme { return deny("opening other apps is never allowed") }
        let lent = lentKey(tab)  // (Lend a tab) a tab the person lent: only its own grants count
        guard let url = request.url else { return deny("no address") }
        if let reason = guestRefusal(url, isFrame: !request.isMainFrame && request.kind != .popup, isPopup: request.kind == .popup, session: session) { return deny(reason) }
        let isCheckout = AgentHardBlocks.isCheckout(url)
        if !isCheckout, let reason = AgentHardBlocks.reason(for: url, isSubframe: !request.isMainFrame) { return deny(reason) }

        // Subframes: loading is fine (their actions are checked by frame origin), GET and POST alike for GET; a POST needs act.
        let post = isPost(request)
        guard let origin = AgentOrigin.string(of: url) else {
            // about:blank / about:srcdoc: inert.
            return request.kind == .popup ? deny("a pop-up with no address isn't allowed") : allow(nil)
        }
        if isCheckout, let decision = decideCheckout(tab, request, url: url, origin: origin, post: post, session: session) {
            switch decision {
            case .allow: return allow(.once, note: "allowed:checkout the user allowed")
            case .ask(let reason): return .askUser(reason: reason)
            case .deny(let reason): return deny(reason)
            }
        }
        if post {
            // (2026-12-22) The form that places the order the person allowed, sent to the same shop.
            if request.isMainFrame, request.kind != .popup, checkoutPasses[tab.id]?.origin == origin,
               hasCheckoutPass(tab, session: session.id, level: .act) {
                return allow(.once, note: "allowed:checkout the user allowed")
            }
            if let cover = grants.coverage(origin: origin, needed: .act, session: session, lentTab: lent) {
                grants.consume(cover, origin: origin, session: session.id, lentTab: lent)
                return allow(cover.scope)
            }
            // A site the agent holds no grant on at all can't be asked about from a form (nothing the user chose put it
            // there); a site it may read can be asked for act, except from a redirect or pop-up (no card there).
            guard grants.heldLevel(origin: origin, session: session, lentTab: lent) == .read, request.kind != .popup,
                  request.kind != .redirect else {
                return deny("a form POST to \(AgentOrigin.display(origin)) needs act there, which the user hasn't allowed")
            }
            return .askUser(reason: "a form wants to send data to \(AgentOrigin.display(origin))")
        }
        // A download always asks, whatever the origin holds: a file lands on the user's disk.
        if request.kind == .download { return .askUser(reason: "download from \(AgentOrigin.display(origin))") }
        if !request.isMainFrame && request.kind != .popup { return allow(nil) }

        if let cover = grants.coverage(origin: origin, needed: .read, session: session, lentTab: lent) {
            grants.consume(cover, origin: origin, session: session.id, lentTab: lent)
            return allow(cover.scope)
        }
        if hasLease(origin, session: session.id, lentTab: lent) { return allow(nil) }
        switch request.kind {
        case .redirect:
            // (2026-12-18, Sanskar's call) A hop within the site the tab was let go to (iana.org → www.iana.org, never
            // https → http) is covered by that grant, which the new origin gets too; any other site asks on a card.
            if let source = mainFrameTargets[tab.id], Self.redirectStaysOnSite(from: source, to: origin),
               let carried = carryGrant(from: source, to: origin, session: session, lentTab: lent) {
                return allow(carried.scope, note: "allowed:same site as \(AgentOrigin.display(source))")
            }
            return .askUser(reason: "the page redirects to \(AgentOrigin.display(origin)), which isn't allowed yet")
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

    /// (2026-12-18, redirects) Whether a redirect from `source` to `target` (origins) stays on one site: the same
    /// registrable domain (Public Suffix List, `SiteIdentity`; "a.github.io" and "b.github.io" are two sites) and the
    /// same or a stronger scheme (http → https is fine, https → http never is). Only http(s).
    nonisolated static func redirectStaysOnSite(from source: String, to target: String) -> Bool {
        guard let from = URL(string: source), let to = URL(string: target),
              let fromHost = from.host(percentEncoded: false), let toHost = to.host(percentEncoded: false),
              !fromHost.isEmpty, !toHost.isEmpty,
              let fromScheme = from.scheme?.lowercased(), let toScheme = to.scheme?.lowercased() else { return false }
        switch (fromScheme, toScheme) {
        case ("https", "https"), ("http", "http"), ("http", "https"): break
        default: return false
        }
        // (Review) One host on another port is often another service (localhost:3000 → :8080, a router's :8443): only
        // the scheme's own ports (80 → 443 with the upgrade) count as the same site there.
        if fromHost.lowercased() == toHost.lowercased() {
            func port(_ url: URL, _ scheme: String) -> Int { url.port ?? (scheme == "https" ? 443 : 80) }
            let fromPort = port(from, fromScheme), toPort = port(to, toScheme)
            let defaults = fromPort == (fromScheme == "https" ? 443 : 80) && toPort == (toScheme == "https" ? 443 : 80)
            guard fromPort == toPort || defaults else { return false }
        }
        return SiteIdentity.site(ofHost: fromHost) == SiteIdentity.site(ofHost: toHost)
    }

    /// (Security audit SEC-G1) Whether `source` and `target` (origins) name one host apart from a leading "www."
    /// (example.com ↔ www.example.com). Only then does a redirect carry act; any other host on the site gets read at most.
    nonisolated static func redirectKeepsHost(from source: String, to target: String) -> Bool {
        guard let from = URL(string: source), let to = URL(string: target),
              let fromHost = from.host(percentEncoded: false)?.lowercased(),
              let toHost = to.host(percentEncoded: false)?.lowercased(),
              !fromHost.isEmpty, !toHost.isEmpty else { return false }
        func bare(_ host: String) -> String { host.hasPrefix("www.") ? String(host.dropFirst(4)) : host }
        guard bare(fromHost) == bare(toHost) else { return false }
        // (Review) Another port is another service: only the scheme's own ports (80 → 443 with the upgrade) count.
        let fromScheme = from.scheme?.lowercased() ?? "", toScheme = to.scheme?.lowercased() ?? ""
        func defaultPort(_ scheme: String) -> Int { scheme == "https" ? 443 : 80 }
        let fromPort = from.port ?? defaultPort(fromScheme), toPort = to.port ?? defaultPort(toScheme)
        if fromPort == toPort { return true }
        return fromPort == defaultPort(fromScheme) && toPort == defaultPort(toScheme)
    }

    /// Gives `target` what the session holds on `source` (same scope; a lease for a lease); nil when it holds nothing
    /// there. (Review) An "always" grant is carried for this session only: a page's redirect never saves a grant the
    /// person didn't make (only Aere's own UI does). (Security audit SEC-G1) The full level is carried only to the same
    /// host apart from "www."; a sibling host on the site (www.google.com → mail.google.com) gets read at most, so act
    /// there still asks on a card.
    /// (Lend a tab) `lentTab`: the redirect is in a tab the person lent: that tab's grants are carried, and kept for it.
    func carryGrant(from source: String, to target: String, session: any AgentSessionContext, lentTab: UUID? = nil)
        -> (level: AgentGrantLevel, scope: AgentGrantScope?)? {
        #if AERE_DEV
        // (Dev only) A launch grant (`--agent-grant-origins=`) covers only the origins it names: a redirect never spreads it
        // to another origin as a session grant that would outlive the switch. The target asks on its own card.
        if lentTab == nil, AgentLaunchGrants.covers(origin: source, agent: session.agent) { return nil }
        #endif
        if let held = grants.heldLevel(origin: source, session: session, lentTab: lentTab),
           let cover = grants.coverage(origin: source, needed: held, session: session, lentTab: lentTab), cover.scope != .once {
            let scope: AgentGrantScope = cover.scope == .folder ? .session : cover.scope
            let level: AgentGrantLevel = Self.redirectKeepsHost(from: source, to: target) ? held : .read
            _ = record(.allow(level: level, scope: scope), origin: target, session: session, lentTab: lentTab)
            return (level, scope)
        }
        if hasLease(source, session: session.id, lentTab: lentTab) {
            _ = record(.allow(level: .read, scope: .once), origin: target, session: session, lentTab: lentTab)
            setLease(target, session: session.id, lentTab: lentTab)
            return (.read, nil)
        }
        return nil
    }

    func noteMainFrameTarget(_ tab: WebKitTab, _ origin: String) {
        if mainFrameTargets.count > 512 { mainFrameTargets.removeAll() }
        mainFrameTargets[tab.id] = origin
    }

    /// (Lend a tab, review 3) The gate's note for the person's own browsing in their lent tab: no audit row for it
    /// (`didDecide`), and the load is theirs (`agentMainFrameLoads`).
    static let personBrowsingNote = "allowed:the user is using this tab (agent paused)"

    /// The card for a gate question; `completion(true)` lets the navigation go on.
    func askForNavigation(_ tab: WebKitTab, _ original: AgentNavigationRequest, reason: String,
                          completion: @escaping @MainActor (Bool) -> Void) {
        let request = Self.normalized(original)
        let key = gateKey(tab, request)
        guard let session = session(of: tab), let url = request.url, let origin = AgentOrigin.string(of: url) else {
            gateNotes[key] = GateNote(decision: "denied:\(reason)", asked: "deny")
            return completion(false)
        }
        if quietTabs.contains(tab.id), tab.state.agentControl?.isPaused != true {  // (paused: the person clicks there)
            gateNotes[key] = GateNote(decision: "denied:\(reason)")
            return completion(false)
        }
        let post = isPost(request)
        let isCheckout = request.kind != .download && AgentHardBlocks.isCheckout(url)
        let question: AgentGrantQuestion
        if request.kind == .download {
            // (Security audit 2026-12-12) Page-chosen: one line with no bidi / control characters, so "invoice<U+202E>fdp.exe"
            // can't read as "invoiceexe.pdf" on the card.
            let name = AgentUntrustedText.line(url.lastPathComponent, limit: 80)
            question = .download(origin: origin, fileName: name.isEmpty ? "a file" : name)
        } else if isCheckout {
            question = .checkout(origin: origin)
        } else if post {
            question = .act(origin: origin)
        } else {
            question = .open(origin: origin)
        }
        let needed: AgentGrantLevel = post && !isCheckout ? .act : .read
        // (2026-12-18, card waits) Only a question about the tab's own page holds the agent's call (an action waits for it).
        let holdsCall = request.isMainFrame && [.navigation, .redirect, .formSubmission].contains(request.kind)
        let lent = lentKey(tab)  // (Lend a tab) answered for that lent tab only, and never "Always"
        presenter.enqueue(question, tab: tab, session: session.id, agent: session.agent.displayName,
                          holdsCall: holdsCall, offersAlways: lent == nil && session.guestOf == nil) { [weak self] answer in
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
                } else if lent != nil, tab.state.agentControl?.isPaused == true || self.lentKey(tab) != lent {
                    // (Lend a tab, review 2) Answered while the person uses their lent tab themselves (or after it went
                    // back): their own browsing, which grants the agent nothing. (Review 3) Nor while it is paused for
                    // any other reason (the agent's own handoff, a pop-up opened while paused): it lets this load go on.
                    note.scope = .once
                } else if isCheckout {
                    self.grantCheckout(origin, tab: tab, session: session.id)
                    note.scope = .once
                } else {
                    note.scope = self.record(answer, origin: origin, session: session, lentTab: lent) ?? scope
                    if scope == .once { self.setLease(origin, session: session.id, lentTab: lent) }
                }
                let covers = level.covers(needed)
                if !covers { note.decision = "denied:the user allowed less than this needs" }
                self.gateNotes[key] = note
                if request.isMainFrame, request.kind != .download {
                    if covers { self.noteMainFrameTarget(tab, origin) } else { self.mainFrameTargets[tab.id] = nil }
                    // (Lend a tab, review 3) A load the gate asked about is the agent's (the person's own isn't asked).
                    if covers, request.kind != .redirect { self.agentMainFrameLoads.insert(tab.id) }
                    if covers {
                        self.noteOpenedLoad(tab, request, session: session.id)
                        self.leavesCheckout(tab, request)
                    }
                }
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
        // (Lend a tab, review 3) The person's own browsing in their lent tab: their addresses aren't the agent's
        // activity, so they stay out of the agent audit log.
        if note?.decision == Self.personBrowsingNote { return }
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
