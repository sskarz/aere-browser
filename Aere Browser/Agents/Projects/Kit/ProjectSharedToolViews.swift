//
//  ProjectSharedToolViews.swift
//  Aere Browser
//
//  (Project tools, 2026-12-22, part 3) The MCP servers the person's agents have everywhere, as a project shows them:
//
//    - `ProjectSharedToolsBox`, under the Context tab's own tools: "From your agents' own settings", closed until it is
//      pressed (only then are the agents' settings read), with a switch for each. Off: only this project's chats go without it.
//    - `ProjectAddToolCard`, what "+ Add" opens: the ones already on this Mac, each with Move Here, and "Set up a tool" for a
//      new one (`ProjectToolCard`).
//

import AppKit
import Foundation

/// One server of the agents' own in the Context tab: "GitHub", "Claude Code and Codex", and its switch for this project.
final class ProjectSharedToolRowView: FlippedDrawnView {
    let tool: ProjectSharedTool
    let toggle: ScribbleToggle?
    private let nameLabel: NSTextField
    let lineLabel = ScribbleLabels.body("", size: 13)

    init(_ tool: ProjectSharedTool, index: Int) {
        self.tool = tool
        nameLabel = ScribbleLabels.body(tool.name, size: 15, swatch: .ink, weight: .medium)
        toggle = tool.agents.contains(where: ProjectSharedTools.canTurnOff)
            ? ScribbleToggle(identifier: "aere.context.shared.\(index).switch", label: "\(tool.name) in this project") : nil
        super.init(frame: .zero)
        ScribbleLabels.identify(self, "aere.context.shared.\(index)", label: tool.name)
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        toggle?.look = .onOff
        for label in [nameLabel, lineLabel] {
            label.lineBreakMode = .byTruncatingTail
            label.setAccessibilityElement(false)
            addSubview(label)
        }
        if let toggle { addSubview(toggle) }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func show(off: [String: [String]]) {
        let isOn = ProjectSharedTools.isOn(tool, off: off), without = ProjectSharedTools.agentsWithout(tool, off: off)
        toggle?.isOn = isOn
        let agents = ProjectSharedTools.names(tool.agents), stay = tool.agents.filter { !ProjectSharedTools.canTurnOff($0) }
        lineLabel.stringValue = if toggle == nil { "\(agents) · can’t be turned off for one project" }
            else if isOn { without.isEmpty ? agents : "\(agents) · Off here for \(ProjectSharedTools.names(without)) only" }
            else if stay.isEmpty { "\(agents) · Off in this project" }
            else { "Off in this project, but \(ProjectSharedTools.names(stay)) can’t leave it out" }
        lineLabel.toolTip = lineLabel.stringValue
        setAccessibilityValue(lineLabel.stringValue)
    }

    override func layout() {
        super.layout()
        let size = toggle?.intrinsicContentSize ?? .zero
        toggle?.frame = NSRect(x: bounds.width - size.width, y: (bounds.height - size.height) / 2, width: size.width, height: size.height)
        let width = bounds.width - (toggle == nil ? 0 : size.width + 10)
        nameLabel.frame = NSRect(x: 0, y: 4, width: width, height: 21)
        lineLabel.frame = NSRect(x: 0, y: 25, width: width, height: 18)
    }
}

/// "From your agents' own settings": closed, or a switch for each.
final class ProjectSharedToolsBox: FlippedDrawnView {
    private enum State: Equatable { case closed, loading, open(ProjectSharedTools.Found) }

    let titleButton = ProjectTextLinkButton(title: "", identifier: "aere.context.shared.title", size: 13)
    private let note = ScribbleLabels.body("", size: 13)
    private(set) var rows: [ProjectSharedToolRowView] = []
    private var state = State.closed
    private var project: UUID?
    private var off: [String: [String]] = [:]
    /// Its height changed.
    var onResize: (() -> Void)?
    /// Opened: what is on this Mac is wanted (`show`).
    var onOpen: (() -> Void)?
    var onSwitch: ((ProjectSharedTool, Bool) -> Void)?

