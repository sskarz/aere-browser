//
//  ProjectThreadBar.swift
//  Aere Browser
//
//  (Project page like Claude Projects, 2026-12-16) The bar over a thread open in the threads panel: ‹ back to the list
//  (`aere.thread.header.back`; Esc and ⌘[ too), the agent's logo, "Local model blueprint"
//  (`aere.thread.header.title`, a double-click renames it in place), its usage ring once its agent reports any, and ⋯
//  (`aere.thread.header.menu`: the thread row's own menu). The thread's chat sits under it (`AgentPaneController`'s
//  thread pane); the coordinator's chat stays beside the panel.
//

import AereAgentKit
import AppKit
import Foundation

final class ProjectThreadBar: FlippedDrawnView, NSTextFieldDelegate {
    struct Model: Equatable {
        var kind: AgentPaneAgentKind
        /// "Fix export" (its id is only in the tooltip).
        var title: String
        var threadID: String?
    }

    private(set) var model: Model?
    private(set) var threadKey: UUID?
    var onBack: (() -> Void)?
    var onMenu: ((NSView) -> Void)?
    var onUsage: ((NSView) -> Void)?
    /// A new name typed in place, for the thread the bar showed when the field opened.
    var onRename: ((String) -> Void)?

    let backButton = ScribbleIconButton(glyph: .back, identifier: "aere.thread.header.back", label: "Back to the threads")
    let logo = AgentBrandLogoView(logo: nil, size: 18)
    let pinBadge = NSImageView()
    let titleLabel = NSTextField(labelWithString: "")
    let tasksPill = ProjectThreadTasksPill(frame: .zero)
    let usageButton = AgentInkwellButton(identifier: "aere.thread.header.usage")
    let machineChip = AgentMachineChip(identifier: "aere.thread.header.machine")
    let menuButton = ScribbleIconButton(glyph: .more, identifier: "aere.thread.header.menu", label: "Thread menu")
    let renameField = NSTextField(string: "")
    private(set) var isRenaming = false
    private var tasksPopover: NSPopover?
    private var tasksPopoverView: ProjectThreadTasksPopoverView?
    private var observers: [NSObjectProtocol] = []

