//
//  BrowserWindowController+Zoom.swift
//  Aere Browser
//
//  (2026-12-29) What ⌘+, ⌘− and ⌘0 make bigger and smaller: what the person looks at. An agent chat when it fills the window
//  or has the keyboard beside a page, the page in a Fold when one is open, a Sketchbook's canvas, else the page in front.
//  docs/features/zoom.md.
//

import AppKit
import WebKit

/// A card over the page that has a size of its own (an article in Reader, a saved copy).
@MainActor
protocol ZoomingCard: OverlayCardView {
    /// ⌘+ (1), ⌘− (−1), ⌘0 (0). Returns its zoom now.
    func stepZoom(_ direction: Int) -> Double
}

extension BrowserShortcut {
    /// ⌘+ (1), ⌘− (−1), ⌘0 (0); nil: another shortcut.
    var zoomDirection: Int? {
        switch self {
        case .zoomIn: 1
        case .zoomOut: -1
        case .zoomReset: 0
        default: nil
        }
    }
}

extension NSAttributedString {
    /// With each of its fonts `scale` times as large.
    func sized(by scale: CGFloat) -> NSAttributedString {
        guard scale != 1 else { return self }
        let copy = NSMutableAttributedString(attributedString: self)
        enumerateAttribute(.font, in: NSRange(location: 0, length: length)) { value, range, _ in
            guard let font = value as? NSFont else { return }
            copy.addAttribute(.font, value: NSFont(descriptor: font.fontDescriptor, size: font.pointSize * scale) ?? font, range: range)
        }
        return copy
    }
}

extension NSWindow {
    /// Zooms the page in a small window that is no browser window: a sign-in, an extension's side panel. False: it has none.
    func zoomOwnPage(_ direction: Int) -> Bool {
        func webView(in view: NSView) -> WKWebView? {
            if let found = view as? WKWebView { return found }
            for inner in view.subviews.reversed() where !inner.isHidden {
                if let found = webView(in: inner) { return found }
            }
            return nil
        }
        guard let content = contentView, let page = webView(in: content) else { return false }
        let zoom = Workspace.zoomStep(direction, from: page.pageZoom)
        page.pageZoom = zoom
        if page !== content { ZoomIndicatorView.show(zoom: zoom, in: content, over: content.convert(page.bounds, from: page)) }
        return true
    }
}

extension BrowserWindowController {
    private enum ZoomTarget {
        case chat
        case artifact(ArtifactSurfaceView)
        case design(ArtifactCanvas)
        case canvas(UUID)
        case page(any BrowserTabHandle)
        case card(any ZoomingCard)
    }

    /// Nil: nothing here has a size to change (a note, Learn, no tab, a card over it all). Never what is hidden behind.
    private var zoomTarget: ZoomTarget? {
        if privateLock.isLocked { return nil }
        if let overlay = rootView.overlay {
            if let card = overlay.card as? any ZoomingCard { return .card(card) }
            if let peek, overlay.card === peek.card { return .page(peek.tab) }
            switch overlay.placement {
            // (A small card beside the page leaves it in view.)
            case .anchored, .placed: break
            case .centered, .drawer: return nil
            }
        }
        if isShowingRemoteProject { return .chat }
        if let viewer = artifactViewer, hasKeyboard(viewer) {
            return viewer.surface.canvas.map { .design($0) } ?? .artifact(viewer.surface)
        }
        if isShowingAgentChat { return .chat }
        if hasAgentPaneController, let pane = agentPaneController.view, hasKeyboard(pane) { return .chat }
        if isShowingLearn || selectedNoteID != nil { return nil }
        if let selectedEaselID { return .canvas(selectedEaselID) }
        if let design = (selectedTab as? ArtifactTab)?.viewer?.surface.canvas { return .design(design) }
        return selectedTab.map { .page($0) }
    }

    /// The chat the zoom card stands over: the one with the keyboard, else the one in front. Under its header, once it has messages.
    private var zoomedChat: NSView? {
        if isShowingRemoteProject {
            let chats = [remotePage.thread, remotePage.coordinator].filter { !$0.isHiddenOrHasHiddenAncestor }
            return (chats.first { hasKeyboard($0) } ?? chats.last)?.transcript
        }
        var focused = window?.firstResponder as? NSView
        while let view = focused, !(view is AgentPaneView) { focused = view.superview }
        guard let pane = focused as? AgentPaneView ?? (hasAgentPaneController ? agentPaneController.view : nil) else { return nil }
        return pane.transcript.isHidden ? pane : pane.transcript
    }

    private func hasKeyboard(_ view: NSView) -> Bool {
        guard view.window != nil, let responder = window?.firstResponder as? NSView else { return false }
        return responder.isDescendant(of: view)
    }

    /// Zoom In and the others have something to act on (the Command Bar offers them only then).
    var canZoom: Bool {
        switch zoomTarget {
        case nil: false
        case .page(let tab): tab.state.url != nil
        case .chat, .artifact, .design, .canvas, .card: true
        }
    }

    /// ⌘+ (1), ⌘− (−1), ⌘0 (0).
    func zoom(_ direction: Int) {
        switch zoomTarget {
        case .chat:
            rootView.showZoom(AgentChatZoom.step(direction), over: zoomedChat)
        case .artifact(let surface):
            rootView.showZoom(surface.stepZoom(direction), over: surface)
        case .design(let design):
            design.stepZoom(direction)
        case .card(let card):
            ZoomIndicatorView.show(zoom: card.stepZoom(direction), in: card, over: card.faceRect)
        case .canvas(let easelID):
            easelCanvas(for: easelID).zoomStep(direction)
        case .page(let tab):
            guard let zoom = workspace.stepPageZoom(direction, of: tab) else { return AereSound.beep() }
            if let peek, peek.tab === tab {
                ZoomIndicatorView.show(zoom: zoom, in: peek.card, over: peek.card.pane.frame)
            } else {
                rootView.showZoom(zoom, over: rootView.container.isShowingSplit ? tab.contentView : nil)
                tipZoomed(direction)
            }
        case nil:
            break
        }
    }
}
