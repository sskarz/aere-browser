//
//  ArtifactMenus.swift
//  Aere Browser
//
//  (Agent experience PR C) The artifact viewer's menus (versions, page width, Share, ···), what their items do, and the
//  toast for a new version.
//

import AereAgentKit
import AppKit
import UniformTypeIdentifiers

extension ArtifactViewerView {
    private func newMenu() -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        return menu
    }

    private func notice(_ text: String, _ kind: PageNoticeView.Kind) {
        if let onRemoteNotice { return onRemoteNotice(text, kind) }
        browser?.rootView.pageNotice.show(text, kind: kind)
    }

    // MARK: v3 ▾

    /// "v3 · t1 · Tighter hero · 12m" for each kept version, newest first; then "Make v2 the Latest" for an older one shown.
    func versionMenu() -> NSMenu? {
        guard let artifact, let version else { return nil }
        let menu = newMenu()
        if !isRemote, let lineage = AereArtifacts.lineage(of: artifact) {
            let from = NSMenuItem(title: lineage.prefix(1).uppercased() + lineage.dropFirst(), action: nil, keyEquivalent: "")
            from.isEnabled = false
            menu.addItem(from)
            menu.addItem(.separator())
        }
        for entry in allVersions.reversed() {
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
        if let remote, let remotePlace {
            Task { @MainActor [weak self] in
                if let problem = await remote.makeLatest(id, version: version, in: remotePlace) {
                    self?.notice(problem, .problem)
                } else {
                    self?.followsLatest = true
                    self?.notice("v\(version) is the latest again.", .saved)
                    self?.refreshBar()
                }
            }
            return
        }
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
        if let remote, let remotePlace {
            if artifact.kind.isDesign {
                let exports: [(String, String)] = (artifact.kind == .slides ? [("PowerPoint", "pptx")] : [("PNG", "png")]) + [("PDF", "pdf"), ("ZIP", "zip")]
                for (title, ext) in exports {
                    menu.addAction("Save as \(title)…", "aere.menu.artifact.save.\(ext)") { [weak self] in
                        self?.saveRemote(artifact, shown, file: ArtifactRules.exportFile(ext), ext: ext, title: title, remote: remote, place: remotePlace)
                    }
                }
            } else {
                let ext = (shown.entry as NSString).pathExtension.lowercased()
                let title = ["html": "HTML", "htm": "HTML", "md": "Markdown", "mmd": "Mermaid", "svg": "SVG"][ext] ?? "File"
                menu.addAction("Save as \(title)…", "aere.menu.artifact.save.\(ext)") { [weak self] in
                    self?.saveRemote(artifact, shown, file: shown.entry, ext: ext, title: title, remote: remote, place: remotePlace)
                }
            }
            return menu
        }
        menu.addAction(ArtifactExport.copyTitle(artifact, entry: shown.entry), "aere.menu.artifact.copy") { [weak self] in
            Task { @MainActor in
                let frame = self?.pickedFrame
                let copied = await ArtifactExport.copy(artifact, version: self?.shownVersion ?? shown, frame: frame?.file)
                self?.notice(copied ? "Copied \(frame?.name ?? artifact.title)." : "That version’s file is missing.", copied ? .saved : .problem)
            }
        }
        menu.addItem(.separator())
        for format in ArtifactExport.formats(artifact, version: shown, fileCount: fileCount) {
            let item = menu.addAction("Save as \(format.title(artifact.kind))…", "aere.menu.artifact.save.\(format.rawValue)") { [weak self] in
                self?.save(artifact, shown, as: format)
            }
            item.isEnabled = !(format.needsView && artifact.kind != .image && !artifact.kind.isDesign) || surface.webView != nil
        }
        menu.addItem(.separator())
        menu.addAction("Show in Finder", "aere.menu.artifact.reveal") { ArtifactExport.reveal(artifact, version: shown) }
        return menu
    }

    private func saveRemote(_ artifact: AereArtifact, _ version: AereArtifactVersion, file: String, ext: String, title: String,
                            remote: RemoteArtifactStore, place: UUID) {
        let name = PageOutput.suggestedFilename(title: artifact.title, url: nil, pathExtension: ext)
        let types = ext.isEmpty ? [] : [UTType(filenameExtension: ext)].compactMap { $0 }
        let request = SavePanelRequest(purpose: .artifact, suggestedFilename: name, allowedContentTypes: types, directory: nil, title: "Save as \(title)")
        AereAppController.shared.engine.presentSavePanel(request, for: window) { [weak self] url in
            guard let url else { return }
            Task { @MainActor [weak self] in
                guard let loaded = await remote.fetchFile(artifact.id, version: version.version, file: file, in: place) else {
                    self?.notice("That file couldn’t be fetched from \(remote.machineName).", .problem)
                    return
                }
                do {
                    try await Task.detached(priority: .userInitiated) { try loaded.data.write(to: url, options: .atomic) }.value
                    self?.notice("Saved \(url.lastPathComponent).", .saved)
                } catch {
                    self?.notice(error.localizedDescription, .problem)
                }
            }
        }
    }

    func save(_ artifact: AereArtifact, _ version: AereArtifactVersion, as format: ArtifactExport.Format) {
        ArtifactExport.save(artifact, version: version, as: format, frame: pickedFrame, webView: surface.webView, window: window) { [weak self] outcome in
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
        var own: [ItemMenu.Entry] = []
        let canPin = !isRemote || remote?.canPinArtifacts == true
        if canPin {
            let pinned = artifact.pinned
            own.append(.action(.init(pinned ? "Unpin" : "Pin", "aere.menu.artifact.pin") { [weak self] in
                guard let self else { return }
                if let remote = self.remote, let remotePlace = self.remotePlace {
                    Task { @MainActor [weak self] in
                        if let problem = await remote.setPinned(artifact.id, !pinned, in: remotePlace) {
                            self?.notice(problem, .problem)
                        }
                        self?.refreshBar()
                    }
                } else {
                    AereArtifacts.setPinned(artifact.id, !pinned)
                }
            }))
        }
        own.append(.action(.init("Duplicate", "aere.menu.artifact.duplicate") { [weak self] in self?.duplicate() }))
        var menu = ItemMenu(own: own,
                            rename: .init("Rename…", "aere.menu.artifact.rename") { [weak self] in self?.beginRename() },
                            delete: [.init("Delete Artifact", "aere.menu.artifact.delete") { [weak self] in
                                guard let self else { return }
                                if let remote = self.remote, let remotePlace = self.remotePlace {
                                    let alert = NSAlert()
                                    alert.messageText = "Delete \u{201C}\(artifact.title)\u{201D}?"
                                    alert.informativeText = "It and all of its versions are removed from \(remote.machineName)."
                                    alert.addButton(withTitle: "Delete")
                                    alert.addButton(withTitle: "Cancel")
                                    alert.alertStyle = .warning
                                    let deleteRun = {
                                        Task { @MainActor [weak self] in
                                            if let problem = await remote.delete(artifact.id, in: remotePlace) {
                                                self?.notice(problem, .problem)
                                            } else {
                                                self?.onRemoteDeleted?()
                                                self?.onClose?()
                                            }
                                        }
                                    }
                                    if let window = self.window {
                                        alert.beginSheetModal(for: window) { response in
                                            if response == .alertFirstButtonReturn { MainActor.assumeIsolated { deleteRun() } }
                                        }
                                    } else {
                                        deleteRun()
                                    }
                                } else {
                                    self.browser?.deleteArtifact(artifact.id)
                                }
                            }])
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
            menu.own.append(.submenu(title: "Page Errors (\(errors.count))", identifier: "aere.menu.artifact.errors", list))
        }
        return menu.build()
    }

    /// A new artifact with the version on screen as its v1; the viewer shows it.
    func duplicate() {
        guard let artifact, let shown = shownVersion else { return }
        if let remote, let remotePlace {
            Task { @MainActor [weak self] in
                if let problem = await remote.duplicate(artifact.id, in: remotePlace) {
                    self?.notice(problem, .problem)
                } else {
                    self?.notice("Duplicated on \(remote.machineName).", .saved)
                }
            }
            return
        }
        Task { @MainActor [weak self] in
            do {
                let copy = try await AereArtifacts.duplicate(artifact, shown)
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

extension AereArtifacts {
    /// A new artifact with that version as its v1.
    static func duplicate(_ artifact: AereArtifact, _ version: AereArtifactVersion, as id: UUID = UUID()) async throws -> AereArtifact {
        let storage = storage
        let payload = try await Task.detached {
            try ArtifactFiles.payload(of: artifact.id, version: version.version, entry: version.entry, storage: storage)
        }.value
        let suffix = " copy", title = String(artifact.title.prefix(ArtifactLimits.titleCharacters - suffix.count)) + suffix
        return try await create(title: title, kind: artifact.kind, summary: artifact.summary, payload: payload, by: .person(for: artifact), id: id)
    }
}

extension ArtifactMaker {
    /// The person changing an artifact themself ("by you"); it stays with the chat that made it.
    static func person(for artifact: AereArtifact) -> ArtifactMaker {
        ArtifactMaker(profileID: artifact.profileID, projectID: artifact.projectID, chatKey: artifact.chatKey, label: "you", agent: "")
    }
}

// MARK: - Updated

/// "Updated to v4 by t1 · “Tighter hero”" with Undo, at the bottom of the viewer.
final class ArtifactUpdatedToast: UndoToastView {
    convenience init() {
        self.init(identifier: "aere.artifactUpdatedToast", label: "Artifact updated", undoIdentifier: "aere.artifactUpdatedToast.undo",
                  seedName: "artifactUpdatedToast")
    }
}
