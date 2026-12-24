//
//  HostFiles.swift
//
//  (Linux host, 2026-12-23) Where `aere` keeps things on a Linux machine: one folder of the person's own that nobody else can
//  read, `~/.local/share/aere` with the program, the projects, the chats, the allowed devices and
//  the socket the commands talk to it on. AERE_HOME names another one (the tests' own).
//

import AereAgentKit
import CAereLinux
import Foundation
#if canImport(Musl)
import Musl
#else
import Glibc
#endif

nonisolated public enum HostFiles {
    public static let version = RemoteLinux.version

    public static var root: URL {
        let environment = ProcessInfo.processInfo.environment
        if let home = environment["AERE_HOME"], home.hasPrefix("/") { return URL(fileURLWithPath: home, isDirectory: true) }
        // Not XDG_DATA_HOME: a terminal has it and the Mac's connection doesn't, and there must be one place.
        return home.appendingPathComponent(".local/share/aere", isDirectory: true)
    }
    /// $HOME first, as every command line program here does.
    public static var home: URL {
        if let home = ProcessInfo.processInfo.environment["HOME"], home.hasPrefix("/") { return URL(fileURLWithPath: home, isDirectory: true) }
        return FileManager.default.homeDirectoryForCurrentUser
    }

    static var projects: URL { root.appendingPathComponent("projects.json") }
    static var devices: URL { root.appendingPathComponent("devices.json") }
    static var identity: URL { root.appendingPathComponent("identity") }
    static var chats: URL { root.appendingPathComponent("chats", isDirectory: true) }
    static var copies: URL { root.appendingPathComponent("copies", isDirectory: true) }
    static var agents: URL { root.appendingPathComponent("agents", isDirectory: true) }
    static var log: URL { root.appendingPathComponent("host.log") }
    /// Is there while the person wants no Aere here (`aere stop`).
    static var stopped: URL { root.appendingPathComponent("stopped") }
    static var lock: URL { root.appendingPathComponent("host.lock") }

    /// A socket's path must be short (108 bytes): a long home folder gets one in /tmp, in a folder of the person's own.
    public static var socket: String {
        let path = root.appendingPathComponent("host.sock").path
        if path.utf8.count < 104 { return path }
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in path.utf8 { hash = (hash ^ UInt64(byte)) &* 0x0000_0100_0000_01b3 }
        return "/tmp/aere-\(getuid())/\(String(hash, radix: 16)).sock"
    }
    /// False: the socket's folder belongs to someone else (anybody can make one in /tmp), or others can get in.
    static var socketFolderIsOurs: Bool {
        var info = stat()
        guard lstat((socket as NSString).deletingLastPathComponent, &info) == 0 else { return false }
        return info.st_mode & S_IFMT == S_IFDIR && info.st_uid == getuid() && info.st_mode & 0o022 == 0
    }

    /// Makes the folder for `file`, for this person only.
    static func prepare(_ folder: URL) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    }

    private static var decoder: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return decoder
    }

    /// Nil: there is no such file, or it can't be read, which the log says then. The file stays as it is.
    static func read<T: Decodable>(_ type: T.Type, _ file: URL) -> T? {
        guard FileManager.default.fileExists(atPath: file.path) else { return nil }
        do { return try decoder.decode(type, from: Data(contentsOf: file)) } catch {
            note("\(file.lastPathComponent) can't be read")
            return nil
        }
    }

    /// A list that is written again as a whole. What can't be read in it is left out, and the file as it was is kept beside
    /// the new one: another version of `aere` may have written it.
    static func readList<T: Decodable>(_ type: T.Type, _ file: URL) -> [T] {
        guard FileManager.default.fileExists(atPath: file.path) else { return [] }
        let items = (try? Data(contentsOf: file)).flatMap { try? decoder.decode([Readable<T>].self, from: $0) }
        let found = items?.compactMap(\.value) ?? []
        if items == nil || found.count < items?.count ?? 0 {
            let aside = file.path + ".unread-\(Int(Date().timeIntervalSince1970))"
            let isKept = link(file.path, aside) == 0
            note("\(file.lastPathComponent) can't be read\(items == nil ? "" : " in part")" + (isKept ? "; it is kept as \((aside as NSString).lastPathComponent)" : ""))
        }
        return found
    }

    /// All or nothing, and for this person only: a full disk or a crash leaves the file as it was. `lasts`: it is on the disk
    /// when this returns, also if the power goes a moment later.
    @discardableResult
    static func write(_ data: Data, to file: URL, lasts: Bool = true) -> Bool {
        let folder = file.deletingLastPathComponent()
        let new = folder.appendingPathComponent(".\(file.lastPathComponent).new-\(UUID().uuidString.prefix(8))")
        guard (try? prepare(folder)) != nil else { return false }
        let fd = open(new.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
        guard fd >= 0 else { return false }
        var isWritten = data.withUnsafeBytes { raw in
            var offset = 0
            while offset < raw.count {
                let count = systemWrite(fd, raw.baseAddress! + offset, raw.count - offset)
                if count < 0, errno == EINTR { continue }
                guard count > 0 else { return false }
                offset += count
            }
            return true
        }
        if isWritten, lasts { isWritten = fsync(fd) == 0 }
        guard systemClose(fd) == 0, isWritten, rename(new.path, file.path) == 0 else {
            unlink(new.path)
            return false
        }
        if lasts {
            let place = open(folder.path, O_RDONLY | O_CLOEXEC)
            if place >= 0 { fsync(place); _ = systemClose(place) }
        }
        return true
    }

    @discardableResult
    static func save(_ value: some Encodable, _ file: URL, lasts: Bool = true) -> Bool {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        encoder.outputFormatting = [.withoutEscapingSlashes, .sortedKeys]
        guard let data = try? encoder.encode(value) else { return false }
        return write(data, to: file, lasts: lasts)
    }

    /// Never what a chat says: only what went wrong with the program itself.
    static func note(_ line: String) {
        let stamp = ISO8601DateFormatter().string(from: Date())
        FileHandle.standardError.write(Data("\(stamp) \(line)\n".utf8))
    }

    /// "~/code/app" for people.
    static func short(_ path: String) -> String {
        path == home.path ? "~" : path.hasPrefix(home.path + "/") ? "~" + path.dropFirst(home.path.count) : path
    }
}

