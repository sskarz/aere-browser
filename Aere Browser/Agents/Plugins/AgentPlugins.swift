//
//  AgentPlugins.swift
//  Aere Browser
//
//  (Plugins & Skills in Settings, 2026-12-29, Sanskar's pick "One page for each agent") What each agent has for all of its chats:
//  its plugins, what is on or off, and its own files. Read from the agent itself and changed the way the agent itself
//  changes it, and only when the person presses something. Its MCP servers and skill folders are `AgentTools`' and
//  `AgentToolsSkills`'; this adds plugins and switches.
//
//                 plugins                              a tool off                  a skill off             only it has
//    Claude Code  `claude plugin list|install|…`       `deniedMcpServers`          `skillOverrides`        -
//    Codex        `codex app-server`: plugin/list …    `mcp_servers.<name>`        skills/config/write     apps from ChatGPT
//    Antigravity  `agy plugin list|install|…`          `agy mcp disable`           -                       bringing over Claude Code's
//    OpenCode     its settings' `plugins`, npm names   `disabled` in its settings  `permissions`           -
//
//  Each also has helper agents, commands and instructions in files of its own; Aere shows those and changes nothing in them.
//
//  Checked with the real programs on 2026-12-29: Claude Code 2.1.358, Codex 0.180.0, Antigravity CLI 1.5.32, OpenCode 1.19.6;
//  OpenCode 2 from its source.
//

import Foundation

/// A plugin an agent has for all of its chats.
nonisolated struct AgentPlugin: Sendable, Equatable, Identifiable {
    /// The agent's own name for it: "github@claude-plugins-official", "github", or an npm module.
    var id: String
    /// Its name in its marketplace ("github").
    var slug: String
    var marketplace: String?
    var version: String?
    var isOn = true
    var summary = ""
    /// A name for people, when the agent has one.
    var title: String?
    /// Its files on this Mac.
    var folder: URL?
    /// `folder` is its marketplace's, which may have another version by now.
    var isMarketplaceFolder = false
    /// The servers in its files, for an agent that lists them by their own names only (Codex).
    var servers: Set<String> = []

    init(id: String, version: String? = nil, isOn: Bool = true, folder: URL? = nil) {
        self.id = id
        self.version = version
        self.isOn = isOn
        self.folder = folder
        let mark = id.dropFirst().lastIndex(of: "@")
        slug = mark.map { String(id[..<$0]) } ?? id
        marketplace = mark.map { String(id[id.index(after: $0)...]) }
    }

    var name: String { title ?? ProjectPluginCatalog.title(slug) }
}

/// Something else an agent has for all of its chats: an app of its own account's, a command, a helper agent, its instructions.
nonisolated struct AgentExtra: Sendable, Equatable, Identifiable {
    enum Kind: String, Sendable, CaseIterable {
        /// Among the plugins.
        case app
        /// Among the skills.
        case command
        /// An agent it can hand a part of a job to.
        case helper
        /// The text it reads at the start of every chat. There is always one, so that the person can write it.
        case instructions
    }

    var kind: Kind
    var key: String
    var name: String
    var line = ""
    /// Nil: the agent has no switch for it.
    var isOn: Bool?
    /// The file it is in.
    var file: URL?

    var id: String { kind.rawValue + "/" + key }
}

/// What one agent has for all of its chats, beside its servers and skill folders.
nonisolated struct AgentPluginSetup: Sendable, Equatable {
    var plugins: [AgentPlugin] = []
    /// MCP servers that are off, by name.
    var serversOff: Set<String> = []
    /// Skills that are off, by their folder's path.
    var skillsOff: Set<String> = []
    var extras: [AgentExtra] = []
}

/// What the agent is to install, from its marketplace's card (or, for OpenCode, an npm module).
nonisolated struct AgentPluginPick: Sendable, Equatable {
    /// As in `AgentPlugin.id`.
    var id: String
    /// Its files, fetched and shown to the person: for an agent that installs a folder (Antigravity).
    var folder: URL?
}

nonisolated protocol AgentPluginsHarness: Sendable {
    var kind: AgentPaneAgentKind { get }
    /// It can leave one skill out.
    var canSwitchSkills: Bool { get }
    /// `skills`: the agent's skill folders, as `AgentToolsSkills` lists them.
    func setup(skills: [AgentToolsSkill]) async throws -> AgentPluginSetup

    /// Every plugin it has, those of a single project too.
    func allPlugins() async throws -> [AgentPlugin]

    func install(_ pick: AgentPluginPick) async throws
    func turn(_ isOn: Bool, plugin: AgentPlugin) async throws
    /// `pick`: what its marketplace has now.
    func update(_ plugin: AgentPlugin, to pick: AgentPluginPick) async throws
    func remove(_ plugin: AgentPlugin) async throws
    /// What the agent's own copy of the marketplace says of a plugin, for an agent that adds that to the plugin's files; nil: can't tell.
    func offer(of id: String) async -> ProjectPluginListing.Offer?

    func turn(_ isOn: Bool, server: AgentToolsServer) async throws
    func turn(_ isOn: Bool, skill: AgentToolsSkill) async throws
    func turn(_ isOn: Bool, extra: AgentExtra) async throws

    /// "owner/name", or an address the agent takes. Nothing for an agent whose marketplaces are fixed.
    func addMarketplace(_ source: String) async throws
}

