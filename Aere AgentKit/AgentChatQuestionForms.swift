//
//  AgentChatQuestionForms.swift
//  Aere AgentKit
//
//  (Decision cards, 2026-12-14) An agent's own questions to the person, as each harness sends them, turned into
//  `AgentChatQuestion`s (asked one after another) and the answers turned back into what the harness expects:
//
//  - **ACP form elicitation** (`elicitation/create`, mode `form`). Claude Code's adapter sends its AskUserQuestion tool
//    this way once the client advertises `elicitation.form` (without it, the adapter turns AskUserQuestion off).
//    Fields are `question_<n>` (a `oneOf` single choice, or an `array` of `anyOf` for several) with an optional
//    `question_<n>_custom` text field ("Other"). Other forms work too: a choice field, a yes/no field, a text or number
//    field each become one question. The answer is `{action: accept, content: {...}}`, `decline` (every question
//    skipped) or `cancel`.
//  - **Codex `item/tool/requestUserInput`** (`request_user_input`): `questions[{id, header, question, isOther, isSecret,
//    options[{label, description}]}]`, answered `{answers: {<id>: {answers: [String]}}}`.
//
//  Aere only renders what the harness sends and returns what the person picked; it never answers for them.
//

import Foundation

nonisolated public enum AgentChatQuestionForms {
    /// One question of a form and where its answer goes.
    public struct Field: Sendable, Equatable {
        public enum Kind: Sendable, Equatable { case choice, choices, text, number, integer, boolean }
        public var key: String
        /// The companion "Other" field the person's own words go to (Claude Code's `question_<n>_custom`).
        public var otherKey: String?
        public var kind: Kind
        public var question: AgentChatQuestion
    }

    // MARK: ACP elicitation

    /// The questions of an ACP form elicitation (`requestedSchema`), in the form's order. Nil: nothing Aere can ask.
    public static func fields(fromElicitation params: [String: Any]) -> [Field]? {
        if let mode = params["mode"] as? String, mode != "form" { return nil }
        let message = (params["message"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard let schema = params["requestedSchema"] as? [String: Any],
              let properties = schema["properties"] as? [String: Any], !properties.isEmpty else { return nil }
        let keys = properties.keys.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        let customs = Set(keys.filter { key in key.hasSuffix("_custom") && properties[String(key.dropLast(7))] != nil })
        var fields: [Field] = []
        for key in keys where !customs.contains(key) {
            guard let property = properties[key] as? [String: Any] else { continue }
            let otherKey = customs.contains(key + "_custom") ? key + "_custom" : nil
            let title = property["title"] as? String
            let description = property["description"] as? String
            // A lone field's question is the form's message; several fields each carry their own.
            let text = [description, keys.count - customs.count == 1 ? message : nil, title, message]
                .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }.first { !$0.isEmpty } ?? "The agent asks"
            let header = title == text ? nil : title
            let type = property["type"] as? String
            switch type {
            case "string":
                let choices = Self.choices(property)
                if choices.isEmpty {
                    fields.append(Field(key: key, otherKey: nil, kind: .text,
                                        question: AgentChatQuestion(header: header, text: text, options: [], allowsOther: true)))
                } else {
                    fields.append(Field(key: key, otherKey: otherKey, kind: .choice,
                                        question: AgentChatQuestion(header: header, text: text, options: choices, allowsOther: otherKey != nil)))
                }
            case "array":
                let choices = Self.choices(property["items"] as? [String: Any] ?? [:])
                guard !choices.isEmpty else { continue }
                fields.append(Field(key: key, otherKey: otherKey, kind: .choices,
                                    question: AgentChatQuestion(header: header, text: text, options: choices, multiSelect: true,
                                                                allowsOther: otherKey != nil)))
            case "boolean":
                fields.append(Field(key: key, otherKey: nil, kind: .boolean,
                                    question: AgentChatQuestion(header: header, text: text, options: [.init(label: "Yes"), .init(label: "No")])))
            case "number", "integer":
                fields.append(Field(key: key, otherKey: nil, kind: type == "integer" ? .integer : .number,
                                    question: AgentChatQuestion(header: header, text: text, options: [], allowsOther: true)))
            default:
                continue
            }
        }
        guard !fields.isEmpty else { return nil }
        for index in fields.indices { fields[index].question.position = (index, fields.count) }
        return fields
    }

    /// A choice field's options: `oneOf` / `anyOf` of `{const, title, description}`, or a plain `enum` (with
    /// `enumNames`).
    static func choices(_ schema: [String: Any]) -> [AgentChatQuestion.Choice] {
        if let list = (schema["oneOf"] ?? schema["anyOf"]) as? [[String: Any]] {
            return list.compactMap { option in
                guard let value = option["const"] as? String else { return nil }
                return .init(label: (option["title"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? value,
                             detail: option["description"] as? String)
            }
        }
        if let values = schema["enum"] as? [String] {
            let names = schema["enumNames"] as? [String]
            return values.enumerated().map { .init(label: names?.indices.contains($0.offset) == true ? names![$0.offset] : $0.element) }
        }
        return []
    }

    /// The `elicitation/create` answer for the person's answers (one per field; nil: skipped). Every question skipped
    /// declines; `cancelled` cancels.
    public static func elicitationResult(_ fields: [Field], answers: [[String]?], cancelled: Bool) -> [String: Any] {
        if cancelled { return ["action": "cancel"] }
        guard answers.contains(where: { $0 != nil }) else { return ["action": "decline"] }
        var content: [String: Any] = [:]
        for (field, answer) in zip(fields, answers) {
            guard let answer, !answer.isEmpty else { continue }
            let labels = Set(field.question.options.map(\.label))
            // A choice's value is its `const`: find it back from the label shown.
            func value(_ label: String) -> String { constant(for: label, in: field) ?? label }
            switch field.kind {
            case .choice:
                let picked = answer.first { labels.contains($0) }
                let words = answer.filter { !labels.contains($0) }.joined(separator: ", ")
                if let picked { content[field.key] = value(picked) }
                if !words.isEmpty {
                    if let other = field.otherKey { content[other] = words } else if picked == nil { content[field.key] = words }
                }
            case .choices:
                content[field.key] = answer.filter { labels.contains($0) }.map(value)
                let words = answer.filter { !labels.contains($0) }.joined(separator: ", ")
                if !words.isEmpty, let other = field.otherKey { content[other] = words }
            case .text:
                content[field.key] = answer.joined(separator: ", ")
            case .number:
                if let number = Double(answer[0].trimmingCharacters(in: .whitespaces)) { content[field.key] = number }
            case .integer:
                if let number = Int(answer[0].trimmingCharacters(in: .whitespaces)) { content[field.key] = number }
            case .boolean:
                if answer.first == "Yes" { content[field.key] = true } else if answer.first == "No" { content[field.key] = false }
            }
        }
        return ["action": "accept", "content": content]
    }

    /// The labels' constants are kept beside the fields by `constants` (labels may differ from the values sent).
    nonisolated(unsafe) private static var constantsByField: [String: [String: String]] = [:]
    private static let lock = NSLock()

    static func constant(for label: String, in field: Field) -> String? {
        lock.lock(); defer { lock.unlock() }
        return constantsByField[field.key + "\u{1F}" + field.question.text]?[label]
    }

    /// Remembers, for `fields` of `params`, which value each shown label stands for.
    public static func rememberConstants(_ fields: [Field], params: [String: Any]) {
        let properties = (params["requestedSchema"] as? [String: Any])?["properties"] as? [String: Any] ?? [:]
        lock.lock(); defer { lock.unlock() }
        for field in fields {
            guard let property = properties[field.key] as? [String: Any] else { continue }
            let schema = field.kind == .choices ? (property["items"] as? [String: Any] ?? [:]) : property
            var map: [String: String] = [:]
            if let list = (schema["oneOf"] ?? schema["anyOf"]) as? [[String: Any]] {
                for option in list {
                    guard let value = option["const"] as? String else { continue }
                    map[(option["title"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? value] = value
                }
            } else if let values = schema["enum"] as? [String] {
                let names = schema["enumNames"] as? [String]
                for (index, value) in values.enumerated() { map[names?.indices.contains(index) == true ? names![index] : value] = value }
            }
            constantsByField[field.key + "\u{1F}" + field.question.text] = map
        }
    }

    // MARK: Codex request_user_input

    /// The questions of a Codex `item/tool/requestUserInput` request, with their ids.
    public static func codexQuestions(_ params: [String: Any]) -> [(id: String, question: AgentChatQuestion)] {
        let list = (params["questions"] as? [[String: Any]]) ?? []
        var out: [(String, AgentChatQuestion)] = []
        for entry in list {
            guard let id = entry["id"] as? String, let text = entry["question"] as? String,
                  !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
            let options = ((entry["options"] as? [[String: Any]]) ?? []).compactMap { option -> AgentChatQuestion.Choice? in
                guard let label = option["label"] as? String, !label.isEmpty else { return nil }
                return .init(label: label, detail: (option["description"] as? String).flatMap { $0.isEmpty ? nil : $0 })
            }
            out.append((id, AgentChatQuestion(header: entry["header"] as? String, text: text, options: options,
                                              allowsOther: (entry["isOther"] as? Bool) ?? false,
                                              isSecret: (entry["isSecret"] as? Bool) ?? false)))
        }
        for index in out.indices { out[index].1.position = (index, out.count) }
        return out
    }

    /// The `requestUserInput` answer: each question's answers by id (a skipped one is left out).
    public static func codexResult(ids: [String], answers: [[String]?]) -> [String: Any] {
        var map: [String: Any] = [:]
        for (id, answer) in zip(ids, answers) {
            guard let answer, !answer.isEmpty else { continue }
            map[id] = ["answers": answer]
        }
        return ["answers": map]
    }
}
