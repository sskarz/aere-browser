//
//  ProjectThreadsPanel.swift
//  Aere Browser
//
//  (Agent experience PR A, 2026-12-15; was Agents redesign PR 4) The right panel of a project's page (design.md
//  "Threads panel", "Context tab"). Its tab row shares the header's 52 pt band: "Threads" and "Context" (the selected
//  one underlined in red), + (`aere.threads.newThread`, "New thread"), which opens a small card under it: a task
//  field, the agent chip and Start (the thread starts exactly as `start_thread` would, from the person); then
//  (2026-12-16, project page like Claude Projects) ⤢ (`aere.threads.expand`: the panel fills the page, ⤡ puts it back)
//  and the panel button (`aere.threads.panel`, ⌥⌘P). The panel is raised card paper, the header's rule runs on across it.
//
//  The Threads tab: the search field (`aere.threads.search`, "Search threads and artifacts", 32 pt, ⌥⌘F), then one
//  scrolling list (an `NSTableView` with row reuse): Needs you · n (red), Working · n, Idle · n, Resolved · n (folded
//  by default; a heading's click folds or unfolds its group). An empty group isn't shown. With no threads: one line and
//  a New thread button. While a query is in the field the groups give way to one list ordered by last change, Resolved
//  included, with the matched words underlined in red; no match: "Nothing matches “foo”." and Clear. Esc in the field
//  clears it, then hands the focus back to the composer.
//
//  A row (`aere.threads.row.N`): status glyph (the ink trail while working, the ink ring with its "!" stamp while it
//  needs you — played once per question —, a dotted circle when idle, a filled check when resolved), title, the agent's
//  logo, the time since its last change; its status line (two lines at most); chips for PRs (opens the link) and its
//  branch (copies it). Click opens the thread; right-click: Open, Open in a tab, Rename, Resolve or Reopen, Delete
//  thread…; dragging a row onto the composer inserts its id ("t3").
//
//  (PR C) Above the groups: the Artifacts shelf (ArtifactShelfView.swift), one row of the same list, hidden when the
//  project has none. "All ›" puts the artifact grid in the list's place (ArtifactGridView.swift). The search covers both;
//  a row's "▤ 2" chip shows only that thread's artifacts on the shelf.
//
//  (2026-12-16) A thread opens right here, in the list's place (`showThread`): `ProjectThreadBar` (‹, its agent and name, ⋯)
//  over its own chat and composer (the window's thread pane). ‹, Esc, ⌘[ or the Threads tab bring the list back.
//
//  The Context tab is `ProjectContextView` (ProjectContextView.swift). The panel's width (320–600 pt, default 488) is
//  dragged at its left edge and kept per window by the window (`aere.projects.panelWidth`).
//

import AereAgentKit
import AppKit
import SwiftUI
import Foundation

final class ProjectThreadsPanel: FlippedDrawnView, NSTableViewDataSource, NSTableViewDelegate, NSTextFieldDelegate {
    enum Tab: String { case threads, context }

    /// One line of the list.
    enum Item: Equatable {
        case heading(ProjectThreadsModel.Group, count: Int, folded: Bool)
        /// (Roomier project page) "Show more · 7": the rest of a long group.
        case more(ProjectThreadsModel.Group, hidden: Int)
        case matches(Int)
        case row(ProjectThreadsModel.Row)
        case empty
        case noMatch(String)
        /// (PR C) The Artifacts shelf (the panel's one `shelf` view shows its content).
        case shelf(showsCards: Bool)
        /// (PR C) Two cards of the artifact grid.
        case artifacts([ArtifactListItem])
        /// (PR C) The grid's filters leave nothing.
        case noArtifact
        /// The list's filter leaves nothing.
        case noFiltered

        /// What makes it the same line after a change (its words may differ).
        var id: AnyHashable {
            switch self {
            case .heading(let group, _, _): "heading \(group)"
            case .more(let group, _): "more \(group)"
            case .row(let row): row.id.key
            case .artifacts(let pair): pair.map(\.id)
            case .matches: "matches"
            case .empty: "empty"
            case .noMatch: "noMatch"
            case .shelf: "shelf"
            case .noArtifact: "noArtifact"
            case .noFiltered: "noFiltered"
            }
        }
    }

    var onOpen: ((ProjectThreadsModel.RowID) -> Void)?
    /// Start a thread from the + card: the agent and the task (the person's own words).
    var onStartThread: ((AgentPaneAgentKind, String) -> Void)?
    /// The agents the + card's chip offers (set up on this Mac), and the one it starts with.
    var availableAgents: () -> [AgentPaneAgentKind] = { AgentThreadCommand.aliases.map(\.kind) }
    var defaultAgent: () -> AgentPaneAgentKind? = { AgentPaneLastAgent.load() }
    /// A row's right-click menu.
    var rowMenu: ((ProjectThreadsModel.RowID) -> NSMenu?)?
    /// A PR chip with a link.
    var onOpenURL: ((URL) -> Void)?
    /// Something to tell the person ("Copied aere/claude-3f2a").
    var onNotice: ((String) -> Void)?
    /// Esc in an empty search field: the focus goes back to the composer.
    var onEscape: (() -> Void)?
    /// The panel's width was dragged (the window keeps it).
    var onWidthChanged: ((CGFloat) -> Void)?
    /// The width while the edge is dragged (relayout only).
    var onWidthDragging: ((CGFloat) -> Void)?
    /// The width the person chose (where a drag starts).
    var preferredWidth: () -> CGFloat = { ProjectThreadsPanel.defaultWidth }
    private var dragRawWidth: CGFloat?
    // (PR C) Artifacts: open one, its right-click menu, and where a filter's menu pops up.
    var onOpenArtifact: ((UUID) -> Void)?
    var artifactMenu: ((UUID, NSView) -> NSMenu?)?
    var popUpMenu: ((NSMenu, NSView) -> Void)?
    let shelf = ArtifactShelfView(frame: .zero)
    let gridHeader = ArtifactGridHeaderView()
    let gridFilterBar = ArtifactGridFilterBar()
    /// The artifact grid is in the list's place.
    private(set) var showsGrid = false
    private(set) var gridFilters = ArtifactGridFilters()
    /// The thread whose chip filters the shelf.
    private(set) var shelfThread: (key: UUID, name: String)?
    /// The tab changed.
    var onTabChanged: ((Tab) -> Void)?

    let newThreadButton = ScribbleIconButton(glyph: .plus, identifier: "aere.threads.newThread", label: "New thread")
    /// The panel fills the page (⤢), or goes back beside the chat (⤡).
    let expandButton = ScribbleIconButton(glyph: .expand, identifier: "aere.threads.expand", label: "Fill the page")
    let panelButton = ProjectPanelToggleButton(identifier: "aere.threads.panel")
    /// What stays at the panel's left edge whatever its width (the rest is centred, or at its right edge).
    var leadingParts: [NSView] { [threadsTab, contextTab, resizeHandle, threadBar] }
    /// Where the list's column starts.
    var listEdge: CGFloat { scroll.frame.minX }
    var onExpand: (() -> Void)?
    var onPanel: (() -> Void)?
    /// The bar over the thread open here, and its chat (nil: the list shows).
    let threadBar = ProjectThreadBar(frame: .zero)
    private(set) weak var threadView: NSView?
    /// What the panel shows is being changed for something else (`swapping`), and the changes on their way.
    private var isSwapping = false
    private var swapMotion: InkSettle?
    private var rowMotion: InkSettle?
    /// Threads was pressed over an open thread: back to the list.
    var onLeaveThread: (() -> Void)?
    /// A thread is in the list's place.
    var showsThread: Bool { threadView != nil && tab == .threads }
    private(set) var model = ProjectThreadsModel()
    let threadsTab = ProjectPanelTabButton(title: "Threads", identifier: "aere.threads.tab.threads")
    let contextTab = ProjectPanelTabButton(title: "Context", identifier: "aere.threads.tab.context")
    let searchBox = ProjectSearchBox(frame: .zero)
    var search: NSTextField { searchBox.field }
    /// (Roomier project page) What the list is narrowed to, picked from this button's menu.
    let filterButton = ProjectFilterButton()
    private(set) var filter = ProjectThreadsModel.Filter.everything
    let table = ProjectThreadsTableView(frame: .zero)
    /// The keyboard on the rows and cards.
    private(set) lazy var keyboard = ProjectThreadsKeyboard(panel: self)
    private let scroll = NSScrollView()
    let context = ProjectContextView(frame: .zero)
    let newThreadCard = ProjectNewThreadCard(frame: .zero)
    private let resizeHandle = ProjectPanelResizeHandle(frame: .zero)
    private(set) var tab: Tab = .threads
    private(set) var items: [Item] = []
    /// Groups the person folded (Resolved starts folded).
    private(set) var folded: Set<ProjectThreadsModel.Group> = [.resolved]
    /// The person folded or unfolded Resolved: until then it opens by itself when nothing else is listed.
    private var choseResolved = false
    /// Long groups the person asked to see whole ("Show more").
    private(set) var shownWhole: Set<ProjectThreadsModel.Group> = []
    /// A quiet group lists this many of its threads before "Show more".
    static let shortCount = 6
    /// The search's matches (nil: no query, or none run yet).
    private(set) var matched: Set<ProjectThreadsModel.RowID>?
    let searcher = ProjectThreadsSearch()
    /// Questions whose ink ring has played (it plays once per question, then stays).
    private(set) var ringsPlayed: Set<String> = []
    /// Rings that played animated / were shown still (tests).
    private(set) var animatedRings = 0
    private(set) var stillRings = 0
    /// (Tests) Reduce Motion as the panel sees it.
    var reduceMotion: () -> Bool = { AereTheme.reduceMotion }
    /// It is the overlay of a narrow window (drawn with the checker shadow on its left).
    var isOverlay = false { didSet { if isOverlay != oldValue { needsLayout = true; needsDisplay = true } } }

    /// The panel fills the page (the chat side is hidden).
    var isExpanded = false {
        didSet {
            guard isExpanded != oldValue else { return }
            expandButton.glyph = isExpanded ? .collapse : .expand
            expandButton.setAccessibilityLabel(isExpanded ? "Put it back beside the chat" : "Fill the page")
            expandButton.setAccessibilityValue(isExpanded ? "expanded" : "")
            expandButton.toolTip = isExpanded ? "Put it back beside the chat" : "Fill the page"
            needsLayout = true
            needsDisplay = true
        }
    }

