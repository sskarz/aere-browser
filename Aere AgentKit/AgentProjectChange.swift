//
//  AgentProjectChange.swift
//  AereAgentKit
//
//  (Agents set up their project, 2026-12-29) What an agent wants to change about its own project: a tool or a skill it wants to have, or
//  other instructions and models. It hangs on the question that asks the person (`AgentChatQuestion.change`), so a card on this Mac, on
//  another one and on a phone shows all of what a yes would do (docs/features/project-changes.md).
//
//  Never a key's value: a tool only names the keys it needs, and the person types them on the card.
//
//  Only Foundation here: the iPhone app and the Linux host are built with it too.
//

import Foundation

nonisolated public struct AgentProjectChange: Codable, Equatable, Sendable {
    public struct Tool: Codable, Equatable, Sendable {
        public var name: String
        /// The command it runs, or its web address.
        public var target: String
        /// It runs a program on the Mac.
        public var isProgram: Bool
        /// The names of the keys it needs.
        public var keys: [String]
        public init(name: String, target: String, isProgram: Bool, keys: [String] = []) {
            self.name = name
            self.target = target
            self.isProgram = isProgram
            self.keys = keys
        }
    }

    public struct Skill: Codable, Equatable, Sendable {
        public var name: String
        /// When agents use it.
        public var summary: String
        public var text: String
        public init(name: String, summary: String, text: String) {
            self.name = name
            self.summary = summary
            self.text = text
        }
    }

    public struct Instructions: Codable, Equatable, Sendable {
        public var old: String
        public var new: String
        public init(old: String, new: String) {
            self.old = old
            self.new = new
        }

        /// The lines that go, stay and come, in their place. All of them: the card shows each.
        public var lines: [Line] {
            let before = Self.split(old), after = Self.split(new)
            let difference = after.difference(from: before)
            var gone: [Int: String] = [:], come: [Int: String] = [:]
            for change in difference {
                switch change {
                case .remove(let offset, let text, _): gone[offset] = text
                case .insert(let offset, let text, _): come[offset] = text
                }
            }
            var lines: [Line] = [], i = 0, j = 0
            while i < before.count || j < after.count {
                if let text = gone[i], i < before.count {
                    lines.append(Line(.gone, text))
                    i += 1
                } else if let text = come[j], j < after.count {
                    lines.append(Line(.new, text))
                    j += 1
                } else {
                    guard i < before.count, j < after.count else { break }
                    lines.append(Line(.same, before[i]))
                    i += 1
                    j += 1
                }
            }
            return lines
        }

        /// `lines`, with a long run of ones that stay cut to its ends. What goes and comes is always all there.
        public var shortLines: [Line] {
            var short: [Line] = [], run: [Line] = []
            func close(isLast: Bool) {
                let before = short.isEmpty ? 0 : 1, after = isLast ? 0 : 1
                if run.count > before + after + 1 {
                    short += run.prefix(before) + [Line(.same, "\u{22EF}")] + run.suffix(after)
                } else {
                    short += run
                }
                run = []
            }
            for line in lines {
                if line.kind == .same { run.append(line) } else {
                    close(isLast: false)
                    short.append(line)
                }
            }
            close(isLast: true)
            return short
        }

        private static func split(_ text: String) -> [String] { text.isEmpty ? [] : text.components(separatedBy: "\n") }
    }

    public struct Line: Equatable, Sendable {
        public enum Kind: Equatable, Sendable { case same, gone, new }
        public var kind: Kind
        public var text: String
        public init(_ kind: Kind, _ text: String) {
            self.kind = kind
            self.text = text
        }
    }

    /// The model the coordinator, or new threads, use.
    public struct Model: Codable, Equatable, Sendable {
        /// "coordinator" or "thread".
        public var role: String
        /// Whose model it is ("codex").
        public var agent: String
        /// Nil: the agent's own pick (Automatic).
        public var value: String?
        /// As the card says them: "Opus 5.6", "Codex · GPT-6".
        public var old: String
        public var new: String
        public init(role: String, agent: String, value: String?, old: String, new: String) {
            self.role = role
            self.agent = agent
            self.value = value
            self.old = old
            self.new = new
        }

        /// "New threads use".
        public var title: String { role == "coordinator" ? "The coordinator uses" : "New threads use" }
    }

    /// The project's name.
    public var project: String
    public var tool: Tool?
    public var skill: Skill?
    public var instructions: Instructions?
    public var models: [Model]?

    public init(project: String, tool: Tool? = nil, skill: Skill? = nil, instructions: Instructions? = nil, models: [Model] = []) {
        self.project = project
        self.tool = tool
        self.skill = skill
        self.instructions = instructions
        self.models = models.isEmpty ? nil : models
    }

    /// What is added; nil: something that is there is changed.
    public var added: String? { tool?.name ?? skill?.name }
    /// What the field for key `name` says.
    public func hint(forKey name: String) -> String { keys.count == 1 ? "\(tool?.name ?? "") key (\(name))" : name }
    /// The names of the keys the person has to type for a yes.
    public var keys: [String] { tool?.keys ?? [] }

    // MARK: In words

    public var question: String { added.map { "Add \($0) to \(project)?" } ?? "Change \(project)?" }
    public var yes: String { added == nil ? "Change" : "Add" }
    public var no: String { added == nil ? "Don\u{2019}t change" : "Don\u{2019}t add" }

    /// Where it is now, as the quiet line in the chat says it.
    public enum State: String, Codable, Sendable { case working, done, undone, failed }

    public func line(_ state: State) -> String {
        switch (state, added) {
        case (.working, let name?): "Adding \(name) to \(project)\u{2026}"
        case (.working, nil): "Changing \(project)\u{2026}"
        case (.done, let name?): "\(name) added to \(project)"
        case (.done, nil): "\(project) changed"
        case (.undone, let name?): "\(name) removed"
        case (.undone, nil): "Changed back"
        case (.failed, let name?): "\(name) couldn\u{2019}t be added"
        case (.failed, nil): "\(project) couldn\u{2019}t be changed"
        }
    }

    /// What it is, in one line, for a list of changes: "Parcels, a tool", "Instructions and models".
    public var title: String {
        if let tool { return "\(tool.name), a tool" }
        if let skill { return "\(skill.name), a skill" }
        return switch (instructions != nil, models?.isEmpty == false) {
        case (true, true): "Instructions and models"
        case (true, false): "Instructions"
        default: "Models"
        }
    }

    // MARK: Limits

    /// All of a skill is on its card, so it can't be a long one.
    public static let maxSkillCharacters = 8_000

    /// Any of the words it brings holds characters that don't show, so the card would say something else than what is done. (Not those
    /// that were there before: nobody could change them any more.)
    public var hidesAnyText: Bool {
        var words = (models ?? []).flatMap { [$0.new, $0.value ?? ""] }
        if let tool { words += [tool.name, tool.target] + tool.keys }
        if let skill { words += [skill.name, skill.summary, skill.text] }
        if let instructions { words += instructions.lines.filter { $0.kind == .new }.map(\.text) }
        return words.contains(where: Self.hidesText)
    }

    /// Stricter than for a question: this text stays, and agents read it as orders. (The emoji joiner is allowed between two emoji only,
    /// and the sign that makes a character an emoji once after one that can be.)
    public static func hidesText(_ text: String) -> Bool {
        var before: Unicode.Scalar?
        let all = Array(text.unicodeScalars)
        for (index, scalar) in all.enumerated() {
            defer { before = scalar }
            if scalar == "\n" || scalar == "\t" { continue }
            if scalar.value == 0x200D {
                let next = all.indices.contains(index + 1) ? all[index + 1] : nil
                func isEmoji(_ scalar: Unicode.Scalar?) -> Bool { scalar.map { $0.value == 0xFE0F || $0.properties.isEmoji && $0.value > 0x7F || $0.properties.isEmojiModifier } ?? false }
                if isEmoji(before), isEmoji(next) { continue }
                return true
            }
            if scalar.value == 0xFE0F, let before, before.properties.isEmoji {
                if before.value > 0x7F || all.indices.contains(index + 1) && all[index + 1].value == 0x20E3 { continue }
                return true
            }
            // (Whole sentences can be written in variation selectors. The empty Braille sign is a space that isn't one.)
            if scalar.properties.isDefaultIgnorableCodePoint || scalar.properties.isVariationSelector || scalar.value == 0x2800 { return true }
            switch scalar.properties.generalCategory {
            case .format, .control, .privateUse, .unassigned, .surrogate, .lineSeparator, .paragraphSeparator: return true
            default: continue
            }
        }
        return false
    }

    /// The question a card asks about it.
    public var asked: AgentChatQuestion {
        var question = AgentChatQuestion(text: self.question, options: [.init(label: yes)])
        question.change = self
        return question
    }
}
