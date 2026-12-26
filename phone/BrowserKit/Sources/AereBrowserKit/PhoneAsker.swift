//
//  PhoneAsker.swift
//  AereBrowserKit
//
//  (iPhone browser) What a page says, in three points, and an answer to a question about it. Apple's on-device model reads it with the Mac's own
//  prompts and checks (docs/features/m16-summarise-ask.md): an answer only counts with the page's own words for it, and nothing leaves the phone.
//

#if !os(Linux)
import Foundation
import FoundationModels

@MainActor
public enum PhoneAsker {
    public nonisolated struct Page: Sendable {
        let text: String
        let language: String?
        /// Nil: there is too little to read. `language`: as `NLLanguage` calls it, nil when that isn't sure.
        public init?(text: String, language: String?) {
            guard text.count >= AIPageTextExtraction.minimumCharacters else { return nil }
            (self.text, self.language) = (text, language)
        }
        #if DEBUG
        /// For the app's demo, where there is no model.
        public var sentences: [String] {
            var all: [String] = []
            text.enumerateSubstrings(in: text.startIndex..., options: .bySentences) { sentence, _, _, _ in
                if let sentence = sentence?.trimmingCharacters(in: .whitespacesAndNewlines), sentence.count > 30 { all.append(sentence) }
            }
            return all
        }
        #endif
    }

    public nonisolated struct Turn: Sendable {
        let question: String, answer: String
        public init(question: String, answer: String) { (self.question, self.answer) = (question, answer) }
    }

    public nonisolated enum Answer: Equatable, Sendable {
        /// `quotes`: the page's own words, one at least.
        case found(String, quotes: [String])
        case notOnPage
    }

    public nonisolated struct Trouble: Error, Equatable, Sendable {
        public let words: String
        public init(words: String) { self.words = words }
    }

    /// Apple Intelligence is on. (It may still be downloading.)
    public static var isOffered: Bool {
        switch AppleFoundationEngine.map(SystemLanguageModel.default.availability) {
        case .available, .unavailable(.modelNotReady): true
        default: false
        }
    }

    public static let mostPoints = 3, longestQuestion = 500
    /// What stands around a page in a request.
    private static let around = 140
    /// Of a long page as many pieces are read, from its start to its end.
    private nonisolated static let mostPieces = 4

