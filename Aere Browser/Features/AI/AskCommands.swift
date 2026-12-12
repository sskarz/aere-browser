//
//  AskCommands.swift
//  Aere Browser
//
//  (M16c) Ask on Page in the find bar (⌘F). While AI and the "Ask about a page" switch are on, the find bar has an Ask
//  toggle (`aere.findAskToggle`); in Ask mode Return sends the question about the focused tab's page and the answer
//  card (`aere.askCard`) appears under the bar. A question-looking text in normal find mode only shows a hint
//  (`aere.findAskHint`); Return there still finds the next match.
//
//  A question (`AskSession`):
//    1. refusal check (AI off, feature off, private window, model unavailable) → the card shows the notice;
//    2. the page's text (`AIPageText`), language check;
//    3. context: the whole text when it fits the input budget, else the best chunks by a lexical score
//       (`PageRetrieval`, BM25 over `AITokenBudget.chunks`), kept in page order;
//    4. one guided request (`PageAnswer`: answer, ≤ 3 quotes, found): the question and earlier turns are untrusted
//       blocks, the task comes last;
//    5. grounding (`PageAnswerGrounding`): `found = false` → "The page doesn't say."; found with a quote that is
//       (after normalising spaces, case, curly quotes) an exact part of the page's text → the answer with quote chips;
//       found but no quote matches → "Couldn't find this on the page." and NO answer text (an answer the page can't
//       back up is never shown as fact).
//  Turns: the last ≤ 3 question / answer pairs go along as context; a 4th question starts a fresh context with only
//  the last pair. Each request is a fresh model session anyway, so one page can't carry over into another.
//  A quote chip scrolls to the passage and highlights it with the page's own find (`WKWebView.find`).
//

import AppKit
import Foundation

/// One Ask on Page conversation about one page (the find bar's tab) and its answer card.
@MainActor
final class AskSession {
    static let maxHistory = 3
    static let maxQuestionLength = 500
    static let promptOverhead = 170

    let view = AskCardView()
    private(set) weak var tab: WebKitTab?
    private var task: Task<Void, Never>?
    private var model = AskCardView.Model()
    private let isIncognito: Bool
    private weak var state: PageAIWindowState?

    /// The turns sent as context, oldest first.
    private(set) var history: [(question: String, answer: String)] = []
    /// What the last request carried (tests): earlier turns, and whether the context was picked chunks.
    private(set) var lastContextTurns = 0
    private(set) var lastUsedRetrieval = false
    private(set) var contextResets = 0
    private(set) var questionsAsked = 0
    private(set) var lastResult: PageAnswerGrounding.Result?
    /// What the model returned before the quote check (tests, and the real-model timings).
    private(set) var lastRaw: PageAnswer?
    /// The page the history belongs to (its address and text hash): another page starts over.
    private var pageKey: String?
    /// The text the last quote check compared against, and what the last chip press found.
    private(set) var lastPage: AIPageText?
    private(set) var lastHighlight: (quote: String, found: Bool)?
    private var highlightGeneration = 0
    /// The tab's address when the question was asked: another one means the page changed under the card.
    private var askedURL: URL?
    private var urlWatch: ObservationLoop?

    init(tab: WebKitTab, isIncognito: Bool, state: PageAIWindowState) {
        self.tab = tab
        self.isIncognito = isIncognito
        self.state = state
        view.onStop = { [weak self] in self?.stop() }
        view.onQuote = { [weak self] index in self?.highlight(index) }
    }

    var phase: AskCardView.Model.Phase { model.phase }

    private func publish() {
        guard view.model != model else { return }
        view.apply(model)
    }

    // MARK: Asking

    func ask(_ rawQuestion: String, about tab: WebKitTab) {
        let question = String(AIPageTextExtraction.cleanLine(rawQuestion, maxLength: Int.max).prefix(Self.maxQuestionLength))
        guard !question.isEmpty else { return }
        if self.tab !== tab {
            self.tab = tab
            resetConversation()
        }
        if model.phase == .working { state?.asksCancelled += 1 }
        task?.cancel()
        watchAddress(of: tab)
        questionsAsked += 1
        model = AskCardView.Model(question: question, phase: .working, progress: "Reading the page…")
        publish()
        task = Task { [weak self] in await self?.run(question: question, tab: tab) }
    }

