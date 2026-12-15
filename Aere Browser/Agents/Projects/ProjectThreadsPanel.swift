//
//  ProjectThreadsPanel.swift
//  Aere Browser
//
//  (Agents redesign PR 4, 2026-12-14) The threads panel on the right of a project's coordinator chat: tabs "Threads"
//  and a dimmed "Context · later", a search field, then the project's threads grouped Needs you · n, Working · n,
//  Idle · n and Resolved · n (folded). A row: the agent's logo, its title, a one-line status, how long, and a "!" stamp
//  while it needs the person. A click opens the thread; "Back to the coordinator" (top of the panel) comes back.
//
//  When a row comes to need the person it slides into Needs you with a small overshoot, a red ink ring draws around
//  its logo (~0.8 s) and the "!" stamp presses in: once per question, and then it stays. Under Reduce Motion the ring
//  and stamp are simply there.
//
//  Identifiers: the panel `aere.threads`, tabs `aere.threads.tab.threads` / `aere.threads.tab.context`, search
//  `aere.threads.search`, back `aere.threads.back`, group headings `aere.threads.group.<needsYou|working|idle|resolved>`
//  (value: the count; the Resolved one folds), rows `aere.threads.row.<n>` (value: the group, help: the line).
//

import AereAgentKit
import AppKit
import Foundation
import SwiftUI

/// What the panel shows.
struct ProjectThreadsModel: Equatable {
    enum Group: Int, CaseIterable {
        case needsYou, working, idle, resolved
        var name: String {
            switch self {
            case .needsYou: "Needs you"
            case .working: "Working"
            case .idle: "Idle"
            case .resolved: "Resolved"
            }
        }
        var key: String {
            switch self {
            case .needsYou: "needsYou"
            case .working: "working"
            case .idle: "idle"
            case .resolved: "resolved"
            }
        }
    }

    enum RowID: Hashable {
        case live(UUID)
        case saved(UUID)
        var key: UUID { switch self { case .live(let key), .saved(let key): key } }
    }

    struct Row: Equatable {
        var id: RowID
        var kind: AgentPaneAgentKind
        var title: String
        var line: String
        var since: Date?
        var group: Group
        /// The question it waits on (the ink ring plays once per question).
        var question: String?
        var isSelected: Bool
    }

    var rows: [Row] = []
    /// A thread is on screen (Back to the coordinator shows).
    var showsBack = false

    func rows(in group: Group, matching query: String) -> [Row] {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        return rows.filter { $0.group == group && (q.isEmpty || $0.title.lowercased().contains(q) || $0.line.lowercased().contains(q)) }
    }

    /// The panel's rows for project `projectID`: its live threads and the ones saved from before a quit.
    @MainActor
    static func build(for projectID: UUID, shown: AgentPaneChat?) -> ProjectThreadsModel {
        var model = ProjectThreadsModel()
        let live = ProjectSpaces.threads(in: projectID)
        for chat in live {
            let status = ProjectSpaces.status(of: chat)
            let group: Group
            var since: Date?
            switch status.kind {
            case .needsYou: group = .needsYou
            case .working, .starting, .waiting: group = .working; since = chat.turnStartedAt
            default: group = .idle; since = chat.lastTurnEndedAt
            }
            var line = status.line
            if chat.startedByCoordinator, group != .needsYou { line = "from the coordinator · " + line }
            model.rows.append(Row(id: .live(chat.projectKey), kind: chat.choice.kind, title: ProjectSpaces.threadID(of: chat).map { "\($0) · " }.map { $0 + ProjectSpaces.title(of: chat) } ?? ProjectSpaces.title(of: chat),
                                  line: line, since: since, group: group,
                                  question: chat.pendingPermission.map { "\(chat.projectKey.uuidString)|\($0.id)" },
                                  isSelected: chat === shown))
        }
        let liveKeys = Set(live.map(\.projectKey))
        for record in ProjectChatStore.records(in: projectID) where record.role == .thread && !liveKeys.contains(record.key) {
            let title = (record.number.map { "t\($0) · " } ?? "") + (record.title ?? AereAgent(kind: record.kind).displayName)
            model.rows.append(Row(id: .saved(record.key), kind: record.kind, title: title,
                                  line: record.resolved ? "Resolved" : "Asleep · opens where it left off",
                                  since: record.updatedAt, group: record.resolved ? .resolved : .idle, question: nil, isSelected: false))
        }
        model.showsBack = shown.map { !$0.isCoordinator && $0.projectSpaceID == projectID } ?? false
        return model
    }
}

