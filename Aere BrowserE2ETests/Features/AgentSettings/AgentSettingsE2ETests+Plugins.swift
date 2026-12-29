import AereAgentKit
@testable import Aere_Browser
import AppKit
import Foundation
import XCTest

/// An agent's plugins kept in memory: what `claude plugin …` would do, recorded.
final class FakePluginsHarness: AgentPluginsHarness, @unchecked Sendable {
    let kind: AgentPaneAgentKind
    private let lock = NSLock()
    private var setupNow: AgentPluginSetup
    private var _log: [String] = []
    var log: [String] { lock.withLock { _log } }

    init(kind: AgentPaneAgentKind, _ setup: AgentPluginSetup) {
        self.kind = kind
        setupNow = setup
    }

    private func act(_ what: String, _ edit: (inout AgentPluginSetup) -> Void) { lock.withLock { _log.append(what); edit(&setupNow) } }

    func setup(skills: [AgentToolsSkill]) async throws -> AgentPluginSetup { lock.withLock { setupNow } }
    func install(_ pick: AgentPluginPick) async throws { act("install \(pick.id)") { $0.plugins.append(.init(id: pick.id, version: "1.0.0", folder: URL(fileURLWithPath: "/tmp/aere-installed", isDirectory: true))) } }
    func turn(_ isOn: Bool, plugin: AgentPlugin) async throws {
        act("\(isOn ? "on" : "off") \(plugin.id)") { setup in
            for index in setup.plugins.indices where setup.plugins[index].id == plugin.id { setup.plugins[index].isOn = isOn }
        }
    }
    func update(_ plugin: AgentPlugin, to pick: AgentPluginPick) async throws {
        act("update \(plugin.id)") { setup in
            for index in setup.plugins.indices where setup.plugins[index].id == plugin.id { setup.plugins[index].version = "9.0.0" }
        }
    }
    func remove(_ plugin: AgentPlugin) async throws { act("remove \(plugin.id)") { $0.plugins.removeAll { $0.id == plugin.id } } }
    func turn(_ isOn: Bool, server: AgentToolsServer) async throws {
        act("\(isOn ? "on" : "off") \(server.name)") { if isOn { $0.serversOff.remove(server.name) } else { $0.serversOff.insert(server.name) } }
    }
    func turn(_ isOn: Bool, skill: AgentToolsSkill) async throws {
        act("\(isOn ? "on" : "off") \(skill.name)") { if isOn { $0.skillsOff.remove(skill.folder.path) } else { $0.skillsOff.insert(skill.folder.path) } }
    }
}

