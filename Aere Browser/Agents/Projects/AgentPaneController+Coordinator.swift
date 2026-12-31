//
//  AgentPaneController+Coordinator.swift
//  Aere Browser
//
//  (Agents redesign PR 4, 2026-12-14) The pane's side of a project's coordinator chat: showing it (the live chat, the
//  saved one reopened, or the box that becomes it on the first message), reopening saved threads, the project page's
//  state in the pane (Agent experience PR A: the page's own header replaces the pane's), and the buttons of Aere's cards
//  in it. See ProjectCoordinator.swift.
//

import AereAgentKit
import AppKit
import Foundation

extension AgentPaneController {
    // MARK: Showing it

    /// The project's page: its coordinator chat. A live one shows (from any window); a saved one is reopened with its
    /// agent's own history (or, if that can't be, its saved transcript and a summary); otherwise the box that becomes
    /// the coordinator on the first message.
    func showCoordinator(of project: AereProject) {
        threadBoxRequested = false
        coordinatorBlock = nil
        forgetChatOnItsWay()
        if let live = ProjectSpaces.coordinator(in: project.id) {
            if chats.contains(where: { $0 === live }) {
                show(live)
            } else {
                if isDesk { select(nil) }  // (2026-12-16, review) no plain chat stays here under the lit row
                browser?.openProjectThread(ObjectIdentifier(live))
            }
            return
        }
        // A plain or thread box on screen gives way.
        if let current = chat, current.isNewChat { closeChat(current, ask: false, reselect: false) }
        // (PR 97 review) Its saved chat may still be being read: open it once that's done.
        guard ProjectChatStore.isLoaded else {
            let id = project.id
            Task { @MainActor [weak self] in
                await ProjectChatStore.waitUntilLoaded()
                guard let self, let project = AereProjects.project(id), self.browser?.openProject?.id == id else { return }
                self.returnToCoordinator(of: project)
            }
            return
        }
        if let record = ProjectChatStore.coordinatorRecord(in: project.id) {
            // The coordinator agent was changed while its chat wasn't running (or its agent isn't set up any more): the
            // new one carries on from a summary, with the history shown.
            let wanted = project.coordinator ?? record.kind
            if wanted == record.kind, reopenProjectChat(record, shows: true) != nil { return }
            let choice = readyChoices.first { $0.kind == wanted }
                ?? AgentPaneAgentPicking.defaultChoice(readyChoices, last: AgentPaneLastAgent.load())
            if let choice, !project.isArchived, let place = ProjectCoordinator.workplace(for: project) {
                let summary = ProjectCoordinator.summary(of: record.entries, project: project.name, role: .coordinator)
                let next = startChat(choice, workplace: place,
                                     project: AgentProjectStart(spaceID: project.id, isCoordinator: true,
                                                                firstMessage: (summary, EarlierChats.coordinatorSource)))
                // (Review) The old record goes only once the new chat is there.
                if let next {
                    EarlierChats.carry(record.entries, key: record.key, kind: record.kind, title: record.title ?? project.name,
                                       isInProject: true, to: next.projectKey)
                    EarlierChats.drop(record.key)
                    showSaved(record.entries, in: next)
                    next.earlierSessions = record.allSessions
                    ProjectChatStore.remove(record.key)
                    AgentPaneMediaDesk.move(from: record.key, to: next.projectKey)
                } else {
                    select(nil)  // (2026-12-16) never over another chat
                }
                return
            }
        }
        // (2026-12-16, review) An archived project is read-only: no new coordinator starts in it.
        guard !project.isArchived else { return giveUpOnCoordinator(of: project) }
        let kind = project.coordinator ?? AgentPaneAgentPicking.defaultChoice(readyChoices, last: AgentPaneLastAgent.load())?.kind
        if let choice = readyChoices.first(where: { $0.kind == kind }) ?? AgentPaneAgentPicking.defaultChoice(readyChoices, last: AgentPaneLastAgent.load()),
           let place = ProjectCoordinator.workplace(for: project) {
            if startChat(choice, workplace: place, project: AgentProjectStart(spaceID: project.id, isCoordinator: true), isNewChatBox: true) == nil {
                select(nil)
            }
        } else {
            // Agents still being looked for: the box starts on its own once they are known (as the coordinator).
            giveUpOnCoordinator(of: project)
        }
    }

