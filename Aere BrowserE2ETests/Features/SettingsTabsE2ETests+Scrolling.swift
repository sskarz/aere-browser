@testable import Aere_Browser
import AppKit
import CoreGraphics
import XCTest

/// (#1406) The owner's report: "some of the settings [in the AI tab] literally cut off … I can't resize the settings
/// window … I can't see the whole thing in my display". The AI page (13 feature switches with notes) is taller than a
/// laptop screen; the window used to take the page's full height with no scrolling and no resizing.
///
/// User story: open Settings, press the AI tab. The window stays on the screen; the page scrolls with the trackpad down
/// to its last control ("Ask AI with"). Drag the window's bottom edge up: it gets shorter and the page still scrolls;
/// it can't be made wider, or taller than the page.
extension SettingsTabsE2ETests {
    func testATallPageFitsTheScreenScrollsAndTheWindowResizesInHeight() async throws {
        relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let controller = AereAppController.shared.showSettings()
        let window = try XCTUnwrap(controller.window)
        let view = controller.tabsView
        defer { window.orderOut(nil) }
        let visible = try XCTUnwrap((window.screen ?? NSScreen.main)?.visibleFrame)
        window.setFrameTopLeftPoint(NSPoint(x: visible.minX + 40, y: visible.maxY - AereSettingsTabsView.screenMargin))

        XCTAssertTrue(driver.pressElement(identifier: "aere.settings.tab.ai", in: window))
        view.finishTransition()
        view.layoutSubtreeIfNeeded()
        // (#1407) The AI page, in groups of two tiles per row, fits a 14-inch MacBook Pro's default display
        // (1,117 pt tall, 1,084 pt below the menu bar) without scrolling.
        XCTAssertLessThanOrEqual(AereSettingsTabsView.size(for: "ai").height + 28 + 2 * AereSettingsTabsView.screenMargin, 1084,
                                 "AI page height \(AereSettingsTabsView.size(for: "ai").height)")
        print("SETTINGS-AI-HEIGHT \(AereSettingsTabsView.size(for: "ai").height)")
        saveSnapshot(window: window, "settings-ai-light")
        window.appearance = NSAppearance(named: .darkAqua)
        view.layoutSubtreeIfNeeded()
        saveSnapshot(window: window, "settings-ai-dark")
        window.appearance = nil

        // The window is on the screen, whatever the page's height.
        XCTAssertLessThanOrEqual(window.frame.height, visible.height + 0.5, "Never taller than the screen")
        XCTAssertGreaterThanOrEqual(window.frame.minY, visible.minY - 0.5, "Bottom edge on the screen")
        XCTAssertLessThanOrEqual(window.frame.maxY, visible.maxY + 0.5, "Top edge on the screen")
        XCTAssertTrue(window.styleMask.contains(.resizable))
        XCTAssertEqual(window.contentMinSize.width, AereSettingsTabsView.width, accuracy: 0.5, "Width is fixed")
        XCTAssertEqual(window.contentMaxSize.width, AereSettingsTabsView.width, accuracy: 0.5, "Width is fixed")
        XCTAssertEqual(window.contentMaxSize.height, AereSettingsTabsView.size(for: "ai").height, accuracy: 0.5,
                       "No taller than the page")

        // The user drags the bottom edge up: a short window, the page keeps its own height and scrolls.
        let short = AereSettingsTabsView.minimumContentHeight + 120
        var frame = window.frameRect(forContentRect: NSRect(origin: .zero, size: NSSize(width: AereSettingsTabsView.width, height: short)))
        frame.origin = NSPoint(x: window.frame.minX, y: window.frame.maxY - frame.height)
        window.setFrame(frame, display: true)
        view.layoutSubtreeIfNeeded()
        let scroller = try XCTUnwrap(view.currentPageScroller)
        let page = try XCTUnwrap(scroller.documentView)
        XCTAssertEqual(page.frame.height, AereSettingsTabsView.size(for: "ai").height - AereSettingsTabsView.stripHeight, accuracy: 0.5,
                       "The page keeps its own height")
        XCTAssertLessThan(scroller.documentVisibleRect.height, page.frame.height, "Only part of the page shows")
        XCTAssertGreaterThanOrEqual(scroller.frame.minY, AereSettingsTabsView.stripHeight - 0.5, "Pages scroll below the tab strip")

        // The last control is below the visible part until the user scrolls down with the trackpad.
        let picker = try XCTUnwrap(driver.findView(identifier: "aere.settings.ai.askProvider", in: window))
        let pickerRect = page.convert(picker.bounds, from: picker)
        XCTAssertGreaterThan(pickerRect.maxY, scroller.documentVisibleRect.maxY, "\"Ask AI with\" starts out of sight")
        for _ in 0..<20 {
            guard let cg = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: -200, wheel2: 0, wheel3: 0),
                  let event = NSEvent(cgEvent: cg) else { break }
            scroller.scrollWheel(with: event)
        }
        let reached = await waitUntil(timeout: 3) { scroller.documentVisibleRect.contains(pickerRect) }
        XCTAssertTrue(reached, "Scrolling reaches \"Ask AI with\" (visible \(scroller.documentVisibleRect), picker \(pickerRect))")

        // Switching tabs fits the window to the new page and shows it from its top.
        XCTAssertTrue(driver.pressElement(identifier: "aere.settings.tab.general", in: window))
        view.finishTransition()
        view.layoutSubtreeIfNeeded()
        XCTAssertEqual(window.contentRect(forFrameRect: window.frame).height, view.fittedSize(for: "general").height, accuracy: 0.5)
        XCTAssertEqual(view.currentPageScroller?.documentVisibleRect.minY ?? -1, 0, accuracy: 0.5, "A page opens at its top")
    }
}
