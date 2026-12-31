//
//  TidyTitlesModel.swift
//  Aere Browser
//
//  (AI extras, Tidy Tab Titles) `TabTitleCenter`: one per Workspace (shared by its windows). It owns
//    • the saved short titles and the names people gave their tabs (`setName`; loaded per profile off the main actor, written debounced off the main actor),
//    • applying them to tab handles as tabs appear (never waking a tab: only `TabWebState.titleOverride` is set; a
//      tab with no handle yet gets an UNLOADED one from `Workspace.tab(for:)`, which is what the sidebar does anyway),
//    • pruning (items that are gone, a title the page has replaced, files of deleted profiles),
//    • the model call both the on-demand run and the automatic mode share, and
//    • the automatic mode (`.tidyTitlesAutomatic`): rules at once when a loaded tab's page title changes, the model
//      ~1 s later (debounced, kind `.automatic`, so the battery rule applies to the model and not to the rules).
//  An incognito workspace gets a centre that does nothing and stores nothing.
//

import Foundation
import FoundationModels
import os

/// One tab the model may be asked about.
struct TitleJob {
    var id: UUID
    var source: String
    var host: String?
    var afterRules: String
}

@MainActor
final class TabTitleCenter {
    struct Stored: Equatable {
        var profileID: UUID
        var override: TabTitleOverride
    }

    private static let centers = NSMapTable<Workspace, TabTitleCenter>.weakToStrongObjects()

    static func center(for workspace: Workspace) -> TabTitleCenter {
        if let existing = centers.object(forKey: workspace) { return existing }
        let center = TabTitleCenter(workspace: workspace)
        centers.setObject(center, forKey: workspace)
        return center
    }

    private(set) weak var workspace: Workspace?
    private(set) var stored: [UUID: Stored] = [:]
    private(set) var loadedProfiles: Set<UUID> = []
    /// Their file couldn't be read, so that a tab has no name here says nothing until sync finishes restoring from iCloud.
    private(set) var profilesWithLostNames: Set<UUID> = []
    /// Tabs whose names the person explicitly cleared while their profile still waits on iCloud recovery (persisted in `<uuid>.lost`).
    private(set) var clearedNamesWhileLost: Set<UUID> = []
    private var clearedByProfile: [UUID: Set<UUID>] = [:]
    /// Latest replacement names set while a profile still waits on recovery (committed atomically in `<uuid>.lost`
    /// alongside `clearedByProfile` so clear-then-rename never resurrects a stale JSON entry after a crash or failed write).
    private var renamedByProfile: [UUID: [UUID: String]] = [:]

    /// Whether Sync should publish this tab's `name` field (including `nil` for clearing it).
    /// While a profile waits on recovery after an unreadable file, missing names are omitted so Sync never deletes them.
    func shouldSyncName(of id: UUID, profile: UUID) -> Bool {
        loadedProfiles.contains(profile)
            && (!profilesWithLostNames.contains(profile) || name(of: id) != nil
                || clearedByProfile[profile]?.contains(id) == true || clearedNamesWhileLost.contains(id))
    }

    /// Flushes `profiles`' title files to disk and only clears recovery markers for profiles whose write succeeded.
    /// Returns the profiles whose recovery marker stayed because writing their recovered file failed.
    @discardableResult
    func lostNamesWereAsked(_ profiles: Set<UUID>) -> Set<UUID> {
        guard !profiles.isEmpty else { return [] }
        let failed = flushProfiles(profiles)
        let succeeded = profiles.subtracting(failed)
        guard !succeeded.isEmpty else { return failed }
        profilesWithLostNames.subtract(succeeded)
        for profile in succeeded {
            if let ids = clearedByProfile.removeValue(forKey: profile) {
                clearedNamesWhileLost.subtract(ids)
            }
            renamedByProfile.removeValue(forKey: profile)
        }
        if profilesWithLostNames.isEmpty {
            clearedNamesWhileLost.removeAll()
            clearedByProfile.removeAll()
            renamedByProfile.removeAll()
        }
        if let root = storageRoot {
            TabTitleIO.queue.sync {
                for profile in succeeded { TabTitleFile.clearLostNames(root: root, profile: profile) }
            }
        }
        return failed
    }

