@testable import Aere_Browser
import AppKit
import XCTest

/// (2026-12-16, found by hand) What a card's form said ("“Personal” is already taken.") stayed on the card after the form was
/// left with Esc, and was still there over the next thing done in it (the delete question of a row). It goes with the form.
@MainActor
final class FormErrorsUnitTests: AereUnitTestCase {
    private func shown<T: NSView>(_ view: T) -> T {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 480, height: 640), styleMask: .titled, backing: .buffered, defer: true)
        window.contentView = view
        view.frame = NSRect(x: 0, y: 0, width: 480, height: 640)
        view.layoutSubtreeIfNeeded()
        return view
    }

    private func rows(in view: NSView) -> [KeyedItemView] {
        view.subviews.flatMap { ($0 as? KeyedItemView).map { [$0] } ?? rows(in: $0) }
    }

    func testAProfileRenameLeavesItsErrorBehind() throws {
        let personal = UUID(), work = UUID()
        let card = shown(ProfilesManagerCard(rows: [.init(id: personal, name: "Personal", spaceCount: 1, canDelete: false),
                                                    .init(id: work, name: "Work", spaceCount: 1, canDelete: true)]))
        let workRow = try XCTUnwrap(rows(in: card).first { $0.itemID == work.uuidString })
        // Rename "Work" to a name in use, then Esc.
        workRow.onRename?()
        card.nameBox.field.stringValue = "Personal"
        card.showError("“Personal” is already taken.")
        XCTAssertTrue(card.leaveForm())
        XCTAssertTrue(card.errorLabel.isHidden, "Esc")
        XCTAssertEqual(card.errorLabel.stringValue, "")

        // The same from the start of another rename, and from a Delete question.
        workRow.onRename?()
        card.showError("“Personal” is already taken.")
        workRow.onRename?()
        XCTAssertTrue(card.errorLabel.isHidden, "another rename")
        _ = card.leaveForm()
        card.showError("“Personal” is already taken.")
        workRow.onDelete?()
        XCTAssertTrue(card.errorLabel.isHidden, "the delete question")
        ItemDeleteConfirm.withdraw(askedIn: card)
    }

    func testThePasswordEditorLeavesWhatItSaidBehind() throws {
        let card = shown(PasswordsCard())
        card.beginEditing(nil)
        card.setStatus("That site isn't a web address.", isProblem: true)
        XCTAssertTrue(card.leaveForm(), "Esc")
        XCTAssertEqual(card.statusLabel.stringValue, "")
    }
}
