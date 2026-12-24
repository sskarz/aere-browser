//
//  AgentDriver+Naming.swift
//  Aere Browser
//
//  (2026-12-22) Naming an element instead of using its ref: `click 'button "Add to cart" in "Walnut desk"'`. The page's own
//  text is matched in the agent world (`__aereAgent.locate`, the same tree a read shows) and the answer is one ref, so
//  everything after it (grants, field checks, the hard blocks, the action itself) works on a ref as before. Nothing is
//  guessed: the whole name counts (also as a read cut it, or without what only goes with it: a count, a time),
//  several matches are an error that lists them, none is an error with the closest ones.
//
//  The session names things before it authorizes a call (`AgentSession+Naming.swift`), only in frames it may read. In a
//  batch a step can name something an earlier step brings up: the driver looks for it when the step runs, in the page's
//  own frame only (the frame the batch was authorized for).
//

import Foundation
import WebKit

extension AgentDriver {
    /// Whether `ref` is a real ref (`b7`, `f2b4`), not what an element is called.
    nonisolated static func isRef(_ ref: AgentRef) -> Bool { parse(ref) != nil }

    func named(_ name: String, as use: AgentNameUse, in id: AgentTabID, allowedFrameOrigins: Set<String>?, strict: Bool) async throws -> AgentRef {
        let (tab, state) = try await attachedTab(id)
        return try await untilTabCloses(tab) {
            try await self.namedNow(name, as: use, tab: tab, state: state, allowed: allowedFrameOrigins, mainFrameOnly: false,
                                    strict: strict)
        }
    }

    func isStillNamed(_ name: String, _ ref: AgentRef, as use: AgentNameUse, in id: AgentTabID, allowedFrameOrigins: Set<String>?) async throws -> Bool {
        let (tab, state) = try await attachedTab(id)
        return try await untilTabCloses(tab) {
            do {
                return try await self.namedNow(name, as: use, tab: tab, state: state, allowed: allowedFrameOrigins, mainFrameOnly: false,
                                               strict: true, known: ref) == ref
            } catch let error as AgentError where [.staleRef, .invalidArguments].contains(error.code) {
                return false
            }
        }
    }

    /// A batch step just before it runs, with what it still names looked up now, in the page's own frame. `check` (the
    /// session's safety) answers for the page every step finds, before it is searched, and for elements that were looked up.
    func lateNamed(_ step: AgentStep, index: Int, ctx: AgentActionContext, check: AgentLateStepCheck?) async throws -> AgentStep {
        // Typing while the page's own dialog is up answers the dialog, whatever the ref says.
        if step.tool == .type, blockingPrompt(ctx.tab) != nil { return step }
        try await check?(index, step)
        try ctx.ensureStillDriving("batch.check")  // (a card may have been up)
        guard step.withoutNames != step else { return step }
        func real(_ ref: AgentRef, as use: AgentNameUse) async throws -> AgentRef {
            guard !Self.isRef(ref) else { return ref }
            return try await namedNow(ref.rawValue, as: use, tab: ctx.tab, state: ctx.state,
                                      allowed: ctx.state.allowedFrameOrigins, mainFrameOnly: true)
        }
        var step = step
        if let ref = step.ref { step.ref = try await real(ref, as: AgentNameUse(step.tool)) }
        if let to = step.to { step.to = try await real(to, as: .element) }
        if var fields = step.fields {
            for index in fields.indices { fields[index].ref = try await real(fields[index].ref, as: .field) }
            step.fields = fields
        }
        try await check?(index, step)
        try ctx.ensureStillDriving("batch.named")
        return step
    }

    /// `known`: the element that had the name before. It is enough that it still has it, also when another one has it too by now.
    private func namedNow(_ name: String, as use: AgentNameUse, tab: WebKitTab, state: AgentDriverTabState, allowed: Set<String>?,
                          mainFrameOnly: Bool, strict: Bool = false, known: AgentRef? = nil) async throws -> AgentRef {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let shown = AgentUntrustedText.line(trimmed, limit: 80)
        guard !trimmed.isEmpty, trimmed.count <= 300 else {
            throw AgentError(code: .invalidArguments, message: "\(shown.isEmpty ? "An empty name" : shown + "…") isn't a ref or an element's name.",
                             nextStep: "Use a ref from the last read, like b7, or a name like button \"Save\".")
        }
        if !Self.isAllowed(mainFrameOrigin(tab, state: state), by: allowed) {
            throw AgentError(code: .staleRef, message: "This page hasn't been read yet, so nothing on it can be named.",
                             nextStep: "Read the page first.")
        }
        await awaitContent(tab)
        var handles = [AgentFrameHandle.main]
        if !mainFrameOnly { handles += state.frames.values.sorted { $0.id < $1.id }.map { AgentFrameHandle(id: $0.id, info: $0.info) } }
        var near: [String] = [], found: [AgentRef] = [], matching: [String] = []
        var count = 0, isLoose = false
        for handle in handles {
            guard Self.isAllowed(frameOrigin(of: handle, tab: tab, state: state), by: allowed) else { continue }
            let args: [String: Any] = ["name": trimmed, "field": use == .field, "area": use == .area, "refPrefix": handle.refPrefix,
                                       "strict": strict]
            let answer: [String: Any]?
            do {
                answer = try await callAgent("return __aereAgent.locate(args.name, args);", in: tab, frame: handle, arguments: args) as? [String: Any]
            } catch where handle.id != 0 {
                continue
            }
            func lines(_ list: [String]) -> [String] { list.map { handle.refPrefix + AgentUntrustedText.line($0, limit: 90) } }
            let matches = (answer?["matches"] as? [[String: Any]]) ?? []
            let total = (answer?["total"] as? Int) ?? 0
            // (2026-12-23) A whole name in one frame goes before a shortened one or a pattern in another.
            let loose = answer?["loose"] as? Bool == true
            if total > 0, count > 0, loose != isLoose {
                if loose { continue }
                (count, found, matching) = (0, [], [])
            }
            if total > 0 { isLoose = loose }
            count += total
            found += matches.compactMap { ($0["ref"] as? String).map { AgentRef(rawValue: handle.refPrefix + $0) } }
            matching += lines(matches.compactMap { $0["text"] as? String })
            near += lines((answer?["near"] as? [String]) ?? [])
        }
        if count == 1, let ref = found.first { return ref }
        if let known, found.contains(known) { return known }
        if count > 1 {
            throw AgentError(code: .invalidArguments,
                             message: "\(shown) matches \(count) things: \(matching.prefix(8).joined(separator: "; "))\(count > min(8, matching.count) ? "; …" : "").",
                             nextStep: "Use one of these refs, or say which one with in \"words beside it\".")
        }
        // (2026-12-23) With several tabs, the page that was searched may not be the one that was meant.
        let others = siblings(of: tab).map { AgentTabID($0.tab.id).rawValue }.sorted()
        let place = others.isEmpty ? "" : " This was tab \(AgentTabID(tab.id)), \(AgentUntrustedText.line(Self.place(of: tab), limit: 80)); "
            + (others.count == 1 ? "your other tab is \(others[0])." : "you have \(others.count) other tabs (see tabs).")
        throw AgentError(code: .staleRef, message: "Nothing on the page is called \(shown).",
                         nextStep: (near.isEmpty ? "Read the page, or use find with a word from it."
                            : "Closest: \(near.prefix(5).joined(separator: "; ")).") + place)
    }
}
