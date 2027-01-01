//
//  AppModel.swift
//  Aere Agents
//

import AereAgentKit
import AereAlertKit
import AerePhoneKit
import Foundation
import Network
import Observation
import SwiftUI
import UIKit

/// What is always one press away (`TabMarks`). Each keeps the pages that were opened from it.
enum Tab: CaseIterable { case chats, projects, needs }

enum Page: Hashable {
    case project(mac: UUID, UUID)
    /// A project's threads. With room for both they stand beside its chat, and so do the pages after this one (`AppModel.panel`).
    case threads(mac: UUID, UUID)
    /// The box for a new one of them.
    case newThread(mac: UUID, UUID)
    /// `project`: `RemoteWire.noProject` for a chat outside projects.
    case chat(mac: UUID, project: UUID, UUID)
    /// Of every agent, beginning with that Mac's.
    case usage(mac: UUID)
    /// What the agents on all Macs made, beginning with that one's.
    case artifacts(mac: UUID)
    /// `mac`: where it was asked for. Another one can be picked.
    case newProject(mac: UUID)
    /// What its new chats start with, and the models it uses.
    case projectSettings(mac: UUID, UUID)
    /// The plugins and skills its chats work with.
    case projectKit(mac: UUID, UUID)
    /// Something an agent made in that chat. `chat`: or the project itself, whose list it was opened from (`isFromList`).
    case artifact(mac: UUID, project: UUID, chat: UUID, UUID)
    /// The terminals of a project, or of a chat outside projects (`RemoteWire.noProject`). `chat`: in whose folder a new one starts. Without either:
    /// all of that Mac's.
    case terminal(mac: UUID, project: UUID, chat: UUID?)
    case screen(mac: UUID)

    var mac: UUID {
        switch self {
        case .project(let mac, _), .threads(let mac, _), .newThread(let mac, _), .chat(let mac, _, _), .usage(let mac), .artifacts(let mac), .newProject(let mac), .projectSettings(let mac, _), .projectKit(let mac, _), .artifact(let mac, _, _, _), .terminal(let mac, _, _), .screen(let mac): mac
        }
    }

    var project: UUID {
        switch self {
        case .project(_, let project), .threads(_, let project), .newThread(_, let project), .chat(_, let project, _), .projectSettings(_, let project), .projectKit(_, let project), .artifact(_, let project, _, _), .terminal(_, let project, _): project
        case .usage, .artifacts, .newProject, .screen: RemoteWire.noProject
        }
    }

    var isThreads: Bool { if case .threads = self { true } else { false } }
    /// An opened artifact fills the whole display (`a26`), never half of a split Duo.
    var isArtifact: Bool { if case .artifact = self { true } else { false } }
    /// With room for both it stands beside what it was opened from.
    var isBeside: Bool {
        switch self {
        case .threads: true
        case .terminal(_, let project, let chat): project != RemoteWire.noProject || chat != nil
        default: false
        }
    }
    /// Its list can be searched (`AppModel.searchesPage`).
    var hasSearch: Bool { switch self { case .threads, .artifacts: true; default: false } }
}

/// What an agent asks, over whatever page the person is on.
struct Asking: Hashable {
    var mac: UUID
    var project: UUID
    var chat: UUID
    /// What it grows out of, in `Places`.
    var place = ""
}

enum Sheet: Identifiable, Hashable {
    case setUp, settings
    /// What a project's chats remember, and a folder more for it.
    case memory(mac: UUID, project: UUID), folder(mac: UUID, project: UUID)
    var id: Self { self }
}

/// Who gets a new message: an agent, which starts a chat outside projects with it, or a project's coordinator.
enum Addressee: Hashable, Codable {
    case agent(mac: UUID, String)
    case project(mac: UUID, UUID)

    var mac: UUID {
        switch self {
        case .agent(let mac, _), .project(let mac, _): mac
        }
    }
}

/// A message that isn't sent yet (`Composer`).
struct NewMessage: Codable, Equatable {
    var text = ""
    /// Nil: the person picks.
    var addressee: Addressee?
    /// Where the agent works, and the Mac that folder is on (`AppModel.folder`). Nil: in none of the person's. Never picked for them.
    var folder: RemoteFolders.Folder?
    var folderMac: UUID?
    /// Only for this chat: as in the one it is like. Nil: as `AppModel.ownsCopy`.
    var ownCopy: Bool?
    /// The folders after that one, on the same Mac. Of a new thread all that were added to it. Never an empty list.
    var more: [RemoteChatFolder]?
    /// Of a new thread: the model picked for it, for each agent. Never one for the chats after it.
    var models: [String: String]?
    /// The mode in which it never asks that the person was warned of and picked for this message alone, for each Mac and agent (as `picks`): the
    /// warning was about that Mac.
    var modes: [String: String]?
    /// Of a new project that was asked for: what it is to be known by, and what was asked. The same when that is tried again.
    var asked: AskedProject?
    struct AskedProject: Codable, Equatable {
        var id: UUID
        var mac: UUID
        var agent: String
        var name: String
        var folder: String?
    }
    /// What goes along (`AppModel.add`). Never an empty list.
    var files: [PhoneFile]?
    var isEmpty: Bool { files == nil && text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
}

@Observable
final class AppModel {
    /// One for the app: iOS starts it for an alert before there is a screen. The screens take it from here, not from SwiftUI's environment: SwiftUI ends
    /// the app when a page is laid out where that is missing, as on 2026-12-26 (docs/features/iphone-app.md).
    static let shared = AppModel()