    static let defaultWidth: CGFloat = 488
    /// The width nobody chose, where the page has less room (a laptop with the sidebar open).
    static let snugWidth: CGFloat = 420
    static let minWidth: CGFloat = 320
    static let maxWidth: CGFloat = 600
    /// The list's (and a thread's) widest column while the panel fills the page.
    static let expandedColumnWidth: CGFloat = 800
    static let tabRowHeight: CGFloat = ProjectPageHeaderView.height
    static let padding: CGFloat = 20
    /// The overlay's checker shadow, on its left.
    static var overlayShadow: CGFloat { AereTheme.shadowOffset + 2 }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        ScribbleLabels.identify(self, "aere.threads", label: "Threads")
        setAccessibilityElement(false)
        threadsTab.onPress = { [weak self] in
            guard let self else { return }
            if self.showsThread { self.onLeaveThread?() } else { self.select(.threads) }
        }
        contextTab.onPress = { [weak self] in self?.select(.context) }
        newThreadButton.target = self
        newThreadButton.action = #selector(newThreadPressed)
        newThreadButton.toolTip = "New thread"
        expandButton.target = self
        expandButton.action = #selector(expandPressed)
        expandButton.toolTip = "Fill the page"
        panelButton.isOn = true
        panelButton.target = self
        panelButton.action = #selector(panelPressed)
        searchBox.field.delegate = self
        searchBox.onClear = { [weak self] in self?.clearSearch() }
        filterButton.onPress = { [weak self] view in
            guard let self else { return }
            self.popUpMenu?(self.filterMenu(), view)
        }
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.borderType = .noBorder
        scroll.scrollerStyle = .overlay
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("thread"))
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column)
        table.headerView = nil
        table.backgroundColor = .clear
        table.intercellSpacing = .zero
        table.selectionHighlightStyle = .none
        table.usesAutomaticRowHeights = false
        table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        table.focusRingType = .none
        table.style = .plain
        table.dataSource = self
        table.delegate = self
        table.setDraggingSourceOperationMask(.copy, forLocal: false)
        ScribbleLabels.identify(table, "aere.threads.list", label: "Threads")
        scroll.documentView = table
        addSubview(keyboard)
        keyboard.onEscape = { [weak self] in self?.onEscape?() }
        keyboard.onLeaveTop = { [weak self] in _ = self.map { $0.window?.makeFirstResponder($0.searchBox.field) } }
        context.isHidden = true
        newThreadCard.isHidden = true
        newThreadCard.onStart = { [weak self] kind, task in
            self?.closeNewThreadCard()
            self?.onStartThread?(kind, task)
        }
        newThreadCard.onCancel = { [weak self] in self?.closeNewThreadCard() }
        resizeHandle.onDrag = { [weak self] dx in self?.dragWidth(by: dx) }
        resizeHandle.onEnd = { [weak self] in self?.endWidthDrag() }
        wireArtifacts()
        [threadsTab, contextTab, newThreadButton, expandButton, panelButton, searchBox, filterButton, gridHeader, gridFilterBar, scroll, context, threadBar, resizeHandle, newThreadCard].forEach(addSubview)
        threadBar.isHidden = true
        refreshTabs()
        rebuild()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var mouseDownCanMoveWindow: Bool { false }

    // MARK: Model

    var query: String { searchBox.field.stringValue }
    private var trimmedQuery: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }

    func apply(_ model: ProjectThreadsModel) {
        let old = self.model
        self.model = model
        if old.rows != model.rows {
            searcher.rebuild(model.rows)
            // The rows changed under a query: match again at once (the agent changed them, not the person typing).
            if !trimmedQuery.isEmpty { matched = ProjectThreadsSearch.match(searcher.index, query: trimmedQuery) }
        }
        // Another project starts on its list; so does one whose last artifact was deleted.
        if old.artifacts.projectID != model.artifacts.projectID {
            resetArtifacts()
            filter = .everything
            filterButton.isOn = false
            folded = [.resolved]
            choseResolved = false
            shownWhole = []
        } else if showsGrid, model.artifacts.isEmpty { resetArtifacts() }
        rebuild(changes: old.artifacts == model.artifacts ? ([], []) : model.artifacts.changes(since: old.artifacts),
                settles: old.artifacts.projectID == model.artifacts.projectID && trimmedQuery.isEmpty)
        // A question that was answered is forgotten, so a later one (an agent may reuse its request ids) rings again.
        // (PR 97 review) Only this project's threads are pruned: another project's rings don't replay on a switch back.
        let current = Set(model.rows.compactMap(\.question))
        let threadsHere = Set(model.rows.map { $0.id.key.uuidString })
        ringsPlayed = ringsPlayed.filter { question in
            let thread = String(question.prefix { $0 != "|" })
            return !threadsHere.contains(thread) || current.contains(question)
        }
    }

    /// The thread rows the list shows, in order (search results, or the unfolded groups).
    var shownRows: [ProjectThreadsModel.Row] { items.compactMap { if case .row(let row) = $0 { row } else { nil } } }

    /// The row views for the shown rows, in order (made now if need be; tests and VoiceOver).
    var rows: [ProjectThreadsRowView] {
        layoutSubtreeIfNeeded()
        return items.indices.compactMap { index in
            guard case .row = items[index] else { return nil }
            return table.view(atColumn: 0, row: index, makeIfNecessary: true) as? ProjectThreadsRowView
        }
    }

    /// (2026-12-16) The middle of a thread's mark in the list, in `view`, when it can be seen.
    func glyphCenter(of thread: UUID, in view: NSView) -> CGPoint? {
        guard !isHidden, !searchBox.isHiddenOrHasHiddenAncestor else { return nil }
        layoutSubtreeIfNeeded()
        guard let index = items.firstIndex(where: { if case .row(let row) = $0 { row.id.key == thread } else { false } }),
              let row = table.view(atColumn: 0, row: index, makeIfNecessary: false) as? ProjectThreadsRowView,
              scroll.documentVisibleRect.contains(table.convert(row.glyphRect, from: row)) else { return nil }
        return view.convert(CGPoint(x: row.glyphRect.midX, y: row.glyphRect.midY), from: row)
    }

    /// (Agent experience PR B) The row view of thread `id` when it is listed (made now if need be).
    func rowView(for id: ProjectThreadsModel.RowID) -> NSView? {
        guard let index = items.firstIndex(where: { if case .row(let row) = $0 { row.id == id } else { false } }) else { return nil }
        layoutSubtreeIfNeeded()
        return table.view(atColumn: 0, row: index, makeIfNecessary: true)
    }

    /// A group heading's view (made now if need be).
    func heading(_ group: ProjectThreadsModel.Group) -> ProjectThreadsHeadingView? {
        guard let index = items.firstIndex(where: { if case .heading(group, _, _) = $0 { true } else { false } }) else { return nil }
        layoutSubtreeIfNeeded()
        return table.view(atColumn: 0, row: index, makeIfNecessary: true) as? ProjectThreadsHeadingView
    }

    /// The shown headings by group.
    var headings: [ProjectThreadsModel.Group: ProjectThreadsHeadingView] {
        var all: [ProjectThreadsModel.Group: ProjectThreadsHeadingView] = [:]
        for group in ProjectThreadsModel.Group.allCases { if let view = heading(group) { all[group] = view } }
        return all
    }

    /// The empty state's view, when shown.
    var emptyView: ProjectThreadsEmptyView? {
        guard let index = items.firstIndex(of: .empty) else { return nil }
        layoutSubtreeIfNeeded()
        return table.view(atColumn: 0, row: index, makeIfNecessary: true) as? ProjectThreadsEmptyView
    }

    /// The no-match view, when shown.
    var noMatchView: ProjectThreadsNoMatchView? {
        guard items.count == 1, items[0].isNoMatch else { return nil }
        layoutSubtreeIfNeeded()
        return table.view(atColumn: 0, row: 0, makeIfNecessary: true) as? ProjectThreadsNoMatchView
    }

    /// `settles`: rows that stay glide to their new places (not while words are typed in the search field: the list follows
    /// the typing at once; nor for another project's list).
    private func rebuild(changes: (new: Set<UUID>, updated: Set<UUID>) = ([], []), settles: Bool = false) {
        var next: [Item] = []
        let text = trimmedQuery
        // A filter is about threads: the shelf comes back with everything.
        let hasArtifacts = !showsGrid && filter == .everything && showShelf(query: text, changes: changes)
        if hasArtifacts { next.append(.shelf(showsCards: shelf.state.showsCards)) }
        if showsGrid {
            next = gridItems(query: text)
        } else if !text.isEmpty {
            let ids = matched ?? ProjectThreadsSearch.match(searcher.index, query: text)
            let list = model.rows.filter { ids.contains($0.id) && filter.keeps($0) }.sorted { ProjectThreadsModel.newestFirst($0, $1) }
            if list.isEmpty {
                // (PR C) Only artifacts match: the shelf says so.
                if !hasArtifacts { next = [.noMatch(text)] }
            } else {
                next.append(.matches(list.count))
                next += list.map(Item.row)
            }
        } else if model.rows.isEmpty {
            next.append(.empty)
        } else {
            for group in ProjectThreadsModel.Group.allCases {
                let list = model.rows(in: group).filter(filter.keeps)
                guard !list.isEmpty else { continue }
                let folds = isFolded(group)
                next.append(.heading(group, count: list.count, folded: folds))
                guard !folds else { continue }
                let short = shortened(list, in: group)
                next += short.map(Item.row)
                if short.count < list.count { next.append(.more(group, hidden: list.count - short.count)) }
            }
            if next.isEmpty { next = [.noFiltered] }
        }
        guard next != items else { return }
        let moving = settles && !isSwapping ? InkRows(table, in: scroll, ids: items.map(\.id), next: next.map(\.id), earlier: rowMotion) : nil
        if moving == nil { rowMotion?.finish() }
        items = next
        table.reloadData()
        rowMotion = moving?.settle(ids: next.map(\.id))
        keyboard.rowsDidChange()
        setAccessibilityValue("\(shownRows.count) threads shown")
    }

    func toggle(_ group: ProjectThreadsModel.Group) {
        if isFolded(group) { folded.remove(group) } else { folded.insert(group) }
        if group == .resolved { choseResolved = true }
        rebuild(settles: true)
    }

    /// (Roomier project page) Resolved starts folded, but opens by itself when it is all there is (or a filter looks
    /// through it), so the panel is never an empty sheet over a folded heading.
    func isFolded(_ group: ProjectThreadsModel.Group) -> Bool {
        guard folded.contains(group) else { return false }
        guard group == .resolved, !choseResolved else { return true }
        return filter == .everything && model.rows.contains { $0.group != .resolved }
    }

    /// The first of a long quiet group. What needs the person or works now is always listed whole, and so is what a filter
    /// found; "Show more" never stands for a single thread.
    private func shortened(_ list: [ProjectThreadsModel.Row], in group: ProjectThreadsModel.Group) -> [ProjectThreadsModel.Row] {
        guard filter == .everything, group != .needsYou, group != .working, !shownWhole.contains(group),
              list.count > Self.shortCount + 1 else { return list }
        return Array(list.prefix(Self.shortCount))
    }

    /// "Show more": the whole group, until another project's page.
    func showAll(_ group: ProjectThreadsModel.Group) {
        shownWhole.insert(group)
        rebuild(settles: true)
    }

    // MARK: Filter

    func setFilter(_ filter: ProjectThreadsModel.Filter) {
        guard filter != self.filter else { return }
        self.filter = filter
        filterButton.isOn = filter != .everything
        rebuild(settles: true)
        if !items.isEmpty { table.scrollRowToVisible(0) }
    }

    /// Everything, then what is new, has a pull request or an artifact, then each agent with a thread here.
    func filterMenu() -> NSMenu {
        let menu = NSMenu()
        func add(_ title: String, _ key: String, _ filter: ProjectThreadsModel.Filter) {
            menu.addAction(title, "aere.menu.threads.filter.\(key)") { [weak self] in self?.setFilter(filter) }
                .state = self.filter == filter ? .on : .off
        }
        add("Everything", "everything", .everything)
        menu.addItem(.separator())
        add("New Since You Looked", "unread", .unread)
        add("With a Pull Request", "pullRequest", .withPullRequest)
        add("With an Artifact", "artifact", .withArtifact)
        let agents = model.agents
        if agents.count > 1 {
            menu.addItem(.separator())
            for agent in agents { add(agent.name, "agent.\(agent.kind.rawValue)", .agent(agent.kind)) }
        }
        return menu
    }

    /// Unfolds `group` and scrolls to it (the Needs you pill).
    func reveal(_ group: ProjectThreadsModel.Group) {
        if threadView != nil { onLeaveThread?() }
        if tab != .threads { select(.threads) }
        closeArtifactGrid()
        if !query.isEmpty { setQuery("") }
        folded.remove(group)
        setFilter(.everything)
        rebuild()
        if let index = items.firstIndex(where: { if case .heading(group, _, _) = $0 { true } else { false } }) {
            table.scrollRowToVisible(min(items.count - 1, index + 1))
            table.scrollRowToVisible(index)
        }
    }

    // MARK: Search

    /// Sets the search text and matches at once (tests, and programmatic searches).
    func setQuery(_ text: String) {
        searchBox.field.stringValue = text
        searcher.cancel()
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        matched = trimmed.isEmpty ? nil : ProjectThreadsSearch.match(searcher.index, query: trimmed)
        searchBox.refresh()
        rebuild()
    }

    func controlTextDidChange(_ obj: Notification) {
        guard (obj.object as? NSTextField) === searchBox.field else { return }
        searchBox.refresh()
        let text = trimmedQuery
        if text.isEmpty {
            searcher.cancel()
            matched = nil
            rebuild()
            return
        }
        searcher.search(text) { [weak self] ids in
            guard let self, self.trimmedQuery == text else { return }
            self.matched = ids
            self.rebuild()
        }
    }

    func controlTextDidBeginEditing(_ obj: Notification) { searchBox.needsDisplay = true }
    func controlTextDidEndEditing(_ obj: Notification) { searchBox.needsDisplay = true }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        guard control === searchBox.field else { return false }
        if selector == #selector(NSResponder.cancelOperation(_:)) {
            escapeInSearch()
            return true
        }
        if selector == #selector(NSResponder.moveDown(_:)) { return keyboard.focusFirst() }
        // (Play-test) Return opens the first match, so a search needs no pointer.
        if selector == #selector(NSResponder.insertNewline(_:)), !trimmedQuery.isEmpty {
            return openFirstMatch()
        }
        return false
    }

    /// Opens the first thread listed (Return in the search field). False when none is.
    @discardableResult
    func openFirstMatch() -> Bool {
        if let artifact = firstArtifactMatch {
            onOpenArtifact?(artifact)
            return true
        }
        for item in items {
            guard case .row(let row) = item else { continue }
            onOpen?(row.id)  // the thread's composer takes the focus
            return true
        }
        return false
    }

    /// Esc in the field: clears it; when it is empty, the composer gets the focus back.
    func escapeInSearch() {
        if query.isEmpty { onEscape?() } else { clearSearch() }
    }

    func clearSearch() {
        setQuery("")
        window?.makeFirstResponder(searchBox.field)
    }

    /// ⌥⌘F: the Threads tab, the field focused (its text selected).
    func focusSearch() {
        if threadView != nil { onLeaveThread?() }
        if tab != .threads { select(.threads) }
        window?.makeFirstResponder(searchBox.field)
        searchBox.field.currentEditor()?.selectAll(nil)
    }

    // MARK: Tabs

    func select(_ tab: Tab) {
        guard tab != self.tab else { return }
        swapping(toward: tab == .context ? 1 : -1) {
            self.tab = tab
            refreshTabs()
            onTabChanged?(tab)
        }
    }

    private func refreshTabs() {
        threadsTab.isSelected = tab == .threads
        contextTab.isSelected = tab == .context
        let list = tab == .threads && !showsThread
        searchBox.isHidden = !list
        filterButton.isHidden = !list || showsGrid
        scroll.isHidden = !list
        gridHeader.isHidden = !list || !showsGrid
        threadBar.isHidden = !showsThread
        threadView?.isHidden = !showsThread
        gridFilterBar.isHidden = gridHeader.isHidden
        context.isHidden = tab != .context
        if tab == .context { closeNewThreadCard() }
        needsLayout = true
        needsDisplay = true
    }

    // MARK: A thread (2026-12-16)

    /// Shows `view` (a thread's chat) under its bar in the list's place; nil: the list again.
    func showThread(_ view: NSView?, _ model: ProjectThreadBar.Model?) {
        if let model, view != nil { threadBar.apply(model) }
        guard view !== threadView || view?.superview !== self && view != nil else { return }
        // The thread comes in from the right, the list from the left.
        swapping(toward: view == nil ? -1 : threadView == nil ? 1 : 0) { place(view) }
    }

    private func place(_ view: NSView?) {
        threadView?.removeFromSuperview()
        threadView = view
        if let view {
            if tab != .threads { select(.threads) }
            closeNewThreadCard()
            addSubview(view, positioned: .below, relativeTo: threadBar)
        } else {
            threadBar.endRename(commit: false)
        }
        refreshTabs()
        layoutSubtreeIfNeeded()
    }

    // MARK: Motion (docs/features/smooth-transitions.md)

    /// Makes `change` to what the panel shows under its tabs: the new content comes in from the side it is on (`direction`:
    /// 1 the right, -1 the left, 0 in place), the old one goes the other way. Nested calls are one change.
    func swapping(toward direction: CGFloat, _ change: () -> Void) {
        guard !isSwapping, (superview as? ProjectDeskView)?.changesPage != true, let run = InkSettle(in: self) else { return change() }
        isSwapping = true
        defer { isSwapping = false }
        layoutSubtreeIfNeeded()
        let before = swappedParts.filter { !$0.isHidden }, oldTab = tab
        let area = NSRect(x: scroll.frame.minX, y: Self.tabRowHeight, width: scroll.frame.width, height: bounds.height - Self.tabRowHeight)
            .union(threadBar.isHidden ? .null : NSRect(x: threadBar.frame.minX, y: Self.tabRowHeight, width: threadBar.frame.width, height: 1))
        run.take(over: swapMotion)
        run.take(over: rowMotion)
        let ghost = InkPicture(of: self, rect: area)?.ghost(area, frame: NSRect(origin: .zero, size: area.size))
        change()
        layoutSubtreeIfNeeded()
        let after = swappedParts.filter { !$0.isHidden }
        guard before != after else { return }
        let step = direction * InkSettle.T.sideStep
        for part in after { run.arrive(part, from: CGVector(dx: step, dy: 0)) }
        if let ghost {
            // It goes to the side, but never over the chat beside the panel.
            let opening = InkGhostView(opening: area)
            opening.addSubview(ghost)
            addSubview(opening, positioned: .below, relativeTo: resizeHandle)
            run.keep(opening)
            run.leave(ghost, by: CGVector(dx: -step, dy: 0))
        }
        // Nor does what comes in from the left.
        clipsToBounds = true
        run.then { [weak self] in self?.clipsToBounds = false }
        if tab != oldTab { (tab == .threads ? threadsTab : contextTab).writeUnderline(with: run) }
        swapMotion = run
        run.start()
    }

    /// Everything under the tabs that shows with one content or another.
    private var swappedParts: [NSView] {
        [searchBox, filterButton, gridHeader, gridFilterBar, scroll, context, threadBar] + [threadView].compactMap { $0 }
    }

    // MARK: New thread

    @objc private func expandPressed() { onExpand?() }
    @objc private func panelPressed() { onPanel?() }

    @objc private func newThreadPressed() {
        if newThreadCard.isHidden { openNewThreadCard() } else { closeNewThreadCard() }
    }

    func openNewThreadCard() {
        if tab != .threads { select(.threads) }
        let run = newThreadCard.isHidden ? InkSettle(in: self) : nil
        newThreadCard.prepare(agents: availableAgents(), chosen: defaultAgent())
        newThreadCard.isHidden = false
        needsLayout = true
        layoutSubtreeIfNeeded()
        run?.arrive(newThreadCard, from: CGVector(dx: 0, dy: -InkSettle.T.rise))
        run?.start()
        window?.makeFirstResponder(newThreadCard.taskField)
    }

    /// A thread that didn't start: the card is back with its words. What the person has typed there since stays, and so
    /// does the keyboard when it is in another field by now.
    func returnNewThread(_ kind: AgentPaneAgentKind, task: String) {
        guard newThreadCard.isHidden || newThreadCard.task.isEmpty else { return }
        let elsewhere = window?.firstResponder.flatMap { $0 is NSText && newThreadCard.isHidden ? $0 : nil }
        openNewThreadCard()
        newThreadCard.fill(kind, task: task)
        if let elsewhere { window?.makeFirstResponder(elsewhere) }
    }

    func closeNewThreadCard() {
        guard !newThreadCard.isHidden else { return }
        if let editor = newThreadCard.taskField.currentEditor(), window?.firstResponder === editor { window?.makeFirstResponder(nil) }
        let run = isSwapping ? nil : InkSettle(in: self)
        let ghost = run.flatMap { _ in InkPicture(of: newThreadCard)?.ghost(newThreadCard.bounds, frame: newThreadCard.frame) }
        newThreadCard.isHidden = true
        guard let run, let ghost else { return }
        addSubview(ghost, positioned: .above, relativeTo: newThreadCard)
        run.leave(ghost, by: CGVector(dx: 0, dy: -InkSettle.T.rise))
        run.start()
    }

    // MARK: Width

    /// (Review L1/L2) A drag starts from the width the person chose (not the frame, which a narrow window may have
    /// shrunk), follows the pointer with only a relayout, and is kept once, when the drag ends.
    private func dragWidth(by dx: CGFloat) {
        let raw = (dragRawWidth ?? preferredWidth()) - dx
        dragRawWidth = raw
        onWidthDragging?(Self.clampWidth(raw))
    }

    private func endWidthDrag() {
        guard let raw = dragRawWidth else { return }
        dragRawWidth = nil
        onWidthChanged?(Self.clampWidth(raw))
    }

    static func clampWidth(_ width: CGFloat) -> CGFloat { min(maxWidth, max(minWidth, width)) }

    // MARK: Artifacts (PR C)

    private func wireArtifacts() {
        shelf.onOpen = { [weak self] id in self?.onOpenArtifact?(id) }
        shelf.menuProvider = { [weak self] id, card in self?.artifactMenu?(id, card) }
        shelf.onAll = { [weak self] in self?.openArtifactGrid() }
        shelf.onShowAll = { [weak self] in self?.showAllArtifacts() }
        shelf.onFold = { [weak self] in
            // A search or a thread's chip shows the cards anyway: nothing to fold.
            guard let self, self.trimmedQuery.isEmpty, self.shelfThread == nil else { return }
            let project = self.model.artifacts.projectID
            ArtifactShelfModel.setFolded(!ArtifactShelfModel.isFolded(project), for: project)
            self.rebuild(settles: true)
        }
        gridHeader.backButton.onPress = { [weak self] in self?.closeArtifactGrid() }
        gridFilterBar.kindChip.onPress = { [weak self] view in
            guard let self else { return }
            self.popUpMenu?(self.kindMenu(), view)
        }
        gridFilterBar.makerChip.onPress = { [weak self] view in
            guard let self else { return }
            self.popUpMenu?(self.makerMenu(), view)
        }
    }

    /// Another project: its list, unfiltered.
    private func resetArtifacts() {
        showsGrid = false
        gridFilters = ArtifactGridFilters()
        shelfThread = nil
        refreshTabs()
    }

    /// Gives the shelf what matches; false when there is nothing to show.
    private func showShelf(query: String, changes: (new: Set<UUID>, updated: Set<UUID>)) -> Bool {
        // The thread's last artifact went: the whole shelf again.
        if let thread = shelfThread, !model.artifacts.items.contains(where: { $0.chatKey == thread.key }) { shelfThread = nil }
        // A search looks through every artifact; the chip's thread is back once it is cleared.
        let thread = query.isEmpty ? shelfThread : nil
        let found = model.artifacts.matching(query, chat: thread?.key)
        guard !found.isEmpty else { return false }
        let project = model.artifacts.projectID
        shelf.show(.init(items: found, isFolded: ArtifactShelfModel.isFolded(project), madeBy: thread?.name, query: query),
                   new: changes.new, updated: changes.updated)
        return true
    }

    /// A row's "▤ 2": the shelf shows only what that thread made ("Show all" goes back).
    func showArtifacts(of row: ProjectThreadsModel.Row) {
        shelfThread = (row.id.key, row.threadID ?? row.name)
        // A filtered list has no shelf.
        filter = .everything
        filterButton.isOn = false
        // Its artifacts' names need not match what was searched for.
        if !query.isEmpty { setQuery("") } else { rebuild(settles: true) }
        if !items.isEmpty { table.scrollRowToVisible(0) }
    }

    func showAllArtifacts() {
        shelfThread = nil
        rebuild(settles: true)
    }

    /// "All ›": the grid in the list's place.
    func openArtifactGrid() {
        guard !showsGrid, !model.artifacts.isEmpty else { return }
        swapping(toward: 1) {
            showsGrid = true
            gridFilters = ArtifactGridFilters()
            shelfThread = nil
            refreshTabs()
            rebuild()
            if !items.isEmpty { table.scrollRowToVisible(0) }
        }
    }

    /// "← Threads".
    func closeArtifactGrid() {
        guard showsGrid else { return }
        swapping(toward: -1) {
            showsGrid = false
            refreshTabs()
            rebuild()
        }
    }

    private func gridItems(query: String) -> [Item] {
        let found = model.artifacts.matching(query, kind: gridFilters.kind, madeBy: gridFilters.madeBy)
        gridHeader.show(count: found.count, bytes: ArtifactLook.bytes(of: found.lazy.map(\.id)))
        gridFilterBar.show(gridFilters)
        guard !found.isEmpty else {
            return [!query.isEmpty && gridFilters.isEmpty ? .noMatch(query) : .noArtifact]
        }
        let columns = ArtifactGridRowView.columns
        return stride(from: 0, to: found.count, by: columns).map { .artifacts(Array(found[$0..<min($0 + columns, found.count)])) }
    }

    /// The grid's cards in view, in order (tests).
    var gridCards: [ArtifactCardView] {
        layoutSubtreeIfNeeded()
        return items.indices.flatMap { index -> [ArtifactCardView] in
            guard case .artifacts = items[index] else { return [] }
            return (table.view(atColumn: 0, row: index, makeIfNecessary: true) as? ArtifactGridRowView)?.cards ?? []
        }
    }

    func setGridFilters(_ filters: ArtifactGridFilters) {
        gridFilters = filters
        rebuild()
    }

    /// Clear under "No artifacts match these filters.".
    private func clearArtifactFilters() {
        gridFilters = ArtifactGridFilters()
        setQuery("")
    }

    /// What Return in the search field opens when an artifact comes first: the grid's, or the shelf's when no thread matches.
    private var firstArtifactMatch: UUID? {
        if showsGrid { return items.lazy.compactMap { if case .artifacts(let pair) = $0 { pair.first?.id } else { nil } }.first }
        guard shownRows.isEmpty, items.contains(where: { if case .shelf = $0 { true } else { false } }) else { return nil }
        return shelf.state.items.first?.id
    }

    /// Kind: All, then the kinds.
    func kindMenu() -> NSMenu {
        let menu = NSMenu()
        menu.addAction("All", "aere.menu.artifacts.kind.all") { [weak self] in self?.gridFilters.kind = nil; self?.rebuild(settles: true) }
            .state = gridFilters.kind == nil ? .on : .off
        for kind in ArtifactKind.allCases {
            menu.addAction(kind.label, "aere.menu.artifacts.kind.\(kind.rawValue)") { [weak self] in self?.gridFilters.kind = kind; self?.rebuild(settles: true) }
                .state = gridFilters.kind == kind ? .on : .off
        }
        return menu
    }

    /// Made by: Anyone, then who made something here.
    func makerMenu() -> NSMenu {
        let menu = NSMenu()
        menu.addAction("Anyone", "aere.menu.artifacts.madeBy.anyone") { [weak self] in self?.gridFilters.madeBy = nil; self?.rebuild(settles: true) }
            .state = gridFilters.madeBy == nil ? .on : .off
        for maker in model.artifacts.makers {
            menu.addAction(maker, "aere.menu.artifacts.madeBy.\(maker)") { [weak self] in self?.gridFilters.madeBy = maker; self?.rebuild(settles: true) }
                .state = gridFilters.madeBy == maker ? .on : .off
        }
        return menu
    }

    // MARK: Rows

    /// The ink ring's state for `row`'s question: played already (still), or to play now.
    fileprivate func ringState(for row: ProjectThreadsModel.Row) -> ProjectThreadsRowView.Ring {
        guard row.group == .needsYou else { return .none }
        // (Play-test 2026-12-16) A thread that stopped asks no question, but needs the person: the mark, with no motion.
        guard let question = row.question else { return .still }
        if ringsPlayed.contains(question) { return .still }
        ringsPlayed.insert(question)
        if reduceMotion() {
            stillRings += 1
            return .still
        }
        animatedRings += 1
        return .play
    }

    func numberOfRows(in tableView: NSTableView) -> Int { items.count }

    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        guard items.indices.contains(row) else { return 1 }
        let width = max(120, tableView.tableColumns.first?.width ?? Self.defaultWidth)
        switch items[row] {
        case .heading, .matches: return ProjectThreadsHeadingView.height
        case .more: return ProjectThreadsMoreView.height
        case .row(let thread): return ProjectThreadsRowView.height(for: thread, width: width)
        case .empty: return 150
        case .noMatch, .noArtifact, .noFiltered: return 96
        case .shelf: return ArtifactShelfView.height(for: shelf.state)
        case .artifacts: return ArtifactGridRowView.height(width: width)
        }
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard items.indices.contains(row) else { return nil }
        switch items[row] {
        case .heading(let group, let count, let isFolded):
            let view = tableView.makeView(withIdentifier: ProjectThreadsHeadingView.reuse, owner: nil) as? ProjectThreadsHeadingView
                ?? ProjectThreadsHeadingView()
            view.configure(group: group, count: count, folded: isFolded)
            view.onPress = { [weak self] in self?.toggle(group) }
            return view
        case .matches(let count):
            let view = tableView.makeView(withIdentifier: ProjectThreadsHeadingView.reuse, owner: nil) as? ProjectThreadsHeadingView
                ?? ProjectThreadsHeadingView()
            view.configureMatches(count)
            view.onPress = nil
            return view
        case .row(let thread):
            let view = tableView.makeView(withIdentifier: ProjectThreadsRowView.reuse, owner: nil) as? ProjectThreadsRowView
                ?? ProjectThreadsRowView()
            let index = items[..<row].reduce(0) { count, item in if case .row = item { count + 1 } else { count } }
            view.configure(thread, identifier: "aere.threads.row.\(index)", query: trimmedQuery, ring: ringState(for: thread))
            let id = thread.id
            view.onOpen = { [weak self] in self?.onOpen?(id) }
            view.menuProvider = { [weak self] in self?.rowMenu?(id) }
            keyboard.viewWasSet(view, to: .thread(id))
            view.onChip = { [weak self] chip in
                if case .artifacts = chip { self?.showArtifacts(of: thread) } else { self?.chipPressed(chip) }
            }
            view.pictureMenu = { [weak self] id, view in self?.artifactMenu?(id, view) }
            return view
        case .more(let group, let hidden):
            let view = tableView.makeView(withIdentifier: ProjectThreadsMoreView.reuse, owner: nil) as? ProjectThreadsMoreView
                ?? ProjectThreadsMoreView()
            view.configure(group, hidden: hidden)
            view.onPress = { [weak self] in self?.showAll(group) }
            return view
        case .empty:
            let view = ProjectThreadsEmptyView()
            view.onNewThread = { [weak self] in self?.openNewThreadCard() }
            return view
        case .noMatch(let text):
            let view = ProjectThreadsNoMatchView()
            view.show(text)
            view.onClear = { [weak self] in self?.clearSearch() }
            return view
        case .shelf:
            return ArtifactShelfHostView(shelf)
        case .artifacts(let pair):
            let view = tableView.makeView(withIdentifier: ArtifactGridRowView.reuse, owner: nil) as? ArtifactGridRowView ?? ArtifactGridRowView()
            view.configure(pair, query: trimmedQuery, onOpen: { [weak self] id in self?.onOpenArtifact?(id) },
                           menu: { [weak self] id, card in self?.artifactMenu?(id, card) })
            for (card, artifact) in zip(view.cards, pair) { keyboard.viewWasSet(card, to: .artifact(artifact.id)) }
            return view
        case .noArtifact:
            let view = ProjectThreadsNoMatchView()
            view.showLine("No artifacts match these filters.")
            view.onClear = { [weak self] in self?.clearArtifactFilters() }
            return view
        case .noFiltered:
            let view = ProjectThreadsNoMatchView()
            view.showLine("No threads match this filter.")
            view.onClear = { [weak self] in self?.setFilter(.everything) }
            return view
        }
    }

    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool { false }

    func tableViewColumnDidResize(_ notification: Notification) {
        table.noteHeightOfRows(withIndexesChanged: IndexSet(integersIn: 0..<items.count))
    }

    private func chipPressed(_ chip: ProjectThreadsRowView.Chip) {
        switch chip {
        case .pullRequest(let pr):
            if let url = pr.url {
                onOpenURL?(url)
            } else {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(pr.label, forType: .string)
                onNotice?("Copied \(pr.label)")
            }
        case .branch(let branch):
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(branch, forType: .string)
            onNotice?("Copied \(branch)")
        case .picture(let picture):
            onOpenArtifact?(picture.id)
        case .artifacts:
            break  // `showArtifacts(of:)`, with the row
        }
    }

    // MARK: Layout

    override func layout() {
        super.layout()
        let pad = Self.padding
        let left: CGFloat = isOverlay ? Self.overlayShadow : 0
        // The list's column: the whole panel, or a centred one while the panel fills the page.
        let columnWidth = isExpanded ? min(bounds.width - left, Self.expandedColumnWidth) : bounds.width - left
        let columnX = left + floor((bounds.width - left - columnWidth) / 2)
        let inner = columnWidth - 2 * pad
        resizeHandle.frame = NSRect(x: left - 3, y: 0, width: 7, height: bounds.height)
        resizeHandle.isHidden = isOverlay || isExpanded
        let mid = Self.tabRowHeight / 2
        threadsTab.frame = NSRect(x: left + pad, y: mid - 15, width: threadsTab.preferredWidth, height: 30)
        contextTab.frame = NSRect(x: threadsTab.frame.maxX + 18, y: mid - 15, width: contextTab.preferredWidth, height: 30)
        panelButton.frame = NSRect(x: bounds.width - 14 - 28, y: mid - 14, width: 28, height: 28)
        expandButton.frame = NSRect(x: panelButton.frame.minX - 8 - 28, y: mid - 14, width: 28, height: 28)
        newThreadButton.frame = NSRect(x: expandButton.frame.minX - 8 - 28, y: mid - 14, width: 28, height: 28)
        var y = Self.tabRowHeight + 12
        if showsGrid {
            gridHeader.frame = NSRect(x: columnX + pad, y: y - 4, width: inner, height: ArtifactGridHeaderView.height)
            y += ArtifactGridHeaderView.height + 2
        }
        let side = ProjectFilterButton.side
        let filterRoom: CGFloat = showsGrid ? 0 : side + 8 - 6  // its glyph lines up with the rows' right edge
        searchBox.frame = NSRect(x: columnX + pad, y: y, width: inner - filterRoom, height: ProjectSearchBox.height)
        filterButton.frame = NSRect(x: searchBox.frame.maxX + 8, y: searchBox.frame.midY - side / 2, width: side, height: side)
        y += ProjectSearchBox.height + (showsGrid ? 12 : 4)
        if showsGrid {
            gridFilterBar.frame = NSRect(x: columnX + pad, y: y, width: inner, height: ArtifactGridFilterBar.height)
            y += ArtifactGridFilterBar.height + 10
        }
        let oldWidth = scroll.frame.width
        scroll.frame = NSRect(x: columnX, y: y, width: columnWidth, height: max(0, bounds.height - y))
        if let column = table.tableColumns.first, column.width != scroll.contentSize.width { column.width = scroll.contentSize.width }
        if oldWidth != scroll.frame.width { table.noteHeightOfRows(withIndexesChanged: IndexSet(integersIn: 0..<items.count)) }
        // A thread: its bar across the panel, its chat under it (right of the panel's own rule).
        let edge: CGFloat = isExpanded ? 0 : left + 1
        threadBar.frame = NSRect(x: edge, y: Self.tabRowHeight, width: bounds.width - edge, height: ProjectThreadBar.height)
        if showsThread {
            threadView?.frame = NSRect(x: edge, y: threadBar.frame.maxY, width: bounds.width - edge,
                                       height: max(0, bounds.height - threadBar.frame.maxY))
        }
        context.frame = NSRect(x: columnX, y: Self.tabRowHeight, width: columnWidth, height: max(0, bounds.height - Self.tabRowHeight))
        if !newThreadCard.isHidden {
            newThreadCard.frame = NSRect(x: columnX + pad - 4, y: Self.tabRowHeight + 4, width: inner + 8, height: newThreadCard.preferredHeight)
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        let left: CGFloat = isOverlay ? Self.overlayShadow : 0
        if isOverlay {
            // The hard checker shadow on the overlay's left.
            ScribbleTexture.fillChecker(ctx, area: CGPath(rect: CGRect(x: 0, y: 0, width: left, height: bounds.height), transform: nil),
                                        color: AereTheme.Swatch.ink.cgColor(dark: dark), cell: AereTheme.checkerCell)
        }
        // Raised card paper, so the panel reads as one sheet beside the chat's paper.
        ctx.setFillColor(AereTheme.Swatch.card.cgColor(dark: dark))
        ctx.fill(CGRect(x: left, y: 0, width: bounds.width - left, height: bounds.height))
        // The rule between the chat and the panel, and the band's hairline.
        ctx.setStrokeColor((isOverlay ? AereTheme.Swatch.ink : AereTheme.Swatch.rule).cgColor(dark: dark))
        ctx.setLineWidth(isOverlay ? AereTheme.hairline : 1)
        if !isExpanded {
            ctx.move(to: CGPoint(x: left + 0.5, y: 0))
            ctx.addLine(to: CGPoint(x: left + 0.5, y: bounds.height))
            ctx.strokePath()
        }
        ctx.setStrokeColor(AereTheme.Swatch.rule.cgColor(dark: dark))
        ctx.setLineWidth(1)
        ctx.move(to: CGPoint(x: left, y: Self.tabRowHeight - 0.5))
        ctx.addLine(to: CGPoint(x: bounds.width, y: Self.tabRowHeight - 0.5))
        ctx.strokePath()
    }
}

