//
//  RemoteChatView.swift
//  Aere Browser
//
//  (Your Machines, step 1, 2026-12-22; desktop parity 2026-12-30) One chat of another Mac: the same transcript,
//  question cards, message box, agent/model/mode/thinking pickers, `/` commands, `+` files/images/folders,
//  held-message controls, and usage menu as a local chat, driven by what that Mac reports over `RemoteWire`.
//
//    `aere.remote.chat` (a thread's: `aere.remote.thread`), `.composer`, `.send`, `.stop`, `.waiting` (messages that wait),
//    `.closed` (why nothing can be written)
//

import AereAgentKit
import AppKit
import Foundation
import Quartz
import UniformTypeIdentifiers

final class RemoteChatView: FlippedDrawnView, NSTextViewDelegate, @preconcurrency QLPreviewPanelDataSource, QLPreviewPanelDelegate {
    /// What this shows: a project's coordinator, or a thread. `chat` nil: nobody has written to the coordinator yet.
    struct Place: Equatable {
        var machine: UUID
        var project: UUID
        var chat: UUID?
        var isCoordinator: Bool
        /// A chat outside projects that starts with its first message: that machine knows nothing of it yet.
        var isNew = false
        /// A new plain chat continuing from another chat with another agent.
        var goesOnFrom: UUID?
        var isPlain: Bool { project == RemoteWire.noProject }
    }

    /// (A new chat) Where it works there, and with which agent; nil: that machine's own choice.
    var folder: RemoteFolders.Folder?
    private(set) var agent: RemoteAgent?
    /// Another agent staged for the next message (existing coordinator/thread) or unstarted coordinator.
    private var pendingNextAgent: RemoteAgent?
    /// Picks chosen before a chat starts (new plain chat, unstarted coordinator, or staged agent switch).
    private var pendingPicks: [String: String] = [:]
    private var pendingIsSure = false
    /// Additional folders picked for a new chat before its first message.
    private var pendingFolders: [RemoteChatFolder] = []
    /// Option id currently being updated on the host.
    private var changingOptionID: String?
    /// Pending local file attachments waiting to upload on send.
    private(set) var pendingFiles: [AgentPaneAttachment] = []
    /// Test hook: overrides `link.uploadFile(...)` so unit tests can hold and fail the real upload callback.
    var uploadOverride: ((Data, String, UUID, @escaping (String?) -> Void) -> Void)?
    /// It started: that machine knows it now.
    var onStarted: ((UUID) -> Void)?
    /// Plain chat wants to continue in a new chat with another agent.
    var onContinue: ((UUID, RemoteAgent) -> Void)?
    /// Artifact card pressed in the transcript.
    var onOpenArtifact: ((UUID, String?) -> Void)?
    /// Context usage or plan limits updated.
    var onUsageChanged: ((RemoteUsage?, RemoteUsage?) -> Void)?
    var onTasksChanged: (([AgentTaskItem]) -> Void)?
    private var saidTasks: [AgentTaskItem] = []

    var tasks: [AgentTaskItem] {
        guard let state = shown?.state else { return [] }
        if let normalized = state.tasks { return normalized }
        return state.steps.map(AgentTaskItem.fromRemoteSteps) ?? []
    }

    let transcript = AgentPaneTranscriptView(frame: .zero)
    let composerCard = AgentPaneComposerView(frame: .zero)
    let queueView = AgentPaneQueueView(frame: .zero)
    /// Maps held queue row IDs currently shown in `queueView` to their wire `(item, text, replyTo)` payload.
    private var waitingItems: [Int: (item: RemoteHeld, text: String, replyTo: AgentMessageReply?)] = [:]
    /// Cue, over the box, as in a chat of this Mac's (not in a thread).
    let cue = CuePerchView()
    private var lastFinish: Date?
    /// The card he looks over, if it isn't the box.
    private weak var stoodOver: AgentPanePermissionCard?
    private let emptyLabel = SettingsText.wrapping(ScribbleLabels.body("", size: 13))
    private(set) var card: AgentPanePermissionCard?
    /// A question takes the message box's place while the box is empty (`AgentPaneView.questionTakesBox`).
    private var questionTakesBox = false

    // Pop-up menus (`AgentPaneMenuView`) matching local chats
    private(set) var popUpMenu: AgentPaneMenuView?
    private var menuShield: AgentPaneMenuShield?
    private weak var menuAnchor: NSView?
    private var openMenuName: String?
    private var menuChoices: [String: (optionID: String, value: String, onlyThere: Bool)] = [:]
    private var menuCommands: [String: RemoteAgentCommand] = [:]
    private var usageDetails = false
    private var usageSpan = RemoteUsage.Span.reply
    private weak var usageAnchor: NSView?