    init() {
        super.init(frame: .zero)
        ScribbleLabels.identify(self, "aere.context.shared", label: "From your agents’ own settings")
        setAccessibilityElement(false)
        ScribbleLabels.identify(note, "aere.context.shared.note")
        note.lineBreakMode = .byWordWrapping
        note.maximumNumberOfLines = 3
        note.cell?.wraps = true
        titleButton.swatch = .inkSecondary
        titleButton.onPress = { [weak self] in
            guard let self else { return }
            let opens = self.state == .closed
            self.set(opens ? .loading : .closed)
            if opens { self.onOpen?() }
        }
        addSubview(titleButton)
        addSubview(note)
        set(.closed)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    var isOpen: Bool { state != .closed }
    var noteLine: String { note.stringValue }

    func apply(project: UUID?, off: [String: [String]]) {
        self.off = off
        if project != self.project {
            self.project = project
            set(.closed)
        } else {
            update()
        }
    }

    /// What was found for `project`; nothing when another one is shown by now, or it was closed again.
    func show(_ found: ProjectSharedTools.Found, for project: UUID) {
        if project == self.project, state != .closed { set(.open(found)) }
    }

    private func set(_ state: State) {
        self.state = state
        rows.forEach { $0.removeFromSuperview() }
        rows = []
        if case .open(let found) = state {
            rows = found.tools.enumerated().map { index, tool in
                let row = ProjectSharedToolRowView(tool, index: index)
                row.toggle?.target = self
                row.toggle?.action = #selector(switched(_:))
                addSubview(row)
                return row
            }
        }
        update()
        onResize?()
    }

    @objc private func switched(_ sender: ScribbleToggle) {
        guard let row = rows.first(where: { $0.toggle === sender }) else { return }
        onSwitch?(row.tool, sender.isOn)
    }

    private func update() {
        rows.forEach { $0.show(off: off) }
        let count = Set(off.values.joined()).count
        titleButton.title = "From your agents’ own settings\(count == 0 ? "" : " · \(count) off here") \(isOpen ? "▾" : "▸")"
        titleButton.setAccessibilityLabel("From your agents’ own settings")
        titleButton.setAccessibilityValue(isOpen ? "open" : "closed")
        note.stringValue = switch state {
        case .closed: ""
        case .loading: "Looking at what your agents have…"
        case .open(let found):
            [found.tools.isEmpty ? "None of your agents has a tool of its own." : "These are in every chat, unless you turn one off here.",
             found.unread.isEmpty ? "" : "Aere couldn’t read \(ProjectSharedTools.names(found.unread))’s settings."].filter { !$0.isEmpty }.joined(separator: " ")
        }
        needsLayout = true
    }

    private static let rowHeight: CGFloat = 48

    private func noteHeight(_ width: CGFloat) -> CGFloat {
        note.stringValue.isEmpty ? 0 : ceil(note.sizeThatFits(NSSize(width: width, height: 60)).height)
    }

    func height(width: CGFloat) -> CGFloat {
        let note = noteHeight(width)
        return 22 + (note == 0 ? 0 : note + 6) + CGFloat(rows.count) * Self.rowHeight
    }

    override func layout() {
        super.layout()
        titleButton.frame = NSRect(x: 0, y: 0, width: min(bounds.width, titleButton.preferredWidth), height: 22)
        let height = noteHeight(bounds.width)
        note.frame = NSRect(x: 0, y: 24, width: bounds.width, height: height)
        var y: CGFloat = height == 0 ? 22 : 28 + height
        for row in rows {
            row.frame = NSRect(x: 0, y: y, width: bounds.width, height: Self.rowHeight)
            y += Self.rowHeight
        }
    }
}

// MARK: - + Add

/// One server of the agents' own in the "Add a tool" card, with Move Here.
final class ProjectMovableToolRowView: FlippedDrawnView {
    let tool: ProjectSharedTool
    let moveButton: ScribbleNSButton
    private let nameLabel: NSTextField
    let lineLabel: NSTextField
    /// Why it can't move, or didn't.
    let problemLabel = ScribbleLabels.body("", size: 11.5, swatch: .warningText)

