//
//  BrowserWindowController+Coordinator.swift
//  Aere Browser
//
//  (Agents redesign PR 4, 2026-12-14) The window's side of a project's coordinator: the threads panel's rows, changing
//  the coordinator's agent (it carries on with a summary, like Switch agent), and "Things threads may do without
//  asking…".
//

import AppKit
import Foundation

extension BrowserWindowController {
    /// A threads panel row: a running thread opens; one asleep since Aere restarted is reopened (with its history).
    func openThreadsPanelRow(_ id: ProjectThreadsModel.RowID) {
        switch id {
        case .live(let key):
            guard let chat = ProjectSpaces.allChats.first(where: { $0.projectKey == key }) else { return }
            openProjectThread(ObjectIdentifier(chat))
        case .saved(let key):
            guard let record = ProjectChatStore.record(key) else { return }
            let pane = agentPaneController
            if pane.reopenProjectChat(record, shows: true) == nil {
                rootView.pageNotice.show("\(AereAgent(kind: record.kind).displayName) isn't set up on this Mac any more, so that thread can't be reopened.",
                                         kind: .problem)
            } else if record.resolved, var reopened = ProjectChatStore.record(record.key) {
                // Resolved: it comes back as it was (the person asked for it again).
                reopened.resolved = false
                ProjectChatStore.save(reopened)
            }
            refreshProjectDesk()
        }
    }

    /// "Change coordinator agent…": a coordinator that was talked to carries on with the other agent, from a summary
    /// the person can edit (as Switch agent); otherwise the project's coordinator agent just changes.
    func changeCoordinatorAgent(of id: UUID, to kind: AgentPaneAgentKind) {
        let live = ProjectSpaces.coordinator(in: id)
        if let live, live.choice.kind == kind { return AereProjects.edit(id) { $0.coordinator = kind } }
        if let live, let owner = ProjectSpaces.controller(of: live), !live.isNewCoordinatorBox {
            Task { @MainActor in
                guard let choice = await ProjectSpaces.availableChoice(kind) else { return }
                owner.switchAgent(of: live, to: choice)
            }
            return
        }
        AereProjects.edit(id) { $0.coordinator = kind }
        if let live, let owner = ProjectSpaces.controller(of: live), owner.chat === live,
           let choice = owner.readyChoices.first(where: { $0.kind == kind }) {
            owner.restartNewChat(with: choice)
        }
    }

    /// (Tests) What the "Things threads may do without asking" sheet answers (it isn't shown): the kinds to keep.
    static var testThingsThreadsMayDoAnswer: (([String]) -> [String])?

    /// Lists what the person said this project's threads may do without asking; unticking one takes it back.
    func showThingsThreadsMayDo(_ id: UUID) {
        let kinds = ProjectCoordinator.allowedKinds(in: id)
        guard !kinds.isEmpty else { return }
        let apply: ([String]) -> Void = { keep in
            for kind in kinds where !keep.contains(kind) { ProjectCoordinator.revoke(kind, in: id) }
        }
        if let answer = Self.testThingsThreadsMayDoAnswer { return apply(answer(kinds)) }
        guard let window else { return }
        let alert = NSAlert()
        alert.messageText = "Things threads may do without asking"
        alert.informativeText = "In \(AereProjects.project(id)?.name ?? "this project"), threads do these without asking you first. "
            + "Untick one to be asked again."
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        let boxes = kinds.map { kind -> NSButton in
            let box = NSButton(checkboxWithTitle: ProjectCoordinator.kindName(kind), target: nil, action: nil)
            box.state = .on
            box.identifier = NSUserInterfaceItemIdentifier("aere.allowed.\(kind)")
            stack.addArrangedSubview(box)
            return box
        }
        stack.frame = NSRect(x: 0, y: 0, width: 280, height: CGFloat(kinds.count) * 24)
        alert.accessoryView = stack
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Cancel")
        alert.beginSheetModal(for: window) { response in
            guard response == .alertFirstButtonReturn else { return }
            MainActor.assumeIsolated { apply(zip(kinds, boxes).filter { $0.1.state == .on }.map(\.0)) }
        }
    }
}