    static let height: CGFloat = 52

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        ScribbleLabels.identify(self, "aere.thread.header", label: "Thread")
        setAccessibilityElement(false)
        backButton.target = self
        backButton.action = #selector(backPressed)
        backButton.toolTip = "Back to the threads (Esc)"
        menuButton.target = self
        menuButton.action = #selector(menuPressed)
        menuButton.toolTip = "Tasks, pin, copy ID, rename, or resolve"
        pinBadge.image = NSImage(systemSymbolName: "pin.fill", accessibilityDescription: "Pinned")
        pinBadge.contentTintColor = AereTheme.Swatch.accent.nsColor
        pinBadge.imageScaling = .scaleProportionallyDown
        pinBadge.isHidden = true
        tasksPill.onPress = { [weak self] _ in self?.toggleTasksPopover() }
        tasksPill.onSizeChanged = { [weak self] in self?.needsLayout = true }
        usageButton.onPress = { [weak self] view in self?.onUsage?(view) }
        let font = AereTheme.nsBodyFont(size: 15, weight: .semibold)
        titleLabel.font = font
        titleLabel.textColor = AereTheme.Swatch.ink.nsColor
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.maximumNumberOfLines = 1
        ScribbleLabels.identify(titleLabel, "aere.thread.header.title", label: "Thread")
        ScribbleLabels.makePlain(renameField, font: font, multiline: false)
        ScribbleLabels.identify(renameField, "aere.thread.header.rename", label: "Name")
        renameField.delegate = self
        renameField.isHidden = true
        [backButton, logo, pinBadge, titleLabel, tasksPill, usageButton, machineChip, menuButton, renameField].forEach(addSubview)
        installObservers()
    }

    isolated deinit {
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
    }

    private func installObservers() {
        observers.append(NotificationCenter.default.addObserver(forName: AgentPaneChat.tasksDidChangeNotification, object: nil, queue: .main) { [weak self] note in
            MainActor.assumeIsolated {
                guard let self, let key = self.threadKey, (note.object as? UUID) == key else { return }
                self.refreshThreadExtras()
            }
        })
        observers.append(NotificationCenter.default.addObserver(forName: ProjectSpaces.didChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshThreadExtras() }
        })
    }

    func setThreadKey(_ key: UUID?) {
        guard key != threadKey else {
            refreshThreadExtras()
            return
        }
        closeTasksPopover()
        threadKey = key
        refreshThreadExtras()
    }

    func refreshThreadExtras() {
        // Strictly scoped to the explicit selected thread UUID — never falls back to a global label match.
        guard let resolvedKey = threadKey else {
            if !pinBadge.isHidden { pinBadge.isHidden = true; needsLayout = true }
            if !tasksPill.isHidden {
                tasksPill.update(tasks: [])
                closeTasksPopover()
                needsLayout = true
            }
            return
        }
        let isPinned = ProjectCoordinator.isPinned(resolvedKey)
        if pinBadge.isHidden == isPinned {
            pinBadge.isHidden = !isPinned
            needsLayout = true
        }
        let tasks = ProjectSpaces.allChats.first(where: { $0.projectKey == resolvedKey && $0.phase != .closed })?.tasks ?? []
        let hadTasks = !tasksPill.isHidden
        tasksPill.update(tasks: tasks)
        if tasks.isEmpty {
            closeTasksPopover()
        } else if let popoverView = tasksPopoverView, let popover = tasksPopover, popover.isShown {
            popoverView.update(tasks: tasks, threadTitle: model?.title ?? "Tasks")
            popover.contentSize = popoverView.frame.size
        }
        if hadTasks != !tasksPill.isHidden {
            needsLayout = true
        }
    }

    private func toggleTasksPopover() {
        if let popover = tasksPopover, popover.isShown {
            popover.performClose(nil)
            return
        }
        guard !tasksPill.tasks.isEmpty else { return }
        let view = ProjectThreadTasksPopoverView(tasks: tasksPill.tasks, threadTitle: model?.title ?? "Tasks")
        let vc = NSViewController()
        vc.view = view
        let popover = NSPopover()
        popover.behavior = .transient
        popover.contentViewController = vc
        popover.contentSize = view.frame.size
        popover.delegate = self
        popover.show(relativeTo: tasksPill.bounds, of: tasksPill, preferredEdge: .maxY)
        tasksPopover = popover
        tasksPopoverView = view
        tasksPill.isExpanded = true
    }

    private func closeTasksPopover() {
        tasksPopover?.performClose(nil)
        tasksPopover = nil
        tasksPopoverView = nil
        tasksPill.isExpanded = false
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var mouseDownCanMoveWindow: Bool { false }

    func apply(_ model: Model) {
        guard model != self.model else { return }
        // A rename left open is cancelled when another thread comes, or its name changes meanwhile.
        endRename(commit: false)
        self.model = model
        logo.logo = AgentBrandLogo.forAgent(model.kind.rawValue)
        titleLabel.stringValue = model.title
        titleLabel.toolTip = model.threadID.map { "\($0) · \(model.title)" } ?? model.title
        titleLabel.setAccessibilityValue(model.title)
        refreshThreadExtras()
        needsLayout = true
    }

    func showUsage(_ usage: AgentChatUsage?) {
        let had = usageButton.hasUsage
        usageButton.show(usage)
        if had != usageButton.hasUsage { needsLayout = true }
    }

    @objc private func backPressed() { onBack?() }
    @objc private func menuPressed() {
        let menu = ProjectThreadHeaderMenuBuilder.build(
            threadKey: threadKey,
            title: model?.title ?? "Thread",
            threadID: model?.threadID,
            tasks: tasksPill.tasks,
            onOpenTasks: { [weak self] in self?.toggleTasksPopover() },
            onRename: { [weak self] in self?.beginRename() }
        )
        BrowserWindowController.lastProjectMenu = menu
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: menuButton.bounds.height + 4), in: menuButton)
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? {
        // The title's clicks are the bar's (a double-click renames).
        let hit = super.hitTest(point)
        return hit === titleLabel || hit === logo ? self : hit
    }
    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2, titleLabel.frame.contains(convert(event.locationInWindow, from: nil)) { beginRename() }
    }

    // MARK: Renaming in place

    func beginRename() {
        guard !isRenaming, let model else { return }
        isRenaming = true
        renameField.stringValue = model.title
        renameField.isHidden = false
        titleLabel.isHidden = true
        needsLayout = true
        layoutSubtreeIfNeeded()
        window?.makeFirstResponder(renameField)
        renameField.currentEditor()?.selectAll(nil)
    }

    func endRename(commit: Bool) {
        guard isRenaming else { return }
        isRenaming = false
        let text = renameField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        renameField.isHidden = true
        titleLabel.isHidden = false
        if window?.firstResponder === renameField.currentEditor() { window?.makeFirstResponder(nil) }
        if commit, !text.isEmpty { onRename?(text) }
        needsLayout = true
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        if selector == #selector(NSResponder.cancelOperation(_:)) { endRename(commit: false); return true }
        if selector == #selector(NSResponder.insertNewline(_:)) { endRename(commit: true); return true }
        return false
    }

    func controlTextDidEndEditing(_ obj: Notification) { endRename(commit: true) }

    // MARK: Layout

    override func layout() {
        super.layout()
        let mid = floor((bounds.height - 1) / 2)
        backButton.frame = NSRect(x: 12, y: mid - 14, width: 28, height: 28)
        menuButton.frame = NSRect(x: bounds.width - 14 - 28, y: mid - 14, width: 28, height: 28)
        var right = menuButton.frame.minX - 8
        usageButton.isHidden = !usageButton.hasUsage
        if !usageButton.isHidden {
            // Only the ring: the bar is narrow.
            usageButton.isCompact = true
            usageButton.frame = NSRect(x: right - AgentInkwellButton.compactWidth, y: mid - 12, width: AgentInkwellButton.compactWidth, height: 24)
            right = usageButton.frame.minX - 6
        }
        if machineChip.hasMachines {
            machineChip.isCompact = true
            machineChip.frame = NSRect(x: right - AgentMachineChip.compactWidth, y: mid - AgentMachineChip.height / 2, width: AgentMachineChip.compactWidth, height: AgentMachineChip.height)
            right = machineChip.frame.minX - 6
        }
        if !tasksPill.isHidden {
            let maxPill = max(ProjectThreadTasksPill.minWidth, min(ProjectThreadTasksPill.maxWidth, right - backButton.frame.maxX - 110))
            let pillWidth = min(tasksPill.preferredWidth, maxPill)
            if pillWidth >= ProjectThreadTasksPill.minWidth {
                tasksPill.frame = NSRect(x: right - pillWidth, y: mid - ProjectThreadTasksPill.height / 2, width: pillWidth, height: ProjectThreadTasksPill.height)
                right = tasksPill.frame.minX - 8
            }
        }
        logo.frame = NSRect(x: backButton.frame.maxX + 8, y: mid - 9, width: 18, height: 18)
        var x = logo.frame.maxX + 8
        if !pinBadge.isHidden {
            pinBadge.frame = NSRect(x: x, y: mid - 6, width: 12, height: 12)
            x = pinBadge.frame.maxX + 5
        }
        titleLabel.frame = NSRect(x: x, y: mid - 10, width: max(0, right - x), height: 20)
        if isRenaming { renameField.frame = NSRect(x: x, y: mid - 10, width: max(0, min(420, right - x)), height: 20) }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.setStrokeColor(AereTheme.Swatch.rule.cgColor(dark: AereTheme.Swatch.isDark(effectiveAppearance)))
        ctx.setLineWidth(1)
        ctx.move(to: CGPoint(x: 0, y: bounds.height - 0.5))
        ctx.addLine(to: CGPoint(x: bounds.width, y: bounds.height - 0.5))
        ctx.strokePath()
    }
}

extension ProjectThreadBar: NSPopoverDelegate {
    func popoverDidClose(_ notification: Notification) {
        tasksPopover = nil
        tasksPopoverView = nil
        tasksPill.isExpanded = false
    }
}
