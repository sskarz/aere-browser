//
//  PhoneChoices.swift
//  AereBrowserKit
//
//  (iPhone browser, 2026-12-26) What the person chose that is the same on all of their devices: the search engine, the words that search a site, and the
//  Flight Paths. The phone's side of `SyncChoices` on the Mac. They are a part of the sidebar's value, so that they are always written together with what
//  sync knows about them: read apart, a list that is older or lost would look like words the person deleted.
//

import Foundation

nonisolated struct PhoneChoices: Codable, Equatable, Sendable {
    var engine = SearchEngine.google
    var searches = SiteSearchEngine.defaults
    var paths: [FlightPath] = []
    /// Where a link no path is for goes: the Mac's Paper Plane window without one. The phone only keeps it.
    var fallback: UUID?
    /// Links pressed in a page take their Flight Path too.
    var pathsInAere = false
    /// "Ask AI with", as `AskProvider.synced` writes it. Nil: nobody.
    var ask: String?
    /// The Mac's shortcuts that were changed, by their id. The phone has none and only keeps them, or it would seem to delete them.
    var shortcuts: [String: String] = [:]

    /// A link that one goes for opens in its Space. One without a Space opens in a Paper Plane window on the Mac, and as any other link here.
    nonisolated struct FlightPath: Codable, Equatable, Identifiable, Sendable {
        var id: UUID
        /// `ATCMatchKind`. One this version doesn't know stays as it is, and matches nothing.
        var match: String
        var pattern: String
        var space: UUID?
        var isOn = true
    }

    /// The names of the Mac's settings in iCloud (`SyncChoices`). They never change.
    private enum Name { static let engine = "searchEngine", fallback = "flightPathFallback", pathsInAere = "flightPathsInAere", ask = "askProvider" }

    // MARK: Sync

    func syncEntities() -> [SyncEntity] {
        var all = [SyncEntity(kind: .choice, id: Name.engine, fields: ["value": engine.rawValue]), SyncEntity(kind: .choice, id: Name.fallback, fields: ["space": fallback?.uuidString]),
                   SyncEntity(kind: .choice, id: Name.pathsInAere, fields: ["value": pathsInAere ? "1" : "0"])]
        if let ask { all.append(SyncEntity(kind: .choice, id: Name.ask, fields: ["value": withoutSignIn(ask)])) }
        all += searches.map { search in
            SyncEntity(kind: .keyword, id: search.id.uuidString, fields: ["keyword": search.keyword, "name": search.name, "template": SiteSearchEngine.withoutSignIn(search.template)],
                       list: SyncKind.keyword.rawValue, isShipped: SiteSearchEngine.defaults.contains(search))
        }
        all += shortcuts.sorted { $0.key < $1.key }.map { SyncEntity(kind: .shortcut, id: $0.key, fields: ["keys": $0.value]) }
        all += paths.map { path in
            SyncEntity(kind: .route, id: path.id.uuidString, fields: ["match": path.match, "pattern": path.pattern, "space": path.space?.uuidString, "on": path.isOn ? "1" : "0"], list: SyncKind.route.rawValue)
        }
        return all
    }

    private static let first = PhoneChoices().syncEntities()
    /// As every phone starts. (The words are one thing: who changed one has chosen them all.)
    func isUntouched(_ entity: SyncEntity) -> Bool { entity.kind == .keyword ? searches == SiteSearchEngine.defaults : entity.kind == .choice && Self.first.contains(entity) }

    mutating func apply(_ plan: SyncPlan) {
        /// A list with what the plan puts in and takes out, in the plan's order.
        func changed<Thing>(_ old: [Thing], _ kind: SyncKind, id: (Thing) -> UUID, make: (SyncEntity, UUID, Thing?) -> Thing?) -> [Thing] {
            let gone = Set(plan.removals.filter { $0.kind == kind }.map(\.id))
            var list = old.filter { !gone.contains(id($0).uuidString) }
            for put in plan.puts where put.kind == kind {
                guard let place = UUID(uuidString: put.id) else { continue }
                let index = list.firstIndex { id($0) == place }
                guard let new = make(put, place, index.map { list[$0] }) else { continue }
                if let index { list[index] = new } else { list.append(new) }
            }
            guard let order = plan.lists[kind.rawValue]?.compactMap(UUID.init(uuidString:)) else { return list }
            return PhoneSidebar.order(list.map(id), following: order).compactMap { wanted in list.first { id($0) == wanted } }
        }
        for put in plan.puts {
            switch (put.kind, put.id) {
            case (.choice, Name.engine): engine = put["value"].flatMap(SearchEngine.init(rawValue:)) ?? engine
            case (.choice, Name.fallback): fallback = put["space"].flatMap(UUID.init(uuidString:))
            case (.choice, Name.pathsInAere): pathsInAere = put["value"] == "1"
            case (.choice, Name.ask): if let new = put["value"], ask.map(withoutSignIn) != new { ask = new }
            case (.shortcut, let id): shortcuts[id] = put["keys"]
            default: break
            }
        }
        for removal in plan.removals where removal.kind == .shortcut { shortcuts[removal.id] = nil }
        if plan.removals.contains(where: { $0.kind == .choice && $0.id == Name.ask }) { ask = nil }
        // (What another device wrote is checked as if it was typed here.)
        searches = SiteSearchEngine.sound(changed(searches, .keyword, id: \.id) { put, id, old in
            guard let keyword = put["keyword"], let name = put["name"], var template = put["template"] else { return nil }
            // A name and password in the address stay on the device they were written on.
            if let own = old?.template, SiteSearchEngine.withoutSignIn(own) == template { template = own }
            return SiteSearchEngine(id: id, keyword: keyword, name: String(SharedSpaceText.line(name).prefix(SiteSearchEngine.maxNameLength)), template: template)
        })
        paths = changed(paths, .route, id: \.id) { put, id, _ in
            guard let match = put["match"], let pattern = put["pattern"] else { return nil }
            return FlightPath(id: id, match: match, pattern: pattern, space: put["space"].flatMap(UUID.init(uuidString:)), isOn: put["on"] != "0")
        }
    }

    private func withoutSignIn(_ ask: String) -> String { AskProvider.fromSync(ask).flatMap { AskProvider.synced($0.provider, customTemplate: $0.customTemplate ?? "") } ?? ask }

    // MARK: Asking an AI

    var askProvider: AskProvider { ask.flatMap(AskProvider.fromSync)?.provider ?? .none }

    /// Where a question goes: the provider's own site, signed in as the person is there.
    func destination(for question: String) -> AskAIDestination? {
        guard let (provider, template) = ask.flatMap(AskProvider.fromSync) else { return nil }
        return AskAI.destination(for: question, provider: provider, customTemplate: template ?? "")
    }

    // MARK: Flight Paths

    /// The Space a link pressed on `page`, in `space`, opens in. Nil: as any other. The Mac's rule (`AirTrafficControl.inAppRoute`).
    func space(for url: URL, from page: URL?, in space: UUID?, isThere: (UUID) -> Bool) -> UUID? {
        guard pathsInAere, let site = PhoneSites.site(of: url), site != PhoneSites.site(of: page) else { return nil }
        let there = self.space(for: url, isThere: isThere)
        return there == space ? nil : there
    }

    /// The first one that fits. One that leads to a Space that is gone is passed over.
    func space(for url: URL, isThere: (UUID) -> Bool) -> UUID? {
        guard ["http", "https"].contains(url.scheme?.lowercased()) else { return nil }
        return paths.first { path in
            guard path.isOn, path.space.map(isThere) ?? true, let kind = ATCMatchKind(rawValue: path.match), let pattern = try? AirTrafficControl.validated(path.pattern, kind: kind) else { return false }
            return AirTrafficControl.matches(kind, pattern: pattern, url: url)
        }?.space
    }
}

