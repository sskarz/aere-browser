//
//  SyncMacShelf.swift
//  Aere Browser
//
//  (Sync, docs/features/sync-design.md) The Reading List, highlights and notes of this Mac for `SyncCenter`. They are in the
//  database, not in memory, so this keeps them as they were read last and reads them again after something changed. In
//  between nothing is said about them and nothing of them is changed here (`SyncLedger.unread`): what the person just wrote
//  can neither be taken for deleted nor be written over.
//

import Foundation
import os

final class SyncMacShelf {
    private let workspace: Workspace
    private let store: AereStore
    private var things: [String: SyncEntity] = [:]
    /// `AereStore.shelfRevision` as it was read. Nil: never.
    private var readRevision: Int?
    private var reading: Task<Void, Never>?

    init(workspace: Workspace, store: AereStore) {
        self.workspace = workspace
        self.store = store
    }

    /// `entities` is how things are.
    var isCurrent: Bool { readRevision == store.shelfRevision }

    /// Reads until nothing changed meanwhile, or it can't be read.
    func read() async {
        while let reading {
            await reading.value
            if isCurrent { return }
        }
        guard !isCurrent else { return }
        let task = Task {
            // (Here, not below: whoever waited for it and comes back first would wait for one that is over.)
            defer { reading = nil }
            var isAgain = false
            while !isCurrent {
                // (Something is being saved again and again: not as fast as the database can be read.)
                if isAgain { try? await Task.sleep(for: .milliseconds(250)) }
                isAgain = true
                let revision = store.shelfRevision
                guard let all = await store.shelf() else { return }
                things = Dictionary(all.map { ($0.kind.recordName($0.id), $0) }, uniquingKeysWith: { _, b in b })
                readRevision = revision
            }
        }
        reading = task
        await task.value
    }

    /// Of the profiles people see: never the Agent profile's.
    var entities: [SyncEntity] {
        let profiles = Set(workspace.visibleProfiles.map(\.id.uuidString))
        return things.values.filter { $0["profile"].map(profiles.contains) == true }
    }

    // MARK: What couldn't be written down

    /// Something that came in isn't in the database.
    var hasFailures: Bool { !store.shelfFailures.withLock { $0.names }.isEmpty }

    /// What that was, and how it still is here. (Only once it was read again.)
    func takeFailures() -> [(kind: SyncKind, id: String, stillAs: SyncEntity?)] {
        guard isCurrent else { return [] }
        let names = store.shelfFailures.withLock { failures in
            defer { failures.names = [] }
            return failures.names
        }
        return names.sorted().compactMap { name in SyncKind.parse(name).map { ($0.kind, $0.id, things[name]) } }
    }

    /// The other versions of notes, once more.
    func keepAgain() {
        let notes = store.shelfFailures.withLock { failures in
            defer { failures.notes = [] }
            return failures.notes
        }
        if !notes.isEmpty { keep(notes) }
    }

    // MARK: What came in

    func apply(_ plan: SyncPlan) {
        guard plan.puts.contains(where: { SyncShelf.kinds.contains($0.kind) }) || plan.removals.contains(where: { SyncShelf.kinds.contains($0.kind) }) else { return }
        var hasPages = false, marks: [HighlightRecord] = []
        // The others never saw a note that got too long for them: what they do to the short one they know doesn't take it away.
        for name in plan.puts.lazy.filter({ $0.kind == .note }).map({ $0.kind.recordName($0.id) }) + plan.removals.lazy.filter({ $0.kind == .note }).map({ $0.kind.recordName($0.id) }) {
            if let own = things[name], own.isSilent, let id = UUID(uuidString: own.id) { store.keepCopy(ofNote: id) }
        }
        for removal in plan.removals {
            guard let id = UUID(uuidString: removal.id) else { continue }
            switch removal.kind {
            case .page:
                store.deleteSyncedPage(id)
                if let profile = things[removal.kind.recordName(removal.id)]?["profile"].flatMap(UUID.init(uuidString:)) { ReadingList.wasRemovedElsewhere(id, profileID: profile) }
                hasPages = true
            case .mark:
                store.deleteSyncedHighlight(id)
                HighlightsController.shared.wasRemovedElsewhere(id)
            case .note:
                workspace.syncRemoveNote(id)
                store.deleteSyncedNote(id)
            default: continue
            }
            things[removal.kind.recordName(removal.id)] = nil
        }
        for put in plan.puts {
            var kept: SyncEntity?
            switch put.kind {
            case .page:
                guard let page = ShelfPage(put), hasProfile(page.profile) else { continue }
                let record = ReadingListRecord(page)
                store.saveSyncedPage(record)
                kept = ShelfPage(record)?.entity
                hasPages = true
            case .mark:
                guard let mark = ShelfMark(put), hasProfile(mark.profile), let record = HighlightRecord(mark) else { continue }
                store.saveSyncedHighlight(record)
                marks.append(record)
                kept = ShelfMark(record)?.entity
            case .note:
                guard let note = ShelfNote(put), hasProfile(note.profile) else { continue }
                store.saveSyncedNote(note)
                workspace.syncPutNote(note)
                kept = note.entity
            default: continue
            }
            if let kept { things[put.kind.recordName(put.id)] = kept }
        }
        if !marks.isEmpty { HighlightsController.shared.cameFromElsewhere(marks) }
        if hasPages { ReadingList.listsDidChange() }
        workspace.syncNotesDidChange(plan.puts.contains { $0.kind == .note } || plan.removals.contains { $0.kind == .note })
    }

    /// The other version of a note that was changed on two devices at once: a note of its own.
    func keep(_ spared: [ShelfNote]) {
        for var note in spared {
            if !hasProfile(note.profile) {
                guard let profile = workspace.visibleProfiles.first else { continue }
                note.profile = profile.id
            }
            store.saveSyncedNote(note, isNew: true)
        }
        workspace.syncNotesDidChange(!spared.isEmpty)
    }

    private func hasProfile(_ id: UUID) -> Bool { workspace.visibleProfiles.contains { $0.id == id } }
}

// MARK: - The database's records and the shared ones

nonisolated extension ShelfPage {
    init?(_ record: ReadingListRecord) {
        guard let url = record.pageURL else { return nil }
        self.init(id: record.id, profile: record.profileID, url: url, title: record.title, excerpt: record.excerpt, added: record.addedAt, read: record.readAt)
    }
}

nonisolated extension ReadingListRecord {
    init(_ page: ShelfPage) {
        self.init(id: page.id, profileID: page.profile, url: page.url.absoluteString, title: page.title, excerpt: page.excerpt, addedAt: page.added, readAt: page.read)
    }
}

nonisolated extension ShelfMark {
    init?(_ record: HighlightRecord) {
        guard let url = record.pageURL else { return nil }
        self.init(id: record.id, profile: record.profileID, url: url, title: record.pageTitle, text: record.text, before: record.prefix, after: record.suffix,
                  color: record.color.rawValue, note: record.note, made: record.createdAt)
    }
}

nonisolated extension HighlightRecord {
    /// Nil: nothing can be marked on such a page.
    init?(_ mark: ShelfMark) {
        guard let key = HighlightPageKey.key(for: mark.url) else { return nil }
        self.init(id: mark.id, profileID: mark.profile, pageKey: key, url: mark.url.absoluteString, pageTitle: mark.title, text: mark.text, prefix: mark.before, suffix: mark.after,
                  color: HighlightColor.parse(mark.color), note: mark.note, createdAt: mark.made)
    }
}
