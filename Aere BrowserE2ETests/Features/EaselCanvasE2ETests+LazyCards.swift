@testable import Aere_Browser
import AppKit
import Darwin
import Foundation
import WebKit
import XCTest

/// Scenarios merged out of `EaselLazyCardsE2ETests` (see the test list in `EaselCanvasE2ETests.swift`).
@MainActor
extension EaselCanvasE2ETests {
    func partOnlyItemsNearTheViewportHaveViewsAndScrollingBuildsTheRest() async throws {
        let (window, canvas) = try openEasel_LazyCards()
        canvas.setDocument(grid(columns: 40, count: 400))
        window.layoutIfNeeded()
        XCTAssertLessThan(canvas.cardViews.count, 30, "A screenful of 400 notes has views")
        let far = canvas.document.texts[399]
        XCTAssertNil(canvas.cardViews[far.id], "A note 12,000 points away is only a model value")
        XCTAssertNil(driver.findView(identifier: "aere.easelTextCard.399", in: window), "and is not in the accessibility tree")
        canvas.setScroll(CGPoint(x: far.x - 100, y: far.y - 100))
        window.layoutIfNeeded()
        XCTAssertNotNil(canvas.cardViews[far.id], "Scrolling to it builds its view")
        XCTAssertNotNil(driver.findView(identifier: "aere.easelTextCard.399", in: window))
        XCTAssertNil(canvas.cardViews[canvas.document.texts[0].id], "The first note's view was let go")
        let attached = canvas.board.subviews.compactMap { $0 as? EaselCardView }
        XCTAssertEqual(attached.count, canvas.cardViews.count)
        XCTAssertEqual(Set(attached.map(\.elementID)).count, attached.count, "No element has two views")
    }

    func partACommitChangesOnlyTheViewOfTheCardItTouched() async throws {
        let (window, canvas) = try openEasel_LazyCards()
        canvas.setDocument(grid(columns: 4, count: 8))
        window.layoutIfNeeded()
        let views = canvas.cardViews
        XCTAssertEqual(views.count, 8)
        let moved = canvas.document.texts[2].id
        canvas.moveElement(moved, to: CGPoint(x: 55, y: 66))
        XCTAssertEqual(canvas.cardViews.count, 8)
        for (id, view) in views { XCTAssertTrue(canvas.cardViews[id] === view, "Every card kept its view") }
        XCTAssertEqual(views[moved]?.modelFrame.origin, CGPoint(x: 55, y: 66))
        // Deleting one shifts the ids of the notes after it (ids follow the document position), views stay.
        canvas.select(canvas.document.texts[0].id)
        canvas.deleteSelected()
        XCTAssertEqual(canvas.cardViews.count, 7)
        for (id, view) in canvas.cardViews {
            let index = try XCTUnwrap(canvas.textIndex[id])
            XCTAssertEqual(view.accessibilityIdentifier(), "aere.easelTextCard.\(index)")
        }
        canvas.undo()
        XCTAssertEqual(canvas.cardViews.count, 8)
        for (id, view) in canvas.cardViews {
            let index = try XCTUnwrap(canvas.textIndex[id])
            XCTAssertEqual(view.accessibilityIdentifier(), "aere.easelTextCard.\(index)")
            XCTAssertEqual(view.modelFrame, canvas.modelFrame(of: id))
        }
    }

    func partAPlainBoxBelowThirtyPercentCanBeDraggedAndLetsGoOfItsViewAfterwards() async throws {
        let (window, canvas) = try openEasel_LazyCards()
        canvas.setDocument(grid(columns: 4, count: 8))
        canvas.setZoom(0.2, anchor: .zero)
        window.layoutIfNeeded()
        XCTAssertTrue(canvas.cardViews.isEmpty, "No views for plain boxes")
        let id = canvas.document.texts[1].id
        let start = canvas.modelFrame(of: id)!
        let from = canvas.board.convert(canvas.boardPoint(forCanvas: CGPoint(x: start.midX, y: start.midY)), to: nil)
        let to = NSPoint(x: from.x + 40, y: from.y - 30)
        driver.dragPath(from: from, to: to, in: window)
        window.layoutIfNeeded()
        let moved = canvas.document.texts[1]
        XCTAssertEqual(moved.x, start.minX + 200, accuracy: 6, "A 40 point drag at 20 % moves the note 200 canvas points")
        XCTAssertEqual(moved.y, start.minY + 150, accuracy: 6)
        XCTAssertEqual(canvas.selectedElementID, id)
        XCTAssertNil(canvas.pinnedCardID, "The press is over")
        XCTAssertTrue(canvas.cardViews.isEmpty, "The box has no view again")
        // A press on empty paper selects nothing.
        let empty = canvas.board.convert(CGPoint(x: 700, y: 600), to: nil)
        driver.clickInWindow(at: empty, in: window)
        XCTAssertNil(canvas.selectedElementID)
    }

}
