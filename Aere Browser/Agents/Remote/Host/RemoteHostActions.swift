//
//  RemoteHostActions.swift
//  Aere Browser
//
//  (Your Machines, step 1, 2026-12-22) What an allowed device may do here: write to a project's chats, stop a turn, answer
//  what an agent asks and press the buttons of Aere's cards. Each one is what the person's own press on this Mac does, with
//  the same rules (an archived project takes nothing), and nothing on this Mac's screen
//  changes for it: no window comes forward, no chat is opened, and what is typed or waits in a box here stays there.
//

import AereAgentKit
import AppKit

@MainActor
enum RemoteHostActions {
    static let gone = "That chat isn't there any more."
    static let notWaiting = "That question was already answered, or the agent moved on."
    static var changeElsewhere: String { "This Aere can\u{2019}t show all of that change yet. Update it, or answer on \(RemoteMac.name)." }

    /// Nil: done. Otherwise why not, in words for the person on the other Mac.
    /// `isPhone`: held to `RemotePhoneLimits`.
    static func perform(_ request: RemoteRequest, device: String, isPhone: Bool = false) async -> String? {
        switch request {
        case .send(_, let project, let chat, let text, let ids, let next, let asked, let replyTo):
            guard let files = RemoteHostFiles.shared.files(ids, of: device) else { return RemoteHostFiles.notThere }
            let problem = await send(AgentPaneAfar(text, files: files, asked: asked, replyTo: replyTo), to: chat, in: project, next: next)
            if problem == nil { RemoteHostFiles.shared.areDone(ids, of: device) }
            return problem
        case .stop(_, let chat):
            guard case .live(let chat) = RemoteHostChats.find(chat) else { return nil }
            chat.cancel()
            return nil
        case .stopWork(_, let chat, let machine):
            // (Taking back is always right, however old the list was that it was pressed in.)
            AgentMachineWork.shared.stop(chat, on: machine)
            return nil
        case .answer(_, let key, let request, let option, let words):
            guard case .live(let chat) = RemoteHostChats.find(key) else { return gone }
            guard let waiting = chat.pendingPermission, waiting.id == request else { return notWaiting }
            // An app from before these cards shows a plain question, which doesn't say what the yes is to (`.approve` is the way).
            if waiting.question?.change != nil, option != AgentChatQuestion.skipID { return changeElsewhere }
            if let option {
                if option == RemoteAsk.alwaysInProjectID {
                    guard !waiting.options.contains(where: { $0.id == RemoteAsk.alwaysInProjectID }) else {
                        return isPhone ? RemotePhoneLimits.onlyOnTheMac : notWaiting
                    }
                    return answerAlwaysInProject(requestID: request, in: chat, isPhone: isPhone)
                }
                guard let picked = waiting.options.first(where: { $0.id == option }) else { return notWaiting }
                guard !isPhone || waiting.question != nil || RemotePhoneLimits.mayAnswer(kind: picked.kind) else { return RemotePhoneLimits.onlyOnTheMac }
                chat.answerPermission(requestID: request, optionID: option)
            } else if let words, waiting.question != nil, !words.isEmpty, words.allSatisfy({ $0.count <= RemoteWire.maxMessageCharacters }) {
                chat.answerQuestion(requestID: request, words: words)
            } else {
                return notWaiting
            }
            return nil
        case .approve(_, let key, let request, let keys):
            guard case .live(let chat) = RemoteHostChats.find(key) else { return gone }
            guard let change = chat.pendingPermission?.question?.change, chat.pendingPermission?.id == request else { return notWaiting }
            // (Never an unknown name, and nothing endless.)
            guard Set(keys.keys).isSubset(of: change.keys), keys.values.allSatisfy({ $0.count <= 8_000 }) else { return notWaiting }
            return chat.approveChange(requestID: request, keys: keys)
        case .move(_, let key, let request, let back):
            guard case .live(let chat) = RemoteHostChats.find(key) else { return gone }
            guard chat.pendingPermission?.id == request else { return notWaiting }
            chat.moveInQuestions(requestID: request, back ? .back : .keep)
            return nil
        case .card(_, let key, let card, let action, let words):
            guard !isPhone || RemotePhoneLimits.mayPress(card: action) else { return RemotePhoneLimits.onlyOnTheMac }
            guard case .live(let chat) = RemoteHostChats.find(key), let card = chat.card(card) else { return gone }
            if case .projectChange(let project, let record?, _, _) = card.kind {
                guard action == RemoteCard.undo, project == chat.projectSpaceID else { return nil }
                return await ProjectChanges.setUndone(true, record, in: project)
            }
            return press(card, in: chat, action: action, words: words, isPhone: isPhone)
        case .register(_, let key): return RemoteSetupHost.shared.register(key, device: device)
        case .project(_, let change): return isPhone ? await RemoteHostProjects.changeFromPhone(change) : await RemoteHostProjects.change(change)
        case .newChat(_, let chat, let folder, let agent, let text, let setup, let ids, let project):
            guard let files = RemoteHostFiles.shared.files(ids, of: device) else { return RemoteHostFiles.notThere }
            let problem = await RemoteHostProjects.newChat(chat, folder: folder, agent: agent, message: AgentPaneAfar(text, files: files), setup: setup, project: project, isPhone: isPhone)
            if problem == nil { RemoteHostFiles.shared.areDone(ids, of: device) }
            return problem
        case .option(_, let key, let option, let value, let isSure):
            guard case .live(let chat) = RemoteHostChats.find(key) else { return gone }
            return await RemoteHostOptions.pick(value, for: option, isSure: isSure == true, in: chat)
        case .chatFolder(_, let key, let path, let change): return await RemoteHostProjects.change(change, of: path, inChat: key, isPhone: isPhone)
        case .edit(_, let chat, let edit): return await RemoteHostEdits.make(edit, in: chat)
        case .artifactEdit(_, let project, let artifact, let edit): return await RemoteHostArtifacts.make(edit, of: artifact, in: project)
        case .queue(_, let chat, let item, let text, let edit): return RemoteHostEdits.make(edit, of: item, saying: text, in: chat)
        case .alerts(_, let on, let account): return isPhone ? await RemoteHostAlerts.shared.set(on, for: device, account: account) : RemoteHostAlerts.notPossible
        case .changeNote(_, let change): return RemoteHostNotes.change(change, isPhone: isPhone)
        case .changePlugin(_, let agent, let item, let change): return isPhone ? await RemoteHostPlugins.change(change, of: item, agent: agent) : RemotePhoneLimits.onlyOnTheMac
        case .changeSetting(_, let change): return isPhone ? RemoteHostSettings.change(change) : RemotePhoneLimits.onlyOnTheMac
        case .update(_, let ask): return isPhone ? await RemoteHostUpdates.shared.take(ask, from: device) : RemotePhoneLimits.onlyOnTheMac
        case .tryAlert: return await RemoteHostAlerts.shared.tryOut(on: device)
        case .signIn(_, let run, let ask): return isPhone ? RemoteHostSignIns.shared.take(ask, run: run, from: device) : RemotePhoneLimits.onlyOnTheMac
        case .watch, .unwatch, .seen, .folders, .projectSettings, .media, .artifact, .file, .usage, .notes, .note, .plugins, .settings, .changeKey, .port, .stream, .askGrant, .offersBrowser, .browseWaits, .browsed, .mutual, .forgetMe, .askAgain, .ping: return nil
        }
    }

