//
//  ArtifactCommentSending.swift
//  Aere Browser
//
//  (Agent experience PR D) Who an artifact's comments can go to, and sending them: one ordinary message from the person,
//  through the chat's own `send` (what Return in its composer calls). A thread asleep since Aere restarted is reopened as
//  the project page reopens it. The comments count as sent only once the chat has the message: where it can't take one
//  (busy, waiting for an answer, stopped) they stay, and the person reads why. Where its turn then never starts, or fails
//  before any answer, they come back as unsent.
//
//  A message never answers a question that waits in the chat: while one does, nothing is sent.
//

import AppKit

/// One chat the comments can go to.
struct ArtifactCommentTarget: Equatable {
    enum Place: Equatable {
        case live
        /// Asleep since Aere restarted: sending reopens it.
        case asleep
        /// Not there (a project without a coordinator chat yet; a chat outside projects that was closed).
        case missing
    }

    /// The chat's `projectKey` (nil: none).
    var key: UUID?
    /// "t3", "coordinator" or "chat".
    var label: String
    var agent: String
    var place: Place

    /// "t3 · Claude Code"; a chat outside projects: "Claude Code".
    var title: String {
        if label == "chat" { return agent.isEmpty ? "its chat" : agent }
        return agent.isEmpty ? label : "\(label) · \(agent)"
    }

    /// In a sentence: "t3", "the coordinator", "Claude Code".
    var spoken: String { label == "coordinator" ? "the coordinator" : label == "chat" ? title : label }
}

@MainActor
enum ArtifactCommentSending {
    enum Outcome: Equatable {
        case sent(count: Int, to: String)
        case kept(why: String)
    }

    /// Comments on their way while their chat wakes: the artifact and who it is.
    private(set) static var waking: [UUID: String] = [:]
    /// Why an artifact's comments came back after they were sent (until they are sent again).
    private(set) static var cameBack: [UUID: String] = [:]
    /// How long a chat may take to wake.
    static var wakeTimeout: TimeInterval = 180
    /// How long finding the agents on this Mac may take, where that wasn't done yet.
    static var findTimeout: TimeInterval = 20

    static func resetForTests() {
        waking = [:]
        cameBack = [:]
        wakeTimeout = 180
        findTimeout = 20
    }

    // MARK: Who

    /// The artifact's maker first (gone: the coordinator), then the coordinator, then every running thread.
    /// Outside projects: only the chat that made it (no other chat can change it).
    static func targets(for artifact: AereArtifact) -> [ArtifactCommentTarget] {
        targets(for: artifact, chats: ProjectSpaces.allChats, record: ProjectChatStore.record,
                coordinatorRecord: artifact.projectID.flatMap(ProjectChatStore.coordinatorRecord))
    }

    static func targets(for artifact: AereArtifact, chats: [AgentPaneChat], record: (UUID) -> ProjectChatRecord?,
                        coordinatorRecord: ProjectChatRecord?) -> [ArtifactCommentTarget] {
        let live = chats.filter { $0.phase != .closed }
        let maker = live.first { $0.projectKey == artifact.chatKey }
        guard let project = artifact.projectID else {
            let agent = maker?.choice.displayName ?? AgentPaneAgentKind(rawValue: artifact.madeByAgent).map { AereAgent(kind: $0).displayName } ?? ""
            return [ArtifactCommentTarget(key: maker == nil ? nil : artifact.chatKey, label: "chat", agent: agent, place: maker == nil ? .missing : .live)]
        }
        var found: [ArtifactCommentTarget] = []
        // (A copy from another project says who made the first one. No chat there can read this one.)
        let own = maker.flatMap { $0.projectSpaceID == project ? $0 : nil }
        if let own, !own.isCoordinator {
            found.append(target(own))
        } else if own == nil, let record = record(artifact.chatKey), record.projectID == project, record.role == .thread {
            found.append(target(record))
        }
        let coordinator = coordinator(live.first { $0.projectSpaceID == project && $0.isCoordinator }, coordinatorRecord)
        if artifact.madeBy == "coordinator" { found.insert(coordinator, at: 0) } else { found.append(coordinator) }
        let threads = live.filter { $0.projectSpaceID == project && !$0.isCoordinator && !$0.isNewChat && !$0.hasFailed }
        for thread in threads.sorted(by: { ($0.projectThreadNumber ?? 0) < ($1.projectThreadNumber ?? 0) })
        where !found.contains(where: { $0.key == thread.projectKey }) {
            found.append(target(thread))
        }
        return found
    }

