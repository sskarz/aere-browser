//
//  SpaceSuggestController.swift
//  Aere Browser
//
//  (Gap round 2026-12-10, space-suggest) "Move to <Space>?": a learned Air Traffic Control. When a new tab's first title
//  is known, the page is scored (shared `PageEmbedder`, "title — host words") against the pinned + Today tabs of each Space
//  of the same profile and, plus what was learned from the user's earlier Move answers; if another Space wins clearly, a
//  quiet banner in the tab offers Move / Not Now / Never for This Site. It never moves anything without a click, never
//  runs in a private window, and is off unless AI is on AND `aere.ai.feature.spaceSuggest` is on (Settings ▸ AI).
//
//  How it hangs together (no shell file was edited):
//    • one controller per persistent workspace (`SystemServices.spaceSuggestWorkspaceDidOpen`), registered as an inert
//      `WorkspaceObserver` (it shows no windows: every property is empty) to see tabs appear and change Space;
//    • a new Today tab becomes a candidate; an `ObservationLoop` on its `TabWebState` waits for "loaded + titled", once;
//    • scoring runs detached (the embedder blocks); the answer is checked again on the main actor before anything shows;
//    • the banner is a `TabNoticeView` (guarded answers) added to the window's page card; one run-loop observer, present
//      only while a suggestion exists, shows it for the window that displays that tab and drops it when the tab is left.
//

import AppKit
import Observation

@MainActor
final class SpaceSuggestController: WorkspaceObserver {
    /// How long a banner's buttons ignore presses (the guarded-card rule): a page can't aim a click at it.
    static var answerDelay: TimeInterval { TabNoticeView.answerDelay }
    /// Seconds the "Moved to …" toast stays.
    static var movedToastSeconds: TimeInterval = 8
    /// Tests: replaces the embedder (otherwise `HistoryVectorIndex.embedderOverride`, `FakePageEmbedder` under tests, else
    /// the on-device `NLPageEmbedder`).
    static var embedderOverride: PageEmbedder?
    private nonisolated static let scoringQueue = DispatchQueue(label: "aere.spaceSuggest.scoring", qos: .utility)

    let workspace: Workspace
    private weak var app: AereAppController?

    // MARK: WorkspaceObserver (inert: this observer shows nothing)
    let currentSpaceID = UUID()
    var selectedItemID: UUID? { nil }
    var displayedItemIDs: [UUID] { [] }
    var neighbourWarmIDs: Set<UUID> { [] }
    var previewedItemIDs: Set<UUID> { [] }
    func workspace(_ workspace: Workspace, shouldSelect itemID: UUID) {}
    func workspace(_ workspace: Workspace, closeRequestedFor itemID: UUID) {}
    func workspace(_ workspace: Workspace, peek url: URL, from itemID: UUID) {}
    func workspace(_ workspace: Workspace, mediaDidChangeFor itemID: UUID) {}

    // MARK: State

    private enum Phase { case waiting, evaluating, suggested }
    private struct Candidate {
        var spaceID: UUID
        var phase = Phase.waiting
        var host: String?
        var loop: ObservationLoop?
        var order = 0
    }
    struct Suggestion {
        var tabID: UUID
        var host: String
        var fromSpaceID: UUID
        var targetSpaceID: UUID
        var targetName: String
        var wasShown = false
    }
    private struct Banner {
        var tabID: UUID
        var view: TabNoticeView
    }

