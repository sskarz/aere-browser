//
//  Workspace.swift
//  Aere Browser
//
//  The live model behind every browser window: Profiles, Spaces and the sidebar tree (favorites,
//  pinned tabs and folders, Today tabs), plus the tab handles that back tab items. All mutations go
//  through here; each one updates memory, enqueues the matching store write (AereStore, off the main
//  actor) and tells the windows to redraw their sidebars.
//
//  There is one persistent Workspace for the app (backed by SQLite) and one throwaway Workspace per
//  incognito window (no store, a non-persistent data store, no history).
//
//  It also runs the two periodic sweeps:
//    • hibernation — frees the WKWebView of idle background tabs (after saving their interaction state);
//    • auto-archive — moves Today tabs that haven't been looked at for the archive threshold to the archive.
//

import AppKit
import Foundation
import os
import WebKit

@MainActor
final class Profile {
    let id: UUID
    var name: String
    let dataStoreID: UUID?
    let isIncognito: Bool
    var sortOrder: Int
    let createdAt: Date

    init(record: ProfileRecord, isIncognito: Bool) {
        id = record.id
        name = record.name
        dataStoreID = record.dataStoreID
        self.isIncognito = isIncognito
        sortOrder = record.sortOrder
        createdAt = record.createdAt
    }

    var tabProfile: TabProfile { TabProfile(id: id, dataStoreID: dataStoreID, isIncognito: isIncognito) }
    var record: ProfileRecord {
        ProfileRecord(id: id, name: name, dataStoreID: dataStoreID, sortOrder: sortOrder, createdAt: createdAt)
    }
}

@MainActor
final class Space {
    let id: UUID
    var name: String
    var profileID: UUID
    var theme: SpaceTheme
    /// The custom colour blend, or nil for the preset `theme`.
    var color: SpaceColor?
    /// (2026-12-10) One emoji or `sf:<symbol>` (`SpaceIcon`), nil = the coloured dot. Saved through
    /// `AereStore.setSpaceIcon` (schema v21), never part of `SpaceRecord`.
    var icon: String?
    var sortOrder: Int
    var selectedItemID: UUID?
    let createdAt: Date

    init(record: SpaceRecord) {
        id = record.id
        name = record.name
        profileID = record.profileID
        theme = SpaceTheme(rawValue: record.theme) ?? .paper
        color = SpaceColor.decode(record.color)
        sortOrder = record.sortOrder
        selectedItemID = record.selectedItemID
        createdAt = record.createdAt
    }

    var record: SpaceRecord {
        SpaceRecord(id: id, name: name, profileID: profileID, theme: theme.rawValue, sortOrder: sortOrder,
                    selectedItemID: selectedItemID, createdAt: createdAt, color: color?.encoded)
    }
}

@MainActor
final class SidebarItem {
    let id: UUID
    var profileID: UUID
    var spaceID: UUID?
    var section: SidebarSection
    let kind: SidebarItemKind
    var parentID: UUID?
    var sortOrder: Int
    /// Pinned/favorite: the item's home URL. Today: the last committed URL (what restore reopens).
    var url: URL?
    var title: String
    var isExpanded: Bool
    var lastActiveAt: Date
    let createdAt: Date
    /// Saved back/forward list until a tab handle takes it over.
    var interactionState: Data?
    /// (M15a QA) The tab moved to another profile and will load its page again there: the banner its next tab
    /// handle shows (`aere.profileReloadNotice`). Not saved.
    var pendingProfileNotice: ProfileMoveNotice?
    /// The tab backing a `.tab` item (created on demand; it may itself be unloaded).
    var tab: BrowserTabHandle?
    /// (2026-12-12) An agent's tab in a Space of the person's: the profile whose website data, site permissions and
    /// zoom it uses instead of `profileID`'s. Never saved: such a row isn't written to the store, so it doesn't come
    /// back after a relaunch with the person's cookies. Cleared when the person moves the tab to a profile.
    var dataProfileID: UUID?
    /// (Your Machines, step 4b) A page of another Mac's agent: not even that profile's cookies (`TabProfile.guest`). Always
    /// with `dataProfileID`.
    var guestData: UUID?
    /// (2026-12-15) A coming save of where the page moved within itself (`Workspace.tabDidMoveWithinPage`): the tab handle
    /// it is for, when the last one ran and how long it had waited.
    var placeSave: (pendingFor: ObjectIdentifier?, savedAt: Date, delay: TimeInterval) = (nil, .distantPast, 0)
    /// The profile whose website data the tab uses.
    var webDataProfileID: UUID { dataProfileID ?? profileID }

    /// (#800) Where the item sits (container + order). What was last written to the store, nil for an item never
    /// written: a re-numbering saves only the rows whose placement differs from this.
    struct Placement: Equatable {
        var profileID: UUID
        var spaceID: UUID?
        var section: SidebarSection
        var parentID: UUID?
        var sortOrder: Int
    }
    var placement: Placement {
        Placement(profileID: profileID, spaceID: spaceID, section: section, parentID: parentID, sortOrder: sortOrder)
    }
    var savedPlacement: Placement?

    init(record: SidebarItemRecord) {
        id = record.id
        profileID = record.profileID
        spaceID = record.spaceID
        section = record.section
        kind = record.kind
        parentID = record.parentID
        sortOrder = record.sortOrder
        url = record.url.flatMap(URL.init(string:))
        title = record.title
        isExpanded = record.isExpanded
        lastActiveAt = record.lastActiveAt
        createdAt = record.createdAt
        interactionState = record.interactionState
        savedPlacement = placement
    }

    init(id: UUID = UUID(), profileID: UUID, spaceID: UUID?, section: SidebarSection, kind: SidebarItemKind,
         parentID: UUID? = nil, url: URL? = nil, title: String = "", now: Date = Date()) {
        self.id = id
        self.profileID = profileID
        self.spaceID = spaceID
        self.section = section
        self.kind = kind
        self.parentID = parentID
        sortOrder = 0
        self.url = url
        self.title = title
        isExpanded = true
        lastActiveAt = now
        createdAt = now
    }

    var record: SidebarItemRecord {
        SidebarItemRecord(id: id, profileID: profileID, spaceID: spaceID, section: section, kind: kind,
                          parentID: parentID, sortOrder: sortOrder, url: url?.absoluteString, title: title,
                          interactionState: nil, isExpanded: isExpanded, lastActiveAt: lastActiveAt, createdAt: createdAt)
    }

    /// Tabs, (M6) Easels and (M14) Notes can be selected; folders can't.
    var isSelectable: Bool { kind == .tab || kind == .easel || kind == .note }

    /// What the sidebar shows: the live page title, else the saved title, else the host.
    var displayTitle: String {
        if let tab { return tab.state.displayTitle }
        if !title.isEmpty { return title }
        return url?.host() ?? (kind == .folder ? "Folder" : "New Tab")
    }
}

/// (M15a) How a Split View arranges its panes: side by side (M5's only layout), stacked top to bottom, or a grid of
/// two columns (row by row: panes 0 and 1 on top, 2 and 3 below; a third pane alone in its row spans both columns).
nonisolated enum SplitLayout: String, CaseIterable, Sendable {
    case horizontal, vertical, grid

    var title: String {
        switch self {
        case .horizontal: "Side by Side"
        case .vertical: "Stacked"
        case .grid: "Grid"
        }
    }
}

/// A Split View (M5): 2–4 tab items of one Space shown side by side in the page card. Pane order is
/// `itemIDs`; `fractions` are the pane widths (summing to 1). An item is in at most one group.
/// (M15a) `layout` arranges them side by side, stacked (`fractions` are then heights) or in a 2 × 2 grid
/// (`gridFractions`: the left column's width and the top row's height).
@MainActor
final class SplitGroup {
    let id: UUID
    let spaceID: UUID
    var itemIDs: [UUID]
    var fractions: [Double]
    let createdAt: Date
    var layout: SplitLayout
    var gridFractions: [Double]

    nonisolated static let maxPanes = 4
    /// (M15a) The grid's column / row split stays within this range of the card.
    nonisolated static let gridFractionRange = 0.15...0.85

    init(record: SplitGroupRecord) {
        id = record.id
        spaceID = record.spaceID
        // (M15a QA, #311) A stored row can name a tab twice; one pane per tab.
        var seen = Set<UUID>()
        itemIDs = record.itemIDs.filter { seen.insert($0).inserted }
        fractions = record.fractions
        createdAt = record.createdAt
        layout = SplitLayout(rawValue: record.layout) ?? .horizontal
        gridFractions = record.gridFractions
        normalizeFractions()
    }

    init(spaceID: UUID, itemIDs: [UUID], layout: SplitLayout = .horizontal) {
        id = UUID()
        self.spaceID = spaceID
        self.itemIDs = itemIDs
        fractions = Array(repeating: 1 / Double(max(1, itemIDs.count)), count: itemIDs.count)
        createdAt = Date()
        self.layout = layout
        gridFractions = [0.5, 0.5]
    }

    var record: SplitGroupRecord {
        SplitGroupRecord(id: id, spaceID: spaceID, itemIDs: itemIDs, fractions: fractions, createdAt: createdAt,
                         layout: layout.rawValue, gridFractions: gridFractions)
    }

    /// Equal widths when the stored ones don't fit the panes (count changed, bad values).
    func normalizeFractions() {
        let valid = fractions.count == itemIDs.count && fractions.allSatisfy { $0 > 0 && $0.isFinite }
        let total = fractions.reduce(0, +)
        // (M15a QA, #310) Finite values can still overflow when summed (1e308 + 1e308) or underflow when divided
        // (5e-324 / 3): a width of 0 or NaN means equal widths too.
        let normalized = fractions.map { $0 / total }
        if valid, total > 0, total.isFinite, normalized.allSatisfy({ $0 > 0 && $0.isFinite }) {
            fractions = normalized
        } else {
            fractions = Array(repeating: 1 / Double(max(1, itemIDs.count)), count: itemIDs.count)
        }
        // (M15a) Two finite values inside the range, else halves.
        let range = Self.gridFractionRange
        gridFractions = gridFractions.count == 2 && gridFractions.allSatisfy({ $0.isFinite })
            ? gridFractions.map { min(max($0, range.lowerBound), range.upperBound) } : [0.5, 0.5]
    }
}

enum WorkspaceError: LocalizedError, Equatable {
    case emptyName
    case duplicateName(String)
    case nameTooLong
    case lastProfile
    case lastSpace
    case notFound
    case splitFull
    case alreadyInSplit

    var errorDescription: String? {
        switch self {
        case .emptyName: "Give it a name."
        case .duplicateName(let name): "“\(name)” is already taken."
        case .nameTooLong: "Keep it under \(Workspace.maxNameLength) characters."
        case .lastProfile: "Keep at least one profile."
        case .lastSpace: "Keep at least one Space."
        case .notFound: "That no longer exists."
        case .splitFull: "A Split View holds at most \(SplitGroup.maxPanes) tabs."
        case .alreadyInSplit: "That tab is already in this Split View."
        }
    }
}

/// A browser window as the Workspace sees it.
@MainActor
protocol WorkspaceObserver: AnyObject {
    var currentSpaceID: UUID { get }
    var selectedItemID: UUID? { get }
    /// Every item whose page the window is showing: the selected tab, or all panes of its Split View.
    var displayedItemIDs: [UUID] { get }
    /// (#660) The selected tabs of the Spaces either side of the current one, kept loaded for an instant switch.
    var neighbourWarmIDs: Set<UUID> { get }
    /// (#667) The tab whose live page a Space slide is showing in this window right now (not displayed, not warm: neither
    /// the idle sweep nor memory pressure may free it before the slide lands).
    var previewedItemIDs: Set<UUID> { get }
    func workspaceDidChange(_ workspace: Workspace)
    /// A page opened a tab that should come to the front in this window.
    func workspace(_ workspace: Workspace, shouldSelect itemID: UUID)
    /// The page in `itemID` asked to close (window.close()).
    func workspace(_ workspace: Workspace, closeRequestedFor itemID: UUID)
    /// A page shown in this window asked to Peek a link (⇧-click / context menu).
    func workspace(_ workspace: Workspace, peek url: URL, from itemID: UUID)
    /// (2026-12-13) A pinned tab's plain click on another site: show it in Peek. False = nothing was shown (the tab
    /// then follows the link as before).
    func workspace(_ workspace: Workspace, peekPinnedLink url: URL, from itemID: UUID) -> Bool
    /// A tab's media state changed (mini-player); cheaper than a full workspaceDidChange.
    func workspace(_ workspace: Workspace, mediaDidChangeFor itemID: UUID)
    /// (Tips from Cue) A new page came up in a tab this window shows.
    func workspace(_ workspace: Workspace, pageCameIn itemID: UUID)
    /// (M16d) The pointer is over a link (nil: none) in a tab this window shows, with these modifier keys.
    func workspace(_ workspace: Workspace, linkHover url: URL?, modifiers: NSEvent.ModifierFlags, from itemID: UUID)
    /// (M16d) "Preview Link" from a link's context menu in a tab this window shows.
    func workspace(_ workspace: Workspace, previewLink url: URL, from itemID: UUID)
    /// (M15b QA) An Easel's document or undo history changed (another window's canvas shows the same Easel).
    func workspace(_ workspace: Workspace, easelDidChange id: UUID)
    /// (M14) A note's title changed while it was edited (the sidebar row follows; nothing else is rebuilt).
    func workspace(_ workspace: Workspace, noteTitleDidChange id: UUID)
    /// (Sync) A note's text came from another device: an editor of it shows that.
    func workspace(_ workspace: Workspace, noteDidChangeElsewhere id: UUID)
    /// (Sync) The notes put away, or their texts, changed.
    func workspaceNotesPutAwayDidChange(_ workspace: Workspace)
    /// (Sync) What was typed in a note a moment ago is saved now.
    func saveNotesNow(of workspace: Workspace)
}

extension WorkspaceObserver {
    func workspace(_ workspace: Workspace, pageCameIn itemID: UUID) {}
    func workspace(_ workspace: Workspace, peekPinnedLink url: URL, from itemID: UUID) -> Bool { false }
    func workspace(_ workspace: Workspace, linkHover url: URL?, modifiers: NSEvent.ModifierFlags, from itemID: UUID) {}
    func workspace(_ workspace: Workspace, previewLink url: URL, from itemID: UUID) {}
    func workspace(_ workspace: Workspace, easelDidChange id: UUID) {}
    func workspace(_ workspace: Workspace, noteTitleDidChange id: UUID) {}
    func workspace(_ workspace: Workspace, noteDidChangeElsewhere id: UUID) {}
    func workspaceNotesPutAwayDidChange(_ workspace: Workspace) {}
    func saveNotesNow(of workspace: Workspace) {}
}

/// How long the archive keeps things. Archived tabs and Easels expire this long after `archived_at`.
enum ArchivePolicy {
    static let retention: TimeInterval = 30 * 24 * 60 * 60
    /// How often the expiry check repeats while the app runs (it also runs at launch).
    static let sweepInterval: TimeInterval = 3 * 60 * 60
    /// The drawer shows "expires in N days" once this little is left.
    static let warningWindow: TimeInterval = 3 * 24 * 60 * 60
    /// (2026-12-13) The default "Archive Today tabs after" (12 hours); paces the archive sweep when archiving is off.
    static let defaultThreshold: TimeInterval = 12 * 60 * 60

    /// "expires in 2 days" within the last `warningWindow`; nil before that (the Library's History rows).
    static func expiryNote(archivedAt: Date, retention: TimeInterval, now: Date) -> String? {
        let left = archivedAt.addingTimeInterval(retention).timeIntervalSince(now)
        guard left <= warningWindow else { return nil }
        if left < 3600 { return "expires soon" }
        if left < 24 * 3600 { return "expires today" }
        let days = Int(left / (24 * 3600))
        return "expires in \(days) day\(days == 1 ? "" : "s")"
    }
}

@MainActor
final class Workspace {
    let store: AereStore?
    let engine: TabEngine
    let isIncognito: Bool
    /// (Learn Aere) The practice window's (`Workspace.practice`).
    private(set) var isPractice = false
    /// Idle time before the idle sweep puts a background tab to sleep (0 = never). The launch's value until the app
    /// applies Settings ▸ Tabs & Spaces ▸ "Put unused tabs to sleep" (`setHibernationThreshold`, `TabSleepSetting.swift`).
    private(set) var hibernationThreshold: TimeInterval
    /// Idle time before a Today item is archived (0 = never). The launch's value (12 h, `--archive-threshold-seconds`)
    /// until the app applies Settings ▸ Tabs & Spaces ▸ "Archive Today tabs after" (`setArchiveClock`).
    private(set) var archiveThreshold: TimeInterval
    /// (2026-12-13) When the archive time was last shortened: items last used before it count from it instead (no mass
    /// archive when the time is shortened; `TodayArchiveSetting.swift`).
    private(set) var archiveClockStart: Date?
    /// How long an archived tab or Easel stays restorable (`ArchivePolicy.retention`, `--archive-retention-seconds=N`).
    let archiveRetention: TimeInterval

    /// (M16d) The meaning index of history (nil for incognito and store-less workspaces).
    private(set) lazy var historyIndex: HistoryVectorIndex? = {
        guard !isIncognito, let store else { return nil }
        historyIndexMade = true
        let index = HistoryVectorIndex(store: store)
        index.isSelected = { [weak self] id in
            self?.selectedItemIDs.contains(id) ?? false
        }
        return index
    }()

    /// True once `historyIndex` has been built (selection changes only talk to an index that exists).
    private var historyIndexMade = false
    /// Whether `historyIndex` exists yet (tests: it is never built while AI history search is off).
    var historyIndexIsBuilt: Bool { historyIndexMade }

    /// Settings ▸ On-Device AI ▸ Delete History Index… (every profile's; History itself stays).
    func deleteHistoryIndex() {
        for taken in takenPages.allObjects {
            taken.clear { page in
                var page = page
                page.vector = nil
                return page
            }
        }
        if historyIndexMade { historyIndex?.deleteAll() } else { store?.deletePageVectors() }
    }

    /// (M16d QA) A tab that is no longer shown (another tab selected, closed) ends its page-text dwell wait: the page has to
    /// stay on screen for the whole dwell time, not just be on screen when the wait ends.
    func reconcileHistoryDwells() {
        guard historyIndexMade else { return }
        historyIndex?.reconcileDwells(shown: selectedItemIDs)
    }

    private(set) var profiles: [Profile] = []
    private(set) var spaces: [Space] = []
    private(set) var items: [UUID: SidebarItem] = [:]
    private(set) var lastSpaceID: UUID?
    /// Split View groups (M5), at most one per item.
    private(set) var splitGroups: [SplitGroup] = []
    /// (Tidy Tabs) Test hook: an apply fails at this step of its moves and rolls everything back.
    var tidyFaultStep: Int?

    /// (M16b) Tidy Tabs puts folders into the item table and takes them out (apply, rollback, undo).
    func tidySetItem(_ id: UUID, _ item: SidebarItem?) { items[id] = item }
    /// Per-origin site settings (zoom, permissions), keyed by `SiteKey`.
    private var siteSettings: [SiteKey: SiteSettingsRecord] = [:] {
        didSet { notificationsAllowedProfiles = nil }
    }
    /// (Perf, n8) The profiles with at least one site allowed to send notifications, worked out on first use after any
    /// change to `siteSettings` (nil: not known). Lets `awakeReason` skip parsing every tab's origin when none is.
    private var notificationsAllowedProfiles: Set<UUID>?

    /// True when some site of the profile is allowed to send notifications.
    private func hasNotificationsAllowedSite(profileID: UUID) -> Bool {
        if let known = notificationsAllowedProfiles { return known.contains(profileID) }
        var profiles = Set<UUID>()
        for record in siteSettings.values where record.permissions[.notifications] == true { profiles.insert(record.profileID) }
        notificationsAllowedProfiles = profiles
        return profiles.contains(profileID)
    }
    /// Data stores deleted this session (with the error, if WebKit refused).
    private(set) var removedDataStores: [(id: UUID, error: Error?)] = []
    /// (M6) Air Traffic Control rules for links from other apps.
    private(set) var airTraffic: AirTrafficControl!
    /// (M6) Custom content-blocking rules and the Spaces blocking is off in (per-site lives in siteSettings).
    private(set) var contentBlocking: ContentBlockingSettings!
    /// (M6) Per-origin CSS / JS for each profile.
    private(set) var boosts: BoostLibrary!
    /// (M6) Web extensions installed in each profile (the WebKit side lives in ExtensionManager).
    private(set) var extensions: ExtensionRegistry!
    /// (M15b) Opens a link Air Traffic Control routed away from the tab that clicked it (set by the app).
    var inAppLinkRouter: ((URL, ExternalURLRoute) -> Void)?
    /// (M6) Easel content by easel item id.
    private(set) var easels: [UUID: EaselRecord] = [:]
    /// (M15 follow-up, #362) Easels whose saved document couldn't be read this session (shown as a notice on the canvas).
    private(set) var easelDamage: [UUID: EaselDamage] = [:]
    /// (M15b) Clip pictures as files (set by the app; nil = no picture is kept, e.g. without a store).
    var easelImages: EaselImageStore?
    /// Notes and Sketchbooks deleted less than `ItemUndo.seconds` ago.
    private(set) lazy var deletions = ItemDeletions(workspace: self)
    /// Deleted from History, with the Undo still offered.
    private let takenPages = NSHashTable<TakenPages>.weakObjects()
    /// The tabs of every open window, for what clearing takes from each (`ClosedItemsStack`).
    private let windowTabs = NSHashTable<WindowTabs>.weakObjects()
    func register(_ tabs: WindowTabs) { windowTabs.add(tabs) }
    /// (M14 Capture) Every capture made in a normal window, kept for the Library (set by the app; nil in incognito).
    var captures: CaptureStore?
    /// (M15b) The picture files each Easel's document + undo referred to at the last save (prune when it changes).
    private var easelImageFiles: [UUID: Set<String>] = [:]
    /// (M14) Notes as stored (the JSON is decoded the first time a note opens) and the documents decoded or edited
    /// this session. An archived note is in neither: its text stays in the store until it is restored or expires.
    private var noteStored: [UUID: NoteRecord] = [:]
    /// Notes whose row shows a title that isn't saved yet (it follows the typing, `updateNote` saves).
    private var noteTitlesUnsaved: Set<UUID> = []
    private var noteDocuments: [UUID: NoteDocument] = [:]
    /// (M14) Live Folders: pinned folders filled from an RSS / Atom feed.
    private(set) var liveFolders: LiveFolderModel!
    /// (M12c) Saved passwords (set by the app; a deleted profile's logins go with it).
    weak var passwords: PasswordManager?
    /// (Managing things) What was cleared in this run, so an Undo from before brings none of it back.
    private(set) var cleared = ClearedLog()
    /// (M12f) Saved addresses (set by the app; a deleted profile's addresses go with it).
    weak var addresses: AddressManager?
    /// (M12e) Website notifications (set by the app): told when a notifications answer changes, so open pages see
    /// the new `Notification.permission`, and when a profile goes, so its notifications go too.
    weak var notifications: NotificationManager?

    /// (K4) Spaces made by an import: which browser and which of its Spaces (meta `imported_space_origins`), so
    /// importing again reuses them instead of making "Research 2".
    private(set) var importedSpaceOrigins: [UUID: ImportOrigin] = [:]
    /// (Beta 26 review) Pinned folders made by an import: which source and where in it (meta
    /// `imported_folder_origins`), so importing the same source again reuses exactly its own folders. Folders are
    /// never matched by title: a folder the person made, or one from another source, is never merged into.
    private(set) var importedFolderOrigins: [UUID: FolderOrigin] = [:]
    private var observers: [WeakObserver] = []
    private var timers: [Timer] = []
    /// (Dog-ear) The idle sweep's timer (also in `timers`), replaced when the threshold changes.
    private var hibernationTimer: Timer?
    private var isShutDown = false
    /// How long a tab's place waits to be saved after its page moved within itself, and the longest that wait grows to on
    /// a page that keeps moving (a map, an address that follows the scrolling).
    var placeSaveDelay: TimeInterval = 2
    static let placeSaveMaximumDelay: TimeInterval = 10
    private static let log = Logger(subsystem: "com.sanskarthapa.Aere-Browser", category: "workspace")

    private struct SiteKey: Hashable {
        var profileID: UUID
        var origin: String
    }

    /// Zooms of pages without a website, for as long as Aere runs.
    private var placeZooms: [ZoomedPlace: Double] = [:]

    private struct WeakObserver {
        weak var value: WorkspaceObserver?
    }

