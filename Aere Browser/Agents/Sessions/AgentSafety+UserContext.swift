//
//  AgentSafety+UserContext.swift
//  Aere Browser
//
//  (2026-12-12) The gate of the user-context tools (`AgentSession+UserContext.swift`). The owner removed the Agent
//  pane's context chips ("agents are good enough to figure out what context they need"): the agent looks things up
//  itself, and these are the checks.
//    page    : the text of the user's own front page is a read of that site, so it needs the same read grant as a
//              page the agent opened (the card asks in the user's window: Deny · Always allow · Allow). Private
//              windows and hard-blocked pages are refused whatever the grants.
//    history : its own question, "<Agent> wants to search your history", with the same three answers. Allow = this
//              session, Always allow = a stored grant under the reserved key `AgentOrigin.history` (Settings ▸ AI
//              Agents ▸ Sites shows it as "Your history"; strict mode never sees the key).
//    browser : no grant (titles and addresses of the user's own non-private window), but audited like the others.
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
        return try await ensure(origin: origin, needed: .read, tab: tab, session: session, tool: .page)
    }

    func authorizeHistory(near tab: WebKitTab?, session: any AgentSessionContext) async throws -> AgentAuthorization {
        guard isEnabled else { throw AgentError(code: .agentsOff, message: "Agents are switched off in Settings.") }
        do {
            return try await ensure(origin: AgentOrigin.history, needed: .read, tab: tab, session: session, tool: .history)
        } catch let error as AgentError where error.code == .notGranted {
            throw AgentError(code: .notGranted, message: "The user declined to let you search their history.",
                             nextStep: "Carry on without it, or ask the user what you need.")
        }
    }

    func auditUserContext(_ tool: AgentTool, origin: String?, action: String, decision: String,
                          authorization: AgentAuthorization?, session: any AgentSessionContext) {
        guard isEnabled else { return }
        writeAudit(session: session, tool: tool, origin: origin, action: action, decision: decision,
                   scope: authorization?.scope, profileID: session.profileID)
    }
}
