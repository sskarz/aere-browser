@testable import Aere_Browser
import AereAgentKit
import AppKit
import Foundation
import XCTest

/// (Project marketplace, 2026-12-22) "Marketplace" in the Context tab opens the agents' marketplaces as one: a person finds a plugin,
/// sees what is in it, adds it with its key, updates, turns off and removes it; the project's next chat has its tools.
extension AgentPaneE2ETests {
    private func marketProject(_ name: String) throws -> (BrowserWindowController, NSWindow, Space, InMemoryProjectToolKeyStore, URL) {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("market-\(UUID().uuidString)", isDirectory: true)
        let keys = InMemoryProjectToolKeyStore()
        ProjectKit.folderOverride = base.appendingPathComponent("Kits", isDirectory: true)
        ProjectKit.keys = keys
        // (Never this Mac's own agents, nor the network.)
        AgentToolsServices.testHarness = { _ in nil }
        AgentToolsServices.testHome = base.appendingPathComponent("Home", isDirectory: true)
        ProjectMarketplace.testLists = []
        addTeardownBlock {
            MainActor.assumeIsolated {
                ProjectSpaces.resetForTests()
                ProjectKit.resetForTests()
                AgentToolsServices.testHarness = nil
                AgentToolsServices.testHome = nil
                BrowserWindowController.testPickedSkills = nil
            }
            ProjectSkillCopies.erase(base)
        }
        ItemUndo.seconds = 60
        paneUseProjectChatFolder()
        let (controller, window) = try paneWindow()
        var frame = window.frame
        frame.size.width = 1_440
        window.setFrame(frame, display: true)
        let space = controller.currentSpace
        paneMakeProject(controller, space.id, folder: nil, name: name)
        ProjectSides.set(.agents, for: space.id)
        return (controller, window, space, keys, base)
    }

