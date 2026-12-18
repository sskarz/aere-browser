//
//  BrowserWindowController+Plume.swift
//  Aere Browser
//
//  (Plume, 2026-12-18) What Plume does in this window: the same paths as the person's own keys and clicks
//  (`perform(_:)` for Aere's commands, `switchToSpace`, `openTab`). See PlumeController.swift.
//

import AppKit
import Foundation

extension BrowserWindowController: PlumeActing {
    /// Wires Plume into this window: ⌃⌥ and Esc from the window, a click on the mascot, the Settings switch.
    func startPlume() {
        guard let window = window as? BrowserWindow else { return }
        window.plumeEventHandler = { [weak self] event in
            guard let self, !self.privateLock.isLocked else { return false }
            return self.plume.handle(event)
        }
        rootView.plume.onClick = { [weak self] in self?.plume.toggleFromClick() }
        plume.refresh()
    }

    var plumeSpaces: [(id: UUID, name: String)] {
        workspace.visibleSpaces.map { (id: $0.id, name: $0.name) }
    }

    var plumeIsPrivate: Bool { isIncognito }

    func plumePerform(_ shortcut: BrowserShortcut) -> Bool {
        // ⌘T opens the Command Bar to type into; a spoken "new tab" means the tab itself.
        if shortcut == .newTab {
            openTab(url: nil)
            return true
        }
        return perform(shortcut)
    }

    func plumeSwitchSpace(_ id: UUID) {
        switchToSpace(id, animated: true)
    }

    func plumeOpen(_ url: URL) {
        openTab(url: url)
    }

    func plumeShow(_ state: PlumeState) {
        rootView.plume.show(state)
    }
}
