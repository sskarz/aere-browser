//
//  AgentPluginMarketPage.swift
//  Aere Browser
//
//  (Plugins & Skills in Settings, 2026-12-29) From "Marketplace" in Settings ▸ Plugins & Skills:
//    `AgentPluginMarketPage` (`aere.settings.page.pluginMarket`)  what the chosen agent's own marketplaces have, as cards. For
//      OpenCode, which has none, the name of an npm package, and what npm says of it before it is added.
//    `AgentPluginPage` (`aere.settings.page.plugin`)  one plugin: a switch for each agent that can have it, what is in it, and
//      what it runs by itself. It can be added only once that is on the page.
//

import AppKit
import Foundation

final class AgentPluginMarketPage: SettingsFormView {
    static let step = 60

    let board: AgentPluginsBoard
    private let market: ProjectMarketplace
    let tabs = AgentPluginTabsView()
    let searchBox = ScribbleFieldBox(identifier: "aere.plugins.search", placeholder: "Search")
    let statusView = AgentPluginNoteView(identifier: "aere.plugins.status")
    let grid = AgentPluginGridView()
    /// OpenCode's
    let npmForm = AgentPluginFormView([("aere.plugins.npm", "Name on npm")], add: "Find", canCancel: false)
    private let npmGroup: SettingsGroupView
    private var package: AgentNpmPackage?
    private var limit = AgentPluginMarketPage.step
    private var search: Task<Void, Never>?
    private var found: [ProjectPluginListing] = []
    private var shown: AgentPaneAgentKind?

    convenience override init(frame: NSRect) { self.init(frame: frame, board: .shared, market: .shared) }

    init(frame: NSRect, board: AgentPluginsBoard, market: ProjectMarketplace) {
        self.board = board
        self.market = market
        npmGroup = SettingsGroupView([npmForm])
        super.init(frame: frame)
        ScribbleLabels.identify(self, "aere.settings.page.pluginMarket", label: "Marketplace")
        searchBox.frame.size = NSSize(width: 220, height: 34)
        searchBox.field.delegate = self
        tabs.onPick = { [weak self] in self?.pick($0) }
        grid.onOpen = { [weak self] listing in
            self?.board.detail = .init(listing: listing)
            self?.enclosing(AereSettingsTabsView.self)?.select("plugin")
        }
        grid.onMore = { [weak self] in
            self?.limit += Self.step
            self?.showCards()
        }
        npmForm.onAdd = { [weak self] texts in self?.find(npm: texts[0]) }
        setTop([tabs, statusView, grid])
        setGroups([npmGroup])
        board.watch(self) { [weak self] in self?.show() }
        show()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    private var kind: AgentPaneAgentKind { board.agent }
    override var pageTitle: String? { AgentPluginRules.hasMarketplace(kind) ? "Marketplace" : "Add a Plugin" }
    override var headerControls: [NSView] { AgentPluginRules.hasMarketplace(kind) ? [searchBox] : [] }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil { refresh() }
    }

    override func refresh() {
        guard window != nil, AereSettings.shared.agentsEnabled else { return }
        market.watch(self) { [weak self] in self?.look() }
        // (Tests give it their own lists.)
        if !AereLaunchOptions.current.isXCTestHost || ProjectMarketplace.testLists != nil { market.open() }
        board.loadOnce(kind)
        look()
    }

    private func pick(_ kind: AgentPaneAgentKind) {
        guard kind != board.agent else { return }
        limit = Self.step
        board.agent = kind
        board.loadOnce(kind)
    }

    /// Another agent, or what one has changed.
    private func show() {
        let isSame = shown == kind, hasMarket = AgentPluginRules.hasMarketplace(kind)
        shown = kind
        tabs.chosen = kind
        grid.isHidden = !hasMarket
        npmGroup.isHidden = hasMarket
        // (What was hidden while the page was laid out has no size yet.)
        if !isSame { npmForm.settingsHeightChanged() }
        if !hasMarket { statusView.words = "" }
        if isSame { return showCards() }
        enclosing(AereSettingsTabsView.self)?.headerChanged()
        look()
    }

    // MARK: Cards

    /// The marketplaces said something new, or what is typed changed.
    private func look() {
        search?.cancel()
        let cards = market.listings, typed = searchBox.field.stringValue, kind = kind
        guard AgentPluginRules.hasMarketplace(kind) else { return }
        // (Thousands of cards: not on the main thread.)
        search = Task { @MainActor [weak self] in
            let found = await AgentToolsFiles.offMain { AgentPluginMarketPage.found(cards, typed: typed, for: kind) }
            guard let self, !Task.isCancelled else { return }
            self.found = found
            self.showCards()
        }
    }

