//
//  BrowserWindowController+ProjectDelete.swift
//  Aere Browser
//
//  (Agent experience PR B) "Delete Project…" and "Delete Thread…" in a window: the sheet or the in-place confirm, then
//  the 8 s Undo toast at the bottom of the window (`aere.projectDelete.toast`, its Undo `aere.projectDelete.undo`,
//  "Show in Finder" `aere.projectDelete.showCopies` when copies are kept). See ProjectDeletion.swift.
//

import AppKit

/// "Deleted Aere Site · 2 copies kept   [Show in Finder] [Undo · 8]"
final class ProjectDeletedToastView: UndoToastView {
    convenience init() {
        self.init(identifier: "aere.projectDelete.toast", label: "Project deleted", undoIdentifier: "aere.projectDelete.undo",
                  seedName: "projectDeletedToast")
    }

    static func message(name: String, keptCopies: Int) -> String {
        switch keptCopies {
        case 0: "Deleted \(name)"
        case 1: "Deleted \(name) · 1 copy kept"
        default: "Deleted \(name) · \(keptCopies) copies kept"
        }
    }
}

extension BrowserWindowController {
    /// (Tests) Answers the delete sheet instead of showing it: keep copies (true / false), or nil for Cancel.
    static var testDeleteAnswer: ((ProjectDeletion.Summary) -> Bool?)?
    /// (Tests) Answers a thread's in-place confirm instead of showing it.
    static var testThreadDeleteAnswer: Bool?
    /// (Tests) The sheet shown last (shown or answered).
    static var lastDeleteSheet: ProjectDeleteSheetController?
    /// The Undo toast on screen (one at a time per app).
    static weak var projectDeletedToast: ProjectDeletedToastView?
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
        ProjectDeletion.begin(summary, keepCopies: keepCopies, in: window)
        let kept = keepCopies ? summary.copies.map(\.url) : []
        showDeletedToast(ProjectDeletedToastView.message(name: summary.name, keptCopies: kept.count), copies: kept) {
            ProjectDeletion.undo(summary.projectID)
        }
    }

    /// "Delete Thread…": the in-place confirm under the row, then the same 8 s Undo.
    func deleteThread(_ key: UUID, anchor: NSView?) {
        let label: String
        if let record = ProjectChatStore.record(key) {
            label = record.number.map { "t\($0)" } ?? "this thread"
        } else if let chat = ProjectSpaces.allChats.first(where: { $0.projectKey == key }) {
            label = ProjectSpaces.threadID(of: chat) ?? "this thread"
        } else {
            return
        }
        let confirm = ProjectThreadDeleteConfirm(question: "Delete \(label)? Its chat goes; its artifacts stay.")
        Self.lastThreadDeleteConfirm = confirm
        let go = { [weak self] in
            guard let self else { return }
            ProjectDeletion.beginThread(key, in: self.window)
            self.showDeletedToast("Deleted \(label)", copies: []) { ProjectDeletion.undoThread(key) }
        }
        if let answer = Self.testThreadDeleteAnswer {
            if answer { go() }
            return
        }
        confirm.onDelete = go
        guard !isTesting, let anchor = anchor ?? projectDeskStorage?.threadsPanel else { return go() }
        confirm.show(relativeTo: anchor)
    }

    private func showDeletedToast(_ message: String, copies: [URL], undo: @escaping () -> Void) {
        Self.projectDeletedToast?.removeFromSuperview()
        let toast = ProjectDeletedToastView()
        if !copies.isEmpty {
            toast.addLink("Show in Finder", identifier: "aere.projectDelete.showCopies") {
                // Until the delete is final they are where they were; after it, in the kept folder.
                let existing = copies.filter { FileManager.default.fileExists(atPath: $0.path) }
                if !AereLaunchOptions.current.isXCTestHost, !existing.isEmpty { NSWorkspace.shared.activateFileViewerSelecting(existing) }
            }
        }
        let seconds = ProjectDeletion.undoSeconds
        toast.undoTitle = "Undo · \(Int(seconds.rounded()))"
        toast.present(message, seconds: seconds, in: rootView, anchor: rootView.container.convert(rootView.container.cardRect, to: rootView))
        toast.onUndo = { [weak toast] in
            toast?.removeFromSuperview()
            undo()
        }
        Self.projectDeletedToast = toast
        // "Undo · 8", "Undo · 7", …
        let start = Date()
        Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak toast] timer in
            MainActor.assumeIsolated {
                guard let toast, toast.superview != nil else { return timer.invalidate() }
                let left = max(0, Int((seconds - Date().timeIntervalSince(start)).rounded(.up)))
                toast.undoTitle = "Undo · \(left)"
            }
        }
    }
}

/// "Delete t3? Its chat goes; its artifacts stay.  [Cancel] [Delete]" in a small popover on the thread's row.
@MainActor
final class ProjectThreadDeleteConfirm: NSObject {
    let view: FlippedView
    let questionLabel: NSTextField
    let cancelButton: ScribbleNSButton
    let deleteButton: ScribbleNSButton
    var onDelete: (() -> Void)?
    private var popover: NSPopover?

    init(question: String) {
        view = FlippedView(frame: NSRect(x: 0, y: 0, width: 300, height: 92))
        questionLabel = ScribbleLabels.body(question, size: 13, swatch: .ink, weight: .semibold)
        questionLabel.maximumNumberOfLines = 2
        cancelButton = .make("Cancel", identifier: "aere.threadDelete.cancel", target: nil, action: nil)
        deleteButton = .make("Delete", identifier: "aere.threadDelete.confirm", style: .primary, target: nil, action: nil)
        deleteButton.faceSwatch = .accent
        super.init()
        ScribbleLabels.identify(view, "aere.threadDelete", label: question)
        cancelButton.target = self
        cancelButton.action = #selector(cancelPressed)
        cancelButton.keyEquivalent = "\u{1b}"
        deleteButton.target = self
        deleteButton.action = #selector(deletePressed)
        [questionLabel, cancelButton, deleteButton].forEach(view.addSubview)
        questionLabel.frame = NSRect(x: 14, y: 12, width: 272, height: 34)
        let h = 28 + AereTheme.compactShadowOffset
        deleteButton.frame = NSRect(x: 300 - 14 - 80, y: 52, width: 80, height: h)
        cancelButton.frame = NSRect(x: deleteButton.frame.minX - 8 - 80, y: 52, width: 80, height: h)
    }

    func show(relativeTo anchor: NSView) {
        let controller = NSViewController()
        controller.view = view
        let popover = NSPopover()
        popover.behavior = .transient
        popover.contentViewController = controller
        popover.contentSize = view.frame.size
        self.popover = popover
        popover.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .maxY)
    }

    @objc private func cancelPressed() { popover?.close() }
    @objc private func deletePressed() {
        popover?.close()
        onDelete?()
    }

    /// (Tests) Presses Delete.
    func confirm() { deletePressed() }
}