    /// A navigation of the asked tab (another address) ends the card: its answer is about a page that has gone.
    private func watchAddress(of tab: WebKitTab) {
        urlWatch?.cancel()
        askedURL = tab.state.url
        urlWatch = ObservationLoop { [weak self, weak tab] in
            guard let self, let tab else { return }
            let url = tab.state.url
            if url != self.askedURL { self.cancelForTargetChange() }
        }
    }

    /// AI went away mid-question (the switch was turned off, the model became unavailable): stop with the notice.
    func refuse(_ failure: AIFailure) {
        guard model.phase == .working else { return }
        task?.cancel()
        task = nil
        state?.asksCancelled += 1
        model.phase = .failed(failure)
        publish()
    }

    func stop() {
        guard model.phase == .working else { return }
        task?.cancel()
        task = nil
        state?.asksCancelled += 1
        model.phase = .stopped
        publish()
    }

    /// The find bar closed or the page changed: cancel and forget.
    func end() {
        if model.phase == .working { state?.asksCancelled += 1 }
        task?.cancel()
        task = nil
        urlWatch?.cancel()
        urlWatch = nil
        highlightGeneration += 1
    }

    /// The tab is not the find bar's tab any more: the answer no longer belongs to what is on screen.
    func cancelForTargetChange() {
        end()
        resetConversation()
        model = AskCardView.Model()
        view.apply(model)
        onTargetChanged?()
    }

    var onTargetChanged: (() -> Void)?

    private func resetConversation() {
        history.removeAll()
        pageKey = nil
        lastPage = nil
        lastHighlight = nil
    }

    private func fail(_ failure: AIFailure) {
        if failure == .cancelled { return }
        model.phase = .failed(failure)
        publish()
    }

    private func run(question: String, tab: WebKitTab) async {
        let service = AereAppController.shared.aiService
        if let refusal = service.refusal(for: .askPage, isIncognito: isIncognito) {
            fail(refusal)
            return
        }
        guard let page = await tab.extractAIPageText(), page.text.count >= AIPageTextExtraction.minimumCharacters else {
            guard !Task.isCancelled else { return }
            model.phase = .empty
            publish()
            return
        }
        guard !Task.isCancelled, !tab.isClosed else { return }
        if let refusal = service.refusal(for: .askPage, isIncognito: isIncognito, language: page.language) {
            fail(refusal)
            return
        }
        let key = "\(tab.state.url?.absoluteString ?? "")|\(page.hash)"
        if pageKey != key { resetConversation() }
        pageKey = key
        lastPage = page
        // Up to three turns of context; the fourth starts again from the last pair.
        if history.count >= Self.maxHistory, let last = history.last {
            history = [last]
            contextResets += 1
        }

        do {
            model.progress = "Thinking…"
            publish()
            let earlier = history.map { "Question: \($0.question)\nAnswer: \($0.answer)" }.joined(separator: "\n\n")
            let schema = AIService.estimatedSchemaTokens(for: PageAnswer.generationSchema)
            let budget = await service.budget(for: .pageAnswer, schemaTokens: schema)
            let overhead = Self.promptOverhead + AITokenBudget.estimateTokens(question) + AITokenBudget.estimateTokens(earlier)
            let room = max(300, budget.inputTokens - overhead)
            var context = page.text
            var retrieved = false
            if AITokenBudget.estimateTokens(page.text) > room {
                let pageText = page.text
                let selected = await Task.detached { () -> String in
                    let chunks = AITokenBudget.chunks(of: pageText, budget: max(100, min(500, room / 3)))
                    let picks = PageRetrieval.select(chunks: chunks, question: question, budget: room)
                    return picks.map { chunks[$0] }.joined(separator: "\n…\n")
                }.value
                context = selected
                retrieved = true
            }
            lastUsedRetrieval = retrieved
            lastContextTurns = history.count
            var blocks: [AIUntrustedBlock] = [.init(label: "page", text: context)]
            if !earlier.isEmpty { blocks.append(.init(label: "earlier", text: earlier)) }
            blocks.append(.init(label: "question", text: question))
            let request = AIRequest(
                feature: .askPage, task: .pageAnswer,
                prompt: AIPrompt(#"Answer the question in the block labelled question, using only the block labelled page. First copy the sentence or sentences of the page that answer the question, word for word, into quotes. Then answer briefly. If the page does not say, set found to false and leave quotes empty."#,
                                 untrusted: blocks),
                priority: .userVisible, isIncognito: isIncognito, language: page.language,
                deadline: Date().addingTimeInterval(90))
            let raw: PageAnswer = try await service.generate(request, as: PageAnswer.self)
            guard !Task.isCancelled else { return }
            lastRaw = raw
            let fullText = page.text
            let result = await Task.detached { PageAnswerGrounding.ground(raw, pageText: fullText) }.value
            guard !Task.isCancelled else { return }
            lastResult = result
            switch result.outcome {
            case .answered:
                model.phase = .answered
                model.answer = result.answer
                model.quotes = result.quotes
                model.note = retrieved ? "Read the parts of the page that match your question." : nil
                history.append((question, String(result.answer.prefix(300))))
            case .notOnPage:
                model.phase = .notOnPage
                model.note = retrieved ? "Read the parts of the page that match your question." : nil
                history.append((question, "The page doesn't say."))
            case .ungrounded:
                model.phase = .ungrounded
            }
            publish()
        } catch let failure as AIFailure {
            guard !Task.isCancelled else { return }
            fail(failure)
        } catch {
            guard !Task.isCancelled else { return }
            fail(.failed("error"))
        }
    }

