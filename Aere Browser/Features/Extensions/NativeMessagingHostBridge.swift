//
//  NativeMessagingHostBridge.swift
//  Aere Browser
//
//  Permission-gated macOS NativeMessagingHosts stdio bridge for `chrome.runtime.sendNativeMessage`
//  and `chrome.runtime.connectNative`. Only extensions that declared `"nativeMessaging"` in their
//  original manifest AND received user approval can talk to host executables declared in
//  `NativeMessagingHosts/<host>.json` whose `allowed_origins` authorizes the extension.
//
//  (Fix round 2026-12-08, #930–#933)
//    • Identity: a host manifest trusts `chrome-extension://<id>/`. Only an id the extension can PROVE matches it:
//      a Chrome Web Store install (signature checked against the requested id) or a CRX3 file whose developer
//      signature verified (`ExtensionManager.verifiedChromeExtensionID(of:)`). A zip/xpi's Gecko id, a manifest `key`
//      or an AMO slug never do. Aere's own per-install origins (`webkit-extension://<record id>/`,
//      `chrome-extension://<record id>/`) match too: only a host written for this very install lists them.
//      `allowed_extensions` (Firefox's ids) is not read: Aere doesn't search Firefox's host folders.
//    • Launch: argv[1] is the caller's origin, as Chrome passes it (argv[0] is the program); hosts check it.
//    • Consent: the first time an extension wants a given host, an in-window card names the program and its path
//      and asks; the answer is remembered per extension and host as `nativeMessaging:<host>` in the record.
//

import Foundation
import os
import WebKit

nonisolated struct NativeMessagingHostManifest: Sendable, Equatable {
    var name: String
    var executableURL: URL
    var allowedOrigins: [String]
    var allowedExtensions: [String]
    /// The allowed origin that matched the caller: passed to the host as argv[1] (as Chrome does).
    var callerOrigin: String = ""
}

nonisolated enum NativeMessagingError: LocalizedError, Equatable {
    case permissionDenied
    case invalidHostName
    case hostNotFound(String)
    case invalidHostManifest(String)
    case originNotAllowed
    case invalidMessage(String)
    case hostTimedOut
    case hostExited(String)
    case consentDenied(String)
    case consentUnavailable

    var errorDescription: String? {
        switch self {
        case .permissionDenied:
            "Native messaging permission was not declared or granted for this extension."
        case .invalidHostName:
            "Invalid native messaging host name."
        case .hostNotFound(let name):
            "Specified native messaging host not found: \(name)."
        case .invalidHostManifest(let reason):
            "Native messaging host manifest is invalid: \(reason)"
        case .originNotAllowed:
            "Access to the specified native messaging host is forbidden."
        case .invalidMessage(let reason):
            "Native messaging payload error: \(reason)"
        case .hostTimedOut:
            "Native messaging host timed out."
        case .hostExited(let reason):
            "Native messaging host exited: \(reason)"
        case .consentDenied(let name):
            "Running the native messaging host \(name) wasn't allowed."
        case .consentUnavailable:
            "There's no window to ask whether the native messaging host may run."
        }
    }
}