    /// The person looked at a chat on their other Mac: it no longer waits to be looked at on either.
    static func seen(_ key: UUID) {
        guard case .live(let chat) = RemoteHostChats.find(key) else {
            // Asleep since Aere restarted here: its saved chat says so.
            guard case .saved(let record) = RemoteHostChats.find(key), record.isUnseen == true else { return }
            ProjectCoordinator.keepUnseen(false, of: key)
            return ProjectSpaces.changed()
        }
        chat.markSeen()
        // As at home: its reports leave the inbox, and the coordinator's chat holds every report's card.
        if let project = chat.projectSpaceID { ProjectSpaces.markReportsRead(in: project, of: ObjectIdentifier(chat), all: chat.isCoordinator) }
    }

    // MARK: Writing

    private static func send(_ message: AgentPaneAfar, to key: UUID?, in projectID: UUID, next: RemoteNextAgent? = nil) async -> String? {
        guard !message.text.isEmpty else { return nil }
        guard message.text.count <= RemoteWire.maxMessageCharacters else { return "That message is too long." }
        await ProjectChatStore.waitUntilLoaded()
        if projectID == RemoteWire.noProject {
            // (There it goes on as a new chat: `RemoteChatSetup.goesOnFrom`.)
            guard next == nil else { return couldNotStart }
            switch key.flatMap(RemoteHostChats.find) {
            case .live(let chat) where chat.projectSpaceID == nil: return write(message, to: chat)
            case .asleep(let saved): return await RemoteHostProjects.wake(saved, for: message)
            default: return gone
            }
        }
        guard let project = AereProjects.project(projectID), !project.isArchived else { return noProject }
        guard let key else { return await writeToCoordinator(message, of: project, next: next) }
        if let next { return await handOn(message, to: next, in: key, of: projectID) }
        switch RemoteHostChats.find(key) {
        case .live(let chat):
            guard chat.projectSpaceID == projectID else { return gone }
            return write(message, to: chat)
        case .saved(let record):
            guard record.projectID == projectID else { return gone }
            return await wake(record, for: message)
        case .asleep, nil: return gone
        }
    }

