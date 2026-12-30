//
//  ArtifactMenus.swift
//  Aere Browser
//
//  (Agent experience PR C) The artifact viewer's menus (versions, page width, Share, ···), what their items do, and the
//  toast for a new version.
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
        if artifact.kind == .design, let browser, !browser.isIncognito {
            menu.addAction("Build This…", "aere.menu.artifact.build") { [weak self, weak browser] in
                browser?.buildDesign(artifact, version: self?.followsLatest == false ? shown : nil, picked: self?.pickedFrame?.file)
            }
        }
        menu.addAction("Show in Finder", "aere.menu.artifact.reveal") { ArtifactExport.reveal(artifact, version: shown) }
        return menu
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
        var menu = ItemMenu(own: [.action(.init("Duplicate", "aere.menu.artifact.duplicate") { [weak self] in self?.duplicate() })],
                            rename: .init("Rename…", "aere.menu.artifact.rename") { [weak self] in self?.beginRename() },
                            delete: [.init("Delete Artifact", "aere.menu.artifact.delete") { [weak self] in
                                self?.browser?.deleteArtifact(artifact.id)
                            }])
        if artifact.kind == .design, let project = artifact.projectID {
            let isStyle = HouseStyle.isStyle(artifact)
            menu.own.append(.action(.init(isStyle ? "Stop Using as House Style" : "Use as House Style", "aere.menu.artifact.houseStyle") {
                HouseStyle.set(isStyle ? nil : artifact.id, of: project)
            }))
        }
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
