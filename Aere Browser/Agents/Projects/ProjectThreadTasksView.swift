//
//  ProjectThreadTasksView.swift
//  Aere Browser
//
//  Approved `a10` v3 Mac thread header components:
//  - `ProjectThreadTasksPill`: Live Tasks Progress Pill (`◐ Current task… 2/4` with animated spinner, or `✓ 4/4`; hidden when empty)
//  - `ProjectThreadTasksPopoverView`: Live-updating vertical timeline checklist popover with per-row VoiceOver accessibility
//  - `ProjectThreadHeaderMenuBuilder`: Focused `•••` thread header overflow menu (title header, Tasks, Pin/Unpin,
//    Copy ID, Rename thread, Show Folder in Finder, Resolve/Reopen thread — NO "Add a reminder", NO "Share link").
//

import AereAgentKit
import AppKit
import Foundation

// MARK: - Live Tasks Progress Pill

final class ProjectThreadTasksPill: FlippedDrawnView {
    private(set) var tasks: [AgentTaskItem] = []
    var isExpanded = false { didSet { if oldValue != isExpanded { needsDisplay = true } } }
    var onPress: ((NSView) -> Void)?
    var onSizeChanged: (() -> Void)?

    private var isHovered = false { didSet { if oldValue != isHovered { needsDisplay = true } } }
    private var trackingArea: NSTrackingArea?
    private var spinTimer: Timer?
    private var spinAngle: CGFloat = 0