private extension ProjectThreadsPanel.Item {
    var isNoMatch: Bool {
        switch self {
        case .noMatch, .noArtifact, .noFiltered: true
        default: false
        }
    }
}

/// The list: a plain `NSTableView` whose rows offer their own menus.
final class ProjectThreadsTableView: NSTableView {
    override func menu(for event: NSEvent) -> NSMenu? {
        let point = convert(event.locationInWindow, from: nil)
        let index = row(at: point)
        guard index >= 0, let view = self.view(atColumn: 0, row: index, makeIfNecessary: false) as? ProjectThreadsRowView else { return nil }
        return view.menuProvider?()
    }

    override var acceptsFirstResponder: Bool { false }
}

// MARK: - Tabs, search

/// "Threads" / "Context": the selected one in ink with the red underline.
final class ProjectPanelTabButton: FlippedDrawnView {
    private let label = NSTextField(labelWithString: "")
    var onPress: (() -> Void)?
    var isSelected = false {
        didSet {
            label.font = AereTheme.nsBodyFont(size: 15, weight: isSelected ? .semibold : .regular)
            label.textColor = (isSelected ? AereTheme.Swatch.ink : AereTheme.Swatch.inkSecondary).nsColor
            setAccessibilityValue(isSelected ? "selected" : "")
            setAccessibilitySelected(isSelected)
            needsDisplay = true
        }
    }