    /// The coordinator can't start. With the agents known, trying again by itself would change nothing (it went round and
    /// round, e.g. with the project's folder gone): the page says why until the project is opened again or changes.
    private func giveUpOnCoordinator(of project: AereProject) {
        if choicesLoaded, !readyChoices.isEmpty {
            let why = ProjectCoordinator.workplace(for: project) == nil
                ? "This project's folder can't be found. Connect its drive, or change the folder in Context, then click the project again."
                : "This project is archived, and its coordinator can't be opened here now."
            coordinatorBlock = (project, why)
        }
        select(nil)
    }

    /// (2026-12-16) The coordinator, without bringing another window forward (one that has it on screen): then this
    /// window's project page says where it is.
    func returnToCoordinator(of project: AereProject) {
        if let live = ProjectSpaces.coordinator(in: project.id), !chats.contains(where: { $0 === live }) { return select(nil) }
        showCoordinator(of: project)
    }

    func choiceToReopen(_ kind: AgentPaneAgentKind) -> AgentPaneAgentChoice? {
        readyChoices.first { $0.kind == kind } ?? knownChoices.first { $0.kind == kind && $0.isAvailable }
    }

    /// Whether a saved chat of this agent could be opened here now.
    func canOpen(_ kind: AgentPaneAgentKind) -> Bool { choiceToReopen(kind) != nil }

    /// Where a saved thread goes on. Of one with several folders its agent is told the same ones again (from what Aere saved,
    /// never from what is in the workbench now: an agent can put links there). When a finished thread's workbench was removed,
    /// recreate it only from the thread's own saved `workbenchLayout` — never from the project's current folders or copy modes.
    /// Legacy records without `workbenchLayout` return `.none` explicitly rather than guessing.
    static func workplace(ofThread record: ProjectChatRecord) -> AgentChatWorkplace {
        if let cwd = record.cwd, cwd.hasPrefix("/"), !AgentWorkplaceMemory.isFolder(cwd) {
            let bench = URL(fileURLWithPath: cwd, isDirectory: true).standardizedFileURL
            if AgentWorkbench.holds(bench), AgentWorktrees.isAereCopy(bench), !FileManager.default.fileExists(atPath: bench.path) {
                guard let layout = record.workbenchLayout, !layout.isEmpty,
                      layout.allSatisfy({ AgentWorkplaceMemory.isFolder($0.folder.path) }) else {
                    return .none
                }
                let parts = layout.map {
                    AgentChatWorkplace.Part(folder: $0.folder.standardizedFileURL, ownCopy: $0.ownCopy,
                                            entryName: $0.entryName,
                                            subpath: $0.subpath, copyFellBack: $0.copyFellBack,
                                            requiresOwnCopy: $0.requiresOwnCopy)
                }
                var place = AgentChatWorkplace.workbench(parts, project: bench.deletingLastPathComponent().lastPathComponent)
                place.remakeWorkbenchAt = bench
                return place
            }
        }
        var place = workplace(forResumedFolder: record.cwd)
        if place.mode == .sameFolder { place.foldersBehind = record.realFolders }
        return place
    }

