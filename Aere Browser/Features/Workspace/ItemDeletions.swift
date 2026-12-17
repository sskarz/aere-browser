//
//  ItemDeletions.swift
//  Aere Browser
//
//  (Managing things) What is deleted at once, can be undone for `ItemUndo.seconds`, and only then goes for good: a note, a
//  Sketchbook, a tab put away, a capture, a Reading List page, a download's file.
//
//  1. It leaves every list right away (whoever lists such things asks `isPending`). What it is made of stays where it is, so
//     nothing has to be copied and Undo gives back the same item, in its place. (A note or a Sketchbook deleted in the sidebar
//     is moved to the archive first, `Workspace.delete(_:)`.)
//  2. It waits here until the time is up, its window closes or Aere quits.
//  3. `finish`: its row, its text or drawing, its files go.
//
//  A crash in between leaves it in its list (a note or Sketchbook in Tabs put away), where it can be opened or deleted again:
//  nothing is lost, and nothing is left that can't be seen.
//
//  Undo is `cancel` (for a note or Sketchbook of the sidebar then `Workspace.restoreDeleted`).
//

import AppKit

@MainActor
final class ItemDeletions {
    /// What was deleted in one go: one thing, or all the tabs put away.
    private struct Batch {
        var ids: Set<UUID>
        weak var window: NSWindow?
        let timer: Timer
        let finish: (Set<UUID>) -> Void
    }

    private unowned let workspace: Workspace
    private var batches: [UUID: Batch] = [:]
    private var batchOfItem: [UUID: UUID] = [:]

    init(workspace: Workspace) { self.workspace = workspace }

    func isPending(_ id: UUID) -> Bool { batchOfItem[id] != nil }

    /// `finish` runs with what is still deleted when the Undo is over. What waits already isn't taken twice.
    func begin(_ ids: some Sequence<UUID>, in window: NSWindow?, finish: @escaping (Set<UUID>) -> Void) {
        let ids = Set(ids).filter { !isPending($0) }
        guard !ids.isEmpty else { return }
        let batch = UUID()
        let timer = Timer(timeInterval: ItemUndo.seconds, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.finishBatch(batch) }
        }
        RunLoop.main.add(timer, forMode: .common)  // it goes on while a menu is open
        batches[batch] = Batch(ids: ids, window: window, timer: timer, finish: finish)
        for id in ids { batchOfItem[id] = batch }
    }

    /// The note or Sketchbook `id`, in the archive already, is deleted for good when its Undo is over.
    func begin(_ id: UUID, kind: SidebarItemKind, profileID: UUID, in window: NSWindow?) {
        guard kind == .note || kind == .easel else { return }
        begin([id], in: window) { [workspace] _ in
            workspace.store?.deleteArchivedItems([id])
            if kind == .easel { workspace.easelImages?.removeEasel(profileID: profileID, easelID: id) }
        }
    }

    /// Tabs put away leave the archive for good when their Undo is over.
    func beginTabsPutAway(_ ids: some Sequence<UUID>, in window: NSWindow?) {
        begin(ids, in: window) { [workspace] ids in workspace.store?.deleteArchivedItems(Array(ids)) }
    }

    /// It stays. False: it wasn't waiting (any more).
    @discardableResult
    func cancel(_ id: UUID) -> Bool {
        guard let batch = batchOfItem.removeValue(forKey: id) else { return false }
        batches[batch]?.ids.remove(id)
        if batches[batch]?.ids.isEmpty == true { batches.removeValue(forKey: batch)?.timer.invalidate() }
        return true
    }

    /// Everything deleted along with it stays too.
    @discardableResult
    func cancel(_ ids: some Sequence<UUID>) -> Bool { ids.map { cancel($0) }.contains(true) }

    func finish(_ id: UUID) {
        if let batch = batchOfItem[id] { finishBatch(batch) }
    }

    private func finishBatch(_ id: UUID) {
        guard let batch = batches.removeValue(forKey: id) else { return }
        batch.timer.invalidate()
        for item in batch.ids { batchOfItem[item] = nil }
        batch.finish(batch.ids)
    }

    /// `window` closes, and the Undo it offered with it.
    func finishAll(in window: NSWindow) {
        for (id, batch) in batches where batch.window == nil || batch.window === window { finishBatch(id) }
    }

    /// Aere quits (or a private window ends): waits for the pictures, the store writes what it has before it closes.
    func finishAll() {
        guard !batches.isEmpty else { return }
        batches.keys.forEach(finishBatch)
        workspace.easelImages?.drain()
        workspace.captures?.drain()
    }
}
