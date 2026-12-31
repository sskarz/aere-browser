//
//  AgentChatProcess.swift
//  AereAgentKit
//
//  (M18 Phase 5, acp-client) The child process behind one chat and its line-JSON pipe.
//
//  - started with `posix_spawn` in its OWN process group (so `close()` can end the program and anything it started,
//    e.g. the `aere mcp` helper) with the launch's whole environment and working directory;
//  - stdout is split into lines (8 MiB cap per line: a longer line is skipped to its newline and reported as
//    `.oversize`), stderr is kept in a capped ring (the last 16 KiB) for "not signed in" detection and error lines; it
//    is never logged;
//  - `close()` = SIGTERM to the group, SIGKILL after 2 s; idempotent, returns once the program has exited; whatever is
//    left in the group after the program itself exited is killed too;
//  - `.exited` is delivered once (status, or nil when a signal ended it) and the stream finishes;
//  - a process that is deallocated while running is killed (SIGKILL to its group).
//

#if canImport(Darwin)
import Darwin
import os
#elseif canImport(Musl)
import CAereLinux
import Musl
#else
import CAereLinux
import Glibc
#endif
import Foundation

/// Thread-safe atomic admission gate shared between cancellation (e.g. explicit sign-out) and synchronous
/// process spawn (`posix_spawn`). Whichever acquires the lock first decides whether the process may start.
/// The lock is never held across async waits.
nonisolated public final class AgentLaunchGate: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false
    private var spawned = false
    private var onCancelAfterSpawn: (@Sendable () -> Void)?

    public init() {}

    public var isOpen: Bool { lock.withLock { !cancelled } }

    /// Cancels the gate atomically. If a spawn already won the lock, invokes its teardown hook outside the lock.
    public func cancel() {
        let teardown: (@Sendable () -> Void)? = lock.withLock {
            cancelled = true
            let hook = spawned ? onCancelAfterSpawn : nil
            onCancelAfterSpawn = nil
            return hook
        }
        teardown?()
    }

    /// Atomically checks `!cancelled` and runs the synchronous `spawn` closure while holding the gate lock.
    /// Returns `nil` without invoking `spawn` if `cancel()` won the race first.
    @discardableResult
    public func performSpawn<T>(_ spawn: () throws -> T, onCancel: (@Sendable () -> Void)? = nil) throws -> T? {
        try lock.withLock {
            guard !cancelled else { return nil }
            let value = try spawn()
            spawned = true
            onCancelAfterSpawn = onCancel
            return value
        }
    }
}

/// What the process produced, in order.
nonisolated public enum AgentChatProcessItem: Sendable, Equatable {
    case line(Data)
    /// A line longer than `AgentChatProcess.maxLineBytes` was dropped.
    case oversize
    case exited(Int32?)
}

