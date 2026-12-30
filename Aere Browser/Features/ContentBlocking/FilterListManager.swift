//
//  FilterListManager.swift
//  Aere Browser
//
//  (M9) EasyList and EasyPrivacy. Nothing is downloaded while "Use EasyList & EasyPrivacy" is off. The lists are fetched at runtime from
//  easylist.to — Aere never bundles or redistributes them — with an ephemeral, cookie-less session, kept as text
//  under `<storage root>/FilterLists/`, converted to WebKit rules off the main actor (FilterListConverter) and
//  handed to WebContentServices, which compiles them through the content-rule hash cache and swaps them in only
//  once every shard has compiled (the previous rules stay active until then, and if anything fails).
//
//  Updates: a list is fetched again when it is older than `updateInterval` (a week), checked hourly, with
//  `If-None-Match` / `If-Modified-Since`; a 304 just records the check. Switching the lists off deletes the files.
//
//  The lists, their files and the plan cache are in FilterListSources.swift, which the iPhone app uses too.
//
//  Under the XCTest host the sources must come from `--blocklist-urls=` (fixture URLs); without it nothing is
//  ever fetched, so tests can't reach the internet.
//

import Foundation
import WebKit

@MainActor
final class FilterListManager {
    /// (2026-12-08) Per-tab blocked-load counts (WebKit's private rule-list action callback), shown in the card.
    let blockedCounter = BlockedContentCounter()

    enum Phase: String, Equatable {
        case off, downloading, converting, compiling, ready, failed
    }

    let sources: [Source]
    let updateInterval: TimeInterval
    let directory: URL
    private weak var settings: ContentBlockingSettings?
    private(set) var isEnabled = false
    private(set) var phase: Phase = .off
    private(set) var states: [String: ListState] = [:]
    /// The converted rules of all lists (nil when off or nothing downloaded yet).
    private(set) var plan: FilterListConverter.ShardPlan? { didSet { fileSiteRules() } }
    /// (Page speed) `plan`'s page rules filed by site, once built; nil while it is being built (every rule is tested then).
    private(set) var siteRules: SiteRules?
    private var siteRulesBuild = 0
    /// Bumped whenever `plan` changes.
    private(set) var planVersion = 0
    /// (Fix round 2026-12-08) `plan` came from the on-disk plan cache (shard hashes + advanced rules, no shard text) so
    /// the compiled shards are active within milliseconds of launch instead of after re-converting every list.
    private(set) var planIsCachePlaceholder = false
    private var placeholderVersion = 0
    private var placeholderFailed = false
    /// The newest plan version WebContentServices reported compiled without error (a placeholder is `.ready` only after this).
    private var compiledPlanVersion = 0
    /// (Tests) Cached plans installed at launch / that WebKit couldn't find compiled shards for.
    private(set) var cachedPlansInstalled = 0
    private(set) var cachedPlansRejected = 0
    private var outputs: [String: FilterListConverter.Output] = [:]
    private var timer: Timer?
    private var updateTask: Task<Void, Never>?
    private var pendingCheck = false
    /// Monotonic generation bumped on every enable/disable/reload/shutdown so stale async tasks cannot overwrite newer state.
    private var reloadGeneration = 0
    /// Redirect-loop guard for `$removeparam` per tab (`tab.id`).
    private var recentCleanedNavigations: [UUID: (raw: URL, cleaned: URL, count: Int, at: Date)] = [:]
    /// (Tests) Completed network checks, and conversions run.
    private(set) var checkCount = 0
    private(set) var conversionCount = 0
    /// Seconds the last conversion took (off the main actor).
    private(set) var lastConversionSeconds: Double = 0

    /// The plan changed (WebContentServices recompiles); status changed (the card refreshes).
    var onPlanChanged: (() -> Void)?
    var onStatusChanged: (() -> Void)?
    /// (Page speed) A placeholder plan was replaced by the converted one: open pages get the shards its domains call for.
    var onSiteHidingDomainsChanged: (() -> Void)?

