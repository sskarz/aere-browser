//
//  ProjectSides.swift
//  Aere Browser
//
//  (Project Spaces "Flip side", 2026-12-13) A project Space's sidebar has two faces, picked with a switch at its top
//  (or ⌘J): **Tabs** (the person's own tabs, with every agent's tabs tucked into one "Agent tabs" folder) and
//  **Agents** (the coordinator and the threads only; picking a thread fills the window with its chat, and the pages it opened
//  sit in a column beside it). Each Space remembers its side; a new project opens on Agents.
//
//  Also the small pieces the Front door adds to an empty project: the first-run card ("Agents can work here now") and
//  the card that answers a thread from the Tabs side.
//
//  Rules (owner): Aere only organizes harnesses here (like t3code); nothing in this file changes how an agent behaves.
//
//  Identifiers (tests): the switch `aere.project.side` (value = "tabs" / "agents"), its halves `aere.project.side.tabs`
//  and `aere.project.side.agents` (value "selected" or ""; the Agents half's help is the count waiting on the person),
//  the first-run card `aere.project.empty` with `aere.project.start.<agent>` / `aere.project.noAgent`, the answer card
//  `aere.project.answerCard` with `aere.project.answer`, the desk `aere.project.desk` and its tabs `aere.project.deskTab.<uuid>`.
//

import AereAgentKit
import AppKit
import Foundation
import SwiftUI

/// Which face of a project Space's sidebar shows.
enum ProjectSide: String {
    case tabs, agents
}

@MainActor
enum ProjectSides {
    /// [Space id: "tabs" / "agents"]. A new project, or an empty Space made one, is set to Agents; a Space with tabs of
    /// its own keeps Tabs; one with no entry (a project made before the switch existed) shows Tabs, so an update never
    /// hides the person's tabs. (Review)
    static let key = "aere.projects.side"

    static func side(of spaceID: UUID) -> ProjectSide {
        let map = AereSettings.shared.defaults.dictionary(forKey: key) as? [String: String] ?? [:]
        return map[spaceID.uuidString].flatMap(ProjectSide.init(rawValue:)) ?? .tabs
    }

    static func set(_ side: ProjectSide, for spaceID: UUID) {
        var map = AereSettings.shared.defaults.dictionary(forKey: key) as? [String: String] ?? [:]
        guard map[spaceID.uuidString] != side.rawValue else { return }
        map[spaceID.uuidString] = side.rawValue
        AereSettings.shared.defaults.set(map, forKey: key)
        ProjectSpaces.changed()  // other windows showing this project follow
    }

    /// A Space just became a project: it opens on `side`. Entries of Spaces that are gone are dropped here.
    static func start(_ spaceID: UUID, on side: ProjectSide, keeping spaceIDs: Set<UUID>) {
        var map = AereSettings.shared.defaults.dictionary(forKey: key) as? [String: String] ?? [:]
        map = map.filter { key, _ in UUID(uuidString: key).map(spaceIDs.contains) ?? false }
        map[spaceID.uuidString] = side.rawValue
        AereSettings.shared.defaults.set(map, forKey: key)
    }

    /// A Space stopped being a project.
    static func forget(_ spaceID: UUID) {
        var map = AereSettings.shared.defaults.dictionary(forKey: key) as? [String: String] ?? [:]
        guard map.removeValue(forKey: spaceID.uuidString) != nil else { return }
        AereSettings.shared.defaults.set(map, forKey: key)
    }

    static func resetForTests() {
        AereSettings.shared.defaults.removeObject(forKey: key)
    }
}

// MARK: - The switch

/// "Tabs | Agents" at the top of a project Space's sidebar. With something waiting on the person while the Tabs side
/// shows, the Agents half carries a red count. (2026-12-16, Sanskar) No other number: the halves used to show how many
/// tabs and agent chats were open, which read as something waiting on him.
final class ProjectSideSwitch: FlippedDrawnView {
    var onPick: ((ProjectSide) -> Void)?
    private(set) var side: ProjectSide = .agents
    /// What waits on the person (shown in red on the Agents half while the Tabs side is in front).
    private(set) var attention = 0
    let tabsButton = ProjectSideSwitch.segment("aere.project.side.tabs", label: "Tabs")
    let agentsButton = ProjectSideSwitch.segment("aere.project.side.agents", label: "Agents")
    private let seed = AereTheme.seed(for: "aere.project.side")

    static let height: CGFloat = 30 + AereTheme.compactShadowOffset

