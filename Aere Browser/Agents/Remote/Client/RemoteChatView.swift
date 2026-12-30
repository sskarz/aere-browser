//
//  RemoteChatView.swift
//  Aere Browser
//
//  (Your Machines, step 1, 2026-12-22) One chat of another Mac: the same transcript, question cards and message box as a chat
//  here, filled with what that Mac says. The agent, its files and its permissions are there; this only shows them and sends
//  back what the person writes and presses.
//
//    `aere.remote.chat` (a thread's: `aere.remote.thread`), `.composer`, `.send`, `.stop`, `.waiting` (messages that wait),
//    `.closed` (why nothing can be written)
//

import AereAgentKit
import AppKit
import Foundation

final class RemoteChatView: FlippedDrawnView, NSTextViewDelegate {
    /// What this shows: a project's coordinator, or a thread. `chat` nil: nobody has written to the coordinator yet.
    struct Place: Equatable {
        var machine: UUID
        var project: UUID
        var chat: UUID?
        var isCoordinator: Bool
        /// A chat outside projects that starts with its first message: that machine knows nothing of it yet.
        var isNew = false
    }

    /// (A new chat) Where it works there, and with which agent; nil: that machine's own choice.
    var folder: RemoteFolders.Folder?
    private(set) var agent: RemoteAgent?
    /// It started: that machine knows it now.
    var onStarted: ((UUID) -> Void)?

    let transcript = AgentPaneTranscriptView(frame: .zero)
    let composerCard = AgentPaneComposerView(frame: .zero)
    private let waitingLabel = ScribbleLabels.body("", size: 11.5)
    /// Cue, over the box, as in a chat of this Mac's (not in a thread).
    let cue = CuePerchView()
    private var lastFinish: Date?
    /// The card he looks over, if it isn't the box.
    private weak var stoodOver: AgentPanePermissionCard?
    private let emptyLabel = SettingsText.wrapping(ScribbleLabels.body("", size: 13))
    private(set) var card: AgentPanePermissionCard?
    /// A question takes the message box's place while the box is empty (`AgentPaneView.questionTakesBox`).
    private var questionTakesBox = false

    private(set) var place: Place?
    private weak var link: RemoteMachineLink?
    private var shown: RemoteChat?
    private var isWatching = false
    private var observers: [NSObjectProtocol] = []
    /// When the running turn began, on this Mac's clock.
    private var turn: (number: Int?, began: Date)?
    private var ticking: Timer?
    /// Sent, and that Mac hasn't said that it has it yet.
    private var sending: [(id: UUID, text: String)] = []
    /// The person did something with this chat in front, and the connection has held since: what ends now is seen. After a
    /// connection came back by itself nobody may be here.
    private var isAttended = false
    /// That Mac was told that the turn that ended was seen, and hasn't said so yet.
    private var saidSeen = false
    /// (Tests) Whether a window is the one the person works in.
    static var isInFront: (NSWindow) -> Bool = { NSApp.isActive && $0.isKeyWindow }
    /// What was typed for each chat that isn't on screen.
    private var drafts: [UUID: String] = [:]
    /// Something typed for any chat there wasn't sent.
    var keepsUnsentWords: Bool { ([composerCard.textView.string] + drafts.values).contains { AgentPaneDrafts.draft($0) != nil } }

    var onOpenThread: ((UUID) -> Void)?
    var onOpenLink: ((URL) -> Void)?
    var onNotice: ((String) -> Void)?
    private let prefix: String
    /// The line over a chat whose first messages stayed on its own Mac.
    static let cutNotePrefix = "Earlier messages are on "
    private let isThread: Bool
    /// The project's stamp colour, behind the person's own messages.
    var tint: ProjectStampColor? { didSet { if tint != oldValue { refreshStyle() } } }