    /// What `kind` can add, in its own marketplace's words, the best known first. Without a word typed, Claude Code's wider directory stays out, as in a project's marketplace.
    nonisolated static func found(_ cards: [ProjectPluginListing], typed: String, for kind: AgentPaneAgentKind) -> [ProjectPluginListing] {
        ProjectPluginCatalog.found(cards.compactMap { AgentPluginRules.said($0, for: kind) }, typed: typed, filter: .popular, market: nil)
    }

    private func showCards() {
        guard AgentPluginRules.hasMarketplace(kind) else { return }
        let cards = Array(found.prefix(limit)), added = Set(cards.filter { board.plugin(of: $0, in: kind) != nil }.map(\.id))
        let name = AereAgent(kind: kind).displayName
        statusView.words = if market.isLoading { found.isEmpty ? "Reading \(name)’s marketplace…" : "" }
            else if market.listings.isEmpty { "Aere couldn’t read the marketplaces. Check your connection, then open this again." }
            else if found.isEmpty { searchBox.field.stringValue.isEmpty ? "Nothing here right now." : "Nothing here by that name." }
            else { "" }
        grid.show(cards, added: added, hasMore: found.count > limit)
    }

    /// (Tests) Waits for the cards.
    func settled() async { await search?.value }

    // MARK: npm

    private func find(npm typed: String) {
        if let problem = AgentPluginRules.problem(npm: typed) { return npmForm.say(problem) }
        npmForm.isBusy = true
        Task { @MainActor [weak self] in
            var problem = "", package: AgentNpmPackage?
            do { package = try await AgentNpmPackages.shared.find(typed) } catch { problem = error.localizedDescription }
            guard let self else { return }
            self.npmForm.isBusy = false
            self.npmForm.say(problem)
            if let package { self.show(package) }
        }
    }

    private func show(_ package: AgentNpmPackage) {
        self.package = package
        let has = board.look(.opencode).setup.plugins.contains { $0.slug == package.name }
        let add = ScribbleNSButton.flat(has ? "Added" : "Add to OpenCode", identifier: "aere.plugins.npm.add", style: .primary, target: self, action: #selector(addPackage))
        add.isEnabled = !has
        let notes = [package.summary, [package.maker.map { "By \($0)" } ?? "", "Version \(package.version)"].filter { !$0.isEmpty }.joined(separator: " · ")].filter { !$0.isEmpty }.map { SettingsText.note($0) }
        let runs = SettingsText.note("Runs its own code in every OpenCode chat.")
        runs.textColor = AereTheme.Swatch.warningText.nsColor
        ScribbleLabels.identify(runs, "aere.plugins.npm.runs")
        npmGroup.setBlocks([npmForm, SettingsRowView(rowID: "aere.plugins.npm.found", label: package.name, notes: notes + [runs], controls: [add])])
    }

    @objc private func addPackage(_ sender: ScribbleNSButton) {
        guard let package, sender.isEnabled, AereSettings.shared.agentsEnabled else { return }
        sender.isEnabled = false
        sender.title = "Adding…"
        sender.superview?.needsLayout = true
        board.add(npm: package, onProblem: { [weak self] problem in
            self?.npmForm.say(problem)
            if package == self?.package { self?.show(package) }
        }, then: { [weak self] in
            if package == self?.package { self?.show(package) }
        })
    }
}

extension AgentPluginMarketPage: NSTextFieldDelegate {
    func controlTextDidChange(_ notification: Notification) {
        limit = Self.step
        look()
    }

    /// Return opens the first of what was typed.
    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        guard selector == #selector(NSResponder.insertNewline(_:)), !control.stringValue.isEmpty, let search else { return false }
        let typed = control.stringValue
        Task { @MainActor [weak self] in
            await search.value
            guard let self, self.window != nil, self.searchBox.field.stringValue == typed else { return }
            self.grid.cards.first?.onOpen?()
        }
        return true
    }
}

// MARK: - One plugin

final class AgentPluginPage: SettingsFormView {
    let board: AgentPluginsBoard
    private let market = ProjectMarketplace.shared
    private let head = AgentPluginHeadView()
    private let useGroup = SettingsGroupView("Use it in every chat of", [])
    private let insideGroup = SettingsGroupView("What’s in it", [])
    private(set) var inside: AgentPluginInside?
    /// The scripts that are unfolded, by the first agent that has them.
    private var unfolded: Set<AgentPaneAgentKind> = []