    init(sources: [Source], updateInterval: TimeInterval, directory: URL, settings: ContentBlockingSettings? = nil) {
        self.sources = sources
        self.updateInterval = updateInterval
        self.directory = directory
        self.settings = settings ?? AereAppController.shared.workspace?.contentBlocking
        self.settings?.onFilterListConfigChange = { [weak self] in
            self?.reloadConfiguredSources()
        }
    }

    var allSources: [Source] {
        let custom = (settings?.customFilterListURLs ?? []).compactMap { raw -> Source? in
            guard let url = URL(string: raw), Self.isAllowedURL(url) else { return nil }
            let name = url.lastPathComponent.isEmpty || url.lastPathComponent == "/"
                ? (url.host ?? url.absoluteString)
                : url.lastPathComponent
            return Source(name: name, url: url, isCustom: true)
        }
        return sources + custom
    }

    /// Generic element hiding is compiled (off by default in the app; `ContentBlockingSettings.genericHidingKey`).
    var genericHidingEnabled: Bool { settings?.genericHidingEnabled ?? false }

    var activeSources: [Source] {
        allSources.filter { settings?.isSourceEnabled($0) ?? $0.enabledByDefault }
    }

    var activeLoadedSourceCount: Int {
        activeSources.filter { outputs[$0.url.absoluteString] != nil }.count
    }

    func effectiveUpdateInterval(for source: Source) -> TimeInterval {
        // A shortened interval (tests) applies to every list.
        updateInterval < Self.defaultUpdateInterval ? updateInterval : source.updateInterval ?? updateInterval
    }

    func isSourceDueForUpdate(_ source: Source, now: Date = Date()) -> Bool {
        let key = source.url.absoluteString
        guard let fetched = states[key]?.fetchedAt, outputs[key] != nil else { return true }
        return now.timeIntervalSince(fetched) >= effectiveUpdateInterval(for: source)
    }

    // MARK: Status

    /// Last-updated time of the oldest active list (what the card shows).
    var lastUpdated: Date? {
        let active = activeSources
        guard !active.isEmpty else { return nil }
        let dates = active.compactMap { states[$0.url.absoluteString]?.fetchedAt }
        return dates.count == active.count ? dates.min() : nil
    }

    var errors: [String] {
        activeSources.compactMap { source in states[source.url.absoluteString]?.error.map { "\(source.name): \($0)" } }
    }

    // MARK: On / off

    func setEnabled(_ enabled: Bool) {
        guard enabled != isEnabled else { return }
        isEnabled = enabled
        reloadGeneration += 1
        if enabled {
            let active = activeSources
            phase = allSources.isEmpty ? .failed : (active.isEmpty ? .ready : .converting)
            loadFromDisk()
            rescheduleTimer()
        } else {
            stopWork()
            pendingCheck = false
            outputs.removeAll()
            states.removeAll()
            plan = nil
            planVersion += 1
            phase = .off
            try? FileManager.default.removeItem(at: directory)
            onPlanChanged?()
        }
        onStatusChanged?()
    }

