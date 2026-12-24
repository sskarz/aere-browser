//
//  AgentSession+UserContext.swift
//  Aere Browser
//
//  (2026-12-12) The user-context tools of a session. The owner removed the Agent pane's "This page" / "All tabs" /
//  "History" chips: "agents are good enough to figure out what context they need … these should be tools the agent
//  has access to in the MCP." So any connected agent (the pane's chat, Claude Code in a terminal, the command line)
//  looks the user's context up itself:
//    browser : what the user has open in their front window that isn't private and isn't the agent window
//              (`AgentSessionManager.userBrowser()`): the tab in front, the window's other tabs (≤ 50, never a tab an
//              agent controls) and the text selected on the front page (never from a form field, ≤ 8,000 characters).
//    page    : the readable text of the user's front page (`extractAIPageText`, ≤ 40,000 characters, never form
//              values), after the same read grant as any page (`authorizeUserPage`: the card asks in the user's window).
//    history : a search of the user's history (the front window Space's profile), after its own grant
//              (`authorizeHistory`): optional words, `limit` default 20, at most 50; title, address, last visit.
//  Every answer is page-made text, so the bridge fences it as untrusted. Every call writes one audit row: kinds and
//  byte counts, the page's address for `page`, never the text. Addresses lose user name / password / fragment (and,
//  for other tabs and history, the query); only http(s) pages are listed.
//

import Foundation

extension AgentSession {
    func userContext(_ step: AgentStep) async throws -> AgentToolResult {
        let call = AgentAttentionCall(session: self)
        do {
            let result = try await userContextNow(step, call: call)
            call.end(nil)
            return result
        } catch {
            call.end(error)
            throw error
        }
    }

    private func userContextNow(_ step: AgentStep, call: AgentAttentionCall) async throws -> AgentToolResult {
        var audited = step
        var target: WebKitTab?
        var authorization: AgentAuthorization?
        var startTask = taskID
        do {
            try preflight()
            startTask = taskID
            let checker = try requireChecker()
            // The monitor shows the caption only: the user's tab is not the agent's (no lens, no ring on it).
            call.begin(step, tab: nil)
            let browser = try userWindow()
            switch step.tool {
            case .browser:
                return try await browserNow(in: browser, checker: checker)
            case .page:
                guard let tab = browser.selectedTab as? WebKitTab, !tab.isClosed else {
                    throw AgentError.make(.noSuchTab, "The user has no tab in front.", "Call browser to see what the user has open.")
                }
                if tab.profile.isIncognito { throw AgentError.make(.blocked, "Agents never read private windows.") }
                if tab.isAgentControlled {
                    throw AgentError.make(.blocked, "The tab in front is an agent's tab, not the user's page.",
                                          "Use read on your own tabs (tabs lists them).")
                }
                guard let url = tab.state.currentItemURL ?? tab.state.url else {
                    throw AgentError.make(.noSuchTab, "The tab in front has no page yet.", "Call browser to see what the user has open.")
                }
                audited.url = url.absoluteString
                target = tab
                let granted = try await checker.authorizeUserPage(url, on: tab, session: self)
                authorization = granted
                guard taskID == startTask else { throw AgentError.stoppedByUser }
                try preflight()
                return try await pageNow(audited, tab: tab, authorization: granted, checker: checker)
            case .history:
                // The card goes where the user is looking: their window.
                let granted = try await checker.authorizeHistory(near: browser.selectedTab as? WebKitTab,
                                                                 profileID: browser.currentSpace.profileID, session: self)
                authorization = granted
                guard taskID == startTask else { throw AgentError.stoppedByUser }
                try preflight()
                return try await historyNow(step, in: browser, authorization: granted, checker: checker)
            default:
                throw AgentError.make(.invalidArguments, "\(step.tool.rawValue) isn't a user-context tool.")
            }
        } catch {
            throw refuse(ifStopped(error, since: startTask), step: audited, tab: target, authorization: authorization)
        }
    }

    /// The user's own window: the front one that is neither private nor the agent window.
    private func userWindow() throws -> BrowserWindowController {
        // (Review) A pane chat looks at the window it belongs to; others at the user's front window.
        if let home = homeWindow, !home.isIncognito, AereAppController.shared.browserControllers.contains(where: { $0 === home }) {
            return home
        }
        guard let browser = AgentSessionManager.shared.userBrowser(), !browser.isIncognito else {
            throw AgentError.make(.noSuchTab, "The user has no browser window open that agents may look at (private windows never are).",
                                  "Ask the user to open a normal window, or carry on without it.")
        }
        return browser
    }

    // MARK: The first read