    let macs: PhoneMacs
    /// The pretend Mac, while the person looks around with it.
    private(set) var demo: PhoneMacs?
    // What takes the page from under the keyboard puts that away before it changes anything. Never while it does (`willSet`): iOS lays the page
    // out right then, with the old value, and nobody hears of the new one.
    var tab: Tab {
        get { tabNow }
        set {
            guard newValue != tabNow else { return }
            tabNow = newValue
            pagesChanged()
        }
    }
    private var tabNow = Tab.chats
    private var paths: [Tab: [Page]] {
        get { pathsNow }
        set {
            guard newValue != pathsNow else { return }
            pathsNow = newValue
            pagesChanged()
        }
    }
    private var pathsNow: [Tab: [Page]] = [:] {
        didSet {
            // Of artifacts that are open no more.
            let open = Set(pathsNow.values.joined())
            for page in Set(shares.keys).union(versions.keys).union(pickedVersions.keys) where !open.contains(page) { (shares[page], versions[page], pickedVersions[page]) = (nil, nil, nil) }
            // The earlier chat is still there and was opened by itself: both have a page of their own.
            for (page, first) in shownAs where open.contains(first) { shownAs[page] = nil }
        }
    }
    /// Here the pages go first, tried on 12-25: iOS lays them out while the keyboard goes, and what changed after it in the same press was often
    /// missed. The buttons over them stayed those of the page that was left.
    private func pagesChanged() {
        Keyboard.putAway()
        // And once more, for whatever changes both.
        Task { turns += 1 }
    }
    /// Counts the times that other pages came. `Shell` looks at it.
    private(set) var turns = 0
    /// Of the tab on screen.
    var path: [Page] {
        get { paths[tab] ?? [] }
        set { paths[tab] = newValue }
    }
    /// An open iPhone Duo on its side: the sidebar and a project's threads have room beside the page.
    var isWide = false
    /// The sidebar beside the page, where there is room for both.
    private(set) var keepsSide = UserDefaults.standard.object(forKey: AppModel.sideKey) as? Bool ?? true
    /// The sidebar in front, on any other phone.
    var isSideOut: Bool {
        get { isSideOutNow }
        set { if newValue != isSideOutNow { Keyboard.putAway() }; isSideOutNow = newValue }
    }
    private var isSideOutNow = false
    /// Its search has the keyboard.
    var isSearching = false
    /// The card over the message box of a new chat (`SetupCard`). It has the room of the keyboard, but what "/" lists is looked for by writing.
    var setup: Setup? {
        get { setupNow }
        set { if newValue != setupNow, !isWriting || (newValue != nil && newValue != .commands) { Keyboard.putAway() }; setupNow = newValue }
    }
    private var setupNow: Setup?
    /// The command that the arrow keys of a real keyboard are on, in the list over the box.
    var keyedCommand: String?
    /// The card over a chat's box, which only that box knows, for Esc.
    var openCard: (box: UUID, close: () -> Void)?
    /// "Tokens" is unfolded in a chat's usage, and whose are shown there.
    var showsTokens = false
    var tokenSpan = RemoteUsage.Span.reply
    /// The threads or artifacts on screen are searched.
    var searchesPage: Bool {
        get { searchesPageNow }
        set { if searchesPageNow, !newValue { Keyboard.putAway() }; searchesPageNow = newValue }
    }
    private var searchesPageNow = false
    var sheet: Sheet?
    /// What an artifact on screen can be shared as.
    var shares: [Page: [HoldAct]] = [:]
    /// And its versions.
    var versions: [Page: ArtifactVersions] = [:]
    /// Those on screen (`TerminalPage`).
    var terminals: [Page: PhoneTerminals] = [:]
    /// The Mac's screen that is (`ScreenPage`).
    var screens: [Page: PhoneScreen] = [:]
    /// And the older one the person looks at.
    @ObservationIgnored var pickedVersions: [Page: Int] = [:]
    /// Comment mode and its toggle, shared between an open artifact and the Duo's side strip.
    let artifactChrome = ArtifactChromeState()
    var asking: Asking? {
        get { askingNow }
        set { if newValue != askingNow { Keyboard.putAway(); held = nil }; askingNow = newValue }
    }
    private var askingNow: Asking?
    /// What a finger rests on offers this (`HoldCard`).
    var held: Held?
    var naming: Naming?
    /// The pages' own questions that iOS shows (`coversPages`).
    var alerts: Set<UUID> = []
    /// The instructions that are being written, and what stood there: a phone that is unfolded makes their page anew.
    var instructing: [UUID: Instructing] = [:]
    /// Of these projects they are on their way.
    var savesInstructions: Set<UUID> = []
    struct Instructing: Equatable { var text: String, before: String }
    /// What is typed there.
    var newName = ""
    @ObservationIgnored var nameWas = ""
    /// And in which field.
    @ObservationIgnored var nameField: NamedField?
    /// Which of iOS's pages to pick files on is open, and for which box.
    var picksFrom: FileSource?
    var picksFor: MessageBox?
    /// Picked files that are still being copied, by the box they are for.
    var coming: [MessageBox: [UUID]] = [:]
    /// Those that are done and wait for one before them.
    @ObservationIgnored var copied: [UUID: Result<PhoneFile, NotTaken>] = [:]
    /// Why a thread or chat couldn't be renamed, resolved, closed or deleted, or a file not be taken.
    var editProblem: String?
    /// The box of a new chat or thread that has the keyboard.
    private(set) var writes: MessageBox?
    var isWriting: Bool { writes != nil }
    /// The box of a chat that has it: two stand beside each other on a wide phone.
    var writer: UUID?
    private(set) var isMakingProject = false
    let places = Places()
    let deck = NeedDeck()
    let coach = Coach()
    /// Counts the presses on what needs the person. The page they lead to may be on screen already, with the question before this one.
    private(set) var opened = 0
    /// An alert may take its page away, and iOS may end the app in the middle of a word. What is written to the pretend Mac isn't kept.
    var message = NewMessage() { didSet { if demo == nil, message != oldValue { keepMessage() } } }
    /// The same for a new thread, by the box of its project.
    private var threadMessages: [MessageBox: NewMessage] = [:] { didSet { if demo == nil, threadMessages != oldValue { keepThreadMessages() } } }
    private static let messageKey = "newMessage", threadsKey = "newThreads", lastKey = "newMessage.last", sideKey = "sidebarBeside", picksKey = "newMessage.picks", sureKey = "newMessage.sureModes", ownKey = "newMessage.ownCopy"

    var shown: PhoneMacs { demo ?? macs }
    /// What needs the person, as the tab and the sidebar have it.
    var needsSomething: Bool { needsCount > 0 }
    /// Questions, agents to sign in again, and messages that didn't arrive.
    var needsCount: Int { deck.count + shown.links.reduce(0) { $0 + $1.undelivered.count + $1.signInsShown.count } }
    /// Its card is over what it is about: a tab's first page, or a question that is open. That one starts below it.
    var showsCoach: Bool { asking == nil ? path.isEmpty : coach.isRunning && coach.move?.id != "write" }

    @ObservationIgnored private var leaving: Task<Void, Never>?
    @ObservationIgnored private var isTidied = false
    @ObservationIgnored private var extraTime = UIBackgroundTaskIdentifier.invalid

    private init() {
        let folder = URL.applicationSupportDirectory.appending(path: "Aere Agents", directoryHint: .isDirectory)
        let keys = KeychainPhoneKeys(service: (Bundle.main.bundleIdentifier ?? "AereAgents") + ".macs")
        macs = PhoneMacs(file: folder.appending(path: "macs.json"), world: PhoneWorld(keys: keys, alertKeys: KeychainPhoneKeys(service: PhoneAlertKeys.service, group: PhoneAlertKeys.accessGroup), name: UIDevice.current.name, files: folder.appending(path: "Files", directoryHint: .isDirectory)))
        if UserDefaults.standard.bool(forKey: "demo") {
            var everyKind = false, hasUpdate = false, talksLong = false, signedOut: [RemoteSignInOffer] = []
            #if DEBUG
            everyKind = UserDefaults.standard.string(forKey: "page") == "media"
            hasUpdate = UserDefaults.standard.bool(forKey: "update")
            talksLong = UserDefaults.standard.bool(forKey: "talks")
            // `-signedOut claude,codex`; `-signsOut claude` ends in two days.
            let names = ["claude": "Claude Code", "codex": "Codex", "antigravity": "Antigravity", "opencode": "OpenCode"]
            for (key, endsAt) in [("signedOut", nil), ("signsOut", Date.now + 2 * 86_400)] as [(String, Date?)] {
                signedOut += (UserDefaults.standard.string(forKey: key) ?? "").split(separator: ",").map { RemoteSignInOffer(agent: String($0), name: names[String($0)] ?? String($0), endsAt: endsAt) }
            }
            #endif
            PhoneDemo.openScreen = DemoScreen.open
            demo = PhoneDemo.macs(everyKind: everyKind, hasUpdate: hasUpdate, talksLong: talksLong, signedOut: signedOut)
        }
        Task { [weak self] in
            for await _ in NotificationCenter.default.notifications(named: UIApplication.protectedDataDidBecomeAvailableNotification).map({ _ in () }) { self?.macs.readAgain() }
        }
        Self.tidyShared()
        #if DEBUG
        if let name = UserDefaults.standard.string(forKey: "page") { Task { await show(name) } }
        #endif
        Task { [weak self] in
            // Wi-Fi to cellular, Tailscale on or off: the old lines are most likely dead.
            for await path in NWPathMonitor() { self?.macs.networkChanged(isOffline: path.status == .unsatisfied) }
        }
    }

    // MARK: The app comes and goes

