//
//  BrowserWindowController+ProjectDelete.swift
//  Aere Browser
//
//  (Agent experience PR B) "Delete Project…" and "Delete Thread…" in a window: the sheet or the in-place confirm, then
//  the 8 s Undo toast at the bottom of the window (`aere.projectDelete.toast`, its Undo `aere.projectDelete.undo`,
//  "Show in Finder" `aere.projectDelete.showCopies` when copies are kept). See ProjectDeletion.swift.
//

import AppKit

/// The shared confirm (Design/ItemRemoval.swift) by its old name.
typealias ProjectThreadDeleteConfirm = ItemDeleteConfirm

extension BrowserWindowController {
    /// (Tests) Answers the delete sheet instead of showing it: keep copies (true / false), or nil for Cancel.
    static var testDeleteAnswer: ((ProjectDeletion.Summary) -> Bool?)?
    /// (Tests) Answers a thread's in-place confirm instead of showing it.
    static var testThreadDeleteAnswer: Bool?
    /// (Tests) The sheet shown last (shown or answered).
    static var lastDeleteSheet: ProjectDeleteSheetController?
    /// The newest Undo toast on screen.
    static weak var projectDeletedToast: ItemUndoToast?
    /// (Tests) The last thread confirm.
    static var lastThreadDeleteConfirm: ProjectThreadDeleteConfirm?

    /// "Delete Project…": the sheet listing what goes, then 8 s to undo.
    func deleteProject(_ id: UUID) {
        guard AereProjects.project(id) != nil else { return }
        Task { @MainActor [weak self] in
            guard let summary = await ProjectDeletion.summary(of: id), let project = AereProjects.project(id), let self else { return }
            let sheet = ProjectDeleteSheetController(summary: summary, icon: project.icon)
            Self.lastDeleteSheet = sheet
            let finish: (Bool?) -> Void = { [weak self] keep in
                guard let keep, let self else { return }
                self.confirmDeleteProject(summary, keepCopies: keep)
            }
            if let answer = Self.testDeleteAnswer { return finish(answer(summary)) }
            guard !self.isTesting, let window = self.window else { return }
            sheet.begin(in: window, done: finish)
        }
    }

    /// Delete pressed: the project goes from every list now; the toast offers Undo for 8 s.
    func confirmDeleteProject(_ summary: ProjectDeletion.Summary, keepCopies: Bool) {
        guard ProjectDeletion.begin(summary, keepCopies: keepCopies, in: window) else { return }
        let kept = keepCopies ? summary.copies.map(\.url) : []
        showDeletedToast(ProjectDeletion.deletedMessage(name: summary.name, keptCopies: kept.count), copies: kept) {
            ProjectDeletion.undo(summary.projectID)
        }
    }

    /// "Delete Thread…": the in-place confirm under the row, then the same 8 s Undo.
    func deleteThread(_ key: UUID, anchor: NSView?) {
        guard !ProjectDeletion.isHidden(thread: key) else { return }
        let label: String
        if let record = ProjectChatStore.record(key) {
            label = record.number.map { "t\($0)" } ?? "this thread"
        } else if let chat = ProjectSpaces.allChats.first(where: { $0.projectKey == key }) {
            label = ProjectSpaces.threadID(of: chat) ?? "this thread"
        } else {
            return
        }
        Task { @MainActor [weak self, weak anchor] in
            let copies = await ProjectDeletion.uncommitted(ofThread: key)
            guard let self else { return }
            let confirm = ProjectThreadDeleteConfirm(question: ProjectDeletion.threadQuestion(label, files: copies.reduce(0) { $0 + $1.files }),
                                                     identifier: "aere.threadDelete")
            Self.lastThreadDeleteConfirm = confirm
            let go = { [weak self] in
                guard let self, ProjectDeletion.beginThread(key, copies: copies, in: self.window) else { return }
                self.showDeletedToast(ProjectDeletion.deletedMessage(name: label, keptCopies: copies.count), copies: copies.map(\.url)) {
                    ProjectDeletion.undoThread(key)
                }
            }
            if let answer = Self.testThreadDeleteAnswer {
                if answer { go() }
                return
            }
            confirm.onDelete = go
            // (Its row may have been made again while git answered, or be hidden by an open thread: the panel then stands in.)
            let row = anchor?.window != nil && anchor?.isHiddenOrHasHiddenAncestor == false ? anchor : nil
            guard !self.isTesting, let place = row ?? self.projectDeskStorage?.threadsPanel, place.window != nil else { return }
            confirm.show(relativeTo: place)
        }
    }

    func showDeletedToast(_ message: String, copies: [URL], undo: @escaping () -> Bool) {
        let finder: UndoToastLink? = copies.isEmpty ? nil : ("Show in Finder", "aere.projectDelete.showCopies", {
            let existing = Self.placesNow(of: copies)
            if !AereLaunchOptions.current.isXCTestHost, !existing.isEmpty { NSWorkspace.shared.activateFileViewerSelecting(existing) }
        })
        Self.projectDeletedToast = showUndoToast(message, identifier: "aere.projectDelete.toast", undoIdentifier: "aere.projectDelete.undo",
                                                 link: finder, undo: undo)
    }

    /// Where the copies are: where they were until the delete is final, then in the kept folder.
    static func placesNow(of copies: [URL]) -> [URL] {
        copies.compactMap { copy in
            if FileManager.default.fileExists(atPath: copy.path) { return copy }
            return ProjectDeletion.keptPlaces[copy.path].flatMap { FileManager.default.fileExists(atPath: $0.path) ? $0 : nil }
        }
    }
}