    private static func target(_ chat: AgentPaneChat) -> ArtifactCommentTarget {
        ArtifactCommentTarget(key: chat.projectKey, label: ProjectSpaces.threadID(of: chat) ?? "thread", agent: chat.choice.displayName, place: .live)
    }

    private static func target(_ record: ProjectChatRecord) -> ArtifactCommentTarget {
        ArtifactCommentTarget(key: record.key, label: record.number.map { "t\($0)" } ?? "thread", agent: AereAgent(kind: record.kind).displayName, place: .asleep)
    }

    private static func coordinator(_ chat: AgentPaneChat?, _ record: ProjectChatRecord?) -> ArtifactCommentTarget {
        if let chat {
            return ArtifactCommentTarget(key: chat.projectKey, label: "coordinator", agent: chat.choice.displayName, place: .live)
        }
        if let record {
            return ArtifactCommentTarget(key: record.key, label: "coordinator", agent: AereAgent(kind: record.kind).displayName, place: .asleep)
        }
        return ArtifactCommentTarget(key: nil, label: "coordinator", agent: "", place: .missing)
    }

    // MARK: Sending

    /// Why a chat that is there can't take a message now (nil: it can, or will in a moment).
    static func problem(_ chat: AgentPaneChat, _ name: String) -> String? {
        let name = name.hasPrefix("the ") ? "T" + name.dropFirst() : name
        if chat.pendingPermission != nil { return "\(name) is waiting for your answer. Answer it first, then send your comments." }
        switch chat.phase {
        case .ready, .resting: return chat.queuedMessages.isEmpty ? nil : "\(name) is still working. Send your comments when it’s done."
        case .idle, .starting: return nil
        case .waiting, .running: return "\(name) is still working. Send your comments when it’s done."
        case .failed, .closed: return "\(name) has stopped, so it can’t take messages. Pick another chat in the ▾ menu."
        }
    }

    /// Sends the artifact's unsent comments to `target`.
    static func send(_ id: UUID, to target: ArtifactCommentTarget, pane: AgentPaneController?) async -> Outcome {
        guard waking[id] == nil else { return .kept(why: "Your comments are already on their way.") }
        await ArtifactComments.load(id)?.value
        guard waking[id] == nil else { return .kept(why: "Your comments are already on their way.") }
        guard ArtifactComments.isReady(id) else { return .kept(why: ArtifactComments.notReadyMessage) }
        guard let artifact = AereArtifacts.artifact(id), !ArtifactComments.drafts(id).isEmpty else { return .kept(why: "There are no comments to send.") }
        if let project = AereProjects.project(artifact.projectID), project.isArchived {
            return .kept(why: "\(project.name) is archived. Unarchive it to send your comments.")
        }
        cameBack[id] = nil
        defer { endWaking(id) }
        switch await chat(for: artifact, target, pane: pane) {
        case .failure(let refusal): return .kept(why: refusal.text)
        case .success(let (chat, isReopened)): return await deliver(id, to: target, chat, isReopened: isReopened)
        }
    }

