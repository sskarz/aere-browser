//
//  AgentScriptRunner.swift
//  Aere Browser
//
//  (2026-12-17, lean agent tools PR 2) MCP's `browser_script`: Aere runs the embedded `aere script` helper as its own
//  child, so a script runs exactly as `aere script` does from a shell (JavaScriptCore in a separate process, killed at
//  its time limit, no private WebKit calls), but in the calling MCP connection's session. The child gets a one-time
//  script key (`AgentScriptKeys`) in its environment and the code on stdin (never in its argv, which other programs can
//  read); the bridge lets that key in only in script mode and only from a helper whose parent is Aere itself, and the
//  key is spent by its one connection (and dropped when the call ends in any case).
//

import Darwin
import Foundation
import Security

/// One-time keys for `browser_script`'s child helper: key → the MCP connection's session, for one call.
@MainActor
final class AgentScriptKeys {
    static let shared = AgentScriptKeys()
    static let prefix = "aere_script_"

    private var keys: [String: any AgentSessionHandle] = [:]

    private init() {}

    func issue(for session: any AgentSessionHandle) -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        let key = Self.prefix + bytes.map { String(format: "%02x", $0) }.joined()
        keys[key] = session
        return key
    }

    func revoke(_ key: String) { keys[key] = nil }

    func session(forKey key: String?) -> (any AgentSessionHandle)? {
        guard let key, key.hasPrefix(Self.prefix) else { return nil }
        return keys[key]
    }

    /// Whether `key` looks like a script key (known or not): such a key is never anything else.
    static func isScriptKey(_ key: String?) -> Bool { key?.hasPrefix(prefix) == true }

    var count: Int { keys.count }
}

/// (Security audit SEC-G4) Running scripts counted against a limit: each `aere script` child holds one of the bridge's
/// `AgentBridgeLimits.maxConnections` slots for as long as it runs. Every `acquire()` that returned true is paired with
/// one `release()`.
@MainActor
final class AgentScriptSlots {
    let limit: Int
    private(set) var running = 0

    init(limit: Int) { self.limit = limit }

    /// Takes a slot; false (and nothing taken) when `limit` are already running.
    func acquire() -> Bool {
        guard running < limit else { return false }
        running += 1
        return true
    }

    func release() { running = max(0, running - 1) }
}

@MainActor
enum AgentScriptRunner {
    /// (Security audit SEC-G4) At most this many `aere script` children at once, whatever the connections: scripts never
    /// take more than this many of the bridge's slots.
    static let slots = AgentScriptSlots(limit: 64)
    static let busyMessage = "Aere is already running as many scripts as it allows at once; wait for one to finish."

    struct Outcome {
        var output: String
        var errors: String
        var exitCode: Int32
    }

    /// Bytes of the child's stdout / stderr kept (the helper caps its own output at 20,000 characters; this is a
    /// backstop, and a cut says so).
    nonisolated static let maxOutput = 256 * 1024

