//
//  PageTranslationManager.swift
//  Aere Browser
//
//  (M12d) Detects each page's language and translates pages in place, on this Mac.
//
//  • Detection: when a page finishes loading, `__aereTranslate.sample` (in the "aere" world) returns `<html lang>`
//    and up to 4 KB of rendered text. A valid `lang` wins; otherwise NLLanguageRecognizer guesses from the text,
//    off the main actor. The result is `TabWebState.pageLanguage`.
//  • Offer: `offersTranslation` is true when that language is neither the user's preferred language nor the
//    chosen target (or while the page is translated). The address pill then shows the translate button.
//  • Translation: `begin` collects the page's text with ids; native code checks the pair with the translator,
//    sends batches (at most `batchItems` strings / `batchChars` characters) and writes each batch back by id
//    (`apply`), so the page fills in as it goes. Text the page adds while translated arrives as `translateMore`
//    and goes through the same queue. "Show Original" (`restore`) puts every original back.
//  • Ends: a new document (navigation, reload, hibernation, crash) drops the job; the new page starts in its
//    original language (and is translated again only if its language is set to "Always translate").
//  • Failure mid-page: the originals are restored and the status line says what happened.
//  Everything is per tab (`jobs`), keyed by a session number the page script checks too, so a late reply from
//  an earlier translation can never write into the page.
//

import AppKit
import Foundation

@MainActor
final class PageTranslationManager {
    /// What a translate request came to.
    enum Outcome: Equatable {
        case translated
        case alreadyTranslated
        case sameLanguage(String)
        case unknownLanguage
        case nothingToTranslate
        case needsDownload(source: String, target: String)
        case downloadFailed(String)
        case unsupported(source: String, target: String)
        case failed(String)
        case noPage
        /// The page changed (navigation, Show Original) before it finished.
        case cancelled
    }

    let translator: PageTranslator
    /// The user's first preferred language, or `--translation-target=` (tests).
    let preferredLanguage: String
    let isTesting: Bool
    /// What happened, for tests: "detected fr (lang)", "translate fr>en 12", "restored 12", "failed …". Never
    /// holds page text. At most 300 entries.
    private(set) var events: [String] = []
    /// "Open Language Settings" presses (recorded, not opened, under tests).
    private(set) var languageSettingsRequests = 0
    /// (Incognito) The target chosen in an incognito window: kept in memory only, never saved.
    private(set) var incognitoTarget: String?

    static let sampleChars = 4_000
    static let maxItems = 30_000
    static let maxChars = 600_000
    static let batchItems = 120
    static let batchChars = 4_000
    /// Strings accepted from one `translateMore` message.
    static let maxDynamicItems = 400

    private final class Job {
        let session: Int
        let source: String
        let target: String
        var queue: [(id: Int, text: String)] = []
        /// Strings of the first pass not translated yet (the queue holds them first).
        var initialLeft = 0
        var isDraining = false
        /// The first pass is queued; text the page adds may start a drain from now on.
        var started = false
        /// Strings found by the first pass.
        var total = 0
        var done = 0
        var dynamicDone = 0
        /// The first pass hit `maxItems` / `maxChars`: the rest of the page stays in the original.
        var truncated = false

        init(session: Int, source: String, target: String) {
            self.session = session
            self.source = source
            self.target = target
        }
    }

    private var jobs: [ObjectIdentifier: Job] = [:]
    private var lastSession = 0

    init(translator: PageTranslator, preferredLanguage: String, isTesting: Bool) {
        self.translator = translator
        self.preferredLanguage = preferredLanguage
        self.isTesting = isTesting
    }

    /// The fake translator under tests (nil in the app).
    var fake: FakePageTranslator? { translator as? FakePageTranslator }

    // MARK: Languages

    /// The language pages are translated into: the one chosen in the card (saved in Settings; incognito keeps its
    /// own choice in memory), else the preferred language.
    func target(for tab: WebKitTab) -> String {
        if tab.profile.isIncognito, let incognitoTarget { return incognitoTarget }
        return AereSettings.shared.translationTarget ?? preferredLanguage
    }

    /// The card's picker: the chosen language becomes the target. Saved for normal windows, remembered in memory
    /// for incognito ones (they record nothing).
    func setTarget(_ language: String, for tab: WebKitTab) {
        guard let language = TranslationLanguage.normalized(language) else { return }
        if tab.profile.isIncognito {
            incognitoTarget = language
        } else {
            AereSettings.shared.setTranslationTarget(language)
        }
    }

