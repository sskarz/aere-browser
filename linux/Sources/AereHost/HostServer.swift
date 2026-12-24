//
//  HostServer.swift
//
//  (Linux host, 2026-12-23) The program that stays: `aere host`. It listens on a socket in the person's own folder and on no
//  network port. What connects says in its first line what it is: `attach` (a Mac's line, through SSH), `mcp` (an agent's
//  tools, with its chat's key) or `command` (`aere projects …` in a terminal).
//

import AereAgentKit
import CAereLinux
import Foundation
#if canImport(Musl)
import Musl
#else
import Glibc
#endif

/// The first line of a connection, and the answer to it.
nonisolated struct HostHello: Codable, Sendable {
    var mode: String
    var token: String?
    var arguments: [String]?
    var version = HostFiles.version
}
nonisolated struct HostAnswer: Codable, Sendable {
    var isOK = true
    var text = ""
    var version = HostFiles.version
}

@MainActor
public final class HostServer {
    static let maxLine = RemoteWire.maxLineBytes
    static let maxConnections = 200

    let center: HostCenter
    private var listener: (any DispatchSourceRead)?
    private var open: [ObjectIdentifier: Line] = [:]
    /// A newer `aere` was installed: this one ends as soon as no agent works.
    private var isRetiring = false
    public var onQuit: () -> Void = {}

    public init(center: HostCenter) { self.center = center }

