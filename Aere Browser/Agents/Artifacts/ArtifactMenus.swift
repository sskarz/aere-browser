//
//  ArtifactMenus.swift
//  Aere Browser
//
//  (Agent experience PR C) The artifact viewer's menus (versions, page width, Share, ···), what their items do, the in-place
//  delete question and the two toasts with Undo.
//

import AppKit

extension ArtifactViewerView {
    private func newMenu() -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        return menu
    }

    private func notice(_ text: String, _ kind: PageNoticeView.Kind) { browser?.rootView.pageNotice.show(text, kind: kind) }

    // MARK: v3 ▾

    /// "v3 · t1 · Tighter hero · 12m" for each kept version, newest first; then "Make v2 the Latest" for an older one shown.
    func versionMenu() -> NSMenu? {
        guard let artifact, let version else { return nil }
        let menu = newMenu()
        for entry in AereArtifacts.versions(of: artifact.id).reversed() {
            let number = entry.version
            var parts = ["v\(number)", entry.madeBy]
            if !entry.note.isEmpty { parts.append(entry.note) }
            parts.append(AgentsSideRowView.ago(entry.createdAt))
            let item = menu.addAction(parts.joined(separator: " · "), "aere.menu.artifact.version.\(number)") { [weak self] in self?.pick(number) }
            item.state = number == version ? .on : .off
        }
        menu.addItem(.separator())
        let older = version != artifact.latestVersion
        let make = menu.addAction(older ? "Make v\(version) the Latest" : "This Is the Latest", "aere.menu.artifact.makeLatest") { [weak self] in
            self?.makeShownLatest()
        }
        make.isEnabled = older
        return menu
    }

    /// Copies the version on screen forward as a new one ("Back to v2"), and follows it.
    func makeShownLatest() {
        guard let artifact, let version, version != artifact.latestVersion else { return }
        let id = artifact.id
        Task { @MainActor [weak self] in
            do {
                switch try await AereArtifacts.makeLatest(id, version: version, by: .person(for: artifact)) {
                case .saved(_, let number):
                    if self?.artifactID == id { self?.pick(number) }
                    self?.notice("v\(version) is the latest again, as v\(number).", .saved)
                case .unchanged(let current):
                    if self?.artifactID == id { self?.pick(current.latestVersion) }
                    self?.notice("v\(current.latestVersion) is already the same as v\(version).", .info)
                }
            } catch let refusal as ArtifactRefusal {
                self?.notice(refusal.text, .problem)
            } catch {
                self?.notice(error.localizedDescription, .problem)
            }
        }
    }

    // MARK: Fit ▾

    func widthMenu() -> NSMenu? {
        let menu = newMenu()
        menu.addAction("Fit", "aere.menu.artifact.width.fit") { [weak self] in self?.setPageWidth(nil) }.state = pageWidth == nil ? .on : .off
        for width in PageWidth.allCases {
            let name = width.title
            menu.addAction("\(name) · \(Int(width.rawValue))", "aere.menu.artifact.width.\(name.lowercased())") { [weak self] in
                self?.setPageWidth(width)
            }.state = pageWidth == width ? .on : .off
        }
        return menu
    }

    // MARK: Share ▾

    /// `fileCount`: the files of the version on screen (looked up off the main thread, `sharePressed`).
    func shareMenu(fileCount: Int) -> NSMenu? {
        guard let artifact, let shown = shownVersion else { return nil }
        let menu = newMenu()
        menu.addAction(ArtifactExport.copyTitle(artifact, entry: shown.entry), "aere.menu.artifact.copy") { [weak self] in
            Task { @MainActor in
                let copied = await ArtifactExport.copy(artifact, version: shown)
                self?.notice(copied ? "Copied \(artifact.title)." : "That version’s file is missing.", copied ? .saved : .problem)
            }
        }
        menu.addItem(.separator())
        for format in ArtifactExport.formats(artifact, version: shown, fileCount: fileCount) {
            let item = menu.addAction("Save as \(format.title)…", "aere.menu.artifact.save.\(format.rawValue)") { [weak self] in
                self?.save(artifact, shown, as: format)
            }
            item.isEnabled = !(format.needsView && artifact.kind != .image) || surface.webView != nil
        }
        menu.addItem(.separator())
        menu.addAction("Show in Finder", "aere.menu.artifact.reveal") { ArtifactExport.reveal(artifact, version: shown) }
        return menu
    }

    private func save(_ artifact: AereArtifact, _ version: AereArtifactVersion, as format: ArtifactExport.Format) {
        ArtifactExport.save(artifact, version: version, as: format, webView: surface.webView, window: window) { [weak self] outcome in
            switch outcome {
            case .saved(let url): self?.notice("Saved \(url.lastPathComponent).", .saved)
            case .failed(let why): self?.notice(why, .problem)
            case .cancelled: break
            }
        }
    }

    // MARK: ···

    /// What the page logged: what the view saw, else what is kept for the latest version.
    var shownErrors: [String] {
        if !errors.isEmpty { return errors }
        guard followsLatest, let artifactID else { return [] }
        return ArtifactMCPTools.pageErrors[artifactID] ?? []
    }

    func moreMenu() -> NSMenu? {
        guard let artifact else { return nil }
        let menu = newMenu()
        menu.addAction("Rename", "aere.menu.artifact.rename") { [weak self] in self?.beginRename() }
        menu.addAction("Duplicate", "aere.menu.artifact.duplicate") { [weak self] in self?.duplicate() }
        let errors = shownErrors
        if !errors.isEmpty {
            let list = newMenu()
            for (index, error) in errors.prefix(20).enumerated() {
                let line = AgentAttentionCaption.singleLine(error, limit: 120)
                list.addAction(line, "aere.menu.artifact.error.\(index)") {}.isEnabled = false
            }
            list.addItem(.separator())
            list.addAction("Copy Errors", "aere.menu.artifact.errors.copy") {
                let board = URLCopier.pasteboard
                board.clearContents()
                board.setString(errors.joined(separator: "\n"), forType: .string)
            }
            menu.addSubmenu("Page Errors (\(errors.count))", "aere.menu.artifact.errors", list)
        }
        menu.addItem(.separator())
        menu.addAction("Delete Artifact…", "aere.menu.artifact.delete") { [weak self] in
            self?.browser?.deleteArtifactAsking(artifact.id)
        }
        return menu
    }

    /// A new artifact with the version on screen as its v1; the viewer shows it.
    func duplicate() {
        guard let artifact, let shown = shownVersion else { return }
        let storage = AereArtifacts.storage
        Task { @MainActor [weak self] in
            do {
                let payload = try await Task.detached {
                    try ArtifactFiles.payload(of: artifact.id, version: shown.version, entry: shown.entry, storage: storage)
                }.value
                let suffix = " copy"
                let title = String(artifact.title.prefix(ArtifactLimits.titleCharacters - suffix.count)) + suffix
                let copy = try await AereArtifacts.create(title: title, kind: artifact.kind, summary: artifact.summary,
                                                          payload: payload, by: .person(for: artifact))
                guard let self else { return }
                self.notice("Made \(copy.handle), a copy of \(artifact.handle).", .saved)
                if self.place == .tab { self.browser?.openArtifactTab(copy.id) } else { self.show(copy.id) }
            } catch let refusal as ArtifactRefusal {
                self?.notice(refusal.text, .problem)
            } catch {
                self?.notice(error.localizedDescription, .problem)
            }
        }
    }
}

