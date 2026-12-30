//
//  PhoneBrowser.swift
//  AereBrowserKit
//
//  (iPhone browser) What the screens look at and call: the sidebar, search, History and sync together. The pages themselves are the app's.
//

import Foundation
import Observation

@MainActor @Observable
public final class PhoneBrowser {
    public private(set) var sidebar: PhoneSidebar
    /// The Reading List, highlights and notes.
    public private(set) var shelf: PhoneShelf
    public let sync: PhoneSync
    public let feeds: PhoneFeeds
    public let icons: PhoneIcons
    #if !os(Linux)
    public let blocking: PhoneBlocking
    #endif
    @ObservationIgnored public let store: PhoneStore
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var saving: Task<Void, Never>?

    /// `cloud`: nil is the person's iCloud. `folder`: nil keeps nothing. `rules`: where those against ads are, nil blocks none.
    init(folder: URL?, transport: any SyncTransport, phoneName: String, machine: @escaping () -> String, defaults: UserDefaults = .standard,
         feeds: PhoneFeeds? = nil, icons: PhoneIcons? = nil, rules: URL? = nil) {
        store = PhoneStore(folder: folder)
        #if !os(Linux)
        blocking = PhoneBlocking(folder: rules == nil ? nil : folder?.appending(path: "Blocking", directoryHint: .isDirectory), store: store, defaults: defaults, source: rules ?? Self.adRules)
        #endif
        self.defaults = defaults
        var kept = store.kept()
        Self.fillInChoices(&kept, store, defaults)
        // (Private tabs are never in there. If they were, they would go now.)
        let opened = kept?.sidebar.kept ?? Self.fresh(defaults)
        // (The tabs can't be read, what is kept beside them can: it goes on in the new profile.)
        var beside = kept?.shelf ?? store.keptShelf() ?? PhoneShelf()
        if kept == nil { beside.moveIn(to: opened.space.profile, unlessIn: []) }
        (sidebar, shelf) = (opened, beside)
        sync = PhoneSync(transport: transport, store: store, phoneName: phoneName, machine: machine)
        self.feeds = feeds ?? PhoneFeeds()
        self.icons = icons ?? PhoneIcons(folder: nil)
        suggests = defaults.object(forKey: Self.suggestsKey) as? Bool ?? true
        look = defaults.string(forKey: Self.lookKey).flatMap(AppLook.init(rawValue:)) ?? .system
        websitesMatch = defaults.object(forKey: Self.websitesMatchKey) as? Bool ?? true
        archiveAfter = defaults.string(forKey: Self.archiveKey).flatMap(TodayArchiveAfter.init(rawValue:)) ?? .twelveHours
        // (The first time: what is open already gets the whole time from now.)
        if let start = defaults.object(forKey: Self.archiveStartKey) as? Double { archiveStart = Date(timeIntervalSinceReferenceDate: start) } else {
            archiveStart = Date()
            defaults.set(archiveStart.timeIntervalSinceReferenceDate, forKey: Self.archiveStartKey)
        }
        openDevices = Set(defaults.stringArray(forKey: Self.openDevicesKey) ?? [])
        // (Never an empty one instead: sync would take it for tabs the person deleted.)
        // Nor private tabs (`PhonePrivate`).
        sync.sidebar = { [unowned self] in sidebar.kept }
        sync.setSidebar = { [unowned self] in sidebar = $0.withPrivate(of: sidebar) }
        sync.shelf = { [unowned self] in shelf }
        sync.setShelf = { [unowned self] in shelf = $0 }
        sync.writeAll = { [unowned self] in unwritten.values.forEach { $0() } }
        sync.resume(kept)
        self.feeds.browser = self
    }

    /// `machine`: tells this phone from one its backup was put on. Empty while iOS doesn't say, before the first unlock.
    #if os(iOS)
    public convenience init(folder: URL, phoneName: String, machine: @escaping () -> String) {
        self.init(folder: folder, transport: CloudKitSyncTransport(), phoneName: phoneName, machine: machine,
                  icons: PhoneIcons(folder: URL.cachesDirectory.appending(path: "Site Icons", directoryHint: .isDirectory)), rules: Self.adRules)
    }
    #endif

    /// Where phone/FilterRules puts the rules against ads, finished for WebKit. "1": its `format`.
    nonisolated static let adRules = URL(string: "https://raw.githubusercontent.com/sskarz/aere-browser/filter-rules/1/")!

    /// What its pages say they are, for what is asked beside them: some servers refuse the system's own name.
    nonisolated static var userAgent: String {
        let version = ProcessInfo.processInfo.operatingSystemVersion.majorVersion
        return "Mozilla/5.0 (iPhone; CPU iPhone OS 18_7 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/\(version).0 Mobile/15E148 Safari/604.1"
    }

    // MARK: The app comes and goes