    init(store: AereStore?, snapshot: WorkspaceSnapshot, engine: TabEngine, isIncognito: Bool = false,
         hibernationThreshold: TimeInterval, archiveThreshold: TimeInterval,
         archiveRetention: TimeInterval = ArchivePolicy.retention,
         liveFolderRefreshInterval: TimeInterval = LiveFolderPolicy.refreshInterval,
         liveFolderFetchTimeout: TimeInterval = LiveFeedLimits.defaultTimeout) {
        self.store = store
        self.engine = engine
        self.isIncognito = isIncognito
        self.hibernationThreshold = hibernationThreshold
        self.archiveThreshold = archiveThreshold
        self.archiveRetention = archiveRetention
        profiles = snapshot.profiles.map { Profile(record: $0, isIncognito: isIncognito) }
        let profileIDs = Set(profiles.map(\.id))
        // (M18) The Agent profile is a normal profile hidden from people (see `hiddenProfileIDs`).
        if !isIncognito, let agent = snapshot.meta[AereStore.agentProfileMetaKey].flatMap(UUID.init(uuidString:)),
           profileIDs.contains(agent) {
            agentProfileID = agent
            hiddenProfileIDs = [agent]
        }
        spaces = snapshot.spaces.filter { profileIDs.contains($0.profileID) }.map(Space.init(record:))
        let spaceIDs = Set(spaces.map(\.id))
        for record in snapshot.items where profileIDs.contains(record.profileID)
            && (record.spaceID.map(spaceIDs.contains) ?? (record.section == .favorite)) {
            items[record.id] = SidebarItem(record: record)
        }
        // Orphans (parent folder gone) move to the top level of their section.
        for item in items.values where item.parentID.map({ items[$0] == nil }) ?? false { item.parentID = nil }
        lastSpaceID = snapshot.lastSpaceID.flatMap { id in
            spaces.contains { $0.id == id && !hiddenProfileIDs.contains($0.profileID) } ? id : nil
        }
        splitGroups = snapshot.splitGroups.map(SplitGroup.init(record:))
        for record in snapshot.siteSettings where profileIDs.contains(record.profileID) {
            siteSettings[SiteKey(profileID: record.profileID, origin: record.origin)] = record
        }
        ensureDefaults()
        pruneSplitGroups()
        airTraffic = AirTrafficControl(rules: snapshot.atcRules,
                                       fallbackSpaceID: snapshot.meta[AirTrafficControl.fallbackKey].flatMap(UUID.init(uuidString:)),
                                       routesInAppLinks: snapshot.meta[AirTrafficControl.inAppLinksKey] == "1",
                                       store: store) { [weak self] id in self?.space(id) != nil }
        contentBlocking = ContentBlockingSettings(meta: snapshot.meta, store: store)
        importedSpaceOrigins = Self.decodeImportOrigins(snapshot.meta[Self.importedSpacesMetaKey])
            .filter { spaceIDs.contains($0.key) }
        importedFolderOrigins = Self.decodeFolderOrigins(snapshot.meta[Self.importedFoldersMetaKey])
            .filter { items[$0.key]?.kind == .folder }
        contentBlocking.adoptEverywhereOff(spaces: spaces.map(\.id))
        boosts = BoostLibrary(boosts: snapshot.boosts.filter { profileIDs.contains($0.profileID) }, store: store)
        extensions = ExtensionRegistry(records: snapshot.extensions.filter { profileIDs.contains($0.profileID) },
                                       store: store)
        for record in snapshot.easels where items[record.id]?.kind == .easel {
            easels[record.id] = record
            if record.damagedDocument != nil { easelDamage[record.id] = EaselDamage() }
        }
        for record in snapshot.notes where items[record.id]?.kind == .note {
            noteStored[record.id] = record
            // A note is named by its text: a row left behind by an older Aere or a crash gets its name back.
            if let name = record.name { items[record.id]?.title = name }
        }
        liveFolders = LiveFolderModel(workspace: self, folders: snapshot.liveFolders, items: snapshot.liveFolderItems,
                                      meta: snapshot.meta,
                                      refreshInterval: liveFolderRefreshInterval, fetchTimeout: liveFolderFetchTimeout)
        startSweeps()
        liveFolders.scheduleLaunchCatchUp()
        BackgroundTabBudget.shared.register(self)
        loadSpaceIcons()
        // (Agents redesign PR 3) The profile's projects, and project Spaces moved over to them (once).
        AereProjects.load(for: self)
        // (Agent experience PR C) The things agents made, and their pictures.
        AereArtifacts.load(for: self)
    }

    /// (2026-12-10) Space icons live beside the Space rows (schema v21), not in `SpaceRecord`: read them right after
    /// the workspace is made and show them in one pass. An icon chosen before the read finishes wins.
    private func loadSpaceIcons() {
        guard let store, !isIncognito else { return }
        Task { [weak self] in
            let stored = await store.spaceIcons()
            guard let self else { return }
            self.spaceIconsAreRead = true
            guard !stored.isEmpty else { return }
            var changed = false
            for space in self.spaces where space.icon == nil && !self.iconsEdited.contains(space.id) {
                if let icon = SpaceIcon.clean(stored[space.id]) {
                    space.icon = icon
                    changed = true
                }
            }
            if changed { self.notify() }
        }
    }

    /// Until then a Space without an icon may have one.
    private(set) var spaceIconsAreRead = false

    /// Spaces whose icon was set in this session (a late launch read must not undo them).
    private var iconsEdited = Set<UUID>()

    /// Sets (or, with nil, clears) a Space's icon. `raw` is cleaned like a name and must be one emoji or a known
    /// symbol; returns false for anything else (nothing changes).
    @discardableResult
    func updateSpaceIcon(_ id: UUID, icon raw: String?) -> Bool {
        guard let space = space(id) else { return false }
        var icon: String?
        if let raw, !Workspace.cleanedName(raw).isEmpty {
            guard let cleaned = SpaceIcon.clean(raw) else { return false }
            icon = cleaned
        }
        iconsEdited.insert(id)
        guard space.icon != icon else { return true }
        space.icon = icon
        store?.setSpaceIcon(spaceID: id, icon: icon)
        notify()
        return true
    }

    /// A throwaway workspace for one incognito window.
    static func incognito(engine: TabEngine, hibernationThreshold: TimeInterval) -> Workspace {
        let now = Date()
        // (Decisions 2026-12-13) Named "Private" (was "Incognito"): the name shows (Paper Plane's Space list, the bezel).
        let profile = ProfileRecord(id: UUID(), name: "Private", dataStoreID: nil, sortOrder: 0, createdAt: now)
        let space = SpaceRecord(id: UUID(), name: "Private", profileID: profile.id, theme: SpaceTheme.ink.rawValue,
                                sortOrder: 0, selectedItemID: nil, createdAt: now)
        let snapshot = WorkspaceSnapshot(profiles: [profile], spaces: [space], items: [], lastSpaceID: space.id)
        return Workspace(store: nil, snapshot: snapshot, engine: engine, isIncognito: true,
                         hibernationThreshold: hibernationThreshold, archiveThreshold: 0)
    }

    /// (Learn Aere) The practice window's workspace: throwaway like a private one (nothing of it is saved), one Space.
    static func practice(engine: TabEngine) -> Workspace {
        let now = Date()
        let profile = ProfileRecord(id: UUID(), name: "Practice", dataStoreID: nil, sortOrder: 0, createdAt: now)
        let space = SpaceRecord(id: UUID(), name: "Practice", profileID: profile.id, theme: SpaceTheme.green.rawValue,
                                sortOrder: 0, selectedItemID: nil, createdAt: now)
        let snapshot = WorkspaceSnapshot(profiles: [profile], spaces: [space], items: [], lastSpaceID: space.id)
        let workspace = Workspace(store: nil, snapshot: snapshot, engine: engine, isIncognito: true,
                                  hibernationThreshold: 0, archiveThreshold: 0)
        workspace.isPractice = true
        return workspace
    }

    private func ensureDefaults() {
        if profiles.isEmpty {
            let record = ProfileRecord(id: UUID(), name: "Personal", dataStoreID: isIncognito ? nil : UUID(),
                                       sortOrder: 0, createdAt: Date())
            profiles.append(Profile(record: record, isIncognito: isIncognito))
            store?.saveProfile(record)
        }
        if spaces.isEmpty {
            let space = Space(record: SpaceRecord(id: UUID(), name: "Home", profileID: profiles[0].id,
                                                  theme: SpaceTheme.paper.rawValue, sortOrder: 0, selectedItemID: nil,
                                                  createdAt: Date()))
            spaces.append(space)
            store?.saveSpace(space.record)
        }
    }

    // MARK: Observers

    func addObserver(_ observer: WorkspaceObserver) {
        observers.removeAll { $0.value == nil || $0.value === observer }
        observers.append(WeakObserver(value: observer))
    }

    func removeObserver(_ observer: WorkspaceObserver) {
        observers.removeAll { $0.value == nil || $0.value === observer }
    }

    var windows: [WorkspaceObserver] { observers.compactMap(\.value) }

    /// Posted after the windows were told of a change (never by a private window). Sync looks for what changed.
    static let didChangeNotification = Notification.Name("AereWorkspaceDidChange")

    func notify() {
        if batchDepth > 0 {
            batchDirty = true
            return
        }
        liveFolders?.pruneStale()
        pruneSplitGroups()
        // Tabs follow their item's Space (content blocking is per Space).
        for item in items.values where item.kind == .tab {
            if let tab = item.tab, tab.spaceID != item.spaceID { tab.spaceID = item.spaceID }
        }
        for window in windows { window.workspaceDidChange(self) }
        reconcileHistoryDwells()
        if !isIncognito { NotificationCenter.default.post(name: Self.didChangeNotification, object: self) }
    }

    private var batchDepth = 0
    private var batchDirty = false

    /// (#802) Runs `body` and tells the windows once at the end, however many changes it made. Every window rebuilds its
    /// sidebar on a notification (a row view per item, ~10 µs per row in Debug), so N inserts cost N rebuilds; a batch
    /// costs one. Nothing may read a window's sidebar inside `body` (the model, `items` and the store are current at
    /// once; only the windows are told later). Batches nest: the outermost one notifies.
    func performBatch<T>(_ body: () throws -> T) rethrows -> T {
        batchDepth += 1
        defer {
            batchDepth -= 1
            if batchDepth == 0, batchDirty {
                batchDirty = false
                notify()
            }
        }
        return try body()
    }

    /// Items shown in any window — selected tabs and every pane of a shown Split View (never hibernated or
    /// archived).
    var selectedItemIDs: Set<UUID> { Set(windows.flatMap(\.displayedItemIDs)) }

    /// (#660) The neighbouring Spaces' selected tabs (every pane when that Space shows a Split View), kept loaded so a
    /// switch shows them at once. Exempt from the idle hibernation sweep only; memory pressure treats them like any
    /// background tab.
    var warmItemIDs: Set<UUID> { Set(windows.flatMap { $0.neighbourWarmIDs }) }

    /// (#667) Tabs a Space slide is showing in some window now.
    var previewedItemIDs: Set<UUID> { Set(windows.flatMap { $0.previewedItemIDs }) }

    // MARK: Lookup

    func profile(_ id: UUID) -> Profile? { profiles.first { $0.id == id } }
    func space(_ id: UUID) -> Space? { spaces.first { $0.id == id } }
    func space(named name: String) -> Space? { spaces.first { $0.name.caseInsensitiveCompare(name) == .orderedSame } }
    func profile(named name: String) -> Profile? { profiles.first { $0.name.caseInsensitiveCompare(name) == .orderedSame } }

    var defaultSpace: Space { lastSpaceID.flatMap(space(_:)) ?? spaces[0] }

    private func ordered(_ list: [SidebarItem]) -> [SidebarItem] {
        list.sorted { ($0.sortOrder, $0.createdAt) < ($1.sortOrder, $1.createdAt) }
    }

    /// The direct children of a container: favorites are per profile, pinned/today per Space.
    func children(section: SidebarSection, parentID: UUID? = nil, spaceID: UUID?, profileID: UUID) -> [SidebarItem] {
        ordered(items.values.filter { item in
            item.section == section && item.parentID == parentID
                && (section == .favorite ? item.profileID == profileID : item.spaceID == spaceID)
        })
    }

    func favorites(for profileID: UUID) -> [SidebarItem] {
        children(section: .favorite, spaceID: nil, profileID: profileID)
    }

    /// (Tidy Tabs) Every selectable Today item (tabs, Easels, Notes) in sidebar order, folder contents in place of
    /// their folder (collapsed ones too). Folders themselves are not listed: use `todayTree` for the rows.
    func todayItems(in space: Space) -> [SidebarItem] {
        todayTree(in: space, visibleOnly: false).map(\.item).filter { $0.kind != .folder }
    }

    /// The Today rows depth-first: top-level items, and (Tidy Tabs) a folder's children right after it, one level deep.
    /// With `visibleOnly`, children of collapsed folders are skipped.
    func todayTree(in space: Space, visibleOnly: Bool = true) -> [(item: SidebarItem, depth: Int)] {
        var rows = sectionRows(.today, in: space)
        var result: [(SidebarItem, Int)] = []
        result.reserveCapacity(rows.count)
        for item in rows.top {
            result.append((item, 0))
            if item.kind == .folder, item.isExpanded || !visibleOnly {
                for child in rows.inside(item.id, ordered: ordered) { result.append((child, 1)) }
            }
        }
        return result
    }

    /// (Perf 2026-12-16) A Space's rows of one section (not favorites), from one pass over `items`. The trees used to
    /// filter all of `items` again for every folder they opened, so the sidebar and every Command Bar keystroke (which
    /// opens every pinned folder of every Space) cost (folders + 1) passes. The rows inside folders are only grouped by
    /// folder when a folder is opened, so a tree with every folder closed costs what it did: one pass and one sort.
    /// Each list holds what `children(section:parentID:spaceID:profileID:)` returns, in the same order.
    private struct SectionRows {
        let top: [SidebarItem]
        private let nested: [SidebarItem]
        private var byFolder: [UUID: [SidebarItem]]?
        var count: Int { top.count + nested.count }

        init(top: [SidebarItem], nested: [SidebarItem]) {
            self.top = top
            self.nested = nested
        }

        /// The rows directly inside `folderID`, in order.
        mutating func inside(_ folderID: UUID, ordered: ([SidebarItem]) -> [SidebarItem]) -> [SidebarItem] {
            if byFolder == nil {
                var grouped: [UUID: [SidebarItem]] = [:]
                for item in nested { if let parentID = item.parentID { grouped[parentID, default: []].append(item) } }
                byFolder = grouped
            }
            return byFolder?[folderID].map(ordered) ?? []
        }
    }

    private func sectionRows(_ section: SidebarSection, in space: Space) -> SectionRows {
        var top: [SidebarItem] = []
        var nested: [SidebarItem] = []
        for item in items.values where item.section == section && item.spaceID == space.id {
            if item.parentID == nil { top.append(item) } else { nested.append(item) }
        }
        return SectionRows(top: ordered(top), nested: nested)
    }

    /// (Tidy Tabs) The Today folders of `space`, in order.
    func todayFolders(in space: Space) -> [SidebarItem] {
        children(section: .today, parentID: nil, spaceID: space.id, profileID: space.profileID).filter { $0.kind == .folder }
    }

    /// The pinned tree, depth-first. With `visibleOnly`, children of collapsed folders are skipped.
    func pinnedTree(in space: Space, visibleOnly: Bool = true) -> [(item: SidebarItem, depth: Int)] {
        var rows = sectionRows(.pinned, in: space)
        var result: [(SidebarItem, Int)] = []
        result.reserveCapacity(rows.count)
        func walk(_ list: [SidebarItem], _ depth: Int) {
            for item in list {
                result.append((item, depth))
                if item.kind == .folder, item.isExpanded || !visibleOnly {
                    walk(rows.inside(item.id, ordered: ordered), depth + 1)
                }
            }
        }
        walk(rows.top, 0)
        return result
    }

    /// Every tab item reachable in a Space, in sidebar order: favorites, pinned (expanded), Today.
    func visibleTabItems(in space: Space) -> [SidebarItem] {
        favorites(for: space.profileID) + pinnedTree(in: space).map(\.item).filter { $0.kind == .tab } + todayItems(in: space)
    }

    /// True if `item` is shown in `space` (a favorite of its profile, or one of its own items).
    func isItem(_ item: SidebarItem, visibleIn space: Space) -> Bool {
        item.section == .favorite ? item.profileID == space.profileID : item.spaceID == space.id
    }

    /// Whose website data a tab of `item` uses.
    private func webProfile(of item: SidebarItem) -> TabProfile? {
        var profile = profile(item.webDataProfileID)?.tabProfile
        profile?.guest = item.guestData
        return profile
    }

    /// The tab handle for a tab item, created (unloaded) on first use.
    @discardableResult
    func tab(for item: SidebarItem) -> BrowserTabHandle? {
        guard item.kind == .tab else { return nil }
        if let tab = item.tab { return tab }
        guard let profile = webProfile(of: item) else { return nil }
        let tab = engine.makeTab(id: item.id, profile: profile, spaceID: item.spaceID, url: item.url,
                                 title: item.title,
                                 interactionState: item.interactionState, load: false)
        tab.host = self
        item.tab = tab
        item.interactionState = nil
        // (M15a QA) Moved to another profile: say why the page loads again.
        if let notice = item.pendingProfileNotice {
            tab.state.profileMoveNotice = notice
            item.pendingProfileNotice = nil
        }
        return tab
    }

    // MARK: Persistence helpers

    /// Sidebar rows written to the store since launch (tests: a top insert writes one row, not the whole list).
    private(set) var itemRowsSaved = 0

    func save(_ list: [SidebarItem]) {
        // (2026-12-12) An agent's tab using another profile's data is never written (see `dataProfileID`).
        let list = list.filter { $0.dataProfileID == nil }
        itemRowsSaved += list.count
        for item in list { item.savedPlacement = item.placement }
        store?.saveItems(list.map(\.record))
    }

    /// Re-numbers a sibling list 0…n and saves the rows that moved: those whose container or order differ from what
    /// was last written (an item never written always does). (#800) It used to save every sibling, so filling a Space
    /// with N items wrote N²/2 rows.
    private func renumber(_ siblings: [SidebarItem]) {
        for (index, item) in siblings.enumerated() { item.sortOrder = index }
        save(siblings.filter { $0.savedPlacement != $0.placement })
    }

    private func siblings(of item: SidebarItem) -> [SidebarItem] {
        children(section: item.section, parentID: item.parentID, spaceID: item.spaceID, profileID: item.profileID)
    }

    /// Puts `item` into a container at `index` (nil = end) and renumbers the container.
    private func place(_ item: SidebarItem, at index: Int?) {
        var list = siblings(of: item).filter { $0 !== item }
        let position = min(max(0, index ?? list.count), list.count)
        list.insert(item, at: position)
        renumber(list)
    }

    // MARK: Tabs

    /// Opens a Today tab at the top of `space` (or right after `openerID` when the opener is a Today tab).
    @discardableResult
    /// (M15a) `interactionState` restores a back/forward list (a page reopened in another profile).
    /// (2026-12-12) `dataProfile`: the profile whose website data the tab uses instead of its Space's (an agent's tab in
    /// a Space of the person's keeps the Agent profile's separate cookies and storage). The row is the Space's.
    /// `guestData`: with cookies of its own instead (`SidebarItem.guestData`).
    func openTab(url: URL?, in space: Space, after openerID: UUID? = nil, load: Bool = true,
                 interactionState: Data? = nil, dataProfile: Profile? = nil, guestData: UUID? = nil) -> SidebarItem {
        let item = SidebarItem(profileID: space.profileID, spaceID: space.id, section: .today, kind: .tab, url: url)
        item.interactionState = interactionState
        if let dataProfile, dataProfile.id != space.profileID || guestData != nil {
            item.dataProfileID = dataProfile.id
            item.guestData = guestData
        }
        items[item.id] = item
        placeToday(item, after: openerID, in: space, isNew: true)
        return attachNewTab(to: item, url: url, in: space, load: load, interactionState: interactionState)
    }

    /// Gives a new tab item its tab handle.
    private func attachNewTab(to item: SidebarItem, url: URL?, in space: Space, load: Bool = true,
                              interactionState: Data? = nil) -> SidebarItem {
        guard let profile = webProfile(of: item) else { return item }
        let tab = engine.makeTab(id: item.id, profile: profile, spaceID: space.id, url: url, title: "",
                                 interactionState: interactionState,
                                 load: load)
        tab.host = self
        item.tab = tab
        notify()
        return item
    }

    /// Where a Today tab inside a folder sits (for ⇧⌘T, read before it closes); nil for a tab not in a folder.
    func closedTabSpot(of item: SidebarItem) -> ClosedTabSpot? {
        guard item.kind == .tab, item.section == .today, let spaceID = item.spaceID, let folderID = item.parentID,
              items[folderID]?.kind == .folder else { return nil }
        let list = siblings(of: item)
        guard let index = list.firstIndex(where: { $0 === item }) else { return nil }
        return ClosedTabSpot(itemID: item.id, spaceID: spaceID, folderID: folderID, index: index,
                             previousID: index > 0 ? list[index - 1].id : nil,
                             nextID: index + 1 < list.count ? list[index + 1].id : nil)
    }

    /// ⇧⌘T for a closed Today tab: back in the folder it sat in, at the same place (between the rows that were around
    /// it), the folder coming back too if it went because it emptied (its last tab closed or archived, in any window).
    /// Anything else opens it at the top of Today as before: no folder, the folder moved to Pinned or removed on purpose
    /// since (Delete Folder, "Remove Folder, Keep Tabs"), or ⇧⌘T pressed in another Space than the one it closed in
    /// (it opens loose in the Space in front).
    @discardableResult
    /// (Playtest 2026-12-12) `interactionState`: the closed tab's back / forward list, restored with it.
    func reopenTab(url: URL, at spot: ClosedTabSpot?, in space: Space, interactionState: Data? = nil) -> SidebarItem {
        guard let spot, spot.spaceID == space.id, let folder = todayFolder(spot.folderID, in: space) else {
            return openTab(url: url, in: space, interactionState: interactionState)
        }
        // Under its old id (unless that is taken again), so the spots of its neighbours closed after it still find it.
        let item = SidebarItem(id: items[spot.itemID] == nil ? spot.itemID : UUID(), profileID: space.profileID,
                               spaceID: space.id, section: .today, kind: .tab, parentID: folder.id, url: url)
        items[item.id] = item
        putBack(item, at: spot)
        item.interactionState = interactionState
        return attachNewTab(to: item, url: url, in: space, interactionState: interactionState)
    }

    /// Places a row in the folder it is already a child of, between the rows that were around it.
    private func putBack(_ item: SidebarItem, at spot: ClosedTabSpot) {
        var list = siblings(of: item).filter { $0 !== item }
        let index = spot.previousID.flatMap { id in list.firstIndex { $0.id == id }.map { $0 + 1 } }
            ?? spot.nextID.flatMap { id in list.firstIndex { $0.id == id } }
            ?? spot.index
        list.insert(item, at: min(index, list.count))
        renumber(list)
    }

    /// The Today folder a closed tab goes back into: the folder if it is still a Today folder of `space`, else the
    /// folder removed because it emptied (`prunedTodayFolders`), put back where it was. Nil when it can't come back.
    private func todayFolder(_ id: UUID, in space: Space) -> SidebarItem? {
        if let folder = items[id] {
            return folder.kind == .folder && folder.section == .today && folder.spaceID == space.id ? folder : nil
        }
        guard var record = prunedTodayFolders.last(where: { $0.id == id }), record.kind == .folder,
              record.section == .today, record.spaceID == space.id, record.profileID == space.profileID else { return nil }
        forgetPrunedTodayFolder(record.id)
        // A folder made since may have its name: it gets "Name 2" as a new one would.
        record.title = Self.uniqueName(record.title, taken: Set(todayFolders(in: space).map(\.title)))
        // Its own parent folder went meanwhile: it comes back at the top level.
        if let parentID = record.parentID {
            let parent = items[parentID]
            if parent?.kind != .folder || parent?.section != .today || parent?.spaceID != space.id { record.parentID = nil }
        }
        let folder = SidebarItem(record: record)
        folder.savedPlacement = nil
        items[folder.id] = folder
        let index = siblings(of: folder).filter { $0 !== folder && $0.sortOrder < folder.sortOrder }.count
        place(folder, at: index)
        return folder
    }

    // MARK: Site settings (M5)