    // MARK: Quotes

    /// Scrolls to the passage of quote `index` and highlights it, with the page's own find. A page that no longer
    /// shows it marks the chip.
    func highlight(_ index: Int) {
        guard let tab, !tab.isClosed, index < model.quotes.count else { return }
        let quote = model.quotes[index]
        highlightGeneration += 1
        let generation = highlightGeneration
        tab.clearFindSelection()
        // The quote may run across blocks (the page's text joins them with a line break, which the page's find
        // can't match): try it whole, then its first line, then the first 60 characters of that.
        let flat = quote.replacingOccurrences(of: "\n", with: " ")
        var attempts = [flat]
        if let firstLine = quote.split(separator: "\n").first.map({ String($0).trimmingCharacters(in: .whitespaces) }),
           firstLine.count >= 10, firstLine != flat { attempts.append(firstLine) }
        for base in attempts.map({ $0 }) where base.count > 60 {
            let head = String(base.prefix(60)).trimmingCharacters(in: .whitespaces)
            if !attempts.contains(head) { attempts.append(head) }
        }
        tryFind(attempts, index: index, quote: quote, generation: generation)
    }

    private func tryFind(_ attempts: [String], index: Int, quote: String, generation: Int) {
        guard let tab, let next = attempts.first else { return record(index, quote: quote, found: false) }
        tab.find(next, backwards: false, caseSensitive: false) { [weak self] found in
            guard let self, generation == self.highlightGeneration else { return }
            if found { self.record(index, quote: quote, found: true) }
            else { self.tryFind(Array(attempts.dropFirst()), index: index, quote: quote, generation: generation) }
        }
    }

    private func record(_ index: Int, quote: String, found: Bool) {
        lastHighlight = (quote, found)
        model.highlighted = found ? index : nil
        if found { model.missing.remove(index) } else { model.missing.insert(index) }
        publish()
    }
}

// MARK: - Window

extension BrowserWindowController {
    /// Return in the find bar's Ask mode.
    func askPage(_ question: String) {
        guard let tab = findSession.tab, tab.isLoaded, !tab.isClosed else {
            AereSound.beep()
            return
        }
        let session = pageAI.ask ?? makeAskSession(for: tab)
        rootView.showAskCard(session.view)
        session.ask(question, about: tab)
    }

    private func makeAskSession(for tab: WebKitTab) -> AskSession {
        let session = AskSession(tab: tab, isIncognito: isIncognito, state: pageAI)
        session.view.onClose = { [weak self] in
            self?.endAskSession()
            _ = self.map { $0.window?.makeFirstResponder($0.findSession.bar.inputBox.field) }
        }
        session.onTargetChanged = { [weak self] in self?.rootView.hideAskCard() }
        pageAI.ask = session
        return session
    }

    /// Ask mode was switched on or off in the find bar.
    func findAskModeChanged(_ on: Bool) {
        if on {
            findSession.tab?.clearFindSelection()
            findSession.bar.setMatches(current: 0, total: 0, hasText: false)
        } else {
            endAskSession()
            findSession.setText(findSession.bar.inputBox.field.stringValue)
        }
    }

    /// The Ask card goes, and its request with it.
    func endAskSession() {
        pageAI.ask?.end()
        pageAI.ask = nil
        rootView.hideAskCard()
    }
}