    /// `soFar`: the points as they are written.
    public static func points(of page: Page, soFar: @escaping @MainActor ([String]) -> Void) async throws -> [String] {
        try await answering {
            let service = try service(for: page)
            let room = room(for: .pageSummary, in: service)
            let task = #"Summarise the page in exactly 3 lines, the most important first. Each line starts with "- " and is one short sentence. Plain text only, no links."#
            @MainActor func read(_ task: String, _ label: String, _ text: String, _ show: @escaping @MainActor ([String]) -> Void) async throws -> [String] {
                let request = AIRequest(feature: .summarise, task: .pageSummary, prompt: AIPrompt(task, untrusted: [.init(label: label, text: text)]), language: page.language)
                var last = ""
                for try await words in service.stream(request) {
                    last = words
                    show(known(words, in: page))
                }
                try Task.checkCancellation()
                let points = known(last, in: page)
                guard !points.isEmpty else { throw AIFailure.malformedOutput }
                return points
            }
            if AITokenBudget.estimateTokens(page.text) <= room { return try await read(task, "page", page.text, soFar) }
            let text = page.text, pieces = await Task.detached { spread(AITokenBudget.chunks(of: text, budget: room), over: mostPieces) }.value
            var notes: [String] = []
            for piece in pieces {
                notes += try await read(#"Summarise this part of a longer page in 2 or 3 lines. Each line starts with "- ". Plain text only."#, "page", piece) { _ in }
            }
            let all = AITokenBudget.truncated(notes.map { "- " + $0 }.joined(separator: "\n"), toTokens: room)
            return try await read("These notes summarise consecutive parts of one page. " + task.replacingOccurrences(of: "the page", with: "the whole page"), "notes", all, soFar)
        }
    }

    /// `earlier`: what was asked before, the last ones count.
    public static func answer(_ question: String, about page: Page, earlier: [Turn]) async throws -> Answer {
        try await answering {
            let service = try service(for: page)
            let question = String(AIPageTextExtraction.cleanLine(question, maxLength: Int.max).prefix(longestQuestion))
            let before = earlier.suffix(2).map { "Question: \($0.question)\nAnswer: \($0.answer.prefix(300))" }.joined(separator: "\n\n")
            // (The shape of an answer is told to the model too.)
            let room = max(300, room(for: .pageAnswer, in: service) - 260 - AITokenBudget.estimateTokens(question) - AITokenBudget.estimateTokens(before))
            let text = page.text, read = await Task.detached { () -> String in
                guard AITokenBudget.estimateTokens(text) > room else { return text }
                let pieces = AITokenBudget.chunks(of: text, budget: max(100, min(500, room / 3)))
                return PageRetrieval.select(chunks: pieces, question: question, budget: room).map { pieces[$0] }.joined(separator: "\n\u{2026}\n")
            }.value
            var blocks = [AIUntrustedBlock(label: "page", text: read)]
            if !before.isEmpty { blocks.append(.init(label: "earlier", text: before)) }
            blocks.append(.init(label: "question", text: question))
            let request = AIRequest(feature: .askPage, task: .pageAnswer, prompt: AIPrompt("Answer the question in the block labelled question, using only the block labelled page. First copy the sentence or sentences of the page that answer the question, word for word, into quotes. Then answer briefly. If the page does not say, set found to false and leave quotes empty.",
                                                                                          untrusted: blocks), language: page.language)
            let content = try await service.generate(request, schema: PageAnswer.generationSchema)
            guard let raw = try? PageAnswer(content) else { throw AIFailure.malformedOutput }
            try Task.checkCancellation()
            let result = await Task.detached { PageAnswerGrounding.ground(raw, pageText: text) }.value
            guard result.outcome == .answered, let first = result.quotes.first else { return .notOnPage }
            // (An address that isn't on the page is made up, or somebody wants the person to go there.)
            return .found(PageSummaryFormat.namesForeignAddress([result.answer], pageText: text) ? first : result.answer, quotes: result.quotes)
        }
    }

    private static func known(_ words: String, in page: Page) -> [String] {
        PageSummaryFormat.bullets(from: words, limit: mostPoints).filter { !PageSummaryFormat.namesForeignAddress([$0], pageText: page.text) }
    }

    /// `count` of them, the first and the last with them.
    nonisolated static func spread(_ pieces: [String], over count: Int) -> [String] {
        guard pieces.count > count, count > 1 else { return pieces }
        return (0..<count).map { pieces[$0 * (pieces.count - 1) / (count - 1)] }
    }

    private static func service(for page: Page) throws -> AIService {
        let service = AIService()
        if case .unavailable(let reason) = service.availability { throw AIFailure.unavailable(reason) }
        if let language = page.language, !service.supports(language: language) { throw AIFailure.unsupportedLanguage(language) }
        return service
    }

    private static func room(for task: AITask, in service: AIService) -> Int {
        max(300, AITokenBudget(contextSize: service.contextSize, instructionTokens: AITokenBudget.estimateTokens(task.instructions + AIPrompt.dataWarning), answerTokens: task.maxResponseTokens).inputTokens - around)
    }

    private static func answering<Value: Sendable>(_ work: @MainActor () async throws -> Value) async throws -> Value {
        do { return try await work() } catch let failure as AIFailure {
            if failure == .cancelled { throw CancellationError() }
            throw Trouble(words: words(for: failure))
        } catch is CancellationError { throw CancellationError() } catch { throw Trouble(words: "That didn\u{2019}t work") }
    }

    private static func words(for failure: AIFailure) -> String {
        switch failure {
        case .unavailable(.modelNotReady): "Apple Intelligence is still downloading"
        case .unavailable: "This needs Apple Intelligence"
        case .busy: "The model is busy, try again in a moment"
        case .unsupportedLanguage: "Apple\u{2019}s model can\u{2019}t read this language"
        case .blockedBySafety, .refused: "Apple\u{2019}s model won\u{2019}t read this page"
        default: "That didn\u{2019}t work"
        }
    }
}
#endif
