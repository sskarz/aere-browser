//
//  PageAsk.swift
//  Aere Browser (iPhone)
//
//  "Ask About Page": the bar grows into a card with the page in three points and a field for a question. An answer comes with the page's own words;
//  pressed, they are underlined on the page. Apple's model on the phone reads it (`PhoneAsker`), and nothing is kept.
//

import AereBrowserKit
import Observation
import SwiftUI
import UIKit
import WebKit

@MainActor
@Observable
final class PageAsk {
    enum Shown: Equatable {
        case points([String])
        case answer(String, quote: String)
        /// "The page doesn't say.", or why nothing came.
        case nothing(String)
    }

    private(set) var shown: Shown?
    /// What was asked last. Nil: the points are there, or on their way.
    private(set) var question: String?
    private(set) var isThinking = false
    /// Counts up with each question.
    private(set) var step = 0
    @ObservationIgnored private weak var tab: TabPage?
    @ObservationIgnored private var page: PhoneAsker.Page?
    @ObservationIgnored private var turns: [PhoneAsker.Turn] = []
    @ObservationIgnored private var work: Task<Void, Never>?
    private let isDemo: Bool

    init(_ tab: TabPage, isDemo: Bool) {
        (self.tab, self.isDemo) = (tab, isDemo)
        think { [weak self] page in
            let points = try await self?.points(of: page) ?? []
            self?.show(.points(points), words: points.joined(separator: " "))
        }
    }

    func ask(_ words: String) {
        let words = String(words.trimmingCharacters(in: .whitespacesAndNewlines).prefix(PhoneAsker.longestQuestion))
        guard !words.isEmpty else { return }
        (question, shown) = (words, nil)
        step += 1
        think { [weak self] page in
            guard let answer = try await self?.answer(to: words, on: page), !Task.isCancelled, let self else { return }
            switch answer {
            case .found(let text, let quotes):
                turns.append(.init(question: words, answer: text))
                show(.answer(text, quote: quotes.first ?? ""), words: text)
            case .notOnPage:
                turns.append(.init(question: words, answer: "The page doesn\u{2019}t say."))
                show(.nothing("The page doesn\u{2019}t say."))
            }
        }
    }

    func end() {
        work?.cancel()
        work = nil
    }

    /// Only the last thing that was asked for is worked on.
    private func think(_ how: @escaping @MainActor (PhoneAsker.Page) async throws -> Void) {
        work?.cancel()
        isThinking = true
        work = Task { [weak self] in
            do {
                guard let page = await self?.read() else {
                    if !Task.isCancelled { self?.show(.nothing("There is nothing to read here")) }
                    return
                }
                try Task.checkCancellation()
                try await how(page)
            } catch {
                guard !Task.isCancelled else { return }
                self?.show(.nothing((error as? PhoneAsker.Trouble)?.words ?? "That didn\u{2019}t work"))
            }
        }
    }

    private func show(_ new: Shown, words: String? = nil) {
        guard !Task.isCancelled else { return }
        (shown, isThinking) = (new, false)
        let said = if case .nothing(let why) = new { why } else { words ?? "" }
        UIAccessibility.post(notification: .announcement, argument: said)
    }

    /// What the page says when it is asked, not what a site writes into it later.
    private func read() async -> PhoneAsker.Page? {
        if let page { return page }
        guard let tab else { return nil }
        var article = tab.reader, words: String?
        if article == nil { article = await tab.article() }
        if article == nil { words = await tab.run(AIPageTextExtraction.fallbackScript) as? String }
        let (content, rest, title) = (article, words, tab.web.title ?? "")
        let found = await Task.detached(priority: .userInitiated) { () -> PhoneAsker.Page? in
            AIPageTextExtraction.make(reader: content, fallback: rest, pageTitle: title).flatMap { PhoneAsker.Page(text: $0.text, language: $0.language) }
        }.value
        if page == nil { page = found }
        return page
    }

