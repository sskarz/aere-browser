//
//  RemoteContextView.swift
//  Aere Browser
//
//  The `Context` tab and `RemoteProjectSettingsCard` for a project hosted on another Mac (`RemoteProjectView`).
//  Reuses Aere's shared local Context & Settings components so remote projects look and behave identically to
//  local ones while honoring offline read-only state and older hosts that omit newer fields:
//    - Context tab (`RemoteContextView`): header (+, Search, Filter, Settings), `ProjectInstructionsSheetView`,
//      `ProjectContextTileView` grids ("Only in this project", "From your agents" with per-agent logo dim state),
//      Name/Edited sort bar, and `ProjectContextListRowView` list (Folders, Memory notes).
//    - Settings card (`RemoteProjectSettingsCard`): `ProjectPanelCard` with the same 5 pages (`General`, `Memory`,
//      `Tools and skills`, `Folders`, `Allowed`), reusing `ProjectNameBlock`, `ProjectInstructionsBox`,
//      `ProjectModelsView`, `AgentUsageTokenSummaryBlock`, `ProjectFolderRowView`, `ProjectAllowedRowView`, and
//      `ProjectEmptyBlock`.
//

import AereAgentKit
import AppKit
import Foundation
import ObjectiveC

// MARK: - Shared remote formatting & mapping

@MainActor
enum RemoteContextFormatting {
    static func face(for picture: RemoteKitPicture?, name: String, link: RemoteMachineLink) -> ProjectItemPictureView.Face {
        guard let picture else { return .plugin(name: name, logo: nil) }
        if let key = picture.key, let found = link.kitPictures[key] {
            return .remote(name: name, key: key, image: found.image, isWhole: found.isWhole)
        }
        if picture.drawing == .letter {
            return .remote(name: name, key: picture.key, image: nil, isWhole: false)
        }
        let glyph: ScribbleGlyph = switch picture.drawing {
        case .skill: .reader
        case .command: .terminal
        case .helper: .agent
        case .plug, .letter: .plug
        }
        return .glyph(glyph)
    }

    static func agentKinds(_ raw: [String]) -> [AgentPaneAgentKind] {
        raw.compactMap(AgentPaneAgentKind.init(rawValue:))
    }

    static func agentNames(_ raw: [String]) -> String {
        let names = raw.map { AgentPaneAgentKind(rawValue: $0).map { AereAgent(kind: $0).displayName } ?? $0.capitalized }
        return names.count < 2 ? names.joined() : names.dropLast().joined(separator: ", ") + " and " + (names.last ?? "")
    }

    static func agentItemLine(_ item: RemoteProjectSettings.AgentItem) -> String {
        let agents = agentNames(item.agents)
        guard let isOn = item.isOn else {
            return agents.isEmpty ? "Always on" : "\(agents) \u{00B7} can\u{2019}t be turned off for one project"
        }
        let without = item.without
        if isOn {
            return without.isEmpty ? agents : "\(agents) \u{00B7} Off here for \(agentNames(without)) only"
        }
        return agents.isEmpty ? "Off in this project" : "\(agents) \u{00B7} Off in this project"
    }

    static func isAgentItemGone(_ item: RemoteProjectSettings.AgentItem) -> Bool {
        guard item.isOn != nil else { return false }
        if item.isOn == false { return true }
        return !item.agents.isEmpty && item.without.count >= item.agents.count
    }

    static func modelOptionTitle(_ option: RemoteOption) -> String {
        option.choice?.name ?? (option.value.isEmpty ? "Automatic" : option.value)
    }

    static func modelOptionDetail(_ option: RemoteOption) -> String {
        if let line = option.choice?.line, !line.isEmpty { return line }
        return ""
    }

    static func effortTitle(_ effort: RemoteOption) -> String {
        effort.choice?.name ?? (effort.value.isEmpty ? "Default" : effort.value)
    }

    struct ModelsLayout {
        var summary: ProjectModelsView.Summary
        var rows: [ProjectModelsView.Row]
        var coordinatorOption: RemoteOption?
        var threadOption: RemoteOption?
        var extras: [RemoteOption]
    }

    static func modelsLayout(from settings: RemoteProjectSettings) -> ModelsLayout {
        let coordinatorOpt = settings.models.first { $0.id.hasPrefix("\(ProjectModelRole.coordinator.rawValue).") }
        let threadOpts = settings.models.filter { $0.id.hasPrefix("\(ProjectModelRole.thread.rawValue).") }
        let primaryThreadOpt = threadOpts.first
        let extras = Array(threadOpts.dropFirst())

        func agentKind(for option: RemoteOption?) -> AgentPaneAgentKind? {
            guard let id = option?.id, let dot = id.firstIndex(of: ".") else { return nil }
            let raw = String(id[id.index(after: dot)...])
            return AgentPaneAgentKind(rawValue: raw)
        }

        func row(role: ProjectModelRole, option: RemoteOption) -> ProjectModelsView.Row {
            let effort = settings.modelEfforts?[option.id].map(effortTitle)
            let isGo = option.choice.map(RemoteOption.isGoModel) ?? false
            return ProjectModelsView.Row(role: role, value: modelOptionTitle(option),
                                         detail: modelOptionDetail(option), effortTitle: effort,
                                         agentKind: agentKind(for: option), isGo: isGo)
        }

        var rows: [ProjectModelsView.Row] = []
        if let coordinatorOpt { rows.append(row(role: .coordinator, option: coordinatorOpt)) }
        if let primaryThreadOpt { rows.append(row(role: .thread, option: primaryThreadOpt)) }

        let primaryOptions = [coordinatorOpt, primaryThreadOpt].compactMap { $0 }
        let hasCustomEffort = primaryOptions.contains { opt in
            if let value = settings.modelEfforts?[opt.id]?.value, !value.isEmpty { return true }
            return false
        }
        let isCustomized = settings.usesCustomModels
            ?? (settings.models.contains(where: { !$0.value.isEmpty }) || hasCustomEffort)

        func agentName(for option: RemoteOption?) -> String? {
            guard let id = option?.id, let dot = id.firstIndex(of: ".") else { return nil }
            let raw = String(id[id.index(after: dot)...])
            return AgentPaneAgentKind(rawValue: raw).map { AereAgent(kind: $0).displayName } ?? raw.capitalized
        }
        let detail = [agentName(for: coordinatorOpt), agentName(for: primaryThreadOpt)]
            .compactMap { $0 }
            .joined(separator: " \u{00B7} ")
        let summaryKinds = [agentKind(for: coordinatorOpt), agentKind(for: primaryThreadOpt)].compactMap { $0 }
        let summary = ProjectModelsView.Summary(
            isCustomized: isCustomized,
            title: isCustomized ? "Custom for this project" : "Using AI Agents defaults",
            detail: detail,
            agentKinds: summaryKinds
        )
        return ModelsLayout(summary: summary, rows: rows, coordinatorOption: coordinatorOpt,
                            threadOption: primaryThreadOpt, extras: extras)
    }

    static func projectFolder(from folder: RemoteProjectSettings.Folder) -> AereProject.Folder {
        AereProject.Folder(path: folder.path, mode: folder.ownCopy == true ? .ownCopy : .inPlace, isGit: folder.ownCopy != nil)
    }

    static func isToolLike(partKind: String) -> Bool {
        partKind != "skill"
    }

    static func presentNoteEditor(title: String, body: String, file: String?, owner: UUID, was: String?,
                                  in window: NSWindow, onSave: @escaping (String, String) -> Void) {
        if file != nil, !body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let viewer = NSAlert()
            viewer.messageText = title.isEmpty ? "Note" : title
            viewer.addButton(withTitle: "Done")
            viewer.addButton(withTitle: "Edit")
            let width: CGFloat = 440, height: CGFloat = 280
            let scrollView = NSScrollView(frame: NSRect(x: 0, y: 0, width: width, height: height))
            scrollView.drawsBackground = false
            scrollView.hasVerticalScroller = true
            scrollView.autohidesScrollers = true
            scrollView.borderType = .noBorder
            let markdown = AgentPaneMarkdownView(frame: NSRect(x: 0, y: 0, width: width - 12, height: height))
            markdown.style = .side
            markdown.show(body)
            let docHeight = max(height, markdown.height(forWidth: width - 12) + 8)
            markdown.frame = NSRect(x: 0, y: 0, width: width - 12, height: docHeight)
            scrollView.documentView = markdown
            scrollView.widthAnchor.constraint(equalToConstant: width).isActive = true
            scrollView.heightAnchor.constraint(equalToConstant: min(height, max(100, docHeight))).isActive = true
            viewer.accessoryView = scrollView
            viewer.beginSheetModal(for: window) { response in
                guard response == .alertSecondButtonReturn else { return }
                MainActor.assumeIsolated {
                    presentRawNoteEditor(title: title, body: body, file: file, in: window, onSave: onSave)
                }
            }
            return
        }
        presentRawNoteEditor(title: title, body: body, file: file, in: window, onSave: onSave)
    }

    private static func presentRawNoteEditor(title: String, body: String, file: String?,
                                             in window: NSWindow, onSave: @escaping (String, String) -> Void) {
        let alert = NSAlert()
        alert.messageText = file == nil ? "New Note" : "Edit Note"
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Cancel")
        let stack = NSStackView(frame: NSRect(x: 0, y: 0, width: 380, height: 196))
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        let titleField = NSTextField(string: title)
        titleField.placeholderString = "Title"
        ScribbleLabels.identify(titleField, "aere.remote.note.title", label: "Note title")
        titleField.frame = NSRect(x: 0, y: 0, width: 380, height: 24)
        titleField.widthAnchor.constraint(equalToConstant: 380).isActive = true
        let scrollView = NSScrollView(frame: NSRect(x: 0, y: 0, width: 380, height: 160))
        scrollView.hasVerticalScroller = true
        scrollView.borderType = .bezelBorder
        scrollView.widthAnchor.constraint(equalToConstant: 380).isActive = true
        scrollView.heightAnchor.constraint(equalToConstant: 160).isActive = true
        let textView = NSTextView(frame: NSRect(x: 0, y: 0, width: 364, height: 160))
        ScribbleLabels.identify(textView, "aere.remote.note.body", label: "Note body")
        textView.string = body
        textView.font = AereTheme.nsBodyFont(size: 13)
        textView.isRichText = false
        textView.autoresizingMask = [.width]
        scrollView.documentView = textView
        stack.addArrangedSubview(titleField)
        stack.addArrangedSubview(scrollView)
        alert.accessoryView = stack
        alert.beginSheetModal(for: window) { response in
            guard response == .alertFirstButtonReturn else { return }
            let name = titleField.stringValue
            let text = textView.string
            MainActor.assumeIsolated { onSave(name, text) }
        }
    }
}