    init(title: String, identifier: String) {
        super.init(frame: .zero)
        ScribbleLabels.identify(self, identifier, label: title)
        setAccessibilityElement(true)
        setAccessibilityRole(.radioButton)
        label.stringValue = title
        label.font = AereTheme.nsBodyFont(size: 15)
        label.textColor = AereTheme.Swatch.inkSecondary.nsColor
        label.setAccessibilityElement(false)
        addSubview(label)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    var title: String { label.stringValue }

    var preferredWidth: CGFloat {
        ceil(NSAttributedString(string: label.stringValue, attributes: [.font: AereTheme.nsBodyFont(size: 15, weight: .semibold)]).size().width) + 4
    }

    override func hitTest(_ point: NSPoint) -> NSView? { !isHidden && frame.contains(point) ? self : nil }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func accessibilityPerformPress() -> Bool { onPress?(); return true }
    override func mouseDown(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) { if bounds.contains(convert(event.locationInWindow, from: nil)) { onPress?() } }
    /// (Tests) Presses it.
    func performClick(_ sender: Any?) { onPress?() }

    override func layout() {
        super.layout()
        let h = ceil(label.fittingSize.height)
        label.frame = NSRect(x: 0, y: (bounds.height - h) / 2 - 1, width: bounds.width + 4, height: h)
    }

    /// The underline is writing itself: `draw` leaves it out.
    private var isWriting = false { didSet { if isWriting != oldValue { needsDisplay = true } } }

    override func draw(_ dirtyRect: NSRect) {
        guard isSelected, !isWriting, let ctx = NSGraphicsContext.current?.cgContext else { return }
        ScribbleCardPainter.drawUnderline(ctx, under: label.frame.offsetBy(dx: 0, dy: 2), textWidth: bounds.width - 8,
                                          seed: AereTheme.seed(for: label.stringValue), dark: AereTheme.Swatch.isDark(effectiveAppearance))
    }

    /// The red line writes itself under the tab just picked, while `run` goes on.
    func writeUnderline(with run: InkSettle) {
        guard !run.reduced else { return }
        layoutSubtreeIfNeeded()
        wantsLayer = true
        let ink = ScribbleCardPainter.underlineLayer(under: label.frame.offsetBy(dx: 0, dy: 2), textWidth: bounds.width - 8,
                                                     seed: AereTheme.seed(for: label.stringValue), dark: AereTheme.Swatch.isDark(effectiveAppearance))
        layer?.addSublayer(ink)
        ink.add(ToastMotion.basic("strokeEnd", from: 0, to: 1, duration: InkSettle.T.underline, timing: ToastMotion.easeOut), forKey: "aere.settle.ink")
        isWriting = true
        run.then { [weak self] in
            ink.removeFromSuperlayer()
            self?.isWriting = false
        }
    }
}

/// (Roomier project page) What the list is narrowed to: a press opens the menu; it stays marked while a filter is on.
final class ProjectFilterButton: FlippedDrawnView {
    static let side: CGFloat = 34
    var onPress: ((NSView) -> Void)?
    var isOn = false {
        didSet {
            guard isOn != oldValue else { return }
            setAccessibilityValue(isOn ? "on" : "")
            needsDisplay = true
        }
    }
    private var hovering = false { didSet { if hovering != oldValue { needsDisplay = true } } }

