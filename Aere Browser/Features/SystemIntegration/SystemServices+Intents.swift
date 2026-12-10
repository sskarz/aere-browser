//
//  SystemServices+Intents.swift
//  Aere Browser
//
//  (Gap round 2026-12-10) App Intents, Focus filter and Spotlight hooks (see `SystemIntegration`).
//

import AppKit
import CoreSpotlight

extension SystemServices {
    static func intentsWorkspaceDidOpen(_ app: AereAppController, arguments: [String]) {
        SystemIntegration.shared.workspaceDidOpen(app)
    }

    static func intentsWillClose(_ app: AereAppController) {
        SystemIntegration.shared.shutDown()
    }

    /// A Spotlight result (`CSSearchableItemActionType`) continues into the item's Space.
    static func intentsContinueUserActivity(_ activity: NSUserActivity) -> Bool {
        guard activity.activityType == CSSearchableItemActionType,
              let identifier = activity.userInfo?[CSSearchableItemActivityIdentifier] as? String else { return false }
        return SystemIntegration.shared.openSpotlightResult(identifier)
    }
}
