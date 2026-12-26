//
//  AwaySummaries.swift
//  Aere Browser
//
//  (2026-12-22) Makes a project's "While you were away" line (`AwaySummary`): which threads it is about, how each one
//  stands, and Apple's on-device model's phrase for what it worked on.
//
//  The phrases are made ahead, one small request per thread, while the person is still away (from `prepareAfter`): as a
//  thread's turn starts and ends, and once for the threads at work. So the card is whole when it appears and never changes under the
//  person's eyes. A phrase that isn't ready, was refused (AI or its switch off, no model, low battery) or doesn't pass
//  `AwayPhrase.accept` leaves the thread's title in its place. Through `AIService` like every AI feature; the threads'
//  words are data blocks, never instructions, and nothing is kept but the phrase on the card.
//

import AereAgentKit
import Foundation
import FoundationModels

/// The model's whole answer.
@Generable
nonisolated struct AwayPhraseAnswer {
    @Guide(description: "What the work is, in 3 to 10 plain words. The first word is a verb ending in -ing. No file names, no code.")
    var phrase: String
}

extension AITask {
    static let awayPhrase = AITask(id: "awayPhrase",
        instructions: "You are a helpful assistant inside a web browser, running on the user's Mac. An AI agent worked on "
            + "something for the user. Say what it worked on in one short, plain English phrase that starts with a verb "
            + "ending in -ing, such as \"planning a weekend trip\". Say only what the work is: not how it went, not whether "
            + "it is done, no file names, no code.",
        permissiveGuardrails: true, maxResponseTokens: 40)
}

@MainActor
enum AwaySummaries {
    /// Something a thread did while the person was away.
    struct News: Equatable {
        enum Event { case started, reported, ended, failed, artifact }
        var thread: UUID
        var event: Event
    }

    /// Away this long: the first phrases are made (a little before `ProjectInbox.minAway`, so they are ready by then;
    /// a quick look at another app asks the model nothing).
    static var prepareAfter: TimeInterval = 45
    /// How long a phrase may take, waiting its turn included.
    static var timeout: TimeInterval = 30
    /// Requests waiting or running at once; past it a thread keeps its title.
    static let maxPending = 12

    private struct Work {
        var input: AwayPhraseInput
        var task: Task<Void, Never>
    }
    private static var phrases: [UUID: (input: AwayPhraseInput, phrase: String)] = [:]
    private static var pending: [UUID: Work] = [:]
    /// Threads to ask about once the person has been away long enough, with what they said by then.
    private static var waiting: [UUID: AwayPhraseInput] = [:]
    private static var isDue = false
    private static var timer: Task<Void, Never>?

    /// Phrases being made (tests).
    static var pendingCount: Int { pending.count }

    /// The person left at `date`: phrases are made from `prepareAfter` on.
    static func wentAway(at date: Date) {
        reset()
        guard isOn else { return }
        let wait = max(0, prepareAfter - Date().timeIntervalSince(date))
        timer = Task {
            try? await Task.sleep(for: .seconds(wait))
            if !Task.isCancelled { prepareAll() }
        }
    }

    /// Away long enough: the threads that had news by now, and those at work or waiting for the person.
    private static func prepareAll() {
        isDue = true
        // At work: with their words as they are now, not as they were at their last news.
        for project in Set(ProjectSpaces.allChats.compactMap(\.projectSpaceID)) {
            for thread in ProjectSpaces.threads(in: project) where isUnderWay(thread) {
                waiting[thread.projectKey] = nil
                prepare(thread)
            }
        }
        for (key, input) in waiting { ask(about: key, input) }
        waiting = [:]
    }

    /// Forgets every phrase and stops those being made.
    static func reset() {
        timer?.cancel()
        timer = nil
        isDue = false
        waiting = [:]
        pending.values.forEach { $0.task.cancel() }
        pending = [:]
        phrases = [:]
    }

    // MARK: The phrases

    /// AI and its switch are on (off: nothing is read, kept or timed).
    private static var isOn: Bool { AereSettings.shared.aiFeatureEnabled(.awaySummary) }

    /// Has the model say what `thread` works on (once the person is away long enough). `words`: what it said last.
    static func prepare(_ thread: AgentPaneChat, words: String? = nil) {
        guard isOn, let input = input(for: thread, words: words) else { return }
        // Its words as they are now: a thread that is done can be closed by then.
        if isDue { ask(about: thread.projectKey, input) } else { waiting[thread.projectKey] = input }
    }

    /// One request, unless the model read the same words before.
    private static func ask(about key: UUID, _ input: AwayPhraseInput) {
        // It has something else to do now: whatever becomes of this request, the older phrase is not about it.
        if let kept = phrases[key]?.input, !kept.asksTheSame(as: input) { phrases[key] = nil }
        let service = AereAppController.shared.aiService
        guard service.refusal(for: .awaySummary, isIncognito: false) == nil else { return }
        guard phrases[key]?.input != input, pending[key]?.input != input else { return }
        guard pending[key] != nil || pending.count < maxPending else { return }
        pending[key]?.task.cancel()
        let request = Self.request(for: input)
        pending[key] = Work(input: input, task: Task {
            let answer = try? await service.generate(request, as: AwayPhraseAnswer.self)
            // Cancelled: another request for this thread, or none, took its place.
            guard !Task.isCancelled, pending[key]?.input == input else { return }
            pending[key] = nil
            if let phrase = answer.flatMap({ AwayPhrase.accept($0.phrase, for: input) }) { phrases[key] = (input, phrase) }
        })
    }