    /// Reopens a saved project chat (the coordinator, or a thread asleep since Aere restarted). Nil: its agent isn't set
    /// up here (any more). (2026-12-16) `shows`: the person opened it to read: it rests (no agent
    /// program) until a message goes to it. Out of sight (a message or comment on its way to it) it starts at once.
    @discardableResult
    /// `model`: the model it starts on (Try again: the one the chat had; nil: the agent's first). `rests`: out of sight too, for another agent
    /// to go on with it: then its own needn't be ready, or even be here.
    func reopenProjectChat(_ record: ProjectChatRecord, shows: Bool, model: String? = nil, rests: Bool = false) -> AgentPaneChat? {
        // (Agent experience PR B) A thread being deleted (its Undo is still offered) is never woken.
        guard !ProjectDeletion.isHidden(thread: record.key),
              !ProjectSpaces.allChats.contains(where: { $0.projectKey == record.key && $0.phase != .closed }),
              let project = AereProjects.project(record.projectID),
              let choice = choiceToReopen(record.kind) ?? (rests ? knownChoices.first { $0.kind == record.kind } : nil)
        else { return nil }
        let place: AgentChatWorkplace
        if record.role == .coordinator {
            guard let found = ProjectCoordinator.workplace(for: project) else { return nil }
            place = found
        } else {
            place = Self.workplace(ofThread: record)
        }
        let resume = record.sessionID.map { AgentPaneResume(id: $0, cwd: record.cwd, title: record.title) }
        let start = AgentProjectStart(spaceID: record.projectID, isCoordinator: record.role == .coordinator,
                                      startedByCoordinator: record.startedByCoordinator, origin: record.origin)
        guard let chat = startChat(choice, model: model, resume: resume, workplace: place, project: start, shows: shows,
                                   startsWhenWritten: shows || rests) else { return nil }
        // Set before it starts (its start runs after this turn of the main actor).
        Self.restoreProjectState(from: record, onto: chat)
        chat.savedWorkbenchLayout = record.workbenchLayout
        chat.startWith(record.folders ?? [])
        // Its mode is kept with the agent's session. Without one, it starts in a mode that asks, whatever new chats start in.
        if record.sessionID == nil { chat.isBegunElsewhere = true }
        if record.isUnseen == true { chat.stillUnseen() }
        if let ledger = record.tokenLedger {
            chat.restoreTokenLedger(ledger)
        } else if let tokens = record.tokens, !tokens.isEmpty {
            chat.restoreTokenLedger(AgentChatTokenLedger(base: tokens))
        }
        showSaved(record.entries, in: chat)
        if record.role == .thread, let cwd = record.cwd, cwd.hasPrefix("/"), !AgentWorkplaceMemory.isFolder(cwd) {
            let bench = URL(fileURLWithPath: cwd, isDirectory: true).standardizedFileURL
            if AgentWorkbench.holds(bench), AgentWorktrees.isAereCopy(bench), !FileManager.default.fileExists(atPath: bench.path),
               place.mode == .none {
                let message = record.workbenchLayout == nil
                    ? "This thread’s earlier folders weren’t saved, so it reopened without them."
                    : "One or more of this thread’s original folders couldn’t be found, so it reopened without them."
                chat.showNote(message, isProblem: true)
            }
        }
        if !record.resolved {
            chat.restoreWaitingState(questions: record.waitingQuestions, forms: record.waitingForms, order: record.waitingOrder)
        }
        // (One whose agent never started has only Aere's own lines.)
        if record.entries.contains(where: { $0.type != "notice" }) {
            chat.summaryIfFresh = ProjectCoordinator.summary(of: record.entries, project: project.name, role: record.role)
        }
        // (Review) A coordinator opened to read is the project's coordinator all the same: cards kept for it and the
        // threads' waiting questions show in it now (notes waiting for it wake it: that is work for it to do).
        if chat.startsWhenWoken, chat.isCoordinator { ProjectInbox.coordinatorReady(chat) }
        if ProjectDeletion.giveUnsentFiles(to: chat), chat === self.chat { view?.composerCard.setFiles(chat.attachments.pending) }
        ProjectSpaces.changed()
        return chat
    }

    /// Restores persisted identity and per-thread model/effort picks from `record` onto `chat`.
    static func restoreProjectState(from record: ProjectChatRecord, onto chat: AgentPaneChat) {
        chat.projectKey = record.key
        chat.projectThreadNumber = record.number
        chat.pickedModel = record.pickedModel
        chat.pickedEffort = record.pickedEffort
        chat.pickedEffortModel = record.pickedEffortModel
    }

