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
        XCTAssertEqual(view.listRows.count, 2, "Cached folders stay readable offline")

        // Older host without macSharesAll: shows clean update message
        let oldLink = RemoteMachineLink(machine: RemoteMachine(id: UUID(), name: "Old Mac", host: "old.example"))
        view.show(machine: oldLink.id, project: UUID(), link: oldLink)
        view.layoutSubtreeIfNeeded()
        XCTAssertEqual(view.statusLine, "Update Aere on Old Mac to view and edit this project.")
        XCTAssertTrue(view.tiles.isEmpty)
        XCTAssertTrue(view.addButton.isHidden)

        // Online host with macSharesAll and no cached settings yet: shows loading status
        let loadingLink = RemoteMachineLink(machine: RemoteMachine(id: UUID(), name: "Studio", host: "studio.example"))
        loadingLink.seedProjectSettingsForTesting(project: projectID, name: "Aere", settings: makeSettings(), isOn: true)
        view.show(machine: loadingLink.id, project: UUID(), link: loadingLink)
        view.layoutSubtreeIfNeeded()
        XCTAssertEqual(view.statusLine, "Loading project settings\u{2026}")

        // Offline host with macSharesAll and no cached settings yet: shows unreachable status
        let unreachableLink = RemoteMachineLink(machine: RemoteMachine(id: UUID(), name: "Studio", host: "studio.example"))
        unreachableLink.seedProjectSettingsForTesting(project: projectID, name: "Aere", settings: makeSettings(), isOn: false)
        view.show(machine: unreachableLink.id, project: UUID(), link: unreachableLink)
        view.layoutSubtreeIfNeeded()
        XCTAssertEqual(view.statusLine, "Studio isn\u{2019}t reachable.")
    }

    func testStaleSettingsReplyIgnoredAcrossSameUUIDMachineAndProjectSwitches() {
        let sharedProjectID = UUID()
        let linkA = RemoteMachineLink(machine: RemoteMachine(id: UUID(), name: "Mac A", host: "a.example"))
        let linkB = RemoteMachineLink(machine: RemoteMachine(id: UUID(), name: "Mac B", host: "b.example"))
        var pendingA: ((RemoteProjectSettings?) -> Void)?
        var pendingB: ((RemoteProjectSettings?) -> Void)?
        linkA.testSettingsFetcher = { _, done in pendingA = done }
        linkB.testSettingsFetcher = { _, done in pendingB = done }
        linkA.setStateForTesting(isOn: true, macSharesAll: true)
        linkB.setStateForTesting(isOn: true, macSharesAll: true)

        let view = RemoteContextView(frame: NSRect(x: 0, y: 0, width: 480, height: 700))
        view.show(machine: linkA.id, project: sharedProjectID, link: linkA)
        XCTAssertNotNil(pendingA)

        // Switch to another machine that happens to have the same project UUID before A answers.
        view.show(machine: linkB.id, project: sharedProjectID, link: linkB)
        XCTAssertNotNil(pendingB)

        let staleSettings = RemoteProjectSettings(instructions: "From Mac A", most: 4_000, models: [])
        let freshSettings = RemoteProjectSettings(instructions: "From Mac B", most: 4_000, models: [])
        pendingA?(staleSettings)
        XCTAssertEqual(view.instructions.text, "", "Late reply from Mac A must not overwrite Mac B")
        XCTAssertEqual(view.statusLine, "Loading project settings\u{2026}")
        XCTAssertTrue(view.instructions.isHiddenOrHasHiddenAncestor)

        pendingB?(freshSettings)
        XCTAssertEqual(view.instructions.text, "From Mac B")
        XCTAssertNil(view.statusLine)
        XCTAssertFalse(view.instructions.isHidden)
    }

    func testOfflineContextFollowsNotesAndRefreshesOnReconnect() {
        let projectID = UUID()
        let link = RemoteMachineLink(machine: RemoteMachine(id: UUID(), name: "Mac mini", host: "mini.example"))
        link.seedProjectSettingsForTesting(project: projectID, name: "Aere", settings: makeSettings(), isOn: false, macSharesAll: false)
        var fetchCount = 0
        link.testSettingsFetcher = { _, done in
            fetchCount += 1
            done(RemoteProjectSettings(instructions: "Updated after reconnect", most: 4_000, models: []))
        }

        let view = RemoteContextView(frame: NSRect(x: 0, y: 0, width: 480, height: 700))
        view.show(machine: link.id, project: projectID, link: link)
        XCTAssertEqual(link.testFollowsNotesCount, 1, "Context registers note follow interest even while offline")
        XCTAssertEqual(fetchCount, 0)

        // Reconnect and upgrade capability -> automatic settings fetch fires.
        link.setStateForTesting(isOn: true, macSharesAll: true)
        XCTAssertEqual(fetchCount, 1)
        XCTAssertEqual(view.instructions.text, "Updated after reconnect")
    }

    func testPartialThreadOnlyModelPayloadBindsToThreadRole() {
        let projectID = UUID()
        let threadOnly = RemoteProjectSettings(
            instructions: "",
            most: 4_000,
            models: [
                RemoteOption(id: "thread.codex", name: "Threads", kind: "model", value: "gpt-5",
                             choices: [RemoteOption.Choice(value: "", name: "Automatic"), RemoteOption.Choice(value: "gpt-5", name: "GPT-5")]),
            ],
            usesCustomModels: true,
            modelEfforts: [
                "thread.codex": RemoteOption(id: "thread.codex", name: "Effort", kind: "thought_level", value: "high",
                                             choices: [RemoteOption.Choice(value: "", name: "Default"), RemoteOption.Choice(value: "high", name: "High")],
                                             line: "gpt-5"),
            ]
        )
        let link = RemoteMachineLink(machine: RemoteMachine(id: UUID(), name: "Mac mini", host: "mini.example"))
        link.seedProjectSettingsForTesting(project: projectID, name: "Aere", settings: threadOnly, isOn: true)

        let card = RemoteProjectSettingsCard(project: projectID, link: link, section: .general)
        card.frame = NSRect(x: 0, y: 0, width: 880, height: 680)
        card.layoutSubtreeIfNeeded()

        XCTAssertEqual(card.modelsView.rows.count, 2, "Only summary + Threads row should appear when Coordinator is absent")
        XCTAssertEqual(card.modelsView.buttons[0].title, "", "Coordinator slot stays empty and hidden")
        XCTAssertFalse(card.modelsView.buttons[0].isEnabled)
        XCTAssertEqual(card.modelsView.buttons[1].title, "GPT-5")
        XCTAssertTrue(card.modelsView.buttons[1].isEnabled)
        XCTAssertEqual(card.modelsView.effortButtons[1].title, "High")
        XCTAssertFalse(card.modelsView.effortButtons[1].isHidden)
    }

    func testSettingsParityReadOnlyAffordancesAndBackingRowLifetime() {
        let projectID = UUID()
        let link = RemoteMachineLink(machine: RemoteMachine(id: UUID(), name: "Mac mini", host: "mini.example"))
        var withoutFolders = makeSettings()
        withoutFolders.folders = nil
        link.seedProjectSettingsForTesting(project: projectID, name: "Aere", settings: withoutFolders, isOn: true)

        let view = RemoteContextView(frame: NSRect(x: 0, y: 0, width: 480, height: 700))
        view.show(machine: link.id, project: projectID, link: link)
        let addTitles = view.addMenu().items.map(\.title)
        XCTAssertFalse(addTitles.contains("Folder\u{2026}"), "Add Folder is hidden when optional folders payload is absent")

        // Online list row retains backing row across rebuilds and exposes Options button.
        link.seedProjectSettingsForTesting(project: projectID, name: "Aere", settings: makeSettings(), isOn: true)
        view.show(machine: link.id, project: projectID, link: link)
        let firstRow = view.listRows.first
        XCTAssertNotNil(firstRow)
        XCTAssertEqual(view.testBackingRowCount, 2)
        XCTAssertFalse(firstRow?.moreButton.isHidden ?? true)
        XCTAssertNotNil(firstRow?.itemMenu?().build(), "Backing row menu stays alive after rebuild")

        // Offline list rows hide empty Options button.
        link.setStateForTesting(isOn: false)
        view.show(machine: link.id, project: projectID, link: link)
        XCTAssertTrue(view.listRows.allSatisfy(\.moreButton.isHidden), "Read-only rows hide empty Options buttons")

        // Settings card hides explaining subtitle, disables unwired icon button, and invalidates cleanly.
        let card = RemoteProjectSettingsCard(project: projectID, link: link, section: .general)
        var didCancel = false
        card.onCancel = { didCancel = true }
        XCTAssertEqual(card.nameBlock.aboutLabel.stringValue, "")
        XCTAssertFalse(card.nameBlock.iconButton.isEnabled)
        card.invalidate()
        XCTAssertTrue(didCancel)
        XCTAssertTrue(card.addFolderButton.isHidden)

        // Switching to an older host clears backing rows.
        let oldLink = RemoteMachineLink(machine: RemoteMachine(id: UUID(), name: "Old Mac", host: "old.example"))
        view.show(machine: oldLink.id, project: UUID(), link: oldLink)
        XCTAssertTrue(view.listRows.isEmpty)
        XCTAssertEqual(view.testBackingRowCount, 0)
    }

    func testDeferredInstructionsDeleteAndSettingsCardInvalidation() {
        let projectA = UUID()
        let projectB = UUID()
        let machineID = UUID()
        let link1 = RemoteMachineLink(machine: RemoteMachine(id: machineID, name: "Mac mini", host: "mini.example"))
        let link2 = RemoteMachineLink(machine: RemoteMachine(id: machineID, name: "Mac mini", host: "mini.example"))
        var dispatched: [RemoteRequest] = []
        link1.testPressHandler = { req, done in dispatched.append(req); done(nil) }
        link2.testPressHandler = { req, done in dispatched.append(req); done(nil) }
        link1.seedProjectSettingsForTesting(project: projectA, name: "Project A",
                                            settings: RemoteProjectSettings(instructions: "Alpha", most: 4_000, models: []), isOn: true)
        link2.seedProjectSettingsForTesting(project: projectA, name: "Project A",
                                            settings: RemoteProjectSettings(instructions: "Beta", most: 4_000, models: []), isOn: true)

        let view = RemoteContextView(frame: NSRect(x: 0, y: 0, width: 480, height: 700))
        view.show(machine: machineID, project: projectA, link: link1)
        let menuA = try? XCTUnwrap(view.instructions.itemMenu?().build())
        let deleteItem = menuA?.items.first { $0.title == "Delete Instructions" }
        XCTAssertNotNil(deleteItem)

        // While still on Project A, deferred delete fires with Project A's instructions snapshot.
        if let target = deleteItem?.target, let action = deleteItem?.action {
            _ = target.perform(action, with: deleteItem)
        }
        XCTAssertEqual(dispatched.count, 1)
        if let first = dispatched.first,
           case .project(_, .instruct(let sentProject, let sentText, let before)) = first {
            XCTAssertEqual(sentProject, projectA)
            XCTAssertEqual(sentText, "")
            XCTAssertEqual(before, "Alpha")
        } else {
            XCTFail("Expected .project(.instruct) request")
        }

        // Switch to Project B and invoke the retained old menu item -> must be rejected.
        link1.seedProjectSettingsForTesting(project: projectB, name: "Project B",
                                            settings: RemoteProjectSettings(instructions: "Keep me", most: 4_000, models: []), isOn: true)
        view.show(machine: machineID, project: projectB, link: link1)
        if let target = deleteItem?.target, let action = deleteItem?.action {
            _ = target.perform(action, with: deleteItem)
        }
        XCTAssertEqual(dispatched.count, 1, "Stale Instructions menu delete must not fire against newly selected project")

        // Detach Context so reconnect assertions isolate the open Settings card on Project A.
        view.show(machine: nil, project: nil, link: nil)
        var fetchedProjects: [UUID] = []
        link1.setStateForTesting(isOn: false, macSharesAll: false)
        link1.testSettingsFetcher = { project, done in
            fetchedProjects.append(project)
            done(RemoteProjectSettings(instructions: "Reconnected", most: 4_000, models: []))
        }
        let card = RemoteProjectSettingsCard(project: projectA, link: link1, section: .general)
        XCTAssertTrue(fetchedProjects.isEmpty)
        link1.setStateForTesting(isOn: true, macSharesAll: true)
        XCTAssertEqual(fetchedProjects, [projectA], "Open settings card refreshes Project A automatically on reconnect")
        XCTAssertEqual(card.settings?.instructions, "Reconnected")

        // Replacing the link instance for the same machine UUID invalidates via matches / isParentCurrent.
        XCTAssertTrue(card.matches(machine: machineID, project: projectA, link: link1))
        XCTAssertFalse(card.matches(machine: machineID, project: projectA, link: link2))
        var cancelled = false
        card.onCancel = { cancelled = true }
        var activeLink = link1
        card.isParentCurrent = { activeLink === link1 }
        activeLink = link2
        card.notificationsSwitch.performClick(nil)
        XCTAssertTrue(cancelled, "Replaced link identity must invalidate open settings card")
        XCTAssertEqual(dispatched.count, 1, "Invalidated card must not dispatch writes")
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
