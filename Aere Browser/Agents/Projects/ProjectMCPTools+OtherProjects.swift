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
//      message says the address, and the address works only in the chat that got such a message (`heard`);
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
    /// "thread t3 of “Aere Keyboard” (chat-1a2b3c4d)". An answer goes by the id, the start of its `projectKey`: a project can get
    /// another name, and another project the old one.
    case thread(String, project: String, id: String, mayAnswer: Bool = false)
    /// "the chat “Plan the trip” (chat-1a2b3c4d)", outside projects.
    case chat(String, title: String)

    private static let coordinatorStart = "the coordinator of “", threadStart = "thread t", chatStart = "the chat “"
    private static let answersAllowed = " (answers allowed)"

    init?(_ source: String) {
        let mayAnswer = source.hasSuffix(Self.answersAllowed)
        var rest = mayAnswer ? source.dropLast(Self.answersAllowed.count) : source[...]
        /// "…” (chat-1a2b3c4d)": the id, which `rest` then no longer has.
        func takeID() -> String? {
            guard rest.hasSuffix(")"), let id = Self.chatID(in: String(rest.dropLast().suffix(13))), rest.dropLast(14).hasSuffix("” (") else { return nil }
            rest = rest.dropLast(16)
            return id
        }
        if rest.hasPrefix(Self.coordinatorStart) {
            guard rest.hasSuffix("”") else { return nil }
            self = .coordinator(project: String(rest.dropFirst(Self.coordinatorStart.count).dropLast()), mayAnswer: mayAnswer)
        } else if rest.hasPrefix(Self.threadStart) {
            guard let id = takeID() else { return nil }
            let after = rest.dropFirst(Self.threadStart.count), number = after.prefix { $0.isASCII && $0.isNumber }
            guard !number.isEmpty, after.dropFirst(number.count).hasPrefix(" of “"), after.hasSuffix("”") else { return nil }
            self = .thread("t" + number, project: String(after.dropFirst(number.count + 5).dropLast()), id: id, mayAnswer: mayAnswer)
        } else if rest.hasPrefix(Self.chatStart), !mayAnswer {
            guard let id = takeID(), rest.count > Self.chatStart.count else { return nil }
            self = .chat(id, title: String(rest.dropFirst(Self.chatStart.count).dropLast()))
        } else {
            return nil
        }
    }

    /// The saved sender.
    var source: String {
        switch self {
        case .coordinator: name + (mayAnswer ? Self.answersAllowed : "")
        case .thread(_, _, let id, _): "\(name) (\(id))" + (mayAnswer ? Self.answersAllowed : "")
        case .chat(let id, _): "\(name) (\(id))"
        }
    }

    /// The saved sender once the message goes to its agent.
    func source(mayAnswer: Bool) -> String {
        switch self {
        case .coordinator(let project, _): Self.coordinator(project: project, mayAnswer: mayAnswer).source
        case .thread(let number, let project, let id, _): Self.thread(number, project: project, id: id, mayAnswer: mayAnswer).source
        case .chat: source
        }
    }

    /// Who it is, in words, without what its message allowed.
    var name: String {
        switch self {
        case .coordinator(let project, _): Self.coordinatorStart + project + "”"
        case .thread(let number, let project, _, _): "thread \(number) of “\(project)”"
        case .chat(_, let title): Self.chatStart + title + "”"
        }
    }

    /// What `message_thread` takes to write back to it.
    var address: String {
        switch self {
        case .coordinator(let project, _): "project “\(project)”"
        case .thread, .chat: "thread \(id ?? "")"
        }
    }

    /// "chat-1a2b3c4d". Nil: a coordinator, which its project's name reaches.
    var id: String? {
        switch self {
        case .coordinator: nil
        case .thread(_, _, let id, _), .chat(let id, _): id
        }
    }

    /// Nil: a chat outside projects.
    var project: String? {
        switch self {
        case .coordinator(let project, _), .thread(_, let project, _, _): project
        case .chat: nil
        }
    }

    var mayAnswer: Bool {
        switch self {
        case .coordinator(_, let mayAnswer), .thread(_, _, _, let mayAnswer): mayAnswer
        case .chat: false
        }
    }

    private static let isAgent = " (an agent, not the person). It works for the same person", messageFollows = " All that follows is that agent's message:"

    /// The first line of its message, as its agent gets it (`AgentPaneChat.sentText`).
    func line(allows permission: String) -> String {
        "From \(name)\(Self.isAgent), who can read both chats. That agent can't see this one: if it needs an answer, send it with Aere's "
            + "message_thread, \(address)." + (mayAnswer ? " " + permission : "")
            // (Review) Where Aere's words end, or a message could open with a sentence that reads as Aere's.
            + Self.messageFollows
    }

    /// (Review 2026-12-29) A coordinator's message as an agent tells it when it brings a chat back: with Aere's line, which says who wrote.
    /// Only coordinators write to chats outside projects, the ones that come back this way.
    static func told(_ text: String) -> (from: ProjectOutsider, text: String)? {
        guard text.hasPrefix("From " + coordinatorStart), let names = text.range(of: "”" + isAgent),
              let line = text.range(of: messageFollows, range: names.upperBound..<text.endIndex) else { return nil }
        let name = text[..<names.lowerBound].dropFirst(5 + coordinatorStart.count)
        return (.coordinator(project: String(name)), String(text[line.upperBound...].drop(while: \.isWhitespace)))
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
    /// (Play-test 2026-12-29) The same in a thread's role, as a coordinator's role has it. OpenCode shows no MCP tool until it searches
    /// for one: asked for "my Website project", it looked for a folder of that name in the home folder and for a session of its own.
    /// It has to be told not to: with the words of `outsideLine`, which only say what is so, it searched the disk all the same.
    static let otherProjectsRole = "The person's projects are in Aere: to ask another one, call message_thread with project, its "
        + "name (load the tool first if it is deferred). Don't look for its folder or among your own sessions."
    /// And to a chat outside projects. It forbids nothing: there "my Garden project" can just as well be a folder.
    static let outsideLine = "The person's Aere projects have agents you can ask: message_thread with project, its name (load the "
        + "tool first if it is deferred). No search of folders or of your own sessions finds them."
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

    /// What the server's instructions say of it to such a chat, only where it is offered.
    static func outsideRole(for id: AgentSessionID?) -> String? {
        guard let id, !ProjectMemoryTidy.isTidy(id), let chat = ProjectSpaces.chat(withSession: id), reachesProjects(chat) else { return nil }
        return outsideLine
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
        return .success(Side(id: space, project: own, profileID: own.profileID, sender: .thread(id, project: own.name, id: ProjectOutsider.chatID(for: chat.projectKey))))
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

    /// Who wrote to `chat` from the address `id`: only then can it write there.
    private static func heard(_ id: String, in chat: AgentPaneChat) -> ProjectOutsider? {
        chat.entries.lazy.reversed().compactMap { $0.from.flatMap(ProjectOutsider.init) }.first { $0.id == id }
    }

    /// The limits' answer to a message; nil: it may go.
    private static func refusal(_ verdict: ProjectMessageGuard.Verdict, from side: Side, to other: UUID, _ name: String, label: String) -> [String: Any]? {
        switch verdict {
        case .ok: return nil
        case .duplicate: return text("Dropped: you just sent \(label) the same message.")
        case .tooMany(let why): return error("Not sent: \(why). Wait a minute, or put it all in one message.")
        case .tripped(let reason): return error(reason.messageRefusal)
        case .stopped:
            let isPair = ProjectMessageGuard.exchanges(between: side.id, and: other) >= ProjectMessageGuard.maxAcross
            return error(isPair ? "\(ProjectMessageGuard.maxAcross) messages have gone between \(side.name) and \(name) since the person last wrote in "
                         + "either, so no more until they do. Tell the person where things stand."
                         : "\(ProjectMessageGuard.maxAcrossInAll) messages have gone between \(side.name) and others since the person last wrote in it, so "
                         + "no more until they do. Tell the person where things stand.")
        }
    }

    private static let comesBack = " If it answers, that comes as a message from it."

    /// `message_thread` with `project`: `text` goes to that project's coordinator.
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
        guard (arguments["thread"] as? String ?? "").allSatisfy(\.isWhitespace) else {
            return error("Give thread or project, not both. Another project's coordinator hands things to its own threads.")
        }
        // (Review) A message in the new chat would make the old one's delete final, and end the person's Undo.
        guard !ProjectDeletion.isReplacingCoordinator(in: project.id) else { return error(isReplacing(project)) }
        // Its chat: in a window, or asleep since Aere restarted.
        let live = ProjectSpaces.coordinator(in: project.id)
        let record = live == nil ? ProjectChatStore.coordinatorRecord(in: project.id) : nil
        if let record, let agent = project.coordinator, agent != record.kind {
            return error("The person changed the agent of “\(project.name)”, and it starts when they open that project. Ask them to open it once.")
        }
        return await write(message, to: .coordinator(project: project.name), live.map(Target.live) ?? record.map(Target.asleep), in: project, from: sender, own)
    }

    private static func isReplacing(_ project: AereProject) -> String {
        "The person is just starting a new coordinator chat in “\(project.name)”. Try again in a minute."
    }

    /// `text` goes to `to`'s chat in `project`, which is woken, or started when it is the project's first coordinator (`target` nil).
    private static func write(_ message: String, to: ProjectOutsider, _ target: Target?, in project: AereProject, from sender: AgentPaneChat,
                              _ own: Side) async -> [String: Any] {
        let label = to.name, start = label.prefix(1).uppercased() + label.dropFirst()
        let live: AgentPaneChat? = if case .live(let chat)? = target { chat } else { nil }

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
        let key = target?.key ?? project.id
        if let refused = refusal(ProjectMessageGuard.check(from: sender, to: key, text: message, project: own.id, otherProject: project.id),
                                 from: own, to: project.id, "“\(project.name)”", label: label) { return refused }
        ProjectMessageGuard.record(from: sender, to: key, text: message, project: own.id, otherProject: project.id)

        let chat: AgentPaneChat
        var woke = false
        switch target {
        case .live(let there): chat = there
        case .asleep(let record):
            guard let woken = owner.reopenProjectChat(record, shows: false) else {
                ProjectMessageGuard.forgetLast(from: sender, to: key)  // (it may be sent again later)
                return error("\(start) is asleep and couldn't be reopened. Ask the person to open that project.")
            }
            woken.wokenForMessage = true  // if its agent can't start, it goes back to sleep (AgentPaneChat.start)
            chat = woken
            woke = true
        case nil:
            switch await firstCoordinator(of: project.id, in: owner, for: sender) {
            case .failure(let why):
                ProjectMessageGuard.forgetLast(from: sender, to: key)
                return error(why.text)
            case .success(let first): (chat, woke) = first
            }
            ProjectMessageGuard.move(from: sender, to: key, now: chat.projectKey)
        }
        let isStarting = !woke && chat.phase == .starting
        let busy = !chat.queuedMessages.isEmpty || !(chat.phase == .ready || chat.phase == .resting)
        guard chat.deliver(message, from: own.sender.source) else {
            if woke { ProjectSpaces.controller(of: chat)?.closeChat(chat, ask: false, reselect: false) }
            ProjectMessageGuard.forgetLast(from: sender, to: chat.projectKey)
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
        sayIfItCantStart(chat, named: start, in: sender)
        let state = target == nil ? "Sent to \(label), which is starting for the first time."
            : isStarting ? "Sent to \(label), which is still starting."
            : starts ? "Sent to \(label), which was asleep and is starting."
            : busy ? "\(start) is busy; your message waits and goes when its turn ends."
            : "Sent to \(label)."
        return text(state + comesBack)
    }

    /// (2026-12-29) The coordinator of a project nobody has written in yet, started out of sight for another agent's message, as
    /// for the person's from afar (`RemoteHostActions`). `woke` false: someone else started it meanwhile.
    private static func firstCoordinator(of id: UUID, in pane: AgentPaneController, for sender: AgentPaneChat) async
        -> Result<(AgentPaneChat, woke: Bool), Refusal> {
        guard await pane.findAgents(within: 15) else {
            return .failure(Refusal(text: "Aere is still looking for the agents on this Mac. Try again in a minute."))
        }
        // (Review) A quarter of a minute can have gone by: the sender may have been stopped or closed, or either project archived.
        guard !Task.isCancelled, sender.phase != .closed else { return .failure(Refusal(text: "This chat was stopped, so nothing was sent.")) }
        if case .failure(let why) = side(of: sender) { return .failure(why) }
        guard let project = AereProjects.project(id), !project.isArchived, pane.browser?.currentSpace.profileID == project.profileID else {
            return .failure(Refusal(text: "That project changed while its coordinator was starting, so nothing was sent. Try again."))
        }
        guard !ProjectDeletion.isReplacingCoordinator(in: id) else { return .failure(Refusal(text: isReplacing(project))) }
        if let chat = ProjectSpaces.coordinator(in: id) { return .success((chat, false)) }
        guard ProjectChatStore.coordinatorRecord(in: id) == nil else {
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
        chat.isBegunElsewhere = true
        chat.wokenForMessage = true  // if its agent can't start, there is no coordinator, as before
        return .success((chat, true))
    }

    /// (2026-12-29) `message_thread` with `thread` "chat-1a2b3c4d": the answer to a thread of another project, or a chat outside
    /// projects, that wrote here.
    static func answerChat(_ id: String, from sender: AgentPaneChat, in space: UUID, _ arguments: [String: Any]) async -> [String: Any] {
        await ProjectChatStore.waitUntilLoaded()
        let own: Side, message: String
        switch side(of: sender) {
        case .failure(let why): return error(why.text)
        case .success(let found): own = found
        }
        switch ownWords(arguments) {
        case .failure(let why): return error(why.text)
        case .success(let words): message = words
        }
        guard let wrote = heard(id, in: sender) else {
            return error("No chat with that id wrote to you. Only the one that did can be answered.")
        }
        if case .thread(let number, let name, _, _) = wrote {
            // By its id: its project can have another name by now.
            func isIt(_ key: UUID) -> Bool { ProjectOutsider.chatID(for: key) == id }
            for project in AereProjects.list(profileID: own.profileID) where project.id != space {
                let target: Target
                if let live = ProjectSpaces.threads(in: project.id).first(where: { isIt($0.projectKey) }) {
                    target = .live(live)
                } else if let record = ProjectDeletion.shownRecords(in: project.id).first(where: { $0.role == .thread && isIt($0.key) }),
                          !ProjectSpaces.allChats.contains(where: { $0.projectKey == record.key }) {
                    target = .asleep(record)
                } else { continue }
                return await write(message, to: .thread(number, project: project.name, id: id), target, in: project, from: sender, own)
            }
            if let archived = AereProjects.list(profileID: own.profileID, archived: true).first(where: { project in
                ProjectChatStore.records(in: project.id).contains { isIt($0.key) } || ProjectSpaces.threads(in: project.id).contains { isIt($0.projectKey) }
            }) { return error("“\(archived.name)” is archived, so nothing was sent. The person can unarchive it; then you can write to it.") }
            return error("Thread \(number) of “\(name)” isn't there any more. You can write to that project's coordinator instead.")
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
        sayIfItCantStart(chat, named: "The chat “\(title)”", in: sender)
        return text((busy ? "That chat is busy; your message waits and goes when its turn ends." : "Sent to \(label).") + comesBack)
    }

    private static func sayWrote(_ message: String, to chat: AgentPaneChat, named name: String, in sender: AgentPaneChat) {
        sender.appendCard(AgentPaneCard(kind: .asked(thread: chat.projectKey, name: name, text: AgentAttentionCaption.singleLine(message, limit: 300))))
        ProjectSpaces.changed()
    }

    /// An agent that can't start drops the message. (2026-12-29) The person reads that in the sender's chat when it happens. Told beforehand
    /// "if nothing comes back, ask the person to open that project", a thread that only waited called itself stuck. A quiet line: as a
    /// problem, it would count as the sender's own turn having failed.
    private static func sayIfItCantStart(_ chat: AgentPaneChat, named name: String, in sender: AgentPaneChat) {
        guard chat.phase == .idle || chat.phase == .starting else { return }
        chat.whenItCantStart.append { [weak sender, key = chat.projectKey] in
            guard let sender, sender.phase != .closed else { return }
            ProjectMessageGuard.forgetLast(from: sender, to: key)
            let line = "\(name) couldn't start, so the message to it wasn't sent."
            // (Several messages waited for it: once is enough.)
            if case .notice(line, _)? = sender.entries.last?.kind { return }
            sender.appendAereNotice(line)
            sender.stillUnseen()
            ProjectSpaces.changed()
        }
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
