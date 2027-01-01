//
//  BackupCenter.swift
//  Aere Browser
//
//  (Gap round 2026-12-10, local backups) One backup a day while the app runs, Back Up Now, the restore list, and the
//  launch-time swap of a restore the user chose. See `docs/features/system-2026-12-10.md` section 2.
//
//  Flags: `--backup-root=<dir>` (where backups go; also switches the automatic backup on under tests),
//  `--backup-interval-seconds=N` (the "daily" clock, also switches it on under tests), `--backup-max-bytes=N`.
//  Under the XCTest host / `--ui-testing` nothing runs by itself unless one of the first two is passed; Back Up Now and
//  the restore card work everywhere (the backups then live in the test's own storage folder and go with it).
//

import AppKit
import CryptoKit
import Foundation

extension AereSettings {
    static let backupsAutomaticKey = "aere.backups.automatic"

    /// "Back up automatically" (Settings ▸ General). On by default.
    var backupsAutomatic: Bool { defaults.object(forKey: Self.backupsAutomaticKey) as? Bool ?? true }

    func setBackupsAutomatic(_ on: Bool) {
        guard on != backupsAutomatic else { return }
        defaults.set(on, forKey: Self.backupsAutomaticKey)
        BackupCenter.shared.automaticSettingChanged()
    }
}

@MainActor
final class BackupCenter {
    static let shared = BackupCenter()

    nonisolated struct Options: Equatable, Sendable {
        var storage: BackupFiles.Storage
        var backupsRoot: URL
        /// The "daily" clock: a backup is due when the newest is at least this old.
        var interval: TimeInterval
        var maxBytes: Int64
        /// The timer may start backups by itself.
        var automatic: Bool
        /// Wait after launch before the first check (30 s in the app: nothing competes with launch).
        var launchDelay: TimeInterval
    }

    nonisolated struct Notice: Equatable, Sendable {
        var title: String
        var message: String
    }

    private nonisolated struct PendingRestore: Codable, Sendable {
        var backup: String
        var requested: Date
    }

    nonisolated static func value(of prefix: String, in arguments: [String]) -> String? {
        arguments.first { $0.hasPrefix(prefix) }.map { String($0.dropFirst(prefix.count)) }
    }

    static func options(_ launch: AereLaunchOptions, arguments: [String]) -> Options {
        let isTesting = launch.isUITesting
        // Test-only: the shipped Release app never moves its backups (or reads a pending restore) elsewhere (SC-5).
        let root = value(of: "--backup-root=", in: arguments).flatMap {
            AereBuildIdentity.current.isDev && $0.hasPrefix("/") ? URL(fileURLWithPath: $0, isDirectory: true) : nil
        }
        let interval = value(of: "--backup-interval-seconds=", in: arguments).flatMap(TimeInterval.init).flatMap { $0 > 0 ? $0 : nil }
        let maxBytes = value(of: "--backup-max-bytes=", in: arguments).flatMap(Int64.init).flatMap { $0 > 0 ? $0 : nil }
        let flagged = root != nil || interval != nil
        return Options(storage: .init(pictures: launch.isolatedStorageRoot, protected: launch.protectedRoot),
                       backupsRoot: root ?? launch.protectedRoot.appendingPathComponent("Backups", isDirectory: true),
                       interval: interval ?? 24 * 3600, maxBytes: maxBytes ?? BackupFiles.defaultMaxBytes,
                       automatic: !isTesting || flagged, launchDelay: flagged && isTesting ? 0.1 : 30)
    }

    // MARK: State

