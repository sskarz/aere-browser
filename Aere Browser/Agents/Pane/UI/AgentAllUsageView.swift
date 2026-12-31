//
//  AgentAllUsageView.swift
//  Aere Browser
//
//  Mac `All agents` plan usage view (local + remote Macs) and Settings ▸ AI Agents entry row.
//  Reuses `RemoteHostUsage`, `RemoteMachineLink`, `RemoteUsage`, and `ProjectTokenRollup` so local
//  and remote Macs show the exact same live/cached 5-hour/weekly plan limits and normalized token totals.
//

import AereAgentKit
import AppKit
import Foundation

// MARK: - Settings subpage

final class AgentUsageSettingsPageView: SettingsFormView {
    /// Selected Mac (`nil` = this Mac; UUID = a machine in `RemoteMachines.shared.list`).
    static var selectedMachineID: UUID?

    /// Opens Settings ▸ AI Agents ▸ Usage, optionally pre-selecting a remote Mac.
    static func open(machineID: UUID? = nil) {
        selectedMachineID = machineID
        if let testOpen { return testOpen(machineID) }
        let tabs = AereAppController.shared.showSettings().tabsView
        tabs.select("usage", animated: true)
    }

    /// Tests: intercepts opening Settings ▸ Usage.
    static var testOpen: ((UUID?) -> Void)?

    private(set) var machineID: UUID?
    let refreshButton: ScribbleNSButton
    private let switcherBlock = AgentUsageMacSwitcherBlock()
    private var observers: [NSObjectProtocol] = []
    private var tickTimer: Timer?
    private var lastRequestedAt: [String: Date] = [:]

    override var pageTitle: String? { "Usage" }
    override var headerControls: [NSView] { [refreshButton] }

