//
//  AgentKeysSection.swift
//  Aere Browser
//
//  (Agents redesign PR 1, 2026-12-14) Settings ▸ AI Agents ▸ "Your own keys": the keys and the address the person added
//  for agents that use them (today only OpenCode), as one table. It replaces the old "Other AI services" list, which
//  showed an empty row for every service whether it was used or not.
//
//    `aere.settings.agents.keys`                       the section
//    `aere.settings.agents.keys.note`                  what it is for, in one line
//    `aere.settings.agents.keys.profile`               "For the profile “Work”" (only when there is more than one profile)
//    `aere.settings.agents.keys.add`                   "+ Add a service" (a menu); items `aere.settings.agents.keys.add.<item>`:
//                                                      openrouter, anthropic, openai, gemini, ollama / lmstudio (only when
//                                                      Aere finds them answering on this Mac), other (any OpenAI-style address)
//    `aere.settings.agents.keys.empty`                 the one line shown while nothing was added
//    `aere.settings.agents.keys.column.<service|value|usedBy|status>`   the column titles
//    per row (<svc> = `AgentKeyService.rawValue`: openrouter, openrouterKey, anthropic, openai, gemini, local):
//      `.keys.row.<svc>` (value = svc) `.keys.service.<svc>` `.keys.value.<svc>` (masked key, "Connected" or the address)
//      `.keys.usedBy.<svc>` `.keys.status.<svc>` (value works | models:<n> | refused | notRunning | problem | checking |
//      unchecked) `.keys.menu.<svc>` ("⋯": items `.keys.change.<svc>`, `.keys.recheck.<svc>`, `.keys.remove.<svc>`)
//      `.keys.confirmRemove.<svc>` / `.keys.keepRemove.<svc>` (shown after Remove is chosen; Keep, or 6 s, takes it back)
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
    /// Live checks of the addresses, by service (an address is asked again on each load).
    private var liveChecks: [AgentKeyService: AgentServiceCheckResult] = [:]
    private var checking: Set<AgentKeyService> = []
    /// Ollama / LM Studio answering on this Mac (the menu offers them).
    private(set) var foundServers: [AgentLocalServer] = []
    private var target: AgentCredentials.Target?
    private var loadedAt: Date?
    private var generation = 0
    /// How long an armed Remove waits for its confirmation.
    static var confirmSeconds: TimeInterval = 6
    private var confirming: (service: AgentKeyService, timer: Timer)?

    let noteLabel = ScribbleLabels.body("Optional. Only for agents that use them (today, OpenCode). Keys stay in your Mac's Keychain.",
                                        size: 12, swatch: .inkSecondary)
    let profileLabel = ScribbleLabels.body("", size: 11.5, swatch: .inkSecondary)
    let addPicker = ScribbleMenuButton(identifier: "aere.settings.agents.keys.add", title: "+ Add a service")
    let emptyLabel = ScribbleLabels.body("Nothing added yet. OpenCode also finds Ollama and LM Studio on this Mac by itself.",
                                         size: 12, swatch: .inkSecondary)
    private var columnLabels: [NSTextField] = []
    private var rowViews: [AgentKeyService: KeyRowView] = [:]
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
            let label = ScribbleLabels.body(title, size: 11, swatch: .inkSecondary, weight: .semibold)
            ScribbleLabels.identify(label, "aere.settings.agents.keys.column.\(key)", label: title)
            columnLabels.append(label)
        }
        card.onAdd = { [weak self] in self?.cardAddPressed() }
        card.onSaveAnyway = { [weak self] in self?.cardAddPressed(saveAnyway: true) }
        card.onCancel = { [weak self] in self?.closeCard() }
        card.field.delegate = self
        card.addressField.delegate = self
        card.addressKeyField.delegate = self
        ([noteLabel, profileLabel, addPicker, emptyLabel, card] + columnLabels).forEach(addSubview)
        render()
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
            // Another profile: nothing shown for the old one may stay (its checks, a Remove waiting, the card).
            disarm()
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
        Task { [weak self] in
            let credentials = AgentCredentials.shared
            let rows = await credentials.keyRows(profileID: target.id)
            guard let self, self.generation == mine else { return }
            self.keyRows = rows
            self.render()
            self.onRowsChanged?(rows)
            // An address is asked again on each load; one saved with a key only from "Check again" (reading the key may
            // ask the person to confirm).
            let addresses = rows.filter { $0.service == .local && $0.info.metadata["hasKey"] != "1" }
            self.checking.formUnion(addresses.map(\.service))
            self.render()
            for row in addresses {
                let result = await credentials.recheck(row, profileID: target.id)
                guard self.generation == mine else { return }
                self.checking.remove(row.service)
                if let result { self.liveChecks[row.service] = result }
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
            disarm()
            closeCard()
        }
        super.setAgentsOn(on)
        render()
    }

    // MARK: The menu

    private func addMenu() -> NSMenu {
        let menu = NSMenu()
        guard agentsOn, target != nil, let rows = keyRows else { return menu }
        for service in AgentCredentials.addable(existing: rows) {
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

    fileprivate func rowMenu(_ service: AgentKeyService) -> NSMenu {
        let menu = NSMenu()
        let change: String = switch service {
        case .openrouter: "Connect again…"
        case .local: "Change address…"
        default: "Change key…"
        }
        menu.addItem(ClosureMenuItem(title: change, identifier: "aere.settings.agents.keys.change.\(service.rawValue)") { [weak self] in
            guard let self else { return }
            switch service {
            case .openrouter: self.openCard(.connectOpenRouter)
            case .local: self.openCard(.address(self.server(of: service)), change: true)
            default: self.openCard(.key(service, change: true))
            }
        })
        menu.addItem(ClosureMenuItem(title: "Check again", identifier: "aere.settings.agents.keys.recheck.\(service.rawValue)") { [weak self] in
            self?.recheck(service)
        })
        menu.addItem(.separator())
        menu.addItem(ClosureMenuItem(title: "Remove…", identifier: "aere.settings.agents.keys.remove.\(service.rawValue)") { [weak self] in
            self?.arm(service)
        })
        return menu
    }

    private func server(of service: AgentKeyService) -> AgentLocalServer? {
        guard let row = keyRows?.first(where: { $0.service == service }) else { return nil }
        if let label = row.info.metadata["label"] { return AgentLocalServer(rawValue: label) }
        return row.info.metadata["baseURL"].flatMap(URL.init(string:)).flatMap(AgentLocalServer.matching)
    }

    // MARK: The card

    private func openCard(_ kind: AgentKeyAddCard.Kind, change: Bool = false) {
        guard agentsOn, target != nil else { return }
        disarm()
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
            let service: AgentKeyService
            switch kind {
            case .key(let keyService, _):
                service = keyService
                outcome = await credentials.addKeyOutcome(typed, service: keyService, profileID: target.id, saveAnyway: saveAnyway)
            case .address(let server):
                service = .local
                outcome = await credentials.addAddressOutcome(typed, label: server?.rawValue ?? "other", profileID: target.id,
                                                              key: server == nil ? typedKey : nil, saveAnyway: saveAnyway,
                                                              keepsSavedKey: server == nil && keepsSavedKey)
            case .connectOpenRouter:
                service = .openrouter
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
                self.liveChecks[service] = nil
                self.closeCard()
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

    private func recheck(_ service: AgentKeyService) {
        guard agentsOn, let target, let row = keyRows?.first(where: { $0.service == service }) else { return }
        checking.insert(service)
        render()
        let mine = generation
        Task { [weak self] in
            let result = await AgentCredentials.shared.recheck(row, profileID: target.id)
            // A load (or another profile) since: its rows and checks are the ones shown now.
            guard let self, self.generation == mine, self.target == target else { return }
            self.checking.remove(service)
            if let result {
                self.liveChecks[service] = result
                if service != .local {
                    // The listing now keeps the new answer; read it back so a later load shows the same.
                    let rows = await AgentCredentials.shared.keyRows(profileID: target.id)
                    guard self.generation == mine, self.target == target else { return }
                    self.keyRows = rows
                }
            }
            self.render()
        }
    }

    private func arm(_ service: AgentKeyService) {
        disarm()
        let timer = Timer.scheduledTimer(withTimeInterval: Self.confirmSeconds, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.disarm() }
        }
        confirming = (service, timer)
        render()
    }

    private func disarm() {
        guard let confirming else { return }
        confirming.timer.invalidate()
        self.confirming = nil
        render()
    }

    fileprivate func confirmRemove(_ service: AgentKeyService) {
        guard agentsOn, let target, confirming?.service == service else { return }
        disarm()
        Task { [weak self] in
            await AgentCredentials.shared.remove(service.option, profileID: target.id)
            // Another profile is shown now: its rows and checks are left alone.
            guard let self, self.target == target else { return }
            self.liveChecks[service] = nil
            self.reload()
        }
    }

    fileprivate func keepRemove(_ service: AgentKeyService) {
        guard confirming?.service == service else { return }
        disarm()
    }

    // MARK: Drawing

    /// The words and value of a row's status.
    private func status(of row: AgentCredentials.KeyRow) -> (text: String, value: String) {
        if checking.contains(row.service) { return ("Checking…", "checking") }
        guard let result = liveChecks[row.service] ?? row.lastCheck else { return ("—", "unchecked") }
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
            profileLabel.stringValue = "For the profile “\(target.name)”, the one in your front window. Each profile keeps its own."
        } else {
            profileLabel.stringValue = ""
        }
        profileLabel.setAccessibilityHelp(target?.name ?? "")
        if keyRows != nil, target == nil {
            emptyLabel.stringValue = "Open a browser window first: keys belong to the profile you use there."
        } else {
            emptyLabel.stringValue = "Nothing added yet. OpenCode also finds Ollama and LM Studio on this Mac by itself."
        }
        emptyLabel.isHidden = !rows.isEmpty || keyRows == nil
        columnLabels.forEach { $0.isHidden = rows.isEmpty }
        let shown = Set(rows.map(\.service))
        for (service, view) in rowViews where !shown.contains(service) {
            view.removeFromSuperview()
            rowViews[service] = nil
        }
        for row in rows {
            let view = rowViews[row.service] ?? {
                let view = KeyRowView(service: row.service, owner: self)
                rowViews[row.service] = view
                addSubview(view)
                return view
            }()
            let (text, value) = status(of: row)
            view.apply(row, statusText: text, statusValue: value, confirming: confirming?.service == row.service)
        }
        AgentsLayout.setControls(in: self, enabled: agentsOn)
        addPicker.button.isEnabled = agentsOn && target != nil && keyRows != nil
        relayout()
    }

    // MARK: Layout

    override func height(forWidth width: CGFloat) -> CGFloat { plan(width: width, apply: false) }

    override func layout() {
        super.layout()
        _ = plan(width: bounds.width, apply: true)
    }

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

    private func plan(width: CGFloat, apply: Bool) -> CGFloat {
        var y: CGFloat = 0
        let addSize = addPicker.intrinsicContentSize
        let headerHeight = ceil(headerLabel.fittingSize.height)
        if apply {
            headerLabel.frame = NSRect(x: 0, y: (addSize.height - headerHeight) / 2, width: width - addSize.width - 12, height: headerHeight)
            addPicker.frame = NSRect(x: width - addSize.width, y: 0, width: addSize.width, height: addSize.height)
        }
        y += addSize.height + 4
        for label in [noteLabel, profileLabel] {
            let height = AgentsLayout.height(of: label, width: width - addSize.width - 12)
            guard height > 0 else { continue }
            if apply { label.frame = NSRect(x: 0, y: y, width: width - addSize.width - 12, height: height) }
            y += height + 4
        }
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
        let rows = (keyRows ?? []).compactMap { rowViews[$0.service] }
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
    fileprivate final class KeyRowView: NSView {
        static let height: CGFloat = 42
        let service: AgentKeyService
        weak var owner: AgentKeysSectionView?
        let nameLabel = ScribbleLabels.body("", size: 13, swatch: .ink, weight: .semibold)
        let valueLabel = AgentsLayout.valueLabel("", size: 12.5, swatch: .ink)
        let usedByLabel = ScribbleLabels.body("OpenCode", size: 12, swatch: .inkSecondary)
        let statusLabel = AgentsLayout.valueLabel("", size: 12.5, swatch: .inkSecondary, weight: .medium)
        let menuButton: ScribbleMenuButton
        let confirmButton: ScribbleNSButton
        let keepButton: ScribbleNSButton
        private var confirming = false

        init(service: AgentKeyService, owner: AgentKeysSectionView) {
            self.service = service
            self.owner = owner
            let raw = service.rawValue
            menuButton = ScribbleMenuButton(identifier: "aere.settings.agents.keys.menu.\(raw)", title: "⋯")
            confirmButton = ScribbleNSButton.make("Remove", identifier: "aere.settings.agents.keys.confirmRemove.\(raw)",
                                                  style: .primary, target: nil, action: nil)
            keepButton = ScribbleNSButton.make("Keep", identifier: "aere.settings.agents.keys.keepRemove.\(raw)", target: nil, action: nil)
            super.init(frame: .zero)
            ScribbleLabels.identify(self, "aere.settings.agents.keys.row.\(raw)", label: service.title)
            setAccessibilityValue(raw)
            ScribbleLabels.identify(nameLabel, "aere.settings.agents.keys.service.\(raw)")
            AgentsLayout.expose(valueLabel, "aere.settings.agents.keys.value.\(raw)")
            ScribbleLabels.identify(usedByLabel, "aere.settings.agents.keys.usedBy.\(raw)")
            AgentsLayout.expose(statusLabel, "aere.settings.agents.keys.status.\(raw)", value: "unchecked")
            menuButton.button.setAccessibilityLabel("More for \(service.title)")
            menuButton.menuProvider = { [weak owner] in owner?.rowMenu(service) ?? NSMenu() }
            confirmButton.target = self
            confirmButton.action = #selector(confirmPressed)
            keepButton.target = self
            keepButton.action = #selector(keepPressed)
            for label in [nameLabel, valueLabel, usedByLabel, statusLabel] { label.lineBreakMode = .byTruncatingTail }
            [nameLabel, valueLabel, usedByLabel, statusLabel, menuButton, confirmButton, keepButton].forEach(addSubview)
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

        override var isFlipped: Bool { true }

        func apply(_ row: AgentCredentials.KeyRow, statusText: String, statusValue: String, confirming: Bool) {
            self.confirming = confirming
            nameLabel.stringValue = service == .local ? row.serverTitle : service.title
            valueLabel.stringValue = row.shown
            valueLabel.expose(value: row.shown)
            valueLabel.font = service == .local ? AereTheme.nsBodyFont(size: 12.5) : NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
            statusLabel.stringValue = confirming ? "Remove it?" : statusText
            statusLabel.expose(value: statusValue)
            let good = statusValue == "works" || statusValue.hasPrefix("models:")
            let bad = statusValue == "refused" || statusValue == "notRunning"
            statusLabel.textColor = (good ? AereTheme.Swatch.ink : bad ? AereTheme.Swatch.accent : AereTheme.Swatch.inkSecondary).nsColor
            menuButton.isHidden = confirming
            confirmButton.isHidden = !confirming
            keepButton.isHidden = !confirming
            confirmButton.setAccessibilityLabel("Remove \(nameLabel.stringValue)")
            needsLayout = true
        }

        @objc private func confirmPressed() { owner?.confirmRemove(service) }
        @objc private func keepPressed() { owner?.keepRemove(service) }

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
            if confirming {
                // The two answers take the Used by / Status columns' room, right-aligned.
                let keep = keepButton.intrinsicContentSize
                let confirm = confirmButton.intrinsicContentSize
                keepButton.frame = NSRect(x: bounds.width - keep.width, y: (h - keep.height) / 2, width: keep.width, height: keep.height)
                confirmButton.frame = NSRect(x: keepButton.frame.minX - 8 - confirm.width, y: (h - confirm.height) / 2,
                                             width: confirm.width, height: confirm.height)
                usedByLabel.isHidden = true
                statusLabel.frame.size.width = max(40, min(statusLabel.frame.width, confirmButton.frame.minX - 8 - statusLabel.frame.minX))
            } else {
                usedByLabel.isHidden = false
            }
        }

        override func viewDidChangeEffectiveAppearance() {
            super.viewDidChangeEffectiveAppearance()
            needsDisplay = true
        }

        override func draw(_ dirtyRect: NSRect) {
            guard let ctx = NSGraphicsContext.current?.cgContext else { return }
            let dark = AereTheme.Swatch.isDark(effectiveAppearance)
            let points = ScribblePen.linePoints(from: CGPoint(x: 0, y: 0.5), to: CGPoint(x: bounds.width, y: 0.5),
                                                seed: AereTheme.seed(for: "keys.\(service.rawValue)"), wobble: 0.5, step: 18)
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
        /// Ollama / LM Studio (nil: any OpenAI-style address).
        case address(AgentLocalServer?)
        case connectOpenRouter
    }

    enum Busy: String { case idle, checking, waiting }

    private(set) var kind: Kind?
    var task: Task<Void, Never>?
    var onAdd: (() -> Void)?
    var onCancel: (() -> Void)?
    var onSaveAnyway: (() -> Void)?
    let titleLabel = ScribbleLabels.body("", size: 13.5, swatch: .ink, weight: .semibold)
    let bodyLabel = ScribbleLabels.body("", size: 12, swatch: .inkSecondary)
    let field = NSSecureTextField(string: "")
    let addressField = NSTextField(string: "")
    /// An optional key for an OpenAI-style address (vLLM, LiteLLM…).
    let addressKeyField = NSSecureTextField(string: "")
    private let fieldBox = AgentKeyFieldBox()
    private let keyBox = AgentKeyFieldBox()
    let saveAnywayButton: ScribbleNSButton
    let problemLabel = ScribbleLabels.body("", size: 12, swatch: .accent, weight: .medium)
    let statusLabel = AgentsLayout.valueLabel("", size: 12, swatch: .inkSecondary)
    let addButton: ScribbleNSButton
    let cancelButton: ScribbleNSButton
    private(set) var busy: Busy = .idle

    init() {
        addButton = ScribbleNSButton.make("Check and add", identifier: "aere.settings.agents.keys.cardAdd", style: .primary,
                                          target: nil, action: nil)
        cancelButton = ScribbleNSButton.make("Cancel", identifier: "aere.settings.agents.keys.cardCancel", target: nil, action: nil)
        saveAnywayButton = ScribbleNSButton.make("Save anyway", identifier: "aere.settings.agents.keys.cardSaveAnyway",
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
            bodyLabel.stringValue = "Paste your \(service.title) key. Aere checks it with \(service.provider.displayName) before saving it in your Keychain."
            field.placeholderString = service.keyPrefix.isEmpty ? "Paste a key" : "Paste a key (it starts with \(service.keyPrefix))"
        case .address(let server):
            if let server, !change {
                titleLabel.stringValue = "Add \(server.title)"
                bodyLabel.stringValue = "Aere found \(server.title) on this Mac at this address. Aere asks it for its models before adding it."
            } else {
                titleLabel.stringValue = change ? "Change the address" : "Add an OpenAI-style address"
                // (Nightly review) Only the card with a key field speaks of a key (Ollama / LM Studio have none).
                bodyLabel.stringValue = "The address of a server that speaks the OpenAI API, on this Mac or your network. Aere asks it for its models before adding it."
                    + (server == nil ? " A key is sent only over https or to this Mac." : "")
            }
        case .connectOpenRouter:
            titleLabel.stringValue = "Connect OpenRouter"
            bodyLabel.stringValue = "Opens OpenRouter in your browser to make a key for Aere, with a $10 limit that expires in 30 days. You can change both on OpenRouter."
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
