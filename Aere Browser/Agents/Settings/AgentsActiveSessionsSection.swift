//
//  AgentsActiveSessionsSection.swift
//  Aere Browser
//
//  (M18 integration) Settings ▸ Agents ▸ "Active sessions": the agent sessions open right now, with the two per-session
//  permissions only Aere's own UI may give (never a tool call): `run` (JS in the agent world, `AgentSafety.setRunAllowed`)
//  and upload folders (`AgentSafety.grantUploadFolder` / `revokeUploadFolders`). Both live in memory and end with the
//  session. The list follows `AgentSessionDirectory.didChangeNotification`.
//
//    `aere.settings.agents.activeSessions`          the section
//    `aere.settings.agents.activeSessionsEmpty`     note while no session is open
//    `aere.settings.agents.session.<n>`             the agent's name (accessibility value = the session id)
//    `aere.settings.agents.sessionRun.<n>`          "Allow run…" (value "off") opens the guarded run card;
//                                                   "Stop run" (value "on") takes it back at once
//    `aere.settings.agents.sessionFolders.<n>`      the granted upload folders (value = their paths, one per line)
//    `aere.settings.agents.sessionAddFolder.<n>`    "Add Upload Folder…": an NSOpenPanel for folders (test hook
//                                                   `AgentSettingsHooks.chooseUploadFolder`; never a panel under tests)
//    `aere.settings.agents.sessionRow.<n>`          the row: a right-click has all of these, ⌫ is Revoke
//    `aere.settings.agents.sessionRevoke.<n>`       takes back run and every upload folder of that session
//    `aere.settings.agents.runCard`                 `runAllow` / `runCancel`, guarded for `AgentSettingsHooks.answerDelay`
//    `aere.settings.agents.sessionProblem`          a folder that couldn't be granted, or a session that ended meanwhile
//

import AppKit
import Foundation

final class AgentsActiveSessionsSection: AgentsSectionView {
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    private final class Row {
        let session: AgentSessionID
        let view: KeyedItemView
        let name: AgentsValueLabel
        let folders: AgentsValueLabel
        let run: ScribbleNSButton
        let addFolder: ScribbleNSButton
        let revoke: ScribbleNSButton
        init(session: AgentSessionID, view: KeyedItemView, name: AgentsValueLabel, folders: AgentsValueLabel, run: ScribbleNSButton,
             addFolder: ScribbleNSButton, revoke: ScribbleNSButton) {
            self.session = session; self.view = view; self.name = name; self.folders = folders; self.run = run
            self.addFolder = addFolder; self.revoke = revoke
        }
        var views: [NSView] { [name, folders, run, addFolder, revoke] }
    }

    private var rows: [Row] = []
    private let keyed = KeyedItemList(markIdentifier: "aere.settings.agents.sessionFocusMark")
    let emptyLabel = ScribbleLabels.body("No agent is connected right now.", size: 12, swatch: .inkSecondary)
    let noteLabel = ScribbleLabels.body("Run lets an agent execute its own JavaScript in its tabs (it can then press or fill "
                                        + "anything on a site it may act on). Upload folders are the only places it may "
                                        + "attach files from. Both end with the session.",
                                        size: 12, swatch: .inkSecondary)
    let problem = ScribbleBanner(identifier: "aere.settings.agents.sessionProblem")
    let runCard: AgentsInlineCardView
    /// The session the open run card asks about.
    private(set) var pendingRunSession: AgentSessionID?
    /// The block holds the section weakly; left registered for the section's lifetime (a few pages per launch).
    private var observer: NSObjectProtocol?