    /// Another agent goes on with this thread or coordinator, as picked in its own agent menu here, and gets the message.
    private static func handOn(_ message: AgentPaneAfar, to next: RemoteNextAgent, in key: UUID, of project: UUID) async -> String? {
        /// Awake or asleep. Nil: not here (any more).
        func find() -> (live: AgentPaneChat?, saved: ProjectChatRecord?)? {
            switch RemoteHostChats.find(key) {
            case .live(let chat)? where chat.projectSpaceID == project: (chat, nil)
            case .saved(let record)? where record.projectID == project: (nil, record)
            default: nil
            }
        }
        let isSure = next.isSure == true
        guard let first = find() else { return gone }
        guard let pane = first.live.flatMap(ProjectSpaces.controller) ?? pane(for: project) else { return noWindow }
        guard await pane.findAgents(within: 15) else { return "That Mac is still looking for its agents. Try again in a moment." }
        guard let now = find() else { return gone }
        // It has the chat already: picked here meanwhile, or the message before this one brought it.
        if let chat = now.live, chat.choice.kind.rawValue == next.agent { return await write(message, to: chat, picks: next.picks, isSure: isSure) }
        if let record = now.saved, record.kind.rawValue == next.agent { return await wake(record, for: message, picks: next.picks, isSure: isSure) }
        guard let choice = pane.readyChoices.first(where: { $0.kind.rawValue == next.agent }) else { return RemoteHostProjects.missing(AgentPaneAgentKind(rawValue: next.agent)) }
        if let problem = RemoteHostCommands.problem(with: message, for: choice.kind) { return problem }
        let offered = RemoteHostOptions.wire(AgentPaneOptionsMemory.predicted(for: choice.kind), of: choice.kind)
        if let problem = RemoteHostOptions.problem(with: next.picks, isSure: isSure, in: offered, agent: choice.displayName) { return problem }
        // Its own agent isn't started for that, and may be one that can't be: what was said is Aere's.
        guard let chat = now.live ?? now.saved.flatMap({ pane.reopenProjectChat($0, shows: false, rests: true) }) else { return couldNotStart }
        // (One that is just waking for a message would never answer it.)
        guard !chat.isBusy, chat.pendingPermission == nil, !([.idle, .starting].contains(chat.phase) && chat.hasMessageWaiting) else { return RemoteHostProjects.isAtWork(chat) }
        guard let its = ProjectSpaces.controller(of: chat) else { return gone }
        if chat.isTakingOver, chat.before?.choice.kind == choice.kind {
            // Another one was picked here and got nothing yet: it is still this one's chat.
            await its.goBack(from: chat)
            guard let back = find()?.live else { return gone }
            return await write(message, to: back, picks: next.picks, isSure: isSure)
        }
        /// One that was opened only for this.
        func sleepsAgain() {
            guard now.live == nil, case .live(let still)? = RemoteHostChats.find(key), still.wasOnlyRead, its.chat !== still else { return }
            its.closeChat(still, ask: false, reselect: false)
        }
        guard let taken = await its.handOver(chat, to: choice, key: key) else {
            sleepsAgain()
            return couldNotStart
        }
        guard taken.takeFromAfar(message) else {
            await its.goBack(from: taken)
            sleepsAgain()
            return cantTake
        }
        RemoteHostOptions.setUp(taken, with: next.picks, from: offered)
        return nil
    }

