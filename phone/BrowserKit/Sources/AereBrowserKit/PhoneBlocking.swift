//
//  PhoneBlocking.swift
//  AereBrowserKit
//
//  (iPhone browser) Blocks ads and trackers with the Mac's filter lists and the Mac's converter, and says where cookie banners may be rejected.
//  WebKit does the blocking: it gets each list once, as finished rules, and never tells what a page asked for.
//
//  The lists come from their own servers, without cookies, and are asked for again after a week (one of them daily). Turning them into rules
//  is a lot of work, so it is done only when a list has changed, never at every start as on the Mac. Until the new rules are all there, the
//  old ones stay. What a page gets of it: `PhonePageBlocking`.
//

#if canImport(WebKit)
import ContentBlockerConverter
import Foundation
import Observation
import WebKit

@MainActor @Observable
public final class PhoneBlocking {
    typealias Fetch = @Sendable (_ list: URL, _ etag: String?, _ lastModified: String?) async -> FilterListManager.FetchResult

    public struct List: Identifiable, Equatable, Sendable {
        public let id: String
        public let name: String
        public let isOn: Bool
    }

    /// The rules of all lists together, ready for WebKit. (`plan` without their text, which is many megabytes.)
    struct Rules {
        let key: String
        let plan: FilterListConverter.ShardPlan
        let shards: [WKContentRuleList]
        let filed: SiteRules
    }

    /// Ads and trackers, on every site where the person didn't say otherwise.
    public var isOn: Bool {
        didSet {
            guard isOn != oldValue else { return }
            defaults.set(isOn, forKey: Self.onKey)
            // (Its rules are on the disk, and back in a moment.)
            if !isOn { rules = nil }
            changed()
            work()
        }
    }
    public var rejectsBanners: Bool {
        didSet {
            guard rejectsBanners != oldValue else { return }
            defaults.set(rejectsBanners, forKey: Self.bannersKey)
            changed()
        }
    }
    public private(set) var lists: [List] = []
    /// Lists are on their way, or being made into rules.
    public private(set) var isWorking = false
    /// A list the person wants was never loaded: its server didn't answer.
    public private(set) var isMissingLists = false
    /// When the oldest of the lists was last asked for.
    public private(set) var updated: Date?

    @ObservationIgnored private(set) var rules: Rules?
    /// A few rules of Aere's own, there from the first page on.
    @ObservationIgnored private(set) var starter: WKContentRuleList?
    @ObservationIgnored private var chosen: [String: Bool]
    @ObservationIgnored private var states: [String: FilterListManager.ListState] = [:]
    @ObservationIgnored private var sites = PhoneSites()
    @ObservationIgnored private var working: Task<Void, Never>?
    @ObservationIgnored private var hasMore = false
    @ObservationIgnored private var asksAll = false
    /// What was kept is in use, or isn't there.
    @ObservationIgnored private var hasLooked = false
    /// The app is open: only then anything is loaded.
    @ObservationIgnored private var isAwake = false
    @ObservationIgnored private let pages = NSHashTable<PhonePageBlocking>.weakObjects()
    @ObservationIgnored private let store: PhoneStore
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let sources: [FilterListManager.Source]
    @ObservationIgnored private let fetch: Fetch
    @ObservationIgnored private let texts: URL?
    @ObservationIgnored private let blocker: ContentBlocker?

    private static let onKey = "browser.blocksAds", bannersKey = "browser.rejectsBanners", listsKey = "browser.filterLists", triesKey = "browser.filterTries", triedKey = "browser.filterTried"
    /// A list whose server didn't answer is asked for again after so long.
    private nonisolated static let rests: TimeInterval = 15 * 60

    /// `folder`: nil loads and blocks nothing (tests, the pretend Mac).
    init(folder: URL?, store: PhoneStore, defaults: UserDefaults, sources: [FilterListManager.Source] = FilterListManager.defaultSources, fetch: Fetch? = nil) {
        self.store = store
        self.defaults = defaults
        self.sources = sources
        self.fetch = fetch ?? { await FilterListManager.fetch($0, etag: $1, lastModified: $2) }
        texts = folder?.appending(path: "Lists", directoryHint: .isDirectory)
        isOn = defaults.object(forKey: Self.onKey) as? Bool ?? true
        rejectsBanners = defaults.object(forKey: Self.bannersKey) as? Bool ?? true
        chosen = defaults.dictionary(forKey: Self.listsKey) as? [String: Bool] ?? [:]
        if var folder {
            blocker = ContentBlocker(directory: folder.appending(path: "Rules", directoryHint: .isDirectory))
            // All of it can be loaded again.
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try? folder.setResourceValues(values)
        } else { blocker = nil }
        readSites()
        showLists()
        work()
    }

