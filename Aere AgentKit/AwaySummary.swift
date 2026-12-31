//
//  AwaySummary.swift
//  AereAgentKit
//
//  (2026-12-22) "While you were away" as one line: what a project's threads worked on while Aere was in the background.
//  "Finished redrawing the toolbar icons. Still fixing the export button. +5 more"
//
//  Two halves, so the line is never wrong about how a thread stands:
//    • the status words ("Finished", "Still", "Waiting for you") are Aere's, from the thread's real state (`State`);
//    • what it worked on ("redrawing the toolbar icons") is a phrase by the on-device model (`AwaySummaries`), checked by
//      `AwayPhrase.accept`. Without one the thread's title stands there: "Finished: Redraw the icons."
//
//  Only what is said: `AwaySummaryRow` draws it on the Mac, `CardView` on the iPhone (it comes there with its card, `RemoteCard`).
//

import Foundation

/// The line of one project, kept with its card.
nonisolated public struct AwaySummary: Codable, Equatable, Sendable {
    /// How a thread stands when the person comes back, in the order the line says it.
    public enum State: String, Codable, Sendable, CaseIterable {
        /// It asked the person something.
        case waiting
        case failed
        /// Resolved: nothing is left for it (it said so, its pull request merged, or the person did).
        case finished
        /// It reported, with no word that it is done.
        case reported
        /// Its turn ended without a report.
        case paused
        case working

        /// The bold words, and what joins them to a phrase that starts with an "-ing" word.
        public var words: (bold: String, joint: String) {
            switch self {
            case .waiting: ("Waiting for you", " while ")
            case .failed: ("Ran into a problem", " while ")
            case .finished: ("Finished", " ")
            case .reported: ("Reported back", " after ")
            case .paused: ("Paused", " after ")
            case .working: ("Still", " ")
            }
        }

        /// The bold words before thread titles.
        public var titleWords: String { self == .working ? "Still working:" : words.bold + ":" }

        public var rank: Int { Self.allCases.firstIndex(of: self) ?? 0 }
    }

    public struct Part: Codable, Equatable, Sendable {
        /// The thread's `projectKey`.
        public var thread: UUID
        /// "t3" ("" when it has none).
        public var label: String
        public var title: String
        /// "redrawing the toolbar icons"; nil: the title stands in.
        public var phrase: String?
        public var state: State

        public init(thread: UUID, label: String, title: String, phrase: String? = nil, state: State) {
            self.thread = thread
            self.label = label
            self.title = title
            self.phrase = phrase
            self.state = state
        }

        public var name: String { label.isEmpty ? title : "\(label) · \(title)" }
    }

    /// What the line is made of, in order.
    public enum Piece: Equatable {
        case bold(String)
        case text(String)
        /// A part's words (they open its thread).
        case part(Part, String)
        /// "+5 more" (opens the list of threads).
        case more(Int)

        public var string: String {
            switch self {
            case .bold(let text), .text(let text), .part(_, let text): text
            case .more(let count): "+\(count) more"
            }
        }
    }

    /// In the order the line says them.
    public var parts: [Part]
    /// "1 min".
    public var away: String

    /// Parts kept with a card.
    public static let maxParts = 40

    /// `parts` newest first; the ones that need the person come to the front. Those of one state with a phrase go before
    /// those with a title, so each group is said once.
    public init(parts: [Part], away: String) {
        func rank(_ part: Part) -> Int { part.state.rank * 2 + (part.phrase == nil ? 1 : 0) }
        self.parts = Array(parts.enumerated().sorted { (rank($0.element), $0.offset) < (rank($1.element), $1.offset) }
            .map(\.element).prefix(Self.maxParts))
        self.away = away
    }

    /// The line with its first `count` parts; the others are counted.
    public func pieces(showing count: Int) -> [Piece] {
        let shown = Array(parts.prefix(max(1, count)))
        var pieces: [Piece] = []
        var start = 0
        while start < shown.count {
            let first = shown[start]
            let isPhrase = first.phrase != nil
            let end = shown[start...].firstIndex { $0.state != first.state || ($0.phrase != nil) != isPhrase } ?? shown.count
            if start > 0 { pieces.append(.text(" ")) }
            pieces.append(.bold(isPhrase ? first.state.words.bold : first.state.titleWords))
            pieces.append(.text(isPhrase ? first.state.words.joint : " "))
            for index in start..<end {
                if index > start { pieces.append(.text(index == end - 1 ? " and " : ", ")) }
                pieces.append(.part(shown[index], shown[index].phrase ?? shown[index].title))
            }
            // A title can end its own sentence ("Why is the page slow?").
            let last = (shown[end - 1].phrase ?? shown[end - 1].title).last
            if last.map({ !".!?…".contains($0) }) ?? true { pieces.append(.text(".")) }
            start = end
        }
        if parts.count > shown.count { pieces += [.text(" "), .more(parts.count - shown.count)] }
        return pieces
    }

    /// The whole line in words (VoiceOver, tests).
    public var text: String { pieces(showing: parts.count).map(\.string).joined() }

    /// One compact bullet row for the expanded Folded Catch-Up Pill (`a7` Option B).
    public struct Bullet: Equatable, Sendable, Identifiable {
        public var thread: UUID
        public var label: String
        public var state: State
        public var stateWord: String
        public var detail: String
        public var id: UUID { thread }

        public var accessibilityLine: String {
            [stateWord, label.isEmpty ? nil : label, detail].compactMap { $0 }.joined(separator: " · ")
        }
    }

    /// True when any thread needs the person's attention (`.waiting` or `.failed`).
    public var needsAttention: Bool {
        parts.contains { $0.state == .waiting || $0.state == .failed }
    }

    /// Concise label for the collapsed Folded Catch-Up Pill (e.g. `"3 updates while away · 2 h"` or `"1 waiting · 2 more · 40 min"`).
    public var pillTitle: String {
        let waiting = parts.filter { $0.state == .waiting }.count
        let failed = parts.filter { $0.state == .failed }.count
        let lead: String
        if waiting > 0 {
            let rest = parts.count - waiting
            lead = rest > 0 ? "\(waiting) waiting \u{00B7} \(rest) more" : "\(waiting) waiting"
        } else if failed > 0 {
            let rest = parts.count - failed
            let noun = failed == 1 ? "issue" : "issues"
            lead = rest > 0 ? "\(failed) \(noun) \u{00B7} \(rest) more" : "\(failed) \(noun)"
        } else if parts.count == 1 {
            lead = "1 update while away"
        } else {
            lead = "\(parts.count) updates while away"
        }
        return away.isEmpty ? lead : "\(lead) \u{00B7} \(away)"
    }

    /// Scannable bullet breakdown shown when the Folded Catch-Up Pill expands.
    public var bullets: [Bullet] {
        parts.map { part in
            let stateWord: String = switch part.state {
            case .waiting: "Waiting"
            case .failed: "Problem"
            case .finished: "Finished"
            case .reported: "Reported"
            case .paused: "Paused"
            case .working: "Working"
            }
            return Bullet(thread: part.thread, label: part.label, state: part.state,
                          stateWord: stateWord, detail: part.phrase ?? part.title)
        }
    }

    /// "1 min", "2 h", "3 days".
    public static func duration(_ seconds: TimeInterval) -> String {
        let minutes = max(1, Int(seconds / 60))
        if minutes < 60 { return "\(minutes) min" }
        if minutes < 24 * 60 { return "\(minutes / 60) h" }
        let days = minutes / (24 * 60)
        return days == 1 ? "1 day" : "\(days) days"
    }
}
