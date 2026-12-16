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
    /// Its place from the bottom (a second delete within the 8 s stacks above the first: each has its own Undo).
    var row = 0
    static let rowHeight: CGFloat = 58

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
    /// The newest Undo toast on screen.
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
        guard ProjectDeletion.begin(summary, keepCopies: keepCopies, in: window) else { return }
        let kept = keepCopies ? summary.copies.map(\.url) : []
        showDeletedToast(ProjectDeletedToastView.message(name: summary.name, keptCopies: kept.count), copies: kept) {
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
            let confirm = ProjectThreadDeleteConfirm(question: ProjectDeletion.threadQuestion(label, files: copies.reduce(0) { $0 + $1.files }))
            Self.lastThreadDeleteConfirm = confirm
            let go = { [weak self] in
                guard let self, ProjectDeletion.beginThread(key, copies: copies, in: self.window) else { return }
                self.showDeletedToast(ProjectDeletedToastView.message(name: label, keptCopies: copies.count), copies: copies.map(\.url)) {
                    ProjectDeletion.undoThread(key)
                }
            }
            if let answer = Self.testThreadDeleteAnswer {
                if answer { go() }
                return
            }
            confirm.onDelete = go
            // (Its row may have been made again while git answered: the panel then stands in.)
            let row = anchor?.window != nil ? anchor : nil
            guard !self.isTesting, let place = row ?? self.projectDeskStorage?.threadsPanel, place.window != nil else { return }
            confirm.show(relativeTo: place)
        }
    }

    func showDeletedToast(_ message: String, copies: [URL], undo: @escaping () -> Bool) {
        let toast = ProjectDeletedToastView()
        if !copies.isEmpty {
            toast.addLink("Show in Finder", identifier: "aere.projectDelete.showCopies") {
                let existing = Self.placesNow(of: copies)
                if !AereLaunchOptions.current.isXCTestHost, !existing.isEmpty { NSWorkspace.shared.activateFileViewerSelecting(existing) }
            }
        }
        let taken = Set(rootView.subviews.compactMap { ($0 as? ProjectDeletedToastView)?.row })
        toast.row = (0...).first { !taken.contains($0) } ?? 0
        let seconds = ProjectDeletion.undoSeconds
        toast.undoTitle = "Undo · \(Int(seconds.rounded()))"
        var anchor = rootView.container.convert(rootView.container.cardRect, to: rootView)
        anchor.size.height -= CGFloat(toast.row) * ProjectDeletedToastView.rowHeight
        toast.present(message, seconds: seconds, in: rootView, anchor: anchor)
        toast.onUndo = { [weak self, weak toast] in
            toast?.removeFromSuperview()
            if !undo() { self?.rootView.pageNotice.show("Already deleted", kind: .info) }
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

    /// Where the copies are: where they were until the delete is final, then in the kept folder.
    static func placesNow(of copies: [URL]) -> [URL] {
        copies.compactMap { copy in
            if FileManager.default.fileExists(atPath: copy.path) { return copy }
            return ProjectDeletion.keptPlaces[copy.path].flatMap { FileManager.default.fileExists(atPath: $0.path) ? $0 : nil }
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

    init(question: String, identifier: String = "aere.threadDelete") {
        view = FlippedView(frame: NSRect(x: 0, y: 0, width: 300, height: 92))
        questionLabel = ScribbleLabels.body(question, size: 13, swatch: .ink, weight: .semibold)
        questionLabel.maximumNumberOfLines = 4
        questionLabel.lineBreakMode = .byWordWrapping
        questionLabel.cell?.wraps = true
        cancelButton = .make("Cancel", identifier: "\(identifier).cancel", target: nil, action: nil)
        deleteButton = .make("Delete", identifier: "\(identifier).confirm", style: .primary, target: nil, action: nil)
        deleteButton.faceSwatch = .accent
        super.init()
        ScribbleLabels.identify(view, identifier, label: question)
        cancelButton.target = self
        cancelButton.action = #selector(cancelPressed)
        cancelButton.keyEquivalent = "\u{1b}"
        deleteButton.target = self
        deleteButton.action = #selector(deletePressed)
        [questionLabel, cancelButton, deleteButton].forEach(view.addSubview)
        let textHeight = max(18, ceil(questionLabel.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: 272, height: 400)).height ?? 34))
        questionLabel.frame = NSRect(x: 14, y: 14, width: 272, height: textHeight)
        let h = 28 + AereTheme.compactShadowOffset
        let y = questionLabel.frame.maxY + 14
        deleteButton.frame = NSRect(x: 300 - 14 - 80, y: y, width: 80, height: h)
        cancelButton.frame = NSRect(x: deleteButton.frame.minX - 8 - 80, y: y, width: 80, height: h)
        view.frame.size.height = y + h + 10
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