    private func points(of page: PhoneAsker.Page) async throws -> [String] {
        #if DEBUG
        if isDemo, !UserDefaults.standard.bool(forKey: "model") { return try await DemoAnswers.points(of: page) }
        #endif
        return try await PhoneAsker.points(of: page) { [weak self] soFar in
            // (The last one is still being written.)
            guard !Task.isCancelled, let self, question == nil, soFar.count > 1 else { return }
            shown = .points(Array(soFar.dropLast()))
        }
    }

    private func answer(to question: String, on page: PhoneAsker.Page) async throws -> PhoneAsker.Answer {
        #if DEBUG
        if isDemo, !UserDefaults.standard.bool(forKey: "model") { return try await DemoAnswers.answer(to: question, on: page) }
        #endif
        return try await PhoneAsker.answer(question, about: page, earlier: turns)
    }
}

#if DEBUG
/// The page's own sentences stand in for the model (`-model YES` asks the real one).
@MainActor
private enum DemoAnswers {
    static func points(of page: PhoneAsker.Page) async throws -> [String] {
        try await Task.sleep(for: .seconds(1.5))
        return Array(page.sentences.prefix(PhoneAsker.mostPoints))
    }

    static func answer(to question: String, on page: PhoneAsker.Page) async throws -> PhoneAsker.Answer {
        try await Task.sleep(for: .seconds(1.5))
        if question == "busy" { throw PhoneAsker.Trouble(words: "The model is busy, try again in a moment") }
        let words = question.lowercased().split { !$0.isLetter && !$0.isNumber }.filter { $0.count > 3 }
        guard let found = page.sentences.first(where: { sentence in words.contains { sentence.lowercased().contains($0) } }) else { return .notOnPage }
        return .found("It says so in the text.", quotes: [found])
    }
}
#endif

// MARK: - The page

extension TabPage {
    var canBeAsked: Bool {
        guard url != nil, problem == nil, !isFile, !isPrivate else { return false }
        #if DEBUG
        if model?.isDemo == true { return true }
        #endif
        return PhoneAsker.isOffered
    }

    func startAsking() {
        guard canBeAsked, asking == nil else { return }
        web.endEditing(true)
        stopReading()
        stopHiding()
        stopMarking()
        clearQuote()
        asking = PageAsk(self, isDemo: model?.isDemo == true)
    }

    func stopAsking() {
        guard let asking else { return }
        asking.end()
        self.asking = nil
    }

    private func clearQuote() { Task { _ = await run(PhoneQuoteScript.source, ["quote": "", "calm": true, "red": ""]) } }

    /// The card goes, and the words are on the screen.
    func showQuote(_ quote: String) {
        let isCalm = UIAccessibility.isReduceMotionEnabled, commit = commits
        stopAsking()
        closeReader()
        stopReading()
        Task { [weak self] in
            // (Two paragraphs may have something between them that isn't text to read: then the start of it.)
            let first = quote.split(whereSeparator: \.isNewline).first.map(String.init) ?? quote
            for words in [quote, first, String(first.prefix(60))] {
                guard let self, commit == commits else { return }
                if await run(PhoneQuoteScript.source, ["quote": words, "calm": isCalm, "red": penRed]) as? Bool == true { return }
            }
            self?.say("The page has changed since")
        }
    }
}

// MARK: - The bar

