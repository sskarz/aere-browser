//
//  FilterListManager.swift
//  Aere Browser
//
//  (M9) EasyList and EasyPrivacy, opt-in. Nothing is downloaded until the user switches "Use EasyList &
//  EasyPrivacy" on (content-blocking card, Settings, or onboarding). The lists are fetched at runtime from
//  easylist.to — Aere never bundles or redistributes them — with an ephemeral, cookie-less session, kept as text
//  under `<storage root>/FilterLists/`, converted to WebKit rules off the main actor (FilterListConverter) and
//  handed to WebContentServices, which compiles them through the content-rule hash cache and swaps them in only
//  once every shard has compiled (the previous rules stay active until then, and if anything fails).
//
//  Updates: a list is fetched again when it is older than `updateInterval` (a week), checked hourly, with
//  `If-None-Match` / `If-Modified-Since`; a 304 just records the check. Switching the lists off deletes the files.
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

    nonisolated struct Source: Sendable, Equatable {
        var id: String
        var name: String
        var url: URL
        var updateInterval: TimeInterval?
        var enabledByDefault: Bool
        var isCustom: Bool

        init(id: String? = nil, name: String, url: URL, updateInterval: TimeInterval? = nil,
             enabledByDefault: Bool = true, isCustom: Bool = false) {
            self.id = id ?? url.absoluteString
            self.name = name
            self.url = url
            self.updateInterval = updateInterval
            self.enabledByDefault = enabledByDefault
            self.isCustom = isCustom
        }
    }

    nonisolated static let defaultSources = [
        Source(id: "ublock-filters", name: "uBlock filters",
               url: URL(string: "https://ublockorigin.github.io/uAssetsCDN/filters/filters.min.txt")!),
        Source(id: "ublock-quick-fixes", name: "uBlock Quick Fixes",
               url: URL(string: "https://ublockorigin.github.io/uAssetsCDN/filters/quick-fixes.min.txt")!,
               updateInterval: 24 * 60 * 60),
        Source(id: "easylist", name: "EasyList", url: URL(string: "https://easylist.to/easylist/easylist.txt")!),
        Source(id: "easyprivacy", name: "EasyPrivacy", url: URL(string: "https://easylist.to/easylist/easyprivacy.txt")!),
        Source(id: "peter-lowe", name: "Peter Lowe's List",
               url: URL(string: "https://pgl.yoyo.org/adservers/serverlist.php?hostformat=adblockplus&showintro=1&mimetype=plaintext")!),
        Source(id: "adguard-base", name: "AdGuard Base",
               url: URL(string: "https://filters.adtidy.org/extension/safari/filters/2_optimized.txt")!,
               enabledByDefault: false),
        Source(id: "fanboy-annoyances", name: "Fanboy Annoyances",
               url: URL(string: "https://secure.fanboy.co.nz/fanboy-annoyance.txt")!, enabledByDefault: false),
    ]
    nonisolated static let defaultUpdateInterval: TimeInterval = 7 * 24 * 60 * 60
    /// Largest list accepted (EasyList is ~1.5 MB).
    nonisolated static let maxBytes = 24 * 1024 * 1024
    nonisolated static let maxLines = 400_000

    /// What's known about one list (persisted in `state.json`).
    nonisolated struct ListState: Codable, Equatable, Sendable {
        var url: String
        var etag: String?
        var lastModified: String?
        /// When the text on disk was downloaded (200).
        var fetchedAt: Date?
        /// When the server was last asked (200 or 304).
        var checkedAt: Date?
        var filters = 0
        var skipped = 0
        var error: String?
    }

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

    /// The stored text of `sources` converted (off the main actor; lists never downloaded or unreadable are left out).
    nonisolated private static func convertStored(_ sources: [Source], states: [String: ListState],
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

    /// What survives a launch: shard hashes (the compiled shards live in WebKit's rule store under them) and the advanced
    /// rules, keyed by the lists they were built from.
    nonisolated struct PlanCache: Codable, Sendable {
        var key: String
        var hashes: [String]
        var filters: Int
        var skipped: Int
        var scriptlets: [ScriptletRule]
        var extendedCss: [ExtendedCssRule]
        var documentExceptions: [FilterListConverter.AdvancedExceptionRule]
        var removeParamRules: [RemoveParamRule]
        /// (Page speed) `ShardPlan.siteHidingDomains`: known from the first page after a launch, not only once every list
        /// has been converted again.
        var siteHidingDomains: [String: Set<String>]

        init(key: String, plan: FilterListConverter.ShardPlan) {
            self.key = key
            hashes = plan.hashes
            filters = plan.filters
            skipped = plan.skipped
            scriptlets = plan.scriptlets
            extendedCss = plan.extendedCss
            documentExceptions = plan.documentExceptions
            removeParamRules = plan.removeParamRules
            siteHidingDomains = plan.siteHidingDomains
        }

        /// The plan this cache stands for, without the shards' text (it is in WebKit's store under the hashes).
        var placeholderPlan: FilterListConverter.ShardPlan {
            FilterListConverter.ShardPlan(
                shards: Array(repeating: [], count: hashes.count), hashes: hashes,
                filters: filters, skipped: skipped, scriptlets: scriptlets,
                extendedCss: extendedCss, documentExceptions: documentExceptions,
                removeParamRules: removeParamRules, siteHidingDomains: siteHidingDomains)
        }
    }

    /// Bump when the converter, shard cutting or any rule type changes meaning.
    /// 3: top-level allowance in network shards (#1761); 4: custom lists untrusted; 5: the site-hiding shards' domains.
    nonisolated static let planCacheFormat = 5

    nonisolated static func planCacheURL(in directory: URL) -> URL {
        directory.appendingPathComponent("plan-cache.json", isDirectory: false)
    }

    /// Hash of the active lists' identity (url, download time, size on disk) and the cache format; nil if any list
    /// has no text on disk.
    nonisolated static func planCacheKey(active: [Source], states: [String: ListState], directory: URL,
                                         genericHiding: Bool) -> String? {
        var parts = ["format \(planCacheFormat)", "cap \(FilterListConverter.maxRulesPerShard)/\(FilterListConverter.maxExceptions)",
                     "generic hiding \(genericHiding)"]
        for source in active.sorted(by: { $0.url.absoluteString < $1.url.absoluteString }) {
            let key = source.url.absoluteString
            guard let fetched = states[key]?.fetchedAt,
                  let attributes = try? FileManager.default.attributesOfItem(atPath: textURL(for: source, in: directory).path),
                  let size = attributes[.size] as? NSNumber else { return nil }
            parts.append("\(key) \(fetched.timeIntervalSince1970) \(size)")
        }
        return FilterListConverter.hash(parts.joined(separator: "\n"))
    }

    nonisolated static func readPlanCache(directory: URL, active: [Source], genericHiding: Bool = true) -> PlanCache? {
        guard !active.isEmpty,
              let data = try? Data(contentsOf: planCacheURL(in: directory)),
              let cache = try? JSONDecoder().decode(PlanCache.self, from: data),
              !cache.hashes.isEmpty, isPlausible(cache),
              let key = planCacheKey(active: active, states: readState(in: directory), directory: directory,
                                     genericHiding: genericHiding),
              key == cache.key else { return nil }
        return cache
    }

    /// (Engine audit QA) A cache edited by hand or damaged must not become a plan: shard hashes are the converter's own
    /// 24 hex digits (they name rule lists in WebKit's store), and a scriptlet the catalog doesn't vet is never in a real one.
    nonisolated static func isPlausible(_ cache: PlanCache) -> Bool {
        cache.hashes.count <= 512
            && cache.hashes.allSatisfy { !$0.isEmpty && $0.count <= 64 && $0.utf8.allSatisfy { ($0 >= 48 && $0 <= 57) || ($0 >= 97 && $0 <= 102) } }
            && cache.scriptlets.allSatisfy { ScriptletCatalog.vettedNames.contains($0.name) }
            && Set(cache.siteHidingDomains.keys).isSubset(of: cache.hashes)
    }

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

    /// Same hashes, filters and advanced rules (the shard text is implied by the hashes).
    nonisolated static func sameRules(_ a: FilterListConverter.ShardPlan, _ b: FilterListConverter.ShardPlan) -> Bool {
        a.hashes == b.hashes && a.filters == b.filters && a.skipped == b.skipped && a.scriptlets == b.scriptlets
            && a.extendedCss == b.extendedCss && a.documentExceptions == b.documentExceptions
            && a.removeParamRules == b.removeParamRules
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
        guard !documentExceptions(matching: url, in: plan).contains(where: \.disablesDocument),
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
        guard let gates = plan?.siteHidingDomains, !gates.isEmpty, !hashes.isEmpty,
              let keys = FilterListConverter.siteHidingKeys(in: topURL) else { return [] }
        var skipped = Set<String>()
        for hash in hashes {
            if let domains = gates[hash], keys.isDisjoint(with: domains) { skipped.insert(hash) }
        }
        return skipped
    }

    private func documentExceptions(matching url: URL, in plan: FilterListConverter.ShardPlan)
        -> [FilterListConverter.AdvancedExceptionRule] {
        let rules = siteRules?.documentExceptions.candidates(for: url.host?.lowercased() ?? "") ?? plan.documentExceptions
        return rules.filter { $0.matches(url: url) }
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
        let matchingExceptions = documentExceptions(matching: url, in: plan)
        if matchingExceptions.contains(where: \.disablesDocument) { return [] }

        let disableJSInject = matchingExceptions.contains(where: \.disablesJSInject)
        let disableElemhide = matchingExceptions.contains(where: \.disablesElemhide)
        let disableGenericHide = disableElemhide || matchingExceptions.contains(where: \.disablesGenericHide)
        let disableSpecificHide = disableElemhide || matchingExceptions.contains(where: \.disablesSpecificHide)

        let host = url.host?.lowercased() ?? ""
        var scripts: [WKUserScript] = []
        if !disableJSInject, !plan.scriptlets.isEmpty {
            let rules = siteRules?.scriptlets.candidates(for: host) ?? plan.scriptlets
            if let script = ScriptletCatalog.userScript(for: ScriptletCatalog.matchingRules(from: rules, for: url)) {
                scripts.append(script)
            }
        }
        if !disableElemhide, !plan.extendedCss.isEmpty {
            let rules = siteRules?.extendedCss.candidates(for: host) ?? plan.extendedCss
            let matched = ExtendedCssEngine.matchingRules(from: rules, for: url,
                                                          disableGeneric: disableGenericHide, disableSpecific: disableSpecificHide)
            if let script = ExtendedCssEngine.userScript(for: matched) { scripts.append(script) }
        }
        return scripts
    }

    // MARK: Files (nonisolated)

    nonisolated static func textURL(for source: Source, in directory: URL) -> URL {
        directory.appendingPathComponent(FilterListConverter.hash(source.url.absoluteString) + ".txt", isDirectory: false)
    }

    nonisolated static func pruneRemovedFiles(in directory: URL, keepingFilenames keep: Set<String>,
                                              states: [String: ListState]) {
        let fm = FileManager.default
        guard fm.fileExists(atPath: directory.path) else { return }
        if let entries = try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) {
            for entry in entries where entry.pathExtension == "txt" && !keep.contains(entry.lastPathComponent) {
                try? fm.removeItem(at: entry)
            }
        }
        writeState(states, in: directory)
    }

    nonisolated static func readState(in directory: URL) -> [String: ListState] {
        guard let data = try? Data(contentsOf: directory.appendingPathComponent("state.json")),
              let states = try? JSONDecoder().decode([String: ListState].self, from: data) else { return [:] }
        return states
    }

    nonisolated static func writeState(_ states: [String: ListState], in directory: URL) {
        guard let data = try? JSONEncoder().encode(states) else { return }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? data.write(to: directory.appendingPathComponent("state.json"), options: .atomic)
    }

    /// Downloaded bytes as list text: UTF-8, no NULs, a bounded number of lines.
    nonisolated static func validatedText(_ data: Data) -> (text: String?, error: String?) {
        guard !data.isEmpty, data.count <= maxBytes else { return (nil, "too large") }
        guard !data.contains(0), let text = String(data: data, encoding: .utf8) else { return (nil, "not text") }
        var lines = 0
        for byte in data where byte == 0x0A {
            lines += 1
            if lines > maxLines { return (nil, "too many lines") }
        }
        return (text, nil)
    }

    // MARK: Network (nonisolated)

    nonisolated enum FetchResult: Sendable {
        case success(Data, etag: String?, lastModified: String?)
        case notModified
        case failure(String)
    }

    nonisolated static let session: URLSession = {
        let configuration = URLSessionConfiguration.statelessEphemeral()
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = 30
        configuration.timeoutIntervalForResource = 120
        return URLSession(configuration: configuration)
    }()

    /// Allows `https://` everywhere and `http://` only for loopback hosts when `allowLoopbackHTTP` is true.
    /// Rejects embedded credentials unconditionally.
    nonisolated static func isAllowedURL(_ url: URL, allowLoopbackHTTP: Bool = AereLaunchOptions.current.isXCTestHost) -> Bool {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              components.user == nil, components.password == nil, url.user == nil, url.password == nil,
              let scheme = components.scheme?.lowercased(), let host = components.host, !host.isEmpty else {
            return false
        }
        if scheme == "https" { return true }
        guard allowLoopbackHTTP, scheme == "http" else { return false }
        return ContentBlockingSettings.isLoopbackHost(host)
    }

    /// GET with conditional headers; the body is cut off past `maxBytes`. HTTPS (or loopback HTTP under tests) only, also after redirects.
    nonisolated static func fetch(_ url: URL, etag: String?, lastModified: String?,
                                  allowLoopbackHTTP: Bool = AereLaunchOptions.current.isXCTestHost) async -> FetchResult {
        guard isAllowedURL(url, allowLoopbackHTTP: allowLoopbackHTTP) else { return .failure("refused") }
        var request = URLRequest(url: url)
        request.httpShouldHandleCookies = false
        request.setValue("text/plain", forHTTPHeaderField: "Accept")
        if let etag { request.setValue(etag, forHTTPHeaderField: "If-None-Match") }
        if let lastModified { request.setValue(lastModified, forHTTPHeaderField: "If-Modified-Since") }
        let fetcher = CappedFetcher(limit: maxBytes, allowLoopbackHTTP: allowLoopbackHTTP)
        return await fetcher.run(request, session: session)
    }
}