    /// `scheme://host[:port]` for web pages; nil for anything else (no per-site settings).
    nonisolated static func origin(of url: URL?) -> String? {
        guard let url, let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme),
              let host = url.host()?.lowercased(), !host.isEmpty else { return nil }
        let bracketed = host.contains(":") && !host.hasPrefix("[") ? "[\(host)]" : host
        return url.port.map { "\(scheme)://\(bracketed):\($0)" } ?? "\(scheme)://\(bracketed)"
    }

    /// Zoom steps for ⌘+ / ⌘−, like Safari's.
    nonisolated static let zoomSteps: [Double] = [0.5, 0.67, 0.75, 0.8, 0.9, 1, 1.1, 1.25, 1.5, 1.75, 2, 2.5, 3]

    func siteSettings(profileID: UUID, origin: String) -> SiteSettingsRecord {
        siteSettings[SiteKey(profileID: profileID, origin: origin)] ?? SiteSettingsRecord(profileID: profileID, origin: origin)
    }

    /// Every origin of the profile with a zoom, a permission answer or ad blocking off (Settings ▸ Websites & Extensions ▸ All websites).
    func allSiteSettings(profileID: UUID) -> [SiteSettingsRecord] { siteSettings.values.filter { $0.profileID == profileID } }

    /// Undo of a removed notifications answer: it keeps the day it was given.
    func setNotificationsDecidedAt(_ date: Date, origin: String, profileID: UUID) {
        guard permissionDecision(.notifications, origin: origin, profileID: profileID) != nil else { return }
        updateSiteSettings(profileID: profileID, origin: origin) { $0.notificationsDecidedAt = date }
    }

    private func updateSiteSettings(profileID: UUID, origin: String, _ change: (inout SiteSettingsRecord) -> Void) {
        var record = siteSettings(profileID: profileID, origin: origin)
        change(&record)
        let key = SiteKey(profileID: profileID, origin: origin)
        siteSettings[key] = record.isEmpty ? nil : record
        store?.saveSiteSettings(record)
    }

    /// The step after `current`: bigger (1), smaller (−1), or 100 % (0).
    nonisolated static func zoomStep(_ direction: Int, from current: Double, in steps: [Double] = zoomSteps) -> Double {
        switch direction {
        case 0: 1
        case 1...: steps.first { $0 > current + 0.001 } ?? steps.last!
        default: steps.last { $0 < current - 0.001 } ?? steps.first!
        }
    }

    /// A page that is no website (a file on this Mac, an artifact): its zoom goes by its address, until Aere quits.
    private struct ZoomedPlace: Hashable {
        let profileID: UUID
        let address: String

        /// Nil: no address, or one that is the page itself (`data:`).
        init?(_ url: URL?, profileID: UUID) {
            guard let url, url.scheme?.lowercased() != "data" else { return nil }
            self.profileID = profileID
            var parts = URLComponents(url: url, resolvingAgainstBaseURL: true)
            parts?.fragment = nil
            address = parts?.string ?? url.absoluteString
        }
    }

    func pageZoom(for url: URL?, profileID: UUID) -> Double {
        guard let origin = Self.origin(of: url) else { return ZoomedPlace(url, profileID: profileID).flatMap { placeZooms[$0] } ?? 1 }
        return siteSettings[SiteKey(profileID: profileID, origin: origin)]?.zoom ?? 1
    }

    /// Remembers `zoom` for the page's origin and applies it to every open tab of that origin and profile.
    func setPageZoom(_ zoom: Double, for url: URL, profileID: UUID) {
        let clamped = min(max(zoom, Self.zoomSteps.first!), Self.zoomSteps.last!), isUsual = abs(clamped - 1) < 0.001
        guard let origin = Self.origin(of: url) else {
            guard let place = ZoomedPlace(url, profileID: profileID) else { return }
            placeZooms[place] = isUsual ? nil : clamped
            applyZoom(clamped, profileID: profileID) { ZoomedPlace($0, profileID: profileID) == place }
            return
        }
        updateSiteSettings(profileID: profileID, origin: origin) { $0.zoom = isUsual ? nil : clamped }
        applyZoom(clamped, profileID: profileID) { Self.origin(of: $0) == origin }
    }

    private func applyZoom(_ zoom: Double, profileID: UUID, where isPage: (URL?) -> Bool) {
        // (`webDataProfileID`, as when a page comes in: an agent's tab in a Space of the person's has their websites' zoom.)
        for item in items.values where item.webDataProfileID == profileID {
            guard let tab = item.tab, isPage(tab.state.url) else { continue }
            tab.pageZoom = zoom
        }
    }

    /// The profile whose zoom `tab` has. (A Fold's, a Paper Plane's or a web app's tab is no item here.)
    private func zoomProfileID(of tab: BrowserTabHandle) -> UUID { items[tab.id]?.webDataProfileID ?? tab.profile.id }

    /// A page came in: its website's zoom, or the usual size.
    func applyPageZoom(to tab: BrowserTabHandle) {
        let zoom = pageZoom(for: tab.state.url, profileID: zoomProfileID(of: tab))
        if tab.pageZoom != zoom { tab.pageZoom = zoom }
    }

    /// ⌘+ (1), ⌘− (−1) and ⌘0 (0) on the page in `tab`, wherever it shows. Returns its zoom now (nil: there is no page).
    func stepPageZoom(_ direction: Int, of tab: BrowserTabHandle) -> Double? {
        guard let url = tab.state.url else { return nil }
        let zoom = Self.zoomStep(direction, from: tab.pageZoom)
        setPageZoom(zoom, for: url, profileID: zoomProfileID(of: tab))
        if tab.pageZoom != zoom { tab.pageZoom = zoom }
        // Its usual size also after a pinch.
        if direction == 0, let page = tab.contentView as? WKWebView, page.magnification != 1 { page.magnification = 1 }
        return zoom
    }

    func permissionDecision(_ permission: SitePermission, origin: String, profileID: UUID) -> Bool? {
        siteSettings[SiteKey(profileID: profileID, origin: origin)]?.permissions[permission]
    }

    /// Remembers (or with nil, forgets) a permission decision.
    func setPermissionDecision(_ decision: Bool?, for permission: SitePermission, origin: String, profileID: UUID) {
        guard permission == .notifications else {
            updateSiteSettings(profileID: profileID, origin: origin) { $0.permissions[permission] = decision }
            // (Managing things) Not allowed any more: what is being recorded now stops now.
            if decision != true { engine.withdraw(permission, origin: origin, profileID: profileID) }
            return
        }
        // (M12e) Incognito remembers nothing (its requests are refused before they get here).
        guard !isIncognito else { return }
        let old = permissionDecision(.notifications, origin: origin, profileID: profileID)
        updateSiteSettings(profileID: profileID, origin: origin) {
            $0.permissions[.notifications] = decision
            $0.notificationsDecidedAt = decision == nil ? nil : Date()
        }
        if old != decision { notifications?.permissionDidChange(profileID: profileID, origin: origin, allowed: decision) }
    }

    // MARK: Website notifications (M12e)

    /// Origins of the profile with a notifications answer (allowed or not), sorted.
    func notificationDecisions(profileID: UUID) -> [(origin: String, allowed: Bool)] {
        siteSettings.values.compactMap { record in
            guard record.profileID == profileID, let allowed = record.permissions[.notifications] else { return nil }
            return (record.origin, allowed)
        }.sorted { $0.origin < $1.origin }
    }

    /// Clears the notifications answers of the profile given at or after `since` (nil: all of them). Part of
    /// "Clear Browsing Data" with cookies and site data. Returns the origins cleared.
    @discardableResult
    func clearNotificationDecisions(profileID: UUID, since: Date?) -> [String] {
        clearNotificationDecisions(profileID: profileID) { record in
            since.map { (record.notificationsDecidedAt ?? .distantPast) >= $0 } ?? true
        }
    }

    /// Clears the profile's notifications answers whose record passes `matches`; the origins cleared, sorted.
    private func clearNotificationDecisions(profileID: UUID, where matches: (SiteSettingsRecord) -> Bool) -> [String] {
        let doomed = siteSettings.values.filter { record in
            record.profileID == profileID && record.permissions[.notifications] != nil && matches(record)
        }.map(\.origin)
        for origin in doomed { setPermissionDecision(nil, for: .notifications, origin: origin, profileID: profileID) }
        return doomed.sorted()
    }

    // MARK: Content blocking per site (M6)

    func isContentBlockingEnabled(origin: String, profileID: UUID) -> Bool {
        siteSettings[SiteKey(profileID: profileID, origin: origin)]?.contentBlockingDisabled != true
    }

    /// Origins of the profile where the user switched content blocking off.
    func contentBlockingDisabledOrigins(profileID: UUID) -> [String] {
        siteSettings.values.filter { $0.profileID == profileID && $0.contentBlockingDisabled }.map(\.origin).sorted()
    }

    func setContentBlocking(_ enabled: Bool, origin: String, profileID: UUID) {
        guard isContentBlockingEnabled(origin: origin, profileID: profileID) != enabled else { return }
        updateSiteSettings(profileID: profileID, origin: origin) { $0.contentBlockingDisabled = !enabled }
        contentBlocking.onChange?()
    }

    /// Makes a live tab that has no sidebar item yet (Peek → "Expand to Tab", Little Arc → "Open in Space")
    /// a Today tab of `space`, keeping its web view. The tab must use the Space's profile.
    @discardableResult
    func adoptTab(_ tab: BrowserTabHandle, in space: Space, after openerID: UUID? = nil) -> SidebarItem? {
        guard items[tab.id] == nil, let profile = profile(space.profileID), tab.profile == profile.tabProfile else {
            return nil
        }
        let item = SidebarItem(id: tab.id, profileID: space.profileID, spaceID: space.id, section: .today, kind: .tab,
                               url: tab.state.url)
        item.title = tab.state.title
        items[item.id] = item
        placeToday(item, after: openerID, in: space, isNew: true)
        tab.host = self
        item.tab = tab
        noteActivity(item.id)
        notify()
        return item
    }

    /// Puts `item` into Today: right after its opener when it has one in Today, else at the top.
    ///
    /// (#801) `isNew` (a tab, Easel or Note that did not exist before) takes the cheap routes: at the top it gets
    /// `first − 1` (no other row changes: Today's order is "strictly increasing", not 0…n−1), after an opener it gets
    /// `opener + 1` when the next row is further away than that. Only when there is no room does it re-number (and then
    /// only the rows that moved are written). A restored or unpinned item keeps the dense re-numbering.
    private func placeToday(_ item: SidebarItem, after openerID: UUID?, in space: Space, isNew: Bool = false) {
        // (Tidy Tabs) A tab opened from a tab inside a Today folder joins that folder, right after its opener.
        let opener = openerID.flatMap { items[$0] }.flatMap { $0.section == .today && $0.spaceID == space.id && $0.kind != .folder ? $0 : nil }
        item.parentID = opener?.parentID
        if isNew, opener == nil {
            // The top of the Space's Today list: one scan for the lowest order (no sorted copy of the list).
            var lowest: Int?
            for other in items.values where other !== item && other.section == .today && other.parentID == nil
                && other.spaceID == space.id {
                lowest = min(lowest ?? other.sortOrder, other.sortOrder)
            }
            item.sortOrder = (lowest ?? 1) - 1
            save([item])
            return
        }
        var list = children(section: .today, parentID: item.parentID, spaceID: space.id, profileID: space.profileID)
            .filter { $0 !== item }
        if let opener, let index = list.firstIndex(where: { $0 === opener }) {
            if isNew, index + 1 >= list.count || list[index + 1].sortOrder - opener.sortOrder > 1 {
                item.sortOrder = opener.sortOrder + 1
                save([item])
                return
            }
            list.insert(item, at: index + 1)
        } else {
            list.insert(item, at: 0)
        }
        renumber(list)
    }

    /// Closes a tab item: Today tabs are removed; pinned tabs and favorites only unload (their slot stays and
    /// they reopen at their saved URL).
    func closeItem(_ id: UUID) {
        guard let item = items[id] else { return }
        switch item.section {
        case .today:
            if item.kind == .folder {
                delete(id)  // Closing a folder deletes it with everything in it (as Delete Folder does).
                return
            }
            if item.kind == .easel || item.kind == .note {
                // An Easel (its drawing) or (M14) a note (its text) is never lost by closing it: it goes to the archive,
                // or, with nothing to archive into (no store), it simply stays.
                archive(id)
                return
            }
            remove([item])
            pruneEmptyTodayFolders(spaceID: item.spaceID)
        case .pinned, .favorite:
            if item.kind == .easel || item.kind == .note {
                // Like a pinned tab: the row stays pinned with its document; the windows free the canvas.
                notify()
                return
            }
            guard item.kind == .tab else {
                delete(id)
                return
            }
            item.tab?.close()
            item.tab = nil
            item.interactionState = nil
            store?.saveInteractionState(nil, for: item.id)
            notify()
        }
    }

    /// Removes items (and folder contents) from the sidebar and the store.
    func remove(_ list: [SidebarItem]) {
        var doomed: [SidebarItem] = []
        func collect(_ item: SidebarItem) {
            doomed.append(item)
            if item.kind == .folder {
                for child in items.values where child.parentID == item.id { collect(child) }
            }
        }
        list.forEach(collect)
        for item in doomed {
            item.tab?.close()
            item.tab = nil
            items[item.id] = nil
        }
        store?.deleteItems(doomed.map(\.id))
        // (#803) The gaps they leave stay: the order of the rest is unchanged, and closing a gap re-wrote every row
        // after it (all of them for the top row of a Today list).
        notify()
    }

    /// Marks when a tab was last looked at (the archive and hibernation clocks).
    func noteActivity(_ id: UUID) {
        guard let item = items[id] else { return }
        liveFolders.markRead(id)
        item.lastActiveAt = Date()
        save([item])
        BackgroundTabBudget.shared.activityChanged()
    }

    func setSelectedItem(_ itemID: UUID?, in space: Space) {
        guard space.selectedItemID != itemID else { return }
        space.selectedItemID = itemID
        store?.saveSpace(space.record)
    }

    func setLastSpace(_ id: UUID) {
        guard lastSpaceID != id else { return }
        lastSpaceID = id
        store?.setLastSpace(id)
    }

    // MARK: Moving items

    /// Today → Pinned (top level, at the end).
    func pin(_ id: UUID) {
        guard let item = items[id], item.kind == .tab || item.kind == .easel || item.kind == .note, item.section == .today,
              let spaceID = item.spaceID else { return }
        // (2026-12-12) An agent's tab the person keeps becomes theirs (rows on the Agent profile's data aren't saved).
        if item.dataProfileID != nil { keepShownPage(item); rebind(item, to: item.profileID) }
        let oldParentID = item.parentID
        item.section = .pinned
        item.parentID = nil
        item.spaceID = spaceID
        keepShownPage(item)
        place(item, at: nil)
        pruneTodayFolderIfEmpty(oldParentID, notifying: false)
        notify()
    }

    /// Pinned or favorite → top of Today in `space` (favorites need the target Space).
    func unpin(_ id: UUID, to space: Space? = nil) {
        guard let item = items[id], item.kind == .tab || item.kind == .easel || item.kind == .note, item.section != .today else { return }
        guard let target = space ?? item.spaceID.flatMap(self.space(_:)) else { return }
        if item.profileID != target.profileID { rebind(item, to: target.profileID, landingIn: .today) }
        item.section = .today
        item.parentID = nil
        item.spaceID = target.id
        placeToday(item, after: nil, in: target)
        notify()
    }

    func addToFavorites(_ id: UUID) {
        guard let item = items[id], item.kind == .tab, item.section != .favorite else { return }
        // (Review) Like `pin`: an agent's tab the person keeps becomes theirs.
        if item.dataProfileID != nil { keepShownPage(item); rebind(item, to: item.profileID) }
        let oldParentID = item.parentID
        item.section = .favorite
        item.parentID = nil
        item.spaceID = nil
        keepShownPage(item)
        place(item, at: nil)
        pruneTodayFolderIfEmpty(oldParentID, notifying: false)
        notify()
    }

    func removeFromFavorites(_ id: UUID, to space: Space) {
        unpin(id, to: space)
    }

    /// A tab that becomes pinned or a favorite (or whose session is saved) keeps the page it shows now.
    private func keepShownPage(_ item: SidebarItem) {
        guard let state = item.tab?.state else { return }
        if let url = state.url { item.url = url }
        if !state.title.isEmpty { item.title = state.title }
    }

    /// (M13a) "Set Pinned URL to This Page": a pinned tab's (or favorite's) home becomes the page it shows now.
    /// False if it isn't pinned, or has no web page to take. (M13a QA, #199) "Now" is the committed page: while the
    /// next one is only requested, `state.url` is already its URL but the title (and what's on screen) is the old
    /// page's.
    @discardableResult
    func setPinnedURLToCurrent(_ id: UUID) -> Bool {
        guard let item = items[id], item.kind == .tab, item.section != .today, let tab = item.tab,
              let url = Self.pageOnScreenURL(of: tab), PinnedHome.normalized(url) != nil else { return false }
        item.url = url
        if !tab.state.title.isEmpty { item.title = tab.state.title }
        save([item])
        notify()
        return true
    }

    /// (M13a QA, #199) The URL of the page a tab shows: its committed back/forward entry, else its URL once loaded.
    static func pageOnScreenURL(of tab: BrowserTabHandle) -> URL? {
        tab.state.currentItemURL ?? (tab.state.isLoading ? nil : tab.state.url)
    }

    // MARK: Notes (M14)

    /// A new, empty Note at the top of the Space's Today list, like a new tab. It can be pinned afterwards.
    @discardableResult
    func newNote(in space: Space) -> SidebarItem? {
        guard !isIncognito else { return nil }
        let note = SidebarItem(profileID: space.profileID, spaceID: space.id, section: .today, kind: .note,
                               title: NoteDocument.untitled)
        items[note.id] = note
        placeToday(note, after: nil, in: space, isNew: true)
        let document = NoteDocument()
        noteDocuments[note.id] = document
        store?.saveNote(id: note.id, profileID: note.profileID, document: document, createdAt: note.createdAt,
                        updatedAt: note.createdAt)
        notify()
        return note
    }

    /// The note's saved text (empty for an unknown note or one whose stored text can't be read).
    func noteDocument(_ id: UUID) -> NoteDocument {
        if let document = noteDocuments[id] { return document }
        guard items[id]?.kind == .note else { return NoteDocument() }
        let document = noteStored[id].flatMap { NoteDocument.decode($0.body) } ?? NoteDocument()
        noteDocuments[id] = document
        return document
    }

    /// (M14) Whether the note's stored text couldn't be read (the editor says so; the stored bytes stay until a change).
    func noteIsUnreadable(_ id: UUID) -> Bool {
        guard noteDocuments[id] == nil, let stored = noteStored[id] else { return false }
        return !stored.body.isEmpty && NoteDocument.decode(stored.body) == nil
    }

    /// The note's row follows what is typed on its first line, at once (no save: `updateNote` saves).
    func noteTitleChanged(_ id: UUID, to title: String) {
        guard let item = items[id], item.kind == .note, item.title != title else { return }
        item.title = title
        noteTitlesUnsaved.insert(id)
        for window in windows { window.workspace(self, noteTitleDidChange: id) }
    }

    /// Replaces a note's text (the editor calls it ~0.5 s after typing stops, and on leaving) and saves it; the JSON
    /// and the search text are made on the store's queue.
    func updateNote(_ id: UUID, document: NoteDocument, now: Date = Date()) {
        guard let item = items[id], item.kind == .note else { return }
        let changedTitle = item.title != document.title, isUnsaved = noteTitlesUnsaved.remove(id) != nil
        item.title = document.title
        noteDocuments[id] = document
        noteStored[id] = nil
        store?.saveNote(id: id, profileID: item.profileID, document: document, createdAt: item.createdAt, updatedAt: now)
        if changedTitle || isUnsaved { save([item]) }
        if changedTitle { for window in windows { window.workspace(self, noteTitleDidChange: id) } }
    }

    /// (Sync) A note another device wrote, already in the store. One that isn't in the sidebar is in the Library.
    func syncPutNote(_ note: ShelfNote) {
        guard let item = items[note.id], item.kind == .note else { return }
        let title = NoteDocument.decode(note.body)?.title ?? item.title, changedTitle = item.title != title
        item.title = title
        noteDocuments[note.id] = nil
        noteStored[note.id] = NoteRecord(id: note.id, profileID: item.profileID, title: title, body: note.body, createdAt: note.made, updatedAt: note.changed)
        if changedTitle { save([item]) }
        for window in windows {
            if changedTitle { window.workspace(self, noteTitleDidChange: note.id) }
            window.workspace(self, noteDidChangeElsewhere: note.id)
        }
    }

    /// (Sync) A note deleted on another device leaves the sidebar, and an Undo that was still up has nothing to bring back.
    func syncRemoveNote(_ id: UUID) {
        deletions.cancel(id)
        if items[id]?.kind == .note { delete(id) }
    }

    func syncNotesDidChange(_ didChange: Bool) {
        if didChange { for window in windows { window.workspaceNotesPutAwayDidChange(self) } }
    }

    /// Lets go of an Easel's or Note's content in memory (the store keeps, archives or cascades its own rows).
    private func forgetContent(_ id: UUID) {
        easels[id] = nil
        noteStored[id] = nil
        noteDocuments[id] = nil
        noteTitlesUnsaved.remove(id)
    }

    /// (M14) Brings an archived note back to the top of `space`'s Today list with its text. The shared closed-items
    /// stack calls this (the archive drawer goes through `restoreArchived`, which lands here).
    func restoreArchivedNote(_ id: UUID, into space: Space) async -> SidebarItem? {
        await restoreArchived(id, into: space)
    }

    private func restoreNote(_ record: ArchivedTabRecord, into space: Space, store: AereStore) async -> SidebarItem? {
        // (Separate profiles) Like an Easel, a note only comes back under the profile it was archived in.
        guard record.profileID == space.profileID, let stored = await store.storedNote(record.id),
              self.space(space.id) != nil else {
            store.archive(record)
            return nil
        }
        let item = SidebarItem(id: record.id, profileID: space.profileID, spaceID: space.id, section: .today,
                               kind: .note, title: stored.name ?? record.title)
        items[item.id] = item
        noteStored[item.id] = stored
        placeToday(item, after: nil, in: space)
        notify()
        return item
    }

    // MARK: Easels (M6)

    /// A new, empty Easel at the top of the Space's Today list, like a new tab ("Easel", "Easel 2", ...). It can be
    /// pinned afterwards, as a tab can.
    @discardableResult
    func newEasel(in space: Space) -> SidebarItem {
        let existing = Set(items.values.filter { $0.kind == .easel && $0.spaceID == space.id }.map(\.title))
        let easel = SidebarItem(profileID: space.profileID, spaceID: space.id, section: .today, kind: .easel,
                                title: Self.uniqueName("Sketchbook", taken: existing))
        items[easel.id] = easel
        placeToday(easel, after: nil, in: space, isNew: true)
        let record = EaselRecord(id: easel.id, spaceID: space.id, title: easel.title, document: EaselDocument(),
                                 createdAt: easel.createdAt, updatedAt: easel.createdAt)
        easels[easel.id] = record
        store?.saveEasel(record)
        notify()
        return easel
    }

    func easelDocument(_ id: UUID) -> EaselDocument {
        easels[id]?.document ?? EaselDocument()
    }

    /// (M15b) The Easel's saved undo history, oldest first.
    func easelUndo(_ id: UUID) -> [EaselDocument] {
        easels[id]?.undo ?? []
    }

    /// Replaces an Easel's content (every edit, drag and stroke ends here) and saves it; `undo` (nil = unchanged)
    /// is the canvas's history, saved with it (M15b).
    func updateEasel(_ id: UUID, document: EaselDocument, undo: [EaselDocument]? = nil) {
        guard let item = items[id], item.kind == .easel, let spaceID = item.spaceID else { return }
        var record = easels[id] ?? EaselRecord(id: id, spaceID: spaceID, title: item.title, document: document,
                                               createdAt: item.createdAt, updatedAt: Date())
        let newUndo = undo ?? record.undo
        guard record.document != document || record.undo != newUndo else { return }
        // (#362) The saved document couldn't be read: its bytes are copied to a file next to the Easel's pictures
        // before this first change replaces them. If no copy can be made, nothing is saved (the change stays on the
        // canvas only) and the notice says so.
        record.document = document
        record.undo = newUndo
        if let damaged = record.damagedDocument {
            guard let backup = keepDamagedEasel(damaged, id: id, profileID: item.profileID) else {
                easelDamage[id, default: EaselDamage()].backupFailed = true
                easels[id] = record
                for window in windows { window.workspace(self, easelDidChange: id) }
                return
            }
            record.damagedDocument = nil
            easelDamage[id] = EaselDamage(backup: backup)
        }
        record.spaceID = spaceID
        record.title = item.title
        record.updatedAt = Date()
        easels[id] = record
        store?.saveEasel(record)
        // (M15b QA) Every window's canvas of this Easel takes the change before pictures are pruned, so a stale
        // canvas in another window can't save a document that drops a clip the first window just added (#349).
        for window in windows { window.workspace(self, easelDidChange: id) }
        pruneEaselImages(record, profileID: item.profileID)
    }

    /// (#362) A notice for the Easel's canvas when its saved document couldn't be read (nil: it could).
    func easelDamageMessage(_ id: UUID) -> String? {
        guard let damage = easelDamage[id] else { return nil }
        if damage.backupFailed {
            return "This Sketchbook couldn't be read, and a copy of it couldn't be kept, so your changes aren't being saved. "
                + "The damaged Sketchbook is left as it was."
        }
        if damage.backup != nil {
            // (Polish 2026-12-13) Plain words: no folder or file names ("EaselImages" leaked here before).
            return "This Sketchbook's saved drawing couldn't be read, so it started fresh. Nothing was thrown away: "
                + "a copy of the damaged Sketchbook was kept alongside its pictures."
        }
        return "This Sketchbook couldn't be read, so it opened empty. The damaged copy is kept as it is; your first change "
            + "keeps it in a file next to the Sketchbook's pictures."
    }

    /// (#362) Writes the damaged document's bytes to `damaged-<time>.json` in the Easel's picture folder, synchronously
    /// (so the copy exists before the store's queue overwrites the row). Nil when there's no folder or the write failed.
    private func keepDamagedEasel(_ data: Data, id: UUID, profileID: UUID) -> URL? {
        guard let easelImages else { return nil }
        let folder = easelImages.folder(profileID: profileID, easelID: id)
        let stamp = Int(Date().timeIntervalSince1970 * 1000)
        let file = folder.appendingPathComponent("\(EaselImageStore.damagedPrefix)\(stamp).json", isDirectory: false)
        guard !FileManager.default.fileExists(atPath: file.path), EaselImageStore.writeNow(data, to: file) else { return nil }
        return file
    }

    /// (M15b) Deletes pictures that neither the document nor its undo history mention any more.
    private func pruneEaselImages(_ record: EaselRecord, profileID: UUID) {
        guard let easelImages else { return }
        let referenced = record.undo.reduce(into: record.document.imageFiles) { $0.formUnion($1.imageFiles) }
        guard easelImageFiles[record.id] != referenced else { return }
        easelImageFiles[record.id] = referenced
        easelImages.prune(profileID: profileID, easelID: record.id, keep: referenced)
    }

    /// (M15b) Stores a clip's picture as a file of the Easel; returns the name for `Clip.imageFile`.
    func storeEaselImage(_ data: Data, easelID: UUID, clipID: UUID) -> String? {
        guard let item = items[easelID], item.kind == .easel else { return nil }
        return easelImages?.write(data, profileID: item.profileID, easelID: easelID, clipID: clipID)
    }

    /// (M15b) Where a clip's picture file is (nil for an unknown Easel or a name the store didn't write).
    func easelImageURL(easelID: UUID, fileName: String) -> URL? {
        guard let item = items[easelID], item.kind == .easel else { return nil }
        return easelImages?.url(profileID: item.profileID, easelID: easelID, fileName: fileName)
    }

    /// (M15b) Renames an Easel (its sidebar row, canvas title and stored record).
    func renameEasel(_ id: UUID, to name: String) throws {
        let trimmed = PageText.singleLine(name).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw WorkspaceError.emptyName }
        let title = String(trimmed.prefix(120))
        // (Managing things) The Library lists the ones put away too.
        guard let item = items[id] else { store?.renameArchivedEasel(id, title: title); return }
        guard item.kind == .easel else { throw WorkspaceError.notFound }
        guard title != item.title else { return }
        item.title = title
        save([item])
        if var record = easels[id] {
            record.title = title
            record.updatedAt = Date()
            easels[id] = record
            // (#362) A damaged Easel's row keeps its bytes: only the title changes.
            if record.damagedDocument != nil {
                store?.renameEasel(id, title: title, updatedAt: record.updatedAt)
            } else {
                store?.saveEasel(record)
            }
        }
        notify()
    }

    /// The Easel a web clip goes to: the Space's most recently used one.
    func lastUsedEasel(in space: Space) -> SidebarItem? {
        items.values.filter { $0.kind == .easel && $0.spaceID == space.id }.max { $0.lastActiveAt < $1.lastActiveAt }
    }

    /// A pinned folder (unique name), optionally created around an existing tab.
    @discardableResult
    func newFolder(in space: Space, parentID: UUID? = nil, containing itemID: UUID? = nil, name: String? = nil) -> SidebarItem {
        let existing = Set(items.values.filter { $0.kind == .folder && $0.spaceID == space.id }.map(\.title))
        let folder = SidebarItem(profileID: space.profileID, spaceID: space.id, section: .pinned, kind: .folder,
                                 parentID: parentID, title: Self.uniqueName(name ?? "Folder", taken: existing))
        items[folder.id] = folder
        if let itemID, let item = items[itemID], item.spaceID == space.id || item.section == .today {
            // The folder takes the tab's place.
            let index = item.section == .pinned && item.parentID == parentID
                ? siblings(of: item).firstIndex { $0 === item } : nil
            place(folder, at: index)
            move(itemID, to: .pinned, parentID: folder.id, index: nil, in: space, notifying: false)
        } else {
            place(folder, at: nil)
        }
        notify()
        return folder
    }

    /// (Tidy Tabs) A folder in Today (unique name among the Space's Today folders, at the top level). With `itemID`
    /// (a Today tab, Easel or Note of this Space) the folder takes that item's place and holds it; otherwise it goes
    /// to the top of Today.
    @discardableResult
    func newTodayFolder(in space: Space, containing itemID: UUID? = nil, name: String? = nil) -> SidebarItem {
        let taken = Set(todayFolders(in: space).map(\.title))
        let folder = SidebarItem(profileID: space.profileID, spaceID: space.id, section: .today, kind: .folder,
                                 title: Self.uniqueName(name ?? "Folder", taken: taken))
        items[folder.id] = folder
        if let itemID, let item = items[itemID], item.section == .today, item.spaceID == space.id, item.kind != .folder {
            let index = item.parentID == nil ? siblings(of: item).firstIndex { $0 === item } : nil
            place(folder, at: index)
            move(itemID, to: .today, parentID: folder.id, index: nil, in: space, notifying: false)
        } else {
            place(folder, at: 0)
        }
        notify()
        return folder
    }

    /// (Tidy Tabs) Removes Today folders of the Space that hold nothing (after a close, an archive, a tidy).
    func pruneEmptyTodayFolders(spaceID: UUID?) {
        guard let spaceID, let space = space(spaceID) else { return }
        let empty = todayFolders(in: space).filter { folder in !items.values.contains { $0.parentID == folder.id } }
        guard !empty.isEmpty else { return }
        for folder in empty {
            items[folder.id] = nil
            notePrunedTodayFolder(folder.record)
        }
        store?.deleteItems(empty.map(\.id))
        notify()
    }

    /// (Playtest 2026-12-12) The Today folder an item just left (Pin, Add to Favorites, Move to Space, Move to Folder, a
    /// drag) goes when that left it empty, as after a close or an archive. Only that folder: an empty one made on purpose
    /// elsewhere (a fresh "New Folder", Tidy Tabs filling folders) is left alone.
    private func pruneTodayFolderIfEmpty(_ folderID: UUID?, notifying: Bool = true) {
        guard let folderID, let folder = items[folderID], folder.kind == .folder, folder.section == .today,
              !items.values.contains(where: { $0.parentID == folderID }) else { return }
        items[folderID] = nil
        notePrunedTodayFolder(folder.record)
        store?.deleteItems([folderID])
        if notifying { notify() }
    }

    func renameFolder(_ id: UUID, to name: String) throws {
        guard let folder = items[id], folder.kind == .folder else { throw WorkspaceError.notFound }
        // (Playtest 2026-12-12) Cleaned and capped like Space and profile names (#655): no control or bidi characters.
        let trimmed = Self.cleanedName(name)
        guard !trimmed.isEmpty else { throw WorkspaceError.emptyName }
        guard trimmed.count <= Self.maxNameLength else { throw WorkspaceError.nameTooLong }
        folder.title = trimmed
        liveFolders.renamedByUser(id)
        save([folder])
        notify()
    }

    func setFolderExpanded(_ id: UUID, _ expanded: Bool) {
        guard let folder = items[id], folder.kind == .folder, folder.isExpanded != expanded else { return }
        folder.isExpanded = expanded
        save([folder])
        notify()
    }

    /// Today folders removed only because they emptied (`pruneEmptyTodayFolders`: a close, an archive, a tidy, in any
    /// window), newest last: ⇧⌘T on a tab closed from one brings it back (`todayFolder(_:in:)`). In memory only. A folder
    /// removed on purpose (Delete Folder, "Remove Folder, Keep Tabs") is taken out, so it stays removed.
    private var prunedTodayFolders: [SidebarItemRecord] = []
    private static let prunedTodayFoldersLimit = 50

    private func notePrunedTodayFolder(_ record: SidebarItemRecord) {
        prunedTodayFolders.removeAll { $0.id == record.id }
        prunedTodayFolders.append(record)
        if prunedTodayFolders.count > Self.prunedTodayFoldersLimit {
            prunedTodayFolders.removeFirst(prunedTodayFolders.count - Self.prunedTodayFoldersLimit)
        }
    }

    private func forgetPrunedTodayFolder(_ id: UUID) {
        prunedTodayFolders.removeAll { $0.id == id }
    }

    /// Folders whose `restoreDeleted` is running (it awaits the store before it puts anything back).
    private var restoringFolders: Set<UUID> = []
    /// What only this Mac had in a Space that another Mac deleted, for Put It Back (until Aere quits).
    private struct SyncKeptThings {
        var pinned: [DeletedItem] = []
        var today: [UUID] = []
    }
    private var syncKept: [UUID: SyncKeptThings] = [:]
    /// `restoreDeleted` is at work on it.
    func isRestoring(_ id: UUID) -> Bool { restoringFolders.contains(id) }

    /// The items inside a folder, any depth, parents before children (the folder itself not included).
    func itemsInside(folder id: UUID) -> [SidebarItem] {
        guard let folder = items[id], folder.kind == .folder else { return [] }
        return Array(folderTree(folder).dropFirst())
    }

    /// The row itself, then, for a folder, everything in it depth-first, in sidebar order.
    private func folderTree(_ folder: SidebarItem) -> [SidebarItem] {
        var tree: [SidebarItem] = []
        func collect(_ item: SidebarItem) {
            tree.append(item)
            guard item.kind == .folder else { return }
            for child in ordered(items.values.filter { $0.parentID == item.id }) { collect(child) }
        }
        collect(folder)
        return tree
    }

    /// Deletes a folder and everything in it: its tabs close, folders inside go too, and an Easel or a note goes to
    /// the archive (kept there for 30 days, `ArchivePolicy.retention`). Returns what `restoreDeleted` needs to put it all
    /// back (Undo, ⇧⌘T). A live folder comes back with its feed, the feed's rows and the user's own items in it.
    /// (Owner's call 2026-12-12: deleting a folder used to move its contents up a level, which left Tidy Tabs' folders'
    /// tabs behind. "Remove Folder, Keep Tabs" (`ungroupFolder`) still does that.)
    ///
    /// (Managing things) One pinned tab, favorite, note or Sketchbook is deleted the same way, so it comes back the same
    /// way. A tab stays in the archive ("Tabs put away"). A note or a Sketchbook deleted by itself leaves it when its Undo is
    /// over (`ItemDeletions`). A Today tab is closed, never deleted.
    @discardableResult
    func delete(_ id: UUID) -> DeletedItem? {
        forgetPrunedTodayFolder(id)
        guard let root = items[id], root.kind != .tab || root.section != .today else { return nil }
        let title = root.displayTitle
        var tree = folderTree(root)
        let feeds = tree.filter { $0.kind == .folder }.compactMap { liveFolders.backup(of: $0.id) }
        for item in tree where item.kind == .folder { liveFolders.willDelete(folder: item.id) }
        tree.removeAll { items[$0.id] == nil }  // a live folder's feed rows are gone already
        var rows: [DeletedItem.Row] = []
        var deleted: [UUID] = []
        var leftOutAgentTabs = false
        for item in tree {
            var record = item.record
            var archived = false
            var keptEasel: EaselRecord?
            var keptNote: NoteRecord?
            switch item.kind {
            case .tab:
                record.interactionState = item.tab?.captureInteractionState() ?? item.interactionState
                if item.section == .today, let shown = item.tab?.state.url { record.url = shown.absoluteString }
                if let title = item.tab?.state.title, !title.isEmpty { record.title = title }
                if item.section != .today, let store {
                    // (Owner 2026-12-12) A pinned tab goes to the archive (30 days), at the page it showed, with its
                    // back/forward list: it can still come back from Library ▸ Archive once Undo and ⇧⌘T are gone.
                    store.archive(ArchivedTabRecord(id: item.id, profileID: item.profileID, spaceID: item.spaceID,
                                                    url: (item.tab?.state.url ?? item.url)?.absoluteString ?? record.url,
                                                    title: record.title, interactionState: record.interactionState,
                                                    archivedAt: Date(), lastActiveAt: item.lastActiveAt))
                    archived = true
                } else {
                    deleted.append(item.id)
                }
                item.tab?.close()
                item.tab = nil
            case .easel, .note:
                if let store {
                    // Like closing a Today Easel or note: the row goes to the archive, the content stays in the store.
                    store.archive(ArchivedTabRecord(id: item.id, profileID: item.profileID, spaceID: item.spaceID, url: nil,
                                                    title: item.title, interactionState: nil, archivedAt: Date(),
                                                    lastActiveAt: item.lastActiveAt, kind: item.kind.rawValue))
                    archived = true
                } else {
                    // No store to archive into: the content goes with the snapshot, for Undo.
                    keptEasel = easels[item.id]
                    keptNote = noteStored[item.id]
                    deleted.append(item.id)
                }
                forgetContent(item.id)
                easelDamage[item.id] = nil
            case .folder:
                deleted.append(item.id)
            }
            // (2026-12-12) An agent's tab using another profile's data (`dataProfileID`) isn't kept for Undo / ⇧⌘T: its
            // record has no `dataProfileID`, so it would come back as the person's tab, loading the agent's page and
            // back/forward list with the person's cookies, and be saved. It closes, as ⌘W closes it.
            if item.kind == .tab, item.dataProfileID != nil {
                leftOutAgentTabs = true
            } else {
                rows.append(DeletedItem.Row(record: record, archived: archived, easel: keptEasel, note: keptNote))
            }
            items[item.id] = nil
        }
        store?.deleteItems(deleted)
        // (#803) The gap it leaves in its container stays.
        if root.kind != .folder, root.section == .today { pruneEmptyTodayFolders(spaceID: root.spaceID) }
        notify()
        return rows.isEmpty ? nil : DeletedItem(rows: rows, clearedMark: cleared.mark, leftOutAgentTabs: leftOutAgentTabs, title: title, feeds: feeds)
    }

    /// Whose a deleted item is now: its Space may have moved to another profile since.
    func currentProfile(of deleted: DeletedItem) -> UUID? {
        deleted.rows.first?.record.spaceID.flatMap { space($0)?.profileID }
    }

    /// What Undo and ⇧⌘T may still bring back of it: not its pages once the history was cleared. Nil: nothing.
    func afterClearing(_ deleted: DeletedItem) -> DeletedItem? {
        // (The history of the profile it was deleted in, also when its Space belongs to another one by now.)
        guard let profileID = deleted.rows.first?.record.profileID,
              cleared.hasClearedHistory(closed: deleted.deletedAt, profileID: profileID, after: deleted.clearedMark) else { return deleted }
        return deleted.withoutPages
    }

    /// Puts a deleted folder back where it was with everything that was in it (Undo, ⇧⌘T): tabs reopen unloaded with
    /// their back/forward lists, Easels and notes come back out of the archive. Something restored from the archive
    /// meanwhile (or expired), or archived again, stays where it is now. Nil when the folder can't come back (it's back
    /// already, its Space is gone, or nothing that was in a Today folder would come back with it; its Space may have moved
    /// to another profile). Once the history was cleared, also while this waits for the database, only its notes and Sketchbooks.
    @discardableResult
    func restoreDeleted(_ deleted: DeletedItem) async -> SidebarItem? {
        guard var deleted = afterClearing(deleted) else { return nil }
        deletions.cancel(deleted.id)
        // (Review) One restore of a folder at a time: Undo and ⇧⌘T at once must not split its rows between them.
        guard let first = deleted.rows.first, items[first.record.id] == nil,
              restoringFolders.insert(first.record.id).inserted else { return nil }
        defer { restoringFolders.remove(first.record.id) }
        // (Review) Every store read first; then everything goes in at once below, with no suspension point between the
        // checks and the inserts, so a quit or `pruneEmptyTodayFolders` can't run in the middle and orphan rows.
        enum Taken { case tab(ArchivedTabRecord), easel(ArchivedTabRecord, EaselRecord), note(ArchivedTabRecord, NoteRecord) }
        var taken: [UUID: Taken] = [:]
        // (Review) Archived again since (restored from the archive, then archived anew): that row stays in the archive.
        var archivedSince: Set<UUID> = []
        if let store {
            for row in deleted.rows where row.record.kind != .folder && items[row.record.id] == nil {
                // Only looked at first: what stays in the archive is never out of it, not even for a moment.
                guard let date = await store.archivedDate(row.record.id) else { continue }
                // A Today tab isn't archived with its folder, so one that is in the archive went there since.
                if !row.archived || date > deleted.deletedAt.addingTimeInterval(1) {
                    archivedSince.insert(row.record.id)
                    continue
                }
                guard let archived = await takeFromArchive(row.record.id, store) else { continue }
                if row.record.kind == .tab {
                    taken[row.record.id] = .tab(archived)
                } else if row.record.kind == .easel {
                    if let stored = await store.storedEasel(row.record.id) { taken[row.record.id] = .easel(archived, stored) }
                    else { store.archive(archived) }
                } else {
                    if let stored = await store.storedNote(row.record.id) { taken[row.record.id] = .note(archived, stored) }
                    else { store.archive(archived) }
                }
            }
        }
        func giveBack(_ ids: some Sequence<UUID>) {
            for id in ids {
                switch taken[id] {
                case .tab(let archived), .easel(let archived, _), .note(let archived, _): store?.archive(archived)
                case nil: break
                }
            }
        }
        guard items[first.record.id] == nil, let left = afterClearing(deleted),  // (cleared while the store was read)
              first.record.spaceID.map({ space($0) != nil }) ?? (profile(first.record.profileID) != nil) else {
            giveBack(taken.keys)
            return nil
        }
        giveBack(Set(taken.keys).subtracting(left.rows.map(\.record.id)))
        deleted = left
        // A Today folder goes when its last tab does, so it doesn't come back when nothing that was in it would.
        let contents = deleted.rows.filter { $0.record.kind != .folder }
        if first.record.section == .today, !contents.isEmpty || deleted.leftOutAgentTabs, !contents.contains(where: { row in
            items[row.record.id] == nil && !archivedSince.contains(row.record.id)
                && (!row.archived || row.record.kind == .tab || taken[row.record.id] != nil)
        }) { return nil }
        var restored: [SidebarItem] = []
        var restoredIDs: Set<UUID> = []
        for row in deleted.rows {
            var record = row.record
            if record.id == first.record.id {
                // Its own parent folder went meanwhile: a Today folder that only emptied comes back with it, else it comes
                // back at the top level.
                if let parentID = record.parentID, items[parentID]?.kind != .folder {
                    record.parentID = record.spaceID.flatMap(space(_:)).flatMap { todayFolder(parentID, in: $0) }?.id
                }
            } else {
                guard let parentID = record.parentID, restoredIDs.contains(parentID) else {
                    giveBack([record.id])
                    continue
                }
            }
            // Already back some other way (restored from the archive): left where it is. Nothing of it was taken.
            guard items[record.id] == nil else { continue }
            if row.archived {
                switch taken[record.id] {
                case .tab:
                    break  // the snapshot's record has its pinned address and back/forward list
                case .easel(_, var stored):
                    // (Review) Its row says its Space again: it lost it in the archive when that Space moved to another profile.
                    stored.spaceID = record.spaceID
                    easels[record.id] = stored
                    if let spaceID = record.spaceID { store?.moveEasel(record.id, to: spaceID) }
                    if stored.damagedDocument != nil { easelDamage[record.id] = EaselDamage() }
                case .note(_, let stored):
                    noteStored[record.id] = stored
                case nil:
                    // An Easel or a note needs what the archive kept (gone: cleared or expired). A tab needs only the
                    // snapshot, so it still comes back, unless it was archived again since.
                    guard record.kind == .tab, !archivedSince.contains(record.id) else { continue }
                }
            } else if archivedSince.contains(record.id) {
                continue
            } else if var easel = row.easel {
                easel.spaceID = record.spaceID
                easels[record.id] = easel
            } else if let note = row.note {
                noteStored[record.id] = note
            }
            let item = SidebarItem(record: record)
            item.savedPlacement = nil
            items[item.id] = item
            restored.append(item)
            restoredIDs.insert(item.id)
        }
        guard let root = restored.first, root.id == first.record.id else { return nil }
        // Its Space moved to another profile meanwhile: what comes back does too, as the rest of the Space did.
        if let space = root.spaceID.flatMap(space(_:)), space.profileID != root.profileID {
            for item in restored { rebind(item, to: space.profileID) }
        }
        // Back in its old place among what is there now.
        let index = siblings(of: root).filter { $0 !== root && $0.sortOrder < root.sortOrder }.count
        place(root, at: index)  // the folder's row first, then the rows inside it
        save(Array(restored.dropFirst()))
        for item in restored where item.kind == .tab && item.interactionState != nil {
            store?.saveInteractionState(item.interactionState, for: item.id)
        }
        for feed in deleted.feeds where restoredIDs.contains(feed.folderID) { liveFolders.putBack(feed) }
        notify()
        return root
    }

    /// Removes only the folder; what was in it moves up to the folder's parent, in the folder's place ("Remove Folder,
    /// Keep Tabs").
    func ungroupFolder(_ id: UUID) {
        forgetPrunedTodayFolder(id)
        guard let folder = items[id], folder.kind == .folder else { return }
        liveFolders.willDelete(folder: id)
        var list = siblings(of: folder)
        let index = list.firstIndex { $0 === folder } ?? list.count
        list.removeAll { $0 === folder }
        let contents = ordered(items.values.filter { $0.parentID == folder.id })
        for child in contents { child.parentID = folder.parentID }
        list.insert(contentsOf: contents, at: min(index, list.count))
        items[id] = nil
        // The contents are saved in their new place first: deleting the folder's row takes every row still inside it along
        // (ON DELETE CASCADE), and a row written again afterwards has lost its back/forward list.
        renumber(list)
        store?.deleteItems([id])
        notify()
    }

    /// General move (context menu and drag & drop): into `section` of `space`, under `parentID`, at `index`.
    func move(_ id: UUID, to section: SidebarSection, parentID: UUID?, index: Int?, in space: Space,
              notifying: Bool = true) {
        guard let item = items[id], mayPlace(item, in: section, parentID: parentID) else { return }
        // (Tidy Tabs) A folder takes items of its own section only (Pinned folders or, one level deep, Today folders).
        if let parentID {
            guard let parent = items[parentID], parent.kind == .folder, parent.section == section else { return }
        }
        if item.profileID != space.profileID { rebind(item, to: space.profileID, landingIn: section) }
        // (2026-12-12) An agent's tab pinned or made a favorite becomes the person's (it couldn't be saved otherwise).
        if item.dataProfileID != nil, section != .today { keepShownPage(item); rebind(item, to: space.profileID) }
        // (M9) A Today tab that becomes pinned or a favorite keeps the page it is showing now (as `pin()` does).
        if item.section == .today, section != .today, item.kind == .tab { keepShownPage(item) }
        let oldParentID = item.parentID
        item.section = section
        item.parentID = parentID
        item.spaceID = section == .favorite ? nil : space.id
        if section == .favorite { item.profileID = space.profileID }
        if item.kind == .folder { moveDescendants(of: item, to: space) }
        // (#803) The container it left keeps its gap (the order of the rest is unchanged).
        place(item, at: index)
        if oldParentID != parentID { pruneTodayFolderIfEmpty(oldParentID, notifying: false) }
        if notifying { notify() }
    }

    // MARK: Drag and drop (M9)

    /// Whether `id` may be dropped on `target` while the window shows `space` (what the drop indicator offers).
    /// (M15a) `foreign`: the drag came from another window, so a tab of another Space (or profile) may come in.
    func canDrop(_ id: UUID, on target: SidebarDropTarget, in space: Space, foreign: Bool = false) -> Bool {
        resolveDrop(id, on: target, in: space, foreign: foreign) != nil
    }

    /// Moves `id` to `target` (sidebar drag and drop; tests call it directly too). Same-profile moves keep
    /// the tab's web view, so a live tab is not reloaded. Returns false when the drop isn't allowed.
    /// (M15a) `foreign`: dropped from another window's sidebar (see `canDrop`). A tab from another profile can't
    /// keep its page and reopens under this one (`rebind`).
    @discardableResult
    func drop(_ id: UUID, on target: SidebarDropTarget, in space: Space, foreign: Bool = false) -> Bool {
        guard let resolved = resolveDrop(id, on: target, in: space, foreign: foreign) else { return false }
        switch resolved {
        case .space(let other):
            moveToSpace(id, spaceID: other)
        case .container(let section, let parentID, let index):
            if let item = items[id], item.section == section, item.parentID == parentID,
               section == .favorite ? item.profileID == space.profileID : item.spaceID == space.id,
               siblings(of: item).firstIndex(where: { $0 === item }) == index {
                return true  // Dropped where it already is.
            }
            move(id, to: section, parentID: parentID, index: index, in: space)
        }
        return true
    }

    private enum ResolvedDrop {
        case container(SidebarSection, parentID: UUID?, index: Int?)
        case space(UUID)
    }

    /// Turns a drop target into a container + index (counted without the dragged item), or nil if the drop
    /// isn't allowed: folders live only in Pinned, Easels and Notes in Pinned or Today, a folder can't go into itself, Favorites and
    /// other Spaces take tabs only, and items must belong to the Space (or, for favorites, its profile).
    private func resolveDrop(_ id: UUID, on target: SidebarDropTarget, in space: Space, foreign: Bool = false) -> ResolvedDrop? {
        guard let item = items[id], isItem(item, visibleIn: space) || (foreign && item.kind == .tab) else { return nil }
        func index(of anchorID: UUID, after: Bool) -> (SidebarItem, Int)? {
            guard anchorID != id, let anchor = items[anchorID], isItem(anchor, visibleIn: space) else { return nil }
            let list = siblings(of: anchor).filter { $0 !== item }
            guard let position = list.firstIndex(where: { $0 === anchor }) else { return nil }
            return (anchor, after ? position + 1 : position)
        }
        let section: SidebarSection, parentID: UUID?, position: Int?
        switch target {
        case .space(let spaceID):
            guard item.kind == .tab, spaceID != space.id, item.spaceID != spaceID || item.section != .today,
                  self.space(spaceID) != nil else { return nil }
            return .space(spaceID)
        case .before(let anchorID), .after(let anchorID):
            let isAfter = if case .after = target { true } else { false }
            guard let (anchor, at) = index(of: anchorID, after: isAfter) else { return nil }
            (section, parentID, position) = (anchor.section, anchor.parentID, at)
        case .intoFolder(let folderID, let at):
            guard let folder = items[folderID], folder.kind == .folder, folder.spaceID == space.id,
                  folder.section == .pinned || folder.section == .today else { return nil }
            (section, parentID, position) = (folder.section, folderID, at)
        case .section(let target, let at):
            (section, parentID, position) = (target, nil, at)
        }
        guard mayPlace(item, in: section, parentID: parentID) else { return nil }
        return .container(section, parentID: parentID, index: position)
    }

    /// Rules every move and drop share: a folder stays where folders may live, Easels and Notes are never favorites,
    /// and no folder goes inside itself or its own descendants.
    private func mayPlace(_ item: SidebarItem, in section: SidebarSection, parentID: UUID?) -> Bool {
        if item.kind == .folder && !Self.folderMayLive(item, in: section, parentID: parentID) { return false }
        if (item.kind == .easel || item.kind == .note) && section == .favorite { return false }
        var cursor = parentID
        while let current = cursor {
            if current == item.id { return false }
            cursor = items[current]?.parentID
        }
        return true
    }

    /// (Tidy Tabs) Where a folder may be put: Pinned folders stay in Pinned (as before), Today folders stay at the top
    /// level of Today (one level deep). A folder never changes section.
    private static func folderMayLive(_ folder: SidebarItem, in section: SidebarSection, parentID: UUID?) -> Bool {
        switch section {
        case .pinned: folder.section == .pinned
        case .today: folder.section == .today && parentID == nil
        case .favorite: false
        }
    }

    private func moveDescendants(of folder: SidebarItem, to space: Space) {
        for child in items.values where child.parentID == folder.id {
            if child.profileID != space.profileID { rebind(child, to: space.profileID) }
            child.spaceID = space.id
            save([child])
            if child.kind == .folder { moveDescendants(of: child, to: space) }
        }
    }

    /// Moves a tab to another Space: (Playtest 2026-12-12) a pinned tab stays pinned, at the top of that Space's Pinned
    /// (top level: its folder stays behind); a Today tab goes to the top of its Today. A favorite (shown in every Space
    /// of its profile, so it has no Space to leave) dropped on a Space's dot becomes a Today tab there, as before.
    func moveToSpace(_ id: UUID, spaceID: UUID) {
        guard let item = items[id], let target = space(spaceID), item.kind == .tab else { return }
        let section: SidebarSection = item.section == .pinned ? .pinned : .today
        move(id, to: section, parentID: nil, index: 0, in: target)
    }

    /// A tab changing profile can't keep its web view (different data store): keep its back/forward list
    /// and reopen it under the new profile. `section`: where the move puts it, when that isn't the section it is in.
    private func rebind(_ item: SidebarItem, to profileID: UUID, landingIn section: SidebarSection? = nil) {
        // (M15a QA, owner's default) The page loads again under the other profile: its next tab handle shows the
        // same "Reloaded in <profile>" banner as Little Arc's cross-profile promotion.
        if item.kind == .tab, item.profileID != profileID, let from = profile(item.profileID)?.name,
           let to = profile(profileID)?.name, let url = item.tab.flatMap(Self.pageOnScreenURL(of:)) ?? item.tab?.state.url ?? item.url {
            item.pendingProfileNotice = ProfileMoveNotice(url: url, fromProfile: from, toProfile: to)
        }
        if let tab = item.tab {
            item.interactionState = tab.captureInteractionState()
            // (#518) The committed page, not a provisional URL (a download or a load still pending).
            // A tab that stays pinned (or a favorite) keeps its own address: the page it was on is in its back/forward list.
            let keepsHome = item.section != .today && (section ?? item.section) != .today
            if !keepsHome, let url = Self.pageOnScreenURL(of: tab) ?? tab.state.url { item.url = url }
            tab.close()
            item.tab = nil
        }
        if item.kind == .easel { easelImages?.moveEasel(item.id, from: item.profileID, to: profileID) }  // (#657)
        item.profileID = profileID
        item.dataProfileID = nil  // (2026-12-12) Moved by the person: now an ordinary tab of that profile.
        item.guestData = nil
        if item.kind == .tab { store?.saveInteractionState(item.interactionState, for: item.id) }
        if item.kind == .note {
            // (M14) The note's text follows its row to the other profile.
            noteStored[item.id]?.profileID = profileID
            store?.rebindNote(item.id, profileID: profileID)
        }
    }

    // MARK: Live Folder rows (M14)

    func addLiveRow(_ row: SidebarItem) { items[row.id] = row }
    func saveLiveRows(_ rows: some Collection<SidebarItem>) { save(Array(rows)) }
    func removeLiveRows(_ rows: [SidebarItem]) { if !rows.isEmpty { remove(rows) } }

    // MARK: Split View

    func splitGroup(containing itemID: UUID) -> SplitGroup? {
        splitGroups.first { $0.itemIDs.contains(itemID) }
    }

    func splitGroup(_ id: UUID) -> SplitGroup? { splitGroups.first { $0.id == id } }

    /// Adds `itemID` to the Split View of `anchorID` (creating one from the two tabs if the anchor isn't split
    /// yet). Both must be tab items shown in `space`. A tab leaves any other split it was in. Throws
    /// `.alreadyInSplit` for a tab already in the anchor's split and `.splitFull` at 4 panes.
    /// (M15a) `index` places the new pane (nil = last; for a new split 0 puts it before the anchor) and `layout`
    /// is the new split's layout (an existing split keeps its own).
    @discardableResult
    func addToSplit(_ itemID: UUID, joining anchorID: UUID, in space: Space, at index: Int? = nil,
                    layout: SplitLayout = .horizontal) throws -> SplitGroup {
        guard itemID != anchorID else { throw WorkspaceError.alreadyInSplit }
        guard let item = items[itemID], let anchor = items[anchorID], item.kind == .tab, anchor.kind == .tab,
              isItem(item, visibleIn: space), isItem(anchor, visibleIn: space) else { throw WorkspaceError.notFound }
        // A favorite split in another Space isn't split here: it leaves that one, as a tab that joins a split does.
        if let group = splitGroup(containing: anchorID), group.spaceID == space.id {
            guard !group.itemIDs.contains(itemID) else { throw WorkspaceError.alreadyInSplit }
            guard group.itemIDs.count < SplitGroup.maxPanes else { throw WorkspaceError.splitFull }
            detachFromSplit(itemID)
            group.itemIDs.insert(itemID, at: min(max(0, index ?? group.itemIDs.count), group.itemIDs.count))
            group.fractions = Array(repeating: 1 / Double(group.itemIDs.count), count: group.itemIDs.count)
            store?.saveSplitGroup(group.record)
            notify()
            return group
        }
        detachFromSplit(itemID)
        detachFromSplit(anchorID)
        let group = SplitGroup(spaceID: space.id, itemIDs: index == 0 ? [itemID, anchorID] : [anchorID, itemID],
                               layout: layout)
        splitGroups.append(group)
        store?.saveSplitGroup(group.record)
        notify()
        return group
    }

    /// Puts `itemID` in the pane `paneItemID` holds (a sidebar tab dropped on the middle of a pane, as in Arc). The
    /// split keeps its layout, pane order and sizes; the replaced tab leaves the split and stays where it is in the
    /// sidebar, open. The new tab leaves any other split it was in. Both must be tabs shown in `space`; throws
    /// `.alreadyInSplit` for a tab already in that split (its own pane included) and `.notFound` for a pane that
    /// isn't in a split of `space`. Allowed at 4 panes (nothing is added).
    @discardableResult
    func replaceInSplit(_ paneItemID: UUID, with itemID: UUID, in space: Space) throws -> SplitGroup {
        guard itemID != paneItemID else { throw WorkspaceError.alreadyInSplit }
        guard let item = items[itemID], let pane = items[paneItemID], item.kind == .tab, pane.kind == .tab,
              isItem(item, visibleIn: space), isItem(pane, visibleIn: space),
              let group = splitGroup(containing: paneItemID), group.spaceID == space.id else {
            throw WorkspaceError.notFound
        }
        guard !group.itemIDs.contains(itemID) else { throw WorkspaceError.alreadyInSplit }
        detachFromSplit(itemID)
        guard let index = group.itemIDs.firstIndex(of: paneItemID) else { throw WorkspaceError.notFound }
        group.itemIDs[index] = itemID
        store?.saveSplitGroup(group.record)
        notify()
        return group
    }

    /// (M15a) Arranges a Split View side by side, stacked or as a grid. The panes keep their tabs and web views.
    func setSplitLayout(_ groupID: UUID, _ layout: SplitLayout) {
        guard let group = splitGroup(groupID), group.layout != layout else { return }
        group.layout = layout
        store?.saveSplitGroup(group.record)
        notify()
    }

    /// (M15a) The grid's left column width and top row height after a divider drag (saved; windows aren't notified).
    func setSplitGridFractions(_ groupID: UUID, column: Double, row: Double) {
        guard let group = splitGroup(groupID) else { return }
        group.gridFractions = [column, row]
        group.normalizeFractions()
        store?.saveSplitGroup(group.record)
    }

    /// Takes a tab out of its Split View; a split left with one tab dissolves.
    func removeFromSplit(_ itemID: UUID) {
        guard detachFromSplit(itemID) else { return }
        notify()
    }

    private func dropSplitGroup(_ group: SplitGroup) {
        splitGroups.removeAll { $0 === group }
        store?.deleteSplitGroup(group.id)
    }

    @discardableResult
    private func detachFromSplit(_ itemID: UUID) -> Bool {
        guard let group = splitGroup(containing: itemID), let index = group.itemIDs.firstIndex(of: itemID) else {
            return false
        }
        group.itemIDs.remove(at: index)
        let removed = group.fractions.indices.contains(index) ? group.fractions.remove(at: index) : 0
        // The freed width goes to the neighbour that takes the pane's place.
        if !group.fractions.isEmpty {
            group.fractions[min(index, group.fractions.count - 1)] += removed
        }
        group.normalizeFractions()
        if group.itemIDs.count < 2 {
            dropSplitGroup(group)
        } else {
            store?.saveSplitGroup(group.record)
        }
        return true
    }

    /// Dissolves a Split View; its tabs stay where they are in the sidebar.
    func unsplit(_ groupID: UUID) {
        guard let group = splitGroup(groupID) else { return }
        dropSplitGroup(group)
        notify()
    }

    /// Swaps two panes (their tabs trade places; the widths stay with the positions).
    func swapPanes(_ groupID: UUID, _ first: Int, _ second: Int) {
        guard let group = splitGroup(groupID), group.itemIDs.indices.contains(first),
              group.itemIDs.indices.contains(second), first != second else { return }
        group.itemIDs.swapAt(first, second)
        store?.saveSplitGroup(group.record)
        notify()
    }

    /// New pane widths after a divider drag (saved; no sidebar change, so windows aren't notified).
    func setSplitFractions(_ groupID: UUID, _ fractions: [Double]) {
        guard let group = splitGroup(groupID), fractions.count == group.itemIDs.count else { return }
        group.fractions = fractions
        group.normalizeFractions()
        store?.saveSplitGroup(group.record)
    }

    /// Drops panes whose tab is gone, closed into another Space or no longer a tab, and splits left with fewer
    /// than two panes. Runs before every notification, so every mutation path (close, archive, move, delete)
    /// keeps the groups valid.
    private func pruneSplitGroups() {
        for group in splitGroups {
            guard let space = space(group.spaceID) else {
                dropSplitGroup(group)
                continue
            }
            var seen = Set<UUID>()
            let valid = group.itemIDs.filter { id in
                guard seen.insert(id).inserted, let item = items[id], item.kind == .tab else { return false }
                return isItem(item, visibleIn: space)
            }
            guard valid != group.itemIDs else { continue }
            for id in group.itemIDs where !valid.contains(id) { detachFromSplit(id) }
            if valid.count < 2, splitGroups.contains(where: { $0 === group }) { dropSplitGroup(group) }
        }
    }

    // MARK: Spaces

    @discardableResult
    func createSpace(name: String, theme: SpaceTheme, profileID: UUID? = nil) throws -> Space {
        let trimmed = try validatedName(name, taken: spaces.map(\.name))
        let profile = profileID.flatMap(profile(_:)) ?? profiles[0]
        let space = Space(record: SpaceRecord(id: UUID(), name: trimmed, profileID: profile.id, theme: theme.rawValue,
                                              sortOrder: (spaces.map(\.sortOrder).max() ?? -1) + 1, selectedItemID: nil,
                                              createdAt: Date()))
        spaces.append(space)
        // (Play-test 2026-12-13) Settings' "Block ads and trackers" switched off turns blocking off everywhere; a
        // Space made afterwards follows it instead of quietly blocking again (and the switch reading Off).
        if contentBlocking?.newSpacesStartOff == true { contentBlocking?.setEnabled(false, inSpace: space.id) }
        store?.saveSpace(space.record)
        notify()
        return space
    }

    /// `clearsColor`: a preset theme was chosen, so the custom colour blend goes.
    func updateSpace(_ id: UUID, name: String, theme: SpaceTheme, profileID: UUID, clearsColor: Bool = false) throws {
        guard let space = space(id), profile(profileID) != nil else { throw WorkspaceError.notFound }
        let trimmed = try validatedName(name, taken: spaces.filter { $0 !== space }.map(\.name))
        space.name = trimmed
        space.theme = theme
        if clearsColor { space.color = nil }
        if space.profileID != profileID {
            space.profileID = profileID
            for item in items.values where item.spaceID == id {
                rebind(item, to: profileID)
                save([item])
            }
        }
        store?.saveSpace(space.record)
        notify()
    }

    /// The colour picker's result: a preset theme (`color` nil) or a custom colour blend.
    func updateSpaceColor(_ id: UUID, theme: SpaceTheme, color: SpaceColor?) {
        guard let space = space(id) else { return }
        guard space.theme != theme || space.color != color?.normalized else { return }
        space.theme = theme
        space.color = color?.normalized
        store?.saveSpace(space.record)
        notify()
    }

    func deleteSpace(_ id: UUID) throws {
        guard let space = space(id) else { throw WorkspaceError.notFound }
        guard spaces.count > 1 else { throw WorkspaceError.lastSpace }
        for item in items.values where item.spaceID == id {
            item.tab?.close()
            items[item.id] = nil
            forgetContent(item.id)  // (M7) the store cascades; memory must too
            if item.kind == .easel { easelImages?.removeEasel(profileID: item.profileID, easelID: item.id) }  // (M15b)
        }
        spaces.removeAll { $0 === space }
        store?.deleteSpace(id)
        airTraffic.spaceWasDeleted(id)
        forgetImportOrigins(of: [id])
        contentBlocking.spaceWasDeleted(id)
        if lastSpaceID == id, let first = spaces.first { setLastSpace(first.id) }
        notify()
    }

    // MARK: Profiles

    var persistentProfiles: [Profile] { profiles.filter { !$0.isIncognito } }

    // MARK: Hidden profiles (M18 Phase 0)

    /// Profiles people never see: the Agent profile (docs/features/m18-agents-groundwork.md). A hidden profile is a
    /// normal profile with its own `WKWebsiteDataStore(forIdentifier:)`, Spaces and items; it is only left out of
    /// what people pick from: the profile switcher, the Profiles manager, the Space editor's profile chips, the
    /// sidebar's Space dots, Space swipes and slides, "Switch to Space" / move-to-Space lists, Little Arc's Space menu
    /// and Shortcuts' Space entities (`visibleProfiles` / `visibleSpaces`). Empty = today's behaviour exactly.
    private(set) var hiddenProfileIDs: Set<UUID> = []
    /// The Agent profile (meta `agent_profile_id`), created by Agents/Sessions when agents are first switched on.
    private(set) var agentProfileID: UUID?

    /// `persistentProfiles` without the hidden ones.
    var visibleProfiles: [Profile] {
        hiddenProfileIDs.isEmpty ? persistentProfiles : persistentProfiles.filter { !hiddenProfileIDs.contains($0.id) }
    }

    /// `spaces` without those of hidden profiles.
    var visibleSpaces: [Space] {
        hiddenProfileIDs.isEmpty ? spaces : spaces.filter { !hiddenProfileIDs.contains($0.profileID) }
    }

    func isProfileHidden(_ id: UUID) -> Bool { hiddenProfileIDs.contains(id) }

    /// Marks `id` (an existing persistent profile) as the Agent profile, hidden from people, and stores it in meta;
    /// nil un-marks it (the profile becomes visible again unless it is deleted). Not in incognito.
    func setAgentProfile(_ id: UUID?) {
        guard !isIncognito else { return }
        if let id { guard let profile = profile(id), !profile.isIncognito else { return } }
        guard id != agentProfileID else { return }
        if let old = agentProfileID { hiddenProfileIDs.remove(old) }
        agentProfileID = id
        if let id { hiddenProfileIDs.insert(id) }
        store?.setAgentProfileID(id)
        notify()
    }

    @discardableResult
    func createProfile(name: String) throws -> Profile {
        let trimmed = try validatedName(name, taken: profiles.map(\.name) + Self.reservedProfileNames)
        let record = ProfileRecord(id: UUID(), name: trimmed, dataStoreID: UUID(),
                                   sortOrder: (profiles.map(\.sortOrder).max() ?? -1) + 1, createdAt: Date())
        let profile = Profile(record: record, isIncognito: isIncognito)
        profiles.append(profile)
        store?.saveProfile(record)
        notify()
        return profile
    }

    /// (Separate profiles) A new profile with its own first Space (named after it, the paper theme), so choosing it
    /// has somewhere to go. Nothing is shared with the other profiles: its own data store, history, passwords,
    /// addresses, Easels, Notes, archive and extensions.
    @discardableResult
    func createProfileWithSpace(name: String) throws -> (profile: Profile, space: Space) {
        let profile = try createProfile(name: name)
        do {
            let space = try createSpace(name: uniqueSpaceName(profile.name), theme: .paper, profileID: profile.id)
            return (profile, space)
        } catch {
            try? deleteProfile(profile.id)
            throw error
        }
    }

    func renameProfile(_ id: UUID, to name: String) throws {
        guard let profile = profile(id) else { throw WorkspaceError.notFound }
        // (Decisions 2026-12-13) A profile that already has a reserved name (made before "Private" was reserved) keeps it.
        let current = Self.cleanedName(profile.name)
        let reserved = Self.reservedProfileNames.filter { $0.caseInsensitiveCompare(current) != .orderedSame }
        let trimmed = try validatedName(name, taken: profiles.filter { $0 !== profile }.map(\.name) + reserved)
        profile.name = trimmed
        store?.saveProfile(profile.record)
        notify()
    }

    /// Deletes a profile with its Spaces, tabs, favorites, history and archive. Every web view using its data
    /// store is released first; then the data store is removed from disk.
    func deleteProfile(_ id: UUID, completion: (@MainActor (Error?) -> Void)? = nil) throws {
        guard let profile = profile(id) else { throw WorkspaceError.notFound }
        guard persistentProfiles.count > 1 else { throw WorkspaceError.lastProfile }
        // (M18) People always keep one profile they can see; the hidden Agent profile never inherits their Spaces.
        if !hiddenProfileIDs.contains(id), visibleProfiles.count < 2 { throw WorkspaceError.lastProfile }
        if id == agentProfileID { setAgentProfile(nil) }

        let doomedSpaces = spaces.filter { $0.profileID == id }
        if doomedSpaces.count == spaces.count,
           let heir = profiles.first(where: { $0 !== profile && !hiddenProfileIDs.contains($0.id) }) {
            let home = Space(record: SpaceRecord(id: UUID(), name: Self.uniqueName("Home", taken: []),
                                                 profileID: heir.id, theme: SpaceTheme.paper.rawValue, sortOrder: 0,
                                                 selectedItemID: nil, createdAt: Date()))
            spaces.append(home)
            store?.saveSpace(home.record)
        }
        for item in items.values where item.profileID == id {
            item.tab?.close()
            item.tab = nil
            items[item.id] = nil
            forgetContent(item.id)  // (M7, M14) the easels and notes tables follow their profile by cascade
        }
        // (M7) Tabs of this profile without a sidebar item — a Peek, a Little Arc — ask their host to close them
        // (the card / panel goes away), so no web view keeps the data store alive.
        for tab in (engine as? WebKitTabEngine)?.openTabs ?? [] where tab.profile.id == id {
            tab.host?.tabDidRequestClose(tab)
            tab.close()
        }
        spaces.removeAll { $0.profileID == id }
        for space in doomedSpaces { airTraffic.spaceWasDeleted(space.id) }
        forgetImportOrigins(of: doomedSpaces.map(\.id))
        boosts.profileWasDeleted(id)
        extensions.profileWasDeleted(id)
        passwords?.profileWasDeleted(id)
        addresses?.profileWasDeleted(id)
        PrivacyHousekeeping.profileRemoved(id)  // (2026-12-10) its per-site privacy answers and http fallbacks
        easelImages?.removeProfile(id)  // (M15b) its Easels' clip pictures
        captures?.removeProfile(id)  // (M14 Capture) its captured pictures
        if !isIncognito { WebAppCenter.shared.profileWasDeleted(id) }  // (Apps 2026-12-10) its web apps' icons and launchers
        if !isIncognito { ReadingList.profileWasDeleted(id) }  // (#1402) its Reading List saved copies, even when unused this launch
        if !isIncognito { AereArtifacts.profileWasDeleted(id) }  // (Agent experience PR C) its artifacts, files included
        if !isIncognito { ChatMemory.profileWasDeleted(id) }  // what its chats outside projects remember
        if !isIncognito { ChatCopies.profileWasDeleted(id) }  // what was said in them
        engine.downloads.profileWasDeleted(id)  // (Separate profiles) its entries leave the Downloads list
        // (M12e) Its site settings (notification permissions included) go from memory as the store cascades them,
        // and its delivered notifications are removed from Notification Center.
        siteSettings = siteSettings.filter { $0.key.profileID != id }
        notifications?.profileWasDeleted(id)
        profiles.removeAll { $0 === profile }
        store?.deleteProfile(id)
        TabTitleCenter.center(for: self).profileWasDeleted(id)  // the names people gave its tabs
        GitHubTokens.store.setToken(nil, for: id)  // (2026-12-10) a GitHub Live Folder token never outlives its profile
        if !isIncognito { AgentProfileHooks.profileWasDeleted?(id) }  // (M18) its agent credentials (Agents/Settings)
        if let last = lastSpaceID, space(last) == nil, let first = spaces.first { setLastSpace(first.id) }
        // Windows move off the deleted Spaces and drop the closed web views before the data store goes.
        notify()

        let tabProfile = profile.tabProfile
        engine.removeWebsiteData(for: tabProfile) { [weak self] error in
            if let error {
                Self.log.error("removing data store failed: \(String(describing: error), privacy: .public)")
            }
            if let dataStoreID = tabProfile.dataStoreID { self?.removedDataStores.append((dataStoreID, error)) }
            completion?(error)
        }
    }

    // MARK: Naming

    /// (Separate profiles QA, #655) Longest Profile / Space name; a longer one overflowed the pill, the switcher and
    /// the Space dots.
    nonisolated static let maxNameLength = 60

    /// (#655) A name as typed, without control characters and invisible direction marks (a right-to-left override in a
    /// profile name could reorder the text around it in the pill and the switcher), trimmed. The joiner that holds an
    /// emoji sequence together stays.
    nonisolated static func cleanedName(_ name: String) -> String { SharedSpaceText.cleaned(name) }

    /// Names a profile can't take: what private windows are called (now and before the 2026-12-13 rename).
    static let reservedProfileNames = ["Private", "Incognito"]

    private func validatedName(_ name: String, taken: [String]) throws -> String {
        let trimmed = Self.cleanedName(name)
        guard !trimmed.isEmpty else { throw WorkspaceError.emptyName }
        guard trimmed.count <= Self.maxNameLength else { throw WorkspaceError.nameTooLong }
        guard !taken.contains(where: { $0.caseInsensitiveCompare(trimmed) == .orderedSame }) else {
            throw WorkspaceError.duplicateName(trimmed)
        }
        return trimmed
    }

    /// `base`, else `base 2`, `base 3`… — the first not in `taken` (compared ignoring case). (#802) One pass over
    /// `taken` that reads the numbers used (it used to lower-case every name and then probe 2, 3, 4… one string at a
    /// time, so the Nth "Easel" cost O(N) string builds).
    static func uniqueName(_ base: String, taken: Set<String>) -> String {
        let baseLowered = base.lowercased()
        let prefix = baseLowered + " "
        var baseTaken = false
        var used = Set<Int>()
        for name in taken {
            let lowered = name.lowercased()
            if lowered == baseLowered {
                baseTaken = true
            } else if lowered.hasPrefix(prefix) {
                let rest = lowered.dropFirst(prefix.count)
                if let number = Int(rest), String(number) == rest { used.insert(number) }
            }
        }
        if !baseTaken { return base }
        var number = 2
        while used.contains(number) { number += 1 }
        return "\(base) \(number)"
    }

    func uniqueSpaceName(_ base: String = "Space") -> String {
        // (#655) A suggested name (a profile's, an imported Space's) is cleaned and cut so " 2" still fits the cap.
        var cleaned = String(Self.cleanedName(base).prefix(Self.maxNameLength - 4))
        if cleaned.isEmpty { cleaned = "Space" }
        return Self.uniqueName(cleaned, taken: Set(spaces.map(\.name)))
    }

    // MARK: History and browsing data (M12a)

    /// How far back "Clear Browsing Data" goes.
    typealias ClearRange = BrowsingDataRange

    /// The profile's history for the History card, newest first (incognito keeps none).
    func historyEntries(profileID: UUID, text: String = "", limit: Int = 200) async -> [HistoryHit] {
        guard !isIncognito, let store else { return [] }
        return await store.historyEntries(profileID: profileID, text: text, limit: limit)
    }

    @discardableResult
    func deleteHistory(profileID: UUID, urls: [URL]) async -> Int {
        guard !isIncognito, let store else { return 0 }
        forgetTakenPages(of: profileID) { urls.contains($0.hit.url) }
        defer { RecentPagesMenu.shared.historyChanged(profileID: profileID, in: self) }
        return await store.deleteHistory(profileID: profileID, urls: urls)
    }

    /// Deletes pages, with an Undo (`putBack`) for as long as the answer is kept.
    func takeHistory(profileID: UUID, _ pages: AereStore.HistoryPages) -> TakenPages {
        let store = isIncognito ? nil : store
        let taken = TakenPages(profileID: profileID) { [weak self] in
            defer { self.map { RecentPagesMenu.shared.historyChanged(profileID: profileID, in: $0) } }
            return await store?.takeHistory(profileID: profileID, pages) ?? []
        }
        takenPages.add(taken)
        return taken
    }

    /// Undo, of what wasn't cleared since. False: nothing is left, or the profile went.
    func putBack(_ taken: TakenPages) async -> Bool {
        await taken.arrive()
        // (From here in one go: what is cleared next finds them in the database.)
        let pages = taken.giveBack()
        guard !pages.isEmpty, profile(taken.profileID) != nil else { return false }
        store?.restoreHistory(profileID: taken.profileID, pages)
        RecentPagesMenu.shared.historyChanged(profileID: taken.profileID, in: self)
        return true
    }

    /// Clearing beats Undo. Called before the store clears: an Undo pressed while it does finds nothing either.
    private func forgetTakenPages(of profileID: UUID, where isCleared: @escaping (AereStore.TakenHistory) -> Bool) {
        for taken in takenPages.allObjects where taken.profileID == profileID {
            taken.clear { isCleared($0) ? nil : $0 }
        }
    }

    @discardableResult
    func deleteHistory(profileID: UUID, host: String) async -> Int {
        SleepPictures.shared.dropAll()
        guard !isIncognito, let store else { return 0 }
        forgetTakenPages(of: profileID) { AereStore.host(of: $0.hit.url, isWithin: host) }
        defer { RecentPagesMenu.shared.historyChanged(profileID: profileID, in: self) }
        return await store.deleteHistory(profileID: profileID, host: host)
    }

    @discardableResult
    func deleteHistory(profileID: UUID, since: Date?) async -> Int {
        guard !isIncognito, let store else { return 0 }
        forgetTakenPages(of: profileID) { page in since.map { page.hit.lastVisitAt >= $0 } ?? true }
        defer { RecentPagesMenu.shared.historyChanged(profileID: profileID, in: self) }
        return await store.deleteHistory(profileID: profileID, since: since)
    }

    /// Whose visits go when the person clears history or forgets a site here: this profile's, and those agents made in the hidden
    /// Agent profile, which has no History card of its own.
    private func profilesToClearHistory(with profileID: UUID) -> [UUID] {
        [profileID] + [agentProfileID].compactMap { $0 }.filter { $0 != profileID }
    }

    /// "Clear Browsing Data": history from the store, cookies and site data and/or cached files from the
    /// profile's WKWebsiteDataStore, all changed at or after `since` (nil: everything). No-op in incognito,
    /// whose data store goes away with its window anyway.
    func clearBrowsingData(profileID: UUID, since: Date?, history: Bool, siteData: Bool, cache: Bool) async {
        guard !isIncognito, let profile = profile(profileID) else { return }
        SleepPictures.shared.dropAll()
        if history || siteData { AereAppController.shared.launchOptions.protectedStorage?.forgetSetAside() }
        let historyIDs = history ? profilesToClearHistory(with: profileID) : []
        if history {
            // (Owner 2026-12-16) ⇧⌘T forgets the pages closed in that time, and so does an Undo still on screen.
            for id in historyIDs {
                cleared.note(.history(since: since), profileID: id)
                for tabs in windowTabs.allObjects { tabs.clearClosedPages(of: id, since: since) }
            }
            await BackupCenter.shared.clearHistory(.since(since), of: historyIDs) {
                for id in historyIDs {
                    await deleteHistory(profileID: id, since: since)
                    OpenedNameAddresses.clear(profileID: id, since: since)  // (Decisions 2026-12-13)
                }
            }
            for id in historyIDs { engine.downloads.forgetFinished(profileID: id, since: since) }
        }
        // (M12e) Notification permissions are site data: they go with cookies (answers given in the range).
        if siteData {
            clearNotificationDecisions(profileID: profileID, since: since)
            cleared.note(.notifications(since: since), profileID: profileID)
        }
        if siteData || cache {
            await engine.clearWebsiteData(for: profile.tabProfile, siteData: siteData, cache: cache, since: since)
        }
        // (2026-12-10 privacy) Site data or the whole history cleared: the session's http fallbacks are forgotten and
        // the stored answers re-read.
        if siteData, !history { PrivacyHousekeeping.browsingDataCleared(profileID: profileID, since: since) }
        for id in historyIDs {
            if since == nil || (siteData && id == profileID) {
                PrivacyHousekeeping.browsingDataCleared(profileID: id, since: since)
            } else {
                // (Polish 2026-12-13) History for a range: the Privacy Report (a record of the sites visited) loses the
                // same days.
                PrivacyReportRecorder.shared.clear(profileID: id, since: since)
            }
        }
    }

    /// "Forget This Site": the site's history (its host and subdomains) and every website data record of the
    /// site in the profile. `host` is the page's host; the site is its registrable domain.
    func forgetSite(host: String, profileID: UUID) async {
        guard !isIncognito, let profile = profile(profileID) else { return }
        let site = Self.site(ofHost: host)
        guard !site.isEmpty else { return }
        AereAppController.shared.launchOptions.protectedStorage?.forgetSetAside()
        let historyIDs = profilesToClearHistory(with: profileID)
        for id in historyIDs { cleared.note(.site(site), profileID: id) }
        await BackupCenter.shared.clearHistory(.site(site), of: historyIDs) {
            for id in historyIDs {
                await deleteHistory(profileID: id, host: site)
                OpenedNameAddresses.forgetSite(site, profileID: id)
            }
        }
        for id in historyIDs {
            engine.downloads.forgetFinished(profileID: id) { item in
                item.sourceURL.map { AereStore.host(of: $0, isWithin: site) } ?? false
            }
        }
        // (Managing things) Every answer for it: permissions, zoom, ad blocking off, auto-play, dark look, the developer bar, …
        // `PrivacyHousekeeping` only re-reads the store, so the rows are cleared here first.
        let answers = WebsiteAnswers(workspace: self, profile: profile.tabProfile)
        await PrivacySiteSettings.current?.whenLoaded()
        await PopupSiteSettings.current.whenLoaded()
        answers.forget(site: site)
        await engine.forgetWebsiteData(for: profile.tabProfile, site: site)
        // (A page still open may have asked again meanwhile.)
        answers.forget(site: site)
        passwords?.forgetExceptions(of: site, profileID: profileID)
        CertificateExceptions.forget(site: site, profileID: profileID)
        await forgetAgentGrants(of: site, profileID: profileID)
        for id in historyIDs {
            PrivacyHousekeeping.siteForgotten(host: site, profileID: id)
            cleared.note(.site(site), profileID: id)
        }
    }

    /// What agents may do on the site, or read of the person's own page there, in this profile or in the Agent profile, where
    /// they work when they don't use signed-in sessions. Grants of the person's other profiles stay.
    private func forgetAgentGrants(of site: String, profileID: UUID) async {
        guard let store else { return }
        for grant in await store.agentGrants()
        where AgentOrigin.isForgotten(key: grant.origin, heldIn: grant.profileID, site: site, profileID: profileID,
                                         agentProfileID: agentProfileID) {
            store.deleteAgentGrant(origin: grant.origin, profileID: grant.profileID)
        }
        // The agents' own copies in memory, and what was allowed for a running session or task.
        await AgentSafety.shared?.forgetSite(site, profileID: profileID, agentProfileID: agentProfileID)
    }

    /// The site a host belongs to, as WebKit names its data records: the registrable domain of the Public Suffix List
    /// ("news.bbc.co.uk" → "bbc.co.uk", "alice.github.io" → itself), or the host itself for IP addresses and single-label
    /// hosts ("127.0.0.1", "localhost").
    nonisolated static func site(ofHost host: String) -> String { SiteIdentity.site(ofHost: host) }

    // MARK: Archive

    func archivedTabs(for profileID: UUID, limit: Int = 200) async -> [ArchivedTabRecord] {
        // What was deleted a moment ago is only still there for its Undo.
        (await store?.archivedTabs(profileID: profileID, limit: limit) ?? []).filter { !deletions.isPending($0.id) }
    }

    /// Moves a Today tab or Easel into the archive (a tab's interaction state included, so a restore keeps its history;
    /// an Easel's document stays in the `easels` table, only its sidebar row is archived).
    func archive(_ id: UUID) {
        guard let item = items[id], item.section == .today, item.kind == .tab || item.kind == .easel || item.kind == .note,
              let store else { return }
        // (2026-12-12) An agent's tab using another profile's data is never written (`dataProfileID`): archived, its page
        // and back/forward list would be kept on disk under this profile and Restore would load them with the person's
        // cookies. It closes instead (the archive sweep and the row's Archive both come here).
        if item.kind == .tab, item.dataProfileID != nil {
            closeItem(id)
            return
        }
        let record: ArchivedTabRecord
        if item.kind != .tab {
            // An Easel's document stays in `easels`, (M14) a note's text in `notes`, while archived: memory lets go of
            // it (`restoreArchived` reads it back from the store).
            record = ArchivedTabRecord(id: item.id, profileID: item.profileID, spaceID: item.spaceID, url: nil,
                                       title: item.title, interactionState: nil, archivedAt: Date(),
                                       lastActiveAt: item.lastActiveAt, kind: item.kind.rawValue)
            forgetContent(id)
            easelDamage[id] = nil
        } else {
            record = ArchivedTabRecord(id: item.id, profileID: item.profileID, spaceID: item.spaceID,
                                       url: (item.tab?.state.url ?? item.url)?.absoluteString,
                                       title: item.tab.map { $0.state.title.isEmpty ? item.title : $0.state.title } ?? item.title,
                                       interactionState: item.tab?.captureInteractionState() ?? item.interactionState,
                                       archivedAt: Date(), lastActiveAt: item.lastActiveAt)
        }
        item.tab?.close()
        item.tab = nil
        items[id] = nil
        store.archive(record)
        // (Tidy Tabs) A folder left empty goes. (#803) The gap it leaves in its container stays.
        pruneEmptyTodayFolders(spaceID: item.spaceID)
        notify()
    }

    /// Brings an archived tab or Easel back to the top of `space`'s Today list (a tab is unloaded until selected; an
    /// Easel comes back with its saved document). `spot`: the folder a tab sat in, when it goes back there (⇧⌘T).
    func restoreArchived(_ id: UUID, into space: Space, at spot: ClosedTabSpot? = nil,
                         unlessCleared isCleared: () -> Bool = { false }) async -> SidebarItem? {
        deletions.cancel(id)
        guard let store, let record = await takeFromArchive(id, store) else { return nil }
        guard self.space(space.id) != nil, !isCleared() else {
            store.archive(record)
            return nil
        }
        if record.kind == "note" { return await restoreNote(record, into: space, store: store) }
        if record.kind == "easel" {
            // An Easel's pictures are filed per profile: it only comes back under the profile it was archived in.
            guard record.profileID == space.profileID, var stored = await store.storedEasel(id) else {
                store.archive(record)
                return nil
            }
            let item = SidebarItem(id: record.id, profileID: space.profileID, spaceID: space.id, section: .today,
                                   kind: .easel, title: record.title)
            items[item.id] = item
            stored.spaceID = space.id
            easels[id] = stored
            if stored.damagedDocument != nil { easelDamage[id] = EaselDamage() }
            store.moveEasel(id, to: space.id)
            placeToday(item, after: nil, in: space)
            notify()
            return item
        }
        let item = SidebarItem(id: record.id, profileID: space.profileID, spaceID: space.id, section: .today, kind: .tab,
                               url: record.url.flatMap(URL.init(string:)), title: record.title)
        item.interactionState = record.profileID == space.profileID ? record.interactionState : nil
        items[item.id] = item
        if let spot, spot.spaceID == space.id, let folder = todayFolder(spot.folderID, in: space) {
            item.parentID = folder.id
            putBack(item, at: spot)
        } else {
            placeToday(item, after: nil, in: space)
        }
        store.saveInteractionState(item.interactionState, for: item.id)
        notify()
        return item
    }

    private func takeFromArchive(_ id: UUID, _ store: AereStore) async -> ArchivedTabRecord? {
        let record = await store.takeArchivedTab(id)
        await archivedTabWasTaken?()
        return record
    }

    /// Tests only: runs when a row has left the archive and whoever asked for it doesn't have it yet. Nil in the app.
    var archivedTabWasTaken: (() async -> Void)?

    /// Deletes archived tabs and Easels older than the retention (an Easel's document and picture folder go the same
    /// way "Clear" does). Runs on the store queue; the main actor only removes picture folders afterwards.
    func expireArchive(now: Date = Date()) {
        guard let store, !isIncognito, archiveRetention > 0 else { return }
        let cutoff = now.addingTimeInterval(-archiveRetention)
        Task { [weak self] in
            let expired = await store.expireArchive(before: cutoff)
            guard let self, !self.isShutDown else { return }
            for entry in expired { self.easelImages?.removeEasel(profileID: entry.profileID, easelID: entry.easelID) }
        }
    }

    /// "Clear put-away tabs", with Undo (`deletions.cancel` with the answer): every one the profile's archive holds now, whatever a
    /// Library had read. Notes and Sketchbooks put away stay, and so does the Undo of what was deleted just before. Nothing goes when
    /// the window that would show the Undo (`canShowUndo`) or the profile went while the archive was read.
    func clearTabsPutAway(for profileID: UUID, in window: NSWindow?, canShowUndo: () -> Bool) async -> [UUID] {
        let ids = (await store?.archivedIDs(profileID: profileID, kind: "tab") ?? []).filter { !deletions.isPending($0) }
        guard canShowUndo(), profile(profileID) != nil else { return [] }
        deletions.beginTabsPutAway(ids, in: window)
        return ids
    }

    // MARK: Sweeps

    private func startSweeps() {
        if store != nil, !isIncognito, archiveRetention > 0 {
            // At launch, then every few hours (a slow timer: nothing to wake for).
            expireArchive()
            schedule(every: min(ArchivePolicy.sweepInterval, max(0.25, archiveRetention / 4))) { $0.expireArchive() }
        }
        if store != nil, !isIncognito {
            // (M14) The one timer Live Folders use (nothing happens on a tick without a live folder).
            schedule(every: liveFolders.refreshInterval) { $0.liveFolders.refreshAll() }
        }
        scheduleHibernationSweep()
        // (2026-12-13) Always for a saved, non-private workspace: the setting may turn archiving on later (Never → a
        // time). A sweep with archiving off does nothing. The pace is set here from the launch value (every 5 min for
        // 12 h); every choice is 12 h or longer, so a later choice never needs a faster sweep.
        if store != nil, !isIncognito {
            let interval = min(300, max(0.25, (archiveThreshold > 0 ? archiveThreshold : ArchivePolicy.defaultThreshold) / 4))
            schedule(every: interval) { $0.archiveSweep() }
        }
    }

    /// The idle sweep, every quarter of the threshold (at most every minute); none while the threshold is 0 (Never).
    private func scheduleHibernationSweep() {
        if let hibernationTimer {
            hibernationTimer.invalidate()
            timers.removeAll { $0 === hibernationTimer }
            self.hibernationTimer = nil
        }
        guard hibernationThreshold > 0, !isShutDown else { return }
        let interval = min(60, max(0.25, hibernationThreshold / 4))
        hibernationTimer = schedule(every: interval) { $0.hibernationSweep() }
    }

    /// (Dog-ear) Settings ▸ Tabs & Spaces ▸ "Put unused tabs to sleep" changed the idle time (0 = never). Applies from the
    /// next sweep; a tab's idle clock is its last use, so a shorter time can put several old tabs to sleep at once
    /// (each still asked whether it is busy).
    func setHibernationThreshold(_ threshold: TimeInterval) {
        guard threshold.isFinite, threshold >= 0, threshold != hibernationThreshold else { return }
        hibernationThreshold = threshold
        scheduleHibernationSweep()
    }

    @discardableResult
    private func schedule(every interval: TimeInterval, _ body: @escaping @MainActor (Workspace) -> Void) -> Timer {
        let timer = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, !self.isShutDown else { return }
                body(self)
            }
        }
        timer.tolerance = interval * 0.2
        RunLoop.main.add(timer, forMode: .common)
        timers.append(timer)
        return timer
    }

    /// Frees the web view of every loaded tab that isn't selected anywhere and has been idle for the
    /// hibernation threshold — unless it is busy (`awakeReason`) or the page says so (`checkCanSleep`).
    func hibernationSweep(now: Date = Date()) {
        guard hibernationThreshold > 0 else { return }
        let selected = selectedItemIDs.union(warmItemIDs).union(previewedItemIDs)
        for item in items.values where item.kind == .tab {
            guard let tab = item.tab, tab.isLoaded, !selected.contains(item.id),
                  now.timeIntervalSince(item.lastActiveAt) >= hibernationThreshold else { continue }
            if let reason = awakeReason(item, tab, loadingGrace: hibernationThreshold, now: now) {
                TabSleepLog.kept(item.id, reason, rule: "idle")
                continue
            }
            // (Many-tab idle) The stricter check too: a download the page started or text typed into a form keeps it.
            tab.checkCanSleep { [weak self, weak item] allowed in
                guard let self, let item, let tab = item.tab, tab.isLoaded,
                      !self.selectedItemIDs.contains(item.id), !self.previewedItemIDs.contains(item.id) else { return }
                guard allowed else { return TabSleepLog.kept(item.id, .pageBusy, rule: "idle") }
                // (The page took a moment to answer: sound, a prompt or an agent may have come since.)
                if let reason = self.awakeReason(item, tab, loadingGrace: self.hibernationThreshold, now: now) {
                    SleepPictures.shared.drop(item.id)
                    return TabSleepLog.kept(item.id, reason, rule: "idle")
                }
                self.hibernate(item, tab)
                TabSleepLog.slept(item.id, rule: "idle")
            }
        }
    }

    /// (Dog-ear) Why a loaded background tab must stay awake for the idle rules (the idle sweep, the budget, the glance
    /// rule), or nil when it may be asked to sleep. Stricter than memory pressure in one way (a site allowed to send
    /// notifications stays awake, so its messages keep coming) and looser in two: a page playing video WITHOUT sound
    /// that nobody can see or hear (a muted autoplay preview) may sleep, and a page still "loading" `loadingGrace`
    /// seconds after it was last used (ads and trackers that never finish) counts as loaded.
    func awakeReason(_ item: SidebarItem, _ tab: BrowserTabHandle, loadingGrace: TimeInterval = 60,
                     now: Date = Date()) -> TabSleepLog.Reason? {
        let state = tab.state
        if state.pendingPrompt != nil || state.httpAuthPrompt != nil { return .prompt }
        if state.passwordOffer != nil || state.addressOffer != nil { return .saveBanner }
        if !state.agentAllowsSleep() { return .agent }
        if state.media?.isInPictureInPicture == true || (tab as? WebKitTab)?.isHostedInMiniplayer == true { return .pictureInPicture }
        if Self.playsSound(state) { return .playback }
        if state.isLoading, now.timeIntervalSince(item.lastActiveAt) < loadingGrace { return .loading }
        if allowsNotifications(tab) { return .notifications }
        return nil
    }

    /// (Dog-ear) The tab's site may send notifications (not in a private profile), so it stays awake for good and the
    /// background-tab budget doesn't count it, whatever other reason `awakeReason` gives first (a load, sound…).
    func allowsNotifications(_ tab: BrowserTabHandle) -> Bool {
        // (Perf, n8) Most people allow no site to notify: skip the origin parse then.
        guard !tab.profile.isIncognito, hasNotificationsAllowedSite(profileID: tab.profile.id),
              let origin = PasswordPolicy.origin(of: tab.state.url) else { return false }
        return permissionDecision(.notifications, origin: origin, profileID: tab.profile.id) == true
    }

    /// (Dog-ear) Playback that keeps a hidden tab awake: anything WebKit hears (`_isPlayingAudio`, every frame), and any
    /// playing media unless it is silent for sure (`isSilentForSure`). A muted autoplay preview is silent; a video the
    /// page plays unmuted (the media controls follow it) and a tab the person muted are not.
    static func playsSound(_ state: TabWebState) -> Bool {
        if state.isPlayingAudio { return true }
        guard state.media?.isPlaying == true else { return false }
        return !isSilentForSure(state)
    }

    /// (Dog-ear) Nothing can be heard and nobody asked for it, with positive evidence: the page's own player plays muted
    /// by the page (not by the person: any mute of Aere's is the tab's own, `isAudioMuted`), and WebKit, which
    /// hears every frame, reports no sound. Playback only in a frame (no main-frame player playing), or without WebKit's
    /// report (an older WebKit), never counts as silent.
    static func isSilentForSure(_ state: TabWebState) -> Bool {
        state.media?.isPlaying == true && isMutedByThePageAndUnheard(state)
    }

    /// (Dog-ear) `isSilentForSure` without asking whether Aere's own player tracking still sees it playing: WebKit keeps
    /// answering `.playing` for a muted autoplay video it paused itself once the tab was hidden (the page's tracker then
    /// reports it paused). Used for WebKit's playback answer in `WebKitTab.checkCanHibernate` (the idle rules only),
    /// which then also asks the page that every player is muted and that no frame could hold one.
    static func isMutedByThePageAndUnheard(_ state: TabWebState) -> Bool {
        guard state.reportsPlayingAudio, !state.isPlayingAudio, !state.isAudioMuted,
              let media = state.media, media.isMuted, !media.isInPictureInPicture else { return false }
        return true
    }

    /// (Many-tab idle) Puts a background tab to sleep for the budget or the glance rule (`BackgroundTabBudget`):
    /// refused (`completion(false)`) while a window shows it or a Space slide previews it, while it is a neighbour-warm
    /// tab (also when it became one while the answer was pending), while `awakeReason` names a reason (prompts, save
    /// banners, sound, PiP, agents, a load that is still young, notifications) and when the tab itself says so
    /// (`checkCanSleep`: camera, microphone, audible playback, a running page download, typed form text). Goes through
    /// the same `hibernate` as the idle sweep.
    func sleepBackgroundTab(_ item: SidebarItem, rule: String = "budget", isWanted: @escaping @MainActor () -> Bool = { true },
                            completion: @escaping @MainActor (Bool) -> Void) {
        func mayStillSleep(_ item: SidebarItem) -> BrowserTabHandle? {
            guard !isShutDown, item.kind == .tab, let tab = item.tab, tab.isLoaded,
                  !selectedItemIDs.contains(item.id), !previewedItemIDs.contains(item.id),
                  !warmItemIDs.contains(item.id) else { return nil }
            if let reason = awakeReason(item, tab) {
                TabSleepLog.kept(item.id, reason, rule: rule)
                return nil
            }
            return tab
        }
        guard let tab = mayStillSleep(item) else { return completion(false) }
        tab.checkCanSleep { [weak self, weak item] allowed in
            guard let self, let item else { return completion(false) }
            guard allowed else {
                TabSleepLog.kept(item.id, .pageBusy, rule: rule)
                return completion(false)
            }
            guard isWanted(), let tab = mayStillSleep(item) else {
                // Taken for this sleep, and old by the next. (Asleep already, by another rule: it is that sleep's.)
                if item.tab?.isLoaded == true { SleepPictures.shared.drop(item.id) }
                return completion(false)
            }
            self.hibernate(item, tab)
            if !self.isIncognito { AereMoveLog.note(.sleep) }
            TabSleepLog.slept(item.id, rule: rule)
            completion(true)
        }
    }

    /// Frees the tab's web view and saves its back/forward list (hibernation and memory pressure).
    private func hibernate(_ item: SidebarItem, _ tab: BrowserTabHandle) {
        tab.hibernate()
        BackgroundTabBudget.shared.tabSlept(item.id)
        if !isIncognito { store?.saveInteractionState(tab.captureInteractionState(), for: item.id) }
        if item.placeSave.pendingFor != nil {
            item.placeSave.pendingFor = nil
            if item.section == .today { keepShownPage(item); save([item]) }
        }
    }

    // MARK: Memory pressure (M17 pass 2)

    /// Loaded background tabs that may be unloaded while macOS reports memory pressure (`MemoryPressureUnloader`
    /// picks the least recently used). Never a tab shown in a window (selected, or any pane of a shown Split View;
    /// Peek and Little Arc tabs have no sidebar item, so they are never here), nor one whose state says it is busy
    /// (`mayUnloadUnderPressure`). `unloadForMemoryPressure` then asks the tab itself (camera, microphone, media
    /// playback), as hibernation does.
    func memoryPressureCandidates() -> [SidebarItem] {
        guard !isShutDown else { return [] }
        let shown = selectedItemIDs.union(previewedItemIDs)
        return items.values.filter { item in
            guard item.kind == .tab, let tab = item.tab, tab.isLoaded, !shown.contains(item.id) else { return false }
            return Self.mayUnloadUnderPressure(tab.state)
        }
    }

    /// A tab with an open JS dialog or permission prompt (notifications included), a password or address save
    /// banner waiting for an answer, playing audio, playing media or in picture in picture stays loaded.
    static func mayUnloadUnderPressure(_ state: TabWebState) -> Bool {
        state.pendingPrompt == nil && state.httpAuthPrompt == nil && state.passwordOffer == nil && state.addressOffer == nil && !state.isPlayingAudio
            && state.media?.isPlaying != true && state.media?.isInPictureInPicture != true
            && state.agentAllowsSleep()  // (M18, #1696) not while an agent session holds it (a call, its current tab)
    }

    /// Unloads `item`'s tab through the hibernation path if it may still go once the tab has answered
    /// `checkCanHibernate`; `completion(true)` when it did.
    func unloadForMemoryPressure(_ item: SidebarItem, completion: @escaping @MainActor (Bool) -> Void) {
        guard let tab = item.tab, tab.isLoaded else { return completion(false) }
        tab.checkCanHibernate { [weak self, weak item] allowed in
            guard let self, let item, allowed, !self.isShutDown, let tab = item.tab, tab.isLoaded,
                  !self.selectedItemIDs.contains(item.id), !self.previewedItemIDs.contains(item.id),
                  Self.mayUnloadUnderPressure(tab.state) else { return completion(false) }
            self.hibernate(item, tab)
            completion(true)
        }
    }

    /// Archives Today tabs and Easels nobody has looked at for the archive threshold (owner's decision,
    /// 2026-12-04: Easels age like tabs). Pinned items and favorites are never archived; neither is a selected
    /// item or a tab that is playing media / recording. An Easel is saved with every stroke, so archiving it loses
    /// nothing; Restore brings the drawing back, and it expires with the archive (`ArchivePolicy.retention`).
    func archiveSweep(now: Date = Date()) {
        guard !isIncognito, archiveThreshold > 0 else { return }
        let selected = selectedItemIDs
        let clockStart = archiveClockStart ?? .distantPast
        let stale = items.values.filter { item in
            item.section == .today && (item.kind == .tab || item.kind == .easel || item.kind == .note) && !selected.contains(item.id)
                && now.timeIntervalSince(max(item.lastActiveAt, clockStart)) >= archiveThreshold
        }
        if !stale.isEmpty { AereMoveLog.note(.archive) }
        for item in stale {
            if let tab = item.tab, tab.isLoaded {
                tab.checkCanHibernate { [weak self] allowed in
                    guard let self, allowed, !self.selectedItemIDs.contains(item.id) else { return }
                    self.archive(item.id)
                }
            } else {
                archive(item.id)
            }
        }
    }

    /// (2026-12-13) Settings ▸ Tabs & Spaces ▸ "Archive Today tabs after": the threshold (0 = never) and the moment it was
    /// last shortened. Applies from the next sweep. Never for a private workspace (it never archives).
    func setArchiveClock(threshold: TimeInterval, clockStart: Date?) {
        guard !isIncognito, threshold.isFinite, threshold >= 0 else { return }
        archiveThreshold = threshold
        archiveClockStart = clockStart
    }

    // MARK: Session

    /// Saves every live tab's URL, title and back/forward list (quit, last window closed, test relaunch).
    func saveSession() {
        guard let store, !isIncognito else { return }
        for item in items.values where item.kind == .tab {
            guard let tab = item.tab, tab.isLoaded else { continue }
            if item.section == .today {
                keepShownPage(item)
                save([item])
            }
            store.saveInteractionState(tab.captureInteractionState(), for: item.id)
        }
    }

    /// Hibernates every loaded tab (e.g. after the last window closed) so nothing keeps running unseen.
    /// `exceptAgents`: not a page an agent works on (`KeepWorking`).
    func hibernateAll(exceptAgents: Bool = false) {
        saveSession()
        for item in items.values {
            guard let tab = item.tab, tab.isLoaded, !exceptAgents || tab.state.agentAllowsSleep() else { continue }
            tab.hibernate()
        }
    }

    /// Saves the session, stops the sweeps and closes every tab.
    func shutdown() {
        guard !isShutDown else { return }
        deletions.finishAll()
        saveSession()
        isShutDown = true
        BackgroundTabBudget.shared.unregister(self)
        timers.forEach { $0.invalidate() }
        timers.removeAll()
        liveFolders.shutDown()
        for item in items.values {
            item.tab?.close()
            item.tab = nil
        }
        for profile in profiles { engine.releaseProfile(profile.id) }
        observers.removeAll()
    }

    /// Data-store ids of every persistent profile (test cleanup).
    var dataStoreIDs: [UUID] { profiles.compactMap(\.dataStoreID) }

    // MARK: Import (M8)

    /// (2026-12-13, owner's call K4) What one import added and what was already in Aere. Links only (folders and
    /// Spaces are counted separately by the caller).
    nonisolated struct ImportCounts: Equatable, Sendable {
        var added = 0
        var existing = 0

        static func + (lhs: ImportCounts, rhs: ImportCounts) -> ImportCounts {
            ImportCounts(added: lhs.added + rhs.added, existing: lhs.existing + rhs.existing)
        }
    }

    /// The Spaces an import made or reused, and its pinned tabs (`pinnedInNew`: those that went into new Spaces).
    struct SpaceImportResult {
        var made: [Space] = []
        var reused: [Space] = []
        var pinned = ImportCounts()
        var pinnedInNew = 0
    }

    /// Imported bookmarks in one pinned folder ("From Chrome") at the end of `space`'s pinned items. Links become
    /// unloaded pinned tabs (no web view until selected); sub-folders keep their structure and start collapsed. The
    /// top folder starts expanded when it is short.
    ///
    /// (K4) Importing the same `source` again (a browser profile, "chrome/Default", or a bookmarks file,
    /// "file/<path>") adds only what is missing: the folders that source made before are reused (found by their
    /// recorded origin, never by title) and a link whose address (`importKey`) was already in that folder before this
    /// import started is skipped. (Beta 26 review) A folder of the same name the person made, or another source made,
    /// is never merged into: the new top folder gets a unique name ("From Chrome 2"). Returns the folder and counts.
    @discardableResult
    func importBookmarks(_ bookmarks: [ImportedBookmark], folderName: String, source: String,
                         into space: Space) -> (folder: SidebarItem?, counts: ImportCounts) {
        guard !bookmarks.isEmpty else { return (nil, ImportCounts()) }
        var created: [SidebarItem] = []
        let folder: SidebarItem
        let origin = FolderOrigin(source: source, path: [])
        let topFolders = children(section: .pinned, parentID: nil, spaceID: space.id, profileID: space.profileID)
            .filter { $0.kind == .folder }
        if let existing = topFolders.first(where: { importedFolderOrigins[$0.id] == origin }) {
            folder = existing
        } else {
            let name = Self.uniqueName(folderName, taken: Set(topFolders.map(\.title)))
            folder = SidebarItem(profileID: space.profileID, spaceID: space.id, section: .pinned, kind: .folder,
                                 title: name)
            folder.isExpanded = bookmarks.count <= 12
            folder.sortOrder = nextPinnedOrder(in: space)
            items[folder.id] = folder
            created.append(folder)
            importedFolderOrigins[folder.id] = origin
        }
        var counts = ImportCounts()
        var createdIDs = Set(created.map(\.id))
        var names: [UUID: String] = [:]
        mergeImported(bookmarks, parentID: folder.id, in: space, origin: origin, created: &created,
                      createdIDs: &createdIDs, counts: &counts, names: &names)
        save(created)
        saveFolderOrigins()
        nameImported(names)
        if !created.isEmpty { notify() }
        return (folder, counts)
    }

    /// Imported links and folders straight into `space`'s pinned section (an Arc Space's pinned tabs). Everything
    /// is added (Space sharing and tests); imports use `mergeImported` instead.
    func importPinned(_ bookmarks: [ImportedBookmark], into space: Space) {
        guard !bookmarks.isEmpty else { return }
        var created: [SidebarItem] = []
        addImported(bookmarks, parentID: nil, in: space, created: &created, firstSortOrder: nextPinnedOrder(in: space))
        save(created)
        notify()
    }

    /// New Spaces for imported (Arc / Zen) Spaces, with their pinned tabs. Colours rotate through the Space themes.
    /// (Separate profiles) The Spaces are made in `profileID` (the import's target Space's profile), not in the
    /// first profile, so a Space and its history never end up in different profiles. Returns the new Spaces.
    @discardableResult
    func importSpaces(_ imported: [ImportedSpace], profileID: UUID? = nil, source: String? = nil) -> [Space] {
        mergeImportedSpaces(imported, profileID: profileID, source: source).made
    }

    /// (K4) `importSpaces` that remembers where each Space came from: with a `source` (the browser, e.g. "arc"), a
    /// Space made by an earlier import from that source with the same name, in the same profile, is reused (even
    /// if it was renamed since) and only its missing pinned tabs are added (`mergeImported`). Without a source every
    /// Space is new.
    func mergeImportedSpaces(_ imported: [ImportedSpace], profileID: UUID? = nil, source: String? = nil) -> SpaceImportResult {
        let themes: [SpaceTheme] = [.blue, .green, .red, .ink, .paper]
        let targetProfile = profileID.flatMap(profile(_:))?.id ?? profiles.first?.id
        var result = SpaceImportResult()
        var names: [UUID: String] = [:]
        var newIndex = 0
        for entry in imported {
            let space: Space
            // A Space made earlier in this same import is never reused: two same-named Spaces stay two.
            // (Beta 26 review) Nor is one this import already reused for an earlier entry: the second "Twin" goes back
            // into "Twin 2", not into the first.
            if let source, let found = spaces.first(where: { candidate in
                candidate.profileID == targetProfile && !result.made.contains { $0 === candidate }
                    && !result.reused.contains { $0 === candidate }
                    && importedSpaceOrigins[candidate.id] == ImportOrigin(source: source, name: entry.name)
            }) {
                space = found
                if !result.reused.contains(where: { $0 === found }) { result.reused.append(found) }
            } else {
                guard let made = try? createSpace(name: uniqueSpaceName(entry.name), theme: themes[newIndex % themes.count],
                                                  profileID: profileID) else {
                    continue
                }
                newIndex += 1
                space = made
                result.made.append(made)
                if let source { rememberImportOrigin(ImportOrigin(source: source, name: entry.name), for: made.id) }
            }
            guard !entry.pinned.isEmpty else { continue }
            var created: [SidebarItem] = []
            var createdIDs = Set<UUID>()
            let before = result.pinned.added
            mergeImported(entry.pinned, parentID: nil, in: space,
                          origin: source.map { FolderOrigin(source: $0, path: ["space:" + entry.name.lowercased()]) },
                          created: &created, createdIDs: &createdIDs, counts: &result.pinned, names: &names)
            if result.made.contains(where: { $0 === space }) { result.pinnedInNew += result.pinned.added - before }
            save(created)
        }
        saveFolderOrigins()
        nameImported(names)
        if !imported.isEmpty { notify() }
        return result
    }

    /// (Arc import 2026-12-24) Imported links as Favorites of `profileID`, unloaded, after the ones already there. A tile
    /// is one site, so an address (`importKey`) that is a Favorite already, or comes twice, is kept once.
    func importFavorites(_ links: [ImportedBookmark], profileID: UUID) -> ImportCounts {
        var counts = ImportCounts()
        guard !links.isEmpty, profile(profileID) != nil else { return counts }
        let existing = favorites(for: profileID)
        let before = Set(existing.compactMap { $0.url.map(Self.importKey) })
        var added = Set<String>()
        var order = (existing.map(\.sortOrder).max() ?? -1) + 1
        var created: [SidebarItem] = []
        var names: [UUID: String] = [:]
        for link in links {
            guard let url = link.url else { continue }
            let key = Self.importKey(url)
            guard !before.contains(key) else { counts.existing += 1; continue }
            guard added.insert(key).inserted else { continue }
            let item = SidebarItem(profileID: profileID, spaceID: nil, section: .favorite, kind: .tab, url: url,
                                   title: link.title.isEmpty ? (url.host() ?? "Untitled") : link.title)
            item.sortOrder = order
            order += 1
            items[item.id] = item
            created.append(item)
            if link.isNamed { names[item.id] = link.title }
            counts.added += 1
        }
        save(created)
        nameImported(names)
        if !created.isEmpty { notify() }
        return counts
    }

    /// (Arc import 2026-12-24) Tabs the person had named in the other browser get those names as Rename Tab… gives them, so
    /// the page's own title doesn't take over once it loads. Written at once: during the setup no window has loaded the
    /// names yet, and names still waiting would be lost if the person quits before one opens.
    private func nameImported(_ names: [UUID: String]) {
        guard !names.isEmpty else { return }
        let center = TabTitleCenter.center(for: self)
        for (id, title) in names {
            let name = TabTitleFile.tabName(title)
            if !name.isEmpty { center.setName(name, of: id) }
        }
        center.flush()
    }

    /// (K4) Where an imported Space came from: the browser and the Space's name there.
    nonisolated struct ImportOrigin: Codable, Equatable, Sendable {
        var source: String
        var name: String
    }

    /// (K4) The `meta` key holding `importedSpaceOrigins` as JSON (`{space id: {source, name}}`).
    nonisolated static let importedSpacesMetaKey = "imported_space_origins"

    nonisolated static func decodeImportOrigins(_ json: String?) -> [UUID: ImportOrigin] {
        guard let data = json?.data(using: .utf8),
              let raw = try? JSONDecoder().decode([String: ImportOrigin].self, from: data) else { return [:] }
        var origins: [UUID: ImportOrigin] = [:]
        for (key, origin) in raw { if let id = UUID(uuidString: key) { origins[id] = origin } }
        return origins
    }

    private func rememberImportOrigin(_ origin: ImportOrigin?, for spaceID: UUID) {
        importedSpaceOrigins[spaceID] = origin
        saveImportOrigins()
    }

    /// Deleted Spaces (or a deleted profile's) are forgotten, so nothing points at a Space that is gone.
    private func forgetImportOrigins(of spaceIDs: [UUID]) {
        let known = spaceIDs.filter { importedSpaceOrigins[$0] != nil }
        guard !known.isEmpty else { return }
        for id in known { importedSpaceOrigins[id] = nil }
        saveImportOrigins()
    }

    private func saveImportOrigins() {
        guard !isIncognito else { return }
        let raw = Dictionary(uniqueKeysWithValues: importedSpaceOrigins.map { ($0.key.uuidString, $0.value) })
        let json = raw.isEmpty ? nil : (try? JSONEncoder().encode(raw)).flatMap { String(data: $0, encoding: .utf8) }
        store?.setMeta(Self.importedSpacesMetaKey, json)
    }

    /// (Beta 26 review) Where an imported pinned folder came from: the import source and the folder's path in it.
    /// Each step is the folder's lower-cased name and which same-named sibling it is ("work#0", "work#1"), so two
    /// sibling folders both called "Work" stay two. The import's top folder has an empty path; an imported Space's
    /// pinned folders start with "space:<name>".
    nonisolated struct FolderOrigin: Codable, Equatable, Sendable {
        var source: String
        var path: [String]
    }

    /// The `meta` key holding `importedFolderOrigins` as JSON (`{folder id: {source, path}}`).
    nonisolated static let importedFoldersMetaKey = "imported_folder_origins"

    nonisolated static func decodeFolderOrigins(_ json: String?) -> [UUID: FolderOrigin] {
        guard let data = json?.data(using: .utf8),
              let raw = try? JSONDecoder().decode([String: FolderOrigin].self, from: data) else { return [:] }
        var origins: [UUID: FolderOrigin] = [:]
        for (key, origin) in raw { if let id = UUID(uuidString: key) { origins[id] = origin } }
        return origins
    }

    /// Saves `importedFolderOrigins`. Folders that are gone are forgotten at the next launch only (an undone delete
    /// brings a folder back with the same id, and with it its origin).
    private func saveFolderOrigins() {
        guard !isIncognito else { return }
        let raw = Dictionary(uniqueKeysWithValues: importedFolderOrigins.map { ($0.key.uuidString, $0.value) })
        let json = raw.isEmpty ? nil : (try? JSONEncoder().encode(raw)).flatMap { String(data: $0, encoding: .utf8) }
        store?.setMeta(Self.importedFoldersMetaKey, json)
    }

    /// The comparable form of an imported address: scheme and host lower-cased, default port and one trailing "/"
    /// dropped (the pinned-home form), else the address as written. (Beta 26 review) The fragment is kept:
    /// `mail/u/0/#inbox` and `#sent`, or an app's `#/a` and `#/b`, are different bookmarks.
    nonisolated static func importKey(_ url: URL) -> String { PinnedHome.key(url) }

    /// (K4) Adds `bookmarks` under `parentID` (nil = the top of the pinned section) skipping what is already there.
    /// (Beta 26 review) Only what was there before this import started counts: a link is skipped once for each row
    /// of the same `importKey` that this folder already had (so two identical links in the source give two rows, and
    /// importing them again adds neither); a source folder reuses only the folder that the same `origin` made for
    /// the same place before (`importedFolderOrigins`), never one matched by title, and two source folders are never
    /// merged. Without an origin every folder is new. New rows go after the folder's last row.
    private func mergeImported(_ bookmarks: [ImportedBookmark], parentID: UUID?, in space: Space, origin: FolderOrigin?,
                               created: inout [SidebarItem], createdIDs: inout Set<UUID>, counts: inout ImportCounts,
                               names: inout [UUID: String]) {
        let siblings = children(section: .pinned, parentID: parentID, spaceID: space.id, profileID: space.profileID)
        var alreadyHere: [String: Int] = [:]
        for item in siblings where item.kind == .tab && !createdIDs.contains(item.id) {
            if let url = item.url { alreadyHere[Self.importKey(url), default: 0] += 1 }
        }
        var order = (siblings.map(\.sortOrder).max() ?? -1) + 1
        var seenFolderNames: [String: Int] = [:]
        for bookmark in bookmarks {
            let title = bookmark.title.isEmpty ? (bookmark.url?.host() ?? "Untitled") : bookmark.title
            if bookmark.isFolder {
                let name = title.lowercased()
                let index = seenFolderNames[name, default: 0]
                seenFolderNames[name] = index + 1
                let childOrigin = origin.map { FolderOrigin(source: $0.source, path: $0.path + ["\(name)#\(index)"]) }
                let folder: SidebarItem
                if let childOrigin, let existing = siblings.first(where: { candidate in
                    candidate.kind == .folder && !createdIDs.contains(candidate.id)
                        && importedFolderOrigins[candidate.id] == childOrigin
                }) {
                    folder = existing
                } else {
                    folder = SidebarItem(profileID: space.profileID, spaceID: space.id, section: .pinned, kind: .folder,
                                         parentID: parentID, title: title)
                    folder.sortOrder = order
                    order += 1
                    folder.isExpanded = false
                    items[folder.id] = folder
                    created.append(folder)
                    createdIDs.insert(folder.id)
                    if let childOrigin { importedFolderOrigins[folder.id] = childOrigin }
                }
                mergeImported(bookmark.children, parentID: folder.id, in: space, origin: childOrigin, created: &created,
                              createdIDs: &createdIDs, counts: &counts, names: &names)
            } else if let url = bookmark.url {
                let key = Self.importKey(url)
                if let left = alreadyHere[key], left > 0 {
                    alreadyHere[key] = left - 1
                    counts.existing += 1
                    continue
                }
                let item = SidebarItem(profileID: space.profileID, spaceID: space.id, section: .pinned, kind: .tab,
                                       parentID: parentID, url: url, title: title)
                item.sortOrder = order
                order += 1
                items[item.id] = item
                created.append(item)
                createdIDs.insert(item.id)
                if bookmark.isNamed { names[item.id] = bookmark.title }
                counts.added += 1
            }
        }
    }

    // MARK: Space sharing (2026-12-10)

    /// A new Space made from a shared document: its name (made unique), preset theme, colour and icon when they are
    /// valid, the pinned tree and the Today rows as unloaded tabs (no web view, no network). `profileID` is the
    /// profile of the Space the user was in.
    @discardableResult
    func importSharedSpace(_ document: SharedSpaceDocument, profileID: UUID) -> Space? {
        guard !isIncognito else { return nil }
        let themes: [SpaceTheme] = [.blue, .green, .red, .ink, .paper]
        let theme = document.theme.flatMap(SpaceTheme.init(rawValue:)) ?? themes[spaces.count % themes.count]
        return performBatch {
            guard let space = try? createSpace(name: uniqueSpaceName(document.name), theme: theme, profileID: profileID) else {
                return nil
            }
            if let color = SpaceColor.decode(document.color) { updateSpaceColor(space.id, theme: theme, color: color) }
            if let icon = SpaceIcon.clean(document.icon) { updateSpaceIcon(space.id, icon: icon) }
            var created: [SidebarItem] = []
            addShared(document.pinned, section: .pinned, parentID: nil, in: space, firstOrder: 0, created: &created)
            addShared(document.today, section: .today, parentID: nil, in: space, firstOrder: 0, created: &created)
            save(created)
            return space
        }
    }

    /// A shared folder as a new pinned folder at the end of `space`'s pinned items (its name made unique).
    @discardableResult
    func importSharedFolder(_ document: SharedSpaceDocument, into space: Space) -> SidebarItem? {
        guard !isIncognito else { return nil }
        return performBatch {
            let existing = Set(items.values.filter { $0.kind == .folder && $0.spaceID == space.id }.map(\.title))
            let folder = SidebarItem(profileID: space.profileID, spaceID: space.id, section: .pinned, kind: .folder,
                                     title: Self.uniqueName(String(document.name.prefix(Self.maxNameLength)), taken: existing))
            folder.sortOrder = nextPinnedOrder(in: space)
            items[folder.id] = folder
            var created = [folder]
            addShared(document.pinned + document.today, section: .pinned, parentID: folder.id, in: space, firstOrder: 0,
                      created: &created)
            save(created)
            return folder
        }
    }

    /// A shared Split View: its tabs at the top of Today, joined in a Split View with the shared layout. Returns the
    /// tabs' ids in pane order.
    @discardableResult
    func importSharedSplit(_ document: SharedSpaceDocument, into space: Space) -> [UUID] {
        guard !isIncognito else { return [] }
        let panes = Array((document.today + document.pinned).filter { !$0.isFolder }.prefix(SplitGroup.maxPanes))
        guard panes.count >= 2 else { return [] }
        return performBatch {
            let lowest = children(section: .today, spaceID: space.id, profileID: space.profileID).map(\.sortOrder).min() ?? 0
            var created: [SidebarItem] = []
            addShared(panes, section: .today, parentID: nil, in: space, firstOrder: lowest - panes.count, created: &created)
            save(created)
            let ids = created.map(\.id)
            let layout = document.splitLayout.flatMap(SplitLayout.init(rawValue:)) ?? .horizontal
            for id in ids.dropFirst() { _ = try? addToSplit(id, joining: ids[0], in: space, layout: layout) }
            return ids
        }
    }

    /// Unloaded tab and folder rows for shared nodes. Today holds one folder level (a nested folder's tabs join its
    /// parent), the pinned tree keeps the shared nesting.
    private func addShared(_ nodes: [SharedSpaceNode], section: SidebarSection, parentID: UUID?, in space: Space,
                           firstOrder: Int, created: inout [SidebarItem]) {
        var order = firstOrder
        for node in nodes {
            if let url = node.url {
                let item = SidebarItem(profileID: space.profileID, spaceID: space.id, section: section, kind: .tab,
                                       parentID: parentID, url: url, title: node.title)
                item.sortOrder = order
                order += 1
                items[item.id] = item
                created.append(item)
            } else if section == .today && parentID != nil {
                addShared(node.children, section: section, parentID: parentID, in: space, firstOrder: order, created: &created)
                order += node.children.count
            } else {
                let folder = SidebarItem(profileID: space.profileID, spaceID: space.id, section: section, kind: .folder,
                                         parentID: parentID, title: node.title)
                folder.sortOrder = order
                order += 1
                folder.isExpanded = true
                items[folder.id] = folder
                created.append(folder)
                addShared(node.children, section: section, parentID: folder.id, in: space, firstOrder: 0, created: &created)
            }
        }
    }

    /// The order after the last top-level pinned item of `space`.
    private func nextPinnedOrder(in space: Space) -> Int {
        (children(section: .pinned, spaceID: space.id, profileID: space.profileID).map(\.sortOrder).max() ?? -1) + 1
    }

    private func addImported(_ bookmarks: [ImportedBookmark], parentID: UUID?, in space: Space,
                             created: inout [SidebarItem], firstSortOrder: Int = 0) {
        for (index, bookmark) in bookmarks.enumerated() {
            let item = SidebarItem(profileID: space.profileID, spaceID: space.id, section: .pinned,
                                   kind: bookmark.isFolder ? .folder : .tab, parentID: parentID, url: bookmark.url,
                                   title: bookmark.title.isEmpty ? (bookmark.url?.host() ?? "Untitled") : bookmark.title)
            item.sortOrder = firstSortOrder + index
            if bookmark.isFolder { item.isExpanded = false }
            items[item.id] = item
            created.append(item)
            if bookmark.isFolder { addImported(bookmark.children, parentID: item.id, in: space, created: &created) }
        }
    }
}