// MARK: - Changed by the person

/// A word for a site, as Settings shows it.
public nonisolated struct PhoneSearchWord: Equatable, Identifiable, Sendable {
    public var id: UUID?
    public var keyword = ""
    public var name = ""
    /// With %s where the words go.
    public var address = ""
    public init() {}
    init(_ engine: SiteSearchEngine) { (id, keyword, name, address) = (engine.id, engine.keyword, engine.name, engine.template) }
}

/// A Flight Path, as Settings shows it.
public nonisolated struct PhoneFlightPath: Equatable, Identifiable, Sendable {
    public nonisolated enum Match: String, CaseIterable, Identifiable, Sendable {
        case host, prefix, regex
        public var id: Self { self }
        public var name: String {
            switch self {
            case .host: "Site"
            case .prefix: "Address starts with"
            case .regex: "Pattern"
            }
        }
    }
    public var id: UUID?
    public var match = Match.host
    public var pattern = ""
    /// Nil: a Paper Plane window on the Mac.
    public var space: UUID?
    public var isOn = true
    public init() {}
    /// Nil: a kind only a newer Aere knows.
    init?(_ path: PhoneChoices.FlightPath) {
        guard let match = Match(rawValue: path.match) else { return nil }
        (id, self.match, pattern, space, isOn) = (path.id, match, SharedSpaceText.line(path.pattern), path.space, path.isOn)
    }
}

