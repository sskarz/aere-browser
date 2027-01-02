//
//  AgentPaneController.swift
//  Aere Browser
//
//  (M18 Phase 5, pane-ui) One browser window's Agent pane: opening / closing it (⇧⌘A, View ▸ Agent Pane, the Command
//  Bar, the monitor's Expand / Take over), the chat it holds, the composer (files from + / ⌘U / paste / drop, a picked
//  selection, the model and options menus), the permission card, Esc, and other agents' sessions as condensed rows.
//  (2026-12-12) Pages the agent works on are tabs in this window's sidebar (marked as the agent's), not a Watch tab in
//  the pane. The chat can also be a tab of its own (full width, `openAsTab`), reopens the last chat where it left off
//  (`AgentPaneLastChat`), and lists the agent's own earlier chats (the history button; the agent lists them, not Aere).
//
//  Rules: a private window has no pane (refused with a page notice); nothing starts until the pane is open; with Agents
//  off the pane only says so; closing the chat, the pane or the window, or turning Agents off, closes the agent's
//  process, revokes its MCP key and closes its session.
//
//  (Agents redesign PR 2, "the agent is a chip") There is no agent chooser. With no chat on screen the pane starts a new
//  chat with the agent used last (else the first ready one, in the roster's order) and shows it as the new chat box:
//  "What should we work on?", the composer with its chips (agent, model, and where it works) and "Recent" under it.
//  The agent chip's menu lists only agents ready to chat; picking another before the first message swaps the agent,
//  after it continues in a new chat that gets a short summary of this one (Hand to's note, sent as Aere's own visible
//  first message). With no agent ready the box says so in one line that opens Settings ▸ AI Agents: setting agents up
//  and signing in happen only there (and in onboarding).
//

import AereAgentKit
import AppKit
import Foundation
import UniformTypeIdentifiers
import WebKit

@MainActor
final class AgentPaneController {
    private(set) weak var browser: BrowserWindowController?
    private(set) var view: AgentPaneView?
    /// (Project Spaces, step 1) Every chat of this window, oldest first. They keep working while another is on screen
    /// (and while the pane is put away); idle ones rest.
    private(set) var chats: [AgentPaneChat] = []
    /// The chat on screen (nil: the agent picker, for a new chat).
    private(set) var chat: AgentPaneChat? {
        didSet { if chat !== oldValue { draftFollowsChat(from: oldValue) } }
    }
    /// Chats of one window whose agents' programs run at once. A window holds any number: past this the idle ones used
    /// longest ago go to sleep (`makeRoom`).
    static var maxAwake = 8
    /// (Agents redesign PR 4) The next chat box on a project's page is a thread (its + was pressed), not the coordinator.
    var threadBoxRequested = false
    /// (PR 4) Card buttons pressed (tests).
    var cardActions = 0
    /// (Project Spaces, step 1) Where the next chat works (the picker's "Work in").
    private(set) var nextWorkplace: AgentChatWorkplace = .none
    /// What the picker found out about its folder (a git project, a plain folder, no git).
    private var nextFolderKind: AgentWorktrees.FolderKind?
    private var folderCheckGeneration = 0
    /// (Project Spaces, step 2) The project Space whose folder the picker shows (nil: an ordinary Space's).
    private var pickerProjectSpaceID: UUID?
    /// The project folder the picker was set to for `pickerProjectSpaceID` (a changed folder shows again).
    private var pickerProjectFolder: URL?
    /// (Nightly review B1) And that folder's copy mode (a mode changed in Folders… shows again too).
    private var pickerProjectMode: AereProject.Folder.Mode?
    private(set) var chipsOn: Set<AgentPaneChipKind> = []
    /// Text picked on a page with the selection popup's agent button, sent with the next message.
    private(set) var pickedSelection: AgentPanePickedSelection?
    private var pickedPart: AgentPanePickedPart?
    private var onDropPart: (() -> Void)?
    /// (2026-12-12) The chat is a tab of the window (full width) instead of beside the page.
    private(set) var isInTab = false
    /// (Project Spaces "Flip side") The chat fills the window because a project's Agents side asked for it (the "desk"),
    /// not because the person placed it as a tab: where the pane opens next time is unchanged, and leaving the Agents
    /// side puts it away.
    private(set) var isDesk = false
    /// The desk took the chat from beside the page: leaving the Agents side puts it back there (not away).
    private var deskWasBeside = false
    /// (2026-12-17) Leaving the desk puts the pane back beside the page (it was open there before the desk took it).
    var returnsBesideWhenLeavingDesk: Bool { deskWasBeside }
    /// (2026-12-16) The desk took a chat the person has as a tab: leaving the Agents side makes it that tab again.
    private var deskWasTab = false
    /// (2026-12-16, review) The chat the person had beside the page (or as a tab) when the desk took the pane: it is the
    /// one there again afterwards, not the project's coordinator.
    private weak var chatBeforeDesk: AgentPaneChat?
    /// The desk came up by itself with its Space's chat (`openAsDesk(for:)`): the chat the pane had always comes back.
    private var deskSwappedChat = false
    /// The Space `chatBeforeDesk` was used in, from before the desk came up by itself.
    private var spaceBeforeDesk: UUID?
    /// The Space the person last opened the pane in beside a page, and the chat it opened with.
    private var openedBeside: (space: UUID, chat: DeskChat)?
    private struct DeskChat { weak var chat: AgentPaneChat? }
    /// The plain chat each Space showed last in this window: on its Agents side, or beside a page when the pane was closed or the Space left.
    private var deskChats: [UUID: DeskChat] = [:]
    /// (Agents redesign PR 2) What detection found last (every agent the pane knows), and the ones ready to chat.
    var knownChoices: [AgentPaneAgentChoice] = []
    /// (Tests) As after a relaunch: the agents aren't known until they are looked for again.
    func forgetChoicesForTests() { knownChoices = [] }
    /// The agents ready to chat (roster order): the detected ones, minus any that just said they aren't signed in
    /// (until Settings ▸ AI Agents is opened, or a chat with it starts).
    var readyChoices: [AgentPaneAgentChoice] { AgentPaneAgentPicking.ready(host?.knownChoices ?? knownChoices, signedOut: AgentPaneSignInMemory.load()) }
    /// Detection answered at least once since the pane opened (before that the box shows no "no agent" line).
    private(set) var choicesLoaded = false
    /// What the pane knows of the agents is on its way (first asked for, or asked for again).
    private var isLookingForAgents: Bool { !choicesLoaded || appliedChoices != choicesGeneration }
    /// (2026-12-24) A saved chat clicked while the agents are still looked for (just after a launch): it opens when they are
    /// known. An empty new chat used to open in its place.
    private(set) var chatOnItsWay: AgentPaneLastChat? {
        didSet { if chatOnItsWay != oldValue, chat == nil { draftFollowsChat(from: nil) } }
    }
    /// Chats `startChat` is still preparing (a project's folder, "Work in" looking at its folder): no second start.
    private var pendingStarts = 0
    /// The pane is closing: nothing starts by itself.
    private var isClosing = false
    /// The agent's earlier chats listed in the history menu (menu row id → the chat).
    private var historyRows: [String: AgentChatSessionSummary] = [:]
    private var historyPage: AgentChatSessionPage?
    private var historyError: String?
    private var historyLoading = false
    /// (History fix) The menu waits for the chat to wake or start: armed once, with its own time limit.
    private var historyWaitArmed = false
    /// "Show more" was pressed while the chat wasn't ready: the next page loads once it is.
    private var historyMorePending = false
    /// Bumped by every load and every reset, so a late answer for an earlier chat is dropped.
    private var historyGeneration = 0
    private var externalRows: [AgentSessionID: AgentPaneExternalRow] = [:]
    private var externalHistory: [AgentSessionID: [String]] = [:]
    private var nextExternalIndex = 0
    private var observers: [NSObjectProtocol] = []
    private var statusTimer: Timer?
    private var isSending = false
    private var choicesGeneration = 0

    // Counters (tests).
    private(set) var refusedOpens = 0
    private(set) var sentMessages = 0
    private(set) var escCancels = 0

    init(browser: BrowserWindowController) {
        self.browser = browser
        isThreadPane = false
        Self.register(self)
    }

    // MARK: The thread pane (project page like Claude Projects, 2026-12-16)

    /// This controller is a window's thread pane: it shows one project thread, held by `host`'s `chats`, in the threads
    /// panel, beside the coordinator's chat. It has a view and a composer of its own and never holds, starts or ends a
    /// chat itself (its host does). It isn't in `all`.
    let isThreadPane: Bool
    private(set) weak var host: AgentPaneController?
    /// The window pane's thread pane (made when a thread first opens in the panel).
    private(set) var threadPane: AgentPaneController?
    /// What was typed for a thread and not sent, kept while another thread is open.
    private var drafts: [UUID: String] = [:]

    private init(threadPaneOf host: AgentPaneController) {
        browser = host.browser
        self.host = host
        isThreadPane = true
    }

    private var madeThreadPane: AgentPaneController {
        if let threadPane { return threadPane }
        let made = AgentPaneController(threadPaneOf: self)
        threadPane = made
        return made
    }

    /// The thread open in the panel (nil: the list).
    var panelThread: AgentPaneChat? { isThreadPane ? chat : threadPane?.chat }

    /// Puts `thread` (one of this pane's chats) in the thread pane; nil closes it. The coordinator's chat, its composer and
    /// its focus are untouched, and nothing starts or wakes.
    func setPanelThread(_ thread: AgentPaneChat?) {
        guard !isThreadPane else { return }
        guard let thread else {
            threadPane?.showThread(nil)
            return
        }
        guard chats.contains(where: { $0 === thread }) else { return }
        watchFocus()
        let pane = madeThreadPane
        // (2026-12-22) What was typed for it on the chat side goes along.
        if pane.chat !== thread, !thread.isNewChat, let typed = takeDraft(of: thread) {
            pane.drafts[thread.projectKey] = [pane.drafts[thread.projectKey], typed].compactMap { $0 }.joined(separator: "\n\n")
        }
        pane.showThread(thread)
    }

    private func showThread(_ thread: AgentPaneChat?) {
        guard thread !== chat else { return }
        let old = chat
        // (Review) It leaves for the window's own pane ("Open in a Tab"): the same chat goes on there, with what was typed.
        let isMoving = old != nil && host?.chat === old
        if let old, let pane = view {
            let typed = pane.composer.string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : pane.composer.string
            if isMoving, let composer = host?.view?.composer, composer.string.isEmpty {
                drafts[old.projectKey] = nil
                host?.fillBox(typed)
            } else if isMoving {
                drafts[old.projectKey] = typed
            } else if old.isNewChat { keepUnsent(typed, of: old) } else { drafts[old.projectKey] = typed }
        }
        chat = thread
        // (Review) A thread nobody wrote in has no row to come back to: it ends when it leaves the panel, as an empty new
        // chat does. A saved one that was only read goes back to being saved (its agent needn't run).
        // So does one resolved while it was read: it only stayed to be read.
        if let old, !isMoving, old.phase != .closed, Self.endsWhenLeft(old) { host?.closeChat(old, ask: false, reselect: false) }
        view?.closeMenu()
        if let view { replaceCard(with: nil, in: view) }
        view?.transcript.setWorking(nil)
        statusTimer?.invalidate()
        statusTimer = nil
        guard let thread else {
            stopObserving()
            return
        }
        let pane = view ?? makeThreadView()
        view = pane
        choicesLoaded = true
        startObserving()
        if thread.isNewChat, host?.isOpeningSavedChat != true { takeUnsent(for: thread) }
        fillBox(drafts[thread.projectKey])
        pane.composerDidChange()
        refreshAll()
        if thread.isOnScreen() { thread.markSeen() }
    }

    /// A thread with nothing to keep it among the window's chats once it leaves the panel: empty, only read, or resolved
    /// and at rest with nothing on its way.
    private static func endsWhenLeft(_ thread: AgentPaneChat) -> Bool {
        thread.isNewChat || thread.wasOnlyRead
            || (thread.phase == .resting && !thread.hasMessageWaiting && thread.attachments.pending.isEmpty && ProjectCoordinator.isResolved(thread))
    }

    /// (Review) What was typed or added in a project's empty thread that went away unsent (‹, another thread opened, another
    /// agent picked): the project's next empty thread has it, never another thread.
    private var unsent: [UUID: (words: String?, files: AgentPaneCarriedFiles?)] = [:]

    private func keepUnsent(_ words: String?, of thread: AgentPaneChat) {
        guard let project = thread.projectSpaceID else { return }
        let files = thread.phase == .closed ? nil : thread.attachments.handOverPending()
        guard words != nil || files != nil else { return }
        unsent.removeValue(forKey: project)?.files?.discard()
        unsent[project] = (words, files)
    }

    private func takeUnsent(for thread: AgentPaneChat) {
        guard let project = thread.projectSpaceID, let kept = unsent.removeValue(forKey: project) else { return }
        drafts[thread.projectKey] = kept.words
        kept.files.map(thread.attachments.adopt)
    }

    private func dropUnsent() {
        unsent.values.forEach { $0.files?.discard() }
        unsent = [:]
    }

    // MARK: What is typed and not sent (2026-12-22, `AgentPaneDrafts`; the thread pane has its own, above)

    private let kept = AgentPaneDrafts()
    /// Words or files that wait for a box to come back, or stand in one (a chat's page is out of the window while a tab shows).
    var keepsUnsentWords: Bool {
        func isTyped(_ pane: AgentPaneController) -> Bool { pane.view.flatMap { AgentPaneDrafts.draft($0.composer.string) } != nil }
        guard kept.isEmpty, !isTyped(self) else { return true }
        guard let panel = threadPane else { return false }
        // (Those of the thread that is open are in its box.)
        return isTyped(panel) || !panel.unsent.isEmpty || panel.drafts.keys.contains { $0 != panel.chat?.projectKey }
    }
    /// Whose words the box holds now.
    private var draftPlace = AgentPaneDraftPlace.box(.newChat(project: nil))
    /// Try again is starting a chat its own words go to: it isn't the new chat box, whose waiting words and files stay put.
    private var isTryingAgain = false
    /// The box was made again and is still without the words kept for it.
    private var boxIsNew = true

    /// Where what is typed for `chat` belongs (nil: the page before its chat is there).
    private func draftHome(of chat: AgentPaneChat?) -> AgentPaneDraftPlace {
        if let chat {
            if chat.isCoordinator, let project = chat.projectSpaceID { return .box(.coordinator(project: project)) }
            return chat.isNewChat && !isTryingAgain ? .box(.newChat(project: chat.projectSpaceID)) : .chat(chat)
        }
        if let chatOnItsWay { return .box(.opening(chatOnItsWay.sessionID)) }
        guard let project = currentProjectSpaceID, !threadBoxRequested else { return .box(.newChat(project: currentProjectSpaceID)) }
        return .box(.coordinator(project: project))
    }

    /// Another chat is on screen: the box's words stay with the one they were typed for, and this one's come back. (They
    /// used to stay in the box, so words meant for one chat went to another.)
    private func draftFollowsChat(from old: AgentPaneChat?) {
        guard !isThreadPane else { return }
        // (A chat that ended says no longer what it was: `closeChat` noted it.)
        let from = old.flatMap { $0.phase == .closed ? nil : draftHome(of: $0) } ?? draftPlace
        let to = draftHome(of: chat)
        draftPlace = to
        if from != to, !boxIsNew, let pane = view {
            kept.keep(pane.composer.string, in: from)
            fillBox(takeKept(to, for: chat))
        }
        // (Review) An empty box left open behind another chat: its files go with its words (`closeChat` does it for one
        // that ends).
        if from != to, case .box(let box) = from, let old, old.isNewChat || old.isNewCoordinatorBox, threadPane?.chat !== old,
           chats.contains(where: { $0 === old }) {
            kept.keep(old.attachments.handOverPending(), in: box)
            kept.keepFolders(of: old, in: box)
        }
        if let chat, chat.isNewChat || chat.isNewCoordinatorBox, case .box(let box) = to {
            kept.takeFiles(box).forEach(chat.attachments.adopt)
            let folders = kept.takeFolders(box)
            if chat.addedFolders.isEmpty, !folders.isEmpty { chat.startWith(folders) }
        }
    }

    /// The words kept for `place`, `chat`'s. Some may have been put by elsewhere: with the chat itself (its first message
    /// waited then, and its agent never started, so it is a new chat again), or by the panel (a thread left there, that opens
    /// here now).
    private func takeKept(_ place: AgentPaneDraftPlace, for chat: AgentPaneChat?) -> String? {
        var words = [kept.take(place)]
        if let chat {
            words.append(kept.take(.chat(chat)))
            if let panel = threadPane, panel.chat !== chat { words.append(panel.drafts.removeValue(forKey: chat.projectKey)) }
        }
        let all = words.compactMap { $0 }
        return all.isEmpty ? nil : all.joined(separator: "\n\n")
    }

    /// The box is about to go (the pane is put away): its words wait for the next one.
    private func putDraftBy() {
        guard !isThreadPane, !boxIsNew, let pane = view else { return }
        kept.keep(pane.composer.string, in: chat.map { draftHome(of: $0) } ?? draftPlace)
        boxIsNew = true
    }

    /// The box was made again: the words kept for its chat are back in it.
    private func bringDraftBack() {
        guard !isThreadPane, boxIsNew, view != nil else { return }
        boxIsNew = false
        draftPlace = draftHome(of: chat)
        if let words = takeKept(draftPlace, for: chat) { fillBox(words) }
    }

    /// The unsent words of `chat`, on screen (here or in the panel) or not, for another box.
    private func takeDraft(of chat: AgentPaneChat) -> String? {
        let shower = chat === panelThread ? threadPane : chat === self.chat && !boxIsNew ? self : nil
        guard let shower, let pane = shower.view else { return takeKept(draftHome(of: chat), for: chat) }
        let words = AgentPaneDrafts.draft(pane.composer.string)
        if words != nil { shower.fillBox(nil) }
        return words
    }

    /// `words` go in front of what is typed for `chat`.
    private func giveDraft(_ words: String, to chat: AgentPaneChat) {
        if chat === panelThread, let panel = threadPane?.view?.composer {
            return panel.insertText(words, replacementRange: NSRange(location: 0, length: 0))
        }
        let all = [words, takeDraft(of: chat)].compactMap { $0 }.joined(separator: "\n\n")
        if chat === self.chat, !boxIsNew, view != nil { fillBox(all) } else { kept.keep(all, in: draftHome(of: chat)) }
    }

    private func fillBox(_ words: String?) {
        view?.composerCard.replyTo = nil
        guard let composer = view?.composer else { return }
        // ⌘Z never brings one chat's words into another's box (also when both boxes are empty).
        composer.breakUndoCoalescing()
        composer.undoManager?.removeAllActions()
        guard composer.string != words ?? "" else { return }
        composer.string = words ?? ""
        composer.setSelectedRange(NSRange(location: (composer.string as NSString).length, length: 0))
        composer.needsDisplay = true
        view?.composerDidChange()
    }

    /// (Tests) Nothing typed in one test shows in the next.
    func dropDraftsForTests() { kept.drop() }

    /// `startChat` is bringing back a saved chat (it has no rows yet, as an empty one).
    private var isOpeningSavedChat = false
    /// A chat opens by itself after a wait (`openChatOnItsWay`) while the person types elsewhere: the keyboard stays there.
    private var leavesKeyboard = false

    /// (Review) A saved thread was put in the panel before it had its own key: what was typed for it comes back now.
    func restoreDraft() {
        guard let chat, let pane = view, pane.composer.string.isEmpty, let typed = drafts[chat.projectKey] else { return }
        pane.composer.string = typed
        pane.composer.needsDisplay = true
        pane.composerDidChange()
    }

    /// The pane's view as the panel's: no header of its own (the panel's thread bar is it), card paper, a thread's reading
    /// column. Its controls have identifiers of their own ("aere.threadPane.composer"): both panes are on screen.
    private func makeThreadView() -> AgentPaneView {
        let pane = makeView()
        pane.isInTab = true
        pane.isThreadPane = true
        nameAsThreadPane(pane)
        return pane
    }

    /// In the thread pane, "aere.agentPane.…" identifiers of `view` and what is in it become "aere.threadPane.…": its
    /// controls, menus and question cards are never taken for the coordinator's. (The transcript's rows keep theirs, inside
    /// `aere.threadPane.transcript`.)
    private func nameAsThreadPane(_ view: NSView) {
        guard isThreadPane else { return }
        if view.accessibilityIdentifier().hasPrefix("aere.agentPane") {
            let id = "aere.threadPane" + view.accessibilityIdentifier().dropFirst("aere.agentPane".count)
            view.setAccessibilityIdentifier(id)
            if view.identifier?.rawValue.hasPrefix("aere.agentPane") == true { view.identifier = NSUserInterfaceItemIdentifier(id) }
        }
        view.subviews.forEach(nameAsThreadPane)
    }

    /// The pane's chat is in view (its window's chat side, or the panel, shows it).
    var isChatInView: Bool {
        guard let browser, isOpen, browser.window?.isVisible ?? false, !browser.isShowingRemoteProject else { return false }
        if isThreadPane { return browser.isShowingAgentChat && view.map { $0.window != nil && !$0.isHiddenOrHasHiddenAncestor } ?? false }
        if isDesk, browser.projectDeskStorage?.showsOnlyPanel == true { return false }
        return !isInTab || browser.isShowingAgentChat
    }

    /// The keyboard is in this pane.
    var hasFocus: Bool {
        guard let view, let responder = browser?.window?.firstResponder as? NSView else { return false }
        return responder.isDescendant(of: view)
    }

    /// Esc in the window: the pane the keyboard is in has it (so it never stops the other one's turn).
    func escapePressed() -> Bool {
        // (Review) An open menu closes first, whichever pane has it (a click on its chip doesn't move the keyboard).
        for pane in [threadPane, self] {
            if let pane, pane.isChatInView, let view = pane.view, view.popUpMenu != nil {
                if let back = view.popUpMenu?.escapes { back() } else { view.closeMenu() }
                return true
            }
        }
        // (Review) The panel fills the page: the coordinator is out of sight, so Esc never stops it.
        if isDesk, browser?.projectDeskStorage?.showsOnlyPanel == true {
            return threadPane.map { $0.isChatInView && $0.handleEscape() } ?? false
        }
        if let threadPane, threadPane.chat != nil, threadPane.hasFocus { return threadPane.handleEscape() }
        if handleEscape() { return true }
        guard let threadPane, threadPane.chat != nil, threadPane.isChatInView, !hasFocus else { return false }
        return threadPane.handleEscape()
    }

    /// (Review) The keyboard was last in the thread open in the panel, not in the coordinator's chat.
    private(set) var wasInThread = false
    private var focusWatch: NSKeyValueObservation?

    /// Where typing goes back to when something over the page closes (the Command Bar, Find, the private lock): the
    /// composer the keyboard was in, so words meant for a thread never land in the coordinator's.
    func focusLastComposer() {
        if wasInThread, let threadPane, threadPane.chat != nil, threadPane.isChatInView { return threadPane.focusComposer() }
        focusComposer()
    }

    /// A chat whose message box (or the question in its place) had the keyboard.
    struct TypedIn {
        weak var chat: AgentPaneChat?
        /// The new chat box: often another one stands there afterwards, with the same words.
        var isNewChat: Bool
    }

    /// The one that has it now, here or in the panel.
    var typedIn: TypedIn? {
        for pane in [threadPane, self] {
            guard let pane, let view = pane.view, let chat = pane.chat,
                  let responder = browser?.window?.firstResponder as? NSView else { continue }
            let question = view.questionTakesBox ? view.questionCard : nil
            if responder.isDescendant(of: view.composer) || question.map({ responder.isDescendant(of: $0) }) ?? false {
                return TypedIn(chat: chat, isNewChat: chat.isNewChat)
            }
        }
        return nil
    }

    /// The keyboard goes back to that message box, if its chat is on screen. Otherwise nobody in the chats has it: words
    /// meant for one never land in another. (A new chat box that is still being made takes it by itself.)
    func typeOn(in last: TypedIn) {
        for pane in [threadPane, self] {
            guard let pane, let chat = pane.chat, pane.isChatInView,
                  chat === last.chat || last.isNewChat && chat.isNewChat && !pane.isThreadPane else { continue }
            pane.view?.layoutSubtreeIfNeeded()
            return pane.focusComposer()
        }
        if !last.isNewChat, hasFocus || threadPane?.hasFocus ?? false { browser?.window?.makeFirstResponder(nil) }
    }

    /// The coordinator's chat is back on screen (the panel filled the page): what came meanwhile is seen now.
    func chatCameIntoView() {
        guard let chat, chat.isOnScreen() else { return }
        chat.markSeen()
        if chat.isCoordinator, let space = chat.projectSpaceID { ProjectSpaces.markReportsRead(in: space, all: true) }
    }