// MARK: - Sync

/// What another Mac changed, carried out here (`Features/Sync`). The reading side is `Workspace.syncEntities`.
extension Workspace {
    /// Makes or changes a profile. A new one gets its own, empty website data.
    func syncPutProfile(_ id: UUID, name raw: String?) {
        let others = profiles.filter { $0.id != id }.map(\.name) + Self.reservedProfileNames
        let name = Self.syncName(raw, fallback: "Profile", taken: others)
        if let profile = profile(id) {
            guard profile.name != name, !Self.reservedProfileNames.contains(profile.name) else { return }
            profile.name = name
            store?.saveProfile(profile.record)
        } else {
            let record = ProfileRecord(id: id, name: name, dataStoreID: UUID(),
                                       sortOrder: (profiles.map(\.sortOrder).max() ?? -1) + 1, createdAt: Date())
            profiles.append(Profile(record: record, isIncognito: false))
            store?.saveProfile(record)
        }
        notify()
    }

    func syncPutSpace(_ id: UUID, name raw: String?, profileID: UUID, theme: SpaceTheme, color: SpaceColor?) {
        guard profile(profileID) != nil, !isProfileHidden(profileID) else { return }
        let name = Self.syncName(raw, fallback: "Space", taken: spaces.filter { $0.id != id }.map(\.name))
        if let space = space(id) {
            guard space.name != name || space.theme != theme || space.color != color || space.profileID != profileID else { return }
            space.name = name
            space.theme = theme
            space.color = color
            if space.profileID != profileID {
                space.profileID = profileID
                for item in items.values where item.spaceID == id {
                    rebind(item, to: profileID)
                    save([item])
                }
            }
            store?.saveSpace(space.record)
        } else {
            let space = Space(record: SpaceRecord(id: id, name: name, profileID: profileID, theme: theme.rawValue,
                                                  sortOrder: (spaces.map(\.sortOrder).max() ?? -1) + 1, selectedItemID: nil,
                                                  createdAt: Date(), color: color?.encoded))
            spaces.append(space)
            if contentBlocking?.newSpacesStartOff == true { contentBlocking?.setEnabled(false, inSpace: id) }
            store?.saveSpace(space.record)
        }
        notify()
    }

