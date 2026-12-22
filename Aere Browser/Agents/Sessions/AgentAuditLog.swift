//
//  AgentAuditLog.swift
//  Aere Browser
//
//  (M18 Phase 2, grants-enforcement) What goes into the activity log (`agent_audit`) and the log's own API: one row per
//  tool call and per gate decision. `AgentAuditText` is the ONLY place that words a row's `action`: typed text, field
//  values, queries, script text, URL queries / fragments / credentials never reach it.
//

import Foundation

nonisolated enum AgentAuditText {
    /// `https://host/path` with no credentials, query or fragment ("navigate https://host/path"). Non-http(s) addresses
    /// are reduced to their scheme.
    static func cleanedURL(_ text: String?) -> String {
        guard let text, let url = URL(string: text.trimmingCharacters(in: .whitespacesAndNewlines)) else { return "(invalid address)" }
        guard let origin = AgentOrigin.string(of: url) else { return "\(url.scheme?.lowercased() ?? "unknown"): address" }
        let path = url.path
        return origin + (path.isEmpty ? "/" : String(path.prefix(200)))
    }

    static func cleanedURL(_ url: URL?) -> String { cleanedURL(url?.absoluteString) }

    /// The `action` of a tool call. `fieldKind` is what the driver said the ref was (nil = unknown); `frameOrigin` is
    /// set when the checked origin was a frame's, not the page's.
    static func action(for step: AgentStep, fieldKinds: [AgentRef: AgentFieldKind] = [:], frameOrigin: String? = nil) -> String {
        // (2026-12-22) A call refused before its element's name became a ref: the name (page text) isn't kept, only what is
        // shaped like a ref.
        func ref(_ value: AgentRef?) -> String {
            guard let raw = value?.rawValue else { return "?" }
            return raw.count <= 24 && raw.wholeMatch(of: /(?:f\d+)?[A-Za-z]{1,6}\d+/) != nil ? raw : "(by name)"
        }
        func kind(_ value: AgentRef?) -> String { value.flatMap { fieldKinds[$0] }?.rawValue ?? "unknown" }
        var text: String
        switch step.tool {
        case .navigate: text = "navigate \(cleanedURL(step.url))"
        case .click: text = "\(step.double == true ? "double-click" : "click") \(ref(step.ref))"
        case .hover: text = "hover \(ref(step.ref))"
        case .drag: text = "drag \(ref(step.ref)) to \(ref(step.to))"
        case .type: text = "type \(ref(step.ref)) len=\(step.text?.count ?? 0) field=\(kind(step.ref))"
        case .fill:
            let fields = step.fields ?? []
            text = "fill \(fields.count) fields (\(fields.map { kind($0.ref) }.joined(separator: ", ")))"
        case .select: text = "select \(ref(step.ref)) (\(step.values?.count ?? 0) values)"
        case .key:
            let key = step.key ?? ""
            text = key.count > 1 ? "key \(key.prefix(24))" : "key (1 character)"
        case .scroll: text = "scroll \(step.direction?.rawValue ?? "?")" + (step.ref.map { " \(ref($0))" } ?? "")
        case .read: text = "read \((step.mode ?? .overview).rawValue)" + (step.ref.map { " \(ref($0))" } ?? "")
        case .find: text = "find len=\(step.query?.count ?? 0)"
        case .wait: text = "wait \(step.wait?.kind.rawValue ?? "?")"
        case .run: text = "run js len=\(step.js?.count ?? 0)"
        case .inspect: text = "inspect \(ref(step.ref))"
        case .screenshot: text = "screenshot" + (step.ref.map { " \(ref($0))" } ?? "")
        case .batch: text = "batch \(step.steps?.count ?? 0) steps"
        case .console, .network, .tabs, .handoff, .browser: text = step.tool.rawValue
        // (2026-12-12) The session puts the user's page address in `url` (cleaned here like navigate's).
        case .page: text = "page" + (step.url.map { " \(cleanedURL($0))" } ?? "")
        case .history: text = "history query len=\(step.query?.count ?? 0)"
        }
        if let frameOrigin { text += " (frame \(frameOrigin))" }
        return text
    }

    /// The `action` of a gate decision ("gate redirect https://host/path").
    static func gateAction(_ kind: AgentNavigationKind, _ url: URL?, isMainFrame: Bool) -> String {
        "gate \(kind.rawValue)\(isMainFrame ? "" : " (subframe)") \(cleanedURL(url))"
    }
}

/// Where audit rows go: the persistent store of the app (never an incognito workspace).
@MainActor
enum AgentAuditLog {
    static let retention: TimeInterval = 30 * 24 * 60 * 60

    static var store: AereStore? { AereAppController.shared.store }

    static func record(_ entry: AgentAuditEntry) {
        store?.insertAgentAudit(entry)
    }

    static func prune(now: Date = Date()) {
        store?.pruneAgentAudit(before: now.addingTimeInterval(-retention))
    }

    /// JSON Lines, one entry per line, oldest first; dates as ISO 8601.
    static func jsonLines(_ entries: [AgentAuditEntry]) -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        var data = Data()
        for entry in entries {
            if let line = try? encoder.encode(entry) {
                data.append(line)
                data.append(0x0A)
            }
        }
        return data
    }
}
