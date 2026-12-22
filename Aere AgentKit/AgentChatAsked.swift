//
//  AgentChatAsked.swift
//  Aere AgentKit
//
//  (2026-12-22) Questions an agent asks without waiting for them: Codex's `request_user_input_async`, which it has outside
//  its Plan mode too (checked against codex-cli 0.177.4 and 0.179.0). They come as an ordinary `agentMessage` item with
//  `questions: [{title, options: [String]?}]` beside its text (the same questions, written out). Codex waits for nobody:
//  its turn goes on or ends, and the answers come back as a message from the person, in the form Codex's own app writes:
//
//      <send_user_message_question_reply>
//      [{"answer":"#general","question":"Which channel?","questionItemId":"[\"request_user_input_async\",\"call_1\",0]"}]
//      </send_user_message_question_reply>
//
//  Each question may be left out of that, which is what skipping one means.
//

import Foundation

nonisolated public struct AgentChatAsked: Sendable, Equatable {
    /// The item's id (the tool call's).
    public var id: String
    /// Any of them takes the person's own words too, as in Codex's own app.
    public var questions: [AgentChatQuestion]
    /// The same questions as the agent's message has them, for where they can't be asked.
    public var text: String

    private static let tool = "request_user_input_async"
    private static let opening = "<send_user_message_question_reply>"
    private static let closing = "</send_user_message_question_reply>"

    public init(id: String, questions: [AgentChatQuestion], text: String) {
        self.id = id
        self.questions = questions
        self.text = text
        for index in self.questions.indices { self.questions[index].position = (index, self.questions.count) }
    }

    /// The questions of a Codex `agentMessage` item. Nil: an ordinary message, or one that can't be asked as it is (its
    /// text then says it).
    public init?(codexItem item: [String: Any]) {
        guard item["type"] as? String == "agentMessage", let id = item["id"] as? String, !id.isEmpty,
              let list = item["questions"] as? [[String: Any]], !list.isEmpty,
              let text = item["text"] as? String, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        let questions = list.compactMap { entry -> AgentChatQuestion? in
            guard let title = entry["title"] as? String, !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            let labels = (entry["options"] as? [String] ?? []).filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            return AgentChatQuestion(text: title, options: labels.map { .init(label: $0) }, allowsOther: true)
        }
        // A question left out would shift the others' places, and (SEC-B2) one with words that don't show isn't asked.
        guard questions.count == list.count, !questions.contains(where: \.hidesAnyText) else { return nil }
        self.init(id: id, questions: questions, text: text)
    }

    /// The person's answers (one per question; nil: skipped) as the message Codex reads. Nil: every one was skipped, and
    /// there is nothing to say.
    public func reply(_ answers: [[String]?]) -> String? {
        let list = zip(questions.indices, answers).compactMap { index, answer -> [String: String]? in
            guard let answer, !answer.isEmpty,
                  let item = Self.json([Self.tool, id, index] as [Any]) else { return nil }
            return ["answer": answer.joined(separator: ", "), "question": questions[index].text, "questionItemId": item]
        }
        guard !list.isEmpty, let body = Self.json(list) else { return nil }
        return "\(Self.opening)\n\(body)\n\(Self.closing)"
    }

    /// A message made by `reply` (by Aere or by Codex's own app) as people read it. Nil: it is something else.
    public static func readable(_ message: String) -> String? {
        let text = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.hasPrefix(opening), text.hasSuffix(closing), text.count >= opening.count + closing.count else { return nil }
        let body = text.dropFirst(opening.count).dropLast(closing.count)
        guard let list = try? JSONSerialization.jsonObject(with: Data(body.utf8)) as? [[String: Any]] else { return nil }
        let lines = list.compactMap { entry -> String? in
            guard let question = entry["question"] as? String, let answer = entry["answer"] as? String else { return nil }
            return "Re: \(question)\n\(answer)"
        }
        return lines.isEmpty ? nil : lines.joined(separator: "\n\n")
    }

    private static func json(_ value: Any) -> String? {
        guard let data = try? JSONSerialization.data(withJSONObject: value, options: [.sortedKeys, .withoutEscapingSlashes]) else { return nil }
        return String(decoding: data, as: UTF8.self)
    }
}
