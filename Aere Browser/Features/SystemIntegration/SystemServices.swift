//
//  SystemServices.swift
//  Aere Browser
//
//  (Gap round 2026-12-10) The one place the app controller calls into the system-integration features: App Intents /
//  Focus filter / Spotlight, local backups, on-device Space suggestions and sync. Every call is idempotent per workspace, so
//  a test may call them itself as well as the app controller. Each feature fills in its own `SystemServices+<Feature>`
//  file; this file only fans the calls out.
//

import AppKit

enum SystemServices {
    /// Before the session's database opens (a real launch or a test session): a backup the user chose to restore is
    /// swapped in here, the current data moved aside first.
    static func storeWillOpen(storageRoot: URL, arguments: [String]) {
        backupsStoreWillOpen(storageRoot: storageRoot, arguments: arguments)
    }

    /// The session's workspace and content services exist.
    static func workspaceDidOpen(_ app: AereAppController, arguments: [String]) {
        intentsWorkspaceDidOpen(app, arguments: arguments)
        backupsWorkspaceDidOpen(app, arguments: arguments)
        spaceSuggestWorkspaceDidOpen(app, arguments: arguments)
        bugReportsWorkspaceDidOpen(app, arguments: arguments)
        syncWorkspaceDidOpen(app, arguments: arguments)
    }

    /// The app quits or a test session ends; the store is still open.
    static func willClose(_ app: AereAppController) {
        syncWillClose(app)
        intentsWillClose(app)
        backupsWillClose(app)
        spaceSuggestWillClose(app)
        bugReportsWillClose(app)
    }

    /// A user activity handed to the app (a Spotlight result). Returns true when it was handled.
    static func continueUserActivity(_ activity: NSUserActivity) -> Bool {
        intentsContinueUserActivity(activity)
    }
}
