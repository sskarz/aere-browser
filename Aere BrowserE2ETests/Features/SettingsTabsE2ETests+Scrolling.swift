@testable import Aere_Browser
import AppKit
import CoreGraphics
import XCTest

/// (#1406) The owner's report: "some of the settings [in the AI tab] literally cut off … I can't resize the settings
/// window … I can't see the whole thing in my display". The window used to take the page's full height with no scrolling and
/// no resizing.
///
/// User story: open Settings, press On-Device AI. The window stays on the screen; the page scrolls with the trackpad down to
/// its last switch. Drag the window's bottom edge up: it gets shorter and the page still scrolls; it can't get too small to
/// use, and it opens at the size it was left at.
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
        XCTAssertEqual(window.contentMinSize, AereSettingsTabsView.minimumSize, "Never too small to use")

        // The user drags the bottom edge up: a short window, the page keeps its own height and scrolls.
        var frame = window.frame
        frame.size.height = AereSettingsTabsView.minimumSize.height
        frame.origin.y = window.frame.maxY - frame.height
        window.setFrame(frame, display: true)
        view.layoutSubtreeIfNeeded()
        let scroller = try XCTUnwrap(view.currentPageScroller)
        let page = try XCTUnwrap(scroller.documentView as? AereSettingsPage)
        XCTAssertEqual(page.frame.height, page.pageHeight(forWidth: page.frame.width) ?? 0, accuracy: 0.5, "The page keeps its own height")
        XCTAssertLessThan(scroller.documentVisibleRect.height, page.frame.height, "Only part of the page shows")
        XCTAssertGreaterThanOrEqual(scroller.frame.minX, AereSettingsTabsView.sidebarWidth - 0.5, "Pages scroll right of the sidebar")

        // The last switch is below the visible part until the user scrolls down with the trackpad.
        let last = try XCTUnwrap((page as? AISettingsPageView)?.groups.last?.blocks.last as? SettingsRowView)
        let control = try XCTUnwrap(last.controls.first)
        let controlRect = page.convert(control.bounds, from: control)
        XCTAssertGreaterThan(controlRect.maxY, scroller.documentVisibleRect.maxY, "The last switch starts out of sight")
        for _ in 0..<20 {
            guard let cg = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: -200, wheel2: 0, wheel3: 0),
                  let event = NSEvent(cgEvent: cg) else { break }
            scroller.scrollWheel(with: event)
        }
        let reached = await waitUntil(timeout: 3) { scroller.documentVisibleRect.contains(controlRect) }
        XCTAssertTrue(reached, "Scrolling reaches the last switch (visible \(scroller.documentVisibleRect), switch \(controlRect))")

        // Another section keeps the window and shows from its top.
        XCTAssertTrue(driver.pressElement(identifier: "aere.settings.tab.general", in: window))
        view.finishTransition()
        view.layoutSubtreeIfNeeded()
        XCTAssertEqual(window.frame, frame)
        XCTAssertEqual(view.currentPageScroller?.documentVisibleRect.minY ?? -1, 0, accuracy: 0.5, "A page opens at its top")

        // The size it was dragged to is the size it opens at next time, unless the screen is smaller.
        controller.windowDidEndLiveResize(Notification(name: NSWindow.didEndLiveResizeNotification, object: window))
        XCTAssertEqual(AereSettingsTabsView.fittedSize(on: window.screen), frame.size)
        let next = AereSettingsWindowController(nonIntrusive: true)
        XCTAssertEqual(next.window?.frame.size, frame.size)
    }
}
