//
//  ProjectRelayCapsuleRow.swift
//  Aere Browser
//
//  (a23 Option A, Quiet Ink Stream) Quiet borderless coordinator handoff disclosure row + Grouped Thread Drawer for Mac.
//  Consecutive `ProjectNoteLineRow` entries collapse into a single calm row:
//  - Live: blue live dot, `Working · N threads`, and the latest handoff subtitle.
//  - Settled: quiet `N handoffs · N threads` without a border, card fill, or shadow.
//  - Click: expands smoothly (respecting Reduce Motion) into the Grouped Thread Drawer (`By thread` / `Timeline`)
//    where every row reuses stable AppKit controls, expands inline to show full unclipped text, folded coordinator
//    replies, and step titles, and keeps a separate `Open` button wired to `onOpenCard` (preserving cross-project
//    routing) with an optional `Side drawer` dock action hosted by `ProjectDeskView`.
//

import AereAgentKit
import AppKit
import Foundation

final class ProjectRelayCapsuleRow: AgentPaneRowView {
    private(set) var run: CoordinatorRelay.Run
    private(set) var cardsByHandoffID: [Int: AgentPaneCard] = [:]
    private(set) var foldedStepsText: String = ""
    let toggleButton = NSButton(title: "", target: nil, action: nil)
    private let capsuleView = RelayCapsuleSurfaceView(frame: .zero)
    private let inspectorView = ProjectRelayInspectorView(frame: .zero)

    weak var memory: AgentPaneExpansionMemory? {
        didSet {
            guard memory !== oldValue else { return }
            syncFromMemory()
            apply()
        }
    }

    var onOpenThread: ((UUID) -> Void)? {
        didSet { inspectorView.onOpenThread = onOpenThread }
    }

    var onOpenCard: ((AgentPaneCard) -> Void)? {
        didSet { inspectorView.onOpenCard = onOpenCard }
    }

    var onToggleAttached: (([Int], Bool) -> Void)? {
        didSet { inspectorView.onToggleAttached = onToggleAttached }
    }

    var onDockDrawer: ((Int, CoordinatorRelay.Run, [Int: AgentPaneCard], [Int: [Int]]) -> Void)? {
        didSet {
            inspectorView.canDock = onDockDrawer != nil
            needsLayout = true
        }
    }

    private(set) var attachedEntriesByHandoffID: [Int: [Int]] = [:]

    private var localExpanded = false
    private var localTab: CoordinatorRelay.Tab = .byThread

    var isExpanded: Bool {
        memory?.openRelays.contains(entry.id) ?? localExpanded
    }

    var selectedTab: CoordinatorRelay.Tab {
        memory?.relayInspectorTab[entry.id] ?? localTab
    }

    /// Quiet Option A row text (`Working · N threads` / `N handoffs · N threads`), for tests.
    var quietRowTitle: String { run.rowTitle }

    var byThreadButton: NSButton { inspectorView.byThreadButton }
    var timelineButton: NSButton { inspectorView.timelineButton }
    var dockButton: NSButton { inspectorView.dockButton }
    var closeButton: NSButton { inspectorView.closeButton }
    /// Toggle buttons for each visible row (expand full text / folded replies / steps).
    var rowButtons: [NSButton] { inspectorView.rowToggleButtons }
    /// Open buttons for each visible row (route to the thread or cross-project coordinator).
    var openButtons: [NSButton] { inspectorView.rowOpenButtons }
    /// Native "Steps & replies" toggle buttons opening real transcript activity/answer rows.
    var stepsButtons: [NSButton] { inspectorView.rowStepsButtons }
    var detailLabels: [NSTextField] { inspectorView.expandedDetailLabels }

