//
//  PopupBlocker.swift
//  Aere Browser
//
//  (2026-12-10 round 2, security area) Which windows a page may open, and the quiet "Pop-up blocked" notice.
//
//  WebKit used to refuse a script's `window.open` without a user gesture itself (`javaScriptCanOpenWindowsAutomatically
//  = false`), silently: the UI delegate never heard of it, so nothing could be shown and no site could be allowed. Now
//  every web view lets WebKit ask (`javaScriptCanOpenWindowsAutomatically = true`, page web views only) and
//  `WebKitTab.createWebViewWith` decides here:
//  • a window opened from the user's own click or key press (WebKit's private `WKNavigationAction._isUserInitiated`,
//    read behind `responds(to:)`; without it a link activation or a real press on the web view in the last second
//    counts) opens as before: an Aere pop-up tab on WebKit's configuration, `window.opener` kept;
//  • otherwise the site's answer (`PopupSiteSettings`): Allow opens it the same way, Block refuses it quietly, no
//    answer (the default) refuses it and shows the notice once per page, counting later blocks.
//  The burst limit (`WebKitTab.maxPopupBurst` per 2 s) still applies to every window that is allowed.
//
//  The notice is a `TabNoticeView` banner drawn inside the page's own web view (`AereWebView.setOverlayBanner`), so it
//  travels with the page wherever the shell shows it (the page card, a Split View pane, Peek, Little Arc) and goes away
//  with the page. Ids: `aere.popupBlockedNotice` (value = blocked count), `aere.popupBlockedMessage`, buttons
//  `aere.popupAllow` (Allow Pop-ups: the site's answer becomes Allow), `aere.popupOpenOnce` (Open It: the last blocked
//  window, http(s) only, opened once as a normal pop-up tab) and `aere.popupDismiss` (hides it for this page). Allow and
//  Open It ignore presses in the banner's first 0.5 s (a page can block another window right under the pointer).
//

import AppKit
import Foundation
import WebKit

/// What `createWebViewWith` should do with a window a page asked for.
nonisolated enum PopupDecision: Equatable, Sendable {
    /// The user's own click or key press opened it.
    case userInitiated
    /// No gesture, but the site is allowed to open windows.
    case allowedBySite
    /// No gesture, the site's answer is Block: refused without a notice.
    case blockQuietly
    /// No gesture, no answer: refused, with the notice.
    case blockAndNotify
}

/// One page's blocked windows (the notice's content). Belongs to the page: a new main-frame commit ends it.
@MainActor
final class PopupBlockedNotice {
    /// The page that asked (its site is the one Allow answers for).
    let pageURL: URL?
    let host: String
    private(set) var count = 0
    /// The last refused window's address (nil for about:blank and other non-web addresses).
    private(set) var lastURL: URL?
    /// The user closed the banner: later blocks on this page are still counted, silently.
    var isDismissed = false

    init(pageURL: URL?) {
        self.pageURL = pageURL
        host = pageURL?.host() ?? "This page"
    }

    func recordBlock(_ url: URL?) {
        count += 1
        lastURL = url.flatMap(PopupBlocker.openableURL)
    }

    var title: String { count == 1 ? "Pop-up blocked" : "\(count) pop-ups blocked" }

    /// Whether the page has a site an answer can be stored for (a data:, file: or about: page has none: nothing
    /// could be allowed, so the banner offers no Allow button).
    var canAllow: Bool { PrivacySiteSettings.siteKey(for: pageURL) != nil }

    var message: String {
        let opened = "\(host) tried to open \(count == 1 ? "a window" : "windows") on its own."
        guard canAllow else { return opened + (lastURL == nil ? "" : " You can open the last one once.") }
        return opened + " Allow pop-ups for \(host)" + (lastURL == nil ? "." : ", or open the last one once.")
    }
}

@MainActor
enum PopupBlocker {
    /// How long a real press on the web view counts as the gesture behind a window, when WebKit doesn't say (WebKit
    /// carries a gesture through timers of up to one second).
    static let gestureWindow: TimeInterval = 1.0

    /// WebKit's own answer to "did the user start this?" (private `_isUserInitiated`), nil when it has none.
    static func webKitUserInitiated(_ action: WKNavigationAction) -> Bool? {
        let selector = NSSelectorFromString("_isUserInitiated")
        guard action.responds(to: selector) else { return nil }
        typealias Getter = @convention(c) (AnyObject, Selector) -> Bool
        return unsafeBitCast(action.method(for: selector), to: Getter.self)(action, selector)
    }

