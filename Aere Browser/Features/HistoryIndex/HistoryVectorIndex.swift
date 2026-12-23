//
//  HistoryVectorIndex.swift
//  Aere Browser
//
//  (M16d) The meaning index of history: one small vector per visited page, per profile, in SQLite (`page_vectors`, schema
//  v19), so "that article about bike paths" finds a page whose title never said so.
//    • Nothing is indexed until the AI master switch AND "Search History by meaning" (`AIFeature.historySearch`) are on.
//      Turning AI off keeps the vectors already made (they're history, cleared with it) but adds none.
//    • Every non-incognito visit is indexed by its title and the words of its address.
//    • The page's own text (first ~1,200 characters of the Reader text) is indexed only for a page the user stayed on for
//      the dwell time (20 s, `--history-dwell-seconds=N`), only while it is the selected, visible tab, only when
//      "Index page text" (`AIFeature.historyPageText`, default off) is on AND the automatic-work power rule allows it.
//    • Embedding runs off the main actor as `.indexing` jobs in the AI queue (the lowest priority; any user-visible work
//      preempts it). There is no idle timer: the only timers are one dwell wait per visit, and only when the page-text
//      switch is on.
//    • Vectors go away with the history row (a SQLite trigger), so every clear path (ranges, Forget This Site, row deletes,
//      profile delete) removes them.
//

import AppKit
import Foundation
import os

@MainActor
final class HistoryVectorIndex {
    /// Tests choose the embedder (the real one is never built under the XCTest host).
    static var embedderOverride: PageEmbedder?
    /// Tests shorten (or hold) the dwell time.
    static var dwellOverride: TimeInterval?
    static let defaultDwell: TimeInterval = 20
    static let backfillBatch = 200
    static let textCharacters = 1200
    /// Matches more than this far below the best score are dropped.
    static let scoreWindow: Float = 0.12

    let store: AereStore
    let embedder: PageEmbedder
    private let ai: @MainActor () -> AIService
    private let settings: @MainActor () -> AereSettings
    private var dwellTasks: [UUID: Task<Void, Never>] = [:]
    private var backfilled: Set<UUID> = []
    private var pending = 0
    /// A job asked for before the last `deleteAll` adds nothing any more.
    private let generation = OSAllocatedUnfairLock(initialState: 0)

    /// How a job stores what it made: nothing once the index was deleted.
    private func saver() -> @Sendable (@Sendable () -> Void) -> Void {
        let generation = generation
        let asked = generation.withLock { $0 }
        return { save in generation.withLock { if $0 == asked { save() } } }
    }

    // Counters for tests / diagnostics.
    private(set) var titleIndexedCount = 0
    private(set) var textIndexedCount = 0
    private(set) var dwellScheduledCount = 0
    private(set) var blockedByPowerCount = 0

    init(store: AereStore, embedder: PageEmbedder? = nil,
         ai: @escaping @MainActor () -> AIService = { AereAppController.shared.aiService },
         settings: @escaping @MainActor () -> AereSettings = { AereSettings.shared }) {
        self.store = store
        self.embedder = embedder ?? Self.embedderOverride ?? Self.defaultEmbedder()
        self.ai = ai
        self.settings = settings
    }

    private static func defaultEmbedder() -> PageEmbedder {
        let options = AereLaunchOptions.current
        if options.isXCTestHost || options.isUITesting { return FakePageEmbedder() }
        return NLPageEmbedder()
    }

    var dwellSeconds: TimeInterval {
        Self.dwellOverride ?? AereAppController.shared.launchOptions.historyDwellSeconds
    }

    var isEnabled: Bool { settings().aiFeatureEnabled(.historySearch) }
    var isIdle: Bool { pending == 0 }
    var embedderStatus: EmbedderStatus { embedder.status }

    /// The user pressed "Download" on the missing-assets notice (recorded, not run, under tests by the fake).
    func requestAssets() async -> Bool { await embedder.requestAssets() }

