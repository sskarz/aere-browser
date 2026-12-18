//
//  AgentToolsSheet.swift
//  Aere Browser
//
//  (PR MCP servers & skills, 2026-12-17) "Tools & skills" for one agent (`aere.agentTools`, a sheet on Settings or on
//  the browser window, 600 pt): its MCP servers and skills, as the agent itself has them (`AgentToolsHarness`,
//  `AgentToolsSkills`). Opened from its row in Settings ▸ AI Agents ▸ Your agents ("Tools & skills", or the row's
//  right-click menu), or by typing /mcp in one of its chats when the agent itself doesn't take /mcp
//  (`AgentToolsChatCommand`); a chat passes its folder, so that project's servers and skills show too.
//
//    `aere.agentTools.title`             "<Agent> · Tools & skills"
//    `aere.agentTools.project`           which project is shown ("No project: …" from Settings)
//    `aere.agentTools.servers`           the servers' block (value: loading | ready | failed | missing)
//    `aere.agentTools.server.<name>`     a server's row (KeyedItemView: ⌫ Remove…, right-click: Sign In, Copy Command,
//                                        Remove…); its `…status.<name>` (value connected | needsSignIn | failed | …),
//                                        `…signIn.<name>` ("Sign in"), `…removeServer.<name>` ("Remove")
//    `aere.agentTools.addServer`         "+ Add a server…": the form below opens
//    `aere.agentTools.serverName`, `aere.agentTools.serverTarget`  its fields; `aere.agentTools.scope.<scope>` the
//                                        scope buttons (the agent's own default first); `aere.agentTools.preview` what
//                                        it will run and the agent's own command that adds it, shown before adding;
//                                        `aere.agentTools.confirmAdd` / `aere.agentTools.cancelAdd` (Esc)
//    `aere.agentTools.removeAsk`         the question before a server is removed (Undo can't bring it back: it lives
//                                        in the agent's own settings)
//    `aere.agentTools.skill.<folder>`    a skill's row (⌫ Move to Trash with Undo; right-click: Show in Finder, Move to
//                                        Trash); `…showSkill.<folder>`, `…removeSkill.<folder>`
//    `aere.agentTools.addSkill`          "Add a skill…": a folder with a SKILL.md, copied into the agent's own folder
//    `aere.agentTools.message`           what the last action did, or why it failed
//    `aere.agentTools.done`              closes the sheet (Esc, Return)
//

import AppKit
import Foundation

@MainActor
final class AgentToolsSheetController: NSObject {
    private(set) static var current: AgentToolsSheetController?

    let kind: AgentPaneAgentKind
    private(set) var project: URL?
    let view: AgentToolsSheetView
    private var panel: NSPanel?
    private var parentCloseObserver: NSObjectProtocol?
    private(set) var harness: (any AgentToolsHarness)?
    private(set) var servers: [AgentToolsServer] = []
    private(set) var skills: [AgentToolsSkill] = []
    /// The servers' state: loading, ready, failed, missing.
    private(set) var state = "loading"
    /// Claude Code's config folder when CLAUDE_CONFIG_DIR moves it (Claude Code's sheet only).
    private(set) var claudeDir: URL?
    /// What is running now (an add, a removal, a sign-in): nothing else starts meanwhile.
    private(set) var busy = false
    private var loadGeneration = 0
    /// (Tests) The folder "Add a skill…" picks instead of an open panel.
    static var testSkillPick: URL?
    /// (Tests) Answers the remove question without showing it.
    static var testConfirmsRemoval: Bool?

    var agentName: String { AereAgent(kind: kind).displayName }

    private init(kind: AgentPaneAgentKind, project: URL?) {
        self.kind = kind
        self.project = project
        view = AgentToolsSheetView(kind: kind)
        super.init()
        view.controller = self
    }

    private static var quitObserver: NSObjectProtocol?
    /// (Tests) Where the last skill moved to the Trash is there (nil once Undo put it back), so a test can clean up.
    private(set) static var lastTrashed: URL?
    /// What an add or remove said after its sheet closed (it runs to its end, never cut off mid-write): shown by the
    /// next sheet that opens.
    private(set) static var heldNote: String?

    /// Shows what a change that finished after its sheet closed said: in the sheet open now, else the next one.
    private static func leaveNote(_ message: String) {
        let note = "After Tools & skills closed: \(message)"
        if let current, current.panel != nil {
            current.view.setMessage(note)
        } else {
            heldNote = note
        }
    }

    /// Opens the sheet for `kind` on `window` (`project`: the chat's folder). One sheet at a time.
    @discardableResult
    static func present(_ kind: AgentPaneAgentKind, project: URL? = nil, in window: NSWindow) -> AgentToolsSheetController {
        if let current {
            if current.kind == kind, current.project == project, let panel = current.panel, panel.sheetParent != nil {
                panel.makeKeyAndOrderFront(nil)
                return current
            }
            current.close()
        }
        let controller = AgentToolsSheetController(kind: kind, project: project)
        controller.begin(in: window)
        return controller
    }

