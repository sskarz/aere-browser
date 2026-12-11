//
//  AgentsAuditSection.swift
//  Aere Browser
//
//  (M18 Phase 4, settings-ui) Settings ▸ Agents ▸ "Audit log": what agents did, newest first. The store keeps only the
//  length / kind of anything typed, so no typed text can show here. Reads through `AgentServices.shared.audit`.
//
//    `aere.settings.agents.audit`               the section
//    `aere.settings.agents.auditUnavailable`    note while there is no source
//    `aere.settings.agents.auditEmpty`          note while the (filtered) log is empty
//    `aere.settings.agents.auditFilter`         menu: items `….all` and `….agent.<name>`
//    `aere.settings.agents.auditRow.<n>`        row n (newest first, ≤ 100 shown); value = the row's text
//    `aere.settings.agents.auditExportJSON`     the whole log as JSON Lines (`aere-agent-audit.jsonl`, from `exportAudit`)
//    `aere.settings.agents.auditExportCSV`      the filtered view as CSV (formula-neutralised cells)
//                                               (a save panel; `AgentSettingsHooks.exportDestination` under tests);
//                                               `auditExportStatus` says where it went
//    `aere.settings.agents.auditClear`          clears the WHOLE log (every profile; the store has no per-profile clear):
//                                               two presses (first arms, value "armed" for 3 s)
//

import AppKit
import Foundation

nonisolated enum AgentAuditExport {
    private static let formatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter
    }()

    static func csv(_ entries: [AgentAuditEntry]) -> Data {
        var lines = ["time,agent,session,tool,origin,outcome,detail"]
        for entry in entries {
            let cells = [formatter.string(from: entry.at), entry.agent, entry.sessionID.rawValue, entry.tool.rawValue,
                         entry.origin ?? "", entry.decision, entry.action]
            lines.append(cells.map(cell).joined(separator: ","))
        }
        return Data((lines.joined(separator: "\r\n") + "\r\n").utf8)
    }

    /// One CSV cell: quoted when needed, a leading = + - @ made harmless (a spreadsheet would run it as a formula).
    static func cell(_ text: String) -> String {
        var value = text
        if let first = value.first, "=+-@\t\r".contains(first) { value = "'" + value }
        guard value.contains(where: { $0 == "," || $0 == "\"" || $0.isNewline }) else { return value }
        return "\"" + value.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }
}

final class AgentsAuditSection: AgentsSectionView {
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    static let maxRows = 100

    private(set) var entries: [AgentAuditEntry] = []
    private var filterAgent: String?
    private var rowLabels: [NSTextField] = []
    private var hasLoaded = false
    private var loadedAt: Date?
    private var generation = 0
    private var clearTimer: Timer?
    let unavailableLabel = ScribbleLabels.body("The audit log isn't available in this build.", size: 12, swatch: .inkSecondary)
    let emptyLabel = ScribbleLabels.body("Nothing yet.", size: 12, swatch: .inkSecondary)
    let statusLabel = AgentsLayout.valueLabel()
    let filterButton = ScribbleMenuButton(identifier: "aere.settings.agents.auditFilter", title: "All agents")
    let jsonButton: ScribbleNSButton
    let csvButton: ScribbleNSButton
    let clearButton: ScribbleNSButton
    private var source: (any AgentAuditReading)? { AgentServices.shared.audit }
    /// Entries read at most (rows drawn: `maxRows`; the filter works on these).
    static let loadLimit = 500

    init() {
        jsonButton = ScribbleNSButton.make("Export JSONL", identifier: "aere.settings.agents.auditExportJSON", target: nil, action: nil)
        csvButton = ScribbleNSButton.make("Export CSV", identifier: "aere.settings.agents.auditExportCSV", target: nil, action: nil)
        clearButton = ScribbleNSButton.make("Clear all", identifier: "aere.settings.agents.auditClear", target: nil, action: nil)
        super.init(title: "Activity log", identifier: "aere.settings.agents.audit")
        jsonButton.target = self; jsonButton.action = #selector(exportJSON)
        csvButton.target = self; csvButton.action = #selector(exportCSV)
        clearButton.target = self; clearButton.action = #selector(clearPressed)
        ScribbleLabels.identify(unavailableLabel, "aere.settings.agents.auditUnavailable")
        ScribbleLabels.identify(emptyLabel, "aere.settings.agents.auditEmpty")
        AgentsLayout.wrap(unavailableLabel)
        AgentsLayout.wrap(statusLabel)
        AgentsLayout.expose(statusLabel, "aere.settings.agents.auditExportStatus", value: "")
        filterButton.menuProvider = { [weak self] in self?.filterMenu() ?? NSMenu() }
        [unavailableLabel, emptyLabel, statusLabel, filterButton, jsonButton, csvButton, clearButton].forEach(addSubview)
        render()
    }