    private static func segment(_ identifier: String, label: String) -> NSButton {
        let button = NSButton(title: "", target: nil, action: nil)
        button.isBordered = false
        button.isTransparent = true
        button.setButtonType(.momentaryChange)
        button.focusRingType = .none
        ScribbleLabels.identify(button, identifier, label: label)
        return button
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        ScribbleLabels.identify(self, "aere.project.side", label: "Tabs or Agents")
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        tabsButton.target = self
        tabsButton.action = #selector(tabsPressed)
        agentsButton.target = self
        agentsButton.action = #selector(agentsPressed)
        [tabsButton, agentsButton].forEach(addSubview)
        apply(side: .agents, attention: 0)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    private var motion: InkSettle?

    /// `slides`: the side was flipped (another Space simply is on its own side).
    func apply(side: ProjectSide, attention: Int, slides: Bool = true) {
        let run = slides && side != self.side ? InkSettle(in: self) : nil
        if side != self.side { motion?.finish() }
        let before = run == nil ? nil : InkPicture(of: self)
        defer { if let run, let before { slideFace(from: before, with: run) } }
        self.side = side
        self.attention = attention
        setAccessibilityValue(side.rawValue)
        tabsButton.setAccessibilityValue(side == .tabs ? "selected" : "")
        agentsButton.setAccessibilityValue(side == .agents ? "selected" : "")
        agentsButton.setAccessibilityHelp(attention > 0 ? "\(attention) waiting for you" : nil)
        let key = AereSettings.shared.shortcuts.display(for: .flipProjectSide)
        let keyNote = key.isEmpty ? "" : " (\(key))"
        tabsButton.toolTip = "Your tabs" + keyNote
        agentsButton.toolTip = (attention > 0 ? "Agents: \(attention) waiting for you" : "Agents and their threads") + keyNote
        needsDisplay = true
    }

    /// The ink face slides to the side just picked; each word turns as the face passes over it.
    private func slideFace(from before: InkPicture, with run: InkSettle) {
        guard !run.reduced, let after = InkPicture(of: self) else { return }
        let middle = face.midX
        let left = NSRect(x: 0, y: 0, width: middle, height: bounds.height)
        let right = NSRect(x: middle, y: 0, width: bounds.width - middle, height: bounds.height)
        let (tabs, agents) = side == .tabs ? (after, before) : (before, after)
        // Under the face both words are plain; in it both are on ink. The face is an opening that slides over the second picture.
        let plain = InkGhostView(opening: bounds)
        [agents.ghost(left), tabs.ghost(right)].compactMap { $0 }.forEach(plain.addSubview)
        let opening = InkGhostView(opening: side == .tabs ? left : right)
        let inked = InkGhostView(opening: bounds.offsetBy(dx: -opening.frame.minX, dy: 0))
        [tabs.ghost(left), agents.ghost(right)].compactMap { $0 }.forEach(inked.addSubview)
        opening.addSubview(inked)
        plain.addSubview(opening)
        addSubview(plain)
        let way = side == .tabs ? middle : -middle
        run.keep(plain)
        run.glide(opening, by: CGVector(dx: way, dy: 0))
        run.glide(inked, by: CGVector(dx: -way, dy: 0))
        motion = run
        run.start()
    }

    @objc private func tabsPressed() { onPick?(.tabs) }
    @objc private func agentsPressed() { onPick?(.agents) }

    private var face: CGRect {
        let off = AereTheme.compactShadowOffset
        return CGRect(x: 1, y: 1, width: bounds.width - off - 2, height: bounds.height - off - 2)
    }

    override func layout() {
        super.layout()
        let face = face
        let half = face.width / 2
        tabsButton.frame = NSRect(x: face.minX, y: face.minY, width: half, height: face.height)
        agentsButton.frame = NSRect(x: face.minX + half, y: face.minY, width: half, height: face.height)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        let off = AereTheme.compactShadowOffset
        let face = face
        let radius: CGFloat = 9
        let shadow = ScribblePen.roughRoundedRect(face.offsetBy(dx: off, dy: off), radius: radius, seed: seed, wobble: 0.5,
                                                  outline: false).cgPath
        ScribbleTexture.fillChecker(ctx, area: shadow, color: AereTheme.Swatch.ink.cgColor(dark: dark), cell: AereTheme.checkerCell)
        let body = ScribblePen.roughRoundedRect(face, radius: radius, seed: seed, wobble: 0.5, outline: false).cgPath
        ctx.addPath(body)
        ctx.setFillColor(AereTheme.Swatch.card.cgColor(dark: dark))
        ctx.fillPath()
        // The side in front: an ink face (clipped to the outline).
        let half = face.width / 2
        let picked = side == .tabs ? CGRect(x: face.minX, y: face.minY, width: half, height: face.height)
                                   : CGRect(x: face.minX + half, y: face.minY, width: half, height: face.height)
        ctx.saveGState()
        ctx.addPath(body)
        ctx.clip()
        ctx.setFillColor(AereTheme.Swatch.ink.cgColor(dark: dark))
        ctx.fill(picked)
        ctx.restoreGState()
        ctx.addPath(ScribblePen.roughRoundedRect(face, radius: radius, seed: seed, wobble: 0.5, outline: true).cgPath)
        ctx.setStrokeColor(AereTheme.Swatch.ink.cgColor(dark: dark))
        ctx.setLineWidth(AereTheme.line)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        ctx.strokePath()

        func label(_ word: String, in rect: CGRect, selected: Bool, badge: Int) {
            let ink: AereTheme.Swatch = selected ? .onInk : .ink
            let word = NSAttributedString(string: word, attributes: [
                .font: AereTheme.nsBodyFont(size: 12.5, weight: .semibold), .foregroundColor: ink.resolved(dark: dark),
            ])
            let size = word.size()
            var badgeWidth: CGFloat = 0
            var badgeText: NSAttributedString?
            if badge > 0 {
                let attributed = NSAttributedString(string: "\(badge)", attributes: [
                    .font: AereTheme.nsBodyFont(size: 10.5, weight: .heavy), .foregroundColor: AereTheme.Swatch.onInk.resolved(dark: dark),
                ])
                badgeText = attributed
                badgeWidth = max(16, attributed.size().width + 9) + 5
            }
            let x = rect.midX - (size.width + badgeWidth) / 2
            word.draw(at: CGPoint(x: x, y: rect.midY - size.height / 2))
            if let badgeText {
                let pill = CGRect(x: x + size.width + 5, y: rect.midY - 8, width: badgeWidth - 5, height: 16)
                ctx.addPath(ScribblePen.roughRoundedRect(pill, radius: 8, seed: seed &+ 3, wobble: 0.4, outline: false).cgPath)
                ctx.setFillColor(AereTheme.Swatch.accent.cgColor(dark: dark))
                ctx.fillPath()
                let badgeSize = badgeText.size()
                badgeText.draw(at: CGPoint(x: pill.midX - badgeSize.width / 2, y: pill.midY - badgeSize.height / 2))
            }
        }
        label("Tabs", in: CGRect(x: face.minX, y: face.minY, width: half, height: face.height),
              selected: side == .tabs, badge: 0)
        label("Agents", in: CGRect(x: face.minX + half, y: face.minY, width: half, height: face.height),
              selected: side == .agents, badge: side == .tabs ? attention : 0)
    }
}

// MARK: - The answer card (Tabs side)

/// (Flip side) While the Tabs side is in front, the first thread waiting on the person shows here with "Answer", which
/// flips to Agents and opens that thread.
final class ProjectAnswerCard: FlippedDrawnView {
    var onAnswer: (() -> Void)?
    private let title = ScribbleLabels.body("", size: 12.5, swatch: .ink, weight: .semibold)
    private let line = ScribbleLabels.body("", size: 11, swatch: .accent)
    let answerButton = ScribbleNSButton(frame: .zero)
    private let seed = AereTheme.seed(for: "aere.project.answerCard")
    private(set) var item: ProjectSectionModel.Attention?