    /// Whether the user's own click or key press opened this window.
    static func isUserInitiated(_ action: WKNavigationAction, in webView: WKWebView,
                                now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> Bool {
        if let answer = webKitUserInitiated(action) { return answer }
        if action.navigationType == .linkActivated { return true }
        guard let pressed = (webView as? AereWebView)?.lastUserInputAt else { return false }
        return now - pressed <= gestureWindow
    }

    static func decide(userInitiated: Bool, answer: PopupSiteSettings.Answer) -> PopupDecision {
        if userInitiated { return .userInitiated }
        switch answer {
        case .allow: return .allowedBySite
        case .block: return .blockQuietly
        case .blockAndNotify: return .blockAndNotify
        }
    }

    /// The address "Open It" may open: http(s) only (never javascript:, data:, file:, blob: or about:).
    nonisolated static func openableURL(_ url: URL) -> URL? {
        guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = url.host(), !host.isEmpty else { return nil }
        return url
    }

    // MARK: The notice

    static let noticeIdentifier = "aere.popupBlockedNotice"

    /// (#1404) The notice each web view's banner was built for, and whether it offered Allow and Open It: a page that keeps
    /// calling `window.open` only bumps the shown banner's count, so its press guard isn't restarted on every call
    /// and no new view is built each time.
    private static let shownNotices = NSMapTable<AereWebView, PopupBlockedNotice>.weakToWeakObjects()
    private static let shownCanAllow = NSMapTable<AereWebView, NSNumber>.weakToStrongObjects()
    private static let shownCanOpen = NSMapTable<AereWebView, NSNumber>.weakToStrongObjects()

    /// Shows (or refreshes) the banner for `notice` inside the tab's web view; nil (or a dismissed notice) removes it.
    static func showNotice(_ notice: PopupBlockedNotice?, in tab: WebKitTab) {
        guard let webView = tab.webView as? AereWebView else { return }
        guard let notice, !notice.isDismissed else {
            shownNotices.removeObject(forKey: webView)
            webView.setOverlayBanner(nil)
            return
        }
        if let shown = webView.overlayBanner as? TabNoticeView, shownNotices.object(forKey: webView) === notice,
           shownCanAllow.object(forKey: webView)?.boolValue == notice.canAllow,
           // An empty first window has nothing to open: the first address after it builds the banner anew, once.
           notice.lastURL == nil || shownCanOpen.object(forKey: webView)?.boolValue == true {
            shown.setAccessibilityValue(String(notice.count))
            shown.updateText(title: notice.title, message: notice.message)
            return
        }
        // "Open It" opens the address this banner shows, never one a later call swapped in under the pointer.
        let shownURL = notice.lastURL
        let banner = TabNoticeView(content: .init(
            identifier: noticeIdentifier, title: notice.title, message: notice.message,
            messageIdentifier: "aere.popupBlockedMessage",
            detail: shownURL?.absoluteString,
            primary: notice.canAllow ? .init(title: "Allow Pop-ups", identifier: "aere.popupAllow")
                : .init(title: "Dismiss", identifier: "aere.popupDismiss"),
            secondary: shownURL == nil ? nil : .init(title: "Open It", identifier: "aere.popupOpenOnce"),
            tertiary: notice.canAllow ? .init(title: "Dismiss", identifier: "aere.popupDismiss") : nil,
            coversPage: false, isBanner: true, guardsAnswers: true, glyph: .blockedWindow))
        banner.setAccessibilityValue(String(notice.count))
        banner.onPrimary = { [weak tab, weak notice] _ in
            guard let tab, let notice else { return }
            if notice.canAllow { tab.allowPopups(for: notice) } else { tab.dismissPopupNotice(notice) }
        }
        banner.onSecondary = { [weak tab, weak notice] in
            guard let tab, let notice, let url = shownURL else { return }
            tab.openBlockedPopupOnce(url, notice: notice)
        }
        banner.onTertiary = { [weak tab, weak notice] in
            guard let tab, let notice else { return }
            tab.dismissPopupNotice(notice)
        }
        shownNotices.setObject(notice, forKey: webView)
        shownCanAllow.setObject(NSNumber(value: notice.canAllow), forKey: webView)
        shownCanOpen.setObject(NSNumber(value: shownURL != nil), forKey: webView)
        webView.setOverlayBanner(banner)
    }
}

// MARK: - Site Settings

/// The Site Settings card's "Pop-up Windows" row (the card is built by the shell; see the area doc for the wiring).
@MainActor
enum PopupSitePolicy {
    static let rowKey = "popups"

    /// The row for the page at `url` in `profile`: its answer, a button that flips Allow ↔ Block, and Reset (back to
    /// Block and Notify) once there is an answer. Nil for pages without a site (about:, file:, …).
    static func siteSettingsRow(profile: TabProfile, url: URL?) -> SitePermissionsCard.Row? {
        guard PrivacySiteSettings.siteKey(for: url) != nil else { return nil }
        let answer = PopupSiteSettings.current.answer(profile: profile, url: url)
        return SitePermissionsCard.Row(
            key: rowKey, label: "Pop-up Windows", value: answer.label,
            actionTitle: answer == .allow ? "Block" : "Allow", actionIdentifier: "aere.sitePermissionChange.popups",
            secondaryTitle: answer == .blockAndNotify ? nil : "Reset",
            secondaryIdentifier: answer == .blockAndNotify ? nil : "aere.sitePermissionRevoke.popups")
    }

    /// Handles a press on the row's buttons (`key` as the card reports it); false for keys of other rows.
    @discardableResult
    static func handleSiteSettingsAction(_ key: String, profile: TabProfile, url: URL?) -> Bool {
        let settings = PopupSiteSettings.current
        switch key {
        case rowKey:
            let next: PopupSiteSettings.Answer = settings.answer(profile: profile, url: url) == .allow ? .block : .allow
            settings.set(next, profile: profile, url: url)
            return true
        default:
            return false
        }
    }
}