    // MARK: Loading

    override func refresh() {
        guard agentsOn, window != nil, source != nil else { render(); return }
        if hasLoaded, let loadedAt, Date().timeIntervalSince(loadedAt) < AgentsInstalledSection.staleAfter { return }
        reload()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        refresh()
    }

    func reload() {
        guard agentsOn, let source else { render(); return }
        generation += 1
        let mine = generation
        Task { [weak self] in
            let list = await source.auditEntries(profileID: nil, before: nil, limit: Self.loadLimit)
            guard let self, self.generation == mine, self.agentsOn else { return }
            self.entries = list.sorted { $0.at > $1.at }
            self.hasLoaded = true
            self.loadedAt = Date()
            if let filter = self.filterAgent, !list.contains(where: { $0.agent == filter }) { self.filterAgent = nil }
            self.render()
        }
    }

    var filteredEntries: [AgentAuditEntry] {
        guard let filterAgent else { return entries }
        return entries.filter { $0.agent == filterAgent }
    }

    private func filterMenu() -> NSMenu {
        let menu = NSMenu()
        let all = ClosureMenuItem(title: "All agents", identifier: "aere.settings.agents.auditFilter.all") { [weak self] in
            self?.filterAgent = nil; self?.render()
        }
        all.state = filterAgent == nil ? .on : .off
        menu.addItem(all)
        for agent in Set(entries.map(\.agent)).sorted() {
            let item = ClosureMenuItem(title: agent, identifier: "aere.settings.agents.auditFilter.agent.\(agent)") { [weak self] in
                self?.filterAgent = agent; self?.render()
            }
            item.state = filterAgent == agent ? .on : .off
            menu.addItem(item)
        }
        return menu
    }

    // MARK: Rows

    static func rowText(_ entry: AgentAuditEntry) -> String {
        var parts = [entry.at.formatted(date: .abbreviated, time: .standard), entry.agent, entry.tool.rawValue]
        if let origin = entry.origin { parts.append(origin) }
        parts.append(entry.decision)
        if !entry.action.isEmpty { parts.append(entry.action) }
        return oneLine(parts.joined(separator: " · "))
    }

    /// A row is one short line whatever the entry holds: control, bidi and separator characters become spaces and
    /// the text stops at `maxRowCharacters` (a hostile or huge field can't grow the page or break its layout).
    static let maxRowCharacters = 300

    static func oneLine(_ text: String) -> String {
        var scalars = String.UnicodeScalarView()
        var count = 0
        for scalar in text.unicodeScalars {
            let category = scalar.properties.generalCategory
            if category == .control || category == .format || category == .lineSeparator || category == .paragraphSeparator {
                if scalars.last == " " { continue }
                scalars.append(" ")
            } else {
                scalars.append(scalar)
            }
            count += 1
            if count >= maxRowCharacters { scalars.append("…"); break }
        }
        return String(scalars)
    }

    private func render() {
        let available = source != nil
        unavailableLabel.isHidden = available
        for view in [filterButton, jsonButton, csvButton, clearButton] as [NSView] { view.isHidden = !available }
        statusLabel.isHidden = !available
        rowLabels.forEach { $0.removeFromSuperview() }
        rowLabels = []
        let shown = Array(filteredEntries.prefix(Self.maxRows))
        emptyLabel.isHidden = !(available && hasLoaded && shown.isEmpty)
        filterButton.title = filterAgent ?? "All agents"
        if available {
            for (index, entry) in shown.enumerated() {
                let label = ScribbleLabels.body(Self.rowText(entry), size: 11.5, swatch: .ink)
                label.lineBreakMode = .byTruncatingMiddle
                AgentsLayout.expose(label, "aere.settings.agents.auditRow.\(index)")
                addSubview(label)
                rowLabels.append(label)
            }
        }
        AgentsLayout.setControls(in: self, enabled: agentsOn)
        relayout()
    }

