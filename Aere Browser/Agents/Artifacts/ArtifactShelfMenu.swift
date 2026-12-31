//
//  ArtifactShelfMenu.swift
//  Aere Browser
//
//  (Agent experience PR C) The right-click menu every artifact card has (the shelf, the grid, a chat's transcript, Library ▸
//  Artifacts): Open, Open in Tab, Rename…, Delete Artifact.
//

import AppKit

extension BrowserWindowController {
    /// `card`: where the rename card shows.
    func artifactCardMenu(_ id: UUID, card: NSView? = nil) -> NSMenu? {
        artifactItemMenu(id) { [weak self, weak card] in self?.beginArtifactRename(id, at: card) }?.build()
    }

    func beginArtifactRename(_ id: UUID, at card: NSView?) {
        guard let title = AereArtifacts.artifact(id)?.title else { return }
        let place = card?.window != nil ? card : nil
        showRename("Rename Artifact", name: title, besides: place ?? rootView.container) { [weak self] name in
            guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw WorkspaceError.emptyName }
            self?.renameArtifact(id, to: name)
        }
    }

    /// Nil once the artifact is gone.
    func artifactItemMenu(_ id: UUID, rename: @escaping () -> Void) -> ItemMenu? {
        guard let artifact = AereArtifacts.artifact(id) else { return nil }
        let pinned = artifact.pinned
        return ItemMenu(open: [.init("Open", "aere.menu.artifact.open") { [weak self] in self?.openArtifact(id) },
                               .init("Open in Tab", "aere.menu.artifact.openInTab") { [weak self] in self?.openArtifactTab(id) }],
                        own: [.action(.init(pinned ? "Unpin" : "Pin", "aere.menu.artifact.pin") { AereArtifacts.setPinned(id, !pinned) })],
                        rename: .init("Rename…", "aere.menu.artifact.rename", rename),
                        delete: [.init("Delete Artifact", "aere.menu.artifact.delete") { [weak self] in self?.deleteArtifact(id) }])
    }
}
