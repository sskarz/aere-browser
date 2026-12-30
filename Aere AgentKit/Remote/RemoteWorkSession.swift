//
//  RemoteWorkSession.swift
//  AereAgentKit
//
//  (Agents on other machines, 2026-12-29) On the machine an agent works on: one `ssh` of it. The system's own `sshd` serves the one
//  connection as this user, as it does without Remote Login too, and ends with it.
//
//  Apple's `sshd` serves only a TCP connection (over a pipe or a Unix socket it gives up after the key), so it gets one end of a loopback
//  connection made for it alone. Nothing listens once that is made, and one that somebody else got to first isn't used.
//

#if os(macOS) || os(Linux)
import Dispatch
import Foundation
#if canImport(Glibc)
import Glibc
#endif

@MainActor
public final class RemoteWorkSession {
    /// `sshd` is gone, and what it left behind.
    public var onEnd: (() -> Void)?
    private let process = Process()
    private let folder: URL
    private var pump: RemoteBytesPump?
    private var isOver = false

    nonisolated public static let program = "/usr/sbin/sshd"
    public static var isHere: Bool { FileManager.default.isExecutableFile(atPath: program) }
    /// How long a command has that was cut off, to end by itself.
    public static var patience: TimeInterval = 2

    /// Nil: `sshd` can't be started, or `opening` is no key. `parent`: where agents in a sandbox can't write (so not the temporary folder):
    /// whoever swaps the keys as `sshd` starts is let in.
    public init?(_ opening: RemoteWorkOpening, on end: RemoteBytesEnd, folder parent: URL) {
        try? FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        folder = parent.resolvingSymlinksInPath().appendingPathComponent("aere-ssh-\(UUID().uuidString.lowercased())", isDirectory: true)
        guard let key = RemoteSSHKey.cleanedPublicLine(opening.key), let config = RemoteWork.hostConfig(folder: folder.path),
              Self.write(["host": RemoteSSHKey().privateFile, "key": key + "\n", "config": config], in: folder) else { return nil }
        guard let sockets = Self.pair() else {
            try? FileManager.default.removeItem(at: folder)
            return nil
        }
        let theirs = FileHandle(fileDescriptor: sockets.theirs, closeOnDealloc: true)
        process.executableURL = URL(fileURLWithPath: Self.program)
        process.arguments = ["-i", "-f", folder.path + "/config"]
        process.environment = ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin"]
        process.standardInput = theirs
        process.standardOutput = theirs
        process.standardError = FileHandle.nullDevice
        let folder = folder
        process.terminationHandler = { [weak self] _ in
            try? FileManager.default.removeItem(at: folder)
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.over() } }
        }
        do { try process.run() } catch {
            close(sockets.ours)
            try? FileManager.default.removeItem(at: folder)
            return nil
        }
        try? theirs.close()
        let pump = RemoteBytesPump(sockets.ours, end)
        self.pump = pump
        // Also when the other side has only gone: what it ran is still there then.
        pump.onEnd = { [weak self] _ in self?.clean() }
        pump.start()
        let finish = end.onFinish
        end.onFinish = { [weak self] in
            self?.clean()
            finish?()
        }
    }

    /// The person took the yes back, or the line is gone.
    public func stop() {
        pump?.stop()
        clean()
    }

    private var isCleaning = false

    /// A command without a terminal goes on when its `ssh` is gone. One that was cut off ends here; one that ended itself has left its
    /// `sshd`, and so has what it was told to leave running. Before the socket is closed: an `sshd` that is gone by then no longer tells whose
    /// they are.
    private func clean() {
        guard !isCleaning, !isOver else { return }
        isCleaning = true
        let sshd = process.processIdentifier, left = WorkProcess.all(under: sshd)
        for one in left where !one.isSSHD { kill(one.pid, SIGTERM) }
        // Never harder: with a terminal it leaves that one connected.
        if process.isRunning { process.terminate() }
        self.left = left
        guard !left.isEmpty else { return }
        // Whatever it is called by then: a program can call itself `sshd` too.
        Self.watch(left, until: .now() + Self.patience)
    }

    /// What they start while they end is theirs too, also once they are gone: so it looks often.
    nonisolated private static func watch(_ left: [WorkProcess], until: DispatchTime) {
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.05) {
            var left = left
            guard WorkProcess.lookAgain(&left) else { return }
            if DispatchTime.now() < until { watch(left, until: until) } else { end(left) }
        }
    }
    private var left: [WorkProcess] = []

    nonisolated private static func end(_ left: [WorkProcess]) {
        let still = Set(WorkProcess.list()).intersection(left)
        // And what they started since.
        for one in still.union(still.flatMap { WorkProcess.all(under: $0.pid) }) { kill(one.pid, SIGKILL) }
    }

    /// Aere quits: what wouldn't end by itself has a moment, as nobody is there to end it later.
    public static func stopAll(_ sessions: [RemoteWorkSession]) {
        sessions.forEach { $0.stop() }
        var left = sessions.flatMap(\.left)
        let limit = Date().addingTimeInterval(0.5)
        while WorkProcess.lookAgain(&left), Date() < limit { usleep(20_000) }
        end(left)
    }

    private func over() {
        guard !isOver else { return }
        isOver = true
        let told = onEnd
        onEnd = nil
        told?()
    }

    // MARK: What it needs

    nonisolated private static func write(_ files: [String: String], in folder: URL) -> Bool {
        // Not over something that is there: whoever could put it there could read the rest.
        guard mkdir(folder.path, 0o700) == 0 else { return false }
        for (name, text) in files {
            guard FileManager.default.createFile(atPath: folder.path + "/" + name, contents: Data(text.utf8), attributes: [.posixPermissions: 0o600]) else {
                try? FileManager.default.removeItem(at: folder)
                return false
            }
        }
        return true
    }

    /// The two ends of a loopback connection. Nobody else can have got one of them.
    nonisolated static func pair() -> (ours: Int32, theirs: Int32)? {
        let listener = tcp(), ours = tcp()
        defer { if listener >= 0 { close(listener) } }
        guard listener >= 0, ours >= 0 else {
            if ours >= 0 { close(ours) }
            return nil
        }
        var place = sockaddr_in()
        place.sin_family = sa_family_t(AF_INET)
        place.sin_addr.s_addr = UInt32(0x7F00_0001).bigEndian
        let isMade = withAddress(&place) { bind(listener, $0, $1) } == 0 && listen(listener, 1) == 0
            && address(of: listener, getsockname).map { found in
                var found = found
                return withAddress(&found) { connect(ours, $0, $1) } == 0
            } == true
        var wait = pollfd(fd: listener, events: Int16(POLLIN), revents: 0)
        if isMade, let mine = address(of: ours, getsockname), poll(&wait, 1, 1_000) == 1 {
            let theirs = accept(listener, nil, nil)
            if theirs >= 0 {
                _ = fcntl(theirs, F_SETFD, FD_CLOEXEC)
                // What is typed must not wait for more.
                noDelay(ours)
                noDelay(theirs)
                if let peer = address(of: theirs, getpeername), peer.sin_port == mine.sin_port, peer.sin_addr.s_addr == mine.sin_addr.s_addr { return (ours, theirs) }
                close(theirs)
            }
        }
        close(ours)
        return nil
    }

    nonisolated private static func tcp() -> Int32 {
#if canImport(Glibc)
        let fd = socket(AF_INET, Int32(SOCK_STREAM.rawValue), 0)
#else
        let fd = socket(AF_INET, SOCK_STREAM, 0)
#endif
        if fd >= 0 { _ = fcntl(fd, F_SETFD, FD_CLOEXEC) }
        return fd
    }

    nonisolated private static func noDelay(_ fd: Int32) {
        var on: Int32 = 1
        setsockopt(fd, Int32(IPPROTO_TCP), TCP_NODELAY, &on, socklen_t(MemoryLayout<Int32>.size))
    }

    nonisolated private static func withAddress(_ address: inout sockaddr_in, _ body: (UnsafePointer<sockaddr>, socklen_t) -> Int32) -> Int32 {
        withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { body($0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
    }

    nonisolated private static func address(of fd: Int32, _ ask: (Int32, UnsafeMutablePointer<sockaddr>, UnsafeMutablePointer<socklen_t>) -> Int32) -> sockaddr_in? {
        var found = sockaddr_in(), size = socklen_t(MemoryLayout<sockaddr_in>.size)
        let done = withUnsafeMutablePointer(to: &found) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { ask(fd, $0, &size) }
        }
        return done == 0 ? found : nil
    }
}