    /// (2026-12-16) A reopened chat's saved rows, drawn with it (never an empty box, or the agent's own replay, first).
    private func showSaved(_ entries: [ProjectChatRecord.Entry], in chat: AgentPaneChat) {
        chat.restoredEntries = ProjectChatStore.kinds(entries)
        chat.showSavedEntries(drawn: chat === self.chat || chat === panelThread)
        if chat === self.chat { refreshAll() } else if chat === panelThread {
            threadPane?.refreshAll()
            threadPane?.restoreDraft()
        }
    }

    // MARK: The project's page

    /// (2026-12-16) What the project's page shows while its coordinator isn't there yet (just after a relaunch Aere still
    /// looks for the agents, or reads the saved chats): its saved history, or the project's own empty state. Never the
    /// general new chat box. When nothing is on its way, a saved history stays with a line that says why. Nil: no
    /// project's page, a thread is starting, the coordinator is in a window, or there is nothing to show.
    var openingPage: AgentPaneView.Opening? {
        if chat == nil, chatOnItsWay != nil { return .chat }
        guard chat == nil, isDesk, let project = browser?.openProject, !threadBoxRequested, !isStartPending,
              ProjectSpaces.coordinator(in: project.id) == nil,
              AereSettings.shared.agentsEnabled else { return nil }
        guard ProjectChatStore.isLoaded else { return .history(nil, why: nil) }
        let block = coordinatorBlock?.project.id == project.id ? coordinatorBlock?.why : nil
        let why: String?
        if let block {
            why = block
        } else if isCoordinatorOnItsWay {
            why = nil
        } else if readyChoices.isEmpty {
            why = "No agent is ready. Set one up in \(AgentPaneChat.settingsPlace)."
        } else {
            return nil
        }
        guard var record = ProjectChatStore.coordinatorRecord(in: project.id), !record.entries.isEmpty else {
            if project.isArchived { return nil }
            if let block { return .history(nil, why: block) }
            return why == nil ? .empty : nil
        }
        record.entries.removeAll { $0.card?.thread.map(ProjectDeletion.isHidden(thread:)) ?? false }
        return .history(record, why: why)
    }

    /// (Agent experience PR A) A chat of the open project shown on its page: the page's header replaces the pane's own,
    /// and the coordinator's first box is the project's empty state ("What should we work on in Aere Docs?").
    func refreshProjectPage() {
        guard let pane = view else { return }
        // (2026-12-27) A question is up, and what is written here answers it: said last, whatever else the box would say.
        defer {
            if let chat = self.chat, chat.questionForMessage != nil, !pane.composerCard.isArchivedOff {
                pane.composer.placeholder = "Answer \(chat.choice.displayName)…"
            }
        }
        if isThreadPane { return refreshThreadPage(pane) }
        // (2026-12-16) With no chat yet (it is starting, or in another window) the page has its one header all the same.
        guard isDesk, let browser, let space = browser.openProjectID, chat.map({ $0.projectSpaceID == space }) ?? true,
              let project = AereProjects.project(space) else {
            pane.projectPage = nil
            return
        }
        guard let chat else {
            pane.projectPage = .init(name: project.name, icon: project.icon, isCoordinator: true,
                                     folderLine: Self.folderLine(of: project), isArchived: project.isArchived)
            switch openingPage {
            case _ where project.isArchived: pane.composer.placeholder = "This project is archived. Unarchive it to carry on."
            case .history: pane.composer.placeholder = "Message the coordinator…"
            case .empty: pane.composer.placeholder = "What should we work on in \(project.name)?"
            case .chat, nil: break
            }
            if let blocked = coordinatorBlock?.project, blocked.id == project.id,
               blocked.isArchived != project.isArchived || blocked.folders != project.folders || blocked.coordinator != project.coordinator {
                coordinatorBlock = nil
                // After this redraw.
                Task { @MainActor [weak self] in
                    guard let self, self.chat == nil, self.isDesk, !self.threadBoxRequested, !self.isStartPending,
                          let now = self.browser?.openProject, now.id == project.id else { return }
                    self.returnToCoordinator(of: now)
                }
            }
            return
        }
        pane.projectPage = .init(name: project.name, icon: project.icon, isCoordinator: chat.isCoordinator,
                                 folderLine: Self.folderLine(of: project), isArchived: project.isArchived)
        if project.isArchived {
            pane.composer.placeholder = "This project is archived. Unarchive it to carry on."
        } else if chat.isCoordinator {
            switch chat.phase {
            case .ready, .idle, .starting, .resting:
                pane.composer.placeholder = chat.entries.isEmpty || chat.isNewCoordinatorBox ? "What should we work on in \(project.name)?"
                    : "Message the coordinator…"
            default: break
            }
        }
    }

