//
//  LiveFolders.swift
//  Aere Browser
//
//  (M14 Live Folders) A pinned folder bound to an RSS / Atom feed. Its children are ordinary unloaded tab rows (one per
//  feed item, newest first, at most 25), each with an unread dot until it is opened. The Workspace owns one
//  `LiveFolderModel`; it fetches and parses off the main actor (`FeedFetcher`, `FeedParser`) and only applies results here.
//
//  Rules (docs/features/m14-live-folders.md):
//  - A refresh adds rows for new feed items, updates titles, and removes rows whose item left the feed's newest 25
//    unless the user opened it (read) or has it on screen. Opened rows that left the feed stay until the folder holds
//    more than 25 rows, oldest first.
//  - A row the user dragged out of the folder is an ordinary pinned tab: it is never removed, never shows a dot, and its
//    guid is remembered so the item isn't added again while it is in the feed.
//  - (Managing things) A row the user closed or deleted doesn't come back: its guid is remembered (`dismiss`, the newest
//    `LiveFolderPolicy.maxDismissed` for each folder). When the row itself is back (Undo, ⇧⌘T, Restore) it is the feed's again.
//  - A deleted folder comes back with its feed, its rows and what was read (`backup(of:)`, `putBack`).
//  - Incognito windows have no live folders.
//

import Foundation

nonisolated enum LiveFolderPolicy {
    /// Between two automatic refreshes (`--live-folder-refresh-seconds=N` under tests).
    static let refreshInterval: TimeInterval = 30 * 60
    static let folderPlaceholderName = "Feed Folder"
    static let maxRows = LiveFeedLimits.maxItemsKept
    /// A feed shows its newest 25, so an item closed this many closings ago has left it.
    static let maxDismissed = 200
}

/// (Managing things) What a deleted Feed Folder needs to come back as one (Undo, ⇧⌘T).
struct LiveFolderBackup: Equatable {
    var folderID: UUID
    fileprivate(set) var folder: LiveFolderModel.Folder
    var items: [LiveFolderItemRecord]
    /// The feed's rows in it, with each tab's back/forward list.
    var rows: [SidebarItemRecord]

    /// The feed (its address, and the one its rows came from while a new address hasn't answered) and which of its items were
    /// closed (hashes), without its rows: no titles, nothing about which were read, no tab's back/forward list. The folder asks
    /// its feed for new ones.
    var withoutPages: LiveFolderBackup {
        var left = self
        left.items = []
        left.rows = []
        left.folder.etag = nil  // ("nothing new" would leave it empty)
        left.folder.lastModified = nil
        left.folder.lastRefreshAt = nil
        return left
    }
}

/// What the sidebar and the context menu show about a folder.
struct LiveFolderStatus: Equatable {
    var feedURL: URL
    var lastRefreshAt: Date?
    var lastError: String?
    var isRefreshing: Bool
    var unread: Int
    /// (Polish 2026-12-13) The last fetch was larger than the cap, so only its first part was read.
    var partial = false

    static let partialNote = "The feed is very large, so only part of it was read."

    /// One line for the tooltip, the accessibility value and the menu.
    var summary: String {
        if isRefreshing { return "Refreshing…" }
        if let lastError { return "Couldn't refresh: \(lastError)" }
        guard let lastRefreshAt else { return "Not refreshed yet" }
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .short
        let refreshed = "Refreshed " + formatter.localizedString(for: lastRefreshAt, relativeTo: Date())
        return partial ? refreshed + ". " + Self.partialNote : refreshed
    }
}

@MainActor
final class LiveFolderModel {
    struct Folder: Equatable {
        var feedURL: URL
        var etag: String?
        var lastModified: String?
        var lastRefreshAt: Date?
        var lastError: String?
        var isRefreshing = false
        /// (Polish 2026-12-13) The last feed read was cut at the size cap (kept for this launch; a 304 keeps it).
        var partial = false
        /// Named after the feed once its first fetch succeeds (until the user renames it).
        var autoNamed = false
        /// (#1234) The profile a GitHub folder's token is saved under, kept so the token can follow a deleted profile.
        var profileID: UUID?
        /// The hashes of the guids the user closed, oldest first.
        var dismissed: [Int64] = []
        /// The address was changed and the new one hasn't answered yet: where the rows are from.
        var rowsFrom: URL?