    private func rescheduleTimer() {
        timer?.invalidate()
        timer = nil
        guard isEnabled else { return }
        let shortest = activeSources.map(effectiveUpdateInterval(for:)).min() ?? updateInterval
        let interval = min(3600, max(1, shortest / 2))
        timer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.checkForUpdates() }
        }
    }

    func shutDown() {
        reloadGeneration += 1
        stopWork()
    }

    private func stopWork() {
        timer?.invalidate()
        timer = nil
        updateTask?.cancel()
        updateTask = nil
        recentCleanedNavigations.removeAll()
    }

    /// Whether async work started in `generation` may still write (on, not cancelled, nothing newer started).
    private func isCurrent(_ generation: Int) -> Bool {
        isEnabled && !Task.isCancelled && reloadGeneration == generation
    }

    /// After the lists in memory changed: a new plan, then the network check.
    private func rebuildPlanThenCheck(generation: Int) async {
        updateTask = nil
        let hasPendingFetch = activeSources.contains { isSourceDueForUpdate($0) }
        await rebuildPlan(generation: generation, hasPendingFetch: hasPendingFetch)
        guard isCurrent(generation) else { return }
        checkForUpdates()
    }

    /// Reads the lists already downloaded (off the main actor), then checks for updates.
    private func loadFromDisk() {
        let directory = directory
        let all = allSources
        let active = activeSources
        let genericHiding = genericHidingEnabled
        let generation = reloadGeneration
        updateTask = Task { [weak self] in
            // The plan cache first: a plan whose lists haven't changed since it was built is active at once.
            let cached = await Task.detached(priority: .userInitiated) {
                Self.readPlanCache(directory: directory, active: active, genericHiding: genericHiding)
            }.value
            if let cached, let self, self.isCurrent(generation), self.plan == nil {
                self.installCachedPlan(cached)
            }
            let loaded = await Task.detached(priority: .utility) { () -> ([String: ListState], [String: FilterListConverter.Output], Double) in
                let states = Self.readState(in: directory)
                let start = Date()
                let outputs = Self.convertStored(active, states: states, directory: directory)
                return (states, outputs, Date().timeIntervalSince(start))
            }.value
            guard let self, self.isCurrent(generation) else { return }
            let validKeys = Set(all.map(\.url.absoluteString))
            self.states = loaded.0.filter { validKeys.contains($0.key) }
            self.outputs = loaded.1
            if !loaded.1.isEmpty { self.lastConversionSeconds = loaded.2 }
            await self.rebuildPlanThenCheck(generation: generation)
        }
    }

    /// Reacts to per-list toggles or custom subscription URL additions/removals.
    func reloadConfiguredSources() {
        reloadGeneration += 1
        let generation = reloadGeneration
        updateTask?.cancel()
        updateTask = nil
        pendingCheck = false

        let all = allSources
        let active = activeSources
        let validKeys = Set(all.map(\.url.absoluteString))
        let activeKeys = Set(active.map(\.url.absoluteString))
        let validFiles = Set(all.map { Self.textURL(for: $0, in: directory).lastPathComponent })
        let directory = directory

        states = states.filter { validKeys.contains($0.key) }
        outputs = outputs.filter { activeKeys.contains($0.key) }

        Self.pruneRemovedFiles(in: directory, keepingFilenames: validFiles, states: states)

        guard isEnabled else {
            onStatusChanged?()
            return
        }

        // Transition out of .ready synchronously before the async reload task runs so callers never observe a stale ready state.
        phase = (!active.isEmpty || plan != nil) ? .converting : .ready
        onStatusChanged?()

        rescheduleTimer()
        let missingFromMemory = active.filter { outputs[$0.url.absoluteString] == nil }
        let knownStates = states
        updateTask = Task { [weak self] in
            var loaded: [String: FilterListConverter.Output] = [:]
            if !missingFromMemory.isEmpty {
                loaded = await Task.detached(priority: .utility) {
                    Self.convertStored(missingFromMemory, states: knownStates, directory: directory)
                }.value
            }
            guard let self, self.isCurrent(generation) else { return }
            for (key, output) in loaded where activeKeys.contains(key) {
                self.outputs[key] = output
            }
            await self.rebuildPlanThenCheck(generation: generation)
        }
    }

    /// The stored text of `sources` converted (off the main actor; lists never downloaded or unreadable are left out).
    nonisolated static func convertStored(_ sources: [Source], states: [String: ListState],
                                          directory: URL) -> [String: FilterListConverter.Output] {
        var outputs: [String: FilterListConverter.Output] = [:]
        for source in sources {
            let key = source.url.absoluteString
            guard states[key]?.fetchedAt != nil,
                  let data = try? Data(contentsOf: textURL(for: source, in: directory)),
                  let text = validatedText(data).text else { continue }
            outputs[key] = FilterListConverter.convert(text, trusted: !source.isCustom)
        }
        return outputs
    }

    // MARK: Updates

    /// Fetches every active list that's missing or older than its effective update interval (all of them when `force`).
    func checkForUpdates(force: Bool = false) {
        let active = activeSources
        guard isEnabled, !active.isEmpty else { return }
        guard updateTask == nil else {
            if force { pendingCheck = true }
            return
        }
        let now = Date()
        let due = active.filter { force || isSourceDueForUpdate($0, now: now) }
        guard !due.isEmpty else { return }
        phase = .downloading
        onStatusChanged?()
        let directory = directory
        let known = states
        let generation = reloadGeneration
        updateTask = Task { [weak self] in
            var changed = false
            for source in due {
                let key = source.url.absoluteString
                var state = known[key] ?? ListState(url: key)
                let hasText = self?.outputs[key] != nil
                let result = await Task.detached(priority: .utility) {
                    await Self.fetch(source.url, etag: hasText ? state.etag : nil,
                                     lastModified: hasText ? state.lastModified : nil)
                }.value
                guard let self, self.isCurrent(generation) else { return }
                self.checkCount += 1
                state.checkedAt = Date()
                switch result {
                case .notModified:
                    state.error = nil
                case .failure(let reason):
                    state.error = reason
                case .success(let data, let etag, let lastModified):
                    self.phase = .converting
                    self.onStatusChanged?()
                    let converted = await Task.detached(priority: .utility) { () -> (FilterListConverter.Output?, String?, Double) in
                        let validated = Self.validatedText(data)
                        guard let text = validated.text else { return (nil, validated.error, 0) }
                        let start = Date()
                        let output = FilterListConverter.convert(text, trusted: !source.isCustom)
                        guard output.converted > 0 else { return (nil, "no filters", 0) }
                        do {
                            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                            try data.write(to: Self.textURL(for: source, in: directory), options: .atomic)
                        } catch {
                            return (nil, "couldn't save", 0)
                        }
                        return (output, nil, Date().timeIntervalSince(start))
                    }.value
                    guard self.isCurrent(generation) else { return }
                    if let output = converted.0 {
                        self.conversionCount += 1
                        self.lastConversionSeconds = converted.2
                        self.outputs[key] = output
                        state.etag = etag
                        state.lastModified = lastModified
                        state.fetchedAt = Date()
                        state.filters = output.converted
                        state.skipped = output.skippedTotal
                        state.error = nil
                        changed = true
                    } else {
                        state.error = converted.1 ?? "rejected"
                    }
                }
                self.states[key] = state
            }
            guard let self, self.isCurrent(generation) else { return }
            let snapshot = self.states
            await Task.detached(priority: .utility) { Self.writeState(snapshot, in: directory) }.value
            guard self.isCurrent(generation) else { return }
            self.updateTask = nil
            if changed {
                await self.rebuildPlan(generation: generation, hasPendingFetch: self.pendingCheck)
                guard self.isCurrent(generation) else { return }
            } else {
                self.phase = self.plan == nil && !self.activeSources.isEmpty ? .failed : .ready
                self.onStatusChanged?()
            }
            if self.pendingCheck {
                self.pendingCheck = false
                self.checkForUpdates(force: true)
            }
        }
    }

    /// Merges the active converted lists into shards (off the main actor) and tells the services.
    private func rebuildPlan(generation: Int? = nil, hasPendingFetch: Bool = false) async {
        let active = activeSources
        let lists = active.compactMap { outputs[$0.url.absoluteString] }
        guard !lists.isEmpty else {
            let hadPlan = plan != nil
            if hadPlan {
                plan = nil
                planVersion += 1
                phase = (active.isEmpty || !hasPendingFetch) ? .compiling : .downloading
                onStatusChanged?()
                onPlanChanged?()
            } else {
                phase = active.isEmpty ? .ready : (hasPendingFetch ? .downloading : .failed)
                onStatusChanged?()
            }
            return
        }
        let genericHiding = genericHidingEnabled
        let newPlan = await Task.detached(priority: .utility) {
            FilterListConverter.plan(FilterListConverter.merge(lists), genericHiding: genericHiding)
        }.value
        guard isEnabled, !Task.isCancelled, (generation == nil || reloadGeneration == generation) else { return }
        if planIsCachePlaceholder, !placeholderFailed, let old = plan, Self.sameRules(old, newPlan) {
            // The cached plan was right: keep its version (its shards are compiled or compiling), now with the shard text.
            plan = newPlan
            planIsCachePlaceholder = false
            // (Page speed) The converted plan's own site-hiding domains apply from here (the cached ones, normally the same).
            onSiteHidingDomainsChanged?()
            // Its compile may still be in flight: `didCompile` makes it .ready.
            phase = hasPendingFetch ? .downloading : (compiledPlanVersion == planVersion ? .ready : .compiling)
            onStatusChanged?()
        } else if newPlan != plan {
            // New rules: patterns kept for the old lists would only fill the cache (it never evicts).
            FilterRegexCache.reset()
            plan = newPlan
            planIsCachePlaceholder = false
            planVersion += 1
            phase = .compiling
            writePlanCache(newPlan)
            onStatusChanged?()
            onPlanChanged?()
        } else {
            // (A list that came again with the same rules has another date, which the cache goes by.)
            writePlanCache(newPlan)
            phase = hasPendingFetch ? .downloading : .ready
            onStatusChanged?()
        }
    }

    /// WebContentServices: the plan's rules are compiled and active (or failed to compile).
    func didCompile(planVersion version: Int, error: String?) {
        if error != nil, version == placeholderVersion, isEnabled {
            // The cached plan's shards weren't there (or WebKit refused them): the full conversion replaces it.
            cachedPlansRejected += 1
            placeholderFailed = true
            if !planIsCachePlaceholder, version == planVersion, plan != nil {
                // The conversion already finished with the same version number: compile the real shards now.
                planVersion += 1
                onPlanChanged?()
                return
            }
        }
        guard version == planVersion, isEnabled else { return }
        if error == nil { compiledPlanVersion = version }
        if error != nil {
            phase = .failed
        } else if updateTask != nil || pendingCheck {
            // Keep .downloading/.converting while a fetch task is still active.
        } else {
            phase = .ready
        }
        onStatusChanged?()
    }

    // MARK: Plan cache

    private func installCachedPlan(_ cache: PlanCache) {
        plan = cache.placeholderPlan
        planIsCachePlaceholder = true
        placeholderFailed = false
        planVersion += 1
        placeholderVersion = planVersion
        cachedPlansInstalled += 1
        phase = .compiling
        onStatusChanged?()
        onPlanChanged?()
    }

    private func writePlanCache(_ plan: FilterListConverter.ShardPlan) {
        let directory = directory
        let active = activeSources
        let states = states
        let genericHiding = genericHidingEnabled
        Task.detached(priority: .utility) {
            guard let key = Self.planCacheKey(active: active, states: states, directory: directory,
                                              genericHiding: genericHiding) else { return }
            guard let data = try? JSONEncoder().encode(PlanCache(key: key, plan: plan)) else { return }
            try? data.write(to: Self.planCacheURL(in: directory), options: .atomic)
        }
    }

    // MARK: Per navigation (WebContentServices: instant site toggles, `$removeparam`, scriptlets)

    private func isSiteBlockingEnabled(for tab: WebKitTab, url: URL?) -> Bool {
        guard !tab.profile.isIncognito else { return true }
        let workspace = (tab.host as? Workspace) ?? AereAppController.shared.workspace
        guard let workspace else { return true }
        guard workspace.contentBlocking.isEnabled(inSpace: tab.spaceID) else { return false }
        guard let url, let origin = Workspace.origin(of: url) else { return true }
        return workspace.isContentBlockingEnabled(origin: origin, profileID: tab.profile.id)
    }

    func cleanedNavigationURL(for url: URL, in tab: WebKitTab) -> URL? {
        guard isEnabled, let plan, !plan.removeParamRules.isEmpty else { return nil }
        guard isSiteBlockingEnabled(for: tab, url: url) else {
            recentCleanedNavigations.removeValue(forKey: tab.id)
            return nil
        }
        guard !plan.documentExceptions(matching: url, filed: siteRules).contains(where: \.disablesDocument),
              let cleaned = RemoveParamEngine.clean(url: url, rules: plan.removeParamRules) else { return nil }
        let now = Date()
        if let prev = recentCleanedNavigations[tab.id], prev.raw == url, now.timeIntervalSince(prev.at) < 2.0 {
            if prev.count >= 2 { return nil }
            recentCleanedNavigations[tab.id] = (raw: url, cleaned: cleaned, count: prev.count + 1, at: now)
        } else {
            if recentCleanedNavigations.count > 64 {
                recentCleanedNavigations = recentCleanedNavigations.filter { now.timeIntervalSince($0.value.at) < 2.0 }
            }
            recentCleanedNavigations[tab.id] = (raw: url, cleaned: cleaned, count: 1, at: now)
        }
        if !tab.profile.isIncognito { AereMoveLog.note(.links) }
        return cleaned
    }

    /// The rule lists a page at `topURL` gets: none when blocking is off for its site, else the base list and the filter
    /// shards (no recompile when a site is switched). (Page speed) `filterShardHashes` (the plan hashes of
    /// `filterShards`, same order) lets a site-specific hiding shard stay off a page none of its sites can match
    /// (`skipped`); without them every shard is attached.
    func blockingLists(for tab: WebKitTab, topURL: URL?, baseList: WKContentRuleList, filterShards: [WKContentRuleList],
                       filterShardHashes: [String] = []) -> (lists: [WKContentRuleList], skipped: Set<String>) {
        guard isSiteBlockingEnabled(for: tab, url: topURL) else { return ([], []) }
        var lists = [baseList]
        let skipped = skippedSiteHidingShards(filterShardHashes, topURL: topURL)
        for (index, shard) in filterShards.enumerated() {
            if index < filterShardHashes.count, skipped.contains(filterShardHashes[index]) { continue }
            lists.append(shard)
        }
        return (lists, skipped)
    }

    /// (Page speed) The shards among `hashes` that hold only site-specific hiding rules (`ShardPlan.siteHidingDomains`)
    /// none of which can apply on the page at `topURL`. Empty when that can't be told (an unusual address):
    /// then every shard is attached.
    func skippedSiteHidingShards(_ hashes: [String], topURL: URL?) -> Set<String> {
        plan?.skippedSiteHidingShards(hashes, topURL: topURL) ?? []
    }

    /// Files the new plan's page rules by site, off the main thread (a few milliseconds for ~11,000 rules).
    private func fileSiteRules() {
        siteRules = nil
        siteRulesBuild += 1
        guard let plan else { return }
        let build = siteRulesBuild
        Task { [weak self] in
            let filed = await Task.detached(priority: .userInitiated) { SiteRules(plan) }.value
            guard let self, self.siteRulesBuild == build else { return }
            self.siteRules = filed
        }
    }

    func userScripts(for tab: WebKitTab, url: URL?) -> [WKUserScript] {
        guard isEnabled, let plan, let url, isSiteBlockingEnabled(for: tab, url: url) else { return [] }
        return plan.userScripts(for: url, filed: siteRules)
    }
}
