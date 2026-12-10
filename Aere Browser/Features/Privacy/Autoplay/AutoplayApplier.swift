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
        apply(settings.effectiveAutoplay(profile: tab.profile, url: url), to: preferences)
    }
}
