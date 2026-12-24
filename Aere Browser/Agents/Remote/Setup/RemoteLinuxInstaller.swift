//
//  RemoteLinuxInstaller.swift
//  Aere Browser
//
//  (Linux host, 2026-12-23) Puts Aere's program on a Linux machine, or a newer one in its place (docs/features/linux-host.md):
//  it downloads the one for that machine's processor, checks it against what this Aere knows about it, and hands it over with
//  the person's own `ssh`. This Mac is let in with the same step.
//

import AereAgentKit
import CryptoKit
import Foundation
import os

@MainActor
enum RemoteLinuxInstaller {
    /// The programs that go with this Aere (tools/linux-host.sh prints it for a release). With an empty list Linux machines
    /// aren't offered anywhere.
    private static let released = RemoteLinux.Programs(version: "", files: [:])

    /// (Dev) A folder with `aere-x86_64.gz` and `aere-aarch64.gz`, to try programs that aren't released.
    static let folderKey = "aere.machines.linuxPrograms"
    /// (Tests) Instead of all of it: what went wrong, or nil.
    static var override: ((RemoteMachine) async -> String?)?
    /// (Tests) Instead of asking the machine.
    static var runsLinuxOverride: ((RemoteMachine) -> Bool)?

    private static var folder: URL? {
        guard AereBuildIdentity.current.isDev, let path = AereSettings.shared.defaults.string(forKey: folderKey), path.hasPrefix("/") else { return nil }
        return URL(fileURLWithPath: path, isDirectory: true)
    }

    static var isOffered: Bool { override != nil || folder != nil || released.version == RemoteLinux.version && !released.files.isEmpty }

    /// That machine runs another version than the one this Aere has for it.
    static func isOld(_ version: String?) -> Bool {
        guard isOffered, let version, let there = Int(version), let here = Int(RemoteLinux.version) else { return false }
        return there < here
    }

    /// Asks a machine that hasn't said what it is.
    static func runsLinux(_ machine: RemoteMachine) async -> Bool {
        if let runsLinuxOverride { return runsLinuxOverride(machine) }
        guard isOffered, override == nil, RemoteMachines.pipeOverride == nil, let target = machine.address.flatMap({ RemoteTarget($0) }) else { return false }
        return await RemoteLinux.processor(inAnswer: run(RemoteLinux.askArguments(for: target), input: nil, seconds: 40).output) != nil
    }

    /// Nil: it is there, and lets this Mac in. Otherwise why not, in words. A cancelled task ends what runs, and leaves nothing half there.
    static func install(on machine: RemoteMachine) async -> String? {
        if let override { return await override(machine) }
        let name = machine.name
        guard let target = machine.address.flatMap({ RemoteTarget($0) }) else { return "Aere can put its program only on a machine you reach with your own SSH." }
        guard let identity = await RemoteMac.identity(), let install = RemoteLinux.installArguments(for: target, device: identity.id, name: RemoteMac.name) else {
            return "Aere couldn\u{2019}t read your keychain. Unlock it and try again."
        }
        let asked = await run(RemoteLinux.askArguments(for: target), input: nil, seconds: 40)
        guard let processor = RemoteLinux.processor(inAnswer: asked.output) else {
            return asked.status == 0 ? "\(name) doesn\u{2019}t run Linux." : words(for: asked, name: name)
        }
        let packed: URL, isOurs: Bool
        if let folder {
            packed = folder.appendingPathComponent("aere-\(processor).gz")
            isOurs = false
            guard FileManager.default.fileExists(atPath: packed.path) else { return "There is no \(packed.lastPathComponent) in \(folder.path)." }
        } else {
            guard let file = released.file(for: processor) else { return "Aere has no program for this machine\u{2019}s processor (\(processor)) yet." }
            guard let got = await download(file) else { return "The download didn\u{2019}t work. Check this Mac\u{2019}s internet connection and try again." }
            packed = got
            isOurs = true
        }
        defer { if isOurs { try? FileManager.default.removeItem(at: packed) } }
        guard !Task.isCancelled else { return "Stopped." }
        let done = await run(install, input: packed, seconds: 600)
        guard done.status != 0 else { return nil }
        switch RemoteLinux.InstallProblem(rawValue: done.status) {
        case .notWritten: return "Aere couldn\u{2019}t write into your home folder on \(name). Is its disk full?"
        case .doesNotRun: return "Aere\u{2019}s program doesn\u{2019}t run on this Linux."
        case .notStarted:
            let said = done.errors.split(whereSeparator: \.isNewline).last.map { String($0.prefix(200)) }
            return "Aere is on \(name) now, but it didn\u{2019}t start." + (said.map { " It said: \($0)" } ?? "")
        case nil: return words(for: done, name: name)
        }
    }