    override init(entry: AgentPaneEntry) {
        self.run = CoordinatorRelay.Run(id: entry.id, handoffs: [], groups: [], isLive: false, isTrailing: false, activeThreadCount: 0)
        super.init(entry: entry)
        capsuleView.style = style
        toggleButton.isBordered = false
        toggleButton.isTransparent = true
        toggleButton.title = ""
        toggleButton.target = self
        toggleButton.action = #selector(togglePressed)
        toggleButton.refusesFirstResponder = true
        ScribbleLabels.identify(toggleButton, "aere.relay.\(entry.id)", label: "Coordinator handoffs")
        ScribbleLabels.identify(self, "aere.relay.row.\(entry.id)", label: "Coordinator handoffs")
        setAccessibilityElement(false)

        inspectorView.identifierPrefix = "aere.relay.\(entry.id)"
        inspectorView.isHidden = true
        inspectorView.onTabChange = { [weak self] tab in
            self?.setTab(tab)
        }
        inspectorView.onRowToggle = { [weak self] in
            self?.onHeightChange?()
        }
        inspectorView.onClose = { [weak self] in
            self?.setExpanded(false)
        }
        inspectorView.onDock = { [weak self] in
            guard let self else { return }
            self.onDockDrawer?(self.entry.id, self.run, self.cardsByHandoffID, self.attachedEntriesByHandoffID)
        }

        addSubview(capsuleView)
        addSubview(toggleButton)
        addSubview(inspectorView)
        apply()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func update(
        run: CoordinatorRelay.Run,
        cardsByHandoffID: [Int: AgentPaneCard] = [:],
        attachedEntriesByHandoffID: [Int: [Int]] = [:],
        foldedStepsText: String = ""
    ) {
        let changed = self.run != run
            || self.cardsByHandoffID != cardsByHandoffID
            || self.attachedEntriesByHandoffID != attachedEntriesByHandoffID
            || self.foldedStepsText != foldedStepsText
        self.run = run
        self.cardsByHandoffID = cardsByHandoffID
        self.attachedEntriesByHandoffID = attachedEntriesByHandoffID
        self.foldedStepsText = foldedStepsText
        guard changed else { return }
        apply()
    }

    override func restyle() {
        super.restyle()
        capsuleView.style = style
        inspectorView.style = style
        apply()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        capsuleView.needsDisplay = true
        inspectorView.needsDisplay = true
        apply()
    }

    func setExpanded(_ expanded: Bool) {
        let was = isExpanded
        localExpanded = expanded
        if expanded { memory?.openRelays.insert(entry.id) }
        else { memory?.openRelays.remove(entry.id) }
        guard expanded != was else { return }
        unfolding(inspectorView) {
            apply()
            onHeightChange?()
        }
    }

    func setTab(_ tab: CoordinatorRelay.Tab) {
        let was = selectedTab
        localTab = tab
        memory?.relayInspectorTab[entry.id] = tab
        guard tab != was else { return }
        apply()
        onHeightChange?()
    }

    @objc private func togglePressed() {
        setExpanded(!isExpanded)
    }

    private func syncFromMemory() {
        if let memory {
            localExpanded = memory.openRelays.contains(entry.id)
            localTab = memory.relayInspectorTab[entry.id] ?? localTab
        }
    }

    private func apply() {
        let open = isExpanded
        capsuleView.update(run: run, isOpen: open)
        inspectorView.update(
            run: run,
            cardsByHandoffID: cardsByHandoffID,
            attachedEntriesByHandoffID: attachedEntriesByHandoffID,
            tab: selectedTab,
            foldedStepsText: foldedStepsText
        )
        inspectorView.isHidden = !open
        toggleButton.setAccessibilityLabel(run.spokenSummary)
        toggleButton.setAccessibilityValue(open ? "expanded" : "collapsed")
        toggleButton.setAccessibilityHelp("Shows grouped thread handoffs")
        ScribbleLabels.identify(self, "aere.relay.row.\(entry.id)", label: run.spokenSummary)
        needsLayout = true
        needsDisplay = true
    }

    private var capsuleHeight: CGFloat {
        style.room(run.isLive ? 38 : 24)
    }

    override func height(forWidth width: CGFloat) -> CGFloat {
        let capH = capsuleHeight
        guard isExpanded else { return capH }
        return capH + ChatColumn.gap + inspectorView.preferredHeight(forWidth: width)
    }

    override func layout() {
        super.layout()
        let capFrame = NSRect(x: 0, y: 0, width: bounds.width, height: capsuleHeight)
        capsuleView.frame = capFrame
        toggleButton.frame = capFrame
        if isExpanded {
            let inspY = capFrame.maxY + ChatColumn.gap
            let inspH = inspectorView.preferredHeight(forWidth: bounds.width)
            inspectorView.frame = NSRect(x: 0, y: inspY, width: bounds.width, height: inspH)
        }
        window?.invalidateCursorRects(for: self)
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        addCursorRect(toggleButton.frame, cursor: .pointingHand)
    }
}

// MARK: - Quiet Ink Stream Row

private final class RelayCapsuleSurfaceView: FlippedDrawnView {
    var style: AgentPaneStyle = .side { didSet { applyLabels() } }
    private var run = CoordinatorRelay.Run(id: 0, handoffs: [], groups: [], isLive: false, isTrailing: false, activeThreadCount: 0)
    private var isOpen = false
    private let titleLabel = NSTextField(labelWithString: "")
    private let subtitleLabel = NSTextField(labelWithString: "")
    private let chevronLabel = NSTextField(labelWithString: "")
    private let liveDot = NSView(frame: .zero)
    private var lastSubtitleText = ""

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        setAccessibilityElement(false)
        [titleLabel, subtitleLabel, chevronLabel].forEach {
            $0.lineBreakMode = .byTruncatingTail
            $0.maximumNumberOfLines = 1
            $0.setAccessibilityElement(false)
            addSubview($0)
        }
        chevronLabel.alignment = .center
        liveDot.wantsLayer = true
        liveDot.setAccessibilityElement(false)
        addSubview(liveDot)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func update(run: CoordinatorRelay.Run, isOpen: Bool) {
        let subtitleChanged = (run.latestSubtitle ?? "") != lastSubtitleText
        self.run = run
        self.isOpen = isOpen
        self.lastSubtitleText = run.latestSubtitle ?? ""
        applyLabels()
        if subtitleChanged, run.isLive, !AereTheme.reduceMotion, window != nil {
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = 0.25
            fade.toValue = 1
            fade.duration = AereMotion.Timing.relaySwap
            fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
            subtitleLabel.wantsLayer = true
            subtitleLabel.layer?.add(fade, forKey: "relay.sub.swap")
        }
        needsLayout = true
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyLabels()
    }

