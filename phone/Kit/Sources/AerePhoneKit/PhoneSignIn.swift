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

    /// That Mac says it is signed out, whether or not it can be signed in from here (`needsSignIn`). As it was last heard, while the line is down.
    public func isSignedOut(_ agent: String) -> Bool {
        if needsSignIn(agent) { return true }
        guard let agents else { return false }
        // (One that its Mac leaves out for that reason still stands in its settings.)
        return agents.first { $0.kind == agent }.map { $0.isSignedOut == true } ?? (settings?.agent(agent) != nil)
    }

    /// All that its settings can show: also those that are signed out there and can only get a key from here.
    public var agentsInSettings: [RemoteAgent] {
        let all = agentsAndSignedOut ?? []
        return all + (settings?.agents ?? []).filter { agent in !all.contains { $0.kind == agent.kind } }.map { RemoteAgent(kind: $0.kind, name: $0.name, isSignedOut: true) }
    }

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
        if let chat { waitWithLast(in: chat) }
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
            for chat in chats.values where chat.state.agent == agent && !outgoing.contains(where: { chatOf($0) == chat.id }) { waitWithLast(in: chat.id) }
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

    /// The last messages there that got no other answer than that the agent isn't signed in, oldest first.
    private func saidInVain(in chat: UUID) -> [RemoteEntry] {
        guard let there = chats[chat] else { return [] }
        // (What still waits in line there goes by itself.)
        return PhoneText.lastInVain(there.entries).filter { !there.state.waiting.contains(RemoteWire.inLine($0.text)) }
    }
    func inVain(in chat: UUID) -> Set<Int> { Set(chats[chat].map { PhoneText.inVain($0.entries).map(\.id) } ?? []) }

    private func isBusy(_ chat: RemoteChat) -> Bool { ["starting", "working", "waiting", "needsYou"].contains(chat.state.status) }

    /// What was said there in vain waits here from now on, as what is written while the agent is signed out does: that Mac forgets it when Aere
    /// starts again.
    private func wait(with entry: RemoteEntry, of chat: RemoteChat) {
        guard inVainHere[chat.id]?.contains(entry.id) != true, !outgoing.contains(where: { $0.refused != nil && $0.problem == nil && $0.chat == chat.id && $0.text == entry.text }) else { return }
        inVainHere[chat.id, default: []].insert(entry.id)
        let before = chat.entries.prefix { $0.id != entry.id }.last(where: PhoneText.isMine)?.text
        wait(Outgoing(id: UUID(), project: chat.project, chat: chat.id, text: entry.text, asked: "", waits: true, refused: .init(before: before)))
    }
    private func waitWithLast(in chat: UUID) { if let there = chats[chat], let last = saidInVain(in: chat).last { wait(with: last, of: there) } }

    /// Those from here that were answered so. (Only from here: with two phones each would say it again.) `anew`: a chat that has just come for
    /// the first time over this line, after the list. An agent that isn't signed out there by now was signed in while this phone was away.
    func waitWithRefused(anew: UUID? = nil) {
        for (chat, all) in saidHere {
            guard heardOf.contains(chat), let there = chats[chat] else {
                // Its page was left, or the phone put away, before the answer came.
                if isFresh, agent(of: chat).map(needsSignIn) == true || anew == nil && !lineLooked && thread(chat).map({ $0.group != "working" }) == true { lookInto(chat) }
                continue
            }
            let inVain = saidInVain(in: chat), isOut = needsSignIn(there.state.agent)
            var left = all, refused: [RemoteEntry] = []
            for (index, entry) in there.entries.enumerated() where PhoneText.isMine(entry) {
                // That Mac may have sent several in one message.
                guard let run = Self.run(of: left, saying: entry) else { continue }
                if inVain.contains(entry) {
                    guard isOut || chat == anew && !left[run].contains(where: \.isAgain) else { continue }
                    let messages = left[run].map(\.message)
                    letGo { messages.contains($0.id) }
                    refused.append(entry)
                } else {
                    // Until there is an answer.
                    let after = there.entries[(index + 1)...]
                    guard after.contains(where: { $0.kind != "notice" }) || !after.isEmpty && !isBusy(there) else { continue }
                }
                left.removeSubrange(run)
            }
            // (Looked into for it, and it isn't there.)
            if lookedInto.contains(chat), !isBusy(there) {
                left.removeAll { one in !outgoing.contains { $0.id == one.message } && !inVain.contains { !one.seen.contains($0.id) && PhoneText.says($0.text, one.text) } }
            }
            saidHere[chat] = left.isEmpty ? nil : left
            for entry in refused {
                // (One that was taken away here may have had its number before that Mac started again.)
                inVainHere[chat]?.remove(entry.id)
                wait(with: entry, of: there)
            }
        }
        for (chat, entries) in inVainHere where chats[chat] != nil {
            let still = entries.intersection(inVain(in: chat))
            if still != entries { inVainHere[chat] = still.isEmpty ? nil : still }
        }
        for chat in saidAgain.keys where gone.contains(chat) { saidAgain[chat] = nil }
        lookAway()
    }

    /// Those of `all` that `entry` consists of.
    private static func run(of all: [Said], saying entry: RemoteEntry) -> Range<Int>? {
        for first in all.indices {
            var text = ""
            for last in first..<all.endIndex where !all[last].seen.contains(entry.id) {
                text += (last == first ? "" : "\n\n") + all[last].text
                if text == entry.text { return first..<(last + 1) }
                guard entry.text.hasPrefix(text) else { break }
            }
        }
        return nil
    }

    /// Nothing is awaited from that chat any more.
    func isLookedThrough(_ chat: UUID) -> Bool { saidHere[chat] == nil || heardOf.contains(chat) && chats[chat].map(isBusy) == false }

    enum Turn: Equatable { case notYet, now, saidAlready, wentOn }

    /// Whether one that was refused may be said again, now that the agent is signed in. Somebody may have gone on in that chat meanwhile.
    func turn(of refused: Outgoing.Refused, _ text: String, in chat: UUID) -> Turn {
        // It isn't there any more: the answer says so.
        if gone.contains(chat) { return .now }
        guard heardOf.contains(chat), let there = chats[chat], there.state.status != "starting" else { return .notYet }
        let all = outgoing.filter { $0.refused != nil && $0.problem == nil && $0.chat == chat }, unanswered = unanswered(in: there, of: all.map(\.text))
        if saidInVain(in: chat).contains(where: { $0.text == text }) || unanswered.contains(where: { $0.text == text }) { return .now }
        guard let last = there.entries.last(where: { entry in PhoneText.isMine(entry) && !unanswered.contains { $0.id == entry.id } }) else { return .now }
        // That Mac started again, and only what had an answer is there. Or the one before it has just gone again.
        if !isBusy(there), all.contains(where: { $0.refused?.before == last.text }) { return .now }
        if PhoneText.says(last.text, text) { return .saidAlready }
        return last.text == refused.before ? .now : .wentOn
    }

    /// The last messages there without an answer that are among `texts`: an agent's own history may bring back only the words of a refused one.
    private func unanswered(in chat: RemoteChat, of texts: [String]) -> [RemoteEntry] {
        guard !texts.isEmpty, !isBusy(chat) else { return [] }
        var found: [RemoteEntry] = []
        for entry in chat.entries.reversed() {
            if PhoneText.isMine(entry), texts.contains(entry.text) { found.append(entry) } else if !PhoneText.isNoAnswer(entry) { break }
        }
        return found
    }

    /// Those of `texts` that got no answer and stand there again further down: after that Mac's Aere started again, the agent's own history has
    /// the refused message too, without a word about why.
    private func saidTwice(in chat: RemoteChat, of texts: [String]) -> [RemoteEntry] {
        let mine = chat.entries.indices.filter { PhoneText.isMine(chat.entries[$0]) }
        return zip(mine, mine.dropFirst()).filter { index, next in
            let text = chat.entries[index].text
            return texts.contains(text) && chat.entries[(index + 1)..<next].allSatisfy(PhoneText.isNoAnswer)
                && mine.contains { $0 > index && PhoneText.says(chat.entries[$0].text, text) }
        }.map { chat.entries[$0.0] }
    }

    /// A chat's entries, without what was said in vain and stands below as a message that waits, or was said again since.
    public func entries(of chat: RemoteChat) -> [RemoteEntry] {
        let waiting = outgoing.filter { $0.refused != nil && $0.chat == chat.id }.map(\.text), here = inVainHere[chat.id] ?? [], again = saidAgain[chat.id] ?? []
        guard !waiting.isEmpty || !here.isEmpty || !again.isEmpty || chat.entries.contains(where: PhoneText.saysSignedOut) else { return chat.entries }
        var hidden = Set(PhoneText.inVain(chat.entries).filter { entry in
            here.contains(entry.id) || waiting.contains(entry.text) || chat.entries.contains { PhoneText.isMine($0) && $0.id > entry.id && PhoneText.says($0.text, entry.text) }
        }.map(\.id))
        hidden.formUnion(unanswered(in: chat, of: waiting).map(\.id))
        hidden.formUnion(saidTwice(in: chat, of: again).map(\.id))
        var isHidden = false
        return chat.entries.filter { entry in
            // With the lines below it.
            if PhoneText.isMine(entry) { isHidden = hidden.contains(entry.id) } else if isHidden, PhoneText.agentBefore(entry) != nil { isHidden = false }
            return !isHidden
        }
    }
}