    /// Names are unique here, and what comes from iCloud is cleaned like what is typed.
    private static func syncName(_ raw: String?, fallback: String, taken: [String]) -> String {
        var name = String(cleanedName(raw ?? "").prefix(maxNameLength))
        if name.isEmpty { name = fallback }
        guard taken.contains(where: { $0.caseInsensitiveCompare(name) == .orderedSame }) else { return name }
        return uniqueName(String(name.prefix(maxNameLength - 4)), taken: Set(taken))
    }

    /// Makes or changes pinned tabs, folders and Favorites; a folder comes before what is in it. Nothing is loaded.
    /// Where they sit among the others is up to `syncArrange`.
    func syncPutItems(_ list: [SyncedItem]) {
        var changed: [SidebarItem] = []
        var made: [UUID] = []
        for new in list {
            let profileID: UUID
            switch new.section {
            case .favorite:
                guard new.kind == .tab, let id = new.profileID, profile(id) != nil, !isProfileHidden(id) else { continue }
                profileID = id
            case .pinned:
                guard let space = new.spaceID.flatMap(space(_:)), !isProfileHidden(space.profileID) else { continue }
                profileID = space.profileID
                if let parentID = new.parentID {
                    guard let parent = items[parentID], parent.kind == .folder, parent.section == .pinned, !liveFolders.isLiveFolder(parentID) else { continue }
                }
            case .today: continue
            }
            let item: SidebarItem
            if let existing = items[new.id] {
                guard existing.kind == new.kind else { continue }
                item = existing
                if item.profileID != profileID || item.dataProfileID != nil { rebind(item, to: profileID, landingIn: new.section) }
            } else {
                guard new.kind == .folder || new.url != nil else { continue }
                item = SidebarItem(id: new.id, profileID: profileID, spaceID: nil, section: new.section, kind: new.kind)
                item.isExpanded = false
                item.sortOrder = Int(Int32.max)
                items[new.id] = item
                made.append(new.id)
                // Its Undo or its place among the closed tabs is over: it is back.
                deletions.cancel(new.id)
            }
            item.section = new.section
            item.spaceID = new.section == .favorite ? nil : new.spaceID
            item.parentID = new.parentID
            item.title = new.title
            // (This Mac's address may have a user name and password, which don't sync.)
            if let url = new.url, item.url.flatMap({ SharedSpaceText.address($0.absoluteString) }) != url {
                item.url = url
                // A tab that isn't open starts at the new address; one that is stays on its page.
                if item.tab?.isLoaded != true, !selectedItemIDs.contains(item.id) {
                    item.tab?.close()
                    item.tab = nil
                    item.interactionState = nil
                    store?.saveInteractionState(nil, for: item.id)
                }
            }
            changed.append(item)
        }
        guard !changed.isEmpty else { return }
        save(changed)
        if !made.isEmpty { store?.deleteArchivedItems(made) }
        notify()
    }