    /// (2026-12-23) A session with no tab yet that reads means the page the user has in front: every benchmark run began that
    /// way, was refused, and sent the address right back to `navigate`. So that address opens in the session's own tab, only
    /// where the agent could have opened and read it without a question: never the user's tab itself (`page` asks for that),
    /// a page agents don't touch, a checkout, a watched site (bank, health, government), or an address with something in it that is
    /// never told (`AgentUserContext.cleaned`: a query can carry a token). What follows a # is left out, as `browser` does.
    /// The same for a first `page`, whose card nobody answers when the person has left (2 of 16 runs waited two minutes for it).
    /// Not in a chat of Aere's own pane: there "this page" is the person's tab as they see it, and they are there to answer. Nor
    /// with something after the # (an app keeps its place there), or when that tab may be read already.
    func openUsersAddress(for tool: AgentTool) async throws -> AgentActionReply? {
        guard !isClosed, AereSettings.shared.agentsEnabled, !hasHadTab, !triedUsersAddress, let checker = AgentSafetyServices.checker,
              let front = try? userWindow().selectedTab as? WebKitTab, !front.isClosed, !front.isAgentControlled,
              !front.profile.isIncognito, let url = front.state.currentItemURL ?? front.state.url,
              let address = AgentUserContext.cleaned(url, dropQuery: true),
              address == url.absoluteString.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init),
              AgentHardBlocks.reason(for: url) == nil, !AgentHardBlocks.isCheckout(url),
              let origin = AgentOrigin.string(of: url), let host = AgentOrigin.host(of: origin), !AgentHardBlocks.isWatchModeHost(host),
              checker.hasReadGrant(origin, on: front, session: self) else { return nil }
        if tool == .page {
            guard homeWindow == nil, (url.fragment ?? "").isEmpty,
                  !checker.maySeeUserSelection(origin: origin, profileID: front.profile.id, session: self) else { return nil }
        }
        // The person's tab may be signed in where the agent's isn't: a redirect to a sign-in on another site, or anything else that
        // would need a question, is refused without one.
        triedUsersAddress = true
        return try await navigateQuietly(address)
    }

    /// The live address of a sidebar item (its tab's when loaded).
    private static func address(of item: SidebarItem) -> URL? {
        if let tab = item.tab as? WebKitTab { return tab.state.currentItemURL ?? tab.state.url ?? item.url }
        return item.url
    }

    // MARK: browser

    private func browserNow(in browser: BrowserWindowController, checker: any AgentSafetyChecking) async throws -> AgentToolResult {
        var lines: [String] = []
        var frontOrigin: String?
        var selectionBytes = 0
        var frontKind = "none"
        let front = browser.selectedTab as? WebKitTab
        if let front, !front.isClosed, !front.isAgentControlled, !front.profile.isIncognito {
            let url = front.state.currentItemURL ?? front.state.url
            let title = AgentUserContext.line(front.state.displayTitle)
            // (Review) No query (it can carry tokens or reset codes), and nothing selected on a hard-blocked page.
            if let address = AgentUserContext.cleaned(url, dropQuery: true) {
                frontKind = "web"
                frontOrigin = url.flatMap(AgentOrigin.string(of:))
                lines.append("Tab in front: \(title.isEmpty ? "(untitled)" : "“\(title)”") — \(address)")
                if let url, AgentHardBlocks.reason(for: url) != nil {
                    lines.append("It's a page agents never read (payment, sign-in or account security).")
                } else if let origin = frontOrigin, !checker.maySeeUserSelection(origin: origin, profileID: front.profile.id, session: self) {
                    lines.append("Call page to read it; Aere asks the user when it is their own tab (their OK also shows you what they selected on it).")
                } else if let selected = await AgentUserContext.selection(in: front) {
                    selectionBytes = selected.utf8.count
                    lines.append("Text the user selected on it (\(selected.count) characters):")
                    lines.append(selected)
                } else {
                    lines.append("Nothing is selected on it.")
                }
            } else {
                frontKind = "other"
                lines.append("Tab in front: \(title.isEmpty ? "(untitled)" : "“\(title)”") (not a web page)")
            }
        } else if front?.isAgentControlled == true {
            frontKind = "agent"
            lines.append("Tab in front: an agent's tab (not listed; your own tabs are in tabs).")
        } else {
            lines.append("Tab in front: none.")
        }

        var others: [String] = []
        var more = 0
        let frontID = browser.selectedTabID
        for item in browser.workspace.visibleTabItems(in: browser.currentSpace) where item.id != frontID {
            if let tab = item.tab as? WebKitTab, tab.isAgentControlled || tab.profile.isIncognito { continue }
            guard let address = AgentUserContext.cleaned(Self.address(of: item), dropQuery: true) else { continue }
            if others.count >= AgentUserContext.maxTabs { more += 1; continue }
            let title = AgentUserContext.line(item.displayTitle, limit: 120)
            others.append("- \(title.isEmpty ? "(untitled)" : title) — \(address)")
        }
        if others.isEmpty {
            lines.append("Other tabs in this window: none.")
        } else {
            lines.append("Other tabs in this window (\(others.count)\(more > 0 ? ", \(more) more not listed" : "")):")
            lines.append(contentsOf: others)
        }
        let text = lines.joined(separator: "\n")
        let tabBytes = others.joined(separator: "\n").utf8.count
        checker.auditUserContext(.browser, origin: frontOrigin,
                                 action: "browser front=\(frontKind) tabs=\(others.count) (\(tabBytes) B) selection=\(selectionBytes) B",
                                 decision: "allowed", authorization: .notNeeded, session: self)
        return .text(text)
    }

    // MARK: page

    private func pageNow(_ step: AgentStep, tab: WebKitTab, authorization: AgentAuthorization,
                         checker: any AgentSafetyChecking) async throws -> AgentToolResult {
        // The page may have moved on while the card was up: only the granted site is read, and never a blocked page.
        guard !tab.isClosed, let url = tab.state.currentItemURL ?? tab.state.url,
              let origin = AgentOrigin.string(of: url),
              origin == authorization.origin || AgentOrigin.pageKey(origin, profileID: tab.profile.id) == authorization.origin else {
            throw AgentError.make(.pageError, "The user's page changed while Aere was asking.", "Call page again.")
        }
        if let reason = AgentHardBlocks.reason(for: url) { throw AgentError.make(.blocked, reason) }
        let timedOutBefore = AgentUserContext.timedOutReads
        let extracted = await AgentUserContext.withDeadline { await tab.extractAIPageText() }
        guard let extracted, !extracted.text.isEmpty else {
            if AgentUserContext.timedOutReads > timedOutBefore {
                throw AgentError.make(.timeout, "The user's page didn't answer in time.", "Try again in a moment.")
            }
            throw AgentError.make(.pageError, "The user's page has no text to read (it may still be loading).",
                                  "Call browser to see its title and address, or try again shortly.")
        }
        let text = String(extracted.text.prefix(AgentUserContext.maxPageTextCharacters))
        let cut = extracted.wasCapped || extracted.text.count > text.count
        let title = AgentUserContext.line(tab.state.displayTitle)
        let address = AgentUserContext.cleaned(url, dropQuery: false) ?? ""
        let header = "\(title.isEmpty ? "(untitled)" : "“\(title)”") — \(address)\n"
            + "\(text.count) characters\(cut ? " (cut; the page has more)" : "")"
        checker.auditUserContext(.page, origin: origin,
                                 action: AgentAuditText.action(for: step) + " text=\(text.utf8.count) B",
                                 decision: "allowed", authorization: authorization, session: self)
        return .text(header + "\n\n" + text)
    }

    // MARK: history

    private func historyNow(_ step: AgentStep, in browser: BrowserWindowController, authorization: AgentAuthorization,
                            checker: any AgentSafetyChecking) async throws -> AgentToolResult {
        let limit = min(max(step.limit ?? AgentUserContext.defaultHistory, 1), AgentUserContext.maxHistory)
        let query = String((step.query ?? "").trimmingCharacters(in: .whitespacesAndNewlines).prefix(AgentUserContext.maxQueryCharacters))
        guard !browser.isIncognito else { throw AgentError.make(.blocked, "Agents never read private windows.") }
        // (Review) The grant covers the profile it was asked for; a Space switch while the card was up asks again.
        let profileID = browser.currentSpace.profileID
        guard authorization.origin == AgentOrigin.historyKey(profileID: profileID) else {
            throw AgentError.make(.notGranted, "The user switched Spaces while you asked.", "Call history again to ask for this Space.")
        }
        // Fetched with room to spare: non-web pages (files, Aere's own pages) are left out.
        let hits = await browser.workspace.historyEntries(profileID: profileID, text: query,
                                                          limit: min(limit * 2, 2 * AgentUserContext.maxHistory))
        var rows: [String] = []
        for hit in hits {
            guard let address = AgentUserContext.cleaned(hit.url, dropQuery: true) else { continue }
            let title = AgentUserContext.line(hit.title, limit: 120)
            rows.append("- \(title.isEmpty ? "(untitled)" : title) — \(address) (last visit \(hit.lastVisitAt.formatted(.iso8601)))")
            if rows.count >= limit { break }
        }
        let text: String
        if rows.isEmpty {
            text = query.isEmpty ? "No visits in the user's history." : "No visits match those words."
        } else {
            text = "\(rows.count) visit\(rows.count == 1 ? "" : "s")\(query.isEmpty ? "" : " matching the words"), latest first:\n"
                + rows.joined(separator: "\n")
        }
        checker.auditUserContext(.history, origin: authorization.origin,
                                 action: AgentAuditText.action(for: step) + " results=\(rows.count) (\(rows.joined(separator: "\n").utf8.count) B)",
                                 decision: "allowed", authorization: authorization, session: self)
        return .text(text)
    }
}
