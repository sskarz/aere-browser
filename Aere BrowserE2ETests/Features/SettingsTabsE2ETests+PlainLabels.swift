@testable import Aere_Browser
import AppKit
import Foundation
import XCTest

/// (Polish 2026-12-13) Plain labels instead of jargon. Story: in Settings ▸ Privacy I read "Use extra ad and tracker
/// lists" with one plain line under it (the lists' names only there); in Settings ▸ Websites & Extensions "Show a developer bar on
/// sites running on this Mac" with a line saying what it shows, not "Developer mode for local pages". Each label is
/// whole (not cut off) in Light and Dark.
@MainActor
extension SettingsTabsE2ETests {
    private func fields(in view: NSView) -> [NSTextField] {
        view.subviews.flatMap { ($0 as? NSTextField).map { [$0] } ?? [] } + view.subviews.flatMap(fields(in:))
    }

    func testPrivacyAndWebsitesPagesUsePlainLabels() async throws {
        for style in ["Light", "Dark"] {
            relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", style])
            let controller = AereAppController.shared.showSettings()
            let window = try XCTUnwrap(controller.window)
            defer { window.orderOut(nil) }

            try scenario("\(style): Privacy says what the extra lists do") {
                XCTAssertTrue(driver.pressElement(identifier: "aere.settings.tab.privacy", in: window))
                controller.tabsView.finishTransition()
                window.layoutIfNeeded()
                let toggle = try XCTUnwrap(driver.findView(identifier: "aere.settings.filterListsToggle", in: window))
                XCTAssertEqual(toggle.accessibilityLabel(), "Use extra ad and tracker lists")
                let note = try XCTUnwrap(driver.findView(identifier: "aere.settings.filterListsNote", in: window) as? NSTextField)
                XCTAssertTrue(note.stringValue.hasPrefix("Blocks more ads and trackers"), note.stringValue)
                XCTAssertGreaterThanOrEqual(note.frame.height + 0.5, note.sizeThatFits(NSSize(width: note.frame.width, height: 1000)).height, "the note isn't cut off")
                let row = try XCTUnwrap(note.superview as? SettingsRowView)
                XCTAssertTrue(toggle.superview === row, "the note is in its switch's row")
                XCTAssertGreaterThanOrEqual(note.frame.minY, row.label.frame.maxY - 0.5, "the note is under the label")
                let page = try XCTUnwrap(driver.findView(identifier: "aere.settings.page.privacy", in: window))
                let labels = fields(in: page).map(\.stringValue)
                XCTAssertTrue(labels.contains("Use extra ad and tracker lists"), "\(labels)")
                XCTAssertFalse(labels.contains { $0.contains("EasyList") && !$0.hasPrefix("Blocks more") },
                               "the list names appear only in the detail line: \(labels)")
                saveSnapshot(window: window, "polish-settings-privacy-\(style.lowercased())")
            }

            try scenario("\(style): Websites & Extensions describes the developer bar in plain words") {
                XCTAssertTrue(driver.pressElement(identifier: "aere.settings.tab.websites", in: window))
                controller.tabsView.finishTransition()
                window.layoutIfNeeded()
                let toggle = try XCTUnwrap(driver.findView(identifier: "aere.settings.devModeToggle", in: window))
                XCTAssertEqual(toggle.accessibilityLabel(), "Show a developer bar on sites running on this Mac")
                let note = try XCTUnwrap(driver.findView(identifier: "aere.settings.devModeNote", in: window) as? NSTextField)
                XCTAssertTrue(note.stringValue.contains("localhost"), note.stringValue)
                XCTAssertGreaterThanOrEqual(note.frame.height + 0.5, note.sizeThatFits(NSSize(width: note.frame.width, height: 1000)).height, "the note isn't cut off")
                let page = try XCTUnwrap(driver.findView(identifier: "aere.settings.page.websites", in: window))
                XCTAssertFalse(fields(in: page).contains { $0.stringValue.contains("Developer mode") })
                saveSnapshot(window: window, "polish-settings-websites-\(style.lowercased())")
            }
        }

        scenario("onboarding and the Content Blocking card use the same words") {
            let panel = OnboardingCustomizePanel(frame: NSRect(x: 0, y: 0, width: 900, height: 700))
            XCTAssertEqual(panel.filterListsToggle.accessibilityLabel(), "Also use extra ad and tracker lists")
            XCTAssertFalse(fields(in: panel).contains { $0.stringValue.contains("EasyList") })
        }
    }
}
