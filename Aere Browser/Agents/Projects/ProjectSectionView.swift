//
//  ProjectSectionView.swift
//  Aere Browser
//
//  (Project Spaces, step 2, 2026-12-13) The top of a project Space's sidebar (design B "Project Spaces", Notebook
//  style, light and dark): the project's name and folder, "Needs you · N" (the inbox, only while something waits) and
//  + (a new thread), then the Lead (step 3), then the threads with their state, each with the tabs its agent opened
//  right under it.
//
//    aere-browser                     [Needs you · 1] [+]
//    ~/GitHub/aere-browser
//    LEAD
//    (nib) Lead · Claude Code         planning tonight's work
//    THREADS · 2 WORKING
//    (logo) Fix Safari export button  own copy · aere/claude-3f2a   •
//       ▢ localhost:5173 — export test                              ×
//    (logo) Settings copy             Needs you · Run npm test?     !
//
//  Identifiers (tests): the section `aere.project`, its name `aere.project.name`, folder line `aere.project.folder`,
//  inbox `aere.project.inbox` (value = the count; hidden at 0), + `aere.project.newThread`, the Lead button `aere.project.addLead`,
//  thread rows `aere.project.thread.<n>` (value = the status word, help = the line), the Lead's row `aere.project.lead`,
//  tab rows `aere.project.tab.<uuid>` and their × `aere.project.tabClose.<uuid>`, the empty note `aere.project.empty`.
//

import AppKit
import Foundation
import SwiftUI

final class ProjectSectionView: FlippedView {
    private(set) var model: ProjectSectionModel?
    var onOpenThread: ((ObjectIdentifier) -> Void)?
    var onSelectTab: ((UUID) -> Void)?
    var onCloseTab: ((UUID) -> Void)?
    var onNewThread: ((NSView) -> Void)?
    var onInbox: ((NSView) -> Void)?
    var onFolder: (() -> Void)?
    var onAddLead: ((NSView) -> Void)?
    var threadMenu: ((ObjectIdentifier) -> NSMenu?)?
    /// (Step 3) Whether the "Add a Lead" button shows when the project has none.
    var offersLead = false { didSet { if offersLead != oldValue { rebuild() } } }

    private let folderButton = NSButton(title: "", target: nil, action: nil)
    let inboxButton = ScribbleNSButton(frame: .zero)
    let newThreadButton = ScribbleIconButton(glyph: .plus, identifier: "aere.project.newThread", label: "New Thread")
    let addLeadButton = ScribbleNSButton(frame: .zero)
    private let leadLabel = ProjectSectionView.smallCaps("LEAD")
    private let threadsLabel = ProjectSectionView.smallCaps("THREADS")
    private let emptyLabel = ScribbleLabels.body("No threads yet. Press + or type @claude in the Command Bar.", size: 11.5)
    private(set) var leadRow: ProjectThreadRowView?
    private(set) var threadRows: [ProjectThreadRowView] = []
    private(set) var tabRows: [ProjectTabRowView] = []
    /// (#1960) Whether the "Needs you" pill shows: only while something waits (count > 0). Its fade, if one runs.
    private(set) var showsInbox = false
    private var inboxRun: AereMotion.Run?
    /// The height the section needs at the width it was last laid out at.
    private(set) var preferredHeight: CGFloat = 0