    override init(frame frameRect: NSRect) {
        machineID = Self.selectedMachineID
        refreshButton = ScribbleNSButton.flat("Refresh", identifier: "aere.settings.usage.refresh", target: nil, action: nil)
        super.init(frame: frameRect)
        ScribbleLabels.identify(self, "aere.settings.page.usage", label: "Usage")
        refreshButton.target = self
        refreshButton.action = #selector(refreshPressed)
        switcherBlock.onSelect = { [weak self] id in self?.selectMachine(id) }
        setTop([switcherBlock])
        installObservers()
        reloadUI()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    isolated deinit {
        observers.forEach(NotificationCenter.default.removeObserver)
        tickTimer?.invalidate()
        tickTimer = nil
    }

    private func installObservers() {
        let center = NotificationCenter.default
        let names: [Notification.Name] = [
            RemoteHostUsage.didChange,
            RemoteMachineLink.usageDidChange,
            RemoteMachines.didChange,
            ProjectSpaces.didChangeNotification,
            AgentPaneSignInMemory.didChange,
        ]
        for name in names {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.reloadUI() }
            })
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        tickTimer?.invalidate()
        tickTimer = nil
        if window != nil {
            if Self.selectedMachineID != machineID {
                machineID = Self.selectedMachineID
            }
            reloadUI()
            requestUsageIfStale()
            let timer = Timer(timeInterval: 60, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.reloadUI() }
            }
            RunLoop.main.add(timer, forMode: .common)
            tickTimer = timer
        }
    }

    func selectMachine(_ id: UUID?) {
        machineID = id
        Self.selectedMachineID = id
        reloadUI()
        requestUsageIfStale()
    }

    @objc private func refreshPressed() {
        let key = machineID?.uuidString ?? "local"
        lastRequestedAt[key] = Date()
        if let machineID {
            RemoteMachines.shared.link(machineID)?.requestUsage()
        } else {
            Task { await RemoteHostUsage.askAgents(forLocalUI: true) }
        }
        reloadUI()
    }

    private func requestUsageIfStale() {
        guard window != nil else { return }
        let key = machineID?.uuidString ?? "local"
        if let last = lastRequestedAt[key], Date().timeIntervalSince(last) < 60 { return }
        lastRequestedAt[key] = Date()
        if let machineID {
            RemoteMachines.shared.link(machineID)?.requestUsage()
        } else {
            Task { await RemoteHostUsage.askAgents(forLocalUI: true) }
        }
    }

    override func refresh() {
        if Self.selectedMachineID != machineID {
            machineID = Self.selectedMachineID
        }
        reloadUI()
    }

    /// Snapshot of all harness usages for the currently selected Mac (used by UI and unit tests).
    struct HarnessEntry: Equatable {
        var kind: String
        var name: String
        var usage: RemoteUsage
    }

    func currentEntries() -> [HarnessEntry] {
        if let machineID {
            return Self.remoteEntries(for: machineID)
        }
        return Self.localEntries()
    }

    static func localEntries() -> [HarnessEntry] {
        let readyKinds = Set(RemoteHostProjects.ready.map(\.kind))
        let signedOut = AgentPaneSignInMemory.signedOutInSettings.union(RemoteHostOptions.explicitlySignedOut)
        return AgentPaneAgentKind.allCases.compactMap { kind in
            let cached = RemoteHostUsage.limits(of: kind)
            guard readyKinds.contains(kind) || signedOut.contains(kind) || cached != nil else { return nil }
            let usage = cached ?? RemoteUsage(agent: kind.rawValue)
            return HarnessEntry(kind: kind.rawValue, name: AereAgent(kind: kind).displayName, usage: usage)
        }
    }

    static func sanitized(_ usage: RemoteUsage, agentIsSignedOut: Bool = false) -> RemoteUsage {
        var copy = usage
        if agentIsSignedOut || copy.needsSignIn == true {
            copy.needsSignIn = true
            copy.plan = nil
            copy.limits = []
            copy.isComing = nil
        }
        return copy
    }

    static func remoteEntries(for machineID: UUID) -> [HarnessEntry] {
        guard let link = RemoteMachines.shared.link(machineID) else { return [] }
        let agents = link.agents ?? []
        var seen = Set<String>()
        var entries: [HarnessEntry] = []
        for agent in agents {
            seen.insert(agent.kind)
            let usage = sanitized(link.limits(for: agent.kind) ?? RemoteUsage(agent: agent.kind), agentIsSignedOut: agent.isSignedOut == true)
            entries.append(HarnessEntry(kind: agent.kind, name: agent.name, usage: usage))
        }
        for (key, usage) in link.usage where usage.chat == nil && !seen.contains(key) {
            let name = AgentPaneAgentKind(rawValue: key).map { AereAgent(kind: $0).displayName } ?? key.capitalized
            entries.append(HarnessEntry(kind: key, name: name, usage: sanitized(usage)))
        }
        return entries
    }

    func currentTokenTotals() -> RemoteUsage.TokenTotals {
        if let machineID {
            guard let link = RemoteMachines.shared.link(machineID) else { return .zero }
            return RemoteUsage.TokenTotals.sum(link.shownProjects.compactMap(\.tokenTotals))
        }
        return ProjectTokenRollup.allProjectsTotals()
    }

    func reloadUI(now: Date = Date()) {
        let machines = RemoteMachines.shared.list
        if let id = machineID, !machines.contains(where: { $0.id == id }) {
            machineID = nil
            Self.selectedMachineID = nil
        }
        switcherBlock.isHidden = machines.isEmpty
        switcherBlock.show(machines: machines, selected: machineID)

        var newGroups: [SettingsGroupView] = []
        if let machineID, let link = RemoteMachines.shared.link(machineID), !link.isOn {
            let note = SettingsText.note("\(link.machine.name) is offline. Showing last known usage.")
            newGroups.append(SettingsGroupView([SettingsRowView(rowID: "aere.settings.usage.offline", label: "Offline", notes: [note])]))
        }

        let entries = currentEntries()
        if entries.isEmpty {
            let message = machineID == nil ? "No agents ready yet." : "No usage reported yet."
            let note = SettingsText.note(message)
            newGroups.append(SettingsGroupView([SettingsRowView(rowID: "aere.settings.usage.empty", label: message, notes: [note])]))
        } else {
            for entry in entries {
                newGroups.append(makeHarnessGroup(entry, now: now))
            }
        }

        let totals = currentTokenTotals()
        if !totals.isEmpty {
            var blocks: [any SettingsMeasured] = [AgentUsageTokenSummaryBlock(title: "Open projects", totals: totals, identifier: "aere.settings.usage.tokens.total")]
            if let models = totals.byModel, !models.isEmpty {
                for model in models {
                    let agentName = AgentPaneAgentKind(rawValue: model.agent).map { AereAgent(kind: $0).displayName } ?? model.agent.capitalized
                    let modelTotals = RemoteUsage.TokenTotals(total: model.total, input: model.input, output: model.output,
                                                              cacheRead: model.cacheRead, cacheWrite: model.cacheWrite)
                    blocks.append(AgentUsageTokenSummaryBlock(
                        title: "\(agentName) \u{B7} \(model.model)",
                        totals: modelTotals,
                        identifier: "aere.settings.usage.tokens.model.\(model.agent).\(model.model)",
                        showsBreakdown: false
                    ))
                }
            }
            newGroups.append(SettingsGroupView("Cumulative tokens", blocks))
        }

        setGroups(newGroups)
        needsLayout = true
    }

    private func makeHarnessGroup(_ entry: HarnessEntry, now: Date) -> SettingsGroupView {
        let usage = entry.usage
        let isSignedOut = usage.needsSignIn == true
        let indicator = isSignedOut ? RemoteUsageIndicator(mode: .none) : RemoteUsageIndicator.make(limits: usage.limits, contextFraction: nil, now: now)
        let planTitle = isSignedOut ? nil : (usage.plan ?? usage.limits.first?.name)
        let header = AgentUsageHarnessHeaderBlock(kind: entry.kind, name: entry.name, plan: planTitle, indicator: indicator)
        var blocks: [any SettingsMeasured] = [header]

        if isSignedOut {
            let whereText = machineID == nil ? "Sign in to see limits." : "Sign in on that Mac to see limits."
            let note = SettingsText.note(whereText)
            blocks.append(SettingsRowView(rowID: "aere.settings.usage.\(entry.kind).signIn", label: whereText, notes: [note]))
        } else if usage.limits.contains(where: { !$0.meters.isEmpty }) {
            let multiplePools = usage.limits.filter { $0.meters.count > 1 }.count > 1
            for pool in usage.limits where !pool.meters.isEmpty {
                if multiplePools, let poolName = pool.name, !poolName.isEmpty {
                    blocks.append(SettingsRowView(rowID: "aere.settings.usage.\(entry.kind).\(pool.id)", label: poolName, notes: []))
                }
                for meter in pool.meters {
                    let parts = [meter.line(now), meter.resets(now)].compactMap { $0 }.filter { !$0.isEmpty }
                    let value = parts.isEmpty ? (meter.isOver(now) ? "Reset" : "") : parts.joined(separator: " \u{B7} ")
                    let fraction = meter.used.map { meter.isOver(now) ? 0 : min(1, max(0, $0)) }
                    let title = (!multiplePools && pool.id != usage.limits.first?.id && pool.meters.count == 1) ? (pool.name ?? meter.name) : meter.name
                    blocks.append(AgentUsageMeterBlock(
                        identifier: "aere.settings.usage.\(entry.kind).\(pool.id).\(meter.id)",
                        title: title,
                        value: value,
                        fraction: fraction,
                        tone: AgentInkwell.swatch(meter.tone(now))
                    ))
                }
            }
        } else if usage.isComing == true {
            blocks.append(SettingsRowView(rowID: "aere.settings.usage.\(entry.kind).loading", label: "Checking limits…"))
        } else {
            blocks.append(SettingsRowView(rowID: "aere.settings.usage.\(entry.kind).none", label: "Not reported"))
        }

        return SettingsGroupView(blocks)
    }
}

