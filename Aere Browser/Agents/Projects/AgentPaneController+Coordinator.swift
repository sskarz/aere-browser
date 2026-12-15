//
//  AgentPaneController+Coordinator.swift
//  Aere Browser
//
//  (Agents redesign PR 4, 2026-12-14) The pane's side of a project's coordinator chat: showing it (the live chat, the
//  saved one reopened, or the box that becomes it on the first message), reopening saved threads, its header (stamp,
//  project name, ···, "Coordinator · <agent> · <folders>" and "How the coordinator works"), and the buttons of Aere's
//  cards in it. See ProjectCoordinator.swift.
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
        if let live = ProjectSpaces.coordinator(in: project.id) {
            if chats.contains(where: { $0 === live }) { show(live) } else { browser?.openProjectThread(ObjectIdentifier(live)) }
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
                self.showCoordinator(of: project)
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
            if let choice, let place = ProjectCoordinator.workplace(for: project) {
                let summary = ProjectCoordinator.summary(of: record.entries, project: project.name, role: .coordinator)
                let next = startChat(choice, workplace: place,
                                     project: AgentProjectStart(spaceID: project.id, isCoordinator: true,
                                                                firstMessage: (summary, "Aere · a summary of the chat so far")))
                // (Review) The old record goes only once the new chat is there.
                if let next {
                    next.restoredEntries = ProjectChatStore.kinds(record.entries)
                    ProjectChatStore.remove(record.key)
                }
                return
            }
        }
        let kind = project.coordinator ?? AgentPaneAgentPicking.defaultChoice(readyChoices, last: AgentPaneLastAgent.load())?.kind
        if let choice = readyChoices.first(where: { $0.kind == kind }) ?? AgentPaneAgentPicking.defaultChoice(readyChoices, last: AgentPaneLastAgent.load()),
           let place = ProjectCoordinator.workplace(for: project) {
            startChat(choice, workplace: place, project: AgentProjectStart(spaceID: project.id, isCoordinator: true), isNewChatBox: true)
        } else {
            // Agents still being looked for: the box starts on its own once they are known (as the coordinator).
            select(nil)
        }
    }

    /// Reopens a saved project chat (the coordinator, or a thread asleep since Aere restarted). Nil: its agent isn't set
    /// up here (any more), or the window is full.
    @discardableResult
    func reopenProjectChat(_ record: ProjectChatRecord, shows: Bool) -> AgentPaneChat? {
        guard !ProjectSpaces.allChats.contains(where: { $0.projectKey == record.key && $0.phase != .closed }),
              let project = AereProjects.project(record.projectID),
              let choice = readyChoices.first(where: { $0.kind == record.kind }) ?? knownChoices.first(where: { $0.kind == record.kind && $0.isAvailable })
        else { return nil }
        let place: AgentChatWorkplace
        if record.role == .coordinator {
            guard let found = ProjectCoordinator.workplace(for: project) else { return nil }
            place = found
        } else {
            place = Self.workplace(forResumedFolder: record.cwd)
        }
        let resume = record.sessionID.map { AgentPaneResume(id: $0, cwd: record.cwd, title: record.title) }
        let start = AgentProjectStart(spaceID: record.projectID, isCoordinator: record.role == .coordinator,
                                      startedByCoordinator: record.startedByCoordinator)
        guard let chat = startChat(choice, resume: resume, workplace: place, project: start, shows: shows) else { return nil }
        // Set before it starts (its start runs after this turn of the main actor).
        chat.projectKey = record.key
        chat.projectThreadNumber = record.number
        chat.restoredEntries = ProjectChatStore.kinds(record.entries)
        if !record.entries.isEmpty {
            chat.summaryIfFresh = ProjectCoordinator.summary(of: record.entries, project: project.name, role: record.role)
        }
        ProjectSpaces.changed()
        return chat
    }

    // MARK: The header

    /// The coordinator's header when its chat is on screen: the project's stamp and name, ··· and the sub-line.
    func refreshCoordinatorHeader() {
        guard let pane = view else { return }
        guard let chat, chat.isCoordinator, let space = chat.projectSpaceID, let project = AereProjects.project(space) else {
            pane.coordinatorHeader = nil
            return
        }
        pane.coordinatorHeader = .init(name: project.name, icon: project.icon, agent: chat.choice.displayName,
                                       folders: project.folders.map(\.url), plansFirst: ProjectCoordinator.plansFirst(space))
        pane.titleLabel.stringValue = project.name
        switch chat.phase {
        case .ready, .idle, .starting, .resting: pane.composer.placeholder = "Message the coordinator…"
        default: break
        }
    }

    func coordinatorMorePressed(_ view: NSView) {
        guard let space = chat?.projectSpaceID, let browser, let menu = browser.projectMenu(space) else { return }
        browser.popUpProjectMenu(menu, from: view)
    }

    /// "How the coordinator works": Starts threads (default) or Plans first (it proposes; the person starts).
    func coordinatorModePressed(_ view: NSView) {
        guard let space = chat?.projectSpaceID, let browser else { return }
        let menu = NSMenu()
        menu.autoenablesItems = false
        let plans = ProjectCoordinator.plansFirst(space)
        let starts = menu.addAction("Starts threads", "aere.coordinator.mode.starts") { [weak self] in self?.setCoordinatorMode(plansFirst: false) }
        starts.state = plans ? .off : .on
        starts.toolTip = "The coordinator starts threads itself when the work calls for it."
        let first = menu.addAction("Plans first", "aere.coordinator.mode.plans") { [weak self] in self?.setCoordinatorMode(plansFirst: true) }
        first.state = plans ? .on : .off
        first.toolTip = "The coordinator proposes threads in a plan card; you start them."
        menu.addItem(.separator())
        // (Coordinator inbox) Whether the coordinator gets a short note when a thread reports or finishes.
        let hears = ProjectInbox.coordinatorHears(space)
        let tell = menu.addAction("Tell it when threads finish", "aere.coordinator.hears") {
            ProjectInbox.setCoordinatorHears(space, !hears)
        }
        tell.state = hears ? .on : .off
        tell.toolTip = "The coordinator gets a one-line note when a thread reports or finishes (never the whole chat), so it can plan the next step."
        browser.popUpProjectMenu(menu, from: view)
    }

    /// Only start_thread's answer changes (the coordinator is told nothing else; its tool list stays the same).
    func setCoordinatorMode(plansFirst: Bool) {
        guard let space = chat?.projectSpaceID else { return }
        ProjectCoordinator.setPlansFirst(space, plansFirst)
        refreshCoordinatorHeader()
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
            guard let key, let thread = ProjectSpaces.allChats.first(where: { $0.projectKey == key && $0.phase != .closed }) else {
                browser?.rootView.pageNotice.show("That thread has ended.", kind: .info)
                return
            }
            browser?.openProjectThread(ObjectIdentifier(thread))
        }
        switch card.kind {
        case .threadStarted(let thread, _, _, _):
            openThread(thread)
        case .report(let thread, _, _), .ended(let thread, _, _, _):
            openThread(thread)
        case .catchUp:
            break
        case .question(let thread, _, let request, _, _):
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
        case .plan(let items):
            guard let coordinator = chat, coordinator.isCoordinator, let space = coordinator.projectSpaceID else { return }
            let indexes = action == "startAll" ? Array(items.indices)
                : Int(action.replacingOccurrences(of: "start.", with: "")).map { [$0] } ?? []
            let cardID = card.id
            Task { [weak self, weak coordinator] in
                for index in indexes {
                    guard let self, let coordinator, let current = coordinator.card(cardID),
                          case .plan(let now) = current.kind, index < now.count, now[index].started == nil else { continue }
                    let item = now[index]
                    // Marked at once, so a second press can't start it twice.
                    coordinator.updateCard(cardID) { card in
                        if case .plan(var list) = card.kind { list[index].started = "…"; card.kind = .plan(items: list) }
                    }
                    let result = await ProjectMCPTools.startThread(item.agent, task: item.task, in: space, byCoordinator: nil, fromPlan: true, owner: self)
                    let label: String? = switch result {
                    case .success(let started): started.id
                    case .failure(let why):
                        { self.browser?.rootView.pageNotice.show(why.text, kind: .problem); return nil }()
                    }
                    coordinator.updateCard(cardID) { card in
                        if case .plan(var list) = card.kind { list[index].started = label; card.kind = .plan(items: list) }
                    }
                }
            }
        }
    }
}
