//
//  HelperSocket.swift
//  aere
//
//  (M18 Phase 3) The helper's side of the app's Unix socket: where it is, connecting (starting Aere hidden once when
//  nothing listens), newline-delimited JSON frames, and the name of the program that ran the helper. No app types: the
//  helper only relays.
//

import AereAgentKit
import AppKit
import Darwin
import Foundation

nonisolated enum HelperEnvironment {
    static var values: [String: String] { ProcessInfo.processInfo.environment }

    /// The agent's Connect key (`AERE_CLIENT_TOKEN`), taken by `takeClientToken()` at start.
    nonisolated(unsafe) private(set) static var clientToken: String?

    /// Reads `AERE_CLIENT_TOKEN` (the key, or "file:" and where it is, `AgentKeyFile`) and removes it from this process's
    /// environment (a launcher or anything else this helper starts never sees it). Never printed. A key file that can't be
    /// read is no key: Aere then asks the person, and this says why.
    static func takeClientToken() {
        if let value = getenv("AERE_CLIENT_TOKEN") {
            let setting = String(cString: value)
            let token = AgentKeyFile.key(from: setting) ?? ""
            if token.isEmpty, AgentKeyFile.path(in: setting) != nil {
                fputs("aere: this agent's key can't be read. Connect the agent again in Aere, Settings > AI Agents.\n", stderr)
            }
            clientToken = token.isEmpty ? nil : String(token.prefix(200))
        }
        unsetenv("AERE_CLIENT_TOKEN")
    }

    /// The app bundle this helper is embedded in: `<app>/Contents/Helpers/aere` → `<app>`.
    static var appURL: URL {
        let executable = URL(fileURLWithPath: CommandLine.arguments[0]).resolvingSymlinksInPath()
        let resolved = Bundle.main.executableURL?.resolvingSymlinksInPath() ?? executable
        return resolved.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    }

    /// The socket: `--socket <path>`, else `AERE_SOCKET`, else the app's own rule (its Info.plist's flavor and slot,
    /// mirrored from `AereBuildIdentity.storageFolderName`, then `AgentSocketPath.resolve`).
    static func socketPath(override: String?) -> String {
        if let override, !override.isEmpty { return override }
        if let fromEnvironment = values["AERE_SOCKET"], !fromEnvironment.isEmpty { return fromEnvironment }
        let info = NSDictionary(contentsOf: appURL.appendingPathComponent("Contents/Info.plist")) as? [String: Any] ?? [:]
        let identifier = info["CFBundleIdentifier"] as? String ?? "com.sanskarthapa.Aere-Browser"
        let declared = (info["AereBuildFlavor"] as? String)?.lowercased()
        let isDev = declared.map { $0 == "dev" } ?? (identifier != "com.sanskarthapa.Aere-Browser")
        let suffix = info["AereBundleSuffix"] as? String ?? ""
        let folder: String
        if !isDev {
            folder = "Aere Browser"
        } else if AgentSocketPath.isSafeSuffix(suffix), suffix.count > 1 {
            folder = "Aere Browser Dev \(suffix.dropFirst())"
        } else {
            folder = "Aere Browser Dev"
        }
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
        return AgentSocketPath.resolve(storageRoot: appSupport.appendingPathComponent(folder, isDirectory: true))
    }

    /// The name of the program that started the helper ("claude", "zsh", …).
    static func parentName() -> String {
        let parent = getppid()
        var buffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        if proc_pidpath(parent, &buffer, UInt32(buffer.count)) > 0 {
            let path = String(cString: buffer)
            let name = (path as NSString).lastPathComponent
            if !name.isEmpty { return name }
        }
        return "shell"
    }
}

