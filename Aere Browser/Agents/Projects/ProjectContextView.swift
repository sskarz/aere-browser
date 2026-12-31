//
//  ProjectContextView.swift
//  Aere Browser
//
//  (Agent experience PR A, 2026-12-15; redesigned 2026-12-26, Sanskar's pick "Tools as pictures") The panel's Context tab: what
//  the project is made of, at a glance. Everything that is set rather than looked at is in the project's settings
//  (`ProjectSettingsCard`), which open from the instructions at the top.
//
//    - `aere.context.add`, `.search`, `.filter`: + (Marketplace…, Folder…, Note, Your own tool…, Skill folder…), a search field
//      in the title's place, and what is shown.
//    - `aere.context.instructions`: the person's own words for every chat, a sheet that looks out of its box. Pressed: settings.
//    - `aere.context.tile.N`: a picture for each plugin, tool and skill the project has (a plugin's is its marketplace's), dim
//      when it is off, with a red mark when it needs the person. The last one is the Marketplace (`aere.context.marketplace`).
//    - `aere.context.agentTile.N`, "From your agents" (2026-12-29): a picture for each plugin, tool and skill that the person's
//      agents have for every chat, with the agents' logos under it. Pressed: a switch for each agent, for this project only
//      (`ProjectAgentItemPopover`). The heading (`aere.context.fromAgents`) opens Settings ▸ Plugins & Skills.
//    - `aere.context.list.N`: the folders and the memory's notes, by name or by when they changed. A folder dropped anywhere on
//      the tab is added.
//
//  A tile or a line has the same menu as its row in the settings (`ProjectContextRows`), and does what that does.
//
//  Also here: `ProjectNewThreadCard`, the small card the panel's + opens (task, agent chip, Start).
//

import AereAgentKit
import AppKit
import SwiftUI
import Foundation

final class ProjectContextView: FlippedDrawnView, NSTextFieldDelegate {
    struct Model: Equatable {
        var project: UUID?
        var name = ""
        var icon = ProjectIcon.stamp(.star, .ink)
        var isMuted = false
        /// (Project instructions) "" when there are none.
        var instructions = ""
        /// (Project marketplace) What was added from a marketplace.
        var plugins: [PluginItem] = []
        /// (Project tools) The project's own MCP servers.
        var tools: [ToolItem] = []
        /// (From your agents) What the person's agents have for every chat, and what of it is off here, by agent.
        var agents = ProjectAgentItems.Look()
        var leftOut: [String: AgentChatLeftOut] = [:]
        /// (Project skills)
        var skills: [ProjectOwnSkill] = []
        var folders: [AereProject.Folder] = []
        /// Folders that aren't there (paths).
        var missing: Set<String> = []
        /// When something in a folder last changed, by its path.
        var folderDates: [String: Date] = [:]
        /// (Project models) The coordinator's and the threads' models (none: no agent known yet).
        var models: [ProjectModelsView.Row] = []
        /// (`a2` Option A) Summary shown in the collapsed 1-row state of Project ▸ General.
        var modelSummary: ProjectModelsView.Summary?
        /// The "without asking" rules: (rule key, its words).
        var allowed: [Allowed] = []
        /// (Agents set up their project) Whether agents may change it, and what they changed, the newest first.
        var agentsMay = ProjectChanges.Rule.ask
        var changes: [RemoteProjectSettings.AgentChange] = []
        var about = ""
        var isArchived = false
        /// (Project memory) The index, then the notes (newest change first). Empty: nothing saved yet.
        var memory: [MemoryItem] = []
        /// (Project memory, part 3) The background tidy's line under the notes; nil: not shown.
        var tidy: TidyLine?
    }

    /// (Project memory, part 3) "Tidied Dec 17, 3:10 AM: updated 2 notes, removed 1." with Undo, Tidy now…
    struct TidyLine: Equatable {
        var line: String
        var canUndo = false
        var isRunning = false
        var needsRule = false
        var canTidyNow = false
        /// The background tidy is on for this project (the person can turn it off here).
        var isOn = true
    }

    /// (Project memory) A row of the Memory section.
    struct MemoryItem: Equatable {
        var file: String
        var name: String
        /// Its one-line description ("When to read it").
        var detail: String
        /// "Saved by t3 (Claude Code) · Dec 17, 9:15 AM"
        var line: String
        var isRule = false
        var isIndex = false
        /// `line` in its two parts.
        var who = ""
        var changed: Date?
    }

    struct Allowed: Equatable {
        var kind: String
        var name: String
    }

    enum Filter: String, CaseIterable {
        case everything = "Everything", tools = "Tools", skills = "Skills", folders = "Folders", notes = "Notes"
    }

    enum Order { case name, edited }

    let actions = ProjectContextActions()
    /// The keyboard: arrows go through the instructions, the tiles and the list; ⌫ takes one away, Return opens it.
    let keyed = KeyedItemList(markIdentifier: "aere.context.focusMark")
    private(set) var model = Model()
    private(set) var filter = Filter.everything
    private(set) var order = Order.edited
    private let rows: ProjectContextRows
    private var settling: InkSettle?