    static let height: CGFloat = 28
    static let maxWidth: CGFloat = 240
    static let minWidth: CGFloat = 68

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        ScribbleLabels.identify(self, "aere.thread.tasks.pill", label: "Tasks")
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityHelp("Shows task checklist")
        isHidden = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    isolated deinit {
        spinTimer?.invalidate()
        spinTimer = nil
    }

    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        updateSpinnerState()
    }

    override var isHidden: Bool {
        didSet {
            if oldValue != isHidden { updateSpinnerState() }
        }
    }

    func update(tasks: [AgentTaskItem]) {
        guard tasks != self.tasks else { return }
        let oldWidth = preferredWidth
        self.tasks = tasks
        isHidden = tasks.isEmpty
        if !tasks.isEmpty {
            let progress = AgentTaskItem.progress(in: tasks)
            let label = progress.isComplete ? "All tasks done" : (progress.current?.title ?? "Tasks")
            toolTip = "\(label) · \(progress.menuSubtitle)"
            setAccessibilityValue("\(label), \(progress.menuSubtitle)")
        } else {
            toolTip = nil
            setAccessibilityValue(nil)
        }
        updateSpinnerState()
        invalidateIntrinsicContentSize()
        if preferredWidth != oldWidth { onSizeChanged?() }
        needsDisplay = true
    }

    private func updateSpinnerState() {
        let shouldSpin = window != nil
            && !isHidden
            && !tasks.isEmpty
            && !AgentTaskItem.progress(in: tasks).isComplete
            && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        if shouldSpin, spinTimer == nil {
            let timer = Timer(timeInterval: 1.0 / 30.0, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.spinAngle = (self.spinAngle + 0.13).truncatingRemainder(dividingBy: 2 * .pi)
                    self.needsDisplay = true
                }
            }
            RunLoop.main.add(timer, forMode: .common)
            spinTimer = timer
        } else if !shouldSpin, let timer = spinTimer {
            timer.invalidate()
            spinTimer = nil
        }
    }

    var preferredWidth: CGFloat {
        guard !tasks.isEmpty else { return 0 }
        let progress = AgentTaskItem.progress(in: tasks)
        let title = progress.isComplete ? "Done" : (progress.current?.title ?? "Tasks")
        let labelFont = AereTheme.nsBodyFont(size: 12, weight: .semibold)
        let countFont = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .bold)
        let titleWidth = (title as NSString).size(withAttributes: [.font: labelFont]).width
        let countWidth = (progress.countText as NSString).size(withAttributes: [.font: countFont]).width
        // left pad 8 + ring 14 + gap 6 + title + gap 6 + count + right pad 10 + shadow 2
        let needed = ceil(8 + 14 + 6 + min(145, titleWidth) + 6 + countWidth + 10 + 2)
        return max(Self.minWidth, min(Self.maxWidth, needed))
    }

    override var intrinsicContentSize: NSSize {
        NSSize(width: preferredWidth, height: Self.height)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow], owner: self)
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseEntered(with event: NSEvent) { isHovered = true }
    override func mouseExited(with event: NSEvent) { isHovered = false }
    override func mouseUp(with event: NSEvent) {
        if bounds.contains(convert(event.locationInWindow, from: nil)) { onPress?(self) }
    }

    override func accessibilityPerformPress() -> Bool {
        onPress?(self)
        return true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard !tasks.isEmpty, let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        let progress = AgentTaskItem.progress(in: tasks)
        let shadowOffset: CGFloat = 1.8
        let pillRect = bounds.insetBy(dx: 1, dy: 1).offsetBy(dx: -shadowOffset / 2, dy: -shadowOffset / 2)
        let radius = pillRect.height / 2

        // Hard ink shadow matching a10
        let shadowRect = pillRect.offsetBy(dx: shadowOffset, dy: shadowOffset)
        let shadowPath = CGPath(roundedRect: shadowRect, cornerWidth: radius, cornerHeight: radius, transform: nil)
        ctx.setFillColor(dark ? NSColor.white.withAlphaComponent(0.22).cgColor : AereTheme.Swatch.ink.cgColor(dark: false))
        ctx.addPath(shadowPath)
        ctx.fillPath()

        // Pill fill + 1.5pt ink border
        let pillPath = CGPath(roundedRect: pillRect, cornerWidth: radius, cornerHeight: radius, transform: nil)
        let fill: AereTheme.Swatch = isExpanded ? .button : (isHovered ? .hover : .card)
        ctx.setFillColor(fill.cgColor(dark: dark))
        ctx.addPath(pillPath)
        ctx.fillPath()
        ctx.setStrokeColor(AereTheme.Swatch.ink.cgColor(dark: dark))
        ctx.setLineWidth(1.5)
        ctx.addPath(pillPath)
        ctx.strokePath()

        // Left status ring / spinning arc / checkmark
        let ringRect = CGRect(x: pillRect.minX + 7, y: pillRect.midY - 7, width: 14, height: 14).insetBy(dx: 1, dy: 1)
        if progress.isComplete {
            let good = AereTheme.Swatch.review.cgColor(dark: dark)
            ctx.setFillColor(good.copy(alpha: 0.16) ?? good)
            ctx.fillEllipse(in: ringRect)
            ctx.setStrokeColor(good)
            ctx.setLineWidth(1.5)
            ctx.strokeEllipse(in: ringRect)
            ctx.setLineCap(.round)
            ctx.setLineJoin(.round)
            ctx.move(to: CGPoint(x: ringRect.minX + ringRect.width * 0.27, y: ringRect.midY + ringRect.height * 0.04))
            ctx.addLine(to: CGPoint(x: ringRect.minX + ringRect.width * 0.44, y: ringRect.minY + ringRect.height * 0.69))
            ctx.addLine(to: CGPoint(x: ringRect.minX + ringRect.width * 0.74, y: ringRect.minY + ringRect.height * 0.32))
            ctx.strokePath()
        } else {
            let inkColor = AereTheme.Swatch.ink.cgColor(dark: dark)
            ctx.setStrokeColor(inkColor.copy(alpha: 0.22) ?? inkColor)
            ctx.setLineWidth(1.8)
            ctx.strokeEllipse(in: ringRect)
            ctx.setStrokeColor(inkColor)
            ctx.setLineCap(.round)
            let sweep = max(CGFloat(0.24), CGFloat(progress.fraction)) * 2 * .pi
            let start = -.pi / 2 + spinAngle
            ctx.addArc(center: CGPoint(x: ringRect.midX, y: ringRect.midY), radius: ringRect.width / 2,
                       startAngle: start, endAngle: start + sweep, clockwise: false)
            ctx.strokePath()
        }

        // Right tabular count (`2/4` or `4/4`)
        let countFont = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .bold)
        let countColor = (progress.isComplete ? AereTheme.Swatch.review : AereTheme.Swatch.inkSecondary).nsColor
        let countAttrs: [NSAttributedString.Key: Any] = [.font: countFont, .foregroundColor: countColor]
        let countSize = (progress.countText as NSString).size(withAttributes: countAttrs)
        let countX = pillRect.maxX - 9 - countSize.width
        (progress.countText as NSString).draw(at: NSPoint(x: countX, y: pillRect.midY - countSize.height / 2), withAttributes: countAttrs)

        // Current task label truncated cleanly
        let labelText = progress.isComplete ? "Done" : (progress.current?.title ?? "Tasks")
        let labelFont = AereTheme.nsBodyFont(size: 12, weight: .semibold)
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        let labelAttrs: [NSAttributedString.Key: Any] = [
            .font: labelFont,
            .foregroundColor: AereTheme.Swatch.ink.nsColor,
            .paragraphStyle: style,
        ]
        let labelX = ringRect.maxX + 6.5
        let labelW = max(0, countX - 6 - labelX)
        let labelH = ceil(labelFont.ascender - labelFont.descender)
        if labelW > 8 {
            (labelText as NSString).draw(in: CGRect(x: labelX, y: pillRect.midY - labelH / 2, width: labelW, height: labelH),
                                         withAttributes: labelAttrs)
        }
    }
}