        init(record: LiveFolderRecord, feedURL: URL, profileID: UUID?) {
            self.profileID = profileID
            self.feedURL = feedURL
            etag = record.etag
            lastModified = record.lastModified
            lastRefreshAt = record.lastRefreshAt
            lastError = record.lastError
        }

        init(feedURL: URL, profileID: UUID? = nil) {
            self.feedURL = feedURL
            self.profileID = profileID
        }
    }

    private unowned let workspace: Workspace
    private(set) var folders: [UUID: Folder] = [:]
    /// Feed-item rows by sidebar item id.
    private(set) var itemRecords: [UUID: LiveFolderItemRecord] = [:]
    /// The records of rows closed since launch, for when one comes back.
    private var dismissedRecords: [UUID: LiveFolderItemRecord] = [:]
    let refreshInterval: TimeInterval
    let fetchTimeout: TimeInterval
    /// Fetches that finished (any outcome) this session; tests wait on it.
    private(set) var completedRefreshes = 0
    private var tasks: [UUID: Task<Void, Never>] = [:]
    private var catchUp: Task<Void, Never>?
    private var isShutDown = false
    /// (2026-12-10) GitHub's API said "slow down" until this moment: no GitHub folder fetches before it (#1224 area).
    private(set) var githubBackoffUntil: Date?
    /// GitHub requests that actually went out this session (tests prove "no hammering").
    private(set) var githubRequestsStarted = 0
    /// Profiles of GitHub folders that went away: checked on each change, their token is removed once the profile is gone.
    private var tokenProfilesToCheck: Set<UUID> = []

    init(workspace: Workspace, folders records: [LiveFolderRecord], items: [LiveFolderItemRecord], meta: [String: String] = [:],
         refreshInterval: TimeInterval, fetchTimeout: TimeInterval) {
        self.workspace = workspace
        self.refreshInterval = refreshInterval
        self.fetchTimeout = fetchTimeout
        guard !workspace.isIncognito else { return }
        for record in records where workspace.items[record.folderID]?.kind == .folder {
            // (#1226) A stored address is an http(s) feed or an `aere-github:` source.
            if let url = URL(string: record.feedURL),
               LiveFeedText.link(record.feedURL, relativeTo: nil) != nil || GitHubSource(stored: url) != nil {
                folders[record.folderID] = Folder(record: record, feedURL: url,
                                                  profileID: workspace.items[record.folderID]?.profileID)
                folders[record.folderID]?.dismissed = (meta[Self.dismissedKey(record.folderID)] ?? "").split(separator: " ")
                    .compactMap { Int64($0) }
                folders[record.folderID]?.rowsFrom = meta[Self.rowsFromKey(record.folderID)].flatMap { URL(string: $0) }
            }
        }
        for prefix in [Self.dismissedPrefix, Self.rowsFromPrefix] {
            for key in meta.keys where key.hasPrefix(prefix) {
                if UUID(uuidString: String(key.dropFirst(prefix.count))).map({ folders[$0] == nil }) ?? true {
                    workspace.store?.setMeta(key, nil)
                }
            }
        }
        for item in items where folders[item.folderID] != nil && workspace.items[item.itemID] != nil {
            itemRecords[item.itemID] = item
        }
    }

    var isEnabled: Bool { workspace.store != nil && !workspace.isIncognito }

    // MARK: Queries

    func isLiveFolder(_ id: UUID) -> Bool { folders[id] != nil && workspace.items[id]?.kind == .folder }