    private let titleLabel = ScribbleLabels.body("Context", size: 15, swatch: .ink, weight: .semibold)
    let addButton = ScribbleIconButton(glyph: .plus, identifier: "aere.context.add", label: "Add to this project")
    let searchButton = ScribbleIconButton(glyph: .magnifier, identifier: "aere.context.search", label: "Search")
    let filterButton = ProjectFilterButton(identifier: "aere.context.filter", label: "Show")
    let searchBox = ScribbleFieldBox(identifier: "aere.context.search.field", placeholder: "Search")
    private let scroll = NSScrollView()
    private let document = FlippedView()
    let instructions = ProjectInstructionsSheetView()
    private let kitHeading = ScribbleLabels.body("Only in this project", size: 13, weight: .medium)
    private(set) var tiles: [ProjectContextTileView] = []
    let marketTile = ProjectContextTileView.market()
    let agentsHeading = ProjectTextLinkButton(title: "From your agents ›", identifier: "aere.context.fromAgents", size: 13, isQuiet: true)
    private(set) var agentTiles: [ProjectContextTileView] = []
    /// "Show 14 more": a long list of skills would push the folders and notes far down.
    let moreButton = ProjectTextLinkButton(title: "", identifier: "aere.context.agentTiles.more", size: 13, isQuiet: true)
    private var showsAllAgentItems = false
    /// The switches of one of them.
    private(set) var agentPopover: ProjectAgentItemPopover?
    private(set) var listRows: [ProjectContextListRowView] = []
    let nameButton = ProjectTextLinkButton(title: "Name", identifier: "aere.context.sort.name", size: 13, isQuiet: true)
    let editedButton = ProjectTextLinkButton(title: "Edited", identifier: "aere.context.sort.edited", size: 13, isQuiet: true)
    private let emptyLabel = ScribbleLabels.body("", size: 14)
    private var dropping = false { didSet { if dropping != oldValue { needsDisplay = true } } }

    static let padding: CGFloat = 20
    /// From a section's heading to what is in it (the cards that add a tool).
    static let headingHeight: CGFloat = 34

