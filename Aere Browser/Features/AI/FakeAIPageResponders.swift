//
//  FakeAIPageResponders.swift
//  Aere Browser
//
//  (M16c) What `FakeAIEngine` answers when a test scripted nothing for Summarise Page (`pageSummary`) and Ask on Page
//  (`pageAnswer`). Deterministic and built only from the prompt's own blocks, so tests can predict it:
//    • pageSummary: the first three sentences (of 15+ characters) of the last data block, as "- " lines (two when
//      the task says it is one part of a longer page).
//    • pageAnswer: the sentence of the "page" block(s) sharing the most words with the "question" block (at least two
//      words, or one when the question has at most two), as the answer and its only quote, found = true; below that
//      "The page doesn't say." with found = false.
//  Every other task keeps the foundation's default ("Fake <task id> answer." / `{}`).
//

import Foundation

extension FakeAIEngine {
    nonisolated static func defaultOutput(for request: RecordedRequest, guided: Bool) -> Output {
        switch request.taskID {
        case AITask.pageSummary.id: return .text(summaryLines(for: request))
        case AITask.pageAnswer.id: return .json(answerJSON(for: request))
        default: return guided ? .json("{}") : .text("Fake \(request.taskID) answer.")
        }
    }

    nonisolated static func sentences(of text: String) -> [String] {
        var result: [String] = []
        text.enumerateSubstrings(in: text.startIndex..., options: .bySentences) { sentence, _, _, _ in
            guard let sentence = sentence?.trimmingCharacters(in: .whitespacesAndNewlines), sentence.count >= 15 else { return }
            result.append(sentence)
        }
        return result
    }

    private nonisolated static func summaryLines(for request: RecordedRequest) -> String {
        let source = request.untrusted.last?.text ?? ""
        let count = request.trusted.contains("part of a longer page") ? 2 : 3
        let picked = Array(sentences(of: source).prefix(count))
        if picked.isEmpty { return "- Nothing to summarise." }
        return picked.map { "- " + $0.replacingOccurrences(of: "\n", with: " ") }.joined(separator: "\n")
    }

    private nonisolated static func answerJSON(for request: RecordedRequest) -> String {
        let question = request.untrusted.first { $0.label == "question" }?.text ?? ""
        let page = request.untrusted.filter { $0.label == "page" }.map(\.text).joined(separator: "\n")
        let wanted = Set(PageRetrieval.terms(of: question))
        var best: (score: Int, sentence: String)?
        for sentence in sentences(of: page) {
            let score = Set(PageRetrieval.terms(of: sentence)).intersection(wanted).count
            if score > (best?.score ?? 0) { best = (score, sentence) }
        }
        var object: [String: Any] = ["answer": "The page doesn't say.", "quote": "", "secondQuote": "", "thirdQuote": "", "found": false]
        if let best, best.score >= min(2, max(1, wanted.count)) {
            object = ["answer": best.sentence, "quote": best.sentence, "secondQuote": "", "thirdQuote": "", "found": true]
        }
        let data = (try? JSONSerialization.data(withJSONObject: object)) ?? Data("{}".utf8)
        return String(decoding: data, as: UTF8.self)
    }
}
