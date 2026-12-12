//
//  SummaryCommands.swift
//  Aere Browser
//
//  (M16c) Summarise Page in a browser window: ⌥⌘S (`BrowserShortcut.summarisePage`, rebindable), View ▸ Summarise Page,
//  the Command Bar's "Summarise Page" and the AI glyph over the address pill (`aere.aiButton`, only while AI and the
//  Summarise switch are on, never in a private window).
//
//  Target: an open Peek's page, else the focused tab (as Print / Copy URL). The card (`SummaryCard`) is an in-window
//  overlay anchored to the glyph (or the address pill). With a Peek open (which owns the window's one overlay
//  slot) the same card content is shown inside the Peek card instead, in a panel under the page
//  (`aere.peekSummary`, `PeekCard.showSummary`); Peek close, Expand, navigation or Esc end it.
//
//  A run (`SummarySession`):
//    1. refusal check (AI off, feature off, private window, model unavailable): the card shows the foundation's
//       notice and nothing is read;
//    2. the page's text (`AIPageText`: Reader's article text, else rendered text; no form values);
//    3. language check (`NLLanguageRecognizer`), then the cache (per tab + address + text hash, 16 per window):
//       a hit shows the bullets with no model request;
//    4. one streamed request when the text fits the model's input budget (`AIService.budget` minus the prompt
//       wrapper), else map-reduce: at most 6 chunks (`AITokenBudget.chunks`), "Part n of N" per chunk, then one
//       request over the chunk notes. More than 6 chunks: the card says how much of the page it covers.
//  A run ends (the request is cancelled, nothing is kept) when the card closes, Stop is pressed, the tab navigates
//  or closes, the selection changes, or the window closes.
//

import AppKit
import Foundation

/// What a window remembers about its page AI surfaces.
@MainActor
final class PageAIWindowState {
    var summary: SummarySession?
    var ask: AskSession?
    private(set) var cache: [String: SummaryCache.Entry] = [:]
    private var cacheOrder: [String] = []

    // Counters and hooks for tests.
    var refusedSummariseRequests = 0
    var summaryRuns = 0
    var summaryCacheHits = 0
    var summariesCancelled = 0
    var asksCancelled = 0
    static let cacheLimit = 16

    func cached(_ key: String) -> SummaryCache.Entry? { cache[key] }

    func store(_ entry: SummaryCache.Entry, for key: String) {
        cacheOrder.removeAll { $0 == key }
        cacheOrder.append(key)
        cache[key] = entry
        while cacheOrder.count > Self.cacheLimit { cache[cacheOrder.removeFirst()] = nil }
    }

    func clearCache() {
        cache.removeAll()
        cacheOrder.removeAll()
    }
}

enum SummaryCache {
    struct Entry: Equatable {
        var bullets: [String]
        var note: String?
    }
}

/// One Summarise Page run and its card.
@MainActor
final class SummarySession {
    /// Most chunks a long page is split into (the rest of the page is left out, and the card says so).
    static let maxChunks = 6
    /// Tokens kept free for the prompt's wrapper (data tags, the task sentence, the labels).
    static let promptOverhead = 140

    let card: SummaryCard
    /// The Peek card whose panel shows this summary (nil for the plain overlay card).
    weak var peekCard: PeekCard?
    private(set) weak var tab: WebKitTab?
    let isIncognito: Bool
    private weak var state: PageAIWindowState?
    private var task: Task<Void, Never>?
    private var model = SummaryCard.Model()
    private let startURL: URL?
    private var urlWatch: ObservationLoop?
    private(set) var isEnded = false
    private(set) var page: AIPageText?
    /// The page's target moved (navigation): the window closes the card.
    var onTargetLost: (() -> Void)?

    init(tab: WebKitTab, isIncognito: Bool, state: PageAIWindowState, canAsk: Bool, embedded: Bool = false) {
        card = SummaryCard(embedded: embedded)
        self.tab = tab
        self.isIncognito = isIncognito
        self.state = state
        startURL = tab.state.url
        model.canAsk = canAsk
        card.onStop = { [weak self] in self?.stop() }
        card.onCopy = { [weak self] in self?.copy() }
        urlWatch = ObservationLoop { [weak self] in
            guard let self, let tab = self.tab else { return }
            let url = tab.state.url
            if !self.isEnded, url != self.startURL { self.onTargetLost?() }
        }
    }