    override init(frame frameRect: NSRect) {
        rows = ProjectContextRows(actions)
        super.init(frame: frameRect)
        ScribbleLabels.identify(self, "aere.context", label: "Context")
        setAccessibilityElement(false)
        ScribbleLabels.identify(emptyLabel, "aere.context.empty")
        for (button, action) in [(addButton, #selector(addPressed)), (searchButton, #selector(searchPressed))] {
            button.target = self
            button.action = action
            button.glyphColor = .inkSecondary
        }
        filterButton.onPress = { [weak self] view in
            guard let self else { return }
            self.actions.popUpMenu?(self.filterMenu(), view)
        }
        searchBox.field.delegate = self
        searchBox.isHidden = true
        nameButton.onPress = { [weak self] in self?.sort(by: .name) }
        editedButton.onPress = { [weak self] in self?.sort(by: .edited) }
        instructions.onOpen = { [weak self] in self?.actions.onOpenInstructions?() }
        instructions.onDelete = { [weak self] in self?.actions.onDeleteInstructions?() }
        marketTile.onOpen = { [weak self] in self?.actions.onOpenMarket?() }
        agentsHeading.setAccessibilityLabel("From your agents, open in Settings")
        agentsHeading.onPress = { [weak self] in self?.actions.onOpenAgentSettings?(nil) }
        moreButton.onPress = { [weak self] in
            self?.showsAllAgentItems = true
            self?.showList()
        }
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.documentView = document
        let bar: [NSView] = [titleLabel, addButton, searchButton, filterButton, searchBox, scroll]
        bar.forEach(addSubview)
        let parts: [NSView] = [instructions, kitHeading, marketTile, agentsHeading, moreButton, nameButton, editedButton, emptyLabel]
        parts.forEach(document.addSubview)
        registerForDraggedTypes([.fileURL])
        showList(settles: false)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    static func heading(_ text: String) -> NSTextField {
        ScribbleLabels.body(text, size: 15, swatch: .ink, weight: .semibold)
    }

    // MARK: What it shows

    func apply(_ model: Model) {
        // (A minute later nothing else may have changed.)
        guard model != self.model else { return showTimes() }
        let isSameProject = model.project == self.model.project
        self.model = model
        if !isSameProject {
            filter = .everything
            showsAllAgentItems = false
            agentPopover?.close()
            endSearch()
        }
        rows.show(model)
        showList(settles: isSameProject)
        if let popover = agentPopover {
            if let item = model.agents.items.first(where: { $0.id == popover.view.item.id }) { popover.view.show(item, off: model.leftOut) } else { popover.close() }
        }
        if !isSameProject, !isHiddenOrHasHiddenAncestor { actions.onLookAtAgents?() }
    }

    private func showTimes() { listRows.forEach { $0.showTime() } }

    override func viewDidUnhide() {
        super.viewDidUnhide()
        showTimes()
        if model.project != nil { actions.onLookAtAgents?() }
    }

    private var typed: String { searchBox.isHidden ? "" : searchBox.field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines) }

    /// The tiles and the lines for what is typed and picked. `settles`: what stays goes to its new place, what is new blends in.
    private func showList(settles: Bool = true) {
        var shown: [NSView] = [marketTile, agentsHeading, moreButton, nameButton, editedButton]
        shown += tiles
        shown += agentTiles
        shown += listRows
        let old = shown.map { ($0, InkSettle.place(of: $0)) }
        let typed = typed
        func matches(_ words: String...) -> Bool { typed.isEmpty || words.contains { $0.localizedStandardContains(typed) } }
        let showsTools = filter == .everything || filter == .tools, showsSkills = filter == .everything || filter == .skills
        var kit: [ProjectKitItemView] = []
        if showsTools {
            kit += rows.plugins.filter { matches($0.item.name) }
            kit += rows.tools.filter { matches($0.item.name) }
        }
        if showsSkills { kit += rows.skills.filter { matches($0.skill.name, $0.skill.summary) } }
        let fromAgents = model.agents.items.filter { ($0.group == .skill ? showsSkills : showsTools) && matches($0.name) }
        let most = showsAllAgentItems || !typed.isEmpty ? fromAgents.count : Self.mostAgentItems
        // (Never "Show 1 more".)
        let shownItems = fromAgents.count <= most + 1 ? fromAgents : Array(fromAgents.prefix(most))
        var lines: [ProjectContextListRowView.Item] = []
        if filter == .everything || filter == .folders {
            lines += rows.folders.filter { matches($0.folder.name) }.map { row -> ProjectContextListRowView.Item in
                let folder = row.folder
                return .init(name: folder.name, what: row.isMissing ? "Can’t find this folder" : "Folder", glyph: .folder,
                             changed: model.folderDates[folder.path], hasProblem: row.isMissing, row: row)
            }
        }
        if filter == .everything || filter == .notes {
            lines += rows.memory.filter { !$0.item.isIndex && matches($0.item.name, $0.item.detail) }.map { row -> ProjectContextListRowView.Item in
                .init(name: row.item.name, what: row.item.isRule ? "Your rule" : "Note", glyph: .note, changed: row.item.changed, row: row)
            }
        }
        lines.sort { a, b in
            if order == .edited, a.changed != b.changed { return a.changed ?? .distantPast > b.changed ?? .distantPast }
            return a.name.localizedStandardCompare(b.name) == .orderedAscending
        }
        instructions.show(model.instructions, isReadOnly: model.isArchived)
        instructions.isHidden = !typed.isEmpty || filter != .everything
        marketTile.isHidden = model.isArchived || !typed.isEmpty || !(showsTools || showsSkills)
        var isNew: [NSView] = []
        keyed.update {
            let tilesBefore = Dictionary(tiles.map { ($0.key, $0) }, uniquingKeysWith: { first, _ in first })
            let kept = kit.enumerated().map { index, row -> ProjectContextTileView in
                let key = "\(row.itemKind):\(row.itemID)"
                let tile = tilesBefore[key] ?? ProjectContextTileView(itemID: row.itemID, kind: row.itemKind)
                if tilesBefore[key] == nil {
                    document.addSubview(tile)
                    isNew.append(tile)
                }
                tile.show(row, at: index) { [weak self] in self?.actions.onOpenSettings?(.kit) }
                return tile
            }
            for tile in tiles where !kept.contains(where: { $0 === tile }) { tile.removeFromSuperview() }
            tiles = kept
            let agentTilesBefore = Dictionary(agentTiles.map { ($0.key, $0) }, uniquingKeysWith: { first, _ in first })
            let keptAgentTiles = shownItems.enumerated().map { index, item -> ProjectContextTileView in
                let tile = agentTilesBefore["agentItem:" + item.id] ?? ProjectContextTileView(itemID: item.id, kind: "agentItem")
                if tile.superview == nil {
                    document.addSubview(tile)
                    isNew.append(tile)
                }
                tile.show(item, off: model.leftOut, at: index) { [weak self, weak tile] in if let tile { self?.open(item.id, at: tile) } }
                tile.itemMenu = { [weak self] in self?.menu(of: item.id) ?? ItemMenu() }
                return tile
            }
            for tile in agentTiles where !keptAgentTiles.contains(where: { $0 === tile }) { tile.removeFromSuperview() }
            agentTiles = keptAgentTiles
            let linesBefore = Dictionary(listRows.map { ($0.key, $0) }, uniquingKeysWith: { first, _ in first })
            let keptLines = lines.enumerated().map { index, item -> ProjectContextListRowView in
                let key = "\(item.row.itemKind):\(item.row.itemID)"
                let line = linesBefore[key] ?? ProjectContextListRowView(itemID: item.row.itemID, kind: item.row.itemKind)
                if linesBefore[key] == nil {
                    document.addSubview(line)
                    isNew.append(line)
                }
                line.show(item, at: index)
                return line
            }
            for line in listRows where !keptLines.contains(where: { $0 === line }) { line.removeFromSuperview() }
            listRows = keptLines
            var items: [KeyedItemView] = instructions.isHidden ? [] : [instructions]
            items += tiles
            if !marketTile.isHidden { items.append(marketTile) }
            items += agentTiles
            items += listRows
            return items
        }
        kitHeading.isHidden = tiles.isEmpty && marketTile.isHidden
        agentsHeading.isHidden = agentTiles.isEmpty
        moreButton.isHidden = shownItems.count == fromAgents.count
        moreButton.title = "Show \(fromAgents.count - shownItems.count) more"
        nameButton.isHidden = listRows.isEmpty
        editedButton.isHidden = listRows.isEmpty
        nameButton.title = order == .name ? "Name ↑" : "Name"
        editedButton.title = order == .edited ? "Edited ↓" : "Edited"
        addButton.isHidden = model.isArchived
        filterButton.isOn = filter != .everything
        emptyLabel.stringValue = if !typed.isEmpty { tiles.isEmpty && agentTiles.isEmpty && listRows.isEmpty ? "Nothing here by that name." : "" }
            else if !listRows.isEmpty { "" }
            else {
                switch filter {
                case .everything: "No folders or notes yet."
                case .folders: "No folders yet."
                case .notes: "No notes yet."
                case .tools: tiles.isEmpty && agentTiles.isEmpty && marketTile.isHidden ? "No tools." : ""
                case .skills: tiles.isEmpty && agentTiles.isEmpty && marketTile.isHidden ? "No skills." : ""
                }
            }
        emptyLabel.setAccessibilityLabel(emptyLabel.stringValue)
        emptyLabel.isHidden = emptyLabel.stringValue.isEmpty
        needsLayout = true
        guard settles, window != nil, let run = InkSettle(in: self) else { return }
        layoutSubtreeIfNeeded()
        run.take(over: settling)
        for (view, place) in old where view.superview === document && !view.isHidden && view.frame.origin != place.frame.origin { run.glide(view, from: place) }
        isNew.forEach { run.fadeIn($0) }
        settling = run
        run.start()
    }

    // MARK: From your agents

    /// Three rows of six.
    static let mostAgentItems = 18

    private func item(_ id: String) -> ProjectAgentItem? { model.agents.items.first { $0.id == id } }

    private func open(_ id: String, at tile: ProjectContextTileView) {
        guard let item = item(id) else { return }
        agentPopover?.close()
        let popover = ProjectAgentItemPopover(item, off: model.leftOut)
        popover.view.onSwitch = { [weak self, weak popover] kind, isOn in
            guard let self, let popover, let item = self.item(id) else { return }
            // (Nothing changed, so the switch goes back.)
            if self.actions.onSwitchAgentItem?(item, kind, isOn) != true { popover.view.show(item, off: self.model.leftOut) }
        }
        popover.view.settingsButton.onPress = { [weak self, weak popover] in
            popover?.close()
            self?.actions.onOpenAgentSettings?(item.agents.first)
        }
        popover.onClose = { [weak self, weak popover] in if self?.agentPopover === popover { self?.agentPopover = nil } }
        agentPopover = popover
        popover.show(at: tile)
    }

    func menu(of id: String) -> ItemMenu {
        var menu = ItemMenu()
        guard let item = item(id) else { return menu }
        for owner in item.owners {
            let kind = owner.kind, name = AereAgent(kind: kind).displayName, isOn = item.isOn(for: kind, model.leftOut)
            menu.own.append(.action(.init(owner.leftOut == nil ? "\(name) (Always On)" : name, "aere.context.agentItem.menu.\(kind.rawValue)",
                                          isEnabled: owner.leftOut != nil, isOn: isOn) { [weak self] in
                _ = self?.actions.onSwitchAgentItem?(item, kind, !isOn)
            }))
        }
        menu.own.append(.separator)
        menu.own.append(.action(.init("Open in Settings", "aere.context.agentItem.menu.settings") { [weak self] in
            self?.actions.onOpenAgentSettings?(item.agents.first)
        }))
        return menu
    }

    /// (Tests) The line that says there is nothing.
    var emptyLine: String? { emptyLabel.isHidden ? nil : emptyLabel.stringValue }

    private func sort(by order: Order) {
        guard order != self.order else { return }
        self.order = order
        showList()
    }

    // MARK: +, search and the filter

    @objc private func addPressed() { actions.popUpMenu?(addMenu(), addButton) }

    func addMenu() -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        menu.addAction("Marketplace…", "aere.context.add.market") { [weak self] in self?.actions.onOpenMarket?() }
        menu.addItem(.separator())
        menu.addAction("Folder…", "aere.context.add.folder") { [weak self] in self?.actions.onAddFolder?() }
        menu.addAction("Note", "aere.context.add.note") { [weak self] in self?.actions.onNewNote?() }
        menu.addItem(.separator())
        menu.addAction("Your Own Tool…", "aere.context.add.tool") { [weak self] in self?.actions.onAddOwnTool?() }
        menu.addAction("Skill Folder…", "aere.context.add.skill") { [weak self] in self?.actions.onAddOwnSkill?() }
        return menu
    }

