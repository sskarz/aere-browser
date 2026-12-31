//
//  ProjectRelayCapsuleRow.swift
//  Aere Browser
//
//  (a19 Option A) Ink Relay Capsule + expandable Grouped Thread Drawer for Mac coordinator transcripts.
//  Consecutive `ProjectNoteLineRow` entries collapse into a single calm capsule:
//  - Live: ink border + hard offset shadow, blue-tinted opposing-arrow glyph with smooth opposing motion,
//    thread/handoff counts, status dots, and latest handoff subtitle.
//  - Settled: quiet border, soft field fill, no shadow, concise summary.
//  - Click: expands smoothly into the Grouped Thread Drawer (`By thread` / `Timeline`), with optional
//    `Side drawer` dock button; clicking any row opens that thread.
//

import AereAgentKit
import AppKit
import Foundation

final class ProjectRelayCapsuleRow: AgentPaneRowView {
    private(set) var run: CoordinatorRelay.Run
    private(set) var foldedStepsText: String = ""
    let toggleButton = NSButton(title: "", target: nil, action: nil)
    private let capsuleView = RelayCapsuleSurfaceView(frame: .zero)
    private let inspectorView = ProjectRelayInspectorView(frame: .zero)

    weak var memory: AgentPaneExpansionMemory? {
        didSet {
            syncFromMemory()
            apply()
        }
    }

    var onOpenThread: ((UUID) -> Void)? {
        didSet { inspectorView.onOpenThread = onOpenThread }
    }

    var onDockDrawer: ((CoordinatorRelay.Run) -> Void)? {
        didSet {
            inspectorView.canDock = onDockDrawer != nil
            needsLayout = true
        }
    }

    private var localExpanded = false
    private var localTab: CoordinatorRelay.Tab = .byThread

    var isExpanded: Bool {
        memory?.openRelays.contains(entry.id) ?? localExpanded
    }

    var selectedTab: CoordinatorRelay.Tab {
        memory?.relayInspectorTab[entry.id] ?? localTab
    }

    var byThreadButton: NSButton { inspectorView.byThreadButton }
    var timelineButton: NSButton { inspectorView.timelineButton }
    var dockButton: NSButton { inspectorView.dockButton }
    var closeButton: NSButton { inspectorView.closeButton }
    var rowButtons: [NSButton] { inspectorView.rowButtons }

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
        inspectorView.onClose = { [weak self] in
            self?.setExpanded(false)
        }
        inspectorView.onDock = { [weak self] in
            guard let self else { return }
            self.onDockDrawer?(self.run)
        }

        addSubview(capsuleView)
        addSubview(toggleButton)
        addSubview(inspectorView)
        apply()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func update(run: CoordinatorRelay.Run, foldedStepsText: String = "") {
        let changed = self.run != run || self.foldedStepsText != foldedStepsText
        self.run = run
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
        inspectorView.update(run: run, tab: selectedTab, foldedStepsText: foldedStepsText)
        inspectorView.isHidden = !open
        toggleButton.setAccessibilityLabel(run.spokenSummary)
        toggleButton.setAccessibilityValue(open ? "expanded" : "collapsed")
        toggleButton.setAccessibilityHelp("Shows grouped thread handoffs")
        ScribbleLabels.identify(self, "aere.relay.row.\(entry.id)", label: run.spokenSummary)
        needsLayout = true
        needsDisplay = true
    }

    private var capsuleHeight: CGFloat {
        let base: CGFloat = run.isLive ? 52 : 42
        return style.room(base)
    }

    override func height(forWidth width: CGFloat) -> CGFloat {
        let capH = capsuleHeight
        let shadowRoom: CGFloat = run.isLive ? 3 : 0
        guard isExpanded else { return capH + shadowRoom }
        return capH + shadowRoom + 8 + inspectorView.preferredHeight(forWidth: width)
    }

