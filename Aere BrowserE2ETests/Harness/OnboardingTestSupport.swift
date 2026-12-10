@testable import Aere_Browser
import AppKit
import Foundation
import XCTest

/// (M8) Helpers for driving the onboarding window.
extension AereE2ETestCase {
    var onboarding: OnboardingWindowController? { AereAppController.shared.onboarding }

    /// Relaunches into onboarding (Light appearance, manual clock unless `liveClock`) and returns its controller.
    @discardableResult
    func launchOnboarding(storageID: UUID? = nil, scene: String? = nil, liveClock: Bool = false,
                          extraArguments: [String] = [], environment: [String: String] = [:]) throws -> OnboardingWindowController {
        var arguments = ["--show-onboarding", "-AppleInterfaceStyle", "Light"]
        if !liveClock { arguments.append("--onboarding-manual-clock") }
        if let scene { arguments.append("--onboarding-scene=\(scene)") }
        arguments += extraArguments
        relaunchSession(storageID: storageID, arguments: arguments, environment: environment)
        let controller = try XCTUnwrap(onboarding, "Onboarding did not open")
        XCTAssertNotNil(driver.window(identifier: "aere.onboardingWindow"))
        return controller
    }

    func onboardingWindow(_ controller: OnboardingWindowController) throws -> NSWindow {
        try XCTUnwrap(controller.window)
    }

    /// Lets the current scene finish animating (manual clock).
    func settle(_ controller: OnboardingWindowController, extra: TimeInterval = 0.6) {
        controller.advance(by: OnboardingTimeline.wipeDuration + controller.timeline.scene.introDuration + extra)
        controller.window?.layoutIfNeeded()
    }

    /// Runs the closing flourish to the end and waits for the browser window.
    func completeExit(_ controller: OnboardingWindowController) async throws -> BrowserWindowController {
        controller.advance(by: OnboardingTimeline.exitDuration + 0.1)
        let opened = await waitUntilAsync(timeout: 5) { self.driver.mainWindow() != nil }
        XCTAssertTrue(opened, "The browser window did not open after onboarding")
        XCTAssertNil(onboarding)
        return try XCTUnwrap(AereAppController.shared.browserControllers.last)
    }

    func press(_ identifier: String, in window: NSWindow) {
        window.layoutIfNeeded()
        XCTAssertTrue(driver.pressElement(identifier: identifier, in: window), "Could not press \(identifier)")
    }

    /// Sends a key-down through the window (as the keyboard would).
    func sendKey(_ keyCode: UInt16, characters: String, modifiers: NSEvent.ModifierFlags = [], to window: NSWindow) {
        driver.sendKeyEquivalent(characters: characters, modifierFlags: modifiers, keyCode: keyCode, in: window)
    }

    /// Waits for the import to finish; returns the status line.
    func waitForImport(_ controller: OnboardingWindowController, timeout: TimeInterval = 10) async -> String {
        _ = await waitUntilAsync(timeout: timeout) {
            controller.tick()
            return !controller.isImporting
        }
        controller.window?.layoutIfNeeded()
        return (controller.importPanel.status.accessibilityValue() as? String) ?? ""
    }

    func waitForDetection(_ controller: OnboardingWindowController) async -> [DetectedBrowser] {
        _ = await waitUntilAsync(timeout: 5) { controller.detectedBrowsers != nil }
        controller.window?.layoutIfNeeded()
        return controller.detectedBrowsers ?? []
    }

    /// Pinned items (recursively) of `space`, by title.
    func pinnedTitles(in space: Space, parent: UUID? = nil) -> [String] {
        let workspace = AereAppController.shared.workspace!
        return workspace.items.values
            .filter { $0.spaceID == space.id && $0.section == .pinned && $0.parentID == parent }
            .sorted { $0.sortOrder < $1.sortOrder }
            .map(\.title)
    }

    func pinnedFolder(_ title: String, in space: Space) -> SidebarItem? {
        AereAppController.shared.workspace?.items.values.first {
            $0.spaceID == space.id && $0.section == .pinned && $0.kind == .folder && $0.title == title
        }
    }

    /// Counts pixels of `bitmap` close to `color` (sRGB).
    func countPixels(in bitmap: NSBitmapImageRep, near color: NSColor, tolerance: CGFloat = 0.08, step: Int = 2) -> Int {
        guard let target = color.usingColorSpace(.sRGB) else { return 0 }
        var count = 0
        for y in stride(from: 0, to: bitmap.pixelsHigh, by: step) {
            for x in stride(from: 0, to: bitmap.pixelsWide, by: step) {
                guard let c = driver.srgbColor(in: bitmap, x: x, y: y) else { continue }
                if abs(c.redComponent - target.redComponent) < tolerance,
                   abs(c.greenComponent - target.greenComponent) < tolerance,
                   abs(c.blueComponent - target.blueComponent) < tolerance { count += 1 }
            }
        }
        return count
    }
}
