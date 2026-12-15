//
//  ArtifactCommentSending.swift
//  Aere Browser
//
//  (Agent experience PR D) Who an artifact's comments can go to, and sending them: one ordinary message from the person,
//  through the chat's own `send` (what Return in its composer calls). A thread asleep since Aere restarted is reopened as
//  the project page reopens it. The comments count as sent only once the chat has the message: where it can't take one
//  (busy, waiting for an answer, stopped) they stay, and the person reads why.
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
    /// How long a chat may take to wake.
    static var wakeTimeout: TimeInterval = 180

    static func resetForTests() {
        waking = [:]
        wakeTimeout = 180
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
        if let maker, !maker.isCoordinator {
            found.append(target(maker))
        } else if maker == nil, let record = record(artifact.chatKey), record.role == .thread {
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
        guard let artifact = AereArtifacts.artifact(id), !ArtifactComments.drafts(id).isEmpty else { return .kept(why: "There are no comments to send.") }
        if let project = AereProjects.project(artifact.projectID), project.isArchived {
            return .kept(why: "\(project.name) is archived. Unarchive it to send your comments.")
        }
        let chat: AgentPaneChat
        var isReopened = false
        if let live = ProjectSpaces.allChats.first(where: { $0.projectKey == target.key && $0.phase != .closed }) {
            chat = live
        } else if let key = target.key, let record = ProjectChatStore.record(key) {
            guard let pane, let woken = pane.reopenProjectChat(record, shows: false) else {
                return .kept(why: "\(AereAgent(kind: record.kind).displayName) isn’t set up on this Mac any more, so \(target.spoken) can’t be reopened.")
            }
            // Resolved: it comes back as it was, as when the person opens it.
            if record.resolved, var back = ProjectChatStore.record(key) {
                back.resolved = false
                ProjectChatStore.save(back)
            }
            woken.wokenForMessage = true  // if its agent can't start, it goes back to sleep
            chat = woken
            isReopened = true
        } else if target.label == "coordinator" {
            return .kept(why: "This project has no coordinator chat yet. Write to it once on the project’s page, then send.")
        } else if target.label == "chat" {
            return .kept(why: "The chat that made \(artifact.handle) is closed. Open it again, then send your comments.")
        } else {
            return .kept(why: "\(target.label) isn’t there any more. Pick another chat in the ▾ menu.")
        }
        if let why = problem(chat, target.spoken) { return .kept(why: why) }
        if chat.phase != .ready {
            waking[id] = target.spoken
            NotificationCenter.default.post(name: ArtifactComments.changed, object: id)
            defer {
                waking[id] = nil
                NotificationCenter.default.post(name: ArtifactComments.changed, object: id)
            }
            if chat.phase == .resting { chat.wake() }
            if let why = await whenReady(chat, target, isReopened: isReopened) { return .kept(why: why) }
            return post(id, to: target, chat)
        }
        return post(id, to: target, chat)
    }

    /// Waits for a chat that starts or wakes (nil: it is ready).
    private static func whenReady(_ chat: AgentPaneChat, _ target: ArtifactCommentTarget, isReopened: Bool) async -> String? {
        let end = Date().addingTimeInterval(wakeTimeout)
        while Date() < end {
            if chat.phase == .ready, chat.queuedMessages.isEmpty { return nil }
            if case .failed = chat.phase { return "\(target.title) couldn’t be started again. Your comments are still here." }
            if chat.phase == .closed || chat.phase == .resting { return "\(target.title) couldn’t be started again. Your comments are still here." }
            // (A reopened chat may first run a turn on the summary of what was said; a question in it is the person's to answer.)
            if chat.pendingPermission != nil || !isReopened && chat.isBusy { return problem(chat, target.spoken) }
            try? await Task.sleep(for: .milliseconds(100))
        }
        return "\(target.title) is taking long to start. Your comments are still here."
    }

    /// The chat is ready: the message goes as if typed there. Files waiting in its composer stay there.
    private static func post(_ id: UUID, to target: ArtifactCommentTarget, _ chat: AgentPaneChat) -> Outcome {
        let drafts = ArtifactComments.drafts(id)  // as they are now: a note may have changed while the chat woke
        guard let artifact = AereArtifacts.artifact(id), !drafts.isEmpty else { return .kept(why: "There are no comments to send.") }
        if let why = problem(chat, target.spoken) { return .kept(why: why) }
        let files = chat.attachments.takePending()
        let went = chat.send(ArtifactComment.message(artifact, drafts), context: [], contextNames: nil)
        chat.attachments.putBack(files)
        guard went else { return .kept(why: "\(target.title) can’t take a message right now. Your comments are still here.") }
        ArtifactComments.markSent(drafts.map(\.id), of: id, to: target.label)
        ProjectSpaces.changed()
        return .sent(count: drafts.count, to: target.spoken)
    }
}
