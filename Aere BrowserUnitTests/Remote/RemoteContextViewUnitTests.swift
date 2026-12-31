@testable import Aere_Browser
import AereAgentKit
import AppKit
import XCTest

/// Tests for the unified remote Context tab (`RemoteContextView`), `RemoteProjectSettingsCard`,
/// and issue #523 regression safety (`RemoteGlyphIconView` / `SettingsRowView`).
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

    private func makeSettings() -> RemoteProjectSettings {
        RemoteProjectSettings(
            instructions: "Keep changes minimal.",
            most: 4_000,
            models: [
                RemoteOption(id: "coordinator.claude", name: "Coordinator", kind: "model", value: "opus",
                             choices: [RemoteOption.Choice(value: "", name: "Automatic"), RemoteOption.Choice(value: "opus", name: "Opus")]),
                RemoteOption(id: "thread.codex", name: "Threads", kind: "model", value: "",
                             choices: [RemoteOption.Choice(value: "", name: "Automatic"), RemoteOption.Choice(value: "gpt-5", name: "GPT-5")]),
                RemoteOption(id: "thread.opencode", name: "OpenCode threads", kind: "model", value: "",
                             choices: [RemoteOption.Choice(value: "", name: "Automatic")]),
            ],
            folders: [
                RemoteProjectSettings.Folder(path: "/Users/test/aere", name: "aere", line: "~/aere", ownCopy: true),
                RemoteProjectSettings.Folder(path: "/Users/test/missing", name: "missing", line: "~/missing", ownCopy: false, isMissing: true),
            ],
            parts: [
                RemoteProjectSettings.Part(id: "skill.one", kind: "skill", name: "Reader Skill", line: "Skill", picture: RemoteKitPicture(.skill)),
                RemoteProjectSettings.Part(id: "cmd.one", kind: "command", name: "Terminal Tool", line: "Command", isOn: false, picture: RemoteKitPicture(.command)),
                RemoteProjectSettings.Part(id: "helper.one", kind: "helper", name: "Helper Agent", line: "Helper", isProblem: true, picture: RemoteKitPicture(.helper)),
                RemoteProjectSettings.Part(id: "plug.one", kind: "tool", name: "Plug Tool", line: "Tool", picture: RemoteKitPicture(.plug)),
                RemoteProjectSettings.Part(id: "letter.one", kind: "tool", name: "Letter Tool", line: "Tool", picture: RemoteKitPicture(.letter)),
            ],
            allowed: [RemoteProjectSettings.Allowed(id: "edit", name: "Edit files")],
            agentItems: [
                RemoteProjectSettings.AgentItem(id: "agent.skill", group: .skill, name: "Shared Skill",
                                                picture: RemoteKitPicture(.skill), agents: ["claude", "codex"], without: ["codex"]),
            ],
            usesCustomModels: true,
            modelEfforts: [
                "coordinator.claude": RemoteOption(id: "coordinator.claude", name: "Effort", kind: "thought_level", value: "high",
                                                   choices: [RemoteOption.Choice(value: "", name: "Default"), RemoteOption.Choice(value: "high", name: "High")],
                                                   line: "opus"),
            ]
        )
    }

    // MARK: - Unified Context tab

    func testRemoteContextViewReusesSharedTilesInstructionsAndListRows() throws {
        let machineID = UUID()
        let projectID = UUID()
        let link = RemoteMachineLink(machine: RemoteMachine(id: machineID, name: "Mac mini", host: "mini.example"))
        let notes = RemoteNotes(isOn: true, groups: [], projects: [
            RemoteNotes.Group(id: projectID, notes: [
                RemoteNote(file: "rules.md", name: "Release Rules", line: "Check CI", by: "You", changed: Date(), isRule: true),
            ]),
        ])
        link.seedProjectSettingsForTesting(project: projectID, name: "Aere", settings: makeSettings(), isOn: true, notes: notes)

        let view = RemoteContextView(frame: NSRect(x: 0, y: 0, width: 520, height: 860))
        view.show(machine: machineID, project: projectID, link: link)
        view.layoutSubtreeIfNeeded()

        XCTAssertNil(view.statusLine)
        XCTAssertFalse(view.addButton.isHidden)
        XCTAssertFalse(view.settingsButton.isHidden)
        XCTAssertFalse(view.instructions.isHidden)
        XCTAssertEqual(view.instructions.text, "Keep changes minimal.")
        XCTAssertEqual(view.tiles.count, 5)
        XCTAssertEqual(view.agentTiles.count, 1)
        XCTAssertEqual(view.listRows.count, 3) // 2 folders + 1 note

        // Verify filter narrows tiles and rows accurately
        view.setFilter(.skills)
        XCTAssertEqual(view.tiles.count, 1)
        XCTAssertEqual(view.agentTiles.count, 1)
        XCTAssertTrue(view.listRows.isEmpty)
        XCTAssertTrue(view.instructions.isHidden)

        view.setFilter(.folders)
        XCTAssertTrue(view.tiles.isEmpty)
        XCTAssertTrue(view.agentTiles.isEmpty)
        XCTAssertEqual(view.listRows.count, 2)

        view.setFilter(.notes)
        XCTAssertEqual(view.listRows.count, 1)

        // Verify sort toggle
        view.setFilter(.everything)
        view.sort(by: .name)
        XCTAssertEqual(view.nameButton.title, "Name \u{2191}")

        // Verify Light & Dark rendering without crashing
        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            view.appearance = NSAppearance(named: appearance)
            view.layoutSubtreeIfNeeded()
            if let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
                view.cacheDisplay(in: view.bounds, to: rep)
            }
        }
    }

    func testRemoteContextViewHandlesDisconnectedAndOlderHosts() {
        let machineID = UUID()
        let projectID = UUID()

        // Disconnected with cached settings: content remains readable, mutations hidden
        let offlineLink = RemoteMachineLink(machine: RemoteMachine(id: machineID, name: "Mac mini", host: "mini.example"))
        offlineLink.seedProjectSettingsForTesting(project: projectID, name: "Aere", settings: makeSettings(), isOn: false)
        let view = RemoteContextView(frame: NSRect(x: 0, y: 0, width: 480, height: 700))
        view.show(machine: machineID, project: projectID, link: offlineLink)
        view.layoutSubtreeIfNeeded()
        XCTAssertTrue(view.addButton.isHidden, "Offline remote context hides + Add")
        XCTAssertFalse(view.instructions.isHidden, "Cached instructions stay readable offline")
        XCTAssertEqual(view.tiles.count, 5, "Cached tiles stay readable offline")
        XCTAssertEqual(view.listRows.count, 3, "Cached folders/notes stay readable offline")

        // Older host without macSharesAll: shows clean update message
        let oldLink = RemoteMachineLink(machine: RemoteMachine(id: UUID(), name: "Old Mac", host: "old.example"))
        view.show(machine: oldLink.id, project: UUID(), link: oldLink)
        view.layoutSubtreeIfNeeded()
        XCTAssertEqual(view.statusLine, "Update Aere on Old Mac to view and edit this project.")
        XCTAssertTrue(view.tiles.isEmpty)
        XCTAssertTrue(view.addButton.isHidden)

        // Online host with macSharesAll but no cached settings yet: shows loading status
        let loadingLink = RemoteMachineLink(machine: RemoteMachine(id: UUID(), name: "Studio", host: "studio.example"))
        loadingLink.seedProjectSettingsForTesting(project: projectID, name: "Aere", settings: makeSettings(), isOn: false)
        view.show(machine: loadingLink.id, project: UUID(), link: loadingLink)
        view.layoutSubtreeIfNeeded()
        XCTAssertEqual(view.statusLine, "Studio isn\u{2019}t reachable.")
    }

    func testRemoteContextFormattingCoversAgentItemsAndModels() {
        let partial = RemoteProjectSettings.AgentItem(id: "s1", group: .skill, name: "Docs",
                                                      picture: RemoteKitPicture(.skill), agents: ["claude", "codex"], without: ["codex"], isOn: true)
        XCTAssertEqual(RemoteContextFormatting.agentItemLine(partial), "Claude Code and Codex \u{00B7} Off here for Codex only")
        XCTAssertFalse(RemoteContextFormatting.isAgentItemGone(partial))

        let allOff = RemoteProjectSettings.AgentItem(id: "s2", group: .skill, name: "Docs",
                                                     picture: RemoteKitPicture(.skill), agents: ["claude"], without: ["claude"], isOn: false)
        XCTAssertTrue(RemoteContextFormatting.isAgentItemGone(allOff))

        let alwaysOn = RemoteProjectSettings.AgentItem(id: "s3", group: .skill, name: "Core",
                                                       picture: RemoteKitPicture(.skill), agents: ["antigravity"], isOn: nil)
        XCTAssertEqual(RemoteContextFormatting.agentItemLine(alwaysOn), "Antigravity \u{00B7} can\u{2019}t be turned off for one project")
        XCTAssertFalse(RemoteContextFormatting.isAgentItemGone(alwaysOn))

        let layout = RemoteContextFormatting.modelsLayout(from: makeSettings())
        XCTAssertTrue(layout.summary.isCustomized)
        XCTAssertEqual(layout.summary.title, "Custom for this project")
        XCTAssertEqual(layout.summary.detail, "Claude Code \u{00B7} Codex")
        XCTAssertEqual(layout.rows.count, 2)
        XCTAssertEqual(layout.rows.first?.effortTitle, "High")
        XCTAssertEqual(layout.extras.count, 1)

        var defaultSettings = makeSettings()
        defaultSettings.usesCustomModels = false
        let defaultLayout = RemoteContextFormatting.modelsLayout(from: defaultSettings)
        XCTAssertFalse(defaultLayout.summary.isCustomized)
        XCTAssertEqual(defaultLayout.summary.title, "Using AI Agents defaults")
    }

    // MARK: - Unified Project Settings card

    func testRemoteProjectSettingsCardRendersAllSectionsAndHonorsOfflineState() {
        let projectID = UUID()
        let link = RemoteMachineLink(machine: RemoteMachine(id: UUID(), name: "Mac mini", host: "mini.example"))
        let totals = RemoteUsage.TokenTotals(total: 12_400, input: 10_000, output: 2_400,
                                             byModel: [.init(agent: "claude", model: "opus", total: 12_400, input: 10_000, output: 2_400)])
        link.seedProjectSettingsForTesting(project: projectID, name: "Aere", settings: makeSettings(),
                                           isMuted: true, tokenTotals: totals, isOn: true)

        let card = RemoteProjectSettingsCard(project: projectID, link: link, section: .general)
        card.frame = NSRect(x: 0, y: 0, width: 880, height: 680)
        card.layoutSubtreeIfNeeded()

        XCTAssertEqual(card.tabButtons.count, ProjectSettingsCard.Section.allCases.count)
        XCTAssertFalse(card.notificationsSwitch.isOn)
        XCTAssertTrue(card.notificationsSwitch.isEnabled)
        XCTAssertEqual(card.instructions.maxLength, 4_000)
        XCTAssertEqual(card.modelsView.summary.title, "Custom for this project")
        XCTAssertEqual(card.modelsView.rows.count, 3)

        for section in ProjectSettingsCard.Section.allCases {
            card.select(section)
            card.layoutSubtreeIfNeeded()
            XCTAssertEqual(card.section, section)
        }

        // Offline: cached settings remain visible but read-only
        let offlineLink = RemoteMachineLink(machine: RemoteMachine(id: UUID(), name: "Mac mini", host: "mini.example"))
        offlineLink.seedProjectSettingsForTesting(project: projectID, name: "Aere", settings: makeSettings(), isOn: false)
        let offlineCard = RemoteProjectSettingsCard(project: projectID, link: offlineLink, section: .general)
        offlineCard.frame = NSRect(x: 0, y: 0, width: 880, height: 680)
        offlineCard.layoutSubtreeIfNeeded()
        XCTAssertFalse(offlineCard.notificationsSwitch.isEnabled)
        XCTAssertFalse(offlineCard.archiveButton.isEnabled)
        XCTAssertFalse(offlineCard.deleteButton.isEnabled)
        XCTAssertTrue(offlineCard.instructions.isReadOnly)
        offlineCard.select(.memory)
        XCTAssertTrue(offlineCard.newNoteButton.isHidden)
        offlineCard.select(.folders)
        XCTAssertTrue(offlineCard.addFolderButton.isHidden)
    }

    // MARK: - Issue #523 regressions

    func testRemoteGlyphIconViewReportsIntrinsicSizeAndDrawsSafelyAtTinyBounds() throws {
        for glyph: ScribbleGlyph in [.reader, .terminal, .agent, .plug] {
            let icon = RemoteGlyphIconView(glyph)
            XCTAssertEqual(icon.intrinsicContentSize, NSSize(width: 20, height: 20), glyph.rawValue)
            for size in [NSSize.zero, NSSize(width: 1, height: 1), NSSize(width: 2, height: 2), NSSize(width: 4, height: 4), NSSize(width: 20, height: 20)] {
                try render(icon, size: size)
            }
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