    static let threadHeight: CGFloat = 40
    static let tabHeight: CGFloat = 26

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        ScribbleLabels.identify(self, "aere.project", label: "Project")
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        folderButton.isBordered = false
        folderButton.font = AereTheme.nsBodyFont(size: 11.5)
        folderButton.contentTintColor = AereTheme.Swatch.inkSecondary.nsColor
        folderButton.alignment = .left
        folderButton.lineBreakMode = .byTruncatingMiddle
        folderButton.target = self
        folderButton.action = #selector(folderPressed)
        folderButton.setAccessibilityIdentifier("aere.project.folder")
        folderButton.identifier = NSUserInterfaceItemIdentifier("aere.project.folder")
        folderButton.toolTip = "Show the project's folder in Finder"
        inboxButton.title = "Needs you"
        inboxButton.titleSize = 11.5
        inboxButton.style = .primary
        inboxButton.faceSwatch = .accent
        inboxButton.labelSwatch = .onInk
        inboxButton.isHidden = true
        inboxButton.target = self
        inboxButton.action = #selector(inboxPressed)
        ScribbleLabels.identify(inboxButton, "aere.project.inbox", label: "What needs you")
        inboxButton.toolTip = "What needs you in this project"
        newThreadButton.target = self
        newThreadButton.action = #selector(newThreadPressed)
        newThreadButton.toolTip = "New thread in this project"
        addLeadButton.title = "Add a Lead…"
        addLeadButton.font = AereTheme.nsBodyFont(size: 11.5, weight: .semibold)
        addLeadButton.target = self
        addLeadButton.action = #selector(addLeadPressed)
        ScribbleLabels.identify(addLeadButton, "aere.project.addLead", label: "Add a Lead")
        addLeadButton.toolTip = "A Lead is an agent that plans the work and hands it to threads. Only you answer their questions."
        ScribbleLabels.identify(emptyLabel, "aere.project.empty")
        [folderButton, inboxButton, newThreadButton, addLeadButton, leadLabel, threadsLabel, emptyLabel].forEach(addSubview)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    static func smallCaps(_ text: String) -> NSTextField {
        let label = ScribbleLabels.body(text, size: 10.5, swatch: .inkSecondary, weight: .heavy)
        label.attributedStringValue = NSAttributedString(string: text, attributes: [
            .font: AereTheme.nsBodyFont(size: 10.5, weight: .heavy), .kern: 0.8,
            .foregroundColor: AereTheme.Swatch.inkSecondary.nsColor,
        ])
        return label
    }

    // MARK: Content

    func apply(_ model: ProjectSectionModel?) {
        guard model != self.model else { return }
        let rebuildsRows = model?.lead != self.model?.lead || model?.threads != self.model?.threads
        // Another project (a Space switch) shows its own state at once: no fade carried over from the last one.
        let sameProject = model?.spaceID == self.model?.spaceID
        self.model = model
        isHidden = model == nil
        guard let model else {
            preferredHeight = 0
            // A later project starts with no pill (no fade left over from this one).
            inboxRun?.finish()
            showsInbox = false
            inboxButton.isEnabled = false
            inboxButton.isHidden = true
            inboxButton.layer?.opacity = 1
            return
        }
        let title = SectionHeaderView(title: model.name)
        title.setAccessibilityIdentifier("aere.project.name")
        headerView = title
        addSubview(title)
        folderButton.title = model.folderMissing ? "Folder not found. Right-click the Space to pick it again." : model.folderLine
        // (#1960) Nothing waiting: no pill at all (it used to stay as a grey "Needs you" whose menu said nothing
        // needed you). Mute lives in the Space menu too, so hiding it hides nothing else.
        if model.inboxCount > 0 { inboxButton.title = "Needs you · \(model.inboxCount)" }
        inboxButton.setAccessibilityValue(String(model.inboxCount))
        setInboxShown(model.inboxCount > 0, animated: sameProject)
        threadsLabel.stringValue = ""
        let working = model.workingCount > 0 ? " · \(model.workingCount) WORKING" : ""
        threadsLabel.attributedStringValue = NSAttributedString(string: "THREADS" + working, attributes: [
            .font: AereTheme.nsBodyFont(size: 10.5, weight: .heavy), .kern: 0.8,
            .foregroundColor: AereTheme.Swatch.inkSecondary.nsColor,
        ])
        if rebuildsRows { rebuild() }
        needsLayout = true
    }