nonisolated enum NativeMessagingFraming {
    static let maxRequestBytes = 64 * 1024 * 1024
    static let maxResponseBytes = 1024 * 1024
    static let maxHostManifestBytes = 1024 * 1024

    static let ignoreSIGPIPEOnce: Void = {
        _ = signal(SIGPIPE, SIG_IGN)
    }()

    static func isValidHostName(_ name: String) -> Bool {
        guard !name.isEmpty, name.count <= 128 else { return false }
        let pattern = #"^[a-z0-9_]+(\.[a-z0-9_]+)*$"#
        return name.range(of: pattern, options: .regularExpression) != nil
    }

    static func encodeJSON(_ value: Any) throws -> Data {
        let data: Data
        if JSONSerialization.isValidJSONObject(value) {
            data = try JSONSerialization.data(withJSONObject: value, options: [])
        } else {
            data = try JSONSerialization.data(withJSONObject: value, options: [.fragmentsAllowed])
        }
        guard data.count <= maxRequestBytes else {
            throw NativeMessagingError.invalidMessage("Request exceeds 64 MiB limit.")
        }
        return data
    }

    static func frame(_ payload: Data) -> Data {
        var framed = Data(capacity: 4 + payload.count)
        var length = UInt32(payload.count).littleEndian
        withUnsafeBytes(of: &length) { framed.append(contentsOf: $0) }
        framed.append(payload)
        return framed
    }

    static func readFramedMessage(from handle: FileHandle) throws -> Any? {
        guard let header = try readExactly(4, from: handle) else {
            return nil
        }
        let length = header.withUnsafeBytes { ptr -> UInt32 in
            UInt32(littleEndian: ptr.loadUnaligned(as: UInt32.self))
        }
        guard length > 0 else {
            throw NativeMessagingError.invalidMessage("Empty native messaging frame.")
        }
        guard Int(length) <= maxResponseBytes else {
            throw NativeMessagingError.invalidMessage("Response exceeds 1 MiB limit.")
        }
        guard let payload = try readExactly(Int(length), from: handle) else {
            throw NativeMessagingError.hostExited("Truncated response frame.")
        }
        return try JSONSerialization.jsonObject(with: payload, options: [.fragmentsAllowed])
    }

    private static func readExactly(_ count: Int, from handle: FileHandle) throws -> Data? {
        var buffer = Data()
        buffer.reserveCapacity(count)
        while buffer.count < count {
            let remaining = count - buffer.count
            guard let chunk = try handle.read(upToCount: remaining), !chunk.isEmpty else {
                if buffer.isEmpty { return nil }
                throw NativeMessagingError.hostExited("Truncated native messaging frame.")
            }
            buffer.append(chunk)
        }
        return buffer
    }

    /// (#931) Only `allowed_origins` is read (what Chrome reads). `extensionOrigins` must hold only origins the
    /// extension can prove (`NativeMessagingHostBridge.callerOrigins`); the first one allowed is the caller's origin.
    static func resolveHostManifest(named hostName: String,
                                    in directories: [URL],
                                    extensionOrigins: [String]) throws -> NativeMessagingHostManifest {
        guard isValidHostName(hostName) else {
            throw NativeMessagingError.invalidHostName
        }
        let fileManager = FileManager.default
        var manifestURL: URL?
        for dir in directories {
            let resolvedDir = dir.standardizedFileURL.resolvingSymlinksInPath()
            let candidate = dir.appendingPathComponent("\(hostName).json", isDirectory: false)
            if let linkDest = try? fileManager.destinationOfSymbolicLink(atPath: candidate.path) {
                let targetURL = URL(fileURLWithPath: linkDest, relativeTo: dir).standardizedFileURL.resolvingSymlinksInPath()
                guard targetURL.path.hasPrefix(resolvedDir.path + "/") else {
                    throw NativeMessagingError.invalidHostManifest("manifest symlink escapes host directory.")
                }
            }
            var isDir: ObjCBool = false
            if fileManager.fileExists(atPath: candidate.path, isDirectory: &isDir), !isDir.boolValue {
                let resolvedCandidate = candidate.standardizedFileURL.resolvingSymlinksInPath()
                guard resolvedCandidate.path.hasPrefix(resolvedDir.path + "/") else {
                    throw NativeMessagingError.invalidHostManifest("manifest escapes host directory.")
                }
                manifestURL = resolvedCandidate
                break
            }
        }
        guard let manifestURL else {
            throw NativeMessagingError.hostNotFound(hostName)
        }
        guard let manifestAttrs = try? fileManager.attributesOfItem(atPath: manifestURL.path),
              let manifestType = manifestAttrs[.type] as? FileAttributeType,
              manifestType == .typeRegular else {
            throw NativeMessagingError.invalidHostManifest("manifest is not a regular file.")
        }
        let manifestSize = (manifestAttrs[.size] as? NSNumber)?.intValue ?? Int.max
        guard manifestSize <= maxHostManifestBytes else {
            throw NativeMessagingError.invalidHostManifest("manifest exceeds 1 MiB limit.")
        }
        guard let data = try? Data(contentsOf: manifestURL),
              let raw = try? JSONSerialization.jsonObject(with: data),
              let dict = raw as? [String: Any] else {
            throw NativeMessagingError.invalidHostManifest("unreadable JSON.")
        }
        guard let declaredName = dict["name"] as? String, declaredName == hostName else {
            throw NativeMessagingError.invalidHostManifest("name mismatch.")
        }
        guard let type = dict["type"] as? String, type == "stdio" else {
            throw NativeMessagingError.invalidHostManifest("unsupported type.")
        }
        guard let rawPath = dict["path"] as? String, !rawPath.isEmpty, rawPath.hasPrefix("/"), !rawPath.contains("\0") else {
            throw NativeMessagingError.invalidHostManifest("executable path must be absolute.")
        }
        var isDir: ObjCBool = false
        guard fileManager.fileExists(atPath: rawPath, isDirectory: &isDir),
              !isDir.boolValue,
              fileManager.isExecutableFile(atPath: rawPath) else {
            throw NativeMessagingError.invalidHostManifest("executable does not exist or is not executable.")
        }
        let resolvedExecPath = URL(fileURLWithPath: rawPath).resolvingSymlinksInPath().path
        guard let attrs = try? fileManager.attributesOfItem(atPath: resolvedExecPath),
              let fileType = attrs[.type] as? FileAttributeType,
              fileType == .typeRegular else {
            throw NativeMessagingError.invalidHostManifest("executable is not a regular file.")
        }

        let allowedOrigins = (dict["allowed_origins"] as? [Any])?.compactMap { $0 as? String } ?? []
        let allowedExtensions = (dict["allowed_extensions"] as? [Any])?.compactMap { $0 as? String } ?? []

        if allowedOrigins.contains(where: { $0.contains("*") }) || allowedExtensions.contains(where: { $0.contains("*") }) {
            throw NativeMessagingError.originNotAllowed
        }

        let allowed = Set(allowedOrigins.map { $0.lowercased() })
        guard let matched = extensionOrigins.first(where: { allowed.contains($0.lowercased()) }) else {
            throw NativeMessagingError.originNotAllowed
        }

        return NativeMessagingHostManifest(
            name: declaredName,
            executableURL: URL(fileURLWithPath: rawPath),
            allowedOrigins: allowedOrigins,
            allowedExtensions: allowedExtensions,
            callerOrigin: matched
        )
    }
}