    /// Tab ids already seen (nil: not tracking: the feature is off, or nothing has been looked at yet).
    private var known: Set<UUID>?
    private var candidates: [UUID: Candidate] = [:]
    private(set) var suggestions: [UUID: Suggestion] = [:]
    private var banners: [ObjectIdentifier: Banner] = [:]
    private var memories: [UUID: SpaceSuggestMemory] = [:]
    /// "host|space id" pairs the user said Not Now to in this session.
    private var notNow: Set<String> = []
    private let cache = SpaceSuggestVectorCache()
    private var ownEmbedder: PageEmbedder?
    private var runLoopObserver: CFRunLoopObserver?
    private weak var toast: SpaceSuggestMovedToast?
    private var isShutDown = false
    private var registrations = 0
    /// (#1246) Tabs that arrived since the feature started and that the user hasn't confirmed (pinned, or answered Move for).
    /// They say nothing about what a Space is about: five Swift links opened in Cooking must not turn Cooking into a code Space.
    private var unconfirmed: Set<UUID> = []

    // Counters and last answers (tests).
    private(set) var evaluationCount = 0
    private(set) var lastScores: [SpaceSuggestScore] = []
    private(set) var movedCount = 0
    private(set) var notNowCount = 0
    private(set) var neverCount = 0
    private(set) var bannersShown = 0

    init(workspace: Workspace, app: AereAppController) {
        self.workspace = workspace
        self.app = app
        workspace.addObserver(self)
        if let store = app.store {
            store.pruneSpaceSuggestMemory(keeping: Set(workspace.profiles.map(\.id)))
        }
        settingsToken = NotificationCenter.default.addObserver(forName: AereSettings.didChangeNotification, object: nil,
                                                               queue: nil) { [weak self] _ in
            MainActor.assumeIsolated { self?.settingsChanged() }
        }
        settingsChanged()
    }

    private var settingsToken: NSObjectProtocol?

    /// (The observer is synchronous: a tab opened on the very next line is already new, not part of the baseline.)
    /// Switching the feature on starts a fresh baseline (the tabs open now aren't new); switching it off forgets everything.
    private func settingsChanged() {
        guard !isShutDown else { return }
        if settingsAllow {
            if known == nil { known = Set(workspace.items.values.filter { $0.kind == .tab }.map(\.id)) }
        } else if known != nil {
            reset()
        }
    }

    func shutDown() {
        guard !isShutDown else { return }
        isShutDown = true
        if let settingsToken { NotificationCenter.default.removeObserver(settingsToken) }
        workspace.removeObserver(self)
        for id in Array(candidates.keys) { candidates[id]?.loop?.cancel() }
        candidates.removeAll()
        suggestions.removeAll()
        removeAllBanners()
        stopRunLoopObserver()
        toast?.removeFromSuperview()
        known = nil
    }

    // MARK: Switches

    /// Settings only (the power rule is checked when work starts).
    private var settingsAllow: Bool {
        let settings = AereSettings.shared
        return settings.aiEnabled && settings.suggestsSpaces && !workspace.isIncognito
    }

    /// Whether a suggestion may be worked out right now: the switches and the automatic-work power rule.
    private var mayWork: Bool {
        guard settingsAllow, let app else { return false }
        return AIPolicy.powerRestriction(for: .automatic, app.aiService.powerSnapshot) == nil
    }

    private var embedder: PageEmbedder {
        if let override = Self.embedderOverride ?? HistoryVectorIndex.embedderOverride { return override }
        if let ownEmbedder { return ownEmbedder }
        let options = AereLaunchOptions.current
        let made: PageEmbedder = (options.isXCTestHost || options.isUITesting) ? FakePageEmbedder() : NLPageEmbedder()
        ownEmbedder = made
        return made
    }

    // MARK: Seeing new tabs

    func workspaceDidChange(_ workspace: Workspace) {
        guard !isShutDown else { return }
        guard settingsAllow else {
            if known != nil { reset() }
            return
        }
        let tabs = workspace.items.values.filter { $0.kind == .tab }
        let current = Set(tabs.map(\.id))
        guard let before = known else {
            known = current  // Whatever is open when the feature starts is not "new".
            return
        }
        known = current
        unconfirmed.formIntersection(current)
        for item in tabs where !before.contains(item.id) {
            // A tab lands in Today when a link, the Command Bar, ATC or Little Arc opens it. Pinned / Favorite arrivals
            // (imports, restores of pinned rows) are the user's own placement.
            if item.section == .today, item.spaceID != nil { register(item) }
        }
        for (id, candidate) in candidates {
            // The tab is gone, or the user (or something else) already moved it: nothing left to suggest.
            if workspace.items[id] == nil || workspace.items[id]?.spaceID != candidate.spaceID { cancel(id) }
        }
        reconcile()
    }