// MARK: - Live-Updating Tasks Timeline Popover

final class ProjectThreadTasksPopoverView: FlippedDrawnView {
    private(set) var tasks: [AgentTaskItem]
    private(set) var threadTitle: String
    private let scroll = NSScrollView()
    let listView = TimelineListView()

    static let popoverWidth: CGFloat = 320
    static let maxHeight: CGFloat = 380

    init(tasks: [AgentTaskItem], threadTitle: String) {
        self.tasks = tasks
        self.threadTitle = threadTitle
        let rowsHeight = max(60, TimelineListView.height(for: tasks, width: Self.popoverWidth - 36))
        let totalHeight = min(Self.maxHeight, 56 + rowsHeight + 16)
        super.init(frame: NSRect(x: 0, y: 0, width: Self.popoverWidth, height: totalHeight))
        ScribbleLabels.identify(self, "aere.thread.tasks.popover", label: "Tasks")
        setAccessibilityElement(false)

        listView.tasks = tasks
        scroll.documentView = listView
        scroll.hasVerticalScroller = rowsHeight + 72 > Self.maxHeight
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        addSubview(scroll)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// Updates the open popover in place when task items or the thread title change live.
    func update(tasks: [AgentTaskItem], threadTitle: String) {
        guard tasks != self.tasks || threadTitle != self.threadTitle else { return }
        self.tasks = tasks
        self.threadTitle = threadTitle
        listView.tasks = tasks
        let rowsHeight = max(60, TimelineListView.height(for: tasks, width: Self.popoverWidth - 36))
        let totalHeight = min(Self.maxHeight, 56 + rowsHeight + 16)
        scroll.hasVerticalScroller = rowsHeight + 72 > Self.maxHeight
        frame.size = NSSize(width: Self.popoverWidth, height: totalHeight)
        needsLayout = true
        needsDisplay = true
    }

    override func layout() {
        super.layout()
        let contentWidth = max(0, bounds.width - 36)
        let rowsHeight = TimelineListView.height(for: tasks, width: contentWidth)
        listView.frame = NSRect(x: 0, y: 0, width: contentWidth, height: rowsHeight)
        scroll.frame = NSRect(x: 18, y: 56, width: contentWidth, height: max(0, bounds.height - 64))
        listView.rebuildAccessibilityChildren()
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        ctx.setFillColor(AereTheme.Swatch.card.cgColor(dark: dark))
        ctx.fill(bounds)

        // Header: "Tasks" + progress badge
        let progress = AgentTaskItem.progress(in: tasks)
        let titleFont = NSFont(name: "NewYork-BoldItalic", size: 16) ?? AereTheme.nsBodyFont(size: 15, weight: .bold)
        ("Tasks" as NSString).draw(at: NSPoint(x: 18, y: 12), withAttributes: [
            .font: titleFont,
            .foregroundColor: AereTheme.Swatch.ink.nsColor,
        ])
        let subtitleFont = AereTheme.nsBodyFont(size: 11, weight: .medium)
        let subStyle = NSMutableParagraphStyle()
        subStyle.lineBreakMode = .byTruncatingTail
        (threadTitle as NSString).draw(in: CGRect(x: 18, y: 33, width: max(0, bounds.width - 140), height: 15), withAttributes: [
            .font: subtitleFont,
            .foregroundColor: AereTheme.Swatch.inkSecondary.nsColor,
            .paragraphStyle: subStyle,
        ])

        let badgeFont = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .bold)
        let badgeText = progress.menuSubtitle as NSString
        let badgeSize = badgeText.size(withAttributes: [.font: badgeFont])
        let badgeRect = CGRect(x: bounds.width - 18 - badgeSize.width - 16, y: 16, width: badgeSize.width + 16, height: 22)
        let badgePath = CGPath(roundedRect: badgeRect, cornerWidth: 11, cornerHeight: 11, transform: nil)
        let badgeTone = progress.isComplete ? AereTheme.Swatch.review : AereTheme.Swatch.ink
        ctx.setFillColor(badgeTone.cgColor(dark: dark).copy(alpha: 0.1) ?? badgeTone.cgColor(dark: dark))
        ctx.addPath(badgePath)
        ctx.fillPath()
        badgeText.draw(at: NSPoint(x: badgeRect.minX + 8, y: badgeRect.midY - badgeSize.height / 2), withAttributes: [
            .font: badgeFont,
            .foregroundColor: (progress.isComplete ? AereTheme.Swatch.review : AereTheme.Swatch.inkSecondary).nsColor,
        ])

        // Bottom hairline divider under header
        ctx.setStrokeColor(AereTheme.Swatch.rule.cgColor(dark: dark))
        ctx.setLineWidth(1)
        ctx.move(to: CGPoint(x: 0, y: 51.5))
        ctx.addLine(to: CGPoint(x: bounds.width, y: 51.5))
        ctx.strokePath()
    }

