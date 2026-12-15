//
//  ArtifactShelfMenu.swift
//  Aere Browser
//
//  (Agent experience PR C) The right-click menu every artifact card has (the shelf, the grid, Library ▸ Artifacts):
//  Open, Open in Tab, Delete artifact…
//

import AppKit

extension BrowserWindowController {
    /// Nil once the artifact is gone.
    func artifactCardMenu(_ id: UUID) -> NSMenu? {
        guard AereArtifacts.artifact(id) != nil else { return nil }
        // Where the menu opens: the delete question points there.
        let place = window.map { NSRect(origin: $0.mouseLocationOutsideOfEventStream, size: .zero).insetBy(dx: -1, dy: -1) }
        let menu = NSMenu()
        menu.autoenablesItems = false
        menu.addAction("Open", "aere.menu.artifact.open") { [weak self] in self?.openArtifact(id) }
        menu.addAction("Open in Tab", "aere.menu.artifact.openInTab") { [weak self] in self?.openArtifactTab(id) }
        menu.addItem(.separator())
        menu.addAction("Delete artifact…", "aere.menu.artifact.delete") { [weak self] in self?.deleteArtifactAsking(id, at: place) }
        return menu
    }
}