    private func applyLabels() {
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        let active = run.isLive
        titleLabel.font = AereTheme.nsBodyFont(size: style.sized(13), weight: .bold)
        titleLabel.textColor = active
            ? AereTheme.Swatch.ink.resolved(dark: dark).withAlphaComponent(0.86)
            : AereTheme.Swatch.inkSecondary.resolved(dark: dark)
        titleLabel.stringValue = run.rowTitle

        subtitleLabel.font = AereTheme.nsBodyFont(size: style.sized(12), weight: .semibold)
        subtitleLabel.textColor = AereTheme.Swatch.inkSecondary.resolved(dark: dark).withAlphaComponent(0.8)
        subtitleLabel.stringValue = run.latestSubtitle ?? ""
        subtitleLabel.isHidden = !active || (run.latestSubtitle ?? "").isEmpty

        chevronLabel.font = AereTheme.nsBodyFont(size: style.sized(13), weight: .semibold)
        chevronLabel.textColor = AereTheme.Swatch.inkSecondary.resolved(dark: dark).withAlphaComponent(0.75)
        chevronLabel.stringValue = isOpen ? "\u{25BE}" : "\u{203A}"

        liveDot.isHidden = !active
        liveDot.layer?.cornerRadius = 3.5
        liveDot.layer?.backgroundColor = AereTheme.Swatch.unread.resolved(dark: dark).cgColor
        if active, !AereTheme.reduceMotion {
            if liveDot.layer?.animation(forKey: "relay.dot.pulse") == nil {
                let pulse = CABasicAnimation(keyPath: "opacity")
                pulse.fromValue = 1.0
                pulse.toValue = 0.45
                pulse.duration = 0.8
                pulse.autoreverses = true
                pulse.repeatCount = .infinity
                pulse.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                liveDot.layer?.add(pulse, forKey: "relay.dot.pulse")
            }
        } else {
            liveDot.layer?.removeAnimation(forKey: "relay.dot.pulse")
            liveDot.layer?.opacity = 1
        }
    }

    override func layout() {
        super.layout()
        let chevW: CGFloat = 14
        let chevH = ceil(chevronLabel.attributedStringValue.size().height)
        chevronLabel.frame = NSRect(x: max(0, bounds.width - chevW), y: (bounds.height - chevH) / 2, width: chevW, height: chevH)

        let leading: CGFloat = run.isLive ? 14 : 0
        if run.isLive {
            liveDot.frame = NSRect(x: 0, y: floor((bounds.height - 7) / 2), width: 7, height: 7)
        }
        let headH = ceil(titleLabel.attributedStringValue.size().height)
        let showsSubtitle = !subtitleLabel.isHidden
        let subH = showsSubtitle ? ceil(subtitleLabel.attributedStringValue.size().height) : 0
        let totalH = headH + (showsSubtitle ? 1 + subH : 0)
        let topY = max(0, floor((bounds.height - totalH) / 2))
        titleLabel.frame = NSRect(x: leading, y: topY, width: max(20, bounds.width - leading - chevW - 6), height: headH)
        if showsSubtitle {
            subtitleLabel.frame = NSRect(x: 14, y: topY + headH + 1, width: max(20, bounds.width - 14 - chevW - 6), height: subH)
        }
    }
}

// MARK: - Reusable Inspector Item Row (Preserves Accessibility Focus + Full Unclipped Details)

private final class ProjectRelayItemRowView: FlippedDrawnView {
    let toggleButton = NSButton(title: "", target: nil, action: nil)
    let stepsButton = NSButton(title: "Steps", target: nil, action: nil)
    let openButton = NSButton(title: "Open", target: nil, action: nil)
    let detailLabel = AgentPaneRowView.label("", font: AereTheme.nsBodyFont(size: 11.5), swatch: .inkSecondary, selectable: true)

    let itemKey: String
    var isExpanded = false
    var areStepsOpen = false
    var attachedEntryIDs: [Int] = []
    var targetCard: AgentPaneCard?
    var targetThreadID: UUID?
    var onToggle: (() -> Void)?
    var onToggleSteps: (() -> Void)?
    var onOpen: (() -> Void)?
    private var style: AgentPaneStyle = .side
    private var detailText: String = ""
    private var renderedDetailScale: CGFloat = -1

