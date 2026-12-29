//
//  AgentKeysSection.swift
//  Aere Browser
//
//  (Agents redesign PR 1, 2026-12-14) Settings ▸ AI Agents ▸ "Your own keys": the keys and the address the person added
//  for agents that use them, as one table: OpenCode's services, and (2026-12-29) one key each for Claude Code, Codex and Antigravity
//  (`AgentOwnKey`). It replaces the old "Other AI services" list, which
//  showed an empty row for every service whether it was used or not.
//
//    `aere.settings.agents.keys`                       the section
//    `aere.settings.agents.keys.note`                  what it is for, in one line
//    `aere.settings.agents.keys.profile`               "For the profile “Work”" (only when there is more than one profile)
//    `aere.settings.agents.keys.add`                   "+ Add a service" (a menu); items `aere.settings.agents.keys.add.<item>`:
//                                                      openrouter, anthropic, openai, gemini, ollama / lmstudio (only when
//                                                      Aere finds them answering on this Mac), other (any OpenAI-style address), and claude, codex, antigravity (that agent's own key;
//                                                      its rows have the same words in place of <svc>)
//    `aere.settings.agents.keys.empty`                 the one line shown while nothing was added
//    `aere.settings.agents.keys.column.<service|value|usedBy|status>`   the column titles
//    per row (<svc> = `AgentKeyService.rawValue`: openrouter, openrouterKey, anthropic, openai, gemini, local):
//      `.keys.row.<svc>` (value = svc) `.keys.service.<svc>` `.keys.value.<svc>` (masked key, "Connected" or the address)
//      `.keys.usedBy.<svc>` `.keys.status.<svc>` (value works | models:<n> | refused | notRunning | problem | checking |
//      unchecked) `.keys.menu.<svc>` ("⋯": items `.keys.change.<svc>`, `.keys.recheck.<svc>`, `.keys.remove.<svc>`)
//      (Managing things) A right-click on the row shows the same menu, Return changes the key, ⌫ removes it; Remove asks
//      with the shared question `aere.settings.agents.keys.removeAsk`
//    the add card `aere.settings.agents.keys.card`: `.keys.cardTitle`, `.keys.cardBody`, `.keys.field` (a secure field
//      for a key, a plain one for an address), `.keys.cardAdd` ("Check and add" / "Connect"), `.keys.cardCancel`,
//      `.keys.cardProblem` (why it wasn't saved), `.keys.cardStatus` (value idle | checking | waiting),
//      `.keys.cardSaveAnyway` (shown only when the check couldn't tell: busy, offline, a key that may not list models),
//      `.keys.addressKey` (an optional key for an OpenAI-style address; sent only over https or to this Mac)
//
//  A row exists only for what was added. Picking a service opens the card; Aere checks the key (or asks the address for
//  its models) BEFORE saving, and a refused key or an address where nothing answers isn't saved: the card says why.
//  OpenRouter connects in the browser (its own sign-in), and its minted key is checked the same way. The storage is the
//  Accounts section's, unchanged (`AgentCredentials`, one key per service per profile, one address), so what OpenCode
//  gets at launch is what it got before. A key's status is the one its last check saved (checking it again reads the
//  key, which asks to confirm, so it happens only from "Check again"); an address is asked again whenever the page
//  loads it (no secret involved).
//  A secret is never in a label, value, help or tooltip, and the field is cleared as soon as the card closes.
//

import AereAgentKit
import AppKit
import SwiftUI
import Foundation

final class AgentKeysSectionView: AgentsSectionView, NSTextFieldDelegate {
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// Called whenever the rows change (the page tells "Your agents" how many services OpenCode has).
    var onRowsChanged: (([AgentCredentials.KeyRow]) -> Void)?
    /// The rows as last read (nil: not read yet).
    private(set) var keyRows: [AgentCredentials.KeyRow]?
    /// Live checks of the addresses, by row (an address is asked again on each load).
    private var liveChecks: [String: AgentServiceCheckResult] = [:]
    private var checking: Set<String> = []
    /// Ollama / LM Studio answering on this Mac (the menu offers them).
    private(set) var foundServers: [AgentLocalServer] = []
    /// What Codex said of its account (the page passes it on from Codex's own line: asking starts Codex).
    var codex: CodexAccountState? { didSet { if codex != oldValue, loadedAt != nil { reload() } } }
    /// Codex got a key or lost it: its line asks it again.
    var onCodexChanged: (() -> Void)?
    private var target: AgentCredentials.Target?
    private var loadedAt: Date?
    private var generation = 0
    private let keyed = KeyedItemList(markIdentifier: "aere.settings.agents.keys.focusMark")

    let noteLabel = ScribbleLabels.body("Kept in your Keychain.",
                                        size: 12, swatch: .settingsInkSecondary)
    let profileLabel = ScribbleLabels.body("", size: 12, swatch: .settingsInkSecondary)
    let addPicker = ScribbleMenuButton.flat(identifier: "aere.settings.agents.keys.add", title: "+ Add a service")
    let emptyLabel = ScribbleLabels.body("No keys yet.",
                                         size: 12, swatch: .settingsInkSecondary)
    private var columnLabels: [NSTextField] = []
    private var rowViews: [String: KeyRowView] = [:]
    let card = AgentKeyAddCard()

