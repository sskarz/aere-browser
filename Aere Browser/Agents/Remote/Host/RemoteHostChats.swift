//
//  RemoteHostChats.swift
//  Aere Browser
//
//  (Your Machines, step 1, 2026-12-22) What a device sees of this Mac: its projects with their threads, and one chat. Only
//  projects: chats outside them, archived projects and anything being deleted stay here.
//

import AereAgentKit
import Foundation

@MainActor
enum RemoteHostChats {
    /// The newest finished threads of a project that travel (all others do).
    static let maxResolved = 50

    static func projects() -> RemoteProjects {
        let open = AereProjects.allOpen()
        let profiles = AereAppController.shared.workspace?.profiles ?? []
        return RemoteProjects(open.map { project in
            let model = ProjectThreadsModel.build(for: project.id, shown: nil)
            // No page of this project needs to be open here for that (`RemoteHost.followPullStates`).
            model.askForPullStates()
            let rows = travelling(model)
            return RemoteProject(id: project.id, name: project.name, icon: RemoteOut.icon(project.icon),
                                 folderLine: AgentPaneController.folderLine(of: project),
                                 profile: profiles.count > 1 ? profiles.first { $0.id == project.profileID }?.name : nil,
                                 needsYou: ProjectSpaces.inboxCount(in: project.id), coordinator: coordinator(of: project),
                                 threads: rows.map(RemoteOut.thread))
        }, opensPorts: true)
    }

    /// The rows another Mac gets, in the order of the panel's groups.
    static func travelling(_ model: ProjectThreadsModel) -> [ProjectThreadsModel.Row] {
        ProjectThreadsModel.Group.allCases.flatMap { group in
            let rows = model.rows(in: group)
            return group == .resolved ? Array(rows.prefix(maxResolved)) : rows
        }
    }

    private static func coordinator(of project: AereProject) -> RemoteThread? {
        if let chat = ProjectSpaces.coordinator(in: project.id) {
            // The box nobody wrote in yet is this Mac's own.
            guard !chat.isNewCoordinatorBox else { return nil }
            let status = ProjectSpaces.status(of: chat)
            let group = switch status.kind {
            case .needsYou, .failed: "needsYou"
            case .working, .starting, .waiting: "working"
            default: "idle"
            }
            return RemoteThread(id: chat.projectKey, title: ProjectSpaces.title(of: chat), agent: chat.choice.kind.rawValue,
                                agentName: chat.choice.displayName, group: group, line: status.line, since: chat.turnStartedAt ?? chat.lastTurnEndedAt,
                                question: chat.pendingPermission.map { "\(chat.projectKey.uuidString)|\($0.id)" })
        }
        return ProjectChatStore.coordinatorRecord(in: project.id).map { record in
            RemoteThread(id: record.key, title: record.title ?? project.name, agent: record.kind.rawValue,
                         agentName: AereAgent(kind: record.kind).displayName, since: record.updatedAt)
        }
    }

    /// Where a chat a device names is now. Nil: there is none it may see.
    enum Found {
        case live(AgentPaneChat)
        case saved(ProjectChatRecord)
    }

    static func find(_ key: UUID) -> Found? {
        guard !ProjectDeletion.isHidden(thread: key) else { return nil }
        if let chat = ProjectSpaces.allChats.first(where: { $0.projectKey == key && $0.phase != .closed }) {
            guard let project = chat.projectSpaceID, isOpen(project), !chat.isNewCoordinatorBox else { return nil }
            return .live(chat)
        }
        guard let record = ProjectChatStore.record(key), isOpen(record.projectID) else { return nil }
        return .saved(record)
    }

    static func isOpen(_ project: UUID) -> Bool { AereProjects.project(project).map { !$0.isArchived } ?? false }

    /// All of a chat, fitted for the wire.
    static func chat(_ key: UUID) -> RemoteChat? {
        switch find(key) {
        case .live(let chat):
            guard let project = chat.projectSpaceID else { return nil }
            return RemoteChat(id: key, project: project, revision: 1, state: state(of: chat), entries: chat.entries.map(RemoteOut.entry),
                              isCut: chat.droppedEntries > 0).fitted()
        case .saved(let record):
            let entries = ProjectChatStore.kinds(record.entries).enumerated().map { index, saved in
                var entry = AgentPaneEntry(id: index, kind: saved.kind)
                entry.from = saved.from
                return RemoteOut.entry(entry)
            }
            let agentName = AereAgent(kind: record.kind).displayName
            var state = RemoteChatState(title: record.title ?? agentName, agent: record.kind.rawValue, agentName: agentName,
                                        isCoordinator: record.role == .coordinator, status: RemoteOut.status(.resting),
                                        line: record.resolved ? ProjectThreadsModel.resolvedLine(record.resolvedNote) : "Asleep · a message wakes it")
            if record.isUnseen == true { state.isUnseen = true }
            return RemoteChat(id: key, project: record.projectID, revision: 1, state: state, entries: entries).fitted()
        case nil: return nil
        }
    }

    private static func state(of chat: AgentPaneChat) -> RemoteChatState {
        let status = ProjectSpaces.status(of: chat)
        let started = chat.turnStartedAt
        let waiting = chat.personQueue.items.map(\.text) + chat.queuedMessages.filter { AgentPaneChat.isThePersons($0.from) }.map(\.text)
        var closed: String?
        if case .failed(let why) = chat.phase { closed = why }
        var state = RemoteChatState(title: ProjectSpaces.title(of: chat), agent: chat.choice.kind.rawValue, agentName: chat.choice.displayName,
                                    isCoordinator: chat.isCoordinator, status: RemoteOut.status(status.kind), line: status.line,
                                    turnSeconds: started.map { max(0, Date().timeIntervalSince($0)) },
                                    turn: started.map { Int($0.timeIntervalSinceReferenceDate * 1000) },
                                    waiting: waiting,
                                    ask: chat.pendingPermission.map { RemoteOut.ask($0, holdsTurn: !chat.localQuestions.contains($0.id)) },
                                    asksMore: max(0, chat.permissionQueue.count - 1), closed: closed)
        if chat.hasUnseenFinish { state.isUnseen = true }
        return state
    }
}
