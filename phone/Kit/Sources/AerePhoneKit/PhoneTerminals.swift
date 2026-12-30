//
//  PhoneTerminals.swift
//  AerePhoneKit
//
//  (Screen and terminal, 2026-12-29) The terminals of one Mac as a page of the phone shows them: which there are, which one is in front, and
//  what stands in the way of them (no connection, a yes that is needed at that Mac, Face ID). As `TerminalPanel` on the Mac. The programs in
//  them run there and go on when the page is gone.
//
//  A terminal is as good as sitting at that Mac: whether this phone may have one is that Mac's to say, at every key (RemoteBytes.swift).
//  Face ID is this phone's own question on top, for whoever holds it.
//

import AereAgentKit
import Foundation
import Observation

/// One terminal, over as many lines as it takes. Its screen hangs itself on `reader`.
@MainActor
public final class PhoneTerminal: Identifiable {
    public let id: UUID
    public let reader = RemoteTerminalReader()
    /// The view that draws it, kept with what scrolled away in it while another one is in front.
    public var screen: AnyObject?
    /// It isn't shown any more, so its screen can stop. The terminal may go on there.
    public var onDrop: (() -> Void)?
    /// It had another device's size, and is used from here again: the screen goes back to `fits`.
    public var onOwnSize: (() -> Void)?
    /// How much fits on the page. Nil: it has none yet, and nothing is opened.
    public private(set) var fits: RemoteTerminalSize?
    /// Its lines break as on another device, which uses it.
    public private(set) var isForeign = false

    fileprivate let chat: UUID?, project: UUID?
    /// It is there on its Mac: from now on it is taken up, never made anew.
    fileprivate var isKnown: Bool
    private weak var page: PhoneTerminals?
    private var said: RemoteTerminalSize?
    private var isWaiting = false
    /// One that was there already began long ago.
    private let began: Date

    fileprivate init(_ id: UUID, chat: UUID?, project: UUID?, isKnown: Bool, page: PhoneTerminals) {
        self.id = id
        self.chat = chat
        self.project = project
        self.isKnown = isKnown
        began = isKnown ? .distantPast : Date()
        self.page = page
        reader.onExit = { [weak self] _ in self.map { $0.page?.ended($0.id, atOnce: Date().timeIntervalSince($0.began) < 3) } }
        reader.onLost = { [weak self] in self?.lost($0) }
    }

    /// The line is there (again).
    fileprivate func takeUp() {
        guard !reader.isOn, !reader.hasExited, let fits, let page, page.obstacle == nil else { return }
        said = fits
        if isForeign {
            isForeign = false
            onOwnSize?()
        }
        reader.take(up: page.link.bytes.open(.terminal, RemoteTerminalOpening(terminal: id, chat: chat, project: project, isKnown: isKnown, size: fits, have: reader.have)))
    }

    private func lost(_ problem: RemoteBytesProblem?) {
        switch problem {
        case .nothingThere: page?.gone(id)
        case .refused? where !isKnown, .tooMany? where !isKnown: page?.refused(id, problem ?? .refused)
        default:
            // What stands in the way says so on the page. Without anything it was only this stream.
            guard !isWaiting, let page else { return }
            isWaiting = true
            Task { [weak self, second = page.link.second] in
                try? await Task.sleep(for: .seconds(second))
                self?.isWaiting = false
                self?.takeUp()
            }
        }
    }

    // MARK: Its size

    /// The page has another one, or its first. (Only the person turns the phone or calls the keyboard: they work with it here.)
    public func fit(_ size: RemoteTerminalSize) {
        let size = size.bounded
        guard size != fits || isForeign else { return }
        fits = size
        guard reader.isOn else { return takeUp() }
        if isForeign { said = nil }
        isForeign = false
        say(size)
    }

    /// Another device has it in use: its lines break as they do there.
    public func follows(_ size: RemoteTerminalSize) { isForeign = size != fits }

