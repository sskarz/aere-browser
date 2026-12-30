//
//  HostCommands.swift
//
//  (Linux host, 2026-12-23) What `aere` does when it is started: the program that stays (`host`), a Mac's line to it (`attach`,
//  which starts it when it isn't there), an agent's tools (`mcp`), and the commands for a person in a terminal.
//

import AereAgentKit
import CAereLinux
import Foundation
#if canImport(Musl)
import Musl
#else
import Glibc
#endif

public nonisolated enum HostSelf {
    /// This very program, for the agents' MCP entry and for starting the one that stays.
    static let program: String = (try? FileManager.default.destinationOfSymbolicLink(atPath: "/proc/self/exe"))
        .map { $0.hasSuffix(" (deleted)") ? String($0.dropLast(10)) : $0 } ?? CommandLine.arguments[0]

    /// Held for the program's life. False: another one has it.
    static func lock() -> Bool {
        guard (try? HostFiles.prepare(HostFiles.root)) != nil else { return false }
        let fd = open(HostFiles.lock.path, O_RDWR | O_CREAT | O_CLOEXEC, 0o600)
        guard fd >= 0 else { return false }
        // One that is just ending has it a moment longer.
        for _ in 0..<30 {
            if flock(fd, LOCK_EX | LOCK_NB) == 0 { return true }
            usleep(100_000)
        }
        return false
    }
}

