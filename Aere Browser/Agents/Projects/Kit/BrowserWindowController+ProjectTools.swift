//
//  BrowserWindowController+ProjectTools.swift
//  Aere Browser
//
//  (Project tools, 2026-12-22) The Context tab's Tools section: adding, changing, checking, turning off and removing the
//  project's own MCP servers. Everything here is a press of the person's; no agent can reach it.
//

import AereAgentKit
import AppKit
import Foundation

extension BrowserWindowController {
    func wireProjectTools(_ context: ProjectContextView) {
        context.onAddTool = { [weak self] in self?.showProjectMarket() }
        context.onEditTool = { [weak self] id in self?.editProjectTool(id) }
        context.onCheckTool = { [weak self] id in self?.checkProjectTool(id) }
        context.onSwitchTool = { [weak self] id, isOn in
            guard let self, let project = self.openProjectID else { return }
            ProjectKit.setOn(isOn, id, in: project)
            self.projectKitChanged(in: project)
        }
        context.onRemoveTool = { [weak self] id in self?.removeProjectTool(id) }
    }

    /// (Play-test) A box nobody has written in yet is a new chat to the person, but its agent may be running already, and
    /// agents read their tools and skills only when they start: that box starts again, with what is typed in it.
    func projectKitChanged(in project: UUID, says: Bool = true) {
        refreshProjectDesk()
        if let box = agentPaneController.chat, box.projectSpaceID == project, box.isNewChat || box.isNewCoordinatorBox {
            agentPaneController.restartNewChat()
        }
        if says { sayWhenKitApplies(in: project) }
    }

    /// Whether a chat of the project has its agent running.
    func hasOpenChat(in project: UUID) -> Bool {
        ProjectSpaces.allChats.contains { chat in
            chat.projectSpaceID == project && ![.closed, .resting].contains(chat.phase) && chat.agentProcessIdentifier != nil
        }
    }

    /// Open chats read the project's tools and skills when their agent starts.
    /// False (and nothing said) when the project has none open.
    @discardableResult
    func sayWhenKitApplies(in project: UUID) -> Bool {
        guard hasOpenChat(in: project) else { return false }
        rootView.pageNotice.show("New chats use this now. Open chats do when their agent next starts.", kind: .info)
        return true
    }

    /// The card for tool `id`, or (nil) a new one.
    func editProjectTool(_ id: UUID?) {
        guard let project = openProjectID, openProject?.isArchived == false else { return }
        let tool = id.flatMap { ProjectKit.tool($0, in: project) }
        if id != nil, tool == nil { return refreshProjectDesk() }
        let card = ProjectToolCard(editing: tool)
        let saved = Set(tool?.keyNames ?? [])
        // The tool as the card has it (a new one keeps one id through its checks).
        let toolID = tool?.id ?? UUID()
        func made(_ draft: ProjectToolDraft) -> ProjectTool {
            var made = ProjectTool(id: toolID, name: draft.trimmedName, target: draft.trimmedTarget, keyNames: draft.filledKeys.map(\.name),
                                   isOn: tool?.isOn ?? true)
            made.origin = tool?.origin
            // (As it is now: the person may have signed in since the card opened. A sign-in is to one address.)
            if let now = ProjectKit.tool(toolID, in: project), now.target == made.target { made.signIn = now.signIn }
            return made
        }
        func typedKeys(_ draft: ProjectToolDraft) -> [String: String] {
            Dictionary(draft.filledKeys.compactMap { key in key.value.map { (key.name, $0) } }, uniquingKeysWith: { _, last in last })
        }
        card.problem = { draft in
            draft.problem(others: ProjectKit.tools(in: project).filter { $0.id != toolID }, savedKeys: saved)
        }
        card.check = { draft in
            var keys = typedKeys(draft)
            if draft.filledKeys.contains(where: { $0.value == nil }) {
                guard let kept = await ProjectKit.keys.keys(of: toolID, project: project) else {
                    return .init(problem: "Aere couldn't read the saved key from your Keychain.")
                }
                keys.merge(kept) { typed, _ in typed }
            }
            return await ProjectToolStarter.check(made(draft), keys: keys, in: project)
        }
        card.save = { draft, found in
            var tool = made(draft)
            tool.toolCount = found.problem == nil ? found.tools.count : nil
            tool.problem = found.problem
            if let wanted = found.signIn {
                tool.signIn = .init(isDone: tool.signIn?.isDone ?? false, metadata: wanted.metadata, scope: wanted.scope)
            } else if found.problem == nil, tool.signIn?.isDone == false {
                tool.signIn = nil
            }
            return await ProjectKit.save(tool, keys: typedKeys(draft), in: project)
        }
        card.onCancel = { [weak self] in self?.dismissOverlay() }
        card.onSaved = { [weak self, weak card] in
            guard let self else { return }
            let wantsSignIn = card?.status.wantsSignIn == true
            self.dismissOverlay()
            if wantsSignIn {
                self.refreshProjectDesk()
                return self.signInToProjectTool(toolID, startsAgain: true)
            }
            self.projectKitChanged(in: project)
        }
        presentCard(card, .centered)
    }

    /// "Check Again" on a row. `done`: what was done to it just before.
    func checkProjectTool(_ id: UUID, after done: String? = nil) {
        guard let project = openProjectID, let tool = ProjectKit.tool(id, in: project) else { return }
        rootView.pageNotice.show(done.map { "\($0) \(tool.name). Checking its tools…" } ?? "Checking \(tool.name)…", kind: .info)
        Task { @MainActor [weak self] in
            guard let keys = await ProjectKit.keys.keys(of: id, project: project) else {
                self?.rootView.pageNotice.show("Aere couldn't read \(tool.name)’s key from your Keychain.", kind: .problem)
                return
            }
            let found = await ProjectToolStarter.check(tool, keys: keys, in: project)
            // (It may have been changed or removed while it was checked.)
            guard let now = ProjectKit.tool(id, in: project), now.target == tool.target, now.keyNames == tool.keyNames else { return }
            ProjectKit.note(found, of: id, in: project)
            self?.refreshProjectDesk()
            if found.signIn != nil {
                self?.rootView.pageNotice.show("\(tool.name) wants you to sign in.", kind: .info)
            } else if let problem = found.problem {
                self?.rootView.pageNotice.show("\(tool.name) couldn’t start: \(problem)", kind: .problem)
            } else {
                let count = found.tools.count
                let when = done != nil && self?.hasOpenChat(in: project) == true ? " Open chats have it when their agent next starts." : ""
                self?.rootView.pageNotice.show("\(tool.name) works: \(count) \(count == 1 ? "tool" : "tools").\(when)", kind: .saved)
            }
        }
    }

    /// At once, with Undo.
    func removeProjectTool(_ id: UUID) {
        guard let project = openProjectID, let removed = ProjectKit.remove(id, in: project) else { return }
        let keys = Task { await ProjectKit.takeKeys(of: id, in: project) }
        projectKitChanged(in: project, says: false)  // (the Undo note stands there)
        ItemUndoToast.show("Removed \(removed.tool.name) from the project", in: window,
                           failure: AereProjects.project(project) == nil ? "The project is gone" : "Already deleted") { [weak self] in
            guard ProjectKit.putBack(removed, in: project) else { return false }
            Task { @MainActor [weak self] in
                await ProjectKit.giveBackKeys(await keys.value, of: id, in: project)
                self?.projectKitChanged(in: project, says: false)  // (with its keys: an agent that starts now needs them)
            }
            self?.refreshProjectDesk()
            return true
        }
    }
}
