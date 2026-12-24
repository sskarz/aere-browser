//
//  AgentAttentionCaption.swift
//  Aere Browser
//
//  (M18b, stream attention) The one plain line the monitor shows for a step ("Opening github.com", "Clicking “Sign in”").
//  Never the typed text, a script, a query or a URL path: only the host, the control's visible name (from the snapshot the
//  agent last read) and fixed words.
//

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

    /// `text` without the marks around `code` and **bold** words, for a label that shows none. Only pairs go, and nothing else
    /// does (a link keeps its address: the person has to see it).
    static func withoutMarks(_ text: String) -> String {
        guard text.contains("`") || text.contains("**") else { return text }
        return text.replacingOccurrences(of: #"`([^`]+)`"#, with: "$1", options: .regularExpression)
            .replacingOccurrences(of: #"\*\*(?=\S)([^*]+?)(?<=\S)\*\*"#, with: "$1", options: .regularExpression)
    }

    /// One line without control, format (bidi, zero-width) or line-separator characters, runs of blanks collapsed;
    /// truncated to `limit` characters when given.
    static func singleLine(_ text: String, limit: Int? = nil) -> String {
        if let limit, let head = singleLineHead(text, limit: limit) { return head }
        var out = ""
        for scalar in text.unicodeScalars {
            switch scalar.properties.generalCategory {
            case .control, .format, .lineSeparator, .paragraphSeparator: out += " "
            default: out.unicodeScalars.append(scalar)
            }
        }
        let flat = out.split(whereSeparator: { $0 == " " }).joined(separator: " ")
        guard let limit, flat.count > limit else { return flat }
        return String(flat.prefix(limit - 1)) + "…"
    }

    /// (Perf) `singleLine(text, limit:)` of a long text from its head only: the line is decided by its first `limit + 1`
    /// characters, so a 4,000-character tool output or a 20,000-character thought isn't folded whole for a 600-character
    /// line (the Agent pane's activity rows do this for every tool on every redraw while a turn runs). Looks at the first
    /// `2 * limit + 64` scalars; nil when the text is shorter or that head doesn't decide the line (runs of blanks or
    /// long grapheme clusters filled it): the caller then folds the whole text, as before.
    private static func singleLineHead(_ text: String, limit: Int) -> String? {
        guard limit > 0 else { return nil }
        let scalars = text.unicodeScalars
        guard let end = scalars.index(scalars.startIndex, offsetBy: 2 * limit + 64, limitedBy: scalars.endIndex),
              end < scalars.endIndex else { return nil }
        // The same scalar-for-scalar replacement as below, over the head only.
        var folded = String.UnicodeScalarView()
        for scalar in scalars[..<end] {
            switch scalar.properties.generalCategory {
            case .control, .format, .lineSeparator, .paragraphSeparator: folded.append(" ")
            default: folded.append(scalar)
            }
        }
        let head = String(folded)
        // Every character of the head but its last is a character of the whole text's fold (the last may go on past
        // the head). Blanks between words become one, none at the start (split + join, built as it goes).
        guard let last = head.indices.last else { return nil }
        var flat = ""
        var blank = false
        for character in head[..<last] {
            if character == " " {
                blank = true
                continue
            }
            if blank, !flat.isEmpty { flat.append(" ") }
            blank = false
            flat.append(character)
        }
        guard flat.count > limit else { return nil }
        return String(flat.prefix(limit - 1)) + "…"
    }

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