    func start() {
        guard task == nil, !isEnded else { return }
        state?.summaryRuns += 1
        task = Task { [weak self] in await self?.run() }
    }

    /// Stop was pressed: the request is cancelled and what arrived stays.
    func stop() {
        guard model.phase == .working else { return }
        task?.cancel()
        task = nil
        state?.summariesCancelled += 1
        model.phase = .stopped
        publish()
    }

    /// AI went away mid-run (the switch was turned off, the model became unavailable): stop with the notice.
    func refuse(_ failure: AIFailure) {
        guard !isEnded, model.phase == .working else { return }
        task?.cancel()
        task = nil
        state?.summariesCancelled += 1
        model.phase = .failed(failure)
        publish()
    }

    /// The card closed, the tab went, the window closed: cancel and forget.
    func end() {
        guard !isEnded else { return }
        isEnded = true
        if model.phase == .working { state?.summariesCancelled += 1 }
        task?.cancel()
        task = nil
        urlWatch?.cancel()
        urlWatch = nil
    }

    var bullets: [String] { model.bullets }
    var phase: SummaryCard.Model.Phase { model.phase }

    private func publish() {
        guard !isEnded, card.model != model else { return }
        card.apply(model)
    }

    private func fail(_ failure: AIFailure) {
        guard !isEnded else { return }
        if failure == .cancelled { return }
        model.phase = .failed(failure)
        publish()
    }

    // MARK: Run

    private func run() async {
        guard let tab else { return }
        let service = AereAppController.shared.aiService
        if let refusal = service.refusal(for: .summarise, isIncognito: isIncognito) {
            state?.refusedSummariseRequests += 1
            fail(refusal)
            return
        }
        model.phase = .working
        model.progress = "Reading the page…"
        publish()
        guard let page = await tab.extractAIPageText(), page.text.count >= AIPageTextExtraction.minimumCharacters else {
            guard !Task.isCancelled, !isEnded else { return }
            model.phase = .empty
            model.canAsk = false
            publish()
            return
        }
        guard !Task.isCancelled, !isEnded, !tab.isClosed else { return }
        self.page = page
        if let refusal = service.refusal(for: .summarise, isIncognito: isIncognito, language: page.language) {
            state?.refusedSummariseRequests += 1
            fail(refusal)
            return
        }
        let key = "\(tab.id.uuidString)|\(tab.state.url?.absoluteString ?? "")|\(page.hash)"
        if let hit = state?.cached(key) {
            state?.summaryCacheHits += 1
            model.bullets = hit.bullets
            model.note = hit.note
            model.phase = .done
            publish()
            return
        }
        do {
            let result = try await summarise(page, service: service)
            guard !Task.isCancelled, !isEnded else { return }
            var note = result.note
            if PageSummaryFormat.namesForeignAddress(result.bullets, pageText: page.text) {
                note = [note, "This summary names an address that isn't on this page."].compactMap { $0 }.joined(separator: " ")
            }
            model.bullets = result.bullets
            model.note = note
            model.phase = .done
            state?.store(.init(bullets: result.bullets, note: note), for: key)
            publish()
        } catch let failure as AIFailure {
            guard !Task.isCancelled else { return }
            fail(failure)
        } catch {
            guard !Task.isCancelled else { return }
            fail(.failed("error"))
        }
    }

    private func request(_ taskText: String, blocks: [AIUntrustedBlock], language: String?) -> AIRequest {
        AIRequest(feature: .summarise, task: .pageSummary,
                  prompt: AIPrompt(taskText, untrusted: blocks), priority: .userVisible, isIncognito: isIncognito,
                  language: language, deadline: Date().addingTimeInterval(90))
    }

    /// The bullets of a streamed reply; with `live`, each snapshot updates the card as it arrives.
    private func streamBullets(_ request: AIRequest, limit: Int, live: Bool) async throws -> [String] {
        let service = AereAppController.shared.aiService
        var last = ""
        for try await snapshot in service.stream(request) {
            last = snapshot
            if live {
                let current = PageSummaryFormat.bullets(from: snapshot, limit: PageSummaryFormat.maxBullets)
                if current != model.bullets, !current.isEmpty {
                    model.bullets = current
                    publish()
                }
            }
        }
        try Task.checkCancellation()
        let bullets = PageSummaryFormat.bullets(from: last, limit: limit)
        guard !bullets.isEmpty else { throw AIFailure.malformedOutput }
        return bullets
    }