    /// The person's words about a design (`part`: what they are on), to the chat beside it, else to the one its comments would go to. They
    /// wait there where its agent works. Why they couldn't go (nil: they did). `chosen`: the chat, just before. `fromAfar`:
    /// the person is at their phone, and the chat on screen here says nothing about where they are.
    static func say(_ text: String, about part: AgentPanePickedPart?, of artifact: AereArtifact, pane: AgentPaneController, fromAfar: Bool = false,
                    chosen: (AgentPaneChat) -> Void = { _ in }) async -> String? {
        if let project = AereProjects.project(artifact.projectID), project.isArchived { return "\(project.name) is archived." }
        // (Two at once wake one chat.)
        let end = Date().addingTimeInterval(findTimeout)
        while waking[artifact.id] != nil, Date() < end { try? await Task.sleep(for: .milliseconds(100)) }
        let goesTo: AgentPaneChat
        if !fromAfar, let beside = pane.chat(for: artifact) {
            goesTo = beside
        } else {
            guard let target = targets(for: artifact).first else { return "There is no chat to send it to." }
            let found = await chat(for: artifact, target, pane: pane)
            endWaking(artifact.id)
            switch found {
            case .failure(let refusal): return refusal.text
            case .success(let (chat, _)): goesTo = chat
            }
        }
        chosen(goesTo)
        return pane.say(text, about: part, to: goesTo) ? nil : "\(goesTo.choice.displayName) can’t take a message right now."
    }

    private static func endWaking(_ id: UUID) {
        if waking.removeValue(forKey: id) != nil { NotificationCenter.default.post(name: ArtifactComments.changed, object: id) }
    }

    /// The chat `target` is, reopened where it is asleep (true), or why it can't take anything.
    private static func chat(for artifact: AereArtifact, _ target: ArtifactCommentTarget,
                             pane: AgentPaneController?) async -> Result<(AgentPaneChat, Bool), ArtifactRefusal> {
        let id = artifact.id
        func no(_ why: String) -> Result<(AgentPaneChat, Bool), ArtifactRefusal> { .failure(ArtifactRefusal(why)) }
        func liveChat() -> AgentPaneChat? { ProjectSpaces.allChats.first { $0.projectKey == target.key && $0.phase != .closed } }
        if let live = liveChat() {
            return .success((live, false))
        } else if let key = target.key, ProjectChatStore.record(key) != nil {
            guard let pane else { return no("\(target.title) couldn’t be opened again. Your comments are still here.") }
            // (The agents are known once a window's Agent pane was open; from an artifact's tab it may not have been.)
            startWaking(id, target)
            let isFound = await pane.findAgents(within: findTimeout)
            if let live = liveChat() { return .success((live, false)) }
            guard let record = ProjectChatStore.record(key) else { return no("\(target.spoken) isn’t there any more. Pick another chat in the ▾ menu.") }
            if let why = reopenProblem(record, target, knows: isFound ? pane.knownChoices : nil) { return no(why) }
            guard let woken = pane.reopenProjectChat(record, shows: false) else {
                return no("\(target.title) couldn’t be opened again. Your comments are still here.")
            }
            // Resolved: the comments reopen it (as any message does).
            ProjectCoordinator.reopenIfResolved(woken)
            woken.wokenForMessage = true  // if its agent can't start, it goes back to sleep
            return .success((woken, true))
        } else if target.label == "coordinator" {
            return no("This project has no coordinator chat yet. Write to it once on the project’s page, then send.")
        } else if target.label == "chat" {
            return no("The chat that made \(artifact.handle) is closed. Open it again, then send your comments.")
        }
        return no("\(target.label) isn’t there any more. Pick another chat in the ▾ menu.")
    }

    private static func startWaking(_ id: UUID, _ target: ArtifactCommentTarget) {
        guard waking[id] == nil else { return }
        waking[id] = target.spoken
        NotificationCenter.default.post(name: ArtifactComments.changed, object: id)
    }

    /// Why a sleeping chat can't be reopened (nil: it can). `knows`: the agents found on this Mac (nil: still looking).
    static func reopenProblem(_ record: ProjectChatRecord, _ target: ArtifactCommentTarget, knows: [AgentPaneAgentChoice]?) -> String? {
        guard let knows else { return "Aere is still looking for the agents on this Mac. Try again in a moment." }
        guard knows.contains(where: { $0.kind == record.kind && $0.isAvailable }) else {
            return "\(AereAgent(kind: record.kind).displayName) isn’t set up on this Mac any more, so \(target.spoken) can’t be reopened."
        }
        return nil
    }

