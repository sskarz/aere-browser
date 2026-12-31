//
//  AgentsConnectSection.swift
//  Aere Browser
//
//  (M18 Phase 4, settings-ui; Settings redesign 2026-12-11) Settings ▸ AI Agents ▸ "Your agents": one row per coding agent
//  Aere can set itself up in, through `AgentServices.shared.connectors` (the bridge's `AgentConnecting`).
//    `aere.settings.agents.connect`                  the section
//    `aere.settings.agents.connectUnavailable`       note while there is no connector ("Connecting isn't available in this build")
//    `aere.settings.agents.connectStatus.<target>`   value: connected | notConnected | notFound | unknown | connecting
//    `aere.settings.agents.connect.<target>`         "Connect": shown only for an agent that is on this Mac and not connected
//                                                    yet. One press sets Aere up in it (the press in Aere's own window is
//                                                    the user's go-ahead) and installs Aere's skill where the agent takes one.
//    `aere.settings.agents.agentRow.<target>`        the row; a right-click or its `aere.settings.agents.more.<target>` ("⋯", only
//                                                    on a connected agent) has its button's action, Check Again and
//                                                    Disconnect…; Return is its button, ⌫ Disconnect…
//    `aere.settings.agents.disconnectAsk`            (Managing things) the shared question before Disconnect; it takes out
//                                                    Aere's own entry and skills only (`AgentConnectFlow.disconnect`)
//    `aere.settings.agents.connectMessage`           the result of the last action ("Codex is connected.", or what failed)
//    `aere.settings.agents.tools.<target>`           "Plugins & skills" on Claude Code, Codex, OpenCode and Antigravity
//                                                    when they are on this Mac: opens their page in Settings
//                                                    (`AgentPluginsPage`); also "Plugins & Skills…" in the row's menu,
//                                                    and Return on a row with no other button
//
//  (Settings redesign) There is no "Install skill" button and no preview card any more: a connected agent that takes a
//  skill (Claude Code, Codex, Antigravity) gets it by itself, when it is connected here and, for one connected some other
//  way, the first time the page sees it without one. A connected agent shows "Connected" and no button.
//
//  (Agent pane setup) "Connected" means the agent can use Aere. Claude Code also needs a small chat adapter before it can
//  chat in the Agent pane (`AgentAdapterInstaller`). While Claude Code is connected without it, its row says
//  "✓ Connected · chat needs setup" (value `connectedNeedsSetup`) with a "Set up" button (`…connect.claudeCode`, same
//  identifier); pressing Connect on Claude Code also does this setup, so one press leaves it fully ready.
//  (Agent setup, beta 20) The page also starts that setup by itself, once per launch, when it finds a connected agent
//  that needs it, with plain progress in its message line ("Downloading Node.js… 40%"); "Set up" is then only a retry.
//
//  (2026-12-12) Rows are roomier: the agent's hand-drawn logo, its name with its status under it, and one button at the
//  right; Codex's ChatGPT sign-in sits under Codex, lined up with the name, its button in the same column as Connect.
//  `aere.settings.agents.autoConnect` ("Connect agents automatically", on by default, `AgentConnectFlow.autoConnect`):
//  every agent found on this Mac is connected without a press, once per launch per agent.
//
//  (2026-12-13, agent lists) One row per agent of the roster (`AereAgent`: Claude Code, Codex, Antigravity, GitHub
//  Copilot, Cursor), always, in the roster's order, with the roster's merged state (`AereAgentRoster.merge`, the chat
//  detection and the connector together), so this list and the Agent pane's chooser say the same thing about every
//  agent. An agent that isn't on this Mac says "Not on this Mac yet", with "Set up" when Aere can install it (the same
//  one press as the pane's "Set it up", `AgentPaneLaunching.setUp`, Aere's own folder, no password). An agent Aere can't
//  connect for browsing (GitHub Copilot) says so plainly under its row (`aere.settings.agents.limit.<agent>`).
//  The old "Not on this Mac: …" line (`connectMissing`) is gone: every agent has its row.
//
//  (Agents redesign PR 1, 2026-12-14) Block 1 of the page, "Your agents": Claude Code, Codex, Antigravity,
//  OpenCode and GitHub Copilot (Cursor is gone). Each row's status says, in plain words, how the agent signs in (`readyLine`): "✓ Ready · signs itself in
//  — Uses your Claude plan", "✓ Ready — Uses your Google account", "✓ Ready · uses the keys below — 2 services"; Codex's
//  ChatGPT sign-in is its accessory line. An agent not on this Mac says "Not on this Mac yet" with "Set it up". The old
//  "Agent programs on this Mac" section is folded into these rows: "Check again" (`aere.settings.agents.detectRefresh`)
//  looks for the agents again. "Connect agents automatically"
//  moved under "More" (`AgentsAutoConnectSection`); the Copilot "can't connect for browsing" line is gone. The accessibility
//  values are unchanged (the roster's state), so the Agent pane and Settings still agree on every agent.
//
//  (Nightly review, 2026-12-14) An agent the Agent pane found signed out says "Signed out" (value
//  `signedOut`) and its button (`aere.settings.agents.connect.<agent>`) reads "Sign in…": it opens the agent's own
//  sign-in in Aere's sign-in sheet (`AgentSignInSheetController`, 2026-12-16), whichever copy of the agent it is. Nothing
//  opens Terminal any more.
//
//  (2026-12-27) OpenCode's row carries the accounts it is signed in to (`OpenCodeAccountsView`), and its button reads "Add
//  account…": it chats without one, and can have several. "Signed out" goes away by itself when the agent was signed in
//  somewhere else, a terminal say (`checkSignedOut`).
//

