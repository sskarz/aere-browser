//
//  AgentsAllowedClientsSection.swift
//  Aere Browser
//
//  (M18 finish) Settings ▸ Agents ▸ "Allowed agents": the outside agents remembered with "Always" on the consent card
//  (`AgentBridgeConsent.allowedClients`, client id → name, in the launch's defaults suite), each with Forget…. (#1660)
//  Only agents connected through Connect can be remembered: the id is their key's `agent:<sha256>`, the name the one
//  Connect gave them; Forget drops the "Always" answer (the key stays, so the agent is still recognised and asked). (Managing
//  things) Forgetting asks first, with the question every other list uses, from the button, the right-click menu or ⌫; the
//  agent's next connection meets the consent card again. A connection that is already open keeps its session until it closes.
//
//    `aere.settings.agents.allowedClients`         the section
//    `aere.settings.agents.allowedClientsEmpty`    note while none is remembered
//    `aere.settings.agents.allowedClient.<n>`      the name (accessibility value = the client id), sorted by name, then id
//    `aere.settings.agents.forgetClient.<n>`       "Forget…"; its question is `aere.settings.agents.forgetAsk`
//

import AppKit
import Foundation

final class AgentsAllowedClientsSection: AgentsSectionView {
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    private struct Row {
        let clientID: String
        let view: KeyedItemView
        let name: AgentsValueLabel
        let forget: ScribbleNSButton
    }

    private var rows: [Row] = []
    private let keyed = KeyedItemList(markIdentifier: "aere.settings.agents.allowedClientFocusMark")
    let emptyLabel = ScribbleLabels.body("No agent is allowed without asking.", size: 12, swatch: .inkSecondary)
    let noteLabel = ScribbleLabels.body("Agents you answered \"Always\" for. Forget one and Aere asks it again next time.",
                                        size: 12, swatch: .inkSecondary)

    init() {
        super.init(title: "Agents that connect without asking", identifier: "aere.settings.agents.allowedClients")
        ScribbleLabels.identify(emptyLabel, "aere.settings.agents.allowedClientsEmpty")
        ScribbleLabels.identify(noteLabel, "aere.settings.agents.allowedClientsNote")
        AgentsLayout.wrap(emptyLabel)
        AgentsLayout.wrap(noteLabel)
        [noteLabel, emptyLabel].forEach(addSubview)
        render()
    }

    override func refresh() { render() }

    /// The remembered clients in display order (name, then id). Shown while the switch is off too (dimmed): it is the
    /// user's own list, and nothing runs to read it.
    static func orderedClients() -> [(id: String, name: String)] {
        AgentBridgeConsent.shared.allowedClients.map { (id: $0.key, name: $0.value) }
            .sorted { ($0.name.localizedLowercase, $0.id) < ($1.name.localizedLowercase, $1.id) }
    }

    func render() {
        keyed.update {
            rows.forEach { $0.view.removeFromSuperview() }
            rows = []
            makeRows(Self.orderedClients())
            return rows.map(\.view)
        }
        emptyLabel.isHidden = !rows.isEmpty
        AgentsLayout.setControls(in: self, enabled: agentsOn)
        relayout()
    }

    private func makeRows(_ clients: [(id: String, name: String)]) {
        for (index, client) in clients.enumerated() {
            let shown = client.name.isEmpty ? client.id : client.name
            let name = AgentsLayout.valueLabel(shown, size: 13, swatch: .ink, weight: .medium)
            name.lineBreakMode = .byTruncatingTail
            name.maximumNumberOfLines = 1
            AgentsLayout.expose(name, "aere.settings.agents.allowedClient.\(index)", value: client.id)
            let forget = ScribbleNSButton.make("Forget…", identifier: "aere.settings.agents.forgetClient.\(index)",
                                               target: self, action: #selector(forgetPressed(_:)))
            forget.tag = index
            forget.setAccessibilityLabel("Forget \(shown)")
            let view = KeyedItemView(itemID: client.id)
            ScribbleLabels.identify(view, "aere.settings.agents.allowedClientRow.\(index)", label: shown)
            view.onDelete = { [weak self] in self?.askForget(client.id) }
            view.itemMenu = { [weak self] in
                guard let self, self.agentsOn else { return ItemMenu() }
                return ItemMenu(delete: [.init("Forget…", "aere.menu.allowedAgent.forget") { [weak self] in self?.askForget(client.id) }])
            }
            [name, forget].forEach(view.addSubview)
            addSubview(view)
            rows.append(Row(clientID: client.id, view: view, name: name, forget: forget))
        }
    }

    @objc private func forgetPressed(_ sender: NSButton) {
        guard rows.indices.contains(sender.tag) else { return }
        askForget(rows[sender.tag].clientID)
    }

    private func askForget(_ clientID: String) {
        guard agentsOn, let row = rows.first(where: { $0.clientID == clientID }) else { return }
        ItemDeleteConfirm.ask("Forget \(row.name.stringValue)? Aere asks you again the next time it connects.",
                              identifier: "aere.settings.agents.forgetAsk", deleteTitle: "Forget", at: row.forget) { [weak self] in
            guard let self, self.agentsOn else { return }
            // forget posts AereSettings.didChangeNotification: the page refreshes every section, this one included.
            AgentBridgeConsent.shared.forget(clientID: clientID)
            self.render()
        }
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
        let noteHeight = AgentsLayout.height(of: noteLabel, width: width)
        if apply { noteLabel.frame = NSRect(x: 0, y: y, width: width, height: noteHeight) }
        y += noteHeight + 8
        if !emptyLabel.isHidden {
            let height = AgentsLayout.height(of: emptyLabel, width: width)
            if apply { emptyLabel.frame = NSRect(x: 0, y: y, width: width, height: height) }
            y += height + 6
        }
        for row in rows {
            let button = row.forget.intrinsicContentSize
            if apply {
                row.forget.frame = NSRect(x: width - button.width, y: y, width: button.width, height: button.height)
                let height = ceil(row.name.fittingSize.height)
                row.name.frame = NSRect(x: 0, y: y + (button.height - height) / 2, width: max(40, row.forget.frame.minX - 8),
                                        height: height)
                row.view.cover(NSRect(x: 0, y: y, width: width, height: button.height))
            }
            y += button.height + 6
        }
        return y
    }
}