    init() {
        super.init(title: "Your own keys", identifier: "aere.settings.agents.keys")
        ScribbleLabels.identify(noteLabel, "aere.settings.agents.keys.note")
        ScribbleLabels.identify(profileLabel, "aere.settings.agents.keys.profile")
        ScribbleLabels.identify(emptyLabel, "aere.settings.agents.keys.empty")
        [noteLabel, profileLabel, emptyLabel].forEach(AgentsLayout.wrap)
        addPicker.button.style = .primary
        addPicker.menuProvider = { [weak self] in self?.addMenu() ?? NSMenu() }
        for (key, title) in [("service", "Service"), ("value", "Key or address"), ("usedBy", "Used by"), ("status", "Status")] {
            let label = ScribbleLabels.body(title, size: 11, swatch: .settingsInkSecondary, weight: .semibold)
            ScribbleLabels.identify(label, "aere.settings.agents.keys.column.\(key)", label: title)
            columnLabels.append(label)
        }
        NotificationCenter.default.addObserver(self, selector: #selector(ownKeyChanged), name: AgentOwnKey.didChange, object: nil)
        card.onAdd = { [weak self] in self?.cardAddPressed() }
        card.onSaveAnyway = { [weak self] in self?.cardAddPressed(saveAnyway: true) }
        card.onCancel = { [weak self] in self?.closeCard() }
        card.field.delegate = self
        card.addressField.delegate = self
        card.addressKeyField.delegate = self
        ([noteLabel, profileLabel, addPicker, emptyLabel, card] + columnLabels).forEach(addSubview)
        render()
    }

    /// Here, in an agent's sign-in sheet or from a phone.
    @objc private func ownKeyChanged(_ note: Notification) {
        guard loadedAt != nil, let kind = (note.object as? String).flatMap(AgentPaneAgentKind.init(rawValue:)) else { return }
        // Checked anew since, or gone.
        liveChecks[kind.rawValue] = nil
        if kind == .codex { onCodexChanged?() }
        reload()
    }

    // MARK: Loading

    override func refresh() {
        guard agentsOn, window != nil else { render(); return }
        if let loadedAt, Date().timeIntervalSince(loadedAt) < AgentsLayout.staleAfter, AgentCredentials.shared.target() == target {
            return
        }
        reload()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        refresh()
    }

    /// Reads the rows (no secret), asks each address for its models and looks for Ollama / LM Studio.
    func reload() {
        guard agentsOn else { render(); return }
        generation += 1
        let mine = generation
        loadedAt = Date()
        let newTarget = AgentCredentials.shared.target()
        if newTarget != target {
            // Another profile: nothing shown for the old one may stay (its checks, the question, the card).
            ItemDeleteConfirm.withdraw(askedIn: self)
            closeCard()
            liveChecks = [:]
            keyRows = nil
        }
        // Checks still running belong to an older load; this one starts its own.
        checking = []
        target = newTarget
        guard let target else {
            keyRows = []
            render()
            onRowsChanged?([])
            return
        }
        Task { [weak self, codex] in
            let credentials = AgentCredentials.shared
            let rows = await credentials.keyRows(profileID: target.id) + credentials.ownKeyRows(codex: codex)
            guard let self, self.generation == mine else { return }
            self.keyRows = rows
            self.render()
            self.onRowsChanged?(rows)
            // An address is asked again on each load; one saved with a key only from "Check again" (reading the key may
            // ask the person to confirm).
            let addresses = rows.filter { $0.service == .local && $0.info.metadata["hasKey"] != "1" }
            self.checking.formUnion(addresses.map(\.id))
            self.render()
            for row in addresses {
                let result = await credentials.recheck(row, profileID: target.id)
                guard self.generation == mine else { return }
                self.checking.remove(row.id)
                if let result { self.liveChecks[row.id] = result }
                self.render()
            }
            let found = await credentials.runningLocalServers()
            guard self.generation == mine else { return }
            self.foundServers = found
        }
    }

    override func setAgentsOn(_ on: Bool) {
        if !on {
            generation += 1   // A load still running stops at its next step.
            closeCard()
        }
        super.setAgentsOn(on)
        render()
    }

    // MARK: The menu

    private func addMenu() -> NSMenu {
        let menu = NSMenu()
        guard agentsOn, target != nil, let rows = keyRows else { return menu }
        func header(_ title: String) {
            if !menu.items.isEmpty { menu.addItem(.separator()) }
            menu.addItem(.sectionHeader(title: title))
        }
        // An agent by its name, with whose key it takes. What it does with it is in its row and its sign-in.
        let kinds = AgentOwnKey.kinds.filter { kind in !rows.contains { $0.agent == kind } }
        if !kinds.isEmpty { header("A key for one agent") }
        for kind in kinds {
            guard let service = AgentOwnKey.service(of: kind) else { continue }
            menu.addItem(ClosureMenuItem(title: "\(AereAgent(kind: kind).displayName) (\(service.title) key)…",
                                         identifier: "aere.settings.agents.keys.add.\(kind.rawValue)") { [weak self] in
                self?.openCard(.agentKey(kind, change: false))
            })
        }
        let services = AgentCredentials.addable(existing: rows.filter { $0.agent == nil })
        if !services.isEmpty { header("A service for OpenCode") }
        for service in services {
            if service == .local {
                for server in foundServers {
                    menu.addItem(ClosureMenuItem(title: "\(server.title) — found on this Mac",
                                                 identifier: "aere.settings.agents.keys.add.\(server.rawValue)") { [weak self] in
                        self?.openCard(.address(server))
                    })
                }
                menu.addItem(ClosureMenuItem(title: "Other (an OpenAI-style address)…",
                                             identifier: "aere.settings.agents.keys.add.other") { [weak self] in
                    self?.openCard(.address(nil))
                })
            } else {
                let title = service == .openrouter ? "OpenRouter (connect in your browser)…" : "\(service.title) (paste a key)…"
                menu.addItem(ClosureMenuItem(title: title, identifier: "aere.settings.agents.keys.add.\(service.rawValue)") { [weak self] in
                    self?.openCard(service == .openrouter ? .connectOpenRouter : .key(service, change: false))
                })
            }
        }
        if menu.items.isEmpty {
            let item = NSMenuItem(title: "Every service is added", action: nil, keyEquivalent: "")
            item.isEnabled = false
            menu.addItem(item)
        }
        return menu
    }

    /// The same menu from the ⋯ and from a right-click on the row.
    fileprivate func rowMenu(_ id: String) -> ItemMenu {
        guard agentsOn, let row = row(id) else { return ItemMenu() }
        let change: String = switch row.service {
        case .openrouter: "Connect again…"
        case .local: "Change address…"
        default: "Change key…"
        }
        var own: [ItemMenu.Entry] = [.action(.init(change, "aere.settings.agents.keys.change.\(id)") { [weak self] in self?.change(id) })]
        // Codex gives the key it keeps to nobody.
        if row.agent != .codex { own.append(.action(.init("Check again", "aere.settings.agents.keys.recheck.\(id)") { [weak self] in self?.recheck(id) })) }
        return ItemMenu(own: own, delete: [.init("Remove…", "aere.settings.agents.keys.remove.\(id)") { [weak self] in self?.askRemove(id) }])
    }

    private func row(_ id: String) -> AgentCredentials.KeyRow? { keyRows?.first { $0.id == id } }

    fileprivate func change(_ id: String) {
        guard let row = row(id) else { return }
        if let kind = row.agent { return openCard(.agentKey(kind, change: true)) }
        let service = row.service
        switch service {
        case .openrouter: openCard(.connectOpenRouter)
        case .local: openCard(.address(server(of: service)), change: true)
        default: openCard(.key(service, change: true))
        }
    }

    private func server(of service: AgentKeyService) -> AgentLocalServer? {
        guard let row = keyRows?.first(where: { $0.service == service }) else { return nil }
        if let label = row.info.metadata["label"] { return AgentLocalServer(rawValue: label) }
        return row.info.metadata["baseURL"].flatMap(URL.init(string:)).flatMap(AgentLocalServer.matching)
    }

    // MARK: The card

    private func openCard(_ kind: AgentKeyAddCard.Kind, change: Bool = false) {
        guard agentsOn, target != nil else { return }
        card.task?.cancel()
        card.task = nil
        var address: String?
        if case .address(let server) = kind {
            let saved = change ? keyRows?.first { $0.service == .local }?.info.metadata["baseURL"] : nil
            address = saved ?? server.map { AgentCredentials.shared.address(of: $0) }
        }
        // (Nightly review) Changing a keyed address: an empty key field keeps the saved key.
        let hasSavedKey = change && kind == .address(nil) && keyRows?.first { $0.service == .local }?.info.metadata["hasKey"] == "1"
        card.show(kind, change: change, address: address, hasSavedKey: hasSavedKey)
        relayout()
        window?.makeFirstResponder(card.activeField)
        reveal(card)
    }

    func closeCard() {
        card.task?.cancel()
        card.task = nil
        card.hide()
        relayout()
    }

    private func cardAddPressed(saveAnyway: Bool = false) {
        guard agentsOn, let target, let kind = card.kind, card.task == nil else { return }
        card.setProblem("")
        let typed = card.activeField.stringValue
        let typedKey = card.addressKeyField.stringValue
        let keepsSavedKey = card.hasSavedKey
        card.setBusy(kind == .connectOpenRouter ? .waiting : .checking)
        relayout()
        card.task = Task { [weak self] in
            let credentials = AgentCredentials.shared
            let outcome: AgentCredentials.AddOutcome
            let id: String
            switch kind {
            case .agentKey(let agent, _):
                id = agent.rawValue
                outcome = await credentials.addOwnKey(typed, of: agent, saveAnyway: saveAnyway)
            case .key(let keyService, _):
                id = keyService.rawValue
                outcome = await credentials.addKeyOutcome(typed, service: keyService, profileID: target.id, saveAnyway: saveAnyway)
            case .address(let server):
                id = AgentKeyService.local.rawValue
                outcome = await credentials.addAddressOutcome(typed, label: server?.rawValue ?? "other", profileID: target.id,
                                                              key: server == nil ? typedKey : nil, saveAnyway: saveAnyway,
                                                              keepsSavedKey: server == nil && keepsSavedKey)
            case .connectOpenRouter:
                let service = AgentKeyService.openrouter
                id = service.rawValue
                let answer = await credentials.connect(service.option, profileID: target.id)
                outcome = Task.isCancelled ? .cancelled : answer.map { .notSaved($0) } ?? .saved
            }
            guard let self, !Task.isCancelled, outcome != .cancelled else { return }
            self.card.task = nil
            self.card.setBusy(.idle)
            switch outcome {
            case .notSaved(let problem), .unsure(let problem):
                self.card.setProblem(problem, canSaveAnyway: outcome == .unsure(problem))
                self.relayout()
            case .saved, .cancelled:
                // A fresh answer replaces whatever an earlier check of this service showed (a stale "Key was refused").
                self.liveChecks[id] = nil
                self.closeCard()
                if kind.agent == .codex { self.codex = .apiKey }
                // Saved for `target`; a newer profile's load (if the window changed meanwhile) is left alone.
                if self.target == target { self.reload() }
            }
        }
    }

    func controlTextDidChange(_ obj: Notification) {
        card.setProblem("")
        relayout()
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        if selector == #selector(NSResponder.insertNewline(_:)) { cardAddPressed(); return true }
        if selector == #selector(NSResponder.cancelOperation(_:)) { closeCard(); return true }
        return false
    }

    // MARK: Row actions

    private func recheck(_ id: String) {
        guard agentsOn, let target, let row = row(id) else { return }
        checking.insert(id)
        render()
        let mine = generation
        Task { [weak self] in
            let result = await AgentCredentials.shared.recheck(row, profileID: target.id)
            // A load (or another profile) since: its rows and checks are the ones shown now.
            guard let self, self.generation == mine, self.target == target else { return }
            self.checking.remove(id)
            if let result {
                self.liveChecks[id] = result
                if row.service != .local {
                    // The listing now keeps the new answer; read it back so a later load shows the same.
                    let rows = await AgentCredentials.shared.keyRows(profileID: target.id) + AgentCredentials.shared.ownKeyRows(codex: self.codex)
                    guard self.generation == mine, self.target == target else { return }
                    self.keyRows = rows
                }
            }
            self.render()
        }
    }

    fileprivate func askRemove(_ id: String) {
        guard agentsOn, let target, let row = row(id), let view = rowViews[id] else { return }
        let service = row.service
        let question = switch (row.agent, service) {
        case (.codex?, _): "Remove Codex’s API key? Codex is signed out until you sign in with ChatGPT or add another key."
        case (let kind?, _): "Remove \(AereAgent(kind: kind).displayName)’s API key? It goes from your Mac’s Keychain, and Aere can’t show it again. New chats use \(AereAgent(kind: kind).displayName)’s own sign-in."
        case (nil, .openrouter): "Remove OpenRouter? OpenCode can’t use it until you connect it again in your browser."
        case (nil, .local): "Remove \(row.serverTitle)? OpenCode stops using this address. Nothing changes on the server itself."
        default: "Remove the \(service.title) key? It goes from your Mac’s Keychain, and Aere can’t show it again. OpenCode stops using it."
        }
        ItemDeleteConfirm.ask(question, identifier: "aere.settings.agents.keys.removeAsk", deleteTitle: "Remove", at: view.menuButton) { [weak self] in
            // (Another profile may be in front by now: its rows aren't the one that was asked about. An agent's own key is no profile's.)
            guard let self, self.agentsOn, self.target == target || row.agent != nil else { return }
            Task { [weak self] in
                if let kind = row.agent {
                    guard await AgentCredentials.shared.removeOwnKey(of: kind) else {
                        ItemUndoToast.say("\(AereAgent(kind: kind).displayName)’s key couldn’t be removed. Try again.", in: self?.window)
                        return
                    }
                    if kind == .codex { self?.codex = .signedOut }
                } else {
                    await AgentCredentials.shared.remove(service.option, profileID: target.id)
                }
                guard let self else { return }
                self.liveChecks[id] = nil
                self.reload()
            }
        }
    }

    // MARK: Drawing

    /// The words and value of a row's status.
    private func status(of row: AgentCredentials.KeyRow) -> (text: String, value: String) {
        if checking.contains(row.id) { return ("Checking…", "checking") }
        guard let result = liveChecks[row.id] ?? row.lastCheck else { return ("—", "unchecked") }
        switch result {
        case .works: return ("✓ Works", result.storedValue)
        case .models(let count): return ("✓ \(count) model\(count == 1 ? "" : "s") found", result.storedValue)
        case .refused: return (row.service == .openrouter ? "Sign-in was refused" : "Key was refused", result.storedValue)
        case .notRunning: return ("Not running", result.storedValue)
        case .problem: return ("Couldn't check", result.storedValue)
        }
    }

    private func render() {
        let rows = keyRows ?? []
        let profiles = AereAppController.shared.browserControllers.flatMap { $0.workspace.profiles.filter { !$0.isIncognito } }
        if let target, Set(profiles.map(\.id)).count > 1 {
            profileLabel.stringValue = keyRows?.contains { $0.agent == nil } == true ? "OpenCode’s are for the profile “\(target.name)”." : ""
        } else {
            profileLabel.stringValue = ""
        }
        profileLabel.setAccessibilityHelp(target?.name ?? "")
        if keyRows != nil, target == nil {
            emptyLabel.stringValue = "Open a browser window first."
        } else {
            emptyLabel.stringValue = "No keys yet."
        }
        emptyLabel.isHidden = !rows.isEmpty || keyRows == nil
        columnLabels.forEach { $0.isHidden = rows.isEmpty }
        let shown = Set(rows.map(\.id))
        keyed.update {
            for (id, view) in rowViews where !shown.contains(id) {
                view.removeFromSuperview()
                rowViews[id] = nil
            }
            return rows.map { row in
                if let view = rowViews[row.id] { return view }
                let view = KeyRowView(row, owner: self)
                rowViews[row.id] = view
                addSubview(view)
                return view
            }
        }
        for row in rows {
            let (text, value) = status(of: row)
            rowViews[row.id]?.apply(row, statusText: text, statusValue: value)
        }
        AgentsLayout.setControls(in: self, enabled: agentsOn)
        addPicker.button.isEnabled = agentsOn && target != nil && keyRows != nil
        relayout()
    }

    // MARK: Layout

    /// Column x positions and widths for a table `width` wide.
    fileprivate static func columns(width: CGFloat) -> [(x: CGFloat, width: CGFloat)] {
        let menu: CGFloat = 44
        let rest = width - menu
        let parts: [CGFloat] = [0.27, 0.31, 0.16, 0.26]
        var x: CGFloat = 0
        var result: [(CGFloat, CGFloat)] = []
        for part in parts {
            let w = floor(rest * part)
            result.append((x, w - 10))
            x += w
        }
        result.append((width - menu, menu))
        return result
    }

    override func plan(width: CGFloat, apply: Bool) -> CGFloat {
        var y = headerBlock(width: width, apply: apply)
        let addSize = addPicker.intrinsicContentSize, top = y
        if apply { addPicker.frame = NSRect(x: width - addSize.width, y: y, width: addSize.width, height: addSize.height) }
        for label in [noteLabel, profileLabel] {
            let height = AgentsLayout.height(of: label, width: width - addSize.width - 12)
            guard height > 0 else { continue }
            if apply { label.frame = NSRect(x: 0, y: y, width: width - addSize.width - 12, height: height) }
            y += height + 2
        }
        y = max(y, top + addSize.height)
        y += 8
        if !card.isHidden {
            let height = card.height(forWidth: width)
            if apply { card.frame = NSRect(x: 0, y: y, width: width, height: height) }
            y += height + 12
        }
        let emptyHeight = AgentsLayout.height(of: emptyLabel, width: width)
        if emptyHeight > 0 {
            if apply { emptyLabel.frame = NSRect(x: 0, y: y, width: width, height: emptyHeight) }
            y += emptyHeight
        }
        let rows = (keyRows ?? []).compactMap { rowViews[$0.id] }
        guard !rows.isEmpty else { return y }
        let columns = Self.columns(width: width)
        let titleHeight = ceil(columnLabels[0].fittingSize.height)
        if apply {
            for (index, label) in columnLabels.enumerated() {
                label.frame = NSRect(x: columns[index].x, y: y, width: columns[index].width, height: titleHeight)
            }
        }
        y += titleHeight + 4
        for view in rows {
            let height = KeyRowView.height
            if apply { view.frame = NSRect(x: 0, y: y, width: width, height: height) }
            y += height
        }
        return y
    }

    // MARK: A row

    /// One row of the table, drawn under a hand-drawn rule.
    fileprivate final class KeyRowView: KeyedItemView {
        static let height: CGFloat = 42
        let service: AgentKeyService
        weak var owner: AgentKeysSectionView?
        let nameLabel = ScribbleLabels.body("", size: 13, swatch: .ink, weight: .semibold)
        let valueLabel = AgentsLayout.valueLabel("", size: 12, swatch: .ink)
        let usedByLabel = ScribbleLabels.body("", size: 12, swatch: .settingsInkSecondary)
        let statusLabel = AgentsLayout.valueLabel("", size: 12, swatch: .settingsInkSecondary, weight: .medium)
        let menuButton: ScribbleMenuButton

        init(_ row: AgentCredentials.KeyRow, owner: AgentKeysSectionView) {
            let service = row.service, raw = row.id, usedBy = AereAgent(kind: row.agent ?? .opencode).displayName
            self.service = service
            self.owner = owner
            menuButton = ScribbleMenuButton.flat(identifier: "aere.settings.agents.keys.menu.\(raw)", title: "⋯")
            super.init(itemID: raw)
            usedByLabel.stringValue = usedBy
            ScribbleLabels.identify(self, "aere.settings.agents.keys.row.\(raw)", label: row.agent == nil ? service.title : "\(service.title), \(usedBy)")
            setAccessibilityValue(raw)
            ScribbleLabels.identify(nameLabel, "aere.settings.agents.keys.service.\(raw)")
            AgentsLayout.expose(valueLabel, "aere.settings.agents.keys.value.\(raw)")
            ScribbleLabels.identify(usedByLabel, "aere.settings.agents.keys.usedBy.\(raw)")
            AgentsLayout.expose(statusLabel, "aere.settings.agents.keys.status.\(raw)", value: "unchecked")
            menuButton.button.setAccessibilityLabel("More for \(service.title)" + (row.agent == nil ? "" : ", \(usedBy)"))
            menuButton.menuProvider = { [weak owner] in owner?.rowMenu(raw).build() ?? NSMenu() }
            itemMenu = { [weak owner] in owner?.rowMenu(raw) ?? ItemMenu() }
            onOpen = { [weak owner] in owner?.change(raw) }
            onDelete = { [weak owner] in owner?.askRemove(raw) }
            for label in [nameLabel, valueLabel, usedByLabel, statusLabel] { label.lineBreakMode = .byTruncatingTail }
            [nameLabel, valueLabel, usedByLabel, statusLabel, menuButton].forEach(addSubview)
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

        func apply(_ row: AgentCredentials.KeyRow, statusText: String, statusValue: String) {
            nameLabel.stringValue = service == .local ? row.serverTitle : service.title
            valueLabel.stringValue = row.shown
            valueLabel.expose(value: row.shown)
            valueLabel.font = service == .local ? AereTheme.nsBodyFont(size: 12) : NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
            statusLabel.stringValue = statusText
            statusLabel.expose(value: statusValue)
            let good = statusValue == "works" || statusValue.hasPrefix("models:")
            let bad = statusValue == "refused" || statusValue == "notRunning"
            statusLabel.textColor = (good ? AereTheme.Swatch.ink : bad ? AereTheme.Swatch.accent : AereTheme.Swatch.settingsInkSecondary).nsColor
            needsLayout = true
        }

        override func layout() {
            super.layout()
            let columns = AgentKeysSectionView.columns(width: bounds.width)
            let h = Self.height
            for (index, label) in [nameLabel, valueLabel, usedByLabel, statusLabel].enumerated() {
                let textHeight = ceil(label.fittingSize.height)
                label.frame = NSRect(x: columns[index].x, y: (h - textHeight) / 2, width: columns[index].width, height: textHeight)
            }
            let menuSize = menuButton.intrinsicContentSize
            menuButton.frame = NSRect(x: bounds.width - menuSize.width, y: (h - menuSize.height) / 2, width: menuSize.width,
                                      height: menuSize.height)
        }

        override func viewDidChangeEffectiveAppearance() {
            super.viewDidChangeEffectiveAppearance()
            needsDisplay = true
        }

        override func draw(_ dirtyRect: NSRect) {
            guard let ctx = NSGraphicsContext.current?.cgContext else { return }
            let dark = AereTheme.Swatch.isDark(effectiveAppearance)
            let points = ScribblePen.linePoints(from: CGPoint(x: 0, y: 0.5), to: CGPoint(x: bounds.width, y: 0.5),
                                                seed: AereTheme.seed(for: "keys.\(itemID)"), wobble: 0.5, step: 18)
            ctx.addPath(ScribblePen.curve(through: points).cgPath)
            ctx.setStrokeColor(AereTheme.Swatch.inkSecondary.cgColor(dark: dark).copy(alpha: 0.35) ?? AereTheme.Swatch.inkSecondary.cgColor(dark: dark))
            ctx.setLineWidth(AereTheme.hairline)
            ctx.setLineCap(.round)
            ctx.strokePath()
        }
    }
}

/// The in-page card that adds (or changes) one service: a key to paste, an address to confirm, or OpenRouter's
/// browser sign-in. Nothing is saved until the check passes.
final class AgentKeyAddCard: ScribbleDrawnView {
    enum Kind: Equatable {
        case key(AgentKeyService, change: Bool)
        /// The key one agent is signed in with (`AgentOwnKey`).
        case agentKey(AgentPaneAgentKind, change: Bool)
        /// Ollama / LM Studio (nil: any OpenAI-style address).
        case address(AgentLocalServer?)
        case connectOpenRouter

        var agent: AgentPaneAgentKind? { if case .agentKey(let kind, _) = self { kind } else { nil } }
    }

    enum Busy: String { case idle, checking, waiting }

    private(set) var kind: Kind?
    var task: Task<Void, Never>?
    var onAdd: (() -> Void)?
    var onCancel: (() -> Void)?
    var onSaveAnyway: (() -> Void)?
    let titleLabel = ScribbleLabels.body("", size: 13, swatch: .ink, weight: .semibold)
    let bodyLabel = ScribbleLabels.body("", size: 12, swatch: .settingsInkSecondary)
    let field = NSSecureTextField(string: "")
    let addressField = NSTextField(string: "")
    /// An optional key for an OpenAI-style address (vLLM, LiteLLM…).
    let addressKeyField = NSSecureTextField(string: "")
    private let fieldBox = AgentKeyFieldBox()
    private let keyBox = AgentKeyFieldBox()
    let saveAnywayButton: ScribbleNSButton
    let problemLabel = ScribbleLabels.body("", size: 12, swatch: .accent, weight: .medium)
    let statusLabel = AgentsLayout.valueLabel("", size: 12, swatch: .settingsInkSecondary)
    let addButton: ScribbleNSButton
    let cancelButton: ScribbleNSButton
    private(set) var busy: Busy = .idle

    init() {
        addButton = ScribbleNSButton.flat("Check and add", identifier: "aere.settings.agents.keys.cardAdd", style: .primary,
                                          target: nil, action: nil)
        cancelButton = ScribbleNSButton.flat("Cancel", identifier: "aere.settings.agents.keys.cardCancel", target: nil, action: nil)
        saveAnywayButton = ScribbleNSButton.flat("Save anyway", identifier: "aere.settings.agents.keys.cardSaveAnyway",
                                                 target: nil, action: nil)
        super.init(frame: .zero)
        ScribbleLabels.identify(self, "aere.settings.agents.keys.card", label: "Add a service")
        ScribbleLabels.identify(titleLabel, "aere.settings.agents.keys.cardTitle")
        ScribbleLabels.identify(bodyLabel, "aere.settings.agents.keys.cardBody")
        ScribbleLabels.identify(problemLabel, "aere.settings.agents.keys.cardProblem")
        problemLabel.setAccessibilityElement(true)
        AgentsLayout.expose(statusLabel, "aere.settings.agents.keys.cardStatus", value: Busy.idle.rawValue)
        [titleLabel, bodyLabel, problemLabel, statusLabel].forEach(AgentsLayout.wrap)
        ScribbleLabels.makePlain(field, font: AereTheme.nsBodyFont(size: 14), multiline: false, placeholder: "Paste a key")
        ScribbleLabels.makePlain(addressField, font: AereTheme.nsBodyFont(size: 14), multiline: false,
                                 placeholder: "http://127.0.0.1:11434")
        // Both fields share one id: tests (and people) type into whichever the card shows.
        fieldBox.addSubview(field)
        fieldBox.addSubview(addressField)
        ScribbleLabels.makePlain(addressKeyField, font: AereTheme.nsBodyFont(size: 14), multiline: false,
                                 placeholder: "Key, if the server wants one (optional)")
        ScribbleLabels.identify(addressKeyField, "aere.settings.agents.keys.addressKey", label: "Key for this address (optional)")
        keyBox.addSubview(addressKeyField)
        saveAnywayButton.target = self
        saveAnywayButton.action = #selector(saveAnywayPressed)
        saveAnywayButton.isHidden = true
        addButton.target = self
        addButton.action = #selector(addPressed)
        cancelButton.target = self
        cancelButton.action = #selector(cancelPressed)
        [titleLabel, bodyLabel, fieldBox, keyBox, problemLabel, statusLabel, addButton, cancelButton, saveAnywayButton].forEach(addSubview)
        isHidden = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }

    /// The field the card shows now.
    var activeField: NSTextField {
        if case .address = kind { return addressField }
        return field
    }

    /// (Nightly review) The address being changed has a saved key: leaving the key field empty keeps it.
    private(set) var hasSavedKey = false

    func show(_ kind: Kind, change: Bool, address: String?, hasSavedKey: Bool = false) {
        self.kind = kind
        self.hasSavedKey = hasSavedKey
        field.stringValue = ""
        addressField.stringValue = address ?? ""
        addressKeyField.stringValue = ""
        addressKeyField.placeholderString = hasSavedKey ? "Saved key kept (type to replace)" : "Key, if the server wants one (optional)"
        setProblem("")
        setBusy(.idle)
        switch kind {
        case .key(let service, let changing):
            titleLabel.stringValue = changing ? "Change your \(service.title) key" : "Add \(service.title)"
            bodyLabel.stringValue = "Checked with \(service.provider.displayName), then kept in your Keychain."
            field.placeholderString = service.keyPrefix.isEmpty ? "Paste a key" : "Paste a key (it starts with \(service.keyPrefix))"
        case .agentKey(let kind, let changing):
            let name = AereAgent(kind: kind).displayName, service = AgentOwnKey.service(of: kind)
            titleLabel.stringValue = changing ? "Change \(name)’s API key" : "Use \(name) with your API key"
            bodyLabel.stringValue = AgentOwnKeyWords.about(kind)
            field.placeholderString = service.flatMap { $0.keyPrefix.isEmpty ? nil : "Paste a key (it starts with \($0.keyPrefix))" } ?? "Paste a key"
        case .address(let server):
            if let server, !change {
                titleLabel.stringValue = "Add \(server.title)"
                bodyLabel.stringValue = "Found on this Mac."
            } else {
                titleLabel.stringValue = change ? "Change the address" : "Add an OpenAI-style address"
                // (Nightly review) Only the card with a key field speaks of a key (Ollama / LM Studio have none).
                bodyLabel.stringValue = server == nil ? "A key is sent only over https or to this Mac." : ""
            }
        case .connectOpenRouter:
            titleLabel.stringValue = "Connect OpenRouter"
            bodyLabel.stringValue = "Makes a key for Aere in your browser: $10 limit, expires in 30 days."
        }
        let usesField = kind != .connectOpenRouter
        fieldBox.isHidden = !usesField
        keyBox.isHidden = kind != .address(nil)
        field.isHidden = activeField !== field
        addressField.isHidden = activeField !== addressField
        ScribbleLabels.identify(field, field.isHidden ? "aere.settings.agents.keys.fieldHidden" : "aere.settings.agents.keys.field",
                                label: "Key")
        ScribbleLabels.identify(addressField, addressField.isHidden ? "aere.settings.agents.keys.addressHidden" : "aere.settings.agents.keys.field",
                                label: "Address")
        addButton.title = kind == .connectOpenRouter ? "Connect" : "Check and add"
        addButton.setAccessibilityLabel(addButton.title)
        isHidden = false
        needsLayout = true
        needsDisplay = true
    }

    func hide() {
        isHidden = true
        kind = nil
        field.stringValue = ""
        addressField.stringValue = ""
        addressKeyField.stringValue = ""
        setProblem("")
        setBusy(.idle)
    }

    func setProblem(_ text: String, canSaveAnyway: Bool = false) {
        problemLabel.stringValue = text
        problemLabel.setAccessibilityValue(text)
        saveAnywayButton.isHidden = !canSaveAnyway || text.isEmpty
        needsLayout = true
    }

    func setBusy(_ busy: Busy) {
        self.busy = busy
        statusLabel.stringValue = switch busy {
        case .idle: ""
        case .checking: "Checking…"
        case .waiting: "Waiting for the browser… finish connecting there."
        }
        statusLabel.expose(value: busy.rawValue)
        addButton.isEnabled = busy == .idle
        saveAnywayButton.isEnabled = busy == .idle
        field.isEnabled = busy == .idle
        addressField.isEnabled = busy == .idle
        addressKeyField.isEnabled = busy == .idle
        needsLayout = true
    }

    @objc private func addPressed() { onAdd?() }
    @objc private func saveAnywayPressed() { onSaveAnyway?() }
    @objc private func cancelPressed() { onCancel?() }

    override func cancelOperation(_ sender: Any?) { onCancel?() }

    // MARK: Layout

    private let pad: CGFloat = 14

    func height(forWidth width: CGFloat) -> CGFloat { isHidden ? 0 : plan(width: width, apply: false) }

    override func layout() {
        super.layout()
        _ = plan(width: bounds.width, apply: true)
    }

    private func plan(width: CGFloat, apply: Bool) -> CGFloat {
        let inner = width - 2 * pad - AereTheme.shadowOffset
        var y = pad
        for label in [titleLabel, bodyLabel] {
            let height = AgentsLayout.height(of: label, width: inner)
            guard height > 0 else { continue }
            if apply { label.frame = NSRect(x: pad, y: y, width: inner, height: height) }
            y += height + 6
        }
        y += 2
        let add = addButton.intrinsicContentSize
        let cancel = cancelButton.intrinsicContentSize
        let buttons = add.width + 8 + cancel.width
        if !fieldBox.isHidden {
            if apply {
                fieldBox.frame = NSRect(x: pad, y: y + (add.height - 32) / 2, width: max(120, inner - buttons - 12), height: 32)
            }
        }
        if apply {
            cancelButton.frame = NSRect(x: pad + inner - cancel.width, y: y, width: cancel.width, height: cancel.height)
            addButton.frame = NSRect(x: cancelButton.frame.minX - 8 - add.width, y: y, width: add.width, height: add.height)
        }
        y += add.height + 6
        if !keyBox.isHidden {
            if apply { keyBox.frame = NSRect(x: pad, y: y, width: max(120, inner - buttons - 12), height: 32) }
            y += 32 + 6
        }
        for label in [statusLabel, problemLabel] {
            let height = AgentsLayout.height(of: label, width: inner)
            guard height > 0 else { continue }
            if apply { label.frame = NSRect(x: pad, y: y, width: inner, height: height) }
            y += height + 4
        }
        if !saveAnywayButton.isHidden {
            let size = saveAnywayButton.intrinsicContentSize
            if apply { saveAnywayButton.frame = NSRect(x: pad, y: y + 2, width: size.width, height: size.height) }
            y += size.height + 6
        }
        return y + pad - 4 + AereTheme.shadowOffset
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        let shadow = AereTheme.shadowOffset
        ScribbleCardPainter.drawCard(ctx, rect: NSRect(x: 2, y: 2, width: bounds.width - 4 - shadow, height: bounds.height - 4 - shadow),
                                     seed: AereTheme.seed(for: "aere.settings.agents.keys.card"), dark: dark)
    }
}

/// The Scribble box around the card's field (a key or an address).
private final class AgentKeyFieldBox: ScribbleDrawnView {
    override var isFlipped: Bool { true }

    override func layout() {
        super.layout()
        for field in subviews {
            let height = field.fittingSize.height
            field.frame = NSRect(x: 10, y: (bounds.height - height) / 2, width: bounds.width - 20, height: height)
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        ScribbleCardPainter.drawCard(ctx, rect: bounds.insetBy(dx: 1, dy: 1), seed: AereTheme.seed(for: "aere.settings.agents.keys.field"),
                                     dark: dark, radius: 8, offset: 0, face: .paper, lineWidth: AereTheme.hairline, wobble: 0.4)
    }
}