    override func setAgentsOn(_ on: Bool) {
        if !on, clearTimer != nil { clearTimer?.invalidate(); clearTimer = nil; disarmClear() }
        super.setAgentsOn(on)
    }

    // MARK: Export and clear

    /// The whole log as JSON Lines, read from the store when pressed (not the filtered view).
    @objc private func exportJSON() {
        guard agentsOn, let source else { return }
        Task { [weak self] in
            let data = await source.exportAudit(profileID: nil)
            self?.export(name: "aere-agent-audit.jsonl", data: data)
        }
    }

    @objc private func exportCSV() { export(name: "aere-agent-audit.csv", data: AgentAuditExport.csv(filteredEntries)) }

    private func export(name: String, data: Data) {
        guard agentsOn, source != nil else { return }
        if let hook = AgentSettingsHooks.exportDestination {
            finishExport(to: hook(name), data: data)
            return
        }
        guard let window else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = name
        panel.canCreateDirectories = true
        panel.beginSheetModal(for: window) { [weak self] response in
            MainActor.assumeIsolated { self?.finishExport(to: response == .OK ? panel.url : nil, data: data) }
        }
    }

    private func finishExport(to url: URL?, data: Data) {
        guard let url else { setStatus(""); return }
        do {
            try data.write(to: url, options: .atomic)
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
            setStatus("Saved to \(url.path).")
        } catch {
            setStatus("Couldn't save: \((error as NSError).localizedDescription)")
        }
    }

    private func setStatus(_ text: String) {
        statusLabel.stringValue = text
        statusLabel.expose(value: text)
        relayout()
    }

    @objc private func clearPressed() {
        guard agentsOn, let source else { return }
        if clearTimer != nil {
            clearTimer?.invalidate(); clearTimer = nil
            disarmClear()
            Task { [weak self] in
                await source.clearAudit(since: nil)
                self?.reload()
            }
            return
        }
        clearButton.title = "Press again to clear all"
        clearButton.setAccessibilityValue("armed")
        clearButton.invalidateIntrinsicContentSize()
        clearTimer = Timer.scheduledTimer(withTimeInterval: 3, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.clearTimer = nil
                self?.disarmClear()
                self?.relayout()
            }
        }
        relayout()
    }

    private func disarmClear() {
        clearButton.title = "Clear all"
        clearButton.setAccessibilityValue("")
        clearButton.invalidateIntrinsicContentSize()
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
        if source == nil {
            let height = AgentsLayout.height(of: unavailableLabel, width: width)
            if apply { unavailableLabel.frame = NSRect(x: 0, y: y, width: width, height: height) }
            return y + height
        }
        let json = jsonButton.intrinsicContentSize, csv = csvButton.intrinsicContentSize, clear = clearButton.intrinsicContentSize
        let filter = filterButton.intrinsicContentSize
        if apply {
            filterButton.frame = NSRect(x: 0, y: y, width: filter.width, height: filter.height)
            clearButton.frame = NSRect(x: width - clear.width, y: y, width: clear.width, height: clear.height)
            csvButton.frame = NSRect(x: clearButton.frame.minX - 8 - csv.width, y: y, width: csv.width, height: csv.height)
            jsonButton.frame = NSRect(x: csvButton.frame.minX - 8 - json.width, y: y, width: json.width, height: json.height)
        }
        y += max(filter.height, json.height) + 8
        if !emptyLabel.isHidden {
            let height = AgentsLayout.height(of: emptyLabel, width: width)
            if apply { emptyLabel.frame = NSRect(x: 0, y: y, width: width, height: height) }
            y += height + 4
        }
        for label in rowLabels {
            let height = ceil(label.fittingSize.height)
            if apply { label.frame = NSRect(x: 0, y: y, width: width, height: height) }
            y += height + 3
        }
        let statusHeight = AgentsLayout.height(of: statusLabel, width: width)
        if statusHeight > 0 {
            if apply { statusLabel.frame = NSRect(x: 0, y: y + 4, width: width, height: statusHeight) }
            y += statusHeight + 4
        }
        return y
    }
}