    /// What the rows say now: they are made again only when that changes.
    private struct Shown: Equatable {
        enum Use: Equatable { case on, off, add, adding, loading, blocked(String), update, updating }
        var uses: [String]
        var insides: [String]
    }
    private var shown: Shown?

    convenience override init(frame: NSRect) { self.init(frame: frame, board: .shared) }

    init(frame: NSRect, board: AgentPluginsBoard) {
        self.board = board
        super.init(frame: frame)
        ScribbleLabels.identify(self, "aere.settings.page.plugin", label: "Plugin")
        setTop([head])
        setGroups([useGroup, insideGroup])
        board.watch(self) { [weak self] in self?.show() }
        observer = NotificationCenter.default.addObserver(forName: AereSettings.didChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.wasOn != AereSettings.shared.agentsEnabled else { return }
                self.wasOn.toggle()
                if self.wasOn { self.refresh() } else { self.clear() }
            }
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    isolated deinit {
        inside?.close()
        observer.map(NotificationCenter.default.removeObserver)
    }

    private var observer: NSObjectProtocol?
    private var wasOn = AereSettings.shared.agentsEnabled

    override var pageTitle: String? { board.detail?.listing.name }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil { return refresh() }
        inside?.close()
        inside = nil
        shown = nil
    }

    /// Agents are off: nothing is read, and nothing here can be pressed.
    private func clear() {
        inside?.close()
        inside = nil
        shown = nil
        for group in [useGroup, insideGroup] {
            group.setBlocks([])
            group.isHidden = true
        }
    }

    override func refresh() {
        guard window != nil else { return }
        guard AereSettings.shared.agentsEnabled else { return clear() }
        AgentPluginsBoard.kinds.forEach(board.loadOnce)
        market.watch(self) { [weak self] in self?.show() }
        show()
    }

    /// The agents whose plugins are being read may have it: their own files are looked at then, so everything waits for them.
    private var isRead: Bool { AgentPluginsBoard.kinds.allSatisfy { ![.idle, .loading].contains(board.look($0).phase) } }

    private func show() {
        guard window != nil, AereSettings.shared.agentsEnabled, var detail = board.detail else { return }
        // (The page was opened before the marketplaces were read.)
        if detail.listing.offers.isEmpty, let own = detail.own, let plugin = board.plugin(of: detail, in: own), let listing = board.listing(of: plugin, in: own) {
            detail.listing = listing
            // (Which shows it.)
            board.detail = detail
            return
        }
        if inside?.detail != detail {
            inside?.close()
            inside = nil
            unfolded = []
            head.show(detail.listing)
            enclosing(AereSettingsTabsView.self)?.headerChanged()
        }
        let has = Dictionary(uniqueKeysWithValues: AgentPluginsBoard.kinds.compactMap { kind in board.plugin(of: detail, in: kind).map { (kind, $0) } })
        let updates = Set(has.filter { board.hasUpdate($0.value, in: $0.key) }.map(\.key))
        // (The marketplaces came after the page: what is in the newer version is what counts.)
        if let old = inside, !updates.isSubset(of: old.updates) {
            old.close()
            inside = nil
        }
        if let inside {
            for kind in AgentPluginsBoard.kinds where !updates.contains(kind) && board.look(kind).phase == .ready { inside.look(again: kind, has: has[kind]) }
        }
        if inside == nil, isRead {
            let new = AgentPluginInside(detail, has: has, updates: updates)
            new.onChange = { [weak self] in self?.showRows(detail) }
            inside = new
        }
        showRows(detail)
    }

    private func problem(_ words: String) { ItemUndoToast.say(words, in: window) }

    private func use(_ kind: AgentPaneAgentKind, _ detail: AgentPluginsBoard.Detail) -> Shown.Use? {
        switch board.look(kind).phase {
        case .ready: break
        case .failed(let why): return .blocked(why)
        case .idle, .loading, .missing: return nil
        }
        if let plugin = board.plugin(of: detail, in: kind) {
            let item = AgentPluginItem.plugin(plugin)
            if board.hasUpdate(plugin, in: kind) {
                if board.look(kind).busy[item.id] != nil { return .updating }
                // (npm's say nothing of what is in them: they always run their own code.)
                if kind == .opencode { return .update }
                switch inside?.states[kind] {
                case .ready?: return .update
                case .failed(let why)?: return .blocked(why)
                default: return .loading
                }
            }
            return board.isOn(item, in: kind) == true ? .on : .off
        }
        guard AgentPluginRules.offer(detail.listing, for: kind) != nil else { return nil }
        if board.isAdding(detail.listing, to: kind) { return .adding }
        switch inside?.states[kind] {
        case .ready?: return .add
        case .failed(let why)?: return .blocked(why)
        default: return .loading
        }
    }