nonisolated extension AgentPluginsHarness {
    var canSwitchSkills: Bool { true }
    private var name: String { AereAgent(kind: kind).displayName }
    func allPlugins() async throws -> [AgentPlugin] { try await setup(skills: []).plugins }
    func offer(of id: String) async -> ProjectPluginListing.Offer? { nil }
    func turn(_ isOn: Bool, skill: AgentToolsSkill) async throws { throw AgentToolsFailure("\(name) can’t turn one skill off.") }
    func turn(_ isOn: Bool, extra: AgentExtra) async throws { throw AgentToolsFailure("\(name) can’t turn that off.") }
    func addMarketplace(_ source: String) async throws { throw AgentToolsFailure("\(name) has only its own marketplace.") }
}

nonisolated enum AgentPluginRules {
    /// The agents that take marketplaces of the person's own.
    static func takesMarketplaces(_ kind: AgentPaneAgentKind) -> Bool { [.claude, .codex].contains(kind) }
    /// The agents with a marketplace; OpenCode's plugins are npm modules.
    static func hasMarketplace(_ kind: AgentPaneAgentKind) -> Bool { [.claude, .codex, .antigravity].contains(kind) }

    static let claudeMarket = "claude-plugins-official", claudeDirectory = "anthropic-plugin-directory", codexMarket = "openai-curated"

    /// What `kind` calls the plugin of `offer`; nil: the offer isn't from one of its marketplaces.
    static func id(of offer: ProjectPluginListing.Offer, in kind: AgentPaneAgentKind) -> String? {
        guard let slug = offer.slug, offer.market.agent == kind.rawValue else { return nil }
        switch offer.market {
        case .claude: return "\(slug)@\(claudeMarket)"
        case .directory: return "\(slug)@\(claudeDirectory)"
        case .codex: return "\(slug)@\(codexMarket)"
        // (Its list names no marketplace.)
        case .antigravity: return slug
        default: return "\(slug)@\(offer.market.name)"
        }
    }

    static func offer(_ listing: ProjectPluginListing, for kind: AgentPaneAgentKind) -> ProjectPluginListing.Offer? {
        listing.offers.first { id(of: $0, in: kind) != nil }
    }

    /// `listing` as the marketplace of `kind` describes it; nil: that has no such plugin.
    static func said(_ listing: ProjectPluginListing, for kind: AgentPaneAgentKind) -> ProjectPluginListing? {
        guard let offer = offer(listing, for: kind) else { return nil }
        var listing = listing
        listing.summary = listing.words?[offer.market.rawValue] ?? listing.summary
        return listing
    }

    /// Whether the marketplace has a newer one: only when both say a version that can be compared.
    static func hasUpdate(_ plugin: AgentPlugin, _ offer: ProjectPluginListing.Offer?) -> Bool {
        guard let have = plugin.version, let offered = offer?.version, have.contains("."), offered.contains(".") else { return false }
        return AgentAntigravityRuntime.isOlder(have, than: offered) == true
    }

    /// Why `typed` isn't an npm module's name (nil: it is one). A version may follow it.
    static func problem(npm typed: String) -> String? {
        typed.range(of: "^(@[a-z0-9~-][a-z0-9._~-]*/)?[a-z0-9~][a-z0-9._~-]*(@[A-Za-z0-9][A-Za-z0-9.+-]*)?$", options: .regularExpression) == nil
            ? "Type the name it has on npm, like opencode-plugin." : nil
    }

    /// "@scope/name@1.2.0" without its version.
    static func npmName(_ module: String) -> String {
        module.dropFirst().lastIndex(of: "@").map { String(module[..<$0]) } ?? module
    }

    /// Anything an agent's program is given as a name: never read as an option.
    static func checked(_ id: String) throws -> String {
        guard !id.isEmpty, !id.hasPrefix("-"), !id.contains(where: \.isWhitespace) else { throw AgentToolsFailure("That name can’t be used.") }
        return id
    }
}

@MainActor
enum AgentPluginsServices {
    /// (Tests) A harness of their own for each agent.
    static var testHarness: ((AgentPaneAgentKind) -> (any AgentPluginsHarness)?)?

    /// Nil: the agent isn't on this Mac.
    static func harness(for kind: AgentPaneAgentKind) async -> (any AgentPluginsHarness)? {
        if let testHarness { return testHarness(kind) }
        guard AgentToolsServices.kinds.contains(kind), let program = await AgentToolsServices.program(for: kind) else { return nil }
        return make(kind, tools: AgentToolsServices.makeHarness(kind, program: program))
    }

    /// Installed while Aere runs: a look at files only, as when the picker of a new chat opens.
    static func appeared(_ kind: AgentPaneAgentKind) async -> Bool {
        guard AereSettings.shared.agentsEnabled, let launcher = AgentPaneServices.launcher, await launcher.hasNewAgentPrograms([kind]),
              AereSettings.shared.agentsEnabled else { return false }
        launcher.forgetDetection()
        return true
    }

    static func make(_ kind: AgentPaneAgentKind, tools: (any AgentToolsHarness)?) -> (any AgentPluginsHarness)? {
        switch tools {
        case let tools as ClaudeToolsHarness: ClaudePluginsHarness(tools: tools)
        case let tools as CodexToolsHarness: CodexPluginsHarness(program: tools.program, connect: CodexSettingsLine.open)
        case let tools as AntigravityToolsHarness: AntigravityPluginsHarness(program: tools.program, run: tools.run)
        case let tools as OpenCodeToolsHarness: OpenCodePluginsHarness(tools: tools, kept: .shared)
        default: nil
        }
    }
}