/// A process of this machine, told from a later one with the same number.
nonisolated struct WorkProcess: Hashable {
    var pid: pid_t, parent: pid_t, group: pid_t
    var began: UInt64
    var isSSHD: Bool

    static func == (a: Self, b: Self) -> Bool { a.pid == b.pid && a.began == b.began }
    func hash(into hasher: inout Hasher) {
        hasher.combine(pid)
        hasher.combine(began)
    }

    /// What `pid` started, and what that started, and so on.
    static func all(under pid: pid_t) -> [Self] {
        let list = list()
        var found: [Self] = [], parents: Set<pid_t> = [pid]
        while !parents.isEmpty {
            let next = list.filter { parents.contains($0.parent) && !found.contains($0) }
            found += next
            parents = Set(next.map(\.pid))
        }
        return found
    }

    /// Adds what those of `left` started since, also by one that was gone before anybody looked: that is still of its group. Whether any is
    /// still there.
    static func lookAgain(_ left: inout [Self]) -> Bool {
        // (What starts while the list is made can be missing in it, and whoever started it be gone: "none" counts once it was said twice.)
        !left.isEmpty && (lookOnce(&left) || lookOnce(&left))
    }

    private static func lookOnce(_ left: inout [Self]) -> Bool {
        let list = list(), there = Set(list), groups = Set(left.filter { $0.group == $0.pid && !$0.isSSHD }.map(\.pid))
        while true {
            let ours = Set(left), parents = Set(left.filter(there.contains).map(\.pid))
            let new = list.filter { !ours.contains($0) && (parents.contains($0.parent) || groups.contains($0.group)) }
            guard !new.isEmpty else { return !there.isDisjoint(with: ours) }
            left += new
        }
    }

#if os(Linux)
    static func list() -> [Self] {
        ((try? FileManager.default.contentsOfDirectory(atPath: "/proc")) ?? []).compactMap { name in
            guard let pid = pid_t(name), let text = try? String(contentsOfFile: "/proc/\(pid)/stat", encoding: .utf8),
                  let open = text.firstIndex(of: "("), let shut = text.lastIndex(of: ")") else { return nil }
            let rest = text[text.index(after: shut)...].split(separator: " ")
            // One that ended and waits to be heard of runs no more.
            guard rest.count > 19, rest[0] != "Z", let parent = pid_t(rest[1]), let group = pid_t(rest[2]), let began = UInt64(rest[19]) else { return nil }
            return Self(pid: pid, parent: parent, group: group, began: began, isSSHD: text[text.index(after: open)...].hasPrefix("sshd"))
        }
    }
#else
    static func list() -> [Self] {
        var name = [CTL_KERN, KERN_PROC, KERN_PROC_UID, Int32(bitPattern: getuid())], size = 0
        guard sysctl(&name, 4, nil, &size, nil, 0) == 0 else { return [] }
        // Some may start in between.
        var list = [kinfo_proc](repeating: kinfo_proc(), count: size / MemoryLayout<kinfo_proc>.stride + 64)
        size = list.count * MemoryLayout<kinfo_proc>.stride
        guard sysctl(&name, 4, &list, &size, nil, 0) == 0 else { return [] }
        return list.prefix(size / MemoryLayout<kinfo_proc>.stride).filter { Int32($0.kp_proc.p_stat) != SZOMB }.map { one in
            let start = one.kp_proc.p_un.__p_starttime
            let isSSHD = withUnsafeBytes(of: one.kp_proc.p_comm) { $0.starts(with: Data("sshd".utf8)) }
            return Self(pid: one.kp_proc.p_pid, parent: one.kp_eproc.e_ppid, group: one.kp_eproc.e_pgid, began: UInt64(start.tv_sec) * 1_000_000 + UInt64(start.tv_usec), isSSHD: isSSHD)
        }
    }
#endif
}
#endif