    // MARK: The app comes and goes

    func wake() {
        isAwake = true
        work()
    }

    /// There is a connection again.
    public func askAgain() {
        for (key, state) in states where state.error != nil { states[key]?.checkedAt = nil }
        if isAwake { work() }
    }

    /// The store can be read now and couldn't before.
    func readSites() {
        guard let data = store.value(PhoneSites.key), var kept = try? JSONDecoder().decode(PhoneSites.self, from: data) else { return }
        kept.add(sites)
        sites = kept
    }

    /// A page is about to be loaded. What was kept is found within a moment of the app's start: long enough for the page to wait, or it
    /// would show its ads.
    public func ready() async {
        for _ in 0..<25 where !hasLooked && isOn && blocker != nil { try? await Task.sleep(for: .milliseconds(20)) }
    }

    // MARK: One site

    /// (Read by the menu, so it hears when that changes.)
    private var changes = 0

    public func blocksAds(on url: URL?, profile: UUID) -> Bool {
        _ = changes
        return isOn && sites[url, profile].ads != false
    }

    public func rejectsBanners(on url: URL?, profile: UUID) -> Bool {
        _ = changes
        return sites[url, profile].banners ?? rejectsBanners
    }

    public func setBlocksAds(_ blocks: Bool, on url: URL?, profile: UUID) {
        sites[url, profile].ads = blocks ? nil : false
        keepSites()
    }

    public func setRejectsBanners(_ rejects: Bool, on url: URL?, profile: UUID) {
        sites[url, profile].banners = rejects == rejectsBanners ? nil : rejects
        keepSites()
    }

    public func forget(but profiles: Set<UUID>) {
        let old = sites
        sites.forget(but: profiles)
        if sites != old { keepSites() }
    }

    private func keepSites() {
        store.keepValue(PhoneSites.key, try? JSONEncoder().encode(sites))
        changed()
    }

    // MARK: The lists

    public func setList(_ id: String, isOn: Bool) {
        guard let source = sources.first(where: { $0.id == id }) else { return }
        chosen[id] = isOn == source.enabledByDefault ? nil : isOn
        defaults.set(chosen, forKey: Self.listsKey)
        showLists()
        work()
    }

    /// All of them now, also the ones that aren't due.
    public func update() {
        asksAll = true
        work()
    }

    private var active: [FilterListManager.Source] { sources.filter { chosen[$0.id] ?? $0.enabledByDefault } }
    private func state(of source: FilterListManager.Source) -> FilterListManager.ListState? { states[source.url.absoluteString] }

    private func showLists() {
        let new = sources.map { List(id: $0.id, name: $0.name, isOn: chosen[$0.id] ?? $0.enabledByDefault) }
        if lists != new { lists = new }
        let active = active
        isMissingLists = active.contains { state(of: $0).map { $0.fetchedAt == nil && $0.error != nil } == true }
        let dates = active.compactMap { state(of: $0).flatMap { $0.fetchedAt == nil ? nil : $0.checkedAt ?? $0.fetchedAt } }
        updated = dates.min()
    }

    static func isDue(_ source: FilterListManager.Source, _ state: FilterListManager.ListState?, now: Date = Date()) -> Bool {
        guard let state else { return true }
        func isOver(_ time: TimeInterval, since date: Date?) -> Bool { date.map { now.timeIntervalSince($0) >= time || $0 > now } ?? true }
        if state.error != nil { return isOver(rests, since: state.checkedAt) }
        return state.fetchedAt == nil || isOver(source.updateInterval ?? FilterListManager.defaultUpdateInterval, since: state.checkedAt ?? state.fetchedAt)
    }

    // MARK: The work, one thing after the other