    /// Waits for `chat` where it must start first, then sends. (`send` ends `waking`.)
    private static func deliver(_ id: UUID, to target: ArtifactCommentTarget, _ chat: AgentPaneChat, isReopened: Bool) async -> Outcome {
        if let why = problem(chat, target.spoken) { return .kept(why: why) }
        if chat.phase != .ready {
            startWaking(id, target)
            // (Review) A chat opened only to read starts as a reopened one does (it may run a summary's turn first).
            let startsNow = chat.startsWhenWoken
            if chat.phase == .resting { chat.wake() }
            if let why = await whenReady(chat, target, isReopened: isReopened || startsNow) { return .kept(why: why) }
            return post(id, to: target, chat)
        }
        return post(id, to: target, chat)
    }

    /// Waits for a chat that starts or wakes (nil: it is ready).
    private static func whenReady(_ chat: AgentPaneChat, _ target: ArtifactCommentTarget, isReopened: Bool) async -> String? {
        let end = Date().addingTimeInterval(wakeTimeout)
        var wokeAgain = false
        while Date() < end {
            // (A folder taken out while it woke: its agent closed once more.)
            if chat.phase == .resting, !wokeAgain {
                wokeAgain = true
                chat.wake()
            }
            if chat.phase == .ready, chat.queuedMessages.isEmpty { return nil }
            if case .failed = chat.phase { return "\(target.title) couldn’t be started again. Your comments are still here." }
            if chat.phase == .closed || chat.phase == .resting { return "\(target.title) couldn’t be started again. Your comments are still here." }
            // (A reopened chat may first run a turn on the summary of what was said; a question in it is the person's to answer.)
            if chat.pendingPermission != nil || !isReopened && chat.isBusy { return problem(chat, target.spoken) }
            try? await Task.sleep(for: .milliseconds(100))
        }
        return "\(target.title) is taking long to start. Your comments are still here."
    }

    /// The chat is ready: the message goes as if typed there. Files waiting in its composer stay there. A comment the person
    /// is rewriting right now (it opened while the chat woke, or in another view) stays too.
    static func post(_ id: UUID, to target: ArtifactCommentTarget, _ chat: AgentPaneChat) -> Outcome {
        guard ArtifactComments.isReady(id) else { return .kept(why: ArtifactComments.notReadyMessage) }
        let all = ArtifactComments.drafts(id)  // as they are now: a note may have changed while the chat woke
        guard let artifact = AereArtifacts.artifact(id), !all.isEmpty else { return .kept(why: "There are no comments to send.") }
        let open = ArtifactCommentsController.beingRewritten(of: id)
        let drafts = all.filter { !open.contains($0.id) }
        guard !drafts.isEmpty else { return .kept(why: "Save the note you’re writing, then send.") }
        if let why = problem(chat, target.spoken) { return .kept(why: why) }
        let ids = drafts.map(\.id), sentAt = Date()
        cameBack[id] = nil
        // Marked first: the chat may say at once that it can't.
        ArtifactComments.markSent(ids, of: id, to: target.label, key: chat.projectKey, at: sentAt, onWay: true)
        let sent = ids.compactMap { ArtifactComments.comment($0, of: id) }
        let went = chat.send(ArtifactComment.message(artifact, sent), context: [], contextNames: nil, takesFiles: false) { arrived in
            if !arrived { cameBack[id] = "\(target.title) stopped before it read your comments. They’re here to send again." }
            let count = ArtifactComments.settle(ids, of: id, arrived: arrived)
            if count == 0 { cameBack[id] = nil }
        }
        guard went else {
            ArtifactComments.settle(ids, of: id, arrived: false)
            return .kept(why: "\(target.title) can’t take a message right now. Your comments are still here.")
        }
        ProjectSpaces.changed()
        return .sent(count: drafts.count, to: target.spoken)
    }
}