final class ProjectThreadsPanel: FlippedDrawnView, NSSearchFieldDelegate {
    var onOpen: ((ProjectThreadsModel.RowID) -> Void)?
    var onBack: (() -> Void)?
    /// (PR 97 review) + by the search: a thread of the project's own (the sidebar no longer has one).
    var onNewThread: (() -> Void)?
    let newThreadButton = ScribbleIconButton(glyph: .plus, identifier: "aere.threads.newThread", label: "New Thread")
    private(set) var model = ProjectThreadsModel()
    let threadsTab = NSButton(title: "Threads", target: nil, action: nil)
    let contextTab = NSButton(title: "Context · later", target: nil, action: nil)
    let search = NSSearchField(frame: .zero)
    let backButton = AgentPaneLinkButton(frame: .zero)
    private(set) var headings: [ProjectThreadsModel.Group: NSButton] = [:]
    private(set) var rows: [ProjectThreadsRowView] = []
    private let empty = ScribbleLabels.body("No threads yet. Ask the coordinator to split the work, or start one with + above.", size: 11.5)
    private let scroll = NSScrollView()
    private let document = FlippedView()
    var resolvedFolded = true
    /// Questions whose ink ring has played (it plays once per question, then stays).
    private(set) var ringsPlayed: Set<String> = []
    /// Rings that played animated / were shown still (tests).
    private(set) var animatedRings = 0
    private(set) var stillRings = 0
    /// (Tests) Reduce Motion as the panel sees it.
    var reduceMotion: () -> Bool = { AereTheme.reduceMotion }

