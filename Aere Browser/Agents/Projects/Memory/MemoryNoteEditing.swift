//
//  MemoryNoteEditing.swift
//  Aere Browser
//
//  What the person does with the notes of a memory, the same for a project's (its Context tab) and for that of the chats
//  outside projects (Settings ▸ AI Agents): writes, opens, renames, removes and puts back. Everything they save is signed as
//  theirs (`ProjectMemoryAuthor.person`). Removing a note is at once, with the 8 s Undo.
//

import AppKit
import Foundation

@MainActor
final class MemoryNoteEditing {
    /// The project's id, or the profile's.
    let owner: UUID
    private let root: URL
    /// Where a deleted note was, in the toast ("the project’s memory").
    private let place: String
    /// Whether its project or profile is still there: an Undo never brings a memory back without one. The text says so.
    private let isThere: () -> Bool
    private let goneText: String
    var window: () -> NSWindow? = { nil }
    /// Shows a card in the middle of the window, or beside a view.
    var present: (OverlayCardView, NSView?) -> Void = { _, _ in }
    var dismiss: () -> Void = {}
    /// Something was refused.
    var say: (String) -> Void = { _ in }
    var onChange: () -> Void = {}

    init(owner: UUID, place: String, goneText: String, isThere: @escaping () -> Bool) {
        self.owner = owner
        root = ProjectMemoryTool.folder(for: owner)
        self.place = place
        self.goneText = goneText
        self.isThere = isThere
    }

    private func changed() {
        ProjectMemoryTool.changed(owner)
        onChange()
    }

    /// The editor for note `file`, the index, or (nil) a new note.
    func edit(_ file: String?) {
        let found = file.flatMap { ProjectMemoryStore.note($0, in: root) }
        if file != nil, found == nil { return onChange() }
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
        card.onCancel = { [self] in dismiss() }
        /// The note as this card has it.
        var known = found?.text
        card.onSave = { [self, weak card] result in
            guard let card else { return }
            // (Mini, 2026-12-25) An agent changed it while the card was open: the older text took the newer one's place without a word.
            if let file = found?.note.file {
                let now = ProjectMemoryStore.note(file, in: root)?.text
                if now != known {
                    known = now
                    return card.showError(now == nil ? "This note was deleted meanwhile. Save again to keep yours."
                        : ProjectMemoryStore.changedMeanwhile.text)
                }
            }
            if let why = save(result, file: found?.note.file, isIndex: isIndex, opened: found?.text, now: known) {
                card.showError(why)
            } else {
                dismiss()
                changed()
            }
        }
        present(card, nil)
    }

    /// Saves what the editor holds; why it couldn't (nil: saved). `opened`: the note as the editor got it, `now`: as it is.
    private func save(_ result: ProjectMemoryEditorCard.Result, file: String?, isIndex: Bool, opened: String?, now: String?) -> String? {
        if isIndex {
            return ProjectMemoryStore.write(ProjectMemoryStore.indexName, text: result.body, over: now, in: root).failureText
        }
        guard !result.name.isEmpty else { return "Give the note a name." }
        // What the index says of it: the person's or an agent's line, else what the note starts with, as it is now.
        let isFromText = result.description.isEmpty
            || opened.map { ProjectMemoryStore.isStartLine(result.description, of: ProjectMemoryStore.body(of: $0)) } ?? false
        let line = isFromText ? ProjectMemoryStore.startLine(of: result.body.allSatisfy(\.isWhitespace) ? result.name : result.body) : result.description
        let text = ProjectMemoryStore.compose(name: result.name, description: line, isRule: result.isRule,
                                              body: result.body, keeping: now ?? opened)
        guard let file else {
            let name = ProjectMemoryStore.fileName(for: result.name, in: root)
            return ProjectMemoryStore.create(name, text: text, by: .person, in: root).failureText
        }
        return ProjectMemoryStore.write(file, text: text, asRule: result.isRule, over: now, in: root).failureText
    }

    func rename(_ file: String, at view: NSView) {
        guard let found = ProjectMemoryStore.note(file, in: root) else { return }
        let card = RenameCard(title: "Rename Note", name: found.note.name)
        card.onCancel = { [self] in dismiss() }
        card.onSave = { [self, weak card] name in
            let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty else { card?.showError(WorkspaceError.emptyName.localizedDescription); return }
            // As it is now: an agent may have changed it since.
            guard let found = ProjectMemoryStore.note(file, in: root) else { card?.showError("This note was deleted meanwhile."); return }
            let front = ProjectMemoryStore.frontMatter(found.text)
            let text = ProjectMemoryStore.compose(name: name, description: front?.description ?? found.note.description,
                                                  isRule: found.note.isRule, body: ProjectMemoryStore.body(of: found.text), keeping: found.text)
            if let why = ProjectMemoryStore.write(file, text: text, asRule: found.note.isRule, over: found.text, in: root).failureText {
                card?.showError(why)
            } else {
                dismiss()
                changed()
            }
        }
        present(card, view)
    }

    /// At once, with Undo (the text is kept as an earlier version).
    func delete(_ file: String) {
        guard let found = ProjectMemoryStore.note(file, in: root), found.note.file != ProjectMemoryStore.indexName,
              case .success = ProjectMemoryStore.delete(file, by: .person, in: root) else { return }
        changed()
        ItemUndoToast.show("Deleted “\(found.note.name)” from \(place)", in: window(), failure: self.isThere() ? "Already deleted" : self.goneText) { [self] in
            guard isThere(), ProjectMemoryStore.note(file, in: root) == nil,
                  let kept = ProjectMemoryStore.versions(of: file, in: root).first,
                  case .success = ProjectMemoryStore.restore(file, from: kept.url, in: root) else { return false }
            changed()
            return true
        }
    }

    /// "As saved by t3 (Claude Code), replaced Dec 17, 9:15 AM", newest first. A version keeps who wrote that text and when
    /// it was replaced (not who replaced it: "before a change by t3" read as if t3 had made the change).
    func versions(_ file: String) -> [(title: String, url: URL)] {
        ProjectMemoryStore.versions(of: file, in: root).map { version in
            let when = version.at.formatted(.dateTime.month(.abbreviated).day().hour().minute())
            let who = switch version.by {
            case ProjectMemoryAuthor.person.label: "you"
            case "outside Aere": "someone outside Aere"
            case ProjectMemoryAuthor.chatLabel: "an agent"
            default: version.by
            }
            return ("As saved by \(who), replaced \(when)", version.url)
        }
    }

    func restore(_ file: String, from url: URL) {
        switch ProjectMemoryStore.restore(file, from: url, in: root) {
        case .failure(let refusal):
            say(refusal.text)
        case .success:
            changed()
            // What was there before the restore is now the newest earlier version: Undo puts it back.
            ItemUndoToast.show("Put back an earlier version", in: window()) { [self] in
                guard isThere(), let previous = ProjectMemoryStore.versions(of: file, in: root).first,
                      case .success = ProjectMemoryStore.restore(file, from: previous.url, in: root) else { return false }
                changed()
                return true
            }
        }
    }

    func showInFinder(_ file: String?) {
        let target = file.map { root.appendingPathComponent($0) } ?? root
        if AgentPaneController.testRevealsInFinder { NSWorkspace.shared.activateFileViewerSelecting([target]) }
    }
}