    /// Shows or hides the pill with a short fade (AereMotion: instant when motion is off). Only the pill fades; the
    /// header's other parts keep their places, so nothing below moves.
    private func setInboxShown(_ shown: Bool, animated: Bool) {
        guard shown != showsInbox else { return }
        showsInbox = shown
        // Fading out, it's no longer something to press (its menu would say nothing needs you).
        inboxButton.isEnabled = shown
        let from = inboxButton.isHidden ? Float(0) : (inboxButton.layer?.presentation()?.opacity ?? inboxButton.layer?.opacity ?? 1)
        inboxRun?.finish()
        inboxRun = nil
        inboxButton.isHidden = false
        guard animated, let plan = AereMotion.plan(.sidebarRows, window: window) else {
            inboxButton.isHidden = !shown
            inboxButton.layer?.opacity = 1
            return
        }
        inboxButton.wantsLayer = true
        guard let layer = inboxButton.layer else {
            inboxButton.isHidden = !shown
            return
        }
        let step = AereMotion.Step(layer: layer, keyPath: "opacity", from: from, to: Float(shown ? 1 : 0))
        inboxRun = AereMotion.start(.sidebarRows, plan: plan, steps: [step]) { [weak self] in
            guard let self else { return }
            self.inboxRun = nil
            if !self.showsInbox {
                self.inboxButton.isHidden = true
                self.inboxButton.layer?.opacity = 1
            }
        }
    }

    private var headerView: SectionHeaderView? {
        didSet { if oldValue !== headerView { oldValue?.removeFromSuperview() } }
    }

    private func rebuild() {
        leadRow?.removeFromSuperview()
        leadRow = nil
        threadRows.forEach { $0.removeFromSuperview() }
        tabRows.forEach { $0.removeFromSuperview() }
        threadRows = []
        tabRows = []
        guard let model else { return }
        if let lead = model.lead {
            let row = makeRow(lead, identifier: "aere.project.lead")
            leadRow = row
        }
        for (index, thread) in model.threads.enumerated() {
            threadRows.append(makeRow(thread, identifier: "aere.project.thread.\(index)"))
        }
        needsLayout = true
    }

    private func makeRow(_ thread: ProjectSectionModel.Thread, identifier: String) -> ProjectThreadRowView {
        let row = ProjectThreadRowView(thread: thread, identifier: identifier)
        let key = thread.key
        row.onSelect = { [weak self] in self?.onOpenThread?(key) }
        row.menuProvider = { [weak self] in self?.threadMenu?(key) }
        addSubview(row)
        for tab in thread.tabs {
            let tabRow = ProjectTabRowView(tab: tab)
            let id = tab.id
            tabRow.onSelect = { [weak self] in self?.onSelectTab?(id) }
            tabRow.onClose = { [weak self] in self?.onCloseTab?(id) }
            addSubview(tabRow)
            tabRows.append(tabRow)
            row.tabRows.append(tabRow)
        }
        return row
    }

    // MARK: Layout