    static let height: CGFloat = 52 + AereTheme.compactShadowOffset

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        ScribbleLabels.identify(self, "aere.project.answerCard", label: "Waiting for you")
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        title.lineBreakMode = .byTruncatingTail
        line.lineBreakMode = .byTruncatingTail
        answerButton.title = "Answer"
        answerButton.titleSize = 12
        answerButton.style = .primary
        answerButton.target = self
        answerButton.action = #selector(answerPressed)
        ScribbleLabels.identify(answerButton, "aere.project.answer", label: "Answer")
        [title, line, answerButton].forEach(addSubview)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func apply(_ item: ProjectSectionModel.Attention?) {
        self.item = item
        title.stringValue = item?.title ?? ""
        line.stringValue = item?.line ?? ""
        setAccessibilityValue(item.map { "\($0.title): \($0.line)" })
        answerButton.title = item?.isQuestion == false ? "Open" : "Answer"
        needsLayout = true
    }

    @objc private func answerPressed() { onAnswer?() }

    override func layout() {
        super.layout()
        let off = AereTheme.compactShadowOffset
        let buttonWidth = answerButton.oneLineWidth()
        let buttonHeight: CGFloat = 26 + AereTheme.shadowOffset
        answerButton.frame = NSRect(x: bounds.width - off - 8 - buttonWidth, y: (bounds.height - off - buttonHeight) / 2 + 2,
                                    width: buttonWidth, height: buttonHeight)
        let textWidth = max(0, answerButton.frame.minX - 18)
        title.frame = NSRect(x: 12, y: 9, width: textWidth, height: 17)
        line.frame = NSRect(x: 12, y: 27, width: textWidth, height: 15)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        let off = AereTheme.compactShadowOffset
        let face = CGRect(x: 1, y: 1, width: bounds.width - off - 2, height: bounds.height - off - 2)
        let shadow = ScribblePen.roughRoundedRect(face.offsetBy(dx: off, dy: off), radius: 10, seed: seed, wobble: 0.5,
                                                  outline: false).cgPath
        ScribbleTexture.fillChecker(ctx, area: shadow, color: AereTheme.Swatch.ink.cgColor(dark: dark), cell: AereTheme.checkerCell)
        ctx.addPath(ScribblePen.roughRoundedRect(face, radius: 10, seed: seed, wobble: 0.5, outline: false).cgPath)
        ctx.setFillColor(AereTheme.Swatch.card.cgColor(dark: dark))
        ctx.fillPath()
        ctx.addPath(ScribblePen.roughRoundedRect(face, radius: 10, seed: seed, wobble: 0.5, outline: true).cgPath)
        ctx.setStrokeColor(AereTheme.Swatch.accent.cgColor(dark: dark))
        ctx.setLineWidth(AereTheme.line)
        ctx.setLineCap(.round)
        ctx.strokePath()
    }
}

// MARK: - The desk (Agents side)

/// (Flip side) A thread's chat filling the page card, with the pages its agent opened tucked behind a compact toggle chip
/// (`pagesToggle`) so a single background read never steals 220 pt of permanent screen space. Clicking the chip expands the
/// "Pages it opened" column where each page can be viewed or closed (`×`), and collapsing or closing the last tab hides it immediately.
final class ProjectDeskView: FlippedDrawnView {
    var onSelectTab: ((UUID) -> Void)?
    var onCloseTab: ((UUID) -> Void)?
    private(set) weak var chatView: NSView?
    private(set) var tabs: [ProjectSectionModel.Tab] = []
    let column = ProjectPagesColumnView(frame: .zero)
    private let heading = ProjectSectionView.smallCaps("PAGES IT OPENED")
    let collapseButton = ScribbleIconButton(glyph: .close, identifier: "aere.project.deskTabsCollapse", label: "Hide pages")
    let pagesToggle = ProjectPagesToggleChip(frame: .zero)
    /// Whose pages the column lists: "t2" for the thread open in the panel (nil: the chat's).
    var columnOwner: String? {
        didSet {
            guard columnOwner != oldValue else { return }
            let who = columnOwner?.uppercased() ?? "IT"
            heading.stringValue = "PAGES \(who) OPENED"
            updatePagesToggle()
        }
    }
    /// The chat whose pages the desk tracks (used to reset expansion state when switching chats).
    var columnChatKey: UUID?
    /// Tracks whether the active chat was working on the previous refresh (so idle transitions can auto-collapse).
    var lastOwnerWasWorking = false
    /// Tracks `cancelCount` on the active chat so pressing Stop collapses the column smoothly.
    var lastCancelCount: Int?
    /// Whether the "Pages it opened" column is currently expanded. Defaults to false (compact chip only).
    private(set) var isColumnExpanded = false
    private var inLayoutFocusHandoff = false
    private(set) var tabRows: [ProjectTabRowView] = []
    /// (Agent experience PR A) A project's page: the 56 pt header across the chat, and the right panel (Threads,
    /// Context) whose tab row shares the header's band (design.md "The project page").
    let header = ProjectPageHeaderView(frame: .zero)
    let threadsPanel = ProjectThreadsPanel(frame: .zero)
    /// (Screen and terminal) The chat's or project's terminals, under the chat.
    let terminal = TerminalDrawer(frame: .zero)
    /// (a19 Option A) Dockable side drawer for inspecting a coordinator Ink Relay Capsule,
    /// keyed by `(chat, leadEntryID)` so prepending older entries never retargets or stales it.
    struct RelayDrawerKey: Equatable {
        var chat: ObjectIdentifier?
        var leadEntryID: Int
    }
    let relayDrawer = ProjectRelayDrawerView(frame: .zero)
    private(set) var relayDrawerKey: RelayDrawerKey?
    var showsRelayDrawer: Bool { relayDrawerKey != nil }
    /// "Archived · Unarchive" under the header of an archived project.
    let archivedStrip = ProjectArchivedStrip(frame: .zero)
    /// The page is a project's (header and panel); false: a plain chat filling the window.
    var showsThreads = false { didSet { if showsThreads != oldValue { refreshVisibility() } } }
    /// The panel shows (kept per window by the window; the panel button and ⌥⌘P toggle it).
    var panelShown = true { didSet { if panelShown != oldValue { refreshVisibility() } } }
    /// The panel's width, 320–600 pt (kept per window).
    var panelWidth: CGFloat = ProjectThreadsPanel.defaultWidth {
        didSet {
            panelWidth = min(ProjectThreadsPanel.maxWidth, max(ProjectThreadsPanel.minWidth, panelWidth))
            hasChosenPanelWidth = true
            needsLayout = true
        }
    }
    /// (Roomier project page) The person dragged the panel's edge, now or before. Until then its width follows the room.
    private(set) var hasChosenPanelWidth = false
    /// Under this width of the page a panel nobody resized is the snug one, so the chat keeps a whole column.
    static let roomyWidth: CGFloat = 1_260
    /// The width the panel has now, or would beside the chat.
    var wantedPanelWidth: CGFloat {
        hasChosenPanelWidth || bounds.width >= Self.roomyWidth ? panelWidth : ProjectThreadsPanel.snugWidth
    }
    var isArchived = false { didSet { if isArchived != oldValue { refreshVisibility() } } }
    /// (2026-12-16) The panel fills the page (⤢): the chat side is hidden, its chat as it was. ⤡ brings it back.
    var isPanelExpanded = false {
        didSet {
            guard isPanelExpanded != oldValue else { return }
            threadsPanel.isExpanded = isPanelExpanded
            refreshVisibility()
        }
    }
    /// The change on its way (`settling`, ProjectDeskMotion.swift).
    var motion: InkSettle?
    var isSettling = false
    /// The panel's ghost on its way out (a panel that comes back meanwhile goes on from there).
    weak var leavingPanel: InkGhostView?
    /// The panel fills the page now (it can't while it is hidden, or on a page that isn't a project's).
    var showsOnlyPanel: Bool { isPanelExpanded && panelVisible }
    /// (Tests) The window's width as the desk sees it (nil: the real one).
    var windowWidthOverride: CGFloat?
    /// (Review M2) The project the header and panel show, and each project's search query and panel tab, kept while
    /// this window moves between projects and forgotten when the project page closes.
    var pageProjectID: UUID?
    var savedQueries: [UUID: String] = [:]
    var savedTabs: [UUID: ProjectThreadsPanel.Tab] = [:]