    init(identifier: String = "aere.threads.filter", label: String = "Filter threads") {
        super.init(frame: .zero)
        ScribbleLabels.identify(self, identifier, label: label)
        setAccessibilityElement(true)
        setAccessibilityRole(.popUpButton)
        toolTip = label
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func accessibilityPerformPress() -> Bool { onPress?(self); return true }
    override func mouseDown(with event: NSEvent) { onPress?(self) }
    /// (Tests) Presses it.
    func performClick(_ sender: Any?) { onPress?(self) }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self))
    }

    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) { hovering = false }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        if isOn || hovering {
            ctx.addPath(CGPath(roundedRect: bounds, cornerWidth: 10, cornerHeight: 10, transform: nil))
            ctx.setFillColor((isOn ? AereTheme.Swatch.field : AereTheme.Swatch.hover).cgColor(dark: dark))
            ctx.fillPath()
        }
        // Three lines, each shorter than the one above.
        for (index, half) in [CGFloat(7), 4.5, 2].enumerated() {
            let y = bounds.midY + CGFloat(index - 1) * 4.5
            ctx.move(to: CGPoint(x: bounds.midX - half, y: y))
            ctx.addLine(to: CGPoint(x: bounds.midX + half, y: y + 0.3))
        }
        ctx.setStrokeColor((isOn ? AereTheme.Swatch.accent : AereTheme.Swatch.inkSecondary).cgColor(dark: dark))
        ctx.setLineWidth(1.6)
        ctx.setLineCap(.round)
        ctx.strokePath()
    }
}

/// The search field: a magnifier, the text, then ⌥⌘F (empty) or a clear button.
final class ProjectSearchBox: FlippedDrawnView {
    static let height: CGFloat = 38
    let field = NSTextField(string: "")
    let clearButton = ScribbleIconButton(glyph: .close, identifier: "aere.threads.search.clear", label: "Clear search")
    private let hint = ScribbleLabels.body("⌥⌘F", size: 12.5)
    var onClear: (() -> Void)?
    static let placeholder = "Search threads and artifacts"

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        ScribbleLabels.makePlain(field, font: AereTheme.nsBodyFont(size: 14.5), multiline: false, placeholder: Self.placeholder)
        ScribbleLabels.identify(field, "aere.threads.search", label: Self.placeholder)
        clearButton.target = self
        clearButton.action = #selector(clearPressed)
        clearButton.lineWidth = 1.3
        hint.alignment = .right
        hint.setAccessibilityElement(false)
        [field, clearButton, hint].forEach(addSubview)
        refreshHint()
        refresh()
        // (Review L3) The hint shows the shortcut as it is bound now (people can rebind it).
        NotificationCenter.default.addObserver(self, selector: #selector(bindingsChanged), name: ShortcutBindings.didChangeNotification,
                                               object: nil)
    }

    @objc private func bindingsChanged() { refreshHint() }

    /// "⌥⌘F" (the first key bound to Search Threads; nothing when it has none).
    func refreshHint() {
        let combo = AereSettings.shared.shortcuts.combos(for: .searchThreads).first
        hint.stringValue = combo?.display ?? ""
        needsLayout = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func refresh() {
        let empty = field.stringValue.isEmpty
        clearButton.isHidden = empty
        hint.isHidden = !empty || hint.stringValue.isEmpty
    }

    @objc private func clearPressed() { onClear?() }

    override func mouseDown(with event: NSEvent) { window?.makeFirstResponder(field) }

    override func layout() {
        super.layout()
        let h = ceil(field.fittingSize.height)
        field.frame = NSRect(x: 38, y: (bounds.height - h) / 2, width: bounds.width - 38 - 54, height: h)
        clearButton.frame = NSRect(x: bounds.width - 32, y: (bounds.height - 22) / 2, width: 22, height: 22)
        let hintWidth = min(90, ceil(hint.attributedStringValue.size().width) + 4)
        hint.frame = NSRect(x: bounds.width - 12 - hintWidth, y: (bounds.height - 16) / 2, width: hintWidth, height: 16)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        let focused = field.currentEditor() != nil
        // A soft field; the hand-drawn outline only while it is typed in.
        ctx.addPath(CGPath(roundedRect: bounds, cornerWidth: 11, cornerHeight: 11, transform: nil))
        ctx.setFillColor(AereTheme.Swatch.field.cgColor(dark: dark))
        ctx.fillPath()
        if focused {
            ctx.addPath(ScribblePen.roughRoundedRect(bounds.insetBy(dx: 1, dy: 1), radius: 10, seed: 41, wobble: 0.4, outline: true).cgPath)
            ctx.setStrokeColor(AereTheme.Swatch.ink.cgColor(dark: dark))
            ctx.setLineWidth(1.6)
            ctx.strokePath()
        }
        ctx.addPath(ScribbleGlyph.magnifier.path(in: CGRect(x: 13, y: bounds.midY - 8, width: 16, height: 16), seed: 3))
        ctx.setStrokeColor(AereTheme.Swatch.inkSecondary.cgColor(dark: dark))
        ctx.setLineWidth(1.4)
        ctx.setLineCap(.round)
        ctx.strokePath()
    }
}

/// Drags the panel's left edge (320–600 pt).
final class ProjectPanelResizeHandle: NSView {
    var onDrag: ((CGFloat) -> Void)?
    var onEnd: (() -> Void)?
    private var last: CGFloat?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setAccessibilityElement(false)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var mouseDownCanMoveWindow: Bool { false }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .resizeLeftRight) }
    override func mouseDown(with event: NSEvent) { last = event.locationInWindow.x }
    override func mouseDragged(with event: NSEvent) {
        guard let last else { return }
        let x = event.locationInWindow.x
        onDrag?(x - last)
        self.last = x
    }
    override func mouseUp(with event: NSEvent) {
        last = nil
        onEnd?()
    }
}

// MARK: - List rows

/// A group's heading ("Needs you · 1 ⌄", red for Needs you; a click folds it), or the search's "Threads · 3 matches".
final class ProjectThreadsHeadingView: FlippedDrawnView {
    static let reuse = NSUserInterfaceItemIdentifier("aere.threads.heading")
    private let label = NSTextField(labelWithString: "")
    var onPress: (() -> Void)?
    private(set) var group: ProjectThreadsModel.Group?
    private(set) var isFolded = false
    private(set) var count = 0

    init() {
        super.init(frame: .zero)
        identifier = Self.reuse
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        label.setAccessibilityElement(false)
        addSubview(label)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func configure(group: ProjectThreadsModel.Group, count: Int, folded: Bool) {
        self.group = group
        self.count = count
        isFolded = folded
        setAccessibilityIdentifier("aere.threads.group.\(group.key)")
        setAccessibilityLabel(group.name)
        setAccessibilityValue(String(count))
        setAccessibilityExpanded(!folded)
        setAccessibilityHelp(folded ? "Folded. Press to show." : "Press to fold.")
        label.attributedStringValue = Self.styled("\(group.name) · \(count)", red: group == .needsYou)
        needsLayout = true
        needsDisplay = true
    }

    func configureMatches(_ count: Int) {
        group = nil
        self.count = count
        isFolded = false
        setAccessibilityIdentifier("aere.threads.matches")
        setAccessibilityLabel("Threads")
        setAccessibilityValue(String(count))
        setAccessibilityHelp(nil)
        label.attributedStringValue = Self.styled("Threads · \(count) \(count == 1 ? "match" : "matches")", red: false)
        needsLayout = true
        needsDisplay = true
    }

    /// 16 over it, 28 for the words, 6 under it.
    static let height: CGFloat = 50

    /// The panel's headings, the shelf's too: quiet, in the words' own case.
    static func styled(_ text: String, red: Bool) -> NSAttributedString {
        NSAttributedString(string: text, attributes: [
            .font: AereTheme.nsBodyFont(size: 14, weight: red ? .semibold : .regular),
            .foregroundColor: (red ? AereTheme.Swatch.accent : AereTheme.Swatch.inkSecondary).nsColor,
        ])
    }

    var text: String { label.stringValue }

    /// (Tests) Presses it.
    func performClick(_ sender: Any?) { onPress?() }

    override func accessibilityPerformPress() -> Bool { onPress?(); return true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) { if bounds.contains(convert(event.locationInWindow, from: nil)) { onPress?() } }

    override func layout() {
        super.layout()
        label.frame = NSRect(x: Self.textX, y: 21, width: min(bounds.width - 46, ceil(label.attributedStringValue.size().width) + 6), height: 18)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let group, let ctx = NSGraphicsContext.current?.cgContext else { return }
        Self.drawChevron(ctx, after: label.frame, folded: isFolded, swatch: group == .needsYou ? .accent : .inkSecondary,
                         dark: AereTheme.Swatch.isDark(effectiveAppearance))
    }

    /// The words' ink starts at the panel's padding (a label draws 2 pt in).
    static let textX: CGFloat = ProjectThreadsPanel.padding - 2

    /// ⌄ (or › folded) right after a heading's words.
    static func drawChevron(_ ctx: CGContext, after text: NSRect, folded: Bool, swatch: AereTheme.Swatch, dark: Bool) {
        let cx = text.maxX + 8, cy = text.midY + 0.5
        if folded {
            ctx.move(to: CGPoint(x: cx - 2, y: cy - 4)); ctx.addLine(to: CGPoint(x: cx + 2, y: cy)); ctx.addLine(to: CGPoint(x: cx - 2, y: cy + 4))
        } else {
            ctx.move(to: CGPoint(x: cx - 4, y: cy - 2)); ctx.addLine(to: CGPoint(x: cx, y: cy + 2)); ctx.addLine(to: CGPoint(x: cx + 4, y: cy - 2))
        }
        ctx.setStrokeColor(swatch.cgColor(dark: dark))
        ctx.setLineWidth(1.5)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        ctx.strokePath()
    }
}

/// (Roomier project page) "Show more · 7" under a long group.
final class ProjectThreadsMoreView: FlippedDrawnView {
    static let reuse = NSUserInterfaceItemIdentifier("aere.threads.more")
    static let height: CGFloat = 40
    private let label = NSTextField(labelWithString: "")
    var onPress: (() -> Void)?
    private var hovering = false { didSet { if hovering != oldValue { needsDisplay = true } } }

