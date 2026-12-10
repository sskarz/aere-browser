//
//  AereSettingsWindow.swift
//  Aere Browser
//
//  The Settings window, owned by AppKit (not by a SwiftUI `Settings` scene): the tabs view sizes its window itself
//  (`AereSettingsTabsView.select`), and a scene that sizes its window from the content would fight that frame.
//  Opened by the app menu's "Settings…" (⌘,). Under the XCTest host / `--ui-testing` it is ordered back and the
//  app never activates.
//

import AppKit
import Foundation

@MainActor
final class AereSettingsWindowController: NSWindowController, NSWindowDelegate {
    let tabsView: AereSettingsTabsView

    init(nonIntrusive: Bool) {
        // (#1406) No taller than the screen (a taller page scrolls), and resizable in height.
        let size = AereSettingsTabsView.fittedSize(for: AereSettings.shared.selectedSettingsTab, on: NSScreen.main)
        tabsView = AereSettingsTabsView(frame: NSRect(origin: .zero, size: size))
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        window.collectionBehavior.insert(.fullScreenNone)
        window.title = "Settings"
        window.isReleasedWhenClosed = false
        window.contentView = tabsView
        window.setFrameAutosaveName("")
        if nonIntrusive {
            window.animationBehavior = .none
            window.isRestorable = false
        }
        super.init(window: window)
        window.delegate = self
        tabsView.updateWindowLimits()
        window.center()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// Shows the window (ordered back, never activating, when `nonIntrusive`).
    func show(nonIntrusive: Bool) {
        guard let window else { return }
        tabsView.finishTransition()
        // The stored tab may have changed since the window was last up.
        let stored = AereSettings.shared.selectedSettingsTab
        if stored != tabsView.selectedPageID { tabsView.select(stored, animated: false) }
        tabsView.refresh()
        if nonIntrusive {
            window.orderBack(nil)
            if NSApp.isActive { NSApp.deactivate() }
        } else {
            NSApp.activate()
            window.makeKeyAndOrderFront(nil)
        }
    }

    func windowWillClose(_ notification: Notification) {
        tabsView.finishTransition()
    }
}