    /// Runs `code` with the session's rights; the result is the helper's own stdout, stderr and exit code.
    static func run(code: String, timeout: Double, session: any AgentSessionHandle) async -> Outcome {
        guard slots.acquire() else { return Outcome(output: "", errors: busyMessage, exitCode: 1) }
        // Every way out (finished, failed to start, timed out, cancelled) gives the slot back.
        defer { slots.release() }
        guard let socket = AgentBridgeServer.shared.socketPath else {
            return Outcome(output: "", errors: "Aere's agent socket isn't running.", exitCode: 3)
        }
        let limit = min(max(timeout, 1), AgentMCPTools.maxScriptTimeout)
        let key = AgentScriptKeys.shared.issue(for: session)
        defer { AgentScriptKeys.shared.revoke(key) }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("aere-script-" + UUID().uuidString, isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }

        let process = Process()
        process.executableURL = AgentBridgePeerRule.embeddedHelperURL
        process.arguments = ["--socket", socket, "script", "--timeout", String(format: "%g", limit), "-"]
        // A minimal environment: nothing of Aere's own is passed on.
        process.environment = ["AERE_CLIENT_TOKEN": key, "AERE_HELPER_NO_LAUNCH": "1", "HOME": NSHomeDirectory(),
                               "PATH": "/usr/bin:/bin", "TMPDIR": folder.path]
        process.currentDirectoryURL = folder
        let input = Pipe(), output = Pipe(), errors = Pipe()
        process.standardInput = input
        process.standardOutput = output
        process.standardError = errors
        let exited = AgentScriptExit()
        // A child killed by a signal (the backstop, or the call cancelled) reads as -1: "stopped".
        process.terminationHandler = { exited.finish($0.terminationReason == .uncaughtSignal ? -1 : $0.terminationStatus) }
        do {
            try process.run()
        } catch {
            return Outcome(output: "", errors: "Couldn't start the script runner: \(error.localizedDescription)", exitCode: 1)
        }
        // A child that died early leaves a broken pipe: the write fails instead of the signal ending Aere.
        _ = NativeMessagingFraming.ignoreSIGPIPEOnce
        let codeData = Data(code.utf8)
        let writer = input.fileHandleForWriting
        DispatchQueue.global(qos: .userInitiated).async {
            try? writer.write(contentsOf: codeData)
            try? writer.close()
        }
        async let out = Self.read(output.fileHandleForReading)
        async let err = Self.read(errors.fileHandleForReading)
        // The helper stops itself at its limit; this is the backstop (and the caller cancelling the call).
        // (2026-12-18, card waits) Like the helper's own limit, it leaves out the time the session's cards waited on the
        // person (`AgentUserWait`), up to `AgentUserWait.maxExtension`.
        let waitKey = AgentUserWait.key(session: session.id)
        let backstop = Task.detached {
            let started = Date()
            while !Task.isCancelled {
                let (cards, waiting) = await MainActor.run {
                    (min(AgentUserWait.maxExtension, AgentUserWait.shared.seconds([waitKey], from: started)),
                     AgentUserWait.shared.isWaiting([waitKey]))
                }
                let elapsed = Date().timeIntervalSince(started)
                let due = limit + 10 + cards
                if elapsed >= limit + 10 + AgentUserWait.maxExtension || (elapsed >= due && !waiting) { break }
                try? await Task.sleep(for: .seconds(waiting ? 1 : min(max(due - elapsed, 0.2), 5)))
            }
            if !Task.isCancelled, process.isRunning { process.terminate() }
        }
        let status = await withTaskCancellationHandler {
            await exited.status()
        } onCancel: {
            process.terminate()
        }
        backstop.cancel()
        let (outData, errData) = await (out, err)
        func text(_ data: (Data, Bool)) -> String {
            String(decoding: data.0, as: UTF8.self) + (data.1 ? "\n… cut: the script printed too much." : "")
        }
        if status == -1 {
            return Outcome(output: text(outData), errors: "Aere stopped the script (its time limit, or the call was cancelled).", exitCode: 1)
        }
        return Outcome(output: text(outData), errors: text(errData), exitCode: status)
    }

    /// Reads to the end on a thread of its own (blocking reads stay off Swift's cooperative threads); keeps the first
    /// `maxOutput` bytes and drains the rest so the child never blocks on a full pipe.
    nonisolated private static func read(_ handle: FileHandle) async -> (Data, Bool) {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                var data = Data()
                var cut = false
                while true {
                    guard let chunk = try? handle.read(upToCount: 64 * 1024), !chunk.isEmpty else { break }
                    if data.count + chunk.count > maxOutput { cut = true }
                    if data.count < maxOutput { data.append(chunk.prefix(maxOutput - data.count)) }
                }
                continuation.resume(returning: (data, cut))
            }
        }
    }
}

/// The child's exit status, awaited once (the termination handler may run before or after the wait starts).
nonisolated final class AgentScriptExit: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Int32?
    private var waiter: CheckedContinuation<Int32, Never>?

    func finish(_ status: Int32) {
        lock.lock()
        value = status
        let waiting = waiter
        waiter = nil
        lock.unlock()
        waiting?.resume(returning: status)
    }

    func status() async -> Int32 {
        await withCheckedContinuation { continuation in
            lock.lock()
            if let value {
                lock.unlock()
                continuation.resume(returning: value)
            } else {
                waiter = continuation
                lock.unlock()
            }
        }
    }
}
