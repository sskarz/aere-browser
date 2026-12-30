//
//  TabEngine.swift
//  Aere Browser
//
//  The seam between the browser shell and the web engine. The shell (window, sidebar, Command Bar,
//  Workspace) only talks to `BrowserTabHandle` / `TabEngine`; `WebKitTabEngine` is the System WebKit
//  implementation.
//

import AppKit
import Foundation

/// Which website data a tab uses. Persistent profiles map to `WKWebsiteDataStore(forIdentifier:)`,
/// incognito to `.nonPersistent()`.
nonisolated struct TabProfile: Sendable, Equatable {
    var id: UUID
    /// Non-nil, non-zero for persistent profiles.
    var dataStoreID: UUID?
    var isIncognito: Bool
    /// (Your Machines, step 4b) Cookies and storage of its own, in memory, in the place of the profile's: a session of another
    /// Mac's agent. `TabEngine.releaseProfile` with this id drops them.
    var guest: UUID?
    /// What the data goes by.
    var dataKey: UUID { guest ?? id }
}

/// One tab, as the shell sees it. A tab may have no live content: it was restored at launch, or hibernated
/// to free memory. Its `state` still carries the URL and title; `wake()` brings the content back.
@MainActor
protocol BrowserTabHandle: AnyObject {
    var id: UUID { get }
    var profile: TabProfile { get }
    /// Observable per-tab state (title, URL, progress, crash, failures, prompts, hibernation).
    var state: TabWebState { get }
    /// The live content view (a WKWebView), nil while hibernated/unloaded. The shell reparents it; it is
    /// never recreated on tab switches.
    var contentView: NSView? { get }
    /// The tab that opened this one (popups, ⌘-click), if any.
    var openerID: UUID? { get }
    var host: TabHost? { get set }
    /// True while the tab has live web content.
    var isLoaded: Bool { get }
    /// Page zoom (1 = 100 %). Kept across hibernation; the host sets it per origin on every commit.
    var pageZoom: Double { get set }
    /// (M6) The Space the tab belongs to (nil: favorites, which every Space of the profile shows). Content
    /// blocking can be switched off per Space.
    var spaceID: UUID? { get set }

    /// Creates the content if needed: restores the saved back/forward list (interaction state) or loads
    /// the tab's URL. No-op when already loaded.
    func wake()
    func load(_ url: URL)
    func goBack()
    func goForward()
    func reload()
    func stopLoading()
    /// Reload after the web content process crashed.
    func recoverFromCrash()
    /// (M13a) Mutes or unmutes everything the tab plays (`state.isAudioMuted`); kept across navigations and
    /// hibernation.
    func setAudioMuted(_ muted: Bool)

    /// The back/forward list + scroll position as an opaque blob (live content, else the saved one).
    func captureInteractionState() -> Data?
    /// Answers whether the tab may be hibernated now: not playing media, not using the camera/microphone,
    /// no open dialog.
    func checkCanHibernate(_ completion: @escaping @MainActor (Bool) -> Void)
    /// (Idle tabs) `checkCanHibernate` plus: no download the page started is running and the page holds no
    /// text the user typed. Used by the background-tab budget, the glance rule and the idle sweep.
    func checkCanSleep(_ completion: @escaping @MainActor (Bool) -> Void)
    /// Saves the interaction state in memory and releases the web content. `wake()` restores it.
    func hibernate()
    /// True once for the navigation that restored a saved back/forward list (not a new history visit).
    func consumeSessionRestoreFlag() -> Bool
    /// Stop everything and release the content. The handle must not be used afterwards.
    func close()
}

/// The owner of a set of tabs. Receives requests and events that start inside web content.
@MainActor
protocol TabHost: AnyObject {
    /// A page opened `newTab` (window.open, target=_blank, ⌘-click). It is already loading.
    func tab(_ tab: BrowserTabHandle, didOpen newTab: BrowserTabHandle, inBackground: Bool)
    /// The page called window.close().
    func tabDidRequestClose(_ tab: BrowserTabHandle)
    /// (Basics) The address of a tab that never had a page was a file, which is among the downloads now.
    func tabHadOnlyADownload(_ tab: BrowserTabHandle)
    /// A main-frame navigation finished (history, session saving).
    func tabDidFinishNavigation(_ tab: BrowserTabHandle)
    /// The tab's address changed and it isn't loading. When the page moved within itself (`history.pushState`, a
    /// #fragment, Back between those) no `tabDidFinishNavigation` follows. Some pages do this many times a second.
    func tabDidMoveWithinPage(_ tab: BrowserTabHandle)
    /// The page title changed after the navigation finished.
    func tabDidChangeTitle(_ tab: BrowserTabHandle)
    /// ⇧-click on a link, or "Open Link in Peek" (M5).
    func tab(_ tab: BrowserTabHandle, didRequestPeek url: URL)
    /// `tab.state.media` changed (M5 mini-player).
    func tabMediaDidChange(_ tab: BrowserTabHandle)
    /// A main-frame navigation committed (per-origin zoom is applied here).
    func tabDidCommitNavigation(_ tab: BrowserTabHandle)
    /// A remembered allow (true) / deny (false) for `permission` on `origin`, or nil to ask.
    func tab(_ tab: BrowserTabHandle, rememberedDecisionFor permission: SitePermission, origin: String) -> Bool?
    /// The user answered a permission prompt; remember it for the origin.
    func tab(_ tab: BrowserTabHandle, remember decision: Bool, for permission: SitePermission, origin: String)
    /// (M15b) A link clicked in `tab` asks for a new tab (target=_blank, ⌘-click, middle-click). True = the host
    /// sent it elsewhere (Air Traffic Control for links inside Aere) and the tab must not open it.
    func tab(_ tab: BrowserTabHandle, routesNewTabLinkTo url: URL) -> Bool
    /// (M16d) The pointer is over a link (nil: over none) with these modifier keys, or the modifiers changed while it
    /// rests (`url` is then the link it rests on). From WebKit's own native hover events, never from page script.
    func tab(_ tab: BrowserTabHandle, didHoverLink url: URL?, modifiers: NSEvent.ModifierFlags)
    /// (M16d) "Preview Link" from the link's context menu.
    func tab(_ tab: BrowserTabHandle, didRequestLinkPreview url: URL)
    /// (2026-12-13) A plain click in `tab` on a link to another site. True = the host showed it in Peek (the tab is
    /// pinned or a Favorite) and the tab must not follow it.
    func tab(_ tab: BrowserTabHandle, peeksCrossSiteLinkTo url: URL) -> Bool
    /// (Beta 26 review) The main frame of `tab` is about to load `url` with `method` (any navigation: a link, a server
    /// redirect, a script). True = the host took it elsewhere and the tab must not load it: a Peek opened from a pinned
    /// tab hands a way back to that tab's own site (a sign-in finishing) over to the pinned tab.
    func tab(_ tab: BrowserTabHandle, takesMainFrameNavigationTo url: URL, method: String) -> Bool
}