    /// (PR C) The artifact viewer beside the chat (nil: closed). The panel folds behind it; the panel button brings the
    /// panel back over it (`panelOverViewer`), which doesn't change the window's own panel setting.
    private(set) var viewer: ArtifactViewerView?
    var panelOverViewer = false { didSet { if panelOverViewer != oldValue { refreshVisibility() } } }
    /// The viewer takes this share of the room (chat and panel), at least `viewerMinWidth`; the chat keeps `chatMinWidth`.
    static let viewerShare: CGFloat = 0.55
    static let viewerMinWidth: CGFloat = 480
    static let chatMinWidth: CGFloat = 420
    /// Under this window width (or where both don't fit) the viewer covers the chat.
    static let fullViewerWindowWidth: CGFloat = 760

    static let columnWidth: CGFloat = 208
    /// Under this window width the panel overlays the chat instead of sitting beside it.
    static let narrowWindowWidth: CGFloat = 1_100
    /// Over the chat, the panel leaves this much of it to be seen: in a small window it looked as if the chat was gone. It gets
    /// no narrower than `leastOverlayWidth` for that.
    static let chatStrip: CGFloat = 44
    static let leastOverlayWidth: CGFloat = 260

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        ScribbleLabels.identify(self, "aere.project.desk", label: "Thread")
        autoresizingMask = [.width, .height]
        ScribbleLabels.identify(column, "aere.project.deskTabs", label: "Pages it opened")
        collapseButton.lineWidth = 1.3
        collapseButton.toolTip = "Hide pages"
        collapseButton.target = self
        collapseButton.action = #selector(collapsePagesPressed)
        column.addSubview(heading)
        column.addSubview(collapseButton)
        pagesToggle.onPress = { [weak self] in self?.setColumnExpanded(true, animated: true) }
        [header, archivedStrip, terminal, column, pagesToggle, relayDrawer, threadsPanel].forEach(addSubview)
        relayDrawer.isHidden = true
        terminal.onHeight = { [weak self] in self?.needsLayout = true }
        updatePagesToggle()
        refreshVisibility()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func showRelayDrawer(
        _ run: CoordinatorRelay.Run,
        chat: ObjectIdentifier? = nil,
        leadEntryID: Int? = nil,
        cardsByHandoffID: [Int: AgentPaneCard] = [:],
        attachedEntriesByHandoffID: [Int: [Int]] = [:]
    ) {
        let key = RelayDrawerKey(chat: chat, leadEntryID: leadEntryID ?? run.id)
        relayDrawerKey = key
        relayDrawer.show(run, cardsByHandoffID: cardsByHandoffID, attachedEntriesByHandoffID: attachedEntriesByHandoffID)
        refreshVisibility()
    }