    private func summarise(_ page: AIPageText, service: AIService) async throws -> (bullets: [String], note: String?) {
        let budget = await service.budget(for: .pageSummary)
        let room = max(300, budget.inputTokens - Self.promptOverhead)
        var notes: [String] = []
        if page.wasCapped { notes.append("Only the first 200,000 characters of this page were read.") }
        let finalTask = #"Summarise the page in 3 to 5 lines. Each line starts with "- ". Plain text only, no links."#

        if AITokenBudget.estimateTokens(page.text) <= room {
            let bullets = try await streamBullets(request(finalTask, blocks: [.init(label: "page", text: page.text)], language: page.language),
                                                  limit: PageSummaryFormat.maxBullets, live: true)
            return (bullets, notes.isEmpty ? nil : notes.joined(separator: " "))
        }

        // Map-reduce over chunks of the page.
        var chunks = AITokenBudget.chunks(of: page.text, budget: room)
        if chunks.count > Self.maxChunks {
            chunks = Array(chunks.prefix(Self.maxChunks))
            let used = chunks.reduce(0) { $0 + $1.count }
            let percent = max(5, min(95, Int(Double(used) / Double(max(1, page.text.count)) * 20) * 5))
            notes.append("Summarised the first \(percent) % of this page.")
        }
        var collected: [String] = []
        for (index, chunk) in chunks.enumerated() {
            model.progress = "Part \(index + 1) of \(chunks.count)"
            publish()
            let part = request(#"Summarise this part of a longer page in 2 or 3 lines. Each line starts with "- ". Plain text only."#,
                               blocks: [.init(label: "page", text: chunk)], language: page.language)
            let lines = try await streamBullets(part, limit: 3, live: false)
            collected.append("Part \(index + 1):\n" + lines.map { "- " + $0 }.joined(separator: "\n"))
        }
        model.progress = "Putting it together…"
        publish()
        let notesText = AITokenBudget.truncated(collected.joined(separator: "\n"), toTokens: room)
        let reduce = request(#"These notes summarise consecutive parts of one page. Write the summary of the whole page in 3 to 5 lines. Each line starts with "- ". Plain text only, no links."#,
                             blocks: [.init(label: "notes", text: notesText)], language: page.language)
        let bullets = try await streamBullets(reduce, limit: PageSummaryFormat.maxBullets, live: true)
        return (bullets, notes.isEmpty ? nil : notes.joined(separator: " "))
    }

    // MARK: Copy

    /// The bullets as text, on the pasteboard (a private one under tests, never `NSPasteboard.general`).
    func copy() {
        guard !model.bullets.isEmpty else { return }
        let text = model.bullets.map { "• " + $0 }.joined(separator: "\n")
        let board = URLCopier.pasteboard
        board.clearContents()
        board.setString(text, forType: .string)
    }
}

// MARK: - Window

extension BrowserWindowController {
    /// The page the AI features read: an open Peek's, else the focused tab's.
    var tabForAI: WebKitTab? { (peek?.tab ?? selectedTab) as? WebKitTab }

    /// ⌥⌘S / View ▸ Summarise Page / the Command Bar / the AI glyph.
    func summarisePage() {
        commandBar.dismiss()
        guard let tab = tabForAI, tab.isLoaded, tab.state.url != nil else {
            pageAI.refusedSummariseRequests += 1
            rootView.pageNotice.show("There's no page to summarise here.", kind: .problem)
            return
        }
        // A second press while the card is up closes it (toggle), as the translate glyph does.
        if let open = pageAI.summary, !open.isEnded, open.tab === tab, open.card.window != nil {
            dismissSummaryCard()
            return
        }
        pageAI.summary?.end()
        let session = SummarySession(tab: tab, isIncognito: isIncognito, state: pageAI,
                                     canAsk: peek == nil && !isIncognito && AereSettings.shared.aiFeatureEnabled(.askPage),
                                     embedded: peek != nil)
        session.onTargetLost = { [weak self] in self?.dismissSummaryCard() }
        session.card.onAsk = { [weak self] in self?.askFromSummary() }
        session.card.onDismissed = { [weak self, weak session] in
            session?.end()
            if self?.pageAI.summary === session { self?.pageAI.summary = nil }
        }
        pageAI.summary = session
        if let peekCard = peek?.card {
            session.peekCard = peekCard
            peekCard.showSummary(session.card) { [weak self] in self?.dismissSummaryCard() }
        } else {
            let anchorView: NSView = rootView.sidebar.aiButton.isHidden ? rootView.sidebar.addressPill : rootView.sidebar.aiButton
            let anchor = anchor(for: anchorView)
            rootView.presentOverlay(session.card, placement: .anchored(anchor)) { [weak self] in self?.dismissSummaryCard() }
        }
        session.start()
    }

