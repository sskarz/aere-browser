//
//  ArtifactDeletion.swift
//  Aere Browser
//
//  (Agent experience PR C) Deleting an artifact, with 8 s to undo (the same shape as deleting a project or a thread,
//  `ProjectDeletion`). Until then it is only hidden, in memory: it leaves every list, and views showing it say it was
//  deleted. Undo shows it again. After 8 s, when the window it was deleted in closes, or at quit it goes for good, files
//  included. If Aere crashes meanwhile nothing was deleted: the artifact is back at the next launch.
//

import AppKit

@MainActor
enum ArtifactDeletion {
    struct Pending {
        weak var window: NSWindow?
        var timer: DispatchWorkItem
    }

    private(set) static var pending: [UUID: Pending] = [:]

    /// "Delete a4 and its 3 versions?"
    static func question(_ artifact: AereArtifact) -> String {
        let count = AereArtifacts.versions(of: artifact.id).count
        return count > 1 ? "Delete \(artifact.handle) and its \(count) versions?" : "Delete \(artifact.handle) · \(artifact.title)?"
    }

    static func begin(_ id: UUID, in window: NSWindow?) {
        guard AereArtifacts.artifact(id) != nil, pending[id] == nil else { return }
        AereArtifacts.hidden.insert(id)
        let work = DispatchWorkItem { MainActor.assumeIsolated { finish(id) } }
        pending[id] = Pending(window: window, timer: work)
        DispatchQueue.main.asyncAfter(deadline: .now() + ItemUndo.seconds, execute: work)
        afterChange(id)
    }

    @discardableResult
    static func undo(_ id: UUID) -> Bool {
        guard let entry = pending.removeValue(forKey: id) else { return false }
        entry.timer.cancel()
        AereArtifacts.hidden.remove(id)
        afterChange(id)
        return true
    }

    /// Makes the delete final (8 s passed, its window closed, Aere quits).
    static func finish(_ id: UUID) {
        guard let entry = pending.removeValue(forKey: id) else { return }
        entry.timer.cancel()
        AereArtifacts.delete(id)
    }

    /// Every pending delete started in `window` (it closes).
    static func finishAll(in window: NSWindow) {
        for (id, entry) in pending where entry.window === window || entry.window == nil { finish(id) }
    }

    /// Every pending delete (Aere quits). The files go now: a background task wouldn't get to run.
    static func finishAllForQuit() {
        let storage = AereArtifacts.storage
        for id in Array(pending.keys) {
            finish(id)
            ArtifactFiles.remove(id, storage: storage)
        }
    }

    static func resetForTests() {
        for (id, entry) in pending {
            entry.timer.cancel()
            AereArtifacts.hidden.remove(id)
        }
        pending = [:]
        ItemUndo.seconds = ItemUndo.standardSeconds
    }

    private static func afterChange(_ id: UUID) {
        NotificationCenter.default.post(name: AereArtifacts.changed, object: id)
        ProjectSpaces.changed()
    }
}
