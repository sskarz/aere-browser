//
//  ProjectMCPTools+OtherProjects.swift
//  Aere Browser
//
//  (2026-12-24, Sanskar: coordinators talk to each other, as in Claude Projects, "without adding overhead to the
//  tooling") A coordinator writes to another project's coordinator with the tool it already has: `message_thread` with
//  `project` (the other project's name) instead of `thread`. No tool of its own, and no list of projects in a prompt: a
//  name Aere doesn't know is answered with the names.
//
//  Rules:
//    - only coordinators, and only to a coordinator: another project's threads are its own business, and nothing of the
//      other project can be read;
//    - only projects of the same profile, on this Mac, that aren't archived;
//    - the message arrives as "From the coordinator of “X” (an agent, not the person)". It never counts as the person's
//      OK or their own words, and the person's messages aren't forwarded across projects;
//    - at most `ProjectMessageGuard.maxExchanges` messages between two projects, both ways together, until the person
//      writes in one of them;
//    - a project nobody has written in has no coordinator yet, and another agent doesn't start one;
//    - one that is asleep starts only in a window that shows its own profile: a chat browses with the profile its window
//      shows when it starts.
//

import AereAgentKit
import Foundation

extension ProjectMCPTools {
    /// What `message_thread` tells a coordinator about `project` (threads aren't told: they can't).
    static let otherProjects = "Or `project` (another Aere project's name) instead of `thread`: its coordinator gets `text` and "
        + "can answer; a wrong name lists them. "
    static let maxListedProjects = 40