// MARK: - Mac switcher

private final class AgentUsageMacSwitcherBlock: FlippedDrawnView, SettingsMeasured {
    var onSelect: ((UUID?) -> Void)?
    private let picker = ScribbleMenuButton.popUp(identifier: "aere.settings.usage.machine", title: "This Mac", label: "Mac")
    private var machines: [RemoteMachine] = []
    private var selected: UUID?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setAccessibilityElement(false)
        picker.menuProvider = { [weak self] in self?.buildMenu() ?? NSMenu() }
        addSubview(picker)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func show(machines: [RemoteMachine], selected: UUID?) {
        self.machines = machines
        self.selected = selected
        let title = selected.flatMap { id in machines.first(where: { $0.id == id })?.name } ?? "This Mac"
        if picker.title != title {
            picker.title = title
            picker.invalidateIntrinsicContentSize()
            needsLayout = true
        }
    }

    private func buildMenu() -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        menu.addAction("This Mac", "aere.settings.usage.machine.local") { [weak self] in
            self?.onSelect?(nil)
        }.state = selected == nil ? .on : .off
        if !machines.isEmpty { menu.addItem(.separator()) }
        for machine in machines {
            menu.addAction(machine.name, "aere.settings.usage.machine.\(machine.id.uuidString)") { [weak self] in
                self?.onSelect?(machine.id)
            }.state = selected == machine.id ? .on : .off
        }
        return menu
    }

    func height(forWidth width: CGFloat) -> CGFloat { isHidden ? 0 : 34 }

    override func layout() {
        super.layout()
        let w = min(bounds.width, max(130, picker.intrinsicContentSize.width))
        picker.frame = NSRect(x: 0, y: 2, width: w, height: 28)
    }
}

