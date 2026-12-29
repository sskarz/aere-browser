//
//  ProjectMCPTools+OtherProjects.swift
//  Aere Browser
//
//  (2026-12-24, Sanskar: coordinators talk to each other, as in Claude Projects, "without adding overhead to the
//  tooling"; 2026-12-29: "Make projects, agents message other project coordinators … fully controllable by the agents")
//  Any agent chat writes to another project's coordinator with the tool it already has: `message_thread` with `project`
//  (the other project's name) instead of `thread`. No list of projects in a prompt: a name Aere doesn't know is
//  answered with the names. A chat outside projects is offered the tool for this alone, in a few words of its own.
//
//  Rules:
//    - the first message goes to a coordinator only: another project's threads are its own business, and nothing of the
//      other project can be read;
//    - an answer goes back to whoever wrote (the coordinator, a thread, a chat outside projects): Aere's line above each
//      message says the address, and the address works only in the chat that got such a message (`hasHeardFrom`);
//    - only projects of the same profile, on this Mac, that aren't archived; nothing from an Incognito window;
//    - the message arrives as "From the coordinator of “X” (an agent, not the person)". It never counts as the person's
//      OK or their own words, and the person's messages aren't forwarded across projects;
//    - at most `ProjectMessageGuard.maxAcross` messages between two sides, both ways together, and `maxAcrossInAll`
//      between one side and all the others, until the person writes in it;
//    - a chat that is asleep, or a project's first coordinator, starts only in a window that shows its own profile, so that
//      the person sees where it works.
//

import AereAgentKit
import Foundation

/// Who wrote from outside a chat's own project, as the message's saved sender (`AgentPaneEntry.from`) names them.
nonisolated enum ProjectOutsider: Equatable {
    /// "the coordinator of “Aere Keyboard”". `mayAnswer`: the person had `ProjectAnswers.isAllowed` on when the message went
    /// to the agent (`AgentPaneChat.send` sets it). Part of the saved sender, so a message goes on showing what its agent
    /// was told after the switch changes or Aere restarts.
    case coordinator(project: String, mayAnswer: Bool = false)
    /// "thread t3 of “Aere Keyboard”".
    case thread(String, project: String, mayAnswer: Bool = false)
    /// "the chat “Plan the trip” (chat-1a2b3c4d)", outside projects. The id is the start of its `projectKey`.
    case chat(String, title: String)

    private static let coordinatorStart = "the coordinator of “", threadStart = "thread t", chatStart = "the chat “"
    private static let answersAllowed = " (answers allowed)"

    init?(_ source: String) {
        /// The project in "…X”" or "…X” (answers allowed)".
        func project(_ rest: Substring) -> (String, Bool)? {
            let mayAnswer = rest.hasSuffix("”" + Self.answersAllowed)
            let name = mayAnswer ? rest.dropLast(Self.answersAllowed.count) : rest
            return name.last == "”" ? (String(name.dropLast()), mayAnswer) : nil
        }
        if source.hasPrefix(Self.coordinatorStart) {
            guard let (name, mayAnswer) = project(source.dropFirst(Self.coordinatorStart.count)) else { return nil }
            self = .coordinator(project: name, mayAnswer: mayAnswer)
        } else if source.hasPrefix(Self.threadStart) {
            let rest = source.dropFirst(Self.threadStart.count), number = rest.prefix { $0.isASCII && $0.isNumber }
            guard !number.isEmpty, rest.dropFirst(number.count).hasPrefix(" of “"),
                  let (name, mayAnswer) = project(rest.dropFirst(number.count + 5)) else { return nil }
            self = .thread("t" + number, project: name, mayAnswer: mayAnswer)
        } else if source.hasPrefix(Self.chatStart), source.hasSuffix(")"),
                  let id = Self.chatID(in: String(source.dropLast().suffix(13))), source.dropLast(14).hasSuffix("” (") {
            self = .chat(id, title: String(source.dropFirst(Self.chatStart.count).dropLast(17)))
        } else {
            return nil
        }
    }

    /// The saved sender.
    var source: String {
        switch self {
        case .coordinator(_, let mayAnswer), .thread(_, _, let mayAnswer): name + (mayAnswer ? Self.answersAllowed : "")
        case .chat(let id, _): "\(name) (\(id))"
        }
    }

    /// The saved sender once the message goes to its agent.
    func source(mayAnswer: Bool) -> String {
        switch self {
        case .coordinator(let project, _): Self.coordinator(project: project, mayAnswer: mayAnswer).source
        case .thread(let id, let project, _): Self.thread(id, project: project, mayAnswer: mayAnswer).source
        case .chat: source
        }
    }

    /// Who it is, in words, without what its message allowed.
    var name: String {
        switch self {
        case .coordinator(let project, _): Self.coordinatorStart + project + "”"
        case .thread(let id, let project, _): "thread \(id) of “\(project)”"
        case .chat(_, let title): Self.chatStart + title + "”"
        }
    }

    /// What `message_thread` takes to write back to it.
    var address: String {
        switch self {
        case .coordinator(let project, _): "project “\(project)”"
        case .thread(let id, let project, _): "project “\(project)” and thread \(id)"
        case .chat(let id, _): "thread \(id)"
        }
    }

    /// Nil: a chat outside projects.
    var project: String? {
        switch self {
        case .coordinator(let project, _), .thread(_, let project, _): project
        case .chat: nil
        }
    }

    var mayAnswer: Bool {
        switch self {
        case .coordinator(_, let mayAnswer), .thread(_, _, let mayAnswer): mayAnswer
        case .chat: false
        }
    }

    /// "chat-1a2b3c4d".
    static func chatID(for key: UUID) -> String { "chat-" + key.uuidString.prefix(8).lowercased() }

    /// `text` when it is such an id.
    static func chatID(in text: String) -> String? {
        let id = text.trimmingCharacters(in: .whitespaces).lowercased()
        return id.count == 13 && id.hasPrefix("chat-") && id.dropFirst(5).allSatisfy { $0.isASCII && $0.isHexDigit } ? id : nil
    }

    /// A chat's title as it can stand in the sender: one line, and no quote that could end it early.
    @MainActor static func title(_ title: String) -> String {
        AgentAttentionCaption.singleLine(title.replacingOccurrences(of: "“", with: "\"").replacingOccurrences(of: "”", with: "\""), limit: 60)
    }
}

