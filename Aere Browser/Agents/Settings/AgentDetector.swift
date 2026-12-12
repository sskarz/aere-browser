//
//  AgentDetector.swift
//  Aere Browser
//
//  (M18 Phase 4, settings-ui) Finds the coding-agent programs on this Mac for Settings ▸ Agents ▸ Installed agents:
//  `claude`, `codex`, `agy` (Antigravity), `copilot`, `claude-agent-acp`, `codex-acp`.
//
//  A Finder-launched app has launchd's short PATH, not the one the user's terminal has, so the search path is read from
//  the user's LOGIN shell (`$SHELL -l -c 'printf "%s\n" "$PATH"'`, ≤ 5 s, killed after). Each program found is run once
//  with `--version` (≤ 3 s, killed after; a program that hangs is still "found", just without a version). Everything
//  (Antigravity, beta 21) The folders installers put programs in (`~/.local/bin`, Homebrew's bin) are searched AFTER the
//  login PATH too (`alsoSearched`): zsh's login shell (`-l -c`) never reads ~/.zshrc, so a PATH line an installer added
//  only there was invisible, and Aere said a program the person had installed "isn't on this Mac".
//  Everything runs off the main actor, the child processes write to a temp file (not a pipe: a grandchild that outlives its parent
//  can't keep us waiting), and nothing here is called while the master switch is off (the page decides).
//
//  Tests inject the shell, HOME, extra environment and timeouts (`Environment`) and read `launchCount` to prove that no
//  process starts while agents are off.
//

import Darwin
import Foundation
import os

nonisolated struct AgentDetectedProgram: Sendable, Equatable {
    /// The program's name on PATH (`claude`, …).
    var name: String
    /// Where it resolved, nil when it isn't on the search path.
    var path: String?
    /// The first line of `--version`, nil when not asked, failed or timed out.
    var version: String?
    /// `--version` ran past its timeout and was killed.
    var versionTimedOut: Bool

    var isFound: Bool { path != nil }
}

nonisolated struct AgentDetection: Sendable, Equatable {
    var programs: [AgentDetectedProgram]
    /// The PATH the login shell reported, nil when the shell failed.
    var loginPath: String?
    /// Why the login shell's PATH could not be read (the fallback folders were searched instead), or nil.
    var shellProblem: String?

    func program(_ name: String) -> AgentDetectedProgram? { programs.first { $0.name == name } }
}