/// (Plugins & Skills in Settings, 2026-12-29) Settings ▸ Plugins & Skills: one list for each agent, a switch that goes through
/// the agent, Remove after a question, a skill to the Trash and back, and a plugin that is added only once its page says what
/// it runs by itself.
extension AgentSettingsE2ETests {
    private func pluginsSettings(dark: Bool = false) throws -> (NSWindow, AereSettingsTabsView, FakePluginsHarness, FakeToolsHarness, URL) {
        relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let home = URL(fileURLWithPath: "/tmp/aere-plugins-home-\(UUID().uuidString.prefix(8).lowercased())", isDirectory: true)
        let skill = home.appendingPathComponent(".claude/skills/tidy-prs", isDirectory: true)
        try FileManager.default.createDirectory(at: skill, withIntermediateDirectories: true)
        try "---\nname: tidy-prs\ndescription: Cleans up pull requests. Use when asked.\n---\nDo it.\n".write(to: skill.appendingPathComponent("SKILL.md"), atomically: true, encoding: .utf8)
        let plugins = FakePluginsHarness(kind: .claude, AgentPluginSetup(plugins: [.init(id: "docs@claude-plugins-official", version: "1.0.0")],
            extras: [AgentExtra(kind: .command, key: "/c", name: "/stock", line: "Lists what is low", file: home.appendingPathComponent(".claude/commands/stock.md")),
                     AgentExtra(kind: .instructions, key: "/i", name: "Instructions", line: "Prices are in euros", file: home.appendingPathComponent(".claude/CLAUDE.md"))]))
        let tools = FakeToolsHarness(kind: .claude, servers: [
            AgentToolsServer(name: "GitHub", target: "https://example.test/mcp", isRemote: true, scope: .everywhere, status: .needsSignIn),
        ])
        func card(_ id: String, _ version: String) -> ProjectPluginListing {
            var offer = ProjectPluginListing.Offer(market: .claude, source: ProjectPluginSource(repo: "a/b"), version: version)
            offer.slug = id
            return ProjectPluginListing(id: id, name: id.capitalized, summary: "What \(id) does", maker: "Example", offers: [offer])
        }
        ProjectMarketplace.testLists = [[card("docs", "1.1.0"), card("notes", "1.0.0")]]
        AgentPluginInside.testFetch = { offer in
            var contents = ProjectPluginContents()
            contents.skills = [.init(id: "s", name: "s", summary: "", path: "skills/s")]
            if offer.slug == "notes" { contents.hooks = [.init(event: "SessionStart", command: "node start.js")] }
            return ProjectPluginDownload(folder: home.appendingPathComponent("fetched-\(offer.slug ?? "")", isDirectory: true), source: offer.source, contents: contents)
        }
        AgentPluginsServices.testHarness = { $0 == .claude ? plugins : nil }
        AgentToolsServices.testHarness = { $0 == .claude ? tools : nil }
        AgentToolsServices.testHome = home
        AgentPluginsBoard.shared.resetForTests()
        addTeardownBlock {
            MainActor.assumeIsolated {
                AgentPluginsServices.testHarness = nil
                AgentToolsServices.testHarness = nil
                AgentToolsServices.testHome = nil
                AgentPluginInside.testFetch = nil
                ProjectMarketplace.shared.resetForTests()
                AgentPluginsBoard.shared.resetForTests()
                try? FileManager.default.removeItem(at: home)
            }
        }
        AereSettings.shared.setAgentsEnabled(true)
        let (window, view) = openAgentsSettings(dark: dark)
        view.select("plugins", animated: false)
        view.layoutSubtreeIfNeeded()
        return (window, view, plugins, tools, home)
    }

    private func pluginRow(_ item: String, in window: NSWindow) -> AgentPluginRowView? {
        driver.findView(identifier: "aere.plugins.row.claude/\(item)", in: window) as? AgentPluginRowView
    }

