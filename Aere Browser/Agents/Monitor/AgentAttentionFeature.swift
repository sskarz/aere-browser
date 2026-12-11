//
//  AgentAttentionFeature.swift
//  Aere Browser
//
//  (M18b, stream attention) Entry point of the attention signals: sessions feed `AgentMonitorCenter` through
//  `AgentAttentionModel` (called from `AgentSession` / `AgentGrantPresenter`), the marks view is the monitor's
//  `AgentMonitorFactory.attentionOverlay`, the tab-row dot lives in `AgentMarking.decorateRow`, and `AgentAttentionSignals`
//  drives the Dock badge and the system notification. Called by `AgentSessionsFeature.install()`. While no task runs
//  nothing of it runs: install only sets a factory and one observer.
//

import CoreGraphics
import Foundation

@MainActor
enum AgentAttentionFeature {
    static func install() {
        AgentMonitorFactory.attentionOverlay = { AgentAttentionMarksView(frame: .zero) }
        if AereLaunchOptions.current.isUITesting, !(AgentAttentionSignals.system is RecordingAgentAttentionSystem) {
            AgentAttentionSignals.system = RecordingAgentAttentionSystem()
        }
        AgentAttentionSignals.install()
    }

    /// Tests: drops attention state, badge and recorded notifications (called by `AgentSessionsFeature.resetForTests()`).
    static func resetForTests() {
        AgentAttentionModel.shared.resetForTests()
        AgentAttentionSignals.resetForTests()
        AgentMonitorFactory.attentionOverlay = { AgentAttentionMarksView(frame: .zero) }
        AgentAttentionMarksView.animatesUnderTests = false
    }
}