    func wake() {
        leaving?.cancel()
        leaving = nil
        endExtraTime()
        shown.wake()
        guard !isTidied, demo == nil else { return }
        // (Once, before anything is picked: what is being copied belongs to no message yet.)
        isTidied = true
        bringMessageBack()
        // (Its project or its Mac is gone: nothing leads to that box any more.)
        for case .thread(let mac, let project) in threadMessages.keys where macs[mac]?.project(project) == nil { threadMessages[.thread(mac: mac, project: project)]?.files = nil }
        macs.tidyFiles(but: ([message] + threadMessages.values).flatMap { $0.files ?? [] })
    }

    /// iOS stops the app a moment after this. What the person just pressed gets the time to arrive.
    func leave() {
        extraTime = UIApplication.shared.beginBackgroundTask { [weak self] in self?.left() }
        leaving = Task { [weak self] in
            await self?.shown.finishPresses(within: 20)
            if !Task.isCancelled { self?.left() }
        }
    }

    private func left() {
        leaving?.cancel()
        leaving = nil
        shown.sleep()
        endExtraTime()
    }

    private func endExtraTime() {
        UIApplication.shared.endBackgroundTask(extraTime)
        extraTime = .invalid
    }

    // MARK: A message that is being written

    private func keepMessage() {
        UserDefaults.standard.set(message.text.isEmpty && message.files == nil ? nil : try? JSONEncoder().encode(message), forKey: Self.messageKey)
    }

    /// (Each writes only its own: while one is read back the other isn't there yet.)
    private func keepThreadMessages() {
        let threads = threadMessages.filter { !$0.value.text.isEmpty || $0.value.files != nil || $0.value.folder != nil || $0.value.more != nil }
        UserDefaults.standard.set(threads.isEmpty ? nil : try? JSONEncoder().encode(threads), forKey: Self.threadsKey)
    }

    /// What is written in the box of a new chat or a new thread.
    subscript(box: MessageBox) -> NewMessage {
        get { box == .new ? message : threadMessages[box] ?? NewMessage() }
        set { if box == .new { message = newValue } else { threadMessages[box] = newValue == NewMessage() ? nil : newValue } }
    }

    /// Whoever a new message can go to on this Mac. While it hasn't said, only whoever got the last one. One whose Aere doesn't let a phone
    /// start chats has only its projects.
    func addressees(on link: PhoneLink) -> [Addressee] {
        if let agents = link.agentsAndSignedOut, !agents.isEmpty { return agents.map { .agent(mac: link.id, $0.kind) } }
        if isWithoutAgents(link) { return [] }
        if link.isFresh, !link.looksForAgents { return link.projects.map { .project(mac: link.id, $0.id) } }
        return last.map { $0.mac == link.id ? [$0] : [] } ?? []
    }

    /// Somebody has to sign in to one there first.
    func isWithoutAgents(_ link: PhoneLink) -> Bool { link.isFresh && !link.looksForAgents && link.agentsAndSignedOut?.isEmpty == true }

    /// Who gets the message that is being written: whoever was picked, or got the last one. What is written may have been for one that is gone:
    /// that one isn't swapped.
    var addressee: Addressee? { addressee(in: .new) }

    /// Of a new thread: one of the agents on its project's Mac, and the project's own until another is picked.
    func addressee(in box: MessageBox) -> Addressee? {
        let message = self[box], all = addressees(in: box)
        if let picked = message.addressee, all.contains(picked) || !message.isEmpty { return all.contains(picked) ? picked : nil }
        // (Gone from that Mac: another is for the person to pick.)
        if let own = projectsAgent(in: box) { return all.contains(own) ? own : nil }
        return last.flatMap { all.contains($0) ? $0 : nil } ?? all.first { !isSignedOut($0) } ?? all.first
    }

    /// The one its project's threads use. Nil: it is no thread, or that Mac doesn't say.
    private func projectsAgent(in box: MessageBox) -> Addressee? {
        guard case .thread(let mac, let project) = box else { return nil }
        return shown[mac]?.project(project)?.threadAgent.map { .agent(mac: mac, $0) }
    }

    func addressees(in box: MessageBox) -> [Addressee] {
        if box == .newProject { return shown.links.filter(\.makesProjects).flatMap { addressees(on: $0) }.filter { if case .agent = $0 { true } else { false } } }
        guard case .thread(let mac, _) = box else { return shown.links.flatMap { addressees(on: $0) } }
        // (That Mac hasn't said which agents it has.)
        if let link = shown[mac], link.agentsAndSignedOut?.isEmpty != false, !isWithoutAgents(link), let own = projectsAgent(in: box) { return [own] }
        return (shown[mac].map { addressees(on: $0) } ?? []).filter { if case .agent = $0 { true } else { false } }
    }

    /// Its Mac found it so. It may be out of date, so a message can be sent all the same.
    func isSignedOut(_ to: Addressee?) -> Bool {
        guard case .agent(let mac, let kind)? = to else { return false }
        if shown[mac]?.needsSignIn(kind) == true { return true }
        guard options(of: to).isEmpty else { return false }
        return shown[mac]?.agents?.contains { $0.kind == kind && $0.isSignedOut == true } == true
    }

    /// The Mac a new chat runs on.
    var addressedMac: PhoneLink? { addressedMac(in: .new) }

    /// `box`: `.new` or `.newProject`.
    func addressedMac(in box: MessageBox) -> PhoneLink? {
        let to = (addressee(in: box) ?? self[box].addressee ?? last).flatMap { shown[$0.mac] }
        guard box == .newProject else { return to ?? shown.links.first }
        return to.flatMap { $0.makesProjects ? $0 : nil } ?? shown.links.first(where: \.makesProjects)
    }

    private var last: Addressee? { didSet { if demo == nil { UserDefaults.standard.set(last.flatMap { try? JSONEncoder().encode($0) }, forKey: Self.lastKey) } } }

    func address(_ to: Addressee, in box: MessageBox = .new) {
        self[box].addressee = to
        last = to
    }

    /// The same agent there, if it has it.
    func address(_ link: PhoneLink, in box: MessageBox = .new) {
        let all = addressees(on: link)
        var kind: String?
        if case .agent(_, let picked)? = addressee(in: box) { kind = picked }
        if let to = all.first(where: { $0 == .agent(mac: link.id, kind ?? "") }) ?? all.first { address(to, in: box) }
    }

    /// The folder of the new chat, or project. Of the Mac it runs on: one that was picked on another isn't there.
    func folder(in box: MessageBox) -> RemoteFolders.Folder? { self[box].folderMac == addressedMac(in: box)?.id ? self[box].folder : nil }

    func take(_ folder: RemoteFolders.Folder?, on mac: UUID, in box: MessageBox = .new) {
        holdAddressee(in: box)
        var message = self[box]
        (message.folder, message.folderMac, message.ownCopy, message.more) = (folder, folder == nil ? nil : mac, nil, nil)
        self[box] = message
    }

    /// All folders of a new chat, or those a new thread gets beside its project's.
    func folders(in box: MessageBox) -> [RemoteChatFolder] {
        switch box {
        case .new:
            guard let first = folder(in: box) else { return [] }
            return [Self.chatFolder(first, ownCopy: takesOwnCopy)] + (message.more ?? [])
        case .thread: return self[box].more ?? []
        case .newProject, .chat: return []
        }
    }

    private static func chatFolder(_ folder: RemoteFolders.Folder, ownCopy: Bool) -> RemoteChatFolder {
        RemoteChatFolder(path: folder.path, name: folder.name, ownCopy: folder.isGit == true ? ownCopy : nil, isOpen: folder.isGit == true ? true : nil)
    }

    /// An Aere there that knows only one gets this one in its place.
    func add(_ folder: RemoteFolders.Folder, on link: PhoneLink, in box: MessageBox) {
        guard !folders(in: box).contains(where: { $0.path == folder.path }) else { return }
        if box == .new, !link.takesFolders || self.folder(in: box) == nil { return take(folder, on: link.id, in: box) }
        holdAddressee(in: box)
        self[box].more = (self[box].more ?? []) + [Self.chatFolder(folder, ownCopy: ownsCopy)]
    }

