//
//  AgentWatchMode.swift
//  Aere Browser
//
//  (Review round 2026-12-11, #1686) Watch mode's "the tab is in front": banking, health and government sites are only
//  acted on while a person can see the agent's page. Where the tab's live web view actually is decides it:
//  - a user's (non-agent) browser window that is on screen: in front;
//  - the agent window (opened behind the user's windows, `isVisible` but unseen): only while it is the key window and
//    on screen (the user brought it forward);
//  - the monitor's lens: only while the lens shows this tab live, unfolded, and the panel is on screen;
//  - the driver's off-screen input host (`aere.agentOffscreenHost`), any other window, or no window: never.
//  "On screen" = visible, not miniaturized and not fully covered (`occlusionState` contains `.visible`). Under the
//  XCTest host windows are ordered back and usually occluded, so tests set `isOnScreen`.
//

import AppKit
import Foundation
import WebKit

@MainActor
enum AgentWatchMode {
    /// Is this window where a person can see it? Tests replace it (reset with `resetForTests()`).
    static var isOnScreen: (NSWindow) -> Bool = defaultIsOnScreen

    static let defaultIsOnScreen: (NSWindow) -> Bool = { window in
        window.isVisible && !window.isMiniaturized && window.occlusionState.contains(.visible)
    }

    static func resetForTests() { isOnScreen = defaultIsOnScreen }

    /// True when a person can see `tab`'s live page right now (see the file comment).
    static func isInFront(_ tab: WebKitTab) -> Bool {
        guard let view = tab.webView, let window = view.shownWindow else { return false }
        if window is AgentMonitorPanel {
            let monitor = AgentMonitorController.shared
            return !monitor.isFolded && monitor.lentWebView === view && view.superview === monitor.lensView
                && isOnScreen(window)
        }
        if window === AgentOffscreenHost.shared.window
            || window.identifier?.rawValue == "aere.agentOffscreenHost" { return false }
        guard let controller = AereAppController.shared.browserControllers.first(where: { $0.window === window }),
              !controller.isIncognito else { return false }
        if AgentSessionManager.shared.windows.isAgentWindow(controller), !window.isKeyWindow { return false }
        return isOnScreen(window)
    }
}