    /// Where a project's threads work, in a few words: "aere-docs · own copy per thread", "2 folders", "a scratch folder".
    static func folderLine(of project: AereProject) -> String {
        switch project.folders.count {
        case 0: return "No folder · a scratch folder"
        case 1:
            let folder = project.folders[0]
            guard folder.isGit else { return folder.name }
            return folder.name + (folder.mode == .ownCopy ? " · own copy per thread" : " · works in the folder")
        default: return "\(project.folders.count) folders"
        }
    }

    // MARK: Threads in the panel (2026-12-16)

    /// `chat` is a thread of the project whose page is on screen: it opens in the page's panel, never in the chat side
    /// (that is strictly the coordinator's).
    func belongsInPanel(_ chat: AgentPaneChat) -> Bool {
        guard !isThreadPane, isDesk, let project = browser?.openProjectID else { return false }
        return chat.projectSpaceID == project && !chat.isCoordinator
    }

    /// Opens `chat` in the panel (shown first if hidden). The coordinator's chat stays on the chat side, or comes back to
    /// it. Nothing wakes: a resting thread starts again with the person's next message.
    func showInPanel(_ chat: AgentPaneChat, focuses: Bool = true) {
        guard belongsInPanel(chat), let browser, let project = browser.openProject else { return }
        setPanelThread(chat)
        // The chat side showed this thread (or another project's chat, or nothing yet): the coordinator's.
        if self.chat.map({ $0 === chat || $0.projectSpaceID != project.id }) ?? !coordinatorIsElsewhere {
            returnToCoordinator(of: project)
        }
        browser.threadOpenedInPanel()
        if focuses { threadPane?.focusComposer() }
        ProjectSpaces.changed()
    }

    /// Back to the panel's list.
    func closePanelThread() {
        guard panelThread != nil else { return }
        setPanelThread(nil)
        browser?.refreshProjectDesk()
        ProjectSpaces.changed()
    }

    private func refreshThreadPage(_ pane: AgentPaneView) {
        guard let chat, let project = AereProjects.project(chat.projectSpaceID) else { return }
        pane.projectPage = .init(name: project.name, icon: project.icon, isCoordinator: false, folderLine: "",
                                 isArchived: project.isArchived)
        pane.composer.setAccessibilityLabel("Reply in \(BrowserWindowController.threadTitle(chat))")
        if project.isArchived {
            pane.composer.placeholder = "This project is archived. Unarchive it to carry on."
        } else if chat.phase == .ready || chat.phase == .resting {
            pane.composer.placeholder = "Reply in thread…"
        }
    }

    // MARK: Cards

    /// (2026-12-14) A thread's question answered in the person's own words on its card.
    func cardWords(_ card: AgentPaneCard, _ words: [String]) {
        guard case .question(let thread, _, let request, _, nil) = card.kind else { return }
        cardActions += 1
        if !ProjectCoordinator.answerQuestion(thread: thread, requestID: request, words: words) {
            browser?.rootView.pageNotice.show("That question can't be answered from here right now. Its thread is open: answer it there.",
                                              kind: .info)
            if let chat = ProjectSpaces.allChats.first(where: { $0.projectKey == thread && $0.phase != .closed }) {
                browser?.openProjectThread(ObjectIdentifier(chat))
            }
        }
    }