    final class TimelineListView: FlippedDrawnView {
        var tasks: [AgentTaskItem] = [] {
            didSet {
                rebuildAccessibilityChildren()
                needsDisplay = true
            }
        }
        private var rowElements: [NSAccessibilityElement] = []

        override init(frame frameRect: NSRect) {
            super.init(frame: frameRect)
            setAccessibilityElement(false)
            setAccessibilityRole(.list)
            setAccessibilityLabel("Task checklist")
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

        static func height(for tasks: [AgentTaskItem], width: CGFloat) -> CGFloat {
            layoutRows(for: tasks, width: width).last?.maxY ?? 0
        }

        private static func layoutRows(for tasks: [AgentTaskItem], width: CGFloat) -> [CGRect] {
            let textWidth = max(40, width - 32)
            var y: CGFloat = 10
            var frames: [CGRect] = []
            for (idx, task) in tasks.enumerated() {
                let font = AereTheme.nsBodyFont(size: 13, weight: task.status == .inProgress ? .bold : .medium)
                let rect = (task.title as NSString).boundingRect(
                    with: NSSize(width: textWidth, height: 200),
                    options: [.usesLineFragmentOrigin, .usesFontLeading],
                    attributes: [.font: font]
                )
                let rowHeight = max(20, ceil(rect.height))
                let stepHeight = rowHeight + (idx == tasks.count - 1 ? 6 : 16)
                frames.append(CGRect(x: 0, y: y, width: width, height: stepHeight))
                y += stepHeight
            }
            return frames
        }

        private static func statusWord(for status: AgentTaskItem.Status) -> String {
            switch status {
            case .completed: "Done"
            case .inProgress: "In progress"
            case .pending: "To do"
            }
        }

        func rebuildAccessibilityChildren() {
            let frames = Self.layoutRows(for: tasks, width: max(40, bounds.width))
            rowElements = zip(tasks.enumerated(), frames).map { pair, frame in
                let (index, task) = pair
                let element = NSAccessibilityElement()
                element.setAccessibilityParent(self)
                element.setAccessibilityRole(.staticText)
                element.setAccessibilityIdentifier("aere.thread.tasks.row.\(index)")
                element.setAccessibilityLabel(task.title)
                element.setAccessibilityValue(Self.statusWord(for: task.status))
                element.setAccessibilityFrameInParentSpace(frame)
                return element
            }
            setAccessibilityChildren(rowElements)
        }

        override func accessibilityChildren() -> [Any]? {
            if rowElements.count != tasks.count { rebuildAccessibilityChildren() }
            return rowElements
        }

        override func draw(_ dirtyRect: NSRect) {
            guard let ctx = NSGraphicsContext.current?.cgContext else { return }
            let dark = AereTheme.Swatch.isDark(effectiveAppearance)
            let textWidth = max(40, bounds.width - 32)
            let nodeX: CGFloat = 10
            var y: CGFloat = 10

            for (idx, task) in tasks.enumerated() {
                let isLast = idx == tasks.count - 1
                let font = AereTheme.nsBodyFont(size: 13, weight: task.status == .inProgress ? .bold : .medium)
                let textRect = (task.title as NSString).boundingRect(
                    with: NSSize(width: textWidth, height: 200),
                    options: [.usesLineFragmentOrigin, .usesFontLeading],
                    attributes: [.font: font]
                )
                let rowHeight = max(20, ceil(textRect.height))
                let stepHeight = rowHeight + (isLast ? 6 : 16)

                let nodeRect = CGRect(x: nodeX - 9, y: y + 1, width: 18, height: 18)

                // Vertical timeline connector stem
                if !isLast {
                    let stemColor = task.status == .completed
                        ? (AereTheme.Swatch.unread.cgColor(dark: dark).copy(alpha: 0.45) ?? AereTheme.Swatch.rule.cgColor(dark: dark))
                        : AereTheme.Swatch.rule.cgColor(dark: dark)
                    ctx.setStrokeColor(stemColor)
                    ctx.setLineWidth(2)
                    ctx.move(to: CGPoint(x: nodeX, y: nodeRect.maxY + 2))
                    ctx.addLine(to: CGPoint(x: nodeX, y: y + stepHeight - 1))
                    ctx.strokePath()
                }

                // Node circle
                switch task.status {
                case .completed:
                    ctx.setFillColor(AereTheme.Swatch.unread.cgColor(dark: dark))
                    ctx.fillEllipse(in: nodeRect)
                    ctx.setStrokeColor(AereTheme.Swatch.card.cgColor(dark: dark))
                    ctx.setLineWidth(1.8)
                    ctx.setLineCap(.round)
                    ctx.setLineJoin(.round)
                    ctx.move(to: CGPoint(x: nodeRect.minX + 4.8, y: nodeRect.midY + 0.4))
                    ctx.addLine(to: CGPoint(x: nodeRect.minX + 7.7, y: nodeRect.midY + 3.4))
                    ctx.addLine(to: CGPoint(x: nodeRect.minX + 13.0, y: nodeRect.midY - 3.2))
                    ctx.strokePath()
                case .inProgress:
                    let accent = AereTheme.Swatch.accent.cgColor(dark: dark)
                    ctx.setFillColor(accent.copy(alpha: 0.16) ?? accent)
                    ctx.fillEllipse(in: nodeRect)
                    ctx.setStrokeColor(accent)
                    ctx.setLineWidth(2)
                    ctx.strokeEllipse(in: nodeRect)
                    ctx.setFillColor(accent)
                    ctx.fillEllipse(in: nodeRect.insetBy(dx: 5.5, dy: 5.5))
                case .pending:
                    ctx.setFillColor(AereTheme.Swatch.card.cgColor(dark: dark))
                    ctx.fillEllipse(in: nodeRect)
                    ctx.setStrokeColor(AereTheme.Swatch.inkFaint.cgColor(dark: dark))
                    ctx.setLineWidth(1.8)
                    ctx.strokeEllipse(in: nodeRect)
                }

                // Task title (strikethrough when completed, bold when active)
                var attrs: [NSAttributedString.Key: Any] = [
                    .font: font,
                    .foregroundColor: (task.status == .inProgress ? AereTheme.Swatch.ink : AereTheme.Swatch.inkSecondary).nsColor,
                ]
                if task.status == .completed {
                    attrs[.strikethroughStyle] = NSUnderlineStyle.single.rawValue
                    attrs[.strikethroughColor] = AereTheme.Swatch.inkFaint.nsColor
                }
                (task.title as NSString).draw(in: CGRect(x: 30, y: y + 1, width: textWidth, height: rowHeight + 2), withAttributes: attrs)

                y += stepHeight
            }
        }
    }
}

// MARK: - Focused Thread ••• Header Menu Builder

@MainActor
enum ProjectThreadHeaderMenuBuilder {
    /// Builds the focused `a10` v3 thread header overflow menu:
    /// title header, Tasks (when tasks exist), Pin/Unpin, Copy ID, Rename thread, Show Folder in Finder, Resolve/Reopen thread.
    /// Explicitly omits "Add a reminder" and "Share link".
    static func build(
        threadKey: UUID?,
        title: String,
        threadID: String?,
        tasks: [AgentTaskItem],
        onOpenTasks: @escaping () -> Void,
        onRename: @escaping () -> Void
    ) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false