    /// Marks `profile` as having lost names awaiting Sync recovery (persisted via `<uuid>.lost` when storage exists).
    func markLostNames(in profile: UUID) {
        profilesWithLostNames.insert(profile)
        let cleared = clearedByProfile[profile] ?? []
        let renamed = renamedByProfile[profile] ?? [:]
        guard let root = storageRoot else { return }
        TabTitleIO.queue.async { TabTitleFile.markLostNames(root: root, profile: profile, cleared: cleared, renamed: renamed) }
    }
    private var loadingProfiles: Set<UUID> = []
    private var dirtyProfiles: Set<UUID> = []
    /// Tracks profiles whose latest title-file write failed on `TabTitleIO.queue` so recovery markers stay until a retry succeeds.
    private let failedWrites = OSAllocatedUnfairLock<Set<UUID>>(initialState: [])
    private var saveWork: DispatchWorkItem?
    private var prunedFiles = false
    private var settingsObserver: NSObjectProtocol?

    // Counters and hooks (tests).
    private(set) var filesWritten = 0
    private(set) var staleDiscards = 0
    private(set) var rejectedAnswers = 0
    private(set) var automaticModelSkips = 0
    /// How long the automatic mode waits for titles to settle before asking the model.
    var automaticDebounce: TimeInterval = 1.0

    // Automatic mode.
    private struct AutoLoop {
        weak var tab: AnyObject?
        var loop: ObservationLoop
    }
    private var autoLoops: [UUID: AutoLoop] = [:]
    /// Tests: tabs the automatic mode watches (0 while it is off).
    var autoLoopCount: Int { autoLoops.count }
    private var lastTitle: [UUID: String] = [:]
    private var autoQueue: [UUID: String] = [:]
    private var autoTask: Task<Void, Never>?

