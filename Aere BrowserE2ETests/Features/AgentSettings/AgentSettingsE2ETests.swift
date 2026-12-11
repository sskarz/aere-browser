@testable import Aere_Browser
import AppKit
import Foundation
import XCTest

/// (M18 Phase 4) Settings ▸ Agents, agent detection, the onboarding row, the signed-in-sessions consent card
/// (settings-ui stream: this file + `AgentSettingsE2ETests+UI.swift`) and `AgentCredentialStore`, sign-ins and
/// credential passing (credentials stream: `AgentSettingsE2ETests+Credentials.swift`). One class, slot 4.
/// Every static hook / override a test sets is reset in `tearDownWithError` (each stream resets its own in its own file's
/// `reset…StreamHooks()`, called from here).
@MainActor
final class AgentSettingsE2ETests: AereE2ETestCase {
    /// (settings-ui stream) Fake CLIs created by the running test, removed in `tearDownWithError`.
    var uiFakeCLIs: [AgentFakeCLIs] = []
    /// (settings-ui stream) Windows the running test opened, closed in `tearDownWithError`.
    var uiWindows: [NSWindow] = []

    override func setUpWithError() throws {
        try super.setUpWithError()
    }

    override func tearDownWithError() throws {
        resetUIStreamHooks()
        resetCredentialsStreamHooks()
        try super.tearDownWithError()
    }
}