    private(set) var options: Options?
    private var configuredStoreID: ObjectIdentifier?
    private var sessionToken = UUID()
    private var timer: Timer?
    /// Changes with every (re)schedule, so an older launch check or timer can't fire after a toggle (#1222).
    private var scheduleToken = UUID()
    private var isChecking = false
    private(set) var isRunning = false { didSet { statusChanged() } }
    private(set) var isClearing = false
    private(set) var lastBackupDate: Date? { didSet { statusChanged() } }
    private(set) var lastFailure: String? { didSet { statusChanged() } }
    /// Backups the timer started (tests read it).
    private(set) var automaticRuns = 0
    private(set) var pendingNotices: [Notice] = []
    /// (Managing things) Deleted, with the Undo still offered, by the id it waits under.
    private var takenOff: [UUID: BackupListing] = [:]
    private let takenOffNames = BackupsTakenOff()
    /// Counts what changes the list, so one read before that isn't shown after it.
    private var listChanges = 0

    /// Forgets everything a session left (tests call it between sessions; the app never does).
    func resetForTests() {
        timer?.invalidate()
        timer = nil
        sessionToken = UUID()
        scheduleToken = UUID()
        isChecking = false
        configuredStoreID = nil
        options = nil
        isRunning = false
        isClearing = false
        lastBackupDate = nil
        lastFailure = nil
        automaticRuns = 0
        pendingNotices = []
        takenOff = [:]
        takenOffNames.removeAll()
    }

    /// "Last backup: …", "Backing up…", "No backups yet" (Settings ▸ General).
    var statusText: String {
        if isRunning { return "Backing up…" }
        if let lastFailure { return "Last backup failed: \(lastFailure)" }
        guard let lastBackupDate else { return "No backups yet" }
        return "Last backup: " + lastBackupDate.formatted(date: .abbreviated, time: .shortened)
    }

    /// `statusText` may read differently: an open Settings window shows it.
    static let statusDidChangeNotification = Notification.Name("AereBackupStatusDidChange")
    private func statusChanged() { NotificationCenter.default.post(name: Self.statusDidChangeNotification, object: self) }

    // MARK: Session

    func sessionDidOpen(app: AereAppController, arguments: [String]) {
        guard let store = app.store else { return }
        let id = ObjectIdentifier(store)
        guard id != configuredStoreID else { return }
        configuredStoreID = id
        sessionToken = UUID()
        timer?.invalidate()
        timer = nil
        isRunning = false
        isClearing = false
        isChecking = false
        lastFailure = nil
        let launch = app.launchOptions
        let resolved = Self.options(launch, arguments: arguments)
        options = resolved
        refreshLastBackup()
        queueNotDeleted()
        presentNotices(in: app)
        clearBackups()
        automaticSettingChanged()
        if !launch.isUITesting { cleanSavedTabs(of: store, in: resolved) }
    }

    func sessionWillClose() {
        timer?.invalidate()
        timer = nil
        sessionToken = UUID()
        scheduleToken = UUID()
        isChecking = false
        configuredStoreID = nil
        options = nil
    }