        let header = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        header.isEnabled = false
        header.identifier = NSUserInterfaceItemIdentifier("aere.thread.menu.header")
        menu.addItem(header)

        if !tasks.isEmpty {
            let progress = AgentTaskItem.progress(in: tasks)
            let item = menu.addAction("Tasks · \(progress.menuSubtitle)", "aere.thread.menu.tasks", onOpenTasks)
            item.toolTip = "Open the tasks checklist"
        }

        menu.addItem(.separator())

        if let threadKey {
            let pinned = ProjectCoordinator.isPinned(threadKey)
            menu.addAction(pinned ? "Unpin" : "Pin", "aere.thread.menu.pin") {
                ProjectCoordinator.setPinned(threadKey, !pinned)
            }
        }

        if let threadID, !threadID.isEmpty {
            menu.addAction("Copy ID", "aere.thread.menu.copyID") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(threadID, forType: .string)
            }
        }

        menu.addAction("Rename thread", "aere.thread.menu.rename", onRename)

        // Keep existing Mac "Show Folder in Finder" when the thread has a working folder on disk.
        let folder: URL? = threadKey.flatMap { key in
            if let chat = ProjectSpaces.allChats.first(where: { $0.projectKey == key && $0.phase != .closed }) {
                return chat.workplace.workingFolder
            }
            return ProjectChatStore.record(key)?.cwd.map { URL(fileURLWithPath: $0, isDirectory: true) }
        }
        if let folder, AgentWorkplaceMemory.isFolder(folder.path) {
            menu.addAction("Show Folder in Finder", "aere.menu.threadFolder") {
                if AgentPaneController.testRevealsInFinder { NSWorkspace.shared.activateFileViewerSelecting([folder]) }
            }
        }

        if let threadKey {
            menu.addItem(.separator())
            let isResolved: Bool = {
                if let chat = ProjectSpaces.allChats.first(where: { $0.projectKey == threadKey && $0.phase != .closed }) {
                    return ProjectCoordinator.isResolved(chat)
                }
                return ProjectChatStore.record(threadKey)?.resolved == true
            }()
            menu.addAction(isResolved ? "Reopen thread" : "Resolve thread", "aere.thread.menu.resolve") {
                if let chat = ProjectSpaces.allChats.first(where: { $0.projectKey == threadKey && $0.phase != .closed }) {
                    if ProjectCoordinator.isResolved(chat) {
                        ProjectCoordinator.reopenIfResolved(chat)
                    } else if let owner = ProjectSpaces.controller(of: chat) {
                        owner.closeChat(chat, ask: true)
                    }
                } else if ProjectChatStore.record(threadKey)?.resolved == true {
                    ProjectCoordinator.reopen(record: threadKey)
                } else {
                    ProjectCoordinator.resolve(record: threadKey, note: nil)
                }
            }
        }

        return menu
    }
}