extension PhoneSidebar {
    public nonisolated var searchWords: [PhoneSearchWord] { choices.searches.map(PhoneSearchWord.init) }

    /// What is wrong with it, or nil: it is kept.
    public mutating func keep(_ word: PhoneSearchWord) -> String? {
        var address = word.address.trimmingCharacters(in: .whitespacesAndNewlines)
        if !address.isEmpty, !address.contains("://") { address = "https://" + address }
        switch SiteSearchEngine.validated(keyword: word.keyword, name: word.name, template: address, existing: choices.searches, replacing: word.id) {
        case .failure(let problem): return problem.message
        case .success(let new): if let index = choices.searches.firstIndex(where: { $0.id == new.id }) { choices.searches[index] = new } else { choices.searches.append(new) }
        }
        return nil
    }

    public mutating func deleteSearchWord(_ id: UUID) { choices.searches.removeAll { $0.id == id } }

    /// Who can be asked. The empty one: nobody. (The person's own address is written on a Mac.)
    public nonisolated var askChoices: [(id: String, name: String)] {
        [("", "Nobody")] + AskProvider.allCases.filter { $0 != .none && $0 != .custom }.map { ($0.rawValue, $0.title) }
            + (choices.askProvider == .custom ? [(choices.ask ?? "", choices.destination(for: "a")?.providerName ?? "Custom")] : [])
    }
    public var askID: String {
        get { askChoices.contains { $0.id == choices.ask } ? choices.ask ?? "" : "" }
        set { choices.ask = newValue.isEmpty ? nil : newValue }
    }

    public nonisolated var flightPaths: [PhoneFlightPath] { choices.paths.compactMap(PhoneFlightPath.init) }
    public nonisolated var takesPathsInAere: Bool { choices.pathsInAere }
    public mutating func setTakesPathsInAere(_ on: Bool) { choices.pathsInAere = on }

    /// What is wrong with it, or nil: it is kept.
    public mutating func keep(_ path: PhoneFlightPath) -> String? {
        guard let kind = ATCMatchKind(rawValue: path.match.rawValue) else { return nil }
        do {
            let new = PhoneChoices.FlightPath(id: path.id ?? UUID(), match: kind.rawValue, pattern: try AirTrafficControl.validated(path.pattern, kind: kind), space: path.space, isOn: path.isOn)
            if let index = choices.paths.firstIndex(where: { $0.id == new.id }) { choices.paths[index] = new } else { choices.paths.append(new) }
            return nil
        } catch { return error.localizedDescription }
    }

    public mutating func deleteFlightPath(_ id: UUID) { choices.paths.removeAll { $0.id == id } }

    /// The first one that fits counts, so their order does. `places`: of `flightPaths`.
    public mutating func moveFlightPaths(_ ids: [UUID], before target: UUID?) {
        let moved = choices.paths.filter { ids.contains($0.id) }
        choices.paths.removeAll { ids.contains($0.id) }
        choices.paths.insert(contentsOf: moved, at: choices.paths.firstIndex { $0.id == target } ?? choices.paths.count)
    }

    /// The Space a page from another device or app opens in, whatever is chosen for links in pages. Nil: where the person is.
    public nonisolated func path(for url: URL) -> PhoneSpace? { choices.space(for: url, isThere: { space in keptSpaces.contains { $0.id == space } }).flatMap(space(_:)) }

    /// The other Space a link that was pressed on a tab's page opens in. Nil: as any other. Private tabs keep to themselves.
    public nonisolated func path(for url: URL, from item: PhoneItem, on page: URL?) -> PhoneSpace? {
        guard !isPrivate(item) else { return nil }
        return choices.space(for: url, from: page, in: item.section == .favorite ? current : item.space, isThere: { space in keptSpaces.contains { $0.id == space } }).flatMap(space(_:))
    }
}

/// The Mac's own keeps them in its database. Here it is only the name of its rules (`FlightPathRule`).
nonisolated enum AirTrafficControl {}

nonisolated extension SiteSearchEngine {
    /// Each checked as if it was typed, one for each word.
    static func sound(_ all: [SiteSearchEngine]) -> [SiteSearchEngine] {
        var sound: [SiteSearchEngine] = []
        for one in all.prefix(maxCount) where !sound.contains(where: { $0.id == one.id }) {
            if case .success(let good) = validated(keyword: one.keyword, name: one.name, template: one.template, existing: sound, replacing: one.id) { sound.append(good) }
        }
        return sound
    }
}