    /// True while the Summary is the panel of an open Peek card (Esc closes it before the Peek).
    var isSummaryInPeek: Bool { pageAI.summary?.peekCard != nil && peek != nil }

    /// Closes the Summary card (wherever it is) and ends its run.
    func dismissSummaryCard() {
        if let session = pageAI.summary, let peekCard = session.peekCard {
            // Hide the panel first: `onDismissed` (which ends the run) fires from the card's own dismissal.
            peekCard.hideSummary()
            session.card.overlayDidDismiss()
            session.end()
            pageAI.summary = nil
            if peek != nil { focusSelectedContentIfPossible() }
        } else if let session = pageAI.summary, rootView.overlay?.card === session.card {
            dismissOverlay()
        } else {
            pageAI.summary?.end()
            pageAI.summary = nil
        }
    }

    private func focusSelectedContentIfPossible() {
        if let window, let content = (peek?.tab ?? selectedTab)?.contentView, content.window === window {
            window.makeFirstResponder(content)
        }
    }

    /// "Ask a question…" on the Summary card: the find bar in Ask mode, on the same page.
    func askFromSummary() {
        guard peek == nil else { return }
        dismissSummaryCard()
        showFind()
        findSession.bar.setAskMode(true)
        window?.makeFirstResponder(findSession.bar.inputBox.field)
    }

    /// Ends what no longer matches its page: called whenever the selection, a Peek or the menu state changes.
    func validatePageAI() {
        if let session = pageAI.summary {
            if session.tab == nil || session.tab?.isClosed == true || session.tab !== tabForAI {
                dismissSummaryCard()
            }
        }
        if let ask = pageAI.ask, ask.tab == nil || ask.tab?.isClosed == true || ask.tab !== findSession.tab {
            ask.cancelForTargetChange()
        }
    }

    /// The window is closing: nothing keeps running for it.
    func endPageAI() {
        pageAI.summary?.end()
        pageAI.summary = nil
        endAskSession()
        pageAI.clearCache()
    }

    /// The glyph over the address pill and the find bar's Ask toggle follow the Settings switches and the page.
    func updatePageAIControls() {
        let settings = AereSettings.shared
        let hasPage = selectedTab != nil && selectedEaselID == nil && selectedNoteID == nil
        let glyph = !isIncognito && settings.aiFeatureEnabled(.summarise) && hasPage
        rootView.sidebar.setAIButton(offered: glyph)
        peek?.card.setSummaryOffered(!isIncognito && settings.aiFeatureEnabled(.summarise))
        findSession.bar.setAskAvailable(!isIncognito && settings.aiFeatureEnabled(.askPage))
        // (Shell memory) No window layout here: this runs from the page-tools binding (every tab switch, every load
        // start / end of the selected tab), and the three setters above lay out what they change themselves (the
        // sidebar, the Peek card, the find bar and its superview), and only when it changed.
    }

    @objc func pageAISettingsDidChange(_ notification: Notification) {
        updatePageAIControls()
    }

    /// The switches, the model or the power state changed: a run that may no longer run stops, with the notice.
    @objc func pageAIStatusDidChange(_ notification: Notification) {
        let service = AereAppController.shared.aiService
        if let session = pageAI.summary, let failure = service.refusal(for: .summarise, isIncognito: isIncognito) {
            session.refuse(failure)
        }
        if let session = pageAI.ask, let failure = service.refusal(for: .askPage, isIncognito: isIncognito) {
            session.refuse(failure)
        }
    }

    func setUpPageAI() {
        NotificationCenter.default.addObserver(self, selector: #selector(pageAISettingsDidChange(_:)),
                                               name: AereSettings.didChangeNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(pageAIStatusDidChange(_:)),
                                               name: AIService.statusDidChangeNotification, object: nil)
        findSession.bar.onToggleAsk = { [weak self] on in self?.findAskModeChanged(on) }
        findSession.bar.onAsk = { [weak self] question in self?.askPage(question) }
        rootView.sidebar.onAI = { [weak self] in self?.summarisePage() }
        updatePageAIControls()
    }
}