struct AskFace: View {
    let asking: PageAsk
    /// As high as it may be.
    let most: CGFloat
    @Environment(BrowserModel.self) private var model
    @Environment(BrowserStage.self) private var stage
    @Environment(\.accessibilityReduceMotion) private var isCalm
    @State private var text = ""
    @State private var height: CGFloat = 80
    @State private var fieldHeight: CGFloat = 58
    @FocusState private var isWriting: Bool

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                words.padding(.horizontal, 18).padding(.top, 16).padding(.bottom, 12).frame(maxWidth: .infinity, alignment: .leading)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
            }
            .scrollBounceBehavior(.basedOnSize)
            .scrollIndicators(.hidden)
            .scrollDismissesKeyboard(.never)
            // (Each answer starts at its first line.)
            .id(asking.step)
            .transition(.opacity)
            .frame(height: max(0, min(height, most - fieldHeight)))
            field.onGeometryChange(for: CGFloat.self) { $0.size.height } action: { fieldHeight = $0 }
        }
        .motion(value: asking.step)
        .onChange(of: height + fieldHeight, initial: true) { stage.askHeight = height + fieldHeight }
    }

    private var words: some View {
        VStack(alignment: .leading, spacing: 9) {
            if let question = asking.question { Text(question).font(.subheadline.weight(.semibold)).soft().accessibilityAddTraits(.isHeader) }
            switch asking.shown {
            case .points(let points): ForEach(Array(points.enumerated()), id: \.offset) { PointRow(text: $1).transition(comes(after: $0)) }
            case .answer(let answer, let quote):
                Text(answer).font(.body.weight(.semibold)).transition(.opacity)
                if !quote.isEmpty {
                    Button { model.page?.showQuote(quote) } label: {
                        Text("\u{201C}\(quote)\u{201D}").font(.system(.callout, design: .serif, weight: .semibold).italic()).fontDesign(.serif).underline(true, color: .signal).lineSpacing(4).lineLimit(5).multilineTextAlignment(.leading)
                            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).contentShape(.rect)
                    }
                    .buttonStyle(.press)
                    .accessibilityHint("Shows it on the page")
                    .transition(.opacity)
                }
            case .nothing(let why): Text(why).font(.body.weight(.semibold)).transition(.opacity)
            case nil: EmptyView()
            }
            if asking.isThinking { InkTrail().frame(width: 48, height: 16).accessibilityElement(children: .ignore).accessibilityLabel("Reading the page").transition(.opacity) }
        }
        .foregroundStyle(Color.ink)
        .motion(value: asking.shown)
        .motion(value: asking.isThinking)
    }

    private func comes(after index: Int) -> AnyTransition {
        isCalm ? .opacity : .asymmetric(insertion: .opacity.combined(with: .offset(y: 10)).animation(Feel.panel.animation.delay(Double(index) * 0.12)), removal: .opacity)
    }

    private var field: some View {
        HStack(spacing: 6) {
            TextField("Ask about this page", text: $text, prompt: Text("Ask about this page").foregroundStyle(Color.inkSoft))
                .font(.body.weight(.semibold))
                .submitLabel(.send)
                .focused($isWriting)
                .onSubmit {
                    asking.ask(text)
                    text = ""
                    // (iOS ends the writing with Return. The next question may follow.)
                    if HardwareKeyboard.shared.isThere { isWriting = true }
                }
                .frame(minHeight: 56)
                // (Without a keyboard of its own the page stays in sight until the field is touched.)
                .onAppear { if HardwareKeyboard.shared.isThere { isWriting = true } }
            Button {
                isWriting = false
                // (The address has its "…" there.)
                model.turn()
                model.page?.stopAsking()
            } label: { PenMark(.close).frame(width: 48, height: 52) }.buttonStyle(.press).accessibilityLabel("Close")
        }
        .padding(.leading, 18)
        .padding(.trailing, 4)
        .overlay(alignment: .top) { Line().stroke(Color.line, style: .init(lineWidth: 2, lineCap: .round, dash: [0.1, 5])).frame(height: 2).padding(.horizontal, 14).accessibilityHidden(true) }
    }
}

private struct PointRow: View {
    let text: String
    @ScaledMetric(relativeTo: .body) private var line = 22.0
    var body: some View {
        HStack(alignment: .top, spacing: 9) {
            Capsule().fill(Color.signal).frame(width: 9, height: 3).rotationEffect(.degrees(-8)).frame(height: line).accessibilityHidden(true)
            Text(text).font(.body.weight(.semibold))
        }
        .accessibilityElement(children: .combine)
    }
}