    /// Whether the address pill offers translation for this tab: its language is known and is neither the
    /// preferred language nor the target; or the page is translated (so it can be shown in the original).
    func offersTranslation(_ tab: BrowserTabHandle) -> Bool {
        let state = tab.state
        if state.translation.isActive { return true }
        guard let language = state.pageLanguage, let tab = tab as? WebKitTab else { return false }
        return language != preferredLanguage && language != target(for: tab)
    }

    /// Pages that can be translated: http(s) and file pages (not about:, data:, blob:).
    static func isTranslatable(_ url: URL?) -> Bool {
        ["http", "https", "file"].contains(url?.scheme?.lowercased() ?? "")
    }

    /// The pair for the card: page language, target and whether this Mac can translate it.
    func availability(for tab: WebKitTab) async -> (source: String, target: String, status: TranslationAvailability)? {
        guard let source = tab.state.pageLanguage else { return nil }
        let target = target(for: tab)
        guard source != target else { return (source, target, .unsupported) }
        return (source, target, await translator.status(from: source, to: target))
    }

    // MARK: Detection

    /// After every main-frame load: the page's language, once per document.
    func tabDidFinishLoading(_ tab: WebKitTab) {
        guard tab.state.pageLanguage == nil, Self.isTranslatable(tab.state.url) else { return }
        let serial = tab.documentSerial
        Task { [weak self, weak tab] in
            guard let self, let tab else { return }
            guard case .language(let language, let how) = await self.detect(tab), tab.documentSerial == serial,
                  !tab.isClosed else { return }
            self.setLanguage(language, how: how, for: tab)
        }
    }

    private enum Detection {
        case language(String, how: String)
        case noText
        case unknown
    }

    private func detect(_ tab: WebKitTab) async -> Detection {
        let value = await tab.evaluateInAereWorld(
            "return window.__aereTranslate ? window.__aereTranslate.sample(maxChars) : null;",
            arguments: ["maxChars": Self.sampleChars])
        guard let sample = value as? [String: Any] else { return .unknown }
        let text = String((sample["text"] as? String ?? "").prefix(Self.sampleChars))
        if let declared = TranslationLanguage.normalized(sample["lang"] as? String) {
            // (M12d QA, #147) A page declared in the user's own language (or the target) could never be offered or
            // translated, and many sites ship one template's `lang="en"` for pages in every language. Only then is
            // the text checked too, and only a long, clearly different text overrides the declaration.
            guard declared == preferredLanguage || declared == target(for: tab) else { return .language(declared, how: "lang") }
            let recognised = await Task.detached(priority: .utility) {
                TranslationLanguage.recognise(text, minimumLetters: TranslationLanguage.minimumLettersToOverrideLang,
                                              minimumConfidence: TranslationLanguage.minimumConfidenceToOverrideLang)
            }.value
            if let recognised, recognised != declared { return .language(recognised, how: "recognizer over lang \(declared)") }
            return .language(declared, how: "lang")
        }
        guard text.unicodeScalars.contains(where: { $0.properties.isAlphabetic }) else { return .noText }
        let recognised = await Task.detached(priority: .utility) { TranslationLanguage.recognise(text) }.value
        return recognised.map { .language($0, how: "recognizer") } ?? .unknown
    }

    private func setLanguage(_ language: String, how: String, for tab: WebKitTab) {
        if tab.state.pageLanguage != language { tab.state.pageLanguage = language }
        note("detected \(language) (\(how))")
        // "Always translate <language>".
        let target = target(for: tab)
        if AereSettings.shared.alwaysTranslateLanguages.contains(language), language != target,
           tab.state.translation.phase == .original {
            Task { [weak self, weak tab] in
                guard let self, let tab else { return }
                let outcome = await self.translate(tab, automatic: true)
                self.note("auto-translate \(language): \(outcome)")
            }
        }
    }

    // MARK: Translating

