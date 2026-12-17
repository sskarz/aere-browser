//
//  LiveFolderCommands.swift
//  Aere Browser
//
//  (M14 Live Folders) The window's side: the New Live Folder card, "Make Live Folder from This Page", refresh and
//  mark-as-read commands, and the folder / row context menu entries. Incognito windows refuse them with a notice.
//

import AppKit

extension BrowserWindowController {
    /// (2026-12-10) "New Live Folder from GitHub…": the same card, opened for a repository. The Command Bar entry that
    /// calls this belongs to the shell area.
    static func showNewGitHubLiveFolder(in window: BrowserWindowController) {
        window.showNewLiveFolder(initialAddress: "github.com/")
    }

    /// The selected page's feed address (from its `<link rel="alternate">`), if it advertises one.
    var discoveredFeedURL: URL? { (selectedTab as? WebKitTab)?.state.discoveredFeedURL }

    private func refuseInIncognito() -> Bool {
        guard isIncognito || workspace.store == nil else { return false }
        refusedLiveFolderRequests += 1
        AereSound.beep()
        rootView.pageNotice.show("Feed Folders aren't available in private windows.", kind: .problem)
        return true
    }

    func runLiveFolderCommand(_ command: AppCommand) {
        switch command {
        case .newLiveFolder: showNewLiveFolder()
        case .makeLiveFolder: makeLiveFolderFromPage()
        case .refreshLiveFolders:
            guard !refuseInIncognito() else { return }
            commandBar.dismiss()
            workspace.liveFolders.refreshAll()
        case .markLiveFoldersRead:
            guard !refuseInIncognito() else { return }
            commandBar.dismiss()
            for id in workspace.liveFolders.folders.keys { workspace.liveFolders.markAllRead(in: id) }
        default: break
        }
    }

    func showNewLiveFolder(initialAddress: String = "") {
        guard !refuseInIncognito() else { return }
        commandBar.dismiss()
        let card = LiveFolderCard(initialAddress: initialAddress)
        card.hasSavedToken = GitHubTokens.store.token(for: currentSpace.profileID) != nil
        card.onCreateGitHub = { [weak self, weak card] source, token in
            guard let self else { return false }
            guard self.workspace.liveFolders.createGitHub(source, token: token, in: self.currentSpace) != nil else {
                card?.showError("That repository couldn't be used.")
                self.rootView.overlay?.needsLayout = true
                return false
            }
            self.dismissOverlay()
            return true
        }
        card.onCreate = { [weak self, weak card] address in
            guard let self else { return false }
            guard self.workspace.liveFolders.create(feedURL: address, in: self.currentSpace) != nil else {
                card?.showError("That address couldn't be used.")
                self.rootView.overlay?.needsLayout = true
                return false
            }
            self.dismissOverlay()
            return true
        }
        forgetTokenWhenAsked(card, profileID: currentSpace.profileID)
        rootView.presentOverlay(card, placement: .centered) { [weak self] in self?.dismissOverlay() }
    }

    /// Edit Feed…: the same card for a folder that exists.
    func showEditLiveFolder(_ id: UUID) {
        guard let status = workspace.liveFolders.status(for: id), let profileID = workspace.items[id]?.profileID else { return }
        commandBar.dismiss()
        let card = LiveFolderCard(editing: status.feedURL)
        card.hasSavedToken = GitHubTokens.store.token(for: profileID) != nil
        let save: (URL?, String?) -> Bool = { [weak self, weak card] url, token in
            guard let self else { return false }
            guard let url, self.workspace.liveFolders.setSource(id, to: url, token: token) else {
                card?.showError("That address couldn't be used.")
                self.rootView.overlay?.needsLayout = true
                return false
            }
            self.dismissOverlay()
            return true
        }
        card.onCreateGitHub = { source, token in save(URL(string: source.storedAddress), token) }
        card.onCreate = { address in save(LiveFeedText.link(address, relativeTo: nil), nil) }
        forgetTokenWhenAsked(card, profileID: profileID)
        rootView.presentOverlay(card, placement: .centered) { [weak self] in self?.dismissOverlay() }
    }

    private func forgetTokenWhenAsked(_ card: LiveFolderCard, profileID: UUID) {
        card.onRemoveToken = { [weak self] in
            GitHubTokens.store.setToken(nil, for: profileID)
            self?.rootView.pageNotice.show("Removed the GitHub token.", kind: .info)
        }
    }

    /// A live folder for the feed the selected page advertises; a notice when it advertises none.
    @discardableResult
    func makeLiveFolderFromPage() -> SidebarItem? {
        guard !refuseInIncognito() else { return nil }
        commandBar.dismiss()
        guard let feed = discoveredFeedURL else {
            AereSound.beep()
            rootView.pageNotice.show("This page doesn't advertise an RSS or Atom feed.", kind: .problem)
            return nil
        }
        return workspace.liveFolders.create(feedURL: feed.absoluteString, in: currentSpace)
    }

    /// Context menu entries of a Live Folder (above Rename / Delete).
    func liveFolderMenuEntries(_ id: UUID) -> [ItemMenu.Entry] {
        guard let status = workspace.liveFolders.status(for: id) else { return [] }
        return [
            .action(.init("Refresh", "aere.menu.liveFolderRefresh", isEnabled: !status.isRefreshing) { [weak self] in
                self?.workspace.liveFolders.refresh(id)
            }),
            .action(.init("Mark All Read", "aere.menu.liveFolderMarkAllRead", isEnabled: status.unread > 0) { [weak self] in
                self?.workspace.liveFolders.markAllRead(in: id)
            }),
            .action(.init("Edit Feed…", "aere.menu.liveFolderEdit") { [weak self] in self?.showEditLiveFolder(id) }),
            .action(.init(status.summary, "aere.menu.liveFolderStatus", isEnabled: false) {}),
            .separator,
        ]
    }
}