    init(isThread: Bool) {
        prefix = isThread ? "aere.remote.thread" : "aere.remote.chat"
        self.isThread = isThread
        super.init(frame: .zero)
        refreshStyle()
        ScribbleLabels.identify(self, prefix, label: isThread ? "Thread" : "Chat")
        ScribbleLabels.identify(transcript, prefix + ".transcript", label: "Conversation")
        ScribbleLabels.identify(composerCard, prefix + ".composerCard", label: "Message composer")
        ScribbleLabels.identify(composerCard.textView, prefix + ".composer", label: "Message")
        ScribbleLabels.identify(composerCard.sendButton, prefix + ".send", label: "Send")
        ScribbleLabels.identify(composerCard.stopButton, prefix + ".stop", label: "Stop")
        ScribbleLabels.identify(waitingLabel, prefix + ".waiting", label: "Waiting messages")
        ScribbleLabels.identify(emptyLabel, prefix + ".empty")
        // Files stay on the Mac they are on, and the agent and model are that chat's own.
        composerCard.addButton.isHidden = true
        composerCard.textView.delegate = self
        composerCard.textView.onSubmit = { [weak self] in self?.sendPressed() }
        composerCard.sendButton.target = self
        composerCard.sendButton.action = #selector(sendPressed)
        composerCard.stopButton.target = self
        composerCard.stopButton.action = #selector(stopPressed)
        composerCard.agentButton.target = self
        composerCard.agentButton.action = #selector(agentPressed)
        waitingLabel.lineBreakMode = .byTruncatingTail
        emptyLabel.alignment = .center
        transcript.onOpenLink = { [weak self] url in self?.openLink(url) }
        transcript.onCardAction = { [weak self] card, action in self?.pressed(card, action) }
        transcript.onCardWords = { [weak self] card, words in self?.press { id, chat in .card(id: id, chat: chat, card: card.id, action: nil, words: words) } }
        cue.isHidden = isThread
        cue.pen = { [weak self] in
            guard let self, !self.transcript.working.isHidden else { return nil }
            return self.cue.convert(self.transcript.working.penPoint, from: self.transcript.working)
        }
        cue.caret = { [weak self] in self.flatMap { $0.composerCard.textView.caret(in: $0.cue) } }
        cue.standsOver(transcript)
        cue.typedLength = { [weak self] in self?.composerCard.textView.string.count ?? 0 }
        cue.onBump = { [weak self] in (self?.card ?? self?.composerCard)?.bump(by: $0) }
        [transcript, cue, emptyLabel, waitingLabel, composerCard].forEach(addSubview)
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(zoomChanged), name: AgentChatZoom.didChange, object: nil)
        observers.append(center.addObserver(forName: RemoteMachineLink.chatDidChange, object: nil, queue: .main) { [weak self] note in
            let key = note.userInfo?["chat"] as? UUID, change = note.userInfo?["change"] as? RemoteChatChange
            let sender = note.object.map { ObjectIdentifier($0 as AnyObject) }
            MainActor.assumeIsolated {
                guard let self, let link = self.link, sender == ObjectIdentifier(link), key == self.place?.chat else { return }
                self.follow(change)
            }
        })
        for name in [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                let window = note.object.map { ObjectIdentifier($0 as AnyObject) }
                MainActor.assumeIsolated {
                    guard let self, let own = self.window, window == ObjectIdentifier(own) else { return }
                    self.lookedAt()
                }
            })
        }
        // Scrolled by hand, not by an answer that grows.
        observers.append(center.addObserver(forName: NSScrollView.willStartLiveScrollNotification, object: transcript, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.lookedAt() }
        })
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    isolated deinit {
        observers.forEach(NotificationCenter.default.removeObserver)
        ticking?.invalidate()
        if isWatching, let chat = place?.chat { link?.unwatch(chat) }
    }

    /// Drawn as a chat on a project's page here.
    private func refreshStyle() {
        let style = AgentPaneStyle(kind: isThread ? .panel : .page, tint: tint, scale: AgentChatZoom.value)
        transcript.style = style
        composerCard.style = style
        card?.style = style
        waitingLabel.font = AereTheme.nsBodyFont(size: style.sized(11.5))
        emptyLabel.font = AereTheme.nsBodyFont(size: style.sized(13))
    }

    @objc private func zoomChanged() {
        refreshStyle()
        needsLayout = true
    }

    // MARK: What it shows

    func show(_ place: Place?, link: RemoteMachineLink?) {
        let changed = place != self.place || link !== self.link
        // The coordinator that was just started, or is known now, is the chat the person is writing in: nothing they typed goes.
        // So is one that has started by now.
        let hasStarted = self.place?.isNew == true && place?.chat == self.place?.chat && place?.machine == self.place?.machine
        let isSameChat = hasStarted
            || place?.project == self.place?.project && self.place?.chat == nil && place?.isCoordinator == true && self.place?.isCoordinator == true
        if changed {
            if !isSameChat {
                if let old = self.place { drafts[old.chat ?? old.project] = composerCard.textView.string }
                composerCard.textView.string = place.map(takeDraft) ?? ""
                composerCard.textView.undoManager?.removeAllActions(withTarget: composerCard.textView)
                sending = []
            } else if let place {
                // Not new, only unknown until that Mac listed its projects again: what was typed in it before comes first.
                let kept = takeDraft(for: place), typed = composerCard.textView.string
                if !kept.isEmpty {
                    composerCard.textView.string = typed.isEmpty ? kept : kept + "\n" + typed
                    composerCard.textView.undoManager?.removeAllActions(withTarget: composerCard.textView)
                }
            }
            // It was in front until now.
            lookedAt()
            stopWatching()
            self.place = place
            self.link = link
            isAttended = false
            saidSeen = false
            shown = nil
            turn = nil
            setCard(nil)
            startWatching()
            lookedAt()
        }
        if changed { follow(nil) } else { refreshState() }
    }

    /// What was typed for `place` before; it is in the box from now on. A coordinator goes by its project until that Mac has said
    /// which chat it is.
    private func takeDraft(for place: Place) -> String {
        var keys = [place.chat ?? place.project]
        if place.isCoordinator, place.chat != nil { keys.append(place.project) }
        return keys.compactMap { drafts.removeValue(forKey: $0) }.filter { !$0.isEmpty }.joined(separator: "\n")
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        // Off screen, that Mac needn't send it.
        if window == nil { stopWatching() } else { startWatching(); follow(nil) }
        lookedAt()
    }

    override func viewDidUnhide() {
        super.viewDidUnhide()
        lookedAt()
    }

    // MARK: Seen

    /// The person just did something here, or this chat came in front or left it.
    private func lookedAt() {
        isAttended = isOn && window.map(Self.isInFront) == true
        saySeen()
    }

    /// A thread that finished waits under Ready for review, on both Macs, until the person looked at it on one of them.
    private func saySeen() {
        if !isOn { isAttended = false; saidSeen = false }
        guard shown?.state.isUnseen == true else { saidSeen = false; return }
        guard isAttended, !saidSeen, !isHiddenOrHasHiddenAncestor, let chat = place?.chat, let link else { return }
        saidSeen = true
        link.saySeen(chat)
    }

    private func startWatching() {
        guard !isWatching, window != nil, place?.isNew != true, let chat = place?.chat, let link else { return }
        isWatching = true
        link.watch(chat)
    }

    private func stopWatching() {
        ticking?.invalidate()
        ticking = nil
        guard isWatching else { return }
        isWatching = false
        if let chat = place?.chat { link?.unwatch(chat) }
    }

    /// `change`: from what is shown to what the link has now; nil: all of it.
    private func follow(_ change: RemoteChatChange?) {
        let old = shown
        shown = place?.chat.flatMap { link?.chats[$0] }
        guard let shown else {
            // Between two connections what was there stays; a chat that is gone doesn't.
            if let old, let chat = place?.chat, link?.gone.contains(chat) != true { self.shown = old } else {
                entries = []
                transcript.reload([])
            }
            return refreshState()
        }
        transcript.hidesRelays = !shown.state.isCoordinator
        transcript.agentName = shown.state.agentName
        followClock(shown.state)
        var entries = shown.entries.map { RemoteIn.entry($0, clock: clock) }
        if shown.isCut {
            // Its own number: no entry has a negative one.
            entries.insert(AgentPaneEntry(id: -1, kind: .notice(text: "\(Self.cutNotePrefix)\(link?.name ?? "that Mac").", isProblem: false)), at: 0)
        }
        let lead = shown.isCut ? 1 : 0
        self.entries = entries
        let key = ObjectIdentifier(self)
        if let change, let old, change.dropped == nil, change.isCut == nil, old.revision == change.revision - 1 {
            if let from = change.from, from + lead < transcript.rows.count, entries.count < transcript.rows.count {
                reload(entries, key, staysPut: true)
            } else if let from = change.from {
                transcript.apply(entries, changed: IndexSet(integersIn: min(from + lead, entries.count)..<entries.count))
            } else if change.grew != nil {
                transcript.apply(entries, changed: IndexSet(integer: entries.count - 1))
            }
        } else {
            reload(entries, key, staysPut: old?.id == shown.id)
        }
        refreshState()
    }

    /// What the transcript has.
    private var entries: [AgentPaneEntry] = []
    /// How far this Mac's clock is ahead of the other machine's, whose steps say when they began by theirs.
    private var clock: TimeInterval = 0

    private func followClock(_ state: RemoteChatState) {
        guard let began = state.turnBegan, let seconds = state.turnSeconds, state.turn != turn?.number else { return }
        let ahead = Date().timeIntervalSince(began.addingTimeInterval(seconds))
        // (The way here takes a moment too: the steps on show don't change for that.)
        if abs(ahead - clock) > 2 { clock = ahead }
    }

    /// `staysPut`: it is the same chat, so someone reading further up isn't taken to its end.
    private func reload(_ entries: [AgentPaneEntry], _ key: ObjectIdentifier, staysPut: Bool) {
        let height = transcript.documentView?.frame.height ?? 0
        let below = height - transcript.contentView.documentVisibleRect.maxY
        transcript.reload(entries, chat: key)
        guard staysPut, height > 0, below > 24, let document = transcript.documentView else { return transcript.scrollToBottom() }
        let y = max(0, document.frame.height - below - transcript.contentView.bounds.height)
        transcript.contentView.scroll(to: NSPoint(x: 0, y: y))
        transcript.reflectScrolledClipView(transcript.contentView)
    }

    private var isOn: Bool { link?.isOn ?? false }

    /// The box, the card, the working line: what stands around the entries.
    func refreshState() {
        if machines != saidMachines {
            saidMachines = machines
            onMachines?(machines)
        }
        let state = shown?.state, name = link?.name ?? "that Mac"
        let isGone = place?.chat.map { link?.gone.contains($0) ?? false } ?? false
        let closed = isGone ? "This chat isn\u{2019}t on \(name) any more." : state?.closed
        let isPlain = place?.project == RemoteWire.noProject
        refreshAgent()
        let agent = state?.agentName ?? (isPlain ? self.agent?.name ?? listed?.agentName ?? "the agent" : "the project\u{2019}s coordinator")
        let away = wordsWhileAway(name)
        composerCard.textView.placeholder = !isOn ? away.box : closed ?? "Write to \(agent) on \(name)"
        composerCard.isArchivedOff = closed != nil
        composerCard.sendButton.isEnabled = isOn && closed == nil
        composerCard.stopButton.isEnabled = isOn
        let isRunning = state?.turnSeconds != nil
        composerCard.isTurnRunning = isRunning
        composerCard.offersSendWhileRunning = isRunning && !composerCard.textView.string.isEmpty
        emptyLabel.isHidden = place == nil || shown != nil || !sending.isEmpty
        emptyLabel.stringValue = isGone ? closed ?? "" : place?.isNew == true && isOn ? "Write the first message. The chat starts on \(name) and works there." : place?.chat == nil && isOn ? "Write the first message. This project\u{2019}s coordinator starts on \(name) and works there."
            : isOn ? "Loading\u{2026}" : away.page
        let waiting = (state?.waiting ?? []).map { "Waits: \($0)" } + sending.map { "Sending: \($0.text)" }
        waitingLabel.stringValue = waiting.map { AgentAttentionCaption.singleLine($0, limit: 200) }.joined(separator: "\n")
        waitingLabel.maximumNumberOfLines = max(1, waiting.count)
        waitingLabel.isHidden = waiting.isEmpty
        if isRunning, let state {
            if turn == nil || turn?.number != state.turn { turn = (state.turn, Date().addingTimeInterval(-min(max(0, state.turnSeconds ?? 0), 864_000))) }
        } else {
            if turn != nil, let state, state.wentWell == true, RemoteIn.status(state.status) == .ready { lastFinish = Date() }
            turn = nil
        }
        refreshWorking()
        refreshCard()
        saySeen()
        needsLayout = true
    }

    /// What the list of that machine's chats says about this one.
    private var listed: RemoteThread? { place?.chat.flatMap { id in link?.chatList?.first { $0.id == id } } }

    // MARK: A new chat's agent

    /// Chosen here only while the chat is new; after that it is the chat's own, as everywhere.
    private func refreshAgent() {
        let button = composerCard.agentButton, agents = link?.agents ?? []
        let isNew = place?.isNew == true
        if isNew, agent.map({ !agents.contains($0) }) ?? true, !agents.isEmpty {
            let last = AgentPaneLastAgent.load()?.rawValue
            agent = agents.first { $0.kind == last } ?? agents.first
        }
        guard isNew, let agent else { return button.isHidden = true }
        button.isHidden = false
        if button.title != agent.name { button.title = agent.name }
        button.logo = AgentBrandLogo.forAgent(agent.kind)
        button.setAccessibilityLabel("Agent: \(agent.name)")
        composerCard.needsLayout = true
    }

    func pick(agent new: RemoteAgent) {
        agent = new
        refreshState()
    }

    func agentMenu() -> NSMenu {
        let menu = NSMenu()
        for one in link?.agents ?? [] {
            menu.addAction(one.name, "aere.menu.remote.agent.\(one.kind)") { [weak self] in self?.pick(agent: one) }.state = one == agent ? .on : .off
        }
        return menu
    }

    @objc private func agentPressed() {
        let button = composerCard.agentButton
        button.isOpen = true
        agentMenu().popUp(positioning: nil, at: NSPoint(x: 0, y: button.bounds.maxY + 4), in: button)
        button.isOpen = false
    }

    /// While that Mac isn't connected: the words in the message box, and in the place of a chat that was never seen. The line
    /// above them has the reason; these only don't promise that it comes back by itself when it doesn't.
    private func wordsWhileAway(_ name: String) -> (box: String, page: String) {
        switch link?.state {
        case .connecting, .waiting: ("You can write once \(name) is connected", "This chat shows here once \(name) is connected.")
        case .trouble(let trouble) where !trouble.triesAgain:
            ("You can\u{2019}t write to \(name) right now",
             RemoteTroubleText(trouble, name: name, usesOwnKey: false, isLinux: link?.machine.isLinux == true).title + ". This chat can\u{2019}t be shown.")
        case .on, .off, .trouble, nil:
            ("You can send again when \(name) is back", "\(name) isn\u{2019}t reachable, so this chat can\u{2019}t be shown.")
        }
    }

    private func refreshWorking() {
        cue.show(isOn ? shown.flatMap { RemoteIn.status($0.state.status) } : nil, finish: lastFinish,
                 chat: place.map { AnyHashable($0.chat ?? $0.project) }, began: turn?.began, isAway: !isOn && shown != nil)
        let status = shown?.state.status, holds = shown?.state.ask.map { $0.holdsTurn ?? true } ?? false
        if !isOn {
            transcript.setWorking(nil)
        } else if holds {
            transcript.setWorking(.init(waiting: "Waiting for you"), phrase: "waiting for you")
        } else if status == "waiting" {
            transcript.setWorking(.init(waiting: "Waiting for memory to free up"), phrase: "waiting for memory to free up")
        } else if let turn {
            transcript.setWorking(.init(steps: AgentPaneChat.stepsUnderWay(entries), began: turn.began), phrase: "working")
        } else {
            transcript.setWorking(nil)
        }
        let ticks = isOn && turn != nil && !holds && window != nil
        if ticks, ticking == nil {
            ticking = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.refreshWorking() } }
        } else if !ticks {
            ticking?.invalidate()
            ticking = nil
        }
    }

    // MARK: Questions

    private func refreshCard() {
        guard let state = shown?.state, let ask = state.ask, isOn else { return setCard(nil) }
        // The same question keeps its card: the person may be in the middle of it.
        guard card?.request.id != ask.id else { return }
        let request = RemoteIn.ask(ask), id = ask.id
        let new: AgentPanePermissionCard
        if let change = request.question?.change {
            let asked = AgentProjectChangeCard(request: request, change: change, agentName: state.agentName)
            asked.onYes = { [weak self] keys in
                self?.cue.answered(yes: true)
                self?.answer(id) { press, chat in .approve(id: press, chat: chat, request: id, keys: keys) }
            }
            new = asked
        } else if let question = request.question {
            let asked = AgentPaneQuestionCard(request: request, question: question, agentName: state.agentName, logo: AgentBrandLogo.forAgent(state.agent))
            asked.holdsTurn = ask.holdsTurn ?? true
            asked.onMove = { [weak self] way, _ in self?.answer(id) { press, chat in .move(id: press, chat: chat, request: id, back: way == .back) } }
            asked.onStop = { [weak self] in self?.stopPressed() }
            asked.onWords = { [weak self] words in
                self?.cue.answered(yes: true)
                self?.answer(id) { press, chat in .answer(id: press, chat: chat, request: id, option: nil, words: words) }
            }
            new = asked
        } else {
            new = AgentPanePermissionCard(request: request, agentName: state.agentName)
            new.planView?.markdown.onOpenLink = { [weak self] url in self?.openLink(url) }
        }
        new.onAnswer = { [weak self] option in
            self?.cue.answered(yes: !request.refuses(option))
            self?.answer(id) { press, chat in .answer(id: press, chat: chat, request: id, option: option, words: nil) }
        }
        setCard(new)
    }

    private func setCard(_ new: AgentPanePermissionCard?) {
        guard card != nil || new != nil else { return }
        let responder = window?.firstResponder as? NSView
        let hadKeyboard = responder.map { view in view.isDescendant(of: composerCard) || (card.map { view.isDescendant(of: $0) } ?? false) } ?? false
        // (A key that is typed when another card takes this one's place must not go on in the message box.)
        let isTypingKey = (card as? AgentProjectChangeCard)?.isSettled == false
        card?.removeFromSuperview()
        card = new
        new?.style = transcript.style
        questionTakesBox = (new as? AgentPaneQuestionCard)?.holdsTurn == true && !composerCard.hasContent
        if let new { addSubview(new) }
        needsLayout = true
        guard hadKeyboard, !isTypingKey else { return }
        layoutSubtreeIfNeeded()
        if let asked = new as? AgentPaneQuestionCard, questionTakesBox { window?.makeFirstResponder(asked.keyboardTarget) }
        else if !composerCard.isHidden { window?.makeFirstResponder(composerCard.textView) }
    }

    /// One answer for each card: it stands still until that Mac says what came of it.
    private func answer(_ request: String, _ make: @escaping (String, UUID) -> RemoteRequest) {
        guard card?.request.id == request else { return }
        (card as? AgentPaneQuestionCard)?.isSettled = true
        (card as? AgentProjectChangeCard)?.isSettled = true
        card?.alphaValue = 0.6
        press(make) { [weak self] problem in
            guard let self, problem != nil, self.card?.request.id == request else { return }
            // (What was typed on it is still there.)
            if let asked = self.card as? AgentProjectChangeCard {
                asked.isSettled = false
                asked.alphaValue = 1
                return
            }
            // It still waits there: a fresh card.
            self.setCard(nil)
            self.refreshCard()
        }
    }

    // MARK: What the person does

    private func press(_ make: @escaping (String, UUID) -> RemoteRequest, done: ((String?) -> Void)? = nil) {
        guard let chat = place?.chat, let link else { return }
        link.press({ make($0, chat) }) { [weak self] problem in
            if let problem { self?.onNotice?(problem) }
            done?(problem)
        }
    }

    @objc private func sendPressed() {
        let text = composerCard.textView.string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, isOn, composerCard.sendButton.isEnabled, let place, let link else { return }
        // The chat has to be there before its second message.
        guard !place.isNew || sending.isEmpty else {
            onNotice?("The chat is just starting. Send this in a moment.")
            return
        }
        guard text.count <= RemoteWire.maxMessageCharacters else {
            onNotice?("That message is too long to send to another Mac.")
            return
        }
        let mine = UUID()
        sending.append((mine, text))
        composerCard.textView.string = ""
        composerCard.textView.didChangeText()
        cue.sent()
        let folder = folder?.path, agent = agent?.kind, asked = shown?.state.ask?.id ?? ""
        link.press({
            if place.isNew, let chat = place.chat { return .newChat(id: $0, chat: chat, folder: folder, agent: agent, text: text) }
            return .send(id: $0, project: place.project, chat: place.chat, text: text, asked: asked)
        }) { [weak self] problem in
            guard let self else { return }
            if problem == nil, place.isNew, let chat = place.chat { self.onStarted?(chat) }
            self.sending.removeAll { $0.id == mine }
            if let problem {
                self.onNotice?(problem)
                let isHere = self.place?.project == place.project && self.place?.isCoordinator == place.isCoordinator
                    && (place.chat == nil || self.place?.chat == place.chat)
                // Nothing typed is ever lost: back in the box it came from, before what was typed since.
                if isHere {
                    let now = self.composerCard.textView.string
                    self.composerCard.textView.string = now.isEmpty ? text : text + "\n" + now
                } else {
                    let key = place.chat ?? place.project
                    self.drafts[key] = [text, self.drafts[key] ?? ""].filter { !$0.isEmpty }.joined(separator: "\n")
                }
            }
            self.refreshState()
        }
        refreshState()
        transcript.scrollToBottom()
    }

    /// (Agents on other machines) What its agent works on, for the page's header.
    var machines: [RemoteChatMachine] { shown?.state.machines ?? [] }
    var onMachines: (([RemoteChatMachine]) -> Void)?
    private var saidMachines: [RemoteChatMachine] = []
    func stopWork(on machine: UUID) { press { id, chat in .stopWork(id: id, chat: chat, machine: machine) } }

    @objc private func stopPressed() {
        cue.stopped()
        press { id, chat in .stop(id: id, chat: chat) }
    }

    private func pressed(_ card: AgentPaneCard, _ action: String) {
        func open(_ thread: UUID?) { if let thread { onOpenThread?(thread) } }
        func send() { press { id, chat in .card(id: id, chat: chat, card: card.id, action: action, words: nil) } }
        switch card.kind {
        case .permission(let thread, _, _, _, _, _, _):
            ["allowOnce", "allowAlways", "deny"].contains(action) ? send() : open(thread)
        case .question(let thread, _, _, _, _):
            action.hasPrefix("choice.") || action == AgentChatQuestion.skipID ? send() : open(thread)
        case .plan: send()
        case .projectServers: if action == "use" || action == "decline" { send() }
        case .projectChange: if action == RemoteCard.undo { send() }
        case .away:
            if action.hasPrefix(AwaySummaryRow.threadAction) { open(UUID(uuidString: String(action.dropFirst(AwaySummaryRow.threadAction.count)))) }
        case .artifact: onNotice?("That is on \(link?.name ?? "the other Mac"). Open it there.")
        case .catchUp, .reportedBack, .answered: break
        case .threadStarted, .asked, .forwarded, .report, .ended: open(card.thread)
        }
    }

    private func openLink(_ url: URL) {
        if let key = AgentPaneThreadRefs.key(in: url) { onOpenThread?(key) } else { onOpenLink?(url) }
    }

    func focus() {
        if let asked = card as? AgentPaneQuestionCard, questionTakesBox { window?.makeFirstResponder(asked.keyboardTarget) }
        else if composerCard.window != nil, !composerCard.isHidden { window?.makeFirstResponder(composerCard.textView) }
    }

    var hasKeyboard: Bool { (window?.firstResponder as? NSView)?.isDescendant(of: self) ?? false }

    func textDidChange(_ notification: Notification) {
        composerCard.offersSendWhileRunning = composerCard.isTurnRunning && !composerCard.textView.string.isEmpty
        composerCard.needsLayout = true
        needsLayout = true
        cue.typed()
        lookedAt()
    }

    // MARK: Layout

    static let maxColumn: CGFloat = 880

    /// Everything under the transcript: the box, a card, what waits.
    var controlsRect: NSRect { NSRect(x: 0, y: transcript.restingEnd, width: bounds.width, height: max(0, bounds.height - transcript.restingEnd)) }

    /// Cue looks over the card, else over the box.
    private func placeCue(x: CGFloat, sides: ClosedRange<CGFloat>, bottom: inout CGFloat) {
        guard !isThread else { return }
        let isResized = cue.frame.size != bounds.size
        cue.frame = bounds
        var ledge: CuePerchView.Ledge?
        if card != nil || !composerCard.isHidden, bottom > 90 + CuePerchView.room {
            let top = card.map { $0.frame.minY + $0.sheetRect.minY } ?? composerCard.frame.minY
            ledge = .init(point: CGPoint(x: x, y: top), sides: sides)
            bottom = min(bottom, top - 8 - CuePerchView.room)
        }
        // (He glides when a card comes or goes. A box that grows with what is typed is there at once, and he with it.)
        let isOtherCard = card !== stoodOver
        stoodOver = card
        cue.stand(on: ledge, feel: isOtherCard && !isResized ? .quiet : nil, isResized: isResized)
    }

    override func layout() {
        super.layout()
        let margin: CGFloat = !isThread && bounds.width > 560 ? 48 : 20
        let width = max(60, min(bounds.width - 2 * margin, transcript.style.room(Self.maxColumn))), x = floor((bounds.width - width) / 2)
        var bottom = bounds.height - (isThread ? 20 : 22)
        let question = card as? AgentPaneQuestionCard
        let boxIsTaken = questionTakesBox && question != nil
        composerCard.isHidden = boxIsTaken || place == nil
        question?.standsForBox = boxIsTaken
        if !composerCard.isHidden {
            let height = composerCard.height(forWidth: width)
            composerCard.frame = NSRect(x: x, y: bottom - height, width: width, height: height)
            bottom -= height + 8
        }
        if !waitingLabel.isHidden {
            let height = AgentPaneRowView.textHeight(waitingLabel, width: width - 12)
            // (Beside Cue.)
            let left: CGFloat = isThread ? 6 : 96
            waitingLabel.frame = NSRect(x: x + left, y: bottom - height, width: width - left - 6, height: height)
            bottom -= height + 6
        }
        if let card {
            card.frame = card.frame(over: NSRect(x: x, y: 0, width: width, height: bottom))
            bottom = card.frame.minY
        }
        // The chat goes on behind Cue, down to what he looks over. (What waits has no paper of its own: it ends above that.)
        let edge = card.map { $0.frame.minY + $0.sheetRect.minY } ?? (composerCard.isHidden || !waitingLabel.isHidden ? nil : composerCard.frame.minY)
        // (The box of a closed chat is see-through.)
        let behind = edge == nil || (card == nil && composerCard.isArchivedOff) ? 0 : AgentPaneTranscriptView.behind
        let end = (edge ?? bottom) + behind
        // (What waits stands beside him.)
        placeCue(x: x + 54, sides: x...x + (card == nil && !waitingLabel.isHidden ? 96 : width), bottom: &bottom)
        transcript.column = .init(x: x, width: width)
        transcript.place(NSRect(x: 0, y: 0, width: bounds.width, height: max(0, end)), foot: max(0, end - bottom), behind: behind)
        let lines = AgentPaneRowView.textHeight(emptyLabel, width: min(width, 380))
        emptyLabel.frame = NSRect(x: floor((bounds.width - min(width, 380)) / 2), y: max(12, bottom * 0.4), width: min(width, 380), height: lines)
    }
}
