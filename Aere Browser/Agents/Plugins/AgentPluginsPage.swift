//
//  AgentPluginsPage.swift
//  Aere Browser
//
//  (Plugins & Skills in Settings, 2026-12-29, Sanskar's pick "One page for each agent") Settings ▸ Plugins & Skills: what each
//  agent has for all of its chats (`AgentPluginsBoard`).
//    `aere.settings.page.plugins`   the page; the agents across the top, then Plugins, Skills, Helper agents, Instructions
//    `aere.plugins.add`             "+": something of the person's own
//    `aere.plugins.market`          "Marketplace": the agent's own (`AgentPluginMarketPage`)
//    `aere.plugins.notice`          instead of the lists: the agent is being read, isn't here, or couldn't be read
//  A plugin, a tool the person connected and an app of the agent's account are one list: all of them give the agent something
//  to work with, and the line under each name says what, or where it is from.
//

import AppKit
import Foundation

/// The words and pictures of a row.
@MainActor
enum AgentPluginRowWords {
    static func look(_ item: AgentPluginItem, in kind: AgentPaneAgentKind, _ board: AgentPluginsBoard) -> AgentPluginRowView.Look {
        let listing: ProjectPluginListing? = if case .plugin(let plugin) = item { board.listing(of: plugin, in: kind) } else { nil }
        var look = AgentPluginRowView.Look(name: item.name, line: "", picture: .glyph(.puzzle), isOn: board.isOn(item, in: kind))
        look.isBusy = board.look(kind).busy[item.id] != nil
        switch item {
        case .plugin(let plugin):
            look.name = listing?.name ?? plugin.name
            look.line = firstSentence(plugin.summary.isEmpty ? listing?.summary ?? "" : plugin.summary)
            let logo = listing?.logo
                ?? ProjectPluginIcons.permittedLogo(ProjectMarketplace.shared.bundledLogo(for: look.name), allowWebFetch: true)
                ?? ProjectPluginIcons.permittedLogo(ProjectMarketplace.shared.bundledLogo(for: plugin.name), allowWebFetch: true)
                ?? ProjectPluginIcons.faviconLogo(forHomepage: listing?.homepage)
                ?? ProjectPluginIcons.faviconLogo(forName: look.name)
            look.picture = .plugin(name: look.name, logo: logo)
            look.opens = true
            if board.hasUpdate(plugin, in: kind) { look.action = .update }
        case .server(let server):
            look.name = ProjectPluginCatalog.title(item.name)
            look.line = server.scope == .account ? "From your Claude account" : "Added by you"
            let allowWeb = ProjectPluginIcons.mayFetchWebLogo(forServerTarget: server.target, isRemote: server.isRemote, scope: server.scope)
            let allowAccountNameFallback = allowWeb && server.scope == .account
            // Name-based bundled/favicon lookups require both `scope == .account` and `allowWeb` (remote + empty placeholder or approved HTTPS host).
            // Non-account approved remote endpoints still match marketplace listings by name, then fall back only to their verified endpoint favicon.
            let logo = ProjectPluginIcons.permittedLogo(namesake(look.name), allowWebFetch: allowWeb)
                ?? (allowAccountNameFallback ? ProjectPluginIcons.permittedLogo(ProjectMarketplace.shared.bundledLogo(for: look.name), allowWebFetch: true) : nil)
                ?? (allowWeb ? ProjectPluginIcons.faviconLogo(forServerTarget: server.target, isRemote: server.isRemote) : nil)
                ?? (allowAccountNameFallback ? ProjectPluginIcons.faviconLogo(forName: look.name) : nil)
            look.picture = .plugin(name: look.name, logo: logo)
            if case .failed(let why) = server.status, look.isOn == true {
                look.line = why.map { "Couldn’t connect: \($0)" } ?? "Couldn’t connect"
                look.isProblem = true
            }
        case .skill(let skill):
            look.line = firstSentence(skill.summary)
            look.picture = .glyph(.reader)
            look.others = AgentPluginsBoard.kinds.filter { $0 != kind && skill.sharedWith.contains(AereAgent(kind: $0).displayName) }.compactMap { AereAgent(kind: $0).logo }
        case .extra(let extra):
            look.line = firstSentence(extra.line)
            switch extra.kind {
            case .app:
                let logo = ProjectPluginIcons.permittedLogo(namesake(extra.name), allowWebFetch: true)
                    ?? ProjectPluginIcons.permittedLogo(ProjectMarketplace.shared.bundledLogo(for: extra.name), allowWebFetch: true)
                    ?? ProjectPluginIcons.faviconLogo(forName: extra.name)
                (look.line, look.picture) = ("From ChatGPT", .plugin(name: extra.name, logo: logo))
            case .command: look.picture = .glyph(.terminal)
            case .helper: look.picture = .glyph(.agent)
            case .instructions:
                look.picture = .glyph(.note)
                look.opens = true
            }
        }
        if board.signIn(item, in: kind) != nil {
            look.action = .signIn
            if board.look(kind).signingIn.contains(item.id) { look.isBusy = true }
        }
        return look
    }