    /// The person works with it here now. True: it had another device's size, so the screen goes back to `fits`.
    public func use() -> Bool {
        guard isForeign || !reader.isInUse, let fits else { return false }
        isForeign = false
        said = nil
        say(fits)
        return true
    }

    private func say(_ size: RemoteTerminalSize) {
        guard size != said else { return }
        said = size
        reader.resize(size)
    }

    /// What the person types.
    public func type(_ data: Data) { reader.type(data) }
}

@MainActor @Observable
public final class PhoneTerminals {
    /// Why there is no terminal to show.
    public enum Obstacle: Equatable, Sendable {
        /// Face ID first.
        case locked
        /// The line isn't there yet, or not again.
        case connecting
        /// What is wrong, in words.
        case away(String)
        /// The Aere there can't.
        case cannot
        /// The person at that Mac has to say yes first. `isAsked`: the question is on its screen.
        case asks(isAsked: Bool, saidNo: Bool)
    }

    /// Which ones it shows, and where a new one starts.
    public struct Scope: Equatable, Sendable {
        /// The project they are of (`RemoteWire.noProject`: none), and the chat whose folder a new one starts in; without one it is the project's.
        /// Neither: all of that Mac's, and a new one starts in the person's home.
        public var project: UUID?
        public var chat: UUID?
        public init(project: UUID? = nil, chat: UUID? = nil) {
            self.project = project
            self.chat = chat
        }
    }

    public let link: PhoneLink
    public let scope: Scope
    /// The person showed who they are, on this visit.
    public private(set) var isUnlocked = false
    /// The one in front.
    public private(set) var selected: UUID?
    /// Something to tell, once.
    public var problem: String?
    /// The last one was closed or ended.
    @ObservationIgnored public var onEmpty: (() -> Void)?

    @ObservationIgnored private var open: [UUID: PhoneTerminal] = [:]
    /// Opened here, and not listed by its Mac yet.
    private var pending: [RemoteTerminal] = []
    /// As that Mac listed those that are open here: when one ends, the list says so before the terminal itself does.
    private var listed: [UUID: RemoteTerminal] = [:]
    /// Ended as soon as they began: what they wrote says why, so it stays to be read.
    private var kept: [RemoteTerminal] = []
    /// Being closed: out of the list at once.
    private var closing: Set<UUID> = []
    /// The question is on its way there, and what that Mac had said before it.
    private var isAsking = false
    @ObservationIgnored private var before: RemoteGrantState?
    /// It asks for the yes by itself once, when the person opened the page.
    @ObservationIgnored private var asksByItself = true
    /// A new one is wanted as soon as nothing is in the way.
    @ObservationIgnored private var wantsNew = true
    /// The last one is over, and the page hasn't gone yet.
    @ObservationIgnored private var isOver = false
    @ObservationIgnored private var closers: [(id: UUID, reader: RemoteTerminalReader)] = []

    public init(_ link: PhoneLink, _ scope: Scope = Scope()) {
        self.link = link
        self.scope = scope
    }

    // MARK: What it shows

    public var obstacle: Obstacle? {
        guard isUnlocked else { return .locked }
        switch link.state {
        case .on: break
        case .connecting: return .connecting
        default: return link.troubleText.map { .away($0.title) } ?? .connecting
        }
        guard let state = link.grants else { return link.isFresh && !link.hasTerminal ? .cannot : .connecting }
        guard state.offers(.terminal) else { return .cannot }
        return state.grants.terminal ? nil : .asks(isAsked: isAsking || state.asking == .terminal, saidNo: !isAsking && state.saidNo == .terminal)
    }

    private var chats: Set<UUID>? {
        guard let project = scope.project else { return nil }
        guard project != RemoteWire.noProject else { return scope.chat.map { [$0] } }
        return Set(link.project(project)?.chats.map(\.id) ?? []).union([scope.chat].compactMap { $0 })
    }