    /// Starts or stops the daily timer to match Settings and the launch flags.
    func automaticSettingChanged() {
        timer?.invalidate()
        timer = nil
        scheduleToken = UUID()
        guard let options, options.automatic, AereSettings.shared.backupsAutomatic else { return }
        let token = scheduleToken
        DispatchQueue.main.asyncAfter(deadline: .now() + options.launchDelay) { [weak self] in
            guard let self, self.scheduleToken == token else { return }
            self.automaticCheck()
        }
        let period = min(options.interval, 3600)
        timer = Timer.scheduledTimer(withTimeInterval: period, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.scheduleToken == token else { return }
                self.automaticCheck()
            }
        }
    }

    private func automaticCheck(now: Date = Date()) {
        guard let options, options.automatic, AereSettings.shared.backupsAutomatic, !isRunning, !isChecking else { return }
        isChecking = true
        let token = sessionToken
        Task {
            // (One deleted a moment ago counts here: its Undo may still bring it back.)
            let newest = await Task.detached { BackupFiles.newestUsable(BackupFiles.listBackups(in: options.backupsRoot), now: now) }.value
            guard sessionToken == token else { return }
            isChecking = false
            if let newest, now.timeIntervalSince(newest) < options.interval { return }
            automaticRuns += 1
            _ = await performBackup(now: now)
        }
    }

    private func refreshLastBackup() {
        guard let options else { return }
        Task {
            let newest = await Task.detached { BackupFiles.newestUsable(BackupFiles.listBackups(in: options.backupsRoot), now: Date()) }.value
            if lastBackupDate == nil || (newest ?? .distantPast) > (lastBackupDate ?? .distantPast) { lastBackupDate = newest }
        }
    }

    // MARK: Backing up

    private func resolvedOptions() -> Options {
        if let options { return options }
        let launch = AereAppController.shared.launchOptions
        return Self.options(launch, arguments: [])
    }

    /// Back Up Now. One at a time (a second press while one runs is refused, not queued); `now` is injected by tests.
    @discardableResult
    func performBackup(now: Date = Date(), keepFor seconds: TimeInterval? = nil) async -> Result<BackupListing, BackupError> {
        guard !isRunning else { return .failure(.alreadyRunning) }
        guard let store = AereAppController.shared.store else { return .failure(.storeUnavailable) }
        let options = resolvedOptions()
        isRunning = true
        // (#1222) A backup still running when the session is relaunched must not clear the new session's flag or
        // write its failure into the new session's status line.
        let session = sessionToken
        defer {
            if sessionToken == session {
                isRunning = false
                clearBackups()
            }
        }
        let settings = Self.settingsPlist()
        let appVersion = Self.appVersionText()
        let storage = options.storage
        let takenOffNames = takenOffNames

        let prepared: Result<(partial: URL, final: URL), BackupError> = await Task.detached {
            do {
                try FileManager.default.createDirectory(at: options.backupsRoot, withIntermediateDirectories: true)
                let name = BackupFiles.uniqueName(for: now, in: options.backupsRoot)
                let partial = options.backupsRoot.appendingPathComponent(name + ".partial", isDirectory: true)
                try FileManager.default.createDirectory(at: partial, withIntermediateDirectories: true)
                return .success((partial, options.backupsRoot.appendingPathComponent(name, isDirectory: true)))
            } catch {
                return .failure(.copyFailed(error.localizedDescription))
            }
        }.value
        let folders: (partial: URL, final: URL)
        switch prepared {
        case .success(let value): folders = value
        case .failure(let error): return record(.failure(error), session)
        }

        let snapshot = await store.snapshot(to: folders.partial.appendingPathComponent(BackupFiles.databaseName))
        guard case .success(let info) = snapshot else {
            try? FileManager.default.removeItem(at: folders.partial)
            if case .failure(let error) = snapshot { return record(.failure(error), session) }
            return record(.failure(.storeUnavailable), session)
        }
        let finished: Result<BackupListing, BackupError> = await Task.detached {
            do {
                let listing = try BackupFiles.finishBackup(partial: folders.partial, final: folders.final, storage: storage,
                                                           settingsPlist: settings, snapshot: info, appVersion: appVersion, now: now,
                                                           keepUntil: seconds.map { now.addingTimeInterval($0) })
                var protected: Set<String> = [listing.name]
                if let pending = Self.pendingRestoreName(in: options.backupsRoot) { protected.insert(pending) }
                BackupFiles.rotate(in: options.backupsRoot, protected: protected, takenOff: takenOffNames, maxBytes: options.maxBytes, now: now)
                return .success(listing)
            } catch {
                try? FileManager.default.removeItem(at: folders.partial)
                return .failure(error as? BackupError ?? .copyFailed(error.localizedDescription))
            }
        }.value
        return record(finished, session)
    }

    private func record(_ result: Result<BackupListing, BackupError>, _ session: UUID) -> Result<BackupListing, BackupError> {
        guard sessionToken == session else { return result }
        switch result {
        case .success(let listing):
            lastFailure = nil
            listChanges += 1
            lastBackupDate = max(lastBackupDate ?? .distantPast, listing.created)
        case .failure(let error):
            lastFailure = error.errorDescription
        }
        return result
    }

    // MARK: Clear History

    /// The person clears history: `clearing` does it in Aere, then the backups lose it too, in the background. Noted first, so that
    /// they do also when Aere quits in the middle of it.
    func clearHistory(_ pages: HistoryClearing.Pages, of profileIDs: [UUID], _ clearing: () async -> Void) async {
        let session = sessionToken, noted = profileIDs.map { HistoryClearing(profileID: $0, pages: pages) }
        if options != nil { toClear += noted }
        clearingsUnderWay += 1
        await clearing()
        clearingsUnderWay -= 1
        guard sessionToken == session else { return }
        // A backup that began meanwhile may hold it.
        let now = Date()
        toClear = toClear.map { owed in
            guard noted.contains(owed) else { return owed }
            var owed = owed
            owed.date = now
            return owed
        }
        clearBackups()
    }
    private var clearingsUnderWay = 0

    /// What the backups still have to lose. Kept until it is done, for the next start when Aere quits first.
    private(set) var toClear: [HistoryClearing] {
        get { AereSettings.shared.defaults.data(forKey: Self.toClearKey).flatMap { try? JSONDecoder().decode([HistoryClearing].self, from: $0) } ?? [] }
        set { AereSettings.shared.defaults.set(newValue.isEmpty ? nil : try? JSONEncoder().encode(newValue), forKey: Self.toClearKey) }
    }
    static let toClearKey = "aere.backups.toClear"

    /// Not while a backup is written: that one may hold what was cleared, and isn't in the folder yet. Its end calls this again.
    private func clearBackups() {
        guard let options, !isRunning, !isClearing, clearingsUnderWay == 0, !toClear.isEmpty else { return }
        isClearing = true
        let session = sessionToken, takenOffNames = takenOffNames
        Task {
            var tried: [HistoryClearing] = []
            while !isRunning, clearingsUnderWay == 0, let next = toClear.first(where: { !tried.contains($0) }) {
                let isDone = await Task.detached(priority: .utility) {
                    BackupFiles.clear(next, inAllUnder: options.backupsRoot, takenOff: takenOffNames)
                }.value
                guard sessionToken == session else { return }
                tried.append(next)
                if isDone { toClear.removeAll { $0 == next } }
            }
            isClearing = false
            listChanges += 1
            showList()
        }
    }

    // MARK: Tabs saved before

    /// (2026-12-26) What tabs saved of sent forms before Aere left it out: gone from the database, then from the backups. Some
    /// time after the start, which has enough to do; the next one goes on when it didn't get done.
    private func cleanSavedTabs(of store: AereStore, in options: Options) {
        let session = sessionToken, takenOffNames = takenOffNames, defaults = AereSettings.shared.defaults
        Task {
            try? await Task.sleep(for: .seconds(options.launchDelay / 3))
            guard sessionToken == session, let found = await store.cleanSavedTabs(build: Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "?") else { return }
            // (An older Aere wrote it, and may have made backups.)
            if found { defaults.removeObject(forKey: Self.savedTabsCleanKey) }
            guard !defaults.bool(forKey: Self.savedTabsCleanKey) else { return }
            while sessionToken == session, isRunning || isClearing || clearingsUnderWay > 0 { try? await Task.sleep(for: .seconds(1)) }
            guard sessionToken == session else { return }
            isClearing = true
            let isDone = await Task.detached(priority: .utility) {
                BackupFiles.cleanSavedTabs(inAllUnder: options.backupsRoot, takenOff: takenOffNames)
            }.value
            guard sessionToken == session else { return }
            isClearing = false
            if isDone { defaults.set(true, forKey: Self.savedTabsCleanKey) }
            listChanges += 1
            showList()
            clearBackups()
        }
    }
    private static let savedTabsCleanKey = "aere.backups.savedTabsClean"

    /// Which settings go into a backup and come back with one. Not the backups' own, which a restore must not undo, nor (2026-12-29) this
    /// Mac's paired Macs and iPhones: they are as they are now. Nor (2026-12-31) standing project rules or agent permission modes: a
    /// restore must not bring back a revoked rule or an old usual mode.
    static func isBackedUp(_ key: String) -> Bool {
        key.hasPrefix("aere.") && !key.hasPrefix("aere.backups.") && key != RemoteHost.sharingKey && key != RemoteHost.devicesKey
            && key != ProjectCoordinator.allowedKey && key != ProjectCoordinator.phoneScopedAllowedKey
            && key != AgentPanePermissionDefault.key && !key.hasPrefix(AgentPanePermissionDefault.usualKeyPrefix)
    }

    /// The Settings export: this launch's `aere.*` defaults (`isBackedUp`).
    static func settingsPlist() -> Data? {
        let defaults = AereSettings.shared.defaults
        var values: [String: Any] = [:]
        for (key, value) in defaults.dictionaryRepresentation()
        where isBackedUp(key) && PropertyListSerialization.propertyList(value, isValidFor: .xml) {
            values[key] = value
        }
        return try? PropertyListSerialization.data(fromPropertyList: values, format: .xml, options: 0)
    }

    static func appVersionText() -> String {
        let info = Bundle.main.infoDictionary
        let version = (info?["CFBundleShortVersionString"] as? String) ?? "?"
        let build = (info?["CFBundleVersion"] as? String) ?? "?"
        return "\(version) (\(build))"
    }

    // MARK: Restoring

    nonisolated static func pendingRestoreName(in backupsRoot: URL) -> String? {
        guard let data = try? Data(contentsOf: backupsRoot.appendingPathComponent(BackupFiles.pendingMarkerName)),
              let pending = try? JSONDecoder().decode(PendingRestore.self, from: data) else { return nil }
        return pending.backup
    }

    /// Checks `listing` completely (manifest, sizes, SHA-256) and, if it is sound, records that the next launch swaps
    /// it in. Never touches the current data. A backup that fails the check is refused here with the reason.
    func requestRestore(of listing: BackupListing) async -> Result<Void, BackupError> {
        let options = resolvedOptions()
        let takenOffNames = takenOffNames
        let result: Result<Void, BackupError> = await Task.detached {
            do {
                guard BackupFiles.isBackupFolderName(listing.name), !takenOffNames.contains(listing.name),
                      FileManager.default.fileExists(atPath: listing.url.path) else { return .failure(.notFound(listing.name)) }
                // (Again: history may have been cleared from it between the two halves of the check.)
                do { try BackupFiles.verify(listing.url) } catch { try BackupFiles.verify(listing.url) }
                guard !takenOffNames.contains(listing.name) else { return .failure(.notFound(listing.name)) }
                let marker = PendingRestore(backup: listing.name, requested: Date())
                try FileManager.default.createDirectory(at: options.backupsRoot, withIntermediateDirectories: true)
                try JSONEncoder().encode(marker).write(to: options.backupsRoot.appendingPathComponent(BackupFiles.pendingMarkerName),
                                                       options: .atomic)
                return .success(())
            } catch {
                return .failure(error as? BackupError ?? .restoreFailed(error.localizedDescription))
            }
        }.value
        return result
    }

    /// Before the database opens: swaps in the backup the user chose (if any) and leaves a notice for the first window.
    static func applyPendingRestore(_ launch: AereLaunchOptions, arguments: [String]) {
        let options = Self.options(launch, arguments: arguments)
        let marker = options.backupsRoot.appendingPathComponent(BackupFiles.pendingMarkerName)
        guard let data = try? Data(contentsOf: marker) else { return }
        // (#1215) The request is consumed first: a restore that crashes must not be retried on every launch.
        try? FileManager.default.removeItem(at: marker)
        let center = BackupCenter.shared
        guard let pending = try? JSONDecoder().decode(PendingRestore.self, from: data),
              BackupFiles.isBackupFolderName(pending.backup) else {
            center.queue(Notice(title: "Backup not restored",
                                message: "The restore request was damaged, so nothing was changed."))
            return
        }
        let folder = options.backupsRoot.appendingPathComponent(pending.backup, isDirectory: true)
        guard FileManager.default.fileExists(atPath: folder.path) else {
            center.queue(Notice(title: "Backup not restored",
                                message: (BackupError.notFound(pending.backup).errorDescription ?? "") + " Nothing was changed."))
            return
        }
        // Cleared just before Aere quit: it must not come back with this one.
        do {
            for clearing in center.toClear { try BackupFiles.clear(clearing, in: folder, takenOff: center.takenOffNames, compressing: false) }
        } catch where !(error is BackupError) {
            center.queue(Notice(title: "Backup not restored", message: "The history you cleared couldn’t be taken out of it. Nothing was changed."))
            return
        } catch {}  // damaged: the restore says so
        // (Sync) iCloud must not undo the restore, also when Aere ends in the middle of it.
        AereSettings.shared.defaults.set(true, forKey: SyncCenter.restoredKey)
        do {
            let outcome = try BackupFiles.restore(backup: folder, storage: options.storage, backupsRoot: options.backupsRoot, now: Date())
            applySettings(from: folder, replacedFolder: outcome.replacedFolder, manifest: outcome.manifest)
            // (Again: the settings started over.)
            AereSettings.shared.defaults.set(true, forKey: SyncCenter.restoredKey)
            let when = outcome.manifest.created.formatted(date: .abbreviated, time: .shortened)
            center.queue(Notice(title: "Backup restored",
                                message: "Your data from \(when) is back. What you had before is in “\(outcome.replacedFolder.lastPathComponent)”, next to your backups."))
        } catch {
            AereSettings.shared.defaults.removeObject(forKey: SyncCenter.restoredKey)
            let why = (error as? BackupError)?.errorDescription ?? error.localizedDescription
            center.queue(Notice(title: "Backup not restored", message: why + (why.contains("not changed") ? "" : " Your current data was not changed.")))
        }
    }

    /// Puts the backup's `aere.*` settings back (the current ones are written to the Replaced folder first).
    /// (Security audit 2026-12-12, DA-3) Only a `settings.plist` the verified manifest lists, with its size and SHA-256:
    /// a file dropped into the folder after the backup was made (not covered by the checksums) is never applied.
    private static func applySettings(from backup: URL, replacedFolder: URL, manifest: BackupManifest) {
        let defaults = AereSettings.shared.defaults
        if let current = settingsPlist() { try? current.write(to: replacedFolder.appendingPathComponent(BackupFiles.settingsName)) }
        guard let entry = manifest.files.first(where: { $0.path == BackupFiles.settingsName }),
              let data = try? Data(contentsOf: backup.appendingPathComponent(BackupFiles.settingsName)),
              Int64(data.count) == entry.size,
              SHA256.hash(data: data).map({ String(format: "%02x", $0) }).joined() == entry.sha256,
              let stored = (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any] else { return }
        for key in defaults.dictionaryRepresentation().keys where isBackedUp(key) { defaults.removeObject(forKey: key) }
        for (key, value) in stored where isBackedUp(key) { defaults.set(value, forKey: key) }
        AereSettings.reload(for: AereLaunchOptions.current)
    }

    private func queue(_ notice: Notice) {
        pendingNotices.append(notice)
    }

    // MARK: Cards

    /// The first window shows what a launch-time restore did (or refused), one card per notice.
    func presentNotices(in app: AereAppController, attempt: Int = 0) {
        guard !pendingNotices.isEmpty else { return }
        guard let controller = app.currentBrowser, controller.window != nil else {
            guard attempt < 50 else { return }
            // (#1223) The app calls `workspaceDidOpen` before the launch's first window exists (it is made in the same
            // turn): try again on the next turn first, then every 0.2 s.
            DispatchQueue.main.asyncAfter(deadline: .now() + (attempt == 0 ? 0 : 0.2)) { [weak self, weak app] in
                guard let self, let app else { return }
                self.presentNotices(in: app, attempt: attempt + 1)
            }
            return
        }
        let notice = pendingNotices.removeFirst()
        showNotice(notice, in: controller) { [weak self, weak app] in
            guard let self, let app else { return }
            self.presentNotices(in: app)
        }
    }

    func showNotice(_ notice: Notice, in controller: BrowserWindowController, then next: (() -> Void)? = nil) {
        let card = BackupNoticeCard(title: notice.title, message: notice.message)
        card.onDone = { [weak controller] in
            controller?.dismissOverlay()
            next?()
        }
        controller.presentCard(card, .centered)
    }

    /// The Restore… list in the front window (nothing in incognito: it has no backups).
    @discardableResult
    func presentRestoreCard(in front: BrowserWindowController? = nil) async -> BackupRestoreCard? {
        guard let controller = front ?? AereAppController.shared.currentBrowser, !controller.isIncognito else { return nil }
        let options = resolvedOptions()
        let listings = await listed(in: options.backupsRoot)
        guard controller.window != nil else { return nil }
        let card = BackupRestoreCard(listings: listings)
        card.onRestore = { [weak self, weak card, weak controller] listing in
            guard let self, let card else { return }
            card.setBusy(true)
            card.setStatus("Checking this backup…")
            Task {
                switch await self.requestRestore(of: listing) {
                case .success:
                    card.setBusy(false)
                    guard let controller else { return }
                    controller.dismissOverlay()
                    self.showNotice(Notice(title: "Restore scheduled",
                                           message: "Quit and reopen Aere to finish. Your current data is kept for 30 days."),
                                    in: controller)
                case .failure(let error):
                    card.setBusy(false)
                    card.setStatus((error.errorDescription ?? "This backup can't be restored.") + " Nothing was changed.")
                }
            }
        }
        card.onShowInFinder = { listing in
            guard !AereBuildIdentity.isTestProcess else { return }
            NSWorkspace.shared.activateFileViewerSelecting([listing.url])
        }
        card.onDelete = { [weak self, weak controller] listing in
            guard let controller else { return }
            self?.delete(listing, in: controller)
        }
        controller.presentCard(card, .centered)
        return card
    }

    // MARK: Deleting (Managing things)

    /// Moves a folder to the Trash. (Tests put their own in: never the person's Trash.)
    var moveToTrash: (URL) throws -> Void = { url in
        guard !AereBuildIdentity.isTestProcess else { throw CocoaError(.featureUnsupported) }
        try FileManager.default.trashItem(at: url, resultingItemURL: nil)
    }

    /// Off the list at once, with Undo; to the Trash when the Undo is over. One that waits to be swapped in at the next start
    /// stays.
    private func delete(_ listing: BackupListing, in controller: BrowserWindowController) {
        do {
            guard let id = try takeOff(listing, until: controller.workspace.deletions, in: controller.window) else { return showList() }
            controller.showUndoToast("Moved the backup of \(Self.when(listing)) to the Trash") { [weak self, weak controller] in
                guard let self, controller?.workspace.deletions.cancel(id) == true else { return false }
                return self.putBack(id)
            }
        } catch {
            tell("This backup wasn’t deleted: \(error.localizedDescription)", in: controller)
        }
        showList()
    }

    /// Takes a backup off the list and answers what `putBack` knows it by; nil: it is off already. Its folder stays where it is
    /// until the Undo in `deletions` is over. (Aere may not be let back into the Trash, so what is there can't be brought back.)
    func takeOff(_ listing: BackupListing, until deletions: ItemDeletions, in window: NSWindow?) throws -> UUID? {
        guard !isWaitingToRestore(listing) else { throw BackupError.waitingToRestore }
        guard takenOffNames.insert(listing.name) else { return nil }
        guard FileManager.default.fileExists(atPath: listing.url.path) else {
            takenOffNames.remove(listing.name)
            throw BackupError.notFound(listing.name)
        }
        let id = UUID()
        takenOff[id] = listing
        listChanges += 1
        deletions.begin([id], in: window) { [weak self, weak window] _ in self?.letGo(id, in: window) }
        return id
    }

    /// Undo. False: it isn't there any more.
    func putBack(_ id: UUID) -> Bool {
        guard let listing = takenOff.removeValue(forKey: id) else { return false }
        takenOffNames.remove(listing.name)
        listChanges += 1
        showList()
        return FileManager.default.fileExists(atPath: listing.url.path)
    }

    /// The Undo is over. A backup that can't be moved is listed again, and the person is told: in a window, or at the next start
    /// when Aere is quitting.
    private func letGo(_ id: UUID, in window: NSWindow?) {
        guard let listing = takenOff.removeValue(forKey: id) else { return }
        defer {
            takenOffNames.remove(listing.name)
            listChanges += 1
        }
        guard FileManager.default.fileExists(atPath: listing.url.path) else { return }
        do {
            // (It may have been picked to be restored in another window.)
            guard !isWaitingToRestore(listing) else { throw BackupError.waitingToRestore }
            try moveToTrash(listing.url)
        } catch {
            let when = Self.when(listing), session = sessionToken
            notDeleted.append(when)
            // On the next turn, which there is none of when Aere quits.
            Task { @MainActor [weak window] in
                guard self.sessionToken == session else { return }
                self.showList()
                let app = AereAppController.shared
                guard let front = app.browserControllers.first(where: { $0.window != nil && $0.window === window }) ?? app.currentBrowser else { return }
                self.notDeleted.removeAll { $0 == when }
                self.tell("The backup of \(when) wasn’t deleted: \(error.localizedDescription)", in: front)
            }
        }
    }

    /// Backups that couldn't be moved to the Trash and nobody was told about yet (by date, as the list has them).
    private(set) var notDeleted: [String] {
        get { AereSettings.shared.defaults.stringArray(forKey: Self.notDeletedKey) ?? [] }
        set { AereSettings.shared.defaults.set(newValue.isEmpty ? nil : newValue, forKey: Self.notDeletedKey) }
    }
    /// (`aere.backups.` settings are in no backup, and restoring one leaves them.)
    static let notDeletedKey = "aere.backups.notDeleted"

    private func queueNotDeleted() {
        for when in notDeleted {
            queue(Notice(title: "Backup not deleted",
                         message: "The backup of \(when) couldn’t be moved to the Trash when Aere quit. It is still in the list of backups."))
        }
        notDeleted = []
    }

    private static func when(_ listing: BackupListing) -> String { listing.created.formatted(date: .abbreviated, time: .shortened) }

    private func isWaitingToRestore(_ listing: BackupListing) -> Bool {
        Self.pendingRestoreName(in: listing.url.deletingLastPathComponent()) == listing.name
    }

    /// On the open list, or at the top of the page.
    private func tell(_ text: String, in controller: BrowserWindowController) {
        if let card = controller.rootView.overlay?.card as? BackupRestoreCard {
            card.setStatus(text)
        } else {
            controller.rootView.pageNotice.show(text, kind: .problem)
        }
    }

    // MARK: The list

    /// What is in the folder now, without what was deleted a moment ago.
    func listed(in root: URL) async -> [BackupListing] {
        while true {
            let before = listChanges
            let listings = await Task.detached { BackupFiles.listBackups(in: root) }.value
            if listChanges == before { return listings.filter { !takenOffNames.contains($0.name) } }
        }
    }

    /// The open lists and "Last backup: …" follow: what was taken off at once, the rest when the folder was read.
    private func showList() {
        let cards = AereAppController.shared.browserControllers.compactMap { $0.rootView.overlay?.card as? BackupRestoreCard }
        for card in cards where card.listings.contains(where: { takenOffNames.contains($0.name) }) {
            card.reload(card.listings.filter { !takenOffNames.contains($0.name) })
        }
        guard let options else { return }
        let session = sessionToken
        Task {
            let listings = await listed(in: options.backupsRoot)
            guard sessionToken == session else { return }
            lastBackupDate = BackupFiles.newestUsable(listings, now: Date())
            for card in cards where card.listings != listings { card.reload(listings) }
        }
    }
}