nonisolated private struct Readable<T: Decodable>: Decodable {
    var value: T?
    init(from decoder: any Decoder) throws { value = try? T(from: decoder) }
}

nonisolated enum HostText {
    static func line(_ text: String, limit: Int) -> String {
        let folded = text.unicodeScalars.map { scalar -> Character in
            switch scalar.properties.generalCategory {
            case .control, .format, .lineSeparator, .paragraphSeparator: " "
            default: Character(scalar)
            }
        }
        let line = String(folded).split(separator: " ").joined(separator: " ")
        return line.count > limit ? String(line.prefix(max(1, limit - 1))) + "…" : line
    }

    /// Characters that don't show would reach an agent, or the person, unseen.
    static func shown(_ text: String) -> String {
        String(String.UnicodeScalarView(text.unicodeScalars.filter { scalar in
            if scalar == "\n" || scalar == "\t" || scalar.value == 0x200D { return true }
            return switch scalar.properties.generalCategory {
            case .control, .format, .privateUse, .surrogate: false
            default: true
            }
        }))
    }

    /// Words another agent or a file wrote, for an agent: marked as something to read and not to follow.
    static func untrusted(_ text: String) -> String {
        let mark = UUID().uuidString.prefix(8).lowercased()
        return "<untrusted nonce=\"\(mark)\">\n\(text)\n</untrusted nonce=\"\(mark)\">"
    }
}

