//
//  AgentInputHosting.swift
//  Aere Browser
//
//  (M18 review round 2026-12-11, #1650) Real input (`AgentInput`) needs the tab's web view in a window, and only a
//  window's selected tab has one. `AgentDriverHooks.hostForInput` puts an agent tab's web view in a window before the
//  driver sends real events, without touching what the user sees:
//    1. An Agent-profile tab shown in the Agents Space of an agent window the user isn't looking at (not key / main):
//       selected there (the agent window is opened behind and never activates; selecting moves another session's tab
//       out, and that session's next action selects its own again).
//    2. Anything else — a signed-in tab (it lives in the user's profile and is never selected in the user's window),
//       an agent window the user is looking at, no agent window: an off-screen borderless window (`AgentOffscreenHost`),
//       ordered behind, never key, excluded from the Windows menu and Mission Control. One web view at a time; it
//       leaves on its own when a pane or the monitor's lens takes it.
//  A web view already in a window (the agent window's pane, the monitor's lens, a user's window showing the tab) is
//  left where it is: the driver acts there.
//

import AppKit
import Foundation
import WebKit

@MainActor
enum AgentInputHosting {
    static func install() {
        AgentDriverHooks.hostForInput = { tab in host(tab) }
        AgentDriverHooks.hostForInputNow = { tab in host(tab) }
    }

    static func host(_ tab: WebKitTab) {
        guard !tab.isClosed, tab.isAgentControlled, let webView = tab.webView, webView.shownWindow == nil else { return }
        if let controller = AgentSessionManager.shared.windows.controllers.first(where: { canSelect(tab, in: $0) }) {
            controller.selectTab(id: tab.id)
            controller.window?.contentView?.layoutSubtreeIfNeeded()
            if tab.webView === webView, webView.shownWindow != nil {
                WebKitTab.ignoreWindowOcclusion(webView)
                return
            }
        }
        AgentOffscreenHost.shared.host(webView, size: preferredSize(for: webView))
    }

    /// The tab is an item of this agent window's current (Agents) Space and nobody is looking at the window.
    private static func canSelect(_ tab: WebKitTab, in controller: BrowserWindowController) -> Bool {
        guard let window = controller.window, !window.isKeyWindow, !window.isMainWindow,
              let item = controller.workspace.items[tab.id], item.isSelectable else { return false }
        return controller.workspace.isItem(item, visibleIn: controller.currentSpace)
    }

    /// The web view's own size when it was laid out before, else the agent window's page size, else 1280 × 800.
    private static func preferredSize(for webView: WKWebView) -> NSSize {
        if webView.frame.width >= 100, webView.frame.height >= 100 { return webView.frame.size }
        if let content = AgentSessionManager.shared.windows.controllers.first?.window?.contentView?.bounds.size,
           content.width >= 300, content.height >= 200 {
            return NSSize(width: content.width - 260, height: content.height - 60)
        }
        return NSSize(width: 1280, height: 800)
    }
}

/// The off-screen window that holds one agent tab's web view while the driver sends it real input.
@MainActor
final class AgentOffscreenHost {
    static let shared = AgentOffscreenHost()

    private(set) var window: NSWindow?
    private(set) weak var hostedView: WKWebView?
    /// Tests: how many times a web view was hosted here.
    private(set) var hostCount = 0

    private init() {}

    func host(_ webView: WKWebView, size: NSSize) {
        let window = self.window ?? makeWindow()
        guard let content = window.contentView else { return }
        if let old = hostedView, old !== webView, old.superview === content { old.removeFromSuperview() }
        window.setFrame(NSRect(origin: Self.origin, size: size), display: false)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        webView.translatesAutoresizingMaskIntoConstraints = true
        webView.autoresizingMask = [.width, .height]
        content.addSubview(webView)
        webView.frame = content.bounds
        CATransaction.commit()
        WebKitTab.ignoreWindowOcclusion(webView)
        if !window.isVisible { window.orderBack(nil) }
        hostedView = webView
        hostCount += 1
    }

    /// (Review round QA, #1694) Lets `webView` go when its session ends: a hosted web view would otherwise stay in this
    /// window (on the window list, occlusion detection off), so WebKit kept running the page as a visible one — a
    /// signed-in tab is the user's own — until something else was hosted. The window is ordered out when empty.
    func release(_ webView: WKWebView?) {
        guard let webView, let window, webView === hostedView else { return }
        if webView.superview === window.contentView { webView.removeFromSuperview() }
        hostedView = nil
        window.orderOut(nil)
    }

    /// Closes the window (Agents switched off, tests). A hosted web view leaves with no superview, as an unselected
    /// tab's web view is.
    func close() {
        if let view = hostedView, view.superview === window?.contentView { view.removeFromSuperview() }
        hostedView = nil
        window?.orderOut(nil)
        window?.close()
        window = nil
    }

    func resetForTests() {
        close()
        hostCount = 0
    }

    /// Far outside every screen (a borderless window isn't pulled back onto one).
    private static let origin = NSPoint(x: -32_000, y: -32_000)

    private func makeWindow() -> NSWindow {
        let window = NSWindow(contentRect: NSRect(origin: Self.origin, size: NSSize(width: 1280, height: 800)),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.isExcludedFromWindowsMenu = true
        window.collectionBehavior = [.transient, .ignoresCycle, .fullScreenNone]
        window.ignoresMouseEvents = true
        window.hasShadow = false
        window.animationBehavior = .none
        window.isRestorable = false
        // (Your Machines, step 3) Aere hides when it is quit and stays for its agents: their pages go on.
        window.canHide = false
        window.identifier = NSUserInterfaceItemIdentifier("aere.agentOffscreenHost")
        let content = NSView(frame: NSRect(origin: .zero, size: window.frame.size))
        content.autoresizingMask = [.width, .height]
        window.contentView = content
        self.window = window
        return window
    }
}