extension TabHost {
    func tab(_ tab: BrowserTabHandle, didRequestPeek url: URL) {}
    func tabHadOnlyADownload(_ tab: BrowserTabHandle) {}
    func tabMediaDidChange(_ tab: BrowserTabHandle) {}
    func tabDidCommitNavigation(_ tab: BrowserTabHandle) {}
    func tabDidMoveWithinPage(_ tab: BrowserTabHandle) {}
    func tab(_ tab: BrowserTabHandle, rememberedDecisionFor permission: SitePermission, origin: String) -> Bool? { nil }
    func tab(_ tab: BrowserTabHandle, remember decision: Bool, for permission: SitePermission, origin: String) {}
    func tab(_ tab: BrowserTabHandle, routesNewTabLinkTo url: URL) -> Bool { false }
    func tab(_ tab: BrowserTabHandle, didHoverLink url: URL?, modifiers: NSEvent.ModifierFlags) {}
    func tab(_ tab: BrowserTabHandle, didRequestLinkPreview url: URL) {}
    func tab(_ tab: BrowserTabHandle, peeksCrossSiteLinkTo url: URL) -> Bool { false }
    func tab(_ tab: BrowserTabHandle, takesMainFrameNavigationTo url: URL, method: String) -> Bool { false }
}

@MainActor
protocol TabEngine: AnyObject {
    /// Creates a tab. With `load` it starts loading `url` (or restores `interactionState`) at once;
    /// otherwise it stays unloaded until `wake()`.
    func makeTab(id: UUID, profile: TabProfile, spaceID: UUID?, url: URL?, title: String, interactionState: Data?,
                 load: Bool) -> BrowserTabHandle
    var downloads: DownloadCenter { get }
    /// Drops the engine's cached data store for a profile (all of its tabs must be closed first).
    func releaseProfile(_ profileID: UUID)
    /// Deletes a persistent profile's website data from disk. Call after `releaseProfile`.
    func removeWebsiteData(for profile: TabProfile, completion: @escaping @MainActor (Error?) -> Void)
    /// (M9) The cached site icon for `url`'s origin in `profile`, if one is known.
    func favicon(for url: URL?, profile: TabProfile) -> NSImage?
    /// (M12a) Removes the profile's website data changed at or after `since` (nil: all of it): cookies and site
    /// data (storage, databases, service workers…) and/or cached files.
    func clearWebsiteData(for profile: TabProfile, siteData: Bool, cache: Bool, since: Date?) async
    /// (M12a) Removes every website data record of `site` (its registrable domain, an IP address or
    /// "localhost") and its subdomains from the profile. Returns the record names removed.
    @discardableResult
    func forgetWebsiteData(for profile: TabProfile, site: String) async -> [String]
    /// (Managing things) The names of the sites that keep data in the profile. Looking creates nothing: a profile that never
    /// opened a page has none.
    func websiteDataSites(for profile: TabProfile) async -> [String]
    /// (Managing things) The person took `permission` back for `origin`: an open page that uses the camera or the microphone
    /// for it stops at once, and is asked about the next time. (WebKit has no way to take the location back from an open
    /// page: `pageUses` says so.)
    func withdraw(_ permission: SitePermission, origin: String, profileID: UUID)
    /// Whether an open page was given `permission` for `origin` since it loaded.
    func pageUses(_ permission: SitePermission, origin: String, profileID: UUID) -> Bool
}

extension TabEngine {
    func makeTab(url: URL?, profile: TabProfile, spaceID: UUID?) -> BrowserTabHandle {
        makeTab(id: UUID(), profile: profile, spaceID: spaceID, url: url, title: "", interactionState: nil,
                load: url != nil)
    }
}