    /// The row came from the feed and is still in its folder.
    func isLiveItem(_ id: UUID) -> Bool {
        guard let record = itemRecords[id], let item = workspace.items[id] else { return false }
        return item.parentID == record.folderID
    }

    func isUnread(_ id: UUID) -> Bool { isLiveItem(id) && itemRecords[id]?.isRead == false }

    func liveItemIDs(in folderID: UUID) -> [UUID] {
        workspace.items.values.filter { $0.parentID == folderID && isLiveItem($0.id) }
            .sorted { ($0.sortOrder, $0.createdAt) < ($1.sortOrder, $1.createdAt) }.map(\.id)
    }

    func unreadCount(in folderID: UUID) -> Int {
        workspace.items.values.reduce(0) { $0 + ($1.parentID == folderID && isUnread($1.id) ? 1 : 0) }
    }

    func status(for folderID: UUID) -> LiveFolderStatus? {
        guard isLiveFolder(folderID), let folder = folders[folderID] else { return nil }
        return LiveFolderStatus(feedURL: folder.feedURL, lastRefreshAt: folder.lastRefreshAt, lastError: folder.lastError,
                                isRefreshing: folder.isRefreshing, unread: unreadCount(in: folderID),
                                partial: folder.partial)
    }

    // MARK: Creating

    /// A live folder in `space`'s Pinned, filled from `feedURL` as soon as the first fetch lands. Nil when the address
    /// isn't a web address or live folders aren't available (incognito).
    @discardableResult
    func create(feedURL raw: String, name: String? = nil, in space: Space) -> SidebarItem? {
        guard isEnabled, let url = LiveFeedText.link(raw, relativeTo: nil) else { return nil }
        let folder = workspace.newFolder(in: space, name: name ?? LiveFolderPolicy.folderPlaceholderName)
        var live = Folder(feedURL: url)
        live.autoNamed = name == nil
        folders[folder.id] = live
        workspace.store?.saveLiveFolder(record(folder.id))
        refresh(folder.id)
        return folder
    }

    /// A live folder for a GitHub repository's pull requests (`aere-github:owner/repo?state=…`). `token` (optional,
    /// already cleaned) is saved for the Space's profile. Nil when live folders aren't available (incognito).
    @discardableResult
    func createGitHub(_ source: GitHubSource, token: String? = nil, in space: Space) -> SidebarItem? {
        guard isEnabled, let url = URL(string: source.storedAddress) else { return nil }
        if let token { GitHubTokens.store.setToken(token, for: space.profileID) }
        let folder = workspace.newFolder(in: space, name: source.folderTitle)
        folders[folder.id] = Folder(feedURL: url, profileID: space.profileID)
        workspace.store?.saveLiveFolder(record(folder.id))
        refresh(folder.id)
        return folder
    }

    /// The folder's GitHub source, nil for an ordinary feed folder.
    func githubSource(of folderID: UUID) -> GitHubSource? {
        folders[folderID].flatMap { GitHubSource(stored: $0.feedURL) }
    }

    private func record(_ id: UUID) -> LiveFolderRecord {
        let folder = folders[id]!
        return LiveFolderRecord(folderID: id, feedURL: folder.feedURL.absoluteString, etag: folder.etag,
                                lastModified: folder.lastModified, lastRefreshAt: folder.lastRefreshAt,
                                lastError: folder.lastError)
    }

    // MARK: Reading state

    /// The row was opened (selected): its dot goes.
    func markRead(_ itemID: UUID) {
        guard var record = itemRecords[itemID], !record.isRead, isLiveItem(itemID) else { return }
        record.isRead = true
        itemRecords[itemID] = record
        workspace.store?.saveLiveFolderItems([record])
        workspace.notify()
    }

    func markAllRead(in folderID: UUID) {
        var changed: [LiveFolderItemRecord] = []
        for id in liveItemIDs(in: folderID) {
            guard var record = itemRecords[id], !record.isRead else { continue }
            record.isRead = true
            itemRecords[id] = record
            changed.append(record)
        }
        guard !changed.isEmpty else { return }
        workspace.store?.saveLiveFolderItems(changed)
        workspace.notify()
    }