    private func reset() {
        for id in Array(candidates.keys) { cancel(id) }
        suggestions.removeAll()
        removeAllBanners()
        stopRunLoopObserver()
        known = nil
        unconfirmed.removeAll()
    }

    private func register(_ item: SidebarItem) {
        guard candidates[item.id] == nil, let spaceID = item.spaceID, item.tab != nil else { return }
        if candidates.count >= 50 {
            // (#1245) Tabs that never finish loading must not use the 50 places up for good: the oldest one still waiting goes.
            guard let oldest = candidates.filter({ $0.value.phase == .waiting }).min(by: { $0.value.order < $1.value.order })?.key else { return }
            cancel(oldest)
        }
        registrations += 1
        unconfirmed.insert(item.id)
        var candidate = Candidate(spaceID: spaceID)
        candidate.order = registrations
        let id = item.id
        candidates[id] = candidate
        candidate.loop = ObservationLoop { [weak self] in self?.tabStateChanged(id) }
        // The loop may have cancelled itself while it ran its first pass.
        if candidates[id] != nil { candidates[id]?.loop = candidate.loop } else { candidate.loop?.cancel() }
    }

    private func cancel(_ id: UUID) {
        candidates[id]?.loop?.cancel()
        candidates[id] = nil
        dropSuggestion(id)
    }

    /// Reads the tab's state inside an observation loop (it re-runs when the title, loading flag or address changes).
    private func tabStateChanged(_ id: UUID) {
        guard !isShutDown, let candidate = candidates[id], let tab = workspace.items[id]?.tab else {
            if candidates[id] != nil { cancel(id) }
            return
        }
        let state = tab.state
        let (title, loading, url) = (state.title, state.isLoading, state.url)
        switch candidate.phase {
        case .waiting:
            guard !loading, !title.isEmpty, let url, let host = SpaceSuggestText.normalizedHost(url) else { return }
            candidates[id]?.phase = .evaluating
            candidates[id]?.host = host
            Task { await self.evaluate(id, title: title, host: host) }
        case .suggested:
            // Navigating to another site ends the offer.
            if let host = candidate.host, let url, SpaceSuggestText.normalizedHost(url) != host { cancel(id) }
        case .evaluating:
            break
        }
    }

    // MARK: Scoring

    private func texts(of space: Space, excluding id: UUID) -> [String] {
        workspace.items.values
            .filter { $0.kind == .tab && $0.spaceID == space.id && $0.id != id && ($0.section == .pinned || ($0.section == .today && !unconfirmed.contains($0.id))) }
            .sorted { $0.lastActiveAt > $1.lastActiveAt }
            .prefix(60)
            .compactMap { item in
                SpaceSuggestText.text(title: item.title, host: item.url.flatMap { SpaceSuggestText.normalizedHost($0) } ?? "")
            }
    }

    func memory(for profileID: UUID) async -> SpaceSuggestMemory {
        if let cached = memories[profileID] { return cached }
        let json = await app?.store?.spaceSuggestMemoryJSON(profileID: profileID)
        // Another answer may have been cached while this one waited for the store.
        if let cached = memories[profileID] { return cached }
        var loaded = SpaceSuggestMemory.decode(json)
        loaded.drop(spacesNotIn: Set(workspace.spaces.map(\.id)))
        memories[profileID] = loaded
        return loaded
    }

    private func save(_ memory: SpaceSuggestMemory, profileID: UUID) {
        memories[profileID] = memory
        app?.store?.saveSpaceSuggestMemoryJSON(memory.json, profileID: profileID)
    }