    init(itemKey: String) {
        self.itemKey = itemKey
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 8

        toggleButton.isBordered = false
        toggleButton.alignment = .left
        toggleButton.refusesFirstResponder = true
        toggleButton.target = self
        toggleButton.action = #selector(togglePressed)

        stepsButton.isBordered = false
        stepsButton.refusesFirstResponder = true
        stepsButton.target = self
        stepsButton.action = #selector(stepsPressed)
        stepsButton.wantsLayer = true
        stepsButton.layer?.cornerRadius = 6
        stepsButton.isHidden = true

        openButton.isBordered = false
        openButton.refusesFirstResponder = true
        openButton.target = self
        openButton.action = #selector(openPressed)
        openButton.wantsLayer = true
        openButton.layer?.cornerRadius = 6

        detailLabel.maximumNumberOfLines = 0
        detailLabel.lineBreakMode = .byWordWrapping
        detailLabel.allowsEditingTextAttributes = true
        detailLabel.isHidden = true

        [toggleButton, stepsButton, openButton, detailLabel].forEach(addSubview)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    @objc private func togglePressed() { onToggle?() }
    @objc private func stepsPressed() { onToggleSteps?() }
    @objc private func openPressed() { onOpen?() }

    func configure(
        headerTitle: NSAttributedString,
        spokenLabel: String,
        toolTip: String,
        fullDetail: String,
        attachedEntryIDs: [Int],
        areStepsOpen: Bool,
        canOpen: Bool,
        openLabel: String,
        card: AgentPaneCard?,
        threadID: UUID?,
        isExpanded: Bool,
        style: AgentPaneStyle,
        identifierBase: String,
        dark: Bool
    ) {
        let detailChanged = self.detailText != fullDetail || self.renderedDetailScale != style.scale
        self.style = style
        self.isExpanded = isExpanded
        self.areStepsOpen = areStepsOpen
        self.attachedEntryIDs = attachedEntryIDs
        self.targetCard = card
        self.targetThreadID = threadID
        self.detailText = fullDetail

        if toggleButton.attributedTitle != headerTitle {
            toggleButton.attributedTitle = headerTitle
        }
        toggleButton.toolTip = toolTip
        toggleButton.setAccessibilityLabel(spokenLabel)
        toggleButton.setAccessibilityValue(isExpanded ? "expanded" : "collapsed")
        toggleButton.setAccessibilityHelp(fullDetail.isEmpty ? nil : (isExpanded ? "Hides full details" : "Shows full details"))
        ScribbleLabels.identify(toggleButton, "\(identifierBase).toggle", label: spokenLabel)

        let hasSteps = !attachedEntryIDs.isEmpty
        stepsButton.isHidden = !hasSteps
        if hasSteps {
            stepsButton.layer?.backgroundColor = AereTheme.Swatch.field.cgColor(dark: dark)
            let label = areStepsOpen ? "Hide steps" : "Steps"
            stepsButton.attributedTitle = NSAttributedString(string: label, attributes: [
                .font: AereTheme.nsBodyFont(size: style.sized(11), weight: .semibold),
                .foregroundColor: AereTheme.Swatch.inkSecondary.resolved(dark: dark),
            ])
            stepsButton.setAccessibilityValue(areStepsOpen ? "expanded" : "collapsed")
            ScribbleLabels.identify(stepsButton, "\(identifierBase).steps", label: "Show or hide original steps and replies")
        }

        openButton.isHidden = !canOpen
        if canOpen {
            openButton.layer?.backgroundColor = AereTheme.Swatch.field.cgColor(dark: dark)
            openButton.attributedTitle = NSAttributedString(string: "Open \u{203A}", attributes: [
                .font: AereTheme.nsBodyFont(size: style.sized(11), weight: .semibold),
                .foregroundColor: AereTheme.Swatch.ink.resolved(dark: dark),
            ])
            ScribbleLabels.identify(openButton, "\(identifierBase).open", label: openLabel)
        }

        if detailChanged {
            renderedDetailScale = style.scale
            if fullDetail.isEmpty {
                detailLabel.stringValue = ""
            } else {
                detailLabel.attributedStringValue = AgentPaneMarkdownStyle.attributed(fullDetail, fontSize: style.sized(11.5), color: .inkSecondary, style: style)
            }
        }
        detailLabel.isHidden = !isExpanded || fullDetail.isEmpty
        needsLayout = true
    }

    func preferredHeight(forWidth width: CGFloat) -> CGFloat {
        let headerH = style.room(38)
        guard isExpanded, !detailText.isEmpty else { return headerH }
        let innerW = max(40, width - 20)
        let detH = AgentPaneRowView.textHeight(detailLabel, width: innerW)
        return headerH + detH + 10
    }

    override func layout() {
        super.layout()
        let headerH = style.room(38)
        let btnH: CGFloat = 22
        var rightX = bounds.width - 6
        if !openButton.isHidden {
            let openW = ceil(openButton.attributedTitle.size().width) + 14
            openButton.frame = NSRect(x: rightX - openW, y: (headerH - btnH) / 2, width: openW, height: btnH)
            rightX = openButton.frame.minX - 6
        }
        if !stepsButton.isHidden {
            let stepsW = ceil(stepsButton.attributedTitle.size().width) + 14
            stepsButton.frame = NSRect(x: rightX - stepsW, y: (headerH - btnH) / 2, width: stepsW, height: btnH)
            rightX = stepsButton.frame.minX - 6
        }
        let toggleW = max(24, rightX - 4)
        toggleButton.frame = NSRect(x: 4, y: 2, width: toggleW, height: headerH - 4)
        if !detailLabel.isHidden {
            let innerW = max(40, bounds.width - 20)
            let detH = AgentPaneRowView.textHeight(detailLabel, width: innerW)
            detailLabel.frame = NSRect(x: 10, y: headerH + 2, width: innerW, height: detH)
        }
    }
}

// MARK: - Grouped Thread Inspector (Inline Accordion + Dockable Side Drawer)

final class ProjectRelayInspectorView: FlippedDrawnView {
    var style: AgentPaneStyle = .side { didSet { rebuild() } }
    var identifierPrefix = "aere.relay"
    var canDock = false { didSet { dockButton.isHidden = !canDock; needsLayout = true } }
    var showsHeaderClose = true { didSet { closeButton.isHidden = !showsHeaderClose; needsLayout = true } }

    var onTabChange: ((CoordinatorRelay.Tab) -> Void)?
    var onRowToggle: (() -> Void)?
    var onToggleAttached: (([Int], Bool) -> Void)?
    var onOpenThread: ((UUID) -> Void)?
    var onOpenCard: ((AgentPaneCard) -> Void)?
    var onClose: (() -> Void)?
    var onDock: (() -> Void)?

