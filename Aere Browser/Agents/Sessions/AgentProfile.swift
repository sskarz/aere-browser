//
//  AgentProfile.swift
//  Aere Browser
//
//  (M18 Phase 2, stream sessions-profile) The hidden Agent profile: a normal persistent profile (its own
//  `WKWebsiteDataStore`, cookies, history) named "Agent" with one Space "Agents", kept in meta `agent_profile_id` and
//  left out of everything people pick from (`Workspace.visibleProfiles` / `visibleSpaces`). Created the first time
//  Agents is switched on or a session opens; reused (never duplicated) afterwards.
//

import Foundation

@MainActor
enum AgentProfile {
    static let profileName = "Agent"
    static let spaceName = "Agents"

    /// The Agent profile and its Agents Space, created if missing. Throws in incognito.
    @discardableResult
    static func ensure(in workspace: Workspace) throws -> (profile: Profile, space: Space) {
        guard !workspace.isIncognito else { throw WorkspaceError.notFound }
        let profile: Profile
        if let id = workspace.agentProfileID, let existing = workspace.profile(id), !existing.isIncognito {
            profile = existing
        } else {
            profile = try workspace.createProfile(name: uniqueName(profileName, taken: workspace.profiles.map(\.name)))
            workspace.setAgentProfile(profile.id)
        }
        if let space = workspace.spaces.first(where: { $0.profileID == profile.id }) { return (profile, space) }
        let space = try workspace.createSpace(name: workspace.uniqueSpaceName(spaceName), theme: .paper, profileID: profile.id)
        return (profile, space)
    }

    private static func uniqueName(_ base: String, taken: [String]) -> String {
        var name = base
        var number = 2
        while taken.contains(where: { $0.caseInsensitiveCompare(name) == .orderedSame }) {
            name = "\(base) \(number)"
            number += 1
        }
        return name
    }
}
