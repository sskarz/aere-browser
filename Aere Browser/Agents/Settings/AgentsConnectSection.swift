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
//    `aere.settings.agents.connectMessage`           the result of the last action ("Codex is connected.", or what failed)
//    `aere.settings.agents.connectNote`              what connecting does, in one line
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

import AppKit
import Foundation

final class AgentsConnectSection: AgentsSectionView {
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    private var statuses: [AgentConnectTarget: AgentConnectTargetStatus] = [:]
    private var connectButtons: [AgentConnectTarget: ScribbleNSButton] = [:]
    private var nameLabels: [AgentConnectTarget: NSTextField] = [:]
    private var statusLabels: [AgentConnectTarget: AgentsValueLabel] = [:]
    private var logos: [AgentConnectTarget: AgentBrandLogoView] = [:]
    private(set) var autoToggle: ScribbleToggle!
    let autoLabel = ScribbleLabels.body("Connect agents automatically", size: 13, swatch: .ink, weight: .medium)
    let autoNote = ScribbleLabels.body("Aere connects every coding agent it finds on this Mac, so you never have to press Connect.",
                                       size: 11.5, swatch: .inkSecondary)
    /// Agents this page connected by itself (tests).
    private(set) var autoConnectCount = 0
    let unavailableLabel = ScribbleLabels.body("Connecting agents isn't available in this build.", size: 12, swatch: .inkSecondary)
    let messageLabel = AgentsLayout.valueLabel()
    let noteLabel = ScribbleLabels.body("Connect sets Aere up inside the agent and teaches it how to browse. "
                                        + "It still only gets the sites you allow.", size: 11.5, swatch: .inkSecondary)
    /// (Settings redesign) Agents that aren't on this Mac, in one quiet line instead of a row each.
    let missingLabel = ScribbleLabels.body("", size: 12, swatch: .inkSecondary)
    /// A view shown under an agent's row while that agent is on this Mac (the ChatGPT sign-in under Codex).
    private var accessories: [AgentConnectTarget: NSView] = [:]
    /// Measures an accessory's height for a width.
    private var accessoryHeights: [AgentConnectTarget: (CGFloat) -> CGFloat] = [:]
    /// The agent being connected right now (its row says "Connecting…").
    private var working: AgentConnectTarget?
    /// Connected agents whose Agent pane chat still needs its one-time setup (Claude Code without its adapter).
    private(set) var chatSetupNeeded: Set<AgentConnectTarget> = []
    /// (Play-test, beta 25) Agents whose settings say "connected" but whose program isn't on this Mac (Codex's config
    /// folder kept after it was removed): they aren't shown as Connected, which would contradict "Set up Codex first".
    private(set) var programMissing: Set<AgentConnectTarget> = []
    /// Tests: check for a missing program as the real app does.
    static var checksProgramInTests = false
    private static var isTestHost: Bool { AereLaunchOptions.current.isXCTestHost || AereLaunchOptions.current.isUITesting }
    /// The pane agent a connect target chats as, when it has a setup step.
    private static func paneKind(_ target: AgentConnectTarget) -> AgentPaneAgentKind? { target == .claudeCode ? .claude : nil }
    private var loadedAt: Date?
    /// Agents whose missing skill was already installed (or tried) by this page: tried once per launch.
    private var autoSkillTried: Set<AgentConnectTarget> = []
    private var hasConnector: Bool { AgentServices.shared.connectors != nil }
    /// Counts of the calls made (tests).
    private(set) var applyCount = 0
    private(set) var autoSkillCount = 0