    func remove(folder path: String, in box: MessageBox) {
        guard box == .new, let first = folder(in: box), first.path == path else {
            let rest = self[box].more?.filter { $0.path != path } ?? []
            return self[box].more = rest.isEmpty ? nil : rest
        }
        put(message.more ?? [], on: message.folderMac)
    }

    func setOwnCopy(_ isOwn: Bool, of path: String, in box: MessageBox) {
        if box == .new, folder(in: box)?.path == path {
            message.ownCopy = nil
            ownsCopy = isOwn
        } else if let index = self[box].more?.firstIndex(where: { $0.path == path }) { self[box].more?[index].ownCopy = isOwn }
    }

    /// The folders of the next new chat, the first one first.
    private func put(_ folders: [RemoteChatFolder], on mac: UUID?) {
        guard let mac, let first = folders.first else { return (message.folder, message.folderMac, message.ownCopy, message.more) = (nil, nil, nil, nil) }
        // (Without a copy of its own a chat worked in the folder itself, whether that is a git project or not.)
        (message.folder, message.folderMac, message.ownCopy) = (.init(path: first.path, name: first.name, isGit: first.ownCopy != nil), mac, first.ownCopy ?? false)
        message.more = folders.count > 1 ? folders.dropFirst().map { RemoteChatFolder(path: $0.path, name: $0.name, ownCopy: $0.ownCopy, isOpen: $0.ownCopy != nil ? true : nil) } : nil
    }

    /// From now on it is for this one, whoever comes or goes meanwhile.
    func holdAddressee(in box: MessageBox = .new) { if self[box].addressee == nil { self[box].addressee = addressee(in: box) } }

    // MARK: How a new chat works

    /// What was picked for each agent on each Mac. The next chat has it too.
    private var picks = AppModel.keptPicks {
        didSet { if demo == nil { UserDefaults.standard.set(picks, forKey: Self.picksKey) } }
    }
    /// The modes in which an agent never asks that this phone warned the person of, where new chats start in one: the Mac, the agent and the mode.
    private var sureModes = AppModel.keptSureModes {
        didSet { if demo == nil { UserDefaults.standard.set(sureModes.sorted(), forKey: Self.sureKey) } }
    }
    /// In a git project's folder the agent has a copy of its own.
    var ownsCopy = AppModel.keptOwn { didSet { if demo == nil { UserDefaults.standard.set(ownsCopy, forKey: Self.ownKey) } } }

    /// For the chat that is being written.
    var takesOwnCopy: Bool { message.ownCopy ?? ownsCopy }

    private static var keptPicks: [String: [String: String]] { UserDefaults.standard.dictionary(forKey: picksKey) as? [String: [String: String]] ?? [:] }
    private static var keptSureModes: Set<String> { Set(UserDefaults.standard.stringArray(forKey: sureKey) ?? []) }
    private static var keptOwn: Bool { UserDefaults.standard.object(forKey: ownKey) as? Bool ?? true }

    /// What that agent offers there, as it was picked here. Empty: its Mac hasn't said.
    func options(of to: Addressee?) -> [RemoteOption] {
        guard case .agent(let mac, let kind)? = to, let link = shown[mac], let there = link.options(for: kind) else { return [] }
        let mine = picks["\(mac) \(kind)"] ?? [:]
        return there.map { option in
            var option = option
            if let value = mine[option.id], RemotePhoneLimits.mayPick(value, for: option) { option.value = value }
            // (Its Mac starts chats so. From here too, once the person was warned here.)
            else if link.takesFreeModes, let usual = option.usual, option.takes(usual), sureModes.contains("\(mac) \(kind) \(usual)") { option.value = usual }
            return option
        }
    }

    /// The same in a box. A project's thread starts with its project's model, not with the one of the last chat, and so does another agent that goes
    /// on there. `next`: whoever was picked for that.
    func options(in box: MessageBox, of next: Addressee? = nil) -> [RemoteOption] {
        // (A project's models are picked in the project.)
        let to = next ?? addressee(in: box)
        var all = box == .newProject ? [] : options(of: to)
        if case .agent(let mac, let kind)? = to, let mode = self[box].modes?["\(mac) \(kind)"], shown[mac]?.takesFreeModes == true {
            all = all.map { option in
                guard option.kind == "mode", option.takes(mode) else { return option }
                var option = option
                option.value = mode
                return option
            }
        }
        guard case .agent(_, let kind)? = to, let model = self[box].models?[kind] ?? projectsModel(in: box, of: kind) else { return all }
        return all.map { option in
            guard option.kind == "model", option.takes(model) else { return option }
            var option = option
            option.value = model
            return option
        }
    }

    /// What its project says. Nil: it leaves that open.
    private func projectsModel(in box: MessageBox, of kind: String) -> String? {
        switch box {
        case .new, .newProject: nil
        case .thread(let mac, let project): shown[mac]?.project(project)?.threadModels?[kind]
        case .chat(let mac, let project, let chat): shown[mac]?.project(project).flatMap { chat == nil ? $0.coordinatorModels : $0.threadModels }?[kind]
        }
    }

    private func isProjects(_ box: MessageBox) -> Bool { if case .chat(_, let project, _) = box { project != RemoteWire.noProject } else { box != .new } }

    /// Its Mac is only now asking the agent what it offers.
    func looksForOptions(of to: Addressee?) -> Bool {
        if case .agent(let mac, let kind)? = to { shown[mac]?.looksForOptions(of: kind) == true } else { false }
    }

    /// `to`: whoever was picked for the next message of a chat that runs. `isSure`: the person was warned of it (`FreeMode`).
    func pick(_ value: String, for option: String, of to: Addressee? = nil, in box: MessageBox = .new, isSure: Bool = false) {
        guard case .agent(let mac, let kind)? = to ?? addressee(in: box) else { return }
        if let mode = options(in: box, of: to).first(where: { $0.id == option && $0.kind == "mode" }) {
            let isFree = !RemotePhoneLimits.mayPick(value, for: mode)
            guard !isFree || (isSure && mode.takes(value) && shown[mac]?.takesFreeModes == true) else { return }
            var own = self[box].modes ?? [:]
            own["\(mac) \(kind)"] = isFree && value != mode.usual ? value : nil
            self[box].modes = own.isEmpty ? nil : own
            if isFree {
                // The next chat starts in it only where that is what the Mac's chats do.
                if value == mode.usual { startsFreely(value, option: option, of: kind, on: mac) }
                return
            }
        }
        if isProjects(box), options(in: box, of: to).contains(where: { $0.id == option && $0.kind == "model" }) {
            self[box].models = (self[box].models ?? [:]).merging([kind: value]) { $1 }
            return
        }
        picks["\(mac) \(kind)", default: [:]][option] = value
    }

    private func startsFreely(_ value: String, option: String, of kind: String, on mac: UUID) {
        sureModes.insert("\(mac) \(kind) \(value)")
        picks["\(mac) \(kind)"]?[option] = nil
    }

    /// How the chats of a Mac begin was changed in its settings: here it counts too, whatever was picked for the last one. `isSure`: as in `pick`.
    func usualChanged(_ value: String?, for option: String, of kind: String, on mac: UUID, isSure: Bool) {
        if isSure, let value { return startsFreely(value, option: option, of: kind, on: mac) }
        picks["\(mac) \(kind)"]?[option] = nil
        // It asks again: the next time it is told not to, the person is warned again.
        if shown[mac]?.options(for: kind)?.first(where: { $0.id == option })?.kind == "mode" { sureModes = sureModes.filter { !$0.hasPrefix("\(mac) \(kind) ") } }
    }