    /// Translates the tab's page into `target` (default: `target(for:)`). A translated page asked for another
    /// target is shown in the original first, then translated again.
    @discardableResult
    func translate(_ tab: WebKitTab, to requestedTarget: String? = nil, automatic: Bool = false) async -> Outcome {
        guard tab.isLoaded, !tab.isClosed, Self.isTranslatable(tab.state.url) else { return .noPage }
        if tab.state.translation.isActive {
            if requestedTarget == nil || requestedTarget == tab.state.translation.target { return .alreadyTranslated }
            await showOriginal(tab, quietly: true)
        }
        let serial = tab.documentSerial
        var detected = tab.state.pageLanguage
        if detected == nil {
            switch await detect(tab) {
            case .language(let language, let how):
                guard tab.documentSerial == serial else { return .cancelled }
                setLanguage(language, how: how, for: tab)
                detected = language
            case .noText:
                guard tab.documentSerial == serial else { return .cancelled }
                tab.state.translation = PageTranslationState(phase: .original, message: "There's no text to translate on this page.")
                return .nothingToTranslate
            case .unknown:
                guard tab.documentSerial == serial else { return .cancelled }
                tab.state.translation = PageTranslationState(phase: .failed, message: "Aere couldn't tell what language this page is in.")
                return .unknownLanguage
            }
        }
        guard let source = detected else { return .unknownLanguage }
        let target = TranslationLanguage.normalized(requestedTarget) ?? self.target(for: tab)
        if source == target {
            tab.state.translation = PageTranslationState(phase: .original, source: source, target: target,
                                                         message: "This page is already in \(TranslationLanguage.name(target)).")
            return .sameLanguage(target)
        }
        let availability = await translator.status(from: source, to: target)
        guard tab.documentSerial == serial, !tab.isClosed, !tab.state.translation.isActive else { return .cancelled }
        switch availability {
        case .unsupported:
            tab.state.translation = PageTranslationState(phase: .failed, source: source, target: target,
                                                         message: Self.unsupportedMessage(source, target))
            note("unsupported \(source)>\(target)")
            return .unsupported(source: source, target: target)
        case .downloadable:
            tab.state.translation = PageTranslationState(phase: .original, source: source, target: target,
                                                         message: Self.downloadMessage(source, target))
            note("needs download \(source)>\(target)")
            return .needsDownload(source: source, target: target)
        case .installed:
            break
        }

        lastSession += 1
        let job = Job(session: lastSession, source: source, target: target)
        jobs[ObjectIdentifier(tab)] = job
        tab.state.translation = PageTranslationState(phase: .translating, source: source, target: target,
                                                     message: "Translating from \(TranslationLanguage.name(source))…")
        let started = Date()
        let begun = await tab.evaluateInAereWorld(
            "return window.__aereTranslate ? window.__aereTranslate.begin(session, maxItems, maxChars) : null;",
            arguments: ["session": job.session, "maxItems": Self.maxItems, "maxChars": Self.maxChars])
        guard isCurrent(job, tab) else { return .cancelled }
        guard let result = begun as? [String: Any] else {
            return fail(job, tab, reason: "The page couldn't be read.")
        }
        let items = Self.items(from: result["items"], limit: Self.maxItems)
        if items.isEmpty {
            jobs[ObjectIdentifier(tab)] = nil
            _ = await restore(tab)
            tab.state.translation = PageTranslationState(phase: .original, source: source, target: target,
                                                         message: "There's no text to translate on this page.")
            return .nothingToTranslate
        }
        job.queue = items
        job.initialLeft = items.count
        job.total = items.count
        job.started = true
        job.truncated = result["truncated"] as? Bool == true
        tab.state.translation.total = items.count
        note("translate \(source)>\(target) \(items.count)\(result["truncated"] as? Bool == true ? " (truncated)" : "")"
             + (automatic ? " auto" : ""))
        let outcome = await drain(job, tab)
        if outcome == .translated { lastDuration = Date().timeIntervalSince(started) }
        return outcome
    }

    /// How long the last first pass took (seconds), for the performance test.
    private(set) var lastDuration: TimeInterval = 0