    /// Lays the section out for `width` and returns its height.
    @discardableResult
    func layout(width: CGFloat) -> CGFloat {
        guard let model else {
            preferredHeight = 0
            return 0
        }
        var y: CGFloat = 0
        let buttonsRight = width - 2
        newThreadButton.frame = NSRect(x: buttonsRight - 26, y: -2, width: 26, height: 26)
        // The pill's own size (label + padding + shadow), a little shorter than a full button so the header stays one
        // line; tall enough that the label clears the outline.
        let inboxWidth = min(130, ceil(inboxButton.intrinsicContentSize.width) - 8)
        let inboxHeight = 21 + AereTheme.shadowOffset
        inboxButton.frame = NSRect(x: newThreadButton.frame.minX - 4 - inboxWidth, y: 12 - inboxHeight / 2,
                                   width: inboxWidth, height: inboxHeight)
        // The name gets the pill's room while there's no pill.
        let nameRight = showsInbox ? inboxButton.frame.minX : newThreadButton.frame.minX
        headerView?.frame = NSRect(x: 2, y: 0, width: max(40, nameRight - 8), height: 24)
        y = 26
        folderButton.frame = NSRect(x: 2, y: y, width: width - 4, height: 16)
        y += 22
        let showsLeadArea = model.lead != nil || offersLead
        leadLabel.isHidden = !showsLeadArea
        addLeadButton.isHidden = model.lead != nil || !offersLead
        if showsLeadArea {
            leadLabel.frame = NSRect(x: 4, y: y, width: width - 8, height: 14)
            y += 18
            if let leadRow {
                y = place(leadRow, at: y, width: width)
            } else {
                addLeadButton.frame = NSRect(x: 2, y: y, width: min(width - 4, 120), height: 26)
                y += 30
            }
            y += 4
        }
        threadsLabel.frame = NSRect(x: 4, y: y, width: width - 8, height: 14)
        y += 18
        emptyLabel.isHidden = !model.threads.isEmpty
        if model.threads.isEmpty {
            emptyLabel.frame = NSRect(x: 4, y: y, width: width - 8, height: 30)
            emptyLabel.maximumNumberOfLines = 2
            emptyLabel.lineBreakMode = .byWordWrapping
            y += 34
        }
        for row in threadRows { y = place(row, at: y, width: width) }
        preferredHeight = y
        return y
    }

    private func place(_ row: ProjectThreadRowView, at top: CGFloat, width: CGFloat) -> CGFloat {
        var y = top
        row.frame = NSRect(x: 0, y: y, width: width, height: Self.threadHeight)
        y += Self.threadHeight + 2
        for tab in row.tabRows {
            tab.frame = NSRect(x: 22, y: y, width: width - 22, height: Self.tabHeight)
            y += Self.tabHeight + 1
        }
        return y + 2
    }

    override func layout() {
        super.layout()
        layout(width: bounds.width)
    }

    // MARK: Actions

    @objc private func folderPressed() { onFolder?() }
    @objc private func inboxPressed() { onInbox?(inboxButton) }
    @objc private func newThreadPressed() { onNewThread?(newThreadButton) }
    @objc private func addLeadPressed() { onAddLead?(addLeadButton) }
}

// MARK: - A thread's row

final class ProjectThreadRowView: FlippedDrawnView {
    let thread: ProjectSectionModel.Thread
    var onSelect: (() -> Void)?
    var menuProvider: (() -> NSMenu?)?
    /// The tab rows under it (laid out right below).
    var tabRows: [ProjectTabRowView] = []
    private let titleLabel = ScribbleLabels.body("", size: 13, swatch: .ink, weight: .medium)
    private let lineLabel = ScribbleLabels.body("", size: 11, swatch: .inkSecondary)
    private var hovering = false { didSet { if hovering != oldValue { needsDisplay = true } } }
    private var trackingArea: NSTrackingArea?
    private let seed: Int