    private func work() {
        guard blocker != nil else { return }
        guard working == nil else { return hasMore = true }
        working = Task { [weak self] in
            var isFirst = true
            while let self, isFirst || hasMore {
                isFirst = false
                hasMore = false
                if isOn { await run() }
                hasLooked = true
            }
            guard let self else { return }
            isWorking = false
            working = nil
            showLists()
        }
    }

    private func run() async {
        guard let blocker, let texts else { return }
        if starter == nil {
            starter = try? await blocker.list(source: ContentRuleSource.builtIn, hash: FilterListConverter.hash(ContentRuleSource.builtIn))
            changed()
        }
        if states.isEmpty {
            states = await Self.read(texts)
            showLists()
        }
        await build(blocker, in: texts)
        hasLooked = true
        guard isAwake else { return }
        let all = asksAll
        asksAll = false
        var hasNews = false
        // (Low Power Mode is no time for an update, only for the first load.)
        let waits = ProcessInfo.processInfo.isLowPowerModeEnabled && !all
        for source in active where all || Self.isDue(source, state(of: source)) {
            guard isOn, !waits || state(of: source)?.fetchedAt == nil else { continue }
            isWorking = true
            if await load(source, into: texts) { hasNews = true }
            showLists()
        }
        if hasNews { await build(blocker, in: texts) }
    }

    /// What is on the disk, but only with its text: iOS or a restored backup may have left one without the other.
    @concurrent private nonisolated static func read(_ texts: URL) async -> [String: FilterListManager.ListState] {
        FilterListManager.readState(in: texts).filter { key, state in
            guard state.fetchedAt != nil, let url = URL(string: key) else { return true }
            return FileManager.default.fileExists(atPath: FilterListManager.textURL(for: .init(name: "", url: url), in: texts).path)
        }
    }

    /// Whether there is a new text.
    private func load(_ source: FilterListManager.Source, into texts: URL) async -> Bool {
        let key = source.url.absoluteString
        var state = states[key] ?? FilterListManager.ListState(url: key)
        let hasText = state.fetchedAt != nil
        let answer = await fetch(source.url, hasText ? state.etag : nil, hasText ? state.lastModified : nil)
        state.checkedAt = Date()
        state.error = nil
        var isNew = false
        switch answer {
        case .notModified: if !hasText { state.error = "no text" }
        case .failure(let reason): state.error = reason
        case .success(let data, let etag, let lastModified):
            state.error = await Self.keep(data, of: source, in: texts)
            if state.error == nil {
                isNew = true
                state.etag = etag
                state.lastModified = lastModified
                state.fetchedAt = state.checkedAt
            }
        }
        states[key] = state
        await Self.write(states, to: texts)
        return isNew
    }

    @concurrent private nonisolated static func write(_ states: [String: FilterListManager.ListState], to texts: URL) async { FilterListManager.writeState(states, in: texts) }

    /// Nil: it is a list, and on the disk.
    @concurrent private nonisolated static func keep(_ data: Data, of source: FilterListManager.Source, in texts: URL) async -> String? {
        let checked = FilterListManager.validatedText(data)
        guard let text = checked.text else { return checked.error ?? "not text" }
        guard isList(text) else { return "no list" }
        do {
            try FileManager.default.createDirectory(at: texts, withIntermediateDirectories: true)
            try data.write(to: FilterListManager.textURL(for: source, in: texts), options: .atomic)
            return nil
        } catch { return "not kept" }
    }

    /// Not a page that says "log in to this Wi-Fi", which would take the place of a good list.
    nonisolated static func isList(_ text: String) -> Bool {
        let start = text.drop { $0.isWhitespace || $0 == "\u{FEFF}" }
        return !start.hasPrefix("<") && !start.hasPrefix("{") && ["||", "##", "@@"].contains { text.contains($0) }
    }