    let byThreadButton = NSButton(title: "", target: nil, action: nil)
    let timelineButton = NSButton(title: "", target: nil, action: nil)
    let dockButton = NSButton(title: "Side drawer", target: nil, action: nil)
    let closeButton = NSButton(title: "\u{00D7}", target: nil, action: nil)
    private let scrollView = NSScrollView(frame: .zero)
    private let listView = FlippedView(frame: .zero)
    private let footerLabel = NSTextField(labelWithString: "")

    private var run = CoordinatorRelay.Run(id: 0, handoffs: [], groups: [], isLive: false, isTrailing: false, activeThreadCount: 0)
    private var cardsByHandoffID: [Int: AgentPaneCard] = [:]
    private var attachedEntriesByHandoffID: [Int: [Int]] = [:]
    private var selectedTab: CoordinatorRelay.Tab = .byThread
    private var foldedStepsText = ""
    private var expandedRowKeys: Set<String> = []
    private var openStepRowKeys: Set<String> = []
    private var rowsByKey: [String: ProjectRelayItemRowView] = [:]
    private var orderedRows: [ProjectRelayItemRowView] = []

    var rowToggleButtons: [NSButton] { orderedRows.map(\.toggleButton) }
    var rowOpenButtons: [NSButton] { orderedRows.filter { !$0.openButton.isHidden }.map(\.openButton) }
    var rowStepsButtons: [NSButton] { orderedRows.filter { !$0.stepsButton.isHidden }.map(\.stepsButton) }
    var expandedDetailLabels: [NSTextField] { orderedRows.filter { !$0.detailLabel.isHidden }.map(\.detailLabel) }

    static let headerHeight: CGFloat = 38
    static let maxListHeight: CGFloat = 320

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        [byThreadButton, timelineButton, dockButton, closeButton].forEach {
            $0.isBordered = false
            $0.refusesFirstResponder = true
            $0.target = self
            addSubview($0)
        }
        byThreadButton.action = #selector(byThreadPressed)
        timelineButton.action = #selector(timelinePressed)
        dockButton.action = #selector(dockPressed)
        dockButton.isHidden = true
        closeButton.action = #selector(closePressed)

        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.documentView = listView
        addSubview(scrollView)

        footerLabel.lineBreakMode = .byTruncatingTail
        footerLabel.isHidden = true
        footerLabel.setAccessibilityElement(false)
        addSubview(footerLabel)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func update(
        run: CoordinatorRelay.Run,
        cardsByHandoffID: [Int: AgentPaneCard] = [:],
        attachedEntriesByHandoffID: [Int: [Int]] = [:],
        tab: CoordinatorRelay.Tab,
        foldedStepsText: String = ""
    ) {
        self.run = run
        self.cardsByHandoffID = cardsByHandoffID
        self.attachedEntriesByHandoffID = attachedEntriesByHandoffID
        self.selectedTab = tab
        self.foldedStepsText = foldedStepsText
        rebuild()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        rebuild()
        needsDisplay = true
    }

    @objc private func byThreadPressed() { onTabChange?(.byThread) }
    @objc private func timelinePressed() { onTabChange?(.timeline) }
    @objc private func dockPressed() { onDock?() }
    @objc private func closePressed() { onClose?() }

    private func contentListHeight(forWidth width: CGFloat) -> CGFloat {
        let rowW = max(20, width - 16)
        let total = orderedRows.reduce(CGFloat(10)) { $0 + $1.preferredHeight(forWidth: rowW) + 2 }
        return total
    }

    func preferredHeight(forWidth width: CGFloat) -> CGFloat {
        let listH = min(Self.maxListHeight, contentListHeight(forWidth: width))
        let footerH: CGFloat = foldedStepsText.isEmpty ? 0 : 22
        return Self.headerHeight + listH + footerH
    }

    private func openTarget(card: AgentPaneCard?, threadID: UUID?) {
        if let card, let onOpenCard {
            onOpenCard(card)
        } else if let threadID {
            onOpenThread?(threadID)
        }
    }

    private func reusableRow(for key: String) -> ProjectRelayItemRowView {
        if let existing = rowsByKey[key] { return existing }
        let created = ProjectRelayItemRowView(itemKey: key)
        created.onToggle = { [weak self, weak created] in
            guard let self, let created else { return }
            if self.expandedRowKeys.contains(created.itemKey) {
                self.expandedRowKeys.remove(created.itemKey)
            } else {
                self.expandedRowKeys.insert(created.itemKey)
            }
            self.rebuild()
            self.onRowToggle?()
        }
        created.onToggleSteps = { [weak self, weak created] in
            guard let self, let created, !created.attachedEntryIDs.isEmpty else { return }
            let nowOpen = !self.openStepRowKeys.contains(created.itemKey)
            if nowOpen { self.openStepRowKeys.insert(created.itemKey) }
            else { self.openStepRowKeys.remove(created.itemKey) }
            self.onToggleAttached?(created.attachedEntryIDs, nowOpen)
            self.rebuild()
            self.onRowToggle?()
        }
        created.onOpen = { [weak self, weak created] in
            guard let self, let created else { return }
            self.openTarget(card: created.targetCard, threadID: created.targetThreadID)
        }
        listView.addSubview(created)
        rowsByKey[key] = created
        return created
    }

    private static func fullText(for handoff: CoordinatorRelay.Handoff) -> String {
        var sections: [String] = []
        if !handoff.detail.isEmpty { sections.append(handoff.detail) }
        for reply in handoff.foldedReplies { sections.append("Reply: \(reply)") }
        if !handoff.foldedSteps.isEmpty { sections.append("Steps: \(handoff.foldedSteps.joined(separator: ", "))") }
        return sections.joined(separator: "\n")
    }

