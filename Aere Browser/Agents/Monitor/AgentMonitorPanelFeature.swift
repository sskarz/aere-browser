//
//  AgentMonitorPanelFeature.swift
//  Aere Browser
//
//  (M18b, stream monitor-view) Entry point of the floating agent monitor. Called by `AgentSessionsFeature.install()`.
//  While no `AgentMonitorCenter` entry exists nothing of it may run.
//

import Foundation

@MainActor
enum AgentMonitorPanelFeature {
    /// One cheap observer of `AgentMonitorCenter.didChangeNotification`; everything else starts with the first entry.
    static func install() {
        AgentMonitorController.shared.install()
    }

    /// Tests: closes the monitor and drops its state (called by `AgentSessionsFeature.resetForTests()`).
    static func resetForTests() {
        AgentMonitorController.shared.resetForTests()
    }
}