extension PhoneText {
    static func isMine(_ entry: RemoteEntry) -> Bool { entry.kind == "user" && entry.from == nil }
    /// The steps of a saved chat come back as notices, and Claude Code's own history may have the refusal as its words.
    static func isNoAnswer(_ entry: RemoteEntry) -> Bool {
        entry.kind == "notice" ? !entry.text.hasPrefix("Earlier: ") : entry.kind == "agent" && entry.text.count < 100 && entry.text.contains("run /login")
    }
    /// Those that waited with it go in the same message.
    static func says(_ all: String, _ text: String) -> Bool { all == text || ("\n\n" + all + "\n\n").contains("\n\n" + text + "\n\n") }

    /// The messages that got no other answer than that the agent isn't signed in. (Not those with files: they aren't here, so they can't be said again.)
    static func inVain(_ entries: [RemoteEntry]) -> [RemoteEntry] { answers(entries, bySameAgent: true).filter(\.isInVain).map(\.entry) }
    /// Those with nothing after them.
    static func lastInVain(_ entries: [RemoteEntry]) -> [RemoteEntry] { answers(entries).reversed().prefix(while: \.isInVain).reversed().map(\.entry) }

    /// `bySameAgent`: not where another one took over below it.
    private static func answers(_ entries: [RemoteEntry], bySameAgent: Bool = false) -> [(entry: RemoteEntry, isInVain: Bool)] {
        guard entries.contains(where: saysSignedOut) else { return [] }
        let mine = entries.indices.filter { isMine(entries[$0]) }
        return mine.enumerated().map { place, index in
            let entry = entries[index], after = entries[(index + 1)..<(place + 1 < mine.count ? mine[place + 1] : entries.endIndex)].prefix { !bySameAgent || agentBefore($0) == nil }
            return (entry, entry.files?.isEmpty != false && entry.media?.isEmpty != false && !entry.text.isEmpty && after.contains(where: saysSignedOut) && after.allSatisfy(isNoAnswer))
        }
    }

    /// The line with which a chat there ends when its agent isn't signed in. It leads to that Mac's Settings.
    public static func saysSignedOut(_ entry: RemoteEntry) -> Bool { entry.kind == "notice" && entry.text.contains(" isn't signed in. Sign in from Settings ") }
}
