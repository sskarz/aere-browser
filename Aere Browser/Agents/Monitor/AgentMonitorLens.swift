//
//  AgentMonitorLens.swift
//  Aere Browser
//
//  (M18b, stream monitor-view) Lending the agent tab's live `WKWebView` to the monitor's lens and giving it back.
//
//  Rules (the miniplayer's crop lens, #910 / #913 / #923):
//    - The web view moves into `AgentMonitorLensView` at the SAME frame size it had (never resized, transformed,
//      reloaded or touched in its DOM / styles); the lens's bounds = the whole web view rect, its frame = that rect
//      fitted into the viewport, so AppKit scales it.
//    - It is only taken from nowhere (no superview / no window) or from a pane of a background agent window that the
//      user isn't looking at (not key / main, not just expanded). A web view a user's window shows (or the
//      miniplayer holds) is never taken: the monitor shows the face "Shown in your window".
//    - The agent window's `TabPaneView` takes its web view back on its next state change (`syncContent`); the lens
//      notices (`willRemoveSubview`) and the controller decides again a turn later (take it back or show the face).
//    - Given back: out of the lens, origin zero, the pane's autoresizing again, and `pane.show(tab:)` when the pane
//      it came from still hosts that tab; else left without a superview, as an unselected tab's web view is.
//

import AppKit
import Foundation
import WebKit

@MainActor
final class AgentMonitorLender {
    enum Status: Equatable {
        /// The live page is in the lens.
        case live
        /// A window the user looks at (or the miniplayer) shows it: never taken.
        case shownInWindow
        /// The tab has no web view (not loaded yet) or doesn't exist.
        case noPage
    }

    let lens: AgentMonitorLensView
    private(set) weak var webView: WKWebView?
    private(set) weak var tab: WebKitTab?
    private(set) var tabID: UUID?
    private weak var sourcePane: TabPaneView?
    /// True while the lender itself moves the web view out (so the lens's leave callback ignores it).
    private var isMoving = false
    /// Tests: how many times the web view was taken back after its pane grabbed it.
    private(set) var retakeCount = 0
    /// Called (next turn) when something else took the lent web view out of the lens.
    var onLost: (() -> Void)?

    init(lens: AgentMonitorLensView) {
        self.lens = lens
        lens.onSubviewLeaving = { [weak self] view in
            guard let self, !self.isMoving, view === self.webView else { return }
            self.webView = nil
            self.retakeCount += 1
            DispatchQueue.main.async { [weak self] in self?.onLost?() }
        }
    }

    /// The page size shown (the web view's own frame size), when one is lent.
    var pageSize: NSSize? {
        guard let webView, webView.superview === lens else { return nil }
        return webView.frame.size
    }

    /// Puts `tab`'s live web view into the lens (or reports why not). `expanded` = the user asked to see this tab in its
    /// window; `fallbackSize` = a size for a web view that was never laid out.
    func lend(_ tab: WebKitTab, expanded: Bool, fallbackSize: NSSize) -> Status {
        if tab.isClosed || tab.profile.isIncognito { giveBack(); return .noPage }
        guard let view = tab.webView else {
            giveBack()
            return .noPage
        }
        if view === webView, view.superview === lens {
            // The window it came from is now the one the user looks at: it gets its page back.
            if expanded || sourcePane?.window?.isKeyWindow == true || sourcePane?.window?.isMainWindow == true {
                let pane = sourcePane
                giveBack()
                self.tab = tab
                tabID = tab.id
                if pane?.window != nil { return .shownInWindow }
            } else {
                return .live
            }
        }
        if self.tab !== tab || (webView != nil && webView !== view) { giveBack() }
        if Self.isShownToUser(view, expanded: expanded) || tab.isHostedInMiniplayer {
            self.tab = tab
            tabID = tab.id
            return .shownInWindow
        }
        // Take it.
        // (#1632) A web view in no view yet (the agent's call made the tab and the monitor's entry in the same turn, before
        // the agent window's pane hosted it) still has WebKit's initial frame: it takes the agent window's page size, so
        // the page is laid out once at the size it will have in its pane (no relayout on Take over / give back).
        // A pane in a window not laid out yet (an agent window opened in this turn) gives its size after layout.
        if let pane = view.superview as? TabPaneView { pane.window?.contentView?.layoutSubtreeIfNeeded() }
        var size = view.superview == nil ? fallbackSize : view.frame.size
        if size.width < 2 || size.height < 2 { size = fallbackSize }
        if let pane = view.superview as? TabPaneView { sourcePane = pane }
        isMoving = true
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        view.autoresizingMask = []
        view.translatesAutoresizingMaskIntoConstraints = true
        lens.addSubview(view)
        view.frame = NSRect(origin: .zero, size: size)
        CATransaction.commit()
        isMoving = false
        webView = view
        self.tab = tab
        tabID = tab.id
        MiniplayerPanel.repairStaleHiddenFlag(of: view)
        return .live
    }

    /// The web view is in a window a person looks at: a user's (non-agent) window that is visible, or an agent window
    /// that is key / main or was just expanded.
    static func isShownToUser(_ view: WKWebView, expanded: Bool) -> Bool {
        guard view.superview != nil, let window = view.shownWindow, window.isVisible else { return false }
        if window is AgentMonitorPanel { return false }
        // (Review round, #1650) The driver's off-screen input host: nobody looks at it, the lens may take the view.
        if window === AgentOffscreenHost.shared.window { return false }
        guard let controller = AereAppController.shared.browserControllers.first(where: { $0.window === window }) else {
            // Some other panel (Peek, Little Arc, the miniplayer): leave it alone.
            return true
        }
        guard AgentSessionManager.shared.windows.isAgentWindow(controller) else { return true }
        return expanded || window.isKeyWindow || window.isMainWindow
    }

    /// Takes the web view out of the lens with the frame size it always had and gives it to the pane it came from.
    func giveBack() {
        let view = webView
        let tab = self.tab
        let pane = sourcePane
        webView = nil
        self.tab = nil
        tabID = nil
        sourcePane = nil
        guard let view, view.superview === lens else { return }
        isMoving = true
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        view.removeFromSuperview()
        view.setFrameOrigin(.zero)
        view.autoresizingMask = [.width, .height]
        CATransaction.commit()
        isMoving = false
        if let tab, !tab.isClosed, let pane, pane.window != nil, pane.hostedTab === tab, tab.webView === view {
            pane.show(tab: tab)
        }
        MiniplayerPanel.repairStaleHiddenFlag(of: view)
        DispatchQueue.main.async { [weak view] in
            if let view { MiniplayerPanel.repairStaleHiddenFlag(of: view) }
        }
    }

    /// Drops a web view whose tab went away (closed / replaced) without handing it to any pane.
    func dropIfStale() {
        guard let view = webView else { return }
        if let tab, !tab.isClosed, tab.webView === view { return }
        isMoving = true
        if view.superview === lens { view.removeFromSuperview() }
        isMoving = false
        webView = nil
        tab = nil
        tabID = nil
        sourcePane = nil
    }
}