extension ProjectMCPTools {
    /// What `message_thread` tells a project's chats about `project`.
    static let otherProjects = "Or `project` (another Aere project's name) instead of `thread`: its coordinator gets `text` and "
        + "can answer; a wrong name lists them. "
    static let maxListedProjects = 40

    // MARK: Chats outside projects

    /// The profile whose projects a chat outside projects may write to. Nil: none (Incognito).
    private static func profile(outside chat: AgentPaneChat) -> UUID? {
        guard chat.projectSpaceID == nil, chat.homeWindow?.isIncognito != true else { return nil }
        return ChatMemory.owner(of: chat)
    }

    /// Whether a chat outside projects is offered `message_thread`: only where there is a project to write to. Settled when it
    /// connects, as every list of tools (docs/features/context-budget.md).
    static func reachesProjects(_ chat: AgentPaneChat) -> Bool {
        profile(outside: chat).map { !AereProjects.list(profileID: $0).isEmpty } ?? false
    }

    /// `message_thread` as such a chat is offered it.
    static let outsideDefinition: [String: Any] = {
        let string: [String: Any] = ["type": "string"]
        return ["name": "message_thread",
                "description": "Message the coordinator of one of the person's Aere projects (the agent that runs it), only when their "
                    + "request needs that project. `project`: its name; a wrong one lists them. `text` arrives as an agent's message, "
                    + "never as the person's OK, and it can answer here.",
                "inputSchema": ["type": "object", "properties": ["project": string, "text": string], "required": ["project", "text"]] as [String: Any],
                "annotations": ["readOnlyHint": false, "destructiveHint": false, "openWorldHint": false]]
    }()

    // MARK: Writing

