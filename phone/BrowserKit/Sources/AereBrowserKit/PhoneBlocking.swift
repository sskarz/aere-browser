//
//  PhoneBlocking.swift
//  AereBrowserKit
//
//  (iPhone browser) Blocks ads and trackers with the Mac's most important lists, and says where cookie banners may be rejected.
//  WebKit does the blocking: it gets the rules once and never tells what a page asked for.
//
//  The Mac makes the rules itself. Here they come finished, from the `filter-rules` branch of Aere's repository, where phone/FilterRules puts
//  them every day: an index, and beside it the rules in parts named by what is in them. A part the phone has isn't loaded again. Until the
//  new ones are all there, the old ones stay. What a page gets of it: `PhonePageBlocking`.
//

#if canImport(WebKit)
import Foundation
import Observation
import WebKit

@MainActor @Observable
public final class PhoneBlocking {
    typealias Fetch = @Sendable (_ file: URL, _ etag: String?) async -> FilterListManager.FetchResult

    /// Ready for WebKit. (`plan` without the parts' text, which is many megabytes.)
    struct Rules {
        let key: String
        let plan: FilterListConverter.ShardPlan
        let shards: [WKContentRuleList]
        let filed: SiteRules
    }

    /// When the rules were asked for, kept beside them.
    struct Asked: Codable, Equatable {
        /// Of the index that is in use, if all of it is.
        var etag: String?
        /// When the parts were last brought up to date.
        var parts: Date?
        /// The last answer, whether there was something new or not.
        var answered: Date?
        /// Since then nothing came, or iOS ended the app in the middle of it, so many times one after the other.
        var failed: Date?
        var failures = 0
        /// Because there was no connection.
        var wasOffline = false
        /// The same for the big part of the work alone, once the index is there. (Optional: older files don't say it.)
        var partsFailed: Date?
        var partsFailures: Int?
    }

    nonisolated static let index = "index.json"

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
    /// It is on, but its rules couldn't be loaded so far.
    public private(set) var isMissing = false

    @ObservationIgnored private(set) var rules: Rules?
    /// A few rules of Aere's own, there from the first page on.
    @ObservationIgnored private(set) var starter: WKContentRuleList?
    @ObservationIgnored private var asked: Asked?
    @ObservationIgnored private var sites = PhoneSites()
    /// The profile of the private tabs.
    @ObservationIgnored var hidden: UUID? {
        // What was chosen there goes with them.
        didSet { if hidden != oldValue { sites = sites.without(oldValue) } }
    }
    @ObservationIgnored private var working: Task<Void, Never>?
    @ObservationIgnored private var hasMore = false
    /// What was kept is in use, or isn't there.
    @ObservationIgnored private var hasLooked = false
    /// The app is open: only then anything is loaded.
    @ObservationIgnored private var isAwake = false
    /// It was put away since the last question.
    @ObservationIgnored private var wasAway = false
    /// How things stood before what is asked now.
    @ObservationIgnored private var before: Asked?
    /// What is asked now, as it is written down in case the app is ended.
    @ObservationIgnored private var trying: Asked?
    /// So many parts came with this question.
    @ObservationIgnored private var news = 0
    @ObservationIgnored private let pages = NSHashTable<PhonePageBlocking>.weakObjects()
    @ObservationIgnored private let store: PhoneStore
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let source: URL
    @ObservationIgnored private let fetch: Fetch
    /// Between two questions for the same file while the server is too busy, and before all is asked again while there are no rules.
    @ObservationIgnored private let pauses: (busy: [Duration], again: Duration)
    @ObservationIgnored private var again: Task<Void, Never>?
    @ObservationIgnored private let folder: URL?
    @ObservationIgnored private let blocker: ContentBlocker?

    private static let onKey = "browser.blocksAds", bannersKey = "browser.rejectsBanners"