    init(_ tool: ProjectSharedTool, index: Int, target: AnyObject, action: Selector) {
        self.tool = tool
        moveButton = .make("Move Here", identifier: "aere.addToolCard.\(index).move", target: target, action: action)
        nameLabel = ScribbleLabels.body(tool.name, size: 13, swatch: .ink, weight: .medium)
        lineLabel = ScribbleLabels.body("In every \(ProjectSharedTools.names(tool.agents)) chat now", size: 11.5)
        super.init(frame: .zero)
        ScribbleLabels.identify(self, "aere.addToolCard.\(index)", label: tool.name)
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityValue(lineLabel.stringValue)
        moveButton.setAccessibilityLabel("Move \(tool.name) here")
        nameLabel.lineBreakMode = .byTruncatingTail
        // With all four agents the line needs a second row.
        lineLabel.lineBreakMode = .byWordWrapping
        lineLabel.maximumNumberOfLines = 3
        lineLabel.cell?.wraps = true
        problemLabel.lineBreakMode = .byWordWrapping
        problemLabel.maximumNumberOfLines = 4
        problemLabel.cell?.wraps = true
        [nameLabel, lineLabel, problemLabel, moveButton].forEach(addSubview)
        if let obstacle = tool.obstacle { say("It can’t move: \(obstacle)", isFinal: true) }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func say(_ problem: String?, isFinal: Bool = false) {
        problemLabel.stringValue = problem ?? ""
        problemLabel.textColor = (isFinal ? AereTheme.Swatch.inkSecondary : .warningText).nsColor
        if isFinal { moveButton.isHidden = true }
        setAccessibilityValue([lineLabel.stringValue, problemLabel.stringValue].filter { !$0.isEmpty }.joined(separator: ". "))
        needsLayout = true
    }

    private func problemHeight(_ width: CGFloat) -> CGFloat {
        problemLabel.stringValue.isEmpty ? 0 : ceil(problemLabel.sizeThatFits(NSSize(width: width, height: 90)).height) + 2
    }

    /// The width beside the button, and how tall the line is there.
    private func line(_ width: CGFloat) -> (width: CGFloat, height: CGFloat) {
        let beside = max(0, width - (moveButton.isHidden ? 0 : moveButton.intrinsicContentSize.width + 10))
        return (beside, max(15, ceil(lineLabel.sizeThatFits(NSSize(width: beside, height: 60)).height)))
    }

    func height(width: CGFloat) -> CGFloat { 27 + line(width).height + problemHeight(width) + 6 }

    override func layout() {
        super.layout()
        let size = moveButton.intrinsicContentSize
        moveButton.frame = NSRect(x: bounds.width - size.width, y: 3, width: size.width, height: size.height)
        let line = line(bounds.width)
        nameLabel.frame = NSRect(x: 0, y: 3, width: line.width, height: 18)
        lineLabel.frame = NSRect(x: 0, y: 21, width: line.width, height: line.height)
        problemLabel.frame = NSRect(x: 0, y: 24 + line.height, width: bounds.width, height: problemHeight(bounds.width))
    }
}

/// "Add a tool": move one that an agent already has, or set up a new one.
final class ProjectAddToolCard: OverlayCardView {
    private let subtitle: NSTextField
    private let haveHeading = ProjectContextView.heading("Already on this Mac")
    let note = ScribbleLabels.body("Looking at what your agents have…", size: 11.5)
    private let scroll = NSScrollView()
    private let list = FlippedView()
    private(set) var rows: [ProjectMovableToolRowView] = []
    private let newHeading = ProjectContextView.heading("Something new")
    private(set) var newButton: ScribbleNSButton!
    private let newHint = ScribbleLabels.body("A command that runs on this Mac, or a web address.", size: 11.5)
    private(set) var cancelButton: ScribbleNSButton!
    private(set) var isMoving = false

    var onNew: (() -> Void)?
    /// Moves one; why it couldn't, in a sentence (nil: it did).
    var move: ((ProjectSharedTool) async -> String?)?

