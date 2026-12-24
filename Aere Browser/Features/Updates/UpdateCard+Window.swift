//
//  UpdateCard+Window.swift
//  Aere Browser
//
//  (2026-12-10) Each browser window's sidebar shows `AereUpdateCenter`'s phase as the update card. A check the user
//  asked for ("Check for Updates…") brings a collapsed sidebar out and keeps it out until the card goes, in the
//  front window only.
//

import AppKit
import Foundation

extension BrowserWindowController {
    func setUpUpdateCard() {
        let card = rootView.sidebar.updateCard
        let center = AereUpdateCenter.shared
        card.onPrimary = { center.primary() }
        card.onLater = { center.later() }
        card.onClose = {
            switch center.phase {
            case .checking, .downloading: center.cancel()
            default: center.close()
            }
        }
        updateCardBinding = ObservationLoop { [weak self] in
            let phase = center.phase, offer = center.offer, request = center.celebrationRequest
            let userInitiated = center.isUserInitiated
            MainActor.assumeIsolated { self?.applyUpdateCard(phase: phase, offer: offer, request: request,
                                                             userInitiated: userInitiated) }
        }
    }

    private func applyUpdateCard(phase: AereUpdateCenter.Phase, offer: AereUpdateCenter.Offer?, request: Int,
                                 userInitiated: Bool) {
        let sidebar = rootView.sidebar
        let wasHidden = sidebar.updateCard.isHidden
        if phase == .hidden { sidebar.willHide(sidebar.updateCard) }
        sidebar.updateCard.apply(phase: phase, offer: offer, currentName: AereUpdateCenter.shared.currentName,
                                 celebrationRequest: request)
        if wasHidden != sidebar.updateCard.isHidden || !sidebar.updateCard.isHidden { sidebar.needsLayout = true }
        // A check the user asked for is seen even with the sidebar collapsed: hold the floating sidebar out.
        let front = AereAppController.shared.currentBrowser === self
        let wantsHold = phase != .hidden && userInitiated && front && rootView.floatsSidebar
        if wantsHold, !updateCardHoldsSidebar {
            updateCardHoldsSidebar = true
            rootView.floating.holdForOverlay()
        } else if !wantsHold, updateCardHoldsSidebar {
            updateCardHoldsSidebar = false
            rootView.floating.overlayDidDismiss()
        }
    }
}