    /// Delete History Index…: what every profile's History was found by. Pages visited from now on are added again while the
    /// switch is on; the ones before never are (`pagesWithoutVectors` leaves them out).
    func deleteAll() {
        dwellTasks.values.forEach { $0.cancel() }
        dwellTasks.removeAll()
        let store = store
        generation.withLock {
            $0 += 1
            store.deletePageVectors()
        }
    }

    // MARK: Indexing

    /// A page finished loading in a non-incognito window. `tab` is read later (selected / visible) for the page text.
    func noteVisit(profileID: UUID, url: URL, title: String, tab: BrowserTabHandle?, itemID: UUID?) {
        guard isEnabled else { return }
        indexTitle(profileID: profileID, url: url, title: title)
        scheduleBackfill(profileID: profileID)
        guard let tab, let itemID, settings().aiFeatureEnabled(.historyPageText) else { return }
        dwellTasks.removeValue(forKey: itemID)?.cancel()
        // A page that finished loading in a background tab isn't being read: no dwell wait starts for it.
        guard isSelected(itemID) else { return }
        dwellScheduledCount += 1
        let seconds = dwellSeconds
        dwellTasks[itemID] = Task { [weak self, weak tab] in
            if seconds > 0 { try? await Task.sleep(for: .seconds(seconds)) }
            guard !Task.isCancelled, let self, let tab else { return }
            await self.indexText(profileID: profileID, url: url, tab: tab, itemID: itemID)
        }
    }

    /// A page's title changed (titles often arrive after the commit).
    func noteTitle(profileID: UUID, url: URL, title: String) {
        guard isEnabled else { return }
        indexTitle(profileID: profileID, url: url, title: title)
    }

    /// The tab navigated away or closed: its dwell wait ends.
    func cancelDwell(itemID: UUID) {
        dwellTasks.removeValue(forKey: itemID)?.cancel()
    }

    /// Only tabs in `shown` keep waiting: one that was switched away from or closed starts over if it is shown again.
    func reconcileDwells(shown: Set<UUID>) {
        for id in Array(dwellTasks.keys) where !shown.contains(id) { cancelDwell(itemID: id) }
    }

    var pendingDwellCount: Int { dwellTasks.count }
    func isWaiting(itemID: UUID) -> Bool { dwellTasks[itemID] != nil }

    private func indexTitle(profileID: UUID, url: URL, title: String) {
        let text = HistoryIndexText.titleText(title: title, url: url)
        guard !text.isEmpty else { return }
        let hash = VectorMath.hash(text)
        let embedder = embedder
        let store = store
        let save = saver()
        pending += 1
        Task { [weak self] in
            let info = await store.pageVectorInfo(profileID: profileID, url: url)
            // Unchanged title for the same model (and nothing better to replace): nothing to do.
            if let info, info.titleHash == hash { self?.pending -= 1; return }
            guard let self else { return }
            self.submit(priority: .indexing) {
                guard let vector = embedder.embed(text) else { return }
                save {
                    store.upsertPageVector(profileID: profileID, url: url, model: vector.model, titleHash: hash, hasText: false,
                                           vector: VectorMath.encode(vector.values))
                }
            } done: { [weak self] ok in
                if ok { self?.titleIndexedCount += 1 }
                self?.pending -= 1
            }
        }
    }

    private func indexText(profileID: UUID, url: URL, tab: BrowserTabHandle, itemID: UUID) async {
        dwellTasks[itemID] = nil
        guard settings().aiFeatureEnabled(.historySearch), settings().aiFeatureEnabled(.historyPageText) else { return }
        // Still the page the user stayed on, shown on screen.
        guard let webTab = tab as? WebKitTab, webTab.state.url == url, webTab.webView?.shownWindow != nil,
              isSelectedAndShown(itemID: itemID) else { return }
        if AIPolicy.powerRestriction(for: .automatic, ai().powerSnapshot) != nil {
            blockedByPowerCount += 1
            return
        }
        guard let page = await webTab.pageTextForPreview(), !page.text.isEmpty else { return }
        // The page may have changed while its text was read.
        guard webTab.state.url == url else { return }
        let body = String(HTMLTextExtractor.sanitized(page.text).prefix(Self.textCharacters))
        let text = HistoryIndexText.titleText(title: page.title.isEmpty ? webTab.state.title : page.title, url: url) + " " + body
        let hash = VectorMath.hash(text)
        let embedder = embedder
        let store = store
        let save = saver()
        pending += 1
        submit(priority: .indexing) {
            guard let vector = embedder.embed(text) else { return }
            save {
                store.upsertPageVector(profileID: profileID, url: url, model: vector.model, titleHash: hash, hasText: true,
                                       vector: VectorMath.encode(vector.values))
            }
        } done: { [weak self] ok in
            if ok { self?.textIndexedCount += 1 }
            self?.pending -= 1
        }
    }

