//
//  TerminalRoom.swift
//  AereAgentKit
//
//  (Screen and terminal, 2026-12-29) All terminals of this Mac, whoever opened them: the person at it, or one of their devices.
//  Each is one shell (`TerminalShell`), the last of what it wrote, and whoever looks at it. They are the person's own, as
//  Terminal's windows are: they go on when nobody looks, and end when they are closed, when their shell ends or when Aere quits.
//
//  Agents get none of this: no tool names it, and nothing on the agents' socket leads here.
//

import Foundation

@MainActor
public final class TerminalRoom {
    public struct Place {
        public var folder: String
        /// As people read it, "~/code/app".
        public var name: String
        public init(folder: String, name: String) {
            self.folder = folder
            self.name = name
        }
    }

    /// Terminals there can be together.
    public static let most = 24

    /// What a shell is started with here. Nil: this Mac can't.
    private let launch: (_ folder: String, _ size: RemoteTerminalSize) -> TerminalShell.Launch?
    /// The name of a program, by its process group.
    private let nameOf: (pid_t) -> String?
    /// The list changed.
    public var onChange: (() -> Void)?

    @MainActor
    private final class Session {
        let shell: TerminalShell
        var terminal: RemoteTerminal
        /// Nil: the person at this Mac.
        let owner: String?
        var log = RemoteTerminalLog()
        var size: RemoteTerminalSize
        var viewers: [RemoteTerminalViewer] = []
        /// The one it is used from: the last that opened it or said its size.
        weak var user: RemoteTerminalViewer?
        /// Its shell ended with this, and some haven't got all it wrote yet.
        var end: (code: Int32?, Void)?
        var looksAgain = false
        init(_ shell: TerminalShell, _ terminal: RemoteTerminal, owner: String?, size: RemoteTerminalSize) {
            self.shell = shell
            self.terminal = terminal
            self.owner = owner
            self.size = size
        }
    }
    private var sessions: [UUID: Session] = [:]
    /// Those that ended a moment ago: a device that asks for one again is told so, and isn't given a new one.
    private var gone: [UUID] = []

    public init(nameOf: @escaping (pid_t) -> String?, launch: @escaping (_ folder: String, _ size: RemoteTerminalSize) -> TerminalShell.Launch?) {
        self.nameOf = nameOf
        self.launch = launch
    }

    /// The oldest first, so that none moves under a finger. One that was closed isn't one any more, however long its shell takes to end.
    public var terminals: [RemoteTerminal] { sessions.values.filter { $0.end == nil && !$0.shell.isClosed }.map(\.terminal).sorted { ($0.began, $0.id.uuidString) < ($1.began, $1.id.uuidString) } }

    /// Somebody wants to look at one, or at a new one. `owner`: the device. `place`: where a new one starts.
    public func open(_ opening: RemoteTerminalOpening, on end: RemoteBytesEnd, owner: String?, place: () -> Place?) -> RemoteBytesProblem? {
        let session: Session
        if let known = sessions[opening.terminal] {
            session = known
        } else {
            guard !opening.isKnown, !gone.contains(opening.terminal) else { return .nothingThere }
            guard sessions.count < Self.most else { return .tooMany }
            guard let place = place(), let launch = launch(place.folder, opening.size.bounded), let shell = TerminalShell(launch) else { return .refused }
            let name = (launch.shell as NSString).lastPathComponent
            session = Session(shell, RemoteTerminal(id: opening.terminal, name: name, folder: place.name, chat: opening.chat, project: opening.project), owner: owner, size: opening.size.bounded)
            sessions[opening.terminal] = session
            follow(session)
            onChange?()
        }
        look(at: session, opening, on: end)
        return nil
    }

    private func look(at session: Session, _ opening: RemoteTerminalOpening, on end: RemoteBytesEnd) {
        let viewer = RemoteTerminalViewer(end, log: session.log, have: opening.have)
        session.viewers.append(viewer)
        end.onBytes = { [weak session] data, through in
            guard let session else { return through() }
            session.shell.type(data, through: through)
        }
        end.onWord = { [weak self, weak session] text in
            guard let self, let session, let word = RemoteWire.read(RemoteTerminalWord.self, from: Data(text.utf8)) else { return }
            switch word {
            case .size(let size): resize(session, to: size.bounded, by: viewer)
            case .close: close(session.terminal.id)
            case .from, .ended, .inUse: break
            }
        }
        end.onRoom = { [weak self, weak session] in
            guard let self, let session else { return }
            send(session, to: viewer)
        }
        end.onFinish = { [weak viewer] in viewer?.end.finish() }
        end.onEnd = { [weak self, weak session] _ in
            guard let self, let session else { return }
            session.viewers.removeAll { $0 === viewer }
            if session.user === viewer, let next = session.viewers.last { use(session, by: next) }
        }
        let isCut = opening.have.map { $0 < session.log.start } ?? (session.log.start > 0)
        resize(session, to: opening.size.bounded, by: viewer)
        if isCut { redraw(session) }
        send(session, to: viewer)
    }