    /// Who writes: their project, or the chat itself outside projects.
    private struct Side {
        /// What the limits count for (`ProjectMessageGuard`).
        var id: UUID
        var project: AereProject?
        var profileID: UUID
        var sender: ProjectOutsider
        /// In sentences to the agent.
        var name: String { project.map { "“\($0.name)”" } ?? "this chat" }
    }

    private static func side(of chat: AgentPaneChat) -> Result<Side, Refusal> {
        guard let space = chat.projectSpaceID else {
            guard let profile = profile(outside: chat) else { return .failure(Refusal(text: "This chat can't write to projects.")) }
            return .success(Side(id: chat.projectKey, project: nil, profileID: profile,
                                 sender: .chat(ProjectOutsider.chatID(for: chat.projectKey), title: ProjectOutsider.title(ProjectSpaces.title(of: chat)))))
        }
        guard let own = AereProjects.project(space) else { return .failure(Refusal(text: "The project isn't there any more.")) }
        guard !own.isArchived else { return .failure(Refusal(text: "Your project is archived, so it doesn't write to others. Tell the person.")) }
        if chat.isCoordinator { return .success(Side(id: space, project: own, profileID: own.profileID, sender: .coordinator(project: own.name))) }
        guard let id = ProjectSpaces.threadID(of: chat) else { return .failure(Refusal(text: "This thread can't write to other projects yet.")) }
        return .success(Side(id: space, project: own, profileID: own.profileID, sender: .thread(id, project: own.name)))
    }

