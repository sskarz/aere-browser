//
//  AgentAttentionCaption.swift
//  Aere Browser
//
//  (M18b, stream attention) The one plain line the monitor shows for a step ("Opening github.com", "Clicking “Sign in”").
//  Never the typed text, a script, a query or a URL path: only the host, the control's visible name (from the snapshot the
//  agent last read) and fixed words.
//

import AereAgentKit
import Foundation

nonisolated enum AgentAttentionCaption {
    static let maxNameLength = 40

    /// A caption for `step`. `refName` = the visible name of the step's ref when the snapshot gave one.
    static func text(for step: AgentStep, refName: String? = nil) -> String {
        switch step.tool {
        case .navigate:
            if let url = step.url.flatMap({ URL(string: $0.trimmingCharacters(in: .whitespacesAndNewlines)) }),
               let host = url.host(percentEncoded: false), !host.isEmpty {
                return "Opening \(singleLine(host, limit: maxNameLength))"
            }
            return "Opening a page"
        case .read, .inspect, .console, .network: return "Reading the page"
        case .find: return "Looking through the page"
        case .screenshot: return "Looking at the page"
        case .click:
            if let name = clean(refName) { return "Clicking “\(name)”" }
            return "Clicking"
        case .hover: return "Pointing at something"
        case .drag: return "Moving something"
        case .type: return "Typing into a field"
        case .fill: return "Filling in a form"
        case .select: return "Choosing an option"
        case .key: return "Pressing a key"
        case .scroll: return "Scrolling"
        case .wait: return "Waiting"
        case .tabs: return "Looking at the tabs"
        case .handoff: return "Waiting for you"
        case .run: return "Running a script"
        case .browser: return "Looking at your tabs"
        case .page: return "Reading your page"
        case .history: return "Searching your history"
        case .batch:
            let steps = step.steps ?? []
            if steps.count == 1, let only = steps.first { return text(for: only) }
            return steps.isEmpty ? "Working" : "Doing \(steps.count) steps"
        }
    }

    /// `text` without the marks around `code` and **bold** words, for a label that shows none (`AgentStepWords`).
    static func withoutMarks(_ text: String) -> String { AgentStepWords.withoutMarks(text) }

    /// One line without control, format (bidi, zero-width) or line-separator characters, runs of blanks collapsed;
    /// truncated to `limit` characters when given.
    static func singleLine(_ text: String, limit: Int? = nil) -> String { AgentStepWords.oneLine(text, limit: limit) }

    /// One line, no control or bidi characters, ≤ `maxNameLength`.
    static func clean(_ name: String?) -> String? {
        guard let name else { return nil }
        var out = ""
        for scalar in name.unicodeScalars {
            if scalar.properties.generalCategory == .control || scalar.properties.generalCategory == .format { out += " "; continue }
            out.unicodeScalars.append(scalar)
        }
        let collapsed = out.split(whereSeparator: { $0 == " " || $0 == "\n" || $0 == "\t" }).joined(separator: " ")
        guard !collapsed.isEmpty else { return nil }
        return collapsed.count > maxNameLength ? String(collapsed.prefix(maxNameLength - 1)) + "…" : collapsed
    }

    /// The quoted name of `ref` in a snapshot body (`b13 button "Place order"`, possibly indented or with a diff mark).
    static func name(of ref: String, in snapshot: String) -> String? {
        for line in snapshot.split(separator: "\n", omittingEmptySubsequences: true) {
            var text = Substring(line.drop(while: { $0 == " " || $0 == "+" || $0 == "-" || $0 == "~" }))
            guard text.hasPrefix(ref + " ") else { continue }
            text = text.dropFirst(ref.count + 1)
            guard let open = text.firstIndex(of: "\"") else { return nil }
            let rest = text[text.index(after: open)...]
            guard let close = rest.lastIndex(of: "\"") ?? rest.firstIndex(of: "\"") else { return nil }
            // The name ends at the quote that closes it (the first unescaped one).
            var end = rest.startIndex
            var escaped = false
            var found: String.Index?
            while end < rest.endIndex {
                let c = rest[end]
                if escaped { escaped = false } else if c == "\\" { escaped = true } else if c == "\"" { found = end; break }
                end = rest.index(after: end)
            }
            let value = String(rest[rest.startIndex..<(found ?? close)])
            return value.isEmpty ? nil : value
        }
        return nil
    }
}