public nonisolated enum HostCommands {
    static let usage = """
        aere: projects with AI agents on this machine, opened from Aere on your Mac

          aere projects                         lists the projects here
          aere projects add <folder> [name]     makes a project of a folder
          aere projects remove <name>           removes it and its chats; the folder stays
          aere devices                          lists the devices that may open them
          aere devices allow                    lets the Mac that is asking right now in
          aere devices remove <name>            takes that back
          aere agents                           the agents Aere found here
          aere status
          aere stop                             ends Aere here until you start it again
          aere start
        """

    public static func main(_ arguments: [String]) -> Never {
        signal(SIGPIPE, SIG_IGN)
        switch arguments.first {
        case "attach": attach()
        // Only this program itself runs that one.
        case TerminalStart.mode where arguments.count == 2: exit(TerminalStart.run(arguments[1]))
        case "mcp": mcp()
        case "host": host(detaches: arguments.contains("--detach"))
        case "devices" where arguments.count == 2 && arguments[1] == "allow": allow()
        case "start": command(["status"], starts: true)
        case "projects", "devices", "agents", "status", "stop": command(arguments)
        case "version", "--version": say(HostFiles.version); exit(0)
        case nil, "help", "--help", "-h": say(usage); exit(0)
        default: fail(usage, 64)
        }
    }

    // MARK: The one that stays

    private static func host(detaches: Bool) -> Never {
        // Before anything else runs: only the one thread there is goes on after this.
        if detaches, aere_detach() != 0 { exit(1) }
        guard HostSelf.lock() else { exit(detaches ? 0 : 1) }
        if detaches {
            let null = open("/dev/null", O_RDWR), log = open(HostFiles.log.path, O_WRONLY | O_CREAT | O_TRUNC, 0o600)
            dup2(null, 0)
            dup2(null, 1)
            dup2(log, 2)
            for fd in [null, log] where fd > 2 { _ = systemClose(fd) }
        }
        _ = chdir(HostFiles.home.path)
        aere_big_stacks()
        MainActor.assumeIsolated {
            let center = HostCenter()
            center.devices.load()
            center.load()
            let server = HostServer(center: center)
            server.onQuit = {
                // Asked twice while it is on its way out.
                server.onQuit = {}
                Task {
                    await server.close()
                    exit(0)
                }
            }
            guard server.listen() else {
                HostFiles.note("the socket couldn't be made: \(HostFiles.socket)")
                exit(1)
            }
            unlink(HostFiles.stopped.path)
            HostFiles.note("started, version \(HostFiles.version)")
            for number in [SIGTERM, SIGINT, SIGHUP] {
                signal(number, SIG_IGN)
                let source = DispatchSource.makeSignalSource(signal: number, queue: .main)
                source.setEventHandler { MainActor.assumeIsolated { server.onQuit() } }
                source.resume()
                stops.append(source)
            }
        }
        dispatchMain()
    }
    nonisolated(unsafe) private static var stops: [any DispatchSourceSignal] = []

    // MARK: Reaching it

    private final class Reader {
        let fd: Int32
        private var buffer = Data()
        init(_ fd: Int32) { self.fd = fd }
        func line() -> Data? {
            while true {
                if let newline = buffer.firstIndex(of: 10) {
                    let line = Data(buffer[buffer.startIndex..<newline])
                    buffer = Data(buffer[(newline + 1)...])
                    return line
                }
                var chunk = [UInt8](repeating: 0, count: 64 * 1024)
                let count = systemRead(fd, &chunk, chunk.count)
                if count < 0, errno == EINTR { continue }
                guard count > 0, buffer.count < RemoteWire.maxLineBytes else { return nil }
                buffer.append(contentsOf: chunk[0..<count])
            }
        }
        var rest: Data { buffer }
    }

    private static func connect() -> Int32? {
        guard HostFiles.socketFolderIsOurs else { return nil }
        let fd = HostAddress.stream(AF_UNIX)
        guard fd >= 0 else { return nil }
        if HostAddress.unix(HostFiles.socket, { systemConnect(fd, $0, $1) }) == 0 { return fd }
        _ = systemClose(fd)
        return nil
    }

    private static func start() -> Int32? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: HostSelf.program)
        process.arguments = ["host", "--detach"]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return nil }
        process.waitUntilExit()
        for _ in 0..<200 {
            if let fd = connect() { return fd }
            usleep(50_000)
        }
        return nil
    }

    /// Says `hello` and reads the answer. `starts`: also when the program isn't there yet.
    private static func reach(_ hello: HostHello, starts: Bool) -> (Reader, HostAnswer)? {
        guard let fd = connect() ?? (starts ? start() : nil), write(fd, (try? JSONEncoder().encode(hello)) ?? Data()) else { return nil }
        let reader = Reader(fd)
        guard let line = reader.line(), let answer = try? JSONDecoder().decode(HostAnswer.self, from: line) else { return nil }
        return (reader, answer)
    }

    @discardableResult
    private static func write(_ fd: Int32, _ line: Data) -> Bool { pour(fd, line + Data([10])) }
    private static func pour(_ fd: Int32, _ data: Data) -> Bool {
        data.withUnsafeBytes { raw in
            var offset = 0
            while offset < raw.count {
                let count = systemWrite(fd, raw.baseAddress! + offset, raw.count - offset)
                if count < 0, errno == EINTR { continue }
                guard count > 0 else { return false }
                offset += count
            }
            return true
        }
    }

    private static func pass(from: Int32, to: Int32) {
        var chunk = [UInt8](repeating: 0, count: 64 * 1024)
        while true {
            let count = systemRead(from, &chunk, chunk.count)
            if count < 0, errno == EINTR { continue }
            guard count > 0, pour(to, Data(chunk[0..<count])) else { return }
        }
    }

    // MARK: attach and mcp

    /// The Mac's Aere runs this through `ssh`: lines between it and the program that stays, unread.
    private static func attach() -> Never {
        func refuse(_ why: RemoteRefusal) -> Never {
            write(1, RemoteWire.line(RemoteGreeting.refused(why)))
            exit(3)
        }
        makeWay()
        // The person stopped it here: a Mac that tries again by itself doesn't start it.
        let mayStart = !FileManager.default.fileExists(atPath: HostFiles.stopped.path)
        guard let (reader, answer) = reach(HostHello(mode: "attach"), starts: mayStart) else { refuse(.notOpen) }
        guard answer.isOK else { refuse(RemoteRefusal(rawValue: answer.text) ?? .notOpen) }
        let fd = reader.fd
        _ = pour(1, reader.rest)
        Thread.detachNewThread {
            pass(from: fd, to: 1)
            exit(0)
        }
        pass(from: 0, to: fd)
        // The Mac went away. (When the program ended first, the other thread ends this.)
        shutdown(fd, Int32(SHUT_WR))
        sleep(1)
        exit(0)
    }

    /// The program that stays is from before an update: it goes when nothing works, and this one's takes its place.
    private static func makeWay() {
        guard let (_, answer) = reach(HostHello(mode: "command", arguments: ["status"]), starts: false), answer.version != HostFiles.version,
              let (_, said) = reach(HostHello(mode: "command", arguments: ["retire"]), starts: false), said.text == "quitting" else { return }
        for _ in 0..<100 {
            guard let fd = connect() else { return }
            _ = systemClose(fd)
            usleep(50_000)
        }
    }

    private static func mcp() -> Never {
        let token = ProcessInfo.processInfo.environment["AERE_CLIENT_TOKEN"]
        guard let (reader, answer) = reach(HostHello(mode: "mcp", token: token), starts: false), answer.isOK else { fail("This only works in a chat of Aere's.", 3) }
        let fd = reader.fd
        _ = pour(1, reader.rest)
        Thread.detachNewThread {
            pass(from: fd, to: 1)
            exit(0)
        }
        pass(from: 0, to: fd)
        exit(0)
    }

    // MARK: For a person

    private static func command(_ arguments: [String], starts: Bool = false) -> Never {
        var arguments = arguments
        // The program that stays has a folder of its own: "." means the one this was typed in.
        if arguments.starts(with: ["projects", "add"]), arguments.count > 2, !arguments[2].hasPrefix("/"), arguments[2] != "~", !arguments[2].hasPrefix("~/") {
            arguments[2] = FileManager.default.currentDirectoryPath + "/" + arguments[2]
        }
        let isQuestion = !starts && ["status", "stop"].contains(arguments[0])
        guard let (_, answer) = reach(HostHello(mode: "command", arguments: arguments), starts: !isQuestion) else {
            if isQuestion { say(FileManager.default.fileExists(atPath: HostFiles.stopped.path) ? "Aere is stopped here. Start it with: aere start" : "Aere isn't running here. It starts when your Mac connects."); exit(0) }
            fail("Aere couldn't start on this machine. Its log: \(HostFiles.log.path)", 3)
        }
        guard answer.isOK else { fail(answer.text, 1) }
        say(answer.text)
        exit(0)
    }

    private static func allow() -> Never {
        guard isatty(0) == 1 else { fail("aere devices allow asks you a question: run it in a terminal (over SSH: ssh -t).", 2) }
        guard let (_, asked) = reach(HostHello(mode: "command", arguments: ["devices", "asking"]), starts: false) else { fail("No Mac is asking right now. Connect from Aere on your Mac first.", 1) }
        guard asked.isOK, let asking = RemoteWire.read(RemoteDeviceQuestion.self, from: Data(asked.text.utf8)) else { fail(asked.text, 1) }
        say("\(asking.name) wants to open this machine's projects.")
        say("It shows the number \(asking.code) while it waits. Allow it only if yours does.")
        say("It can then read chats, send messages, answer questions from agents and open sites and servers that run here, until you remove it.")
        print("Type yes to allow: ", terminator: "")
        fflush(stdout)
        let isYes = readLine()?.trimmingCharacters(in: .whitespaces).lowercased() == "yes"
        guard let (_, answer) = reach(HostHello(mode: "command", arguments: ["devices", "answer", asking.code, isYes ? "yes" : "no"]), starts: false) else { fail("Aere closed the connection.", 3) }
        guard answer.isOK else { fail(answer.text, 1) }
        say(answer.text)
        exit(isYes ? 0 : 2)
    }

    private static func say(_ text: String) { _ = pour(1, Data((text + "\n").utf8)) }
    private static func fail(_ text: String, _ code: Int32) -> Never {
        _ = pour(2, Data((text + "\n").utf8))
        exit(code)
    }
}
