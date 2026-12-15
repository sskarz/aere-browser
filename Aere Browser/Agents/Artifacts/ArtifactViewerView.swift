//
//  ArtifactViewerView.swift
//  Aere Browser
//
//  (Agent experience PR C) An artifact with its 44 pt toolbar, beside the chat or filling a tab.
//

import AppKit

@MainActor
final class ArtifactViewerView: FlippedDrawnView {
    enum Place { case besideChat, tab }
    let place: Place
    let surface = ArtifactSurfaceView()
    private(set) var artifactID: UUID?

    init(place: Place) {
        self.place = place
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// Shows the artifact; `version` nil follows the latest.
    func show(_ id: UUID, version: Int? = nil) {}
}