    /// `message_thread` with `project`: `text` goes to that project's coordinator.
    static func messageProject(_ name: String, from sender: AgentPaneChat, in space: UUID, _ arguments: [String: Any]) async -> [String: Any] {
        guard sender.isCoordinator else {
            return error("Only the coordinator writes to another project. Ask it with ask_coordinator.")
        }
        guard (arguments["thread"] as? String ?? "").trimmingCharacters(in: .whitespaces).isEmpty else {
            return error("Give thread or project, not both. Another project's coordinator hands things to its own threads.")
        }
        switch passOn(arguments) {
        case .failure(let why): return error(why.text)
        case .success(let asked):
            guard asked != true else {
                return error("The person's messages aren't forwarded to other projects. Say what you need in text, without pass_on.")
            }
        }
        await ProjectChatStore.waitUntilLoaded()
        guard let own = AereProjects.project(space) else { return error("The project isn't there any more.") }
        guard !own.isArchived else { return error("Your project is archived, so it doesn't write to others. Tell the person.") }
        let target: AereProject
        switch otherProject(named: name, from: own) {
        case .failure(let why): return error(why.text)
        case .success(let found): target = found
        }
        let message = (arguments["text"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !message.isEmpty else { return error("message_thread needs text.") }
        guard message.count <= maxMessageCharacters else { return error("The message is too long (at most \(maxMessageCharacters) characters).") }

        // Its coordinator: in a window, or asleep since Aere restarted.
        let label = "the coordinator of “\(target.name)”", start = "The coordinator of “\(target.name)”"
        let live = ProjectInbox.liveCoordinator(in: target.id)
        let record = ProjectSpaces.coordinator(in: target.id) == nil ? ProjectChatStore.coordinatorRecord(in: target.id) : nil
        guard let key = live?.projectKey ?? record?.key else {
            return error("“\(target.name)” has no coordinator chat yet: the person hasn't written there. Ask them to write to it once.")
        }
        if let record, let agent = target.coordinator, agent != record.kind {
            return error("The person changed the agent of “\(target.name)”, and it starts when they open that project. Ask them to open it once.")
        }
        // (Review) One that has no agent program yet gets its profile from the window it starts in, so only one that shows its own.
        func showsItsProfile(_ pane: AgentPaneController?) -> Bool { pane?.browser?.currentSpace.profileID == target.profileID }
        let owner: AgentPaneController?
        if let live {
            owner = ProjectSpaces.controller(of: live)
        } else {
            // The window that has the project's other chats, else the sender's, else any.
            let panes = AgentPaneController.all.filter { pane in
                pane.browser?.isIncognito == false && showsItsProfile(pane) && pane.chats.count < AgentPaneController.maxChats
            }
            let sendersPane = ProjectSpaces.controller(of: sender)
            owner = panes.first { pane in pane.chats.contains { $0.projectSpaceID == target.id && $0.phase != .closed } }
                ?? panes.first { $0 === sendersPane } ?? panes.first
        }
        let starts = live?.startsWhenWoken ?? true
        guard !starts || showsItsProfile(owner) else {
            return error("\(start) is asleep and can't start from here now. Ask the person to open that project.")
        }

        // The limits first: a message they stop wakes nothing.
        switch ProjectMessageGuard.check(from: sender, to: key, text: message, project: space, otherProject: target.id) {
        case .duplicate: return text("Dropped: you just sent \(label) the same message.")
        case .stopped:
            return error("\(ProjectMessageGuard.maxExchanges) messages have gone between “\(own.name)” and “\(target.name)” since the person "
                         + "last wrote in either, so no more until they do. Tell the person where things stand.")
        case .tooMany(let why): return error("Not sent: \(why). Wait a minute, or put it all in one message.")
        case .ok: break
        }
        ProjectMessageGuard.record(from: sender, to: key, text: message, project: space, otherProject: target.id)

        let chat: AgentPaneChat
        var woke = false
        if let live {
            chat = live
        } else {
            guard let record, let woken = owner?.reopenProjectChat(record, shows: false) else {
                ProjectMessageGuard.forgetLast(from: sender, to: key)  // (it may be sent again later)
                return error("\(start) is asleep and couldn't be reopened. Ask the person to open that project.")
            }
            woken.wokenForMessage = true  // if its agent can't start, it goes back to sleep (AgentPaneChat.start)
            chat = woken
            woke = true
        }
        let busy = !chat.queuedMessages.isEmpty || !(chat.phase == .ready || chat.phase == .resting)
        guard chat.deliver(message, from: AgentPaneChat.otherCoordinatorSource(own.name)) else {
            if woke { ProjectSpaces.controller(of: chat)?.closeChat(chat, ask: false, reselect: false) }
            ProjectMessageGuard.forgetLast(from: sender, to: key)
            switch chat.phase {
            case .failed, .closed: return error("\(start) has stopped; it can't take messages. Tell the person.")
            default: return error("\(start) has too many messages waiting. Try again later.")
            }
        }
        ProjectInbox.otherProjectWrote(in: target.id)
        // The person sees it in the sender's chat ("Wrote to X: …"), and as a labelled message in the other project's.
        sender.appendCard(AgentPaneCard(kind: .asked(thread: key, name: target.name, text: AgentAttentionCaption.singleLine(message, limit: 300))))
        ProjectSpaces.changed()
        // (Review) An agent that can't start drops the message, and nothing says so here: the coordinator knows it was asleep.
        let state = starts ? "Sent to \(label), which was asleep and is starting. If nothing comes back, ask the person to open that project."
            : busy ? "\(start) is busy; your message waits and goes when its turn ends."
            : "Sent to \(label)."
        return text(state + " If it answers, that comes as a message from it: don't wait for it in this turn.")
    }

    /// The other project of `own`'s profile called `name` (upper and lower case alike), or why there is none, with the names.
    static func otherProject(named name: String, from own: AereProject) -> Result<AereProject, Refusal> {
        let others = AereProjects.list(profileID: own.profileID).filter { $0.id != own.id }
        func isSame(_ a: String, _ b: String) -> Bool { a.compare(b, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame }
        let bare = name.trimmingCharacters(in: CharacterSet(charactersIn: "\"“”' "))
        let exact = others.filter { $0.name == name || $0.name == bare }
        let found = exact.isEmpty ? others.filter { isSame($0.name, name) || isSame($0.name, bare) } : exact
        if found.count == 1 { return .success(found[0]) }
        guard found.isEmpty else {
            return .failure(Refusal(text: "\(found.count) projects are called “\(found[0].name)”. Ask the person which one, and to rename it."))
        }
        if isSame(own.name, bare) { return .failure(Refusal(text: "That's your own project: give thread (t2) instead.")) }
        if let archived = AereProjects.list(profileID: own.profileID, archived: true).first(where: { isSame($0.name, bare) }) {
            return .failure(Refusal(text: "“\(archived.name)” is archived. The person can unarchive it; then you can write to it."))
        }
        guard !others.isEmpty else { return .failure(Refusal(text: "There is no other project to write to.")) }
        let names = others.prefix(maxListedProjects).map { "“\($0.name)”" }.joined(separator: ", ")
        let more = others.count > maxListedProjects ? " and \(others.count - maxListedProjects) more" : ""
        return .failure(Refusal(text: "No other project is called “\(AgentAttentionCaption.singleLine(bare, limit: 80))”. The others: \(names)\(more)."))
    }
}
