//
//  BrowserWindowController+Artifacts.swift
//  Aere Browser
//
//  (Agent experience PR C) The window's side of artifacts: the viewer beside the chat and the artifact's own tab.
//

import AppKit

extension BrowserWindowController {
    /// Opens an artifact beside the chat (where no chat fills the window: in its own tab). Every Open button, shelf and
    /// grid card, and a tool call with `open: true` comes here.
    func openArtifact(_ id: UUID, version: Int? = nil) {}

    /// Opens (or selects) the artifact's own tab, `aere://artifact/<project>/<id>`.
    func openArtifactTab(_ id: UUID) {}

    /// Asks in place ("Delete a4 and its 3 versions?"), hides it, and deletes it after the 8 s Undo.
    func deleteArtifactAsking(_ id: UUID) {}
}
