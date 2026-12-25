//
//  BrowserWindowController+ProjectMemory.swift
//  Aere Browser
//
//  (Project memory, part 2, 2026-12-17) The Context tab's Memory section: the person writes, opens, renames, removes
//  and puts back notes, and can forget the whole memory. Everything the person saves is signed as theirs
//  (`ProjectMemoryAuthor.person`); a note they mark as their rule is one agents can't remove. Removing a note is at
//  once with the 8 s Undo; forgetting the whole memory asks first (it can't come back).
//

import AppKit
import Foundation

extension BrowserWindowController {
    func wireProjectMemory(_ context: ProjectContextView) {
        context.onNewNote = { [weak self] in self?.editProjectNote(nil) }
        context.onOpenNote = { [weak self] file in self?.editProjectNote(file) }
        context.onRenameNote = { [weak self] file, view in self?.renameProjectNote(file, at: view) }
        context.onDeleteNote = { [weak self] file in self?.deleteProjectNote(file) }
        context.onRestoreNote = { [weak self] file, url in self?.restoreProjectNote(file, from: url) }
        context.noteVersions = { [weak self] file in self?.projectNoteVersions(file) ?? [] }
        context.onShowMemoryInFinder = { [weak self] file in self?.showProjectMemoryInFinder(file) }
        context.onForgetMemory = { [weak self, weak context] in
            guard let context else { return }
            self?.forgetProjectMemory(at: context.forgetMemoryButton)
        }
        // (Project memory, part 3) The background tidy.
        context.onTidyNow = { [weak self] in self?.tidyProjectMemory { await ProjectMemoryTidy.tidyNow($0) } }
        context.onAllowTidy = { [weak self] in self?.tidyProjectMemory { await ProjectMemoryTidy.allowAndTidy($0) } }
        context.onUndoTidy = { [weak self] in self?.tidyProjectMemory { await ProjectMemoryTidy.undoLast($0) } }
        context.earlierSets = { [weak self] in self?.openProjectID.map(ProjectMemoryTidy.earlierSets) ?? [] }
        context.onPutBackSet = { [weak self] name in self?.tidyProjectMemory { await ProjectMemoryTidy.putBack(name, in: $0) } }
        context.onSwitchTidy = { [weak self] isOn in
            guard let self, let id = self.openProjectID else { return }
            ProjectMemoryTidy.setOn(isOn, for: id)
            self.refreshProjectDesk()
        }
    }

    /// Runs one of the tidy's actions for the open project; a refusal shows as a notice.
    private func tidyProjectMemory(_ action: @escaping @MainActor (UUID) async -> String?) {
        guard let id = openProjectID else { return }
        Task { @MainActor [weak self] in
            if let why = await action(id) { self?.rootView.pageNotice.show(why, kind: .problem) }
            self?.refreshProjectDesk()
        }
    }

    /// The open project's notes (nil: none is open).
    private var projectNotes: MemoryNoteEditing? {
        guard let id = openProjectID else { return nil }
        let notes = MemoryNoteEditing(owner: id, place: "the project’s memory", goneText: "The project is gone") { AereProjects.project(id) != nil }
        notes.window = { [weak self] in self?.window }
        notes.present = { [weak self] card, view in
            if let view { self?.presentCard(card, besides: view) } else { self?.presentCard(card, .centered) }
        }
        notes.dismiss = { [weak self] in self?.dismissOverlay() }
        notes.say = { [weak self] in self?.rootView.pageNotice.show($0, kind: .info) }
        notes.onChange = { [weak self] in self?.refreshProjectDesk() }
        return notes
    }

    /// The editor for note `file`, the index, or (nil) a new note.
    func editProjectNote(_ file: String?) {
        guard let project = openProject, !project.isArchived || file != nil else { return }
        projectNotes?.edit(file)
    }

    func renameProjectNote(_ file: String, at view: NSView) { projectNotes?.rename(file, at: view) }
    func deleteProjectNote(_ file: String) { projectNotes?.delete(file) }
    func projectNoteVersions(_ file: String) -> [(title: String, url: URL)] { projectNotes?.versions(file) ?? [] }
    func restoreProjectNote(_ file: String, from url: URL) { projectNotes?.restore(file, from: url) }
    func showProjectMemoryInFinder(_ file: String?) { projectNotes?.showInFinder(file) }

    /// Asks first: the notes, their earlier versions and who saved what all go, and agents start over.
    func forgetProjectMemory(at anchor: NSView) {
        guard let id = openProjectID, let project = openProject else { return }
        let notes = ProjectMemoryTool.items(for: id).filter { !$0.isIndex }.count
        let what = notes == 1 ? "its 1 note" : "its \(notes) notes"
        ItemDeleteConfirm.ask("Forget everything \(project.name) remembers? \(what.prefix(1).uppercased() + what.dropFirst()), "
                              + "their earlier versions, the earlier sets and the index go, and agents start over. This can’t be undone.",
                              identifier: "aere.context.memory.forgetAsk", deleteTitle: "Forget", at: anchor) { [weak self] in
            ProjectMemoryTidy.forget(id)
            ProjectMemoryStore.removeAll(at: ProjectMemoryTool.folder(for: id))
            // Its earlier sets hold the same notes: they go too (the tally stays, so the next tidy keeps its time).
            ProjectMemoryTidyStore.removeAll(in: ProjectMemoryTidy.tidyFolder(id), keepingTally: true)
            ProjectMemoryTool.changed(id)
            self?.refreshProjectDesk()
        }
    }
}

extension Result where Failure == ProjectMemoryRefusal {
    /// The refusal's sentence (nil: it worked).
    var failureText: String? {
        if case .failure(let refusal) = self { return refusal.forPerson }
        return nil
    }
}