    private func begin(in window: NSWindow) {
        let panel = AgentToolsPanel(contentRect: NSRect(x: 0, y: 0, width: AgentToolsSheetView.width, height: 420),
                                    styleMask: [.titled, .docModalWindow], backing: .buffered, defer: false)
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.contentView = view
        panel.isReleasedWhenClosed = false
        panel.appearance = window.effectiveAppearance
        self.panel = panel
        Self.current = self
        // A sign-in still waiting for the browser (or any other of the agent's commands) ends when Aere quits.
        if Self.quitObserver == nil {
            Self.quitObserver = NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification,
                                                                       object: nil, queue: nil) { _ in AgentToolsCLI.stopAll() }
        }
        parentCloseObserver = NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: window,
                                                                     queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.close() }
        }
        view.onResize = { [weak self] in self?.fitPanel() }
        view.render()
        fitPanel()
        window.beginSheet(panel)
        let note = Self.heldNote
        Self.heldNote = nil
        reload(message: note)
    }

    private func fitPanel() {
        guard let panel else { return }
        let size = NSSize(width: AgentToolsSheetView.width, height: view.fittingHeight())
        if panel.contentRect(forFrameRect: panel.frame).size != size { panel.setContentSize(size) }
    }

    func close() {
        loadGeneration += 1
        if let parentCloseObserver {
            NotificationCenter.default.removeObserver(parentCloseObserver)
            self.parentCloseObserver = nil
        }
        ItemDeleteConfirm.withdraw(askedIn: view)
        // Lists and sign-ins stop; an add or remove finishes and leaves its result for the next sheet (`leaveNote`).
        AgentToolsCLI.stopOnClose()
        if let panel, let parent = panel.sheetParent { parent.endSheet(panel) }
        panel?.orderOut(nil)
        panel = nil
        if Self.current === self { Self.current = nil }
    }

    // MARK: Loading

    /// Reads the agent's servers (through its own program) and skills again.
    func reload(message: String? = nil) {
        loadGeneration += 1
        let mine = loadGeneration
        state = "loading"
        view.render()
        if let message { view.setMessage(message) }
        let home = AgentToolsServices.home
        Task { [weak self] in
            guard let self else { return }
            // The skills are read off the main thread (folders and each SKILL.md's front matter).
            await self.listSkills(home: home, generation: mine)
            guard AereSettings.shared.agentsEnabled else {
                self.state = "missing"
                self.view.setMessage("Agents are switched off. Turn them on in Settings ▸ AI Agents.")
                self.view.render()
                return
            }
            if self.harness == nil { self.harness = await AgentToolsServices.harness(for: self.kind) }
            // CLAUDE_CONFIG_DIR moves Claude Code's own skills (and OpenCode, which reads them, keeps ~/.claude).
            if self.kind == .claude {
                let dir = await AgentToolsServices.claudeDir()
                if dir != self.claudeDir {
                    self.claudeDir = dir
                    await self.listSkills(home: home, generation: mine)
                }
            }
            guard self.loadGeneration == mine else { return }
            guard let harness = self.harness else {
                self.state = "missing"
                self.view.setMessage("\(self.agentName) isn't on this Mac yet. Set it up in Settings ▸ AI Agents ▸ Your agents first.")
                self.view.render()
                return
            }
            do {
                let list = try await harness.servers(project: self.project)
                guard self.loadGeneration == mine else { return }
                let marked = list.map(Self.markingAeres)
                // The agent's own servers first, in its order; then the account's connectors and plugins' servers.
                let fromElsewhere: (AgentToolsServer) -> Bool = { $0.scope == .account || $0.scope == .plugin }
                self.servers = marked.filter { !fromElsewhere($0) } + marked.filter(fromElsewhere)
                self.state = "ready"
            } catch {
                guard self.loadGeneration == mine else { return }
                self.servers = []
                self.state = "failed"
                self.view.setMessage(error.localizedDescription)
            }
            self.view.render()
        }
    }

    /// Reads the skills off the main thread, then shows them (unless a newer load started meanwhile).
    private func listSkills(home: URL, generation: Int) async {
        let (kind, project, claudeDir) = (kind, project, claudeDir)
        let listed = await AgentToolsFiles.offMain { AgentToolsSkills.list(kind, home: home, project: project, claudeDir: claudeDir) }
        guard loadGeneration == generation else { return }
        skills = listed
        view.render()
    }

    // MARK: Project

    func chooseProject() {
        guard let window = panel else { return }
        let open = NSOpenPanel()
        open.canChooseDirectories = true
        open.canChooseFiles = false
        open.allowsMultipleSelection = false
        open.prompt = "Show This Project"
        open.message = "Pick a project folder to see its own servers and skills too."
        open.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let url = open.url else { return }
            self?.project = url
            self?.reload()
        }
    }

    // MARK: Servers

    /// The command the form's draft would run (nil: it isn't ready).
    func preview(_ draft: AgentToolsDraft) -> (runs: String, command: String)? {
        guard let harness, !draft.trimmedName.isEmpty, !draft.trimmedTarget.isEmpty else { return nil }
        let runs = draft.isURL ? "It connects to \(draft.trimmedTarget)"
                               : "It runs " + draft.words.map(AgentToolsDraft.shellQuoted).joined(separator: " ")
        let command = harness.addCommand(draft, project: project)
        let typed = ([harness.programName] + command.arguments).map(AgentToolsDraft.shellQuoted).joined(separator: " ")
        let place = command.folder.map { " (in \($0.lastPathComponent))" } ?? ""
        return (runs, "\(agentName) adds it with: \(typed)\(place)")
    }

    func addServer(_ draft: AgentToolsDraft) {
        guard let harness, !busy else { return }
        if let problem = draft.problem(existing: servers) { return view.showFormProblem(problem) }
        busy = true
        view.setMessage("Adding \(draft.trimmedName) to \(agentName)…")
        view.render()
        let (agentName, project) = (agentName, project)
        Task { [weak self] in
            do {
                try await harness.add(draft, project: project)
                guard let self, self.panel != nil else {
                    return Self.leaveNote("\(draft.trimmedName) is added to \(agentName). It uses it in new chats.")
                }
                self.busy = false
                self.view.closeForm()
                self.reload(message: "\(draft.trimmedName) is added. \(self.agentName) uses it in new chats.")
            } catch {
                guard let self, self.panel != nil else { return Self.leaveNote(error.localizedDescription) }
                self.busy = false
                self.view.showFormProblem(error.localizedDescription)
                self.view.render()
            }
        }
    }

    func askRemove(_ server: AgentToolsServer, at anchor: NSView) {
        guard !busy else { return }
        guard server.isRemovable else { return view.setMessage(server.managedElsewhere ?? "") }
        let place = server.scope == .everywhere ? "anywhere" : "in this project"
        let question = "Remove \(server.name) from \(agentName)? \(agentName) stops using it \(place). To use it again, add it again."
        if let answer = Self.testConfirmsRemoval {
            if answer { removeServer(server) }
            return
        }
        ItemDeleteConfirm.ask(question, identifier: "aere.agentTools.removeAsk", deleteTitle: "Remove", at: anchor) { [weak self] in
            self?.removeServer(server)
        }
    }

    func removeServer(_ server: AgentToolsServer) {
        guard let harness, !busy else { return }
        busy = true
        view.setMessage("Removing \(server.name)…")
        view.render()
        let (agentName, project) = (agentName, project)
        Task { [weak self] in
            do {
                try await harness.remove(server, project: project)
                guard let self, self.panel != nil else { return Self.leaveNote("\(server.name) is removed from \(agentName).") }
                self.busy = false
                self.reload(message: "\(server.name) is removed from \(self.agentName).")
            } catch {
                guard let self, self.panel != nil else { return Self.leaveNote(error.localizedDescription) }
                self.busy = false
                self.view.setMessage(error.localizedDescription)
                self.view.render()
            }
        }
    }

    func signIn(_ server: AgentToolsServer) {
        guard let harness, !busy else { return }
        guard harness.signInCommand(server, project: project) != nil else { return view.setMessage(harness.signInHelp(server)) }
        busy = true
        view.setMessage("Signing in to \(server.name): finish in your browser…")
        view.render()
        Task { [weak self] in
            do {
                try await harness.signIn(server, project: self?.project)
                guard let self else { return }
                self.busy = false
                self.reload(message: "You're signed in to \(server.name).")
            } catch {
                guard let self else { return }
                self.busy = false
                self.view.setMessage("\(error.localizedDescription) \(harness.signInHelp(server))")
                self.view.render()
            }
        }
    }

    func copyCommand(_ server: AgentToolsServer) {
        // The agent pane's copy board: the real clipboard, or the test session's own board under tests.
        let board = AgentPaneCodeBlockView.pasteboard
        board.clearContents()
        board.setString(server.target, forType: .string)
        view.setMessage(server.isRemote ? "Copied its address." : "Copied what it runs.")
    }

    // MARK: Skills

    var skillScopes: [AgentToolsScope] { project == nil ? [.everywhere] : [.project, .everywhere] }

    func addSkill(scope: AgentToolsScope) {
        guard let destination = AgentToolsSkills.destination(kind, home: AgentToolsServices.home, project: project, scope: scope,
                                                             claudeDir: claudeDir) else { return }
        if let picked = Self.testSkillPick { return addSkill(from: picked, to: destination) }
        guard let window = panel else { return }
        let open = NSOpenPanel()
        open.canChooseDirectories = true
        open.canChooseFiles = false
        open.allowsMultipleSelection = false
        open.prompt = "Add Skill"
        open.message = "Pick a skill's folder (the one with SKILL.md in it). Aere copies it into \(agentName)'s skills."
        open.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let url = open.url else { return }
            self?.addSkill(from: url, to: destination)
        }
    }

    private func addSkill(from folder: URL, to destination: URL) {
        // The copy is made off the main thread (a skill may hold many files).
        Task { [weak self] in
            do {
                let added = try await AgentToolsFiles.offMain { try AgentToolsSkills.add(folder, to: destination) }
                guard let self, self.panel != nil else { return }
                self.reload(message: "\(added.lastPathComponent) is added to \(self.agentName)'s skills (\(Self.shortPath(destination))).")
            } catch {
                self?.view.setMessage(error.localizedDescription)
            }
        }
    }

    func showInFinder(_ skill: AgentToolsSkill) {
        NSWorkspace.shared.activateFileViewerSelecting([skill.folder])
    }

    func trashSkill(_ skill: AgentToolsSkill) {
        guard !skill.isAeres else {
            return view.setMessage("That's Aere's own skill: it goes when you disconnect \(agentName) in Your agents.")
        }
        let trashed: URL?
        do {
            trashed = try AgentToolsSkills.trash(skill)
        } catch {
            return view.setMessage("\(skill.name) couldn't be moved to the Trash: \(error.localizedDescription)")
        }
        Self.lastTrashed = trashed
        skills.removeAll { $0.folder == skill.folder }
        reload()
        let folder = skill.folder
        ItemUndoToast.show("Moved \(skill.name) to the Trash.", in: panel, failure: "It couldn't be put back: look for it in the Trash.") { [weak self] in
            guard let trashed, AgentToolsSkills.putBack(trashed, to: folder) else { return false }
            if Self.lastTrashed == trashed { Self.lastTrashed = nil }
            self?.reload(message: "\(skill.name) is back.")
            return true
        }
    }

    static func shortPath(_ url: URL) -> String {
        let home = AgentToolsServices.home.standardizedFileURL.path
        let path = url.standardizedFileURL.path
        return path.hasPrefix(home + "/") ? "~" + path.dropFirst(home.count) : path
    }
}

