//
//  ProjectSharedToolViews.swift
//  Aere Browser
//
//  (Project tools, 2026-12-22, part 3) What "Your Own Tool…" opens (`ProjectAddToolCard`): the MCP servers already on this Mac,
//  each with Move Here, and "Set up a tool" for a new one (`ProjectToolCard`). What the agents have everywhere and a project can
//  go without is `ProjectAgentItemViews`'.
//

import AppKit
import Foundation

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
    private(set) var cancelButton: ScribbleNSButton!
    private(set) var isMoving = false

    var onNew: (() -> Void)?
    /// Moves one; why it couldn't, in a sentence (nil: it did).
    var move: ((ProjectSharedTool) async -> String?)?

    init(project: String) {
        subtitle = ScribbleLabels.body("Only chats in \(project) will have it.", size: 12.5)
        super.init(identifier: "aere.addToolCard", title: "Add a tool")
        keepsTabInside = true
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
        [subtitle, newHeading, newButton, haveHeading, note, scroll, cancelButton].forEach(addSubview)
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
        note.stringValue = (found.tools.isEmpty ? "None." : "Your other chats stop having what you move.") + unread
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
            + 26 + 40 + 8 + 40 + Self.padding + AereTheme.shadowOffset + 2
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
        y += 48
        cancelButton.frame = NSRect(x: r.maxX - cancel.width, y: y, width: cancel.width, height: cancel.height)
    }
}

extension BrowserWindowController {
    func wireProjectSharedTools(_ context: ProjectContextActions) {
        context.onMoveBackTool = { [weak self] id in self?.moveProjectToolBack(id) }
        context.onAddOwnTool = { [weak self] in self?.addProjectTool() }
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
                AgentPluginsBoard.shared.glance(tool.agents, after: 0)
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
            AgentPluginsBoard.shared.glance(origin.agents, after: 0)
        }
    }
}
