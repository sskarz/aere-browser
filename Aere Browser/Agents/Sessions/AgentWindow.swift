//
//  AgentWindow.swift
//  Aere Browser
//
//  (M18 Phase 2, stream sessions-profile) The agent window: one `BrowserWindowController` on the persistent workspace,
//  switched to the Agents Space, where agent tabs are shown. It never becomes key and never activates Aere: it is
//  opened behind the user's windows (under tests it is ordered back like every test window), reused while open and
//  reopened when the user closes it. A closed session's tabs stay in the Agents Space.
//

import AppKit
import Foundation

@MainActor
final class AgentWindowCoordinator {
    private struct Weak { weak var controller: BrowserWindowController? }
    private var windows: [Weak] = []

    /// Every agent window that is still open.
    var controllers: [BrowserWindowController] {
        windows.compactMap(\.controller).filter { c in AereAppController.shared.browserControllers.contains { $0 === c } }
    }

    func isAgentWindow(_ controller: BrowserWindowController) -> Bool {
        windows.contains { $0.controller === controller }
    }

    func forget() { windows = [] }

    /// Closes the agent windows (Agents switched off).
    func closeAll() {
        let open = controllers
        windows = []
        for controller in open { controller.window?.close() }
    }

    /// The agent window of `workspace`, showing `space`: reused while open, else opened in the background.
    func controller(for workspace: Workspace, showing space: Space) throws -> BrowserWindowController {
        if let existing = controllers.first(where: { $0.workspace === workspace }) {
            if existing.currentSpaceID != space.id { existing.switchToSpace(space.id) }
            return existing
        }
        // Core's background window: never key or main, Aere not activated, behind the user's windows, not restorable.
        guard let controller = AereAppController.shared.openBackgroundBrowserWindow(spaceID: space.id) else {
            throw AgentError.make(.internalError, "Aere couldn't open a window for the agent.", "Try again in a moment.")
        }
        windows.append(Weak(controller: controller))
        return controller
    }
}