    /// To an agent that has the chat already, in the mode that was picked with the message: in a freer one it could do more than they meant.
    private static func write(_ message: AgentPaneAfar, to chat: AgentPaneChat, picks: [String: String], isSure: Bool) async -> String? {
        if let mode = RemoteHostOptions.wire(chat.shownOptions, of: chat.choice.kind).first(where: { $0.kind == "mode" }), let value = picks[mode.id], value != mode.value {
            let key = chat.projectKey
            if let problem = await RemoteHostOptions.pick(value, for: mode.id, isSure: isSure, in: chat) { return problem }
            guard case .live(let still)? = RemoteHostChats.find(key), still === chat else { return gone }
        }
        return write(message, to: chat)
    }

    /// As the person's own Return in this chat's box.
    static func write(_ message: AgentPaneAfar, to chat: AgentPaneChat) -> String? {
        if case .failed(let why) = chat.phase {
            // Its agent crashed or never started. From afar this message is the only way to start it again.
            guard let isTaken = ProjectSpaces.controller(of: chat)?.startAgain(chat, forRemote: message) else { return "This chat stopped: \(why)" }
            return isTaken ? nil : cantTake
        }
        if let problem = RemoteHostCommands.problem(with: message, for: chat.choice.kind) { return problem }
        var message = message
        if !chat.commands.isEmpty {
            let kind = chat.choice.kind, listed = chat.listedCommands
            // The device didn't know yet that this is a control of Aere's: the agent would take it for a message.
            if let command = AgentPaneAereCommand.match(message.text, kind: kind, besides: listed) { return "/\(command.name) isn\u{2019}t a message for the agent. Write it in the box again." }
            if let spelled = AgentPaneAereCommand.agentSpelling(message.text, kind: kind, besides: listed) { message.text = spelled }
        }
        // What was written before it and couldn't go yet.
        chat.goOnFromAfar(chat.takeUnsentFromAfar())
        // (2026-12-27) It answers the question that waits there, as one from this Mac's own box does.
        let asked = chat.question(forMessageFromAfar: message.text, asked: message.asked), said = message.text
        let isTheAnswer = asked.map(chat.isAnsweredByMessage) ?? false
        if let asked, !isTheAnswer {
            // The files go first: when there is no room for them, nothing was answered and all of it can be sent again.
            message.text = AgentPaneChat.withAnswer
            guard message.files.isEmpty || chat.takeFromAfar(message) else { return cantTake }
            chat.answerQuestion(requestID: asked.id, words: [said], message: AgentPaneAfar(said), isFromAfar: true)
            return nil
        }
        let isQueued = chat.acceptsQueuedMessage
        guard chat.takeFromAfar(message, note: isTheAnswer ? chat.answerNote() : nil, answers: isTheAnswer ? asked?.question : nil) else {
            return isQueued ? "Too many messages wait for this agent already." : cantTake
        }
        if let asked, isTheAnswer { chat.closeQuestion(asked.id, saidInMessage: [said]) }
        return nil
    }

    /// Agents are signed in again. What a device wrote and they couldn't start for goes now.
    static func sendWhatWaited(for kinds: Set<AgentPaneAgentKind>) {
        for chat in ProjectSpaces.allChats where kinds.contains(chat.choice.kind) && chat.waitsForSignIn {
            if case .failed = chat.phase, let first = chat.unsentFromAfar.first { _ = ProjectSpaces.controller(of: chat)?.startAgain(chat, forRemote: first) }
            else if chat.phase == .resting || chat.phase == .ready { chat.goOnFromAfar(chat.takeUnsentFromAfar()) }
        }
    }

    static let noProject = "This project is archived, or was removed."
    static let cantTake = "This chat can't take a message right now."

    /// `picks`: what was picked with the message. Only the mode counts here.
    static func wake(_ record: ProjectChatRecord, for message: AgentPaneAfar, picks: [String: String] = [:], isSure: Bool = false) async -> String? {
        guard let pane = pane(for: record.projectID) else { return noWindow }
        guard await pane.findAgents(within: 15) else { return "That Mac is still looking for its agents. Try again in a moment." }
        // Someone woke it meanwhile.
        if case .live(let chat) = RemoteHostChats.find(record.key) { return await write(message, to: chat, picks: picks, isSure: isSure) }
        if let problem = RemoteHostCommands.problem(with: message, for: record.kind) { return problem }
        let name = AereAgent(kind: record.kind).displayName
        let offered = picks.isEmpty ? [] : RemoteHostOptions.wire(AgentPaneOptionsMemory.predicted(for: record.kind), of: record.kind).filter { $0.kind == "mode" }
        if let problem = offered.isEmpty ? nil : RemoteHostOptions.problem(with: picks, isSure: isSure, in: offered, agent: name) { return problem }
        guard pane.canOpen(record.kind) else { return "\(name) isn't set up on that Mac any more." }
        guard let chat = pane.reopenProjectChat(record, shows: false) else { return couldNotStart }
        chat.wokenForMessage = true  // if its agent can't start, it goes back to sleep
        guard chat.takeFromAfar(message) else {
            pane.closeChat(chat, ask: false, reselect: false)
            return cantTake
        }
        RemoteHostOptions.setUp(chat, with: picks, from: offered)
        return nil
    }

