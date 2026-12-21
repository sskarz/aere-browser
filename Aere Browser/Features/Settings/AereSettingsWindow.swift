//
//  AereSettingsWindow.swift
//  Aere Browser
//
//  The Settings window, owned by AppKit (not by a SwiftUI `Settings` scene, which would size the window from its content).
//  Opened by the app menu's "Settings…" (⌘,). It has one size for every section, 900 × 700 at first; a size the person drags
//  it to is kept. Its three buttons sit in the sidebar. Under the XCTest host / `--ui-testing` it is ordered back and the app
//  never activates.
//

import AppKit
import Foundation

@MainActor
final class AereSettingsWindowController: NSWindowController, NSWindowDelegate {
    let tabsView: AereSettingsTabsView

    init(nonIntrusive: Bool) {
        let size = AereSettingsTabsView.fittedSize(on: NSScreen.main)
        tabsView = AereSettingsTabsView(frame: NSRect(origin: .zero, size: size))
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.collectionBehavior.insert(.fullScreenNone)
        window.title = "Settings"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isReleasedWhenClosed = false
        window.contentView = tabsView
        window.contentMinSize = NSSize(width: min(size.width, AereSettingsTabsView.minimumSize.width),
                                       height: min(size.height, AereSettingsTabsView.minimumSize.height))
        window.setFrameAutosaveName("")
        // Tab goes on from the search field to the sections and the page. (Without this AppKit makes no loop, as the window has
        // a first responder of its own.)
        window.autorecalculatesKeyViewLoop = true
        if nonIntrusive {
            window.animationBehavior = .none
            window.isRestorable = false
        }
        super.init(window: window)
        window.delegate = self
        window.center()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// Shows the window (ordered back, never activating, when `nonIntrusive`).
    func show(nonIntrusive: Bool) {
        guard let window else { return }
        tabsView.finishTransition()
        tabsView.clearSearch()
        // The stored section may have changed since the window was last up.
        let stored = AereSettings.shared.selectedSettingsTab
        if stored != AereSettingsTabsView.section(of: tabsView.selectedPageID) { tabsView.select(stored, animated: false) }
        tabsView.refresh()
        if nonIntrusive {
            window.orderBack(nil)
            if NSApp.isActive { NSApp.deactivate() }
        } else {
            NSApp.activate()
            window.makeKeyAndOrderFront(nil)
        }
        tabsView.picture.stage.resume()
    }

    func windowDidEndLiveResize(_ notification: Notification) {
        guard let size = window?.contentView?.bounds.size else { return }
        AereSettings.shared.setSettingsWindowSize(size)
    }

    func windowWillClose(_ notification: Notification) {
        tabsView.finishTransition()
    }
}