    private init(workspace: Workspace) {
        self.workspace = workspace
        guard !workspace.isIncognito else { return }
        settingsObserver = NotificationCenter.default.addObserver(
            forName: AereSettings.didChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.syncAutomatic() }
        }
    }

    deinit {
        if let settingsObserver { NotificationCenter.default.removeObserver(settingsObserver) }
    }

    var storageRoot: URL? {
        guard let workspace, !workspace.isIncognito, workspace.store != nil else { return nil }
        return AereAppController.shared.launchOptions.protectedRoot
    }

    // MARK: Reading and writing one tab's title

    /// The saved override of an item (shown or not).
    func savedOverride(of id: UUID) -> TabTitleOverride? { stored[id]?.override }

    /// The name the person gave a tab, on screen or put away (nil: it shows its page's title).
    func name(of id: UUID) -> String? { stored[id].flatMap { $0.override.isName ? $0.override.title : nil } }

    /// Rename Tab…: `name` (cleaned already) stays whatever the page calls itself, until it is renamed again; nil gives the
    /// page's title back. A private window's is never saved.
    func setName(_ name: String?, of id: UUID) {
        guard let workspace, let item = workspace.items[id], item.kind == .tab, let tab = workspace.tab(for: item) else { return }
        let override = name.map(TabTitleOverride.name)
        tab.state.titleOverride = override
        var markerChanged = false
        if profilesWithLostNames.contains(item.profileID) {
            if let name {
                let clearedRemoved = clearedNamesWhileLost.remove(id) != nil
                clearedByProfile[item.profileID]?.remove(id)
                if clearedByProfile[item.profileID]?.isEmpty == true { clearedByProfile[item.profileID] = nil }
                let renamedChanged = renamedByProfile[item.profileID]?[id] != name
                renamedByProfile[item.profileID, default: [:]][id] = name
                markerChanged = clearedRemoved || renamedChanged
            } else {
                let clearedAdded = clearedNamesWhileLost.insert(id).inserted
                clearedByProfile[item.profileID, default: []].insert(id)
                let renamedRemoved = renamedByProfile[item.profileID]?.removeValue(forKey: id) != nil
                if renamedByProfile[item.profileID]?.isEmpty == true { renamedByProfile[item.profileID] = nil }
                markerChanged = clearedAdded || renamedRemoved
            }
            if markerChanged, let root = storageRoot {
                let cleared = clearedByProfile[item.profileID] ?? []
                let renamed = renamedByProfile[item.profileID] ?? [:]
                let profile = item.profileID
                TabTitleIO.queue.async { TabTitleFile.markLostNames(root: root, profile: profile, cleared: cleared, renamed: renamed) }
            }
        }
        guard stored[id]?.override != override || markerChanged else { return }
        if let old = stored[id], old.profileID != item.profileID { markDirty(old.profileID) }
        stored[id] = override.map { Stored(profileID: item.profileID, override: $0) }
        markDirty(item.profileID)
        NotificationCenter.default.post(name: Self.didSetNameNotification, object: self)
    }

    /// (Sync) The person named a tab, or gave it its page's title back.
    static let didSetNameNotification = Notification.Name("AereTabTitleCenterDidSetName")

    /// Sets (or, with nil, clears) the short title of a tab item: on its handle, in memory, and (debounced) on disk. A name
    /// the person gave is never touched.
    @discardableResult
    func set(_ id: UUID, to override: TabTitleOverride?) -> Bool {
        guard let workspace, !workspace.isIncognito, let item = workspace.items[id], item.kind == .tab,
              let tab = workspace.tab(for: item), name(of: id) == nil else { return false }
        if let override {
            guard !override.title.isEmpty, override.title != override.source else { return set(id, to: nil) }
            tab.state.titleOverride = override
            if stored[id]?.override != override {
                stored[id] = Stored(profileID: item.profileID, override: override)
                markDirty(item.profileID)
            }
        } else {
            tab.state.titleOverride = nil
            if let old = stored.removeValue(forKey: id) { markDirty(old.profileID) }
        }
        return true
    }

    /// Whether a tab shows its short title (the page's title is still the one it was made from) or its name.
    func isShowingOverride(_ tab: BrowserTabHandle) -> Bool {
        guard let override = tab.state.titleOverride else { return false }
        return override.isShown(over: tab.state.title)
    }

    // MARK: Sync (load, apply, prune)

    /// Called when a window opens and on every workspace change; cheap when nothing is saved.
    func sync() {
        guard let workspace else { return }
        if workspace.isIncognito {
            // Only the names, in memory: an unloaded tab's new handle gets its name again.
            for (id, entry) in stored {
                if let item = workspace.items[id], let tab = workspace.tab(for: item), tab.state.titleOverride == nil {
                    tab.state.titleOverride = entry.override
                }
            }
            return
        }
        loadMissingProfiles(workspace)
        if !workspace.items.isEmpty {
            var removed = false
            for (id, entry) in stored {
                guard let item = workspace.items[id], item.kind == .tab, let tab = workspace.tab(for: item) else {
                    // A name waits for its tab: it may be put away, or come back with Undo (`forgetLostNames`).
                    if entry.override.isName { continue }
                    stored[id] = nil
                    markDirty(entry.profileID)
                    removed = true
                    continue
                }
                var entry = entry
                if item.profileID != entry.profileID {
                    // The tab moved to another profile: its short title goes with it (and out of the old profile's file).
                    markDirty(entry.profileID)
                    entry.profileID = item.profileID
                    stored[id] = entry
                    markDirty(item.profileID)
                }
                let title = tab.state.title
                if tab.state.titleOverride == nil {
                    tab.state.titleOverride = entry.override
                } else if let current = tab.state.titleOverride, current != entry.override {
                    // Another writer changed it (a run in progress); `set` keeps the mirror, nothing to do here.
                    continue
                }
                // The page replaced its title for good (not mid-load, not asleep): the saved short title is obsolete.
                if !entry.override.isName, !title.isEmpty, title != entry.override.source, !tab.state.isHibernated, !tab.state.isLoading {
                    tab.state.titleOverride = nil
                    stored[id] = nil
                    markDirty(entry.profileID)
                    removed = true
                }
            }
            _ = removed
        }
        syncAutomatic()
    }

    /// A deleted profile's names and short titles go with it, its file too.
    func profileWasDeleted(_ profile: UUID) {
        stored = stored.filter { $0.value.profileID != profile }
        loadedProfiles.remove(profile)
        profilesWithLostNames.remove(profile)
        if let ids = clearedByProfile.removeValue(forKey: profile) {
            clearedNamesWhileLost.subtract(ids)
        }
        renamedByProfile.removeValue(forKey: profile)
        if let workspace {
            clearedNamesWhileLost = clearedNamesWhileLost.filter { workspace.items[$0]?.profileID != profile }
        }
        dirtyProfiles.remove(profile)
        guard let root = storageRoot else { return }
        TabTitleIO.queue.async { TabTitleFile.remove(root: root, profile: profile) }
    }

    private func loadMissingProfiles(_ workspace: Workspace) {
        guard let root = storageRoot else { return }
        let known = Set(workspace.profiles.map(\.id))
        for profile in known where !loadedProfiles.contains(profile) && !loadingProfiles.contains(profile) {
            loadingProfiles.insert(profile)
            TabTitleIO.queue.async { [weak self] in
                let lostState = TabTitleFile.loadLostState(root: root, profile: profile)
                let loaded = TabTitleFile.load(root: root, profile: profile)
                Task { @MainActor in self?.finishLoad(profile: profile, loaded, lostState: lostState) }
            }
        }
        // Files of profiles that no longer exist go away (one deleted just before a crash): once per launch.
        if !prunedFiles, !known.isEmpty {
            prunedFiles = true
            TabTitleIO.queue.async {
                for profile in TabTitleFile.profilesWithFiles(root: root) where !known.contains(profile) {
                    TabTitleFile.remove(root: root, profile: profile)
                }
            }
        }
    }

    private func finishLoad(profile: UUID, _ loaded: (entries: [UUID: TabTitleFile.Entry], isUnreadable: Bool),
                            lostState: (isLost: Bool, cleared: Set<UUID>, renamed: [UUID: String]) = (false, [], [:])) {
        let entries = loaded.entries
        loadingProfiles.remove(profile)
        // Freshness guard: an async load finishing after a synchronous flush load must never overwrite newer state
        // or reinsert a recovery flag that Sync already cleared.
        guard !loadedProfiles.contains(profile) else { return }
        if let workspace, workspace.profile(profile) == nil { return }  // deleted while its file was read
        loadedProfiles.insert(profile)
        if loaded.isUnreadable || lostState.isLost {
            profilesWithLostNames.insert(profile)
            if !lostState.cleared.isEmpty {
                clearedNamesWhileLost.formUnion(lostState.cleared)
                clearedByProfile[profile, default: []].formUnion(lostState.cleared)
            }
            if !lostState.renamed.isEmpty {
                renamedByProfile[profile, default: [:]].merge(lostState.renamed) { _, new in new }
            }
        }
        for (id, entry) in entries where stored[id] == nil {
            // A crash between persisting an explicit clear or replacement rename in `.lost` and flushing the title JSON
            // leaves the stale entry on disk: honor `.lost` so Sync never resurrects the replaced name.
            if lostState.isLost && (lostState.cleared.contains(id) || lostState.renamed[id] != nil) {
                dirtyProfiles.insert(profile)
                continue
            }
            // Another profile's tab id in this profile's file (damaged or edited): not ours to apply.
            if let item = workspace?.items[id], item.profileID != profile { continue }
            stored[id] = Stored(profileID: profile, override: TabTitleOverride(title: entry.title, source: entry.source,
                                                                                 isName: entry.named == true))
        }
        if lostState.isLost {
            for (id, name) in lostState.renamed where stored[id] == nil {
                if let item = workspace?.items[id], item.profileID != profile { continue }
                stored[id] = Stored(profileID: profile, override: TabTitleOverride.name(name))
                dirtyProfiles.insert(profile)
            }
        }
        sync()
        forgetLostNames(in: profile)
        // Titles set before the file was read are written now that they can be merged with it.
        if dirtyProfiles.contains(profile) { markDirty(profile) }
    }

    /// Once per launch, as the file is read: the names of tabs that are neither in the sidebar nor put away any more (closed,
    /// or the 30 days are over).
    private func forgetLostNames(in profile: UUID) {
        guard let workspace, let store = workspace.store, !workspace.items.isEmpty else { return }
        let missing = stored.filter { $0.value.profileID == profile && $0.value.override.isName && workspace.items[$0.key] == nil }.keys
        guard !missing.isEmpty else { return }
        Task { [weak self] in
            for id in missing where await store.archivedDate(id) == nil {
                guard let self, self.workspace?.items[id] == nil, self.name(of: id) != nil else { continue }
                self.stored[id] = nil
                self.markDirty(profile)
            }
        }
    }

    // MARK: Saving

    private func markDirty(_ profile: UUID) {
        dirtyProfiles.insert(profile)
        guard storageRoot != nil else { return }
        saveWork?.cancel()
        let work = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.writeDirty() } }
        saveWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: work)
    }

    private func entriesToWrite(for profile: UUID) -> [UUID: TabTitleFile.Entry] {
        var entries: [UUID: TabTitleFile.Entry] = [:]
        for (id, entry) in stored where entry.profileID == profile {
            entries[id] = TabTitleFile.Entry(title: entry.override.title, source: entry.override.source,
                                               named: entry.override.isName ? true : nil)
        }
        return entries
    }

    private func writeDirty() {
        saveWork = nil
        guard let root = storageRoot else { return }
        for profile in dirtyProfiles where loadedProfiles.contains(profile) {
            let entries = entriesToWrite(for: profile)
            filesWritten += 1
            TabTitleIO.queue.async { [weak self] in
                let ok = TabTitleFile.write(root: root, profile: profile, entries: entries)
                self?.failedWrites.withLock { failures in
                    if ok { failures.remove(profile) } else { failures.insert(profile) }
                }
                if !ok {
                    Task { @MainActor in self?.dirtyProfiles.insert(profile) }
                }
            }
            dirtyProfiles.remove(profile)
        }
    }

    /// Synchronously writes `targets` (when loaded and dirty) on `TabTitleIO.queue` and returns any profiles whose write failed.
    @discardableResult
    private func flushProfiles(_ targets: Set<UUID>) -> Set<UUID> {
        guard let root = storageRoot else { return [] }
        // Drain in-flight async writes first so any failure is folded back into `dirtyProfiles` before we judge durability.
        TabTitleIO.queue.sync {}
        let asyncFailed = failedWrites.withLock { $0.intersection(targets) }
        if !asyncFailed.isEmpty { dirtyProfiles.formUnion(asyncFailed) }
        for profile in targets where dirtyProfiles.contains(profile) && !loadedProfiles.contains(profile) {
            let (lostState, loaded) = TabTitleIO.queue.sync {
                (TabTitleFile.loadLostState(root: root, profile: profile), TabTitleFile.load(root: root, profile: profile))
            }
            finishLoad(profile: profile, loaded, lostState: lostState)
        }
        var failed = Set<UUID>()
        for profile in targets where loadedProfiles.contains(profile) && dirtyProfiles.contains(profile) {
            let entries = entriesToWrite(for: profile)
            filesWritten += 1
            let ok = TabTitleIO.queue.sync { TabTitleFile.write(root: root, profile: profile, entries: entries) }
            failedWrites.withLock { failures in
                if ok { failures.remove(profile) } else { failures.insert(profile) }
            }
            if ok {
                dirtyProfiles.remove(profile)
            } else {
                failed.insert(profile)
            }
        }
        return failed
    }

    /// Writes what is pending now and waits for the queue (a window closing, a session ending).
    @discardableResult
    func flush() -> Bool {
        saveWork?.cancel()
        saveWork = nil
        let failed = flushProfiles(dirtyProfiles)
        return failed.isEmpty
    }

    // MARK: The model

    /// Asks the model about `jobs` in batches of `TabTitleTidier.maxTabsPerCall` and calls `apply` for every VALID answer
    /// (see `TabTitleTidier.accepts`). Returns the failure that ended the run early (nil when every batch was answered).
    func runModel(jobs: [TitleJob], feature: AIFeature, kind: AIWorkKind, priority: AIPriority, deadline: Date?,
                  apply: (TitleJob, String) -> Void) async -> AIFailure? {
        let service = AereAppController.shared.aiService
        let isIncognito = workspace?.isIncognito ?? true
        var start = 0
        while start < jobs.count {
            if Task.isCancelled { return .cancelled }
            let batch = Array(jobs[start..<min(jobs.count, start + TabTitleTidier.maxTabsPerCall)])
            start += batch.count
            let tokens = batch.indices.map { "t\($0)" }
            let lines = batch.indices.map { TabTitlePrompt.line(id: tokens[$0], title: batch[$0].afterRules, host: batch[$0].host) }
            let schema: GenerationSchema
            do { schema = try TabTitlePrompt.schema(ids: tokens) } catch { return .failed("schema") }
            let request = AIRequest(feature: feature, task: .tidyTitles,
                                    prompt: AIPrompt(TabTitlePrompt.trusted,
                                                     untrusted: [AIUntrustedBlock(label: "tabs", text: lines.joined(separator: "\n"))]),
                                    priority: priority, kind: kind, isIncognito: isIncognito, deadline: deadline)
            let content: GeneratedContent
            do {
                content = try await service.generate(request, schema: schema)
            } catch let failure as AIFailure {
                return failure
            } catch is CancellationError {
                return .cancelled
            } catch {
                return .failed("error")
            }
            guard let answers = TabTitlePrompt.decode(json: content.jsonString, ids: Set(tokens)) else {
                rejectedAnswers += batch.count
                return .malformedOutput
            }
            for (index, job) in batch.enumerated() {
                guard let answer = answers[tokens[index]],
                      let title = TabTitleTidier.accepts(answer, original: job.source, afterRules: job.afterRules, host: job.host) else {
                    rejectedAnswers += 1
                    continue
                }
                apply(job, title)
            }
        }
        return nil
    }

    /// Sets a model answer unless the tab changed meanwhile (closed, or its page title is no longer `job.source`).
    @discardableResult
    func applyModelAnswer(_ job: TitleJob, title: String) -> Bool {
        guard let workspace, let item = workspace.items[job.id], item.kind == .tab, let tab = item.tab,
              tab.state.title == job.source else {
            staleDiscards += 1
            return false
        }
        return set(job.id, to: TabTitleOverride(title: title, source: job.source))
    }

    // MARK: Automatic mode

    var automaticIsOn: Bool {
        guard let workspace, !workspace.isIncognito else { return false }
        let settings = AereSettings.shared
        return settings.aiFeatureEnabled(.tidyTitles) && settings.aiFeatureSwitch(.tidyTitlesAutomatic)
    }

    /// Wires one observation per tab while the automatic mode is on; drops them when it is off.
    func syncAutomatic() {
        guard let workspace else { return }
        guard automaticIsOn else {
            if !autoLoops.isEmpty { cancelAutomatic() }
            return
        }
        // Identity, not an address: a handle made after the old one was freed can share its address.
        for (id, entry) in autoLoops where entry.tab == nil || workspace.items[id]?.tab.map({ $0 as AnyObject }) !== entry.tab {
            entry.loop.cancel()
            autoLoops[id] = nil
            lastTitle[id] = nil
        }
        for item in workspace.items.values where item.kind == .tab {
            guard let tab = item.tab, autoLoops[item.id] == nil else { continue }
            let id = item.id
            lastTitle[id] = tab.state.title
            let loop = ObservationLoop { [weak self, weak tab] in
                guard let self, let tab else { return }
                let title = tab.state.title
                let hibernated = tab.state.isHibernated
                self.automaticTitleObserved(id, title: title, hibernated: hibernated)
            }
            autoLoops[id] = AutoLoop(tab: tab as AnyObject, loop: loop)
        }
    }

    private func cancelAutomatic() {
        for entry in autoLoops.values { entry.loop.cancel() }
        autoLoops.removeAll()
        lastTitle.removeAll()
        autoQueue.removeAll()
        autoTask?.cancel()
        autoTask = nil
    }

    private func automaticTitleObserved(_ id: UUID, title: String, hibernated: Bool) {
        guard lastTitle[id] != title else { return }
        lastTitle[id] = title
        guard automaticIsOn, !title.isEmpty, !hibernated, let workspace, let item = workspace.items[id], item.kind == .tab,
              let tab = item.tab, name(of: id) == nil else { return }
        guard let scheme = (tab.state.url ?? item.url)?.scheme?.lowercased(), scheme != "about" else { return }
        let host = (tab.state.url ?? item.url)?.host()
        let afterRules = TabTitleTidier.rules(title: title, host: host)
        if afterRules != title, afterRules != tab.state.titleOverride?.title {
            set(id, to: TabTitleOverride(title: afterRules, source: title))
        }
        if TabTitleTidier.needsModel(afterRules) {
            autoQueue[id] = title
            autoTask?.cancel()
            autoTask = Task { [weak self] in
                guard let seconds = self?.automaticDebounce else { return }
                try? await Task.sleep(for: .seconds(seconds))
                guard !Task.isCancelled else { return }
                await self?.runAutomaticModel()
            }
        }
    }

    private func runAutomaticModel() async {
        guard let workspace else { return }
        let queued = autoQueue
        autoQueue.removeAll()
        var jobs: [TitleJob] = []
        for (id, source) in queued {
            guard let item = workspace.items[id], let tab = item.tab, tab.state.title == source else { continue }
            let host = (tab.state.url ?? item.url)?.host()
            jobs.append(TitleJob(id: id, source: source, host: host, afterRules: TabTitleTidier.rules(title: source, host: host)))
        }
        guard !jobs.isEmpty else { return }
        let service = AereAppController.shared.aiService
        // The battery rule, Low Power Mode, thermal state, availability, the switches: any refusal means rules only.
        if service.refusal(for: .tidyTitlesAutomatic, kind: .automatic, isIncognito: workspace.isIncognito) != nil {
            automaticModelSkips += 1
            return
        }
        _ = await runModel(jobs: jobs, feature: .tidyTitlesAutomatic, kind: .automatic, priority: .automatic,
                           deadline: Date().addingTimeInterval(60)) { job, title in
            self.applyModelAnswer(job, title: title)
        }
    }
}