    private static func fullText(for group: CoordinatorRelay.ThreadGroup) -> String {
        group.handoffs.compactMap { handoff -> String? in
            let body = fullText(for: handoff)
            if body.isEmpty, group.handoffs.count == 1 { return nil }
            let header = "\(handoff.direction.glyph) \(handoff.lineText)"
            return body.isEmpty ? header : "\(header)\n\(body)"
        }.joined(separator: "\n\n")
    }

    private func rebuild() {
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        let tabFont = AereTheme.nsBodyFont(size: style.sized(11.5), weight: .bold)

        func styleTab(_ button: NSButton, title: String, active: Bool, id: String) {
            button.wantsLayer = true
            button.layer?.cornerRadius = 6
            button.layer?.backgroundColor = active ? AereTheme.Swatch.ink.cgColor(dark: dark) : NSColor.clear.cgColor
            button.attributedTitle = NSAttributedString(string: title, attributes: [
                .font: tabFont,
                .foregroundColor: active
                    ? AereTheme.Swatch.card.resolved(dark: dark)
                    : AereTheme.Swatch.inkSecondary.resolved(dark: dark),
            ])
            button.setAccessibilityValue(active ? "selected" : "unselected")
            ScribbleLabels.identify(button, id, label: title)
        }

        styleTab(byThreadButton, title: "By thread (\(run.threadCount))", active: selectedTab == .byThread, id: "\(identifierPrefix).tab.grouped")
        styleTab(timelineButton, title: "Timeline (\(run.handoffCount))", active: selectedTab == .timeline, id: "\(identifierPrefix).tab.timeline")

        dockButton.attributedTitle = NSAttributedString(string: "Side drawer", attributes: [
            .font: AereTheme.nsBodyFont(size: style.sized(11.5), weight: .semibold),
            .foregroundColor: AereTheme.Swatch.inkSecondary.resolved(dark: dark),
        ])
        ScribbleLabels.identify(dockButton, "\(identifierPrefix).dock", label: "Open in side drawer")
        closeButton.attributedTitle = NSAttributedString(string: "\u{00D7}", attributes: [
            .font: AereTheme.nsBodyFont(size: style.sized(15), weight: .medium),
            .foregroundColor: AereTheme.Swatch.inkSecondary.resolved(dark: dark),
        ])
        ScribbleLabels.identify(closeButton, "\(identifierPrefix).close", label: "Collapse")

        footerLabel.isHidden = foldedStepsText.isEmpty
        footerLabel.font = AereTheme.nsBodyFont(size: style.sized(11))
        footerLabel.textColor = AereTheme.Swatch.inkSecondary.resolved(dark: dark)
        footerLabel.stringValue = foldedStepsText

        var activeKeys = Set<String>()
        var nextOrdered: [ProjectRelayItemRowView] = []

        if selectedTab == .byThread {
            for group in run.groups {
                let key = "grp:\(group.id)"
                activeKeys.insert(key)
                let row = reusableRow(for: key)
                let dot: String = switch group.status {
                case .running: "\u{25D0} "
                case .needsYou: "\u{25CF} "
                case .failed, .stuck: "! "
                case .done: "\u{2713} "
                }
                let dotColor: NSColor = switch group.status {
                case .running: AereTheme.Swatch.unread.resolved(dark: dark)
                case .needsYou: AereTheme.Swatch.warningText.resolved(dark: dark)
                case .failed, .stuck: AereTheme.Swatch.accent.resolved(dark: dark)
                case .done: AereTheme.Swatch.review.resolved(dark: dark)
                }
                let attr = NSMutableAttributedString()
                attr.append(NSAttributedString(string: dot, attributes: [
                    .font: AereTheme.nsBodyFont(size: style.sized(12), weight: .bold),
                    .foregroundColor: dotColor,
                ]))
                attr.append(NSAttributedString(string: group.fullName, attributes: [
                    .font: AereTheme.nsBodyFont(size: style.sized(12), weight: .bold),
                    .foregroundColor: AereTheme.Swatch.ink.resolved(dark: dark),
                ]))
                attr.append(NSAttributedString(string: "   \(group.countBadge)", attributes: [
                    .font: NSFont.monospacedSystemFont(ofSize: style.sized(11), weight: .semibold),
                    .foregroundColor: AereTheme.Swatch.inkSecondary.resolved(dark: dark),
                ]))
                let card = cardsByHandoffID[group.latest.id] ?? group.handoffs.reversed().compactMap { cardsByHandoffID[$0.id] }.first
                let attached = Array(Set(group.handoffs.flatMap { attachedEntriesByHandoffID[$0.id] ?? [] })).sorted()
                let safeID = group.id.replacingOccurrences(of: ":", with: ".").replacingOccurrences(of: "|", with: ".")
                row.configure(
                    headerTitle: attr,
                    spokenLabel: group.spokenSummary,
                    toolTip: group.fullName,
                    fullDetail: Self.fullText(for: group),
                    attachedEntryIDs: attached,
                    areStepsOpen: openStepRowKeys.contains(key),
                    canOpen: card != nil || group.threadID != nil,
                    openLabel: "Open \(group.fullName)",
                    card: card,
                    threadID: group.threadID,
                    isExpanded: expandedRowKeys.contains(key),
                    style: style,
                    identifierBase: "\(identifierPrefix).group.\(safeID)",
                    dark: dark
                )
                row.isHidden = false
                nextOrdered.append(row)
            }
        } else {
            for handoff in run.timeline {
                let key = "tl:\(handoff.id)"
                activeKeys.insert(key)
                let row = reusableRow(for: key)
                let attr = NSMutableAttributedString()
                attr.append(NSAttributedString(string: "\(handoff.direction.glyph)  ", attributes: [
                    .font: NSFont.monospacedSystemFont(ofSize: style.sized(11.5), weight: .semibold),
                    .foregroundColor: handoff.direction == .outgoing
                        ? AereTheme.Swatch.unread.resolved(dark: dark)
                        : AereTheme.Swatch.inkSecondary.resolved(dark: dark),
                ]))
                if !handoff.verb.isEmpty {
                    attr.append(NSAttributedString(string: "\(handoff.verb) ", attributes: [
                        .font: AereTheme.nsBodyFont(size: style.sized(12), weight: .regular),
                        .foregroundColor: AereTheme.Swatch.inkSecondary.resolved(dark: dark),
                    ]))
                }
                attr.append(NSAttributedString(string: handoff.fullName, attributes: [
                    .font: AereTheme.nsBodyFont(size: style.sized(12), weight: .semibold),
                    .foregroundColor: AereTheme.Swatch.ink.resolved(dark: dark),
                ]))
                if !handoff.meta.isEmpty {
                    attr.append(NSAttributedString(string: "  \u{00B7} \(handoff.meta)", attributes: [
                        .font: AereTheme.nsBodyFont(size: style.sized(11), weight: .regular),
                        .foregroundColor: AereTheme.Swatch.inkSecondary.resolved(dark: dark),
                    ]))
                }
                let card = cardsByHandoffID[handoff.id]
                let attached = attachedEntriesByHandoffID[handoff.id] ?? []
                let cleanTip = AgentMessageReply.stripMarkdown(handoff.detail)
                row.configure(
                    headerTitle: attr,
                    spokenLabel: handoff.spokenSummary,
                    toolTip: cleanTip.isEmpty ? handoff.fullName : "\(handoff.fullName)\n\(cleanTip)",
                    fullDetail: Self.fullText(for: handoff),
                    attachedEntryIDs: attached,
                    areStepsOpen: openStepRowKeys.contains(key),
                    canOpen: card != nil || handoff.threadID != nil,
                    openLabel: "Open \(handoff.fullName)",
                    card: card,
                    threadID: handoff.threadID,
                    isExpanded: expandedRowKeys.contains(key),
                    style: style,
                    identifierBase: "\(identifierPrefix).timeline.\(handoff.id)",
                    dark: dark
                )
                row.isHidden = false
                nextOrdered.append(row)
            }
        }

        // Hide inactive rows (and remove rows whose run items disappeared completely).
        for (key, row) in rowsByKey where !activeKeys.contains(key) {
            let belongsToRun = key.hasPrefix("grp:")
                ? run.groups.contains { "grp:\($0.id)" == key }
                : run.handoffs.contains { "tl:\($0.id)" == key }
            if belongsToRun {
                row.isHidden = true
            } else {
                row.removeFromSuperview()
                rowsByKey.removeValue(forKey: key)
            }
        }
        orderedRows = nextOrdered
        needsLayout = true
        needsDisplay = true
    }