    func filterMenu() -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        for filter in Filter.allCases {
            menu.addAction(filter.rawValue, "aere.context.filter.\(filter.rawValue.lowercased())") { [weak self] in
                self?.filter = filter
                self?.showList()
            }
            menu.items.last?.state = filter == self.filter ? .on : .off
        }
        return menu
    }

    @objc private func searchPressed() {
        guard searchBox.isHidden else { return endSearch(focusesList: true) }
        searchBox.isHidden = false
        titleLabel.isHidden = true
        needsLayout = true
        layoutSubtreeIfNeeded()
        if let run = InkSettle(in: self) {
            run.fadeIn(searchBox)
            run.start()
        }
        window?.makeFirstResponder(searchBox.field)
    }

    private func endSearch(focusesList: Bool = false) {
        guard !searchBox.isHidden else { return }
        if searchBox.field.currentEditor() != nil { window?.makeFirstResponder(nil) }
        searchBox.field.stringValue = ""
        searchBox.isHidden = true
        titleLabel.isHidden = false
        needsLayout = true
        if focusesList { showList() }
    }

    /// Esc while something is searched for: the search is over.
    func escapeInSearch() -> Bool {
        guard !searchBox.isHidden else { return false }
        endSearch(focusesList: true)
        return true
    }

    func controlTextDidChange(_ obj: Notification) { showList() }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        // Leave editing commands to AppKit while composing with an IME.
        guard !textView.hasMarkedText() else { return false }
        switch selector {
        case #selector(NSResponder.cancelOperation(_:)): return escapeInSearch()
        case #selector(NSResponder.moveDown(_:)): return keyed.focusFirst()
        default: return false
        }
    }

    // MARK: Dropping folders

    private func folders(in sender: NSDraggingInfo) -> [URL] {
        let urls = sender.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        return urls.filter { AgentWorkplaceMemory.isFolder($0.path) }
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard !model.isArchived, !folders(in: sender).isEmpty else { return [] }
        dropping = true
        return .copy
    }

    override func draggingExited(_ sender: NSDraggingInfo?) { dropping = false }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        dropping = false
        let urls = folders(in: sender)
        guard !urls.isEmpty else { return false }
        actions.onAddFolders?(urls)
        return true
    }

    // MARK: Layout

    static let barHeight: CGFloat = 48

    static func columns(_ width: CGFloat) -> Int { min(6, max(2, Int((width + 8) / 92))) }

    override func layout() {
        super.layout()
        let pad = Self.padding, middle = Self.barHeight / 2 + 4
        var right = bounds.width - pad + 6
        for button in [filterButton, searchButton, addButton] as [NSView] where !button.isHidden {
            button.frame = NSRect(x: right - 32, y: middle - 16, width: 32, height: 32)
            right -= 34
        }
        titleLabel.frame = NSRect(x: pad, y: middle - 11, width: max(0, right - pad), height: 22)
        searchBox.frame = NSRect(x: pad - 4, y: middle - 17, width: max(0, right - pad), height: 34)
        scroll.frame = NSRect(x: 0, y: Self.barHeight, width: bounds.width, height: max(0, bounds.height - Self.barHeight))
        let width = max(120, scroll.contentSize.width), inner = width - 2 * pad
        var y: CGFloat = 8
        if !instructions.isHidden {
            instructions.frame = NSRect(x: pad - 4, y: y, width: inner + 8, height: ProjectInstructionsSheetView.height)
            y += ProjectInstructionsSheetView.height + 22
        }
        let grid = tiles + (marketTile.isHidden ? [] : [marketTile])
        if !grid.isEmpty {
            kitHeading.frame = NSRect(x: pad, y: y, width: inner, height: 18)
            y += 26
            let columns = Self.columns(inner), side = (inner + 12) / CGFloat(columns), height = ProjectContextTileView.height
            for (index, tile) in grid.enumerated() {
                tile.frame = NSRect(x: (pad - 6 + CGFloat(index % columns) * side).rounded(), y: y + CGFloat(index / columns) * height, width: side.rounded(.down), height: height)
            }
            y += CGFloat((grid.count + columns - 1) / columns) * height + 20
        }
        if !agentTiles.isEmpty {
            agentsHeading.frame = NSRect(x: pad - 4, y: y - 2, width: agentsHeading.preferredWidth, height: 22)
            y += 26
            let columns = Self.columns(inner), side = (inner + 12) / CGFloat(columns), height = ProjectContextTileView.agentHeight
            for (index, tile) in agentTiles.enumerated() {
                tile.frame = NSRect(x: (pad - 6 + CGFloat(index % columns) * side).rounded(), y: y + CGFloat(index / columns) * height, width: side.rounded(.down), height: height)
            }
            y += CGFloat((agentTiles.count + columns - 1) / columns) * height
            if !moreButton.isHidden {
                moreButton.frame = NSRect(x: pad - 4, y: y + 4, width: moreButton.preferredWidth, height: 22)
                y += 28
            }
            y += 20
        }
        if !listRows.isEmpty {
            nameButton.frame = NSRect(x: pad - 4, y: y, width: nameButton.preferredWidth, height: 22)
            editedButton.frame = NSRect(x: pad + inner - 30 - editedButton.preferredWidth, y: y, width: editedButton.preferredWidth, height: 22)
            y += 28
            for row in listRows {
                row.frame = NSRect(x: pad - 8, y: y, width: inner + 16, height: ProjectContextListRowView.height)
                y += ProjectContextListRowView.height
            }
        }
        if !emptyLabel.isHidden {
            emptyLabel.frame = NSRect(x: pad, y: y, width: inner, height: 20)
            y += 24
        }
        document.frame = NSRect(x: 0, y: 0, width: width, height: max(scroll.contentSize.height, y + 24))
    }

    override func draw(_ dirtyRect: NSRect) {
        guard dropping, let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        let box = bounds.insetBy(dx: 8, dy: 8)
        ctx.addPath(ScribblePen.roughRoundedRect(box, radius: 10, seed: 7, wobble: 0.5, outline: true).cgPath)
        ctx.setStrokeColor(AereTheme.Swatch.accent.cgColor(dark: dark))
        ctx.setLineWidth(1.6)
        ctx.setLineDash(phase: 0, lengths: [5, 4])
        ctx.strokePath()
    }
}

