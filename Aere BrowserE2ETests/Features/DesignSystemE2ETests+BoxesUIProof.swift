@testable import Aere_Browser
import AppKit
import Foundation
import XCTest

/// Window snapshots of the sidebar (selected tab, other tabs) and the Command Bar, for judging the Scribble box
/// outlines in the real UI. The label comes from `TEST_RUNNER_AERE_BOX_LABEL` ("before" / "after"); files are
/// `boxes-ui-<label>-<Light|Dark>-<sidebar|commandbar>.png` in the slot's snapshot folder.
@MainActor
extension DesignSystemE2ETests {
    func sidebarAndCommandBarSnapshots() async throws {
        let label = ProcessInfo.processInfo.environment["AERE_BOX_LABEL"] ?? "after"
        for mode in ["Light", "Dark"] {
            let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", mode])
            _ = try await openTabAndWait(fixtureURL("/page-a?title=Google"))
            _ = try await openTabAndWait(fixtureURL("/page-a?title=Sketchbook%202"))
            _ = try await openTabAndWait(fixtureURL("/page-a?title=Docs"))
            await saveComposedSnapshot(window: window, "boxes-ui-\(label)-\(mode)-sidebar")
            XCTAssertTrue(driver.sendKeyEquivalent(characters: "t", modifierFlags: .command, in: window))
            _ = await waitUntil { self.commandBarPanel() != nil }
            let panel = try XCTUnwrap(commandBarPanel())
            try typeInCommandBar("g")
            try await Task.sleep(for: .milliseconds(400))
            saveSnapshot(of: try XCTUnwrap(panel.contentView), "boxes-ui-\(label)-\(mode)-commandbar")
            try commandBarCommand(#selector(NSResponder.cancelOperation(_:)))
        }
    }
}
