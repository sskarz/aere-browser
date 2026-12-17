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

    private var memoryFolder: URL? { openProjectID.map(ProjectMemoryTool.folder(for:)) }

    private func memoryChanged() {
        guard let id = openProjectID else { return }
        ProjectMemoryTool.changed(id)
        refreshProjectDesk()
    }

    /// The editor for note `file`, the index, or (nil) a new note.
    func editProjectNote(_ file: String?) {
        guard let root = memoryFolder, let project = openProject, !project.isArchived || file != nil else { return }
        let found = file.flatMap { ProjectMemoryStore.note($0, in: root) }
        if file != nil, found == nil { return refreshProjectDesk() }
        let isIndex = found?.note.file == ProjectMemoryStore.indexName
        let card: ProjectMemoryEditorCard
        if isIndex {
            card = ProjectMemoryEditorCard(title: "Memory index", isIndex: true, body: found?.text ?? "")
        } else if let found {
            let front = ProjectMemoryStore.frontMatter(found.text)
            card = ProjectMemoryEditorCard(title: "Note", isIndex: false, name: front?.name ?? found.note.name,
                                           description: front?.description ?? "", body: ProjectMemoryStore.body(of: found.text),
                                           isRule: found.note.isRule)
        } else {
            card = ProjectMemoryEditorCard(title: "New note", isIndex: false)
        }
        card.onCancel = { [weak self] in self?.dismissOverlay() }
        card.onSave = { [weak self, weak card] result in
            guard let self, let card else { return }
            if let why = self.saveProjectNote(result, file: found?.note.file, isIndex: isIndex, old: found?.text, in: root) {
                card.showError(why)
            } else {
                self.dismissOverlay()
                self.memoryChanged()
            }
        }
        presentCard(card, .centered)
    }

    /// Saves what the editor holds; why it couldn't (nil: saved).
    private func saveProjectNote(_ result: ProjectMemoryEditorCard.Result, file: String?, isIndex: Bool, old: String?, in root: URL) -> String? {
        if isIndex {
            return ProjectMemoryStore.write(ProjectMemoryStore.indexName, text: result.body, in: root).failureText
        }
        guard !result.name.isEmpty else { return "Give the note a name." }
        guard !result.description.isEmpty else { return "Say in one line when agents should read it." }
        let text = ProjectMemoryStore.compose(name: result.name, description: result.description, isRule: result.isRule,
                                              body: result.body, keeping: old)
        guard let file else {
            let name = ProjectMemoryStore.fileName(for: result.name, in: root)
            return ProjectMemoryStore.create(name, text: text, by: .person, in: root).failureText
        }
        return ProjectMemoryStore.write(file, text: text, asRule: result.isRule, in: root).failureText
    }

    func renameProjectNote(_ file: String, at view: NSView) {
        guard let root = memoryFolder, let found = ProjectMemoryStore.note(file, in: root) else { return }
        let front = ProjectMemoryStore.frontMatter(found.text)
        showRename("Rename Note", name: found.note.name, besides: view) { [weak self] name in
            let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty else { throw WorkspaceError.emptyName }
            let text = ProjectMemoryStore.compose(name: name, description: front?.description ?? found.note.description,
                                                  isRule: found.note.isRule, body: ProjectMemoryStore.body(of: found.text), keeping: found.text)
            if case .failure(let refusal) = ProjectMemoryStore.write(file, text: text, asRule: found.note.isRule, in: root) { throw refusal }
            self?.memoryChanged()
        }
    }

    /// At once, with Undo (the text is kept as an earlier version).
    func deleteProjectNote(_ file: String) {
        guard let root = memoryFolder, let id = openProjectID, let found = ProjectMemoryStore.note(file, in: root),
              found.note.file != ProjectMemoryStore.indexName else { return }
        guard case .success = ProjectMemoryStore.delete(file, by: .person, in: root) else { return }
        memoryChanged()
        ItemUndoToast.show("Deleted “\(found.note.name)” from the project’s memory", in: window,
                           failure: AereProjects.project(id) == nil ? "The project is gone" : "Already deleted") { [weak self] in
            guard AereProjects.project(id) != nil, ProjectMemoryStore.note(file, in: root) == nil,
                  let kept = ProjectMemoryStore.versions(of: file, in: root).first,
                  case .success = ProjectMemoryStore.restore(file, from: kept.url, in: root) else { return false }
            ProjectMemoryTool.changed(id)
            self?.refreshProjectDesk()
            return true
        }
    }

    /// "As saved by t3 (Claude Code), replaced Dec 17, 9:15 AM", newest first. A version keeps who wrote that text and when
    /// it was replaced (not who replaced it: "before a change by t3" read as if t3 had made the change).
    func projectNoteVersions(_ file: String) -> [(title: String, url: URL)] {
        guard let root = memoryFolder else { return [] }
        return ProjectMemoryStore.versions(of: file, in: root).map { version in
            let when = version.at.formatted(.dateTime.month(.abbreviated).day().hour().minute())
            let who = version.by == ProjectMemoryAuthor.person.label ? "you"
                : version.by == "outside Aere" ? "someone outside Aere" : version.by
            return ("As saved by \(who), replaced \(when)", version.url)
        }
    }

    func restoreProjectNote(_ file: String, from url: URL) {
        guard let root = memoryFolder, let id = openProjectID else { return }
        switch ProjectMemoryStore.restore(file, from: url, in: root) {
        case .failure(let refusal):
            rootView.pageNotice.show(refusal.text, kind: .info)
        case .success:
            memoryChanged()
            // What was there before the restore is now the newest earlier version: Undo puts it back.
            ItemUndoToast.show("Put back an earlier version", in: window) { [weak self] in
                guard AereProjects.project(id) != nil, let previous = ProjectMemoryStore.versions(of: file, in: root).first,
                      case .success = ProjectMemoryStore.restore(file, from: previous.url, in: root) else { return false }
                ProjectMemoryTool.changed(id)
                self?.refreshProjectDesk()
                return true
            }
        }
    }

    func showProjectMemoryInFinder(_ file: String?) {
        guard let root = memoryFolder else { return }
        let target = file.map { root.appendingPathComponent($0) } ?? root
        if AgentPaneController.testRevealsInFinder { NSWorkspace.shared.activateFileViewerSelecting([target]) }
    }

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
        if case .failure(let refusal) = self { return refusal.text }
        return nil
    }
}
