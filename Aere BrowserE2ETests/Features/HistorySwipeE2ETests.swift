@testable import Aere_Browser
import AppKit
import CoreGraphics
import Foundation
import QuartzCore
import WebKit
import XCTest

/// (Ink Nudge, owner 2026-12-13) The two-finger back / forward swipe over the page card that Aere draws itself
/// (docs/features/history-swipe.md): real phased scroll events through `window.sendEvent` over real pages (`+Gestures`,
/// `+Look`). The decision model fed recorded sample sequences is in the unit tier (`HistorySwipeUnitTests`). What can't be driven in-process:
/// the real trackpad's gesture recognition and the system's "Swipe between pages" setting
/// (`HistorySwipeController.trackingEnabledOverride` stands in for it).
@MainActor
final class HistorySwipeE2ETests: AereE2ETestCase {
    /// Event clock of the gestures these tests stamp themselves.
    var clockBase = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
    var clockTime = 0.0

    override func setUp() async throws {
        try await super.setUp()
        HistorySwipeController.trackingEnabledOverride = true
    }

    override func tearDownWithError() throws {
        HistorySwipeController.trackingEnabledOverride = nil
        HistorySwipeController.wheelVerdictOverride = nil
        AereMotion.durationOverride = nil
        AereMotion.holdsClock = false
        SwipeHooks.resetAll()
        try super.tearDownWithError()
    }
}
