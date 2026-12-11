//
//  AgentsConnectSection.swift
//  Aere Browser
//
//  (M18 Phase 4, settings-ui) Settings ▸ Agents ▸ "Connect": one-click setup of Aere in each coding agent, through
//  `AgentServices.shared.connectors` (the bridge's `AgentConnecting`).
//    `aere.settings.agents.connect`                  the section
//    `aere.settings.agents.connectUnavailable`       note while there is no connector ("Connect isn't available in this build")
//    `aere.settings.agents.connectStatus.<target>`   value: connected | notConnected | notFound | unknown
//    `aere.settings.agents.connect.<target>`         "Connect…" → preview card (nothing is written yet)
//    `aere.settings.agents.installSkill.<target>`    "Install skill" → `installSkill(for:)`
//    `aere.settings.agents.connectCard`              the preview: `connectPath` (file or command), `connectChange` (the lines),
//                                                    `connectError`; `connectConfirm` calls `apply` once, `connectCancel` doesn't
//    `aere.settings.agents.connectMessage`           the result of the last action (skill path, "Connected", …)
//  The card ignores its buttons for its first 0.5 s. Errors show inline in the card, never in an alert.
//

import AppKit
import Foundation

final class AgentsConnectSection: AgentsSectionView {
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    private var statuses: [AgentConnectTarget: AgentConnectTargetStatus] = [:]
    private var connectButtons: [AgentConnectTarget: ScribbleNSButton] = [:]
    private var skillButtons: [AgentConnectTarget: ScribbleNSButton] = [:]
    private var nameLabels: [AgentConnectTarget: NSTextField] = [:]
    private var statusLabels: [AgentConnectTarget: AgentsValueLabel] = [:]
    let unavailableLabel = ScribbleLabels.body("Connect isn't available in this build.", size: 12, swatch: .inkSecondary)
    let messageLabel = AgentsLayout.valueLabel()
    let card: AgentsInlineCardView
    private var pending: AgentConnectPreview?
    /// The connector that made `pending`: the preview is applied by that one only (the slot can change while the card is open).
    private var pendingConnector: (any AgentConnecting)?
    private var isWorking = false
    private var loadedAt: Date?
    private var hasConnector: Bool { AgentServices.shared.connectors != nil }
    /// Counts of the calls made (tests).
    private(set) var applyCount = 0

