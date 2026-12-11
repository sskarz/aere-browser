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
//  (M18 Phase 0) Per-tab scripts: `userScripts(for:url:)` may return scripts for some tabs only (the agent driver's
//  `aere-agent` world scripts, all frames, only while `tab.isAgentControlled`). When that answer changes for a tab
//  whose page is already loaded, call `AerePageFeatures.refreshUserScripts(of:)`: the tab's user scripts are rebuilt
//  (they apply from the next document on; WebKit never runs or removes a user script in a document already loaded),
//  and the feature injects into / disarms the current document itself (`WKWebView.evaluateJavaScript(_:in:in:)` per
//  frame, in its own world). Popups share their opener's `WKUserContentController`, so they share its scripts.
//
//  The one page-world exception added here: `agentPageWorldScripts(for:)` (the agent console capture, owner-approved
//  2026-12-10 as the third page-world script after the notification shim and the ad blocker's scriptlets). It is
//  added only to agent-controlled tabs, by `WebContentServices`, which makes the `.page` world script itself; no
//  other feature may return page-world scripts.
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
    /// (M18) Page-world script sources for an agent-controlled tab (see the header). Asked only while
    /// `tab.isAgentControlled`; the default is none.
    func agentPageWorldScripts(for tab: WebKitTab) -> [AgentPageWorldScript]
}

extension AerePageFeature {
    func pageDidCommit(tab: WebKitTab) {}
    func agentPageWorldScripts(for tab: WebKitTab) -> [AgentPageWorldScript] { [] }
}

/// (M18) A page-world script for agent-controlled tabs only (console capture). Always injected at document start.
nonisolated struct AgentPageWorldScript: Sendable {
    var source: String
    var forMainFrameOnly: Bool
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

    /// (M18) Rebuilds `tab`'s user scripts now (its features' answers changed, e.g. agent control began or ended).
    /// Applies from the next document; see the header for the document already on screen.
    static func refreshUserScripts(of tab: WebKitTab) {
        tab.rebuildPageFeatureScripts()
    }
}
