//
//  BrowserWindowController+ProjectDelete.swift
//  Aere Browser
//
//  (Agent experience PR B) Deleting a project, a thread or a coordinator's chat in a window: at once, with the 8 s Undo toast
//  at the bottom of the window (`aere.projectDelete.toast`, its Undo `aere.projectDelete.undo`, "Show in Finder"
//  `aere.projectDelete.showCopies` when copies are kept). (Managing things) The sheet or the question comes first only when
//  Undo can't bring everything back. See ProjectDeletion.swift.
//

import AppKit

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
    static var lastThreadDeleteConfirm: ItemDeleteConfirm?

    /// "Delete Project…": it goes, with 8 s to undo. The sheet listing what goes comes first when something can't come back.
    func deleteProject(_ id: UUID) {
        guard AereProjects.project(id) != nil else { return }
        Self.lastDeleteSheet = nil
        Task { @MainActor [weak self] in
            guard let summary = await ProjectDeletion.summary(of: id) else { return }
            self?.deleteProject(summary)
        }
    }

    /// Asks when something can't come back, and again when more is lost by the time the person answered.
    private func deleteProject(_ summary: ProjectDeletion.Summary) {
        guard let project = AereProjects.project(summary.projectID) else { return }
        guard summary.asks else { return confirmDeleteProject(summary, keepCopies: true) }
        let sheet = ProjectDeleteSheetController(summary: summary, icon: project.icon)
        Self.lastDeleteSheet = sheet
        let finish: (Bool?) -> Void = { [weak self] keep in
            guard let keep, let self, let now = ProjectDeletion.lookedAtAgain(summary) else { return }
            guard !now.losesMore(than: summary) else { return self.deleteProject(now) }
            self.confirmDeleteProject(now, keepCopies: keep)
        }
        if let answer = Self.testDeleteAnswer { return finish(answer(summary)) }
        guard !isTesting, let window else { return }
        sheet.begin(in: window, done: finish)
    }

    /// The project goes from every list now; the toast offers Undo for 8 s.
    func confirmDeleteProject(_ summary: ProjectDeletion.Summary, keepCopies: Bool) {
        guard ProjectDeletion.begin(summary, keepCopies: keepCopies, in: window) else { return }
        let kept = keepCopies ? summary.copies.map(\.url) : []
        showDeletedToast(ProjectDeletion.deletedMessage(name: summary.name, keptCopies: kept.count, keepers: summary.keepers), copies: kept) {
            ProjectDeletion.undo(summary.projectID)
        }
    }

    /// Delete Thread: it goes, with the same 8 s Undo. The question under its row comes first when something can't come back.
    func deleteThread(_ key: UUID, anchor: NSView?) {
        guard !ProjectDeletion.isHidden(thread: key) else { return }
        let label: String
        let kind: AgentPaneAgentKind
        if let chat = ProjectSpaces.allChats.first(where: { $0.projectKey == key && $0.phase != .closed }) {
            label = ProjectSpaces.threadID(of: chat) ?? "this thread"
            kind = chat.choice.kind
        } else if let record = ProjectChatStore.record(key) {
            label = record.number.map { "t\($0)" } ?? "this thread"
            kind = record.kind
        } else {
            return
        }
        Self.lastThreadDeleteConfirm = nil
        Task { @MainActor [weak self, weak anchor] in
            let copies = await ProjectDeletion.uncommitted(ofThread: key)
            guard let self else { return }
            let go = { [weak self] in
                guard let self, ProjectDeletion.beginThread(key, copies: copies, in: self.window) else { return }
                let keepers = ProjectDeletion.pendingThreads[key]?.keepers ?? []
                self.showDeletedToast(ProjectDeletion.deletedMessage(name: label, keptCopies: copies.count, keepers: keepers),
                                      copies: copies.map(\.url)) { ProjectDeletion.undoThread(key) }
            }
            guard let loss = ProjectDeletion.loss(ofThread: key) else { return go() }
            self.askToDeleteThread(key, loss: loss, anchor: anchor, question: { loss in
                ProjectDeletion.threadQuestion(label, agent: AgentChatRemoval.agentName(kind), loss: loss,
                                               files: copies.reduce(0) { $0 + $1.files })
            }, go: go)
        }
    }

    /// Asks, and (review) again when by the time of the answer more would be lost than the question said.
    private func askToDeleteThread(_ key: UUID, loss: ProjectDeletion.Loss, title: String = "Delete", anchor: NSView?,
                                   question: @escaping (ProjectDeletion.Loss) -> String, go: @escaping () -> Void) {
        showThreadDeleteConfirm(question(loss), title: title, anchor: anchor) { [weak self, weak anchor] in
            guard let now = ProjectDeletion.loss(ofThread: key), now.isMore(than: loss) else { return go() }
            self?.askToDeleteThread(key, loss: now, title: title, anchor: anchor, question: question, go: go)
        }
    }

    private func showThreadDeleteConfirm(_ question: String, title: String, anchor: NSView?, go: @escaping () -> Void) {
        let confirm = ItemDeleteConfirm(question: question, identifier: "aere.threadDelete", deleteTitle: title)
        Self.lastThreadDeleteConfirm = confirm
        confirm.onDelete = go
        if let answer = Self.testThreadDeleteAnswer {
            if answer { go() }
            return
        }
        // (Its row may have been made again while git answered, or be hidden by an open thread: the panel then stands in.)
        let row = anchor?.window != nil && anchor?.isHiddenOrHasHiddenAncestor == false ? anchor : nil
        guard !isTesting, let place = row ?? projectDeskStorage?.threadsPanel, place.window != nil else { return }
        confirm.show(relativeTo: place)
    }

    // MARK: A new coordinator chat

    func hasCoordinatorChat(in project: UUID) -> Bool { ProjectDeletion.coordinatorKey(in: project) != nil }

    func coordinatorLoss(of project: UUID) -> ProjectDeletion.Loss? {
        ProjectDeletion.coordinatorKey(in: project).flatMap(ProjectDeletion.loss(ofThread:))
    }

    /// "Start a New Coordinator Chat": the project's page has an empty one, and the old one is deleted as a thread is. Its
    /// threads, artifacts and folders stay. Undo brings it back until something is written in the new one.
    func startNewCoordinatorChat(in project: UUID) {
        guard let key = ProjectDeletion.coordinatorKey(in: project), !ProjectDeletion.isHidden(thread: key) else { return }
        Self.lastThreadDeleteConfirm = nil
        let kind = ProjectSpaces.coordinator(in: project)?.choice.kind ?? ProjectChatStore.record(key)?.kind ?? .claude
        let go = { [weak self] in
            guard let self, ProjectDeletion.beginThread(key, in: self.window) else { return }
            if self.openProjectID != project || !self.showsProjectPage { self.openProjectPage(project) }
            let keeps = AgentChatRemoval.keepsCopyLine(ProjectDeletion.pendingThreads[key]?.keepers ?? []).map { ". \($0)" } ?? ""
            self.showDeletedToast("Deleted the old coordinator chat" + keeps, copies: []) { ProjectDeletion.undoThread(key) }.itemID = key
        }
        guard let loss = ProjectDeletion.loss(ofThread: key) else { return go() }
        let section = rootView.sidebar.projectSection
        askToDeleteThread(key, loss: loss, title: "Start New Chat", anchor: section.row(for: .project(project)) ?? section, question: { loss in
            "Start a new coordinator chat? The old one is deleted. "
                + ProjectDeletion.lossLine(loss, agent: AgentChatRemoval.agentName(kind)) + " The threads stay."
        }, go: go)
    }

    @discardableResult
    func showDeletedToast(_ message: String, copies: [URL], undo: @escaping () -> Bool) -> ItemUndoToast {
        let finder: UndoToastLink? = copies.isEmpty ? nil : ("Show in Finder", "aere.projectDelete.showCopies", {
            let existing = Self.placesNow(of: copies)
            if !AereLaunchOptions.current.isXCTestHost, !existing.isEmpty { NSWorkspace.shared.activateFileViewerSelecting(existing) }
        })
        let toast = showUndoToast(message, identifier: "aere.projectDelete.toast", undoIdentifier: "aere.projectDelete.undo",
                                  link: finder, undo: undo)
        Self.projectDeletedToast = toast
        return toast
    }

    /// Where the copies are: where they were until the delete is final, then in the kept folder.
    static func placesNow(of copies: [URL]) -> [URL] {
        copies.compactMap { copy in
            if FileManager.default.fileExists(atPath: copy.path) { return copy }
            return ProjectDeletion.keptPlaces[copy.path].flatMap { FileManager.default.fileExists(atPath: $0.path) ? $0 : nil }
        }
    }
}