    override func layout() {
        super.layout()
        let padX: CGFloat = 10
        let tabH: CGFloat = 24
        let tabY = (Self.headerHeight - tabH) / 2
        let byW = ceil(byThreadButton.attributedTitle.size().width) + 18
        let tlW = ceil(timelineButton.attributedTitle.size().width) + 18
        byThreadButton.frame = NSRect(x: padX, y: tabY, width: byW, height: tabH)
        timelineButton.frame = NSRect(x: byThreadButton.frame.maxX + 4, y: tabY, width: tlW, height: tabH)

        var rightX = bounds.width - padX
        if !closeButton.isHidden {
            let closeW: CGFloat = 24
            closeButton.frame = NSRect(x: rightX - closeW, y: tabY, width: closeW, height: tabH)
            rightX = closeButton.frame.minX - 4
        }
        if !dockButton.isHidden {
            let dockW = ceil(dockButton.attributedTitle.size().width) + 14
            dockButton.frame = NSRect(x: rightX - dockW, y: tabY, width: dockW, height: tabH)
        }

        let footerH: CGFloat = footerLabel.isHidden ? 0 : 22
        let listH = max(0, bounds.height - Self.headerHeight - footerH)
        scrollView.frame = NSRect(x: 0, y: Self.headerHeight, width: bounds.width, height: listH)

        let rowW = max(20, bounds.width - 16)
        let totalContentH = contentListHeight(forWidth: bounds.width)
        listView.frame = NSRect(x: 0, y: 0, width: bounds.width, height: max(listH, totalContentH))

        var y: CGFloat = 5
        for row in orderedRows {
            let h = row.preferredHeight(forWidth: rowW)
            row.frame = NSRect(x: 8, y: y, width: rowW, height: h)
            y += h + 2
        }

        if !footerLabel.isHidden {
            footerLabel.frame = NSRect(x: 12, y: bounds.height - footerH + 2, width: max(20, bounds.width - 24), height: footerH - 4)
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        let rect = bounds.insetBy(dx: 0.75, dy: 0.75)
        let path = CGPath(roundedRect: rect, cornerWidth: 14, cornerHeight: 14, transform: nil)
        ctx.addPath(path)
        ctx.setFillColor(AereTheme.Swatch.card.cgColor(dark: dark))
        ctx.fillPath()

        let headerRect = NSRect(x: rect.minX, y: rect.minY, width: rect.width, height: Self.headerHeight)
        ctx.saveGState()
        ctx.addPath(path)
        ctx.clip()
        ctx.setFillColor(AereTheme.Swatch.field.cgColor(dark: dark))
        ctx.fill(headerRect)
        ctx.setStrokeColor(AereTheme.Swatch.rule.cgColor(dark: dark))
        ctx.setLineWidth(1.1)
        ctx.move(to: CGPoint(x: rect.minX, y: Self.headerHeight))
        ctx.addLine(to: CGPoint(x: rect.maxX, y: Self.headerHeight))
        ctx.strokePath()
        ctx.restoreGState()

        ctx.addPath(path)
        ctx.setStrokeColor(AereTheme.Swatch.rule.cgColor(dark: dark))
        ctx.setLineWidth(1.4)
        ctx.strokePath()
    }
}

/// Dockable right-side drawer wrapper (`a19` `.desk-drawer`) hosted by `ProjectDeskView`.
final class ProjectRelayDrawerView: FlippedDrawnView {
    static let width: CGFloat = 344
    private let titleLabel = NSTextField(labelWithString: "")
    private let closeButton = NSButton(title: "\u{00D7}", target: nil, action: nil)
    private let inspectorView = ProjectRelayInspectorView(frame: .zero)
    private var tab: CoordinatorRelay.Tab = .byThread
    private(set) var run: CoordinatorRelay.Run?
    private var cardsByHandoffID: [Int: AgentPaneCard] = [:]
    private var attachedEntriesByHandoffID: [Int: [Int]] = [:]