    /// How each evaluation ended, oldest first (tests; bounded): "suggested", "stays" (the current Space is as good), "never",
    /// "notNow", "held" (power rule or a switch went off), "unembedded", "tooFewSpaces", "gone".
    private(set) var outcomes: [String] = []

    private func finish(_ outcome: String) {
        outcomes.append(outcome)
        if outcomes.count > 100 { outcomes.removeFirst(50) }
    }

    private func evaluate(_ id: UUID, title: String, host: String) async {
        defer { if candidates[id]?.phase == .evaluating { cancel(id) } }  // Only a suggestion keeps its candidate.
        guard !isShutDown, mayWork else { return finish("held") }
        guard let item = workspace.items[id], let fromID = item.spaceID, let from = workspace.space(fromID) else { return finish("gone") }
        let profileID = from.profileID
        let memory = await memory(for: profileID)
        guard stillCurrent(id, space: fromID, host: host) else { return finish("gone") }
        guard mayWork else { return finish("held") }
        guard !memory.isNever(host) else { return finish("never") }
        guard !notNow.contains("\(host)|\(fromID.uuidString)") else { return finish("notNow") }
        let siblings = workspace.spaces.filter { $0.profileID == profileID }
        guard siblings.count >= 2 else { return finish("tooFewSpaces") }
        guard let pageText = SpaceSuggestText.text(title: title, host: host) else { return finish("unembedded") }
        let inputs = siblings.map {
            SpaceSuggestInput(spaceID: $0.id, texts: texts(of: $0, excluding: id), learned: memory.learned(host: host, spaceID: $0.id))
        }
        let embedder = embedder
        let cache = cache
        let thresholds = SpaceSuggestThresholds.forEmbedder(minimumScore: embedder.minimumScore)
        // (#1243) One scoring job at a time on a utility queue: ten tabs opened at once shared the vectors instead of each
        // embedding every Space tab at the same moment on ten threads.
        let scores: [SpaceSuggestScore]? = await withCheckedContinuation { continuation in
            Self.scoringQueue.async {
                continuation.resume(returning: SpaceSuggestEvaluator.scores(pageText: pageText, spaces: inputs, embedder: embedder, cache: cache))
            }
        }
        evaluationCount += 1
        guard let scores else { return finish("unembedded") }
        lastScores = scores
        guard stillCurrent(id, space: fromID, host: host) else { return finish("gone") }
        guard mayWork else { return finish("held") }
        guard let targetID = SpaceSuggestScoring.choose(current: fromID, scores: scores, thresholds),
              let target = workspace.space(targetID) else { return finish("stays") }
        suggestions[id] = Suggestion(tabID: id, host: host, fromSpaceID: fromID, targetSpaceID: targetID, targetName: target.name)
        candidates[id]?.phase = .suggested
        finish("suggested")
        reconcile()
    }

    /// The tab still exists, is still in the Space it was scored in and still shows the host that was scored.
    private func stillCurrent(_ id: UUID, space: UUID, host: String) -> Bool {
        guard !isShutDown, let item = workspace.items[id], item.spaceID == space, let url = item.tab?.state.url else { return false }
        return SpaceSuggestText.normalizedHost(url) == host
    }

    // MARK: Banner

    private var browserWindows: [BrowserWindowController] {
        (app?.browserControllers ?? []).filter { $0.workspace === workspace }
    }