/// A quiet text button ("+ Add", "Locate…", "Unarchive").
final class ProjectTextLinkButton: FlippedDrawnView {
    private let label = NSTextField(labelWithString: "")
    var onPress: (() -> Void)?
    var swatch: AereTheme.Swatch = .ink { didSet { label.textColor = swatch.nsColor } }

    init(title: String, identifier: String, size: CGFloat = 12.5, isQuiet: Bool = false) {
        super.init(frame: .zero)
        ScribbleLabels.identify(self, identifier, label: title)
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        label.stringValue = title
        label.font = AereTheme.nsBodyFont(size: size, weight: isQuiet ? .medium : .semibold)
        if isQuiet { swatch = .inkSecondary }
        label.textColor = swatch.nsColor
        label.setAccessibilityElement(false)
        addSubview(label)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    var title: String {
        get { label.stringValue }
        set {
            label.stringValue = newValue
            setAccessibilityLabel(newValue)
            needsLayout = true
        }
    }
    var preferredWidth: CGFloat { ceil(label.attributedStringValue.size().width) + 8 }

    override func hitTest(_ point: NSPoint) -> NSView? { !isHidden && frame.contains(point) ? self : nil }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func accessibilityPerformPress() -> Bool { onPress?(); return true }
    override func mouseDown(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) { if bounds.contains(convert(event.locationInWindow, from: nil)) { onPress?() } }
    /// (Tests) Presses it.
    func performClick(_ sender: Any?) { onPress?() }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }

    override func layout() {
        super.layout()
        let h = ceil(label.fittingSize.height)
        label.frame = NSRect(x: 4, y: (bounds.height - h) / 2, width: bounds.width - 4, height: h)
    }
}

/// One project folder (a project's settings and the New project sheet): glyph, name, parent path, how threads work in it,
/// and `···` (Show in Finder, Own copy per thread / Work right in it, Remove from Project). Missing: "Can't find this
/// folder" and Locate….
final class ProjectFolderRowView: KeyedItemView {
    var onMode: ((AereProject.Folder.Mode) -> Void)?
    var onLocate: (() -> Void)?
    var onShowInFinder: (() -> Void)?
    /// The sheet's rows offer no Show in Finder / Locate (the folder was just picked).
    var inSheet = false {
        didSet {
            nameLabel.font = AereTheme.nsBodyFont(size: inSheet ? 13 : 15, weight: .medium)
            for label in [pathLabel, modeLabel] { label.font = AereTheme.nsBodyFont(size: inSheet ? 11 : 13) }
            needsLayout = true
        }
    }
    /// Hosted on another Mac: hides Finder/Locate and uses the host's shortened path.
    var isRemote = false
    /// Disconnected / archived: keeps the row readable without mutating actions.
    var isReadOnly = false
    private(set) var folder = AereProject.Folder(path: "/", mode: .inPlace, isGit: false)
    private(set) var isMissing = false
    /// (2026-12-18, thread safety) A folder threads work right in (a plain folder, or a git folder set to "Work right in it").
    static let sharedLabel = "Threads share this folder"
    private let nameLabel = ScribbleLabels.body("", size: 15, swatch: .ink, weight: .medium)
    private let pathLabel = ScribbleLabels.body("", size: 13)
    private let modeLabel = ScribbleLabels.body("", size: 13)
    let moreButton: ScribbleIconButton
    let locateButton: ProjectTextLinkButton
    /// (Project settings) "Own copy per thread" or "Work right in it", for a Git folder.
    let modeButton: ScribbleMenuButton
    private let baseID: String
    private var hovering = false { didSet { if hovering != oldValue { needsDisplay = true } } }