nonisolated public final class AgentChatProcess: @unchecked Sendable {
    public static let maxLineBytes = 8 * 1024 * 1024
    public static let stderrRingBytes = 16 * 1024
    public static let terminateGraceSeconds = 2.0
    /// How long a program that closed its stdout may stay alive (#1714).
    public static let silentGraceSeconds = 1.0

    public let items: AsyncStream<AgentChatProcessItem>
    private let continuation: AsyncStream<AgentChatProcessItem>.Continuation
    private let queue = DispatchQueue(label: "aere.agent-chat-process")
    private let lock = NSLock()

    private var pid: pid_t = 0
    private var stdinFD: Int32 = -1
    private var stdoutSource: DispatchSourceRead?
    private var stderrSource: DispatchSourceRead?
    #if canImport(Darwin)
    private var exitSource: DispatchSourceProcess?
    #endif
    private var started = false
    private var finished = false
    private var closing = false
    private var buffer = Data()
    private var skippingOversize = false
    /// (#1714) Set on `queue` when the program closed its end of a pipe: the descriptor is closed by the cancelled
    /// source, so nothing reads it again (a closed number can be reused by another file).
    private var stdoutClosed = false
    private var stderrClosed = false
    private var stderrRing = Data()
    private var exitWaiters: [CheckedContinuation<Void, Never>] = []

    public init() {
        var captured: AsyncStream<AgentChatProcessItem>.Continuation!
        items = AsyncStream(bufferingPolicy: .unbounded) { captured = $0 }
        continuation = captured
    }

    deinit {
        if started, !finished, pid > 0 {
            // Released without close(): the program and its group go at once, and nobody else would reap it.
            let child = pid
            killpg(child, SIGKILL)
            // (Review) Not left in the quit list: by quit time its id may belong to another program's group.
            Self.liveGroups.withLock { _ = $0.remove(child) }
            DispatchQueue.global(qos: .utility).async {
                var status: Int32 = 0
                waitpid(child, &status, 0)
            }
        }
        stdoutSource?.cancel()
        stderrSource?.cancel()
        #if canImport(Darwin)
        exitSource?.cancel()
        #endif
        continuation.finish()
    }

    /// The child's pid (0 before `start`).
    public var processIdentifier: pid_t { lock.withLock { pid } }
    public var hasExited: Bool { lock.withLock { finished } }

    /// The last bytes the program wrote to stderr (≤ 16 KiB), lossy UTF-8. Never log it.
    public var stderrTail: String { lock.withLock { String(decoding: stderrRing, as: UTF8.self) } }

    // MARK: Start

    public func start(_ launch: AgentChatLaunch, gate: AgentLaunchGate? = nil) throws {
        guard lock.withLock({ if started { return false } else { started = true; return true } }) else {
            throw AgentChatError.launchFailed("The agent was already started.")
        }
        guard FileManager.default.isExecutableFile(atPath: launch.executable.path) else {
            throw AgentChatError.launchFailed("\(launch.executable.lastPathComponent) can't be started.")
        }
        var inPipe: [Int32] = [0, 0], outPipe: [Int32] = [0, 0], errPipe: [Int32] = [0, 0]
        guard Self.makePipe(&inPipe), Self.makePipe(&outPipe), Self.makePipe(&errPipe) else {
            throw AgentChatError.launchFailed("No pipes.")
        }
        #if canImport(Darwin)
        var actions: posix_spawn_file_actions_t?
        var attributes: posix_spawnattr_t?
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        posix_spawn_file_actions_adddup2(&actions, inPipe[0], 0)
        posix_spawn_file_actions_adddup2(&actions, outPipe[1], 1)
        posix_spawn_file_actions_adddup2(&actions, errPipe[1], 2)
        for fd in [inPipe[0], inPipe[1], outPipe[0], outPipe[1], errPipe[0], errPipe[1]] {
            posix_spawn_file_actions_addclose(&actions, fd)
        }
        if let directory = launch.workingDirectory {
            posix_spawn_file_actions_addchdir(&actions, directory.path)
        }
        posix_spawnattr_init(&attributes)
        defer { posix_spawnattr_destroy(&attributes) }
        // (Security audit 2026-12-12, BR-1) `POSIX_SPAWN_CLOEXEC_DEFAULT`: the child gets ONLY the three pipes dup'ed above
        // (as `Process` does). Without it every descriptor Aere holds that isn't close-on-exec was
        // inherited by the agent and everything it starts: the bridge's listening socket (a child could `accept` helper
        // connections and read their hellos, pane keys included), live helper connections and other chats' pipes.
        // `POSIX_SPAWN_SETSIGDEF` for SIGPIPE: Aere ignores SIGPIPE (native messaging), which a child would inherit.
        posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK))
        // (2026-12-30) A Dispatch thread's blocked signals would go along, SIGTERM and SIGINT among them: a command that an agent
        // cancelled went on.
        var blocked = sigset_t()
        sigemptyset(&blocked)
        posix_spawnattr_setsigmask(&attributes, &blocked)
        posix_spawnattr_setpgroup(&attributes, 0)
        var defaultSignals = sigset_t()
        sigemptyset(&defaultSignals)
        sigaddset(&defaultSignals, SIGPIPE)
        posix_spawnattr_setsigdefault(&attributes, &defaultSignals)
        #endif

        let argv = ([launch.executable.path] + launch.arguments).map { strdup($0) } + [nil]
        let envp = launch.environment.map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer {
            argv.forEach { free($0) }
            envp.forEach { free($0) }
        }
        // Set non-blocking / CLOEXEC / NOSIGPIPE before spawn so a racing `gate.cancel()` can safely close stdinFD right after spawn.
        #if canImport(Darwin)
        _ = fcntl(inPipe[1], F_SETNOSIGPIPE, 1)
        #endif
        _ = fcntl(outPipe[0], F_SETFL, fcntl(outPipe[0], F_GETFL) | O_NONBLOCK)
        _ = fcntl(errPipe[0], F_SETFL, fcntl(errPipe[0], F_GETFL) | O_NONBLOCK)
        _ = fcntl(inPipe[1], F_SETFD, FD_CLOEXEC)
        _ = fcntl(outPipe[0], F_SETFD, FD_CLOEXEC)
        _ = fcntl(errPipe[0], F_SETFD, FD_CLOEXEC)
        let spawnNow: () -> (pid: pid_t, status: Int32) = {
            var child: pid_t = 0
            #if canImport(Darwin)
            let status = posix_spawn(&child, launch.executable.path, &actions, &attributes, argv, envp)
            #else
            // (Linux) The same there, by hand: `posix_spawn` has no such flag, and a Dispatch thread's blocked signals would go along.
            var status: Int32 = 0
            child = aere_spawn(launch.executable.path, argv, envp, launch.workingDirectory?.path, [inPipe[0], outPipe[1], errPipe[1]], &status)
            #endif
            if status == 0 {
                // Record pid/stdinFD before releasing `gate`'s lock so a racing `gate.cancel()` can terminate this child immediately.
                self.lock.withLock {
                    self.pid = child
                    self.stdinFD = inPipe[1]
                }
                Self.liveGroups.withLock { _ = $0.insert(child) }
            }
            return (child, status)
        }
        let spawned: (pid: pid_t, status: Int32)?
        if let gate {
            spawned = try gate.performSpawn(spawnNow, onCancel: { [weak self] in
                self?.requestTerminate()
            })
        } else {
            spawned = spawnNow()
        }
        Self.closeFile(inPipe[0]); Self.closeFile(outPipe[1]); Self.closeFile(errPipe[1])
        guard let spawned else {
            Self.closeFile(inPipe[1]); Self.closeFile(outPipe[0]); Self.closeFile(errPipe[0])
            throw CancellationError()
        }
        let child = spawned.pid
        let status = spawned.status
        guard status == 0 else {
            Self.closeFile(inPipe[1]); Self.closeFile(outPipe[0]); Self.closeFile(errPipe[0])
            throw AgentChatError.launchFailed("\(launch.executable.lastPathComponent) didn't start (\(String(cString: strerror(status)))).")
        }

        let out = DispatchSource.makeReadSource(fileDescriptor: outPipe[0], queue: queue)
        out.setEventHandler { [weak self] in self?.drainStdout(fd: outPipe[0]) }
        out.setCancelHandler { Self.closeFile(outPipe[0]) }
        let err = DispatchSource.makeReadSource(fileDescriptor: errPipe[0], queue: queue)
        err.setEventHandler { [weak self] in self?.drainStderr(fd: errPipe[0]) }
        err.setCancelHandler { Self.closeFile(errPipe[0]) }
        stdoutSource = out
        stderrSource = err
        out.resume(); err.resume()
        #if canImport(Darwin)
        let exit = DispatchSource.makeProcessSource(identifier: child, eventMask: .exit, queue: queue)
        exit.setEventHandler { [weak self] in self?.childExited(outFD: outPipe[0], errFD: errPipe[0]) }
        exitSource = exit
        exit.resume()
        #else
        // Dispatch has no process source on Linux: a thread waits, and leaves the reaping to `childExited`.
        let outFD = outPipe[0], errFD = errPipe[0], program = child
        let watcher = Thread { [weak self, queue] in
            var info = siginfo_t()
            while waitid(P_PID, id_t(program), &info, WEXITED | WNOWAIT) != 0, errno == EINTR {}
            queue.async { [weak self] in self?.childExited(outFD: outFD, errFD: errFD) }
        }
        watcher.stackSize = 128 * 1024
        watcher.start()
        #endif
    }

    private static func closeFile(_ fd: Int32) {
        #if canImport(Darwin)
        Darwin.close(fd)
        #elseif canImport(Musl)
        _ = Musl.close(fd)
        #else
        _ = Glibc.close(fd)
        #endif
    }

    /// (Linux) Close-on-exec from the start, so that no other program started meanwhile gets it.
    private static func makePipe(_ ends: inout [Int32]) -> Bool {
        #if canImport(Darwin)
        pipe(&ends) == 0
        #else
        aere_pipe(&ends) == 0
        #endif
    }

    // MARK: Output (on `queue`)

    /// (Perf) One read buffer for the life of the process (on `queue` only), not 64 KiB allocated and zeroed per wake-up.
    private var stdoutChunk = [UInt8](repeating: 0, count: 64 * 1024)

    private func drainStdout(fd: Int32, exiting: Bool = false) {
        guard !stdoutClosed else { return }
        while true {
            let count = stdoutChunk.withUnsafeMutableBytes { read(fd, $0.baseAddress, $0.count) }
            if count > 0 { ingest(stdoutChunk[0..<count]); continue }
            if count == 0, !exiting { stdoutEnded() }
            break
        }
    }

    /// (#1714) The program closed stdout. Without this the read source fires again and again (a busy loop) and a chat
    /// whose agent can no longer speak waits for an answer forever. A program that is simply exiting is reaped within
    /// moments; one that stays alive without a voice is ended after a short grace.
    private func stdoutEnded() {
        stdoutClosed = true
        stdoutSource?.cancel()
        stdoutSource = nil
        let group = lock.withLock { pid }
        queue.asyncAfter(deadline: .now() + Self.silentGraceSeconds) { [weak self] in
            guard let self, !self.hasExited, group > 0 else { return }
            killpg(group, SIGKILL)
        }
    }

    private func ingest(_ bytes: ArraySlice<UInt8>) {
        var rest = bytes[...]
        while !rest.isEmpty {
            if let newline = rest.firstIndex(of: 10) {
                let head = rest[rest.startIndex..<newline]
                rest = rest[(newline + 1)...]
                if skippingOversize {
                    skippingOversize = false
                    buffer.removeAll()
                    continue
                }
                if buffer.count + head.count > Self.maxLineBytes {
                    buffer.removeAll()
                    continuation.yield(.oversize)
                    continue
                }
                // (Perf) A line read whole is copied once, at its own size; only a line split across reads goes
                // through `buffer`, which is then let go (a kept capacity made every later line allocate the size of
                // the longest one seen, and each yielded line held that allocation).
                let line: Data
                if buffer.isEmpty {
                    line = Data(head)
                } else {
                    buffer.append(contentsOf: head)
                    line = buffer
                    buffer = Data()
                }
                if !line.isEmpty { continuation.yield(.line(line)) }
            } else {
                if !skippingOversize {
                    if buffer.count + rest.count > Self.maxLineBytes {
                        skippingOversize = true
                        buffer.removeAll()
                        continuation.yield(.oversize)
                    } else {
                        buffer.append(contentsOf: rest)
                    }
                }
                rest = rest[rest.endIndex...]
            }
        }
    }

    private func drainStderr(fd: Int32, exiting: Bool = false) {
        guard !stderrClosed else { return }
        var chunk = [UInt8](repeating: 0, count: 8 * 1024)
        while true {
            let count = read(fd, &chunk, chunk.count)
            guard count > 0 else {
                if count == 0, !exiting {
                    stderrClosed = true
                    stderrSource?.cancel()
                    stderrSource = nil
                }
                break
            }
            lock.withLock {
                stderrRing.append(contentsOf: chunk[0..<count])
                if stderrRing.count > Self.stderrRingBytes { stderrRing = stderrRing.suffix(Self.stderrRingBytes) }
            }
        }
    }

    private func childExited(outFD: Int32, errFD: Int32) {
        var raw: Int32 = 0
        let result = waitpid(pid, &raw, 0)
        var code: Int32?
        if result == pid {
            // WIFEXITED / WEXITSTATUS by hand.
            if raw & 0x7f == 0 { code = (raw >> 8) & 0xff }
        }
        // What the program wrote last, then the end.
        drainStdout(fd: outFD, exiting: true)
        drainStderr(fd: errFD, exiting: true)
        if !buffer.isEmpty, !skippingOversize { continuation.yield(.line(buffer)) }
        buffer.removeAll()
        let waiters: [CheckedContinuation<Void, Never>] = lock.withLock {
            finished = true
            let list = exitWaiters
            exitWaiters = []
            let fd = stdinFD
            stdinFD = -1
            if fd >= 0 { Self.closeFile(fd) }
            return list
        }
        // Anything the program left running in its group goes too.
        if pid > 0 {
            killpg(pid, SIGKILL)
            let group = pid
            Self.liveGroups.withLock { _ = $0.remove(group) }
        }
        stdoutSource?.cancel(); stderrSource?.cancel()
        stdoutSource = nil; stderrSource = nil
        #if canImport(Darwin)
        exitSource?.cancel()
        exitSource = nil
        #endif
        continuation.yield(.exited(code))
        continuation.finish()
        for waiter in waiters { waiter.resume() }
    }

    // MARK: Input

    /// Writes one JSON line (a newline is added). False when the pipe is closed or broken.
    @discardableResult
    public func send(line: Data) -> Bool {
        // (Nightly review) A copy of the descriptor taken under the lock: callers may write off the main actor while
        // `close()` or the child's exit closes `stdinFD`, and the number could then be reused by another file.
        let fd = lock.withLock { stdinFD >= 0 ? fcntl(stdinFD, F_DUPFD_CLOEXEC, 0) : -1 }   // close-on-exec: a child started meanwhile never inherits the pipe
        guard fd >= 0 else { return false }
        defer { Self.closeFile(fd) }
        #if canImport(Darwin)
        _ = fcntl(fd, F_SETNOSIGPIPE, 1)
        #endif
        var data = line
        data.append(10)
        return queueWrite(fd: fd, data: data)
    }

    private let writeLock = NSLock()

    private func queueWrite(fd: Int32, data: Data) -> Bool {
        writeLock.lock()
        defer { writeLock.unlock() }
        // The pipe is blocking: a program that doesn't read stalls this write, never the main actor for long (the
        // clients call from their own executor), and `close()` unblocks it by closing the group.
        return data.withUnsafeBytes { raw -> Bool in
            var offset = 0
            while offset < raw.count {
                let written = write(fd, raw.baseAddress! + offset, raw.count - offset)
                if written < 0 {
                    if errno == EINTR { continue }
                    return false
                }
                offset += written
            }
            return true
        }
    }

    // MARK: Closing

    /// (Playtest) The process groups of every agent program that is running (a group outlives its program only until
    /// `childExited` kills it).
    private static let liveGroups = OSAllocatedUnfairLock<Set<pid_t>>(initialState: [])

    /// (Playtest) Aere quits: every agent program and what it started (its process group) ends now, synchronously.
    /// SIGTERM, up to `grace` seconds for the groups to empty, then SIGKILL to what is left. Windows don't close on
    /// quit, so nothing else would end them, and a tool an agent started (a build, `sleep 300`) would outlive Aere.
    public static func endAllNow(grace: TimeInterval = 0.5) {
        let groups = liveGroups.withLock { $0 }
        guard !groups.isEmpty else { return }
        for group in groups where group > 0 { killpg(group, SIGTERM) }
        let deadline = Date().addingTimeInterval(grace)
        var left = groups.filter { $0 > 0 }
        while !left.isEmpty, Date() < deadline {
            usleep(10_000)
            // A group is gone when it has no member left (its program reaped: `childExited` removes it).
            left = left.filter { group in killpg(group, 0) == 0 || errno != ESRCH }
        }
        for group in left { killpg(group, SIGKILL) }
    }

    /// Initiates SIGTERM (with a 2 s SIGKILL fallback) without waiting. Safe from synchronous cancellation hooks.
    private func requestTerminate() {
        let state: (alreadyDone: Bool, group: pid_t) = lock.withLock {
            // (2026-12-13) No program was spawned (start threw before posix_spawn): pid is 0, and killpg(0, …) would
            // signal Aere's own process group.
            if !started || finished || pid <= 0 { return (true, pid) }
            let first = !closing
            closing = true
            // The program's stdin closes first: most agents end on EOF.
            if first, stdinFD >= 0 { Self.closeFile(stdinFD); stdinFD = -1 }
            return (false, pid)
        }
        if state.alreadyDone { return }
        killpg(state.group, SIGTERM)
        queue.asyncAfter(deadline: .now() + Self.terminateGraceSeconds) { [weak self] in
            guard let self, !self.hasExited else { return }
            killpg(state.group, SIGKILL)
        }
    }

    /// SIGTERM to the program's group, SIGKILL after 2 s; returns once it exited. Safe to call again.
    public func close() async {
        let alreadyDone = lock.withLock { !started || finished || pid <= 0 }
        if alreadyDone { return }
        requestTerminate()
        await withCheckedContinuation { (waiter: CheckedContinuation<Void, Never>) in
            let done = lock.withLock { () -> Bool in
                if finished { return true }
                exitWaiters.append(waiter)
                return false
            }
            if done { waiter.resume() }
        }
    }
}