    /// Puts a list in the order of `ids`. What sync leaves alone (a note, a Live Folder) keeps following the row it followed.
    func syncArrange(_ ids: [UUID], section: SidebarSection, parentID: UUID?, spaceID: UUID?, profileID: UUID) {
        let old = children(section: section, parentID: parentID, spaceID: spaceID, profileID: profileID)
        let new = Self.syncOrder(old.map(\.id), following: ids).compactMap { items[$0] }
        renumber(new)
        if old.map(\.id) != new.map(\.id) { notify() }
    }

    func syncArrangeSpaces(_ ids: [UUID]) {
        let order = Self.syncOrder(spaces.map(\.id), following: ids)
        guard order != spaces.map(\.id) else { return }
        spaces = order.compactMap(space(_:))
        for (index, space) in spaces.enumerated() where space.sortOrder != index {
            space.sortOrder = index
            store?.saveSpace(space.record)
        }
        notify()
    }

    func syncArrangeProfiles(_ ids: [UUID]) {
        let order = Self.syncOrder(profiles.map(\.id), following: ids)
        guard order != profiles.map(\.id) else { return }
        profiles = order.compactMap(profile(_:))
        for (index, profile) in profiles.enumerated() where profile.sortOrder != index {
            profile.sortOrder = index
            store?.saveProfile(profile.record)
        }
        notify()
    }

