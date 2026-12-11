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
//  skill (Claude Code, Codex, Gemini CLI) gets it by itself, when it is connected here and, for one connected some other
//  way, the first time the page sees it without one. A connected agent shows "Connected" and no button.
//

import AppKit
import Foundation

final class AgentsConnectSection: AgentsSectionView {
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    private var statuses: [AgentConnectTarget: AgentConnectTargetStatus] = [:]
    private var connectButtons: [AgentConnectTarget: ScribbleNSButton] = [:]
    private var nameLabels: [AgentConnectTarget: NSTextField] = [:]
    private var statusLabels: [AgentConnectTarget: AgentsValueLabel] = [:]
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
        [unavailableLabel, messageLabel, noteLabel, missingLabel].forEach(addSubview)
        for target in AgentConnectTarget.allCases {
            let raw = target.rawValue
            let name = ScribbleLabels.body(target.displayName, size: 13, swatch: .ink, weight: .medium)
            let status = AgentsLayout.valueLabel()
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
                setMessage("\(target.displayName) is connected, but Aere couldn't add its browsing skill: \(Self.describe(error))")
            }
        }
    }

    // MARK: Actions

    @objc private func connectPressed(_ sender: NSButton) {
        guard agentsOn, working == nil, let target = Self.target(at: sender.tag), let connectors = AgentServices.shared.connectors
        else { return }
        working = target
        setMessage("")
        render()
        applyCount += 1
        Task { [weak self] in
            do {
                let preview = try await connectors.preview(target)
                // Agents turned off, or the connector replaced, while the preview was read: write nothing.
                guard let self, self.agentsOn, AgentServices.shared.connectors === connectors else {
                    guard let self else { return }
                    self.working = nil
                    if self.agentsOn { self.setMessage("Settings changed while connecting \(target.displayName). Try again.") }
                    self.render()
                    return
                }
                if !preview.isAlreadyConnected { try await connectors.apply(preview) }
                var skillProblem: String?
                if target.takesSkill {
                    do { _ = try await connectors.installSkill(for: target) } catch { skillProblem = Self.describe(error) }
                }
                self.autoSkillTried.insert(target)
                self.working = nil
                if let skillProblem {
                    self.setMessage("\(target.displayName) is connected, but Aere couldn't add its browsing skill: \(skillProblem)")
                } else {
                    self.setMessage("\(target.displayName) is connected. Ask it to use Aere for anything on the web.")
                }
                self.statuses[target] = AgentConnectTargetStatus(target: target, isInstalled: true, isConnected: true)
                self.render()
                // Agents turned off or the connector replaced meanwhile: nothing more to read.
                if self.agentsOn, AgentServices.shared.connectors === connectors { self.reload() }
            } catch {
                guard let self else { return }
                self.working = nil
                self.setMessage("Couldn't connect \(target.displayName): \(Self.describe(error))")
                self.render()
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

    private static func describe(_ error: Error) -> String {
        let text = (error as? LocalizedError)?.errorDescription ?? (error as NSError).localizedDescription
        return String(text.prefix(200))
    }

    // MARK: Drawing

    /// The words and accessibility value of a row's status, and whether its Connect button shows.
    private func state(of target: AgentConnectTarget) -> (text: String, value: String, canConnect: Bool) {
        if working == target { return ("Connecting…", "connecting", false) }
        guard agentsOn, let status = statuses[target] else { return (agentsOn ? "Checking…" : "—", "unknown", false) }
        if status.isConnected { return ("✓ Connected", "connected", false) }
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
            accessories[target]?.isHidden = !shown || !agentsOn
            connectButtons[target]?.isHidden = !available || !canConnect
            statusLabels[target]?.stringValue = text
            statusLabels[target]?.expose(value: value)
            statusLabels[target]?.textColor = (value == "connected" ? AereTheme.Swatch.ink : AereTheme.Swatch.inkSecondary).nsColor
            nameLabels[target]?.alphaValue = value == "notFound" ? 0.5 : 1
        }
        missingLabel.stringValue = missing.isEmpty ? "" : "Not on this Mac: " + missing.joined(separator: ", ")
        missingLabel.isHidden = !available || missing.isEmpty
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
        // (Settings redesign) One row per agent on this Mac: name, status, and Connect at the right; an agent's
        // accessory (Codex: the ChatGPT sign-in) sits under its row. Agents not on this Mac are one line below.
        let rowHeight: CGFloat = 34
        let nameWidth = nameLabels.values.map { ceil($0.fittingSize.width) }.max() ?? 100
        let statusX = nameWidth + 24
        // The rows keep to a readable width, so each Connect stays close to the agent it belongs to.
        let rowWidth = min(width, 560)
        for target in AgentConnectTarget.allCases {
            guard let name = nameLabels[target], let status = statusLabels[target], let connect = connectButtons[target],
                  !name.isHidden else { continue }
            if apply {
                let connectSize = connect.intrinsicContentSize
                connect.frame = NSRect(x: rowWidth - connectSize.width, y: y + (rowHeight - connectSize.height) / 2,
                                       width: connectSize.width, height: connectSize.height)
                let nameHeight = ceil(name.fittingSize.height)
                name.frame = NSRect(x: 0, y: y + (rowHeight - nameHeight) / 2, width: nameWidth, height: nameHeight)
                let statusHeight = ceil(status.fittingSize.height)
                let statusRight = connect.isHidden ? rowWidth : connect.frame.minX - 8
                status.frame = NSRect(x: statusX, y: y + (rowHeight - statusHeight) / 2, width: max(40, statusRight - statusX),
                                      height: statusHeight)
            }
            y += rowHeight
            if let accessory = accessories[target], !accessory.isHidden, let measure = accessoryHeights[target] {
                let height = measure(rowWidth - statusX)
                if apply { accessory.frame = NSRect(x: statusX, y: y - 4, width: rowWidth - statusX, height: height) }
                y += height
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