    public func wake() {
        if store.openAgain() {
            var kept = store.kept()
            Self.fillInChoices(&kept, store, defaults)
            if let kept {
                // What was opened meanwhile comes along.
                let old = sidebar, meanwhile = old.kept.allOfToday(in: old.kept.current)
                var new = kept.sidebar.kept
                new.putBack(meanwhile)
                sidebar = new.withPrivate(of: old)
                var all = kept.shelf ?? PhoneShelf()
                all.putBack(Set(shelf.pages.map(\.id) + shelf.marks.map(\.id) + shelf.notes.map(\.id)), from: shelf)
                all.moveIn(to: new.keptSpace.profile, unlessIn: Set(new.profiles.map(\.id)))
                shelf = all
            } else if var lone = store.keptShelf() {
                lone.moveIn(to: sidebar.keptSpace.profile, unlessIn: [])
                lone.putBack(Set(shelf.pages.map(\.id) + shelf.marks.map(\.id) + shelf.notes.map(\.id)), from: shelf)
                shelf = lone
            }
            store.keep(sidebar.kept, shelf: shelf)
            sync.resume(kept)
            #if !os(Linux)
            blocking.readAgain()
            #endif
        }
        sync.wake()
        feeds.wake()
        #if !os(Linux)
        blocking.wake()
        #endif
    }

    /// Before the app is stopped.
    public func sleep() async {
        saveNow()
        #if !os(Linux)
        blocking.sleep()
        #endif
        await sync.sleep()
        store.finish()
    }

    // MARK: The sidebar

    /// Every change of the person's goes through here.
    @discardableResult
    public func change<Answer>(_ body: (inout PhoneSidebar) -> Answer) -> Answer {
        var new = sidebar
        let answer = body(&new)
        new.tidyPrivate(before: sidebar)
        guard new != sidebar else { return answer }
        sidebar = new
        #if !os(Linux)
        blocking.hidden = new.hidden?.profile
        #endif
        let profiles = Set(new.profiles.map(\.id))
        var kept = shelf
        kept.keepOnly(profiles)
        if kept != shelf { shelf = kept }
        saveSoon()
        return answer
    }

    /// What iOS's search was told of (`PhoneFinding`), so that it only hears what is different.
    @ObservationIgnored public var told: [String: PhoneFinding] {
        get { store.value("spotlight").flatMap { try? JSONDecoder().decode([String: PhoneFinding].self, from: $0) } ?? [:] }
        set { store.keepValue("spotlight", newValue.isEmpty ? nil : try? JSONEncoder().encode(newValue)) }
    }

    /// Text that is being typed and not kept yet, and how to keep it. Done before anything of another device's is taken in: else that would be written over
    /// by what comes from the keyboard a moment later.
    @ObservationIgnored public var unwritten: [UUID: () -> Void] = [:]

    /// The same for what is kept beside the tabs. What is written there is on the disk at once.
    @discardableResult
    public func changeShelf<Answer>(_ body: (inout PhoneShelf) -> Answer) -> Answer {
        var new = shelf
        let answer = body(&new)
        guard new != shelf else { return answer }
        shelf = new
        store.keep(nil, shelf: new)
        sync.sidebarChanged()
        return answer
    }

    private func saveSoon() {
        sync.sidebarChanged()
        if saving == nil {
            saving = Task { [weak self] in
                try? await Task.sleep(for: .seconds(1))
                if !Task.isCancelled { self?.saveNow() }
            }
        }
    }

    /// Written down before iOS may stop the app: it was started only for this.
    public func saveAtOnce() {
        saveNow()
        store.finish()
    }

    private func saveNow() {
        saving?.cancel()
        saving = nil
        store.keep(sidebar.kept, shelf: shelf)
    }

    // MARK: Other devices (`PhoneOpenTabs`)

    private static let openDevicesKey = "browser.openDevices"
    /// Those whose tabs are unfolded, by id.
    public var openDevices: Set<String> { didSet { defaults.set(openDevices.sorted(), forKey: Self.openDevicesKey) } }

    // MARK: Old tabs (`PhoneClosed`)

    private static let archiveKey = "browser.archiveAfter", archiveStartKey = "browser.archiveStart"
    private(set) var archiveAfter: TodayArchiveAfter
    /// Tabs used before then count from then.
    @ObservationIgnored private(set) var archiveStart: Date

    /// One of `archiveChoices`. A shorter time counts from now, as on the Mac: it never closes a pile of tabs at once.
    public var archiveID: String {
        get { archiveAfter.rawValue }
        set { setArchive(TodayArchiveAfter(rawValue: newValue) ?? archiveAfter) }
    }

    func setArchive(_ choice: TodayArchiveAfter, now: Date = Date()) {
        if choice.seconds ?? .infinity < archiveAfter.seconds ?? .infinity {
            archiveStart = now
            defaults.set(now.timeIntervalSinceReferenceDate, forKey: Self.archiveStartKey)
        }
        archiveAfter = choice
        defaults.set(choice.rawValue, forKey: Self.archiveKey)
    }

    // MARK: Light and dark (`PhoneAppLook`)

