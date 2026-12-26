//
//  PageTranslation.swift
//  Aere Browser (iPhone)
//
//  A page in the person's own language, in place, with the Mac's script and Apple's Translation on the phone (docs/features/translation.md).
//  No text leaves the phone.
//

import AereBrowserKit
import Foundation
import Observation
import SwiftUI
@preconcurrency import Translation
import WebKit

@Observable
final class PageTranslation {
    enum State { case original, translating, translated }

    /// What the page is written in. Nil: nobody knows.
    private(set) var language: String?
    private(set) var state = State.original
    /// iOS asks the person whether it may load these languages, and a view has to ask iOS (`Download`).
    private(set) var download: TranslationSession.Configuration?

    @ObservationIgnored weak var page: TabPage?
    @ObservationIgnored private var waiting: CheckedContinuation<Bool, Never>?
    @ObservationIgnored private var queue: [(id: Int, text: String)] = []
    /// The language of this translation: another one may be chosen meanwhile.
    @ObservationIgnored private var into = ""
    /// Of this translation. The page's script checks it too: a late answer never gets into another page.
    @ObservationIgnored private var turn = 0
    /// The translation whose batches are on their way.
    @ObservationIgnored private var working = 0

    /// What pages are translated into.
    private var target: String { page?.model?.languages.target ?? TranslationLanguage.systemPreferred }
    private static let sessions = AppleTranslationSessions()
    private static var turns = 0
    static let name = "aereTranslate"
    /// The Mac's, with a way to speak to this app.
    static let script = "(() => { const post = (news) => { try { window.webkit.messageHandlers.\(name).postMessage(news); } catch {} };\n\(TranslationPageScript.source)\n})();"

    /// The language it can be had in. Nil: it is that one, or nobody knows what it is.
    var offer: String? { language == nil || language == target ? nil : TranslationLanguage.name(target) }
    /// The language that can be translated always, or is. Nothing of a private tab is written down.
    var often: String? { isPrivate || language == target ? nil : language }
    private var isPrivate: Bool {
        guard let page, let sidebar = page.model?.sidebar, let item = sidebar[page.id] else { return true }
        return sidebar.isPrivate(item)
    }

    func setOften(_ language: String, _ on: Bool) {
        page?.model?.languages.setAlways(language, on)
        if on { start() } else { stop() }
    }


    /// Another page is there.
    func reset() {
        end()
        language = nil
    }

    private func end() {
        turn = 0
        queue = []
        state = .original
        downloaded(false)
    }

    // MARK: Which language

    func look() {
        guard language == nil, let page else { return }
        let commit = page.commits
        Task { [weak self] in
            guard let found = await page.run("return window.__aereTranslate?.sample(4000)") as? [String: Any] else { return }
            let text = found["text"] as? String ?? "", declared = TranslationLanguage.normalized(found["lang"] as? String)
            guard let target = self?.target else { return }
            if let declared, declared != target { return self?.found(declared, commit) ?? () }
            // (Many sites say "en" whatever they are written in: only a long and clear text says otherwise.)
            let letters = declared == nil ? TranslationLanguage.minimumLettersToRecognise : TranslationLanguage.minimumLettersToOverrideLang
            let sure = declared == nil ? TranslationLanguage.minimumConfidence : TranslationLanguage.minimumConfidenceToOverrideLang
            let guess = await Task.detached(priority: .utility) { TranslationLanguage.recognise(text, minimumLetters: letters, minimumConfidence: sure) }.value
            self?.found(guess ?? declared, commit)
        }
    }

    private func found(_ new: String?, _ commit: Int) {
        // (In the phone's own language there is nothing to offer. It may not be all there yet: the next menu asks again.)
        guard page?.commits == commit, let new, new != target else { return }
        language = new
        if !isPrivate, page?.model?.languages.always.contains(new) == true { start(byItself: true) }
    }

    // MARK: Translating

    /// `byItself`: then nothing is asked or said when it can't.
    func start(byItself: Bool = false) {
        guard state == .original, let source = language, source != target, let page else { return }
        Self.turns += 1
        let turn = Self.turns, target = target
        into = target
        self.turn = turn
        state = .translating
        Task { [weak self] in
            var status = await Self.status(from: source, to: target)
            if status == .downloadable, !byItself, self?.turn == turn {
                guard await self?.ask(source, target) == true else {
                    if self?.turn == turn { self?.end() }
                    return
                }
                await Self.sessions.reset()
                status = await Self.status(from: source, to: target)
            }
            guard let self, self.turn == turn else { return }
            guard status == .installed else {
                end()
                if byItself { return }
                page.say(status == .unsupported ? "This phone can\u{2019}t translate \(TranslationLanguage.name(source))" : "\(TranslationLanguage.name(source)) isn\u{2019}t here yet. Try again in a moment.")
                return
            }
            let begun = await page.run("return window.__aereTranslate?.begin(turn, 30000, 600000)", ["turn": turn]) as? [String: Any]
            guard self.turn == turn else { return }
            queue = Self.items(begun?["items"], most: 30_000)
            guard !queue.isEmpty else {
                stop()
                if byItself { return }
                return page.say("There is no text to translate here")
            }
            let isCut = begun?["truncated"] as? Bool == true
            await work(source, turn)
            guard self.turn == turn else { return }
            state = .translated
            if isCut { page.say("This page is too long to translate all of it") }
            page.refreshReader()
        }
    }

