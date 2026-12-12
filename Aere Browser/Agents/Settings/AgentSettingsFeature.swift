//
//  AgentSettingsFeature.swift
//  Aere Browser
//
//  Entry point of Settings ▸ Agents, onboarding and credentials (slot 4). The tab itself is `AgentsSettingsPage` (listed
//  in `AereSettingsTabsView.pages`).
//
//  Called once at launch by `AgentsFeature.install()`. While `AereSettings.shared.agentsEnabled` is false nothing may
//  run: this only registers two cheap closures (nothing is read, started or contacted):
//    - the onboarding Customize row ("Use your coding agents in Aere"), once;
//    - `AgentProfileHooks.profileWasDeleted` -> `AgentCredentials.shared.profileWasDeleted` (a deleted profile's
//      agent accounts go with it, even while agents are off), and `AgentSafety.profileWasDeleted` (its cached folder
//      grants).
//

import Foundation

@MainActor
enum AgentSettingsFeature {
    private(set) static var isInstalled = false

    /// What `install()` puts in `AgentProfileHooks.profileWasDeleted` (tests restore it after changing the hook).
    /// (Review round, #1688) Also drops the profile's "Always" grants from the safety cache (the store rows cascade).
    static let profileDeletedHook: @MainActor (UUID) -> Void = { id in
        AgentCredentials.shared.profileWasDeleted(id)
        AgentSafety.profileWasDeleted(id)
    }

    static func install() {
        AgentProfileHooks.profileWasDeleted = profileDeletedHook
        guard !isInstalled else { return }
        isInstalled = true
        OnboardingCustomizePanel.extraRowFactories.append { AgentsOnboardingRow.makeRow() }
        OnboardingAgentsStepFactory.make = { AgentsOnboardingStep.make() }
    }
}