    init(project: String) {
        subtitle = ScribbleLabels.body("Only chats in \(project) will have it.", size: 12.5)
        super.init(identifier: "aere.addToolCard", title: "Add a tool")
        ScribbleLabels.identify(note, "aere.addToolCard.note")
        note.setAccessibilityElement(true)
        subtitle.lineBreakMode = .byTruncatingTail
        note.lineBreakMode = .byWordWrapping
        note.maximumNumberOfLines = 4
        note.cell?.wraps = true
        newButton = .make("Set Up a Tool…", identifier: "aere.addToolCard.new", style: .primary, target: self, action: #selector(newClicked))
        cancelButton = .make("Cancel", identifier: "aere.addToolCard.cancel", target: self, action: #selector(cancelClicked))
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.documentView = list
        [subtitle, newHeading, newButton, newHint, haveHeading, note, scroll, cancelButton].forEach(addSubview)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func show(_ found: ProjectSharedTools.Found) {
        rows.forEach { $0.removeFromSuperview() }
        rows = found.tools.enumerated().map { index, tool in
            let row = ProjectMovableToolRowView(tool, index: index, target: self, action: #selector(moveClicked(_:)))
            list.addSubview(row)
            return row
        }
        let unread = found.unread.isEmpty ? "" : " Aere couldn’t read \(ProjectSharedTools.names(found.unread))’s settings."
        note.stringValue = (found.tools.isEmpty ? "None of your agents has a tool of its own."
            : "Moving one takes it out of the agents’ own settings, so your other chats stop loading it. You can move it back.") + unread
        resized()
    }

    @objc private func moveClicked(_ sender: NSButton) {
        guard !isMoving, let move, let row = rows.first(where: { $0.moveButton === sender }) else { return }
        setMoving(true)
        row.moveButton.title = "Checking…"
        row.say(nil)
        resized()
        // (It runs to its end, also when the card is closed: a tool is never left half moved.)
        Task { @MainActor [weak self] in
            let why = await move(row.tool)
            // (Moved: the card is gone.)
            guard let self, let why else { return }
            self.setMoving(false)
            row.moveButton.title = "Move Here"
            row.say(why)
            self.resized()
        }
    }

    private func setMoving(_ isMoving: Bool) {
        self.isMoving = isMoving
        rows.forEach { $0.moveButton.isEnabled = !isMoving }
        newButton.isEnabled = !isMoving
    }

    @objc private func newClicked() { onNew?() }
    @objc private func cancelClicked() { onCancel?() }

    private func resized() {
        superview?.needsLayout = true
        needsLayout = true
    }

    // MARK: Layout

    /// About five rows; more scroll.
    private static let mostListHeight: CGFloat = 250

    private func noteHeight(_ width: CGFloat) -> CGFloat { ceil(note.sizeThatFits(NSSize(width: width, height: 80)).height) }
    private func rowsHeight(_ width: CGFloat) -> CGFloat { rows.reduce(0) { $0 + $1.height(width: width) } }

    override func preferredSize(maxWidth: CGFloat) -> NSSize {
        let width = min(480, maxWidth), inner = width - AereTheme.shadowOffset - 2 - 2 * Self.padding
        let h = 16 + titleLabel.fittingSize.height + 14 + 24 + 26 + min(Self.mostListHeight, rowsHeight(inner)) + noteHeight(inner) + 18
            + 26 + 40 + 24 + 40 + Self.padding + AereTheme.shadowOffset + 2
        return NSSize(width: width, height: h)
    }

    override func layout() {
        super.layout()
        let r = contentRect
        var y = r.minY - 4
        subtitle.frame = NSRect(x: r.minX, y: y, width: r.width, height: 18)
        y += 28
        haveHeading.frame = NSRect(x: r.minX, y: y, width: r.width, height: 20)
        y += 26
        let all = rowsHeight(r.width), shown = min(Self.mostListHeight, all)
        scroll.frame = NSRect(x: r.minX, y: y, width: r.width, height: shown)
        list.frame = NSRect(x: 0, y: 0, width: r.width, height: all)
        var rowY: CGFloat = 0
        for row in rows {
            let height = row.height(width: r.width)
            row.frame = NSRect(x: 0, y: rowY, width: r.width, height: height)
            rowY += height
        }
        y += shown
        let height = noteHeight(r.width)
        note.frame = NSRect(x: r.minX, y: y, width: r.width, height: height)
        y += height + 18
        newHeading.frame = NSRect(x: r.minX, y: y, width: r.width, height: 20)
        y += 26
        let new = newButton.intrinsicContentSize, cancel = cancelButton.intrinsicContentSize
        newButton.frame = NSRect(x: r.minX, y: y, width: new.width, height: new.height)
        newHint.frame = NSRect(x: r.minX, y: y + 40, width: r.width, height: 16)
        y += 64
        cancelButton.frame = NSRect(x: r.maxX - cancel.width, y: y, width: cancel.width, height: cancel.height)
    }
}

extension BrowserWindowController {
    func wireProjectSharedTools(_ context: ProjectContextView) {
        context.sharedTools.onOpen = { [weak self, weak context] in
            guard let project = self?.openProjectID else { return }
            Task { @MainActor in
                let found = await ProjectSharedTools.find()
                ProjectSharedTools.tidy(found, in: project)
                self?.refreshProjectDesk()
                context?.sharedTools.show(found, for: project)
            }
        }
        context.sharedTools.onSwitch = { [weak self, weak context] tool, isOn in
            guard let self, let project = self.openProjectID else { return }
            let isSaved = ProjectSharedTools.turn(isOn, tool, in: project)
            if isSaved { return self.projectKitChanged(in: project) }
            self.refreshProjectDesk()
            // (Nothing changed, so the switch goes back.)
            context?.sharedTools.apply(project: project, off: ProjectSharedTools.off(in: project))
            self.rootView.pageNotice.show(ProjectKit.saveFailure, kind: .problem)
        }
        context.onMoveBackTool = { [weak self] id in self?.moveProjectToolBack(id) }
    }

    /// "Your Own Tool…" in the marketplace.
    func addProjectTool() {
        guard let project = openProject, !project.isArchived else { return }
        let id = project.id
        let card = ProjectAddToolCard(project: project.name)
        card.onCancel = { [weak self] in self?.dismissOverlay() }
        card.onNew = { [weak self] in self?.editProjectTool(nil) }
        card.move = { [weak self, weak card] tool in
            do {
                let (moved, left) = try await ProjectSharedTools.move(tool, to: id)
                guard let self else { return nil }
                if let card, self.rootView.overlay?.card === card { self.dismissOverlay() }
                self.projectKitChanged(in: id, says: false)
                self.refreshSharedTools(in: id)
                self.didMoveProjectTool(moved, left: left, to: id)
                return nil
            } catch {
                let why = error.localizedDescription
                if let self, card == nil || self.rootView.overlay?.card !== card {
                    self.rootView.pageNotice.show("\(tool.name) wasn’t moved. \(why)", kind: .problem)
                }
                return why
            }
        }
        presentCard(card, .centered)
        Task { @MainActor [weak card] in card?.show(await ProjectSharedTools.find()) }
    }

    private func didMoveProjectTool(_ tool: ProjectTool, left: [String], to project: UUID) {
        if !left.isEmpty { return rootView.pageNotice.show("Moved \(tool.name) here, but one agent kept it. \(left[0])", kind: .problem) }
        // (Undo is a move of its own, by the agents' commands: it says how it went when it is done.)
        ItemUndoToast.show("Moved \(tool.name) here. Your other chats stop loading it.", in: window, failure: "It isn’t in the project any more") { [weak self] in
            guard ProjectKit.tool(tool.id, in: project)?.origin != nil else { return false }
            self?.moveProjectToolBack(tool.id, from: project)
            return true
        }
    }

    /// "Move Back to Claude Code" on a tool that came from there.
    func moveProjectToolBack(_ id: UUID, from project: UUID? = nil) {
        guard let project = project ?? openProjectID, let tool = ProjectKit.tool(id, in: project), let origin = tool.origin else { return }
        let agents = ProjectSharedTools.names(origin.agents)
        rootView.pageNotice.show("Moving \(tool.name) back to \(agents)…", kind: .info)
        Task { @MainActor [weak self] in
            do {
                _ = try await ProjectSharedTools.moveBack(id, from: project)
                self?.projectKitChanged(in: project, says: false)
                self?.rootView.pageNotice.show("\(tool.name) is back in \(agents), for every chat.", kind: .saved)
            } catch {
                self?.rootView.pageNotice.show("\(tool.name) stays here. \(error.localizedDescription)", kind: .problem)
            }
            self?.refreshProjectDesk()
            self?.refreshSharedTools(in: project)
        }
    }

    /// The open list, after something moved.
    private func refreshSharedTools(in project: UUID) {
        guard let box = projectDeskStorage?.threadsPanel.context.sharedTools, box.isOpen else { return }
        Task { @MainActor [weak box] in box?.show(await ProjectSharedTools.find(), for: project) }
    }
}