    /// `ids` in their order, each followed by what followed it in `old` and isn't in `ids`.
    nonisolated static func syncOrder(_ old: [UUID], following ids: [UUID]) -> [UUID] {
        let wanted = Set(ids), here = Set(old)
        var first: [UUID] = [], after: [UUID: [UUID]] = [:]
        var last: UUID?
        for id in old {
            if wanted.contains(id) { last = id } else if let last { after[last, default: []].append(id) } else { first.append(id) }
        }
        return first + ids.filter(here.contains).flatMap { [$0] + (after[$0] ?? []) }
    }

    /// A pinned tab or Favorite deleted or unpinned on another Mac. One that is open here goes to Today instead of closing under
    /// the person's hands; the others go where deleted tabs go. Of a folder only the folder goes: what is still in it (a note)
    /// moves up.
    func syncRemoveItem(_ id: UUID) {
        guard let item = items[id], item.section != .today else { return }
        if item.kind == .folder { return ungroupFolder(id) }
        if item.tab?.isLoaded == true || selectedItemIDs.contains(id) {
            let shown = windows.compactMap { space($0.currentSpaceID) }.first { $0.profileID == item.profileID }
            if let target = item.spaceID.flatMap(space(_:)) ?? shown ?? spaces.first(where: { $0.profileID == item.profileID }) {
                return unpin(id, to: target)
            }
        }
        delete(id)
    }