    init() {
        card = AgentsInlineCardView(identifier: "aere.settings.agents.connectCard", primaryID: "aere.settings.agents.connectConfirm",
                                    primaryTitle: "Connect", secondaryID: "aere.settings.agents.connectCancel",
                                    secondaryTitle: "Cancel")
        super.init(title: "Connect", identifier: "aere.settings.agents.connect")
        ScribbleLabels.identify(unavailableLabel, "aere.settings.agents.connectUnavailable")
        AgentsLayout.wrap(unavailableLabel)
        AgentsLayout.wrap(messageLabel)
        AgentsLayout.expose(messageLabel, "aere.settings.agents.connectMessage", value: "")
        ScribbleLabels.identify(card.bodyLabel, "aere.settings.agents.connectPath")
        ScribbleLabels.identify(card.detailLabel, "aere.settings.agents.connectChange")
        ScribbleLabels.identify(card.errorLabel, "aere.settings.agents.connectError")
        for label in [card.bodyLabel, card.detailLabel, card.errorLabel] { label.setAccessibilityElement(true) }
        card.onPrimary = { [weak self] in self?.confirm() }
        card.onSecondary = { [weak self] in self?.cancel() }
        [unavailableLabel, messageLabel, card].forEach(addSubview)
        for target in AgentConnectTarget.allCases {
            let raw = target.rawValue
            let name = ScribbleLabels.body(target.displayName, size: 13, swatch: .ink, weight: .medium)
            let status = AgentsLayout.valueLabel()
            AgentsLayout.expose(status, "aere.settings.agents.connectStatus.\(raw)", value: "unknown")
            let connect = ScribbleNSButton.make("Connect…", identifier: "aere.settings.agents.connect.\(raw)", target: self,
                                                action: #selector(connectPressed(_:)))
            let skill = ScribbleNSButton.make("Install skill", identifier: "aere.settings.agents.installSkill.\(raw)", target: self,
                                              action: #selector(skillPressed(_:)))
            connect.tag = Self.index(of: target)
            skill.tag = connect.tag
            nameLabels[target] = name
            statusLabels[target] = status
            connectButtons[target] = connect
            skillButtons[target] = skill
            [name, status, connect, skill].forEach(addSubview)
        }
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
        loadedAt = Date()
        Task { [weak self] in
            guard let connectors = AgentServices.shared.connectors else { return }
            let list = await connectors.targets()
            guard let self, self.agentsOn else { return }
            self.statuses = Dictionary(list.map { ($0.target, $0) }, uniquingKeysWith: { $1 })
            self.render()
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        refresh()
    }

    // MARK: Actions

    @objc private func connectPressed(_ sender: NSButton) {
        guard agentsOn, !isWorking, let target = Self.target(at: sender.tag), let connectors = AgentServices.shared.connectors else { return }
        isWorking = true
        card.errorLabel.stringValue = ""
        Task { [weak self] in
            do {
                let preview = try await connectors.preview(target)
                guard let self else { return }
                self.isWorking = false
                // Agents turned off, or another connector installed, while the preview was being made: no card.
                guard self.agentsOn, AgentServices.shared.connectors === connectors else { return }
                self.pendingConnector = connectors
                self.show(preview)
            } catch {
                guard let self else { return }
                self.isWorking = false
                self.setMessage("Couldn't prepare \(target.displayName): \(Self.describe(error))")
            }
        }
    }

    private func show(_ preview: AgentConnectPreview) {
        pending = preview
        card.titleLabel.stringValue = "Connect \(preview.target.displayName)"
        card.titleLabel.setAccessibilityLabel(card.titleLabel.stringValue)
        if let path = preview.filePath {
            card.bodyLabel.stringValue = "Aere adds itself to \(path)."
        } else if let command = preview.command {
            card.bodyLabel.stringValue = "Aere runs: " + command.joined(separator: " ")
        } else {
            card.bodyLabel.stringValue = "Aere changes your \(preview.target.displayName) setup."
        }
        card.bodyLabel.setAccessibilityValue(card.bodyLabel.stringValue)
        card.detailLabel.stringValue = preview.changeText
        card.detailLabel.setAccessibilityValue(preview.changeText)
        card.errorLabel.stringValue = ""
        card.primaryButton.isEnabled = !preview.isAlreadyConnected
        if preview.isAlreadyConnected { card.bodyLabel.stringValue += " Already set up: nothing to change." }
        card.present()
        relayout()
        reveal(card)
    }

    private func confirm() {
        guard agentsOn, !isWorking, let preview = pending, !preview.isAlreadyConnected, let connectors = pendingConnector else { return }
        guard AgentServices.shared.connectors === connectors else {
            dropPending()
            setMessage("Connect changed while the card was open. Press Connect… again.")
            return
        }
        isWorking = true
        card.primaryButton.isEnabled = false
        applyCount += 1
        Task { [weak self] in
            do {
                try await connectors.apply(preview)
                guard let self else { return }
                self.isWorking = false
                self.pending = nil
                self.pendingConnector = nil
                self.card.dismiss()
                self.loadedAt = nil
                self.setMessage("\(preview.target.displayName) is connected.")
                self.refresh()
            } catch {
                guard let self else { return }
                self.isWorking = false
                self.card.primaryButton.isEnabled = true
                self.card.errorLabel.stringValue = "Couldn't connect: \(Self.describe(error))"
                self.card.errorLabel.setAccessibilityValue(self.card.errorLabel.stringValue)
                // The card was dismissed (Esc) while the change ran: the failure must still be seen.
                if self.card.isHidden { self.setMessage("Couldn't connect \(preview.target.displayName): \(Self.describe(error))") }
                self.relayout()
            }
        }
        relayout()
    }

    private func cancel() {
        dropPending()
        relayout()
    }

    private func dropPending() {
        pending = nil
        pendingConnector = nil
        card.dismiss()
    }

    override func setAgentsOn(_ on: Bool) {
        if !on { dropPending() }
        super.setAgentsOn(on)
    }

    @objc private func skillPressed(_ sender: NSButton) {
        guard agentsOn, !isWorking, let target = Self.target(at: sender.tag), let connectors = AgentServices.shared.connectors else { return }
        isWorking = true
        Task { [weak self] in
            do {
                let path = try await connectors.installSkill(for: target)
                self?.isWorking = false
                self?.setMessage("Skill for \(target.displayName) written to \(path).")
            } catch {
                self?.isWorking = false
                self?.setMessage("Couldn't install the skill for \(target.displayName): \(Self.describe(error))")
            }
        }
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

    private func render() {
        let available = hasConnector
        unavailableLabel.isHidden = available
        messageLabel.isHidden = !available
        for target in AgentConnectTarget.allCases {
            let status = statuses[target]
            let visible = available
            nameLabels[target]?.isHidden = !visible
            statusLabels[target]?.isHidden = !visible
            connectButtons[target]?.isHidden = !visible
            skillButtons[target]?.isHidden = !visible
            let (text, value): (String, String) = {
                guard let status else { return ("", "unknown") }
                if status.isConnected { return ("Connected", "connected") }
                if status.isInstalled { return ("Not connected", "notConnected") }
                return ("Not found on this Mac", "notFound")
            }()
            statusLabels[target]?.stringValue = text
            statusLabels[target]?.expose(value: value)
        }
        if !available { dropPending() }
        AgentsLayout.setControls(in: self, enabled: agentsOn)
        if let pending, pending.isAlreadyConnected || isWorking { card.primaryButton.isEnabled = false }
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
        for target in AgentConnectTarget.allCases {
            guard let name = nameLabels[target], let status = statusLabels[target], let connect = connectButtons[target],
                  let skill = skillButtons[target] else { continue }
            let connectSize = connect.intrinsicContentSize
            let skillSize = skill.intrinsicContentSize
            if apply {
                connect.frame = NSRect(x: width - connectSize.width, y: y, width: connectSize.width, height: connectSize.height)
                skill.frame = NSRect(x: connect.frame.minX - 8 - skillSize.width, y: y, width: skillSize.width, height: skillSize.height)
                name.frame = NSRect(x: 0, y: y + (connectSize.height - ceil(name.fittingSize.height)) / 2, width: 150,
                                    height: ceil(name.fittingSize.height))
                let statusX: CGFloat = 156
                status.frame = NSRect(x: statusX, y: y + (connectSize.height - ceil(status.fittingSize.height)) / 2,
                                      width: max(40, skill.frame.minX - 8 - statusX), height: ceil(status.fittingSize.height))
            }
            y += connectSize.height + 6
        }
        if !card.isHidden {
            let height = card.height(forWidth: width)
            if apply { card.frame = NSRect(x: 0, y: y, width: width, height: height) }
            y += height + 8
        }
        let messageHeight = AgentsLayout.height(of: messageLabel, width: width)
        if apply { messageLabel.frame = NSRect(x: 0, y: y, width: width, height: messageHeight) }
        return y + messageHeight
    }
}
