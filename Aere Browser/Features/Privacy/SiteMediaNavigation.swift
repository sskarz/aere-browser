//
//  SiteMediaNavigation.swift
//  Aere Browser
//
//  (Privacy round 2026-12-10) The navigation-time hook of the per-site media answers. WebKit calls
//  `decidePolicyFor:preferences:decisionHandler:` instead of the plain variant when a delegate has it; this one sets
//  the destination's auto-play policy and look on the main-frame navigation and then runs the tab's
//  normal decision (`WebKitTab.webView(_:decidePolicyFor:decisionHandler:)`) unchanged.
//
//  `SiteMediaCoordinator` is the settings observer: a change of auto-play reloads the tabs showing that site, a
//  change of the dark answer, or of Aere's own look, re-applies it live. It knows only tabs that navigated (they register here).
//

import AppKit
import Foundation
import WebKit

extension WebKitTab {
    @objc(webView:decidePolicyForNavigationAction:preferences:decisionHandler:)
    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                 preferences: WKWebpagePreferences,
                 decisionHandler: @escaping @MainActor (WKNavigationActionPolicy, WKWebpagePreferences) -> Void) {
        let isMainFrame = navigationAction.targetFrame?.isMainFrame ?? true
        let url = navigationAction.request.url
        let isWeb = ["http", "https"].contains(url?.scheme?.lowercased() ?? "")
        let decide: @MainActor () -> Void = { [weak self] in
            guard let self else { return decisionHandler(.cancel, preferences) }
            if isMainFrame, isWeb {
                SiteMediaCoordinator.shared.register(self)
                AutoplayApplier.applyForNavigation(of: self, to: url, preferences: preferences)
            }
            // Also a local file or a page's own data: they are shown as they are, in a tab that showed a website too.
            let isPage = isWeb || ["file", "data", "blob", "about"].contains(url?.scheme?.lowercased() ?? "")
            // Not for a new tab or window (no target frame yet): this page stays, and the new one is asked for itself.
            let changesLook = isPage && navigationAction.targetFrame?.isMainFrame == true
            if changesLook {
                PageLook.prepare(self, destination: url, isHistoryNavigation: navigationAction.navigationType == .backForward,
                                 loadsPage: Self.loadsNewDocument(navigationAction, current: webView.backForwardList.currentItem?.url))
            }
            let generation = PageLook.state(of: self).generation
            self.webView(webView, decidePolicyFor: navigationAction) { [weak self] policy in
                decisionHandler(policy, preferences)
                // A cancelled or download decision leaves the old page on screen with its own look.
                if changesLook, policy != .allow, let self, PageLook.state(of: self).generation == generation {
                    PageLook.restoreCurrentPage(self)
                }
            }
        }
        // A navigation decided before the stored answers loaded (a restored tab at launch) waits for them.
        if isMainFrame, isWeb, let settings = PrivacySiteSettings.current, !settings.isLoaded {
            Task { @MainActor in
                await settings.whenLoaded()
                decide()
            }
        } else {
            decide()
        }
    }
}

@MainActor
final class SiteMediaCoordinator {
    static let shared = SiteMediaCoordinator()

    private var tabs = NSHashTable<WebKitTab>.weakObjects()
    /// The settings instance observed (a new session has a new one).
    private weak var observed: PrivacySiteSettings?
    /// The Mac's look changed, or Settings ▸ Appearance.
    private var lookObservation: NSKeyValueObservation?
    /// Tabs reloaded because their site's auto-play changed (tests).
    private(set) var autoplayReloads = 0

    func register(_ tab: WebKitTab) {
        tabs.add(tab)
        if lookObservation == nil {
            lookObservation = NSApp.observe(\.effectiveAppearance) { [weak self] _, _ in
                MainActor.assumeIsolated { self?.appLookChanged() }
            }
        }
        guard let settings = PrivacySiteSettings.current, observed !== settings else { return }
        observed = settings
        settings.addObserver { [weak self] column, profileID, site in
            self?.settingsChanged(column: column, profileID: profileID, site: site)
        }
    }

    private func appLookChanged() {
        for tab in tabs.allObjects where !tab.isClosed && tab.webView != nil { PageLook.refresh(tab) }
    }

    private func pageURL(of tab: WebKitTab) -> URL? { tab.webView?.url ?? tab.state.url }

    private func settingsChanged(column: PrivacySiteColumn?, profileID: UUID?, site: String?) {
        for tab in tabs.allObjects where !tab.isClosed && tab.webView != nil {
            let matches: Bool = {
                guard let profileID, let site else { return true }
                return tab.profile.id == profileID && PrivacySiteSettings.siteKey(for: pageURL(of: tab)) == site
            }()
            guard matches else { continue }
            if column == .autoplay, profileID != nil {
                // Safari reloads the page when its auto-play answer changes.
                autoplayReloads += 1
                tab.reload()
            }
            if column == .forceDark || column == nil { PageLook.refresh(tab) }
        }
    }
}