    init(identifier: String, path: String) {
        baseID = identifier
        moreButton = ScribbleIconButton(glyph: .chevronDown, identifier: identifier + ".more", label: "Folder options")
        locateButton = ProjectTextLinkButton(title: "Locate…", identifier: identifier + ".locate", size: 11.5)
        modeButton = .popUp(identifier: identifier + ".mode", title: "Own copy per thread", label: "How threads work in it")
        super.init(itemID: path, kind: "folder")
        modeButton.menuProvider = { [weak self] in
            let menu = NSMenu()
            menu.autoenablesItems = false
            self?.modeActions.forEach { action in
                menu.addAction(action.title, action.identifier, action.handler)
                menu.items.last?.state = action.isOn ? .on : .off
            }
            return menu
        }
        itemMenu = { [weak self] in self?.rowMenu() ?? ItemMenu() }
        ScribbleLabels.identify(self, identifier, label: "Folder")
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        nameLabel.lineBreakMode = .byTruncatingMiddle
        pathLabel.lineBreakMode = .byTruncatingMiddle
        modeLabel.lineBreakMode = .byTruncatingTail
        moreButton.target = self
        moreButton.action = #selector(morePressed)
        moreButton.lineWidth = 1.3
        locateButton.onPress = { [weak self] in self?.onLocate?() }
        locateButton.swatch = .warningText
        let parts: [NSView] = [nameLabel, pathLabel, modeLabel, moreButton, locateButton, modeButton]
        parts.forEach(addSubview)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func apply(_ folder: AereProject.Folder, missing: Bool, line: String? = nil) {
        self.folder = folder
        isMissing = missing
        nameLabel.stringValue = folder.name
        pathLabel.stringValue = line ?? ProjectSpaces.shortPath(folder.url.deletingLastPathComponent())
        if missing {
            modeLabel.stringValue = "Can't find this folder"
            modeLabel.textColor = AereTheme.Swatch.warningText.nsColor
        } else {
            // (2026-12-18, thread safety) A folder threads work right in is shared by all of them: said so.
            modeLabel.stringValue = folder.isGit && folder.mode == .ownCopy ? "Own copy per thread" : Self.sharedLabel
            modeLabel.textColor = AereTheme.Swatch.inkSecondary.nsColor
        }
        locateButton.isHidden = !missing || inSheet || isRemote || isReadOnly
        modeButton.isHidden = missing || inSheet || isReadOnly || !folder.isGit
        modeButton.title = folder.mode == .ownCopy ? "Own copy per thread" : "Work right in it"
        modeLabel.isHidden = !modeButton.isHidden
        moreButton.isHidden = isRemote && isReadOnly
        onOpen = (inSheet || isRemote) ? nil : { [weak self] in missing ? self?.onLocate?() : self?.onShowInFinder?() }
        setAccessibilityLabel(folder.name)
        setAccessibilityValue([pathLabel.stringValue, modeLabel.stringValue].filter { !$0.isEmpty }.joined(separator: ", "))
        toolTip = folder.path
        needsLayout = true
        needsDisplay = true
    }

    private var nameHeight: CGFloat { inSheet ? 18 : 21 }
    private var lineHeight: CGFloat { inSheet ? 15 : 18 }
    var preferredHeight: CGFloat {
        let hasMode = !modeLabel.stringValue.isEmpty && !modeLabel.isHidden
        return inSheet ? (hasMode ? 58 : 44) : (hasMode ? 69 : 56)
    }

    private var modeActions: [ItemMenu.Action] {
        [.init("Own copy per thread", "\(baseID).ownCopy", isOn: folder.mode == .ownCopy) { [weak self] in self?.onMode?(.ownCopy) },
         .init("Work right in it", "\(baseID).inPlace", isOn: folder.mode == .inPlace) { [weak self] in self?.onMode?(.inPlace) }]
    }

    /// The `···` menu, and the right-click.
    private func rowMenu() -> ItemMenu {
        var menu = ItemMenu()
        if isReadOnly { return menu }
        if !inSheet && !isRemote {
            menu.own.append(.action(.init("Show in Finder", "\(baseID).finder", isEnabled: !isMissing) { [weak self] in self?.onShowInFinder?() }))
            if isMissing { menu.own.append(.action(.init("Locate…", "\(baseID).locateItem") { [weak self] in self?.onLocate?() })) }
        }
        if folder.isGit {
            menu.own.append(.separator)
            menu.own += modeActions.map { .action($0) }
        }
        menu.delete = [.init(inSheet ? "Remove" : "Remove from Project", "\(baseID).remove") { [weak self] in self?.onDelete?() }]
        return menu
    }

    func menu() -> NSMenu { rowMenu().build() ?? NSMenu() }

    @objc private func morePressed() {
        menu().popUp(positioning: nil, at: NSPoint(x: moreButton.frame.minX, y: moreButton.frame.maxY + 2), in: self)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self))
    }

    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) { hovering = false }

    override func layout() {
        super.layout()
        let x: CGFloat = 36, top: CGFloat = modeButton.isHidden ? 6 : 8
        var right = bounds.width - 34
        moreButton.frame = NSRect(x: right + 4, y: modeButton.isHidden ? 10 : (bounds.height - 24) / 2, width: 24, height: 24)
        if !modeButton.isHidden {
            let size = modeButton.intrinsicContentSize
            modeButton.frame = NSRect(x: right - size.width, y: (bounds.height - size.height) / 2, width: size.width, height: size.height)
            right -= size.width + 8
        }
        nameLabel.frame = NSRect(x: x, y: top, width: max(0, right - x - 4), height: nameHeight)
        pathLabel.frame = NSRect(x: x, y: top + nameHeight, width: max(0, right - x - 4), height: lineHeight)
        if !modeLabel.stringValue.isEmpty {
            let locate = locateButton.isHidden ? 0 : locateButton.preferredWidth + 6
            let y = 6 + nameHeight + lineHeight
            modeLabel.frame = NSRect(x: x, y: y, width: right - x - 4 - locate, height: lineHeight)
            locateButton.frame = NSRect(x: right - locate + 2, y: y - 3, width: locate - 6, height: 20)
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        if hovering {
            ctx.addPath(ScribblePen.roughRoundedRect(bounds.insetBy(dx: 1, dy: 1), radius: 8, seed: AereTheme.seed(for: folder.path),
                                                     wobble: 0.35, outline: false).cgPath)
            ctx.setFillColor(AereTheme.Swatch.inkFaint.cgColor(dark: dark).copy(alpha: 0.16) ?? .clear)
            ctx.fillPath()
        }
        ctx.addPath(ScribbleGlyph.folder.path(in: CGRect(x: 10, y: 9, width: 18, height: 18), seed: AereTheme.seed(for: folder.name)))
        ctx.setStrokeColor((isMissing ? AereTheme.Swatch.warningText : AereTheme.Swatch.ink).cgColor(dark: dark))
        ctx.setLineWidth(1.4)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        ctx.strokePath()
    }
}