    /// One of them only goes with a warning, which the person had: nothing else brings such a mode on screen here.
    private func isSure(_ picks: [String: String], of to: Addressee) -> Bool {
        guard case .agent(let mac, let kind) = to else { return false }
        return (shown[mac]?.options(for: kind) ?? []).contains { option in picks[option.id].map { !RemotePhoneLimits.mayPick($0, for: option) } ?? false }
    }

    /// The mode as it is on screen: that Mac's own may be another by now, and a chat starts in the one that was seen or not at all. Of the
    /// rest only what is another than there.
    private func picked(of to: Addressee, from options: [RemoteOption]? = nil) -> [String: String] {
        guard case .agent(let mac, let kind) = to else { return [:] }
        let there = Dictionary((shown[mac]?.options(for: kind) ?? []).map { ($0.id, $0.value) }) { $1 }
        let mine = (options ?? self.options(of: to)).filter { $0.value != there[$0.id] || ($0.kind == "mode" && RemotePhoneLimits.mayPick($0.value, for: $0)) }
        return Dictionary(mine.map { ($0.id, $0.value) }) { $1 }
    }

    /// Of a thread the model that was picked for it, and none if that was left to its project.
    private func picked(in box: MessageBox, of next: Addressee? = nil) -> [String: String] {
        guard let to = next ?? addressee(in: box), case .agent(_, let kind) = to else { return [:] }
        let all = options(in: box, of: to), own = self[box].models?[kind]
        var picked = self.picked(of: to, from: all)
        guard own != nil || projectsModel(in: box, of: kind) != nil else { return picked }
        for option in all where option.kind == "model" { picked[option.id] = option.value == own && RemotePhoneLimits.mayPick(option.value, for: option) ? own : nil }
        return picked
    }

    /// Another one where `chat` runs, with the same agent.
    func newChat(on link: PhoneLink, like chat: UUID?) {
        let state = chat.flatMap { link.chats[$0]?.state }
        if let kind = state?.agent, link.agents?.contains(where: { $0.kind == kind }) == true { address(.agent(mac: link.id, kind)) } else { address(link) }
        if let chat { for option in link.options(in: chat) ?? [] where RemotePhoneLimits.mayPick(option.value, for: option) { pick(option.value, for: option.id) } }
        holdAddressee()
        put(chat.map(link.folders(in:)) ?? [], on: link.id)
        newChat()
    }

    // MARK: Another agent in a chat that runs

    /// Who gets the next message of a chat in its agent's place. By the chat.
    private var nextAgents: [UUID: Addressee] = [:]

    /// Nil: its own agent.
    func nextAgent(of chat: UUID?) -> Addressee? { chat.flatMap { nextAgents[$0] } }

    func hand(_ chat: UUID, to next: Addressee, isItsOwn: Bool = false) {
        nextAgents[chat] = isItsOwn ? nil : next
        if isItsOwn {
            for box in Array(threadMessages.keys) {
                guard case .chat(let mac, let project, let its) = box, its == chat || (its == nil && shown[mac]?.project(project)?.coordinator?.id == chat) else { continue }
                self[box].modes = nil
            }
        }
        // What waits there for another agent to be signed in is for this one now.
        guard case .agent(let mac, _) = next else { return }
        shown[mac]?.takeBackWaiting(in: chat, forAnother: isItsOwn)
    }

    /// The chats that went on with another agent here, with the ones before: the line that says so stays the same on the page.
    private(set) var wentOn: [UUID: UUID] = [:]
    /// The agent that a project's chat was given to here last: it stays the same chat.
    private(set) var tookOver: [UUID: String] = [:]
    /// The one whose line draws itself right now.
    private(set) var picksUp: UUID?
    /// Such a page stays, with all that is on it: iOS knows it as the earlier chat's. By the page it is now. (What was left stays in it
    /// while the page slides away.)
    private var shownAs: [Page: Page] = [:]

    /// What a page that iOS shows is by now.
    func now(_ page: Page) -> Page { shownAs.first { $0.value == page }?.key ?? page }

    /// The pages of a tab as iOS knows them.
    func stack(of tab: Tab) -> [Page] { pages(of: tab).map { shownAs[$0] ?? $0 } }

    func setStack(_ stack: [Page], of tab: Tab) {
        let old = pages(of: tab), known = self.stack(of: tab)
        setPages(stack.enumerated().map { known.indices.contains($0.offset) && known[$0.offset] == $0.element ? old[$0.offset] : $0.element }, of: tab)
    }

    /// The message goes to the agent that was picked: the chat goes on with it, on the same page.
    func goOn(from chat: UUID, in box: MessageBox, with text: String) {
        guard let next = nextAgents[chat], case .agent(let mac, let kind) = next, let link = shown[mac] else { return }
        let picks = picked(in: box, of: next), isSure = isSure(picks, of: next)
        if case .chat(_, let project, _) = box, project != RemoteWire.noProject {
            link.send(text, files: link.draftFiles(project: project, chat: chat), project: project, chat: chat, next: RemoteNextAgent(agent: kind, picks: picks, isSure: isSure ? true : nil))
            self[box].modes = nil
            link.setDraftFiles([], project: project, chat: chat)
            (nextAgents[chat], tookOver[chat]) = (nil, kind)
            return
        }
        let old = Page.chat(mac: mac, project: RemoteWire.noProject, chat), files = link.draftFiles(project: RemoteWire.noProject, chat: chat)
        let new = link.startChat(agent: kind, text: text, files: files, picks: picks, isSure: isSure, goesOnFrom: chat)
        self[box].modes = nil
        link.setDraftFiles([], project: RemoteWire.noProject, chat: chat)
        nextAgents[chat] = nil
        (wentOn[new], picksUp) = (chat, new)
        Task {
            // Once, however often its page comes.
            try? await Task.sleep(for: .seconds(2))
            if picksUp == new { picksUp = nil }
        }
        replace(old, with: .chat(mac: mac, project: RemoteWire.noProject, new), isSame: true)
    }

    /// A message that didn't get there goes away. `edits`: back into a box.
    func takeBack(_ message: PhoneLink.Outgoing, on link: PhoneLink, edits: Bool = false) {
        let project = message.project
        guard message.startsChat == true, let chat = message.chat, link.outgoing(project: project, chat: chat).count == 1 else {
            // (Its words are still for the agent that was picked with them.)
            if edits, let chat = message.chat, let next = message.next, link.agent(of: chat) != next.agent { nextAgents[chat] = .agent(mac: link.id, next.agent) }
            return edits ? link.edit(message.id) : link.discard(message.id)
        }
        // Its chat is nowhere without it: back to the one it went on from, with what is still in the box.
        let page = Page.chat(mac: link.id, project: project, chat), written = link.draft(project: project, chat: chat), picked = link.draftFiles(project: project, chat: chat)
        let box = MessageBox.chat(mac: link.id, project: project, chat), isMore = !written.isEmpty || !picked.isEmpty || coming[box]?.isEmpty == false
        if let before = message.start?.setup?.goesOnFrom, link.isThere(before) {
            Keyboard.putAway()
            if edits { link.edit(message.id) } else { link.discard(message.id) }
            link.moveDraft(from: chat, to: before)
            if let still = coming.removeValue(forKey: box) { coming[.chat(mac: link.id, project: project, before), default: []] += still }
            // (Not for words that were in the earlier chat's box all along.)
            if let kind = message.start?.agent, edits || isMore { nextAgents[before] = .agent(mac: link.id, kind) }
            replace(page, with: .chat(mac: link.id, project: project, before))
        } else if edits { link.edit(message.id) } else if !isMore {
            link.discard(message.id)
            replace(page, with: nil)
        } else {
            // What was written on starts it.
            link.edit(message.id)
            link.setDraft(written, project: project, chat: chat)
            link.setDraftFiles(picked, project: project, chat: chat)
            link.files.remove(message.files ?? [])
        }
    }