    init() {
        runCard = AgentsInlineCardView(identifier: "aere.settings.agents.runCard", primaryID: "aere.settings.agents.runAllow",
                                       primaryTitle: "Allow run", secondaryID: "aere.settings.agents.runCancel",
                                       secondaryTitle: "Cancel")
        super.init(title: "Running now", identifier: "aere.settings.agents.activeSessions")
        ScribbleLabels.identify(emptyLabel, "aere.settings.agents.activeSessionsEmpty")
        ScribbleLabels.identify(noteLabel, "aere.settings.agents.activeSessionsNote")
        AgentsLayout.wrap(emptyLabel)
        AgentsLayout.wrap(noteLabel)
        runCard.onPrimary = { [weak self] in self?.allowRun() }
        runCard.onSecondary = { [weak self] in self?.cancelRun() }
        [noteLabel, emptyLabel, problem, runCard].forEach(addSubview)
        observer = NotificationCenter.default.addObserver(forName: AgentSessionDirectory.didChangeNotification, object: nil,
                                                          queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.render() }
        }
        render()
    }

    override func refresh() { render() }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        render()
    }

    override func setAgentsOn(_ on: Bool) {
        if !on { cancelRun() }
        super.setAgentsOn(on)
    }

    /// The open sessions, in the order they opened.
    private var sessions: [any AgentSessionContext] {
        guard agentsOn else { return [] }
        let open = AgentServices.shared.sessions?.openSessionIDs ?? []
        return open.compactMap { AgentSessionDirectory.session($0) }
    }

    private func isOpen(_ id: AgentSessionID) -> Bool {
        AgentServices.shared.sessions?.openSessionIDs.contains(id) == true
    }

    // MARK: Rows

    func render() {
        let list = sessions
        if let pending = pendingRunSession, !list.contains(where: { $0.id == pending }) { cancelRun() }
        emptyLabel.isHidden = !list.isEmpty
        keyed.update {
            rows.forEach { $0.view.removeFromSuperview() }
            rows = []
            makeRows(list)
            return rows.map(\.view)
        }
        AgentsLayout.setControls(in: self, enabled: agentsOn)
        relayout()
    }

    private func makeRows(_ list: [any AgentSessionContext]) {
        for (index, session) in list.enumerated() {
            let name = AgentsLayout.valueLabel(session.agent.displayName, size: 13, swatch: .ink, weight: .medium)
            AgentsLayout.expose(name, "aere.settings.agents.session.\(index)", value: session.id.rawValue)
            let folderURLs = AgentSafety.uploadFolders(forSession: session.id)
            let folders = AgentsLayout.valueLabel(folderURLs.isEmpty ? "No upload folders"
                                                  : "Uploads from " + folderURLs.map(\.path).joined(separator: ", "),
                                                  size: 11.5)
            AgentsLayout.wrap(folders)
            AgentsLayout.expose(folders, "aere.settings.agents.sessionFolders.\(index)",
                                value: folderURLs.map(\.path).joined(separator: "\n"))
            let runOn = AgentSafety.isRunAllowed(for: session.id)
            let run = ScribbleNSButton.make(runOn ? "Stop run" : "Allow run…", identifier: "aere.settings.agents.sessionRun.\(index)",
                                            target: self, action: #selector(runPressed(_:)))
            run.tag = index
            run.setAccessibilityValue(runOn ? "on" : "off")
            let add = ScribbleNSButton.make("Add Upload Folder…", identifier: "aere.settings.agents.sessionAddFolder.\(index)",
                                            target: self, action: #selector(addFolderPressed(_:)))
            add.tag = index
            let revoke = ScribbleNSButton.make("Revoke", identifier: "aere.settings.agents.sessionRevoke.\(index)",
                                               target: self, action: #selector(revokePressed(_:)))
            revoke.tag = index
            revoke.isHidden = !runOn && folderURLs.isEmpty
            let id = session.id
            let view = KeyedItemView(itemID: id.rawValue)
            ScribbleLabels.identify(view, "aere.settings.agents.sessionRow.\(index)", label: session.agent.displayName)
            if !revoke.isHidden { view.onDelete = { [weak self] in self?.revokeAll(id) } }
            view.itemMenu = { [weak self] in self?.rowMenu(id) ?? ItemMenu() }
            let row = Row(session: id, view: view, name: name, folders: folders, run: run, addFolder: add, revoke: revoke)
            row.views.forEach(view.addSubview)
            addSubview(view)
            rows.append(row)
        }
    }

    private func rowMenu(_ id: AgentSessionID) -> ItemMenu {
        guard agentsOn, isOpen(id) else { return ItemMenu() }
        let runOn = AgentSafety.isRunAllowed(for: id)
        var menu = ItemMenu(own: [
            .action(.init(runOn ? "Stop run" : "Allow run…", "aere.menu.agentSession.run") { [weak self] in self?.toggleRun(id) }),
            .action(.init("Add Upload Folder…", "aere.menu.agentSession.addFolder") { [weak self] in self?.addFolder(id) }),
        ])
        if runOn || !AgentSafety.uploadFolders(forSession: id).isEmpty {
            menu.delete = [.init("Revoke", "aere.menu.agentSession.revoke") { [weak self] in self?.revokeAll(id) }]
        }
        return menu
    }

    private func session(_ sender: NSButton) -> AgentSessionID? { rows.indices.contains(sender.tag) ? rows[sender.tag].session : nil }

    /// Agents are on and the session is still open; says so when it isn't.
    private func canChange(_ id: AgentSessionID) -> Bool {
        guard agentsOn else { return false }
        guard isOpen(id) else { sessionEnded(); return false }
        return true
    }

    private func sessionEnded() {
        problem.message = "That session has ended."
        render()
    }

    @objc private func runPressed(_ sender: NSButton) { session(sender).map(toggleRun) }

    private func toggleRun(_ session: AgentSessionID) {
        guard canChange(session) else { return }
        problem.message = nil
        if AgentSafety.isRunAllowed(for: session) {
            // Taking a permission back is always safe: at once.
            AgentSafety.setRunAllowed(false, for: session)
            render()
            return
        }
        // Giving it asks first, on a guarded card (a stale double click can't allow it).
        guard runCard.isHidden || pendingRunSession != session else { return }
        pendingRunSession = session
        let name = AgentSessionDirectory.session(session)?.agent.displayName ?? "this agent"
        runCard.titleLabel.stringValue = "Let \(name) run its own JavaScript?"
        runCard.bodyLabel.stringValue = "It runs in the agent's tabs, only on sites you let it act on, until this session ends. "
            + "It can press or fill anything there, including fields agents are otherwise kept out of."
        runCard.present()
        relayout()
        reveal(runCard)
    }

    private func allowRun() {
        guard agentsOn, !runCard.isHidden, let session = pendingRunSession else { return }
        runCard.dismiss()
        pendingRunSession = nil
        guard isOpen(session) else { sessionEnded(); return }
        AgentSafety.setRunAllowed(true, for: session)
        render()
    }

    private func cancelRun() {
        runCard.dismiss()
        pendingRunSession = nil
        relayout()
    }

    @objc private func addFolderPressed(_ sender: NSButton) { session(sender).map(addFolder) }

    private func addFolder(_ session: AgentSessionID) {
        guard canChange(session) else { return }
        problem.message = nil
        chooseFolder(for: session) { [weak self] url in
            guard let self, let url else { return }
            guard self.agentsOn, self.isOpen(session) else { return self.sessionEnded() }
            if !AgentSafety.grantUploadFolder(url, for: session) {
                self.problem.message = "Choose a folder that exists."
            }
            self.render()
        }
    }

    /// The real app asks with an open panel for folders; tests answer through the hook, and the XCTest host never shows
    /// a panel without one.
    private func chooseFolder(for session: AgentSessionID, completion: @escaping @MainActor (URL?) -> Void) {
        if let hook = AgentSettingsHooks.chooseUploadFolder { return completion(hook(session)) }
        if AereBuildIdentity.isXCTestHostProcess
            || AereLaunchOptions.current.isNonIntrusiveTesting { return completion(nil) }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = false
        panel.prompt = "Allow Uploads"
        panel.message = "The agent may attach files from inside this folder until its session ends."
        if let window {
            panel.beginSheetModal(for: window) { response in
                let url = response == .OK ? panel.url : nil
                MainActor.assumeIsolated { completion(url) }
            }
        } else {
            completion(panel.runModal() == .OK ? panel.url : nil)
        }
    }

    @objc private func revokePressed(_ sender: NSButton) { session(sender).map(revokeAll) }

    private func revokeAll(_ session: AgentSessionID) {
        guard canChange(session) else { return }
        problem.message = nil
        AgentSafety.setRunAllowed(false, for: session)
        AgentSafety.revokeUploadFolders(for: session)
        if pendingRunSession == session { cancelRun() }
        render()
    }

    // MARK: Layout

    override func height(forWidth width: CGFloat) -> CGFloat { plan(width: width, apply: false) }

    override func layout() {
        super.layout()
        _ = plan(width: bounds.width, apply: true)
    }

    private func plan(width: CGFloat, apply: Bool) -> CGFloat {
        var y: CGFloat = 0
        let headerHeight = ceil(headerLabel.fittingSize.height)
        if apply { headerLabel.frame = NSRect(x: 0, y: y, width: width, height: headerHeight) }
        y += headerHeight + 8
        let noteHeight = AgentsLayout.height(of: noteLabel, width: width)
        if apply { noteLabel.frame = NSRect(x: 0, y: y, width: width, height: noteHeight) }
        y += noteHeight + 8
        if !emptyLabel.isHidden {
            let height = AgentsLayout.height(of: emptyLabel, width: width)
            if apply { emptyLabel.frame = NSRect(x: 0, y: y, width: width, height: height) }
            y += height + 6
        }
        for row in rows {
            let top = y
            let run = row.run.intrinsicContentSize
            let add = row.addFolder.intrinsicContentSize
            let revoke = row.revoke.isHidden ? .zero : row.revoke.intrinsicContentSize
            if apply {
                var right = width
                if !row.revoke.isHidden {
                    row.revoke.frame = NSRect(x: right - revoke.width, y: y, width: revoke.width, height: revoke.height)
                    right = row.revoke.frame.minX - 8
                }
                row.addFolder.frame = NSRect(x: right - add.width, y: y, width: add.width, height: add.height)
                row.run.frame = NSRect(x: row.addFolder.frame.minX - 8 - run.width, y: y, width: run.width, height: run.height)
                let height = ceil(row.name.fittingSize.height)
                row.name.frame = NSRect(x: 0, y: y + (run.height - height) / 2, width: max(40, row.run.frame.minX - 8), height: height)
            }
            y += max(run.height, add.height) + 4
            let foldersHeight = max(AgentsLayout.height(of: row.folders, width: width - 12), 14)
            if apply {
                row.folders.frame = NSRect(x: 12, y: y, width: width - 12, height: foldersHeight)
                row.view.cover(NSRect(x: 0, y: top, width: width, height: y + foldersHeight - top))
            }
            y += foldersHeight + 8
        }
        let problemHeight = problem.height(forWidth: width)
        if problemHeight > 0 {
            if apply { problem.frame = NSRect(x: 0, y: y, width: width, height: problemHeight) }
            y += problemHeight + 6
        }
        if !runCard.isHidden {
            let height = runCard.height(forWidth: width)
            if apply { runCard.frame = NSRect(x: 0, y: y + 4, width: width, height: height) }
            y += height + 8
        }
        return y
    }
}