extension AgentToolsSheetController {
    /// Aere's own server (the agent's connection to Aere) goes with Disconnect, like Aere's own skills.
    nonisolated static func markingAeres(_ server: AgentToolsServer) -> AgentToolsServer {
        guard server.name == "aere", server.isRemovable else { return server }
        var marked = server
        marked.managedElsewhere = "Aere's own server: it goes with Disconnect on the agent's row in Your agents."
        return marked
    }
}

/// The sheet's panel: Esc closes the add form first, then the sheet, wherever the keyboard is.
final class AgentToolsPanel: NSPanel {
    override func cancelOperation(_ sender: Any?) {
        (contentView as? AgentToolsSheetView)?.donePressed()
    }
}

// MARK: - The sheet's view

final class AgentToolsSheetView: FlippedDrawnView, NSTextFieldDelegate {
    static let width: CGFloat = 600
    static let padding: CGFloat = 24
    static let listMaxHeight: CGFloat = 470

    weak var controller: AgentToolsSheetController?
    var onResize: (() -> Void)?

    private let kind: AgentPaneAgentKind
    private let logo: AgentBrandLogoView
    let titleLabel = ScribbleLabels.body("", size: 19, swatch: .ink, weight: .bold)
    let projectLabel = ScribbleLabels.body("", size: 12, swatch: .inkSecondary)
    let projectButton = ScribbleNSButton.make("Choose a project…", identifier: "aere.agentTools.chooseProject", target: nil, action: nil)
    let messageLabel = AgentsLayout.valueLabel("", size: 12, swatch: .ink)
    let doneButton = ScribbleNSButton.make("Done", identifier: "aere.agentTools.done", style: .primary, target: nil, action: nil)
    let scroll = NSScrollView()
    let list = FlippedView()

