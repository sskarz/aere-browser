//
//  AgentPaneToolText.swift
//  Aere Browser
//
//  (Friendly steps, 2026-12-16) Tool calls in plain words. The words are `AgentStepWords`, which a Linux host and Aere Agents on
//  the iPhone share; here is what only the Mac app knows: the names of a project's tools and of Aere's own, and plans.
//

import AereAgentKit
import Foundation

typealias AgentPaneToolText = AgentStepWords

extension AgentStepWords {
    /// The step as a sentence in its tense.
    static func line(for call: AgentChatToolCall) -> String { oneLine(withoutAddresses(phrase(for: call).text(in: call.tense)), limit: 160) }

    /// The call as the agent sent it, when the sentence hides it (a command, an unusual title); nil when the sentence
    /// already says it.
    static func literal(for call: AgentChatToolCall) -> String? {
        let raw = oneLine(call.title, limit: 300)
        guard !placeholderTitles.contains(raw.lowercased()) else { return nil }
        let title = call.kind == "execute" ? shellCommand(raw) : raw
        guard !title.isEmpty else { return nil }
        let shown = line(for: call)
        if call.kind != "execute", shown == capitalized(oneLine(withoutMarks(title), limit: 160)) { return nil }
        return shown.caseInsensitiveCompare(title) == .orderedSame || shown.hasSuffix(title) ? nil : title
    }

    /// (Agents on other machines, 2026-12-29) The name of the Mac that its `ssh` calls `alias`.
    private static func machine(_ alias: String) -> String { AgentMachineWork.shared.name(ofAlias: alias) ?? alias }

    static func phrase(for call: AgentChatToolCall) -> Phrase {
        if call.plan != nil, call.kind == "switch_mode" {
            // (No verb: whether it was approved is the answer's business.)
            return Phrase(verb: nil, rest: call.plan.flatMap { AgentPanePlanText.title($0) }.map { "Plan: \($0)" } ?? "Plan")
        }
        // (Project tools) "Used Discord: send message".
        let isDescribed = ["execute", "think"].contains(call.kind) && call.summary?.isEmpty == false
        if !isDescribed, let words = ProjectToolNames.words(for: call) { return Phrase(verb: verb("use"), rest: words) }
        var phrase = phrase(of: call)
        phrase.place = phrase.place.map(machine)
        return phrase
    }

    /// The step on the one line: Aere's own tools too ("Opening apple.com/mac").
    static func lineStep(_ call: AgentChatToolCall) -> AgentLineStep {
        AgentLineStep(call, phrase: AgentPanePermissionText.stepWords(call).map(said) ?? phrase(for: call), group: group(for: call))
    }

    // MARK: A turn's steps in one line

    /// The folded steps: "Ran 2 commands, read 3 files · 1 failed · 1:12" (one step: its sentence, "Showed free disk space · 4 s").
    static func summary(of tools: [AgentChatToolCall], dropped: Int, thought: Int? = nil) -> String {
        let done = tools.filter { !$0.wasRefused }, steps = tools.count + dropped
        // (One besides what wasn't allowed, or nothing else.)
        let only = dropped > 0 ? nil : done.count == 1 ? done.first : steps == 1 ? tools.first : nil
        let said = only.map { call in
            AgentPanePermissionText.stepLine(call).map { "Aere: " + oneLine(withoutAddresses($0), limit: 150) } ?? line(for: call)
        } ?? summary(of: done.map(group(for:)), dropped: dropped)
        return line(done: said, steps: steps, failed: tools.count(where: \.isFailure), refused: tools.count - done.count,
                    seconds: dropped > 0 ? nil : seconds(of: tools), thought: thought)
    }

    private static func group(for call: AgentChatToolCall) -> Group {
        // (Project memory) Its calls aren't the browser, nor are the project's thread tools ("Used the browser 2 times" for
        // resolve_thread) or artifacts.
        guard let tool = AgentPanePermissionText.aereTool(call) else {
            let group = group(of: call)
            return if case .there(let alias) = group { .there(machine(alias)) } else { group }
        }
        if tool == ProjectMemoryTool.name { return .memory }
        if tool == ProjectMCPTools.askTool { return .ask }
        if tool == EarlierChatTool.name { return .earlier }
        if tool == ProjectMCPTools.setupTool { return .setup }
        if ProjectMCPTools.coordinatorTools.contains(tool) || ProjectMCPTools.threadTools.contains(tool) { return .threads }
        return ArtifactMCPTools.handles(tool) ? .artifacts : .aere
    }
}
