//
//  ExtensionRegistry.swift
//  Aere Browser
//
//  (M6, F4.4) Which web extensions each profile has, whether they are on, and what the user allowed them —
//  the Workspace-owned model behind the `extensions` table (schema v6). Every change calls `onChange`, which
//  ExtensionManager turns into WebKit work (load / unload contexts, delete the unpacked files).
//

import Foundation

@MainActor
final class ExtensionRegistry {
    enum Change {
        case added(ExtensionRecord)
        case updated(ExtensionRecord)
        case removed(ExtensionRecord)
        /// (Separate profiles) After the profile's records were removed: its controller can go.
        case profileRemoved(UUID)
    }

    private(set) var records: [ExtensionRecord]
    private let store: AereStore?
    var onChange: ((Change) -> Void)?

    init(records: [ExtensionRecord], store: AereStore?) {
        self.records = records
        self.store = store
    }

    func record(_ id: UUID) -> ExtensionRecord? {
        records.first { $0.id == id }
    }

    func records(for profileID: UUID) -> [ExtensionRecord] {
        records.filter { $0.profileID == profileID }
    }

    func add(_ record: ExtensionRecord) {
        records.append(record)
        store?.saveExtension(record)
        onChange?(.added(record))
    }

    func setEnabled(_ id: UUID, _ enabled: Bool) {
        guard var record = record(id), record.isEnabled != enabled else { return }
        record.isEnabled = enabled
        update(record)
    }

    /// (M9) "Allow in Private Windows".
    func setAllowsPrivate(_ id: UUID, _ allowed: Bool) {
        guard var record = record(id), record.allowsPrivate != allowed else { return }
        record.allowsPrivate = allowed
        update(record)
    }

    /// Stores the user's answers (replacing earlier ones).
    func setPermissions(_ id: UUID, granted: [String], denied: [String], grantedPatterns: [String],
                        deniedPatterns: [String]) {
        guard var record = record(id) else { return }
        record.grantedPermissions = granted.sorted()
        record.deniedPermissions = denied.sorted()
        record.grantedMatchPatterns = grantedPatterns.sorted()
        record.deniedMatchPatterns = deniedPatterns.sorted()
        update(record)
    }

    /// Updates version and manifest metadata after an in-place extension upgrade (preserving `id` and `directory`).
    func updateInstalledVersion(_ id: UUID, name: String, version: String,
                                updateURL: String? = nil, sidePanelPath: String? = nil) {
        guard var record = record(id) else { return }
        record.name = name
        record.version = version
        record.updateURL = updateURL
        record.sidePanelPath = sidePanelPath
        update(record)
    }

    /// Updates persisted store/update/side-panel metadata (schema v20).
    func updateMetadata(_ id: UUID, name: String? = nil, version: String? = nil,
                        crxID: String?? = nil, sourceStore: String?? = nil,
                        updateURL: String?? = nil, sidePanelPath: String?? = nil) {
        guard var record = record(id) else { return }
        if let name { record.name = name }
        if let version { record.version = version }
        if let crxID { record.crxID = crxID }
        if let sourceStore { record.sourceStore = sourceStore }
        if let updateURL { record.updateURL = updateURL }
        if let sidePanelPath { record.sidePanelPath = sidePanelPath }
        update(record)
    }

    func remove(_ id: UUID) {
        guard let record = record(id) else { return }
        records.removeAll { $0.id == id }
        store?.deleteExtension(id)
        onChange?(.removed(record))
    }

    /// The profile's rows go with it (ON DELETE CASCADE); the runtime still has to unload and delete files.
    func profileWasDeleted(_ id: UUID) {
        let doomed = records(for: id)
        records.removeAll { $0.profileID == id }
        doomed.forEach { onChange?(.removed($0)) }
        onChange?(.profileRemoved(id))
    }

    private func update(_ record: ExtensionRecord) {
        guard let index = records.firstIndex(where: { $0.id == record.id }) else { return }
        records[index] = record
        store?.saveExtension(record)
        onChange?(.updated(record))
    }
}
