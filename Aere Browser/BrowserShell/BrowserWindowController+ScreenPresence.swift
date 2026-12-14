//
//  BrowserWindowController+ScreenPresence.swift
//  Aere Browser
//
//  (2026-12-11) A window that leaves the screen (another macOS desktop / full-screen app, or minimized)
//  stops showing its tabs, so a playing video pops into the miniplayer as it does on a tab switch, and goes back into
//  the page when the window is on screen again. Before this, only a tab switch counted: the selected tab's web view
//  stayed in its pane, and the miniplayer never takes a web view its pane still shows (#1600).
//

import AppKit
import os

private let screenPresenceLog = Logger(subsystem: "com.sanskarthapa.Aere-Browser", category: "media")

extension BrowserWindowController {
    /// (Tests) Forces the window's "away from the screen" state; nil = read the real window and app.
    static var awayFromScreenOverride: [ObjectIdentifier: Bool] = [:]

    /// Whether the window is off screen: not on the active macOS Space, or minimized. Under the XCTest
    /// host only a test's override counts (ordered-back test windows are never moved between Spaces).
    var windowIsAwayFromScreen: Bool {
        // (2026-12-11, fullscreen fix) A video put in fullscreen moves into WebKit's own full-screen window on a new
        // macOS Space, so this window reads "not on the active Space". The video is on screen, bigger than ever: it
        // must not pop into the miniplayer, which would take it out of fullscreen at once (owner's report).
        if hasPageInElementFullscreen { return false }
        if let forced = Self.awayFromScreenOverride[ObjectIdentifier(self)] { return forced }
        if AereLaunchOptions.current.isXCTestHost { return false }
        guard let window else { return false }
        // (Review) Not when Aere is hidden: ⌘H hides the miniplayer panel too, so the video would only move into a
        // panel nobody sees.
        return window.isMiniaturized || (window.isVisible && !window.isOnActiveSpace)
    }

    /// Whether a page this window shows is in element fullscreen (its web view in WebKit's full-screen window).
    var hasPageInElementFullscreen: Bool {
        // (2026-12-14) A tab closed in fullscreen (⌘W): its page is still on its way out of WebKit's full-screen Space.
        if WebKitTab.isClosedPageLeavingFullscreen { return true }
        return displayedItemIDs.contains { id in (workspace.items[id]?.tab as? WebKitTab)?.isInElementFullscreen == true }
    }

    /// Starts following Space changes (minimize, and a window moved to another desktop, come through the window
    /// delegate), and pages entering / leaving element fullscreen.
    func startFollowingScreenPresence() {
        let workspaceCenter = NSWorkspace.shared.notificationCenter
        let names: [(NotificationCenter, Notification.Name)] = [
            (workspaceCenter, NSWorkspace.activeSpaceDidChangeNotification),
            (NotificationCenter.default, WebKitTab.elementFullscreenDidChange),
        ]
        screenPresenceObservers = names.map { center, name in
            center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.screenPresenceMayHaveChanged() }
            }
        }
    }

    func stopFollowingScreenPresence() {
        for token in screenPresenceObservers {
            NSWorkspace.shared.notificationCenter.removeObserver(token)
            NotificationCenter.default.removeObserver(token)
        }
        screenPresenceObservers = []
        Self.awayFromScreenOverride.removeValue(forKey: ObjectIdentifier(self))
    }

    /// Re-reads the state and, when it changed, refreshes the selection (which pops a video out or brings it back).
    func screenPresenceMayHaveChanged() {
        let away = windowIsAwayFromScreen
        guard away != isAwayFromScreen else { return }
        isAwayFromScreen = away
        screenPresenceLog.notice("window \(away ? "left" : "is back on", privacy: .public) the screen")
        if !away, cardLetGoWhileAway {
            // The card lets go of what it showed before showing it again: the miniplayer may have taken a page out of
            // the card meanwhile, and the card skips a tab it believes it already shows (#1600). Only after a pop-out:
            // otherwise the page would be reparented (and lose its focused field) on every return (review).
            cardLetGoWhileAway = false
            rootView.container.suppressNextTabBlend = true
            rootView.container.show(tab: nil)
            rootView.container.suppressNextTabBlend = false
        }
        refreshSelection()
    }

    /// The displayed items whose playing video should leave with the window: auto-PiP on, the window away, and the
    /// tab a pop-out candidate (or already in this window's miniplayer).
    var itemsPoppingOutWhileAway: Set<UUID> {
        guard isAwayFromScreen, AereSettings.shared.autoPictureInPicture else { return [] }
        return Set(displayedItemIDs.filter { id in
            if autoPictureInPicture.miniplayer.activeOrPendingItemID == id || autoPictureInPicture.poppedOut.contains(id) {
                return true
            }
            guard let tab = workspace.items[id]?.tab as? WebKitTab else { return false }
            // The page's "in picture in picture" flag is ignored here: it can still read true from the miniplayer's
            // own earlier presentation, and the pop-out then follows a moment later (AutoPictureInPicture's watch).
            // (Review, kept as it was) Not `pictureInPictureIsOurs`: right after the miniplayer gave a page back, the
            // flag can read true while that check already says no, and the card then kept a page the miniplayer took
            // a moment later (the return never re-showed it). A page in its own native PiP is the rare cost.
            var inline = tab.state.media
            inline?.isInPictureInPicture = false
            return AutoPictureInPicture.shouldPopOut(inline)
        })
    }

    /// A window moved to another desktop doesn't change the active Space; its occlusion changes (review).
    func windowDidChangeOcclusionState(_ notification: Notification) { screenPresenceMayHaveChanged() }
    func windowDidMiniaturize(_ notification: Notification) { screenPresenceMayHaveChanged() }
    func windowDidDeminiaturize(_ notification: Notification) { screenPresenceMayHaveChanged() }
}