    /// `folder`: nil loads and blocks nothing (tests, the pretend Mac). `source`: may be a folder too, to try rules nobody has yet.
    init(folder: URL?, store: PhoneStore, defaults: UserDefaults, source: URL = PhoneBrowser.adRules, fetch: Fetch? = nil,
         pauses: (busy: [Duration], again: Duration) = ([.seconds(1), .seconds(3), .seconds(8)], .seconds(61))) {
        self.store = store
        self.defaults = defaults
        self.source = source
        self.pauses = pauses
        self.folder = folder
        self.fetch = fetch ?? { file, etag in
            guard file.isFileURL else { return await FilterListManager.fetch(file, etag: etag, lastModified: nil) }
            return (try? Data(contentsOf: file)).map { .success($0, etag: nil, lastModified: nil) } ?? .failure("no file")
        }
        isOn = defaults.object(forKey: Self.onKey) as? Bool ?? true
        rejectsBanners = defaults.object(forKey: Self.bannersKey) as? Bool ?? true
        if var folder {
            blocker = ContentBlocker(directory: folder.appending(path: "Rules", directoryHint: .isDirectory))
            // All of it can be loaded again.
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try? folder.setResourceValues(values)
        } else { blocker = nil }
        readSites()
        work()
    }

    // MARK: The app comes and goes

    func wake() {
        isAwake = true
        // (What `sleep` took back goes on: if iOS ends the app now, that counts again.)
        if before != nil, let trying, let folder { Self.write(trying, in: folder) }
        work()
    }

    /// What is on its way may still arrive, but nothing more is asked for.
    func sleep() {
        isAwake = false
        again?.cancel()
        // (iOS may cut it off or end the app now. That says nothing about the rules.)
        if let before, let folder { Self.write(before, in: folder) }
        wasAway = true
    }

    /// There is a connection again.
    public func askAgain() {
        if var last = asked, last.wasOffline {
            // (Only if it was a part that didn't come. What iOS ended still counts.)
            if let parts = last.partsFailed, let failed = last.failed, parts >= failed { (last.partsFailed, last.partsFailures) = (nil, max((last.partsFailures ?? 0) - 1, 0)) }
            (last.failed, last.failures) = (nil, 0)
            asked = last
        }
        if isAwake { work() }
    }

    /// The disk can be read now and couldn't before: the phone wasn't unlocked yet.
    func readAgain() {
        isOn = defaults.object(forKey: Self.onKey) as? Bool ?? isOn
        rejectsBanners = defaults.object(forKey: Self.bannersKey) as? Bool ?? rejectsBanners
        readSites()
        asked = nil
        changed()
    }

