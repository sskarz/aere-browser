//
//  AgentOpenCodeFollow.swift
//  AereAgentKit
//
//  (PR 2, agent commands) OpenCode 2.6.1's ACP server answers a prompt that is one of its commands (`/review`, `/init`,
//  `/goal`, a custom command or an MCP prompt; not `/compact` and not a skill) as soon as the command is submitted:
//  `packages/cli/src/acp/turn.ts`, `execute`: `if (prompt.command) return "succeeded"`, and the turn's event feed is
//  closed with it. The command then runs in the same session with nothing sent over ACP, so a `/review` looked like it
//  did nothing (play-test, 2026-12-17). Its run is in OpenCode's own session store, which OpenCode's HTTP API reads:
//  `opencode api --standalone GET /api/session/<id>/message` (newest first; a run ends with a message of type `idle`
//  and its `outcome`). `ACPClient` follows such a command with it until that end, as the turn it is: the answer's text
//  and its tool calls come as the usual events, Stop interrupts it (`session/cancel` interrupts an idle OpenCode
//  session too). `--standalone` reads the store in a short-lived server of its own and starts no background service.
//

import Foundation

nonisolated public enum AgentOpenCodeFollow {
    /// How often the store is read while a command runs (tests make it shorter), and for how long at most.
    nonisolated(unsafe) public static var interval: Duration = .milliseconds(1500)
    /// The store reads' output is read here (a source per read: no thread waits on it).
    static let readQueue = DispatchQueue(label: "aere.opencode.follow.read", qos: .utility, attributes: .concurrent)
    /// (Review) After the first minute, a long run is read less often.
    static let laterInterval: Duration = .seconds(5)
    static let longest: TimeInterval = 30 * 60
    /// (Review) A read that hasn't answered by then gives up (tests make it shorter).
    nonisolated(unsafe) public static var readTimeout: TimeInterval = 10

    /// How long to wait before the next read, `elapsed` seconds into the run.
    static func pause(after elapsed: TimeInterval) -> Duration { elapsed < 60 ? interval : max(interval, laterInterval) }

    /// (Review) One read of the store, ended exactly once: by its output's end, its deadline or Stop (`abort`). Whatever
    /// ends it first answers; the process is terminated and its pipe closed, so a child of it that kept the pipe open
    /// can't hold the follow.
    public final class Read: @unchecked Sendable {
        private let lock = NSLock()
        private var done: CheckedContinuation<Data?, Never>?
        private var finished = false
        private var process: Process?
        private var source: DispatchSourceRead?
        public init() {}

        fileprivate var isFinished: Bool {
            lock.lock()
            defer { lock.unlock() }
            return finished
        }

        fileprivate func begin(_ process: Process, _ source: DispatchSourceRead, _ done: CheckedContinuation<Data?, Never>) -> Bool {
            lock.lock()
            defer { lock.unlock() }
            guard !finished else { return false }
            self.process = process
            self.source = source
            self.done = done
            return true
        }

        /// (Second review) The read end is closed only by the source's cancel handler, after its last read: never under
        /// a read in progress.
        fileprivate func finish(_ data: Data?) {
            lock.lock()
            guard !finished else { lock.unlock(); return }
            finished = true
            let done = self.done, process = self.process, source = self.source
            self.done = nil
            self.process = nil
            self.source = nil
            lock.unlock()
            source?.cancel()
            if let process, process.isRunning { process.terminate() }
            done?.resume(returning: data)
        }

        /// Stop: ends the read now, with no answer.
        public func abort() { finish(nil) }
    }

    /// What was already turned into events: each message's text so far, each tool call's last state.
    public struct Seen {
        public init() {}
        var texts: [String: Int] = [:]
        var tools: [String: AgentChatToolStatus] = [:]
        var wroteText = false
    }

    /// The command's run from a page of messages (newest first): events for what is new since `seen`, and the run's end
    /// (`idle`) with its outcome when it came. Only messages made at or after `since` (ms since 1970) count.
    /// How long a stopped run's end is waited for.
    public static let stopGrace: TimeInterval = 5

    public static func events(from messages: [[String: Any]], since: Double, seen: inout Seen) -> (events: [AgentChatEvent], outcome: String?) {
        let step = run(from: messages, since: since, seen: &seen)
        return (step.events, step.outcome)
    }

    /// As `events(from:since:seen:)`, plus what OpenCode said went wrong when the run failed ("Free usage limit
    /// reached. …", its `error.message`).
    public static func run(from messages: [[String: Any]], since: Double, seen: inout Seen)
        -> (events: [AgentChatEvent], outcome: String?, error: String?) {
        var events: [AgentChatEvent] = []
        var outcome: String?
        var error: String?
        // Only an end after the command's own message counts: a run that ended just before it (within `since`'s slack)
        // isn't this one.
        var asked = false
        for message in messages.reversed() {
            guard let created = (message["time"] as? [String: Any])?["created"] as? Double, created >= since else { continue }
            switch message["type"] as? String {
            case "user":
                asked = true
                outcome = nil
                error = nil
            case "idle":
                guard asked else { continue }
                outcome = (message["outcome"] as? String) ?? "succeeded"
                error = ((message["error"] as? [String: Any])?["message"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            case "assistant":
                let id = (message["id"] as? String) ?? "\(created)"
                for (index, part) in ((message["content"] as? [[String: Any]]) ?? []).enumerated() {
                    switch part["type"] as? String {
                    case "text":
                        let key = "\(id)#\(index)"
                        let text = (part["text"] as? String) ?? ""
                        let shown = seen.texts[key] ?? 0
                        guard text.count > shown else { continue }
                        seen.texts[key] = text.count
                        // A new piece of text after earlier ones is a new paragraph.
                        events.append(.messageChunk((shown == 0 && seen.wroteText ? "\n\n" : "") + String(text.dropFirst(shown))))
                        seen.wroteText = true
                    case "tool":
                        // (Perf) A call already seen in this state is skipped before it is built (its input's JSON,
                        // its output): most of a page's tool parts, every poll.
                        guard let partID = part["id"] as? String, part["name"] is String else { continue }
                        if let known = seen.tools["opencode-" + partID],
                           known == toolStatus((part["state"] as? [String: Any])?["status"]) { continue }
                        guard let call = toolCall(part) else { continue }
                        let before = seen.tools[call.id]
                        guard before != call.status else { continue }
                        seen.tools[call.id] = call.status
                        events.append(before == nil ? .toolCall(call) : .toolCallUpdate(call))
                    default:
                        continue
                    }
                }
            default:
                continue
            }
        }
        return (events, outcome, error)
    }

    /// One of OpenCode's tool parts as a tool call.
    public static func toolCall(_ part: [String: Any]) -> AgentChatToolCall? {
        guard let id = part["id"] as? String, let name = part["name"] as? String else { return nil }
        let state = (part["state"] as? [String: Any]) ?? [:]
        let input = (state["input"] as? [String: Any]) ?? [:]
        let status = toolStatus(state["status"])
        let kind: String
        var title = name
        switch name {
        case "shell", "bash":
            kind = "execute"
            if let command = input["command"] as? String { title = command }
        case "read":
            kind = "read"
            if let path = (input["filePath"] ?? input["path"]) as? String { title = "Read " + path }
        case "edit", "write", "patch", "apply_patch":
            kind = "edit"
            if let path = (input["filePath"] ?? input["path"]) as? String { title = "Edit " + path }
        case "grep", "glob", "list", "codesearch":
            kind = "search"
        case "webfetch", "websearch":
            kind = "fetch"
        default:
            kind = "other"
        }
        var call = AgentChatToolCall(id: "opencode-" + id, title: AgentChatText.line(title), kind: kind, status: status,
                                     detail: AgentChatText.compactJSON(input, limit: 4096))
        let output = ((state["content"] as? [[String: Any]]) ?? []).compactMap { $0["text"] as? String }.joined(separator: "\n")
        if !output.isEmpty { call.output = String(output.prefix(16 * 1024)) }
        return call
    }

    /// A tool part's `state.status` as a tool call's status.
    static func toolStatus(_ status: Any?) -> AgentChatToolStatus {
        switch status as? String {
        case "completed": return .completed
        case "error", "failed": return .failed
        case "running": return .inProgress
        default: return .pending
        }
    }

    /// `opencode api --standalone GET /api/session/<id>/message`: the session's newest messages, or nil when OpenCode
    /// couldn't say (no such command in this version, the store unreadable).
    static func messages(program: URL, environment: [String: String], folder: URL?, session: String, read: Read = Read(),
                         timeout: TimeInterval = readTimeout) async -> [[String: Any]]? {
        guard session.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "_" || $0 == "-" }) else { return nil }
        let process = Process()
        process.executableURL = program
        process.arguments = ["api", "--standalone", "GET", "/api/session/\(session)/message"]
        process.environment = environment
        if let folder { process.currentDirectoryURL = folder }
        let output = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        // Read as it comes (no thread blocked on it); the answer is whole at the pipe's end, after the process exited.
        let collected = Collected()
        let reading = output.fileHandleForReading
        let fd = reading.fileDescriptor
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: readQueue)
        let readSome: @Sendable (() -> Void) -> Void = { stop in
            var buffer = [UInt8](repeating: 0, count: 64 * 1024)
            let count = systemRead(fd, &buffer, buffer.count)
            if count > 0 {
                if collected.append(Data(buffer[0..<count])) > 32 * 1024 * 1024 { read.finish(nil) }  // not a page of messages
            } else if count == 0 || (errno != EAGAIN && errno != EINTR) {
                stop()
                collected.ended(read: read)
            }
        }
        #if canImport(Darwin)
        source.setEventHandler { [weak source] in readSome { source?.cancel() } }
        #else
        // A source can't be held weakly here; it lets go of its handler once it is cancelled, as it always is at the end.
        source.setEventHandler { readSome { source.cancel() } }
        #endif
        source.setCancelHandler { try? reading.close() }
        let data: Data? = await withCheckedContinuation { done in
            guard read.begin(process, source, done) else {
                source.resume()
                source.cancel()
                return done.resume(returning: nil)
            }
            source.resume()
            process.terminationHandler = { ended in collected.exited(read: read, status: ended.terminationStatus) }
            do {
                try process.run()
            } catch {
                try? output.fileHandleForWriting.close()
                read.finish(nil)
                return
            }
            try? output.fileHandleForWriting.close()
            // Ended (Stop) while it was being started: it isn't left running unwatched.
            if read.isFinished, process.isRunning { process.terminate() }
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) { read.finish(nil) }
        }
        guard let data, let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return object["data"] as? [[String: Any]]
    }
}

/// `read(2)`, whose name is taken above.
nonisolated private func systemRead(_ fd: Int32, _ buffer: UnsafeMutableRawPointer, _ count: Int) -> Int { read(fd, buffer, count) }

/// (Review) A read's output and how it ended: the answer counts once the pipe ended and the process exited with 0.
private final class Collected: @unchecked Sendable {
    private let lock = NSLock()
    private var data = Data()
    private var pipeEnded = false
    private var exitStatus: Int32?

    func append(_ chunk: Data) -> Int {
        lock.lock()
        defer { lock.unlock() }
        data.append(chunk)
        return data.count
    }

    func ended(read: AgentOpenCodeFollow.Read) {
        lock.lock()
        pipeEnded = true
        lock.unlock()
        check(read)
    }

    func exited(read: AgentOpenCodeFollow.Read, status: Int32) {
        lock.lock()
        exitStatus = status
        lock.unlock()
        check(read)
    }

    private func check(_ read: AgentOpenCodeFollow.Read) {
        lock.lock()
        let status = pipeEnded ? exitStatus : nil
        let answer = data
        lock.unlock()
        guard let status else { return }  // the other end comes next (or the deadline)
        read.finish(status == 0 ? answer : nil)
    }
}