// MARK: - Reusable blocks

final class AgentUsageHarnessHeaderBlock: FlippedDrawnView, SettingsMeasured {
    private let logo: AgentBrandLogoView
    private let nameLabel: NSTextField
    private let planLabel: NSTextField
    private let ring = AgentUsageMiniRingView()

    init(kind: String, name: String, plan: String?, indicator: RemoteUsageIndicator) {
        logo = AgentBrandLogoView(logo: AgentBrandLogo.forAgent(kind), size: 22)
        nameLabel = ScribbleLabels.body(name, size: 13.5, swatch: .ink, weight: .semibold)
        planLabel = ScribbleLabels.body(plan ?? "", size: 12, swatch: .settingsInkSecondary)
        super.init(frame: .zero)
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel([name, plan].compactMap { $0 }.joined(separator: ", "))
        ring.indicator = indicator
        ring.isHidden = !indicator.hasValue
        planLabel.alignment = .right
        planLabel.lineBreakMode = .byTruncatingTail
        [logo, nameLabel, planLabel, ring].forEach(addSubview)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func height(forWidth width: CGFloat) -> CGFloat { 46 }

    override func layout() {
        super.layout()
        let pad = SettingsMetrics.rowInset
        logo.frame = NSRect(x: pad, y: (bounds.height - 22) / 2, width: 22, height: 22)
        var right = bounds.width - pad
        if !ring.isHidden {
            ring.frame = NSRect(x: right - 18, y: (bounds.height - 18) / 2, width: 18, height: 18)
            right = ring.frame.minX - 8
        }
        let nameH = ceil(nameLabel.fittingSize.height)
        let nameW = min(ceil(nameLabel.fittingSize.width), max(40, (right - logo.frame.maxX - 10) * 0.6))
        nameLabel.frame = NSRect(x: logo.frame.maxX + 10, y: (bounds.height - nameH) / 2, width: nameW, height: nameH)
        let planH = ceil(planLabel.fittingSize.height)
        let planX = nameLabel.frame.maxX + 10
        planLabel.frame = NSRect(x: planX, y: (bounds.height - planH) / 2, width: max(0, right - planX), height: planH)
    }
}

private final class AgentUsageMiniRingView: FlippedDrawnView {
    var indicator = RemoteUsageIndicator(mode: .none) { didSet { if indicator != oldValue { needsDisplay = true } } }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        let center = CGPoint(x: bounds.midX, y: bounds.midY)
        let ink = AereTheme.Swatch.ink.resolved(dark: dark)
        let outerTrack = ink.withAlphaComponent(dark ? 0.19 : 0.16).cgColor
        let innerTrack = ink.withAlphaComponent(dark ? 0.14 : 0.12).cgColor
        if let outer = indicator.outerRing, let inner = indicator.innerRing {
            drawRing(ctx, center: center, radius: 6.4, lineWidth: 2.0, fraction: outer.fraction, track: outerTrack,
                     stroke: AgentInkwell.swatch(outer.tone).cgColor(dark: dark), alpha: 1)
            drawRing(ctx, center: center, radius: 3.3, lineWidth: 1.75, fraction: inner.fraction, track: innerTrack,
                     stroke: AgentInkwell.swatch(inner.tone).cgColor(dark: dark), alpha: inner.tone == .calm ? 0.56 : 1)
        } else if let single = indicator.outerRing {
            drawRing(ctx, center: center, radius: 6.2, lineWidth: 2.1, fraction: single.fraction, track: outerTrack,
                     stroke: AgentInkwell.swatch(single.tone).cgColor(dark: dark), alpha: 1)
        }
    }