    // MARK: Rows the user closed

    private static let dismissedPrefix = "feed_dismissed_"
    private static func dismissedKey(_ folderID: UUID) -> String { dismissedPrefix + folderID.uuidString }
    private static let rowsFromPrefix = "feed_rows_from_"
    private static func rowsFromKey(_ folderID: UUID) -> String { rowsFromPrefix + folderID.uuidString }

    /// (Hashes: a guid is mostly an address, and this outlives History being cleared.)
    private func setDismissed(_ guid: String, _ isDismissed: Bool, in folderID: UUID) {
        guard var folder = folders[folderID] else { return }
        let hash = VectorMath.hash(guid)
        folder.dismissed.removeAll { $0 == hash }
        if isDismissed { folder.dismissed.append(hash) }
        folder.dismissed = Array(folder.dismissed.suffix(LiveFolderPolicy.maxDismissed))
        guard folder.dismissed != folders[folderID]?.dismissed else { return }
        folders[folderID] = folder
        saveDismissed(of: folderID)
    }

    /// (It outlives a quit before the new address answers.)
    private func saveRowsFrom(of folderID: UUID) {
        workspace.store?.setMeta(Self.rowsFromKey(folderID), folders[folderID]?.rowsFrom?.absoluteString)
    }

    private func saveDismissed(of folderID: UUID) {
        let dismissed = folders[folderID]?.dismissed ?? []
        workspace.store?.setMeta(Self.dismissedKey(folderID), dismissed.isEmpty ? nil : dismissed.map(String.init).joined(separator: " "))
    }

    /// A row that is gone was closed, deleted or archived (`merge` and `willDelete` forget the record of a row they take away
    /// themselves). One that is back gets its record back.
    private func followClosedRows() {
        for (id, record) in itemRecords where workspace.items[id] == nil {
            itemRecords[id] = nil
            dismissedRecords[id] = record
            setDismissed(record.guid, true, in: record.folderID)
        }
        for (id, record) in dismissedRecords where workspace.items[id] != nil {
            dismissedRecords[id] = nil
            guard folders[record.folderID] != nil else { continue }
            itemRecords[id] = record
            workspace.store?.saveLiveFolderItems([record])
            setDismissed(record.guid, false, in: record.folderID)
        }
    }

    private func rememberTokenProfile(of folderID: UUID) {
        guard let folder = folders[folderID], let profileID = folder.profileID, GitHubSource(stored: folder.feedURL) != nil else { return }
        tokenProfilesToCheck.insert(profileID)
    }

    func renamedByUser(_ folderID: UUID) {
        folders[folderID]?.autoNamed = false
    }

    // MARK: Another address

    /// Edit Feed…: the folder keeps its name and what was opened in it; the rest comes from the new address. False: not a web
    /// address. `token`: a new one for its profile.
    @discardableResult
    func setSource(_ folderID: UUID, to url: URL, token: String? = nil) -> Bool {
        guard isEnabled, isLiveFolder(folderID), var folder = folders[folderID],
              GitHubSource(stored: url) != nil || LiveFeedText.link(url.absoluteString, relativeTo: nil) != nil else { return false }
        let profileID = workspace.items[folderID]?.profileID
        if let token, let profileID {
            GitHubTokens.store.setToken(token, for: profileID)
            githubBackoffUntil = nil  // it was the old one's limit
        }
        guard url != folder.feedURL || token != nil else { return true }
        tasks[folderID]?.cancel()
        tasks[folderID] = nil
        if url != folder.feedURL { folder.rowsFrom = folder.rowsFrom ?? folder.feedURL }
        folder.feedURL = url
        folder.profileID = profileID
        folder.etag = nil
        folder.lastModified = nil
        folder.lastRefreshAt = nil
        folder.lastError = nil
        folder.partial = false
        folder.isRefreshing = false
        folders[folderID] = folder
        saveRowsFrom(of: folderID)
        workspace.store?.saveLiveFolder(record(folderID))
        refresh(folderID)
        return true
    }