    private static let lookKey = "browser.look", websitesMatchKey = "browser.websitesMatch"
    public var look: AppLook { didSet { defaults.set(look.rawValue, forKey: Self.lookKey) } }
    /// Websites are shown in it too.
    public var websitesMatch: Bool { didSet { defaults.set(websitesMatch, forKey: Self.websitesMatchKey) } }

    #if !os(Linux)
    public func look(of url: URL?, profile: UUID?) -> SiteLook { SiteLook(url, answer: profile.flatMap { blocking.isDark(on: url, profile: $0) }, matches: websitesMatch) }

    /// For all of the site's pages. System: as the app is.
    public func setLook(_ look: AppLook, of url: URL?, profile: UUID) { blocking.setDark(look == .system ? nil : look == .dark, on: url, profile: profile) }
    #endif

    // MARK: Search

    private static let engineKey = "browser.searchEngine", suggestsKey = "browser.suggestions"
    /// (Where it was before it was one of `PhoneChoices`.)
    private static func fillInChoices(_ kept: inout PhoneStore.Kept?, _ store: PhoneStore, _ defaults: UserDefaults) {
        let isNew = kept?.fillInShelf() == true
        guard kept?.fillInChoices(engine: defaults.string(forKey: engineKey)) == true || isNew, let kept else { return }
        store.keep(kept.sidebar.kept, shelf: kept.shelf, records: kept.records, state: kept.state)
    }
    private static func fresh(_ defaults: UserDefaults) -> PhoneSidebar {
        var new = PhoneSidebar()
        new.choices.engine = defaults.string(forKey: engineKey).flatMap(SearchEngine.init(rawValue:)) ?? .google
        return new
    }
    private var engine: SearchEngine { sidebar.choices.engine }
    /// What is typed goes to the search engine for its suggestions (never addresses, numbers or what looks like a password).
    public var suggests: Bool { didSet { defaults.set(suggests, forKey: Self.suggestsKey) } }

    public nonisolated struct Engine: Hashable, Identifiable, Sendable {
        public let id: String
        public let name: String
    }
    public static let engines = SearchEngine.allCases.map { Engine(id: $0.rawValue, name: $0.displayName) }
    public var engineID: String {
        get { engine.rawValue }
        set {
            let new = SearchEngine(rawValue: newValue) ?? engine
            change { $0.choices.engine = new }
            // (For a sidebar that can't be read one day.)
            defaults.set(new.rawValue, forKey: Self.engineKey)
        }
    }

    /// "Ask AI with". The empty one: nobody.
    public var askID: String {
        get { sidebar.askID }
        set { change { $0.askID = newValue } }
    }
    /// Not for an address: that is where the person goes.
    private func asked(_ text: String) -> AskAIDestination? { PhonePageRules.typed(text.trimmingCharacters(in: .whitespacesAndNewlines)) == nil ? sidebar.choices.destination(for: text) : nil }

    /// At once, from what the phone knows. `suggestions` as `suggest` answered for this text or the start of it.
    public func rows(for text: String, suggestions: [String] = []) async -> [PhoneSearchRow] {
        // Private: only what is open there, and where the text itself leads.
        guard !sidebar.isPrivate else { return PhoneSearch.rows(for: text, in: sidebar, hits: [], sites: sync.searches, ask: asked(text), engine: engine) }
        let hits = await store.search(text, profile: sidebar.space.profile, limit: HistorySuggestions.fetchLimit)
        return PhoneSearch.rows(for: text, in: sidebar, hits: hits, suggestions: suggestions, others: sync.others, sites: sync.searches, ask: asked(text), engine: engine)
    }

    /// The same for a site that was chosen with its word. Nothing of that is asked anywhere before the person goes there.
    public func rows(for text: String, in site: PhoneSiteSearch) -> [PhoneSearchRow] { PhoneSearch.rows(for: text, in: site, engine: engine) }

    /// "yt"
    public func site(for word: String) -> PhoneSiteSearch? { PhoneSearch.site(for: word, in: sync.searches) }

    #if !os(Linux)
    /// Asks the search engine, when what is typed may go there.
    public func suggest(for text: String) async -> [String] {
        let query = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard suggests, !sidebar.isPrivate, SearchSuggestionPolicy.verdict(for: query) == .send, let template = engine.suggestionTemplate,
              let url = AddressResolver.searchURL(for: query, template: template), case .suggestions(let list) = await SearchSuggestionFetcher.fetch(url, for: query, userAgent: Self.userAgent) else { return [] }
        return list
    }
    #endif

    /// Words that are held on a page, looked for with the person's search engine: one line of at most 1000 characters, as on the Mac. Nil: nothing but blanks.
    public func searchURL(forHeld words: String) -> URL? {
        let line = words.prefix(20_000).split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return line.isEmpty ? nil : AddressResolver.searchURL(for: String(line.prefix(1000)), template: engine.template)
    }
    public var engineName: String { engine.displayName }

    /// What Return does: the first row.
    public func url(for text: String) -> URL? { PhonePageRules.typed(text) ?? AddressResolver.searchURL(for: text, template: engine.template) }
}