    /// Watches which of the two chats has the keyboard (from when a thread first opens in the panel).
    private func watchFocus() {
        guard focusWatch == nil, let window = browser?.window else { return }
        focusWatch = window.observe(\.firstResponder) { [weak self] _, _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                if self.threadPane?.hasFocus ?? false { self.wasInThread = true } else if self.hasFocus { self.wasInThread = false }
            }
        }
    }

    // MARK: Registry

    private struct Weak { weak var controller: AgentPaneController? }
    private static var controllers: [Weak] = []

    static var all: [AgentPaneController] {
        controllers = controllers.filter { $0.controller != nil }
        return controllers.compactMap(\.controller)
    }

    private static func register(_ controller: AgentPaneController) {
        controllers = controllers.filter { $0.controller != nil }
        controllers.append(Weak(controller: controller))
    }

    /// The pane controller of the window whose chat owns `session`.
    static func owner(of session: AgentSessionID) -> AgentPaneController? {
        all.first { controller in controller.chats.contains { $0.openSessionID == session } }
    }

    // MARK: Open / close

    var isOpen: Bool { view != nil && (isThreadPane ? chat != nil : isInTab || browser?.rootView.agentPane === view) }

    /// ⇧⌘A / View ▸ Agent Pane / the Command Bar / the sidebar footer's Agent button. A chat that is a tab is shown
    /// (or, when it is already in front, the page under it comes back).
    func toggle() {
        if isInTab, let browser {
            // (2026-12-16) A project's page is put away with its side: its lit row never stays over a web page.
            if browser.isShowingAgentChat, browser.showsProjectPage || browser.isShowingRemoteProject { return browser.setProjectSide(.tabs) }
            if browser.isShowingAgentChat { browser.leaveAgentChatTab() } else { browser.showAgentChatTab() }
            return
        }
        if isOpen { return putAway(animated: true) }
        // (2026-12-16, review) On the Agents side with a project lit, the chat only ever opens as that project's page.
        if let browser, browser.projectSide == .agents, browser.openProjectID != nil { return browser.setProjectSide(.agents) }
        open(animated: true)
    }

    /// Whether another window's chat has the agent session `id`, or is starting on it.
    static func sessionInUse(_ id: String, besides me: AgentPaneController) -> Bool {
        all.contains { other in other !== me && other.chatHolding(id) != nil }
    }

    /// This window's chat that holds the agent session `id` (starting on it, live, or resting with it).
    func chatHolding(_ id: String) -> AgentPaneChat? {
        chats.first { chat in
            // (Review) Only a chat that is starting, live or resting holds its session; a failed or closed one doesn't.
            switch chat.phase {
            case .idle, .starting, .ready, .waiting, .running, .resting: break
            case .failed, .closed: return false
            }
            return chat.listedSessionID == id
        }
    }

    /// Where the chat opened last (`side` / `tab`), kept for the next time.
    static let placementKey = "aere.agentPane.placement"

    /// Opens the pane (refused in a private window). Returns false when refused.
    @discardableResult
    func open(animated: Bool, asDesk: Bool = false) -> Bool {
        guard let browser else { return false }
        guard !browser.isIncognito else {
            refusedOpens += 1
            browser.rootView.pageNotice.show("The Agent pane isn't available in private windows.", kind: .problem)
            return false
        }
        if isOpen {
            if isInTab, !browser.isShowingAgentChat { browser.showAgentChatTab() }
            return true
        }
        // (2026-12-22) Beside a page the pane is the person's own chats: a project's chat left in it by the Agents side
        // (or another profile's chat) gives way to the plain chat they used last, or a new one (`show` still brings a particular chat up).
        if !asDesk, currentProjectSpaceID == nil,
           let current = chat, current.projectSpaceID != nil || !belongsToCurrentProfile(current) {
            if Self.shouldRestartEmptyBox(current, forProfile: browser.currentSpace.profileID), !newChatBoxHasDraft {
                closeChat(current, ask: false, reselect: false)
            }
            chat = newChatBoxHasDraft ? nil : lastUsedChat { $0.projectSpaceID == nil }
        }
        let pane = view ?? makeView()
        view = pane
        shownProfileID = browser.currentSpace.profileID
        AgentPaneButton.noteOpened()
        startObserving()
        if !asDesk { openedBeside = (browser.currentSpaceID, DeskChat(chat: chat)) }
        let placedAsTab = AereSettings.shared.defaults.string(forKey: Self.placementKey) == "tab"
        if placedAsTab || asDesk {
            isInTab = true
            // (2026-12-16) The Agents side is the desk wherever the person keeps the pane otherwise: with "open as a tab"
            // remembered this used to be false, and a project's header and panel never showed.
            isDesk = asDesk
            deskWasBeside = false
            deskWasTab = false
            pane.isInTab = true
            browser.rootView.sidebar.agentButton.isPaneOpen = true
            browser.showAgentChatTab()
        } else {
            let root = browser.rootView
            root.agentPaneWidth = AereSettings.shared.agentPaneWidth
            root.setAgentPane(pane, animated: animated)
            root.sidebar.agentButton.isPaneOpen = true
        }
        bringDraftBack()
        refreshAll()
        return true
    }

    /// (2026-12-12) The chat becomes a tab of this window (its row at the top of Today, full width in the page card).
    /// The chat goes on; nothing restarts.
    func openAsTab(remember: Bool = true) {
        guard let browser, let pane = view, !isInTab else { return }
        if pane.window.map({ $0.firstResponder.map { ($0 as? NSView)?.isDescendant(of: pane) ?? false } ?? false }) == true {
            browser.window?.makeFirstResponder(nil)
        }
        // No slide-out: the same view moves into the page card right away, and a landing motion would take it out again.
        browser.rootView.setAgentPane(nil, animated: false)
        isInTab = true
        pane.isInTab = true
        if remember {
            AereSettings.shared.defaults.set("tab", forKey: Self.placementKey)
        } else {
            isDesk = true
            deskWasBeside = true
            chatBeforeDesk = chat
            deskSwappedChat = false
        }
        browser.showAgentChatTab()
    }

    /// (Flip side) A project's Agents side shows a thread: the chat fills the page card (as a tab does), wherever the
    /// pane is placed otherwise. Opens the pane if it is closed; a chat already in a tab just comes to the front.
    func openAsDesk() {
        guard let browser else { return }
        if !isOpen {
            open(animated: false, asDesk: true)
        } else if !isInTab {
            openAsTab(remember: false)
        } else if !isDesk {
            // (2026-12-16) The chat is a tab the person placed: on the Agents side it is the desk too.
            isDesk = true
            deskWasTab = true
            chatBeforeDesk = chat
            deskSwappedChat = false
            browser.showAgentChatTab()
        } else if !browser.isShowingAgentChat {
            browser.showAgentChatTab()
        }
    }

    /// `space`, on its Agents side with no project open, came on screen: the desk with the chat it had last (nil: a new one),
    /// not the one another Space left in the pane.
    func openAsDesk(for space: Space) {
        let before = chat, last = deskChat(in: space), wasDesk = isDesk, home = before?.usedInSpace
        if last !== before { select(last) }
        last?.usedInSpace = space.id
        openAsDesk()
        if !wasDesk, deskWasBeside || deskWasTab {
            chatBeforeDesk = before
            spaceBeforeDesk = home
            deskSwappedChat = true
        }
        if let chat, chat.isOnScreen(), browser?.remote.space != space.id { chat.markSeen() }
    }

    /// ⌘J to `space`'s Agents side shows that Space's own chat: the pane is closed, or its chat only came along from another
    /// Space. A chat the person opened, picked or wrote to here goes over there instead, as do unsent words.
    func opensOwnChat(in space: Space) -> Bool {
        guard isOpen else { return true }
        guard let chat, chat.usedInSpace != space.id, !(chat.isNewChat && newChatBoxHasDraft) else { return false }
        return openedBeside?.space != space.id || openedBeside?.chat.chat !== chat
    }

    /// The plain chat `space`'s Agents side shows, or showed when it was left (nil: none, or it ended since).
    func deskChat(in space: Space) -> AgentPaneChat? {
        let last = isDesk && space.id == browser?.currentSpaceID ? chat : deskChats[space.id]?.chat
        return last.flatMap { last in
            last.projectSpaceID == nil && (last.profileID ?? space.profileID) == space.profileID && chats.contains { $0 === last } ? last : nil
        }
    }

    /// The pane closes, or the window goes to another Space with it open: its chat is what this Space's Agents side shows next.
    /// (Not one that only came along from another Space.)
    private func noteOwnChat() {
        guard let space = browser?.currentSpace, let chat, chat.projectSpaceID == nil, !chat.isNewChat,
              (chat.profileID ?? space.profileID) == space.profileID, isDesk || !opensOwnChat(in: space) else { return }
        deskChats[space.id] = DeskChat(chat: chat)
    }

    /// (Flip side) The Agents side was left (the Tabs side, another Space): a chat shown there goes away (it keeps
    /// working; its thread's row brings it back). A chat the person placed as a tab keeps its row.
    func leaveDesk() {
        guard isDesk else {
            noteOwnChat()
            openedBeside = nil  // (noted above; back here later, the same chat may only come along)
            return
        }
        if let space = browser?.currentSpaceID, chat?.projectSpaceID == nil { deskChats[space] = DeskChat(chat: chat) }
        threadBoxRequested = false  // (2026-12-16, review) + was for the page being left
        chatOnItsWay = nil
        if deskWasTab, let browser {
            isDesk = false
            deskWasTab = false
            browser.leaveAgentChatTab()
            giveBackChat()
            refreshAll()
            return
        }
        guard deskWasBeside, let browser, let pane = view else { return dismissView(animated: false) }
        // (Review) The pane was open beside the page before the desk took it: it goes back there.
        isInTab = false
        isDesk = false
        deskWasBeside = false
        pane.isInTab = false
        if browser.window?.firstResponder.map({ ($0 as? NSView)?.isDescendant(of: pane) ?? false }) == true {
            browser.window?.makeFirstResponder(nil)
        }
        browser.removeAgentChatTab()
        let root = browser.rootView
        root.agentPaneWidth = AereSettings.shared.agentPaneWidth
        root.setAgentPane(pane, animated: false)
        giveBackChat()
        // (The chat can have stayed the same: the line under its box still says the project's folder then.)
        if view != nil, pickerProjectSpaceID != nil { refreshWorkplace() }
    }

    static func belongsToProfile(_ chat: AgentPaneChat, activeProfile: UUID?) -> Bool {
        guard let activeProfile else { return true }
        let chatProfile = chat.profileID ?? chat.projectSpaceID.flatMap(AereProjects.project)?.profileID ?? activeProfile
        return chatProfile == activeProfile
    }

    private func belongsToCurrentProfile(_ chat: AgentPaneChat) -> Bool {
        Self.belongsToProfile(chat, activeProfile: browser?.currentSpace.profileID)
    }

    static func shouldRestartEmptyBox(_ chat: AgentPaneChat, forProfile activeProfile: UUID?) -> Bool {
        guard let activeProfile, chat.isNewChat, chat.projectSpaceID == nil else { return false }
        return chat.profileID != activeProfile
    }

    static func giveBackTarget(before: AgentPaneChat?, in chats: [AgentPaneChat],
                               activeProfile: UUID?) -> AgentPaneChat? {
        chats.first(where: { $0 === before && belongsToProfile($0, activeProfile: activeProfile) })
            ?? chats.last(where: { $0.projectSpaceID == nil && belongsToProfile($0, activeProfile: activeProfile) })
    }

    static func settleTargetAfterDelete(in chats: [AgentPaneChat], activeProfile: UUID?) -> AgentPaneChat? {
        chats.last(where: { $0.projectSpaceID == nil && belongsToProfile($0, activeProfile: activeProfile) })
    }

    /// (2026-12-16, review) The pane is the person's again after the desk: a project's chat that came on screen there gives
    /// way to the chat they had (or, if that one ended, their newest plain chat of the active profile).
    private func giveBackChat() {
        let before = chatBeforeDesk, swapped = deskSwappedChat && before != nil
        chatBeforeDesk = nil
        deskSwappedChat = false
        guard chat == nil || chat?.projectSpaceID != nil || swapped else { return }
        if swapped, let box = chat, box !== before, box.isNewChat { closeChat(box, ask: false, reselect: false) }
        if let back = Self.giveBackTarget(before: before, in: chats, activeProfile: browser?.currentSpace.profileID) {
            let home = swapped && back === before ? spaceBeforeDesk : back.usedInSpace
            if back !== chat { select(back) }
            back.usedInSpace = home  // (it came back by itself)
        } else if chat != nil {
            // Nothing of theirs to give back (an empty box went): no coordinator beside a web page, without its header.
            putAway(animated: false)
        }
    }

    /// (2026-12-16, review) The chat on screen was deleted: what the sidebar has lit shows, never its last words.
    func settleAfterDelete() {
        guard isOpen, chat == nil, let browser, !browser.isClosingWindow else { return }
        if isDesk { return browser.showOpenProjectOnAgentsSide() }
        if let plain = Self.settleTargetAfterDelete(in: chats, activeProfile: browser.currentSpace.profileID) {
            selectByItself(plain)
        } else {
            putAway(animated: false)
        }
    }

    /// (2026-12-16, review) The open project's coordinator is in another window: this window's page never starts an agent
    /// by itself (+ still starts a thread here).
    var coordinatorIsElsewhere: Bool {
        guard isDesk, let project = browser?.openProjectID, let live = ProjectSpaces.coordinator(in: project) else { return false }
        return !chats.contains { $0 === live }
    }

    /// (2026-12-12) The chat goes back beside the page; its tab row goes away. The chat goes on.
    func moveToSide() {
        guard let browser, let pane = view, isInTab else { return }
        isInTab = false
        isDesk = false
        deskWasBeside = false
        deskWasTab = false
        pane.isInTab = false
        AereSettings.shared.defaults.removeObject(forKey: Self.placementKey)
        browser.removeAgentChatTab()
        let root = browser.rootView
        root.agentPaneWidth = AereSettings.shared.agentPaneWidth
        root.setAgentPane(pane, animated: true)
        focusComposer()
    }

    /// The chat's tab row title: (2026-12-16) the chat's name, as in the pane's header, or "Agent" before one is picked.
    var tabTitle: String { chat.map(chatName(of:)) ?? chatOnItsWay.map(ProjectSpaces.recentTitle) ?? "Agent" }

    /// (Project Spaces, step 1) The pane's × and ⇧⌘A: chats that were talked in stay (they keep working, and rest when
    /// idle); empty ones end. With none left this is `close`.
    func putAway(animated: Bool) {
        // Over the chat the person had beside a page: that one comes back, with the page.
        if isDesk, deskSwappedChat, let browser, browser.projectSide == .agents { return browser.setProjectSide(.tabs) }
        // A plain chat that fills the window goes with its side: the sidebar lists the page that shows then.
        let leavesSide = isDesk && browser?.projectSide == .agents && browser?.openProject == nil && browser?.isShowingRemoteProject == false
        defer { if leavesSide { browser?.setProjectSide(.tabs) } }
        noteOwnChat()
        // (Play-test) Words that weren't sent show again when the pane opens, not the chat used before.
        // (The box can still be without its chat: the agents are being looked for, or none is ready.)
        let isPlainBox = chat.map { $0.isNewChat && $0.projectSpaceID == nil } ?? (draftHome(of: nil) == .box(.newChat(project: nil)))
        let boxComesBack = isPlainBox && newChatBoxHasDraft
        if boxComesBack, let space = browser?.currentSpaceID { deskChats[space] = nil }
        for chat in chats where chat.isDisposableWhenEmpty || chat.isNewChat { closeChat(chat, ask: false, reselect: false) }
        guard !chats.isEmpty else { return close(animated: animated) }
        if !boxComesBack, chat == nil || !chats.contains(where: { $0 === chat }) { chat = lastUsedChat() }
        dismissView(animated: animated)
    }

    static func lastUsedChat(in chats: [AgentPaneChat], activeProfile: UUID?,
                             where fits: (AgentPaneChat) -> Bool = { _ in true }) -> AgentPaneChat? {
        let fitting = chats.filter { belongsToProfile($0, activeProfile: activeProfile) && fits($0) }
        return fitting.filter { !$0.isOnlyRead }.max { $0.lastUsedAt < $1.lastUsedAt } ?? fitting.last
    }

    /// The chat used last, not the one added last: the phone can have opened another one since. One that was only read
    /// comes after those.
    private func lastUsedChat(where fits: (AgentPaneChat) -> Bool = { _ in true }) -> AgentPaneChat? {
        Self.lastUsedChat(in: chats, activeProfile: browser?.currentSpace.profileID, where: fits)
    }

    /// Opens the pane on the agent picker for a new chat (a project's +): the saved last chat isn't reopened by itself,
    /// so the new chat is a thread of the project rather than the old chat in its old folder. (Play-test, 2026-12-13)
    func openForNewChat(animated: Bool) {
        if !isOpen { open(animated: animated) }
        // (Agents redesign PR 2) A new chat box already on screen for this Space is the new chat.
        if let chat, chat.isNewChat, !chat.hasFailed, chat.projectSpaceID == currentProjectSpaceID { return focusComposer() }
        if let chat, chat.isDisposableWhenEmpty || chat.isNewChat { closeChat(chat, ask: false, reselect: false) }
        select(nil)
    }

    /// "Ask a question, or describe a job…" (on a project's page: "…for <project>").
    var newChatPlaceholder: String {
        if let name = currentProject?.name, !name.isEmpty {
            return "Ask a question, or describe a job for \(name)…"
        }
        return "Ask a question, or describe a job…"
    }

    /// (2026-12-22) The project whose page this pane is (the desk; the threads panel's pane goes with its host's): its new
    /// chats are the project's. Nil beside a web page or as the person's tab, whatever project the Space has open and
    /// whichever side another window shows: + there is always a plain chat.
    var currentProject: AereProject? { (host ?? self).isDesk ? browser?.projectInFront : nil }
    var currentProjectSpaceID: UUID? { currentProject?.id }

    /// Puts the focus in the message field (when the chat shows one).
    func focusComposer() {
        // The chat side is hidden (a thread fills the page): the thread's.
        if isDesk, browser?.projectDeskStorage?.showsOnlyPanel == true { return threadPane?.focusComposer() ?? () }
        guard let pane = view, pane.mode == .chat, pane.window != nil else { return }
        browserWindowFocus(pane.composer)
    }

    /// Closes the pane and ends its chats (the agents' processes, keys and sessions).
    func close(animated: Bool) {
        isClosing = true
        endAllChats()
        dismissView(animated: animated)
        isClosing = false
    }

    /// Takes the pane away (the chats stay as they are).
    private func dismissView(animated: Bool) {
        guard let browser, view != nil else { return }
        // (Review) The new chat box doesn't stay running off screen (leaving the Agents side, say).
        if let box = chat, box.isNewChat { closeChat(box, ask: false, reselect: false) }
        putDraftBy()
        chatOnItsWay = nil
        // (Its button would do nothing in the next view: the menu counted as open.)
        view?.closeMenu()
        stopObserving()
        if let pane = view, browser.window?.firstResponder.map({ ($0 as? NSView)?.isDescendant(of: pane) ?? false }) == true {
            browser.window?.makeFirstResponder(nil)
        }
        if isInTab {
            isInTab = false
            isDesk = false
            deskWasBeside = false
            deskWasTab = false
            // (The view goes: it isn't drawn as one beside the page first.)
            view?.removeFromSuperview()
            browser.removeAgentChatTab()
        } else {
            browser.rootView.setAgentPane(nil, animated: animated)
        }
        browser.rootView.sidebar.agentButton.isPaneOpen = false
        view = nil
        externalRows = [:]
        nextExternalIndex = 0
        choicesLoaded = false
        openingRecord = nil
        resetHistory()
    }

    private func resetHistory() {
        historyPage = nil
        historyError = nil
        historyLoading = false
        historyWaitArmed = false
        historyMorePending = false
        historyGeneration += 1
    }

    /// The window is closing: no animation, everything ends.
    func windowWillClose() {
        close(animated: false)
        kept.drop()
    }

    private func makeView() -> AgentPaneView {
        let pane = AgentPaneView(frame: .zero)
        pane.closeButton.target = self
        pane.closeButton.action = #selector(closePressed)
        pane.turnOnButton.target = self
        pane.turnOnButton.action = #selector(turnOnPressed)
        pane.newChatButton.target = self
        pane.newChatButton.action = #selector(newChatPressed)
        pane.historyButton.target = self
        pane.historyButton.action = #selector(historyPressed)
        pane.terminalButton.target = self
        pane.terminalButton.action = #selector(terminalPressed)
        pane.placementButton.target = self
        pane.placementButton.action = #selector(placementPressed)
        pane.sendButton.target = self
        pane.sendButton.action = #selector(sendPressed)
        pane.stopButton.target = self
        pane.stopButton.action = #selector(stopPressed)
        let card = pane.composerCard
        card.addButton.target = self
        card.addButton.action = #selector(addPressed)
        card.modelButton.target = self
        card.modelButton.action = #selector(modelPressed)
        card.agentButton.target = self
        card.agentButton.action = #selector(agentChipPressed)
        card.optionsButton.target = self
        card.optionsButton.action = #selector(optionsPressed)
        card.permissionButton.target = self
        card.permissionButton.action = #selector(permissionsPressed)
        card.onRemoveFile = { [weak self] id in
            guard let self else { return }
            // (2026-12-17) ⌘Z brings back pasted text removed with ×.
            let pasted = self.chat?.attachments.pending.first { $0.id == id && $0.isPastedText }
            let words = pasted.flatMap { try? String(contentsOf: $0.fileURL, encoding: .utf8) }
            self.chat?.attachments.remove(id)
            self.refreshChips()
            if let words { self.registerPastedTextUndo(name: "Remove Pasted Text") { _ = $0.attachPastedText(words) } }
        }
        card.onRemoveToken = { [weak self] kind in
            self?.chipsOn.remove(kind)
            if kind == .selection { self?.pickedSelection = nil }
            if kind == .part { self?.dropPart() }
            self?.refreshChips()
        }
        card.onClearReply = { [weak self] in
            self?.view?.composerCard.replyTo = nil
            self?.view?.composerDidChange()
        }
        pane.composer.onClearReply = { [weak self] in
            guard let self, let card = self.view?.composerCard, card.replyTo != nil else { return false }
            card.replyTo = nil
            self.view?.composerDidChange()
            return true
        }
        pane.composer.onSubmit = { [weak self] in self?.sendFromComposer() }
        // (2026-12-17) Writing while the agent works: each harness's own keys, and the queued rows' buttons.
        pane.composer.onQueueKey = { [weak self] key in self?.queueKeyPressed(key) ?? false }
        pane.queueView.onSendNow = { [weak self] id in self?.chat?.sendQueuedNow(id) }
        pane.queueView.onEdit = { [weak self] id in
            if self?.chat?.editQueued(id, existingReply: self?.view?.composerCard.replyTo) == false { NSSound.beep() }
        }
        pane.queueView.onRemove = { [weak self] id in self?.chat?.removeQueued(id) }
        pane.queueView.onJumpToMessage = { [weak self] id in self?.view?.transcript.scrollToAndHighlight(messageID: id) }
        pane.composer.onLeaveDown = { [weak pane] in
            guard let list = pane?.recentList, !list.isHiddenOrHasHiddenAncestor, !list.rows.isEmpty else { return false }
            list.keyed.focusFirst()
            return true
        }
        pane.composer.onAttachShortcut = { [weak self] in self?.chooseFiles() }
        pane.composer.onMenuKey = { [weak self] key in self?.commandMenuKey(key) ?? false }
        pane.composer.onPasteFiles = { [weak self] board in self?.attach(from: board) ?? false }
        pane.composer.onPasteLongText = { [weak self] text in self?.attachPastedText(text) ?? false }
        pane.onDropFiles = { [weak self] board in self?.attach(from: board) ?? false }
        pane.onMenuClosed = { [weak self] in
            guard let self else { return }
            let wasSearching = self.openMenuName == "workIn"
            self.openMenuName = nil
            self.folderPicker.stop()
            // (The new chat box waited with its new folder: it starts again without a menu over it.)
            if self.restartsNewChatForWorkplace {
                DispatchQueue.main.async { [weak self] in MainActor.assumeIsolated { self?.refreshWorkplace() } }
            }
            // What was typed next went to the menu's field: the message box has the keyboard again.
            if wasSearching, self.browser?.window?.firstResponder is NSWindow { self.focusComposer() }
        }
        pane.usageButton.onPress = { [weak self] view in self?.toggleUsageMenu(from: view) }
        pane.composer.delegate = composerDelegate
        composerDelegate.onChange = { [weak self, weak pane] in
            pane?.composerDidChange()
            self?.refreshCommandMenu()
            self?.refreshSendWhileRunning()
        }
        pane.empty.onOpenSettings = { Self.openAgentSettings() }
        pane.recentList.onPick = { [weak self] item in self?.recentPicked(item) }
        pane.recentList.itemMenu = { [weak self] row in
            self?.browser?.recentChatMenu(row.item, in: row) { [weak self] in self?.recentPicked(row.item) }
        }
        let backToTheBox: () -> Void = { [weak self] in self?.focusComposer() }
        pane.recentList.keyed.onEscape = backToTheBox
        pane.recentList.keyed.onLeaveTop = backToTheBox
        pane.transcript.onOpenLink = { [weak self] url in self?.openLink(url) }
        pane.transcript.onReply = { [weak self] reply in
            guard let self, let pane = self.view else { return }
            pane.composerCard.replyTo = reply
            pane.composerDidChange()
            self.focusComposer()
        }
        pane.transcript.onOpenThread = { [weak self] threadKey in
            guard let self else { return }
            if let thread = ProjectSpaces.allChats.first(where: { $0.projectKey == threadKey && $0.phase != .closed }) {
                self.browser?.openProjectThread(ObjectIdentifier(thread))
            } else if let project = self.chat?.projectSpaceID,
                      ProjectDeletion.shownRecords(in: project).contains(where: { $0.key == threadKey }) {
                self.browser?.openThreadsPanelRow(.saved(threadKey))
            }
        }
        pane.transcript.threadStatus = { threadKey in
            guard let thread = ProjectSpaces.allChats.first(where: { $0.projectKey == threadKey && $0.phase != .closed }) else {
                return .done
            }
            if thread.needsAnswer || thread.pendingPermission != nil { return .needsYou }
            if thread.isBusy || thread.isWorkingInBackground { return .running }
            if thread.lastTurnFailed { return .failed }
            return .done
        }
        if !isThreadPane {
            pane.transcript.onDockRelayDrawer = { [weak self] leadEntryID, run, cards, attached in
                guard let self else { return }
                self.browser?.openRelayDrawer(
                    run,
                    chat: self.chat.map(ObjectIdentifier.init),
                    leadEntryID: leadEntryID,
                    cardsByHandoffID: cards,
                    attachedEntriesByHandoffID: attached
                )
            }
            pane.transcript.onRelayRunsUpdated = { [weak self] activeRuns in
                guard let self else { return }
                self.browser?.refreshRelayDrawer(chat: self.chat.map(ObjectIdentifier.init), activeRuns: activeRuns)
            }
        }
        // (PR 4) The coordinator chat's header and cards.
        pane.transcript.onCardAction = { [weak self] card, action in self?.cardAction(card, action) }
        pane.transcript.onCardWords = { [weak self] card, words in self?.cardWords(card, words) }
        pane.transcript.questionArtifacts = { [weak self] in
            guard let self, let chat = self.chat else { return [] }
            return self.questionArtifactCandidates(for: chat)
        }
        pane.transcript.onNotes = { [weak self] threads, row in self?.notesArrived(threads, row) }
        // (PR agent commands) Try again under a start that failed with the person's message (the main pane starts chats).
        if !isThreadPane { pane.transcript.onTryAgain = { [weak self] in self?.retryFailedChat() } }
        // (Agent experience PR A) "Change in Context" under a new project's composer.
        pane.onChangeInContext = { [weak self] in self?.browser?.showProjectContext() }
        return pane
    }

    private let composerDelegate = ComposerDelegate()

    private final class ComposerDelegate: NSObject, NSTextViewDelegate {
        var onChange: (() -> Void)?
        func textDidChange(_ notification: Notification) { onChange?() }
    }

    @objc private func closePressed() { putAway(animated: true) }

    /// (2026-12-11) The off note's "Turn on Agents": the same switch as Settings ▸ Agents. The pane follows through
    /// `agentsEnabledChanged` (a new chat appears).
    @objc private func turnOnPressed() {
        AereSettings.shared.setAgentsEnabled(true)
        refreshAll()
    }

    /// (Project Spaces, step 1) New Chat: another chat (the new chat box). The chat on screen goes on in the strip (an
    /// empty one that isn't doing anything ends, as before).
    @objc private func newChatPressed() {
        // (PR 2 review) An empty box (a failed one too) goes; a new one starts.
        if let chat, chat.isDisposableWhenEmpty || chat.isNewChat { closeChat(chat, ask: false, reselect: false) }
        select(nil)
    }

    @objc private func placementPressed() {
        if isInTab { moveToSide() } else { openAsTab() }
    }

    @objc private func terminalPressed() { browser?.toggleTerminal() }
    @objc private func historyPressed() { toggleMenu("history") }

    // MARK: Observing

    private func startObserving() {
        guard observers.isEmpty else { return }
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: AgentMonitorCenter.didChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.refreshSessions()
                self?.refreshPhase()
            }
        })
        observers.append(center.addObserver(forName: AgentMachineWork.didChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshMachines() }
        })
        observers.append(center.addObserver(forName: AgentSessionDirectory.didChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshSessions() }
        })
        // (Project Spaces, step 1) Memory got tight or eased, or a turn ended: what the waiting chats say changes.
        observers.append(center.addObserver(forName: AgentRunSlots.didChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshPhase() }
        })
        observers.append(center.addObserver(forName: ProjectSpaces.didChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.chat?.isCoordinator == true else { return }
                self.view?.transcript.refreshRelays()
            }
        })
        observers.append(center.addObserver(forName: AgentSession.currentTabDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshSessions() }
        })
        observers.append(center.addObserver(forName: AereSettings.didChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.refreshChips()
                self?.followSharedWidth()
            }
        })
    }

    /// (#1745) One width for every window: another window's drag or double click (the shared setting) moves this pane
    /// too (it used to change only when the pane was opened again). Not during this window's own drag.
    private func followSharedWidth() {
        guard isOpen, !isThreadPane, let root = browser?.rootView, !root.agentPaneDivider.isDragging else { return }
        root.agentPaneWidth = AereSettings.shared.agentPaneWidth
    }

    private func stopObserving() {
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        statusTimer?.invalidate()
        statusTimer = nil
    }

    /// Notes between the coordinator and its threads are new on screen. (Review) Not a saved chat's, coming back.
    private func notesArrived(_ threads: [ProjectNoteLine.Thread], _ row: ProjectNoteLineRow) {
        let restored = chat?.lastRestoredEntry ?? -1
        let new = threads.filter { $0.entry > restored }
        if !new.isEmpty { browser?.showNotes(new, on: row) }
    }

    // MARK: State → view

    /// Agents switched on / off (from `AgentPaneFeature`).
    func agentsEnabledChanged(_ on: Bool) {
        if !on { endAllChats() }
        if isOpen { refreshAll() }
    }

    func refreshAll() {
        guard let pane = view else { return }
        if isThreadPane {
            guard let chat else { return }
            pane.mode = .chat
            pane.transcript.mediaDesk = chat.media
            pane.transcript.setLinkContext(linkContext(for: chat), updatingRows: false)
            pane.transcript.hidesRelays = !chat.isCoordinator
            pane.transcript.agentName = chat.choice.displayName
            pane.transcript.reload(chat.entries, chat: ObjectIdentifier(chat))
            pane.plan.show(chat.plan)
            refreshPhase()
            refreshEmpty()
            showPermissionCard()
            refreshChips()
            refreshUsage()
            refreshQueue()
            return
        }
        if !AereSettings.shared.agentsEnabled {
            pane.mode = .unavailable
            pane.offersTurnOn = true
            pane.unavailableLabel.stringValue = "Agents are off."
            pane.title = "Agent"
            pane.headerLogo.logo = nil
            pane.status = "off"
            pane.setExternalRows([])
            refreshChips()
            return
        }
        pane.offersTurnOn = false
        // (Before a card of this chat is laid out: Cue goes to its edge as to another chat's.)
        refreshCue()
        if let chat {
            pane.mode = .chat
            openingRecord = nil
            pane.nameView.show(chatName(of: chat), isNaming: chat.isNaming, of: ObjectIdentifier(chat))
            pane.headerLogo.logo = AgentBrandLogo.forAgent(chat.choice.kind.rawValue)
            pane.transcript.mediaDesk = chat.media
            pane.transcript.setLinkContext(linkContext(for: chat), updatingRows: false)
            pane.transcript.hidesRelays = !chat.isCoordinator
            pane.transcript.agentName = chat.choice.displayName
            pane.transcript.reload(chat.entries, chat: ObjectIdentifier(chat))
            pane.plan.show(chat.plan)
            refreshEmpty()
            // (Play-test) A pane made again (put away, then reopened by a thread's row or the answer card) shows the
            // question its chat is waiting on: without this the chat said "waiting for you" with nothing to answer.
            showPermissionCard()
        } else {
            pane.mode = .newChat
            pane.title = tabTitle
            pane.headerLogo.logo = chatOnItsWay.flatMap { AgentBrandLogo.forAgent($0.kind.rawValue) }
            refreshWorkplace()
            loadChoices()
            refreshEmpty()  // (2026-12-16) after it: a project's page knows its chat is on its way
        }
        if !choicesLoaded, chat != nil { loadChoices() }
        refreshRecent()
        browser?.agentChatTabTitleChanged()
        refreshPhase()
        refreshChips()
        refreshSessions()
        refreshUsage()
    }

    func loadChoices() {
        // (Nightly review) A signed-out agent stays left out until Settings ▸ AI Agents opens (`AgentPaneSignInMemory`):
        // forgetting it here made New Chat start, and fail, the same signed-out agent used last again.
        choicesGeneration += 1
        let generation = choicesGeneration
        if let override = AgentPaneServices.testChoicesOverride {
            applyChoices(override)
            return
        }
        guard let launcher = AgentPaneServices.launcher else {
            applyChoices([])
            return
        }
        Task { [weak self] in
            let list = await launcher.choices()
            // (Nightly review) Nothing else is read first (the connector's config files): the new chat box starts sooner.
            guard let self, self.choicesGeneration == generation else { return }
            self.applyChoices(list)
        }
    }

    /// (Agent experience PR D) Finds the agents also where this window's pane was never opened (comments sent from an
    /// artifact's tab reopen a sleeping chat). False: they aren't known within `seconds`.
    func findAgents(within seconds: TimeInterval) async -> Bool {
        guard knownChoices.isEmpty else { return true }
        var isFound = false
        Task { [weak self] in
            let list = if let override = AgentPaneServices.testChoicesOverride { override } else { await AgentPaneServices.launcher?.choices() ?? [] }
            if let self, self.knownChoices.isEmpty { self.knownChoices = list }
            isFound = true
        }
        let end = Date().addingTimeInterval(seconds)
        while !isFound, knownChoices.isEmpty, Date() < end { try? await Task.sleep(for: .milliseconds(50)) }
        return isFound || !knownChoices.isEmpty
    }

    /// (Agents redesign PR 2) What detection found: the agent chip's menu lists the ready agents; with no chat on screen,
    /// a new one starts with the default agent (or the box says no agent is ready).
    private func applyChoices(_ list: [AgentPaneAgentChoice]) {
        guard let pane = view else { return }
        knownChoices = list
        choicesLoaded = true
        appliedChoices = choicesGeneration
        openChatOnItsWay()
        if chat == nil {
            scheduleAutoStart()
            refreshEmpty()
            pane.status = readyChoices.isEmpty ? "no agent ready" : "new chat"
            pane.needsLayout = true
        }
        refreshRecent()
        if openMenuName == "agent" { reopenMenu("agent") }
    }

    /// Chats started by themselves for the new chat box (tests).
    private(set) var autoStarts = 0

    /// With no chat on screen, a new chat with the default agent starts (after this turn of the run loop, so a pane
    /// that is closing or a start already on its way is seen first).
    private func scheduleAutoStart() {
        scheduledStarts += 1
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.scheduledStarts -= 1
            // Nothing started after all: the page says what it can.
            defer { if self.chat == nil, self.isOpen { self.refreshEmpty(); self.refreshProjectPage() } }
            guard self.isOpen, !self.isClosing, self.chat == nil, self.chatOnItsWay == nil, self.pendingStarts == 0,
                  AereSettings.shared.agentsEnabled,
                  self.threadBoxRequested || !self.coordinatorIsElsewhere,
                  self.threadBoxRequested || self.coordinatorBlock == nil || self.coordinatorBlock?.project.id != self.currentProjectSpaceID,
                  let choice = AgentPaneAgentPicking.defaultChoice(self.readyChoices, last: AgentPaneLastAgent.load())
            else { return }
            self.autoStarts += 1
            self.startChat(choice, isNewChatBox: true)
        }
    }

    private var scheduledStarts = 0
    /// (2026-12-16) The agents, or the saved chats, are still being looked for, or a start is about to happen.
    var isCoordinatorOnItsWay: Bool { isLookingForAgents || scheduledStarts > 0 }
    /// The open project's coordinator can't start (its folder is gone…), and why. With the project as it was then: when
    /// it changes (Unarchive, another folder), it is tried again.
    var coordinatorBlock: (project: AereProject, why: String)?
    private var appliedChoices = 0
    /// The saved chat drawn on the project's page before its coordinator is there.
    private var openingRecord: AgentPaneView.Opening?

    private func showOpeningPage(in pane: AgentPaneView) {
        pane.opening = openingPage
        if pane.opening == .chat {
            openingRecord = nil
            pane.transcript.mediaDesk = nil
            pane.transcript.hidesRelays = true
            return pane.transcript.reload([])
        }
        guard case .history(let record, let why) = pane.opening else { openingRecord = nil; return }
        guard openingRecord != pane.opening else { return }
        openingRecord = pane.opening
        let storedKinds = ProjectChatStore.kinds(record?.entries ?? [])
        let validRange = 0..<storedKinds.count
        var rows = storedKinds.enumerated().map { index, item in
            let safeReply: AgentMessageReply? = item.replyTo.map { raw in
                var safe = raw.sanitized()
                if !validRange.contains(safe.messageID) { safe.messageID = AgentMessageReply.discardedMessageID }
                return safe
            }
            return AgentPaneEntry(id: index, kind: AgentPaneChat.settled(item.kind), from: item.from, note: item.note, foldsAnswer: item.folds, replyTo: safeReply)
        }
        if let why { rows.append(AgentPaneEntry(id: rows.count, kind: .notice(text: why, isProblem: true))) }
        pane.transcript.mediaDesk = record.map { AgentPaneMediaDesk.ofSaved($0.key) }
        pane.transcript.hidesRelays = record?.role != .coordinator
        pane.transcript.agentName = record.map { AgentChatRemoval.agentName($0.kind) }
        pane.transcript.reload(rows)
    }

    private func refreshPhase() {
        guard let pane = view else { return }
        syncTryAgain()
        let running = chat?.isRunning ?? false
        if wasRunning, !running, wasRunningChat === chat, let id = chat?.openSessionID {
            // The turn ended: the agent's tab stops saying it is browsing until the next call.
            AgentSessionManager.shared.sessions[id]?.setIdle(true)
        }
        wasRunning = running
        wasRunningChat = chat
        pane.isTurnRunning = chat?.isBusy ?? false
        openFolderMenuWhenReady()
        refreshTitle()
        let name = chat?.choice.displayName ?? "the agent"
        switch chat?.isTakingNewVersion == true ? .ready : chat?.phase {
        case nil where chatOnItsWay != nil:
            pane.status = "starting…"
        case nil:
            pane.status = !AereSettings.shared.agentsEnabled ? "off"
                : (choicesLoaded && readyChoices.isEmpty ? "no agent ready" : "new chat")
        case .idle, .starting:
            pane.status = chat?.startingNote ?? "starting…"
            pane.composer.placeholder = "Starting \(name)…"
        case .ready:
            pane.status = "ready"
            pane.composer.placeholder = "Ask \(name)…"
        case .waiting:
            pane.status = "waiting for memory"
            pane.composer.placeholder = "Your message starts as soon as memory frees up…"
        case .resting:
            pane.status = "resting"
            pane.composer.placeholder = "Ask \(name)… it picks up where it left off"
        case .running where isWaitingForYou:
            pane.status = "waiting for you"
            pane.composer.placeholder = "Answer the card to let \(name) go on…"
        case .running:
            pane.status = "working · \(Self.elapsed(chat?.turnStartedAt))"
            pane.composer.placeholder = chat.map { Self.whileWorkingPlaceholder($0) } ?? "Steer \(name) after this turn…"
        case .failed(let why):
            pane.status = AgentAttentionCaption.singleLine(why, limit: 60)
            pane.composer.placeholder = chat?.takesMessageAgain == true ? "Ask \(name)…" : "Start a new chat to try again"
            restoreUnsentText()
        case .closed:
            pane.status = "ended"
        }
        // (Agents redesign PR 2) The new chat box asks the same thing whatever the agent (it may still be starting).
        if chat == nil, let saved = chatOnItsWay {
            pane.composer.placeholder = "Starting \(AereAgent(kind: saved.kind).displayName)…"
        } else if chat == nil || chat.map({ $0.isNewChat && ($0.phase == .idle || $0.phase == .starting || $0.phase == .ready) }) == true {
            pane.composer.placeholder = newChatPlaceholder
        }
        refreshProjectPage()
        pane.offersHistory = chat?.canListSessions ?? false
        pane.sendButton.isEnabled = (chat?.phase == .ready || chat?.phase == .resting || chat?.acceptsQueuedMessage == true)
            && !pane.composerCard.isArchivedOff
        refreshSendWhileRunning()
        refreshWorking()
        refreshEmpty()
        let ticking = running || chats.contains { $0.isRunning }
        if ticking, statusTimer == nil {
            statusTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, !self.isThreadPane || self.view?.window != nil else { return }
                    self.refreshPhase()
                }
            }
        } else if !ticking {
            statusTimer?.invalidate()
            statusTimer = nil
        }
    }

    private var wasRunning = false
    private weak var wasRunningChat: AgentPaneChat?

    /// The chat's turn is held on the person: a site permission or download card (or a hand-off) waits for an answer.
    var isWaitingForYou: Bool {
        guard let chat, chat.isRunning, let id = chat.openSessionID else { return false }
        return AgentMonitorCenter.shared.entry(for: id)?.state.needsUser ?? false
    }

    /// The header's elapsed-time timer runs (tests: only during a turn).
    var isTicking: Bool { statusTimer != nil }
    /// Notification observers held (tests: none while the pane is closed).
    var isObserving: Bool { !observers.isEmpty }

    /// The status as one word (tests): off, choose, starting, ready, running, failed, ended.
    var statusValue: String {
        guard AereSettings.shared.agentsEnabled else { return "off" }
        switch chat?.isTakingNewVersion == true ? .ready : chat?.phase {
        case nil: return "choose"
        case .idle, .starting: return "starting"
        case .ready: return "ready"
        case .waiting: return "waiting"
        case .resting: return "resting"
        case .running: return "running"
        case .failed: return "failed"
        case .closed: return "ended"
        }
    }

    static func elapsed(_ start: Date?) -> String {
        guard let start else { return "0:00" }
        let seconds = max(0, Int(Date().timeIntervalSince(start)))
        return String(format: "%d:%02d", seconds / 60, seconds % 60)
    }

    // MARK: Chats

    /// Starts a chat with `choice` and shows it. (Project Spaces, step 1) Other chats of this window go on; an empty
    /// chat on screen that isn't doing anything gives way. `workplace`: where it works (nil: the picker's "Work in" for
    /// a new chat, or the reopened session's own folder).
    /// `resumeIsLastChat`: `resume` is the saved last chat, reopened on its own (a stale one quietly starts a new chat).
    /// `takingOver`: it goes on from that one in its place (`handOver`), under `key` or the one that has.
    @discardableResult
    func startChat(_ choice: AgentPaneAgentChoice, model: String? = nil, resume: AgentPaneResume? = nil,
                   resumeIsLastChat: Bool = false, workplace: AgentChatWorkplace? = nil,
                   project: AgentProjectStart? = nil, firstMessage: (text: String, from: String?)? = nil,
                   shows: Bool = true, isNewChatBox: Bool = false, startsWhenWritten: Bool = false,
                   profileID: UUID? = nil, takingOver: (chat: AgentPaneChat, unsent: AgentPaneChat.Unsent, carriesOn: Bool)? = nil,
                   key: UUID? = nil) -> AgentPaneChat? {
        // (Review) Never a coordinator or a project's thread, or a chat with messages waiting to go. (PR 2 review) A new chat
        // box nothing was written in gives way whatever its Space.
        if shows, let current = chat, (current.isDisposableWhenEmpty && current.projectSpaceID == nil) || current.isNewChat {
            keepingPickedFolder { closeChat(current, ask: false, reselect: false) }
        }
        // (Project Spaces, step 2) A new chat on a project's page is a thread of the project: it works in the project's
        // folder, or (a git project, unless the picker says "In this folder") its own copy of it.
        // (2026-12-22) Only on that project's page (`currentProject`): with the Tabs side showing, the Space still remembers
        // which project was open, and + in the pane used to add a stray thread to it.
        // (PR 97 review) The project has a saved coordinator chat (or its saved chats aren't read yet): that chat comes
        // back, never a second coordinator.
        if project == nil, resume == nil, workplace == nil, let current = currentProject, !threadBoxRequested,
           isNewChatBox, firstMessage == nil, ProjectSpaces.coordinator(in: current.id) == nil,
           !ProjectChatStore.isLoaded || ProjectChatStore.coordinatorRecord(in: current.id) != nil {
            putCarriedAttachmentsBy()  // (Nightly M1) a box's carried files never go to another chat
            showCoordinator(of: current)
            return nil
        }
        // (Agent experience PR A, review L5) An archived project is read-only: no new coordinator or thread starts in it
        // (its saved coordinator chat above still comes back, to read).
        if project == nil, resume == nil, workplace == nil, currentProject?.isArchived == true {
            putCarriedAttachmentsBy()
            return nil
        }
        if project == nil, resume == nil, workplace == nil, let current = currentProject, !threadBoxRequested,
           ProjectSpaces.coordinator(in: current.id) == nil, ProjectChatStore.coordinatorRecord(in: current.id) == nil,
           let place = ProjectCoordinator.workplace(for: current) {
            // (PR 4) The project's page is its coordinator chat: the box is the coordinator, with the project's agent.
            let kind = current.coordinator ?? choice.kind
            let picked = readyChoices.first { $0.kind == kind } ?? choice
            return startChat(picked, model: model, workplace: place, project: AgentProjectStart(spaceID: current.id, isCoordinator: true),
                             firstMessage: firstMessage, shows: shows, isNewChatBox: isNewChatBox)
        }
        if project == nil, resume == nil, workplace == nil, let current = currentProject {
            threadBoxRequested = false
            // A picked "In this folder" counts once it knows the folder (while it still looks, the folder's own mode).
            // Only a one-folder project has the choice.
            // (Nightly review B1) A picker set before Folders… changed the folder's mode doesn't count either.
            let stale = pickerProjectSpaceID != current.id || pickerProjectMode != current.singleFolder?.mode
            let picked = workplacePickerIsChecking || stale || current.singleFolder == nil ? nil : nextWorkplace
            let start = AgentProjectStart(spaceID: current.id, firstMessage: firstMessage)
            let space = browser?.currentSpace.id
            pendingStarts += 1
            Task { [weak self] in
                let resolved = await ProjectSpaces.resolveWorkplace(
                    for: current,
                    ownCopy: picked.map { $0.mode != .sameFolder },
                    allowFolderOverride: picked?.mode == .sameFolder
                )
                self?.pendingStarts -= 1
                guard let self else { return }
                var place: AgentChatWorkplace
                var notice: String?
                switch resolved {
                case .failure(let refusal):
                    if isNewChatBox { self.putCarriedAttachmentsBy() }
                    self.browser?.rootView.pageNotice.show(refusal.message, kind: .problem)
                    return
                case .success(let value):
                    (place, notice) = value
                }
                if let picked, picked.mode == .sameFolder, let pickedFolder = picked.folder {
                    place = .sameFolder(pickedFolder)
                    notice = nil
                }
                // (2026-12-16, review) The person closed the project, or went to another Space, meanwhile: an empty box
                // isn't started any more, and a thread with a message starts out of sight. Neither opens the project again.
                let isStillHere = self.currentProjectSpaceID == current.id && self.browser?.currentSpace.id == space
                guard self.mayStillStart(isNewChatBox: isNewChatBox), isStillHere || !isNewChatBox else {
                    if isNewChatBox { self.putCarriedAttachmentsBy() }
                    if !isStillHere, self.chat == nil, self.choicesLoaded { self.scheduleAutoStart() }
                    return
                }
                // (2026-12-18, thread safety) A thread's own scratch folder is made only now that it starts.
                AereProjects.makeThreadScratch(place)
                guard self.startChat(choice, model: model, workplace: place, project: start, shows: shows && isStillHere,
                                     isNewChatBox: isNewChatBox) != nil else {
                    AereProjects.removeEmptyThreadScratch(place)  // (Cleanup review) it didn't start after all
                    return
                }
                if let notice { self.browser?.rootView.pageNotice.show(notice, kind: .info) }
            }
            return nil
        }
        // (Review) The picker still has a project's folder after a switch to an ordinary Space: it goes first, so a chat here never works in the project without being one of its threads.
        if workplace == nil, resume == nil { leaveProjectFolderOutsideProjects() }
        if workplace == nil, resume == nil, project == nil, currentProject == nil, isNewChatBox { bringFolderBack() }
        if project == nil, currentProject == nil { threadBoxRequested = false }  // (2026-12-16, review) no project to be a thread of
        // (Review) Picked while "Work in" is still looking at its folder: wait for the answer, so a chat meant to have
        // its own copy never starts in the project itself. (The mode is remembered only when the person presses it.)
        if workplace == nil, resume == nil, workplacePickerIsChecking, let folder = nextWorkplace.folder {
            let wanted = nextMode
            pendingStarts += 1
            Task { [weak self] in
                let kind = await AgentWorktrees.kind(of: folder)
                guard let self else { return }
                self.pendingStarts -= 1
                guard self.mayStillStart(isNewChatBox: isNewChatBox) else {
                    if isNewChatBox { self.putCarriedAttachmentsBy() }
                    return
                }
                var place = AgentChatWorkplace.sameFolder(folder)
                if case .project(let root) = kind, wanted == .ownCopy { place = .ownCopy(of: root) }
                self.startChat(choice, model: model, workplace: place, project: project, firstMessage: firstMessage, shows: shows,
                               isNewChatBox: isNewChatBox, profileID: profileID)
            }
            return nil
        }
        let place = workplace ?? (resume != nil ? Self.workplace(forResumedFolder: resume?.cwd) : nextWorkplace)
        let chat = AgentPaneChat(choice: choice, model: model ?? choice.models.first, resume: resume,
                                 resumeIsLastChat: resumeIsLastChat, workplace: place, isProjectChat: project != nil)
        if isNewChatBox, let carried = carriedAttachments {
            // (PR 2 review) Files added to the box before it started again come along (moved, never read again).
            chat.attachments.adopt(carried)
            carriedAttachments = nil
        }
        chat.homeWindow = browser
        chat.isBegunElsewhere = takingOver?.chat.isBegunElsewhere ?? false
        // (Git says a project's real place, also when the folder was picked through a link: /tmp is /private/tmp.)
        if isNewChatBox, project == nil, let pickedFolder, let folder = place.folder,
           (pickedFolder.resolvingSymlinksInPath().path + "/").hasPrefix(folder.resolvingSymlinksInPath().path + "/") {
            chat.pickedFolder = pickedFolder
        }
        let kind = choice.kind
        // (Your Machines, 2026-12-23) A closed chat opened again is the chat it was on the person's other machines too.
        let saved = project == nil ? resume.flatMap { resume in
            AgentPaneRecentChats.load().first { $0.sessionID == resume.id && $0.kind == kind }
        } : nil
        // (Known before the agent replays the chat: its pictures are looked for under it.)
        if project == nil, let resume {
            chat.savedKey = saved?.wireKey ?? AgentPaneRecentChats.freeKey(of: resume.id, kind: kind)
            chat.sessionsBefore = saved?.sessionsBefore ?? []
        }
        chat.usedBefore = saved?.savedAt
        if let folders = saved?.folders { chat.startWith(folders) }
        // (#2415) A project's chat has its project's profile, one opened again its own, and one that goes on from another (`profileID`)
        // that one's, whatever Space the window shows by now: its agent would get the logins of the wrong profile.
        chat.profileID = project.flatMap { AereProjects.project($0.spaceID)?.profileID } ?? saved?.profileID
            ?? resume.flatMap { AgentChatProfiles.profile(of: $0.id, kind: kind) } ?? profileID ?? browser?.currentSpace.profileID
        // (2026-12-22) A closed chat opened again has what was typed in it and not sent.
        // So has one left again while it waited for the agents (`chatOnItsWay`).
        if let resume {
            let words = [AgentPaneDrafts.takeClosed(resume.id, kind: kind), kept.take(.box(.opening(resume.id)))].compactMap { $0 }
            chat.unsentDraft = words.isEmpty ? nil : words.joined(separator: "\n\n")
        }
        // (Agent experience PR C) Every chat has the artifact tools, and (PR 4) a project chat the project tools: its agent gets their skills.
        if choice.isAvailable { AgentConnectFlow.addChatSkills(for: kind, inProject: project != nil) }
        if let project {
            chat.projectSpaceID = project.spaceID
            if let key = project.key { chat.keepGivenKey(key) }
            chat.isCoordinator = project.isCoordinator
            chat.startupOverrides = project.startupOverrides
            chat.startedByCoordinator = project.startedByCoordinator
            chat.threadOrigin = project.origin ?? (project.startedByCoordinator ? .coordinator : .person)
            // (PR 2 review) A thread is numbered when its first message goes (`ProjectSpaces.numberIfNeeded`).
            if let first = project.firstMessage { chat.deliver(first.text, from: first.from, forward: project.firstForward) }
            if resume == nil, takingOver == nil { ProjectInbox.showAwayLine(in: chat) }
        } else if let firstMessage {
            chat.deliver(firstMessage.text, from: firstMessage.from)
        }
        if let takingOver {
            if project == nil { chat.keepGivenKey(key ?? takingOver.chat.projectKey) }
            chat.takeOver(from: takingOver.chat, unsent: takingOver.unsent, carriesOn: takingOver.carriesOn)
        }
        chat.isOnScreen = { [weak self, weak chat] in
            guard let self, let chat else { return false }
            if let pane = self.threadPane, pane.chat === chat { return pane.isChatInView }
            return chat === self.chat && self.isChatInView
        }
        chats.append(chat)
        follow(chat)
        // (2026-12-22) A chat the person asked for never opens behind another Mac's project (a new box and the coordinator
        // come up by themselves, and stay behind it).
        if shows, !isNewChatBox, !chat.isCoordinator { browser?.leaveRemoteProject() }
        if shows, !isNewChatBox, belongsInPanel(chat) {
            // A project's thread opens in its panel; the coordinator stays where it is.
            isOpeningSavedChat = startsWhenWritten
            showInPanel(chat)
            isOpeningSavedChat = false
        } else if shows {
            select(chat)
            if !leavesKeyboard { view.map { browserWindowFocus($0.composer) } }
        }
        ProjectSpaces.changed()
        // (2026-12-16) A saved chat reopened only to be read: no agent until a message goes to it.
        if startsWhenWritten, firstMessage == nil, project?.firstMessage == nil {
            chat.restUntilWritten()
        } else {
            Task { await chat.start() }
        }
        return chat
    }

    /// (Review) A start that waited (a project's folder, a folder check) still goes ahead: never once the window closes;
    /// a new chat box only while the pane is open with nothing else picked meanwhile.
    private func mayStillStart(isNewChatBox: Bool) -> Bool {
        guard let browser, !browser.isClosingWindow, browser.window != nil else { return false }
        guard isNewChatBox else { return true }
        return isOpen && !isClosing && chat == nil
    }

    /// (Project Spaces, step 2) Shows `chat` in this window's pane (opening it, or its tab). (2026-12-16) A resting chat
    /// stays resting: looking at it starts no agent (it said "working" for a moment, then idle); a message wakes it.
    func show(_ chat: AgentPaneChat) {
        guard chats.contains(where: { $0 === chat }) else { return }
        browser?.leaveRemoteProject()
        // (2026-12-16) On a project's page its threads open in the panel: the chat side is strictly the coordinator's.
        if belongsInPanel(chat) {
            if let browser, !browser.isShowingAgentChat { browser.showAgentChatTab() }
            return showInPanel(chat)
        }
        if isDesk, chat.isCoordinator { browser?.setProjectPanelExpanded(false) }
        if isInTab, let browser {
            if !browser.isShowingAgentChat { browser.showAgentChatTab() }
        } else if !isOpen {
            open(animated: true)
        }
        if chat !== self.chat { select(chat) }
        chat.markSeen()
        if chat.isCoordinator, chat.isOnScreen(), let space = chat.projectSpaceID { ProjectSpaces.markReportsRead(in: space, all: true) }
        focusComposer()
    }

    /// A reopened session works where it ran: its folder when that is a real one (not one Aere made for the chat).
    /// (Playtest) A chat's own copy that was removed when it closed is made again at the same path (the agent keeps the
    /// session under that folder: anywhere else Claude Code answers "Resource not found").
    static func workplace(forResumedFolder cwd: String?) -> AgentChatWorkplace {
        if let cwd, cwd.hasPrefix("/"), !AgentWorkplaceMemory.isFolder(cwd) {
            let copy = URL(fileURLWithPath: cwd, isDirectory: true).standardizedFileURL
            guard AgentWorktrees.isAereCopy(copy), !FileManager.default.fileExists(atPath: copy.path),
                  let project = AgentWorkplaceMemory.project(ofCopy: copy) else { return .none }
            var place = AgentChatWorkplace.ownCopy(of: project)
            place.remakeCopyAt = copy
            return place
        }
        guard let cwd, AgentWorkplaceMemory.isFolder(cwd) else { return .none }
        let url = URL(fileURLWithPath: cwd, isDirectory: true)
        if AgentChatResumeFolder.isAereChatFolder(url.standardizedFileURL) { return .none }
        // (Beta 34 fix) The chat's own copy is still there (the usual case after a relaunch): it is that project's own
        // copy again, as before the relaunch, not "a folder" named after the copy ("claude-code-7763 · in this folder"
        // under the chat's name). No base commit is known, so closing it keeps its branch.
        let copy = url.standardizedFileURL
        if AgentWorktrees.isAereCopy(copy), let project = AgentWorkplaceMemory.project(ofCopy: copy) {
            var place = AgentChatWorkplace.ownCopy(of: project)
            place.copy = copy
            place.branch = "aere/\(AgentWorktrees.slug(copy.lastPathComponent, fallback: "copy"))"
            return place
        }
        return .sameFolder(url)
    }

    /// `select`, for a chat the person didn't pick: it stays the chat of the Space it was used in.
    private func selectByItself(_ chat: AgentPaneChat) {
        let home = chat.usedInSpace
        select(chat)
        chat.usedInSpace = home
    }

    /// (Project Spaces, step 1) Shows `chat` (nil: a new chat, started with the default agent). A resting chat stays resting until
    /// a message is sent to it.
    func select(_ chat: AgentPaneChat?) {
        if let chat, !chats.contains(where: { $0 === chat }) { return }
        if let chat, !chat.startedByCoordinator,
           Self.shouldRestartEmptyBox(chat, forProfile: browser?.currentSpace.profileID) {
            self.chat = chat
            restartNewChatAsSet()
            return
        }
        let changed = chat !== self.chat || chatOnItsWay != nil
        chatOnItsWay = nil  // what was picked since goes first
        self.chat = chat
        chat?.usedInSpace = browser?.currentSpaceID
        if let chat, chat.isNewChat {
            if changed {
                // (Its words are back in the box, so the folder kept with them is too: `showFolder`.)
                if chat.projectSpaceID == nil { kept.folder = nil }
                showFolder(ofNew: chat)
            }
        } else {
            if chat != nil { opensFolderMenu = false }
            forgetPickedFolder()
        }
        // One chat, one view: what comes here leaves the panel.
        if let chat, threadPane?.chat === chat { closePanelThread() }
        if changed {
            chipsOn = chat == nil ? [] : pickedSelection != nil ? [.selection, .part] : [.part]
            resetHistory()
            view?.closeMenu()
            if let view { replaceCard(with: nil, in: view) }
            view?.plan.show(chat?.plan ?? [])
            view?.transcript.setWorking(nil)
            view?.composerCard.setFiles(chat?.attachments.pending ?? [])
        }
        refreshAll()
        showPermissionCard()
        refreshQueue()
        if let chat, isOpen { chat.markSeen() }
        // (2026-12-16) The coordinator chat holds every report's card: on screen, they're seen (the coordinator's
        // read_reports says so).
        if let chat, chat.isCoordinator, chat.isOnScreen(), let space = chat.projectSpaceID { ProjectSpaces.markReportsRead(in: space, all: true) }
        // (2026-12-16) On the Agents side the sidebar's selection follows the chat on screen (a project's page is only
        // ever its own chats).
        if let chat { browser?.agentsSideFollows(chat) }
        ProjectSpaces.changed()
    }

    /// A Recent row was picked: that chat shows (a resting one wakes when it's written to).
    func selectChat(at index: Int) {
        guard chats.indices.contains(index) else { return }
        select(chats[index])
        focusComposer()
    }

    private func browserWindowFocus(_ target: NSView) {
        guard let window = browser?.window else { return }
        // (Question card) While a question stands in the message box's place, the keyboard goes to it.
        if let pane = view, target === pane.composer {
            pane.settleQuestionBox()
            if pane.questionTakesBox, let card = pane.questionCard {
                window.makeFirstResponder(card.keyboardTarget)
                return
            }
        }
        window.makeFirstResponder(target)
    }

    /// Ends the chat on screen (idempotent); a new chat shows (or, with other chats, the newest of them).
    func endChat() {
        guard let chat else { return }
        closeChat(chat, ask: false)
    }

    private func follow(_ chat: AgentPaneChat) {
        chat.onChange = { [weak self, weak chat] change in
            guard let self, let chat else { return }
            if chat === self.chat { self.chatChanged(change) } else { self.otherChatChanged(chat, change) }
            RemoteHost.shared.chatChanged(chat)
            KeepWorking.shared.chatChanged()
            if case .phase = change { self.makeRoom() }
            switch change {
            case .phase:
                if chat.projectSpaceID != nil && !chat.isCoordinator {
                    ProjectSpaces.activityChanged(for: chat, force: true)
                } else {
                    ProjectSpaces.changed()
                }
            case .permission:
                ProjectSpaces.changed()
            case .entries, .reloaded:
                ProjectSpaces.activityChanged(for: chat)
            default:
                break
            }
        }
        // (PR 2) Codex `/fork`: the copy opens as a chat of its own (the earlier one goes on in the strip).
        chat.onForked = { [weak self, weak chat] session in
            guard let self, let chat else { return }
            let title = chat.title.map { "Fork of " + $0 }
            AgentChatModes.set(chat.permissionOption?.currentValue, of: session, kind: chat.choice.kind)
            self.startChat(chat.choice, model: chat.model, resume: AgentPaneResume(id: session, cwd: chat.sessionWorkingFolder, title: title),
                           profileID: chat.profileID)?.takeFolders(of: chat)
        }
    }

    /// More agents run than `maxAwake`: the idle chats used longest ago go to sleep, as they do by themselves after a while
    /// (what they show stays, and a message wakes them). Never one on screen, at work or waiting for the person: then more
    /// run for now. Looked at again whenever a chat starts or becomes idle.
    private func makeRoom(after wait: TimeInterval = 0) {
        guard !makesRoom, chats.count > Self.maxAwake else { return }
        makesRoom = true
        Task { @MainActor [weak self] in
            if wait > 0 { try? await Task.sleep(for: .seconds(wait)) }
            guard let self else { return }
            self.makesRoom = false
            var extra = self.chats.filter(\.isAwake).count - Self.maxAwake, looksAgain = false
            for chat in self.chats.sorted(by: { $0.lastUsedAt < $1.lastUsedAt })
            where extra > 0 && chat.isAwake && chat !== self.chat && chat !== self.panelThread && !chat.isAtWork && !self.needsYou(chat) {
                if chat.isNewCoordinatorBox, chat.resume == nil, chat.restoredEntries?.isEmpty ?? true, chat.attachments.pending.isEmpty {
                    // (2026-12-16, review) A coordinator nobody wrote to, left behind by looking at another project: it has
                    // nothing to come back to.
                    self.closeChat(chat, ask: false, reselect: false)
                    extra -= 1
                } else if Date().timeIntervalSince(chat.idleSince) < Self.settles {
                    looksAgain = true
                } else if chat.rest() {
                    extra -= 1
                }
            }
            if extra > 0, looksAgain { self.makeRoom(after: Self.settles) }
        }
    }

    private var makesRoom = false
    /// (Review) A chat that just became idle may be awaited: comments on their way to it, a thread about to be resolved.
    private static let settles: TimeInterval = 2

    /// (Managing things) A plain chat that was deleted, while its Undo shows: it leaves the window and stops what it does, but
    /// its agent and its own copy of the folder stay, so Undo (`takeBack`) really brings it back, also one its agent couldn't
    /// reopen. `AgentChatRemoval` ends it (`endSetAside`) when the Undo is over, or before this window's chats end.
    func setAside(_ chat: AgentPaneChat) {
        guard chats.contains(where: { $0 === chat }) else { return }
        chat.setAside()
        closeChat(chat, ask: false, setsAside: true)
    }

    func takeBack(_ chat: AgentPaneChat) {
        guard chat.phase != .closed, !chats.contains(where: { $0 === chat }) else { return }
        chats.append(chat)
        follow(chat)
        chat.takeBack()
        refreshRecent()
        ProjectSpaces.changed()
    }

    /// Its own copy goes as when any chat closes; one with uncommitted changes is kept.
    func endSetAside(_ chat: AgentPaneChat) {
        chat.close()
        finishWorkplace(of: chat, ask: false)
    }

    /// (Project Spaces, step 1) Ends one chat: its process, key and session; its own copy goes when nothing in it
    /// changed (`ask`: the person is asked about uncommitted changes, else the copy is kept).
    func closeChat(_ chat: AgentPaneChat, ask: Bool, reselect: Bool = true, setsAside: Bool = false) {
        guard let index = chats.firstIndex(where: { $0 === chat }) else { return }
        // (2026-12-22) What is in its box and not sent, before it ends: an empty box's files wait with its words.
        let place = draftHome(of: chat)
        if chat === self.chat {
            draftPlace = place
            if case .chat = place, !boxIsNew, let pane = view { kept.keep(pane.composer.string, in: place) }
        }
        if !setsAside, chat.isNewChat || chat.isNewCoordinatorBox, threadPane?.chat !== chat, case .box(let box) = place {
            kept.keep(chat.attachments.handOverPending(), in: box)
            kept.keepFolders(of: chat, in: box)
        }
        // (PR 4) A project chat's transcript is kept; a thread the person ends is resolved.
        if ask, chat.projectSpaceID != nil, !chat.isCoordinator { ProjectCoordinator.resolve(chat) } else { ProjectCoordinator.saveNow(chat) }
        chats.remove(at: index)
        chat.onChange = nil
        ProjectSpaces.forgetActivity(of: chat.projectKey)
        if !setsAside {
            chat.close()
            finishWorkplace(of: chat, ask: ask)
        }
        defer { if !setsAside { AgentPaneDrafts.chatClosed(chat) } }
        if chat === self.chat {
            self.chat = nil
            resetHistory()
            // (#1748) The clock stops with the chat: with Agents switched off mid-turn `refreshAll` returns
            // before `refreshPhase`, and the 1 s timer used to tick on in an idle pane.
            statusTimer?.invalidate()
            statusTimer = nil
            if let view { replaceCard(with: nil, in: view) }
            view?.isTurnRunning = false
            view?.plan.show([])
            view?.closeMenu()
            view?.transcript.setWorking(nil)
            view?.composerCard.setFiles([])
            if reselect, view != nil, let project = browser?.openProject, browser?.showsProjectDesk == true,
               chat.projectSpaceID == project.id {
                // (2026-12-16) A project's page goes back to its coordinator, never to another chat of the window. (An
                // empty box making room for a thread doesn't start the coordinator in that room.)
                if chat.isNewChat, ProjectSpaces.coordinator(in: project.id) == nil { select(nil) } else { returnToCoordinator(of: project) }
            } else if reselect, let next = nextChat(after: chat, at: index) {
                selectByItself(next)
            } else if view != nil {
                select(nil)
            }
        } else {
            if threadPane?.chat === chat, !keepsPanel { closePanelThread() }  // back to the list
            refreshTitle()  // (2026-12-16) "Claude Code 2" becomes "Claude Code" when the other untitled one ends
            refreshRecent()
        }
        refreshSessions()
        ProjectSpaces.changed()
    }

    static func nextChat(after closed: AgentPaneChat, at index: Int, in chats: [AgentPaneChat],
                         space: UUID?, activeProfile: UUID?) -> AgentPaneChat? {
        func isRelated(_ chat: AgentPaneChat) -> Bool {
            chat.projectSpaceID == closed.projectSpaceID && (space == nil || chat.usedInSpace == space)
                && belongsToProfile(chat, activeProfile: activeProfile)
        }
        let related = chats.filter(isRelated)
        let place = chats.prefix(index).filter(isRelated).count
        if !related.isEmpty { return related[min(place, related.count - 1)] }
        guard closed.projectSpaceID != nil else { return nil }
        let sameProfile = chats.filter { belongsToProfile($0, activeProfile: activeProfile) }
        guard !sameProfile.isEmpty else { return nil }
        let fallbackPlace = chats.prefix(index).filter { belongsToProfile($0, activeProfile: activeProfile) }.count
        return sameProfile[min(fallbackPlace, sameProfile.count - 1)]
    }

    /// (2026-12-16) The chat shown once `closed` (at `index`) is gone: one of its own kind, so ending a plain chat never
    /// brings up a project's coordinator. A project's last chat beside a page gives way to any other of the same profile.
    /// On the Agents side a plain chat gives way only to one of the same Space.
    private func nextChat(after closed: AgentPaneChat, at index: Int) -> AgentPaneChat? {
        let space = isDesk && closed.projectSpaceID == nil ? browser?.currentSpaceID : nil
        return Self.nextChat(after: closed, at: index, in: chats, space: space, activeProfile: browser?.currentSpace.profileID)
    }

    /// Ends every chat of this window (the window closes, the pane closes, Agents are switched off).
    func endAllChats() {
        carriedAttachments?.discard()
        carriedAttachments = nil
        AgentChatRemoval.finishSetAside(of: self)
        for chat in chats.reversed() { closeChat(chat, ask: false, reselect: false) }
        threadPane?.dropUnsent()
        statusTimer?.invalidate()
        statusTimer = nil
    }

    /// (2026-12-16) ⌘W on the Agents side: the plain chat on screen closes (it leaves the sidebar's Chats; the agent keeps
    /// it, Recent and History still offer it, ⇧⌘T brings it back). False when there is no such chat (an empty new chat
    /// box, a project's page): ⌘W then does what it did before.
    @discardableResult
    func closeShownChat() -> Bool {
        guard isDesk, let chat, chat.projectSpaceID == nil, !chat.isNewChat else { return false }
        AgentChatRemoval.close(chat, in: self, from: browser)
        return true
    }

    // MARK: Chats in this window (Project Spaces, step 1)

    /// Whether a chat waits on the person: its permission card, or a site / download card of its browser session.
    private func needsYou(_ chat: AgentPaneChat) -> Bool {
        if chat.pendingPermission != nil { return true }
        guard chat.isRunning, let id = chat.openSessionID else { return false }
        return AgentMonitorCenter.shared.entry(for: id)?.state.needsUser ?? false
    }

    func status(of chat: AgentPaneChat) -> AgentPaneChatStatus {
        AgentPaneChatStatus.of(chat, needsYou: needsYou(chat))
    }

    /// A chat's name (the header, the sidebar's Chats, Recent): its first message, else the agent's name (numbered when
    /// several have none).
    func chatName(of chat: AgentPaneChat) -> String {
        if let title = chat.title, !title.isEmpty { return title }
        // (2026-12-16) Numbered among the chats listed with it only: a project's untitled coordinator made the one plain
        // chat beside it "Antigravity 2".
        let same = chats.filter { $0.title == nil && $0.choice.kind == chat.choice.kind && $0.projectSpaceID == chat.projectSpaceID }
        guard same.count > 1, let n = same.firstIndex(where: { $0 === chat }) else { return chat.choice.displayName }
        return "\(chat.choice.displayName) \(n + 1)"
    }

    /// A chat that isn't on screen changed: only Recent (and the window's clock) follow.
    private func otherChatChanged(_ chat: AgentPaneChat, _ change: AgentPaneChat.Change) {
        if let threadPane, threadPane.chat === chat { threadPane.chatChanged(change) }
        switch change {
        case .phase, .permission:
            refreshTitle()  // (an untitled chat's number can change when another one ends)
            if view?.showsEmpty == true || self.chat == nil { refreshRecent() }
            if chat.isRunning, statusTimer == nil, view != nil { refreshPhase() }
            // (Review) A turn in the background ended: its tabs stop saying the agent is browsing.
            if case .phase = change, !chat.isRunning, let id = chat.openSessionID {
                AgentSessionManager.shared.sessions[id]?.setIdle(true)
            }
        case .name: refreshRecent()
        case .entries, .reloaded, .plan, .options, .folders, .usage, .queue: break
        }
    }

    /// The header names the chat on screen, as the sidebar does (a pen while its name is on its way); so does its tab row.
    private func refreshTitle() {
        guard let pane = view, let chat else { return }
        pane.nameView.show(chatName(of: chat), isNaming: chat.isNaming, of: ObjectIdentifier(chat))
        pane.headerLogo.setAccessibilityLabel(chat.choice.displayName)
        browser?.agentChatTabTitleChanged()
    }

    /// "New Chat in Another Folder": once the new chat's box has its place.
    private func openFolderMenuWhenReady() {
        guard opensFolderMenu, isNewChatBox, view?.showsEmpty == true else { return }
        opensFolderMenu = false
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.isNewChatBox, self.openMenuName == nil else { return }
                self.view?.layoutSubtreeIfNeeded()
                self.reopenMenu("workIn")
            }
        }
    }

    /// The new chat box, outside a project: only there the folder it begins in can still be picked.
    private var isNewChatBox: Bool { chat.map { $0.isNewChat && $0.entries.isEmpty && $0.projectSpaceID == nil } ?? false }

    /// Opens one of the chat's folders (or its copy) in Finder, showing what's in it.
    private func showInFinder(_ folder: URL) {
        revealedFolders += 1
        // (Review) A Finder window showing what's in it; `open` would launch a folder macOS treats as a package (.app).
        if Self.testRevealsInFinder { NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: folder.path) }
    }

    /// Folders opened in Finder from the folder's menu (tests), and whether Finder really opens (off under tests).
    private(set) var revealedFolders = 0
    static var testRevealsInFinder = true

    // MARK: Own copies when a chat ends (Project Spaces, step 1)

    /// Tests: the answer to "Keep this chat's copy?" (true = delete), instead of the sheet.
    static var testCopyAnswer: Bool?
    /// Copies kept when chats ended (tests; the last few only, so it never grows for a window's life).
    private(set) var keptCopies: [URL] = [] {
        didSet { if keptCopies.count > 20 { keptCopies.removeFirst(keptCopies.count - 20) } }
    }

    /// After a chat with its own copy ends: a copy with nothing in it goes (its branch too unless it has commits); one
    /// that holds work is kept, unless the person (asked, when `ask`) deletes it. See `AgentCopyEnd`.
    private func finishWorkplace(of chat: AgentPaneChat, ask: Bool) {
        if chat.isBeingDeleted { return }  // (Agent experience PR B)
        // The copies of the folders added to it end as its own does.
        for copy in chat.addedFolders.compactMap(\.copy) { finish(copy, of: chat, ask: ask) }
        let place = chat.workplace
        // (Nightly review B1) A thread's empty scratch folder is NOT removed here: a retry or hand-off can still be
        // starting in it, and no chat list here covers scratch folders. It goes with the project's scratch.
        if place.mode == .sameFolder, let scratch = place.folder, AereProjects.isThreadScratch(scratch) { return }
        finish(place, of: chat, ask: ask)
    }

    private func finish(_ place: AgentChatWorkplace, of chat: AgentPaneChat, ask: Bool) {
        guard let folder = AgentCopyEnd.folder(of: place) else { return }
        // (Project Spaces, step 3) A chat it was handed to works on in it, or (review) would come back to it with Undo: it stays.
        guard AgentFolderUse.need(of: folder, besides: chat) == nil else { return keptCopies.append(folder) }
        // (Review) The copy is cleaned up even when this window is gone by the time git answers (window close);
        // only the notices and the test lists need the window.
        // (2026-12-29) What a thread leaves in its copy goes to the coordinator together with its report.
        let check = chat.isCoordinator ? nil : chat.projectSpaceID.map { (id: ProjectInbox.checkStarted(in: $0), project: $0) }
        Task { [weak self] in
            defer { if let check { ProjectInbox.checkEnded(check.id, in: check.project) } }
            // (Playtest) The agent ends first (SIGKILL after 2 s): a tool still writing as it closes can't change the
            // copy after it was found clean.
            await chat.waitForAgentToEnd(within: AgentChatProcess.terminateGraceSeconds + 1)
            let outcome = await AgentCopyEnd.end(place, of: chat, ask: !ask ? nil : { [weak self] question in
                await self?.askToDeleteCopy(question, words: AgentCopyEnd.questionWords(place)) ?? false
            })
            // (2026-12-18, thread safety) A thread's copy kept for its uncommitted work: its row and the coordinator say so.
            if case .kept(let why) = outcome, [.changes, .offBranch, .looseFiles, .changedSince, .answer].contains(why) {
                ProjectThreadSafety.keptWork(folder, of: chat)
            }
            guard let self else { return }
            if case .kept = outcome { self.keptCopies.append(folder) }
            if let notice = AgentCopyEnd.notice(outcome, place) {
                self.browser?.rootView.pageNotice.show(notice.text, kind: notice.isProblem ? .problem : .saved)
            }
        }
    }

    private func askToDeleteCopy(_ question: String, words: (title: String, keep: String, delete: String)) async -> Bool {
        if let answer = Self.testCopyAnswer { return answer }
        guard let window = browser?.window else { return false }
        let alert = NSAlert()
        alert.messageText = words.title
        alert.informativeText = question
        alert.addButton(withTitle: words.keep)
        let delete = alert.addButton(withTitle: words.delete)
        delete.hasDestructiveAction = true
        return await withCheckedContinuation { continuation in
            alert.beginSheetModal(for: window) { response in
                continuation.resume(returning: response == .alertSecondButtonReturn)
            }
        }
    }

    // MARK: "Work in" (Project Spaces, step 1)

    /// Tests: what the folder panel returns (the panel itself isn't shown).
    static var testFolderPanelResult: URL?

    /// Where the next chat works: the project's folder in a project Space, else the folder picked for it in + ▸ Folder
    /// (2026-12-25: none until the person picks one, and for that chat only).
    private func refreshWorkplace() {
        // (Project Spaces, step 2) On a project's page new chats are its threads: they work in the project's folder (once
        // per Space it is set for; the person can still pick another mode). Anywhere else there is none until one is picked.
        if let project = currentProject {
            keepFolderWithDraft()
            // (Nightly review B10) This runs on every project change in every window: a folder the picker already shows
            // is looked at off the main thread (`ProjectFolderPresence`); only a new one, or one seen missing, is stat'ed.
            if let folder = project.singleFolder,
               (pickerProjectSpaceID == project.id && pickerProjectFolder == folder.url && pickerProjectMode == folder.mode
                && !ProjectFolderPresence.isMissing(folder.path)) || AgentWorkplaceMemory.isFolder(folder.path) {
                if pickerProjectSpaceID != project.id || pickerProjectFolder != folder.url || pickerProjectMode != folder.mode {
                    // The same project's folder or mode changed: a new chat box already started there starts again.
                    if pickerProjectSpaceID == project.id, chat?.isNewChat == true { restartsNewChatForWorkplace = true }
                    pickerProjectSpaceID = project.id
                    pickerProjectFolder = folder.url
                    pickerProjectMode = folder.mode
                    setNextFolder(folder.url, mode: folder.mode == .ownCopy ? .ownCopy : .sameFolder, remember: false)
                    return
                }
            } else {
                // (PR 3) No folder (a scratch folder) or several (a workbench): the project decides, no picker.
                folderCheckGeneration += 1
                pickerProjectSpaceID = project.id
                pickerProjectFolder = nil
                pickerProjectMode = nil
                nextWorkplace = .none
                nextFolderKind = nil
                refreshChips()
                if restartsNewChatForWorkplace, !menuHoldsNewChat {
                    restartsNewChatForWorkplace = false
                    restartNewChat()
                }
                return
            }
        } else if leaveProjectPicker(), let chat, chat.isNewChat {
            showFolder(ofNew: chat)
        }
        if nextWorkplace.folder == nil || (ProjectFolderPresence.isMissing(nextWorkplace.folder?.path ?? "")
            && !AgentWorkplaceMemory.isFolder(nextWorkplace.folder?.path ?? "")) {
            nextWorkplace = .none
            nextFolderKind = nil
        }
        refreshChips()
        // (Not under an open folder menu, which would close: once it has.)
        if restartsNewChatForWorkplace, !workplacePickerIsChecking, !menuHoldsNewChat {
            restartsNewChatForWorkplace = false
            restartNewChat()
            if let key = sendWaitingForFolder {
                sendWaitingForFolder = nil
                sendFromComposer(key)
            }
        }
    }

    /// Return was pressed while the folder just picked was still being looked at: the message goes once the chat works there.
    private var sendWaitingForFolder: AgentPaneQueueKey?

    /// A folder or copy the person picked waits to restart the new chat box until the folder is checked.
    private var restartsNewChatForWorkplace = false

    private var isFolderMenuOpen: Bool { openMenuName == "workIn" || openMenuName == "folder" }
    /// Under these the new chat box doesn't start again: that would close them. (+ is a step back from the folders.)
    private var menuHoldsNewChat: Bool { isFolderMenuOpen || openMenuName == "add" }

    /// An open menu with the chat's folders follows them: a git project gains "Own copy", one that waited has joined.
    private func refreshFolderMenus() {
        guard let name = openMenuName, name == "add" || isFolderMenuOpen else { return }
        reopenMenu(name)
    }

    /// The new chat box gives way to one that starts in the picked folder: `body` closes it, and the folder stays picked.
    private func keepingPickedFolder(_ body: () -> Void) {
        let earlier = keepsPickedFolder
        keepsPickedFolder = true
        body()
        keepsPickedFolder = earlier
    }
    private var keepsPickedFolder = false

    /// A folder is picked for one chat: the next one has none again.
    private func forgetPickedFolder() {
        guard !keepsPickedFolder else { return }
        sendWaitingForFolder = nil
        keepFolderWithDraft()
        guard pickerProjectSpaceID == nil, currentProject == nil, nextWorkplace.folder != nil else { return }
        folderCheckGeneration += 1
        restartsNewChatForWorkplace = false
        nextWorkplace = .none
        nextFolderKind = nil
        pickedFolder = nil
    }

    /// What is written in the new chat box and not sent waits for the next one (`AgentPaneDrafts`): so does the folder picked for it.
    private func keepFolderWithDraft() {
        guard pickerProjectSpaceID == nil, nextWorkplace.folder != nil, let folder = pickedFolder else { return }
        kept.folder = newChatBoxHasDraft ? (folder, nextFolderKind == nil ? nextMode : nextWorkplace.mode) : nil
    }

    private func bringFolderBack() {
        guard let folder = kept.folder else { return }
        kept.folder = nil
        guard newChatBoxHasDraft, nextWorkplace.folder == nil, AgentWorkplaceMemory.isFolder(folder.url.path) else { return }
        setNextFolder(folder.url, mode: folder.mode, remember: false)
    }

    private var newChatBoxHasDraft: Bool {
        let box = AgentPaneDrafts.Box.newChat(project: nil)
        if kept.hasDraft(in: box) || !(carriedAttachments == nil || carriedBox != box) { return true }
        let shown = chat.flatMap { $0.phase == .closed ? nil : $0 }
        // (The box stays on screen after its chat's first message: what is typed then is that chat's.)
        guard (shown.map { draftHome(of: $0) } ?? draftPlace) == .box(box) else { return false }
        if shown?.attachments.pending.isEmpty == false { return true }
        guard !boxIsNew, let pane = view else { return false }
        return AgentPaneDrafts.draft(pane.composer.string) != nil
    }

    /// The very folder that was picked: for an own copy `nextWorkplace` has the top folder of its project.
    private var pickedFolder: URL?

    /// A new chat that already works in a folder ("/new" in a chat with one): + ▸ Folder has that one.
    private func showFolder(ofNew chat: AgentPaneChat) {
        let place = chat.workplace
        guard chat.projectSpaceID == nil, currentProject == nil else { return }
        // (The picker can still have the folder of the project whose page was left.)
        leaveProjectPicker()
        guard place.folder != nextWorkplace.folder || place.mode != nextWorkplace.mode else { return }
        folderCheckGeneration += 1
        restartsNewChatForWorkplace = false
        nextFolderKind = nil
        pickedFolder = chat.pickedFolder ?? place.folder
        nextMode = place.mode
        guard let folder = place.folder else { return nextWorkplace = .none }
        nextWorkplace = place.mode == .ownCopy ? .ownCopy(of: folder) : .sameFolder(folder)
        let generation = folderCheckGeneration
        Task { [weak self] in
            let kind = await AgentWorktrees.kind(of: folder)
            guard let self, generation == self.folderCheckGeneration else { return }
            self.nextFolderKind = kind
            self.refreshWorkplace()
        }
    }

    /// Picks the folder (nil: no folder) the next chat works in; finds out whether it is a git project.
    func setNextFolder(_ folder: URL?, mode: AgentChatWorkplace.Mode? = nil, remember: Bool = true) {
        folderCheckGeneration += 1
        // (Agents redesign PR 2) Picked by the person: the new chat box on screen starts again there once it is known.
        if remember, chat?.isNewChat == true { restartsNewChatForWorkplace = true }
        if remember, currentProject == nil { kept.folder = nil }  // (what is picked now goes first, "No folder" too)
        pickedFolder = folder
        guard let folder else {
            nextWorkplace = .none
            nextFolderKind = nil
            refreshWorkplace()
            return
        }
        let wanted = mode ?? AgentWorkplaceMemory.mode
        nextMode = wanted
        nextWorkplace = .sameFolder(folder)
        nextFolderKind = nil
        if remember { AgentWorkplaceMemory.remember(folder: folder, mode: nil) }
        refreshWorkplace()
        let generation = folderCheckGeneration
        Task { [weak self] in
            let kind = await AgentWorktrees.kind(of: folder)
            guard let self, generation == self.folderCheckGeneration else { return }
            self.nextFolderKind = kind
            if case .project(let root) = kind {
                // A copy is of the whole project (its top folder), whatever folder inside it was picked.
                self.nextWorkplace = wanted == .ownCopy ? .ownCopy(of: root) : .sameFolder(folder)
            }
            self.refreshWorkplace()
        }
    }

    /// Whether the picker has found out what its folder is (tests).
    /// (Review) Outside a project Space, a project's folder isn't the next chat's.
    func leaveProjectFolderOutsideProjects() {
        if leaveProjectPicker() { refreshWorkplace() }
    }

    /// The picker still has the folder of a project whose page isn't on screen any more: it has none again.
    @discardableResult
    private func leaveProjectPicker() -> Bool {
        guard pickerProjectSpaceID != nil, currentProject == nil else { return false }
        pickerProjectSpaceID = nil
        pickerProjectFolder = nil
        pickerProjectMode = nil
        folderCheckGeneration += 1
        restartsNewChatForWorkplace = false
        nextWorkplace = .none
        nextFolderKind = nil
        pickedFolder = nil
        return true
    }

    /// How the agent is to work in the folder that is still being looked at.
    private var nextMode = AgentChatWorkplace.Mode.ownCopy

    /// When the window's active profile changes, decides whether an established active plain chat
    /// must give way to the active profile's last used plain chat (or `nil` for a fresh box).
    static func switchedSpaceReplacement(
        for activeChat: AgentPaneChat?,
        in chats: [AgentPaneChat],
        activeProfile: UUID?
    ) -> (shouldReplace: Bool, replacement: AgentPaneChat?) {
        guard let activeChat, activeChat.projectSpaceID == nil,
              !belongsToProfile(activeChat, activeProfile: activeProfile) else {
            return (false, nil)
        }
        return (true, lastUsedChat(in: chats, activeProfile: activeProfile) { $0.projectSpaceID == nil })
    }

    static func historyActiveProfile(chat: AgentPaneChat?, currentSpaceProfile: UUID?) -> UUID? {
        if let projectID = chat?.projectSpaceID {
            return chat?.profileID ?? AereProjects.project(projectID)?.profileID ?? currentSpaceProfile
        }
        return currentSpaceProfile ?? chat?.profileID
    }

    /// (Play-test) The window switched Space, or a Space became / stopped being / changed its project: a picker on
    /// screen follows at once (it used to keep showing the last Space's folder until the pane was reopened).
    func projectContextChanged() {
        guard view != nil else { return }
        refreshWorkplace()
        let profile = browser?.currentSpace.profileID, isOtherProfile = profile != shownProfileID
        shownProfileID = profile
        if isOtherProfile { refreshRecent() }
        // (Agents redesign PR 2) A new chat box started for another Space starts again for this one (a project's thread,
        // or an ordinary chat).
        if let chat, chat.isDisposableWhenEmpty, chat.projectSpaceID != currentProjectSpaceID {
            if coordinatorIsElsewhere, !threadBoxRequested {
                // (2026-12-16, review) Nor does it become a stray thread of a project whose coordinator is in another window.
                closeChat(chat, ask: false, reselect: false)
                select(nil)
            } else {
                restartNewChat()
            }
        } else if isOtherProfile, let chat, Self.shouldRestartEmptyBox(chat, forProfile: profile) {
            // (2026-12-25) For another profile's too, as it was set: it would go on with that one's sign-ins and memory.
            restartNewChatAsSet()
        } else if isOtherProfile {
            let swap = Self.switchedSpaceReplacement(for: chat, in: chats, activeProfile: profile)
            if swap.shouldReplace {
                select(swap.replacement)
            }
        }
    }

    /// The new chat box starts again with the model, mode and thinking picked in it, and takes the keyboard only if it had it.
    func restartNewChatAsSet() {
        guard let chat else { return }
        let picks = chat.shownPicks, mode = chat.modeOfFirstMessage
        leavesKeyboard = !hasFocus
        defer { leavesKeyboard = false }
        restartNewChat()
        guard let next = self.chat, next !== chat else { return }
        next.carryPicks(picks)
        if let mode { next.mustStart(in: mode) }
    }

    var workplacePickerIsChecking: Bool { nextWorkplace.folder != nil && nextFolderKind == nil }

    /// "Its own copy" / "In this folder".
    func setNextMode(_ mode: AgentChatWorkplace.Mode) {
        guard case .project(let root)? = nextFolderKind, let folder = pickedFolder ?? nextWorkplace.folder else { return }
        nextWorkplace = mode == .ownCopy ? .ownCopy(of: root) : .sameFolder(folder)
        AgentWorkplaceMemory.remember(folder: folder, mode: mode)
        if chat?.isNewChat == true { restartsNewChatForWorkplace = true }
        refreshWorkplace()
    }

    private func installToolsPressed() {
        installToolsPresses += 1
        guard !Self.testSkipsInstaller else { return }
        Task { [weak self] in
            let opened = await AgentWorktrees.installDeveloperTools()
            guard let self else { return }
            self.browser?.rootView.pageNotice.show(opened ? "Follow Apple's installer. When it's done, pick the folder again."
                                                   : "Apple's installer couldn't be opened.", kind: opened ? .saved : .problem)
        }
    }

    private(set) var installToolsPresses = 0
    static var testSkipsInstaller = false

    // MARK: + ▸ Folder

    private let folderPicker = AgentFolderPicker()
    /// The one whose own page is open.
    private var pagedFolder: URL?

    /// The folders of the chat on screen: the one it began in, then those added to it. A project's own aren't among them.
    private var chatFolders: [AgentFolderPicker.Folder] {
        guard let chat else { return [] }
        var folders: [AgentFolderPicker.Folder] = []
        if isNewChatBox {
            if let folder = pickedFolder ?? nextWorkplace.folder, nextWorkplace.folder != nil {
                var first = AgentFolderPicker.Folder(url: folder, isOpen: true, isFirst: true)
                switch nextFolderKind {
                case .project?: first.ownCopy = nextWorkplace.mode == .ownCopy
                case .noGit?: (first.ownCopy, first.needsTools) = (false, true)
                default: break
                }
                folders.append(first)
            }
        } else if chat.projectSpaceID == nil, let folder = chat.workplace.folder, chat.workplace.line != nil,
                  // (2026-12-18) A project thread reopened from history comes back as a plain chat in the project's scratch
                  // folder, whose name is only an id ("project-bf05bd2b-…"): it shows no folder either.
                  !AereProjects.isScratchFolder(folder), !AereProjects.isThreadScratch(folder) {
            // (The files the person has open aren't the ones that change.)
            folders.append(.init(url: chat.pickedFolder ?? folder, ownCopy: chat.workplace.mode == .ownCopy ? true : nil, isFirst: true))
        }
        return folders + chat.folders.map {
            .init(url: $0.url, ownCopy: $0.isGit ? $0.ownCopy : nil, isOpen: !$0.hasJoined || chat.isNewChat, isWaiting: chat.isWaiting($0))
        }
    }

    private func chatFolder(at url: URL) -> AgentFolderPicker.Folder? {
        let path = url.standardizedFileURL.path
        return chatFolders.first { $0.url.standardizedFileURL.path == path }
    }

    /// The project the chat is in, when `folder` isn't one of its folders.
    private func projectWithout(_ folder: URL) -> AereProject? {
        guard let project = chat?.projectSpaceID.flatMap({ AereProjects.project($0) }), !project.isArchived else { return nil }
        let path = folder.standardizedFileURL.path
        return project.folders.contains { $0.url.standardizedFileURL.path == path } ? nil : project
    }

    private func folderMenuItems() -> [AgentPaneMenuItem] {
        let own = chat?.projectSpaceID.flatMap { AereProjects.project($0) }?.folders.map(\.url) ?? []
        return folderPicker.rows(chatFolders, hidden: own, keyed: view?.popUpMenu?.keyedID)
    }

    private func folderPageItems() -> [AgentPaneMenuItem] {
        guard let folder = pagedFolder.flatMap(chatFolder(at:)) else { return [] }
        return folderPicker.page(of: folder, isNewChat: isNewChatBox, project: projectWithout(folder.url)?.name)
    }

    private func searchFolders(_ words: String) {
        folderPicker.search(words, among: foldersSeen, keyed: { [weak self] in self?.view?.popUpMenu?.keyedID }) { [weak self] in
            guard let self, self.openMenuName == "workIn" else { return }
            self.reopenMenu("workIn")
            if let menu = self.view?.popUpMenu, let id = menu.keyedID, menu.row(id)?.isKeyed == false { menu.setKeyed(id) }
        }
    }

    /// A folder's row was pressed: one of the chat's opens its page, any other joins the chat, and the menu stays.
    private func folderRowPressed(_ url: URL) {
        if chatFolder(at: url) != nil {
            pagedFolder = url
            return reopenMenu("folder")
        }
        folderPicker.clearSearch()
        view?.popUpMenu?.searchBox?.field.stringValue = ""
        view?.popUpMenu?.setKeyed(nil)
        addFolder(url)
        reopenMenu("workIn")
    }

    /// The chat on screen gets `url` too. In an empty new chat outside a project it is the folder the chat begins in.
    func addFolder(_ url: URL) {
        guard let chat, chat.phase != .closed, chatFolder(at: url) == nil else { return }
        if isNewChatBox, nextWorkplace.folder == nil { return setNextFolder(url) }
        AgentWorkplaceMemory.noteRecent(url)
        Task { [weak self, weak chat] in
            let folder = await AgentChatFolder.picked(url)
            guard let self else { return }
            // (The new chat box may have started again meanwhile.)
            let isGone = chat.map { $0.phase == .closed } ?? true
            guard let chat = isGone ? (self.isNewChatBox ? self.chat : nil) : chat else { return }
            chat.addFolder(folder)
        }
    }

    /// Out of the chat. In a new one the next folder takes the place of the one it was to begin in.
    private func removeFolder(_ folder: AgentFolderPicker.Folder) {
        folderPicker.offer(folder.url)
        guard folder.isFirst else { return chat?.removeFolder(folder.url) ?? () }
        guard isNewChatBox else { return }
        let next = chat?.folders.first
        if let next { chat?.removeFolder(next.url) }
        setNextFolder(next?.url, mode: next.flatMap { $0.isGit ? $0.ownCopy ? .ownCopy : .sameFolder : nil })
    }

    /// Its own copy, or the person's files.
    private func setMode(of folder: AgentFolderPicker.Folder, to mode: AgentChatWorkplace.Mode) {
        guard !folder.isFirst else { return setNextMode(mode) }
        AgentWorkplaceMemory.remember(folder: folder.url, mode: mode)
        chat?.setFolder(folder.url, ownCopy: mode == .ownCopy)
    }

    /// The project gets it for all its chats.
    private func addToProject(_ folder: AgentFolderPicker.Folder) {
        guard let project = projectWithout(folder.url) else { return }
        AereProjects.edit(project.id) { project in
            let path = folder.url.standardizedFileURL.path
            guard !project.folders.contains(where: { $0.path == path }) else { return }
            project.folders.append(.init(path: path, mode: folder.ownCopy == true ? .ownCopy : .inPlace, isGit: folder.ownCopy != nil))
        }
    }

    /// A row of a folder's page. Its choices leave the page open.
    private func folderPagePicked(_ id: String) {
        guard let folder = pagedFolder.flatMap(chatFolder(at:)) else { return reopenMenu("workIn") }
        switch id {
        case AgentFolderPicker.ownCopyID: setMode(of: folder, to: .ownCopy)
        case AgentFolderPicker.sameFolderID: setMode(of: folder, to: .sameFolder)
        case AgentFolderPicker.toProjectID: addToProject(folder)
        case AgentFolderPicker.removeID:
            removeFolder(folder)
            return reopenMenu("workIn")
        case AgentFolderPicker.showInFinderID:
            view?.closeMenu()
            let added = chat?.folders.first { $0.isAt(folder.url) }
            return showInFinder((folder.isFirst && !isNewChatBox ? chat?.workplace.workingFolder : added?.place) ?? folder.url)
        default: return
        }
        reopenMenu("folder")
    }

    /// Of this profile only, as its chats and projects are; a chat in an own copy counts for the folder the copy is of.
    private func foldersSeen() -> [URL] {
        guard let profile = chat?.profileID ?? browser?.currentSpace.profileID else { return [] }
        // (Most chats have a folder of their own, or share one: each is looked up once.)
        let gone = AgentChatRemoval.gone
        let places = Set(AgentPaneRecentChats.load().filter {
            $0.profileID == profile && $0.spaceID == nil && !gone.contains(.init(kind: $0.kind, id: $0.sessionID))
        }.compactMap(\.cwd))
        let chats = places.map { URL(fileURLWithPath: $0, isDirectory: true) }.filter { !AgentChatFolders.isOurs($0) }
            .map { AgentWorkplaceMemory.project(ofCopy: $0) ?? $0 }
        return AgentWorkplaceMemory.recentFolders + AereProjects.list(profileID: profile).flatMap { $0.folders.map(\.url) } + chats
    }

    /// "New Chat in Another Folder": the new chat box opens its folder menu once it is there.
    private var opensFolderMenu = false

    /// "Choose a folder…": a folder panel (a sheet on this window).
    func chooseFolder() {
        if let url = Self.testFolderPanelResult { return folderChosen(url) }
        guard let window = browser?.window else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = true
        panel.prompt = "Add"
        if let folder = nextWorkplace.folder ?? AgentWorkplaceMemory.recentFolders.first { panel.directoryURL = folder }
        panel.beginSheetModal(for: window) { [weak self, weak panel] response in
            MainActor.assumeIsolated {
                guard response == .OK, let url = panel?.url else { return }
                self?.folderChosen(url)
            }
        }
    }

    /// From the panel, back in the menu it was opened from, where the folder now is.
    private func folderChosen(_ url: URL) {
        addFolder(url)
        reopenMenu("workIn")
    }

    private func chatChanged(_ change: AgentPaneChat.Change) {
        guard let pane = view, let chat else { return }
        switch change {
        case .entries(let indexes):
            pane.transcript.mediaDesk = chat.media
            pane.transcript.setLinkContext(linkContext(for: chat), updatingRows: true)
            pane.transcript.hidesRelays = !chat.isCoordinator
            pane.transcript.agentName = chat.choice.displayName
            pane.transcript.apply(chat.entries, changed: indexes)
            syncTryAgain()
            refreshEmpty()
            refreshWorking()
        case .reloaded:
            pane.transcript.mediaDesk = chat.media
            pane.transcript.setLinkContext(linkContext(for: chat), updatingRows: false)
            pane.transcript.hidesRelays = !chat.isCoordinator
            pane.transcript.agentName = chat.choice.displayName
            pane.transcript.reload(chat.entries, chat: ObjectIdentifier(chat))
            refreshEmpty()
            refreshWorking()
        case .options:
            refreshChips()
            if let name = openMenuName, name != "add", !isFolderMenuOpen { reopenMenu(name) }
        case .phase:
            refreshPhase()
            refreshSessions()
            refreshChips()
            historyChatPhaseChanged()
        case .folders:
            refreshFolderMenus()
        case .plan:
            pane.plan.show(chat.plan)
            pane.needsLayout = true
        case .usage:
            refreshUsage()
        case .name:
            refreshTitle()
        case .permission:
            showPermissionCard()
            refreshPhase()
        case .queue:
            refreshQueue()
        }
    }

    // MARK: Queue (2026-12-17)

    /// The box's words while the agent works, in its harness's terms.
    static func whileWorkingPlaceholder(_ chat: AgentPaneChat) -> String {
        let name = chat.choice.displayName
        let style = chat.queueStyle
        let steers = style.returnDelivers == .intoTurn && chat.canSteer
        // (Play-test) Short, so the keys after it fit the box ("Queue a message for Claude Code… ⌃return sends now" was cut).
        let first = steers && !style.waitsForAStep ? "Steer \(name)" : "Queue for \(name)"
        let keys = style.keysHint
        return keys.isEmpty ? "\(first)…" : "\(first)… \(keys)"
    }

    /// Send shows beside Stop while the agent works and the box has something to queue.
    private func refreshSendWhileRunning() {
        guard let pane = view else { return }
        let hasDraft = !pane.composer.string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || !(chat?.attachments.pending.isEmpty ?? true)
        pane.composerCard.offersSendWhileRunning = (chat?.isBusy ?? false) && hasDraft
        let steers = chat.map { $0.queueStyle.returnDelivers == .intoTurn && $0.canSteer && !$0.queueStyle.waitsForAStep } ?? false
        pane.sendButton.toolTip = chat?.questionForMessage != nil ? "Answer (return)" : chat?.isBusy == true ? (steers ? "Steer (return)" : "Queue (return)") : "Send"
    }

    /// Messages queued from this pane (tests).
    private(set) var queuedMessages = 0
    /// When Esc was last pressed in a harness that stops on a second press (Copilot).
    private var escapeArmedAt: Date?

    /// The queued rows, the box's hint, and any text the chat put back into the box.
    func refreshQueue() {
        guard let pane = view else { return }
        guard let chat else {
            pane.queueView.show([])
            return
        }
        if let restored = chat.takeDraftToRestore() {
            // One per line, before what is typed (Claude Code's ↑, Codex's restore), the caret at the end.
            let typed = pane.composer.string
            let text: String
            if let restoredReply = restored.replyTo, let existingReply = pane.composerCard.replyTo,
               restoredReply.conflicts(with: existingReply) {
                text = AgentMessageReply.mergedConflictingDraft(
                    takenBody: restored.text, takenReply: restoredReply,
                    existingBody: typed, existingReply: existingReply
                )
                pane.composerCard.replyTo = nil
            } else {
                text = typed.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? restored.text : restored.text + "\n" + typed
                if pane.composerCard.replyTo == nil, let reply = restored.replyTo {
                    pane.composerCard.replyTo = reply
                }
            }
            pane.composer.string = text
            pane.composer.setSelectedRange(NSRange(location: (text as NSString).length, length: 0))
            pane.composer.needsDisplay = true
            chat.putBackIntoBox(restored.files)
            pane.composerDidChange()
            refreshChips()
            if pane.window != nil { browserWindowFocus(pane.composer) }
        }
        pane.queueView.show(AgentPaneQueueView.rows(for: chat.personQueue, style: chat.queueStyle, canSteer: chat.canSteer,
                                                    agentName: chat.choice.displayName,
                                                    availableEntryIDs: Set(chat.entries.map(\.id))))
        pane.needsLayout = true
        refreshPhase()
    }

    /// A harness key in the box (see `AgentPaneQueueStyle`). True when it did something.
    private func queueKeyPressed(_ key: AgentPaneQueueKey) -> Bool {
        guard let pane = view, let chat, pane.popUpMenu == nil else { return false }
        let style = chat.queueStyle
        let typed = pane.composer.string.trimmingCharacters(in: .whitespacesAndNewlines)
        // Take back: ↑ on the first line (Claude Code, Antigravity, Copilot), ⌥↑ (Codex), ⌃U (OpenCode).
        if key == style.takeBackKey, !chat.personQueue.held.isEmpty {
            if chat.takeBackQueued(existingReply: pane.composerCard.replyTo) > 0 { return true }
            NSSound.beep()  // the box can't hold their files or a reply target conflicts with the current draft
            return true
        }
        // Send what is queued now (Claude Code's ⌃Return): the draft is queued behind them first.
        if key == style.sendNowKey, chat.isBusy || !chat.personQueue.isEmpty {
            if !typed.isEmpty || !chat.attachments.pending.isEmpty, chat.acceptsQueuedMessage { sendFromComposer(.returnKey, stopsTurn: true) }
            chat.sendQueuedNow()
            return true
        }
        // (Review) The other-way keys only while the agent works: before it, Tab, ⌥M (µ) and ⌃Q do their usual job.
        guard chat.acceptsQueuedMessage, chat.isBusy else { return false }
        if key == .leader { return style.otherWayKeys.contains(.leaderReturn) }
        guard style.otherWayKeys.contains(key), !typed.isEmpty || !chat.attachments.pending.isEmpty else { return false }
        sendFromComposer(key)
        return true
    }

    /// The permission card of the chat on screen (its first waiting question), or none.
    private func showPermissionCard() {
        guard let pane = view else { return }
        guard let chat, let request = chat.pendingPermission else {
            if !staysForNextQuestion(pane) { replaceCard(with: nil, in: pane) }
            return
        }
        // A question Aere asked for the agent (`ask_person`) doesn't cut into a form.
        let isLocal = chat.localQuestions.contains(request.id)
        if isLocal, staysForNextQuestion(pane) { return }
        guard pane.permissionCard?.request.id != request.id else { return }
        let card: AgentPanePermissionCard
        if let change = request.question?.change {
            let asked = AgentProjectChangeCard(request: request, change: change, agentName: chat.choice.displayName)
            asked.onYes = { [weak self, weak chat, weak asked] keys in
                guard let self, let chat, chat === self.chat else { return }
                if let problem = chat.approveChange(requestID: request.id, keys: keys) {
                    asked?.say(problem)
                } else {
                    self.view?.cue.answered(yes: true)
                }
            }
            asked.onHeightChange = { [weak self] in self?.view?.needsLayout = true }
            card = asked
        } else if let question = request.question {
            let linked = questionArtifact(for: question, in: chat)
            let originThread = chat.projectSpaceID != nil && !chat.isCoordinator ? BrowserWindowController.threadTitle(chat) : nil
            let asked = AgentPaneQuestionCard(request: request, question: question, agentName: chat.choice.displayName,
                                              logo: AgentBrandLogo.forAgent(chat.choice.kind.rawValue),
                                              draft: chat.questionDraft(for: request),
                                              linkedArtifact: linked,
                                              threadTitle: originThread)
            asked.holdsTurn = !isLocal
            asked.onMove = { [weak self, weak chat] way, draft in
                guard let self, let chat, chat === self.chat else { return }
                chat.moveInQuestions(requestID: request.id, way, draft: draft)
            }
            asked.onStop = { [weak self, weak chat] in
                guard let self, let chat, chat === self.chat else { return }
                self.cancelTurn()
            }
            let originProjectID = chat.projectSpaceID
            let originProfileID = chat.profileID ?? originProjectID.flatMap(AereProjects.project)?.profileID ?? browser?.currentSpace.profileID
            asked.onOpenArtifact = { [weak self] id in
                guard let self, let artifact = AereArtifacts.artifact(id),
                      artifact.projectID == originProjectID,
                      originProfileID == nil || artifact.profileID == originProfileID else {
                    self?.browser?.rootView.pageNotice.show("That artifact isn\u{2019}t available here any more.", kind: .info)
                    return
                }
                self.browser?.openArtifact(artifact.id)
            }
            asked.onViewThread = { [weak self, weak chat] in
                guard let self, let chat else { return }
                self.browser?.openProjectThread(ObjectIdentifier(chat))
            }
            asked.onHeightChange = { [weak self] in
                self?.view?.needsLayout = true
            }
            // (Decision cards) Several choices, or the person's own words.
            asked.onWords = { [weak self, weak chat] words in
                guard let self, let chat, chat === self.chat else { return }
                self.view?.cue.answered(yes: true)
                chat.answerQuestion(requestID: request.id, words: words)
            }
            card = asked
        } else {
            let offersAlways = ProjectCoordinator.offersAlwaysInProject(request, in: chat)
            card = AgentPanePermissionCard(request: request, agentName: chat.choice.displayName, cwd: chat.sessionWorkingFolder,
                                           alwaysInProject: offersAlways ? "Always allow in this project" : nil)
            card.planView?.markdown.onOpenLink = { [weak self] url in self?.openLink(url) }
            card.onAlwaysInProject = { [weak self, weak chat] in
                guard let self, let chat, chat === self.chat else { return }
                if ProjectCoordinator.allowInProject(requestID: request.id, in: chat) {
                    self.view?.cue.answered(yes: true)
                }
            }
        }
        // (#1739) The answer names its own question: a card that was replaced never answers the next one.
        let requestID = request.id
        card.onAnswer = { [weak self, weak chat] option in
            guard let self, let chat, chat === self.chat else { return }
            self.view?.cue.answered(yes: !request.refuses(option))
            chat.answerPermission(requestID: requestID, optionID: option)
        }
        nameAsThreadPane(card)
        replaceCard(with: card, in: pane)
    }

    private func questionArtifactCandidates(for chat: AgentPaneChat) -> [AgentQuestionArtifact] {
        guard let profileID = chat.profileID ?? chat.projectSpaceID.flatMap(AereProjects.project)?.profileID ?? browser?.currentSpace.profileID else {
            return []
        }
        return AereArtifacts.list(projectID: chat.projectSpaceID, profileID: profileID).map {
            AgentQuestionArtifact(id: $0.id, number: $0.number, title: $0.title, kind: $0.kind.rawValue, version: $0.latestVersion)
        }
    }

    private func sameTurnArtifactID(in chat: AgentPaneChat) -> UUID? {
        AgentQuestionReferences.sameTurnArtifactID(
            in: chat.entries,
            startsTurn: AgentPaneChat.startsTurn,
            artifactID: { entry in
                guard case .card(let row) = entry.kind,
                      case .artifact(let artifact) = row.kind,
                      artifact.state != .refused else { return nil }
                return artifact.artifact
            }
        )
    }

    private func questionArtifact(for question: AgentChatQuestion, in chat: AgentPaneChat) -> AgentQuestionArtifact? {
        let candidates = questionArtifactCandidates(for: chat)
        return AgentQuestionReferences.linkedArtifact(for: question, in: candidates, fallbackID: sameTurnArtifactID(in: chat))
    }

    /// (Question card) The questions of a form come one after the other: the agent's client sends the next one a moment
    /// after an answer. The answered card stands still until then, so the message box doesn't flash up in between.
    private func staysForNextQuestion(_ pane: AgentPaneView) -> Bool {
        guard let card = pane.questionCard, let form = card.request.form, let chat, chat.isRunning, chat.nextQuestionForm == form else { return false }
        guard !card.isSettled else { return true }
        card.isSettled = true
        Task { @MainActor [weak self, weak pane, weak card] in
            try? await Task.sleep(for: Self.nextQuestionWait)
            // (Another card took its place, or the pane shows another chat: nothing to do.)
            guard let self, let pane, let card, pane.permissionCard === card, self.view === pane else { return }
            self.replaceCard(with: nil, in: pane)
            self.showPermissionCard()  // one that waited for the form
        }
        return true
    }

    /// Longest an answered card waits for the form's next question.
    private static let nextQuestionWait: Duration = .seconds(1)

    /// Puts `card` up (or takes the one there away). The keyboard moves with it only when it was in the message box that
    /// gives way, or on the card that leaves: never from a page.
    private func replaceCard(with card: AgentPanePermissionCard?, in pane: AgentPaneView) {
        let old = pane.permissionCard
        guard old != nil || card != nil else { return }
        let responder = pane.window?.firstResponder as? NSView
        let wasInBox = responder?.isDescendant(of: pane.composer) ?? false
        let wasOnCard = old.flatMap { responder?.isDescendant(of: $0) } ?? false
        pane.setPermissionCard(card)
        if let asked = card as? AgentPaneQuestionCard {
            if wasOnCard || (wasInBox && pane.questionTakesBox) { browserWindowFocus(asked.keyboardTarget) }
            pane.layoutSubtreeIfNeeded()
            asked.arrive(fromBehind: old.map { $0.request.form != nil && $0.request.form == asked.request.form } ?? false)
        } else {
            // (A key that is typed when another card takes this one's place must not go on in the message box.)
            let isTypingKey = old is AgentProjectChangeCard && chat?.permissionQueue.contains { $0.id == old?.request.id } == true
            if wasOnCard, !isTypingKey {
                pane.layoutSubtreeIfNeeded()  // the message box is back first
                browserWindowFocus(pane.composer)
            }
            if let asked = card as? AgentProjectChangeCard {
                pane.layoutSubtreeIfNeeded()
                asked.arrive(fromBehind: false)
            }
        }
    }

    /// What Cue shows (docs/features/cue-mascot.md).
    private func refreshCue() {
        let status = chat.map { status(of: $0).kind }
        view?.cue.show(status, finish: chat.flatMap { $0.lastTurnWentWell ? $0.lastTurnEndedAt : nil }, chat: chat.map { AnyHashable(ObjectIdentifier($0)) },
                       began: chat?.turnStartedAt, doing: .init(chat?.workingLabel ?? ""), tools: status == .working ? chat?.runningTools ?? 0 : 0,
                       spentUntil: status == .failed || chat?.lastTurnFailed == true ? chat?.usage.spentUntil : nil)
    }

    /// The working mark under the last row: what the agent does now and the seconds so far.
    private func refreshWorking() {
        guard let pane = view else { return }
        defer { refreshCue() }
        if let chat, chat.phase == .waiting {
            pane.transcript.setWorking(.init(waiting: "Waiting for memory to free up"), phrase: "waiting for memory to free up")
            return
        }
        if let chat, chat.phase == .idle || chat.phase == .starting, chat.hasMessageWaiting, !pane.showsEmpty {
            // A message was sent and its agent isn't there yet.
            let phrase = chat.startingNote ?? "starting…"
            pane.transcript.setWorking(.init(instead: AgentStepWords.capitalized(phrase)), phrase: phrase)
            return
        }
        guard let chat, chat.isRunning else {
            pane.transcript.setWorking(nil)
            return
        }
        let phrase = isWaitingForYou ? "waiting for you" : chat.workingLabel
        if phrase == "waiting for you" {
            pane.transcript.setWorking(.init(waiting: "Waiting for you"), phrase: phrase)
            return
        }
        pane.transcript.setWorking(.init(steps: chat.stepsUnderWay, began: chat.turnStartedAt,
                                         instead: chat.isCoordinator ? ProjectNoteLine.reading(chat.entries) : nil), phrase: phrase)
    }

    /// The empty chat's suggestions show until the first message.
    /// The page says its coordinator is in another window.
    private var saidElsewhere = false

    /// (2026-12-16, review) The coordinator started or ended in another window: a page without a chat follows.
    func followCoordinatorElsewhere() {
        guard isOpen, isDesk, chat == nil, saidElsewhere != (coordinatorIsElsewhere && !threadBoxRequested) else { return }
        if !coordinatorIsElsewhere || threadBoxRequested, choicesLoaded { scheduleAutoStart() }
        refreshEmpty()
    }

    func refreshEmpty() {
        guard let pane = view else { return }
        guard let chat else {
            pane.showsEmpty = false
            showOpeningPage(in: pane)
            // (2026-12-16, review) A project's page whose coordinator is in another window says so (it starts nothing).
            let elsewhere = coordinatorIsElsewhere && !threadBoxRequested
            saidElsewhere = elsewhere
            pane.empty.show(noAgent: !elsewhere && choicesLoaded && readyChoices.isEmpty,
                            heading: elsewhere ? "The coordinator is open in another window. Click the project to go there." : nil)
            return
        }
        if isThreadPane {
            // A thread that says nothing yet is an empty transcript, never a new chat box.
            pane.showsEmpty = false
            return
        }
        let wasEmpty = pane.showsEmpty
        // (2026-12-16) A chat that starts with a message waiting (a thread continued with another agent, a hand-off) is
        // not an empty box: without this the composer jumped up under "What should we work on?" until it was sent.
        // Nor is a chat of the agent's own history while it is read: the box stays down.
        let restoring = (chat.resume != nil || !(chat.restoredEntries?.isEmpty ?? true)) && (chat.phase == .idle || chat.phase == .starting)
        pane.opening = nil
        pane.showsEmpty = chat.entries.isEmpty && chat.queuedMessages.isEmpty && !restoring
        if pane.showsEmpty { pane.empty.show(noAgent: false) }
        // Picking a folder is the new chat box's: it goes with its first message.
        if wasEmpty != pane.showsEmpty { refreshChips() }
        if wasEmpty, !pane.showsEmpty { forgetPickedFolder() }
    }

    /// A link in an answer opens in a new tab beside the chat (web and mail links only; the renderer drops the rest).
    func openLink(_ url: URL) {
        // (2026-12-16) A thread's link in an answer opens the thread in its project's panel (as its row does).
        if let key = AgentPaneThreadRefs.key(in: url) {
            openedLinks += 1
            browser?.openThreadLink(key)
            return
        }
        if let handle = AgentPaneArtifactRefs.handle(in: url) { return openArtifactRef(handle) }
        if let path = AereInlineRefs.file(inPress: url) { return showFile(path) }
        guard let scheme = url.scheme?.lowercased(), ["http", "https", "mailto"].contains(scheme) else { return }
        openedLinks += 1
        if scheme == "mailto" { NSWorkspace.shared.open(url); return }
        browser?.openTab(url: url, inBackground: false)
    }

    private func linkContext(for chat: AgentPaneChat) -> AgentPaneLinkContext {
        AgentPaneLinkContext.of(chat, fallbackProfileID: browser?.currentSpace.profileID)
    }

    /// An artifact handle link ("aere-artifact-ref:a23") in an answer opens it in the artifact viewer.
    private func openArtifactRef(_ handle: String) {
        openedLinks += 1
        let context = chat.map { linkContext(for: $0) }
            ?? AgentPaneLinkContext(projectID: nil, profileID: browser?.currentSpace.profileID)
        guard let artifact = AgentPaneArtifactRefs.artifacts(in: context)[handle] else {
            browser?.rootView.pageNotice.show("That artifact isn\u{2019}t available here any more.", kind: .info)
            return
        }
        browser?.openArtifact(artifact.id)
    }

    /// A file named in an answer. One that Aere keeps for an artifact shows the artifact. Any other is shown in Finder: an agent's words
    /// can name anything, and opening a file may run it.
    private func showFile(_ path: String) {
        openedLinks += 1
        if let (id, version) = AgentPaneFileLinks.artifact(path) {
            browser?.openArtifact(id, version: AereArtifacts.artifact(id)?.latestVersion == version ? nil : version)
            return
        }
        let file = URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
        guard (try? file.checkResourceIsReachable()) == true else {
            browser?.rootView.pageNotice.show("That file isn’t there.", kind: .problem)
            return
        }
        shownFile = file
        if Self.testRevealsInFinder { NSWorkspace.shared.activateFileViewerSelecting([file]) }
    }

    /// The file last shown in Finder (tests).
    private(set) var shownFile: URL?

    /// Links opened from answers (tests).
    private(set) var openedLinks = 0

    // MARK: Sending

    @objc private func sendPressed() { sendFromComposer() }
    @objc private func stopPressed() { cancelTurn() }

    /// Return in the composer / Send.
    /// `stopsTurn`: what is queued goes right after this, instead of what runs (`sendNowKey`).
    func sendFromComposer(_ key: AgentPaneQueueKey = .returnKey, stopsTurn: Bool = false) {
        // (Agent experience PR A) An archived project's composer is off.
        guard view?.composerCard.isArchivedOff != true else { return }
        guard let pane = view, let chat, let browser, !isSending else { return }
        if isNewChatBox, workplacePickerIsChecking || restartsNewChatForWorkplace {
            sendWaitingForFolder = key
            return
        }
        var text = pane.composer.string.trimmingCharacters(in: .whitespacesAndNewlines)
        // (PR 2, agent commands) One of the agent's terminal commands that is Aere's control here runs here, whatever
        // the chat is doing (as in its terminal); it never goes to the agent.
        if let command = AgentPaneAereCommand.match(text, kind: chat.choice.kind, besides: chat.listedCommands) {
            pane.closeMenu()
            // What follows a command that takes nothing ("/new fix the login bug") stays in the box, never lost.
            let kept = AgentPaneAereCommand.takesArgument(command.action) ? "" : command.argument
            pane.composer.string = kept
            pane.composer.needsDisplay = true
            pane.composerDidChange()
            runAereCommand(command.action, name: command.name, argument: command.argument, in: chat)
            return
        }
        // (PR MCP servers & skills) "/mcp" the agent doesn't take itself opens its Tools & skills, whatever the
        // chat is doing (like Aere's other controls: never queued for the agent).
        if AgentToolsChatCommand.opensTools(text, kind: chat.choice.kind, agentCommands: chat.commands), let window = browser.window {
            pane.closeMenu()
            pane.composer.string = ""
            pane.composerDidChange()
            AgentToolsSheetController.present(chat.choice.kind, project: chat.workplace.workingFolder, in: window)
            return
        }
        if let spelled = AgentPaneAereCommand.agentSpelling(text, kind: chat.choice.kind, besides: chat.listedCommands) { text = spelled }
        let hasFiles = !chat.attachments.pending.isEmpty
        // (Review) Codex's own commands (/review, /compact, …) take only typed words: its app-server has no place for
        // files, pictures or a selection there. They stay here for the next message rather than being dropped.
        if chat.choice.kind == .codex, let slash = CodexAppServerClient.slash(text),
           CodexAppServerClient.builtinCommands.contains(where: { $0.name == slash.name }),
           hasFiles || (chipsOn.contains(.selection) && pickedSelection != nil) {
            chat.showNote("Codex's /\(slash.name) takes only typed words. The files and selection stay here for your next message.")
            return
        }
        // (2026-12-27) A question is on screen: what is written under it is the answer to it, not one more message beside it.
        var asked = AgentChatQuestion.canBeAnswer(text) ? questionForMessage(in: chat) : nil
        if let card = asked, !chat.isAnsweredByMessage(card.request) {
            asked = nil
            // The harness's other keys (queue it for later, stop and send) mean just that.
            if key == .returnKey, !stopsTurn, !text.isEmpty || hasFiles {
                answer(card, saying: text, in: chat, of: pane)
                guard !chat.attachments.pending.isEmpty || chipsOn.contains(.selection) && pickedSelection != nil else { return }
                text = AgentPaneChat.withAnswer
            }
        }
        let beside = asked?.wordsBesideMessage ?? [], files = chat.attachments.pending.filter { $0.pastedLines == nil }.count
        let said = beside + [!text.isEmpty ? text : files > 0 ? AgentPaneChat.filesOnlyText(files) : "Pasted text"]
        let note = asked == nil ? [] : [AgentChatContent.text(chat.answerNote(beside: beside))]
        // (2026-12-17) While the agent works (or starts), the message is queued the way its harness does it.
        if chat.acceptsQueuedMessage {
            guard !text.isEmpty || hasFiles else { return }
            let realFiles = chat.attachments.pending.filter { !AgentPastedText.goesInline($0) }
            if text.isEmpty, !realFiles.isEmpty { text = AgentPaneChat.filesOnlyText(realFiles.count) }
            // A command waits for the turn's end (Claude Code holds commands until then).
            let delivery: AgentPaneQueueDelivery = text.hasPrefix("/") ? .afterTurn : (chat.queueStyle.delivery(for: key) ?? .afterTurn)
            pane.closeMenu()
            let picked = chipsOn.contains(.selection) ? pickedSelection : nil
            let part = chipsOn.contains(.part) ? shownPart : nil
            let gathered = AgentPaneContext.gather(selection: picked, part: part, from: browser,
                                                   embedded: chat.agentInfo?.acceptsEmbeddedContext ?? false)
            let reply = pane.composerCard.replyTo
            guard chat.queue(text, context: gathered.blocks + note, contextNames: gathered.names, delivery: delivery, answers: asked?.question, replyTo: reply) else {
                NSSound.beep()
                return
            }
            pane.composerCard.replyTo = nil
            if let asked { chat.closeQuestion(asked.request.id, saidInMessage: said) }
            queuedMessages += 1
            pane.cue.sent()
            chat.usedInSpace = browser.currentSpaceID
            if let session = chat.openSessionID {
                AgentPaneContext.audit(gathered, session: session, agentName: chat.choice.displayName)
            }
            pane.composer.string = ""
            pane.composer.needsDisplay = true
            pane.composerDidChange()
            refreshSendWhileRunning()
            chipsOn = [.part]  // (what is picked on the design still is)
            if picked != nil { pickedSelection = nil }
            refreshChips()
            return
        }
        if chat.takesMessageAgain, !text.isEmpty || hasFiles { return retryFailedChat() }
        guard !text.isEmpty || hasFiles, chat.phase == .ready || chat.phase == .resting else { return }
        // (2026-12-17) Only pasted text: the pasted words are the message (`AgentPaneChat.send` puts them in).
        let realFiles = chat.attachments.pending.filter { !AgentPastedText.goesInline($0) }
        if text.isEmpty, !realFiles.isEmpty { text = AgentPaneChat.filesOnlyText(realFiles.count) }
        pane.closeMenu()
        // (2026-12-12) Only a picked selection goes with the message; the agent looks up the page, tabs and history
        // itself (MCP tools `page`, `browser`, `history`).
        let picked = chipsOn.contains(.selection) ? pickedSelection : nil
        let part = chipsOn.contains(.part) ? shownPart : nil
        let gathered = AgentPaneContext.gather(selection: picked, part: part, from: browser,
                                               embedded: chat.agentInfo?.acceptsEmbeddedContext ?? false)
        // (Review) The box is emptied before the message goes: a wake that fails inside `send` puts the words back in it
        // (`restoreUnsentText`, from the phase change), and that must not be cleared afterwards. Refused: back as it was.
        let typed = pane.composer.string
        let reply = pane.composerCard.replyTo
        pane.composer.string = ""
        pane.composerCard.replyTo = nil
        pane.composer.needsDisplay = true
        pane.composerDidChange()
        guard chat.sendFromPerson(text, context: gathered.blocks + note, contextNames: gathered.names, replyTo: reply) else {
            if pane.composer.string.isEmpty {
                pane.composer.string = typed
                if pane.composerCard.replyTo == nil { pane.composerCard.replyTo = reply }
                pane.composerDidChange()
            }
            return
        }
        if let asked { chat.closeQuestion(asked.request.id, saidInMessage: said) }
        sentMessages += 1
        pane.cue.sent()
        chat.usedInSpace = browser.currentSpaceID
        if let session = chat.openSessionID {
            AgentPaneContext.audit(gathered, session: session, agentName: chat.choice.displayName)
        }
        // (Review) Send leaves Stop's side now that the box is empty (a programmatic clear doesn't tell the delegate).
        refreshSendWhileRunning()
        chipsOn = [.part]  // (what is picked on the design still is)
        if picked != nil { pickedSelection = nil }
        refreshChips()
    }

    /// The card on screen, when a message sent now answers it (`AgentPaneChat.questionForMessage`).
    private func questionForMessage(in chat: AgentPaneChat) -> AgentPaneQuestionCard? {
        guard let request = chat.questionForMessage, let card = view?.questionCard, card.request.id == request.id, !card.isSettled, card.isOldEnough
        else { return nil }
        return card
    }

    /// The box's words are the answer on `card`. Files and a picked selection stay in the box.
    private func answer(_ card: AgentPaneQuestionCard, saying text: String, in chat: AgentPaneChat, of pane: AgentPaneView) {
        let inlined = AgentPastedText.inline(text, files: chat.attachments.takePending())
        chat.attachments.putBack(inlined.files)
        let said = inlined.text.isEmpty ? AgentPaneChat.filesOnlyText(inlined.files.count) : inlined.text
        let words = card.wordsBesideMessage + [said]
        pane.closeMenu()
        // First: the form's next question takes the place of an empty box.
        pane.composer.string = ""
        pane.composer.needsDisplay = true
        pane.composerDidChange()
        pane.cue.answered(yes: true)
        chat.answerQuestion(requestID: card.request.id, words: words, message: inlined.text.isEmpty ? nil : AgentPaneAfar(said))
        refreshSendWhileRunning()
        refreshChips()
    }

    /// Esc / Stop.
    func cancelTurn() {
        guard let chat, chat.isBusy else { return }
        view?.cue.stopped()
        chat.cancel()
    }

    /// Esc in this window: cancels a running turn when the pane has the focus or its permission card is up. True when
    /// it was used.
    func handleEscape() -> Bool {
        // An open menu closes first.
        if isOpen, let pane = view, pane.popUpMenu != nil {
            pane.closeMenu()
            return true
        }
        guard isOpen, let pane = view, let chat, chat.isBusy else { return false }
        let responder = browser?.window?.firstResponder as? NSView
        let focused = responder.map { $0.isDescendant(of: pane) } ?? false
        guard focused || pane.permissionCard != nil else { return false }
        // (2026-12-17) Copilot stops on a second Esc within half a second ("Esc again to cancel").
        if chat.queueStyle.escapeTwiceToStop, pane.permissionCard == nil {
            if let armed = escapeArmedAt, Date().timeIntervalSince(armed) < 0.5 {
                escapeArmedAt = nil
            } else {
                escapeArmedAt = Date()
                pane.transcript.setWorking(.init(waiting: "Esc again to stop"), phrase: "esc again to stop")
                // (The next second's look at the turn says again what it does.)
                return true
            }
        }
        escCancels += 1
        cancelTurn()
        return true
    }

    // MARK: Chips

    /// The context this pane offers now: only a selection picked with the selection popup's agent button.
    var visibleChips: [AgentPaneChipKind] { (pickedSelection != nil ? [.selection] : []) + (shownPart != nil ? [.part] : []) }

    /// What is picked on the design on screen, where this chat could have made it (another chat can't open it).
    var shownPart: AgentPanePickedPart? {
        guard let pickedPart, let artifact = AereArtifacts.artifact(pickedPart.artifactID) else { return nil }
        return canChange(artifact) ? pickedPart : nil
    }

    private func canChange(_ artifact: AereArtifact) -> Bool {
        chat.map { $0.projectKey == artifact.chatKey || artifact.projectID != nil && $0.projectSpaceID == artifact.projectID } ?? false
    }

    /// Something was picked on a design's canvas (nil: nothing any more). `drop`: takes it back there.
    func offerPart(_ part: AgentPanePickedPart?, drop: (() -> Void)? = nil) {
        onDropPart = drop
        guard part != pickedPart else { return }
        pickedPart = part
        chipsOn.insert(.part)
        refreshChips()
    }

    private func dropPart() {
        let drop = onDropPart
        (pickedPart, onDropPart) = (nil, nil)
        drop?()
    }

    /// The person asks from a design itself: their words, about `part`, are an ordinary message of theirs to this chat. What stands in the
    /// box stays there.
    func say(_ text: String, about part: AgentPanePickedPart?, to chat: AgentPaneChat) -> Bool {
        guard let browser, !browser.isIncognito else { return false }
        let gathered = AgentPaneContext.gather(selection: nil, part: part, from: browser, embedded: false)
        let went = chat.acceptsQueuedMessage
            ? chat.queue(text, context: gathered.blocks, contextNames: gathered.names, delivery: chat.queueStyle.delivery(for: .returnKey) ?? .afterTurn)
            : chat.sendFromPerson(text, context: gathered.blocks, contextNames: gathered.names, takesFiles: false)
        guard went else { return false }
        if chat === self.chat {
            chat.usedInSpace = browser.currentSpaceID
            view?.cue.sent()
        }
        if let session = chat.openSessionID { AgentPaneContext.audit(gathered, session: session, agentName: chat.choice.displayName) }
        return true
    }

    /// The chat on screen, where its agent may change `artifact`.
    func chat(for artifact: AereArtifact) -> AgentPaneChat? {
        guard canChange(artifact), let chat, chat.phase != .closed, !chat.hasFailed else { return nil }
        return chat
    }

    /// The selection popup's agent button: `text` (selected on `url`) goes with the next message. Opens the pane when it
    /// is closed and focuses the composer.
    func attachSelection(_ text: String, url: String, title: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, browser?.isIncognito != true else { return }
        pickedSelection = AgentPanePickedSelection(text: String(trimmed.prefix(AgentPaneContext.maxSelectionCharacters)),
                                                   url: url, title: title)
        chipsOn.insert(.selection)
        if !isOpen { _ = open(animated: true) }
        refreshChips()
        view.map { browserWindowFocus($0.composer) }
    }

    /// The composer: files waiting, context tokens, the hint, the model and options pills.
    private func refreshChips() {
        guard let pane = view else { return }
        let card = pane.composerCard
        let visible = visibleChips
        let on = chipsOn.intersection(visible)
        card.setTokens(visible.filter { on.contains($0) }, part: shownPart?.name)
        card.setFiles(chat?.attachments.pending ?? [])
        nameAsThreadPane(card)
        card.hint.stringValue = ""
        // (Agents redesign PR 2) The chat's agent.
        if let chat {
            card.agentButton.isHidden = false
            card.agentButton.title = chat.choice.displayName
            card.agentButton.logo = AgentBrandLogo.forAgent(chat.choice.kind.rawValue)
            card.agentButton.setAccessibilityValue(chat.choice.kind.rawValue)
            card.agentButton.setAccessibilityLabel("Agent: \(chat.choice.displayName)")
            card.agentButton.toolTip = chat.choice.displayName
        } else {
            card.agentButton.isHidden = true
        }
        // Model and options: only what the agent itself offers ("Default model" until it says; none: no chip).
        if let model = chat?.modelOption, !model.choices.isEmpty {
            card.modelButton.isHidden = false
            let pay = model.currentPay
            // (What pays says more than who it comes from, which the tooltip and the menu say.)
            card.modelButton.title = pay == nil ? Self.shortName(model.currentName) : Self.shortModel(model.currentName)
            card.modelButton.pay = pay
            card.modelButton.setAccessibilityLabel(["Model", pay?.name].compactMap { $0 }.joined(separator: ", "))
            card.modelButton.shortTitle = Self.shortModel(model.currentName)
            card.modelButton.toolTip = [model.currentName, pay?.name, pay?.source].compactMap { $0 }.joined(separator: "\n")
            card.modelButton.setAccessibilityValue(model.currentValue)
            card.modelButton.isBusy = chat?.changingOption == model.id
        } else if let chat, chat.phase == .idle || chat.phase == .starting {
            card.modelButton.isHidden = false
            card.modelButton.title = "Default model"
            card.modelButton.shortTitle = nil
            card.modelButton.pay = nil
            card.modelButton.setAccessibilityLabel("Model")
            card.modelButton.toolTip = "Default model"
            card.modelButton.setAccessibilityValue("default")
            card.modelButton.isBusy = false
        } else {
            card.modelButton.isHidden = true
        }
        refreshFolderMenus()
        if let permission = chat?.permissionOption {
            card.permissionButton.isHidden = false
            card.permissionButton.title = Self.shortName(permission.currentName)
            let look = AgentModeLook(value: permission.currentValue, name: permission.currentName)
            card.permissionButton.glyph = ScribbleGlyph(mode: look)
            card.permissionButton.isRed = look == .free
            card.permissionButton.shortTitle = Self.shortMode(permission.currentName, look: look)
            card.permissionButton.toolTip = permission.currentName
            card.permissionButton.setAccessibilityValue(permission.currentValue)
            card.permissionButton.isBusy = chat?.changingOption == permission.id
        } else {
            card.permissionButton.isHidden = true
        }
        let others = chat?.otherOptions.filter { $0.isBoolean || !$0.choices.isEmpty } ?? []
        if others.isEmpty {
            card.optionsButton.isHidden = true
        } else {
            card.optionsButton.isHidden = false
            // (2026-12-16) One setting on the chip: the thinking level when the agent has one (its other settings, such as
            // Claude Code's fast mode, are in the same menu), so it never reads "Think: default · Fast mode: Off".
            let shown = others.first { $0.category == "thought_level" } ?? others[0]
            card.optionsButton.title = Self.optionSummary(shown)
            card.optionsButton.shortTitle = Self.shortOption(shown)
            card.optionsButton.toolTip = card.optionsButton.title
            card.optionsButton.setAccessibilityValue(others.map { "\($0.id)=\($0.currentValue)" }.joined(separator: ","))
            card.optionsButton.isBusy = others.contains { chat?.changingOption == $0.id }
        }
        card.needsLayout = true
        pane.composerDidChange()
    }

    /// "Claude Opus 4.5 (recommended)" → "Claude Opus 4.5".
    static func shortName(_ name: String) -> String {
        var out = name
        if let paren = out.range(of: " (") { out = String(out[..<paren.lowerBound]) }
        return AgentAttentionCaption.singleLine(out, limit: 28)
    }

    /// "Thinking: high", "Ask first", "Fast: on".
    static func optionSummary(_ option: AgentChatConfigOption) -> String {
        if option.isBoolean { return "\(shortName(option.name)): \(option.currentValue == "true" ? "on" : "off")" }
        switch option.category {
        case "thought_level": return "Think: \(shortName(option.currentName).lowercased())"
        case "mode": return shortName(option.currentName)
        default: return "\(shortName(option.name)): \(shortName(option.currentName))"
        }
    }

    /// The model without its provider, where the bar is narrow: "OpenCode / MiMo-V2.6-Flash" → "MiMo-V2.6-Flash".
    static func shortModel(_ name: String) -> String {
        shortName(name.range(of: " / ", options: .backwards).map { String(name[$0.upperBound...]) } ?? name)
    }

    /// The thinking level alone, where the bar is narrow: "High"; "Think" for the agent's own default.
    static func shortOption(_ option: AgentChatConfigOption) -> String? {
        guard option.category == "thought_level", !option.isBoolean else { return nil }
        return shortLevel(shortName(option.currentName))
    }

    static func shortLevel(_ level: String) -> String {
        switch level.lowercased() {
        case "default": "Think"
        case "medium": "Med"
        default: level.prefix(1).uppercased() + level.dropFirst()
        }
    }

    // MARK: Inkwell (the usage meter)

    /// "Tokens" is unfolded in the Inkwell menu, and whose are shown there (kept while the window lives).
    private var usageDetails = false
    private var usageSpan = RemoteUsage.Span.reply
    /// The ring the open Inkwell menu came from (the pane's, or the project page header's).
    private weak var usageAnchor: NSView?

    /// The ring was pressed: its menu opens (or closes when open).
    func toggleUsageMenu(from anchor: NSView) {
        if openMenuName == "usage" { view?.closeMenu(); return }
        guard chat != nil else { return }
        usageAnchor = anchor
        reopenMenu("usage")
    }

    private func usageMenuItems() -> [AgentPaneMenuItem] {
        guard let chat else { return [] }
        let sessionTokens = chat.tokenLedger.isEmpty ? nil : chat.tokenLedger.total
        let projectTokens = chat.projectSpaceID.flatMap { projectID -> RemoteUsage.TokenTotals? in
            let totals = ProjectTokenRollup.totals(in: projectID)
            return totals.isEmpty ? nil : totals
        }
        return AgentInkwell.items(chat.usage, agent: chat.choice.displayName, details: usageDetails, span: usageSpan,
                                  offersContextCommand: Self.canRunContextCommand(chat), tooOldForLimits: Self.tooOldForLimits(chat), notesMissingLimits: chat.choice.kind != .opencode,
                                  updateNote: Self.updateNote(chat), sessionTokens: sessionTokens, projectTokens: projectTokens,
                                  showAllAgents: true)
    }

    /// (2026-12-19) Antigravity before 1.5.31 has no `/usage`, so no plan limits: its version ("" when unknown but its
    /// command list lacks `/usage`), else nil.
    static func tooOldForLimits(_ chat: AgentPaneChat) -> String? {
        guard chat.choice.kind == .antigravity, !chat.usage.hasLimits else { return nil }
        let version = chat.agentInfo?.version
        switch AgentAntigravityRuntime.isOlder(version, than: AgentAntigravityRuntime.usageVersion) {
        case true?: return version
        case false?: return nil
        case nil: return !chat.commands.isEmpty && !chat.commands.contains { $0.name == "usage" } ? "" : nil
        }
    }

    /// What the usage menu says in place of "Update Antigravity": "Updating Antigravity…" while an update of it runs
    /// (from any pane or Settings, `AgentUpdates.running`), else how the one started in this chat went, for a while.
    static func updateNote(_ chat: AgentPaneChat) -> String? {
        if AgentUpdates.running.contains(chat.choice.kind) { return "Updating \(chat.choice.displayName)…" }
        guard let note = chat.agentUpdateNote, Date().timeIntervalSince(chat.agentUpdateNotedAt) < 600 else { return nil }
        // (2026-12-27) An open chat takes the new version by itself (`AgentNewVersions`): said only when that isn't at once.
        guard chat.runsOlderVersion else { return note }
        return !chat.canBeReopened ? "\(note) New chats use it." : chat.isAtWork ? "\(note) This chat moves to it when it's done." : note
    }

    /// (2026-12-27) `kind` was updated: a new chat that nobody wrote in yet has nothing to come back to, so its box starts again, as
    /// it was set. (The thread pane shows chats of the page's, which alone starts them: a thread's box moves on after its first turn.)
    func startNewChatAgain(with kind: AgentPaneAgentKind) {
        guard !isThreadPane, let chat, chat.choice.kind == kind, chat.isNewBox else { return }
        let menu = openMenuName
        restartNewChatAsSet()
        if let menu, self.chat !== chat { reopenMenu(menu) }
    }

    /// The chat an update was started in, or the box that took its place (`startNewChatAgain`), says how it went.
    private func noteUpdate(_ line: String, in chat: AgentPaneChat?, wasNew: Bool) -> AgentPaneChat? {
        let chat = wasNew && chat.map { $0.phase == .closed } ?? true ? self.chat : chat
        chat?.agentUpdateNote = line
        return chat
    }

    /// "Update Antigravity": the agent's own updater (or a fresh copy of Aere's own), then a line in the chat saying how
    /// it went.
    private func updateAgentForLimits() {
        guard let chat else { return }
        let kind = chat.choice.kind
        let name = chat.choice.displayName
        // Counts as running from here, before the update's Task starts, so a menu reopened meanwhile says "Updating…"
        // instead of offering it again; the Task clears it however the update ends.
        guard kind == .antigravity, let update = AgentUpdates.start(kind, name: name) else { return }
        let wasNew = chat.isNewBox
        chat.agentUpdateNote = nil
        chat.appendAereNotice("Updating \(name)…")
        Task { @MainActor [weak self, weak chat] in
            defer { if self?.openMenuName == "usage" { self?.reopenMenu("usage") } }
            do {
                let line = try await update.value
                let chat = self?.noteUpdate(line, in: chat, wasNew: wasNew) ?? chat
                chat?.appendAereNotice(chat.flatMap(Self.updateNote) ?? line)
            } catch {
                chat?.appendAereNotice("Aere couldn't update \(name). \(error.localizedDescription)")
            }
        }
    }

    /// Which other Macs the chat's agent works on, in the same places as the rings.
    private func refreshMachines() {
        guard let pane = view else { return }
        if isThreadPane {
            browser?.projectDeskStorage?.threadsPanel.threadBar.machineChip.show(chat?.projectKey)
        } else {
            pane.machineChip.show(chat?.projectKey)
            browser?.projectDeskStorage?.header.machineChip.show(chat?.projectKey)
        }
    }

    /// The rings (the pane's and, on a project's page, its header's) and an open Inkwell menu show the chat's usage now.
    private func refreshUsage() {
        guard let pane = view else { return }
        refreshMachines()
        let sessionTokens = chat.flatMap { $0.tokenLedger.isEmpty ? nil : $0.tokenLedger.total }
        let projectTokens = chat?.projectSpaceID.flatMap { projectID -> RemoteUsage.TokenTotals? in
            let totals = ProjectTokenRollup.totals(in: projectID)
            return totals.isEmpty ? nil : totals
        }
        if isThreadPane {
            browser?.projectDeskStorage?.threadsPanel.threadBar.usageButton.show(chat?.usage, sessionTokens: sessionTokens, projectTokens: projectTokens)
            browser?.projectDeskStorage?.threadsPanel.threadBar.needsLayout = true
        } else {
            pane.usageButton.show(chat?.usage, sessionTokens: sessionTokens, projectTokens: projectTokens)
            browser?.projectDeskStorage?.header.usageButton.show(chat?.usage, sessionTokens: sessionTokens, projectTokens: projectTokens)
        }
        if openMenuName == "usage" {
            if chat == nil { pane.closeMenu() } else { reopenMenu("usage") }
        }
    }

    /// "See what fills the context": the agent's own `/context`, sent as a message (it shows in the chat as its answer).
    /// Offered only while the chat can take a message, so it never waits in (or replaces) the person's draft, and it
    /// never becomes the chat's title.
    private func runContextCommand() {
        guard let chat, Self.canRunContextCommand(chat) else { return }
        _ = chat.send("/context", context: [], contextNames: nil, takesFiles: false, setsTitle: false)
    }

    private static func canRunContextCommand(_ chat: AgentPaneChat) -> Bool {
        (chat.phase == .ready || chat.phase == .resting) && chat.commands.contains { $0.name == "context" }
    }

    // MARK: Menus (add, model, options)

    /// The menu open now (`add`, `workIn`, `model`, `options`, …), nil when none (tests).
    private(set) var openMenuName: String?
    /// Choice rows of the open menu → (option, value).
    private var menuChoices: [String: (option: String, value: String)] = [:]

    @objc private func addPressed() {
        if isFolderMenuOpen { view?.closeMenu() } else { toggleMenu("add") }
    }
    @objc private func modelPressed() { toggleMenu("model") }
    @objc private func optionsPressed() { toggleMenu("options") }
    @objc private func permissionsPressed() { toggleMenu("permissions") }

    private func toggleMenu(_ name: String) {
        if openMenuName == name { view?.closeMenu(); return }
        reopenMenu(name)
    }

    /// `commands`: the "/" menu's matches when the caller has them already (they are worked out once per keystroke).
    private func reopenMenu(_ name: String, commands: [AgentChatCommand]? = nil) {
        guard let pane = view, chat != nil else { return }
        let items: [AgentPaneMenuItem]
        let anchor: NSView
        // (Back from a folder's page the rows are the same ones.)
        if name == "workIn", !isFolderMenuOpen { folderPicker.reset() } else if name == "workIn", openMenuName == "folder" { folderPicker.clearSearch() }
        switch name {
        case "agent": items = agentMenuItems(); anchor = pane.composerCard.agentButton
        case "workIn": items = folderMenuItems(); anchor = pane.composerCard.addButton
        case "folder":
            items = folderPageItems()
            anchor = pane.composerCard.addButton
            // (It left the chat meanwhile.)
            if items.isEmpty { return reopenMenu("workIn") }
        case "add": items = addMenuItems(); anchor = pane.composerCard.addButton
        case "model": items = modelMenuItems(); anchor = pane.composerCard.modelButton
        case "permissions": items = permissionMenuItems(); anchor = pane.composerCard.permissionButton
        case "commands": items = commandMenuItems(commands ?? matchingCommands); anchor = pane.composerCard
        case "history": items = historyMenuItems(); anchor = pane.historyButton
        case "usage": items = usageMenuItems(); anchor = usageAnchor ?? pane.usageButton
        default: items = optionsMenuItems(); anchor = pane.composerCard.optionsButton
        }
        if openMenuName == name, let menu = pane.popUpMenu {
            menu.setItems(items)
            nameAsThreadPane(menu)
            // Re-sized now: the menu was sized for its earlier rows ("Asking…"), and a row past its old bottom
            // ("Show more") couldn't be clicked until the next layout.
            pane.placeMenu()
            menu.layoutSubtreeIfNeeded()
            return
        }
        let menu = AgentPaneMenuView(name: name, items: items)
        menu.onPick = { [weak self] item in self?.menuPicked(item) }
        menu.onUse = { [weak self] item in self?.useForNewChats(item) }
        menu.rowMenu = { [weak self] row in self?.historyRowMenu(row) }
        menu.onSpan = { [weak self] span in
            self?.usageSpan = span
            self?.reopenMenu("usage")
        }
        nameAsThreadPane(menu)
        if name == "workIn" || name == "folder" {
            let back: () -> Void = { [weak self] in self?.reopenMenu(name == "folder" ? "workIn" : "add") }
            menu.addHead(name == "folder" ? pagedFolder.map { FileManager.default.displayName(atPath: $0.path) } : nil, back: back)
            menu.escapes = back
        }
        if name == "workIn" {
            menu.addSearch("aere.agentPane.workIn.search", placeholder: "Search folders") { [weak self] in self?.searchFolders($0) }
        }
        pane.openMenu(menu, from: anchor)
        openMenuName = name
        if let field = menu.searchBox?.field { browser?.window?.makeFirstResponder(field) }
    }

    /// (2026-12-12) Files, images and folders only: the agent looks up the page, tabs and history itself.
    private func addMenuItems() -> [AgentPaneMenuItem] {
        let canAdd = (chat?.attachments.pending.count ?? 0) < AgentPaneAttachmentStore.maxFiles
        let images = chat?.agentInfo?.acceptsImages ?? true
        let agent = chat?.choice.displayName ?? "This agent"
        let folders = chatFolders
        var folder = AgentPaneMenuItem.tile("aere.agentPane.add.folder", "Folder", glyph: .folder, help: "Folders \(agent) works in")
        folder.badge = folders.isEmpty ? nil : folders.count
        folder.isWaiting = folders.contains(where: \.isWaiting)
        return [
            .tile("aere.agentPane.add.files", "Files", glyph: .note, help: "Attach files (⌘U)", isEnabled: canAdd),
            .tile("aere.agentPane.add.photos", "Images", glyph: .photo,
                  help: images ? "Attach images" : "\(agent) gets the image's path, not the picture", isEnabled: canAdd),
            folder,
        ]
    }

    static let projectModelID = "aere.agentPane.option.projectModel"
    static let updateForModelsID = "aere.agentPane.model.update"

    private func modelMenuItems() -> [AgentPaneMenuItem] {
        menuChoices = [:]
        guard let option = chat?.modelOption, !option.choices.isEmpty else {
            // (Agents redesign PR 2) Not known yet: the agent says which models it has once it has started.
            let name = chat?.choice.displayName ?? "The agent"
            return [.heading("Model"), .note("\(name) lists its models once it has started. Until then it uses its default.")]
        }
        let choices = option.grouped, isGrouped = choices.contains { $0.group != nil }
        // One for all of them stands at the top.
        let all = isGrouped ? nil : AgentPay.shared(choices.map(\.pay))
        var items: [AgentPaneMenuItem] = [.models(of: option.name.isEmpty ? "Model" : option.name, pay: all)]
        // A new model may need a newer version of the agent. On top: a long list hides its end.
        if let chat, let note = Self.updateNote(chat) {
            items.append(.note(note))
        } else if let chat, AgentPaneServices.launcher?.hasOwnProgram(chat.choice.kind) == true {
            items.append(AgentPaneMenuItem(kind: .action, id: Self.updateForModelsID, title: "Update \(chat.choice.displayName)"))
        }
        var group: String?
        var over = all
        // (A row's identifier goes by the agent's own order.)
        let places = Dictionary(option.choices.enumerated().map { ($1.value, $0) }, uniquingKeysWith: { first, _ in first })
        for (index, choice) in choices.enumerated() {
            if let g = choice.group, g != group {
                over = AgentPay.shared(choices.filter { $0.group == g }.map(\.pay))
                if index > 0 { items.append(.separator) }
                items.append(.models(of: g, pay: over))
                group = g
            }
            let id = "aere.agentPane.option.\(option.id).\(places[choice.value] ?? index)"
            menuChoices[id] = (option.id, choice.value)
            var item = AgentPaneMenuItem(kind: .choice, id: id, title: choice.name, detail: choice.description,
                                         isOn: choice.value == option.currentValue, isEnabled: chat?.changingOption == nil)
            if choice.pay != over { item.pay = choice.pay }
            items.append(item)
        }
        // (Project models) A thread on a model of its own can go back to the project's.
        if let chat, chat.projectSpaceID != nil, !chat.isCoordinator, chat.pickedModel != nil {
            items.append(AgentPaneMenuItem(kind: .choice, id: Self.projectModelID, title: "Same as the project's threads",
                                           isEnabled: chat.changingOption == nil))
        }
        // (Project models) In a project the pick is the project's coordinator's, or this one thread's.
        items.append(.note(chat?.projectSpaceID == nil ? "Your pick is kept for \(chat?.choice.displayName ?? "this agent")'s next chats."
                           : chat?.isCoordinator == true ? "Your pick is kept for this project's coordinator (Context ▸ Models)."
                           : "Only for this thread. The project's threads: Context ▸ Models."))
        return items
    }

    /// The agent's own updater, from the model menu.
    private func updateAgentForModels() {
        guard let chat, let update = AgentUpdates.start(chat.choice.kind, name: chat.choice.displayName) else { return }
        let wasNew = chat.isNewBox
        reopenMenu("model")
        Task { @MainActor [weak self, weak chat] in
            do {
                _ = self?.noteUpdate(try await update.value, in: chat, wasNew: wasNew)
            } catch {
                chat?.appendAereNotice("Aere couldn't update \(chat?.choice.displayName ?? "the agent"). \(error.localizedDescription)")
            }
            if self?.openMenuName == "model" { self?.reopenMenu("model") }
        }
    }

    // MARK: The agent chip (Agents redesign PR 2)

    @objc private func agentChipPressed() {
        if !choicesLoaded { loadChoices() } else if openMenuName != "agent" { recheckAgents() }
        toggleMenu("agent")
    }

    /// (PR agent commands) An agent installed while Aere runs shows in the picker without a relaunch: when the picker
    /// opens or Aere comes to the front, the agents not found before are looked for again (a look at their programs'
    /// files, no shell), and only when one is there now does detection run again. The open picker updates when it's done.
    /// (Review) Only with Agents on and this pane open; one look at a time for every window (the last window's answer
    /// reloads them all), at most every `agentRecheckInterval`.
    func recheckAgents() {
        guard AereSettings.shared.agentsEnabled, isOpen, choicesLoaded, !isThreadPane, Self.agentRecheckTask == nil,
              Date().timeIntervalSince(Self.lastAgentRecheck) > Self.agentRecheckInterval else { return }
        let missing = knownChoices.filter { !$0.isAvailable && $0.setupInstallsAgent }.map(\.kind)
        guard !missing.isEmpty else { return }
        Self.lastAgentRecheck = Date()
        agentRechecks += 1
        if let override = AgentPaneServices.testChoicesOverride {
            for controller in Self.all where controller.choicesLoaded && override != controller.knownChoices { controller.loadChoices() }
            return
        }
        guard let launcher = AgentPaneServices.launcher else { return }
        Self.agentRecheckTask = Task { @MainActor in
            defer { Self.agentRecheckTask = nil }
            guard await launcher.hasNewAgentPrograms(missing), AereSettings.shared.agentsEnabled else { return }
            launcher.forgetDetection()
            for controller in Self.all where controller.choicesLoaded { controller.loadChoices() }
        }
    }
    /// (Review) Shortest time between two looks (tests set 0, so Aere coming to the front during setup can't use it up).
    static var agentRecheckInterval: TimeInterval = 2
    private static var lastAgentRecheck = Date.distantPast
    private static var agentRecheckTask: Task<Void, Never>?
    /// (Tests) The next recheck may run at once.
    static func resetAgentRecheck() { lastAgentRecheck = .distantPast }
    /// Rechecks that ran (tests).
    private(set) var agentRechecks = 0

    /// "Pick an agent" (before the first message) or "Switch agent" (after it): only agents ready to chat.
    private func agentMenuItems() -> [AgentPaneMenuItem] {
        guard let chat else { return [] }
        let isNew = chat.isNewChat
        var items: [AgentPaneMenuItem] = [.heading(isNew ? "Pick an agent" : "Switch agent")]
        var listed = readyChoices
        if !listed.contains(where: { $0.kind == chat.choice.kind }) { listed.insert(chat.choice, at: 0) }
        let last = AgentPaneLastAgent.load()
        for choice in listed {
            let isCurrent = choice.kind == chat.choice.kind
            let detail = isNew ? AgentPaneAgentPicking.line(for: choice.kind, isLast: choice.kind == last)
                : AgentPickUp.maker(of: choice.kind.rawValue) ?? ""
            var item = AgentPaneMenuItem(kind: .choice, id: "aere.agentPane.agent.\(choice.kind.rawValue)", title: choice.displayName,
                                         detail: detail)
            item.isOn = isCurrent
            item.logo = AgentBrandLogo.forAgent(choice.kind.rawValue)
            items.append(item)
        }
        items.append(.note(isNew ? AgentPaneAgentPicking.pickFootnote : AgentPickUp.footnote))
        return items
    }

    /// An agent was picked in the agent menu: before the first message the new chat starts again with it; after, it goes on with the
    /// chat at once.
    func agentPicked(_ kind: AgentPaneAgentKind) {
        // Its own agent again: a switch that waits doesn't go on.
        if kind == chat?.choice.kind { chat?.agentSwitch?.callOff() }
        guard let chat, kind != chat.choice.kind,
              let choice = readyChoices.first(where: { $0.kind == kind })
                ?? (host?.knownChoices ?? knownChoices).first(where: { $0.kind == kind && $0.isAvailable })
        else { return }
        if isThreadPane, chat.isNewChat {
            // (Review) Nobody wrote in it yet: it starts again with this agent, its words and files kept for it.
            host?.closePanelThread()
            browser?.startAgentThread(kind, task: "")
        } else if isThreadPane {
            host?.switchAgent(of: chat, to: choice)
        } else if chat.isNewChat || chat.isNewCoordinatorBox {
            restartNewChat(with: choice)
        } else {
            switchAgent(of: chat, to: choice)
        }
    }

    /// (Agents redesign PR 2) The new chat box on screen starts again (another agent, folder or copy): the empty chat
    /// ends (its own copy goes with it) and a new one starts where "Work in" now says. Nothing happens once something
    /// was said.
    func restartNewChat(with choice: AgentPaneAgentChoice? = nil) {
        guard let current = chat, current.isNewChat || current.isNewCoordinatorBox, !current.startedByCoordinator else { return }
        let choice = choice ?? current.choice
        // The folders added to it go along (`draftFollowsChat`).
        let folders = current.folders.map(\.again)
        if current.isCoordinator, let space = current.projectSpaceID {
            // (PR 4) The coordinator's box with another agent: the project's coordinator agent changes with it.
            let place = current.workplace
            closeChat(current, ask: false, reselect: false)
            kept.putBy(folders, in: .coordinator(project: space))
            AereProjects.edit(space) { $0.coordinator = choice.kind }
            startChat(choice, workplace: place, project: AgentProjectStart(spaceID: space, isCoordinator: true), isNewChatBox: true)
            return
        }
        putCarriedAttachmentsBy()
        // (2026-12-22) Only to a box for the same place; else they wait with its words for the next one there (`closeChat`).
        if current.projectSpaceID == currentProjectSpaceID {
            carriedAttachments = current.attachments.handOverPending()
            carriedBox = .newChat(project: currentProjectSpaceID)
        }
        // (PR 97 review) A project's thread box stays a thread box with the other agent (not the coordinator's page).
        let wasThreadBox = current.projectSpaceID != nil
        keepingPickedFolder { closeChat(current, ask: false, reselect: false) }
        if wasThreadBox { threadBoxRequested = true }
        if current.projectSpaceID == currentProjectSpaceID { kept.putBy(folders, in: .newChat(project: currentProjectSpaceID)) }
        startChat(choice, isNewChatBox: true)
    }

    /// (Agents redesign PR 2) A particular chat is about to start (a project's thread, "@agent"): no new chat box starts
    /// by itself meanwhile. Pair with `releaseNewChatBox()`.
    func holdNewChatBox() { pendingStarts += 1 }
    /// (2026-12-16) A particular chat is about to start here.
    var isStartPending: Bool { pendingStarts > 0 }

    func releaseNewChatBox() {
        pendingStarts = max(0, pendingStarts - 1)
        if chat == nil, choicesLoaded, isOpen { scheduleAutoStart() }
    }

    /// The new chat box on screen gives way to a chat that starts now, unless something is typed in it.
    func replaceEmptyNewChat() {
        guard let current = chat, current.isNewChat,
              view?.composer.string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true else { return }
        keepingPickedFolder { closeChat(current, ask: false, reselect: false) }
    }

    /// Files of a new chat box that is starting again, for the box that replaces it.
    private var carriedAttachments: AgentPaneCarriedFiles?
    /// The box they were added to.
    private var carriedBox = AgentPaneDrafts.Box.newChat(project: nil)

    /// (Nightly review) The box that would take the carried files won't start: they never go to another chat.
    /// (2026-12-22, review) They wait with its words for the next box in the same place.
    private func putCarriedAttachmentsBy() {
        kept.keep(carriedAttachments, in: carriedBox)
        carriedAttachments = nil
    }

    /// Chats continued with another agent (tests).
    private(set) var agentSwitches = 0

    /// (2026-12-27) "Switch agent": `choice` goes on with `chat` in its place, with all that was said, its folder and what is in its box. The
    /// chat gets one line of it ("Codex picks up"); the note behind that goes to the agent with the next message, or at once when the one
    /// before was cut off (`AgentPaneChat.takeOver`). Nothing is asked. Until then, picking the agent before again takes it all back.
    /// While the chat is still being opened or its turn stops it waits, and the latest pick counts.
    func switchAgent(of chat: AgentPaneChat, to choice: AgentPaneAgentChoice) {
        let last = chat.agentSwitch
        last?.task.cancel()
        chat.agentSwitch = AgentPaneSwitch(task: Task { [weak self, weak chat] in
            // (The one picked before may be waiting for the turn to stop: that one gives the chat back first.)
            await last?.task.value
            await Self.waitUntilOpened(chat)
            guard let self, let chat else { return }
            guard !Task.isCancelled, self.chats.contains(where: { $0 === chat }) else { return self.letGoOn(chat) }
            guard !chat.isBeingReopened else {
                self.browser?.rootView.pageNotice.show("That chat is still being opened. Try again in a moment.", kind: .problem)
                return self.letGoOn(chat)
            }
            // Nothing went to the one picked before: the chat is still the one before that's.
            guard let from = chat.isTakingOver ? await self.takeBack(from: chat) : chat else { return }
            if from === chat || from.choice.kind != choice.kind, await self.handOver(from, to: choice) != nil { return }
            self.letGoOn(from)
        })
    }

    /// No agent took over from `chat`: what waited for one goes to its own. Unless yet another was picked: that one gets it.
    private func letGoOn(_ chat: AgentPaneChat) {
        guard chat.phase != .closed, !isPickedAgain(chat) else { return }
        if chat.held.isEmpty { _ = chat.takeHeld() } else if !chats.contains(where: { $0 === chat }) { chat.keep(chat.takeHeld()) } else if !chat.isSetAside { chat.goOnAfterAll() }
    }

    /// This switch was called off by the pick of yet another agent, which goes on after it.
    private func isPickedAgain(_ chat: AgentPaneChat) -> Bool { Task.isCancelled && chat.agentSwitch?.isCalledOff == false }

    /// (Mini, 2026-12-25) Its agent still brings back what was said: without it there is nothing to pass on.
    private static func waitUntilOpened(_ chat: AgentPaneChat?) async {
        let end = Date().addingTimeInterval(30)
        while let chat, chat.isBeingReopened, Date() < end, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(100)) }
    }

    /// `chat` goes on with `choice` in its place. `key`: the one it gets there (a phone picked the agent), else its own. Nil: it couldn't.
    func handOver(_ chat: AgentPaneChat, to choice: AgentPaneAgentChoice, key: UUID? = nil) async -> AgentPaneChat? {
        if chat.isTakingOver {
            guard let earlier = await takeBack(from: chat) else { return nil }
            let next = await handOver(earlier, to: choice, key: key)
            if next == nil { letGoOn(earlier) }
            return next
        }
        await Self.waitUntilOpened(chat)
        guard !chat.isSetAside, !chat.isBeingReopened, !Task.isCancelled, chats.contains(where: { $0 === chat }) else { return nil }
        let wasCutOff = chat.wasCutOff
        var unsent = chat.stopForNext()
        unsent.carriesOn = key == nil && (wasCutOff || unsent.carriesOn)
        // Its last words are kept, and two agents never work in one folder.
        let end = Date().addingTimeInterval(3)
        while chat.isBusy, Date() < end, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(50)) }
        // (What the turn already had of the queue, and didn't get to.)
        unsent.afar += chat.takeWaitingFromAfar()
        unsent = unsent + chat.takeHeld()
        guard let index = chats.firstIndex(where: { $0 === chat }), chat.phase != .closed, browser?.isClosingWindow == false else {
            if chat.phase != .closed { chat.keep(unsent) }
            return nil
        }
        // Another agent was picked meanwhile, its own say.
        guard !Task.isCancelled else {
            if isPickedAgain(chat) { chat.hold(unsent) } else { chat.goOnAfterAll(with: unsent) }
            return nil
        }
        let queued = chat.takeDraftToRestore()
        queued.map { chat.putBackIntoBox($0.files) }
        let typed = [chat.takeUnsentText(), queued?.text, takeDraft(of: chat)].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "\n\n")
        let wasHere = chat === self.chat, wasInPanel = !isThreadPane && chat === threadPane?.chat
        if chat.isNewChat, unsent.isEmpty {
            // Its only message had not gone out: the agent starts with that, from the box.
            chat.goOnAfterAll(with: unsent)
            if !typed.isEmpty { giveDraft(typed, to: chat) }
            if wasHere { restartNewChat(with: choice) } else if wasInPanel { threadPane?.agentPicked(choice.kind) }
            return nil
        }
        let files = chat.attachments.handOverPending()
        keepsPanel = wasInPanel
        closeChat(chat, ask: false, reselect: false, setsAside: true)  // (its record is saved with its session)
        keepsPanel = false
        let project = chat.projectSpaceID.map {
            AgentProjectStart(spaceID: $0, isCoordinator: chat.isCoordinator, startedByCoordinator: chat.startedByCoordinator,
                              origin: chat.isCoordinator ? nil : chat.threadOrigin, key: chat.projectKey)
        }
        let next = startChat(choice, workplace: Self.place(after: chat), project: project, shows: false, profileID: chat.profileID,
                             takingOver: (chat, unsent, unsent.carriesOn), key: key)
        if let next {
            agentSwitches += 1
            next.agentSwitch = chat.agentSwitch
            EarlierChats.carry(from: chat, to: next)
            chat.stepBehind()
            takePlace(of: chat, at: index, next)
        } else {
            chats.insert(chat, at: min(index, chats.count))
            follow(chat)
            chat.goOnAfterAll(with: unsent)
        }
        show(next ?? chat, wasHere: wasHere, wasInPanel: wasInPanel, words: typed, files: files)
        return next
    }

    /// The chat goes on with the agent before, as it was.
    func goBack(from chat: AgentPaneChat) async {
        guard let earlier = await takeBack(from: chat) else { return }
        letGoOn(earlier)
    }

    /// The chat with the agent before, as it was, before the picked one got anything. What waits for an agent is `held`. Nil: it did.
    private func takeBack(from chat: AgentPaneChat) async -> AgentPaneChat? {
        guard let index = chats.firstIndex(where: { $0 === chat }) else { return nil }
        let wasHere = chat === self.chat, wasInPanel = !isThreadPane && chat === threadPane?.chat
        guard var (earlier, unsent) = chat.giveBack() else { return nil }
        let queued = chat.takeDraftToRestore()
        queued.map { chat.putBackIntoBox($0.files) }
        let typed = [chat.takeUnsentText(), queued?.text, takeDraft(of: chat)].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "\n\n")
        let files = chat.attachments.handOverPending()
        // Before the other one ends: the folder they share is this one's again.
        chats.insert(earlier, at: index)
        follow(earlier)
        keepsPanel = wasInPanel
        closeChat(chat, ask: false, reselect: false)
        keepsPanel = false
        if earlier.wasEndedForNext, let again = startAgain(earlier, words: "", shows: false) {
            unsent.afar += earlier.takeUnsentFromAfar()
            earlier = again
        }
        earlier.hold(unsent)
        earlier.agentSwitch = chat.agentSwitch
        show(earlier, wasHere: wasHere, wasInPanel: wasInPanel, words: typed, files: files)
        // Before another one takes over and writes its own. (One that a phone picked had a key of its own.)
        if chat.projectKey == earlier.projectKey { await EarlierChats.dropOwnPart(of: chat.projectKey) } else { EarlierChats.drop(chat.projectKey) }
        return earlier
    }

    private func takePlace(of chat: AgentPaneChat, at index: Int, _ next: AgentPaneChat) {
        guard let now = chats.firstIndex(where: { $0 === next }), now != index, index < chats.count else { return }
        chats.insert(chats.remove(at: now), at: index)
    }

    /// `chat` is on screen where the one before it was, with what was in the box.
    private func show(_ chat: AgentPaneChat, wasHere: Bool, wasInPanel: Bool, words: String, files: AgentPaneCarriedFiles?) {
        if let files { chat.attachments.adopt(files) }
        // (Play-test 2026-12-27) Its rows are drawn right here: told a moment later that they are new, the chat drew them all again, and the line
        // was there at once instead of drawing itself.
        chat.flush()
        if wasHere {
            view?.transcript.goesOn(as: ObjectIdentifier(chat))
            selectByItself(chat)
        } else if wasInPanel {
            threadPane?.view?.transcript.goesOn(as: ObjectIdentifier(chat))
            setPanelThread(chat)
            browser?.refreshProjectDesk()
        }
        if !words.isEmpty { giveDraft(words, to: chat) }
        refreshChips()
        refreshSessions()
        ProjectSpaces.changed()
    }

    /// Where a chat works that goes on in `chat`'s place: right where that one did. A copy that is gone is made again.
    private static func place(after chat: AgentPaneChat) -> AgentChatWorkplace {
        let place = chat.workplace
        guard !place.needsCopy, !place.needsWorkbench, let folder = place.workingFolder, !AgentWorkplaceMemory.isFolder(folder.path) else { return place }
        guard place.mode == .ownCopy, let project = place.folder else { return .none }
        var again = AgentChatWorkplace.ownCopy(of: project)
        again.copyStartPoint = place.branch ?? place.copyStartPoint
        return again
    }

    /// (PR agent commands) The person's words a failed start never sent go back in the box, ahead of anything typed
    /// since (review: never held back for later), and their files show in it again.
    private func restoreUnsentText() {
        guard let pane = view, let chat, let text = chat.takeUnsentText() else {
            refreshChips()
            return
        }
        let typed = pane.composer.string.trimmingCharacters(in: .whitespacesAndNewlines)
        pane.composer.string = typed.isEmpty ? text : text + "\n\n" + typed
        pane.composerDidChange()
        unsentRestores += 1
        refreshChips()
    }

    /// (Review) Try again shows under the chat's newest "Your message wasn't sent" only, and only while it has failed.
    private func syncTryAgain() {
        view?.transcript.tryAgainNoticeID = isThreadPane ? nil : chat?.retryNoticeID
    }
    /// Words put back after a failed start (tests).
    private(set) var unsentRestores = 0

    /// (PR agent commands) Try again under "Your message wasn't sent": the same chat starts again. (Review) It is the
    /// same conversation when the agent has one: its session reopens (as a relaunch reopens it), with its model; a
    /// project's chat reopens from its own record (its rows, who started it). Then the words that didn't go, and the
    /// files in the box, go as its message. If it can't start, the words stay in the box.
    func retryFailedChat() {
        guard !isThreadPane, let failed = chat, failed.hasFailed, let pane = view else { return }
        let typed = pane.composer.string.trimmingCharacters(in: .whitespacesAndNewlines)
        let unsent = failed.takeUnsentText()
        let words = [unsent, typed.isEmpty ? nil : typed].compactMap { $0 }.joined(separator: "\n\n")
        let picked = chipsOn.contains(.selection) ? pickedSelection : nil
        let part = chipsOn.contains(.part) ? shownPart : nil
        fillBox(nil)  // (2026-12-22) they go with this chat, and are no other's unsent words
        guard let next = startAgain(failed, words: words, shows: true) else { return refreshChips() }
        // What was written on another device goes first, as a message of its own.
        next.goOnFromAfar(failed.takeUnsentFromAfar())
        if !words.isEmpty || !next.attachments.pending.isEmpty {
            // (Pasted text chips go in as the message's words: not counted as files.)
            let realFiles = next.attachments.pending.filter { !AgentPastedText.goesInline($0) }.count
            let text = words.isEmpty ? (realFiles == 0 ? "" : AgentPaneChat.filesOnlyText(realFiles)) : words
            // Sent once it is ready (as the person's own message, with the files in its box, and what they picked on a page).
            let gathered = browser.map { AgentPaneContext.gather(selection: picked, part: part, from: $0, embedded: false) }
            if let gathered, picked != nil || part != nil, next.queue(text, context: gathered.blocks, contextNames: gathered.names, delivery: .afterTurn) {
                (chipsOn, pickedSelection) = ([.part], nil)
            } else {
                _ = next.deliver(text, from: nil)
            }
        }
        refreshChips()
    }

    /// (iPhone, 2026-12-24) A message from another device goes to a chat that failed: it starts again for it. This Mac's screen shows it
    /// where it showed the failed one, and the keyboard stays where it is. What was written there before and never went goes along. Nil:
    /// it can't start, and stays as it was.
    func startAgain(_ failed: AgentPaneChat, forRemote message: AgentPaneAfar) -> Bool? {
        let wasHere = failed === chat, wasInPanel = !isThreadPane && failed === threadPane?.chat
        // What the person wrote here and didn't go: queued, waiting for a start, or only typed (the panel keeps its own by the thread's key).
        let queued = failed.takeDraftToRestore()
        queued.map { failed.putBackIntoBox($0.files) }
        let words = [failed.takeUnsentText(), queued?.text, wasInPanel ? nil : takeDraft(of: failed)].compactMap { $0 }.filter { !$0.isEmpty }
        keepsPanel = wasInPanel
        let next = startAgain(failed, words: "", shows: false)
        keepsPanel = false
        let shown = next ?? failed
        // Before it shows: an empty one would take the new chat box's words and files.
        let unsent = next == nil ? [] : failed.takeUnsentFromAfar()
        // (The same one again: only once.)
        let isAgain = unsent.contains { $0.text == message.text && $0.files.map(\.id) == message.files.map(\.id) }
        next?.goOnFromAfar(unsent)
        let isTaken = isAgain ? next.map { _ in true } : next?.takeFromAfar(message)
        shown.usedInSpace = failed.usedInSpace
        if wasHere { selectByItself(shown) } else if wasInPanel, let next {
            setPanelThread(next)
            browser?.refreshProjectDesk()
        }
        if !words.isEmpty { giveDraft(words.joined(separator: "\n\n"), to: shown) }
        return isTaken
    }
    /// The thread in the panel gives way to itself, started again: the panel stays, and so does the keyboard in its box.
    private var keepsPanel = false

    /// `failed` as a new chat: the same conversation, settings and files. `words`: they go back into its box if it can't start (nil).
    private func startAgain(_ failed: AgentPaneChat, words: String, shows: Bool) -> AgentPaneChat? {
        let choice = readyChoices.first { $0.kind == failed.choice.kind } ?? failed.choice
        // (Review) Only a session the agent wrote (or one it listed and this chat reopened): one made just before the
        // start failed isn't on disk, and reopening it would only fail again.
        let session = failed.writtenSessionID ?? failed.resume?.id
        let resume = session.map { AgentPaneResume(id: $0, cwd: failed.sessionWorkingFolder ?? failed.resume?.cwd, title: failed.title) }
        var place: AgentChatWorkplace = .none
        if failed.workplace.needsCopy {
            place = failed.workplace  // (Its copy couldn't be made: that is what is tried again.)
        } else if let folder = failed.workplace.workingFolder, AgentWorkplaceMemory.isFolder(folder.path),
           !AgentChatResumeFolder.isAereChatFolder(folder.standardizedFileURL) {
            place = failed.workplace.mode == .ownCopy ? failed.workplace.folder.map { .ownCopy(of: $0) } ?? .sameFolder(folder)
                : .sameFolder(folder)
            // (iPhone) A new copy begins where that one did.
            if place.mode == .ownCopy { place.copyStartPoint = failed.workplace.copyStartPoint }
        }
        retries += 1
        // The files move out before the chat closes (closing removes its folder).
        let files = failed.attachments.handOverPending()
        let spaceID = failed.projectSpaceID
        let key = failed.projectKey
        let isCoordinator = failed.isCoordinator
        let earlier = ProjectChatStore.stored(failed.entries)
        let origin = failed.threadOrigin
        let byCoordinator = failed.startedByCoordinator
        let number = failed.projectThreadNumber
        // (Review) Its own settings (model, Plan or ask-before-edits mode, thinking) go with it, not Settings' defaults.
        // (Project models) Not a project chat's model: the project (or the thread's own pick) says it, as it is now.
        let modelID = failed.projectSpaceID == nil ? nil
            : (failed.modelOption ?? AgentPaneOptionsMemory.last(for: failed.choice.kind).first(where: \.isModel))?.id
        let picks = failed.shownPicks.filter { $0.key != modelID }, mode = failed.modeOfFirstMessage
        // It leaves the window but its folder stays until the next chat has it (a resumed session works on in its own
        // copy: closing first could clean that copy away under it). A project chat's record is saved with its session.
        let index = chats.firstIndex { $0 === failed } ?? chats.count
        closeChat(failed, ask: false, reselect: false, setsAside: true)
        var next: AgentPaneChat?
        isTryingAgain = !words.isEmpty || files != nil || !failed.unsentFromAfar.isEmpty
        if failed.isTakingOver, let earlier = failed.before {
            // Its agent never got anything: it takes over from the one before once more.
            next = startChat(choice, model: failed.model, workplace: Self.place(after: earlier),
                             project: spaceID.map { AgentProjectStart(spaceID: $0, isCoordinator: isCoordinator, startedByCoordinator: byCoordinator,
                                                                      origin: isCoordinator ? nil : origin, key: key) },
                             shows: shows, profileID: failed.profileID, takingOver: (earlier, failed.unsentForAgain, failed.carriesOnByItself), key: key)
            if next != nil { failed.handOnBefore() }
        } else if let spaceID {
            if var record = ProjectChatStore.record(key) {
                // (Review) Always from its record when there is one (no session yet: a fresh one, with the same key,
                // number and rows), so no second record of it is left behind. A session made just before the start
                // failed isn't reopened: the one before it is (or none).
                if failed.writtenSessionID == nil, record.sessionID == failed.agentSessionID { record.sessionID = failed.resume?.id }
                next = reopenProjectChat(record, shows: shows, model: failed.model)
            } else {
                // Never saved (it never took a message): the same key and number all the same.
                let start = AgentProjectStart(spaceID: spaceID, isCoordinator: isCoordinator, startedByCoordinator: byCoordinator,
                                              origin: isCoordinator ? nil : origin)
                let startPlace = isCoordinator ? AereProjects.project(spaceID).flatMap { ProjectCoordinator.workplace(for: $0) } ?? place : place
                next = startChat(choice, model: failed.model, workplace: startPlace, project: start, shows: shows, startsWhenWritten: shows)
                if let next {
                    next.projectKey = key
                    next.projectThreadNumber = number
                    next.restoredEntries = ProjectChatStore.kinds(earlier)
                    next.showSavedEntries(drawn: next === chat)
                }
            }
        } else {
            // (Play-test) It starts now, not when written: the reopened session's replay comes first, and the words go
            // after it (a resting chat woken by them drew the replay into their bubble).
            next = startChat(choice, model: failed.model, resume: resume, workplace: resume == nil ? place : nil, shows: shows,
                             profileID: failed.profileID)
            // Another device goes on showing it under the same key. If its session can't be loaded, that may stay the key of the earlier one.
            if resume == nil {
                next?.keepGivenKey(key)
                next?.keepName(of: failed)
            } else {
                next?.savedKey = key
                next?.keepsSavedKey = true
            }
        }
        isTryingAgain = false
        guard let next else {
            // It couldn't start (Agents off, an archived project…): the failed chat comes back as it was, words and files
            // in its box.
            chats.insert(failed, at: min(index, chats.count))
            follow(failed)
            if let files { failed.attachments.adopt(files) }
            if shows { select(failed) }
            if !words.isEmpty { giveDraft(words, to: failed) }
            return nil
        }
        if next.addedFolders.isEmpty { next.takeFolders(of: failed) }
        endSetAside(failed)
        if failed.projectSpaceID != nil {
            next.setPickedModel(failed.pickedModel)
            next.setPickedEffort(failed.pickedEffort, forModel: failed.pickedEffortModel)
        }
        next.carryPicks(picks)
        if let mode { next.mustStart(in: mode) }
        if !failed.notesItself, !next.isTakingOver { next.openingNote = failed.owedNote }
        if let files { next.attachments.adopt(files) }
        return next
    }
    /// Try again presses (tests).
    private(set) var retries = 0

    // MARK: Recent (Agents redesign PR 2)

    /// The profile the pane was last on screen with.
    private var shownProfileID: UUID?

    /// The window's Space was deleted (another one shows), or belongs to another profile now.
    func followProfile() {
        if view != nil, browser?.currentSpace.profileID != shownProfileID { projectContextChanged() }
    }

    /// (Managing things) A chat was renamed or deleted: the lists on screen follow.
    func chatListChanged() {
        refreshRecent()
        refreshTitle()
        if openMenuName == "history" { reopenMenu("history") }
    }

    /// "Recent" under the new chat box: this window's other chats with their state, then saved chats (this project's on
    /// its page) whose agent is ready, the one used last first; five at most (up to eight when more are open).
    /// (2026-12-25) Outside projects only those of the window's profile, as in the sidebar: it named every profile's chats.
    private func refreshRecent() {
        guard let pane = view, let profile = browser?.currentSpace.profileID else { return }
        var items: [AgentPaneRecentItem] = []
        let project = currentProjectSpaceID
        for open in chats.sorted(by: { $0.lastUsedAt > $1.lastUsedAt }) where open !== chat && open.projectSpaceID == project && !open.isNewChat {
            guard project != nil || Self.belongsToProfile(open, activeProfile: profile) else { continue }
            var state = status(of: open).line
            if open.hasUnseenFinish { state = "Ready to review ✓" }
            items.append(AgentPaneRecentItem(kind: open.choice.kind, title: chatName(of: open), state: state,
                                             target: .open(ObjectIdentifier(open))))
        }
        let rows = min(max(5, items.count), 8), ready = Set(readyChoices.map(\.kind))
        for saved in AgentPaneRecentChats.load() where saved.spaceID == project {
            if items.count >= rows { break }
            guard project != nil || saved.profileID == profile else { continue }
            // One whose agent isn't there has Aere's copy.
            guard ready.contains(saved.kind) || ChatCopies.has(saved.wireKey, profile: saved.profileID) else { continue }
            // (Review) A chat opened only to read has no agent session yet, but is this one. So is one that failed: it is listed above.
            if chats.contains(where: { $0.phase != .closed && $0.listedSessionID == saved.sessionID }) || ProjectDeletion.isHidden(saved) { continue }
            items.append(AgentPaneRecentItem(kind: saved.kind, title: ProjectSpaces.recentTitle(saved), state: AgentPaneRecentItem.day(saved.savedAt),
                                             target: .saved(saved)))
        }
        let name = project.flatMap { AereProjects.project($0)?.name }
        pane.recentList.show(Array(items.prefix(rows)), projectName: name)
        pane.needsLayout = true
    }

    /// A Recent row: a chat of this window shows; a saved one reopens (the top row is "Keep going").
    func recentPicked(_ item: AgentPaneRecentItem) {
        switch item.target {
        case .open(let key):
            if let open = chats.first(where: { ObjectIdentifier($0) == key }), let index = chats.firstIndex(where: { $0 === open }) {
                if let current = chat, current.isDisposableWhenEmpty { closeChat(current, ask: false, reselect: false) }
                selectChat(at: chats.firstIndex(where: { $0 === open }) ?? index)
            }
        case .saved(let saved):
            if let open = chatHolding(saved.sessionID) {
                select(open)
                return
            }
            guard !Self.sessionInUse(saved.sessionID, besides: self) else {
                browser?.rootView.pageNotice.show("That chat is open in another window.", kind: .problem)
                return
            }
            // (2026-12-16, review) A Recent row that wasn't refreshed yet never reopens a chat being deleted.
            guard !AgentChatRemoval.isGone(saved.sessionID, kind: saved.kind) else {
                browser?.rootView.pageNotice.show("That chat is being deleted. Press Undo to keep it.", kind: .problem)
                return
            }
            guard let choice = choiceToReopen(saved.kind) ?? choiceToRead(saved) else { return openWhenAgentsAreKnown(saved) }
            reopenedRecents += 1
            if let current = chat, current.isDisposableWhenEmpty, current.isNewChat { closeChat(current, ask: false, reselect: false) }
            let project = saved.spaceID.flatMap { id in currentProjectSpaceID == id ? AgentProjectStart(spaceID: id) : nil }
            startChat(choice, resume: saved.resume, project: project, profileID: saved.profileID)
        }
    }

    /// Its agent isn't on this Mac any more, but Aere has a copy of what was said.
    private func choiceToRead(_ saved: AgentPaneLastChat) -> AgentPaneAgentChoice? {
        guard !isLookingForAgents, ChatCopies.has(saved.wireKey, profile: saved.profileID) else { return nil }
        return knownChoices.first { $0.kind == saved.kind }
    }

    /// The agent of a saved chat that was picked isn't known (yet).
    private func openWhenAgentsAreKnown(_ saved: AgentPaneLastChat) {
        guard isLookingForAgents, isOpen else {
            let name = AereAgent(kind: saved.kind).displayName
            browser?.rootView.pageNotice.show("\(name) isn't set up on this Mac. Set it up in \(AgentPaneChat.settingsPlace) to open this chat.", kind: .problem)
            return
        }
        if let current = chat {
            if current.isDisposableWhenEmpty, current.isNewChat { closeChat(current, ask: false, reselect: false) }
            select(nil)
        }
        chatOnItsWay = saved
        // (Leaving the chat above can have asked for them, and had the answer.)
        guard isLookingForAgents else { return openChatOnItsWay() }
        guard let pane = view else { return }
        pane.title = tabTitle
        pane.headerLogo.logo = AgentBrandLogo.forAgent(saved.kind.rawValue)
        browser?.agentChatTabTitleChanged()
        refreshPhase()
        refreshEmpty()
        browserWindowFocus(pane.composer)  // as with a chat that opens at once: what is typed right after the click is for it
    }

    /// Something else was picked, or the chat was closed or deleted (`sessionID`: only when it is that one).
    func forgetChatOnItsWay(_ sessionID: String? = nil) {
        guard let saved = chatOnItsWay, sessionID == nil || saved.sessionID == sessionID else { return }
        select(nil)
    }

    /// The agents are known: the saved chat that waited for them opens, with what was typed for it meanwhile.
    private func openChatOnItsWay() {
        guard let saved = chatOnItsWay else { return }
        let typed = view.flatMap { AgentPaneDrafts.draft($0.composer.string) }
        if typed != nil { fillBox(nil) }
        chatOnItsWay = nil
        leavesKeyboard = !hasFocus && browser?.window?.firstResponder is NSView
        defer { leavesKeyboard = false }
        recentPicked(AgentPaneRecentItem(kind: saved.kind, title: ProjectSpaces.recentTitle(saved), state: "", target: .saved(saved)))
        if let typed {
            if let chat {
                giveDraft(typed, to: chat)
            } else {
                // (The new chat box is back, maybe with words of its own.)
                let waiting = view.flatMap { AgentPaneDrafts.draft($0.composer.string) }
                fillBox([typed, waiting].compactMap { $0 }.joined(separator: "\n\n"))
            }
        }
        guard chat == nil, let pane = view else { return }
        pane.title = tabTitle
        pane.headerLogo.logo = nil
        browser?.agentChatTabTitleChanged()
    }

    /// Saved chats reopened from Recent (tests).
    private(set) var reopenedRecents = 0

    /// Opens Settings ▸ AI Agents (the no-agent line, a signed-out agent's notice, a project's first-run card).
    static func openAgentSettings() {
        settingsOpens += 1
        AgentPaneSignInMemory.offerAgain()
        if let testOpensSettings { return testOpensSettings() }
        AereAppController.shared.showSettings().tabsView.select("agents", animated: false)
    }

    /// Tests: counts and replaces opening Settings.
    private(set) static var settingsOpens = 0
    static var testOpensSettings: (() -> Void)?

    // MARK: Aere's commands (PR 2: the agent's terminal commands that are Aere's controls here)

    /// Aere's commands run (tests).
    private(set) var aereCommandsRun: [String] = []

    /// Does what the agent's terminal command does, with Aere's own control (`AgentPaneAereCommand`).
    private func runAereCommand(_ action: AgentPaneAereCommand, name: String, argument: String, in chat: AgentPaneChat) {
        aereCommandsRun.append(name)
        switch action {
        case .newChat:
            if chat.projectSpaceID != nil, !isThreadPane, let panel = browser?.projectDeskStorage?.threadsPanel {
                // A project's chats: its New thread.
                panel.openNewThreadCard()
            } else if chat.projectSpaceID != nil {
                chat.showNote("A project's new chat is a thread: press + New thread.")
            } else {
                startNewChat(like: chat)
            }
        case .earlierChats:
            if isThreadPane || chat.projectSpaceID != nil {
                chat.showNote("This project's chats are in its Threads list.")
            } else {
                toggleMenu("history")
            }
        case .model:
            pickOrOpen(chat.modelOption, argument: argument, menu: "model", in: chat, what: "model")
        case .permissions:
            pickOrOpen(chat.permissionOption, argument: argument, menu: "permissions", in: chat, what: "permission mode")
        case .options:
            if chat.otherOptions.isEmpty {
                chat.showNote("\(chat.choice.displayName) has no other settings for this model.")
            } else {
                toggleMenu("options")
            }
        case .usage:
            guard let pane = view else { return }
            var anchor: NSView = pane.usageButton
            if isThreadPane, let bar = browser?.projectDeskStorage?.threadsPanel.threadBar.usageButton { anchor = bar }
            else if pane.usageButton.isHidden, let header = browser?.projectDeskStorage?.header.usageButton,
                    header.window != nil, !header.isHiddenOrHasHiddenAncestor { anchor = header }
            if openMenuName == "usage" { pane.closeMenu() }
            toggleUsageMenu(from: anchor)
        case .rename:
            if argument.isEmpty {
                guard let pane = view else { return }
                pane.composer.string = "/\(name) "
                pane.composerDidChange()
                chat.showNote("Type the new name after /\(name).")
            } else {
                chat.rename(argument)
                refreshTitle()
                chat.showNote("Renamed to \(AgentAttentionCaption.singleLine(argument, limit: 80)).")
            }
        case .attach:
            chooseFiles()
        case .copy:
            guard let answer = chat.lastAnswerText else { return chat.showNote("There's no answer to copy yet.") }
            // The pane's one pasteboard (a code block's Copy uses it too): tests swap in a private one.
            let board = AgentPaneCodeBlockView.pasteboard
            board.clearContents()
            board.setString(answer, forType: .string)
            chat.showNote("Copied the last answer.")
        case .accounts:
            Self.openAgentSettings()
        case .help:
            guard let pane = view else { return }
            // "/help review": the menu, filtered by what was asked about (its first word, without a "/" of its own).
            let asked = argument.split(whereSeparator: \.isWhitespace).first.map { String($0.drop { $0 == "/" }) } ?? ""
            pane.composer.string = "/" + asked
            pane.composerDidChange()
            refreshCommandMenu()
        case .close:
            if chat.isCoordinator {
                chat.showNote("The coordinator stays with its project. Close the project's page instead.")
            } else {
                closeChat(chat, ask: true)
            }
        case .status:
            chat.showNote(statusLine(of: chat))
        }
    }

    /// A new chat with the same agent in the same folder (the chat on screen goes on in the strip, as New Chat).
    private func startNewChat(like current: AgentPaneChat) {
        var place: AgentChatWorkplace = .none
        if let folder = current.workplace.workingFolder, AgentWorkplaceMemory.isFolder(folder.path),
           !AgentChatResumeFolder.isAereChatFolder(folder.standardizedFileURL) {
            place = current.workplace.mode == .ownCopy ? current.workplace.folder.map { .ownCopy(of: $0) } ?? .sameFolder(folder)
                : .sameFolder(folder)
        }
        // (2026-12-22) What followed the command ("/new fix the login bug") is the new chat's.
        if case .chat = draftHome(of: current), let typed = takeDraft(of: current) { kept.add(typed, to: .newChat(project: nil)) }
        if current.isDisposableWhenEmpty || current.isNewChat { closeChat(current, ask: false, reselect: false) }
        let choice = readyChoices.first { $0.kind == current.choice.kind } ?? current.choice
        let folders = current.folders.map(\.again)
        guard let next = startChat(choice, model: current.model, workplace: place) else { return select(nil) }
        next.startWith(folders)
    }

    /// "/model sonnet": the choice whose name or value starts with it (or holds it); none or no argument: the chip's menu.
    private func pickOrOpen(_ option: AgentChatConfigOption?, argument: String, menu: String, in chat: AgentPaneChat, what: String) {
        guard let option else { return chat.showNote("\(chat.choice.displayName) doesn't offer a \(what) choice here.") }
        let wanted = argument.lowercased()
        guard !wanted.isEmpty else { return toggleMenu(menu) }
        let match = option.choices.first { $0.value.lowercased() == wanted || $0.name.lowercased() == wanted }
            ?? option.choices.first { $0.name.lowercased().hasPrefix(wanted) || $0.value.lowercased().hasPrefix(wanted) }
            ?? option.choices.first { $0.name.lowercased().contains(wanted) || $0.value.lowercased().contains(wanted) }
        guard let match else {
            chat.showNote("No \(what) called “\(AgentAttentionCaption.singleLine(argument, limit: 60))”.", isProblem: true)
            return toggleMenu(menu)
        }
        guard match.value != option.currentValue else { return chat.showNote("Already \(match.name).") }
        chat.setOption(option.id, value: match.value)
        chat.showNote("Switched to \(match.name).")
    }

    /// `/status` for an agent without one of its own over ACP: one line from what Aere knows.
    private func statusLine(of chat: AgentPaneChat) -> String {
        var parts = [chat.choice.displayName]
        if let model = chat.modelOption { parts.append("Model: \(model.currentName)") }
        if let permission = chat.permissionOption { parts.append("Permissions: \(permission.currentName)") }
        if let folder = chat.sessionWorkingFolder ?? chat.workplace.workingFolder?.path {
            parts.append("Folder: " + (folder as NSString).abbreviatingWithTildeInPath)
        }
        if let used = chat.usage.contextUsed, let size = chat.usage.contextSize, size > 0 {
            parts.append("Context: \(Int((Double(used) / Double(size) * 100).rounded()))% (\(used.formatted()) of \(size.formatted()) tokens)")
        }
        return parts.joined(separator: " · ")
    }

    // MARK: Slash commands (the agent's own, as in its terminal)

    /// The agent's commands that start with what's typed after "/" (nil when the message isn't a bare "/word").
    private var commandQuery: String? {
        guard let text = view?.composer.string, text.hasPrefix("/"), !text.contains(" "), !text.contains("\n") else { return nil }
        return String(text.dropFirst()).lowercased()
    }

    /// (PR agent commands) Every command the agent lists, as its terminal does (the menu scrolls); the cap only guards
    /// against an agent that lists thousands.
    static let maxListedCommands = 500

    /// The agent's own commands (and skills seen on disk since it listed them), then the commands of its terminal that
    /// are Aere's controls here (`AgentPaneAereCommand`), the agent's winning a name both have.
    private var matchingCommands: [AgentChatCommand] {
        guard let query = commandQuery, let chat else { return [] }
        let listed = chat.listedCommands
        let all = listed + AgentPaneAereCommand.menuCommands(for: chat.choice.kind, besides: listed)
        return all.filter { query.isEmpty || $0.name.lowercased().hasPrefix(query) }
            .prefix(Self.maxListedCommands).map { $0 }
    }

    /// (PR agent commands) The "/" menu row the arrow keys are on (a command's name; nil: none, so Return sends).
    private(set) var keyedCommand: String?

    /// Typing "/" lists the agent's own commands above the composer; a click, Tab or Return on a highlighted row fills
    /// the command in.
    private func refreshCommandMenu() {
        guard let pane = view else { return }
        let matches = matchingCommands
        if matches.isEmpty {
            if openMenuName == "commands" { pane.closeMenu() }
            keyedCommand = nil
            return
        }
        guard openMenuName == nil || openMenuName == "commands" else { return }
        // A menu that opens now has nothing highlighted; one that stays keeps its row while that still matches.
        if openMenuName != "commands" || !matches.contains(where: { $0.name == keyedCommand }) { keyedCommand = nil }
        reopenMenu("commands", commands: matches)
        showKeyedCommand()
    }

    private func showKeyedCommand() {
        guard openMenuName == "commands", let menu = view?.popUpMenu else { return }
        menu.setKeyed(keyedCommand.map { "aere.agentPane.command.\($0)" })
    }

    /// (PR agent commands) A key in the composer while the "/" menu is open: ↑ ↓ move the highlight, Tab fills in the
    /// highlighted command (or the first), Return fills in a highlighted one (with none, Return sends as always), Esc
    /// closes the menu. False: the key does what it always does.
    func commandMenuKey(_ key: AgentPaneComposerTextView.MenuKey) -> Bool {
        guard openMenuName == "commands", let pane = view, pane.popUpMenu != nil else { return false }
        let names = matchingCommands.map(\.name)
        guard !names.isEmpty else { return false }
        let index = keyedCommand.flatMap { names.firstIndex(of: $0) }
        switch key {
        case .down:
            keyedCommand = names[index.map { min(names.count - 1, $0 + 1) } ?? 0]
            showKeyedCommand()
        case .up:
            keyedCommand = names[index.map { max(0, $0 - 1) } ?? names.count - 1]
            showKeyedCommand()
        case .fill:
            fillCommand(keyedCommand ?? names[0])
        case .accept:
            guard let keyed = keyedCommand else { return false }
            fillCommand(keyed)
        case .close:
            keyedCommand = nil
            pane.closeMenu()
        }
        return true
    }

    /// Puts "/name " in the composer, ready for what goes after it.
    private func fillCommand(_ name: String) {
        guard let pane = view else { return }
        keyedCommand = nil
        pane.closeMenu()
        pane.composer.string = "/\(name) "
        pane.composer.needsDisplay = true
        pane.composerDidChange()
        browserWindowFocus(pane.composer)
    }

    private func commandMenuItems(_ matches: [AgentChatCommand]) -> [AgentPaneMenuItem] {
        var items: [AgentPaneMenuItem] = [.heading("\(chat?.choice.displayName ?? "Agent") commands")]
        // (PR 2) The agent's terminal commands that are Aere's controls come last, under their own heading.
        let ownNames = Set((chat?.listedCommands ?? []).map(\.name))
        var headed = false
        for command in matches {
            if !headed, !ownNames.contains(command.name) {
                headed = true
                items.append(.heading("In Aere"))
            }
            var detail = command.description.isEmpty ? command.hint : command.description
            if command.inNewChat { detail = "In a new chat" + (detail.map { " · " + $0 } ?? "") }
            items.append(AgentPaneMenuItem(kind: .action, id: "aere.agentPane.command.\(command.name)", title: "/" + command.name,
                                           detail: detail))
        }
        return items
    }

    private func permissionMenuItems() -> [AgentPaneMenuItem] {
        menuChoices = [:]
        guard let option = chat?.permissionOption else { return [] }
        var items: [AgentPaneMenuItem] = [.heading("What \(chat?.choice.displayName ?? "it") may do")]
        let usual = chat.flatMap { AgentPanePermissionDefault.usual(for: $0.choice.kind, in: option) }
        for (index, choice) in option.choices.enumerated() {
            let id = "aere.agentPane.option.\(option.id).\(index)", look = AgentModeLook(value: choice.value, name: choice.name)
            menuChoices[id] = (option.id, choice.value)
            var item = AgentPaneMenuItem(kind: .choice, id: id, title: choice.name, detail: choice.description,
                                         isOn: choice.value == option.currentValue, glyph: ScribbleGlyph(mode: look))
            item.isLitWhenOn = true
            item.isRed = look == .free
            if choice.value == usual { item.tag = "New chats" } else if item.isOn { item.use = "Use for new chats" }
            items.append(item)
        }
        return items
    }

    /// The mode's own button: this agent's new chats start in it from now on.
    private func useForNewChats(_ item: AgentPaneMenuItem) {
        guard let chat, let pick = menuChoices[item.id], pick.option == chat.permissionOption?.id else { return }
        AgentPanePermissionDefault.setUsual(pick.value, for: chat.choice.kind)
        reopenMenu("permissions")
    }

    /// Where the box has no room for "Ask for approval".
    private static func shortMode(_ name: String, look: AgentModeLook?) -> String? {
        guard name.count > 11 else { return nil }
        return switch look {
        case .reads: "Read"
        case .asks: "Ask"
        case .edits: "Edit"
        case .checks: "Auto"
        case .free: "Full"
        case nil: nil
        }
    }

    private func optionsMenuItems() -> [AgentPaneMenuItem] {
        menuChoices = [:]
        var items: [AgentPaneMenuItem] = []
        for option in chat?.otherOptions ?? [] {
            if option.isBoolean {
                let id = "aere.agentPane.option.\(option.id)"
                menuChoices[id] = (option.id, option.currentValue == "true" ? "false" : "true")
                items.append(AgentPaneMenuItem(kind: .toggle, id: id, title: option.name, detail: option.description,
                                               isOn: option.currentValue == "true", isEnabled: chat?.changingOption == nil))
                continue
            }
            guard !option.choices.isEmpty else { continue }
            items.append(.heading(Self.optionHeading(option)))
            for (index, choice) in option.choices.enumerated() {
                let id = "aere.agentPane.option.\(option.id).\(index)"
                menuChoices[id] = (option.id, choice.value)
                items.append(AgentPaneMenuItem(kind: .choice, id: id, title: choice.name, detail: choice.description,
                                               isOn: choice.value == option.currentValue, isEnabled: chat?.changingOption == nil))
            }
        }
        return items
    }

    static func optionHeading(_ option: AgentChatConfigOption) -> String {
        switch option.category {
        case "thought_level": return "Thinking"
        case "mode": return option.name.isEmpty ? "Mode" : option.name
        default: return option.name.isEmpty ? option.id : option.name
        }
    }

    private func menuPicked(_ item: AgentPaneMenuItem) {
        guard let pane = view else { return }
        switch item.id {
        case AgentInkwell.detailsID:
            usageDetails.toggle()
            reopenMenu("usage")
        case AgentInkwell.contextCommandID:
            pane.closeMenu()
            runContextCommand()
        case AgentInkwell.updateAgentID:
            pane.closeMenu()
            updateAgentForLimits()
        case AgentInkwell.allAgentsID:
            pane.closeMenu()
            AgentUsageSettingsPageView.open(machineID: nil)
        case Self.updateForModelsID:
            updateAgentForModels()
        case "aere.agentPane.add.files":
            pane.closeMenu()
            chooseFiles()
        case "aere.agentPane.add.photos":
            pane.closeMenu()
            chooseFiles(photosOnly: true)
        case "aere.agentPane.add.folder":
            reopenMenu("workIn")
        case AgentFolderPicker.anotherFolderID:
            pane.closeMenu()
            opensFolderMenu = true
            newChatPressed()
        case AgentFolderPicker.chooseID:
            pane.closeMenu()
            chooseFolder()
        case AgentFolderPicker.installToolsID:
            pane.closeMenu()
            installToolsPressed()
        default:
            if openMenuName == "folder" { return folderPagePicked(item.id) }
            if item.kind == .folder, let folder = folderPicker.url(of: item.id) { return folderRowPressed(folder) }
            if item.id.hasPrefix("aere.agentPane.agent."),
               let kind = AgentPaneAgentKind(rawValue: String(item.id.dropFirst("aere.agentPane.agent.".count))) {
                pane.closeMenu()
                agentPicked(kind)
                return
            }
            if let picked = historyRows[item.id] {
                pane.closeMenu()
                reopen(picked)
                return
            }
            if item.id == "aere.agentPane.history.more" {
                loadHistory(more: true)
                reopenMenu("history")
                return
            }
            if item.id == Self.historyRetryID {
                retryHistory()
                return
            }
            if item.id.hasPrefix("aere.agentPane.command.") {
                fillCommand(String(item.id.dropFirst("aere.agentPane.command.".count)))
                return
            }
            if item.id == Self.projectModelID {
                chat?.setPickedModel(nil)
                chat?.takeProjectModel()
                pane.closeMenu()
                return
            }
            if let pick = menuChoices[item.id] {
                // (One change at a time. The rows of the modes stay lit meanwhile.)
                if openMenuName == "permissions", chat?.changingOption != nil { return }
                chat?.setOption(pick.option, value: pick.value)
                // Another mode than new chats have: it stays, for its button.
                if openMenuName == "permissions", item.tag == nil, !item.isOn { return reopenMenu("permissions") }
                if item.kind == .toggle { reopenMenu(openMenuName ?? "options") } else { pane.closeMenu() }
            }
        }
    }

    // MARK: Attachments

    /// Tests: what the file panel returns (the panel itself isn't shown).
    static var testFilePanelResult: [URL]?

    /// + ▸ Files (⌘U), or + ▸ Images (`photosOnly`: the panel shows pictures only).
    func chooseFiles(photosOnly: Bool = false) {
        guard let chat, let window = browser?.window else { return }
        if let urls = Self.testFilePanelResult {
            attach(urls: urls)
            return
        }
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.resolvesAliases = true
        panel.message = photosOnly ? "Choose images for \(chat.choice.displayName)" : "Choose files for \(chat.choice.displayName)"
        if photosOnly { panel.allowedContentTypes = [.image] }
        panel.prompt = "Attach"
        panel.beginSheetModal(for: window) { [weak self, weak panel] response in
            MainActor.assumeIsolated {
                guard response == .OK, let urls = panel?.urls else { return }
                self?.attach(urls: urls)
            }
        }
    }

    /// Attaches files (copies them into the chat's own folder). Problems show as one notice.
    func attach(urls: [URL]) {
        // A chat that ended while the file panel was open has removed its folder: nothing is copied for it.
        guard let chat, chat.phase != .closed else { return }
        var problems: [String] = []
        for url in urls {
            do { try chat.attachments.add(fileURL: url) } catch {
                problems.append((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
                if case AgentPaneAttachmentStore.Refusal.tooMany = error { break }
            }
        }
        if let first = problems.first { browser?.rootView.pageNotice.show(first, kind: .problem) }
        refreshChips()
        view.map { browserWindowFocus($0.composer) }
    }

    /// (2026-12-17) Long pasted text becomes a "Pasted text" chip (false: it pastes as text, e.g. the chat is closed or
    /// already carries the most files a message can, which a notice says).
    func attachPastedText(_ text: String) -> Bool {
        guard let chat, chat.phase != .closed else { return false }
        let file: AgentPaneAttachment
        do {
            file = try chat.attachments.addPastedText(text)
        } catch {
            browser?.rootView.pageNotice.show((error as? LocalizedError)?.errorDescription ?? error.localizedDescription, kind: .problem)
            return false
        }
        refreshChips()
        // ⌘Z takes the chip off again (and ⇧⌘Z puts it back), like any paste.
        registerPastedTextUndo(name: "Paste") { controller in
            controller.chat?.attachments.remove(file.id)
            controller.refreshChips()
            controller.registerPastedTextUndo(name: "Paste") { _ = $0.attachPastedText(text) }
        }
        return true
    }

    /// One undo step of the chat box for a pasted-text chip (its own step: typing before it isn't undone with it).
    private func registerPastedTextUndo(name: String, _ step: @escaping (AgentPaneController) -> Void) {
        guard let composer = view?.composer, let undo = composer.undoManager else { return }
        composer.breakUndoCoalescing()
        undo.registerUndo(withTarget: self) { step($0) }
        undo.setActionName(name)
    }

    /// A paste or a drop: file URLs, else a picture. True when something was attached.
    @discardableResult
    func attach(from board: NSPasteboard) -> Bool {
        guard let chat, chat.phase != .closed else { return false }
        let found = AgentPaneAttachmentStore.readFiles(from: board)
        if !found.urls.isEmpty {
            attach(urls: found.urls)
            return true
        }
        guard !found.images.isEmpty else { return false }
        for (data, ext) in found.images {
            do {
                try chat.attachments.add(data: data, name: "Pasted image.\(ext)", mimeType: "image/\(ext)")
            } catch {
                browser?.rootView.pageNotice.show((error as? LocalizedError)?.errorDescription ?? error.localizedDescription, kind: .problem)
            }
        }
        refreshChips()
        return true
    }

    // MARK: Other agents' sessions

    private func refreshSessions() {
        guard let pane = view, !isThreadPane else { return }
        guard AereSettings.shared.agentsEnabled else {
            pane.setExternalRows([])
            return
        }
        let mine = chat?.openSessionID
        let entries = AgentMonitorCenter.shared.entries
        var rows: [AgentPaneExternalRow] = []
        var seen = Set<AgentSessionID>()
        // (2026-12-14) This chat's own agent driving the browser through the `aere` command line (its skill) is this
        // chat's work, not "another agent": no row with Take over / Stop for it (its steps show in the transcript).
        // Another pane chat's agent doing the same (a project's thread) keeps its row, named for that chat ("t2 · …").
        let paneChats = ProjectSpaces.allChats.compactMap { chat in chat.agentProcessIdentifier.map { (chat, $0) } }
        for entry in entries where entry.sessionID != mine {
            guard let session = AgentSessionManager.shared.sessions[entry.sessionID], session.agent.kind != .pane else { continue }
            let owner = paneChats.first { AgentBridgeCLI.shared.session(entry.sessionID, wasStartedUnder: $0.1) }?.0
            if let owner, owner === chat { continue }
            seen.insert(entry.sessionID)
            let row: AgentPaneExternalRow
            if let existing = externalRows[entry.sessionID] {
                row = existing
            } else {
                // (#1746) A fresh number per row: `externalRows.count` reused the number of a row still shown once an
                // earlier row had gone, so two rows shared one id.
                row = AgentPaneExternalRow(sessionID: entry.sessionID, index: nextExternalIndex)
                nextExternalIndex += 1
                row.watchButton.target = self
                row.watchButton.action = #selector(externalWatchPressed(_:))
                row.takeOverButton.target = self
                row.takeOverButton.action = #selector(externalTakeOverPressed(_:))
                row.stopButton.target = self
                row.stopButton.action = #selector(externalStopPressed(_:))
                row.onToggle = { [weak self] in self?.refreshSessions() }
                externalRows[entry.sessionID] = row
            }
            let caption = AgentAttentionCaption.singleLine(entry.caption, limit: 80)
            var history = externalHistory[entry.sessionID] ?? []
            if !caption.isEmpty, history.last != caption {
                history.append(caption)
                if history.count > 20 { history.removeFirst(history.count - 20) }
                externalHistory[entry.sessionID] = history
            }
            let state: String
            switch entry.state {
            case .working: state = entry.isPaused ? "paused" : (caption.isEmpty ? "working" : caption)
            case .needsYou(let need): state = need.note.isEmpty ? "needs you" : need.note
            case .done: state = "done"
            case .failed(let reason): state = "failed: \(reason)"
            }
            let ownerName = owner.map { ProjectSpaces.threadID(of: $0) ?? ProjectSpaces.title(of: $0) }
            let name = AgentAttentionCaption.singleLine(entry.agentName, limit: 60)
            // The line cuts its own tail to the pane's width; the name keeps its words ("…(aere command line)").
            row.show(summary: "\(ownerName.map { "\(AgentAttentionCaption.singleLine($0, limit: 30)) · " } ?? "")\(name) · \(state)", history: history,
                     canWatch: entry.tabID != nil)
            rows.append(row)
        }
        for id in externalRows.keys where !seen.contains(id) {
            externalRows[id] = nil
            externalHistory[id] = nil
        }
        pane.setExternalRows(rows)
    }

    private func sessionID(of row: NSView?) -> AgentSessionID? {
        externalRows.first { row?.isDescendant(of: $0.value) ?? false }?.key
    }

    /// (2026-12-12) Another agent's tab: this window selects it when it is one of its tabs (an agent working in the
    /// person's own Space), else the monitor shows it where it lives.
    private func showAgentTab(_ tabID: UUID, session: AgentSessionID) {
        if let browser, let item = browser.workspace.items[tabID], browser.workspace.isItem(item, visibleIn: browser.currentSpace) {
            browser.selectTab(id: tabID)
            return
        }
        AgentMonitorController.shared.expandFromPane(tabID: tabID, session: session)
    }

    @objc private func externalWatchPressed(_ sender: NSView) {
        guard let id = sessionID(of: sender), let tab = AgentMonitorCenter.shared.entry(for: id)?.tabID else { return }
        showAgentTab(tab, session: id)
    }

    @objc private func externalTakeOverPressed(_ sender: NSView) {
        guard let id = sessionID(of: sender), let tab = AgentMonitorCenter.shared.entry(for: id)?.tabID else { return }
        AgentSessionManager.shared.takeOver(tab: tab)
        showAgentTab(tab, session: id)
    }

    @objc private func externalStopPressed(_ sender: NSView) {
        guard let id = sessionID(of: sender) else { return }
        // (2026-12-14) A session with no tab yet stops too (Stop showed and did nothing).
        if let tab = AgentMonitorCenter.shared.entry(for: id)?.tabID {
            AgentSessionManager.shared.stop(tab: tab)
        } else {
            AgentSessionManager.shared.sessions[id]?.stop()
        }
    }

    // MARK: History (the agent's own earlier chats)

    /// The history menu: the agent's chats, newest first, as the agent lists them (loaded when the menu opens).
    /// (Fix: endless "Asking…") Never a spinner with nothing behind it: a chat that is resting wakes first, one that is
    /// still starting is waited for, a load that gets no answer in `historyTimeout` says so, and every failure offers
    /// Try again.
    static func belongsToHistoryProfile(
        sessionID: String,
        kind: AgentPaneAgentKind,
        activeProfile: UUID?,
        savedProfiles: [String: UUID],
        projectProfiles: [String: UUID],
        liveProfiles: [String: UUID] = [:]
    ) -> Bool {
        guard let activeProfile else { return true }
        let knownProfile = liveProfiles[sessionID]
            ?? projectProfiles[sessionID]
            ?? savedProfiles[sessionID]
            ?? AgentChatProfiles.profile(of: sessionID, kind: kind)
        return knownProfile == nil || knownProfile == activeProfile
    }

    private func historyMenuItems() -> [AgentPaneMenuItem] {
        historyRows = [:]
        let agent = chat?.choice.displayName ?? "The agent"
        var items: [AgentPaneMenuItem] = [.heading("\(agent) chats")]
        if historyPage == nil, historyError == nil, !historyLoading { loadHistory(more: false) }
        if let historyError {
            items.append(.note(historyError))
            items.append(AgentPaneMenuItem(kind: .action, id: Self.historyRetryID, title: "Try again", detail: nil))
            return items
        }
        guard let page = historyPage else {
            items.append(.note(historyWaitNote(agent: agent)))
            return items
        }
        // (Managing things) What was deleted in Aere stays away, also from an agent that keeps its own copy and goes on
        // listing it; a name the person gave a chat wins over the agent's title for it.
        // Filter out sessions known to belong to another profile (sessions created outside Aere stay visible).
        let kind = chat?.choice.kind
        let activeProfile = Self.historyActiveProfile(chat: chat, currentSpaceProfile: browser?.currentSpace.profileID)
        // (Looked up once: the list can be long, and the menu is made again with every change.)
        let savedRecords = kind.map { AgentPaneChat.savedRecords(of: $0) } ?? []
        let saved = kind == nil ? nil : Dictionary(savedRecords.map { ($0.sessionID, $0) }, uniquingKeysWith: { first, _ in first })
        let savedProfiles = Dictionary(savedRecords.compactMap { record in record.profileID.map { (record.sessionID, $0) } },
                                       uniquingKeysWith: { first, _ in first })
        var projectProfiles: [String: UUID] = [:]
        let ofProjects = Dictionary(ProjectChatStore.records.values.compactMap { record -> (String, String)? in
            guard record.kind == kind, let id = record.sessionID else { return nil }
            if let profile = AereProjects.project(record.projectID)?.profileID { projectProfiles[id] = profile }
            guard let title = record.title else { return nil }
            return (id, title)
        }, uniquingKeysWith: { first, _ in first })
        let liveProfiles = Dictionary(ProjectSpaces.allChats.compactMap { open -> (String, UUID)? in
            guard open.choice.kind == kind, let id = open.agentSessionID,
                  let profile = open.profileID ?? open.projectSpaceID.flatMap(AereProjects.project)?.profileID else { return nil }
            return (id, profile)
        }, uniquingKeysWith: { first, _ in first })
        let sessions = page.sessions.filter { session in
            guard let kind else { return true }
            guard !ProjectDeletion.isHidden(session: session.id, kind: kind) else { return false }
            return Self.belongsToHistoryProfile(sessionID: session.id, kind: kind, activeProfile: activeProfile,
                                                savedProfiles: savedProfiles, projectProfiles: projectProfiles,
                                                liveProfiles: liveProfiles)
        }
        if sessions.isEmpty, page.nextCursor == nil { items.append(.note("No earlier chats yet.")) }
        let current = chat?.agentSessionID
        for (index, session) in sessions.enumerated() {
            let id = "aere.agentPane.history.\(index)"
            historyRows[id] = session
            // (Play-test) As in the sidebar, or on its project's page: an agent that names no chats lists the whole first message.
            let name = kind.flatMap { kind in
                ofProjects[session.id] ?? AgentPaneChat.reopenedTitle(AgentPaneResume(session), kind: kind, agentName: agent, saved: saved)
            }
            let title = name.map { AgentAttentionCaption.singleLine($0, limit: 60) } ?? "Untitled chat"
            items.append(AgentPaneMenuItem(kind: .choice, id: id, title: title, detail: Self.historyDetail(session),
                                           isOn: session.id == current, isEnabled: session.id != current))
        }
        if page.nextCursor != nil {
            items.append(AgentPaneMenuItem(kind: .action, id: "aere.agentPane.history.more", title: historyLoading ? "Loading…" : "Show more",
                                           detail: nil))
        }
        return items
    }

    /// The right-click menu of a chat in the History.
    private func historyRowMenu(_ row: AgentPaneMenuRow) -> NSMenu? {
        guard let session = historyRows[row.item.id], let kind = chat?.choice.kind else { return nil }
        return browser?.historyChatMenu(session, title: row.item.title, kind: kind, profileID: chat?.profileID ?? browser?.currentSpace.profileID,
                                        in: row) { [weak self] in
            self?.view?.closeMenu()
            self?.reopen(session)
        }?.build()
    }

    static let historyRetryID = "aere.agentPane.history.retry"
    /// How long the history menu waits for the agent's list before it says the agent didn't answer.
    static var historyTimeout: TimeInterval = 15

    /// What the menu says while there is no list yet (the chat waking or starting, or the agent asked).
    private func historyWaitNote(agent: String) -> String {
        switch chat?.phase {
        case .resting?, .idle?, .starting?: return "Waking \(agent) to get its chats…"
        default: return "Asking \(agent) for its chats…"
        }
    }

    /// The chat on screen became ready (or failed): a history menu waiting for it loads now (or says why it can't).
    private func historyChatPhaseChanged() {
        guard openMenuName == "history", historyPage == nil || historyMorePending, historyError == nil, !historyLoading,
              let chat else { return }
        switch chat.phase {
        case .ready, .running, .waiting, .failed, .closed:
            historyWaitArmed = false
            if historyMorePending {
                historyMorePending = false
                loadHistory(more: true)
            }
            reopenMenu("history")
        case .idle, .starting, .resting: break
        }
    }

    /// "2 h ago · ~/code/site" (the folder only when it isn't one Aere made for the chat).
    static func historyDetail(_ session: AgentChatSessionSummary) -> String? {
        var parts: [String] = []
        if let date = session.updatedAt {
            let formatter = RelativeDateTimeFormatter()
            formatter.unitsStyle = .short
            parts.append(formatter.localizedString(for: date, relativeTo: Date()))
        }
        if let cwd = session.cwd, !AgentChatResumeFolder.isAereChatFolder(URL(fileURLWithPath: cwd)) {
            parts.append((cwd as NSString).abbreviatingWithTildeInPath)
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// Asks the agent for (more of) its chats; the open menu follows. A resting chat is woken first and a starting one
    /// waited for (`historyChatPhaseChanged` loads once it's ready); an agent that can't list says so.
    private func loadHistory(more: Bool) {
        guard let chat, !historyLoading else { return }
        let agent = chat.choice.displayName
        switch chat.phase {
        case .resting, .idle, .starting:
            if more { historyMorePending = true }
            armHistoryWait(for: chat, agent: agent)
            return
        case .failed, .closed:
            historyError = "\(agent) isn't running. Start a new chat to see its earlier chats."
            return
        case .ready, .running, .waiting:
            break
        }
        guard chat.canListSessions else {
            historyError = "\(agent) doesn't list its earlier chats."
            return
        }
        let cursor = more ? historyPage?.nextCursor : nil
        if more, cursor == nil { return }
        historyLoading = true
        historyError = nil
        historyGeneration += 1
        let generation = historyGeneration
        // The agent's own request has a limit too, but the menu never waits on it alone.
        let timeout = Self.historyTimeout
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(timeout))
            guard let self, generation == self.historyGeneration, self.historyLoading else { return }
            self.historyLoading = false
            self.historyGeneration += 1
            if !more || self.historyPage == nil {
                self.historyError = "\(agent) didn't answer in time. Try again, or check it's signed in."
            }
            if self.openMenuName == "history" { self.reopenMenu("history") }
        }
        Task { [weak self, weak chat] in
            var page: AgentChatSessionPage?
            var failure: Error?
            if let chat {
                do { page = try await chat.listSessions(cursor: cursor) } catch { failure = error }
            } else {
                failure = AgentChatError.closed
            }
            // A New Chat, a reopen, a close or the time limit in the meantime started over: drop this.
            guard let self, generation == self.historyGeneration else { return }
            self.historyLoading = false
            if let page {
                let sessions: [AgentChatSessionSummary]
                if more, let old = self.historyPage {
                    let known = Set(old.sessions.map(\.id))
                    sessions = old.sessions + page.sessions.filter { !known.contains($0.id) }
                } else {
                    sessions = page.sessions
                }
                self.historyPage = AgentChatSessionPage(sessions: Self.newestFirst(sessions), nextCursor: page.nextCursor)
            } else if let failure {
                self.historyError = "Couldn't get the chats: \(AgentPaneChat.describe(failure, agent: agent))"
            }
            if self.openMenuName == "history" { self.reopenMenu("history") }
        }
    }

    /// The chat isn't up yet: a resting one is woken (after this turn, not while the menu is being built), and the menu
    /// says so if it isn't back within twice the list's time limit.
    private func armHistoryWait(for chat: AgentPaneChat, agent: String) {
        guard !historyWaitArmed else { return }
        historyWaitArmed = true
        historyGeneration += 1
        let generation = historyGeneration
        if chat.phase == .resting {
            Task { [weak self, weak chat] in
                guard let self, let chat, chat === self.chat, generation == self.historyGeneration, chat.phase == .resting else { return }
                chat.wake()
                if chat.phase == .resting, self.historyPage == nil || self.historyMorePending {
                    self.historyWaitArmed = false
                    self.historyMorePending = false
                    self.historyError = "Couldn't wake \(agent). Send it a message, then try again."
                    if self.openMenuName == "history" { self.reopenMenu("history") }
                }
            }
        }
        let timeout = Self.historyTimeout * 2
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(timeout))
            guard let self, generation == self.historyGeneration, self.historyWaitArmed, !self.historyLoading else { return }
            self.historyWaitArmed = false
            self.historyMorePending = false
            // (Review R3-2) It started while the menu was closed: the next open loads as usual, with no error.
            switch self.chat?.phase {
            case .resting?, .idle?, .starting?: break
            default: return
            }
            if self.historyPage == nil {
                self.historyError = "\(agent) didn't start in time. Try again, or check it's signed in."
            }
            if self.openMenuName == "history" { self.reopenMenu("history") }
        }
    }

    /// The agent's list, newest first (agents don't all sort it: Antigravity doesn't); undated ones last, in the agent's order.
    static func newestFirst(_ sessions: [AgentChatSessionSummary]) -> [AgentChatSessionSummary] {
        sessions.enumerated().sorted { a, b in
            switch (a.element.updatedAt, b.element.updatedAt) {
            case let (x?, y?) where x != y: return x > y
            case (_?, nil): return true
            case (nil, _?): return false
            default: return a.offset < b.offset
            }
        }.map(\.element)
    }

    /// Try again: the error goes and the list is asked for again.
    private func retryHistory() {
        resetHistory()
        reopenMenu("history")
    }

    /// Picks an earlier chat: the agent starts again on it, its messages shown as they were.
    private func reopen(_ session: AgentChatSessionSummary) {
        guard let chat, let pane = view else { return }
        // (Project Spaces, step 1) Already open in this window: that chat shows.
        if let open = chatHolding(session.id) {
            if open !== chat { select(open) }
            return
        }
        // (2026-12-16, review) A chat being deleted (its Undo still showing) or deleted isn't opened again.
        if AgentChatRemoval.isGone(session.id, kind: chat.choice.kind) {
            browser?.rootView.pageNotice.show("That chat is being deleted. Press Undo to keep it.", kind: .problem)
            return
        }
        // Never a second process on a session another window's chat is using (or is starting on).
        if Self.sessionInUse(session.id, besides: self) {
            browser?.rootView.pageNotice.show("That chat is open in another window.", kind: .problem)
            return
        }
        startChat(chat.choice, resume: AgentPaneResume(session), profileID: chat.profileID)
    }
}