    /// A Space deleted on another Mac. What only this Mac has in it (Today, notes, Sketchbooks) goes to the archive first. The
    /// last Space stays; the answer is whether it went.
    @discardableResult
    func syncRemoveSpace(_ id: UUID) -> Bool {
        guard let space = space(id), visibleSpaces.count > 1 else { return false }
        var kept = SyncKeptThings()
        performBatch {
            for item in items.values.sorted(by: { $0.sortOrder < $1.sortOrder })
                where item.spaceID == id && item.kind != .folder && !liveFolders.isLiveItem(item.id) {
                if item.section == .today {
                    if item.dataProfileID == nil { kept.today.append(item.id) }
                    archive(item.id)
                } else {
                    let isSynced = item.kind == .tab
                    if let deleted = delete(item.id), !isSynced { kept.pinned.append(deleted) }
                }
            }
            try? deleteSpace(space.id)
        }
        let isGone = self.space(id) == nil
        if isGone { syncKept[id] = kept }
        return isGone
    }

    /// Put It Back, once the Space is here again: its Today list, notes and Sketchbooks, which iCloud never had. What was taken
    /// out of the Library since, or is too old, stays as it is.
    func syncPutBackOwnThings(in id: UUID) async {
        guard space(id) != nil, let kept = syncKept.removeValue(forKey: id) else { return }
        for deleted in kept.pinned { await restoreDeleted(deleted) }
        // Each goes to the top of Today, so the first one goes last.
        for item in kept.today.reversed() {
            guard let space = space(id) else { return }
            _ = await restoreArchived(item, into: space)
        }
    }
}

// MARK: - TabHost

extension Workspace: TabHost {
    func tab(_ tab: BrowserTabHandle, didOpen newTab: BrowserTabHandle, inBackground: Bool) {
        guard let opener = items[tab.id] else {
            newTab.close()
            return
        }
        let window = windows.first { $0.selectedItemID == opener.id }
            ?? windows.first { w in space(w.currentSpaceID).map { isItem(opener, visibleIn: $0) } ?? false }
        guard let space = opener.spaceID.flatMap(space(_:)) ?? window.flatMap({ space($0.currentSpaceID) }) ?? spaces.first else {
            newTab.close()
            return
        }
        let item = SidebarItem(id: newTab.id, profileID: space.profileID, spaceID: space.id, section: .today, kind: .tab,
                               url: newTab.state.url)
        // (Review) A pop-up from an agent tab runs on the same (Agent profile) data: it is an agent tab too, never saved,
        // closed with the chat and kept off ⇧⌘T.
        item.dataProfileID = opener.dataProfileID
        item.guestData = opener.guestData
        items[item.id] = item
        placeToday(item, after: opener.section == .today ? opener.id : nil, in: space, isNew: true)
        newTab.host = self
        item.tab = newTab
        notify()
        // (2026-12-12) Agent tabs live in the person's sidebar: an agent page's pop-up opens behind, never taking the
        // person's page away (unless they are watching that agent tab).
        let fromAgent = tab.state.agentControl != nil
        if !inBackground, !fromAgent || window?.selectedItemID == opener.id { window?.workspace(self, shouldSelect: item.id) }
    }

    /// The window showing a tab of this workspace (nil for a tab without a sidebar item or not shown).
    private func windowShowing(_ tab: BrowserTabHandle) -> WorkspaceObserver? {
        guard items[tab.id] != nil else { return nil }
        return windows.first { $0.displayedItemIDs.contains(tab.id) }
    }

    func tab(_ tab: BrowserTabHandle, didRequestPeek url: URL) {
        windowShowing(tab)?.workspace(self, peek: url, from: tab.id)
    }

    /// (M16d) Link previews: the pointer is over a link in a tab a window shows (or "Preview Link" was chosen).
    func tab(_ tab: BrowserTabHandle, didHoverLink url: URL?, modifiers: NSEvent.ModifierFlags) {
        windowShowing(tab)?.workspace(self, linkHover: url, modifiers: modifiers, from: tab.id)
    }

    func tab(_ tab: BrowserTabHandle, didRequestLinkPreview url: URL) {
        windowShowing(tab)?.workspace(self, previewLink: url, from: tab.id)
    }

    /// (2026-12-13) A pinned tab or Favorite (not a Today tab, not an agent's tab) shows a link to another site in Peek,
    /// in the window showing it (Features/Peek/PinnedLinkPeek.swift). A link back to the tab's own pinned address's site
    /// stays in the tab (a sign-in page on another site linking back to the app).
    func tab(_ tab: BrowserTabHandle, peeksCrossSiteLinkTo url: URL) -> Bool {
        guard let item = items[tab.id], item.tab === tab, item.kind == .tab, item.section != .today,
              tab.state.agentControl == nil, let window = windowShowing(tab) else { return false }
        if let home = item.url, !SiteIdentity.isCrossSite(url, from: home) { return false }
        return window.workspace(self, peekPinnedLink: url, from: tab.id)
    }

    func tabDidCommitNavigation(_ tab: BrowserTabHandle) {
        guard let item = items[tab.id], item.tab === tab else { return }
        applyPageZoom(to: tab)
        windowShowing(tab)?.workspace(self, pageCameIn: tab.id)
    }

    func tab(_ tab: BrowserTabHandle, rememberedDecisionFor permission: SitePermission, origin: String) -> Bool? {
        guard let item = items[tab.id] else { return nil }
        return permissionDecision(permission, origin: origin, profileID: item.webDataProfileID)
    }

    func tab(_ tab: BrowserTabHandle, remember decision: Bool, for permission: SitePermission, origin: String) {
        guard let item = items[tab.id] else { return }
        setPermissionDecision(decision, for: permission, origin: origin, profileID: item.webDataProfileID)
    }

    /// (M15b) Air Traffic Control for links clicked inside Aere (off by default; never in incognito).
    func tab(_ tab: BrowserTabHandle, routesNewTabLinkTo url: URL) -> Bool {
        guard !isIncognito, let item = items[tab.id], let router = inAppLinkRouter,
              let route = airTraffic.inAppRoute(for: url, from: tab.state.url, sourceSpaceID: item.spaceID ?? tab.spaceID)
        else { return false }
        router(url, route)
        return true
    }

    func tabMediaDidChange(_ tab: BrowserTabHandle) {
        guard items[tab.id]?.tab === tab else { return }
        for window in windows { window.workspace(self, mediaDidChangeFor: tab.id) }
    }

    /// (Basics) As in Chrome, no empty tab stays behind.
    func tabHadOnlyADownload(_ tab: BrowserTabHandle) {
        guard items[tab.id]?.section == .today else { return }
        tabDidRequestClose(tab)
    }

    func tabDidRequestClose(_ tab: BrowserTabHandle) {
        if let window = windows.first(where: { $0.selectedItemID == tab.id }) {
            window.workspace(self, closeRequestedFor: tab.id)
        } else {
            closeItem(tab.id)
        }
    }

    func tabDidFinishNavigation(_ tab: BrowserTabHandle) {
        guard let item = items[tab.id], item.tab === tab else { return }
        BackgroundTabBudget.shared.tabFinishedLoading()
        item.placeSave.pendingFor = nil  // saved here
        let state = tab.state
        let restoring = tab.consumeSessionRestoreFlag()
        if item.section == .today {
            // (2026-12-23) Another page without a title of its own (a JSON address) isn't called like the last one.
            let isAnotherPage = state.url != nil && state.url != item.url
            item.url = state.url ?? item.url
            if !state.title.isEmpty || isAnotherPage { item.title = state.title }
            save([item])
        }
        guard !isIncognito, let store else { return }
        store.saveInteractionState(tab.captureInteractionState(), for: item.id)
        if !restoring, let url = state.url, ["http", "https", "file"].contains(url.scheme?.lowercased() ?? "") {
            // (2026-12-12) History goes to the profile whose data the tab uses (an agent's tab in a Space of the
            // person's that keeps the Agent profile's data records in the Agent profile, not in the person's history).
            let historyProfile = tab.profile.id
            store.recordVisit(profileID: historyProfile, url: url, title: state.title)
            RecentPagesMenu.shared.visited(url, title: state.title, profileID: historyProfile, in: self)
            // (Decisions 2026-12-13) A name searched first (`jira.acme`) that loaded is opened first next time. Not
            // from an agent's tab: only what the person opened.
            if (tab as? WebKitTab)?.isAgentControlled != true {
                OpenedNameAddresses.noteOpened(url, profileID: historyProfile)
            }
            if AereSettings.shared.aiFeatureEnabled(.historySearch) {
                historyIndex?.noteVisit(profileID: historyProfile, url: url, title: state.title, tab: tab, itemID: item.id)
            }
        }
    }

    /// Saves where a single-page app is, so a crash or a force quit brings that page back and not the one it first
    /// loaded. At most once per tab every 2 seconds, and less and less often while a page keeps moving.
    func tabDidMoveWithinPage(_ tab: BrowserTabHandle) {
        guard !isShutDown, !isIncognito, store != nil, let item = items[tab.id], item.tab === tab,
              item.placeSave.pendingFor != ObjectIdentifier(tab) else { return }
        let delay = Self.nextPlaceSaveDelay(sinceLast: Date().timeIntervalSince(item.placeSave.savedAt),
                                            lastDelay: item.placeSave.delay, first: placeSaveDelay)
        item.placeSave.pendingFor = ObjectIdentifier(tab)
        Task { [weak self, weak tab, weak item] in
            try? await Task.sleep(for: .seconds(delay))
            guard let self, let tab, let item, item.placeSave.pendingFor == ObjectIdentifier(tab) else { return }
            item.placeSave = (nil, Date(), delay)
            // A load under way saves the tab itself when it finishes.
            guard !self.isShutDown, self.items[item.id]?.tab === tab, tab.isLoaded, !tab.state.isLoading else { return }
            if item.section == .today {
                self.keepShownPage(item)
                self.save([item])
            }
            self.store?.saveInteractionState(tab.captureInteractionState(), for: item.id)
        }
    }

    /// Twice the last wait when the page moved again within that long of its last save; the first wait otherwise.
    static func nextPlaceSaveDelay(sinceLast: TimeInterval, lastDelay: TimeInterval, first: TimeInterval) -> TimeInterval {
        sinceLast < lastDelay ? min(lastDelay * 2, placeSaveMaximumDelay) : first
    }

    func tabDidChangeTitle(_ tab: BrowserTabHandle) {
        guard let item = items[tab.id], item.tab === tab else { return }
        let state = tab.state
        if item.section == .today, item.title != state.title {
            item.title = state.title
            save([item])
        }
        if !isIncognito, let url = state.url {
            store?.updateHistoryTitle(profileID: tab.profile.id, url: url, title: state.title)
            RecentPagesMenu.shared.named(url, title: state.title, profileID: tab.profile.id, in: self)
            if !state.title.isEmpty, AereSettings.shared.aiFeatureEnabled(.historySearch) { historyIndex?.noteTitle(profileID: tab.profile.id, url: url, title: state.title) }
        }
    }
}

/// (M15 follow-up, #362) An Easel whose saved document couldn't be read: where its bytes were kept, once they were.
struct EaselDamage: Equatable {
    var backup: URL?
    var backupFailed = false
}