    private func showRows(_ detail: AgentPluginsBoard.Detail) {
        let kinds = AgentPluginsBoard.kinds.filter { board.look($0).phase != .missing }, uses = kinds.map { use($0, detail) }
        let contents = inside?.contents ?? []
        let now = Shown(uses: zip(kinds, uses).map { kind, use in
            let isOn = board.plugin(of: detail, in: kind).flatMap { board.isOn(.plugin($0), in: kind) }
            return "\(kind.rawValue) \(use.map { "\($0)" } ?? "\(board.look(kind).phase)") \(isOn.map { "\($0)" } ?? "-")"
        },
                        insides: contents.map { "\($0.kinds) \($0.contents)" } + [unfolded.map(\.rawValue).sorted().joined(), "\(inside?.isLoading ?? true)"])
        guard now != shown else { return }
        shown = now
        let old = (useGroup.blocks + insideGroup.blocks).compactMap { $0 as? SettingsRowView }
        let focused = old.first { row in (window?.firstResponder as? NSView)?.isDescendant(of: row) ?? false }?.rowID
        useGroup.setBlocks(zip(kinds, uses).map { row(for: $0, $1, detail) })
        var insides = rows(contents)
        if board.plugin(of: detail, in: .opencode)?.marketplace == "npm" {
            let row = SettingsRowView(rowID: "aere.plugins.inside.npm", label: "Runs its own code in every OpenCode chat")
            row.label.textColor = AereTheme.Swatch.warningText.nsColor
            insides.append(row)
        }
        insideGroup.setBlocks(insides)
        insideGroup.isHidden = insides.isEmpty
        useGroup.isHidden = useGroup.blocks.isEmpty
        let new = (useGroup.blocks + insideGroup.blocks).compactMap { $0 as? SettingsRowView }
        if let focused, let control = new.first(where: { $0.rowID == focused })?.controls.last(where: { $0.acceptsFirstResponder }) { window?.makeFirstResponder(control) }
    }

