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

extension AgentSession {
    /// `step` with every element it names replaced by its ref.
    func naming(_ step: AgentStep, on tab: WebKitTab, checker: any AgentSafetyChecking) async throws -> AgentStep {
        try await naming(step, on: tab, checker: checker, mayComeLater: false).step
    }

    /// The same for a batch's step: a name nothing on the page has yet stays, and the step `waits` for its element.
    func batchNaming(_ step: AgentStep, on tab: WebKitTab, checker: any AgentSafetyChecking) async throws -> (step: AgentStep, waits: Bool) {
        try await naming(step, on: tab, checker: checker, mayComeLater: true)
    }

    private func naming(_ step: AgentStep, on tab: WebKitTab, checker: any AgentSafetyChecking, mayComeLater: Bool) async throws
        -> (step: AgentStep, waits: Bool) {
        guard ![.wait, .run, .handoff].contains(step.tool), step.withoutNames != step else { return (step, false) }
        // What is typed while the page's own dialog is up goes to the dialog, whatever the ref says.
        if step.tool == .type, tab.state.pendingPrompt?.blocksPage == true { return (step, false) }
        var waits = false
        let driver = try requireDriver()
        let tabID = AgentTabID(tab.id)
        let allowed = checker.readableOrigins(on: tab, session: self, including: nil)
        func real(_ ref: AgentRef, field: Bool) async throws -> AgentRef {
            guard !AgentDriver.isRef(ref) else { return ref }
            do {
                return try await guarded(tab: tab.id) {
                    try await driver.named(ref.rawValue, field: field, in: tabID, allowedFrameOrigins: allowed)
                }
            } catch let error as AgentError where mayComeLater && error.code == .staleRef {
                waits = true
                return ref
            }
        }
        var step = step
        let field = [.type, .fill, .select].contains(step.tool)
        if let ref = step.ref { step.ref = try await real(ref, field: field) }
        if let to = step.to { step.to = try await real(to, field: false) }
        if var fields = step.fields {
            for index in fields.indices { fields[index].ref = try await real(fields[index].ref, field: true) }
            step.fields = fields
        }
        return (step, waits)
    }
}
