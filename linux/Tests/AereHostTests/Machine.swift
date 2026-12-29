//
//  Machine.swift
//
//  (Linux host, 2026-12-23) What the tests share: a machine (the real `aere` with a folder of its own and stand-in agents) and a
//  Mac that is connected to it through `aere attach`, as through SSH.
//

import AereAgentKit
import Foundation
import XCTest

final class Machine {
    let home = FileManager.default.temporaryDirectory.appendingPathComponent("aere-host-test-\(UUID().uuidString.prefix(8))")
    var environment: [String: String]
    /// The one that was built with the tests, or the finished one that AERE_TEST_PROGRAM names.
    static var program: String { ProcessInfo.processInfo.environment["AERE_TEST_PROGRAM"] ?? Bundle.main.bundleURL.appendingPathComponent("aere").path }

    init(keepsSessions: Bool = false) throws {
        let bin = home.appendingPathComponent("bin")
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        let script = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("stand-in-agent.py")
        for name in ["claude-agent-acp", "opencode"] { try FileManager.default.createSymbolicLink(at: bin.appendingPathComponent(name), withDestinationURL: script) }
        environment = ["AERE_HOME": home.appendingPathComponent("aere").path, "HOME": home.path, "PATH": bin.path + ":/usr/local/bin:/usr/bin:/bin", "SHELL": "/bin/sh",
                       "GIT_AUTHOR_NAME": "t", "GIT_AUTHOR_EMAIL": "t@example.com", "GIT_COMMITTER_NAME": "t", "GIT_COMMITTER_EMAIL": "t@example.com", "LC_ALL": "C.UTF-8"]
        if keepsSessions { environment["STAND_IN_STORE"] = "yes" }
    }

    /// The Mac tests' stand-in for Codex, which speaks its app-server's language.
    func addCodex(_ arguments: String...) throws {
        let script = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../../Aere BrowserE2ETests/Features/AgentPane/AgentPaneFakeACPAgent.py").standardizedFileURL.path
        let program = home.appendingPathComponent("bin/codex")
        try "#!/bin/sh\nexec python3 '\(script)' --codex \(arguments.joined(separator: " "))\n".write(to: program, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: program.path)
    }

    /// The program ends and is there again.
    func restart(now: Bool = false) {
        _ = run(["stop"] + (now ? ["--now"] : []))
        usleep(500_000)
        _ = run(["start"])
    }

    func end() {
        _ = run(["stop", "--now"])
        sleep(1)
        try? FileManager.default.removeItem(at: home)
    }