    private func row(for kind: AgentPaneAgentKind, _ use: Shown.Use?, _ detail: AgentPluginsBoard.Detail) -> SettingsRowView {
        let agent = AereAgent(kind: kind), id = "aere.plugins.use.\(kind.rawValue)"
        var notes: [NSTextField] = [], controls: [NSView] = []
        func toggle(_ isOn: Bool) -> ScribbleToggle {
            let toggle = ScribbleToggle(identifier: id + ".switch", label: agent.displayName, isOn: isOn, target: self, action: #selector(switched(_:)))
            toggle.look = .onOff
            toggle.tag = AgentPluginsBoard.kinds.firstIndex(of: kind) ?? 0
            return toggle
        }
        func button(_ title: String, _ action: Selector, isEnabled: Bool = true) -> ScribbleNSButton {
            let button = ScribbleNSButton.flat(title, identifier: id + ".button", style: isEnabled ? .primary : .secondary, target: self, action: action)
            button.setAccessibilityLabel("\(title) \(agent.displayName)")
            button.tag = AgentPluginsBoard.kinds.firstIndex(of: kind) ?? 0
            button.isEnabled = isEnabled
            return button
        }
        let isOn = board.plugin(of: detail, in: kind).flatMap { board.isOn(.plugin($0), in: kind) } ?? true
        switch use {
        case .on?: controls = [toggle(true)]
        case .off?: controls = [toggle(false)]
        case .add?: controls = [button("Add", #selector(addPressed(_:)))]
        case .adding?: controls = [button("Adding…", #selector(addPressed(_:)), isEnabled: false)]
        case .loading?:
            controls = [button("Looking inside…", #selector(addPressed(_:)), isEnabled: false)]
            if board.plugin(of: detail, in: kind) != nil { controls.append(toggle(isOn)) }
        case .update?: controls = [button("Update", #selector(updatePressed(_:))), toggle(isOn)]
        case .updating?: controls = [button("Updating…", #selector(updatePressed(_:)), isEnabled: false), toggle(isOn)]
        case .blocked(let why)?:
            let note = SettingsText.note(why)
            note.textColor = AereTheme.Swatch.warningText.nsColor
            notes = [note]
            if board.plugin(of: detail, in: kind) != nil { controls = [toggle(isOn)] }
        case nil:
            let isWaiting = [.idle, .loading].contains(board.look(kind).phase)
            controls = isWaiting ? [] : [AgentPluginWordsView("Not for \(agent.displayName)")]
        }
        return SettingsRowView(rowID: id, label: agent.displayName, notes: notes, controls: controls, leading: AgentBrandLogoView(logo: agent.logo, size: 20))
    }

    /// What it brings, where its tools are, the keys it needs, and what it runs by itself. Agents may take it from different
    /// places: then each one's is there, with the agent's name.
    private func rows(_ contents: [(contents: ProjectPluginContents, kinds: [AgentPaneAgentKind])]) -> [SettingsRowView] {
        contents.flatMap { found, kinds -> [SettingsRowView] in
            let id = "aere.plugins.inside.\(kinds[0].rawValue)", names = kinds.map { AereAgent(kind: $0).displayName }.formatted(.list(type: .and))
            func notes(_ lines: [String]) -> [NSTextField] { ((contents.count > 1 ? ["For \(names)"] : []) + lines).filter { !$0.isEmpty }.map { SettingsText.note($0) } }
            let brings = ProjectPluginWords.brings(found)
            var rows = [SettingsRowView(rowID: id + ".brings", label: brings.isEmpty ? "Tools" : brings, notes: notes([ProjectPluginWords.places(found)]))]
            if let others = ProjectPluginWords.others(found) { rows.append(SettingsRowView(rowID: id + ".others", label: others, notes: notes([]))) }
            if let apps = ProjectPluginWords.apps(found) { rows.append(SettingsRowView(rowID: id + ".apps", label: apps, notes: notes([]))) }
            let keys = found.keyNames.map { ProjectPluginWords.ask($0, in: found) }
            if !keys.isEmpty { rows.append(SettingsRowView(rowID: id + ".keys", label: "Needs \(keys.formatted(.list(type: .and)))", notes: notes([]))) }
            if let times = ProjectPluginWords.times(found) {
                let isOpen = unfolded.contains(kinds[0]), button = ScribbleNSButton.flat(isOpen ? "Hide" : "See It", identifier: id + ".see", target: self, action: #selector(seePressed(_:)))
                button.tag = AgentPluginsBoard.kinds.firstIndex(of: kinds[0]) ?? 0
                let row = SettingsRowView(rowID: id + ".runs", label: "Runs a script by itself", notes: notes([times.prefix(1).uppercased() + times.dropFirst()]), controls: [button],
                                          detail: isOpen ? AgentPluginScriptView(ProjectPluginWords.runs(found)) : nil)
                row.label.textColor = AereTheme.Swatch.warningText.nsColor
                rows.append(row)
            }
            return rows
        }
    }

    private func kind(_ sender: NSControl) -> AgentPaneAgentKind { AgentPluginsBoard.kinds[sender.tag] }

    @objc private func switched(_ sender: ScribbleToggle) {
        let kind = kind(sender)
        guard let detail = board.detail, let plugin = board.plugin(of: detail, in: kind) else { return }
        board.turn(sender.isOn, .plugin(plugin), in: kind) { [weak self] in self?.problem($0) }
    }

    @objc private func addPressed(_ sender: ScribbleNSButton) {
        guard let inside else { return }
        board.add(inside, to: kind(sender)) { [weak self] in self?.problem($0) }
    }

    @objc private func updatePressed(_ sender: ScribbleNSButton) {
        let kind = kind(sender)
        guard let detail = board.detail, let plugin = board.plugin(of: detail, in: kind) else { return }
        let task = board.update(plugin, in: kind, to: kind == .opencode ? nil : inside?.download(for: kind)) { [weak self] in self?.problem($0) }
        if let task { inside?.hold(for: task) }
    }

    @objc private func seePressed(_ sender: ScribbleNSButton) {
        unfolded.formSymmetricDifference([kind(sender)])
        board.detail.map(showRows)
    }
}

/// A few quiet words where a row's switch would be.
final class AgentPluginWordsView: FlippedDrawnView {
    private let label: NSTextField

    init(_ words: String) {
        label = ScribbleLabels.body(words, size: 12, swatch: .settingsInkSecondary)
        super.init(frame: .zero)
        addSubview(label)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var intrinsicContentSize: NSSize { let size = label.fittingSize; return NSSize(width: ceil(size.width) + 2, height: ceil(size.height)) }

    override func layout() {
        super.layout()
        label.frame = bounds
    }
}
