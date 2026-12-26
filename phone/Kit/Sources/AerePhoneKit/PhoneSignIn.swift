//
//  PhoneSignIn.swift
//  AerePhoneKit
//
//  (iPhone, 2026-12-26) An agent on a Mac has to be signed in again, and its person does that here (docs/features/agent-sign-in-from-iphone.md).
//  That Mac does the signing in; this side says what the person pressed and shows how far it is. What is written to such an agent waits here
//  and goes out by itself once it is signed in.
//

import AereAgentKit
import Foundation

/// One sign-in, from the press on Sign in until it is done or given up.
public struct PhoneSignIn: Equatable, Sendable {
    public internal(set) var run: UUID
    public internal(set) var step: RemoteSignIn.Step
    /// The account that was picked, where the agent has several.
    public internal(set) var account: String?

    public var page: RemoteSignIn.Page? { if case .page(let page) = step { page } else { nil } }
    /// It is that Mac's turn.
    public var isBusy: Bool { step == .starting || step == .checking }
}

extension PhoneLink {
    /// Agents can be signed in from here.
    public var signsIn: Bool { offers != nil }

    /// The agents of that Mac that are signed out, or soon will be, and those that are being signed in.
    public var signInOffers: [RemoteSignInOffer] { isFresh ? offers ?? [] : [] }

    /// Of `agent` (`RemoteAgent.kind`). Nil: it is signed in, or has to be signed in on that Mac.
    public func signInOffer(_ agent: String) -> RemoteSignInOffer? { signInOffers.first { $0.agent == agent } }

    /// It was signed in a moment ago, and says so.
    func saysDone(_ agent: String) -> Bool { if case .done? = signIns[agent]?.step { true } else { false } }

    /// Nothing gets to it before somebody signs it in, and that can be done here.
    public func needsSignIn(_ agent: String) -> Bool { signInOffer(agent).map { $0.endsAt == nil } ?? false }

    /// Those with a card among what needs the person: also one that is done, until that was read.
    public var signInsShown: [String] { signInOffers.map(\.agent) + signIns.keys.filter { key in !signInOffers.contains { $0.agent == key } }.sorted() }

    /// Those a chat can be written to, with the ones that Mac leaves out because they are signed out there. Nil as `agents`.
    public var agentsAndSignedOut: [RemoteAgent]? {
        agents.map { all in all + signInOffers.filter { offer in !all.contains { $0.kind == offer.agent } }.map { RemoteAgent(kind: $0.agent, name: $0.name, isSignedOut: true) } }
    }

    /// How far it is. Nil: nobody signs it in from here right now.
    public func signIn(of agent: String) -> PhoneSignIn? { signIns[agent] }

    /// The person pressed Sign in. `chat`: where they are; what was said there in vain is said again.
    public func signIn(_ agent: String, from chat: UUID? = nil) {
        guard isOn, signInOffer(agent) != nil, signIns[agent].map({ $0.step.isOver }) ?? true else { return }
        let run = UUID()
        signIns[agent] = PhoneSignIn(run: run, step: .starting)
        if let chat { waitWithSaid(in: chat) }
        say(.start(agent: agent), run, agent)
    }

    public func pick(_ choice: RemoteSignIn.Choice, for agent: String) {
        guard let one = signIns[agent], case .choose = one.step else { return }
        signIns[agent]?.account = choice.name
        signIns[agent]?.step = .starting
        say(.pick(choice.id), one.run, agent)
    }

    /// What the page gave them. False: there is nothing in it.
    @discardableResult
    public func give(code: String, for agent: String) -> Bool {
        let code = code.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let one = signIns[agent], one.page?.takesCode == true, !code.isEmpty, code.count <= RemoteSignInAsk.maxCodeCharacters, !code.contains(where: \.isNewline) else { return false }
        signIns[agent]?.step = .checking
        say(.code(code), one.run, agent)
        return true
    }

    public func stopSigningIn(_ agent: String) {
        guard let one = signIns.removeValue(forKey: agent), !one.step.isOver else { return }
        stoppedSignIns.insert(one.run)
        say(.stop, one.run, agent)
    }