    init() {
        super.init(title: "Your agents", identifier: "aere.settings.agents.connect")
        ScribbleLabels.identify(unavailableLabel, "aere.settings.agents.connectUnavailable")
        ScribbleLabels.identify(noteLabel, "aere.settings.agents.connectNote")
        AgentsLayout.wrap(unavailableLabel)
        AgentsLayout.wrap(noteLabel)
        AgentsLayout.wrap(messageLabel)
        AgentsLayout.expose(messageLabel, "aere.settings.agents.connectMessage", value: "")
        ScribbleLabels.identify(missingLabel, "aere.settings.agents.connectMissing")
        AgentsLayout.wrap(missingLabel)
        noteLabel.isHidden = true   // (Settings redesign) Less text: the page's note already says what agents may do.
        autoToggle = ScribbleToggle(identifier: "aere.settings.agents.autoConnect", label: "Connect agents automatically",
                                    target: self, action: #selector(autoToggled))
        AgentsLayout.wrap(autoNote)
        [unavailableLabel, messageLabel, noteLabel, missingLabel, autoToggle!, autoLabel, autoNote].forEach(addSubview)
        for target in AgentConnectTarget.allCases {
            let raw = target.rawValue
            let name = ScribbleLabels.body(target.displayName, size: 13.5, swatch: .ink, weight: .semibold)
            let status = AgentsLayout.valueLabel("", size: 11.5)
            let logo = AgentBrandLogoView(logo: AgentBrandLogo.forAgent(target.rawValue), size: 28)
            ScribbleLabels.identify(logo, "aere.settings.agents.logo.\(raw)")
            logos[target] = logo
            addSubview(logo)
            AgentsLayout.expose(status, "aere.settings.agents.connectStatus.\(raw)", value: "unknown")
            let connect = ScribbleNSButton.make("Connect", identifier: "aere.settings.agents.connect.\(raw)", target: self,
                                                action: #selector(connectPressed(_:)))
            connect.tag = Self.index(of: target)
            nameLabels[target] = name
            statusLabels[target] = status
            connectButtons[target] = connect
            [name, status, connect].forEach(addSubview)
        }
        render()
    }

    /// Shows `view` under `target`'s row whenever that agent is on this Mac.
    func setAccessory(_ view: NSView, for target: AgentConnectTarget, height: @escaping (CGFloat) -> CGFloat) {
        accessories[target]?.removeFromSuperview()
        accessories[target] = view
        accessoryHeights[target] = height
        addSubview(view)
        render()
    }

    private static func index(of target: AgentConnectTarget) -> Int { AgentConnectTarget.allCases.firstIndex(of: target) ?? 0 }
    private static func target(at tag: Int) -> AgentConnectTarget? {
        AgentConnectTarget.allCases.indices.contains(tag) ? AgentConnectTarget.allCases[tag] : nil
    }

    // MARK: Loading

    override func refresh() {
        guard agentsOn, window != nil, hasConnector else { render(); return }
        if let loadedAt, Date().timeIntervalSince(loadedAt) < AgentsInstalledSection.staleAfter { return }
        reload()
    }

    private func reload() {
        loadedAt = Date()
        Task { [weak self] in
            guard let connectors = AgentServices.shared.connectors else { return }
            let list = await connectors.targets()
            guard let self, self.agentsOn else { return }
            self.statuses = Dictionary(list.map { ($0.target, $0) }, uniquingKeysWith: { $1 })
            self.render()
            await self.installMissingSkills(connectors)
            await self.readChatSetup()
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
        for target in AgentConnectTarget.allCases where target.takesSkill && statuses[target]?.isConnected == true {
            guard !autoSkillTried.contains(target) else { continue }
            autoSkillTried.insert(target)
            guard agentsOn, AgentServices.shared.connectors === connectors else { continue }
            let present = await connectors.hasSkill(for: target)
            guard !present else { continue }
            autoSkillCount += 1
            do {
                _ = try await connectors.installSkill(for: target)
            } catch {
                setMessage("\(target.displayName) is connected, but Aere couldn't add its browsing skill: \(AgentConnectFlow.describe(error))")
            }
        }
    }

    /// Which connected agents still need their chat setup, from the same detection the Agent pane uses (so the two can
    /// never disagree).
    private func readChatSetup() async {
        guard agentsOn, let launcher = AgentPaneServices.launcher else { return }
        let choices = await launcher.choices()
        guard agentsOn else { return }
        var needed: Set<AgentConnectTarget> = []
        var missing: Set<AgentConnectTarget> = []
        // Not under tests: their launcher detects with an empty environment, so Codex always looks missing there.
        if !Self.isTestHost || Self.checksProgramInTests, statuses[.codex]?.isConnected == true, let codex = choices.first(where: { $0.kind == .codex }),
           !codex.isAvailable, codex.setupInstallsAgent {
            missing.insert(.codex)
        }
        programMissing = missing
        for target in AgentConnectTarget.allCases where statuses[target]?.isConnected == true {
            guard let kind = Self.paneKind(target), let choice = choices.first(where: { $0.kind == kind }) else { continue }
            // Only a missing part of an agent that is here; installing a new agent is the Agent pane's one press.
            if choice.needsSetup, !choice.isAvailable, !choice.setupInstallsAgent { needed.insert(target) }
        }
        chatSetupNeeded = needed
        render()
        // (Agent setup, beta 20) Not fully set up: Aere sets it up by itself, once per launch, without a press (the
        // agent being connected was the go-ahead). The Set up button stays for a retry after a failure.
        for target in AgentConnectTarget.allCases where needed.contains(target) && !Self.autoChatSetupTried.contains(target) {
            guard working == nil else { break }
            autoChatSetupCount += 1
            startChatSetup(target)
        }
    }

    /// Connected agents whose chat setup this launch already started by itself (tried once per launch).
    private static var autoChatSetupTried: Set<AgentConnectTarget> = []
    /// How many setups this page started by itself (tests).
    private(set) var autoChatSetupCount = 0
    static func resetAutoChatSetupForTests() { autoChatSetupTried = [] }

    /// Runs `target`'s chat setup with its progress in the page's message line, then says how it went.
    private func startChatSetup(_ target: AgentConnectTarget) {
        working = target
        setMessage("Setting up \(target.displayName) to chat in the Agent pane… this can take a minute.")
        render()
        Task { [weak self] in
            guard let self else { return }
            let problem = await self.runChatSetup(target)
            self.working = nil
            if let problem {
                self.setMessage(problem)
            } else {
                self.setMessage("\(target.displayName) is ready. Open the Agent pane (⇧⌘A) to chat with it.")
            }
            self.render()
        }
    }

    /// Runs `target`'s chat setup. Returns a problem in one sentence, or nil when it worked.
    private func runChatSetup(_ target: AgentConnectTarget) async -> String? {
        guard let kind = Self.paneKind(target), let launcher = AgentPaneServices.launcher else { return nil }
        Self.autoChatSetupTried.insert(target)   // A press counts: the page doesn't start another by itself this launch.
        do {
            try await launcher.setUp(kind) { [weak self] line in
                guard let self, self.working == target else { return }
                self.setMessage(line)
            }
            chatSetupNeeded.remove(target)
            return nil
        } catch {
            return AgentConnectFlow.describe(error)
        }
    }

    // MARK: Actions

    @objc private func connectPressed(_ sender: NSButton) {
        guard let target = Self.target(at: sender.tag) else { return }
        connect(target)
    }

    @objc private func autoToggled() {
        AgentConnectFlow.autoConnect = autoToggle.isOn
        if autoToggle.isOn { connectFoundAgents() }
    }

    /// "Connect agents automatically": every agent on this Mac that isn't connected yet is, one after another (each
    /// tried once per launch).
    private func connectFoundAgents() {
        guard agentsOn, AgentConnectFlow.autoConnect, working == nil, AgentServices.shared.connectors != nil else { return }
        guard let next = AgentConnectTarget.allCases.first(where: { target in
            guard let status = statuses[target] else { return false }
            return status.isInstalled && !status.isConnected && !AgentConnectFlow.autoTried.contains(target)
        }) else { return }
        AgentConnectFlow.autoTried.insert(next)
        autoConnectCount += 1
        connect(next) { [weak self] in self?.connectFoundAgents() }
    }

    /// Connects `target` (a press, or automatically), then finishes its chat setup so it's ready to chat too.
    private func connect(_ target: AgentConnectTarget, then: (() -> Void)? = nil) {
        guard agentsOn, working == nil, let connectors = AgentServices.shared.connectors else { return }
        working = target
        setMessage("")
        render()
        if statuses[target]?.isConnected == true, chatSetupNeeded.contains(target) {
            startChatSetup(target)
            return
        }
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
                let skillProblem = try await AgentConnectFlow.connect(target, using: connectors)
                self.autoSkillTried.insert(target)
                self.statuses[target] = AgentConnectTargetStatus(target: target, isInstalled: true, isConnected: true)
                // (Agent pane setup) The same press finishes the chat setup, so "Connected" also means it chats here.
                var chatProblem: String?
                if Self.paneKind(target) != nil {
                    await self.readChatSetup()
                    if self.chatSetupNeeded.contains(target) {
                        self.setMessage("Setting up \(target.displayName) to chat in the Agent pane… this can take a minute.")
                        chatProblem = await self.runChatSetup(target)
                    }
                }
                self.working = nil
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
                self.setMessage("Couldn't connect \(target.displayName): \(AgentConnectFlow.describe(error))")
                self.render()
                then?()
            }
        }
    }

    override func setAgentsOn(_ on: Bool) {
        if !on { working = nil }
        super.setAgentsOn(on)
    }

    private func setMessage(_ text: String) {
        messageLabel.stringValue = text
        messageLabel.expose(value: text)
        relayout()
    }

    // MARK: Drawing

    /// The words and accessibility value of a row's status, and whether its Connect button shows.
    private func state(of target: AgentConnectTarget) -> (text: String, value: String, canConnect: Bool) {
        if working == target {
            if statuses[target]?.isConnected == true, chatSetupNeeded.contains(target) { return ("Setting up…", "connecting", false) }
            return ("Connecting…", "connecting", false)
        }
        guard agentsOn, let status = statuses[target] else { return (agentsOn ? "Checking…" : "—", "unknown", false) }
        if status.isConnected, programMissing.contains(target) {
            return ("Not set up yet", "notInstalled", false)
        }
        if status.isConnected {
            if chatSetupNeeded.contains(target) { return ("✓ Connected · chat needs setup", "connectedNeedsSetup", true) }
            return ("✓ Connected", "connected", false)
        }
        if status.isInstalled { return ("Not connected", "notConnected", true) }
        return ("Not on this Mac", "notFound", false)
    }

    private func render() {
        let available = hasConnector
        unavailableLabel.isHidden = available
        messageLabel.isHidden = !available
        var missing: [String] = []
        for target in AgentConnectTarget.allCases {
            let (text, value, canConnect) = state(of: target)
            if value == "notFound" { missing.append(target.displayName) }
            let shown = available && value != "notFound"
            nameLabels[target]?.isHidden = !shown
            statusLabels[target]?.isHidden = !shown
            logos[target]?.isHidden = !shown
            accessories[target]?.isHidden = !shown || !agentsOn
            connectButtons[target]?.isHidden = !available || !canConnect
            connectButtons[target]?.title = value == "connectedNeedsSetup" ? "Set up" : "Connect"
            connectButtons[target]?.setAccessibilityLabel(connectButtons[target]?.title)
            statusLabels[target]?.stringValue = text
            statusLabels[target]?.expose(value: value)
            statusLabels[target]?.textColor = (value == "connected" ? AereTheme.Swatch.ink : AereTheme.Swatch.inkSecondary).nsColor
            nameLabels[target]?.alphaValue = value == "notFound" ? 0.5 : 1
        }
        missingLabel.stringValue = missing.isEmpty ? "" : "Not on this Mac: " + missing.joined(separator: ", ")
        missingLabel.isHidden = !available || missing.isEmpty
        autoToggle.isOn = AgentConnectFlow.autoConnect
        for view in [autoToggle!, autoLabel, autoNote] as [NSView] { view.isHidden = !available }
        AgentsLayout.setControls(in: self, enabled: agentsOn)
        if working != nil { connectButtons.values.forEach { $0.isEnabled = false } }
        relayout()
    }

    // MARK: Layout

    override func height(forWidth width: CGFloat) -> CGFloat { plan(width: width, apply: false) }

    override func layout() {
        super.layout()
        _ = plan(width: bounds.width, apply: true)
    }

    private func plan(width: CGFloat, apply: Bool) -> CGFloat {
        var y: CGFloat = 0
        let headerHeight = ceil(headerLabel.fittingSize.height)
        if apply { headerLabel.frame = NSRect(x: 0, y: y, width: width, height: headerHeight) }
        y += headerHeight + 8
        if !hasConnector {
            let height = AgentsLayout.height(of: unavailableLabel, width: width)
            if apply { unavailableLabel.frame = NSRect(x: 0, y: y, width: width, height: height) }
            return y + height
        }
        // (2026-12-12) The automatic switch first, then one roomy row per agent on this Mac: logo, name with its status
        // under it, and its button at the right. An agent's accessory (Codex: the ChatGPT sign-in) sits under its row,
        // lined up with the name. Agents not on this Mac are one line below.
        let rowWidth = min(width, 560)
        if !autoToggle.isHidden {
            let labelHeight = ceil(autoLabel.fittingSize.height)
            if apply {
                autoToggle.frame = NSRect(x: -3, y: y, width: 24, height: 24)
                autoLabel.frame = NSRect(x: 28, y: y + (24 - labelHeight) / 2, width: rowWidth - 28, height: labelHeight)
            }
            y += 24 + 2
            let noteHeight = AgentsLayout.height(of: autoNote, width: rowWidth - 28)
            if apply { autoNote.frame = NSRect(x: 28, y: y, width: rowWidth - 28, height: noteHeight) }
            y += noteHeight + 14
        }
        let rowHeight: CGFloat = 52
        let textX: CGFloat = 42
        for target in AgentConnectTarget.allCases {
            guard let name = nameLabels[target], let status = statusLabels[target], let connect = connectButtons[target],
                  !name.isHidden else { continue }
            if apply {
                logos[target]?.frame = NSRect(x: 0, y: y + (rowHeight - 28) / 2, width: 28, height: 28)
                let connectSize = connect.intrinsicContentSize
                let connectWidth = max(connectSize.width, 104)
                connect.frame = NSRect(x: rowWidth - connectWidth, y: y + (rowHeight - connectSize.height) / 2,
                                       width: connectWidth, height: connectSize.height)
                let textRight = connect.isHidden ? rowWidth : connect.frame.minX - 12
                let nameHeight = ceil(name.fittingSize.height)
                let statusHeight = ceil(status.fittingSize.height)
                let top = y + (rowHeight - nameHeight - statusHeight - 2) / 2
                name.frame = NSRect(x: textX, y: top, width: max(40, textRight - textX), height: nameHeight)
                status.frame = NSRect(x: textX, y: top + nameHeight + 2, width: max(40, textRight - textX), height: statusHeight)
            }
            y += rowHeight
            if let accessory = accessories[target], !accessory.isHidden, let measure = accessoryHeights[target] {
                let height = measure(rowWidth - textX)
                if apply { accessory.frame = NSRect(x: textX, y: y - 2, width: rowWidth - textX, height: height) }
                y += height + 6
            }
        }
        if !missingLabel.isHidden {
            let height = AgentsLayout.height(of: missingLabel, width: width)
            if apply { missingLabel.frame = NSRect(x: 0, y: y + 6, width: width, height: height) }
            y += height + 6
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
