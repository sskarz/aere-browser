//
//  ItemDeletions.swift
//  Aere Browser
//
//  (Managing things) Deleting a note or a Sketchbook is instant and can be undone for `ItemUndo.seconds`:
//
//  1. `Workspace.delete(_:)` moves its row to the archive. Its text, drawing and pictures stay where they are, so nothing
//     has to be copied and Undo gives back the same item, in its place.
//  2. It waits here until the time is up, its window closes or Aere quits. Meanwhile it is in no list (the Library, Tabs
//     put away, the note search).
//  3. `finish`: its archive row, its text or drawing and its picture folder are deleted.
//
//  A crash in between leaves it in Tabs put away, where it can be restored or deleted again: nothing is lost, and nothing
//  is left that can't be seen.
//
//  Undo is `cancel`, then `Workspace.restoreDeleted`.
//

import AppKit

@MainActor
final class ItemDeletions {
    private struct Pending {
        let kind: SidebarItemKind
        let profileID: UUID
        weak var window: NSWindow?
        let timer: Timer
    }

    private unowned let workspace: Workspace
    private var pending: [UUID: Pending] = [:]

    init(workspace: Workspace) { self.workspace = workspace }

    func isPending(_ id: UUID) -> Bool { pending[id] != nil }

    /// The note or Sketchbook `id`, in the archive already, is deleted for good when its Undo is over.
    func begin(_ id: UUID, kind: SidebarItemKind, profileID: UUID, in window: NSWindow?) {
        guard kind == .note || kind == .easel, !isPending(id) else { return }
        let timer = Timer(timeInterval: ItemUndo.seconds, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.finish(id) }
        }
        RunLoop.main.add(timer, forMode: .common)  // it goes on while a menu is open
        pending[id] = Pending(kind: kind, profileID: profileID, window: window, timer: timer)
    }

    /// It stays. False: it wasn't waiting (any more).
    @discardableResult
    func cancel(_ id: UUID) -> Bool {
        guard let entry = pending.removeValue(forKey: id) else { return false }
        entry.timer.invalidate()
        return true
    }

    func finish(_ id: UUID) {
        guard let entry = pending[id] else { return }
        cancel(id)
        workspace.store?.deleteArchivedItem(id)
        if entry.kind == .easel { workspace.easelImages?.removeEasel(profileID: entry.profileID, easelID: id) }
    }

    /// `window` closes, and the Undo it offered with it.
    func finishAll(in window: NSWindow) {
        for (id, entry) in pending where entry.window == nil || entry.window === window { finish(id) }
    }

    /// Aere quits (or a private window ends): waits for the pictures, the store writes what it has before it closes.
    func finishAll() {
        guard !pending.isEmpty else { return }
        pending.keys.forEach(finish)
        workspace.easelImages?.drain()
    }
}
