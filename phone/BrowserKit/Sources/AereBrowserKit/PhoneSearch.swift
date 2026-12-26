//
//  PhoneSearch.swift
//  AereBrowserKit
//
//  (iPhone browser) What the search page offers for what is typed, in the Mac's order: an address or the visited site the text starts, then the
//  search, then what is open or pinned, then suggestions and History. What was typed as a search is searched first.
//

import Foundation

public nonisolated struct PhoneSearchRow: Equatable, Identifiable, Sendable {
    public nonisolated enum Kind: Sendable { case address, site, search, suggestion, tab, elsewhere, history, inSite, siteSearch, ask }
    public nonisolated enum Action: Equatable, Sendable { case show(UUID), open(URL), search(PhoneSiteSearch)
        /// `copied`: the provider's address can't carry the question, so the person pastes it.
        case ask(URL, copied: String?)
    }

    public let kind: Kind
    public let title: String
    public let detail: String
    public let action: Action
    /// The page's, for its icon.
    public var page: URL?
    public var id: String {
        switch action {
        case .show(let id): "tab \(id)"
        case .open(let url): "\(kind) \(url.absoluteString)"
        case .search(let site): "in \(site.id)"
        case .ask: "ask"
        }
    }
}

public nonisolated enum PhoneSearch {
    static let maxRows = 8

    /// `hits`: from History, best first. `suggestions`: the search engine's. `others`: the person's other devices.
    static func rows(for text: String, in sidebar: PhoneSidebar, hits: [HistoryHit], suggestions: [String] = [], others: [SyncTabDevice] = [], sites: [SiteSearchEngine] = [], ask: AskAIDestination? = nil, engine: SearchEngine) -> [PhoneSearchRow] {
        let query = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return start(sidebar) }
        var rows: [PhoneSearchRow] = []
        var offered = Set<String>()
        /// Whether it wasn't there yet.
        func note(_ url: URL) -> Bool { offered.insert(HistorySuggestions.pageKey(url)).inserted }

        // Only tabs of the profile the person is in: another one's page would open with other sign-ins.
        let profile = sidebar.space.profile
        let tabs = sidebar.items.filter { $0.kind == .tab && sidebar.profile(of: $0)?.id == profile && $0.id != sidebar.selected?.id }
        func row(_ item: PhoneItem) -> PhoneSearchRow {
            let place = switch item.section {
            case .favorite: "Favorite"
            case .pinned: "Pinned in \(item.space.flatMap(sidebar.space(_:))?.name ?? "")"
            case .today: "Open in \(item.space.flatMap(sidebar.space(_:))?.name ?? "")"
            }
            return PhoneSearchRow(kind: .tab, title: item.shownTitle, detail: place, action: .show(item.id), page: item.address)
        }
        /// The tab that shows just this page already.
        func open(_ url: URL) -> PhoneItem? {
            let key = HistorySuggestions.pageKey(url)
            return tabs.first { $0.address.map(HistorySuggestions.pageKey) == key }
        }

        let search = AddressResolver.searchURL(for: query, template: engine.template).map {
            PhoneSearchRow(kind: .search, title: query, detail: "Search \(engine.displayName)", action: .open($0))
        }
        // Its first word is one for a site.
        if let inSite = siteSearch(query, in: sites) { rows.append(inSite) }
        if let url = PhonePageRules.typed(query) {
            _ = note(url)
            // (A `#section` that no tab is at is still to be gone to.)
            let tab = url.fragment == nil ? open(url) : tabs.first { $0.address == url }
            rows.append(tab.map(row) ?? PhoneSearchRow(kind: .address, title: URLDisplay.host(of: url), detail: "Open this address", action: .open(url), page: url))
        } else if let top = HistorySuggestions.topSite(for: query, in: hits) {
            _ = note(top.url)
            let title = hits.first { HistorySuggestions.pageKey($0.url) == HistorySuggestions.pageKey(top.url) }?.title ?? ""
            rows.append(open(top.url).map(row) ?? PhoneSearchRow(kind: .site, title: title.isEmpty ? URLDisplay.host(of: top.url) : title, detail: URLDisplay.host(of: top.url),
                                                                 action: .open(top.url), page: top.url))
        }
        if let search { rows.append(search) }
        if let ask { rows.append(PhoneSearchRow(kind: .ask, title: "Ask \(ask.providerName)", detail: ask.question, action: .ask(ask.url, copied: ask.needsPaste ? ask.question : nil), page: ask.url)) }
        if let site = site(for: query, in: sites) { rows.append(PhoneSearchRow(kind: .siteSearch, title: "Search \(site.name)", detail: site.keyword, action: .search(site), page: site.page)) }
        // `readme.md` is searched first, with its address one row down.
        if let url = AddressResolver.searchFirstAddress(from: query), note(url) {
            rows.append(PhoneSearchRow(kind: .address, title: "Open \(URLDisplay.host(of: url))", detail: "As an address", action: .open(url), page: url))
        }

        let words = query.lowercased().split(whereSeparator: \.isWhitespace)
        func isMeant(_ title: String, _ url: URL?) -> Bool {
            let text = (title + " " + (url?.absoluteString ?? "")).lowercased()
            return words.allSatisfy { text.contains($0) }
        }
        let matching = tabs.filter { isMeant($0.shownTitle, $0.address) }
        for item in (matching.filter { $0.section == .today } + matching.filter { $0.section != .today }).prefix(3) {
            guard !rows.contains(where: { $0.action == .show(item.id) }) else { continue }
            if let url = item.address { _ = note(url) }
            rows.append(row(item))
        }

        // On another device, in a Space of this profile: its page would open with these sign-ins there, too.
        let spaces = sidebar.spaces.map(\.id.uuidString), own = sidebar.spaces.filter { $0.profile == profile }.map(\.id.uuidString)
        let far = own.flatMap { space in others.open(in: space, of: spaces).flatMap { device in device.tabs.map { (device.name, $0) } } }
        let here = Set((tabs + [sidebar.selected].compactMap { $0 }).compactMap(\.address).map(HistorySuggestions.pageKey))
        let most = rows.count + 2
        for (device, tab) in far where rows.count < most && isMeant(tab.title, tab.url) && !here.contains(HistorySuggestions.pageKey(tab.url)) && note(tab.url) {
            rows.append(PhoneSearchRow(kind: .elsewhere, title: tab.shownTitle, detail: "On \(device)", action: .open(tab.url), page: tab.url))
        }

        let pages = HistorySuggestions.clean(hits).filter { note($0.url) }.map {
            PhoneSearchRow(kind: .history, title: $0.title.isEmpty ? URLDisplay.host(of: $0.url) : $0.title, detail: URLDisplay.host(of: $0.url), action: .open($0.url), page: $0.url)
        }
        var said = Set([query.lowercased()])
        let words2 = suggestions.filter { said.insert($0.lowercased()).inserted }.compactMap { text in
            AddressResolver.searchURL(for: text, template: engine.template).map { PhoneSearchRow(kind: .suggestion, title: text, detail: "Search \(engine.displayName)", action: .open($0)) }
        }
        // Two suggestions for each page from History, and whatever one doesn't fill is the other's.
        let room = max(0, maxRows - rows.count)
        let ofPages = min(pages.count, max(room / 3, room - words2.count))
        return rows + words2.prefix(room - ofPages) + pages.prefix(ofPages)
    }

    /// Nothing is typed yet: what is open in this Space, the newest first, then its Favorites.
    private static func start(_ sidebar: PhoneSidebar) -> [PhoneSearchRow] {
        let space = sidebar.space
        let open = sidebar.today(in: space.id).filter { $0.url != nil && $0.id != space.selected }.sorted { $0.used > $1.used }.prefix(4)
        return (open + sidebar.favorites(of: space.profile).filter { $0.id != space.selected }.prefix(4)).map {
            PhoneSearchRow(kind: .tab, title: $0.shownTitle, detail: $0.section == .favorite ? "Favorite" : "Open in \(space.name)", action: .show($0.id), page: $0.address)
        }
    }
}