import AereAgentKit
import AppKit
import Foundation

final class AgentsConnectSection: AgentsSectionView {
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    private var statuses: [AgentConnectTarget: AgentConnectTargetStatus] = [:]
    /// The chat detection as last read (nil: not read yet).
    private var choices: [AgentPaneAgentChoice]?
    private var trustsChoices = true
    private var connectButtons: [AereAgent: ScribbleNSButton] = [:]
    private var nameLabels: [AereAgent: NSTextField] = [:]
    private var statusLabels: [AereAgent: AgentsValueLabel] = [:]
    private var logos: [AereAgent: AgentBrandLogoView] = [:]
    private var rowViews: [AereAgent: KeyedItemView] = [:]
    private var moreButtons: [AereAgent: ScribbleMenuButton] = [:]
    /// "Plugins & skills" on an agent that is on this Mac (`aere.settings.agents.tools.<agent>`).
    private var toolsButtons: [AereAgent: ScribbleNSButton] = [:]
    private let keyed = KeyedItemList(markIdentifier: "aere.settings.agents.agentFocusMark")
    /// Looks for the agents again (what "Agent programs on this Mac" did).
    /// The page puts it at the end of the block's heading line.
    let refreshButton: ScribbleNSButton
    /// (Agents redesign PR 1) How many services "Your own keys" holds, for OpenCode's line (nil: not read yet).
    /// The agents signed in with a key of the person's own (`AgentOwnKey`).
    var withOwnKey: Set<AgentPaneAgentKind> = [] { didSet { if withOwnKey != oldValue { render() } } }
    var openCodeServices: Int? { didSet { if openCodeServices != oldValue { render() } } }
    /// The accounts OpenCode is signed in to (nil: being asked for the first time).
    var openCodeAccounts: [OpenCodeAccount]? = [] {
        didSet {
            guard openCodeAccounts != oldValue else { return }
            if messageLabel.stringValue == Self.signedInLine(.opencode), openCodeAccounts?.contains(where: { !$0.hasEnded }) == false { setMessage("") }
            render()
        }
    }
    /// Codex itself says it isn't signed in.
    var codexIsSignedOut = false { didSet { if codexIsSignedOut != oldValue { render() } } }
    /// Who is signed in may have changed here (a finished sign-in), or "Check again" was pressed.
    var onSignInsChanged: (() -> Void)?
    let unavailableLabel = ScribbleLabels.body("Connecting agents isn't available in this build.", size: 12, swatch: .settingsInkSecondary)
    let messageLabel = AgentsLayout.valueLabel()
    /// A view shown under an agent's row while that agent is on this Mac (the ChatGPT sign-in under Codex).
    private var accessories: [AereAgent: NSView] = [:]
    /// Per-harness Coordinator / Threads default model pickers (`a2` Option A).
    private var roleModelAccessories: [AereAgent: AgentRoleModelsAccessoryView] = [:]
    /// Measures an accessory's height for a width.
    private var accessoryHeights: [AereAgent: (CGFloat) -> CGFloat] = [:]
    /// The agent being connected or set up right now (its row says "Connecting…" / "Setting up…").
    private var working: AereAgent?
    /// Whether `working` is a setup (not a connect).
    private var workingIsSetup = false
    /// Whether `working` is being disconnected.
    private var workingIsDisconnect = false
    /// (2026-12-19) Whether `working` is being updated (its own updater, `AgentUpdater`).
    private var workingIsUpdate = false
    /// Connected agents whose Agent pane chat still needs its one-time setup (Claude Code without its adapter).
    private(set) var chatSetupNeeded: Set<AereAgent> = []
    /// Tests: check for a missing program as the real app does.
    static var checksProgramInTests = false
    private var loadedAt: Date?
    /// Agents whose missing skill was already installed (or tried) by this page: tried once per launch.
    private var autoSkillTried: Set<AgentConnectTarget> = []
    private var hasConnector: Bool { AgentServices.shared.connectors != nil }
    /// Count of the calls made (tests).
    private(set) var applyCount = 0