    /// `isSame`: it goes on as it is, with the keyboard.
    private func replace(_ page: Page, with other: Page?, isSame: Bool = false) {
        if let other {
            let first = shownAs.removeValue(forKey: page) ?? page
            shownAs[other] = first == other ? nil : first
        }
        let new = paths.mapValues { $0.compactMap { $0 == page ? other : $0 } }
        if isSame { pathsNow = new } else { paths = new }
    }

    func write(in box: MessageBox = .new) {
        guard writes != box else { return }
        bringMessageBack()
        holdAddressee(in: box)
        asking = nil
        // Before the card goes: the keyboard is this box's from now on.
        writes = box
        // One beside it had the keyboard.
        if writer != nil { withAnimation(.fade) { writer = nil } }
        if setup != .commands { setup = nil }
        if box == .new { coach.did("write") }
    }

    /// The keyboard went to a box beside the one that a "/" was typed in: it stays up.
    func leaveCommands() { if setup == .commands { setupNow = nil } }

    /// How many show each box: for a moment two, when the phone is unfolded.
    @ObservationIgnored private var boxes: [MessageBox: Int] = [:]

    func boxComes(_ box: MessageBox) { boxes[box, default: 0] += 1 }

    /// With its page. A keyboard that was still up for it belongs to nothing then.
    func boxGoes(_ box: MessageBox) {
        boxes[box, default: 1] -= 1
        if boxes[box] == 0, writes == box { stopWriting(isGone: true) }
    }

    /// What was written stays, and is there the next time. `isGone`: the keyboard is, or belongs to another field already.
    func stopWriting(isGone: Bool = false) {
        let box = writes ?? .new
        if isWriting, !isGone { Keyboard.putAway() }
        writes = nil
        if self[box].isEmpty { self[box].addressee = nil }
    }

    /// The page goes, and nothing was written there: a mode in which an agent never asks was picked for a message that isn't coming.
    private func dropFreeModes() {
        if message.isEmpty { message.modes = nil }
        for (box, written) in threadMessages where written.isEmpty && written.modes != nil { self[box].modes = nil }
    }

    func sendMessage() {
        // First: a correction that iOS still has for the last word belongs to it, not to the empty box afterwards.
        Keyboard.putAway()
        if runsCommand(in: .new, open: { setup = $0 }) { return }
        guard let to = addressee, !message.isEmpty, coming[.new]?.isEmpty != false, let link = shown[to.mac] else { return }
        let page: Page
        switch to {
        case .agent(let mac, let kind):
            let folder = message.folderMac == mac ? message.folder : nil, picks = picked(in: .new)
            page = .chat(mac: mac, project: RemoteWire.noProject, link.startChat(agent: kind, text: spelled(message.text, in: .new), files: message.files ?? [], folder: folder?.path, ownCopy: folder == nil ? nil : folder?.isGit == true ? takesOwnCopy : message.ownCopy, picks: picks, isSure: isSure(picks, of: to), more: folder == nil || !link.takesFolders ? [] : message.more ?? []))
        case .project(let mac, let id):
            guard let project = link.project(id) else { return }
            link.send(message.text, files: message.files ?? [], project: id, chat: project.coordinator?.id)
            page = .project(mac: mac, id)
        }
        last = to
        message = NewMessage()
        writes = nil
        show([page])
    }

    /// A page that takes another's place: iOS would cut from one to the other.
    private static func fadeOver() {
        let window = UIApplication.shared.connectedScenes.lazy.compactMap { ($0 as? UIWindowScene)?.keyWindow }.first
        guard let window, let old = window.snapshotView(afterScreenUpdates: false) else { return }
        old.isUserInteractionEnabled = false
        window.addSubview(old)
        UIView.animate(withDuration: 0.2, delay: 0, options: [.curveEaseOut, .allowUserInteraction]) { old.alpha = 0 } completion: { _ in old.removeFromSuperview() }
    }

    /// Its page takes the place of the one it was written on.
    func startThread(on mac: UUID, of project: UUID) {
        Keyboard.putAway()
        let box = MessageBox.thread(mac: mac, project: project)
        if runsCommand(in: box, open: { setup = $0 }) { return }
        let message = self[box]
        guard let to = addressee(in: box), case .agent(_, let kind) = to, !message.isEmpty, coming[box]?.isEmpty != false, let link = shown[mac] else { return }
        let picks = picked(in: box)
        let thread = link.startThread(in: project, agent: kind, text: spelled(message.text, in: box), files: message.files ?? [], picks: picks, isSure: isSure(picks, of: to), more: link.takesFolders ? message.more ?? [] : [])
        last = to
        self[box] = NewMessage()
        writes = nil
        setup = nil
        Self.fadeOver()
        openThread(thread, of: project, on: mac)
    }

    /// Its page takes the place of the one it was named on.
    func makeProject() async {
        Keyboard.putAway()
        let box = MessageBox.newProject, message = self[box], folder = folder(in: box)
        guard !isMakingProject, let to = addressee(in: box), case .agent(let mac, let kind) = to, let link = shown[mac], !message.isEmpty || folder != nil else { return }
        var asked = NewMessage.AskedProject(id: UUID(), mac: mac, agent: kind, name: message.text, folder: folder?.path)
        if let old = message.asked {
            asked.id = old.id
            if asked != old { asked.id = UUID() }
        }
        self[box].asked = asked
        writes = nil
        setup = nil
        isMakingProject = true
        let problem = await link.makeProject(asked.id, name: asked.name, folder: asked.folder, agent: kind)
        isMakingProject = false
        if let problem { return editProblem = problem }
        last = to
        openMadeProject()
    }

    /// The one that was asked for is there, maybe only now: its page takes the place of the one it was named on, in whichever tab that is.
    func openMadeProject() {
        guard !isMakingProject, let asked = self[.newProject].asked, shown[asked.mac]?.project(asked.id) != nil else { return }
        self[.newProject] = NewMessage()
        func isNaming(_ page: Page) -> Bool { if case .newProject = page { true } else { false } }
        guard paths.values.contains(where: { $0.contains(where: isNaming) }) else { return }
        if path.last.map(isNaming) == true { Self.fadeOver() }
        paths = paths.mapValues { $0.map { isNaming($0) ? .project(mac: asked.mac, asked.id) : $0 } }
    }

    /// Named, but not there yet.
    func newProject() {
        guard let link = addressedMac(in: .newProject) else { return }
        path.append(.newProject(mac: link.id))
    }

    /// When it is written in, not when the app starts: for an alert iOS can start it before anything can be read.
    func bringMessageBack() {
        guard demo == nil else { return }
        if last == nil, let data = UserDefaults.standard.data(forKey: Self.lastKey), let kept = try? JSONDecoder().decode(Addressee.self, from: data) { last = kept }
        if threadMessages.isEmpty, let data = UserDefaults.standard.data(forKey: Self.threadsKey), let kept = try? JSONDecoder().decode([MessageBox: NewMessage].self, from: data) { threadMessages = kept }
        guard message.text.isEmpty, message.files == nil, let data = UserDefaults.standard.data(forKey: Self.messageKey), let kept = try? JSONDecoder().decode(NewMessage.self, from: data) else { return }
        message = kept
    }

    // MARK: Looking around first

    func lookAround() {
        startOver()
        demo = PhoneDemo.macs()
        (message, threadMessages, last) = (NewMessage(), [:], nil)
        demo?.wake()
    }

