//
//  BrowserWindowController+HistorySwipe.swift
//  Aere Browser
//
//  (Ink Nudge) Where a window's back / forward swipe may start (docs/features/history-swipe.md): over a page in the
//  page card (the full card or the Split View pane under the pointer), with nothing else going on there. The swipe
//  itself is HistorySwipeController; the events reach it through `handlePointerEvent` (SidebarLayoutCommands.swift).
//

import AppKit
import WebKit

extension BrowserWindowController {
    func setUpHistorySwipe() {
        historySwipe.window = { [weak self] in self?.window }
        historySwipe.findTarget = { [weak self] point in self?.historySwipeTarget(at: point) }
        historySwipe.replay = { [weak self] event in (self?.window as? BrowserWindow)?.replayScrollEvent(event) }
        HistorySwipePageFeature.install()
        HistorySwipePageFeature.shared.addListener(historySwipe)
    }

    /// Nothing else is going on over the page: no card, Command Bar, Peek, find bar, capture, ⌃Tab switcher, Space
    /// slide or sidebar transition, and a page is selected (not an Easel or a note).
    var historySwipeMayStart: Bool {
        rootView.overlay == nil && !commandBar.isVisible && peek == nil && !isFindBarVisible && !hasNoPageSelected
            && capture.overlay == nil && capture.cardLayer == nil && !tabSwitcher.isActive && !spaceSlide.isActive
            && !rootView.isTransitioning && !privateLock.isLocked && !(window?.inLiveResize ?? false)
    }

    /// The page under a window point that a swipe may act on now: the web view the pointer is over (nothing laid over
    /// it: a notice, a banner, the drop zone), hosted by a pane of this window's page card, not in full screen.
    func historySwipeTarget(at windowPoint: NSPoint) -> HistorySwipeController.Target? {
        guard historySwipeMayStart, let content = window?.contentView,
              let hit = content.hitTest(content.superview?.convert(windowPoint, from: nil) ?? windowPoint) else { return nil }
        var view: NSView? = hit
        while let current = view, !(current is WKWebView) { view = current.superview }
        guard let webView = view as? WKWebView, webView.fullscreenState == .notInFullscreen,
              let pane = webView.superview as? TabPaneView, !pane.isPassive,
              pane.isDescendant(of: rootView.container), pane !== rootView.container.previewPane,
              let tab = pane.hostedTab, tab.contentView === webView else { return nil }
        return HistorySwipeController.Target(pane: pane, webView: webView, tab: tab)
    }
}
