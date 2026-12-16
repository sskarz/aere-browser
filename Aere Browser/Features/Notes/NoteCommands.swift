//
//  NoteCommands.swift
//  Aere Browser
//
//  (M14) Notes in the browser window: New Note (shortcut, File menu, Command Bar, sidebar), the editor per note,
//  closing / archiving / deleting, the row's context menu, link clicks (a new tab in the current Space), and what the
//  menus do while a note is in front (the shared "no page selected" rule, see EaselMenu.swift).
//
//  Notes are refused in private windows: nothing in them is recorded by design, and a note is a saved document, so
//  New Note there is disabled and says why in a notice in the card (`refusedNoteRequests` counts them).
//

import AppKit
import Foundation
import Observation

/// The menu bar's view of the window in front (New Note is disabled in private windows). The page items are
/// disabled through `PageMenuModel`, the one mechanism for Easels and notes.
@MainActor
@Observable
final class NotesMenuModel {
    static let shared = NotesMenuModel()
    /// The window in front is a private one (New Note is disabled there).
    var isIncognito = false
}

extension BrowserWindowController {
    /// The selected item, if it is a note.
    var selectedNoteID: UUID? {
        guard let id = selectedItemID, workspace.items[id]?.kind == .note else { return nil }
        return id
    }

    /// The editor for a note, made on first use and kept (switching away and back is instant, undo survives).
    func noteEditor(for id: UUID) -> NoteEditorView {
        if let editor = noteEditors[id] { return editor }
        // Ask first: reading the document caches it, and a cached document is no longer "unreadable".
        let unreadable = workspace.noteIsUnreadable(id)
        let editor = NoteEditorView(document: workspace.noteDocument(id), isUnreadable: unreadable)
        editor.onChange = { [weak self] document in self?.workspace.updateNote(id, document: document) }
        editor.onTitle = { [weak self] title in self?.workspace.noteTitleChanged(id, to: title) }
        editor.onOpenLink = { [weak self] url in self?.openNoteLink(url) }
        noteEditors[id] = editor
        return editor
    }

    /// Saves every editor's pending edits now (the window closes, the app quits, the Command Bar searches).
    func flushNoteEdits() {
        for editor in noteEditors.values { editor.flush() }
    }

    /// Saves and lets go of a note's editor (the note is being closed or deleted).
    func releaseNoteEditor(_ id: UUID) {
        noteEditors[id]?.flush()
        noteEditors[id] = nil
    }

    /// A link in a note was clicked: a new tab in the current Space (http, https; mail addresses go to the system).
    func openNoteLink(_ url: URL) {
        guard let safe = NoteLink.sanitized(url.absoluteString) else { return }
        if safe.scheme?.lowercased() == "mailto" {
            // Recorded, not opened, under tests (the engine's hand-off).
            _ = (engine as? WebKitTabEngine)?.openExternally(safe)
            return
        }
        openTab(url: safe)
    }

    /// New Note (⌃⌘N, File menu, the Command Bar, the sidebar): a note at the top of Today, selected, with the
    /// insertion point in it. Not in private windows.
    @discardableResult
    func newNote() -> UUID? {
        commandBar.dismiss()
        guard !isIncognito else {
            refusedNoteRequests += 1
            AereSound.beep()
            rootView.pageNotice.show("Notes aren't available in private windows.", kind: .problem)
            return nil
        }
        guard let item = workspace.newNote(in: currentSpace) else { return nil }
        selectTab(id: item.id)
        noteEditor(for: item.id).focusText()
        return item.id
    }

    /// The menu bar follows the window in front.
    func updateNotesMenu() {
        guard AereAppController.shared.currentBrowser === self || AereAppController.shared.currentBrowser == nil else { return }
        let model = NotesMenuModel.shared
        if model.isIncognito != isIncognito { model.isIncognito = isIncognito }
    }

    /// The row's context menu (the same ids as an Easel's where the action is the same).
    func noteMenu(for item: SidebarItem, menu: NSMenu) -> NSMenu {
        let id = item.id
        if item.section == .today {
            menu.addAction("Pin Note", "aere.menu.pin") { [weak self] in self?.workspace.pin(id) }
            if workspace.store != nil, !isIncognito {
                menu.addAction("Archive Note", "aere.menu.archive") { [weak self] in self?.closeTab(id: id) }
            }
        } else {
            menu.addAction("Unpin Note", "aere.menu.unpin") { [weak self] in
                guard let self else { return }
                self.workspace.unpin(id, to: self.currentSpace)
            }
        }
        menu.addItem(.separator())
        menu.addAction(item.section == .today ? "Close Note" : "Unload Note", "aere.menu.close") { [weak self] in
            self?.closeTab(id: id)
        }
        menu.addAction("Delete Note", "aere.menu.deleteNote") { [weak self] in self?.deleteItem(id) }
        return menu
    }

    /// Notes matching what the Command Bar has typed (title or text), for this window's profile.
    func searchNotes(_ text: String) async -> [NoteHit] {
        guard let store = workspace.store, !isIncognito else { return [] }
        // What was deleted a moment ago is only still there for its Undo.
        return await store.searchNotes(profileID: currentSpace.profileID, text: text).filter { !workspace.deletions.isPending($0.id) }
    }
}

extension BrowserWindowController {
    func workspace(_ workspace: Workspace, noteTitleDidChange id: UUID) {
        guard let title = workspace.items[id]?.title else { return }
        rootView.sidebar.setNoteTitle(title, for: id)
    }
}
