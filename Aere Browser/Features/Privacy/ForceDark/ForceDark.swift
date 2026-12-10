//
//  ForceDark.swift
//  Aere Browser
//
//  (Privacy round 2026-12-10) Forced dark appearance for one site (`site_settings.force_dark`, off by default),
//  toggled in Site Settings (`aere.sitePrivacy.forceDark`) or with `ForceDark.toggle(in:)` (View menu / Command Bar).
//
//  Two paths, chosen per page by the page script (`ForceDarkScript`):
//  1. The page's own dark look. A forced tab's web view gets `appearance = .darkAqua`, so `prefers-color-scheme:
//     dark` matches and `color-scheme: light dark` pages paint a dark canvas. If the page's effective background
//     is dark once the document is parsed, nothing else is done (mode "native").
//  2. Otherwise a filter dark look (mode "filter"): the root is inverted and hue-rotated 180°; images, video,
//     canvas, picture, iframes, svg images and elements with a CSS background image are inverted back, so photos
//     keep their colours.
//  No white flash: while forced, the web view's under-page colour is dark from the navigation decision on, the
//  script (in the isolated "aere" world, never the page world, injected at document start) paints the root dark and
//  hides the body until the page's own look is known (DOMContentLoaded, at the latest 1.2 s), so the first frames
//  are dark. Everything is undone when the answer is switched off (live, no reload).
//  Not applied to Reader (a native card over the page) or Easels / Notes (not web pages), nor to non-HTML documents.
//

import AppKit
import Foundation
import ObjectiveC
import WebKit

@MainActor
enum ForceDark {
    /// The colour shown behind the page while forced (the page's root is drawn #121212 before it is decided).
    static let underPageColor = NSColor(srgbRed: 0.07, green: 0.07, blue: 0.07, alpha: 1)

    final class State {
        /// What the next document's script is baked with (set at each main-frame navigation decision).
        var bake = false
        /// Counts navigation decisions (a cancelled one only restores the look if no newer decision came).
        var generation = 0
        /// A back / forward navigation: the page may come from the history cache with the script state it had when it
        /// was left, so the current answer is sent to it once it commits.
        var reconcileOnCommit = false
        var originalBackground: NSColor?
        weak var appliedTo: WKWebView?
    }

    private static var stateKey = 0

    static func state(of tab: WebKitTab) -> State {
        if let state = objc_getAssociatedObject(tab, &stateKey) as? State { return state }
        let state = State()
        objc_setAssociatedObject(tab, &stateKey, state, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        return state
    }

    static func isForced(_ tab: WebKitTab, url: URL?) -> Bool {
        PrivacySiteSettings.current?.effectiveFlag(.forceDark, profile: tab.profile, url: url) ?? false
    }

    /// Main-frame navigation decision: bakes the destination's answer for the script rebuild that follows and sets the
    /// web view's appearance and under-page colour before the new page starts to load.
    static func prepare(_ tab: WebKitTab, destination url: URL?, isHistoryNavigation: Bool = false) {
        let on = isForced(tab, url: url)
        let state = state(of: tab)
        state.bake = on
        state.generation &+= 1
        state.reconcileOnCommit = isHistoryNavigation
        applyNative(on, to: tab)
    }

    /// (QA) A decision that never commits (a download, a cancelled or failed load) leaves the page on screen: its own
    /// answer is applied again, so the web view's look and the next script rebuild's bake are not the destination's.
    static func restoreCurrentPage(_ tab: WebKitTab) {
        guard let web = tab.webView else { return }
        let state = state(of: tab)
        let url = web.url
        let on = ["http", "https"].contains(url?.scheme?.lowercased() ?? "") && isForced(tab, url: url)
        state.bake = on
        state.reconcileOnCommit = false
        applyNative(on, to: tab)
    }

    /// A load ended (failed, or became a download) without a new page: restores the look once nothing else is loading
    /// (a failure reported because a newer navigation took over must not undo that navigation's look).
    static func navigationEndedWithoutCommit(_ tab: WebKitTab) {
        DispatchQueue.main.async { [weak tab] in
            guard let tab, !tab.isClosed, let web = tab.webView, !web.isLoading else { return }
            restoreCurrentPage(tab)
        }
    }

    /// A back / forward page committed: it may be the cached page with the script state it was left in.
    static func didCommit(_ tab: WebKitTab) {
        let state = state(of: tab)
        guard state.reconcileOnCommit else { return }
        state.reconcileOnCommit = false
        tab.callInAereWorld(ForceDarkScript.source(forced: state.bake))
    }

    static func applyNative(_ on: Bool, to tab: WebKitTab) {
        guard let web = tab.webView else { return }
        let state = state(of: tab)
        if on {
            if state.appliedTo !== web {
                state.originalBackground = web.privateBackground
                state.appliedTo = web
            }
            web.appearance = NSAppearance(named: .darkAqua)
            web.setPrivateBackground(underPageColor)
        } else if state.appliedTo === web {
            web.appearance = nil
            web.setPrivateBackground(state.originalBackground)
            state.appliedTo = nil
        }
    }

    /// The settings changed (or were reloaded): re-applies the answer to the page on screen, live.
    static func refresh(_ tab: WebKitTab) {
        guard let web = tab.webView, ["http", "https"].contains((web.url ?? tab.state.url)?.scheme?.lowercased() ?? "") else { return }
        let on = isForced(tab, url: web.url ?? tab.state.url)
        let state = state(of: tab)
        let changed = state.bake != on
        state.bake = on
        applyNative(on, to: tab)
        // A page that was never forced has nothing to switch off.
        if on || changed { tab.callInAereWorld(ForceDarkScript.source(forced: on)) }
    }

    /// Adds the document-start script for a forced destination (`url`, else what the last decision baked).
    static func addScript(in controller: WKUserContentController, for tab: WebKitTab, url: URL? = nil) {
        let forced = url.map { isForced(tab, url: $0) } ?? state(of: tab).bake
        guard forced else { return }
        controller.addUserScript(WKUserScript(source: ForceDarkScript.source(forced: true), injectionTime: .atDocumentStart,
                                              forMainFrameOnly: true, in: AerePageScript.world))
    }

    // MARK: Entry points (View menu "Dark Appearance for This Site", Command Bar "Toggle Dark Mode for This Site")

    static func tab(in window: BrowserWindowController) -> WebKitTab? {
        guard let tab = window.selectedTab as? WebKitTab,
              PrivacySiteSettings.siteKey(for: tab.webView?.url ?? tab.state.url) != nil else { return nil }
        return tab
    }

    /// Whether the selected tab's site is shown dark (nil: no web page selected, the menu item is disabled).
    static func isOn(in window: BrowserWindowController) -> Bool? {
        guard let tab = tab(in: window) else { return nil }
        return isForced(tab, url: tab.webView?.url ?? tab.state.url)
    }

    /// Flips the dark answer of the selected tab's site; false when no web page is selected.
    @discardableResult
    static func toggle(in window: BrowserWindowController) -> Bool {
        guard let tab = tab(in: window), let settings = PrivacySiteSettings.current else { return false }
        let url = tab.webView?.url ?? tab.state.url
        settings.setFlag(!isForced(tab, url: url), .forceDark, profile: tab.profile, url: url)
        return true
    }
}
