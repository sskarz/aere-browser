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
    /// `mayComeLater` (a batch step): a name nothing has yet stays, and the step `waits`; only a whole name is taken before the
    /// steps in front of it have run (`isFirst`: there are none).
    func naming(_ step: AgentStep, on tab: WebKitTab, checker: any AgentSafetyChecking, mayComeLater: Bool = false,
                isFirst: Bool = false) async throws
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
        func real(_ ref: AgentRef, as use: AgentNameUse) async throws -> AgentRef {
            guard !AgentDriver.isRef(ref) else { return ref }
            do {
                return try await guarded(tab: tab.id) {
                    try await driver.named(ref.rawValue, as: use, in: tabID, allowedFrameOrigins: allowed, strict: mayComeLater && !isFirst)
                }
            } catch let error as AgentError where [.staleRef, .invalidArguments].contains(error.code) {
                guard mayComeLater, error.code == .staleRef else { throw AgentNamingFailure(error: error) }
                named.waits = true
                return ref
            }
        }
        if let ref = step.ref { named.step.ref = try await real(ref, as: AgentNameUse(step.tool)) }
        if let to = step.to { named.step.to = try await real(to, as: .element) }
        if var fields = step.fields {
            for index in fields.indices { fields[index].ref = try await real(fields[index].ref, as: .field) }
            named.step.fields = fields
        }
        return named
    }

    /// Just before a batch step runs: what `step` called by name is still the element that `named` has for it. The steps before
    /// it may have changed the page, and a list that reuses its rows shows another entry in the same element.
    func ensureStillNamed(_ step: AgentStep, as named: AgentStep, on tab: WebKitTab, allowed: Set<String>) async throws {
        let driver = try requireDriver(), tabID = AgentTabID(tab.id)
        func check(_ name: AgentRef?, _ ref: AgentRef?, as use: AgentNameUse) async throws {
            guard let name, name != ref else { return }
            var now: AgentRef?
            do {
                now = try await driver.named(name.rawValue, as: use, in: tabID, allowedFrameOrigins: allowed, strict: true)
            } catch let error as AgentError where [.staleRef, .invalidArguments].contains(error.code) {}
            guard now == ref else {
                throw AgentError(code: .staleRef, message: "The steps before it changed what \(AgentUntrustedText.line(name.rawValue, limit: 80)) is, so nothing was done with it.",
                                 nextStep: "Read the page, then send the rest as a new call.")
            }
        }
        try await check(step.ref, named.ref, as: AgentNameUse(step.tool))
        try await check(step.to, named.to, as: .element)
        for (field, known) in zip(step.fields ?? [], named.fields ?? []) { try await check(field.ref, known.ref, as: .field) }
    }
}