    // The list's parts.
    let serversHeading = ScribbleLabels.body("MCP servers", size: 14.5, swatch: .ink, weight: .semibold)
    let serversNote = AgentsLayout.valueLabel("", size: 12, swatch: .inkSecondary)
    let addServerButton = ScribbleNSButton.make("+ Add a server…", identifier: "aere.agentTools.addServer", target: nil, action: nil)
    let skillsHeading = ScribbleLabels.body("Skills", size: 14.5, swatch: .ink, weight: .semibold)
    let skillsNote = ScribbleLabels.body("", size: 12, swatch: .inkSecondary)
    let addSkillButton = ScribbleNSButton.make("Add a skill…", identifier: "aere.agentTools.addSkill", target: nil, action: nil)

    // The add form.
    private(set) var formShown = false
    let nameBox = ScribbleFieldBox(identifier: "aere.agentTools.serverName", placeholder: "Name, e.g. github")
    let targetBox = ScribbleFieldBox(identifier: "aere.agentTools.serverTarget", placeholder: "Command it runs, or its https:// address")
    let previewLabel = AgentsLayout.valueLabel("", size: 12, swatch: .ink)
    let formProblem = ScribbleLabels.body("", size: 12, swatch: .accent)
    let confirmAddButton = ScribbleNSButton.make("Add", identifier: "aere.agentTools.confirmAdd", style: .primary, target: nil, action: nil)
    let cancelAddButton = ScribbleNSButton.make("Cancel", identifier: "aere.agentTools.cancelAdd", target: nil, action: nil)
    private var scopeButtons: [AgentToolsScope: ScribbleNSButton] = [:]
    private(set) var formScope: AgentToolsScope = .everywhere
    private var skillScopeButtons: [AgentToolsScope: ScribbleNSButton] = [:]

    private var serverRows: [KeyedItemView] = []
    private var skillRows: [KeyedItemView] = []
    private let keyed = KeyedItemList(markIdentifier: "aere.agentTools.focusMark")