    private func say(_ ask: RemoteSignInAsk, _ run: UUID, _ agent: String) {
        Task {
            guard let problem = await press({ .signIn(id: $0, run: run, ask) }), signIns[agent]?.run == run else { return }
            signIns[agent]?.step = .failed(problem)
        }
    }

    func hear(_ new: RemoteSignIn) {
        // The person gave it up, and that Mac hadn't heard of it yet.
        if stoppedSignIns.contains(new.run) { return new.step.isOver ? () : say(.stop, new.run, new.agent) }
        unheard.remove(new.agent)
        if signIns[new.agent]?.run != new.run {
            // The app was ended meanwhile: it goes on with the one that Mac still has.
            guard !new.step.isOver, signIns[new.agent].map({ $0.step.isOver }) ?? true else { return }
            signIns[new.agent] = PhoneSignIn(run: new.run, step: new.step)
        }
        if case .page(let page) = new.step, !RemoteSignInPages.mayOpen(page.address, for: new.agent) {
            say(.stop, new.run, new.agent)
            signIns[new.agent]?.step = .failed("That page isn\u{2019}t the agent\u{2019}s own, so it wasn\u{2019}t opened.")
            return
        }
        signIns[new.agent]?.step = new.step
        guard case .done = new.step else { return }
        isDone(new.agent, new.run)
    }

    /// Long enough to be read, and then what waited goes.
    private func isDone(_ agent: String, _ run: UUID) {
        let seconds = 1.3 * second
        Task {
            try? await Task.sleep(for: .seconds(seconds))
            // (Left meanwhile: when the app is back, `signInsAreSaidAgain`.)
            guard isOn, isFresh, signIns[agent]?.run == run else { return }
            signIns[agent] = nil
            offers?.removeAll { $0.agent == agent && $0.endsAt == nil }
            // Also in the other chats on screen.
            for chat in chats.values where chat.state.agent == agent && !outgoing.contains(where: { chatOf($0) == chat.id }) { waitWithSaid(in: chat.id) }
            waitingMayGo()
        }
    }

    /// Somebody else signed it in, or it is done there: one that failed here has nothing to try again.
    func signInsWereOffered() {
        for (agent, one) in signIns where signInOffer(agent) == nil {
            switch one.step {
            case .failed, .otherAccount: signIns[agent] = nil
            default: break
            }
        }
    }

    /// The line was made again. That Mac says at once how far its sign-ins are; of one it doesn't know there is nothing to wait for.
    func signInsAreSaidAgain() {
        for (agent, one) in signIns where saysDone(agent) { isDone(agent, one.run) }
        unheard = Set(signIns.filter { !$0.value.step.isOver }.keys)
        guard !unheard.isEmpty else { return }
        let seconds = 6 * second
        Task {
            try? await Task.sleep(for: .seconds(seconds))
            guard isOn else { return }
            for agent in unheard { signIns[agent]?.step = .failed("That sign-in is over. Start it again.") }
            unheard = []
        }
    }

    /// The agent `chat` is with, or will be.
    public func agent(of chat: UUID) -> String? { chats[chat]?.state.agent ?? start(of: chat)?.agent ?? thread(chat)?.agent }

    // MARK: What was said in vain

    /// The last message there got no other answer than that the agent isn't signed in. (One with files isn't said again by itself: they aren't here.)
    private func saidInVain(in chat: UUID) -> RemoteEntry? {
        guard let there = chats[chat], there.state.waiting.isEmpty, let last = there.entries.lastIndex(where: PhoneText.isMine) else { return nil }
        let entry = there.entries[last], after = there.entries[(last + 1)...]
        guard entry.files?.isEmpty != false, entry.media?.isEmpty != false, !entry.text.isEmpty, after.contains(where: PhoneText.saysSignedOut), after.allSatisfy({ $0.kind == "notice" }) else { return nil }
        return entry
    }
    func inVain(in chat: UUID) -> Int? { saidInVain(in: chat)?.id }