    private func drawRing(_ ctx: CGContext, center: CGPoint, radius: CGFloat, lineWidth: CGFloat,
                          fraction: Double, track: CGColor, stroke: CGColor, alpha: CGFloat) {
        ctx.setLineWidth(lineWidth)
        ctx.setLineCap(.round)
        ctx.addArc(center: center, radius: radius, startAngle: 0, endAngle: 2 * .pi, clockwise: false)
        ctx.setStrokeColor(track)
        ctx.strokePath()
        guard fraction > 0 else { return }
        ctx.saveGState()
        ctx.setAlpha(alpha)
        let clamped = min(1, max(0.03, fraction))
        ctx.addArc(center: center, radius: radius, startAngle: -.pi / 2, endAngle: -.pi / 2 + 2 * .pi * CGFloat(clamped), clockwise: false)
        ctx.setStrokeColor(stroke)
        ctx.setLineWidth(lineWidth)
        ctx.setLineCap(.round)
        ctx.strokePath()
        ctx.restoreGState()
    }
}

final class AgentUsageMeterBlock: FlippedDrawnView, SettingsMeasured {
    private let title: String
    private let value: String
    private let fraction: Double?
    private let tone: AereTheme.Swatch

    init(identifier: String, title: String, value: String, fraction: Double?, tone: AereTheme.Swatch) {
        self.title = title
        self.value = value
        self.fraction = fraction
        self.tone = tone
        super.init(frame: .zero)
        ScribbleLabels.identify(self, identifier, label: title)
        setAccessibilityElement(true)
        setAccessibilityRole(.progressIndicator)
        setAccessibilityValue(value)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func height(forWidth width: CGFloat) -> CGFloat { fraction == nil ? 40 : 48 }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        let pad = SettingsMetrics.rowInset
        let titleFont = AereTheme.nsBodyFont(size: 13, weight: .medium)
        let valueFont = AereTheme.nsBodyFont(size: 12, weight: .semibold)
        let valAttr: [NSAttributedString.Key: Any] = [
            .font: valueFont,
            .foregroundColor: (fraction == nil ? AereTheme.Swatch.settingsInkSecondary : tone).resolved(dark: dark),
        ]
        let valStr = value as NSString
        let valWidth = min(bounds.width * 0.62, ceil(valStr.size(withAttributes: valAttr).width))
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        (title as NSString).draw(
            with: NSRect(x: pad, y: fraction == nil ? 12 : 9, width: max(0, bounds.width - 2 * pad - valWidth - 10), height: 18),
            options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine],
            attributes: [.font: titleFont, .foregroundColor: AereTheme.Swatch.ink.resolved(dark: dark), .paragraphStyle: style]
        )
        let rightStyle = NSMutableParagraphStyle()
        rightStyle.alignment = .right
        rightStyle.lineBreakMode = .byTruncatingTail
        valStr.draw(
            with: NSRect(x: bounds.width - pad - valWidth, y: fraction == nil ? 12 : 9, width: valWidth, height: 18),
            options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine],
            attributes: valAttr.merging([.paragraphStyle: rightStyle]) { $1 }
        )
        guard let fraction else { return }
        let track = CGRect(x: pad, y: 31, width: max(0, bounds.width - 2 * pad), height: 7)
        let path = CGPath(roundedRect: track, cornerWidth: 3.5, cornerHeight: 3.5, transform: nil)
        ctx.addPath(path)
        ctx.setFillColor(AereTheme.Swatch.paper.cgColor(dark: dark))
        ctx.fillPath()
        if fraction > 0 {
            let fillW = max(track.height, track.width * CGFloat(min(1, max(0, fraction))))
            let fill = CGRect(x: track.minX, y: track.minY, width: fillW, height: track.height)
            ctx.addPath(CGPath(roundedRect: fill, cornerWidth: 3.5, cornerHeight: 3.5, transform: nil))
            ctx.setFillColor(tone.cgColor(dark: dark))
            ctx.fillPath()
        }
        ctx.addPath(path)
        ctx.setStrokeColor(AereTheme.Swatch.ink.cgColor(dark: dark))
        ctx.setLineWidth(1.1)
        ctx.strokePath()
    }
}

