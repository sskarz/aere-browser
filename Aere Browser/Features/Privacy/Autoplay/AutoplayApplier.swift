//
//  AutoplayApplier.swift
//  Aere Browser
//
//  (Privacy round 2026-12-10) Per-site auto-play (Safari's Allow All / Stop Media with Sound / Never Auto-Play).
//
//  • Applied per main-frame navigation, in WebKit's `decidePolicyFor:preferences:decisionHandler:`, with the
//    destination site's answer (`PrivacySiteSettings.effectiveAutoplay`), through WKWebpagePreferences' private
//    `_autoplayPolicy` (`_WKWebsiteAutoplayPolicy`: default 0, allow 1, allowWithoutSound 2, deny 3). It is looked
//    up with `class_getInstanceMethod` first; without it nothing is applied per site and only the fallback below
//    exists (untested: the private setter is present in every WebKit this app runs on).
//  • Fallback: `mediaTypesRequiringUserActionForPlayback` on a NEW configuration, from the global default only
//    (a configuration can't change per navigation). `configureFallback` is a no-op while the private API exists.
//  • A change in Site Settings reloads the tabs showing that site (Safari does), through the settings observer
//    (`SiteMediaCoordinator`); the card's `onPrivacyChange` isn't needed.
//

import AppKit
import Foundation
import ObjectiveC
import WebKit

@MainActor
enum AutoplayApplier {
    /// `_WKWebsiteAutoplayPolicy`.
    nonisolated enum WebKitValue: Int {
        case `default` = 0, allow = 1, allowWithoutSound = 2, deny = 3
    }

    private static let setterSelector = NSSelectorFromString("_setAutoplayPolicy:")
    private static let getterSelector = NSSelectorFromString("_autoplayPolicy")

    nonisolated static func webKitValue(for policy: AutoplayPolicy) -> WebKitValue {
        switch policy {
        case .allow: .allow
        case .blockAudio: .allowWithoutSound
        case .block: .deny
        }
    }

    /// Whether this WebKit has the private per-navigation policy.
    static var isPrivateAPIAvailable: Bool { WKWebpagePreferences().responds(to: setterSelector) }

    /// Sets the policy on `preferences`; false when WebKit has no `_setAutoplayPolicy:`.
    @discardableResult
    static func apply(_ policy: AutoplayPolicy, to preferences: WKWebpagePreferences) -> Bool {
        guard preferences.responds(to: setterSelector),
              let method = class_getInstanceMethod(type(of: preferences), setterSelector) else { return false }
        typealias Setter = @convention(c) (AnyObject, Selector, Int) -> Void
        unsafeBitCast(method_getImplementation(method), to: Setter.self)(preferences, setterSelector, webKitValue(for: policy).rawValue)
        return true
    }

    /// The policy currently set on `preferences` (tests).
    static func current(of preferences: WKWebpagePreferences) -> WebKitValue? {
        guard preferences.responds(to: getterSelector),
              let method = class_getInstanceMethod(type(of: preferences), getterSelector) else { return nil }
        typealias Getter = @convention(c) (AnyObject, Selector) -> Int
        return WebKitValue(rawValue: unsafeBitCast(method_getImplementation(method), to: Getter.self)(preferences, getterSelector))
    }

    /// Public-API fallback for a new configuration: media waits for the user unless the global default is "Allow All".
    /// (WebKit has no "muted may play" public setting: `.all` also holds back muted media.)
    static func configureFallback(_ configuration: WKWebViewConfiguration) {
        guard !isPrivateAPIAvailable else { return }
        configuration.mediaTypesRequiringUserActionForPlayback = AereSettings.shared.autoplayDefault == .allow ? [] : .all
    }

    /// Applies the destination's answer to a main-frame navigation's preferences.
    static func applyForNavigation(of tab: WebKitTab, to url: URL?, preferences: WKWebpagePreferences) {
        guard let settings = PrivacySiteSettings.current else { return }
        let policy = effectivePolicy(for: tab, url: url, settings: settings)
        if apply(policy, to: preferences) { setAppliedPolicy(policy, of: tab) }
    }