nonisolated enum HelperSocket {
    enum ConnectFailure: Error { case unreachable(Int32), other(Int32) }

    static func connect(_ path: String) -> Result<Int32, ConnectFailure> {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return .failure(.other(errno)) }
        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        guard bytes.count < MemoryLayout.size(ofValue: address.sun_path) else {
            close(fd)
            return .failure(.other(ENAMETOOLONG))
        }
        withUnsafeMutableBytes(of: &address.sun_path) { raw in
            for (index, byte) in bytes.enumerated() { raw[index] = byte }
            raw[bytes.count] = 0
        }
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        let result = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        if result == 0 {
            // (Security audit 2026-12-12, BR-2) The hello carries the agent's key: only send it to a listener run by this
            // user (a socket in a shared folder, e.g. the /private/tmp fallback or an `AERE_SOCKET` there, could be
            // another user's).
            var uid: uid_t = 0
            var gid: gid_t = 0
            guard getpeereid(fd, &uid, &gid) == 0, uid == getuid() else {
                close(fd)
                return .failure(.other(EPERM))
            }
            return .success(fd)
        }
        let code = errno
        close(fd)
        return [ENOENT, ECONNREFUSED, ENOTSOCK].contains(code) ? .failure(.unreachable(code)) : .failure(.other(code))
    }

    /// Connects; when nothing listens, starts Aere hidden once (unless `AERE_HELPER_NO_LAUNCH=1`) and retries every
    /// 100 ms for up to 20 s (`AERE_HELPER_CONNECT_TIMEOUT` seconds). nil = unreachable.
    static func connectOrLaunch(_ path: String) -> Int32? {
        switch connect(path) {
        case .success(let fd): return fd
        case .failure(.other): return nil
        case .failure(.unreachable): break
        }
        let environment = HelperEnvironment.values
        guard environment["AERE_HELPER_NO_LAUNCH"] != "1" else { return nil }
        launchApp()
        let timeout = environment["AERE_HELPER_CONNECT_TIMEOUT"].flatMap(Double.init) ?? 20
        let deadline = Date().addingTimeInterval(max(0, timeout))
        while Date() < deadline {
            usleep(100_000)
            if case .success(let fd) = connect(path) { return fd }
        }
        return nil
    }

    /// Starts the app this helper belongs to without bringing it forward. Debug builds only: `AERE_HELPER_LAUNCHER=
    /// <executable>` runs that program with the app's path instead (tests; never the real app). Release builds don't
    /// have it, so a signed helper never runs a program named by its environment (#1667).
    static func launchApp() {
        let app = HelperEnvironment.appURL
        #if DEBUG
        if let launcher = HelperEnvironment.values["AERE_HELPER_LAUNCHER"], !launcher.isEmpty {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: launcher)
            process.arguments = [app.path]
            do {
                try process.run()
                process.waitUntilExit()
            } catch {
                FileHandle.standardError.write(Data("aere: couldn't run the launcher: \(error.localizedDescription)\n".utf8))
            }
            return
        }
        #endif
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = false
        configuration.hides = true
        configuration.addsToRecentItems = false
        let done = DispatchSemaphore(value: 0)
        NSWorkspace.shared.openApplication(at: app, configuration: configuration) { _, _ in done.signal() }
        _ = done.wait(timeout: .now() + 10)
    }

    static func write(_ fd: Int32, _ data: Data) -> Bool {
        data.withUnsafeBytes { raw in
            var offset = 0
            while offset < raw.count {
                let written = Darwin.write(fd, raw.baseAddress! + offset, raw.count - offset)
                if written < 0 {
                    if errno == EINTR { continue }
                    return false
                }
                offset += written
            }
            return true
        }
    }

    static func writeLine(_ fd: Int32, _ object: [String: Any]) -> Bool {
        guard var data = try? JSONSerialization.data(withJSONObject: object, options: [.withoutEscapingSlashes]) else { return false }
        data.append(0x0A)
        return write(fd, data)
    }
}

/// Reads newline-delimited lines from a descriptor, keeping what came after the last line.
nonisolated final class HelperLineReader {
    let fd: Int32
    private(set) var buffer = Data()
    /// (Review round 2026-12-11, #1701) Bytes of `buffer` already searched for a newline: a long line (a screenshot's
    /// base64) is scanned once, not again from its start after every chunk; one read buffer is reused.
    private var scanned = 0
    private var chunk = [UInt8](repeating: 0, count: 64 * 1024)

    init(fd: Int32) { self.fd = fd }

    /// The next line without its newline, or nil at end of file.
    func nextLine(limit: Int = 96 * 1024 * 1024) -> Data? {
        while true {
            let from = buffer.index(buffer.startIndex, offsetBy: scanned)
            if let newline = buffer[from...].firstIndex(of: 0x0A) {
                let line = Data(buffer[buffer.startIndex..<newline])
                buffer.removeSubrange(buffer.startIndex...newline)
                scanned = 0
                return line
            }
            scanned = buffer.count
            guard buffer.count <= limit else { return nil }
            let count = chunk.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress, $0.count) }
            if count < 0, errno == EINTR { continue }
            guard count > 0 else { return nil }
            buffer.append(contentsOf: chunk[0..<count])
        }
    }

    /// Takes what was read past the last line.
    func takeRemainder() -> Data {
        defer { buffer.removeAll(); scanned = 0 }
        return buffer
    }
}