    /// The marketplaces' picture of a plugin with this name (exact match first, then normalized name or slug without MCP/server suffixes).
    static func namesake(_ name: String, in listings: [ProjectPluginListing]? = nil) -> String? {
        let pool = (listings ?? ProjectMarketplace.shared.listings).filter { $0.logo != nil }
        if let exact = pool.first(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame })?.logo {
            return exact
        }
        let key = ProjectPluginIcons.normalizedName(name)
        guard !key.isEmpty else { return nil }
        return pool.first {
            ProjectPluginIcons.normalizedName($0.name) == key || ProjectPluginIcons.normalizedName($0.id) == key
        }?.logo
    }

    /// A skill's description tells the agent when to use it, over many lines: its first sentence tells the person what it is.
    static func firstSentence(_ text: String) -> String {
        let line = text.split(whereSeparator: { $0.isWhitespace || $0.isNewline }).joined(separator: " ")
        guard let end = line.range(of: ". ") else { return line.hasSuffix(".") && !line.hasSuffix("..") ? String(line.dropLast()) : line }
        return String(line[..<end.lowerBound])
    }
}

final class AgentPluginsPage: SettingsFormView {
    let board: AgentPluginsBoard
    let tabs = AgentPluginTabsView()
    let plusButton = ScribbleIconButton(glyph: .plus, identifier: "aere.plugins.add", label: "Add your own")
    let marketButton: ScribbleNSButton
    private(set) var form: AgentPluginFormView?
    private var formGroup: SettingsGroupView?
    private let noticeGroup = SettingsGroupView([])
    private var notice: Notice?
    let list = KeyedItemList(markIdentifier: "aere.plugins.focusMark")
    private let pluginsGroup = SettingsGroupView("Plugins", [])
    private let skillsGroup = SettingsGroupView("Skills", [])
    private let helpersGroup = SettingsGroupView("Helper agents", [])
    private let instructionsGroup = SettingsGroupView([])
    /// The agent whose rows are on the page.
    private var shown: AgentPaneAgentKind?
    private var observer: NSObjectProtocol?
    private var settling: InkSettle?
    /// Claude Code's plugins are being looked at, to bring them over.
    private(set) var bringing: Task<Void, Never>?
    /// (Tests) The folder "Your Own Skill…" picks instead of an open panel.
    static var testSkillPick: URL?

    private enum Notice: Equatable { case off, loading, missing, failed(String), empty }

    convenience override init(frame: NSRect) { self.init(frame: frame, board: .shared) }