    private static func writeToCoordinator(_ message: AgentPaneAfar, of project: AereProject, next: RemoteNextAgent? = nil) async -> String? {
        if let chat = ProjectSpaces.coordinator(in: project.id) {
            if let next { return await handOn(message, to: next, in: chat.projectKey, of: project.id) }
            return write(message, to: chat)
        }
        if let record = ProjectChatStore.coordinatorRecord(in: project.id) {
            if let next { return await handOn(message, to: next, in: record.key, of: project.id) }
            return await wake(record, for: message)
        }
        guard let pane = pane(for: project.id) else { return noWindow }
        guard await pane.findAgents(within: 15) else { return "That Mac is still looking for its agents. Try again in a moment." }
        if let chat = ProjectSpaces.coordinator(in: project.id) {
            if let next { return await handOn(message, to: next, in: chat.projectKey, of: project.id) }
            return write(message, to: chat)
        }
        let ready = pane.readyChoices
        let picked: AgentPaneAgentChoice?
        if let next {
            guard let choice = ready.first(where: { $0.kind.rawValue == next.agent }) else { return RemoteHostProjects.missing(AgentPaneAgentKind(rawValue: next.agent)) }
            picked = choice
        } else {
            picked = project.coordinator.flatMap { kind in ready.first { $0.kind == kind } }
                ?? AgentPaneAgentPicking.defaultChoice(ready, last: AgentPaneLastAgent.load())
        }
        guard let picked else { return "No agent is ready on that Mac. Set one up there first." }
        if let next {
            if let problem = RemoteHostCommands.problem(with: message, for: picked.kind) { return problem }
            let offered = RemoteHostOptions.wire(AgentPaneOptionsMemory.predicted(for: picked.kind, mustAsk: true), of: picked.kind)
            if let problem = RemoteHostOptions.problem(with: next.picks, isSure: next.isSure == true, in: offered, agent: picked.displayName) { return problem }
        }
        guard let place = ProjectCoordinator.workplace(for: project) else { return "This project's folder can't be found on that Mac." }
        let start = AgentProjectStart(spaceID: project.id, isCoordinator: true)
        guard let chat = pane.startChat(picked, workplace: place, project: start, shows: false) else { return couldNotStart }
        chat.isBegunElsewhere = true
        guard chat.takeFromAfar(message) else {
            pane.closeChat(chat, ask: false, reselect: false)
            return cantTake
        }
        if let next {
            let offered = RemoteHostOptions.wire(AgentPaneOptionsMemory.predicted(for: picked.kind, mustAsk: true), of: picked.kind)
            RemoteHostOptions.setUp(chat, with: next.picks, from: offered)
        }
        return nil
    }

    static let noWindow = "Aere has no window open on that Mac."
    static let couldNotStart = "The chat couldn't be started on that Mac."

    /// The window a chat of `project` starts in: where the project's other chats are, else one of its profile, else any.
    /// With no window open one is opened (the person asked for this from afar).
    /// Nil: for a chat outside projects. `opensWindow` false: only in a window that is there.
    static func pane(for project: UUID?, opensWindow: Bool = true) -> AgentPaneController? {
        let app = AereAppController.shared
        let panes = app.browserControllers.filter { !$0.isIncognito && $0.window != nil }.map(\.agentPaneController)
        let profile = project.flatMap(AereProjects.project)?.profileID ?? app.currentBrowser?.currentSpace.profileID
        return panes.first(where: { project != nil && $0.chats.contains { $0.projectSpaceID == project } })
            ?? panes.first(where: { $0.browser?.currentSpace.profileID == profile }) ?? panes.first ?? (opensWindow ? app.openBrowserWindow()?.agentPaneController : nil)
    }

    // MARK: Aere's cards