    func refreshRelayDrawer(
        chat: ObjectIdentifier?,
        activeRuns: [Int: (run: CoordinatorRelay.Run, cards: [Int: AgentPaneCard], attached: [Int: [Int]])]
    ) {
        guard let key = relayDrawerKey, key.chat == chat else { return }
        guard let match = activeRuns[key.leadEntryID] else {
            closeRelayDrawer()
            return
        }
        relayDrawer.show(match.run, cardsByHandoffID: match.cards, attachedEntriesByHandoffID: match.attached)
    }

    func closeRelayDrawer() {
        guard relayDrawerKey != nil else { return }
        relayDrawerKey = nil
        refreshVisibility()
    }

    /// Expands or collapses the "Pages it opened" column. Collapsing leaves the compact toggle chip while tabs remain.
    func setColumnExpanded(_ expanded: Bool, animated: Bool = false) {
        let target = expanded && !tabs.isEmpty
        guard target != isColumnExpanded else {
            refreshVisibility()
            return
        }
        let responder = window?.firstResponder as? NSView
        let focusWasOnToggle = responder === pagesToggle
        let focusWasInColumn = responder?.isDescendant(of: column) == true
        let apply = {
            self.isColumnExpanded = target
            self.refreshVisibility()
            self.layoutSubtreeIfNeeded()
            if target && focusWasOnToggle {
                self.window?.makeFirstResponder(self.collapseButton)
            } else if !target && focusWasInColumn {
                self.transferFocusOutOfPagesControls()
            }
        }
        if animated { settling(apply) } else { apply() }
    }

    private func transferFocusOutOfPagesControls() {
        guard let window else { return }
        if !pagesToggle.isHidden {
            window.makeFirstResponder(pagesToggle)
        } else if threadsPanel.isOverlay, !threadsPanel.isHidden {
            if !threadsPanel.panelButton.isHiddenOrHasHiddenAncestor, window.makeFirstResponder(threadsPanel.panelButton) {
                return
            }
            if !threadsPanel.search.isHiddenOrHasHiddenAncestor, window.makeFirstResponder(threadsPanel.search) {
                return
            }
            window.makeFirstResponder(threadsPanel)
        } else if let composer = (chatView as? AgentPaneView)?.composer, !composer.isHiddenOrHasHiddenAncestor {
            window.makeFirstResponder(composer)
        } else if let chatView, !chatView.isHidden {
            window.makeFirstResponder(chatView)
        }
    }

    @objc private func collapsePagesPressed() {
        setColumnExpanded(false, animated: true)
    }

    private func updatePagesToggle() {
        let count = tabs.count
        let who = columnOwner ?? "it"
        pagesToggle.apply(count: count, tip: "Pages \(who) opened")
    }

    /// Puts the chat (the pane's view) in the desk.
    func host(_ chat: NSView) {
        if chat.superview !== self {
            chat.removeFromSuperview()
            addSubview(chat, positioned: .below, relativeTo: column)
        }
        chatView = chat
        chat.isHidden = showsOnlyPanel
        needsLayout = true
    }

    func apply(tabs: [ProjectSectionModel.Tab]) {
        guard tabs != self.tabs else { return }
        let responder = window?.firstResponder as? NSView
        let focusedRow = tabRows.first { responder === $0 || responder === $0.closeButton }
        let focusedTabID = focusedRow?.tab.id
        let focusedClose = focusedRow.map { responder === $0.closeButton } ?? false
        let focusWasInPages = responder === pagesToggle || responder?.isDescendant(of: column) == true
        self.tabs = tabs
        if tabs.isEmpty {
            isColumnExpanded = false
        }
        tabRows.forEach { $0.removeFromSuperview() }
        tabRows = tabs.map { tab in
            let row = ProjectTabRowView(tab: tab, identifier: "aere.project.deskTab.\(tab.id.uuidString)", closes: true, showsCloseAlways: true)
            let id = tab.id
            row.onSelect = { [weak self] in self?.onSelectTab?(id) }
            row.onClose = { [weak self] in self?.onCloseTab?(id) }
            column.addSubview(row)
            return row
        }
        updatePagesToggle()
        refreshVisibility()
        if focusWasInPages {
            layoutSubtreeIfNeeded()
            if tabs.isEmpty {
                transferFocusOutOfPagesControls()
            } else if let focusedTabID, let replacement = tabRows.first(where: { $0.tab.id == focusedTabID }), !replacement.isHiddenOrHasHiddenAncestor {
                window?.makeFirstResponder(focusedClose && !replacement.closeButton.isHidden ? replacement.closeButton : replacement)
            } else if !column.isHidden {
                window?.makeFirstResponder(collapseButton)
            } else {
                transferFocusOutOfPagesControls()
            }
        }
    }

    var showsColumn: Bool { !tabs.isEmpty && isColumnExpanded }
    var showsPagesChip: Bool { !tabs.isEmpty && !isColumnExpanded }

    /// The window is narrow: the panel overlays the chat from the right.
    var isNarrow: Bool { (windowWidthOverride ?? window?.frame.width ?? bounds.width) < Self.narrowWindowWidth }

