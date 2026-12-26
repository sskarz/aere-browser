//
//  SpotlightIndexer.swift
//  Aere Browser
//
//  (Gap round 2026-12-10) Spotlight: pinned tabs, Favorites and Note titles (and, when asked, open Today tabs) of every
//  persistent profile are put in the system index, so ⌘Space finds them. OFF by default (Settings ▸ General,
//  `aere.spotlight.enabled`; open tabs `aere.spotlight.includeOpenTabs`, also off). Switching it off deletes everything
//  this app indexed; deleting a profile deletes its domain; an incognito window is never indexed (it is another
//  Workspace, which the indexer never sees). Only titles, addresses and the Space's name are indexed: never a note's
//  text or a page's content.
//
//  The indexer follows the Workspace like a window does (`WorkspaceObserver`), debounced (no index work per keystroke in
//  a note) and diffing against what it last sent. `CoreSpotlightSink` talks to the system and exists only in the real
//  app; tests get `RecordingSpotlightSink` (nothing reaches Spotlight).
//
//  A Spotlight result comes back as an `NSUserActivity` (`CSSearchableItemActionType`) carrying the item's identifier,
//  `aere/<profile uuid>/<kind>/<item uuid>`; `SpotlightIndexer.open(identifier:)` selects the item in its Space, or opens
//  the address of a tab removed moments ago.
//

import AppKit
import CoreSpotlight
import Foundation
import UniformTypeIdentifiers

nonisolated struct SpotlightItem: Equatable, Sendable {
    enum Kind: String, Sendable { case favorite, pinned, tab, note }

    let identifier: String
    let domain: String
    let kind: Kind
    let title: String
    let detail: String
    let url: URL?

    static func identifier(profile: UUID, kind: Kind, item: UUID) -> String {
        "aere/\(profile.uuidString)/\(kind.rawValue)/\(item.uuidString)"
    }

    static func domain(profile: UUID) -> String { "aere.\(profile.uuidString)" }

    /// Parses an identifier made by `identifier(profile:kind:item:)`.
    static func parse(_ identifier: String) -> (profile: UUID, kind: Kind, item: UUID)? {
        let parts = identifier.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 4, parts[0] == "aere", let profile = UUID(uuidString: parts[1]),
              let kind = Kind(rawValue: parts[2]), let item = UUID(uuidString: parts[3]) else { return nil }
        return (profile, kind, item)
    }
}

@MainActor
protocol SpotlightIndexSink: AnyObject {
    func index(_ items: [SpotlightItem])
    func delete(identifiers: [String])
    func deleteDomains(_ domains: [String])
    func deleteAll()
}

/// The real index (real app only).
@MainActor
final class CoreSpotlightSink: SpotlightIndexSink {
    private let index = CSSearchableIndex(name: "\(Bundle.main.bundleIdentifier ?? "aere").index")

    func index(_ items: [SpotlightItem]) {
        let searchable = items.map { item -> CSSearchableItem in
            let attributes = CSSearchableItemAttributeSet(contentType: item.kind == .note ? .text : .url)
            attributes.title = item.title
            attributes.contentDescription = item.detail
            attributes.contentURL = item.url.map(URLDisplay.withoutCredentials)
            let item = CSSearchableItem(uniqueIdentifier: item.identifier, domainIdentifier: item.domain,
                                        attributeSet: attributes)
            item.expirationDate = .distantFuture
            return item
        }
        index.indexSearchableItems(searchable) { _ in }
    }

    func delete(identifiers: [String]) { index.deleteSearchableItems(withIdentifiers: identifiers) { _ in } }
    func deleteDomains(_ domains: [String]) { index.deleteSearchableItems(withDomainIdentifiers: domains) { _ in } }
    func deleteAll() { index.deleteAllSearchableItems { _ in } }
}

