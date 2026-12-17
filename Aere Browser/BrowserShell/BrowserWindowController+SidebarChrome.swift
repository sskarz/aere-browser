//
//  BrowserWindowController+SidebarChrome.swift
//  Aere Browser
//
//  (2026-12-17, "no pop-in when switching Spaces") The chrome the sidebar will show once a Space is current
//  (SidebarChrome.swift): the Space slide's preview wears it from its first frame, so the Group Tabs mark, the
//  mini-player, the update card, the extension buttons, the developer bar and the pill's glyphs are already there and
//  in place when the slide lands. Each part asks the same question the window asks for the real sidebar after a switch
//  (`refreshTidyButton`, `updatePageAIControls`, `updateTranslateButton`, `updateDevMode`, `refreshExtensionsToolbar`,
//  `updateMediaControls`), of the target Space and its selection instead of the current ones.
//

import AppKit
import Foundation

extension BrowserWindowController {
    /// What the sidebar shows around its rows once `space` is current with `selected` selected.
    func sidebarChrome(for space: Space, selected: UUID?) -> SidebarChrome {
        var chrome = SidebarChrome()
        let settings = AereSettings.shared
        let item = selected.flatMap { workspace.items[$0] }
        // A project Space opening on its Agents side shows the project's page: its selected tab's tools go.
        let projectPage = showsProjectPage(space)
        let tab = item.flatMap { workspace.tab(for: $0) }
        let pageTab = projectPage ? nil : tab
        let onPaper = item?.kind == .easel || item?.kind == .note
        let locked = privateLock.isLocked

        // Group Tabs (window-wide: the same in every Space).
        chrome.tidyAvailable = !isIncognito && settings.aiFeatureSwitch(.tidyTabs)
        chrome.tidyWorking = tidy.isRunning

        // The pill's glyphs follow the page that will be in front.
        let hasPage = tab != nil && !onPaper
        chrome.summariseOffered = !isIncognito && settings.aiFeatureEnabled(.summarise) && hasPage
        chrome.readerAvailable = pageTab?.state.isReaderAvailable ?? false
        chrome.siteSettingsEnabled = Workspace.origin(of: pageTab?.state.url) != nil
        chrome.translateOffered = (pageTab.map { translation?.offersTranslation($0) ?? false } ?? false) && item?.kind != .easel
        chrome.translatePhase = pageTab?.state.translation.phase ?? .original
        let developerURL = locked || onPaper || projectPage ? nil : tab?.state.url
        chrome.developerPage = DevMode.isActive(url: developerURL, profileID: space.profileID, isIncognito: isIncognito)
        chrome.developerURL = developerURL

        // Extension buttons: the profile of that Space, the page in front.
        let manager = AereAppController.shared.contentServices?.extensions
        let records = isIncognito ? (manager?.loadedPrivateRecords() ?? [])
            : (manager?.loadedRecords(for: space.profileID) ?? [])
        chrome.extensions = records.map { record in
            manager?.toolbarEntry(for: record.id, name: record.name, tab: tab as? WebKitTab, inPrivate: isIncognito)
                ?? ExtensionToolbarEntry(id: record.id, name: record.name)
        }

        // The mini-player: what isn't displayed there, with a video that leaves the card already in the miniplayer.
        let displayed: Set<UUID> = {
            guard let selected else { return [] }
            if let group = workspace.splitGroup(containing: selected), group.spaceID == space.id { return Set(group.itemIDs) }
            return [selected]
        }()
        let leaving = isAwayFromScreen ? [] : Set(displayedItemIDs).subtracting(displayed)
        let popping = leaving.first {
            autoPictureInPicture.popsIntoMiniplayer(whenLeaving: $0, workspace: workspace, enabled: settings.autoPictureInPicture)
        }
        chrome.media = mediaCard(displayed: displayed, poppingOut: popping)

        // Leaving a project's Agents side puts its desk away: the pane stays lit only if it was open beside the page.
        let leavesDesk = hasAgentPaneController && agentPaneController.isDesk && space.id != currentSpaceID
        // (2026-12-17) Arriving at a project's page opens the desk: the pane is lit.
        chrome.agentPaneOpen = space.id != currentSpaceID && showsProjectPage(space) ? true
            : leavesDesk ? agentPaneController.returnsBesideWhenLeavingDesk : rootView.sidebar.agentButton.isPaneOpen
        return chrome
    }
}
