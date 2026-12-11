@testable import Aere_Browser
import AppKit
import Foundation
import XCTest

/// (Settings redesign 2026-12-11) Opt-in: renders the Settings window at 2x for docs/media/settings-redesign/. Each page is
/// shown at its full height (no scrolling) in a fresh session, Agents with a fake connector (nothing on this Mac is read).
///
///   TEST_RUNNER_AERE_SETTINGS_SHOTS=1 tools/e2e.sh -only-testing:"Aere BrowserE2ETests/SettingsTabsE2ETests/testSettingsRedesignScreenshots"
///
/// PNGs go to the slot's snapshot folder (`E2EPaths`) as settings-redesign-<name>.png.
extension SettingsTabsE2ETests {
    func testSettingsRedesignScreenshots() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["AERE_SETTINGS_SHOTS"] == "1",
                          "Opt-in: TEST_RUNNER_AERE_SETTINGS_SHOTS=1")
        relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        defer {
            AgentServices.shared.connectors = nil
            AereSettings.shared.defaults.removeObject(forKey: AgentsSettingsPageView.showAdvancedKey)
        }
        for tab in ["general", "privacy", "ai"] {
            try await shoot(tab: tab, name: tab == "ai" ? "on-device-ai" : tab)
        }
        let connector = FakeAgentConnector()
        connector.statuses = AgentConnectTarget.allCases.map {
            AgentConnectTargetStatus(target: $0, isInstalled: $0 != .antigravity, isConnected: $0 == .codex || $0 == .claudeCode)
        }
        AgentServices.shared.connectors = connector
        AereSettings.shared.setAgentsEnabled(true)
        try await shoot(tab: "agents", name: "ai-agents")
        try await shoot(tab: "agents", name: "ai-agents-advanced", advanced: true)
        try await shoot(tab: "agents", name: "ai-agents-dark", dark: true)
    }

    private func shoot(tab: String, name: String, advanced: Bool = false, dark: Bool = false) async throws {
        AereSettings.shared.setSelectedSettingsTab(tab)
        AereSettings.shared.defaults.set(advanced, forKey: AgentsSettingsPageView.showAdvancedKey)
        var view = AereSettingsTabsView(frame: NSRect(origin: .zero, size: AereSettingsTabsView.size(for: tab)))
        let window = NSWindow(contentRect: view.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.animationBehavior = .none
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        window.contentView = view
        window.orderBack(nil)
        defer { window.orderOut(nil); window.contentView = nil }
        view.layoutSubtreeIfNeeded()
        // Let the page load (Agents reads its fake connector), then grow the window to the page's laid-out height.
        try? await Task.sleep(nanoseconds: 700_000_000)
        view.layoutSubtreeIfNeeded()
        let height = AereSettingsTabsView.size(for: tab).height
        if abs(height - view.frame.height) > 1 {
            view = AereSettingsTabsView(frame: NSRect(origin: .zero, size: NSSize(width: AereSettingsTabsView.width, height: height)))
            window.setContentSize(view.frame.size)
            window.contentView = view
            view.layoutSubtreeIfNeeded()
            try? await Task.sleep(nanoseconds: 500_000_000)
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
        try data.write(to: Self.snapshotDirectory.appendingPathComponent("settings-redesign-\(name).png"))
    }
}