    init() {
        super.init(frame: .zero)
        identifier = Self.reuse
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        label.setAccessibilityElement(false)
        addSubview(label)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func configure(_ group: ProjectThreadsModel.Group, hidden: Int) {
        setAccessibilityIdentifier("aere.threads.more.\(group.key)")
        setAccessibilityLabel("Show \(hidden) more \(group.name.lowercased())")
        let text = NSMutableAttributedString(string: "Show more ", attributes: [
            .font: AereTheme.nsBodyFont(size: 14, weight: .medium), .foregroundColor: AereTheme.Swatch.ink.nsColor])
        text.append(NSAttributedString(string: "· \(hidden)", attributes: [
            .font: AereTheme.nsBodyFont(size: 14), .foregroundColor: AereTheme.Swatch.inkSecondary.nsColor]))
        label.attributedStringValue = text
        hovering = false
        needsLayout = true
        needsDisplay = true
    }

    private var pill: NSRect {
        let width = ceil(label.attributedStringValue.size().width) + 4 + 28
        return NSRect(x: (bounds.width - width) / 2, y: 4, width: width, height: 32)
    }

    /// (Tests) Presses it.
    func performClick(_ sender: Any?) { onPress?() }
    override func accessibilityPerformPress() -> Bool { onPress?(); return true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { !isHidden && pill.contains(convert(point, from: superview)) ? self : nil }
    override func mouseDown(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) { if pill.contains(convert(event.locationInWindow, from: nil)) { onPress?() } }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: pill, options: [.mouseEnteredAndExited, .activeInActiveApp], owner: self))
    }

    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) { hovering = false }

    override func layout() {
        super.layout()
        label.frame = NSRect(x: pill.minX + 14, y: pill.midY - 9, width: pill.width - 28, height: 18)
        updateTrackingAreas()
    }

    override func draw(_ dirtyRect: NSRect) {
        guard hovering, let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.addPath(CGPath(roundedRect: pill, cornerWidth: 9, cornerHeight: 9, transform: nil))
        ctx.setFillColor(AereTheme.Swatch.hover.cgColor(dark: AereTheme.Swatch.isDark(effectiveAppearance)))
        ctx.fillPath()
    }
}

/// No threads yet: a quiet line and New thread.
final class ProjectThreadsEmptyView: FlippedDrawnView {
    static let line = "Threads the coordinator starts show up here."
    private let text = ScribbleLabels.body(line, size: 13)
    let button = ScribbleNSButton.make("New thread", identifier: "aere.threads.empty.newThread", target: nil, action: nil)
    var onNewThread: (() -> Void)?

    init() {
        super.init(frame: .zero)
        ScribbleLabels.identify(self, "aere.threads.empty", label: Self.line)
        setAccessibilityElement(false)
        text.alignment = .center
        text.lineBreakMode = .byWordWrapping
        text.maximumNumberOfLines = 3
        text.cell?.wraps = true
        ScribbleLabels.identify(text, "aere.threads.empty.line", label: Self.line)
        button.target = self
        button.action = #selector(pressed)
        [text, button].forEach(addSubview)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    var line: String { text.stringValue }

    @objc private func pressed() { onNewThread?() }

    override func layout() {
        super.layout()
        text.frame = NSRect(x: 24, y: 52, width: bounds.width - 48, height: 36)
        let size = button.intrinsicContentSize
        button.frame = NSRect(x: (bounds.width - size.width) / 2, y: 96, width: size.width, height: size.height)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        // The ink trail, drawn big and still.
        ctx.addPath(ProjectThreadsRowView.trailPath(in: CGRect(x: bounds.midX - 28, y: 20, width: 56, height: 24)))
        ctx.setStrokeColor(AereTheme.Swatch.inkSecondary.cgColor(dark: dark))
        ctx.setLineWidth(1.8)
        ctx.setLineCap(.round)
        ctx.strokePath()
    }
}

/// "Nothing matches “foo”." and Clear.
final class ProjectThreadsNoMatchView: FlippedView {
    private let text = ScribbleLabels.body("", size: 13)
    let clear = ScribbleNSButton.make("Clear", identifier: "aere.threads.noMatch.clear", target: nil, action: nil)
    var onClear: (() -> Void)?

    init() {
        super.init(frame: .zero)
        text.alignment = .center
        text.lineBreakMode = .byTruncatingMiddle
        ScribbleLabels.identify(text, "aere.threads.noMatch", label: "No match")
        clear.target = self
        clear.action = #selector(pressed)
        [text, clear].forEach(addSubview)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    var line: String { text.stringValue }

    func show(_ query: String) {
        text.stringValue = "Nothing matches “\(query)”."
        text.setAccessibilityValue(text.stringValue)
    }

    /// (PR C) A line of its own (the artifact grid's filters).
    func showLine(_ line: String) {
        text.stringValue = line
        text.setAccessibilityValue(line)
    }

    @objc private func pressed() { onClear?() }

    override func layout() {
        super.layout()
        text.frame = NSRect(x: 14, y: 20, width: bounds.width - 28, height: 18)
        let size = clear.intrinsicContentSize
        clear.frame = NSRect(x: (bounds.width - size.width) / 2, y: 48, width: size.width, height: size.height)
    }
}

/// One thread of the list (reused as the list scrolls). See the file's header for what it shows.
final class ProjectThreadsRowView: FlippedDrawnView, NSDraggingSource {
    static let reuse = NSUserInterfaceItemIdentifier("aere.threads.row")
    enum Ring { case none, still, play }
    enum Chip: Equatable {
        case pullRequest(ProjectThreadsModel.PullRequest)
        case branch(String)
        /// (PR C) "▤ 2": the artifacts it made.
        case artifacts(Int)
        /// (Roomier project page) An artifact's small picture; a press opens it.
        case picture(ProjectThreadsModel.Picture)
        var label: String {
            switch self {
            case .artifacts(let count): count == 1 ? "1 artifact" : "\(count) artifacts"
            case .picture(let picture): picture.title
            case .pullRequest(let pr): pr.label
            case .branch(let branch): branch
            }
        }
    }

    private(set) var row = ProjectThreadsModel.Row(id: .live(UUID()), kind: .claude, threadID: nil, name: "", agentName: "", line: "",
                                                  since: nil, group: .idle, question: nil, isSelected: false)
    var onOpen: (() -> Void)?
    var menuProvider: (() -> NSMenu?)?
    var onChip: ((Chip) -> Void)?
    /// A picture's right-click menu (the artifact's own).
    var pictureMenu: ((UUID, NSView) -> NSMenu?)?
    private let titleLabel = NSTextField(labelWithString: "")
    private let logo = AgentBrandLogoView(logo: nil, size: 14)
    private let lineLabel = NSTextField(wrappingLabelWithString: "")
    private let timeLabel = ScribbleLabels.body("", size: 13)
    private(set) var chipButtons: [ProjectThreadChipButton] = []
    private let glyph = CAShapeLayer()
    /// The check on a resolved thread's filled circle.
    private let check = CAShapeLayer()
    /// The working glyph: a small endless ink trail (no pen).
    private let feed = InkFeedLayer()
    private let ring = CAShapeLayer()
    private let stamp = CATextLayer()
    private(set) var ringShown = false
    private var hovering = false { didSet { if hovering != oldValue { needsDisplay = true } } }
    private(set) var query = ""
    private var dragStart: NSPoint?

    /// The row's box stands `inset` from the panel's edges; what it says starts `pad` from them.
    static let inset: CGFloat = 8
    static let pad: CGFloat = 20
    static let glyphSide: CGFloat = 18
    /// (A label draws its words 2 pt in, so their ink is at 52.)
    static let textX: CGFloat = 20 + 18 + 12
    static let lineFont = AereTheme.nsBodyFont(size: 14)
    static let titleFont = AereTheme.nsBodyFont(size: 15, weight: .semibold)
    /// A resolved thread's title is lighter.
    static let quietTitleFont = AereTheme.nsBodyFont(size: 15, weight: .medium)
    /// The box's own top and bottom, a line under the row, the pictures, and what is between them.
    private static let top: CGFloat = 11, bottom: CGFloat = 13, titleHeight: CGFloat = 22
    static let leafHeight: CGFloat = 20, leafGap: CGFloat = 9
    static let pictureSize = NSSize(width: 128, height: 84)
    static let pictureGap: CGFloat = 10
    /// A red row stands off the next one.
    private static let redGap: CGFloat = 4
    private static let lineParagraph: NSParagraphStyle = {
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byWordWrapping
        style.minimumLineHeight = 20
        style.maximumLineHeight = 20
        return style
    }()
    private static let titleParagraph: NSParagraphStyle = {
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        return style
    }()
    static let lineHeight: CGFloat = 20

    init() {
        super.init(frame: .zero)
        identifier = Self.reuse
        wantsLayer = true
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.maximumNumberOfLines = 1
        titleLabel.setAccessibilityElement(false)
        lineLabel.font = Self.lineFont
        lineLabel.maximumNumberOfLines = 2
        lineLabel.lineBreakMode = .byWordWrapping
        lineLabel.cell?.truncatesLastVisibleLine = true
        lineLabel.setAccessibilityElement(false)
        // (2026-12-16) The preview is part of the row: a click on it opens the thread (a wrapping label is selectable
        // text by default, which took the click).
        lineLabel.isSelectable = false
        titleLabel.isSelectable = false
        timeLabel.alignment = .right
        timeLabel.setAccessibilityElement(false)
        logo.setAccessibilityElement(false)
        [titleLabel, logo, lineLabel, timeLabel].forEach(addSubview)
        for layer in [glyph, check, ring] {
            layer.fillColor = nil
            layer.lineCap = .round
            layer.lineJoin = .round
        }
        ring.lineWidth = 2
        ring.strokeEnd = 0
        stamp.string = "!"
        stamp.alignmentMode = .center
        stamp.fontSize = 14
        stamp.font = AereTheme.nsBodyFont(size: 14, weight: .heavy)
        stamp.contentsScale = 2
        stamp.opacity = 0
        stamp.cornerRadius = 8
        feed.showsPen = false
        feed.isHidden = true
        layer?.addSublayer(glyph)
        layer?.addSublayer(check)
        layer?.addSublayer(feed)
        layer?.addSublayer(ring)
        layer?.addSublayer(stamp)
    }

