//
//  RemoteHostChats.swift
//  Aere Browser
//
//  (Your Machines, step 1, 2026-12-22) What a device sees of this Mac: its projects with their threads, its chats outside
//  projects, and one chat. Archived projects, private windows and anything being deleted stay here.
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
            let projectTotals = ProjectTokenRollup.totals(in: project.id)
            return RemoteProject(id: project.id, name: project.name, icon: RemoteOut.icon(project.icon),
                                 folderLine: AgentPaneController.folderLine(of: project),
                                 profile: profiles.count > 1 ? profiles.first { $0.id == project.profileID }?.name : nil,
                                 needsYou: ProjectSpaces.inboxCount(in: project.id), coordinator: coordinator(of: project),
                                 threads: rows.map { row in
                var thread = RemoteOut.thread(row)
                if let chat = ProjectSpaces.allChats.first(where: { $0.projectKey == thread.id }) { sayProblem(of: chat, in: &thread) }
                return thread
            }, threadAgent: ProjectModels.threadAgent(of: project)?.rawValue, threadModels: models(for: .thread, in: project.id), isMuted: ProjectSpaces.isMuted(project.id) ? true : nil,
                                 coordinatorModels: models(for: .coordinator, in: project.id),
                                 tokenTotals: projectTotals.isEmpty ? nil : projectTotals)
        }, opensPorts: true, agents: RemoteHostProjects.agents ?? [], looksForAgents: RemoteHostProjects.agents == nil ? true : nil,
           about: RemoteDirectCenter.shared.about, chats: plain(), takesPicks: true, showsMedia: true, saysUsage: true, keepsNotes: true, switchesAgents: true, takesEdits: true, takesPins: true, takesFiles: true, startsThreads: true, makesProjects: true, changesProjects: true, showsArtifacts: true, listsArtifacts: true, setsUpProjects: true,
           archived: archived(), signIns: RemoteHostSignIns.shared.offers, switchesProjectAgents: true, makesFolders: true, takesFreeModes: true, takesSettings: true, takesFolders: true, changesDesigns: true, pluginAgents: RemoteHostPlugins.agents, macSharesAll: true, pinsArtifacts: true)
    }

    private static func archived() -> [RemoteProject] {
        (AereAppController.shared.workspace?.visibleProfiles ?? []).flatMap { AereProjects.list(profileID: $0.id, archived: true) }.map { RemoteProject(id: $0.id, name: $0.name, icon: RemoteOut.icon($0.icon)) }
    }

    /// As a new thread would start with each agent that is ready, or the coordinator go on with it.
    private static func models(for role: ProjectModelRole, in project: UUID) -> [String: String]? {
        let all = (RemoteHostProjects.agents ?? []).compactMap { agent -> (String, String)? in
            guard let kind = AgentPaneAgentKind(rawValue: agent.kind), let option = AgentPaneOptionsMemory.last(for: kind).first(where: \.isModel) else { return nil }
            return ProjectModels.model(for: role, kind, in: project, from: option).map { (agent.kind, $0) }
        }
        return all.isEmpty ? nil : Dictionary(all) { $1 }
    }

    /// Another Mac shows the first few and has the rest behind "Show more"; to it about 40 KB with every change. A phone gets only what changed
    /// (`RemoteProjects.leaveOutChats`).
    static let maxChats = 200

    /// The chats outside projects, open here or not, the one used last first (as in the sidebar: reading one doesn't move it).
    private static func plain() -> [RemoteThread] {
        let open = ProjectSpaces.allChats.filter(isShownPlain).map { chat -> (row: RemoteThread, used: Date) in
            let status = ProjectSpaces.status(of: chat)
            var row = RemoteThread(id: chat.projectKey, title: ProjectSpaces.title(of: chat), agent: chat.choice.kind.rawValue, agentName: chat.choice.displayName,
                                   group: group(status.kind), line: status.line, since: chat.turnStartedAt ?? chat.lastUsedAt,
                                   question: chat.pendingPermission.map { "\(chat.projectKey.uuidString)|\($0.id)" })
            if chat.hasUnseenFinish { row.isUnseen = true }
            sayProblem(of: chat, in: &row)
            return (row, chat.lastUsedAt)
        }
        let rest = ProjectSpaces.savedChats().prefix(maxChats).map { saved -> (row: RemoteThread, used: Date) in
            let name = AereAgent(kind: saved.kind).displayName
            return (RemoteThread(id: saved.wireKey, title: ProjectSpaces.recentTitle(saved), agent: saved.kind.rawValue, agentName: name, since: saved.savedAt), saved.savedAt ?? .distantPast)
        }
        return (open + rest).sorted { $0.used > $1.used }.prefix(maxChats).map(\.row)
    }

    private static func isShownPlain(_ chat: AgentPaneChat) -> Bool {
        chat.projectSpaceID == nil && !chat.isNewChat && chat.phase != .closed && ProjectSpaces.controller(of: chat)?.browser?.isIncognito != true
    }

    private static func group(_ kind: AgentPaneChatStatus.Kind) -> String {
        switch kind {
        case .needsYou, .failed: "needsYou"
        case .working, .starting, .waiting: "working"
        default: "idle"
        }
    }

    /// A turn that went wrong waits for the person until they looked: "idle" would read as done.
    private static func sayProblem(of chat: AgentPaneChat, in row: inout RemoteThread) {
        guard ["idle", "review"].contains(row.group), let problem = chat.turnProblem else { return }
        row.group = "needsYou"
        row.line = "Stopped \u{00B7} " + AgentAttentionCaption.singleLine(problem, limit: 60)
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
            var row = RemoteThread(id: chat.projectKey, title: ProjectSpaces.title(of: chat), agent: chat.choice.kind.rawValue,
                                   agentName: chat.choice.displayName, group: group(status.kind), line: status.line, since: chat.turnStartedAt ?? chat.lastTurnEndedAt,
                                   question: chat.pendingPermission.map { "\(chat.projectKey.uuidString)|\($0.id)" })
            sayProblem(of: chat, in: &row)
            return row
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
        /// Outside projects, and not open here now. Its agent brings its messages back, or else Aere's copy does.
        case asleep(AgentPaneLastChat)
    }

    static func find(_ key: UUID) -> Found? {
        guard !ProjectDeletion.isHidden(thread: key) else { return nil }
        if let chat = ProjectSpaces.allChats.first(where: { $0.projectKey == key && $0.phase != .closed }) {
            guard let project = chat.projectSpaceID else { return isShownPlain(chat) ? .live(chat) : nil }
            guard isOpen(project), !chat.isNewCoordinatorBox else { return nil }
            return .live(chat)
        }
        guard let record = ProjectChatStore.record(key) else { return ProjectSpaces.savedChats().first { $0.wireKey == key }.map(Found.asleep) }
        guard isOpen(record.projectID) else { return nil }
        return .saved(record)
    }

    static func isAsleep(_ key: UUID) -> Bool { if case .asleep? = find(key) { true } else { false } }

    static func isOpen(_ project: UUID) -> Bool { AereProjects.project(project).map { !$0.isArchived } ?? false }

    /// The folder that another device names as the chat's place: of a thread with its own copy the project's, and that it has a copy.
    static func shownFolder(of workplace: AgentChatWorkplace) -> URL? {
        workplace.folder.flatMap { AereProjects.isScratchFolder($0) || AereProjects.isThreadScratch($0) ? nil : $0 }
    }
    /// The folder which that place stands for, where the agent's commands run: in a thread with its own copy never the project's own.
    static func workingFolder(of workplace: AgentChatWorkplace) -> String? {
        shownFolder(of: workplace) == nil ? nil : workplace.workingFolder?.path
    }

    /// All of a chat, fitted for the wire.
    static func chat(_ key: UUID) -> RemoteChat? {
        switch find(key) {
        case .live(let chat):
            // While its agent brings back what was said, only that it is being opened: all of it follows at once (`RemoteHost.refresh`).
            let isComingBack = chat.projectSpaceID == nil && chat.resume != nil && !chat.hasBeenReady && chat.phase == .starting
            if chat.hasBeenReady { RemoteHostProjects.isLive(key) }
            return RemoteChat(id: key, project: chat.projectSpaceID ?? RemoteWire.noProject, revision: 1, state: state(of: chat), entries: isComingBack ? [] : chat.entries.map { RemoteOut.entry(said($0, in: chat)) },
                              isCut: chat.droppedEntries > 0).fitted()
        case .saved(let record):
            let kinds = ProjectChatStore.kinds(record.entries)
            let validCount = kinds.count
            let entries = kinds.enumerated().map { index, saved in
                var entry = AgentPaneEntry(id: index, kind: saved.kind)
                entry.from = saved.from
                entry.foldsAnswer = saved.folds
                if var reply = saved.replyTo?.sanitized() {
                    if !(0..<validCount).contains(reply.messageID) {
                        reply.messageID = AgentMessageReply.discardedMessageID
                    }
                    entry.replyTo = reply
                }
                return RemoteOut.entry(entry)
            }
            let agentName = AereAgent(kind: record.kind).displayName
            var state = RemoteChatState(title: record.title ?? agentName, agent: record.kind.rawValue, agentName: agentName,
                                        isCoordinator: record.role == .coordinator, status: RemoteOut.status(.resting),
                                        line: record.resolved ? ProjectThreadsModel.resolvedLine(record.resolvedNote) : "Asleep · a message wakes it")
            if record.isUnseen == true { state.isUnseen = true }
            return RemoteChat(id: key, project: record.projectID, revision: 1, state: state, entries: entries).fitted()
        case .asleep(let saved):
            let agentName = AereAgent(kind: saved.kind).displayName
            // Whoever looks at it gets it opened (`RemoteHost.watch`): what was said comes with that.
            let isOpening = RemoteHostProjects.isOpening(key), notice = RemoteHostProjects.openProblem(of: key) ?? "What was said here comes back when you write to it."
            var state = RemoteChatState(title: ProjectSpaces.recentTitle(saved), agent: saved.kind.rawValue, agentName: agentName,
                                        status: RemoteOut.status(isOpening ? .starting : .resting), line: isOpening ? "Opening\u{2026}" : "Asleep \u{00B7} a message wakes it")
            state.profileID = saved.profileID
            return RemoteChat(id: key, project: RemoteWire.noProject, revision: 1, state: state,
                              entries: isOpening ? [] : RemoteHostProjects.copy(of: key) ?? [RemoteEntry(id: 0, kind: "notice", text: notice)]).fitted()
        case nil: return nil
        }
    }

    /// "Your message is back in the box below" is about this Mac's box.
    private static func said(_ entry: AgentPaneEntry, in chat: AgentPaneChat) -> AgentPaneEntry {
        guard case .notice(let text, let isProblem) = entry.kind, text == AgentPaneChat.unsentNotice || text == AgentPaneChat.unsentFromAfarNotice else { return entry }
        var entry = entry
        let isWaiting = text == AgentPaneChat.unsentFromAfarNotice && !chat.unsentFromAfar.isEmpty
        entry.kind = .notice(text: isWaiting ? "Your message wasn't sent yet. It goes \(chat.waitsForSignIn ? "once \(chat.choice.displayName) is signed in" : "with your next one")." : "Your message wasn't sent.", isProblem: isProblem)
        return entry
    }

    /// As + ▸ Folder has them here.
    private static func folders(of chat: AgentPaneChat) -> [RemoteChatFolder] {
        var folders: [RemoteChatFolder] = []
        if chat.projectSpaceID == nil, let folder = chat.workplace.folder, !AereProjects.isScratchFolder(folder), !AereProjects.isThreadScratch(folder) {
            let folder = chat.pickedFolder ?? folder
            folders.append(.init(path: folder.standardizedFileURL.path, name: FileManager.default.displayName(atPath: folder.path),
                                 ownCopy: chat.workplace.mode == .ownCopy ? true : nil, isFirst: true))
        }
        let own = Set(chat.projectSpaceID.flatMap { AereProjects.project($0) }?.folders.map(\.url.standardizedFileURL.path) ?? [])
        return folders + chat.folders.map {
            .init(path: $0.url.path, name: $0.name, ownCopy: $0.isGit ? $0.ownCopy : nil, isOpen: $0.isGit && (!$0.hasJoined || chat.isNewChat) ? true : nil,
                  waits: chat.isWaiting($0) ? true : nil, isInProject: own.contains($0.url.path) ? true : nil)
        }
    }

    private static func state(of chat: AgentPaneChat) -> RemoteChatState {
        let status = ProjectSpaces.status(of: chat)
        let started = chat.turnStartedAt
        let waiting = chat.personQueue.items.map(\.text) + chat.queuedMessages.filter { AgentPaneChat.isThePersons($0.from) }.map(\.text)
            + chat.unsentFromAfar.map(\.text)
        var closed: String?
        // A message starts it again (`RemoteHostActions.write`), as long as its agent is there.
        if case .failed(let why) = chat.phase, ProjectSpaces.controller(of: chat)?.canOpen(chat.choice.kind) != true { closed = why }
        let shown = shownFolder(of: chat.workplace)
        var state = RemoteChatState(title: ProjectSpaces.title(of: chat), agent: chat.choice.kind.rawValue, agentName: chat.choice.displayName,
                                    isCoordinator: chat.isCoordinator, status: RemoteOut.status(status.kind), line: status.line,
                                    turnSeconds: started.map { max(0, Date().timeIntervalSince($0)) },
                                    turn: started.map { Int($0.timeIntervalSinceReferenceDate * 1000) },
                                    waiting: waiting,
                                    ask: chat.pendingPermission.map {
                                        let offersAlways = RemoteHostActions.mayOfferAlwaysInProject($0, in: chat)
                                        return RemoteOut.ask($0, holdsTurn: !chat.localQuestions.contains($0.id), folder: workingFolder(of: chat.workplace), offersAlways: offersAlways)
                                    },
                                    asksMore: max(0, chat.permissionQueue.count - 1), closed: closed)
        let held = chat.personQueue.items.map { item in
            let isLossy = !item.files.isEmpty || !item.context.isEmpty || RemoteWire.inLine(item.text) != item.text
            return item.state == .held && RemoteHostEdits.changesQueue(of: chat)
                ? RemoteHeld(id: item.id, hasMore: isLossy ? true : nil, files: item.files.isEmpty ? nil : item.files.map(\.id)) : nil
        }
        if held.contains(where: { $0 != nil }) { state.held = held + Array(repeating: nil, count: waiting.count - held.count) }
        if chat.hasUnseenFinish || chat.turnProblem != nil { state.isUnseen = true }
        if chat.lastTurnWentWell { state.wentWell = true }
        state.steps = RemoteStep.all(chat.plan)
        state.tasks = AgentTaskItem.fitted(chat.tasks)
        let machines = AgentMachineWork.shared.shown(for: chat.projectKey)
        if !machines.isEmpty { state.machines = machines }
        if let shown {
            state.folder = RemoteFolderLook.short(shown.path, home: RemoteHostProjects.home)
            if chat.workplace.mode == .ownCopy { state.isOwnCopy = true }
        }
        if chat.phase != .closed { state.folders = folders(of: chat) }
        if chat.projectSpaceID == nil {
            state.profileID = chat.profileID ?? ProjectSpaces.controller(of: chat)?.browser?.currentSpace.profileID
            if let earlier = EarlierChats.chat(before: chat.projectKey), find(earlier) != nil { state.earlier = earlier }
        }
        return state
    }
}