    @discardableResult
    func run(_ arguments: [String], program: String = Machine.program, in folder: String? = nil) -> (status: Int32, text: String) {
        let process = Process(), output = Pipe()
        process.executableURL = URL(fileURLWithPath: program)
        process.arguments = arguments
        process.environment = environment
        if let folder { process.currentDirectoryURL = URL(fileURLWithPath: folder) }
        process.standardOutput = output
        process.standardError = output
        process.standardInput = FileHandle.nullDevice
        try! process.run()
        let text = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        return (process.terminationStatus, text.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    func folder(_ name: String, git: Bool = false) throws -> String {
        let folder = home.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        if git {
            try "one\n".write(to: folder.appendingPathComponent("a.txt"), atomically: true, encoding: .utf8)
            for arguments in [["init", "-q", "-b", "main"], ["add", "."], ["commit", "-q", "-m", "first"]] { XCTAssertEqual(run(arguments, program: "/usr/bin/git", in: folder.path).status, 0) }
        }
        return folder.path
    }
}

/// A Mac at the other end of the line.
final class Mac {
    let identity: RemoteIdentity
    let name: String
    private let process = Process()
    private let input = Pipe(), output = Pipe()
    private var buffer = Data()
    private var expected = 1
    private(set) var projects: RemoteProjects?
    private(set) var chats: [UUID: RemoteChat] = [:]
    private(set) var gone: Set<UUID> = []
    private(set) var done: [String: String?] = [:]
    private(set) var ended: RemoteEnding?
    private(set) var ports: [Int: (bytes: Data, shut: Bool, problem: RemotePortProblem?)] = [:]
    /// Whole chats that came, as opposed to changes.
    private(set) var wholes = 0

    init(_ machine: Machine, identity: RemoteIdentity = RemoteIdentity(), name: String = "Laptop", command: [String]? = nil) throws {
        self.identity = identity
        self.name = name
        process.executableURL = URL(fileURLWithPath: command?.first ?? Machine.program)
        process.arguments = command.map { Array($0.dropFirst()) } ?? ["attach"]
        process.environment = machine.environment
        process.standardInput = input
        process.standardOutput = output
        _ = fcntl(output.fileHandleForReading.fileDescriptor, F_SETFL, O_NONBLOCK)
        try process.run()
    }

    func close() {
        try? input.fileHandleForWriting.close()
        process.waitUntilExit()
    }

    private func send(_ line: Data) { try? input.fileHandleForWriting.write(contentsOf: line + Data([10])) }
    func ask(_ request: RemoteRequest) { send(RemoteWire.line(request)) }

    private func line(within seconds: TimeInterval) -> Data? {
        let end = Date().addingTimeInterval(seconds)
        while true {
            if let newline = buffer.firstIndex(of: 10) {
                let line = Data(buffer[buffer.startIndex..<newline])
                buffer = Data(buffer[(newline + 1)...])
                return line
            }
            var chunk = [UInt8](repeating: 0, count: 65_536)
            let count = read(output.fileHandleForReading.fileDescriptor, &chunk, chunk.count)
            if count > 0 { buffer.append(contentsOf: chunk[0..<count]); continue }
            if count == 0 || Date() > end { return nil }
            usleep(5_000)
        }
    }

    /// The handshake. `onCode`: what the person at the machine does with the digits. `isBegunOnly`: it leaves before it proves its key.
    /// `change`: of what it says first.
    func greet(isBegunOnly: Bool = false, kind: RemoteDeviceKind = .mac, change: (RemoteGreeting) -> RemoteGreeting = { $0 }, onCode: ((String) -> Void)? = nil) -> RemoteDeviceHandshake.Step? {
        var handshake = RemoteDeviceHandshake(identity: identity, name: name, kind: kind, knownHost: nil)
        send(RemoteWire.line(change(handshake.hello)))
        while let line = line(within: 15) {
            guard let greeting = RemoteWire.read(RemoteGreeting.self, from: line) else { continue }
            let step = handshake.receive(greeting)
            switch step {
            case .send(let next):
                if isBegunOnly { return step }
                send(RemoteWire.line(next))
            case .showCode(let code):
                guard let onCode else { return step }
                onCode(code)
            default: return step
            }
        }
        return nil
    }

    /// Reads until `isTrue`, for `seconds` at most.
    @discardableResult
    func until(_ seconds: TimeInterval = 15, _ isTrue: () -> Bool) -> Bool {
        let end = Date().addingTimeInterval(seconds)
        while !isTrue() {
            let left = end.timeIntervalSinceNow
            guard left > 0 else { return false }
            guard let line = line(within: min(left, 0.2)) else { continue }
            guard let numbered = RemoteWire.read(RemoteNumbered.self, from: line) else { continue }
            XCTAssertEqual(numbered.n, expected)
            expected = numbered.n + 1
            switch numbered.event {
            case .projects(let new): projects = new
            case .chat(let chat): chats[chat.id] = chat; wholes += 1
            case .changed(let change): XCTAssertEqual(chats[change.chat]?.apply(change), true, "a change didn't fit")
            case .gone(let key): chats[key] = nil; gone.insert(key)
            case .done(let id, let problem): done[id] = .some(problem)
            case .ended(let why): ended = why
            case .port(let stream, let message):
                var port = ports[stream] ?? (Data(), false, nil)
                switch message {
                case .bytes(let data): port.bytes += data; ask(.port(stream: stream, .took(data.count)))
                case .shut(let problem): port.shut = true; port.problem = problem
                default: break
                }
                ports[stream] = port
            default: break
            }
        }
        return true
    }

    /// Presses and waits for the answer: nil when it was done.
    func press(_ make: (String) -> RemoteRequest) -> String? {
        let id = UUID().uuidString
        ask(make(id))
        guard until(15, { done[id] != nil }) else { return "no answer" }
        return done[id] ?? nil
    }

    func watch(_ key: UUID, from mark: RemoteMark? = nil) -> RemoteChat? {
        ask(.watch(chat: key, have: mark))
        until(15) { chats[key] != nil || gone.contains(key) }
        return chats[key]
    }

    /// What it kept from before the line broke.
    func hold(_ chat: RemoteChat?) { if let chat { chats[chat.id] = chat } }

    var first: RemoteProject? { projects?.projects.first }
    func texts(_ key: UUID, _ kind: String = "agent") -> [String] { chats[key]?.entries.filter { $0.kind == kind }.map(\.text) ?? [] }
    func isIdle(_ key: UUID) -> Bool { chats[key].map { ["ready", "resting", "failed"].contains($0.state.status) } ?? false }
}