    convenience init(row: ProjectThreadsModel.Row, identifier: String) {
        self.init()
        configure(row, identifier: identifier, query: "", ring: .none)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    // MARK: Content

    func configure(_ row: ProjectThreadsModel.Row, identifier: String, query: String, ring ringState: Ring) {
        self.row = row
        self.query = query
        setAccessibilityIdentifier(identifier)
        setAccessibilityLabel(row.spoken)
        setAccessibilityValue(row.group.key)
        setAccessibilityHelp(row.line)
        toolTip = row.line.isEmpty ? row.title : row.title + "\n" + row.line
        let red = row.group == .needsYou
        let title = NSMutableAttributedString(attributedString: Self.highlighted(
            Self.shownTitle(of: row, query: query), query: query, font: row.group == .resolved ? Self.quietTitleFont : Self.titleFont, color: .ink))
        // Styled text ignores the label's own line break mode: without this the title wrapped, so a long word was
        // dropped whole and nothing said the title went on.
        title.addAttribute(.paragraphStyle, value: Self.titleParagraph, range: NSRange(location: 0, length: title.length))
        titleLabel.attributedStringValue = title
        let line = NSMutableAttributedString(attributedString: Self.highlighted(row.line, query: query, font: Self.lineFont,
                                                                                color: red ? .accent : .inkSecondary))
        line.addAttribute(.paragraphStyle, value: Self.lineParagraph, range: NSRange(location: 0, length: line.length))
        lineLabel.attributedStringValue = line
        logo.logo = AgentBrandLogo.forAgent(row.kind.rawValue)
        timeLabel.stringValue = row.since.map { AgentsSideRowView.ago($0) } ?? ""
        chipButtons.forEach { $0.removeFromSuperview() }
        chipButtons = Self.chips(of: row).map { chip in
            let button = ProjectThreadChipButton(chip: chip)
            button.onPress = { [weak self] in self?.onChip?(chip) }
            button.menuProvider = { [weak self, weak button] in
                guard let self, let button else { return nil }
                if case .picture(let picture) = chip { return self.pictureMenu?(picture.id, button) }
                return self.menuProvider?()
            }
            addSubview(button)
            return button
        }
        ring.removeAllAnimations()
        stamp.removeAllAnimations()
        glyph.removeAllAnimations()  // (the working feed keeps running across updates: a restart would show)
        ringShown = false
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        ring.strokeEnd = 0
        stamp.opacity = 0
        CATransaction.commit()
        needsLayout = true
        needsDisplay = true
        styleGlyph()
        switch ringState {
        case .none: break
        case .still: showRing(still: true)
        case .play: playRing()
        }
    }

    /// The row's title (tests).
    var titleText: String { titleLabel.stringValue }
    /// The title's and the time's frames, and how the title ends when it's too long (tests).
    var titleFrame: NSRect { titleLabel.frame }
    var lineFrame: NSRect { lineLabel.frame }
    var timeFrame: NSRect { timeLabel.frame }
    var titleLineBreakMode: NSLineBreakMode? {
        let text = titleLabel.attributedStringValue
        guard text.length > 0 else { return nil }
        return (text.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle)?.lineBreakMode
    }
    /// The ranges of the title underlined as matches (tests).
    var highlightedTitleRanges: [NSRange] {
        var found: [NSRange] = []
        let text = titleLabel.attributedStringValue
        text.enumerateAttribute(.underlineStyle, in: NSRange(location: 0, length: text.length)) { value, range, _ in
            if value != nil { found.append(range) }
        }
        return found
    }

    /// What can hang under a row: a line each for its PRs, its branch and its artifacts, then their pictures side by side.
    static func chips(of row: ProjectThreadsModel.Row) -> [Chip] {
        row.pullRequests.map(Chip.pullRequest) + (row.branch.map { [.branch($0)] } ?? [])
            + (row.artifacts > 0 ? [.artifacts(row.artifacts)] : []) + row.pictures.map(Chip.picture)
    }

    /// Those a row of `width` shows: as many pictures as fit, and "3 artifacts" unless the pictures show them all.
    static func chips(of row: ProjectThreadsModel.Row, width: CGFloat) -> [Chip] {
        let room = width - pad - (textX + 2) + 2
        let fit = max(1, Int((room + pictureGap) / (pictureSize.width + pictureGap)))
        let pictures = row.pictures.prefix(fit).map(Chip.picture)
        return Self.chips(of: row).filter { chip in
            switch chip {
            case .pullRequest, .branch: true
            case .artifacts(let count): count > pictures.count
            case .picture: pictures.contains(chip)
            }
        }
    }

    /// (Roomier project page) The name alone; with its id while the search looks for it ("t3").
    static func shownTitle(of row: ProjectThreadsModel.Row, query: String) -> String {
        guard let id = row.threadID, ProjectThreadsSearch.words(query).contains(id) else { return row.name }
        return row.title
    }

    static func highlighted(_ text: String, query: String, font: NSFont, color: AereTheme.Swatch) -> NSAttributedString {
        let out = NSMutableAttributedString(string: text, attributes: [.font: font, .foregroundColor: color.nsColor])
        guard !query.isEmpty else { return out }
        for range in ProjectThreadsSearch.highlights(of: query, in: text) {
            out.addAttributes([.underlineStyle: NSUnderlineStyle.thick.rawValue, .underlineColor: AereTheme.Swatch.accent.nsColor],
                              range: NSRange(range, in: text))
        }
        return out
    }

    /// How many lines the status takes at `width` (0–2).
    static func statusLines(_ line: String, width: CGFloat) -> Int {
        guard !line.isEmpty else { return 0 }
        let textWidth = max(60, lineWidth(width) - 4)
        let measured = (line as NSString).boundingRect(with: NSSize(width: textWidth, height: 1000), options: [.usesLineFragmentOrigin],
                                                       attributes: [.font: lineFont, .paragraphStyle: lineParagraph]).height
        return measured > lineHeight * 1.5 ? 2 : 1
    }

    /// The status line's room: it ends a little before the row does, except in a narrow panel.
    private static func lineWidth(_ width: CGFloat) -> CGFloat { width - textX - pad - (width < 400 ? 0 : 20) }

    /// The row's height at `width`: title, one or two status lines, and what hangs under them.
    static func height(for row: ProjectThreadsModel.Row, width: CGFloat) -> CGFloat {
        var h: CGFloat = top + titleHeight + 1 + CGFloat(statusLines(row.line, width: width)) * lineHeight
        let chips = Self.chips(of: row, width: width)
        let lines = chips.filter { !$0.isPicture }.count
        h += CGFloat(lines) * (leafGap + leafHeight)
        if lines < chips.count { h += leafGap + pictureSize.height }
        return ceil(h + bottom) + (row.group == .needsYou ? redGap : 0)
    }

    // MARK: Glyphs

    /// The ink trail: a small wavy line.
    static func trailPath(in rect: CGRect) -> CGPath {
        let path = CGMutablePath()
        let steps = 24
        for i in 0...steps {
            let t = CGFloat(i) / CGFloat(steps)
            let x = rect.minX + t * rect.width
            let y = rect.midY + sin(t * .pi * 2.4 - 0.4) * rect.height * 0.38
            if i == 0 { path.move(to: CGPoint(x: x, y: y)) } else { path.addLine(to: CGPoint(x: x, y: y)) }
        }
        return path
    }

    var glyphRect: CGRect { CGRect(x: Self.pad, y: Self.top + 2, width: Self.glyphSide, height: Self.glyphSide) }

    private static func tick(in box: CGRect) -> CGPath {
        let tick = CGMutablePath()
        tick.addLines(between: [CGPoint(x: box.midX - 3.5, y: box.midY + 0.2), CGPoint(x: box.midX - 1.1, y: box.midY + 2.8),
                                CGPoint(x: box.midX + 3.5, y: box.midY - 2.6)])
        return tick
    }

    private func styleGlyph() {
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        glyph.lineDashPattern = nil
        glyph.fillColor = nil
        glyph.strokeEnd = 1
        glyph.lineWidth = 1.6
        glyph.strokeColor = AereTheme.Swatch.ink.cgColor(dark: dark)
        let box = glyphRect
        check.path = nil
        switch row.group {
        case .working, .needsYou:
            glyph.path = nil
        case .review:
            // (Roomier project page) A green ring with a check: done, and yours to look at.
            glyph.path = CGPath(ellipseIn: box.insetBy(dx: 1.8, dy: 1.8), transform: nil)
            glyph.strokeColor = AereTheme.Swatch.review.cgColor(dark: dark)
            glyph.lineWidth = 1.8
            check.path = Self.tick(in: box)
            check.strokeColor = glyph.strokeColor
            check.lineWidth = 1.8
        case .idle:
            glyph.path = CGPath(ellipseIn: box.insetBy(dx: 2, dy: 2), transform: nil)
            glyph.lineDashPattern = [1.6, 3]
            glyph.strokeColor = AereTheme.Swatch.inkSecondary.cgColor(dark: dark)
            glyph.lineWidth = 1.6
        case .resolved:
            glyph.path = CGPath(ellipseIn: box.insetBy(dx: 1, dy: 1), transform: nil)
            glyph.fillColor = AereTheme.Swatch.inkSecondary.cgColor(dark: dark)
            glyph.strokeColor = nil
            check.path = Self.tick(in: box)
            check.strokeColor = AereTheme.Swatch.card.cgColor(dark: dark)
            check.lineWidth = 1.7
        }
        feed.isHidden = row.group != .working
        if row.group == .working {
            feed.frame = box
            feed.configure(geometry: .init(penX: box.width - 1, midY: box.height / 2, amplitude: 3.6, wavelength: 9,
                                           lineWidth: 1.8, fadeLeft: 4, fadeRight: 3),
                           ink: AereTheme.Swatch.ink.cgColor(dark: dark), penColor: nil)
        }
        CATransaction.commit()
        // The trail slides along endlessly (still under Reduce Motion).
        if row.group == .working, !AereTheme.reduceMotion { feed.start() } else { feed.stop() }
    }

    private func styleRing() {
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        let box = glyphRect.insetBy(dx: 0.5, dy: 0.5)
        ring.path = ScribblePen.roughRoundedRect(box, radius: box.width / 2, seed: AereTheme.seed(for: row.title), wobble: 0.5, outline: true).cgPath
        ring.strokeColor = AereTheme.Swatch.accent.cgColor(dark: dark)
        stamp.foregroundColor = AereTheme.Swatch.onInk.cgColor(dark: dark)
        stamp.backgroundColor = AereTheme.Swatch.accent.cgColor(dark: dark)
        stamp.frame = box.insetBy(dx: 0.5, dy: 0.5)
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

    /// The ring draws itself (~0.8 s), then the "!" stamp presses in. Once per question; it stays.
    func playRing() {
        showRing(still: false)
        let draw = CABasicAnimation(keyPath: "strokeEnd")
        draw.fromValue = 0
        draw.toValue = 1
        draw.duration = 0.8
        draw.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        ring.add(draw, forKey: "draw")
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
        styleGlyph()
        if ringShown { showRing(still: true) }
    }

    // MARK: Input

    override func accessibilityPerformPress() -> Bool { onOpen?(); return true }
    override func accessibilityPerformShowMenu() -> Bool {
        guard let menu = menuProvider?() else { return false }
        menu.popUp(positioning: nil, at: NSPoint(x: 20, y: 20), in: self)
        return true
    }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    /// (2026-12-16) The whole row is one button (title, preview, time): only its chips take their own clicks.
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let hit = super.hitTest(point) else { return nil }
        return chipButtons.first(where: { hit === $0 || hit.isDescendant(of: $0) }) ?? self
    }
    override func mouseDown(with event: NSEvent) { dragStart = convert(event.locationInWindow, from: nil) }
    override func mouseUp(with event: NSEvent) {
        defer { dragStart = nil }
        guard dragStart != nil, bounds.contains(convert(event.locationInWindow, from: nil)) else { return }
        onOpen?()
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start = dragStart, let id = row.threadID else { return }
        let point = convert(event.locationInWindow, from: nil)
        guard hypot(point.x - start.x, point.y - start.y) > 4 else { return }
        dragStart = nil
        // Dropped on the composer, the row inserts its id ("t3").
        let item = NSDraggingItem(pasteboardWriter: id as NSString)
        let title = row.title
        let size = NSSize(width: min(bounds.width, 220), height: 24)
        let image = NSImage(size: size, flipped: false) { rect in
            let face = NSBezierPath(roundedRect: rect.insetBy(dx: 1, dy: 1), xRadius: 6, yRadius: 6)
            AereTheme.Swatch.card.nsColor.setFill()
            face.fill()
            AereTheme.Swatch.ink.nsColor.setStroke()
            face.stroke()
            NSAttributedString(string: title, attributes: [.font: Self.titleFont, .foregroundColor: AereTheme.Swatch.ink.nsColor])
                .draw(at: NSPoint(x: 8, y: 4))
            return true
        }
        item.setDraggingFrame(NSRect(origin: NSPoint(x: point.x - 10, y: point.y - 12), size: size), contents: image)
        beginDraggingSession(with: [item], event: event, source: self)
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation { .copy }

    override func menu(for event: NSEvent) -> NSMenu? { menuProvider?() }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self))
    }

    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) { hovering = false }
    override func prepareForReuse() {
        super.prepareForReuse()
        hovering = false
        dragStart = nil
    }

    // MARK: Layout

