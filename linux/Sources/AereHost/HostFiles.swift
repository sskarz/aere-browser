//
//  HostFiles.swift
//
//  (Linux host, 2026-12-23) Where `aere` keeps things on a Linux machine: one folder of the person's own that nobody else can
//  read, `~/.local/share/aere` with the program, the projects, the chats, the allowed devices and
//  the socket the commands talk to it on. AERE_HOME names another one (the tests' own).
//

import AereAgentKit
import Foundation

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
    static var lock: URL { root.appendingPathComponent("host.lock") }

    /// A socket's path must be short (108 bytes): a long home folder gets one in /tmp, in a folder of the person's own.
    public static var socket: String {
        let path = root.appendingPathComponent("host.sock").path
        if path.utf8.count < 104 { return path }
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in path.utf8 { hash = (hash ^ UInt64(byte)) &* 0x0000_0100_0000_01b3 }
        return "/tmp/aere-\(getuid())/\(String(hash, radix: 16)).sock"
    }

    /// Makes the folder for `file`, for this person only.
    static func prepare(_ folder: URL) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    }

    static func read<T: Decodable>(_ type: T.Type, _ file: URL) -> T? {
        guard let data = try? Data(contentsOf: file) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return try? decoder.decode(type, from: data)
    }

    /// All or nothing, and for this person only: a full disk or a crash leaves the file as it was.
    @discardableResult
    static func write(_ data: Data, to file: URL) -> Bool {
        let new = file.deletingLastPathComponent().appendingPathComponent(".\(file.lastPathComponent).new-\(UUID().uuidString.prefix(8))")
        guard (try? prepare(file.deletingLastPathComponent())) != nil,
              FileManager.default.createFile(atPath: new.path, contents: data, attributes: [.posixPermissions: 0o600]),
              (try? FileManager.default.attributesOfItem(atPath: new.path)[.size] as? NSNumber)?.intValue == data.count,
              rename(new.path, file.path) == 0 else {
            unlink(new.path)
            return false
        }
        return true
    }

    @discardableResult
    static func save(_ value: some Encodable, _ file: URL) -> Bool {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        encoder.outputFormatting = [.withoutEscapingSlashes, .sortedKeys]
        guard let data = try? encoder.encode(value) else { return false }
        return write(data, to: file)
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

    static func run(_ program: String, _ arguments: [String], in folder: String? = nil, environment: [String: String]? = nil,
                    timeout: TimeInterval = 60) async -> Answer? {
        await withCheckedContinuation { continuation in
            DispatchQueue.global().async { continuation.resume(returning: runNow(program, arguments, in: folder, environment: environment, timeout: timeout)) }
        }
    }

    private static func runNow(_ program: String, _ arguments: [String], in folder: String?, environment: [String: String]?, timeout: TimeInterval) -> Answer? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: program)
        process.arguments = arguments
        if let folder { process.currentDirectoryURL = URL(fileURLWithPath: folder, isDirectory: true) }
        if let environment { process.environment = environment }
        let output = Pipe(), errors = Pipe()
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = output
        process.standardError = errors
        guard (try? process.run()) != nil else { return nil }
        let box = Box()
        let reading = DispatchGroup()
        for (pipe, isErrors) in [(output, false), (errors, true)] {
            DispatchQueue.global().async(group: reading) {
                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                box.put(data, isErrors)
            }
        }
        let stop = DispatchWorkItem { if process.isRunning { process.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: stop)
        process.waitUntilExit()
        stop.cancel()
        // A program it left running may hold the pipes open.
        _ = reading.wait(timeout: .now() + 2)
        let (out, err) = box.both
        return Answer(status: process.terminationReason == .exit ? process.terminationStatus : -1, output: out, errors: err)
    }

    private final class Box: @unchecked Sendable {
        private let lock = NSLock()
        private var output = Data(), errors = Data()
        func put(_ data: Data, _ isErrors: Bool) { lock.withLock { if isErrors { errors = data } else { output = data } } }
        var both: (String, String) { lock.withLock { (String(decoding: output, as: UTF8.self), String(decoding: errors, as: UTF8.self)) } }
    }
}