    /// The new address answered. Guids are only unique in their own feed ("1", "github-pr-12"), so nothing known from the old
    /// one is matched with this one's items: not its rows, and not what was closed.
    private func forgetOldFeed(of folderID: UUID) {
        guard var folder = folders[folderID], let old = folder.rowsFrom else { return }
        folder.rowsFrom = nil
        let isSameFeed = Self.isSameFeed(old, folder.feedURL)
        if !isSameFeed { folder.dismissed = [] }
        folders[folderID] = folder
        defer { saveRowsFrom(of: folderID) }
        guard !isSameFeed else { return }
        saveDismissed(of: folderID)
        func rename(_ record: inout LiveFolderItemRecord) { record.guid = "\(old.absoluteString) \(record.guid)" }
        for id in itemRecords.filter({ $0.value.folderID == folderID }).keys { rename(&itemRecords[id]!) }
        for id in dismissedRecords.filter({ $0.value.folderID == folderID }).keys { rename(&dismissedRecords[id]!) }
        workspace.store?.saveLiveFolderItems(itemRecords.values.filter { $0.folderID == folderID })
    }

    /// Other pull requests of the same repository, or the same address over https.
    private static func isSameFeed(_ old: URL, _ new: URL) -> Bool {
        if let old = GitHubSource(stored: old), let new = GitHubSource(stored: new) {
            return old.slug.lowercased() == new.slug.lowercased()
        }
        func address(_ url: URL) -> String { url.absoluteString.replacingOccurrences(of: "^https?://", with: "", options: .regularExpression) }
        return address(old) == address(new)
    }

    // MARK: Deleting

    /// Taken before `willDelete`.
    func backup(of folderID: UUID) -> LiveFolderBackup? {
        guard var folder = folders[folderID] else { return nil }
        folder.isRefreshing = false
        let rows = liveItemIDs(in: folderID).compactMap { workspace.items[$0] }.map { row in
            var record = row.record
            record.interactionState = row.tab?.captureInteractionState() ?? row.interactionState
            return record
        }
        return LiveFolderBackup(folderID: folderID, folder: folder, items: itemRecords.values.filter { $0.folderID == folderID }, rows: rows)
    }

    /// Undo of Delete Folder: the folder's row is back in the sidebar (and saved); now its feed is too.
    func putBack(_ backup: LiveFolderBackup) {
        guard isEnabled, let folder = workspace.items[backup.folderID], folder.kind == .folder, folders[backup.folderID] == nil else { return }
        folders[backup.folderID] = backup.folder
        folders[backup.folderID]?.profileID = folder.profileID
        workspace.store?.saveLiveFolder(record(backup.folderID))
        saveDismissed(of: backup.folderID)
        saveRowsFrom(of: backup.folderID)
        var rows: [SidebarItem] = []
        for var record in backup.rows where workspace.items[record.id] == nil {
            record.profileID = folder.profileID
            record.spaceID = folder.spaceID
            let row = SidebarItem(record: record)
            row.savedPlacement = nil
            workspace.addLiveRow(row)
            rows.append(row)
        }
        workspace.saveLiveRows(rows)
        for row in rows where row.interactionState != nil { workspace.store?.saveInteractionState(row.interactionState, for: row.id) }
        let items = backup.items.filter { workspace.items[$0.itemID] != nil }
        for item in items { itemRecords[item.itemID] = item }
        workspace.store?.saveLiveFolderItems(items)
        if backup.folder.lastRefreshAt == nil { refresh(backup.folderID) }
    }

