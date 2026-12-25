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
        let kept = store.kept()
        sidebar = kept?.sidebar ?? PhoneSidebar()
        sync = PhoneSync(transport: transport, store: store, phoneName: phoneName, machine: machine)
        self.feeds = feeds ?? PhoneFeeds()
        self.icons = icons ?? PhoneIcons(folder: nil)
        engine = defaults.string(forKey: Self.engineKey).flatMap(SearchEngine.init(rawValue:)) ?? .google
        suggests = defaults.object(forKey: Self.suggestsKey) as? Bool ?? true
        openDevices = Set(defaults.stringArray(forKey: Self.openDevicesKey) ?? [])
        // (Never an empty one instead: sync would take it for tabs the person deleted.)
        sync.sidebar = { [unowned self] in sidebar }
        sync.setSidebar = { [unowned self] in sidebar = $0 }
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
            let kept = store.kept()
            if let kept {
                // What was opened meanwhile comes along.
                let meanwhile = sidebar.allOfToday(in: sidebar.current)
                sidebar = kept.sidebar
                sidebar.putBack(meanwhile)
            }
            store.keep(sidebar)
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
        guard new != sidebar else { return answer }
        sidebar = new
        sync.sidebarChanged()
        if saving == nil {
            saving = Task { [weak self] in
                try? await Task.sleep(for: .seconds(1))
                if !Task.isCancelled { self?.saveNow() }
            }
        }
        return answer
    }

    private func saveNow() {
        saving?.cancel()
        saving = nil
        store.keep(sidebar)
    }

    // MARK: Other devices (`PhoneOpenTabs`)

    private static let openDevicesKey = "browser.openDevices"
    /// Those whose tabs are unfolded, by id.
    public var openDevices: Set<String> { didSet { defaults.set(openDevices.sorted(), forKey: Self.openDevicesKey) } }

    // MARK: Search

    private static let engineKey = "browser.searchEngine", suggestsKey = "browser.suggestions"
    private var engine: SearchEngine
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
            engine = SearchEngine(rawValue: newValue) ?? engine
            defaults.set(engine.rawValue, forKey: Self.engineKey)
        }
    }

    /// At once, from what the phone knows. `suggestions` as `suggest` answered for this text or the start of it.
    public func rows(for text: String, suggestions: [String] = []) async -> [PhoneSearchRow] {
        let hits = await store.search(text, profile: sidebar.space.profile, limit: HistorySuggestions.fetchLimit)
        return PhoneSearch.rows(for: text, in: sidebar, hits: hits, suggestions: suggestions, others: sync.others, engine: engine)
    }

    #if !os(Linux)
    /// Asks the search engine, when what is typed may go there.
    public func suggest(for text: String) async -> [String] {
        let query = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard suggests, SearchSuggestionPolicy.verdict(for: query) == .send, let template = engine.suggestionTemplate,
              let url = AddressResolver.searchURL(for: query, template: template), case .suggestions(let list) = await SearchSuggestionFetcher.fetch(url, for: query, userAgent: Self.userAgent) else { return [] }
        return list
    }
    #endif

    /// What Return does: the first row.
    public func url(for text: String) -> URL? { PhonePageRules.typed(text) ?? AddressResolver.searchURL(for: text, template: engine.template) }
}
