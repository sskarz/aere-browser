@testable import Aere_Browser
import AppKit
import XCTest

/// (2026-12-16) Bug class: a right-click or ⌃-click on a card over the window (or beside it) opened the menu of the page behind.
/// AppKit hands a secondary click that nothing under the pointer has a menu for to the view beneath. A real `OverlayView` and
/// card over a stand-in for the page; the clicks go to the view under the pointer, as `NSWindow` gives them, and on from there
/// AppKit's own way. (A real window's `sendEvent`: `ContentBlockingE2ETests.testRightAndControlClicksOnTheCardNeverOpenThePagesMenu`.)
@MainActor
final class OverlayRightClickUnitTests: AereUnitTestCase {
    /// What lies under the overlay: it notes every right-click and every menu it is asked for.
    private final class Page: NSView {
        var asked: [String] = []
        override func rightMouseDown(with event: NSEvent) { asked.append("rightMouseDown") }
        override func menu(for event: NSEvent) -> NSMenu? { asked.append("menu"); return nil }
    }

    private final class Row: NSView {
        let rowMenu = NSMenu(title: "Row")
        override func menu(for event: NSEvent) -> NSMenu? { rowMenu }
    }

    private final class Card: OverlayCardView {
        let label = NSTextField(labelWithString: "A built-in filter list")
        let row = Row()
        /// A row of the kit with a right-click menu (Rename…, Delete), as in Profiles or Passwords.
        let keyedRow = KeyedItemView(itemID: "row")
        /// A row without a menu, inside a body view (as a built-in filter list is).
        let quiet = NSView()
        let body = NSView()
        override init(identifier: String, title: String) {
            super.init(identifier: identifier, title: title)
            label.frame = NSRect(x: 20, y: 60, width: 200, height: 20)
            row.frame = NSRect(x: 20, y: 140, width: 200, height: 30)
            body.frame = NSRect(x: 0, y: 180, width: 280, height: 30)
            quiet.frame = NSRect(x: 20, y: 0, width: 200, height: 30)
            body.addSubview(quiet)
            keyedRow.frame = NSRect(x: 20, y: 100, width: 200, height: 30)
            keyedRow.itemMenu = { ItemMenu(rename: .init("Rename…", "aere.test.rename") {}, delete: [.init("Delete", "aere.test.delete") {}]) }
            [label, row, body, keyedRow].forEach(addSubview)
        }
        required init?(coder: NSCoder) { fatalError() }
        override func preferredSize(maxWidth: CGFloat) -> NSSize { NSSize(width: 300, height: 240) }
    }

    private var window: NSWindow!
    private var page: Page!
    private var card: Card!
    private var overlay: OverlayView!
    private var dismissals = 0

    override func setUpWithError() throws {
        try super.setUpWithError()
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 600), styleMask: .borderless, backing: .buffered, defer: true)
        let content = NSView(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
        window.contentView = content
        page = Page(frame: content.bounds)
        content.addSubview(page)
        card = Card(identifier: "aere.test.card", title: "Content Blocking")
        overlay = OverlayView(card: card, placement: .centered)
        overlay.frame = content.bounds
        overlay.onDismiss = { [unowned self] in dismissals += 1 }
        content.addSubview(overlay)
        overlay.layoutSubtreeIfNeeded()
    }

    override func tearDownWithError() throws {
        window = nil
        try super.tearDownWithError()
    }

    private func event(_ type: NSEvent.EventType, at view: NSView, _ flags: NSEvent.ModifierFlags = []) throws -> (NSEvent, NSView) {
        let point = view.convert(NSPoint(x: min(4, view.bounds.midX), y: min(4, view.bounds.midY)), to: nil)
        let event = try XCTUnwrap(NSEvent.mouseEvent(with: type, location: point, modifierFlags: flags, timestamp: 0, windowNumber: window.windowNumber,
                                                     context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        let content = try XCTUnwrap(window.contentView)
        return (event, try XCTUnwrap(content.hitTest(content.superview?.convert(point, from: nil) ?? point)))
    }

    /// A right-click goes to the view under the pointer (`NSWindow` does that); from there AppKit's own way. Beside the card it
    /// does nothing either: the card stays (owner).
    func testARightClickOnTheCardOrBesideItNeverReachesThePage() throws {
        for (name, view) in [("a label", card.label as NSView), ("a row without a menu", card.quiet), ("the card", card!), ("the scrim", overlay!)] {
            let (click, hit) = try event(.rightMouseDown, at: view)
            hit.rightMouseDown(with: click)
            XCTAssertEqual(page.asked, [], name)
        }
        XCTAssertEqual(dismissals, 0, "the card stays")
    }

    /// A ⌃-click comes as a press: the card and the overlay keep it, and beside the card it is a right-click, so the card stays
    /// (owner: a ⌃-click is how many people right-click).
    func testAControlClickOnTheCardOrBesideItNeverReachesThePage() throws {
        for (name, view) in [("a label", card.label as NSView), ("a row without a menu", card.quiet), ("the card", card!), ("the scrim", overlay!)] {
            let (click, hit) = try event(.leftMouseDown, at: view, .control)
            hit.mouseDown(with: click)
            XCTAssertEqual(page.asked, [], name)
        }
        XCTAssertEqual(dismissals, 0, "the card stays")
        let (plain, hit) = try event(.leftMouseDown, at: overlay)
        hit.mouseDown(with: plain)
        XCTAssertEqual(dismissals, 1, "a plain click beside the card still closes it")
    }

    /// The ⌃Tab switcher shows only while ⌃ is held: a click beside it carries ⌃ and still cancels it.
    func testAControlClickBesideTheTabSwitcherStillCancelsIt() throws {
        let switcher = TabSwitcherCard(entries: [])
        let layer = OverlayView(card: switcher, placement: .centered)
        layer.frame = try XCTUnwrap(window.contentView).bounds
        var cancelled = 0
        layer.onDismiss = { cancelled += 1 }
        try XCTUnwrap(window.contentView).addSubview(layer)
        layer.layoutSubtreeIfNeeded()
        let (click, _) = try event(.leftMouseDown, at: layer, .control)
        layer.mouseDown(with: click)
        XCTAssertEqual(cancelled, 1)
    }

    /// A row with a menu of its own keeps it: the real right-click opens it (and nothing of the page).
    func testARowsOwnMenuStillOpens() throws {
        final class Opened { var titles: [[String]] = [] }
        let opened = Opened()
        let observer = NotificationCenter.default.addObserver(forName: NSMenu.didBeginTrackingNotification, object: nil, queue: nil) { note in
            guard let menu = note.object as? NSMenu else { return }
            MainActor.assumeIsolated {
                opened.titles.append(menu.items.map(\.title))
                RunLoop.main.perform(inModes: [.eventTracking, .modalPanel, .default]) { menu.cancelTracking() }
            }
        }
        defer { NotificationCenter.default.removeObserver(observer) }
        let (click, hit) = try event(.rightMouseDown, at: card.keyedRow)
        hit.rightMouseDown(with: click)
        XCTAssertEqual(opened.titles.first?.first, "Rename…")
        XCTAssertEqual(page.asked, [])
        XCTAssertEqual(dismissals, 0)
    }
}
