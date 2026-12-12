//
//  AgentSafety+UserContext.swift
//  Aere Browser
//
//  (2026-12-12) The gate of the user-context tools (`AgentSession+UserContext.swift`). The owner removed the Agent
//  pane's context chips ("agents are good enough to figure out what context they need"): the agent looks things up
//  itself, and these are the checks.
//    page    : the text of the user's own front page. Its own read-only grant per site (key `AgentOrigin.pageKey(origin, profileID:)`,
//              card "<Agent> wants to read your page on <site>": Deny · Always allow · Allow), separate from the
//              agent's grant for its own tabs. Private windows and hard-blocked pages are refused whatever the grants.
//    history : its own question, "<Agent> wants to search your history", with the same three answers. Allow = this
//              session, Always allow = a stored grant under the reserved key `AgentOrigin.historyKey(profileID:)` (Settings ▸ AI
//              Agents ▸ Sites shows it as "Your history"; strict mode never sees the key).
//    browser : no grant for the titles and query-free addresses of the user's own non-private window; the text the
//              user selected only once they let the agent read their page on that site (`page` grant), never on a
//              hard-blocked page. Audited like the others.
//  Strict mode is never attached to the user's tab: it isn't an agent tab.
//

import Foundation

extension AgentSafety {
    func authorizeUserPage(_ url: URL, on tab: WebKitTab, session: any AgentSessionContext) async throws -> AgentAuthorization {
        guard isEnabled else { throw AgentError(code: .agentsOff, message: "Agents are switched off in Settings.") }
        if tab.profile.isIncognito { throw Self.blocked("Agents never read private windows.") }
        if let reason = AgentHardBlocks.reason(for: url) { throw Self.blocked(reason) }
        guard let origin = AgentOrigin.string(of: url) else {
            throw Self.blocked("The tab in front isn't a web page.", next: "Call browser to see what the user has open.")
        }
        // Its own read-only key (review): never covered by the agent's grant for its own tabs on that site, and never
        // granting it the right to act there.
        return try await ensure(origin: AgentOrigin.pageKey(origin, profileID: tab.profile.id), needed: .read, tab: tab,
                                session: session, tool: .page)
    }

    func authorizeHistory(near tab: WebKitTab?, profileID: UUID, session: any AgentSessionContext) async throws -> AgentAuthorization {
        guard isEnabled else { throw AgentError(code: .agentsOff, message: "Agents are switched off in Settings.") }
        do {
            return try await ensure(origin: AgentOrigin.historyKey(profileID: profileID), needed: .read, tab: tab, session: session,
                                    tool: .history)
        } catch let error as AgentError where error.code == .notGranted {
            throw AgentError(code: .notGranted, message: "The user declined to let you search their history.",
                             nextStep: "Carry on without it, or ask the user what you need.")
        }
    }

    func maySeeUserSelection(origin: String, profileID: UUID, session: any AgentSessionContext) -> Bool {
        guard isEnabled else { return false }
        return grants.heldLevel(origin: AgentOrigin.pageKey(origin, profileID: profileID), session: session) != nil
    }

    func auditUserContext(_ tool: AgentTool, origin: String?, action: String, decision: String,
                          authorization: AgentAuthorization?, session: any AgentSessionContext) {
        guard isEnabled else { return }
        writeAudit(session: session, tool: tool, origin: origin, action: action, decision: decision,
                   scope: authorization?.scope, profileID: session.profileID)
    }
}
