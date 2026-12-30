//
//  BrowserWindowController+Artifacts.swift
//  Aere Browser
//
//  (Agent experience PR C) The window's side of artifacts: the viewer beside the chat, the artifact's own tab, and
//  deleting one (at once, with 8 s to undo: `ArtifactDeletion`).
//

import AppKit

extension BrowserWindowController {
    /// A chat fills the window, so an artifact can show beside it.
    var showsArtifactsBesideChat: Bool {
        isShowingAgentChat && showsProjectDesk && projectDeskStorage?.superview != nil
    }

    /// The viewer beside the chat, while it shows.
    var artifactViewer: ArtifactViewerView? { showsArtifactsBesideChat ? projectDeskStorage?.viewer : nil }

    /// The zoom keys on a design in front (beside the chat, or its own tab): the canvas, 0 shows all of it. False: there is none.
    func zoomDesign(_ direction: Int) -> Bool {
        let viewer = isShowingAgentChat ? artifactViewer : (selectedTab as? ArtifactTab)?.viewer
        guard peek == nil, let canvas = viewer?.surface.canvas else { return false }
        canvas.call(direction == 0 ? "aereCanvas.fit()" : direction > 0 ? "aereCanvas.zoom(1.25)" : "aereCanvas.zoom(0.8)")
        return true
    }

    /// The artifact, when this window may show it (its profile's; never in a private window).
    private func artifactForWindow(_ id: UUID) -> AereArtifact? {
        guard !isIncognito, let artifact = AereArtifacts.artifact(id) else {
            rootView.pageNotice.show(isIncognito ? "Artifacts aren’t available in private windows." : "That artifact was deleted.", kind: .problem)
            return nil
        }
        guard artifact.profileID == currentSpace.profileID else {
            rootView.pageNotice.show("That artifact is in another profile.", kind: .problem)
            return nil
        }
        return artifact
    }

    /// Opens an artifact beside the chat (where no chat fills the window: in its own tab). Every Open button, shelf and
    /// grid card, and a tool call with `open: true` comes here.
    func openArtifact(_ id: UUID, version: Int? = nil) {
        guard let artifact = artifactForWindow(id) else { return }
        guard showsArtifactsBesideChat else {
            openArtifactTab(id)
            if let version, let tab = selectedTab as? ArtifactTab, tab.artifactID == id { tab.viewer?.show(id, version: version) }
            return
        }
        let desk = projectDesk
        desk.settling { showArtifact(artifact, version: version, on: desk) }
    }

    private func showArtifact(_ artifact: AereArtifact, version: Int?, on desk: ProjectDeskView) {
        let viewer = desk.showViewer()
        viewer.profileID = artifact.profileID
        viewer.onClose = { [weak self] in self?.closeArtifactViewer() }
        viewer.onOpenInTab = { [weak self] id in
            self?.closeArtifactViewer()
            self?.openArtifactTab(id)
        }
        desk.layoutSubtreeIfNeeded()
        viewer.show(artifact.id, version: version)
        refreshProjectDesk()
    }

    /// Opens (or selects) the artifact's own tab, `aere://artifact/<project>/<id>`.
    func openArtifactTab(_ id: UUID) {
        guard let artifact = artifactForWindow(id) else { return }
        openAereAddress(artifact.tabURL)
    }

    /// An `aere://` address (typed, or an artifact's own): the tab already showing it, else a new one.
    func openAereAddress(_ url: URL) {
        let target = ArtifactAddress(url)?.resolve(profileID: currentSpace.profileID)?.tabURL ?? url
        let open = workspace.visibleTabItems(in: currentSpace).first { item in
            (item.tab?.state.url ?? item.url)?.absoluteString == target.absoluteString
        }
        if let open {
            showTabsSide(forOwnTab: open.id)
            selectTab(id: open.id)
        } else {
            openTab(url: target)
        }
        focusSelectedContent()
    }

    func closeArtifactViewer() {
        guard let desk = projectDeskStorage, desk.viewer != nil else { return }
        let hadFocus = (window?.firstResponder as? NSView).map { $0.isDescendant(of: desk.viewer!) } ?? false
        desk.settling {
            desk.closeViewer()
            refreshProjectDesk()
        }
        if hadFocus, hasAgentPaneController { agentPaneController.focusLastComposer() }
    }

    /// Esc in the viewer: its rename field first, then the viewer. Called after the page's own fields and cards and before
    /// going back from a thread.
    func artifactViewerEscape() -> Bool {
        if !isShowingAgentChat, let viewer = (selectedTab as? ArtifactTab)?.viewer, viewer.playing != nil {
            viewer.endPlay()
            return true
        }
        guard let viewer = artifactViewer else { return false }
        if viewer.comments.escape() { return true }
        if viewer.playing != nil {
            viewer.endPlay()
            return true
        }
        // A design's canvas ends what it is in the middle of first (typing, a tool, what is picked), and says when nothing is left.
        if designTakesEscape { return false }
        if viewer.isRenaming { viewer.endRename(commit: false) } else { closeArtifactViewer() }
        return true
    }

    /// The keyboard is in a design's canvas: Esc is for it, not for what lies around it.
    var designTakesEscape: Bool {
        guard let web = artifactViewer?.surface.canvas?.view else { return false }
        return (window?.firstResponder as? NSView)?.isDescendant(of: web) == true
    }

    // MARK: Renaming and deleting

    /// An empty name changes nothing.
    func renameArtifact(_ id: UUID, to name: String) {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let artifact = artifactForWindow(id), !name.isEmpty, name != artifact.title else { return }
        AereArtifacts.rename(id, to: name)
    }

    /// It leaves every list and view at once, with Undo; its versions and files go when the Undo is over.
    func deleteArtifact(_ id: UUID) {
        guard let artifact = artifactForWindow(id) else { return }
        ArtifactDeletion.begin(id, in: window)
        showUndoToast("Deleted \(artifact.title)", identifier: "aere.artifactDeletedToast") { ArtifactDeletion.undo(id) }
    }
}