    init() {
        refreshButton = ScribbleNSButton.flat("Check again", identifier: "aere.settings.agents.detectRefresh", target: nil, action: nil)
        super.init(title: "Your agents", identifier: "aere.settings.agents.connect")
        refreshButton.target = self
        refreshButton.action = #selector(refreshPressed)
        ScribbleLabels.identify(unavailableLabel, "aere.settings.agents.connectUnavailable")
        AgentsLayout.wrap(unavailableLabel)
        AgentsLayout.wrap(messageLabel)
        AgentsLayout.expose(messageLabel, "aere.settings.agents.connectMessage", value: "")
        [unavailableLabel, messageLabel].forEach(addSubview)
        for agent in AereAgent.allCases {
            let raw = agent.rawValue
            let name = ScribbleLabels.body(agent.displayName, size: 13, swatch: .ink, weight: .semibold)
            ScribbleLabels.identify(name, "aere.settings.agents.name.\(raw)", label: agent.displayName)
            let status = AgentsLayout.valueLabel("", size: 12)
            let logo = AgentBrandLogoView(logo: agent.logo, size: 28)
            ScribbleLabels.identify(logo, "aere.settings.agents.logo.\(raw)")
            logos[agent] = logo
            let row = KeyedItemView(itemID: raw)
            ScribbleLabels.identify(row, "aere.settings.agents.agentRow.\(raw)", label: agent.displayName)
            row.itemMenu = { [weak self] in self?.rowMenu(agent) ?? ItemMenu() }
            let more = ScribbleMenuButton.flat(identifier: "aere.settings.agents.more.\(raw)", title: "⋯")
            more.button.setAccessibilityLabel("More for \(agent.displayName)")
            more.menuProvider = { [weak self] in self?.rowMenu(agent).build() ?? NSMenu() }
            rowViews[agent] = row
            moreButtons[agent] = more
            addSubview(row)
            AgentsLayout.expose(status, "aere.settings.agents.connectStatus.\(raw)", value: "unknown")
            let connect = ScribbleNSButton.flat("Connect", identifier: "aere.settings.agents.connect.\(raw)", target: self,
                                                action: #selector(connectPressed(_:)))
            connect.tag = Self.index(of: agent)
            let tools = ScribbleNSButton.flat("Plugins & skills", identifier: "aere.settings.agents.tools.\(raw)", target: self,
                                              action: #selector(toolsPressed(_:)))
            tools.tag = Self.index(of: agent)
            tools.setAccessibilityLabel("\(agent.displayName) plugins and skills")
            tools.isHidden = true
            toolsButtons[agent] = tools
            row.addSubview(tools)
            nameLabels[agent] = name
            statusLabels[agent] = status
            connectButtons[agent] = connect
            [logo, name, status, connect, more].forEach(row.addSubview)
            let roleModels = AgentRoleModelsAccessoryView(kind: agent.paneKind)
            roleModelAccessories[agent] = roleModels
            addSubview(roleModels)
        }
        // A chat can find an agent signed out (or signed in) while this page is open.
        NotificationCenter.default.addObserver(self, selector: #selector(signInMemoryChanged), name: AgentPaneSignInMemory.didChange, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(windowBecameKey), name: NSWindow.didBecomeKeyNotification, object: nil)
        render()
    }

    @objc private func signInMemoryChanged() { render() }

    @objc private func windowBecameKey(_ note: Notification) {
        if let key = note.object as? NSWindow, key === window { checkSignedOut() }
    }

    private var askedClaudeAt: Date?

    /// Claude Code's row says "Signed out": asks it whether that is still so (Codex's own line asks for Codex; the others
    /// can't say outside a chat).
    private func checkSignedOut() {
        guard agentsOn, window?.isVisible == true, AgentPaneSignInMemory.signedOutInSettings.contains(.claude),
              askedClaudeAt.map({ Date().timeIntervalSince($0) >= AgentAccountsSectionView.codexRefreshInterval }) ?? true else { return }
        askedClaudeAt = Date()
        AgentPaneSignInMemory.ask(.claude)
    }

    /// Shows `view` under `target`'s row whenever that agent is on this Mac.
    func setAccessory(_ view: NSView, for agent: AereAgent, height: @escaping (CGFloat) -> CGFloat) {
        accessories[agent]?.removeFromSuperview()
        accessories[agent] = view
        accessoryHeights[agent] = height
        addSubview(view)
        render()
    }

    private static func index(of agent: AereAgent) -> Int { AereAgent.allCases.firstIndex(of: agent) ?? 0 }
    private static func agent(at tag: Int) -> AereAgent? {
        AereAgent.allCases.indices.contains(tag) ? AereAgent.allCases[tag] : nil
    }

    // MARK: The roster's state

    /// Every agent with its merged state (the same merge the Agent pane's chooser uses).
    var listings: [AereAgentListing] {
        AereAgentRoster.merge(choices: choices, statuses: hasConnector ? Array(statuses.values) : nil,
                              trustsChoices: trustsChoices || Self.checksProgramInTests)
    }

    private func listing(_ agent: AereAgent) -> AereAgentState {
        listings.first { $0.agent == agent }?.state ?? AereAgentState(presence: .unknown, connected: nil, canInstall: false)
    }

    private func choice(_ agent: AereAgent) -> AgentPaneAgentChoice? {
        choices?.first { $0.kind == agent.paneKind }
    }

    /// The rows as shown, top to bottom (tests compare them with the Agent pane's chooser).
    var shownRows: [(agent: AereAgent, name: String, line: String, state: String)] {
        let states = listings
        return AereAgent.allCases.compactMap { agent in
            guard let name = nameLabels[agent], !name.isHidden, let status = statusLabels[agent] else { return nil }
            return (agent, name.stringValue, status.stringValue, states.first { $0.agent == agent }?.state.value ?? "checking")
        }
    }

    // MARK: Loading

    override func refresh() {
        guard agentsOn, window != nil, hasConnector else { render(); return }
        checkSignedOut()
        // (Nightly review) Read recently: still draw again, for an agent the pane has just seen signed out.
        if let loadedAt, Date().timeIntervalSince(loadedAt) < AgentsLayout.staleAfter { render(); return }
        reload()
    }

    /// A load running now ("Check again" pressed meanwhile is ignored, so rapid presses start one detection).
    private(set) var isLoading = false
    private var loadGeneration = 0

    private func reload() {
        loadedAt = Date()
        // (Agents redesign PR 2) This is where people sign agents in: the agent menu offers every ready agent again.
        AgentPaneSignInMemory.offerAgain()
        isLoading = true
        loadGeneration += 1
        let mine = loadGeneration
        Task { [weak self] in
            defer { if self?.loadGeneration == mine { self?.isLoading = false } }
            guard let connectors = AgentServices.shared.connectors else { return }
            // (2026-12-22) Switched off between the press that asked for this read and its start: nothing is read while off.
            guard self?.agentsOn == true else { self?.loadedAt = nil; return }
            let list = await connectors.targets()
            guard let self, self.loadGeneration == mine else { return }  // a newer load, or a connect, has fresher answers
            guard self.agentsOn else { self.loadedAt = nil; return }  // read again when they are switched back on
            // Both detections before the rows are drawn, so a row's words don't flip from one to the other. The page can be
            // drawn while the second one runs (`refresh`), so the first one's answer is kept only once both are in.
            await self.readChatSetup(with: list, generation: mine)
            guard self.loadGeneration == mine else { return }
            self.render()
            await self.installMissingSkills(connectors)
            self.connectFoundAgents()
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        refresh()
    }

    /// A connected agent that takes a skill but has none (connected before skills were automatic, or by hand) gets it
    /// now, once per launch, without asking: connecting it was the go-ahead.
    private func installMissingSkills(_ connectors: any AgentConnecting) async {
        // (2026-12-14) Only the Release app adds skills by itself: a Dev or /tmp build would point them at its own helper.
        guard AgentConnectPolicy.current.mayConnectAutomatically else { return }
        for target in AgentConnectTarget.allCases where statuses[target]?.isConnected == true {
            guard !autoSkillTried.contains(target) else { continue }
            autoSkillTried.insert(target)
            guard agentsOn, AgentServices.shared.connectors === connectors, !AgentConnectFlow.disconnected.contains(target) else { continue }
            let present = await connectors.hasSkill(for: target)
            guard !present else { continue }
            do {
                _ = try await connectors.installSkill(for: target)
            } catch {
                guard !AgentConnectFlow.disconnected.contains(target) else { continue }
                setMessage("\(target.displayName) is connected, but Aere couldn't add its browsing skill: \(AgentConnectFlow.describe(error))")
            }
        }
    }

    /// Reads the chat detection the Agent pane uses (so the two can never disagree), then which connected agents still
    /// need their chat setup.
    /// `list`: the connector's answer read just before by load `generation`, shown together with the chat setup's. Nothing
    /// is kept when a newer load (or a connect) began meanwhile.
    private func readChatSetup(with list: [AgentConnectTargetStatus]? = nil, generation: Int? = nil) async {
        func keepStatuses() {
            if let list { statuses = Dictionary(list.map { ($0.target, $0) }, uniquingKeysWith: { $1 }) }
        }
        guard agentsOn, let launcher = AgentPaneServices.launcher else { return keepStatuses() }
        let found: [AgentPaneAgentChoice]
        if let override = AgentPaneServices.testChoicesOverride { found = override } else { found = await launcher.choices() }
        if let generation, generation != loadGeneration { return }
        guard agentsOn else { loadedAt = nil; return }
        keepStatuses()
        choices = found
        trustsChoices = AereAgentRoster.trustsChoices(from: launcher)
        let merged = listings
        AereAgentRoster.lastSeen = merged
        var needed: Set<AereAgent> = []
        for listing in merged where listing.state.presence == .needsSetup && listing.state.connected == true {
            // Only a missing part of an agent that is here; installing a new agent always takes a press.
            if let choice = choice(listing.agent), choice.needsSetup, !choice.isAvailable, !choice.setupInstallsAgent {
                needed.insert(listing.agent)
            }
        }
        chatSetupNeeded = needed
        render()
        // (Agent setup, beta 20) Not fully set up: Aere sets it up by itself, once per launch, without a press (the
        // agent being connected was the go-ahead). The Set up button stays for a retry after a failure.
        for agent in AereAgent.allCases where needed.contains(agent) && !Self.autoChatSetupTried.contains(agent) {
            guard working == nil else { break }
            startChatSetup(agent)
        }
    }

    /// Connected agents whose chat setup this launch already started by itself (tried once per launch).
    private static var autoChatSetupTried: Set<AereAgent> = []
    static func resetAutoChatSetupForTests() { autoChatSetupTried = [] }

    /// Runs `agent`'s setup (its missing chat part, or the agent itself when it isn't on this Mac) with its progress in
    /// the page's message line, then says how it went and reads both detections again.
    private func startChatSetup(_ agent: AereAgent) {
        working = agent
        workingIsSetup = true
        let installs = choice(agent)?.setupInstallsAgent == true
        setMessage(installs ? "Setting up \(agent.displayName)… this can take a few minutes."
                            : "Setting up \(agent.displayName) to chat in the Agent pane… this can take a minute.")
        render()
        Task { [weak self] in
            guard let self else { return }
            let problem = await self.runChatSetup(agent)
            self.working = nil
            self.workingIsSetup = false
            if let problem {
                self.setMessage(problem)
            } else {
                self.setMessage("\(agent.displayName) is ready. Open the Agent pane (⇧⌘A) to chat with it.")
            }
            self.render()
            if problem == nil, installs, self.agentsOn { self.reload() }
        }
    }

    /// Runs `agent`'s setup. Returns a problem in one sentence, or nil when it worked.
    private func runChatSetup(_ agent: AereAgent) async -> String? {
        let kind = agent.paneKind
        guard let launcher = AgentPaneServices.launcher else {
            return "Aere can't set up \(agent.displayName) here. Install it yourself, then press Check again."
        }
        Self.autoChatSetupTried.insert(agent)   // A press counts: the page doesn't start another by itself this launch.
        do {
            try await launcher.setUp(kind) { [weak self] line in
                guard let self, self.working == agent else { return }
                self.setMessage(line)
            }
            chatSetupNeeded.remove(agent)
            // What the pane would now see (the fake launchers and the real one both answer the new state).
            if let override = AgentPaneServices.testChoicesOverride { choices = override } else { choices = await launcher.choices() }
            return nil
        } catch {
            return AgentConnectFlow.describe(error)
        }
    }

    // MARK: Actions

    /// The agent's page in Settings ▸ Plugins & Skills.
    @objc private func toolsPressed(_ sender: NSButton) {
        if let agent = Self.agent(at: sender.tag) { openTools(agent) }
    }

    private func hasTools(_ agent: AereAgent) -> Bool {
        guard AgentToolsServices.kinds.contains(agent.paneKind) else { return false }
        let value = state(of: agent).value
        return ["connected", "notConnected", "connectedNeedsSetup", "ready", "signedOut"].contains(value)
    }

    func openTools(_ agent: AereAgent) {
        guard agentsOn, hasTools(agent) else { return }
        AgentPluginsBoard.shared.agent = agent.paneKind
        enclosing(AereSettingsTabsView.self)?.select("plugins")
    }

    @objc private func connectPressed(_ sender: NSButton) {
        if let agent = Self.agent(at: sender.tag) { press(agent) }
    }

    private func press(_ agent: AereAgent) {
        // The button the row shows now (its state may have changed since it was drawn).
        switch state(of: agent).button {
        case .setUp?:
            guard agentsOn, working == nil else { return }
            if agent.connectTarget != nil, statuses[agent.connectTarget!]?.isConnected == true, chatSetupNeeded.contains(agent) {
                connect(agent)   // connected: finishes the chat setup
            } else {
                startChatSetup(agent)
            }
        case .connect?: connect(agent)
        case .signIn?: signIn(agent)
        case nil: return
        }
    }

    /// (Nightly review; 2026-12-16 sheet) "Sign in…" on an agent the Agent pane found signed out: the agent's own sign-in
    /// in Aere's sign-in sheet (`AgentSignInSheetController`), never in Terminal. The pane offers the agent again either way;
    /// a sign-in that finished says so in the message line.
    private func signIn(_ agent: AereAgent) {
        guard agentsOn, working == nil, let window else { return }
        setMessage("")
        AgentSignInSheetController.present(agent.paneKind, in: window) { [weak self] signedIn in
            guard let self else { return }
            // Only a finished sign-in clears "Signed out": closing the sheet early leaves the row as it was.
            if signedIn {
                AgentPaneSignInMemory.set(agent.paneKind, needsSignIn: false)
                RemoteHostOptions.signInsChanged(for: agent.paneKind)
                self.onSignInsChanged?()
            }
            self.setMessage(signedIn ? Self.signedInLine(agent) : "")
            self.render()
        }
    }

    // MARK: Update

    /// (2026-12-19) An agent on this Mac can be updated: its own updater for the person's copy, a fresh copy of Aere's own
    /// (`AgentUpdater`). In the row's menu (its … button and right-click).
    private func canUpdate(_ agent: AereAgent) -> Bool {
        // Not while an update of it runs from elsewhere (the usage menu's "Update Antigravity").
        !AgentUpdates.running.contains(agent.paneKind) && ["connected", "notConnected", "connectedNeedsSetup", "ready", "signedOut", "needsSetup"].contains(state(of: agent).value)
    }

    private func update(_ agent: AereAgent) {
        guard agentsOn, working == nil, canUpdate(agent) else { return }
        working = agent
        workingIsUpdate = true
        setMessage("")
        render()
        Task { @MainActor [weak self] in
            let line: String
            do {
                line = try await AgentUpdates.run(agent.paneKind, name: agent.displayName)
            } catch {
                line = "Aere couldn't update \(agent.displayName). \(error.localizedDescription)"
            }
            guard let self else { return }
            // Agents switched off (or on again with something else running) meanwhile: that state stands.
            guard self.working == agent, self.workingIsUpdate else { return }
            self.working = nil
            self.workingIsUpdate = false
            // The page's one message line sits under every row: say whose updater spoke ("Done", OpenCode's).
            self.setMessage(line.localizedCaseInsensitiveContains(agent.displayName) ? line : "\(agent.displayName): \(line)")
            self.reload()
        }
    }

    // MARK: The row's menu, Disconnect

    private func isConnected(_ agent: AereAgent) -> Bool {
        agent.connectTarget.flatMap { statuses[$0]?.isConnected } == true
    }

    private func hasLeftovers(_ agent: AereAgent) -> Bool {
        !isConnected(agent) && agent.connectTarget.flatMap { statuses[$0]?.hasLeftovers } == true
    }

    private func rowMenu(_ agent: AereAgent) -> ItemMenu {
        guard agentsOn, hasConnector, working == nil else { return ItemMenu() }
        var menu = ItemMenu()
        let action: String? = switch state(of: agent).button {
        case .connect?: "Connect"
        case .setUp?: "Set It Up"
        case .signIn?: agent == .opencode ? "Add Account…" : "Sign In…"
        case nil: nil
        }
        if let action { menu.own.append(.action(.init(action, "aere.menu.agent.connect") { [weak self] in self?.press(agent) })) }
        if hasTools(agent) {
            menu.own.append(.action(.init("Plugins & Skills…", "aere.menu.agent.tools") { [weak self] in self?.openTools(agent) }))
        }
        if canUpdate(agent) {
            menu.own.append(.action(.init("Update \(agent.displayName)", "aere.menu.agent.update") { [weak self] in self?.update(agent) }))
        }
        menu.own.append(.action(.init("Check Again", "aere.menu.agent.refresh") { [weak self] in self?.refreshPressed() }))
        if isConnected(agent) {
            menu.delete = [.init("Disconnect…", "aere.menu.agent.disconnect") { [weak self] in self?.askDisconnect(agent) }]
        } else if hasLeftovers(agent) {
            menu.delete = [.init("Remove What Aere Added…", "aere.menu.agent.removeLeftovers") { [weak self] in self?.askDisconnect(agent) }]
        }
        return menu
    }

    private func askDisconnect(_ agent: AereAgent) {
        let left = hasLeftovers(agent)
        guard agentsOn, working == nil, left || isConnected(agent), let row = rowViews[agent], let more = moreButtons[agent] else { return }
        ItemDeleteConfirm.ask(left ? AgentConnectFlow.leftoversQuestion(agent.displayName) : AgentConnectFlow.disconnectQuestion(agent.displayName),
                              identifier: "aere.settings.agents.disconnectAsk", deleteTitle: left ? "Remove" : "Disconnect", at: more.isHidden ? row : more) { [weak self] in self?.disconnect(agent) }
    }

    private func disconnect(_ agent: AereAgent) {
        let left = hasLeftovers(agent)
        guard agentsOn, working == nil, left || isConnected(agent), let target = agent.connectTarget,
              let connectors = AgentServices.shared.connectors else { return }
        working = agent
        workingIsDisconnect = true
        setMessage("")
        render()
        Task { [weak self] in
            let said: String
            do {
                let note = try await AgentConnectFlow.disconnect(target, using: connectors)
                // A load still running read its answer before this: it must not put "connected" back.
                self?.loadGeneration += 1
                self?.isLoading = false
                self?.statuses[target] = AgentConnectTargetStatus(target: target, isInstalled: true, isConnected: false)
                self?.chatSetupNeeded.remove(agent)
                said = (left ? "What Aere added to \(target.displayName) is removed." : "\(target.displayName) is disconnected.")
                    + (note.map { " " + $0 } ?? "")
            } catch {
                said = (left ? "Couldn’t remove what Aere added to" : "Couldn’t disconnect") + " \(target.displayName). \(AgentConnectFlow.describe(error))"
            }
            guard let self else { return }
            self.working = nil
            self.workingIsDisconnect = false
            self.setMessage(said)
            self.render()
            if self.agentsOn, AgentServices.shared.connectors === connectors { self.reload() }
        }
    }

    /// "Check again": both detections are read again now.
    @objc private func refreshPressed() {
        guard agentsOn, hasConnector, working == nil, !isLoading else { return }
        AgentPaneServices.launcher?.forgetDetection()
        askedClaudeAt = nil
        checkSignedOut()
        onSignInsChanged?()
        reload()
    }

    /// "Connect agents automatically" (under More): every agent on this Mac that isn't connected yet is, one after
    /// another (each tried once per launch).
    func connectFoundAgents() {
        guard agentsOn, AgentConnectFlow.connectsAutomatically, working == nil, AgentServices.shared.connectors != nil else { return }
        // (2026-12-13) Only an agent the roster says is here: Codex's config folder without Codex isn't connected behind
        // a row that says "Not on this Mac yet" (the onboarding step lists it the same way).
        guard let next = AgentConnectFlow.nextToConnect(statuses, isHere: { target in
            AereAgent(target: target).map { listing($0).isHere } ?? false
        }), let agent = AereAgent(target: next) else { return }
        AgentConnectFlow.autoTried.insert(next)
        connect(agent, automatically: true) { [weak self] in self?.connectFoundAgents() }
    }

    /// Connects `agent` (a press, or automatically), then finishes its chat setup so it's ready to chat too.
    private func connect(_ agent: AereAgent, automatically: Bool = false, then: (() -> Void)? = nil) {
        guard agentsOn, working == nil, let target = agent.connectTarget, let connectors = AgentServices.shared.connectors else { return }
        if statuses[target]?.isConnected == true, chatSetupNeeded.contains(agent) {
            startChatSetup(agent)
            return
        }
        working = agent
        workingIsSetup = false
        setMessage("")
        render()
        applyCount += 1
        Task { [weak self] in
            do {
                // Agents turned off, or the connector replaced, before connecting: write nothing.
                guard let self, self.agentsOn, AgentServices.shared.connectors === connectors else {
                    guard let self else { return }
                    self.working = nil
                    if self.agentsOn { self.setMessage("Settings changed while connecting \(target.displayName). Try again.") }
                    self.render()
                    return
                }
                let skillProblem = try await AgentConnectFlow.connect(target, using: connectors, automatically: automatically)
                self.autoSkillTried.insert(target)
                // A load still running read its answer before this: it must not put "not connected" back.
                self.loadGeneration += 1
                self.isLoading = false
                self.statuses[target] = AgentConnectTargetStatus(target: target, isInstalled: true, isConnected: true)
                // (Agent pane setup) The same press finishes the chat setup, so "Connected" also means it chats here.
                var chatProblem: String?
                await self.readChatSetup()
                if self.chatSetupNeeded.contains(agent) {
                    self.working = agent
                    self.workingIsSetup = true
                    self.setMessage("Setting up \(target.displayName) to chat in the Agent pane… this can take a minute.")
                    self.render()
                    chatProblem = await self.runChatSetup(agent)
                }
                self.working = nil
                self.workingIsSetup = false
                if let skillProblem {
                    self.setMessage("\(target.displayName) is connected, but Aere couldn't add its browsing skill: \(skillProblem)")
                } else if let chatProblem {
                    self.setMessage("\(target.displayName) is connected, but its Agent pane chat isn't set up yet. \(chatProblem)")
                } else {
                    self.setMessage("\(target.displayName) is connected. Ask it to use Aere for anything on the web.")
                }
                self.render()
                // Agents turned off or the connector replaced meanwhile: nothing more to read.
                if self.agentsOn, AgentServices.shared.connectors === connectors { self.reload() }
                then?()
            } catch {
                guard let self else { return }
                self.working = nil
                self.workingIsSetup = false
                self.setMessage("Couldn't connect \(target.displayName): \(AgentConnectFlow.describe(error))")
                self.render()
                then?()
            }
        }
    }

    override func setAgentsOn(_ on: Bool) {
        if !on { working = nil; workingIsSetup = false; workingIsDisconnect = false; workingIsUpdate = false }
        super.setAgentsOn(on)
    }

    private static func signedInLine(_ agent: AereAgent) -> String { "You're signed in to \(agent.displayName). Start a new chat with it." }

    private func setMessage(_ text: String) {
        messageLabel.stringValue = text
        messageLabel.expose(value: text)
        relayout()
    }

    // MARK: Drawing

    enum RowButton { case connect, setUp, signIn }

    /// The words and accessibility value of a row's status, and its button. The words are the roster's
    /// (`AereAgentState.line`), the same the Agent pane shows, except while this page is working on the agent.
    private func state(of agent: AereAgent) -> (text: String, value: String, button: RowButton?) {
        if working == agent {
            if workingIsUpdate { return ("Updating…", "updating", nil) }
            return (workingIsDisconnect ? "Disconnecting…" : workingIsSetup ? "Setting up…" : "Connecting…", "connecting", nil)
        }
        guard agentsOn else { return ("—", "unknown", nil) }
        let state = listing(agent)
        let status = agent.connectTarget.flatMap { statuses[$0] }
        switch state.presence {
        case .unknown:
            return ("Checking…", "unknown", nil)
        case .notOnMac:
            // "notInstalled": its settings are here (Codex's config folder kept after it was removed), its program isn't.
            let value = status?.isInstalled == true ? "notInstalled" : "notFound"
            if state.canInstall { return ("Not on this Mac yet", value, .setUp) }
            // Aere can't install it from here: say what to do instead of leaving the row without a way forward.
            return ("Install it, then press Check again", value, nil)
        case .needsSetup:
            let line = "Needs a one-time setup"
            if agent.connectTarget == nil { return (line, "needsSetup", .setUp) }
            if state.connected == true { return (line, "connectedNeedsSetup", .setUp) }
            // Here but not connected: Connect first (it finishes the setup too, when that's only a missing part).
            return (line, "notConnected", status?.isInstalled == true ? .connect : .setUp)
        case .onMac:
            // (Nightly review) The Agent pane found it signed out: this is where it signs in.
            if AgentPaneSignInMemory.signedOutInSettings.contains(agent.paneKind) {
                return ("Signed out", "signedOut", .signIn)
            }
            // (Its line under the row has the button.)
            if agent == .codex, state.connected == true, codexIsSignedOut { return ("Signed out", "connected", nil) }
            // OpenCode chats without an account (free and local models, the person's keys), so it never turns out signed
            // out: its ready row offers the accounts it can add.
            if agent.connectTarget == nil { return (readyLine(agent), "ready", agent == .opencode ? .signIn : nil) }
            if state.connected == true { return (readyLine(agent), "connected", nil) }
            return ("Not connected yet", "notConnected", .connect)
        }
    }

    /// (Agents redesign PR 1) A ready agent's line: ready, and how it signs in, in plain words.
    func readyLine(_ agent: AereAgent) -> String {
        if withOwnKey.contains(agent.paneKind) { return "✓ Ready · your API key" }
        switch agent {
        case .claudeCode: return "✓ Ready · your Claude plan"
        case .codex: return "✓ Ready · your ChatGPT sign-in"
        case .antigravity: return "✓ Ready · your Google account"
        case .copilot: return "✓ Ready · your GitHub account"
        case .opencode:
            guard let openCodeAccounts else { return "✓ Ready" }
            let accounts = openCodeAccounts.count { !$0.hasEnded }
            if accounts > 0 {
                let services = openCodeServices.map { $0 == 0 ? "" : $0 == 1 ? " · 1 service below" : " · \($0) services below" } ?? ""
                return "✓ Ready · " + (accounts == 1 ? "1 account" : "\(accounts) accounts") + services
            }
            let services = switch openCodeServices {
            case nil: ""
            case 0?: " · none yet"
            case 1?: " · 1 service"
            case let count?: " · \(count) services"
            }
            return "✓ Ready · your keys below" + services
        }
    }

    /// Refreshes per-harness default model pickers without reloading detection or Keychain state.
    func refreshModelPickers() {
        for accessory in roleModelAccessories.values { accessory.refresh(enabled: agentsOn) }
    }

    private func render() {
        let available = hasConnector
        unavailableLabel.isHidden = available
        messageLabel.isHidden = !available
        for agent in AereAgent.allCases {
            let (text, value, button) = state(of: agent)
            nameLabels[agent]?.isHidden = !available
            statusLabels[agent]?.isHidden = !available
            logos[agent]?.isHidden = !available
            let here = ["connected", "notConnected", "connectedNeedsSetup", "needsSetup", "ready", "connecting", "updating", "signedOut"].contains(value)
            accessories[agent]?.isHidden = !available || !agentsOn || !here
            roleModelAccessories[agent]?.isHidden = !(available && agentsOn && here)
            connectButtons[agent]?.isHidden = !available || button == nil
            rowViews[agent]?.isHidden = !available
            let canRemove = agentsOn && (isConnected(agent) || hasLeftovers(agent)) && working != agent
            moreButtons[agent]?.isHidden = !canRemove
            toolsButtons[agent]?.isHidden = !available || !hasTools(agent)
            rowViews[agent]?.onOpen = button == nil ? (hasTools(agent) ? { [weak self] in self?.openTools(agent) } : nil)
                                                    : { [weak self] in self?.press(agent) }
            rowViews[agent]?.onDelete = canRemove ? { [weak self] in self?.askDisconnect(agent) } : nil
            switch button {
            case .setUp?:
                connectButtons[agent]?.title = "Set it up"
                connectButtons[agent]?.setAccessibilityLabel("Set up \(agent.displayName)")
            case .signIn?:
                connectButtons[agent]?.title = agent == .opencode ? "Add account…" : "Sign in…"
                connectButtons[agent]?.setAccessibilityLabel(agent == .opencode ? "Add an account to OpenCode" : "Sign in to \(agent.displayName)")
            default:
                connectButtons[agent]?.title = "Connect"
                connectButtons[agent]?.setAccessibilityLabel("Connect \(agent.displayName)")
            }
            statusLabels[agent]?.stringValue = text
            statusLabels[agent]?.expose(value: value)
            statusLabels[agent]?.textColor = (value == "connected" || value == "ready" ? AereTheme.Swatch.ink : AereTheme.Swatch.settingsInkSecondary).nsColor
            nameLabels[agent]?.setAccessibilityValue(listing(agent).value)
        }
        keyed.update { available ? AereAgent.allCases.compactMap { rowViews[$0] } : [] }
        refreshButton.isHidden = !available
        AgentsLayout.setControls(in: self, enabled: agentsOn)
        refreshButton.isEnabled = agentsOn
        refreshModelPickers()
        // An agent that isn't here is drawn faded, as in the Agent pane (after setControls, which resets alpha).
        if agentsOn {
            for agent in AereAgent.allCases {
                let value = statusLabels[agent]?.accessibilityValue() ?? ""
                let missing = value == "notFound" || value == "notInstalled"
                nameLabels[agent]?.alphaValue = missing ? 0.5 : 1
                logos[agent]?.alphaValue = missing ? 0.45 : 1
            }
        }
        if working != nil {
            connectButtons.values.forEach { $0.isEnabled = false }
            moreButtons.values.forEach { $0.button.isEnabled = false }
        }
        relayout()
    }

    // MARK: Layout

    override func plan(width: CGFloat, apply: Bool) -> CGFloat {
        var y = headerBlock(width: width, apply: apply)
        if !hasConnector {
            let height = AgentsLayout.height(of: unavailableLabel, width: width)
            if apply { unavailableLabel.frame = NSRect(x: 0, y: y, width: width, height: height) }
            return y + height
        }
        // (2026-12-12) The automatic switch first, then one roomy row per agent: logo, name with its status under it
        // (and what Aere can't do with it, when there's something), and its button at the right. An agent's accessory
        // (Codex: the ChatGPT sign-in) sits under its row, lined up with the name.
        let rowWidth = width
        let textX: CGFloat = 42
        for agent in AereAgent.allCases {
            guard let name = nameLabels[agent], let status = statusLabels[agent], let connect = connectButtons[agent],
                  !name.isHidden else { continue }
            let connectSize = connect.intrinsicContentSize
            let connectWidth = max(connectSize.width, 104)
            let more = moreButtons[agent].flatMap { $0.isHidden ? nil : $0 }
            let moreSize = more?.intrinsicContentSize ?? .zero
            let moreRight = more == nil ? rowWidth : rowWidth - moreSize.width - 8
            let tools = toolsButtons[agent].flatMap { $0.isHidden ? nil : $0 }
            let toolsSize = tools?.intrinsicContentSize ?? .zero
            let buttonsRight = tools == nil ? moreRight : moreRight - toolsSize.width - 8
            let textRight = connect.isHidden ? buttonsRight : buttonsRight - connectWidth - 12
            let textWidth = max(40, textRight - textX)
            let nameHeight = ceil(name.fittingSize.height)
            let statusHeight = max(ceil(status.fittingSize.height), AgentsLayout.height(of: status, width: textWidth))
            let block = nameHeight + 2 + statusHeight
            let rowHeight = max(52, block + 12)
            if apply {
                logos[agent]?.frame = NSRect(x: 0, y: y + (rowHeight - 28) / 2, width: 28, height: 28)
                rowViews[agent]?.cover(NSRect(x: 0, y: y, width: rowWidth, height: rowHeight), outset: NSSize(width: 8, height: 0))
                more?.frame = NSRect(x: rowWidth - moreSize.width, y: y + (rowHeight - moreSize.height) / 2, width: moreSize.width,
                                     height: moreSize.height)
                tools?.frame = NSRect(x: moreRight - toolsSize.width, y: y + (rowHeight - toolsSize.height) / 2, width: toolsSize.width,
                                      height: toolsSize.height)
                connect.frame = NSRect(x: buttonsRight - connectWidth, y: y + (rowHeight - connectSize.height) / 2,
                                       width: connectWidth, height: connectSize.height)
                let top = y + (rowHeight - block) / 2
                name.frame = NSRect(x: textX, y: top, width: textWidth, height: nameHeight)
                status.frame = NSRect(x: textX, y: top + nameHeight + 2, width: textWidth, height: statusHeight)
            }
            y += rowHeight
            if let roleModels = roleModelAccessories[agent], !roleModels.isHidden {
                let height = roleModels.height(forWidth: rowWidth - textX)
                if apply { roleModels.frame = NSRect(x: textX, y: y - 2, width: rowWidth - textX, height: height) }
                y += height + 8
            }
            if let accessory = accessories[agent], !accessory.isHidden, let measure = accessoryHeights[agent] {
                let height = measure(rowWidth - textX)
                if apply { accessory.frame = NSRect(x: textX, y: y - 2, width: rowWidth - textX, height: height) }
                y += height > 0 ? height + 6 : 0
            }
        }
        let messageHeight = AgentsLayout.height(of: messageLabel, width: width)
        if messageHeight > 0 {
            y += 6
            if apply { messageLabel.frame = NSRect(x: 0, y: y, width: width, height: messageHeight) }
            y += messageHeight
        }
        return y
    }
}