    init(thread: ProjectSectionModel.Thread, identifier: String) {
        self.thread = thread
        seed = AereTheme.seed(for: identifier + thread.title)
        super.init(frame: NSRect(x: 0, y: 0, width: 200, height: ProjectSectionView.threadHeight))
        titleLabel.stringValue = thread.title
        lineLabel.stringValue = thread.line
        [titleLabel, lineLabel].forEach(addSubview)
        ScribbleLabels.identify(self, identifier, label: thread.title)
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityValue(thread.unseen && thread.status == .ready ? "ready to review" : thread.status.rawValue)
        setAccessibilityHelp(thread.line)
        toolTip = "\(thread.title)\n\(thread.line)"
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { !isHidden && frame.contains(point) ? self : nil }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self)
        addTrackingArea(area)
        trackingArea = area
    }

    /// The pointer is over the view, whether or not it lights up (it doesn't under a capture picker's veil).
    private var pointerInside = false
    override func mouseEntered(with event: NSEvent) { pointerInside = true; refreshHoverForCapture() }
    override func mouseExited(with event: NSEvent) { pointerInside = false; refreshHoverForCapture() }
    /// Lights up while the pointer is over it, except while a capture picker is up in its window.
    func refreshHoverForCapture() { hovering = pointerInside && !CaptureOverlayView.isPicking(in: window) }
    override func mouseUp(with event: NSEvent) {
        guard bounds.contains(convert(event.locationInWindow, from: nil)) else { return }
        onSelect?()
    }
    override func accessibilityPerformPress() -> Bool {
        onSelect?()
        return true
    }
    override func menu(for event: NSEvent) -> NSMenu? { menuProvider?() }

    /// The mark at the row's end: "!" needs you, "…" waiting, "z" resting, "×" stopped; a red dot while it works or
    /// when its finished work hasn't been looked at.
    private var mark: String? {
        switch thread.status {
        case .needsYou: "!"
        case .waiting: "…"
        case .resting: "z"
        case .failed: "×"
        default: nil
        }
    }

    private var showsDot: Bool { mark == nil && (thread.status == .working || thread.unseen) }

    override func layout() {
        super.layout()
        let right = bounds.width - 22
        titleLabel.frame = NSRect(x: 30, y: 4, width: max(0, right - 30), height: 17)
        lineLabel.frame = NSRect(x: 30, y: 21, width: max(0, right - 30), height: 15)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        if thread.isSelected || hovering {
            let face = bounds.insetBy(dx: 1, dy: 1)
            ctx.addPath(ScribblePen.roughRoundedRect(face, radius: 10, seed: seed, wobble: 0.5, outline: false).cgPath)
            ctx.setFillColor((thread.isSelected ? AereTheme.Swatch.card : AereTheme.Swatch.paper).cgColor(dark: dark))
            ctx.fillPath()
            ctx.addPath(ScribblePen.roughRoundedRect(face, radius: 10, seed: seed, wobble: 0.5, outline: true).cgPath)
            ctx.setStrokeColor((thread.isSelected ? AereTheme.Swatch.ink : AereTheme.Swatch.inkSecondary).cgColor(dark: dark))
            ctx.setLineWidth(thread.isSelected ? AereTheme.line : 1)
            ctx.setLineCap(.round)
            ctx.strokePath()
        }
        if let logo = AgentBrandLogo.forAgent(thread.kind.rawValue) {
            ctx.saveGState()
            if thread.status == .resting || thread.status == .failed { ctx.setAlpha(0.5) }
            logo.draw(in: CGRect(x: 8, y: (bounds.height - 16) / 2, width: 16, height: 16), ctx: ctx, dark: dark)
            ctx.restoreGState()
        }
        let markX = bounds.width - 16
        if let mark {
            let color: AereTheme.Swatch = thread.status == .needsYou ? .accent : .inkSecondary
            let attributes: [NSAttributedString.Key: Any] = [.font: AereTheme.nsBodyFont(size: 12, weight: .heavy),
                                                             .foregroundColor: color.resolved(dark: dark)]
            let size = (mark as NSString).size(withAttributes: attributes)
            (mark as NSString).draw(at: CGPoint(x: markX - size.width / 2, y: (bounds.height - size.height) / 2), withAttributes: attributes)
        } else if showsDot {
            ctx.setFillColor(AereTheme.Swatch.accent.cgColor(dark: dark))
            ctx.fillEllipse(in: CGRect(x: markX - 3, y: bounds.midY - 3, width: 6, height: 6))
        }
    }
}

// MARK: - A tab under its thread

final class ProjectTabRowView: FlippedDrawnView {
    let tab: ProjectSectionModel.Tab
    var onSelect: (() -> Void)?
    var onClose: (() -> Void)?
    private let titleLabel = ScribbleLabels.body("", size: 12, swatch: .ink)
    let closeButton: ScribbleIconButton
    private var hovering = false {
        didSet {
            guard hovering != oldValue else { return }
            closeButton.isHidden = !(hovering || tab.isSelected)
            needsDisplay = true
        }
    }
    private var trackingArea: NSTrackingArea?