extension ArtifactMaker {
    /// The person changing an artifact themself ("by you"); it stays with the chat that made it.
    static func person(for artifact: AereArtifact) -> ArtifactMaker {
        ArtifactMaker(profileID: artifact.profileID, projectID: artifact.projectID, chatKey: artifact.chatKey, label: "you", agent: "")
    }
}

// MARK: - Deleting

/// "Delete a4 and its 3 versions?  [Cancel] [Delete]" in a small popover where the delete was asked for.
@MainActor
final class ArtifactDeleteConfirm: NSObject {
    let view = FlippedView(frame: NSRect(x: 0, y: 0, width: 300, height: 92))
    let questionLabel: NSTextField
    let cancelButton: ScribbleNSButton
    let deleteButton: ScribbleNSButton
    var onDelete: (() -> Void)?
    private var popover: NSPopover?

    static func question(_ artifact: AereArtifact) -> String {
        let count = AereArtifacts.versions(of: artifact.id).count
        return count > 1 ? "Delete \(artifact.handle) and its \(count) versions?" : "Delete \(artifact.handle) · \(artifact.title)?"
    }

    init(question: String) {
        questionLabel = ScribbleLabels.body(question, size: 13, swatch: .ink, weight: .semibold)
        questionLabel.maximumNumberOfLines = 2
        questionLabel.lineBreakMode = .byWordWrapping
        cancelButton = .make("Cancel", identifier: "aere.artifactDelete.cancel", target: nil, action: nil)
        deleteButton = .make("Delete", identifier: "aere.artifactDelete.confirm", style: .primary, target: nil, action: nil)
        deleteButton.faceSwatch = .accent
        super.init()
        ScribbleLabels.identify(view, "aere.artifactDelete", label: question)
        cancelButton.target = self
        cancelButton.action = #selector(cancelPressed)
        cancelButton.keyEquivalent = "\u{1b}"
        deleteButton.target = self
        deleteButton.action = #selector(deletePressed)
        [questionLabel, cancelButton, deleteButton].forEach(view.addSubview)
        questionLabel.frame = NSRect(x: 14, y: 12, width: 272, height: 34)
        let height = 28 + AereTheme.compactShadowOffset
        deleteButton.frame = NSRect(x: 300 - 14 - 80, y: 52, width: 80, height: height)
        cancelButton.frame = NSRect(x: deleteButton.frame.minX - 8 - 80, y: 52, width: 80, height: height)
    }

    func show(relativeTo rect: NSRect, of anchor: NSView) {
        let controller = NSViewController()
        controller.view = view
        let popover = NSPopover()
        popover.behavior = .transient
        popover.contentViewController = controller
        popover.contentSize = view.frame.size
        self.popover = popover
        popover.show(relativeTo: rect, of: anchor, preferredEdge: .maxY)
    }

    @objc private func cancelPressed() { popover?.close() }
    @objc private func deletePressed() {
        popover?.close()
        onDelete?()
    }

    /// (Tests) Presses Delete.
    func confirm() { deletePressed() }
}

/// "Deleted Pricing page" with Undo, at the bottom of the page card.
final class ArtifactDeletedToast: UndoToastView {
    convenience init() {
        self.init(identifier: "aere.artifactDeletedToast", label: "Artifact deleted", undoIdentifier: "aere.artifactDeletedToast.undo",
                  seedName: "artifactDeletedToast")
    }
}

/// "Updated to v4 by t1 · “Tighter hero”" with Undo, at the bottom of the viewer.
final class ArtifactUpdatedToast: UndoToastView {
    convenience init() {
        self.init(identifier: "aere.artifactUpdatedToast", label: "Artifact updated", undoIdentifier: "aere.artifactUpdatedToast.undo",
                  seedName: "artifactUpdatedToast")
    }
}
