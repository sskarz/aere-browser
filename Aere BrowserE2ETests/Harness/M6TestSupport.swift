@testable import Aere_Browser
import AppKit
import Foundation
import WebKit
import XCTest

/// M6 helpers: menu-button pickers, toggles, code fields and the overlay card in front.
extension AereE2ETestCase {
    /// Runs the item `itemIdentifier` of the menu a `ScribbleMenuButton` (`pickerIdentifier`) would pop up,
    /// exactly as choosing it does — without opening a real (modal) menu.
    func choose(_ itemIdentifier: String, inPicker pickerIdentifier: String, in window: NSWindow) throws {
        let button = try XCTUnwrap(driver.findView(identifier: pickerIdentifier, in: window), "Missing \(pickerIdentifier)")
        let picker = try XCTUnwrap(button.superview as? ScribbleMenuButton, "\(pickerIdentifier) is not a menu button")
        let menu = try XCTUnwrap(picker.menuProvider?(), "\(pickerIdentifier) has no menu")
        let item = try XCTUnwrap(menu.item(withIdentifier: itemIdentifier), "\(pickerIdentifier) has no \(itemIdentifier)")
        let owner = try XCTUnwrap(item.menu)
        owner.performActionForItem(at: owner.index(of: item))
    }

    /// The identifiers of a picker's menu items.
    func pickerItems(_ pickerIdentifier: String, in window: NSWindow) -> [String] {
        guard let picker = driver.findView(identifier: pickerIdentifier, in: window)?.superview as? ScribbleMenuButton,
              let menu = picker.menuProvider?() else { return [] }
        return menu.items.compactMap { $0.identifier?.rawValue }
    }

    func toggle(_ identifier: String, in window: NSWindow) throws -> ScribbleToggle {
        try XCTUnwrap(driver.findView(identifier: identifier, in: window) as? ScribbleToggle, "Missing toggle \(identifier)")
    }

    /// The warning banner's message, or nil while it is hidden.
    func bannerMessage(_ identifier: String, in window: NSWindow) -> String? {
        guard let banner = driver.findView(identifier: identifier, in: window) as? ScribbleBanner, !banner.isHidden else {
            return nil
        }
        return banner.message
    }

    /// Opens an app command through the Command Bar, typing `query` and pressing Return.
    func runCommand(_ query: String, in browser: BrowserWindowController) throws {
        browser.showCommandBar(.newTab)
        try typeInCommandBar(query)
        try commandBarCommand(#selector(NSResponder.insertNewline(_:)))
    }

    func mainWindow(of browser: BrowserWindowController) throws -> NSWindow {
        try XCTUnwrap(browser.window)
    }
}

extension TestDriver {
    /// A real mouse drag through `window.sendEvent` (window coordinates): down at `start`, `steps` drags along
    /// the straight line, up at `end`.
    func dragPath(from start: NSPoint, to end: NSPoint, steps: Int = 8, in window: NSWindow) {
        // Hit testing uses the current frames: lay out first so a just-shown view isn't hit-tested at stale geometry.
        window.layoutIfNeeded()
        let uptime = ProcessInfo.processInfo.systemUptime
        func send(_ type: NSEvent.EventType, _ point: NSPoint, _ offset: Double) {
            if let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: uptime + offset,
                                              windowNumber: window.windowNumber, context: nil, eventNumber: 1,
                                              clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1) {
                window.sendEvent(event)
            }
        }
        send(.leftMouseDown, start, 0)
        for step in 1...steps {
            let t = CGFloat(step) / CGFloat(steps)
            send(.leftMouseDragged, NSPoint(x: start.x + (end.x - start.x) * t, y: start.y + (end.y - start.y) * t),
                 0.01 * Double(step))
        }
        send(.leftMouseUp, end, 0.01 * Double(steps + 1))
    }

    /// A real click (down + up, no movement) through `window.sendEvent` (`clickCount` 2: the second of a double-click).
    func clickInWindow(at point: NSPoint, in window: NSWindow, clickCount: Int = 1, modifiers: NSEvent.ModifierFlags = []) {
        window.layoutIfNeeded()
        let uptime = ProcessInfo.processInfo.systemUptime
        for (type, offset) in [(NSEvent.EventType.leftMouseDown, 0.0), (.leftMouseUp, 0.05)] {
            if let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: modifiers, timestamp: uptime + offset,
                                              windowNumber: window.windowNumber, context: nil, eventNumber: 1,
                                              clickCount: clickCount, pressure: type == .leftMouseDown ? 1 : 0) {
                window.sendEvent(event)
            }
        }
    }
}