@MainActor
final class NativeMessagingHostBridge {
    private weak var manager: ExtensionManager?
    var oneShotTimeout: TimeInterval = 15

    private final class ActiveProcessBox: @unchecked Sendable {
        let id = UUID()
        let extensionID: UUID
        private struct State {
            var started = false
            var closed = false
        }
        private let lock = OSAllocatedUnfairLock(initialState: State())
        private let exitSemaphore = DispatchSemaphore(value: 0)
        let process: Process
        let stdinHandle: FileHandle
        let stdoutHandle: FileHandle

        init(extensionID: UUID, process: Process, stdinHandle: FileHandle, stdoutHandle: FileHandle) {
            self.extensionID = extensionID
            self.process = process
            self.stdinHandle = stdinHandle
            self.stdoutHandle = stdoutHandle
            let semaphore = self.exitSemaphore
            process.terminationHandler = { _ in
                semaphore.signal()
            }
        }

        func start() throws -> Bool {
            try lock.withLock { state in
                if state.closed { return false }
                try process.run()
                state.started = true
                return true
            }
        }

        func terminate() {
            let shouldTerminate = lock.withLock { state -> Bool in
                if state.closed { return false }
                state.closed = true
                return state.started
            }
            try? stdinHandle.close()
            try? stdoutHandle.close()
            guard shouldTerminate else { return }

            let proc = self.process
            let semaphore = self.exitSemaphore
            if proc.isRunning {
                proc.terminate()
            }
            DispatchQueue.global(qos: .utility).async {
                if semaphore.wait(timeout: .now() + .milliseconds(200)) == .timedOut, proc.isRunning {
                    let pid = proc.processIdentifier
                    if pid > 0 {
                        Darwin.kill(pid, SIGKILL)
                    }
                }
                proc.waitUntilExit()
            }
        }
    }

