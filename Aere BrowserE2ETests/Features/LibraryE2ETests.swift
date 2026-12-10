@testable import Aere_Browser
import AppKit
import Foundation
import XCTest

/// M14 Library: one class for the smoke, performance and QA tests (split over `LibraryE2ETests+*.swift`).
/// Shared hooks: the motion overrides and shortcut rebindings are reset after every test.
@MainActor
final class LibraryE2ETests: AereE2ETestCase {
    override func tearDownWithError() throws {
        AereMotion.durationOverride = nil
        AereMotion.holdsClock = false
        AereMotion.finishAll()
        AereSettings.shared.shortcuts.resetAll()
        try super.tearDownWithError()
    }
}