    /// The panel button's state: the window's own setting, or, with an artifact open, whether it is back over the viewer.
    var panelWanted: Bool { viewer == nil ? panelShown : panelOverViewer }

    /// The panel is on screen.
    var panelVisible: Bool { showsThreads && panelWanted }

    /// Opens the viewer (or gives the open one); the panel folds behind it.
    func showViewer() -> ArtifactViewerView {
        panelOverViewer = false
        isPanelExpanded = false
        if let viewer { return viewer }
        let viewer = ArtifactViewerView(place: .besideChat)
        addSubview(viewer, positioned: .below, relativeTo: threadsPanel)
        self.viewer = viewer
        refreshVisibility()
        return viewer
    }

    func closeViewer() {
        guard let viewer else { return }
        // On its way out it is still there to be seen: `settling` lets go of it.
        if isSettling { leavingViewer = viewer } else { Self.letGo(of: viewer) }
        self.viewer = nil
        panelOverViewer = false
        refreshVisibility()
    }

    /// (ProjectDeskMotion.swift)
    var changesPage = false
    /// The viewer that closes in the change being made (`settling`).
    var leavingViewer: ArtifactViewerView?

    static func letGo(of viewer: ArtifactViewerView) {
        viewer.close()
        viewer.removeFromSuperview()
    }

    /// The viewer’s width: the whole desk where it and the chat don't both fit.
    static func viewerWidth(desk: CGFloat, window: CGFloat) -> CGFloat {
        guard window >= fullViewerWindowWidth, desk >= viewerMinWidth + chatMinWidth else { return desk }
        return min(max((desk * viewerShare).rounded(), viewerMinWidth), desk - chatMinWidth)
    }

    private func refreshVisibility() {
        header.isHidden = !showsThreads || showsOnlyPanel
        threadsPanel.isHidden = !panelVisible
        archivedStrip.isHidden = !(showsThreads && isArchived) || showsOnlyPanel
        chatView?.isHidden = showsOnlyPanel
        viewer?.isHidden = showsOnlyPanel
        column.isHidden = !showsColumn || viewer != nil || showsOnlyPanel
        pagesToggle.isHidden = !showsPagesChip || viewer != nil || showsOnlyPanel
        relayDrawer.isHidden = !showsRelayDrawer || !showsThreads || viewer != nil || showsOnlyPanel
        needsLayout = true
        needsDisplay = true
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        needsLayout = true
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        needsLayout = true
    }

    override func layout() {
        super.layout()
        // (PR C) With an artifact open the panel is never docked: it folds away, or overlays the viewer.
        let narrow = isNarrow || viewer != nil
        let docked = panelVisible && !narrow && !showsOnlyPanel
        let panelRoom = docked ? min(wantedPanelWidth, max(0, bounds.width - 420)) : 0
        threadsPanel.isOverlay = panelVisible && narrow && !showsOnlyPanel
        if showsOnlyPanel {
            threadsPanel.frame = bounds
        } else if panelVisible {
            let shadow = narrow ? ProjectThreadsPanel.overlayShadow : 0
            let width = min(wantedPanelWidth + shadow, max(bounds.width - Self.chatStrip, min(Self.leastOverlayWidth, bounds.width)))
            threadsPanel.frame = NSRect(x: bounds.width - (narrow ? width : panelRoom), y: 0, width: narrow ? width : panelRoom,
                                        height: bounds.height)
        }
        var room = bounds.width - panelRoom
        if let viewer {
            let width = Self.viewerWidth(desk: bounds.width, window: windowWidthOverride ?? window?.frame.width ?? bounds.width)
            viewer.coversChat = width >= bounds.width
            viewer.topBarHeight = showsThreads ? ProjectPageHeaderView.height : ArtifactViewerView.barHeight
            viewer.frame = NSRect(x: bounds.width - width, y: 0, width: width, height: bounds.height)
            // Covered, the chat keeps its size under the viewer.
            if !viewer.coversChat { room = bounds.width - width }
        }
        var top: CGFloat = 0
        if showsThreads {
            header.frame = NSRect(x: 0, y: 0, width: room, height: ProjectPageHeaderView.height)
            top = ProjectPageHeaderView.height
            if isArchived {
                archivedStrip.frame = NSRect(x: 0, y: top, width: room, height: ProjectArchivedStrip.height)
                top += ProjectArchivedStrip.height
            }
        }
        // (PR C) The viewer takes the room of the pages column.
        let below = showsOnlyPanel ? 0 : terminal.height(in: max(0, bounds.height - top)), bottom = bounds.height - below
        terminal.frame = NSRect(x: 0, y: bottom, width: room, height: below)
        let overlayOpen = threadsPanel.isOverlay
        let visibleRoom = overlayOpen ? max(0, min(room, threadsPanel.frame.minX)) : room
        let relayWidth = (!relayDrawer.isHidden && room >= 620) ? ProjectRelayDrawerView.width : 0
        let contentRoom = max(0, room - relayWidth)
        if !relayDrawer.isHidden {
            let drawW = relayWidth > 0 ? relayWidth : min(ProjectRelayDrawerView.width, room)
            relayDrawer.frame = NSRect(x: room - drawW, y: top, width: drawW, height: max(0, bottom - top))
        }
        let columnWidth = showsColumn && viewer == nil && !overlayOpen ? min(Self.columnWidth, contentRoom * 0.35) : 0
        let responder = window?.firstResponder as? NSView
        let hideColumn = columnWidth == 0 || showsOnlyPanel
        let chipSize = pagesToggle.preferredSize
        let chipFits = !overlayOpen || visibleRoom >= chipSize.width + 28
        let showChip = showsPagesChip && viewer == nil && !showsOnlyPanel && chipFits
        let focusWasHidden = (responder === pagesToggle && !showChip)
            || (responder?.isDescendant(of: column) == true && hideColumn)
        column.isHidden = hideColumn
        pagesToggle.isHidden = !showChip
        if let chatView, chatView.superview === self {
            chatView.frame = NSRect(x: 0, y: top, width: contentRoom - columnWidth, height: max(0, bottom - top))
            (chatView as? AgentPaneView)?.coveredTrailing = overlayOpen ? max(0, chatView.frame.maxX - threadsPanel.frame.minX) : 0
        }
        if showChip {
            let chipTop = top + (showsThreads ? 10 : AgentPaneView.tabHeaderHeight + 10)
            let chipX = max(12, visibleRoom - chipSize.width - 14)
            pagesToggle.frame = NSRect(x: chipX, y: chipTop, width: chipSize.width, height: chipSize.height)
        }
        if focusWasHidden, !inLayoutFocusHandoff {
            inLayoutFocusHandoff = true
            defer { inLayoutFocusHandoff = false }
            transferFocusOutOfPagesControls()
        }
        guard columnWidth > 0 else { return }
        column.frame = NSRect(x: room - columnWidth, y: top, width: columnWidth, height: max(0, bottom - top))
        collapseButton.frame = NSRect(x: columnWidth - 28, y: 11, width: 22, height: 22)
        heading.frame = NSRect(x: 12, y: 16, width: max(0, collapseButton.frame.minX - 16), height: 14)
        var y: CGFloat = 38
        for row in tabRows {
            row.frame = NSRect(x: 6, y: y, width: columnWidth - 14, height: ProjectSectionView.tabHeight + 4)
            y += ProjectSectionView.tabHeight + 6
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        guard showsThreads, !showsOnlyPanel else { return }
        // Paper, and a 1 pt hairline under the header's band (the panel draws the same line on). Across the whole page: the
        // panel lies on it, and while it slides in or out nothing of the page card shows beside it.
        ctx.setFillColor(AereTheme.Swatch.paper.cgColor(dark: dark))
        ctx.fill(bounds)
        ctx.setStrokeColor(AereTheme.Swatch.rule.cgColor(dark: dark))
        ctx.setLineWidth(1)
        ctx.move(to: CGPoint(x: 0, y: header.frame.maxY - 0.5))
        ctx.addLine(to: CGPoint(x: bounds.width, y: header.frame.maxY - 0.5))
        ctx.strokePath()
    }
}

/// Compact toggle chip shown when the agent has opened pages and the "Pages it opened" column is collapsed.
final class ProjectPagesToggleChip: ScribbleDrawnButton {
    var onPress: (() -> Void)?
    private var count = 0
    private var isHovering = false { didSet { if isHovering != oldValue { needsDisplay = true } } }
    private var trackingArea: NSTrackingArea?
    private let seed = AereTheme.seed(for: "aere.project.deskTabsToggle")