    /// The active lists as rules, all of them or none: until then what was there stays.
    private func build(_ blocker: ContentBlocker, in texts: URL) async {
        let ready = active.filter { state(of: $0)?.fetchedAt != nil }
        guard !ready.isEmpty else {
            // The person turned the last one off.
            if active.isEmpty, rules != nil {
                rules = nil
                changed()
                await blocker.removeFilterShards(keeping: [])
            }
            return
        }
        let states = states
        guard let key = await Self.key(of: ready, states, in: texts), key != rules?.key else { return }
        var new: Rules?
        if let kept = await Self.kept(ready, in: texts) { new = try? await compile(kept.placeholderPlan, key: key, blocker) }
        if new == nil {
            guard isOn, mayConvert else { return }
            isWorking = true
            tries = (tries.count + 1, Date())
            let plan = await Self.convert(ready, states, in: texts)
            guard !plan.shards.isEmpty, isOn, let made = try? await compile(plan, key: key, blocker) else { return }
            await Self.keep(plan, key: key, in: texts)
            tries = (0, Date())
            new = made
        }
        // (Turned off or chosen otherwise meanwhile: the next round has the last word.)
        guard isOn, let new else { return }
        rules = new
        FilterRegexCache.reset()
        changed()
        await blocker.removeFilterShards(keeping: Set(new.plan.hashes.map { "f" + $0 }))
    }

    /// iOS ends an app that takes too much memory, and this takes the most. After the third time it isn't tried at every start any more.
    private var mayConvert: Bool { tries.count < 3 || abs(tries.last.timeIntervalSinceNow) > 24 * 3600 }
    private var tries: (count: Int, last: Date) {
        get { (defaults.integer(forKey: Self.triesKey), Date(timeIntervalSinceReferenceDate: defaults.double(forKey: Self.triedKey))) }
        set {
            defaults.set(newValue.count, forKey: Self.triesKey)
            defaults.set(newValue.last.timeIntervalSinceReferenceDate, forKey: Self.triedKey)
        }
    }

    private func compile(_ plan: FilterListConverter.ShardPlan, key: String, _ blocker: ContentBlocker) async throws -> Rules {
        var shards: [WKContentRuleList] = []
        for (rules, hash) in zip(plan.shards, plan.hashes) { shards.append(try await blocker.filterShard(rules: rules, hash: "f" + hash)) }
        let bare = FilterListManager.PlanCache(key: key, plan: plan).placeholderPlan
        return Rules(key: key, plan: bare, shards: shards, filed: await Self.file(bare))
    }

    // (Generic hiding is off, as on the Mac: those thousands of rules cost every page more than they hide.)
    @concurrent private nonisolated static func key(of lists: [FilterListManager.Source], _ states: [String: FilterListManager.ListState], in texts: URL) async -> String? {
        FilterListManager.planCacheKey(active: lists, states: states, directory: texts, genericHiding: false)
    }
    @concurrent private nonisolated static func kept(_ lists: [FilterListManager.Source], in texts: URL) async -> FilterListManager.PlanCache? {
        FilterListManager.readPlanCache(directory: texts, active: lists, genericHiding: false)
    }
    @concurrent private nonisolated static func convert(_ lists: [FilterListManager.Source], _ states: [String: FilterListManager.ListState], in texts: URL) async -> FilterListConverter.ShardPlan {
        let outputs = FilterListManager.convertStored(lists, states: states, directory: texts)
        return FilterListConverter.plan(FilterListConverter.merge(lists.compactMap { outputs[$0.url.absoluteString] }), genericHiding: false)
    }
    @concurrent private nonisolated static func keep(_ plan: FilterListConverter.ShardPlan, key: String, in texts: URL) async {
        try? JSONEncoder().encode(FilterListManager.PlanCache(key: key, plan: plan)).write(to: FilterListManager.planCacheURL(in: texts), options: .atomic)
    }
    @concurrent private nonisolated static func file(_ plan: FilterListConverter.ShardPlan) async -> SiteRules { SiteRules(plan) }

    // MARK: The pages

    func add(_ page: PhonePageBlocking) { pages.add(page) }

    /// Pages that are open get new rules at once, for what they load from here on.
    private func changed() {
        changes += 1
        for page in pages.allObjects { page.attach() }
    }
}

// MARK: - What the Mac's files ask for by name

/// The Mac's is a window's own object. Here `PhoneBlocking` does that part.
nonisolated enum FilterListManager {}

nonisolated enum ContentBlockingSettings {
    static func isLoopbackHost(_ host: String) -> Bool { ["127.0.0.1", "localhost", "::1", "[::1]"].contains(host.lowercased()) }
}

nonisolated struct AereLaunchOptions {
    static let current = AereLaunchOptions()
    let isXCTestHost = false
}
#endif