/// What the XCTest host / `--ui-testing` uses: remembers what would have been sent, sends nothing.
@MainActor
final class RecordingSpotlightSink: SpotlightIndexSink {
    private(set) var items: [String: SpotlightItem] = [:]
    private(set) var deletedIdentifiers: [String] = []
    private(set) var deletedDomains: [String] = []
    private(set) var deleteAllCount = 0
    /// Batches / items handed to `index` (a note typed into must not make many).
    private(set) var indexCalls = 0
    private(set) var indexedItemCount = 0

    func index(_ items: [SpotlightItem]) {
        indexCalls += 1
        indexedItemCount += items.count
        for item in items { self.items[item.identifier] = item }
    }

    func delete(identifiers: [String]) {
        deletedIdentifiers.append(contentsOf: identifiers)
        for id in identifiers { items[id] = nil }
    }

    func deleteDomains(_ domains: [String]) {
        deletedDomains.append(contentsOf: domains)
        items = items.filter { !domains.contains($0.value.domain) }
    }

    func deleteAll() {
        deleteAllCount += 1
        items.removeAll()
    }

    func titles(of kind: SpotlightItem.Kind) -> [String] {
        items.values.filter { $0.kind == kind }.map(\.title).sorted()
    }
}

@MainActor
final class SpotlightIndexer {
    /// Seconds between a change and the index work it causes (tests set 0 for inline work, or a short delay).
    static var defaultDebounce: TimeInterval = 0.6

    let sink: SpotlightIndexSink
    var debounce = SpotlightIndexer.defaultDebounce
    private weak var workspace: Workspace?
    private var watcher: Watcher?
    private var settingsObserver: NSObjectProtocol?
    private var timer: Timer?
    private var indexed: [String: SpotlightItem] = [:]
    private var knownProfiles: Set<UUID> = []
    private var wasEnabled = false
    private var isTrackingTitles = false
    private var isStopped = false
    /// Tabs removed from the index lately, by item id: a stale Spotlight result still opens their address (#1205).
    private var recentlyRemoved: [UUID: URL] = [:]
    private var removalOrder: [UUID] = []
    /// How many times the indexer looked at the workspace (a note typed into must cost one, not one per key).
    private(set) var flushCount = 0

