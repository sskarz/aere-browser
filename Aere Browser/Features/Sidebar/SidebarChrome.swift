//
//  SidebarChrome.swift
//  Aere Browser
//
//  (2026-12-17, "no pop-in when switching Spaces") What a sidebar shows around its rows that `SidebarContent` doesn't
//  carry: the window's own parts (the Group Tabs mark, the mini-player, the update card, the Agent button's lit state)
//  and the parts that follow the selected page (the Summarise, Reader, Translate and Site Settings glyphs over the
//  pill, the developer bar, the extension buttons).
//
//  The Space slide's preview of the next Space's sidebar (`SpaceSlideController`) used to be built from the rows
//  alone, so all of these were missing from it and appeared in the frame the slide landed: the Group Tabs mark popped
//  in beside Today, the mini-player popped in at the bottom and pushed the list up, the pill's glyphs and the extension
//  buttons popped in at the top. The preview now wears the chrome the real sidebar will show once that Space is
//  current (`BrowserWindowController.sidebarChrome(for:selected:)`), so landing changes no pixel of the sidebar.
//

import AppKit
import Foundation

/// What a sidebar shows around its rows for one Space and selection.
struct SidebarChrome: Equatable {
    /// The mini-player's card.
    struct MediaCard: Equatable {
        var itemID: UUID
        var title: String
        var media: MediaState
        var pictureInPictureIsOurs = false
        var inMiniplayer = false
    }

    var tidyAvailable = false
    var tidyWorking = false
    var summariseOffered = false
    var readerAvailable = false
    var translateOffered = false
    var translatePhase: PageTranslationState.Phase = .original
    var siteSettingsEnabled = false
    var developerPage = false
    var developerURL: URL?
    var extensions: [ExtensionToolbarEntry] = []
    var media: MediaCard?
    var agentPaneOpen = false
}

extension SidebarView {
    /// Shows `chrome` (the Space slide's preview; the real sidebar is kept up to date by the window, part by part).
    /// Each part changes only what differs and lays the sidebar out only when a part appears, goes or changes size.
    func applyChrome(_ chrome: SidebarChrome, updateCardLike card: UpdateCardView? = nil) {
        setTidy(available: chrome.tidyAvailable, working: chrome.tidyWorking)
        setAIButton(offered: chrome.summariseOffered)
        setReaderAvailable(chrome.readerAvailable)
        if sitePermissionsButton.isEnabled != chrome.siteSettingsEnabled { sitePermissionsButton.isEnabled = chrome.siteSettingsEnabled }
        setTranslation(offered: chrome.translateOffered, phase: chrome.translatePhase)
        // A developer page's bar and pill face (nothing to do while the bar is hidden and stays hidden).
        if !(devModeBar.isHidden && !chrome.developerPage) {
            setDevMode(active: chrome.developerPage, url: chrome.developerURL)
        }
        let toolbarHeight = extensionsToolbar.preferredHeight
        extensionsToolbar.setExtensions(chrome.extensions)
        if extensionsToolbar.preferredHeight != toolbarHeight { needsLayout = true }
        if let card = chrome.media {
            let height = mediaControls.preferredHeight
            mediaControls.apply(title: card.title, media: card.media, pictureInPictureIsOurs: card.pictureInPictureIsOurs,
                                inMiniplayer: card.inMiniplayer)
            if mediaControls.isHidden {
                mediaControls.isHidden = false
                needsLayout = true
            } else if mediaControls.preferredHeight != height {
                needsLayout = true
            }
        } else if !mediaControls.isHidden {
            mediaControls.isHidden = true
            needsLayout = true
        }
        if let card {
            let wasHidden = updateCard.isHidden
            updateCard.mirror(card)
            if wasHidden != updateCard.isHidden { needsLayout = true }
        }
        agentButton.isPaneOpen = chrome.agentPaneOpen
    }
}