    /// False: the socket can't be made.
    public func listen() -> Bool {
        let path = HostFiles.socket
        guard (try? HostFiles.prepare(URL(fileURLWithPath: path).deletingLastPathComponent())) != nil, HostFiles.socketFolderIsOurs else { return false }
        // Only one program is here (`HostSelf.lock`): what is left of an earlier one can go.
        unlink(path)
        let fd = HostAddress.stream(AF_UNIX)
        let old = umask(0o077)
        let bound = HostAddress.unix(path) { bind(fd, $0, $1) }
        umask(old)
        guard fd >= 0, bound == 0, Glibc_listen(fd, 32) == 0 else { return false }
        _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: .main)
        source.setEventHandler { [weak self] in
            while true {
                let one = aere_accept(fd)
                guard one >= 0 else {
                    // No room for another file: it would ask again at once, all the time.
                    if [EMFILE, ENFILE, ENOMEM].contains(errno) { MainActor.assumeIsolated { self?.rest() } }
                    return
                }
                MainActor.assumeIsolated { self?.take(one) }
            }
        }
        source.setCancelHandler { _ = systemClose(fd) }
        source.resume()
        listener = source
        return true
    }

    private func rest() {
        guard let listener else { return }
        HostFiles.note("too many files are open")
        listener.suspend()
        Task {
            try? await Task.sleep(for: .seconds(1))
            listener.resume()
        }
    }

    /// Returns when the last words are out, or after a second.
    public func close() async {
        unlink(HostFiles.socket)
        center.close()
        for _ in 0..<50 where !open.isEmpty { try? await Task.sleep(for: .milliseconds(20)) }
        center.endAgents()
    }

    private func take(_ fd: Int32) {
        var pid: pid_t = 0, uid: uid_t = 0
        guard open.count < Self.maxConnections, aere_peer(fd, &pid, &uid) == 0, uid == getuid() else { _ = systemClose(fd); return }
        let line = Line(HostSocket(fd), pid: pid)
        open[ObjectIdentifier(line)] = line
        line.onLine = { [weak self, weak line] data in if let self, let line { self.hello(data, line) } }
        line.onEnd = { [weak self, weak line] in if let line { self?.open[ObjectIdentifier(line)] = nil } }
        line.start()
    }

    private func hello(_ data: Data, _ line: Line) {
        guard let hello = try? JSONDecoder().decode(HostHello.self, from: data) else { return line.end() }
        let isAgents = HostProcesses.chain(from: line.pid).contains { pid in center.chats.values.contains { $0.processID == pid } }
        switch hello.mode {
        case "attach":
            // An agent here could otherwise open a door to the whole project's chats for itself.
            guard !isAgents else { return line.answer(HostAnswer(isOK: false, text: RemoteRefusal.notForAgents.rawValue)) }
            line.say(HostAnswer())
            let connection = HostConnection(center: center, send: { [weak line] in line?.send($0) }, close: { [weak line] in line?.socket.closeWhenSent() })
            center.opened(connection)
            line.onLine = { [connection] in connection.receive($0) }
            line.onEnd = { [weak self, weak line, connection] in
                connection.closed()
                if let line { self?.open[ObjectIdentifier(line)] = nil }
            }
        case "mcp":
            guard let chat = hello.token.flatMap(center.chat(withToken:)) else { return line.answer(HostAnswer(isOK: false, text: "This chat isn't open any more.")) }
            line.say(HostAnswer())
            let center = center
            line.onLine = { [weak line, weak chat] data in
                Task {
                    guard let chat, let answer = await HostTools.hear(data, from: chat, center: center) else { return }
                    line?.send(answer)
                }
            }
        case "command":
            guard !isAgents else { return line.answer(HostAnswer(isOK: false, text: "Only you can use this, not an agent.")) }
            Task { [weak self, weak line] in
                guard let self else { return }
                let answer = await self.run(hello.arguments ?? [], version: hello.version)
                line?.answer(answer)
            }
        default: line.end()
        }
    }

    // MARK: Commands

    private func run(_ arguments: [String], version: String) async -> HostAnswer {
        func no(_ why: String) -> HostAnswer { HostAnswer(isOK: false, text: why) }
        func done(_ why: HostRefusal?, _ words: String) -> HostAnswer { why.map { no($0.words) } ?? HostAnswer(text: words) }
        switch (arguments.first, arguments.dropFirst().first) {
        case ("projects", nil):
            guard !center.projects.isEmpty else { return HostAnswer(text: "No projects yet. Add one: aere projects add <folder>") }
            return HostAnswer(text: center.projects.map { project in
                let open = center.openThreads(of: project.id).count
                return "\(project.name)  \(HostFiles.short(project.folder))" + (open == 0 ? "" : "  \(open) thread\(open == 1 ? "" : "s")")
            }.joined(separator: "\n"))
        case ("projects", "add"):
            guard arguments.count >= 3 else { return no("usage: aere projects add <folder> [name]") }
            switch center.addProject(folder: arguments[2], name: arguments.count > 3 ? arguments[3...].joined(separator: " ") : nil, agent: nil) {
            case .failure(let why): return no(why.words)
            case .success(let project): return HostAnswer(text: "Added \(project.name) (\(HostFiles.short(project.folder))). It shows in Aere on your Mac.")
            }
        case ("projects", "remove"):
            guard arguments.count == 3, let project = center.projects.first(where: { $0.name.lowercased() == arguments[2].lowercased() }) else { return no("usage: aere projects remove <name>") }
            return done(await center.remove(project.id), "Removed \(project.name) with its chats. Its folder is as it was.")
        case ("devices", nil):
            guard !center.devices.list.isEmpty else { return HostAnswer(text: "No device may open this machine's projects yet.") }
            return HostAnswer(text: center.devices.list.map { "\($0.name)  \($0.id.prefix(8))" }.joined(separator: "\n"))
        case ("devices", "asking"):
            guard let asking = center.devices.asking else { return no("No Mac is asking right now. Connect from Aere on your Mac first.") }
            return HostAnswer(text: String(decoding: RemoteWire.line(RemoteDeviceQuestion(name: asking.name, code: asking.code)), as: UTF8.self))
        case ("devices", "answer"):
            guard arguments.count == 4 else { return no("") }
            return done(center.devices.answer(allow: arguments[3] == "yes", code: arguments[2]), arguments[3] == "yes" ? "Allowed. Take it back with: aere devices remove <name>" : "Not allowed.")
        case ("devices", "add"):
            guard arguments.count == 4 else { return no("usage: aere devices add <key> <name>") }
            return done(center.devices.add(arguments[2], name: arguments[3]), "Added \(RemoteNames.cleaned(arguments[3])).")
        case ("devices", "remove"):
            guard arguments.count >= 3 else { return no("usage: aere devices remove <name>") }
            return done(center.devices.remove(arguments[2...].joined(separator: " "), center: center), "Removed. It has to ask again.")
        case ("agents", _):
            await center.lookForAgents()
            guard !center.agents.ready.isEmpty else { return HostAnswer(text: "No agent is installed here.") }
            return HostAnswer(text: center.agents.ready.map(\.kind.name).joined(separator: "\n"))
        case ("status", _):
            let working = center.chats.values.filter(\.isBusy).count
            return HostAnswer(text: "Aere is running (version \(HostFiles.version)). \(working) agent\(working == 1 ? "" : "s") at work, \(center.connections.filter { $0.device != nil }.count) device(s) connected.")
        case ("stop", _):
            guard !center.isWorking || arguments.contains("--now") else { return no("An agent is working. Stop it from your Mac first, or use: aere stop --now") }
            HostFiles.write(Data(), to: HostFiles.stopped)
            quit()
            return HostAnswer(text: "Stopped. Your Mac can't open this machine's projects until you start it again: aere start")
        case ("retire", _):
            // Said by a newer `aere`. An agent that works is left to finish.
            guard center.isWorking else { quit(); return HostAnswer(text: "quitting") }
            isRetiring = true
            Task {
                while center.isWorking { try? await Task.sleep(for: .seconds(5)) }
                quit()
            }
            return HostAnswer(text: "later")
        default: return no("Unknown command.")
        }
    }

    private func quit() {
        Task {
            // The answer goes out first.
            try? await Task.sleep(for: .milliseconds(200))
            onQuit()
        }
    }
}