// MARK: - Context tab (matches `ProjectContextView`)

@MainActor
final class RemoteContextView: FlippedDrawnView, NSTextFieldDelegate {
    private let titleLabel = ScribbleLabels.body("Context", size: 15, swatch: .ink, weight: .semibold)
    let addButton = ScribbleIconButton(glyph: .plus, identifier: "aere.remote.context.add", label: "Add to this project")
    let searchButton = ScribbleIconButton(glyph: .magnifier, identifier: "aere.remote.context.search", label: "Search")
    let filterButton = ProjectFilterButton(identifier: "aere.remote.context.filter", label: "Show")
    let settingsButton = ScribbleIconButton(glyph: .gear, identifier: "aere.remote.context.settings", label: "Project settings")
    let searchBox = ScribbleFieldBox(identifier: "aere.remote.context.search.field", placeholder: "Search")
    private let scroll = NSScrollView()
    private let document = FlippedView()
    let instructions = ProjectInstructionsSheetView()
    private let kitHeading = ScribbleLabels.body("Only in this project", size: 13, weight: .medium)
    private(set) var tiles: [ProjectContextTileView] = []
    private let agentsHeading = ScribbleLabels.body("From your agents", size: 13, weight: .medium)
    private(set) var agentTiles: [ProjectContextTileView] = []
    let moreButton = ProjectTextLinkButton(title: "", identifier: "aere.remote.context.agentTiles.more", size: 13, isQuiet: true)
    let nameButton = ProjectTextLinkButton(title: "Name", identifier: "aere.remote.context.sort.name", size: 13, isQuiet: true)
    let editedButton = ProjectTextLinkButton(title: "Edited", identifier: "aere.remote.context.sort.edited", size: 13, isQuiet: true)
    private(set) var listRows: [ProjectContextListRowView] = []
    /// Strongly retains backing `KeyedItemView` rows referenced weakly by `ProjectContextListRowView`.
    private var backingRows: [KeyedItemView] = []
    private let emptyLabel = ScribbleLabels.body("", size: 14)
    private let statusLabel = SettingsText.wrapping(ScribbleLabels.body("Loading project settings\u{2026}", size: 12.5))

    private(set) var filter: ProjectContextView.Filter = .everything
    private(set) var order: ProjectContextView.Order = .edited
    private var showsAllAgentItems = false
    private var observers: [NSObjectProtocol] = []

    private struct Target: Equatable {
        let machineID: UUID
        let projectID: UUID
        let linkID: ObjectIdentifier
        let generation: Int
    }

    private var machineID: UUID?
    private var projectID: UUID?
    private weak var link: RemoteMachineLink?
    private var settings: RemoteProjectSettings?
    private var selectionGeneration = 0
    private var fetchGeneration = 0
    private var isFollowingNotes = false
    private var isFetching = false
    private var lastIsOn = false
    private var lastSharesAll = false

    private var currentTarget: Target? {
        guard let machineID, let projectID, let link else { return nil }
        return Target(machineID: machineID, projectID: projectID, linkID: ObjectIdentifier(link), generation: selectionGeneration)
    }

    private func isCurrent(_ target: Target) -> Bool {
        currentTarget == target
    }

    var onOpenArtifact: ((RemoteArtifactItem) -> Void)?
    var onOpenSettings: ((ProjectSettingsCard.Section, Bool) -> Void)?
    var onNotice: ((String) -> Void)?
    var onSaved: ((String) -> Void)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        ScribbleLabels.identify(self, "aere.remote.context", label: "Context")
        setAccessibilityElement(false)
        ScribbleLabels.identify(emptyLabel, "aere.remote.context.empty")
        ScribbleLabels.identify(statusLabel, "aere.remote.context.status")
        for (button, action) in [
            (addButton, #selector(addPressed)),
            (searchButton, #selector(searchPressed)),
            (settingsButton, #selector(settingsPressed)),
        ] {
            button.target = self
            button.action = action
            button.glyphColor = .inkSecondary
        }
        filterButton.onPress = { [weak self] view in
            guard let self else { return }
            self.filterMenu().popUp(positioning: nil, at: NSPoint(x: 0, y: view.bounds.maxY + 4), in: view)
        }
        searchBox.field.delegate = self
        searchBox.isHidden = true
        nameButton.onPress = { [weak self] in self?.sort(by: .name) }
        editedButton.onPress = { [weak self] in self?.sort(by: .edited) }
        moreButton.onPress = { [weak self] in
            self?.showsAllAgentItems = true
            self?.rebuild()
        }
        instructions.onOpen = nil
        instructions.onDelete = nil
        statusLabel.alignment = .center
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.borderType = .noBorder
        scroll.scrollerStyle = .overlay
        scroll.documentView = document

        let bar: [NSView] = [titleLabel, addButton, searchButton, filterButton, settingsButton, searchBox, scroll, statusLabel]
        bar.forEach(addSubview)
        let parts: [NSView] = [instructions, kitHeading, agentsHeading, moreButton, nameButton, editedButton, emptyLabel]
        parts.forEach(document.addSubview)

        let center = NotificationCenter.default
        let names = [RemoteMachineLink.settingsDidChange, RemoteMachineLink.notesDidChange, RemoteMachines.didChange]
        for name in names {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                let sender = note.object.map { ObjectIdentifier($0 as AnyObject) }
                let changedProject = note.userInfo?["project"] as? UUID
                MainActor.assumeIsolated {
                    guard let self, let link = self.link else { return }
                    if name != RemoteMachines.didChange, sender != ObjectIdentifier(link) { return }
                    if name == RemoteMachineLink.settingsDidChange, let changedProject, changedProject != self.projectID { return }
                    if let projectID = self.projectID, let latest = link.projectSettings[projectID] {
                        self.settings = latest
                    }
                    let becameReady = (link.isOn && !self.lastIsOn) || (link.capabilities.contains(.macSharesAll) && !self.lastSharesAll)
                    self.lastIsOn = link.isOn
                    self.lastSharesAll = link.capabilities.contains(.macSharesAll)
                    if becameReady, link.isOn, link.capabilities.contains(.macSharesAll) {
                        self.reload()
                    } else {
                        self.rebuild()
                    }
                }
            })
        }
        rebuild()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    isolated deinit {
        observers.forEach(NotificationCenter.default.removeObserver)
        if isFollowingNotes { link?.unfollowNotes() }
    }

    var emptyLine: String? { emptyLabel.isHidden ? nil : emptyLabel.stringValue }
    var statusLine: String? { statusLabel.isHidden ? nil : statusLabel.stringValue }
    #if DEBUG
    var testBackingRowCount: Int { backingRows.count }
    #endif

    func show(machine: UUID?, project: UUID?, link: RemoteMachineLink?) {
        let changed = machine != machineID || project != projectID || link !== self.link
        guard changed else {
            let becameReady: Bool
            if let link {
                becameReady = (link.isOn && !lastIsOn) || (link.capabilities.contains(.macSharesAll) && !lastSharesAll)
                lastIsOn = link.isOn
                lastSharesAll = link.capabilities.contains(.macSharesAll)
            } else {
                becameReady = false
                lastIsOn = false
                lastSharesAll = false
            }
            if let projectID, let latest = link?.projectSettings[projectID], latest != settings {
                settings = latest
            }
            if becameReady, link?.isOn == true, link?.capabilities.contains(.macSharesAll) == true {
                reload()
            } else {
                listRows.forEach { $0.showTime() }
                rebuild()
            }
            return
        }
        if isFollowingNotes {
            self.link?.unfollowNotes()
            isFollowingNotes = false
        }
        selectionGeneration += 1
        fetchGeneration += 1
        machineID = machine
        projectID = project
        self.link = link
        settings = project.flatMap { link?.projectSettings[$0] }
        filter = .everything
        showsAllAgentItems = false
        endSearch()
        isFetching = false
        lastIsOn = link?.isOn ?? false
        lastSharesAll = link?.capabilities.contains(.macSharesAll) ?? false
        // Follow even while offline or before capabilities arrive so RemoteMachineLink resubscribes on reconnect/upgrade.
        if let link {
            link.followNotes()
            isFollowingNotes = true
        }
        reload()
    }

    func reload() {
        guard let projectID, let link, let target = currentTarget else {
            settings = nil
            isFetching = false
            rebuild()
            return
        }
        lastIsOn = link.isOn
        lastSharesAll = link.capabilities.contains(.macSharesAll)
        guard link.isOn, link.capabilities.contains(.macSharesAll) else {
            isFetching = false
            rebuild()
            return
        }
        guard !isFetching else { return }
        isFetching = true
        fetchGeneration += 1
        let expectedFetch = fetchGeneration
        rebuild()
        link.fetchProjectSettings(projectID) { [weak self] fetched in
            guard let self, self.isCurrent(target), self.fetchGeneration == expectedFetch else { return }
            self.isFetching = false
            if let fetched { self.settings = fetched }
            self.rebuild()
        }
    }

    func setFilter(_ next: ProjectContextView.Filter) {
        guard filter != next else { return }
        filter = next
        rebuild()
    }

    func sort(by next: ProjectContextView.Order) {
        guard order != next else { return }
        order = next
        rebuild()
    }

    func addMenu() -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        guard let link, link.isOn, let target = currentTarget else { return menu }
        if settings?.folders != nil {
            menu.addAction("Folder\u{2026}", "aere.remote.context.add.folder") { [weak self] in
                guard let self, self.isCurrent(target), let window = self.window else { return }
                RemoteFolderSheet.show(for: target.machineID, in: window, at: nil) { [weak self] folder in
                    guard let self, self.isCurrent(target) else { return }
                    self.press(for: target, via: link, { .project(id: $0, .folder(project: target.projectID, path: folder.path, .add)) }) { [weak self] in
                        guard let self, self.isCurrent(target) else { return }
                        self.reload()
                    }
                }
            }
        }
        menu.addAction("Note", "aere.remote.context.add.note") { [weak self] in
            guard let self, self.isCurrent(target) else { return }
            self.editNote(nil, for: target, via: link)
        }
        return menu
    }

