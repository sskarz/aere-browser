//
//  SystemServices+SpaceSuggest.swift
//  Aere Browser
//
//  (Gap round 2026-12-10) On-device Space suggestion hooks: one `SpaceSuggestController` per persistent workspace. Both
//  hooks are idempotent per workspace (a second `workspaceDidOpen` for the same workspace is a no-op; a new workspace
//  after a relaunch replaces the old controller). See docs/features/system-2026-12-10.md, section 4.
//

import AppKit

extension SystemServices {
    private static var spaceSuggestControllers: [ObjectIdentifier: SpaceSuggestController] = [:]

    static func spaceSuggestWorkspaceDidOpen(_ app: AereAppController, arguments: [String]) {
        guard let workspace = app.workspace else { return }
        if spaceSuggestControllers[ObjectIdentifier(workspace)] != nil { return }
        // A different workspace means a new session: the old controller (and its observer) goes first.
        for controller in spaceSuggestControllers.values { controller.shutDown() }
        spaceSuggestControllers.removeAll()
        spaceSuggestControllers[ObjectIdentifier(workspace)] = SpaceSuggestController(workspace: workspace, app: app)
    }

    static func spaceSuggestWillClose(_ app: AereAppController) {
        for controller in spaceSuggestControllers.values { controller.shutDown() }
        spaceSuggestControllers.removeAll()
    }

    /// The controller of a workspace (nil before `workspaceDidOpen`, or for a private window's workspace).
    static func spaceSuggestController(for workspace: Workspace) -> SpaceSuggestController? {
        spaceSuggestControllers[ObjectIdentifier(workspace)]
    }
}

extension AereSettings {
    static let suggestsSpacesKey = "aere.ai.feature.spaceSuggest"

    /// "Suggest a Space for new tabs" (Settings ▸ AI). Off by default, and only active while AI is on.
    var suggestsSpaces: Bool { defaults.bool(forKey: Self.suggestsSpacesKey) }

    func setSuggestsSpaces(_ on: Bool) {
        guard on != suggestsSpaces else { return }
        defaults.set(on, forKey: Self.suggestsSpacesKey)
        NotificationCenter.default.post(name: Self.didChangeNotification, object: self)
    }
}