/// A connection that speaks in lines.
@MainActor
private final class Line {
    let socket: HostSocket
    let pid: pid_t
    var onLine: ((Data) -> Void)?
    var onEnd: (() -> Void)?
    private var buffer = Data()

    init(_ socket: HostSocket, pid: pid_t) {
        self.socket = socket
        self.pid = pid
    }

    func start() {
        socket.onBytes = { [weak self] in self?.hear($0) }
        socket.onEnd = { [weak self] in self?.end() }
        // Every way it can end comes by here: the other side's, `closeWhenSent`, a socket that broke.
        socket.onClose = { [weak self] in
            let done = self?.onEnd
            self?.onLine = nil
            self?.onEnd = nil
            done?()
        }
        socket.resume()
    }

    private func hear(_ data: Data) {
        var rest = data[...]
        while let newline = rest.firstIndex(of: 10) {
            buffer.append(rest[rest.startIndex..<newline])
            rest = rest[(newline + 1)...]
            let line = buffer
            buffer = Data()
            if !line.isEmpty { onLine?(line) }
        }
        buffer.append(rest)
        if buffer.count > HostServer.maxLine { end() }
    }

    func send(_ line: Data) { socket.send(line + Data([10])) }
    func say(_ answer: HostAnswer) { send((try? JSONEncoder().encode(answer)) ?? Data()) }
    /// The last word on this connection.
    func answer(_ answer: HostAnswer) {
        say(answer)
        onLine = nil
        socket.closeWhenSent()
    }
    func end() { socket.close() }
}

nonisolated private func Glibc_listen(_ fd: Int32, _ backlog: Int32) -> Int32 { listen(fd, backlog) }

nonisolated enum HostProcesses {
    /// The program and what started it, up to the first.
    static func chain(from pid: pid_t) -> [pid_t] {
        var chain: [pid_t] = []
        var next = pid
        while next > 1, chain.count < 64, !chain.contains(next) {
            chain.append(next)
            // "123 (a name (with) brackets) S 77 …"
            guard let text = try? String(contentsOfFile: "/proc/\(next)/stat", encoding: .utf8), let close = text.lastIndex(of: ")"),
                  let parent = text[text.index(after: close)...].split(separator: " ").dropFirst().first.flatMap({ pid_t($0) }) else { break }
            next = parent
        }
        return chain
    }
}
