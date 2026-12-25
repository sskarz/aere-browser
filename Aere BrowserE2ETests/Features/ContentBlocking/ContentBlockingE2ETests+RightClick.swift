@testable import Aere_Browser
import AppKit
import Foundation
import WebKit
import XCTest

/// (2026-12-16, found by hand) A right-click on a card over the window, or beside it, opened the menu of the page behind
/// (Reload, Add Page to Sketchbook…): AppKit gives a right-click nothing has a menu for to the view beneath. The rules are in
/// `OverlayRightClickUnitTests`; here the real card, the real window's `sendEvent` and WebKit's own menu.
extension ContentBlockingE2ETests {
    func testRightAndControlClicksOnTheCardNeverOpenThePagesMenu() async throws {
        let window = launch()
        let browser = try browser
        let webView = try webView(of: try await openTabAndWait(fixtureURL("/page-a")))
        var opened = 0
        AereWebView.menuOpenedObserver = { menu in
            opened += 1
            RunLoop.main.perform(inModes: [.eventTracking, .modalPanel, .default]) { menu.cancelTracking() }
        }
        defer { AereWebView.menuOpenedObserver = nil }
        func click(_ down: NSEvent.EventType, _ up: NSEvent.EventType, at point: NSPoint, _ flags: NSEvent.ModifierFlags = []) {
            let uptime = ProcessInfo.processInfo.systemUptime
            for (type, offset) in [(down, 0.0), (up, 0.05)] {
                guard let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: flags, timestamp: uptime + offset,
                                                     windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1,
                                                     pressure: type == down ? 1 : 0) else { continue }
                window.sendEvent(event)
            }
        }
        func middle(of view: NSView) -> NSPoint { view.convert(NSPoint(x: view.bounds.midX, y: view.bounds.midY), to: nil) }

        // Every menu closes by itself: a filter list's row has its own (Use This List), and an open menu waits for a person.
        final class Menus { var titles: [[String]] = [] }
        let rowMenus = Menus()
        let tracking = NotificationCenter.default.addObserver(forName: NSMenu.didBeginTrackingNotification, object: nil, queue: nil) { note in
            guard let menu = note.object as? NSMenu else { return }
            MainActor.assumeIsolated {
                rowMenus.titles.append(menu.items.map(\.title))
                RunLoop.main.perform(inModes: [.eventTracking, .modalPanel, .default]) { menu.cancelTracking() }
            }
        }
        defer { NotificationCenter.default.removeObserver(tracking) }

        browser.showContentBlocking()
        window.contentView?.layoutSubtreeIfNeeded()
        let overlay = try XCTUnwrap(browser.rootView.overlay)
        let card = try XCTUnwrap(overlay.card as? ContentBlockingCard)
        let row = try XCTUnwrap(card.perListRows.first, "a built-in filter list")
        let rowPoint = row.convert(NSPoint(x: row.bounds.midX, y: row.bounds.midY), to: nil)
        // An empty part of the card: its top right corner, beside the title.
        let face = card.convert(NSPoint(x: card.faceRect.maxX - 12, y: card.faceRect.minY + 10), to: nil)
        for point in [rowPoint, face] {
            click(.rightMouseDown, .rightMouseUp, at: point)
            click(.leftMouseDown, .leftMouseUp, at: point, .control)
        }
        // The scrim: nothing either, and (owner) the card stays, with anything half typed in it.
        let scrim = overlay.convert(NSPoint(x: overlay.bounds.minX + 6, y: overlay.bounds.maxY - 6), to: nil)
        click(.rightMouseDown, .rightMouseUp, at: scrim)
        XCTAssertTrue(browser.rootView.overlay === overlay, "the card stays")

        // A row with a menu of its own keeps it: a profile's Rename… / Delete….
        rowMenus.titles = []
        browser.showProfilesManager()
        window.contentView?.layoutSubtreeIfNeeded()
        let profileRow = try XCTUnwrap(driver.findView(identifier: "aere.profileRow.Personal", in: window))
        click(.rightMouseDown, .rightMouseUp, at: middle(of: profileRow))
        NotificationCenter.default.removeObserver(tracking)
        XCTAssertEqual(rowMenus.titles.first?.first, "Rename…", "the row's own menu")
        browser.dismissOverlay()
        let closed = await waitUntil { browser.rootView.overlay == nil }
        XCTAssertTrue(closed)
        // Without the card the page's own menu opens: WebKit answers in order, so any menu asked for above has opened by then.
        click(.rightMouseDown, .rightMouseUp, at: middle(of: webView))
        let shown = await waitUntil(timeout: 10) { opened > 0 }
        XCTAssertTrue(shown, "the page's menu, once the card is gone")
        XCTAssertEqual(opened, 1, "only that one: none from the cards")
    }
}