    /// Those there are, the ones just opened last.
    public var shown: [RemoteTerminal] {
        let chats = chats, project = project
        func has(_ terminal: RemoteTerminal) -> Bool {
            guard !closing.contains(terminal.id) else { return false }
            return chats.map { chats in terminal.chat.map(chats.contains) == true || project != nil && terminal.project == project } ?? true
        }
        var all = link.terminals.filter(has), ids = Set(all.map(\.id))
        // One that ended, and its screen hasn't heard yet what it wrote last and that it is over.
        let ending = obstacle != nil ? [] : listed.values.filter { terminal in open[terminal.id].map { $0.reader.isOn && !$0.reader.hasExited } == true && has(terminal) }
        for more in [ending.sorted { $0.began < $1.began }, kept, pending] { all += more.filter { ids.insert($0.id).inserted } }
        return all
    }
    /// The one a new terminal is of.
    private var project: UUID? { scope.project == RemoteWire.noProject ? nil : scope.project }

    public var front: PhoneTerminal? {
        guard let selected else { return nil }
        if let there = open[selected] { return there }
        let item = pending.first { $0.id == selected }, new = PhoneTerminal(selected, chat: item?.chat, project: item?.project, isKnown: item == nil, page: self)
        open[selected] = new
        return new
    }

    /// Something changed: that Mac's list, the line to it, what this phone may, whether it is unlocked. (`changes` says when.)
    public func refresh() {
        let there = Set(link.terminals.map(\.id))
        for id in there { open[id]?.isKnown = true }
        if pending.contains(where: { there.contains($0.id) }) { pending.removeAll { there.contains($0.id) } }
        if !closing.isSubset(of: there) { closing.formIntersection(there) }
        let known = link.terminals.reduce(into: listed.filter { open[$0.key] != nil }) { $0[$1.id] = $1 }
        if known != listed { listed = known }
        // The question is there, or was answered.
        if isAsking, link.grants != before { isAsking = false }
        let obstacle = obstacle
        if case .asks(false, false) = obstacle, asksByItself { ask() }
        // From now on only the person asks again.
        if case .asks(_, true) = obstacle { asksByItself = false }
        // The yes was taken back, and that Mac ended all there were: with the next one it begins anew.
        if case .asks = obstacle, !wantsNew {
            (wantsNew, isOver) = (true, false)
            open.keys.forEach(drop)
            (selected, pending, kept, listed) = (nil, [], [], [:])
        }
        guard obstacle == nil else { return }
        asksByItself = false
        let shown = shown
        if wantsNew {
            wantsNew = false
            if shown.isEmpty { return openNew() }
        }
        // One that is gone there.
        for id in open.keys where !shown.contains(where: { $0.id == id }) { drop(id) }
        if selected == nil || !shown.contains(where: { $0.id == selected }) {
            let hadOne = selected != nil
            selected = shown.last?.id
            if hadOne, selected == nil { emptied() }
        }
        open.values.forEach { $0.takeUp() }
        // The line was gone before that Mac heard it.
        for id in closing where !closers.contains(where: { $0.id == id && $0.reader.isOn }) { sayClose(id) }
        goIfOver()
    }

    /// What `refresh` looks at.
    public var changes: Changes { Changes(obstacle: obstacle, terminals: link.terminals, grants: link.grants) }
    public struct Changes: Equatable {
        let obstacle: Obstacle?, terminals: [RemoteTerminal], grants: RemoteGrantState?
    }

    // MARK: Who holds the phone

    public func unlock() {
        isUnlocked = true
        refresh()
    }

    /// The page is away, or the phone is: nothing more comes here, and Face ID is asked for again. What scrolled by stays on its screens.
    public func lock() {
        isUnlocked = false
        open.values.forEach { $0.reader.leave() }
    }

    /// The page is gone, and its screens with it.
    public func leave() {
        lock()
        open.keys.forEach(drop)
    }