    /// Called before a folder is deleted: its feed rows go with it (rows the user moved out stay, as pinned tabs).
    func willDelete(folder folderID: UUID) {
        guard folders[folderID] != nil else { return }
        rememberTokenProfile(of: folderID)
        let rows = liveItemIDs(in: folderID).compactMap { workspace.items[$0] }
        tasks[folderID]?.cancel()
        tasks[folderID] = nil
        for row in rows { itemRecords[row.id] = nil }
        for (id, record) in itemRecords where record.folderID == folderID { itemRecords[id] = nil }
        folders[folderID] = nil
        saveDismissed(of: folderID)
        saveRowsFrom(of: folderID)
        workspace.removeLiveRows(rows)
    }

    // MARK: Refreshing

    func refreshAll() {
        guard isEnabled, !isShutDown else { return }
        for id in Array(folders.keys) { refresh(id) }
    }

    /// Fetches the folder's feed (conditional) and applies the answer; a refresh already running is left alone.
    func refresh(_ folderID: UUID) {
        guard isEnabled, !isShutDown, isLiveFolder(folderID), var folder = folders[folderID], !folder.isRefreshing else { return }
        folder.isRefreshing = true
        folders[folderID] = folder
        workspace.notify()
        let url = folder.feedURL
        let etag = folder.etag, lastModified = folder.lastModified
        let timeout = fetchTimeout
        if let source = GitHubSource(stored: url) {
            refreshGitHub(folderID, source: source, etag: etag, timeout: timeout)
            return
        }
        let agent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) "
            + WebKitTabEngine.safariApplicationName
        tasks[folderID] = Task { [weak self] in
            let result = await FeedFetcher.fetch(url, etag: etag, lastModified: lastModified, userAgent: agent,
                                                 timeout: timeout)
            guard let self, !self.isShutDown else { return }
            guard !Task.isCancelled else { return self.completedRefreshes += 1 }
            self.apply(result, to: folderID)
        }
    }

    private func refreshGitHub(_ folderID: UUID, source: GitHubSource, etag: String?, timeout: TimeInterval) {
        let now = Date()
        if let until = githubBackoffUntil, until > now {
            // No request: GitHub asked us to wait. Say so in the folder instead of hammering.
            tasks[folderID] = nil
            DispatchQueue.main.async { [weak self] in
                guard let self, !self.isShutDown else { return }
                self.apply(.failed(Self.backoffMessage(until)), to: folderID)
            }
            return
        }
        let profileID = workspace.items[folderID]?.profileID
        githubRequestsStarted += 1
        tasks[folderID] = Task { [weak self] in
            // (#1234) The Keychain read happens off the main actor (a locked keychain can take a while to answer).
            let token = await Task.detached { profileID.flatMap { GitHubTokens.store.token(for: $0) } }.value
            let result = await GitHubPullFetcher.fetch(source, token: token, etag: etag, timeout: timeout)
            guard let self, !self.isShutDown else { return }
            // Its folder went, or has another address since (or is back from Undo, with a fetch of its own).
            guard !Task.isCancelled else { return self.completedRefreshes += 1 }
            switch result {
            case .updated(let feed, let etag): self.apply(.updated(feed, etag: etag, lastModified: nil), to: folderID)
            case .notModified: self.apply(.notModified, to: folderID)
            case .notFound:
                self.apply(.failed(token == nil ? "Repository not found. (A private repository needs a token.)"
                                                : "Repository not found."), to: folderID)
            case .needsToken: self.apply(.failed("\(source.state.label) needs a GitHub token."), to: folderID)
            case .rateLimited(let until):
                self.githubBackoffUntil = until
                self.apply(.failed(Self.backoffMessage(until)), to: folderID)
            case .failed(let message): self.apply(.failed(message), to: folderID)
            }
        }
    }

    private static func backoffMessage(_ until: Date) -> String {
        let formatter = DateFormatter()
        formatter.timeStyle = .short
        formatter.dateStyle = .none
        return "GitHub's rate limit is reached; Aere will try again after \(formatter.string(from: until))."
    }

    /// Folders not refreshed for a whole interval (or never): fetched shortly after launch.
    func scheduleLaunchCatchUp() {
        guard isEnabled, !folders.isEmpty else { return }
        let now = Date()
        let overdue = folders.contains { _, folder in
            folder.lastRefreshAt.map { now.timeIntervalSince($0) >= refreshInterval } ?? true
        }
        guard overdue else { return }
        catchUp = Task { [weak self] in
            try? await Task.sleep(for: .seconds(min(3, self?.refreshInterval ?? 3)))
            guard let self, !self.isShutDown, !Task.isCancelled else { return }
            let now = Date()
            for (id, folder) in self.folders where folder.lastRefreshAt.map({ now.timeIntervalSince($0) >= self.refreshInterval }) ?? true {
                self.refresh(id)
            }
        }
    }

    /// Forgets folders whose sidebar row is gone (a deleted profile or Space removes rows without asking the model):
    /// cancels their fetch and drops their state.
    func pruneStale() {
        // (#1234) A GitHub folder's token follows its profile: once the profile is gone, so is the token.
        for id in tokenProfilesToCheck where workspace.profile(id) == nil {
            GitHubTokens.store.setToken(nil, for: id)
            tokenProfilesToCheck.remove(id)
        }
        guard !folders.isEmpty || !itemRecords.isEmpty else { return }
        for id in Array(folders.keys) where workspace.items[id]?.kind != .folder {
            rememberTokenProfile(of: id)
            tasks[id]?.cancel()
            tasks[id] = nil
            folders[id] = nil
            saveDismissed(of: id)
            saveRowsFrom(of: id)
        }
        for (id, record) in itemRecords where folders[record.folderID] == nil { itemRecords[id] = nil }
        followClosedRows()
    }

    func shutDown() {
        isShutDown = true
        catchUp?.cancel()
        tasks.values.forEach { $0.cancel() }
        tasks.removeAll()
    }

    func apply(_ result: FeedFetchResult, to folderID: UUID) {
        tasks[folderID] = nil
        completedRefreshes += 1
        guard var folder = folders[folderID], isLiveFolder(folderID) else { return }
        folder.isRefreshing = false
        switch result {
        case .failed(let message):
            folder.lastError = message
            folders[folderID] = folder
            workspace.store?.saveLiveFolder(record(folderID))
            workspace.notify()
        case .notModified:
            folder.lastError = nil
            folder.lastRefreshAt = Date()
            folders[folderID] = folder
            workspace.store?.saveLiveFolder(record(folderID))
            workspace.notify()
        case .updated(let feed, let etag, let lastModified):
            folder.lastError = nil
            folder.partial = feed.truncated
            folder.lastRefreshAt = Date()
            folder.etag = etag
            folder.lastModified = lastModified
            folders[folderID] = folder
            followClosedRows()
            forgetOldFeed(of: folderID)
            merge(feed, into: folderID)
            workspace.store?.saveLiveFolder(record(folderID))
            if folders[folderID]?.autoNamed == true, let title = feed.title,
               workspace.items[folderID]?.title == LiveFolderPolicy.folderPlaceholderName
                || workspace.items[folderID]?.title.hasPrefix(LiveFolderPolicy.folderPlaceholderName + " ") == true {
                // (Playtest 2026-12-12) Folder names are capped now: a long feed title is cut, not refused.
                try? workspace.renameFolder(folderID, to: String(Workspace.cleanedName(title).prefix(Workspace.maxNameLength)))
                folders[folderID]?.autoNamed = false
            }
            workspace.notify()
        }
    }

    /// Reconciles the folder's rows with the feed's newest items (see the file header for the rules).
    private func merge(_ feed: ParsedFeed, into folderID: UUID) {
        guard let folderItem = workspace.items[folderID] else { return }
        let selected = workspace.selectedItemIDs
        let feedGUIDs = Set(feed.items.map(\.guid))
        followClosedRows()
        let dismissed = Set(folders[folderID]?.dismissed ?? [])
        var byGUID: [String: LiveFolderItemRecord] = [:]
        for record in itemRecords.values where record.folderID == folderID { byGUID[record.guid] = record }

        var saveItems: [SidebarItem] = []
        var saveRecords: [LiveFolderItemRecord] = []
        var feedRows: [(row: SidebarItem, published: Date?)] = []
        for entry in feed.items {
            if var record = byGUID[entry.guid], let row = workspace.items[record.itemID] {
                let live = row.parentID == folderID
                record.detached = !live
                record.publishedAt = entry.published
                itemRecords[record.itemID] = record
                saveRecords.append(record)
                if live {
                    if row.title != entry.title, row.tab == nil { row.title = entry.title; saveItems.append(row) }
                    feedRows.append((row, entry.published))
                }
                continue
            }
            guard !dismissed.contains(VectorMath.hash(entry.guid)) else { continue }
            let row = SidebarItem(profileID: folderItem.profileID, spaceID: folderItem.spaceID, section: .pinned,
                                  kind: .tab, parentID: folderID, url: entry.url, title: entry.title)
            workspace.addLiveRow(row)
            let record = LiveFolderItemRecord(itemID: row.id, folderID: folderID, guid: entry.guid,
                                              publishedAt: entry.published, isRead: false, detached: false)
            itemRecords[row.id] = record
            saveItems.append(row)
            saveRecords.append(record)
            feedRows.append((row, entry.published))
        }

        // Rows no longer in the feed's newest items.
        var retained: [(row: SidebarItem, published: Date?)] = []
        var doomed: [SidebarItem] = []
        var forgetRecords: [UUID] = []
        for record in Array(itemRecords.values) where record.folderID == folderID && !feedGUIDs.contains(record.guid) {
            guard let row = workspace.items[record.itemID] else {
                itemRecords[record.itemID] = nil
                continue
            }
            if row.parentID != folderID {
                // Taken out by the user: its guid is no longer needed once the feed dropped it.
                itemRecords[record.itemID] = nil
                forgetRecords.append(record.itemID)
                continue
            }
            if record.isRead || selected.contains(record.itemID) {
                retained.append((row, record.publishedAt))
            } else {
                doomed.append(row)
            }
        }
        // More than the cap: the oldest opened rows that left the feed go (never one on screen).
        retained.sort { ($0.published ?? .distantPast) > ($1.published ?? .distantPast) }
        var overflow = feedRows.count + retained.count - LiveFolderPolicy.maxRows
        while overflow > 0, let last = retained.last(where: { !selected.contains($0.row.id) }) {
            retained.removeAll { $0.row === last.row }
            doomed.append(last.row)
            overflow -= 1
        }

        // Order: feed items newest first, then the opened leftovers; anything the user put in by hand goes last.
        let kept = feedRows.map(\.row) + retained.map(\.row)
        let taken = Set((kept + doomed).map(ObjectIdentifier.init))
        let others = workspace.items.values.filter { $0.parentID == folderID && !taken.contains(ObjectIdentifier($0)) }
            .sorted { ($0.sortOrder, $0.createdAt) < ($1.sortOrder, $1.createdAt) }
        var toSave = Dictionary(saveItems.map { (ObjectIdentifier($0), $0) }, uniquingKeysWith: { first, _ in first })
        for (index, row) in (kept + others).enumerated() where row.sortOrder != index {
            row.sortOrder = index
            toSave[ObjectIdentifier(row)] = row
        }
        let doomedIDs = Set(doomed.map(ObjectIdentifier.init))
        workspace.saveLiveRows(toSave.values.filter { !doomedIDs.contains(ObjectIdentifier($0)) })
        workspace.store?.saveLiveFolderItems(saveRecords)
        if !forgetRecords.isEmpty { workspace.store?.deleteLiveFolderItems(forgetRecords) }
        for row in doomed { itemRecords[row.id] = nil }
        workspace.removeLiveRows(doomed)
    }
}