    static let height: CGFloat = 28

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        isBordered = false
        title = ""
        setButtonType(.momentaryChange)
        focusRingType = .none
        refusesFirstResponder = false
        target = self
        action = #selector(pressed)
        ScribbleLabels.identify(self, "aere.project.deskTabsToggle", label: "Pages it opened")
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    @objc private func pressed() { onPress?() }

    private var labelText: String { count == 1 ? "1 page" : "\(count) pages" }

    func apply(count: Int, tip: String) {
        self.count = count
        title = labelText
        toolTip = tip
        setAccessibilityLabel(tip)
        setAccessibilityValue(labelText)
        needsDisplay = true
    }

    var preferredSize: NSSize {
        let attributes: [NSAttributedString.Key: Any] = [.font: AereTheme.nsBodyFont(size: 11.5, weight: .semibold)]
        let textWidth = ceil((labelText as NSString).size(withAttributes: attributes).width)
        return NSSize(width: 10 + 14 + 5 + textWidth + 10 + AereTheme.compactShadowOffset, height: Self.height + AereTheme.compactShadowOffset)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self)
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseEntered(with event: NSEvent) { isHovering = true }
    override func mouseExited(with event: NSEvent) { isHovering = false }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        let off = AereTheme.compactShadowOffset
        let lift: CGFloat = isHighlighted ? 1 : (isHovering ? -0.5 : 0)
        let face = CGRect(x: 1 + lift, y: 1 + lift, width: bounds.width - off - 2, height: bounds.height - off - 2)
        let shadow = ScribblePen.roughRoundedRect(face.offsetBy(dx: off, dy: off), radius: 12, seed: seed, wobble: 0.4, outline: false).cgPath
        ScribbleTexture.fillChecker(ctx, area: shadow, color: AereTheme.Swatch.ink.cgColor(dark: dark), cell: AereTheme.checkerCell)
        ctx.addPath(ScribblePen.roughRoundedRect(face, radius: 12, seed: seed, wobble: 0.4, outline: false).cgPath)
        ctx.setFillColor((isHovering ? AereTheme.Swatch.card : AereTheme.Swatch.paper).cgColor(dark: dark))
        ctx.fillPath()
        let outlinePath = ScribblePen.roughRoundedRect(face, radius: 12, seed: seed, wobble: 0.4, outline: true).cgPath
        if showsKeyboardFocus {
            ScribbleFlat.stroke(ctx, outlinePath, .accent, width: ScribbleFlat.focusLine, dark: dark)
        } else {
            ctx.addPath(outlinePath)
            ctx.setStrokeColor(AereTheme.Swatch.inkFaint.cgColor(dark: dark))
            ctx.setLineWidth(1.2)
            ctx.strokePath()
        }