    private final class PortSession: @unchecked Sendable {
        let id = UUID()
        let extensionID: UUID
        let port: WKWebExtension.MessagePort
        let processBox: ActiveProcessBox
        let writeQueue = DispatchQueue(label: "com.aere.nativeMessaging.portWrite", qos: .userInitiated)
        let readQueue = DispatchQueue(label: "com.aere.nativeMessaging.portRead", qos: .userInitiated)
        private let closedLock = OSAllocatedUnfairLock(initialState: false)

        init(extensionID: UUID, port: WKWebExtension.MessagePort, processBox: ActiveProcessBox) {
            self.extensionID = extensionID
            self.port = port
            self.processBox = processBox
        }

        func startReading(onHostDisconnect: @escaping @MainActor (Error?) -> Void) {
            let stdout = processBox.stdoutHandle
            let port = self.port
            readQueue.async { [weak self] in
                var readError: Error?
                while let self, !self.isClosed {
                    do {
                        guard let msg = try NativeMessagingFraming.readFramedMessage(from: stdout) else {
                            break
                        }
                        DispatchQueue.main.async {
                            MainActor.assumeIsolated {
                                guard !self.isClosed, !port.isDisconnected else { return }
                                port.sendMessage(msg, completionHandler: nil)
                            }
                        }
                    } catch {
                        readError = error
                        break
                    }
                }
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        onHostDisconnect(readError)
                    }
                }
            }
        }

        func enqueueWrite(_ data: Data) {
            let framed = NativeMessagingFraming.frame(data)
            let stdin = processBox.stdinHandle
            writeQueue.async { [weak self] in
                guard let self, !self.isClosed else { return }
                _ = NativeMessagingFraming.ignoreSIGPIPEOnce
                do {
                    try stdin.write(contentsOf: framed)
                } catch {
                    self.close()
                }
            }
        }

        var isClosed: Bool {
            closedLock.withLock { $0 }
        }

        func close() {
            let shouldClose = closedLock.withLock { closed -> Bool in
                if closed { return false }
                closed = true
                return true
            }
            guard shouldClose else { return }
            processBox.terminate()
        }
    }

    private var activeProcesses: [UUID: ActiveProcessBox] = [:]
    private var activePortSessions: [UUID: PortSession] = [:]

    var activeProcessCount: Int { activeProcesses.count }
    var activePortSessionCount: Int { activePortSessions.count }

    init(manager: ExtensionManager) {
        self.manager = manager
    }

    func tearDown(extensionID: UUID) {
        let matchingProcs = activeProcesses.values.filter { $0.extensionID == extensionID }
        for box in matchingProcs {
            activeProcesses.removeValue(forKey: box.id)
            box.terminate()
        }
        let matchingPorts = activePortSessions.values.filter { $0.extensionID == extensionID }
        for session in matchingPorts {
            activePortSessions.removeValue(forKey: session.id)
            session.close()
            if !session.port.isDisconnected {
                session.port.disconnect()
            }
        }
    }

    func shutDown() {
        let allIDs = Set(activeProcesses.values.map(\.extensionID))
            .union(activePortSessions.values.map(\.extensionID))
        for id in allIDs {
            tearDown(extensionID: id)
        }
    }

    // MARK: - One-shot sendNativeMessage

    func handleSendMessage(_ message: Any,
                           applicationIdentifier: String?,
                           controller: WKWebExtensionController,
                           context: WKWebExtensionContext,
                           replyHandler: @escaping (Any?, (any Error)?) -> Void) {
        let requestData: Data
        do {
            requestData = try NativeMessagingFraming.encodeJSON(message)
        } catch {
            replyHandler(nil, error)
            return
        }
        resolveWithConsent(applicationIdentifier: applicationIdentifier, context: context) { [weak self] result in
            switch result {
            case .failure(let error):
                replyHandler(nil, error)
            case .success(let resolved):
                guard let self else {
                    replyHandler(nil, NativeMessagingError.permissionDenied)
                    return
                }
                self.launchOneShot(requestData, manifest: resolved.manifest, recordID: resolved.recordID,
                                   replyHandler: replyHandler)
            }
        }
    }

    private func launchOneShot(_ requestData: Data, manifest: NativeMessagingHostManifest, recordID: UUID,
                               replyHandler: @escaping (Any?, (any Error)?) -> Void) {
        let stdinPipe = Pipe()
        let stdoutPipe = Pipe()
        let process = Self.makeProcess(for: manifest, stdin: stdinPipe, stdout: stdoutPipe)

        let box = ActiveProcessBox(
            extensionID: recordID,
            process: process,
            stdinHandle: stdinPipe.fileHandleForWriting,
            stdoutHandle: stdoutPipe.fileHandleForReading
        )
        activeProcesses[box.id] = box

        let settled = OSAllocatedUnfairLock(initialState: false)
        let finish: @Sendable (Result<Any?, Error>) -> Void = { [weak self] result in
            let first = settled.withLock { done -> Bool in
                if done { return false }
                done = true
                return true
            }
            guard first else { return }
            box.terminate()
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self?.activeProcesses.removeValue(forKey: box.id)
                    switch result {
                    case .success(let value):
                        replyHandler(value, nil)
                    case .failure(let error):
                        replyHandler(nil, error)
                    }
                }
            }
        }

        let timeout = oneShotTimeout
        let timeoutTask = Task.detached(priority: .utility) {
            try? await Task.sleep(for: .seconds(timeout))
            guard !Task.isCancelled else { return }
            finish(.failure(NativeMessagingError.hostTimedOut))
        }

        DispatchQueue.global(qos: .userInitiated).async {
            _ = NativeMessagingFraming.ignoreSIGPIPEOnce
            defer { timeoutTask.cancel() }
            do {
                guard try box.start() else {
                    finish(.failure(NativeMessagingError.permissionDenied))
                    return
                }
                let framed = NativeMessagingFraming.frame(requestData)
                try stdinPipe.fileHandleForWriting.write(contentsOf: framed)
                try? stdinPipe.fileHandleForWriting.close()
                guard let reply = try NativeMessagingFraming.readFramedMessage(from: stdoutPipe.fileHandleForReading) else {
                    throw NativeMessagingError.hostExited("Host exited without sending a response.")
                }
                finish(.success(reply))
            } catch {
                finish(.failure(error))
            }
        }
    }

    // MARK: - Persistent connectNative

    func handleConnect(port: WKWebExtension.MessagePort,
                       controller: WKWebExtensionController,
                       context: WKWebExtensionContext,
                       completionHandler: @escaping ((any Error)?) -> Void) {
        // Messages the extension posts while the consent card is up are kept and sent once the host runs. WebKit
        // drops what a page posts before this call's completion handler ran (found by the QA of #932: the first
        // message of a first connection never reached the host), so while the user is being asked the port is
        // reported connected at once and a refusal closes it afterwards with the error.
        let early = EarlyMessages()
        port.messageHandler = { message, error in
            guard error == nil, let message else { return }
            early.append(message)
        }
        let completed = OSAllocatedUnfairLock(initialState: false)
        let finish: (Error?) -> Void = { error in
            let alreadyConnected = completed.withLock { done -> Bool in
                let was = done
                done = true
                return was
            }
            if !alreadyConnected {
                completionHandler(error)
            } else if let error, !port.isDisconnected {
                port.messageHandler = nil
                port.disconnect(throwing: error)
            }
        }
        var answeredAtOnce = false
        resolveWithConsent(applicationIdentifier: port.applicationIdentifier, context: context) { [weak self] result in
            switch result {
            case .failure(let error):
                port.messageHandler = nil
                finish(error)
            case .success(let resolved):
                guard let self else {
                    finish(NativeMessagingError.permissionDenied)
                    return
                }
                self.startPort(port, manifest: resolved.manifest, recordID: resolved.recordID, early: early,
                               completionHandler: finish)
            }
            answeredAtOnce = true
        }
        if !answeredAtOnce { finish(nil) }
    }

    /// Messages received on a port before its host started (at most 64).
    private final class EarlyMessages {
        private var messages: [Any] = []
        private var drained = false
        func append(_ message: Any) {
            if !drained, messages.count < 64 { messages.append(message) }
        }
        func drain() -> [Any] {
            drained = true
            defer { messages.removeAll() }
            return messages
        }
    }

    private func startPort(_ port: WKWebExtension.MessagePort, manifest: NativeMessagingHostManifest, recordID: UUID,
                           early: EarlyMessages, completionHandler: @escaping ((any Error)?) -> Void) {
        guard !port.isDisconnected else {
            completionHandler(NativeMessagingError.hostExited("The extension closed the port."))
            return
        }
        let stdinPipe = Pipe()
        let stdoutPipe = Pipe()
        let process = Self.makeProcess(for: manifest, stdin: stdinPipe, stdout: stdoutPipe)

        let box = ActiveProcessBox(
            extensionID: recordID,
            process: process,
            stdinHandle: stdinPipe.fileHandleForWriting,
            stdoutHandle: stdoutPipe.fileHandleForReading
        )
        do {
            guard try box.start() else {
                box.terminate()
                completionHandler(NativeMessagingError.permissionDenied)
                return
            }
        } catch {
            box.terminate()
            completionHandler(error)
            return
        }
        let session = PortSession(extensionID: recordID, port: port, processBox: box)
        activePortSessions[session.id] = session

        for message in early.drain() {
            if let encoded = try? NativeMessagingFraming.encodeJSON(message) { session.enqueueWrite(encoded) }
        }
        port.messageHandler = { [weak session] message, error in
            guard let session, error == nil, let message else { return }
            if let encoded = try? NativeMessagingFraming.encodeJSON(message) {
                session.enqueueWrite(encoded)
            }
        }

        port.disconnectHandler = { [weak self, weak session] _ in
            guard let session else { return }
            self?.activePortSessions.removeValue(forKey: session.id)
            session.close()
        }

        session.startReading { [weak self, weak session] readError in
            guard let session else { return }
            self?.activePortSessions.removeValue(forKey: session.id)
            session.close()
            if !session.port.isDisconnected {
                if let readError {
                    session.port.disconnect(throwing: readError)
                } else {
                    session.port.disconnect()
                }
            }
        }

        completionHandler(nil)
    }

    // MARK: - Launch

    /// (#930) The host process as Chrome starts it: argv[0] is the program, argv[1] the caller's origin. Foundation
    /// supplies argv[0]; the old code passed the program's path again, so hosts that check the caller read their
    /// own path. stderr is dropped; the working folder is the host's own folder.
    nonisolated static func makeProcess(for manifest: NativeMessagingHostManifest, stdin: Pipe, stdout: Pipe) -> Process {
        let process = Process()
        process.executableURL = manifest.executableURL
        process.arguments = [manifest.callerOrigin]
        process.currentDirectoryURL = manifest.executableURL.deletingLastPathComponent()
        process.standardInput = stdin
        process.standardOutput = stdout
        process.standardError = FileHandle.nullDevice
        return process
    }

    // MARK: - Validation

    /// The record entry that remembers the user's answer for one host (granted or denied permissions).
    nonisolated static func consentKey(forHost hostName: String) -> String { "nativeMessaging:\(hostName)" }

    /// (#932) Validates, asks the user the first time this extension wants this host (an in-window card naming the
    /// program), then validates again: the record, its switch or the host manifest may change while the card is up.
    private func resolveWithConsent(applicationIdentifier: String?, context: WKWebExtensionContext,
                                    completion: @escaping (Result<(recordID: UUID, manifest: NativeMessagingHostManifest), Error>) -> Void) {
        let first: (record: ExtensionRecord, manifest: NativeMessagingHostManifest)
        do {
            first = try validateAndResolve(applicationIdentifier: applicationIdentifier, context: context)
        } catch {
            completion(.failure(error))
            return
        }
        let key = Self.consentKey(forHost: first.manifest.name)
        if first.record.deniedPermissions.contains(key) {
            completion(.failure(NativeMessagingError.consentDenied(first.manifest.name)))
            return
        }
        if first.record.grantedPermissions.contains(key) {
            completion(.success((first.record.id, first.manifest)))
            return
        }
        guard let manager else {
            completion(.failure(NativeMessagingError.permissionDenied))
            return
        }
        manager.askNativeHostConsent(recordID: first.record.id, hostName: first.manifest.name,
                                     executable: first.manifest.executableURL) { [weak self] answer in
            guard let self else {
                completion(.failure(NativeMessagingError.permissionDenied))
                return
            }
            switch answer {
            case .none:
                completion(.failure(NativeMessagingError.consentUnavailable))
            case .some(false):
                completion(.failure(NativeMessagingError.consentDenied(first.manifest.name)))
            case .some(true):
                do {
                    let again = try self.validateAndResolve(applicationIdentifier: applicationIdentifier, context: context)
                    guard again.record.grantedPermissions.contains(key), again.manifest == first.manifest else {
                        throw NativeMessagingError.permissionDenied
                    }
                    completion(.success((again.record.id, again.manifest)))
                } catch {
                    completion(.failure(error))
                }
            }
        }
    }

    private func validateAndResolve(applicationIdentifier: String?,
                                    context: WKWebExtensionContext) throws -> (record: ExtensionRecord, manifest: NativeMessagingHostManifest) {
        guard let manager,
              let recordID = UUID(uuidString: context.uniqueIdentifier),
              let record = manager.workspace?.extensions.record(recordID),
              record.isEnabled else {
            throw NativeMessagingError.permissionDenied
        }
        // (#933) Declared by the developer: the normalizer's metadata when it rewrote the manifest, else WebKit's
        // own parse of the untouched manifest. (The old code took a missing metadata file as "declared".)
        let folder = manager.root.appendingPathComponent(record.directory, isDirectory: true)
        let declared: Bool
        if let metadata = ExtensionManifestNormalizer.readMetadata(in: folder) {
            declared = metadata.declaredNativeMessaging
        } else {
            declared = context.webExtension.requestedPermissions.contains(.nativeMessaging)
                || context.webExtension.optionalPermissions.contains(.nativeMessaging)
        }
        guard declared,
              record.grantedPermissions.contains("nativeMessaging"),
              !record.deniedPermissions.contains("nativeMessaging") else {
            throw NativeMessagingError.permissionDenied
        }
        guard let hostName = applicationIdentifier?.trimmingCharacters(in: .whitespacesAndNewlines),
              !hostName.isEmpty else {
            throw NativeMessagingError.invalidHostName
        }
        let manifest = try NativeMessagingFraming.resolveHostManifest(
            named: hostName,
            in: manager.nativeMessagingHostsDirectories,
            extensionOrigins: Self.callerOrigins(verifiedChromeID: manager.verifiedChromeExtensionID(of: record),
                                                 baseHost: context.baseURL.host, recordID: record.id)
        )
        return (record, manifest)
    }

    /// (#931) The origins this extension can prove, most specific first: its verified Chrome id (Web Store or a
    /// verified CRX3 file), then Aere's own per-install origins.
    nonisolated static func callerOrigins(verifiedChromeID: String?, baseHost: String?, recordID: UUID) -> [String] {
        var origins: [String] = []
        if let verifiedChromeID {
            origins.append("chrome-extension://\(verifiedChromeID)/")
        }
        if let baseHost, !baseHost.isEmpty {
            origins.append("webkit-extension://\(baseHost.lowercased())/")
        }
        origins.append("chrome-extension://\(recordID.uuidString.lowercased())/")
        return origins
    }
}

