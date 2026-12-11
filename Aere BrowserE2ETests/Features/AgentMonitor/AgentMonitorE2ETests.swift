@testable import Aere_Browser
import AppKit
import Foundation
import WebKit
import XCTest

/// (M18b) The agent monitor (`AgentMonitorE2ETests+View*.swift`) and its attention signals
/// (`AgentMonitorE2ETests+Attention*.swift`). One class; topics are extension files. A topic that sets a static hook of
/// its own resets it with `addTeardownBlock` (this file is shared; don't edit it from a stream).
@MainActor
final class AgentMonitorE2ETests: AereE2ETestCase {
    override func tearDownWithError() throws {
        AgentSessionsFeature.resetForTests()
        try super.tearDownWithError()
    }

    /// Nothing of the monitor exists while no task runs.
    func testNoMonitorEntriesWhileNoTaskRuns() throws {
        XCTAssertFalse(AgentMonitorCenter.shared.hasEntries)
    }
}