    private func readSites() {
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

    /// (Nothing to do with ads, but what is chosen for a site is all in one place.)
    func isDark(on url: URL?, profile: UUID) -> Bool? {
        _ = changes
        return sites[url, profile].dark
    }

    func setDark(_ isDark: Bool?, on url: URL?, profile: UUID) {
        sites[url, profile].dark = isDark
        keepSites()
    }

    public func forget(but profiles: Set<UUID>) {
        let old = sites
        sites.forget(but: profiles)
        if sites != old { keepSites() }
    }

    private func keepSites() {
        store.keepValue(PhoneSites.key, try? JSONEncoder().encode(sites.without(hidden)))
        changed()
    }

    // MARK: The work, one thing after the other

    private static func isOver(_ time: TimeInterval, since date: Date?, now: Date = Date()) -> Bool { date.map { now.timeIntervalSince($0) >= time || $0 > now } ?? true }

    /// Every day: some sites, YouTube first of all, change what the scripts have to do that often. At once without any rules. After a failure
    /// it waits, longer each time. (Without rules and with nothing but the small index that couldn't be had, never longer than a minute:
    /// the rules may be there when the person opens the app the next time.)
    static func isDue(_ asked: Asked, hasRules: Bool, now: Date = Date()) -> Bool {
        let pauses: [TimeInterval] = [0, 1, 5, 15, 60, 360]
        func hasWaited(_ failures: Int, since date: Date?) -> Bool { isOver(pauses[min(max(failures, 1), pauses.count - 1)] * 60, since: date, now: now) }
        guard hasWaited(hasRules ? asked.failures : 1, since: asked.failed), hasWaited(asked.partsFailures ?? 1, since: asked.partsFailed) else { return false }
        return !hasRules || isOver(24 * 3600, since: asked.answered, now: now)
    }
    /// The parts only every three days: mostly all with rules that block are new then, some two megabytes, and WebKit has work with them.
    static func wantsParts(_ asked: Asked, now: Date = Date()) -> Bool { isOver(3 * 24 * 3600, since: asked.parts, now: now) }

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
                // (Turned off while they were on their way.)
                if !isOn { rules = nil }
                let new = isOn && rules == nil && asked?.failed != nil
                if isMissing != new { isMissing = new }
            }
            self?.working = nil
            self?.workAgain()
        }
    }

    /// Without rules the app doesn't wait to be opened again. (Whether it is time says `isDue`.)
    private func workAgain() {
        again?.cancel()
        guard isAwake, isMissing else { return }
        again = Task { [weak self, pauses] in
            try? await Task.sleep(for: pauses.again)
            if !Task.isCancelled { self?.work() }
        }
    }

    /// A server that is too busy (GitHub's caches, for files that are new to them) often has the answer a moment later.
    private func ask(_ file: URL, _ etag: String?) async -> FilterListManager.FetchResult {
        var answer = await fetch(file, etag)
        for pause in pauses.busy {
            guard case .failure(let reason) = answer, reason.hasPrefix("HTTP 5") || reason == "HTTP 429", isAwake, isOn else { break }
            try? await Task.sleep(for: pause)
            guard isAwake, isOn else { break }
            answer = await fetch(file, etag)
        }
        return answer
    }

    private func run() async {
        guard let blocker, let folder else { return }
        if starter == nil {
            starter = try? await blocker.list(source: ContentRuleSource.builtIn, hash: FilterListConverter.hash(ContentRuleSource.builtIn))
            changed()
        }
        if rules == nil, let kept = await Self.kept(in: folder) {
            // (iOS throws WebKit's own copies away, for example with an update. Then all is loaded again.)
            if let rules = try? await install(kept, blocker, loads: false) { use(rules) }
        }
        hasLooked = true
        var asked = self.asked ?? Self.read(in: folder) ?? Asked()
        self.asked = asked
        guard isAwake, isOn, Self.isDue(asked, hasRules: rules != nil) else { return }
        // (Low Power Mode is no time for an update, only for the first load.)
        guard rules == nil || !ProcessInfo.processInfo.isLowPowerModeEnabled else { return }
        let before = asked
        (self.before, wasAway) = (before, false)
        defer { (self.before, trying) = (nil, nil) }
        news = 0
        // (Written down first: if iOS ends the app because the rules take too much memory, that counts as a failure too.)
        (asked.failed, asked.failures, asked.wasOffline) = (Date(), asked.failures + 1, false)
        trying = asked
        Self.write(asked, in: folder)
        do {
            switch await ask(source.appending(path: Self.index), rules == nil ? nil : asked.etag) {
            case .notModified: if rules == nil { throw Problem.other } else { asked.parts = Date() }
            case .failure(let reason): throw reason == "network error" ? Problem.offline : .other
            case .success(let data, let etag, _):
                guard var new = await Self.index(data) else { throw Problem.other }
                asked.etag = etag
                if let old = rules?.plan, old.hashes != new.hashes, !Self.wantsParts(asked) {
                    // What is for single pages is used today, the parts are for later. (No etag: that isn't all of the index.)
                    (new.hashes, new.siteHidingDomains, asked.etag) = (old.hashes, old.siteHidingDomains, nil)
                } else { asked.parts = Date() }
                if new.key != rules?.key || new.hashes != rules?.plan.hashes {
                    (asked.partsFailed, asked.partsFailures) = (Date(), (asked.partsFailures ?? 0) + 1)
                    trying = asked
                    // (Put away meanwhile: what `sleep` wrote stands.)
                    if isAwake { Self.write(asked, in: folder) }
                    let rules = try await install(new, blocker, loads: true)
                    guard isOn else { throw Problem.other }
                    use(rules)
                    await Self.keep(new, in: folder)
                    await blocker.removeFilterShards(keeping: Set(new.hashes.map { "f" + $0 }))
                }
            }
            (asked.answered, asked.failed, asked.failures, asked.partsFailed, asked.partsFailures) = (Date(), nil, 0, nil, nil)
        } catch {
            // (Put away or turned off in the middle of it is no failure. What is there already isn't loaded twice.)
            let failed = asked
            asked = before
            if isAwake, !wasAway, isOn {
                (asked.failed, asked.failures, asked.wasOffline) = (failed.failed, failed.failures, error as? Problem == .offline)
                // (With each part that came there is less to do the next time.)
                if news > 0 { asked.failures = 1 } else { (asked.partsFailed, asked.partsFailures) = (failed.partsFailed, failed.partsFailures) }
            }
        }
        self.asked = asked
        Self.write(asked, in: folder)
    }

    private enum Problem: Error { case offline, other }

    /// All parts or none.
    private func install(_ new: FilterListManager.PlanCache, _ blocker: ContentBlocker, loads: Bool) async throws -> Rules {
        var shards: [WKContentRuleList] = []
        for hash in new.hashes {
            // WebKit still has it, or it is loaded now.
            if let shard = try? await blocker.filterShard(rules: [], hash: "f" + hash) {
                shards.append(shard)
                continue
            }
            guard loads, isAwake, isOn else { throw Problem.other }
            switch await ask(source.appending(path: hash + ".txt"), nil) {
            case .success(let data, _, _):
                guard let part = await Self.part(data, named: hash) else { throw Problem.other }
                shards.append(try await blocker.filterShard(rules: part, hash: "f" + hash))
                news += 1
            case .failure("network error"): throw Problem.offline
            default: throw Problem.other
            }
        }
        let plan = new.placeholderPlan
        return Rules(key: new.key, plan: plan, shards: shards, filed: await Self.file(plan))
    }

    private func use(_ new: Rules) {
        guard isOn else { return }
        rules = new
        FilterRegexCache.reset()
        changed()
    }

    // MARK: Files

    @concurrent private nonisolated static func kept(in folder: URL) async -> FilterListManager.PlanCache? {
        guard let data = try? Data(contentsOf: folder.appending(path: index)) else { return nil }
        return await index(data)
    }
    @concurrent private nonisolated static func keep(_ index: FilterListManager.PlanCache, in folder: URL) async { try? JSONEncoder().encode(index).write(to: folder.appending(path: Self.index), options: .atomic) }

    /// Nil: it isn't one, but for example a page that says "log in to this Wi-Fi".
    @concurrent nonisolated static func index(_ data: Data) async -> FilterListManager.PlanCache? {
        guard var new = try? JSONDecoder().decode(FilterListManager.PlanCache.self, from: data) else { return nil }
        // (The Mac may have learned one since this app was made.)
        new.scriptlets.removeAll { !ScriptletCatalog.vettedNames.contains($0.name) }
        return !new.hashes.isEmpty && FilterListManager.isPlausible(new) ? new : nil
    }

    /// One rule in each line. Nil: something else came than what the index names.
    @concurrent nonisolated static func part(_ data: Data, named hash: String) async -> [String]? {
        let rules = data.split(separator: UInt8(ascii: "\n")).map { String(decoding: $0, as: UTF8.self) }
        return !rules.isEmpty && FilterListConverter.hash(rules.joined(separator: ",")) == hash ? rules : nil
    }

    @concurrent private nonisolated static func file(_ plan: FilterListConverter.ShardPlan) async -> SiteRules { SiteRules(plan) }

    private static func read(in folder: URL) -> Asked? { (try? Data(contentsOf: folder.appending(path: "asked.json"))).flatMap { try? JSONDecoder().decode(Asked.self, from: $0) } }
    private static func write(_ asked: Asked, in folder: URL) { try? JSONEncoder().encode(asked).write(to: folder.appending(path: "asked.json"), options: .atomic) }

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
