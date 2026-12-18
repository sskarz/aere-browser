//
//  ProjectForwards.swift
//  Aere Browser
//
//  (2026-12-17, forwarded messages, like Claude Projects) When the coordinator starts a thread or follows up, it can
//  forward the person's own message to it (`start_thread` / `message_thread` `pass_on`). Aere copies the message word for
//  word, with the files the person sent with it: the coordinator only names it, so it can't change a word. The thread
//  shows the person's bubble with "Forwarded by the coordinator" under it, and the coordinator's brief goes to the
//  thread's agent in the same prompt without being shown (`AgentPaneChat.forwardedNote`). Sanskar's call: the person sees
//  their own words, not the coordinator's retelling.
//
//  A forwarded message with no note from the coordinator counts as the person writing in that thread (saved "allowed
//  without asking" rules, "Always allow in this project"); with a note it doesn't, since the person never sees the note.
//  So that it can't be replayed, only this is forwarded:
//    - the person's latest message in the coordinator chat, when nothing came after it there (the message that started
//      the coordinator's turn), written since Aere started (`AgentPaneChat.personWroteAt`);
//    - at most once to each thread;
//    - only when it is newer than what the person last wrote in that thread themselves.
//
//  The same message forwarded to several threads says so under each bubble ("also in t5, t6").
//

import Foundation

@MainActor
enum ProjectForwards {
    /// Message key → the threads (`projectKey`) it was forwarded to, in order. While Aere runs: a message from before
    /// a restart can't be forwarded (`latest`).
    private static var sent: [String: [UUID]] = [:]

    /// One message of the person's in a coordinator chat.
    static func key(_ coordinator: AgentPaneChat, entry: Int) -> String { "\(coordinator.projectKey.uuidString)|\(entry)" }

    /// The person's latest message in `coordinator`, when it is the newest message there and they wrote it since Aere
    /// started; nil otherwise.
    static func latest(in coordinator: AgentPaneChat) -> AgentPaneEntry? {
        // (Review) Exactly the message `personWroteAt` dates, and only while nothing came after it (an Inkwell
        // `/context` Aere sent for them, an Aere note).
        guard coordinator.isCoordinator, coordinator.personWroteAt != nil, let wrote = coordinator.personWroteEntry,
              let last = coordinator.entries.last(where: { if case .user = $0.kind { true } else { false } }),
              last.id == wrote, last.from == nil else { return nil }
        return last
    }

    /// Why the person's latest message can't go to `thread` (nil: it can). `thread` nil: a thread about to start.
    static func refusal(from coordinator: AgentPaneChat, to thread: AgentPaneChat?) -> String? {
        refusal(from: coordinator, toKey: thread?.projectKey, label: thread.flatMap(ProjectSpaces.threadID(of:)),
                personWroteThere: thread?.personWroteAt)
    }

    /// The same for a thread known by its key (one asleep since a restart: the person hasn't written in it since).
    static func refusal(from coordinator: AgentPaneChat, toKey thread: UUID?, label: String?, personWroteThere: Date?) -> String? {
        guard let entry = latest(in: coordinator), let wrote = coordinator.personWroteAt else {
            return "The person hasn't written since your last turn (or wrote before Aere restarted), so there's no message of "
                + "theirs to forward. Use pass_on \"none\" and put what the thread needs in your text."
        }
        guard let thread else { return nil }
        let label = label ?? "That thread"
        if sent[key(coordinator, entry: entry.id)]?.contains(thread) == true {
            return "\(label) already has the person's latest message. Use pass_on \"none\" to send it a note."
        }
        if let theirs = personWroteThere, theirs >= wrote {
            return "The person wrote in \(label) after that message, so it isn't forwarded. Use pass_on \"none\" to send a note."
        }
        return nil
    }

    /// The person's latest message as it goes to a thread (call `refusal` first): its words, its files, `note`.
    static func forward(from coordinator: AgentPaneChat, note: String) -> (text: String, forward: AgentPaneForward)? {
        guard let entry = latest(in: coordinator), case .user(let text, _) = entry.kind else { return nil }
        let note = note.trimmingCharacters(in: .whitespacesAndNewlines)
        return (text, AgentPaneForward(note: note.isEmpty ? nil : note, files: entry.attachments, key: key(coordinator, entry: entry.id),
                                       typed: entry.typed))
    }

    /// `key` went to `thread`: every thread with it says where else it went.
    static func record(_ key: String, thread: UUID) {
        if sent[key]?.contains(thread) != true { sent[key, default: []].append(thread) }
        refresh(key)
    }

    /// Takes back a forward that didn't go (the thread couldn't take it).
    static func forget(_ key: String, thread: UUID) {
        sent[key]?.removeAll { $0 == thread }
        refresh(key)
    }

    /// Sets "also in …" under each thread's copy of `key`.
    static func refresh(_ key: String) {
        let threads = (sent[key] ?? []).compactMap { thread in ProjectSpaces.allChats.first { $0.projectKey == thread } }
        let labels = threads.map { ProjectSpaces.threadID(of: $0) }
        for (index, thread) in threads.enumerated() {
            let others = labels.enumerated().compactMap { other, label in other == index ? nil : label }
            for entry in thread.entries where entry.forwardKey == key { thread.setAlsoIn(others, forEntry: entry.id) }
        }
    }

    /// The threads `key` went to (tests).
    static func threads(_ key: String) -> [UUID] { sent[key] ?? [] }

    static func resetForTests() { sent = [:] }
}