    // MARK: Calls (2026-12-11)
    //
    // Google Meet stayed on "Camera is starting" while the camera ran: under the default "Stop Media with Sound"
    // (`allowWithoutSound`) WebKit rejected the page's own `play()` calls on its call media ("User gesture required for
    // audio rate change", on elements fed by a MediaStream), so the self-view and the call pipeline never started.
    // WebKit only exempts MediaStream elements once capture is already running, too late for a page that sets up its
    // players first. A site the person let use the camera or microphone is a call, so it may play:
    //  • Navigation: no answer of its own for the site + a remembered camera / microphone allow → "Allow All".
    //  • The first grant, on a page that loaded under a stricter policy: the page's policy is raised to "Allow All" in
    //    place through WKWebView's private `_updateWebpagePreferences:` (WebKit then re-evaluates the rate-change
    //    restrictions of the page's media elements; no reload). Skipped if a future WebKit drops it.
    // An answer the person chose for the site in Site Settings always wins (even "Never Auto-Play").

    /// The policy for a main-frame navigation of `tab` to `url`.
    static func effectivePolicy(for tab: WebKitTab, url: URL?, settings: PrivacySiteSettings) -> AutoplayPolicy {
        if let chosen = settings.value(.autoplay, profile: tab.profile, url: url)?.text.flatMap(AutoplayPolicy.init(rawValue:)) {
            return chosen
        }
        if hasCaptureGrant(tab, url: url) { return .allow }
        return AereSettings.shared.autoplayDefault
    }

    /// Whether the person allowed `url`'s origin to use the camera or the microphone (a remembered answer).
    static func hasCaptureGrant(_ tab: WebKitTab, url: URL?) -> Bool {
        guard let origin = Workspace.origin(of: url), let host = tab.host else { return false }
        return [SitePermission.camera, .microphone].contains { host.tab(tab, rememberedDecisionFor: $0, origin: origin) == true }
    }

    private static let updatePreferencesSelector = NSSelectorFromString("_updateWebpagePreferences:")

    /// The tab's page was just allowed to capture: unless the site has its own auto-play answer, its current document
    /// may play from now on. True when the page's policy was raised.
    @discardableResult
    static func allowPlaybackForCapture(in tab: WebKitTab) -> Bool {
        guard let webView = tab.webView, let settings = PrivacySiteSettings.current,
              appliedPolicy(of: tab) != .allow,
              settings.value(.autoplay, profile: tab.profile, url: webView.url) == nil,
              webView.responds(to: updatePreferencesSelector),
              let method = class_getInstanceMethod(type(of: webView), updatePreferencesSelector) else { return false }
        // A fresh object with the configuration's public defaults: WebKit replaces the page's whole set of website
        // policies with it (Aere sets nothing else per navigation). No data store or content controller on it: WebKit
        // raises if either is set outside a navigation.
        let defaults: WKWebpagePreferences = webView.configuration.defaultWebpagePreferences ?? WKWebpagePreferences()
        let preferences = WKWebpagePreferences()
        preferences.allowsContentJavaScript = defaults.allowsContentJavaScript
        preferences.preferredContentMode = defaults.preferredContentMode
        guard apply(.allow, to: preferences) else { return false }
        typealias Update = @convention(c) (AnyObject, Selector, AnyObject) -> Void
        unsafeBitCast(method_getImplementation(method), to: Update.self)(webView, updatePreferencesSelector, preferences)
        setAppliedPolicy(.allow, of: tab)
        return true
    }

    private static var appliedKey = 0

    /// The policy last given to the tab's page (nil before a navigation set one).
    static func appliedPolicy(of tab: WebKitTab) -> AutoplayPolicy? {
        (objc_getAssociatedObject(tab, &appliedKey) as? String).flatMap(AutoplayPolicy.init(rawValue:))
    }

    private static func setAppliedPolicy(_ policy: AutoplayPolicy, of tab: WebKitTab) {
        objc_setAssociatedObject(tab, &appliedKey, policy.rawValue, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
    }
}