    /// `text`, once it can go; the person's messages aren't forwarded across projects.
    private static func ownWords(_ arguments: [String: Any]) -> Result<String, Refusal> {
        switch passOn(arguments) {
        case .failure(let why): return .failure(why)
        case .success(let asked):
            guard asked != true else {
                return .failure(Refusal(text: "The person's messages aren't forwarded to other projects. Say what you need in text, without pass_on."))
            }
        }
        let message = (arguments["text"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !message.isEmpty else { return .failure(Refusal(text: "message_thread needs text.")) }
        guard message.count <= maxMessageCharacters else {
            return .failure(Refusal(text: "The message is too long (at most \(maxMessageCharacters) characters)."))
        }
        return .success(message)
    }

    /// Whether `chat` got a message from the one `matches` describes: only then can it write to them by their address.
    private static func hasHeardFrom(_ chat: AgentPaneChat, _ matches: (ProjectOutsider) -> Bool) -> Bool {
        chat.entries.contains { $0.from.flatMap(ProjectOutsider.init).map(matches) ?? false }
    }

    /// The limits' answer to a message; nil: it may go.
    private static func refusal(_ verdict: ProjectMessageGuard.Verdict, from side: Side, to other: UUID, _ name: String, label: String) -> [String: Any]? {
        switch verdict {
        case .ok: return nil
        case .duplicate: return text("Dropped: you just sent \(label) the same message.")
        case .tooMany(let why): return error("Not sent: \(why). Wait a minute, or put it all in one message.")
        case .stopped:
            let isPair = ProjectMessageGuard.exchanges(between: side.id, and: other) >= ProjectMessageGuard.maxAcross
            return error(isPair ? "\(ProjectMessageGuard.maxAcross) messages have gone between \(side.name) and \(name) since the person last wrote in "
                         + "either, so no more until they do. Tell the person where things stand."
                         : "\(ProjectMessageGuard.maxAcrossInAll) messages have gone between \(side.name) and others since the person last wrote in it, so "
                         + "no more until they do. Tell the person where things stand.")
        }
    }

    private static let comesBack = " If it answers, that comes as a message from it: don't wait for it in this turn."

    /// `message_thread` with `project`: `text` goes to that project's coordinator, or with `thread` too to the thread of it that
    /// wrote here.
    static func messageProject(_ name: String, from sender: AgentPaneChat, _ arguments: [String: Any]) async -> [String: Any] {
        await ProjectChatStore.waitUntilLoaded()
        let own: Side, project: AereProject, message: String
        switch side(of: sender) {
        case .failure(let why): return error(why.text)
        case .success(let found): own = found
        }
        switch otherProject(named: name, profileID: own.profileID, own: own.project) {
        case .failure(let why): return error(why.text)
        case .success(let found): project = found
        }
        switch ownWords(arguments) {
        case .failure(let why): return error(why.text)
        case .success(let words): message = words
        }

        // Its chat: in a window, or asleep since Aere restarted.
        let live: AgentPaneChat?, record: ProjectChatRecord?, to: ProjectOutsider
        let asked = (arguments["thread"] as? String ?? "").trimmingCharacters(in: .whitespaces).lowercased()
        if asked.isEmpty {
            to = .coordinator(project: project.name)
            live = ProjectSpaces.coordinator(in: project.id)
            record = live == nil ? ProjectChatStore.coordinatorRecord(in: project.id) : nil
            if let record, let agent = project.coordinator, agent != record.kind {
                return error("The person changed the agent of “\(project.name)”, and it starts when they open that project. Ask them to open it once.")
            }
        } else {
            let id = asked.hasPrefix("t") ? asked : "t" + asked
            to = .thread(id, project: project.name)
            guard hasHeardFrom(sender, { $0.name == to.name }) else {
                return error("Give thread or project, not both. Another project's coordinator hands things to its own threads.")
            }
            switch target(id, in: project.id) {
            case .live(let chat): (live, record) = (chat, nil)
            case .asleep(let saved): (live, record) = (nil, saved)
            case nil: return error("Thread \(id) of “\(project.name)” isn't there any more. Leave thread out to write to its coordinator.")
            }
            // Opened again only within that project's limit on running threads.
            if live.map(ProjectCoordinator.isResolved) ?? true, ProjectSpaces.activeThreads(in: project.id).count >= ProjectSpaces.maxThreadsForCoordinator {
                return error("Thread \(id) of “\(project.name)” has ended, and that project has \(ProjectSpaces.maxThreadsForCoordinator) threads running. "
                             + "Leave thread out to write to its coordinator.")
            }
        }
        let label = to.name, start = label.prefix(1).uppercased() + label.dropFirst()

        // (Review) One that has no agent program yet gets its profile from the window it starts in, so only one that shows its own.
        func showsItsProfile(_ pane: AgentPaneController?) -> Bool { pane?.browser?.currentSpace.profileID == project.profileID }
        let owner: AgentPaneController?
        if let live {
            owner = ProjectSpaces.controller(of: live)
        } else {
            // The window that has the project's other chats, else the sender's, else any.
            let panes = AgentPaneController.all.filter { pane in
                pane.browser?.isIncognito == false && showsItsProfile(pane)
            }
            let sendersPane = ProjectSpaces.controller(of: sender)
            owner = panes.first { pane in pane.chats.contains { $0.projectSpaceID == project.id && $0.phase != .closed } }
                ?? panes.first { $0 === sendersPane } ?? panes.first
        }
        let starts = live?.startsWhenWoken ?? true
        guard !starts || showsItsProfile(owner), let owner else {
            return error("\(start) is asleep and can't start from here now. Ask the person to open that project.")
        }

        // The limits first: a message they stop wakes nothing. (A project's first coordinator has no key yet.)
        let key = live?.projectKey ?? record?.key ?? project.id
        if let refused = refusal(ProjectMessageGuard.check(from: sender, to: key, text: message, project: own.id, otherProject: project.id),
                                 from: own, to: project.id, "“\(project.name)”", label: label) { return refused }
        ProjectMessageGuard.record(from: sender, to: key, text: message, project: own.id, otherProject: project.id)

        let chat: AgentPaneChat
        var woke = false
        if let live {
            chat = live
        } else if let record {
            guard let woken = owner.reopenProjectChat(record, shows: false) else {
                ProjectMessageGuard.forgetLast(from: sender, to: key)  // (it may be sent again later)
                return error("\(start) is asleep and couldn't be reopened. Ask the person to open that project.")
            }
            woken.wokenForMessage = true  // if its agent can't start, it goes back to sleep (AgentPaneChat.start)
            chat = woken
            woke = true
        } else {
            switch await firstCoordinator(of: project.id, in: owner) {
            case .failure(let why):
                ProjectMessageGuard.forgetLast(from: sender, to: key)
                return error(why.text)
            case .success(let first): (chat, woke) = first
            }
        }
        let busy = !chat.queuedMessages.isEmpty || !(chat.phase == .ready || chat.phase == .resting)
        guard chat.deliver(message, from: own.sender.source) else {
            if woke { ProjectSpaces.controller(of: chat)?.closeChat(chat, ask: false, reselect: false) }
            ProjectMessageGuard.forgetLast(from: sender, to: key)
            switch chat.phase {
            case .failed, .closed: return error("\(start) has stopped; it can't take messages. Tell the person.")
            default: return error("\(start) has too many messages waiting. Try again later.")
            }
        }
        var shown = project.name
        if chat.isCoordinator {
            ProjectInbox.otherProjectWrote(in: project.id)
        } else {
            ProjectCoordinator.reopenIfResolved(chat)
            shown += ", " + ProjectSpaces.title(of: chat)
        }
        // The person sees it in the sender's chat ("Wrote to X: …"), and as a labelled message in the other one.
        sayWrote(message, to: chat, named: shown, in: sender)
        // (Review) An agent that can't start drops the message, and nothing says so here: the sender knows it was asleep.
        let ifNothing = " If nothing comes back, ask the person to open that project."
        let state = live == nil && record == nil ? "Sent to \(label), which is starting for the first time." + ifNothing
            : starts ? "Sent to \(label), which was asleep and is starting." + ifNothing
            : busy ? "\(start) is busy; your message waits and goes when its turn ends."
            : "Sent to \(label)."
        return text(state + comesBack)
    }

    /// (2026-12-29) The coordinator of a project nobody has written in yet, started out of sight for another agent's message, as
    /// for the person's from afar (`RemoteHostActions`). `woke` false: someone else started it meanwhile.
    private static func firstCoordinator(of id: UUID, in pane: AgentPaneController) async -> Result<(AgentPaneChat, woke: Bool), Refusal> {
        guard await pane.findAgents(within: 15) else {
            return .failure(Refusal(text: "Aere is still looking for the agents on this Mac. Try again in a minute."))
        }
        if let chat = ProjectSpaces.coordinator(in: id) { return .success((chat, false)) }
        guard let project = AereProjects.project(id), !project.isArchived, ProjectChatStore.coordinatorRecord(in: id) == nil,
              pane.browser?.currentSpace.profileID == project.profileID else {
            return .failure(Refusal(text: "That project changed while its coordinator was starting, so nothing was sent. Try again."))
        }
        let ready = pane.readyChoices
        // The person's pick for it or nothing: another agent doesn't choose for them.
        let picked = if let kind = project.coordinator { ready.first { $0.kind == kind } }
            else { AgentPaneAgentPicking.defaultChoice(ready, last: AgentPaneLastAgent.load()) }
        guard let picked else {
            let agent = project.coordinator.map { "Its agent (\(AereAgent(kind: $0).displayName))" } ?? "No agent"
            return .failure(Refusal(text: "“\(project.name)” has no coordinator chat yet, and it can't start: \(agent) "
                                    + (project.coordinator == nil ? "is" : "isn't") + " ready on this Mac. Tell the person."))
        }
        guard let place = ProjectCoordinator.workplace(for: project) else {
            return .failure(Refusal(text: "The folder of “\(project.name)” isn't there any more. Tell the person."))
        }
        guard let chat = pane.startChat(picked, workplace: place, project: AgentProjectStart(spaceID: id, isCoordinator: true), shows: false) else {
            return .failure(Refusal(text: "The coordinator of “\(project.name)” couldn't be started. Ask the person to write to it once."))
        }
        chat.wokenForMessage = true  // if its agent can't start, there is no coordinator, as before
        return .success((chat, true))
    }

    /// (2026-12-29) `message_thread` with `thread` "chat-1a2b3c4d": the answer to a chat outside projects that wrote here.
    static func answerChat(_ id: String, from sender: AgentPaneChat, in space: UUID, _ arguments: [String: Any]) async -> [String: Any] {
        let own: Side, message: String
        switch side(of: sender) {
        case .failure(let why): return error(why.text)
        case .success(let found): own = found
        }
        switch ownWords(arguments) {
        case .failure(let why): return error(why.text)
        case .success(let words): message = words
        }
        guard hasHeardFrom(sender, { if case .chat(id, _) = $0 { true } else { false } }) else {
            return error("No chat with that id wrote to you. Only the one that did can be answered.")
        }
        guard let chat = ProjectSpaces.allChats.first(where: {
            $0.projectSpaceID == nil && $0.phase != .closed && ProjectOutsider.chatID(for: $0.projectKey) == id
        }) else { return error("That chat isn't open any more. If the person needs the answer, say it here.") }
        let title = ProjectOutsider.title(ProjectSpaces.title(of: chat)), label = "the chat “\(title)”"
        if let refused = refusal(ProjectMessageGuard.check(from: sender, to: chat.projectKey, text: message, project: own.id, otherProject: chat.projectKey),
                                 from: own, to: chat.projectKey, label, label: label) { return refused }
        ProjectMessageGuard.record(from: sender, to: chat.projectKey, text: message, project: own.id, otherProject: chat.projectKey)
        let busy = !chat.queuedMessages.isEmpty || !(chat.phase == .ready || chat.phase == .resting)
        guard chat.deliver(message, from: own.sender.source) else {
            ProjectMessageGuard.forgetLast(from: sender, to: chat.projectKey)
            return error("That chat can't take messages now. If the person needs the answer, say it here.")
        }
        sayWrote(message, to: chat, named: title, in: sender)
        return text((busy ? "That chat is busy; your message waits and goes when its turn ends." : "Sent to \(label).") + comesBack)
    }

    private static func sayWrote(_ message: String, to chat: AgentPaneChat, named name: String, in sender: AgentPaneChat) {
        sender.appendCard(AgentPaneCard(kind: .asked(thread: chat.projectKey, name: name, text: AgentAttentionCaption.singleLine(message, limit: 300))))
        ProjectSpaces.changed()
    }

    /// The other project of the profile called `name` (upper and lower case alike), or why there is none, with the names. `own`: the
    /// sender's.
    static func otherProject(named name: String, profileID: UUID, own: AereProject?) -> Result<AereProject, Refusal> {
        let others = AereProjects.list(profileID: profileID).filter { $0.id != own?.id }
        func isSame(_ a: String, _ b: String) -> Bool { a.compare(b, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame }
        let bare = name.trimmingCharacters(in: CharacterSet(charactersIn: "\"“”' \n"))
        let exact = others.filter { $0.name == name || $0.name == bare }
        let found = exact.isEmpty ? others.filter { isSame($0.name, name) || isSame($0.name, bare) } : exact
        if found.count == 1 { return .success(found[0]) }
        guard found.isEmpty else {
            return .failure(Refusal(text: "\(found.count) projects are called “\(found[0].name)”. Ask the person which one, and to rename it."))
        }
        if let own, isSame(own.name, bare) { return .failure(Refusal(text: "That's your own project: give thread (t2) instead.")) }
        if let archived = AereProjects.list(profileID: profileID, archived: true).first(where: { isSame($0.name, bare) }) {
            return .failure(Refusal(text: "“\(archived.name)” is archived. The person can unarchive it; then you can write to it."))
        }
        guard !others.isEmpty else { return .failure(Refusal(text: "There is no other project to write to.")) }
        let names = others.prefix(maxListedProjects).map { "“\($0.name)”" }.joined(separator: ", ")
        let more = others.count > maxListedProjects ? " and \(others.count - maxListedProjects) more" : ""
        let what = bare.isEmpty ? "message_thread needs project, the name of one." : "No other project is called “\(AgentAttentionCaption.singleLine(bare, limit: 80))”."
        return .failure(Refusal(text: "\(what) The others: \(names)\(more)."))
    }
}
