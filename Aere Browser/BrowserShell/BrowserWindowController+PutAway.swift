//
//  BrowserWindowController+PutAway.swift
//  Aere Browser
//
//  (Your Machines, step 3) A window that leaves the screen while its agents work on, and comes back as it was. When and why is
//  `KeepWorking`'s.
//

import AppKit

extension BrowserWindowController {
    /// Off the screen, with everything that shows or plays over it ended. The chats, the sidebar and the selection stay.
    func leaveScreen() {
        commandBar.dismiss()
        tabSwitcher.cancel()
        rootView.dismissOverlay()
        endPageAI()
        endTips()
        endLearn()
        rootView.colorTransition.finish()
        spaceSlide.abort()
        historySwipe.abort()
        rootView.finishTransition()
        for sheet in window?.sheets ?? [] { window?.endSheet(sheet) }
        for canvas in easelCanvases.values { canvas.flushViewState() }
        flushNoteEdits()
        workspace.saveSession()
        autoPictureInPicture.tearDownAll()
        favoritePreviews.dismiss()
        // The card lets go of its pages, so they can be unloaded. A chat in the card stays in it.
        if !isShowingAgentChat, !isShowingRemoteProject {
            rootView.container.suppressNextTabBlend = true
            rootView.container.show(tab: nil)
            rootView.container.suppressNextTabBlend = false
        }
        remote.view?.closeUp()
        windowTabs.letSelectionSleep()
        HandoffController.shared.windowResignedKey(self)
        ListenToPage.shared.checkStillThere()
        guard let window else { return }
        // Ordered out in full screen, a window leaves its empty Space behind (`KeepWorking.leaveNextFullScreen`).
        if !window.styleMask.contains(.fullScreen) { window.orderOut(nil) }
    }

    /// The window left full screen, or couldn't: put away, it leaves the screen now.
    func finishLeavingScreen() {
        guard putAway != nil else { return }
        window?.orderOut(nil)
        KeepWorking.shared.leaveNextFullScreen()
    }

    /// Its pages load again and the card shows what is selected now.
    func returnToScreen() {
        windowTabs.wakeSelection()
        reloadSidebar()
        refreshSelection()
        if let window, window.isMiniaturized { window.deminiaturize(nil) }
        guard returnsFullScreen else { return }
        returnsFullScreen = false
        // Not before it is on the screen.
        DispatchQueue.main.async { [weak self] in
            guard let window = self?.window, window.isVisible, !window.styleMask.contains(.fullScreen) else { return }
            window.toggleFullScreen(nil)
        }
    }
}