/// One "without asking" rule and its ×.
final class ProjectAllowedRowView: KeyedItemView {
    static let preferredHeight: CGFloat = 36
    let rule: ProjectContextView.Allowed
    private let label = ScribbleLabels.body("", size: 14, swatch: .ink)
    let revokeButton: ScribbleIconButton

    init(rule: ProjectContextView.Allowed) {
        self.rule = rule
        revokeButton = ScribbleIconButton(glyph: .close, identifier: "aere.context.allowed.\(rule.kind).revoke", label: "Take back “\(rule.name)”")
        super.init(itemID: rule.kind, kind: "rule")
        itemMenu = { [weak self] in
            ItemMenu(delete: [.init("Remove Permission", "aere.menu.allowed.revoke") { self?.onDelete?() }])
        }
        ScribbleLabels.identify(self, "aere.context.allowed.\(rule.kind)", label: rule.name)
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        label.stringValue = rule.name
        label.lineBreakMode = .byTruncatingTail
        revokeButton.target = self
        revokeButton.action = #selector(revokePressed)
        revokeButton.lineWidth = 1.3
        revokeButton.toolTip = "Ask again before doing this"
        [label, revokeButton].forEach(addSubview)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    @objc private func revokePressed() { onDelete?() }

    override func layout() {
        super.layout()
        revokeButton.frame = NSRect(x: bounds.width - 30, y: (bounds.height - 22) / 2, width: 22, height: 22)
        label.frame = NSRect(x: 10, y: (bounds.height - 19) / 2, width: bounds.width - 46, height: 19)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        ctx.addPath(CGPath(roundedRect: bounds, cornerWidth: 9, cornerHeight: 9, transform: nil))
        ctx.setFillColor(AereTheme.Swatch.field.cgColor(dark: dark))
        ctx.fillPath()
    }
}

// MARK: - New thread card

/// The card under the panel's +: "What should this thread do?", the agent chip (the project's agent for threads), Start. Return starts,
/// Esc closes it.
final class ProjectNewThreadCard: FlippedDrawnView, NSTextFieldDelegate {
    var onStart: ((AgentPaneAgentKind, String) -> Void)?
    var onCancel: (() -> Void)?
    let taskField = NSTextField(string: "")
    let agentChip = ProjectAgentChip(frame: .zero)
    let startButton = ScribbleNSButton.make("Start", identifier: "aere.threads.newThread.start", style: .primary, target: nil, action: nil)
    private let titleLabel = ScribbleLabels.body("New thread", size: 12, swatch: .inkSecondary, weight: .bold)
    private(set) var agents: [AgentPaneAgentKind] = []
    private(set) var agent: AgentPaneAgentKind?

    static let placeholder = "What should this thread do?"

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        ScribbleLabels.identify(self, "aere.threads.newThread.card", label: "New thread")
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        ScribbleLabels.makePlain(taskField, font: AereTheme.nsBodyFont(size: 13), multiline: true, placeholder: Self.placeholder)
        ScribbleLabels.identify(taskField, "aere.threads.newThread.task", label: Self.placeholder)
        taskField.delegate = self
        taskField.maximumNumberOfLines = 4
        taskField.lineBreakMode = .byWordWrapping
        taskField.cell?.wraps = true
        taskField.cell?.isScrollable = false
        agentChip.onChoose = { [weak self] kind in self?.choose(kind) }
        agentChip.agents = { [weak self] in self?.agents ?? [] }
        startButton.target = self
        startButton.action = #selector(startPressed)
        titleLabel.setAccessibilityElement(false)
        [titleLabel, taskField, agentChip, startButton].forEach(addSubview)
        refresh()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var mouseDownCanMoveWindow: Bool { false }
    /// A click on the card ends here. The list lies under it, and a release that nothing on the card took folded the
    /// group there (#2350).
    override func mouseDown(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) {}

    func prepare(agents: [AgentPaneAgentKind], chosen: AgentPaneAgentKind?) {
        self.agents = agents
        agent = chosen.flatMap { agents.contains($0) ? $0 : nil } ?? agents.first
        taskField.stringValue = ""
        refresh()
    }