    /// A button of one of Aere's cards in the coordinator chat.
    func cardAction(_ card: AgentPaneCard, _ action: String) {
        cardActions += 1
        func openThread(_ key: UUID?) {
            // (2026-12-24) "Wrote to <project>: …": another project's coordinator, so that project's page.
            if let key, let project = ProjectCoordinator.projectCoordinated(by: key), project != chat?.projectSpaceID {
                guard AereProjects.project(project) != nil else {
                    browser?.rootView.pageNotice.show("That project isn't there any more.", kind: .info)
                    return
                }
                browser?.openProjectPage(project)
                return
            }
            guard let key, let thread = ProjectSpaces.allChats.first(where: { $0.projectKey == key && $0.phase != .closed }) else {
                // (2026-12-16) Asleep since a restart, or resolved: its row in the panel opens it, so does its name here.
                if let key, let project = chat?.projectSpaceID, ProjectDeletion.shownRecords(in: project).contains(where: { $0.key == key }) {
                    browser?.openThreadsPanelRow(.saved(key))
                    return
                }
                // (2026-12-29) A thread of another project, asleep or resolved: its project's page has it.
                if let key, let project = ProjectChatStore.record(key)?.projectID, project != chat?.projectSpaceID,
                   !ProjectDeletion.isHidden(thread: key), AereProjects.project(project) != nil {
                    browser?.openProjectPage(project)
                    return
                }
                // (2026-12-24) Another project's coordinator: its project was deleted, or got a new agent (another chat) since.
                var ended = "That thread has ended."
                if case .asked(_, let name, _) = card.kind, ProjectNoteLine.Thread(entry: 0, card: nil, named: name, words: "").label.isEmpty {
                    // (2026-12-29) "<project>, <thread>", or a chat outside projects.
                    let profile = chat?.projectSpaceID.flatMap(AereProjects.project)?.profileID ?? browser?.currentSpace.profileID
                    let projects = profile.map { id in [false, true].flatMap { AereProjects.list(profileID: id, archived: $0) } } ?? []
                    if projects.contains(where: { $0.name == name }) {
                        ended = "That chat has ended. Open “\(name)” to see its new one."
                    } else if !projects.contains(where: { name.hasPrefix($0.name + ", ") }) {
                        ended = "“\(name)” isn't there any more."
                    }
                }
                browser?.rootView.pageNotice.show(ended, kind: .info)
                return
            }
            browser?.openProjectThread(ObjectIdentifier(thread))
        }
        switch card.kind {
        case .threadStarted(let thread, _, _, _), .asked(let thread, _, _), .forwarded(let thread, _):
            openThread(thread)
        case .report(let thread, _, _), .ended(let thread, _, _, _):
            openThread(thread)
        case .away:
            if action == AwaySummaryRow.moreAction {
                browser?.showThreadsList()
            } else if action.hasPrefix(AwaySummaryRow.threadAction) {
                openThread(UUID(uuidString: String(action.dropFirst(AwaySummaryRow.threadAction.count))))
            }
        case .catchUp, .reportedBack, .answered:
            break
        case .projectServers:
            // (PR MCP servers & skills) The answer goes to the chat that asked, which then starts Claude Code.
            guard action == "use" || action == "decline" else { return }
            let owner = chat?.card(card.id) != nil ? chat : ProjectSpaces.allChats.first { $0.card(card.id) != nil }
            owner?.answerProjectServers(card.id, use: action == "use")
        case .projectChange(let project, let record?, _, .done) where action == RemoteCard.undo:
            Task { [weak self] in
                if let problem = await ProjectChanges.setUndone(true, record, in: project) { self?.browser?.rootView.pageNotice.show(problem, kind: .problem) }
            }
        case .projectChange: break
        case .artifact(let artifact):
            if action == "manage" { browser?.showLibrary(section: .artifacts); return }
            guard let id = artifact.artifact else { return }
            if action == "openTab" { browser?.openArtifactTab(id) } else { browser?.openArtifact(id) }
        case .question(let thread, _, let request, _, _):
            // (a4 v4 Option A) Open an artifact linked on the question card directly, revalidating scope at click time.
            if action.hasPrefix("openArtifact."), let id = UUID(uuidString: String(action.dropFirst("openArtifact.".count))) {
                let originProjectID = chat?.projectSpaceID
                let originProfileID = chat?.profileID ?? originProjectID.flatMap(AereProjects.project)?.profileID ?? browser?.currentSpace.profileID
                guard let artifact = AereArtifacts.artifact(id),
                      artifact.projectID == originProjectID,
                      originProfileID == nil || artifact.profileID == originProfileID else {
                    browser?.rootView.pageNotice.show("That artifact isn\u{2019}t available here any more.", kind: .info)
                    return
                }
                browser?.openArtifact(artifact.id)
                return
            }
            // (Decision cards) A choice or Skip answers it; anything else opens the thread.
            guard action.hasPrefix("choice.") || action == AgentChatQuestion.skipID else { return openThread(thread) }
            if !ProjectCoordinator.answerQuestion(thread: thread, requestID: request, optionID: action) {
                browser?.rootView.pageNotice.show("That question can't be answered from here right now. Its thread is open: answer it there.",
                                                  kind: .info)
                openThread(thread)
            }
        case .permission(let thread, _, let request, _, _, _, _):
            let answer: ProjectCoordinator.Answer? = switch action {
            case "allowOnce": .allowOnce
            case "allowAlways": .alwaysInProject
            case "deny": .deny
            default: nil
            }
            guard let answer else { return openThread(thread) }
            // (Review) A question queued behind another, or one the agent offers no such answer for: say so, and show
            // the thread, rather than a button that does nothing.
            if !ProjectCoordinator.answer(answer, thread: thread, requestID: request) {
                browser?.rootView.pageNotice.show("That question can't be answered that way from here. Its thread is open: answer it there.",
                                                  kind: .info)
                openThread(thread)
            }
        case .plan:
            guard let coordinator = chat, coordinator.isCoordinator else { return }
            startPlanned(card.id, action, of: coordinator) { [weak self] why in self?.browser?.rootView.pageNotice.show(why, kind: .problem) }
        }
    }