    init(tab: ProjectSectionModel.Tab) {
        self.tab = tab
        closeButton = ScribbleIconButton(glyph: .close, identifier: "aere.project.tabClose.\(tab.id.uuidString)", label: "Close Tab")
        super.init(frame: NSRect(x: 0, y: 0, width: 200, height: ProjectSectionView.tabHeight))
        titleLabel.stringValue = tab.title
        closeButton.lineWidth = 1.3
        closeButton.target = self
        closeButton.action = #selector(closePressed)
        closeButton.isHidden = !tab.isSelected
        [titleLabel, closeButton].forEach(addSubview)
        ScribbleLabels.identify(self, "aere.project.tab.\(tab.id.uuidString)", label: tab.title)
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityValue(tab.isSelected ? "selected" : "")
        toolTip = tab.title
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard !isHidden, frame.contains(point) else { return nil }
        let local = convert(point, from: superview)
        if !closeButton.isHidden, closeButton.frame.contains(local) { return closeButton }
        return self
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self)
        addTrackingArea(area)
        trackingArea = area
    }

    /// The pointer is over the view, whether or not it lights up (it doesn't under a capture picker's veil).
    private var pointerInside = false
    override func mouseEntered(with event: NSEvent) { pointerInside = true; refreshHoverForCapture() }
    override func mouseExited(with event: NSEvent) { pointerInside = false; refreshHoverForCapture() }
    /// Lights up while the pointer is over it, except while a capture picker is up in its window.
    func refreshHoverForCapture() { hovering = pointerInside && !CaptureOverlayView.isPicking(in: window) }
    override func mouseUp(with event: NSEvent) {
        guard bounds.contains(convert(event.locationInWindow, from: nil)) else { return }
        onSelect?()
    }
    override func accessibilityPerformPress() -> Bool {
        onSelect?()
        return true
    }

    @objc private func closePressed() { onClose?() }

    override func layout() {
        super.layout()
        closeButton.frame = NSRect(x: bounds.width - 24, y: (bounds.height - 22) / 2, width: 22, height: 22)
        titleLabel.frame = NSRect(x: 24, y: (bounds.height - 16) / 2, width: max(0, closeButton.frame.minX - 28), height: 16)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        let seed = AereTheme.seed(for: "aere.project.tab.\(tab.id.uuidString)")
        if tab.isSelected || hovering {
            let face = bounds.insetBy(dx: 1, dy: 1)
            ctx.addPath(ScribblePen.roughRoundedRect(face, radius: 8, seed: seed, wobble: 0.5, outline: false).cgPath)
            ctx.setFillColor((tab.isSelected ? AereTheme.Swatch.card : AereTheme.Swatch.paper).cgColor(dark: dark))
            ctx.fillPath()
            if tab.isSelected {
                ctx.addPath(ScribblePen.roughRoundedRect(face, radius: 8, seed: seed, wobble: 0.5, outline: true).cgPath)
                ctx.setStrokeColor(AereTheme.Swatch.ink.cgColor(dark: dark))
                ctx.setLineWidth(1.2)
                ctx.strokePath()
            }
        }
        // The agent's nib: this tab is one the thread's agent opened.
        let glyphRect = CGRect(x: 4, y: (bounds.height - 16) / 2, width: 16, height: 16)
        ctx.addPath(ScribbleGlyph.agent.path(in: glyphRect, seed: seed))
        ctx.setStrokeColor(AereTheme.Swatch.inkSecondary.cgColor(dark: dark))
        ctx.setLineWidth(1.3)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        ctx.strokePath()
        ctx.addPath(ScribbleGlyph.agentTip(in: glyphRect))
        ctx.setFillColor(AereTheme.Swatch.accent.cgColor(dark: dark))
        ctx.fillPath()
    }
}
