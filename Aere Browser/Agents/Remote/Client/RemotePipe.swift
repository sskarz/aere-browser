//
//  RemotePipe.swift
//  Aere Browser
//
//  (Your Machines, step 1, 2026-12-22) The line to another Mac: one `ssh` process, lines in and out. `ssh` is macOS's own;
//  Aere passes it no password and answers none of its questions (`RemoteSSH`).
//

import AereAgentKit
import Darwin
import Foundation

@MainActor
protocol RemotePipe: AnyObject {
    var onLine: ((Data) -> Void)? { get set }
    /// Something on `ssh`'s error output, while it still runs: all of it so far.
    var onErrorText: ((String) -> Void)? { get set }
    /// Once, when it is over. Not after `close()`.
    var onEnd: ((_ exitCode: Int32, _ errorText: String) -> Void)? { get set }
    func start()
    /// `line` without its newline.
    func send(_ line: Data)
    func close()
}

@MainActor
final class RemoteSSHPipe: RemotePipe {
    var onLine: ((Data) -> Void)?
    var onErrorText: ((String) -> Void)?
    var onEnd: ((Int32, String) -> Void)?

    private let process = Process()
    private let input = Pipe(), output = Pipe(), errors = Pipe()
    private let writing = DispatchQueue(label: "com.sanskarthapa.AereBrowser.machine-writing", qos: .userInitiated)
    private let reading = DispatchQueue(label: "com.sanskarthapa.AereBrowser.machine-reading", qos: .userInitiated)
    private var errorText = ""
    private var isOver = false
    private static let maxErrorText = 16_000

    init(arguments: [String]) {
        process.executableURL = URL(fileURLWithPath: RemoteSSH.program)
        process.arguments = arguments
        process.standardInput = input
        process.standardOutput = output
        process.standardError = errors
    }

    func start() {
        process.environment = Self.environment()
        // Writing to an `ssh` that is gone is an error here, not a signal that ends Aere.
        _ = fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        do { try process.run() } catch { return end(255, "ssh didn\u{2019}t start") }
        let out = output.fileHandleForReading, err = errors.fileHandleForReading, process = process
        let reads = DispatchGroup()
        reads.enter()
        reading.async { [weak self] in
            Self.readLines(out) { line in DispatchQueue.main.async { MainActor.assumeIsolated { self?.take(line) } } }
            reads.leave()
        }
        reads.enter()
        DispatchQueue.global(qos: .utility).async { [weak self] in
            while let data = try? err.read(upToCount: 4_096), !data.isEmpty {
                let text = String(decoding: data, as: UTF8.self)
                DispatchQueue.main.async { MainActor.assumeIsolated { self?.takeError(text) } }
            }
            reads.leave()
        }
        // After both are read to their end, so the last line and the reason are in before the end is said.
        reads.notify(queue: .global(qos: .userInitiated)) { [weak self] in
            process.waitUntilExit()
            let code = process.terminationReason == .exit ? process.terminationStatus : 255
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.end(code, nil) } }
        }
    }

    nonisolated private static func readLines(_ handle: FileHandle, _ take: (Data) -> Void) {
        var rest = Data()
        while true {
            var chunk = [UInt8](repeating: 0, count: 64 * 1024)
            let count = chunk.withUnsafeMutableBytes { Darwin.read(handle.fileDescriptor, $0.baseAddress, $0.count) }
            if count < 0, errno == EINTR { continue }
            guard count > 0 else { return }
            var from = 0
            for index in 0..<count where chunk[index] == 0x0A {
                rest.append(contentsOf: chunk[from..<index])
                if !rest.isEmpty, rest.count <= RemoteWire.maxLineBytes { take(rest) }
                rest = Data()
                from = index + 1
            }
            // A line that never ends isn't kept: only that it was too long.
            if rest.count <= RemoteWire.maxLineBytes { rest.append(contentsOf: chunk[from..<count]) }
        }
    }

    private func take(_ line: Data) {
        guard !isOver else { return }
        onLine?(line)
    }

    private func takeError(_ text: String) {
        guard !isOver, errorText.count < Self.maxErrorText else { return }
        errorText += text
        onErrorText?(errorText)
    }

    func send(_ line: Data) {
        guard !isOver else { return }
        let handle = input.fileHandleForWriting
        // A failed write is followed by the end of its output, which says it all.
        writing.async { try? handle.write(contentsOf: line + Data([0x0A])) }
    }

    func close() {
        guard !isOver else { return }
        isOver = true
        let handle = input.fileHandleForWriting, process = process
        writing.async { try? handle.close() }
        // `process.isRunning` first: a process that never started can't be ended.
        if process.isRunning { process.terminate() }
    }

    /// Aere's own, with the person's SSH agent (1Password's, say) where their shell names another one, once Aere has read it.
    private static func environment() -> [String: String] {
        var environment = AgentDetector.appEnvironment()
        for key in ["SSH_AUTH_SOCK", "PATH"] { if let value = AgentWorktrees.loginEnvironment?[key] { environment[key] = value } }
        return environment
    }

    private func end(_ code: Int32, _ text: String?) {
        guard !isOver else { return }
        isOver = true
        onEnd?(code, text ?? errorText)
    }
}