    init(frame: NSRect, board: AgentPluginsBoard) {
        self.board = board
        marketButton = .flat("Marketplace", identifier: "aere.plugins.market", style: .primary, target: nil, action: nil)
        super.init(frame: frame)
        ScribbleLabels.identify(self, "aere.settings.page.plugins", label: "Plugins & Skills")
        plusButton.target = self
        plusButton.action = #selector(plusPressed)
        marketButton.target = self
        marketButton.action = #selector(marketPressed)
        tabs.onPick = { [weak self] in self?.pick($0) }
        setTop([tabs])
        setGroups([noticeGroup, pluginsGroup, skillsGroup, helpersGroup, instructionsGroup])
        // (A group's heading shows even over nothing.)
        [pluginsGroup, skillsGroup, helpersGroup, instructionsGroup].forEach { $0.isHidden = true }
        board.watch(self) { [weak self] in self?.show() }
        observer = NotificationCenter.default.addObserver(forName: AereSettings.didChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.agentsMayHaveChanged() }
        }
        show()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    isolated deinit { observer.map(NotificationCenter.default.removeObserver) }

    override var headerControls: [NSView] { [plusButton, marketButton] }

    private var kind: AgentPaneAgentKind { board.agent }
    private var name: String { AereAgent(kind: kind).displayName }