    // MARK: The yes at that Mac

    public func ask() {
        guard !isAsking else { return }
        asksByItself = false
        isAsking = true
        before = link.grants
        Task {
            guard let problem = await link.press({ .askGrant(id: $0, .terminal) }) else { return refresh() }
            isAsking = false
            self.problem = problem
        }
    }

    // MARK: Opening and closing

    public func openNew() {
        guard obstacle == nil else { return }
        let id = UUID()
        pending.append(RemoteTerminal(id: id, name: "Terminal", folder: "", chat: scope.chat, project: project))
        selected = id
    }

    public func select(_ id: UUID) { if shown.contains(where: { $0.id == id }) { selected = id } }

    /// The person closed it: what runs in it ends. (A question about it may still stand over a page that was locked meanwhile.)
    public func close(_ id: UUID) {
        guard isUnlocked else { return }
        if let there = open[id], there.reader.isOn {
            there.reader.close()
            holdOn(to: there.reader, of: id)
        } else if obstacle == nil, link.terminals.contains(where: { $0.id == id }) { sayClose(id) }
        gone(id)
    }

    /// Without a screen.
    private func sayClose(_ id: UUID) {
        let reader = RemoteTerminalReader()
        reader.take(up: link.bytes.open(.terminal, RemoteTerminalOpening(terminal: id, isKnown: true, size: RemoteTerminalSize(80, 24))))
        reader.close()
        holdOn(to: reader, of: id)
    }

    /// Its stream goes only after that word.
    private func holdOn(to reader: RemoteTerminalReader, of id: UUID) {
        (reader.onBytes, reader.onReset, reader.onSize, reader.onUse, reader.onExit, reader.onLost) = (nil, nil, nil, nil, nil, nil)
        closers.append((id, reader))
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(5))
            reader.leave()
            self?.closers.removeAll { $0.reader === reader }
        }
    }

    fileprivate func ended(_ id: UUID, atOnce: Bool) {
        guard atOnce, !closing.contains(id) else { return gone(id) }
        // Its own words stay: "command not found", a start-up file that ends the shell.
        pending.removeAll { $0.id == id }
        if !kept.contains(where: { $0.id == id }) { kept.append(listed[id] ?? RemoteTerminal(id: id, name: "Terminal", folder: "", chat: scope.chat, project: project)) }
    }

    /// It is over. The next one comes in front.
    fileprivate func gone(_ id: UUID) {
        let place = shown.firstIndex { $0.id == id }
        pending.removeAll { $0.id == id }
        kept.removeAll { $0.id == id }
        listed[id] = nil
        // (That Mac's list says so a moment later.)
        if link.terminals.contains(where: { $0.id == id }) { closing.insert(id) }
        drop(id)
        guard selected == id else { return }
        let rest = shown
        selected = rest.isEmpty ? nil : rest[min(place ?? 0, rest.count - 1)].id
        if rest.isEmpty { emptied() }
    }

    /// The last one is over. Was it because the yes was taken back? That word comes right after, and then the page says so.
    private func emptied() {
        Task { [weak self, second = link.second] in
            try? await Task.sleep(for: .seconds(0.3 * second))
            // (With a yes taken back it began anew already.)
            guard let self, !wantsNew else { return }
            isOver = true
            goIfOver()
        }
    }

    /// Locked or without the line it waits: whoever closed the last one didn't ask for another.
    private func goIfOver() {
        guard isOver, obstacle == nil else { return }
        isOver = false
        if selected == nil { onEmpty?() }
    }

    fileprivate func refused(_ id: UUID, _ why: RemoteBytesProblem) {
        problem = why.text
        gone(id)
    }

    private func drop(_ id: UUID) {
        guard let there = open.removeValue(forKey: id) else { return }
        there.onDrop?()
        if !closers.contains(where: { $0.reader === there.reader }) { there.reader.leave() }
    }
}