    func testPluginsAndSkillsOfAnAgent() async throws {
        let (window, view, plugins, tools, home) = try pluginsSettings()
        let docs = "plugin/docs@claude-plugins-official"
        let shown = await waitUntil(timeout: 5) { self.pluginRow(docs, in: window) != nil && self.pluginRow("server/GitHub", in: window)?.look.action == .signIn }
        XCTAssertTrue(shown)
        view.layoutSubtreeIfNeeded()
        XCTAssertEqual(pluginRow(docs, in: window)?.look.line, "What docs does")
        XCTAssertEqual(pluginRow(docs, in: window)?.look.action, .update)
        XCTAssertEqual(pluginRow("server/GitHub", in: window)?.look.line, "Added by you")
        XCTAssertNil(pluginRow("extra/command//c", in: window)?.look.isOn, "a command has no switch")
        saveSnapshot(window: window, "agent-plugins-page")

        await scenario("A switch goes through the agent") {
            press("aere.plugins.row.claude/\(docs).switch", in: window)
            XCTAssertEqual(pluginRow(docs, in: window)?.look.isOn, false, "at once")
            await AgentPluginsBoard.shared.settled(.claude)
            XCTAssertEqual(plugins.log, ["off docs@claude-plugins-official"])
            XCTAssertEqual(pluginRow(docs, in: window)?.look.isOn, false)
        }

        await scenario("Sign In is the agent's own") {
            press("aere.plugins.row.claude/server/GitHub.action", in: window)
            await AgentPluginsBoard.shared.settled(.claude)
            XCTAssertTrue(tools.log.contains("signIn GitHub"))
            XCTAssertNil(pluginRow("server/GitHub", in: window)?.look.action)
        }

        try await scenario("A skill goes to the Trash and comes back") {
            let skill = try XCTUnwrap(AgentPluginsBoard.shared.skillItems(.claude).first)
            let row = try XCTUnwrap(pluginRow(skill.id, in: window))
            XCTAssertEqual(row.look.line, "Cleans up pull requests")
            row.onDelete?()
            let file = home.appendingPathComponent(".claude/skills/tidy-prs/SKILL.md")
            XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
            try XCTUnwrap(ItemUndoToast.toasts(in: window).last).onUndo?()
            XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))
            await AgentPluginsBoard.shared.settled(.claude)
        }

        try await scenario("A server of the person's own, from the + menu") {
            let page = try XCTUnwrap(driver.findView(identifier: "aere.settings.page.plugins", in: window) as? AgentPluginsPage)
            XCTAssertEqual(page.plusMenu().items.filter { !$0.isSeparatorItem }.map(\.title), ["Your Own Plugin…", "Your Own Skill…", "Another Marketplace…"])
            page.openServerForm()
            let form = try XCTUnwrap(page.form)
            form.fields[0].field.stringValue = "GitHub"
            form.fields[1].field.stringValue = "npx thing"
            press("aere.plugins.form.add", in: window)
            XCTAssertEqual(form.problemLabel.stringValue, "There's already a server called GitHub.")
            form.fields[0].field.stringValue = "Probe"
            press("aere.plugins.form.add", in: window)
            await AgentPluginsBoard.shared.settled(.claude)
            XCTAssertTrue(tools.log.contains("add Probe"))
            XCTAssertNil(page.form, "it closes once it is added")
        }
    }

    func testAPluginSaysWhatItRunsBeforeItCanBeAdded() async throws {
        let (window, view, plugins, _, _) = try pluginsSettings(dark: true)
        let ready = await waitUntil(timeout: 5) { AgentPluginsBoard.shared.look(.claude).phase == .ready }
        XCTAssertTrue(ready)
        press("aere.plugins.market", in: window)
        view.finishTransition()
        let market = try XCTUnwrap(driver.findView(identifier: "aere.settings.page.pluginMarket", in: window) as? AgentPluginMarketPage)
        let filled = await waitUntil(timeout: 5) { market.grid.cards.count == 2 }
        XCTAssertTrue(filled)
        XCTAssertEqual(market.grid.cards.first { $0.listing.id == "docs" }?.isAdded, true)
        saveSnapshot(window: window, "agent-plugins-market")
        // (OpenCode's form was hidden while the page was laid out for another agent.)
        market.tabs.onPick?(.opencode)
        view.layoutSubtreeIfNeeded()
        XCTAssertGreaterThan(market.npmForm.fields[0].frame.width, 300, "there is a field to type a name in")
        market.tabs.onPick?(.claude)
        view.layoutSubtreeIfNeeded()
        market.grid.cards.first { $0.listing.id == "notes" }?.onOpen?()
        view.finishTransition()
        let canAdd = await waitUntil(timeout: 5) { (self.driver.findView(identifier: "aere.plugins.use.claude.button", in: window) as? NSButton)?.isEnabled == true }
        XCTAssertTrue(canAdd)
        XCTAssertNotNil(driver.findView(identifier: "aere.plugins.inside.claude.see", in: window), "what it runs by itself is there first")
        press("aere.plugins.inside.claude.see", in: window)
        XCTAssertEqual((driver.findView(identifier: "aere.plugins.detail.script", in: window) as? NSTextField)?.stringValue, "SessionStart: node start.js")
        saveSnapshot(window: window, "agent-plugins-detail")
        XCTAssertEqual(plugins.log, [])
        press("aere.plugins.use.claude.button", in: window)
        await AgentPluginsBoard.shared.settled(.claude)
        XCTAssertEqual(plugins.log, ["install notes@claude-plugins-official"])
        XCTAssertNotNil(driver.findView(identifier: "aere.plugins.use.claude.switch", in: window))
    }
}