    /// Every version in the same place, as in a repository: a plugin from another place is not an update of this one.
    private func makePlugin(_ version: String, in base: URL) throws -> URL {
        let folder = base.appendingPathComponent("acme", isDirectory: true)
        let files = [
            ".claude-plugin/plugin.json": #"{"name": "acme", "version": "\#(version)", "hooks": {"SessionStart": [{"hooks": [{"type": "command", "command": "echo hello"}]}]}}"#,
            ".mcp.json": #"{"mcpServers": {"acme": {"type": "http", "url": "https://mcp.acme.example/mcp", "headers": {"Authorization": "Bearer ${ACME_TOKEN}"}}}}"#,
            "skills/release/SKILL.md": "---\nname: release\ndescription: Writes a release post\n---\nKeep it short.\n",
        ]
        for (path, text) in files {
            let file = folder.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: file)
        }
        return folder
    }

    private func card(_ id: String, _ name: String, _ summary: String, _ folder: URL, version: String, installs: Int = 10) -> ProjectPluginListing {
        .init(id: id, name: name, summary: summary, maker: "Acme", kind: .work, installs: installs,
              offers: [.init(market: .codex, source: .init(repo: nil, path: folder.path), version: version)])
    }

    func testThePersonFindsAddsUpdatesAndRemovesAPluginInTheMarketplace() async throws {
        let rig = paneRig()
        rig.launcher.claudeKeepsSessions()
        let (controller, window, space, keys, base) = try marketProject("Community")
        let folder = try makePlugin("1.0", in: base)
        let other = card("notes", "Notes", "Keeps notes", base.appendingPathComponent("gone", isDirectory: true), version: "1", installs: 5)
        ProjectMarketplace.testLists = [[card("acme", "Acme", "Reads and writes tickets", folder, version: "1.0"), other]]
        let coordinator = try await paneCoordinator(controller, space.id, message: "Hello")
        controller.showProjectContext()
        controller.refreshProjectDesk()
        window.layoutIfNeeded()
        let context = controller.projectDesk.threadsPanel.context
        XCTAssertTrue(context.tiles.isEmpty)

        // The marketplace, and finding one in it.
        press("aere.context.marketplace", in: window)
        let market = try XCTUnwrap(controller.rootView.overlay?.card as? ProjectMarketCard)
        let shown = await waitUntil { market.items.count == 2 }
        XCTAssertTrue(shown, market.statusLabel.stringValue)
        XCTAssertEqual(market.items.map(\.listing.name), ["Acme", "Notes"], "the most used first")
        window.layoutIfNeeded()
        await paneSnapshot(window, "project-market-light")
        await paneSnapshot(window, "project-market-dark")
        XCTAssertEqual(market.kindButtons.map(\.tabTitle), ["Popular", "Work", "Design", "Data", "Coding", "Writing"])
        press("aere.market.kind.design", in: window)
        let none = await waitUntil { market.items.isEmpty }
        XCTAssertTrue(none, "both are for work")
        XCTAssertEqual(market.kindButtons.filter(\.isChosen).map(\.tabTitle), ["Design"])
        press("aere.market.kind.popular", in: window)
        let both = await waitUntil { market.items.count == 2 }
        XCTAssertTrue(both)
        driver.typeText("ticket", into: market.searchBox.field)
        let filtered = await waitUntil { market.items.map(\.listing.id) == ["acme"] }
        XCTAssertTrue(filtered)

        // Its details; Back goes to the marketplace as it was.
        press("aere.market.item.0", in: window)
        var details = try XCTUnwrap(controller.rootView.overlay?.card as? ProjectPluginCard)
        press("aere.pluginCard.cancel", in: window)
        let back = try XCTUnwrap(controller.rootView.overlay?.card as? ProjectMarketCard)
        XCTAssertEqual(back.searchBox.field.stringValue, "ticket")
        let again = await waitUntil { back.items.map(\.listing.id) == ["acme"] }
        XCTAssertTrue(again)
        press("aere.market.item.0", in: window)
        details = try XCTUnwrap(controller.rootView.overlay?.card as? ProjectPluginCard)
        let read = await waitUntil { details.state == .ready }
        XCTAssertTrue(read, "\(details.state)")
        XCTAssertEqual(details.contents?.hooks.map(\.command), ["echo hello"], "a script that runs by itself is shown before it is added")
        XCTAssertEqual(details.keyBoxes.map(\.name), ["ACME_TOKEN"])
        XCTAssertTrue(details.keyBoxes[0].box.field is NSSecureTextField, "a key shows as dots")
        window.layoutIfNeeded()
        await paneSnapshot(window, "project-plugin-card-light")
        await paneSnapshot(window, "project-plugin-card-dark")
        // What it runs is shown under a key that is half typed: the key and the keyboard stay.
        XCTAssertTrue(window.makeFirstResponder(details.keyBoxes[0].box.field))
        driver.typeKeys("abc", in: window)
        press("aere.pluginCard.scripts", in: window)
        window.layoutIfNeeded()
        XCTAssertNotNil(details.keyBoxes[0].box.field.currentEditor(), "\(String(describing: window.firstResponder))")
        driver.typeKeys("d", in: window)
        XCTAssertEqual(details.keyBoxes[0].box.field.stringValue, "abcd")
        // It can be selected: Tab from there stays in the card, and Return adds nothing.
        let runs = try XCTUnwrap(details.scriptLabel)
        XCTAssertTrue(runs.stringValue.contains("echo hello"), runs.stringValue)
        runs.selectText(nil)
        XCTAssertNotNil(runs.currentEditor())
        driver.pressKey("\r", keyCode: 36, in: window)
        XCTAssertEqual(details.statusLabel.stringValue, "")
        for _ in 1...4 {
            driver.pressKey("\t", keyCode: 48, in: window)
            let editor = window.firstResponder as? NSTextView, view = editor?.delegate as? NSView ?? window.firstResponder as? NSView
            XCTAssertTrue(view?.isDescendant(of: details) ?? false, "\(String(describing: window.firstResponder))")
        }
        details.keyBoxes[0].box.field.stringValue = ""
        press("aere.pluginCard.save", in: window)
        XCTAssertEqual(details.statusLabel.stringValue, "Paste the key for ACME_TOKEN.")
        XCTAssertTrue(ProjectPlugins.plugins(in: space.id).isEmpty)

        // Added at once, then its tools are checked.
        ProjectToolStarter.testCheck = { _, keys in keys["ACME_TOKEN"] == "secret-token" ? .init(tools: ["read", "write"]) : .init(problem: "It refused the key.") }
        driver.typeText("secret-token", into: details.keyBoxes[0].box.field)
        press("aere.pluginCard.save", in: window)
        let added = await waitUntil { controller.rootView.overlay == nil && context.tiles.map { $0.accessibilityLabel() } == ["Acme"] }
        XCTAssertTrue(added, details.statusLabel.stringValue)
        XCTAssertEqual(details.keyBoxes[0].box.field.stringValue, "", "the typed key doesn't stay in the field")
        let checked = await waitUntil { ProjectKit.tools(in: space.id).first?.toolCount == 2 }
        XCTAssertTrue(checked)
        let tool = try XCTUnwrap(ProjectKit.tools(in: space.id).first)
        let settings = showProjectSettings(controller, window, at: .kit)
        XCTAssertEqual(settings.pluginRows.count, 1)
        XCTAssertTrue(settings.toolRows.isEmpty, "its tools are in its own row")
        var stored = await keys.keys(of: tool.id, project: space.id)
        XCTAssertEqual(stored, ["ACME_TOKEN": "secret-token"])
        window.layoutIfNeeded()
        await paneSnapshot(window, "project-plugin-row-light")
        await paneSnapshot(window, "project-plugin-row-dark")

        // A chat has all of it when its agent next starts: the server through Aere's helper, the rest as a plugin of Claude Code.
        XCTAssertEqual(ProjectPlugins.plugins(in: space.id).map(\.version), ["1.0"])
        let before = rig.launcher.clients.count
        XCTAssertTrue(coordinator.rest())
        coordinator.wake()
        let awake = await waitUntil(timeout: 5) { rig.launcher.clients.count == before + 1 && coordinator.phase == .ready }
        XCTAssertTrue(awake, "\(coordinator.phase)")
        let options = try XCTUnwrap(rig.launcher.clients.last?.sessionOptions)
        XCTAssertEqual(options.projectServers.map(\.name), [tool.serverName])
        XCTAssertEqual(options.pluginFolders.count, 1)
        XCTAssertTrue(FileManager.default.fileExists(atPath: try XCTUnwrap(options.pluginFolders.first).appendingPathComponent("skills/release/SKILL.md").path))
        XCTAssertFalse("\(options)".contains("secret-token"))

        // A newer version: the row says so, and the key stays.
        _ = try makePlugin("2.0", in: base)
        ProjectMarketplace.testLists = [[card("acme", "Acme", "Reads and writes tickets", folder, version: "2.0"), other]]
        ProjectMarketplace.shared.load()
        controller.refreshProjectDesk()
        XCTAssertTrue(settings.pluginRows[0].item.hasUpdate)
        var menu = try rightClickMenu(on: settings.pluginRows[0])
        XCTAssertEqual(ItemMenuRule.problems(in: menu, needs: [.delete]), [], "\(menu.items.map(\.title))")
        try press("aere.context.plugins.0.update", in: menu)
        details = try XCTUnwrap(controller.rootView.overlay?.card as? ProjectPluginCard)
        XCTAssertEqual(details.purpose, .update)
        let newer = await waitUntil { details.state == .ready }
        XCTAssertTrue(newer, "\(details.state)")
        press("aere.pluginCard.save", in: window)
        let updated = await waitUntil { ProjectPlugins.plugins(in: space.id).first?.version == "2.0" && settings.isShown }
        XCTAssertTrue(updated, details.statusLabel.stringValue)
        XCTAssertEqual(ProjectKit.tools(in: space.id).map(\.id), [tool.id])
        stored = await keys.keys(of: tool.id, project: space.id)
        XCTAssertEqual(stored, ["ACME_TOKEN": "secret-token"])
        XCTAssertFalse(settings.pluginRows[0].item.hasUpdate)

        // Off: its tools too.
        menu = try rightClickMenu(on: settings.pluginRows[0])
        try press("aere.context.plugins.0.switch", in: menu)
        XCTAssertEqual(ProjectKit.tools(in: space.id).map(\.isOn), [false])
        XCTAssertEqual(settings.pluginRows[0].item.line, "Off · chats don’t load it")
        menu = try rightClickMenu(on: settings.pluginRows[0])
        try press("aere.context.plugins.0.switch", in: menu)

        // ⌫ takes it out, with its key; Undo brings both back.
        window.layoutIfNeeded()
        XCTAssertTrue(window.makeFirstResponder(settings.pluginRows[0]))
        driver.pressKey("\u{7F}", keyCode: 51, in: window)
        XCTAssertTrue(ProjectPlugins.plugins(in: space.id).isEmpty)
        XCTAssertTrue(ProjectKit.tools(in: space.id).isEmpty)
        XCTAssertEqual(controller.undoToasts.last?.message, "Removed Acme from the project")
        controller.undoToasts.last?.onUndo?()
        XCTAssertEqual(ProjectPlugins.plugins(in: space.id).map(\.name), ["Acme"])
        XCTAssertEqual(settings.pluginRows.count, 1)
        let hasKey = await waitUntilAsync { await keys.keys(of: tool.id, project: space.id) == ["ACME_TOKEN": "secret-token"] }
        XCTAssertTrue(hasKey)
    }

    func testAPluginThatCantBeFetchedSaysSoAndOwnThingsAreStillAdded() async throws {
        _ = paneRig()
        let (controller, window, space, _, base) = try marketProject("Community")
        ProjectMarketplace.testLists = [[card("notes", "Notes", "Keeps notes", base.appendingPathComponent("gone", isDirectory: true), version: "1")]]
        _ = try await paneCoordinator(controller, space.id)
        controller.showProjectContext()
        controller.refreshProjectDesk()
        press("aere.context.marketplace", in: window)
        let market = try XCTUnwrap(controller.rootView.overlay?.card as? ProjectMarketCard)
        let shown = await waitUntil { market.items.count == 1 }
        XCTAssertTrue(shown)
        press("aere.market.item.0", in: window)
        let details = try XCTUnwrap(controller.rootView.overlay?.card as? ProjectPluginCard)
        let failed = await waitUntil { if case .failed = details.state { true } else { false } }
        XCTAssertTrue(failed, "\(details.state)")
        XCTAssertFalse(details.saveButton.isEnabled)
        XCTAssertFalse(details.retryButton.isHidden)
        press("aere.pluginCard.cancel", in: window)
        press("aere.market.ownTool", in: window)
        XCTAssertTrue(controller.rootView.overlay?.card is ProjectAddToolCard)
        XCTAssertTrue(ProjectPlugins.plugins(in: space.id).isEmpty)
    }
}
