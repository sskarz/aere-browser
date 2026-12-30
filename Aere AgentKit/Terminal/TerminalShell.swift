//
//  TerminalShell.swift
//  AereAgentKit
//
//  (Screen and terminal, 2026-12-29) One shell of the person's in a terminal of its own, as Terminal starts it: a login shell with
//  their own set-up and none of Aere's environment. Aere can't start it in its terminal directly (that takes a step between two system calls that a
//  program with threads mustn't take), so its helper does the last two steps: `aere own-terminal <shell>` (`TerminalStart`).
//
//  It is read only as fast as somebody takes what it writes. What it writes is never logged.
//

#if canImport(Darwin)
import Darwin
#elseif canImport(Musl)
import Musl
#else
import Glibc
#endif
#if os(Linux)
import CAereLinux
#endif
import Dispatch
import Foundation

/// The helper's part.
nonisolated public enum TerminalStart {
    public static let mode = "own-terminal"

    /// Takes the terminal this process was started on for its own and becomes the shell. Returns only when that didn't work.
    public static func run(_ shell: String) -> Int32 {
        // It leads a session of its own already (`TerminalShell`), which has no terminal yet.
        guard ioctl(STDIN_FILENO, UInt(TIOCSCTTY), 0) == 0 else { return 71 }
        // "-zsh": that is how a shell knows that it is to read the person's log-in set-up.
        var arguments = [strdup("-" + (shell as NSString).lastPathComponent), nil]
        // What this process ignores, the shell and all it starts would too.
        signal(SIGPIPE, SIG_DFL)
        execv(shell, &arguments)
        return 72
    }
}

@MainActor
public final class TerminalShell {
    public struct Launch: Sendable {
        /// `aere`.
        public var helper: String
        public var shell: String
        public var folder: String
        public var environment: [String: String]
        public var size: RemoteTerminalSize
        public init(helper: String, shell: String, folder: String, environment: [String: String], size: RemoteTerminalSize) {
            self.helper = helper
            self.shell = shell
            self.folder = folder
            self.environment = environment
            self.size = size
        }
    }

    public var onOutput: ((Data) -> Void)?
    /// Once, after all it wrote. Nil: a signal ended it.
    public var onExit: ((Int32?) -> Void)?

    private let master: Int32
    public let process: pid_t
    private let queue = DispatchQueue(label: "aere.terminal", qos: .userInteractive)
    private var reads: (any DispatchSourceRead)?
    private var writes: (any DispatchSourceWrite)?
    /// Closed only when no source has it any more.
    private let users = DispatchGroup()
    /// The source sleeps while what it read is passed on, and for good once nothing more comes.
    private var isReadAsleep = false, hasReadAll = false
    private var typed: [(rest: Data, through: () -> Void)] = []
    private var isOver = false
    /// Nothing goes in or out any more. What ran in it may take a moment to end.
    public private(set) var isClosed = false
    private var code: Int32?

    /// Nil: it can't be started.
    public init?(_ launch: Launch) {
        let size = launch.size.bounded
        guard FileManager.default.isExecutableFile(atPath: launch.shell) else { return nil }
        // The programs' end is held open here until the shell has it: a terminal nobody has open says it is over.
        guard let (master, own) = Self.terminal() else { return nil }
        Self.set(size, on: master)
        let child = Self.spawn(launch, on: own)
        _ = Self.closeFile(own)
        guard child > 0 else {
            _ = Self.closeFile(master)
            return nil
        }
        _ = fcntl(master, F_SETFL, fcntl(master, F_GETFL) | O_NONBLOCK)
        self.master = master
        process = child
        let reads = DispatchSource.makeReadSource(fileDescriptor: master, queue: queue)
        self.reads = reads
        users.enter()
        reads.setCancelHandler { [users] in users.leave() }
        // It holds itself until it is cancelled, which `close` does.
        reads.setEventHandler { [weak self] in
            // One piece at a time: the next only when the main thread has passed this one on.
            reads.suspend()
            let data = Self.read(master)
            DispatchQueue.main.async {
                MainActor.assumeIsolated { if let self { self.wasRead(data, by: reads) } else { reads.resume() } }
            }
        }
        reads.resume()
        waitForEnd()
    }