    /// Start all, or one, of a plan's threads. (Your Machines) `coordinator` may be a chat of this window that isn't on screen.
    func startPlanned(_ cardID: UUID, _ action: String, of coordinator: AgentPaneChat, refused: @escaping (String) -> Void) {
        guard let space = coordinator.projectSpaceID, case .plan(let items)? = coordinator.card(cardID)?.kind else { return }
        let indexes = action == "startAll" ? Array(items.indices)
            : Int(action.replacingOccurrences(of: "start.", with: "")).map { [$0] } ?? []
        Task { [weak self, weak coordinator] in
            for index in indexes {
                guard let self, let coordinator, let current = coordinator.card(cardID),
                      case .plan(let now) = current.kind, now.indices.contains(index), now[index].started == nil else { continue }
                let item = now[index]
                // Marked at once, so a second press can't start it twice.
                coordinator.updateCard(cardID) { card in
                    if case .plan(var list) = card.kind { list[index].started = "…"; card.kind = .plan(items: list) }
                }
                let result = await ProjectMCPTools.startThread(item.agent, title: item.title, task: item.task, in: space, byCoordinator: nil, fromPlan: true, owner: self)
                let label: String? = switch result {
                case .success(let started): started.id
                case .failure(let why): { refused(why.text); return nil }()
                }
                coordinator.updateCard(cardID) { card in
                    if case .plan(var list) = card.kind { list[index].started = label; card.kind = .plan(items: list) }
                }
            }
        }
    }
}