    override func layout() {
        super.layout()
        let pad = Self.pad
        let x = Self.textX
        // Only as wide as what it says ("now", "5m", "12 Dec"): the title gets the rest of the row.
        let timeWidth = timeLabel.stringValue.isEmpty ? 0 : ceil(timeLabel.attributedStringValue.size().width) + 4
        timeLabel.frame = NSRect(x: bounds.width - pad - timeWidth + (timeWidth > 0 ? 2 : 0), y: Self.top + 3, width: timeWidth, height: 17)
        // At the right, in columns: the time, the agent's logo (14 pt), and the blue dot of one not looked at yet.
        logo.frame = NSRect(x: timeLabel.frame.minX - (timeWidth > 0 ? 5 : 0) - 14, y: Self.top + 4, width: 14, height: 14)
        let right = row.isUnread ? dotRect.minX : logo.frame.minX
        titleLabel.frame = NSRect(x: x, y: Self.top + 1, width: max(20, min(right - 8 - x, ceil(titleLabel.attributedStringValue.size().width) + 4)),
                                  height: 20)
        let lines = CGFloat(Self.statusLines(row.line, width: bounds.width))
        lineLabel.frame = NSRect(x: x, y: Self.top + Self.titleHeight + 1, width: Self.lineWidth(bounds.width), height: lines * Self.lineHeight)
        // The leaves start at the words' ink.
        let leafX = x + 2
        var y = lineLabel.frame.maxY
        let shown = Self.chips(of: row, width: bounds.width)
        for button in chipButtons { button.isHidden = !shown.contains(button.chip) }
        for button in chipButtons where !button.isHidden && !button.chip.isPicture {
            y += Self.leafGap
            button.frame = NSRect(x: leafX, y: y, width: max(0, min(button.preferredWidth, bounds.width - pad - leafX)), height: Self.leafHeight)
            y += Self.leafHeight
        }
        var pictureX = leafX
        for button in chipButtons where !button.isHidden && button.chip.isPicture {
            button.frame = NSRect(origin: NSPoint(x: pictureX, y: y + Self.leafGap), size: Self.pictureSize)
            pictureX += Self.pictureSize.width + Self.pictureGap
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if ringShown { styleRing() }
        CATransaction.commit()
    }

    /// The blue dot of a thread that finished since the person looked.
    private var dotRect: CGRect { CGRect(x: logo.frame.minX - 7 - 8, y: Self.top + 7, width: 8, height: 8) }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        var box = bounds.insetBy(dx: Self.inset, dy: 0)
        let red = row.group == .needsYou
        if red { box.size.height -= Self.redGap }
        if red || row.isSelected || hovering {
            ctx.addPath(ScribblePen.roughRoundedRect(box, radius: 12, seed: AereTheme.seed(for: row.title), wobble: 0.35, outline: false).cgPath)
            ctx.setFillColor((red ? AereTheme.Swatch.accentTint : row.isSelected ? .field : .hover).cgColor(dark: dark))
            ctx.fillPath()
        }
        if row.isUnread {
            ctx.setFillColor(AereTheme.Swatch.unread.cgColor(dark: dark))
            ctx.fillEllipse(in: dotRect)
        }
        drawBranches(ctx, dark: dark)
    }

    /// The line from the row's mark down to what hangs under it, with a small turn to each.
    private func drawBranches(_ ctx: CGContext, dark: Bool) {
        var stops = chipButtons.filter { !$0.isHidden && !$0.chip.isPicture }.map(\.frame.midY)
        if let picture = chipButtons.first(where: { !$0.isHidden && $0.chip.isPicture }) { stops.append(picture.frame.midY) }
        guard let last = stops.popLast() else { return }
        let x = glyphRect.midX, end = Self.textX - 6
        ctx.move(to: CGPoint(x: x, y: glyphRect.maxY + 6))
        ctx.addLine(to: CGPoint(x: x, y: last - 7))
        ctx.addQuadCurve(to: CGPoint(x: x + 7, y: last), control: CGPoint(x: x, y: last))
        ctx.addLine(to: CGPoint(x: end, y: last))
        for y in stops {
            ctx.move(to: CGPoint(x: x, y: y))
            ctx.addLine(to: CGPoint(x: end, y: y))
        }
        ctx.setStrokeColor(AereTheme.Swatch.inkFaint.cgColor(dark: dark))
        ctx.setLineWidth(1.4)
        ctx.setLineCap(.round)
        ctx.strokePath()
    }
}

extension ProjectThreadsRowView.Chip {
    var isPicture: Bool { if case .picture = self { true } else { false } }
}

/// What hangs under a row: a PR ("#110 Merged", opens it), a branch (copies it), its artifacts (the shelf shows only them),
/// or one artifact's small picture (opens it).
final class ProjectThreadChipButton: FlippedDrawnView {
    let chip: ProjectThreadsRowView.Chip
    var onPress: (() -> Void)?
    var menuProvider: (() -> NSMenu?)?
    private let label = NSTextField(labelWithString: "")
    /// (2026-12-16) The PR this chip opens, and its state when `gh` told it.
    private var pull: AereInlineRefs.Pull?
    private(set) var pullState: AerePullRequests.State?
    private var stateObserver: NSObjectProtocol?
    private var hovering = false {
        didSet {
            guard hovering != oldValue else { return }
            styleLabel()
            needsDisplay = true
        }
    }

    isolated deinit {
        if let stateObserver { NotificationCenter.default.removeObserver(stateObserver) }
    }

    private func refreshState() {
        guard let pull, case .pullRequest(let pr) = chip else { return }
        let info = AerePullRequests.state(of: pull)
        let state = info?.state
        var tip = pr.url.map { "Open \($0.absoluteString)" } ?? pr.label
        if let state { tip = "\(pull.repo.slug)#\(pull.number) · \(state.name)" + (info?.title.map { " · \($0)" } ?? "") }
        toolTip = tip
        setAccessibilityValue(state.map { "\(pr.label), \($0.name)" } ?? pr.label)
        guard state != pullState else { return }
        pullState = state
        styleLabel()
        superview?.needsLayout = true  // "Merged" makes it wider
        needsDisplay = true
    }

    init(chip: ProjectThreadsRowView.Chip) {
        self.chip = chip
        super.init(frame: .zero)
        let id: String = switch chip {
        case .pullRequest(let pr): "aere.threads.chip.pr.\(pr.number)"
        case .branch: "aere.threads.chip.branch"
        case .artifacts: "aere.threads.chip.artifacts"
        case .picture(let picture): "aere.threads.chip.picture.\(picture.id.uuidString)"
        }
        ScribbleLabels.identify(self, id, label: chip.label)
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityValue(chip.label)
        label.lineBreakMode = .byTruncatingMiddle
        label.setAccessibilityElement(false)
        switch chip {
        case .pullRequest(let pr):
            toolTip = pr.url.map { "Open \($0.absoluteString)" } ?? "Copy \(pr.label)"
            // (2026-12-16) Its real state (the person's `gh`) colours its mark, like Claude Projects' PR chips.
            pull = pr.url.flatMap(AereInlineRefs.pull(in:))
            if pull != nil {
                stateObserver = NotificationCenter.default.addObserver(forName: AgentPaneInlineLinks.didChangeNotification, object: nil,
                                                                       queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.refreshState() }
                }
                refreshState()
            }
        case .branch(let branch): toolTip = "Copy \(branch)"
        case .artifacts(let count): toolTip = "Show its \(count == 1 ? "artifact" : "\(count) artifacts")"
        case .picture(let picture): toolTip = "Open \(picture.title)"
        }
        guard !chip.isPicture else { return }
        styleLabel()
        addSubview(label)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// "#110" with its state in grey after it; a branch and a count in one weight. Underlined under the pointer.
    private func styleLabel() {
        guard !chip.isPicture else { return }
        let isPull = if case .pullRequest = chip { true } else { false }
        var ink: [NSAttributedString.Key: Any] = [.font: AereTheme.nsBodyFont(size: 14, weight: isPull ? .medium : .regular),
                                                  .foregroundColor: AereTheme.Swatch.ink.nsColor]
        if hovering { ink[.underlineStyle] = NSUnderlineStyle.single.rawValue }
        let text = NSMutableAttributedString(string: chip.label, attributes: ink)
        if let pullState {
            text.append(NSAttributedString(string: "  \(pullState.name)", attributes: [
                .font: AereTheme.nsBodyFont(size: 14), .foregroundColor: AereTheme.Swatch.inkSecondary.nsColor]))
        }
        label.attributedStringValue = text
        needsLayout = true
    }

    /// Where the words start, after the mark.
    private static let textX: CGFloat = 19

    var preferredWidth: CGFloat {
        chip.isPicture ? ProjectThreadsRowView.pictureSize.width : Self.textX + ceil(label.attributedStringValue.size().width) + 6
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func accessibilityPerformPress() -> Bool { onPress?(); return true }
    override func mouseDown(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) { if bounds.contains(convert(event.locationInWindow, from: nil)) { onPress?() } }
    override func menu(for event: NSEvent) -> NSMenu? { menuProvider?() }
    /// (Tests) Presses it.
    func performClick(_ sender: Any?) { onPress?() }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self))
    }

    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) { hovering = false }

    override func layout() {
        super.layout()
        guard !chip.isPicture else { return }
        label.frame = NSRect(x: Self.textX, y: (bounds.height - 18) / 2, width: max(0, bounds.width - Self.textX), height: 18)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        if case .picture(let picture) = chip { return drawPicture(picture, ctx: ctx, dark: dark) }
        if case .artifacts = chip {
            ctx.addPath(ScribbleGlyph.note.path(in: CGRect(x: -3, y: bounds.midY - 10, width: 20, height: 20), seed: 3))
            ctx.setStrokeColor(AereTheme.Swatch.inkSecondary.cgColor(dark: dark))
            ctx.setLineWidth(1.3)
            ctx.strokePath()
            return
        }
        if case .pullRequest = chip, pull != nil {
            // (2026-12-16) The PR mark, coloured by its state (grey until `gh` answers, or with no `gh`).
            AgentPaneInlineLinks.image(.pull(pullState), side: 15).draw(in: NSRect(x: 0, y: bounds.midY - 7.5, width: 15, height: 15))
            return
        }
        // A small branch / pull mark.
        let m = CGRect(x: 1, y: bounds.midY - 6, width: 12, height: 12)
        ctx.setStrokeColor(AereTheme.Swatch.inkSecondary.cgColor(dark: dark))
        ctx.setLineWidth(1.3)
        ctx.setLineCap(.round)
        ctx.strokeEllipse(in: CGRect(x: m.minX, y: m.minY, width: 3.4, height: 3.4))
        ctx.strokeEllipse(in: CGRect(x: m.minX, y: m.maxY - 3.4, width: 3.4, height: 3.4))
        let isBranch = if case .branch = chip { true } else { false }
        // A branch ends at the top, a pull request comes down to the bottom.
        let end = CGRect(x: m.maxX - 3.4, y: isBranch ? m.minY + 1 : m.maxY - 3.4, width: 3.4, height: 3.4)
        ctx.strokeEllipse(in: end)
        ctx.move(to: CGPoint(x: m.minX + 1.7, y: m.minY + 3.4))
        ctx.addLine(to: CGPoint(x: m.minX + 1.7, y: m.maxY - 3.4))
        if isBranch {
            ctx.move(to: CGPoint(x: end.midX, y: end.maxY))
            ctx.addQuadCurve(to: CGPoint(x: m.minX + 1.7, y: m.maxY - 4), control: CGPoint(x: end.midX, y: m.maxY - 4))
        } else {
            ctx.move(to: CGPoint(x: end.midX, y: end.minY))
            ctx.addLine(to: CGPoint(x: end.midX, y: m.minY + 2))
            ctx.addLine(to: CGPoint(x: m.minX + 6, y: m.minY + 2))
        }
        ctx.strokePath()
    }

    /// The artifact's picture filling the tile, cut at the bottom as a page is.
    private func drawPicture(_ picture: ProjectThreadsModel.Picture, ctx: CGContext, dark: Bool) {
        let shape = CGPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), cornerWidth: 11, cornerHeight: 11, transform: nil)
        ctx.saveGState()
        ctx.addPath(shape)
        ctx.clip()
        ctx.setFillColor(AereTheme.Swatch.field.cgColor(dark: dark))
        ctx.fill(bounds)
        if let image = AereArtifacts.artifact(picture.id).flatMap(ArtifactLook.picture) { ArtifactLook.fill(bounds, with: image) }
        ctx.restoreGState()
        ctx.addPath(shape)
        ctx.setStrokeColor((hovering ? AereTheme.Swatch.inkSecondary : .rule).cgColor(dark: dark))
        ctx.setLineWidth(1)
        ctx.strokePath()
    }
}