    func choose(_ kind: AgentPaneAgentKind) {
        agent = kind
        refresh()
    }

    func fill(_ kind: AgentPaneAgentKind, task: String) {
        if agents.contains(kind) { agent = kind }
        taskField.stringValue = task
        taskField.currentEditor()?.selectedRange = NSRange(location: (task as NSString).length, length: 0)
        refresh()
    }

    var task: String { taskField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func refresh() {
        agentChip.show(agent)
        startButton.isEnabled = agent != nil && !task.isEmpty
        needsLayout = true
    }

    var preferredHeight: CGFloat { 136 }

    func controlTextDidChange(_ obj: Notification) { refresh() }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        // Leave all Return/modified-Return commands to AppKit while composing with an IME.
        guard !textView.hasMarkedText() else { return false }
        switch selector {
        case #selector(NSResponder.insertNewline(_:)):
            let flags = NSApp.currentEvent?.modifierFlags.intersection([.shift, .option, .command, .control]) ?? []
            if !flags.isDisjoint(with: [.shift, .option]), flags.isDisjoint(with: [.command, .control]) {
                textView.insertNewlineContinuingList()
                return true
            }
            startPressed()
            return true
        case #selector(NSResponder.insertNewlineIgnoringFieldEditor(_:)),  // ⌥Return
             #selector(NSResponder.insertLineBreak(_:)):
            textView.insertNewlineContinuingList()
            return true
        case #selector(NSResponder.cancelOperation(_:)):
            onCancel?()
            return true
        default:
            return false
        }
    }

    @objc func startPressed() {
        guard let agent, !task.isEmpty else { return }
        AgentPaneLastAgent.save(agent)
        onStart?(agent, task)
    }

    override func layout() {
        super.layout()
        let pad: CGFloat = 14
        let inner = bounds.width - 2 * pad - AereTheme.shadowOffset
        titleLabel.frame = NSRect(x: pad, y: 12, width: inner, height: 15)
        taskField.frame = NSRect(x: pad, y: 32, width: inner, height: 54)
        let bottom = bounds.height - AereTheme.shadowOffset - 12 - 28
        agentChip.frame = NSRect(x: pad - 2, y: bottom, width: min(inner - 90, agentChip.preferredWidth), height: 28)
        let size = startButton.intrinsicContentSize
        startButton.frame = NSRect(x: pad + inner - size.width + AereTheme.shadowOffset, y: bottom - 1, width: size.width, height: size.height)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        let face = NSRect(x: 1, y: 1, width: bounds.width - AereTheme.shadowOffset - 2, height: bounds.height - AereTheme.shadowOffset - 2)
        ScribbleCardPainter.drawCard(ctx, rect: face, seed: 117, dark: dark, radius: 10)
    }
}

/// The agent chip: the agent's logo and name and ▾; a click lists the agents.
final class ProjectAgentChip: FlippedDrawnView {
    var onChoose: ((AgentPaneAgentKind) -> Void)?
    var agents: () -> [AgentPaneAgentKind] = { [] }
    private let logo = AgentBrandLogoView(logo: nil, size: 14)
    private let label = ScribbleLabels.body("", size: 12, swatch: .ink, weight: .medium)
    private(set) var kind: AgentPaneAgentKind?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        ScribbleLabels.identify(self, "aere.threads.newThread.agent", label: "Agent")
        setAccessibilityElement(true)
        setAccessibilityRole(.popUpButton)
        logo.setAccessibilityElement(false)
        label.setAccessibilityElement(false)
        [logo, label].forEach(addSubview)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func show(_ kind: AgentPaneAgentKind?) {
        self.kind = kind
        logo.logo = kind.flatMap { AgentBrandLogo.forAgent($0.rawValue) }
        label.stringValue = kind.map { AereAgent(kind: $0).displayName } ?? "No agent set up"
        setAccessibilityValue(label.stringValue)
        needsLayout = true
        needsDisplay = true
    }

    var preferredWidth: CGFloat { ceil(label.attributedStringValue.size().width) + 8 + 14 + 6 + 22 }

    func menu() -> NSMenu {
        let menu = NSMenu()
        for kind in agents() {
            menu.addAction(AereAgent(kind: kind).displayName, "aere.threads.newThread.agent.\(kind.rawValue)") { [weak self] in
                self?.onChoose?(kind)
            }
            menu.items.last?.state = kind == self.kind ? .on : .off
        }
        return menu
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) {
        menu().popUp(positioning: nil, at: NSPoint(x: 0, y: bounds.maxY + 2), in: self)
    }
    override func accessibilityPerformPress() -> Bool {
        menu().popUp(positioning: nil, at: NSPoint(x: 0, y: bounds.maxY + 2), in: self)
        return true
    }

    override func layout() {
        super.layout()
        logo.frame = NSRect(x: 8, y: (bounds.height - 14) / 2, width: 14, height: 14)
        label.frame = NSRect(x: 28, y: (bounds.height - 16) / 2, width: max(0, bounds.width - 28 - 18), height: 16)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        ctx.addPath(ScribblePen.roughRoundedRect(bounds.insetBy(dx: 1, dy: 1), radius: bounds.height / 2, seed: 23, wobble: 0.35, outline: true).cgPath)
        ctx.setStrokeColor(AereTheme.Swatch.inkFaint.cgColor(dark: dark))
        ctx.setLineWidth(1.1)
        ctx.strokePath()
        let cx = bounds.width - 12, cy = bounds.midY
        ctx.move(to: CGPoint(x: cx - 3.5, y: cy - 1.5)); ctx.addLine(to: CGPoint(x: cx, y: cy + 2)); ctx.addLine(to: CGPoint(x: cx + 3.5, y: cy - 1.5))
        ctx.setStrokeColor(AereTheme.Swatch.inkSecondary.cgColor(dark: dark))
        ctx.setLineWidth(1.3)
        ctx.setLineCap(.round)
        ctx.strokePath()
    }
}
