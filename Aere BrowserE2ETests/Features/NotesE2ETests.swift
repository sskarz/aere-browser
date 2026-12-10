@testable import Aere_Browser
import AppKit
import Foundation
import XCTest

/// M14 Notes: one class for the smoke, closed-items, adversarial and QA tests (split over `NotesE2ETests+*.swift`).
/// Shared hooks: the editor's save delay is short under tests and the shortcut overrides are reset.
@MainActor
final class NotesE2ETests: AereE2ETestCase {
    override func setUpWithError() throws {
        try super.setUpWithError()
        NoteEditorView.saveDelay = 0.2
    }

    override func tearDownWithError() throws {
        NoteEditorView.saveDelay = 0.5
        AereSettings.shared.shortcuts.resetAll()
        try super.tearDownWithError()
    }
}