    func filterMenu() -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        for option in ProjectContextView.Filter.allCases {
            menu.addAction(option.rawValue, "aere.remote.context.filter.\(option.rawValue.lowercased())") { [weak self] in
                self?.setFilter(option)
            }
            menu.items.last?.state = option == filter ? .on : .off
        }
        return menu
    }

    func escapeInSearch() -> Bool {
        guard !searchBox.isHidden else { return false }
        endSearch(rebuilds: true)
        return true
    }

    // MARK: Actions

    private func press(for target: Target, via link: RemoteMachineLink, _ make: @escaping (String) -> RemoteRequest,
                       success: String? = nil, after: (() -> Void)? = nil) {
        guard isCurrent(target) else { return }
        guard link.isOn else {
            onNotice?("\(link.name) isn\u{2019}t reachable right now.")
            return
        }
        link.press(make) { [weak self] problem in
            guard let self, self.isCurrent(target) else { return }
            if let problem { self.onNotice?(problem) } else {
                if let success { self.onSaved?(success) }
                after?()
            }
        }
    }

    private func openSettings(_ section: ProjectSettingsCard.Section, writes: Bool = false) {
        onOpenSettings?(section, writes)
    }

    private func deleteInstructions(before: String, for target: Target, via link: RemoteMachineLink) {
        guard isCurrent(target), !before.isEmpty else { return }
        press(for: target, via: link, { .project(id: $0, .instruct(project: target.projectID, "", before: before)) }, success: "Deleted instructions") { [weak self] in
            guard let self, self.isCurrent(target) else { return }
            self.reload()
        }
    }

    private func editNote(_ note: RemoteNote?, for target: Target, via link: RemoteMachineLink) {
        guard isCurrent(target), let window, link.isOn else { return }
        let owner = target.projectID
        if let note {
            link.fetchNote(owner: owner, file: note.file) { [weak self] body in
                guard let self, self.isCurrent(target), let window = self.window else { return }
                RemoteContextFormatting.presentNoteEditor(title: note.name, body: body ?? "", file: note.file, owner: owner, was: body, in: window) { [weak self] name, text in
                    guard let self, self.isCurrent(target) else { return }
                    self.press(for: target, via: link, { .changeNote(id: $0, .save(owner: owner, file: note.file, name: name, text: text, was: body)) }, success: "Saved note")
                }
            }
        } else {
            RemoteContextFormatting.presentNoteEditor(title: "", body: "", file: nil, owner: owner, was: nil, in: window) { [weak self] name, text in
                guard let self, self.isCurrent(target) else { return }
                self.press(for: target, via: link, { .changeNote(id: $0, .save(owner: owner, file: nil, name: name, text: text, was: nil)) }, success: "Saved note")
            }
        }
    }

    @objc private func addPressed() {
        addMenu().popUp(positioning: nil, at: NSPoint(x: 0, y: addButton.bounds.maxY + 4), in: addButton)
    }

    @objc private func settingsPressed() {
        openSettings(.general, writes: false)
    }

    @objc private func searchPressed() {
        guard searchBox.isHidden else { return endSearch(rebuilds: true) }
        searchBox.isHidden = false
        titleLabel.isHidden = true
        needsLayout = true
        layoutSubtreeIfNeeded()
        window?.makeFirstResponder(searchBox.field)
    }

    private func endSearch(rebuilds: Bool = false) {
        guard !searchBox.isHidden else { return }
        if searchBox.field.currentEditor() != nil { window?.makeFirstResponder(nil) }
        searchBox.field.stringValue = ""
        searchBox.isHidden = true
        titleLabel.isHidden = false
        needsLayout = true
        if rebuilds { rebuild() }
    }

    func controlTextDidChange(_ obj: Notification) { rebuild() }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        guard !textView.hasMarkedText() else { return false }
        if selector == #selector(NSResponder.cancelOperation(_:)) { return escapeInSearch() }
        return false
    }

    // MARK: Building UI

    private var typed: String {
        searchBox.isHidden ? "" : searchBox.field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func rebuild() {
        guard let projectID, let link else {
            scroll.isHidden = true
            statusLabel.isHidden = true
            for button in [addButton, searchButton, filterButton, settingsButton] as [NSView] { button.isHidden = true }
            clearItems()
            return
        }
        guard link.capabilities.contains(.macSharesAll) else {
            scroll.isHidden = true
            statusLabel.stringValue = "Update Aere on \(link.name) to view and edit this project."
            statusLabel.isHidden = false
            for button in [addButton, searchButton, filterButton, settingsButton] as [NSView] { button.isHidden = true }
            clearItems()
            needsLayout = true
            return
        }
        guard let settings else {
            scroll.isHidden = true
            statusLabel.stringValue = link.isOn ? "Loading project settings\u{2026}" : "\(link.name) isn\u{2019}t reachable."
            statusLabel.isHidden = false
            for button in [addButton, searchButton, filterButton, settingsButton] as [NSView] { button.isHidden = true }
            clearItems()
            needsLayout = true
            return
        }

        let isOnline = link.isOn
        let isReadOnly = !isOnline
        guard let target = currentTarget else { return }
        scroll.isHidden = false
        statusLabel.isHidden = true
        addButton.isHidden = isReadOnly
        searchButton.isHidden = false
        filterButton.isHidden = false
        settingsButton.isHidden = false
        filterButton.isOn = filter != .everything

        let query = typed
        func matches(_ words: String...) -> Bool { query.isEmpty || words.contains { $0.localizedStandardContains(query) } }
        let showsTools = filter == .everything || filter == .tools
        let showsSkills = filter == .everything || filter == .skills

        // Instructions sheet: bind menu open/delete closures to this target and instructions snapshot.
        let instructionsSnapshot = settings.instructions
        let openInstructions: () -> Void = { [weak self] in
            guard let self, self.isCurrent(target) else { return }
            self.openSettings(.general, writes: true)
        }
        let deleteInstructionsAction: () -> Void = { [weak self] in
            self?.deleteInstructions(before: instructionsSnapshot, for: target, via: link)
        }
        instructions.onOpen = openInstructions
        instructions.onDelete = isReadOnly || instructionsSnapshot.isEmpty ? nil : deleteInstructionsAction
        instructions.show(instructionsSnapshot, isReadOnly: isReadOnly, onOpen: openInstructions, onDelete: isReadOnly ? nil : deleteInstructionsAction)
        instructions.isHidden = !query.isEmpty || filter != .everything

        // Only in this project tiles (nil from older host -> hidden)
        let allParts = settings.parts ?? []
        let filteredParts = allParts.filter { part in
            let isTool = RemoteContextFormatting.isToolLike(partKind: part.kind)
            guard (isTool ? showsTools : showsSkills) else { return false }
            return matches(part.name, part.line)
        }
        let tilesBefore = Dictionary(tiles.map { ($0.key, $0) }, uniquingKeysWith: { first, _ in first })
        let keptTiles = filteredParts.enumerated().map { index, part -> ProjectContextTileView in
            let key = "part:\(part.id)"
            let tile = tilesBefore[key] ?? ProjectContextTileView(itemID: part.id, kind: "part")
            if tilesBefore[key] == nil { document.addSubview(tile) }
            let face = RemoteContextFormatting.face(for: part.picture, name: part.name, link: link)
            let detail = [part.kind.capitalized, part.line].filter { !$0.isEmpty }.joined(separator: " \u{00B7} ")
            tile.showRemotePart(name: part.name, face: face, isOn: part.isOn, hasProblem: part.isProblem == true,
                                isReadOnly: isReadOnly, detail: detail, at: index) { [weak self] in
                guard let self, self.isCurrent(target) else { return }
                self.openSettings(.kit)
            }
            tile.itemMenu = { [weak self] in
                var menu = ItemMenu()
                guard let self, self.isCurrent(target) else { return menu }
                menu.open = [.init("Open in Project Settings\u{2026}", "aere.remote.context.part.\(index).open") { [weak self] in
                    guard let self, self.isCurrent(target) else { return }
                    self.openSettings(.kit)
                }]
                if !isReadOnly {
                    menu.own = [.action(.init(part.isOn ? "Turn Off" : "Turn On", "aere.remote.context.part.\(index).toggle") { [weak self] in
                        self?.press(for: target, via: link, { .project(id: $0, .part(project: target.projectID, part: part.id, .turn(on: !part.isOn))) }) { [weak self] in
                            guard let self, self.isCurrent(target) else { return }
                            self.reload()
                        }
                    })]
                    menu.delete = [.init("Remove", "aere.remote.context.part.\(index).remove") { [weak self] in
                        self?.press(for: target, via: link, { .project(id: $0, .part(project: target.projectID, part: part.id, .remove)) }) { [weak self] in
                            guard let self, self.isCurrent(target) else { return }
                            self.reload()
                        }
                    }]
                }
                return menu
            }
            tile.onDelete = isReadOnly ? nil : { [weak self] in
                self?.press(for: target, via: link, { .project(id: $0, .part(project: target.projectID, part: part.id, .remove)) }) { [weak self] in
                    guard let self, self.isCurrent(target) else { return }
                    self.reload()
                }
            }
            return tile
        }
        for tile in tiles where !keptTiles.contains(where: { $0 === tile }) { tile.removeFromSuperview() }
        tiles = keptTiles
        kitHeading.isHidden = tiles.isEmpty

        // From your agents tiles (nil from older host -> hidden)
        let allAgentItems = settings.agentItems ?? []
        let matchingAgentItems = allAgentItems.filter { item in
            let isSkill = item.group == .skill
            guard (isSkill ? showsSkills : showsTools) else { return false }
            return matches(item.name)
        }
        let most = showsAllAgentItems || !query.isEmpty ? matchingAgentItems.count : ProjectContextView.mostAgentItems
        let shownAgentItems = matchingAgentItems.count <= most + 1 ? matchingAgentItems : Array(matchingAgentItems.prefix(most))
        let agentTilesBefore = Dictionary(agentTiles.map { ($0.key, $0) }, uniquingKeysWith: { first, _ in first })
        let keptAgentTiles = shownAgentItems.enumerated().map { index, item -> ProjectContextTileView in
            let key = "agentItem:\(item.id)"
            let tile = agentTilesBefore[key] ?? ProjectContextTileView(itemID: item.id, kind: "agentItem")
            if agentTilesBefore[key] == nil { document.addSubview(tile) }
            let face = RemoteContextFormatting.face(for: item.picture, name: item.name, link: link)
            let agents = RemoteContextFormatting.agentKinds(item.agents)
            let without = Set(RemoteContextFormatting.agentKinds(item.without))
            let isGone = RemoteContextFormatting.isAgentItemGone(item)
            let detail = RemoteContextFormatting.agentItemLine(item)
            tile.showRemoteAgentItem(name: item.name, face: face, agents: agents, without: without,
                                     isGone: isGone, detail: detail, at: index) { [weak self] in
                guard let self, self.isCurrent(target) else { return }
                self.openSettings(.kit)
            }
            tile.itemMenu = { [weak self] in
                var menu = ItemMenu()
                guard let self, self.isCurrent(target) else { return menu }
                if !isReadOnly, let isOn = item.isOn {
                    menu.own = [.action(.init(isOn ? "Turn Off in This Project" : "Turn On in This Project",
                                              "aere.remote.context.agentItem.\(index).toggle", isOn: isOn) { [weak self] in
                        self?.press(for: target, via: link, { .project(id: $0, .agentItem(project: target.projectID, item: item.id, on: !isOn)) }) { [weak self] in
                            guard let self, self.isCurrent(target) else { return }
                            self.reload()
                        }
                    })]
                }
                menu.open = [.init("Open in Project Settings\u{2026}", "aere.remote.context.agentItem.\(index).open") { [weak self] in
                    guard let self, self.isCurrent(target) else { return }
                    self.openSettings(.kit)
                }]
                return menu
            }
            return tile
        }
        for tile in agentTiles where !keptAgentTiles.contains(where: { $0 === tile }) { tile.removeFromSuperview() }
        agentTiles = keptAgentTiles
        agentsHeading.isHidden = agentTiles.isEmpty
        moreButton.isHidden = shownAgentItems.count == matchingAgentItems.count
        moreButton.title = "Show \(matchingAgentItems.count - shownAgentItems.count) more"

        // Folders + Memory notes list (same `ProjectContextListRowView` and Name/Edited sort as local!)
        var items: [ProjectContextListRowView.Item] = []
        var nextBackingRows: [KeyedItemView] = []
        if filter == .everything || filter == .folders {
            let folderList = settings.folders ?? []
            for (index, folder) in folderList.enumerated() where matches(folder.name, folder.line) {
                let row = ProjectFolderRowView(identifier: "aere.remote.context.folder.\(index)", path: folder.path)
                row.isRemote = true
                row.isReadOnly = isReadOnly
                let model = RemoteContextFormatting.projectFolder(from: folder)
                row.onMode = { [weak self] mode in
                    self?.press(for: target, via: link, { .project(id: $0, .folder(project: target.projectID, path: folder.path, .ownCopy(mode == .ownCopy))) }) { [weak self] in
                        guard let self, self.isCurrent(target) else { return }
                        self.reload()
                    }
                }
                row.onDelete = isReadOnly ? nil : { [weak self] in
                    self?.press(for: target, via: link, { .project(id: $0, .folder(project: target.projectID, path: folder.path, .remove)) }) { [weak self] in
                        guard let self, self.isCurrent(target) else { return }
                        self.reload()
                    }
                }
                row.apply(model, missing: folder.isMissing == true, line: folder.line)
                nextBackingRows.append(row)
                items.append(.init(name: folder.name,
                                   what: folder.isMissing == true ? "Can\u{2019}t find this folder" : "Folder",
                                   glyph: .folder,
                                   changed: nil,
                                   hasProblem: folder.isMissing == true,
                                   showsOptions: !isReadOnly,
                                   row: row))
            }
        }
        if filter == .everything || filter == .notes {
            let notes = link.notes?.projects?.first(where: { $0.id == projectID })?.notes ?? []
            for (index, note) in notes.enumerated() where matches(note.name, note.line) {
                let backing = KeyedItemView(itemID: note.file, kind: "note")
                backing.toolTip = note.file
                backing.onOpen = isReadOnly ? nil : { [weak self] in self?.editNote(note, for: target, via: link) }
                backing.onDelete = isReadOnly ? nil : { [weak self] in
                    self?.press(for: target, via: link, { .changeNote(id: $0, .delete(owner: target.projectID, file: note.file)) }, success: "Deleted \u{201C}\(note.name)\u{201D}")
                }
                backing.itemMenu = { [weak self] in
                    var menu = ItemMenu()
                    guard let self, self.isCurrent(target), !isReadOnly else { return menu }
                    menu.open = [.init("Open", "aere.remote.context.note.\(index).open") { [weak self] in
                        self?.editNote(note, for: target, via: link)
                    }]
                    menu.delete = [.init("Delete Note", "aere.remote.context.note.\(index).delete") { [weak self] in
                        self?.press(for: target, via: link, { .changeNote(id: $0, .delete(owner: target.projectID, file: note.file)) }, success: "Deleted \u{201C}\(note.name)\u{201D}")
                    }]
                    return menu
                }
                nextBackingRows.append(backing)
                items.append(.init(name: note.name,
                                   what: note.isRule == true ? "Your rule" : "Note",
                                   glyph: .note,
                                   changed: note.changed,
                                   showsOptions: !isReadOnly,
                                   row: backing))
            }
        }
        backingRows = nextBackingRows
        items.sort { a, b in
            if order == .edited, a.changed != b.changed { return a.changed ?? .distantPast > b.changed ?? .distantPast }
            return a.name.localizedStandardCompare(b.name) == .orderedAscending
        }
        let linesBefore = Dictionary(listRows.map { ($0.key, $0) }, uniquingKeysWith: { first, _ in first })
        let keptLines = items.enumerated().map { index, item -> ProjectContextListRowView in
            let key = "\(item.row.itemKind):\(item.row.itemID)"
            let line = linesBefore[key] ?? ProjectContextListRowView(itemID: item.row.itemID, kind: item.row.itemKind)
            if linesBefore[key] == nil { document.addSubview(line) }
            line.show(item, at: index)
            return line
        }
        for line in listRows where !keptLines.contains(where: { $0 === line }) { line.removeFromSuperview() }
        listRows = keptLines

        nameButton.isHidden = listRows.isEmpty
        editedButton.isHidden = listRows.isEmpty
        nameButton.title = order == .name ? "Name \u{2191}" : "Name"
        editedButton.title = order == .edited ? "Edited \u{2193}" : "Edited"

        let emptyText: String
        if !query.isEmpty {
            emptyText = tiles.isEmpty && agentTiles.isEmpty && listRows.isEmpty ? "Nothing here by that name." : ""
        } else if !listRows.isEmpty {
            emptyText = ""
        } else {
            switch filter {
            case .everything: emptyText = "No folders or notes yet."
            case .folders: emptyText = "No folders yet."
            case .notes: emptyText = "No notes yet."
            case .tools: emptyText = tiles.isEmpty && agentTiles.isEmpty ? "No tools." : ""
            case .skills: emptyText = tiles.isEmpty && agentTiles.isEmpty ? "No skills." : ""
            }
        }
        emptyLabel.stringValue = emptyText
        emptyLabel.setAccessibilityLabel(emptyText)
        emptyLabel.isHidden = emptyText.isEmpty
        needsLayout = true
    }

    private func clearItems() {
        instructions.onOpen = nil
        instructions.onDelete = nil
        tiles.forEach { $0.removeFromSuperview() }
        tiles = []
        agentTiles.forEach { $0.removeFromSuperview() }
        agentTiles = []
        listRows.forEach { $0.removeFromSuperview() }
        listRows = []
        backingRows = []
    }

    // MARK: Layout (matches `ProjectContextView`)

    override func layout() {
        super.layout()
        let pad = ProjectContextView.padding
        let barHeight = ProjectContextView.barHeight
        let middle = barHeight / 2 + 4
        var right = bounds.width - pad + 6
        for button in [filterButton, searchButton, settingsButton, addButton] as [NSView] where !button.isHidden {
            button.frame = NSRect(x: right - 32, y: middle - 16, width: 32, height: 32)
            right -= 34
        }
        titleLabel.frame = NSRect(x: pad, y: middle - 11, width: max(0, right - pad), height: 22)
        searchBox.frame = NSRect(x: pad - 4, y: middle - 17, width: max(0, right - pad), height: 34)
        scroll.frame = NSRect(x: 0, y: barHeight, width: bounds.width, height: max(0, bounds.height - barHeight))
        statusLabel.frame = NSRect(x: 24, y: barHeight + 48, width: max(80, bounds.width - 48), height: 80)

        let width = max(120, scroll.contentSize.width)
        let inner = max(80, width - 2 * pad)
        var y: CGFloat = 8
        if !instructions.isHidden {
            instructions.frame = NSRect(x: pad - 4, y: y, width: inner + 8, height: ProjectInstructionsSheetView.height)
            y += ProjectInstructionsSheetView.height + 22
        }
        if !tiles.isEmpty {
            kitHeading.frame = NSRect(x: pad, y: y, width: inner, height: 18)
            y += 26
            let columns = ProjectContextView.columns(inner)
            let side = max(44, (inner + 12) / CGFloat(columns))
            let height = ProjectContextTileView.height
            for (index, tile) in tiles.enumerated() {
                tile.frame = NSRect(x: (pad - 6 + CGFloat(index % columns) * side).rounded(),
                                    y: y + CGFloat(index / columns) * height,
                                    width: side.rounded(.down),
                                    height: height)
            }
            y += CGFloat((tiles.count + columns - 1) / columns) * height + 20
        }
        if !agentTiles.isEmpty {
            agentsHeading.frame = NSRect(x: pad, y: y, width: inner, height: 18)
            y += 26
            let columns = ProjectContextView.columns(inner)
            let side = max(44, (inner + 12) / CGFloat(columns))
            let height = ProjectContextTileView.agentHeight
            for (index, tile) in agentTiles.enumerated() {
                tile.frame = NSRect(x: (pad - 6 + CGFloat(index % columns) * side).rounded(),
                                    y: y + CGFloat(index / columns) * height,
                                    width: side.rounded(.down),
                                    height: height)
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
}

// MARK: - Project Settings card (matches `ProjectSettingsCard`)

@MainActor
final class RemoteProjectSettingsCard: ProjectPanelCard {
    private let projectID: UUID
    private weak var link: RemoteMachineLink?
    private(set) var section: ProjectSettingsCard.Section
    private(set) var settings: RemoteProjectSettings?
    private var savedInstructions = ""
    private var observers: [NSObjectProtocol] = []
    private var scrollAfterShow: CGFloat?

    var onNotice: ((String) -> Void)?
    var onSaved: ((String) -> Void)?
    /// Optional parent-selection check (e.g. `RemoteProjectView` verifying machine, project, generation, and link identity).
    var isParentCurrent: (() -> Bool)?

    private var canAct: Bool {
        if isInvalidated { return false }
        if let isParentCurrent, !isParentCurrent() {
            invalidate()
            return false
        }
        return true
    }

    func matches(machine: UUID?, project: UUID?, link: RemoteMachineLink?) -> Bool {
        guard let selfLink = self.link, let link else { return false }
        return selfLink.id == machine && projectID == project && selfLink === link
    }

    // Sidebar
    private let sideIcon = ProjectIconView()
    private let sideName = ScribbleLabels.body("", size: 14, swatch: .ink, weight: .bold)
    private(set) var tabButtons: [SettingsTabButton] = []
    private var pages: [ProjectSettingsCard.Section: SettingsFormView] = [:]

    // Title-bar actions
    private(set) var newNoteButton: ScribbleNSButton!
    private(set) var addFolderButton: ScribbleNSButton!

    // General
    let nameBlock = ProjectNameBlock()
    let instructions = ProjectInstructionsBox()
    let modelsView = ProjectModelsView()
    private let modelsGroup: SettingsGroupView
    private let extraModelsGroup = SettingsGroupView("Other agents", [])
    private let usageGroup = SettingsGroupView("Usage", [])
    let notificationsSwitch = ScribbleToggle(identifier: "aere.remote.projectSettings.notifications", label: "Notifications")
    private(set) var archiveButton: ScribbleNSButton!
    private(set) var deleteButton: ScribbleNSButton!
    private var archiveRow: SettingsRowView!
    private var deleteRow: SettingsRowView!

    // Memory
    private let notesGroup = SettingsGroupView([])
    private let noMemory = ProjectEmptyBlock("No notes yet.", identifier: "aere.remote.projectSettings.memory.none")

    // Tools and skills
    private let kitGroup = SettingsGroupView("Only in this project", [])
    private let agentsGroup = SettingsGroupView("From your agents", [])
    private let noKit = ProjectEmptyBlock("No tools or skills yet.", identifier: "aere.remote.projectSettings.kit.none")

    // Folders
    private let foldersGroup = SettingsGroupView([])
    private let noFolders = ProjectEmptyBlock("No folders yet.", identifier: "aere.remote.projectSettings.folders.none")

    // Allowed
    private let agentsMayGroup = SettingsGroupView([])
    private let changesGroup = SettingsGroupView("Changed by agents", [])
    private let allowedGroup = SettingsGroupView("Allowed without asking", [])
    private let noAllowed = ProjectEmptyBlock("Threads ask before they act.", identifier: "aere.remote.projectSettings.allowed.none")
    private(set) var agentsMayMenu: ScribbleMenuButton!

    private var modelsLayout: RemoteContextFormatting.ModelsLayout?
    private var isFetching = false
    private var fetchGeneration = 0
    private var isInvalidated = false
    private var isFollowingNotes = false
    private var lastIsOn = false
    private var lastSharesAll = false

    init(project: UUID, link: RemoteMachineLink, section: ProjectSettingsCard.Section = .general, writes: Bool = false) {
        self.projectID = project
        self.link = link
        self.section = section
        self.settings = link.projectSettings[project]
        self.savedInstructions = settings?.instructions ?? ""
        self.lastIsOn = link.isOn
        self.lastSharesAll = link.capabilities.contains(.macSharesAll)
        modelsGroup = SettingsGroupView("Models", [modelsView])
        super.init(identifier: "aere.remote.projectSettings", label: "Project settings", title: section.title)
        link.followNotes()
        isFollowingNotes = true
        makeSide()
        makeControls()
        makePages()
        wire()
        observe()
        reloadUI()
        showSection()
        if link.isOn, link.capabilities.contains(.macSharesAll) { refreshFromHost() }
        if writes, link.isOn {
            focus(instructions.bodyBox.field)
        } else if let chosen = tabButtons.first(where: \.isChosen) {
            focus(chosen)
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    isolated deinit {
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        if isFollowingNotes {
            link?.unfollowNotes()
            isFollowingNotes = false
        }
    }

    /// Invalidates all pending callbacks and closes this card when its parent selection changes.
    func invalidate() {
        guard !isInvalidated else { return }
        isInvalidated = true
        fetchGeneration += 1
        isFetching = false
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        if isFollowingNotes {
            link?.unfollowNotes()
            isFollowingNotes = false
        }
        showTitleButtons()
        onCancel?()
    }

    private func makeSide() {
        ScribbleLabels.identify(sideName, "aere.remote.projectSettings.project")
        sideIcon.setAccessibilityElement(false)
        tabButtons = ProjectSettingsCard.Section.allCases.enumerated().map { index, section in
            let button = SettingsTabButton(title: section.title, icon: section.icon, tile: section.tile,
                                           identifier: "aere.remote.projectSettings.tab.\(section.rawValue)")
            button.target = self
            button.action = #selector(tabPressed(_:))
            button.onMove = { [weak self] step in self?.moveTab(from: index, by: step) }
            return button
        }
        [sideIcon, sideName].forEach(addSubview)
        tabButtons.forEach(addSubview)
    }

    private func makeControls() {
        newNoteButton = .flat("New Note", identifier: "aere.remote.projectSettings.memory.new", target: self, action: #selector(newNotePressed))
        addFolderButton = .flat("Add\u{2026}", identifier: "aere.remote.projectSettings.folders.add", target: self, action: #selector(addFolderPressed))
        archiveButton = .flat("Archive", identifier: "aere.remote.projectSettings.archive", target: self, action: #selector(archivePressed))
        deleteButton = .flat("Delete\u{2026}", identifier: "aere.remote.projectSettings.delete", target: self, action: #selector(deletePressed))
        deleteButton.labelSwatch = .warningText
        notificationsSwitch.look = .onOff
        notificationsSwitch.target = self
        notificationsSwitch.action = #selector(notificationsSwitched)
        agentsMayMenu = .popUp(identifier: "aere.remote.projectSettings.agentsMay", title: "Ask me", label: "Agents may change this project")
        agentsMayMenu.menuProvider = { [weak self] in self?.agentsMayMenuChoices() ?? NSMenu() }
        [newNoteButton, addFolderButton].forEach(addSubview)
    }

    private func makePages() {
        archiveRow = SettingsRowView(rowID: "aere.remote.projectSettings.archive", label: "Archive project", controls: [archiveButton])
        deleteRow = SettingsRowView(rowID: "aere.remote.projectSettings.delete", label: "Delete project", controls: [deleteButton])
        let notificationsRow = SettingsRowView(rowID: "aere.remote.projectSettings.notifications", label: "Notifications", controls: [notificationsSwitch])
        agentsMayGroup.setBlocks([SettingsRowView(rowID: "aere.remote.projectSettings.agentsMay", label: "Agents may change this project", controls: [agentsMayMenu])])
        let groups: [ProjectSettingsCard.Section: [SettingsGroupView]] = [
            .general: [SettingsGroupView([nameBlock]), SettingsGroupView("Instructions", [instructions]), modelsGroup, extraModelsGroup, usageGroup,
                       SettingsGroupView([notificationsRow, archiveRow, deleteRow])],
            .memory: [notesGroup],
            .kit: [kitGroup, agentsGroup],
            .folders: [foldersGroup],
            .allowed: [agentsMayGroup, changesGroup, allowedGroup],
        ]
        for section in ProjectSettingsCard.Section.allCases {
            let page = SettingsFormView()
            page.setGroups(groups[section] ?? [])
            page.isHidden = true
            ScribbleLabels.identify(page, "aere.remote.projectSettings.page.\(section.rawValue)", label: section.title)
            pages[section] = page
            document.addSubview(page)
        }
    }

    private func wire() {
        nameBlock.nameBox.field.delegate = self
        instructions.save = { [weak self] text, before in
            guard let self else { return nil }
            self.saveInstructions(text, before: before)
            return nil
        }
        modelsView.onPress = { [weak self] role, view in self?.popModelMenu(for: role, from: view) }
        modelsView.onPressEffort = { [weak self] role, view in self?.popEffortMenu(for: role, from: view) }
        modelsView.onResetToDefaults = { [weak self] in self?.resetModels() }
        modelsView.onExpandedChanged = { [weak self] expanded in
            guard let self else { return }
            self.extraModelsGroup.isHidden = !expanded || (self.modelsLayout?.extras.isEmpty ?? true)
            self.needsLayout = true
        }
    }

    private func observe() {
        let center = NotificationCenter.default
        for name in [RemoteMachineLink.settingsDidChange, RemoteMachineLink.notesDidChange, RemoteMachines.didChange] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                let sender = note.object.map { ObjectIdentifier($0 as AnyObject) }
                let changedProject = note.userInfo?["project"] as? UUID
                MainActor.assumeIsolated {
                    guard let self, self.canAct, let link = self.link else { return }
                    if name != RemoteMachines.didChange, sender != ObjectIdentifier(link) { return }
                    if name == RemoteMachineLink.settingsDidChange, let changedProject, changedProject != self.projectID { return }
                    if let latest = link.projectSettings[self.projectID] {
                        self.settings = latest
                        self.savedInstructions = latest.instructions
                    }
                    let becameReady = (link.isOn && !self.lastIsOn) || (link.capabilities.contains(.macSharesAll) && !self.lastSharesAll)
                    self.lastIsOn = link.isOn
                    self.lastSharesAll = link.capabilities.contains(.macSharesAll)
                    if becameReady, link.isOn, link.capabilities.contains(.macSharesAll) {
                        self.refreshFromHost()
                    }
                    self.reloadUI()
                }
            })
        }
    }

    private func refreshFromHost() {
        guard canAct, let link, link.isOn, link.capabilities.contains(.macSharesAll), !isFetching else { return }
        isFetching = true
        fetchGeneration += 1
        let expectedFetch = fetchGeneration
        link.fetchProjectSettings(projectID) { [weak self] fetched in
            guard let self, self.canAct, self.fetchGeneration == expectedFetch else { return }
            self.isFetching = false
            if let fetched {
                self.settings = fetched
                self.savedInstructions = fetched.instructions
            }
            self.reloadUI()
        }
    }

    private func press(_ make: @escaping (String) -> RemoteRequest, success: String? = nil, after: (() -> Void)? = nil) {
        guard canAct, let link else { return }
        guard link.isOn else {
            onNotice?("\(link.name) isn\u{2019}t reachable right now.")
            return
        }
        link.press(make) { [weak self] problem in
            guard let self, self.canAct else { return }
            if let problem { self.onNotice?(problem) } else {
                if let success { self.onSaved?(success) }
                after?()
            }
        }
    }

    func select(_ next: ProjectSettingsCard.Section) {
        guard next != section else { return }
        if nameBlock.nameBox.field.currentEditor() != nil { window?.makeFirstResponder(nil) }
        section = next
        scrollAfterShow = 0
        showSection()
    }

    private func showSection() {
        titleLabel.stringValue = section.title
        for (button, s) in zip(tabButtons, ProjectSettingsCard.Section.allCases) {
            button.isChosen = s == section
            button.setAccessibilityValue(s == section ? "selected" : "")
        }
        for (s, page) in pages { page.isHidden = s != section }
        showTitleButtons()
        needsLayout = true
        needsDisplay = true
    }

    private func showTitleButtons() {
        let canEdit = !isInvalidated && link?.isOn == true
        newNoteButton.isHidden = section != .memory || !canEdit
        addFolderButton.isHidden = section != .folders || !canEdit || settings?.folders == nil
    }

    private func reloadUI() {
        guard let link else { return }
        let remoteProject = link.project(projectID)
        let isReadOnly = isInvalidated || !link.isOn
        let icon = RemoteIn.icon(remoteProject?.icon)
        let name = remoteProject?.name ?? "Project"
        sideIcon.icon = icon
        sideName.stringValue = name
        nameBlock.iconButton.onPress = nil
        nameBlock.iconButton.isEnabled = false
        nameBlock.show(name: name, icon: icon, about: "", isReadOnly: isReadOnly)

        // Instructions
        let current = settings?.instructions ?? ""
        instructions.maxLength = settings?.most ?? ProjectInstructions.maxLength
        instructions.apply(current, isReadOnly: isReadOnly || settings == nil)

        // Models
        if let settings, !settings.models.isEmpty {
            let layout = RemoteContextFormatting.modelsLayout(from: settings)
            modelsLayout = layout
            modelsGroup.isHidden = layout.rows.isEmpty
            if !layout.rows.isEmpty {
                modelsView.apply(layout.rows, summary: layout.summary, isReadOnly: isReadOnly)
            }
            let showExtras = !layout.extras.isEmpty && (layout.summary.isCustomized || modelsView.isExpanded)
            extraModelsGroup.isHidden = !showExtras
            if !layout.extras.isEmpty {
                extraModelsGroup.setBlocks(layout.extras.enumerated().map { index, option in
                    var controls: [NSView] = []
                    if option.choice.map(RemoteOption.isGoModel) == true {
                        let goBadge = ProjectModelsView.GoBadgeView()
                        goBadge.isHidden = false
                        controls.append(goBadge)
                    }
                    let modelPicker = ScribbleMenuButton.flat(identifier: "aere.remote.projectSettings.extraModel.\(index)",
                                                              title: RemoteContextFormatting.modelOptionTitle(option))
                    modelPicker.usePopUpLook()
                    modelPicker.button.isEnabled = !isReadOnly
                    modelPicker.menuProvider = { [weak self] in self?.optionMenu(for: option, identifier: "aere.remote.projectSettings.extraModel.\(index)") ?? NSMenu() }
                    controls.append(modelPicker)
                    if let effort = settings.modelEfforts?[option.id] {
                        let effortPicker = ScribbleMenuButton.flat(identifier: "aere.remote.projectSettings.extraEffort.\(index)",
                                                                   title: RemoteContextFormatting.effortTitle(effort))
                        effortPicker.usePopUpLook()
                        effortPicker.button.isEnabled = !isReadOnly
                        effortPicker.menuProvider = { [weak self] in self?.effortMenu(for: effort, identifier: "aere.remote.projectSettings.extraEffort.\(index)") ?? NSMenu() }
                        controls.append(effortPicker)
                    }
                    let extraLogo: NSView? = {
                        guard let dot = option.id.firstIndex(of: ".") else { return nil }
                        let raw = String(option.id[option.id.index(after: dot)...])
                        guard let kind = AgentPaneAgentKind(rawValue: raw) else { return nil }
                        return AgentBrandLogoView(logo: AereAgent(kind: kind).logo, size: 22)
                    }()
                    return SettingsRowView(rowID: "aere.remote.projectSettings.extraModel.\(index)", label: option.name, controls: controls, leading: extraLogo)
                })
            }
        } else {
            modelsLayout = nil
            modelsGroup.isHidden = true
            extraModelsGroup.isHidden = true
        }

        // Usage (exact same `AgentUsageTokenSummaryBlock` as local `ProjectSettingsCard`)
        let totals = remoteProject?.tokenTotals ?? .zero
        usageGroup.isHidden = totals.isEmpty
        if !totals.isEmpty {
            var blocks: [any SettingsMeasured] = [
                AgentUsageTokenSummaryBlock(title: "Total tokens", totals: totals, identifier: "aere.remote.projectSettings.usage.total")
            ]
            if let models = totals.byModel, !models.isEmpty {
                for entry in models {
                    let agentName = AgentPaneAgentKind(rawValue: entry.agent).map { AereAgent(kind: $0).displayName } ?? entry.agent.capitalized
                    let entryTotals = RemoteUsage.TokenTotals(total: entry.total, input: entry.input, output: entry.output,
                                                              cacheRead: entry.cacheRead, cacheWrite: entry.cacheWrite)
                    blocks.append(AgentUsageTokenSummaryBlock(
                        title: "\(agentName) \u{B7} \(entry.model)",
                        totals: entryTotals,
                        identifier: "aere.remote.projectSettings.usage.model.\(entry.agent).\(entry.model)",
                        showsBreakdown: false
                    ))
                }
            }
            usageGroup.setBlocks(blocks)
        }

        // Notifications / Archive / Delete
        notificationsSwitch.isOn = remoteProject?.isMuted != true
        notificationsSwitch.isEnabled = !isReadOnly
        archiveButton.isEnabled = !isReadOnly
        deleteButton.isEnabled = !isReadOnly

        // Memory
        let projectNotes = link.notes?.projects?.first(where: { $0.id == projectID })?.notes ?? []
        if projectNotes.isEmpty {
            notesGroup.setBlocks([noMemory])
        } else {
            notesGroup.setBlocks(projectNotes.enumerated().map { index, note in
                let cleanLine = AgentMessageReply.stripMarkdown(note.line)
                let detail = SettingsText.note([note.isRule == true ? "Your rule" : nil, cleanLine, note.by]
                    .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " \u{00B7} "))
                var controls: [NSView] = []
                if !isReadOnly {
                    let edit = ScribbleNSButton.flat("Edit", identifier: "aere.remote.projectSettings.note.\(index).edit",
                                                     target: nil, action: nil)
                    let handler = RemoteClosureTarget { [weak self] in self?.editNote(note) }
                    handler.attach(to: edit)
                    let del = ScribbleNSButton.flat("Delete", identifier: "aere.remote.projectSettings.note.\(index).delete",
                                                    target: nil, action: nil)
                    let delHandler = RemoteClosureTarget { [weak self] in
                        guard let self else { return }
                        self.press({ .changeNote(id: $0, .delete(owner: self.projectID, file: note.file)) },
                                   success: "Deleted \u{201C}\(note.name)\u{201D}")
                    }
                    delHandler.attach(to: del)
                    controls = [edit, del]
                }
                return SettingsRowView(rowID: "aere.remote.projectSettings.note.\(index)", label: note.name, notes: [detail], controls: controls)
            })
        }

        // Tools and skills
        if let parts = settings?.parts {
            kitGroup.isHidden = false
            if parts.isEmpty {
                kitGroup.setBlocks([noKit])
            } else {
                kitGroup.setBlocks(parts.enumerated().map { index, part in
                    RemoteSettingsKitRow(
                        identifier: "aere.remote.projectSettings.part.\(index)",
                        name: part.name,
                        line: part.line,
                        detail: part.kind.capitalized,
                        face: RemoteContextFormatting.face(for: part.picture, name: part.name, link: link),
                        isOn: part.isOn,
                        hasProblem: part.isProblem == true,
                        isReadOnly: isReadOnly,
                        onToggle: { [weak self] on in
                            guard let self else { return }
                            self.press({ .project(id: $0, .part(project: self.projectID, part: part.id, .turn(on: on))) }) { [weak self] in
                                self?.refreshFromHost()
                            }
                        },
                        onRemove: { [weak self] in
                            guard let self else { return }
                            self.press({ .project(id: $0, .part(project: self.projectID, part: part.id, .remove)) }) { [weak self] in
                                self?.refreshFromHost()
                            }
                        }
                    )
                })
            }
        } else {
            kitGroup.isHidden = true
        }

        if let agentItems = settings?.agentItems {
            agentsGroup.isHidden = false
            if agentItems.isEmpty {
                let text = settings?.isReadingAgentItems == true ? "Looking at what your agents have\u{2026}" : "Nothing yet."
                agentsGroup.setBlocks([ProjectEmptyBlock(text, identifier: "aere.remote.projectSettings.shared.none")])
            } else {
                agentsGroup.setBlocks(agentItems.enumerated().map { index, item in
                    RemoteSettingsKitRow(
                        identifier: "aere.remote.projectSettings.shared.\(index)",
                        name: item.name,
                        line: RemoteContextFormatting.agentItemLine(item),
                        detail: item.group.rawValue.capitalized,
                        face: RemoteContextFormatting.face(for: item.picture, name: item.name, link: link),
                        isOn: item.isOn ?? true,
                        hasProblem: false,
                        isReadOnly: isReadOnly || item.isOn == nil,
                        showsRemove: false,
                        isDim: RemoteContextFormatting.isAgentItemGone(item),
                        onToggle: { [weak self] on in
                            guard let self else { return }
                            self.press({ .project(id: $0, .agentItem(project: self.projectID, item: item.id, on: on)) }) { [weak self] in
                                self?.refreshFromHost()
                            }
                        },
                        onRemove: nil
                    )
                })
            }
        } else {
            agentsGroup.isHidden = true
        }

        // Folders (reuses `ProjectFolderRowView` with remote shortened path & zero Finder!)
        if let folders = settings?.folders {
            foldersGroup.isHidden = false
            if folders.isEmpty {
                foldersGroup.setBlocks([noFolders])
            } else {
                foldersGroup.setBlocks(folders.enumerated().map { index, folder in
                    let row = ProjectFolderRowView(identifier: "aere.remote.projectSettings.folder.\(index)", path: folder.path)
                    row.isRemote = true
                    row.isReadOnly = isReadOnly
                    row.onMode = { [weak self] mode in
                        guard let self else { return }
                        self.press({ .project(id: $0, .folder(project: self.projectID, path: folder.path, .ownCopy(mode == .ownCopy))) }) { [weak self] in
                            self?.refreshFromHost()
                        }
                    }
                    row.onDelete = { [weak self] in
                        guard let self else { return }
                        self.press({ .project(id: $0, .folder(project: self.projectID, path: folder.path, .remove)) }) { [weak self] in
                            self?.refreshFromHost()
                        }
                    }
                    row.apply(RemoteContextFormatting.projectFolder(from: folder), missing: folder.isMissing == true, line: folder.line)
                    return ProjectRowBlock.around(row) { row.preferredHeight }
                })
            }
        } else {
            foldersGroup.isHidden = true
        }

        // Allowed / Agents may change / Changed by agents
        if let rawMay = settings?.agentsMay, let current = RemoteProjectSettings.AgentsMay(rawValue: rawMay) {
            agentsMayGroup.isHidden = false
            agentsMayMenu.title = current.name
            agentsMayMenu.button.isEnabled = !isReadOnly
        } else {
            agentsMayGroup.isHidden = true
        }
        let changes = settings?.changes ?? []
        changesGroup.isHidden = changes.isEmpty
        if !changes.isEmpty {
            changesGroup.setBlocks(changes.enumerated().map { index, change in
                let note = SettingsText.note("\(change.by) \u{00B7} \(change.date.formatted(date: .abbreviated, time: .shortened))" + (change.isUndone ? " \u{00B7} Undone" : ""))
                var controls: [NSView] = []
                if !isReadOnly {
                    let button = ScribbleNSButton.flat(change.isUndone ? "Put Back" : "Undo",
                                                       identifier: "aere.remote.projectSettings.change.\(index)", target: nil, action: nil)
                    let handler = RemoteClosureTarget { [weak self] in
                        guard let self else { return }
                        self.press({ .project(id: $0, .agentChange(project: self.projectID, change: change.id, isUndone: !change.isUndone)) }) { [weak self] in
                            self?.refreshFromHost()
                        }
                    }
                    handler.attach(to: button)
                    controls = [button]
                }
                return SettingsRowView(rowID: "aere.remote.projectSettings.change.\(index)", label: change.title, notes: [note], controls: controls)
            })
        }
        if let allowed = settings?.allowed {
            allowedGroup.isHidden = false
            if allowed.isEmpty {
                allowedGroup.setBlocks([noAllowed])
            } else {
                allowedGroup.setBlocks(allowed.map { rule in
                    let row = ProjectAllowedRowView(rule: ProjectContextView.Allowed(kind: rule.id, name: rule.name))
                    row.revokeButton.isHidden = isReadOnly
                    row.onDelete = isReadOnly ? nil : { [weak self] in
                        guard let self else { return }
                        self.press({ .project(id: $0, .disallow(project: self.projectID, rule: rule.id)) }) { [weak self] in
                            self?.refreshFromHost()
                        }
                    }
                    return ProjectRowBlock.around(row) { ProjectAllowedRowView.preferredHeight }
                })
            }
        } else {
            allowedGroup.isHidden = true
        }

        showTitleButtons()
        needsLayout = true
    }

    // MARK: Actions

    private func saveInstructions(_ text: String, before: String) {
        guard canAct, let link else { return }
        guard link.isOn else {
            instructions.say("That Mac isn\u{2019}t reachable right now.")
            return
        }
        link.press({ .project(id: $0, .instruct(project: self.projectID, text, before: before)) }) { [weak self] problem in
            guard let self, self.canAct else { return }
            if let problem {
                self.instructions.say(problem)
                self.onNotice?(problem)
            } else {
                self.savedInstructions = text
                self.instructions.settle(on: text)
                self.onSaved?("Saved instructions")
                self.refreshFromHost()
            }
        }
    }

    private func popModelMenu(for role: ProjectModelRole, from view: NSView) {
        let option = role == .coordinator ? modelsLayout?.coordinatorOption : modelsLayout?.threadOption
        guard let option else { return }
        optionMenu(for: option, identifier: "aere.remote.projectSettings.model.\(role.rawValue)")
            .popUp(positioning: nil, at: NSPoint(x: 0, y: view.bounds.maxY + 4), in: view)
    }

    private func popEffortMenu(for role: ProjectModelRole, from view: NSView) {
        let option = role == .coordinator ? modelsLayout?.coordinatorOption : modelsLayout?.threadOption
        guard let option, let effort = settings?.modelEfforts?[option.id] else { return }
        effortMenu(for: effort, identifier: "aere.remote.projectSettings.effort.\(role.rawValue)")
            .popUp(positioning: nil, at: NSPoint(x: 0, y: view.bounds.maxY + 4), in: view)
    }

    private func optionMenu(for option: RemoteOption, identifier: String) -> NSMenu {
        let menu = NSMenu()
        for (index, choice) in option.choices.enumerated() {
            let item = menu.addAction(choice.name, "\(identifier).\(index)") { [weak self] in
                guard let self else { return }
                self.press({ .project(id: $0, .model(project: self.projectID, option: option.id, value: choice.value)) }) { [weak self] in
                    self?.refreshFromHost()
                }
            }
            item.state = choice.value == option.value ? .on : .off
            item.toolTip = choice.line
        }
        return menu
    }

    private func effortMenu(for effort: RemoteOption, identifier: String) -> NSMenu {
        let menu = NSMenu()
        let modelValue = effort.line ?? ""
        for (index, choice) in effort.choices.enumerated() {
            let item = menu.addAction(choice.name, "\(identifier).\(index)") { [weak self] in
                guard let self else { return }
                self.press({ .project(id: $0, .modelEffort(project: self.projectID, option: effort.id, model: modelValue, value: choice.value)) }) { [weak self] in
                    self?.refreshFromHost()
                }
            }
            item.state = choice.value == effort.value ? .on : .off
            item.toolTip = choice.line
        }
        return menu
    }

    private func resetModels() {
        press({ .project(id: $0, .resetModels(project: self.projectID)) }, success: "Using AI Agents defaults") { [weak self] in
            self?.refreshFromHost()
        }
    }

    private func agentsMayMenuChoices() -> NSMenu {
        let menu = NSMenu()
        let current = settings?.agentsMay.flatMap(RemoteProjectSettings.AgentsMay.init(rawValue:))
        for (index, mode) in RemoteProjectSettings.AgentsMay.allCases.enumerated() {
            menu.addAction(mode.name, "aere.remote.projectSettings.agentsMay.\(index)") { [weak self] in
                guard let self else { return }
                self.press({ .project(id: $0, .agentsMay(project: self.projectID, mode.rawValue)) }) { [weak self] in
                    self?.refreshFromHost()
                }
            }.state = mode == current ? .on : .off
        }
        return menu
    }

    private func editNote(_ note: RemoteNote?) {
        guard canAct, let window, let link, link.isOn else { return }
        if let note {
            link.fetchNote(owner: projectID, file: note.file) { [weak self] body in
                guard let self, self.canAct, let window = self.window else { return }
                RemoteContextFormatting.presentNoteEditor(title: note.name, body: body ?? "", file: note.file, owner: self.projectID, was: body, in: window) { [weak self] name, text in
                    guard let self, self.canAct else { return }
                    self.press({ .changeNote(id: $0, .save(owner: self.projectID, file: note.file, name: name, text: text, was: body)) }, success: "Saved note")
                }
            }
        } else {
            RemoteContextFormatting.presentNoteEditor(title: "", body: "", file: nil, owner: projectID, was: nil, in: window) { [weak self] name, text in
                guard let self, self.canAct else { return }
                self.press({ .changeNote(id: $0, .save(owner: self.projectID, file: nil, name: name, text: text, was: nil)) }, success: "Saved note")
            }
        }
    }

    @objc private func tabPressed(_ sender: SettingsTabButton) {
        guard let index = tabButtons.firstIndex(where: { $0 === sender }) else { return }
        window?.makeFirstResponder(sender)
        select(ProjectSettingsCard.Section.allCases[index])
    }

    private func moveTab(from index: Int, by step: Int) {
        guard tabButtons.indices.contains(index + step) else { return }
        window?.makeFirstResponder(tabButtons[index + step])
        tabButtons[index + step].performClick(nil)
    }

    @objc private func newNotePressed() { editNote(nil) }

    @objc private func addFolderPressed() {
        guard canAct, let window, let link, link.isOn else { return }
        RemoteFolderSheet.show(for: link.id, in: window, at: nil) { [weak self] folder in
            guard let self, self.canAct else { return }
            self.press({ .project(id: $0, .folder(project: self.projectID, path: folder.path, .add)) }) { [weak self] in
                self?.refreshFromHost()
            }
        }
    }

    @objc private func notificationsSwitched() {
        press({ .project(id: $0, .mute(project: self.projectID, !self.notificationsSwitch.isOn)) })
    }

    @objc private func archivePressed() {
        guard let link else { return }
        press({ .project(id: $0, .archive(project: self.projectID)) }, success: "Archived on \(link.name)") { [weak self] in
            self?.onCancel?()
        }
    }

    @objc private func deletePressed() {
        guard let link, let project = link.project(projectID) else { return }
        ItemDeleteConfirm.ask("Remove \(project.name)? Its chats go from \(link.name).",
                              identifier: "aere.remote.projectSettings.deleteConfirm", deleteTitle: "Remove", at: deleteButton) { [weak self] in
            guard let self else { return }
            self.press({ .project(id: $0, .remove(project: self.projectID)) }) { [weak self] in
                self?.onCancel?()
            }
        }
    }

    func controlTextDidEndEditing(_ obj: Notification) {
        guard obj.object as? NSTextField === nameBlock.nameBox.field, let link, link.isOn else { return }
        let current = link.project(projectID)?.name ?? ""
        let typed = nameBlock.nameBox.field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !typed.isEmpty, typed != current else {
            nameBlock.nameBox.field.stringValue = current
            return
        }
        press({ .project(id: $0, .rename(project: self.projectID, name: typed)) })
    }

    // MARK: Layout (matches `ProjectSettingsCard`)

    override func layout() {
        super.layout()
        layoutTitle(beside: [newNoteButton, addFolderButton])
        let side = sideRect, inset = Self.inset, width = side.width - 2 * inset
        sideIcon.frame = NSRect(x: side.minX + inset + 6, y: side.minY + 18, width: 28, height: 28)
        let nameHeight = ceil(sideName.fittingSize.height)
        sideName.frame = NSRect(x: sideIcon.frame.maxX + 10, y: sideIcon.frame.midY - nameHeight / 2,
                                width: max(0, side.maxX - inset - sideIcon.frame.maxX - 10), height: nameHeight)
        var y = side.minY + 64
        for (button, s) in zip(tabButtons, ProjectSettingsCard.Section.allCases) {
            if s.startsGroup { y += 10 }
            button.frame = NSRect(x: side.minX + inset, y: y, width: width, height: SettingsTabButton.rowHeight)
            y += SettingsTabButton.rowHeight + 1
        }
        let page = pageRect, top = page.minY + 64
        scroll.frame = NSRect(x: page.minX, y: top, width: page.width, height: max(0, page.maxY - top - 4))
        guard let form = pages[section] else { return }
        let wide = scroll.contentSize.width
        let height = max(form.pageHeight(forWidth: wide) ?? 0, scroll.contentSize.height)
        document.frame = NSRect(x: 0, y: 0, width: wide, height: height)
        form.frame = document.bounds
        if let place = scrollAfterShow, window != nil {
            scrollAfterShow = nil
            scroll.contentView.scroll(to: NSPoint(x: 0, y: min(place, max(0, height - scroll.contentSize.height))))
            scroll.reflectScrolledClipView(scroll.contentView)
        }
    }
}

// MARK: - Settings row matching `ProjectKitItemView`

private final class RemoteSettingsKitRow: FlippedDrawnView, SettingsMeasured {
    private let picture: ProjectItemPictureView
    private let nameLabel = ScribbleLabels.body("", size: 15, swatch: .ink, weight: .medium)
    private let lineLabel = ScribbleLabels.body("", size: 13)
    private let detailLabel = ScribbleLabels.body("", size: 12.5)
    private let toggle: ScribbleToggle
    private let removeButton: ScribbleNSButton?
    private let onToggle: (Bool) -> Void
    private let onRemove: (() -> Void)?

    init(identifier: String, name: String, line: String, detail: String, face: ProjectItemPictureView.Face,
         isOn: Bool, hasProblem: Bool, isReadOnly: Bool, showsRemove: Bool = true, isDim: Bool? = nil,
         onToggle: @escaping (Bool) -> Void, onRemove: (() -> Void)?) {
        self.onToggle = onToggle
        self.onRemove = onRemove
        picture = ProjectItemPictureView(face)
        picture.isDim = isDim ?? !isOn
        picture.needsYou = hasProblem && !isReadOnly
        toggle = ScribbleToggle(identifier: identifier + ".toggle", label: "\(name) in this project", isOn: isOn)
        toggle.look = .onOff
        toggle.isHidden = isReadOnly
        if showsRemove, !isReadOnly, onRemove != nil {
            let button = ScribbleNSButton.flat("Remove", identifier: identifier + ".remove", target: nil, action: nil)
            removeButton = button
        } else {
            removeButton = nil
        }
        super.init(frame: .zero)
        ScribbleLabels.identify(self, identifier, label: name)
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityValue([line, detail].filter { !$0.isEmpty }.joined(separator: ", "))
        nameLabel.stringValue = name
        nameLabel.textColor = ((isDim ?? !isOn) ? AereTheme.Swatch.inkSecondary : .ink).nsColor
        lineLabel.stringValue = line
        lineLabel.textColor = (hasProblem ? AereTheme.Swatch.warningText : .inkSecondary).nsColor
        detailLabel.stringValue = detail
        for label in [nameLabel, lineLabel, detailLabel] {
            label.lineBreakMode = .byTruncatingTail
            label.setAccessibilityElement(false)
        }
        toggle.target = self
        toggle.action = #selector(flipped)
        removeButton?.target = self
        removeButton?.action = #selector(removed)
        var parts: [NSView] = [picture, nameLabel, lineLabel, detailLabel, toggle]
        if let removeButton { parts.append(removeButton) }
        parts.forEach(addSubview)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    @objc private func flipped() { onToggle(toggle.isOn) }
    @objc private func removed() { onRemove?() }

    func height(forWidth width: CGFloat) -> CGFloat { ProjectKitItemView.preferredHeight }

    override func layout() {
        super.layout()
        picture.place(NSRect(x: 10, y: (bounds.height - 36) / 2, width: 36, height: 36))
        var right = bounds.width - SettingsMetrics.rowInset
        if let removeButton {
            let size = removeButton.intrinsicContentSize
            removeButton.frame = NSRect(x: right - size.width, y: (bounds.height - size.height) / 2, width: size.width, height: size.height)
            right -= size.width + 10
        }
        if !toggle.isHidden {
            let size = toggle.intrinsicContentSize
            toggle.frame = NSRect(x: right - size.width, y: (bounds.height - size.height) / 2, width: size.width, height: size.height)
            right -= size.width + 10
        }
        let x: CGFloat = 58
        let width = max(0, right - x - 6)
        nameLabel.frame = NSRect(x: x, y: 6, width: width, height: 21)
        lineLabel.frame = NSRect(x: x, y: 27, width: width, height: 18)
        detailLabel.frame = NSRect(x: x, y: 45, width: width, height: 17)
    }
}

/// Retains a closure action on an AppKit button without subclassing.
private final class RemoteClosureTarget: NSObject {
    private static var key: UInt8 = 0
    private let action: () -> Void
    init(_ action: @escaping () -> Void) { self.action = action }
    func attach(to button: NSButton) {
        button.target = self
        button.action = #selector(fire)
        objc_setAssociatedObject(button, &Self.key, self, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
    }
    @objc private func fire() { action() }
}

// MARK: - Legacy #523 regression helpers (retained for unit test coverage)

final class RemoteKitTileView: FlippedDrawnView {
    private let name: String
    private let image: CGImage?
    private let isWhole: Bool

    init(name: String, image: CGImage?, isWhole: Bool) {
        self.name = name
        self.image = image
        self.isWhole = isWhole
        super.init(frame: NSRect(x: 0, y: 0, width: 22, height: 22))
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }
    override var intrinsicContentSize: NSSize { NSSize(width: 22, height: 22) }

    override func draw(_ dirtyRect: NSRect) {
        let rect = bounds.insetBy(dx: 0.5, dy: 0.5)
        guard ScribblePen.isFiniteRect(rect), rect.width > 0, rect.height > 0,
              let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        if let image {
            ProjectPluginPicture.draw(ctx, image: image, fillsTile: isWhole, in: rect, dark: dark)
        } else {
            ProjectPluginPicture.draw(ctx, name, logo: nil, in: rect, dark: dark)
        }
    }
}

final class RemoteGlyphIconView: FlippedDrawnView {
    private let glyph: ScribbleGlyph
    init(_ glyph: ScribbleGlyph) {
        self.glyph = glyph
        super.init(frame: NSRect(x: 0, y: 0, width: 20, height: 20))
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }
    override var intrinsicContentSize: NSSize { NSSize(width: 20, height: 20) }
    override func draw(_ dirtyRect: NSRect) {
        let inset = bounds.insetBy(dx: 2, dy: 2)
        guard ScribblePen.isFiniteRect(inset), let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        ctx.addPath(glyph.path(in: inset, seed: AereTheme.seed(for: glyph.rawValue)))
        ctx.setStrokeColor(AereTheme.Swatch.inkSecondary.cgColor(dark: dark))
        ctx.setLineWidth(1.4)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        ctx.strokePath()
    }
}
