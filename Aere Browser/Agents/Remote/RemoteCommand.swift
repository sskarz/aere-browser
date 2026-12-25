//
//  RemoteCommand.swift
//  Aere Browser
//
//  (Your Machines, step 1, 2026-12-22) Runs one of macOS's or Tailscale's own command line tools and reads what it says,
//  off the main thread, for at most a few seconds.
//

import Darwin
import Foundation

nonisolated enum RemoteCommand {
    struct Answer: Sendable {
        var status: Int32
        var output: Data
        var text: String { String(decoding: output, as: UTF8.self) }
    }

    /// Nil: it isn't there, or took too long.
    static func run(_ path: String, _ arguments: [String], environment: [String: String] = [:], timeout: TimeInterval = 5) async -> Answer? {
        guard FileManager.default.isExecutableFile(atPath: path) else { return nil }
        return await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let process = Process()
                process.executableURL = URL(fileURLWithPath: path)
                process.arguments = arguments
                process.environment = ProcessInfo.processInfo.environment.merging(environment) { _, new in new }
                let pipe = Pipe()
                process.standardOutput = pipe
                process.standardError = FileHandle.nullDevice
                process.standardInput = FileHandle.nullDevice
                guard (try? process.run()) != nil else { return continuation.resume(returning: nil) }
                let late = DispatchWorkItem {
                    process.terminate()
                    // One that hangs may not hear that.
                    DispatchQueue.global().asyncAfter(deadline: .now() + 1) { if process.isRunning { kill(process.processIdentifier, SIGKILL) } }
                }
                DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: late)
                let output = pipe.fileHandleForReading.readDataToEndOfFile()
                process.waitUntilExit()
                late.cancel()
                continuation.resume(returning: process.terminationReason == .exit ? Answer(status: process.terminationStatus, output: output) : nil)
            }
        }
    }

    /// Tailscale's command line tool: its own, or the app's program asked to act as one.
    static func tailscale(_ arguments: [String]) async -> Answer? {
        var said: Answer?
        for path in ["/usr/local/bin/tailscale", "/opt/homebrew/bin/tailscale", "/Applications/Tailscale.app/Contents/MacOS/Tailscale"] {
            guard let answer = await run(path, arguments, environment: ["TAILSCALE_BE_CLI": "1"]) else { continue }
            if answer.status == 0 { return answer }
            // One that was left from an earlier install finds nothing it could ask, and the app's own does.
            said = said ?? answer
        }
        return said
    }
}