    private nonisolated static func terminal() -> (master: Int32, own: Int32)? {
        #if canImport(Darwin)
        let master = posix_openpt(O_RDWR | O_NOCTTY)
        guard master >= 0 else { return nil }
        _ = fcntl(master, F_SETFD, FD_CLOEXEC)
        guard grantpt(master) == 0, unlockpt(master) == 0, let name = ptsname(master).map({ String(cString: $0) }) else {
            _ = closeFile(master)
            return nil
        }
        let own = Darwin.open(name, O_RDWR | O_NOCTTY | O_CLOEXEC)
        guard own >= 0 else {
            _ = closeFile(master)
            return nil
        }
        return (master, own)
        #else
        var ends: [Int32] = [0, 0]
        return aere_terminal(&ends) == 0 ? (ends[0], ends[1]) : nil
        #endif
    }

    /// In a session of its own, with nothing open but `terminal`.
    private nonisolated static func spawn(_ launch: Launch, on terminal: Int32) -> pid_t {
        // A folder that is gone meanwhile would keep it from starting.
        var isFolder: ObjCBool = false
        let folder = FileManager.default.fileExists(atPath: launch.folder, isDirectory: &isFolder) && isFolder.boolValue ? launch.folder : NSHomeDirectory()
        let words: [String] = [launch.helper, TerminalStart.mode, launch.shell], settings: [String] = launch.environment.map { "\($0.key)=\($0.value)" }
        let arguments = words.map { strdup($0) } + [nil], environment = settings.map { strdup($0) } + [nil]
        defer { (arguments + environment).forEach { free($0) } }
        #if canImport(Darwin)
        var actions: posix_spawn_file_actions_t?
        var attributes: posix_spawnattr_t?
        posix_spawn_file_actions_init(&actions)
        posix_spawnattr_init(&attributes)
        defer {
            posix_spawn_file_actions_destroy(&actions)
            posix_spawnattr_destroy(&attributes)
        }
        for number in Int32(0)...2 { posix_spawn_file_actions_adddup2(&actions, terminal, number) }
        posix_spawn_file_actions_addchdir(&actions, folder)
        // As for the agents (AgentChatProcess.swift), and with every signal as programs expect it: what Aere ignores, they would too.
        posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETSID | POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK))
        var none = sigset_t(), all = sigset_t()
        sigemptyset(&none)
        sigfillset(&all)
        posix_spawnattr_setsigmask(&attributes, &none)
        posix_spawnattr_setsigdefault(&attributes, &all)
        var child: pid_t = 0
        return posix_spawn(&child, launch.helper, &actions, &attributes, arguments, environment) == 0 ? child : -1
        #else
        return aere_spawn_on(terminal, launch.helper, arguments, environment, folder)
        #endif
    }

    private nonisolated static func set(_ size: RemoteTerminalSize, on master: Int32) {
        var window = winsize(ws_row: UInt16(size.rows), ws_col: UInt16(size.columns), ws_xpixel: 0, ws_ypixel: 0)
        _ = ioctl(master, UInt(TIOCSWINSZ), &window)
    }

    public func resize(_ size: RemoteTerminalSize) {
        guard !isClosed else { return }
        Self.set(size.bounded, on: master)
    }

    /// The process group in front: the shell's own, or what it runs.
    public var front: pid_t? {
        guard !isClosed else { return nil }
        let group = tcgetpgrp(master)
        return group > 0 ? group : nil
    }

    // MARK: What it writes

    /// Nil: nothing more will come. Empty: nothing now.
    private nonisolated static func read(_ master: Int32) -> Data? {
        var chunk = Data(count: 32 * 1_024)
        let count = chunk.withUnsafeMutableBytes { bytes in
            #if canImport(Darwin)
            Darwin.read(master, bytes.baseAddress, bytes.count)
            #elseif canImport(Musl)
            Musl.read(master, bytes.baseAddress, bytes.count)
            #else
            Glibc.read(master, bytes.baseAddress, bytes.count)
            #endif
        }
        if count > 0 { return chunk.prefix(count) }
        return count < 0 && [EAGAIN, EINTR].contains(errno) ? Data() : nil
    }

    private func wasRead(_ data: Data?, by source: any DispatchSourceRead) {
        guard !isClosed else { return source.resume() }
        isReadAsleep = true
        if let data, !data.isEmpty { onOutput?(data) }
        // Whoever heard that may have closed it, and then it isn't asleep any more.
        guard !isClosed else { return }
        guard data != nil else {
            // Nobody has it open any more: awake it would fire for ever.
            hasReadAll = true
            return finishIfDone()
        }
        isReadAsleep = false
        source.resume()
    }

    // MARK: What is typed

    /// `through`: once it is in the terminal. A program that doesn't read leaves it waiting.
    public func type(_ data: Data, through: @escaping () -> Void = {}) {
        guard !isClosed, !data.isEmpty else { return through() }
        typed.append((data, through))
        if writes == nil { write() }
    }

    private func write() {
        while !isClosed, let next = typed.first {
            let count = next.rest.withUnsafeBytes { bytes in
                #if canImport(Darwin)
                Darwin.write(master, bytes.baseAddress, bytes.count)
                #elseif canImport(Musl)
                Musl.write(master, bytes.baseAddress, bytes.count)
                #else
                Glibc.write(master, bytes.baseAddress, bytes.count)
                #endif
            }
            if count < 0, errno == EINTR { continue }
            if count < 0, errno == EAGAIN { return waitForRoom() }
            if count <= 0 || count >= next.rest.count {
                typed.removeFirst()
                next.through()
            } else {
                typed[0].rest = Data(next.rest.dropFirst(count))
            }
        }
        writes?.cancel()
        writes = nil
    }

    private func waitForRoom() {
        guard writes == nil, !isClosed else { return }
        let source = DispatchSource.makeWriteSource(fileDescriptor: master, queue: .main)
        writes = source
        users.enter()
        source.setCancelHandler { [users] in users.leave() }
        source.setEventHandler { [weak self] in MainActor.assumeIsolated { self?.write() } }
        source.resume()
    }

    // MARK: Its end

    private func waitForEnd() {
        let child = process
        // A thread that sleeps until then: Dispatch has no such source on Linux.
        let thread = Thread { [weak self] in
            var status: Int32 = 0
            while waitpid(child, &status, 0) < 0, errno == EINTR {}
            let code: Int32? = status & 0x7F == 0 ? (status >> 8) & 0xFF : nil
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.hasEnded(code) } }
        }
        thread.stackSize = 128 * 1_024
        thread.start()
    }

    private func hasEnded(_ code: Int32?) {
        isOver = true
        self.code = code
        guard !isClosed else { return finish() }
        finishIfDone()
        // What it left running may hold the terminal open for ever.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { MainActor.assumeIsolated { self.finish() } }
    }

    private func finishIfDone() { if isOver, hasReadAll { finish() } }

    private func finish() {
        guard let told = onExit else { return close() }
        onExit = nil
        onOutput = nil
        close()
        told(code)
    }

    /// Ends the shell and what runs in it, as closing a window of Terminal does.
    public func close() {
        guard !isClosed else { return }
        let front = front
        isClosed = true
        let master = master
        reads?.cancel()
        // Asleep it wouldn't hear that.
        if isReadAsleep { reads?.resume() }
        writes?.cancel()
        reads = nil
        writes = nil
        users.notify(queue: .main) { _ = Self.closeFile(master) }
        let waiting = typed
        typed = []
        waiting.forEach { $0.through() }
        guard !isOver else { return }
        let process = process
        for group in Set([process, front ?? process]) {
            killpg(group, SIGHUP)
            killpg(group, SIGCONT)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { MainActor.assumeIsolated { if !self.isOver { killpg(process, SIGKILL) } } }
    }

    private nonisolated static func closeFile(_ file: Int32) -> Int32 {
        #if canImport(Darwin)
        Darwin.close(file)
        #elseif canImport(Musl)
        Musl.close(file)
        #else
        Glibc.close(file)
        #endif
    }
}
