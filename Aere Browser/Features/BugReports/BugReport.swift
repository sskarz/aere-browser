//
//  BugReport.swift
//  Aere Browser
//
//  (Report Bug, 2026-12-19) What one bug report holds: the JSON the app sends to the bug relay (tools/bug-relay, schema 1),
//  and the plain lines the Report Bug card shows so a person sees everything that leaves the Mac before it does.
//
//  Never in a report: addresses, page or tab titles, page text, file or folder names, chats, the user name, the Mac's name,
//  or any id that could follow a person from one report to the next. Every text is cleaned by `BugReportScrubber`.
//

import Foundation

nonisolated struct BugReport: Codable, Equatable, Sendable {
    enum Kind: String, Codable, Sendable {
        /// Aere quit unexpectedly last time (its crash report).
        case crash
        /// Something failed while Aere kept running (an exception AppKit caught).
        case problem
        /// The person chose Report a Bug… themselves.
        case manual
    }

    struct App: Codable, Equatable, Sendable {
        var version: String
        var build: String
        var flavor: String
    }

    struct System: Codable, Equatable, Sendable {
        var macOS: String
        var model: String
        var arch: String
        var memoryGB: Int
        var cpuCores: Int
        var displays: Int
        var lowPower: Bool
        var thermal: String
    }

    struct Problem: Codable, Equatable, Sendable {
        /// "EXC_BREAKPOINT", "NSRangeException".
        var type: String
        var signal: String?
        /// The exception's reason, cleaned.
        var reason: String?
        /// What the system or Swift wrote at the end ("Fatal error: …"), cleaned.
        var messages: [String]
        /// "main", or the queue's name.
        var thread: String?
        /// The stack of the thread that failed, top first: "0  Aere Browser  0x1a2b3c" or with a symbol.
        var frames: [String]
        /// Where an Objective-C exception was thrown, when that differs from `frames`.
        var exceptionFrames: [String]
    }

    /// State as plain counts, switches and short words: "tabs": 12, "reduceMotion": false, "tabSleep": "normal".
    enum Value: Codable, Equatable, Sendable {
        case number(Int)
        case flag(Bool)
        case word(String)

        init(from decoder: Decoder) throws {
            let container = try decoder.singleValueContainer()
            if let flag = try? container.decode(Bool.self) { self = .flag(flag) }
            else if let number = try? container.decode(Int.self) { self = .number(number) }
            else { self = .word(try container.decode(String.self)) }
        }

        func encode(to encoder: Encoder) throws {
            var container = encoder.singleValueContainer()
            switch self {
            case .number(let number): try container.encode(number)
            case .flag(let flag): try container.encode(flag)
            case .word(let word): try container.encode(word)
            }
        }

        var shown: String {
            switch self {
            case .number(let number): String(number)
            case .flag(let flag): flag ? "on" : "off"
            case .word(let word): word
            }
        }
    }

    var schema = 1
    var kind: Kind
    /// The same failure in the same place has the same one; the relay adds a comment to its open issue instead of a new one.
    var fingerprint: String?
    /// One line: "EXC_BREAKPOINT in BrowserWindowController.performSwitch(to:)".
    var summary: String
    /// What the person wrote (cleaned when sent).
    var description: String?
    var app: App
    var system: System
    var state: [String: Value]
    var problem: Problem?

    // MARK: What the card shows

    /// A report of the person's own is titled this until they write something.
    static let manualSummary = "Reported from Aere"
    /// What the person writes is cut here (the relay cuts there too).
    static let mostDescription = 4000

    /// Sets what the person wrote. A report of their own takes its title from the first line of it.
    mutating func setDescription(_ text: String, scrubber: BugReportScrubber) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        description = trimmed.isEmpty ? nil : text
        guard kind == .manual else { return }
        let firstLine = scrubber.scrub(trimmed.components(separatedBy: .newlines).first ?? "", limit: 80)
            .trimmingCharacters(in: .whitespaces)
        summary = firstLine.isEmpty ? Self.manualSummary : firstLine
    }

    /// What the card's "What's sent" shows while the person writes: their own words too, as they look once private things are
    /// taken out.
    func shownLines(writing text: String, scrubber: BugReportScrubber) -> [String] {
        var copy = self
        copy.setDescription(text, scrubber: scrubber)
        var lines = copy.shownLines
        if let said = copy.cleanDescription(scrubber) {
            lines.insert(contentsOf: ["What you wrote:"] + said.components(separatedBy: .newlines).map { "  \($0)" }, at: 1)
        }
        return lines
    }

    /// The description as it is sent (nil: nothing).
    private func cleanDescription(_ scrubber: BugReportScrubber) -> String? {
        guard let clean = description.map({ scrubber.scrub($0, limit: Self.mostDescription) }),
              !clean.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return clean
    }

    /// Every line that is sent besides the description, in plain words.
    var shownLines: [String] {
        let title = kind == .manual && summary == Self.manualSummary ? "[Report] the first line of what you write" : issueTitle
        var lines = ["Title: \(title)",
                     "Aere \(app.version) (\(app.build))\(app.flavor == "dev" ? " Dev" : "") on macOS \(system.macOS)",
                     "Mac: \(system.model), \(system.arch), \(system.memoryGB) GB, \(system.cpuCores) cores, \(system.displays) display\(system.displays == 1 ? "" : "s")",
                     "Low Power Mode \(system.lowPower ? "on" : "off"), heat \(system.thermal)"]
        if !state.isEmpty {
            lines.append("Open now: " + state.keys.sorted().map { "\($0) \(state[$0]!.shown)" }.joined(separator: ", "))
        }
        if let problem {
            lines.append("What went wrong: \(problem.type)\(problem.signal.map { " (\($0))" } ?? "")\(problem.thread.map { " on \($0)" } ?? "")")
            if let reason = problem.reason { lines.append("  \(reason)") }
            lines += problem.messages.map { "  \($0)" }
            if !problem.frames.isEmpty { lines.append("Stack (\(problem.frames.count) lines):") }
            lines += problem.frames.map { "  \($0)" }
            if !problem.exceptionFrames.isEmpty { lines.append("Where it was thrown (\(problem.exceptionFrames.count) lines):") }
            lines += problem.exceptionFrames.map { "  \($0)" }
        }
        return lines
    }

    /// The report as JSON for the relay, the description cleaned one last time.
    func encodedForSending(scrubber: BugReportScrubber) throws -> Data {
        var copy = self
        copy.description = cleanDescription(scrubber)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(copy)
    }

    /// The text of a GitHub issue for "Open on GitHub" (no relay): the same facts as the relay writes, in a form a person
    /// pastes or sends from the new-issue page.
    func issueMarkdown(scrubber: BugReportScrubber) -> String {
        var parts = ["Sent from inside Aere with **Report Bug**."]
        if let fingerprint { parts.append("Fingerprint: `aere-fp-\(fingerprint)`") }
        let said = description.map { scrubber.scrub($0, limit: Self.mostDescription) }?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        parts.append("### What happened\n\n" + (said.isEmpty ? "_Nothing written._" : "~~~~text\n\(said)\n~~~~"))
        // The title is the issue's own (its heading when pasted, its title field on GitHub): not repeated, and never the
        // card's "the first line of what you write" placeholder.
        parts.append("### Details\n\n~~~~text\n" + shownLines.dropFirst().joined(separator: "\n") + "\n~~~~")
        return parts.joined(separator: "\n\n")
    }

    /// "[Crash] EXC_BREAKPOINT in …", as the relay titles the issue.
    var issueTitle: String {
        let prefix = switch kind {
        case .crash: "[Crash]"
        case .problem: "[Problem]"
        case .manual: "[Report]"
        }
        return "\(prefix) \(summary)"
    }
}