    func stopLookingAround() {
        startOver()
        demo?.sleep()
        (message, threadMessages, last) = (NewMessage(), [:], nil)
        (picks, sureModes, ownsCopy) = (Self.keptPicks, Self.keptSureModes, Self.keptOwn)
        demo = nil
        bringMessageBack()
        macs.wake()
    }

    private func startOver() {
        goHome()
        asking = nil
        writes = nil
        setup = nil
        (nextAgents, tookOver) = ([:], [:])
        coming = [:]
        coach.stop()
        deck.clear()
    }

    /// Tried in the app itself. `hasQuestions`: the pretend Mac's agents ask something, a real one's may not.
    func teach(hasQuestions: Bool) {
        let asks = [Coach.Move(id: "answer", words: "An agent asks. Tap an answer."), .init(id: "review", words: "Bigger questions open up first."), .init(id: "allow", words: "Read it, then allow it once.")]
        goHome()
        if hasQuestions { tab = .needs }
        coach.run((hasQuestions ? asks : []) + [.init(id: "write", words: "Tell an agent something.")], after: 1.4)
    }

    #if DEBUG
    /// `-demo YES -page ask`: straight to a page, for pictures of each without a hand on the screen. `-update YES`: a newer Aere waits on that Mac. `-talks YES`: its answers are long and
    /// take their time.
    private func show(_ name: String) async {
        try? await Task.sleep(for: .seconds(1))
        guard let link = shown.links.first, let project = link.projects.first else {
            if name == "setUp" { sheet = .setUp }
            return
        }
        switch name {
        case "projects": tab = .projects
        case "needs": tab = .needs
        case "side": toggleSide()
        case "project": show([.project(mac: link.id, project.id)])
        case "search": search()
        case "add": setup = .add
        case "who": setup = .who
        case "mode": setup = .mode
        case "mac": setup = .mac
        case "folder": setup = .folder
        case "threads": show([.project(mac: link.id, project.id), .threads(mac: link.id, project.id)])
        case "newThread": show([.project(mac: link.id, project.id), .threads(mac: link.id, project.id), .newThread(mac: link.id, project.id)])
        case "thread": if let thread = project.threads.first { show([.project(mac: link.id, project.id), .threads(mac: link.id, project.id), .chat(mac: link.id, project: project.id, thread.id)]) }
        case "chat", "media": if let chat = link.plainChats?.first { show([.chat(mac: link.id, project: RemoteWire.noProject, chat.id)]) }
        case "ask", "question": if let need = shown.needs.first(where: { ($0.projectID == project.id) == (name == "ask") }) { tab = .needs; open(need) }
        case "write": write()
        case "terminal": show([.project(mac: link.id, project.id), .terminal(mac: link.id, project: project.id, chat: project.coordinator?.id)])
        case "macTerminal": openTerminal(on: link.id)
        case "screen": openScreen(of: link.id)
        case "usage": show([.usage(mac: link.id)])
        case "setUp": sheet = .setUp
        case "settings", "macSettings", "agent", "keys", "plugins", "notes", "note":
            let mac = SettingsPage.mac(link.id)
            SettingsScreen.first = switch name {
            case "macSettings": [mac]
            case "agent": [mac, .agent(mac: link.id, "claude")]
            case "keys": [mac, .agent(mac: link.id, "opencode")]
            case "plugins": [mac, .plugins(mac: link.id)]
            case "notes": [mac, .notes(mac: link.id)]
            case "note": [mac, .notes(mac: link.id), .note(mac: link.id, PhoneNoteDraft(owner: RemoteWire.noProject), by: nil)]
            default: []
            }
            sheet = .settings
        case "next": if let chat = link.plainChats?.first, let to = addressees(on: link).last { hand(chat.id, to: to); show([.chat(mac: link.id, project: RemoteWire.noProject, chat.id)]) }
        case "newProject": tab = .projects; newProject()
        case "artifacts": showArtifacts()
        case "artifact":
            for chat in link.plainChats ?? [] {
                let page = Page.chat(mac: link.id, project: RemoteWire.noProject, chat.id)
                show([page])
                try? await Task.sleep(for: .seconds(0.6))
                let made = link.chats[chat.id]?.entries.lazy.compactMap { if case .artifact(let one)? = RemoteCard($0)?.kind { one.artifact } else { nil } }.first
                if let made { return path = [page, .artifact(mac: link.id, project: RemoteWire.noProject, chat: chat.id, made)] }
            }
        case "projectSettings": show([.projectSettings(mac: link.id, project.id)])
        case "projectKit": show([.projectSettings(mac: link.id, project.id), .projectKit(mac: link.id, project.id)])
        default: break
        }
    }
    #endif

    // MARK: Getting around

    /// Every tab at its first page, and the first tab.
    func goHome() {
        paths = [:]
        tab = .chats
        isSideOut = false
        setup = nil
        searchesPage = false
    }

    /// From anywhere: in the tab where such pages are, with nothing behind them but its first page.
    func show(_ pages: [Page]) {
        held = nil
        let new = pages.first.map { $0.project == RemoteWire.noProject ? .chats : .projects } ?? tab
        // (All of it, before the keyboard goes.)
        (tabNow, pathsNow[new]) = (new, pages)
        pagesChanged()
        stopWriting()
        dropFreeModes()
        isSideOut = false
        setup = nil
        searchesPage = false
    }

    /// The one that is on screen goes back to its first page.
    func pick(_ new: Tab) {
        if tab == new { pathsNow[new] = [] }
        tabNow = new
        pagesChanged()
        stopWriting()
        dropFreeModes()
        isSideOut = false
        setup = nil
        searchesPage = false
    }

    /// Its first page.
    func show(_ new: Tab) {
        pathsNow[new] = []
        pick(new)
    }

    func newChat() { show(.chats) }

    func showSettings() { sheet = .settings }

    /// It goes, and so do its pages.
    func leave(_ chat: UUID) {
        func isIts(_ page: Page) -> Bool { if case .chat(_, _, chat) = page { true } else { false } }
        guard paths.values.contains(where: { $0.contains(where: isIts) }) else { return }
        paths = paths.mapValues { path in path.firstIndex(where: isIts).map { Array(path[..<$0]) } ?? path }
    }

    /// The page of one that is deleted goes. What was opened after it stays closed.
    func leave(artifact: UUID) {
        func isIts(_ page: Page) -> Bool { if case .artifact(_, _, _, artifact) = page { true } else { false } }
        guard paths.values.contains(where: { $0.contains(where: isIts) }) else { return }
        paths = paths.mapValues { path in path.firstIndex(where: isIts).map { Array(path[..<$0]) } ?? path }
    }

    /// The pages of one that isn't in the list any more.
    func leave(project: UUID) {
        func isIts(_ page: Page) -> Bool { page.project == project }
        guard paths.values.contains(where: { $0.contains(where: isIts) }) else { return }
        paths = paths.mapValues { path in path.firstIndex(where: isIts).map { Array(path[..<$0]) } ?? path }
    }

    func goBack() {
        setup = nil
        // Back at the threads their search is as it was left.
        if !path.isEmpty, path.removeLast().hasSearch { searchesPage = false }
    }

    func toggleSide() {
        Keyboard.putAway()
        stopWriting()
        setup = nil
        guard isWide else { return isSideOut.toggle() }
        if hasSide { keepsSide = false } else {
            // There is no room for all three.
            closePanel()
            keepsSide = true
        }
        UserDefaults.standard.set(keepsSide, forKey: Self.sideKey)
    }

    /// An artifact is the page on top: it takes the whole display.
    func isShowingArtifact() -> Bool { path.last?.isArtifact == true }

    /// The sidebar is beside the page.
    var hasSide: Bool { ArtifactCanvasLayout.showsSidebar(isWide: isWide, keepsSide: keepsSide, hasPanel: panel != nil, topIsArtifact: isShowingArtifact()) }

