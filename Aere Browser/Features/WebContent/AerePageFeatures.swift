//
//  AerePageFeatures.swift
//  Aere Browser
//
//  (2026-12-10 round 2) A small registry so a feature outside Engine/ and WebContent/ can add its own page script and
//  message handler to every web view, the way cookie-banner rejection does. A feature registers once at launch
//  (`AerePageFeatures.register`); `WebContentServices` then installs its handler, adds its user scripts on every
//  configuration and rebuild, and tells it when a tab commits a main-frame navigation.
//
//  Rules for a feature: scripts run in `AerePageScript.world` (the isolated "aere" world) or a world of the feature's
//  own, never the page world; handler names are the feature's own (never "aere"); every message is untrusted input.
//

import WebKit

@MainActor
protocol AerePageFeature: AnyObject {
    /// Adds the feature's script message handler(s). Called for every configuration; must be idempotent per
    /// controller (keep a weak set of controllers already done, as `CookieBannerManager.install` does).
    func install(in controller: WKUserContentController, for tab: WebKitTab)
    /// The user scripts for this tab and the address it is about to show (nil while unknown). Called on every
    /// configuration and every user-script rebuild, so return the same scripts each time for the same input.
    func userScripts(for tab: WebKitTab, url: URL?) -> [WKUserScript]
    /// A main-frame navigation committed in this tab.
    func pageDidCommit(tab: WebKitTab)
}

extension AerePageFeature {
    func pageDidCommit(tab: WebKitTab) {}
}

@MainActor
enum AerePageFeatures {
    private(set) static var all: [any AerePageFeature] = []

    /// Registers a feature for every web view made from now on (and every rebuild of an existing one). Registering
    /// the same object twice does nothing.
    static func register(_ feature: any AerePageFeature) {
        guard !all.contains(where: { $0 === feature }) else { return }
        all.append(feature)
    }

    /// Tests only: forget features a test registered.
    static func unregister(_ feature: any AerePageFeature) {
        all.removeAll { $0 === feature }
    }
}
