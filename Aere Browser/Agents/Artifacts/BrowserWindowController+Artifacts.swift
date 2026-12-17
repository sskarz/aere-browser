//
//  BrowserWindowController+Artifacts.swift
//  Aere Browser
//
//  (Agent experience PR C) The window's side of artifacts: the viewer beside the chat, the artifact's own tab, and
//  deleting one (asked in place, then 8 s to undo: `ArtifactDeletion`).
//

import AppKit

extension BrowserWindowController {
    /// (Tests) Answers the delete question instead of showing it.
    static var testArtifactDeleteAnswer: Bool?
    /// (Tests) The last delete question.
    static var lastArtifactDeleteConfirm: ArtifactDeleteConfirm?
    /// The Undo toast on screen.
    static weak var artifactDeletedToast: ArtifactDeletedToast?

    /// A chat fills the window, so an artifact can show beside it.
    var showsArtifactsBesideChat: Bool {
        isShowingAgentChat && showsProjectDesk && projectDeskStorage?.superview != nil
    }

    /// The viewer beside the chat, while it shows.
    var artifactViewer: ArtifactViewerView? { showsArtifactsBesideChat ? projectDeskStorage?.viewer : nil }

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
        let viewer = desk.showViewer()
        viewer.profileID = artifact.profileID
        viewer.onClose = { [weak self] in self?.closeArtifactViewer() }
        viewer.onOpenInTab = { [weak self] id in
            self?.closeArtifactViewer()
            self?.openArtifactTab(id)
        }
        desk.layoutSubtreeIfNeeded()
        viewer.show(id, version: version)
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
        desk.closeViewer()
        refreshProjectDesk()
        if hadFocus, hasAgentPaneController { agentPaneController.focusLastComposer() }
    }

    /// Esc in the viewer: its rename field first, then the viewer. Called after the page's own fields and cards and before
    /// going back from a thread.
    func artifactViewerEscape() -> Bool {
        guard let viewer = artifactViewer else { return false }
        if viewer.comments.escape() { return true }
        if viewer.isRenaming { viewer.endRename(commit: false) } else { closeArtifactViewer() }
        return true
    }

    // MARK: Deleting

    /// Asks in place ("Delete a4 and its 3 versions?"), hides it, and deletes it after the 8 s Undo.
    func deleteArtifactAsking(_ id: UUID, at place: NSRect? = nil) {
        guard let artifact = artifactForWindow(id) else { return }
        let confirm = ArtifactDeleteConfirm(question: ArtifactDeleteConfirm.question(artifact))
        confirm.onDelete = { [weak self] in self?.deleteArtifact(artifact) }
        Self.lastArtifactDeleteConfirm = confirm
        if let answer = Self.testArtifactDeleteAnswer {
            if answer { confirm.confirm() }
            return
        }
        guard !isTesting else { return }
        // At the card whose menu it was (`place`, in the window), under the ··· of the viewer showing it, or over the page card.
        let viewer = [artifactViewer, (selectedTab as? ArtifactTab)?.viewer].compactMap { $0 }.first { $0.artifactID == id && $0.window != nil }
        let asked = place.map { rootView.container.convert($0, from: nil) }
        if let asked, rootView.container.bounds.contains(asked) {
            confirm.show(relativeTo: asked, of: rootView.container)
        } else if let viewer {
            confirm.show(relativeTo: viewer.moreButton.bounds, of: viewer.moreButton)
        } else {
            let card = rootView.container.cardRect
            confirm.show(relativeTo: NSRect(x: card.midX - 1, y: card.midY - 1, width: 2, height: 2), of: rootView.container)
        }
    }

    private func deleteArtifact(_ artifact: AereArtifact) {
        ArtifactDeletion.begin(artifact.id, in: window)
        Self.artifactDeletedToast?.removeFromSuperview()
        let toast = ArtifactDeletedToast()
        toast.onUndo = { [weak toast] in
            toast?.removeFromSuperview()
            ArtifactDeletion.undo(artifact.id)
        }
        toast.present("Deleted \(artifact.title)", seconds: ArtifactDeletion.undoSeconds, in: rootView,
                      anchor: rootView.container.convert(rootView.container.cardRect, to: rootView))
        Self.artifactDeletedToast = toast
    }
}