    /// Set by the Workspace: whether `itemID` is the selected tab of its Space.
    var isSelected: (UUID) -> Bool = { _ in true }

    private func isSelectedAndShown(itemID: UUID) -> Bool { isSelected(itemID) }

    /// Pages visited before the index existed (or while it was off) get a title vector, a bounded batch per profile per
    /// launch, only when automatic work may run. Not those visited before the index was deleted.
    private func scheduleBackfill(profileID: UUID) {
        guard !backfilled.contains(profileID),
              AIPolicy.powerRestriction(for: .automatic, ai().powerSnapshot) == nil else { return }
        backfilled.insert(profileID)
        let embedder = embedder
        let store = store
        let save = saver()
        pending += 1
        Task { [weak self] in
            let pages = await store.pagesWithoutVectors(profileID: profileID, limit: Self.backfillBatch)
            guard let self, !pages.isEmpty else { self?.pending -= 1; return }
            self.submit(priority: .indexing) {
                for page in pages {
                    try Task.checkCancellation()
                    let text = HistoryIndexText.titleText(title: page.title, url: page.url)
                    guard !text.isEmpty, let vector = embedder.embed(text) else { continue }
                    save {
                        store.upsertPageVector(profileID: profileID, url: page.url, model: vector.model,
                                               titleHash: VectorMath.hash(text), hasText: false,
                                               vector: VectorMath.encode(vector.values))
                    }
                }
            } done: { [weak self] ok in
                if ok { self?.titleIndexedCount += pages.count }
                self?.pending -= 1
            }
        }
    }

    private func submit(priority: AIPriority, run: @escaping @Sendable () throws -> Void,
                        done: @escaping @MainActor (Bool) -> Void) {
        ai().queue.submit(priority: priority, deadline: nil, run: { try run() }, complete: { result in
            if case .success = result { done(true) } else { done(false) }
        })
    }

    // MARK: Search

    /// Pages whose meaning is close to `text`, best first. Empty when the index is off, the embedder has no assets, or
    /// nothing clears the model's minimum score.
    func search(profileID: UUID, text: String, limit: Int) async -> [HistoryHit] {
        let found = await searchScored(profileID: profileID, text: text, limit: limit)
        // Only hits close to the best one: a long tail of "somewhat similar" pages is noise.
        guard let best = found.map(\.score).max() else { return [] }
        return found.filter { $0.score >= best - Self.scoreWindow }.map(\.hit)
    }

    /// `search` without the score window cut: every page above the model's minimum, with its score (the Command Bar's answers
    /// take their own window after dropping the pages that are open tabs).
    func searchScored(profileID: UUID, text: String, limit: Int) async -> [(hit: HistoryHit, score: Float)] {
        guard isEnabled, limit > 0, embedder.status == .ready else { return [] }
        let query = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return [] }
        let embedder = embedder
        let vector = await Task.detached(priority: .userInitiated) { embedder.embed(query) }.value
        guard let vector, !Task.isCancelled else { return [] }
        // (#1416) Candidates from a lower floor, then `MeaningMatch` decides (a fixed 0.8 dropped most short searches).
        let candidates = await store.nearestPages(profileID: profileID, model: vector.model, query: vector.values,
                                                  limit: max(limit, MeaningMatch.referenceRank + 1),
                                                  minScore: min(embedder.minimumScore, MeaningMatch.candidateFloor))
        let kept = MeaningMatch.kept(candidates.map(\.score), minimum: embedder.minimumScore, window: 1)
        return Array(candidates.prefix(min(kept, limit)))
    }
}