    private func startRunLoopObserver() {
        guard runLoopObserver == nil else { return }
        let observer = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.beforeWaiting.rawValue, true, 0) { [weak self] _, _ in
            MainActor.assumeIsolated { self?.reconcile() }
        }
        CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
        runLoopObserver = observer
    }

    private func stopRunLoopObserver() {
        if let observer = runLoopObserver { CFRunLoopRemoveObserver(CFRunLoopGetMain(), observer, .commonModes) }
        runLoopObserver = nil
    }

    /// Shows the banner in the window that displays a suggested tab; removes it from windows that stopped showing it
    /// (leaving the tab or its Space ends the offer for good: it doesn't come back to nag).
    func reconcile() {
        guard !isShutDown else { return }
        guard !suggestions.isEmpty || !banners.isEmpty else {
            stopRunLoopObserver()
            return
        }
        startRunLoopObserver()
        let windows = browserWindows
        let live = Set(windows.map { ObjectIdentifier($0) })
        for key in banners.keys where !live.contains(key) { removeBanner(key, dropIfShown: true) }
        for window in windows {
            let key = ObjectIdentifier(window)
            // (#1244) The target Space was renamed: the banner is drawn again with the new name (the guard starts over).
            if let banner = banners[key], let current = suggestions[banner.tabID], let target = workspace.space(current.targetSpaceID),
               target.name != current.targetName {
                suggestions[banner.tabID]?.targetName = target.name
                removeBanner(key, dropIfShown: false)
            }
            let shown = shownSuggestion(in: window)
            if let banner = banners[key], banner.tabID != shown?.tabID { removeBanner(key, dropIfShown: true) }
            if let shown, banners[key] == nil { present(shown, in: window) }
        }
        // A suggestion that was never shown stays pending until its tab is selected; one whose tab went away is dropped.
        // (#1244) …and one whose target Space was deleted has nothing to offer.
        for (id, suggestion) in suggestions
        where workspace.items[id]?.spaceID != suggestion.fromSpaceID || workspace.space(suggestion.targetSpaceID) == nil {
            dropSuggestion(id)
        }
    }

    private func shownSuggestion(in window: BrowserWindowController) -> Suggestion? {
        guard let id = window.selectedItemID, let suggestion = suggestions[id],
              window.currentSpaceID == suggestion.fromSpaceID,
              window.rootView.container.hostedTab?.id == id else { return nil }
        return suggestion
    }

    private func present(_ suggestion: Suggestion, in window: BrowserWindowController) {
        let name = suggestion.targetName
        let view = TabNoticeView(content: .init(
            identifier: "aere.spaceSuggestBanner", title: "Move to \(name)?",
            message: "This page looks like it belongs in \(name).",
            messageIdentifier: "aere.spaceSuggestMessage",
            primary: .init(title: "Move", identifier: "aere.spaceSuggestMove"),
            secondary: .init(title: "Not Now", identifier: "aere.spaceSuggestNotNow"),
            tertiary: .init(title: "Never for This Site", identifier: "aere.spaceSuggestNever"),
            // Guarded: a page can't aim a click or a key at the answer (presses in the first 0.5 s are ignored).
            coversPage: false, isBanner: true, guardsAnswers: true))
        view.setAccessibilityValue(name)
        let id = suggestion.tabID
        view.onPrimary = { [weak self] _ in self?.move(id) }
        view.onSecondary = { [weak self] in self?.answerNotNow(id) }
        view.onTertiary = { [weak self] in self?.answerNever(id) }
        let container = window.rootView.container
        view.frame = container.bounds
        view.autoresizingMask = [.width, .height]
        container.addSubview(view, positioned: .below, relativeTo: container.dropZone)
        banners[ObjectIdentifier(window)] = Banner(tabID: id, view: view)
        suggestions[id]?.wasShown = true
        bannersShown += 1
    }

    private func removeBanner(_ key: ObjectIdentifier, dropIfShown: Bool) {
        guard let banner = banners.removeValue(forKey: key) else { return }
        banner.view.removeFromSuperview()
        if dropIfShown { dropSuggestion(banner.tabID, ifShown: true) }
    }

    private func removeAllBanners() {
        for key in Array(banners.keys) { removeBanner(key, dropIfShown: false) }
    }

    /// Ends the offer for a tab (its banner goes too). `ifShown`: only when it was displayed at least once.
    private func dropSuggestion(_ id: UUID, ifShown: Bool = false) {
        guard let suggestion = suggestions[id], !ifShown || suggestion.wasShown else { return }
        suggestions[id] = nil
        for key in banners.keys where banners[key]?.tabID == id { removeBanner(key, dropIfShown: false) }
        cancel(id)
        reconcile()
    }

    /// The window that showed the banner for `id` (before it is removed).
    private func window(showing id: UUID) -> BrowserWindowController? {
        browserWindows.first { banners[ObjectIdentifier($0)]?.tabID == id }
    }

    // MARK: Answers

    func move(_ id: UUID) {
        guard let suggestion = suggestions[id], let item = workspace.items[id], item.spaceID == suggestion.fromSpaceID,
              let target = workspace.space(suggestion.targetSpaceID), let from = workspace.space(suggestion.fromSpaceID) else {
            dropSuggestion(id)
            return
        }
        let window = window(showing: id)
        let profileID = from.profileID
        let host = suggestion.host
        Task {
            var memory = await self.memory(for: profileID)
            memory.recordMove(host: host, to: target.id)
            self.save(memory, profileID: profileID)
        }
        dropSuggestion(id)
        unconfirmed.remove(id)  // The user said where it belongs.
        // The same profile: the tab (and its live web view) simply changes Space; nothing reloads.
        workspace.moveToSpace(id, spaceID: target.id)
        movedCount += 1
        if let window { showMovedToast(in: window, tabID: id, host: host, from: from, to: target) }
    }

    private func answerNotNow(_ id: UUID) {
        guard let suggestion = suggestions[id] else { return }
        notNow.insert("\(suggestion.host)|\(suggestion.fromSpaceID.uuidString)")
        notNowCount += 1
        dropSuggestion(id)
    }

    private func answerNever(_ id: UUID) {
        guard let suggestion = suggestions[id], let profileID = workspace.space(suggestion.fromSpaceID)?.profileID else { return }
        let host = suggestion.host
        neverCount += 1
        Task {
            var memory = await self.memory(for: profileID)
            memory.recordNever(host)
            self.save(memory, profileID: profileID)
        }
        // Takes effect for the very next page at once, before the store answers.
        memories[profileID, default: SpaceSuggestMemory()].recordNever(host)
        dropSuggestion(id)
    }

    /// Whether the user said "Never for this site" about `host` in `profileID` (tests).
    func isNever(_ host: String, profileID: UUID) async -> Bool { await memory(for: profileID).isNever(host) }

    private func showMovedToast(in window: BrowserWindowController, tabID: UUID, host: String, from: Space, to: Space) {
        toast?.removeFromSuperview()
        let notice = SpaceSuggestMovedToast()
        let root = window.rootView
        let anchor = root.container.convert(root.container.cardRect, to: root)
        notice.present("Moved to \(to.name)", seconds: Self.movedToastSeconds, in: root, anchor: anchor)
        notice.onUndo = { [weak self, weak notice, weak window] in
            notice?.removeFromSuperview()
            guard let self, let item = self.workspace.items[tabID], item.spaceID == to.id, self.workspace.space(from.id) != nil else { return }
            self.workspace.moveToSpace(tabID, spaceID: from.id)
            window?.selectTab(id: tabID)
            Task {
                var memory = await self.memory(for: from.profileID)
                memory.undoMove(host: host, from: to.id)
                self.save(memory, profileID: from.profileID)
            }
        }
        toast = notice
    }
}

/// "Moved to <Space>" with an Undo button, at the bottom of the page card.
final class SpaceSuggestMovedToast: UndoToastView {
    convenience init() {
        self.init(identifier: "aere.spaceSuggestMoved", label: "Moved to Space", undoIdentifier: "aere.spaceSuggestUndo",
                  seedName: "spaceSuggestMoved")
    }
}