// MARK: - Feature

@MainActor
enum AgentPaneFeature {
    private static var observer: NSObjectProtocol?
    private static var activeObserver: NSObjectProtocol?
    /// Under the XCTest host the monitor's Expand / Take over open the pane only when this is set.
    static var routesExpandUnderTests = false

    /// (Playtest) Aere quits: every agent program (pane chats, sign-ins) and its process group end now, synchronously
    /// (`AgentChatProcess.endAllNow`). Copies left behind are tidied at the next launch.
    static func endAgentsForQuit() {
        AgentChatProcess.endAllNow(grace: 0.5)
    }

    /// Called once from `AgentSessionsFeature.install()`: one settings observer, no work while Agents is off.
    static func install() {
        guard observer == nil else { return }
        // Files a crashed or force-quit run left behind for its chats. Not in test hosts: parallel hosts share one root
        // folder, and a host starting late would delete another host's files mid-test.
        if !(AereLaunchOptions.current.isXCTestHost || AereLaunchOptions.current.isUITesting) {
            AgentPaneAttachmentStore.removeLeftovers()
            let media = AgentPaneMediaDesk.rootFolder
            Task.detached(priority: .background) {
                AgentPaneMediaDesk.tidy(media)
                AgentPaneMediaDesk.sweepPlayers()
            }
        }
        // (Project Spaces, step 1 follow-up) Copies a quit or crashed run left behind, once launch has settled. Not under
        // tests (they sweep their own copies folder on purpose).
        if !(AereLaunchOptions.current.isXCTestHost || AereLaunchOptions.current.isUITesting) {
            let launched = Date()
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(8))
                _ = await sweepLeftoverCopies(madeBefore: launched)
                // (Thread safety PR 2) Threads' branches already merged into the project's branch, with no copy on them.
                _ = await ProjectThreadMerge.tidyMergedBranches()
                // (Project tools) The keys of projects deleted just before Aere quit.
                await ProjectKit.finishForgetting()
                await ProjectSkills.tidyCopies()
                ProjectPlugins.tidy()
                await ProjectChatStore.waitUntilLoaded()
                let listed = ProjectChatStore.keys.union(AgentPaneRecentChats.load().map(\.wireKey)).union(ProjectSpaces.allChats.map(\.projectKey))
                EarlierChats.tidy(listed: listed)
                ChatCopies.tidy(listed: listed)
            }
        }
        ProjectSpaces.install()
        // (PR agent commands) Back from installing an agent in Terminal: the pickers look for it.
        activeObserver = NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil,
                                                                queue: .main) { _ in
            MainActor.assumeIsolated { for controller in AgentPaneController.all { controller.recheckAgents() } }
        }
        observer = NotificationCenter.default.addObserver(forName: AereSettings.agentsEnabledDidChange, object: nil,
                                                          queue: .main) { note in
            let on = (note.userInfo?["enabled"] as? Bool) ?? AereSettings.shared.agentsEnabled
            MainActor.assumeIsolated {
                for controller in AgentPaneController.all { controller.agentsEnabledChanged(on) }
                if on { AgentChatRemoval.resumeAgentDeletes() }
            }
        }
    }

    /// The saved last chat's folder and every folder a chat works in (a chat reopened from history works in its old
    /// copy as "same folder"), standardized.
    static func foldersInUse() -> Set<String> {
        var keeping = Set<String>()
        func keep(_ chat: AgentPaneChat) {
            for folder in ([chat.workplace.copy, chat.workplace.workingFolder, chat.workplace.folder] + chat.addedFolders.map(\.part.entry)).compactMap({ $0 }) {
                keeping.insert(folder.path)
            }
        }
        if let last = AgentPaneLastChat.load() {
            keeping.formUnion([last.cwd].compactMap { $0 } + (last.folders ?? []).compactMap(\.part.entry?.path))
        }
        // (PR 3 review) A recent thread's workbench stays too: reopening it needs its folders.
        let benches = AgentWorkbench.root.standardizedFileURL.path + "/"
        for saved in AgentPaneRecentChats.load() {
            if let cwd = saved.cwd, URL(fileURLWithPath: cwd).standardizedFileURL.path.hasPrefix(benches) { keeping.insert(cwd) }
        }
        for controller in AgentPaneController.all {
            for chat in controller.chats { keep(chat) }
        }
        // A deleted chat, thread or project whose Undo still shows comes back to its folders.
        AgentFolderUse.chatsAside.forEach(keep)
        keeping.formUnion(ProjectDeletion.copiesKeptForUndo.map(\.path))
        return Set(keeping.map { URL(fileURLWithPath: $0, isDirectory: true).standardizedFileURL.path })
    }

    /// (Project Spaces, step 1 follow-up) Removes copies no chat uses (the saved last chat's folder is kept).
    @discardableResult
    static func sweepLeftoverCopies(madeBefore: Date? = nil) async -> AgentWorktrees.SweepResult {
        // (Review) Copies made after launch belong to chats still starting: `madeBefore` leaves them alone. Folders in
        // use are read again before each removal (a chat reopened from history meanwhile works in its old copy).
        let result = await AgentWorktrees.sweepLeftoverCopies(keeping: foldersInUse(), madeBefore: madeBefore,
                                                              inUse: { path in
            await MainActor.run {
                AgentFolderUse.need(of: URL(fileURLWithPath: path, isDirectory: true)) != nil
                    || AgentPaneFeature.foldersInUse().contains { $0 == path || $0.hasPrefix(path + "/") }
            }
        })
        if !result.removed.isEmpty {
            AgentPaneLog.notice("Removed \(result.removed.count) leftover copies; kept \(result.kept.count)")
        }
        return result
    }

    /// Tests: closes every pane and resets the hooks.
    static func resetForTests() {
        routesExpandUnderTests = false
        for controller in AgentPaneController.all {
            controller.close(animated: false)
            controller.browser?.closedAgentChats = []  // (2026-12-16) no test reopens another test's closed chat
            controller.dropDraftsForTests()
        }
        AgentPaneDrafts.resetForTests()
        AgentChatRemoval.resetForTests()
        AereSettings.shared.defaults.removeObject(forKey: AgentPaneClosedChats.defaultsKey)
        AgentPaneChat.flushDelay = 1.0 / 60
        AgentPaneChat.smoothReveal = false
        AgentPaneChat.settlesStreamingText = false
        AgentPanePermissionCard.answerGuardDelay = 0.5
        BrowserRootView.holdsAgentPaneClock = false
        AgentPaneContext.resetForTests()
        AereSettings.shared.defaults.removeObject(forKey: AgentPaneController.placementKey)
        // (Project Spaces, step 1)
        AgentPaneChat.restAfter = 600
        AgentPaneChat.threadRestAfter = 45
        AgentPaneChat.projectThreadsProvider = { ProjectSpaces.activeThreads(in: $0) }
        AgentPaneController.maxAwake = 8
        AgentPaneController.testFolderPanelResult = nil
        AgentPaneController.testCopyAnswer = nil
        AgentPaneController.testRevealsInFinder = true
        AgentPaneController.testSkipsInstaller = false
        AgentPaneController.testOpensSettings = nil
        AgentRunSlots.shared.resetForTests()
        AgentWorkplaceMemory.resetForTests()
        AgentWorktrees.pretendNoGit = false
    }

    /// The monitor's Expand / Take over: the window that has the agent's tab in its sidebar selects it (opening the
    /// chat's pane when that window owns the chat). False when no window of the person's shows it (the monitor then
    /// does what it did before: brings the agent window in front).
    static func handleExpand(_ request: AgentMonitorExpandRequest) -> Bool {
        if AereLaunchOptions.current.isXCTestHost || AereLaunchOptions.current.isUITesting {
            guard routesExpandUnderTests else { return false }
        }
        // (2026-12-12) The agent's tab is a tab of one of the person's windows: that window selects it, with the chat.
        let windows = AereAppController.shared.browserControllers.filter {
            !$0.isIncognito && !AgentSessionManager.shared.windows.isAgentWindow($0)
        }
        let owner = AgentPaneController.owner(of: request.sessionID)?.browser
        let candidates = (owner.map { [$0] } ?? []) + windows
        guard let browser = candidates.first(where: { browser in
            browser.workspace.items[request.tabID].map { browser.workspace.isItem($0, visibleIn: browser.currentSpace) } ?? false
        }) else { return false }
        browser.selectTab(id: request.tabID)
        // Opened only when it isn't (in tab placement, `open` would put the chat over the tab just selected).
        if owner === browser, !browser.agentPaneController.isOpen { browser.agentPaneController.open(animated: true) }
        // (Project Spaces, step 1) The pane shows the chat whose tab it is.
        if owner === browser, let chat = browser.agentPaneController.chats.first(where: { $0.openSessionID == request.sessionID }),
           chat !== browser.agentPaneController.chat {
            let pane = browser.agentPaneController
            if pane.belongsInPanel(chat) { pane.showInPanel(chat, focuses: false) } else { pane.select(chat) }
        }
        if !(AereLaunchOptions.current.isXCTestHost || AereLaunchOptions.current.isUITesting), let window = browser.window {
            window.makeKeyAndOrderFront(nil)
            NSApp.activate()
        }
        return browser.selectedTabID == request.tabID
    }
}
