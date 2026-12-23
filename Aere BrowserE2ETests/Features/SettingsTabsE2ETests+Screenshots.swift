@testable import Aere_Browser
import AppKit
import Foundation
import XCTest

/// (Settings redesign) Opt-in: every page of the Settings window at 2x, in light and dark, for
/// docs/pr-screenshots/settings-redesign/. Each is shown whole (no scrolling) in a fresh session, Agents with a fake connector
/// (nothing on this Mac is read).
///
///   TEST_RUNNER_AERE_SETTINGS_SHOTS=1 tools/e2e.sh -only-testing:"Aere BrowserE2ETests/SettingsTabsE2ETests/testSettingsRedesignScreenshots"
///
/// PNGs go to the slot's snapshot folder (`E2EPaths`) as settings-redesign-<page>-<light or dark>.png.
extension SettingsTabsE2ETests {
    func testSettingsRedesignScreenshots() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["AERE_SETTINGS_SHOTS"] == "1",
                          "Opt-in: TEST_RUNNER_AERE_SETTINGS_SHOTS=1")
        relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        defer { AgentServices.shared.connectors = nil }
        let connector = FakeAgentConnector()
        connector.statuses = AgentConnectTarget.allCases.map {
            AgentConnectTargetStatus(target: $0, isInstalled: $0 != .antigravity, isConnected: $0 == .codex || $0 == .claudeCode)
        }
        AgentServices.shared.connectors = connector
        AereSettings.shared.setAgentsEnabled(true)
        AereSettings.shared.defaults.set(true, forKey: AgentsSettingsPageView.showAdvancedKey)
        for page in AereSettingsTabsView.pages + AereSettingsTabsView.subpages {
            for dark in [false, true] { try await shoot(page.id, dark: dark) }
        }
    }

    private func shoot(_ page: String, dark: Bool) async throws {
        let view = AereSettingsTabsView(frame: NSRect(origin: .zero, size: AereSettingsTabsView.defaultSize))
        let window = NSWindow(contentRect: view.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.animationBehavior = .none
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        window.contentView = view
        window.orderBack(nil)
        defer { window.orderOut(nil); window.contentView = nil }
        view.select(page, animated: false)
        // Let the page load (Agents reads its fake connector), then make the window as tall as the page.
        try? await Task.sleep(nanoseconds: 700_000_000)
        view.layoutSubtreeIfNeeded()
        if let height = view.currentPage?.pageHeight(forWidth: view.scrollerFrame.width) {
            view.setFrameSize(NSSize(width: view.frame.width, height: max(view.frame.height, height + view.scrollerFrame.minY)))
            view.layoutSubtreeIfNeeded()
        }
        let bounds = view.bounds
        let rep = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(bounds.width * 2),
                                                 pixelsHigh: Int(bounds.height * 2), bitsPerSample: 8, samplesPerPixel: 4,
                                                 hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                                 bytesPerRow: 0, bitsPerPixel: 0))
        rep.size = bounds.size
        view.displayIfNeeded()
        view.cacheDisplay(in: bounds, to: rep)
        let data = try XCTUnwrap(rep.representation(using: .png, properties: [:]))
        try FileManager.default.createDirectory(at: Self.snapshotDirectory, withIntermediateDirectories: true)
        try data.write(to: Self.snapshotDirectory.appendingPathComponent("settings-redesign-\(page)-\(dark ? "dark" : "light").png"))
    }
}