        let glyphRect = CGRect(x: face.minX + 8, y: face.midY - 7, width: 14, height: 14)
        ctx.addPath(ScribbleGlyph.agent.path(in: glyphRect, seed: seed))
        ctx.setStrokeColor(AereTheme.Swatch.inkSecondary.cgColor(dark: dark))
        ctx.setLineWidth(1.25)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        ctx.strokePath()
        ctx.addPath(ScribbleGlyph.agentTip(in: glyphRect))
        ctx.setFillColor(AereTheme.Swatch.accent.cgColor(dark: dark))
        ctx.fillPath()

        let text = NSAttributedString(string: labelText, attributes: [
            .font: AereTheme.nsBodyFont(size: 11.5, weight: .semibold),
            .foregroundColor: AereTheme.Swatch.ink.resolved(dark: dark),
        ])
        let size = text.size()
        text.draw(at: CGPoint(x: glyphRect.maxX + 5, y: face.midY - size.height / 2))
    }
}

/// "Pages it opened", on paper, a faint hand-drawn rule between it and the chat.
final class ProjectPagesColumnView: FlippedDrawnView {
    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        ctx.setFillColor(AereTheme.Swatch.paper.cgColor(dark: dark))
        ctx.fill(bounds)
        ctx.move(to: CGPoint(x: 0.5, y: 12))
        ctx.addLine(to: CGPoint(x: 1.1, y: bounds.height - 12))
        ctx.setStrokeColor(AereTheme.Swatch.inkFaint.cgColor(dark: dark))
        ctx.setLineWidth(1.2)
        ctx.strokePath()
    }
}

/// (Agent experience PR A) "Archived · Unarchive" under an archived project's header; its composer is off meanwhile.
final class ProjectArchivedStrip: FlippedDrawnView {
    private let label = ScribbleLabels.body("Archived ·", size: 12.5, swatch: .inkSecondary, weight: .medium)
    let unarchiveButton = ProjectTextLinkButton(title: "Unarchive", identifier: "aere.project.unarchive", size: 12.5)
    var onUnarchive: (() -> Void)?
    static let height: CGFloat = 34

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        ScribbleLabels.identify(self, "aere.project.archivedStrip", label: "Archived")
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        label.setAccessibilityElement(false)
        unarchiveButton.onPress = { [weak self] in self?.onUnarchive?() }
        [label, unarchiveButton].forEach(addSubview)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func layout() {
        super.layout()
        let lw = ceil(label.attributedStringValue.size().width) + 4
        let bw = unarchiveButton.preferredWidth
        let x = (bounds.width - lw - bw) / 2
        label.frame = NSRect(x: x, y: (bounds.height - 16) / 2, width: lw, height: 16)
        unarchiveButton.frame = NSRect(x: x + lw, y: (bounds.height - 22) / 2, width: bw, height: 22)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        ScribbleTexture.fillChecker(ctx, area: CGPath(rect: bounds, transform: nil), color: AereTheme.Swatch.inkFaint.cgColor(dark: dark),
                                    cell: AereTheme.checkerCell * 2)
        ctx.setStrokeColor(AereTheme.Swatch.inkFaint.cgColor(dark: dark))
        ctx.setLineWidth(1)
        ctx.move(to: CGPoint(x: 0, y: bounds.maxY - 0.5))
        ctx.addLine(to: CGPoint(x: bounds.maxX, y: bounds.maxY - 0.5))
        ctx.strokePath()
    }
}

// MARK: - Dropping a folder (Front door)

/// "Drop to make aere-site a project": shown over the sidebar's list while a folder from Finder is dragged over it.
final class ProjectDropHint: FlippedDrawnView {
    private let title = ScribbleLabels.body("", size: 13, swatch: .ink, weight: .bold)
    private let note = ScribbleLabels.body("", size: 11.5)
    private let seed = AereTheme.seed(for: "aere.project.dropHint")

    static let height: CGFloat = 92

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        ScribbleLabels.identify(self, "aere.project.dropHint", label: "Drop a folder")
        setAccessibilityElement(true)
        for label in [title, note] {
            label.alignment = .center
            label.lineBreakMode = .byTruncatingMiddle
        }
        note.lineBreakMode = .byWordWrapping
        note.maximumNumberOfLines = 2
        [title, note].forEach(addSubview)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    // The drop goes to the sidebar under it.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func show(title: String, note: String) {
        self.title.stringValue = title
        self.note.stringValue = note
        setAccessibilityValue(title)
        needsLayout = true
    }

    override func layout() {
        super.layout()
        title.frame = NSRect(x: 10, y: 38, width: bounds.width - 20, height: 18)
        note.frame = NSRect(x: 12, y: 58, width: bounds.width - 24, height: 30)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        let face = bounds.insetBy(dx: 2, dy: 2)
        ctx.addPath(ScribblePen.roughRoundedRect(face, radius: 12, seed: seed, wobble: 0.5, outline: false).cgPath)
        ctx.setFillColor(AereTheme.Swatch.card.cgColor(dark: dark))
        ctx.fillPath()
        ctx.addPath(ScribblePen.roughRoundedRect(face, radius: 12, seed: seed, wobble: 0.5, outline: true).cgPath)
        ctx.setStrokeColor(AereTheme.Swatch.accent.cgColor(dark: dark))
        ctx.setLineWidth(2)
        ctx.setLineDash(phase: 0, lengths: [6, 4])
        ctx.strokePath()
        ctx.setLineDash(phase: 0, lengths: [])
        let glyph = CGRect(x: bounds.midX - 11, y: 10, width: 22, height: 22)
        ctx.addPath(ScribbleGlyph.folder.path(in: glyph, seed: seed))
        ctx.setStrokeColor(AereTheme.Swatch.accent.cgColor(dark: dark))
        ctx.setLineWidth(1.5)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        ctx.strokePath()
    }
}