    init(workspace: Workspace, sink: SpotlightIndexSink) {
        self.workspace = workspace
        self.sink = sink
        let watcher = Watcher(owner: self)
        self.watcher = watcher
        workspace.addObserver(watcher)
        settingsObserver = NotificationCenter.default.addObserver(forName: AereSettings.didChangeNotification, object: nil,
                                                                  queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.schedule() }
        }
        schedule()
    }

    /// Stops following the workspace; pending work is done first (a switch turned off a moment ago still deletes).
    func stop() {
        flush()
        isStopped = true
        timer?.invalidate()
        timer = nil
        if let watcher, let workspace { workspace.removeObserver(watcher) }
        watcher = nil
        if let settingsObserver { NotificationCenter.default.removeObserver(settingsObserver) }
        settingsObserver = nil
    }

    func schedule() {
        guard debounce > 0 else { return flush() }
        guard timer == nil else { return }
        timer = Timer.scheduledTimer(withTimeInterval: debounce, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.timer = nil
                self?.flush()
            }
        }
    }

    /// Brings the index in line with the workspace and the settings now.
    func flush() {
        timer?.invalidate()
        timer = nil
        flushCount += 1
        guard let workspace else { return }
        let settings = AereSettings.shared
        guard settings.spotlightEnabled else {
            if wasEnabled || !indexed.isEmpty {
                sink.deleteAll()
                indexed.removeAll()
            }
            wasEnabled = false
            knownProfiles = Set(workspace.profiles.map(\.id))
            return
        }
        wasEnabled = true
        let desired = Dictionary(uniqueKeysWithValues: Self.items(in: workspace, includeOpenTabs: settings.spotlightIncludesOpenTabs)
            .map { ($0.identifier, $0) })

        // A deleted profile's whole domain goes (also anything a crash left behind).
        let profiles = Set(workspace.profiles.map(\.id))
        let gone = knownProfiles.subtracting(profiles)
        if !gone.isEmpty {
            sink.deleteDomains(gone.map { SpotlightItem.domain(profile: $0) })
            indexed = indexed.filter { entry in !gone.contains { SpotlightItem.domain(profile: $0) == entry.value.domain } }
        }
        knownProfiles = profiles

        let removed = indexed.keys.filter { desired[$0] == nil }
        if !removed.isEmpty {
            for id in removed {
                if let old = indexed[id], old.kind == .tab || old.kind == .pinned || old.kind == .favorite, let url = old.url,
                   let parsed = SpotlightItem.parse(id) { remember(url, for: parsed.item) }
                indexed[id] = nil
            }
            sink.delete(identifiers: removed)
        }
        let changed = desired.values.filter { indexed[$0.identifier] != $0 }
        if !changed.isEmpty {
            sink.index(changed.sorted { $0.identifier < $1.identifier })
            for item in changed { indexed[item.identifier] = item }
        }
        trackTitles(of: desired.values, in: workspace)
    }

    /// (#1210) A page's own title arrives after the tab was pinned / indexed and tells the workspace nothing
    /// (`tabDidChangeTitle` only saves Today tabs), so the index kept the old title until some other change. The
    /// indexed tabs' observable page state is watched until its next change, then the indexer looks again (debounced).
    private func trackTitles(of items: Dictionary<String, SpotlightItem>.Values, in workspace: Workspace) {
        guard !isTrackingTitles, !isStopped else { return }
        let states = items.compactMap { item -> TabWebState? in
            guard item.kind != .note, let parsed = SpotlightItem.parse(item.identifier) else { return nil }
            return workspace.items[parsed.item]?.tab?.state
        }
        guard !states.isEmpty else { return }
        isTrackingTitles = true
        withObservationTracking {
            for state in states {
                _ = state.displayTitle
                _ = state.url
            }
        } onChange: { [weak self] in
            // Called before the value changes: look after it did.
            Task { @MainActor in
                self?.isTrackingTitles = false
                guard let self, !self.isStopped else { return }
                self.schedule()
            }
        }
    }

    private func remember(_ url: URL, for item: UUID) {
        if recentlyRemoved[item] == nil { removalOrder.append(item) }
        recentlyRemoved[item] = url
        while removalOrder.count > 50 { recentlyRemoved[removalOrder.removeFirst()] = nil }
    }

    // MARK: What is indexed

    static func items(in workspace: Workspace, includeOpenTabs: Bool) -> [SpotlightItem] {
        var list: [SpotlightItem] = []
        for item in workspace.items.values {
            guard let profile = workspace.profile(item.profileID), !profile.isIncognito else { continue }
            let space = item.spaceID.flatMap { workspace.space($0) }
            let kind: SpotlightItem.Kind
            switch (item.kind, item.section) {
            case (.note, _): kind = .note
            case (.tab, .favorite): kind = .favorite
            case (.tab, .pinned): kind = .pinned
            case (.tab, .today): guard includeOpenTabs else { continue }; kind = .tab
            default: continue
            }
            var detail: String
            var url: URL?
            if kind == .note {
                detail = "Note · \(space?.name ?? profile.name)"
            } else {
                guard let address = item.tab?.state.url ?? item.url, let scheme = address.scheme?.lowercased(),
                      scheme == "http" || scheme == "https", let host = address.host(), !host.isEmpty else { continue }
                url = address
                let place = kind == .favorite ? "Favorite" : (space?.name ?? profile.name)
                detail = "\(host.hasPrefix("www.") ? String(host.dropFirst(4)) : host) · \(place)"
            }
            let title = kind == .note ? (item.title.isEmpty ? NoteDocument.untitled : item.title) : item.displayTitle
            list.append(SpotlightItem(identifier: SpotlightItem.identifier(profile: profile.id, kind: kind, item: item.id),
                                      domain: SpotlightItem.domain(profile: profile.id), kind: kind,
                                      title: String(title.prefix(200)), detail: detail, url: url))
        }
        return list
    }

    // MARK: Opening a result

    /// A Spotlight result was chosen: selects the item in its Space in a window (a new one if none). A tab that was
    /// removed a moment ago opens its address in a new tab; anything else unknown just brings Aere forward.
    @discardableResult
    func open(identifier: String) -> Bool {
        guard let parsed = SpotlightItem.parse(identifier), let workspace else { return false }
        let hub = SystemIntegration.shared
        guard let item = workspace.items[parsed.item], item.profileID == parsed.profile else {
            if let url = recentlyRemoved[parsed.item] { _ = try? IntentActions.openURL(url, in: nil) }
            else if let window = try? hub.windowOrNew() { hub.reveal(window) }
            return true
        }
        guard let window = try? hub.windowOrNew() else { return false }
        // Favorites belong to the profile: shown from any Space of it (the window's own, if it is in that profile).
        let spaceID: UUID?
        if let own = item.spaceID {
            spaceID = own
        } else if window.currentSpace.profileID == item.profileID {
            spaceID = window.currentSpaceID
        } else {
            spaceID = workspace.spaces.first { $0.profileID == item.profileID }?.id
        }
        if let spaceID, window.currentSpaceID != spaceID { window.switchToSpace(spaceID) }
        window.showTabsSide(forOwnTab: item.id)
        window.selectTab(id: item.id)
        hub.reveal(window)
        return true
    }

    // MARK: Observer

    /// Follows the workspace like a window, without being one: it shows nothing, so every window query comes back empty.
    private final class Watcher: WorkspaceObserver {
        private weak var owner: SpotlightIndexer?
        /// Matches no Space (the workspace asks windows which Space they show; #1201).
        let currentSpaceID = UUID()
        var selectedItemID: UUID? { nil }
        var displayedItemIDs: [UUID] { [] }
        var neighbourWarmIDs: Set<UUID> { [] }
        var previewedItemIDs: Set<UUID> { [] }

        init(owner: SpotlightIndexer) { self.owner = owner }

        func workspaceDidChange(_ workspace: Workspace) { owner?.schedule() }
        func workspace(_ workspace: Workspace, shouldSelect itemID: UUID) {}
        func workspace(_ workspace: Workspace, closeRequestedFor itemID: UUID) {}
        func workspace(_ workspace: Workspace, peek url: URL, from itemID: UUID) {}
        func workspace(_ workspace: Workspace, mediaDidChangeFor itemID: UUID) {}
        func workspace(_ workspace: Workspace, noteTitleDidChange id: UUID) { owner?.schedule() }
    }
}

// MARK: - Settings

extension AereSettings {
    static let spotlightEnabledKey = "aere.spotlight.enabled"
    static let spotlightIncludesOpenTabsKey = "aere.spotlight.includeOpenTabs"

    /// Settings ▸ General "Show pinned tabs, Favorites and Notes in Spotlight". Off by default.
    var spotlightEnabled: Bool { defaults.bool(forKey: Self.spotlightEnabledKey) }

    func setSpotlightEnabled(_ on: Bool) {
        guard on != spotlightEnabled else { return }
        defaults.set(on, forKey: Self.spotlightEnabledKey)
        NotificationCenter.default.post(name: Self.didChangeNotification, object: self)
    }

    /// "Include open tabs" (needs the switch above). Off by default.
    var spotlightIncludesOpenTabs: Bool { defaults.bool(forKey: Self.spotlightIncludesOpenTabsKey) }

    func setSpotlightIncludesOpenTabs(_ on: Bool) {
        guard on != spotlightIncludesOpenTabs else { return }
        defaults.set(on, forKey: Self.spotlightIncludesOpenTabsKey)
        NotificationCenter.default.post(name: Self.didChangeNotification, object: self)
    }
}