    var onOpenThread: ((UUID) -> Void)? {
        didSet { inspectorView.onOpenThread = onOpenThread }
    }
    var onOpenCard: ((AgentPaneCard) -> Void)? {
        didSet { inspectorView.onOpenCard = onOpenCard }
    }
    var onToggleAttached: (([Int], Bool) -> Void)? {
        didSet { inspectorView.onToggleAttached = onToggleAttached }
    }
    var onClose: (() -> Void)?

    var byThreadButton: NSButton { inspectorView.byThreadButton }
    var timelineButton: NSButton { inspectorView.timelineButton }
    var rowButtons: [NSButton] { inspectorView.rowToggleButtons }
    var openButtons: [NSButton] { inspectorView.rowOpenButtons }
    var stepsButtons: [NSButton] { inspectorView.rowStepsButtons }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        ScribbleLabels.identify(self, "aere.relay.drawer", label: "Handoff details")
        titleLabel.font = AereTheme.nsTitleFont(size: 18)
        titleLabel.textColor = AereTheme.Swatch.ink.nsColor
        titleLabel.lineBreakMode = .byTruncatingTail
        addSubview(titleLabel)

        closeButton.isBordered = false
        closeButton.target = self
        closeButton.action = #selector(closePressed)
        ScribbleLabels.identify(closeButton, "aere.relay.drawer.close", label: "Close")
        addSubview(closeButton)

        inspectorView.identifierPrefix = "aere.relay.drawer"
        inspectorView.showsHeaderClose = false
        inspectorView.onTabChange = { [weak self] tab in
            guard let self, let run = self.run else { return }
            self.tab = tab
            self.inspectorView.update(
                run: run,
                cardsByHandoffID: self.cardsByHandoffID,
                attachedEntriesByHandoffID: self.attachedEntriesByHandoffID,
                tab: tab
            )
        }
        addSubview(inspectorView)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func show(
        _ run: CoordinatorRelay.Run,
        cardsByHandoffID: [Int: AgentPaneCard] = [:],
        attachedEntriesByHandoffID: [Int: [Int]] = [:]
    ) {
        self.run = run
        self.cardsByHandoffID = cardsByHandoffID
        self.attachedEntriesByHandoffID = attachedEntriesByHandoffID
        titleLabel.stringValue = run.drawerTitle
        inspectorView.update(
            run: run,
            cardsByHandoffID: cardsByHandoffID,
            attachedEntriesByHandoffID: attachedEntriesByHandoffID,
            tab: tab
        )
        needsLayout = true
    }

    @objc private func closePressed() { onClose?() }

    override func layout() {
        super.layout()
        let pad: CGFloat = 14
        closeButton.frame = NSRect(x: bounds.width - pad - 24, y: 12, width: 24, height: 24)
        titleLabel.frame = NSRect(x: pad, y: 12, width: max(20, closeButton.frame.minX - pad - 8), height: 26)
        inspectorView.frame = NSRect(x: 10, y: 48, width: max(20, bounds.width - 20), height: max(20, bounds.height - 58))
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        ctx.setFillColor(AereTheme.Swatch.card.cgColor(dark: dark))
        ctx.fill(bounds)
        ctx.setStrokeColor(AereTheme.Swatch.rule.cgColor(dark: dark))
        ctx.setLineWidth(1.5)
        ctx.move(to: CGPoint(x: 0.75, y: 0))
        ctx.addLine(to: CGPoint(x: 0.75, y: bounds.height))
        ctx.strokePath()
    }
}