    // MARK: Reading

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil { refresh() }
    }

    /// The page is on screen (again): what the person did in a terminal meanwhile shows too.
    override func refresh() {
        guard window != nil else { return }
        read()
        show()
    }

    private func read() {
        guard AereSettings.shared.agentsEnabled else { return }
        board.load(kind)
        // (For what is new in them, and the plugins' pictures.)
        if !AereLaunchOptions.current.isXCTestHost || ProjectMarketplace.testLists != nil { ProjectMarketplace.shared.load() }
        ProjectMarketplace.shared.watch(self) { [weak self] in self?.show() }
    }

    private var wasOn = AereSettings.shared.agentsEnabled
    private func agentsMayHaveChanged() {
        guard AereSettings.shared.agentsEnabled != wasOn else { return }
        wasOn = AereSettings.shared.agentsEnabled
        refresh()
    }

    private func pick(_ kind: AgentPaneAgentKind) {
        guard kind != board.agent else { return }
        closeForm()
        board.agent = kind
        read()
    }

    private func checkModules() {
        let modules = board.look(.opencode).setup.plugins.filter { $0.marketplace == "npm" && $0.version != nil }.map(\.slug)
        guard kind == .opencode, !modules.isEmpty, !AereLaunchOptions.current.isXCTestHost || AgentNpmPackages.testAnswer != nil else { return }
        Task { @MainActor [weak self] in if await AgentNpmPackages.shared.check(modules) { self?.show() } }
    }

    // MARK: Showing

    private func show() {
        let look = board.look(kind), isNew = shown != kind, isOn = AereSettings.shared.agentsEnabled
        shown = kind
        tabs.chosen = kind
        marketButton.title = AgentPluginRules.hasMarketplace(kind) ? "Marketplace" : "Add a Plugin"
        marketButton.setAccessibilityLabel(marketButton.title)
        let canChange = isOn && look.phase == .ready
        plusButton.isEnabled = canChange
        marketButton.isEnabled = canChange
        enclosing(AereSettingsTabsView.self)?.needsLayout = true
        let isReady = canChange
        let plugins = isReady ? board.pluginItems(kind) : [], skills = isReady ? board.skillItems(kind) : [], helpers = isReady ? board.helperItems(kind) : []
        let instructions = isReady ? board.instructions(kind).map { [AgentPluginItem.extra($0)] } ?? [] : []
        let notice: Notice? = switch look.phase {
        case _ where !isOn: .off
        case .idle, .loading: .loading
        case .missing: .missing
        case .failed(let why): .failed(why)
        case .ready: plugins.isEmpty && skills.isEmpty && helpers.isEmpty ? .empty : nil
        }
        show(notice: notice)
        // Its rows, kept while their item stays.
        let known = Dictionary(list.items.compactMap { $0 as? AgentPluginRowView }.map { ($0.itemID, $0) }, uniquingKeysWith: { first, _ in first })
        var fresh: [AgentPluginRowView] = []
        func rows(_ items: [AgentPluginItem], _ part: String) -> [AgentPluginRowView] {
            items.map { item in
                let id = kind.rawValue + "/" + item.id, words = AgentPluginRowWords.look(item, in: kind, board)
                let row: AgentPluginRowView
                if let old = known[id], !isNew {
                    row = old
                    row.show(words)
                } else {
                    row = AgentPluginRowView(itemID: id, kind: kind.rawValue + "/" + part, look: words)
                    fresh.append(row)
                }
                wire(row, item)
                return row
            }
        }
        let parts = [(pluginsGroup, rows(plugins, "plugin")), (skillsGroup, rows(skills, "skill")), (helpersGroup, rows(helpers, "helper")), (instructionsGroup, rows(instructions, "instructions"))]
        let all = parts.flatMap(\.1)
        if all.map(ObjectIdentifier.init) != list.items.map(ObjectIdentifier.init) {
            list.update {
                for (group, rows) in parts {
                    group.setBlocks(rows)
                    group.isHidden = rows.isEmpty
                }
                return all
            }
            enclosing(AereSettingsTabsView.self)?.layoutSubtreeIfNeeded()
            fadeIn(fresh)
        }
        if isReady { checkModules() }
    }

    private func fadeIn(_ rows: [AgentPluginRowView]) {
        guard window != nil, !rows.isEmpty, let run = InkSettle(in: self) else { return }
        run.take(over: settling)
        rows.filter { !$0.visibleRect.isEmpty }.forEach { run.fadeIn($0) }
        settling = run
        run.start()
    }

    private func show(notice new: Notice?) {
        guard new != notice || new == .loading || new == .missing else { return }
        notice = new
        guard let new else { return noticeGroup.setBlocks([]) }
        func row(_ words: String, _ button: (title: String, action: Selector)? = nil) -> SettingsRowView {
            let row = SettingsRowView(rowID: "aere.plugins.notice", label: words,
                                      controls: button.map { [ScribbleNSButton.flat($0.title, identifier: "aere.plugins.notice.button", target: self, action: $0.action)] } ?? [])
            ScribbleLabels.identify(row.label, "aere.plugins.notice", label: words)
            return row
        }
        let shown = switch new {
        case .off: row("Agents are off.", ("Turn On…", #selector(agentsPressed)))
        case .loading: row("Asking \(name)…")
        case .missing: row("\(name) isn’t on this Mac.", ("Set It Up…", #selector(agentsPressed)))
        case .failed(let why): row(why, ("Try Again", #selector(againPressed)))
        case .empty: row("\(name) has no plugins or skills yet.")
        }
        noticeGroup.setBlocks([shown])
    }

    @objc private func agentsPressed() { enclosing(AereSettingsTabsView.self)?.select("agents") }
    @objc private func againPressed() { board.load(kind) }

    // MARK: Rows

    private func say(_ words: String) { ItemUndoToast.say(words, in: window) }

    private func wire(_ row: AgentPluginRowView, _ item: AgentPluginItem) {
        let kind = kind, board = board
        row.onSwitch = { [weak self] isOn in board.turn(isOn, item, in: kind) { self?.say($0) } }
        row.onAction = { [weak self] action in
            switch action {
            case .update: self?.update(item)
            case .signIn: self?.signIn(item)
            }
        }
        var isInstructions = false
        switch item {
        case .plugin(let plugin): row.onOpen = { [weak self] in self?.open(plugin) }
        case .extra(let extra) where extra.kind == .instructions:
            isInstructions = true
            row.onOpen = { [weak self] in self?.edit(extra) }
        // (With Return or a double-click: a row that opens nothing in Aere doesn't look pressable.)
        default: row.onOpen = AgentPluginsBoard.files(of: item).map { files in { AgentPluginLinks.show(files) } }
        }
        row.moreButton.isHidden = isInstructions
        row.onDelete = board.canRemove(item) ? { [weak self, weak row] in if let row { self?.remove(item, at: row) } } : nil
        row.itemMenu = { [weak self, weak row] in row.flatMap { self?.menu(for: item, $0) } ?? ItemMenu() }
    }

    func menu(for item: AgentPluginItem, _ row: AgentPluginRowView) -> ItemMenu {
        var menu = ItemMenu()
        let id = row.baseID, kind = kind, board = board
        func own(_ title: String, _ name: String, _ action: @escaping () -> Void) { menu.own.append(.action(.init(title, "\(id).\(name)", action))) }
        switch item {
        case .plugin(let plugin):
            menu.open = [.init("Details…", "\(id).open") { [weak self] in self?.open(plugin) }]
        case .server(let server):
            own("Check Again", "check") { board.load(kind) }
            if let page = accountPage(of: item) { own("Open \(page.name)…", "account") { AgentPluginLinks.open(page.url) } }
            if board.signIn(item, in: kind) == nil, server.isRemote, server.status == .connected { own("Sign In Again…", "signIn") { [weak self] in self?.signIn(item, server) } }
        case .skill, .extra:
            if let page = accountPage(of: item) { own("Open \(page.name)…", "account") { AgentPluginLinks.open(page.url) } }
            if let files = AgentPluginsBoard.files(of: item) {
                if case .extra(let extra) = item, extra.kind == .instructions { menu.open = [.init("Open", "\(id).open") { [weak self] in self?.edit(extra) }] }
                own("Show in Finder", "finder") { AgentPluginLinks.show(files) }
            }
        }
        if board.canMove(item, of: kind) {
            let projects = AereProjects.allOpen(), submenu = NSMenu()
            for project in projects {
                submenu.addAction(project.name, "\(id).move.\(project.id.uuidString)") { [weak self] in self?.move(item, to: project) }
            }
            if !projects.isEmpty { menu.own.append(.submenu(title: "Only in a Project", identifier: "\(id).move", submenu)) }
        }
        if board.canRemove(item) {
            let asks = AgentPluginsBoard.files(of: item) == nil
            menu.delete = [.init(asks ? "Remove…" : "Move to Trash", "\(id).remove") { [weak self, weak row] in if let row { self?.remove(item, at: row) } }]
        }
        return menu
    }

    /// Where the person connects and disconnects what is in the agent's account, and not on this Mac.
    private func accountPage(of item: AgentPluginItem) -> (name: String, url: URL)? {
        switch item {
        case .server(let server) where server.scope == .account && kind == .claude: ("claude.ai", URL(string: "https://claude.ai/customize/connectors")!)
        case .extra(let extra) where extra.kind == .app: ("ChatGPT", URL(string: "https://chatgpt.com/apps")!)
        default: nil
        }
    }

    private func open(_ plugin: AgentPlugin) {
        board.open(plugin, of: kind)
        enclosing(AereSettingsTabsView.self)?.select("plugin")
    }

    private func edit(_ extra: AgentExtra) {
        guard let file = extra.file else { return }
        do { try AgentPluginLinks.edit(file) } catch { say(error.localizedDescription) }
    }

    private func update(_ item: AgentPluginItem) {
        guard case .plugin(let plugin) = item else { return }
        // (A newer version may run other things by itself: its page says what.)
        if kind == .opencode { board.update(plugin, in: kind) { [weak self] in self?.say($0) } } else { open(plugin) }
    }

    private func signIn(_ item: AgentPluginItem) { board.signIn(item, in: kind).map { signIn(item, $0) } }

    private func signIn(_ item: AgentPluginItem, _ server: AgentToolsServer) {
        board.signIn(item, to: server, in: kind) { [weak self] in self?.say($0) }
    }

    private func remove(_ item: AgentPluginItem, at row: AgentPluginRowView) {
        let kind = kind, name = row.look.name, agent = AereAgent(kind: kind).displayName, board = board
        guard AgentPluginsBoard.files(of: item) != nil else {
            // (The list may be made again while the question is up, and another agent chosen: both were taken down here.)
            return ItemDeleteConfirm.ask("Remove \(name) from \(agent)?", identifier: "aere.plugins.removeAsk", deleteTitle: "Remove", at: row) { [weak self] in
                board.remove(item, from: kind) { self?.say($0) }
            }
        }
        let others = if case .skill(let skill) = item, !skill.sharedWith.isEmpty { " It is gone from \(skill.sharedWith.formatted(.list(type: .and))) too." } else { "" }
        do {
            let undo = try board.trash(item, of: kind)
            ItemUndoToast.show("Moved \(name) to the Trash.\(others)", in: window, failure: "It couldn’t be put back: look for it in the Trash.", undo: undo)
        } catch {
            say("\(name) couldn’t be moved to the Trash: \(error.localizedDescription)")
        }
    }

    private func move(_ item: AgentPluginItem, to project: AereProject) {
        let name = AgentPluginRowWords.look(item, in: kind, board).name
        board.move(item, of: kind, to: project.id, onProblem: { [weak self] in self?.say($0) }, then: { [weak self] left in
            self?.say("\(name) is only in \(project.name) now.\(left.map { " \($0)" } ?? "")")
        })
    }

    // MARK: Adding

    func plusMenu() -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        menu.addAction("Your Own Plugin…", "aere.plugins.add.plugin") { [weak self] in self?.openServerForm() }
        menu.addAction("Your Own Skill…", "aere.plugins.add.skill") { [weak self] in self?.pickSkill() }
        let kind = kind
        switch kind {
        case .claude, .codex:
            menu.addItem(.separator())
            menu.addAction("Another Marketplace…", "aere.plugins.add.market") { [weak self] in self?.openMarketForm() }
        case .antigravity:
            menu.addItem(.separator())
            menu.addAction("Bring Over from Claude Code", "aere.plugins.add.claude") { [weak self] in self?.bringOver() }
        case .opencode:
            menu.addItem(.separator())
            menu.addAction("Plugin Folder…", "aere.plugins.add.folder") { [weak self] in self?.openPluginFolder() }
        default: break
        }
        return menu
    }

    @objc private func plusPressed() {
        plusMenu().popUp(positioning: nil, at: NSPoint(x: 0, y: plusButton.bounds.maxY + 2), in: plusButton)
    }

    @objc private func marketPressed() { enclosing(AereSettingsTabsView.self)?.select("pluginMarket") }

    private func open(_ form: AgentPluginFormView, _ heading: String) {
        closeForm()
        self.form = form
        let group = SettingsGroupView(heading, [form])
        formGroup = group
        form.onCancel = { [weak self] in self?.closeForm() }
        setGroups([group] + groups)
        enclosing(AereSettingsTabsView.self)?.layoutSubtreeIfNeeded()
        group.scrollToVisible(group.bounds)
        window?.makeFirstResponder(form.fields.first?.field)
        if window != nil, let run = InkSettle(in: self) {
            run.fadeIn(group)
            run.start()
        }
    }

    func closeForm() {
        guard let formGroup else { return }
        let hadKeyboard = (window?.firstResponder as? NSView)?.isDescendant(of: formGroup) ?? false
        setGroups(groups.filter { $0 !== formGroup })
        self.formGroup = nil
        form = nil
        if hadKeyboard { window?.makeFirstResponder(plusButton) }
    }

    /// What every form does: it waits, says what went wrong, or goes.
    private func run(_ form: AgentPluginFormView, _ start: (_ onProblem: @escaping (String) -> Void, _ done: @escaping () -> Void) -> Void) {
        form.isBusy = true
        start({ [weak self, weak form] problem in
            guard let form, form === self?.form else { self?.say(problem); return }
            form.isBusy = false
            form.say(problem)
        }, { [weak self, weak form] in if let form, form === self?.form { self?.closeForm() } })
    }

    func openServerForm() {
        let form = AgentPluginFormView([("aere.plugins.form.name", "Name"), ("aere.plugins.form.target", "Web address, or the command it runs")], add: "Add")
        let kind = kind, board = board
        form.onAdd = { [weak self, weak form] texts in
            guard let self, let form else { return }
            let draft = AgentToolsDraft(name: texts[0], commandOrURL: texts[1], scope: .everywhere)
            if let problem = draft.problem(existing: board.look(kind).servers) { return form.say(problem) }
            self.run(form) { board.add(draft, to: kind, onProblem: $0, then: $1) }
        }
        open(form, "Your own plugin")
    }

    func openMarketForm() {
        let form = AgentPluginFormView([("aere.plugins.form.market", "A repository on GitHub, like owner/name")], add: "Add")
        let kind = kind, board = board
        form.onAdd = { [weak self, weak form] texts in
            guard let self, let form else { return }
            guard let repo = ProjectPluginSource.repo(texts[0]) else { return form.say("Type a repository on GitHub, like owner/name.") }
            self.run(form) { onProblem, done in
                board.add(marketplace: repo, to: kind, onProblem: onProblem, then: { [weak self] in
                    done()
                    self?.say("Added \(repo).")
                })
            }
        }
        open(form, "Another marketplace")
    }

    func pickSkill() {
        let kind = kind, board = board
        func add(_ folder: URL) { board.add(skill: folder, to: kind) { [weak self] in self?.say($0) } }
        if let pick = Self.testSkillPick { return add(pick) }
        guard let window, !AereLaunchOptions.current.isXCTestHost else { return }
        let open = NSOpenPanel()
        open.canChooseDirectories = true
        open.canChooseFiles = false
        // Agents keep skills in folders Finder hides (~/.claude/skills).
        open.showsHiddenFiles = true
        open.prompt = "Add Skill"
        open.message = "Pick a skill’s folder (the one with SKILL.md in it)."
        open.beginSheetModal(for: window) { response in
            guard response == .OK, let url = open.url else { return }
            MainActor.assumeIsolated { add(url) }
        }
    }

    /// Their pages were never open here: what they run by themselves is said first.
    func bringOver() {
        guard bringing == nil, board.look(.antigravity).busy[AgentPluginsBoard.bringing] == nil else { return }
        bringOver(knowing: [])
    }

    /// `said`: what the person said yes to. Something else by now is asked about again.
    private func bringOver(knowing said: [AgentPluginsBoard.Runs]) {
        say("Looking inside Claude Code’s plugins…")
        bringing = Task { @MainActor [weak self, board] in
            defer { self?.bringing = nil }
            let runs: [AgentPluginsBoard.Runs]
            do { runs = try await board.runsFromClaude() } catch {
                self?.say(error.localizedDescription)
                return
            }
            guard let self else { return }
            guard runs.contains(where: { !said.contains($0) }) else { return self.bringThemOver() }
            // (Another agent's page is open by now: a question about this one would come out of nowhere.)
            guard self.kind == .antigravity else {
                if !said.isEmpty { self.say("Claude Code’s plugins changed. Bring them over again.") }
                return
            }
            ItemDeleteConfirm.ask(AgentPluginsBoard.bringOverQuestion(runs), identifier: "aere.plugins.bringAsk", deleteTitle: "Bring Over", destructive: false, at: self.plusButton) { [weak self] in
                self?.bringOver(knowing: runs)
            }
        }
    }

    private func bringThemOver() {
        board.bringOverFromClaude(onProblem: { [weak self] in self?.say($0) }, then: { [weak self] count in
            self?.say(count == 0 ? "Claude Code has nothing new for Antigravity." : "Brought over \(count) \(count == 1 ? "plugin" : "plugins").")
        })
    }

    /// OpenCode also runs every file in this folder of its own.
    private func openPluginFolder() {
        Task {
            // (Where its settings are: not everyone's are in ~/.config.)
            guard let agent = await AgentPluginsServices.harness(for: .opencode) as? OpenCodePluginsHarness else { return }
            let folder = agent.tools.configFolder.appendingPathComponent("plugins", isDirectory: true)
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            AgentPluginLinks.show(folder)
        }
    }
}