    /// The one request for a thread's phrase (also what a check against the real model sends).
    static func request(for input: AwayPhraseInput) -> AIRequest {
        AIRequest(feature: .awaySummary, task: .awayPhrase,
                  prompt: AIPrompt("In 3 to 10 words, starting with a verb ending in -ing: what did the agent work on? "
                                   + "If there is a latest request, that is the work.",
                                   untrusted: input.blocks.map { AIUntrustedBlock(label: $0.label, text: $0.text) }),
                  priority: .automatic, deadline: Date().addingTimeInterval(timeout))
    }

    static func input(for thread: AgentPaneChat, words: String? = nil) -> AwayPhraseInput? {
        AwayPhraseInput(title: name(of: thread), asks: asks(of: thread), lastWords: words ?? ProjectInbox.lastWords(of: thread))
    }

    /// What the thread was asked, oldest first: the person's and the coordinator's messages, not Aere's own. Those it hasn't
    /// got yet (its agent is still starting) count too.
    private static func asks(of thread: AgentPaneChat) -> [String] {
        // Forwarded to several threads, the coordinator's note says which part is this one's.
        func ask(_ text: String, _ note: String?) -> String { note.map { "\($0) \(text)" } ?? text }
        let read = thread.entries.compactMap { entry -> String? in
            guard case .user(let text, _) = entry.kind, entry.from != AgentPaneChat.aereNoteSource else { return nil }
            return ask(text, entry.note)
        }
        return read + thread.queuedMessages.filter { $0.from != AgentPaneChat.aereNoteSource }.map { ask($0.text, $0.forward?.note) }
    }

    /// Its title; until it has one (its first turn runs), what it was asked.
    private static func name(of thread: AgentPaneChat) -> String {
        if let title = thread.title, !title.isEmpty { return title }
        return asks(of: thread).first ?? ProjectSpaces.title(of: thread)
    }

    // MARK: The line

    /// The line for `project`, or nil when none of the threads in `news` is there any more. Threads at work or waiting for
    /// the person are in it too, whether or not they had news.
    static func summary(of project: UUID, news: [News], away: String) -> AwaySummary? {
        let live = ProjectSpaces.threads(in: project)
        var seen: Set<UUID> = []
        let withNews = news.reversed().map(\.thread).filter { seen.insert($0).inserted }
        var parts = withNews.compactMap { key in part(key, in: project, live: live, news: news) }
        guard !parts.isEmpty else { return nil }
        for thread in live where !seen.contains(thread.projectKey) && isUnderWay(thread) {
            if let part = part(thread.projectKey, in: project, live: live, news: news) { parts.append(part) }
        }
        return AwaySummary(parts: parts, away: away)
    }

    private static func isUnderWay(_ thread: AgentPaneChat) -> Bool {
        [.waiting, .working].contains(state(ProjectSpaces.status(of: thread).kind, isResolved: false, last: nil))
    }

    /// How a thread stands, as the threads panel shows it (`kind`; nil: its chat isn't open), then by what it did last.
    static func state(_ kind: AgentPaneChatStatus.Kind?, isResolved: Bool, last: News.Event?) -> AwaySummary.State {
        switch kind {
        case .needsYou: return .waiting
        case .working, .starting, .waiting: return .working
        case .failed: return .failed
        case .ready, .resting, .ended, nil: break
        }
        if isResolved { return .finished }
        return switch last {
        case .failed: .failed
        case .reported: .reported
        case .started, .ended, .artifact, nil: .paused
        }
    }

    private static func part(_ key: UUID, in project: UUID, live: [AgentPaneChat], news: [News]) -> AwaySummary.Part? {
        // Being deleted: Undo may bring it back, the line needn't name it.
        guard !ProjectDeletion.isHidden(thread: key) else { return nil }
        let chat = live.first { $0.projectKey == key }
        // Resolved, its chat can be gone: what is saved of it names it.
        let record = ProjectChatStore.record(key)
        guard chat != nil || record?.projectID == project else { return nil }
        let title = chat.map(name(of:)) ?? record?.title ?? ""
        // It reported before the person left, and made something after it.
        let earlier: News.Event? = chat?.reportedThisTurn == true ? .reported : nil
        let last = news.last { $0.thread == key && $0.event != .artifact }?.event ?? earlier
        let state = Self.state(chat.map { ProjectSpaces.status(of: $0).kind }, isResolved: record?.resolved == true, last: last)
        // A phrase about something asked before the newest message isn't about this work.
        let phrase = phrases[key].flatMap { kept in
            chat.flatMap { input(for: $0) }.map { $0.asksTheSame(as: kept.input) } ?? true ? kept.phrase : nil
        }
        let number = chat?.projectThreadNumber ?? record?.number
        let shown = AwayPhraseInput.clean(title, limit: 60)
        return AwaySummary.Part(thread: key, label: number.map { "t\($0)" } ?? "", title: shown.isEmpty ? "A thread" : shown,
                                phrase: phrase, state: state)
    }
}