    /// Asks for the pair's languages to be downloaded, then translates.
    @discardableResult
    func downloadAndTranslate(_ tab: WebKitTab, in window: NSWindow?) async -> Outcome {
        guard let source = tab.state.pageLanguage else { return .unknownLanguage }
        let target = target(for: tab)
        let serial = tab.documentSerial
        tab.state.translation = PageTranslationState(phase: .original, source: source, target: target,
                                                     message: "Waiting for \(TranslationLanguage.name(source)) to download…")
        note("download \(source)>\(target)")
        let ok = await translator.requestDownload(from: source, to: target, in: window)
        guard tab.documentSerial == serial, !tab.isClosed else { return .cancelled }
        guard ok else {
            let message = "Couldn't download \(TranslationLanguage.name(source)). You can add it in System Settings ▸ "
                + "General ▸ Language & Region ▸ Translation Languages."
            tab.state.translation = PageTranslationState(phase: .original, source: source, target: target, message: message)
            note("download failed \(source)>\(target)")
            return .downloadFailed(message)
        }
        return await translate(tab)
    }

    /// Restores the page's original text (the page keeps any text it changed itself since).
    @discardableResult
    func showOriginal(_ tab: WebKitTab, quietly: Bool = false) async -> Int {
        let state = tab.state.translation
        jobs[ObjectIdentifier(tab)] = nil
        let restored = await restore(tab)
        guard !tab.isClosed else { return restored }
        let source = state.source ?? tab.state.pageLanguage
        tab.state.translation = PageTranslationState(phase: .original, source: source, target: state.target,
                                                     message: quietly ? "" : "Showing the original\(source.map { " (\(TranslationLanguage.name($0)))" } ?? "").")
        note("restored \(restored)")
        return restored
    }

    /// "Open Language Settings" (Translation Languages live under Language & Region). Recorded under tests.
    func openLanguageSettings() {
        languageSettingsRequests += 1
        note("open language settings")
        guard !isTesting, let url = URL(string: "x-apple.systempreferences:com.apple.Localization-Settings.extension") else { return }
        NSWorkspace.shared.open(url)
    }

    // MARK: Page events

    /// A new document committed: the old page's translation is gone with it.
    func tabDidCommit(_ tab: WebKitTab) {
        endJob(for: tab)
        if tab.state.pageLanguage != nil { tab.state.pageLanguage = nil }
    }

    /// The tab's web view went away (hibernation, close) or its web process crashed.
    func tabDidLoseDocument(_ tab: WebKitTab) {
        endJob(for: tab)
    }

    private func endJob(for tab: WebKitTab) {
        jobs[ObjectIdentifier(tab)] = nil
        if tab.state.translation != PageTranslationState() { tab.state.translation = PageTranslationState() }
    }

    /// `translateMore`: text the page added while translated.
    func tab(_ tab: WebKitTab, didAddText raw: Any?, session: Int) {
        guard let job = jobs[ObjectIdentifier(tab)], job.session == session else { return }
        let items = Self.items(from: raw, limit: Self.maxDynamicItems)
        guard !items.isEmpty else { return }
        job.queue.append(contentsOf: items)
        guard job.started, !job.isDraining else { return }
        Task { [weak self, weak tab] in
            guard let self, let tab else { return }
            _ = await self.drain(job, tab)
        }
    }

    /// `translateLimit`: the page added more than the script follows; text added from now on stays as it is.
    func tabReachedDynamicLimit(_ tab: WebKitTab, session: Int) {
        guard let job = jobs[ObjectIdentifier(tab)], job.session == session else { return }
        note("dynamic limit")
    }

    // MARK: Internals

    private func isCurrent(_ job: Job, _ tab: WebKitTab) -> Bool {
        jobs[ObjectIdentifier(tab)] === job && !tab.isClosed && tab.isLoaded
    }

