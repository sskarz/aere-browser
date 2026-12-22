//
//  AgentSession+Naming.swift
//  Aere Browser
//
//  (2026-12-22) A call may say what an element is called (`button "Save"`, `"Email"`, `"Edit" in "Order 1042"`) where a ref
//  goes. The session turns the name into a ref before anything else happens, so the grants, the frame and field checks,
//  the hard blocks, the audit and the action all work on a ref, exactly as when the agent sent one. The driver only looks
//  in frames this session may already read (`AgentDriver+Naming.swift`).
//

import Foundation

extension AgentStep {
    /// The step with only real refs: what is authorized while a batch step's name still waits for its element.
    var withoutNames: AgentStep {
        var step = self
        if let ref, !AgentDriver.isRef(ref) { step.ref = nil }
        if let to, !AgentDriver.isRef(to) { step.to = nil }
        step.fields = fields?.filter { AgentDriver.isRef($0.ref) }
        return step
    }
}

/// No one element has the name a call gave. It quotes the page (what matches, what is close): the agent is told, the log isn't.
struct AgentNamingFailure: Error {
    let error: AgentError
}

/// A step whose names were looked up.
struct AgentNamedStep {
    var step: AgentStep
    /// What the page itself was authorized for before anything on it was looked at; nil when the step named nothing.
    var covered: AgentAuthorization?
    /// (Batches) A name nothing on the page has yet: looked up, and authorized again, when the step runs.
    var waits = false
}

extension AgentSession {
    /// `step` with every element it names replaced by its ref. The page is authorized first (blocked pages, watch mode, its
    /// grant, with the card): what a wrong name is answered with is page text.
    /// `mayComeLater` (a batch step): a name nothing has yet stays, and the step `waits`.
    func naming(_ step: AgentStep, on tab: WebKitTab, checker: any AgentSafetyChecking, mayComeLater: Bool = false) async throws
        -> AgentNamedStep {
        var named = AgentNamedStep(step: step)
        guard ![.wait, .run, .handoff].contains(step.tool), step.withoutNames != step else { return named }
        // What is typed while the page's own dialog is up goes to the dialog, whatever the ref says.
        if step.tool == .type, tab.state.pendingPrompt?.blocksPage == true { return named }
        let task = taskID
        let covered = try await checker.authorize(step.withoutNames, on: tab, session: self)
        guard taskID == task else { throw AgentError.stoppedByUser }
        try ensureNotPaused(tab)
        named.covered = covered
        let driver = try requireDriver()
        let tabID = AgentTabID(tab.id)
        let allowed = checker.readableOrigins(on: tab, session: self, including: covered)
        func real(_ ref: AgentRef, field: Bool) async throws -> AgentRef {
            guard !AgentDriver.isRef(ref) else { return ref }
            do {
                return try await guarded(tab: tab.id) {
                    try await driver.named(ref.rawValue, field: field, in: tabID, allowedFrameOrigins: allowed)
                }
            } catch let error as AgentError where [.staleRef, .invalidArguments].contains(error.code) {
                guard mayComeLater, error.code == .staleRef else { throw AgentNamingFailure(error: error) }
                named.waits = true
                return ref
            }
        }
        let field = [.type, .fill, .select].contains(step.tool)
        if let ref = step.ref { named.step.ref = try await real(ref, field: field) }
        if let to = step.to { named.step.to = try await real(to, field: false) }
        if var fields = step.fields {
            for index in fields.indices { fields[index].ref = try await real(fields[index].ref, field: true) }
            named.step.fields = fields
        }
        return named
    }
}