    init(kind: AgentPaneAgentKind) {
        self.kind = kind
        logo = AgentBrandLogoView(logo: AereAgent(kind: kind).logo, size: 30)
        super.init(frame: NSRect(x: 0, y: 0, width: Self.width, height: 420))
        let name = AereAgent(kind: kind).displayName
        ScribbleLabels.identify(self, "aere.agentTools", label: "\(name) tools and skills")
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        titleLabel.stringValue = "\(name) · Tools & skills"
        ScribbleLabels.identify(titleLabel, "aere.agentTools.title")
        ScribbleLabels.identify(projectLabel, "aere.agentTools.project")
        AgentsLayout.wrap(projectLabel)
        AgentsLayout.wrap(messageLabel)
        AgentsLayout.expose(messageLabel, "aere.agentTools.message", value: "")
        AgentsLayout.wrap(serversNote)
        AgentsLayout.expose(serversNote, "aere.agentTools.servers", value: "loading")
        AgentsLayout.wrap(skillsNote)
        ScribbleLabels.identify(skillsNote, "aere.agentTools.skills")
        AgentsLayout.wrap(previewLabel)
        AgentsLayout.expose(previewLabel, "aere.agentTools.preview", value: "")
        AgentsLayout.wrap(formProblem)
        ScribbleLabels.identify(formProblem, "aere.agentTools.formProblem")
        previewLabel.font = NSFont.monospacedSystemFont(ofSize: 11.5, weight: .regular)
        previewLabel.isSelectable = true
        for (button, action) in [(projectButton, #selector(projectPressed)), (doneButton, #selector(donePressed)),
                                 (addServerButton, #selector(addServerPressed)), (addSkillButton, #selector(addSkillPressed)),
                                 (confirmAddButton, #selector(confirmAddPressed)), (cancelAddButton, #selector(cancelAddPressed))] {
            button.target = self
            button.action = action
            button.refusesFirstResponder = false
        }
        doneButton.keyEquivalent = "\r"
        for box in [nameBox, targetBox] {
            box.field.delegate = self
            box.field.target = self
            box.field.action = #selector(confirmAddPressed)
        }
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.borderType = .noBorder
        scroll.documentView = list
        [logo, titleLabel, projectLabel, projectButton, scroll, messageLabel, doneButton].forEach(addSubview)
        [serversHeading, serversNote, addServerButton, nameBox, targetBox, previewLabel, formProblem, confirmAddButton,
         cancelAddButton, skillsHeading, skillsNote, addSkillButton].forEach(list.addSubview)
        keyed.onEscape = { [weak self] in self?.donePressed() }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    // MARK: Actions

    @objc private func projectPressed() { controller?.chooseProject() }
    @objc func donePressed() {
        if formShown { return closeForm() }
        controller?.close()
    }
    @objc private func addServerPressed() { openForm() }
    @objc private func addSkillPressed() { controller?.addSkill(scope: controller?.skillScopes.first ?? .everywhere) }
    @objc private func skillScopePressed(_ sender: NSButton) {
        guard let scope = skillScopeButtons.first(where: { $0.value === sender })?.key else { return }
        controller?.addSkill(scope: scope)
    }
    @objc private func confirmAddPressed() { controller?.addServer(draft) }
    @objc private func cancelAddPressed() { closeForm() }
    @objc private func scopePressed(_ sender: NSButton) {
        guard let scope = scopeButtons.first(where: { $0.value === sender })?.key else { return }
        formScope = scope
        renderForm()
    }

    var draft: AgentToolsDraft {
        AgentToolsDraft(name: nameBox.field.stringValue, commandOrURL: targetBox.field.stringValue, scope: formScope)
    }

    func openForm() {
        guard controller?.harness != nil else { return }
        formShown = true
        formScope = controller?.harness?.addScopes(project: controller?.project).first ?? .everywhere
        formProblem.stringValue = ""
        render()
        window?.makeFirstResponder(nameBox.field)
    }

    func closeForm() {
        formShown = false
        nameBox.field.stringValue = ""
        targetBox.field.stringValue = ""
        formProblem.stringValue = ""
        render()
    }

    func showFormProblem(_ text: String) {
        formProblem.stringValue = text
        relayout()
    }

    func controlTextDidChange(_ obj: Notification) {
        formProblem.stringValue = ""
        renderForm()
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
            closeForm()
            return true
        }
        return false
    }

    override func cancelOperation(_ sender: Any?) { donePressed() }

    func setMessage(_ text: String) {
        messageLabel.stringValue = text
        messageLabel.expose(value: text)
        relayout()
    }

    // MARK: Drawing the state

    func render() {
        guard let controller else { return }
        let name = controller.agentName
        if let project = controller.project {
            projectLabel.stringValue = "Project: \(project.lastPathComponent) · what \(name) uses there and everywhere."
            projectButton.title = "Another project…"
        } else {
            projectLabel.stringValue = "What \(name) uses everywhere. Pick a project to see its own servers and skills too."
            projectButton.title = "Choose a project…"
        }
        projectButton.invalidateIntrinsicContentSize()
        let note: String = switch controller.state {
        case "loading": "Asking \(name)…"
        case "ready": controller.servers.isEmpty ? "\(name) has no MCP servers yet." : ""
        case "missing": ""
        default: "Aere couldn't read \(name)'s servers."
        }
        serversNote.stringValue = note
        serversNote.expose(value: controller.state)
        addServerButton.isEnabled = controller.harness != nil && !controller.busy && controller.state != "missing"
        renderServerRows(controller)
        renderSkillRows(controller)
        renderForm()
        relayout()
    }

    private func renderServerRows(_ controller: AgentToolsSheetController) {
        serverRows.forEach { $0.removeFromSuperview() }
        serverRows = controller.servers.map { server in
            let row = KeyedItemView(itemID: server.id, kind: "server")
            ScribbleLabels.identify(row, "aere.agentTools.server.\(server.name)", label: server.name)
            let title = ScribbleLabels.body(server.name, size: 13.5, swatch: .ink, weight: .semibold)
            let status = AgentsLayout.valueLabel(([server.scope.words] + [server.status.words].filter { !$0.isEmpty }).joined(separator: " · "),
                                                 size: 11.5, swatch: server.status == .connected ? .ink : .inkSecondary)
            AgentsLayout.expose(status, "aere.agentTools.status.\(server.name)", value: server.status.value)
            let detail = ScribbleLabels.body(server.managedElsewhere.map { server.targetLine.isEmpty ? $0 : server.targetLine + "\n" + $0 } ?? server.targetLine,
                                             size: 11.5, swatch: .inkSecondary)
            AgentsLayout.wrap(detail)
            detail.isSelectable = true
            ScribbleLabels.identify(detail, "aere.agentTools.detail.\(server.name)")
            [title, status, detail].forEach(row.addSubview)
            if server.status == .needsSignIn {
                let signIn = ScribbleNSButton.make("Sign in", identifier: "aere.agentTools.signIn.\(server.name)", style: .primary,
                                                   target: self, action: #selector(signInPressed(_:)))
                signIn.setAccessibilityLabel("Sign in to \(server.name)")
                row.addSubview(signIn)
            }
            if server.isRemovable {
                let remove = ScribbleNSButton.make("Remove", identifier: "aere.agentTools.removeServer.\(server.name)",
                                                   target: self, action: #selector(removeServerPressed(_:)))
                remove.setAccessibilityLabel("Remove \(server.name)")
                row.addSubview(remove)
                row.onDelete = { [weak self, weak row] in
                    guard let row else { return }
                    self?.controller?.askRemove(server, at: row)
                }
            }
            row.itemMenu = { [weak self, weak row] in
                var menu = ItemMenu()
                guard let self, let row else { return menu }
                if server.status == .needsSignIn || server.isRemote {
                    menu.own.append(.action(.init("Sign In…", "aere.menu.agentTools.signIn") { [weak self] in self?.controller?.signIn(server) }))
                }
                menu.own.append(.action(.init(server.isRemote ? "Copy Address" : "Copy Command", "aere.menu.agentTools.copy") { [weak self] in
                    self?.controller?.copyCommand(server)
                }))
                if server.isRemovable {
                    menu.delete = [.init("Remove…", "aere.menu.agentTools.remove") { [weak self, weak row] in
                        guard let row else { return }
                        self?.controller?.askRemove(server, at: row)
                    }]
                }
                _ = row
                return menu
            }
            list.addSubview(row)
            return row
        }
    }

    private func renderSkillRows(_ controller: AgentToolsSheetController) {
        skillRows.forEach { $0.removeFromSuperview() }
        let name = controller.agentName
        skillsNote.stringValue = controller.skills.isEmpty ? "\(name) has no skills yet. A skill is a folder with a SKILL.md that teaches the agent a task." : ""
        skillRows = controller.skills.map { skill in
            let folderName = skill.folder.lastPathComponent
            let row = KeyedItemView(itemID: skill.id, kind: "skill")
            ScribbleLabels.identify(row, "aere.agentTools.skill.\(folderName)", label: skill.name)
            let title = ScribbleLabels.body(skill.name, size: 13.5, swatch: .ink, weight: .semibold)
            var where_ = "\(skill.scope.words) · \(AgentToolsSheetController.shortPath(skill.folder.deletingLastPathComponent()))"
            if skill.isAeres { where_ += " · Added by Aere" }
            if !skill.sharedWith.isEmpty { where_ += " · \(skill.sharedWith.joined(separator: " and ")) read it too" }
            let location = ScribbleLabels.body(where_, size: 11.5, swatch: .inkSecondary)
            AgentsLayout.wrap(location)
            let summary = ScribbleLabels.body(skill.summary, size: 11.5, swatch: .inkSecondary)
            AgentsLayout.wrap(summary)
            summary.maximumNumberOfLines = 2
            summary.cell?.truncatesLastVisibleLine = true
            [title, location, summary].forEach(row.addSubview)
            let show = ScribbleNSButton.make("Show in Finder", identifier: "aere.agentTools.showSkill.\(folderName)",
                                             target: self, action: #selector(showSkillPressed(_:)))
            row.addSubview(show)
            if !skill.isAeres {
                let remove = ScribbleNSButton.make("Move to Trash", identifier: "aere.agentTools.removeSkill.\(folderName)",
                                                   target: self, action: #selector(removeSkillPressed(_:)))
                remove.setAccessibilityLabel("Move \(skill.name) to the Trash")
                row.addSubview(remove)
                row.onDelete = { [weak self] in self?.controller?.trashSkill(skill) }
            }
            row.onOpen = { [weak self] in self?.controller?.showInFinder(skill) }
            row.itemMenu = { [weak self] in
                var menu = ItemMenu()
                menu.open = [.init("Show in Finder", "aere.menu.agentTools.showSkill") { [weak self] in self?.controller?.showInFinder(skill) }]
                if !skill.isAeres {
                    menu.delete = [.init("Move to Trash", "aere.menu.agentTools.trashSkill") { [weak self] in self?.controller?.trashSkill(skill) }]
                }
                return menu
            }
            list.addSubview(row)
            return row
        }
        keyed.update { serverRows + skillRows }
        // "Add a skill…" for each place it can go (this project or everywhere).
        skillScopeButtons.values.forEach { $0.removeFromSuperview() }
        skillScopeButtons = [:]
        let scopes = controller.skillScopes
        addSkillButton.title = scopes.count > 1 ? "Add to this project…" : "Add a skill…"
        addSkillButton.invalidateIntrinsicContentSize()
        if scopes.count > 1 {
            let everywhere = ScribbleNSButton.make("Add for every project…", identifier: "aere.agentTools.addSkill.everywhere",
                                                   target: self, action: #selector(skillScopePressed(_:)))
            skillScopeButtons[.everywhere] = everywhere
            list.addSubview(everywhere)
        }
    }

    private func renderForm() {
        for view in [nameBox, targetBox, previewLabel, formProblem, confirmAddButton, cancelAddButton] as [NSView] {
            view.isHidden = !formShown
        }
        scopeButtons.values.forEach { $0.removeFromSuperview() }
        scopeButtons = [:]
        guard formShown, let controller, let harness = controller.harness else { relayout(); return }
        let scopes = harness.addScopes(project: controller.project)
        if scopes.count > 1 {
            for scope in scopes {
                let title = scope == .everywhere ? "Every project" : "This project only"
                let button = ScribbleNSButton.make(title, identifier: "aere.agentTools.scope.\(scope.rawValue)",
                                                   style: scope == formScope ? .primary : .secondary, target: self,
                                                   action: #selector(scopePressed(_:)))
                button.setAccessibilityValue(scope == formScope ? "selected" : "")
                scopeButtons[scope] = button
                list.addSubview(button)
            }
        }
        if let preview = controller.preview(draft) {
            previewLabel.stringValue = preview.runs + "\n" + preview.command
            previewLabel.expose(value: preview.command)
        } else {
            previewLabel.stringValue = "Type a name and the command it runs (or its address) to see exactly what \(controller.agentName) will run."
            previewLabel.expose(value: "")
        }
        confirmAddButton.isEnabled = !controller.busy
        relayout()
    }

    @objc private func signInPressed(_ sender: NSButton) {
        guard let server = server(for: sender, prefix: "aere.agentTools.signIn.") else { return }
        controller?.signIn(server)
    }

    @objc private func removeServerPressed(_ sender: NSButton) {
        guard let server = server(for: sender, prefix: "aere.agentTools.removeServer.") else { return }
        controller?.askRemove(server, at: sender)
    }

    @objc private func showSkillPressed(_ sender: NSButton) {
        guard let skill = skill(for: sender, prefix: "aere.agentTools.showSkill.") else { return }
        controller?.showInFinder(skill)
    }

    @objc private func removeSkillPressed(_ sender: NSButton) {
        guard let skill = skill(for: sender, prefix: "aere.agentTools.removeSkill.") else { return }
        controller?.trashSkill(skill)
    }

    /// The item of the row a button sits in (by the row's full id: two skills or servers may share a name).
    private func server(for button: NSButton, prefix: String) -> AgentToolsServer? {
        guard let row = button.superview as? KeyedItemView else { return nil }
        return controller?.servers.first { $0.id == row.itemID }
    }

    private func skill(for button: NSButton, prefix: String) -> AgentToolsSkill? {
        guard let row = button.superview as? KeyedItemView else { return nil }
        return controller?.skills.first { $0.id == row.itemID }
    }

    // MARK: Layout

    private func relayout() {
        needsLayout = true
        onResize?()
    }

    /// The sheet's height: the header, the list (scrolling past `listMaxHeight`) and the footer.
    func fittingHeight() -> CGFloat {
        let width = Self.width - 2 * Self.padding
        let list = listHeight(width: width - 16)
        return headerHeight(width: width) + min(list, Self.listMaxHeight) + 12 + footerHeight(width: width)
    }

    private func headerHeight(width: CGFloat) -> CGFloat {
        let title = ceil(titleLabel.fittingSize.height)
        let projectWidth = width - projectButton.intrinsicContentSize.width - 12
        return Self.padding + max(30, title) + 8 + max(AgentsLayout.height(of: projectLabel, width: projectWidth), 28) + 14
    }

    private func footerHeight(width: CGFloat) -> CGFloat {
        let message = AgentsLayout.height(of: messageLabel, width: width - 110)
        return max(message, 30) + Self.padding
    }

    override func layout() {
        super.layout()
        let width = bounds.width - 2 * Self.padding
        let x = Self.padding
        var y = Self.padding
        let title = ceil(titleLabel.fittingSize.height)
        logo.frame = NSRect(x: x, y: y, width: 30, height: 30)
        titleLabel.frame = NSRect(x: x + 40, y: y + (30 - title) / 2, width: width - 40, height: title)
        y += max(30, title) + 8
        let button = projectButton.intrinsicContentSize
        let projectWidth = width - button.width - 12
        let projectHeight = AgentsLayout.height(of: projectLabel, width: projectWidth)
        projectLabel.frame = NSRect(x: x, y: y + max(0, (28 - projectHeight) / 2), width: projectWidth, height: projectHeight)
        projectButton.frame = NSRect(x: x + width - button.width, y: y, width: button.width, height: max(button.height, 28))
        y += max(projectHeight, 28) + 14
        let listHeight = listHeight(width: width - 16)
        let shown = min(listHeight, Self.listMaxHeight)
        scroll.frame = NSRect(x: x - 8, y: y, width: width + 16, height: shown)
        list.frame = NSRect(x: 0, y: 0, width: width + 16 - (listHeight > shown ? 14 : 0), height: listHeight)
        layoutList(width: width, apply: true)
        y += shown + 12
        let done = doneButton.intrinsicContentSize
        let doneWidth = max(done.width, 90)
        doneButton.frame = NSRect(x: x + width - doneWidth, y: y, width: doneWidth, height: max(done.height, 30))
        let messageHeight = AgentsLayout.height(of: messageLabel, width: width - doneWidth - 16)
        messageLabel.frame = NSRect(x: x, y: y + max(0, (30 - messageHeight) / 2), width: width - doneWidth - 16, height: messageHeight)
    }

    private func listHeight(width: CGFloat) -> CGFloat { layoutList(width: width, apply: false) }

    @discardableResult
    private func layoutList(width: CGFloat, apply: Bool) -> CGFloat {
        let x: CGFloat = 8
        var y: CGFloat = 4
        func put(_ view: NSView, _ frame: NSRect) { if apply { view.frame = frame } }
        // Servers.
        let addSize = addServerButton.intrinsicContentSize
        let heading = ceil(serversHeading.fittingSize.height)
        put(serversHeading, NSRect(x: x, y: y + max(0, (28 - heading) / 2), width: width - addSize.width - 12, height: heading))
        put(addServerButton, NSRect(x: x + width - addSize.width, y: y, width: addSize.width, height: max(addSize.height, 28)))
        y += 34
        if formShown {
            let fieldHeight: CGFloat = 32
            put(nameBox, NSRect(x: x, y: y, width: 170, height: fieldHeight))
            put(targetBox, NSRect(x: x + 180, y: y, width: width - 180, height: fieldHeight))
            y += fieldHeight + 8
            var bx = x
            for scope in AgentToolsScope.allCases {
                guard let button = scopeButtons[scope] else { continue }
                let size = button.intrinsicContentSize
                put(button, NSRect(x: bx, y: y, width: size.width, height: max(size.height, 26)))
                bx += size.width + 8
            }
            if !scopeButtons.isEmpty { y += 34 }
            let previewHeight = AgentsLayout.height(of: previewLabel, width: width)
            put(previewLabel, NSRect(x: x, y: y, width: width, height: previewHeight))
            y += previewHeight + 6
            let problemHeight = AgentsLayout.height(of: formProblem, width: width)
            if problemHeight > 0 {
                put(formProblem, NSRect(x: x, y: y, width: width, height: problemHeight))
                y += problemHeight + 6
            }
            let add = confirmAddButton.intrinsicContentSize
            let cancel = cancelAddButton.intrinsicContentSize
            put(confirmAddButton, NSRect(x: x + width - max(add.width, 80), y: y, width: max(add.width, 80), height: max(add.height, 28)))
            put(cancelAddButton, NSRect(x: x + width - max(add.width, 80) - 8 - max(cancel.width, 80), y: y,
                                        width: max(cancel.width, 80), height: max(cancel.height, 28)))
            y += 40
        }
        let noteHeight = AgentsLayout.height(of: serversNote, width: width)
        if noteHeight > 0 {
            put(serversNote, NSRect(x: x, y: y, width: width, height: noteHeight))
            y += noteHeight + 8
        }
        for row in serverRows { y = layoutRow(row, x: x, y: y, width: width, apply: apply) }
        y += 14
        // Skills.
        let skillAdd = addSkillButton.intrinsicContentSize
        let everywhere = skillScopeButtons[.everywhere]
        let everywhereSize = everywhere?.intrinsicContentSize ?? .zero
        let buttonsWidth = skillAdd.width + (everywhere == nil ? 0 : everywhereSize.width + 8)
        let skillsHeadingHeight = ceil(skillsHeading.fittingSize.height)
        put(skillsHeading, NSRect(x: x, y: y + max(0, (28 - skillsHeadingHeight) / 2), width: width - buttonsWidth - 12, height: skillsHeadingHeight))
        if let everywhere {
            put(everywhere, NSRect(x: x + width - everywhereSize.width, y: y, width: everywhereSize.width, height: max(everywhereSize.height, 28)))
        }
        put(addSkillButton, NSRect(x: x + width - buttonsWidth, y: y, width: skillAdd.width, height: max(skillAdd.height, 28)))
        y += 34
        let skillsNoteHeight = AgentsLayout.height(of: skillsNote, width: width)
        if skillsNoteHeight > 0 {
            put(skillsNote, NSRect(x: x, y: y, width: width, height: skillsNoteHeight))
            y += skillsNoteHeight + 8
        }
        for row in skillRows { y = layoutRow(row, x: x, y: y, width: width, apply: apply) }
        return y + 6
    }

    /// A row: its labels on the left (title, then lines), its buttons on the right. Returns the y under it.
    private func layoutRow(_ row: KeyedItemView, x: CGFloat, y: CGFloat, width: CGFloat, apply: Bool) -> CGFloat {
        let buttons = row.subviews.compactMap { $0 as? ScribbleNSButton }
        let labels = row.subviews.compactMap { $0 as? NSTextField }
        let buttonsWidth = buttons.reduce(CGFloat(0)) { $0 + $1.intrinsicContentSize.width + 8 }
        let textWidth = max(80, width - buttonsWidth - 8)
        var height: CGFloat = 0
        var frames: [(NSView, NSRect)] = []
        for label in labels where !label.stringValue.isEmpty {
            let h = label.maximumNumberOfLines == 1 || label.lineBreakMode != .byWordWrapping
                ? ceil(label.fittingSize.height) : AgentsLayout.height(of: label, width: textWidth)
            frames.append((label, NSRect(x: x, y: y + 8 + height, width: textWidth, height: h)))
            height += h + 2
        }
        let rowHeight = max(44, height + 14)
        if apply {
            row.cover(NSRect(x: x, y: y, width: width, height: rowHeight), outset: NSSize(width: 6, height: 0))
            frames.forEach { $0.0.frame = $0.1 }
            var bx = x + width
            for button in buttons.reversed() {
                let size = button.intrinsicContentSize
                bx -= size.width
                button.frame = NSRect(x: bx, y: y + (rowHeight - max(size.height, 26)) / 2, width: size.width, height: max(size.height, 26))
                bx -= 8
            }
        }
        return y + rowHeight + 2
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ScribbleTexture.fillPaper(ctx, rect: bounds, dark: AereTheme.Swatch.isDark(effectiveAppearance),
                                  scale: window?.backingScaleFactor ?? 2)
    }
}
