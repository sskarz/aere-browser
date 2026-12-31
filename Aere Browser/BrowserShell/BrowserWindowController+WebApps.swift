//
//  BrowserWindowController+WebApps.swift
//  Aere Browser
//
//  (Apps 2026-12-10) "Add to Dock…" and "Manage Web Apps" in a browser window: the Command Bar commands
//  (`AppCommand.addToDock`, `.manageWebApps`), the tab row's and the page's right-click item `aere.menu.addToDock`,
//  and the two cards (see Features/WebApps/). Refused in incognito and for pages that aren't http(s), with a notice in
//  the page card (`aere.pageNotice`); with an Easel or Note selected the command isn't offered (a selected-page
//  command, like Duplicate Tab).
//

import AppKit
import Foundation

extension BrowserWindowController {
    /// "Add to Dock…" for the page of `itemID` (nil: the selected tab). Opens `aere.webAppCard` at once with the
    /// page's title and icon, then fills in what the site's manifest says.
    func addToDock(itemID: UUID? = nil) {
        commandBar.dismiss()
        let center = WebAppCenter.shared
        guard !isIncognito else {
            center.refusedAddRequests += 1
            rootView.pageNotice.show("Private windows can't add web apps to the Dock.", kind: .problem)
            return
        }
        if let itemID, itemID != selectedItemID, workspace.items[itemID]?.kind == .tab { selectTab(id: itemID) }
        guard let id = itemID ?? selectedTabID, let item = workspace.items[id], item.kind == .tab,
              let tab = workspace.tab(for: item) else {
            center.refusedAddRequests += 1
            return
        }
        guard let url = Workspace.pageOnScreenURL(of: tab) ?? tab.state.url ?? item.url, WebAppManifestParser.isWeb(url) else {
            center.refusedAddRequests += 1
            rootView.pageNotice.show("Only web pages can be added to the Dock.", kind: .problem)
            return
        }
        let profileID = item.profileID
        let title = WebAppManifestParser.cleanName(tab.state.title) ?? url.host(percentEncoded: false) ?? "Web App"
        let quick = WebAppDraft(profileID: profileID, name: title, startURL: WebAppManifestParser.withoutFragment(url),
                                scope: WebAppManifestParser.directory(of: url), themeColor: nil,
                                iconPNG: WebAppCenter.initialPNG(for: title), iconSource: .initial, siteIconPNG: nil,
                                siteIconSource: nil, manifestURL: nil, notes: [])
        let card = WebAppCard(draft: quick, ready: false)
        card.onChooseIcon = { await center.chooseIconFile() }
        card.onCancel = { [weak self] in self?.dismissOverlay() }
        card.onAdd = { [weak self, weak card] draft, name in
            guard let self, let card else { return }
            guard let app = center.create(from: draft, name: name) else {
                AereSound.beep()
                card.addFailed()
                card.nameBox.field.stringValue = draft.name
                return
            }
            self.dismissOverlay()
            self.rootView.pageNotice.show("Added “\(app.name)”. To keep it in the Dock, drag it there from Applications ▸ Aere Web Apps.",
                                          kind: .saved, duration: 10)
        }
        presentCard(card, .centered)
        Task { [weak card] in
            let found = await center.discover(tab: tab, profileID: profileID)
            guard let card, card.window != nil else { return }
            // Nothing found (the tab changed): the quick draft stands, and a waiting Add goes ahead.
            card.apply(found ?? card.draft, ready: true)
        }
    }

    /// `aere.webAppsCard`: the current profile's web apps.
    func showWebApps() {
        commandBar.dismiss()
        guard !isIncognito else {
            WebAppCenter.shared.refusedAddRequests += 1
            return
        }
        let center = WebAppCenter.shared
        let profileID = currentSpace.profileID
        let card = WebAppsCard()
        let loadMissingIcons = { [weak card] (records: [WebAppRecord]) in
            let missing = records.filter { center.cachedIconImage(of: $0) == nil }
            guard !missing.isEmpty else { return }
            let task = Task { @MainActor [weak card] in
                for record in missing {
                    let image = await center.iconImage(of: record)
                    guard let card, card.window != nil else { return }
                    if let image { card.setIcon(image, for: record.id) }
                }
            }
            center.trackIconWork(task)
        }
        let reload = { [weak card] in
            let records = center.apps(of: profileID)
            card?.reload(records) { center.cachedIconImage(of: $0) }
            loadMissingIcons(records)
        }
        reload()
        card.onOpen = { id in center.open(id) }
        card.onRename = { id, name in
            let renamed = center.rename(id, to: name)
            return renamed
        }
        card.onChangeIcon = { [weak card] id in
            guard let url = center.pickIconFileURL() else { return }
            let token = center.beginIconPick(for: id)
            let task = Task { @MainActor [weak card] in
                let result = await Task.detached(priority: .userInitiated) { () -> (Data, NSImage?)? in
                    guard let png = WebAppCenter.readAndDecodeChosenIcon(at: url) else { return nil }
                    return (png, WebAppCenter.decodeDisplayImage(png))
                }.value
                guard center.isCurrentIconPick(token, for: id), let (png, image) = result else { return }
                center.setIcon(id, png: png, image: image)
                card?.setIcon(image, for: id)
            }
            center.trackIconWork(task)
        }
        card.onReveal = { id in center.revealLauncher(id) }
        card.onRemove = { id in
            center.remove(id)
            reload()
        }
        card.onCancel = { [weak self] in self?.dismissOverlay() }
        presentCard(card, .centered)
        // Launchers written since the list was built get their Show in Finder button. (The list isn't made again: a name being
        // typed would be lost.)
        Task { [weak card] in
            await center.waitUntilIdle(timeout: 5)
            card?.refreshRevealButtons()
        }
    }

    /// The tab row's "Add to Dock…" (web pages, never in incognito).
    func webAppMenuEntries(for item: SidebarItem) -> [ItemMenu.Entry] {
        guard !isIncognito, let url = item.tab?.state.url ?? item.url, WebAppManifestParser.isWeb(url) else { return [] }
        let id = item.id
        return [
            .action(.init("Add to Dock…", "aere.menu.addToDock") { [weak self] in self?.addToDock(itemID: id) }),
            // (Round 2 2026-12-10) Reading List from the tab row too (the page's own menu has it from the reading area).
            .action(.init("Add to Reading List", "aere.menu.addToReadingList") { [weak self] in
                guard let self else { return }
                ReadingList.add(tabID: id, in: self)
            }),
        ]
    }

    /// The page's own right-click menu: "Add to Dock…".
    func addWebAppPageMenuItem(to menu: NSMenu, for tab: WebKitTab) {
        guard !isIncognito, workspace.items[tab.id]?.kind == .tab, let url = tab.state.url, WebAppManifestParser.isWeb(url),
              menu.item(withIdentifier: "aere.menu.addToDock") == nil else { return }
        let id = tab.id
        menu.addAction("Add to Dock…", "aere.menu.addToDock") { [weak self] in self?.addToDock(itemID: id) }
    }
}