    /// The size is that of whoever used it last; the others draw it as it is.
    private func resize(_ session: Session, to size: RemoteTerminalSize, by viewer: RemoteTerminalViewer) {
        use(session, by: viewer)
        guard size != session.size else { return }
        session.size = size
        session.shell.resize(size)
        for other in session.viewers where other !== viewer { other.end.say(RemoteTerminalWord.size(size)) }
    }

    private func use(_ session: Session, by viewer: RemoteTerminalViewer) {
        guard session.user !== viewer else { return }
        session.user?.end.say(RemoteTerminalWord.inUse(false))
        // (A new one takes itself for that from the start.)
        if session.user != nil || session.viewers.count > 1 { viewer.end.say(RemoteTerminalWord.inUse(true)) }
        session.user = viewer
    }

    /// A program that fills the whole screen draws it again when its window changes: whoever missed how it was drawn sees it then.
    private func redraw(_ session: Session) {
        let size = session.size
        session.shell.resize(RemoteTerminalSize(size.columns, size.rows + 1))
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { MainActor.assumeIsolated { session.shell.resize(session.size) } }
    }

    private func follow(_ session: Session) {
        let id = session.terminal.id
        session.shell.onOutput = { [weak self, weak session] data in
            guard let self, let session else { return }
            session.log.append(data)
            for viewer in session.viewers { send(session, to: viewer) }
            lookAtName(session)
        }
        session.shell.onExit = { [weak self, weak session] code in
            guard let self, let session else { return }
            session.end = (code, ())
            gone.append(id)
            if gone.count > 100 { gone.removeFirst() }
            onChange?()
            if session.viewers.isEmpty { sessions[id] = nil }
            for viewer in session.viewers { send(session, to: viewer) }
            // Whoever is too slow for the last of it doesn't keep it here.
            DispatchQueue.main.asyncAfter(deadline: .now() + 30) { MainActor.assumeIsolated {
                session.viewers.forEach { $0.end.end(.nothingThere) }
                session.viewers = []
                if self.sessions[id] === session { self.sessions[id] = nil }
            } }
        }
    }

    private func send(_ session: Session, to viewer: RemoteTerminalViewer) {
        viewer.send(from: session.log)
        guard let end = session.end, viewer.isDone(session.log), session.viewers.contains(where: { $0 === viewer }) else { return }
        session.viewers.removeAll { $0 === viewer }
        viewer.end.say(RemoteTerminalWord.ended(code: end.code))
        viewer.end.finish()
        if session.viewers.isEmpty { sessions[session.terminal.id] = nil }
    }

    /// Which program is in front changes when something is typed, and that shows in what is written: looked at then, once a second at most.
    private func lookAtName(_ session: Session) {
        guard !session.looksAgain else { return }
        session.looksAgain = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { MainActor.assumeIsolated { [weak self, weak session] in
            guard let self, let session else { return }
            session.looksAgain = false
            guard session.end == nil, let front = session.shell.front else { return }
            // Of a pipeline whose first program is done the rest still runs, and nobody can say its name.
            let isBusy = front != session.shell.process, name = nameOf(front) ?? session.terminal.name
            guard name != session.terminal.name || isBusy != session.terminal.isBusy else { return }
            session.terminal.name = name
            session.terminal.isBusy = isBusy
            onChange?()
        } }
    }

    // MARK: The end

    /// The person closed it: what runs in it ends.
    public func close(_ id: UUID) { close { $0.terminal.id == id } }

    private func close(_ which: (Session) -> Bool) {
        let those = sessions.values.filter { !$0.shell.isClosed && which($0) }
        those.forEach { $0.shell.close() }
        if !those.isEmpty { onChange?() }
    }

    /// The device was removed: what it opened ends.
    public func closeAll(of owner: String) { close { $0.owner == owner } }

    /// These chats were deleted, or this project with all it had.
    public func closeAll(in chats: Set<UUID>, project: UUID? = nil) {
        close { $0.terminal.chat.map(chats.contains) == true || project != nil && $0.terminal.project == project }
    }

    /// The chat goes on under another key.
    public func move(from old: UUID, to new: UUID) {
        let moved = sessions.values.filter { $0.terminal.chat == old }
        moved.forEach { $0.terminal.chat = new }
        if !moved.isEmpty { onChange?() }
    }

    /// No device may come in any more.
    public func closeAllOfDevices() { close { $0.owner != nil } }

    /// Aere quits.
    public func closeAll() { close { _ in true } }
}