    /// Translates the queue batch by batch and writes each batch back. Only one drain runs per job.
    private func drain(_ job: Job, _ tab: WebKitTab) async -> Outcome {
        guard !job.isDraining else { return .translated }
        job.isDraining = true
        defer { job.isDraining = false }
        while !job.queue.isEmpty {
            var count = 0
            var chars = 0
            for item in job.queue {
                if count > 0, count >= Self.batchItems || chars + item.text.count > Self.batchChars { break }
                count += 1
                chars += item.text.count
            }
            let batch = Array(job.queue.prefix(count))
            job.queue.removeFirst(count)
            let translated: [String]
            do {
                translated = try await translator.translate(batch.map(\.text), from: job.source, to: job.target)
            } catch {
                guard isCurrent(job, tab) else { return .cancelled }
                let reason = (error as? TranslationFailure)?.reason ?? error.localizedDescription
                return fail(job, tab, reason: reason)
            }
            guard isCurrent(job, tab) else { return .cancelled }
            guard translated.count == batch.count else {
                return fail(job, tab, reason: "The translator returned the wrong number of strings.")
            }
            // (M12d QA, #148) An empty (or blank) answer for text with letters isn't a translation: writing it blanked
            // the text on the page. That text keeps its original.
            let pairs: [[Any]] = zip(batch, translated)
                .filter { !$0.1.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
                .map { [$0.0.id, $0.1] }
            let applied = await tab.evaluateInAereWorld(
                "return window.__aereTranslate ? window.__aereTranslate.apply(session, pairs) : -1;",
                arguments: ["session": job.session, "pairs": pairs])
            guard isCurrent(job, tab) else { return .cancelled }
            if (applied as? Int) == -1 {
                // The page's script has no such translation any more (a fresh document): nothing to write into.
                jobs[ObjectIdentifier(tab)] = nil
                return .cancelled
            }
            let initial = min(job.initialLeft, batch.count)
            job.initialLeft -= initial
            job.done += initial
            job.dynamicDone += batch.count - initial
            var state = tab.state.translation
            state.done = job.done
            state.total = job.total
            state.dynamicDone = job.dynamicDone
            if state.phase == .translating {
                state.message = "Translating… \(job.done) of \(state.total)"
            }
            if job.initialLeft == 0, state.phase == .translating {
                state.phase = .translated
                state.message = Self.translatedMessage(job)
            }
            tab.state.translation = state
        }
        if tab.state.translation.phase == .translating {
            tab.state.translation.phase = .translated
            tab.state.translation.message = Self.translatedMessage(job)
        }
        return .translated
    }

    /// A batch failed: every original goes back, and the status line says why.
    private func fail(_ job: Job, _ tab: WebKitTab, reason: String) -> Outcome {
        jobs[ObjectIdentifier(tab)] = nil
        note("failed \(job.source)>\(job.target)")
        let message = "Translation stopped: \(reason) The page is back to its original text."
        tab.state.translation = PageTranslationState(phase: .failed, source: job.source, target: job.target, message: message)
        Task { [weak tab] in
            guard let tab else { return }
            let restored = await self.restore(tab)
            self.note("restored \(restored) after failure")
        }
        return .failed(message)
    }

    private func restore(_ tab: WebKitTab) async -> Int {
        let value = await tab.evaluateInAereWorld("return window.__aereTranslate ? window.__aereTranslate.restore() : null;")
        return ((value as? [String: Any])?["restored"] as? Int) ?? 0
    }

    /// `[[id, text]]` from the page (untrusted): positive integer ids, non-empty strings of at most 20 000
    /// characters, at most `limit` of them.
    static func items(from raw: Any?, limit: Int) -> [(id: Int, text: String)] {
        guard let list = raw as? [Any] else { return [] }
        var items: [(id: Int, text: String)] = []
        items.reserveCapacity(min(list.count, limit))
        for entry in list.prefix(limit) {
            guard let pair = entry as? [Any], pair.count == 2, let id = (pair[0] as? NSNumber)?.intValue, id > 0,
                  let text = pair[1] as? String, !text.isEmpty, text.count <= 20_000 else { continue }
            items.append((id, text))
        }
        return items
    }

    /// (M12d QA, #149) A page too long for one pass said "Translated" while most of it was still in the original.
    private static func translatedMessage(_ job: Job) -> String {
        let pair = "from \(TranslationLanguage.name(job.source)) to \(TranslationLanguage.name(job.target))"
        guard job.truncated else { return "Translated \(pair)." }
        return "Translated the first \(job.total.formatted()) pieces of text \(pair). This page is too long to translate the rest."
    }

    static func unsupportedMessage(_ source: String, _ target: String) -> String {
        "This Mac can't translate \(TranslationLanguage.name(source)) to \(TranslationLanguage.name(target))."
    }

    static func downloadMessage(_ source: String, _ target: String) -> String {
        "\(TranslationLanguage.name(source)) to \(TranslationLanguage.name(target)) needs a one-time download from "
            + "Apple. After that, pages are translated on this Mac, offline."
    }

    private func note(_ event: String) {
        events.append(event)
        if events.count > 300 { events.removeFirst(events.count - 300) }
    }
}