    static let width: CGFloat = 270

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        ScribbleLabels.identify(self, "aere.threads", label: "Threads")
        for (button, id) in [(threadsTab, "aere.threads.tab.threads"), (contextTab, "aere.threads.tab.context")] {
            button.isBordered = false
            button.font = AereTheme.nsBodyFont(size: 12.5, weight: .bold)
            ScribbleLabels.identify(button, id, label: button.title)
            addSubview(button)
        }
        threadsTab.contentTintColor = AereTheme.Swatch.ink.nsColor
        contextTab.contentTintColor = AereTheme.Swatch.inkFaint.nsColor
        contextTab.isEnabled = false
        contextTab.toolTip = "What the coordinator knows about the project. Coming later."
        search.placeholderString = "Search threads"
        search.sendsSearchStringImmediately = true
        search.delegate = self
        search.target = self
        search.action = #selector(searchChanged)
        search.font = AereTheme.nsBodyFont(size: 12)
        ScribbleLabels.identify(search, "aere.threads.search", label: "Search threads")
        backButton.title = "‹ Back to the coordinator"
        backButton.target = self
        backButton.action = #selector(backPressed)
        ScribbleLabels.identify(backButton, "aere.threads.back", label: "Back to the coordinator")
        empty.lineBreakMode = .byWordWrapping
        empty.maximumNumberOfLines = 4
        empty.cell?.wraps = true
        ScribbleLabels.identify(empty, "aere.threads.empty", label: empty.stringValue)
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.documentView = document
        newThreadButton.target = self
        newThreadButton.action = #selector(newThreadPressed)
        newThreadButton.toolTip = "New thread in this project"
        [search, newThreadButton, backButton, scroll].forEach(addSubview)
        document.addSubview(empty)
        for group in ProjectThreadsModel.Group.allCases {
            let heading = NSButton(title: "", target: self, action: #selector(headingPressed(_:)))
            heading.isBordered = false
            heading.alignment = .left
            heading.tag = group.rawValue
            ScribbleLabels.identify(heading, "aere.threads.group.\(group.key)", label: group.name)
            document.addSubview(heading)
            headings[group] = heading
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    var query: String { search.stringValue }

    @objc private func newThreadPressed() { onNewThread?() }

    func apply(_ model: ProjectThreadsModel) {
        let old = self.model
        self.model = model
        // (2026-12-14) Laid out again when it shows or hides: it kept a zero frame (cut off) when a thread opened.
        if backButton.isHidden == model.showsBack {
            backButton.isHidden = !model.showsBack
            needsLayout = true
        }
        rebuild(previous: old)
    }

    @objc private func searchChanged() { rebuild(previous: model) }
    func controlTextDidChange(_ obj: Notification) { rebuild(previous: model) }

    /// Sets the search text (tests, and typing).
    func setQuery(_ text: String) {
        search.stringValue = text
        rebuild(previous: model)
    }

    @objc private func backPressed() { onBack?() }

    @objc private func headingPressed(_ sender: NSButton) {
        guard sender.tag == ProjectThreadsModel.Group.resolved.rawValue else { return }
        resolvedFolded.toggle()
        rebuild(previous: model)
    }

    private func rebuild(previous: ProjectThreadsModel) {
        let oldFrames = Dictionary(rows.map { ($0.row.id, $0.frame) }, uniquingKeysWith: { a, _ in a })
        let oldGroups = Dictionary(previous.rows.map { ($0.id, $0.group) }, uniquingKeysWith: { a, _ in a })
        rows.forEach { $0.removeFromSuperview() }
        rows = []
        var index = 0
        var newlyNeeding: [ProjectThreadsRowView] = []
        for group in ProjectThreadsModel.Group.allCases {
            let list = model.rows(in: group, matching: query)
            let heading = headings[group]
            let all = model.rows.filter { $0.group == group }.count
            let folded = group == .resolved && resolvedFolded
            heading?.attributedTitle = NSAttributedString(string: "\(group == .resolved ? (folded ? "› " : "⌄ ") : "")\(group.name.uppercased()) · \(all)",
                                                          attributes: [.font: AereTheme.nsBodyFont(size: 10.5, weight: .bold),
                                                                       .foregroundColor: (group == .needsYou && all > 0 ? AereTheme.Swatch.accent : AereTheme.Swatch.inkSecondary).nsColor])
            heading?.setAccessibilityValue(String(all))
            heading?.isHidden = all == 0
            guard !folded else { continue }
            for row in list {
                let view = ProjectThreadsRowView(row: row, identifier: "aere.threads.row.\(index)")
                index += 1
                let id = row.id
                view.onOpen = { [weak self] in self?.onOpen?(id) }
                document.addSubview(view)
                rows.append(view)
                if group == .needsYou, let question = row.question {
                    if ringsPlayed.contains(question) {
                        view.showRing(still: true)
                    } else {
                        ringsPlayed.insert(question)
                        newlyNeeding.append(view)
                        // It slides in from where it was (its old group), with a small overshoot.
                        if oldGroups[id] != nil, oldGroups[id] != .needsYou, let from = oldFrames[id] { view.slideFrom = from }
                    }
                }
            }
        }
        // A question that was answered is forgotten, so a later one (an agent may reuse its request ids) rings again.
        // (PR 97 review) Only this project's threads are pruned: another project's rings don't replay on a switch back.
        let current = Set(model.rows.compactMap(\.question))
        let threadsHere = Set(model.rows.map { $0.id.key.uuidString })
        ringsPlayed = ringsPlayed.filter { question in
            let thread = String(question.prefix { $0 != "|" })
            return !threadsHere.contains(thread) || current.contains(question)
        }
        empty.isHidden = !model.rows.isEmpty
        layoutRows()
        for view in newlyNeeding {
            if reduceMotion() {
                stillRings += 1
                view.showRing(still: true)
            } else {
                animatedRings += 1
                view.playRing()
            }
        }
    }

    override func layout() {
        super.layout()
        let pad: CGFloat = 14
        let inner = bounds.width - 2 * pad
        var y: CGFloat = 14
        threadsTab.frame = NSRect(x: pad, y: y, width: 70, height: 22)
        let contextWidth = ceil(contextTab.attributedTitle.size().width) + 10
        contextTab.frame = NSRect(x: pad + 76, y: y, width: contextWidth, height: 22)
        // (2026-12-14) In a narrow window the panel is narrower: the dimmed tab goes rather than show cut off.
        contextTab.isHidden = contextTab.frame.maxX > bounds.width - 4
        y += 30
        search.frame = NSRect(x: pad, y: y, width: inner - 32, height: 24)
        newThreadButton.frame = NSRect(x: pad + inner - 27, y: y - 1, width: 26, height: 26)
        y += 32
        if !backButton.isHidden {
            backButton.frame = NSRect(x: pad, y: y, width: min(inner, backButton.textWidth + 4), height: 18)
            y += 26
        }
        scroll.frame = NSRect(x: 0, y: y, width: bounds.width, height: max(0, bounds.height - y))
        layoutRows()
    }

    private func layoutRows() {
        let pad: CGFloat = 10
        let width = max(60, scroll.contentSize.width)
        var y: CGFloat = 4
        var cursor = 0
        if !empty.isHidden {
            empty.frame = NSRect(x: pad + 4, y: y, width: width - 2 * pad - 8, height: 60)
            y += 64
        }
        for group in ProjectThreadsModel.Group.allCases {
            guard let heading = headings[group], !heading.isHidden else { continue }
            heading.frame = NSRect(x: pad + 4, y: y, width: width - 2 * pad, height: 18)
            y += 22
            let count = group == .resolved && resolvedFolded ? 0 : model.rows(in: group, matching: query).count
            for _ in 0..<count where cursor < rows.count {
                let view = rows[cursor]
                cursor += 1
                let frame = NSRect(x: pad, y: y, width: width - 2 * pad, height: ProjectThreadsRowView.height)
                view.place(frame)
                y += ProjectThreadsRowView.height + 4
            }
            y += 8
        }
        document.frame = NSRect(x: 0, y: 0, width: width, height: max(scroll.contentSize.height, y))
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        ctx.setFillColor(AereTheme.Swatch.paper.cgColor(dark: dark))
        ctx.fill(bounds)
        // A faint hand-drawn rule between the chat and the panel; the selected tab's red underline.
        ctx.move(to: CGPoint(x: 0.5, y: 12))
        ctx.addLine(to: CGPoint(x: 1.1, y: bounds.height - 12))
        ctx.setStrokeColor(AereTheme.Swatch.inkFaint.cgColor(dark: dark))
        ctx.setLineWidth(1.2)
        ctx.strokePath()
        ScribbleCardPainter.drawUnderline(ctx, under: threadsTab.frame, textWidth: threadsTab.attributedTitle.size().width + 10,
                                          seed: AereTheme.seed(for: "aere.threads.tab"), dark: dark)
    }
}

/// One thread in the panel: logo, title, status line, how long, and the "!" stamp with its ink ring while it needs you.
final class ProjectThreadsRowView: FlippedDrawnView {
    let row: ProjectThreadsModel.Row
    var onOpen: (() -> Void)?
    private let logo: AgentBrandLogoView
    private let title = ScribbleLabels.body("", size: 12.5, swatch: .ink)
    private let line = ScribbleLabels.body("", size: 11)
    private let time = ScribbleLabels.body("", size: 10.5)
    private let ring = CAShapeLayer()
    private let stamp = CATextLayer()
    /// Where it was before it moved into Needs you (it slides from there).
    var slideFrom: NSRect?
    private(set) var ringShown = false
    private var hovering = false { didSet { if hovering != oldValue { needsDisplay = true } } }
    static let height: CGFloat = 46

    init(row: ProjectThreadsModel.Row, identifier: String) {
        self.row = row
        logo = AgentBrandLogoView(logo: AgentBrandLogo.forAgent(row.kind.rawValue), size: 20)
        super.init(frame: .zero)
        wantsLayer = true
        ScribbleLabels.identify(self, identifier, label: row.title)
        setAccessibilityRole(.button)
        setAccessibilityValue(row.group.key)
        setAccessibilityHelp(row.line)
        toolTip = row.line
        title.stringValue = row.title
        title.font = AereTheme.nsBodyFont(size: 12.5, weight: .semibold)
        line.stringValue = row.line
        time.stringValue = row.since.map { AgentsSideRowView.ago($0) } ?? ""
        time.alignment = .right
        for field in [title, line] {
            field.lineBreakMode = .byTruncatingTail
            field.maximumNumberOfLines = 1
        }
        if row.group == .needsYou { line.textColor = AereTheme.Swatch.accent.nsColor }
        [logo, title, line, time].forEach(addSubview)
        ring.fillColor = nil
        ring.lineWidth = 2
        ring.lineCap = .round
        ring.strokeEnd = 0
        stamp.string = "!"
        stamp.alignmentMode = .center
        stamp.fontSize = 13
        stamp.font = AereTheme.nsTitleFont(size: 13, weight: .heavy)
        stamp.contentsScale = 2
        stamp.opacity = 0
        layer?.addSublayer(ring)
        layer?.addSublayer(stamp)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func accessibilityPerformPress() -> Bool { onOpen?(); return true }
    override func mouseUp(with event: NSEvent) { if bounds.contains(convert(event.locationInWindow, from: nil)) { onOpen?() } }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self))
    }

    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) { hovering = false }

    /// Puts the row at `frame`: slid there from `slideFrom` (a small overshoot) the first time it needs you.
    func place(_ frame: NSRect) {
        guard let from = slideFrom, !AereTheme.reduceMotion else {
            self.frame = frame
            return
        }
        slideFrom = nil
        self.frame = from
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.42
            // A cubic that runs past 1 and settles back: the small overshoot.
            context.timingFunction = CAMediaTimingFunction(controlPoints: 0.34, 1.45, 0.64, 1)
            self.animator().frame = frame
        }
    }

    private var ringPath: CGPath {
        let box = logo.frame.insetBy(dx: -5, dy: -5)
        return ScribblePen.roughRoundedRect(box, radius: box.width / 2, seed: AereTheme.seed(for: row.title), wobble: 0.7, outline: true).cgPath
    }

    private func styleRing() {
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        ring.path = ringPath
        ring.strokeColor = AereTheme.Swatch.accent.cgColor(dark: dark)
        stamp.foregroundColor = AereTheme.Swatch.paper.cgColor(dark: dark)
        stamp.backgroundColor = AereTheme.Swatch.accent.cgColor(dark: dark)
        stamp.cornerRadius = 8
        stamp.frame = CGRect(x: logo.frame.maxX - 7, y: logo.frame.minY - 8, width: 16, height: 16)
    }

    /// The ring and stamp, with no motion (Reduce Motion, or a question whose ring already played).
    func showRing(still: Bool) {
        ringShown = true
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        styleRing()
        ring.strokeEnd = 1
        stamp.opacity = 1
        CATransaction.commit()
    }

    /// The ring draws itself around the logo (~0.8 s), then the "!" stamp presses in. Once; it stays.
    func playRing() {
        ringShown = true
        styleRing()
        ring.strokeEnd = 1
        let draw = CABasicAnimation(keyPath: "strokeEnd")
        draw.fromValue = 0
        draw.toValue = 1
        draw.duration = 0.8
        draw.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        ring.add(draw, forKey: "draw")
        stamp.opacity = 1
        let press = CAKeyframeAnimation(keyPath: "transform.scale")
        press.values = [1.8, 0.85, 1.05, 1]
        press.keyTimes = [0, 0.55, 0.8, 1]
        press.duration = 0.32
        press.beginTime = CACurrentMediaTime() + 0.8
        press.fillMode = .backwards
        stamp.add(press, forKey: "press")
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 0
        fade.toValue = 1
        fade.duration = 0.12
        fade.beginTime = CACurrentMediaTime() + 0.8
        fade.fillMode = .backwards
        stamp.add(fade, forKey: "fade")
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        if ringShown { showRing(still: true) }
    }

    override func layout() {
        super.layout()
        logo.frame = NSRect(x: 10, y: 12, width: 20, height: 20)
        let tw: CGFloat = 40
        title.frame = NSRect(x: 46, y: 6, width: bounds.width - 46 - tw - 8, height: 17)
        line.frame = NSRect(x: 46, y: 24, width: bounds.width - 54, height: 15)
        time.frame = NSRect(x: bounds.width - tw - 6, y: 7, width: tw, height: 14)
        if ringShown {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            styleRing()
            CATransaction.commit()
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard row.isSelected || hovering, let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        let box = bounds.insetBy(dx: 1, dy: 1)
        ctx.addPath(ScribblePen.roughRoundedRect(box, radius: 6, seed: AereTheme.seed(for: row.title), wobble: 0.4, outline: true).cgPath)
        ctx.setStrokeColor((row.isSelected ? AereTheme.Swatch.ink : AereTheme.Swatch.inkFaint).cgColor(dark: dark))
        ctx.setLineWidth(row.isSelected ? 1.6 : 1)
        ctx.strokePath()
    }
}