    /// What was said there in vain waits here from now on, as what is written while the agent is signed out does: that Mac forgets it when Aere
    /// starts again.
    private func waitWithSaid(in chat: UUID) {
        guard let there = chats[chat], let entry = saidInVain(in: chat), inVainHere[chat] != entry.id, !outgoing.contains(where: { $0.refused != nil && chatOf($0) == chat }) else { return }
        inVainHere[chat] = entry.id
        let before = there.entries.last { PhoneText.isMine($0) && $0.id != entry.id }?.text
        wait(Outgoing(id: UUID(), project: there.project, chat: chat, text: entry.text, waits: true, refused: .init(entry: entry.id, before: before)))
    }

    /// One from here that was answered so. (Only from here: with two phones each would say it again.)
    func waitWithRefused() {
        for (chat, one) in saidHere {
            guard let there = chats[chat], let last = there.entries.lastIndex(where: PhoneText.isMine) else { continue }
            let entry = there.entries[last]
            guard entry.id != one.inVain, entry.text == one.text else { continue }
            guard saidInVain(in: chat) != nil else {
                // It has its answer.
                if there.entries[(last + 1)...].contains(where: { $0.kind != "notice" }) { saidHere[chat] = nil }
                continue
            }
            guard needsSignIn(there.state.agent) else { continue }
            saidHere[chat] = nil
            inVainHere[chat] = nil
            letGo { $0.id == one.message }
            waitWithSaid(in: chat)
        }
        for (chat, entry) in inVainHere where chats[chat] != nil && inVain(in: chat) != entry { inVainHere[chat] = nil }
    }

    enum Turn: Equatable { case notYet, now, saidAlready, wentOn }

    /// Whether one that was refused may be said again, now that the agent is signed in. Somebody may have gone on in that chat meanwhile.
    func turn(of refused: Outgoing.Refused, _ text: String, in chat: UUID) -> Turn {
        // It isn't there any more: the answer says so.
        if gone.contains(chat) { return .now }
        guard heardOf.contains(chat), let there = chats[chat] else { return .notYet }
        guard let last = there.entries.last(where: PhoneText.isMine) else { return there.state.status == "starting" ? .notYet : .now }
        if last.text == text { return saidInVain(in: chat) != nil || refused.before == text ? .now : .saidAlready }
        // That Mac started again, and only what had an answer is there.
        return last.text == refused.before ? .now : .wentOn
    }

    /// A chat's entries, without what was said in vain and stands below as a message that waits, or was said again since.
    public func entries(of chat: RemoteChat) -> [RemoteEntry] {
        var all = PhoneText.withoutRepeats(chat.entries)
        guard let entry = saidInVain(in: chat.id), inVainHere[chat.id] == entry.id || outgoing.contains(where: { $0.refused != nil && $0.text == entry.text && chatOf($0) == chat.id }),
              let first = all.lastIndex(where: { $0.id == entry.id }) else { return all }
        all.removeSubrange(first...)
        return all
    }
}

extension PhoneText {
    static func isMine(_ entry: RemoteEntry) -> Bool { entry.kind == "user" && entry.from == nil }

    /// A message that was only answered with that line, and then said again: once is enough.
    static func withoutRepeats(_ entries: [RemoteEntry]) -> [RemoteEntry] {
        guard entries.contains(where: saysSignedOut) else { return entries }
        var left: [RemoteEntry] = []
        for entry in entries {
            if isMine(entry), let last = left.lastIndex(where: isMine), left[last].text == entry.text {
                let after = left[(last + 1)...]
                if after.contains(where: saysSignedOut), after.allSatisfy({ $0.kind == "notice" }) { left.removeSubrange(last...) }
            }
            left.append(entry)
        }
        return left
    }

    /// The line with which a chat there ends when its agent isn't signed in. It leads to that Mac's Settings.
    public static func saysSignedOut(_ entry: RemoteEntry) -> Bool { entry.kind == "notice" && entry.text.contains(" isn't signed in. Sign in from Settings ") }
}