    func stop() {
        guard state != .original else { return }
        end()
        Task { [page] in
            _ = await page?.run("return window.__aereTranslate?.restore()")
            page?.refreshReader()
        }
    }

    /// Text that the page added meanwhile.
    fileprivate func heard(_ news: [String: Any]) {
        guard state != .original, news["kind"] as? String == "translateMore", (news["session"] as? NSNumber)?.intValue == turn, let source = language else { return }
        queue += Self.items(news["items"], most: 400)
        let turn = turn
        Task { [weak self] in await self?.work(source, turn) }
    }

    /// One batch after the other, each written into the page as it comes.
    private func work(_ source: String, _ turn: Int) async {
        guard working != turn else { return }
        working = turn
        defer { if working == turn { working = 0 } }
        while self.turn == turn, !queue.isEmpty, let page {
            var count = 0, letters = 0
            for item in queue {
                if count > 0, count >= 120 || letters + item.text.count > 4000 { break }
                count += 1
                letters += item.text.count
            }
            let batch = Array(queue.prefix(count))
            queue.removeFirst(count)
            guard let new = try? await Self.translate(batch.map(\.text), from: source, to: into), new.count == batch.count else {
                guard self.turn == turn else { return }
                stop()
                return page.say("The translation stopped")
            }
            guard self.turn == turn else { return }
            // (An empty answer isn't a translation: that text stays.)
            let pairs: [[Any]] = zip(batch, new).filter { !$0.1.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }.map { [$0.0.id, $0.1] }
            _ = await page.run("return window.__aereTranslate?.apply(turn, pairs)", ["turn": turn, "pairs": pairs])
        }
    }

    /// `[[id, text]]` from the page, which can say anything.
    private static func items(_ raw: Any?, most: Int) -> [(id: Int, text: String)] {
        (raw as? [Any] ?? []).prefix(most).compactMap { entry in
            guard let pair = entry as? [Any], pair.count == 2, let id = (pair[0] as? NSNumber)?.intValue, id > 0, let text = pair[1] as? String, !text.isEmpty, text.count <= 20_000 else { return nil }
            return (id, text)
        }
    }

    private static func status(from source: String, to target: String) async -> TranslationAvailability {
        #if DEBUG
        if isMadeUp { return .installed }
        #endif
        return await AppleTranslationSessions.status(from: source, to: target)
    }

    private static func translate(_ texts: [String], from source: String, to target: String) async throws -> [String] {
        #if DEBUG
        if isMadeUp {
            try await Task.sleep(for: .seconds(1))
            return texts.map { "[\(target)] \($0)" }
        }
        #endif
        return try await sessions.translate(texts, from: source, to: target)
    }

    #if DEBUG
    /// Apple's translation isn't in the simulator: `-translation made-up`.
    private static let isMadeUp = UserDefaults.standard.string(forKey: "translation") == "made-up"
    #endif

    // MARK: Languages that aren't on the phone yet

    private func ask(_ source: String, _ target: String) async -> Bool {
        downloaded(false)
        return await withCheckedContinuation {
            waiting = $0
            download = .init(source: Locale.Language(identifier: source), target: Locale.Language(identifier: target))
        }
    }

    fileprivate func downloaded(_ isThere: Bool) {
        if download != nil { download = nil }
        let asked = waiting
        waiting = nil
        asked?.resume(returning: isThere)
    }

    /// Only a view gets a session that may load languages. iOS shows its own sheet.
    struct Download: ViewModifier {
        let translation: PageTranslation
        func body(content: Content) -> some View {
            content.translationTask(translation.download) { session in
                do {
                    try await session.prepareTranslation()
                    translation.downloaded(true)
                } catch {
                    translation.downloaded(false)
                }
            }
        }
    }

    final class Messages: NSObject, WKScriptMessageHandler {
        private weak var translation: PageTranslation?
        init(_ translation: PageTranslation) { self.translation = translation }
        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            if let news = message.body as? [String: Any] { translation?.heard(news) }
        }
    }
}