nonisolated enum AgentDetector {
    static let programNames = ["claude", "codex", AgentAntigravityRuntime.programName, "copilot", "claude-agent-acp", "codex-acp"]

    struct Environment: Sendable {
        /// The login shell's path; nil → `$SHELL`, else /bin/zsh.
        var shell: String?
        var home: String
        /// Added to the environment of the shell and of the programs (tests pass their fake PATH here).
        var extra: [String: String] = [:]
        var shellTimeout: TimeInterval = 5
        var versionTimeout: TimeInterval = 3
        var checksVersions = true
        /// Searched when the login shell can't be read.
        var fallbackDirectories: [String]
        /// Searched after the login PATH (or the fallback folders): where installers put programs even when the login
        /// shell's PATH doesn't list them.
        var alsoSearched: [String] = []

        /// The real environment (never used under the XCTest host: see `AgentSettingsHooks.detectorEnvironment`).
        static func current() -> Environment {
            let home = NSHomeDirectory()
            return Environment(shell: ProcessInfo.processInfo.environment["SHELL"], home: home,
                               fallbackDirectories: ["/opt/homebrew/bin", "/usr/local/bin", home + "/.local/bin"],
                               alsoSearched: AgentAntigravityRuntime.knownDirectories(home: home)
                                   + [home + "/.npm-global/bin", home + "/.bun/bin", home + "/.volta/bin", home + "/bin"])
        }
    }

    struct RunResult: Sendable {
        var status: Int32?
        var output: String
        var timedOut: Bool
        var launchError: String?
    }

    private static let launches = OSAllocatedUnfairLock(initialState: 0)
    /// How many child processes detection started since launch (tests: nothing starts while agents are off).
    static var launchCount: Int { launches.withLock { $0 } }

    // MARK: Detection

    static func detect(_ environment: Environment) async -> AgentDetection {
        let (loginPath, problem) = await readLoginPath(environment)
        let searchPath = Self.searchPath(loginPath: loginPath, environment)
        let resolved = programNames.map { ($0, resolve($0, inPath: searchPath)) }
        var programs: [AgentDetectedProgram] = []
        await withTaskGroup(of: (Int, AgentDetectedProgram).self) { group in
            for (index, entry) in resolved.enumerated() {
                let (name, path) = entry
                group.addTask {
                    guard let path else { return (index, AgentDetectedProgram(name: name, path: nil, version: nil, versionTimedOut: false)) }
                    guard environment.checksVersions else {
                        return (index, AgentDetectedProgram(name: name, path: path, version: nil, versionTimedOut: false))
                    }
                    var env = baseEnvironment(environment)
                    env["PATH"] = searchPath
                    let result = await run(path, ["--version"], environment: env, timeout: environment.versionTimeout)
                    let line = result.status == 0 ? firstLine(result.output) : nil
                    return (index, AgentDetectedProgram(name: name, path: path, version: line, versionTimedOut: result.timedOut))
                }
            }
            var collected: [(Int, AgentDetectedProgram)] = []
            for await item in group { collected.append(item) }
            programs = collected.sorted { $0.0 < $1.0 }.map(\.1)
        }
        return AgentDetection(programs: programs, loginPath: loginPath, shellProblem: problem)
    }

    /// The login PATH (else the fallback folders), then `alsoSearched` folders it doesn't already list.
    static func searchPath(loginPath: String?, _ environment: Environment) -> String {
        var parts = (loginPath ?? environment.fallbackDirectories.joined(separator: ":")).split(separator: ":").map(String.init)
        for directory in environment.alsoSearched where !parts.contains(directory) { parts.append(directory) }
        return parts.joined(separator: ":")
    }

    /// `$SHELL -l -c 'printf "%s\n" "$PATH"'`: the last non-empty line, or the reason it failed.
    static func readLoginPath(_ environment: Environment) async -> (String?, String?) {
        let shell = environment.shell.flatMap { $0.isEmpty ? nil : $0 } ?? "/bin/zsh"
        let result = await run(shell, ["-l", "-c", "printf '%s\\n' \"$PATH\""], environment: baseEnvironment(environment),
                               timeout: environment.shellTimeout, keepsTail: true)
        if let error = result.launchError { return (nil, "Couldn't start your shell (\(error)).") }
        if result.timedOut { return (nil, "Your shell took too long to start.") }
        guard result.status == 0 else { return (nil, "Your shell exited with status \(result.status ?? -1).") }
        let line = result.output.split(whereSeparator: \.isNewline).map(String.init)
            .last { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        guard let line else { return (nil, "Your shell didn't print a PATH.") }
        return (line.trimmingCharacters(in: .whitespaces), nil)
    }

    /// The first executable regular file called `name` in the colon-separated `path` (absolute entries only).
    static func resolve(_ name: String, inPath path: String) -> String? {
        let manager = FileManager.default
        for directory in path.split(separator: ":") where directory.hasPrefix("/") {
            let candidate = (String(directory) as NSString).appendingPathComponent(name)
            var isDirectory: ObjCBool = false
            if manager.fileExists(atPath: candidate, isDirectory: &isDirectory), !isDirectory.boolValue,
               manager.isExecutableFile(atPath: candidate) {
                return candidate
            }
        }
        return nil
    }

    private static func baseEnvironment(_ environment: Environment) -> [String: String] {
        var env = ["HOME": environment.home, "PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "TERM": "dumb"]
        let process = ProcessInfo.processInfo.environment
        for key in ["USER", "LOGNAME", "LANG"] { if let value = process[key] { env[key] = value } }
        for (key, value) in environment.extra { env[key] = value }
        return env
    }

    private static func firstLine(_ text: String) -> String? {
        // Control characters (a program's colour codes) and bidi / zero-width marks never reach a label.
        guard let line = text.split(whereSeparator: \.isNewline).map({ sanitized($0) })
            .first(where: { !$0.isEmpty }) else { return nil }
        return String(line.prefix(80))
    }

    private static func sanitized(_ line: Substring) -> String {
        // Colour / cursor escape sequences first (their letters would otherwise stay behind), then any control character.
        let plain = String(line).replacingOccurrences(of: "\u{1B}\\[[0-9;?]*[ -/]*[@-~]", with: "", options: .regularExpression)
        let scalars = plain.unicodeScalars.filter { scalar in
            let category = scalar.properties.generalCategory
            return !(category == .control || category == .format || category == .lineSeparator || category == .paragraphSeparator)
        }
        return String(String.UnicodeScalarView(scalars)).trimmingCharacters(in: .whitespaces)
    }

    // MARK: Running a program with a deadline

    static func run(_ executable: String, _ arguments: [String], environment: [String: String],
                    timeout: TimeInterval, keepsTail: Bool = false, includeErrors: Bool = false) async -> RunResult {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                continuation.resume(returning: runBlocking(executable, arguments, environment: environment, timeout: timeout,
                                                           keepsTail: keepsTail, includeErrors: includeErrors))
            }
        }
    }

    private static func runBlocking(_ executable: String, _ arguments: [String], environment: [String: String],
                                    timeout: TimeInterval, keepsTail: Bool, includeErrors: Bool) -> RunResult {
        launches.withLock { $0 += 1 }
        let outURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("aere-agent-detect-\(UUID().uuidString).txt")
        guard FileManager.default.createFile(atPath: outURL.path, contents: nil, attributes: [.posixPermissions: 0o600]),
              let out = try? FileHandle(forWritingTo: outURL) else {
            return RunResult(status: nil, output: "", timedOut: false, launchError: "no temporary file")
        }
        defer { try? FileManager.default.removeItem(at: outURL) }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.environment = environment
        process.standardOutput = out
        // (Agent adapter setup) npm says why it failed on stderr; detection never wants it.
        process.standardError = includeErrors ? out : FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        let finished = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in finished.signal() }
        do { try process.run() } catch {
            try? out.close()
            return RunResult(status: nil, output: "", timedOut: false, launchError: (error as NSError).localizedDescription)
        }
        var timedOut = false
        if finished.wait(timeout: .now() + timeout) == .timedOut {
            timedOut = true
            process.terminate()
            if finished.wait(timeout: .now() + 0.5) == .timedOut {
                kill(process.processIdentifier, SIGKILL)
                _ = finished.wait(timeout: .now() + 1)
            }
        }
        try? out.close()
        let data = (try? Data(contentsOf: outURL, options: .mappedIfSafe)) ?? Data()
        // A version is the first line (head); the shell's PATH is its LAST line, so a long rc-file banner or PATH keeps the tail.
        let text = String(decoding: keepsTail ? data.suffix(1_048_576) : data.prefix(65_536), as: UTF8.self)
        return RunResult(status: timedOut ? nil : process.terminationStatus, output: text, timedOut: timedOut, launchError: nil)
    }
}