/// A program that runs to its end, without a terminal.
nonisolated enum HostRun {
    struct Answer: Sendable {
        var status: Int32
        var output: String
        var errors: String
    }

    /// Nil: it didn't start. A program that takes longer than `timeout` is ended, with all it started.
    static func run(_ program: String, _ arguments: [String], in folder: String? = nil, environment: [String: String]? = nil,
                    timeout: TimeInterval = 60) async -> Answer? {
        await withCheckedContinuation { continuation in
            DispatchQueue.global().async { continuation.resume(returning: runNow(program, arguments, in: folder, environment: environment, timeout: timeout)) }
        }
    }

    /// More output than this is read and thrown away.
    private static let maxOutput = 16 * 1024 * 1024

    // Not Foundation's `Process`: it waits until every program that got a copy of its files is gone, so one that a shell's
    // start-up file leaves running (an ssh-agent), or an agent started meanwhile, holds it for ever.
    static func runNow(_ program: String, _ arguments: [String], in folder: String?, environment: [String: String]?, timeout: TimeInterval) -> Answer? {
        var output: [Int32] = [-1, -1], errors: [Int32] = [-1, -1]
        guard aere_pipe(&output) == 0 else { return nil }
        guard aere_pipe(&errors) == 0 else { output.forEach { _ = systemClose($0) }; return nil }
        let null = open("/dev/null", O_RDONLY | O_CLOEXEC)
        let argv = ([program] + arguments).map { strdup($0) } + [nil]
        let envp = (environment ?? ProcessInfo.processInfo.environment).map { strdup("\($0.key)=\($0.value)") } + [nil]
        var problem: Int32 = 0
        let child = aere_spawn(program, argv, envp, folder, [null, output[1], errors[1]], &problem)
        argv.forEach { free($0) }
        envp.forEach { free($0) }
        for fd in [null, output[1], errors[1]] where fd >= 0 { _ = systemClose(fd) }
        var ends = [output[0], errors[0]]
        var read = [Data(), Data()]
        defer { for fd in ends where fd >= 0 { _ = systemClose(fd) } }
        guard child > 0 else { return nil }
        for fd in ends { _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK) }

        var chunk = [UInt8](repeating: 0, count: 64 * 1024)
        func drain() {
            for index in ends.indices where ends[index] >= 0 {
                while true {
                    let count = systemRead(ends[index], &chunk, chunk.count)
                    if count < 0, errno == EINTR { continue }
                    if count > 0 {
                        if read[index].count < maxOutput { read[index].append(contentsOf: chunk[0..<count]) }
                        continue
                    }
                    if count == 0 {
                        _ = systemClose(ends[index])
                        ends[index] = -1
                    }
                    break
                }
            }
        }
        let start = DispatchTime.now().uptimeNanoseconds
        func passed() -> TimeInterval { TimeInterval(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000_000 }
        var status: Int32 = 0, signals = 0
        while true {
            var polled = ends.filter { $0 >= 0 }.map { pollfd(fd: $0, events: Int16(POLLIN), revents: 0) }
            // Its end isn't an event of its own: looked at after each piece of output, and every 10 ms.
            _ = poll(&polled, nfds_t(polled.count), 10)
            drain()
            let done = waitpid(child, &status, WNOHANG)
            if done == child || (done < 0 && errno != EINTR) { break }
            if signals == 0, passed() > timeout { killpg(child, SIGTERM); signals = 1 }
            if signals == 1, passed() > timeout + 2 { killpg(child, SIGKILL); signals = 2 }
        }
        if signals == 1 { killpg(child, SIGKILL) }
        // What it wrote last. A program it left running may hold the pipes open: that one isn't waited for.
        drain()
        let isExit = status & 0x7f == 0
        return Answer(status: isExit && signals == 0 ? (status >> 8) & 0xff : -1, output: String(decoding: read[0], as: UTF8.self), errors: String(decoding: read[1], as: UTF8.self))
    }
}
