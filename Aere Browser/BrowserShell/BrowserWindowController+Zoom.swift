//
//  BrowserWindowController+Zoom.swift
//  Aere Browser
//
//  (2026-12-29) What ⌘+, ⌘− and ⌘0 make bigger and smaller: what the person looks at. An agent chat when it fills the window
//  or has the keyboard beside a page, the page in a Fold when one is open, a Sketchbook's canvas, else the page in front.
//  docs/features/zoom.md.
//

import AppKit

extension BrowserWindowController {
    private enum ZoomTarget {
        case chat(beside: Bool)
        case artifact(ArtifactSurfaceView)
        case canvas(UUID)
        case page(any BrowserTabHandle)
    }

    /// Nil: nothing here has a size to change (a note, Learn, no tab).
    private var zoomTarget: ZoomTarget? {
        if let peek { return .page(peek.tab) }
        if isShowingRemoteProject { return .chat(beside: false) }
        if let viewer = artifactViewer, hasKeyboard(viewer) { return .artifact(viewer.surface) }
        if isShowingAgentChat { return .chat(beside: false) }
        if hasAgentPaneController, let pane = agentPaneController.view, hasKeyboard(pane) { return .chat(beside: true) }
        if isShowingLearn || selectedNoteID != nil { return nil }
        if let selectedEaselID { return .canvas(selectedEaselID) }
        return selectedTab.map { .page($0) }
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
        case .chat, .artifact, .canvas: true
        }
    }

    /// ⌘+ (1), ⌘− (−1), ⌘0 (0).
    func zoom(_ direction: Int) {
        switch zoomTarget {
        case .chat(let isBeside):
            rootView.showZoom(AgentChatZoom.step(direction), overAgentPane: isBeside)
        case .artifact(let surface):
            rootView.showZoom(surface.stepZoom(direction))
        case .canvas(let easelID):
            easelCanvas(for: easelID).zoomStep(direction)
        case .page(let tab):
            guard let zoom = workspace.stepPageZoom(direction, of: tab) else { return AereSound.beep() }
            if let peek, peek.tab === tab {
                ZoomIndicatorView.show(zoom: zoom, in: peek.card, over: peek.card.pane.frame)
            } else {
                rootView.showZoom(zoom)
                tipZoomed(direction)
            }
        case nil:
            // (A note or Learn has nothing to zoom, quietly; a window without a tab says so.)
            if selectedNoteID == nil, !isShowingLearn { AereSound.beep() }
        }
    }
}