    override func layout() {
        super.layout()
        let shadowRoom: CGFloat = run.isLive ? 3 : 0
        let capWidth = max(40, bounds.width - shadowRoom)
        let capFrame = NSRect(x: 0, y: 0, width: capWidth, height: capsuleHeight)
        capsuleView.frame = capFrame
        toggleButton.frame = capFrame
        if isExpanded {
            let inspY = capFrame.maxY + shadowRoom + 8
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

// MARK: - Capsule Surface

private final class RelayCapsuleSurfaceView: FlippedDrawnView {
    var style: AgentPaneStyle = .side { didSet { applyLabels() } }
    private var run = CoordinatorRelay.Run(id: 0, handoffs: [], groups: [], isLive: false, isTrailing: false, activeThreadCount: 0)
    private var isOpen = false
    private let headlineLabel = NSTextField(labelWithString: "")
    private let countLabel = NSTextField(labelWithString: "")
    private let subtitleLabel = NSTextField(labelWithString: "")
    private let glyphView = RelayArrowsGlyphView(frame: .zero)
    private let chevronLabel = NSTextField(labelWithString: "")
    private var dotViews: [NSView] = []
    private var lastSubtitleText = ""

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        setAccessibilityElement(false)
        [headlineLabel, countLabel, subtitleLabel, chevronLabel].forEach {
            $0.lineBreakMode = .byTruncatingTail
            $0.maximumNumberOfLines = 1
            $0.setAccessibilityElement(false)
            addSubview($0)
        }
        glyphView.setAccessibilityElement(false)
        addSubview(glyphView)
        for _ in 0..<5 {
            let dot = NSView(frame: .zero)
            dot.wantsLayer = true
            dot.isHidden = true
            dot.setAccessibilityElement(false)
            addSubview(dot)
            dotViews.append(dot)
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func update(run: CoordinatorRelay.Run, isOpen: Bool) {
        let subtitleChanged = (run.latestSubtitle ?? "") != lastSubtitleText
        self.run = run
        self.isOpen = isOpen
        self.lastSubtitleText = run.latestSubtitle ?? ""
        applyLabels()
        glyphView.isLive = run.isLive
        if subtitleChanged, run.isLive, !AereTheme.reduceMotion, window != nil {
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = 0.25
            fade.toValue = 1
            fade.duration = 0.26
            fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
            subtitleLabel.wantsLayer = true
            subtitleLabel.layer?.add(fade, forKey: "relay.sub.swap")
        }
        needsLayout = true
        needsDisplay = true
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyLabels()
        needsDisplay = true
    }

    private func applyLabels() {
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        let mainFont = AereTheme.nsBodyFont(size: style.sized(13), weight: run.isLive ? .bold : .semibold)
        let countFont = NSFont.monospacedDigitSystemFont(ofSize: style.sized(12.5), weight: run.isLive ? .semibold : .medium)
        let subFont = AereTheme.nsBodyFont(size: style.sized(12), weight: .medium)
        headlineLabel.font = mainFont
        headlineLabel.textColor = run.isLive
            ? AereTheme.Swatch.ink.resolved(dark: dark)
            : AereTheme.Swatch.inkSecondary.resolved(dark: dark)
        headlineLabel.stringValue = run.headline

        countLabel.font = countFont
        countLabel.textColor = run.isLive
            ? AereTheme.Swatch.ink.resolved(dark: dark)
            : AereTheme.Swatch.inkSecondary.resolved(dark: dark)
        countLabel.stringValue = "\u{00B7} \(run.countLabel)"

        subtitleLabel.font = subFont
        subtitleLabel.textColor = AereTheme.Swatch.inkSecondary.resolved(dark: dark)
        subtitleLabel.stringValue = run.latestSubtitle ?? ""
        subtitleLabel.isHidden = !run.isLive || (run.latestSubtitle ?? "").isEmpty

        chevronLabel.font = AereTheme.nsBodyFont(size: style.sized(12.5), weight: .semibold)
        chevronLabel.textColor = AereTheme.Swatch.inkSecondary.resolved(dark: dark)
        if isOpen {
            chevronLabel.stringValue = "\u{25B4}" // ▴
        } else if run.isLive {
            chevronLabel.stringValue = "\u{25BE}" // ▾
        } else {
            chevronLabel.stringValue = "\u{25B8}" // ▸
        }

        let dots = run.statusDots
        for (idx, dot) in dotViews.enumerated() {
            guard idx < dots.count else {
                dot.isHidden = true
                dot.layer?.removeAnimation(forKey: "relay.dot.pulse")
                continue
            }
            dot.isHidden = false
            dot.layer?.cornerRadius = 3
            let status = dots[idx]
            let color: NSColor = switch status {
            case .running: AereTheme.Swatch.unread.resolved(dark: dark)
            case .needsYou: AereTheme.Swatch.warningText.resolved(dark: dark)
            case .failed, .stuck: AereTheme.Swatch.accent.resolved(dark: dark)
            case .done: AereTheme.Swatch.review.resolved(dark: dark).withAlphaComponent(0.8)
            }
            dot.layer?.backgroundColor = color.cgColor
            if status == .running, run.isLive, !AereTheme.reduceMotion {
                if dot.layer?.animation(forKey: "relay.dot.pulse") == nil {
                    let pulse = CABasicAnimation(keyPath: "opacity")
                    pulse.fromValue = 1.0
                    pulse.toValue = 0.38
                    pulse.duration = 1.0
                    pulse.autoreverses = true
                    pulse.repeatCount = .infinity
                    pulse.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                    dot.layer?.add(pulse, forKey: "relay.dot.pulse")
                }
            } else {
                dot.layer?.removeAnimation(forKey: "relay.dot.pulse")
                dot.layer?.opacity = 1
            }
        }
    }

    override func layout() {
        super.layout()
        let padL: CGFloat = 11
        let padR: CGFloat = 13
        let glyphSize = style.room(26)
        glyphView.frame = NSRect(x: padL, y: (bounds.height - glyphSize) / 2, width: glyphSize, height: glyphSize)

        let chevW: CGFloat = 16
        let chevH = ceil(chevronLabel.attributedStringValue.size().height)
        chevronLabel.frame = NSRect(x: bounds.width - padR - chevW, y: (bounds.height - chevH) / 2, width: chevW, height: chevH)

        let bodyX = glyphView.frame.maxX + 10
        let bodyMaxW = max(20, chevronLabel.frame.minX - 8 - bodyX)

        let showDots = bounds.width >= 360 && !run.statusDots.isEmpty
        let dotsCount = showDots ? run.statusDots.count : 0
        let dotsW: CGFloat = showDots ? CGFloat(dotsCount) * 6 + CGFloat(max(0, dotsCount - 1)) * 3 + 6 : 0

        let countSize = countLabel.attributedStringValue.size()
        let countW = ceil(countSize.width) + 2
        let headH = ceil(headlineLabel.attributedStringValue.size().height)
        let headAvail = max(24, bodyMaxW - countW - dotsW - 6)
        let headNat = ceil(headlineLabel.attributedStringValue.size().width) + 2
        let headW = min(headNat, headAvail)

        let topY: CGFloat
        if !subtitleLabel.isHidden {
            let subH = ceil(subtitleLabel.attributedStringValue.size().height)
            let totalH = headH + 2 + subH
            topY = max(4, (bounds.height - totalH) / 2)
            subtitleLabel.frame = NSRect(x: bodyX - 2, y: topY + headH + 2, width: bodyMaxW + 4, height: subH)
        } else {
            topY = max(4, (bounds.height - headH) / 2)
        }

        headlineLabel.frame = NSRect(x: bodyX - 2, y: topY, width: headW + 4, height: headH)
        let countX = bodyX + headW + 4
        countLabel.frame = NSRect(x: countX - 2, y: topY, width: countW + 4, height: headH)

        if showDots {
            var dx = countX + countW + 4
            let dy = topY + (headH - 6) / 2
            for idx in 0..<dotViews.count {
                if idx < dotsCount {
                    dotViews[idx].frame = NSRect(x: dx, y: dy, width: 6, height: 6)
                    dotViews[idx].isHidden = false
                    dx += 9
                } else {
                    dotViews[idx].isHidden = true
                }
            }
        } else {
            dotViews.forEach { $0.isHidden = true }
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        let radius: CGFloat = 14
        let borderW: CGFloat = (run.isLive || isOpen) ? 1.7 : 1.3
        let rect = bounds.insetBy(dx: borderW / 2, dy: borderW / 2)
        let path = CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)

        // Hard ink offset shadow for live capsules (matches `a19` Option A).
        if run.isLive {
            let shadowRect = rect.offsetBy(dx: 3, dy: 3)
            let shadowPath = CGPath(roundedRect: shadowRect, cornerWidth: radius, cornerHeight: radius, transform: nil)
            let shadowColor = dark ? NSColor.white.withAlphaComponent(0.22) : AereTheme.Swatch.ink.resolved(dark: false).withAlphaComponent(0.88)
            ctx.addPath(shadowPath)
            ctx.setFillColor(shadowColor.cgColor)
            ctx.fillPath()
        }

        let fillColor: NSColor = (run.isLive || isOpen)
            ? AereTheme.Swatch.card.resolved(dark: dark)
            : AereTheme.Swatch.field.resolved(dark: dark)
        let strokeColor: NSColor = (run.isLive || isOpen)
            ? AereTheme.Swatch.ink.resolved(dark: dark)
            : AereTheme.Swatch.rule.resolved(dark: dark)

        ctx.addPath(path)
        ctx.setFillColor(fillColor.cgColor)
        ctx.fillPath()
        ctx.addPath(path)
        ctx.setStrokeColor(strokeColor.cgColor)
        ctx.setLineWidth(borderW)
        ctx.strokePath()
    }
}

private final class RelayArrowsGlyphView: FlippedDrawnView {
    var isLive = false {
        didSet {
            guard isLive != oldValue else { return }
            updateMotion()
            needsDisplay = true
        }
    }
    private let topArrow = CAShapeLayer()
    private let bottomArrow = CAShapeLayer()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        [topArrow, bottomArrow].forEach {
            $0.fillColor = nil
            $0.lineWidth = 1.7
            $0.lineCap = .round
            $0.lineJoin = .round
            layer?.addSublayer($0)
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
        updatePaths()
    }

    override func layout() {
        super.layout()
        updatePaths()
        updateMotion()
    }

    private func updatePaths() {
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        let stroke = isLive
            ? AereTheme.Swatch.unread.cgColor(dark: dark)
            : AereTheme.Swatch.ink.cgColor(dark: dark)
        let side: CGFloat = min(bounds.width, bounds.height) * 0.62
        let ox = (bounds.width - side) / 2
        let oy = (bounds.height - side) / 2
        let sx = side / 18.0
        let sy = side / 18.0

        let top = CGMutablePath()
        top.move(to: CGPoint(x: ox + 2.5 * sx, y: oy + 6 * sy))
        top.addLine(to: CGPoint(x: ox + 12.5 * sx, y: oy + 6 * sy))
        top.move(to: CGPoint(x: ox + 9.5 * sx, y: oy + 3.2 * sy))
        top.addLine(to: CGPoint(x: ox + 12.6 * sx, y: oy + 6 * sy))
        top.addLine(to: CGPoint(x: ox + 9.5 * sx, y: oy + 8.8 * sy))
        topArrow.path = top
        topArrow.strokeColor = stroke

        let bottom = CGMutablePath()
        bottom.move(to: CGPoint(x: ox + 15.5 * sx, y: oy + 12 * sy))
        bottom.addLine(to: CGPoint(x: ox + 5.5 * sx, y: oy + 12 * sy))
        bottom.move(to: CGPoint(x: ox + 8.5 * sx, y: oy + 9.2 * sy))
        bottom.addLine(to: CGPoint(x: ox + 5.4 * sx, y: oy + 12 * sy))
        bottom.addLine(to: CGPoint(x: ox + 8.5 * sx, y: oy + 14.8 * sy))
        bottomArrow.path = bottom
        bottomArrow.strokeColor = stroke
    }

    private func updateMotion() {
        topArrow.removeAllAnimations()
        bottomArrow.removeAllAnimations()
        guard isLive, !AereTheme.reduceMotion else { return }
        let a = CABasicAnimation(keyPath: "transform.translation.x")
        a.fromValue = -1.0
        a.toValue = 2.0
        a.duration = 1.1
        a.autoreverses = true
        a.repeatCount = .infinity
        a.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        topArrow.add(a, forKey: "relay.slide.a")

        let b = CABasicAnimation(keyPath: "transform.translation.x")
        b.fromValue = 1.0
        b.toValue = -2.0
        b.duration = 1.1
        b.autoreverses = true
        b.repeatCount = .infinity
        b.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        bottomArrow.add(b, forKey: "relay.slide.b")
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        let rect = bounds.insetBy(dx: 0.65, dy: 0.65)
        let path = CGPath(roundedRect: rect, cornerWidth: 9, cornerHeight: 9, transform: nil)
        let fill = isLive
            ? AereTheme.Swatch.unread.resolved(dark: dark).withAlphaComponent(dark ? 0.24 : 0.12)
            : AereTheme.Swatch.ink.resolved(dark: dark).withAlphaComponent(dark ? 0.08 : 0.05)
        let border = isLive
            ? AereTheme.Swatch.unread.resolved(dark: dark).withAlphaComponent(0.55)
            : AereTheme.Swatch.rule.resolved(dark: dark)
        ctx.addPath(path)
        ctx.setFillColor(fill.cgColor)
        ctx.fillPath()
        ctx.addPath(path)
        ctx.setStrokeColor(border.cgColor)
        ctx.setLineWidth(1.3)
        ctx.strokePath()
    }
}

// MARK: - Grouped Thread Inspector (Inline Accordion + Dockable Side Drawer)

final class ProjectRelayInspectorView: FlippedDrawnView {
    var style: AgentPaneStyle = .side { didSet { rebuild() } }
    var identifierPrefix = "aere.relay"
    var canDock = false { didSet { dockButton.isHidden = !canDock; needsLayout = true } }
    var showsHeaderClose = true { didSet { closeButton.isHidden = !showsHeaderClose; needsLayout = true } }

    var onTabChange: ((CoordinatorRelay.Tab) -> Void)?
    var onOpenThread: ((UUID) -> Void)?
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
    private var selectedTab: CoordinatorRelay.Tab = .byThread
    private var foldedStepsText = ""
    private(set) var rowButtons: [NSButton] = []
    private var rowThreadIDs: [UUID?] = []

    static let headerHeight: CGFloat = 38
    static let maxListHeight: CGFloat = 280
    static let groupRowHeight: CGFloat = 48
    static let timelineRowHeight: CGFloat = 30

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

    func update(run: CoordinatorRelay.Run, tab: CoordinatorRelay.Tab, foldedStepsText: String = "") {
        self.run = run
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

    @objc private func rowPressed(_ sender: NSButton) {
        guard rowThreadIDs.indices.contains(sender.tag), let tid = rowThreadIDs[sender.tag] else { return }
        onOpenThread?(tid)
    }

    private func contentListHeight() -> CGFloat {
        let count = selectedTab == .byThread ? run.groups.count : run.timeline.count
        let each = selectedTab == .byThread ? style.room(Self.groupRowHeight) : style.room(Self.timelineRowHeight)
        return CGFloat(count) * each + CGFloat(max(0, count - 1)) * 2 + 10
    }

    func preferredHeight(forWidth width: CGFloat) -> CGFloat {
        let listH = min(Self.maxListHeight, contentListHeight())
        let footerH: CGFloat = foldedStepsText.isEmpty ? 0 : 22
        return Self.headerHeight + listH + footerH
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

        rowButtons.forEach { $0.removeFromSuperview() }
        listView.subviews.forEach { $0.removeFromSuperview() }
        rowButtons = []
        rowThreadIDs = []

        if selectedTab == .byThread {
            for (index, group) in run.groups.enumerated() {
                let button = makeGroupRowButton(group: group, index: index, dark: dark)
                listView.addSubview(button)
                rowButtons.append(button)
                rowThreadIDs.append(group.threadID)
            }
        } else {
            for (index, handoff) in run.timeline.enumerated() {
                let button = makeTimelineRowButton(handoff: handoff, index: index, dark: dark)
                listView.addSubview(button)
                rowButtons.append(button)
                rowThreadIDs.append(handoff.threadID)
            }
        }

        needsLayout = true
        needsDisplay = true
    }

    private func makeGroupRowButton(group: CoordinatorRelay.ThreadGroup, index: Int, dark: Bool) -> NSButton {
        let button = NSButton(title: "", target: self, action: #selector(rowPressed(_:)))
        button.tag = index
        button.isBordered = false
        button.alignment = .left
        button.refusesFirstResponder = true
        button.isEnabled = group.threadID != nil
        button.wantsLayer = true
        button.layer?.cornerRadius = 8
        let dot: String = switch group.status {
        case .running: "\u{25D0} " // ◐
        case .needsYou: "\u{25CF} " // ●
        case .failed, .stuck: "! "
        case .done: "\u{2713} " // ✓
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
        attr.append(NSAttributedString(string: "   \(group.countBadge)\n", attributes: [
            .font: NSFont.monospacedSystemFont(ofSize: style.sized(11), weight: .semibold),
            .foregroundColor: AereTheme.Swatch.inkSecondary.resolved(dark: dark),
        ]))
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = 2
        paragraph.lineBreakMode = .byTruncatingTail
        attr.append(NSAttributedString(string: group.previewText, attributes: [
            .font: AereTheme.nsBodyFont(size: style.sized(11.5), weight: .regular),
            .foregroundColor: AereTheme.Swatch.inkSecondary.resolved(dark: dark),
            .paragraphStyle: paragraph,
        ]))
        button.attributedTitle = attr
        button.toolTip = group.fullName
        ScribbleLabels.identify(button, "\(identifierPrefix).row.\(index)", label: "\(group.fullName), \(group.countBadge), \(group.previewText)")
        return button
    }

    private func makeTimelineRowButton(handoff: CoordinatorRelay.Handoff, index: Int, dark: Bool) -> NSButton {
        let button = NSButton(title: "", target: self, action: #selector(rowPressed(_:)))
        button.tag = index
        button.isBordered = false
        button.alignment = .left
        button.refusesFirstResponder = true
        button.isEnabled = handoff.threadID != nil
        button.wantsLayer = true
        button.layer?.cornerRadius = 7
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
        attr.append(NSAttributedString(string: handoff.displayName, attributes: [
            .font: AereTheme.nsBodyFont(size: style.sized(12), weight: .semibold),
            .foregroundColor: AereTheme.Swatch.ink.resolved(dark: dark),
        ]))
        if !handoff.meta.isEmpty {
            attr.append(NSAttributedString(string: "  \u{00B7} \(handoff.meta)", attributes: [
                .font: AereTheme.nsBodyFont(size: style.sized(11), weight: .regular),
                .foregroundColor: AereTheme.Swatch.inkSecondary.resolved(dark: dark),
            ]))
        }
        button.attributedTitle = attr
        button.toolTip = handoff.detail.isEmpty ? handoff.fullName : "\(handoff.fullName)\n\(handoff.detail)"
        ScribbleLabels.identify(button, "\(identifierPrefix).row.\(index)", label: handoff.lineText)
        return button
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

        let totalContentH = contentListHeight()
        listView.frame = NSRect(x: 0, y: 0, width: bounds.width, height: max(listH, totalContentH))

        let each = selectedTab == .byThread ? style.room(Self.groupRowHeight) : style.room(Self.timelineRowHeight)
        var y: CGFloat = 5
        for button in rowButtons {
            button.frame = NSRect(x: 8, y: y, width: max(20, bounds.width - 16), height: each)
            y += each + 2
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

/// Dockable right-side drawer wrapper (`a19` `.desk-drawer`) for inspecting a relay run beside the transcript.
final class ProjectRelayDrawerView: FlippedDrawnView {
    private let titleLabel = NSTextField(labelWithString: "")
    private let closeButton = NSButton(title: "\u{00D7}", target: nil, action: nil)
    private let inspectorView = ProjectRelayInspectorView(frame: .zero)
    private var tab: CoordinatorRelay.Tab = .byThread
    private var run: CoordinatorRelay.Run?

    var onOpenThread: ((UUID) -> Void)? {
        didSet { inspectorView.onOpenThread = onOpenThread }
    }
    var onClose: (() -> Void)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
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
            self.inspectorView.update(run: run, tab: tab)
        }
        addSubview(inspectorView)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func show(_ run: CoordinatorRelay.Run) {
        self.run = run
        titleLabel.stringValue = run.drawerTitle
        inspectorView.update(run: run, tab: tab)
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