/// One capped GET through a data delegate (the body is dropped as soon as it passes `limit`).
nonisolated final class CappedFetcher: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let limit: Int
    private let allowLoopbackHTTP: Bool
    private let lock = NSLock()
    private var data = Data()
    private var response: HTTPURLResponse?
    private var failure: String?
    private var continuation: CheckedContinuation<FilterListManager.FetchResult, Never>?
    private var dataTask: URLSessionDataTask?
    private var cancelled = false

    init(limit: Int, allowLoopbackHTTP: Bool = AereLaunchOptions.current.isXCTestHost) {
        self.limit = limit
        self.allowLoopbackHTTP = allowLoopbackHTTP
    }

    func cancel() {
        let task = lock.withLock { () -> URLSessionDataTask? in
            cancelled = true
            return dataTask
        }
        task?.cancel()
    }

    func run(_ request: URLRequest, session: URLSession) async -> FilterListManager.FetchResult {
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                let taskToStart = lock.withLock { () -> URLSessionDataTask? in
                    if cancelled {
                        continuation.resume(returning: .failure("cancelled"))
                        return nil
                    }
                    self.continuation = continuation
                    let task = session.dataTask(with: request)
                    task.delegate = self
                    self.dataTask = task
                    return task
                }
                taskToStart?.resume()
            }
        } onCancel: {
            self.cancel()
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        guard let target = request.url,
              FilterListManager.isAllowedURL(target, allowLoopbackHTTP: allowLoopbackHTTP) else {
            lock.withLock { failure = "refused" }
            completionHandler(nil)
            task.cancel()
            return
        }
        completionHandler(request)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        guard let http = response as? HTTPURLResponse,
              let url = http.url,
              FilterListManager.isAllowedURL(url, allowLoopbackHTTP: allowLoopbackHTTP) else {
            lock.withLock { failure = "refused" }
            return completionHandler(.cancel)
        }
        if http.expectedContentLength > Int64(limit) {
            lock.withLock { failure = "too large" }
            return completionHandler(.cancel)
        }
        lock.withLock { self.response = http }
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive chunk: Data) {
        let over = lock.withLock { () -> Bool in
            data.append(chunk)
            if data.count > limit {
                failure = "too large"
                data = Data()
                return true
            }
            return false
        }
        if over { dataTask.cancel() }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let result: FilterListManager.FetchResult = lock.withLock {
            if let failure { return .failure(failure) }
            guard error == nil, let response else { return .failure("network error") }
            switch response.statusCode {
            case 304: return .notModified
            case 200..<300:
                return .success(data, etag: response.value(forHTTPHeaderField: "ETag"),
                                lastModified: response.value(forHTTPHeaderField: "Last-Modified"))
            default: return .failure("HTTP \(response.statusCode)")
            }
        }
        let continuation = lock.withLock { () -> CheckedContinuation<FilterListManager.FetchResult, Never>? in
            defer { self.continuation = nil }
            return self.continuation
        }
        continuation?.resume(returning: result)
    }
}