    private static func words(for answer: Answer, name: String) -> String {
        if answer.isLate { return "\(name) took too long to answer. The connection may be very slow. Try again." }
        return RemoteTroubleText(RemoteTrouble(exitCode: answer.status, errorText: answer.errors, wasConnected: false), name: name, usesOwnKey: false, isLinux: true, isInGuide: true).detail
    }

    /// A file of Aere's own to be removed after use. Nil: it didn't come, or isn't what it should be.
    private static func download(_ file: RemoteLinux.Programs.File) async -> URL? {
        guard file.url.scheme == "https" else { return nil }
        let session = URLSession(configuration: .ephemeral)
        defer { session.finishTasksAndInvalidate() }
        guard let (place, answer) = try? await session.download(from: file.url) else { return nil }
        guard (answer as? HTTPURLResponse)?.statusCode == 200, await isWhole(place, file) else {
            try? FileManager.default.removeItem(at: place)
            return nil
        }
        return place
    }

    /// Off the main thread: some twenty-five megabytes.
    nonisolated private static func isWhole(_ place: URL, _ file: RemoteLinux.Programs.File) async -> Bool {
        await Task.detached {
            guard let data = try? Data(contentsOf: place), data.count == file.bytes else { return false }
            return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() == file.sha256
        }.value
    }

    // MARK: ssh

    private struct Answer: Sendable {
        var status: Int32
        var output = ""
        var errors = ""
        /// It was ended because it took too long.
        var isLate = false
    }

    /// The `ssh` that runs, for whoever wants it ended.
    private final class Running: @unchecked Sendable {
        private let lock = NSLock()
        private var process: Process?
        private var isOver = false
        private(set) var isLate = false

        /// False: it was ended before it started.
        func start(_ process: Process) -> Bool {
            lock.withLock {
                guard !isOver, (try? process.run()) != nil else { return false }
                self.process = process
                return true
            }
        }
        func end(isLate: Bool) {
            lock.withLock {
                guard !isOver else { return }
                isOver = true
                self.isLate = isLate
                process?.terminate()
            }
        }
        /// It ended by itself.
        func done() { lock.withLock { isOver = true } }
    }

    private static func run(_ arguments: [String], input: URL?, seconds: TimeInterval) async -> Answer {
        let environment = RemoteSSHPipe.environment()
        let running = Running()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                DispatchQueue.global(qos: .userInitiated).async {
                    continuation.resume(returning: runNow(arguments, input: input, environment: environment, seconds: seconds, running))
                }
            }
        } onCancel: {
            running.end(isLate: false)
        }
    }

    nonisolated private static func runNow(_ arguments: [String], input: URL?, environment: [String: String], seconds: TimeInterval, _ running: Running) -> Answer {
        let process = Process(), output = Pipe(), errors = Pipe()
        process.executableURL = URL(fileURLWithPath: RemoteSSH.program)
        process.arguments = arguments
        process.environment = environment
        process.standardOutput = output
        process.standardError = errors
        if let input {
            guard let handle = try? FileHandle(forReadingFrom: input) else { return Answer(status: RemoteLinux.InstallProblem.notWritten.rawValue) }
            process.standardInput = handle
        } else {
            process.standardInput = FileHandle.nullDevice
        }
        guard running.start(process) else { return Answer(status: 255, errors: "ssh didn\u{2019}t start") }
        let late = DispatchWorkItem { running.end(isLate: true) }
        DispatchQueue.global().asyncAfter(deadline: .now() + seconds, execute: late)
        let said = OSAllocatedUnfairLock(initialState: Data())
        let reading = DispatchGroup()
        reading.enter()
        DispatchQueue.global(qos: .utility).async {
            let data = errors.fileHandleForReading.readDataToEndOfFile()
            said.withLock { $0 = data }
            reading.leave()
        }
        let text = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        reading.wait()
        process.waitUntilExit()
        running.done()
        late.cancel()
        return Answer(status: process.terminationReason == .exit ? process.terminationStatus : 255, output: text, errors: String(decoding: said.withLock { $0 }, as: UTF8.self),
                      isLate: running.isLate)
    }
}

extension RemoteTrouble {
    /// A newer or a first program of Aere's helps: the machine runs Linux.
    func isForLinux(_ machine: RemoteMachine) -> Bool {
        isAereMissingOnLinux || machine.isLinux == true && (self == .aereMissing || self == .hostNeedsUpdate)
    }
}