    /// Shared host-side eligibility check for advertising (`RemoteAsk.offersAlways`) and accepting
    /// ("Always allow in this project") over `.answer` and `.card` from a phone/remote device.
    /// Rejects truncated input/changes (`isInputCut`, `areChangesCut`), requests that exceed the
    /// remote projection budget (`RemoteWire.maxAskBytes`), and command rules whose effective folder
    /// (`cwd`, named `cd <path>`, or chat working folder) falls outside resolved project/thread roots.
    static func mayOfferAlwaysInProject(_ request: AgentChatPermissionRequest, in chat: AgentPaneChat) -> Bool {
        guard request.question == nil, request.toolCall.plan == nil,
              !request.toolCall.isInputCut, !request.toolCall.areChangesCut,
              !request.isHeld, request.machine == nil,
              !request.options.contains(where: { $0.id == RemoteAsk.alwaysInProjectID }),
              let project = chat.projectSpaceID,
              let rule = ProjectCoordinator.rule(for: request, in: chat),
              ProjectCoordinator.wouldHold(request, in: chat) else { return false }
        if rule.hasPrefix("execute:") {
            guard ProjectCoordinator.isCommandInProject(request.toolCall, in: chat, project: project) else { return false }
        }
        var projected = RemoteOut.ask(request, holdsTurn: !chat.localQuestions.contains(request.id),
                                      folder: RemoteHostChats.workingFolder(of: chat.workplace))
        projected.tool.output = projected.tool.output.map { RemoteWire.clipped($0, to: RemoteWire.maxToolCharacters) }
        guard projected.tool.isCut != true,
              projected.tool.roughBytes <= RemoteWire.maxAskBytes else { return false }
        return true
    }

    /// Checks and applies "Always allow in this project" for `chat`'s waiting permission request.
    /// Never downgrades a forbidden or truncated request to `allow_once`.
    static func answerAlwaysInProject(requestID: String, in chat: AgentPaneChat, isPhone: Bool) -> String? {
        guard let waiting = chat.pendingPermission, waiting.id == requestID else { return notWaiting }
        guard mayOfferAlwaysInProject(waiting, in: chat),
              ProjectCoordinator.allowInProject(requestID: requestID, in: chat, phoneScoped: isPhone) else {
            return isPhone ? RemotePhoneLimits.onlyOnTheMac : notWaiting
        }
        return nil
    }

    private static func press(_ card: AgentPaneCard, in chat: AgentPaneChat, action: String?, words: [String]?, isPhone: Bool = false) -> String? {
        switch card.kind {
        case .permission(let thread, _, let request, _, _, let offersAlways, nil):
            let answer: ProjectCoordinator.Answer? = switch action {
            case "allowOnce": .allowOnce
            case "allowAlways": .alwaysInProject
            case "deny": .deny
            default: nil
            }
            guard let answer else { return nil }
            if answer == .alwaysInProject {
                guard offersAlways,
                      case .live(let target) = RemoteHostChats.find(thread),
                      target.projectSpaceID != nil,
                      target.projectSpaceID == chat.projectSpaceID else {
                    return isPhone ? RemotePhoneLimits.onlyOnTheMac
                        : "That question can't be answered that way from here. Open its thread and answer it there."
                }
                if let problem = answerAlwaysInProject(requestID: request, in: target, isPhone: isPhone) {
                    return isPhone ? problem : "That question can't be answered that way from here. Open its thread and answer it there."
                }
                return nil
            }
            return ProjectCoordinator.answer(answer, thread: thread, requestID: request) ? nil
                : "That question can't be answered that way from here. Open its thread and answer it there."
        case .question(let thread, _, let request, _, nil):
            let done = if let action {
                ProjectCoordinator.answerQuestion(thread: thread, requestID: request, optionID: action)
            } else {
                ProjectCoordinator.answerQuestion(thread: thread, requestID: request, words: words ?? [])
            }
            return done ? nil : "That question can't be answered from here right now. Open its thread and answer it there."
        case .plan:
            guard let action, chat.isCoordinator, let pane = ProjectSpaces.controller(of: chat) else { return gone }
            pane.startPlanned(card.id, action, of: chat) { [weak chat] why in chat?.appendAereNotice("A thread didn't start: \(why)") }
            return nil
        case .projectServers(_, _, nil):
            guard action == "use" || action == "decline" else { return nil }
            chat.answerProjectServers(card.id, use: action == "use")
            return nil
        case .permission, .question, .projectServers: return notWaiting
        // Everything else is only looked at; opening a thread happens on the other Mac.
        default: return nil
        }
    }
}