/// Clean cumulative token total row (reused by `AgentUsageSettingsPageView` and `ProjectSettingsCard`).
final class AgentUsageTokenSummaryBlock: FlippedDrawnView, SettingsMeasured {
    private let titleLabel: NSTextField
    private let valueLabel: NSTextField
    private let noteLabel: NSTextField

    init(title: String, totals: RemoteUsage.TokenTotals, identifier: String, showsBreakdown: Bool = true) {
        titleLabel = ScribbleLabels.body(title, size: 13, swatch: .ink, weight: .medium)
        valueLabel = ScribbleLabels.body(totals.compactValue, size: 12.5, swatch: .ink, weight: .semibold)
        let noteText = showsBreakdown ? (totals.breakdownLine ?? "") : ""
        noteLabel = SettingsText.note(noteText)
        super.init(frame: .zero)
        ScribbleLabels.identify(self, identifier, label: title)
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityValue([totals.compactValue, noteText].filter { !$0.isEmpty }.joined(separator: ", "))
        valueLabel.alignment = .right
        valueLabel.lineBreakMode = .byTruncatingTail
        titleLabel.lineBreakMode = .byTruncatingTail
        noteLabel.isHidden = noteText.isEmpty
        [titleLabel, valueLabel, noteLabel].forEach(addSubview)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func update(totals: RemoteUsage.TokenTotals, showsBreakdown: Bool = true) {
        valueLabel.stringValue = totals.compactValue
        let noteText = showsBreakdown ? (totals.breakdownLine ?? "") : ""
        noteLabel.stringValue = noteText
        noteLabel.isHidden = noteText.isEmpty
        setAccessibilityValue([totals.compactValue, noteText].filter { !$0.isEmpty }.joined(separator: ", "))
        settingsHeightChanged()
        needsLayout = true
    }

    func height(forWidth width: CGFloat) -> CGFloat {
        let pad = SettingsMetrics.rowInset
        let noteH = SettingsText.height(noteLabel, max(40, width - 2 * pad))
        return noteH > 0 ? 11 + 18 + 3 + noteH + 10 : SettingsMetrics.rowMinimum
    }

    override func layout() {
        super.layout()
        let pad = SettingsMetrics.rowInset
        let valW = min(bounds.width * 0.6, ceil(valueLabel.fittingSize.width))
        let noteH = SettingsText.height(noteLabel, max(40, bounds.width - 2 * pad))
        let titleH = ceil(titleLabel.fittingSize.height)
        let topY: CGFloat = noteH > 0 ? 11 : (bounds.height - titleH) / 2
        titleLabel.frame = NSRect(x: pad, y: topY, width: max(0, bounds.width - 2 * pad - valW - 10), height: titleH)
        valueLabel.frame = NSRect(x: bounds.width - pad - valW, y: topY, width: valW, height: ceil(valueLabel.fittingSize.height))
        if noteH > 0 {
            noteLabel.frame = NSRect(x: pad, y: topY + titleH + 3, width: max(0, bounds.width - 2 * pad), height: noteH)
        }
    }
}

// MARK: - Settings ▸ AI Agents row

final class AgentsUsageRow: AgentsRowsSection {
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    private(set) var openButton: ScribbleNSButton!
    private let summaryNote = SettingsText.note("")

    init() {
        super.init(title: "Usage", identifier: "aere.settings.agents.usageSection")
        openButton = ScribbleNSButton.flat("All agents \u{203A}", identifier: "aere.settings.agents.usage", target: self,
                                           action: #selector(openPressed))
        let row = SettingsRowView(rowID: "aere.settings.agents.usage", label: "Plan usage & tokens", notes: [summaryNote], controls: [openButton])
        row.otherWords = "usage quota limits 5-hour weekly plan tokens cost all agents"
        setRows([row])
        refresh()
    }

    @objc private func openPressed() {
        AgentUsageSettingsPageView.selectedMachineID = nil
        if let tabs = enclosing(AereSettingsTabsView.self) {
            tabs.select("usage")
        } else {
            AgentUsageSettingsPageView.open(machineID: nil)
        }
    }

    override func refresh() {
        let on = AereSettings.shared.agentsEnabled
        openButton.isEnabled = on
        let totals = ProjectTokenRollup.allProjectsTotals()
        let line = totals.isEmpty ? "" : "\(totals.compactValue) tokens"
        summaryNote.stringValue = line
        summaryNote.isHidden = line.isEmpty
        rows.first?.needsLayout = true
    }
}
