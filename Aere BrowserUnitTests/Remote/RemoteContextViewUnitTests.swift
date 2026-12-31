@testable import Aere_Browser
import AereAgentKit
import AppKit
import XCTest

/// Regression tests for issue #523: RemoteContextView's leading glyph icons collapsed to invalid bounds when
/// SettingsRowView read their default `noIntrinsicMetric` (-1 × -1) intrinsic size, trapping in ScribblePen.
@MainActor
final class RemoteContextViewUnitTests: AereUnitTestCase {
    private func render(_ view: NSView, size: NSSize) throws {
        view.frame = NSRect(origin: .zero, size: size)
        view.layoutSubtreeIfNeeded()
        let rep = try XCTUnwrap(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: max(1, Int(ceil(size.width))), pixelsHigh: max(1, Int(ceil(size.height))),
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ))
        let ctx = try XCTUnwrap(NSGraphicsContext(bitmapImageRep: rep))
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = ctx
        view.draw(view.bounds)
    }

    private func collectGlyphIcons(in view: NSView) -> [RemoteGlyphIconView] {
        var found: [RemoteGlyphIconView] = []
        if let icon = view as? RemoteGlyphIconView { found.append(icon) }
        for child in view.subviews { found.append(contentsOf: collectGlyphIcons(in: child)) }
        return found
    }

    private func collectKitTiles(in view: NSView) -> [RemoteKitTileView] {
        var found: [RemoteKitTileView] = []
        if let tile = view as? RemoteKitTileView { found.append(tile) }
        for child in view.subviews { found.append(contentsOf: collectKitTiles(in: child)) }
        return found
    }

    func testRemoteGlyphIconViewReportsIntrinsicSizeAndDrawsSafelyAtTinyBounds() throws {
        for glyph: ScribbleGlyph in [.reader, .terminal, .agent, .plug] {
            let icon = RemoteGlyphIconView(glyph)
            XCTAssertEqual(icon.intrinsicContentSize, NSSize(width: 20, height: 20), glyph.rawValue)
            for size in [NSSize.zero, NSSize(width: 1, height: 1), NSSize(width: 2, height: 2), NSSize(width: 4, height: 4), NSSize(width: 20, height: 20)] {
                try render(icon, size: size)
            }
        }
    }

    func testRemoteContextViewLaysOutAndDrawsGlyphIconsAtProperSize() throws {
        let machineID = UUID()
        let projectID = UUID()
        let link = RemoteMachineLink(machine: RemoteMachine(id: machineID, name: "Mac mini", host: "mini.example"))
        let settings = RemoteProjectSettings(
            instructions: "Keep changes minimal.",
            most: 4_000,
            models: [],
            folders: [RemoteProjectSettings.Folder(path: "/Users/test/aere", name: "aere", line: "~/aere", ownCopy: true)],
            parts: [
                RemoteProjectSettings.Part(id: "skill.one", kind: "skill", name: "Reader Skill", line: "Skill", picture: RemoteKitPicture(.skill)),
                RemoteProjectSettings.Part(id: "cmd.one", kind: "command", name: "Terminal Tool", line: "Command", picture: RemoteKitPicture(.command)),
                RemoteProjectSettings.Part(id: "helper.one", kind: "helper", name: "Helper Agent", line: "Helper", picture: RemoteKitPicture(.helper)),
                RemoteProjectSettings.Part(id: "plug.one", kind: "tool", name: "Plug Tool", line: "Tool", picture: RemoteKitPicture(.plug)),
                RemoteProjectSettings.Part(id: "letter.one", kind: "tool", name: "Letter Tool", line: "Tool", picture: RemoteKitPicture(.letter)),
            ],
            allowed: [],
            agentItems: [
                RemoteProjectSettings.AgentItem(id: "agent.skill", group: .skill, name: "Shared Skill", picture: RemoteKitPicture(.skill), agents: ["claude"]),
            ]
        )
        link.seedProjectSettingsForTesting(project: projectID, name: "Aere", settings: settings)

        let view = RemoteContextView(frame: NSRect(x: 0, y: 0, width: 560, height: 800))
        view.show(machine: machineID, project: projectID, link: link)
        view.layoutSubtreeIfNeeded()

        let icons = collectGlyphIcons(in: view)
        XCTAssertEqual(icons.count, 5, "Expected 4 glyph part icons + 1 agent item glyph icon")
        for icon in icons {
            XCTAssertEqual(icon.frame.size, NSSize(width: 20, height: 20))
            XCTAssertFalse(icon.bounds.insetBy(dx: 2, dy: 2).isNull)
            try render(icon, size: icon.frame.size)
        }

        let tiles = collectKitTiles(in: view)
        XCTAssertEqual(tiles.count, 1, "Expected .letter part to render as a monogram tile")
        for tile in tiles {
            XCTAssertEqual(tile.frame.size, NSSize(width: 22, height: 22))
            try render(tile, size: tile.frame.size)
        }

        // Also render the entire context view subtree via bitmap cache without crashing.
        XCTAssertNotNil(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        if let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
            view.cacheDisplay(in: view.bounds, to: rep)
        }
    }

    func testSettingsRowViewClampsNoIntrinsicMetricLeadingView() {
        let plainLeading = NSView(frame: NSRect(x: 0, y: 0, width: 20, height: 20))
        let row = SettingsRowView(rowID: "test.row", label: "Test", leading: plainLeading)
        row.frame = NSRect(x: 0, y: 0, width: 400, height: row.height(forWidth: 400))
        row.layoutSubtreeIfNeeded()
        XCTAssertEqual(plainLeading.frame.size, NSSize(width: 20, height: 20))

        let zeroLeading = NSView(frame: .zero)
        let zeroRow = SettingsRowView(rowID: "test.zero", label: "Zero", leading: zeroLeading)
        zeroRow.frame = NSRect(x: 0, y: 0, width: 400, height: zeroRow.height(forWidth: 400))
        zeroRow.layoutSubtreeIfNeeded()
        XCTAssertEqual(zeroLeading.frame.size, .zero)
    }
}