    private(set) var place: Place?
    private weak var link: RemoteMachineLink?
    /// Shared remote artifact store for artifact cards rendered inside this transcript.
    var remoteArtifactStore: RemoteArtifactStore? { link.map(RemoteArtifactStore.store(for:)) }
    var remoteProjectID: UUID? { place?.project }
    private var shown: RemoteChat?
    private var isWatching = false
    private var observers: [NSObjectProtocol] = []
    /// When the running turn began, on this Mac's clock.
    private var turn: (number: Int?, began: Date)?
    private var ticking: Timer?
    /// Sent, and that Mac hasn't said that it has it yet.
    private var sending: [(id: UUID, text: String)] = []
    private var sendingReplies: [UUID: AgentMessageReply] = [:]
    /// The person did something with this chat in front, and the connection has held since: what ends now is seen. After a
    /// connection came back by itself nobody may be here.
    private var isAttended = false
    /// That Mac was told that the turn that ended was seen, and hasn't said so yet.
    private var saidSeen = false
    /// (Tests) Whether a window is the one the person works in.
    static var isInFront: (NSWindow) -> Bool = { NSApp.isActive && $0.isKeyWindow }
    /// What was typed for each chat that isn't on screen, keyed by `(machine, chatOrProject)`.
    private var drafts: [String: String] = [:]
    /// Pending reply quotes for chats that aren't currently on screen, keyed by `(machine, chatOrProject)`.
    private var replyDrafts: [String: AgentMessageReply] = [:]
    /// Pending file attachments for chats that aren't currently on screen, keyed by `(machine, chatOrProject)`.
    private var fileDrafts: [String: [AgentPaneAttachment]] = [:]
    static func draftKey(machine: UUID, id: UUID) -> String { "\(machine.uuidString)|\(id.uuidString)" }
    private func draftKey(for place: Place) -> String { Self.draftKey(machine: place.machine, id: place.chat ?? place.project) }
    /// Cached small thumbnails for attachments on the other Mac (`aere-file:<uuid>`).
    private var remoteThumbnails: [String: NSImage] = [:]
    private var loadingThumbnails: Set<String> = []
    private var thumbnailQueue: [String] = []
    private static let maxConcurrentThumbnails = 4
    /// Downloaded full-size files for Quick Look preview, kept in a private temp folder.
    private var previewFolder: URL?
    private var previewFiles: [String: URL] = [:]
    private(set) var previewItemURL: URL?
    private var previewTitle = ""
    private weak var previewSourceView: NSView?
    private var previewGeneration = 0
    private var loadingPreviewTarget: String?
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
        ScribbleLabels.identify(emptyLabel, prefix + ".empty")
        composerCard.addButton.target = self
        composerCard.addButton.action = #selector(addPressed)
        composerCard.onRemoveFile = { [weak self] id in self?.removePendingFile(id) }
        composerCard.onClearReply = { [weak self] in
            self?.composerCard.replyTo = nil
            self?.needsLayout = true
        }
        composerCard.textView.delegate = self
        composerCard.textView.onSubmit = { [weak self] in self?.sendPressed() }
        composerCard.textView.onPasteFiles = { [weak self] board in self?.attachFromPasteboard(board) ?? false }
        composerCard.textView.onMenuKey = { [weak self] key in self?.handleCommandMenuKey(key) ?? false }
        composerCard.textView.onClearReply = { [weak self] in
            guard let self, self.composerCard.replyTo != nil else { return false }
            self.composerCard.replyTo = nil
            self.needsLayout = true
            return true
        }
        composerCard.sendButton.target = self
        composerCard.sendButton.action = #selector(sendPressed)
        composerCard.stopButton.target = self
        composerCard.stopButton.action = #selector(stopPressed)
        composerCard.agentButton.target = self
        composerCard.agentButton.action = #selector(agentPressed)
        composerCard.modelButton.target = self
        composerCard.modelButton.action = #selector(modelPressed)
        composerCard.permissionButton.target = self
        composerCard.permissionButton.action = #selector(permissionsPressed)
        composerCard.optionsButton.target = self
        composerCard.optionsButton.action = #selector(optionsPressed)
        queueView.isHidden = true
        queueView.onSendNow = { [weak self] id in self?.sendQueuedNow(id) }
        queueView.onEdit = { [weak self] id in self?.editQueued(id) }
        queueView.onRemove = { [weak self] id in self?.removeQueued(id) }
        queueView.onJumpToMessage = { [weak self] id in self?.transcript.scrollToAndHighlight(messageID: id) }
        emptyLabel.alignment = .center
        transcript.onOpenLink = { [weak self] url in self?.openLink(url) }
        transcript.onPreviewFile = { [weak self] attachment, chip in self?.previewRemoteFile(attachment, from: chip) }
        transcript.onReply = { [weak self] reply in
            guard let self else { return }
            self.composerCard.replyTo = reply
            self.needsLayout = true
            self.focus()
        }
        transcript.onOpenThread = { [weak self] thread in self?.openQuestionThread(thread, in: self?.place?.project) }
        transcript.threadStatus = { [weak self] threadID in
            CoordinatorRelay.threadStatus(for: threadID, in: self?.link?.projects)
        }
        transcript.onCardAction = { [weak self] card, action in self?.pressed(card, action) }
        transcript.onCardWords = { [weak self] card, words in self?.press { id, chat in .card(id: id, chat: chat, card: card.id, action: nil, words: words) } }
        transcript.questionArtifacts = { [weak self] in self?.questionArtifactCandidates() ?? [] }
        cue.isHidden = isThread
        cue.pen = { [weak self] in
            guard let self, !self.transcript.working.isHidden else { return nil }
            return self.cue.convert(self.transcript.working.penPoint, from: self.transcript.working)
        }
        cue.caret = { [weak self] in self.flatMap { $0.composerCard.textView.caret(in: $0.cue) } }
        cue.standsOver(transcript)
        cue.typedLength = { [weak self] in self?.composerCard.textView.string.count ?? 0 }
        cue.onBump = { [weak self] in (self?.card ?? self?.composerCard)?.bump(by: $0) }
        [transcript, cue, emptyLabel, composerCard, queueView].forEach(addSubview)
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(zoomChanged), name: AgentChatZoom.didChange, object: nil)
        observers.append(center.addObserver(forName: RemoteMachineLink.chatDidChange, object: nil, queue: .main) { [weak self] note in
            let key = note.userInfo?["chat"] as? UUID, change = note.userInfo?["change"] as? RemoteChatChange
            let sender = note.object.map { ObjectIdentifier($0 as AnyObject) }
            MainActor.assumeIsolated {
                guard let self, let link = self.link, sender == ObjectIdentifier(link) else { return }
                if key == self.place?.chat {
                    self.follow(change)
                } else if self.shown?.state.isCoordinator == true {
                    self.transcript.refreshRelays()
                }
            }
        })
        observers.append(center.addObserver(forName: RemoteMachines.didChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.shown?.state.isCoordinator == true else { return }
                self.transcript.refreshRelays()
            }
        })
        observers.append(center.addObserver(forName: RemoteMachineLink.optionsDidChange, object: nil, queue: .main) { [weak self] note in
            let sender = note.object.map { ObjectIdentifier($0 as AnyObject) }
            MainActor.assumeIsolated {
                guard let self, let link = self.link, sender == ObjectIdentifier(link) else { return }
                self.refreshChips()
                if self.openMenuName == "model" || self.openMenuName == "permissions" || self.openMenuName == "options" || self.openMenuName == "commands" {
                    self.reopenMenu(self.openMenuName!)
                }
            }
        })
        observers.append(center.addObserver(forName: RemoteMachineLink.usageDidChange, object: nil, queue: .main) { [weak self] note in
            let sender = note.object.map { ObjectIdentifier($0 as AnyObject) }
            MainActor.assumeIsolated {
                guard let self, let link = self.link, sender == ObjectIdentifier(link) else { return }
                self.emitUsage()
                if self.openMenuName == "usage" { self.reopenMenu("usage") }
            }
        })
        observers.append(center.addObserver(forName: RemoteMachineLink.artifactsDidChange, object: nil, queue: .main) { [weak self] note in
            let sender = note.object.map { ObjectIdentifier($0 as AnyObject) }
            MainActor.assumeIsolated {
                guard let self, let link = self.link, sender == ObjectIdentifier(link) else { return }
                for row in self.transcript.cardRows { row.refreshQuestionArtifact() }
                self.refreshActiveQuestionArtifact()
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
        closeMenu()
        cleanUpPreviews()
        clearPendingFiles()
        for files in fileDrafts.values {
            for file in files { try? FileManager.default.removeItem(at: file.fileURL) }
        }
        fileDrafts = [:]
        if isWatching, let chat = place?.chat { link?.unwatch(chat) }
    }

    /// Drawn as a chat on a project's page here.
    private func refreshStyle() {
        let style = AgentPaneStyle(kind: isThread ? .panel : .page, tint: tint, scale: AgentChatZoom.value)
        transcript.style = style
        composerCard.style = style
        queueView.style = style
        card?.style = style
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
            || (self.place != nil && place != nil && Self.isSameConversation(place, as: self.place!) && place?.chat == self.place?.chat)
        if changed {
            closeMenu()
            if !isSameChat {
                if let old = self.place {
                    let oldKey = draftKey(for: old)
                    drafts[oldKey] = composerCard.textView.string
                    replyDrafts[oldKey] = composerCard.replyTo
                    fileDrafts[oldKey] = pendingFiles.isEmpty ? nil : pendingFiles
                    pendingFiles = []
                } else {
                    clearPendingFiles()
                }
                composerCard.textView.string = place.map(takeDraft) ?? ""
                composerCard.replyTo = place.flatMap(takeReplyDraft)
                pendingFiles = place.map(takeFileDraft) ?? []
                composerCard.textView.undoManager?.removeAllActions(withTarget: composerCard.textView)
                sending = []
                sendingReplies = [:]
                waitingItems = [:]
                queueView.show([])
                pendingNextAgent = nil
                pendingPicks = [:]
                pendingIsSure = false
                pendingFolders = []
                cleanUpPreviews()
            } else if let place {
                // Not new, only unknown until that Mac listed its projects again: what was typed in it before comes first.
                let kept = takeDraft(for: place), typed = composerCard.textView.string
                if !kept.isEmpty {
                    composerCard.textView.string = typed.isEmpty ? kept : kept + "\n" + typed
                    composerCard.textView.undoManager?.removeAllActions(withTarget: composerCard.textView)
                }
                if composerCard.replyTo == nil, let keptReply = takeReplyDraft(for: place) {
                    composerCard.replyTo = keptReply
                }
                let keptFiles = takeFileDraft(for: place)
                if !keptFiles.isEmpty {
                    pendingFiles.insert(contentsOf: keptFiles, at: 0)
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
            changingOptionID = nil
            setCard(nil)
            startWatching()
            lookedAt()
        }
        if changed { follow(nil) } else { refreshState() }
        emitUsage()
    }

    /// What was typed for `place` before; it is in the box from now on. A coordinator goes by its project until that Mac has said
    /// which chat it is. Also looks under predecessor machine IDs when the same Mac was set up again.
    private func draftKeys(for place: Place) -> [String] {
        let machines = [place.machine] + RemoteMachines.shared.predecessors(of: place.machine)
        return machines.flatMap { machine in
            var keys = [Self.draftKey(machine: machine, id: place.chat ?? place.project)]
            if place.isCoordinator, place.chat != nil { keys.append(Self.draftKey(machine: machine, id: place.project)) }
            return keys
        }
    }

    private func takeDraft(for place: Place) -> String {
        draftKeys(for: place).compactMap { drafts.removeValue(forKey: $0) }.filter { !$0.isEmpty }.joined(separator: "\n")
    }

    private func takeReplyDraft(for place: Place) -> AgentMessageReply? {
        draftKeys(for: place).compactMap { replyDrafts.removeValue(forKey: $0) }.first
    }

    private func takeFileDraft(for place: Place) -> [AgentPaneAttachment] {
        draftKeys(for: place).flatMap { fileDrafts.removeValue(forKey: $0) ?? [] }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        // Off screen, that Mac needn't send it.
        if window == nil { stopWatching(); closeMenu() } else { startWatching(); follow(nil) }
        lookedAt()
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        guard newWindow == nil, QLPreviewPanel.sharedPreviewPanelExists(), let panel = QLPreviewPanel.shared(), panel.dataSource === self else { return }
        endPreviewPanelControl(panel)
        panel.orderOut(nil)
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
        var entries = shown.entries.map { entry -> AgentPaneEntry in
            var mapped = RemoteIn.entry(entry, clock: clock)
            if !mapped.attachments.isEmpty {
                for index in mapped.attachments.indices {
                    if let target = mapped.attachments[index].remoteTarget, let image = remoteThumbnails[target] {
                        mapped.attachments[index].thumbnail = image
                    }
                }
            }
            return mapped
        }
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
        loadMissingThumbnails(for: entries)
        if shown.state.isCoordinator { transcript.refreshRelays() }
        refreshState()
    }

    // MARK: Remote media thumbnails & Quick Look preview

    private func cleanUpPreviews() {
        previewGeneration += 1
        remoteThumbnails = [:]
        loadingThumbnails = []
        thumbnailQueue = []
        loadingPreviewTarget = nil
        previewItemURL = nil
        previewSourceView = nil
        previewFiles = [:]
        if let folder = previewFolder {
            try? FileManager.default.removeItem(at: folder)
            previewFolder = nil
        }
        if QLPreviewPanel.sharedPreviewPanelExists(), let panel = QLPreviewPanel.shared(), panel.dataSource === self {
            endPreviewPanelControl(panel)
            panel.orderOut(nil)
        }
    }

    private func loadMissingThumbnails(for entries: [AgentPaneEntry]) {
        guard isOn, place?.chat != nil, link != nil else { return }
        for entry in entries {
            for attachment in entry.attachments where attachment.isImage && attachment.thumbnail == nil {
                guard let target = attachment.remoteTarget,
                      remoteThumbnails[target] == nil,
                      !loadingThumbnails.contains(target),
                      !thumbnailQueue.contains(target) else { continue }
                thumbnailQueue.append(target)
            }
        }
        pumpThumbnailQueue()
    }

    private func pumpThumbnailQueue() {
        guard isOn, let chat = place?.chat, let link else { return }
        let generation = previewGeneration
        while loadingThumbnails.count < Self.maxConcurrentThumbnails, !thumbnailQueue.isEmpty {
            let target = thumbnailQueue.removeFirst()
            guard remoteThumbnails[target] == nil, !loadingThumbnails.contains(target) else { continue }
            loadingThumbnails.insert(target)
            downloadMedia(target: target, size: .small, in: chat, link: link, generation: generation) { [weak self] result in
                guard let self, self.previewGeneration == generation, self.place?.chat == chat else { return }
                self.loadingThumbnails.remove(target)
                if case .success(let (data, _)) = result, let image = NSImage(data: data) {
                    self.remoteThumbnails[target] = image
                    var changed = IndexSet()
                    for row in self.entries.indices {
                        var didUpdate = false
                        for idx in self.entries[row].attachments.indices where self.entries[row].attachments[idx].remoteTarget == target {
                            self.entries[row].attachments[idx].thumbnail = image
                            didUpdate = true
                        }
                        if didUpdate { changed.insert(row) }
                    }
                    if !changed.isEmpty {
                        self.transcript.apply(self.entries, changed: changed)
                    }
                }
                self.pumpThumbnailQueue()
            }
        }
    }

    func previewRemoteFile(_ attachment: AgentPaneAttachment, from chip: NSView?) {
        guard let target = attachment.remoteTarget, let chat = place?.chat, let link else { return }
        if let existing = previewFiles[target], FileManager.default.fileExists(atPath: existing.path) {
            presentQuickLook(url: existing, title: attachment.name, from: chip)
            return
        }
        guard isOn else {
            onNotice?("\(link.name) isn\u{2019}t reachable right now.")
            return
        }
        guard loadingPreviewTarget != target else { return }
        loadingPreviewTarget = target
        let generation = previewGeneration
        downloadMedia(target: target, size: .whole, in: chat, link: link, generation: generation) { [weak self] result in
            guard let self, self.previewGeneration == generation, self.place?.chat == chat else { return }
            self.loadingPreviewTarget = nil
            switch result {
            case .success(let (data, mime)):
                guard let url = self.writePreviewFile(data, target: target, name: attachment.name, mime: mime) else {
                    self.onNotice?("Couldn\u{2019}t open \(attachment.name).")
                    return
                }
                self.previewFiles[target] = url
                self.presentQuickLook(url: url, title: attachment.name, from: chip)
            case .failure(let message):
                self.onNotice?(message.text)
            }
        }
    }

    private struct PreviewFailure: Error { let text: String }

    private func downloadMedia(target: String, size: RemoteMediaAsk.Size, in chat: UUID, link: RemoteMachineLink, generation: Int, done: @escaping (Result<(Data, String?), PreviewFailure>) -> Void) {
        let maxBytes = size == .small ? 8 * 1024 * 1024 : RemoteWire.maxFileBytes
        var buffer = Data()
        var mark: String?
        var mime: String?
        func fetch(from offset: Int) {
            guard previewGeneration == generation, place?.chat == chat, link.isOn else {
                return done(.failure(PreviewFailure(text: "The connection dropped.")))
            }
            link.fetchMedia(RemoteMediaAsk(target, part: .init(of: size, from: offset)), in: chat) { [weak self] reply in
                guard let self, self.previewGeneration == generation, self.place?.chat == chat else {
                    return done(.failure(PreviewFailure(text: "Cancelled.")))
                }
                guard reply.state == .here, let part = reply.part else {
                    let message = switch reply.state {
                    case .there: "This file is too big to send from \(link.name). Open it there."
                    case .missing: "That file isn\u{2019}t on \(link.name) any more."
                    case .offline: "Couldn\u{2019}t load that file from \(link.name)."
                    default: "That file couldn\u{2019}t be opened."
                    }
                    return done(.failure(PreviewFailure(text: message)))
                }
                if let expectedMark = mark, part.mark != expectedMark {
                    return done(.failure(PreviewFailure(text: "That file changed on \(link.name). Try again.")))
                }
                mark = part.mark
                mime = part.type
                guard part.total >= 0,
                      part.total <= maxBytes,
                      part.from == buffer.count,
                      part.data.count <= RemoteWire.maxPartBytes,
                      buffer.count + part.data.count <= part.total else {
                    return done(.failure(PreviewFailure(text: "Couldn\u{2019}t read that file from \(link.name).")))
                }
                buffer.append(part.data)
                if buffer.count >= part.total {
                    return done(.success((buffer, mime)))
                }
                guard !part.data.isEmpty else {
                    return done(.failure(PreviewFailure(text: "Couldn\u{2019}t finish loading that file from \(link.name).")))
                }
                fetch(from: buffer.count)
            }
        }
        fetch(from: 0)
    }

    private func writePreviewFile(_ data: Data, target: String, name: String, mime: String?) -> URL? {
        let fm = FileManager.default
        if previewFolder == nil {
            let folder = fm.temporaryDirectory.appendingPathComponent("aere-remote-preview-\(UUID().uuidString)", isDirectory: true)
            guard (try? fm.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])) != nil else { return nil }
            previewFolder = folder
        }
        guard let folder = previewFolder else { return nil }
        let rawName = (name as NSString).lastPathComponent
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
        var safeName = rawName.isEmpty ? "preview" : rawName
        if (safeName as NSString).pathExtension.isEmpty, let mime, let ext = UTType(mimeType: mime)?.preferredFilenameExtension {
            safeName += ".\(ext)"
        }
        let stem = "\(target.hashValue)-\(safeName)"
        let url = folder.appendingPathComponent(stem, isDirectory: false)
        guard fm.createFile(atPath: url.path, contents: data, attributes: [.posixPermissions: 0o600]) else { return nil }
        return url
    }

    private func presentQuickLook(url: URL, title: String, from view: NSView?) {
        guard window != nil, let panel = QLPreviewPanel.shared() else { return }
        previewItemURL = url
        previewTitle = title
        previewSourceView = view
        window?.makeFirstResponder(self)
        panel.reloadData()
        panel.makeKeyAndOrderFront(nil)
    }

    override var acceptsFirstResponder: Bool { true }
    override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool { previewItemURL != nil }
    override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) {
        panel.dataSource = self
        panel.delegate = self
    }
    override func endPreviewPanelControl(_ panel: QLPreviewPanel!) {
        panel.dataSource = nil
        panel.delegate = nil
    }
    func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int { previewItemURL == nil ? 0 : 1 }
    func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> (any QLPreviewItem)! {
        previewItemURL.map { AgentPaneQuickLookItem($0, title: previewTitle) }
    }
    func previewPanel(_ panel: QLPreviewPanel!, sourceFrameOnScreenFor item: (any QLPreviewItem)!) -> NSRect {
        guard let view = previewSourceView, let window = view.window else { return .zero }
        return window.convertToScreen(view.convert(view.bounds, to: nil))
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
    private var sharesAll: Bool { link?.capabilities.contains(.macSharesAll) == true }

    /// The box, the card, the working line: what stands around the entries.
    func refreshState() {
        if machines != saidMachines {
            saidMachines = machines
            onMachines?(machines)
        }
        let currentTasks = tasks
        if currentTasks != saidTasks {
            saidTasks = currentTasks
            onTasksChanged?(currentTasks)
        }
        let state = shown?.state, name = link?.name ?? "that Mac"
        let isGone = place?.chat.map { link?.gone.contains($0) ?? false } ?? false
        let closed = isGone ? "This chat isn\u{2019}t on \(name) any more." : state?.closed
        let isPlain = place?.isPlain == true
        refreshChips()
        let activeAgent = effectiveAgentName ?? (isPlain ? self.agent?.name ?? listed?.agentName ?? "the agent" : "the project\u{2019}s coordinator")
        let away = wordsWhileAway(name)
        composerCard.textView.placeholder = !isOn ? away.box : closed ?? "Write to \(activeAgent) on \(name)"
        composerCard.isArchivedOff = closed != nil
        composerCard.sendButton.isEnabled = isOn && closed == nil
        composerCard.stopButton.isEnabled = isOn
        composerCard.addButton.isHidden = !sharesAll || closed != nil || !(link?.capabilities.contains(.takesFiles) == true || link?.capabilities.contains(.takesFolders) == true)
        let status = state.map { RemoteIn.status($0.status) }
        let isRunning = state?.turnSeconds != nil || status == .working || status == .waiting
        composerCard.isTurnRunning = isRunning
        composerCard.offersSendWhileRunning = isRunning && (!composerCard.textView.string.isEmpty || !pendingFiles.isEmpty)
        composerCard.setFiles(pendingFiles)
        emptyLabel.isHidden = place == nil || shown != nil || !sending.isEmpty
        emptyLabel.stringValue = isGone ? closed ?? "" : place?.isNew == true && isOn ? "Write the first message. The chat starts on \(name) and works there." : place?.chat == nil && isOn ? "Write the first message. This project\u{2019}s coordinator starts on \(name) and works there."
            : isOn ? "Loading\u{2026}" : away.page
        let availableEntryIDs = shown.map { Set($0.entries.map(\.id)) }
        if let state = shown?.state {
            let built = Self.queueRows(for: state, sending: sending, sendingReplies: sendingReplies, availableEntryIDs: availableEntryIDs)
            waitingItems = built.held
            queueView.show(built.rows)
        } else {
            let sendingRows = sending.enumerated().map { offset, item in
                let reply = sendingReplies[item.id]?.sanitized()
                let effectiveReply = reply.flatMap { $0.excerpt.isEmpty ? nil : $0 }
                let targetAvailable = effectiveReply.map { $0.isNavigable && (availableEntryIDs?.contains($0.messageID) ?? false) } ?? false
                return AgentPaneQueueView.Row(id: -(10_000 + offset), tag: "Sending\u{2026}", text: item.text, files: 0, held: false,
                                              replyTo: effectiveReply, isReplyTargetAvailable: targetAvailable)
            }
            waitingItems = [:]
            queueView.show(sendingRows)
        }
        if isRunning, let state {
            if turn == nil || turn?.number != state.turn { turn = (state.turn, Date().addingTimeInterval(-min(max(0, state.turnSeconds ?? 0), 864_000))) }
        } else {
            if turn != nil, let state, state.wentWell == true, RemoteIn.status(state.status) == .ready { lastFinish = Date() }
            turn = nil
        }
        refreshWorking()
        refreshCard()
        saySeen()
        emitUsage()
        needsLayout = true
    }

    /// What the list of that machine's chats says about this one.
    private var listed: RemoteThread? { place?.chat.flatMap { id in link?.chatList?.first { $0.id == id } } }

    // MARK: Harness, model, mode, thinking chips

    private var effectiveAgentKind: String? {
        if let staged = pendingNextAgent { return staged.kind }
        if place?.isNew == true { return agent?.kind }
        if let live = shown?.state.agent { return live }
        if let listedAgent = listed?.agent { return listedAgent }
        if place?.isCoordinator == true, let project = place.flatMap({ link?.project($0.project) }) {
            return project.coordinator?.agent ?? link?.agents?.first?.kind
        }
        return agent?.kind
    }

    private var effectiveAgentName: String? {
        if let staged = pendingNextAgent { return staged.name }
        if place?.isNew == true { return agent?.name }
        if let live = shown?.state.agentName { return live }
        if let listedName = listed?.agentName { return listedName }
        if let kind = effectiveAgentKind, let found = link?.agents?.first(where: { $0.kind == kind }) { return found.name }
        return agent?.name
    }

    private var usesPendingPicks: Bool {
        place?.isNew == true || place?.chat == nil || pendingNextAgent != nil
    }

    private var currentOptions: [RemoteOption] {
        guard let link, sharesAll else { return [] }
        let chatKey = pendingNextAgent == nil ? place?.chat : nil
        return link.options(for: chatKey, agent: effectiveAgentKind)?.options ?? []
    }

    private func currentValue(of option: RemoteOption) -> String {
        if usesPendingPicks, let picked = pendingPicks[option.id], option.takes(picked) { return picked }
        return option.value
    }

    private func currentChoice(of option: RemoteOption) -> RemoteOption.Choice? {
        let value = currentValue(of: option)
        return option.choices.first { $0.value == value } ?? option.choice
    }

    private func refreshChips() {
        let agents = link?.agents ?? []
        let isNew = place?.isNew == true
        if isNew, agent.map({ !agents.contains($0) }) ?? true, !agents.isEmpty {
            let last = AgentPaneLastAgent.load()?.rawValue
            agent = agents.first { $0.kind == last } ?? agents.first
        }

        // Agent chip: always show the chat's current agent (matching local AgentPaneController); enable switching once host agents are ready.
        let agentBtn = composerCard.agentButton
        let shownKind = effectiveAgentKind
        let shownName = effectiveAgentName
        let canPickAgent: Bool = {
            guard isOn, !agents.isEmpty else { return false }
            if isNew || place?.chat == nil { return true }
            if place?.isPlain == true { return link?.capabilities.contains(.switchesAgents) == true }
            return link?.capabilities.contains(.switchesProjectAgents) == true
        }()
        if let shownKind, let shownName, sharesAll || isNew {
            agentBtn.isHidden = false
            let title = pendingNextAgent != nil && place?.chat != nil ? "\u{2192} \(shownName)" : shownName
            if agentBtn.title != title { agentBtn.title = title }
            agentBtn.logo = AgentBrandLogo.forAgent(shownKind)
            agentBtn.setAccessibilityValue(shownKind)
            agentBtn.setAccessibilityLabel("Agent: \(shownName)")
            agentBtn.toolTip = pendingNextAgent != nil && place?.chat != nil ? "Switches to \(shownName) on your next message" : shownName
            agentBtn.isEnabled = canPickAgent
        } else {
            agentBtn.isHidden = true
        }

        // Model, mode, and thinking chips (from live host options)
        let options = currentOptions
        let modelOpt = options.first { $0.kind == "model" }
        let modelBtn = composerCard.modelButton
        if let modelOpt, !modelOpt.choices.isEmpty {
            let chosen = currentChoice(of: modelOpt)
            let name = chosen?.name ?? modelOpt.value
            let pay = chosen?.pay
            modelBtn.isHidden = false
            modelBtn.title = pay == nil ? AgentPaneController.shortName(name) : AgentPaneController.shortModel(name)
            modelBtn.shortTitle = AgentPaneController.shortModel(name)
            modelBtn.pay = pay
            modelBtn.setAccessibilityLabel(["Model", pay?.name].compactMap { $0 }.joined(separator: ", "))
            modelBtn.setAccessibilityValue(currentValue(of: modelOpt))
            modelBtn.toolTip = [name, pay?.name, pay?.source].compactMap { $0 }.joined(separator: "\n")
            modelBtn.isBusy = changingOptionID == modelOpt.id
            modelBtn.isEnabled = isOn
        } else if sharesAll, isOn, place?.isNew == true || place?.chat == nil {
            modelBtn.isHidden = false
            modelBtn.title = "Default model"
            modelBtn.shortTitle = nil
            modelBtn.pay = nil
            modelBtn.setAccessibilityLabel("Model")
            modelBtn.setAccessibilityValue("default")
            modelBtn.toolTip = "Default model"
            modelBtn.isBusy = false
            modelBtn.isEnabled = true
        } else {
            modelBtn.isHidden = true
        }

        let modeOpt = options.first { $0.kind == "mode" }
        let permBtn = composerCard.permissionButton
        if let modeOpt, !modeOpt.choices.isEmpty {
            let chosen = currentChoice(of: modeOpt)
            let name = chosen?.name ?? modeOpt.value
            let value = currentValue(of: modeOpt)
            let look = AgentModeLook(value: value, name: name)
            permBtn.isHidden = false
            permBtn.title = AgentPaneController.shortName(name)
            permBtn.glyph = ScribbleGlyph(mode: look)
            permBtn.isRed = look == .free || chosen?.onlyThere == true
            permBtn.shortTitle = AgentPaneController.shortName(name)
            permBtn.toolTip = name
            permBtn.setAccessibilityValue(value)
            permBtn.isBusy = changingOptionID == modeOpt.id
            permBtn.isEnabled = isOn
        } else {
            permBtn.isHidden = true
        }

        let others = options.filter { $0.kind != "model" && $0.kind != "mode" && ($0.isBoolean == true || !$0.choices.isEmpty) }
        let optBtn = composerCard.optionsButton
        if let first = others.first(where: { $0.kind == "thought_level" && $0.isBoolean != true }) ?? others.first {
            optBtn.isHidden = false
            if first.isBoolean == true {
                optBtn.title = "\(AgentPaneController.shortName(first.name)): \(currentValue(of: first) == "true" ? "on" : "off")"
                optBtn.shortTitle = nil
            } else {
                let chosen = currentChoice(of: first)
                let name = chosen?.name ?? first.value
                let short = AgentPaneController.shortName(name)
                optBtn.title = first.kind == "thought_level" ? "Think: \(short.lowercased())" : "\(AgentPaneController.shortName(first.name)): \(short)"
                optBtn.shortTitle = first.kind == "thought_level" ? AgentPaneController.shortLevel(short) : nil
            }
            optBtn.toolTip = optBtn.title
            optBtn.setAccessibilityValue(others.map { "\($0.id)=\(currentValue(of: $0))" }.joined(separator: ","))
            optBtn.isBusy = others.contains { changingOptionID == $0.id }
            optBtn.isEnabled = isOn
        } else {
            optBtn.isHidden = true
        }

        composerCard.needsLayout = true
    }

    func pick(agent new: RemoteAgent) {
        if place?.isNew == true {
            agent = new
            pendingPicks = [:]
            pendingIsSure = false
            refreshState()
            return
        }
        guard let chat = place?.chat else {
            // Unstarted coordinator: choose agent for first send.
            pendingNextAgent = new
            pendingPicks = [:]
            pendingIsSure = false
            refreshState()
            return
        }
        if place?.isPlain == true {
            onContinue?(chat, new)
            return
        }
        if new.kind == shown?.state.agent {
            pendingNextAgent = nil
        } else {
            pendingNextAgent = new
        }
        pendingPicks = [:]
        pendingIsSure = false
        refreshState()
    }

    // MARK: Pop-up menus (`AgentPaneMenuView`)

    private func toggleMenu(_ name: String) {
        if openMenuName == name { closeMenu(); return }
        reopenMenu(name)
    }

    func toggleUsageMenu(from anchor: NSView) {
        usageAnchor = anchor
        toggleMenu("usage")
    }

    @objc private func agentPressed() { toggleMenu("agent") }
    @objc private func modelPressed() { toggleMenu("model") }
    @objc private func permissionsPressed() { toggleMenu("permissions") }
    @objc private func optionsPressed() { toggleMenu("options") }
    @objc private func addPressed() { toggleMenu("add") }

    func closeMenu() {
        popUpMenu?.removeFromSuperview()
        popUpMenu = nil
        menuShield?.removeFromSuperview()
        menuShield = nil
        (menuAnchor as? AgentPanePillButton)?.isOpen = false
        menuAnchor = nil
        openMenuName = nil
    }

    private func reopenMenu(_ name: String) {
        let items: [AgentPaneMenuItem]
        let anchor: NSView
        switch name {
        case "agent": items = agentMenuItems(); anchor = composerCard.agentButton
        case "model": items = modelMenuItems(); anchor = composerCard.modelButton
        case "permissions": items = permissionMenuItems(); anchor = composerCard.permissionButton
        case "options": items = optionsMenuItems(); anchor = composerCard.optionsButton
        case "add": items = addMenuItems(); anchor = composerCard.addButton
        case "folders": items = folderMenuItems(); anchor = composerCard.addButton
        case "commands": items = commandMenuItems(); anchor = composerCard
        case "usage": items = usageMenuItems(); anchor = usageAnchor ?? composerCard
        default: return
        }
        if items.isEmpty && name == "commands" { closeMenu(); return }
        if openMenuName == name, let menu = popUpMenu {
            menu.setItems(items)
            placeMenu()
            return
        }
        closeMenu()
        let shield = AgentPaneMenuShield(frame: bounds)
        shield.onClick = { [weak self] in self?.closeMenu() }
        addSubview(shield)
        menuShield = shield
        let menu = AgentPaneMenuView(name: name, items: items)
        menu.onPick = { [weak self] item in self?.menuPicked(item) }
        menu.onSpan = { [weak self] span in
            self?.usageSpan = span
            self?.reopenMenu("usage")
        }
        if name == "folders" {
            menu.addHead("Folders") { [weak self] in self?.reopenMenu("add") }
            menu.escapes = { [weak self] in self?.reopenMenu("add") }
        }
        addSubview(menu)
        popUpMenu = menu
        menuAnchor = anchor
        openMenuName = name
        (anchor as? AgentPanePillButton)?.isOpen = true
        placeMenu()
    }

    private func placeMenu() {
        guard let menu = popUpMenu, let anchor = menuAnchor else { return }
        let width = min(bounds.width - 20, menu.preferredWidth)
        let height = min(bounds.height - 20, menu.height(forWidth: width))
        let anchorRect = anchor.convert(anchor.bounds, to: self)
        let x = max(10, min(bounds.width - width - 10, anchorRect.minX))
        let y = max(10, anchorRect.minY - height - 6)
        menu.frame = NSRect(x: x, y: y, width: width, height: height)
        menuShield?.frame = bounds
    }

    private func agentMenuItems() -> [AgentPaneMenuItem] {
        let isNew = place?.isNew == true || place?.chat == nil
        var items: [AgentPaneMenuItem] = [.heading(isNew ? "Pick an agent" : place?.isPlain == true ? "Continue with" : "Switch agent")]
        let current = effectiveAgentKind
        for one in link?.agents ?? [] {
            var item = AgentPaneMenuItem(kind: .choice, id: "aere.remote.agent.\(one.kind)", title: one.name,
                                         detail: one.isSignedOut == true ? "May need sign-in on \(link?.name ?? "that Mac")" : nil)
            item.isOn = one.kind == current
            item.logo = AgentBrandLogo.forAgent(one.kind)
            items.append(item)
        }
        if !isNew && place?.isPlain != true {
            items.append(.note("The chosen agent takes over with your next message."))
        }
        return items
    }

    private func modelMenuItems() -> [AgentPaneMenuItem] {
        menuChoices = [:]
        guard let option = currentOptions.first(where: { $0.kind == "model" }), !option.choices.isEmpty else {
            return [.heading("Model"), .note("\(effectiveAgentName ?? "The agent") lists its models once it has started.")]
        }
        let selected = currentValue(of: option)
        var items: [AgentPaneMenuItem] = [.models(of: option.name.isEmpty ? "Model" : option.name, pay: AgentPay.shared(option.choices.map(\.pay)))]
        var lastGroup: String?
        for (index, choice) in option.choices.enumerated() {
            if let group = choice.group, group != lastGroup {
                if index > 0 { items.append(.separator) }
                items.append(.models(of: group, pay: AgentPay.shared(option.choices.filter { $0.group == group }.map(\.pay))))
                lastGroup = group
            }
            let id = "aere.remote.option.\(option.id).\(index)"
            menuChoices[id] = (option.id, choice.value, false)
            var item = AgentPaneMenuItem(kind: .choice, id: id, title: choice.name, detail: choice.line,
                                         isOn: choice.value == selected, isEnabled: changingOptionID == nil)
            item.pay = choice.pay
            items.append(item)
        }
        return items
    }

    private func permissionMenuItems() -> [AgentPaneMenuItem] {
        menuChoices = [:]
        guard let option = currentOptions.first(where: { $0.kind == "mode" }), !option.choices.isEmpty else { return [] }
        let selected = currentValue(of: option)
        var items: [AgentPaneMenuItem] = [.heading(option.name.isEmpty ? "Permissions" : option.name)]
        for (index, choice) in option.choices.enumerated() {
            let id = "aere.remote.option.\(option.id).\(index)"
            menuChoices[id] = (option.id, choice.value, choice.onlyThere == true)
            let look = AgentModeLook(value: choice.value, name: choice.name)
            var item = AgentPaneMenuItem(kind: .choice, id: id, title: choice.name, detail: choice.line,
                                         isOn: choice.value == selected, isEnabled: changingOptionID == nil, glyph: ScribbleGlyph(mode: look))
            item.isRed = look == .free || choice.onlyThere == true
            items.append(item)
        }
        return items
    }

    private func optionsMenuItems() -> [AgentPaneMenuItem] {
        menuChoices = [:]
        let others = currentOptions.filter { $0.kind != "model" && $0.kind != "mode" && ($0.isBoolean == true || !$0.choices.isEmpty) }
        var items: [AgentPaneMenuItem] = []
        for (oi, option) in others.enumerated() {
            if oi > 0 { items.append(.separator) }
            if option.isBoolean == true {
                let isOn = currentValue(of: option) == "true"
                let id = "aere.remote.option.\(option.id)"
                menuChoices[id] = (option.id, isOn ? "false" : "true", false)
                items.append(AgentPaneMenuItem(kind: .toggle, id: id, title: option.name, detail: option.line,
                                               isOn: isOn, isEnabled: changingOptionID == nil))
                continue
            }
            items.append(.heading(option.name))
            let selected = currentValue(of: option)
            for (ci, choice) in option.choices.enumerated() {
                let id = "aere.remote.option.\(option.id).\(ci)"
                menuChoices[id] = (option.id, choice.value, false)
                items.append(AgentPaneMenuItem(kind: .choice, id: id, title: choice.name, detail: choice.line,
                                               isOn: choice.value == selected, isEnabled: changingOptionID == nil))
            }
        }
        return items
    }

    private func addMenuItems() -> [AgentPaneMenuItem] {
        let canFiles = pendingFiles.count < RemoteWire.maxSentFiles && link?.capabilities.contains(.takesFiles) == true
        let folderCount = currentChatFolders.count
        var folderTile = AgentPaneMenuItem.tile("aere.remote.add.folder", "Folder", glyph: .folder, help: "Folders on \(link?.name ?? "that Mac")")
        folderTile.badge = folderCount > 0 ? folderCount : nil
        var tiles: [AgentPaneMenuItem] = []
        if link?.capabilities.contains(.takesFiles) == true {
            tiles.append(.tile("aere.remote.add.files", "Files", glyph: .note, help: "Attach files", isEnabled: canFiles))
            tiles.append(.tile("aere.remote.add.photos", "Images", glyph: .photo, help: "Attach images", isEnabled: canFiles))
        }
        if link?.capabilities.contains(.takesFolders) == true {
            tiles.append(folderTile)
        }
        return tiles
    }

    private var currentChatFolders: [RemoteChatFolder] {
        if place?.isNew == true { return pendingFolders }
        return shown?.state.folders ?? []
    }

    private func folderMenuItems() -> [AgentPaneMenuItem] {
        var items: [AgentPaneMenuItem] = []
        for (index, folder) in currentChatFolders.enumerated() {
            let note = [folder.isFirst == true ? "Start folder" : nil, folder.ownCopy == true ? "Own copy" : folder.ownCopy == false ? "In place" : nil]
                .compactMap { $0 }.joined(separator: " \u{00B7} ")
            items.append(AgentPaneMenuItem(kind: .action, id: "aere.remote.folder.remove.\(index)", title: folder.name,
                                           detail: note.isEmpty ? folder.path : note,
                                           isEnabled: folder.isFirst != true, glyph: .folder))
        }
        if !items.isEmpty { items.append(.separator) }
        items.append(AgentPaneMenuItem(kind: .action, id: "aere.remote.folder.add", title: "Add Folder\u{2026}", glyph: .plus))
        return items
    }

    private func matchingCommands() -> [RemoteAgentCommand] {
        let text = composerCard.textView.string
        guard text.hasPrefix("/"), !text.contains(" "), !text.contains("\n") else { return [] }
        let query = String(text.dropFirst()).lowercased()
        let all = link?.commands(for: pendingNextAgent == nil ? place?.chat : nil, agent: effectiveAgentKind) ?? []
        if query.isEmpty { return Array(all.prefix(40)) }
        return Array(all.filter { $0.name.lowercased().contains(query) || $0.line.lowercased().contains(query) }.prefix(40))
    }

    private func commandMenuItems() -> [AgentPaneMenuItem] {
        menuCommands = [:]
        let matches = matchingCommands()
        guard !matches.isEmpty else { return [] }
        var items: [AgentPaneMenuItem] = [.heading("Commands")]
        for (index, command) in matches.enumerated() {
            let id = "aere.remote.command.\(index)"
            menuCommands[id] = command
            items.append(AgentPaneMenuItem(kind: .action, id: id, title: "/\(command.name)", detail: command.line.isEmpty ? nil : command.line))
        }
        return items
    }

    private func handleCommandMenuKey(_ key: AgentPaneComposerTextView.MenuKey) -> Bool {
        guard openMenuName == "commands", let menu = popUpMenu else { return false }
        let ids = menu.rows.filter { $0.item.kind == .action }.map(\.item.id)
        let index = menu.keyedID.flatMap { ids.firstIndex(of: $0) }
        switch key {
        case .up:
            if !ids.isEmpty { menu.setKeyed(ids[index.map { max(0, $0 - 1) } ?? ids.count - 1]) }
        case .down:
            if !ids.isEmpty { menu.setKeyed(ids[index.map { min(ids.count - 1, $0 + 1) } ?? 0]) }
        case .fill, .accept:
            guard let id = menu.keyedID ?? ids.first, let command = menuCommands[id] else { closeMenu(); return false }
            applyCommand(command)
        case .close:
            closeMenu()
        }
        return true
    }

    private func applyCommand(_ command: RemoteAgentCommand) {
        closeMenu()
        if let actRaw = command.act, let act = RemoteAgentCommand.Act(rawValue: actRaw) {
            composerCard.textView.string = ""
            composerCard.textView.didChangeText()
            switch act {
            case .model: toggleMenu("model")
            case .permissions: toggleMenu("permissions")
            case .options: toggleMenu("options")
            case .usage: toggleUsageMenu(from: usageAnchor ?? composerCard)
            case .copy:
                let last = entries.last(where: { if case .agent = $0.kind { true } else { false } })
                if case .agent(let text)? = last?.kind {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(text, forType: .string)
                    onNotice?("Copied the last reply.")
                }
            default:
                onNotice?("/\(command.name) isn\u{2019}t available on another Mac yet.")
            }
            return
        }
        composerCard.textView.string = "/\(command.name)" + (command.hint == nil ? "" : " ")
        composerCard.textView.didChangeText()
        composerCard.textView.setSelectedRange(NSRange(location: (composerCard.textView.string as NSString).length, length: 0))
    }

    private func usageMenuItems() -> [AgentPaneMenuItem] {
        let chatUsage = place?.chat.flatMap { link?.chatUsage(for: $0) }
        let limits = effectiveAgentKind.flatMap { link?.limits(for: $0) }
        let projectFallback = place.flatMap { p in
            p.project == RemoteWire.noProject ? nil : link?.shownProjects.first(where: { $0.id == p.project })?.tokenTotals
        }
        return AgentInkwell.items(remote: chatUsage, limits: limits, agent: effectiveAgentName ?? "Agent", details: usageDetails, span: usageSpan,
                                  projectTokensFallback: projectFallback, showAllAgents: true)
    }

    private func emitUsage() {
        let chatUsage = place?.chat.flatMap { link?.chatUsage(for: $0) }
        let limits = effectiveAgentKind.flatMap { link?.limits(for: $0) }
        onUsageChanged?(chatUsage, limits)
    }

    private func menuPicked(_ item: AgentPaneMenuItem) {
        if item.id == AgentInkwell.detailsID {
            usageDetails.toggle()
            reopenMenu("usage")
            return
        }
        if item.id == AgentInkwell.allAgentsID {
            closeMenu()
            AgentUsageSettingsPageView.open(machineID: link?.id)
            return
        }
        if item.id.hasPrefix("aere.remote.agent.") {
            let kind = String(item.id.dropFirst("aere.remote.agent.".count))
            closeMenu()
            if let found = link?.agents?.first(where: { $0.kind == kind }) { pick(agent: found) }
            return
        }
        if let picked = menuChoices[item.id] {
            closeMenu()
            if picked.onlyThere {
                confirmFreeMode(optionID: picked.optionID, value: picked.value, title: item.title)
            } else {
                applyOption(optionID: picked.optionID, value: picked.value, isSure: false)
            }
            return
        }
        if let command = menuCommands[item.id] {
            applyCommand(command)
            return
        }
        switch item.id {
        case "aere.remote.add.files": closeMenu(); pickFiles(imagesOnly: false)
        case "aere.remote.add.photos": closeMenu(); pickFiles(imagesOnly: true)
        case "aere.remote.add.folder": reopenMenu("folders")
        case "aere.remote.folder.add":
            closeMenu()
            guard let window, let machine = place?.machine else { return }
            RemoteFolderSheet.show(for: machine, in: window, at: nil) { [weak self] folder in
                guard let self else { return }
                if self.place?.isNew == true {
                    if !self.pendingFolders.contains(where: { $0.path == folder.path }) {
                        self.pendingFolders.append(.init(path: folder.path, name: folder.name, ownCopy: folder.isGit == true ? true : nil))
                    }
                    self.refreshState()
                } else {
                    self.press { id, chat in .chatFolder(id: id, chat: chat, path: folder.path, .add) }
                }
            }
        default:
            if item.id.hasPrefix("aere.remote.folder.remove."), let index = Int(item.id.dropFirst("aere.remote.folder.remove.".count)),
               currentChatFolders.indices.contains(index) {
                let target = currentChatFolders[index]
                closeMenu()
                if place?.isNew == true {
                    pendingFolders.removeAll { $0.path == target.path }
                    refreshState()
                } else {
                    press { id, chat in .chatFolder(id: id, chat: chat, path: target.path, .remove) }
                }
            }
        }
    }

    private func confirmFreeMode(optionID: String, value: String, title: String) {
        guard let window else { return }
        let alert = NSAlert()
        alert.messageText = "Switch to \u{201C}\(title)\u{201D}?"
        alert.informativeText = "In this mode, \(effectiveAgentName ?? "the agent") may run commands and edit files on \(link?.name ?? "that Mac") without asking."
        alert.addButton(withTitle: "Switch")
        alert.addButton(withTitle: "Cancel")
        alert.alertStyle = .warning
        alert.beginSheetModal(for: window) { [weak self] response in
            guard response == .alertFirstButtonReturn else { return }
            MainActor.assumeIsolated { self?.applyOption(optionID: optionID, value: value, isSure: true) }
        }
    }

    private func applyOption(optionID: String, value: String, isSure: Bool) {
        if usesPendingPicks {
            pendingPicks[optionID] = value
            if isSure { pendingIsSure = true }
            refreshChips()
            return
        }
        guard let chat = place?.chat, let link else { return }
        changingOptionID = optionID
        refreshChips()
        link.press({ .option(id: $0, chat: chat, option: optionID, value: value, isSure: isSure ? true : nil) }) { [weak self] problem in
            self?.changingOptionID = nil
            if let problem { self?.onNotice?(problem) }
            self?.refreshChips()
        }
    }

    // MARK: Attachments

    private func pickFiles(imagesOnly: Bool) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        if imagesOnly { panel.allowedContentTypes = [.image] }
        let attach: (NSApplication.ModalResponse) -> Void = { [weak self] response in
            guard response == .OK else { return }
            MainActor.assumeIsolated { self?.attachURLs(panel.urls) }
        }
        if let window { panel.beginSheetModal(for: window, completionHandler: attach) } else { attach(panel.runModal()) }
    }

    private func attachFromPasteboard(_ board: NSPasteboard) -> Bool {
        guard sharesAll, link?.capabilities.contains(.takesFiles) == true else { return false }
        if let urls = board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL], !urls.isEmpty {
            attachURLs(urls)
            return true
        }
        if let data = board.data(forType: .png) {
            attachData(data, name: "Pasted Image.png", mime: "image/png")
            return true
        }
        if let tiff = board.data(forType: .tiff), let rep = NSBitmapImageRep(data: tiff), let png = rep.representation(using: .png, properties: [:]) {
            attachData(png, name: "Pasted Image.png", mime: "image/png")
            return true
        }
        return false
    }

    static func sanitizedAttachmentURL(id: UUID, name: String) -> URL {
        let clean = AgentPaneAttachmentStore.cleanName(name)
        return FileManager.default.temporaryDirectory.appendingPathComponent("aere-remote-att-\(id.uuidString)-\(clean)")
    }

    private func attachURLs(_ urls: [URL]) {
        for url in urls where pendingFiles.count < RemoteWire.maxSentFiles {
            let name = AgentPaneAttachmentStore.cleanName(url.lastPathComponent)
            guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isPackageKey, .fileSizeKey]),
                  values.isRegularFile == true,
                  values.isPackage != true,
                  (values.fileSize ?? 0) <= RemoteWire.maxSentFileBytes else {
                onNotice?("\(name) couldn\u{2019}t be attached.")
                continue
            }
            let mime = AgentPaneAttachmentStore.mimeType(forName: name)
            Task.detached(priority: .userInitiated) { [weak self] in
                let data = try? Data(contentsOf: url, options: .mappedIfSafe)
                guard let data, data.count <= RemoteWire.maxSentFileBytes else {
                    await MainActor.run { self?.onNotice?("\(name) couldn\u{2019}t be attached.") }
                    return
                }
                await MainActor.run { self?.attachData(data, name: name, mime: mime) }
            }
        }
    }

    private func attachData(_ data: Data, name: String, mime: String) {
        guard pendingFiles.count < RemoteWire.maxSentFiles, data.count <= RemoteWire.maxSentFileBytes else { return }
        let id = UUID()
        let cleanName = AgentPaneAttachmentStore.cleanName(name)
        let tempURL = Self.sanitizedAttachmentURL(id: id, name: cleanName)
        guard FileManager.default.createFile(atPath: tempURL.path, contents: data, attributes: [.posixPermissions: 0o600]) else { return }
        var attachment = AgentPaneAttachment(id: id, name: cleanName, mimeType: mime, byteCount: data.count, fileURL: tempURL)
        if attachment.isImage { attachment.thumbnail = NSImage(data: data) }
        pendingFiles.append(attachment)
        refreshState()
    }

    private func removePendingFile(_ id: UUID) {
        guard let index = pendingFiles.firstIndex(where: { $0.id == id }) else { return }
        let removed = pendingFiles.remove(at: index)
        try? FileManager.default.removeItem(at: removed.fileURL)
        refreshState()
    }

    private func clearPendingFiles() {
        for file in pendingFiles { try? FileManager.default.removeItem(at: file.fileURL) }
        pendingFiles = []
    }

    // MARK: Queued messages (`AgentPaneQueueView` wired to `RemoteQueueEdit`)

    /// Builds `AgentPaneQueueView` rows and a lookup table for held items from a remote chat state.
    static func queueRows(
        for state: RemoteChatState,
        sending: [(id: UUID, text: String)],
        sendingReplies: [UUID: AgentMessageReply] = [:],
        availableEntryIDs: Set<Int>? = nil
    ) -> (rows: [AgentPaneQueueView.Row], held: [Int: (item: RemoteHeld, text: String, replyTo: AgentMessageReply?)]) {
        var rows: [AgentPaneQueueView.Row] = []
        var heldLookup: [Int: (item: RemoteHeld, text: String, replyTo: AgentMessageReply?)] = [:]
        for (index, text) in state.waiting.enumerated() {
            let held: RemoteHeld? = state.held.flatMap { $0.indices.contains(index) ? $0[index] : nil }
            let rawReply: AgentMessageReply? = state.waitingReplies.flatMap { $0.indices.contains(index) ? $0[index]?.sanitized() : nil }
            let resolved = AgentMessageReply.resolveForDisplay(text: text, replyTo: rawReply)
            let targetAvailable = resolved.reply.map { reply in
                reply.isNavigable && (availableEntryIDs?.contains(reply.messageID) ?? true)
            } ?? false
            if let held {
                let rowID = held.id
                let isLossy = held.hasMore == true || text.hasSuffix(RemoteWire.clippedSuffix)
                heldLookup[rowID] = (held, text, resolved.reply)
                rows.append(AgentPaneQueueView.Row(
                    id: rowID,
                    tag: "Queued",
                    text: resolved.body,
                    files: held.files?.count ?? 0,
                    held: true,
                    canEdit: !isLossy,
                    replyTo: resolved.reply,
                    isReplyTargetAvailable: targetAvailable
                ))
            } else {
                let tag = state.held != nil ? "Sent \u{00B7} \(state.agentName) reads it next" : "Queued"
                rows.append(AgentPaneQueueView.Row(
                    id: -(index + 1),
                    tag: tag,
                    text: resolved.body,
                    files: 0,
                    held: false,
                    replyTo: resolved.reply,
                    isReplyTargetAvailable: targetAvailable
                ))
            }
        }
        for (offset, item) in sending.enumerated() {
            let safeReply = sendingReplies[item.id]?.sanitized()
            let effectiveReply = safeReply.flatMap { $0.excerpt.isEmpty ? nil : $0 }
            let targetAvailable = effectiveReply.map { reply in
                reply.isNavigable && (availableEntryIDs?.contains(reply.messageID) ?? true)
            } ?? false
            rows.append(AgentPaneQueueView.Row(
                id: -(10_000 + offset),
                tag: "Sending\u{2026}",
                text: item.text,
                files: 0,
                held: false,
                replyTo: effectiveReply,
                isReplyTargetAvailable: targetAvailable
            ))
        }
        return (rows, heldLookup)
    }

    private func sendQueuedNow(_ rowID: Int) {
        guard let entry = waitingItems[rowID] else { return }
        press { id, chat in .queue(id: id, chat: chat, item: entry.item.id, text: entry.text, .sendNow) }
    }

    static let conflictingReplyEdit = "Finish or clear your current reply before editing another reply."

    /// Applies a completed queue take-back (stripping any trusted wire reply envelope and preserving structured reply
    /// metadata) to either the visible composer (if the originating machine & chat are still shown) or the originating
    /// chat's offscreen draft without stealing focus from another chat. If the destination gained a conflicting reply
    /// target while take-back was in flight, preserves both explicit targets (`reply = nil`) instead of misattributing
    /// the taken-back text to the other reply.
    static func applyTakenBackQueueItem(
        _ rawText: String,
        reply: AgentMessageReply?,
        originMachine: UUID,
        originChat: UUID,
        sameLink: Bool,
        currentPlace: Place?,
        currentText: String,
        currentReply: AgentMessageReply?,
        drafts: inout [String: String],
        replyDrafts: inout [String: AgentMessageReply]
    ) -> (updatedCurrentText: String?, updatedCurrentReply: AgentMessageReply?, shouldFocus: Bool) {
        let safeReply: AgentMessageReply? = reply.flatMap {
            let safe = $0.sanitized()
            return safe.excerpt.isEmpty ? nil : safe
        }
        let text = AgentMessageReply.displayText(from: rawText, replyTo: safeReply)
        if sameLink, currentPlace?.machine == originMachine, currentPlace?.chat == originChat {
            if let safeReply, let existingReply = currentReply, safeReply.conflicts(with: existingReply) {
                let merged = AgentMessageReply.mergedConflictingDraft(
                    takenBody: text, takenReply: safeReply,
                    existingBody: currentText, existingReply: existingReply
                )
                return (merged, nil, true)
            }
            let next = currentText.isEmpty ? text : text + "\n" + currentText
            return (next, currentReply ?? safeReply, true)
        }
        let key = draftKey(machine: originMachine, id: originChat)
        let existing = drafts[key] ?? ""
        if let safeReply, let existingReply = replyDrafts[key], safeReply.conflicts(with: existingReply) {
            drafts[key] = AgentMessageReply.mergedConflictingDraft(
                takenBody: text, takenReply: safeReply,
                existingBody: existing, existingReply: existingReply
            )
            replyDrafts[key] = nil
            return (nil, nil, false)
        }
        drafts[key] = existing.isEmpty ? text : text + "\n" + existing
        if let safeReply, replyDrafts[key] == nil { replyDrafts[key] = safeReply }
        return (nil, nil, false)
    }

    static func applyTakenBackQueueText(
        _ text: String,
        originMachine: UUID,
        originChat: UUID,
        sameLink: Bool,
        currentPlace: Place?,
        currentText: String,
        drafts: inout [String: String]
    ) -> (updatedCurrentText: String?, shouldFocus: Bool) {
        var unusedReplies: [String: AgentMessageReply] = [:]
        let result = applyTakenBackQueueItem(
            text,
            reply: nil,
            originMachine: originMachine,
            originChat: originChat,
            sameLink: sameLink,
            currentPlace: currentPlace,
            currentText: currentText,
            currentReply: nil,
            drafts: &drafts,
            replyDrafts: &unusedReplies
        )
        return (result.updatedCurrentText, result.shouldFocus)
    }

    private func editQueued(_ rowID: Int) {
        guard let entry = waitingItems[rowID], let origin = place, let originChat = origin.chat, let originLink = link else { return }
        let isLossy = entry.item.hasMore == true || entry.text.hasSuffix(RemoteWire.clippedSuffix)
        guard !isLossy else {
            NSSound.beep()
            return
        }
        guard entry.replyTo?.conflicts(with: composerCard.replyTo) != true else {
            NSSound.beep()
            onNotice?(Self.conflictingReplyEdit)
            return
        }
        originLink.press({ id in .queue(id: id, chat: originChat, item: entry.item.id, text: entry.text, .takeBack) }) { [weak self] problem in
            if let problem {
                self?.onNotice?(problem)
                return
            }
            guard let self else { return }
            let result = Self.applyTakenBackQueueItem(
                entry.text,
                reply: entry.replyTo,
                originMachine: origin.machine,
                originChat: originChat,
                sameLink: self.link === originLink,
                currentPlace: self.place,
                currentText: self.composerCard.textView.string,
                currentReply: self.composerCard.replyTo,
                drafts: &self.drafts,
                replyDrafts: &self.replyDrafts
            )
            if let updated = result.updatedCurrentText {
                self.composerCard.textView.string = updated
                self.composerCard.replyTo = result.updatedCurrentReply
                self.composerCard.textView.didChangeText()
                self.composerCard.needsLayout = true
            }
            if result.shouldFocus {
                self.focus()
            }
        }
    }

    private func removeQueued(_ rowID: Int) {
        guard let entry = waitingItems[rowID] else { return }
        press { id, chat in .queue(id: id, chat: chat, item: entry.item.id, text: entry.text, .remove) }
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

    /// Eligibility check for exposing "Always allow in this project" on remote Mac-to-Mac permission cards.
    /// Mirrors `PhoneAsk` safety guards: requires explicit host advertisement (`offersAlways == true`), complete
    /// non-truncated payloads, non-plan/non-question/non-held/non-machine requests, an `allow_once` option, and no reserved ID collision.
    static func offersAlwaysInProject(for ask: RemoteAsk, request: AgentChatPermissionRequest) -> Bool {
        ask.offersAlways == true
            && ask.question == nil
            && request.question == nil
            && ask.tool.plan == nil
            && request.toolCall.plan == nil
            && ask.tool.isCut != true
            && !request.toolCall.isInputCut
            && !request.toolCall.areChangesCut
            && ask.isHeld != true
            && !request.isHeld
            && ask.machine == nil
            && request.machine == nil
            && !request.options.contains(where: { $0.id == RemoteAsk.alwaysInProjectID })
            && request.options.contains(where: { $0.kind == "allow_once" })
    }

    private func refreshCard() {
        guard let state = shown?.state, let ask = state.ask, isOn else { return setCard(nil) }
        // The same question keeps its card (draft, picks, expansion state); refresh only its linked artifact chip.
        if card?.request.id == ask.id {
            refreshActiveQuestionArtifact()
            return
        }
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
            let originProject = place?.project
            let originChat = place?.chat
            let linked = questionArtifact(for: question)
            let originThread = questionThreadTitle()
            let asked = AgentPaneQuestionCard(request: request, question: question, agentName: state.agentName,
                                              logo: AgentBrandLogo.forAgent(state.agent),
                                              linkedArtifact: linked,
                                              threadTitle: originThread)
            asked.holdsTurn = ask.holdsTurn ?? true
            asked.onMove = { [weak self] way, _ in self?.answer(id) { press, chat in .move(id: press, chat: chat, request: id, back: way == .back) } }
            asked.onStop = { [weak self] in self?.stopPressed() }
            asked.onOpenArtifact = { [weak self] artifactID in
                self?.openQuestionArtifact(artifactID, in: originProject, fallbackTitle: linked?.title)
            }
            asked.onViewThread = { [weak self] in
                guard let originChat else { return }
                self?.openQuestionThread(originChat, in: originProject)
            }
            asked.onHeightChange = { [weak self] in
                self?.needsLayout = true
                self?.superview?.needsLayout = true
            }
            asked.onWords = { [weak self] words in
                self?.cue.answered(yes: true)
                self?.answer(id) { press, chat in .answer(id: press, chat: chat, request: id, option: nil, words: words) }
            }
            new = asked
        } else {
            let offersAlways = Self.offersAlwaysInProject(for: ask, request: request)
            new = AgentPanePermissionCard(request: request, agentName: state.agentName,
                                          alwaysInProject: offersAlways ? "Always allow in this project" : nil)
            new.planView?.markdown.onOpenLink = { [weak self] url in self?.openLink(url) }
            new.onAlwaysInProject = { [weak self] in
                self?.cue.answered(yes: true)
                self?.answer(id) { press, chat in .answer(id: press, chat: chat, request: id, option: RemoteAsk.alwaysInProjectID, words: nil) }
            }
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
        closeMenu()
        let raw = composerCard.textView.string.trimmingCharacters(in: .whitespacesAndNewlines)
        let filesToSend = pendingFiles
        let reply = composerCard.replyTo
        let baseText = raw.isEmpty && !filesToSend.isEmpty ? RemoteWire.filesOnly(filesToSend.count) : raw
        let text = reply?.formattedMessage(baseText) ?? baseText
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
        sending.append((mine, baseText))
        if let reply = reply?.sanitized() { sendingReplies[mine] = reply }
        composerCard.textView.string = ""
        composerCard.replyTo = nil
        composerCard.textView.didChangeText()
        cue.sent()

        let folder = folder?.path, agent = agent?.kind, asked = shown?.state.ask?.id ?? ""
        let stagedAgent = pendingNextAgent
        let stagedPicks = pendingPicks
        let stagedIsSure = pendingIsSure
        let stagedFolders = pendingFolders
        let setup: RemoteChatSetup? = (!stagedPicks.isEmpty || place.goesOnFrom != nil || !stagedFolders.isEmpty || stagedIsSure)
            ? RemoteChatSetup(picks: stagedPicks, goesOnFrom: place.goesOnFrom, isSure: stagedIsSure ? true : nil, folders: stagedFolders.isEmpty ? nil : stagedFolders)
            : nil
        let next: RemoteNextAgent? = stagedAgent.map { RemoteNextAgent(agent: $0.kind, picks: stagedPicks, isSure: stagedIsSure ? true : nil) }
        pendingFiles = []
        refreshState()
        transcript.scrollToBottom()

        func finishSend(fileIDs: [UUID]?) {
            link.press({
                if place.isNew, let chat = place.chat {
                    return .newChat(id: $0, chat: chat, folder: folder, agent: agent, text: text, setup: setup, files: fileIDs)
                }
                return .send(id: $0, project: place.project, chat: place.chat, text: text, files: fileIDs, next: next, asked: asked, replyTo: reply)
            }) { [weak self] problem in
                guard let self else {
                    for file in filesToSend { try? FileManager.default.removeItem(at: file.fileURL) }
                    return
                }
                if problem == nil {
                    for file in filesToSend { try? FileManager.default.removeItem(at: file.fileURL) }
                    if place.isNew, let chat = place.chat { self.onStarted?(chat) }
                    if self.pendingNextAgent == stagedAgent {
                        self.pendingNextAgent = nil
                        self.pendingPicks = [:]
                        self.pendingIsSure = false
                    }
                }
                if let problem {
                    self.onNotice?(problem)
                    self.restoreFailedSend(raw: raw, reply: reply, files: filesToSend, origin: place, sendID: mine)
                } else {
                    self.sending.removeAll { $0.id == mine }
                    self.sendingReplies[mine] = nil
                    self.refreshState()
                }
            }
        }

        if filesToSend.isEmpty {
            finishSend(fileIDs: nil)
        } else {
            uploadPendingFiles(raw: raw, reply: reply, filesToSend: filesToSend, origin: place, link: link, sendID: mine, onUploaded: finishSend)
        }
    }

    func uploadPendingFiles(
        raw: String,
        reply: AgentMessageReply?,
        filesToSend: [AgentPaneAttachment],
        origin: Place,
        link: RemoteMachineLink?,
        sendID: UUID,
        onUploaded: @escaping ([UUID]) -> Void
    ) {
        func uploadNext(_ index: Int, uploaded: [UUID]) {
            guard index < filesToSend.count else { return onUploaded(uploaded) }
            let file = filesToSend[index]
            Task.detached(priority: .userInitiated) { [weak self] in
                let data = try? Data(contentsOf: file.fileURL, options: .mappedIfSafe)
                await MainActor.run {
                    guard let self else {
                        for file in filesToSend { try? FileManager.default.removeItem(at: file.fileURL) }
                        return
                    }
                    guard let data, data.count <= RemoteWire.maxSentFileBytes else {
                        self.onNotice?("Couldn\u{2019}t read \(file.name).")
                        self.restoreFailedSend(raw: raw, reply: reply, files: filesToSend, origin: origin, sendID: sendID)
                        return
                    }
                    let done: (String?) -> Void = { [weak self] problem in
                        guard let self else {
                            for file in filesToSend { try? FileManager.default.removeItem(at: file.fileURL) }
                            return
                        }
                        if let problem {
                            self.onNotice?(problem)
                            self.restoreFailedSend(raw: raw, reply: reply, files: filesToSend, origin: origin, sendID: sendID)
                        } else {
                            uploadNext(index + 1, uploaded: uploaded + [file.id])
                        }
                    }
                    if let uploadOverride = self.uploadOverride {
                        uploadOverride(data, file.name, file.id, done)
                    } else if let link {
                        link.uploadFile(data, name: file.name, fileID: file.id, done: done)
                    } else {
                        done("That Mac isn\u{2019}t connected.")
                    }
                }
            }
        }
        uploadNext(0, uploaded: [])
    }

    /// Stable conversation identity ignoring transient link replacements (recognizes predecessor machine IDs too).
    static func isSameConversation(_ current: Place?, as origin: Place) -> Bool {
        guard let current else { return false }
        let machines = [current.machine] + RemoteMachines.shared.predecessors(of: current.machine)
        guard machines.contains(origin.machine) else { return false }
        return current.project == origin.project
            && current.isCoordinator == origin.isCoordinator
            && (origin.chat == nil || current.chat == origin.chat)
    }

    /// Shared destination-aware restore decision for both definitive send failures and failed attachment uploads.
    /// Uses stable conversation identity so a replaced link on the same open conversation merges into the active
    /// composer instead of writing under the key exit would overwrite.
    static func restoreUnsent(
        raw: String,
        reply: AgentMessageReply?,
        files: [AgentPaneAttachment],
        origin: Place,
        currentPlace: Place?,
        currentText: String,
        currentReply: AgentMessageReply?,
        currentFiles: [AgentPaneAttachment],
        drafts: inout [String: String],
        replyDrafts: inout [String: AgentMessageReply],
        fileDrafts: inout [String: [AgentPaneAttachment]]
    ) -> (isHere: Bool, text: String?, reply: AgentMessageReply?, files: [AgentPaneAttachment]?) {
        if isSameConversation(currentPlace, as: origin) {
            let nextText = [raw, currentText].filter { !$0.isEmpty }.joined(separator: "\n")
            let nextReply = currentReply ?? reply
            let nextFiles = files.isEmpty ? nil : files + currentFiles
            return (true, nextText, nextReply, nextFiles)
        }
        let key = draftKey(machine: origin.machine, id: origin.chat ?? origin.project)
        drafts[key] = [raw, drafts[key] ?? ""].filter { !$0.isEmpty }.joined(separator: "\n")
        if let reply, replyDrafts[key] == nil { replyDrafts[key] = reply }
        if !files.isEmpty {
            var existing = fileDrafts[key] ?? []
            existing.insert(contentsOf: files, at: 0)
            fileDrafts[key] = existing
        }
        return (false, nil, nil, nil)
    }

    func restoreFailedSend(
        raw: String,
        reply: AgentMessageReply?,
        files: [AgentPaneAttachment],
        origin: Place,
        sendID: UUID? = nil
    ) {
        if let sendID {
            sending.removeAll { $0.id == sendID }
            sendingReplies[sendID] = nil
        }
        let restored = Self.restoreUnsent(
            raw: raw,
            reply: reply,
            files: files,
            origin: origin,
            currentPlace: place,
            currentText: composerCard.textView.string,
            currentReply: composerCard.replyTo,
            currentFiles: pendingFiles,
            drafts: &drafts,
            replyDrafts: &replyDrafts,
            fileDrafts: &fileDrafts
        )
        if restored.isHere {
            if let text = restored.text { composerCard.textView.string = text }
            composerCard.replyTo = restored.reply
            if let files = restored.files { pendingFiles = files }
        }
        refreshState()
    }

    /// (Agents on other machines) What its agent works on, for the page's header.
    var machines: [RemoteChatMachine] { shown?.state.machines ?? [] }
    var onMachines: (([RemoteChatMachine]) -> Void)?
    private var saidMachines: [RemoteChatMachine] = []
    func stopWork(on machine: UUID) { press { id, chat in .stopWork(id: id, chat: chat, machine: machine) } }

    @objc private func stopPressed() {
        guard isOn, place?.chat != nil, link != nil else { return }
        cue.stopped()
        press { id, chat in .stop(id: id, chat: chat) }
    }

    private func questionArtifactCandidates() -> [AgentQuestionArtifact] {
        guard let link, let project = place?.project else { return [] }
        return (link.artifacts[project] ?? []).map {
            AgentQuestionArtifact(id: $0.id, number: $0.number, title: $0.title, kind: $0.kind, version: $0.version)
        }
    }

    private func sameTurnArtifactID() -> UUID? {
        Self.sameTurnArtifactID(in: entries)
    }

    /// Returns the most recent non-refused artifact card UUID created or updated in the current turn of `entries`.
    /// Delegates to `AgentQuestionReferences.sameTurnArtifactID(in:startsTurn:artifactID:)` so Mac and iOS share one scan.
    static func sameTurnArtifactID(in entries: [AgentPaneEntry]) -> UUID? {
        AgentQuestionReferences.sameTurnArtifactID(
            in: entries,
            startsTurn: { entry in
                if case .user = entry.kind { return !entry.joinedTurn && entry.from != RemoteEntry.cardAnswers }
                return false
            },
            artifactID: { entry in
                guard case .card(let row) = entry.kind,
                      case .artifact(let artifact) = row.kind,
                      artifact.state != .refused else { return nil }
                return artifact.artifact
            }
        )
    }

    private func questionArtifact(for question: AgentChatQuestion) -> AgentQuestionArtifact? {
        AgentQuestionReferences.linkedArtifact(for: question, in: questionArtifactCandidates(), fallbackID: sameTurnArtifactID())
    }

    private func refreshActiveQuestionArtifact() {
        guard let active = card as? AgentPaneQuestionCard,
              let ask = shown?.state.ask,
              let question = ask.question,
              active.request.id == ask.id else { return }
        active.setLinkedArtifact(questionArtifact(for: question))
    }

    private func questionThreadTitle() -> String? {
        guard let place, let chatID = place.chat, !place.isCoordinator, !place.isPlain, let link else { return nil }
        guard let thread = link.project(place.project)?.threads.first(where: { $0.id == chatID }) else { return nil }
        let parts = [thread.label, thread.title]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// Revalidates artifact membership against the originating remote host and project before opening.
    private func openQuestionArtifact(_ id: UUID, in originProject: UUID?, fallbackTitle: String?) {
        guard let link, let originProject, place?.project == originProject,
              let item = (link.artifacts[originProject] ?? []).first(where: { $0.id == id }) else {
            onNotice?("That artifact isn\u{2019}t available here any more.")
            return
        }
        if let onOpenArtifact {
            onOpenArtifact(item.id, item.title.isEmpty ? fallbackTitle : item.title)
        } else {
            onNotice?("That is on \(link.name). Open it there.")
        }
    }

    /// Revalidates thread membership against the originating remote host and project before navigating.
    private func openQuestionThread(_ chatID: UUID, in originProject: UUID?) {
        guard let link, let originProject, originProject != RemoteWire.noProject, place?.project == originProject,
              let project = link.project(originProject),
              project.threads.contains(where: { $0.id == chatID }) || project.coordinator?.id == chatID else {
            onNotice?("That thread isn\u{2019}t available here any more.")
            return
        }
        onOpenThread?(chatID)
    }

    private func pressed(_ card: AgentPaneCard, _ action: String) {
        func open(_ thread: UUID?) { if let thread { onOpenThread?(thread) } }
        func send() { press { id, chat in .card(id: id, chat: chat, card: card.id, action: action, words: nil) } }
        switch card.kind {
        case .permission(let thread, _, _, _, _, _, _):
            ["allowOnce", "allowAlways", "deny"].contains(action) ? send() : open(thread)
        case .question(let thread, _, _, _, _):
            if action.hasPrefix("openArtifact."), let artifactID = UUID(uuidString: String(action.dropFirst("openArtifact.".count))) {
                openQuestionArtifact(artifactID, in: place?.project, fallbackTitle: nil)
            } else if action.hasPrefix("choice.") || action == AgentChatQuestion.skipID {
                send()
            } else {
                openQuestionThread(thread, in: place?.project)
            }
        case .plan: send()
        case .projectServers: if action == "use" || action == "decline" { send() }
        case .projectChange: if action == RemoteCard.undo { send() }
        case .away:
            if action.hasPrefix(AwaySummaryRow.threadAction) { open(UUID(uuidString: String(action.dropFirst(AwaySummaryRow.threadAction.count)))) }
        case .artifact(let item):
            if let artifactID = item.artifact, let onOpenArtifact { onOpenArtifact(artifactID, item.title) } else { onNotice?("That is on \(link?.name ?? "the other Mac"). Open it there.") }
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
        composerCard.offersSendWhileRunning = composerCard.isTurnRunning && (!composerCard.textView.string.isEmpty || !pendingFiles.isEmpty)
        composerCard.needsLayout = true
        needsLayout = true
        cue.typed()
        lookedAt()
        if sharesAll, !matchingCommands().isEmpty {
            reopenMenu("commands")
        } else if openMenuName == "commands" {
            closeMenu()
        }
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
            bottom -= height + ChatColumn.gap
        }
        let fieldWidth = width - AereTheme.compactShadowOffset
        let queueHeight = queueView.height(forWidth: width)
        queueView.isHidden = queueHeight == 0
        if queueHeight > 0 {
            queueView.frame = NSRect(x: x, y: bottom - queueHeight, width: fieldWidth, height: queueHeight)
            bottom -= queueHeight + ChatColumn.gap
        }
        if let card {
            card.frame = card.frame(over: NSRect(x: x, y: 0, width: width, height: bottom))
            bottom = card.frame.minY
        }
        // The chat goes on behind Cue, down to what he looks over.
        let edge = card.map { $0.frame.minY + $0.sheetRect.minY } ?? (queueHeight > 0 ? queueView.frame.minY : composerCard.isHidden ? nil : composerCard.frame.minY)
        // (The box of a closed chat is see-through.)
        let behind = edge == nil || (card == nil && queueHeight == 0 && composerCard.isArchivedOff) ? 0 : AgentPaneTranscriptView.behind
        let end = (edge ?? bottom) + behind
        placeCue(x: x + 54, sides: x...x + max(0, fieldWidth), bottom: &bottom)
        transcript.column = .init(x: x, width: width)
        transcript.place(NSRect(x: 0, y: 0, width: bounds.width, height: max(0, end)), foot: max(0, end - bottom), behind: behind)
        let lines = AgentPaneRowView.textHeight(emptyLabel, width: min(width, 380))
        emptyLabel.frame = NSRect(x: floor((bounds.width - min(width, 380)) / 2), y: max(12, bottom * 0.4), width: min(width, 380), height: lines)
        if popUpMenu != nil { placeMenu() }
    }
}