    private func threadsAt(in tab: Tab) -> Int? { isWide ? paths[tab]?.firstIndex(where: \.isBeside) : nil }

    /// What is beside the page: the threads, and what was opened from them.
    var panel: [Page]? { threadsAt(in: tab).map { Array(path[$0...]) } }

    /// A page that takes all of the screen, without the tabs below it.
    var fillsPage: Bool {
        if panel != nil, !isShowingArtifact() { return false }
        switch path.last {
        case .terminal?, .screen?, .artifact?: return true
        default: return false
        }
    }
    /// The right-hand panel shows a terminal (`PanelPages`).
    var isTerminalInPanel: Bool { if case .terminal? = panel?.last { true } else { false } }
    /// And is dark in both looks.
    var isDarkPage: Bool { if case .terminal? = path.last { fillsPage } else { false } }

    /// And has its own way back, and no clock over it.
    var hasOwnMarks: Bool { fillsPage && path.last.flatMap { screens[$0] }?.hasHalf == true }

    /// The terminals of what is on screen come, or go.
    func toggleTerminal() {
        switch path.last {
        case .project(let mac, let project)?: path.append(.terminal(mac: mac, project: project, chat: shown[mac]?.project(project)?.coordinator?.id))
        case .chat(let mac, let project, let chat)?: path.append(.terminal(mac: mac, project: project, chat: chat))
        case .terminal?: goBack()
        default: break
        }
    }

    /// All of that Mac's.
    func openTerminal(on mac: UUID) {
        sheet = nil
        show([.terminal(mac: mac, project: RemoteWire.noProject, chat: nil)])
    }

    func openScreen(of mac: UUID) {
        sheet = nil
        show([.screen(mac: mac)])
    }

    /// The last one of a page was closed or ended.
    func leave(terminals page: Page) {
        paths = paths.mapValues { path in path.firstIndex(of: page).map { Array(path[..<$0]) } ?? path }
    }

    /// The pages of a tab that lie over each other: all of them, or those before the panel's.
    func pages(of tab: Tab) -> [Page] { threadsAt(in: tab).map { Array(paths[tab, default: []][..<$0]) } ?? paths[tab] ?? [] }

    /// What the finger that swipes back, or a link in a page, made of them.
    func setPages(_ pages: [Page], of tab: Tab) {
        let old = self.pages(of: tab)
        guard pages != old else { return }
        setup = nil
        // With the project its threads go too.
        paths[tab] = pages
        // (Swiped back.)
        if tab == self.tab, !pages.contains(where: \.hasSearch) { searchesPage = false }
    }

    /// `pages`: those after the threads themselves.
    func setPanel(_ pages: [Page]) {
        guard let at = threadsAt(in: tab) else { return }
        setup = nil
        path = Array(path[...at]) + pages
    }

    func closePanel() {
        setup = nil
        if let at = threadsAt(in: tab) { path = Array(path[..<at]) }
        searchesPage = false
    }

    /// Those of the project on screen.
    func openThreads() {
        guard case .project(let mac, let project)? = path.last else { return }
        path.append(.threads(mac: mac, project))
    }

    /// From its project's chat, or its threads: beside that chat where there is room.
    func openThread(_ thread: UUID, of project: UUID, on mac: UUID) {
        let page = Page.chat(mac: mac, project: project, thread)
        guard path.last != page else { return }
        // (Back from it isn't the box it was written in.)
        let path = path.last == .newThread(mac: mac, project) ? path.dropLast() : path
        if isWide, let at = path.firstIndex(of: .project(mac: mac, project)) { self.path = Array(path[...at]) + [.threads(mac: mac, project), page] } else { self.path = path + [page] }
    }

    /// The box for one, beside its project's chat where there is room.
    func newThread() {
        guard let on = path.last else { return }
        let page = Page.newThread(mac: on.mac, on.project)
        guard on != page else { return }
        path += isWide && !on.isThreads ? [.threads(mac: on.mac, on.project), page] : [page]
    }

    /// The same from one of its chats.
    func newThread(of project: UUID, on mac: UUID) {
        path = threads(of: project, on: mac) + [.newThread(mac: mac, project)]
    }

    /// Beside its project's chat, or over it. (From a chat that was opened by itself there is no such page below.)
    func showThreads(of project: UUID, on mac: UUID) { path = threads(of: project, on: mac) }

    /// (In one go: see `pagesChanged`.)
    private func threads(of project: UUID, on mac: UUID) -> [Page] {
        let threads = Page.threads(mac: mac, project)
        let before = (path.firstIndex(of: threads) ?? path.firstIndex(of: .project(mac: mac, project)).map { $0 + 1 }).map { Array(path[..<$0]) } ?? []
        return before.isEmpty ? [.project(mac: mac, project), threads] : before + [threads]
    }

    /// A tap on an alert. The question asks the Mac itself and says so if it is over; its chat is behind it.
    func open(_ alert: PhoneAlert?) {
        if demo != nil { stopLookingAround() }
        sheet = nil
        asking = nil
        writes = nil
        coach.stop()
        AgentsFirstRun.shared.giveWay(self)
        guard let alert, let place = macs.place(of: alert) else { return goHome() }
        show([place.link.project(place.project).map { page(of: place.chat, in: $0, on: place.link.id) } ?? .chat(mac: place.link.id, project: place.project, place.chat)])
        // Direct `notify_person` alerts have no question (`ask == nil`): open the chat/thread itself.
        if alert.alert.ask != nil { ask(Asking(mac: place.link.id, project: place.project, chat: place.chat)) }
    }

    func ask(_ asking: Asking) {
        opened += 1
        stopWriting()
        self.asking = asking
        coach.did("review")
    }

    func isShowing(_ chat: UUID?) -> Bool {
        if let asking { return asking.chat == chat }
        // Beside each other: a project's chat and one of its threads.
        return [path.last, panel.flatMap { _ in pages(of: tab).last }].contains { page in
            switch page {
            case .chat(_, _, let shown)?: shown == chat
            case .project(let mac, let project)?: chat != nil && shown[mac]?.project(project)?.coordinator?.id == chat
            default: false
            }
        }
    }

    /// From its card.
    func open(_ need: PhoneNeed) {
        // What isn't a question stands in the chat: why it stopped, what its browser waits for.
        if need.isQuestion { ask(Asking(mac: need.mac, project: need.projectID, chat: need.thread.id, place: NeedDeck.place(need.id))) }
        else { show([need.project.map { page(of: need.thread.id, in: $0, on: need.mac) } ?? .chat(mac: need.mac, project: need.projectID, need.thread.id)]) }
    }

    /// One that an update there would stop, or that waits for the person first.
    func open(_ chat: RemoteUpdate.Chat, on link: PhoneLink) {
        sheet = nil
        if let need = link.needs.first(where: { $0.thread.id == chat.id }) { return open(need) }
        let project = link.projects.first { $0.chats.contains { $0.id == chat.id } }
        show([project.map { page(of: chat.id, in: $0, on: link.id) } ?? .chat(mac: link.id, project: RemoteWire.noProject, chat.id)])
    }

    /// Where a message is that didn't arrive.
    func open(_ message: PhoneLink.Outgoing, on link: PhoneLink) {
        if let project = link.project(message.project) { show([message.chat.map { page(of: $0, in: project, on: link.id) } ?? .project(mac: link.id, project.id)]) }
        else if let chat = message.chat { show([.chat(mac: link.id, project: message.project, chat)]) }
    }

    func page(of chat: UUID, in project: RemoteProject, on mac: UUID) -> Page {
        chat == project.coordinator?.id ? .project(mac: mac, project.id) : .chat(mac: mac, project: project.id, chat)
    }
}
